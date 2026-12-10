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
        SEL fpsSel = @selector(setPreferredFramesPerSecond:);
        KRHookInstanceMethod([CADisplayLink class], fpsSel, ^IMP(IMP *origSlot) {
            return imp_implementationWithBlock(^(id selfObj, NSInteger fps) {
                if (KryptonSettings.shared.proMotionEnabled && (fps == 0 || (fps > 0 && fps < 120))) {
                    fps = 120;
                }
                IMP orig = *origSlot;
                if (orig) {
                    ((void (*)(id, SEL, NSInteger))orig)(selfObj, fpsSel, fps);
                }
            });
        });

        if (@available(iOS 15.0, *)) {
            SEL rangeSel = @selector(setPreferredFrameRateRange:);
            KRHookInstanceMethod([CADisplayLink class], rangeSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^(id selfObj, CAFrameRateRange range) {
                    if (KryptonSettings.shared.proMotionEnabled && range.maximum < 120.0f) {
                        range = CAFrameRateRangeMake(60.0f, 120.0f, 120.0f);
                    }
                    IMP orig = *origSlot;
                    if (orig) {
                        ((void (*)(id, SEL, CAFrameRateRange))orig)(selfObj, rangeSel, range);
                    }
                });
            });
        }

        SEL maxDrawSel = @selector(setMaximumDrawableCount:);
        KRHookInstanceMethod([CAMetalLayer class], maxDrawSel, ^IMP(IMP *origSlot) {
            return imp_implementationWithBlock(^(id selfObj, NSUInteger count) {
                if (KryptonSettings.shared.metalZeroCopyEnabled && count > 0 && count < 3) {
                    count = 3;
                }
                IMP orig = *origSlot;
                if (orig) {
                    ((void (*)(id, SEL, NSUInteger))orig)(selfObj, maxDrawSel, count);
                }
            });
        });

        Class amCompositor = NSClassFromString(@"_TtC12AlightMotion12AMCompositor");
        if (amCompositor) {
            SEL srcAttrsSel = @selector(sourcePixelBufferAttributes);
            KRHookInstanceMethod(amCompositor, srcAttrsSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^NSDictionary *(id selfObj) {
                    IMP orig = *origSlot;
                    NSDictionary *res = orig ? ((NSDictionary *(*)(id, SEL))orig)(selfObj, srcAttrsSel) : nil;
                    return KREnhanceMetalPixelBufferAttrs(res);
                });
            });

            SEL reqAttrsSel = @selector(requiredPixelBufferAttributesForRenderContext);
            KRHookInstanceMethod(amCompositor, reqAttrsSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^NSDictionary *(id selfObj) {
                    IMP orig = *origSlot;
                    NSDictionary *res = orig ? ((NSDictionary *(*)(id, SEL))orig)(selfObj, reqAttrsSel) : nil;
                    return KREnhanceMetalPixelBufferAttrs(res);
                });
            });

            SEL startReqSel = @selector(startVideoCompositionRequest:);
            KRHookInstanceMethod(amCompositor, startReqSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^(id selfObj, AVAsynchronousVideoCompositionRequest *request) {
                    uint64_t t0 = mach_continuous_time();
                    IMP orig = *origSlot;
                    if (orig) {
                        if (KryptonSettings.shared.autoreleaseDrainEnabled) {
                            @autoreleasepool {
                                ((void (*)(id, SEL, AVAsynchronousVideoCompositionRequest *))orig)(selfObj, startReqSel, request);
                            }
                        } else {
                            ((void (*)(id, SEL, AVAsynchronousVideoCompositionRequest *))orig)(selfObj, startReqSel, request);
                        }
                    }
                    uint64_t t1 = mach_continuous_time();
                    KryptonTelemetry::shared().recordCompositedFrame(KRNanosecondsToMs(t1 - t0));
                });
            });
        } else {
            os_log_error(KRLog(), "AMCompositor class not found at startup");
        }

        Class timelineView = NSClassFromString(@"_TtC12AlightMotion12TimelineView");
        if (timelineView) {
            KRHookVoidAfter(timelineView, @selector(didMoveToWindow), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIScrollView class]]) {
                    UIScrollView *sv = (UIScrollView *)selfObj;
                    if (sv.window) {
                        sv.decelerationRate = UIScrollViewDecelerationRateFast;
                        sv.layer.shouldRasterize = NO;
                    }
                }
            });
        }

        [KryptonPerfMonitor.shared start];
        os_log(KRLog(), "EnginePerf hooks installed");
    });
}
