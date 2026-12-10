#import "KryptonThemeAndUI.h"
#import "KryptonConfig.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <objc/runtime.h>

static const void *kKryptonHUDTagKey = &kKryptonHUDTagKey;
static const void *kKryptonThemedKey = &kKryptonThemedKey;
static __weak UIView *gActiveStudioHUD = nil;

// MARK: - Control Auditor

@interface KryptonControlAuditor : NSObject
+ (NSDictionary *)runAuditInWindow:(UIWindow *)window;
@end

@implementation KryptonControlAuditor

+ (NSDictionary *)runAuditInWindow:(UIWindow *)window {
    NSMutableArray<NSDictionary *> *controls = [NSMutableArray array];
    NSUInteger total = 0;
    NSUInteger wired = 0;
    NSUInteger smallTargets = 0;
    NSUInteger unwired = 0;

    if (window) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
        while (queue.count > 0) {
            UIView *v = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if (!v.isHidden && v.alpha > 0.01 && [v isKindOfClass:[UIControl class]]) {
                UIControl *ctrl = (UIControl *)v;
                total++;
                NSSet *targets = ctrl.allTargets;
                NSMutableArray<NSString *> *actions = [NSMutableArray array];
                for (id tgt in targets) {
                    NSArray<NSString *> *acts = [ctrl actionsForTarget:tgt forControlEvent:UIControlEventTouchUpInside];
                    if (acts.count > 0) {
                        [actions addObjectsFromArray:acts];
                    }
                    NSArray<NSString *> *valActs = [ctrl actionsForTarget:tgt forControlEvent:UIControlEventValueChanged];
                    if (valActs.count > 0) {
                        [actions addObjectsFromArray:valActs];
                    }
                }
                BOOL hasActions = (actions.count > 0);
                if (hasActions) {
                    wired++;
                } else {
                    unwired++;
                }
                CGSize sz = ctrl.bounds.size;
                BOOL undersized = (sz.width < 32.0 || sz.height < 32.0);
                if (undersized) {
                    smallTargets++;
                }
                [controls addObject:@{
                    @"class": NSStringFromClass([ctrl class]),
                    @"enabled": @(ctrl.isEnabled),
                    @"width": @(sz.width),
                    @"height": @(sz.height),
                    @"undersized": @(undersized),
                    @"wired": @(hasActions),
                    @"actions": actions,
                }];
            }
            [queue addObjectsFromArray:v.subviews];
        }
    }

    NSDictionary *report = @{
        @"targetVersion": kKryptonTargetVersion,
        @"targetBuild": kKryptonTargetBuild,
        @"totalVisibleControls": @(total),
        @"wiredControls": @(wired),
        @"unwiredControls": @(unwired),
        @"undersizedControls": @(smallTargets),
        @"controls": controls,
    };

    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if (docs) {
        NSURL *outURL = [docs URLByAppendingPathComponent:@"KryptonAudit.json"];
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        if (jsonData) {
            [jsonData writeToURL:outURL atomically:YES];
        }
    }
    return report;
}

@end

// MARK: - Krypton Settings & Diagnostics Modal

@interface KryptonSettingsVC : UIViewController
@end

@implementation KryptonSettingsVC {
    UILabel *_telemetryLabel;
    NSTimer *_refreshTimer;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Krypton Pro Studio";
    self.view.backgroundColor = KRColorCanvas();

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(onDone)];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16.0],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16.0],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24.0],
    ]];

    _telemetryLabel = [[UILabel alloc] init];
    _telemetryLabel.numberOfLines = 0;
    _telemetryLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    _telemetryLabel.textColor = [UIColor whiteColor];
    [stack addArrangedSubview:[self wrapCard:_telemetryLabel]];

    [stack addArrangedSubview:[self makeToggleRow:@"Pro Dark Studio Theme" key:@"uiOverhaulEnabled"]];
    [stack addArrangedSubview:[self makeToggleRow:@"ProMotion 120Hz DisplayLink" key:@"proMotionEnabled"]];
    [stack addArrangedSubview:[self makeToggleRow:@"Metal Zero-Copy IOSurface" key:@"metalZeroCopyEnabled"]];
    [stack addArrangedSubview:[self makeToggleRow:@"Compositor Autorelease Drain" key:@"autoreleaseDrainEnabled"]];
    [stack addArrangedSubview:[self makeToggleRow:@"Memory Pressure Guard" key:@"memoryGuardEnabled"]];
    [stack addArrangedSubview:[self makeToggleRow:@"macOS Keyboard & Scroll Zoom" key:@"macOSInputEnabled"]];
    [stack addArrangedSubview:[self makeToggleRow:@"Show Studio HUD Bar" key:@"hudVisible"]];

    UIButton *auditBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [auditBtn setTitle:@"Run Button & Control Audit" forState:UIControlStateNormal];
    [auditBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    auditBtn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    auditBtn.backgroundColor = KRColorAccentBlue();
    auditBtn.layer.cornerRadius = 10.0;
    [auditBtn.heightAnchor constraintEqualToConstant:46.0].active = YES;
    [auditBtn addTarget:self action:@selector(onRunAudit) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:auditBtn];

    [self refreshTelemetry];
    KryptonSettingsVC * __weak weakSelf = self;
    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                     repeats:YES
                                                       block:^(NSTimer * _Nonnull timer) {
        KryptonSettingsVC *strongSelf = weakSelf;
        if (!strongSelf) {
            [timer invalidate];
            return;
        }
        [strongSelf refreshTelemetry];
    }];
}

- (void)dealloc {
    [_refreshTimer invalidate];
    _refreshTimer = nil;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_refreshTimer invalidate];
    _refreshTimer = nil;
}

- (UIView *)wrapCard:(UIView *)inner {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = KRColorPanel();
    card.layer.cornerRadius = 12.0;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = KRColorBorder().CGColor;
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:card.topAnchor constant:12.0],
        [inner.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12.0],
        [inner.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14.0],
        [inner.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14.0],
    ]];
    return card;
}

- (UIView *)makeToggleRow:(NSString *)title key:(NSString *)propKey {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12.0;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];

    UISwitch *sw = [[UISwitch alloc] init];
    sw.onTintColor = KRColorAccentViolet();
    sw.on = [[KryptonSettings.shared valueForKey:propKey] boolValue];
    objc_setAssociatedObject(sw, "propKey", propKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sw addTarget:self action:@selector(onToggleChanged:) forControlEvents:UIControlEventValueChanged];

    [row addArrangedSubview:lbl];
    [row addArrangedSubview:sw];
    return [self wrapCard:row];
}

- (void)onToggleChanged:(UISwitch *)sender {
    NSString *propKey = objc_getAssociatedObject(sender, "propKey");
    if (propKey) {
        [KryptonSettings.shared setValue:@(sender.isOn) forKey:propKey];
        if ([propKey isEqualToString:@"hudVisible"]) {
            KRToggleStudioHUDVisibility(sender.isOn);
        }
    }
}

- (void)refreshTelemetry {
    KryptonTelemetry::shared().refreshMemoryFootprint();
    KryptonTelemetrySnapshot s = KryptonTelemetry::shared().snapshot();
    _telemetryLabel.text = [NSString stringWithFormat:
        @"Target: Alight Motion %@ (%@)\nFPS: %.1f Hz | Compositor: %.2f ms (avg %.2f ms)\nFrames: %llu | RAM: %.1f MB",
        kKryptonTargetVersion,
        kKryptonTargetBuild,
        s.fps,
        s.lastFrameMs,
        s.avgFrameMs,
        s.compositedFrames,
        s.physFootprintMB];
}

- (void)onRunAudit {
    NSDictionary *rep = [KryptonControlAuditor runAuditInWindow:KRFindKeyWindow()];
    NSString *msg = [NSString stringWithFormat:
        @"Visible UIControls: %@\nWired with Target+Action: %@\nUnwired: %@\nUndersized (<32pt): %@\n\nSaved to Documents/KryptonAudit.json",
        rep[@"totalVisibleControls"],
        rep[@"wiredControls"],
        rep[@"unwiredControls"],
        rep[@"undersizedControls"]];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Control Audit Complete"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)onDone {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// MARK: - Studio HUD Bar

@interface KryptonStudioHUDView : UIView
- (void)updateTelemetry;
@end

@implementation KryptonStudioHUDView {
    UILabel *_pillLabel;
    UIStackView *_toolbarStack;
    BOOL _collapsed;
    NSTimer *_timer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [KRColorPanel() colorWithAlphaComponent:0.94];
        self.layer.cornerRadius = 14.0;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = KRColorBorder().CGColor;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.45;
        self.layer.shadowRadius = 10.0;
        self.layer.shadowOffset = CGSizeMake(0, 4);

        UIStackView *outer = [[UIStackView alloc] init];
        outer.axis = UILayoutConstraintAxisVertical;
        outer.spacing = 6.0;
        outer.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:outer];

        [NSLayoutConstraint activateConstraints:@[
            [outer.topAnchor constraintEqualToAnchor:self.topAnchor constant:6.0],
            [outer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-6.0],
            [outer.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8.0],
            [outer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8.0],
        ]];

        // Header row: collapse pill + settings button
        UIStackView *hdr = [[UIStackView alloc] init];
        hdr.axis = UILayoutConstraintAxisHorizontal;
        hdr.spacing = 8.0;
        hdr.alignment = UIStackViewAlignmentCenter;

        _pillLabel = [[UILabel alloc] init];
        _pillLabel.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
        _pillLabel.textColor = KRColorAccentBlue();
        _pillLabel.text = @"KR 120Hz | -- MB";
        _pillLabel.userInteractionEnabled = YES;
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onToggleCollapse)];
        [_pillLabel addGestureRecognizer:tap];

        UIButton *gearBtn = [self makeActionButton:@"Krypton" selector:@selector(onOpenSettings) target:self accent:YES];
        [hdr addArrangedSubview:_pillLabel];
        [hdr addArrangedSubview:gearBtn];
        [outer addArrangedSubview:hdr];

        // Action bar wired to verified native Alight Motion selectors
        _toolbarStack = [[UIStackView alloc] init];
        _toolbarStack.axis = UILayoutConstraintAxisHorizontal;
        _toolbarStack.spacing = 4.0;
        _toolbarStack.distribution = UIStackViewDistributionFillProportionally;

        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Undo" actionName:@"undo"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Redo" actionName:@"redo"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"<F" actionName:@"prev"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Play" actionName:@"play"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"F>" actionName:@"next"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Z-" actionName:@"zout"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Z+" actionName:@"zin"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Key" actionName:@"key"]];
        [_toolbarStack addArrangedSubview:[self makeNativeBtn:@"Curve" actionName:@"curve"]];

        [outer addArrangedSubview:_toolbarStack];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onDragHUD:)];
        [self addGestureRecognizer:pan];

        KryptonStudioHUDView * __weak weakSelf = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:0.75
                                                 repeats:YES
                                                   block:^(NSTimer * _Nonnull timer) {
            KryptonStudioHUDView *strongSelf = weakSelf;
            if (!strongSelf) {
                [timer invalidate];
                return;
            }
            [strongSelf updateTelemetry];
        }];
    }
    return self;
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (!newSuperview) {
        [_timer invalidate];
        _timer = nil;
    }
}

- (void)dealloc {
    [_timer invalidate];
    _timer = nil;
}

- (UIButton *)makeActionButton:(NSString *)title selector:(SEL)sel target:(id)target accent:(BOOL)accent {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    btn.backgroundColor = accent ? KRColorAccentViolet() : KRColorControl();
    btn.layer.cornerRadius = 7.0;
    btn.layer.borderWidth = 0.5;
    btn.layer.borderColor = KRColorBorder().CGColor;
    btn.contentEdgeInsets = UIEdgeInsetsMake(5.0, 7.0, 5.0, 7.0);
    [btn addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    if (@available(iOS 13.4, *)) {
        btn.pointerInteractionEnabled = YES;
    }
    return btn;
}

- (UIButton *)makeNativeBtn:(NSString *)title actionName:(NSString *)actionName {
    UIButton *btn = [self makeActionButton:title selector:@selector(onNativeButton:) target:self accent:NO];
    objc_setAssociatedObject(btn, "krAction", actionName, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return btn;
}

- (void)onNativeButton:(UIButton *)sender {
    NSString *act = objc_getAssociatedObject(sender, "krAction");
    if ([act isEqualToString:@"undo"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC")
                 ?: KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapUndo:"), sender);
    } else if ([act isEqualToString:@"redo"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC")
                 ?: KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapRedo:"), sender);
    } else if ([act isEqualToString:@"play"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapPlay:"), sender);
    } else if ([act isEqualToString:@"prev"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapMovePrev:"), sender);
    } else if ([act isEqualToString:@"next"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapMoveNext:"), sender);
    } else if ([act isEqualToString:@"zout"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion22TimelineViewController");
        KRInvokeAction(target, NSSelectorFromString(@"onTapZoomOut:"), sender);
    } else if ([act isEqualToString:@"zin"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion22TimelineViewController");
        KRInvokeAction(target, NSSelectorFromString(@"onTapZoomIn:"), sender);
    } else if ([act isEqualToString:@"key"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapAddKey:"), sender);
    } else if ([act isEqualToString:@"curve"]) {
        id target = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC");
        KRInvokeAction(target, NSSelectorFromString(@"onTapCurve:"), sender);
    }
}

- (void)onToggleCollapse {
    _collapsed = !_collapsed;
    [UIView animateWithDuration:0.18 animations:^{
        self->_toolbarStack.hidden = self->_collapsed;
        [self layoutIfNeeded];
    }];
}

- (void)onDragHUD:(UIPanGestureRecognizer *)pan {
    if (!self.superview) {
        return;
    }
    CGPoint delta = [pan translationInView:self.superview];
    [pan setTranslation:CGPointZero inView:self.superview];
    CGPoint next = CGPointMake(self.center.x + delta.x, self.center.y + delta.y);
    CGRect bounds = self.superview.bounds;
    next.x = MAX(self.bounds.size.width * 0.5 + 4.0, MIN(bounds.size.width - self.bounds.size.width * 0.5 - 4.0, next.x));
    next.y = MAX(self.bounds.size.height * 0.5 + 28.0, MIN(bounds.size.height - self.bounds.size.height * 0.5 - 12.0, next.y));
    self.center = next;
}

- (void)onOpenSettings {
    KRPresentKryptonSettingsModal();
}

- (void)updateTelemetry {
    KryptonTelemetrySnapshot s = KryptonTelemetry::shared().snapshot();
    _pillLabel.text = [NSString stringWithFormat:@"KR %.0fHz | %.1fms | %.0fMB",
                       s.fps, s.lastFrameMs, s.physFootprintMB];
}

@end

// MARK: - View Controller & View Theme Hooks

static void KRApplyStudioThemeToView(UIView *view, BOOL isCanvasRoot) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !view) {
        return;
    }
    if (objc_getAssociatedObject(view, kKryptonThemedKey)) {
        return;
    }
    objc_setAssociatedObject(view, kKryptonThemedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (isCanvasRoot) {
        view.backgroundColor = KRColorCanvas();
    } else if (view.backgroundColor && !CGColorEqualToColor(view.backgroundColor.CGColor, [UIColor clearColor].CGColor)) {
        view.backgroundColor = KRColorPanel();
    }
    view.tintColor = KRColorAccentBlue();
}

void KRPresentKryptonSettingsModal(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = KRFindKeyWindow();
        UIViewController *top = win.rootViewController;
        while (top.presentedViewController) {
            top = top.presentedViewController;
        }
        if (!top) {
            return;
        }
        KryptonSettingsVC *vc = [[KryptonSettingsVC alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        nav.navigationBar.barTintColor = KRColorSurface();
        nav.navigationBar.tintColor = KRColorAccentBlue();
        nav.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: KRColorTextPrimary()};
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:nav animated:YES completion:nil];
    });
}

void KRToggleStudioHUDVisibility(BOOL visible) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gActiveStudioHUD) {
            gActiveStudioHUD.hidden = !visible;
        }
    });
}

void KRInstallThemeAndUIHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class projectEditVC = NSClassFromString(@"_TtC12AlightMotion13ProjectEditVC");
        if (projectEditVC) {
            KRHookVoidAfter(projectEditVC, @selector(viewDidLoad), ^(id selfObj) {
                if (![selfObj isKindOfClass:[UIViewController class]]) {
                    return;
                }
                UIViewController *vc = (UIViewController *)selfObj;
                KRApplyStudioThemeToView(vc.view, YES);

                if (!objc_getAssociatedObject(vc, kKryptonHUDTagKey)) {
                    KryptonStudioHUDView *hud = [[KryptonStudioHUDView alloc] initWithFrame:CGRectZero];
                    hud.translatesAutoresizingMaskIntoConstraints = NO;
                    hud.hidden = !KryptonSettings.shared.hudVisible;
                    [vc.view addSubview:hud];
                    [NSLayoutConstraint activateConstraints:@[
                        [hud.topAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.topAnchor constant:8.0],
                        [hud.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
                    ]];
                    objc_setAssociatedObject(vc, kKryptonHUDTagKey, hud, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    gActiveStudioHUD = hud;
                }
            });
        }

        NSArray<NSString *> *themedVCs = @[
            @"_TtC12AlightMotion22TimelineViewController",
            @"_TtC12AlightMotion18EditingInspectorVC",
            @"_TtC12AlightMotion14EditingPanelVC",
            @"_TtC12AlightMotion14EditingPanelNC",
            @"_TtC12AlightMotion17EditEasingPanelVC",
            @"_TtC12AlightMotion14EffectsPanelVC",
            @"_TtC12AlightMotion14EffectPickerVC",
            @"_TtC12AlightMotion23MoveAndTransformPanelVC",
            @"_TtC12AlightMotion19BlendOpacityPanelVC",
            @"_TtC12AlightMotion16ColorFillPanelVC",
            @"_TtC12AlightMotion19BorderShadowPanelVC",
            @"_TtC12AlightMotion17EditCameraPanelVC",
            @"_TtC12AlightMotion15EditTextPanelVC",
            @"_TtC12AlightMotion16EditPointPanelVC",
            @"_TtC12AlightMotion8ExportVC",
            @"_TtC12AlightMotion15ExportPreviewVC",
        ];
        for (NSString *name in themedVCs) {
            Class c = NSClassFromString(name);
            if (c) {
                KRHookVoidAfter(c, @selector(viewDidLoad), ^(id selfObj) {
                    if ([selfObj isKindOfClass:[UIViewController class]]) {
                        KRApplyStudioThemeToView(((UIViewController *)selfObj).view, NO);
                    }
                });
            }
        }

        NSArray<NSString *> *themedViews = @[
            @"_TtC12AlightMotion12TimelineView",
            @"_TtC12AlightMotion18TimelineHeaderView",
            @"_TtC12AlightMotion16TimelineLaneView",
        ];
        for (NSString *name in themedViews) {
            Class c = NSClassFromString(name);
            if (c) {
                KRHookVoidAfter(c, @selector(didMoveToWindow), ^(id selfObj) {
                    if ([selfObj isKindOfClass:[UIView class]]) {
                        UIView *v = (UIView *)selfObj;
                        if (v.window) {
                            KRApplyStudioThemeToView(v, NO);
                        }
                    }
                });
            }
        }

        os_log(KRLog(), "ThemeAndUI hooks installed");
    });
}
