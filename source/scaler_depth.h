#pragma once
#import <MetalFX/MetalFX.h>
#import <objc/message.h>

// On macOS 27.2.1 the BBR scaler exposes the getter without the "is" prefix.
static inline BOOL controlDepthReversed(id<MTLFXTemporalScaler> scaler) {
    if ([scaler respondsToSelector:@selector(isDepthReversed)])
        return scaler.isDepthReversed;
    SEL getter = NSSelectorFromString(@"depthReversed");
    if ([scaler respondsToSelector:getter])
        return ((BOOL (*)(id, SEL))objc_msgSend)(scaler, getter);
    return NO;
}
