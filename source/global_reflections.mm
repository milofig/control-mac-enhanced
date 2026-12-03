#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <atomic>
#include <dlfcn.h>
#include <cstring>
#include <cmath>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <uuid/uuid.h>

struct Groups { int x,y,z; };
struct Parameters { uint32_t history,mode; };
struct Camera { float clipToView[16],viewToWorld[16],lighting[4]; };
extern "C" void stockDispatch(void *,Groups) asm("__ZN3d3d10DeviceUtil8dispatchERNS_11DeviceStateEN1m15Vector3TemplateIiEE");
extern "C" void stockBind(void *,uint64_t,void *) asm("__ZN3d3d13ShaderTexture16setNativeTextureENS_12ResourceTypeEPNS_13NativeTextureE");
extern "C" void *g_pD3DImmediateDeviceContext;
extern "C" void **activeList() asm("__ZTW27g_pD3DDeferredDeviceContext");
extern "C" void beginNativeCompute(void *) asm("__ZN3d3d11CommandList16beginComputePassEv");
extern "C" void endNativeEncoder(void *) asm("__ZN3d3d11CommandList11endEncodingEv");

static uintptr_t renderer;
static std::atomic<bool> preference{false};
static const int *quality;
static const bool *nativeRT;
static uintptr_t colorSite, hitSite, shadeSite, filterSite, secondFilterSite;

static std::atomic<bool> allowed{false};
static bool optionsEnabled(){return allowed.load(std::memory_order_acquire);}
bool enhancedGlobalSupported(){return optionsEnabled();}
bool enhancedGlobalEnabled(){return preference.load();}
void setEnhancedGlobal(bool enabled){
    if(!optionsEnabled())return;
    preference.store(enabled);
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:@"ControlEnhancedGlobalReflections"];
}
static bool selected(){
    if(!optionsEnabled() || !preference.load())return false;
    int q=__atomic_load_n(quality,__ATOMIC_RELAXED);
    return (q==1 || q==2) && !__atomic_load_n(nativeRT,__ATOMIC_RELAXED);
}
static NSObject *registryLock;
static NSMapTable<NSString *,id<MTLTexture>> *textures;
static NSMapTable<NSNumber *, id<MTLBuffer>> *gpuBuffers;
static thread_local void *nativeColor;
static thread_local void *nativeHit;
static thread_local bool snapReady;
static thread_local unsigned nativePhase;
static thread_local bool shadePublished,filterPublished;

@interface ResolveState : NSObject
@property(nonatomic,strong) id<MTLComputePipelineState> project;
@property(nonatomic,strong) id<MTLComputePipelineState> prepare;
@property(nonatomic,strong) id<MTLComputePipelineState> resolve;
@property(nonatomic,strong) id<MTLTexture> rawSSR;
@property(nonatomic,strong) id<MTLTexture> rawSDF;
@property(nonatomic,strong) id<MTLTexture> traced;
@property(nonatomic,strong) id<MTLTexture> material;
@property(nonatomic,strong) id<MTLTexture> g1;
@property(nonatomic,strong) id<MTLTexture> g2;
@property(nonatomic,strong) id<MTLTexture> depth;
@property(nonatomic,strong) id<MTLTexture> sky;
@property(nonatomic,strong) id<MTLTexture> nativeOutput;
@property(nonatomic,strong) id<MTLBuffer> materials;
@property(nonatomic,strong) id<MTLBuffer> probe;
@property(nonatomic,weak) id<MTLCommandBuffer> resolvedBuffer;
@property(nonatomic) bool cameraValid;
@property(nonatomic) Camera camera;
@property(nonatomic,strong) id<MTLTexture> ssr;
@property(nonatomic,strong) id<MTLTexture> result;
@property(nonatomic,strong) id<MTLBuffer> oldHistory;
@property(nonatomic,strong) id<MTLBuffer> nextHistory;
@property(nonatomic,strong) id<MTLCommandQueue> queue;
@property(nonatomic,strong) id<MTLFence> privateFence;
@property(nonatomic) NSUInteger frames;
@property(nonatomic) int previousMode;
@property(nonatomic,weak) id<MTLCommandBuffer> snapshotBuffer;
@end
@implementation ResolveState
@end
static ResolveState *state;

template<class T> static T field(const void *p,size_t offset){
    T v{};memcpy(&v,static_cast<const unsigned char *>(p)+offset,sizeof(v));return v;
}
template<class T> static T objectField(const void *p,size_t offset){
    return (__bridge T)field<void *>(p,offset);
}
static uintptr_t verifiedImage(const char *suffix,const char *uuid){
    for(uint32_t i=0;i<_dyld_image_count();++i){
        const char *name=_dyld_get_image_name(i);
        if(!name || !strstr(name,suffix))continue;
        const auto header=reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(i));
        if(!header || header->magic!=MH_MAGIC_64)continue;
        auto cmd=reinterpret_cast<const load_command *>(header+1);
        for(unsigned j=0;j<header->ncmds;++j){
            if(cmd->cmd==LC_UUID){
                char text[37];
                uuid_unparse_upper(reinterpret_cast<const uuid_command *>(cmd)->uuid,text);
                if(!strcmp(text,uuid)) return reinterpret_cast<uintptr_t>(header);
            }
            cmd=reinterpret_cast<const load_command *>(reinterpret_cast<const char *>(cmd)+cmd->cmdsize);
        }
    }
    return 0;
}
static bool labelIsSource(NSString *key){
    return [key containsString:@"m_pshadowbuffer"] ||
      [key containsString:@"m_pvelocitygeometrybuffer"] ||
      [key containsString:@"hit position texture"] ||
      [key containsString:@"m_pscreenreflection"] || [key containsString:@"brdf"] || [key containsString:@"sky reflection"];
}
static void observeLabels(id<MTLDevice> device){
    auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:16 height:16 mipmapped:NO];
    auto sample=[device newTextureWithDescriptor:d];
    Class cls=object_getClass(sample);
    SEL selector=@selector(setLabel:);
    while(class_getSuperclass(cls)&&class_getInstanceMethod(cls,selector)==class_getInstanceMethod(class_getSuperclass(cls),selector))
        cls=class_getSuperclass(cls);
    Method m=class_getInstanceMethod(cls,selector);
    if(!m)return;
    IMP original=method_getImplementation(m);
    auto hook=imp_implementationWithBlock(^(id<MTLTexture> object,NSString *label){
        ((void(*)(id,SEL,id))original)(object,selector,label);
        NSString *key=label.lowercaseString;
        if(!labelIsSource(key) || ![object conformsToProtocol:@protocol(MTLTexture)])return;
        @synchronized(registryLock){
            [textures setObject:object forKey:key];

        }
    });
    method_setImplementation(m,hook);
}
static id<MTLTexture> source(NSString *contains, MTLPixelFormat format, id<MTLTexture> target){
    @synchronized(registryLock){
        for(NSString *label in textures){
            if(![label containsString:contains])continue;
            auto t=[textures objectForKey:label];
            if(!t || t.pixelFormat!=format || t.width!=target.width || t.height!=target.height ||
               t.sampleCount!=1 || [t isAliasable] || t.storageMode==MTLStorageModeMemoryless)continue;
            return t;
        }
    }
    return nil;
}
static void *commandList(){
    auto slot=activeList();
    return slot && *slot?*slot:g_pD3DImmediateDeviceContext;
}
static id<MTLCommandBuffer> activeBuffer(void *list){
    if(!list)return nil;
    auto cb=objectField<id<MTLCommandBuffer>>(list,0x1408);
    return cb && cb.status<=MTLCommandBufferStatusEnqueued?cb:nil;
}
static id<MTLFence> commandFence(void *list){
    return list && field<unsigned char>(list,0x1433)==1?objectField<id<MTLFence>>(list,0x1480):nil;
}
static bool setup(id<MTLCommandBuffer> cb,id<MTLTexture> target){
    if(!state.prepare){
        static bool attempted;
        if(attempted)return false;
        attempted=true;
        NSError *error=nil;
        NSString *sourceText =
#include "global_reflections_shader.hpp"
        ;
        auto library=sourceText?[cb.device newLibraryWithSource:sourceText options:nil error:&error]:nil;
        auto make=^id<MTLComputePipelineState>(NSString *name){
            auto fn=[library newFunctionWithName:name];
            NSError *failure=nil;
            auto ps=fn?[cb.device newComputePipelineStateWithFunction:fn error:&failure]:nil;
            if(!ps)NSLog(@"[AW2Port] missing pipeline %@ %@ %@",name,error,failure);
            return ps;
        };
        state.project=make(@"projectProbe");
        state.prepare=make(@"prepareRadiance");
        state.resolve=make(@"resolveRadiance");
    }
    if(!state.project || !state.prepare || !state.resolve)return false;
    if(state.queue!=cb.commandQueue || state.ssr.width!=target.width || state.ssr.height!=target.height){
        auto tex=^id<MTLTexture>(MTLPixelFormat format){
            auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:target.width height:target.height mipmapped:NO];
            d.storageMode=MTLStorageModePrivate;
            d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
            return [cb.device newTextureWithDescriptor:d];
        };
        state.ssr=tex(target.pixelFormat);
        state.result=tex(target.pixelFormat);
        state.rawSSR=tex(MTLPixelFormatRGBA16Float);
        state.rawSDF=tex(MTLPixelFormatRGBA16Float);
        state.traced=tex(MTLPixelFormatRGBA16Float);
        state.material=tex(MTLPixelFormatRGBA16Float);
        NSUInteger bytes=target.width*target.height*32;
        state.oldHistory=[cb.device newBufferWithLength:bytes options:MTLResourceStorageModePrivate];
        state.nextHistory=[cb.device newBufferWithLength:bytes options:MTLResourceStorageModePrivate];
        state.probe=[cb.device newBufferWithLength:9*16 options:MTLResourceStorageModePrivate];
        state.queue=cb.commandQueue;
        state.privateFence=[cb.device newFence];
        state.frames=0;
    }
    return state.ssr && state.result && state.rawSSR && state.rawSDF && state.traced && state.material &&
        state.oldHistory && state.nextHistory && state.probe && state.privateFence;
}
static void copy(id<MTLBlitCommandEncoder> encoder,id<MTLTexture> in,id<MTLTexture> out){
    [encoder copyFromTexture:in sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
        sourceSize:MTLSizeMake(in.width,in.height,1) toTexture:out destinationSlice:0
        destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
}
static bool publishNativeWrites(void *list,id<MTLFence> fence){
    auto compute=objectField<id<MTLComputeCommandEncoder>>(list,0x1420);
    if(compute){[compute updateFence:fence];return true;}
    auto render=objectField<id<MTLRenderCommandEncoder>>(list,0x1410);
    if(render){[render updateFence:fence afterStages:MTLRenderStageFragment];return true;}
    auto blit=objectField<id<MTLBlitCommandEncoder>>(list,0x1418);
    if(blit){[blit updateFence:fence];return true;}
    return false;
}
static void resumeNative(void *list,id<MTLFence> native,id<MTLFence> fence){
    if(native)return;
    beginNativeCompute(list);
    auto enc=objectField<id<MTLComputeCommandEncoder>>(list,0x1420);
    if(enc)[enc waitForFence:fence];
}
static void snapshot(){
    snapReady=false;
    auto target=nativeColor?objectField<id<MTLTexture>>(nativeColor,0x90):nil;
    auto list=commandList();
    auto cb=activeBuffer(list);
    auto native=commandFence(list);
    if(!cb || !target || [target isAliasable] || target.pixelFormat!=MTLPixelFormatRG11B10Float){
        static unsigned misses;
        if((misses++%240)==0)NSLog(@"[FullSSR] no snapshot cb=%d raw=%@ status=%lu target=%@ alias=%d",cb!=nil,list?objectField<id<MTLCommandBuffer>>(list,0x1408):nil,list?(unsigned long)objectField<id<MTLCommandBuffer>>(list,0x1408).status:999ul,target.label,[target isAliasable]);
        return;
    }
    if(!setup(cb,target))return;
    auto fence=native?:state.privateFence;
    const bool published=native || (fence && publishNativeWrites(list,fence));
    if(!fence || (!published && target.hazardTrackingMode==MTLHazardTrackingModeUntracked)){
        static bool logged;
        if(!logged){logged=true;NSLog(@"[FullSSR] snapshot waiting for native encoder, hazard=%lu",(unsigned long)target.hazardTrackingMode);}
        return;
    }
    endNativeEncoder(list);
    auto enc=[cb blitCommandEncoder]; if(!enc)return;
    enc.label=@"Global Reflections – preserve native SSR";
    if(published)[enc waitForFence:fence];
    copy(enc,target,state.ssr);
    if(fence)[enc updateFence:fence];
    [enc endEncoding];
    resumeNative(list,native,fence);
    snapReady=true;
    state.snapshotBuffer=cb;
}
static id<MTLTexture> brdfLookup(){
    @synchronized(registryLock){
        for(NSString *name in textures)
            if([name containsString:@"m_penvbrdf"]){
                auto t=[textures objectForKey:name];
                if(t && t.width==64 && t.height==64 && ![t isAliasable]) return t;
            }
    }
    return nil;
}
static id<MTLTexture> skyLookup(){
    @synchronized(registryLock){
        for(NSString *name in textures)
            if([name hasPrefix:@"sky reflection cube"]){
                auto t=[textures objectForKey:name];
                if(t && t.textureType==MTLTextureTypeCubeArray && ![t isAliasable])return t;
            }
    }
    return nil;
}
static void finish(){
    auto target=nativeColor?objectField<id<MTLTexture>>(nativeColor,0x90):nil;
    auto hit=nativeHit?objectField<id<MTLTexture>>(nativeHit,0x60):nil;
    auto list=commandList();
    auto cb=activeBuffer(list);
    auto native=commandFence(list);
    auto fence=native?:state.privateFence;
    auto packed=source(@"m_pshadowbuffer",MTLPixelFormatR32Uint,target);
    auto velocity=source(@"m_pvelocitygeometrybuffer",MTLPixelFormatRG16Float,target);
    auto brdf=brdfLookup();
    auto g1=state.g1;auto g2=state.g2;auto depth=state.depth;auto sky=state.sky?:skyLookup();auto materials=state.materials;
    Camera camera=state.camera;
    static unsigned reports;
    if((reports++%240)==0)
        NSLog(@"[AW2Port] shade snapshot=%d camera=%d g1=%@ g2=%@ depth=%@ sky=%@ LUT=%@ material=%@ conf=%@ hit=%@ motion=%@ env=%.4f",
            snapReady,state.cameraValid,g1.label,g2.label,depth.label,sky.label,brdf.label,materials.label,
            packed.label,hit.label,velocity.label,camera.lighting[0]);
    if(!snapReady || !cb || cb!=state.snapshotBuffer || !state.cameraValid || !g1 || !g2 || !depth ||
       !sky || !materials || !brdf || !packed || !velocity || !hit || !fence ||
       hit.width!=target.width || hit.height!=target.height || depth.width!=target.width ||
       depth.height!=target.height || g1.width!=target.width || g2.width!=target.width){
        state.frames=0;return;
    }
    constexpr int mode=12;
    if(state.previousMode!=mode){state.previousMode=mode;state.frames=0;}
    if(!native && !shadePublished && !publishNativeWrites(list,fence)) {state.frames=0;return;}
    endNativeEncoder(list);
    auto enc=[cb computeCommandEncoder];
    if(!enc){state.frames=0;return;}
    enc.label=@"Enhanced Global Reflections – probe, raw radiance, resolve, material";
    [enc waitForFence:fence];
    const Parameters params={(uint32_t)(state.frames>0),(uint32_t)mode};
    camera.lighting[2]=float(materials.length/8);
    [enc setComputePipelineState:state.project];
    [enc setTexture:sky atIndex:0];
    [enc setBuffer:state.probe offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(9,1,1) threadsPerThreadgroup:MTLSizeMake(9,1,1)];
    [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [enc setComputePipelineState:state.prepare];
    id<MTLTexture> prepare[]={state.ssr,target,packed,hit,g1,g2,depth,sky,brdf,state.rawSSR,state.rawSDF,state.material,state.traced};
    for(unsigned i=0;i<13;++i)[enc setTexture:prepare[i] atIndex:i];
    [enc setBuffer:materials offset:0 atIndex:0];
    [enc setBuffer:state.probe offset:0 atIndex:1];
    [enc setBytes:&camera length:sizeof(camera) atIndex:2];
    [enc setBytes:&params length:sizeof(params) atIndex:4];
    const auto grid=MTLSizeMake(target.width,target.height,1), group=MTLSizeMake(8,8,1);
    [enc dispatchThreads:grid threadsPerThreadgroup:group];
    [enc memoryBarrierWithScope:MTLBarrierScopeTextures];
    [enc setComputePipelineState:state.resolve];
    id<MTLTexture> resolve[]={state.rawSSR,state.rawSDF,state.material,packed,hit,velocity,g1,state.result,state.traced};
    for(unsigned i=0;i<9;++i)[enc setTexture:resolve[i] atIndex:i];
    [enc setBuffer:state.oldHistory offset:0 atIndex:0];
    [enc setBuffer:state.nextHistory offset:0 atIndex:1];
    [enc setBytes:&params length:sizeof(params) atIndex:2];
    [enc dispatchThreads:grid threadsPerThreadgroup:group];
    [enc updateFence:fence];[enc endEncoding];
    resumeNative(list,native,fence);
    auto old=state.oldHistory;state.oldHistory=state.nextHistory;state.nextHistory=old;
    state.resolvedBuffer=cb;
    if(state.frames++==0)
        [cb addCompletedHandler:^(id<MTLCommandBuffer> done){
            NSLog(@"[Global Reflections] resolve completed status=%lu error=%@",(unsigned long)done.status,done.error);
        }];
}
static void deliver(){
    auto list=commandList();
    auto cb=activeBuffer(list);
    auto native=commandFence(list);
    auto fence=native?:state.privateFence;
    auto out=state.nativeOutput;
    if(!cb || cb!=state.resolvedBuffer || !fence || !out || [out isAliasable] ||
       out.width!=state.result.width || out.height!=state.result.height ||
       out.pixelFormat!=state.result.pixelFormat)return;
    if(!native && !filterPublished && !publishNativeWrites(list,fence))return;
    endNativeEncoder(list);
    auto enc=[cb blitCommandEncoder];if(!enc)return;
    enc.label=@"Enhanced Global Reflections – publish material-shaded reflection radiance";
    [enc waitForFence:fence];copy(enc,state.result,out);
    [enc updateFence:fence];[enc endEncoding];
    resumeNative(list,native,fence);
    static unsigned frames;
    if((frames++%120)==0)NSLog(@"[AW2Port] delivered to %@",out.label);
    state.resolvedBuffer=nil;
}
static void keepBinding(void *self,uint64_t resource,void *native){
    uintptr_t from=reinterpret_cast<uintptr_t>(__builtin_extract_return_addr(__builtin_return_address(0)));
    stockBind(self,resource,native);
    if(!optionsEnabled())return;
    if(from==colorSite)nativeColor=native;
    if(from==hitSite)nativeHit=native;
}
static void keepDispatch(void *context,Groups groups){
    uintptr_t from=reinterpret_cast<uintptr_t>(__builtin_extract_return_addr(__builtin_return_address(0)));
    const bool scoped=selected();
    static std::atomic<unsigned> first{0};
    if(optionsEnabled() && (from==shadeSite || from==filterSite || from==secondFilterSite)){
        unsigned mask=from==shadeSite?1u:from==filterSite?2u:4u;
        if(!(first.fetch_or(mask)&mask))
            NSLog(@"[Global Reflections] stage %u quality=%d rt=%d selected=%d",mask,*quality,*nativeRT,scoped);
    }
    if(scoped && from==shadeSite){
        state.resolvedBuffer=nil;
        state.cameraValid=false;
        state.g1=nil;state.g2=nil;state.depth=nil;state.sky=nil;state.materials=nil;
        snapshot();
        shadePublished=false;nativePhase=2;
        stockDispatch(context,groups);
        nativePhase=0;finish();
        nativeColor=nullptr;nativeHit=nullptr;snapReady=false;
        return;
    }
    if(scoped && (from==filterSite || from==secondFilterSite)){
        state.nativeOutput=nil;filterPublished=false;nativePhase=3;
        stockDispatch(context,groups);
        nativePhase=0;deliver();
        return;
    }
    if(optionsEnabled() && !scoped && from==shadeSite){state.frames=0;state.resolvedBuffer=nil;}
    stockDispatch(context,groups);
}
static Method encoderMethod(Class cls,SEL selector){
    while(class_getSuperclass(cls)&&class_getInstanceMethod(cls,selector)==class_getInstanceMethod(class_getSuperclass(cls),selector))
        cls=class_getSuperclass(cls);
    return class_getInstanceMethod(cls,selector);
}
static void track(id<MTLResource> resource){
    if([resource conformsToProtocol:@protocol(MTLTexture)]){
        auto t=(id<MTLTexture>)resource;auto label=t.label;
        if(nativePhase==2 && t.pixelFormat==MTLPixelFormatRGBA8Unorm && t.width==state.ssr.width && t.height==state.ssr.height){
            if(!state.g1)state.g1=t;
            else if(!state.g2 && t!=state.g1)state.g2=t;
        }
        if(nativePhase==2 && [label hasPrefix:@"Managed Depth Buffer"])state.depth=t;
        if(nativePhase==2 && t.textureType==MTLTextureTypeCubeArray && [label hasPrefix:@"Sky reflection cube"])state.sky=t;
        if(nativePhase==3 && [label containsString:@"m_pScreenReflections"] && [label hasSuffix:@"UAV"])state.nativeOutput=t;
    }else if(nativePhase==2 && [resource conformsToProtocol:@protocol(MTLBuffer)]){
        auto b=(id<MTLBuffer>)resource;
        if([b.label hasPrefix:@"MaterialIDManager::m_pEntryDataPart1"])state.materials=b;
    }
}
static void recordBuffer(id<MTLBuffer> buffer){
    if(!buffer || !buffer.contents || buffer.length<128)return;
    @synchronized(registryLock){ [gpuBuffers setObject:buffer forKey:@(buffer.gpuAddress)]; }
}
static id<MTLBuffer> bufferFor(uint64_t address,NSUInteger length, NSUInteger *offset){
    @synchronized(registryLock){
        for(NSNumber *key in gpuBuffers){
            uint64_t base=key.unsignedLongLongValue;
            if(address<base)continue;
            auto b=[gpuBuffers objectForKey:key];
            if(b && address-base<=b.length && length<=b.length-(address-base)){
                *offset=address-base;return b;
            }
        }
    }
    return nil;
}
static void observeDevice(id<MTLDevice> device){
    Class cls=object_getClass(device);
    SEL alloc=@selector(newBufferWithLength:options:);
    Method m=encoderMethod(cls,alloc);
    IMP original=method_getImplementation(m);
    method_setImplementation(m,imp_implementationWithBlock(^id<MTLBuffer>(id self, NSUInteger len, MTLResourceOptions options){
        auto b=((id<MTLBuffer>(*)(id,SEL,NSUInteger,MTLResourceOptions))original)(self,alloc,len,options);
        recordBuffer(b);return b;
    }));
    SEL copy=@selector(newBufferWithBytes:length:options:);
    Method bm=encoderMethod(cls,copy);
    IMP originalCopy=method_getImplementation(bm);
    method_setImplementation(bm,imp_implementationWithBlock(^id<MTLBuffer>(id self,const void *bytes,NSUInteger len,MTLResourceOptions options){
        auto b=((id<MTLBuffer>(*)(id,SEL,const void*,NSUInteger,MTLResourceOptions))originalCopy)(self,copy,bytes,len,options);
        recordBuffer(b);return b;
    }));
    SEL nocopy=@selector(newBufferWithBytesNoCopy:length:options:deallocator:);
    Method nm=encoderMethod(cls,nocopy);
    IMP originalNoCopy=method_getImplementation(nm);
    method_setImplementation(nm,imp_implementationWithBlock(^id<MTLBuffer>(id self,void *bytes, NSUInteger len, MTLResourceOptions options,void (^release)(void*,NSUInteger)){
        auto b=((id<MTLBuffer>(*)(id,SEL,void*,NSUInteger,MTLResourceOptions,void (^)(void*,NSUInteger)))originalNoCopy)(self,nocopy,bytes,len,options,release);
        recordBuffer(b);return b;
    }));
}
static void observeBindings(id<MTLComputeCommandEncoder> enc){
    Class cls=object_getClass(enc);
    SEL many=@selector(useResources:count:usage:);
    Method rm=encoderMethod(cls,many);
    IMP orig=method_getImplementation(rm);
    method_setImplementation(rm,imp_implementationWithBlock(^(id self,const id<MTLResource> *items,NSUInteger count,MTLResourceUsage usage){
        if(nativePhase)for(NSUInteger i=0;i<count;++i)track(items[i]);
        ((void(*)(id,SEL,const id<MTLResource> *,NSUInteger,MTLResourceUsage))orig)(self,many,items,count,usage);
    }));
    SEL one=@selector(useResource:usage:);
    Method om=encoderMethod(cls,one);
    IMP originalOne=method_getImplementation(om);
    method_setImplementation(om,imp_implementationWithBlock(^(id self,id<MTLResource> item,MTLResourceUsage usage){
        if(nativePhase)track(item);
        ((void(*)(id,SEL,id<MTLResource>,MTLResourceUsage))originalOne)(self,one,item,usage);
    }));
    SEL setBytes=@selector(setBytes:length:atIndex:);
    Method sm=encoderMethod(cls,setBytes);
    IMP originalBytes=method_getImplementation(sm);
    method_setImplementation(sm,imp_implementationWithBlock(^(id self,const void *data,NSUInteger len,NSUInteger index){
        if(nativePhase==2 && index==2 && len==64){
            const auto root=static_cast<const uint64_t *>(data);
            NSUInteger sysOff=0, envOff=0;
            auto sys=bufferFor(root[2],288,&sysOff);
            auto env=bufferFor(root[3],264,&envOff);
            if(sys && env){
                const auto base=(const char *)sys.contents+sysOff;
                Camera camera={};
                memcpy(camera.clipToView,base+224,64);
                memcpy(camera.viewToWorld,base+96,64);
                const auto envValues=(const float *)((const char *)env.contents+envOff);
                camera.lighting[0]=fmaxf(envValues[61],envValues[63]*.14f);
                camera.lighting[1]=.30f;
                static unsigned logged;
                if((logged++%480)==0){
                    const auto f=(const float *)((const char *)env.contents+envOff);
                    NSLog(@"[AW2Port] deferred env %.4f %.4f %.4f %.4f %.4f %.4f proj [%.4f %.4f %.4f %.4f]",
                          f[59],f[60],f[61],f[62],f[63],f[65],camera.clipToView[0],
                          camera.clipToView[5],camera.clipToView[14],camera.clipToView[15]);
                }
                state.camera=camera;
                state.cameraValid=std::isfinite(camera.clipToView[0]) && fabs(camera.clipToView[0])>.01f && std::isfinite(camera.lighting[0]);
            }
        }
        ((void(*)(id,SEL,const void *,NSUInteger,NSUInteger))originalBytes)(self,setBytes,data,len,index);
    }));
}
static void observeComputeEnd(id<MTLDevice> device){
    auto q=[device newCommandQueue];
    auto cb=[q commandBuffer];
    auto enc=[cb computeCommandEncoder];
    Class cls=object_getClass(enc);SEL sel=@selector(endEncoding);
    Method m=class_getInstanceMethod(cls,sel);
    IMP original=method_getImplementation(m);
    auto hook=imp_implementationWithBlock(^(id<MTLComputeCommandEncoder> active){
        if(nativePhase && state.privateFence){
            [active updateFence:state.privateFence];
            if(nativePhase==3)filterPublished=true;
            if(nativePhase==2)shadePublished=true;
        }
        ((void(*)(id,SEL))original)(active,sel);
    });
    if(!class_addMethod(cls,sel,hook,method_getTypeEncoding(m)))method_setImplementation(m,hook);
    [enc endEncoding];
}
__attribute__((used,section("__DATA,__interpose")))
static const struct {const void *replacement,*original;} hooks[]={
    {(const void *)keepBinding,(const void *)stockBind},
    {(const void *)keepDispatch,(const void *)stockDispatch},
};
__attribute__((constructor)) static void setupFull(){
    @autoreleasepool{
#ifdef CONTROL_STORE_BUILD
        renderer=verifiedImage("/renderer.dylib","E629AA60-F929-3F2B-B021-E3B2F999372F");
        if(!renderer || !verifiedImage("/d3d.dylib","D0D563E2-BBA1-30AB-ACDD-D698D92E5545"))return;
        colorSite=renderer+0x20a490;hitSite=renderer+0x20a938;shadeSite=renderer+0x20a9f4;
        filterSite=renderer+0x254a70;secondFilterSite=renderer+0x255bf8;
#else
        renderer=verifiedImage("/renderer.dylib","4CB0538D-5E02-3961-93C5-54DA27FDEEE1");
        if(!renderer || !verifiedImage("/d3d.dylib","F273B828-F497-3587-803A-F0EE1CA26442"))return;
        colorSite=renderer+0x20cad0;hitSite=renderer+0x20cfac;shadeSite=renderer+0x20d064;
        filterSite=renderer+0x257a28;secondFilterSite=renderer+0x258ba8;
#endif
        // Both pinned drawSDFReflections routines load the quality value at +0xc0.
        auto option=(const char*)dlsym(RTLD_DEFAULT,"_ZN4rend11eSDFQualityE");
        quality=option?reinterpret_cast<const int*>(option+0xc0):nullptr;
        nativeRT=(const bool*)dlsym(RTLD_DEFAULT,"g_bRaytracingEnableReflections");
        if(!quality || !nativeRT)return;
#ifdef CONTROL_STORE_BUILD
        // These import slots belong to the UUID-checked App Store renderer.
        // The signed executable may keep its stock bindings even after loading the mod.
        if(*(void *const *)(renderer+0x8812d0)!=(void *)keepDispatch ||
           *(void *const *)(renderer+0x881500)!=(void *)keepBinding){
            NSLog(@"[Global Reflections] native App Store bindings active; enhancement unavailable");
            return;
        }
#endif
        preference.store([NSUserDefaults.standardUserDefaults boolForKey:@"ControlEnhancedGlobalReflections"]);
        textures=[NSMapTable strongToWeakObjectsMapTable];
        registryLock=[NSObject new];gpuBuffers=[NSMapTable strongToWeakObjectsMapTable];state=[ResolveState new];
        auto device=MTLCreateSystemDefaultDevice();
        observeDevice(device);
        observeLabels(device);
        observeComputeEnd(device);
        auto probeQueue=[device newCommandQueue];
        auto probe=[[probeQueue commandBuffer] computeCommandEncoder];
        observeBindings(probe);
        [probe endEncoding];
        allowed.store(true,std::memory_order_release);


    }
}
