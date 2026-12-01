#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <atomic>
#include <mutex>
#include <cmath>

static NSString *const preference = @"ControlShowFPS";
static std::atomic<bool> enabled;
static char samplesKey;
static NSMapTable<CAMetalLayer *, CATextLayer *> *labels;
static NSTimer *timer;

// Each callback belongs to a physical drawable. A zero timestamp means it was dropped.
@interface ControlFPSSamples : NSObject {
@public
    std::mutex mutex;
    double times[256];
    unsigned next;
}
@end
@implementation ControlFPSSamples
@end

NSString *hudGenerationStatus();

static void refreshLabels(){
    double now = CACurrentMediaTime();
    for (CAMetalLayer *surface in labels.keyEnumerator) {
        ControlFPSSamples *samples = objc_getAssociatedObject(surface, &samplesKey);
        if (!samples) continue;
        unsigned count = 0;
        double first=now, last=0;
        {
            std::lock_guard<std::mutex> lock(samples->mutex);
            for (double t : samples->times)
                if (t > now - 1.0 && t <= now && t > 0) {
                    ++count;
                    first=fmin(first,t);
                    last=fmax(last,t);
                }
        }
        CATextLayer *label = [labels objectForKey:surface];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        NSString *interval=count>1 && last>first
            ? [NSString stringWithFormat:@"%.1f ms",1000*(last-first)/(count-1)] : @"— ms";
#ifdef CONTROL_STORE_BUILD
        if(getenv("CONTROL_PAUSE_TRACE") && count>1 && last>first)
            fprintf(stderr,"CONTROL_TIMING store presented %u frames, mean %.2f ms\n",count,1000*(last-first)/(count-1));
#endif
        CGSize pixels=surface.drawableSize;
        label.string = [NSString stringWithFormat:@"%u FPS   %@\nFG %@   %.0f×%.0f",
                        count,interval,hudGenerationStatus(),pixels.width,pixels.height];
        CGRect bounds = surface.bounds;
        CGFloat inset = 12;
        CGFloat y = surface.geometryFlipped ? CGRectGetMinY(bounds)+inset : CGRectGetMaxY(bounds)-inset-40;
#if TARGET_OS_IOS
        y = CGRectGetMinY(bounds)+inset;
        // Keep the label clear of a landscape camera cutout.
        inset = 56;
#endif
        label.frame = CGRectMake(CGRectGetMaxX(bounds)-inset-195, y, 195, 40);
        label.contentsScale = MAX(1.0,surface.contentsScale);
        [CATransaction commit];
    }
}
bool showFPS(){ return enabled.load(std::memory_order_relaxed); }

void setShowFPS(bool on){
    enabled.store(on);
    [NSUserDefaults.standardUserDefaults setBool:on forKey:preference];
    dispatch_async(dispatch_get_main_queue(), ^{
        if(showFPS())return;
        [timer invalidate]; timer=nil;
        for (CAMetalLayer *layer in labels.keyEnumerator){
            [[labels objectForKey:layer] removeFromSuperlayer];
            objc_setAssociatedObject(layer,&samplesKey,nil,OBJC_ASSOCIATION_RETAIN);
        }
        [labels removeAllObjects];
    });
}
void loadFPSPreference(){ enabled.store([NSUserDefaults.standardUserDefaults boolForKey:preference]); }

void observeFPS(id<CAMetalDrawable> drawable){
    if (!showFPS() || !drawable)return;
    CAMetalLayer *surface = drawable.layer;
    if (!surface)return;
    ControlFPSSamples *samples = objc_getAssociatedObject(surface,&samplesKey);
    if (!samples){
        @synchronized(surface){
            samples = objc_getAssociatedObject(surface,&samplesKey);
            if (!samples){
                samples = [ControlFPSSamples new];
                objc_setAssociatedObject(surface,&samplesKey,samples,OBJC_ASSOCIATION_RETAIN);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!showFPS()){
                        objc_setAssociatedObject(surface,&samplesKey,nil,OBJC_ASSOCIATION_RETAIN);
                        return;
                    }
                    if (!labels)labels=[NSMapTable weakToStrongObjectsMapTable];
                    if ([labels objectForKey:surface])return;
                    CATextLayer *label=[CATextLayer layer];
                    label.fontSize=14;
                    label.alignmentMode=kCAAlignmentCenter;
                    label.cornerRadius=4;
                    CGColorSpaceRef gray=CGColorSpaceCreateDeviceGray();
                    CGFloat fg[]={1,1}, bg[]={0,0.72};
                    CGColorRef white=CGColorCreate(gray,fg), black=CGColorCreate(gray,bg);
                    label.foregroundColor=white;
                    label.backgroundColor=black;
                    CGColorRelease(white); CGColorRelease(black); CGColorSpaceRelease(gray);
                    label.zPosition=10000;
                    [surface addSublayer:label];
                    [labels setObject:label forKey:surface];
                    if (!timer){
                        timer=[NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *){refreshLabels();}];
                        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
                    }
                });
            }
        }
    }
    [drawable addPresentedHandler:^(id<MTLDrawable> shown){
        double t=shown.presentedTime;
        if (t<=0 || !std::isfinite(t))return;
        std::lock_guard<std::mutex> lock(samples->mutex);
        samples->times[samples->next++ % 256]=t;
    }];
}
