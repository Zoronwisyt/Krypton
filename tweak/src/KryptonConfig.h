#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <os/log.h>
#include <atomic>
#include <cstdint>

NS_ASSUME_NONNULL_BEGIN

// Verified target provenance: Alight Motion 6.2.60 (build 869, arm64)
FOUNDATION_EXTERN NSString *const kKryptonTargetVersion;
FOUNDATION_EXTERN NSString *const kKryptonTargetBuild;
FOUNDATION_EXTERN NSString *const kKryptonExpectedMachOUUID;

FOUNDATION_EXTERN os_log_t KRLog(void);

/// Verifies main executable Mach-O LC_UUID safely via _dyld_get_image_header(0)
/// and logs the runtime ASLR slide without crashing on mismatch.
BOOL KRVerifyHostMachOUUID(NSString *_Nullable *_Nullable outUUID, intptr_t *_Nullable outSlide);

/// Safely hooks an instance method on `cls` with a per-class IMP (no shared category collisions).
/// `makeIMP` receives `origSlot`, which is populated with the previous IMP (or nil if inherited/none).
BOOL KRHookInstanceMethod(Class _Nullable cls, SEL sel, IMP _Nullable (^makeIMP)(IMP _Nonnull *origSlot));

/// Hooks a zero-arg void instance method on `cls`, running `afterBlock` after the original IMP.
BOOL KRHookVoidAfter(Class _Nullable cls, SEL sel, void (^afterBlock)(id selfObj));

/// Hooks a one-arg BOOL void instance method on `cls`, running `afterBlock` after the original IMP.
BOOL KRHookVoidBoolAfter(Class _Nullable cls, SEL sel, void (^afterBlock)(id selfObj, BOOL arg));

/// Crash-safe @objc object getter helper (checks respondsToSelector:, never throws NSUndefinedKeyException).
id _Nullable KRGetObjectProperty(id _Nullable obj, NSString *selectorName);

/// Shared Alight Motion Native Editor & Control Palette.
UIColor *KRColorCanvas(void);
UIColor *KRColorSurface(void);
UIColor *KRColorPanel(void);
UIColor *KRColorControl(void);
UIColor *KRColorBorder(void);
UIColor *KRColorIconMuted(void);
UIColor *KRColorTextPrimary(void);
UIColor *KRColorTextSecondary(void);
UIColor *KRColorTextMuted(void);
UIColor *KRColorAccentMint(void);
UIColor *KRColorAccentBlue(void);
UIColor *KRColorAccentViolet(void);

/// Resolves a bundled Assets.car template icon first, falling back to an SF Symbol if needed.
UIImage *_Nullable KRNativeIconNamed(NSArray<NSString *> *assetNames, NSString *_Nullable sfSymbolFallback);

/// Walks connectedScenes -> key UIWindow -> presented/child VC hierarchy for `className`.
UIViewController *_Nullable KRFindActiveViewControllerOfClassName(NSString *className);

/// Returns the active key UIWindow from connectedScenes (no deprecated keyWindow usage).
UIWindow *_Nullable KRFindKeyWindow(void);

/// Invokes a void Objective-C selector with one sender argument if `target` responds.
BOOL KRInvokeAction(id _Nullable target, SEL sel, id _Nullable sender);

/// Invokes a zero-argument void Objective-C selector if `target` responds.
BOOL KRInvokeVoid(id _Nullable target, SEL sel);

@interface KryptonSettings : NSObject
+ (instancetype)shared;

@property (nonatomic, assign) BOOL uiOverhaulEnabled;
@property (nonatomic, assign) BOOL proMotionEnabled;
@property (nonatomic, assign) BOOL metalZeroCopyEnabled;
@property (nonatomic, assign) BOOL autoreleaseDrainEnabled;
@property (nonatomic, assign) BOOL memoryGuardEnabled;
@property (nonatomic, assign) BOOL macOSInputEnabled;
@property (nonatomic, assign) BOOL hudVisible;
@end

struct KryptonTelemetrySnapshot {
    double fps;
    double lastFrameMs;
    double avgFrameMs;
    uint64_t compositedFrames;
    double physFootprintMB;
};

class KryptonTelemetry {
public:
    static KryptonTelemetry &shared();

    void recordCompositedFrame(double durationMs);
    void recordDisplayTick(double deltaSec);
    void refreshMemoryFootprint();
    KryptonTelemetrySnapshot snapshot() const;

private:
    KryptonTelemetry() = default;
    std::atomic<double> fps_{0.0};
    std::atomic<double> lastFrameMs_{0.0};
    std::atomic<double> avgFrameMs_{0.0};
    std::atomic<uint64_t> compositedFrames_{0};
    std::atomic<double> physFootprintMB_{0.0};
};

NS_ASSUME_NONNULL_END
