#pragma once
#import <Foundation/Foundation.h>

// The owner selects preferences once. A checkpoint path is never a storage target.
NSSet<NSString *> *controlRequestedCheats(NSString *owner);
bool controlSetRequestedCheat(NSString *owner, NSString *item, bool enabled);
