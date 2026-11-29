#import "cheat_preferences.hpp"
#include <mutex>

namespace {
std::mutex preferenceLock;

NSString *preferenceKey(NSString *owner) {
    #ifdef CONTROL_STORE_BUILD
    if ([owner isEqualToString:@"app-store"]) return @"ControlRequestedCheats.app-store";
#endif
    static NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
        @"0123456789abcdef"] invertedSet];
    if (owner.length != 32 || [owner rangeOfCharacterFromSet:invalid].location != NSNotFound)
        return nil;
    return [@"ControlRequestedCheats." stringByAppendingString:owner];
}

NSSet<NSString *> *supportedKeys() {
    static NSSet *keys = [NSSet setWithArray:@[@"melee", @"launch", @"evade", @"shield", @"seize",
        @"levitate", @"ground_slam", @"shape", @"fracture", @"grip", @"shatter", @"spin",
        @"pierce", @"charge", @"surge", @"enhanced_levitate"]];
    return keys;
}

NSMutableSet<NSString *> *readPreferences(NSString *key) {
    NSArray *items = [NSUserDefaults.standardUserDefaults stringArrayForKey:key];
    NSMutableSet *result = [NSMutableSet setWithArray:items ?: @[]];
    [result intersectSet:supportedKeys()];
    return result;
}
}

NSSet<NSString *> *controlRequestedCheats(NSString *owner) {
    NSString *key = preferenceKey(owner);
    if (!key) return [NSSet set];
    std::lock_guard<std::mutex> guard(preferenceLock);
    return [readPreferences(key) copy];
}

bool controlSetRequestedCheat(NSString *owner, NSString *item, bool enabled) {
    NSString *key = preferenceKey(owner);
    if (!key || !item || ![supportedKeys() containsObject:item]) return false;
    std::lock_guard<std::mutex> guard(preferenceLock);
    NSMutableSet *items = readPreferences(key);
    if ([items containsObject:item] == enabled) return true;
    if (enabled) [items addObject:item];
    else [items removeObject:item];
    if (items.count) [NSUserDefaults.standardUserDefaults setObject:items.allObjects forKey:key];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
    return true;
}
