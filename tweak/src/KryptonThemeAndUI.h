#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void KRInstallThemeAndUIHooks(void);
void KRToggleStudioHUDVisibility(BOOL visible);
void KRPresentKryptonSettingsModal(void);
NSDictionary *KRRunControlAuditInKeyWindow(void);

NS_ASSUME_NONNULL_END
