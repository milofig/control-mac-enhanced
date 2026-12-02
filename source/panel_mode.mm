#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <QuartzCore/CAMetalLayer.h>
#import <IOKit/graphics/IOGraphicsTypes.h>
#import <IOKit/IOKitLib.h>

static NSWindow *gameWindow(){
    static __weak NSWindow *lastGameWindow;
    for(NSWindow *w in NSApp.orderedWindows){
        if(![w isKindOfClass:NSClassFromString(@"Window")] || !w.screen ||
           w.contentView.bounds.size.height<=200)continue;
        lastGameWindow=w;
        return w;
    }
    return lastGameWindow;
}
#include <atomic>
static std::atomic<double> scanPeriod{0};
static std::atomic<int> adaptiveFloor{0};
int adaptiveRefreshFloor(){return adaptiveFloor.load();}
double fixedRefreshPeriod(){return scanPeriod.load();}
void updateDisplayCap(NSString *,int);
static void refreshDisplayCap(){
    NSScreen *screen=gameWindow().screen;
    const double shortest=screen.minimumRefreshInterval;
    const double longest=screen.maximumRefreshInterval;
    adaptiveFloor.store(longest>shortest && shortest>0 ? (int)std::lround(1./longest) : 0);
    scanPeriod.store(shortest>0 && fabs(screen.maximumRefreshInterval-shortest)<.000001 ? shortest : 0);
    if(!screen)return;
    CGDirectDisplayID display=[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID(display);
    if(!uuid)return;
    NSString *identifier=CFBridgingRelease(CFUUIDCreateString(nullptr,uuid));
    CFRelease(uuid);
    updateDisplayCap(identifier,(int)screen.maximumFramesPerSecond);
}
static bool usesCameraDisplay(NSScreen *s){
    return s && CGDisplayIsBuiltin([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue]) && s.safeAreaInsets.top>0;
}
// Use an identified monitor's preferred base EDID timing only when a
// matching unscaled mode exists. Some tiled/DisplayID monitors omit it.
static NSSize preferredTiming(CGDirectDisplayID display,NSArray *modes){
    unsigned vendor=CGDisplayVendorNumber(display),model=CGDisplayModelNumber(display),serial=CGDisplaySerialNumber(display);
    if(!vendor || !model)return NSZeroSize;
    NSSize found=NSZeroSize;
    for(NSString *service in @[@"IOPortTransportStateDisplayPort",@"IOPortTransportStateHDMI",@"IODisplayConnect"]){
        io_iterator_t it=0;
        if(IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching(service.UTF8String),&it)!=KERN_SUCCESS)continue;
        io_object_t obj;
        while((obj=IOIteratorNext(it))){
            id blob=CFBridgingRelease(IORegistryEntryCreateCFProperty(obj,CFSTR("EDID"),kCFAllocatorDefault,0));
            if(!blob)blob=CFBridgingRelease(IORegistryEntryCreateCFProperty(obj,CFSTR("IODisplayEDID"),kCFAllocatorDefault,0));
            IOObjectRelease(obj);
            if(![blob isKindOfClass:NSData.class] || [blob length]<128)continue;
            const uint8_t *b=(const uint8_t *)[blob bytes];
            unsigned checksum=0;for(int i=0;i<128;++i)checksum+=b[i];
            uint32_t idSerial;memcpy(&idSerial,b+12,4);
            if(memcmp(b,"\x00\xff\xff\xff\xff\xff\xff\x00",8) || (checksum&255) ||
               (unsigned)(b[8]*256+b[9])!=vendor || (unsigned)(b[10]+256*b[11])!=model ||
               (serial && serial!=idSerial) || !(b[24]&2) || !(b[54]||b[55]))continue;
            NSSize size=NSMakeSize(b[56]+((b[58]&240)<<4),b[59]+((b[61]&240)<<4));
            if(found.width && !NSEqualSizes(size,found)){IOObjectRelease(it);return NSZeroSize;}
            found=size;
        }
        IOObjectRelease(it);
    }
    for(id item in modes){
        CGDisplayModeRef m=(__bridge CGDisplayModeRef)item;
        if(CGDisplayModeGetWidth(m)==found.width && CGDisplayModeGetPixelWidth(m)==found.width &&
           CGDisplayModeGetHeight(m)==found.height && CGDisplayModeGetPixelHeight(m)==found.height)return found;
    }
    return NSZeroSize;
}
static NSSize nativePanel(NSScreen *s, NSSize *physical=nullptr){
    if(!s)return NSZeroSize;
    auto display=[s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    NSDictionary *options=@{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes:@YES};
    NSArray *modes=CFBridgingRelease(CGDisplayCopyAllDisplayModes(display,(__bridge CFDictionaryRef)options));
    NSSize pixels=NSZeroSize;
    for(id value in modes){
        auto mode=(__bridge CGDisplayModeRef)value;
        if(CGDisplayModeGetIOFlags(mode)&kDisplayModeNativeFlag){
            pixels=NSMakeSize(CGDisplayModeGetPixelWidth(mode),CGDisplayModeGetPixelHeight(mode));
            break;
        }
    }
    if(pixels.width==0)pixels=preferredTiming(display,modes);
    if(pixels.width==0){
        // A scaled desktop's backing surface is not a native timing. Keep the
        // engine's current modes available until the panel can be identified.
        if(physical)*physical=NSZeroSize;
        return NSZeroSize;
    }
    NSSize screen=s.frame.size;
    if((pixels.width>pixels.height)!=(screen.width>screen.height))
        pixels=NSMakeSize(pixels.height,pixels.width);
    if(physical)*physical=pixels;
    if(usesCameraDisplay(s) && screen.height>0){
        // Prefer the display's full-width compatibility mode below the camera.
        CGFloat limit=floor(pixels.height*(screen.height-s.safeAreaInsets.top)/screen.height);
        CGFloat best=0;
        for(id value in modes){
            auto mode=(__bridge CGDisplayModeRef)value;
            auto h=CGDisplayModeGetPixelHeight(mode);
            if(CGDisplayModeGetPixelWidth(mode)==pixels.width && h<=limit)
                best=MAX(best,(CGFloat)h);
        }
        pixels.height=best>0?best:limit;
    }
    return pixels;
}
// The supported app.dylib variants use only contentView.frame.size and
// backingScaleFactor on the argument to postResizeEvent:fullscreen:.
// The stock delegate still constructs and enqueues the engine event.
@interface ControlResizeMetrics : NSObject
@property(nonatomic) NSRect frame;
@end
@implementation ControlResizeMetrics
-(id)contentView{return self;}
-(CGFloat)backingScaleFactor{return 1;}
@end

static NSSize fullscreenResizePixels(NSSize backing,NSSize usable,NSSize physical,NSSize selected){
    if(usable.width<=0 || usable.height<=0 ||
       (backing.width<=physical.width && backing.height<=physical.height))return NSZeroSize;
    if(NSEqualSizes(selected,physical) ||
       (selected.width>0 && selected.height>0 && selected.width<=usable.width && selected.height<=usable.height))
        return selected;
    return usable;
}
static NSString *const outputKey=@"ControlFullscreenOutputChoice";
static void refreshOutputBacking();
void chooseFullscreenOutput(NSString *choice){
    if([[NSUserDefaults.standardUserDefaults stringForKey:outputKey] isEqual:choice])return;
    [NSUserDefaults.standardUserDefaults setObject:choice forKey:outputKey];
    if([NSUserDefaults.standardUserDefaults boolForKey:@"ControlPreferDirectPresent"])
        dispatch_async(dispatch_get_main_queue(),^{refreshOutputBacking();});
}
static NSDictionary *rendererSettings(){
    NSURL *support=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *file=[[support URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier] URLByAppendingPathComponent:@"renderer.ini"];
    NSData *data=[NSData dataWithContentsOfURL:file];
    id settings=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
    return [settings isKindOfClass:NSDictionary.class]?settings:nil;
}
static NSSize selectedOutput(NSSize usable,NSSize physical){
    if(usable.width<=0 || usable.height<=0)return NSZeroSize;
    NSString *choice=[NSUserDefaults.standardUserDefaults stringForKey:outputKey];
    if([choice isEqualToString:@"native"])return usable;
    if([choice isEqualToString:@"full"])return physical;
    NSArray *parts=[choice componentsSeparatedByString:@"x"];
    if(parts.count!=2)return NSZeroSize;
    NSSize size=NSMakeSize([parts[0] integerValue],[parts[1] integerValue]);
    if(size.width<=0 || size.height<=0)return NSZeroSize;
    CGFloat scale=MIN(1.,MIN(usable.width/size.width,usable.height/size.height));
    return NSMakeSize(MAX(1,round(size.width*scale)),MAX(1,round(size.height*scale)));
}
static void installFullscreenResize(){
    Class cls=NSClassFromString(@"WindowDelegate");
    SEL sel=NSSelectorFromString(@"postResizeEvent:fullscreen:");
    Method method=class_getInstanceMethod(cls,sel);
    if(!method)return;
    using PostResize=void(*)(id,SEL,id,BOOL);
    PostResize original=(PostResize)method_getImplementation(method);
    IMP replacement=imp_implementationWithBlock(^(id delegate,NSWindow *window,BOOL fullscreen){
        if(fullscreen && NSThread.isMainThread && window.screen){
            NSSize size=window.contentView.frame.size;
            NSSize backing=NSMakeSize(size.width*window.backingScaleFactor,size.height*window.backingScaleFactor);
            NSSize physical=NSZeroSize;
            NSSize usable=nativePanel(window.screen,&physical);
            NSSize chosen=selectedOutput(usable,physical);
            if(chosen.width>0 || backing.width>physical.width || backing.height>physical.height){
                NSSize target=chosen;
                if(target.width<=0){
                    NSDictionary *settings=rendererSettings();
                    NSSize selected=NSMakeSize([settings[@"m_iOutputResolutionX"] intValue],[settings[@"m_iOutputResolutionY"] intValue]);
                    target=fullscreenResizePixels(backing,usable,physical,selected);
                }
                if(target.width>0){
                    ControlResizeMetrics *metrics=[ControlResizeMetrics new];
                    metrics.frame=NSMakeRect(0,0,target.width,target.height);
                    original(delegate,sel,metrics,fullscreen);
                    return;
                }
            }
        }
        original(delegate,sel,window,fullscreen);
    });
    method_setImplementation(method,replacement);
}
// A display-mode or focus change can leave an oversized drawable without a
// live-resize callback. Reuse the same engine resize event once things settle.
static void checkFullscreenDrawable(){
    static NSUInteger revision;
    NSUInteger requested=++revision;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(requested!=revision || !NSApp.active)return;
        NSWindow *w=gameWindow();
        if(!w.screen || !w.isOnActiveSpace || !(w.styleMask & NSWindowStyleMaskFullScreen))return;
        CAMetalLayer *layer=(id)w.contentView.layer;
        if(![layer isKindOfClass:CAMetalLayer.class])return;
        NSSize physical=NSZeroSize;
        NSSize usable=nativePanel(w.screen,&physical);
        if(physical.width<=0 || physical.height<=0)return;
        if(![NSUserDefaults.standardUserDefaults stringForKey:outputKey]){
            NSDictionary *settings=rendererSettings();
            NSSize previous=NSMakeSize([settings[@"m_iOutputResolutionX"] intValue],[settings[@"m_iOutputResolutionY"] intValue]);
            if([settings[@"m_eWindowMode"] intValue]==2 && previous.width>0 && previous.height>0){
                if(NSEqualSizes(previous,usable) || previous.width>physical.width || previous.height>physical.height)
                    chooseFullscreenOutput(@"native");
                else if(NSEqualSizes(previous,physical))chooseFullscreenOutput(@"full");
                else chooseFullscreenOutput([NSString stringWithFormat:@"%dx%d",(int)previous.width,(int)previous.height]);
            }
        }
        CGSize actual=layer.drawableSize;
        NSSize chosen=selectedOutput(usable,physical);
        if(chosen.width>0 ? CGSizeEqualToSize(actual,chosen) : (actual.width<=physical.width && actual.height<=physical.height))return;
        NSSize frame=w.contentView.frame.size;
        if(chosen.width==0 && frame.width*w.backingScaleFactor<=physical.width && frame.height*w.backingScaleFactor<=physical.height)return;
        SEL sel=NSSelectorFromString(@"postResizeEvent:fullscreen:");
        id delegate=w.delegate;
        if(![delegate isKindOfClass:NSClassFromString(@"WindowDelegate")] || ![delegate respondsToSelector:sel])return;
        ((void(*)(id,SEL,id,BOOL))[delegate methodForSelector:sel])(delegate,sel,w,YES);
    });
}
// The original window stays key and owns its native fullscreen Space. The
// non-interactive host displays the same Metal view at its drawable's size.
@interface ControlFullHeightHost : NSPanel
@end
@implementation ControlFullHeightHost
-(BOOL)canBecomeKeyWindow{return NO;}
-(BOOL)canBecomeMainWindow{return NO;}
-(NSRect)constrainFrameRect:(NSRect)rect toScreen:(NSScreen *)screen{return rect;}
@end
// Control queries the key window's content layer for drawableSize on input
// and may set it when applying a resolution change.
@interface ControlInputMetalLayer : CAMetalLayer
@property(nonatomic,weak) CAMetalLayer *renderLayer;
@end
@implementation ControlInputMetalLayer
-(CGSize)drawableSize{return self.renderLayer ? self.renderLayer.drawableSize : [super drawableSize];}
-(void)setDrawableSize:(CGSize)size{
    if(self.renderLayer)self.renderLayer.drawableSize=size;
    else [super setDrawableSize:size];
}
@end
// Both windows share their bottom-left screen origin, so stock View handlers
// receive mouse locations in the same screen coordinate system.
@interface ControlFullHeightInput : NSView
@property(nonatomic,weak) NSView *target;
@end
@implementation ControlFullHeightInput
-(BOOL)acceptsFirstResponder{return YES;}
#define FORWARD_EVENT(method) -(void)method:(NSEvent *)e{[self.target method:e];}
FORWARD_EVENT(keyDown)
FORWARD_EVENT(keyUp)
FORWARD_EVENT(flagsChanged)
FORWARD_EVENT(mouseMoved)
FORWARD_EVENT(mouseDown)
FORWARD_EVENT(mouseUp)
FORWARD_EVENT(mouseDragged)
FORWARD_EVENT(rightMouseDown)
FORWARD_EVENT(rightMouseUp)
FORWARD_EVENT(otherMouseDown)
FORWARD_EVENT(otherMouseUp)
FORWARD_EVENT(scrollWheel)
#undef FORWARD_EVENT
@end
static ControlFullHeightHost *host;
static NSWindow *owner;
static NSView *gameView;
static NSResponder *savedResponder;
static NSScreen *cachedScreen;
static NSSize fullPixels;
static bool trackingMenu;

static void returnGameView(){
    if(!host)return;
    [host orderOut:nil];
    host.contentView=nil;
    if([owner.contentView isKindOfClass:ControlFullHeightInput.class]){
        ((ControlInputMetalLayer *)owner.contentView.layer).renderLayer=nil;
        owner.contentView=gameView;
        if(savedResponder)[owner makeFirstResponder:savedResponder];
    }
    host=nil;gameView=nil;owner=nil;savedResponder=nil;
}
bool controlWindowSettled();
static void updateFullHeight(){
    NSWindow *w=owner ?: NSApp.keyWindow;
    NSScreen *screen=w.screen;
    if(!NSApp.active || NSApp.keyWindow!=w || ![w isKindOfClass:NSClassFromString(@"Window")] ||
       !w.isOnActiveSpace || !(w.styleMask & NSWindowStyleMaskFullScreen) || !usesCameraDisplay(screen)){
        returnGameView();return;
    }
    if(screen!=cachedScreen){
        returnGameView();cachedScreen=screen;nativePanel(screen,&fullPixels);
    }
    NSView *view=gameView ?: w.contentView;
    CAMetalLayer *layer=(id)view.layer;
    if(![layer isKindOfClass:CAMetalLayer.class] || !NSEqualSizes(layer.drawableSize,fullPixels)){
        returnGameView();return;
    }
    if(!host){
        if(!controlWindowSettled())return;
        owner=w;gameView=view;savedResponder=w.firstResponder;
        host=[[ControlFullHeightHost alloc]initWithContentRect:screen.frame styleMask:NSWindowStyleMaskNonactivatingPanel
                        backing:NSBackingStoreBuffered defer:NO];
        host.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorMoveToActiveSpace;
        host.becomesKeyOnlyIfNeeded=YES;host.acceptsMouseMovedEvents=YES;host.animationBehavior=NSWindowAnimationBehaviorNone;host.hasShadow=NO;host.excludedFromWindowsMenu=YES;
        ControlFullHeightInput *input=[[ControlFullHeightInput alloc]initWithFrame:view.bounds];
        ControlInputMetalLayer *inputLayer=[ControlInputMetalLayer layer];
        input.layer=inputLayer;input.wantsLayer=YES;
        input.target=view;
        w.contentView=input;
        [w makeFirstResponder:input];
        host.contentView=view;
        [input setFrameSize:host.contentView.bounds.size];
        inputLayer.renderLayer=layer;
        [host orderFront:nil];
    }
    NSPoint p=NSEvent.mouseLocation;
    BOOL reveal=trackingMenu || (p.x>=NSMinX(screen.frame) && p.x<NSMaxX(screen.frame) &&
                          p.y<=NSMaxY(screen.frame) && p.y>=NSMaxY(screen.frame)-screen.safeAreaInsets.top-1);
    // Respect a permanently visible menu bar as well as hover-to-reveal.
    BOOL menuVisible=NSMaxY(screen.visibleFrame)<NSMaxY(screen.frame) &&
        !(NSApp.currentSystemPresentationOptions & (NSApplicationPresentationAutoHideMenuBar|NSApplicationPresentationHideMenuBar));
    NSInteger level=(reveal || menuVisible)?NSMainMenuWindowLevel-1:NSMainMenuWindowLevel+2;
    if(host.level!=level)host.level=level;
}
static NSString *const pendingKey=@"ControlFullHeightOnNextLaunch";
bool fullHeightPending(){return [NSUserDefaults.standardUserDefaults dictionaryForKey:pendingKey]!=nil;}
void cancelFullHeight(){[NSUserDefaults.standardUserDefaults removeObjectForKey:pendingKey];}
bool requestFullHeight(){
    __block NSDictionary *pending=nil;
    dispatch_sync(dispatch_get_main_queue(),^{
        NSWindow *window=gameWindow();NSScreen *screen=window.screen;
        if(!(window.styleMask & NSWindowStyleMaskFullScreen) || !usesCameraDisplay(screen))return;
        NSSize physical;nativePanel(screen,&physical);
        pending=@{@"display":screen.deviceDescription[@"NSScreenNumber"],@"w":@((int)physical.width),@"h":@((int)physical.height)};
    });
    if(pending){[NSUserDefaults.standardUserDefaults setObject:pending forKey:pendingKey];chooseFullscreenOutput(@"full");}
    return pending!=nil;
}
static void applyPendingOutput(){
    NSDictionary *pending=[NSUserDefaults.standardUserDefaults dictionaryForKey:pendingKey];
    if(!pending)return;
    CGDirectDisplayID display=[pending[@"display"] unsignedIntValue];
    int w=[pending[@"w"] intValue],h=[pending[@"h"] intValue];
    if(!CGDisplayIsBuiltin(display) || !CGDisplayIsOnline(display) || w<=0 || h<=0){cancelFullHeight();return;}
    NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Application Support/%@/renderer.ini",NSBundle.mainBundle.bundleIdentifier]];
    NSData *data=[NSData dataWithContentsOfFile:path];if(!data)return;
    id config=[NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    if(![config isKindOfClass:NSMutableDictionary.class] || !config[@"m_iOutputResolutionX"] || !config[@"m_iOutputResolutionY"])return;
    if([config[@"m_eWindowMode"] intValue]!=2){cancelFullHeight();return;}
    config[@"m_iOutputResolutionX"]=@(w);config[@"m_iOutputResolutionY"]=@(h);
    data=[NSJSONSerialization dataWithJSONObject:config options:NSJSONWritingPrettyPrinted error:nil];
    if([data writeToFile:path options:NSDataWritingAtomic error:nil])cancelFullHeight();
}
// Use a native-sized desktop backing surface only while the game owns its
// fullscreen Space. Keep the user's original display mode for focus return.
static CGDirectDisplayID leasedDisplay;
static CGDisplayModeRef desktopMode;
static int32_t leasedModeID;

static void restoreDesktop(){
    if(!desktopMode)return;
    CGDisplayModeRef current=CGDisplayCopyDisplayMode(leasedDisplay);
    if(current && CGDisplayModeGetIODisplayModeID(current)==leasedModeID)
        CGDisplaySetDisplayMode(leasedDisplay,desktopMode,nullptr);
    if(current)CGDisplayModeRelease(current);
    CGDisplayModeRelease(desktopMode);desktopMode=nullptr;
}
static bool hasAdaptiveRefresh(NSScreen *screen){
    return screen.minimumRefreshInterval>0 && screen.maximumRefreshInterval-screen.minimumRefreshInterval>.000001;
}
static void enterNativeBacking(){
    NSWindow *w=gameWindow();
    if(!NSApp.active || !w.keyWindow || !w.onActiveSpace || !(w.styleMask&NSWindowStyleMaskFullScreen))return;
    NSScreen *s=w.screen;
    CGDirectDisplayID display=[s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    if(desktopMode && leasedDisplay!=display)restoreDesktop();
    if(!s || desktopMode || !CGDisplayIsOnline(display))return;
    NSSize panel=NSZeroSize;
    NSSize usable=nativePanel(s,&panel);
    NSSize chosen=selectedOutput(usable,panel);
    CGDisplayModeRef old=CGDisplayCopyDisplayMode(display);
    if(!old)return;
    if(panel.width<=0){
        CGDisplayModeRelease(old);return;
    }
    NSDictionary *opts=@{(__bridge NSString*)kCGDisplayShowDuplicateLowResolutionModes:@YES};
    NSArray *modes=CFBridgingRelease(CGDisplayCopyAllDisplayModes(display,(__bridge CFDictionaryRef)opts));
    // macOS exposes fixed and adaptive timings with identical pixel counts and Hz.
    // Remember rejected candidates per desktop configuration for this session.
    static NSMutableDictionary<NSString *,NSMutableSet<NSNumber *> *> *rejected=[NSMutableDictionary new];
    const bool adaptive=hasAdaptiveRefresh(s);
    NSString *key=[NSString stringWithFormat:@"%u/%d/%d",display,CGDisplayModeGetIODisplayModeID(old),adaptive];
    NSMutableSet *failed=rejected[key];
    if(!failed){failed=[NSMutableSet new];rejected[key]=failed;}
    CGDisplayModeRef best=nullptr;
    double distance=INFINITY;
    // Keep the panel aspect for scanout. Other ratios retain the game’s letterboxing.
    bool sameAspect=chosen.width>0 && fabs(chosen.width*panel.height/panel.width-chosen.height)<=1;
    for(id item in modes){
        auto m=(__bridge CGDisplayModeRef)item;
        double width=CGDisplayModeGetPixelWidth(m),height=CGDisplayModeGetPixelHeight(m);
        bool exact=sameAspect && width==chosen.width && height==chosen.height;
        bool native=(CGDisplayModeGetIOFlags(m)&kDisplayModeNativeFlag) && width==panel.width && height==panel.height;
        if((!exact && !native) ||
           !CGDisplayModeIsUsableForDesktopGUI(m) ||
           fabs(CGDisplayModeGetRefreshRate(m)-CGDisplayModeGetRefreshRate(old))>.1)continue;
        if([failed containsObject:@(CGDisplayModeGetIODisplayModeID(m))])continue;
        const auto differentFlags=(CGDisplayModeGetIOFlags(m)^CGDisplayModeGetIOFlags(old)) & ~kDisplayModeNativeFlag;
        double d=fabs((double)CGDisplayModeGetWidth(m)-CGDisplayModeGetWidth(old))+(differentFlags ? .25 : 0);
        if(!exact && sameAspect)d+=1e7;
        if(CGDisplayModeGetIODisplayModeID(m)==CGDisplayModeGetIODisplayModeID(old))d-=.1;
        if(d<distance){best=m;distance=d;}
    }
    if(best && CGDisplayModeGetIODisplayModeID(best)==CGDisplayModeGetIODisplayModeID(old)){
        CGDisplayModeRelease(old);return;
    }
    if(best && CGDisplaySetDisplayMode(display,best,nullptr)==kCGErrorSuccess){
        desktopMode=old;leasedDisplay=display;leasedModeID=CGDisplayModeGetIODisplayModeID(best);
        const int32_t candidate=leasedModeID;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if(!desktopMode || leasedDisplay!=display || leasedModeID!=candidate)return;
            NSScreen *current=gameWindow().screen;
            if([current.deviceDescription[@"NSScreenNumber"] unsignedIntValue]!=display)return;
            if(hasAdaptiveRefresh(current)==adaptive)return;
            [failed addObject:@(candidate)];
            restoreDesktop();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                enterNativeBacking();
            });
        });
    }else CGDisplayModeRelease(old);
}
static void scheduleNativeBacking(){
    static unsigned revision;
    unsigned ticket=++revision;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,650*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if(ticket==revision && controlWindowSettled())enterNativeBacking();
    });
}
static void refreshOutputBacking(){
    restoreDesktop();
    scheduleNativeBacking();
}
static void observeNativeBacking(NSNotificationCenter *center){
    if(![NSUserDefaults.standardUserDefaults boolForKey:@"ControlPreferDirectPresent"])return;
    for(NSString *event in @[NSApplicationDidBecomeActiveNotification,NSWindowDidBecomeKeyNotification,
                              NSWindowDidEnterFullScreenNotification,NSWindowDidChangeScreenNotification]){
        [center addObserverForName:event object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            scheduleNativeBacking();
        }];
    }
    for(NSString *event in @[NSApplicationDidResignActiveNotification,NSApplicationWillTerminateNotification,
                              NSWindowWillExitFullScreenNotification,NSWindowWillCloseNotification]){
        [center addObserverForName:event object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            if(![n.object isKindOfClass:NSWindow.class] || n.object==gameWindow())restoreDesktop();
        }];
    }
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){scheduleNativeBacking();}];
    scheduleNativeBacking();
}

void installFullHeight(){
    installFullscreenResize();
    applyPendingOutput();
    dispatch_async(dispatch_get_main_queue(),^{
        NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
        observeNativeBacking(center);
        refreshDisplayCap();
        checkFullscreenDrawable();
        for(NSString *event in @[NSWindowDidChangeScreenNotification, NSWindowDidBecomeMainNotification,
                NSWindowDidChangeBackingPropertiesNotification,NSWindowDidEnterFullScreenNotification,
                NSApplicationDidChangeScreenParametersNotification, NSApplicationDidBecomeActiveNotification]){
            [center addObserverForName:event object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                refreshDisplayCap();
                checkFullscreenDrawable();
            }];
        }
        for(NSString *name in @[NSWindowWillExitFullScreenNotification,NSWindowWillCloseNotification,
                               NSWindowDidResignKeyNotification]){
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n){
                if(n.object==owner)returnGameView();
            }];
        }
        [center addObserverForName:NSApplicationWillResignActiveNotification object:nil queue:nil
            usingBlock:^(NSNotification *n){returnGameView();}];
        [center addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil
            usingBlock:^(NSNotification *n){returnGameView();cachedScreen=nil;}];
        for(NSString *name in @[NSMenuDidBeginTrackingNotification,NSMenuDidEndTrackingNotification]){
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n){
                trackingMenu=[n.name isEqual:NSMenuDidBeginTrackingNotification];if(host)updateFullHeight();
            }];
        }
        NSTimer *timer=[NSTimer timerWithTimeInterval:.12 repeats:YES block:^(NSTimer *t){updateFullHeight();}];
        timer.tolerance=.03;
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    });
}
NSString *panelInfo(){
    static NSSize lastUsable, lastFull; // Accessed on the main queue.
    __block NSSize usable=NSZeroSize,full=NSZeroSize;
    dispatch_sync(dispatch_get_main_queue(),^{
        NSWindow *w=gameWindow();
        if(!w.screen){usable=lastUsable;full=lastFull;return;}
        usable=nativePanel(w.screen,&full);
        if(getenv("CONTROL_HEIGHT_TRACE"))NSLog(@"Full-height menu window=%@ mask=%lu screen=%@ inset=%g usable=%@ physical=%@",w.class,w.styleMask,w.screen.localizedName,w.screen.safeAreaInsets.top,NSStringFromSize(usable),NSStringFromSize(full));
        if(!usesCameraDisplay(w.screen) || !(w.styleMask & NSWindowStyleMaskFullScreen))full=NSZeroSize;
        lastUsable=usable;lastFull=full;
    });
    return [NSString stringWithFormat:@"[%d,%d,%d,%d]",(int)usable.width,(int)usable.height,(int)full.width,(int)full.height];
}
