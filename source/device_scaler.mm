#import <Foundation/Foundation.h>
#import <MetalFX/MetalFX.h>
#import <math.h>

static id<MTLTexture> texture(id<MTLDevice>d, MTLPixelFormat fmt, NSUInteger w, NSUInteger h, MTLTextureUsage usage){
    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
    desc.usage=usage;desc.storageMode=MTLStorageModePrivate;
    return [d newTextureWithDescriptor:desc];
}
int main(void){@autoreleasepool{
    id<MTLDevice>d=MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue>q=[d newCommandQueue];
    auto cfg=[MTLFXTemporalScalerDescriptor new];
    cfg.inputWidth=960;cfg.inputHeight=540;cfg.outputWidth=1920;cfg.outputHeight=1080;
    cfg.colorTextureFormat=cfg.outputTextureFormat=MTLPixelFormatRGBA16Float;
    cfg.depthTextureFormat=MTLPixelFormatR32Float;cfg.motionTextureFormat=MTLPixelFormatRG16Float;
    cfg.requiresSynchronousInitialization=YES;
    auto scaler=[cfg newTemporalScalerWithDevice:d];
    if(!scaler)return 1;
    NSError *error=nil;
    NSString *src=@"#include <metal_stdlib>\nusing namespace metal;kernel void moving(texture2d<float,access::write> c[[texture(0)]],texture2d<float,access::write> z[[texture(1)]],texture2d<float,access::write> m[[texture(2)]],constant uint &frame[[buffer(0)]],uint2 p[[thread_position_in_grid]]){bool box=p.x>=192+2*frame && p.x<384+2*frame && p.y>120 && p.y<380;c.write(box?float4(.8,.55,.3,1):float4(.12,.16,.26,1),p);z.write(float4(box?.2:.8),p);m.write(box?float4(-2,0,0,0):float4(0),p);}";
    auto lib=[d newLibraryWithSource:src options:nil error:&error];
    auto ps=[d newComputePipelineStateWithFunction:[lib newFunctionWithName:@"moving"] error:&error];
    if(!ps){NSLog(@"%@",error);return 2;}
    scaler.colorTexture=texture(d,cfg.colorTextureFormat,960,540,scaler.colorTextureUsage|MTLTextureUsageShaderWrite);
    scaler.depthTexture=texture(d,cfg.depthTextureFormat,960,540,scaler.depthTextureUsage|MTLTextureUsageShaderWrite);
    scaler.motionTexture=texture(d,cfg.motionTextureFormat,960,540,scaler.motionTextureUsage|MTLTextureUsageShaderWrite);
    scaler.outputTexture=texture(d,cfg.outputTextureFormat,1920,1080,scaler.outputTextureUsage);
    scaler.inputContentWidth=960;scaler.inputContentHeight=540;scaler.depthReversed=NO;scaler.preExposure=1;
    scaler.motionVectorScaleX=1;scaler.motionVectorScaleY=1;
    auto readback=[d newBufferWithLength:1920*8 options:MTLResourceStorageModeShared];
    int previous=-1,first=-1,last=-1;unsigned samples=0;double elapsed=0;
    for(uint32_t i=0;i<32;i++){@autoreleasepool{
        auto cb=[q commandBuffer];auto enc=[cb computeCommandEncoder];
        [enc setComputePipelineState:ps];[enc setTexture:scaler.colorTexture atIndex:0];[enc setTexture:scaler.depthTexture atIndex:1];[enc setTexture:scaler.motionTexture atIndex:2];
        [enc setBytes:&i length:4 atIndex:0];[enc dispatchThreads:MTLSizeMake(960,540,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];[enc endEncoding];
        scaler.reset=i==0;[scaler encodeToCommandBuffer:cb];
        auto blit=[cb blitCommandEncoder];
        [blit copyFromTexture:scaler.outputTexture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,540,0) sourceSize:MTLSizeMake(1920,1,1) toBuffer:readback destinationOffset:0 destinationBytesPerRow:1920*8 destinationBytesPerImage:1920*8];
        [blit endEncoding];[cb commit];[cb waitUntilCompleted];
        if(cb.status!=MTLCommandBufferStatusCompleted){NSLog(@"%@",cb.error);return 3;}
        auto values=(const __fp16*)readback.contents;
        int edge=-1;for(int x=0;x<1920;x++){if(!isfinite(values[x*4]))return 4;if(edge<0 && values[x*4]>.45)edge=x;}
        if(edge<0 || (previous>=0 && abs((edge-previous)-4)>2)){NSLog(@"unexpected edge %d -> %d",previous,edge);return 5;}
        previous=edge;last=edge;if(i==0)first=edge;if(i>=8){samples++;elapsed+=cb.GPUEndTime-cb.GPUStartTime;}
    }}
    NSLog(@"%@ %@ %u frames, edge moved %d -> %d, GPU %.2f ms incl input and readback; RR=%d FG=%d",d.name,NSStringFromClass([scaler class]),32u,first,last,1000*elapsed/samples,[MTLFXTemporalDenoisedScalerDescriptor supportsDevice:d],[MTLFXFrameInterpolatorDescriptor supportsDevice:d]);return 0;
}}
