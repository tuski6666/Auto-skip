#import "SplashTestViewController.h"
#import <objc/runtime.h>

typedef NS_ENUM(NSInteger, SplashRunKind) {
    SplashRunKindColdStart = 0,
    SplashRunKindManualPreview = 1,
};

typedef NS_ENUM(NSInteger, SplashFinishReason) {
    SplashFinishReasonAutoSkip = 0,
    SplashFinishReasonUserTap = 1,
    SplashFinishReasonTimeout = 2,
};

@interface SplashTestViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *homeStackView;

@property (nonatomic, strong) UIView *coldStartCardView;
@property (nonatomic, strong) UILabel *statusBadgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;

@property (nonatomic, strong) UIView *previewCardView;
@property (nonatomic, strong) UILabel *previewStatusLabel;

@property (nonatomic, strong) UIButton *previewButton;
@property (nonatomic, strong) UILabel *previewHintLabel;

@property (nonatomic, strong) UIView *splashOverlayView;
@property (nonatomic, strong) UILabel *adSubLabel;
@property (nonatomic, strong) UILabel *splashModeHintLabel;
@property (nonatomic, strong) UIButton *skipButton;
@property (nonatomic, strong) NSTimer *countdownTimer;
@property (nonatomic, assign) NSInteger lastDisplayedSeconds;
@property (nonatomic, assign) NSTimeInterval splashStartUptime;
@property (nonatomic, assign) SplashRunKind currentRunKind;
@property (nonatomic, assign) BOOL coldStartLocked;
@property (nonatomic, assign) BOOL splashFinished;
@property (nonatomic, assign) NSUInteger splashGeneration;
@end

static const NSTimeInterval kMockSplashDurationSeconds = 5.0;

@implementation SplashTestViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    [self buildHomeView];
    [self buildSplashOverlay];
    [self startMockSplashAdWithKind:SplashRunKindColdStart];
}

- (void)dealloc {
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
}

- (void)buildHomeView {
    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.homeStackView = [[UIStackView alloc] init];
    self.homeStackView.translatesAutoresizingMaskIntoConstraints = NO;
    self.homeStackView.axis = UILayoutConstraintAxisVertical;
    self.homeStackView.alignment = UIStackViewAlignmentFill;
    self.homeStackView.distribution = UIStackViewDistributionFill;
    self.homeStackView.spacing = 16.0;
    [self.scrollView addSubview:self.homeStackView];

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],

        [self.homeStackView.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:24.0],
        [self.homeStackView.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-24.0],
        [self.homeStackView.leadingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.leadingAnchor constant:20.0],
        [self.homeStackView.trailingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.trailingAnchor constant:-20.0],
        [self.homeStackView.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor constant:-40.0]
    ]];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.numberOfLines = 0;
    titleLabel.text = @"AutoSkip 样例测试主页";
    titleLabel.font = [UIFont boldSystemFontOfSize:24.0];
    titleLabel.textAlignment = NSTextAlignmentCenter;

    // Top fixed card: Cold-start verification status (permanently locked after first run)
    self.coldStartCardView = [[UIView alloc] init];
    self.coldStartCardView.translatesAutoresizingMaskIntoConstraints = NO;
    self.coldStartCardView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.coldStartCardView.layer.cornerRadius = 14.0;

    UILabel *coldStartHeaderLabel = [[UILabel alloc] init];
    coldStartHeaderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    coldStartHeaderLabel.text = @"冷启动验收状态（首次启动锁定）";
    coldStartHeaderLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    coldStartHeaderLabel.textColor = [UIColor secondaryLabelColor];
    coldStartHeaderLabel.textAlignment = NSTextAlignmentCenter;

    self.statusBadgeLabel = [[UILabel alloc] init];
    self.statusBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusBadgeLabel.numberOfLines = 0;
    self.statusBadgeLabel.text = @"正在等待冷启动开屏验收…";
    self.statusBadgeLabel.font = [UIFont boldSystemFontOfSize:18.0];
    self.statusBadgeLabel.textColor = [UIColor labelColor];
    self.statusBadgeLabel.textAlignment = NSTextAlignmentCenter;

    self.detailLabel = [[UILabel alloc] init];
    self.detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.detailLabel.numberOfLines = 0;
    self.detailLabel.textAlignment = NSTextAlignmentLeft;
    self.detailLabel.font = [UIFont systemFontOfSize:14.0];
    self.detailLabel.textColor = [UIColor secondaryLabelColor];
    self.detailLabel.text = @"当前尚未完成冷启动开屏验证。";

    [self.coldStartCardView addSubview:coldStartHeaderLabel];
    [self.coldStartCardView addSubview:self.statusBadgeLabel];
    [self.coldStartCardView addSubview:self.detailLabel];

    [NSLayoutConstraint activateConstraints:@[
        [coldStartHeaderLabel.topAnchor constraintEqualToAnchor:self.coldStartCardView.topAnchor constant:14.0],
        [coldStartHeaderLabel.leadingAnchor constraintEqualToAnchor:self.coldStartCardView.leadingAnchor constant:16.0],
        [coldStartHeaderLabel.trailingAnchor constraintEqualToAnchor:self.coldStartCardView.trailingAnchor constant:-16.0],

        [self.statusBadgeLabel.topAnchor constraintEqualToAnchor:coldStartHeaderLabel.bottomAnchor constant:10.0],
        [self.statusBadgeLabel.leadingAnchor constraintEqualToAnchor:self.coldStartCardView.leadingAnchor constant:16.0],
        [self.statusBadgeLabel.trailingAnchor constraintEqualToAnchor:self.coldStartCardView.trailingAnchor constant:-16.0],

        [self.detailLabel.topAnchor constraintEqualToAnchor:self.statusBadgeLabel.bottomAnchor constant:12.0],
        [self.detailLabel.leadingAnchor constraintEqualToAnchor:self.coldStartCardView.leadingAnchor constant:16.0],
        [self.detailLabel.trailingAnchor constraintEqualToAnchor:self.coldStartCardView.trailingAnchor constant:-16.0],
        [self.detailLabel.bottomAnchor constraintEqualToAnchor:self.coldStartCardView.bottomAnchor constant:-16.0]
    ]];

    // Independent status row: Most recent manual comparison preview (shown only after preview)
    self.previewCardView = [[UIView alloc] init];
    self.previewCardView.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewCardView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.previewCardView.layer.cornerRadius = 12.0;
    self.previewCardView.hidden = YES;

    self.previewStatusLabel = [[UILabel alloc] init];
    self.previewStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewStatusLabel.numberOfLines = 0;
    self.previewStatusLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    self.previewStatusLabel.textColor = [UIColor labelColor];
    self.previewStatusLabel.textAlignment = NSTextAlignmentCenter;

    [self.previewCardView addSubview:self.previewStatusLabel];

    NSLayoutConstraint *previewBottomConstraint = [self.previewStatusLabel.bottomAnchor constraintEqualToAnchor:self.previewCardView.bottomAnchor constant:-12.0];
    previewBottomConstraint.priority = UILayoutPriorityRequired - 1;

    [NSLayoutConstraint activateConstraints:@[
        [self.previewStatusLabel.topAnchor constraintEqualToAnchor:self.previewCardView.topAnchor constant:12.0],
        [self.previewStatusLabel.leadingAnchor constraintEqualToAnchor:self.previewCardView.leadingAnchor constant:14.0],
        [self.previewStatusLabel.trailingAnchor constraintEqualToAnchor:self.previewCardView.trailingAnchor constant:-14.0],
        previewBottomConstraint
    ]];

    self.previewButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.previewButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.previewButton setTitle:@"预览原版 5 秒开屏（对照效果）" forState:UIControlStateNormal];
    self.previewButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    self.previewButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.previewButton.titleLabel.minimumScaleFactor = 0.85;
    self.previewButton.backgroundColor = [UIColor systemBlueColor];
    [self.previewButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.previewButton.layer.cornerRadius = 12.0;
    [self.previewButton addTarget:self
                           action:@selector(onPreviewTapped:)
                 forControlEvents:UIControlEventTouchUpInside];

    [self.previewButton.heightAnchor constraintEqualToConstant:48.0].active = YES;

    self.previewHintLabel = [[UILabel alloc] init];
    self.previewHintLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.previewHintLabel.numberOfLines = 0;
    self.previewHintLabel.textAlignment = NSTextAlignmentCenter;
    self.previewHintLabel.font = [UIFont systemFontOfSize:12.5];
    self.previewHintLabel.textColor = [UIColor secondaryLabelColor];
    self.previewHintLabel.text = @"提示：AutoSkip 仅在冷启动或从后台切回前台时自动跳过，手动预览不会触发拦截；如需再次复测自动跳过，请杀进程重开或退回桌面再切回。";

    [self.homeStackView addArrangedSubview:titleLabel];
    [self.homeStackView addArrangedSubview:self.coldStartCardView];
    [self.homeStackView addArrangedSubview:self.previewCardView];
    [self.homeStackView addArrangedSubview:self.previewButton];
    [self.homeStackView addArrangedSubview:self.previewHintLabel];

    [self.homeStackView setCustomSpacing:22.0 afterView:titleLabel];
    [self.homeStackView setCustomSpacing:20.0 afterView:self.previewCardView];
    [self.homeStackView setCustomSpacing:10.0 afterView:self.previewButton];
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

    self.adSubLabel = [[UILabel alloc] init];
    self.adSubLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.adSubLabel.numberOfLines = 0;
    self.adSubLabel.text = @"若已正确在 LiveContainer 中注入 AutoSkipMVP.dylib，\n右上角「跳过 5」按钮将在冷启动瞬间被自动点击。";
    self.adSubLabel.font = [UIFont systemFontOfSize:14.0];
    self.adSubLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    self.adSubLabel.textAlignment = NSTextAlignmentCenter;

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
                        action:@selector(handleSkipTap:forEvent:)
              forControlEvents:UIControlEventTouchUpInside];

    self.splashModeHintLabel = [[UILabel alloc] init];
    self.splashModeHintLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.splashModeHintLabel.numberOfLines = 0;
    self.splashModeHintLabel.font = [UIFont systemFontOfSize:13.0];
    self.splashModeHintLabel.textColor = [UIColor colorWithWhite:0.70 alpha:1.0];
    self.splashModeHintLabel.textAlignment = NSTextAlignmentCenter;

    [self.splashOverlayView addSubview:adTagLabel];
    [self.splashOverlayView addSubview:self.adSubLabel];
    [self.splashOverlayView addSubview:self.skipButton];
    [self.splashOverlayView addSubview:self.splashModeHintLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.skipButton.topAnchor constraintEqualToAnchor:self.splashOverlayView.safeAreaLayoutGuide.topAnchor constant:16.0],
        [self.skipButton.trailingAnchor constraintEqualToAnchor:self.splashOverlayView.safeAreaLayoutGuide.trailingAnchor constant:-16.0],
        [self.skipButton.widthAnchor constraintEqualToConstant:92.0],
        [self.skipButton.heightAnchor constraintEqualToConstant:34.0],

        [adTagLabel.centerXAnchor constraintEqualToAnchor:self.splashOverlayView.centerXAnchor],
        [adTagLabel.centerYAnchor constraintEqualToAnchor:self.splashOverlayView.centerYAnchor constant:-20.0],

        [self.adSubLabel.topAnchor constraintEqualToAnchor:adTagLabel.bottomAnchor constant:14.0],
        [self.adSubLabel.leadingAnchor constraintEqualToAnchor:self.splashOverlayView.leadingAnchor constant:28.0],
        [self.adSubLabel.trailingAnchor constraintEqualToAnchor:self.splashOverlayView.trailingAnchor constant:-28.0],

        [self.splashModeHintLabel.bottomAnchor constraintEqualToAnchor:self.splashOverlayView.safeAreaLayoutGuide.bottomAnchor constant:-24.0],
        [self.splashModeHintLabel.leadingAnchor constraintEqualToAnchor:self.splashOverlayView.leadingAnchor constant:24.0],
        [self.splashModeHintLabel.trailingAnchor constraintEqualToAnchor:self.splashOverlayView.trailingAnchor constant:-24.0]
    ]];
}

- (void)startMockSplashAdWithKind:(SplashRunKind)runKind {
    // Once cold start finishes, never let any subsequent run mutate the cold-start verdict.
    if (runKind == SplashRunKindColdStart && self.coldStartLocked) {
        runKind = SplashRunKindManualPreview;
    }

    [self.countdownTimer invalidate];
    self.countdownTimer = nil;

    self.currentRunKind = runKind;
    self.splashFinished = NO;
    self.splashGeneration += 1;
    NSUInteger generation = self.splashGeneration;

    self.lastDisplayedSeconds = (NSInteger)kMockSplashDurationSeconds;
    self.splashStartUptime = NSProcessInfo.processInfo.systemUptime;
    [self.skipButton setTitle:@"跳过 5" forState:UIControlStateNormal];
    self.skipButton.enabled = YES;
    self.skipButton.userInteractionEnabled = YES;

    if (runKind == SplashRunKindColdStart) {
        self.adSubLabel.text = @"若已正确在 LiveContainer 中注入 AutoSkipMVP.dylib，\n右上角「跳过 5」按钮将在冷启动瞬间被自动点击。";
        self.splashModeHintLabel.text = @"当前阶段：冷启动验收测试（AutoSkip 将在启动窗口自动跳过）";
    } else {
        self.adSubLabel.text = @"正在播放原版 5 秒开屏广告（对照效果），\n可点击右上角「跳过」按钮提前返回主页。";
        self.splashModeHintLabel.text = @"当前阶段：手动对照预览（不会覆盖上方冷启动验收结果）";
    }

    self.splashOverlayView.hidden = NO;
    self.splashOverlayView.alpha = 1.0;

    __weak typeof(self) weakSelf = self;
    self.countdownTimer = [NSTimer timerWithTimeInterval:0.25
                                                 repeats:YES
                                                   block:^(NSTimer * _Nonnull timer) {
        SplashTestViewController *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.splashGeneration != generation || strongSelf.splashFinished) {
            [timer invalidate];
            return;
        }
        NSTimeInterval elapsed = MAX(0.0, NSProcessInfo.processInfo.systemUptime - strongSelf.splashStartUptime);
        if (elapsed >= kMockSplashDurationSeconds) {
            [strongSelf finishCurrentSplashWithReason:SplashFinishReasonTimeout];
            return;
        }
        NSInteger remaining = (NSInteger)ceil(kMockSplashDurationSeconds - elapsed);
        if (remaining < 1) {
            remaining = 1;
        }
        if (remaining != strongSelf.lastDisplayedSeconds) {
            strongSelf.lastDisplayedSeconds = remaining;
            NSString *title = [NSString stringWithFormat:@"跳过 %ld", (long)remaining];
            [strongSelf.skipButton setTitle:title forState:UIControlStateNormal];
        }
    }];
    [[NSRunLoop mainRunLoop] addTimer:self.countdownTimer forMode:NSRunLoopCommonModes];
}

- (void)handleSkipTap:(UIButton *)sender forEvent:(UIEvent *)event {
    (void)sender;
    if (self.splashFinished || self.splashOverlayView.hidden) {
        return;
    }
    NSTimeInterval elapsed = MAX(0.0, NSProcessInfo.processInfo.systemUptime - self.splashStartUptime);
    if (elapsed >= kMockSplashDurationSeconds) {
        [self finishCurrentSplashWithReason:SplashFinishReasonTimeout];
        return;
    }
    BOOL isUserTouch = (event != nil && event.allTouches.count > 0);
    SplashFinishReason reason = isUserTouch ? SplashFinishReasonUserTap : SplashFinishReasonAutoSkip;
    [self finishCurrentSplashWithReason:reason];
}

- (void)onPreviewTapped:(id)sender {
    (void)sender;
    if (!self.coldStartLocked || !self.splashOverlayView.hidden) {
        return;
    }
    [self startMockSplashAdWithKind:SplashRunKindManualPreview];
}

- (void)finishCurrentSplashWithReason:(SplashFinishReason)reason {
    if (self.splashFinished) {
        return;
    }
    self.splashFinished = YES;

    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    self.skipButton.enabled = NO;
    self.skipButton.userInteractionEnabled = NO;
    self.splashOverlayView.hidden = YES;

    BOOL dylibLoaded = (objc_lookUpClass("AutoSkipEngine") != Nil);
    NSTimeInterval elapsed = MAX(0.0, NSProcessInfo.processInfo.systemUptime - self.splashStartUptime);

    if (self.currentRunKind == SplashRunKindColdStart && !self.coldStartLocked) {
        self.coldStartLocked = YES;
        [self updateColdStartCardWithReason:reason dylibLoaded:dylibLoaded elapsed:elapsed];
    } else {
        [self updatePreviewCardWithReason:reason dylibLoaded:dylibLoaded elapsed:elapsed];
    }
}

- (void)updateColdStartCardWithReason:(SplashFinishReason)reason
                          dylibLoaded:(BOOL)dylibLoaded
                              elapsed:(NSTimeInterval)elapsed {
    NSString *injectionState = dylibLoaded
        ? @"已检测到 AutoSkipMVP.dylib 在进程内加载"
        : @"未检测到 AutoSkipMVP.dylib（当前为未注入状态）";

    if (!dylibLoaded) {
        self.statusBadgeLabel.text = @"ℹ️ 未检测到 AutoSkipMVP.dylib（对照模式）";
        self.statusBadgeLabel.textColor = [UIColor systemBlueColor];

        NSString *endText = nil;
        if (reason == SplashFinishReasonUserTap) {
            endText = [NSString stringWithFormat:@"由你手动点击「跳过」（耗时 %.2fs）", elapsed];
        } else if (reason == SplashFinishReasonAutoSkip) {
            endText = [NSString stringWithFormat:@"检测到非触控程序化跳过（耗时 %.2fs，进程内无 AutoSkipEngine）", elapsed];
        } else {
            endText = @"5 秒模拟倒计时自然结束";
        }
        self.detailLabel.text = [NSString stringWithFormat:
            @"注入状态：%@\n冷启动结果：%@\n\n提示：若在 LiveContainer 已开启 Tweak Folder 后冷启动仍显示未注入，请确认放入的是 arm64 版 AutoSkipMVP.dylib。",
            injectionState, endText];
        return;
    }

    switch (reason) {
        case SplashFinishReasonAutoSkip:
            self.statusBadgeLabel.text = [NSString stringWithFormat:@"✅ 冷启动验收通过（已自动跳过，耗时 %.2fs）", elapsed];
            self.statusBadgeLabel.textColor = [UIColor systemGreenColor];
            self.detailLabel.text = [NSString stringWithFormat:
                @"注入状态：%@\n触发方式：AutoSkip 引擎程序化触发（非手指触控）\n\n说明：LiveContainer + AutoSkipMVP.dylib 冷启动自动跳过工作正常。此冷启动结果已锁定，后续点击下方预览不会覆盖。",
                injectionState];
            break;

        case SplashFinishReasonUserTap:
            self.statusBadgeLabel.text = [NSString stringWithFormat:@"👆 冷启动时由你手动点击「跳过」（耗时 %.2fs）", elapsed];
            self.statusBadgeLabel.textColor = [UIColor systemIndigoColor];
            self.detailLabel.text = [NSString stringWithFormat:
                @"注入状态：%@\n触发方式：检测到真实手指触控（非 AutoSkip 自动跳过）\n\n提示：如需重新验证冷启动自动跳过，请完全杀进程重开并等待引擎自动点掉开屏。",
                injectionState];
            break;

        case SplashFinishReasonTimeout:
            self.statusBadgeLabel.text = @"⚠️ 已加载 dylib，但冷启动未自动跳过（5 秒自然结束）";
            self.statusBadgeLabel.textColor = [UIColor systemOrangeColor];
            self.detailLabel.text = [NSString stringWithFormat:
                @"注入状态：%@\n触发方式：5 秒模拟倒计时自然结束\n\n排查建议：请检查 Documents/AutoSkip/rules.json 是否禁用了本 App（com.tuski6666.autoskipsample），或确认放入的是最新 arm64 版 AutoSkipMVP.dylib。",
                injectionState];
            break;
    }
}

- (void)updatePreviewCardWithReason:(SplashFinishReason)reason
                        dylibLoaded:(BOOL)dylibLoaded
                            elapsed:(NSTimeInterval)elapsed {
    self.previewCardView.hidden = NO;

    switch (reason) {
        case SplashFinishReasonTimeout:
            self.previewStatusLabel.text = @"⏱️ 最近一次对照预览：对照预览结束（完整播放 5 秒）";
            self.previewStatusLabel.textColor = [UIColor secondaryLabelColor];
            break;

        case SplashFinishReasonUserTap:
            self.previewStatusLabel.text = [NSString stringWithFormat:@"👆 最近一次对照预览：由你手动点击「跳过」退出（耗时 %.2fs）", elapsed];
            self.previewStatusLabel.textColor = [UIColor labelColor];
            break;

        case SplashFinishReasonAutoSkip:
            if (dylibLoaded) {
                self.previewStatusLabel.text = [NSString stringWithFormat:@"⚡ 最近一次对照预览：AutoSkip 自动跳过成功（耗时 %.2fs，仍在启动/前台窗口内）", elapsed];
                self.previewStatusLabel.textColor = [UIColor systemGreenColor];
            } else {
                self.previewStatusLabel.text = [NSString stringWithFormat:@"⚡ 最近一次对照预览：程序化触发「跳过」（耗时 %.2fs）", elapsed];
                self.previewStatusLabel.textColor = [UIColor systemBlueColor];
            }
            break;
    }
}

@end
