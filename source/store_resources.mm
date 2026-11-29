#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Provide the game with a resource tree for this launch only. Bundle identity,
// executable path and Apple's save container continue to come from the original.
void installStoreResources() {
    NSString *root=NSProcessInfo.processInfo.environment[@"CONTROL_STORE_RESOURCES"];
    if (!root || ![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.remedygames.control-ue"]) return;
    NSBundle *game=NSBundle.mainBundle;
    Method method=class_getInstanceMethod(game.class,@selector(resourcePath));
    if (!method) return;
    using Getter=NSString *(*)(id,SEL);
    Getter original=(Getter)method_getImplementation(method);
    IMP select=imp_implementationWithBlock(^NSString *(NSBundle *bundle) {
        return bundle==game ? root : original(bundle,@selector(resourcePath));
    });
    method_setImplementation(method,select);
}
