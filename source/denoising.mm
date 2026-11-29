#import "scaler_depth.h"
#import <MetalFX/MetalFX.h>
#import <simd/simd.h>
#import <objc/runtime.h>
#include <atomic>
id<MTLTexture> sceneTexture(NSString *);
id<MTLBuffer> sceneMaterials();
bool resolvedMaterials(id<MTLTexture> __strong *,id<MTLTexture> __strong *);
bool readCamera(simd_double4x4*,simd_float4x4*);
static std::atomic<bool>& requested(){
    static std::atomic<bool> value{getenv("CONTROL_METALFX_RR")!=nullptr ||
        [[NSUserDefaults standardUserDefaults] boolForKey:@"ControlMetalFXRayReconstruction"]};
    return value;
}
bool reconstructionEnabled(){return requested().load();}
void setReconstruction(bool value){
    requested().store(value);
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"ControlMetalFXRayReconstruction"];
}
@interface RRState : NSObject
@property(nonatomic,strong) id<MTLFXTemporalDenoisedScaler> effect;
@property(nonatomic,strong) id<MTLComputePipelineState> pipeline;
@property(nonatomic,strong) NSArray<id<MTLTexture>> *guides;
@property(nonatomic) NSUInteger frames;
@end
@implementation RRState
@end
static NSString *guideSource(bool multisample){ NSString *source=@R"MSL(
#include <metal_stdlib>
using namespace metal;
kernel void guides(texture2d<float,access::read> geometry [[texture(0)]],
 texture2d<float,access::read> surface [[texture(1)]], texture2d<float> brdf [[texture(2)]],
 texture2d<float,access::write> normal [[texture(3)]], texture2d<float,access::write> roughness [[texture(4)]],
 texture2d<float,access::write> diffuse [[texture(5)]],texture2d<float,access::write> specular [[texture(6)]],
 texture2d<float,access::write> exclusion [[texture(7)]],
 texture2d<float,access::sample> reflectedLight [[texture(8)]],
 texture2d<float,access::sample> sceneLight [[texture(9)]],
 device const uint2 *materials [[buffer(0)]], constant uint &count [[buffer(1)]],
 constant uint &hasSignal [[buffer(3)]],constant float4x4 &worldToView [[buffer(2)]],uint2 pix [[thread_position_in_grid]]){
    if(pix.x>=normal.get_width() || pix.y>=normal.get_height())return;
    float4 g=geometry.read(pix), s=surface.read(pix);
    uint4 bits=uint4(round(g*255)), surf=uint4(round(s*255));
    float2 enc=float2(bits.x*8+((bits.w>>1)&7),bits.y*16+(bits.w>>4))/float2(2047,4095);
    float2 xy=(enc-.5f)*2.6f;
    float r2=dot(xy,xy);
    float3 n=float3(2*xy,r2-1)/(1+r2);
    float3 world=(transpose(worldToView)*float4(n,0)).xyz;
    normal.write(float4(normalize(world),1),pix);
    roughness.write(float4(1-g.b),pix);
    uint index=(surf.z<<8)|surf.w;
    uint material=index<count?materials[index].x:0;
    float3 rgb=float3((material>>24)&255,(material>>16)&255,(material>>8)&255)/255.f;
    uint mode=material&255;
    float y=dot(rgb,float3(.2126,.7152,.0722));
    float3 albedo=mode?rgb:s.g*mix(float3(1),rgb/max(y,.000001f),saturate(y*10000));
    constexpr sampler linear(coord::normalized,address::clamp_to_edge,filter::linear);
    float2 response=brdf.sample(linear,float2(abs(n.z),g.b)).rg;
    // MetalFX exclusion runs from 0 (denoise) to 1 (preserve).
    // Both inputs are linear radiance. Weight only the portion of the pixel
    // containing a traced reflection, leaving diffuse texture and shadow detail.
    float2 uv=(float2(pix)+.5f)/float2(normal.get_width(),normal.get_height());
    float3 weights=float3(.2126,.7152,.0722);
    float reflectionY=dot(max(reflectedLight.sample(linear,uv).rgb,0.f),weights);
    float sceneY=dot(max(sceneLight.sample(linear,uv).rgb,0.f),weights);
    float3 f0=mode==3?float3(0):albedo*response.x+response.y;
    // A polished dielectric can reflect a bright source even at low F0.
    // Treat reflectance as a material selector when radiance is unavailable.
    float specWeight=smoothstep(.012f,.12f,dot(f0,weights))*smoothstep(.35f,.85f,g.b);
    float fraction=hasSignal?saturate(reflectionY/max(sceneY,.0001f)):specWeight;
    if(index>=count || mode==3)fraction=0;
    exclusion.write(float4(isfinite(fraction)?1.f-fraction:1.f),pix);
    diffuse.write(float4(albedo,1),pix);
    specular.write(float4(mode==3?float3(0):albedo*response.x+response.y,1),pix);
}
)MSL";
    if(!multisample)return source;
    source=[source stringByReplacingOccurrencesOfString:@"texture2d<float,access::read>" withString:@"texture2d_ms<float,access::read>"];
    source=[source stringByReplacingOccurrencesOfString:@"geometry.read(pix)" withString:@"geometry.read(pix,0)"];
    return [source stringByReplacingOccurrencesOfString:@"surface.read(pix)" withString:@"surface.read(pix,0)"];
}
bool encodeDenoising(id<MTLFXTemporalScaler> s,id<MTLCommandBuffer> cb){
    static char key;
    if(!reconstructionEnabled()){
        if(objc_getAssociatedObject(s,&key)){objc_setAssociatedObject(s,&key,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);s.reset=YES;}
        return false;
    }
    auto reflectedLight=sceneTexture(@"rend::nvglossyreconstructpass::mpglossy");
    bool hasSignal=reflectedLight && reflectedLight.textureType==MTLTextureType2D && reflectedLight.sampleCount==1;
    id<MTLTexture> g=nil,surface=nil;
    resolvedMaterials(&g,&surface);
    auto brdf=sceneTexture(@"m_penvbrdf");auto table=sceneMaterials();
    simd_double4x4 projection;simd_float4x4 world;
    if(!g || !surface || !brdf || !table || !readCamera(&projection,&world) ||
       g.width!=s.inputWidth || surface.height!=s.inputHeight || g.sampleCount!=surface.sampleCount || g.storageMode==MTLStorageModeMemoryless || surface.storageMode==MTLStorageModeMemoryless){
        static unsigned missing;if((missing++%900)==0)NSLog(@"[ControlMetalFX] RR guides G=%d S=%d B=%d table=%d samples=%lu camera=%d",!!g,!!surface,!!brdf,!!table,(unsigned long)g.sampleCount,readCamera(&projection,&world));
        return false;
    }
    auto st=(RRState*)objc_getAssociatedObject(s,&key);
    if(!st){
        st=[RRState new];objc_setAssociatedObject(s,&key,st,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSError *err=nil;
        auto lib=[cb.device newLibraryWithSource:guideSource(g.sampleCount>1) options:nil error:&err];
        if(lib)st.pipeline=[cb.device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"guides"] error:&err];
        if(!st.pipeline){NSLog(@"[ControlMetalFX] guide pipeline %@",err);return false;}
        auto desc=[MTLFXTemporalDenoisedScalerDescriptor new];
        desc.inputWidth=s.inputWidth;desc.inputHeight=s.inputHeight;desc.outputWidth=s.outputWidth;desc.outputHeight=s.outputHeight;
        desc.colorTextureFormat=s.colorTextureFormat;desc.outputTextureFormat=s.outputTextureFormat;
        desc.depthTextureFormat=s.depthTextureFormat;desc.motionTextureFormat=s.motionTextureFormat;
        desc.normalTextureFormat=desc.diffuseAlbedoTextureFormat=desc.specularAlbedoTextureFormat=MTLPixelFormatRGBA16Float;
        desc.denoiseStrengthMaskTextureEnabled=YES;desc.denoiseStrengthMaskTextureFormat=MTLPixelFormatR8Unorm;
        desc.roughnessTextureFormat=MTLPixelFormatR16Float;
        desc.requiresSynchronousInitialization=YES;desc.autoExposureEnabled=s.exposureTexture==nil;
        st.effect=[desc newTemporalDenoisedScalerWithDevice:cb.device];
        if(!st.effect){NSLog(@"[ControlMetalFX] denoiser creation failed");return false;}
        NSMutableArray *guides=[NSMutableArray array];
        for(int i=0;i<5;i++){
            auto t=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:i==4?MTLPixelFormatR8Unorm:(i==1?MTLPixelFormatR16Float:MTLPixelFormatRGBA16Float) width:s.inputWidth height:s.inputHeight mipmapped:NO];
            t.storageMode=MTLStorageModePrivate;t.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
            auto tex=[cb.device newTextureWithDescriptor:t];if(!tex)return false;[guides addObject:tex];
        }
        st.guides=guides;
    }
    auto e=st.effect;if(!e || st.guides.count!=5)return false;
    auto enc=[cb computeCommandEncoder];if(s.fence)[enc waitForFence:s.fence];
    [enc setComputePipelineState:st.pipeline];
    [enc setTexture:g atIndex:0];[enc setTexture:surface atIndex:1];[enc setTexture:brdf atIndex:2];
    for(NSUInteger i=0;i<5;i++)[enc setTexture:st.guides[i] atIndex:3+i];
    [enc setTexture:hasSignal?reflectedLight:s.colorTexture atIndex:8];[enc setTexture:s.colorTexture atIndex:9];
    uint32_t measuredSignal=hasSignal;[enc setBytes:&measuredSignal length:4 atIndex:3];
    uint32_t count=(uint32_t)(table.length/8);
    [enc setBuffer:table offset:0 atIndex:0];[enc setBytes:&count length:4 atIndex:1];[enc setBytes:&world length:sizeof(world) atIndex:2];
    [enc dispatchThreads:MTLSizeMake(s.inputWidth,s.inputHeight,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    if(s.fence)[enc updateFence:s.fence];[enc endEncoding];
    e.normalTexture=st.guides[0];e.roughnessTexture=st.guides[1];e.diffuseAlbedoTexture=st.guides[2];e.specularAlbedoTexture=st.guides[3];
    e.denoiseStrengthMaskTexture=st.guides[4];
    e.worldToViewMatrix=world;
    simd_float4x4 clip;for(unsigned i=0;i<4;i++)clip.columns[i]=__builtin_convertvector(projection.columns[i],simd_float4);
    e.viewToClipMatrix=clip;e.colorTexture=s.colorTexture;e.depthTexture=s.depthTexture;e.motionTexture=s.motionTexture;e.outputTexture=s.outputTexture;
    e.exposureTexture=s.exposureTexture;e.preExposure=s.preExposure;e.jitterOffsetX=s.jitterOffsetX;e.jitterOffsetY=s.jitterOffsetY;
    e.motionVectorScaleX=s.motionVectorScaleX;e.motionVectorScaleY=s.motionVectorScaleY;
    e.shouldResetHistory=s.reset||!st.frames;e.depthReversed=controlDepthReversed(s);e.fence=s.fence;
    [e encodeToCommandBuffer:cb];
    if(st.frames==119 && getenv("CONTROL_METALFX_TRACE")){
        auto rough=e.roughnessTexture,albedo=e.diffuseAlbedoTexture;
        NSUInteger w=rough.width,h=rough.height,rStride=(w*2+255)&~255ul,aStride=(w*8+255)&~255ul;
        auto buf=[cb.device newBufferWithLength:(rStride+aStride)*h options:MTLResourceStorageModeShared];
        auto b=[cb blitCommandEncoder];if(s.fence)[b waitForFence:s.fence];
        auto region=MTLSizeMake(w,h,1);auto origin=MTLOriginMake(0,0,0);
        [b copyFromTexture:rough sourceSlice:0 sourceLevel:0 sourceOrigin:origin sourceSize:region toBuffer:buf destinationOffset:0 destinationBytesPerRow:rStride destinationBytesPerImage:rStride*h];
        [b copyFromTexture:albedo sourceSlice:0 sourceLevel:0 sourceOrigin:origin sourceSize:region toBuffer:buf destinationOffset:rStride*h destinationBytesPerRow:aStride destinationBytesPerImage:aStride*h];
        if(s.fence)[b updateFence:s.fence];[b endEncoding];
        [cb addCompletedHandler:^(id<MTLCommandBuffer> done){
            if(done.status!=MTLCommandBufferStatusCompleted)return;
            const char *mem=(const char*)buf.contents;
            double rmin=1,rmax=0,amin=10,amax=0;unsigned bins[16]={};
            for(NSUInteger y=8;y<h;y+=16)for(NSUInteger x=8;x<w;x+=16){
                float r=((const __fp16*)(mem+rStride*y))[x];
                float a=((const __fp16*)(mem+rStride*h+aStride*y))[4*x];
                if(isfinite(r)){rmin=fmin(rmin,r);rmax=fmax(rmax,r);bins[(unsigned)fmax(0,fmin(15,16*r))]++;}
                if(isfinite(a)){amin=fmin(amin,a);amax=fmax(amax,a);}
            }
            unsigned occupied=0;for(auto k:bins)occupied+=(k>0);
            NSLog(@"[ControlMetalFX] RR guide ranges rough %.3f..%.3f occupied=%u albedoRed %.3f..%.3f",rmin,rmax,occupied,amin,amax);
        }];
    }
    if(st.frames==119 && getenv("CONTROL_METALFX_MEASURE")){
        const NSUInteger w=e.inputWidth,h=e.inputHeight,stride=(w+255)&~255ul;
        auto buf=[cb.device newBufferWithLength:stride*h options:MTLResourceStorageModeShared];
        if(buf){
            auto blit=[cb blitCommandEncoder];
            if(s.fence)[blit waitForFence:s.fence];
            [blit copyFromTexture:e.denoiseStrengthMaskTexture sourceSlice:0 sourceLevel:0
                sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1)
                toBuffer:buf destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:h*stride];
            if(s.fence)[blit updateFence:s.fence];[blit endEncoding];
            [cb addCompletedHandler:^(id<MTLCommandBuffer> done){
                if(done.status!=MTLCommandBufferStatusCompleted)return;
                auto bytes=(const uint8_t*)buf.contents;
                NSUInteger sampled=0,weighted=0,strong=0;double total=0;
                for(NSUInteger y=0;y<h;y+=4)for(NSUInteger x=0;x<w;x+=4){
                    double weight=(255-bytes[y*stride+x])/255.;sampled++;
                    total+=weight;weighted+=weight>0;strong+=weight>=.1;
                }
                NSLog(@"[ControlMetalFX] RR weight mean=%.4f nonzero=%.2f%% above10pct=%.2f%% source=%@",total/sampled,100.*weighted/sampled,100.*strong/sampled,hasSignal?@"traced radiance":@"material estimate");
            }];
        }
    }
    if(++st.frames==3)[cb addCompletedHandler:^(id<MTLCommandBuffer> c){NSLog(@"[ControlMetalFX] RR third frame status=%lu error=%@ materials=%u",(unsigned long)c.status,c.error,count);}];
    return true;
}
