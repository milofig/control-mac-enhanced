#import <objc/runtime.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#include <atomic>

id<CAMetalDrawable> physicalSurface(CAMetalLayer *layer);
static char poolKey;
@interface ControlRenderSurface : NSObject<CAMetalDrawable>
@property(nonatomic,strong) CAMetalLayer *layer;
@property(nonatomic,strong) id<MTLTexture> texture;
@property(nonatomic) NSUInteger drawableID;
@property(nonatomic) CFTimeInterval presentedTime;
@property(nonatomic,strong) NSMutableArray *handlers;
-(id<CAMetalDrawable>)resolve:(id<MTLCommandBuffer>)cb;
@end
@implementation ControlRenderSurface
-(void)addPresentedHandler:(MTLDrawablePresentedHandler)block{
    @synchronized(self){[self.handlers addObject:[block copy]];}
}
-(id<CAMetalDrawable>)resolve:(id<MTLCommandBuffer>)cb{
    auto drawable=physicalSurface(self.layer);
    auto src=self.texture,dst=drawable.texture;
    if(!dst || src.width!=dst.width || src.height!=dst.height || src.pixelFormat!=dst.pixelFormat)return nil;
    auto enc=[cb blitCommandEncoder];[enc copyFromTexture:src toTexture:dst];[enc endEncoding];
    [drawable addPresentedHandler:^(id<MTLDrawable>d){
        NSArray *callbacks;
        @synchronized(self){self.presentedTime=d.presentedTime;callbacks=[self.handlers copy];[self.handlers removeAllObjects];}
        for(MTLDrawablePresentedHandler h in callbacks)h(self);
    }];
    return drawable;
}
-(void)directPresent:(double)t minimum:(BOOL)minimum{
    auto q=[self.texture.device newCommandQueue];auto cb=[q commandBuffer];auto dr=[self resolve:cb];
    if(dr){if(minimum)[cb presentDrawable:dr afterMinimumDuration:t];else if(t>0)[cb presentDrawable:dr atTime:t];else [cb presentDrawable:dr];}[cb commit];
}
-(void)present{[self directPresent:0 minimum:NO];}
-(void)presentAtTime:(CFTimeInterval)t{[self directPresent:t minimum:NO];}
-(void)presentAfterMinimumDuration:(CFTimeInterval)t{[self directPresent:t minimum:YES];}
-(void)dealloc{
    @synchronized(_layer){
        NSMutableArray *pool=objc_getAssociatedObject(_layer,&poolKey);
        if(_texture && pool && pool.count<3)[pool addObject:_texture];
    }
}
@end
id<CAMetalDrawable> renderSurface(CAMetalLayer *layer){
    auto size=layer.drawableSize;
    if(size.width<1 || size.height<1)return nil;
    id<MTLTexture> t=nil;
    @synchronized(layer){
        NSMutableArray *pool=objc_getAssociatedObject(layer,&poolKey);
        if(!pool){pool=[NSMutableArray new];objc_setAssociatedObject(layer,&poolKey,pool,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
        while(pool.count){t=pool.lastObject;[pool removeLastObject];if(t.width==(NSUInteger)size.width && t.height==(NSUInteger)size.height && t.pixelFormat==layer.pixelFormat)break;t=nil;}
    }
    if(!t){
        auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:layer.pixelFormat width:size.width height:size.height mipmapped:NO];
        desc.storageMode=MTLStorageModePrivate;desc.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite|MTLTextureUsagePixelFormatView;
        t=[layer.device newTextureWithDescriptor:desc];t.label=@"Control engine back buffer";
    }
    if(!t)return nil;
    static std::atomic<NSUInteger> sequence{1};
    auto s=[ControlRenderSurface new];s.layer=layer;s.texture=t;s.handlers=[NSMutableArray new];s.drawableID=sequence.fetch_add(1);return s;
}
id<CAMetalDrawable> resolveRenderSurface(id<CAMetalDrawable> dr,id<MTLCommandBuffer> cb){
    return [dr isKindOfClass:ControlRenderSurface.class]?[(ControlRenderSurface *)dr resolve:cb]:dr;
}
bool isEngineSurface(id dr){return [dr isKindOfClass:ControlRenderSurface.class];}
void notifyEngineSurface(id dr,id<MTLDrawable> shown){
    ControlRenderSurface *s=dr;NSArray *handlers;
    @synchronized(s){s.presentedTime=shown.presentedTime;handlers=[s.handlers copy];[s.handlers removeAllObjects];}
    for(MTLDrawablePresentedHandler h in handlers)h(s);
}
