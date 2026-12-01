#import <AppKit/AppKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <IOKit/graphics/IOGraphicsTypes.h>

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
void updateDisplayCap(NSString *,int);
static void refreshDisplayCap(){
    NSScreen *screen=gameWindow().screen;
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
    if(pixels.width==0){
        CGDisplayModeRef current=CGDisplayCopyDisplayMode(display);
        if(!current)return NSZeroSize;
        pixels=NSMakeSize(CGDisplayModeGetPixelWidth(current),CGDisplayModeGetPixelHeight(current));
        CGDisplayModeRelease(current);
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
    if(pending)[NSUserDefaults.standardUserDefaults setObject:pending forKey:pendingKey];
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
void installFullHeight(){
    applyPendingOutput();
    dispatch_async(dispatch_get_main_queue(),^{
        NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
        refreshDisplayCap();
        for(NSString *event in @[NSWindowDidChangeScreenNotification, NSWindowDidBecomeMainNotification,
                NSApplicationDidChangeScreenParametersNotification, NSApplicationDidBecomeActiveNotification]){
            [center addObserverForName:event object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                refreshDisplayCap();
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
        if(usable.width>0 && usable.height>0){lastUsable=usable;lastFull=full;}
    });
    return [NSString stringWithFormat:@"[%d,%d,%d,%d]",(int)usable.width,(int)usable.height,(int)full.width,(int)full.height];
}
