//
//  FixSiriCrash.m
//  FixSiriCrash
//
//  Lightweight compatibility dylib to prevent Intents.framework entitlement crash
//  ("Use of the class <INPreferences> from an app requires the entitlement com.apple.developer.siri")
//  when running sideloaded apps (e.g. LiveContainer / SideStore with free Apple ID).
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <stdatomic.h>

typedef NS_ENUM(NSInteger, FixSiriEntitlementState) {
    FixSiriEntitlementStateUnknown = 0,
    FixSiriEntitlementStateMissing = 1,
    FixSiriEntitlementStatePresent = 2
};

// Matches INSiriAuthorizationStatusDenied = 2
static const NSInteger kFixSiriAuthorizationStatusDenied = 2;

static atomic_bool gFixSiriFallbackMode = false;
static atomic_int gFixSiriEntitlementState = FixSiriEntitlementStateUnknown;

static NSMutableSet<NSString *> *gFixSiriHookedKeys = nil;
static NSMutableSet<NSValue *> *gFixSiriInstalledIMPs = nil;
static NSMutableSet<NSString *> *gFixSiriLoggedOnceKeys = nil;
static id gFixSiriSyncToken = nil;

static IMP gOrigClassSiriAuthStatusIMP = NULL;
static IMP gOrigClassSharedPreferencesIMP = NULL;

#pragma mark - Safe Logging & State Helpers

static void FixSiriEnsureGlobals(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gFixSiriSyncToken = [[NSObject alloc] init];
        gFixSiriHookedKeys = [NSMutableSet set];
        gFixSiriInstalledIMPs = [NSMutableSet set];
        gFixSiriLoggedOnceKeys = [NSMutableSet set];
    });
}

static void FixSiriLogOnce(NSString *key, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void FixSiriLogOnce(NSString *key, NSString *format, ...) {
    FixSiriEnsureGlobals();
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    @synchronized (gFixSiriSyncToken) {
        if ([gFixSiriLoggedOnceKeys containsObject:key]) {
            return;
        }
        [gFixSiriLoggedOnceKeys addObject:key];
    }
    NSLog(@"[FixSiriCrash] %@", message);
}

static BOOL FixSiriIsFallbackMode(void) {
    return atomic_load(&gFixSiriFallbackMode) ? YES : NO;
}

static BOOL FixSiriIsEntitlementVerifiedPresent(void) {
    return (atomic_load(&gFixSiriEntitlementState) == FixSiriEntitlementStatePresent);
}

static void FixSiriEnterFallbackMode(NSString *reason) {
    BOOL wasActive = atomic_exchange(&gFixSiriFallbackMode, true) ? YES : NO;
    if (!wasActive) {
        NSLog(@"[FixSiriCrash] Activated safe Siri fallback mode: %@", reason);
    }
}

static FixSiriEntitlementState FixSiriDetectEntitlement(void) {
    typedef CFTypeRef (*SecTaskCreateFromSelfFn)(CFAllocatorRef allocator);
    typedef CFTypeRef (*SecTaskCopyValueForEntitlementFn)(CFTypeRef task, CFStringRef entitlement, CFErrorRef *error);

    SecTaskCreateFromSelfFn createFn = (SecTaskCreateFromSelfFn)dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
    SecTaskCopyValueForEntitlementFn copyValFn = (SecTaskCopyValueForEntitlementFn)dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    if (createFn == NULL || copyValFn == NULL) {
        return FixSiriEntitlementStateUnknown;
    }

    CFTypeRef task = createFn(kCFAllocatorDefault);
    if (task == NULL) {
        return FixSiriEntitlementStateUnknown;
    }

    CFErrorRef err = NULL;
    CFTypeRef val = copyValFn(task, CFSTR("com.apple.developer.siri"), &err);
    CFRelease(task);

    if (err != NULL) {
        CFRelease(err);
        if (val != NULL) {
            CFRelease(val);
        }
        return FixSiriEntitlementStateUnknown;
    }

    if (val == NULL) {
        return FixSiriEntitlementStateMissing;
    }

    FixSiriEntitlementState state = FixSiriEntitlementStateUnknown;
    if (CFGetTypeID(val) == CFBooleanGetTypeID()) {
        state = CFBooleanGetValue((CFBooleanRef)val) ? FixSiriEntitlementStatePresent : FixSiriEntitlementStateMissing;
    }
    CFRelease(val);
    return state;
}

#pragma mark - Safe Placeholder for +[INPreferences sharedPreferences]

@interface FixSiriSafePreferences : NSObject
+ (instancetype)sharedPlaceholder;
- (NSInteger)siriAuthorizationStatus;
- (NSInteger)_siriAuthorizationStatus;
- (void)requestSiriAuthorization:(void (^ _Nullable)(NSInteger status))handler;
- (nullable NSString *)siriLanguageCode;
@end

static void FixSiriDispatchAuthDenied(void (^ _Nullable handler)(NSInteger status)) {
    if (handler == nil) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            handler(kFixSiriAuthorizationStatusDenied);
        } @catch (NSException *exception) {
            NSLog(@"[FixSiriCrash] Exception inside host requestSiriAuthorization handler: %@ (%@)",
                  exception.name, exception.reason ?: @"unknown");
        }
    });
}

static void FixSiriDispatchDonateFallback(void (^ _Nullable completion)(NSError * _Nullable error)) {
    if (completion == nil) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSError *err = [NSError errorWithDomain:@"com.fixsiricrash.intents"
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: @"Siri entitlement unavailable (handled by FixSiriCrash)"}];
        @try {
            completion(err);
        } @catch (NSException *exception) {
            NSLog(@"[FixSiriCrash] Exception inside host donateInteractionWithCompletion handler: %@ (%@)",
                  exception.name, exception.reason ?: @"unknown");
        }
    });
}

@implementation FixSiriSafePreferences

+ (instancetype)sharedPlaceholder {
    static FixSiriSafePreferences *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[FixSiriSafePreferences alloc] init];
    });
    return instance;
}

- (NSInteger)siriAuthorizationStatus {
    return kFixSiriAuthorizationStatusDenied;
}

- (NSInteger)_siriAuthorizationStatus {
    return kFixSiriAuthorizationStatusDenied;
}

- (void)requestSiriAuthorization:(void (^ _Nullable)(NSInteger status))handler {
    FixSiriDispatchAuthDenied(handler);
}

- (nullable NSString *)siriLanguageCode {
    return nil;
}

- (BOOL)isKindOfClass:(Class)aClass {
    Class inPrefs = objc_lookUpClass("INPreferences");
    if (inPrefs != Nil && aClass == inPrefs) {
        return YES;
    }
    return [super isKindOfClass:aClass];
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)aSelector {
    NSMethodSignature *sig = [super methodSignatureForSelector:aSelector];
    if (sig != nil) {
        return sig;
    }
    return [NSMethodSignature signatureWithObjCTypes:"@@:"];
}

- (void)forwardInvocation:(NSInvocation *)anInvocation {
    FixSiriLogOnce([NSString stringWithFormat:@"placeholder.fwd.%@", NSStringFromSelector(anInvocation.selector)],
                   @"Ignored unrecognized selector on safe INPreferences placeholder: %@",
                   NSStringFromSelector(anInvocation.selector));
    id nilResult = nil;
    if (anInvocation.methodSignature.methodReturnLength >= sizeof(id)) {
        [anInvocation setReturnValue:&nilResult];
    }
}

@end

#pragma mark - Type Encoding & Safe Runtime Inspection

static const char *FixSiriSkipTypeQualifiers(const char *enc) {
    if (enc == NULL) {
        return NULL;
    }
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' || *enc == 'O' || *enc == 'R' || *enc == 'V') {
        enc++;
    }
    return enc;
}

static BOOL FixSiriIsObjectEncoding(const char *enc) {
    enc = FixSiriSkipTypeQualifiers(enc);
    return (enc != NULL && *enc == '@');
}

static BOOL FixSiriIsVoidEncoding(const char *enc) {
    enc = FixSiriSkipTypeQualifiers(enc);
    return (enc != NULL && *enc == 'v');
}

static BOOL FixSiriIsIntegerEncoding(const char *enc) {
    enc = FixSiriSkipTypeQualifiers(enc);
    if (enc == NULL) {
        return NO;
    }
    switch (*enc) {
        case 'c': case 'i': case 's': case 'l': case 'q':
        case 'C': case 'I': case 'S': case 'L': case 'Q':
            return YES;
        default:
            return NO;
    }
}

// Walks class_copyMethodList directly to avoid triggering +resolveClassMethod: / +resolveInstanceMethod:.
static Method _Nullable FixSiriFindMethodWithoutResolve(Class cls, SEL sel, BOOL * _Nullable outDirectOnClass) {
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

static BOOL FixSiriValidateMethod(Method method,
                                  BOOL expectVoid,
                                  BOOL expectIntegerReturn,
                                  BOOL expectObjectReturn,
                                  unsigned int expectedArgs,
                                  const BOOL *argIsInteger) {
    if (method == NULL) {
        return NO;
    }
    unsigned int argCount = method_getNumberOfArguments(method);
    if (argCount != expectedArgs) {
        return NO;
    }

    char *retType = method_copyReturnType(method);
    BOOL retOK = NO;
    if (expectVoid) {
        retOK = FixSiriIsVoidEncoding(retType);
    } else if (expectIntegerReturn) {
        retOK = FixSiriIsIntegerEncoding(retType);
    } else if (expectObjectReturn) {
        retOK = FixSiriIsObjectEncoding(retType);
    }
    free(retType);
    if (!retOK) {
        return NO;
    }

    for (unsigned int idx = 2; idx < expectedArgs; idx++) {
        char *argType = method_copyArgumentType(method, idx);
        BOOL ok = (argIsInteger != NULL && argIsInteger[idx - 2])
            ? FixSiriIsIntegerEncoding(argType)
            : FixSiriIsObjectEncoding(argType);
        free(argType);
        if (!ok) {
            return NO;
        }
    }
    return YES;
}

static BOOL FixSiriReplaceMethodIMP(Class targetClass,
                                    SEL sel,
                                    Method method,
                                    BOOL isDirectMethod,
                                    IMP newIMP,
                                    NSString *hookKey,
                                    NSMutableArray<NSString *> *hookedOut) {
    if (targetClass == Nil || sel == NULL || method == NULL || newIMP == NULL) {
        return NO;
    }
    const char *typeEncoding = method_getTypeEncoding(method);
    if (typeEncoding == NULL) {
        return NO;
    }

    if (isDirectMethod) {
        method_setImplementation(method, newIMP);
    } else if (!class_addMethod(targetClass, sel, newIMP, typeEncoding)) {
        return NO;
    }

    [gFixSiriHookedKeys addObject:hookKey];
    [gFixSiriInstalledIMPs addObject:[NSValue valueWithPointer:(void *)newIMP]];
    [hookedOut addObject:hookKey];
    return YES;
}

#pragma mark - Hook Builders

typedef NSInteger (*FixSiriOrigStatusFn)(id, SEL);
typedef id (*FixSiriOrigObjFn)(id, SEL);
typedef void (*FixSiriOrigVoidFn)(id, SEL);
typedef void (*FixSiriOrigBlockFn)(id, SEL, id);
typedef void (*FixSiriOrigVocabSetFn)(id, SEL, id, NSInteger);

static BOOL FixSiriShouldSkipOrigBecauseMissingEntitlement(SEL sel, NSString *hookKey) {
    if (!FixSiriIsFallbackMode()) {
        return NO;
    }
    FixSiriLogOnce([NSString stringWithFormat:@"fallback.%@", hookKey],
                   @"Intercepted %@ in safe fallback mode (sel=%s)",
                   hookKey, sel_getName(sel));
    return YES;
}

static void FixSiriInstallAuthStatusHook(Class targetClass,
                                        const char *selName,
                                        NSString *hookKey,
                                        BOOL isClassMethod,
                                        NSMutableArray<NSString *> *hookedOut) {
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName(selName);
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(targetClass, sel, &isDirect);
    if (!FixSiriValidateMethod(method, NO, YES, NO, 2, NULL)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }
    if (isClassMethod && strcmp(selName, "siriAuthorizationStatus") == 0) {
        gOrigClassSiriAuthStatusIMP = origIMP;
    }

    IMP newIMP = imp_implementationWithBlock(^NSInteger(id target) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            return kFixSiriAuthorizationStatusDenied;
        }
        @try {
            return ((FixSiriOrigStatusFn)origIMP)(target, sel);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
            return kFixSiriAuthorizationStatusDenied;
        }
    });

    FixSiriReplaceMethodIMP(targetClass, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallRequestAuthHook(Class targetClass,
                                         const char *selName,
                                         NSString *hookKey,
                                         BOOL isClassMethod,
                                         NSMutableArray<NSString *> *hookedOut) {
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName(selName);
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(targetClass, sel, &isDirect);
    const BOOL argTypes[1] = { NO };
    if (!FixSiriValidateMethod(method, YES, NO, NO, 3, argTypes)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }

    IMP newIMP = imp_implementationWithBlock(^(id target, void (^handler)(NSInteger status)) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            FixSiriDispatchAuthDenied(handler);
            return;
        }
        // Probe synchronously before calling requestSiriAuthorization: when entitlement status
        // is unknown, preventing async entitlement throws on internal Intents queues.
        if (!FixSiriIsEntitlementVerifiedPresent()) {
            Class inPrefs = objc_lookUpClass("INPreferences");
            if (inPrefs != Nil && gOrigClassSiriAuthStatusIMP != NULL) {
                @try {
                    (void)((FixSiriOrigStatusFn)gOrigClassSiriAuthStatusIMP)(inPrefs, sel_registerName("siriAuthorizationStatus"));
                } @catch (NSException *exception) {
                    FixSiriEnterFallbackMode([NSString stringWithFormat:@"pre-probe for %@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
                    FixSiriDispatchAuthDenied(handler);
                    return;
                }
            } else if (inPrefs != Nil && gOrigClassSharedPreferencesIMP != NULL) {
                @try {
                    (void)((FixSiriOrigObjFn)gOrigClassSharedPreferencesIMP)(inPrefs, sel_registerName("sharedPreferences"));
                } @catch (NSException *exception) {
                    FixSiriEnterFallbackMode([NSString stringWithFormat:@"pre-probe for %@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
                    FixSiriDispatchAuthDenied(handler);
                    return;
                }
            }
        }
        (void)isClassMethod;
        @try {
            ((FixSiriOrigBlockFn)origIMP)(target, sel, handler);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
            FixSiriDispatchAuthDenied(handler);
        }
    });

    FixSiriReplaceMethodIMP(targetClass, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallLanguageCodeHook(Class targetClass,
                                          const char *selName,
                                          NSString *hookKey,
                                          NSMutableArray<NSString *> *hookedOut) {
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName(selName);
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(targetClass, sel, &isDirect);
    if (!FixSiriValidateMethod(method, NO, NO, YES, 2, NULL)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }

    IMP newIMP = imp_implementationWithBlock(^id(id target) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            return nil;
        }
        @try {
            return ((FixSiriOrigObjFn)origIMP)(target, sel);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
            return nil;
        }
    });

    FixSiriReplaceMethodIMP(targetClass, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallSharedPreferencesHook(Class metaClass,
                                               NSMutableArray<NSString *> *hookedOut) {
    NSString *hookKey = @"+[INPreferences sharedPreferences]";
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName("sharedPreferences");
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(metaClass, sel, &isDirect);
    if (!FixSiriValidateMethod(method, NO, NO, YES, 2, NULL)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }
    gOrigClassSharedPreferencesIMP = origIMP;

    IMP newIMP = imp_implementationWithBlock(^id(id target) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            return [FixSiriSafePreferences sharedPlaceholder];
        }
        @try {
            id prefs = ((FixSiriOrigObjFn)origIMP)(target, sel);
            return prefs;
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
            return [FixSiriSafePreferences sharedPlaceholder];
        }
    });

    FixSiriReplaceMethodIMP(metaClass, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallSharedVocabularyHook(Class metaClass,
                                              NSMutableArray<NSString *> *hookedOut) {
    NSString *hookKey = @"+[INVocabulary sharedVocabulary]";
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName("sharedVocabulary");
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(metaClass, sel, &isDirect);
    if (!FixSiriValidateMethod(method, NO, NO, YES, 2, NULL)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }

    IMP newIMP = imp_implementationWithBlock(^id(id target) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            return nil;
        }
        @try {
            return ((FixSiriOrigObjFn)origIMP)(target, sel);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
            return nil;
        }
    });

    FixSiriReplaceMethodIMP(metaClass, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallVocabSetHook(Class cls,
                                      const char *selName,
                                      NSString *hookKey,
                                      NSMutableArray<NSString *> *hookedOut) {
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName(selName);
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(cls, sel, &isDirect);
    const BOOL argTypes[2] = { NO, YES };
    if (!FixSiriValidateMethod(method, YES, NO, NO, 4, argTypes)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }

    IMP newIMP = imp_implementationWithBlock(^(id target, id vocabulary, NSInteger vocabType) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            return;
        }
        @try {
            ((FixSiriOrigVocabSetFn)origIMP)(target, sel, vocabulary, vocabType);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
        }
    });

    FixSiriReplaceMethodIMP(cls, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallVoidNoArgHook(Class cls,
                                        const char *selName,
                                        NSString *hookKey,
                                        NSMutableArray<NSString *> *hookedOut) {
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName(selName);
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(cls, sel, &isDirect);
    if (!FixSiriValidateMethod(method, YES, NO, NO, 2, NULL)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }

    IMP newIMP = imp_implementationWithBlock(^(id target) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            return;
        }
        @try {
            ((FixSiriOrigVoidFn)origIMP)(target, sel);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
        }
    });

    FixSiriReplaceMethodIMP(cls, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

static void FixSiriInstallDonateInteractionHook(Class cls, NSMutableArray<NSString *> *hookedOut) {
    NSString *hookKey = @"-[INInteraction donateInteractionWithCompletion:]";
    if ([gFixSiriHookedKeys containsObject:hookKey]) {
        return;
    }
    SEL sel = sel_registerName("donateInteractionWithCompletion:");
    BOOL isDirect = NO;
    Method method = FixSiriFindMethodWithoutResolve(cls, sel, &isDirect);
    const BOOL argTypes[1] = { NO };
    if (!FixSiriValidateMethod(method, YES, NO, NO, 3, argTypes)) {
        return;
    }
    IMP origIMP = method_getImplementation(method);
    if (origIMP == NULL || [gFixSiriInstalledIMPs containsObject:[NSValue valueWithPointer:(void *)origIMP]]) {
        return;
    }

    IMP newIMP = imp_implementationWithBlock(^(id target, void (^completion)(NSError * _Nullable error)) {
        if (FixSiriShouldSkipOrigBecauseMissingEntitlement(sel, hookKey)) {
            FixSiriDispatchDonateFallback(completion);
            return;
        }
        @try {
            ((FixSiriOrigBlockFn)origIMP)(target, sel, completion);
        } @catch (NSException *exception) {
            FixSiriEnterFallbackMode([NSString stringWithFormat:@"%@ threw %@: %@", hookKey, exception.name, exception.reason ?: @"unknown"]);
            FixSiriDispatchDonateFallback(completion);
        }
    });

    FixSiriReplaceMethodIMP(cls, sel, method, isDirect, newIMP, hookKey, hookedOut);
}

#pragma mark - Installer & Constructor

static void FixSiriInstallAllHooks(NSString *triggerSource) {
    FixSiriEnsureGlobals();

    NSMutableArray<NSString *> *installedHooks = [NSMutableArray array];
    BOOL intentsLoadedByUs = NO;

    @synchronized (gFixSiriSyncToken) {
        Class inPrefs = objc_getClass("INPreferences");
        if (inPrefs == Nil) {
            void *handle = dlopen("/System/Library/Frameworks/Intents.framework/Intents", RTLD_LAZY);
            if (handle != NULL) {
                intentsLoadedByUs = YES;
                inPrefs = objc_getClass("INPreferences");
            } else {
                const char *dlErr = dlerror();
                NSLog(@"[FixSiriCrash] Intents.framework dlopen failed (%s): %s",
                      triggerSource.UTF8String, dlErr != NULL ? dlErr : "unknown");
            }
        }

        if (inPrefs != Nil) {
            Class inPrefsMeta = object_getClass(inPrefs);
            if (inPrefsMeta != Nil && class_isMetaClass(inPrefsMeta)) {
                FixSiriInstallAuthStatusHook(inPrefsMeta, "siriAuthorizationStatus", @"+[INPreferences siriAuthorizationStatus]", YES, installedHooks);
                FixSiriInstallRequestAuthHook(inPrefsMeta, "requestSiriAuthorization:", @"+[INPreferences requestSiriAuthorization:]", YES, installedHooks);
                FixSiriInstallLanguageCodeHook(inPrefsMeta, "siriLanguageCode", @"+[INPreferences siriLanguageCode]", installedHooks);
                FixSiriInstallSharedPreferencesHook(inPrefsMeta, installedHooks);
            }
            FixSiriInstallAuthStatusHook(inPrefs, "siriAuthorizationStatus", @"-[INPreferences siriAuthorizationStatus]", NO, installedHooks);
            FixSiriInstallAuthStatusHook(inPrefs, "_siriAuthorizationStatus", @"-[INPreferences _siriAuthorizationStatus]", NO, installedHooks);
            FixSiriInstallRequestAuthHook(inPrefs, "requestSiriAuthorization:", @"-[INPreferences requestSiriAuthorization:]", NO, installedHooks);
            FixSiriInstallLanguageCodeHook(inPrefs, "siriLanguageCode", @"-[INPreferences siriLanguageCode]", installedHooks);
        }

        Class inVocab = objc_getClass("INVocabulary");
        if (inVocab != Nil) {
            Class inVocabMeta = object_getClass(inVocab);
            if (inVocabMeta != Nil && class_isMetaClass(inVocabMeta)) {
                FixSiriInstallSharedVocabularyHook(inVocabMeta, installedHooks);
            }
            FixSiriInstallVocabSetHook(inVocab, "setVocabularyStrings:ofType:", @"-[INVocabulary setVocabularyStrings:ofType:]", installedHooks);
            FixSiriInstallVocabSetHook(inVocab, "setVocabulary:ofType:", @"-[INVocabulary setVocabulary:ofType:]", installedHooks);
            FixSiriInstallVoidNoArgHook(inVocab, "removeAllVocabularyStrings", @"-[INVocabulary removeAllVocabularyStrings]", installedHooks);
        }

        Class inInteraction = objc_getClass("INInteraction");
        if (inInteraction != Nil) {
            FixSiriInstallDonateInteractionHook(inInteraction, installedHooks);
        }
    }

    if (installedHooks.count > 0) {
        NSLog(@"[FixSiriCrash] Installed %lu hook(s) via %@ (dlopen=%d): [%@]",
              (unsigned long)installedHooks.count,
              triggerSource,
              intentsLoadedByUs ? 1 : 0,
              [installedHooks componentsJoinedByString:@", "]);
    }
}

__attribute__((constructor))
static void FixSiriCrashInit(void) {
    @autoreleasepool {
        NSBundle *mainBundle = [NSBundle mainBundle];
        NSString *bundleID = mainBundle.bundleIdentifier ?: @"(null)";
        NSString *processName = [NSProcessInfo processInfo].processName ?: @"(unknown)";
        NSString *osVersion = [NSProcessInfo processInfo].operatingSystemVersionString ?: @"(unknown)";

        FixSiriEntitlementState entState = FixSiriDetectEntitlement();
        atomic_store(&gFixSiriEntitlementState, entState);

        const char *entLabel = "unknown (will guard via @try/@catch)";
        if (entState == FixSiriEntitlementStateMissing) {
            atomic_store(&gFixSiriFallbackMode, true);
            entLabel = "missing -> safe fallback mode ON";
        } else if (entState == FixSiriEntitlementStatePresent) {
            entLabel = "present -> pass-through with @try/@catch guard";
        }

        NSLog(@"[FixSiriCrash] Initialized in bundle='%@' process='%@' os='%@' entitlement='%s'",
              bundleID, processName, osVersion, entLabel);

        FixSiriInstallAllHooks(@"constructor");

        // Backup observer in case Intents.framework is dynamically loaded later by a plugin/bundle.
        [[NSNotificationCenter defaultCenter] addObserverForName:NSBundleDidLoadNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
            NSBundle *loadedBundle = [note.object isKindOfClass:[NSBundle class]] ? (NSBundle *)note.object : nil;
            if (loadedBundle != nil && [loadedBundle.bundlePath containsString:@"Intents.framework"]) {
                FixSiriInstallAllHooks(@"NSBundleDidLoadNotification");
            }
        }];
    }
}
