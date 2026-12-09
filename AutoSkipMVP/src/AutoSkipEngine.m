//
//  AutoSkipEngine.m
//  AutoSkipMVP v0.3
//
//  Universal in-process iOS splash ad auto-skip dynamic library.
//  L2 commercial ad SDK safe mute + L3 fast view-hierarchy auto-skip
//  + L2 log dedup aggregation + sanitized report.txt + safe unknown *Splash* probe.
//  Pure Objective-C + ARC, zero third-party dependencies.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <ctype.h>
#include <float.h>
#include <stdlib.h>
#include <string.h>
#import "AutoSkipSDKBlocker.h"
#import "AutoSkipToast.h"

static NSString *const kAutoSkipVersion = @"v0.3";
static NSString *const kAutoSkipLogPrefix = @"[AutoSkip]";
static NSString *const kAutoSkipDirName = @"AutoSkip";
static NSString *const kAutoSkipRulesFileName = @"rules.json";
static NSString *const kAutoSkipLogFileName = @"autoskip.log";
static NSString *const kAutoSkipReportFileName = @"report.txt";
static const NSUInteger kAutoSkipMaxLogBytes = 256 * 1024; // 256 KB
static const NSUInteger kAutoSkipMaxViewDepth = 48;
static const NSInteger kAutoSkipMaxAncestorHops = 3;
static const NSTimeInterval kAutoSkipWindowVisibleThrottleSeconds = 0.03; // 30 ms
static const NSTimeInterval kAutoSkipLogDedupWindowSeconds = 3.0;
static const NSUInteger kAutoSkipMaxLogDedupBuckets = 32;
static const NSUInteger kAutoSkipMaxUnknownSplashCandidates = 15;
static const NSUInteger kAutoSkipMaxRawSplashScan = 64;
static const NSTimeInterval kAutoSkipProbeMinRescanSeconds = 2.0;
static const void * const kAutoSkipLogQueueKey = &kAutoSkipLogQueueKey;

static NSString *AutoSkipSanitizeReportField(NSString * _Nullable raw, NSUInteger maxLen) {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) {
        return @"none";
    }
    NSString *s = [raw stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) {
        return @"none";
    }
    if ([s hasPrefix:@"/"] ||
        [s rangeOfString:@"/var/" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [s rangeOfString:@"/Containers/" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [s rangeOfString:@"/Users/" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [s rangeOfString:@"/private/" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        return @"[redacted-path]";
    }
    if (maxLen > 0 && s.length > maxLen) {
        s = [[s substringToIndex:maxLen] stringByAppendingString:@"..."];
    }
    return s;
}

static BOOL AutoSkipContainsASCIICaseInsensitive(const char *haystack, const char *needle) {
    if (haystack == NULL || needle == NULL || *needle == '\0') {
        return NO;
    }
    size_t needleLen = strlen(needle);
    for (const char *p = haystack; *p != '\0'; p++) {
        size_t i = 0;
        while (i < needleLen && p[i] != '\0' &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == needleLen) {
            return YES;
        }
    }
    return NO;
}

static const char *AutoSkipPathBasename(const char *path) {
    if (path == NULL) {
        return "";
    }
    const char *slash = strrchr(path, '/');
    return (slash != NULL) ? (slash + 1) : path;
}

static BOOL AutoSkipShouldSkipImagePath(const char *path) {
    if (path == NULL || path[0] == '\0') {
        return YES;
    }
    if (strncmp(path, "/System/", 8) == 0 ||
        strncmp(path, "/usr/lib/", 9) == 0 ||
        strncmp(path, "/Developer/", 11) == 0 ||
        strncmp(path, "/Library/Developer/", 19) == 0) {
        return YES;
    }
    const char *base = AutoSkipPathBasename(path);
    if (strcmp(base, "AutoSkipMVP.dylib") == 0 ||
        strcmp(base, "FixSiriCrash.dylib") == 0) {
        return YES;
    }
    return NO;
}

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
@property (nonatomic, assign) BOOL showToast;
@property (nonatomic, copy) NSArray<NSString *> *disabledBundleIDs;
@property (nonatomic, copy) NSArray<NSString *> *exactTexts;
@property (nonatomic, copy) NSArray<NSString *> *regexPatterns;
@property (nonatomic, copy) NSArray<NSString *> *excludeTexts;
@property (nonatomic, copy) NSArray<NSRegularExpression *> *compiledRegexes;
@property (nonatomic, copy) NSString *sourceDescription;
@property (nonatomic, copy) NSString *sanitizedSourceLabel;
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
    cfg.showToast = YES;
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
    cfg.sanitizedSourceLabel = @"built-in defaults";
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

#pragma mark - Log Aggregation Bucket

@interface AutoSkipLogBucket : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *firstMessage;
@property (nonatomic, assign) NSTimeInterval firstUptime;
@property (nonatomic, assign) NSTimeInterval lastUptime;
@property (nonatomic, assign) NSUInteger suppressedCount;
@end

@implementation AutoSkipLogBucket
@end

#pragma mark - Engine

@interface AutoSkipEngine : NSObject
@property (atomic, strong) AutoSkipConfig *config;
@property (nonatomic, strong) dispatch_queue_t logQueue;
@property (nonatomic, strong) dispatch_queue_t probeQueue;
@property (nonatomic, strong) NSDateFormatter *logDateFormatter;
@property (atomic, copy) NSString *autoSkipDirPath;
@property (atomic, copy) NSString *rulesFilePath;
@property (atomic, copy) NSString *logFilePath;
@property (atomic, copy) NSString *reportFilePath;
@property (nonatomic, strong) NSDate *loadedRulesModDate;
@property (nonatomic, assign) BOOL initialRulesLoaded;
@property (nonatomic, assign) BOOL loggedSDKDetectionSummary;
@property (atomic, assign) unsigned int lastProbedImageCount;
@property (nonatomic, assign) NSTimeInterval lastProbeScheduleUptime;
@property (nonatomic, assign) BOOL probeInFlight;
@property (nonatomic, strong) NSTimer *scanTimer;
@property (nonatomic, assign) NSTimeInterval scanDeadlineUptime;
@property (nonatomic, assign) NSTimeInterval lastTriggerUptime;
@property (nonatomic, assign) NSTimeInterval lastActivationUptime;
@property (nonatomic, assign) NSTimeInterval lastWindowVisibleScanUptime;
@property (nonatomic, assign) BOOL isScanningNow;
@property (atomic, assign) BOOL windowScanPending;
@property (nonatomic, assign) NSUInteger scanTickCount;
@property (nonatomic, assign) BOOL lifecycleRegistered;
// Owned exclusively by logQueue:
@property (nonatomic, strong) NSMutableDictionary<NSString *, AutoSkipLogBucket *> *dedupBuckets;
@property (nonatomic, assign) NSUInteger dedupSweepGeneration;
@property (nonatomic, assign) NSUInteger l2MutedCount;
@property (nonatomic, assign) NSUInteger l3HitCount;
@property (nonatomic, copy) NSString *lastL3HitSummary;
@property (nonatomic, copy) NSString *unknownSplashProbeStatus;
@property (nonatomic, copy) NSArray<NSString *> *unknownSplashCandidates;
@property (nonatomic, assign) BOOL reportWriteScheduled;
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
        dispatch_queue_set_specific(_logQueue, kAutoSkipLogQueueKey, (void *)1, NULL);
        dispatch_queue_attr_t probeAttr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        _probeQueue = dispatch_queue_create("com.autoskip.mvp.probe", probeAttr);
        _logDateFormatter = [[NSDateFormatter alloc] init];
        _logDateFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        _logDateFormatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        _lastTriggerUptime = -1000.0;
        _lastActivationUptime = -1000.0;
        _lastWindowVisibleScanUptime = -1000.0;
        _lastProbeScheduleUptime = -1000.0;
        _dedupBuckets = [NSMutableDictionary dictionary];
        _lastL3HitSummary = @"none";
        _unknownSplashProbeStatus = @"pending";
        _unknownSplashCandidates = @[];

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
        } eventHandler:^(NSString *eventKind, NSString *hookKey, NSString *detail, BOOL muted) {
            AutoSkipEngine *strongSelf = weakSelf;
            if (strongSelf != nil) {
                [strongSelf handleSDKBlockerEventKind:eventKind hookKey:hookKey detail:detail muted:muted];
            } else {
                NSLog(@"%@ L2 %@ (%@): %@", kAutoSkipLogPrefix, eventKind, hookKey, detail);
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
        [nc addObserver:self
               selector:@selector(handleSceneDidLeaveForegroundNotification:)
                   name:UISceneDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleSceneDidLeaveForegroundNotification:)
                   name:UISceneDidDisconnectNotification
                 object:nil];
    }
    [nc addObserver:self
           selector:@selector(handleAppDidEnterBackgroundNotification:)
               name:UIApplicationDidEnterBackgroundNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleAppWillTerminateNotification:)
               name:UIApplicationWillTerminateNotification
             object:nil];
}

- (void)handleAppDidEnterBackgroundNotification:(NSNotification *)note {
    (void)note;
    [[AutoSkipToast sharedToast] resetCycleAndDismissImmediately];
    void (^checkpointWork)(void) = ^{
        if (self.logQueue == nil) {
            return;
        }
        UIApplication *app = UIApplication.sharedApplication;
        __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
        bgTask = [app beginBackgroundTaskWithName:@"AutoSkipFlush" expirationHandler:^{
            UIBackgroundTaskIdentifier expired = bgTask;
            bgTask = UIBackgroundTaskInvalid;
            if (expired != UIBackgroundTaskInvalid) {
                [app endBackgroundTask:expired];
            }
        }];

        dispatch_async(self.logQueue, ^{
            NSTimeInterval nowMono = NSProcessInfo.processInfo.systemUptime;
            NSDate *nowDate = [NSDate date];
            [self flushExpiredDedupBucketsOnLogQueueForceAll:YES nowMono:nowMono atDate:nowDate];
            [self writeReportNowOnLogQueueAtDate:nowDate];

            dispatch_async(dispatch_get_main_queue(), ^{
                UIBackgroundTaskIdentifier done = bgTask;
                bgTask = UIBackgroundTaskInvalid;
                if (done != UIBackgroundTaskInvalid) {
                    [app endBackgroundTask:done];
                }
            });
        });
    };

    if ([NSThread isMainThread]) {
        checkpointWork();
    } else {
        dispatch_async(dispatch_get_main_queue(), checkpointWork);
    }
}

- (void)handleAppWillTerminateNotification:(NSNotification *)note {
    (void)note;
    if (self.logQueue == nil) {
        return;
    }
    void (^flushBlock)(void) = ^{
        NSTimeInterval nowMono = NSProcessInfo.processInfo.systemUptime;
        NSDate *nowDate = [NSDate date];
        [self flushExpiredDedupBucketsOnLogQueueForceAll:YES nowMono:nowMono atDate:nowDate];
        [self writeReportNowOnLogQueueAtDate:nowDate];
    };
    if (dispatch_get_specific(kAutoSkipLogQueueKey) != NULL) {
        flushBlock();
    } else {
        dispatch_sync(self.logQueue, flushBlock);
    }
}

- (void)handleSceneDidLeaveForegroundNotification:(NSNotification *)note {
    UIWindowScene *scene = [note.object isKindOfClass:[UIWindowScene class]] ? (UIWindowScene *)note.object : nil;
    [[AutoSkipToast sharedToast] handleSceneDidLeaveForeground:scene];
}

- (void)handleAppLifecycleNotification:(NSNotification *)note {
    NSString *name = note.name ?: @"unknown";
    UIWindowScene *scene = [note.object isKindOfClass:[UIWindowScene class]] ? (UIWindowScene *)note.object : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self onMainThreadActivationWithReason:name scene:scene];
    });
}

- (void)handleWindowDidBecomeVisibleNotification:(NSNotification *)note {
    if ([note.object isKindOfClass:[UIWindow class]] &&
        [AutoSkipToast isToastWindow:(UIWindow *)note.object]) {
        return;
    }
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

- (void)onMainThreadActivationWithReason:(NSString *)reason scene:(nullable UIWindowScene *)scene {
    @synchronized (self) {
        [self ensureStoragePaths];
        [self loadOrReloadRulesIfNeeded];
    }

    // Re-scan in case any ad SDK framework was dynamically loaded after constructor.
    AutoSkipSDKBlocker *blocker = [AutoSkipSDKBlocker sharedBlocker];
    NSUInteger prevHookCount = [blocker hookedMethodDescriptions].count;
    [blocker installHooksIfNeeded];
    if ([blocker hookedMethodDescriptions].count != prevHookCount) {
        [self scheduleReportWriteAsync];
    }
    [self logSDKDetectionSummaryIfNeeded];
    [self scheduleUnknownSplashProbeIfNeeded];
    [self flushExpiredDedupAsync];
    [self syncToastEnabledFromCurrentConfig];
    [[AutoSkipToast sharedToast] presentPendingIfPossibleInScene:scene];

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
    [self scheduleReportWriteAsync];
}

#pragma mark - Unknown *Splash* Runtime Probe (Safe Names-Only Scan)

- (void)scheduleUnknownSplashProbeIfNeeded {
    if (self.probeQueue == nil || self.probeInFlight) {
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.lastProbedImageCount > 0 && (now - self.lastProbeScheduleUptime) < kAutoSkipProbeMinRescanSeconds) {
        return;
    }

    self.probeInFlight = YES;
    self.lastProbeScheduleUptime = now;

    __weak typeof(self) weakSelf = self;
    NSTimeInterval delay = (self.lastProbedImageCount == 0) ? 0.35 : 0.15;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), self.probeQueue, ^{
        AutoSkipEngine *strongSelf = weakSelf;
        if (strongSelf != nil) {
            [strongSelf executeUnknownSplashProbeOnProbeQueue];
            dispatch_async(dispatch_get_main_queue(), ^{
                strongSelf.probeInFlight = NO;
            });
        }
    });
}

- (void)executeUnknownSplashProbeOnProbeQueue {
    unsigned int imageCount = 0;
    const char **images = objc_copyImageNames(&imageCount);
    if (images == NULL || imageCount == 0) {
        if (images != NULL) {
            free((void *)images);
        }
        if (self.lastProbedImageCount == 0) {
            [self updateUnknownSplashProbeResults:@[] attemptedImages:0 successfulImages:0 truncated:NO];
        }
        return;
    }

    if (imageCount == self.lastProbedImageCount) {
        free((void *)images);
        return;
    }
    self.lastProbedImageCount = imageCount;

    NSSet<NSString *> *knownL2Set = [NSSet setWithArray:[AutoSkipSDKBlocker knownSDKClassNames]];
    NSString *bundlePath = NSBundle.mainBundle.bundlePath;
    const char *bundlePathC = bundlePath.UTF8String;
    size_t bundlePathLen = (bundlePathC != NULL) ? strlen(bundlePathC) : 0;

    NSMutableArray<NSString *> *bundleImages = [NSMutableArray array];
    NSMutableArray<NSString *> *otherImages = [NSMutableArray array];
    for (unsigned int i = 0; i < imageCount; i++) {
        const char *imgPath = images[i];
        if (AutoSkipShouldSkipImagePath(imgPath)) {
            continue;
        }
        NSString *imgStr = [NSString stringWithUTF8String:imgPath];
        if (imgStr.length == 0) {
            continue;
        }
        if (bundlePathLen > 0 && strncmp(imgPath, bundlePathC, bundlePathLen) == 0) {
            [bundleImages addObject:imgStr];
        } else {
            [otherImages addObject:imgStr];
        }
    }
    free((void *)images);

    NSMutableArray<NSString *> *orderedImages = [NSMutableArray arrayWithCapacity:bundleImages.count + otherImages.count];
    [orderedImages addObjectsFromArray:bundleImages];
    [orderedImages addObjectsFromArray:otherImages];

    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<NSString *> *priorityMatches = [NSMutableArray array];
    NSMutableArray<NSString *> *otherMatches = [NSMutableArray array];
    NSUInteger attemptedImages = 0;
    NSUInteger successfulImages = 0;
    BOOL truncated = NO;

    for (NSString *imgPathStr in orderedImages) {
        if (seen.count >= kAutoSkipMaxRawSplashScan) {
            truncated = YES;
            break;
        }
        const char *imgPath = imgPathStr.UTF8String;
        if (imgPath == NULL) {
            continue;
        }
        attemptedImages += 1;

        unsigned int clsCount = 0;
        const char **classNames = objc_copyClassNamesForImage(imgPath, &clsCount);
        if (classNames == NULL) {
            continue;
        }
        successfulImages += 1;

        for (unsigned int c = 0; c < clsCount; c++) {
            const char *clsName = classNames[c];
            if (clsName == NULL || !AutoSkipContainsASCIICaseInsensitive(clsName, "splash")) {
                continue;
            }
            NSString *name = AutoSkipSanitizeReportField([NSString stringWithUTF8String:clsName], 96);
            if (name.length == 0 ||
                [name isEqualToString:@"none"] ||
                [name isEqualToString:@"[redacted-path]"] ||
                [knownL2Set containsObject:name] ||
                [name hasPrefix:@"AutoSkip"] ||
                [seen containsObject:name]) {
                continue;
            }
            [seen addObject:name];
            if (AutoSkipContainsASCIICaseInsensitive(clsName, "adsplash") ||
                AutoSkipContainsASCIICaseInsensitive(clsName, "splashad")) {
                [priorityMatches addObject:name];
            } else {
                [otherMatches addObject:name];
            }
            if (seen.count >= kAutoSkipMaxRawSplashScan) {
                truncated = YES;
                break;
            }
        }
        free((void *)classNames);
    }

    if ((priorityMatches.count + otherMatches.count) > kAutoSkipMaxUnknownSplashCandidates) {
        truncated = YES;
    }

    NSMutableArray<NSString *> *finalCandidates = [NSMutableArray arrayWithCapacity:kAutoSkipMaxUnknownSplashCandidates];
    for (NSString *name in priorityMatches) {
        if (finalCandidates.count >= kAutoSkipMaxUnknownSplashCandidates) break;
        [finalCandidates addObject:name];
    }
    for (NSString *name in otherMatches) {
        if (finalCandidates.count >= kAutoSkipMaxUnknownSplashCandidates) break;
        [finalCandidates addObject:name];
    }

    [self updateUnknownSplashProbeResults:[finalCandidates copy]
                          attemptedImages:attemptedImages
                         successfulImages:successfulImages
                                truncated:truncated];
}

- (void)updateUnknownSplashProbeResults:(NSArray<NSString *> *)candidates
                        attemptedImages:(NSUInteger)attemptedImages
                       successfulImages:(NSUInteger)successfulImages
                              truncated:(BOOL)truncated {
    if (self.logQueue == nil) {
        return;
    }
    NSString *status = [NSString stringWithFormat:@"images=%lu/%lu, found=%lu%s",
                        (unsigned long)successfulImages,
                        (unsigned long)attemptedImages,
                        (unsigned long)candidates.count,
                        truncated ? " (truncated)" : ""];
    NSString *joined = candidates.count > 0 ? [candidates componentsJoinedByString:@", "] : @"none";
    NSDate *nowDate = [NSDate date];

    dispatch_async(self.logQueue, ^{
        self.unknownSplashProbeStatus = status;
        self.unknownSplashCandidates = candidates;
        NSString *msg = [NSString stringWithFormat:@"Unknown *Splash* probe (%@): [%@]", status, joined];
        [self emitFormattedBodyOnLogQueue:msg atDate:nowDate];
        [self writeReportNowOnLogQueueAtDate:nowDate];
    });
}

#pragma mark - Storage, Deduplicated Logging & Sanitized Report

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
    self.reportFilePath = [dir stringByAppendingPathComponent:kAutoSkipReportFileName];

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

    NSDate *nowDate = [NSDate date];
    if (self.logQueue == nil) {
        NSLog(@"%@ %@", kAutoSkipLogPrefix, body);
        return;
    }

    dispatch_async(self.logQueue, ^{
        [self emitFormattedBodyOnLogQueue:body atDate:nowDate];
    });
}

- (void)emitFormattedBodyOnLogQueue:(NSString *)body atDate:(NSDate *)date {
    NSLog(@"%@ %@", kAutoSkipLogPrefix, body);
    NSString *logPath = self.logFilePath;
    if (logPath.length == 0) {
        return;
    }
    NSString *timestamp = [self.logDateFormatter stringFromDate:date];
    NSString *line = [NSString stringWithFormat:@"%@ %@ %@\n", timestamp, kAutoSkipLogPrefix, body];
    [self appendLogLine:line toPath:logPath];
}

- (void)handleSDKBlockerEventKind:(NSString *)eventKind
                          hookKey:(NSString *)hookKey
                           detail:(NSString *)detail
                            muted:(BOOL)muted {
    NSDate *nowDate = [NSDate date];
    if (self.logQueue == nil) {
        NSLog(@"%@ L2 %@ (%@): %@", kAutoSkipLogPrefix, eventKind, hookKey, detail);
        return;
    }

    NSString *safeKind = eventKind ?: @"event";
    NSString *safeHook = hookKey ?: @"unknown";
    NSString *safeDetail = detail ?: @"";
    NSString *dedupKey = [NSString stringWithFormat:@"%@|%@|%@", safeKind, safeHook, safeDetail];
    NSString *message = [NSString stringWithFormat:@"L2 %@ (%@): %@", safeKind, safeHook, safeDetail];

    if (muted) {
        [[AutoSkipToast sharedToast] recordL2Mute];
    }

    dispatch_async(self.logQueue, ^{
        NSTimeInterval nowMono = NSProcessInfo.processInfo.systemUptime;
        if (muted) {
            self.l2MutedCount += 1;
        }
        [self flushExpiredDedupBucketsOnLogQueueForceAll:NO nowMono:nowMono atDate:nowDate];

        AutoSkipLogBucket *existing = self.dedupBuckets[dedupKey];
        if (existing != nil) {
            existing.suppressedCount += 1;
            existing.lastUptime = nowMono;
        } else {
            if (self.dedupBuckets.count >= kAutoSkipMaxLogDedupBuckets) {
                [self flushOldestDedupBucketOnLogQueueAtDate:nowDate];
            }
            [self emitFormattedBodyOnLogQueue:message atDate:nowDate];

            AutoSkipLogBucket *bucket = [[AutoSkipLogBucket alloc] init];
            bucket.key = dedupKey;
            bucket.firstMessage = message;
            bucket.firstUptime = nowMono;
            bucket.lastUptime = nowMono;
            bucket.suppressedCount = 0;
            self.dedupBuckets[dedupKey] = bucket;

            [self armDedupSweepTimerOnLogQueueNowMono:nowMono];
        }
        [self scheduleReportWriteOnLogQueue];
    });
}

- (void)armDedupSweepTimerOnLogQueueNowMono:(NSTimeInterval)nowMono {
    if (self.dedupBuckets.count == 0) {
        return;
    }
    NSTimeInterval earliestExpiry = DBL_MAX;
    for (AutoSkipLogBucket *bucket in self.dedupBuckets.allValues) {
        NSTimeInterval expiry = bucket.firstUptime + kAutoSkipLogDedupWindowSeconds;
        if (expiry < earliestExpiry) {
            earliestExpiry = expiry;
        }
    }
    NSTimeInterval waitSeconds = MAX(0.05, (earliestExpiry - nowMono) + 0.05);

    self.dedupSweepGeneration += 1;
    NSUInteger gen = self.dedupSweepGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitSeconds * NSEC_PER_SEC)), self.logQueue, ^{
        AutoSkipEngine *strongSelf = weakSelf;
        if (strongSelf == nil || gen != strongSelf.dedupSweepGeneration) {
            return;
        }
        NSTimeInterval sweepMono = NSProcessInfo.processInfo.systemUptime;
        [strongSelf flushExpiredDedupBucketsOnLogQueueForceAll:NO
                                                       nowMono:sweepMono
                                                        atDate:[NSDate date]];
        if (strongSelf.dedupBuckets.count > 0) {
            [strongSelf armDedupSweepTimerOnLogQueueNowMono:sweepMono];
        }
    });
}

- (void)flushExpiredDedupAsync {
    if (self.logQueue == nil) {
        return;
    }
    NSDate *nowDate = [NSDate date];
    dispatch_async(self.logQueue, ^{
        NSTimeInterval nowMono = NSProcessInfo.processInfo.systemUptime;
        [self flushExpiredDedupBucketsOnLogQueueForceAll:NO nowMono:nowMono atDate:nowDate];
        if (self.dedupBuckets.count > 0) {
            [self armDedupSweepTimerOnLogQueueNowMono:nowMono];
        }
    });
}

- (void)flushOldestDedupBucketOnLogQueueAtDate:(NSDate *)nowDate {
    AutoSkipLogBucket *oldest = nil;
    for (AutoSkipLogBucket *bucket in self.dedupBuckets.allValues) {
        if (oldest == nil || bucket.firstUptime < oldest.firstUptime) {
            oldest = bucket;
        }
    }
    if (oldest != nil) {
        [self emitBucketSummaryIfNeededOnLogQueue:oldest atDate:nowDate];
        [self.dedupBuckets removeObjectForKey:oldest.key];
    }
}

- (void)flushExpiredDedupBucketsOnLogQueueForceAll:(BOOL)forceAll
                                           nowMono:(NSTimeInterval)nowMono
                                            atDate:(NSDate *)nowDate {
    if (self.dedupBuckets.count == 0) {
        return;
    }
    NSArray<NSString *> *keys = [self.dedupBuckets.allKeys copy];
    for (NSString *key in keys) {
        AutoSkipLogBucket *bucket = self.dedupBuckets[key];
        if (bucket == nil) {
            continue;
        }
        if (forceAll || (nowMono - bucket.firstUptime) >= kAutoSkipLogDedupWindowSeconds) {
            [self emitBucketSummaryIfNeededOnLogQueue:bucket atDate:nowDate];
            [self.dedupBuckets removeObjectForKey:key];
        }
    }
    if (self.dedupBuckets.count == 0) {
        self.dedupSweepGeneration += 1;
    }
}

- (void)emitBucketSummaryIfNeededOnLogQueue:(AutoSkipLogBucket *)bucket atDate:(NSDate *)nowDate {
    if (bucket.suppressedCount == 0) {
        return;
    }
    NSTimeInterval elapsed = MAX(0.0, bucket.lastUptime - bucket.firstUptime);
    NSString *summary = [NSString stringWithFormat:@"%@ (folded x%lu repeats in %.2fs)",
                         bucket.firstMessage,
                         (unsigned long)bucket.suppressedCount,
                         elapsed];
    [self emitFormattedBodyOnLogQueue:summary atDate:nowDate];
}

- (void)recordL3HitSummary:(NSString *)summary {
    if (self.logQueue == nil) {
        return;
    }
    NSDate *nowDate = [NSDate date];
    NSString *clean = AutoSkipSanitizeReportField(summary, 160);
    dispatch_async(self.logQueue, ^{
        self.l3HitCount += 1;
        self.lastL3HitSummary = clean.length > 0 ? clean : @"triggered";
        [self writeReportNowOnLogQueueAtDate:nowDate];
    });
}

- (void)scheduleReportWriteAsync {
    if (self.logQueue == nil) {
        return;
    }
    dispatch_async(self.logQueue, ^{
        [self scheduleReportWriteOnLogQueue];
    });
}

- (void)scheduleReportWriteOnLogQueue {
    if (self.reportWriteScheduled) {
        return;
    }
    self.reportWriteScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), self.logQueue, ^{
        AutoSkipEngine *strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        strongSelf.reportWriteScheduled = NO;
        [strongSelf writeReportNowOnLogQueueAtDate:[NSDate date]];
    });
}

- (void)writeReportNowOnLogQueueAtDate:(NSDate *)date {
    NSString *reportPath = self.reportFilePath;
    if (reportPath.length == 0) {
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [reportPath stringByDeletingLastPathComponent];
    if (dir.length > 0 && ![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }

    AutoSkipConfig *cfg = self.config;
    NSString *bundleID = AutoSkipSanitizeReportField(NSBundle.mainBundle.bundleIdentifier ?: @"unknown.bundle", 96);
    NSString *appVersion = AutoSkipSanitizeReportField([NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?", 48);
    NSString *osVersion = AutoSkipSanitizeReportField(NSProcessInfo.processInfo.operatingSystemVersionString ?: @"?", 64);
    NSString *timestamp = [self.logDateFormatter stringFromDate:date];

    AutoSkipSDKBlocker *blocker = [AutoSkipSDKBlocker sharedBlocker];
    NSArray<NSString *> *detected = [blocker detectedSDKClasses];
    NSArray<NSString *> *hooked = [blocker hookedMethodDescriptions];
    NSString *detectedStr = AutoSkipSanitizeReportField(detected.count > 0 ? [detected componentsJoinedByString:@", "] : @"none", 256);
    NSString *hookedStr = AutoSkipSanitizeReportField(hooked.count > 0 ? [hooked componentsJoinedByString:@", "] : @"none", 256);
    NSString *candidatesStr = AutoSkipSanitizeReportField(self.unknownSplashCandidates.count > 0
        ? [self.unknownSplashCandidates componentsJoinedByString:@", "]
        : @"none", 320);
    NSString *lastHitStr = AutoSkipSanitizeReportField(self.lastL3HitSummary ?: @"none", 160);
    NSString *probeStatusStr = AutoSkipSanitizeReportField(self.unknownSplashProbeStatus ?: @"pending", 96);

    // Strictly sanitized 12-line diagnostic report (never includes sandbox UUID paths, matched UI text, or user data).
    NSArray<NSString *> *lines = @[
        [NSString stringWithFormat:@"AutoSkipMVP Diagnostic Report (%@)", kAutoSkipVersion],
        [NSString stringWithFormat:@"Updated: %@", timestamp],
        [NSString stringWithFormat:@"Bundle: %@ (%@)", bundleID, appVersion],
        [NSString stringWithFormat:@"iOS: %@", osVersion],
        [NSString stringWithFormat:@"Config: %@ | enabled=%d sdkBlocker=%d gestureTap=%d showToast=%d",
         cfg.sanitizedSourceLabel ?: @"built-in defaults", cfg.enabled, cfg.enableSDKBlocker, cfg.enableGestureTap, cfg.showToast],
        [NSString stringWithFormat:@"L2 Detected: %@", detectedStr],
        [NSString stringWithFormat:@"L2 Hooked (%lu): %@", (unsigned long)hooked.count, hookedStr],
        [NSString stringWithFormat:@"L2 Muted Total: %lu", (unsigned long)self.l2MutedCount],
        [NSString stringWithFormat:@"L3 Hits Total: %lu", (unsigned long)self.l3HitCount],
        [NSString stringWithFormat:@"L3 Last Hit: %@", lastHitStr],
        [NSString stringWithFormat:@"Unknown Splash Probe: %@", probeStatusStr],
        [NSString stringWithFormat:@"Unknown Splash Candidates: %@", candidatesStr]
    ];
    NSString *content = [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    NSData *data = [content dataUsingEncoding:NSUTF8StringEncoding];
    if (data != nil) {
        NSError *writeErr = nil;
        if (![data writeToFile:reportPath options:NSDataWritingAtomic error:&writeErr]) {
            NSLog(@"%@ Report write failed: %@", kAutoSkipLogPrefix, writeErr.localizedDescription ?: @"unknown");
        }
    }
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
        [self logMessage:@"Initialized %@ in bundle='%@' version='%@' os='%@'",
                         kAutoSkipVersion, bundleID, appVersion, NSProcessInfo.processInfo.operatingSystemVersionString];
        [self scheduleReportWriteAsync];
    }

    if (self.rulesFilePath.length == 0) {
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:self.rulesFilePath]) {
        if (self.loadedRulesModDate != nil || ![self.config.sourceDescription isEqualToString:@"built-in defaults"]) {
            self.loadedRulesModDate = nil;
            self.config = [AutoSkipConfig defaultConfig];
            [self syncToastEnabledFromCurrentConfig];
            [self logMessage:@"rules.json removed; reverted to built-in defaults"];
            [self scheduleReportWriteAsync];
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
        [self syncToastEnabledFromCurrentConfig];
        [self logMessage:@"Failed to read rules.json (%@); falling back to built-in defaults",
                         readErr.localizedDescription ?: @"unknown error"];
        [self scheduleReportWriteAsync];
        return;
    }

    NSError *jsonErr = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        self.loadedRulesModDate = modDate;
        self.config = [AutoSkipConfig defaultConfig];
        [self syncToastEnabledFromCurrentConfig];
        [self logMessage:@"Invalid rules.json (%@); falling back to built-in defaults",
                         jsonErr.localizedDescription ?: @"root must be JSON object"];
        [self scheduleReportWriteAsync];
        return;
    }

    NSDictionary *dict = (NSDictionary *)parsed;
    AutoSkipConfig *merged = [AutoSkipConfig defaultConfig];
    merged.sourceDescription = self.rulesFilePath;
    merged.sanitizedSourceLabel = @"Documents/AutoSkip/rules.json";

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
    if ([dict[@"showToast"] isKindOfClass:[NSNumber class]]) {
        merged.showToast = [dict[@"showToast"] boolValue];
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
    [self syncToastEnabledFromCurrentConfig];

    [self logMessage:@"Loaded rules.json (enabled=%d, scan=%.2fs/%.2fs, cooldown=%.2fs, maxSize=%.0fx%.0f, gestureTap=%d, sdkBlocker=%d, showToast=%d, exact=%lu, regex=%lu)",
                     merged.enabled,
                     merged.scanDuration,
                     merged.scanInterval,
                     merged.cooldownSeconds,
                     (double)merged.maxWidth,
                     (double)merged.maxHeight,
                     merged.enableGestureTap,
                     merged.enableSDKBlocker,
                     merged.showToast,
                     (unsigned long)merged.exactTexts.count,
                     (unsigned long)merged.compiledRegexes.count];
    for (NSString *warn in warnings) {
        [self logMessage:@"Rule warning: %@", warn];
    }
    [self scheduleReportWriteAsync];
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

- (void)syncToastEnabledFromCurrentConfig {
    AutoSkipConfig *cfg = self.config;
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"unknown.bundle";
    BOOL enabled = (cfg.enabled && cfg.showToast && ![self isBundleDisabled:bundleID]);
    [[AutoSkipToast sharedToast] setToastEnabled:enabled];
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
        if ([AutoSkipToast isToastWindow:win]) {
            continue;
        }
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
    if ([AutoSkipToast isToastView:view]) {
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
    UIWindowScene *candidateScene = candidate.window.windowScene;

    if (candidate.isUIControl && [candidate.targetView isKindOfClass:[UIControl class]]) {
        UIControl *control = (UIControl *)candidate.targetView;
        @try {
            [control sendActionsForControlEvents:UIControlEventTouchUpInside];
            [self logMessage:@"Hit UIControl: class=%@ (textSource=%@) text='%@' frame=%@ result=triggered(TouchUpInside)",
                             targetClass, sourceClass, candidate.matchedText, frameStr];
            [self recordL3HitSummary:[NSString stringWithFormat:@"UIControl(%@) frame=%@ triggered(TouchUpInside)",
                                      targetClass, frameStr]];
            [[AutoSkipToast sharedToast] recordL3SkipInScene:candidateScene];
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
            if (ok) {
                [self recordL3HitSummary:[NSString stringWithFormat:@"GestureView(%@) frame=%@ triggered(TapGesture)",
                                          targetClass, frameStr]];
                [[AutoSkipToast sharedToast] recordL3SkipInScene:candidateScene];
            }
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
