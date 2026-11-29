#import <AppKit/AppKit.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <atomic>
#include <mutex>

void watchSceneInputs(id<MTLDevice>);
void installPresentationLayer();
void installFullHeight();
void startMenuBridge();
void installControlRate();
void reflectFrame(id<MTLCommandBuffer>);
void watchGeometryPasses(id<MTLDevice>);
void trialInterpolation(id<MTLFXTemporalScaler>,id<MTLCommandBuffer>);

bool encodeDenoising(id<MTLFXTemporalScaler>, id<MTLCommandBuffer>);
bool reconstructionEnabled();
void setReconstruction(bool);
bool frameGenerationEnabled();
void configureGeneration(bool);
@interface ControlGraphicsSettings : NSObject
-(void)toggleGeneration:(NSMenuItem*)item;
@end
@implementation ControlGraphicsSettings
-(void)toggleReconstruction:(NSMenuItem*)item{
    bool on=!reconstructionEnabled();
    setReconstruction(on);
    item.state=on?NSControlStateValueOn:NSControlStateValueOff;
}
-(void)toggleGeneration:(NSMenuItem*)item{
    bool on=!frameGenerationEnabled();
    configureGeneration(on);
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"ControlMetalFXFrameGeneration"];
    item.state=on?NSControlStateValueOn:NSControlStateValueOff;
}
@end
static void installSettings(){
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMenu *bar=NSApp.mainMenu;
        if(!bar || [bar itemWithTitle:@"MetalFX"])return;
        static ControlGraphicsSettings *settings=[ControlGraphicsSettings new];
        NSMenuItem *root=[bar addItemWithTitle:@"MetalFX" action:nil keyEquivalent:@""];
        root.submenu=[[NSMenu alloc] initWithTitle:@"MetalFX"];
        NSMenuItem *fg=[root.submenu addItemWithTitle:@"Frame Generation" action:@selector(toggleGeneration:) keyEquivalent:@""];
        NSMenuItem *rr=[root.submenu addItemWithTitle:@"Ray Reconstruction — MetalFX Denoising" action:@selector(toggleReconstruction:) keyEquivalent:@""];
        rr.target=settings;
        rr.state=reconstructionEnabled()?NSControlStateValueOn:NSControlStateValueOff;
        fg.target=settings;fg.enabled=[MTLFXFrameInterpolatorDescriptor supportsDevice:MTLCreateSystemDefaultDevice()];
        fg.state=frameGenerationEnabled()?NSControlStateValueOn:NSControlStateValueOff;
    });
}

// The retail Steam application explicitly permits environment-loaded libraries.
// Limit observation to this game and to the scaler it creates on the render GPU.
static void announce(NSString *message) {
    NSLog(@"[ControlMetalFX] %@",message);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *w=NSApp.keyWindow ?: NSApp.mainWindow;
        NSView *v=w.contentView;
        if (!v) return;
        NSTextField *label=[NSTextField labelWithString:message];
        label.font=[NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        label.drawsBackground=YES;label.backgroundColor=[NSColor colorWithWhite:.07 alpha:.92];
        label.textColor=NSColor.whiteColor;label.bezeled=NO;
        [label sizeToFit];
        NSRect r=label.frame;
        r.origin=NSMakePoint(18,v.isFlipped?18:NSHeight(v.bounds)-NSHeight(r)-18);
        label.frame=r;
        [v addSubview:label positioned:NSWindowAbove relativeTo:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC),dispatch_get_main_queue(),^{[label removeFromSuperview];});
    });
}

static void watchScaler(id<MTLFXTemporalScaler> scaler,id<MTLDevice> device) {
    if(!scaler)return;
    Class cls=object_getClass(scaler);
    static char installed;
    static std::mutex guard;
    std::lock_guard<std::mutex> hold(guard);
    if(objc_getAssociatedObject(cls,&installed))return;
    SEL selector=@selector(encodeToCommandBuffer:);
    Method m=class_getInstanceMethod(cls,selector);
    if(!m)return;
    IMP original=method_getImplementation(m);
    IMP replacement=imp_implementationWithBlock(^(id self,id<MTLCommandBuffer> buffer){
        reflectFrame(buffer);
        bool rr=encodeDenoising(self,buffer);
        if(!rr)((void(*)(id,SEL,id))original)(self,selector,buffer);
        trialInterpolation(self,buffer);
        static std::atomic<bool> pending{false};
        if(pending.exchange(true))return;
        NSString *path=rr?@"MetalFX Denoised":@"MetalFX Temporal";
        if(!rr){
            // Display the name observed on this scaler. Backend names are informational.
            NSString *name=NSStringFromClass(object_getClass(self));
            NSString *prefix=@"_MFXTemporalScalingEffect";
            if([name hasPrefix:prefix] && name.length>prefix.length)
                path=[path stringByAppendingFormat:@" (%@)",[name substringFromIndex:prefix.length]];
        }
        NSString *mode=[NSString stringWithFormat:@"%@  ·  %@",path,buffer.device.name];
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> done){
            if(done.status==MTLCommandBufferStatusCompleted){announce(mode);installSettings();}
            else pending.store(false);
        }];
    });
    if(!class_addMethod(cls,selector,replacement,method_getTypeEncoding(m)))method_setImplementation(m,replacement);
    objc_setAssociatedObject(cls,&installed,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSLog(@"[ControlMetalFX] device=%@ scaler=%s input=%lux%lu output=%lux%lu interpolation=%d denoised=%d",device.name,class_getName(cls),(unsigned long)scaler.inputWidth,(unsigned long)scaler.inputHeight,(unsigned long)scaler.outputWidth,(unsigned long)scaler.outputHeight,[MTLFXFrameInterpolatorDescriptor supportsDevice:device],[MTLFXTemporalDenoisedScalerDescriptor supportsDevice:device]);
}

__attribute__((constructor)) static void install() {
    @autoreleasepool {
        NSString *identifier=NSBundle.mainBundle.bundleIdentifier;
        if(![identifier isEqualToString:@"com.remedygames.control-ue-steam"] &&
           ![identifier isEqualToString:@"com.remedygames.control-ue"])return;
#ifdef CONTROL_STORE_BUILD
        extern void installStoreResources();
        installStoreResources();
        extern void installStoreLoans();
        installStoreLoans();
#endif
        installControlRate();
        installPresentationLayer();
        installFullHeight();
        startMenuBridge();
        watchSceneInputs(MTLCreateSystemDefaultDevice());
        watchGeometryPasses(MTLCreateSystemDefaultDevice());
        Class cls=[MTLFXTemporalScalerDescriptor class];
        SEL selector=@selector(newTemporalScalerWithDevice:);
        Method m=class_getInstanceMethod(cls,selector);
        if(!m)return;
        // Preserve the create-family +1 ownership contract across this bridge.
        typedef id (*Factory)(id,SEL,id) __attribute__((ns_returns_retained));
        Factory original=(Factory)method_getImplementation(m);
        id (^factory)(id,id) __attribute__((ns_returns_retained)) = ^id __attribute__((ns_returns_retained))(id desc,id device){
            id scaler=original(desc,selector,device);
            watchScaler(scaler,device);
            return scaler;
        };
        method_setImplementation(m,imp_implementationWithBlock(factory));
        NSLog(@"[ControlMetalFX] native Control adapter loaded");
    }
}
