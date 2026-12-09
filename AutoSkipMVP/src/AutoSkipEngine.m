//
//  AutoSkipEngine.m
//  AutoSkipMVP v0.2
//
//  Universal in-process iOS splash ad auto-skip dynamic library.
//  L2 commercial ad SDK safe mute + L3 fast view-hierarchy auto-skip.
//  Pure Objective-C + ARC, zero third-party dependencies.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "AutoSkipSDKBlocker.h"

static NSString *const kAutoSkipLogPrefix = @"[AutoSkip]";
static NSString *const kAutoSkipDirName = @"AutoSkip";
static NSString *const kAutoSkipRulesFileName = @"rules.json";
static NSString *const kAutoSkipLogFileName = @"autoskip.log";
static const NSUInteger kAutoSkipMaxLogBytes = 256 * 1024; // 256 KB
static const NSUInteger kAutoSkipMaxViewDepth = 48;
static const NSInteger kAutoSkipMaxAncestorHops = 3;
static const NSTimeInterval kAutoSkipWindowVisibleThrottleSeconds = 0.03; // 30 ms

#pragma mark - Configuration Model

@interface AutoSkipConfig : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) NSTimeInterval scanDuration;
@property (nonatomic, assign) NSTimeInterval scanInterval;
@property (nonatomic, assign) NSTimeInterval cooldownSeconds;
@property (nonatomic, assign) CGFloat maxWidth;
@property (nonatomic, assign) CGFloat maxHeight;
@property (nonatomic, assign) BOOL enableGestureTap;
@property (nonatomic, assign) BOOL enableSDKBlocker;
@property (nonatomic, copy) NSArray<NSString *> *disabledBundleIDs;
@property (nonatomic, copy) NSArray<NSString *> *exactTexts;
@property (nonatomic, copy) NSArray<NSString *> *regexPatterns;
@property (nonatomic, copy) NSArray<NSString *> *excludeTexts;
@property (nonatomic, copy) NSArray<NSRegularExpression *> *compiledRegexes;
@property (nonatomic, copy) NSString *sourceDescription;
@end

@implementation AutoSkipConfig

+ (instancetype)defaultConfig {
    AutoSkipConfig *cfg = [[AutoSkipConfig alloc] init];
    cfg.enabled = YES;
    cfg.scanDuration = 6.0;
    cfg.scanInterval = 0.08;
    cfg.cooldownSeconds = 2.0;
    cfg.maxWidth = 180.0;
    cfg.maxHeight = 80.0;
    cfg.enableGestureTap = YES;
    cfg.enableSDKBlocker = YES;
    cfg.disabledBundleIDs = @[];
    cfg.exactTexts = @[
        @"跳过",
        @"跳过广告",
        @"点击跳过",
        @"点击跳过广告",
        @"Skip",
        @"Skip Ad",
        @"Skip Ads"
    ];
    cfg.regexPatterns = @[
        @"^(?:点击)?跳过(?:广告)?(?:\\s*[\\|｜·•:：\\-\\(\\[（【]?\\s*\\d{1,2}\\s*[sS秒]?\\s*[\\)\\]）】]?)?$",
        @"^\\d{1,2}\\s*[sS秒]?\\s*[\\|｜·•:：\\-]?\\s*(?:点击)?跳过(?:广告)?$",
        @"^skip(?:\\s+ads?)?(?:\\s*[\\|｜·•:：\\-\\(\\[]?\\s*\\d{1,2}\\s*s?\\s*[\\)\\]]?)?$",
        @"^\\d{1,2}\\s*s?\\s*[\\|｜·•:：\\-]?\\s*skip(?:\\s+ads?)?$"
    ];
    cfg.excludeTexts = @[
        @"跳过引导",
        @"跳过登录",
        @"跳过注册",
        @"跳过绑定",
        @"跳过认证",
        @"跳过此步",
        @"跳过设置",
        @"不可跳过"
    ];
    cfg.sourceDescription = @"built-in defaults";
    [cfg compileRegexesWithWarnings:nil];
    return cfg;
}

- (void)compileRegexesWithWarnings:(NSMutableArray<NSString *> *)warnings {
    NSMutableArray<NSRegularExpression *> *compiled = [NSMutableArray array];
    for (NSString *pattern in self.regexPatterns) {
        if (![pattern isKindOfClass:[NSString class]] || pattern.length == 0) {
            continue;
        }
        NSError *err = nil;
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                               options:NSRegularExpressionCaseInsensitive
                                                                                 error:&err];
        if (regex != nil) {
            [compiled addObject:regex];
        } else if (warnings != nil) {
            [warnings addObject:[NSString stringWithFormat:@"Invalid regex '%@': %@", pattern, err.localizedDescription ?: @"unknown"]];
        }
    }
    self.compiledRegexes = compiled;
}

@end

#pragma mark - Candidate Model

@interface AutoSkipCandidate : NSObject
@property (nonatomic, strong) UIView *sourceView;
@property (nonatomic, strong) UIView *targetView;
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, copy) NSString *matchedText;
@property (nonatomic, assign) CGRect frameInWindow;
@property (nonatomic, assign) BOOL isUIControl;
@property (nonatomic, assign) double score;
@end

@implementation AutoSkipCandidate
@end

#pragma mark - Engine

@interface AutoSkipEngine : NSObject
@property (atomic, strong) AutoSkipConfig *config;
@property (nonatomic, strong) dispatch_queue_t logQueue;
@property (nonatomic, strong) NSDateFormatter *logDateFormatter;
@property (atomic, copy) NSString *autoSkipDirPath;
@property (atomic, copy) NSString *rulesFilePath;
@property (atomic, copy) NSString *logFilePath;
@property (nonatomic, strong) NSDate *loadedRulesModDate;
@property (nonatomic, assign) BOOL initialRulesLoaded;
@property (nonatomic, assign) BOOL loggedSDKDetectionSummary;
@property (nonatomic, strong) NSTimer *scanTimer;
@property (nonatomic, assign) NSTimeInterval scanDeadlineUptime;
@property (nonatomic, assign) NSTimeInterval lastTriggerUptime;
@property (nonatomic, assign) NSTimeInterval lastActivationUptime;
@property (nonatomic, assign) NSTimeInterval lastWindowVisibleScanUptime;
@property (nonatomic, assign) BOOL isScanningNow;
@property (atomic, assign) BOOL windowScanPending;
@property (nonatomic, assign) NSUInteger scanTickCount;
@property (nonatomic, assign) BOOL lifecycleRegistered;
@end

@implementation AutoSkipEngine

+ (instancetype)sharedEngine {
    static AutoSkipEngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AutoSkipEngine alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _config = [AutoSkipConfig defaultConfig];
        _logQueue = dispatch_queue_create("com.autoskip.mvp.log", DISPATCH_QUEUE_SERIAL);
        _logDateFormatter = [[NSDateFormatter alloc] init];
        _logDateFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        _logDateFormatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        _lastTriggerUptime = -1000.0;
        _lastActivationUptime = -1000.0;
        _lastWindowVisibleScanUptime = -1000.0;

        __weak typeof(self) weakSelf = self;
        [[AutoSkipSDKBlocker sharedBlocker] configureWithActiveCheck:^BOOL {
            AutoSkipEngine *strongSelf = weakSelf;
            return strongSelf != nil ? [strongSelf isSDKBlockerActive] : NO;
        } logger:^(NSString *message) {
            AutoSkipEngine *strongSelf = weakSelf;
            if (strongSelf != nil) {
                [strongSelf logMessage:@"%@", message];
            } else {
                NSLog(@"%@ %@", kAutoSkipLogPrefix, message);
            }
        }];
    }
    return self;
}

- (BOOL)isSDKBlockerActive {
    @synchronized (self) {
        [self ensureStoragePaths];
        [self loadOrReloadRulesIfNeeded];
        AutoSkipConfig *cfg = self.config;
        if (!cfg.enabled || !cfg.enableSDKBlocker) {
            return NO;
        }
        NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"unknown.bundle";
        return ![self isBundleDisabled:bundleID];
    }
}

#pragma mark - Lifecycle Registration (UIKit-free in constructor)

- (void)registerLifecycleObservers {
    if (self.lifecycleRegistered) {
        return;
    }
    self.lifecycleRegistered = YES;

    // Install L2 commercial ad SDK hooks early via pure objc/runtime (no UIKit access).
    [[AutoSkipSDKBlocker sharedBlocker] installHooksIfNeeded];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(handleAppLifecycleNotification:)
               name:UIApplicationDidFinishLaunchingNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleAppLifecycleNotification:)
               name:UIApplicationDidBecomeActiveNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleWindowDidBecomeVisibleNotification:)
               name:UIWindowDidBecomeVisibleNotification
             object:nil];
    if (@available(iOS 13.0, *)) {
        [nc addObserver:self
               selector:@selector(handleAppLifecycleNotification:)
                   name:UISceneDidActivateNotification
                 object:nil];
    }
}

- (void)handleAppLifecycleNotification:(NSNotification *)note {
    NSString *name = note.name ?: @"unknown";
    dispatch_async(dispatch_get_main_queue(), ^{
        [self onMainThreadActivationWithReason:name];
    });
}

- (void)handleWindowDidBecomeVisibleNotification:(NSNotification *)note {
    (void)note;
    // Coalesce and dispatch asynchronously to main queue so scanning & UIControl actions
    // never execute synchronously inside the host's window-presentation call stack.
    if (self.windowScanPending) {
        return;
    }
    self.windowScanPending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.windowScanPending = NO;
        [self onMainThreadWindowDidBecomeVisible];
    });
}

- (void)onMainThreadWindowDidBecomeVisible {
    if (self.isScanningNow) {
        return;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if ((now - self.lastWindowVisibleScanUptime) < kAutoSkipWindowVisibleThrottleSeconds) {
        return;
    }

    @synchronized (self) {
        [self ensureStoragePaths];
        [self loadOrReloadRulesIfNeeded];
    }

    AutoSkipConfig *cfg = self.config;
    if (!cfg.enabled) {
        return;
    }
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"unknown.bundle";
    if ([self isBundleDisabled:bundleID]) {
        return;
    }

    NSTimeInterval sinceLastTrigger = now - self.lastTriggerUptime;
    if (sinceLastTrigger >= 0 && sinceLastTrigger < cfg.cooldownSeconds) {
        return;
    }

    BOOL inActiveScanWindow = (self.scanTimer != nil && self.scanTimer.isValid);
    BOOL recentlyActivated = (self.lastActivationUptime > 0 && (now - self.lastActivationUptime) <= cfg.scanDuration);
    BOOL beforeFirstActivation = (self.lastActivationUptime < 0);

    if (!inActiveScanWindow && !recentlyActivated && !beforeFirstActivation) {
        return;
    }

    self.lastWindowVisibleScanUptime = now;
    [self performSingleScanPassAllowingExpiredWindow:YES triggerSource:@"UIWindowDidBecomeVisible"];
}

- (void)onMainThreadActivationWithReason:(NSString *)reason {
    @synchronized (self) {
        [self ensureStoragePaths];
        [self loadOrReloadRulesIfNeeded];
    }

    // Re-scan in case any ad SDK framework was dynamically loaded after constructor.
    AutoSkipSDKBlocker *blocker = [AutoSkipSDKBlocker sharedBlocker];
    [blocker installHooksIfNeeded];
    [self logSDKDetectionSummaryIfNeeded];

    self.lastActivationUptime = NSProcessInfo.processInfo.systemUptime;

    if (!self.config.enabled) {
        [self logMessage:@"Engine disabled by config; skipping scan (trigger=%@)", reason];
        return;
    }

    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"unknown.bundle";
    if ([self isBundleDisabled:bundleID]) {
        [self logMessage:@"Bundle '%@' is in disabledBundleIDs; skipping scan", bundleID];
        return;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval sinceLastTrigger = now - self.lastTriggerUptime;
    if (sinceLastTrigger >= 0 && sinceLastTrigger < self.config.cooldownSeconds) {
        [self logMessage:@"In cooldown (%.2fs/%.2fs); ignoring activation (%@)",
                         sinceLastTrigger, self.config.cooldownSeconds, reason];
        return;
    }

    [self startOrExtendScanWindowWithReason:reason];
}

- (void)logSDKDetectionSummaryIfNeeded {
    if (self.loggedSDKDetectionSummary) {
        return;
    }
    self.loggedSDKDetectionSummary = YES;
    AutoSkipSDKBlocker *blocker = [AutoSkipSDKBlocker sharedBlocker];
    NSArray<NSString *> *detected = [blocker detectedSDKClasses];
    NSArray<NSString *> *hooked = [blocker hookedMethodDescriptions];
    NSString *detectedStr = detected.count > 0 ? [detected componentsJoinedByString:@", "] : @"none";
    NSString *hookedStr = hooked.count > 0 ? [hooked componentsJoinedByString:@", "] : @"none";
    [self logMessage:@"L2 SDK detection (enableSDKBlocker=%d): detected=[%@] hooked=[%@]",
                     self.config.enableSDKBlocker, detectedStr, hookedStr];
}

#pragma mark - Storage & Logging

- (void)ensureStoragePaths {
    if (self.autoSkipDirPath != nil) {
        return;
    }
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docs.length == 0) {
        return;
    }
    NSString *dir = [docs stringByAppendingPathComponent:kAutoSkipDirName];
    self.autoSkipDirPath = dir;
    self.rulesFilePath = [dir stringByAppendingPathComponent:kAutoSkipRulesFileName];
    self.logFilePath = [dir stringByAppendingPathComponent:kAutoSkipLogFileName];

    NSError *dirErr = nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath:dir]) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&dirErr];
        if (dirErr != nil) {
            NSLog(@"%@ Failed to create directory %@: %@", kAutoSkipLogPrefix, dir, dirErr.localizedDescription);
        }
    }
}

- (void)logMessage:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2) {
    va_list args;
    va_start(args, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSLog(@"%@ %@", kAutoSkipLogPrefix, body);

    NSString *logPath = self.logFilePath;
    if (logPath.length == 0 || self.logQueue == nil) {
        return;
    }

    NSDate *nowDate = [NSDate date];
    dispatch_async(self.logQueue, ^{
        NSString *timestamp = [self.logDateFormatter stringFromDate:nowDate];
        NSString *line = [NSString stringWithFormat:@"%@ %@ %@\n", timestamp, kAutoSkipLogPrefix, body];
        [self appendLogLine:line toPath:logPath];
    });
}

- (void)appendLogLine:(NSString *)line toPath:(NSString *)logPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [logPath stringByDeletingLastPathComponent];
    if (dir.length > 0 && ![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }

    if ([fm fileExistsAtPath:logPath]) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:logPath error:nil];
        unsigned long long fileSize = [attrs fileSize];
        if (fileSize >= kAutoSkipMaxLogBytes) {
            NSString *resetNotice = [NSString stringWithFormat:@"%@ Log reset (exceeded %lu bytes)\n%@",
                                     kAutoSkipLogPrefix, (unsigned long)kAutoSkipMaxLogBytes, line];
            NSData *resetData = [resetNotice dataUsingEncoding:NSUTF8StringEncoding];
            [resetData writeToFile:logPath atomically:YES];
            return;
        }
    } else {
        NSData *initData = [line dataUsingEncoding:NSUTF8StringEncoding];
        [initData writeToFile:logPath atomically:YES];
        return;
    }

    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:logPath];
    if (handle == nil) {
        return;
    }

    NSError *ioErr = nil;
    unsigned long long endOffset = 0;
    if (![handle seekToEndReturningOffset:&endOffset error:&ioErr]) {
        NSLog(@"%@ Log seek failed: %@", kAutoSkipLogPrefix, ioErr.localizedDescription ?: @"unknown");
        [handle closeAndReturnError:nil];
        return;
    }
    (void)endOffset;

    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (data != nil && ![handle writeData:data error:&ioErr]) {
        NSLog(@"%@ Log write failed: %@", kAutoSkipLogPrefix, ioErr.localizedDescription ?: @"unknown");
    }

    NSError *closeErr = nil;
    if (![handle closeAndReturnError:&closeErr]) {
        NSLog(@"%@ Log close failed: %@", kAutoSkipLogPrefix, closeErr.localizedDescription ?: @"unknown");
    }
}

#pragma mark - Rules Loading & Hot Reload

- (void)loadOrReloadRulesIfNeeded {
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"unknown.bundle";
    NSString *appVersion = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";

    if (!self.initialRulesLoaded) {
        self.initialRulesLoaded = YES;
        [self logMessage:@"Initialized v0.2 in bundle='%@' version='%@' os='%@'",
                         bundleID, appVersion, NSProcessInfo.processInfo.operatingSystemVersionString];
    }

    if (self.rulesFilePath.length == 0) {
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:self.rulesFilePath]) {
        if (self.loadedRulesModDate != nil || ![self.config.sourceDescription isEqualToString:@"built-in defaults"]) {
            self.loadedRulesModDate = nil;
            self.config = [AutoSkipConfig defaultConfig];
            [self logMessage:@"rules.json removed; reverted to built-in defaults"];
        } else {
            static dispatch_once_t logDefaultOnce;
            dispatch_once(&logDefaultOnce, ^{
                [self logMessage:@"Rules source: built-in defaults (optional rules.json not found at %@)", self.rulesFilePath];
            });
        }
        return;
    }

    NSDictionary *attrs = [fm attributesOfItemAtPath:self.rulesFilePath error:nil];
    NSDate *modDate = attrs[NSFileModificationDate];
    if (self.loadedRulesModDate != nil && modDate != nil && [self.loadedRulesModDate isEqualToDate:modDate]) {
        return; // Unchanged
    }

    NSError *readErr = nil;
    NSData *data = [NSData dataWithContentsOfFile:self.rulesFilePath options:0 error:&readErr];
    if (data == nil) {
        self.loadedRulesModDate = modDate;
        self.config = [AutoSkipConfig defaultConfig];
        [self logMessage:@"Failed to read rules.json (%@); falling back to built-in defaults",
                         readErr.localizedDescription ?: @"unknown error"];
        return;
    }

    NSError *jsonErr = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        self.loadedRulesModDate = modDate;
        self.config = [AutoSkipConfig defaultConfig];
        [self logMessage:@"Invalid rules.json (%@); falling back to built-in defaults",
                         jsonErr.localizedDescription ?: @"root must be JSON object"];
        return;
    }

    NSDictionary *dict = (NSDictionary *)parsed;
    AutoSkipConfig *merged = [AutoSkipConfig defaultConfig];
    merged.sourceDescription = self.rulesFilePath;

    if ([dict[@"enabled"] isKindOfClass:[NSNumber class]]) {
        merged.enabled = [dict[@"enabled"] boolValue];
    }
    if ([dict[@"scanDuration"] isKindOfClass:[NSNumber class]]) {
        double v = [dict[@"scanDuration"] doubleValue];
        if (v >= 0.5 && v <= 30.0) merged.scanDuration = v;
    }
    if ([dict[@"scanInterval"] isKindOfClass:[NSNumber class]]) {
        double v = [dict[@"scanInterval"] doubleValue];
        if (v >= 0.03 && v <= 2.0) merged.scanInterval = v;
    }
    if ([dict[@"cooldownSeconds"] isKindOfClass:[NSNumber class]]) {
        double v = [dict[@"cooldownSeconds"] doubleValue];
        if (v >= 0.0 && v <= 60.0) merged.cooldownSeconds = v;
    }
    if ([dict[@"maxWidth"] isKindOfClass:[NSNumber class]]) {
        double v = [dict[@"maxWidth"] doubleValue];
        if (v >= 20.0 && v <= 1000.0) merged.maxWidth = (CGFloat)v;
    }
    if ([dict[@"maxHeight"] isKindOfClass:[NSNumber class]]) {
        double v = [dict[@"maxHeight"] doubleValue];
        if (v >= 16.0 && v <= 1000.0) merged.maxHeight = (CGFloat)v;
    }
    if ([dict[@"enableGestureTap"] isKindOfClass:[NSNumber class]]) {
        merged.enableGestureTap = [dict[@"enableGestureTap"] boolValue];
    }
    if ([dict[@"enableSDKBlocker"] isKindOfClass:[NSNumber class]]) {
        merged.enableSDKBlocker = [dict[@"enableSDKBlocker"] boolValue];
    }

    NSArray<NSString *> *disabledBundles = [self stringArrayFromJSONValue:dict[@"disabledBundleIDs"]];
    if (disabledBundles != nil) {
        merged.disabledBundleIDs = disabledBundles;
    }
    NSArray<NSString *> *exactTexts = [self stringArrayFromJSONValue:dict[@"exactTexts"]];
    if (exactTexts != nil) {
        merged.exactTexts = exactTexts;
    }
    NSArray<NSString *> *regexPatterns = [self stringArrayFromJSONValue:dict[@"regexPatterns"]];
    if (regexPatterns != nil) {
        merged.regexPatterns = regexPatterns;
    }
    NSArray<NSString *> *excludeTexts = [self stringArrayFromJSONValue:dict[@"excludeTexts"]];
    if (excludeTexts != nil) {
        merged.excludeTexts = excludeTexts;
    }

    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    [merged compileRegexesWithWarnings:warnings];

    self.loadedRulesModDate = modDate;
    self.config = merged;

    [self logMessage:@"Loaded rules.json (enabled=%d, scan=%.2fs/%.2fs, cooldown=%.2fs, maxSize=%.0fx%.0f, gestureTap=%d, sdkBlocker=%d, exact=%lu, regex=%lu)",
                     merged.enabled,
                     merged.scanDuration,
                     merged.scanInterval,
                     merged.cooldownSeconds,
                     (double)merged.maxWidth,
                     (double)merged.maxHeight,
                     merged.enableGestureTap,
                     merged.enableSDKBlocker,
                     (unsigned long)merged.exactTexts.count,
                     (unsigned long)merged.compiledRegexes.count];
    for (NSString *warn in warnings) {
        [self logMessage:@"Rule warning: %@", warn];
    }
}

- (NSArray<NSString *> *)stringArrayFromJSONValue:(id)value {
    if (![value isKindOfClass:[NSArray class]]) {
        return nil;
    }
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (id item in (NSArray *)value) {
        if ([item isKindOfClass:[NSString class]]) {
            NSString *str = (NSString *)item;
            if (str.length > 0) {
                [result addObject:str];
            }
        }
    }
    return result;
}

- (BOOL)isBundleDisabled:(NSString *)bundleID {
    if (bundleID.length == 0) {
        return NO;
    }
    for (NSString *disabled in self.config.disabledBundleIDs) {
        if ([disabled caseInsensitiveCompare:bundleID] == NSOrderedSame) {
            return YES;
        }
    }
    return NO;
}

#pragma mark - Short-Window Main-Thread Scanning

- (void)startOrExtendScanWindowWithReason:(NSString *)reason {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval proposedDeadline = now + self.config.scanDuration;
    if (proposedDeadline > self.scanDeadlineUptime) {
        self.scanDeadlineUptime = proposedDeadline;
    }

    if (self.scanTimer != nil && self.scanTimer.isValid) {
        return;
    }

    self.scanTickCount = 0;
    [self logMessage:@"Scan window started (reason=%@, duration=%.2fs, interval=%.2fs)",
                     reason, self.config.scanDuration, self.config.scanInterval];

    // Perform an immediate first pass, then repeat at scanInterval.
    [self performScanTick];

    if (self.scanDeadlineUptime > NSProcessInfo.processInfo.systemUptime) {
        NSTimer *timer = [NSTimer timerWithTimeInterval:self.config.scanInterval
                                                 target:self
                                               selector:@selector(handleScanTimer:)
                                               userInfo:nil
                                                repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        self.scanTimer = timer;
    }
}

- (void)stopScanWindow {
    if (self.scanTimer != nil) {
        [self.scanTimer invalidate];
        self.scanTimer = nil;
    }
    self.scanDeadlineUptime = 0.0;
}

- (void)handleScanTimer:(NSTimer *)timer {
    (void)timer;
    [self performScanTick];
}

- (void)performScanTick {
    [self performSingleScanPassAllowingExpiredWindow:NO triggerSource:@"Timer"];
}

- (void)performSingleScanPassAllowingExpiredWindow:(BOOL)allowExpired triggerSource:(NSString *)source {
    if (self.isScanningNow) {
        return;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!allowExpired && now > self.scanDeadlineUptime) {
        [self stopScanWindow];
        [self logMessage:@"Scan window finished without match (ticks=%lu)", (unsigned long)self.scanTickCount];
        return;
    }

    self.isScanningNow = YES;
    @try {
        self.scanTickCount += 1;
        NSArray<UIWindow *> *windows = [self activeWindowsSortedByLevel];
        if (windows.count == 0) {
            return;
        }

        AutoSkipCandidate *best = [self findBestCandidateInWindows:windows];
        if (best == nil) {
            return;
        }

        BOOL triggered = [self triggerCandidate:best];
        // End current scan round and enter cooldown once a match is triggered (or attempted).
        [self stopScanWindow];
        self.lastTriggerUptime = NSProcessInfo.processInfo.systemUptime;
        [self logMessage:@"Scan ended after hit (source=%@, triggered=%@, cooldown=%.2fs)",
                         source, triggered ? @"YES" : @"NO", self.config.cooldownSeconds];
    } @finally {
        self.isScanningNow = NO;
    }
}

#pragma mark - Window & View Traversal

- (NSArray<UIWindow *> *)activeWindowsSortedByLevel {
    NSMutableArray<UIWindow *> *collected = [NSMutableArray array];

    if (@available(iOS 13.0, *)) {
        NSSet<UIScene *> *scenes = UIApplication.sharedApplication.connectedScenes;
        for (UIScene *scene in scenes) {
            if (scene.activationState != UISceneActivationStateForegroundActive) {
                continue;
            }
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            for (UIWindow *win in windowScene.windows) {
                if (![collected containsObject:win]) {
                    [collected addObject:win];
                }
            }
        }
    }

    if (collected.count == 0) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSArray<UIWindow *> *appWindows = UIApplication.sharedApplication.windows;
        for (UIWindow *win in appWindows) {
            if (![collected containsObject:win]) {
                [collected addObject:win];
            }
        }
        UIWindow *keyWin = UIApplication.sharedApplication.keyWindow;
        if (keyWin != nil && ![collected containsObject:keyWin]) {
            [collected addObject:keyWin];
        }
#pragma clang diagnostic pop
    }

    NSMutableArray<UIWindow *> *visible = [NSMutableArray arrayWithCapacity:collected.count];
    for (UIWindow *win in collected) {
        if (!win.hidden && win.alpha > 0.05 && !CGRectIsEmpty(win.bounds)) {
            [visible addObject:win];
        }
    }

    [visible sortUsingComparator:^NSComparisonResult(UIWindow *w1, UIWindow *w2) {
        if (w1.windowLevel > w2.windowLevel) return NSOrderedAscending;
        if (w1.windowLevel < w2.windowLevel) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    return visible;
}

- (AutoSkipCandidate *)findBestCandidateInWindows:(NSArray<UIWindow *> *)windows {
    NSMutableArray<AutoSkipCandidate *> *candidates = [NSMutableArray array];
    NSMutableSet<NSValue *> *seenTargets = [NSMutableSet set];

    for (UIWindow *window in windows) {
        [self collectCandidatesInView:window
                               window:window
                                depth:0
                          seenTargets:seenTargets
                           candidates:candidates];
    }

    if (candidates.count == 0) {
        return nil;
    }

    [candidates sortUsingComparator:^NSComparisonResult(AutoSkipCandidate *a, AutoSkipCandidate *b) {
        if (a.score > b.score) return NSOrderedAscending;
        if (a.score < b.score) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    return candidates.firstObject;
}

- (void)collectCandidatesInView:(UIView *)view
                         window:(UIWindow *)window
                          depth:(NSUInteger)depth
                    seenTargets:(NSMutableSet<NSValue *> *)seenTargets
                     candidates:(NSMutableArray<AutoSkipCandidate *> *)candidates {
    if (view == nil || depth > kAutoSkipMaxViewDepth) {
        return;
    }
    if (view.hidden || view.alpha <= 0.05) {
        return;
    }

    NSString *matchedText = [self matchedSkipTextForView:view];
    if (matchedText != nil) {
        AutoSkipCandidate *candidate = [self buildCandidateFromMatchedView:view
                                                               matchedText:matchedText
                                                                    window:window];
        if (candidate != nil) {
            NSValue *targetKey = [NSValue valueWithPointer:(__bridge const void *)candidate.targetView];
            if (![seenTargets containsObject:targetKey]) {
                [seenTargets addObject:targetKey];
                [candidates addObject:candidate];
            }
        }
    }

    NSArray<UIView *> *subviews = [view.subviews copy];
    for (UIView *subview in subviews) {
        [self collectCandidatesInView:subview
                               window:window
                                depth:depth + 1
                          seenTargets:seenTargets
                           candidates:candidates];
    }
}

- (AutoSkipCandidate *)buildCandidateFromMatchedView:(UIView *)view
                                         matchedText:(NSString *)matchedText
                                              window:(UIWindow *)window {
    if (![self isViewSizeAndScreenValid:view inWindow:window]) {
        return nil;
    }

    // Tier 1: Look for nearest actionable UIControl (view itself or up to kAutoSkipMaxAncestorHops ancestors).
    UIView *cursor = view;
    for (NSInteger hop = 0; hop <= kAutoSkipMaxAncestorHops && cursor != nil && cursor != window; hop++) {
        if (cursor.hidden || cursor.alpha <= 0.05) {
            return nil;
        }
        if ([cursor isKindOfClass:[UIControl class]]) {
            UIControl *control = (UIControl *)cursor;
            if (control.enabled &&
                control.userInteractionEnabled &&
                [self isViewSizeAndScreenValid:control inWindow:window]) {
                return [self makeCandidateWithSource:view
                                              target:control
                                              window:window
                                         matchedText:matchedText
                                         isUIControl:YES];
            }
        }
        cursor = cursor.superview;
    }

    // Tier 2: If enableGestureTap is allowed, look for UITapGestureRecognizer on view or near ancestors.
    if (self.config.enableGestureTap) {
        cursor = view;
        for (NSInteger hop = 0; hop <= kAutoSkipMaxAncestorHops && cursor != nil && cursor != window; hop++) {
            if (cursor.hidden || cursor.alpha <= 0.05) {
                return nil;
            }
            if (cursor.userInteractionEnabled &&
                [self isViewSizeAndScreenValid:cursor inWindow:window] &&
                [self firstEnabledSingleTapRecognizerOnView:cursor] != nil) {
                return [self makeCandidateWithSource:view
                                              target:cursor
                                              window:window
                                         matchedText:matchedText
                                         isUIControl:NO];
            }
            cursor = cursor.superview;
        }
    }

    return nil;
}

- (AutoSkipCandidate *)makeCandidateWithSource:(UIView *)sourceView
                                        target:(UIView *)targetView
                                        window:(UIWindow *)window
                                   matchedText:(NSString *)matchedText
                                   isUIControl:(BOOL)isUIControl {
    CGRect frameInWindow = [targetView convertRect:targetView.bounds toView:window];

    double score = 0.0;
    score += isUIControl ? 1000.0 : 400.0;
    score += MAX(-100.0, MIN(200.0, (double)window.windowLevel));
    score += MAX(0.0, 30.0 - (double)matchedText.length);
    if (CGRectGetMidY(frameInWindow) < CGRectGetHeight(window.bounds) * 0.35) {
        score += 50.0;
    }
    if (CGRectGetMidX(frameInWindow) > CGRectGetWidth(window.bounds) * 0.50) {
        score += 25.0;
    }

    AutoSkipCandidate *candidate = [[AutoSkipCandidate alloc] init];
    candidate.sourceView = sourceView;
    candidate.targetView = targetView;
    candidate.window = window;
    candidate.matchedText = matchedText;
    candidate.frameInWindow = frameInWindow;
    candidate.isUIControl = isUIControl;
    candidate.score = score;
    return candidate;
}

- (BOOL)isViewSizeAndScreenValid:(UIView *)view inWindow:(UIWindow *)window {
    if (view == nil || window == nil) {
        return NO;
    }
    CGRect bounds = view.bounds;
    if (CGRectIsEmpty(bounds)) {
        return NO;
    }

    CGRect frameInWindow = [view convertRect:bounds toView:window];
    CGFloat w = CGRectGetWidth(frameInWindow);
    CGFloat h = CGRectGetHeight(frameInWindow);
    if (w < 4.0 || h < 4.0) {
        return NO;
    }
    if (w > self.config.maxWidth || h > self.config.maxHeight) {
        return NO;
    }

    CGRect visibleRect = CGRectIntersection(frameInWindow, window.bounds);
    if (CGRectIsNull(visibleRect) || CGRectIsEmpty(visibleRect)) {
        return NO;
    }

    CGFloat totalArea = w * h;
    CGFloat visibleArea = CGRectGetWidth(visibleRect) * CGRectGetHeight(visibleRect);
    if (totalArea <= 0.0 || (visibleArea / totalArea) < 0.5) {
        return NO;
    }

    return YES;
}

#pragma mark - Text Extraction & Rule Matching

- (NSString *)matchedSkipTextForView:(UIView *)view {
    NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:4];

    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)view;
        [self addTrimmedString:btn.currentTitle toArray:texts];
        [self addTrimmedString:btn.titleLabel.text toArray:texts];
        [self addTrimmedString:btn.accessibilityLabel toArray:texts];
    } else if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        [self addTrimmedString:label.text toArray:texts];
        [self addTrimmedString:label.attributedText.string toArray:texts];
        [self addTrimmedString:label.accessibilityLabel toArray:texts];
    } else if ([view isKindOfClass:[UIControl class]] ||
               (self.config.enableGestureTap && [self firstEnabledSingleTapRecognizerOnView:view] != nil)) {
        [self addTrimmedString:view.accessibilityLabel toArray:texts];
    }

    for (NSString *candidateText in texts) {
        if ([self matchesRuleText:candidateText]) {
            return candidateText;
        }
    }
    return nil;
}

- (void)addTrimmedString:(NSString *)raw toArray:(NSMutableArray<NSString *> *)array {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) {
        return;
    }
    // Collapse newlines/tabs and trim surrounding whitespace so multi-line skip labels match cleanly.
    NSString *collapsed = [[raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
    NSString *trimmed = [collapsed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length > 0 && trimmed.length <= 32 && ![array containsObject:trimmed]) {
        [array addObject:trimmed];
    }
}

- (BOOL)matchesRuleText:(NSString *)text {
    if (text.length == 0) {
        return NO;
    }

    for (NSString *excluded in self.config.excludeTexts) {
        if (excluded.length > 0 && [text rangeOfString:excluded options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return NO;
        }
    }

    for (NSString *exact in self.config.exactTexts) {
        if ([text caseInsensitiveCompare:exact] == NSOrderedSame) {
            return YES;
        }
    }

    NSRange fullRange = NSMakeRange(0, text.length);
    for (NSRegularExpression *regex in self.config.compiledRegexes) {
        if ([regex firstMatchInString:text options:0 range:fullRange] != nil) {
            return YES;
        }
    }

    return NO;
}

#pragma mark - Tiered Safe Triggering

- (UITapGestureRecognizer *)firstEnabledSingleTapRecognizerOnView:(UIView *)view {
    NSArray<UIGestureRecognizer *> *gestures = view.gestureRecognizers;
    if (gestures.count == 0) {
        return nil;
    }
    for (UIGestureRecognizer *gr in gestures) {
        if (!gr.enabled) {
            continue;
        }
        if ([gr isKindOfClass:[UITapGestureRecognizer class]]) {
            UITapGestureRecognizer *tap = (UITapGestureRecognizer *)gr;
            if (tap.numberOfTapsRequired == 1 && tap.numberOfTouchesRequired == 1) {
                return tap;
            }
        }
    }
    return nil;
}

- (BOOL)triggerCandidate:(AutoSkipCandidate *)candidate {
    NSString *targetClass = NSStringFromClass([candidate.targetView class]);
    NSString *sourceClass = NSStringFromClass([candidate.sourceView class]);
    NSString *frameStr = NSStringFromCGRect(candidate.frameInWindow);

    if (candidate.isUIControl && [candidate.targetView isKindOfClass:[UIControl class]]) {
        UIControl *control = (UIControl *)candidate.targetView;
        @try {
            [control sendActionsForControlEvents:UIControlEventTouchUpInside];
            [self logMessage:@"Hit UIControl: class=%@ (textSource=%@) text='%@' frame=%@ result=triggered(TouchUpInside)",
                             targetClass, sourceClass, candidate.matchedText, frameStr];
            return YES;
        } @catch (NSException *exception) {
            [self logMessage:@"Hit UIControl failed: class=%@ text='%@' frame=%@ exception=%@",
                             targetClass, candidate.matchedText, frameStr, exception.reason ?: @"unknown"];
            return NO;
        }
    }

    if (self.config.enableGestureTap) {
        UITapGestureRecognizer *tap = [self firstEnabledSingleTapRecognizerOnView:candidate.targetView];
        if (tap != nil) {
            NSString *detail = nil;
            BOOL ok = [self safelyInvokeTapGestureRecognizer:tap detail:&detail];
            [self logMessage:@"Hit GestureView: class=%@ (textSource=%@) text='%@' frame=%@ result=%@ (%@)",
                             targetClass, sourceClass, candidate.matchedText, frameStr,
                             ok ? @"triggered(TapGesture)" : @"degraded(log-only)",
                             detail ?: @""];
            return ok;
        }
    }

    [self logMessage:@"Hit candidate skipped: class=%@ text='%@' frame=%@ result=no-actionable-handler",
                     targetClass, candidate.matchedText, frameStr];
    return NO;
}

- (BOOL)safelyInvokeTapGestureRecognizer:(UITapGestureRecognizer *)tap detail:(NSString **)outDetail {
    if (tap == nil || !tap.enabled || tap.view == nil || tap.view.window == nil) {
        if (outDetail) *outDetail = @"recognizer nil, disabled, or detached";
        return NO;
    }
    if (tap.state != UIGestureRecognizerStatePossible) {
        if (outDetail) *outDetail = @"recognizer not in Possible state";
        return NO;
    }

    @try {
        Ivar targetsIvar = class_getInstanceVariable([UIGestureRecognizer class], "_targets");
        if (targetsIvar == NULL) {
            if (outDetail) *outDetail = @"_targets ivar unavailable";
            return NO;
        }
        const char *targetsType = ivar_getTypeEncoding(targetsIvar);
        if (targetsType == NULL || targetsType[0] != '@') {
            if (outDetail) *outDetail = @"_targets ivar type mismatch";
            return NO;
        }

        id rawTargets = object_getIvar(tap, targetsIvar);
        if (![rawTargets isKindOfClass:[NSArray class]]) {
            if (outDetail) *outDetail = @"_targets is not NSArray";
            return NO;
        }

        NSArray *targetsSnapshot = [(NSArray *)rawTargets copy];
        if (targetsSnapshot.count == 0) {
            if (outDetail) *outDetail = @"_targets empty";
            return NO;
        }

        NSUInteger invokedCount = 0;
        NSMutableArray<NSString *> *invokedDescriptions = [NSMutableArray array];

        for (id container in targetsSnapshot) {
            if (container == nil) {
                continue;
            }
            Class containerClass = object_getClass(container);
            Ivar targetIvar = class_getInstanceVariable(containerClass, "_target");
            Ivar actionIvar = class_getInstanceVariable(containerClass, "_action");
            if (targetIvar == NULL || actionIvar == NULL) {
                continue;
            }

            const char *targetType = ivar_getTypeEncoding(targetIvar);
            const char *actionType = ivar_getTypeEncoding(actionIvar);
            if (targetType == NULL || targetType[0] != '@' ||
                actionType == NULL || actionType[0] != ':') {
                continue;
            }

            id target = nil;
            @try {
                target = [container valueForKey:@"_target"];
            } @catch (NSException *ignored) {
                (void)ignored;
                target = object_getIvar(container, targetIvar);
            }
            ptrdiff_t actionOffset = ivar_getOffset(actionIvar);
            if (target == nil || actionOffset <= 0) {
                continue;
            }

            SEL action = *(const SEL *)((const uint8_t *)(__bridge const void *)container + actionOffset);
            if (action == NULL || ![target respondsToSelector:action]) {
                continue;
            }

            NSMethodSignature *sig = [target methodSignatureForSelector:action];
            if (sig == nil || (sig.numberOfArguments != 2 && sig.numberOfArguments != 3)) {
                continue;
            }
            if (sig.numberOfArguments == 3) {
                const char *argType = [sig getArgumentTypeAtIndex:2];
                if (argType == NULL || argType[0] != '@') {
                    continue;
                }
            }

            NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:sig];
            [invocation setTarget:target];
            [invocation setSelector:action];
            if (sig.numberOfArguments == 3) {
                __unsafe_unretained id senderArg = tap;
                [invocation setArgument:&senderArg atIndex:2];
            }
            [invocation retainArguments];
            [invocation invoke];

            invokedCount += 1;
            [invokedDescriptions addObject:[NSString stringWithFormat:@"%@.%@",
                                            NSStringFromClass([target class]),
                                            NSStringFromSelector(action)]];
        }

        if (invokedCount > 0) {
            if (outDetail) {
                *outDetail = [invokedDescriptions componentsJoinedByString:@", "];
            }
            return YES;
        }

        if (outDetail) *outDetail = @"no safe target-action pair found";
        return NO;
    } @catch (NSException *exception) {
        if (outDetail) {
            *outDetail = [NSString stringWithFormat:@"exception: %@", exception.reason ?: @"unknown"];
        }
        return NO;
    }
}

@end

#pragma mark - Dynamic Library Entry Point

__attribute__((constructor))
static void AutoSkipMVPInitialize(void) {
    // Strictly avoid touching UIKit views/windows/UIApplication instance here.
    // Only register NSNotificationCenter observers for safe main-thread activation.
    @autoreleasepool {
        [[AutoSkipEngine sharedEngine] registerLifecycleObservers];
    }
}
