#import <AppKit/AppKit.h>
#include <algorithm>
#include <atomic>
#include <mutex>

namespace {
std::mutex lock;
NSString *activeDisplay;
NSString *const profilesKey = @"ControlDisplayFrameCaps";
NSString *const defaultKey = @"ControlTrialVSyncFPS";
std::atomic<int> maximum{60}, effective{0};
bool remembered;
}

int displayMaximumRate(){return maximum.load();}
int menuFrameRate(){return effective.load() ?: maximum.load();}
bool remembersDisplayRate(){std::lock_guard<std::mutex> guard(lock);return remembered;}

// Called on launch and when the game window moves or the display mode changes.
void updateDisplayCap(NSString *identifier, int hz){
    if(!identifier.length || hz<=0)return;
    std::lock_guard<std::mutex> guard(lock);
    if([activeDisplay isEqual:identifier] && maximum.load()==hz)return;
    activeDisplay=[identifier copy];
    auto prefs=NSUserDefaults.standardUserDefaults;
    NSNumber *stored=[prefs dictionaryForKey:profilesKey][identifier];
    remembered=stored!=nil;
    NSInteger desired=stored ? stored.integerValue : [prefs integerForKey:defaultKey];
    effective.store(desired>0 ? (int)std::clamp<NSInteger>(desired,std::min(30,hz),hz) : hz);
    maximum.store(hz);
}

bool menuSetRate(int fps){
    std::lock_guard<std::mutex> guard(lock);
    if(!activeDisplay || fps<std::min(30,maximum.load()) || fps>maximum.load())return false;
    effective.store(fps);
    auto prefs=NSUserDefaults.standardUserDefaults;
    if(remembered){
        NSMutableDictionary *profiles=[[prefs dictionaryForKey:profilesKey] mutableCopy];
        profiles[activeDisplay]=@(fps);
        [prefs setObject:profiles forKey:profilesKey];
    }else [prefs setInteger:fps forKey:defaultKey];
    return true;
}

bool rememberDisplayRate(bool enable){
    std::lock_guard<std::mutex> guard(lock);
    if(!activeDisplay)return false;
    auto prefs=NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *profiles=[[prefs dictionaryForKey:profilesKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    if(enable)profiles[activeDisplay]=@(menuFrameRate());
    else {
        [profiles removeObjectForKey:activeDisplay];
        [prefs setInteger:menuFrameRate() forKey:defaultKey];
    }
    [prefs setObject:profiles forKey:profilesKey];
    remembered=enable;
    return true;
}
