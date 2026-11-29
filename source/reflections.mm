#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#include <atomic>
#include <unistd.h>

static std::atomic<bool>& mediumPreference(){
    static std::atomic<bool> medium{[]{
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        return [defaults objectForKey:@"ControlMetalFXMediumReflections"] ?
            (bool)[defaults boolForKey:@"ControlMetalFXMediumReflections"] : true;
    }()};
    return medium;
}
void setMedium(bool on){
    mediumPreference().store(on);
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"ControlMetalFXMediumReflections"];
}
bool reflectionMedium(){return mediumPreference().load();}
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
void reflectFrame(id<MTLCommandBuffer> cb){
    static unsigned *passes=setting("g_uRaytracingReflectionFilterPassCount");
    static unsigned *rays=setting("uRTSpecularSampleCount");
    static unsigned high=passes?*passes:0;
    if(!passes || !rays || high<2)return;
    static const char *trigger=getenv("CONTROL_REFLECTION_BENCH");
    static int index=-1;
    static unsigned ticks=0;
    if(trigger && index==-1 && (++ticks%16)==0 && access(trigger,F_OK)==0)index=0;
    constexpr int block=140, blocks=8;
    bool active=index>=0 && index<block*blocks;
    const bool schedule[]={false,true,true,false,true,false,false,true};
    unsigned phase=active?index/block:0;
    bool enabled=active?schedule[phase]:reflectionMedium();
    unsigned count=enabled?high/2:high;
    if(*passes!=count)*passes=count;
    if(active && index%block>=32){
        int sample=index; unsigned samples=*rays;
        double cpu=CACurrentMediaTime();
        [cb addCompletedHandler:^(id<MTLCommandBuffer> c){
            if(c.status==MTLCommandBufferStatusCompleted)
                fprintf(stderr,"RTBENCH %d %u %u %u %.9f %.9f %.9f\n",sample,phase,count,samples,cpu,c.GPUStartTime,c.GPUEndTime);
        }];
    }
    if(active && ++index==block*blocks)fprintf(stderr,"RTBENCH done\n");
}
