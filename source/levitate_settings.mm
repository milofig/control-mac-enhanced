#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#include <dlfcn.h>
#include <cstring>
#include <mutex>

#ifdef CONTROL_STORE_BUILD
void storeSetAreaOverride(bool);
void storeSetLevitateLimits(int,int);
bool storeAreasAvailable();
#endif

namespace {
std::mutex flightLock;
NSString *preferencesKey;
bool flightEnabled;
float *limits;
uint32_t *areaFlag;

void apply(NSDictionary *values) {
    if (!flightEnabled) values=nil;
#ifdef CONTROL_STORE_BUILD
    storeSetAreaOverride([values[@"restricted"] boolValue]);
    storeSetLevitateLimits([values[@"height"] intValue],[values[@"duration"] intValue]);
#endif
    if (!limits) return;
    if (areaFlag) __atomic_store_n(areaFlag, [values[@"restricted"] boolValue] ? 1u : 0u, __ATOMIC_RELEASE);
    unsigned slot = 0;
    for (NSString *key in @[@"height", @"duration"]) {
        int percent = [values[key] intValue];
        if (percent < 100 || percent > 300) percent = 100;
        float delta = (percent-100)/100.0f;
        __atomic_store(limits + slot, &delta, __ATOMIC_RELEASE);
        ++slot;
    }
}

void gameLoaded(const mach_header *header, intptr_t) {
    Dl_info info{};
    if (!dladdr(header,&info) || !info.dli_fname ||
        header != _dyld_get_image_header(0)) return;
    const auto *base = reinterpret_cast<const uint8_t *>(header);
    const auto *h = reinterpret_cast<const mach_header_64 *>(header);
    if (h->magic != MH_MAGIC_64) return;
    const auto *cmd = reinterpret_cast<const load_command *>(h+1);
    static const uint8_t uuid[] = {0xcf,0x65,0xdc,0x88,0xf5,0xce,0x38,0xa4,0x8a,0x2a,0x21,0xfd,0x5f,0x43,0xf1,0x4b};
    bool matches = false;
    for (uint32_t i=0; i<h->ncmds; ++i) {
        if (cmd->cmd == LC_UUID)
            matches = memcmp(reinterpret_cast<const uuid_command *>(cmd)->uuid,uuid,sizeof(uuid)) == 0;
        cmd = reinterpret_cast<const load_command *>(reinterpret_cast<const char *>(cmd)+cmd->cmdsize);
    }
    if (!matches || memcmp(base+0xdbf000+8,"\x21\x04\x02\x1f\x00\x20\x21\x1e",8) ||
        memcmp(base+0xdbf018+8,"\x21\x04\x02\x1f\x00\x20\x21\x1e",8)) return;
    std::lock_guard<std::mutex> guard(flightLock);
    limits = reinterpret_cast<float *>(const_cast<uint8_t *>(base)+0xeb05b0);
    if (!memcmp(base+0xdbf030+44,"\x08\x01\x89\x1a",4))
        areaFlag = reinterpret_cast<uint32_t *>(limits+2);
    if (preferencesKey) apply([NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey]);
}
}

void controlSetFlightOwner(NSString *owner) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ _dyld_register_func_for_add_image(gameLoaded); });
    std::lock_guard<std::mutex> guard(flightLock);
    preferencesKey = [@"ControlLevitateScales." stringByAppendingString:owner];
    apply([NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey]);
}

static bool flightSettingsAvailable() {
#ifdef CONTROL_STORE_BUILD
    return [preferencesKey isEqualToString:@"ControlLevitateScales.app-store"];
#else
    return limits && preferencesKey;
#endif
}

NSDictionary *controlFlightSettings() {
    std::lock_guard<std::mutex> guard(flightLock);
    if (!flightSettingsAvailable()) return nil;
    NSDictionary *values = [NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey];
    return @{@"height":values[@"height"] ?: @100, @"duration":values[@"duration"] ?: @100};
}

bool controlSetFlightScale(NSString *axis,int percent) {
    if ((! [axis isEqual:@"height"] && ![axis isEqual:@"duration"]) || percent<100 || percent>300) return false;
    std::lock_guard<std::mutex> guard(flightLock);
    if (!flightSettingsAvailable()) return false;
    NSMutableDictionary *values = [[NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    values[axis] = @(percent);
    [NSUserDefaults.standardUserDefaults setObject:values forKey:preferencesKey];
#ifdef CONTROL_STORE_BUILD
    if (![NSUserDefaults.standardUserDefaults synchronize]) return false;
#endif
    apply(values);
    NSLog(@"[Control Cheats] Levitate %@ %d%%",axis,percent);
    return true;
}


NSDictionary *controlRestrictedAreaState() {
    std::lock_guard<std::mutex> guard(flightLock);
#ifdef CONTROL_STORE_BUILD
    if (!storeAreasAvailable() || !preferencesKey) return nil;
    auto saved=[NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey];
    return @{@"earned":@NO, @"override":@([saved[@"restricted"] boolValue])};
#else
    if (!areaFlag || !preferencesKey) return nil;
    NSMutableDictionary *result = [@{@"earned":@NO, @"override":@(__atomic_load_n(areaFlag,__ATOMIC_ACQUIRE) != 0)} mutableCopy];
    if (getenv("CONTROL_DEVICE_QA")) {
        result[@"baseMode"] = @((int)__atomic_load_n(areaFlag+2,__ATOMIC_RELAXED));
        result[@"scriptedMode"] = @((int)__atomic_load_n(areaFlag+3,__ATOMIC_RELAXED));
        result[@"effectiveMode"] = @((int)__atomic_load_n(areaFlag+4,__ATOMIC_RELAXED));
        result[@"forcedHolster"] = @((int)__atomic_load_n(areaFlag+5,__ATOMIC_RELAXED));
    }
    return result;
#endif
}

bool controlSetRestrictedAreas(bool enabled) {
    std::lock_guard<std::mutex> guard(flightLock);
#ifdef CONTROL_STORE_BUILD
    if (!storeAreasAvailable() || !preferencesKey) return false;
#else
    if (!areaFlag || !preferencesKey) return false;
#endif
    NSMutableDictionary *values = [[NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    values[@"restricted"] = @(enabled);
    [NSUserDefaults.standardUserDefaults setObject:values forKey:preferencesKey];
    apply(values);
#ifndef CONTROL_STORE_BUILD
    NSLog(@"[Control Cheats] scripted holster override %d, base mode %d, scripted mode %d", enabled,
          (int)__atomic_load_n(areaFlag+2,__ATOMIC_RELAXED), (int)__atomic_load_n(areaFlag+3,__ATOMIC_RELAXED));
#endif
    return true;
}

void controlGateFlight(bool enabled){
    std::lock_guard<std::mutex> guard(flightLock);
    flightEnabled=enabled;
    if(preferencesKey) apply([NSUserDefaults.standardUserDefaults dictionaryForKey:preferencesKey]);
}
