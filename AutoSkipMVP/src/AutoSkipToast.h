//
//  AutoSkipToast.h
//  AutoSkipMVP v0.3
//
//  Minimalist, non-blocking top floating capsule toast for L2/L3 interception feedback.
//  Pure Objective-C + ARC, zero third-party dependencies.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AutoSkipToast : NSObject

+ (instancetype)sharedToast;

/// Thread-safe class check: returns YES if the given window is an AutoSkipToast overlay window.
+ (BOOL)isToastWindow:(nullable UIWindow *)window;

/// Main-thread-only check: returns YES if the given view belongs to AutoSkipToast.
+ (BOOL)isToastView:(nullable UIView *)view;

/// Updates whether toast display is enabled (from effective AutoSkipConfig).
/// When disabled, immediately dismisses any visible toast and clears pending events.
/// Safe to call from any thread.
- (void)setToastEnabled:(BOOL)enabled;

/// Records an L2 mute event for the current display cycle and shows or updates the capsule if enabled.
/// Safe to call from any thread.
- (void)recordL2Mute;

/// Records an L3 skip hit for the current display cycle and shows or updates the capsule if enabled.
/// Safe to call from any thread.
- (void)recordL3SkipInScene:(nullable UIWindowScene *)preferredScene;

/// Flushes any pending toast queued before a foreground UIWindowScene became active.
/// Safe to call from any thread.
- (void)presentPendingIfPossibleInScene:(nullable UIWindowScene *)preferredScene;

/// Dismisses the toast if it is currently owned by the specified scene (or unconditionally if scene is nil).
/// Safe to call from any thread.
- (void)handleSceneDidLeaveForeground:(nullable UIWindowScene *)scene;

/// Dismisses any visible toast immediately and resets the current cycle counters (e.g. on app background).
/// Safe to call from any thread.
- (void)resetCycleAndDismissImmediately;

@end

NS_ASSUME_NONNULL_END
