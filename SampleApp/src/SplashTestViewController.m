#import "SplashTestViewController.h"
#import <objc/runtime.h>

@interface SplashTestViewController ()
@property (nonatomic, strong) UIView *homeContainerView;
@property (nonatomic, strong) UILabel *statusBadgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *retriggerButton;

@property (nonatomic, strong) UIView *splashOverlayView;
@property (nonatomic, strong) UIButton *skipButton;
@property (nonatomic, strong) NSTimer *countdownTimer;
@property (nonatomic, assign) NSInteger remainingSeconds;
@property (nonatomic, assign) NSTimeInterval splashStartUptime;
@end

@implementation SplashTestViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    [self buildHomeView];
    [self buildSplashOverlay];
    [self startMockSplashAd];
}

- (void)dealloc {
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
}

- (void)buildHomeView {
    self.homeContainerView = [[UIView alloc] init];
    self.homeContainerView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.homeContainerView];

    [NSLayoutConstraint activateConstraints:@[
        [self.homeContainerView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.homeContainerView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [self.homeContainerView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.homeContainerView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = @"AutoSkip 样例测试主页";
    titleLabel.font = [UIFont boldSystemFontOfSize:24.0];
    titleLabel.textAlignment = NSTextAlignmentCenter;

    self.statusBadgeLabel = [[UILabel alloc] init];
    self.statusBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusBadgeLabel.text = @"测试通过";
    self.statusBadgeLabel.font = [UIFont boldSystemFontOfSize:20.0];
    self.statusBadgeLabel.textColor = [UIColor systemGreenColor];
    self.statusBadgeLabel.textAlignment = NSTextAlignmentCenter;

    self.detailLabel = [[UILabel alloc] init];
    self.detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.detailLabel.numberOfLines = 0;
    self.detailLabel.textAlignment = NSTextAlignmentCenter;
    self.detailLabel.font = [UIFont systemFontOfSize:15.0];
    self.detailLabel.textColor = [UIColor secondaryLabelColor];
    self.detailLabel.text = @"当前尚未进入开屏验证";

    self.retriggerButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.retriggerButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.retriggerButton setTitle:@"重新触发开屏" forState:UIControlStateNormal];
    self.retriggerButton.titleLabel.font = [UIFont boldSystemFontOfSize:16.0];
    self.retriggerButton.backgroundColor = [UIColor systemBlueColor];
    [self.retriggerButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.retriggerButton.layer.cornerRadius = 12.0;
    [self.retriggerButton addTarget:self
                             action:@selector(onRetriggerTapped:)
                   forControlEvents:UIControlEventTouchUpInside];

    [self.homeContainerView addSubview:titleLabel];
    [self.homeContainerView addSubview:self.statusBadgeLabel];
    [self.homeContainerView addSubview:self.detailLabel];
    [self.homeContainerView addSubview:self.retriggerButton];

    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.centerXAnchor constraintEqualToAnchor:self.homeContainerView.centerXAnchor],
        [titleLabel.centerYAnchor constraintEqualToAnchor:self.homeContainerView.centerYAnchor constant:-72.0],
        [titleLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.homeContainerView.leadingAnchor constant:24.0],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.homeContainerView.trailingAnchor constant:-24.0],

        [self.statusBadgeLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:16.0],
        [self.statusBadgeLabel.centerXAnchor constraintEqualToAnchor:self.homeContainerView.centerXAnchor],

        [self.detailLabel.topAnchor constraintEqualToAnchor:self.statusBadgeLabel.bottomAnchor constant:12.0],
        [self.detailLabel.leadingAnchor constraintEqualToAnchor:self.homeContainerView.leadingAnchor constant:28.0],
        [self.detailLabel.trailingAnchor constraintEqualToAnchor:self.homeContainerView.trailingAnchor constant:-28.0],

        [self.retriggerButton.bottomAnchor constraintEqualToAnchor:self.homeContainerView.bottomAnchor constant:-32.0],
        [self.retriggerButton.centerXAnchor constraintEqualToAnchor:self.homeContainerView.centerXAnchor],
        [self.retriggerButton.widthAnchor constraintEqualToConstant:220.0],
        [self.retriggerButton.heightAnchor constraintEqualToConstant:48.0]
    ]];
}

- (void)buildSplashOverlay {
    self.splashOverlayView = [[UIView alloc] init];
    self.splashOverlayView.translatesAutoresizingMaskIntoConstraints = NO;
    self.splashOverlayView.backgroundColor = [UIColor colorWithRed:0.08 green:0.11 blue:0.18 alpha:1.0];
    [self.view addSubview:self.splashOverlayView];

    [NSLayoutConstraint activateConstraints:@[
        [self.splashOverlayView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.splashOverlayView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.splashOverlayView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.splashOverlayView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];

    UILabel *adTagLabel = [[UILabel alloc] init];
    adTagLabel.translatesAutoresizingMaskIntoConstraints = NO;
    adTagLabel.text = @"模拟开屏广告 · 5 秒测试页";
    adTagLabel.font = [UIFont boldSystemFontOfSize:22.0];
    adTagLabel.textColor = [UIColor whiteColor];
    adTagLabel.textAlignment = NSTextAlignmentCenter;

    UILabel *adSubLabel = [[UILabel alloc] init];
    adSubLabel.translatesAutoresizingMaskIntoConstraints = NO;
    adSubLabel.numberOfLines = 0;
    adSubLabel.text = @"若已正确在 LiveContainer 中注入 AutoSkipMVP.dylib，\n右上角「跳过 5」按钮将在冷启动瞬间被自动点击。";
    adSubLabel.font = [UIFont systemFontOfSize:14.0];
    adSubLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    adSubLabel.textAlignment = NSTextAlignmentCenter;

    // Standard UIButton matching AutoSkipEngine L3 rules (<= 180x80 pt, TouchUpInside, "跳过 5")
    self.skipButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.skipButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.skipButton.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    self.skipButton.layer.cornerRadius = 16.0;
    self.skipButton.layer.borderWidth = 1.0;
    self.skipButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
    [self.skipButton setTitle:@"跳过 5" forState:UIControlStateNormal];
    [self.skipButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.skipButton.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    [self.skipButton addTarget:self
                        action:@selector(onSkipButtonTapped:)
              forControlEvents:UIControlEventTouchUpInside];

    UIButton *bottomRetriggerBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    bottomRetriggerBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [bottomRetriggerBtn setTitle:@"重新触发开屏" forState:UIControlStateNormal];
    bottomRetriggerBtn.titleLabel.font = [UIFont systemFontOfSize:14.0];
    [bottomRetriggerBtn setTitleColor:[UIColor colorWithWhite:0.85 alpha:1.0] forState:UIControlStateNormal];
    [bottomRetriggerBtn addTarget:self
                           action:@selector(onRetriggerTapped:)
                 forControlEvents:UIControlEventTouchUpInside];

    [self.splashOverlayView addSubview:adTagLabel];
    [self.splashOverlayView addSubview:adSubLabel];
    [self.splashOverlayView addSubview:self.skipButton];
    [self.splashOverlayView addSubview:bottomRetriggerBtn];

    [NSLayoutConstraint activateConstraints:@[
        [self.skipButton.topAnchor constraintEqualToAnchor:self.splashOverlayView.safeAreaLayoutGuide.topAnchor constant:16.0],
        [self.skipButton.trailingAnchor constraintEqualToAnchor:self.splashOverlayView.safeAreaLayoutGuide.trailingAnchor constant:-16.0],
        [self.skipButton.widthAnchor constraintEqualToConstant:92.0],
        [self.skipButton.heightAnchor constraintEqualToConstant:34.0],

        [adTagLabel.centerXAnchor constraintEqualToAnchor:self.splashOverlayView.centerXAnchor],
        [adTagLabel.centerYAnchor constraintEqualToAnchor:self.splashOverlayView.centerYAnchor constant:-20.0],

        [adSubLabel.topAnchor constraintEqualToAnchor:adTagLabel.bottomAnchor constant:14.0],
        [adSubLabel.leadingAnchor constraintEqualToAnchor:self.splashOverlayView.leadingAnchor constant:28.0],
        [adSubLabel.trailingAnchor constraintEqualToAnchor:self.splashOverlayView.trailingAnchor constant:-28.0],

        [bottomRetriggerBtn.bottomAnchor constraintEqualToAnchor:self.splashOverlayView.safeAreaLayoutGuide.bottomAnchor constant:-24.0],
        [bottomRetriggerBtn.centerXAnchor constraintEqualToAnchor:self.splashOverlayView.centerXAnchor]
    ]];
}

- (void)startMockSplashAd {
    [self.countdownTimer invalidate];
    self.remainingSeconds = 5;
    self.splashStartUptime = NSProcessInfo.processInfo.systemUptime;
    [self.skipButton setTitle:@"跳过 5" forState:UIControlStateNormal];
    self.splashOverlayView.hidden = NO;
    self.splashOverlayView.alpha = 1.0;

    __weak typeof(self) weakSelf = self;
    self.countdownTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                          repeats:YES
                                                            block:^(NSTimer * _Nonnull timer) {
        SplashTestViewController *strongSelf = weakSelf;
        if (strongSelf == nil) {
            [timer invalidate];
            return;
        }
        strongSelf.remainingSeconds -= 1;
        if (strongSelf.remainingSeconds <= 0) {
            [strongSelf finishSplashWithReason:@"5 秒模拟倒计时自然结束"];
        } else {
            NSString *title = [NSString stringWithFormat:@"跳过 %ld", (long)strongSelf.remainingSeconds];
            [strongSelf.skipButton setTitle:title forState:UIControlStateNormal];
        }
    }];
}

- (void)onSkipButtonTapped:(id)sender {
    (void)sender;
    NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - self.splashStartUptime;
    NSString *reason = [NSString stringWithFormat:@"已触发「跳过」按钮（耗时 %.2f 秒）", elapsed];
    [self finishSplashWithReason:reason];
}

- (void)onRetriggerTapped:(id)sender {
    (void)sender;
    [self startMockSplashAd];
}

- (void)finishSplashWithReason:(NSString *)reason {
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    self.splashOverlayView.hidden = YES;

    BOOL dylibLoaded = (objc_lookUpClass("AutoSkipEngine") != Nil);
    NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - self.splashStartUptime;
    NSString *injectionState = dylibLoaded
        ? @"已检测到 AutoSkipMVP.dylib 在进程内加载"
        : @"未检测到 AutoSkipMVP.dylib（当前为未注入状态）";

    if (dylibLoaded && elapsed < 2.5) {
        self.statusBadgeLabel.text = @"✅ 测试通过（AutoSkipMVP 自动跳过生效）";
        self.statusBadgeLabel.textColor = [UIColor systemGreenColor];
    } else if (dylibLoaded) {
        self.statusBadgeLabel.text = @"⚠️ 已加载 dylib，但未在冷启动窗口自动跳过";
        self.statusBadgeLabel.textColor = [UIColor systemOrangeColor];
    } else {
        self.statusBadgeLabel.text = @"ℹ️ 未注入状态下已进入测试主页";
        self.statusBadgeLabel.textColor = [UIColor systemBlueColor];
    }
    self.detailLabel.text = [NSString stringWithFormat:
        @"注入状态：%@\n触发结果：%@\n\n提示：若在 LiveContainer 已开启 Tweak Folder 后冷启动仍显示未注入，请确认放入的是 arm64 版 AutoSkipMVP.dylib；若已加载却未自动跳过，请检查 Documents/AutoSkip/rules.json 是否禁用了本 App。",
        injectionState, reason];
}

@end
