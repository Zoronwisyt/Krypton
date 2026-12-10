#import "KryptonMacOSCompat.h"
#import "KryptonConfig.h"
#import "KryptonThemeAndUI.h"

#import <UIKit/UIKit.h>
#include <objc/runtime.h>

static const void *kKryptonScrollZoomKey = &kKryptonScrollZoomKey;
static const void *kKryptonHandledPressEventKey = &kKryptonHandledPressEventKey;

static BOOL KRIsTextInputActive(void) {
    UIWindow *win = KRFindKeyWindow();
    if (!win) {
        return NO;
    }
    // Walk responder/view tree to avoid calling private firstResponder API.
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:win];
    while (queue.count > 0) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (v.isFirstResponder && ([v isKindOfClass:[UITextField class]] || [v isKindOfClass:[UITextView class]])) {
            return YES;
        }
        [queue addObjectsFromArray:v.subviews];
    }
    return NO;
}

static id KRFindActiveSideToolVC(void) {
    return KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC")
        ?: KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion17CompactSideToolVC");
}

static BOOL KRHandleDesktopKey(UIKey *key) {
    if (!key) {
        return NO;
    }
    UIKeyModifierFlags mods = key.modifierFlags;
    BOOL hasCmd = (mods & UIKeyModifierCommand) != 0;
    BOOL hasShift = (mods & UIKeyModifierShift) != 0;
    NSString *chars = key.charactersIgnoringModifiers.lowercaseString;

    if (hasCmd && [chars isEqualToString:@"z"]) {
        id bar = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC")
              ?: KRFindActiveSideToolVC();
        SEL sel = hasShift ? NSSelectorFromString(@"onTapRedo:") : NSSelectorFromString(@"onTapUndo:");
        return KRInvokeAction(bar, sel, nil);
    }

    if (hasCmd && hasShift && ([chars isEqualToString:@"k"] || [chars isEqualToString:@"p"])) {
        KryptonSettings.shared.hudVisible = !KryptonSettings.shared.hudVisible;
        KRToggleStudioHUDVisibility(KryptonSettings.shared.hudVisible);
        return YES;
    }

    if (hasCmd && !hasShift && [chars isEqualToString:@","]) {
        if (KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion13ProjectEditVC")) {
            KRPresentKryptonSettingsModal();
            return YES;
        }
        return NO;
    }

    if (!hasCmd && [chars isEqualToString:@" "]) {
        id bar = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        return KRInvokeAction(bar, NSSelectorFromString(@"onTapPlay:"), nil);
    }

    if (!hasCmd && key.keyCode == UIKeyboardHIDUsageKeyboardLeftArrow) {
        id bar = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        return KRInvokeAction(bar, NSSelectorFromString(@"onTapMovePrev:"), nil);
    }

    if (!hasCmd && key.keyCode == UIKeyboardHIDUsageKeyboardRightArrow) {
        id bar = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        return KRInvokeAction(bar, NSSelectorFromString(@"onTapMoveNext:"), nil);
    }

    if (!hasCmd && ([chars isEqualToString:@"="] || [chars isEqualToString:@"+"])) {
        id tl = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion22TimelineViewController");
        return KRInvokeAction(tl, NSSelectorFromString(@"onTapZoomIn:"), nil);
    }

    if (!hasCmd && [chars isEqualToString:@"-"]) {
        id tl = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion22TimelineViewController");
        return KRInvokeAction(tl, NSSelectorFromString(@"onTapZoomOut:"), nil);
    }

    if (!hasCmd && hasShift && [chars isEqualToString:@"k"]) {
        id side = KRFindActiveSideToolVC();
        return KRInvokeAction(side, NSSelectorFromString(@"onTapCurve:"), nil);
    }

    if (!hasCmd && !hasShift && [chars isEqualToString:@"k"]) {
        id side = KRFindActiveSideToolVC();
        return KRInvokeAction(side, NSSelectorFromString(@"onTapAddKey:"), nil);
    }

    if (!hasCmd && !hasShift && [chars isEqualToString:@"c"]) {
        id side = KRFindActiveSideToolVC();
        return KRInvokeAction(side, NSSelectorFromString(@"onTapCurve:"), nil);
    }

    return NO;
}

static BOOL KRProcessPressesEvent(NSSet<UIPress *> *presses, UIPressesEvent *event) {
    if (!KryptonSettings.shared.macOSInputEnabled || KRIsTextInputActive()) {
        return NO;
    }
    if (event && objc_getAssociatedObject(event, kKryptonHandledPressEventKey)) {
        return YES;
    }
    for (UIPress *press in presses) {
        if (@available(iOS 13.4, *)) {
            if (press.key && KRHandleDesktopKey(press.key)) {
                if (event) {
                    objc_setAssociatedObject(event, kKryptonHandledPressEventKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                return YES;
            }
        }
    }
    return NO;
}

@interface KryptonScrollZoomHandler : NSObject
- (void)handleScrollPan:(UIPanGestureRecognizer *)gr;
@end

@implementation KryptonScrollZoomHandler {
    CGFloat _accumY;
}

- (void)handleScrollPan:(UIPanGestureRecognizer *)gr {
    if (!KryptonSettings.shared.macOSInputEnabled) {
        return;
    }
    if (gr.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [gr translationInView:gr.view];
        [gr setTranslation:CGPointZero inView:gr.view];
        _accumY += t.y;
        if (fabs(_accumY) >= 24.0) {
            id tl = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion22TimelineViewController");
            SEL sel = (_accumY > 0.0) ? NSSelectorFromString(@"onTapZoomIn:")
                                      : NSSelectorFromString(@"onTapZoomOut:");
            KRInvokeAction(tl, sel, nil);
            _accumY = 0.0;
        }
    } else if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) {
        _accumY = 0.0;
    }
}

@end

static void KRAttachScrollZoomToView(UIView *view) {
    if (!view || objc_getAssociatedObject(view, kKryptonScrollZoomKey)) {
        return;
    }
    if (@available(iOS 13.4, *)) {
        KryptonScrollZoomHandler *handler = [[KryptonScrollZoomHandler alloc] init];
        UIPanGestureRecognizer *scrollPan = [[UIPanGestureRecognizer alloc] initWithTarget:handler
                                                                                    action:@selector(handleScrollPan:)];
        scrollPan.allowedScrollTypesMask = UIScrollTypeMaskAll;
        scrollPan.maximumNumberOfTouches = 0;
        scrollPan.cancelsTouchesInView = NO;
        [view addGestureRecognizer:scrollPan];
        objc_setAssociatedObject(view, kKryptonScrollZoomKey, handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

void KRInstallMacOSCompatHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SEL pressesSel = @selector(pressesBegan:withEvent:);

        Class projectEditVC = NSClassFromString(@"_TtC12AlightMotion13ProjectEditVC");
        if (projectEditVC) {
            KRHookInstanceMethod(projectEditVC, pressesSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^(id selfObj, NSSet<UIPress *> *presses, UIPressesEvent *event) {
                    if (KRProcessPressesEvent(presses, event)) {
                        return;
                    }
                    IMP orig = *origSlot;
                    if (orig) {
                        ((void (*)(id, SEL, NSSet<UIPress *> *, UIPressesEvent *))orig)(selfObj, pressesSel, presses, event);
                    }
                });
            });
        }

        Class appDelegate = NSClassFromString(@"_TtC12AlightMotion11AppDelegate");
        if (appDelegate) {
            KRHookInstanceMethod(appDelegate, pressesSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^(id selfObj, NSSet<UIPress *> *presses, UIPressesEvent *event) {
                    if (KRProcessPressesEvent(presses, event)) {
                        return;
                    }
                    IMP orig = *origSlot;
                    if (orig) {
                        ((void (*)(id, SEL, NSSet<UIPress *> *, UIPressesEvent *))orig)(selfObj, pressesSel, presses, event);
                    }
                });
            });
        }

        Class timelineVC = NSClassFromString(@"_TtC12AlightMotion22TimelineViewController");
        if (timelineVC) {
            KRHookVoidAfter(timelineVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRAttachScrollZoomToView(((UIViewController *)selfObj).view);
                }
            });
        }

        Class previewView = NSClassFromString(@"_TtC12AlightMotion18ProjectPreviewView");
        if (previewView) {
            KRHookVoidAfter(previewView, @selector(didMoveToWindow), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIView class]]) {
                    UIView *v = (UIView *)selfObj;
                    if (v.window) {
                        KRAttachScrollZoomToView(v);
                    }
                }
            });
        }

        os_log(KRLog(), "MacOSCompat hooks installed");
    });
}
