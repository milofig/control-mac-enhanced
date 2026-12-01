#import <Foundation/Foundation.h>
#include <cassert>
void updateDisplayCap(NSString *,int);
int menuFrameRate();
bool remembersDisplayRate();
bool menuSetRate(int);
bool rememberDisplayRate(bool);
int main(){
 @autoreleasepool {
    // Run with a disposable defaults domain.
    updateDisplayCap(@"desk",165);
    assert(menuSetRate(137) && rememberDisplayRate(true) && menuSetRate(159));
    updateDisplayCap(@"internal",120);
    assert(!remembersDisplayRate() && !menuSetRate(159) && menuSetRate(93));
    updateDisplayCap(@"desk",165);
    assert(remembersDisplayRate() && menuFrameRate()==159);
    updateDisplayCap(@"desk",60);
    assert(menuFrameRate()==60);
    updateDisplayCap(@"desk",165);
    assert(menuFrameRate()==159 && rememberDisplayRate(false));
    updateDisplayCap(@"internal",120);
    assert(menuSetRate(83));
    updateDisplayCap(@"desk",165);
    assert(!remembersDisplayRate() && menuFrameRate()==83);
 }
}
