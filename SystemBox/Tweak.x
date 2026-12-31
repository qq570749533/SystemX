// Tweak.x — SystemX (com.wkk.systembox 1.5-8end) 主 dylib SystemBox.dylib arm64e 逆向重构
// 522 个 hook + 13 个 %new + 15 个新增类,补全见 analysis/reconstruction/batch1-5;
// 标「近似/低」者为结构级重构,个别 selector 名/区域判定仍为推断(见各处注释)。
// 特别保留:录屏勿扰只判任意专注 isActive(原版 bug,勿改);_trailingCustomPageCount
// 直接 %orig 与 isAppLibraryAllowed/Supported 返回 YES 的下拉搜索修复(勿按原版还原)。
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <AudioToolbox/AudioToolbox.h>
#import <dlfcn.h>
#import <notify.h>
#import <math.h>
#import <limits.h>

// 安全副本:私有设置/参数类常只实现 NSCopying 不实现 NSMutableCopying,
// 直接 mutableCopy 会抛 NSInvalidArgumentException(2026-12-31 卡注销实锤:
// SBIconSimpleLabelView settings)。按协议判定,异常兜底返回 nil。
static id SBXSafeCopy(id object) {
    if (!object) return nil;
    @try {
        if ([object conformsToProtocol:@protocol(NSMutableCopying)])
            return [object mutableCopy];
        if ([object conformsToProtocol:@protocol(NSCopying)] ||
            [object respondsToSelector:@selector(copyWithZone:)])
            return [object copy];
    } @catch (NSException *e) {
        return nil;
    }
    return nil;
}

// libroothide 的 jbroot(NSString*) 为 C++ 符号 __Z6jbrootP8NSString(0x4dbb0);
// 本工程 Makefile 未链 libroothide,故 dlsym 动态解析(已加载时语义同原版,未加载返回 nil)。
static NSString *SBJBRootPath(NSString *path) {
    typedef NSString *(*SBJBRootFn)(NSString *);
    static SBJBRootFn fn;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (SBJBRootFn)dlsym(RTLD_DEFAULT, "__Z6jbrootP8NSString");
    });
    if (fn) return fn(path);
    // libroothide 未预加载时扫描 RootHide 随机 jbroot 目录兜底
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:bundleDir error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *candidate = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:path];
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate])
            return candidate;
    }
    return nil;
}

// __const double 真值:2026-12-31 从原包 com.wkk.systembox_1.5-8-23end deb 解出
// SystemBox.dylib arm64e slice(base 0x80000,__TEXT,__const addr=offset=0x5b0e8,size 0x1a8)
// 逐 8 字节读回;模糊半径为 __DATA_CONST,__objc_doubleobj 对象 0x6cec8 的值槽(+8)=3.0。
static const double SBConst_0x5b0e8 = 900.0;   // 下滑呈现速度阈值
static const double SBConst_0x5b0f0 = -900.0;  // 上滑呈现速度阈值
static const double SBConst_0x5b110 = 0.01;    // alpha 阈值
static const double SBConst_0x5b158 = 9999.0;  // unlockZoomScale 最大缩放
static const double SBConst_0x5b1a0 = 0.2;     // VPN inactive alpha/文件夹 crossfade 阈值
static const double SBConst_0x5b1a8 = 0.9;     // 5GA 宽度系数
static const double SBConst_0x5b1b8 = 450.0;   // folderSize 宽度

// Dock 倒影关联对象 key(helper 0x3fa28/0x3fd04 与 %new 共用同一对 key)
static const void *kSBDockReflectionGaussianKey = &kSBDockReflectionGaussianKey;
static const void *kSBDockReflectionUltraClearKey = &kSBDockReflectionUltraClearKey;

// 手势 recognizer 全局(0x743a8/0x743b0/0x743b8 实测,0x743c0/0x743c8 相邻槽推断);
// 安装 helper(SBXInstallTapGestureOnView)写入,新增类 shouldBegin/handle 以指针相等校验,
// 全局为空(其它路径安装)时不拦截,避免与已展开 helper 未写全局的现状冲突。
static id sbx_doubleTapLockGesture_743a8;
static id sbx_lockScreenDoubleTapGesture_743b0;
static id sbx_twoFingerClearGesture_743b8;

// ---- reconstruction declarations (batch1-3, helper prototypes) ----
// ---- 本批新增声明（进程/状态全局）----
static __thread long sb_shortcutIslandDepth; // TLS 0x74318,快捷指令上岛重入计数
static BOOL sb_dndWasActiveBeforeRecording;  // 0x75898
static BOOL sb_dndAssertionTaken;            // 0x75899

// ---- 内部 helper 原型（命名为语义推断,地址为反汇编实址）----
BOOL SBIsDNDActive(void);                                       // 0x3cd54
id SBGetDNDAssertionService(void);                              // 0x3ced4
id SBValueForIvar(id object, const char *ivarName);             // 0x3ce44
NSArray *SBOpenProtectionShortcutItems(NSArray *items, id iconView); // 0x3d198
NSString *SBOpenProtectionKeyForIconView(id iconView);          // 0x3d458
BOOL SBIsOpenProtectionEnabledForKey(NSString *key);            // 0x3d784
NSString *SBOpenProtectionKeyForFolderIcon(id folderIcon);      // 0x3d868
BOOL SBHandleOpenProtectionShortcutItem(id item, id iconView);  // 0x3dd4c
void SBOpenProtectionHaptic(void);                              // 0x3e254
BOOL SBIsApplicationOpenProtected(id application);              // 0x3e2bc
void SBHideFolderTitleTextField(id textField);                  // 0x3e538
BOOL SBIsWidgetIcon(id icon);                                   // 0x3f0f8
NSString *SBIconLocationForIconView(id iconView);               // 0x3f1bc
id SBEnsureDockReflectionView(id iconView, const void *key);    // 0x3fa28
void SBLayoutDockReflection(id reflectionView, id iconView, id imageView,
                            UIImage *image, BOOL enabled, double spacingOffset); // 0x3fd04
void SBRemoveDockReflection(id iconView);                       // 0x3f958
BOOL SBIconViewNeedsDockReflection(id iconView);                // 0x4027c
void SBScheduleDockReflectionUpdate(id iconView);               // 0x4041c
void SBInvalidateDockReflection(id iconView);                   // 0x40740
void SBClearDockReflection(id iconView);                        // 0x40818
id SBOwningIconView(id iconImageView);                          // 0x4097c
id SBSafePerformSelector(id object, SEL selector);              // 0x327e0
BOOL SBIsFolderIconView(id iconView);                           // 0x4cd0c
BOOL SBIsDockIconView(id iconView);                             // 0x35d30
id SBFindIconAccessoryView(id iconView);                        // 0x4c998
BOOL SBIsFloatingDockLocation(id iconView, NSString *location); // 0x4cbb0
BOOL SBIsRootLocation(NSString *location);                      // 0x4a974
BOOL SBIsHomeOrFolderLocation(NSString *location);              // 0x3f330
BOOL SBIsFolderLocation(NSString *location);                    // 0x4cdf0
// SBIconImageInfo：4×double(d0-d3)，字段名近似
typedef struct { CGSize size; CGFloat scale; CGFloat continuousCornerRadius; } SBIconImageInfo;

// 状态全局（地址为原二进制 vmaddr）
static __thread NSInteger sbx_chargingWakeDepth;      // TLS 0x74330
static __thread NSInteger sbx_cardSwitcherDepth;      // TLS 0x74348
static BOOL sbx_passcodeVisible_75778;                // 0x75778
static BOOL sbx_springBoardLaunched_75862;            // 0x75862
static NSTimeInterval sbx_lastTapTime_758f8;          // 0x758f8
static __weak id sbx_coverSheetVC_743f0, sbx_coverSheetVC2_743f8;
static __weak id sbx_notifListVC_74400, sbx_masterList_74408;
static __strong id sbx_floatingDockController_744c0;

// 关联对象 key（原为静态地址/selector 指针）
static const void *kSBXSectionIdentifierKey_742e8 = &kSBXSectionIdentifierKey_742e8;
static const void *kSBXBundleIdentifierKey_742f8 = &kSBXBundleIdentifierKey_742f8;
static const void *kSBXAirplaneOverrideKey_73550 = &kSBXAirplaneOverrideKey_73550; // NULL key 会与其它 NULL-key 关联对象冲突

// __const double(真值已从原包 arm64e slice __const 读回,定义见下方 extern 定义段)
extern const double SBXConst_5b160, SBXConst_5b168;
extern const double SBXConst_5b190, SBXConst_5b198;
// block 字面量/invoke 本体未展开者（近似占位）
extern dispatch_block_t SBXLaunchDelayedBlock_68d50;
// selector 名未解出者（近似占位）
extern SEL SBXSel_72008, SBXSel_72768;

// 内部 helper（地址后缀为原 IMP；签名按调用点寄存器推断）
id SBXIvarValue_3ce44(id obj, const char *ivarName);
id SBXSafeMsgSend_327e0(id obj, SEL sel);
BOOL SBXIsBrandingBadge_45b80(id view);
void SBXHideBrandingBadges_4595c(id badgedIconView);
void SBXHideView_3e4c4(UIView *view);
void SBXInstallDoubleTapLock_37294(void);
void SBXRefreshIconControllerGestures_37920(void);
void SBXInstallDoubleTapLockOnView_37310(UIView *view);
void SBXRemoveDoubleTapLock_37514(id vc);
void SBXInstallTwoFingerClearOnView_375a4(UIView *view);
void SBXRemoveTwoFingerClear_37798(id vc);
void SBXSetFloatingDockPresented_46524(BOOL presented);
BOOL SBXShouldHideFloatingDock_46694(id obj);
static const void *sb_5gaWidthKey = &sb_5gaWidthKey; // 关联对象 key 不能为 NULL
static NSHashTable *sb_batteryPercentViews; // 0x74448:弱引用表(UIStatusBarBatteryPercentItemView)
static id sb_lastTappedIcon;           // 0x74528:上次点击的 icon(iconTapped 防连点)
static BOOL sb_folderBlurSuppressed;   // 0x7d930:setBackgroundBlurEnabled: 改写依据(见 0x2bec0)
static BOOL sb_zoomUpAnimatorFlag;     // 0x7d968:_newAnimatorForZoomUp: 写入 !arg
static BOOL sb_folderOpenFlag;         // 0x7d969:openFolderIcon: 清零
// 状态栏数据(0x47xxx-0x49xxx)
static BOOL SBHelper_0x480b8(NSString *text);                // 文本是否为网络类型(G/3G/4G/5G…大写比较,276B)
static void SBHelper_0x48354(UIView *stringView);            // 5GA:把文本改写为 5GA 富文本(1148B,串 '5GA')
static id   SBHelper_0x49190(id obj);                        // 取 displayItem/identifier(140B,细节未确证)
static BOOL SBHelper_0x4921c(id obj);                        // description 小写含 'vpn'(344B)
// 角标/标签
static void SBHelper_0x390d8(id sliderView);                 // 控制中心滑杆百分比标签(968B,串 '%ld%%')
static void SBHelper_0x394d8(id viewController);             // 锁屏滑动页子视图处理(452B)
static void SBHelper_0x3e4c4(UIView *v);                     // 隐藏视图:setHidden:YES/setAlpha:0/setUserInteractionEnabled:NO(116B)
static id   SBHelper_0x3f1bc(id iconView);                   // 取 icon 位置枚举(numberWithInteger:,372B)
static BOOL SBHelper_0x3f330(id location);                   // location 为 Root/Folder(212B)
static void SBHelper_0x4a368(id containerView);              // 小组件容器标签隐藏(184B)
static id   SBHelper_0x4a420(id settings);                   // 图标标签阴影设置副本(copy/setShadowAlpha:/Radius:/Color:,268B)
static void SBHelper_0x4a52c(id dotLabelView);               // 隐藏图标黄/蓝点标签(setHidden:/setAlpha:,128B)
static BOOL SBHelper_0x4a5ac(id dotLabelView);               // 该点标签是否应隐藏(164B)
// 文件夹/图标布局
static void SBHelper_0x4a730(id containerView);              // 优雅关闭文件夹:装 tap 手势(364B)
static BOOL SBHelper_0x4a974(id location);                   // location 含 SBIconLocationRoot(124B)
static NSMutableDictionary *SBHelper_0x4afa8(void);          // 读图标布局 plist 字典(220B)
static void SBHelper_0x4b084(NSDictionary *dict);            // 写图标布局 plist(252B)
static BOOL SBHelper_0x4cbb0(id iconView);                   // 在 Dock/FloatingDock 内(348B)
static BOOL SBHelper_0x4cd0c(id iconView);                   // 文件夹图标判定(isFolderIcon/icon,228B)
static BOOL SBHelper_0x4cdf0(id iconView);                   // location 为 SBIconLocationFolder(124B)
// 状态栏电量
static void SBHelper_0x3855c(id batteryView);                // 电量视图刷新(setNeedsDisplay/Layout,164B)
static void SBHelper_0x38a7c(id batteryView);                // 伪装电量文本刷新('%d%%',252B)
static void SBHelper_0x38cc8(id folderIconImageView, BOOL flag); // 文件夹图标 crossfade 子视图处理(352B)
static NSInteger SBHelper_0x4d128(NSInteger percent); // 返回原 percent 整数,写 NSString* 会被 ARC retain        // stringWithFormat:@"%ld%%"(116B;多处调用后丢弃返回值)

// ---------- 偏好全局(地址见 main.md §2) ----------
static BOOL sb_allowSelectAll; // allowSelectAll default=NO global=0x75848
static BOOL sb_closeFolderAfterAppLaunch; // closeFolderAfterAppLaunch default=NO global=0x746d4
static BOOL sb_controlCenterPercentEnabled; // controlCenterPercentEnabled default=NO global=0x757cd
static BOOL sb_disableAppLibrary; // disableAppLibrary default=NO global=0x74730
static BOOL sb_disableHomeScreenLongPress; // disableHomeScreenLongPress default=NO global=0x748b8
static BOOL sb_disableLockScreenCamera; // disableLockScreenCamera default=NO global=0x74e60
static BOOL sb_disableLockScreenChargingWake; // disableLockScreenChargingWake default=NO global=0x757c9
static BOOL sb_disableLockScreenLongPress; // disableLockScreenLongPress default=NO global=0x74e80
static BOOL sb_disableLockScreenTodayView; // disableLockScreenTodayView default=NO global=0x74e70
static BOOL sb_disableOpenProtection; // disableOpenProtection default=NO global=0x748c8
static BOOL sb_disableShortcutIsland; // disableShortcutIsland default=NO global=0x757c8
static BOOL sb_disableSwipeUp; // disableSwipeUp default=NO global=0x7584a
static BOOL sb_disableTodayViewEditButton; // disableTodayViewEditButton default=NO global=0x747c8
static BOOL sb_disconnectWiFiBT; // disconnectWiFiBT default=NO global=0x74f30
static BOOL sb_dockReflectionGaussianEnabled; // dockReflectionGaussianEnabled default=NO global=0x746d5
static double sb_dockReflectionGaussianSpacingOffset; // dockReflectionGaussianSpacingOffset default=0 global=0x75830
static BOOL sb_dockReflectionUltraClearEnabled; // dockReflectionUltraClearEnabled default=NO global=0x746d6
static double sb_dockReflectionUltraClearSpacingOffset; // dockReflectionUltraClearSpacingOffset default=0 global=0x75838
static BOOL sb_doubleTapLockScreenWake; // doubleTapLockScreenWake default=NO global=0x757b8
static BOOL sb_doubleTapToLock; // doubleTapToLock default=NO global=0x7445d
static BOOL sb_doubleTapToLockExcludeLockScreen; // doubleTapToLockExcludeLockScreen default=NO global=0x7445f
static BOOL sb_enableFolder4x4; // enableFolder4x4 default=NO global=0x75580
static int sb_fakeBatteryPercent; // fakeBatteryPercent default=0 global=0x746d0
static double sb_folderPreviewIconScale; // folderPreviewIconScale default=0.85 global=0x74268
static BOOL sb_force5GAStatusBar; // force5GAStatusBar default=NO global=0x757cb
static BOOL sb_forceZoomToSystemAperture; // forceZoomToSystemAperture default=NO global=0x74f08
static BOOL sb_gracefulCloseFolder; // gracefulCloseFolder default=NO global=0x75528
static BOOL sb_hideBannerNotificationBadges; // hideBannerNotificationBadges default=NO global=0x74dc8
static BOOL sb_hideForYouTab; // hideForYouTab default=NO global=0x75846
static BOOL sb_hideHomeIconLabelShadow; // hideHomeIconLabelShadow default=NO global=0x757e0
static BOOL sb_hideIconDotLabels; // hideIconDotLabels default=NO global=0x757e1
static BOOL sb_hideLockScreenControlCenterGrabber; // hideLockScreenControlCenterGrabber default=NO global=0x74e90
static BOOL sb_hideLowBatteryAlert; // hideLowBatteryAlert default=NO global=0x756d8
static BOOL sb_hideOneUpScrubber; // hideOneUpScrubber default=NO global=0x75844
static BOOL sb_hideOpenFolderTitle; // hideOpenFolderTitle default=NO global=0x74968
static BOOL sb_hidePeopleAndPlaces; // hidePeopleAndPlaces default=NO global=0x75847
static BOOL sb_hideSearchTab; // hideSearchTab default=NO global=0x75845
static BOOL sb_hideStatusBarBreadcrumb; // hideStatusBarBreadcrumb default=NO global=0x75308
static BOOL sb_hideVPNFlyInAnimation; // hideVPNFlyInAnimation default=NO global=0x752a0
static BOOL sb_hideZoomLevelControl; // hideZoomLevelControl default=NO global=0x7584b
static int sb_iPadFloatingDockContent; // iPadFloatingDockContent default=0 global=0x757b0
static BOOL sb_iPadFloatingDockEnabled; // iPadFloatingDockEnabled default=NO global=0x74f68
static BOOL sb_iPadFloatingDockHideSeparator; // iPadFloatingDockHideSeparator default=NO global=0x757a9
static int sb_iPadFloatingDockIconCount; // iPadFloatingDockIconCount default=4 global=0x741f8
static int sb_iPadFloatingDockRecentCount; // iPadFloatingDockRecentCount default=3 global=0x74200
static BOOL sb_iPadFloatingDockShowInApps; // iPadFloatingDockShowInApps default=NO global=0x757a8
static BOOL sb_iPadFloatingDockShowInSwitcher; // iPadFloatingDockShowInSwitcher default=NO global=0x757a7
static double sb_lockScreenBottomCornerRadius; // lockScreenBottomCornerRadius default=60 global=0x74228
static BOOL sb_lockScreenBottomCornersEnabled; // lockScreenBottomCornersEnabled default=NO global=0x757ce
static BOOL sb_markAlbumsAsNotUserCreated; // markAlbumsAsNotUserCreated default=NO global=0x75842
static BOOL sb_noLockAfterRespring; // noLockAfterRespring default=NO global=0x75170
static BOOL sb_openAppsAsPad; // openAppsAsPad default=NO global=0x74ef8
static BOOL sb_saveIconLayout; // saveIconLayout default=NO global=0x75568
static BOOL sb_screenRecordingDND; // screenRecordingDND default=NO global=0x74720
static BOOL sb_skipDeleteConfirmation; // skipDeleteConfirmation default=NO global=0x75843
static BOOL sb_springBoardRestartAnimation; // springBoardRestartAnimation default=NO global=0x75190
static BOOL sb_touch3DAcceleration; // touch3DAcceleration default=NO global=0x75318
static BOOL sb_twoFingerDoubleTapClearNotifications; // twoFingerDoubleTapClearNotifications default=NO global=0x7445e
static BOOL sb_unlockZoomScale; // unlockZoomScale default=NO global=0x75849

// ---------- 偏好读取(对应 0x36148/0x36564/0x365bc/0x36870/0x368e8/0x17aec) ----------
static NSDictionary *SBLoadPrefsDict(void) { // 原版顺序:CFPreferences->suite->文件四路,jbroot 当前设置文件最后覆盖
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    CFPreferencesAppSynchronize(CFSTR("com.wkk.systembox"));
    CFArrayRef keys = CFPreferencesCopyKeyList(CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (keys) { NSDictionary *d = CFBridgingRelease(CFPreferencesCopyMultiple(keys, CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
        if (d) [dict addEntriesFromDictionary:d]; CFRelease(keys); }
    NSDictionary *suite = [[[NSUserDefaults alloc] initWithSuiteName:@"com.wkk.systembox"] dictionaryRepresentation];
    if ([suite isKindOfClass:[NSDictionary class]]) [dict addEntriesFromDictionary:suite];
    {
        NSString *plistPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
        NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithObject:plistPath];
        NSString *varJbPath = [@"/var/jb" stringByAppendingString:plistPath];
        if (![paths containsObject:varJbPath]) [paths addObject:varJbPath];
        const char *(*jbrootFn)(const char *) =
            (const char *(*)(const char *))dlsym(RTLD_DEFAULT, "jbroot");
        if (jbrootFn) {
            const char *converted = jbrootFn([plistPath fileSystemRepresentation]);
            if (converted) {
                NSString *path = [NSString stringWithUTF8String:converted];
                if (path.length && ![paths containsObject:path]) [paths addObject:path];
            }
        }
        NSString *jbrootPath = SBJBRootPath(plistPath);
        if (jbrootPath.length && ![paths containsObject:jbrootPath]) [paths addObject:jbrootPath];
        for (NSString *path in paths) {
            NSDictionary *fileDict = [NSDictionary dictionaryWithContentsOfFile:path];
            if ([fileDict isKindOfClass:[NSDictionary class]])
                [dict addEntriesFromDictionary:fileDict];
        }
    }
    return dict;
}
static BOOL SBBool(NSDictionary *d, NSString *k) { id v=d[k]; return ([v isKindOfClass:[NSNumber class]]||[v isKindOfClass:[NSString class]]) ? [v boolValue] : NO; } // 类型守卫:损坏 plist 的数组/字典值 boolValue 会抛异常崩 SpringBoard
static NSInteger SBInt(NSDictionary *d, NSString *k, NSInteger def, NSInteger mn, NSInteger mx) { // 0x365bc
    id v = d[k]; NSInteger r = def;
    if ([v isKindOfClass:[NSString class]]) { NSScanner *s = [NSScanner scannerWithString:[v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
        NSInteger parsed; if ([s scanInteger:&parsed] && [s isAtEnd]) r = parsed; }
    else if ([v isKindOfClass:[NSNumber class]]) r = [v integerValue];
    return MAX(mn, MIN(mx, r)); }
static double SBDouble(NSDictionary *d, NSString *k, double def) { // 0x36870
    id v = d[k];
    if (![v isKindOfClass:[NSNumber class]] && ![v isKindOfClass:[NSString class]]) return def;
    double r = [v doubleValue];
    return isfinite(r) ? r : def; }
static void SBLoadPrefs(void) {
    NSDictionary *d = SBLoadPrefsDict();
    sb_allowSelectAll = SBBool(d, @"allowSelectAll");
    sb_closeFolderAfterAppLaunch = SBBool(d, @"closeFolderAfterAppLaunch");
    sb_controlCenterPercentEnabled = SBBool(d, @"controlCenterPercentEnabled");
    sb_disableAppLibrary = SBBool(d, @"disableAppLibrary");
    sb_disableHomeScreenLongPress = SBBool(d, @"disableHomeScreenLongPress");
    sb_disableLockScreenCamera = SBBool(d, @"disableLockScreenCamera");
    sb_disableLockScreenChargingWake = SBBool(d, @"disableLockScreenChargingWake");
    sb_disableLockScreenLongPress = SBBool(d, @"disableLockScreenLongPress");
    sb_disableLockScreenTodayView = SBBool(d, @"disableLockScreenTodayView");
    sb_disableOpenProtection = SBBool(d, @"disableOpenProtection");
    sb_disableShortcutIsland = SBBool(d, @"disableShortcutIsland");
    sb_disableSwipeUp = SBBool(d, @"disableSwipeUp");
    sb_disableTodayViewEditButton = SBBool(d, @"disableTodayViewEditButton");
    sb_disconnectWiFiBT = SBBool(d, @"disconnectWiFiBT");
    sb_dockReflectionGaussianEnabled = SBBool(d, @"dockReflectionGaussianEnabled");
    sb_dockReflectionGaussianSpacingOffset = MAX(-100, MIN(100, SBDouble(d, @"dockReflectionGaussianSpacingOffset", 0)));
    sb_dockReflectionUltraClearEnabled = SBBool(d, @"dockReflectionUltraClearEnabled") && !sb_dockReflectionGaussianEnabled; // 存量双开归一化,只留高斯
    sb_dockReflectionUltraClearSpacingOffset = MAX(-100, MIN(100, SBDouble(d, @"dockReflectionUltraClearSpacingOffset", 0)));
    sb_doubleTapLockScreenWake = SBBool(d, @"doubleTapLockScreenWake");
    sb_doubleTapToLock = SBBool(d, @"doubleTapToLock");
    sb_doubleTapToLockExcludeLockScreen = SBBool(d, @"doubleTapToLockExcludeLockScreen");
    sb_enableFolder4x4 = SBBool(d, @"enableFolder4x4");
    sb_fakeBatteryPercent = (int)SBInt(d, @"fakeBatteryPercent", 0, 0, 100);
    sb_folderPreviewIconScale = MAX(0.6, MIN(1.0, SBDouble(d, @"folderPreviewIconScale", 0.85)));
    sb_force5GAStatusBar = SBBool(d, @"force5GAStatusBar"); // iOS 16.5 状态栏同样走 G173/G174,放开原 iOS17 gate
    sb_forceZoomToSystemAperture = SBBool(d, @"forceZoomToSystemAperture");
    sb_gracefulCloseFolder = SBBool(d, @"gracefulCloseFolder");
    sb_hideBannerNotificationBadges = SBBool(d, @"hideBannerNotificationBadges");
    sb_hideForYouTab = SBBool(d, @"hideForYouTab");
    sb_hideHomeIconLabelShadow = SBBool(d, @"hideHomeIconLabelShadow");
    sb_hideIconDotLabels = SBBool(d, @"hideIconDotLabels");
    sb_hideLockScreenControlCenterGrabber = SBBool(d, @"hideLockScreenControlCenterGrabber");
    sb_hideLowBatteryAlert = SBBool(d, @"hideLowBatteryAlert");
    sb_hideOneUpScrubber = SBBool(d, @"hideOneUpScrubber");
    sb_hideOpenFolderTitle = SBBool(d, @"hideOpenFolderTitle");
    sb_hidePeopleAndPlaces = SBBool(d, @"hidePeopleAndPlaces");
    sb_hideSearchTab = SBBool(d, @"hideSearchTab");
    sb_hideStatusBarBreadcrumb = SBBool(d, @"hideStatusBarBreadcrumb");
    sb_hideVPNFlyInAnimation = SBBool(d, @"hideVPNFlyInAnimation");
    sb_hideZoomLevelControl = SBBool(d, @"hideZoomLevelControl");
    { NSInteger c = SBInt(d, @"iPadFloatingDockContent", 0, INT_MIN, INT_MAX); sb_iPadFloatingDockContent = (c >= 0 && c <= 3) ? (int)c : 0; }
    sb_iPadFloatingDockEnabled = SBBool(d, @"iPadFloatingDockEnabled");
    sb_iPadFloatingDockHideSeparator = SBBool(d, @"iPadFloatingDockHideSeparator");
    sb_iPadFloatingDockIconCount = (int)SBInt(d, @"iPadFloatingDockIconCount", 4, 1, 10);
    sb_iPadFloatingDockRecentCount = (int)SBInt(d, @"iPadFloatingDockRecentCount", 3, 1, 10);
    sb_iPadFloatingDockShowInApps = SBBool(d, @"iPadFloatingDockShowInApps");
    sb_iPadFloatingDockShowInSwitcher = SBBool(d, @"iPadFloatingDockShowInSwitcher");
    sb_lockScreenBottomCornerRadius = MAX(0, MIN(200, SBDouble(d, @"lockScreenBottomCornerRadius", 60)));
    sb_lockScreenBottomCornersEnabled = SBBool(d, @"lockScreenBottomCornersEnabled");
    sb_markAlbumsAsNotUserCreated = SBBool(d, @"markAlbumsAsNotUserCreated");
    sb_noLockAfterRespring = SBBool(d, @"noLockAfterRespring");
    sb_openAppsAsPad = SBBool(d, @"openAppsAsPad");
    sb_saveIconLayout = SBBool(d, @"saveIconLayout");
    sb_screenRecordingDND = SBBool(d, @"screenRecordingDND");
    sb_skipDeleteConfirmation = SBBool(d, @"skipDeleteConfirmation");
    sb_springBoardRestartAnimation = SBBool(d, @"springBoardRestartAnimation");
    sb_touch3DAcceleration = SBBool(d, @"touch3DAcceleration");
    sb_twoFingerDoubleTapClearNotifications = SBBool(d, @"twoFingerDoubleTapClearNotifications");
    sb_unlockZoomScale = SBBool(d, @"unlockZoomScale");
}

// ---------- 内部 helper 本体（子任务B 补全）----------
// 置信度标注：精确=反汇编控制流/常量/selector 唯一确定；近似=主干确证、个别
// selector/常量/字符串按报告§6.2 概要与调用点推定；近似(低)=仅结构级重构。
// 原型见文件头（172 条，含 14 组同地址重复声明，本节以转发包装展开）。
#import <objc/message.h>
#import <dlfcn.h>

// 本节内部工具（非原二进制 helper，不计入 helper 总数）
static id SBXMsg(id obj, SEL sel) {
    return (obj && sel && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static void SBXMsgVoid(id obj, SEL sel) { // void 方法专用:按 id 接收返回值会被 ARC retain 未定义 x0
    if (obj && sel && [obj respondsToSelector:sel])
        ((void (*)(id, SEL))objc_msgSend)(obj, sel);
}
static BOOL SBXMsgBool(id obj, SEL sel) {
    return (obj && sel && [obj respondsToSelector:sel])
        ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}
static id SBXMsgId(id obj, SEL sel, id arg) {
    return (obj && sel && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL, id))objc_msgSend)(obj, sel, arg) : nil;
}
static void SBXMsgVoidId(id obj, SEL sel, id arg) {
    if (obj && sel && [obj respondsToSelector:sel])
        ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, arg);
}
static void SBXMsgVoidBool(id obj, SEL sel, BOOL arg) {
    if (obj && sel && [obj respondsToSelector:sel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, sel, arg);
}
static Class SBXCls(NSString *name) { return NSClassFromString(name); }
static BOOL SBXIsKind(id obj, NSString *name) {
    Class cls = SBXCls(name);
    return obj && cls && [obj isKindOfClass:cls];
}
static BOOL SBXClassNameContains(id obj, NSString *needle) {
    if (!obj || ![needle length]) return NO;
    return [NSStringFromClass([obj class]) containsString:needle];
}
static id SBXFirstSubviewOfClassName(UIView *view, NSString *name, BOOL recursive) {
    if (![view isKindOfClass:[UIView class]]) return nil;
    for (UIView *sub in [view subviews]) {
        if (SBXClassNameContains(sub, name)) return sub;
        if (recursive) { id hit = SBXFirstSubviewOfClassName(sub, name, YES); if (hit) return hit; }
    }
    return nil;
}
static void SBXWalkSubviews(UIView *view, void (^block)(UIView *sub)) {
    if (![view isKindOfClass:[UIView class]] || !block) return;
    for (UIView *sub in [view subviews]) { block(sub); SBXWalkSubviews(sub, block); }
}
static NSString *SBXStringValue(id value) {
    return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
}
// 关联对象 key（原为静态地址；此处以静态变量地址代之，语义等价）
static char sbxKeyDockReflection, sbxKeyDockReflectionGen;
static char sbxKeyGestureTarget, sbxKeySliderPercentLabel;
// hook 层已引用但文件头未声明的 key（补声明，不改 hook 逻辑）

// ---- extern 引用定义（原 __const/__data 占位）----
// SBXConst_*(__const 0x5b150..0x5b198):真值从原包 arm64e slice 读回(见文件头来源注)。
const double SBXConst_5b160 = 0.36;  // 0x5b160 双击判定间隔
const double SBXConst_5b168 = 0.8;   // 0x5b168 按下缩放
const double SBXConst_5b190 = 500.0; // 0x5b190 弹簧 stiffness
const double SBXConst_5b198 = 35.0;  // 0x5b198 弹簧 damping
// block 字面量（0x68d50/0x68d70/0x68de0/0x68dc0）：invoke 本体未展开，
 // 此处给空块占位避免链接缺失，近似(低)；真实行为见对应 hook 注释。
dispatch_block_t SBXLaunchDelayedBlock_68d50 = ^{};
// selector/class 名未解出者：置 NULL/nil，调用点均有 respondsToSelector 守卫。
SEL SBXSel_72008 = NULL, SBXSel_72768 = NULL;

// SBIsDNDActive 0x3cd54(240B)：近似。经 DND 状态服务/UIApplication 私有
// 接口判断专注模式是否激活（报告 selector 仅 sharedApplication 可见）。
BOOL SBIsDNDActive(void) {
    dlopen("/System/Library/PrivateFrameworks/DoNotDisturb.framework/DoNotDisturb", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/DoNotDisturbKit.framework/DoNotDisturbKit", RTLD_LAZY);
    Class stateCls = SBXCls(@"DNDStateService");
    id service = SBXMsg(stateCls, NSSelectorFromString(@"sharedService"));
    id state = SBXMsg(service, NSSelectorFromString(@"currentState"));
    if (state) {
        if ([state respondsToSelector:NSSelectorFromString(@"isActive")])
            return SBXMsgBool(state, NSSelectorFromString(@"isActive"));
        return SBXMsg(state, NSSelectorFromString(@"activeModeIdentifier")) != nil;
    }
    id app = [UIApplication sharedApplication];
    if ([app respondsToSelector:NSSelectorFromString(@"isDoNotDisturbEnabled")])
        return SBXMsgBool(app, NSSelectorFromString(@"isDoNotDisturbEnabled"));
    return NO;
}

// SBGetDNDAssertionService 0x3ced4(136B)：近似。dlopen DoNotDisturb 后
// [DNDModeAssertionService serviceForClientIdentifier:]（报告 selector 确证）。
id SBGetDNDAssertionService(void) {
    dlopen("/System/Library/PrivateFrameworks/DoNotDisturb.framework/DoNotDisturb",
           RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/DoNotDisturbKit.framework/DoNotDisturbKit",
           RTLD_LAZY);
    Class cls = SBXCls(@"DNDModeAssertionService");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"serviceForClientIdentifier:");
    if ([cls respondsToSelector:sel])
        return SBXMsgId(cls, sel, @"com.wkk.systembox");
    return SBXMsg(cls, NSSelectorFromString(@"sharedService"));
}

// SBValueForIvar 0x3ce44(144B)：精确——class_getInstanceVariable+object_getIvar。
id SBValueForIvar(id object, const char *ivarName) {
    if (!object || !ivarName) return nil;
    Ivar ivar = class_getInstanceVariable([object class], ivarName);
    if (!ivar) return nil;
    const char *enc = ivar_getTypeEncoding(ivar);
    if (!enc || (enc[0] != '@' && enc[0] != '#')) return nil; // 标量 ivar 不能当对象 retain
    return object_getIvar(object, ivar);
}
id SBXIvarValue_3ce44(id obj, const char *ivarName) { // 同址转发
    return SBValueForIvar(obj, ivarName);
}

// SBSafePerformSelector 0x327e0(140B)：精确——respondsToSelector 守卫后 msgSend。
id SBSafePerformSelector(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}
id SBXSafeMsgSend_327e0(id obj, SEL sel) { // 同址转发
    return SBSafePerformSelector(obj, sel);
}

// ---- 打开保护（openprotection.plist: key -> BOOL）----
static NSString *SBXOpenProtectionPlistPath(void) {
    return @"/var/mobile/Library/Preferences/com.wkk.systembox.openprotection.plist";
}
static NSMutableDictionary *SBXOpenProtectionDict(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:
                          SBXOpenProtectionPlistPath()];
    return dict ? [dict mutableCopy] : [NSMutableDictionary dictionary];
}
static NSString *SBXBundleIDOfIcon(id icon) {
    for (NSString *selName in @[@"applicationBundleIdentifier",
                                @"bundleIdentifier", @"applicationIdentifier"]) {
        NSString *value = SBXStringValue(SBXMsg(icon, NSSelectorFromString(selName)));
        if (value) return value;
    }
    id app = SBXMsg(icon, NSSelectorFromString(@"application"));
    for (NSString *selName in @[@"bundleIdentifier", @"applicationIdentifier"]) {
        NSString *value = SBXStringValue(SBXMsg(app, NSSelectorFromString(selName)));
        if (value) return value;
    }
    return nil;
}
static id SBXIconOfIconView(id iconView) {
    return SBXMsg(iconView, @selector(icon)) ?:
           SBValueForIvar(iconView, "_icon");
}

// SBOpenProtectionKeyForFolderIcon 0x3d868(372B)：近似。
// 文件夹 key = @"folder_" + displayName（字符串 folder_ 确证）。
NSString *SBOpenProtectionKeyForFolderIcon(id folderIcon) {
    if (!folderIcon) return nil;
    NSString *name = SBXStringValue(
        SBXMsg(folderIcon, NSSelectorFromString(@"displayName")));
    if (!name) name = SBXStringValue(
        SBXMsg(folderIcon, NSSelectorFromString(@"folderName")));
    if (!name) return nil;
    return [@"folder_" stringByAppendingString:name];
}

// SBOpenProtectionKeyForIconView 0x3d458(592B)：近似。
// 普通图标 key=bundleID；文件夹图标走 folder_ 前缀；无 bundleID 时用显示名。
NSString *SBOpenProtectionKeyForIconView(id iconView) {
    if (!iconView) return nil;
    id icon = SBXIconOfIconView(iconView);
    if (SBXMsgBool(icon, NSSelectorFromString(@"isFolderIcon")) ||
        SBXClassNameContains(icon, @"SBFolderIcon")) {
        NSString *folderKey = SBOpenProtectionKeyForFolderIcon(icon);
        if (folderKey) return folderKey;
    }
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    if (bundleID) return bundleID;
    bundleID = SBXStringValue(SBXMsg(iconView,
        NSSelectorFromString(@"applicationBundleIdentifierForShortcuts")));
    if (bundleID) return bundleID;
    NSString *name = SBXStringValue(
        SBXMsg(icon, NSSelectorFromString(@"displayName")));
    return name;
}

// SBIsOpenProtectionEnabledForKey 0x3d784(228B)：近似（selector 确证）。
BOOL SBIsOpenProtectionEnabledForKey(NSString *key) {
    if (!sb_disableOpenProtection || ![key length]) return NO;
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:
                          SBXOpenProtectionPlistPath()];
    id v = dict[key];
    return ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]]) ? [v boolValue] : NO;
}

// SBIsApplicationOpenProtected 0x3e2bc(228B)：近似。
BOOL SBIsApplicationOpenProtected(id application) {
    if (!sb_disableOpenProtection || !application) return NO;
    NSString *bundleID = nil;
    for (NSString *selName in @[@"bundleIdentifier", @"applicationIdentifier",
                                @"bundleID"]) {
        bundleID = SBXStringValue(SBXMsg(application, NSSelectorFromString(selName)));
        if (bundleID) break;
    }
    return SBIsOpenProtectionEnabledForKey(bundleID);
}

// SBOpenProtectionHaptic 0x3e254(104B)：精确——UIImpactFeedbackGenerator
// initWithStyle:2(Medium)/prepare/impactOccurred（反汇编 w2=2 确证）。
void SBOpenProtectionHaptic(void) {
    UIImpactFeedbackGenerator *generator =
        [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleMedium];
    [generator prepare];
    [generator impactOccurred];
}

static BOOL SBXIsOpenProtectionItem(id item) {
    NSString *type = SBXStringValue(SBXMsg(item, @selector(type)));
    return [type isEqualToString:@"com.wkk.systembox.openprotection.toggle"];
}

// SBOpenProtectionShortcutItems 0x3d198(704B)：近似。
// 去掉已有的本插件条目后，按当前保护态追加一条开关条目
// （type=com.wkk.systembox.openprotection.toggle，字符串确证；标题近似）。
NSArray *SBOpenProtectionShortcutItems(NSArray *items, id iconView) {
    if (!sb_disableOpenProtection) return items;
    NSString *key = SBOpenProtectionKeyForIconView(iconView);
    if (![key length]) return items;
    NSMutableArray *result = items ? [items mutableCopy] : [NSMutableArray array];
    for (id item in [result copy]) {
        if (SBXIsOpenProtectionItem(item)) [result removeObject:item];
    }
    Class itemCls = SBXCls(@"SBSApplicationShortcutItem");
    if (!itemCls) return result;
    id item = [[itemCls alloc] init];
    SBXMsgVoidId(item, @selector(setType:),
                 @"com.wkk.systembox.openprotection.toggle");
    BOOL enabled = SBIsOpenProtectionEnabledForKey(key);
    SBXMsgVoidId(item, @selector(setLocalizedTitle:),
                 enabled ? @"关闭打开保护" : @"开启打开保护");
    [result addObject:item];
    return [result copy];
}

// SBHandleOpenProtectionShortcutItem 0x3dd4c(1288B)：近似。
// 命中本插件条目时翻转 plist 中该 key 并写回，返回 YES 表示已处理。
BOOL SBHandleOpenProtectionShortcutItem(id item, id iconView) {
    if (!SBXIsOpenProtectionItem(item)) return NO;
    NSString *key = SBOpenProtectionKeyForIconView(iconView);
    if (![key length]) return YES;
    NSMutableDictionary *dict = SBXOpenProtectionDict();
    id cur = dict[key];
    BOOL enabled = ([cur isKindOfClass:[NSNumber class]] || [cur isKindOfClass:[NSString class]]) ? [cur boolValue] : NO;
    dict[key] = @(!enabled);
    [dict writeToFile:SBXOpenProtectionPlistPath() atomically:YES];
    SBOpenProtectionHaptic();
    return YES;
}

// ---- 文件夹/Dock 倒影 ----
// SBHideFolderTitleTextField 0x3e538(168B)：近似（selector 确证）。
// hideOpenFolderTitle 开时禁止编辑并隐藏编辑 UI。
void SBHideFolderTitleTextField(id textField) {
    if (!textField) return;
    BOOL hide = sb_hideOpenFolderTitle;
    SBXMsgVoidBool(textField, NSSelectorFromString(@"setAllowsEditing:"), !hide);
    SEL sel = NSSelectorFromString(@"setShowsEditUI:animated:");
    if ([textField respondsToSelector:sel])
        ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(textField, sel, !hide, NO);
    if ([textField isKindOfClass:[UIView class]]) {
        [(UIView *)textField setHidden:hide];
        [(UIView *)textField setAlpha:hide ? 0 : 1];
        [(UIView *)textField setNeedsLayout];
    }
}

// SBIsWidgetIcon 0x3f0f8(196B)：近似（类名 SBWidgetIcon 确证）。
BOOL SBIsWidgetIcon(id icon) {
    if (!icon) return NO;
    if (SBXIsKind(icon, @"SBWidgetIcon")) return YES;
    return SBXClassNameContains(icon, @"WidgetIcon");
}

// SBIconLocationForIconView 0x3f1bc(372B)：近似。
// 原返回位置枚举包装(numberWithInteger:)；此处原型为 NSString*，
// 返回 SBIconLocation* 字符串（与 0x4a974 等判定 helper 的输入一致）。
NSString *SBIconLocationForIconView(id iconView) {
    if (!iconView) return nil;
    for (NSString *selName in @[@"location", @"iconLocation"]) {
        id value = SBXMsg(iconView, NSSelectorFromString(selName));
        NSString *string = SBXStringValue(value);
        if (string) return string;
        if ([value isKindOfClass:[NSNumber class]]) {
            switch ([value integerValue]) {
                case 1: return @"SBIconLocationRoot";
                case 2: return @"SBIconLocationDock";
                case 3: return @"SBIconLocationFloatingDock";
                case 4: return @"SBIconLocationFolder";
                default: break;
            }
        }
    }
    // 按祖先视图类名推断
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    for (UIView *ancestor = [view superview]; ancestor;
         ancestor = [ancestor superview]) {
        NSString *name = NSStringFromClass([ancestor class]);
        if ([name containsString:@"FloatingDock"]) return @"SBIconLocationFloatingDock";
        if ([name containsString:@"Dock"]) return @"SBIconLocationDock";
        if ([name containsString:@"Folder"]) return @"SBIconLocationFolder";
        if ([name containsString:@"RootFolder"] ||
            [name containsString:@"HomeScreen"]) return @"SBIconLocationRoot";
    }
    return nil;
}
static id SBHelper_0x3f1bc(id iconView) { // 同址转发
    // 报告记 numberWithInteger:，但 hook 层把返回值当 location 字符串
    // 传给 SBHelper_0x4a974(containsString:)，故此处返回字符串以自洽。
    return SBIconLocationForIconView(iconView);
}

// SBIsRootLocation 0x4a974(124B)：近似（containsString: 确证）。
BOOL SBIsRootLocation(NSString *location) {
    return [location isKindOfClass:[NSString class]] &&
           [location containsString:@"SBIconLocationRoot"];
}
static BOOL SBHelper_0x4a974(id location) { // 同址转发
    return SBIsRootLocation(SBXStringValue(location));
}
// SBIsFolderLocation 0x4cdf0(124B)：近似。原型入参为 location 字符串；
// SBHelper 版入参为 iconView（先取 location 再 isEqualToString:）。
BOOL SBIsFolderLocation(NSString *location) {
    return [location isKindOfClass:[NSString class]] &&
           [location isEqualToString:@"SBIconLocationFolder"];
}
static BOOL SBHelper_0x4cdf0(id iconView) { // 同址转发
    return SBIsFolderLocation(SBIconLocationForIconView(iconView));
}
// SBIsHomeOrFolderLocation 0x3f330(212B)：近似。
BOOL SBIsHomeOrFolderLocation(NSString *location) {
    if (![location isKindOfClass:[NSString class]]) return NO;
    return [location containsString:@"SBIconLocationRoot"] ||
           [location isEqualToString:@"SBIconLocationFolder"];
}
static BOOL SBHelper_0x3f330(id location) { // 同址转发
    if ([location isKindOfClass:[NSNumber class]]) {
        NSInteger value = [location integerValue];
        return value == 1 || value == 4;
    }
    return SBIsHomeOrFolderLocation(SBXStringValue(location));
}

// SBIsFolderIconView 0x4cd0c(228B)：近似（isFolderIcon/icon 确证）。
BOOL SBIsFolderIconView(id iconView) {
    if (!iconView) return NO;
    if (SBXMsgBool(iconView, NSSelectorFromString(@"isFolderIcon"))) return YES;
    id icon = SBXIconOfIconView(iconView);
    if (SBXMsgBool(icon, NSSelectorFromString(@"isFolderIcon"))) return YES;
    return SBXClassNameContains(icon, @"SBFolderIcon");
}
static BOOL SBHelper_0x4cd0c(id iconView) { return SBIsFolderIconView(iconView); }

// SBIsDockIconView 0x35d30(436B)：近似（祖先类名含 Dock 确证）。
BOOL SBIsDockIconView(id iconView) {
    NSString *location = SBIconLocationForIconView(iconView);
    if ([location containsString:@"Dock"]) return YES;
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    for (UIView *ancestor = [view superview]; ancestor;
         ancestor = [ancestor superview]) {
        NSString *name = NSStringFromClass([ancestor class]);
        if ([name containsString:@"SBDockIconListView"] ||
            [name containsString:@"DockIconListView"] ||
            [name containsString:@"DockView"]) return YES;
    }
    return NO;
}

// SBIsFloatingDockLocation 0x4cbb0(348B)：近似。
BOOL SBIsFloatingDockLocation(id iconView, NSString *location) {
    NSString *loc = SBXStringValue(location) ?: SBIconLocationForIconView(iconView);
    if ([loc containsString:@"FloatingDock"]) return YES;
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    for (UIView *ancestor = [view superview]; ancestor;
         ancestor = [ancestor superview]) {
        if ([NSStringFromClass([ancestor class]) containsString:@"FloatingDock"])
            return YES;
    }
    return NO;
}
static BOOL SBHelper_0x4cbb0(id iconView) { // 同址转发
    return SBIsFloatingDockLocation(iconView, nil);
}

// SBFindIconAccessoryView 0x4c998(536B)：近似。
// 在子视图中找图标附件视图（角标/附件类名或协议匹配）。
id SBFindIconAccessoryView(id iconView) {
    if (![iconView isKindOfClass:[UIView class]]) return nil;
    __block id found = nil;
    SBXWalkSubviews(iconView, ^(UIView *sub) {
        if (found) return;
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"Accessory"] ||
            [name containsString:@"BadgeView"]) found = sub;
    });
    return found;
}

// ---- Dock 倒影 ----
static UIImageView *SBXDockReflectionViewOf(id iconView) {
    id view = objc_getAssociatedObject(iconView, &sbxKeyDockReflection);
    return [view isKindOfClass:[UIImageView class]] ? view : nil;
}
static NSUInteger SBXDockReflectionGeneration(id iconView) {
    return [objc_getAssociatedObject(iconView, &sbxKeyDockReflectionGen)
            unsignedIntegerValue];
}
static void SBXBumpDockReflectionGeneration(id iconView) {
    objc_setAssociatedObject(iconView, &sbxKeyDockReflectionGen,
        @(SBXDockReflectionGeneration(iconView) + 1),
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL SBXDockReflectionEnabled(void) {
    return sb_dockReflectionGaussianEnabled ||
           sb_dockReflectionUltraClearEnabled;
}
static double SBXDockReflectionSpacing(void) {
    return sb_dockReflectionUltraClearEnabled
        ? sb_dockReflectionUltraClearSpacingOffset
        : sb_dockReflectionGaussianSpacingOffset;
}

// SBOwningIconView 0x4097c(208B)：近似。沿 superview 找 SBIconView。
id SBOwningIconView(id iconImageView) {
    if (!iconImageView) return nil;
    if (SBXClassNameContains(iconImageView, @"SBIconView") &&
        !SBXClassNameContains(iconImageView, @"ImageView")) return iconImageView;
    UIView *view = [iconImageView isKindOfClass:[UIView class]]
        ? iconImageView : nil;
    for (UIView *ancestor = [view superview]; ancestor;
         ancestor = [ancestor superview]) {
        if (SBXClassNameContains(ancestor, @"SBIconView")) return ancestor;
    }
    return nil;
}

static id SBXDockIconImageView(id iconView) { // SBIconView 无 iconImageView 属性,只有 _iconImageView
    id v = SBXMsg(iconView, NSSelectorFromString(@"_iconImageView"));
    return v ?: SBXMsg(iconView, NSSelectorFromString(@"iconImageView"));
}
static UIImage *SBXDockIconImage(id imageView) { // SBIconImageView 无 image 属性
    for (NSString *name in @[@"squareContentsImage", @"displayedImage", @"image"]) {
        id img = SBXMsg(imageView, NSSelectorFromString(name));
        if ([img isKindOfClass:[UIImage class]]) return img;
    }
    id contents = [imageView isKindOfClass:[UIView class]] ? [[imageView layer] contents] : nil;
    if ([contents isKindOfClass:[UIImage class]]) return contents;
    if (contents && CFGetTypeID((__bridge CFTypeRef)contents) == CGImageGetTypeID())
        return [UIImage imageWithCGImage:(CGImageRef)contents];
    return nil;
}
// SBIconViewNeedsDockReflection 0x4027c(416B)：近似。
BOOL SBIconViewNeedsDockReflection(id iconView) {
    if (!SBXDockReflectionEnabled() || !iconView) return NO;
    if (!SBIsDockIconView(iconView)) return NO;
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    if (!view || [view isHidden] || [view alpha] <= 0.01) return NO;
    id imageView = SBXDockIconImageView(iconView);
    UIImage *image = SBXDockIconImage(imageView);
    return image != nil;
}

// SBEnsureDockReflectionView 0x3fa28(732B)：近似。
id SBEnsureDockReflectionView(id iconView, const void *key) {
    if (![iconView isKindOfClass:[UIView class]]) return nil;
    const void *assocKey = key ?: &sbxKeyDockReflection;
    id existing = objc_getAssociatedObject(iconView, assocKey);
    if ([existing isKindOfClass:[UIImageView class]]) {
        if ([existing superview] != iconView) [(UIView *)iconView addSubview:existing]; // 被 Remove 移出层级后要重新挂回,否则关再开永久不显示
        return existing;
    }
    UIImageView *reflection = [[UIImageView alloc] initWithFrame:CGRectZero];
    [reflection setContentMode:UIViewContentModeScaleAspectFit];
    [reflection setUserInteractionEnabled:NO];
    [reflection setHidden:YES];
    [reflection setTintColor:[UIColor whiteColor]];
    [[reflection layer] setMasksToBounds:YES];
    // 倒影为上下翻转
    [reflection setTransform:CGAffineTransformMakeScale(1, -1)];
    [(UIView *)iconView addSubview:reflection];
    objc_setAssociatedObject(iconView, assocKey, reflection,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (assocKey != &sbxKeyDockReflection)
        objc_setAssociatedObject(iconView, &sbxKeyDockReflection, reflection,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return reflection;
}

// SBLayoutDockReflection 0x3fd04(1400B)：近似。
void SBLayoutDockReflection(id reflectionView, id iconView, id imageView,
                            UIImage *image, BOOL enabled, double spacingOffset) {
    if (![reflectionView isKindOfClass:[UIView class]]) return;
    UIView *reflection = reflectionView;
    if (!enabled || !image) {
        [reflection setHidden:YES];
        return;
    }
    if ([reflection isKindOfClass:[UIImageView class]])
        [(UIImageView *)reflection setImage:image];
    CGRect iconFrame = [imageView isKindOfClass:[UIView class]]
        ? [(UIView *)imageView frame]
        : ([iconView isKindOfClass:[UIView class]]
               ? [(UIView *)iconView bounds] : CGRectZero);
    CGRect frame = CGRectMake(iconFrame.origin.x,
                              CGRectGetMaxY(iconFrame) + spacingOffset,
                              iconFrame.size.width, iconFrame.size.height);
    [reflection setFrame:frame];
    [reflection setBounds:CGRectMake(0, 0, frame.size.width, frame.size.height)];
    CALayer *layer = [reflection layer];
    [layer setCornerRadius:frame.size.width * 0.2237];
    [layer setCornerCurve:kCACornerCurveContinuous];
    [layer setMasksToBounds:YES];
    // 渐隐遮罩
    CAGradientLayer *mask = [CAGradientLayer layer];
    mask.frame = [reflection bounds];
    mask.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.35].CGColor,
                    (id)[UIColor clearColor].CGColor];
    mask.startPoint = CGPointMake(0.5, 0);
    mask.endPoint = CGPointMake(0.5, 1);
    [layer setMask:mask];
    [reflection setHidden:NO];
    [reflection setAlpha:1];
}

// SBRemoveDockReflection 0x3f958(208B)：近似。
void SBRemoveDockReflection(id iconView) {
    if (!iconView) return;
    const void *keys[3] = {kSBDockReflectionGaussianKey, kSBDockReflectionUltraClearKey, &sbxKeyDockReflection};
    for (int i = 0; i < 3; i++) { const void *key = keys[i];
        UIImageView *reflection = objc_getAssociatedObject(iconView, key);
        [reflection setHidden:YES];
        [reflection removeFromSuperview];
        objc_setAssociatedObject(iconView, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// SBInvalidateDockReflection 0x40740(216B)：近似。递增代次使待执行更新失效。
void SBInvalidateDockReflection(id iconView) {
    if (!iconView) return;
    SBXBumpDockReflectionGeneration(iconView);
    [objc_getAssociatedObject(iconView, kSBDockReflectionGaussianKey) setHidden:YES];
    [objc_getAssociatedObject(iconView, kSBDockReflectionUltraClearKey) setHidden:YES];
    [SBXDockReflectionViewOf(iconView) setHidden:YES];
}

// SBClearDockReflection 0x40818(356B)：近似。
void SBClearDockReflection(id iconView) {
    if (!iconView) return;
    SBXBumpDockReflectionGeneration(iconView);
    for (id reflection in @[objc_getAssociatedObject(iconView, kSBDockReflectionGaussianKey) ?: [NSNull null],
                            objc_getAssociatedObject(iconView, kSBDockReflectionUltraClearKey) ?: [NSNull null],
                            SBXDockReflectionViewOf(iconView) ?: [NSNull null]]) {
        if ([reflection isKindOfClass:[UIImageView class]]) {
            [reflection setImage:nil];
            [reflection setHidden:YES];
        }
    }
}

// SBScheduleDockReflectionUpdate 0x4041c(516B)：近似。
// 代次校验的异步更新：下一 runloop 若代次未变且仍需要倒影则布局。
void SBScheduleDockReflectionUpdate(id iconView) {
    if (!iconView || !SBXDockReflectionEnabled()) return;
    NSUInteger generation = SBXDockReflectionGeneration(iconView) + 1;
    objc_setAssociatedObject(iconView, &sbxKeyDockReflectionGen, @(generation),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak id weakIconView = iconView;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongIconView = weakIconView;
        if (!strongIconView) return;
        if (SBXDockReflectionGeneration(strongIconView) != generation) return;
        if (!SBIconViewNeedsDockReflection(strongIconView)) {
            [SBXDockReflectionViewOf(strongIconView) setHidden:YES];
            return;
        }
        id reflection = SBEnsureDockReflectionView(strongIconView, NULL);
        id imageView = SBXDockIconImageView(strongIconView);
        UIImage *image = SBXDockIconImage(imageView);
        if (sb_dockReflectionGaussianEnabled && image &&
            [image respondsToSelector:
                NSSelectorFromString(@"systemBox_dockReflectionGaussianBlurImage")]) {
            image = SBXMsg(image, NSSelectorFromString(
                @"systemBox_dockReflectionGaussianBlurImage")) ?: image;
        }
        SBLayoutDockReflection(reflection, strongIconView, imageView, image,
                               YES, SBXDockReflectionSpacing());
    });
}

// SBXHideView_3e4c4(116B)：精确（selector 确证）。
void SBXHideView_3e4c4(UIView *view) {
    if (![view isKindOfClass:[UIView class]]) return;
    [view setHidden:YES];
    [view setAlpha:0];
    [view setUserInteractionEnabled:NO];
}
static void SBHelper_0x3e4c4(UIView *v) { SBXHideView_3e4c4(v); } // 同址转发

// ---- 锁屏/主屏手势安装与移除 ----
// Install* (0x37294,124B)：精确结构——
// 对应开关开且 target 全局为空、且未调度过时，置调度标志并
// dispatch_after(1.0s, main, block) 延迟安装（反汇编 0x3b9aca00ns 确证）。
static BOOL sbxDoubleTapLockScheduled;
static id sbxDoubleTapLockTarget;
void SBXInstallDoubleTapLock_37294(void) {
    if (!sb_doubleTapToLock || sbx_doubleTapLockGesture_743a8) return;
    if (sbxDoubleTapLockScheduled) return;
    sbxDoubleTapLockScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        sbxDoubleTapLockScheduled = NO; // 允许失败后重试,不能永久失效
        if (!sbx_springBoardLaunched_75862) { SBXInstallDoubleTapLock_37294(); return; }
        SBXRefreshIconControllerGestures_37920();
    });
}
// SBXRefreshIconControllerGestures_37920(424B)：近似。
// 主线程外转主线程；找到 SBIconController 后刷新其手势（performSelector 确证）。
void SBXRefreshIconControllerGestures_37920(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SBXRefreshIconControllerGestures_37920();
        });
        return;
    }
    Class cls = SBXCls(@"SBIconController");
    id controller = SBXMsg(cls, NSSelectorFromString(@"sharedInstance"));
    if (!controller) return;
    // SBIconController 是 NSObject 无 view;原版链:sharedInstance.iconManager.rootFolderController.view
    id iconManager = SBXMsg(controller, NSSelectorFromString(@"iconManager"));
    id rootFolderController = SBXMsg(iconManager, NSSelectorFromString(@"rootFolderController"));
    UIView *view = SBXMsg(rootFolderController, @selector(view));
    if ([view isKindOfClass:[UIView class]]) {
        if (sb_doubleTapToLock) SBXInstallDoubleTapLockOnView_37310(view);
        else SBXRemoveDoubleTapLock_37514(rootFolderController);
    }
}

static void SBXInstallTapGestureOnView(UIView *view, NSString *targetClassName,
                                       NSString *actionName,
                                       NSUInteger taps, NSUInteger touches) {
    if (![view isKindOfClass:[UIView class]]) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SBXInstallTapGestureOnView(view, targetClassName, actionName,
                                       taps, touches);
        });
        return;
    }
    Class targetCls = SBXCls(targetClassName);
    if (!targetCls) return;
    for (UIGestureRecognizer *gesture in [view gestureRecognizers]) {
        id target = objc_getAssociatedObject(gesture, &sbxKeyGestureTarget);
        if ([target isKindOfClass:targetCls]) return; // 已装
    }
    id target = [[targetCls alloc] init];
    UITapGestureRecognizer *gesture = [[UITapGestureRecognizer alloc]
        initWithTarget:target action:NSSelectorFromString(actionName)];
    [gesture setNumberOfTapsRequired:taps];
    [gesture setNumberOfTouchesRequired:touches];
    [gesture setCancelsTouchesInView:NO];
    [gesture setDelegate:target]; // 新增类 shouldBegin/shouldReceiveTouch 靠 delegate 生效
    // 记录 recognizer 全局,供新增类指针相等校验(batch5 §1/§5)
    if ([targetClassName isEqualToString:@"SBDoubleTapLockGestureTarget"])
        sbx_doubleTapLockGesture_743a8 = gesture;
    else if ([targetClassName isEqualToString:@"SBLockScreenDoubleTapLockGestureTarget"])
        sbx_lockScreenDoubleTapGesture_743b0 = gesture;
    else if ([targetClassName isEqualToString:@"SBTwoFingerDoubleTapClearNotificationsTarget"])
        sbx_twoFingerClearGesture_743b8 = gesture;
    objc_setAssociatedObject(gesture, &sbxKeyGestureTarget, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [view addGestureRecognizer:gesture];
}
static void SBXRemoveTapGestureFromVC(id vc, NSString *targetClassName) {
    UIView *view = SBXMsg(vc, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return;
    Class targetCls = SBXCls(targetClassName);
    for (UIGestureRecognizer *gesture in [[view gestureRecognizers] copy]) {
        id target = objc_getAssociatedObject(gesture, &sbxKeyGestureTarget);
        if (targetCls && [target isKindOfClass:targetCls]) {
            [view removeGestureRecognizer:gesture];
            if (gesture == sbx_doubleTapLockGesture_743a8) sbx_doubleTapLockGesture_743a8 = nil;
            if (gesture == sbx_lockScreenDoubleTapGesture_743b0) sbx_lockScreenDoubleTapGesture_743b0 = nil;
            if (gesture == sbx_twoFingerClearGesture_743b8) sbx_twoFingerClearGesture_743b8 = nil;
        }
    }
}
// SBXInstallDoubleTapLockOnView_37310(516B)：近似（selector 确证）。
void SBXInstallDoubleTapLockOnView_37310(UIView *view) {
    SBXInstallTapGestureOnView(view, @"SBDoubleTapLockGestureTarget",
                               @"handleDoubleTapLock:", 2, 1);
}
// SBXRemoveDoubleTapLock_37514(144B)：近似。
void SBXRemoveDoubleTapLock_37514(id vc) {
    SBXRemoveTapGestureFromVC(vc, @"SBDoubleTapLockGestureTarget");
}
// SBXInstallTwoFingerClearOnView_375a4(500B)：近似。
void SBXInstallTwoFingerClearOnView_375a4(UIView *view) {
    SBXInstallTapGestureOnView(view,
        @"SBTwoFingerDoubleTapClearNotificationsTarget",
        @"handleTwoFingerDoubleTapClear:", 2, 2);
}
// SBXRemoveTwoFingerClear_37798(144B)：近似。
void SBXRemoveTwoFingerClear_37798(id vc) {
    SBXRemoveTapGestureFromVC(vc,
        @"SBTwoFingerDoubleTapClearNotificationsTarget");
}

// ---- 浮动 Dock ----
// SBXSetFloatingDockPresented_46524(368B)：近似（字符串确证）。
void SBXSetFloatingDockPresented_46524(BOOL presented) {
    id controller = sbx_floatingDockController_744c0;
    if (!controller) {
        Class iconCls = SBXCls(@"SBIconController");
        id iconController = SBXMsg(iconCls, NSSelectorFromString(@"sharedInstance"));
        controller = SBXMsg(iconController,
                            NSSelectorFromString(@"floatingDockController"));
    }
    if (!controller) return;
    NSString *selName = presented
        ? @"_presentFloatingDockIfDismissedAnimated:completionHandler:"
        : @"_dismissFloatingDockIfPresentedAnimated:completionHandler:";
    SEL sel = NSSelectorFromString(selName);
    if (![controller respondsToSelector:sel]) {
        selName = presented ? @"presentFloatingDockAnimated:completionHandler:"
                            : @"dismissFloatingDockAnimated:completionHandler:";
        sel = NSSelectorFromString(selName);
    }
    if ([controller respondsToSelector:sel])
        ((void (*)(id, SEL, BOOL, id))objc_msgSend)(controller, sel, YES, nil);
}
// SBXShouldHideFloatingDock_46694(112B)：精确结构——
// respondsToSelector(selref 0x727d8) 守卫后返回该 BOOL getter 结果；
// selector 名未解出，按调用点语义推定为 isPresented 类判定，近似。
BOOL SBXShouldHideFloatingDock_46694(id obj) {
    if (!obj) return NO;
    for (NSString *selName in @[@"isFloatingDockPresented", @"isPresented",
                                @"isVisible"]) {
        SEL sel = NSSelectorFromString(selName);
        if ([obj respondsToSelector:sel])
            return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
    }
    return NO;
}

// SBHelper_0x480b8(276B)：近似。文本是否为网络类型标识。
static BOOL SBHelper_0x480b8(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || ![text length]) return NO;
    NSString *upper = [text uppercaseString];
    static NSSet *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = [NSSet setWithArray:@[@"G", @"E", @"3G", @"4G", @"5G", @"5GA",
                                      @"5GE", @"LTE", @"4G+", @"5G+"]];
    });
    if ([types containsObject:upper]) return YES;
    return [upper containsString:@"5G"] || [upper containsString:@"4G"] ||
           [upper containsString:@"LTE"];
}

// SBHelper_0x48354(1148B)：近似。force5GA 时把网络类型文本改写为 5GA 富文本。
static void SBHelper_0x48354(UIView *stringView) {
    if (!sb_force5GAStatusBar) return;
    if (![stringView isKindOfClass:[UIView class]]) return;
    UILabel *label = [stringView isKindOfClass:[UILabel class]]
        ? (UILabel *)stringView : nil;
    if (!label) {
        id text = SBXMsg(stringView, @selector(text));
        if (!SBHelper_0x480b8(SBXStringValue(text))) return;
        SBXMsgVoidId(stringView, @selector(setText:), @"5GA");
        return;
    }
    if ([[label text] isEqualToString:@"5GA"]) return; // 已改写,避免 layout 路径反复重写
    if (!SBHelper_0x480b8([label text])) return;
    UIFont *font = [label font] ?: [UIFont systemFontOfSize:12];
    UIColor *color = [label textColor] ?: [UIColor whiteColor];
    NSDictionary *attributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    };
    [label setAttributedText:
        [[NSAttributedString alloc] initWithString:@"5GA"
                                        attributes:attributes]]; // setText 会清掉富文本,不能再调
}

// SBHelper_0x49190(140B)：近似(低)。取 displayItem/identifier。
static id SBHelper_0x49190(id obj) {
    if (!obj) return nil;
    for (NSString *selName in @[@"displayItem", @"identifier",
                                @"displayItems", @"items"]) {
        id value = SBXMsg(obj, NSSelectorFromString(selName));
        if (value) return value;
    }
    return obj;
}
// SBHelper_0x4921c(344B)：近似。description 小写含 vpn。
static BOOL SBHelper_0x4921c(id obj) {
    if (!obj) return NO;
    if ([obj isKindOfClass:[NSString class]])
        return [[(NSString *)obj lowercaseString] containsString:@"vpn"];
    NSString *description = [obj description];
    return [[description lowercaseString] containsString:@"vpn"];
}

// ---- 小组件/标签/点标签 ----
// SBHelper_0x4a368(184B)：近似。小组件容器标签隐藏。
static void SBHelper_0x4a368(id containerView) {
    if (![containerView isKindOfClass:[UIView class]]) return;
    for (NSString *selName in @[@"titleLabel", @"subtitleLabel",
                                @"labelView", @"headerView"]) {
        id label = SBXMsg(containerView, NSSelectorFromString(selName));
        if ([label isKindOfClass:[UIView class]]) SBXHideView_3e4c4(label);
    }
    SBXWalkSubviews(containerView, ^(UIView *sub) {
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"TitleLabel"] ||
            [name containsString:@"SubtitleLabel"] ||
            [name containsString:@"WidgetLabel"]) {
            SBXHideView_3e4c4(sub);
        }
    });
}
// SBHelper_0x4a420(268B)：近似（selector 确证）。
// hideHomeIconLabelShadow 时返回去掉阴影的 settings 副本。
static id SBHelper_0x4a420(id settings) {
    if (!settings) return settings;
    if (!sb_hideHomeIconLabelShadow) return settings;
    id copy = SBXSafeCopy(settings);
    if (!copy) return settings;
    SEL alphaSel = NSSelectorFromString(@"setShadowAlpha:");
    if ([copy respondsToSelector:alphaSel])
        ((void (*)(id, SEL, double))objc_msgSend)(copy, alphaSel, 0);
    SEL radiusSel = NSSelectorFromString(@"setShadowRadius:");
    if ([copy respondsToSelector:radiusSel])
        ((void (*)(id, SEL, double))objc_msgSend)(copy, radiusSel, 0);
    SBXMsgVoidId(copy, NSSelectorFromString(@"setShadowColor:"),
                 [UIColor clearColor]);
    return copy;
}
// SBHelper_0x4a5ac(164B)：近似。该点标签是否应隐藏。
static BOOL SBHelper_0x4a5ac(id dotLabelView) {
    if (!dotLabelView) return NO;
    NSString *name = NSStringFromClass([dotLabelView class]);
    return [name containsString:@"DotLabel"] ||
           [name containsString:@"IconLabelAccessory"] ||
           [name containsString:@"RecentlyUpdated"] ||
           [name containsString:@"BetaDot"];
}
// SBHelper_0x4a52c(128B)：近似。隐藏图标黄/蓝点标签。
static void SBHelper_0x4a52c(id dotLabelView) {
    if (!sb_hideIconDotLabels) return;
    if (![dotLabelView isKindOfClass:[UIView class]]) return;
    if (!SBHelper_0x4a5ac(dotLabelView)) return;
    [(UIView *)dotLabelView setHidden:YES];
    [(UIView *)dotLabelView setAlpha:0];
}

// ---- 文件夹优雅关闭/模糊/布局存取 ----
// SBHelper_0x4a730(364B)：近似（selector 确证）。装 tap 手势优雅关闭文件夹。
static void SBHelper_0x4a730(id containerView) {
    if (!sb_gracefulCloseFolder) return;
    if (![containerView isKindOfClass:[UIView class]]) return;
    UIView *view = containerView;
    Class targetCls = SBXCls(@"SBGracefulCloseFolderTapTarget");
    if (!targetCls) return;
    for (UIGestureRecognizer *gesture in [view gestureRecognizers]) {
        id target = objc_getAssociatedObject(gesture, &sbxKeyGestureTarget);
        if ([target isKindOfClass:targetCls]) return;
    }
    id target = [[targetCls alloc] init];
    SBXMsgVoidId(target, NSSelectorFromString(@"setContainerView:"),
                 containerView);
    UITapGestureRecognizer *gesture = [[UITapGestureRecognizer alloc]
        initWithTarget:target
                action:NSSelectorFromString(@"handleTap:")];
    [gesture setNumberOfTapsRequired:1];
    [gesture setCancelsTouchesInView:NO];
    [gesture setDelaysTouchesBegan:NO];
    [gesture setDelaysTouchesEnded:NO];
    [gesture setDelegate:target]; // shouldReceiveTouch 靠 delegate 生效,缺了点文件夹内任意处都会关
    objc_setAssociatedObject(gesture, &sbxKeyGestureTarget, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [view addGestureRecognizer:gesture];
}
static NSString *SBXIconOrderPlistPath(void) {
    return @"/var/mobile/Library/Preferences/com.wkk.systembox.iconorder.plist";
}
// SBHelper_0x4afa8(220B)：近似（selector 确证）。读图标布局 plist。
static NSMutableDictionary *SBHelper_0x4afa8(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:
                          SBXIconOrderPlistPath()];
    return dict ? [dict mutableCopy] : [NSMutableDictionary dictionary];
}
// SBHelper_0x4b084(252B)：近似（selector 确证）。写图标布局 plist。
static void SBHelper_0x4b084(NSDictionary *dict) {
    if (!dict) return;
    NSString *path = SBXIconOrderPlistPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
        withIntermediateDirectories:YES attributes:nil error:nil];
    [dict writeToFile:path atomically:YES];
}
// ---- 电量/文件夹 crossfade ----
// SBHelper_0x3855c(164B)：精确结构——清 _percentString ivar 后
// respondsToSelector 守卫调用一 selector，再 setNeedsDisplay/Layout
// （尾跳 stub 0x51710/0x51730 近似对应两 selector）。
static void SBHelper_0x3855c(id batteryView) {
    if (!batteryView) return;
    Ivar ivar = class_getInstanceVariable([batteryView class],
                                         "_percentString");
    if (ivar) object_setIvar(batteryView, ivar, nil);
    SBXMsgVoid(batteryView, NSSelectorFromString(@"_updatePercentString"));
    if ([batteryView isKindOfClass:[UIView class]]) {
        [(UIView *)batteryView setNeedsDisplay];
        [(UIView *)batteryView setNeedsLayout];
    }
}
// SBHelper_0x38a7c(252B)：近似。伪装电量文本刷新（%d%% 确证）。
static void SBHelper_0x38a7c(id batteryView) {
    if (!batteryView) return;
    NSInteger percent = MAX(0, MIN(100, sb_fakeBatteryPercent));
    NSString *text = [NSString stringWithFormat:@"%d%%", (int)percent];
    id percentView = SBValueForIvar(batteryView, "_percentView") ?:
                     SBXMsg(batteryView, NSSelectorFromString(@"percentView"));
    SBHelper_0x3855c(batteryView); // 先刷新真实值,再写假文本,否则假电量被立即覆盖
    if (percentView) SBXMsgVoidId(percentView, @selector(setText:), text);
    else SBXMsgVoidId(batteryView, @selector(setText:), text);
}
// SBHelper_0x38cc8(352B)：近似。文件夹图标 crossfade 子视图处理。
static void SBHelper_0x38cc8(id folderIconImageView, BOOL flag) {
    if (![folderIconImageView isKindOfClass:[UIView class]]) return;
    UIView *host = folderIconImageView;
    for (UIView *sub in [host subviews]) {
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"Crossfade"] ||
            [name containsString:@"Floaty"] ||
            [name containsString:@"FolderIcon"]) {
            [sub setHidden:!flag];
            [sub setAlpha:flag ? 1 : 0];
        }
    }
    SBXMsgVoid(host, NSSelectorFromString(@"_updateCurrentBackgroundStyle"));
    [host setNeedsLayout];
}
// SBHelper_0x4d128(116B)：精确——percent clamp[0,100] 后格式化 %ld%%
// 存入全局(0x74378)，返回原 percent（反汇编确证；调用方多丢弃返回值）。
static NSString *sbxLastPercentString; // 0x74378
static NSInteger SBHelper_0x4d128(NSInteger percent) {
    NSInteger clamped = percent > 0 ? percent : 0;
    if (clamped >= 100) clamped = 100;
    sbxLastPercentString = [NSString stringWithFormat:@"%ld%%",
                            (long)clamped];
    return percent; // 原样返回入参
}
// ---------- 内部 helper 本体完 ----------

// ---------- 新增类(15 个,方法 IMP 见各 @implementation 注释;batch5 §5) ----------
@interface SBGracefulCloseFolderTapTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) id containerView;
@end
@interface SBDoubleTapLockGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface SBTwoFingerDoubleTapClearNotificationsTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface SBLockScreenDoubleTapLockGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface UIImage (SystemBoxDockReflectionBlur)
- (UIImage *)systemBox_dockReflectionGaussianBlurImage; // IMP 0xdb50
@end

// ---- 手势 target 共用 helper(原内部函数,batch5 §5.1) ----
// recognizer 全局为空时视为自家手势(已展开安装 helper 旧路径未写全局,见文件头注)
static BOOL SBIsOwnGesture(UIGestureRecognizer *gesture, id globalGesture) {
    return !globalGesture || gesture == globalGesture;
}
// 锁屏(0x9964/0xa558/0xa770 共用尾段):[SpringBoard sharedApplication _simulateLockButtonPress]
static void SBSimulateLockButtonPress(void) {
    id app = [NSClassFromString(@"SpringBoard") performSelector:@selector(sharedApplication)];
    if ([app respondsToSelector:@selector(_simulateLockButtonPress)])
        [app performSelector:@selector(_simulateLockButtonPress)];
}
// 0x9b88:密码界面/cover sheet 已呈现判定(全局 0x75778 + 弱引用 VC 0x743f0/0x743f8;
// selref 0x727b8/0x72778 名为推断)
static BOOL SBIsPasscodeOrCoverSheetPresented(void) {
    // 只判密码界面:锁屏/通知中心本就是 cover sheet 呈现态,判它会让锁屏手势恒失效
    return sbx_passcodeVisible_75778;
}
// 0x2f404/0x2f4e0:通知列表控制器/主列表查找(复用 hook 段写入的弱缓存 0x74400/0x74408;
// 原查找链未逐指令还原,缓存未命中时按 selector 名回退查找,近似)
static id SBXNotificationListController_2f404(void) {
    if (sbx_notifListVC_74400) return sbx_notifListVC_74400;
    id vc = sbx_coverSheetVC2_743f8 ?: sbx_coverSheetVC_743f0;
    for (NSString *name in @[@"notificationListViewController",
                             @"structuredListViewController",
                             @"notificationStructuredListViewController"]) {
        SEL sel = NSSelectorFromString(name);
        if ([vc respondsToSelector:sel]) {
            id list = ((id (*)(id, SEL))objc_msgSend)(vc, sel);
            if (list) return list;
        }
    }
    return nil;
}
static id SBXNotificationMasterList_2f4e0(void) {
    if (sbx_masterList_74408) return sbx_masterList_74408;
    id list = SBXNotificationListController_2f404();
    SEL sel = NSSelectorFromString(@"masterList");
    if ([list respondsToSelector:sel])
        return ((id (*)(id, SEL))objc_msgSend)(list, sel);
    return nil;
}
// 0x9c68 区域判定(0x9eb0/0xa0b0 未逐指令还原,近似):触点须在手势视图内,
// 且不在日期/快捷操作/密码类视图链上
static BOOL SBXTwoFingerTouchAllowed_9c68(UIGestureRecognizer *gesture, UITouch *touch) {
    UIView *view = gesture.view;
    if (!view) return NO;
    if (!CGRectContainsPoint(view.bounds, [touch locationInView:view])) return NO;
    for (UIView *v = touch.view; v && v != view; v = v.superview) {
        NSString *name = NSStringFromClass([v class]);
        if ([name containsString:@"CSProminentSubtitleDateView"] ||
            [name containsString:@"CSQuickActionsButton"] ||
            [name containsString:@"CSQuickActionsView"] ||
            [name containsString:@"Passcode"]) return NO;
    }
    return YES;
}
@implementation SBSilentStatusBarIconWeakBox
@end // weak object 访问器由编译器生成(0x8000 loadWeakRetained / 0x802c storeWeak)

@implementation SBDoubleTapLockGestureTarget
// 0x9818:功能开且是自家 recognizer(全局 0x743a8 指针相等)才开始
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return sb_doubleTapToLock &&
           SBIsOwnGesture(gesture, sbx_doubleTapLockGesture_743a8);
}
// 0x9838:同门控;触点不在图标类视图链上才接收(无类名 contains 检查,第二类名未解出)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_doubleTapToLock ||
        !SBIsOwnGesture(gesture, sbx_doubleTapLockGesture_743a8)) return NO;
    Class iconViewClass = NSClassFromString(@"SBIconView");
    for (UIView *view = touch.view; view; view = view.superview)
        if (iconViewClass && [view isKindOfClass:iconViewClass]) return NO;
    return YES;
}
// 0x9964:state==ended 时锁屏
- (void)handleDoubleTapToLock:(UIGestureRecognizer *)gesture {
    if (!sb_doubleTapToLock) return;
    if (gesture.state == UIGestureRecognizerStateEnded) SBSimulateLockButtonPress();
}
// 已展开安装 helper 用的 action 名(别名转发,勿删)
- (void)handleDoubleTapLock:(UIGestureRecognizer *)gesture {
    [self handleDoubleTapToLock:gesture];
}
@end

@implementation SBTwoFingerDoubleTapClearNotificationsTarget
// 0x9a3c:功能开、自家 recognizer、非密码/cover sheet 呈现、通知列表非空才开始
// (selref 0x729f8 名 notificationCount 为推断)
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_twoFingerDoubleTapClearNotifications ||
        !SBIsOwnGesture(gesture, sbx_twoFingerClearGesture_743b8)) return NO;
    if (SBIsPasscodeOrCoverSheetPresented()) return NO;      // 0x9b88
    if (!sbx_coverSheetVC2_743f8) return NO;
    if (![sbx_coverSheetVC2_743f8 view].window) return NO;
    id list = SBXNotificationListController_2f404();
    if (!list) return NO;
    SEL countSel = NSSelectorFromString(@"notificationCount");
    if (![list respondsToSelector:countSel]) return YES;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(list, countSel) != 0;
}
// 0x9c68:同门控;触点须在通知列表区域内(0x9eb0/0xa0b0 区域判定近似,见 helper 注)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_twoFingerDoubleTapClearNotifications ||
        !SBIsOwnGesture(gesture, sbx_twoFingerClearGesture_743b8)) return NO;
    if (SBIsPasscodeOrCoverSheetPresented()) return NO;
    return SBXTwoFingerTouchAllowed_9c68(gesture, touch);
}
// 0xa294:ended 且主线程、非呈现态时清除全部通知
// (selref 0x727c0 前置判定名未解出,此处未还原;master 回退 selref 0x72a00 名为推断)
- (void)handleTwoFingerDoubleTapClearNotifications:(UIGestureRecognizer *)gesture {
    if (!sb_twoFingerDoubleTapClearNotifications ||
        !SBIsOwnGesture(gesture, sbx_twoFingerClearGesture_743b8)) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (SBIsPasscodeOrCoverSheetPresented()) return;
    if (![NSThread isMainThread]) return;
    id list = SBXNotificationListController_2f404();
    if (!list) return;
    SEL clearSel = NSSelectorFromString(@"_clearAllNotifications:supplementaryViewControllers:");
    if ([list respondsToSelector:clearSel])
        ((void (*)(id, SEL, BOOL, id))objc_msgSend)(list, clearSel, YES, nil);
    else {
        id master = SBXNotificationMasterList_2f4e0();
        SEL masterClearSel = NSSelectorFromString(@"clearAllNotifications");
        if ([master respondsToSelector:masterClearSel])
            ((void (*)(id, SEL))objc_msgSend)(master, masterClearSel); // 无冒号 selector 不带参
    }
}
// 已展开安装 helper 用的 action 名(别名转发,勿删)
- (void)handleTwoFingerDoubleTapClear:(UIGestureRecognizer *)gesture {
    [self handleTwoFingerDoubleTapClearNotifications:gesture];
}
@end

@implementation SBLockScreenDoubleTapLockGestureTarget
// 0xa418:doubleTapToLock 开、未排除锁屏、自家 recognizer(0x743b0)、且非密码/cover sheet 呈现
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_doubleTapToLock || sb_doubleTapToLockExcludeLockScreen ||
        !SBIsOwnGesture(gesture, sbx_lockScreenDoubleTapGesture_743b0)) return NO;
    return !SBIsPasscodeOrCoverSheetPresented(); // 0x9b88 取反
}
// 0xa464:同 §5.6 区域判定(近似)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_doubleTapToLock || sb_doubleTapToLockExcludeLockScreen ||
        !SBIsOwnGesture(gesture, sbx_lockScreenDoubleTapGesture_743b0)) return NO;
    if (SBIsPasscodeOrCoverSheetPresented()) return NO;
    return SBXTwoFingerTouchAllowed_9c68(gesture, touch);
}
// 0xa558:ended 时锁屏(另查 0x9b88)
- (void)handleLockScreenDoubleTapToLock:(UIGestureRecognizer *)gesture {
    if (!sb_doubleTapToLock || sb_doubleTapToLockExcludeLockScreen ||
        !SBIsOwnGesture(gesture, sbx_lockScreenDoubleTapGesture_743b0)) return;
    if (gesture.state == UIGestureRecognizerStateEnded &&
        !SBIsPasscodeOrCoverSheetPresented()) SBSimulateLockButtonPress();
}
@end

@implementation SBGracefulCloseFolderTapTarget
// 0xe03c:tapCount==1、文件夹未编辑/未滚动、触点在文件夹外才接收(点外部关闭;
// 后段沿 superview 链的类名判定调 0x30a58 三次,未还原,近似)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (![gesture isKindOfClass:[UITapGestureRecognizer class]]) return NO;
    if ([(UITapGestureRecognizer *)gesture numberOfTapsRequired] != 1) return NO;
    id container = self.containerView;
    id folderView = [container respondsToSelector:@selector(folderView)]
        ? [container folderView] : nil;
    if ([folderView respondsToSelector:@selector(isEditing)] && [folderView isEditing]) return NO;
    if ([folderView respondsToSelector:@selector(isScrolling)] && [folderView isScrolling]) return NO;
    UIView *view = gesture.view;
    CGPoint point = [touch locationInView:view];
    SEL insideSel = NSSelectorFromString(@"locationCountsAsInsideFolder:");
    if ([container respondsToSelector:insideSel])
        return !((BOOL (*)(id, SEL, CGPoint))objc_msgSend)(container, insideSel, point);
    if ([folderView isKindOfClass:[UIView class]])
        return !CGRectContainsPoint([(UIView *)folderView frame], point);
    return NO;
}
// 0xe424:ended 时经 delegate/iconManager 关闭文件夹
- (void)handleGracefulCloseFolderTap:(UIGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    id container = self.containerView;
    id folderView = [container respondsToSelector:@selector(folderView)]
        ? [container folderView] : nil;
    id delegate = [folderView respondsToSelector:@selector(delegate)]
        ? [folderView delegate] : nil;
    id iconManager = [delegate respondsToSelector:@selector(iconManager)]
        ? [delegate iconManager] : nil;
    if ([iconManager respondsToSelector:@selector(closeFolderAnimated:withCompletion:)])
        [iconManager closeFolderAnimated:YES withCompletion:nil];
    else if ([delegate respondsToSelector:@selector(closeFolderAnimated:withCompletion:)])
        [delegate closeFolderAnimated:YES withCompletion:nil];
}
// 已展开安装 helper(SBHelper_0x4a730)用的 action 名(别名转发,勿删)
- (void)handleTap:(UIGestureRecognizer *)gesture {
    [self handleGracefulCloseFolderTap:gesture];
}
@end

@implementation UIImage (SystemBoxDockReflectionBlur)
// 0xdb50:CIGaussianBlur,半径 __objc_doubleobj 0x6cec8 值槽=3.0(原包读回);任一步失败返回 self
- (UIImage *)systemBox_dockReflectionGaussianBlurImage {
    CGImageRef cgImage = self.CGImage;
    if (!cgImage) return self;
    static CIContext *context; // 0x744a8,dispatch_once 0xdd78:contextWithOptions:nil
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        context = [CIContext contextWithOptions:nil];
    });
    CIImage *input = [CIImage imageWithCGImage:cgImage];
    CIFilter *filter = [CIFilter filterWithName:@"CIGaussianBlur"];
    [filter setValue:input forKey:kCIInputImageKey];
    [filter setValue:@3.0 forKey:kCIInputRadiusKey]; // __objc_doubleobj 0x6cec8=3.0
    CIImage *output = [filter outputImage];
    if (output) output = [output imageByCroppingToRect:input.extent];
    if (!output) return self;
    CGImageRef blurred = [context createCGImage:output fromRect:input.extent];
    if (!blurred) return self;
    UIImage *result = [UIImage imageWithCGImage:blurred
                                          scale:self.scale
                                    orientation:self.imageOrientation];
    CGImageRelease(blurred);
    return result ?: self;
}
@end

// ---------- Hooks(gate 见每组注释) ----------
// segment=Photos gate=(常驻)
%group G1_PHAssetCollection
%hook PHAssetCollection
- (BOOL)px_isUserCreated { // IMP 0x195cc orig 0x74588
    if (sb_markAlbumsAsNotUserCreated) return NO;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G2_PUDeletePhotosActionController
%hook PUDeletePhotosActionController
- (BOOL)shouldSkipDeleteConfirmation { // IMP 0x195ec orig 0x74590
    if (sb_skipDeleteConfirmation) return YES;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G3_PXPhotoKitDeletePhotosActionController
%hook PXPhotoKitDeletePhotosActionController
- (BOOL)shouldSkipDeleteConfirmation { // IMP 0x1960c orig 0x74598
    if (sb_skipDeleteConfirmation) return YES;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G4_PUOneUpBarsController
%hook PUOneUpBarsController
- (void)setShouldShowScrubber:(BOOL)arg1 { // IMP 0x1962c orig 0x745a0
    arg1 = arg1 && (!sb_hideOneUpScrubber);
    %orig(arg1);
}
%end
%end

// segment=Photos gate=(常驻)
%group G5_PUTabbedLibrarySettings
%hook PUTabbedLibrarySettings
- (void)setEnableSearchTab:(BOOL)arg1 { // IMP 0x1964c orig 0x745a8
    arg1 = arg1 && (!sb_hideSearchTab);
    %orig(arg1);
}
- (void)setEnableForYouTab:(BOOL)arg1 { // IMP 0x1966c orig 0x745b0
    arg1 = arg1 && (!sb_hideForYouTab);
    %orig(arg1);
}
%end
%end

// segment=Photos gate=(常驻)
%group G6_PXPhotoKitCollectionsDataSourceManager
%hook PXPhotoKitCollectionsDataSourceManager
// IMP 0x1968c (reconstructed, see analysis/reconstruction/)
- (BOOL)_containsAnyAssets:(id)arg1 {
    if (sb_hidePeopleAndPlaces) return NO;
    return %orig(arg1);
}
// IMP 0x19714 (reconstructed, see analysis/reconstruction/)
- (BOOL)containsAnyAssets:(id)arg1 {
    if (sb_hidePeopleAndPlaces) return YES;
    return %orig(arg1);
}
%end
%end

// segment=Photos gate=(常驻)
%group G7_PXPhotoKitCollectionsDataSourceManagerConfiguration
%hook PXPhotoKitCollectionsDataSourceManagerConfiguration
- (BOOL)includePeopleAlbum { // IMP 0x1979c orig 0x745c8
    if (sb_hidePeopleAndPlaces) return NO;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G8_PXPhotosViewModel
%hook PXPhotosViewModel
- (BOOL)allowsSelectAllAction { // IMP 0x197bc orig 0x745d0
    if (sb_allowSelectAll) return YES;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G9_PUUserTransformView
%hook PUUserTransformView
// IMP 0x197dc (reconstructed, see analysis/reconstruction/)
- (void)_setPreferredMaximumZoomScale:(double)arg1 {
    if (sb_unlockZoomScale) arg1 = SBConst_0x5b158; // __const 0x5b158=9999.0(原包读回)
    %orig(arg1);
}
%end
%end

// segment=Photos gate=(常驻)
%group G10_PXVerticalSwipeGestureRecognizerHelper
%hook PXVerticalSwipeGestureRecognizerHelper
- (BOOL)allowSwipeUp { // IMP 0x19800 orig 0x745e0
    if (sb_disableSwipeUp) return NO;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G11_PXCuratedLibraryZoomLevelControl
%hook PXCuratedLibraryZoomLevelControl
// IMP 0x19820 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    [self setHidden:sb_hideZoomLevelControl];
    [self setAlpha:sb_hideZoomLevelControl ? 0 : 1];
}
// IMP 0x19898 (reconstructed, see analysis/reconstruction/)
- (void)_updateSubviews {
    %orig;
    [self setHidden:sb_hideZoomLevelControl];
    [self setAlpha:sb_hideZoomLevelControl ? 0 : 1];
}
// IMP 0x19910 (reconstructed, see analysis/reconstruction/)
- (void)setSelectedZoomLevel:(NSInteger)arg1 { // zoom level 为枚举,避免 ARC retain
    %orig(arg1); // 状态照常更新,只藏视图
    [self setHidden:sb_hideZoomLevelControl];
    [self setAlpha:sb_hideZoomLevelControl ? 0 : 1];
}
%end
%end
















// segment=SpringBoard gate=(常驻)
%group G27_SBSystemApertureController
%hook SBSystemApertureController
// IMP 0x1b160 (reconstructed, see analysis/reconstruction/)
- (id)registerElement:(id)arg1 {
    if (sb_disableShortcutIsland) {
        if (sb_shortcutIslandDepth != 0) {
            Class cls = NSClassFromString(@"SBSystemApertureSceneElement");
            SEL sel = NSSelectorFromString(@"setHidden:"); // selref 0x72fc8,名待核
            if (cls && [arg1 isKindOfClass:cls] && [arg1 respondsToSelector:sel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(arg1, sel, YES);
                return %orig(arg1);
            }
        }
        if (arg1) {
            NSString *identifier = nil;
            if ([arg1 respondsToSelector:@selector(elementIdentifier)]) {
                id v = [arg1 performSelector:@selector(elementIdentifier)];
                if ([v isKindOfClass:[NSString class]] &&
                    [v containsString:@".WFStatusViewController."]) {
                    return nil;
                }
                identifier = v;
            }
            (void)identifier;
            NSString *desc = [arg1 description];
            if ([desc containsString:@"WFApertureStatusViewController"] &&
                [desc containsString:@"clientBundleIdentifier = com.apple.ShortcutsUI"]) {
                return nil;
            }
        }
    }
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G28_SBSystemActionPreviewCoordinator
%hook SBSystemActionPreviewCoordinator
// IMP 0x1b3b4 (reconstructed, see analysis/reconstruction/)
- (id)showPreviewForAction:(id)arg1 withContext:(id)arg2 {
    Class cls = NSClassFromString(@"SBLinkSystemAction");
    if (sb_disableShortcutIsland && cls && [arg1 isKindOfClass:cls]) {
        sb_shortcutIslandDepth++;
        @try {
            return %orig(arg1, arg2);
        } @finally {
            sb_shortcutIslandDepth--;
        }
    }
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=disableLockScreenChargingWake
%group G29_SBUIController
%hook SBUIController
- (void)possiblyWakeForPowerStatusChangeWithUnlockSource:(NSInteger)arg1 { // source 为枚举,避免 ARC retain // IMP 0x1b51c orig 0x746d8
    if (sb_disableLockScreenChargingWake) return;
    %orig(arg1);
}
%end
%end




// segment=SpringBoard gate=screenRecordingDND
%group G33_RPScreenRecorder
%hook RPScreenRecorder
// IMP 0x1b818 (reconstructed, see analysis/reconstruction/)
- (void)setRecording:(BOOL)arg1 {
    %orig(arg1);
    if (arg1) {
        if (!sb_screenRecordingDND) return;
        sb_dndWasActiveBeforeRecording = SBIsDNDActive();
        sb_dndAssertionTaken = NO;
        if (sb_dndWasActiveBeforeRecording) return;
        Class detailsCls = NSClassFromString(@"DNDModeAssertionDetails");
        id service = SBGetDNDAssertionService();
        SEL detailsSel = NSSelectorFromString(@"userRequestedAssertionDetailsWithIdentifier:modeIdentifier:lifetime:");
        SEL takeSel = NSSelectorFromString(@"takeModeAssertionWithDetails:error:");
        if (!detailsCls || !service) return;
        if (![detailsCls respondsToSelector:detailsSel] || ![service respondsToSelector:takeSel]) return;
        id details = ((id (*)(id, SEL, id, id, NSInteger))objc_msgSend)(detailsCls, detailsSel,
            @"com.apple.control-center.manual-toggle",
            @"com.apple.donotdisturb.mode.default", 0);
        if (!details) return;
        NSError *error = nil;
        BOOL ok = ((BOOL (*)(id, SEL, id, NSError **))objc_msgSend)(service, takeSel, details, &error);
        sb_dndAssertionTaken = ok && !error;
    } else {
        if (!sb_dndAssertionTaken) return;
        sb_dndAssertionTaken = NO;
        if (sb_dndWasActiveBeforeRecording) return;
        if (!SBIsDNDActive()) return;
        id service = SBGetDNDAssertionService();
        SEL invalidateSel = NSSelectorFromString(@"invalidateAllActiveModeAssertionsWithError:");
        if (service && [service respondsToSelector:invalidateSel])
            ((void (*)(id, SEL, NSError **))objc_msgSend)(service, invalidateSel, nil);
    }
}
%end
%end

// segment=SpringBoard gate=disableAppLibrary
%group G34_SBRootFolderControllerConfiguration
%hook SBRootFolderControllerConfiguration
- (NSInteger)ignoresOverscrollOnLastPageOrientations { // IMP 0x1b978 orig 0x74738,掩码整数
    if (sb_disableAppLibrary) return 0;
    return %orig;
}
// IMP 0x1b998 (reconstructed, see analysis/reconstruction/)
- (void)setIgnoresOverscrollOnLastPageOrientations:(NSInteger)arg1 {
    %orig(sb_disableAppLibrary ? 0 : arg1);
}
%end
%end

// segment=SpringBoard gate=disableAppLibrary
%group G35_SBRootFolderView
%hook SBRootFolderView
// IMP 0x1b9b4 (reconstructed, see analysis/reconstruction/)
- (long)_trailingCustomPageCount {
    // 原版:禁用时去掉资源库 trailing 页(正常分页进不去),overscroll 吞掉挡回弹呈现;
    // isAppLibraryAllowed/Supported 保持 YES,桌面下拉搜索不受影响
    if (sb_disableAppLibrary) {
        id vc = SBXMsg(self, NSSelectorFromString(@"trailingCustomViewController"));
        Class cls = NSClassFromString(@"SBHLibraryOverscrollViewController");
        if (vc && cls && [vc isKindOfClass:cls]) return 0;
    }
    return %orig;
}
%end
%end

// segment=SpringBoard gate=disableAppLibrary
%group G36_SBIconController
%hook SBIconController
- (BOOL)isAppLibraryAllowed { // IMP 0x1ba98 orig 0x74750
    // FIX (vs original returning NO): pull-down search needs library allowed.
    return YES;
}
- (BOOL)isAppLibrarySupported { // IMP 0x1bab8 orig 0x74758
    return YES; // FIX, see above
}
// IMP 0x1bad8 (reconstructed, see analysis/reconstruction/)
- (void)iconManager:(id)arg1 rootFolderController:(id)arg2 didOverscrollOnLastPageByAmount:(double)arg3 {
    if (sb_disableAppLibrary) return;
    %orig(arg1, arg2, arg3);
}
// IMP 0x1bb90 (reconstructed, see analysis/reconstruction/)
- (void)iconManager:(id)arg1 rootFolderController:(id)arg2 didEndOverscrollOnLastPageWithVelocity:(double)arg3 translation:(CGPoint)arg4 {
    if (sb_disableAppLibrary) return;
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end






// segment=SpringBoard gate=disableTodayViewEditButton
%group G42_WGShortLookStyleButton
%hook WGShortLookStyleButton
// IMP 0x1bf58 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    [self setHidden:sb_disableTodayViewEditButton];
}
%end
%end








// segment=SpringBoard gate=disableHomeScreenLongPress
%group G50_SBIconController
%hook SBIconController
// IMP 0x1d0cc (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizer:(id)arg1 shouldReceiveTouch:(id)arg2 {
    if (sb_disableHomeScreenLongPress) {
        Ivar ivar = class_getInstanceVariable([self class], "_longPressToEditGestureRecognizer");
        id longPress = ivar ? object_getIvar(self, ivar) : nil;
        if (arg1 && arg1 == longPress) return NO;
    }
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=disableOpenProtection
%group G51_SBIconController
%hook SBIconController
// IMP 0x1d1e4 (reconstructed, see analysis/reconstruction/)
- (id)iconManager:(id)arg1 applicationShortcutItemsForIconView:(id)arg2 {
    return SBOpenProtectionShortcutItems(%orig(arg1, arg2), arg2);
}
// IMP 0x1d2a4 (reconstructed, see analysis/reconstruction/)
- (BOOL)iconManager:(id)arg1 shouldActivateApplicationShortcutItem:(id)arg2 atIndex:(long)arg3 forIconView:(id)arg4 {
    if (SBHandleOpenProtectionShortcutItem(arg2, arg4)) return NO;
    return %orig(arg1, arg2, arg3, arg4);
}
// IMP 0x1d388 (reconstructed, see analysis/reconstruction/)
- (void)iconManager:(id)arg1 launchIconForIconView:(id)arg2 withActions:(id)arg3 {
    if (SBIsOpenProtectionEnabledForKey(SBOpenProtectionKeyForIconView(arg2))) {
        SBOpenProtectionHaptic();
        return;
    }
    %orig(arg1, arg2, arg3);
}
// IMP 0x1d48c (reconstructed, see analysis/reconstruction/)
- (void)iconManager:(id)arg1 launchIconForIconView:(id)arg2 withActions:(id)arg3 modifierFlags:(NSInteger)arg4 {
    if (SBIsOpenProtectionEnabledForKey(SBOpenProtectionKeyForIconView(arg2))) {
        SBOpenProtectionHaptic();
        return;
    }
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=disableOpenProtection
%group G52_SBIconView
%hook SBIconView
// IMP 0x1d5a0 (reconstructed, see analysis/reconstruction/)
- (void)setApplicationShortcutItems:(id)arg1 {
    %orig(SBOpenProtectionShortcutItems(arg1, self));
}
// IMP 0x1d624 (reconstructed, see analysis/reconstruction/)
- (BOOL)shouldActivateApplicationShortcutItem:(id)arg1 atIndex:(long)arg2 {
    if (SBHandleOpenProtectionShortcutItem(arg1, self)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1d6b4 (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizerShouldBegin:(id)arg1 {
    if (sb_disableOpenProtection &&
        [arg1 isKindOfClass:[UITapGestureRecognizer class]] && // classref 0x73860,名待核
        SBIsOpenProtectionEnabledForKey(SBOpenProtectionKeyForIconView(self))) {
        SBOpenProtectionHaptic();
        return NO;
    }
    return %orig(arg1);
}
%new - (void)_systemBoxUpdateDockReflection { // IMP 0x1ebb4 ctor 0x11a98
    BOOL gaussian = sb_dockReflectionGaussianEnabled;
    BOOL ultraClear = sb_dockReflectionUltraClearEnabled;
    if ((!gaussian && !ultraClear) || !SBIsDockIconView(self)) { // helper 0x35d30
        [objc_getAssociatedObject(self, kSBDockReflectionGaussianKey) setHidden:YES];
        [objc_getAssociatedObject(self, kSBDockReflectionUltraClearKey) setHidden:YES];
        SBRemoveDockReflection(self);                      // helper 0x3f958
        return;
    }
    id imageView = SBXDockIconImageView(self);
    if (!imageView) { SBRemoveDockReflection(self); return; }
    [self setClipsToBounds:NO];
    id gaussianView = gaussian ? SBEnsureDockReflectionView(self, kSBDockReflectionGaussianKey)
                               : objc_getAssociatedObject(self, kSBDockReflectionGaussianKey);
    id ultraView = ultraClear ? SBEnsureDockReflectionView(self, kSBDockReflectionUltraClearKey)
                              : objc_getAssociatedObject(self, kSBDockReflectionUltraClearKey);
    UIImage *image = nil;
    if (![imageView isHidden] && [imageView alpha] >= SBConst_0x5b110 && // __const 0x5b110=0.01
        CGRectGetWidth([imageView bounds]) > 0 && CGRectGetHeight([imageView bounds]) > 0) {
        image = SBXDockIconImage(imageView);
    }
    UIImage *blurred = (gaussian && image)
        ? [image systemBox_dockReflectionGaussianBlurImage] : nil; // 0xdb50
    SBLayoutDockReflection(gaussianView, self, imageView, blurred,
                           gaussian, sb_dockReflectionGaussianSpacingOffset);   // helper 0x3fd04
    SBLayoutDockReflection(ultraView, self, imageView, image,
                           ultraClear, sb_dockReflectionUltraClearSpacingOffset);
}
%end
%end

// segment=SpringBoard gate=disableOpenProtection
%group G53_SBHIconManager
%hook SBHIconManager
// IMP 0x1d79c (reconstructed, see analysis/reconstruction/)
- (BOOL)iconView:(id)arg1 shouldActivateApplicationShortcutItem:(id)arg2 atIndex:(long)arg3 {
    if (SBHandleOpenProtectionShortcutItem(arg2, arg1)) return NO;
    return %orig(arg1, arg2, arg3);
}
// IMP 0x1d858 (reconstructed, see analysis/reconstruction/)
- (id)reasonToDisallowTapOnIconView:(id)arg1 {
    if (SBIsOpenProtectionEnabledForKey(SBOpenProtectionKeyForIconView(arg1))) {
        SBOpenProtectionHaptic();
        return @"SystemBoxOpenProtection";
    }
    return %orig(arg1);
}
// IMP 0x1d924 (reconstructed, see analysis/reconstruction/)
- (void)openFolderIcon:(id)arg1 location:(long)arg2 animated:(BOOL)arg3 withCompletion:(void (^)(void))arg4 {
    NSString *key = SBOpenProtectionKeyForFolderIcon(arg1);
    if (!key) {
        id name = SBXMsg(arg1, NSSelectorFromString(@"displayName"));
        if ([name isKindOfClass:[NSString class]] && [name length] > 0) {
            key = [@"folder_" stringByAppendingString:name];
        }
    }
    if (SBIsOpenProtectionEnabledForKey(key)) {
        SBOpenProtectionHaptic();
        if (arg4) arg4(); // 拦截也要回调 completion,否则调用方状态机卡住
        return;
    }
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=disableOpenProtection
%group G54_SBUIController
%hook SBUIController
// IMP 0x1db28 (reconstructed, see analysis/reconstruction/)
- (void)activateApplication:(id)arg1 {
    if (SBIsApplicationOpenProtected(arg1)) {
        SBOpenProtectionHaptic();
        return;
    }
    %orig(arg1);
}
// IMP 0x1dbb0 (reconstructed, see analysis/reconstruction/)
- (void)activateApplication:(id)arg1 fromIcon:(id)arg2 location:(long)arg3 activationSettings:(id)arg4 actions:(id)arg5 {
    if (SBIsApplicationOpenProtected(arg1)) {
        SBOpenProtectionHaptic();
        return;
    }
    %orig(arg1, arg2, arg3, arg4, arg5);
}
%end
%end



// segment=SpringBoard gate=hideOpenFolderTitle
%group G57_SBFolderView
%hook SBFolderView
// IMP 0x1df14 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    SBHideFolderTitleTextField(SBXMsg(self, NSSelectorFromString(@"_titleTextField")));
}
// IMP 0x1df80 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBHideFolderTitleTextField(SBXMsg(self, NSSelectorFromString(@"_titleTextField")));
}
%end
%end

// segment=SpringBoard gate=hideOpenFolderTitle
%group G58_SBFolderTitleTextField
%hook SBFolderTitleTextField
- (void)setAllowsEditing:(BOOL)arg1 { // IMP 0x1dfec orig 0x74980
    arg1 = arg1 && (!sb_hideOpenFolderTitle);
    %orig(arg1);
}
- (void)setShowsEditUI:(BOOL)arg1 animated:(BOOL)arg2 { // IMP 0x1e00c orig 0x74988
    arg1 = arg1 && (!sb_hideOpenFolderTitle);
    %orig(arg1, arg2);
}
- (BOOL)allowsEditing { // IMP 0x1e02c orig 0x74990
    if (sb_hideOpenFolderTitle) return NO;
    return %orig;
}
// IMP 0x1e04c (reconstructed, see analysis/reconstruction/)
- (CGRect)_textRectForBounds:(CGRect)arg1 {
    if (sb_hideOpenFolderTitle) return CGRectZero;
    return %orig(arg1);
}
// IMP 0x1e08c (reconstructed, see analysis/reconstruction/)
- (CGRect)textRectForBounds:(CGRect)arg1 {
    if (sb_hideOpenFolderTitle) return CGRectZero;
    return %orig(arg1);
}
// IMP 0x1e0cc (reconstructed, see analysis/reconstruction/)
- (CGRect)editingRectForBounds:(CGRect)arg1 {
    if (sb_hideOpenFolderTitle) return CGRectZero;
    return %orig(arg1);
}
// IMP 0x1e10c (reconstructed, see analysis/reconstruction/)
- (CGRect)borderRectForBounds:(CGRect)arg1 {
    if (sb_hideOpenFolderTitle) return CGRectZero;
    return %orig(arg1);
}
// IMP 0x1e14c (reconstructed, see analysis/reconstruction/)
- (CGRect)clearButtonRectForBounds:(CGRect)arg1 {
    if (sb_hideOpenFolderTitle) return CGRectZero;
    return %orig(arg1);
}
// IMP 0x1e18c (reconstructed, see analysis/reconstruction/)
- (CGSize)sizeThatFits:(CGSize)arg1 {
    if (sb_hideOpenFolderTitle) return CGSizeZero;
    return %orig(arg1);
}
%end
%end







// segment=SpringBoard gate=(常驻)
%group G65_SBIconView
%hook SBIconView
// IMP 0x1f168 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (!sb_dockReflectionGaussianEnabled && !sb_dockReflectionUltraClearEnabled) {
        if (objc_getAssociatedObject(self, kSBDockReflectionGaussianKey) ||
            objc_getAssociatedObject(self, kSBDockReflectionUltraClearKey))
            SBRemoveDockReflection(self); // 关开关后清掉已挂的倒影,不能一直残留
        return;
    }
    if (SBIsDockIconView(self)) [self setClipsToBounds:NO];
    if (![self isHidden] && [self alpha] >= SBConst_0x5b110) { // __const 0x5b110=0.01(原包读回)
        [self _systemBoxUpdateDockReflection];
        if (SBIconViewNeedsDockReflection(self)) {
            SBScheduleDockReflectionUpdate(self);
        }
    }
}
// IMP 0x1f1f8 (reconstructed, see analysis/reconstruction/)
- (void)_updateIconImageViewAnimated:(BOOL)arg1 {
    %orig(arg1);
    SBScheduleDockReflectionUpdate(self);
}
// IMP 0x1f238 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if ([self window]) SBScheduleDockReflectionUpdate(self);
    else SBInvalidateDockReflection(self);
}
// IMP 0x1f2b0 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToSuperview {
    %orig;
    if ([self superview]) SBScheduleDockReflectionUpdate(self);
    else SBInvalidateDockReflection(self);
}
// IMP 0x1f328 (reconstructed, see analysis/reconstruction/)
- (void)setHidden:(BOOL)arg1 {
    %orig(arg1);
    if (!arg1) SBScheduleDockReflectionUpdate(self);
}
// IMP 0x1f37c (reconstructed, see analysis/reconstruction/)
- (void)setAlpha:(double)arg1 {
    %orig(arg1);
    if (arg1 >= SBConst_0x5b110) SBScheduleDockReflectionUpdate(self); // __const 0x5b110=0.01(原包读回)
}
// IMP 0x1f3e8 (reconstructed, see analysis/reconstruction/)
- (void)prepareForReuse {
    SBClearDockReflection(self);
    %orig;
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G66_SBIconImageView
%hook SBIconImageView
// IMP 0x1f430 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (!sb_dockReflectionGaussianEnabled && !sb_dockReflectionUltraClearEnabled) return;
    id iconView = SBOwningIconView(self);
    if (iconView) {
        [iconView _systemBoxUpdateDockReflection];
        if (SBIconViewNeedsDockReflection(iconView)) {
            SBScheduleDockReflectionUpdate(iconView);
        }
    }
}
// IMP 0x1f4b8 (reconstructed, see analysis/reconstruction/)
- (void)setIcon:(id)arg1 {
    id oldIconView = SBOwningIconView(self);
    if (SBXMsg(self, @selector(icon)) != arg1) SBClearDockReflection(oldIconView);
    %orig(arg1);
    SBScheduleDockReflectionUpdate(SBOwningIconView(self));
}
// IMP 0x1f5d0 (reconstructed, see analysis/reconstruction/)
- (void)updateImageAnimated:(BOOL)arg1 {
    %orig(arg1);
    SBScheduleDockReflectionUpdate(SBOwningIconView(self));
}
// IMP 0x1f63c (reconstructed, see analysis/reconstruction/)
- (void)setHidden:(BOOL)arg1 {
    %orig(arg1);
    if (!arg1) SBScheduleDockReflectionUpdate(SBOwningIconView(self));
}
// IMP 0x1f6b4 (reconstructed, see analysis/reconstruction/)
- (void)setAlpha:(double)arg1 {
    %orig(arg1);
    if (arg1 >= SBConst_0x5b110) SBScheduleDockReflectionUpdate(SBOwningIconView(self)); // __const 0x5b110=0.01(原包读回)
}
// IMP 0x1f740 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    SBScheduleDockReflectionUpdate(SBOwningIconView(self));
}
// IMP 0x1f7ac (reconstructed, see analysis/reconstruction/)
- (void)didMoveToSuperview {
    %orig;
    SBScheduleDockReflectionUpdate(SBOwningIconView(self));
}
// IMP 0x1f818 (reconstructed, see analysis/reconstruction/)
- (void)prepareForReuse {
    SBClearDockReflection(SBOwningIconView(self));
    %orig;
}
%end
%end




























// segment=SpringBoard gate=disableLockScreenChargingWake
%group G94_SBUIController
%hook SBUIController
// IMP 0x1b538 (reconstructed, see analysis/reconstruction/)
- (void)ACPowerChanged {
    sbx_chargingWakeDepth++;
    @try { %orig; } @finally { sbx_chargingWakeDepth--; }
}
%end
%end

// segment=SpringBoard gate=disableLockScreenChargingWake
%group G95_SBBacklightController
%hook SBBacklightController
// IMP 0x1b5c0 (reconstructed, see analysis/reconstruction/)
- (void)turnOnScreenFullyWithBacklightSource:(NSInteger)arg1 { // source 为枚举,避免 ARC retain
    if (sb_disableLockScreenChargingWake && sbx_chargingWakeDepth != 0) return;
    %orig(arg1);
}
%end
%end





// segment=SpringBoard gate=hideBannerNotificationBadges
%group G109_NCBadgedIconView
%hook NCBadgedIconView
// IMP 0x236cc (reconstructed, see analysis/reconstruction/)
- (void)setBadgeViews:(NSArray *)arg1 {
    NSArray *views = arg1;
    if (sb_hideBannerNotificationBadges && [arg1 isKindOfClass:[NSArray class]]) {
        NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:[arg1 count]];
        for (id view in arg1) {
            if (SBXIsBrandingBadge_45b80(view)) {
                if ([view isKindOfClass:[UIView class]]) {
                    [view setHidden:YES];
                    [view setAlpha:0];
                }
            } else {
                [filtered addObject:view];
            }
        }
        views = filtered;
    }
    %orig(views);
    SBXHideBrandingBadges_4595c(self);
}
// IMP 0x23924 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBXHideBrandingBadges_4595c(self);
}
%end
%end





// segment=SpringBoard gate=(常驻)
%group G114_SBIconListGridLayoutConfiguration
%hook SBIconListGridLayoutConfiguration
// IMP 0x23dd4 (reconstructed, see analysis/reconstruction/)
- (NSInteger)numberOfPortraitColumns {
    NSInteger orig = %orig;
    Ivar ivar = class_getInstanceVariable(object_getClass(self), "_numberOfPortraitRows");
    NSInteger rows = ivar ? *(NSInteger *)((char *)(__bridge void *)self + ivar_getOffset(ivar)) : 0;
    if (sb_iPadFloatingDockEnabled && rows == 1 && orig == 4) return sb_iPadFloatingDockIconCount;
    return orig;
}
%end
%end



// segment=SpringBoard gate=(常驻)
%group G117_SpringBoard
%hook SpringBoard
// IMP 0x23ee4 (reconstructed, see analysis/reconstruction/)
- (void)applicationDidFinishLaunching:(id)arg1 {
    %orig(arg1);
    sbx_springBoardLaunched_75862 = YES;
    if (sb_doubleTapToLock) SBXInstallDoubleTapLock_37294();
    SBXRefreshIconControllerGestures_37920();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), SBXLaunchDelayedBlock_68d50);
}
%end
%end

// segment=SpringBoard gate=disableLockScreenCamera
%group G118_CSScrollView
%hook CSScrollView
// IMP 0x23fd0 (reconstructed, see analysis/reconstruction/)
- (void)handlePan:(id)arg1 {
    if (sb_disableLockScreenCamera) {
        id targets = nil;
        @try { targets = [arg1 valueForKey:@"_targets"]; } @catch (NSException *e) { targets = nil; }
        if ([targets isKindOfClass:[NSArray class]] || [targets isKindOfClass:[NSSet class]]) {
            for (id entry in targets) {
                id target = SBXMsg(entry, @selector(target));
                if ([target isKindOfClass:objc_getClass("CSCoverSheetViewController")]) return;
            }
        }
    }
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableLockScreenTodayView
%group G119_SBMainDisplayPolicyAggregator
%hook SBMainDisplayPolicyAggregator
- (BOOL)_allowsCapabilityLockScreenTodayViewWithExplanation:(void *)arg1 { // explanation 为出参/非对象,避免 ARC retain // IMP 0x241dc orig 0x74e78
    if (sb_disableLockScreenTodayView) return NO;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableLockScreenLongPress
%group G120_CSCoverSheetViewController
%hook CSCoverSheetViewController
// IMP 0x241fc (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizerShouldBegin:(id)arg1 {
    if (sb_disableLockScreenLongPress) {
        Ivar ivar = class_getInstanceVariable(object_getClass(self), "_posterSwitcherGestureRecognizer");
        id poster = nil; if (ivar) { void *raw = NULL; memcpy(&raw, (char *)(__bridge void *)self + ivar_getOffset(ivar), sizeof(raw)); poster = (__bridge id)raw; }
        if (poster == arg1) return NO;
    }
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=hideLockScreenControlCenterGrabber
%group G121_CSTeachableMomentsContainerView
%hook CSTeachableMomentsContainerView
// IMP 0x242e4 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_hideLockScreenControlCenterGrabber) {
        SBXHideView_3e4c4(SBXMsg(self, NSSelectorFromString(@"controlCenterGrabberView")));
        SBXHideView_3e4c4(SBXMsg(self, NSSelectorFromString(@"controlCenterGrabberContainerView")));
        SBXHideView_3e4c4(SBXMsg(self, NSSelectorFromString(@"controlCenterGlyphContainerView")));
        SBXHideView_3e4c4(SBXMsg(self, NSSelectorFromString(@"controlCenterTutorsContainerView")));
    }
}
%end
%end

// segment=SpringBoard gate=hideLockScreenControlCenterGrabber
%group G122_SBControlCenterController
%hook SBControlCenterController
- (BOOL)_shouldShowGrabberOnFirstSwipe { // IMP 0x243d4 orig 0x74ea0
    if (sb_hideLockScreenControlCenterGrabber) return NO;
    return %orig;
}
// IMP 0x243f4 (reconstructed, see analysis/reconstruction/)
- (BOOL)grabberTongue:(id)arg1 shouldShowTongueOnFirstSwipeWithEdgeLocation:(double)arg2 {
    if (sb_hideLockScreenControlCenterGrabber) return NO;
    return %orig(arg1, arg2);
}
%end
%end





// segment=SpringBoard gate=openAppsAsPad
%group G127_SBFluidSwitcherViewController
%hook SBFluidSwitcherViewController
- (BOOL)isDevicePad { // IMP 0x24b5c orig 0x74f00
    if (sb_openAppsAsPad) return YES;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=forceZoomToSystemAperture
%group G128_SBSwitcherModifier
%hook SBSwitcherModifier
// IMP 0x24b7c (reconstructed, see analysis/reconstruction/)
- (BOOL)shouldZoomToSystemApertureForEvent:(id)arg1 activeLayout:(id)arg2 {
    if (sb_forceZoomToSystemAperture) return YES;
    return %orig(arg1, arg2);
}
%end
%end


// segment=SpringBoard gate=disconnectWiFiBT
%group G130_BluetoothManager
%hook BluetoothManager
// IMP 0x24c70 (reconstructed, see analysis/reconstruction/)
- (void)bluetoothStateActionWithCompletion:(id)arg1 {
    if (!sb_disconnectWiFiBT) { %orig(arg1); return; }
    int state = 0;
    @try { state = [[self valueForKey:@"_state"] intValue]; } @catch (NSException *e) { state = 0; }
    if (state == 3) { @try { [self setValue:@5 forKey:@"_state"]; } @catch (NSException *e) {} }
    %orig(arg1);
    if (state == 3) {
        @try { [self setValue:@3 forKey:@"_state"]; } @catch (NSException *e) {}
        [self setPowered:NO];
        SBXMsgVoidId(self, NSSelectorFromString(@"postNotification:"), @"BluetoothStateChangedNotification");
    }
}
%end
%end

// segment=SpringBoard gate=disconnectWiFiBT
%group G131_WFControlCenterStateMonitor
%hook WFControlCenterStateMonitor
// IMP 0x24db4 (reconstructed, see analysis/reconstruction/)
- (BOOL)_airplaneModeEnabled {
    if (sb_disconnectWiFiBT &&
        [objc_getAssociatedObject(self, kSBXAirplaneOverrideKey_73550) boolValue]) return YES;
    return %orig;
}
// IMP 0x24e80 (reconstructed, see analysis/reconstruction/)
- (void)performAction:(id)arg1 {
    if (!sb_disconnectWiFiBT) { %orig(arg1); return; }
    objc_setAssociatedObject(self, kSBXAirplaneOverrideKey_73550, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(arg1);
    objc_setAssociatedObject(self, kSBXAirplaneOverrideKey_73550, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end
%end


// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G133_SBFloatingDockController
%hook SBFloatingDockController
+ (BOOL)isFloatingDockSupported { // IMP 0x24fd8 orig 0x74f70
    if (sb_iPadFloatingDockEnabled) return YES;
    return %orig;
}
// IMP 0x25130 (reconstructed, see analysis/reconstruction/)
- (id)initWithWindowScene:(id)arg1 iconController:(id)arg2 {
    id result = %orig(arg1, arg2);
    if (result) sbx_floatingDockController_744c0 = result;
    return result;
}
// IMP 0x251fc (reconstructed, see analysis/reconstruction/)
- (id)floatingDockWindow {
    id window = %orig;
    sbx_floatingDockController_744c0 = self;
    return window;
}
// IMP 0x252c4 (reconstructed, see analysis/reconstruction/)
- (double)translationFromFullyPresentedFrame {
    if (sb_iPadFloatingDockEnabled && SBXShouldHideFloatingDock_46694(self)) return 0;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G134_SBFloatingDockBehaviorAssertion
%hook SBFloatingDockBehaviorAssertion
// IMP 0x24ff8 (reconstructed, see analysis/reconstruction/)
- (BOOL)gesturePossible {
    if (sb_iPadFloatingDockEnabled && !sb_iPadFloatingDockShowInApps) return NO;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G135__SBGridFloorSwitcherModifier
%hook _SBGridFloorSwitcherModifier
// IMP 0x25028 (reconstructed, see analysis/reconstruction/)
- (BOOL)isSwitcherWindowVisible {
    BOOL result = %orig;
    if (sb_iPadFloatingDockEnabled && sb_iPadFloatingDockShowInSwitcher && result)
        SBXSetFloatingDockPresented_46524(NO);
    return result;
}
// IMP 0x25080 (reconstructed, see analysis/reconstruction/)
- (id)appLayoutToScrollToBeforeTransitioning {
    id result = %orig;
    if (sb_iPadFloatingDockEnabled && sb_iPadFloatingDockShowInSwitcher && result)
        SBXSetFloatingDockPresented_46524(YES);
    return result;
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G136_SBDeckSwitcherModifier
%hook SBDeckSwitcherModifier
// IMP 0x250f0 (reconstructed, see analysis/reconstruction/)
- (BOOL)shouldConfigureInAppDockHiddenAssertion {
    BOOL result = %orig;
    return result || (sb_iPadFloatingDockEnabled && !sb_iPadFloatingDockShowInSwitcher);
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G137_SBFloatingDockViewController
%hook SBFloatingDockViewController
// IMP 0x25258 (reconstructed, see analysis/reconstruction/)
- (double)translationFromFullyPresentedFrame {
    if (sb_iPadFloatingDockEnabled && SBXShouldHideFloatingDock_46694(self)) return 0;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G138_SBFloatingDockDefaults
%hook SBFloatingDockDefaults
// IMP 0x25330 (reconstructed, see analysis/reconstruction/)
- (BOOL)recentsEnabled {
    if (sb_iPadFloatingDockEnabled)
        return sb_iPadFloatingDockContent == 0 || sb_iPadFloatingDockContent == 2;
    return %orig;
}
// IMP 0x2535c (reconstructed, see analysis/reconstruction/)
- (void)setRecentsEnabled:(BOOL)arg1 {
    if (sb_iPadFloatingDockEnabled)
        arg1 = (sb_iPadFloatingDockContent == 0 || sb_iPadFloatingDockContent == 2);
    %orig(arg1);
}
// IMP 0x25388 (reconstructed, see analysis/reconstruction/)
- (BOOL)appLibraryEnabled {
    if (sb_iPadFloatingDockEnabled)
        return !sb_disableAppLibrary &&
               (sb_iPadFloatingDockContent == 1 || sb_iPadFloatingDockContent == 2);
    return %orig;
}
// IMP 0x253c4 (reconstructed, see analysis/reconstruction/)
- (void)setAppLibraryEnabled:(BOOL)arg1 {
    if (sb_iPadFloatingDockEnabled)
        arg1 = !sb_disableAppLibrary &&
               (sb_iPadFloatingDockContent == 1 || sb_iPadFloatingDockContent == 2);
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G139_SBFloatingDockView
%hook SBFloatingDockView
// IMP 0x253fc (reconstructed, see analysis/reconstruction/)
- (void)updateDividerVisualStyling {
    if (sb_iPadFloatingDockEnabled && sb_iPadFloatingDockHideSeparator) return;
    %orig;
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G140_SBIconListView
%hook SBIconListView
// IMP 0x25428 (reconstructed, see analysis/reconstruction/)
- (NSInteger)maximumIconCount {
    if (sb_iPadFloatingDockEnabled &&
        [SBXMsg(self, NSSelectorFromString(@"iconLocation")) isEqualToString:@"SBIconLocationDock"])
        return sb_iPadFloatingDockIconCount;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G141_SBFloatingDockSuggestionsModel
%hook SBFloatingDockSuggestionsModel
// IMP 0x254dc (reconstructed, see analysis/reconstruction/)
- (NSInteger)maxSuggestions {
    if (sb_iPadFloatingDockEnabled) return sb_iPadFloatingDockRecentCount;
    return %orig;
}
// IMP 0x25500 (reconstructed, see analysis/reconstruction/)
- (BOOL)recentDisplayItemsController:(id)arg1 shouldAddItem:(id)arg2 {
    if (sb_iPadFloatingDockEnabled) {
        id obj = (SBXSel_72008 && [self respondsToSelector:SBXSel_72008]) ? [self performSelector:SBXSel_72008] : nil;
        if (SBXSel_72768 && [obj respondsToSelector:SBXSel_72768] &&
            (BOOL)(uintptr_t)[obj performSelector:SBXSel_72768]) return NO;
    }
    return %orig(arg1, arg2);
}
// IMP 0x25680 (reconstructed, see analysis/reconstruction/)
- (id)initWithMaximumNumberOfSuggestions:(NSInteger)arg1 iconController:(id)arg2 recentsController:(id)arg3 recentsDataStore:(id)arg4 recentsDefaults:(id)arg5 floatingDockDefaults:(id)arg6 appSuggestionManager:(id)arg7 analyticsClient:(id)arg8 applicationController:(id)arg9 {
    if (sb_iPadFloatingDockEnabled) arg1 = sb_iPadFloatingDockRecentCount;
    return %orig(arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9);
}
// IMP 0x256b4 (reconstructed, see analysis/reconstruction/)
- (id)initWithMaximumNumberOfSuggestions:(NSInteger)arg1 iconController:(id)arg2 recentsController:(id)arg3 recentsDataStore:(id)arg4 recentsDefaults:(id)arg5 floatingDockDefaults:(id)arg6 appSuggestionManager:(id)arg7 applicationController:(id)arg8 {
    if (sb_iPadFloatingDockEnabled) arg1 = sb_iPadFloatingDockRecentCount;
    return %orig(arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8);
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G142_SBFloatingDockSuggestionsViewController
%hook SBFloatingDockSuggestionsViewController
// IMP 0x25638 (reconstructed, see analysis/reconstruction/)
- (id)initWithNumberOfRecents:(NSInteger)arg1 iconController:(id)arg2 applicationController:(id)arg3 layoutStateTransitionCoordinator:(id)arg4 suggestionsModel:(id)arg5 iconViewProvider:(id)arg6 {
    if (sb_iPadFloatingDockEnabled) arg1 = sb_iPadFloatingDockRecentCount;
    return %orig(arg1, arg2, arg3, arg4, arg5, arg6);
}
%end
%end

// segment=SpringBoard gate=iPadFloatingDockEnabled
%group G143_SBRecentDisplayItemsController
%hook SBRecentDisplayItemsController
// IMP 0x2565c (reconstructed, see analysis/reconstruction/)
- (id)initWithRemovalPersonality:(id)arg1 movePersonality:(id)arg2 transitionFromSources:(id)arg3 maxDisplayItems:(NSInteger)arg4 eventSource:(id)arg5 applicationController:(id)arg6 {
    if (sb_iPadFloatingDockEnabled) arg4 = sb_iPadFloatingDockRecentCount;
    return %orig(arg1, arg2, arg3, arg4, arg5, arg6);
}
%end
%end

// segment=SpringBoard gate=doubleTapToLock
%group G144_CSCoverSheetViewController
%hook CSCoverSheetViewController
// IMP 0x256e0 (reconstructed, see analysis/reconstruction/)
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    sbx_coverSheetVC_743f0 = self;
    if (sb_doubleTapToLock && !sb_doubleTapToLockExcludeLockScreen)
        SBXInstallTapGestureOnView([self view], @"SBLockScreenDoubleTapLockGestureTarget",
                                   @"handleLockScreenDoubleTapToLock:", 2, 1);
    else
        SBXRemoveTapGestureFromVC(self, @"SBLockScreenDoubleTapLockGestureTarget");
}
// IMP 0x25794 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews {
    %orig;
    sbx_coverSheetVC_743f0 = self;
    if (sb_doubleTapToLock && !sb_doubleTapToLockExcludeLockScreen)
        SBXInstallTapGestureOnView([self view], @"SBLockScreenDoubleTapLockGestureTarget",
                                   @"handleLockScreenDoubleTapToLock:", 2, 1);
}
// IMP 0x25838 (reconstructed, see analysis/reconstruction/)
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 {
    sbx_passcodeVisible_75778 = arg1;
    %orig(arg1, arg2);
}
// IMP 0x2584c (reconstructed, see analysis/reconstruction/)
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 completion:(id /*block*/)arg3 {
    sbx_passcodeVisible_75778 = arg1;
    %orig(arg1, arg2, arg3);
}
// IMP 0x25860 (reconstructed, see analysis/reconstruction/)
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 forceBiometricPresentation:(BOOL)arg3 completion:(id /*block*/)arg4 {
    sbx_passcodeVisible_75778 = arg1;
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=doubleTapToLock
%group G145_CSPasscodeViewController
%hook CSPasscodeViewController
// IMP 0x25874 (reconstructed, see analysis/reconstruction/)
- (void)viewWillAppear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = YES;
    %orig(arg1);
}
// IMP 0x2588c (reconstructed, see analysis/reconstruction/)
- (void)viewDidAppear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = YES;
    %orig(arg1);
}
// IMP 0x258a4 (reconstructed, see analysis/reconstruction/)
- (void)viewWillDisappear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = NO;
    %orig(arg1);
}
// IMP 0x258b8 (reconstructed, see analysis/reconstruction/)
- (void)viewDidDisappear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = NO;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G146_NCNotificationMasterList
%hook NCNotificationMasterList
// IMP 0x258cc (reconstructed, see analysis/reconstruction/)
- (id)init {
    id result = %orig;
    if (result) sbx_masterList_74408 = result;
    return result;
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G147_NCNotificationStructuredListViewController
%hook NCNotificationStructuredListViewController
// IMP 0x25910 (reconstructed, see analysis/reconstruction/)
- (id)init {
    id result = %orig;
    if ([result isKindOfClass:[NCNotificationStructuredListViewController class]])
        sbx_notifListVC_74400 = result;
    return result;
}
// IMP 0x25980 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLoad {
    %orig;
    sbx_notifListVC_74400 = self;
    if ([self respondsToSelector:@selector(masterList)]) {
        id masterList = [self masterList];
        if (masterList) sbx_masterList_74408 = masterList;
    }
}
// IMP 0x25a48 (reconstructed, see analysis/reconstruction/)
- (void)setMasterList:(id)arg1 {
    %orig(arg1);
    if (arg1) sbx_masterList_74408 = arg1;
}
%end
%end

// 锁屏底部圆角:此前只有设置项/全局、无 hook,功能失效;在常驻 cover sheet 组补齐
static void SBXApplyLockScreenBottomCorners(id vc) {
    UIView *view = SBXMsg(vc, @selector(view));
    if (!view) return;
    CALayer *layer = [view layer];
    if (sb_lockScreenBottomCornersEnabled && sb_lockScreenBottomCornerRadius > 0) {
        [layer setCornerRadius:sb_lockScreenBottomCornerRadius];
        [layer setMaskedCorners:kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
        [layer setMasksToBounds:YES];
    } else if ([layer cornerRadius] != 0 && [layer maskedCorners] == (kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner)) {
        [layer setCornerRadius:0];
        [layer setMasksToBounds:NO];
    }
}

// segment=SpringBoard gate=(常驻)
%group G148_CSCoverSheetViewController
%hook CSCoverSheetViewController
// IMP 0x25ad4 (reconstructed, see analysis/reconstruction/)
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    sbx_coverSheetVC2_743f8 = self;
    if (sb_twoFingerDoubleTapClearNotifications)
        SBXInstallTwoFingerClearOnView_375a4([self view]);
    else
        SBXRemoveTwoFingerClear_37798(self);
}
// IMP 0x25b80 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews {
    %orig;
    sbx_coverSheetVC2_743f8 = self;
    SBXApplyLockScreenBottomCorners(self);
    if (sb_twoFingerDoubleTapClearNotifications)
        SBXInstallTwoFingerClearOnView_375a4([self view]);
}
// IMP 0x25c14 (reconstructed, see analysis/reconstruction/)
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 {
    sbx_passcodeVisible_75778 = arg1;
    %orig(arg1, arg2);
}
// IMP 0x25c28 (reconstructed, see analysis/reconstruction/)
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 completion:(id /*block*/)arg3 {
    sbx_passcodeVisible_75778 = arg1;
    %orig(arg1, arg2, arg3);
}
// IMP 0x25c3c (reconstructed, see analysis/reconstruction/)
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 forceBiometricPresentation:(BOOL)arg3 completion:(id /*block*/)arg4 {
    sbx_passcodeVisible_75778 = arg1;
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G149_CSPasscodeViewController
%hook CSPasscodeViewController
// IMP 0x25c50 (reconstructed, see analysis/reconstruction/)
- (void)viewWillAppear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = YES;
    %orig(arg1);
}
// IMP 0x25c68 (reconstructed, see analysis/reconstruction/)
- (void)viewDidAppear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = YES;
    %orig(arg1);
}
// IMP 0x25c80 (reconstructed, see analysis/reconstruction/)
- (void)viewWillDisappear:(BOOL)arg1 {
    sbx_passcodeVisible_75778 = NO;
    %orig(arg1);
}
// IMP 0x25c94 (reconstructed, see analysis/reconstruction/)
- (void)viewDidDisappear:(BOOL)arg1 {
    %orig(arg1);
    sbx_passcodeVisible_75778 = NO;
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G150_SBFTapToWakeGestureRecognizer
%hook SBFTapToWakeGestureRecognizer
// IMP 0x25cbc (reconstructed, see analysis/reconstruction/)
- (BOOL)_isTapEvent:(id)arg1 {
    BOOL orig = %orig(arg1);
    if (!sb_doubleTapLockScreenWake) return orig;
    if (!orig) return NO;
    NSTimeInterval now = CACurrentMediaTime();
    BOOL isDouble = (now - sbx_lastTapTime_758f8) <= SBXConst_5b160;
    sbx_lastTapTime_758f8 = now;
    return isDouble;
}
%end
%end








// segment=SpringBoard gate=noLockAfterRespring
%group G158_SBBootDefaults
%hook SBBootDefaults
- (BOOL)dontLockAfterCrash { // IMP 0x2673c orig 0x75178
    if (sb_noLockAfterRespring) return YES;
    return %orig;
}
%end
%end


// segment=SpringBoard gate=springBoardRestartAnimation
%group G160_SBHUnlockSettings
%hook SBHUnlockSettings
// IMP 0x2677c (reconstructed, see analysis/reconstruction/)
- (void)setDefaultValues {
    %orig;
    if (!sb_springBoardRestartAnimation) return;
    id settings = SBXMsg(self, NSSelectorFromString(@"centralAnimationSettings"));
    if (settings) {
        SEL stiff = NSSelectorFromString(@"setStiffness:");
        if ([settings respondsToSelector:stiff])
            ((void (*)(id, SEL, double))objc_msgSend)(settings, stiff, SBXConst_5b190);
        SEL damp = NSSelectorFromString(@"setDamping:");
        if ([settings respondsToSelector:damp])
            ((void (*)(id, SEL, double))objc_msgSend)(settings, damp, SBXConst_5b198);
    }
}
%end
%end





// segment=SpringBoard gate=(常驻)
%group G173_STUIStatusBarCellularNetworkTypeView
%hook STUIStatusBarCellularNetworkTypeView
// IMP 0x27ee4 (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 prefixLength:(NSInteger)arg2 withStyleAttributes:(id)arg3 forType:(NSInteger)arg4 animated:(BOOL)arg5 { // prefixLength/forType 为整数,写 id 会被 ARC retain
    BOOL force5GA = sb_force5GAStatusBar && SBHelper_0x480b8(arg1);
    %orig(arg1, arg2, arg3, arg4, arg5);
    id stringView = SBXMsg(self, NSSelectorFromString(@"stringView"));
    if (force5GA) SBHelper_0x48354(stringView); // 文本改写为 5GA
    NSLayoutConstraint *width = objc_getAssociatedObject(self, sb_5gaWidthKey);
    if (force5GA) {
        id attributed = SBXMsg(stringView, @selector(attributedText));
        if (!attributed) return;
        SBXMsgVoidBool(SBXMsg(self, NSSelectorFromString(@"widthConstraint")), @selector(setActive:), NO);
        if (!width) {
            width = [NSLayoutConstraint constraintWithItem:self attribute:NSLayoutAttributeWidth
                relatedBy:NSLayoutRelationEqual toItem:nil attribute:NSLayoutAttributeNotAnAttribute
                multiplier:1.0 constant:0];
            [width setPriority:1000]; // fmov s0,0x447a0000=1000.0
            objc_setAssociatedObject(self, sb_5gaWidthKey, width, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [width setConstant:[attributed size].width * SBConst_0x5b1a8]; // __const 0x5b1a8=0.9(原包读回)
        [width setActive:YES];
    } else if (width) {
        [width setActive:NO];
        SBXMsgVoidBool(SBXMsg(self, NSSelectorFromString(@"widthConstraint")), @selector(setActive:), YES);
    }
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G174_STUIStatusBarStringView
%hook STUIStatusBarStringView
// IMP 0x28198 (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 { %orig(arg1); SBHelper_0x48354(self); }
// IMP 0x28218 (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 { %orig(arg1); SBHelper_0x48354(self); }
%end
%end






// segment=SpringBoard gate=hideVPNFlyInAnimation
%group G180__UIStatusBarIndicatorVPNItem
%hook _UIStatusBarIndicatorVPNItem
// IMP 0x29188 (reconstructed, see analysis/reconstruction/)
- (id)imageNameForUpdate:(id)arg1 {
    if (sb_hideVPNFlyInAnimation) return nil;
    return %orig(arg1);
}
// IMP 0x29228 (reconstructed, see analysis/reconstruction/)
- (id)systemImageNameForUpdate:(id)arg1 {
    if (sb_hideVPNFlyInAnimation) return nil;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=hideVPNFlyInAnimation
%group G181_STUIStatusBarItem
%hook STUIStatusBarItem
// IMP 0x292c8 (reconstructed, see analysis/reconstruction/)
- (BOOL)canEnableDisplayItem:(id)arg1 fromData:(id)arg2 {
    if (!sb_hideVPNFlyInAnimation) return %orig(arg1, arg2);
    NSString *cls = NSStringFromClass([arg1 class]);
    if ([cls containsString:@"VPN"] || [cls containsString:@"Vpn"]) return NO; // VPN 条目类直接禁用(飞入动画源)
    if (!SBHelper_0x4921c(SBHelper_0x49190(arg1))) {
        // 非 VPN 相关条目:再查其子条目集合,含 CCUI/VPN 者禁用
        id items = SBHelper_0x49190(arg1);
        if (items && ![NSStringFromClass([items class]) containsString:@"CCUI"]) {
            if ([items isKindOfClass:[NSArray class]] || [items isKindOfClass:[NSSet class]])
                for (id sub in items) if (SBHelper_0x4921c(sub)) return NO;
        }
        return %orig(arg1, arg2);
    }
    return NO;
}
%end
%end







// segment=SpringBoard gate=hideStatusBarBreadcrumb
%group G188_SBDeviceApplicationSceneStatusBarBreadcrumbProvider
%hook SBDeviceApplicationSceneStatusBarBreadcrumbProvider
// IMP 0x29a3c (reconstructed, see analysis/reconstruction/)
+ (BOOL)_shouldAddBreadcrumbToActivatingSceneEntity:(id)arg1 sceneHandle:(id)arg2 withTransitionContext:(id)arg3 {
    if (sb_hideStatusBarBreadcrumb) return NO; // 返回 BOOL,写 id 会被 ARC retain 枚举值
    return %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=touch3DAcceleration
%group G189_UIContextMenuInteraction
%hook UIContextMenuInteraction
// IMP 0x29b14 (reconstructed, see analysis/reconstruction/)
- (NSInteger)activationStyleForClickPresentationInteraction:(id)arg1 { // 返回枚举,写 id 会被 ARC retain 枚举值 2 致卡注销(ips 实锤)
    if (sb_touch3DAcceleration && [[self view] isKindOfClass:objc_getClass("SBIconView")])
        return 2; // 立即激活样式(枚举值 2)
    return %orig(arg1);
}
// IMP 0x29bf0 (reconstructed, see analysis/reconstruction/)
- (NSInteger)_clickPresentationInteractionEnded:(id)arg1 forPresentation:(id)arg2 reason:(long)arg3 { // 返回值非对象,避免 ARC retain
    NSInteger result = %orig(arg1, arg2, arg3);
    if (sb_touch3DAcceleration && [[self view] isKindOfClass:objc_getClass("SBIconView")]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // block invoke 0x49374:对 self.view 做高亮复位(细节见 5.8 同类逻辑)
            [[self view] setHighlighted:NO];
        });
    }
    return result;
}
// IMP 0x29d48 (reconstructed, see analysis/reconstruction/)
- (void)_performCleanupForConfigurationWithIdentifier:(id)arg1 {
    %orig(arg1);
    if (!sb_touch3DAcceleration) return;
    id view = [self view];
    if (![view isKindOfClass:objc_getClass("SBIconView")]) return;
    // 两次取 view 判定后清高亮(反汇编重复 view/isKindOfClass 两轮)
    [[self view] setHighlighted:NO];
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G190_CCUIContinuousSliderView
%hook CCUIContinuousSliderView
// IMP 0x29e74 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews { %orig; SBHelper_0x390d8(self); }
// IMP 0x29eb4 (reconstructed, see analysis/reconstruction/)
- (void)_handleValueChangeGestureRecognizer:(id)arg1 { %orig(arg1); SBHelper_0x390d8(self); }
// IMP 0x29f34 (reconstructed, see analysis/reconstruction/)
- (void)setValue:(float)arg1 { %orig(arg1); SBHelper_0x390d8(self); } // value 为 float,写 id 会被 ARC retain 垃圾寄存器致卡注销(ips 实锤)
// IMP 0x29fb4 (reconstructed, see analysis/reconstruction/)
- (void)_handleFluidSliderInteractionUpdate:(id)arg1 { %orig(arg1); SBHelper_0x390d8(self); }
// IMP 0x2a034 (reconstructed, see analysis/reconstruction/)
- (void)setValue:(float)arg1 animated:(BOOL)arg2 { %orig(arg1, arg2); SBHelper_0x390d8(self); } // value 为 float,同上
%end
%end

// G191 与 G190 同类同方法 layoutSubviews,重复 hook 会让百分比 helper 跑两遍,已删除

// segment=SpringBoard gate=(常驻)
%group G192_SBCoverSheetPrimarySlidingViewController
%hook SBCoverSheetPrimarySlidingViewController
// IMP 0x2a074 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews { %orig; SBHelper_0x394d8(self); }
%end
%end













// segment=SpringBoard gate=(常驻)
%group G207_SBIconLegibilityLabelView
%hook SBIconLegibilityLabelView
// IMP 0x2b720 (reconstructed, see analysis/reconstruction/)
- (void)updateIconLabelWithSettings:(id)arg1 imageParameters:(id)arg2 {
    %orig(SBHelper_0x4a420(arg1), arg2); // settings 副本去掉标签阴影
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G208_SBIconSimpleLabelView
%hook SBIconSimpleLabelView
// IMP 0x2b7d4 (reconstructed, see analysis/reconstruction/)
- (void)updateIconLabelWithSettings:(id)arg1 imageParameters:(id)arg2 {
    %orig(SBHelper_0x4a420(arg1), arg2);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G209_SBIconDotLabelAccessoryView
%hook SBIconDotLabelAccessoryView
// IMP 0x2b888 (reconstructed, see analysis/reconstruction/)
- (id)initWithFrame:(CGRect)arg1 {
    self = %orig(arg1);
    if (self) SBHelper_0x4a52c(self);
    return self;
}
// IMP 0x2b8d0 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToSuperview { %orig; SBHelper_0x4a52c(self); }
// IMP 0x2b910 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews { %orig; SBHelper_0x4a52c(self); }
// IMP 0x2b950 (reconstructed, see analysis/reconstruction/)
- (void)prepareForReuse { %orig; SBHelper_0x4a52c(self); }
// IMP 0x2b990 (reconstructed, see analysis/reconstruction/)
- (void)updateWithLegibilitySettings:(id)arg1 labelFont:(id)arg2 {
    %orig(arg1, arg2);
    SBHelper_0x4a52c(self);
}
// IMP 0x2ba34 (reconstructed, see analysis/reconstruction/)
- (void)updateWithBaseImage:(id)arg1 legibilitySettings:(id)arg2 {
    %orig(arg1, arg2);
    SBHelper_0x4a52c(self);
}
// IMP 0x2bad8 (reconstructed, see analysis/reconstruction/)
- (void)setHidden:(BOOL)arg1 {
    if (sb_hideIconDotLabels && SBHelper_0x4a5ac(self)) arg1 = YES;
    %orig(arg1);
}
// IMP 0x2bb58 (reconstructed, see analysis/reconstruction/)
- (void)setAlpha:(double)arg1 {
    if (sb_hideIconDotLabels && SBHelper_0x4a5ac(self)) arg1 = 0;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G210_SBUIController
%hook SBUIController
// IMP 0x2bbd8 (reconstructed, see analysis/reconstruction/)
- (void)activateApplication:(id)arg1 fromIcon:(id)arg2 location:(long)arg3 activationSettings:(id)arg4 actions:(id)arg5 {
    Class cls = NSClassFromString(@"SBIconController");
    id iconController = [cls respondsToSelector:@selector(sharedInstance)] ? [cls sharedInstance] : nil; // selref 推断
    id folderController = SBXMsg(iconController, NSSelectorFromString(@"_openFolderController"));
    BOOL closeFolder = sb_closeFolderAfterAppLaunch && folderController != nil;
    sb_folderBlurSuppressed = closeFolder; // 0x7d930
    if (closeFolder && [folderController respondsToSelector:@selector(setBackgroundBlurEnabled:)])
        [folderController setBackgroundBlurEnabled:YES];
    %orig(arg1, arg2, arg3, arg4, arg5);
    if (!closeFolder) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        // 原版 block 0x4a650:folderController isOpen 才经 iconManager 关闭
        if (SBXMsgBool(folderController, NSSelectorFromString(@"isOpen"))) {
            id iconManager = SBXMsg(iconController, NSSelectorFromString(@"iconManager"));
            if ([iconManager respondsToSelector:@selector(closeFolderAnimated:withCompletion:)])
                [iconManager closeFolderAnimated:NO withCompletion:nil];
        }
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        sb_folderBlurSuppressed = NO; // 全局 block 0x68e40 推断为复位
    });
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G211_SBFolderController
%hook SBFolderController
// IMP 0x2bec0 (reconstructed, see analysis/reconstruction/)
- (void)setBackgroundBlurEnabled:(BOOL)arg1 { %orig(arg1 || sb_folderBlurSuppressed); }
%end
%end

// segment=SpringBoard gate=gracefulCloseFolder
%group G212_SBFolderContainerView
%hook SBFolderContainerView
// IMP 0x2bee0 (reconstructed, see analysis/reconstruction/)
- (id)initWithFolderView:(id)arg1 {
    self = %orig(arg1);
    if (self) SBHelper_0x4a730(self); // 装优雅关闭 tap 手势
    return self;
}
// IMP 0x2bf28 (reconstructed, see analysis/reconstruction/)
- (id)initWithFrame:(CGRect)arg1 {
    self = %orig(arg1);
    if (self) SBHelper_0x4a730(self);
    return self;
}
// IMP 0x2bf70 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews { %orig; SBHelper_0x4a730(self); }
%end
%end


// segment=SpringBoard gate=saveIconLayout
%group G214_SBDefaultIconModelStore
%hook SBDefaultIconModelStore
// IMP 0x2c370 (reconstructed, see analysis/reconstruction/)
- (id)loadCurrentIconState:(NSError **)arg1 { // arg1 为 NSError** 出参,写 id 会被 ARC retain 栈地址致 SpringBoard 启动崩溃
    id state = %orig(arg1);
    if (!sb_saveIconLayout) return state;
    NSMutableDictionary *saved = SBHelper_0x4afa8();
    if (!saved[@"IconOrder"] && state) {
        saved[@"IconOrder"] = state;
        SBHelper_0x4b084(saved);
    }
    if (!state && saved[@"IconOrder"]) return saved[@"IconOrder"]; // 系统布局丢失时用存档恢复,不能只存不恢复
    return state;
}
// IMP 0x2c458 (reconstructed, see analysis/reconstruction/)
- (BOOL)saveCurrentIconState:(id)arg1 error:(NSError **)arg2 { // arg2 为 NSError** 出参(ips: objc_retain 栈地址 x20 崩溃)
    if (sb_saveIconLayout && arg1) {
        NSMutableDictionary *saved = SBHelper_0x4afa8();
        saved[@"IconOrder"] = arg1;
        SBHelper_0x4b084(saved);
    }
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=enableFolder4x4
%group G215_SBIconListFlowLayout
%hook SBIconListFlowLayout
// IMP 0x2c51c (reconstructed, see analysis/reconstruction/)
- (long)numberOfRowsForOrientation:(long)arg1 {
    long rows = %orig(arg1);
    if (sb_enableFolder4x4 && rows == 3) rows = 4;
    return rows;
}
// IMP 0x2c554 (reconstructed, see analysis/reconstruction/)
- (long)numberOfColumnsForOrientation:(long)arg1 {
    long cols = %orig(arg1);
    if (sb_enableFolder4x4 && cols == 3) cols = 4;
    return cols;
}
- (long)maximumIconCount { // IMP 0x2c58c orig 0x75598
    if (sb_enableFolder4x4) return 32;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=enableFolder4x4
%group G216_SBFloatyFolderView
%hook SBFloatyFolderView
// IMP 0x2c5ac (reconstructed, see analysis/reconstruction/)
- (CGRect)_frameForScalingView {
    CGRect frame = %orig;
    if (!sb_enableFolder4x4) return frame;
    CGRect screen = [[UIScreen mainScreen] bounds];
    frame.size.width += -30.0;
    frame.origin.x = (screen.size.width - frame.size.width) / 2; // 先改宽再居中
    frame.origin.y += 15.0;
    return frame;
}
- (BOOL)_shouldConvertToMultipleIconListsInLandscapeOrientation { // IMP 0x2c674 orig 0x755a8
    if (sb_enableFolder4x4) return NO;
    return %orig;
}
// IMP 0x2c694 (reconstructed, see analysis/reconstruction/)
- (void)setCornerRadius:(double)arg1 { %orig(arg1); }
%new - (CGSize)folderSize { // IMP 0x2c654 ctor 0x16480
    // 仅宽度分量:enableFolder4x4 时返回 __const 0x5b1b8=450.0(原包读回),高度恒 0
    return CGSizeMake(sb_enableFolder4x4 ? SBConst_0x5b1b8 : 0, sb_enableFolder4x4 ? SBConst_0x5b1b8 : 0);
}
%end
%end

// segment=SpringBoard gate=enableFolder4x4
%group G217_SBFolderBackgroundView
%hook SBFolderBackgroundView
+ (double)cornerRadiusToInsetContent { // IMP 0x2c6a0 orig 0x755b8
    if (sb_enableFolder4x4) return 30.0;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=enableFolder4x4
%group G218__SBIconGridWrapperView
%hook _SBIconGridWrapperView
// IMP 0x2c6c0 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (!sb_enableFolder4x4) return;
    double scale = sb_folderPreviewIconScale;
    if (scale == 1.0) scale = 1.0; // 反汇编 fcmp 后 fcsel,等价钳制
    CGAffineTransform t = CGAffineTransformMakeScale(scale, scale);
    if (!CGAffineTransformEqualToTransform([self transform], t)) [self setTransform:t];
}
%end
%end














// segment=SpringBoard gate=hideLowBatteryAlert
%group G232_SBAlertItemsController
%hook SBAlertItemsController
// IMP 0x2ec28 (reconstructed, see analysis/reconstruction/)
- (void)activateAlertItem:(id)arg1 {
    if (sb_hideLowBatteryAlert && [arg1 isKindOfClass:NSClassFromString(@"SBLowPowerAlertItem")]) return;
    %orig(arg1);
}
// IMP 0x2ecdc (reconstructed, see analysis/reconstruction/)
- (void)activateAlertItem:(id)arg1 animated:(BOOL)arg2 {
    if (sb_hideLowBatteryAlert && [arg1 isKindOfClass:NSClassFromString(@"SBLowPowerAlertItem")]) return;
    %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=hideLowBatteryAlert
%group G233_SBLowPowerAlertItem
%hook SBLowPowerAlertItem
// IMP 0x2eda0 (reconstructed, see analysis/reconstruction/)
- (id)_createSystemApertureElement {
    if (sb_hideLowBatteryAlert) return nil;
    return %orig;
}
%end
%end



// segment=SpringBoard gate=fakeBatteryPercent
%group G236_SBUIController
%hook SBUIController
// IMP 0x2f188 (reconstructed, see analysis/reconstruction/)
- (double)batteryCapacityAsPercentage {
    double orig = %orig;
    int fake = sb_fakeBatteryPercent;
    if (!(fake >= 1 && fake <= 101)) (void)SBHelper_0x4d128((NSInteger)orig);
    fake = sb_fakeBatteryPercent;
    return (fake >= 1 && fake <= 101) ? fake : orig;
}
// IMP 0x2f1e0 (reconstructed, see analysis/reconstruction/)
- (float)batteryCapacity {
    float orig = %orig;
    int fake = sb_fakeBatteryPercent;
    if (!(fake >= 1 && fake <= 101)) {
        (void)SBHelper_0x4d128((NSInteger)(orig * 100.0 + 0.5));
        fake = sb_fakeBatteryPercent;
        if (fake < 1 || fake > 100) return orig;
    }
    return fake / 100.0f;
}
// IMP 0x2f268 (reconstructed, see analysis/reconstruction/)
- (void)updateBatteryState:(id)arg1 {
    %orig(arg1);
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 101) return;
    float level = [[UIDevice currentDevice] batteryLevel];
    if (level >= 0) (void)SBHelper_0x4d128((NSInteger)(level * 100.0 + 0.5));
}
%end
%end

// segment=SpringBoard gate=fakeBatteryPercent
%group G237__UIStatusBarDataBatteryEntry
%hook _UIStatusBarDataBatteryEntry
// IMP 0x2ee8c (reconstructed, see analysis/reconstruction/)
- (long)capacity {
    long orig = %orig;
    int fake = sb_fakeBatteryPercent;
    if (!(fake >= 1 && fake <= 101)) (void)SBHelper_0x4d128(orig);
    fake = sb_fakeBatteryPercent;
    return (fake >= 1 && fake <= 101) ? fake : orig;
}
// IMP 0x2eee0 (reconstructed, see analysis/reconstruction/)
- (id)detailString {
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) return [NSString stringWithFormat:@"%d%%", fake];
    return %orig;
}
%end
%end

// segment=SpringBoard gate=fakeBatteryPercent
%group G238_UIStatusBarBatteryPercentItemView
%hook UIStatusBarBatteryPercentItemView
// IMP 0x2ef58 (reconstructed, see analysis/reconstruction/)
- (void)updateForNewData:(id)arg1 actions:(NSInteger)arg2 { // actions 为位掩码整数,写 id 会被 ARC retain 小整数崩 SpringBoard
    int fake = sb_fakeBatteryPercent;
    if (!(fake >= 1 && fake <= 101)) SBHelper_0x3855c(self);
    %orig(arg1, arg2);
    if (!sb_batteryPercentViews) sb_batteryPercentViews = [NSHashTable weakObjectsHashTable];
    [sb_batteryPercentViews addObject:self];
    fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) SBHelper_0x38a7c(self);
}
// IMP 0x2f028 (reconstructed, see analysis/reconstruction/)
- (id)contentsImage {
    if (!sb_batteryPercentViews) sb_batteryPercentViews = [NSHashTable weakObjectsHashTable];
    [sb_batteryPercentViews addObject:self];
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) SBHelper_0x38a7c(self);
    return %orig;
}
// IMP 0x2f09c (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (!sb_batteryPercentViews) sb_batteryPercentViews = [NSHashTable weakObjectsHashTable];
    [sb_batteryPercentViews addObject:self];
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) SBHelper_0x38a7c(self);
    else SBHelper_0x3855c(self);
}
%end
%end

// segment=SpringBoard gate=fakeBatteryPercent
%group G239_UIDevice
%hook UIDevice
// IMP 0x2f120 (reconstructed, see analysis/reconstruction/)
- (float)batteryLevel {
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) return fake / 100.0f;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=fakeBatteryPercent
%group G240_BCBatteryDevice
%hook BCBatteryDevice
// IMP 0x2f154 (reconstructed, see analysis/reconstruction/)
- (double)percentCharge {
    double orig = %orig;
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 101) return fake;
    return orig;
}
%end
%end

// segment=SpringBoard gate=enableFolder4x4 (仅 %new,无 hook;且原类已有 maximumIconCount 时不加,0x162dc)
%group GNew_SBIconListFlowExtendedLayout
%hook SBIconListFlowExtendedLayout
%new - (unsigned long long)maximumIconCount { // IMP 0x2c300 ctor 0x16304 type Q@:
    SEL configSel = NSSelectorFromString(@"layoutConfiguration");
    id layoutConfiguration = [self respondsToSelector:configSel]
        ? ((id (*)(id, SEL))objc_msgSend)(self, configSel) : nil;
    if (!layoutConfiguration) return 0;
    SEL rowsSel = NSSelectorFromString(@"numberOfPortraitRows");
    SEL columnsSel = NSSelectorFromString(@"numberOfPortraitColumns");
    unsigned long long rows = [layoutConfiguration respondsToSelector:rowsSel]
        ? ((unsigned long long (*)(id, SEL))objc_msgSend)(layoutConfiguration, rowsSel) : 0;
    unsigned long long columns = [layoutConfiguration respondsToSelector:columnsSel]
        ? ((unsigned long long (*)(id, SEL))objc_msgSend)(layoutConfiguration, columnsSel) : 0;
    unsigned long long count = rows * columns;
    return count ? count : 16; // 取不到布局时不能返回 0 让文件夹图标数变 0
}
%end
%end

// SBXIsBrandingBadge_45b80(108B)：近似（类名确证）。
BOOL SBXIsBrandingBadge_45b80(id view) {
    return SBXIsKind(view, @"NCImageBrandingBadge") ||
           SBXClassNameContains(view, @"BrandingBadge");
}
// SBXHideBrandingBadges_4595c(548B)：近似。
void SBXHideBrandingBadges_4595c(id badgedIconView) {
    if (![badgedIconView isKindOfClass:[UIView class]]) return;
    SBXWalkSubviews(badgedIconView, ^(UIView *sub) {
        if (SBXIsBrandingBadge_45b80(sub)) {
            [sub setHidden:YES];
            [sub setAlpha:0];
        }
    });
    id badgeViews = SBXMsg(badgedIconView, NSSelectorFromString(@"badgeViews"));
    if ([badgeViews isKindOfClass:[NSArray class]]) {
        for (id badgeView in badgeViews) {
            if (SBXIsBrandingBadge_45b80(badgeView) &&
                [badgeView isKindOfClass:[UIView class]]) {
                [(UIView *)badgeView setHidden:YES];
                [(UIView *)badgeView setAlpha:0];
            }
        }
    }
}


// SBHelper_0x390d8(968B)：近似。控制中心滑杆百分比标签（%ld%% 确证）。
static void SBHelper_0x390d8(id sliderView) {
    if (![sliderView isKindOfClass:[UIView class]]) return;
    UIView *host = sliderView;
    UILabel *label = objc_getAssociatedObject(sliderView,
                                              &sbxKeySliderPercentLabel);
    if (!sb_controlCenterPercentEnabled) {
        [label setHidden:YES];
        return;
    }
    if (![label isKindOfClass:[UILabel class]]) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        [label setFont:[UIFont boldSystemFontOfSize:13.5]];
        [label setTextAlignment:NSTextAlignmentCenter];
        [label setTextColor:[UIColor whiteColor]];
        [label setUserInteractionEnabled:NO];
        [host addSubview:label];
        objc_setAssociatedObject(sliderView, &sbxKeySliderPercentLabel, label,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        static NSHashTable *sliderViews;
        if (!sliderViews) sliderViews = [NSHashTable weakObjectsHashTable];
        [sliderViews addObject:sliderView];
    }
    double value = 0;
    SEL valueSel = @selector(value);
    if ([sliderView respondsToSelector:valueSel]) {
        // value 为 float,返回值在 s0;按 id/double 读都会把浮点位当对象 retain 致崩
        value = ((float (*)(id, SEL))objc_msgSend)(sliderView, valueSel);
    }
    if (value > 1.0) value = value / 100.0;
    NSInteger percent = (NSInteger)lround(MAX(0, MIN(1, value)) * 100);
    CGRect bounds = [host bounds];
    if (bounds.size.width < 30) { [label setHidden:YES]; return; } // 收起窄条不显示(原版)
    [label setTextColor:(value > 0.5 ? [UIColor blackColor] : [UIColor whiteColor])]; // 白填充上黑字
    [label setText:[NSString stringWithFormat:@"%ld%%", (long)percent]];
    [label sizeToFit];
    [label setCenter:CGPointMake(bounds.size.width / 2, bounds.size.height / 2)];
    [label setHidden:NO];
    [host bringSubviewToFront:label];
}

// SBHelper_0x394d8(452B)：近似。锁屏滑动页子视图处理（收集/隐藏指示）。
static void SBHelper_0x394d8(id viewController) {
    if (!viewController) return;
    UIView *view = SBXMsg(viewController, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return;
    NSMutableArray *collected = [NSMutableArray array];
    for (UIView *sub in [view subviews]) [collected addObject:sub];
    id children = SBXMsg(viewController, @selector(childViewControllers));
    if ([children isKindOfClass:[NSArray class]]) {
        for (id child in children) {
            UIView *childView = SBXMsg(child, @selector(view));
            if ([childView isKindOfClass:[UIView class]])
                [collected addObject:childView];
        }
    }
    for (UIView *sub in collected) {
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"PageControl"] ||
            [name containsString:@"Grabber"] ||
            [name containsString:@"HomeAffordance"]) {
            if (sb_hideLockScreenControlCenterGrabber) {
                [sub setHidden:YES];
                [sub setAlpha:0];
            }
        }
    }
}


// ---- prefschanged 回调:Preferences->0x1a1ac,其余->0x19988 ----
static void SBPreferencesPrefsChanged(CFNotificationCenterRef center, void *observer,
                                      CFNotificationName name, const void *object,
                                      CFDictionaryRef userInfo) { // 0x1a1ac
    SBLoadPrefs();
}
static void SBPrefsChanged(CFNotificationCenterRef center, void *observer,
                           CFNotificationName name, const void *object,
                           CFDictionaryRef userInfo) { // 0x19988,1948B
    SBLoadPrefs(); // 只重读全局并刷新 UI,不补装 hook(报告 §1.4)
    dispatch_async(dispatch_get_main_queue(), ^{
        SBXRefreshIconControllerGestures_37920(); // 双击锁屏等手势开关改后立即补装/移除
        if (sbx_coverSheetVC_743f0) { // 锁屏手势同步补装/移除(原版 0x19e5c)
            if (sb_doubleTapToLock && !sb_doubleTapToLockExcludeLockScreen)
                SBXInstallTapGestureOnView([sbx_coverSheetVC_743f0 view],
                    @"SBLockScreenDoubleTapLockGestureTarget",
                    @"handleLockScreenDoubleTapToLock:", 2, 1);
            else
                SBXRemoveTapGestureFromVC(sbx_coverSheetVC_743f0,
                    @"SBLockScreenDoubleTapLockGestureTarget");
        }
        for (id v in [sb_batteryPercentViews allObjects]) {
            if (sb_fakeBatteryPercent >= 1 && sb_fakeBatteryPercent <= 100) SBHelper_0x38a7c(v);
            else SBHelper_0x3855c(v); // 未伪装时只刷新真实电量,不能把百分比写成 0%
        }
        // 其余弱表刷新清单未逐项还原(近似)
    });
}

// ---------- %ctor(对应 0xf360;分流/gate 见 main.md §1) ----------
%ctor {
    @autoreleasepool {
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
        BOOL isSpringBoard = [bundleID isEqualToString:@"com.apple.springboard"];
        BOOL isPreferences = [bundleID isEqualToString:@"com.apple.Preferences"];
        BOOL isPhotos = [bundleID isEqualToString:@"com.apple.mobileslideshow"];
        if (!isSpringBoard && !isPreferences && !isPhotos) return;
        // dpkg status 防篡改校验(0xf468):四字段全等才继续,否则不装任何 hook
        // (候选路径顺序/读文件形态为近似,batch5 §14)
        {
            NSMutableArray<NSString *> *statusPaths = [NSMutableArray array];
            NSString *jbrootStatus = SBJBRootPath(@"/var/lib/dpkg/status");
            if (jbrootStatus.length) [statusPaths addObject:jbrootStatus];
            for (NSString *path in @[@"/var/jb/var/lib/dpkg/status",
                                     @"/var/lib/dpkg/status",
                                     @"/Library/dpkg/status"])
                if (![statusPaths containsObject:path]) [statusPaths addObject:path];
            // RootHide 随机 jbroot 兜底：libroothide 未预加载时扫描 .jbroot-* 目录
            {
                NSString *bundleDir = @"/var/containers/Bundle/Application";
                for (NSString *entry in [[NSFileManager defaultManager]
                        contentsOfDirectoryAtPath:bundleDir error:nil]) {
                    if (![entry hasPrefix:@".jbroot-"]) continue;
                    NSString *p = [[bundleDir stringByAppendingPathComponent:entry]
                        stringByAppendingPathComponent:@"var/lib/dpkg/status"];
                    if (![statusPaths containsObject:p]) [statusPaths addObject:p];
                }
            }
            BOOL valid = NO;
            for (NSString *statusPath in statusPaths) {
                NSString *content = [NSString stringWithContentsOfFile:statusPath
                                                              encoding:NSUTF8StringEncoding
                                                                 error:nil];
                if (!content.length) continue;
                NSString *normalized = [content stringByReplacingOccurrencesOfString:@"\r\n"
                                                                            withString:@"\n"];
                for (NSString *paragraph in [normalized componentsSeparatedByString:@"\n\n"]) {
                    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
                    for (NSString *line in [paragraph componentsSeparatedByString:@"\n"]) {
                        if ([line hasPrefix:@" "] || [line hasPrefix:@"\t"]) continue; // 续行
                        NSRange colon = [line rangeOfString:@":"];
                        if (colon.location == NSNotFound) continue;
                        NSString *key = [line substringToIndex:colon.location];
                        NSString *value = [[line substringFromIndex:colon.location + 1]
                            stringByTrimmingCharactersInSet:
                                [NSCharacterSet whitespaceCharacterSet]];
                        if (key.length) fields[key] = value;
                    }
                    if ([fields[@"Package"] isEqualToString:@"com.wkk.systembox"] &&
                        [fields[@"Status"] isEqualToString:@"install ok installed"] &&
                        [fields[@"Author"] isEqualToString:@"wkk"] &&
                        [fields[@"Maintainer"] isEqualToString:@"wkk"]) {
                        valid = YES;
                        break;
                    }
                }
                if (valid) break;
            }
            if (!valid && isSpringBoard) return; // Photos/Preferences 沙盒可能读不到 dpkg status,不能整段失效
        }
        SBLoadPrefs();
        if (isSpringBoard) %init(GNew_SBIconListFlowExtendedLayout); // %new 常驻,maximumIconCount 按布局返回
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            isPreferences ? SBPreferencesPrefsChanged : SBPrefsChanged,
            CFSTR("com.wkk.systembox.prefschanged"), NULL,
            (CFNotificationSuspensionBehavior)4);
        if (isPhotos) {
            %init(G1_PHAssetCollection);
            %init(G2_PUDeletePhotosActionController);
            %init(G3_PXPhotoKitDeletePhotosActionController);
            %init(G4_PUOneUpBarsController);
            %init(G5_PUTabbedLibrarySettings);
            %init(G6_PXPhotoKitCollectionsDataSourceManager);
            %init(G7_PXPhotoKitCollectionsDataSourceManagerConfiguration);
            %init(G8_PXPhotosViewModel);
            %init(G9_PUUserTransformView);
            %init(G10_PXVerticalSwipeGestureRecognizerHelper);
            %init(G11_PXCuratedLibraryZoomLevelControl);
        }
        if (isPreferences) {
        }
        if (isSpringBoard) {
            %init(G27_SBSystemApertureController);
            %init(G28_SBSystemActionPreviewCoordinator);
            %init(G29_SBUIController); // hook 内判 disableLockScreenChargingWake，原版无条件装
            %init(G33_RPScreenRecorder); // gate screenRecordingDND
            %init(G34_SBRootFolderControllerConfiguration); // gate disableAppLibrary
            %init(G35_SBRootFolderView); // gate disableAppLibrary
            %init(G36_SBIconController); // gate disableAppLibrary
            %init(G42_WGShortLookStyleButton); // gate disableTodayViewEditButton
            %init(G50_SBIconController); // gate disableHomeScreenLongPress
            %init(G51_SBIconController); // gate disableOpenProtection
            %init(G52_SBIconView); // 含 %new Dock倒影方法，常驻
            %init(G53_SBHIconManager); // gate disableOpenProtection
            %init(G54_SBUIController); // gate disableOpenProtection
            %init(G57_SBFolderView); // gate hideOpenFolderTitle
            %init(G58_SBFolderTitleTextField); // gate hideOpenFolderTitle
            %init(G65_SBIconView);
            %init(G66_SBIconImageView);
            %init(G94_SBUIController); // 充电亮屏 fallback，hook 内判 disableLockScreenChargingWake
            %init(G95_SBBacklightController); // 充电亮屏 fallback，hook 内判 disableLockScreenChargingWake
            %init(G109_NCBadgedIconView); // gate hideBannerNotificationBadges
            %init(G114_SBIconListGridLayoutConfiguration);
            %init(G117_SpringBoard);
            %init(G118_CSScrollView); // gate disableLockScreenCamera
            %init(G119_SBMainDisplayPolicyAggregator); // gate disableLockScreenTodayView
            %init(G120_CSCoverSheetViewController); // gate disableLockScreenLongPress
            %init(G121_CSTeachableMomentsContainerView); // gate hideLockScreenControlCenterGrabber
            %init(G122_SBControlCenterController); // gate hideLockScreenControlCenterGrabber
            %init(G127_SBFluidSwitcherViewController);
            %init(G128_SBSwitcherModifier); // gate forceZoomToSystemAperture
            %init(G130_BluetoothManager); // gate disconnectWiFiBT
            %init(G131_WFControlCenterStateMonitor); // gate disconnectWiFiBT
            %init(G133_SBFloatingDockController); // gate iPadFloatingDockEnabled
            %init(G134_SBFloatingDockBehaviorAssertion); // gate iPadFloatingDockEnabled
            %init(G135__SBGridFloorSwitcherModifier); // gate iPadFloatingDockEnabled
            %init(G136_SBDeckSwitcherModifier); // gate iPadFloatingDockEnabled
            %init(G137_SBFloatingDockViewController); // gate iPadFloatingDockEnabled
            %init(G138_SBFloatingDockDefaults); // gate iPadFloatingDockEnabled
            %init(G139_SBFloatingDockView); // gate iPadFloatingDockEnabled
            %init(G140_SBIconListView); // gate iPadFloatingDockEnabled
            %init(G141_SBFloatingDockSuggestionsModel); // gate iPadFloatingDockEnabled
            %init(G142_SBFloatingDockSuggestionsViewController); // gate iPadFloatingDockEnabled
            %init(G143_SBRecentDisplayItemsController); // gate iPadFloatingDockEnabled
            %init(G144_CSCoverSheetViewController); // gate doubleTapToLock
            %init(G145_CSPasscodeViewController); // gate doubleTapToLock
            %init(G146_NCNotificationMasterList);
            %init(G147_NCNotificationStructuredListViewController);
            %init(G148_CSCoverSheetViewController);
            %init(G149_CSPasscodeViewController);
            %init(G150_SBFTapToWakeGestureRecognizer);
            %init(G158_SBBootDefaults); // gate noLockAfterRespring
            %init(G160_SBHUnlockSettings); // gate springBoardRestartAnimation
            %init(G173_STUIStatusBarCellularNetworkTypeView);
            %init(G174_STUIStatusBarStringView);
            %init(G180__UIStatusBarIndicatorVPNItem); // gate hideVPNFlyInAnimation
            %init(G181_STUIStatusBarItem); // gate hideVPNFlyInAnimation
            %init(G188_SBDeviceApplicationSceneStatusBarBreadcrumbProvider); // gate hideStatusBarBreadcrumb
            %init(G189_UIContextMenuInteraction); // gate touch3DAcceleration
            %init(G190_CCUIContinuousSliderView);
            %init(G192_SBCoverSheetPrimarySlidingViewController);
            %init(G207_SBIconLegibilityLabelView);
            %init(G208_SBIconSimpleLabelView);
            %init(G209_SBIconDotLabelAccessoryView);
            %init(G210_SBUIController);
            %init(G211_SBFolderController);
            %init(G212_SBFolderContainerView); // gate gracefulCloseFolder
            %init(G214_SBDefaultIconModelStore); // gate saveIconLayout
            %init(G215_SBIconListFlowLayout); // gate enableFolder4x4
            %init(G216_SBFloatyFolderView); // gate enableFolder4x4
            %init(G217_SBFolderBackgroundView); // gate enableFolder4x4
            %init(G218__SBIconGridWrapperView); // gate enableFolder4x4
            %init(G232_SBAlertItemsController); // gate hideLowBatteryAlert
            %init(G233_SBLowPowerAlertItem); // gate hideLowBatteryAlert
            %init(G236_SBUIController); // gate fakeBatteryPercent
            %init(G237__UIStatusBarDataBatteryEntry); // gate fakeBatteryPercent
            %init(G238_UIStatusBarBatteryPercentItemView); // gate fakeBatteryPercent
            %init(G239_UIDevice); // gate fakeBatteryPercent
            %init(G240_BCBatteryDevice); // gate fakeBatteryPercent
        }
    }
}
