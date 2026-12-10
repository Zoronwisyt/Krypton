#import "KryptonConfig.h"
#import "KryptonEnginePerf.h"
#import "KryptonHomeUI.h"
#import "KryptonMacOSCompat.h"
#import "KryptonThemeAndUI.h"

__attribute__((constructor))
static void KryptonEntry(void) {
    @autoreleasepool {
        NSString *uuid = nil;
        intptr_t slide = 0;
        KRVerifyHostMachOUUID(&uuid, &slide);
        os_log(KRLog(),
               "KryptonOverhaul loaded (target=%{public}@ build=%{public}@ uuid=%{public}@)",
               kKryptonTargetVersion,
               kKryptonTargetBuild,
               uuid ?: @"unknown");

        KRInstallEnginePerfHooks();
        KRInstallThemeAndUIHooks();
        KRInstallHomeUIOverhaulHooks();
        KRInstallMacOSCompatHooks();
    }
}
