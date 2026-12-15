// mousehelper.m — runs INSIDE Roblox.
// Reads the USB mouse (GCMouse for movement, UIKit buttonMask for buttons —
// the path we confirmed on iOS 27), shows a virtual cursor, and synthesizes
// touch taps at the cursor so Roblox (which only understands touch) gets them.
// EXPERIMENTAL: touch injection is iOS-version dependent and untested on-device.
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>

static UIWindow *gOverlay;
static UIView  *gRoot;
static UILabel *gCursor;
static UILabel *gHud;
static UIPointerInteraction *gPI;
static CGPoint gPos;
static BOOL gHide = YES;
static BOOL gLeft, gRight, gLheld, gRheld;
static int gClicksL, gClicksR;
static double gLastL, gLastR;
static GCMouse *gMouse;
static NSMutableArray *gPresses;
static double gSens = 1.0;

// ---- best-effort touch injection (private UITouch/UIEvent fields) ----
static void MH_tapAt(CGPoint p, BOOL right) {
    @try {
        UIApplication *app = UIApplication.sharedApplication;
        UIWindow *kw = app.keyWindow;
        if (!kw) return;
        NSInteger fingers = right ? 2 : 1;
        NSMutableSet *set = [NSMutableSet set];
        for (NSInteger i = 0; i < fingers; i++) {
            UITouch *t = [[UITouch alloc] init];
            [t setValue:kw forKey:@"_window"];
            CGPoint o = CGPointMake(p.x + (CGFloat)i, p.y);
            [t setValue:[NSValue valueWithCGPoint:o] forKey:@"_location"];
            [t setValue:[NSValue valueWithCGPoint:o] forKey:@"_previousLocation"];
            [t setValue:@(UITouchPhaseBegan) forKey:@"_phase"];
            [t setValue:@(UITouchTypeDirect) forKey:@"_type"];
            [t setValue:@(1) forKey:@"_tapCount"];
            [set addObject:t];
        }
        UIEvent *e = [[UIEvent alloc] init];
        [e setValue:set forKey:@"_allTouches"];
        [app sendEvent:e];
        for (UITouch *t in set) [t setValue:@(UITouchPhaseEnded) forKey:@"_phase"];
        [e setValue:set forKey:@"_allTouches"];
        [app sendEvent:e];
    } @catch (NSException *ex) { /* iOS version mismatch — ignore */ }
}

// ---- deduplicated button path (no double-click) ----
static void MH_press(int side, BOOL down) {
    double now = CACurrentMediaTime();
    if (down) {
        double *last = side ? &gLastR : &gLastL;
        if (now - *last < 0.06) return;
        *last = now;
        if (side) { gClicksR++; gRheld = YES; MH_tapAt(gPos, YES); }
        else      { gClicksL++; gLheld = YES; MH_tapAt(gPos, NO); }
    } else {
        if (side) gRheld = NO; else gLheld = NO;
    }
}

@interface MHView : UIView <UIPointerInteractionDelegate>
@end
@implementation MHView
- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)i
                     regionForRequest:(UIPointerRegionRequest *)r
                     defaultRegion:(UIPointerRegion *)d {
    return [UIPointerRegion regionWithRect:self.bounds identifier:@"mh"];
}
- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)i
                     styleForRegion:(UIPointerRegion *)r {
    if (gHide) return [UIPointerStyle hiddenPointerStyle];
    return nil;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        if (t.type != UITouchTypeIndirectPointer) continue;
        gPos = [t locationInView:self];
        BOOL a = (event.buttonMask & UIEventButtonMaskPrimary) != 0;
        BOOL b = (event.buttonMask & UIEventButtonMaskSecondary) != 0;
        if (a) MH_press(0, YES);
        if (b) MH_press(1, YES);
    }
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches)
        if (t.type == UITouchTypeIndirectPointer) gPos = [t locationInView:self];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        if (t.type != UITouchTypeIndirectPointer) continue;
        BOOL a = (event.buttonMask & UIEventButtonMaskPrimary) != 0;
        BOOL b = (event.buttonMask & UIEventButtonMaskSecondary) != 0;
        if (a) MH_press(0, NO);
        if (b) MH_press(1, NO);
    }
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchesEnded:touches withEvent:event];
}
@end

@interface MH : NSObject
@end
@implementation MH
+ (instancetype)shared { static MH *s; static dispatch_once_t t; dispatch_once(&t,^{s=[MH new];}); return s; }
- (void)build {
    UIWindowScene *sc = UIApplication.sharedApplication.windows.firstObject.windowScene;
    if (!sc) return;
    gOverlay = [[UIWindow alloc] initWithWindowScene:sc];
    gOverlay.windowLevel = UIWindowLevelStatusBar + 200;
    gOverlay.backgroundColor = UIColor.clearColor;
    gOverlay.frame = UIScreen.mainScreen.bounds;
    gRoot = [[MHView alloc] initWithFrame:gOverlay.bounds];
    gRoot.backgroundColor = UIColor.clearColor;
    gRoot.multipleTouchEnabled = YES;
    gRoot.userInteractionEnabled = YES;
    gOverlay.rootViewController = [UIViewController new];
    [gOverlay.rootViewController.view addSubview:gRoot];
    gOverlay.hidden = NO;

    gCursor = [[UILabel alloc] initWithFrame:CGRectMake(0,0,40,40)];
    gCursor.text = @"↖"; gCursor.textAlignment = NSTextAlignmentCenter;
    gCursor.font = [UIFont boldSystemFontOfSize:36];
    gCursor.textColor = UIColor.systemMintColor; gCursor.userInteractionEnabled = NO;
    [gRoot addSubview:gCursor];

    gHud = [[UILabel alloc] initWithFrame:CGRectMake(12, 40, 320, 120)];
    gHud.numberOfLines = 0; gHud.textColor = UIColor.whiteColor;
    gHud.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
    gHud.userInteractionEnabled = NO; gHud.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    [gRoot addSubview:gHud];

    gPI = [[UIPointerInteraction alloc] initWithDelegate:(id)gRoot];
    [gRoot addInteraction:gPI];

    gPos = CGPointMake(gOverlay.bounds.size.width/2, gOverlay.bounds.size.height/2);
    [NSTimer scheduledTimerWithTimeInterval:0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self watch];
}
- (void)watch {
    GCMouse *m = GCMouse.mice.firstObject;
    if (m != gMouse) {
        gMouse = m;
        if (m) {
            m.handlerQueue = dispatch_get_main_queue();
            m.mouseInput.mouseMovedHandler = ^(GCMouseInput *s, float dx, float dy) {
                gPos.x += dx * gSens; gPos.y -= dy * gSens;
                CGFloat W = gOverlay.bounds.size.width, H = gOverlay.bounds.size.height;
                gPos.x = MAX(8, MIN(W-8, gPos.x)); gPos.y = MAX(8, MIN(H-8, gPos.y));
            };
            m.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d){ MH_press(0,d); };
            m.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL d){ MH_press(1,d); };
        }
    }
}
- (void)tick:(NSTimer *)t {
    [self watch];
    gCursor.center = gPos;
    if (gRheld) gCursor.textColor = UIColor.systemOrangeColor;
    else if (gLheld) gCursor.textColor = UIColor.systemPinkColor;
    else gCursor.textColor = UIColor.systemMintColor;
    gHud.text = [NSString stringWithFormat:@"ROBLOX MOUSE\nL:%d R:%d\nHold L:%@ R:%@\nGCMouse:%@",
                 gClicksL, gClicksR, gLheld?@"Y":@"N", gRheld?@"Y":@"N",
                 gMouse.mouseInput?@"ON":@"OFF"];
    // Keep overlay on top if Roblox covers it.
    gOverlay.windowLevel = UIWindowLevelStatusBar + 200;
}
@end

__attribute__((constructor)) static void MH_init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[MH shared] build];
    });
}
