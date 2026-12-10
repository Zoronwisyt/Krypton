#import "KryptonHomeUI.h"
#import "KryptonConfig.h"
#import "KryptonThemeAndUI.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <objc/runtime.h>

static const void *kKRSettingsFooterKey = &kKRSettingsFooterKey;

static BOOL KRIsColorDark(UIColor *color) {
    if (!color) {
        return NO;
    }
    CGFloat r = 1.0, g = 1.0, b = 1.0, a = 1.0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        return lum < 0.5;
    }
    CGFloat w = 1.0;
    if ([color getWhite:&w alpha:&a]) {
        return w < 0.5;
    }
    return NO;
}

@interface KryptonNativeSettingsFooterView : UIView
@property (nonatomic, weak) UIViewController *ownerVC;
@property (nonatomic, strong, nullable) UIView *wrappedOriginalFooter;
@property (nonatomic, assign) CGFloat lastMeasuredWidth;
- (void)applyThemeFromTableView:(UITableView *)tableView;
- (void)syncSwitchesFromSettings;
- (void)refreshDiagnosticsCaption;
- (CGFloat)updateLayoutForWidth:(CGFloat)width;
@end

@implementation KryptonNativeSettingsFooterView {
    UIView *_sectionContainer;
    UILabel *_headerLabel;
    UIView *_rowsCard;
    UIView *_diagRow;
    UILabel *_diagLabel;
    UILabel *_captionLabel;
    NSMutableArray<UISwitch *> *_switches;
    NSMutableArray<UILabel *> *_rowLabels;
    NSMutableArray<UIView *> *_separators;
    UIView *_topDivider;
    UIView *_bottomDivider;
    NSLayoutConstraint *_wrappedHeightConstraint;
    NSTimer *_captionTimer;
}

- (instancetype)initWithOwnerVC:(UIViewController *)ownerVC wrappedFooter:(UIView *)wrappedFooter {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _ownerVC = ownerVC;
        _wrappedOriginalFooter = wrappedFooter;
        _switches = [NSMutableArray array];
        _rowLabels = [NSMutableArray array];
        _separators = [NSMutableArray array];
        [self buildUI];
    }
    return self;
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (!newSuperview) {
        [_captionTimer invalidate];
        _captionTimer = nil;
    }
}

- (void)dealloc {
    [_captionTimer invalidate];
    _captionTimer = nil;
}

- (void)buildUI {
    UIStackView *outer = [[UIStackView alloc] init];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.spacing = 0.0;
    outer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:outer];

    [NSLayoutConstraint activateConstraints:@[
        [outer.topAnchor constraintEqualToAnchor:self.topAnchor],
        [outer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [outer.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [outer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    ]];

    if (_wrappedOriginalFooter) {
        CGFloat origH = _wrappedOriginalFooter.bounds.size.height;
        if (origH <= 0.0) {
            origH = [_wrappedOriginalFooter systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height;
        }
        _wrappedOriginalFooter.translatesAutoresizingMaskIntoConstraints = NO;
        _wrappedHeightConstraint = [_wrappedOriginalFooter.heightAnchor constraintEqualToConstant:MAX(0.0, origH)];
        _wrappedHeightConstraint.active = YES;
        [outer addArrangedSubview:_wrappedOriginalFooter];
    }

    _sectionContainer = [[UIView alloc] init];
    _sectionContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [outer addArrangedSubview:_sectionContainer];

    _headerLabel = [[UILabel alloc] init];
    _headerLabel.text = @"Performance & Engine";
    _headerLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    _headerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_sectionContainer addSubview:_headerLabel];

    _rowsCard = [[UIView alloc] init];
    _rowsCard.translatesAutoresizingMaskIntoConstraints = NO;
    [_sectionContainer addSubview:_rowsCard];

    _topDivider = [[UIView alloc] init];
    _topDivider.translatesAutoresizingMaskIntoConstraints = NO;
    [_rowsCard addSubview:_topDivider];

    _bottomDivider = [[UIView alloc] init];
    _bottomDivider.translatesAutoresizingMaskIntoConstraints = NO;
    [_rowsCard addSubview:_bottomDivider];

    UIStackView *rowsStack = [[UIStackView alloc] init];
    rowsStack.axis = UILayoutConstraintAxisVertical;
    rowsStack.spacing = 0.0;
    rowsStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_rowsCard addSubview:rowsStack];

    [NSLayoutConstraint activateConstraints:@[
        [_topDivider.topAnchor constraintEqualToAnchor:_rowsCard.topAnchor],
        [_topDivider.leadingAnchor constraintEqualToAnchor:_rowsCard.leadingAnchor],
        [_topDivider.trailingAnchor constraintEqualToAnchor:_rowsCard.trailingAnchor],
        [_topDivider.heightAnchor constraintEqualToConstant:0.5],

        [rowsStack.topAnchor constraintEqualToAnchor:_topDivider.bottomAnchor],
        [rowsStack.leadingAnchor constraintEqualToAnchor:_rowsCard.leadingAnchor],
        [rowsStack.trailingAnchor constraintEqualToAnchor:_rowsCard.trailingAnchor],

        [_bottomDivider.topAnchor constraintEqualToAnchor:rowsStack.bottomAnchor],
        [_bottomDivider.leadingAnchor constraintEqualToAnchor:_rowsCard.leadingAnchor],
        [_bottomDivider.trailingAnchor constraintEqualToAnchor:_rowsCard.trailingAnchor],
        [_bottomDivider.bottomAnchor constraintEqualToAnchor:_rowsCard.bottomAnchor],
        [_bottomDivider.heightAnchor constraintEqualToConstant:0.5],
    ]];

    NSArray<NSArray<NSString *> *> *items = @[
        @[@"120Hz ProMotion Display", @"proMotionEnabled"],
        @[@"Metal Zero-Copy Compositor", @"metalZeroCopyEnabled"],
        @[@"Compositor Frame Drain", @"autoreleaseDrainEnabled"],
        @[@"Memory Pressure Guard", @"memoryGuardEnabled"],
        @[@"Desktop Keyboard & Trackpad", @"macOSInputEnabled"],
        @[@"Timeline Performance Readout", @"hudVisible"],
    ];

    for (NSArray<NSString *> *entry in items) {
        UIView *row = [self makeSwitchRowWithTitle:entry[0] propKey:entry[1]];
        [rowsStack addArrangedSubview:row];
        [rowsStack addArrangedSubview:[self makeRowSeparator]];
    }

    _diagRow = [self makeDiagnosticsRow];
    [rowsStack addArrangedSubview:_diagRow];

    _captionLabel = [[UILabel alloc] init];
    _captionLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    _captionLabel.numberOfLines = 0;
    _captionLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_sectionContainer addSubview:_captionLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_headerLabel.topAnchor constraintEqualToAnchor:_sectionContainer.topAnchor constant:20.0],
        [_headerLabel.leadingAnchor constraintEqualToAnchor:_sectionContainer.leadingAnchor constant:16.0],
        [_headerLabel.trailingAnchor constraintEqualToAnchor:_sectionContainer.trailingAnchor constant:-16.0],

        [_rowsCard.topAnchor constraintEqualToAnchor:_headerLabel.bottomAnchor constant:8.0],
        [_rowsCard.leadingAnchor constraintEqualToAnchor:_sectionContainer.leadingAnchor],
        [_rowsCard.trailingAnchor constraintEqualToAnchor:_sectionContainer.trailingAnchor],

        [_captionLabel.topAnchor constraintEqualToAnchor:_rowsCard.bottomAnchor constant:8.0],
        [_captionLabel.leadingAnchor constraintEqualToAnchor:_sectionContainer.leadingAnchor constant:16.0],
        [_captionLabel.trailingAnchor constraintEqualToAnchor:_sectionContainer.trailingAnchor constant:-16.0],
        [_captionLabel.bottomAnchor constraintEqualToAnchor:_sectionContainer.bottomAnchor constant:-24.0],
    ]];

    [self refreshDiagnosticsCaption];
    KryptonNativeSettingsFooterView * __weak weakSelf = self;
    _captionTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                    repeats:YES
                                                      block:^(NSTimer * _Nonnull timer) {
        KryptonNativeSettingsFooterView *strongSelf = weakSelf;
        if (!strongSelf) {
            [timer invalidate];
            return;
        }
        [strongSelf refreshDiagnosticsCaption];
    }];
}

- (UIView *)makeRowSeparator {
    UIView *container = [[UIView alloc] init];
    container.backgroundColor = [UIColor clearColor];
    UIView *line = [[UIView alloc] init];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [container.heightAnchor constraintEqualToConstant:0.5],
        [line.topAnchor constraintEqualToAnchor:container.topAnchor],
        [line.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [line.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16.0],
        [line.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
    ]];
    [_separators addObject:line];
    return container;
}

- (UIView *)makeSwitchRowWithTitle:(NSString *)title propKey:(NSString *)propKey {
    UIView *row = [[UIView alloc] init];
    [row.heightAnchor constraintEqualToConstant:48.0].active = YES;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = title;
    lbl.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:lbl];
    [_rowLabels addObject:lbl];

    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = [[KryptonSettings.shared valueForKey:propKey] boolValue];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    objc_setAssociatedObject(sw, "krPropKey", propKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    [_switches addObject:sw];

    [NSLayoutConstraint activateConstraints:@[
        [lbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16.0],
        [lbl.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-12.0],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16.0],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    ]];
    return row;
}

- (UIView *)makeDiagnosticsRow {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn.heightAnchor constraintEqualToConstant:48.0].active = YES;
    [btn addTarget:self action:@selector(onTapDiagnostics) forControlEvents:UIControlEventTouchUpInside];
    if (@available(iOS 13.4, *)) {
        btn.pointerInteractionEnabled = YES;
    }

    _diagLabel = [[UILabel alloc] init];
    _diagLabel.text = @"Interface & Control Diagnostics";
    _diagLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    _diagLabel.userInteractionEnabled = NO;
    _diagLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [btn addSubview:_diagLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_diagLabel.leadingAnchor constraintEqualToAnchor:btn.leadingAnchor constant:16.0],
        [_diagLabel.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor],
        [_diagLabel.trailingAnchor constraintLessThanOrEqualToAnchor:btn.trailingAnchor constant:-16.0],
    ]];
    return btn;
}

- (void)onSwitchChanged:(UISwitch *)sender {
    NSString *propKey = objc_getAssociatedObject(sender, "krPropKey");
    if (propKey) {
        [KryptonSettings.shared setValue:@(sender.isOn) forKey:propKey];
        if ([propKey isEqualToString:@"hudVisible"]) {
            KRToggleStudioHUDVisibility(sender.isOn);
        }
    }
}

- (void)onTapDiagnostics {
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
    UIViewController *presenter = self.ownerVC ?: KRFindKeyWindow().rootViewController;
    while (presenter.presentedViewController) {
        presenter = presenter.presentedViewController;
    }
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)syncSwitchesFromSettings {
    for (UISwitch *sw in _switches) {
        NSString *propKey = objc_getAssociatedObject(sw, "krPropKey");
        if (propKey) {
            BOOL expected = [[KryptonSettings.shared valueForKey:propKey] boolValue];
            if (sw.isOn != expected) {
                sw.on = expected;
            }
        }
    }
}

- (void)refreshDiagnosticsCaption {
    KryptonTelemetry::shared().refreshMemoryFootprint();
    KryptonTelemetrySnapshot s = KryptonTelemetry::shared().snapshot();
    _captionLabel.text = [NSString stringWithFormat:
        @"Alight Motion %@ (%@)  ·  %.0f FPS  ·  %.1f ms  ·  %.0f MB",
        kKryptonTargetVersion,
        kKryptonTargetBuild,
        s.fps,
        s.lastFrameMs,
        s.physFootprintMB];
}

- (void)applyThemeFromTableView:(UITableView *)tableView {
    BOOL isDark = KRIsColorDark(tableView.backgroundColor);

    UIColor *rowBg = isDark
        ? KRColorPanel()
        : [UIColor colorWithRed:1.0 green:1.0 blue:1.0 alpha:1.0];
    UIColor *primaryText = isDark
        ? KRColorTextPrimary()
        : [UIColor colorWithRed:0x3C / 255.0 green:0x43 / 255.0 blue:0x4C / 255.0 alpha:1.0];
    UIColor *mutedText = isDark
        ? KRColorTextSecondary()
        : [UIColor colorWithRed:0x7A / 255.0 green:0x82 / 255.0 blue:0x8F / 255.0 alpha:1.0];
    UIColor *sepColor = isDark
        ? KRColorBorder()
        : [UIColor colorWithRed:0xE5 / 255.0 green:0xE7 / 255.0 blue:0xEB / 255.0 alpha:1.0];
    UIColor *switchTint = KRColorAccentMint();

    for (UITableViewCell *cell in tableView.visibleCells) {
        UIView *titleObj = KRGetObjectProperty(cell, @"titleLabel");
        if ([titleObj isKindOfClass:[UILabel class]]) {
            UILabel *nativeLbl = (UILabel *)titleObj;
            if (nativeLbl.textColor) {
                primaryText = nativeLbl.textColor;
            }
        }
        UIView *swObj = KRGetObjectProperty(cell, @"switchButton");
        if ([swObj isKindOfClass:[UISwitch class]]) {
            UISwitch *nativeSw = (UISwitch *)swObj;
            if (nativeSw.onTintColor) {
                switchTint = nativeSw.onTintColor;
            }
        }
    }

    self.backgroundColor = [UIColor clearColor];
    _rowsCard.backgroundColor = rowBg;
    _headerLabel.textColor = mutedText;
    _captionLabel.textColor = mutedText;
    _topDivider.backgroundColor = sepColor;
    _bottomDivider.backgroundColor = sepColor;
    for (UIView *sep in _separators) {
        sep.backgroundColor = sepColor;
    }
    for (UILabel *lbl in _rowLabels) {
        lbl.textColor = primaryText;
    }
    _diagLabel.textColor = primaryText;
    for (UISwitch *sw in _switches) {
        sw.onTintColor = switchTint;
    }
}

- (CGFloat)updateLayoutForWidth:(CGFloat)width {
    if (width <= 0.0) {
        return 0.0;
    }
    _lastMeasuredWidth = width;
    CGSize fitting = [self systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                      withHorizontalFittingPriority:UILayoutPriorityRequired
                            verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    self.frame = CGRectMake(0.0, 0.0, width, ceil(fitting.height));
    return self.frame.size.height;
}

@end

static void KREnsureNativeSettingsFooter(UIViewController *vc) {
    if (!vc) {
        return;
    }
    UIView *tableObj = KRGetObjectProperty(vc, @"sTableView");
    if (![tableObj isKindOfClass:[UITableView class]]) {
        return;
    }
    UITableView *tv = (UITableView *)tableObj;
    CGFloat width = tv.bounds.size.width;
    if (width <= 0.0) {
        return;
    }

    KryptonNativeSettingsFooterView *footer = objc_getAssociatedObject(vc, kKRSettingsFooterKey);
    if (!footer) {
        UIView *existing = (tv.tableFooterView && ![tv.tableFooterView isKindOfClass:[KryptonNativeSettingsFooterView class]])
            ? tv.tableFooterView
            : nil;
        footer = [[KryptonNativeSettingsFooterView alloc] initWithOwnerVC:vc wrappedFooter:existing];
        objc_setAssociatedObject(vc, kKRSettingsFooterKey, footer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    [footer applyThemeFromTableView:tv];
    [footer syncSwitchesFromSettings];

    if (tv.tableFooterView != footer || fabs(footer.lastMeasuredWidth - width) > 0.5) {
        [footer updateLayoutForWidth:width];
        tv.tableFooterView = footer;
    }
}

void KRInstallHomeUIOverhaulHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class settingsVC = NSClassFromString(@"_TtC12AlightMotion10SettingsVC");
        if (settingsVC) {
            KRHookVoidAfter(settingsVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsureNativeSettingsFooter((UIViewController *)selfObj);
                }
            });
            KRHookVoidBoolAfter(settingsVC, @selector(viewWillAppear:), ^(id selfObj, BOOL animated) {
                (void)animated;
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsureNativeSettingsFooter((UIViewController *)selfObj);
                }
            });
            KRHookVoidAfter(settingsVC, @selector(viewDidLayoutSubviews), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KREnsureNativeSettingsFooter((UIViewController *)selfObj);
                }
            });
        }

        os_log(KRLog(), "Native SettingsVC integration hooks installed");
    });
}
