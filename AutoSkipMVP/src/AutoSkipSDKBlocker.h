//
//  AutoSkipSDKBlocker.h
//  AutoSkipMVP v0.3
//
//  L2 commercial splash ad SDK safe mute layer.
//  Pure Objective-C + ARC, zero third-party dependencies.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef BOOL (^AutoSkipSDKBlockerActiveCheck)(void);
typedef void (^AutoSkipSDKBlockerLogger)(NSString *message);
typedef void (^AutoSkipSDKBlockerEventHandler)(NSString *eventKind,
                                                NSString *hookKey,
                                                NSString *detail,
                                                BOOL muted);

@interface AutoSkipSDKBlocker : NSObject

+ (instancetype)sharedBlocker;

/// Returns all known commercial splash ad SDK class names targeted by L2.
+ (NSArray<NSString *> *)knownSDKClassNames;

/// Configure runtime active check and logger callback. Safe to call before installHooksIfNeeded.
- (void)configureWithActiveCheck:(AutoSkipSDKBlockerActiveCheck)activeCheck
                          logger:(AutoSkipSDKBlockerLogger)logger;

/// Configure runtime active check, plain logger callback, and structured L2 event handler.
- (void)configureWithActiveCheck:(AutoSkipSDKBlockerActiveCheck)activeCheck
                          logger:(AutoSkipSDKBlockerLogger)logger
                    eventHandler:(nullable AutoSkipSDKBlockerEventHandler)eventHandler;

/// Idempotently scans loaded ObjC classes for known commercial splash ad SDKs and installs safe hooks.
/// Uses pure objc/runtime APIs without touching UIKit views or UIApplication instances.
- (void)installHooksIfNeeded;

/// Returns the list of detected splash ad SDK class names in the current process.
- (NSArray<NSString *> *)detectedSDKClasses;

/// Returns the list of hooked "Class.selector" descriptions.
- (NSArray<NSString *> *)hookedMethodDescriptions;

@end

NS_ASSUME_NONNULL_END
