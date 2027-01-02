// SystemBoxPrefs.m — reverse-engineered draft of SystemX (SystemBox) preference bundle.
// Source binary: SystemBoxPrefs.bundle/SystemBoxPrefs, arm64e slice, version 1.5-8end.
// Addresses in comments are arm64e virtual addresses (image base 0) of the original IMPs.
// This is a reconstruction, not the original source. Uncertain spots were marked
// placeholders + address; batch4 resolves most constants from the disassembly (see
// batch4.md). Avatar bytes remain unextracted.
//
// Build notes (Theos): link UIKit, Foundation, CoreGraphics, MobileCoreServices,
// private Preferences framework, and libroothide (jbroot). Compile as ObjC with ARC
// (original uses objc_storeStrong / .cxx_destruct). jbroot is a C++ symbol in
// libroothide (__Z6jbrootP8NSString), hence the asm label below; alternatively
// rename this file to .mm and declare it as a C++ function.

#import <Foundation/Foundation.h>
#import "../SystemBox/SBXProbe.h"
#import <notify.h>
#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <CoreGraphics/CoreGraphics.h>
#include <spawn.h>
#include <unistd.h>
#include <dlfcn.h>
#include <math.h>
#include <sys/wait.h>

// ---- Minimal Preferences.framework declarations (Theos private headers provide these) ----
@class PSSpecifier;
@interface PSListController : UIViewController <UITableViewDataSource, UITableViewDelegate> {
    NSMutableArray *_specifiers; // _OBJC_IVAR_$_PSListController._specifiers in the original
}
@property (nonatomic, retain) NSMutableArray *specifiers;
@property (nonatomic, retain) PSSpecifier *specifier;
- (id)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (PSSpecifier *)specifierAtIndexPath:(NSIndexPath *)indexPath;
- (id)cachedCellForSpecifier:(PSSpecifier *)specifier;
- (UITableView *)table;
- (void)reloadSpecifiers;
- (void)reloadSpecifier:(PSSpecifier *)specifier animated:(BOOL)animated;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath;
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath;
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath;
@end
@interface PSSpecifier : NSObject
@property (nonatomic, retain) NSString *name;
@property (nonatomic, assign) id target;
+ (id)preferenceSpecifierNamed:(NSString *)name target:(id)target set:(SEL)set get:(SEL)get
                        detail:(Class)detail cell:(NSInteger)cell edit:(Class)edit;
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)property forKey:(NSString *)key;
- (id)performGetter;
- (void)performSetterWithValue:(id)value;
@end
@interface PSTableCell : UITableViewCell
@property (nonatomic, retain) PSSpecifier *specifier;
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier;
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier;
@end
@interface PSControlTableCell : PSTableCell
- (UIControl *)control;
- (void)setValue:(id)value;
@end
extern NSString *const PSCellClassKey;

// libroothide jbroot 经 dlsym 守卫解析，未预加载时扫描 RootHide jbroot 目录兜底
static NSString *jbroot(NSString *path) {
    // 设置页 bundle 就在当前 jbroot 内,dladdr 推导最可靠;与 Tweak 侧同一套,
    // 避免 libroothide 未加载时扫描到残留 jbroot、写进另一份偏好文件,
    // 表现为开关开了 SpringBoard 却读不到(双阴影只能开一个)
    {
        Dl_info info;
        if (dladdr((void *)jbroot, &info) && info.dli_fname) {
            NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
            NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
            if (marker.location != NSNotFound) {
                NSRange slash = [imagePath rangeOfString:@"/" options:0
                    range:NSMakeRange(marker.location + 1,
                                      imagePath.length - marker.location - 1)];
                if (slash.location != NSNotFound)
                    return [[imagePath substringToIndex:slash.location]
                            stringByAppendingString:path];
            }
        }
    }
    typedef NSString *(*SBJBRootFn)(NSString *);
    static SBJBRootFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (SBJBRootFn)dlsym(RTLD_DEFAULT, "__Z6jbrootP8NSString");
    });
    if (fn) { NSString *r = fn(path); if (r.length) return r; }
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    NSArray *entries = [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:bundleDir error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    NSString *firstCandidate = nil;
    for (NSString *entry in entries) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *candidate = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:path];
        if (!firstCandidate) firstCandidate = candidate;
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate])
            return candidate; // 与 Tweak 侧一致:优先已存在文件,避免写进残留 jbroot
    }
    return firstCandidate ?: path;
}

static NSString *const kSBPrefsPath = @"/var/mobile/Library/Preferences/com.systembox.plist";
static NSString *const kSBPrefsChanged = @"com.systembox.prefschanged";

// ---------- Shared helpers (static functions in the original) ----------

// sub_86d4 / inlined everywhere: mutable copy of the prefs plist, or empty dict.
static NSMutableDictionary *SBXMigrateFullscreenKeys(NSMutableDictionary *dict) {
    id oldFullscreen = dict[@"cameraFullscreenEnabled"];
    if ([oldFullscreen isKindOfClass:[NSNumber class]] ||
        [oldFullscreen isKindOfClass:[NSString class]]) {
        if (!dict[@"cameraFullscreenPhotoEnabled"])
            dict[@"cameraFullscreenPhotoEnabled"] = oldFullscreen;
        if (!dict[@"cameraFullscreenVideoEnabled"])
            dict[@"cameraFullscreenVideoEnabled"] = oldFullscreen;
    }
    [dict removeObjectForKey:@"cameraFullscreenEnabled"];
    return dict;
}
static NSMutableDictionary *SBLoadMutablePrefs(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:jbroot(kSBPrefsPath)];
    return SBXMigrateFullscreenKeys(dict ? [dict mutableCopy]
                                         : [NSMutableDictionary dictionary]);
}
static NSDictionary *sbxPrefsCache;
static NSDictionary *SBLoadPrefs(void) {
    // cellForRow 每 cell 都调 readPreferenceValue:全量读 plist 是列表
    // 滑动空白/掉帧一因。缓存字典,写偏好时失效(见 SBWritePrefsAndNotify)。
    if (!sbxPrefsCache) {
        NSDictionary *dict =
            [NSDictionary dictionaryWithContentsOfFile:jbroot(kSBPrefsPath)];
        sbxPrefsCache = dict
            ? SBXMigrateFullscreenKeys([dict mutableCopy]) : @{};
    }
    return sbxPrefsCache;
}
// sub_da88 and inlined elsewhere: write atomically + Darwin notification.
static NSSet<NSString *> *SBXPrefWhitelist(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            @"allowSelectAll", @"autoLockDayHour", @"autoLockDayMinute",
            @"autoLockDayTimeout", @"autoLockEnabled", @"autoLockPrevMaxInactivity", @"autoLockNightHour",
            @"autoLockNightMinute", @"autoLockNightTimeout",
            @"brightnessEnhanceEnabled", @"controlCenterPercentEnabled",
            @"disableLockScreenChargingWake", @"disableLockScreenTodayView",
            @"disableOpenProtection", @"disableSwipeUp",
            @"disableTodayViewEditButton", @"dockReflectionUltraClearEnabled",
            @"dockReflectionUltraClearSpacingOffset", @"enableFolder4x4",
            @"fakeBatteryPercent", @"fiveGAEnabled", @"folderPreviewIconScale",
            @"gracefulCloseFolder", @"hideBannerNotificationBadges",
            @"hideDesktopSearchPill", @"hideForYouTab", @"hideOneUpScrubber",
            @"hidePeopleAndPlaces", @"hideSearchTab", @"hideZoomLevelControl",
            @"internalStorageEnabled", @"kbDefaultEnabled",
            @"lockScreenBottomCornerRadius", @"lockScreenBottomCornersEnabled",
            @"lockScreenTimeSeconds", @"magSafeChargingAnimation",
            @"markAlbumsAsNotUserCreated", @"noLockAfterRespring",
            @"oledKeyboardEnabled", @"photoHideEnabled", @"pipHookEnabled",
            @"ringVolumeEnabled", @"safariDownloadClearEnabled",
            @"saveIconLayout", @"screenRecordingDND", @"touch3DAcceleration",
            @"twoFingerDoubleTapClearNotifications", @"unlockZoomScale",
            @"disableAppLibrary", @"folderExpandedTitleEnabled",
            @"folderExpandedTitleMode", @"folderMultiItemDrag",
            @"widgetMultiItemDrag",
            @"hideFolderTitleBackground",
            @"appStoreAdEnabled", @"noCShareEnabled", @"batmanEnabled", @"filesBrowsingOnlyEnabled", @"rippleEnabled", @"silkCursorEnabled", @"lensLockEnabled", @"alarmSearchEnabled", @"hideUpdateEraseEnabled", @"recordAnywhereEnabled", @"recorderBubbleEnabled",
            @"tvLockEnabled", @"slideshowProgressEnabled", @"avPhotosPiPEnabled", @"resumeRecEnabled", @"moreLinesNotificationsEnabled", @"removeWidgetBGEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"allowNetworkEnabled", @"quickAppsKillEnabled", @"notesReadOnlyEnabled", @"swipeSelectionEnabled", @"storageAppCountEnabled", @"allowLocationOnceEnabled", @"ccMuteModuleEnabled", @"oledDarkModeEnabled", @"psCameraEnabled", @"cameraFullscreenPhotoEnabled", @"cameraFullscreenVideoEnabled", @"cameraDoubleTapEnabled", @"cameraPauseEnabled", @"cameraTorchEnabled", @"cameraElapsedEnabled", @"cameraTapConfigEnabled", @"cameraTopOffset", @"cameraBottomOffset", @"cameraModeDialOffset",  @"autoScrollEnabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled", @"cameraShutterMuteEnabled", @"cameraWeChatMuteEnabled", @"cameraFullscreenPhotoOutputEnabled", @"cameraKeep169PhotoEnabled", @"cameraDefaultAspect169Enabled", @"cameraDefaultCaptureMode", @"swipeClearNotificationsEnabled", @"randomPasscodeEnabled", @"noMoreDisabledEnabled", @"notiTapDelayEnabled", @"alarmVibrateEnabled", @"hideAVControlsEnabled", @"leftPanEnabled", @"choicyPatchEnabled", @"craneSwitchEnabled", @"craneAutoLaunchEnabled", @"gitFariEnabled", @"animationSpeedEnabled", @"ccRespringEnabled", @"menuSleepEnabled", @"gradientSoundEnabled", @"stayPutEnabled", @"wxNoInterruptEnabled", @"hideSerialEnabled", @"hideSerialActivation", @"hideSerialHideAll", @"liquidSiriEnabled", @"dynamicXOrientationEnabled", @"dynamicXDownloadEnabled", @"dynamicXBluetoothEnabled", @"dynamicXFlashlightEnabled", @"dynamicXLowPowerEnabled", @"popOutButtonsEnabled", @"storeIDEnabled", @"zoneLongPressEnabled", @"kbrcEnabled", @"boardSwipeEnabled", @"passByCCSEnabled", @"passByCCActive", @"appLockEnabled", @"tiktokNoCreateButtonEnabled", @"swipeClearSensitivity", @"animationSpeedCoefficient", @"gradientSoundRampSeconds", @"keyBarQuickActionsEnabled", @"leftPanHapticEnabled", @"boardSwipeHapticEnabled", @"boardSwipeKeyboardSwitchEnabled", @"boardSwipePredictionBarEnabled", @"hsDeviceName", @"hsSoftware", @"hsModelName", @"hsModelNum", @"hsSerialNum", @"hsWarrantyTxt", @"hsWarrantyDate", @"hsNetwork", @"hsSongs", @"hsVideos", @"hsPhotos", @"hsApps", @"hsCapacity", @"hsAvailable", @"hsCarrier", @"hsWifi", @"hsBluetooth", @"hsIMEI", @"hsICCID", @"hsMEID", @"hsModem", @"hsEID", @"hsCarrierLock", @"hsVersion", @"hsSummary", @"hsBattery", @"stayPutBlockedApps", @"appLockProtectedApps", @"indicatorsEnabled", @"cowbellXEnabled", @"flashlight18Enabled", @"flashlight18AutoExpandEnabled", @"flashlight18BeamTrialEnabled", @"indicatorsShowVPN", @"indicatorsShowMute", @"indicatorsShowDND", @"indicatorsShowOrientationLock", @"indicatorsShowFlashlight", @"indicatorsShowLowPower", @"indicatorsShowBluetooth", @"indicatorsShowRecording", @"indicatorsShowCustomOrder", @"indicatorsSize", @"indicatorsSpacing", @"indicatorsOffsetX", @"indicatorsOffsetY", @"indicatorsCustomOrder", @"animationSpeedWroteCoefficient", @"kbrcBlurStyle", @"kbrcKeyRadius", @"kbrcPanelRadius", @"popOutBorderWidth", @"popOutHapticsOnRelease", @"popOutHapticsStyle", @"popOutLock", @"popOutLockY", @"popOutVolDown", @"popOutVolDownY", @"popOutVolUp", @"popOutVolUpY", @"storeIDLookupTimeoutSeconds", @"storeIDRetrySeconds", @"storeIDRowHeight", @"zoneLongPressDuration", @"zoneLongPressGlyphSize"]];
    });
    return keys;
}
static BOOL SBWritePrefsAndNotify(NSDictionary *prefs) {
    sbxPrefsCache = nil; // 写前失效,后续读拿到新值
    // 白名单 prune:已删功能的旧键不写回文件/域
    NSSet<NSString *> *whitelist = SBXPrefWhitelist();
    NSMutableDictionary *filtered = [NSMutableDictionary dictionary];
    for (NSString *key in prefs)
        if ([whitelist containsObject:key]) filtered[key] = prefs[key];
    // 全部默认开开关(48 个,与 plist default=true 一一对应)缺键种子
    // @YES:统一文件/域/mask/single gate 口径,防 mask 位=0 与默认开
    // 矛盾;显式关(@NO)不覆盖,一键全关不受影响。
    // 种子前先读现有文件:本次写入若因文件读不到/残留路径拿到空字典,
    // 缺键种子 @YES 会把用户显式关的开关整批写回开(关开关后切相机
    // 再回设置显示开着)。缺键优先保留文件现值,文件也没有才种子开。
    NSDictionary *existingPrefsRaw =
        [NSDictionary dictionaryWithContentsOfFile:jbroot(kSBPrefsPath)];
    NSDictionary *existingPrefs = existingPrefsRaw
        ? SBXMigrateFullscreenKeys([existingPrefsRaw mutableCopy]) : nil;
    // 输入字典可能仍带旧合并键而文件已迁移:白名单过滤前先迁移补新键。
    {
        id oldFullscreen = prefs[@"cameraFullscreenEnabled"];
        if ([oldFullscreen isKindOfClass:[NSNumber class]] ||
            [oldFullscreen isKindOfClass:[NSString class]]) {
            if (!filtered[@"cameraFullscreenPhotoEnabled"] &&
                !existingPrefs[@"cameraFullscreenPhotoEnabled"])
                filtered[@"cameraFullscreenPhotoEnabled"] = oldFullscreen;
            if (!filtered[@"cameraFullscreenVideoEnabled"] &&
                !existingPrefs[@"cameraFullscreenVideoEnabled"])
                filtered[@"cameraFullscreenVideoEnabled"] = oldFullscreen;
        }
    }
    for (NSString *seedKey in @[@"alarmSearchEnabled", @"allowLocationOnceEnabled", @"allowNetworkEnabled", @"appBadgeEnabled", @"appStoreAdEnabled", @"autoScrollEnabled", @"avPhotosPiPEnabled", @"batmanEnabled", @"brightnessEnhanceEnabled", @"ccMuteModuleEnabled", @"evanescoEnabled", @"exactTimeAlarmsEnabled", @"exactTimeNotificationsEnabled", @"explosiveIconsEnabled", @"filesBrowsingOnlyEnabled", @"freePIPDisablePIPStashEnabled", @"freePIPEnabled", @"hideUpdateEraseEnabled", @"ios27StatusBarEnabled", @"kbDefaultEnabled", @"lensLockEnabled", @"moreLinesNotificationsEnabled", @"noCShareEnabled", @"notesReadOnlyEnabled", @"notificationGroupCountEnabled", @"notiflyxEnabled", @"oledDarkModeEnabled", @"oledKeyboardEnabled", @"oneNotificationListEnabled", @"photoHideEnabled", @"pipHookEnabled", @"powerSettingsEnabled", @"psCameraEnabled", @"cameraFullscreenPhotoEnabled", @"cameraFullscreenVideoEnabled", @"cameraDoubleTapEnabled", @"cameraPauseEnabled", @"cameraTorchEnabled", @"cameraElapsedEnabled", @"cameraTapConfigEnabled", @"cameraShutterMuteEnabled", @"cameraWeChatMuteEnabled", @"cameraFullscreenPhotoOutputEnabled", @"cameraKeep169PhotoEnabled", @"cameraDefaultAspect169Enabled", @"quickAppsKillEnabled", @"recordAnywhereEnabled", @"recorderBubbleEnabled", @"removeWidgetBGEnabled", @"resumeRecEnabled", @"safariDownloadClearEnabled", @"sileoAvatarSpinEnabled", @"silkCursorEnabled", @"slideshowProgressEnabled", @"storageAppCountEnabled", @"swipeAwayNowPlayingEnabled", @"swipeSelectionEnabled", @"touchIndicatorEnabled", @"tvLockEnabled", @"indicatorsShowVPN", @"indicatorsShowMute", @"indicatorsShowDND", @"indicatorsShowOrientationLock", @"indicatorsShowFlashlight", @"indicatorsShowLowPower", @"indicatorsShowBluetooth", @"indicatorsShowRecording", @"keyBarQuickActionsEnabled", @"flashlight18AutoExpandEnabled", @"flashlight18BeamTrialEnabled"])
        if (!filtered[seedKey])
            filtered[seedKey] = existingPrefs[seedKey] ?: @YES;
    prefs = filtered;
    NSString *path = jbroot(kSBPrefsPath);
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    if (![prefs writeToFile:path atomically:YES]) return NO;
    // 同步写 CFPreferences 域:相册等沙盒进程读不到 jbroot 偏好文件,
    // 只能经 cfprefsd 读域;只写文件会让 cfprefsd 缓存停在旧值,
    // 表现为相册功能全失效(SpringBoard 直读文件不受影响)
    {
        CFStringRef domain = CFSTR("com.systembox");
        NSMutableArray<NSString *> *keysToRemove = [NSMutableArray array];
        CFArrayRef domainKeys = CFPreferencesCopyKeyList(domain,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (domainKeys) {
            for (NSString *key in (__bridge NSArray *)domainKeys)
             if (!prefs[key] && ![@[@"autoLockPrevMaxInactivity",@"stayPutBlockedApps",@"appLockProtectedApps",@"indicatorsCustomOrder", @"animationSpeedWroteCoefficient", @"passByCCActive"] containsObject:key]) [keysToRemove addObject:key]; // autoLockPrev 只存域,prune 删掉关自动锁定不恢复原值
            CFRelease(domainKeys);
        }
        CFPreferencesSetMultiple((__bridge CFDictionaryRef)prefs,
            keysToRemove.count ? (__bridge CFArrayRef)keysToRemove : NULL,
            domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (!CFPreferencesAppSynchronize(domain)) {
            NSLog(@"[SystemBoxPrefs] CFPreferences synchronize failed, retrying");
            if (!CFPreferencesAppSynchronize(domain))
                NSLog(@"[SystemBoxPrefs] CFPreferences synchronize failed again");
        }
    }

    // 发布 notify 门控状态:沙盒进程(相册/第三方App)读不到文件与域,
    // 只能靠 notify state 拿开关值
    {
        NSArray<NSString *> *gateKeys = @[@"allowSelectAll", @"autoLockEnabled",
            @"brightnessEnhanceEnabled", @"controlCenterPercentEnabled",
            @"disableLockScreenChargingWake", @"disableLockScreenTodayView",
            @"disableOpenProtection", @"disableSwipeUp",
            @"disableTodayViewEditButton", @"dockReflectionUltraClearEnabled",
            @"enableFolder4x4", @"fiveGAEnabled", @"gracefulCloseFolder",
            @"hideBannerNotificationBadges", @"hideDesktopSearchPill",
            @"hideForYouTab", @"hideOneUpScrubber", @"hidePeopleAndPlaces",
            @"hideSearchTab", @"hideZoomLevelControl",
            @"internalStorageEnabled", @"kbDefaultEnabled",
            @"lockScreenBottomCornersEnabled", @"lockScreenTimeSeconds",
            @"magSafeChargingAnimation", @"markAlbumsAsNotUserCreated",
            @"noLockAfterRespring", @"oledKeyboardEnabled",
            @"photoHideEnabled", @"pipHookEnabled", @"ringVolumeEnabled",
            @"safariDownloadClearEnabled", @"saveIconLayout",
            @"screenRecordingDND", @"touch3DAcceleration",
            @"twoFingerDoubleTapClearNotifications", @"unlockZoomScale",
            @"disableAppLibrary", @"folderExpandedTitleEnabled",
            @"folderMultiItemDrag", @"widgetMultiItemDrag",
            @"hideFolderTitleBackground",
            @"appStoreAdEnabled", @"noCShareEnabled", @"batmanEnabled", @"filesBrowsingOnlyEnabled", @"rippleEnabled", @"silkCursorEnabled", @"lensLockEnabled", @"alarmSearchEnabled", @"hideUpdateEraseEnabled", @"recordAnywhereEnabled", @"tvLockEnabled", @"slideshowProgressEnabled", @"avPhotosPiPEnabled", @"resumeRecEnabled", @"moreLinesNotificationsEnabled", @"removeWidgetBGEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"allowNetworkEnabled", @"quickAppsKillEnabled", @"notesReadOnlyEnabled", @"swipeSelectionEnabled", @"storageAppCountEnabled", @"allowLocationOnceEnabled", @"ccMuteModuleEnabled", @"oledDarkModeEnabled", @"psCameraEnabled", @"cameraFullscreenPhotoEnabled", @"cameraFullscreenVideoEnabled", @"cameraDoubleTapEnabled", @"cameraPauseEnabled", @"cameraTorchEnabled", @"cameraElapsedEnabled", @"cameraTapConfigEnabled", @"cameraShutterMuteEnabled", @"cameraWeChatMuteEnabled", @"cameraFullscreenPhotoOutputEnabled", @"cameraKeep169PhotoEnabled", @"cameraDefaultAspect169Enabled",  @"autoScrollEnabled", @"recorderBubbleEnabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled"];
        uint64_t mask = (uint64_t)1 << 63;
        for (NSUInteger i = 0; i < gateKeys.count && i < 63; i++) {
            id v = prefs[gateKeys[i]];
            if (([v isKindOfClass:[NSNumber class]] ||
                 [v isKindOfClass:[NSString class]]) && [v boolValue])
                mask |= (uint64_t)1 << i;
        }
        // notify state 只在存在注册时存活,发布后 cancel 状态即销毁;
        // token 静态持有不 cancel(设置进程退出后由 SpringBoard 持有重发)
        static int maskToken = -1;
        if (maskToken == -1 &&
            notify_register_check("com.systembox.gates", &maskToken) != NOTIFY_STATUS_OK)
            maskToken = -1;
        if (maskToken != -1) {
            notify_set_state(maskToken, mask);
            notify_post("com.systembox.gates");
        }
        static int gateTokens[200];
        static BOOL gateTokensInit = NO;
        if (!gateTokensInit) { for (int i = 0; i < 200; i++) gateTokens[i] = -1; gateTokensInit = YES; }
        NSArray<NSString *> *singleKeys = @[@"kbDefaultEnabled", @"oledKeyboardEnabled",
                                            @"safariDownloadClearEnabled",
                                            @"internalStorageEnabled",
                                            @"appStoreAdEnabled", @"noCShareEnabled",
                                            @"batmanEnabled", @"filesBrowsingOnlyEnabled",
                                            @"rippleEnabled", @"silkCursorEnabled",
                                            @"lensLockEnabled", @"alarmSearchEnabled",
                                            @"hideUpdateEraseEnabled",
                                            @"recordAnywhereEnabled", @"tvLockEnabled", @"slideshowProgressEnabled", @"avPhotosPiPEnabled", @"resumeRecEnabled", @"moreLinesNotificationsEnabled", @"removeWidgetBGEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"allowNetworkEnabled", @"quickAppsKillEnabled", @"notesReadOnlyEnabled", @"swipeSelectionEnabled", @"storageAppCountEnabled", @"allowLocationOnceEnabled", @"ccMuteModuleEnabled", @"oledDarkModeEnabled", @"psCameraEnabled", @"cameraFullscreenPhotoEnabled", @"cameraFullscreenVideoEnabled", @"cameraDoubleTapEnabled", @"cameraPauseEnabled", @"cameraTorchEnabled", @"cameraElapsedEnabled", @"cameraTapConfigEnabled", @"cameraShutterMuteEnabled", @"cameraWeChatMuteEnabled", @"cameraFullscreenPhotoOutputEnabled", @"cameraKeep169PhotoEnabled", @"cameraDefaultAspect169Enabled", @"autoScrollEnabled", @"recorderBubbleEnabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled", @"swipeClearNotificationsEnabled", @"randomPasscodeEnabled", @"noMoreDisabledEnabled", @"notiTapDelayEnabled", @"alarmVibrateEnabled", @"hideAVControlsEnabled", @"leftPanEnabled", @"choicyPatchEnabled", @"craneSwitchEnabled", @"craneAutoLaunchEnabled", @"gitFariEnabled", @"animationSpeedEnabled", @"ccRespringEnabled", @"menuSleepEnabled", @"gradientSoundEnabled", @"stayPutEnabled", @"wxNoInterruptEnabled", @"hideSerialEnabled", @"hideSerialActivation", @"hideSerialHideAll", @"liquidSiriEnabled", @"dynamicXOrientationEnabled", @"dynamicXDownloadEnabled", @"dynamicXBluetoothEnabled", @"dynamicXFlashlightEnabled", @"dynamicXLowPowerEnabled", @"popOutButtonsEnabled", @"storeIDEnabled", @"zoneLongPressEnabled", @"kbrcEnabled", @"boardSwipeEnabled", @"passByCCSEnabled", @"passByCCActive", @"appLockEnabled", @"tiktokNoCreateButtonEnabled", @"indicatorsEnabled", @"cowbellXEnabled", @"flashlight18Enabled", @"indicatorsShowVPN", @"indicatorsShowMute", @"indicatorsShowDND", @"indicatorsShowOrientationLock", @"indicatorsShowFlashlight", @"indicatorsShowLowPower", @"indicatorsShowBluetooth", @"indicatorsShowRecording", @"keyBarQuickActionsEnabled", @"boardSwipeHapticEnabled", @"flashlight18AutoExpandEnabled", @"flashlight18BeamTrialEnabled", @"boardSwipeKeyboardSwitchEnabled", @"boardSwipePredictionBarEnabled", @"leftPanHapticEnabled"];
        for (NSUInteger i = 0; i < singleKeys.count && i < 200; i++) {
            NSString *name = [@"com.systembox.gate." stringByAppendingString:singleKeys[i]];
            id v = prefs[singleKeys[i]];
            BOOL on = v ? (([v isKindOfClass:[NSNumber class]] ||
                       [v isKindOfClass:[NSString class]]) && [v boolValue])
                         : ![@[@"rippleEnabled", @"internalStorageEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"swipeClearNotificationsEnabled", @"randomPasscodeEnabled", @"noMoreDisabledEnabled", @"notiTapDelayEnabled", @"alarmVibrateEnabled", @"hideAVControlsEnabled", @"leftPanEnabled", @"choicyPatchEnabled", @"craneSwitchEnabled", @"craneAutoLaunchEnabled", @"gitFariEnabled", @"animationSpeedEnabled", @"ccRespringEnabled", @"menuSleepEnabled", @"gradientSoundEnabled", @"stayPutEnabled", @"wxNoInterruptEnabled", @"hideSerialEnabled", @"hideSerialActivation", @"hideSerialHideAll", @"liquidSiriEnabled", @"dynamicXOrientationEnabled", @"dynamicXDownloadEnabled", @"dynamicXBluetoothEnabled", @"dynamicXFlashlightEnabled", @"dynamicXLowPowerEnabled", @"popOutButtonsEnabled", @"storeIDEnabled", @"zoneLongPressEnabled", @"kbrcEnabled", @"boardSwipeEnabled", @"passByCCSEnabled", @"passByCCActive", @"appLockEnabled", @"tiktokNoCreateButtonEnabled", @"indicatorsEnabled", @"cowbellXEnabled", @"flashlight18Enabled"] containsObject:singleKeys[i]]; // 缺键默认开;默认关子项缺键发关(按名判定,不写死下标)
            if (gateTokens[i] == -1 &&
                notify_register_check(name.UTF8String, &gateTokens[i]) != NOTIFY_STATUS_OK)
                gateTokens[i] = -1;
            // 缺键默认开不发布,防覆盖显式关;未发布 state=0 读者默认开
            if (!v && on) continue;
            if (gateTokens[i] != -1) {
                notify_set_state(gateTokens[i], on ? 2 : 1);
                notify_post(name.UTF8String);
            }
        }
    }
    // 数值键通道:相机沙盒读不到偏好文件/域,控件偏移与默认模式
    // 编码进 notify state(state=value+151)供相机进程直读。
    {
        static int offsetTokens[8];
        static BOOL offsetTokensInit = NO;
        if (!offsetTokensInit) {
            for (int i = 0; i < 8; i++) offsetTokens[i] = -1;
            offsetTokensInit = YES;
        }
        NSArray<NSString *> *numKeys = @[@"cameraTopOffset",
            @"cameraBottomOffset", @"cameraModeDialOffset",
            @"cameraDefaultCaptureMode"];
        for (NSUInteger i = 0; i < numKeys.count && i < 8; i++) {
            NSString *name = [@"com.systembox.offset."
                stringByAppendingString:numKeys[i]];
            if (offsetTokens[i] == -1 &&
                notify_register_check(name.UTF8String, &offsetTokens[i]) != NOTIFY_STATUS_OK)
                offsetTokens[i] = -1;
            if (offsetTokens[i] != -1) {
                double v = [prefs[numKeys[i]] doubleValue];
                if (v < -150) v = -150;
                if (v > 150) v = 150;
                notify_set_state(offsetTokens[i],
                                 (uint64_t)(llround(v) + 151));
                notify_post(name.UTF8String);
            }
        }
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)kSBPrefsChanged, NULL, NULL, YES);
    return YES;
}
// sub_8ed8: resolve executable: jbroot(plain) via dlsym("jbroot") if executable,
// else /var/jb/... path, else plain path; NULL if none is executable (access X_OK).
static const char *SBResolveExecutable(const char *jbPath, const char *plainPath) {
    // 与偏好路径同一套 jbroot 解析(C++ 符号+目录扫描),RootHide 随机 jbroot 下也能找到
    if (plainPath) {
        NSString *resolved = jbroot([NSString stringWithUTF8String:plainPath]);
        const char *c = [resolved fileSystemRepresentation];
        if (c && access(c, X_OK) == 0) return c;
    }
    typedef const char *(*JBRootFunc)(const char *);
    JBRootFunc jbrootFunc = (JBRootFunc)dlsym(RTLD_DEFAULT, "jbroot");
    if (jbrootFunc && plainPath) {
        const char *resolved = jbrootFunc(plainPath);
        if (resolved && access(resolved, X_OK) == 0) return resolved;
    }
    if (jbPath && access(jbPath, X_OK) == 0) return jbPath;
    if (plainPath && access(plainPath, X_OK) == 0) return plainPath;
    return NULL;
}


#pragma mark - 定时自动锁定:开始时间滚轮(规格参照 AutoLockSchedule 1.0.22)
// 自绘滚轮不用 UIPickerView:设置页背景主题会给 UIPickerView 内部列视图
// 染色盖字。每列普通 UIScrollView+UILabel,卡片纯白锁定浅色,选中黑粗
// 浅灰圆角底,无完成按钮,点弹窗外关闭,滑动逐格 tick 声+震动,滑动即生效。

@interface SBXValuePicker : NSObject
+ (void)presentWithTitle:(NSString *)title
              components:(NSArray<NSArray<NSString *> *> *)components
             currentRows:(NSArray<NSNumber *> *)currentRows
       loopingComponents:(NSIndexSet *)loopingComponents
                  onPick:(void (^)(NSInteger component, NSInteger row))onPick;
@end

static SBXValuePicker *gSBXPicker = nil;
static const CGFloat kSBXRowHeight = 36.0;
static const CGFloat kSBXWheelHeight = 216.0;
static const NSInteger kSBXLoopRepeat = 8;

@interface SBXValuePicker () <UIScrollViewDelegate>
@property (nonatomic, copy) NSString *headerTitle;
@property (nonatomic, copy) NSArray<NSArray<NSString *> *> *components;
@property (nonatomic, strong) NSIndexSet *loopingComponents;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *currentRows;
@property (nonatomic, copy) void (^onPick)(NSInteger component, NSInteger row);
@property (nonatomic, strong) UIView *host;
@property (nonatomic, strong) UIView *dim;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) NSMutableArray<UIScrollView *> *columns;
@property (nonatomic, strong) NSMutableArray<NSArray<UILabel *> *> *columnLabels;
@property (nonatomic, assign) NSInteger *lastStyledCenters;
@property (nonatomic, assign) NSInteger *lastTickRows;
@property (nonatomic, strong) UISelectionFeedbackGenerator *feedback;
@property (nonatomic, assign) BOOL tickArmed;
@property (nonatomic, assign) BOOL tickSuppressed;
- (void)sbx_refreshAllStyles;
- (void)sbx_updateStylesForColumn:(UIScrollView *)col;
- (void)sbx_updateStylesForColumn:(UIScrollView *)col forceRedraw:(BOOL)forceRedraw;
- (void)dismissSelf;
- (void)commitColumn:(UIScrollView *)col displayRow:(NSInteger)row;
- (NSInteger)totalRowsInComponent:(NSInteger)component;
@end

@implementation SBXValuePicker

+ (void)presentWithTitle:(NSString *)title
              components:(NSArray<NSArray<NSString *> *> *)components
             currentRows:(NSArray<NSNumber *> *)currentRows
       loopingComponents:(NSIndexSet *)loopingComponents
                  onPick:(void (^)(NSInteger, NSInteger))onPick {
    if (!components.count) return;
    for (NSArray<NSString *> *titles in components) if (!titles.count) return;
    if (gSBXPicker) [gSBXPicker dismissSelf];
    UIWindow *win = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows)
        if (w.isKeyWindow) { win = w; break; }
    if (!win) win = [UIApplication sharedApplication].keyWindow;
    if (!win) return;
    SBXValuePicker *p = [[SBXValuePicker alloc] init];
    p.headerTitle = title.length ? title : @"选择";
    p.components = components;
    p.loopingComponents = loopingComponents ?: [NSIndexSet indexSet];
    p.onPick = onPick;
    p.currentRows = [NSMutableArray arrayWithCapacity:components.count];
    for (NSUInteger i = 0; i < components.count; i++) {
        NSInteger row = (i < currentRows.count) ? currentRows[i].integerValue : 0;
        if (row < 0 || row >= (NSInteger)components[i].count) row = 0;
        [p.currentRows addObject:@(row)];
    }
    [p showInWindow:win];
    gSBXPicker = p;
}

- (BOOL)isLoopingComponent:(NSInteger)component {
    return component >= 0 && [self.loopingComponents containsIndex:(NSUInteger)component];
}
- (NSInteger)displayRowForActualRow:(NSInteger)row inComponent:(NSInteger)component {
    if (![self isLoopingComponent:component]) return row;
    NSInteger count = (NSInteger)self.components[component].count;
    return count * (kSBXLoopRepeat / 2) + row;
}
- (NSInteger)actualRowForDisplayRow:(NSInteger)row inComponent:(NSInteger)component {
    NSInteger count = (NSInteger)self.components[component].count;
    if (count <= 0) return 0;
    NSInteger actual = row % count;
    return actual < 0 ? actual + count : actual;
}
- (NSInteger)totalRowsInComponent:(NSInteger)component {
    NSInteger count = (NSInteger)self.components[component].count;
    return [self isLoopingComponent:component] ? count * kSBXLoopRepeat : count;
}

- (void)showInWindow:(UIWindow *)win {
    CGRect bounds = win.bounds;
    CGFloat cardWidth = MIN(320.0, bounds.size.width - 48.0);
    CGFloat cardHeight = 48.0 + kSBXWheelHeight;
    self.host = [[UIView alloc] initWithFrame:bounds];
    self.host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.host.backgroundColor = [UIColor clearColor];
    self.dim = [[UIView alloc] initWithFrame:bounds];
    self.dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    self.dim.alpha = 0;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(dismissSelf)];
    [self.dim addGestureRecognizer:tap];
    [self.host addSubview:self.dim];
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(
        (bounds.size.width - cardWidth) / 2.0,
        (bounds.size.height - cardHeight) / 2.0, cardWidth, cardHeight)];
    card.backgroundColor = [UIColor whiteColor];
    card.opaque = YES;
    card.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    card.layer.cornerRadius = 20;
    card.layer.masksToBounds = YES;
    self.card = card;
    UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, cardWidth, 48)];
    header.text = self.headerTitle;
    header.textAlignment = NSTextAlignmentCenter;
    header.font = [UIFont boldSystemFontOfSize:17];
    header.textColor = [UIColor blackColor];
    header.backgroundColor = [UIColor whiteColor];
    header.opaque = YES;
    [card addSubview:header];
    UIView *hairline = [[UIView alloc] initWithFrame:CGRectMake(0, 48, cardWidth, 0.5)];
    hairline.backgroundColor = [UIColor colorWithWhite:0.85 alpha:1];
    [card addSubview:hairline];
    CGFloat pad = (kSBXWheelHeight - kSBXRowHeight) / 2.0;
    UIView *selectionPill = [[UIView alloc] initWithFrame:CGRectMake(
        8, 48 + pad - 2, cardWidth - 16, kSBXRowHeight + 4)];
    selectionPill.backgroundColor = [UIColor colorWithWhite:0.93 alpha:1];
    selectionPill.layer.cornerRadius = 10;
    selectionPill.layer.masksToBounds = YES;
    selectionPill.userInteractionEnabled = NO;
    [card addSubview:selectionPill];
    self.columns = [NSMutableArray array];
    self.columnLabels = [NSMutableArray array];
    self.lastStyledCenters = calloc(self.components.count, sizeof(NSInteger));
    self.lastTickRows = calloc(self.components.count, sizeof(NSInteger));
    for (NSUInteger i = 0; i < self.components.count; i++) {
        self.lastStyledCenters[i] = NSIntegerMin / 2;
        self.lastTickRows[i] = NSIntegerMin / 2;
    }
    CGFloat ratios3[3] = {0.28, 0.28, 0.44};
    CGFloat x = 8.0;
    CGFloat available = cardWidth - 16.0;
    for (NSUInteger i = 0; i < self.components.count; i++) {
        CGFloat w = (self.components.count == 3)
            ? available * ratios3[i]
            : available / MAX(1, (NSInteger)self.components.count);
        UIScrollView *col = [[UIScrollView alloc]
            initWithFrame:CGRectMake(x, 48, w, kSBXWheelHeight)];
        col.backgroundColor = [UIColor clearColor];
        col.opaque = NO;
        col.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        col.showsVerticalScrollIndicator = NO;
        col.showsHorizontalScrollIndicator = NO;
        col.decelerationRate = UIScrollViewDecelerationRateFast;
        col.delegate = self;
        col.tag = (NSInteger)i;
        NSInteger total = [self totalRowsInComponent:(NSInteger)i];
        col.contentSize = CGSizeMake(w, total * kSBXRowHeight + pad * 2);
        NSMutableArray<UILabel *> *labels = [NSMutableArray arrayWithCapacity:(NSUInteger)total];
        NSArray<NSString *> *titles = self.components[i];
        NSInteger titleCount = (NSInteger)titles.count;
        for (NSInteger r = 0; r < total; r++) {
            UILabel *label = [[UILabel alloc]
                initWithFrame:CGRectMake(0, pad + r * kSBXRowHeight, w, kSBXRowHeight)];
            label.text = titles[r % titleCount];
            label.font = [UIFont systemFontOfSize:21];
            label.textAlignment = NSTextAlignmentCenter;
            label.textColor = [UIColor colorWithWhite:0.45 alpha:1];
            label.alpha = 0.12;
            label.backgroundColor = [UIColor clearColor];
            label.opaque = NO;
            label.layer.zPosition = 10;
            label.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
            [col addSubview:label];
            [labels addObject:label];
        }
        [self.columnLabels addObject:labels];
        NSInteger display = [self displayRowForActualRow:self.currentRows[i].integerValue
                                             inComponent:(NSInteger)i];
        col.contentOffset = CGPointMake(0, display * kSBXRowHeight);
        UITapGestureRecognizer *colTap = [[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(columnTapped:)];
        [col addGestureRecognizer:colTap];
        [card addSubview:col];
        [self.columns addObject:col];
        [self sbx_updateStylesForColumn:col];
        x += w;
    }
    [self.host addSubview:card];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.host.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:self.host.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:cardWidth],
        [card.heightAnchor constraintEqualToConstant:cardHeight],
    ]];
    [win addSubview:self.host];
    [self.host layoutIfNeeded];
    [self sbx_refreshAllStyles];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && gSBXPicker == strongSelf) [strongSelf sbx_refreshAllStyles];
    });
    for (UIScrollView *col in self.columns)
        self.lastTickRows[col.tag] = (NSInteger)llround(col.contentOffset.y / kSBXRowHeight);
    self.feedback = [[UISelectionFeedbackGenerator alloc] init];
    [self.feedback prepare];
    self.tickArmed = YES;
    card.alpha = 0;
    card.transform = CGAffineTransformMakeScale(0.96, 0.96);
    [UIView animateWithDuration:0.16 delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
                         self.dim.alpha = 1;
                         card.alpha = 1;
                         card.transform = CGAffineTransformIdentity;
                     }
                     completion:^(BOOL finished) {
                         __strong typeof(weakSelf) strongSelf = weakSelf;
                         if (strongSelf && gSBXPicker == strongSelf)
                             [strongSelf sbx_refreshAllStyles];
                     }];
}

- (void)dealloc {
    free(_lastStyledCenters);
    free(_lastTickRows);
}

- (void)commitAllColumns {
    for (UIScrollView *col in self.columns) {
        NSInteger row = (NSInteger)llround(col.contentOffset.y / kSBXRowHeight);
        NSInteger total = [self totalRowsInComponent:col.tag];
        row = MAX(0, MIN(total - 1, row));
        [self commitColumn:col displayRow:row];
    }
}
- (void)dismissSelf {
    [self commitAllColumns]; // 点选/未 settle 就关闭时先提交当前行
    UIView *hostView = self.host;
    UIView *cardView = self.card;
    [UIView animateWithDuration:0.18 delay:0
                        options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
                         self.dim.alpha = 0;
                         cardView.alpha = 0;
                         cardView.transform = CGAffineTransformMakeScale(0.94, 0.94);
                     }
                     completion:^(BOOL finished) {
                         [hostView removeFromSuperview];
                     }];
    if (gSBXPicker == self) gSBXPicker = nil;
}

- (void)sbx_refreshAllStyles {
    for (UIScrollView *col in self.columns) {
        NSInteger component = col.tag;
        if (component >= 0 && component < (NSInteger)self.components.count)
            self.lastStyledCenters[component] =
                (NSInteger)llround(col.contentOffset.y / kSBXRowHeight);
        [self sbx_updateStylesForColumn:col forceRedraw:YES];
    }
}
- (void)sbx_updateStylesForColumn:(UIScrollView *)col {
    [self sbx_updateStylesForColumn:col forceRedraw:NO];
}
- (void)sbx_updateStylesForColumn:(UIScrollView *)col forceRedraw:(BOOL)forceRedraw {
    NSInteger component = col.tag;
    if (component < 0 || component >= (NSInteger)self.columnLabels.count) return;
    NSArray<UILabel *> *labels = self.columnLabels[component];
    CGFloat center = col.contentOffset.y / kSBXRowHeight;
    NSInteger c = (NSInteger)llround(center);
    NSInteger prev = self.lastStyledCenters[component];
    NSInteger lo = MAX(0, MIN(prev, c) - 6);
    NSInteger hi = MIN((NSInteger)labels.count - 1, MAX(prev, c) + 6);
    if (col.layer.contents) col.layer.contents = nil;
    static UIFont *normalFont = nil;
    static UIFont *boldFont = nil;
    static UIColor *grayColor = nil;
    static dispatch_once_t fontOnce;
    dispatch_once(&fontOnce, ^{
        normalFont = [UIFont systemFontOfSize:21];
        boldFont = [UIFont boldSystemFontOfSize:22];
        grayColor = [UIColor colorWithWhite:0.45 alpha:1];
    });
    for (NSInteger r = lo; r <= hi; r++) {
        UILabel *label = labels[r];
        if (label.layer.contents) {
            label.layer.contents = nil;
            [label setNeedsDisplay];
        } else if (forceRedraw) {
            [label setNeedsDisplay];
            [label.layer setNeedsDisplay];
        }
        CGFloat d = fabs((CGFloat)r - center);
        if (d >= 1.0) {
            if (label.textColor != grayColor) label.textColor = grayColor;
        } else {
            label.textColor = [UIColor colorWithWhite:0.45 * d alpha:1];
        }
        CGFloat alpha = MAX(0.12, exp(-0.65 * d));
        if (label.alpha != alpha) label.alpha = alpha;
        UIFont *font = (d < 0.5) ? boldFont : normalFont;
        if (label.font != font) label.font = font;
        CGFloat sy = MAX(0.3, 1.0 - 0.07 * d - 0.06 * d * d);
        CGFloat sx = 1.0 + 0.1 * MAX(0.0, 1.0 - d);
        CGAffineTransform transform = CGAffineTransformMakeScale(sx, sy);
        if (!CGAffineTransformEqualToTransform(label.transform, transform))
            label.transform = transform;
    }
    self.lastStyledCenters[component] = c;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self sbx_updateStylesForColumn:scrollView];
    if (!self.tickArmed || self.tickSuppressed) return;
    NSInteger component = scrollView.tag;
    if (component < 0 || component >= (NSInteger)self.components.count) return;
    NSInteger row = (NSInteger)llround(scrollView.contentOffset.y / kSBXRowHeight);
    if (row != self.lastTickRows[component]) {
        self.lastTickRows[component] = row;
        // 1157 = 原生滚轮每格 tick 声;照 AutoLockSchedule 滚轮:
        // 设置页硬链 AudioToolbox 直接调用(dlopen+dlsym 路径真机无声)
        AudioServicesPlaySystemSound(1157);
        [self.feedback selectionChanged];
        [self.feedback prepare];
    }
}

- (void)columnTapped:(UITapGestureRecognizer *)tap {
    UIScrollView *col = (UIScrollView *)tap.view;
    CGFloat pad = (kSBXWheelHeight - kSBXRowHeight) / 2.0;
    CGPoint p = [tap locationInView:col];
    NSInteger row = (NSInteger)llround((p.y - pad - kSBXRowHeight / 2.0) / kSBXRowHeight);
    [self snapColumn:col toDisplayRow:row animated:YES];
}
- (void)snapColumn:(UIScrollView *)col toDisplayRow:(NSInteger)row animated:(BOOL)animated {
    NSInteger component = col.tag;
    NSInteger total = [self totalRowsInComponent:component];
    row = MAX(0, MIN(total - 1, row));
    [col setContentOffset:CGPointMake(0, row * kSBXRowHeight) animated:animated];
    if (!animated) [self commitColumn:col displayRow:row];
}
- (void)commitColumn:(UIScrollView *)col displayRow:(NSInteger)row {
    NSInteger component = col.tag;
    if (component < 0 || component >= (NSInteger)self.components.count) return;
    NSInteger actual = [self actualRowForDisplayRow:row inComponent:component];
    if ([self isLoopingComponent:component]) {
        NSInteger count = (NSInteger)self.components[component].count;
        if (row < count * 2 || row >= count * (kSBXLoopRepeat - 2)) {
            NSInteger mid = [self displayRowForActualRow:actual inComponent:component];
            self.tickSuppressed = YES;
            col.contentOffset = CGPointMake(0, mid * kSBXRowHeight);
            self.tickSuppressed = NO;
            self.lastTickRows[component] = mid;
        }
    }
    if (self.currentRows[component].integerValue != actual) {
        self.currentRows[component] = @(actual);
        if (self.onPick) self.onPick(component, actual);
    }
}
- (void)settleColumn:(UIScrollView *)col {
    NSInteger row = (NSInteger)llround(col.contentOffset.y / kSBXRowHeight);
    [self snapColumn:col toDisplayRow:row animated:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || col.isDragging || col.isDecelerating) return;
        NSInteger settled = (NSInteger)llround(col.contentOffset.y / kSBXRowHeight);
        NSInteger total = [strongSelf totalRowsInComponent:col.tag];
        settled = MAX(0, MIN(total - 1, settled));
        if (fabs(col.contentOffset.y - settled * kSBXRowHeight) > 0.5)
            col.contentOffset = CGPointMake(0, settled * kSBXRowHeight);
        [strongSelf commitColumn:col displayRow:settled];
    });
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate) [self settleColumn:scrollView];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self settleColumn:scrollView];
}
- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    // 点选触发的动画滚动结束在此提交,旧版只靠 0.3 秒延迟 settle,
    // 快速关闭弹窗会丢选择
    NSInteger row = (NSInteger)llround(scrollView.contentOffset.y / kSBXRowHeight);
    NSInteger total = [self totalRowsInComponent:scrollView.tag];
    row = MAX(0, MIN(total - 1, row));
    [self commitColumn:scrollView displayRow:row];
}

@end

// 滑杆行 cell:原生 PSSliderCell 图标与滑杆重叠、右侧数值被切。
// 动态子类化 PSSliderCell 改 layout:去图标,滑杆左 16 右让出
// 数值区 64(数值宽 48+右边距 16),数值右对齐完整显示。
static IMP sbxSliderOrigLayout = NULL;
// 滑条刻度:值跨过一格(动画系数 0.01,其余全程 20 格)播原生
// 滚轮 tick 声 1157 + selection 触感,同闹钟滚轮。
static const void *kSBXSliderTickKey = &kSBXSliderTickKey;
static const void *kSBXSliderLastKey = &kSBXSliderLastKey;
static const void *kSBXSliderPanKey = &kSBXSliderPanKey;
// 探针带序号:SBXProbeLog 同内容去重,changed/attach 重复文案
// 会被吞,序号保证每条都落盘。
static void SBXSliderLog(NSString *message) {
    static volatile int seq;
    int n = __sync_add_and_fetch(&seq, 1);
    SBXProbeLog(@"slider", [NSString stringWithFormat:@"#%d %@",
        n, message ?: @""]);
}
@interface SBXSliderTickTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UISelectionFeedbackGenerator *feedback;
@property (nonatomic, strong) UIImpactFeedbackGenerator *impact;
+ (instancetype)shared;
- (void)sliderChanged:(UISlider *)slider;
- (void)sliderChanged:(UISlider *)slider src:(NSString *)src;
- (void)sliderPanned:(UIPanGestureRecognizer *)gesture;
@end
@implementation SBXSliderTickTarget
+ (instancetype)shared {
    static SBXSliderTickTarget *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [SBXSliderTickTarget new];
        inst.feedback = [[UISelectionFeedbackGenerator alloc] init];
        [inst.feedback prepare];
        inst.impact = [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleLight];
        [inst.impact prepare];
    });
    return inst;
}
- (void)sliderChanged:(UISlider *)slider {
    [self sliderChanged:slider src:@"target"];
}
- (void)sliderChanged:(UISlider *)slider src:(NSString *)src {
    double step = [objc_getAssociatedObject(slider, kSBXSliderTickKey) doubleValue];
    NSInteger tick = step > 0
        ? (NSInteger)llround(slider.value / step) : 0;
    NSNumber *last = objc_getAssociatedObject(slider, kSBXSliderLastKey);
    SBXSliderLog([NSString stringWithFormat:
        @"changed src=%@ tick=%ld value=%.4f step=%.4f last=%@ "
         "tracking=%d window=%d",
        src, (long)tick, slider.value, step, last ?: @"-",
        slider.isTracking, slider.window != nil]);
    if (step <= 0) {
        SBXSliderLog([NSString stringWithFormat:
            @"skip noStep src=%@ tick=%ld value=%.4f step=%.4f",
            src, (long)tick, slider.value, step]);
        return;
    }
    if (last && last.integerValue == tick) {
        SBXSliderLog([NSString stringWithFormat:
            @"skip sameTick src=%@ tick=%ld value=%.4f step=%.4f",
            src, (long)tick, slider.value, step]);
        return;
    }
    objc_setAssociatedObject(slider, kSBXSliderLastKey, @(tick),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!last) { // 首次只记位不发声(layout 已种子,正常不走)
        SBXSliderLog([NSString stringWithFormat:
            @"skip firstSeed src=%@ tick=%ld value=%.4f step=%.4f",
            src, (long)tick, slider.value, step]);
        return;
    }
    // 照 AutoLockSchedule 滚轮逐行:硬链 AudioToolbox 直接播
    // 1157 + 预创建 prepare 的 selection generator。
    AudioServicesPlaySystemSound(1157);
    [self.feedback selectionChanged];
    [self.feedback prepare];
    [self.impact impactOccurred];
    [self.impact prepare];
    SBXSliderLog([NSString stringWithFormat:
        @"play src=%@ tick=%ld value=%.4f step=%.4f",
        src, (long)tick, slider.value, step]);
}
// PSSliderCell 可能在 refresh 时清掉 slider 的 target,
// ValueChanged 不派发到我们。pan 手势并行观察拖动,
// 值跨格同样 tick,不拦截 slider 本身触摸。
- (void)sliderPanned:(UIPanGestureRecognizer *)gesture {
    if ([gesture.view isKindOfClass:[UISlider class]])
        [self sliderChanged:(UISlider *)gesture.view src:@"pan"];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)other {
    return YES;
}
@end
static void SBXSliderCollect(UIView *view, NSMutableArray *sliders,
                             NSMutableArray *labels) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UISlider class]]) [sliders addObject:sub];
        else if ([sub isKindOfClass:[UILabel class]])
            [labels addObject:sub];
        SBXSliderCollect(sub, sliders, labels);
    }
}
static void SBXSliderLayout(id self, SEL _cmd) {
    if (sbxSliderOrigLayout)
        ((void (*)(id, SEL))sbxSliderOrigLayout)(self, _cmd);
    UITableViewCell *cell = (UITableViewCell *)self;
    cell.imageView.image = nil;
    cell.imageView.hidden = YES;
    NSMutableArray *sliders = [NSMutableArray array];
    NSMutableArray *labels = [NSMutableArray array];
    SBXSliderCollect(cell.contentView, sliders, labels);
    UISlider *slider = sliders.firstObject;
    if (!slider) return;
    // 去滑杆两端图标(与轨道重叠),数值区加宽+右边距加大防被卡片切
    slider.minimumValueImage = nil;
    slider.maximumValueImage = nil;
    {
        NSString *key = nil;
        @try { key = [[(PSTableCell *)cell specifier] propertyForKey:@"key"]; }
        @catch (NSException *e) {}
        if (!key) { @try { key = ((id (*)(id, SEL))objc_msgSend)([(PSTableCell *)cell specifier], NSSelectorFromString(@"identifier")); } @catch (NSException *e) {} }
        double step = [key isEqualToString:@"animationSpeedCoefficient"]
            ? 0.01
            : [key isEqualToString:@"swipeClearSensitivity"]
            ? 10.0
            : MAX(0.0001, (slider.maximumValue - slider.minimumValue) / 20.0);
        objc_setAssociatedObject(slider, kSBXSliderTickKey, @(step),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!objc_getAssociatedObject(slider, kSBXSliderLastKey))
            objc_setAssociatedObject(slider, kSBXSliderLastKey,
                @((NSInteger)llround(slider.value / step)),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        slider.continuous = YES;
        // target 可重挂:PSSliderCell refresh 可能清掉 slider 的
        // target,旧 attach-once 标记会永久阻断重挂。allTargets
        // 不含 shared 才 addTarget(layout 反复跑不重复挂、不
        // remove,不打断本次触摸派发);pan 用 associated 指针
        // 防重复挂。
        SBXSliderTickTarget *shared = [SBXSliderTickTarget shared];
        BOOL targetAdded = NO;
        if (![slider.allTargets containsObject:shared]) {
            [slider addTarget:shared
                       action:@selector(sliderChanged:)
             forControlEvents:UIControlEventValueChanged |
                              UIControlEventTouchDragInside];
            targetAdded = YES;
        }
        BOOL panAdded = NO;
        if (!objc_getAssociatedObject(slider, kSBXSliderPanKey)) {
            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
                initWithTarget:shared
                        action:@selector(sliderPanned:)];
            pan.delegate = shared;
            pan.cancelsTouchesInView = NO;
            pan.delaysTouchesBegan = NO;
            pan.delaysTouchesEnded = NO;
            [slider addGestureRecognizer:pan];
            objc_setAssociatedObject(slider, kSBXSliderPanKey, pan,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            panAdded = YES;
        }
        // attach 探针只在实际 (重)挂时打:layout 拖动中反复跑,
        // 每轮打会冲掉 300 行环形日志;targetAdded=YES 而
        // panAdded=NO 即 target 被清后重挂的实锤。
        if (targetAdded || panAdded)
            SBXSliderLog([NSString stringWithFormat:
                @"attach key=%@ tick=%ld value=%.4f step=%.4f "
                 "targetAdded=%d panAdded=%d allTargets=%lu",
                key ?: @"-",
                (long)llround(slider.value / step), slider.value,
                step, targetAdded, panAdded,
                (unsigned long)slider.allTargets.count]);
    }
    CGRect bounds = cell.contentView.bounds;
    CGFloat valueWidth = 64.0, rightMargin = 64.0, leftMargin = 16.0;
    CGRect f = slider.frame;
    f.origin.x = leftMargin;
    f.size.width = MAX(50.0, bounds.size.width - leftMargin -
                             valueWidth - rightMargin - 8.0);
    slider.frame = f;
    // 数值标签:非 textLabel/detail 的最右标签
    UILabel *valueLabel = nil;
    for (UILabel *label in labels) {
        if (label == cell.textLabel || label == cell.detailTextLabel)
            continue;
        if (!valueLabel ||
            CGRectGetMinX(label.frame) > CGRectGetMinX(valueLabel.frame))
            valueLabel = label;
    }
    if (valueLabel) {
        valueLabel.frame = CGRectMake(bounds.size.width - rightMargin -
                                          valueWidth,
                                      0, valueWidth, bounds.size.height);
        valueLabel.textAlignment = NSTextAlignmentRight;
        valueLabel.adjustsFontSizeToFitWidth = YES;
        valueLabel.minimumScaleFactor = 0.75;
        valueLabel.clipsToBounds = NO;
    }
}
// 触发链验证:+load 时 PSSliderCell 可能尚未注册,旧版直接
// return 且永不重试,SBXSliderCell 不存在 -> 设置回退原生
// PSSliderCell,layout/tick 挂载永不发生(无声无触感+数值切)。
// 改为可重入注册,控制器建 specifiers 前再补一次。
static IMP sbxSliderOrigSetValue = NULL;
static IMP sbxSliderOrigSendActions = NULL;
static void SBXSliderTickIfTagged(id self, NSString *src) {
    if (![self isKindOfClass:[UISlider class]] ||
        ![(UISlider *)self isTracking]) return;
    UISlider *slider = (UISlider *)self;
    if (!objc_getAssociatedObject(slider, kSBXSliderTickKey)) {
        // layout没跑/没打标兜底:祖先有SliderCell才现场打标
        BOOL inSliderCell = NO;
        for (UIView *v = slider.superview; v; v = v.superview)
            if ([NSStringFromClass([v class]) containsString:@"SliderCell"]) { inSliderCell = YES; break; }
        if (!inSliderCell) return;
        double step = slider.maximumValue <= 1.0 ? 0.01
            : slider.maximumValue >= 100 ? 10.0
            : MAX(0.0001, (slider.maximumValue - slider.minimumValue) / 20.0);
        objc_setAssociatedObject(slider, kSBXSliderTickKey, @(step), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(slider, kSBXSliderLastKey,
            @((NSInteger)llround(slider.value / step)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SBXSliderLog([NSString stringWithFormat:
            @"attach fallback src=%@ tick=%ld value=%.4f step=%.4f "
             "range=%.2f-%.2f",
            src, (long)llround(slider.value / step), slider.value,
            step, slider.minimumValue, slider.maximumValue]);
    }
    [[SBXSliderTickTarget shared] sliderChanged:slider src:src];
}
static void SBXSliderSetValue(id self, SEL _cmd, float value) {
    if (sbxSliderOrigSetValue)
        ((void (*)(id, SEL, float))sbxSliderOrigSetValue)(self, _cmd, value);
    SBXSliderTickIfTagged(self, @"setValue");
}
static void SBXSliderSendActions(id self, SEL _cmd,
                                 UIControlEvents events) {
    if (sbxSliderOrigSendActions)
        ((void (*)(id, SEL, UIControlEvents))
            sbxSliderOrigSendActions)(self, _cmd, events);
    // 用户拖动tracking直接写_value发ValueChanged,不走setValue:
    // (CI#309钩setValue:拖动全程不进)。sendActions必经且
    // 与target列表无关,PSSliderCell清target也清不掉。
    if (events & UIControlEventValueChanged)
        SBXSliderTickIfTagged(self, @"sendActions");
}
static void SBXRegisterSliderCell(void) {
    if (!sbxSliderOrigSetValue) {
        Method sm = class_getInstanceMethod([UISlider class], @selector(setValue:));
        if (sm) {
            sbxSliderOrigSetValue = method_getImplementation(sm);
            method_setImplementation(sm, (IMP)SBXSliderSetValue);
        }
    }
    if (!sbxSliderOrigSendActions) {
        Method am = class_getInstanceMethod([UIControl class],
            @selector(sendActionsForControlEvents:));
        if (am) {
            sbxSliderOrigSendActions = method_getImplementation(am);
            method_setImplementation(am, (IMP)SBXSliderSendActions);
        }
    }
    if (!objc_getClass("SBXSliderCell")) {
        Class superCls = objc_getClass("PSSliderCell");
        Class cls = superCls
            ? objc_allocateClassPair(superCls, "SBXSliderCell", 0)
            : Nil;
        if (cls) {
            Method m = class_getInstanceMethod(superCls,
                @selector(layoutSubviews));
            sbxSliderOrigLayout = m ? method_getImplementation(m)
                                    : NULL;
            class_addMethod(cls, @selector(layoutSubviews),
                            (IMP)SBXSliderLayout, "v16@0:8");
            objc_registerClassPair(cls);
        }
    }
    // 末尾探针:类不存在/orig 为空是滑条无声无触感的头号嫌疑,
    // 每次注册调用都打(+load 与建 specifiers 前各一次)。
    SBXSliderLog([NSString stringWithFormat:
        @"registerSliderCell PSSliderCell=%d SBXSliderCell=%d "
         "origLayout=%p origSetValue=%p origSendActions=%p",
        objc_getClass("PSSliderCell") != Nil,
        objc_getClass("SBXSliderCell") != Nil,
        (void *)sbxSliderOrigLayout,
        (void *)sbxSliderOrigSetValue,
        (void *)sbxSliderOrigSendActions]);
}
@interface SBXSliderCellRegistrar : NSObject
@end
@implementation SBXSliderCellRegistrar
+ (void)load { SBXRegisterSliderCell(); }
@end

// 合并行 cell:左标签,右固定列宽「07:00 · 永不」+ 箭头,两行严格对齐
@interface SBXAutoLockTimeCell : PSTableCell {
    UILabel *_sbxTimeLabel;
    UILabel *_sbxDotLabel;
    UILabel *_sbxTimeoutLabel;
}
@end

@implementation SBXAutoLockTimeCell
- (UILabel *)sbx_makeDetailLabel {
    UILabel *label = [[UILabel alloc] init];
    label.backgroundColor = [UIColor clearColor];
    label.opaque = NO;
    label.textColor = self.detailTextLabel.textColor ?: [UIColor secondaryLabelColor];
    [self.contentView addSubview:label];
    return label;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleValue1
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        CGFloat size = self.detailTextLabel.font.pointSize ?: 17.0;
        _sbxTimeLabel = [self sbx_makeDetailLabel];
        _sbxTimeLabel.font = [UIFont monospacedDigitSystemFontOfSize:size
                                                              weight:UIFontWeightRegular];
        _sbxTimeLabel.textAlignment = NSTextAlignmentRight;
        _sbxDotLabel = [self sbx_makeDetailLabel];
        _sbxDotLabel.font = [UIFont systemFontOfSize:size];
        _sbxDotLabel.textAlignment = NSTextAlignmentCenter;
        _sbxDotLabel.text = @"·";
        _sbxTimeoutLabel = [self sbx_makeDetailLabel];
        _sbxTimeoutLabel.font = [UIFont systemFontOfSize:size];
        _sbxTimeoutLabel.textAlignment = NSTextAlignmentRight;
        self.detailTextLabel.hidden = YES;
    }
    return self;
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    id label = [specifier propertyForKey:@"label"];
    if ([label isKindOfClass:[NSString class]]) self.textLabel.text = label;
    id time = [specifier propertyForKey:@"sbxTime"];
    id timeout = [specifier propertyForKey:@"sbxTimeout"];
    if (![time isKindOfClass:[NSString class]] || ![timeout isKindOfClass:[NSString class]]) {
        id value = [specifier propertyForKey:@"value"];
        NSArray *parts = [value isKindOfClass:[NSString class]]
            ? [value componentsSeparatedByString:@" · "] : @[];
        time = parts.count > 0 ? parts[0] : @"";
        timeout = parts.count > 1 ? parts[1] : @"";
    }
    _sbxTimeLabel.text = time;
    _sbxTimeoutLabel.text = timeout;
    self.detailTextLabel.text = @"";
    self.detailTextLabel.hidden = YES;
    self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.detailTextLabel.hidden = YES;
    CGRect bounds = self.contentView.bounds;
    static CGFloat cachedSize = 0, cachedTimeoutWidth = 0, cachedTimeWidth = 0;
    CGFloat fontSize = _sbxTimeoutLabel.font.pointSize;
    if (fontSize != cachedSize) {
        cachedSize = fontSize;
        cachedTimeoutWidth = ceil([@"5分钟" sizeWithAttributes:
            @{NSFontAttributeName: _sbxTimeoutLabel.font}].width);
        cachedTimeWidth = ceil([@"23:59" sizeWithAttributes:
            @{NSFontAttributeName: _sbxTimeLabel.font}].width);
    }
    CGFloat x = CGRectGetMaxX(bounds);
    _sbxTimeoutLabel.frame = CGRectMake(x - cachedTimeoutWidth, 0,
                                        cachedTimeoutWidth, bounds.size.height);
    x -= cachedTimeoutWidth;
    _sbxDotLabel.frame = CGRectMake(x - 20.0, 0, 20.0, bounds.size.height);
    x -= 20.0;
    _sbxTimeLabel.frame = CGRectMake(x - cachedTimeWidth, 0,
                                     cachedTimeWidth, bounds.size.height);
}
@end


#pragma mark - SystemBoxRootListController (0x1e030, superclass PSListController)

@interface SystemBoxRootListController : PSListController
- (NSString *)sb_specifierPlistName;
- (void)sbx_applyBackTitle;
@end

@implementation SystemBoxRootListController

// 0x4000 — subclasses override with their plist name.
- (NSString *)sb_specifierPlistName { return @"Root"; }
- (void)sbx_copyProbeLog:(id)sender {
    NSString *log = SBXProbeCopyAll();
    [UIPasteboard generalPasteboard].string = log;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"探针日志已复制"
        message:[NSString stringWithFormat:@"共 %lu 行,粘贴发回即可", (unsigned long)[log componentsSeparatedByString:@"\n"].count]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)sbx_clearProbeLog:(id)sender { SBXProbeClear(); }

// 0x400c — lazy-load specifiers from <sb_specifierPlistName>.plist, target=self.
// NOTE: read/write of prefs is NOT via PS defaults domain; see read/setPreferenceValue below.
- (NSMutableArray *)specifiers {
    SBXRegisterSliderCell(); // 建行前确保滑条 cell 类已注册
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:[self sb_specifierPlistName] target:self];
    }
    return _specifiers;
}

// 0x40a0 — every page gets a 注销 (respring) right bar button + grouped background;
// only the Root page clears its title (no big header).
- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"注销" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(respring)];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"]) {
        [self sbx_applyBackTitle];
    }
}
// 首页一键与分类卡片间距缩小:分组头尾压到最小。
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"])
        return 6.0;
    return [super tableView:tableView heightForHeaderInSection:section];
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"])
        return 6.0;
    return [super tableView:tableView heightForFooterInSection:section];
}

// 0x420c — anti-tamper / provenance check, Root page only, on every appearance.
// Reads the first readable dpkg status file, finds the com.systembox stanza,
// and enables interaction only if Status/Author/Maintainer match exactly.
// 子页返回标题恒「系统增强」:PSListController 进页会重置标题,
/// viewDidLoad 设一次不够,进页/离页/子页出现时反复强制。
- (void)sbx_applyBackTitle {
    self.navigationItem.titleView = nil;
    self.title = @"系统增强";
    self.navigationItem.backButtonTitle = @"系统增强";
    self.navigationItem.backBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"系统增强"
            style:UIBarButtonItemStylePlain target:nil action:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    sbxPrefsCache = nil; // 每页进页重读偏好,外部改动不显示陈旧值
    // 切 App 回来时 cell 可能保留旧开关态:重读后刷新可见行,
    // 显示与偏好文件一致,不回弹成开。
    [self.table reloadData];
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"]) {
        [self sbx_applyBackTitle];
    } else {
        // 子页:直接改栈里上一页(首页)的返回标题,防回退「越狱插件」
        NSArray *stack = self.navigationController.viewControllers;
        NSUInteger idx = [stack indexOfObject:self];
        if (idx != NSNotFound && idx > 0) {
            UIViewController *prev = stack[idx - 1];
            prev.navigationItem.backButtonTitle = @"系统增强";
            prev.navigationItem.backBarButtonItem =
                [[UIBarButtonItem alloc] initWithTitle:@"系统增强"
                    style:UIBarButtonItemStylePlain target:nil action:nil];
        }
        self.navigationItem.backButtonTitle = @"系统增强";
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"])
        [self sbx_applyBackTitle];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (![[self sb_specifierPlistName] isEqualToString:@"Root"]) return;
    // 防篡改校验通过后进程内缓存:dpkg status 数 MB,每次返回首页
    // 主线程全量解析是卡顿来源;未通过时每次重查(装好后可恢复)。
    static BOOL sbxAntiTamperValid = NO;
    if (sbxAntiTamperValid) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *jbStatus = jbroot(@"/var/lib/dpkg/status");
    if (jbStatus.length) [paths addObject:jbStatus];
    for (NSString *path in @[@"/var/jb/var/lib/dpkg/status", @"/var/lib/dpkg/status", @"/Library/dpkg/status"]) {
        if (![paths containsObject:path]) [paths addObject:path];
    }
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *p = [[@"/var/containers/Bundle/Application" stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:@"var/lib/dpkg/status"];
        if (![paths containsObject:p]) [paths addObject:p]; // 与 Tweak 一致枚举全部候选,残留 jbroot 不锁死设置页
    }
    BOOL valid = NO;
    for (NSString *statusPath in paths) {
      if (valid) break;
      NSData *data = [NSData dataWithContentsOfFile:statusPath];
      if (!data.length) continue;
      NSString *statusText = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
      if (statusText.length) { // 任一候选 status 里有匹配 stanza 即有效,不被残留旧文件锁死
        NSString *normalized = [statusText stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
        for (NSString *paragraph in [normalized componentsSeparatedByString:@"\n\n"]) {
            NSMutableDictionary *fields = [NSMutableDictionary dictionary];
            NSString *lastKey = nil;
            for (NSString *line in [paragraph componentsSeparatedByString:@"\n"]) {
                if (!line.length) continue;
                if ([line hasPrefix:@" "] || [line hasPrefix:@"\t"]) { // continuation line
                    if (lastKey) {
                        NSString *old = fields[lastKey] ?: @"";
                        fields[lastKey] = [NSString stringWithFormat:@"%@\n%@",
                                           old, [line stringByTrimmingCharactersInSet:
                                                 [NSCharacterSet whitespaceCharacterSet]]];
                    }
                    continue;
                }
                NSRange colon = [line rangeOfString:@":"];
                if (colon.location == NSNotFound) continue;
                NSString *key = [line substringToIndex:colon.location];
                NSString *value = [[line substringFromIndex:colon.location + 1]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                fields[key] = value;
                lastKey = key;
            }
            if ([fields[@"Package"] isEqualToString:@"com.systembox"] &&
                [fields[@"Status"] isEqualToString:@"install ok installed"] &&
                [fields[@"Maintainer"] isEqualToString:@"系统增强"]) {
                valid = YES;
                break;
            }
        }
      }
    }
    sbxAntiTamperValid = valid;
    self.table.userInteractionEnabled = valid;
    self.navigationItem.rightBarButtonItem.enabled = valid;
}

// 0x5128 — super cell, then: systemImage -> SF Symbol (18pt, template, tint rgb .45/.5/.74),
// subtitle -> detailTextLabel (0 lines, secondary).
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    NSString *systemImage = [specifier propertyForKey:@"systemImage"];
    // 滑杆行原生布局不给图标留位,设了会与滑杆重叠:不设图标。
    if ([[specifier propertyForKey:@"cell"]
            isEqualToString:@"PSSliderCell"])
        systemImage = nil;
    if (systemImage.length) {
        // 图标缓存:每 cell 生成 SF Symbol 是列表滑动主线程开销
        static NSMutableDictionary<NSString *, UIImage *> *iconCache;
        static UIColor *iconTint;
        if (!iconCache) {
            iconCache = [NSMutableDictionary dictionary];
            iconTint = [UIColor colorWithRed:0.45 green:0.5 blue:0.74 alpha:1];
        }
        UIImage *image = iconCache[systemImage];
        if (!image) {
            UIImageSymbolConfiguration *config =
                [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
            image = [[UIImage systemImageNamed:systemImage withConfiguration:config]
                              imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            if (image) iconCache[systemImage] = image;
        }
        cell.imageView.image = image;
        cell.imageView.tintColor = iconTint;
    } else {
        cell.imageView.image = nil; // 复用 cell 不能残留上一个图标
    }
    NSString *subtitle = [specifier propertyForKey:@"subtitle"];
    if (cell.detailTextLabel) {
        if (subtitle.length) {
            cell.detailTextLabel.text = subtitle;
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        } else {
            cell.detailTextLabel.text = nil; // 复用 cell 清副标题残留
            cell.detailTextLabel.numberOfLines = 1;
        }
    }
    cell.textLabel.textColor = [UIColor labelColor];
    // 一键全开/全关(首页 sbxAllScope=all、子页 =page):背景卡片缩短
    // 居中,宽度按图标+文字自适应;其它行(分类/开关等)保持原样。
    // 原生 textLabel/imageView 位置由 cell 布局管控,改 frame 会被
    // layoutSubviews 重置,故目标行隐藏原生标签,改用自绘居中内容。
    static const NSInteger kSBXAllCardTag = 90210;
    UIView *allCard = [cell.contentView viewWithTag:kSBXAllCardTag];
    if ([specifier propertyForKey:@"sbxAllScope"]) {
        NSString *title = [specifier propertyForKey:@"label"] ?: cell.textLabel.text ?: @"";
        UIFont *font = cell.textLabel.font ?: [UIFont systemFontOfSize:17.0];
        CGFloat textWidth = ceil([title sizeWithAttributes:
            @{NSFontAttributeName: font}].width);
        CGFloat iconWidth = cell.imageView.image ? 24.0 : 0.0;
        CGFloat contentWidth = iconWidth + (iconWidth ? 8.0 : 0.0) + textWidth;
        CGFloat maxWidth = tableView.bounds.size.width > 64.0
            ? tableView.bounds.size.width - 64.0 : contentWidth + 64.0;
        CGFloat cardWidth = MIN(contentWidth + 64.0, maxWidth);
        if (!allCard) {
            allCard = [[UIView alloc] init];
            allCard.tag = kSBXAllCardTag;
            allCard.layer.cornerRadius = 10.0;
            allCard.layer.cornerCurve = kCACornerCurveContinuous;
            allCard.clipsToBounds = YES;
            allCard.userInteractionEnabled = NO;
            UIImageView *iconView = [[UIImageView alloc] init];
            iconView.tag = 1;
            iconView.contentMode = UIViewContentModeCenter;
            [iconView.widthAnchor constraintEqualToConstant:24.0].active = YES;
            UILabel *titleLabel = [[UILabel alloc] init];
            titleLabel.tag = 2;
            UIStackView *stack = [[UIStackView alloc]
                initWithArrangedSubviews:@[iconView, titleLabel]];
            stack.tag = 3;
            stack.axis = UILayoutConstraintAxisHorizontal;
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 8.0;
            stack.translatesAutoresizingMaskIntoConstraints = NO;
            [allCard addSubview:stack];
            [NSLayoutConstraint activateConstraints:@[
                [stack.centerXAnchor constraintEqualToAnchor:allCard.centerXAnchor],
                [stack.centerYAnchor constraintEqualToAnchor:allCard.centerYAnchor],
            ]];
            [cell.contentView insertSubview:allCard atIndex:0];
        }
        // 卡片本体透明:白底走 cell.backgroundView、灰底走
        // selectedBackgroundView,原生点按高亮自动切换(同分类行)。
        // 卡片不透明会盖住选中背景,点击看不到灰色。
        allCard.backgroundColor = [UIColor clearColor];
        allCard.translatesAutoresizingMaskIntoConstraints = NO;
        // 只清旧宽度约束(挂在卡片自身),勿动 stack 居中约束
        for (NSLayoutConstraint *c in [allCard.constraints copy]) {
            if (c.firstItem == allCard &&
                c.firstAttribute == NSLayoutAttributeWidth)
                c.active = NO;
        }
        // 卡片约束挂在 contentView 上,先清掉旧的同类约束防复用叠加
        for (NSLayoutConstraint *c in [cell.contentView.constraints copy]) {
            if (c.firstItem == allCard || c.secondItem == allCard)
                c.active = NO;
        }
        [NSLayoutConstraint activateConstraints:@[
            [allCard.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
            [allCard.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
            [allCard.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            [allCard.widthAnchor constraintEqualToConstant:cardWidth],
        ]];
        UIImageView *iconView = (UIImageView *)[allCard viewWithTag:1];
        UILabel *titleLabel = (UILabel *)[allCard viewWithTag:2];
        iconView.image = cell.imageView.image;
        iconView.tintColor = cell.imageView.tintColor;
        titleLabel.text = title;
        titleLabel.font = font;
        titleLabel.textColor = [UIColor labelColor];
        iconView.hidden = !cell.imageView.image;
        cell.textLabel.hidden = YES;
        cell.imageView.hidden = YES;
        if (cell.detailTextLabel) cell.detailTextLabel.hidden = YES;
        cell.backgroundColor = [UIColor clearColor];
        cell.contentView.backgroundColor = [UIColor clearColor];
        cell.accessibilityLabel = title;
        // 常态白卡/点按灰卡都只占缩短后的卡片宽度,不铺满整行;
        // 像分类行一样点击有灰色背景。
        UIView * (^makeCardBackground)(UIColor *) = ^UIView *(UIColor *color) {
            UIView *container = [[UIView alloc] init];
            container.backgroundColor = [UIColor clearColor];
            UIView *card = [[UIView alloc] init];
            card.backgroundColor = color;
            card.layer.cornerRadius = 10.0;
            card.layer.cornerCurve = kCACornerCurveContinuous;
            card.translatesAutoresizingMaskIntoConstraints = NO;
            [container addSubview:card];
            [NSLayoutConstraint activateConstraints:@[
                [card.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
                [card.topAnchor constraintEqualToAnchor:container.topAnchor],
                [card.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
                [card.widthAnchor constraintEqualToConstant:cardWidth],
            ]];
            return container;
        };
        cell.backgroundView = makeCardBackground(
            [UIColor secondarySystemGroupedBackgroundColor]);
        cell.selectedBackgroundView = makeCardBackground(
            [UIColor systemGray4Color]);
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else {
        // 复用恢复:非一键行去掉缩短卡片,还原原生标签与整行背景
        [allCard removeFromSuperview];
        cell.textLabel.hidden = NO;
        cell.imageView.hidden = NO;
        if (cell.detailTextLabel) cell.detailTextLabel.hidden = NO;
        cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        cell.contentView.backgroundColor = [UIColor clearColor];
        cell.backgroundView = nil;
        cell.selectedBackgroundView = nil;
        cell.accessibilityLabel = nil;
    }
    return cell;
}

// 0x6f58 / 0x70e4 — linear search of specifiers by "key" / "action" property.
- (PSSpecifier *)sb_specifierForPreferenceKey:(NSString *)key {
    if (!key.length) return nil;
    for (PSSpecifier *specifier in self.specifiers) {
        if ([[specifier propertyForKey:@"key"] isEqualToString:key]) return specifier;
    }
    return nil;
}
- (PSSpecifier *)sb_specifierForAction:(NSString *)action {
    if (!action.length) return nil;
    for (PSSpecifier *specifier in self.specifiers) {
        if ([[specifier propertyForKey:@"action"] isEqualToString:action]) return specifier;
    }
    return nil;
}

// 0x7270 — reflect a mutex change in the visible switch cell without reloading.
- (void)sb_updateVisibleSwitchForKey:(NSString *)key value:(BOOL)value {
    PSSpecifier *specifier = [self sb_specifierForPreferenceKey:key];
    if (!specifier) return;
    UITableViewCell *cell = [self cachedCellForSpecifier:specifier];
    if ([cell isKindOfClass:[PSControlTableCell class]]) {
        [(PSControlTableCell *)cell setValue:@(value)];
        UIControl *control = [(PSControlTableCell *)cell control];
        if ([control isKindOfClass:[UISwitch class]]) {
            [(UISwitch *)control setOn:value animated:YES];
        }
    }
}

// 0x74b0 — prefs are read straight from the plist file (jbroot path), not NSUserDefaults.
// Missing key -> specifier "default" property.
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return [specifier propertyForKey:@"default"];
    id value = SBLoadPrefs()[key];
    if (value && ![value isKindOfClass:[NSNumber class]] && ![value isKindOfClass:[NSString class]])
        value = nil; // 损坏偏好的数组/字典值会让开关 cell 崩
    value = value ?: [specifier propertyForKey:@"default"];
    // 开关 cell 统一回 NSNumber bool,字符串 "0"/"1" 混排会让状态错位
    if ([[specifier propertyForKey:@"cell"] isEqualToString:@"PSSwitchCell"] ||
        [key isEqualToString:@"dockReflectionUltraClearEnabled"])
        return @(([value isKindOfClass:[NSNumber class]] ||
                  [value isKindOfClass:[NSString class]])
                 ? [value boolValue] : NO);
    // 旧版超清间距 -13 = 新版默认 0(基准已对齐原版),显示归一为 0.00
    if ([key isEqualToString:@"dockReflectionUltraClearSpacingOffset"] &&
        [value doubleValue] == -13)
        return @"0.00";
    return value;
}

// 0x75c4 — write path for all plist specifiers. Sanitizes some numeric keys, writes the whole plist atomically, posts Darwin notification,
// then syncs visible switches for every changed key (block at 0x7eb4).
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return;
    id newValue = value;
    if ([key isEqualToString:@"fakeBatteryPercent"]) {
        NSInteger v = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
        newValue = @(MIN(MAX(v, 0), 100));
    } else if ([key isEqualToString:@"lockScreenBottomCornerRadius"] ||
               [key isEqualToString:@"folderPreviewIconScale"] ||
               [key isEqualToString:@"dockReflectionUltraClearSpacingOffset"]) {
        double fallback = [key isEqualToString:@"lockScreenBottomCornerRadius"] ? 60
                        : [key isEqualToString:@"folderPreviewIconScale"] ? 0.85 : 0;
        NSString *text = [value isKindOfClass:[NSString class]]
            ? [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : nil;
        double v = fallback;
        if (text.length) {
            NSScanner *scanner = [NSScanner scannerWithString:text];
            double parsed; if ([scanner scanDouble:&parsed] && [scanner isAtEnd] && isfinite(parsed)) v = parsed;
        } else if ([value isKindOfClass:[NSNumber class]]) v = [value doubleValue];
        if ([key isEqualToString:@"lockScreenBottomCornerRadius"]) v = fmin(fmax(v, 0), 200);
        if ([key isEqualToString:@"folderPreviewIconScale"]) v = fmin(fmax(v, 0.6), 1);
        if ([key hasPrefix:@"dockReflection"]) v = fmin(fmax(v, -100), 100);
        v = round(v * 100) / 100;
        newValue = [NSString stringWithFormat:@"%.2f", v];
    }
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    if (newValue) prefs[key] = newValue; else [prefs removeObjectForKey:key];

    if (!SBWritePrefsAndNotify(prefs)) { [self reloadSpecifiers]; return; } // 写失败回滚 UI,不假装已保存
    if ([key isEqualToString:@"dockReflectionUltraClearEnabled"]) {
        [self sb_updateVisibleSwitchForKey:@"dockReflectionUltraClearEnabled"
                                     value:[prefs[@"dockReflectionUltraClearEnabled"] boolValue]];
    }
}

// 一键全开/全关:首页作用于全部子页开关,子页只作用于当前页开关。
// 开关清单从各页 plist 的 PSSwitchCell
// 动态收集,不写死键名;全部键一次写入只发一次通知,避免逐个写
// 偏好反复触发 SpringBoard 刷新。显式写 @YES/@NO,缺键种子默认开
// 逻辑不会把显式关覆盖回开。
- (NSArray<NSString *> *)sbx_switchKeysForScope:(NSString *)scope {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSArray *specifierLists;
    if ([scope isEqualToString:@"all"]) {
        // 全部 8 个分类平铺首页(无二级),一键全开/全关收集全部子页
        NSArray<NSString *> *pageNames = @[
            @"FeaturesCC", @"FeaturesLock", @"FeaturesDesktop",
            @"FeaturesCamera", @"FeaturesKeyboard", @"FeaturesApps",
            @"FeaturesSystem", @"FeaturesRecord", @"HideSerial"];
        NSMutableArray *lists = [NSMutableArray array];
        for (NSString *name in pageNames) {
            NSArray *list = [self loadSpecifiersFromPlistName:name
                                                       target:self];
            if (!list.count) return @[]; // 任一页 plist 缺失/损坏即失败,不静默漏关
            [lists addObject:list];
        }
        specifierLists = lists;
    } else {
        specifierLists = @[self.specifiers ?: @[]];
    }
    for (NSArray *list in specifierLists) {
        for (PSSpecifier *specifier in list) {
            if (![[specifier propertyForKey:@"cell"]
                    isEqualToString:@"PSSwitchCell"]) continue;
            NSString *key = [specifier propertyForKey:@"key"];
            if ([key isKindOfClass:[NSString class]] && key.length &&
                ![keys containsObject:key])
                [keys addObject:key];
        }
    }
    return keys;
}
- (void)sbx_setAllSwitches:(BOOL)value specifier:(PSSpecifier *)specifier {
    NSString *scope = [specifier propertyForKey:@"sbxAllScope"];
    if (![scope isKindOfClass:[NSString class]] || !scope.length)
        scope = [[self sb_specifierPlistName] isEqualToString:@"Root"]
            ? @"all" : @"page";
    NSArray<NSString *> *keys = [self sbx_switchKeysForScope:scope];
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    if (keys.count) {
        for (NSString *key in keys) prefs[key] = @(value);
        // 伪装电量是数值项无开关:全关时一并清零,否则仍生效
        if (!value && [scope isEqualToString:@"all"])
            prefs[@"fakeBatteryPercent"] = @0;
    }
    if (!keys.count || !SBWritePrefsAndNotify(prefs)) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"保存失败"
            message:@"开关设置未能写入，请重试。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
            style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    sbxPrefsCache = nil; // 重读新值刷新当前页开关显示
    UITableView *table = nil;
    if ([self respondsToSelector:@selector(table)]) {
        id v = [self table];
        if ([v isKindOfClass:[UITableView class]]) table = v;
    }
    [table reloadData];
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"])
        [self sbx_applyBackTitle];
}
- (void)sbx_enableAllSwitches:(PSSpecifier *)specifier {
    [self sbx_setAllSwitches:YES specifier:specifier];
}
- (void)sbx_disableAllSwitches:(PSSpecifier *)specifier {
    [self sbx_setAllSwitches:NO specifier:specifier];
}
- (void)sbx_openGeneral:(PSSpecifier *)specifier {
    // 打开通用:跳设置「通用」页
    NSURL *url = [NSURL URLWithString:@"App-prefs:General"];
    if ([[UIApplication sharedApplication] canOpenURL:url])
        [[UIApplication sharedApplication] openURL:url options:@{}
                                 completionHandler:nil];
}
- (void)sbx_resetHideSerial:(PSSpecifier *)specifier {
    // 一键重置:清空隐藏序列号全部自定义文本恢复默认空
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    for (NSString *key in @[@"hsDeviceName", @"hsSoftware", @"hsModelName",
            @"hsModelNum", @"hsSerialNum", @"hsWarrantyTxt",
            @"hsWarrantyDate", @"hsNetwork", @"hsSongs", @"hsVideos",
            @"hsPhotos", @"hsApps", @"hsCapacity", @"hsAvailable",
            @"hsCarrier", @"hsWifi", @"hsBluetooth", @"hsIMEI",
            @"hsICCID", @"hsMEID", @"hsModem", @"hsEID",
            @"hsCarrierLock", @"hsVersion", @"hsSummary", @"hsBattery"])
        [prefs removeObjectForKey:key];
    if (SBWritePrefsAndNotify(prefs)) [self reloadSpecifiers];
}

// 0x8d08 — confirm alert; 确定 (destructive) runs sbreload, falling back to killall -9 SpringBoard
// (block at 0x8dfc; posix_spawn, no shell).
- (void)respring {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"注销"
        message:@"确定要注销 SpringBoard 吗？" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        const char *sbreload = SBResolveExecutable("/var/jb/usr/bin/sbreload", "/usr/bin/sbreload");
        if (sbreload) {
            char *const argv[] = {(char *)"sbreload", NULL};
            pid_t pid = 0;
            if (posix_spawn(&pid, sbreload, NULL, NULL, argv, NULL) == 0) {
                // 异步等待:sbreload 挂住不冻结设置页;失败再 killall。
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    int status = 0;
                    if (waitpid(pid, &status, 0) == pid &&
                        WIFEXITED(status) && WEXITSTATUS(status) == 0) return;
                    const char *killall2 = SBResolveExecutable(
                        "/var/jb/usr/bin/killall", "/usr/bin/killall");
                    if (killall2) {
                        char *const argv2[] = {(char *)"killall",
                            (char *)"-9", (char *)"SpringBoard", NULL};
                        pid_t pid2 = 0;
                        posix_spawn(&pid2, killall2, NULL, NULL, argv2, NULL);
                    }
                });
                return;
            }
        }
        const char *killall = SBResolveExecutable("/var/jb/usr/bin/killall", "/usr/bin/killall");
        BOOL spawned = NO;
        if (killall) {
            char *const argv[] = {(char *)"killall", (char *)"-9", (char *)"SpringBoard", NULL};
            pid_t pid = 0;
            spawned = posix_spawn(&pid, killall, NULL, NULL, argv, NULL) == 0;
        }
        if (!spawned) {
            UIAlertController *fail = [UIAlertController alertControllerWithTitle:@"注销失败"
                message:@"找不到 sbreload/killall，请手动注销。" preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:fail animated:YES completion:nil];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

#pragma mark - Sub-page controllers (all inherit Root behavior incl. 注销 button)

// 分类页基类(自动锁定滚轮/进页刷新),本身不挂首页,无二级索引页。
@interface SystemBoxFeaturesListController : SystemBoxRootListController @end
@implementation SystemBoxFeaturesListController
- (void)viewDidLoad {
    [super viewDidLoad];
    [self sbx_refreshAutoLockValues];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    sbxPrefsCache = nil; // 进页重读偏好,滚动中走缓存
    [self sbx_refreshAutoLockValues];
    UITableView *table = nil;
    if ([self respondsToSelector:@selector(table)]) {
        id v = [self table];
        if ([v isKindOfClass:[UITableView class]]) table = v;
    }
    [table reloadData];
}
// 定时自动锁定偏好键与 AutoLockSchedule.m 一致(autoLockDay/Night*),
// 默认 07:00 永不、23:00 起 5 分钟;写文件+域+通知,与其它开关同一通道
- (long long)sbx_intForKey:(NSString *)key default:(long long)def {
    id v = SBLoadPrefs()[key];
    return ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])
        ? [v longLongValue] : def;
}
- (BOOL)sbx_setInt:(long long)value forKey:(NSString *)key {
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    prefs[key] = @(value);
    if (!SBWritePrefsAndNotify(prefs)) return NO;
    id readBack = SBLoadPrefs()[key]; // 回读校验,不假装已保存
    return ([readBack isKindOfClass:[NSNumber class]] ||
            [readBack isKindOfClass:[NSString class]]) &&
           [readBack longLongValue] == value;
}
- (NSArray<NSString *> *)sbx_timeoutTitles {
    static NSArray *titles = nil;
    if (!titles) titles = @[@"30秒", @"1分钟", @"2分钟", @"3分钟", @"4分钟", @"5分钟", @"永不"];
    return titles;
}
- (NSArray<NSNumber *> *)sbx_timeoutValues {
    static NSArray *values = nil;
    if (!values) values = @[@30, @60, @120, @180, @240, @300, @2147483647];
    return values;
}
- (NSUInteger)sbx_timeoutRowForValue:(long long)timeout {
    switch (timeout) {
        case 30: return 0;
        case 60: return 1;
        case 120: return 2;
        case 180: return 3;
        case 240: return 4;
        case 300: return 5;
        default: return 6;
    }
}
- (BOOL)sbx_isNightPrefix:(NSString *)prefix {
    return [prefix isEqualToString:@"autoLockNight"];
}
- (void)sbx_updateSpecifier:(PSSpecifier *)spec prefix:(NSString *)prefix {
    BOOL night = [self sbx_isNightPrefix:prefix];
    long long hour = MAX(0, MIN(23, [self sbx_intForKey:
        [prefix stringByAppendingString:@"Hour"] default:(night ? 23 : 7)]));
    long long minute = MAX(0, MIN(59, [self sbx_intForKey:
        [prefix stringByAppendingString:@"Minute"] default:0]));
    long long timeout = [self sbx_intForKey:[prefix stringByAppendingString:@"Timeout"]
                                    default:(night ? 300 : 2147483647)];
    NSString *time = [NSString stringWithFormat:@"%02lld:%02lld", hour, minute];
    NSString *timeoutTitle = [self sbx_timeoutTitles][[self sbx_timeoutRowForValue:timeout]];
    [spec setProperty:[NSString stringWithFormat:@"%@ · %@", time, timeoutTitle] forKey:@"value"];
    [spec setProperty:time forKey:@"sbxTime"];
    [spec setProperty:timeoutTitle forKey:@"sbxTimeout"];
}
- (void)sbx_refreshAutoLockValues {
    for (PSSpecifier *spec in self.specifiers) {
        if ([[spec propertyForKey:@"sbxPicker"] isEqualToString:@"timeTimeout"]) {
            NSString *prefix = [spec propertyForKey:@"sbxPrefix"];
            if ([prefix isKindOfClass:[NSString class]])
                [self sbx_updateSpecifier:spec prefix:prefix];
        }
    }
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    id kind = [spec propertyForKey:@"sbxPicker"];
    if (!spec || ![kind isEqualToString:@"timeTimeout"]) {
        if ([PSListController instancesRespondToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
            [super tableView:tableView didSelectRowAtIndexPath:indexPath];
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self sbx_presentTimePickerForSpecifier:spec];
}
// 三列滚轮:小时(0点-23点循环)/分钟(00分-59分循环)/自动锁定,滑动即生效,无完成按钮
- (void)sbx_presentTimePickerForSpecifier:(PSSpecifier *)spec {
    NSString *prefix = [spec propertyForKey:@"sbxPrefix"];
    if (![prefix isKindOfClass:[NSString class]]) return;
    BOOL night = [self sbx_isNightPrefix:prefix];
    static NSArray<NSString *> *hourTitles = nil;
    static NSArray<NSString *> *minuteTitles = nil;
    if (!hourTitles) {
        NSMutableArray *h = [NSMutableArray arrayWithCapacity:24];
        for (NSInteger i = 0; i < 24; i++) [h addObject:[NSString stringWithFormat:@"%ld点", (long)i]];
        hourTitles = [h copy];
        NSMutableArray *m = [NSMutableArray arrayWithCapacity:60];
        for (NSInteger i = 0; i < 60; i++) [m addObject:[NSString stringWithFormat:@"%02ld分", (long)i]];
        minuteTitles = [m copy];
    }
    NSArray<NSString *> *timeoutTitles = [self sbx_timeoutTitles];
    NSArray<NSNumber *> *timeoutValues = [self sbx_timeoutValues];
    long long hour = MAX(0, MIN(23, [self sbx_intForKey:
        [prefix stringByAppendingString:@"Hour"] default:(night ? 23 : 7)]));
    long long minute = MAX(0, MIN(59, [self sbx_intForKey:
        [prefix stringByAppendingString:@"Minute"] default:0]));
    long long timeout = [self sbx_intForKey:[prefix stringByAppendingString:@"Timeout"]
                                    default:(night ? 300 : 2147483647)];
    NSUInteger timeoutRow = [self sbx_timeoutRowForValue:timeout];
    __weak typeof(self) weakSelf = self;
    [SBXValuePicker presentWithTitle:@"开始时间 / 自动锁定"
                          components:@[hourTitles, minuteTitles, timeoutTitles]
                         currentRows:@[@(hour), @(minute), @(timeoutRow)]
                   loopingComponents:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 2)]
                              onPick:^(NSInteger component, NSInteger row) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        BOOL saved = NO;
        if (component == 0) {
            saved = [strongSelf sbx_setInt:MAX(0, MIN(23, row))
                                    forKey:[prefix stringByAppendingString:@"Hour"]];
        } else if (component == 1) {
            saved = [strongSelf sbx_setInt:MAX(0, MIN(59, row))
                                    forKey:[prefix stringByAppendingString:@"Minute"]];
        } else if (component == 2 && row >= 0 && row < (NSInteger)timeoutValues.count) {
            saved = [strongSelf sbx_setInt:timeoutValues[row].longLongValue
                                    forKey:[prefix stringByAppendingString:@"Timeout"]];
        } else {
            return;
        }
        if (!saved) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:@"保存失败"
                message:@"定时自动锁定设置未能写入，请重试。"
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好"
                style:UIAlertActionStyleDefault handler:nil]];
            [strongSelf presentViewController:alert animated:YES completion:nil];
        }
        [strongSelf sbx_updateSpecifier:spec prefix:prefix];
        if ([strongSelf respondsToSelector:@selector(reloadSpecifier:animated:)])
            [strongSelf reloadSpecifier:spec animated:YES];
    }];
}
@end

// 8 个分类页平铺首页:继承分类页基类(自动锁定滚轮/进页刷新),
// 只换 plist 与标题;每页顶部一键只作用于本页开关。
#define SBX_FEATURE_PAGE(Name, Plist, Title) \
@interface SystemBox##Name##ListController : SystemBoxFeaturesListController @end \
@implementation SystemBox##Name##ListController \
- (NSString *)sb_specifierPlistName { return Plist; } \
- (void)viewDidLoad { \
    [super viewDidLoad]; \
    self.title = Title; \
    self.navigationItem.title = Title; \
} \
@end
SBX_FEATURE_PAGE(FeaturesCC, @"FeaturesCC", @"控制中心与状态栏")
SBX_FEATURE_PAGE(FeaturesLock, @"FeaturesLock", @"锁屏与通知")
SBX_FEATURE_PAGE(FeaturesDesktop, @"FeaturesDesktop", @"文件夹与桌面")
SBX_FEATURE_PAGE(FeaturesCamera, @"FeaturesCamera", @"相机与相册")
SBX_FEATURE_PAGE(FeaturesKeyboard, @"FeaturesKeyboard", @"键盘与输入")
SBX_FEATURE_PAGE(FeaturesApps, @"FeaturesApps", @"应用增强")
SBX_FEATURE_PAGE(FeaturesSystem, @"FeaturesSystem", @"设置与系统")
SBX_FEATURE_PAGE(FeaturesRecord, @"FeaturesRecord", @"录屏与画中画")
SBX_FEATURE_PAGE(HideSerial, @"HideSerial", @"隐藏序列号")
#undef SBX_FEATURE_PAGE

