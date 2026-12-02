#include "frame_deadline.hpp"
#import "scaler_depth.h"
#import <AppKit/AppKit.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <cmath>
#include <chrono>
#include <mach/mach_time.h>
#include <thread>
void encodeGrain(id<MTLCommandBuffer>,id<CAMetalDrawable>);
bool readProjection(simd_double4x4 *);

NSArray<id<MTLComputePipelineState>> *makeHudPipelines(id<MTLDevice>);

@interface ControlInterpolationState : NSObject
@property(nonatomic,strong) id<MTLFXFrameInterpolator> effect;
@property(nonatomic,strong) id<MTLTexture> output;
@property(nonatomic,strong) id<MTLTexture> depth;
@property(nonatomic,strong) id<MTLTexture> motion;
@property(nonatomic,strong) id<MTLFXTemporalScaler> scaler;
@property(nonatomic) simd_double4x4 projection;
@property(nonatomic,strong) NSArray<id<MTLComputePipelineState>> *hudPipelines;
@property(nonatomic,strong) id<MTLTexture> sceneForInterpolation;
@property(nonatomic,strong) id<MTLTexture> hudCoverage;
@property(nonatomic) BOOL resetCoverage;
@property(nonatomic) BOOL ready;
@property(nonatomic) double previousTime;
@property(nonatomic) NSUInteger frames;
@end
@implementation ControlInterpolationState
@end

#include <mutex>
#import <QuartzCore/CAMetalLayer.h>
id<MTLTexture> resolvedHud();
static ControlInterpolationState *state;
static std::recursive_mutex lock;
#include <atomic>
static std::atomic<bool> generation{false};
static std::mutex statsLock;
static double sampleStart,lastSample;
static unsigned pairs,attempts,reportedPairs,reportedAttempts;
static std::atomic<unsigned> epoch{0};
// AppKit owns presentation until the game window has completed its transition.
static std::atomic<bool> windowSettled{false};
static std::atomic<double> lastGameplayEncode{0};
static std::atomic<double> lastScalerEncode{0};
static std::atomic<bool> hasCamera{false},hasMotionDepth{false};
bool controlHudLoaded();
void invalidateGameplayPresentation(){
    lastGameplayEncode.store(0);
    epoch.fetch_add(1);
}
static bool gameplayPresentation(){
    return controlHudLoaded() && windowSettled.load() && CACurrentMediaTime()-lastGameplayEncode.load()<.20;
}
bool controlWindowSettled(){return windowSettled.load();}
static void watchGameWindow(){
    dispatch_async(dispatch_get_main_queue(), ^{
        __block bool transitioning=false;
        __block unsigned revision=0;
        auto changed=^(NSNotification *note){
            NSWindow *window=[note.object isKindOfClass:NSWindow.class] ? note.object : nil;
            if(window && ![window isKindOfClass:NSClassFromString(@"Window")])return;
            NSString *name=note.name;
            if([name isEqual:NSWindowWillEnterFullScreenNotification] || [name isEqual:NSWindowWillExitFullScreenNotification])transitioning=true;
            if([name isEqual:NSWindowDidEnterFullScreenNotification] || [name isEqual:NSWindowDidExitFullScreenNotification])transitioning=false;
            unsigned ticket=++revision;
            windowSettled.store(false);
            lastGameplayEncode.store(0);
            epoch.fetch_add(1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                if(ticket!=revision || transitioning)return;
                NSWindow *w=NSApp.keyWindow;
                windowSettled.store(NSApp.active && [w isKindOfClass:NSClassFromString(@"Window")] &&
                                    (w.occlusionState & NSWindowOcclusionStateVisible));
            });
        };
        for(NSString *name in @[NSApplicationDidBecomeActiveNotification,NSApplicationDidResignActiveNotification,
                NSWindowDidBecomeKeyNotification,NSWindowDidResignKeyNotification,NSWindowDidChangeOcclusionStateNotification,
                NSWindowWillEnterFullScreenNotification,NSWindowDidEnterFullScreenNotification,
                NSWindowWillExitFullScreenNotification,NSWindowDidExitFullScreenNotification,NSWindowDidChangeScreenNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:changed];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:changed];
        changed(nil);
    });
}
static void countPair(unsigned session,bool bothShown){
    std::lock_guard<std::mutex> hold(statsLock);
    if(session!=epoch.load())return;
    double now=CACurrentMediaTime();
    if(now-sampleStart>=1.0){
        reportedPairs=pairs;reportedAttempts=attempts;
        pairs=attempts=0;sampleStart=now;
    }
    lastSample=now;attempts++;pairs+=bothShown;
}
static NSString *generationDescription(bool compact){
    std::lock_guard<std::mutex> hold(statsLock);
    if(!generation.load())return @"Off";
    if(CACurrentMediaTime()-lastSample>2.0){
        if(!windowSettled.load()) return compact ? @"Standby" : @"On — waiting for the game window";
        if(CACurrentMediaTime()-lastScalerEncode.load()>1.0) return compact ? @"Standby" : @"On — waiting for scene rendering";
        if(!controlHudLoaded()) return compact ? @"No HUD" : @"On — gameplay HUD not detected";
        if(!hasCamera.load() || !hasMotionDepth.load()) return compact ? @"No inputs" : @"On — missing interpolation inputs";
        return compact ? @"No pairs" : @"On — no generated frame pairs presented";
    }
    if(!reportedAttempts)return compact ? @"Checking" : @"On — checking display";
    if(!reportedPairs)return compact ? @"Render only" : @"On — rendered frames only";
    if(reportedPairs*100<reportedAttempts*95)return compact ? @"Intermittent" : @"On — intermittent";
    return compact ? @"Active" : @"On — active";
}
NSString *generationStatus(){ return generationDescription(false); }
NSString *hudGenerationStatus(){ return generationDescription(true); }
bool frameGenerationEnabled(){return generation.load();}
void configureGeneration(bool on){
    std::lock_guard<std::recursive_mutex> hold(lock);
    if(generation.exchange(on)==on)return;
    epoch.fetch_add(1);
    std::lock_guard<std::mutex> guard(statsLock);
    sampleStart=lastSample=0;pairs=attempts=reportedPairs=reportedAttempts=0;
    if(!on)state=nil;
}
void observeFPS(id<CAMetalDrawable>);
void loadFPSPreference();
static IMP acquireDrawable;
id<CAMetalDrawable> renderSurface(CAMetalLayer *);
id<CAMetalDrawable> resolveRenderSurface(id<CAMetalDrawable>,id<MTLCommandBuffer>);
id<CAMetalDrawable> physicalSurface(CAMetalLayer *layer){id<CAMetalDrawable> d=((id(*)(id,SEL))acquireDrawable)(layer,@selector(nextDrawable));observeFPS(d);return d;}
static char managedLayer;
static id<MTLTexture> copyTarget(id<MTLTexture> source, MTLTextureUsage usage){
    auto descriptor=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:source.pixelFormat width:source.width height:source.height mipmapped:NO];
    descriptor.storageMode=MTLStorageModePrivate;
    descriptor.usage=usage;
    return [source.device newTextureWithDescriptor:descriptor];
}
static void copy(id<MTLBlitCommandEncoder> enc,id<MTLTexture> src,id<MTLTexture> dst){
    [enc copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
               sourceSize:MTLSizeMake(src.width,src.height,1) toTexture:dst destinationSlice:0
          destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
}
// Compare both HDR outputs before either is presented. This catches exposure
// jumps and invalid pixels even when the compositor drops a bad frame.
static void measurePair(id<MTLCommandBuffer> cb,id<MTLTexture> real,id<MTLTexture> generated,id<MTLTexture> mask){
    if(real.pixelFormat!=MTLPixelFormatRGBA16Float)return;
    const NSUInteger w=real.width,h=real.height,row=(w*8+255)&~255ul;
    auto a=[cb.device newBufferWithLength:h*row options:MTLResourceStorageModeShared];
    auto b=[cb.device newBufferWithLength:h*row options:MTLResourceStorageModeShared];
    if(!a || !b)return;
    auto enc=[cb blitCommandEncoder];
    auto snapshot=^(id<MTLTexture> t,id<MTLBuffer> buf){
        [enc copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
               sourceSize:MTLSizeMake(w,h,1) toBuffer:buf destinationOffset:0
               destinationBytesPerRow:row destinationBytesPerImage:h*row];
    };
    snapshot(real,a);snapshot(generated,b);
    NSUInteger stride=(w+255)&~255ul;
    auto alpha=mask ? [cb.device newBufferWithLength:stride*h options:MTLResourceStorageModeShared] : nil;
    if(alpha)[enc copyFromTexture:mask sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1) toBuffer:alpha destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:stride*h];
    [enc endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done){
        if(done.status!=MTLCommandBufferStatusCompleted){NSLog(@"[ControlMetalFX] pair capture failed %@",done.error);return;}
        if(alpha){
            NSUInteger covered=0,mismatch=0;
            for(NSUInteger y=0;y<h;y++){
                auto hud=(const uint8_t*)alpha.contents+y*stride;
                auto ar=(const uint64_t*)((char*)a.contents+y*row);
                auto br=(const uint64_t*)((char*)b.contents+y*row);
                for(NSUInteger x=0;x<w;x++)if(hud[x]){
                    covered++;
                    if(ar[x]!=br[x])mismatch++;
                }
            }
            NSLog(@"[ControlMetalFX] HUD coverage %lu/%lu; unequal rendered/generated %lu",covered,w*h,mismatch);
        }
        double actual=0,interp=0,absolute=0;NSUInteger samples=0,invalid=0;
        for(NSUInteger y=8;y<h;y+=16){
            auto ar=(const __fp16*)((char*)a.contents+y*row);
            auto br=(const __fp16*)((char*)b.contents+y*row);
            for(NSUInteger x=8;x<w;x+=16){
                double ay=.2126*ar[4*x]+.7152*ar[4*x+1]+.0722*ar[4*x+2];
                double by=.2126*br[4*x]+.7152*br[4*x+1]+.0722*br[4*x+2];
                if(!isfinite(ay)||!isfinite(by)){invalid++;continue;}
                actual+=ay;interp+=by;absolute+=fabs(ay-by);samples++;
            }
        }
        NSLog(@"[ControlMetalFX] HDR pair means real=%.5f generated=%.5f meanAbs=%.5f invalid=%lu",actual/fmax(1,samples),interp/fmax(1,samples),absolute/fmax(1,samples),(unsigned long)invalid);
    }];
}
bool isEngineSurface(id);
void notifyEngineSurface(id,id<MTLDrawable>);
// The game submits complete images. A serial presenter owns the display layer
// and recycles a surface as soon as each individual presentation is confirmed.
int syncTarget();
double fixedRefreshPeriod();
int adaptiveRefreshFloor();
int displayMaximumRate();
int scenePresentationRate();
namespace {
std::mutex cadenceLock;
AdaptiveCadenceTrial cadence;
unsigned cadenceEpoch;
int cadenceCap, cadenceFloor, cadenceMax;

void observeCadence(unsigned session,int cap,double target,double shown){
    const int floor=adaptiveRefreshFloor(), maximum=displayMaximumRate();
    if(floor<=0 || cap<=floor || cap>maximum/2 || shown<=0 ||
       epoch.load()!=session || scenePresentationRate()!=cap)return;
    std::lock_guard<std::mutex> guard(cadenceLock);
    if(session!=cadenceEpoch || cap!=cadenceCap || floor!=cadenceFloor || maximum!=cadenceMax){
        cadence={}; cadenceEpoch=session; cadenceCap=cap; cadenceFloor=floor; cadenceMax=maximum;
    }
    const bool before=cadence.repeats;
    cadence.observe(target,shown,1./cap);
    if(before!=cadence.repeats && getenv("CONTROL_TRACK_DEADLINE"))
        fprintf(stderr,"CONTROL_CADENCE cap=%d repeat=%d baseline_ms=%.3f\n",cap,cadence.repeats,1000*cadence.baseline);
}
}
static int duplicateCap();
static void repeatAt(id<MTLCommandBuffer>,id<CAMetalDrawable>,double,int);
namespace {
// Use presented pairs to correct a persistent difference between the two
// half-intervals. Never feed this offset into the clock for the next pair.
struct PairPhase {
    std::mutex mutex;
    unsigned session = 0;
    int cap = 0;
    int samples = 0;
    double errorSum = 0;
    double offset = 0;

    double forPair(unsigned currentSession, int eligibleCap){
        std::lock_guard<std::mutex> guard(mutex);
        if(session != currentSession || cap != eligibleCap){
            session = currentSession;
            cap = eligibleCap;
            samples = 0;
            errorSum = offset = 0;
        }
        return offset;
    }

    void observe(unsigned observedSession, int observedCap, double error){
        std::lock_guard<std::mutex> guard(mutex);
        if(!cap || cap != observedCap || session != observedSession ||
           !std::isfinite(error) || std::abs(error) > .2 / cap)return;
        errorSum += error;
        if(++samples < 12)return;
        const double average = errorSum / samples;
        if(std::abs(average) > .00015)
            offset = std::clamp(offset - .6 * average, -.0015, .0015);
        samples = 0;
        errorSum = 0;
    }
} pairPhase;
}
static bool enqueuePair(id<MTLCommandBuffer> cb,id<CAMetalDrawable> engine,id<MTLTexture> interpolation,double interval,double framePeriod,NSUInteger n){
    static dispatch_queue_t presenter=dispatch_queue_create("Control MetalFX display",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
    static dispatch_semaphore_t slots=dispatch_semaphore_create(2);
    if(dispatch_semaphore_wait(slots,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC)))return false;
    auto generated=renderSurface(engine.layer);
    if(!generated || generated.texture.width!=interpolation.width || generated.texture.height!=interpolation.height || generated.texture.pixelFormat!=interpolation.pixelFormat){dispatch_semaphore_signal(slots);return false;}
    auto enc=[cb blitCommandEncoder];copy(enc,interpolation,generated.texture);[enc endEncoding];
    auto ready=dispatch_semaphore_create(0);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done){dispatch_semaphore_signal(ready);}];
    const unsigned session=epoch.load();
    dispatch_async(presenter,^{
        @autoreleasepool{
            if(dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)) || cb.status!=MTLCommandBufferStatusCompleted){countPair(session,false);dispatch_semaphore_signal(slots);return;}
            static id<MTLCommandQueue> queue;
            if(!queue || queue.device!=cb.device)queue=[cb.device newCommandQueue];
            if(session!=epoch.load()){dispatch_semaphore_signal(slots);return;}
            bool both=true;
            // An uncapped game can request immediate presentation on a synchronized layer.
            // Only an unsynchronized display layer needs CPU-side spacing.
            const bool synchronized=engine.layer.displaySyncEnabled;
            const int cap=syncTarget();
            const bool independentlyPaced=!synchronized && cap<=0;
            const double minimum=synchronized ? fmax(interval,.001) : interval;
            if(getenv("CONTROL_METALFX_PACING") && (n==100 || n==600))
                NSLog(@"[ControlMetalFX] pacing sample %lu sync=%d cap=%d requested=%.5f independent=%d",n,synchronized,cap,interval,independentlyPaced);
            const auto secondDeadline=std::chrono::steady_clock::now()+std::chrono::duration<double>(fmin(.035,fmax(.002,framePeriod*.5)));

            // Assign display deadlines on this serial queue. A late render starts a
            // fresh interval instead of trying to catch up with a burst of frames.
            static double lastDeadline=0;
            static std::atomic<double> lastShown{0};
            static double spacing=0;
            static unsigned previousSession=0;
            static int previousCap=0;
            const double now=CACurrentMediaTime();
            if(previousSession!=session || previousCap!=cap || now-lastDeadline>.20){
                // A pause or first-frame stall is not a gameplay throughput sample.
                spacing=cap>0 ? 1./cap : std::clamp(framePeriod*.5,.002,.050);
                lastDeadline=0;
            }
            previousSession=session;
            previousCap=cap;
            const bool adaptive=cap>0 && adaptiveRefreshFloor()>0;
            if(cap>0){
                // The completion interval includes our own throttling. Adjust to
                // actual missed slots instead, and gradually recover headroom.
                spacing=nextPairSpacing(now,lastDeadline,spacing,1./cap,adaptive);
            }
            // A ready image still needs time to reach the adaptive display scheduler.
            // Reserve the same handoff window for real, generated and repeated images.
            const double handoffLead=displayHandoffLead(spacing,adaptive);
            const double first=pairStartTime(now+handoffLead,lastDeadline,spacing);
            const int floor=adaptiveRefreshFloor();
            const int maximum=displayMaximumRate();
            // Repeats can put the physical scanout inside the adaptive range
            // even when the rate of distinct images falls below it.
            const bool balancePair=adaptive && (cap>=floor || canDoublePresent(cap,floor,maximum)) &&
                cap<.9*maximum && spacing<1.02/cap;
            const double pairOffset=pairPhase.forPair(session,balancePair ? cap : 0);
            const double idealSpacing=spacing;
            auto visible=dispatch_group_create();
            __block double generatedTime=0, renderedTime=0;
            // Return temporary references to the display pool before acquiring
            // the next image. A pair with repeats needs four presentations on
            // a layer with only three physical drawables.
            for(unsigned i=0;i<2;i++) @autoreleasepool {
                if(i && independentlyPaced){
                    // Immediate presents can supersede one another even after the GPU copies finish.
                    dispatch_group_wait(visible,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC));
                    std::this_thread::sleep_until(secondDeadline);
                }
                if(session!=epoch.load() || !gameplayPresentation()){both=false;break;}
                auto texture=i?engine.texture:generated.texture;
                const double logical=first+i*spacing;
                const double planned=logical+(i ? pairOffset : 0);
                const double tick=fixedRefreshPeriod();
                const double anchor=lastShown.load();
                const bool fixed=tick>0 && tick<.05 && anchor>0 && fabs(planned-anchor)<.15;
                // Keep fractional-rate accumulation on the continuous clock. Only
                // the handoff to a fixed-rate display is aligned to its scanouts.
                const double slot=fixed ? anchor+std::ceil((planned-anchor)/tick)*tick : planned;
                const double displayTime=fixed ? slot+tick*.5 : planned;
                const double previousSlot=fixed ? anchor+std::ceil((lastDeadline-anchor)/tick)*tick : 0;
                const bool useHold=fixed && spacing>tick*1.5 && lastDeadline>0 && slot>previousSlot &&
                    slot-previousSlot<=spacing+tick;
                auto surface=physicalSurface(engine.layer);
                if(!surface || texture.width!=surface.texture.width || texture.height!=surface.texture.height || texture.pixelFormat!=surface.texture.pixelFormat){both=false;continue;}
                auto copyCB=[queue commandBuffer];
                id<CAMetalDrawable> repeatSource=nil;
                if(cap>0 && duplicateCap()==cap){
                    // The generated snapshot is private to this pair. Grain it once
                    // and keep it alive until both physical copies finish.
                    repeatSource=i ? renderSurface(engine.layer) : generated;
                }
                if(repeatSource){
                    if(i){
                        auto snapshot=[copyCB blitCommandEncoder];
                        copy(snapshot,texture,repeatSource.texture);
                        [snapshot endEncoding];
                    }
                    encodeGrain(copyCB,repeatSource);
                    texture=repeatSource.texture;
                }
                auto blit=[copyCB blitCommandEncoder];
                copy(blit,texture,surface.texture);
                [blit endEncoding];
                if(!repeatSource)encodeGrain(copyCB,surface);
                if(cap>0){
                    // Finish the blit early. A Metal scheduled callback can fire well
                    // before scanout, allowing two ready frames to bunch together.
                    auto copied=dispatch_semaphore_create(0);
                    [copyCB addCompletedHandler:^(id<MTLCommandBuffer> done){dispatch_semaphore_signal(copied);}];
                    [copyCB commit];
                    if(dispatch_semaphore_wait(copied,dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC)) ||
                       copyCB.status!=MTLCommandBufferStatusCompleted){both=false;break;}
                    double wait=slot-CACurrentMediaTime()-(useHold ? spacing : fixed ? tick*1.5 : handoffLead>0 ? handoffLead : .001);
                    if(wait>0){
                        static const mach_timebase_info_data_t timer=[]{
                            mach_timebase_info_data_t info;
                            mach_timebase_info(&info);
                            return info;
                        }();
                        const auto ticks=static_cast<uint64_t>(std::min(wait,2*spacing)*1e9*timer.denom/timer.numer);
                        mach_wait_until(mach_absolute_time()+ticks);
                    }
                    if(session!=epoch.load() || !gameplayPresentation()){both=false;break;}
                }
                const double submitted=CACurrentMediaTime();
                if(getenv("CONTROL_TRACK_DEADLINE"))
                    fprintf(stderr,"CONTROL_PAIR_SUBMIT %.7f %.7f %.7f %u\n",planned,copyCB.GPUEndTime,submitted,i);
                dispatch_group_enter(visible);
                [surface addPresentedHandler:^(id<MTLDrawable> drawable){
                    const double t=drawable.presentedTime;
                    // A phase correction changes the handoff time within one pair.
                    // The repeat controller measures delivery against the game cadence.
                    observeCadence(session,cap,logical,t);
                    if(t>0 && session==epoch.load())lastShown.store(t);
                    if(i)renderedTime=t;else generatedTime=t;
                    if(getenv("CONTROL_TRACK_DEADLINE"))fprintf(stderr,"CONTROL_PAIR_FRAME %.7f %.7f %u\n",planned,t,i);
                    if(i)notifyEngineSurface(engine,drawable);
                    if(getenv("CONTROL_METALFX_PACING"))NSLog(@"[ControlMetalFX] %@ %lu shown %.6f planned %.6f submitted %.6f",i?@"rendered":@"generated",n,t,planned,submitted);
                    dispatch_group_leave(visible);
                }];
                if(cap>0){
                    lastDeadline=logical;
                    if(useHold)[surface presentAfterMinimumDuration:slot-previousSlot-.25*tick];
                    else [surface presentAtTime:displayTime];
                    if(repeatSource && session==epoch.load()){
                        const double repeatTime=displayTime+.5/cap;
                        auto layer=engine.layer;
                        id<CAMetalDrawable> d=((id(*)(id,SEL))acquireDrawable)(layer,@selector(nextDrawable));
                        if(d && d.texture.width==repeatSource.texture.width && d.texture.height==repeatSource.texture.height &&
                           d.texture.pixelFormat==repeatSource.texture.pixelFormat && CACurrentMediaTime()<repeatTime){
                            auto repeatCB=[queue commandBuffer];auto encoder=[repeatCB blitCommandEncoder];
                            copy(encoder,repeatSource.texture,d.texture);[encoder endEncoding];
                            auto ready=dispatch_semaphore_create(0);
                            [repeatCB addCompletedHandler:^(id<MTLCommandBuffer> completed){
                                (void)repeatSource.texture;
                                dispatch_semaphore_signal(ready);
                            }];
                            [repeatCB commit];
                            if(!dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC)) &&
                               repeatCB.status==MTLCommandBufferStatusCompleted && session==epoch.load() && gameplayPresentation()){
                                const double delay=repeatTime-CACurrentMediaTime()-handoffLead;
                                if(delay>0)std::this_thread::sleep_for(std::chrono::duration<double>(std::min(delay,.5/cap)));
                                if(session==epoch.load() && duplicateCap()==cap){
                                    if(getenv("CONTROL_TRACK_DEADLINE"))[d addPresentedHandler:^(id<MTLDrawable> shown){
                                        fprintf(stderr,"CONTROL_REPEAT %.7f %.7f\n",repeatTime,shown.presentedTime);
                                    }];
                                    if(getenv("CONTROL_TRACK_DEADLINE"))
                                        fprintf(stderr,"CONTROL_REPEAT_SUBMIT %.7f %.7f %.7f\n",repeatTime,repeatCB.GPUEndTime,CACurrentMediaTime());
                                    [d presentAtTime:repeatTime];
                                }
                            }
                        }
                    }
                }else{
                    lastDeadline=0;
                    [copyCB addScheduledHandler:^(id<MTLCommandBuffer> scheduled){
                        if(minimum>0)[surface presentAfterMinimumDuration:minimum];
                        else [surface present];
                    }];
                    [copyCB commit];
                }
            }
            if(cap>0){
                // Return the slot only after presentation, but let the next pair
                // enter the GPU queue before this pair leaves the display.
                dispatch_group_notify(visible,dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE,0),^{
                    if(balancePair && both && session==epoch.load() && renderedTime>generatedTime && generatedTime>0)
                        pairPhase.observe(session,cap,renderedTime-generatedTime-idealSpacing);
                    countPair(session,both && renderedTime>generatedTime && generatedTime>0);
                    dispatch_semaphore_signal(slots);
                });
                return;
            }
            if(dispatch_group_wait(visible,dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC)) || !(renderedTime>generatedTime && generatedTime>0))both=false;
            countPair(session,both);dispatch_semaphore_signal(slots);
        }
    });
    return true;
}
static bool presentPair(id<MTLCommandBuffer> cb,id<CAMetalDrawable> original,double duration){
    std::lock_guard<std::recursive_mutex> hold(lock);
    if(!gameplayPresentation() || !frameGenerationEnabled() || !state.ready || ![original conformsToProtocol:@protocol(CAMetalDrawable)])return false;
    state.ready=NO;
    auto c=original.texture, d=state.depth,m=state.motion;
    auto scaler=state.scaler;
    if(c.width!=scaler.outputWidth || c.height!=scaler.outputHeight || c.device!=scaler.outputTexture.device)return false;
    if(c.framebufferOnly){
        // Only change the layer identified by a gameplay encode and presentation.
        original.layer.framebufferOnly=NO;
        return false;
    }
    auto hud=resolvedHud();
    if(hud.width!=c.width || hud.height!=c.height)hud=nil;
    if(!state.effect){
        auto desc=[MTLFXFrameInterpolatorDescriptor new];
        desc.inputWidth=scaler.inputWidth;desc.inputHeight=scaler.inputHeight;
        desc.outputWidth=c.width;desc.outputHeight=c.height;
        desc.colorTextureFormat=c.pixelFormat;desc.outputTextureFormat=c.pixelFormat;
        desc.depthTextureFormat=d.pixelFormat;desc.motionTextureFormat=m.pixelFormat;
        desc.uiTextureFormat=MTLPixelFormatInvalid;
        desc.requiresPrevColorTexture=NO;
        state.effect=[desc newFrameInterpolatorWithDevice:cb.device];
        if(!state.effect)return false;
        state.output=copyTarget(c,state.effect.outputTextureUsage|MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite);
        NSLog(@"[ControlMetalFX] present color=%lu HUD=%lu",(unsigned long)c.pixelFormat,(unsigned long)hud.pixelFormat);
    }
    auto fg=state.effect;
    if(!state.output || fg.colorTextureFormat!=c.pixelFormat)return false;
    auto p=state.projection;
    double z0=-p.columns[3].z/p.columns[2].z;
    double z1=(p.columns[3].w-p.columns[3].z)/(p.columns[2].z-p.columns[2].w);
    double near=fmin(fabs(z0),fabs(z1)), far=fmax(fabs(z0),fabs(z1));
    if(!isfinite(near)||!isfinite(far)||near<=0||far<=near)return false;
    double now=CACurrentMediaTime(),delta=now-state.previousTime;
    fg.shouldResetHistory=!state.frames || scaler.reset || delta>.25;
    fg.deltaTime=state.frames?fmin(delta,.25):1./60.;
    fg.nearPlane=near;fg.farPlane=far;fg.fieldOfView=2*atan(1/fabs(p.columns[1].y))*180/M_PI;
    fg.aspectRatio=fabs(p.columns[1].y/p.columns[0].x);
    fg.motionVectorScaleX=scaler.motionVectorScaleX;fg.motionVectorScaleY=scaler.motionVectorScaleY;
    fg.jitterOffsetX=scaler.jitterOffsetX;fg.jitterOffsetY=scaler.jitterOffsetY;
    fg.depthReversed=controlDepthReversed(scaler);fg.contentWidth=scaler.inputContentWidth;fg.contentHeight=scaler.inputContentHeight;
    if(hud && !state.hudPipelines){
        state.hudPipelines=makeHudPipelines(cb.device);
        state.sceneForInterpolation=copyTarget(c,fg.colorTextureUsage|MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite);
    }
    if(hud){
        if(!state.hudPipelines || !state.sceneForInterpolation)return false;
        auto enc=[cb computeCommandEncoder];
        enc.label=@"Control exclude HUD before interpolation";
        [enc setComputePipelineState:state.hudPipelines[0]];
        [enc setTexture:hud atIndex:0];[enc setTexture:c atIndex:1];[enc setTexture:state.sceneForInterpolation atIndex:2];
        [enc dispatchThreads:MTLSizeMake(c.width,c.height,1) threadsPerThreadgroup:MTLSizeMake(16,16,1)];
        [enc endEncoding];
    }
    fg.colorTexture=hud ? state.sceneForInterpolation : c;fg.depthTexture=d;fg.motionTexture=m;fg.outputTexture=state.output;
    fg.uiTexture=nil;fg.uiTextureComposited=NO;
    [fg encodeToCommandBuffer:cb];
    state.previousTime=now;
    state.frames++;
    if(fg.shouldResetHistory || !hud)state.resetCoverage=YES;
    if(fg.shouldResetHistory)return false;
    if(hud){
        if(!state.hudCoverage){
            auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:c.width height:c.height mipmapped:NO];
            desc.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
            desc.storageMode=MTLStorageModePrivate;
            state.hudCoverage=[cb.device newTextureWithDescriptor:desc];
            state.resetCoverage=YES;
        }
        if(!state.hudPipelines || !state.hudCoverage)return false;
        auto enc=[cb computeCommandEncoder];
        enc.label=@"Control HUD resolve";
        [enc setComputePipelineState:state.hudPipelines[1]];
        [enc setTexture:hud atIndex:0];[enc setTexture:c atIndex:1];
        [enc setTexture:state.output atIndex:2];[enc setTexture:state.hudCoverage atIndex:3];
        bool reset=state.resetCoverage;
        [enc setBytes:&reset length:sizeof(reset) atIndex:0];
        [enc dispatchThreads:MTLSizeMake(c.width,c.height,1) threadsPerThreadgroup:MTLSizeMake(16,16,1)];
        [enc endEncoding];
        state.resetCoverage=NO;
    }
    if(getenv("CONTROL_METALFX_MEASURE") && (state.frames==15 || state.frames==60 || state.frames==120))
        measurePair(cb,c,state.output,hud ? state.hudCoverage : nil);
    static bool offscreen=getenv("CONTROL_METALFX_COMPARE_ONLY")!=nullptr;
    if(offscreen)return false;
    if(!objc_getAssociatedObject(original.layer,&managedLayer)){
        original.layer.maximumDrawableCount=3;
        objc_setAssociatedObject(original.layer,&managedLayer,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"[ControlMetalFX] engine back buffers separated; %lu display surfaces",(unsigned long)original.layer.maximumDrawableCount);
    }
    if(isEngineSurface(original)){
        if(enqueuePair(cb,original,state.output,duration>0 ? duration*.5 : 0,delta,state.frames))return true;
        countPair(epoch.load(),false);
        if(getenv("CONTROL_METALFX_PACING")){
            const auto n=state.frames;
            [original addPresentedHandler:^(id<MTLDrawable> dr){NSLog(@"[ControlMetalFX] fallback %lu shown %.6f",n,dr.presentedTime);}];
        }
    }
    return false;

}
static void measureNative(id<MTLDrawable> d){
    if(d && !frameGenerationEnabled() && getenv("CONTROL_METALFX_PACING"))
        [d addPresentedHandler:^(id<MTLDrawable> shown){NSLog(@"[ControlMetalFX] native shown %.6f",shown.presentedTime);}];
}
int scenePresentationRate();
// Track the timeline on its drawable layer so a replacement layer starts fresh.
@interface ControlFrameTimeline : NSObject {
@public
    int rate;
    unsigned session;
    double target;
}
@end
@implementation ControlFrameTimeline
@end
static char timelineKey,sceneLayerKey;
static double scenePresentationTime(id<MTLDrawable> drawable, id<MTLCommandBuffer> cb){
    if(![drawable conformsToProtocol:@protocol(CAMetalDrawable)])return 0;
    auto surface=(id<CAMetalDrawable>)drawable;
    CAMetalLayer *layer=surface.layer;
    const int cap=scenePresentationRate();
    if(cap<=0){
        objc_setAssociatedObject(layer,&timelineKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return 0;
    }
    if(!objc_getAssociatedObject(layer,&sceneLayerKey))objc_setAssociatedObject(layer,&sceneLayerKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Only three timed drawables may await presentation across all game layers.
    // A missing callback takes the native immediate path after a bounded wait.
    static dispatch_semaphore_t slots=dispatch_semaphore_create(3);
    const auto timeout=NSThread.isMainThread ? DISPATCH_TIME_NOW :
        dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC/cap);
    if(dispatch_semaphore_wait(slots,timeout))return -1;
    const auto generation=epoch.load();
    const double now=CACurrentMediaTime(),period=1.0/cap;
    double target, wait;
    @synchronized(layer){
        ControlFrameTimeline *clock=objc_getAssociatedObject(layer,&timelineKey);
        if(!clock){
            clock=[ControlFrameTimeline new];
            objc_setAssociatedObject(layer,&timelineKey,clock,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        const double previous=(clock->rate==cap && clock->session==generation) ? clock->target : 0;
        wait=std::clamp(previous-now,0.0,period);
        if(NSThread.isMainThread)wait=0;
        target=frameDeadline(now+wait,previous,cap);
        clock->rate=cap;
        clock->session=generation;
        clock->target=target;
    }
    // Some layers recycle superseded drawables immediately. Bound render-ahead
    // even when nextDrawable supplies no back pressure.
    if(wait>0 && !NSThread.isMainThread)
        std::this_thread::sleep_for(std::chrono::duration<double>(wait));
    static const bool trace=getenv("CONTROL_TRACK_DEADLINE")!=nullptr;
    const double submitted=CACurrentMediaTime();
    target=std::min(target,submitted+period);
    if(trace){
        [cb addCompletedHandler:^(id<MTLCommandBuffer> done){
            fprintf(stderr,"CONTROL_GPU %.7f %.7f %.7f %.7f %.7f\n",
                submitted,target,done.kernelEndTime,done.GPUStartTime,done.GPUEndTime);
        }];
    }
    [surface addPresentedHandler:^(id<MTLDrawable> shown){
        dispatch_semaphore_signal(slots);
        observeCadence(generation,cap,target,shown.presentedTime);
        if(trace)fprintf(stderr,"CONTROL_TARGET %.7f %.7f %.7f\n",submitted,target,shown.presentedTime);
    }];
    return target;
}
static int duplicateCap(){
    extern bool hasRecentSceneEncode();
    if(!hasRecentSceneEncode() && !controlHudLoaded())return 0;
    const int cap=scenePresentationRate(),minimum=adaptiveRefreshFloor();
    const int maximum=displayMaximumRate();
    if(canDoublePresent(cap,minimum,maximum))return cap;
    if(minimum<=0 || cap<=minimum || cap>maximum/2)return 0;
    std::lock_guard<std::mutex> guard(cadenceLock);
    return cadenceEpoch==epoch.load() && cadenceCap==cap && cadenceFloor==minimum &&
           cadenceMax==maximum && cadence.repeats ? cap : 0;
}
// A repeat carries the already grained pixels of the same game frame.
static void repeatAt(id<MTLCommandBuffer> original,id<CAMetalDrawable> source,
                     double deadline,int cap){
    static dispatch_queue_t serial=dispatch_queue_create("Control display repeats",DISPATCH_QUEUE_SERIAL);
    // Skip a redundant copy while the previous repeat still owns a drawable.
    // Overlapping repeat requests can stall the renderer inside nextDrawable.
    static dispatch_semaphore_t available=dispatch_semaphore_create(1);
    if(dispatch_semaphore_wait(available,DISPATCH_TIME_NOW))return;
    const unsigned session=epoch.load();
    // Below the VRR floor the repeat has a regular time slot. Acquire its
    // drawable while the original is executing, then copy only completed pixels.
    const bool reserveEarly=cap<=adaptiveRefreshFloor();
    auto ready=reserveEarly ? dispatch_semaphore_create(0) : nil;
    if(reserveEarly)[original addCompletedHandler:^(id<MTLCommandBuffer>){dispatch_semaphore_signal(ready);}];
    auto show=^(id<MTLCommandBuffer> done){
        dispatch_async(serial,^{@autoreleasepool{
            if((!reserveEarly && done.status!=MTLCommandBufferStatusCompleted) || epoch.load()!=session ||
               duplicateCap()!=cap || CACurrentMediaTime()>=deadline){
                dispatch_semaphore_signal(available);return;
            }
            auto layer=source.layer;
            id<CAMetalDrawable> d=((id(*)(id,SEL))acquireDrawable)(layer,@selector(nextDrawable));
            if(!d || d.texture.width!=source.texture.width || d.texture.height!=source.texture.height ||
               d.texture.pixelFormat!=source.texture.pixelFormat || epoch.load()!=session ||
               duplicateCap()!=cap || CACurrentMediaTime()>=deadline){
                dispatch_semaphore_signal(available);return;
            }
            if(reserveEarly){
                const double remaining=deadline-CACurrentMediaTime();
                if(remaining<=0 || dispatch_semaphore_wait(ready,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(remaining*NSEC_PER_SEC))) ||
                   done.status!=MTLCommandBufferStatusCompleted || epoch.load()!=session || CACurrentMediaTime()>=deadline){
                    dispatch_semaphore_signal(available);return;
                }
            }
            static id<MTLCommandQueue> queue;
            if(!queue || queue.device!=d.texture.device)queue=[d.texture.device newCommandQueue];
            auto cb=[queue commandBuffer]; auto blit=[cb blitCommandEncoder];
            copy(blit,source.texture,d.texture);[blit endEncoding];
            [cb addCompletedHandler:^(id<MTLCommandBuffer> finished){(void)source.texture;}];
            [cb addScheduledHandler:^(id<MTLCommandBuffer> scheduled){
                if(epoch.load()!=session || duplicateCap()!=cap){
                    dispatch_semaphore_signal(available);return;
                }
                [d addPresentedHandler:^(id<MTLDrawable> shown){
                    if(getenv("CONTROL_TRACK_DEADLINE"))fprintf(stderr,"CONTROL_REPEAT %.7f %.7f\n",deadline,shown.presentedTime);
                    dispatch_semaphore_signal(available);
                }];
                [d presentAtTime:deadline];
            }];
            [cb commit];
        }});
    };
    if(reserveEarly)[original addScheduledHandler:show];
    else [original addCompletedHandler:show];
}
static bool displayLinkOwnsPresentation(){
#ifdef CONTROL_STORE_BUILD
    const char *mode=getenv("RMD_METAL_FRAMEPACING_MODE");
    return mode && (!strcmp(mode,"1") || !strcmp(mode,"2") || !strcmp(mode,"3"));
#else
    return false;
#endif
}
// Queue the two physical presentations in order, after the source image completes.
// A separate permit bounds outstanding real images while the engine keeps rendering.
static bool orderedCopies(id<MTLCommandBuffer> original,id<CAMetalDrawable> source,int cap,SEL at,IMP native,bool &deadlineAttempted){
    static dispatch_semaphore_t frames=dispatch_semaphore_create(2);
    static dispatch_queue_t serial=dispatch_queue_create("Control ordered scanout",DISPATCH_QUEUE_SERIAL);
    static const bool traceCopy=getenv("CONTROL_TRACE_SCANOUT_COPY")!=nullptr;
    if(dispatch_semaphore_wait(frames,DISPATCH_TIME_NOW)){
        if(traceCopy)fprintf(stderr,"CONTROL_SCANOUT_FALLBACK %.7f\n",CACurrentMediaTime());
        return false;
    }
    const unsigned session=epoch.load();
    deadlineAttempted=true;
    const double first=scenePresentationTime(source,original);
    if(first<=0){dispatch_semaphore_signal(frames);return false;}

    [original addCompletedHandler:^(id<MTLCommandBuffer> done){
        dispatch_async(serial,^{@autoreleasepool{
            static id<MTLCommandQueue> queue;
            bool realSubmitted=false;
            if(done.status==MTLCommandBufferStatusCompleted){
                for(int i=0;i<2;i++){@autoreleasepool{
                    const double target=first+i*.5/cap;
                    if(epoch.load()!=session || scenePresentationRate()!=cap || (i && CACurrentMediaTime()>=target))break;
                    const double acquireStart=traceCopy ? CACurrentMediaTime() : 0;
                    id<CAMetalDrawable> d=((id(*)(id,SEL))acquireDrawable)(source.layer,@selector(nextDrawable));
                    const double acquired=traceCopy ? CACurrentMediaTime() : 0;
                    if(!d || source.texture.width!=d.texture.width || source.texture.height!=d.texture.height ||
                       source.texture.pixelFormat!=d.texture.pixelFormat || epoch.load()!=session ||
                       (i && CACurrentMediaTime()>=target))break;
                    if(queue.device!=d.texture.device)queue=[d.texture.device newCommandQueue];
                    auto buffer=[queue commandBuffer];
                    if(!buffer)break;
                    auto enc=[buffer blitCommandEncoder];
                    if(!enc)break;
                    copy(enc,source.texture,d.texture);[enc endEncoding];
                    [buffer addCompletedHandler:^(id<MTLCommandBuffer> finished){(void)source.texture;}];
                    if(!i){
                        observeFPS(d);
                        [d addPresentedHandler:^(id<MTLDrawable> shown){
                            notifyEngineSurface(source,shown);
                            dispatch_semaphore_signal(frames);
                        }];
                        realSubmitted=true;
                    }else if(getenv("CONTROL_TRACK_DEADLINE")){
                        [d addPresentedHandler:^(id<MTLDrawable> shown){
                            fprintf(stderr,"CONTROL_REPEAT %.7f %.7f\n",target,shown.presentedTime);
                        }];
                    }
                    if(traceCopy){
                        const double encoded=CACurrentMediaTime();
                        [buffer addCompletedHandler:^(id<MTLCommandBuffer> finished){
                            fprintf(stderr,"CONTROL_SCANOUT_COPY %d %.7f %.7f %.7f %.7f %.7f %.7f\n",
                                    i,target,acquireStart,acquired,encoded,finished.GPUStartTime,finished.GPUEndTime);
                        }];
                    }
                    ((void(*)(id,SEL,id,double))native)(buffer,at,d,target);
                    [buffer commit];
                }}
            }
            if(!realSubmitted){
                if(traceCopy)fprintf(stderr,"CONTROL_SCANOUT_UNSUBMITTED %.7f %.7f\n",first,CACurrentMediaTime());
                notifyEngineSurface(source,nil);
                dispatch_semaphore_signal(frames);
            }
        }});
    }];
    return true;
}
static void installPresent(Class cls){
    static std::once_flag once;
    std::call_once(once,[&]{
        SEL simple=@selector(presentDrawable:), timed=@selector(presentDrawable:afterMinimumDuration:);
        Method a=class_getInstanceMethod(cls,simple),b=class_getInstanceMethod(cls,timed);
        IMP origA=method_getImplementation(a), origB=method_getImplementation(b);
        auto put=[&](SEL sel,Method m,IMP imp){
            if(!class_addMethod(cls,sel,imp,method_getTypeEncoding(m)))method_setImplementation(m,imp);
        };
        SEL at=@selector(presentDrawable:atTime:);
        Method c=class_getInstanceMethod(cls,at);IMP origC=method_getImplementation(c);
        // All three MTLCommandBuffer entry points share the same drawable preparation.
        auto present=^(id cb,id dr,SEL requested,double t){
            const bool linkOwned=displayLinkOwnsPresentation();
            if(!linkOwned && requested!=at && presentPair(cb,dr,t))return;
            const int repeat=linkOwned ? 0 : duplicateCap();
            id<CAMetalDrawable> source=repeat && isEngineSurface(dr) ? dr : nil;
            if(source)encodeGrain(cb,source);
            bool deadlineAttempted=false;
            if(source && !frameGenerationEnabled() &&
               useOrderedRepeats(repeat,adaptiveRefreshFloor(),displayMaximumRate()) &&
               orderedCopies(cb,source,repeat,at,origC,deadlineAttempted))return;
            dr=resolveRenderSurface(dr,cb);
            if(!dr)return;
            if(!source)encodeGrain(cb,dr);
            measureNative(dr);
            const double deadline=deadlineAttempted ? -1 : (linkOwned ? 0 : scenePresentationTime(dr,cb));
            if(deadline>0){
                if(source)repeatAt(cb,source,deadline+.5/repeat,repeat);
                ((void(*)(id,SEL,id,double))origC)(cb,at,dr,deadline);
            }else if(linkOwned || deadline<0 || requested==simple){
                ((void(*)(id,SEL,id))origA)(cb,simple,dr);
            }else{
                ((void(*)(id,SEL,id,double))(requested==timed?origB:origC))(cb,requested,dr,t);
            }
        };
        put(simple,a,imp_implementationWithBlock(^(id cb,id dr){present(cb,dr,simple,0);}));
        put(timed,b,imp_implementationWithBlock(^(id cb,id dr,double t){present(cb,dr,timed,t);}));
        put(at,c,imp_implementationWithBlock(^(id cb,id dr,double t){present(cb,dr,at,t);}));
    });
}
void updateReflectionFiltering();
void updateDepthOfField();
void installPresentationLayer(){
    loadFPSPreference();
    watchGameWindow();
    generation.store(getenv("CONTROL_METALFX_TEST_INTERPOLATION")!=nullptr || [[NSUserDefaults standardUserDefaults] boolForKey:@"ControlMetalFXFrameGeneration"]);
    auto m=class_getInstanceMethod(CAMetalLayer.class,@selector(nextDrawable));
    acquireDrawable=method_getImplementation(m);
    method_setImplementation(m,imp_implementationWithBlock(^id(CAMetalLayer *layer){
        updateReflectionFiltering();
        updateDepthOfField();
        if(!displayLinkOwnsPresentation() && ((duplicateCap() && objc_getAssociatedObject(layer,&sceneLayerKey)) ||
           (gameplayPresentation() && frameGenerationEnabled() && objc_getAssociatedObject(layer,&managedLayer)))){
            auto surface=renderSurface(layer);if(surface)return surface;
        }
        return physicalSurface(layer);
    }));
    // Install even with frame generation and MetalFX upscaling both off.
    auto queue=[MTLCreateSystemDefaultDevice() newCommandQueue];
    auto buffer=[queue commandBuffer];
    if(buffer)installPresent(object_getClass(buffer));
}
void trialInterpolation(id<MTLFXTemporalScaler> scaler,id<MTLCommandBuffer> cb){
    if(!frameGenerationEnabled())return;
    lastScalerEncode.store(CACurrentMediaTime());
    if(!controlHudLoaded() || !windowSettled.load())return;
    std::lock_guard<std::recursive_mutex> hold(lock);
    simd_double4x4 projection;
    bool camera=readProjection(&projection);
    hasCamera.store(camera);
    if(!camera)return;
    auto d=scaler.depthTexture,m=scaler.motionTexture;
    hasMotionDepth.store(d && m);
    if(!d || !m)return;
    lastGameplayEncode.store(CACurrentMediaTime());
    installPresent(object_getClass(cb));
    static unsigned priorEpoch=0;
    unsigned current=epoch.load();
    if(priorEpoch!=current){state=nil;priorEpoch=current;}
    if(state.scaler!=scaler){
        state=[ControlInterpolationState new];
        state.scaler=scaler;
        state.depth=copyTarget(d,MTLTextureUsageShaderRead);
        state.motion=copyTarget(m,MTLTextureUsageShaderRead);
    }
    if(!state.depth || !state.motion)return;
    auto blit=[cb blitCommandEncoder];
    if(scaler.fence)[blit waitForFence:scaler.fence];
    copy(blit,d,state.depth);
    copy(blit,m,state.motion);
    if(scaler.fence)[blit updateFence:scaler.fence];
    [blit endEncoding];
    state.projection=projection;
    state.ready=YES;
}
