#import "../source/panel_mode.mm"
#include <cassert>
void updateDisplayCap(NSString *,int){}
bool controlWindowSettled(){return false;}

int main(){@autoreleasepool {
    NSSize wide={5120,2160}, laptop={3024,1890}, full={3024,1964}, portrait={2160,3840};
    chooseFullscreenOutput(@"native");
    assert(NSEqualSizes(selectedOutput(wide,wide),wide));
    assert(NSEqualSizes(selectedOutput(laptop,full),laptop));
    assert(NSEqualSizes(selectedOutput(portrait,portrait),portrait));
    chooseFullscreenOutput(@"full");
    assert(NSEqualSizes(selectedOutput(laptop,full),full));
    assert(NSEqualSizes(selectedOutput(wide,wide),wide));
    chooseFullscreenOutput(@"2560x1080");
    assert(NSEqualSizes(selectedOutput(wide,wide),NSMakeSize(2560,1080)));
    assert(NSEqualSizes(selectedOutput(laptop,full),NSMakeSize(2560,1080)));
    assert(NSEqualSizes(selectedOutput(portrait,portrait),NSMakeSize(2160,911)));
    assert(NSEqualSizes(selectedOutput(wide,wide),NSMakeSize(2560,1080)));
    assert(NSEqualSizes(selectedOutput(NSZeroSize,NSZeroSize),NSZeroSize));
    [NSUserDefaults.standardUserDefaults removeObjectForKey:outputKey];
    assert(NSEqualSizes(fullscreenResizePixels(NSMakeSize(6400,2700),wide,wide,NSMakeSize(6016,2538)),wide));
    assert(NSEqualSizes(fullscreenResizePixels(wide,wide,wide,NSZeroSize),NSZeroSize));
}}
