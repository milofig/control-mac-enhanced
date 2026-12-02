#import <QuartzCore/CAMetalLayer.h>
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#include <atomic>
#include <algorithm>
#include <mutex>

static std::atomic<int> amount{30}, diameter{1};
static std::atomic<bool> enabled{false};
static std::atomic<unsigned> frame{};
bool hasRecentSceneEncode();
static std::atomic<bool> inScene{false};
void setGrainScene(bool value){inScene.store(value);}
unsigned grainFrameCount(){return frame.load();}
int grainStrength(){return amount.load();}
int grainSize(){return diameter.load();}
bool grainEnabled(){return enabled.load();}
void setGrainStrength(int value){
    amount.store(value);
    [NSUserDefaults.standardUserDefaults setInteger:value forKey:@"ControlGrainStrength"];
}
void setGrainSize(int value){
    diameter.store(value);
    [NSUserDefaults.standardUserDefaults setInteger:value forKey:@"ControlGrainSize"];
}
void setGrainEnabled(bool value){
    enabled.store(value);
    [NSUserDefaults.standardUserDefaults setBool:value forKey:@"ControlGrainEnabled"];
}
void initializeGrain(NSString *path, NSDictionary *renderer){
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    [defaults registerDefaults:@{@"ControlGrainStrength":@30,@"ControlGrainSize":@1}];
    amount.store(std::clamp<int>([defaults integerForKey:@"ControlGrainStrength"],1,100));
    diameter.store(std::clamp<int>([defaults integerForKey:@"ControlGrainSize"],1,3));
    if (![defaults objectForKey:@"ControlGrainEnabled"])
        setGrainEnabled([renderer[@"m_bFilmGrain"] boolValue]);
    else enabled.store([defaults boolForKey:@"ControlGrainEnabled"]);
    if ([renderer[@"m_bFilmGrain"] boolValue]){
        NSMutableDictionary *stock=[renderer mutableCopy];
        stock[@"m_bFilmGrain"]=@NO;
        NSData *data=[NSJSONSerialization dataWithJSONObject:stock options:NSJSONWritingPrettyPrinted error:nil];
        if (![data writeToFile:path atomically:YES]) NSLog(@"[Grain] Could not disable stock grain in renderer.ini");
    }
}

static id<MTLRenderPipelineState> pipeline(id<MTLDevice> device,MTLPixelFormat format){
    static std::mutex guard;
    static id<MTLLibrary> lib;
    static NSMutableDictionary *cache;
    std::lock_guard<std::mutex> hold(guard);
    if(!cache || (lib && lib.device!=device)){cache=[NSMutableDictionary new];lib=nil;}
    id prior=cache[@(format)];
    if(prior)return prior==NSNull.null?nil:prior;
    NSString *source=@R"metal(
#include <metal_stdlib>
using namespace metal;
vertex float4 triangle(uint i [[vertex_id]]) {
    return float4(i==1?3.0f:-1.0f,i==2?3.0f:-1.0f,0,1);
}
uint hash(uint x) {
    x=x*747796405u+2891336453u;
    uint w=((x>>((x>>28u)+4u))^x)*277803737u;
    return (w>>22u)^w;
}
float noise(uint2 p,uint seed) {
    uint h=hash(p.x+65537u*p.y+seed);
    return float(h&65535u)/65535.0f + float(h>>16u)/65535.0f - 1.0f;
}
fragment float4 grain(float4 pos [[position]], float4 base [[color(0)]],constant uint3 &params [[buffer(0)]]) {
    uint2 pixel=uint2(pos.xy);
    uint seed=params.z*0x9e3779b9u;
    float n=noise(pixel,seed);
    if(params.y>1u){
        float2 xy=(pos.xy+float2(seed&7u,(seed>>3u)&7u))/float(params.y);
        uint2 q=uint2(xy);float2 f=smoothstep(0.f,1.f,fract(xy));
        float a=mix(noise(q,seed),noise(q+uint2(1,0),seed),f.x);
        float b=mix(noise(q+uint2(0,1),seed),noise(q+1u,seed),f.x);
        n=0.3f*n+mix(a,b,f.y);
    }
    float l=max(0.f,dot(base.rgb,float3(.2126,.7152,.0722)));
    float gain=(float(params.x)*.0016f)*min(l,.8f)/(1.f+l*l);
    return float4(base.rgb+n*gain,base.a);
}
)metal";
    NSError *err=nil;
    if(!lib)lib=[device newLibraryWithSource:source options:nil error:&err];
    auto d=[MTLRenderPipelineDescriptor new];d.colorAttachments[0].pixelFormat=format;
    d.vertexFunction=[lib newFunctionWithName:@"triangle"];d.fragmentFunction=[lib newFunctionWithName:@"grain"];
    auto p=lib?[device newRenderPipelineStateWithDescriptor:d error:&err]:nil;
    cache[@(format)]=p ? (id)p : NSNull.null;
    NSLog(@"[Grain] pipeline format=%lu %@",(unsigned long)format,err?:@"ready");
    return p;
}

void encodeGrain(id<MTLCommandBuffer> cb,id<CAMetalDrawable> surface){
    if(!enabled.load() || (!inScene.load() && !hasRecentSceneEncode()) || ![surface conformsToProtocol:@protocol(CAMetalDrawable)])return;
    auto t=surface.texture;
    if(!t || t.width<2)return;
    auto p=pipeline(cb.device,t.pixelFormat);if(!p)return;
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    auto a=pass.colorAttachments[0];a.texture=t;a.loadAction=MTLLoadActionLoad;a.storeAction=MTLStoreActionStore;
    unsigned index=frame.fetch_add(1);
    auto enc=[cb renderCommandEncoderWithDescriptor:pass];enc.label=@"Live film grain";
    [enc setRenderPipelineState:p];alignas(16) unsigned args[4]={(unsigned)amount.load(),(unsigned)diameter.load(),index,0};
    [enc setFragmentBytes:args length:sizeof(args) atIndex:0];[enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[enc endEncoding];
}
