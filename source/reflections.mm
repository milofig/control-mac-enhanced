#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#include <atomic>
#include <initializer_list>
#include <unistd.h>

// The renderer reads this process-wide byte before applying its depth-of-field pass.
static bool *depthOfFieldFlag(){
    static bool *flag=(bool *)dlsym(RTLD_DEFAULT,"_ZN4rend13RenderOptions18RenderDepthOfFieldE");
    return flag;
}
bool depthOfFieldSupported(){return depthOfFieldFlag()!=nullptr;}
static std::atomic<bool>& depthOfFieldPreference(){
    static std::atomic<bool> enabled{[](){
        id value=[NSUserDefaults.standardUserDefaults objectForKey:@"ControlDepthOfField"];
        return value ? (bool)[value boolValue] : true;
    }()};
    return enabled;
}
bool depthOfFieldEnabled(){return depthOfFieldPreference().load();}
static std::atomic<bool> restoreDepthOfField;
void setDepthOfField(bool enabled){
    depthOfFieldPreference().store(enabled);
    if(enabled)restoreDepthOfField.store(true);
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:@"ControlDepthOfField"];
}
void updateDepthOfField(){
    bool *flag=depthOfFieldFlag();
    if(!flag)return;
    bool restore=restoreDepthOfField.exchange(false);
    bool enabled=depthOfFieldEnabled();
    if(!enabled || restore)__atomic_store_n(flag,enabled,__ATOMIC_RELAXED);
}

static std::atomic<bool> upscalingEnabled;
void reflectionUpscaling(bool enabled){upscalingEnabled.store(enabled);}
static bool metalFXEnabled(){return upscalingEnabled.load();}
static NSString *passesKey(bool upscaling){
    return upscaling?@"ControlSmoothingWithMetalFX":@"ControlSmoothingWithoutMetalFX";
}
static bool allowed(int passes){return passes==0 || passes==1 || passes==2 || passes==4;}
static int savedPasses(bool upscaling){
    auto prefs=NSUserDefaults.standardUserDefaults;
    auto value=[prefs objectForKey:passesKey(upscaling)];
    if([value isKindOfClass:NSNumber.class] && allowed([value intValue]))return [value intValue];
    if(upscaling)return 0;
    auto medium=[prefs objectForKey:@"ControlMetalFXMediumReflections"];
    return medium && ![medium boolValue]?4:2;
}
static std::atomic<int>& passChoice(bool upscaling){
    static std::atomic<int> on{savedPasses(true)},off{savedPasses(false)};
    return upscaling?on:off;
}
int reflectionPasses(){return passChoice(metalFXEnabled()).load();}
void setReflectionPasses(int count){
    if(!allowed(count))return;
    bool on=metalFXEnabled();
    passChoice(on).store(count);
    [NSUserDefaults.standardUserDefaults setInteger:count forKey:passesKey(on)];
}
bool matchesPresetReflectionPasses(int nativeCount){
    return passChoice(true).load()==0 && passChoice(false).load()==nativeCount;
}
void presetReflectionPasses(int nativeCount){
    auto prefs=NSUserDefaults.standardUserDefaults;
    for(bool upscaling:{false,true}){
        int count=upscaling?0:nativeCount;
        passChoice(upscaling).store(count);
        [prefs setInteger:count forKey:passesKey(upscaling)];
    }
}
static unsigned *setting(const char *name){
    auto base=(unsigned char *)dlsym(RTLD_DEFAULT,name);
    Dl_info info={};
    if(!base || !dladdr(base,&info))return nullptr;
    auto header=(const mach_header_64 *)info.dli_fbase;
    const uint8_t expected[]={0x4c,0xb0,0x53,0x8d,0x5e,0x02,0x39,0x61,0x93,0xc5,0x54,0xda,0x27,0xfd,0xee,0xe1};
    const uint8_t store[]={0xe6,0x29,0xaa,0x60,0xf9,0x29,0x3f,0x2b,0xb0,0x21,0xe3,0xb2,0xf9,0x99,0x37,0x2f};
    auto cmd=(const load_command *)(header+1);
    for(unsigned i=0;i<header->ncmds;i++){
        if(cmd->cmd==LC_UUID && (!memcmp(((const uuid_command *)cmd)->uuid,expected,16) ||
                                 !memcmp(((const uuid_command *)cmd)->uuid,store,16)))
            return (unsigned *)(base+0xb0);
        cmd=(const load_command *)((const char *)cmd+cmd->cmdsize);
    }
    return nullptr;
}
void updateReflectionFiltering(){
    static unsigned *passes=setting("g_uRaytracingReflectionFilterPassCount");
    if(!passes)return;
    const unsigned count=reflectionPasses();
    if(*passes!=count)*passes=count;
}
