#import "KryptonHomeUI.h"
#import "KryptonConfig.h"
#import "KryptonThemeAndUI.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <objc/runtime.h>

static const void *kKRHomeStyledKey = &kKRHomeStyledKey;
static const void *kKRHomeButtonStyledKey = &kKRHomeButtonStyledKey;
static const void *kKRTopBarBadgeKey = &kKRTopBarBadgeKey;
static const void *kKRTabFeedbackKey = &kKRTabFeedbackKey;

@interface KryptonHomeActionBridge : NSObject
+ (instancetype)shared;
- (void)onTapKryptonPill:(id)sender;
- (void)onButtonTouchDown:(UIControl *)sender;
- (void)onButtonTouchUp:(UIControl *)sender;
@end

@implementation KryptonHomeActionBridge

+ (instancetype)shared {
    static KryptonHomeActionBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[KryptonHomeActionBridge alloc] init];
    });
    return instance;
}

- (void)onTapKryptonPill:(id)sender {
    (void)sender;
    KRPresentKryptonSettingsModal();
}

- (void)onButtonTouchDown:(UIControl *)sender {
    [UIView animateWithDuration:0.12
                          delay:0.0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut
                     animations:^{
        sender.transform = CGAffineTransformMakeScale(0.95, 0.95);
        sender.alpha = 0.85;
    } completion:nil];
}

- (void)onButtonTouchUp:(UIControl *)sender {
    [UIView animateWithDuration:0.22
                          delay:0.0
         usingSpringWithDamping:0.75
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        sender.transform = CGAffineTransformIdentity;
        sender.alpha = 1.0;
    } completion:nil];
}

@end

// MARK: - Styling Helpers

static void KRAttachPressFeedback(UIControl *ctrl) {
    if (!ctrl || objc_getAssociatedObject(ctrl, kKRTabFeedbackKey)) {
        return;
    }
    objc_setAssociatedObject(ctrl, kKRTabFeedbackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    KryptonHomeActionBridge *bridge = [KryptonHomeActionBridge shared];
    [ctrl addTarget:bridge action:@selector(onButtonTouchDown:) forControlEvents:UIControlEventTouchDown];
    [ctrl addTarget:bridge
             action:@selector(onButtonTouchUp:)
   forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
}

static void KRStyleCardSurface(UIView *view, CGFloat radius) {
    if (!view) {
        return;
    }
    view.backgroundColor = KRColorPanel();
    view.layer.cornerRadius = radius;
    view.layer.borderWidth = 1.0;
    view.layer.borderColor = KRColorBorder().CGColor;
    view.layer.shadowColor = [UIColor blackColor].CGColor;
    view.layer.shadowOpacity = 0.28;
    view.layer.shadowRadius = 10.0;
    view.layer.shadowOffset = CGSizeMake(0.0, 4.0);
}

static void KRStylePillControl(UIView *ctrl, BOOL primaryAccent) {
    if (!ctrl) {
        return;
    }
    ctrl.backgroundColor = primaryAccent ? KRColorAccentBlue() : KRColorControl();
    ctrl.layer.cornerRadius = 10.0;
    ctrl.layer.borderWidth = primaryAccent ? 0.0 : 1.0;
    ctrl.layer.borderColor = KRColorBorder().CGColor;
    if ([ctrl isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)ctrl;
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        if (@available(iOS 13.4, *)) {
            btn.pointerInteractionEnabled = YES;
        }
        KRAttachPressFeedback(btn);
    }
}

static void KRStyleDarkTextField(UIView *v) {
    if (![v isKindOfClass:[UITextField class]]) {
        return;
    }
    UITextField *tf = (UITextField *)v;
    tf.backgroundColor = KRColorPanel();
    tf.textColor = KRColorTextPrimary();
    tf.tintColor = KRColorAccentBlue();
    tf.keyboardAppearance = UIKeyboardAppearanceDark;
    tf.layer.cornerRadius = 10.0;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = KRColorBorder().CGColor;
    if (tf.placeholder.length > 0) {
        tf.attributedPlaceholder = [[NSAttributedString alloc]
            initWithString:tf.placeholder
                attributes:@{NSForegroundColorAttributeName: KRColorTextMuted()}];
    }
}

static void KRStyleIconButton(UIView *v) {
    if (!v || objc_getAssociatedObject(v, kKRHomeButtonStyledKey)) {
        return;
    }
    objc_setAssociatedObject(v, kKRHomeButtonStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    v.backgroundColor = KRColorPanel();
    v.layer.cornerRadius = 16.0;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = KRColorBorder().CGColor;
    v.tintColor = KRColorTextPrimary();
    if ([v isKindOfClass:[UIControl class]]) {
        KRAttachPressFeedback((UIControl *)v);
    }
}

static void KRWalkAndRefineLabels(UIView *root, int depth) {
    if (!root || depth > 5) {
        return;
    }
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            if (lbl.font.pointSize >= 14.0) {
                lbl.textColor = KRColorTextPrimary();
            } else {
                lbl.textColor = KRColorTextSecondary();
            }
        } else if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            btn.tintColor = KRColorAccentBlue();
            if (@available(iOS 13.4, *)) {
                btn.pointerInteractionEnabled = YES;
            }
            KRAttachPressFeedback(btn);
        }
        KRWalkAndRefineLabels(sub, depth + 1);
    }
}

static void KRConfigureGlobalDarkAppearance(void) {
    if (!KryptonSettings.shared.uiOverhaulEnabled) {
        return;
    }

    if (@available(iOS 13.0, *)) {
        UINavigationBarAppearance *navApp = [[UINavigationBarAppearance alloc] init];
        [navApp configureWithOpaqueBackground];
        navApp.backgroundColor = KRColorSurface();
        navApp.shadowColor = KRColorBorder();
        navApp.titleTextAttributes = @{NSForegroundColorAttributeName: KRColorTextPrimary()};
        navApp.largeTitleTextAttributes = @{NSForegroundColorAttributeName: KRColorTextPrimary()};
        UINavigationBar.appearance.standardAppearance = navApp;
        UINavigationBar.appearance.scrollEdgeAppearance = navApp;
        UINavigationBar.appearance.compactAppearance = navApp;
        UINavigationBar.appearance.tintColor = KRColorAccentBlue();

        UITabBarAppearance *tabApp = [[UITabBarAppearance alloc] init];
        [tabApp configureWithOpaqueBackground];
        tabApp.backgroundColor = KRColorSurface();
        tabApp.shadowColor = KRColorBorder();
        UITabBar.appearance.standardAppearance = tabApp;
        if (@available(iOS 15.0, *)) {
            UITabBar.appearance.scrollEdgeAppearance = tabApp;
        }
        UITabBar.appearance.tintColor = KRColorAccentBlue();
        UITabBar.appearance.unselectedItemTintColor = KRColorTextMuted();
    }

    UITableView.appearance.backgroundColor = KRColorCanvas();
    UITableView.appearance.separatorColor = KRColorBorder();
    UICollectionView.appearance.backgroundColor = KRColorCanvas();
    UISearchBar.appearance.barTintColor = KRColorSurface();
    UISearchBar.appearance.tintColor = KRColorAccentBlue();
}

// MARK: - Section Stylers

static void KRStyleMainVC(UIViewController *vc) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !vc) {
        return;
    }
    vc.view.backgroundColor = KRColorCanvas();
    vc.view.tintColor = KRColorAccentBlue();

    UIView *mainView = KRGetObjectProperty(vc, @"mainView");
    if ([mainView isKindOfClass:[UIView class]]) {
        mainView.backgroundColor = KRColorCanvas();
    }

    UIView *topBar = KRGetObjectProperty(vc, @"topBar");
    if ([topBar isKindOfClass:[UIView class]]) {
        topBar.backgroundColor = KRColorSurface();
    }

    UIView *topBarContent = KRGetObjectProperty(vc, @"topBarContent");
    if ([topBarContent isKindOfClass:[UIView class]]) {
        topBarContent.backgroundColor = [UIColor clearColor];

        if (!objc_getAssociatedObject(topBarContent, kKRTopBarBadgeKey)) {
            UIButton *krBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            [krBtn setTitle:@"KR" forState:UIControlStateNormal];
            [krBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            krBtn.titleLabel.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightBold];
            krBtn.backgroundColor = KRColorAccentViolet();
            krBtn.layer.cornerRadius = 12.0;
            krBtn.layer.borderWidth = 1.0;
            krBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
            krBtn.contentEdgeInsets = UIEdgeInsetsMake(4.0, 10.0, 4.0, 10.0);
            krBtn.translatesAutoresizingMaskIntoConstraints = NO;
            [krBtn addTarget:[KryptonHomeActionBridge shared]
                      action:@selector(onTapKryptonPill:)
            forControlEvents:UIControlEventTouchUpInside];
            KRAttachPressFeedback(krBtn);
            if (@available(iOS 13.4, *)) {
                krBtn.pointerInteractionEnabled = YES;
            }
            [topBarContent addSubview:krBtn];
            [NSLayoutConstraint activateConstraints:@[
                [krBtn.centerYAnchor constraintEqualToAnchor:topBarContent.centerYAnchor],
                [krBtn.centerXAnchor constraintEqualToAnchor:topBarContent.centerXAnchor],
                [krBtn.heightAnchor constraintEqualToConstant:24.0],
            ]];
            objc_setAssociatedObject(topBarContent, kKRTopBarBadgeKey, krBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    UIView *topUnderLine = KRGetObjectProperty(vc, @"topUnderLineView");
    if ([topUnderLine isKindOfClass:[UIView class]]) {
        topUnderLine.backgroundColor = KRColorBorder();
    }

    UIView *settingBtn = KRGetObjectProperty(vc, @"settingButton");
    if ([settingBtn isKindOfClass:[UIView class]]) {
        KRStyleIconButton(settingBtn);
    }

    UIView *accountBtn = KRGetObjectProperty(vc, @"accountButton");
    if ([accountBtn isKindOfClass:[UIView class]]) {
        KRStyleIconButton(accountBtn);
    }

    UIView *tabBarView = KRGetObjectProperty(vc, @"tabBarView");
    if ([tabBarView isKindOfClass:[UIView class]]) {
        tabBarView.backgroundColor = KRColorSurface();
        tabBarView.layer.borderWidth = 0.75;
        tabBarView.layer.borderColor = KRColorBorder().CGColor;
        tabBarView.layer.shadowColor = [UIColor blackColor].CGColor;
        tabBarView.layer.shadowOpacity = 0.38;
        tabBarView.layer.shadowRadius = 14.0;
        tabBarView.layer.shadowOffset = CGSizeMake(0.0, -4.0);
        KRWalkAndRefineLabels(tabBarView, 0);
    }
}

static void KRStyleHomeVC(UIViewController *vc) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !vc) {
        return;
    }
    vc.view.backgroundColor = KRColorCanvas();

    UIView *feedTable = KRGetObjectProperty(vc, @"feedTableView");
    if ([feedTable isKindOfClass:[UITableView class]]) {
        UITableView *tv = (UITableView *)feedTable;
        tv.backgroundColor = KRColorCanvas();
        tv.separatorColor = [UIColor clearColor];
    }

    UIView *feedCollection = KRGetObjectProperty(vc, @"feedCollectionView");
    if ([feedCollection isKindOfClass:[UICollectionView class]]) {
        feedCollection.backgroundColor = KRColorCanvas();
    }

    UIView *socialView = KRGetObjectProperty(vc, @"feedSocialLinkView");
    if ([socialView isKindOfClass:[UIView class]]) {
        KRStyleCardSurface(socialView, 12.0);
        KRWalkAndRefineLabels(socialView, 0);
    }
}

static void KRStyleProjectsVC(UIViewController *vc) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !vc) {
        return;
    }
    vc.view.backgroundColor = KRColorCanvas();
    UIView *col = KRGetObjectProperty(vc, @"pCollectionView");
    if ([col isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)col;
        cv.backgroundColor = KRColorCanvas();
        cv.alwaysBounceVertical = YES;
        UIEdgeInsets insets = cv.contentInset;
        if (insets.top < 8.0) {
            insets.top = 10.0;
        }
        if (insets.bottom < 88.0) {
            insets.bottom = 88.0;
        }
        cv.contentInset = insets;
    }
}

static void KRStyleProjectsCell(UICollectionViewCell *cell) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !cell) {
        return;
    }
    if (!objc_getAssociatedObject(cell, kKRHomeStyledKey)) {
        objc_setAssociatedObject(cell, kKRHomeStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        cell.backgroundColor = [UIColor clearColor];
        KRStyleCardSurface(cell.contentView, 14.0);
        cell.contentView.clipsToBounds = YES;
    }

    UIView *thumb = KRGetObjectProperty(cell, @"thumbnailImageView");
    if ([thumb isKindOfClass:[UIImageView class]]) {
        UIImageView *iv = (UIImageView *)thumb;
        iv.backgroundColor = KRColorCanvas();
        iv.layer.cornerRadius = 10.0;
        iv.layer.borderWidth = 0.5;
        iv.layer.borderColor = KRColorBorder().CGColor;
        iv.clipsToBounds = YES;
    }

    UIView *nameLbl = KRGetObjectProperty(cell, @"projectNameLabel");
    if ([nameLbl isKindOfClass:[UILabel class]]) {
        UILabel *lbl = (UILabel *)nameLbl;
        lbl.textColor = KRColorTextPrimary();
        lbl.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    }

    UIView *infoLbl = KRGetObjectProperty(cell, @"projectInfoLabel");
    if ([infoLbl isKindOfClass:[UILabel class]]) {
        UILabel *lbl = (UILabel *)infoLbl;
        lbl.textColor = KRColorTextSecondary();
        lbl.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    }

    UIView *bottomLine = KRGetObjectProperty(cell, @"bottomLineView");
    if ([bottomLine isKindOfClass:[UIView class]]) {
        bottomLine.hidden = YES;
    }

    UIView *selectedColor = KRGetObjectProperty(cell, @"selectedColorView");
    if ([selectedColor isKindOfClass:[UIView class]]) {
        selectedColor.backgroundColor = [KRColorAccentBlue() colorWithAlphaComponent:0.18];
        selectedColor.layer.cornerRadius = 14.0;
    }
}

static void KRStyleGenericCardView(UIView *view) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !view) {
        return;
    }
    if ([view isKindOfClass:[UICollectionViewCell class]]) {
        UICollectionViewCell *cell = (UICollectionViewCell *)view;
        cell.backgroundColor = [UIColor clearColor];
        KRStyleCardSurface(cell.contentView, 14.0);
        cell.contentView.clipsToBounds = YES;
        KRWalkAndRefineLabels(cell.contentView, 0);
    } else if ([view isKindOfClass:[UITableViewCell class]]) {
        UITableViewCell *cell = (UITableViewCell *)view;
        cell.backgroundColor = KRColorSurface();
        cell.contentView.backgroundColor = KRColorSurface();
        KRWalkAndRefineLabels(cell.contentView, 0);
    } else {
        view.backgroundColor = KRColorSurface();
        KRWalkAndRefineLabels(view, 0);
    }
}

static void KRStyleCreateVC(UIViewController *vc) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !vc) {
        return;
    }
    vc.view.tintColor = KRColorAccentBlue();

    UIView *dimmBtn = KRGetObjectProperty(vc, @"dimmButton");
    if ([dimmBtn isKindOfClass:[UIView class]]) {
        dimmBtn.backgroundColor = [UIColor colorWithRed:0x05 / 255.0 green:0x06 / 255.0 blue:0x09 / 255.0 alpha:0.76];
    }

    UIView *contentArea = KRGetObjectProperty(vc, @"contentAreaView");
    if ([contentArea isKindOfClass:[UIView class]]) {
        contentArea.backgroundColor = KRColorSurface();
        contentArea.layer.cornerRadius = 20.0;
        contentArea.layer.borderWidth = 1.0;
        contentArea.layer.borderColor = KRColorBorder().CGColor;
        contentArea.layer.shadowColor = [UIColor blackColor].CGColor;
        contentArea.layer.shadowOpacity = 0.55;
        contentArea.layer.shadowRadius = 24.0;
        contentArea.layer.shadowOffset = CGSizeMake(0.0, 12.0);
    }

    UIView *tabArea = KRGetObjectProperty(vc, @"tabAreaView");
    if ([tabArea isKindOfClass:[UIView class]]) {
        tabArea.backgroundColor = KRColorPanel();
        tabArea.layer.cornerRadius = 10.0;
        tabArea.layer.borderWidth = 1.0;
        tabArea.layer.borderColor = KRColorBorder().CGColor;
    }

    UIView *selectedTab = KRGetObjectProperty(vc, @"selectedTabView");
    if ([selectedTab isKindOfClass:[UIView class]]) {
        selectedTab.backgroundColor = KRColorAccentBlue();
        selectedTab.layer.cornerRadius = 2.0;
    }

    UIView *bgArea = KRGetObjectProperty(vc, @"backgroundAreaView");
    if ([bgArea isKindOfClass:[UIView class]]) {
        bgArea.backgroundColor = [UIColor clearColor];
    }

    NSArray<NSString *> *primaryLabelProps = @[
        @"titleLabel", @"titleResolutionLabel", @"titleFrameRateLabel", @"titleBackgroundLabel",
    ];
    for (NSString *prop in primaryLabelProps) {
        UIView *v = KRGetObjectProperty(vc, prop);
        if ([v isKindOfClass:[UILabel class]]) {
            ((UILabel *)v).textColor = KRColorTextPrimary();
        }
    }

    UIView *subLbl = KRGetObjectProperty(vc, @"titleResolutionSubLabel");
    if ([subLbl isKindOfClass:[UILabel class]]) {
        ((UILabel *)subLbl).textColor = KRColorTextSecondary();
    }

    NSArray<NSString *> *fieldProps = @[@"titleField", @"valueWidthField", @"valueHeightField"];
    for (NSString *prop in fieldProps) {
        KRStyleDarkTextField(KRGetObjectProperty(vc, prop));
    }

    NSArray<NSString *> *pillProps = @[
        @"resRatio16v9", @"resRatio9v16", @"resRatio4v5", @"resRatio1v1", @"resRatio4v3", @"resRatioCustom",
        @"unlinkButton", @"valueResolutionButton", @"valueFrameRateButton", @"valueBackgroundButton",
    ];
    for (NSString *prop in pillProps) {
        KRStylePillControl(KRGetObjectProperty(vc, prop), NO);
    }

    UIView *createBtn = KRGetObjectProperty(vc, @"createButton");
    if ([createBtn isKindOfClass:[UIView class]]) {
        KRStylePillControl(createBtn, YES);
        createBtn.layer.cornerRadius = 12.0;
    }

    UIView *templateBtn = KRGetObjectProperty(vc, @"startFromTemplateButton");
    if ([templateBtn isKindOfClass:[UIView class]]) {
        KRStylePillControl(templateBtn, NO);
        templateBtn.layer.cornerRadius = 12.0;
    }
}

static void KRStyleSettingsVC(UIViewController *vc) {
    if (!KryptonSettings.shared.uiOverhaulEnabled || !vc) {
        return;
    }
    vc.view.backgroundColor = KRColorCanvas();
    vc.view.tintColor = KRColorAccentBlue();

    UIView *containerView = KRGetObjectProperty(vc, @"containerView");
    if ([containerView isKindOfClass:[UIView class]]) {
        containerView.backgroundColor = KRColorSurface();
        containerView.layer.borderWidth = 1.0;
        containerView.layer.borderColor = KRColorBorder().CGColor;
    }

    UIView *dimmView = KRGetObjectProperty(vc, @"dimmView");
    if ([dimmView isKindOfClass:[UIView class]]) {
        dimmView.backgroundColor = [UIColor colorWithRed:0x05 / 255.0 green:0x06 / 255.0 blue:0x09 / 255.0 alpha:0.65];
    }

    UIView *sTable = KRGetObjectProperty(vc, @"sTableView");
    if ([sTable isKindOfClass:[UITableView class]]) {
        UITableView *tv = (UITableView *)sTable;
        tv.backgroundColor = KRColorCanvas();
        tv.separatorColor = KRColorBorder();
    }
}

// MARK: - Hook Installation

void KRInstallHomeUIOverhaulHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        KRConfigureGlobalDarkAppearance();

        // Enforce dark UIUserInterfaceStyle across all UIWindows (including SwiftUI HostingControllers).
        KRHookVoidAfter([UIWindow class], @selector(makeKeyAndVisible), ^(id selfObj) {
            if (!KryptonSettings.shared.uiOverhaulEnabled || ![selfObj isKindOfClass:[UIWindow class]]) {
                return;
            }
            UIWindow *win = (UIWindow *)selfObj;
            if (@available(iOS 13.0, *)) {
                win.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
            }
            win.tintColor = KRColorAccentBlue();
            win.backgroundColor = KRColorCanvas();
        });

        // Main shell & Navigation tabs
        Class mainNC = NSClassFromString(@"_TtC12AlightMotion6MainNC");
        if (mainNC) {
            KRHookVoidAfter(mainNC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UINavigationController class]]) {
                    UINavigationController *nc = (UINavigationController *)selfObj;
                    nc.view.backgroundColor = KRColorCanvas();
                    nc.navigationBar.barStyle = UIBarStyleBlack;
                    nc.navigationBar.tintColor = KRColorAccentBlue();
                }
            });
        }

        Class mainVC = NSClassFromString(@"_TtC12AlightMotion6MainVC");
        if (mainVC) {
            KRHookVoidAfter(mainVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleMainVC((UIViewController *)selfObj);
                }
            });
            KRHookVoidBoolAfter(mainVC, @selector(viewWillAppear:), ^(id selfObj, BOOL animated) {
                (void)animated;
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleMainVC((UIViewController *)selfObj);
                }
            });
            KRHookVoidAfter(mainVC, @selector(viewDidLayoutSubviews), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleMainVC((UIViewController *)selfObj);
                }
            });
        }

        // Home & Feed
        Class homeVC = NSClassFromString(@"_TtC12AlightMotion6HomeVC");
        if (homeVC) {
            KRHookVoidAfter(homeVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleHomeVC((UIViewController *)selfObj);
                }
            });
            KRHookVoidBoolAfter(homeVC, @selector(viewWillAppear:), ^(id selfObj, BOOL animated) {
                (void)animated;
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleHomeVC((UIViewController *)selfObj);
                }
            });
        }

        Class feedVC = NSClassFromString(@"_TtC12AlightMotion6FeedVC");
        if (feedVC) {
            KRHookVoidAfter(feedVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    ((UIViewController *)selfObj).view.backgroundColor = KRColorCanvas();
                }
            });
        }

        // Projects Section
        Class projectsVC = NSClassFromString(@"_TtC12AlightMotion10ProjectsVC");
        if (projectsVC) {
            KRHookVoidAfter(projectsVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleProjectsVC((UIViewController *)selfObj);
                }
            });
            KRHookVoidBoolAfter(projectsVC, @selector(viewWillAppear:), ^(id selfObj, BOOL animated) {
                (void)animated;
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleProjectsVC((UIViewController *)selfObj);
                }
            });
        }

        Class projectsCell = NSClassFromString(@"_TtC12AlightMotion12ProjectsCell");
        if (projectsCell) {
            KRHookVoidAfter(projectsCell, @selector(awakeFromNib), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UICollectionViewCell class]]) {
                    KRStyleProjectsCell((UICollectionViewCell *)selfObj);
                }
            });
            KRHookVoidBoolAfter(projectsCell, @selector(setHighlighted:), ^(id selfObj, BOOL highlighted) {
                if (!KryptonSettings.shared.uiOverhaulEnabled || ![selfObj isKindOfClass:[UICollectionViewCell class]]) {
                    return;
                }
                UICollectionViewCell *cell = (UICollectionViewCell *)selfObj;
                [UIView animateWithDuration:0.16
                                      delay:0.0
                                    options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut
                                 animations:^{
                    cell.contentView.transform = highlighted
                        ? CGAffineTransformMakeScale(0.97, 0.97)
                        : CGAffineTransformIdentity;
                    cell.contentView.layer.borderColor = highlighted
                        ? KRColorAccentBlue().CGColor
                        : KRColorBorder().CGColor;
                } completion:nil];
            });
        }

        Class projHeader = NSClassFromString(@"_TtC12AlightMotion26ProjectsReusableHeaderView");
        if (projHeader) {
            KRHookVoidAfter(projHeader, @selector(awakeFromNib), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIView class]]) {
                    UIView *v = (UIView *)selfObj;
                    v.backgroundColor = [UIColor clearColor];
                    KRWalkAndRefineLabels(v, 0);
                }
            });
        }

        // Templates, Tutorials & Elements VCs
        NSArray<NSString *> *templateAndElementVCs = @[
            @"_TtC12AlightMotion10TutorialVC",
            @"_TtC12AlightMotion16GettingStartedVC",
            @"_TtC12AlightMotion10NextStepVC",
            @"_TtC12AlightMotion10ElementsVC",
            @"_TtC12AlightMotion12MyElementsVC",
            @"_TtC12AlightMotion18FeaturedElementsVC",
            @"_TtC12AlightMotion38TemplateBasedLivePreviewViewController",
        ];
        for (NSString *clsName in templateAndElementVCs) {
            Class c = NSClassFromString(clsName);
            if (c) {
                KRHookVoidAfter(c, @selector(viewDidLoad), ^(id selfObj) {
                    if ([selfObj isKindOfClass:[UIViewController class]]) {
                        ((UIViewController *)selfObj).view.backgroundColor = KRColorCanvas();
                    }
                });
            }
        }

        // Home, Feed, Template & Element Cards
        NSArray<NSString *> *cardCells = @[
            @"_TtC12AlightMotion12FeedCardCell",
            @"_TtC12AlightMotion14FeedEffectCell",
            @"_TtC12AlightMotion22FullCollectionViewCell",
            @"_TtC12AlightMotion17FullTableViewCell",
            @"_TtC12AlightMotion19BottomTableViewCell",
            @"_TtC12AlightMotion17LeftTableViewCell",
            @"_TtC12AlightMotion18SplitTableViewCell",
            @"_TtC12AlightMotion19EffectTableViewCell",
            @"_TtC12AlightMotion33DownloadableProjectCollectionCell",
            @"_TtC12AlightMotion32MoreSampleProjectsCollectionCell",
            @"_TtC12AlightMotion22TutorialCollectionCell",
            @"_TtC12AlightMotion12ElementsCell",
            @"_TtC12AlightMotion19FeaturedElementCell",
            @"_TtC12AlightMotion13MyElementCell",
        ];
        for (NSString *clsName in cardCells) {
            Class c = NSClassFromString(clsName);
            if (c) {
                KRHookVoidAfter(c, @selector(awakeFromNib), ^(id selfObj) {
                    if ([selfObj isKindOfClass:[UIView class]]) {
                        KRStyleGenericCardView((UIView *)selfObj);
                    }
                });
            }
        }

        // New Project Creation Modal
        Class createVC = NSClassFromString(@"_TtC12AlightMotion8CreateVC");
        if (createVC) {
            KRHookVoidAfter(createVC, @selector(viewDidLoad), ^(id selfObj) {
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleCreateVC((UIViewController *)selfObj);
                }
            });
            KRHookVoidBoolAfter(createVC, @selector(viewWillAppear:), ^(id selfObj, BOOL animated) {
                (void)animated;
                if ([selfObj isKindOfClass:[UIViewController class]]) {
                    KRStyleCreateVC((UIViewController *)selfObj);
                }
            });
        }

        // Settings Section
        NSArray<NSString *> *settingsVCs = @[
            @"_TtC12AlightMotion19SettingsContainerVC",
            @"_TtC12AlightMotion10SettingsNC",
            @"_TtC12AlightMotion10SettingsVC",
            @"_TtC12AlightMotion7AboutVC",
            @"_TtC12AlightMotion11MyAccountVC",
            @"_TtC12AlightMotion13UsedStorageVC",
        ];
        for (NSString *clsName in settingsVCs) {
            Class c = NSClassFromString(clsName);
            if (c) {
                KRHookVoidAfter(c, @selector(viewDidLoad), ^(id selfObj) {
                    if ([selfObj isKindOfClass:[UIViewController class]]) {
                        KRStyleSettingsVC((UIViewController *)selfObj);
                    }
                });
            }
        }

        NSArray<NSString *> *settingsCells = @[
            @"_TtC12AlightMotion18SettingsHeaderView",
            @"_TtC12AlightMotion16SettingTitleCell",
            @"_TtC12AlightMotion18SettingSegmentCell",
            @"_TtC12AlightMotion17SettingSwitchCell",
            @"_TtC12AlightMotion15SettingPushCell",
            @"_TtC12AlightMotion17SettingActionCell",
            @"_TtC12AlightMotion15SettingLinkCell",
            @"_TtC12AlightMotion14SettingSepCell",
            @"_TtC12AlightMotion16SettingPopupCell",
        ];
        for (NSString *clsName in settingsCells) {
            Class c = NSClassFromString(clsName);
            if (c) {
                KRHookVoidAfter(c, @selector(awakeFromNib), ^(id selfObj) {
                    if ([selfObj isKindOfClass:[UIView class]]) {
                        KRStyleGenericCardView((UIView *)selfObj);
                    }
                });
            }
        }

        os_log(KRLog(), "HomeUIOverhaul hooks installed");
    });
}
