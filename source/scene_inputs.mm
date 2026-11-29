#import <simd/simd.h>
#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
static NSMapTable<NSString*,id<MTLTexture>> *textures;
static NSObject *guard;
static NSMapTable<NSString*,id<MTLBuffer>> *buffers;
static void watchBufferLabels(id<MTLDevice> device) {
    auto sample=[device newBufferWithLength:256 options:MTLResourceStorageModeShared];
    Class cls=object_getClass(sample);
    SEL sel=@selector(setLabel:);
    Method method=class_getInstanceMethod(cls,sel);
    IMP original=method_getImplementation(method);
    IMP hook=imp_implementationWithBlock(^(id<MTLBuffer> buffer,NSString *name){
        ((void(*)(id,SEL,id))original)(buffer,sel,name);
        if(!name)return;
        auto key=name.lowercaseString;
        if([key containsString:@"material"] || [key containsString:@"brdf"]){
            @synchronized(guard){
                if(getenv("CONTROL_METALFX_TRACE") && ![buffers objectForKey:key])NSLog(@"[ControlMetalFX] material buffer %@ bytes=%lu",name,(unsigned long)buffer.length);
                [buffers setObject:buffer forKey:key];
            }
        }
    });
    if(!class_addMethod(cls,sel,hook,method_getTypeEncoding(method)))method_setImplementation(method,hook);
}
void watchSceneInputs(id<MTLDevice>d) {
    guard=[NSObject new];textures=[NSMapTable strongToWeakObjectsMapTable];
    buffers=[NSMapTable strongToWeakObjectsMapTable];watchBufferLabels(d);
    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:16 height:16 mipmapped:NO];
    id sample=[d newTextureWithDescriptor:desc];
    Class c=object_getClass(sample); SEL sel=@selector(setLabel:);
    while(class_getSuperclass(c) && class_getInstanceMethod(c,sel)==class_getInstanceMethod(class_getSuperclass(c),sel))c=class_getSuperclass(c);
    Method m=class_getInstanceMethod(c,sel);
    if(!m)return;
    IMP orig=method_getImplementation(m);
    method_setImplementation(m,imp_implementationWithBlock(^(id self,NSString *name){
        ((void(*)(id,SEL,id))orig)(self,sel,name);
        if(!name || ![self conformsToProtocol:@protocol(MTLTexture)])return;
        NSString *n=name.lowercaseString;
        if(getenv("CONTROL_METALFX_TRACE") && ![n containsString:@" - "] && ![n containsString:@"(meshresource)"]){
            auto t=(id<MTLTexture>)self;
            if(t.width>=400 && t.height>=200 && (t.usage & (MTLTextureUsageShaderWrite|MTLTextureUsageRenderTarget)))
                NSLog(@"[ControlMetalFX] writable target %@ %lux%lu fmt=%lu",name,(unsigned long)t.width,(unsigned long)t.height,(unsigned long)t.pixelFormat);
        }
        for(NSString *k in @[@"gbuffer",@"albedo",@"normal",@"roughness",@"smoothness",@"hud",@"hitdistance",@"glossy",@"radiance",@"hitt",@"reflect",@"brdf",@"material"]){
            if(![n containsString:k])continue;
            id<MTLTexture> t=self;
            @synchronized(guard){
                if(getenv("CONTROL_METALFX_TRACE") && ![textures objectForKey:n])NSLog(@"[ControlMetalFX] guide candidate %@ %lux%lu fmt=%lu",name,(unsigned long)t.width,(unsigned long)t.height,(unsigned long)t.pixelFormat);
                [textures setObject:t forKey:n];
            }break;
        }
    }));
}
// Control 1.34 arm64, renderer UUID 4CB0538D-5E02-3961-93C5-54DA27FDEEE1.
#import <mach-o/loader.h>
#import <uuid/uuid.h>
bool readCamera(simd_double4x4 *projection,simd_float4x4 *world){
    using GetView = const void *(*)();
    static GetView getView = []()->GetView{
        for(uint32_t i=0;i<_dyld_image_count();i++){
            const char *name=_dyld_get_image_name(i);
            if(!name || !strstr(name,"/renderer.dylib"))continue;
            const auto *h=(const mach_header_64*)_dyld_get_image_header(i);
            const auto *cmd=(const load_command*)(h+1);
            for(uint32_t j=0;j<h->ncmds;j++){
                if(cmd->cmd==LC_UUID){
                    uuid_string_t uuid;
                    uuid_unparse_upper(((const uuid_command*)cmd)->uuid,uuid);
                    if(strcmp(uuid,"4CB0538D-5E02-3961-93C5-54DA27FDEEE1") &&
                       strcmp(uuid,"E629AA60-F929-3F2B-B021-E3B2F999372F"))return nullptr;
                    void *lib=dlopen(name,RTLD_LAZY|RTLD_NOLOAD);
                    if(!lib)return nullptr;
                    auto fn=(GetView)dlsym(lib,"_ZN4rend16ScopedGlobalView14getCurrentViewEv");
                    dlclose(lib);
                    return fn;
                }
                cmd=(const load_command*)((const char*)cmd+cmd->cmdsize);
            }
        }
        return nullptr;
    }();
    const char *view=getView?(const char*)getView():nullptr;
    if(!view)return false;
    memcpy(projection,view+0xe0,sizeof(*projection));
    if(world){
        double m[12];memcpy(m,view+0x20,sizeof(m));
        for(unsigned c=0;c<4;++c)world->columns[c]=simd_make_float4(m[c*3],m[c*3+1],m[c*3+2],c==3);
        for(unsigned c=0;c<3;++c)if(fabs(simd_length(world->columns[c].xyz)-1)>.01)return false;
    }
    return true;
}

id<MTLTexture> currentHudTexture(){
    @synchronized(guard){
        return [textures objectForKey:@"rendererx86::pseparatehudcolortarget"];
    }
}

bool readProjection(simd_double4x4 *p){return readCamera(p,nullptr);}
id<MTLTexture> sceneTexture(NSString *key){
    @synchronized(guard){return [textures objectForKey:key];}
}
id<MTLBuffer> sceneMaterials(){
    @synchronized(guard){return [buffers objectForKey:@"materialidmanager::m_pentrydatapart1 (renderer)"];}
}
