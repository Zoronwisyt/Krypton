#import "KryptonThemeAndUI.h"
#import "KryptonConfig.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <objc/runtime.h>

static const void *kKRPreviewBarControlsKey = &kKRPreviewBarControlsKey;
static const void *kKRTimelineRulerControlsKey = &kKRTimelineRulerControlsKey;
static __weak UIView *gActiveTelemetryPill = nil;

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

NSDictionary *KRRunControlAuditInKeyWindow(void) {
    return [KryptonControlAuditor runAuditInWindow:KRFindKeyWindow()];
}

// MARK: - Native Editor Toast Helper

static void KRShowEditorHintToast(NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *editVC = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion13ProjectEditVC");
        UIView *host = editVC.view ?: KRFindKeyWindow();
        if (!host || !message.length) {
            return;
        }

        UIView *pill = [[UIView alloc] init];
        pill.backgroundColor = [KRColorControl() colorWithAlphaComponent:0.95];
        pill.layer.cornerRadius = 6.0;
        if (@available(iOS 13.0, *)) {
            pill.layer.cornerCurve = kCACornerCurveContinuous;
        }
        pill.userInteractionEnabled = NO;
        pill.alpha = 0.0;
        pill.translatesAutoresizingMaskIntoConstraints = NO;

        UILabel *lbl = [[UILabel alloc] init];
        lbl.text = message;
        lbl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
        lbl.textColor = [UIColor colorWithRed:0xD5 / 255.0 green:0xD8 / 255.0 blue:0xE2 / 255.0 alpha:1.0];
        lbl.translatesAutoresizingMaskIntoConstraints = NO;
        [pill addSubview:lbl];

        [host addSubview:pill];

        UIViewController *barVC = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion19PreviewControlBarVC");
        NSLayoutYAxisAnchor *bottomAnchor = (barVC && [barVC.view isDescendantOfView:host])
            ? barVC.view.topAnchor
            : host.safeAreaLayoutGuide.bottomAnchor;
        CGFloat bottomOffset = (barVC && [barVC.view isDescendantOfView:host]) ? -8.0 : -72.0;

        [NSLayoutConstraint activateConstraints:@[
            [lbl.topAnchor constraintEqualToAnchor:pill.topAnchor constant:5.0],
            [lbl.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-5.0],
            [lbl.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:10.0],
            [lbl.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-10.0],
            [pill.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
            [pill.bottomAnchor constraintEqualToAnchor:bottomAnchor constant:bottomOffset],
        ]];

        [UIView animateWithDuration:0.15 animations:^{
            pill.alpha = 1.0;
        } completion:^(BOOL finished) {
            (void)finished;
            [UIView animateWithDuration:0.25
                                  delay:1.1
                                options:UIViewAnimationOptionCurveEaseOut
                             animations:^{
                pill.alpha = 0.0;
            } completion:^(BOOL done) {
                (void)done;
                [pill removeFromSuperview];
            }];
        }];
    });
}

// MARK: - Native Editor Sheet (Performance & Engine)

@interface KryptonSettingsVC : UIViewController
@end

@implementation KryptonSettingsVC {
    UILabel *_telemetryLabel;
    NSTimer *_refreshTimer;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Performance & Engine";
    self.view.backgroundColor = KRColorSurface();

    UIBarButtonItem *doneBtn =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(onDone)];
    doneBtn.tintColor = KRColorAccentMint();
    self.navigationItem.rightBarButtonItem = doneBtn;

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14.0;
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
    _telemetryLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    _telemetryLabel.textColor = KRColorTextPrimary();

    UIView *telemetryCard = [self makeGroupedContainerWithViews:@[_telemetryLabel]];
    [stack addArrangedSubview:telemetryCard];

    NSArray<NSArray<NSString *> *> *rows = @[
        @[@"120Hz ProMotion Display", @"proMotionEnabled"],
        @[@"Metal Zero-Copy Compositor", @"metalZeroCopyEnabled"],
        @[@"Compositor Frame Drain", @"autoreleaseDrainEnabled"],
        @[@"Memory Pressure Guard", @"memoryGuardEnabled"],
        @[@"Desktop Keyboard & Trackpad", @"macOSInputEnabled"],
        @[@"Timeline Performance Readout", @"hudVisible"],
    ];
    NSMutableArray<UIView *> *rowViews = [NSMutableArray arrayWithCapacity:rows.count];
    for (NSArray<NSString *> *entry in rows) {
        [rowViews addObject:[self makeToggleRow:entry[0] key:entry[1]]];
    }
    [stack addArrangedSubview:[self makeGroupedContainerWithViews:rowViews]];

    UIButton *auditBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [auditBtn setTitle:@"Interface & Control Diagnostics" forState:UIControlStateNormal];
    [auditBtn setTitleColor:KRColorAccentMint() forState:UIControlStateNormal];
    auditBtn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    auditBtn.backgroundColor = KRColorControl();
    auditBtn.layer.cornerRadius = 10.0;
    if (@available(iOS 13.0, *)) {
        auditBtn.layer.cornerCurve = kCACornerCurveContinuous;
    }
    auditBtn.layer.borderWidth = 0.5;
    auditBtn.layer.borderColor = KRColorBorder().CGColor;
    [auditBtn.heightAnchor constraintEqualToConstant:46.0].active = YES;
    [auditBtn addTarget:self action:@selector(onRunAudit) forControlEvents:UIControlEventTouchUpInside];
    if (@available(iOS 13.4, *)) {
        auditBtn.pointerInteractionEnabled = YES;
    }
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

- (UIView *)makeGroupedContainerWithViews:(NSArray<UIView *> *)views {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = KRColorPanel();
    card.layer.cornerRadius = 10.0;
    if (@available(iOS 13.0, *)) {
        card.layer.cornerCurve = kCACornerCurveContinuous;
    }
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = KRColorBorder().CGColor;
    card.clipsToBounds = YES;

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 0.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
    ]];

    for (NSUInteger i = 0; i < views.count; ++i) {
        UIView *item = views[i];
        UIView *wrapper = [[UIView alloc] init];
        item.translatesAutoresizingMaskIntoConstraints = NO;
        [wrapper addSubview:item];
        [NSLayoutConstraint activateConstraints:@[
            [item.topAnchor constraintEqualToAnchor:wrapper.topAnchor constant:11.0],
            [item.bottomAnchor constraintEqualToAnchor:wrapper.bottomAnchor constant:-11.0],
            [item.leadingAnchor constraintEqualToAnchor:wrapper.leadingAnchor constant:14.0],
            [item.trailingAnchor constraintEqualToAnchor:wrapper.trailingAnchor constant:-14.0],
        ]];
        [stack addArrangedSubview:wrapper];

        if (i + 1 < views.count) {
            UIView *sep = [[UIView alloc] init];
            sep.backgroundColor = KRColorBorder();
            [sep.heightAnchor constraintEqualToConstant:0.5].active = YES;
            [stack addArrangedSubview:sep];
        }
    }
    return card;
}

- (UIView *)makeToggleRow:(NSString *)title key:(NSString *)propKey {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12.0;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = title;
    lbl.textColor = KRColorTextPrimary();
    lbl.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];

    UISwitch *sw = [[UISwitch alloc] init];
    sw.onTintColor = KRColorAccentMint();
    sw.on = [[KryptonSettings.shared valueForKey:propKey] boolValue];
    objc_setAssociatedObject(sw, "propKey", propKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sw addTarget:self action:@selector(onToggleChanged:) forControlEvents:UIControlEventValueChanged];

    [row addArrangedSubview:lbl];
    [row addArrangedSubview:sw];
    return row;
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
        @"Alight Motion %@ (%@)\nDisplay: %.1f FPS  |  Compositor: %.2f ms (avg %.2f ms)\nFrames: %llu  |  Memory: %.1f MB",
        kKryptonTargetVersion,
        kKryptonTargetBuild,
        s.fps,
        s.lastFrameMs,
        s.avgFrameMs,
        s.compositedFrames,
        s.physFootprintMB];
}

- (void)onRunAudit {
    NSDictionary *rep = KRRunControlAuditInKeyWindow();
    NSString *msg = [NSString stringWithFormat:
        @"Visible Controls: %@\nWired: %@\nUnwired: %@\nUndersized (<32pt): %@\n\nSaved to Documents/KryptonAudit.json",
        rep[@"totalVisibleControls"],
        rep[@"wiredControls"],
        rep[@"unwiredControls"],
        rep[@"undersizedControls"]];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Diagnostics Complete"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)onDone {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// MARK: - Native PreviewControlBarVC Keyframe & Curve Integration

@interface KryptonPreviewBarBridge : NSObject
@property (nonatomic, strong) UIButton *keyframeButton;
@property (nonatomic, strong) UIButton *curveButton;
@end

@implementation KryptonPreviewBarBridge

- (void)onTapKeyframe:(UIButton *)sender {
    id side = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC")
           ?: KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion17CompactSideToolVC");
    if (!KRInvokeAction(side, NSSelectorFromString(@"onTapAddKey:"), sender)) {
        KRShowEditorHintToast(@"Select a layer to edit keyframes");
    }
}

- (void)onTapCurve:(UIButton *)sender {
    id side = KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion10SideToolVC")
           ?: KRFindActiveViewControllerOfClassName(@"_TtC12AlightMotion17CompactSideToolVC");
    if (!KRInvokeAction(side, NSSelectorFromString(@"onTapCurve:"), sender)) {
        KRShowEditorHintToast(@"Select a layer to edit keyframes");
    }
}

@end

static UIButton *KRMakeNativePreviewBarButton(UIImage *icon, UIColor *tint, id target, SEL action, NSString *a11yLabel) {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.tintColor = tint ?: KRColorIconMuted();
    [btn setImage:icon forState:UIControlStateNormal];
    btn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    btn.adjustsImageWhenHighlighted = YES;
    btn.adjustsImageWhenDisabled = YES;
    btn.accessibilityLabel = a11yLabel;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    btn.contentEdgeInsets = UIEdgeInsetsMake(7.0, 7.0, 7.0, 7.0);
#pragma clang diagnostic pop
    if (@available(iOS 13.4, *)) {
        btn.pointerInteractionEnabled = YES;
    }
    [btn addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];

    NSLayoutConstraint *wExact = [btn.widthAnchor constraintEqualToConstant:36.0];
    wExact.priority = 999;
    NSLayoutConstraint *wMin = [btn.widthAnchor constraintGreaterThanOrEqualToConstant:28.0];
    wMin.priority = UILayoutPriorityRequired;
    NSLayoutConstraint *hExact = [btn.heightAnchor constraintEqualToConstant:36.0];
    hExact.priority = 999;
    [NSLayoutConstraint activateConstraints:@[wExact, wMin, hExact]];
    return btn;
}

static void KREnsurePreviewControlBarButtons(UIViewController *vc) {
    if (!vc) {
        return;
    }
    UIView *stackObj = KRGetObjectProperty(vc, @"stackView");
    if (![stackObj isKindOfClass:[UIStackView class]]) {
        return;
    }
    UIStackView *stackView = (UIStackView *)stackObj;
    UIView *undoObj = KRGetObjectProperty(vc, @"undoButton");
    UIButton *undoBtn = [undoObj isKindOfClass:[UIButton class]] ? (UIButton *)undoObj : nil;

    KryptonPreviewBarBridge *bridge = objc_getAssociatedObject(vc, kKRPreviewBarControlsKey);
    if (!bridge) {
        bridge = [[KryptonPreviewBarBridge alloc] init];
        UIColor *nativeTint = undoBtn.tintColor ?: KRColorIconMuted();

        UIImage *keyIcon = KRNativeIconNamed(@[@"ic_keyframe", @"keyframe", @"ic_keyframe_sign"], @"diamond");
        UIImage *curveIcon = KRNativeIconNamed(@[@"curve"], @"point.topleft.down.curvedto.point.bottomright.up");

        bridge.keyframeButton = KRMakeNativePreviewBarButton(keyIcon, nativeTint, bridge, @selector(onTapKeyframe:), @"Add Keyframe");
        bridge.curveButton = KRMakeNativePreviewBarButton(curveIcon, nativeTint, bridge, @selector(onTapCurve:), @"Easing Curve");

        [stackView addArrangedSubview:bridge.keyframeButton];
        [stackView addArrangedSubview:bridge.curveButton];
        objc_setAssociatedObject(vc, kKRPreviewBarControlsKey, bridge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    BOOL shouldHide = NO;
    if (@available(iOS 13.0, *)) {
        shouldHide = (vc.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular);
    }
    if (undoBtn && undoBtn.isHidden) {
        shouldHide = YES;
    }
    bridge.keyframeButton.hidden = shouldHide;
    bridge.curveButton.hidden = shouldHide;
}

// MARK: - Native Timeline Ruler Controls (Zoom Pair + Telemetry Pill)

@interface KryptonTimelineTelemetryPill : UIControl
- (void)updateForAvailableWidth:(CGFloat)availWidth;
@end

@implementation KryptonTimelineTelemetryPill {
    UIView *_dotView;
    UILabel *_textLabel;
    NSTimer *_timer;
    BOOL _showFrameMs;
    CGFloat _lastAvailWidth;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _lastAvailWidth = 140.0;
        self.backgroundColor = KRColorControl();
        self.layer.cornerRadius = 6.0;
        if (@available(iOS 13.0, *)) {
            self.layer.cornerCurve = kCACornerCurveContinuous;
        }
        if (@available(iOS 13.4, *)) {
            [self addInteraction:[[UIPointerInteraction alloc] init]];
        }

        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 5.0;
        row.userInteractionEnabled = NO;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:row];

        _dotView = [[UIView alloc] init];
        _dotView.backgroundColor = KRColorAccentMint();
        _dotView.layer.cornerRadius = 2.5;
        _dotView.userInteractionEnabled = NO;
        _dotView.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [_dotView.widthAnchor constraintEqualToConstant:5.0],
            [_dotView.heightAnchor constraintEqualToConstant:5.0],
        ]];

        _textLabel = [[UILabel alloc] init];
        _textLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightMedium];
        _textLabel.textColor = [UIColor colorWithRed:0xD5 / 255.0 green:0xD8 / 255.0 blue:0xE2 / 255.0 alpha:1.0];
        _textLabel.text = @"120 FPS";
        _textLabel.userInteractionEnabled = NO;

        [row addArrangedSubview:_dotView];
        [row addArrangedSubview:_textLabel];

        [NSLayoutConstraint activateConstraints:@[
            [self.heightAnchor constraintEqualToConstant:22.5],
            [row.topAnchor constraintEqualToAnchor:self.topAnchor],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:7.0],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-7.0],
        ]];

        [self addTarget:self action:@selector(onTapPill) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPressPill:)];
        lp.minimumPressDuration = 0.35;
        [self addGestureRecognizer:lp];

        KryptonTimelineTelemetryPill * __weak weakSelf = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:0.75
                                                 repeats:YES
                                                   block:^(NSTimer * _Nonnull timer) {
            KryptonTimelineTelemetryPill *strongSelf = weakSelf;
            if (!strongSelf) {
                [timer invalidate];
                return;
            }
            [strongSelf updateForAvailableWidth:strongSelf->_lastAvailWidth];
        }];
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.72 : 1.0;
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

- (void)onTapPill {
    KRPresentKryptonSettingsModal();
}

- (void)onLongPressPill:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        _showFrameMs = !_showFrameMs;
        [self updateForAvailableWidth:_lastAvailWidth];
    }
}

- (void)updateForAvailableWidth:(CGFloat)availWidth {
    _lastAvailWidth = availWidth;
    if (!KryptonSettings.shared.hudVisible || availWidth < 54.0) {
        self.hidden = YES;
        return;
    }
    self.hidden = NO;

    KryptonTelemetrySnapshot s = KryptonTelemetry::shared().snapshot();
    BOOL healthy = (s.lastFrameMs <= 22.0);
    _dotView.backgroundColor = healthy
        ? KRColorAccentMint()
        : [UIColor colorWithRed:0xF5 / 255.0 green:0xA6 / 255.0 blue:0x23 / 255.0 alpha:1.0];

    double fpsDisplay = (s.fps > 1.0) ? s.fps : 0.0;
    if (availWidth >= 112.0) {
        if (_showFrameMs) {
            _textLabel.text = [NSString stringWithFormat:@"%.0f FPS · %.1fms", fpsDisplay, s.lastFrameMs];
        } else {
            _textLabel.text = [NSString stringWithFormat:@"%.0f FPS · %.0f MB", fpsDisplay, s.physFootprintMB];
        }
    } else {
        _textLabel.text = [NSString stringWithFormat:@"%.0f FPS", fpsDisplay];
    }
}

@end

@interface KryptonTimelineRulerControls : NSObject
@property (nonatomic, weak) UIViewController *timelineVC;
@property (nonatomic, strong) UIStackView *zoomStack;
@property (nonatomic, strong) NSLayoutConstraint *zoomLeadingConstraint;
@property (nonatomic, strong) KryptonTimelineTelemetryPill *telemetryPill;
@end

@implementation KryptonTimelineRulerControls

- (void)onTapZoomOut:(UIButton *)sender {
    KRInvokeAction(self.timelineVC, NSSelectorFromString(@"onTapZoomOut:"), sender);
}

- (void)onTapZoomIn:(UIButton *)sender {
    KRInvokeAction(self.timelineVC, NSSelectorFromString(@"onTapZoomIn:"), sender);
}

@end

static BOOL KRIsViewVisibleInAncestor(UIView *view, UIView *ancestor) {
    UIView *cur = view;
    while (cur) {
        if (cur.isHidden || cur.alpha <= 0.01) {
            return NO;
        }
        if (cur == ancestor) {
            return YES;
        }
        cur = cur.superview;
    }
    return NO;
}

static UIButton *KRMakeTimelineZoomButton(UIImage *icon, id target, SEL action, NSString *a11yLabel) {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.tintColor = KRColorIconMuted();
    [btn setImage:icon forState:UIControlStateNormal];
    btn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    btn.adjustsImageWhenHighlighted = YES;
    btn.accessibilityLabel = a11yLabel;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    btn.contentEdgeInsets = UIEdgeInsetsMake(3.0, 5.0, 3.0, 5.0);
#pragma clang diagnostic pop
    if (@available(iOS 13.4, *)) {
        btn.pointerInteractionEnabled = YES;
    }
    [btn addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [btn.widthAnchor constraintEqualToConstant:28.0],
        [btn.heightAnchor constraintEqualToConstant:24.0],
    ]];
    return btn;
}

static void KREnsureTimelineRulerControls(UIViewController *vc) {
    if (!vc || !vc.view) {
        return;
    }

    UIView *playheadObj = KRGetObjectProperty(vc, @"playheadLabel");
    UIView *playheadLabel = ([playheadObj isKindOfClass:[UIView class]] && [playheadObj isDescendantOfView:vc.view])
        ? playheadObj
        : nil;

    KryptonTimelineRulerControls *controls = objc_getAssociatedObject(vc, kKRTimelineRulerControlsKey);
    if (!controls) {
        controls = [[KryptonTimelineRulerControls alloc] init];
        controls.timelineVC = vc;

        UIStackView *zoomStack = [[UIStackView alloc] init];
        zoomStack.axis = UILayoutConstraintAxisHorizontal;
        zoomStack.spacing = 2.0;
        zoomStack.alignment = UIStackViewAlignmentCenter;
        zoomStack.translatesAutoresizingMaskIntoConstraints = NO;

        UIImage *zOutIcon = KRNativeIconNamed(@[@"ic_timeline_zoom_out", @"ic_viewmode_zoom_out"], @"minus.magnifyingglass");
        UIImage *zInIcon = KRNativeIconNamed(@[@"ic_timeline_zoom_in", @"ic_viewmode_zoom_in"], @"plus.magnifyingglass");

        [zoomStack addArrangedSubview:KRMakeTimelineZoomButton(zOutIcon, controls, @selector(onTapZoomOut:), @"Zoom Out Timeline")];
        [zoomStack addArrangedSubview:KRMakeTimelineZoomButton(zInIcon, controls, @selector(onTapZoomIn:), @"Zoom In Timeline")];

        KryptonTimelineTelemetryPill *pill = [[KryptonTimelineTelemetryPill alloc] initWithFrame:CGRectZero];
        pill.translatesAutoresizingMaskIntoConstraints = NO;

        [vc.view addSubview:zoomStack];
        [vc.view addSubview:pill];

        NSLayoutConstraint *leadingConst = [zoomStack.leadingAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.leadingAnchor constant:8.0];
        NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
            leadingConst,
            [pill.trailingAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.trailingAnchor constant:-8.0],
        ]];

        if (playheadLabel) {
            [constraints addObject:[zoomStack.centerYAnchor constraintEqualToAnchor:playheadLabel.centerYAnchor]];
            [constraints addObject:[pill.centerYAnchor constraintEqualToAnchor:playheadLabel.centerYAnchor]];
            NSLayoutConstraint *minGap = [pill.leadingAnchor constraintGreaterThanOrEqualToAnchor:playheadLabel.trailingAnchor constant:8.0];
            minGap.priority = 999;
            [constraints addObject:minGap];
        } else {
            [constraints addObject:[zoomStack.centerYAnchor constraintEqualToAnchor:vc.view.topAnchor constant:26.5]];
            [constraints addObject:[pill.centerYAnchor constraintEqualToAnchor:vc.view.topAnchor constant:26.5]];
        }

        [NSLayoutConstraint activateConstraints:constraints];

        controls.zoomStack = zoomStack;
        controls.zoomLeadingConstraint = leadingConst;
        controls.telemetryPill = pill;
        gActiveTelemetryPill = pill;
        objc_setAssociatedObject(vc, kKRTimelineRulerControlsKey, controls, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UIView *selObj = KRGetObjectProperty(vc, @"selectAllButtonn");
    CGFloat leading = 8.0;
    if ([selObj isKindOfClass:[UIView class]] && KRIsViewVisibleInAncestor(selObj, vc.view)) {
        CGRect converted = [selObj convertRect:selObj.bounds toView:vc.view];
        leading = MAX(8.0, CGRectGetMaxX(converted) + 6.0);
    }
    controls.zoomLeadingConstraint.constant = leading;

    if (playheadLabel) {
        CGRect phFrame = [playheadLabel convertRect:playheadLabel.bounds toView:vc.view];
        controls.zoomStack.hidden = (phFrame.origin.x - leading < 62.0);
        CGFloat availRight = vc.view.bounds.size.width - CGRectGetMaxX(phFrame) - 16.0;
        [controls.telemetryPill updateForAvailableWidth:availRight];
    } else {
        controls.zoomStack.hidden = NO;
        [controls.telemetryPill updateForAvailableWidth:vc.view.bounds.size.width * 0.4];
    }
}

// MARK: - Public API & Hook Installation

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
        if (@available(iOS 13.0, *)) {
            nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
            UINavigationBarAppearance *app = [[UINavigationBarAppearance alloc] init];
            [app configureWithOpaqueBackground];
            app.backgroundColor = KRColorSurface();
            app.shadowColor = KRColorBorder();
            app.titleTextAttributes = @{NSForegroundColorAttributeName: KRColorTextPrimary()};
            nav.navigationBar.standardAppearance = app;
            nav.navigationBar.scrollEdgeAppearance = app;
        }
        nav.navigationBar.tintColor = KRColorAccentMint();
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:nav animated:YES completion:nil];
    });
}

void KRToggleStudioHUDVisibility(BOOL visible) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *pill = gActiveTelemetryPill;
        if ([pill isKindOfClass:[KryptonTimelineTelemetryPill class]]) {
            if (!visible) {
                pill.hidden = YES;
            } else {
                [(KryptonTimelineTelemetryPill *)pill updateForAvailableWidth:140.0];
            }
        }
    });
}

void KRInstallThemeAndUIHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class previewBarVC = NSClassFromString(@"_TtC12AlightMotion19PreviewControlBarVC");
        if (previewBarVC) {
            KRHookVoidAfter(previewBarVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsurePreviewControlBarButtons((UIViewController *)selfObj);
                }
            });
            KRHookVoidAfter(previewBarVC, @selector(viewDidLayoutSubviews), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsurePreviewControlBarButtons((UIViewController *)selfObj);
                }
            });
            SEL transSel = @selector(viewWillTransitionToSize:withTransitionCoordinator:);
            KRHookInstanceMethod(previewBarVC, transSel, ^IMP(IMP *origSlot) {
                return imp_implementationWithBlock(^(id selfObj, CGSize size, id<UIViewControllerTransitionCoordinator> coordinator) {
                    IMP orig = *origSlot;
                    if (orig) {
                        ((void (*)(id, SEL, CGSize, id<UIViewControllerTransitionCoordinator>))orig)(selfObj, transSel, size, coordinator);
                    }
                    if ([selfObj isKindOfClass:[UIViewController class]]) {
                        UIViewController *vc = (UIViewController *)selfObj;
                        if (coordinator) {
                            [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                                (void)ctx;
                                KREnsurePreviewControlBarButtons(vc);
                            } completion:nil];
                        } else {
                            KREnsurePreviewControlBarButtons(vc);
                        }
                    }
                });
            });
        }

        Class timelineVC = NSClassFromString(@"_TtC12AlightMotion22TimelineViewController");
        if (timelineVC) {
            KRHookVoidAfter(timelineVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsureTimelineRulerControls((UIViewController *)selfObj);
                }
            });
            KRHookVoidAfter(timelineVC, @selector(viewDidLayoutSubviews), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsureTimelineRulerControls((UIViewController *)selfObj);
                }
            });
        }

        os_log(KRLog(), "Native ThemeAndUI hooks installed");
    });
}
