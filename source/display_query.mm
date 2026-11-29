// The Graphics menu calls this getter from the game worker. Its stock implementation
// asks NSScreen for EDR headroom and updates the renderer's HDR state.
#import <AppKit/AppKit.h>
#include <atomic>
extern bool stockHDRSupported() asm("__ZN3d3d10DeviceUtil14isHDRSupportedEv");
static std::atomic<bool> cached{}, pending{};
static std::atomic<unsigned> queries{}, refreshes{};
static bool menuHDRSupported(){
 if([NSThread isMainThread]){
  bool value=stockHDRSupported();cached.store(value);return value;
 }
 unsigned count=++queries;
 if(count==1 || count%65536==0)fprintf(stderr,"Graphics HDR: worker query %u; main-thread refreshes %u\n",count,refreshes.load());
 if(!pending.exchange(true)){
  dispatch_async(dispatch_get_main_queue(), ^{
   cached.store(stockHDRSupported());++refreshes;
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{pending=false;});
  });
 }
 return cached.load();
}
__attribute__((used,section("__DATA,__interpose"))) static const struct{const void* replacement,*original;} redirectHDR={(void*)menuHDRSupported,(void*)stockHDRSupported};
