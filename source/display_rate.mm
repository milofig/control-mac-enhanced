#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <atomic>
#include <dlfcn.h>
#include <cstring>
#include <cstdint>
#include <algorithm>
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
#ifdef CONTROL_STORE_BUILD
extern "C" int currentStockRate() asm("__ZN3d3d10DeviceUtil12getFrameRateEv");
#endif
extern "C" void *stockPageInit(void *,const char *,bool,int) asm("__ZN2ui4PageC2EPKcbi");
extern "C" uintptr_t stockPageLoad(void *) asm("__ZN2ui4Page8loadPageEv");
extern "C" uintptr_t stockPageUnload(void *) asm("__ZN2ui4Page10unloadPageEv");
static std::atomic<void *> hudPage{nullptr};
static std::atomic<bool> hudLoaded{false};
#ifdef CONTROL_STORE_BUILD
static std::atomic<double> storeHudUntil{0};
#endif
// The menu can close before the HUD appears, and in-engine cutscenes can
// deliberately hide the HUD throughout the scene.
void invalidateGameplayPresentation();
enum class StoreScene { Unknown, Scene, Menu };
static std::atomic<StoreScene> storeScene{StoreScene::Unknown};
static std::atomic<double> storeEncodedUntil{0};
void noteStoreSceneEncode(){storeEncodedUntil.store(CACurrentMediaTime()+.15);}
void reportStoreScene(bool inScene){
    storeScene.store(inScene ? StoreScene::Scene : StoreScene::Menu);
    if(!inScene){storeEncodedUntil.store(0);invalidateGameplayPresentation();}
}
void observeFPS(id<CAMetalDrawable>);
#ifdef CONTROL_STORE_BUILD
void reportStoreHud(bool visible){
    if(visible)storeHudUntil.store(CACurrentMediaTime()+0.8);
    else if(storeHudUntil.exchange(0)>0)invalidateGameplayPresentation();
}
#endif
int scenePresentationRate(){
    const auto scene=storeScene.load();
    const double now=CACurrentMediaTime();
    const bool active=scene!=StoreScene::Menu || now<storeEncodedUntil.load();
    return active && synchronizedGame.load() && controlWindowSettled() ? requested.load() : 0;
}

#ifdef CONTROL_STORE_BUILD
static void watchStoreDisplayLink(){
    Class delegate=NSClassFromString(@"DisplayLinkDelegate");
    SEL callback=@selector(metalDisplayLink:needsUpdate:);
    Method method=class_getInstanceMethod(delegate,callback);
    if(!method)return;
    using Update=void (*)(id,SEL,CAMetalDisplayLink *,CAMetalDisplayLinkUpdate *);
    auto stock=reinterpret_cast<Update>(method_getImplementation(method));
    static char nativeRangeKey, appliedRangeKey;
    method_setImplementation(method,imp_implementationWithBlock(^(id receiver,CAMetalDisplayLink *link,CAMetalDisplayLinkUpdate *update){
        const auto current=link.preferredFrameRateRange;
        NSValue *stored=objc_getAssociatedObject(link,&appliedRangeKey);
        CAFrameRateRange prior{};
        if(stored)[stored getValue:&prior size:sizeof(prior)];
        const bool isOurs=stored && CAFrameRateRangeIsEqualToRange(current,prior);
        const int cap=scenePresentationRate();
        if(cap>0){
            if(!isOurs){
                objc_setAssociatedObject(link,&nativeRangeKey,[NSValue valueWithBytes:&current objCType:@encode(CAFrameRateRange)],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            const auto target=CAFrameRateRangeMake(std::min(24,cap),cap,cap);
            if(!isOurs || !CAFrameRateRangeIsEqualToRange(target,prior)){
                link.preferredFrameRateRange=target;
                const auto applied=link.preferredFrameRateRange;
                objc_setAssociatedObject(link,&appliedRangeKey,[NSValue valueWithBytes:&applied objCType:@encode(CAFrameRateRange)],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                if(getenv("CONTROL_PAUSE_TRACE"))fprintf(stderr,"CONTROL_TIMING store display range %.0f–%.0f preferred %.0f\n",applied.minimum,applied.maximum,applied.preferred);
            }
        }else if(stored){
            if(isOurs){
                CAFrameRateRange native{};
                [objc_getAssociatedObject(link,&nativeRangeKey) getValue:&native size:sizeof(native)];
                link.preferredFrameRateRange=native;
            }
            objc_setAssociatedObject(link,&nativeRangeKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(link,&appliedRangeKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if(getenv("CONTROL_PAUSE_TRACE"))fprintf(stderr,"CONTROL_TIMING store restored native display range\n");
        }
        observeFPS(update.drawable);
        stock(receiver,callback,link,update);
    }));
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
#ifdef CONTROL_STORE_BUILD
    stockRate(native);
#else
    // Northlight uses this value for its own pacing. Keep rendering free to
    // meet the selected cap and schedule the final drawable on one timeline.
    int value=native>0 && scenePresentationRate()>0 ? std::max(native,120) : native;
    stockRate(value);
#endif
}
#define CONTROL_INTERPOSE(original, replacement) \
    __attribute__((used,section("__DATA,__interpose"))) static const struct {const void *newFunction,*stockFunction;} \
        hook_##original = {(const void *)replacement,(const void *)original}
CONTROL_INTERPOSE(stockPageInit,initPage);
CONTROL_INTERPOSE(stockPageLoad,loadPage);
CONTROL_INTERPOSE(stockPageUnload,unloadPage);
CONTROL_INTERPOSE(stockRate,applyRate);
void installControlRate(){
#ifdef CONTROL_STORE_BUILD
    NSURL *support=[[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSString *path=[[support.path stringByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier] stringByAppendingPathComponent:@"renderer.ini"];
#else
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Application Support/%@/renderer.ini",NSBundle.mainBundle.bundleIdentifier]];
#endif
    NSData *data=[NSData dataWithContentsOfFile:path];
    NSDictionary *settings=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    extern void reflectionUpscaling(bool);
    reflectionUpscaling([settings[@"m_eDLSSQuality"] intValue]!=0);
    synchronizedGame.store([settings[@"m_eVSync"] boolValue]);
    originalRate.store([settings[@"m_eFrameRate"] intValue]);
    int saved=(int)[NSUserDefaults.standardUserDefaults integerForKey:@"ControlTrialVSyncFPS"];
    if(saved>=30 && saved<=120)requested.store(saved);
#ifdef CONTROL_STORE_BUILD
    watchStoreDisplayLink();
#endif
}
