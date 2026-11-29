#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <atomic>
#include <dlfcn.h>
#include <cstring>
#include <cstdint>
static std::atomic<int> requested{0};
static std::atomic<bool> synchronizedGame{false};
static std::atomic<int> originalRate{120};


int menuFrameRate(){return requested.load() ?: originalRate.load() ?: 120;}
int syncTarget(){return synchronizedGame.load()?menuFrameRate():0;}
void menuSetRate(int fps){
    requested.store(fps);
    [NSUserDefaults.standardUserDefaults setInteger:fps forKey:@"ControlTrialVSyncFPS"];
}
void menuSync(bool on){synchronizedGame.store(on);}

bool controlWindowSettled();
// These are the exported functions called by the pinned Steam game.
extern "C" void stockRate(int) asm("__ZN3d3d10DeviceUtil12setFrameRateEi");
extern "C" void *stockPageInit(void *,const char *,bool,int) asm("__ZN2ui4PageC2EPKcbi");
extern "C" uintptr_t stockPageLoad(void *) asm("__ZN2ui4Page8loadPageEv");
extern "C" uintptr_t stockPageUnload(void *) asm("__ZN2ui4Page10unloadPageEv");
static std::atomic<void *> hudPage{nullptr};
static std::atomic<bool> hudLoaded{false};
#ifdef CONTROL_STORE_BUILD
static std::atomic<double> storeHudUntil{0};
void reportStoreHud(bool visible){
    storeHudUntil.store(visible ? CACurrentMediaTime()+0.8 : 0);
}
#endif
bool controlHudLoaded(){
#ifdef CONTROL_STORE_BUILD
    return CACurrentMediaTime() < storeHudUntil.load();
#else
    return hudLoaded.load();
#endif
}
void invalidateGameplayPresentation();

static void *initPage(void *page,const char *path,bool flag,int priority){
    if(path && !strcmp(path,"uiresources\\p7\\hud.ui"))hudPage.store(page);
    return stockPageInit(page,path,flag,priority);
}
static uintptr_t loadPage(void *page){
    auto result=stockPageLoad(page);
    if(page==hudPage.load())hudLoaded.store(true);
    return result;
}
static uintptr_t unloadPage(void *page){
    if(page==hudPage.load() && hudLoaded.exchange(false))invalidateGameplayPresentation();
    return stockPageUnload(page);
}
static void applyRate(int native){
    int target=requested.load();
    bool customize=native>0 && target>0 && synchronizedGame.load() && controlWindowSettled() && controlHudLoaded();
    int value=customize?target:native;
    if(getenv("CONTROL_PAUSE_TRACE")){
        static thread_local int last=-1, lastValue=-1, lastHud=-1;
        int hud=controlHudLoaded();
        if(native!=last || value!=lastValue || hud!=lastHud){
            fprintf(stderr,"CONTROL_TIMING stock=%d applied=%d hud=%d\n",native,value,hud);
            last=native;lastValue=value;lastHud=hud;
        }
    }
    stockRate(value);
}
#define CONTROL_INTERPOSE(original, replacement) \
    __attribute__((used,section("__DATA,__interpose"))) static const struct {const void *newFunction,*stockFunction;} \
        hook_##original = {(const void *)replacement,(const void *)original}
CONTROL_INTERPOSE(stockPageInit,initPage);
CONTROL_INTERPOSE(stockPageLoad,loadPage);
CONTROL_INTERPOSE(stockPageUnload,unloadPage);
CONTROL_INTERPOSE(stockRate,applyRate);
void installControlRate(){
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Application Support/%@/renderer.ini",NSBundle.mainBundle.bundleIdentifier]];
    NSData *data=[NSData dataWithContentsOfFile:path];
    NSDictionary *settings=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    synchronizedGame.store([settings[@"m_eVSync"] boolValue]);
    originalRate.store([settings[@"m_eFrameRate"] intValue]);
    int saved=(int)[NSUserDefaults.standardUserDefaults integerForKey:@"ControlTrialVSyncFPS"];
    if(saved>=30 && saved<=120)requested.store(saved);
    // Preserve the display link configuration supplied by the engine.
}
