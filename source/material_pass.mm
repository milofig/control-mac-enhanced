#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <mutex>
bool frameGenerationEnabled();
static id<MTLTexture> completedHud;
static id<MTLCommandQueue> hudQueue;
static char hudKey;

// The decal pass binds the resolved scene G-buffers even when their Metal labels
// are empty. The separately named MSAA targets may hold only their clear values.
static std::mutex pairLock;
static id<MTLTexture> firstGuide,secondGuide;
static id<MTLCommandQueue> captureQueue;
static char jobKey;
bool resolvedMaterials(id<MTLTexture> __strong *g1,id<MTLTexture> __strong *g2){
    std::lock_guard<std::mutex> held(pairLock);
    *g1=firstGuide;*g2=secondGuide;return *g1 && *g2;
}
id<MTLTexture> resolvedHud(){
    std::lock_guard<std::mutex> hold(pairLock);
    return completedHud;
}
static void preserve(id<MTLCommandBuffer> cb,id<MTLRenderCommandEncoder> encoder,id<MTLTexture> a,id<MTLTexture>b){
    static std::once_flag once;
    std::call_once(once,[&]{
        auto cls=object_getClass(encoder);SEL end=@selector(endEncoding);
        Method method=class_getInstanceMethod(cls,end);IMP orig=method_getImplementation(method);
        auto hook=imp_implementationWithBlock(^(id<MTLRenderCommandEncoder> enc){
            NSArray *job=objc_getAssociatedObject(enc,&jobKey);
            NSArray *hj=objc_getAssociatedObject(enc,&hudKey);
            if(hj)[enc updateFence:hj[2] afterStages:MTLRenderStageFragment];
            if(job)[enc updateFence:job[3] afterStages:MTLRenderStageFragment];
            ((void(*)(id,SEL))orig)(enc,end);
            if(hj){
                objc_setAssociatedObject(enc,&hudKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                id<MTLCommandBuffer> cb=hj[0]; id<MTLTexture> src=hj[1];
                std::lock_guard<std::mutex> hold(pairLock);
                if(!completedHud || completedHud.width!=src.width || completedHud.height!=src.height || hudQueue!=cb.commandQueue){
                    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:src.pixelFormat width:src.width height:src.height mipmapped:NO];
                    desc.storageMode=MTLStorageModePrivate;desc.usage=MTLTextureUsageShaderRead;
                    completedHud=[cb.device newTextureWithDescriptor:desc];
                    hudQueue=cb.commandQueue;
                }
                if(completedHud){
                    auto blit=[cb blitCommandEncoder];[blit waitForFence:hj[2]];
                    [blit copyFromTexture:src toTexture:completedHud];[blit endEncoding];
                }
            }
            if(!job)return;
            objc_setAssociatedObject(enc,&jobKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            id<MTLCommandBuffer> buf=job[0];id<MTLTexture> src=job[1],mat=job[2];
            std::lock_guard<std::mutex> hold(pairLock);
            if(!firstGuide || firstGuide.width!=src.width || firstGuide.height!=src.height || captureQueue!=buf.commandQueue){
                auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:src.pixelFormat width:src.width height:src.height mipmapped:NO];
                desc.storageMode=MTLStorageModePrivate;desc.usage=MTLTextureUsageShaderRead;
                firstGuide=[buf.device newTextureWithDescriptor:desc];secondGuide=[buf.device newTextureWithDescriptor:desc];
                firstGuide.label=@"Control MetalFX scene normals and smoothness";
                secondGuide.label=@"Control MetalFX material identifiers";
                captureQueue=buf.commandQueue;
            }
            if(!firstGuide || !secondGuide)return;
            auto blit=[buf blitCommandEncoder];[blit waitForFence:job[3]];
            [blit copyFromTexture:src toTexture:firstGuide];[blit copyFromTexture:mat toTexture:secondGuide];
            [blit endEncoding];
        });
        if(!class_addMethod(cls,end,hook,method_getTypeEncoding(method)))method_setImplementation(method,hook);
    });
    auto fence=[cb.device newFence];if(fence){
        if(b)objc_setAssociatedObject(encoder,&jobKey,@[cb,a,b,fence],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        else objc_setAssociatedObject(encoder,&hudKey,@[cb,a,fence],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
void watchGeometryPasses(id<MTLDevice> device){
    static bool trace=getenv("CONTROL_METALFX_TRACE")!=nullptr;
    id<MTLCommandQueue> queue=[device newCommandQueue];
    auto cb=[queue commandBuffer];
    Class cls=object_getClass(cb);
    SEL sel=@selector(renderCommandEncoderWithDescriptor:);
    Method m=class_getInstanceMethod(cls,sel);
    IMP orig=method_getImplementation(m);
    static NSMutableSet<NSString*> *seen=[NSMutableSet new];
    auto hook=imp_implementationWithBlock(^id(id target,MTLRenderPassDescriptor *desc){
        auto hc=desc.colorAttachments[0]; auto ht=hc.texture;
        id encoder=((id(*)(id,SEL,id))orig)(target,sel,desc);
        if(frameGenerationEnabled() && hc.loadAction==MTLLoadActionLoad &&
           [ht.label hasPrefix:@"RendererX86::pSeparateHudColorTarget"]){
            preserve(target,encoder,ht,nil);
        }
        if(!desc.colorAttachments[1].texture || desc.colorAttachments[0].texture.width<400)return encoder;
        auto a=desc.colorAttachments[0].texture,b=desc.colorAttachments[1].texture;
        if(a.pixelFormat==MTLPixelFormatRGBA8Unorm && b.pixelFormat==MTLPixelFormatRGBA8Unorm && a.sampleCount==1 &&
           [desc.colorAttachments[2].texture.label hasPrefix:@"RendererX86::Decals::GBuffer3"]){
            extern void noteStoreSceneEncode();
            noteStoreSceneEncode();
            preserve(target,encoder,a,b);
        }
        if(!trace)return encoder;
        NSMutableString *row=[NSMutableString stringWithFormat:@"depth=%@ ",desc.depthAttachment.texture.label];
        for(unsigned i=0;i<8;i++){
            auto a=desc.colorAttachments[i];auto t=a.texture;
            if(!t)continue;
            [row appendFormat:@" %u=(%@ %lu fmt%lu x%lu store%lu res=%@)",i,t.label,(unsigned long)t.width,(unsigned long)t.pixelFormat,(unsigned long)t.sampleCount,(unsigned long)a.storeAction,a.resolveTexture.label];
        }
        @synchronized(seen){if(seen.count<400 && ![seen containsObject:row]){
            [seen addObject:row];NSLog(@"[ControlMetalFX] MRT %@",row);
        }}
        return encoder;
    });
    if(!class_addMethod(cls,sel,hook,method_getTypeEncoding(m)))method_setImplementation(m,hook);
}
