//
//  AutoSkipSDKBlocker.m
//  AutoSkipMVP v0.3
//
//  L2 commercial splash ad SDK safe mute layer.
//  Dynamically detects loaded splash ad SDK classes and safely short-circuits
//  load/show calls ONLY when a valid delegate fail/close callback is confirmed.
//  Otherwise passes through to the original IMP so L3 view-scanning handles it.
//

#import "AutoSkipSDKBlocker.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>
#include <string.h>

static NSString *const kAutoSkipSDKErrorDomain = @"com.autoskip.mvp.sdkblocker";
static const NSInteger kAutoSkipSDKErrorCode = -1001;

typedef NS_ENUM(NSInteger, AutoSkipDelegateCallbackKind) {
    AutoSkipDelegateCallbackKindAdAndError = 1,    // -(void)cb:(id)ad error:(NSError *)err
    AutoSkipDelegateCallbackKindAdOnly = 2,        // -(void)cb:(id)ad
    AutoSkipDelegateCallbackKindAdAndInt = 3,      // -(void)cb:(id)ad code:(NSInteger)code
    AutoSkipDelegateCallbackKindIntOnly = 4        // -(void)cb:(NSInteger)code
};

typedef struct {
    const char *selectorName;
    AutoSkipDelegateCallbackKind kind;
    NSInteger intArgValue;
} AutoSkipCallbackSpec;

typedef struct {
    const char *sdkName;
    const char *className;
    const char * const *delegateGetters;
    const char * const *loadShowSelectors;
    const AutoSkipCallbackSpec *callbacks;
    size_t callbackCount;
} AutoSkipSDKSpec;

#pragma mark - SDK Specifications

static const char * const kDefaultDelegateGetters[] = { "delegate", NULL };
static const char * const kKSDelegateGetters[] = { "delegate", "splashDelegate", NULL };

// 1. Pangle / CSJ (穿山甲)
static const char * const kCSJSplashAdSelectors[] = {
    "loadAdData",
    "showSplashViewInRootViewController:",
    NULL
};
static const AutoSkipCallbackSpec kCSJSplashAdCallbacks[] = {
    { "splashAdLoadFail:error:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "splashAdRenderFail:error:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "splashAd:didFailWithError:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "splashAdDidClose:closeType:", AutoSkipDelegateCallbackKindAdAndInt, 1 },
    { "splashAdDidClose:", AutoSkipDelegateCallbackKindAdOnly, 0 }
};

static const char * const kBUSplashAdViewSelectors[] = {
    "loadAdData",
    NULL
};
static const AutoSkipCallbackSpec kBUSplashAdViewCallbacks[] = {
    { "splashAd:didFailWithError:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "splashAdDidClose:", AutoSkipDelegateCallbackKindAdOnly, 0 }
};

// 2. Baidu MobAd (百青藤)
static const char * const kBaiduSplashSelectors[] = {
    "load",
    "loadAndDisplayUsingContainerView:",
    "showInContainerView:",
    NULL
};
static const AutoSkipCallbackSpec kBaiduSplashCallbacks[] = {
    { "splashlFailPresentScreen:withError:", AutoSkipDelegateCallbackKindAdAndInt, 1 },
    { "splashDidDismissScreen:", AutoSkipDelegateCallbackKindAdOnly, 0 },
    { "splashDidFailed:", AutoSkipDelegateCallbackKindIntOnly, 1 }
};

// 3. Meishu (美数)
static const char * const kMSSplashSelectors[] = {
    "loadAd:",
    "loadAndShowSplashAdWithWindow:",
    "loadAndShowSplashAd:",
    "showSplashAdInWindow:",
    "showInWindow:",
    NULL
};
static const AutoSkipCallbackSpec kMSSplashCallbacks[] = {
    { "msSplashError:withError:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "msSplashAdFailToLoad:error:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "msSplashClosed:", AutoSkipDelegateCallbackKindAdOnly, 0 },
    { "msSplashAdClosed:", AutoSkipDelegateCallbackKindAdOnly, 0 }
};

// 4. GDT / Tencent (优量汇)
static const char * const kGDTSplashSelectors[] = {
    "loadAd",
    "loadFullScreenAd",
    "loadAdAndShowInWindow:",
    "loadAdAndShowInWindow:withBottomView:",
    "loadAdAndShowInWindow:withBottomView:skipView:",
    "showAdInWindow:withBottomView:skipView:",
    "showFullScreenAdInWindow:withLogoImage:skipView:",
    NULL
};
static const AutoSkipCallbackSpec kGDTSplashCallbacks[] = {
    { "splashAdFailToPresent:withError:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "splashAdClosed:", AutoSkipDelegateCallbackKindAdOnly, 0 }
};

// 5. Kuaishou (快手)
static const char * const kKSSplashViewSelectors[] = {
    "loadAdData",
    "showInView:",
    NULL
};
static const char * const kKSSplashManagerSelectors[] = {
    "loadSplash",
    NULL
};
static const AutoSkipCallbackSpec kKSSplashCallbacks[] = {
    { "ksad_splashAd:didFailWithError:", AutoSkipDelegateCallbackKindAdAndError, 0 },
    { "ksad_splashAdDidClose:", AutoSkipDelegateCallbackKindAdOnly, 0 },
    { "ksad_splashAdDidAutoDismiss:", AutoSkipDelegateCallbackKindAdOnly, 0 },
    { "ksad_splashAdDidClickSkip:", AutoSkipDelegateCallbackKindAdOnly, 0 }
};

static const AutoSkipSDKSpec kSDKSpecs[] = {
    {
        "CSJ", "BUSplashAd", kDefaultDelegateGetters, kCSJSplashAdSelectors,
        kCSJSplashAdCallbacks, sizeof(kCSJSplashAdCallbacks) / sizeof(kCSJSplashAdCallbacks[0])
    },
    {
        "CSJ", "CSJSplashAd", kDefaultDelegateGetters, kCSJSplashAdSelectors,
        kCSJSplashAdCallbacks, sizeof(kCSJSplashAdCallbacks) / sizeof(kCSJSplashAdCallbacks[0])
    },
    {
        "CSJ", "BUSplashAdView", kDefaultDelegateGetters, kBUSplashAdViewSelectors,
        kBUSplashAdViewCallbacks, sizeof(kBUSplashAdViewCallbacks) / sizeof(kBUSplashAdViewCallbacks[0])
    },
    {
        "Baidu", "BaiduMobAdSplash", kDefaultDelegateGetters, kBaiduSplashSelectors,
        kBaiduSplashCallbacks, sizeof(kBaiduSplashCallbacks) / sizeof(kBaiduSplashCallbacks[0])
    },
    {
        "Meishu", "MSSplashAd", kDefaultDelegateGetters, kMSSplashSelectors,
        kMSSplashCallbacks, sizeof(kMSSplashCallbacks) / sizeof(kMSSplashCallbacks[0])
    },
    {
        "Meishu", "MSSplashScreenView", kDefaultDelegateGetters, kMSSplashSelectors,
        kMSSplashCallbacks, sizeof(kMSSplashCallbacks) / sizeof(kMSSplashCallbacks[0])
    },
    {
        "GDT", "GDTSplashAd", kDefaultDelegateGetters, kGDTSplashSelectors,
        kGDTSplashCallbacks, sizeof(kGDTSplashCallbacks) / sizeof(kGDTSplashCallbacks[0])
    },
    {
        "Kuaishou", "KSSplashAdView", kKSDelegateGetters, kKSSplashViewSelectors,
        kKSSplashCallbacks, sizeof(kKSSplashCallbacks) / sizeof(kKSSplashCallbacks[0])
    },
    {
        "Kuaishou", "KSAdSplashManager", kKSDelegateGetters, kKSSplashManagerSelectors,
        kKSSplashCallbacks, sizeof(kKSSplashCallbacks) / sizeof(kKSSplashCallbacks[0])
    }
};

static const size_t kSDKSpecCount = sizeof(kSDKSpecs) / sizeof(kSDKSpecs[0]);

#pragma mark - Type Encoding Helpers

static BOOL AutoSkipIsObjectTypeEncoding(const char *enc) {
    if (enc == NULL) return NO;
    // Skip qualifiers such as 'r' (const), 'n' (in), 'N' (inout), 'o' (out), 'O' (bycopy), 'R' (byref), 'V' (oneway)
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' || *enc == 'O' || *enc == 'R' || *enc == 'V') {
        enc++;
    }
    return (*enc == '@');
}

static BOOL AutoSkipIsIntegerTypeEncoding(const char *enc) {
    if (enc == NULL) return NO;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' || *enc == 'O' || *enc == 'R' || *enc == 'V') {
        enc++;
    }
    switch (*enc) {
        case 'c': case 'i': case 's': case 'l': case 'q':
        case 'C': case 'I': case 'S': case 'L': case 'Q':
            return YES;
        default:
            return NO;
    }
}

static BOOL AutoSkipIsVoidTypeEncoding(const char *enc) {
    if (enc == NULL) return NO;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' || *enc == 'O' || *enc == 'R' || *enc == 'V') {
        enc++;
    }
    return (*enc == 'v');
}

static Method _Nullable AutoSkipFindMethodWithoutResolve(Class cls, SEL sel, BOOL *outDirectOnClass) {
    if (outDirectOnClass != NULL) {
        *outDirectOnClass = NO;
    }
    Class current = cls;
    while (current != Nil) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(current, &count);
        if (methods != NULL) {
            for (unsigned int i = 0; i < count; i++) {
                if (method_getName(methods[i]) == sel) {
                    Method found = methods[i];
                    free(methods);
                    if (outDirectOnClass != NULL) {
                        *outDirectOnClass = (current == cls);
                    }
                    return found;
                }
            }
            free(methods);
        }
        current = class_getSuperclass(current);
    }
    return NULL;
}

#pragma mark - Blocker Implementation

@interface AutoSkipSDKBlocker ()
@property (nonatomic, copy, nullable) AutoSkipSDKBlockerActiveCheck activeCheck;
@property (nonatomic, copy, nullable) AutoSkipSDKBlockerLogger logger;
@property (nonatomic, copy, nullable) AutoSkipSDKBlockerEventHandler eventHandler;
@property (nonatomic, strong) NSMutableArray<NSString *> *detectedClassesMutable;
@property (nonatomic, strong) NSMutableArray<NSString *> *hookedMethodsMutable;
@property (nonatomic, strong) NSMutableSet<NSString *> *hookedKeySet;
@property (nonatomic, strong) NSMutableSet<NSValue *> *installedIMPSet;
@end

@implementation AutoSkipSDKBlocker

+ (NSArray<NSString *> *)knownSDKClassNames {
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:kSDKSpecCount];
    for (size_t i = 0; i < kSDKSpecCount; i++) {
        NSString *clsName = [NSString stringWithUTF8String:kSDKSpecs[i].className];
        if (clsName != nil && ![names containsObject:clsName]) {
            [names addObject:clsName];
        }
    }
    return [names copy];
}

+ (instancetype)sharedBlocker {
    static AutoSkipSDKBlocker *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AutoSkipSDKBlocker alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _detectedClassesMutable = [NSMutableArray array];
        _hookedMethodsMutable = [NSMutableArray array];
        _hookedKeySet = [NSMutableSet set];
        _installedIMPSet = [NSMutableSet set];
    }
    return self;
}

- (void)configureWithActiveCheck:(AutoSkipSDKBlockerActiveCheck)activeCheck
                          logger:(AutoSkipSDKBlockerLogger)logger {
    [self configureWithActiveCheck:activeCheck logger:logger eventHandler:nil];
}

- (void)configureWithActiveCheck:(AutoSkipSDKBlockerActiveCheck)activeCheck
                          logger:(AutoSkipSDKBlockerLogger)logger
                    eventHandler:(nullable AutoSkipSDKBlockerEventHandler)eventHandler {
    @synchronized (self) {
        self.activeCheck = activeCheck;
        self.logger = logger;
        self.eventHandler = eventHandler;
    }
}

- (void)emitEventKind:(NSString *)eventKind
              hookKey:(NSString *)hookKey
               detail:(NSString *)detail
                muted:(BOOL)muted {
    AutoSkipSDKBlockerEventHandler handlerCopy = nil;
    @synchronized (self) {
        handlerCopy = self.eventHandler;
    }
    if (handlerCopy != nil) {
        handlerCopy(eventKind, hookKey, detail, muted);
        return;
    }
    [self emitLog:@"L2 %@ (%@): %@", eventKind, hookKey, detail];
}

- (void)emitLog:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    AutoSkipSDKBlockerLogger loggerCopy = nil;
    @synchronized (self) {
        loggerCopy = self.logger;
    }
    if (loggerCopy != nil) {
        loggerCopy(msg);
    } else {
        NSLog(@"[AutoSkip] %@", msg);
    }
}

- (BOOL)isBlockerActive {
    AutoSkipSDKBlockerActiveCheck checkCopy = nil;
    @synchronized (self) {
        checkCopy = self.activeCheck;
    }
    if (checkCopy != nil) {
        return checkCopy();
    }
    return YES;
}

- (NSArray<NSString *> *)detectedSDKClasses {
    @synchronized (self) {
        return [self.detectedClassesMutable copy];
    }
}

- (NSArray<NSString *> *)hookedMethodDescriptions {
    @synchronized (self) {
        return [self.hookedMethodsMutable copy];
    }
}

#pragma mark - Runtime Detection & Safe Method Hooking

- (void)installHooksIfNeeded {
    @synchronized (self) {
        for (size_t i = 0; i < kSDKSpecCount; i++) {
            const AutoSkipSDKSpec *spec = &kSDKSpecs[i];
            Class cls = objc_lookUpClass(spec->className);
            if (cls == Nil) {
                continue;
            }

            NSString *classNameStr = [NSString stringWithUTF8String:spec->className];
            if (![self.detectedClassesMutable containsObject:classNameStr]) {
                [self.detectedClassesMutable addObject:classNameStr];
            }

            for (size_t s = 0; spec->loadShowSelectors[s] != NULL; s++) {
                const char *selName = spec->loadShowSelectors[s];
                SEL sel = sel_registerName(selName);
                NSString *hookKey = [NSString stringWithFormat:@"%s.%s", spec->className, selName];
                if ([self.hookedKeySet containsObject:hookKey]) {
                    continue;
                }

                BOOL isDirectMethod = NO;
                Method method = AutoSkipFindMethodWithoutResolve(cls, sel, &isDirectMethod);
                if (method == NULL) {
                    continue;
                }

                if ([self installSafeHookOnClass:cls selector:sel method:method isDirectMethod:isDirectMethod spec:spec hookKey:hookKey]) {
                    [self.hookedKeySet addObject:hookKey];
                    [self.hookedMethodsMutable addObject:hookKey];
                }
            }
        }
    }
}

- (BOOL)installSafeHookOnClass:(Class)cls
                      selector:(SEL)sel
                        method:(Method)method
                isDirectMethod:(BOOL)isDirectMethod
                          spec:(const AutoSkipSDKSpec *)spec
                       hookKey:(NSString *)hookKey {
    char *retType = method_copyReturnType(method);
    BOOL isVoid = AutoSkipIsVoidTypeEncoding(retType);
    free(retType);
    if (!isVoid) {
        return NO;
    }

    unsigned int argCount = method_getNumberOfArguments(method);
    if (argCount < 2 || argCount > 5) {
        return NO;
    }

    for (unsigned int idx = 2; idx < argCount; idx++) {
        char *argType = method_copyArgumentType(method, idx);
        BOOL isObj = AutoSkipIsObjectTypeEncoding(argType);
        free(argType);
        if (!isObj) {
            return NO;
        }
    }

    const char *typeEncoding = method_getTypeEncoding(method);
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || typeEncoding == NULL) {
        return NO;
    }
    if ([self.installedIMPSet containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return NO;
    }

    __weak typeof(self) weakSelf = self;
    IMP newIMP = NULL;

    if (argCount == 2) {
        typedef void (*OrigFn0)(id, SEL);
        id block = ^(id targetObj) {
            AutoSkipSDKBlocker *strongSelf = weakSelf;
            if (strongSelf != nil && [strongSelf tryMuteAdObject:targetObj spec:spec hookKey:hookKey]) {
                return;
            }
            ((OrigFn0)origIMP)(targetObj, sel);
        };
        newIMP = imp_implementationWithBlock(block);
    } else if (argCount == 3) {
        typedef void (*OrigFn1)(id, SEL, id);
        id block = ^(id targetObj, id arg1) {
            AutoSkipSDKBlocker *strongSelf = weakSelf;
            if (strongSelf != nil && [strongSelf tryMuteAdObject:targetObj spec:spec hookKey:hookKey]) {
                return;
            }
            ((OrigFn1)origIMP)(targetObj, sel, arg1);
        };
        newIMP = imp_implementationWithBlock(block);
    } else if (argCount == 4) {
        typedef void (*OrigFn2)(id, SEL, id, id);
        id block = ^(id targetObj, id arg1, id arg2) {
            AutoSkipSDKBlocker *strongSelf = weakSelf;
            if (strongSelf != nil && [strongSelf tryMuteAdObject:targetObj spec:spec hookKey:hookKey]) {
                return;
            }
            ((OrigFn2)origIMP)(targetObj, sel, arg1, arg2);
        };
        newIMP = imp_implementationWithBlock(block);
    } else if (argCount == 5) {
        typedef void (*OrigFn3)(id, SEL, id, id, id);
        id block = ^(id targetObj, id arg1, id arg2, id arg3) {
            AutoSkipSDKBlocker *strongSelf = weakSelf;
            if (strongSelf != nil && [strongSelf tryMuteAdObject:targetObj spec:spec hookKey:hookKey]) {
                return;
            }
            ((OrigFn3)origIMP)(targetObj, sel, arg1, arg2, arg3);
        };
        newIMP = imp_implementationWithBlock(block);
    }

    if (newIMP == NULL) {
        return NO;
    }

    // Only replace in place when the method is declared directly on cls;
    // for inherited methods, add a subclass override without mutating the superclass.
    if (isDirectMethod) {
        method_setImplementation(method, newIMP);
    } else if (!class_addMethod(cls, sel, newIMP, typeEncoding)) {
        imp_removeBlock(newIMP);
        return NO;
    }
    [self.installedIMPSet addObject:[NSValue valueWithPointer:(void *)newIMP]];
    return YES;
}

#pragma mark - Safe Delegate Resolution & Asynchronous Fail/Close Dispatch

- (nullable id)safelyFetchDelegateFromObject:(id)adObject spec:(const AutoSkipSDKSpec *)spec {
    if (adObject == nil || spec == NULL || spec->delegateGetters == NULL) {
        return nil;
    }
    @try {
        for (size_t i = 0; spec->delegateGetters[i] != NULL; i++) {
            SEL getter = sel_registerName(spec->delegateGetters[i]);
            if (![adObject respondsToSelector:getter]) {
                continue;
            }
            NSMethodSignature *sig = [adObject methodSignatureForSelector:getter];
            if (sig == nil || sig.numberOfArguments != 2 || !AutoSkipIsObjectTypeEncoding(sig.methodReturnType)) {
                continue;
            }
            id delegateObj = ((id (*)(id, SEL))objc_msgSend)(adObject, getter);
            if (delegateObj != nil) {
                return delegateObj;
            }
        }
    } @catch (NSException *exception) {
        [self emitLog:@"L2 delegate lookup exception on %@: %@",
                      NSStringFromClass([adObject class]), exception.reason ?: @"unknown"];
    }
    return nil;
}

- (BOOL)tryMuteAdObject:(id)adObject
                   spec:(const AutoSkipSDKSpec *)spec
                hookKey:(NSString *)hookKey {
    if (adObject == nil || spec == NULL) {
        return NO;
    }
    if (![self isBlockerActive]) {
        return NO;
    }

    id delegateObj = [self safelyFetchDelegateFromObject:adObject spec:spec];
    if (delegateObj == nil) {
        [self emitEventKind:@"pass-through"
                    hookKey:hookKey
                     detail:@"delegate is nil, delegating to original IMP + L3"
                      muted:NO];
        return NO;
    }

    const AutoSkipCallbackSpec *matchedSpec = NULL;
    SEL matchedSel = NULL;
    NSMethodSignature *matchedSig = nil;

    for (size_t i = 0; i < spec->callbackCount; i++) {
        const AutoSkipCallbackSpec *cb = &spec->callbacks[i];
        SEL cbSel = sel_registerName(cb->selectorName);
        if (![delegateObj respondsToSelector:cbSel]) {
            continue;
        }
        NSMethodSignature *sig = [delegateObj methodSignatureForSelector:cbSel];
        if (sig == nil) {
            continue;
        }

        BOOL sigOK = NO;
        switch (cb->kind) {
            case AutoSkipDelegateCallbackKindAdAndError:
                sigOK = (sig.numberOfArguments == 4 &&
                         AutoSkipIsObjectTypeEncoding([sig getArgumentTypeAtIndex:2]) &&
                         AutoSkipIsObjectTypeEncoding([sig getArgumentTypeAtIndex:3]));
                break;
            case AutoSkipDelegateCallbackKindAdOnly:
                sigOK = (sig.numberOfArguments == 3 &&
                         AutoSkipIsObjectTypeEncoding([sig getArgumentTypeAtIndex:2]));
                break;
            case AutoSkipDelegateCallbackKindAdAndInt:
                sigOK = (sig.numberOfArguments == 4 &&
                         AutoSkipIsObjectTypeEncoding([sig getArgumentTypeAtIndex:2]) &&
                         AutoSkipIsIntegerTypeEncoding([sig getArgumentTypeAtIndex:3]));
                break;
            case AutoSkipDelegateCallbackKindIntOnly:
                sigOK = (sig.numberOfArguments == 3 &&
                         AutoSkipIsIntegerTypeEncoding([sig getArgumentTypeAtIndex:2]));
                break;
        }

        if (sigOK) {
            matchedSpec = cb;
            matchedSel = cbSel;
            matchedSig = sig;
            break;
        }
    }

    if (matchedSpec == NULL || matchedSel == NULL || matchedSig == nil) {
        [self emitEventKind:@"pass-through"
                    hookKey:hookKey
                     detail:[NSString stringWithFormat:@"delegate=%@ has no matched fail/close callback, falling back to original IMP + L3",
                             NSStringFromClass([delegateObj class]) ?: @"unknown"]
                      muted:NO];
        return NO;
    }

    NSString *delegateClassName = NSStringFromClass([delegateObj class]) ?: @"unknown";
    NSString *callbackName = NSStringFromSelector(matchedSel);
    AutoSkipDelegateCallbackKind kind = matchedSpec->kind;
    NSInteger intArgValue = matchedSpec->intArgValue;

    // Keep both adObject and delegateObj strongly retained across the single main-queue hop
    // so the host app is guaranteed to receive the fail/close callback and never hangs on splash.
    id retainedAd = adObject;
    id retainedDelegate = delegateObj;

    [self emitEventKind:@"muted"
                hookKey:hookKey
                 detail:[NSString stringWithFormat:@"scheduling async callback %@.%@", delegateClassName, callbackName]
                  muted:YES];

    dispatch_async(dispatch_get_main_queue(), ^{
        __attribute__((objc_precise_lifetime)) id strongDelegate = retainedDelegate;
        __attribute__((objc_precise_lifetime)) id strongAd = retainedAd;
        @try {
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:matchedSig];
            [inv setTarget:strongDelegate];
            [inv setSelector:matchedSel];

            if (kind == AutoSkipDelegateCallbackKindAdAndError) {
                __unsafe_unretained id argAd = strongAd;
                __attribute__((objc_precise_lifetime)) NSError *err =
                    [NSError errorWithDomain:kAutoSkipSDKErrorDomain
                                        code:kAutoSkipSDKErrorCode
                                    userInfo:@{NSLocalizedDescriptionKey: @"Splash ad muted by AutoSkipMVP L2"}];
                __unsafe_unretained id argErr = err;
                [inv setArgument:&argAd atIndex:2];
                [inv setArgument:&argErr atIndex:3];
                [inv retainArguments];
                [inv invoke];
            } else if (kind == AutoSkipDelegateCallbackKindAdOnly) {
                __unsafe_unretained id argAd = strongAd;
                [inv setArgument:&argAd atIndex:2];
                [inv retainArguments];
                [inv invoke];
            } else if (kind == AutoSkipDelegateCallbackKindAdAndInt) {
                __unsafe_unretained id argAd = strongAd;
                NSInteger codeVal = intArgValue;
                [inv setArgument:&argAd atIndex:2];
                [self setIntegerArgument:codeVal onInvocation:inv signature:matchedSig atIndex:3];
                [inv retainArguments];
                [inv invoke];
            } else if (kind == AutoSkipDelegateCallbackKindIntOnly) {
                NSInteger codeVal = intArgValue;
                [self setIntegerArgument:codeVal onInvocation:inv signature:matchedSig atIndex:2];
                [inv retainArguments];
                [inv invoke];
            }
        } @catch (NSException *exception) {
            [self emitLog:@"L2 callback exception (%@ -> %@.%@): %@",
                          hookKey, delegateClassName, callbackName, exception.reason ?: @"unknown"];
        }
    });

    return YES;
}

- (void)setIntegerArgument:(NSInteger)value
              onInvocation:(NSInvocation *)invocation
                 signature:(NSMethodSignature *)signature
                   atIndex:(NSUInteger)index {
    const char *enc = [signature getArgumentTypeAtIndex:index];
    while (enc != NULL && (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' || *enc == 'O' || *enc == 'R' || *enc == 'V')) {
        enc++;
    }
    if (enc == NULL) {
        return;
    }
    switch (*enc) {
        case 'c': { char v = (char)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'C': { unsigned char v = (unsigned char)value; [invocation setArgument:&v atIndex:index]; break; }
        case 's': { short v = (short)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'S': { unsigned short v = (unsigned short)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'i': { int v = (int)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'I': { unsigned int v = (unsigned int)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'l': { long v = (long)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'L': { unsigned long v = (unsigned long)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'q': { long long v = (long long)value; [invocation setArgument:&v atIndex:index]; break; }
        case 'Q': { unsigned long long v = (unsigned long long)value; [invocation setArgument:&v atIndex:index]; break; }
        default: { NSInteger v = value; [invocation setArgument:&v atIndex:index]; break; }
    }
}

@end
