//
//  AutoSkipToast.m
//  AutoSkipMVP v0.3
//
//  Minimalist, non-blocking top floating capsule toast for L2/L3 interception feedback.
//  Pure Objective-C + ARC, zero third-party dependencies.
//

#import "AutoSkipToast.h"

static NSString *const kAutoSkipToastAccessibilityID = @"com.autoskip.mvp.toast";
static const NSTimeInterval kAutoSkipToastStayDuration = 1.6;
static const NSTimeInterval kAutoSkipToastShowDuration = 0.24;
static const NSTimeInterval kAutoSkipToastHideDuration = 0.26;
static const CGFloat kAutoSkipToastCapsuleHeight = 32.0;

#pragma mark - Pass-Through Overlay Window & Root View Controller

@interface AutoSkipToastWindow : UIWindow
@end

@implementation AutoSkipToastWindow

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point;
    (void)event;
    return NO;
}

- (nullable UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    (void)point;
    (void)event;
    return nil;
}

- (void)makeKeyWindow {
    // Never become key window or steal first responder from the host app.
}

- (void)makeKeyAndVisible {
    self.hidden = NO;
}

@end

@interface AutoSkipToastRootViewController : UIViewController
@end

@implementation AutoSkipToastRootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.view.opaque = NO;
    self.view.userInteractionEnabled = NO;
    self.view.accessibilityIdentifier = kAutoSkipToastAccessibilityID;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

@end

#pragma mark - Toast Controller

@interface AutoSkipToast ()
// All mutable state below is accessed strictly on the main thread.
@property (nonatomic, assign) BOOL toastEnabled;
@property (nonatomic, strong, nullable) AutoSkipToastWindow *toastWindow;
@property (nonatomic, strong, nullable) UIView *capsuleContainer;
@property (nonatomic, strong, nullable) UILabel *messageLabel;
@property (nonatomic, strong, nullable) NSTimer *dismissTimer;
@property (nonatomic, weak, nullable) UIWindowScene *preferredScene;
@property (nonatomic, assign) NSUInteger cycleL2Count;
@property (nonatomic, assign) BOOL cycleL3Skipped;
@property (nonatomic, assign) BOOL pendingDisplay;
@property (nonatomic, assign) BOOL renderCoalesced;
@property (nonatomic, assign) BOOL isShowing;
@property (nonatomic, assign) BOOL isDismissing;
@property (nonatomic, assign) NSUInteger dismissGeneration;
@end

@implementation AutoSkipToast

+ (instancetype)sharedToast {
    static AutoSkipToast *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AutoSkipToast alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _toastEnabled = YES;
    }
    return self;
}

+ (BOOL)isToastWindow:(nullable UIWindow *)window {
    if (window == nil) {
        return NO;
    }
    return [window isKindOfClass:[AutoSkipToastWindow class]];
}

+ (BOOL)isToastView:(nullable UIView *)view {
    if (view == nil) {
        return NO;
    }
    if ([view isKindOfClass:[AutoSkipToastWindow class]]) {
        return YES;
    }
    if (view.window != nil && [self isToastWindow:view.window]) {
        return YES;
    }
    NSString *aid = view.accessibilityIdentifier;
    return (aid != nil && [aid isEqualToString:kAutoSkipToastAccessibilityID]);
}

#pragma mark - Public API (Thread-Safe Entry Points)

- (void)setToastEnabled:(BOOL)enabled {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.toastEnabled = enabled;
        if (!enabled) {
            self.dismissGeneration += 1;
            self.cycleL2Count = 0;
            self.cycleL3Skipped = NO;
            self.pendingDisplay = NO;
            self.renderCoalesced = NO;
            self.preferredScene = nil;
            [self teardownWindowImmediatelyOnMainThread];
        }
    });
}

- (void)recordL2Mute {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.toastEnabled) {
            return;
        }
        // Invalidate any scheduled or in-flight dismissal before updating counters.
        self.dismissGeneration += 1;
        [self invalidateDismissTimerOnMainThread];
        self.cycleL2Count += 1;
        [self scheduleCoalescedRenderOnMainThread];
    });
}

- (void)recordL3SkipInScene:(nullable UIWindowScene *)preferredScene {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.toastEnabled) {
            return;
        }
        self.dismissGeneration += 1;
        [self invalidateDismissTimerOnMainThread];
        self.cycleL3Skipped = YES;
        if (preferredScene != nil) {
            self.preferredScene = preferredScene;
        }
        [self scheduleCoalescedRenderOnMainThread];
    });
}

- (void)presentPendingIfPossibleInScene:(nullable UIWindowScene *)preferredScene {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.toastEnabled) {
            return;
        }
        if (preferredScene != nil) {
            self.preferredScene = preferredScene;
        }
        if (self.pendingDisplay && (self.cycleL2Count > 0 || self.cycleL3Skipped)) {
            [self scheduleCoalescedRenderOnMainThread];
        }
    });
}

- (void)handleSceneDidLeaveForeground:(nullable UIWindowScene *)scene {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (scene != nil && self.toastWindow != nil && self.toastWindow.windowScene != scene) {
            if (self.preferredScene == scene) {
                self.preferredScene = nil;
            }
            return;
        }
        self.dismissGeneration += 1;
        self.cycleL2Count = 0;
        self.cycleL3Skipped = NO;
        self.pendingDisplay = NO;
        self.renderCoalesced = NO;
        self.preferredScene = nil;
        [self teardownWindowImmediatelyOnMainThread];
    });
}

- (void)resetCycleAndDismissImmediately {
    [self handleSceneDidLeaveForeground:nil];
}

#pragma mark - Main-Thread Coalesced Presentation & Aggregation

- (void)scheduleCoalescedRenderOnMainThread {
    if (self.renderCoalesced) {
        return;
    }
    self.renderCoalesced = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.renderCoalesced = NO;
        if (!self.toastEnabled) {
            return;
        }
        [self showOrUpdateOnMainThread];
    });
}

- (nullable UIWindowScene *)resolveTargetWindowSceneOnMainThread {
    UIWindowScene *preferred = self.preferredScene;
    if (preferred != nil && preferred.activationState == UISceneActivationStateForegroundActive) {
        return preferred;
    }

    UIApplication *app = UIApplication.sharedApplication;
    if (app == nil) {
        return nil;
    }

    UIWindowScene *bestActive = nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState != UISceneActivationStateForegroundActive) {
            continue;
        }
        for (UIWindow *win in ws.windows) {
            if (![AutoSkipToast isToastWindow:win] && !win.hidden && win.isKeyWindow) {
                return ws;
            }
        }
        if (bestActive == nil) {
            bestActive = ws;
        }
    }
    return bestActive;
}

- (NSString *)formattedMessageOnMainThread {
    if (self.cycleL2Count > 0 && self.cycleL3Skipped) {
        return [NSString stringWithFormat:@"AutoSkip · 已静音 %lu 次 · 已跳过开屏",
                (unsigned long)self.cycleL2Count];
    }
    if (self.cycleL2Count > 0) {
        return [NSString stringWithFormat:@"AutoSkip · 已静音 %lu 次广告",
                (unsigned long)self.cycleL2Count];
    }
    if (self.cycleL3Skipped) {
        return @"AutoSkip · 已跳过开屏";
    }
    return @"";
}

- (void)showOrUpdateOnMainThread {
    NSString *text = [self formattedMessageOnMainThread];
    if (text.length == 0) {
        return;
    }

    UIWindowScene *scene = [self resolveTargetWindowSceneOnMainThread];
    if (scene == nil) {
        self.pendingDisplay = YES;
        return;
    }
    self.pendingDisplay = NO;
    self.preferredScene = scene;

    BOOL alreadyAttached = (self.toastWindow != nil && self.toastWindow.windowScene == scene);
    BOOL wasActiveOrDismissing = (alreadyAttached && (self.isShowing || self.isDismissing));

    if (!alreadyAttached) {
        [self teardownWindowImmediatelyOnMainThread];
        [self buildToastWindowInSceneOnMainThread:scene];
        wasActiveOrDismissing = NO;
    }

    if (self.toastWindow == nil || self.capsuleContainer == nil || self.messageLabel == nil) {
        return;
    }

    self.messageLabel.text = text;
    self.isDismissing = NO;
    self.isShowing = YES;
    self.toastWindow.hidden = NO;

    if (wasActiveOrDismissing) {
        // Smoothly update in-place or retarget an interrupted dismissal from its current visual state.
        [UIView animateWithDuration:0.16
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{
            self.capsuleContainer.alpha = 1.0;
            self.capsuleContainer.transform = CGAffineTransformIdentity;
            [self.toastWindow layoutIfNeeded];
        } completion:nil];
    } else {
        [self.toastWindow layoutIfNeeded];
        self.capsuleContainer.alpha = 0.0;
        self.capsuleContainer.transform = CGAffineTransformConcat(
            CGAffineTransformMakeScale(0.94, 0.94),
            CGAffineTransformMakeTranslation(0.0, -10.0)
        );
        [UIView animateWithDuration:kAutoSkipToastShowDuration
                              delay:0.0
             usingSpringWithDamping:0.86
              initialSpringVelocity:0.35
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{
            self.capsuleContainer.alpha = 1.0;
            self.capsuleContainer.transform = CGAffineTransformIdentity;
        } completion:nil];
    }

    [self armAutoDismissTimerOnMainThread];
}

- (void)buildToastWindowInSceneOnMainThread:(UIWindowScene *)scene {
    AutoSkipToastWindow *win = [[AutoSkipToastWindow alloc] initWithWindowScene:scene];
    // Sit above normal host/splash windows without obscuring the system status bar or system alerts.
    win.windowLevel = UIWindowLevelStatusBar - 1.0;
    win.backgroundColor = [UIColor clearColor];
    win.opaque = NO;
    win.userInteractionEnabled = NO;
    win.accessibilityIdentifier = kAutoSkipToastAccessibilityID;
    win.accessibilityElementsHidden = YES;

    AutoSkipToastRootViewController *rootVC = [[AutoSkipToastRootViewController alloc] init];
    win.rootViewController = rootVC;

    UIView *capsule = [[UIView alloc] init];
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.userInteractionEnabled = NO;
    capsule.accessibilityIdentifier = kAutoSkipToastAccessibilityID;
    capsule.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.11 alpha:0.86];
    capsule.layer.cornerRadius = kAutoSkipToastCapsuleHeight * 0.5;
    capsule.layer.borderWidth = 0.5;
    capsule.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
    capsule.layer.shadowColor = [UIColor blackColor].CGColor;
    capsule.layer.shadowOpacity = 0.24f;
    capsule.layer.shadowRadius = 10.0;
    capsule.layer.shadowOffset = CGSizeMake(0.0, 4.0);

    UIView *dot = [[UIView alloc] init];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.userInteractionEnabled = NO;
    dot.accessibilityIdentifier = kAutoSkipToastAccessibilityID;
    dot.backgroundColor = [UIColor colorWithRed:0.20 green:0.83 blue:0.60 alpha:1.0];
    dot.layer.cornerRadius = 3.0;

    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.userInteractionEnabled = NO;
    label.accessibilityIdentifier = kAutoSkipToastAccessibilityID;
    label.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    label.textColor = [UIColor colorWithWhite:0.98 alpha:1.0];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.textAlignment = NSTextAlignmentCenter;

    [capsule addSubview:dot];
    [capsule addSubview:label];
    [rootVC.view addSubview:capsule];

    UILayoutGuide *safeGuide = rootVC.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [capsule.topAnchor constraintEqualToAnchor:safeGuide.topAnchor constant:8.0],
        [capsule.centerXAnchor constraintEqualToAnchor:safeGuide.centerXAnchor],
        [capsule.heightAnchor constraintEqualToConstant:kAutoSkipToastCapsuleHeight],
        [capsule.leadingAnchor constraintGreaterThanOrEqualToAnchor:safeGuide.leadingAnchor constant:16.0],
        [capsule.trailingAnchor constraintLessThanOrEqualToAnchor:safeGuide.trailingAnchor constant:-16.0],

        [dot.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor constant:12.0],
        [dot.centerYAnchor constraintEqualToAnchor:capsule.centerYAnchor],
        [dot.widthAnchor constraintEqualToConstant:6.0],
        [dot.heightAnchor constraintEqualToConstant:6.0],

        [label.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:7.0],
        [label.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor constant:-13.0],
        [label.centerYAnchor constraintEqualToAnchor:capsule.centerYAnchor]
    ]];

    self.toastWindow = win;
    self.capsuleContainer = capsule;
    self.messageLabel = label;
}

#pragma mark - Single Resettable Auto-Dismiss Timer & Teardown

- (void)invalidateDismissTimerOnMainThread {
    if (self.dismissTimer != nil) {
        [self.dismissTimer invalidate];
        self.dismissTimer = nil;
    }
}

- (void)armAutoDismissTimerOnMainThread {
    [self invalidateDismissTimerOnMainThread];
    NSUInteger gen = self.dismissGeneration;

    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:kAutoSkipToastStayDuration
                                            repeats:NO
                                              block:^(NSTimer * _Nonnull t) {
        (void)t;
        AutoSkipToast *strongSelf = weakSelf;
        if (strongSelf == nil || gen != strongSelf.dismissGeneration) {
            return;
        }
        strongSelf.dismissTimer = nil;
        [strongSelf dismissAnimatedOnMainThreadWithGeneration:gen];
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    self.dismissTimer = timer;
}

- (void)dismissAnimatedOnMainThreadWithGeneration:(NSUInteger)gen {
    if (self.toastWindow == nil || self.capsuleContainer == nil) {
        self.isShowing = NO;
        self.isDismissing = NO;
        self.cycleL2Count = 0;
        self.cycleL3Skipped = NO;
        return;
    }

    self.isDismissing = YES;
    [UIView animateWithDuration:kAutoSkipToastHideDuration
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                     animations:^{
        self.capsuleContainer.alpha = 0.0;
        self.capsuleContainer.transform = CGAffineTransformMakeTranslation(0.0, -12.0);
    } completion:^(BOOL finished) {
        (void)finished;
        if (gen != self.dismissGeneration) {
            return;
        }
        self.cycleL2Count = 0;
        self.cycleL3Skipped = NO;
        self.preferredScene = nil;
        [self teardownWindowImmediatelyOnMainThread];
    }];
}

- (void)teardownWindowImmediatelyOnMainThread {
    [self invalidateDismissTimerOnMainThread];
    self.isShowing = NO;
    self.isDismissing = NO;
    if (self.toastWindow != nil) {
        self.toastWindow.hidden = YES;
        self.toastWindow.rootViewController = nil;
        self.toastWindow.windowScene = nil;
        self.toastWindow = nil;
    }
    self.capsuleContainer = nil;
    self.messageLabel = nil;
}

@end
