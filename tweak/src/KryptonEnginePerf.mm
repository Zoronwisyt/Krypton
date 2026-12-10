#import "KryptonEnginePerf.h"
#import "KryptonConfig.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <mach/mach_time.h>
#include <objc/runtime.h>

static mach_timebase_info_data_t gTimebaseInfo{0, 0};

static double KRNanosecondsToMs(uint64_t deltaTicks) {
    if (gTimebaseInfo.denom == 0) {
        mach_timebase_info(&gTimebaseInfo);
    }
    double nanos = static_cast<double>(deltaTicks) *
                   static_cast<double>(gTimebaseInfo.numer) /
                   static_cast<double>(gTimebaseInfo.denom);
    return nanos / 1000000.0;
}

static NSDictionary *KREnhanceMetalPixelBufferAttrs(NSDictionary *orig) {
    if (!KryptonSettings.shared.metalZeroCopyEnabled) {
        return orig;
    }
    NSMutableDictionary *merged = orig ? [orig mutableCopy] : [NSMutableDictionary dictionary];
    merged[(__bridge NSString *)kCVPixelBufferMetalCompatibilityKey] = @YES;
    if (!merged[(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey]) {
        merged[(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey] = @{};
    }
    return [merged copy];
}

// MARK: - CADisplayLink ProMotion Hooks

@interface CADisplayLink (KryptonPerf)
- (void)kr_setPreferredFramesPerSecond:(NSInteger)fps;
- (void)kr_setPreferredFrameRateRange:(CAFrameRateRange)range API_AVAILABLE(ios(15.0));
@end

@implementation CADisplayLink (KryptonPerf)

- (void)kr_setPreferredFramesPerSecond:(NSInteger)fps {
    if (KryptonSettings.shared.proMotionEnabled && (fps == 0 || (fps > 0 && fps < 120))) {
        fps = 120;
    }
    [self kr_setPreferredFramesPerSecond:fps];
}

- (void)kr_setPreferredFrameRateRange:(CAFrameRateRange)range API_AVAILABLE(ios(15.0)) {
    if (KryptonSettings.shared.proMotionEnabled && range.maximum < 120.0f) {
        range = CAFrameRateRangeMake(60.0f, 120.0f, 120.0f);
    }
    [self kr_setPreferredFrameRateRange:range];
}

@end

// MARK: - CAMetalLayer Hooks

@interface CAMetalLayer (KryptonPerf)
- (void)kr_setMaximumDrawableCount:(NSUInteger)count;
- (void)kr_setPresentsWithTransaction:(BOOL)flag;
@end

@implementation CAMetalLayer (KryptonPerf)

- (void)kr_setMaximumDrawableCount:(NSUInteger)count {
    if (KryptonSettings.shared.metalZeroCopyEnabled && count < 3) {
        count = 3;
    }
    [self kr_setMaximumDrawableCount:count];
}

- (void)kr_setPresentsWithTransaction:(BOOL)flag {
    // Keep non-transaction presentation fast for interactive Metal viewports.
    [self kr_setPresentsWithTransaction:flag];
}

@end

// MARK: - AMCompositor Hooks

@interface NSObject (KryptonAMCompositor)
- (NSDictionary *)kr_sourcePixelBufferAttributes;
- (NSDictionary *)kr_requiredPixelBufferAttributesForRenderContext;
- (void)kr_startVideoCompositionRequest:(AVAsynchronousVideoCompositionRequest *)request;
@end

@implementation NSObject (KryptonAMCompositor)

- (NSDictionary *)kr_sourcePixelBufferAttributes {
    NSDictionary *orig = [self kr_sourcePixelBufferAttributes];
    return KREnhanceMetalPixelBufferAttrs(orig);
}

- (NSDictionary *)kr_requiredPixelBufferAttributesForRenderContext {
    NSDictionary *orig = [self kr_requiredPixelBufferAttributesForRenderContext];
    return KREnhanceMetalPixelBufferAttrs(orig);
}

- (void)kr_startVideoCompositionRequest:(AVAsynchronousVideoCompositionRequest *)request {
    uint64_t t0 = mach_continuous_time();
    if (KryptonSettings.shared.autoreleaseDrainEnabled) {
        @autoreleasepool {
            [self kr_startVideoCompositionRequest:request];
        }
    } else {
        [self kr_startVideoCompositionRequest:request];
    }
    uint64_t t1 = mach_continuous_time();
    KryptonTelemetry::shared().recordCompositedFrame(KRNanosecondsToMs(t1 - t0));
}

@end

// MARK: - TimelineView Scroll Hygiene

@interface UIScrollView (KryptonTimelinePerf)
- (void)kr_timelineDidMoveToWindow;
@end

@implementation UIScrollView (KryptonTimelinePerf)

- (void)kr_timelineDidMoveToWindow {
    [self kr_timelineDidMoveToWindow];
    if (self.window) {
        self.decelerationRate = UIScrollViewDecelerationRateFast;
        self.layer.shouldRasterize = NO;
    }
}

@end

// MARK: - Display FPS & Memory Pressure

@interface KryptonPerfMonitor : NSObject
+ (instancetype)shared;
- (void)start;
@end

@implementation KryptonPerfMonitor {
    CADisplayLink *_displayLink;
    CFTimeInterval _lastTimestamp;
    dispatch_source_t _memSource;
    NSUInteger _tickCount;
}

+ (instancetype)shared {
    static KryptonPerfMonitor *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[KryptonPerfMonitor alloc] init];
    });
    return instance;
}

- (void)start {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_displayLink) {
            self->_displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick:)];
            if (@available(iOS 15.0, *)) {
                if (KryptonSettings.shared.proMotionEnabled) {
                    self->_displayLink.preferredFrameRateRange = CAFrameRateRangeMake(60.0f, 120.0f, 120.0f);
                }
            }
            [self->_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
    });

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(onMemoryPressure:)
                                               name:UIApplicationDidReceiveMemoryWarningNotification
                                             object:nil];

    _memSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,
                                        0,
                                        DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
                                        dispatch_get_main_queue());
    if (_memSource) {
        KryptonPerfMonitor * __weak weakSelf = self;
        dispatch_source_set_event_handler(_memSource, ^{
            [weakSelf onMemoryPressure:nil];
        });
        dispatch_resume(_memSource);
    }
}

- (void)onTick:(CADisplayLink *)link {
    if (_lastTimestamp > 0.0) {
        KryptonTelemetry::shared().recordDisplayTick(link.timestamp - _lastTimestamp);
    }
    _lastTimestamp = link.timestamp;
    _tickCount++;
    if ((_tickCount % 30) == 0) {
        KryptonTelemetry::shared().refreshMemoryFootprint();
    }
}

- (void)onMemoryPressure:(NSNotification *)note {
    (void)note;
    if (!KryptonSettings.shared.memoryGuardEnabled) {
        return;
    }
    [NSURLCache.sharedURLCache removeAllCachedResponses];
    KryptonTelemetry::shared().refreshMemoryFootprint();
    os_log(KRLog(), "Memory pressure handled cleanly; phys_footprint=%.1f MB",
           KryptonTelemetry::shared().snapshot().physFootprintMB);
}

@end

void KRInstallEnginePerfHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        KRSwizzleInstanceMethod([CADisplayLink class],
                                @selector(setPreferredFramesPerSecond:),
                                @selector(kr_setPreferredFramesPerSecond:));
        if (@available(iOS 15.0, *)) {
            KRSwizzleInstanceMethod([CADisplayLink class],
                                    @selector(setPreferredFrameRateRange:),
                                    @selector(kr_setPreferredFrameRateRange:));
        }

        KRSwizzleInstanceMethod([CAMetalLayer class],
                                @selector(setMaximumDrawableCount:),
                                @selector(kr_setMaximumDrawableCount:));
        KRSwizzleInstanceMethod([CAMetalLayer class],
                                @selector(setPresentsWithTransaction:),
                                @selector(kr_setPresentsWithTransaction:));

        Class amCompositor = NSClassFromString(@"_TtC12AlightMotion12AMCompositor");
        if (amCompositor) {
            KRSwizzleInstanceMethod(amCompositor,
                                    @selector(sourcePixelBufferAttributes),
                                    @selector(kr_sourcePixelBufferAttributes));
            KRSwizzleInstanceMethod(amCompositor,
                                    @selector(requiredPixelBufferAttributesForRenderContext),
                                    @selector(kr_requiredPixelBufferAttributesForRenderContext));
            KRSwizzleInstanceMethod(amCompositor,
                                    @selector(startVideoCompositionRequest:),
                                    @selector(kr_startVideoCompositionRequest:));
        } else {
            os_log_error(KRLog(), "AMCompositor class not found at startup");
        }

        Class timelineView = NSClassFromString(@"_TtC12AlightMotion12TimelineView");
        if (timelineView) {
            KRSwizzleInstanceMethod(timelineView,
                                    @selector(didMoveToWindow),
                                    @selector(kr_timelineDidMoveToWindow));
        }

        [KryptonPerfMonitor.shared start];
        os_log(KRLog(), "EnginePerf hooks installed");
    });
}
