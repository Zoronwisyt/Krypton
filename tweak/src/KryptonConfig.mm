#import "KryptonConfig.h"

#include <cstdlib>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <uuid/uuid.h>

NSString *const kKryptonTargetVersion = @"6.2.60";
NSString *const kKryptonTargetBuild = @"869";
NSString *const kKryptonExpectedMachOUUID = @"83B26E67-DEFE-3DDB-9F91-482E576A3570";

os_log_t KRLog(void) {
    static os_log_t logHandle = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        logHandle = os_log_create("com.krypton.overhaul", "core");
    });
    return logHandle;
}

BOOL KRVerifyHostMachOUUID(NSString **outUUID, intptr_t *outSlide) {
    const struct mach_header *hdr = _dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    if (outSlide) {
        *outSlide = slide;
    }
    if (!hdr || hdr->magic != MH_MAGIC_64) {
        os_log_error(KRLog(), "Host image header missing or not MH_MAGIC_64");
        return NO;
    }

    const struct mach_header_64 *hdr64 = (const struct mach_header_64 *)hdr;
    const uint8_t *ptr = (const uint8_t *)(hdr64 + 1);
    const uint8_t *end = ptr + hdr64->sizeofcmds;

    for (uint32_t i = 0; i < hdr64->ncmds; ++i) {
        if (ptr + sizeof(struct load_command) > end) {
            break;
        }
        const struct load_command *lc = (const struct load_command *)ptr;
        if (lc->cmdsize < sizeof(struct load_command) || ptr + lc->cmdsize > end) {
            break;
        }
        if (lc->cmd == LC_UUID && lc->cmdsize >= sizeof(struct uuid_command)) {
            const struct uuid_command *uc = (const struct uuid_command *)lc;
            uuid_string_t uuidBuf;
            uuid_unparse_upper(uc->uuid, uuidBuf);
            NSString *uuidStr = [NSString stringWithUTF8String:uuidBuf];
            if (outUUID) {
                *outUUID = uuidStr;
            }
            BOOL matches = [uuidStr isEqualToString:kKryptonExpectedMachOUUID];
            os_log(KRLog(), "Host Mach-O UUID=%{public}@ slide=0x%lx matches=%d",
                   uuidStr, (long)slide, matches);
            return matches;
        }
        ptr += lc->cmdsize;
    }
    return NO;
}

BOOL KRHookInstanceMethod(Class cls, SEL sel, IMP (^makeIMP)(IMP *origSlot)) {
    if (!cls || !sel || !makeIMP) {
        return NO;
    }
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) {
        return NO;
    }

    IMP *origSlot = (IMP *)std::malloc(sizeof(IMP));
    if (!origSlot) {
        return NO;
    }
    *origSlot = method_getImplementation(method);

    IMP newIMP = makeIMP(origSlot);
    if (!newIMP) {
        std::free(origSlot);
        return NO;
    }

    const char *types = method_getTypeEncoding(method);
    BOOL didAdd = class_addMethod(cls, sel, newIMP, types);
    if (!didAdd) {
        *origSlot = method_setImplementation(method, newIMP);
    }
    return YES;
}

BOOL KRHookVoidAfter(Class cls, SEL sel, void (^afterBlock)(id selfObj)) {
    if (!afterBlock) {
        return NO;
    }
    void (^copiedAfter)(id) = [afterBlock copy];
    return KRHookInstanceMethod(cls, sel, ^IMP(IMP *origSlot) {
        return imp_implementationWithBlock(^(id selfObj) {
            IMP orig = *origSlot;
            if (orig) {
                ((void (*)(id, SEL))orig)(selfObj, sel);
            }
            copiedAfter(selfObj);
        });
    });
}

BOOL KRHookVoidBoolAfter(Class cls, SEL sel, void (^afterBlock)(id selfObj, BOOL arg)) {
    if (!afterBlock) {
        return NO;
    }
    void (^copiedAfter)(id, BOOL) = [afterBlock copy];
    return KRHookInstanceMethod(cls, sel, ^IMP(IMP *origSlot) {
        return imp_implementationWithBlock(^(id selfObj, BOOL arg) {
            IMP orig = *origSlot;
            if (orig) {
                ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, arg);
            }
            copiedAfter(selfObj, arg);
        });
    });
}

id KRGetObjectProperty(id obj, NSString *selectorName) {
    if (!obj || !selectorName.length) {
        return nil;
    }
    SEL sel = NSSelectorFromString(selectorName);
    if (!sel || ![obj respondsToSelector:sel]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

UIColor *KRColorCanvas(void) {
    return [UIColor colorWithRed:0x18 / 255.0 green:0x1B / 255.0 blue:0x23 / 255.0 alpha:1.0];
}
UIColor *KRColorSurface(void) {
    return [UIColor colorWithRed:0x19 / 255.0 green:0x1B / 255.0 blue:0x27 / 255.0 alpha:1.0];
}
UIColor *KRColorPanel(void) {
    return [UIColor colorWithRed:0x20 / 255.0 green:0x23 / 255.0 blue:0x32 / 255.0 alpha:1.0];
}
UIColor *KRColorControl(void) {
    return [UIColor colorWithRed:0x29 / 255.0 green:0x2D / 255.0 blue:0x40 / 255.0 alpha:1.0];
}
UIColor *KRColorBorder(void) {
    return [UIColor colorWithRed:0x34 / 255.0 green:0x39 / 255.0 blue:0x4F / 255.0 alpha:0.65];
}
UIColor *KRColorIconMuted(void) {
    return [UIColor colorWithRed:0x98 / 255.0 green:0x99 / 255.0 blue:0x9E / 255.0 alpha:1.0];
}
UIColor *KRColorTextPrimary(void) {
    return [UIColor colorWithRed:0xF2 / 255.0 green:0xF3 / 255.0 blue:0xF7 / 255.0 alpha:1.0];
}
UIColor *KRColorTextSecondary(void) {
    return [UIColor colorWithRed:0xA8 / 255.0 green:0xAB / 255.0 blue:0xB5 / 255.0 alpha:1.0];
}
UIColor *KRColorTextMuted(void) {
    return [UIColor colorWithRed:0x6E / 255.0 green:0x73 / 255.0 blue:0x85 / 255.0 alpha:1.0];
}
UIColor *KRColorAccentMint(void) {
    return [UIColor colorWithRed:0x00 / 255.0 green:0xE5 / 255.0 blue:0x95 / 255.0 alpha:1.0];
}
UIColor *KRColorAccentBlue(void) {
    return KRColorAccentMint();
}
UIColor *KRColorAccentViolet(void) {
    return KRColorAccentMint();
}

UIImage *KRNativeIconNamed(NSArray<NSString *> *assetNames, NSString *sfSymbolFallback) {
    for (NSString *name in assetNames) {
        if (!name.length) {
            continue;
        }
        UIImage *img = [UIImage imageNamed:name];
        if (img) {
            return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
    }
    if (sfSymbolFallback.length) {
        if (@available(iOS 13.0, *)) {
            UIImageSymbolConfiguration *cfg =
                [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightMedium];
            UIImage *sym = [UIImage systemImageNamed:sfSymbolFallback withConfiguration:cfg];
            if (sym) {
                return [sym imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            }
        }
    }
    return nil;
}

UIWindow *KRFindKeyWindow(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (!app) {
        return nil;
    }
    UIWindow *fallback = nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *win in ws.windows) {
            if (win.isKeyWindow) {
                return win;
            }
            if (!fallback && !win.isHidden) {
                fallback = win;
            }
        }
    }
    return fallback;
}

static UIViewController *KRSearchVC(UIViewController *root, Class targetClass) {
    if (!root || !targetClass) {
        return nil;
    }
    if ([root isKindOfClass:targetClass]) {
        return root;
    }
    if (root.presentedViewController) {
        UIViewController *found = KRSearchVC(root.presentedViewController, targetClass);
        if (found) {
            return found;
        }
    }
    for (UIViewController *child in root.childViewControllers) {
        UIViewController *found = KRSearchVC(child, targetClass);
        if (found) {
            return found;
        }
    }
    return nil;
}

UIViewController *KRFindActiveViewControllerOfClassName(NSString *className) {
    if (!className.length) {
        return nil;
    }
    Class targetClass = NSClassFromString(className);
    if (!targetClass) {
        return nil;
    }
    UIWindow *win = KRFindKeyWindow();
    if (!win.rootViewController) {
        return nil;
    }
    return KRSearchVC(win.rootViewController, targetClass);
}

BOOL KRInvokeAction(id target, SEL sel, id sender) {
    if (!target || !sel || ![target respondsToSelector:sel]) {
        return NO;
    }
    ((void (*)(id, SEL, id))objc_msgSend)(target, sel, sender);
    return YES;
}

BOOL KRInvokeVoid(id target, SEL sel) {
    if (!target || !sel || ![target respondsToSelector:sel]) {
        return NO;
    }
    ((void (*)(id, SEL))objc_msgSend)(target, sel);
    return YES;
}

@implementation KryptonSettings

+ (instancetype)shared {
    static KryptonSettings *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[KryptonSettings alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud registerDefaults:@{
            @"Krypton.uiOverhaulEnabled": @YES,
            @"Krypton.proMotionEnabled": @YES,
            @"Krypton.metalZeroCopyEnabled": @YES,
            @"Krypton.autoreleaseDrainEnabled": @YES,
            @"Krypton.memoryGuardEnabled": @YES,
            @"Krypton.macOSInputEnabled": @YES,
            @"Krypton.hudVisible": @YES,
        }];
    }
    return self;
}

- (BOOL)uiOverhaulEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.uiOverhaulEnabled"];
}
- (void)setUiOverhaulEnabled:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.uiOverhaulEnabled"];
}

- (BOOL)proMotionEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.proMotionEnabled"];
}
- (void)setProMotionEnabled:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.proMotionEnabled"];
}

- (BOOL)metalZeroCopyEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.metalZeroCopyEnabled"];
}
- (void)setMetalZeroCopyEnabled:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.metalZeroCopyEnabled"];
}

- (BOOL)autoreleaseDrainEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.autoreleaseDrainEnabled"];
}
- (void)setAutoreleaseDrainEnabled:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.autoreleaseDrainEnabled"];
}

- (BOOL)memoryGuardEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.memoryGuardEnabled"];
}
- (void)setMemoryGuardEnabled:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.memoryGuardEnabled"];
}

- (BOOL)macOSInputEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.macOSInputEnabled"];
}
- (void)setMacOSInputEnabled:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.macOSInputEnabled"];
}

- (BOOL)hudVisible {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"Krypton.hudVisible"];
}
- (void)setHudVisible:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:@"Krypton.hudVisible"];
}

@end

KryptonTelemetry &KryptonTelemetry::shared() {
    static KryptonTelemetry instance;
    return instance;
}

void KryptonTelemetry::recordCompositedFrame(double durationMs) {
    lastFrameMs_.store(durationMs, std::memory_order_relaxed);
    double prevAvg = avgFrameMs_.load(std::memory_order_relaxed);
    double nextAvg = (prevAvg <= 0.0) ? durationMs : (prevAvg * 0.90 + durationMs * 0.10);
    avgFrameMs_.store(nextAvg, std::memory_order_relaxed);
    compositedFrames_.fetch_add(1, std::memory_order_relaxed);
}

void KryptonTelemetry::recordDisplayTick(double deltaSec) {
    if (deltaSec <= 0.0001 || deltaSec > 1.0) {
        return;
    }
    double instFps = 1.0 / deltaSec;
    double prev = fps_.load(std::memory_order_relaxed);
    double smoothed = (prev <= 0.0) ? instFps : (prev * 0.85 + instFps * 0.15);
    fps_.store(smoothed, std::memory_order_relaxed);
}

void KryptonTelemetry::refreshMemoryFootprint() {
    task_vm_info_data_t vmInfo;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vmInfo, &count);
    if (kr == KERN_SUCCESS) {
        double mb = static_cast<double>(vmInfo.phys_footprint) / (1024.0 * 1024.0);
        physFootprintMB_.store(mb, std::memory_order_relaxed);
    }
}

KryptonTelemetrySnapshot KryptonTelemetry::snapshot() const {
    KryptonTelemetrySnapshot s{};
    s.fps = fps_.load(std::memory_order_relaxed);
    s.lastFrameMs = lastFrameMs_.load(std::memory_order_relaxed);
    s.avgFrameMs = avgFrameMs_.load(std::memory_order_relaxed);
    s.compositedFrames = compositedFrames_.load(std::memory_order_relaxed);
    s.physFootprintMB = physFootprintMB_.load(std::memory_order_relaxed);
    return s;
}
