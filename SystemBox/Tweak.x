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
static id sbx_longPressLockGesture_743c0;
static id sbx_killBackgroundGesture_743c8;

// ---- reconstruction declarations (batch1-3, helper prototypes) ----
// ---- 本批新增声明（进程/状态全局）----
static BOOL sb_isPhoneProcess;    // 0x74558,构造器按 bundleIdentifier 置位
static BOOL sb_isMessagesProcess; // 0x74559
static __thread long sb_shortcutIslandDepth; // TLS 0x74318,快捷指令上岛重入计数
static BOOL sb_dndWasActiveBeforeRecording;  // 0x75898
static BOOL sb_dndAssertionTaken;            // 0x75899
static BOOL sb_brandingBadgeSettingImage;    // 0x757a0,setImage: 重入保护
extern const void *kSBXLGlassKey;            // 0x74110
BOOL SBXLMaterialHasGlass(UIView *view, const void *key); // 0xdac0

// ---- 内部 helper 原型（命名为语义推断,地址为反汇编实址）----
NSInteger SBHalfPullActionForStartX(BOOL downward, double startX, double width); // 0x2f39c
void SBUpdateSettingsScrollIndicator(UIView *indicator);        // 0x3bf74
void SBHideSettingsSearchUI(id prefsListController);            // 0x3c2bc
UIImage *SBCustomIconImageForBundleIdentifier(NSString *bundleID, UIImage *origImage); // 0x3c45c
UIImage *SBCustomIconImage(NSString *bundleID, CGSize size);    // 0x3c578
BOOL SBIsDNDActive(void);                                       // 0x3cd54
id SBGetDNDAssertionService(void);                              // 0x3ced4
id SBValueForIvar(id object, const char *ivarName);             // 0x3ce44
BOOL SBShouldBlockHomeStatusBarPullDown(BOOL leftSide);         // 0x3cf5c
NSArray *SBOpenProtectionShortcutItems(NSArray *items, id iconView); // 0x3d198
NSString *SBOpenProtectionKeyForIconView(id iconView);          // 0x3d458
BOOL SBIsOpenProtectionEnabledForKey(NSString *key);            // 0x3d784
NSString *SBOpenProtectionKeyForFolderIcon(id folderIcon);      // 0x3d868
BOOL SBHandleOpenProtectionShortcutItem(id item, id iconView);  // 0x3dd4c
void SBOpenProtectionHaptic(void);                              // 0x3e254
BOOL SBIsApplicationOpenProtected(id application);              // 0x3e2bc
void SBClearFolderIconBackgroundView(UIView *view);             // 0x3e3a0
void SBHideFolderTitleTextField(id textField);                  // 0x3e538
id SBIconShadowThemeResource(id iconView);                      // 0x3e5e0
void SBLayoutIconShadowLayer(id iconView, CALayer *shadowLayer);// 0x3e850
BOOL SBShouldSkipIconShadow(id iconView, BOOL arg);             // 0x3ebf8
BOOL SBIconListShouldApplyShadow(id iconListView);              // 0x3edac
double SBIconShadowScale(id view);                              // 0x3ee9c
BOOL SBIsWidgetIcon(id icon);                                   // 0x3f0f8
NSString *SBIconLocationForIconView(id iconView);               // 0x3f1bc
void SBApplyIconShadow(id iconView, BOOL arg, double scale);    // 0x3f488
void SBApplyIconShadowToIconList(id iconListView, double scale);// 0x3f70c
void SBRefreshIconShadow(id iconView, BOOL arg);                // 0x3f828
id SBEnsureDockReflectionView(id iconView, const void *key);    // 0x3fa28
void SBLayoutDockReflection(id reflectionView, id iconView, id imageView,
                            UIImage *image, BOOL enabled, double spacingOffset); // 0x3fd04
void SBRemoveDockReflection(id iconView);                       // 0x3f958
BOOL SBIconViewNeedsDockReflection(id iconView);                // 0x4027c
void SBScheduleDockReflectionUpdate(id iconView);               // 0x4041c
void SBInvalidateDockReflection(id iconView);                   // 0x40740
void SBClearDockReflection(id iconView);                        // 0x40818
id SBOwningIconView(id iconImageView);                          // 0x4097c
void SBXLHandleMaterialView(UIView *view, BOOL arg);            // 0x41168
void SBXLHandleMaterialGeometry(UIView *view);                  // 0x416c4
NSArray *SBChangeIconShortcutItems(NSArray *items, id iconView);// 0x41790
BOOL SBIsChangeIconShortcutItem(id item);                       // 0x41b5c
BOOL SBHandleChangeIconShortcutItem(id item, NSString *bundleID, id iconView, BOOL arg); // 0x41c84
id SBSafePerformSelector(id object, SEL selector);              // 0x327e0
void SBUpdateNotificationCustomIcon(id lookView, id request);   // 0x429d4
void SBMarkCommunicationAvatarCustom(id avatar);                // 0x42c00
void SBApplyCustomIconToBadgedIconView(id badgedIconView);      // 0x42c84
void SBApplyCustomIconToBadgeViews(id badgedIconView);          // 0x42f78
UIImage *SBBrandingBadgeCustomImage(id badge, UIImage *image);  // 0x437f8
id SBSubordinateCustomIcon(id view, id icon);                   // 0x43978
BOOL SBIsFolderIconView(id iconView);                           // 0x4cd0c
void SBUpdateFirstAppOverlay(id folderIconImageView, BOOL arg); // 0x4b364
BOOL SBIsDockIconView(id iconView);                             // 0x35d30
id SBFindIconAccessoryView(id iconView);                        // 0x4c998
BOOL SBIsFloatingDockLocation(id iconView, NSString *location); // 0x4cbb0
BOOL SBIsRootLocation(NSString *location);                      // 0x4a974
BOOL SBIsHomeOrFolderLocation(NSString *location);              // 0x3f330
BOOL SBIsFolderLocation(NSString *location);                    // 0x4cdf0
void SBFinalizeFolderIconScale(id iconView);                    // 0x4cec8
void SBRefreshIconShadowLayout(id iconView);                    // 0x3f918
// SBIconImageInfo：4×double(d0-d3)，字段名近似
typedef struct { CGSize size; CGFloat scale; CGFloat continuousCornerRadius; } SBIconImageInfo;

// 状态全局（地址为原二进制 vmaddr）
static __thread NSInteger sbx_chargingWakeDepth;      // TLS 0x74330
static __thread NSInteger sbx_cardSwitcherDepth;      // TLS 0x74348
static BOOL sbx_passcodeVisible_75778;                // 0x75778
static BOOL sbx_ringerMuted_75768;                    // 0x75768
static BOOL sbx_vpnActive_757cc;                      // 0x757cc，名近似
static BOOL sbx_springBoardLaunched_75862;            // 0x75862
static BOOL sbx_clearButtonTapped_75858;              // 0x75858
static BOOL sbx_autoDismissScheduled1_758f1;          // 0x758f1
static BOOL sbx_autoDismissScheduled2_758f2;          // 0x758f2
static NSTimeInterval sbx_lastTapTime_758f8;          // 0x758f8
static BOOL sbx_customIconSuppressed_757a0;           // 0x757a0，名近似
static __weak id sbx_coverSheetVC_743f0, sbx_coverSheetVC2_743f8;
static __weak id sbx_notifListVC_74400, sbx_masterList_74408;
static __strong id sbx_floatingDockController_744c0, sbx_ringerControl_74450;
static NSMutableArray *sbx_iconImageCaches_74510, *sbx_folderIconImageCaches_74518, *sbx_statusBars_74410; // 类型近似

// 关联对象 key（原为静态地址/selector 指针）
static const void *kSBXSectionIdentifierKey_742e8, *kSBXBundleIdentifierKey_742f8;
static const void *kSBXHomeBarHiddenKey_758f0, *kSBXAirplaneOverrideKey_73550; // 后者原为 selref 0x73550

// __const double(真值已从原包 arm64e slice __const 读回,定义见下方 extern 定义段)
extern const double SBXConst_5b150, SBXConst_5b160, SBXConst_5b168, SBXConst_5b170;
extern const double SBXConst_5b178, SBXConst_5b180, SBXConst_5b188, SBXConst_5b190, SBXConst_5b198;
// block 字面量/invoke 本体未展开者（近似占位）
extern dispatch_block_t SBXLaunchDelayedBlock_68d50, SBXAutoDismissBlock_68d70;
extern dispatch_block_t SBXScreenshotBlockMode2_68de0, SBXScreenshotBlockMode3_68dc0;
void SBXAutoDismissBlockInvoke_46478(id self_);
void SBXClearButtonPressBlockInvoke_471e0(id sender);
// selector 名未解出者（近似占位）
extern SEL SBXSel_72008, SBXSel_72768;

// 内部 helper（地址后缀为原 IMP；签名按调用点寄存器推断）
id SBXIvarValue_3ce44(id obj, const char *ivarName);
id SBXSafeMsgSend_327e0(id obj, SEL sel);
UIImage *SBXCustomSubordinateIcon_43978(id view, UIImage *icon);
void SBXApplyCustomBadgeIcon_42c84(id badgedIconView);
void SBXFixBrandingBadge_42f78(id badgedIconView);
void SBXApplyCustomTitleIcon_43a48(id titleItem);
UIImage *SBXCustomIconForBundle_43b2c(NSString *bundleId, CGSize size);
void SBXApplyBlurCustomIcon_43cf4(id view);
UIImage *SBXCustomIconImage_43ecc(id icon, SBIconImageInfo info);
UIImage *SBXCustomUnmaskedIconImage_44038(id icon, SBIconImageInfo info);
void SBXRegisterClockIcon_36094(id icon);
void SBXHideClockHandsIfCustom_442ac(id imageView);
id SBXIconOfImageView_35930(id imageView);
SBIconImageInfo SBXIconImageInfoOf_35ab0(id obj);
UIImage *SBXCustomUnmaskedImageForIcon_358c4(id icon);
UIImage *SBXCustomImageForIcon_44478(id icon, SBIconImageInfo info);
UIImage *SBXFolderGridCellCustomImage_44514(Class cls, CGSize size, id icon);
void SBXClearCustomIconOverlay_44628(id imageView);
void SBXApplyCustomIconOverlay_33cbc(id imageView);
UIImage *SBXCustomContentsImage_35158(id imageView);
void SBXApplyIconCornerRadius_35310(id imageView);
void SBXSyncIconViewVisibility_354b0(id imageView);
NSArray *SBXShortcutItemsWithBadgeEntry_446a8(NSArray *items, id iconView);
BOOL SBXIsChangeDesktopBadgeShortcut_449fc(id shortcutItem);
NSString *SBXBundleIdForIconView_44a88(id iconView);
void SBXPresentChangeBadgeUI_44b68(NSString *bundleId, id iconView);
id SBXLabelParametersWithCustomColor_45808(id params);
BOOL SBXIsBrandingBadge_45b80(id view);
void SBXHideBrandingBadges_4595c(id badgedIconView);
void SBXHideView_3e4c4(UIView *view);
void SBXInstallHomePullDownCCGesture_45bec(id rootFolderView); // 以下五名按报告 §5 顺序推断
void SBXInstallHomePullUpNCGesture_45d34(id rootFolderView);
void SBXInstallHomePullUpCCGesture_45e7c(id rootFolderView);
void SBXInstallHomePullDownNCGesture_45fc4(id rootFolderView);
void SBXInstallHomeHalfPullGesture_4610c(id rootFolderView);
void SBXPrepareCustomIconsDirs_1a6fc(void);
void SBXInstallDoubleTapLock_37294(void);
void SBXInstallLongPressLock_37828(void);
void SBXInstallKillBackground_378a4(void);
void SBXRefreshIconControllerGestures_37920(void);
void SBXInstallDoubleTapLockOnView_37310(UIView *view);
void SBXRemoveDoubleTapLock_37514(id vc);
void SBXInstallTwoFingerClearOnView_375a4(UIView *view);
void SBXRemoveTwoFingerClear_37798(id vc);
void SBXApplyLowPowerOnLock_367b0(BOOL locked);
void SBXSetFloatingDockPresented_46524(BOOL presented);
BOOL SBXShouldHideFloatingDock_46694(id obj);
void SBXScheduleClearButtonUpdate_467ec(id scrollView, NSTimeInterval delay);
void SBXRemoveClearButton_46704(id obj);
void SBXInstallClearButton_46988(id vc, UIView *view, id target);
void SBXSetClearButtonVisible_37ccc(BOOL visible);
NSArray *SBXKillBackgroundApps_2f990(BOOL preserveNowPlaying, NSArray *whitelist);
void SBXRefreshSilentStatusBarIcon_36c64(void);
void SBXRefreshSilentStatusBarIcon2_2f370(void);
BOOL SBXIsSilentOrVPNData_47390(id data);
BOOL SBXCheck_4d424(int a, int b, int c, int d); // 语义未解出
static BOOL sb_vpnActive;              // 0x757cc:VPN 已连接态(colorize/icon 任一开且 VPN entry 存在时由数据改写 helper 置位;loadPrefs 两者皆关时清零,报告 §2)
static BOOL sb_blurredFolderAllowed;   // 0x74310:初值 YES(__data q=1);disableBlurredFolderIcons 逻辑用
static NSMutableDictionary *sb_badgeCache; // 0x743a0:角标缓存字典(key=SBHelper_0x33ed0(icon))
static const void *sb_badgeIconKey;    // 0x741e8:关联对象 key(角标→icon)
static const void *sb_badgeInfoKey;    // 0x741f0:关联对象 key(角标→infoProvider)
static const void *sb_5gaWidthKey;     // 0x74308:关联对象 key(5GA 宽度约束)
static NSHashTable *sb_batteryPercentViews; // 0x74448:弱引用表(UIStatusBarBatteryPercentItemView)
static NSHashTable *sb_dateTimeStringViews; // 0x74418:弱引用表(_UIStatusBarStringView 日期时间)
static NSHashTable *sb_lockDateViews;       // 0x74438:弱引用表(CSProminentSubtitleDateView)
static NSHashTable *sb_lockDateSubtitleViews; // 0x74440:弱引用表(SBFLockScreenDateSubtitleView)
static NSHashTable *sb_runIndicatorIconViews; // 0x74540:弱引用表(SBIconView 运行指示点)
static NSHashTable *sb_stuiTimeStringViews;   // 0x74538:弱引用表(STUIStatusBarStringView)
static NSHashTable *sb_uiTimeStringViews;     // 0x74530:弱引用表(_UIStatusBarStringView)
static id sb_lastTappedIcon;           // 0x74528:上次点击的 icon(iconTapped 防连点)
static BOOL sb_folderBlurSuppressed;   // 0x7d930:setBackgroundBlurEnabled: 改写依据(见 0x2bec0)
static BOOL sb_zoomUpAnimatorFlag;     // 0x7d968:_newAnimatorForZoomUp: 写入 !arg
static BOOL sb_folderOpenFlag;         // 0x7d969:openFolderIcon: 清零
static BOOL sb_openFolderIconFlag;     // 0x7d933:openFolderIcon:(disableBlurred 组)置 1
// 状态栏数据/VPN/专注(0x47xxx-0x49xxx)
static BOOL SBHelper_0x47390(id data);                       // quietModeEntry.focusName 为 !Mute/!VPN 时 YES(568B)
static id   SBHelper_0x475c8(id data, id currentData);       // 改写 cellular/wifi entry 的 VPN 变色标记(844B)
static id   SBHelper_0x47914(id data, id currentData);       // vpnEntry 处理(352B)
static id   SBHelper_0x47a74(id data, id currentData);       // quietModeEntry !Mute/!VPN 改写(728B)
static BOOL SBHelper_0x480b8(NSString *text);                // 文本是否为网络类型(G/3G/4G/5G…大写比较,276B)
static id   SBHelper_0x481cc(id styleAttributes, UIColor *color, BOOL isWifi); // 把颜色并入 styleAttributes 副本(392B)
static void SBHelper_0x48354(UIView *stringView);            // 5GA:把文本改写为 5GA 富文本(1148B,串 '5GA')
static BOOL SBHelper_0x487d0(id data);                       // data.vpnEntry 是否存在(296B)
static id   SBHelper_0x488f8(id data, id currentData);       // _UIStatusBar 版 entry 改写(copy+setter,844B)
static id   SBHelper_0x48c44(id data, id currentData);       // _UIStatusBar 版 quietMode 改写(768B)
static BOOL SBHelper_0x490d0(id update);                     // update.data 是否含 VPN(192B,置 sb_vpnActive)
static id   SBHelper_0x49190(id obj);                        // 取 displayItem/identifier(140B,细节未确证)
static BOOL SBHelper_0x4921c(id obj);                        // description 小写含 'vpn'(344B)
// 运行指示点/角标/标签
static BOOL SBHelper_0x49424(id iconView, id icon);          // 是否应显示运行指示点(232B)
static BOOL SBHelper_0x4950c(id icon);                       // icon 类名含 SBIconView 相关判定(168B)
static id   SBHelper_0x495b4(id iconView);                   // 取 location 字符串(336B)
static void SBHelper_0x49704(id iconView, BOOL isDock);      // 建/更新运行指示点(1348B)
static void SBHelper_0x4a1e4(id iconView);                   // 指示点居中(bounds/setCenter:,300B)
static void SBHelper_0x33008(id badgeView);                  // 桌面角标自定义/美化主逻辑(3252B)
static NSString *SBHelper_0x33ed0(id icon);                  // 角标缓存 key(stringWithFormat:@"%p",340B)
static void SBHelper_0x390d8(id sliderView);                 // 控制中心滑杆百分比标签(968B,串 '%ld%%')
static void SBHelper_0x394d8(id viewController);             // 锁屏滑动页子视图处理(452B)
static void SBHelper_0x3e4c4(UIView *v);                     // 隐藏视图:setHidden:YES/setAlpha:0/setUserInteractionEnabled:NO(116B)
static BOOL SBHelper_0x3f0f8(id icon);                       // icon 是否 SBWidgetIcon(196B)
static id   SBHelper_0x3f1bc(id iconView);                   // 取 icon 位置枚举(numberWithInteger:,372B)
static BOOL SBHelper_0x3f330(id location);                   // location 为 Root/Folder(212B)
static void SBHelper_0x4a368(id containerView);              // 小组件容器标签隐藏(184B)
static id   SBHelper_0x4a420(id settings);                   // 图标标签阴影设置副本(copy/setShadowAlpha:/Radius:/Color:,268B)
static void SBHelper_0x4a52c(id dotLabelView);               // 隐藏图标黄/蓝点标签(setHidden:/setAlpha:,128B)
static BOOL SBHelper_0x4a5ac(id dotLabelView);               // 该点标签是否应隐藏(164B)
// 文件夹/图标布局
static void SBHelper_0x4a730(id containerView);              // 优雅关闭文件夹:装 tap 手势(364B)
static void SBHelper_0x4a89c(id iconManager, BOOL opening);  // 文件夹模糊开关应用(isMainThread,216B)
static BOOL SBHelper_0x4a974(id location);                   // location 含 SBIconLocationRoot(124B)
static BOOL SBHelper_0x4a9f0(id location);                   // location 判定(116B)
static NSMutableDictionary *SBHelper_0x4afa8(void);          // 读图标布局 plist 字典(220B)
static void SBHelper_0x4b084(NSDictionary *dict);            // 写图标布局 plist(252B)
static BOOL SBHelper_0x4c2c0(id iconView);                   // 首图标文件夹判定(icon,164B)
static BOOL SBHelper_0x4c364(id iconView);                   // 文件夹图标点击判定(isShowingContextMenu/isFolderIcon,360B)
static BOOL SBHelper_0x4cbb0(id iconView);                   // 在 Dock/FloatingDock 内(348B)
static BOOL SBHelper_0x4cd0c(id iconView);                   // 文件夹图标判定(isFolderIcon/icon,228B)
static BOOL SBHelper_0x4cdf0(id iconView);                   // location 为 SBIconLocationFolder(124B)
// 状态栏日期时间/电量
static void SBHelper_0x39ba0(id stringView, BOOL force);     // _UIStatusBar 日期时间文本(1436B)
static void SBHelper_0x3a13c(id stringView, BOOL force);     // 日期时间样式(numberOfLines/adjustsFontSize,412B)
static BOOL SBHelper_0x3a698(NSString *text);                // 文本像时间(含 ':'/'.' 与数字,256B)
static void SBHelper_0x3a798(id stringView);                 // 保存原始 numberOfLines 等到关联对象(372B)
static void SBHelper_0x3a90c(id stringView);                 // STUI 日期时间文本(2100B,串 '%@\n%@')
static void SBHelper_0x3b140(id stringView, BOOL force);     // STUI 日期时间样式(436B)
static void SBHelper_0x36f30(void);                          // 日期时间定时器(_UIStatusBar,232B)
static void SBHelper_0x371a0(void);                          // 日期时间定时器(STUI,244B)
static NSString *SBHelper_0x4cfa4(NSDate *date, NSTimeZone *tz); // 英文日期串(en_US_POSIX,'EEEE, MMM d',388B)
static void SBHelper_0x3855c(id batteryView);                // 电量视图刷新(setNeedsDisplay/Layout,164B)
static void SBHelper_0x38a7c(id batteryView);                // 伪装电量文本刷新('%d%%',252B)
static void SBHelper_0x38cc8(id folderIconImageView, BOOL flag); // 文件夹图标 crossfade 子视图处理(352B)
static NSString *SBHelper_0x4d128(NSInteger percent);        // stringWithFormat:@"%ld%%"(116B;多处调用后丢弃返回值)
// SBVPNColor/SBVPNColorizeActive 原型(本体在下方偏好全局定义之后,避免前向引用偏好全局)
static UIColor *SBVPNColor(void);
static BOOL SBVPNColorizeActive(void);

// ---------- 偏好全局(地址见 main.md §2) ----------
static BOOL sb_allowSelectAll; // allowSelectAll default=NO global=0x75848
static BOOL sb_autoDismissFaceID; // autoDismissFaceID default=NO global=0x74ee0
static BOOL sb_batchChangeDesktopIcons; // batchChangeDesktopIcons default=NO global=0x74699
static BOOL sb_changeDesktopIcons; // changeDesktopIcons default=NO global=0x74698
static BOOL sb_changeDesktopIconsShortcutHidden; // changeDesktopIconsShortcutHidden default=NO global=0x75841
static BOOL sb_closeFolderAfterAppLaunch; // closeFolderAfterAppLaunch default=NO global=0x746d4
static BOOL sb_colorizeVPNStatusBar; // colorizeVPNStatusBar default=NO global=0x757ca
static BOOL sb_controlCenterPercentEnabled; // controlCenterPercentEnabled default=NO global=0x757cd
static BOOL sb_desktopBadgeCustom; // desktopBadgeCustom default=NO global=0x746cc
static BOOL sb_desktopBadgeCustomShortcutHidden; // desktopBadgeCustomShortcutHidden default=NO global=0x75805
static BOOL sb_desktopBadgeTint; // desktopBadgeTint default=NO global=0x746cb
static BOOL sb_desktopIconShadow; // desktopIconShadow default=NO global=0x749c8
static double sb_desktopIconShadowScale; // desktopIconShadowScale default=0 global=0x75820
static BOOL sb_desktopIconShadowStyle2; // desktopIconShadowStyle2 default=NO global=0x75828
static double sb_desktopTextColorAlpha; // desktopTextColorAlpha default=1.0 global=0x74270
static double sb_desktopTextColorBlue; // desktopTextColorBlue default=0 global=0x75818
static double sb_desktopTextColorGreen; // desktopTextColorGreen default=0 global=0x75810
static double sb_desktopTextColorRed; // desktopTextColorRed default=0 global=0x75808
static BOOL sb_desktopTextCustom; // desktopTextCustom default=NO global=0x74d78
static BOOL sb_disableAppLibrary; // disableAppLibrary default=NO global=0x74730
static BOOL sb_disableAppLibraryPullDown; // disableAppLibraryPullDown default=NO global=0x747d8
static BOOL sb_disableBlurredFolderIcons; // disableBlurredFolderIcons default=NO global=0x75548
static BOOL sb_disableBottomHomeBarSwipe; // disableBottomHomeBarSwipe default=NO global=0x757a5
static BOOL sb_disableCamera; // disableCamera default=NO global=0x74e48
static BOOL sb_disableFlashlight; // disableFlashlight default=NO global=0x74e38
static BOOL sb_disableHomePullDownSearch; // disableHomePullDownSearch default=NO global=0x74459
static BOOL sb_disableHomeScreenLongPress; // disableHomeScreenLongPress default=NO global=0x748b8
static BOOL sb_disableHomeStatusBarLeftPullDown; // disableHomeStatusBarLeftPullDown default=NO global=0x747f8
static BOOL sb_disableHomeStatusBarRightPullDown; // disableHomeStatusBarRightPullDown default=NO global=0x74810
static BOOL sb_disableLockScreenCamera; // disableLockScreenCamera default=NO global=0x74e60
static BOOL sb_disableLockScreenChargingWake; // disableLockScreenChargingWake default=NO global=0x757c9
static BOOL sb_disableLockScreenLongPress; // disableLockScreenLongPress default=NO global=0x74e80
static BOOL sb_disableLockScreenTodayView; // disableLockScreenTodayView default=NO global=0x74e70
static BOOL sb_disableMessagesSeparators; // disableMessagesSeparators default=NO global=0x757a2
static BOOL sb_disableOpenFolderBackground; // disableOpenFolderBackground default=NO global=0x74930
static BOOL sb_disableOpenProtection; // disableOpenProtection default=NO global=0x748c8
static BOOL sb_disablePhoneSeparators; // disablePhoneSeparators default=NO global=0x757a1
static BOOL sb_disableScreenshotPreview; // disableScreenshotPreview default=NO global=0x757b9
static NSInteger sb_disableScreenshotPreviewMode; // disableScreenshotPreviewMode default=0 global=0x757c0
static BOOL sb_disableSeparators; // disableSeparators default=NO global=0x74600
static BOOL sb_disableSettingsSearch; // disableSettingsSearch default=NO global=0x757a3
static BOOL sb_disableShortcutIsland; // disableShortcutIsland default=NO global=0x757c8
static BOOL sb_disableSwipeUp; // disableSwipeUp default=NO global=0x7584a
static BOOL sb_disableTodayView; // disableTodayView default=NO global=0x74770
static BOOL sb_disableTodayViewEditButton; // disableTodayViewEditButton default=NO global=0x747c8
static BOOL sb_disableTodayViewPullDownSearch; // disableTodayViewPullDownSearch default=NO global=0x748a0
static BOOL sb_disableUnlockIconFlyIn; // disableUnlockIconFlyIn default=NO global=0x75180
static BOOL sb_disconnectWiFiBT; // disconnectWiFiBT default=NO global=0x74f30
static BOOL sb_dockReflectionGaussianEnabled; // dockReflectionGaussianEnabled default=NO global=0x746d5
static double sb_dockReflectionGaussianSpacingOffset; // dockReflectionGaussianSpacingOffset default=0 global=0x75830
static BOOL sb_dockReflectionUltraClearEnabled; // dockReflectionUltraClearEnabled default=NO global=0x746d6
static double sb_dockReflectionUltraClearSpacingOffset; // dockReflectionUltraClearSpacingOffset default=0 global=0x75838
static BOOL sb_doubleTapLockScreenWake; // doubleTapLockScreenWake default=NO global=0x757b8
static BOOL sb_doubleTapOpenFolder; // doubleTapOpenFolder default=NO global=0x75804
static BOOL sb_doubleTapToLock; // doubleTapToLock default=NO global=0x7445d
static BOOL sb_doubleTapToLockExcludeLockScreen; // doubleTapToLockExcludeLockScreen default=NO global=0x7445f
static BOOL sb_enableFolder4x4; // enableFolder4x4 default=NO global=0x75580
static int sb_fakeBatteryPercent; // fakeBatteryPercent default=0 global=0x746d0
static BOOL sb_fiveIconDock; // fiveIconDock default=NO global=0x757a6
static double sb_folderPreviewIconScale; // folderPreviewIconScale default=0.85 global=0x74268
static BOOL sb_force5GAStatusBar; // force5GAStatusBar default=NO global=0x757cb
static BOOL sb_forceZoomToSystemAperture; // forceZoomToSystemAperture default=NO global=0x74f08
static BOOL sb_gracefulCloseFolder; // gracefulCloseFolder default=NO global=0x75528
static BOOL sb_hideAllBadges; // hideAllBadges default=NO global=0x746c9
static BOOL sb_hideBannerNotificationBadges; // hideBannerNotificationBadges default=NO global=0x74dc8
static BOOL sb_hideChargingAlert; // hideChargingAlert default=NO global=0x746d7
static BOOL sb_hideFocusIcon; // hideFocusIcon default=NO global=0x746c8
static BOOL sb_hideFolderIconBackground; // hideFolderIconBackground default=NO global=0x74940
static BOOL sb_hideForYouTab; // hideForYouTab default=NO global=0x75846
static BOOL sb_hideHomeBar; // hideHomeBar default=NO global=0x74eb0
static BOOL sb_hideHomeIconLabels; // hideHomeIconLabels default=NO global=0x746c5
static BOOL sb_hideHomeIconLabelShadow; // hideHomeIconLabelShadow default=NO global=0x757e0
static BOOL sb_hideHomePageDots; // hideHomePageDots default=NO global=0x753c8
static BOOL sb_hideIconDotLabels; // hideIconDotLabels default=NO global=0x757e1
static BOOL sb_hideLocationIcon; // hideLocationIcon default=NO global=0x752f0
static BOOL sb_hideLockScreenControlCenterGrabber; // hideLockScreenControlCenterGrabber default=NO global=0x74e90
static BOOL sb_hideLowBatteryAlert; // hideLowBatteryAlert default=NO global=0x756d8
static BOOL sb_hideOneUpScrubber; // hideOneUpScrubber default=NO global=0x75844
static BOOL sb_hideOpenFolderTitle; // hideOpenFolderTitle default=NO global=0x74968
static BOOL sb_hidePeopleAndPlaces; // hidePeopleAndPlaces default=NO global=0x75847
static BOOL sb_hidePrivacyIndicators; // hidePrivacyIndicators default=NO global=0x752c0
static BOOL sb_hideSearchTab; // hideSearchTab default=NO global=0x75845
static BOOL sb_hideSettingsScrollIndicators; // hideSettingsScrollIndicators default=NO global=0x757a4
static BOOL sb_hideStatusBarBreadcrumb; // hideStatusBarBreadcrumb default=NO global=0x75308
static BOOL sb_hideVPNFlyInAnimation; // hideVPNFlyInAnimation default=NO global=0x752a0
static BOOL sb_hideWidgetLabels; // hideWidgetLabels default=NO global=0x746c4
static BOOL sb_hideZoomLevelControl; // hideZoomLevelControl default=NO global=0x7584b
static double sb_homeIconScale; // homeIconScale default=1.0 global=0x74260
static BOOL sb_homeIconScaleIgnoreDockIcons; // homeIconScaleIgnoreDockIcons default=NO global=0x75803
static BOOL sb_homeIconScaleIgnoreFolderIcons; // homeIconScaleIgnoreFolderIcons default=NO global=0x75802
static BOOL sb_homeLeftPullDownNotificationCenter; // homeLeftPullDownNotificationCenter default=NO global=0x746c0
static BOOL sb_homeLeftPullUpNotificationCenter; // homeLeftPullUpNotificationCenter default=NO global=0x746c2
static BOOL sb_homePullDownControlCenter; // homePullDownControlCenter default=NO global=0x74458
static BOOL sb_homePullDownNotificationCenter; // homePullDownNotificationCenter default=NO global=0x7445c
static BOOL sb_homePullUpControlCenter; // homePullUpControlCenter default=NO global=0x7445b
static BOOL sb_homePullUpNotificationCenter; // homePullUpNotificationCenter default=NO global=0x7445a
static BOOL sb_homeRightPullDownControlCenter; // homeRightPullDownControlCenter default=NO global=0x746c1
static BOOL sb_homeRightPullUpControlCenter; // homeRightPullUpControlCenter default=NO global=0x746c3
static BOOL sb_iPadCardSwitcherEnabled; // iPadCardSwitcherEnabled default=NO global=0x750d0
static double sb_iPadCardSwitcherHorizontalSpacing; // iPadCardSwitcherHorizontalSpacing default=1.0 global=0x74290
static double sb_iPadCardSwitcherSize; // iPadCardSwitcherSize default=1.0 global=0x74288
static double sb_iPadCardSwitcherVerticalSpacing; // iPadCardSwitcherVerticalSpacing default=1.0 global=0x74298
static int sb_iPadFloatingDockContent; // iPadFloatingDockContent default=0 global=0x757b0
static BOOL sb_iPadFloatingDockEnabled; // iPadFloatingDockEnabled default=NO global=0x74f68
static BOOL sb_iPadFloatingDockHideSeparator; // iPadFloatingDockHideSeparator default=NO global=0x757a9
static int sb_iPadFloatingDockIconCount; // iPadFloatingDockIconCount default=4 global=0x741f8
static int sb_iPadFloatingDockRecentCount; // iPadFloatingDockRecentCount default=3 global=0x74200
static BOOL sb_iPadFloatingDockShowInApps; // iPadFloatingDockShowInApps default=NO global=0x757a8
static BOOL sb_iPadFloatingDockShowInSwitcher; // iPadFloatingDockShowInSwitcher default=NO global=0x757a7
static BOOL sb_irregularChangeDesktopIcons; // irregularChangeDesktopIcons default=NO global=0x7469a
static BOOL sb_killBackgroundLongPress; // killBackgroundLongPress default=NO global=0x74470
static BOOL sb_killBackgroundPreserveNowPlaying; // killBackgroundPreserveNowPlaying default=NO global=0x75779
static NSArray *sb_killBackgroundWhitelist; // killBackgroundWhitelist default=nil global=0x74390
static BOOL sb_liquidGlassDockEnabled; // liquidGlassDockEnabled default=NO global=0x75840
static double sb_lockScreenBottomCornerRadius; // lockScreenBottomCornerRadius default=60 global=0x74228
static BOOL sb_lockScreenBottomCornersEnabled; // lockScreenBottomCornersEnabled default=NO global=0x757ce
static BOOL sb_lockScreenEnglishDateEnabled; // lockScreenEnglishDateEnabled default=NO global=0x75801
static BOOL sb_longPressToLock; // longPressToLock default=NO global=0x74460
static BOOL sb_lowPowerOnLock; // lowPowerOnLock default=NO global=0x74f50
static BOOL sb_magicInteractionAnimation; // magicInteractionAnimation default=NO global=0x74f18
static BOOL sb_markAlbumsAsNotUserCreated; // markAlbumsAsNotUserCreated default=NO global=0x75842
static BOOL sb_noLockAfterRespring; // noLockAfterRespring default=NO global=0x75170
static BOOL sb_notificationNoWakeEnabled; // notificationNoWakeEnabled default=NO global=0x746f0
static BOOL sb_openAppsAsPad; // openAppsAsPad default=NO global=0x74ef8
static double sb_runIndicatorColorAlpha; // runIndicatorColorAlpha default=1.0 global=0x74248
static double sb_runIndicatorColorBlue; // runIndicatorColorBlue default=0.392 global=0x74240
static double sb_runIndicatorColorGreen; // runIndicatorColorGreen default=0.851 global=0x74238
static double sb_runIndicatorColorRed; // runIndicatorColorRed default=0.298 global=0x74230
static double sb_runIndicatorDockOffsetY; // runIndicatorDockOffsetY default=0 global=0x757d8
static BOOL sb_runIndicatorEnabled; // runIndicatorEnabled default=NO global=0x746ca
static double sb_runIndicatorHomeOffsetY; // runIndicatorHomeOffsetY default=0 global=0x757d0
static BOOL sb_saveIconLayout; // saveIconLayout default=NO global=0x75568
static BOOL sb_screenRecordingDND; // screenRecordingDND default=NO global=0x74720
static BOOL sb_showFolderAsFirstIcon; // showFolderAsFirstIcon default=NO global=0x755c8
static BOOL sb_silentNotifs; // silentNotifs default=NO global=0x74710
static BOOL sb_silentStatusBarIcon; // silentStatusBarIcon default=NO global=0x746c6
static NSString *sb_silentStatusBarIconSymbol; // silentStatusBarIconSymbol default=@"bell.slash.fill" global=0x74018
static BOOL sb_skipDeleteConfirmation; // skipDeleteConfirmation default=NO global=0x75843
static BOOL sb_springBoardRestartAnimation; // springBoardRestartAnimation default=NO global=0x75190
static double sb_statusBarDateTimeDateFontSize; // statusBarDateTimeDateFontSize default=statusBarDateTimeFontSize 的值(缺省10) global=0x74258
static double sb_statusBarDateTimeDateFontWeight; // statusBarDateTimeDateFontWeight default=0 global=0x757f0
static NSString *sb_statusBarDateTimeDateFormat; // statusBarDateTimeDateFormat default=@"E MM/dd" global=0x74030
static BOOL sb_statusBarDateTimeEnabled; // statusBarDateTimeEnabled default=NO global=0x75678
static BOOL sb_statusBarDateTimeEnglishDate; // statusBarDateTimeEnglishDate default=NO global=0x75800
static double sb_statusBarDateTimeOffsetY; // statusBarDateTimeOffsetY default=0 global=0x757f8
static double sb_statusBarDateTimeTimeFontSize; // statusBarDateTimeTimeFontSize default=15 global=0x74250
static double sb_statusBarDateTimeTimeFontWeight; // statusBarDateTimeTimeFontWeight default=0 global=0x757e8
static NSString *sb_statusBarDateTimeTimeFormat; // statusBarDateTimeTimeFormat default=@"" global=0x74028
static BOOL sb_switcherClearButtonEnabled; // switcherClearButtonEnabled default=NO global=0x7584c
static double sb_switcherClearButtonFontSize; // switcherClearButtonFontSize default=16 global=0x74278
static BOOL sb_switcherClearButtonPreserveNowPlaying; // switcherClearButtonPreserveNowPlaying default=NO global=0x7584d
static double sb_switcherClearButtonSize; // switcherClearButtonSize default=80 global=0x74280
static NSArray *sb_switcherClearButtonWhitelist; // switcherClearButtonWhitelist default=nil global=0x74398
static BOOL sb_touch3DAcceleration; // touch3DAcceleration default=NO global=0x75318
static BOOL sb_transparentDock; // transparentDock default=NO global=0x74df8
static BOOL sb_twoFingerDoubleTapClearNotifications; // twoFingerDoubleTapClearNotifications default=NO global=0x7445e
static BOOL sb_unlockZoomScale; // unlockZoomScale default=NO global=0x75849
static double sb_vpnStatusBarColorAlpha; // vpnStatusBarColorAlpha default=1.0 global=0x74220
static double sb_vpnStatusBarColorBlue; // vpnStatusBarColorBlue default=0.3490196078 (89/255) global=0x74218
static double sb_vpnStatusBarColorGreen; // vpnStatusBarColorGreen default=0.7803921569 (199/255) global=0x74210
static double sb_vpnStatusBarColorRed; // vpnStatusBarColorRed default=0.1960784314 (50/255) global=0x74208
static BOOL sb_vpnStatusBarIcon; // vpnStatusBarIcon default=NO global=0x746c7
static NSString *sb_vpnStatusBarIconSymbol; // vpnStatusBarIconSymbol default=@"shield.fill" global=0x74020

static UIColor *SBVPNColor(void) {                           // 内联:四处以上重复的颜色构造
    return [UIColor colorWithRed:sb_vpnStatusBarColorRed green:sb_vpnStatusBarColorGreen
                            blue:sb_vpnStatusBarColorBlue alpha:sb_vpnStatusBarColorAlpha];
}
static BOOL SBVPNColorizeActive(void) { return sb_colorizeVPNStatusBar && sb_vpnActive; } // 反汇编 cmp/ccmp 两全局

// ---------- 偏好读取(对应 0x36148/0x36564/0x365bc/0x36870/0x368e8/0x17aec) ----------
static NSDictionary *SBLoadPrefsDict(void) { // 0x36148,四源合并顺序见 main.md §2
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    CFPreferencesAppSynchronize(CFSTR("com.wkk.systembox"));
    CFArrayRef keys = CFPreferencesCopyKeyList(CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (keys) { NSDictionary *d = CFBridgingRelease(CFPreferencesCopyMultiple(keys, CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
        if (d) [dict addEntriesFromDictionary:d]; CFRelease(keys); }
    NSDictionary *suite = [[[NSUserDefaults alloc] initWithSuiteName:@"com.wkk.systembox"] dictionaryRepresentation];
    if ([suite isKindOfClass:[NSDictionary class]]) [dict addEntriesFromDictionary:suite];
    // ③ plist 文件四路路径变体,逐个 dictionaryWithContentsOfFile 后合并(后者覆盖前者,0x36264)
    {
        NSString *plistPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        [paths addObject:plistPath];                                    // 原路径
        NSString *varJbPath = [@"/var/jb" stringByAppendingString:plistPath];
        if (![paths containsObject:varJbPath]) [paths addObject:varJbPath];
        const char *(*jbrootFn)(const char *) =
            (const char *(*)(const char *))dlsym(RTLD_DEFAULT, "jbroot");
        if (jbrootFn) {                                                 // dlsym 版 jbroot(C 串)
            const char *converted = jbrootFn([plistPath fileSystemRepresentation]);
            if (converted) {
                NSString *path = [NSString stringWithUTF8String:converted];
                if (path.length && ![paths containsObject:path]) [paths addObject:path];
            }
        }
        NSString *jbrootPath = SBJBRootPath(plistPath);                 // libroothide 版 jbroot
        if (jbrootPath.length && ![paths containsObject:jbrootPath])
            [paths addObject:jbrootPath];
        for (NSString *path in paths) {
            NSDictionary *fileDict = [NSDictionary dictionaryWithContentsOfFile:path];
            if ([fileDict isKindOfClass:[NSDictionary class]])
                [dict addEntriesFromDictionary:fileDict];
        }
    }
    return dict;
}
static BOOL SBBool(NSDictionary *d, NSString *k) { return [d[k] boolValue]; } // 0x36564
static NSInteger SBInt(NSDictionary *d, NSString *k, NSInteger def, NSInteger mn, NSInteger mx) { // 0x365bc
    id v = d[k]; NSInteger r = def;
    if ([v isKindOfClass:[NSString class]]) { NSScanner *s = [NSScanner scannerWithString:[v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
        NSInteger parsed; if ([s scanInteger:&parsed] && [s isAtEnd]) r = parsed; }
    else if ([v isKindOfClass:[NSNumber class]]) r = [v integerValue];
    return MAX(mn, MIN(mx, r)); }
static double SBDouble(NSDictionary *d, NSString *k, double def) { // 0x36870
    id v = d[k]; return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : def; }
static double SBDoubleClamped(NSDictionary *d, NSString *k, double mn, double mx) { // 0x368e8,缺失/非法->1.0
    id v = d[k]; double r = 1.0;
    if ([v isKindOfClass:[NSString class]]) { NSScanner *s = [NSScanner scannerWithString:[v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
        double parsed; if ([s scanDouble:&parsed] && [s isAtEnd]) r = parsed; }
    else if ([v respondsToSelector:@selector(doubleValue)]) r = [v doubleValue];
    if (isnan(r) || isinf(r)) r = 1.0; return MAX(mn, MIN(mx, r)); }
static void SBLoadPrefs(void) { // 0x17aec,逐键赋值见 main.md §2 表;此处按类型批量生成
    NSDictionary *d = SBLoadPrefsDict();
    sb_allowSelectAll = SBBool(d, @"allowSelectAll");
    sb_autoDismissFaceID = SBBool(d, @"autoDismissFaceID");
    sb_batchChangeDesktopIcons = SBBool(d, @"batchChangeDesktopIcons");
    sb_changeDesktopIcons = SBBool(d, @"changeDesktopIcons");
    sb_changeDesktopIconsShortcutHidden = SBBool(d, @"changeDesktopIconsShortcutHidden");
    sb_closeFolderAfterAppLaunch = SBBool(d, @"closeFolderAfterAppLaunch");
    sb_colorizeVPNStatusBar = SBBool(d, @"colorizeVPNStatusBar");
    sb_controlCenterPercentEnabled = SBBool(d, @"controlCenterPercentEnabled");
    sb_desktopBadgeCustom = SBBool(d, @"desktopBadgeCustom");
    sb_desktopBadgeCustomShortcutHidden = SBBool(d, @"desktopBadgeCustomShortcutHidden");
    sb_desktopBadgeTint = SBBool(d, @"desktopBadgeTint");
    sb_desktopIconShadow = SBBool(d, @"desktopIconShadow");
    sb_desktopIconShadowScale = SBDouble(d, @"desktopIconShadowScale", 0); // 
    sb_desktopIconShadowStyle2 = SBBool(d, @"desktopIconShadowStyle2");
    sb_desktopTextColorAlpha = SBDouble(d, @"desktopTextColorAlpha", 1.0); // 隐藏键;另:desktopBadgeCustom 开→desktopBadgeTint 强制 NO
    sb_desktopTextColorBlue = SBDouble(d, @"desktopTextColorBlue", 0); // 隐藏键
    sb_desktopTextColorGreen = SBDouble(d, @"desktopTextColorGreen", 0); // 隐藏键
    sb_desktopTextColorRed = SBDouble(d, @"desktopTextColorRed", 0); // 隐藏键
    sb_desktopTextCustom = SBBool(d, @"desktopTextCustom");
    sb_disableAppLibrary = SBBool(d, @"disableAppLibrary");
    sb_disableAppLibraryPullDown = SBBool(d, @"disableAppLibraryPullDown");
    sb_disableBlurredFolderIcons = SBBool(d, @"disableBlurredFolderIcons");
    sb_disableBottomHomeBarSwipe = SBBool(d, @"disableBottomHomeBarSwipe");
    sb_disableCamera = SBBool(d, @"disableCamera");
    sb_disableFlashlight = SBBool(d, @"disableFlashlight");
    sb_disableHomePullDownSearch = SBBool(d, @"disableHomePullDownSearch");
    sb_disableHomeScreenLongPress = SBBool(d, @"disableHomeScreenLongPress");
    sb_disableHomeStatusBarLeftPullDown = SBBool(d, @"disableHomeStatusBarLeftPullDown");
    sb_disableHomeStatusBarRightPullDown = SBBool(d, @"disableHomeStatusBarRightPullDown");
    sb_disableLockScreenCamera = SBBool(d, @"disableLockScreenCamera");
    sb_disableLockScreenChargingWake = SBBool(d, @"disableLockScreenChargingWake");
    sb_disableLockScreenLongPress = SBBool(d, @"disableLockScreenLongPress");
    sb_disableLockScreenTodayView = SBBool(d, @"disableLockScreenTodayView");
    sb_disableMessagesSeparators = SBBool(d, @"disableMessagesSeparators");
    sb_disableOpenFolderBackground = SBBool(d, @"disableOpenFolderBackground");
    sb_disableOpenProtection = SBBool(d, @"disableOpenProtection");
    sb_disablePhoneSeparators = SBBool(d, @"disablePhoneSeparators");
    sb_disableScreenshotPreview = SBBool(d, @"disableScreenshotPreview");
    // 原版:先按 int 读(默认 0),再 (unsigned)value > 3 时归 0(负数与 >3 都归 0,不 clamp 到 3)
    sb_disableScreenshotPreviewMode = SBInt(d, @"disableScreenshotPreviewMode", 0, INT_MIN, INT_MAX);
    if ((NSUInteger)sb_disableScreenshotPreviewMode > 3) sb_disableScreenshotPreviewMode = 0;
    sb_disableSeparators = SBBool(d, @"disableSeparators");
    sb_disableSettingsSearch = SBBool(d, @"disableSettingsSearch");
    sb_disableShortcutIsland = SBBool(d, @"disableShortcutIsland");
    sb_disableSwipeUp = SBBool(d, @"disableSwipeUp");
    sb_disableTodayView = SBBool(d, @"disableTodayView");
    sb_disableTodayViewEditButton = SBBool(d, @"disableTodayViewEditButton");
    sb_disableTodayViewPullDownSearch = SBBool(d, @"disableTodayViewPullDownSearch");
    sb_disableUnlockIconFlyIn = SBBool(d, @"disableUnlockIconFlyIn");
    sb_disconnectWiFiBT = SBBool(d, @"disconnectWiFiBT");
    sb_dockReflectionGaussianEnabled = SBBool(d, @"dockReflectionGaussianEnabled");
    sb_dockReflectionGaussianSpacingOffset = SBDouble(d, @"dockReflectionGaussianSpacingOffset", 0); // 
    sb_dockReflectionUltraClearEnabled = SBBool(d, @"dockReflectionUltraClearEnabled");
    sb_dockReflectionUltraClearSpacingOffset = SBDouble(d, @"dockReflectionUltraClearSpacingOffset", 0); // 
    sb_doubleTapLockScreenWake = SBBool(d, @"doubleTapLockScreenWake");
    sb_doubleTapOpenFolder = SBBool(d, @"doubleTapOpenFolder");
    sb_doubleTapToLock = SBBool(d, @"doubleTapToLock");
    sb_doubleTapToLockExcludeLockScreen = SBBool(d, @"doubleTapToLockExcludeLockScreen");
    sb_enableFolder4x4 = SBBool(d, @"enableFolder4x4");
    sb_fakeBatteryPercent = (int)SBInt(d, @"fakeBatteryPercent", 0, INT_MIN, INT_MAX);
    sb_fiveIconDock = SBBool(d, @"fiveIconDock");
    sb_folderPreviewIconScale = SBDouble(d, @"folderPreviewIconScale", 0.85); // 
    sb_force5GAStatusBar = SBBool(d, @"force5GAStatusBar");
    sb_forceZoomToSystemAperture = SBBool(d, @"forceZoomToSystemAperture");
    sb_gracefulCloseFolder = SBBool(d, @"gracefulCloseFolder");
    sb_hideAllBadges = SBBool(d, @"hideAllBadges");
    sb_hideBannerNotificationBadges = SBBool(d, @"hideBannerNotificationBadges");
    sb_hideChargingAlert = SBBool(d, @"hideChargingAlert");
    sb_hideFocusIcon = SBBool(d, @"hideFocusIcon");
    sb_hideFolderIconBackground = SBBool(d, @"hideFolderIconBackground");
    sb_hideForYouTab = SBBool(d, @"hideForYouTab");
    sb_hideHomeBar = SBBool(d, @"hideHomeBar");
    sb_hideHomeIconLabels = SBBool(d, @"hideHomeIconLabels");
    sb_hideHomeIconLabelShadow = SBBool(d, @"hideHomeIconLabelShadow");
    sb_hideHomePageDots = SBBool(d, @"hideHomePageDots");
    sb_hideIconDotLabels = SBBool(d, @"hideIconDotLabels");
    sb_hideLocationIcon = SBBool(d, @"hideLocationIcon");
    sb_hideLockScreenControlCenterGrabber = SBBool(d, @"hideLockScreenControlCenterGrabber");
    sb_hideLowBatteryAlert = SBBool(d, @"hideLowBatteryAlert");
    sb_hideOneUpScrubber = SBBool(d, @"hideOneUpScrubber");
    sb_hideOpenFolderTitle = SBBool(d, @"hideOpenFolderTitle");
    sb_hidePeopleAndPlaces = SBBool(d, @"hidePeopleAndPlaces");
    sb_hidePrivacyIndicators = SBBool(d, @"hidePrivacyIndicators");
    sb_hideSearchTab = SBBool(d, @"hideSearchTab");
    sb_hideSettingsScrollIndicators = SBBool(d, @"hideSettingsScrollIndicators");
    sb_hideStatusBarBreadcrumb = SBBool(d, @"hideStatusBarBreadcrumb");
    sb_hideVPNFlyInAnimation = SBBool(d, @"hideVPNFlyInAnimation");
    sb_hideWidgetLabels = SBBool(d, @"hideWidgetLabels");
    sb_hideZoomLevelControl = SBBool(d, @"hideZoomLevelControl");
    sb_homeIconScale = SBDouble(d, @"homeIconScale", 1.0); // 
    sb_homeIconScaleIgnoreDockIcons = SBBool(d, @"homeIconScaleIgnoreDockIcons");
    sb_homeIconScaleIgnoreFolderIcons = SBBool(d, @"homeIconScaleIgnoreFolderIcons");
    sb_homeLeftPullDownNotificationCenter = SBBool(d, @"homeLeftPullDownNotificationCenter");
    sb_homeLeftPullUpNotificationCenter = SBBool(d, @"homeLeftPullUpNotificationCenter");
    sb_homePullDownControlCenter = SBBool(d, @"homePullDownControlCenter");
    sb_homePullDownNotificationCenter = SBBool(d, @"homePullDownNotificationCenter");
    sb_homePullUpControlCenter = SBBool(d, @"homePullUpControlCenter");
    sb_homePullUpNotificationCenter = SBBool(d, @"homePullUpNotificationCenter");
    sb_homeRightPullDownControlCenter = SBBool(d, @"homeRightPullDownControlCenter");
    sb_homeRightPullUpControlCenter = SBBool(d, @"homeRightPullUpControlCenter");
    sb_iPadCardSwitcherEnabled = SBBool(d, @"iPadCardSwitcherEnabled");
    sb_iPadCardSwitcherHorizontalSpacing = SBDouble(d, @"iPadCardSwitcherHorizontalSpacing", 1.0); // clamp[0.1,2],缺失/非法→1.0
    sb_iPadCardSwitcherSize = SBDouble(d, @"iPadCardSwitcherSize", 1.0); // clamp[0.5,1.5],缺失/非法→1.0
    sb_iPadCardSwitcherVerticalSpacing = SBDouble(d, @"iPadCardSwitcherVerticalSpacing", 1.0); // clamp[0.1,2],缺失/非法→1.0
    sb_iPadFloatingDockContent = (int)SBInt(d, @"iPadFloatingDockContent", 0, INT_MIN, INT_MAX);
    sb_iPadFloatingDockEnabled = SBBool(d, @"iPadFloatingDockEnabled");
    sb_iPadFloatingDockHideSeparator = SBBool(d, @"iPadFloatingDockHideSeparator");
    sb_iPadFloatingDockIconCount = (int)SBInt(d, @"iPadFloatingDockIconCount", 4, 1, 10);
    sb_iPadFloatingDockRecentCount = (int)SBInt(d, @"iPadFloatingDockRecentCount", 3, 1, 10);
    sb_iPadFloatingDockShowInApps = SBBool(d, @"iPadFloatingDockShowInApps");
    sb_iPadFloatingDockShowInSwitcher = SBBool(d, @"iPadFloatingDockShowInSwitcher");
    sb_irregularChangeDesktopIcons = SBBool(d, @"irregularChangeDesktopIcons");
    sb_killBackgroundLongPress = SBBool(d, @"killBackgroundLongPress");
    sb_killBackgroundPreserveNowPlaying = SBBool(d, @"killBackgroundPreserveNowPlaying");
    { id v = d[@"killBackgroundWhitelist"]; sb_killBackgroundWhitelist = [v isKindOfClass:[NSArray class]] ? v : nil; }
    sb_liquidGlassDockEnabled = SBBool(d, @"liquidGlassDockEnabled");
    sb_lockScreenBottomCornerRadius = SBDouble(d, @"lockScreenBottomCornerRadius", 60); // 负数→0
    sb_lockScreenBottomCornersEnabled = SBBool(d, @"lockScreenBottomCornersEnabled");
    sb_lockScreenEnglishDateEnabled = SBBool(d, @"lockScreenEnglishDateEnabled");
    sb_longPressToLock = SBBool(d, @"longPressToLock");
    sb_lowPowerOnLock = SBBool(d, @"lowPowerOnLock");
    sb_magicInteractionAnimation = SBBool(d, @"magicInteractionAnimation");
    sb_markAlbumsAsNotUserCreated = SBBool(d, @"markAlbumsAsNotUserCreated");
    sb_noLockAfterRespring = SBBool(d, @"noLockAfterRespring");
    sb_notificationNoWakeEnabled = SBBool(d, @"notificationNoWakeEnabled");
    sb_openAppsAsPad = SBBool(d, @"openAppsAsPad");
    sb_runIndicatorColorAlpha = SBDouble(d, @"runIndicatorColorAlpha", 1.0); // 隐藏键
    sb_runIndicatorColorBlue = SBDouble(d, @"runIndicatorColorBlue", 0.392); // 隐藏键
    sb_runIndicatorColorGreen = SBDouble(d, @"runIndicatorColorGreen", 0.851); // 隐藏键
    sb_runIndicatorColorRed = SBDouble(d, @"runIndicatorColorRed", 0.298); // 隐藏键
    sb_runIndicatorDockOffsetY = SBDouble(d, @"runIndicatorDockOffsetY", 0); // 
    sb_runIndicatorEnabled = SBBool(d, @"runIndicatorEnabled");
    sb_runIndicatorHomeOffsetY = SBDouble(d, @"runIndicatorHomeOffsetY", 0); // 
    sb_saveIconLayout = SBBool(d, @"saveIconLayout");
    sb_screenRecordingDND = SBBool(d, @"screenRecordingDND");
    sb_showFolderAsFirstIcon = SBBool(d, @"showFolderAsFirstIcon");
    sb_silentNotifs = SBBool(d, @"silentNotifs");
    sb_silentStatusBarIcon = SBBool(d, @"silentStatusBarIcon");
    { id v = d[@"silentStatusBarIconSymbol"]; sb_silentStatusBarIconSymbol = ([v isKindOfClass:[NSString class]] && [v length]) ? [v copy] : @"bell.slash.fill"; }
    sb_skipDeleteConfirmation = SBBool(d, @"skipDeleteConfirmation");
    sb_springBoardRestartAnimation = SBBool(d, @"springBoardRestartAnimation");
    sb_statusBarDateTimeDateFontSize = SBDouble(d, @"statusBarDateTimeDateFontSize", 10); // 
    sb_statusBarDateTimeDateFontWeight = SBDouble(d, @"statusBarDateTimeDateFontWeight", 0); // clamp[-0.8,0.62]
    { id v = d[@"statusBarDateTimeDateFormat"]; sb_statusBarDateTimeDateFormat = ([v isKindOfClass:[NSString class]] && [v length]) ? [v copy] : @"E MM/dd"; }
    sb_statusBarDateTimeEnabled = SBBool(d, @"statusBarDateTimeEnabled");
    sb_statusBarDateTimeEnglishDate = SBBool(d, @"statusBarDateTimeEnglishDate");
    sb_statusBarDateTimeOffsetY = SBDouble(d, @"statusBarDateTimeOffsetY", 0); // 
    sb_statusBarDateTimeTimeFontSize = SBDouble(d, @"statusBarDateTimeTimeFontSize", 15); // 
    sb_statusBarDateTimeTimeFontWeight = SBDouble(d, @"statusBarDateTimeTimeFontWeight", 0); // clamp[-0.8,0.62]
    { id v = d[@"statusBarDateTimeTimeFormat"]; sb_statusBarDateTimeTimeFormat = ([v isKindOfClass:[NSString class]] && [v length]) ? [v copy] : @""; }
    sb_switcherClearButtonEnabled = SBBool(d, @"switcherClearButtonEnabled");
    sb_switcherClearButtonFontSize = SBDouble(d, @"switcherClearButtonFontSize", 16); // clamp[8,40]
    sb_switcherClearButtonPreserveNowPlaying = SBBool(d, @"switcherClearButtonPreserveNowPlaying");
    sb_switcherClearButtonSize = SBDouble(d, @"switcherClearButtonSize", 80); // clamp[50,160]
    { id v = d[@"switcherClearButtonWhitelist"]; sb_switcherClearButtonWhitelist = [v isKindOfClass:[NSArray class]] ? v : nil; }
    sb_touch3DAcceleration = SBBool(d, @"touch3DAcceleration");
    sb_transparentDock = SBBool(d, @"transparentDock");
    sb_twoFingerDoubleTapClearNotifications = SBBool(d, @"twoFingerDoubleTapClearNotifications");
    sb_unlockZoomScale = SBBool(d, @"unlockZoomScale");
    sb_vpnStatusBarColorAlpha = SBDouble(d, @"vpnStatusBarColorAlpha", 1.0); // 隐藏键
    sb_vpnStatusBarColorBlue = SBDouble(d, @"vpnStatusBarColorBlue", 0.3490196078); // 隐藏键
    sb_vpnStatusBarColorGreen = SBDouble(d, @"vpnStatusBarColorGreen", 0.7803921569); // 隐藏键
    sb_vpnStatusBarColorRed = SBDouble(d, @"vpnStatusBarColorRed", 0.1960784314); // 隐藏键,不在 plist
    sb_vpnStatusBarIcon = SBBool(d, @"vpnStatusBarIcon");
    { id v = d[@"vpnStatusBarIconSymbol"]; sb_vpnStatusBarIconSymbol = ([v isKindOfClass:[NSString class]] && [v length]) ? [v copy] : @"shield.fill"; }
    // 互斥: desktopBadgeCustom->!desktopBadgeTint; irregular->!batch,!change; batch->!change (0x18f1c/0x19054)
    if (sb_desktopBadgeCustom) sb_desktopBadgeTint = NO;
    if (sb_irregularChangeDesktopIcons) { sb_batchChangeDesktopIcons = NO; sb_changeDesktopIcons = NO; }
    else if (sb_batchChangeDesktopIcons) sb_changeDesktopIcons = NO;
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
static char sbxKeyShadowLayer, sbxKeyDockReflection, sbxKeyDockReflectionGen;
static char sbxKeyCustomOverlay, sbxKeyClockHandsHidden, sbxKeyBadgeCustom;
static char sbxKeyClearButton, sbxKeyGestureTarget, sbxKeyOrigTextState;
static char sbxKeyRunIndicator, sbxKeySliderPercentLabel, sbxKeyFirstAppOverlay;
// hook 层已引用但文件头未声明的 key（补声明，不改 hook 逻辑）
static const void *sb_runIndicatorDockKey = &sbxKeyRunIndicator;
static const void *sb_dateTimeOrigLinesKey = &sbxKeyOrigTextState;
static const void *sb_dateTimeOrigAdjustsKey = &sbxKeySliderPercentLabel;

// ---- extern 引用定义（原 __const/__data 占位）----
// kSBXLGlassKey 0x74110：关联对象 key，精确（地址即 key 本体）。
static char sbxGlassKeyStorage;
const void *kSBXLGlassKey = &sbxGlassKeyStorage;
// SBXConst_*(__const 0x5b150..0x5b198):真值从原包 arm64e slice 读回(见文件头来源注)。
const double SBXConst_5b150 = 0.1;   // 0x5b150 magicInteractionAnimation 时长
const double SBXConst_5b160 = 0.36;  // 0x5b160 双击判定间隔
const double SBXConst_5b168 = 0.8;   // 0x5b168 按下缩放
const double SBXConst_5b170 = 0.08;  // 0x5b170 clearButton 更新延迟
const double SBXConst_5b178 = 0.18;  // 0x5b178 clearButton 动画时长/更新延迟
const double SBXConst_5b180 = 0.03;  // 0x5b180 clearButton 更新延迟
const double SBXConst_5b188 = 0.94;  // 0x5b188 clearButton 按下缩放
const double SBXConst_5b190 = 500.0; // 0x5b190 弹簧 stiffness
const double SBXConst_5b198 = 35.0;  // 0x5b198 弹簧 damping
// block 字面量（0x68d50/0x68d70/0x68de0/0x68dc0）：invoke 本体未展开，
 // 此处给空块占位避免链接缺失，近似(低)；真实行为见对应 hook 注释。
dispatch_block_t SBXLaunchDelayedBlock_68d50 = ^{};
dispatch_block_t SBXAutoDismissBlock_68d70 = ^{};
dispatch_block_t SBXScreenshotBlockMode2_68de0 = ^{};
dispatch_block_t SBXScreenshotBlockMode3_68dc0 = ^{};
// selector/class 名未解出者：置 NULL/nil，调用点均有 respondsToSelector 守卫。
SEL SBXSel_72008 = NULL, SBXSel_72768 = NULL;

// SBXLLog 0xbf70：精确——单条 ret，日志在发布版被编译为空函数。
void SBXLLog(NSString *format, ...) { (void)format; }

// SBXLMaterialHasGlass 0xdac0：精确——关联对象非空即有玻璃。
BOOL SBXLMaterialHasGlass(UIView *view, const void *key) {
    return objc_getAssociatedObject(view, key) != nil;
}

// SBHalfPullActionForStartX 0x2f39c(+尾跳 0x9420)：精确。
// 校验：startX/width 有限、0<=startX<=width、width>0，否则 0。
// rightHalf=(width/2<=startX)；0x9420 以 rightHalf 分流：
// 左半→1(通知中心,开关 0x746c0 下拉/0x746c2 上拉)，
// 右半→2(控制中心,开关 0x746c1 下拉/0x746c3 上拉)；
// downward 时须下拉开关开、上拉时须上拉开关开，否则 0。
NSInteger SBHalfPullActionForStartX(BOOL downward, double startX, double width) {
    if (!isfinite(startX) || !isfinite(width)) return 0;
    if (startX > width || startX < 0 || width <= 0) return 0;
    BOOL rightHalf = (width * 0.5 <= startX);
    BOOL downSwitch = rightHalf ? sb_homeRightPullDownControlCenter   // 0x746c1
                                : sb_homeLeftPullDownNotificationCenter; // 0x746c0
    BOOL upSwitch = rightHalf ? sb_homeRightPullUpControlCenter       // 0x746c3
                              : sb_homeLeftPullUpNotificationCenter;  // 0x746c2
    if (downward ? !downSwitch : !upSwitch) return 0;
    return rightHalf ? 2 : 1;
}

// SBUpdateSettingsScrollIndicator 0x3bf74(560B)：近似。
// hideSettingsScrollIndicators 开时隐藏滚动指示条并记住原 hidden 态；
// 报告 selector: superview/bounds/window/addObject:/isHidden/numberWithBool:。
void SBUpdateSettingsScrollIndicator(UIView *indicator) {
    if (![indicator isKindOfClass:[UIView class]]) return;
    static char origHiddenKey;
    if (sb_hideSettingsScrollIndicators) {
        if (!objc_getAssociatedObject(indicator, &origHiddenKey))
            objc_setAssociatedObject(indicator, &origHiddenKey,
                @([indicator isHidden]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [indicator setHidden:YES];
        [indicator setAlpha:0];
    } else {
        NSNumber *orig = objc_getAssociatedObject(indicator, &origHiddenKey);
        if (orig) {
            [indicator setHidden:[orig boolValue]];
            [indicator setAlpha:1];
            objc_setAssociatedObject(indicator, &origHiddenKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

// SBHideSettingsSearchUI 0x3c2bc(208B)：近似。disableSettingsSearch 时
// 隐藏设置页搜索栏/搜索控制器视图（遍历子视图按类名匹配）。
void SBHideSettingsSearchUI(id prefsListController) {
    if (!sb_disableSettingsSearch || !prefsListController) return;
    UIView *view = SBXMsg(prefsListController, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return;
    SBXWalkSubviews(view, ^(UIView *sub) {
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"SearchBar"] ||
            [name containsString:@"SearchController"] ||
            [name containsString:@"Spotlight"]) {
            [sub setHidden:YES];
            [sub setAlpha:0];
            [sub setUserInteractionEnabled:NO];
        }
    });
    id searchController = SBXMsg(prefsListController,
                                 NSSelectorFromString(@"spotlightSearchController"));
    UIView *searchView = SBXMsg(searchController, @selector(view));
    if ([searchView isKindOfClass:[UIView class]]) {
        [searchView setHidden:YES];
        [searchView setAlpha:0];
    }
}

// 自定义图标文件布局（字符串表确证）：
//   CustomIcons/<bundleID>.png 与 CustomIcons.plist(bundleID->文件名) 两路。
static NSString *SBXCustomIconsDir(void) {
    return @"/var/mobile/Library/Application Support/SystemBox/CustomIcons";
}
static UIImage *SBXCustomIconFileImage(NSString *bundleID) {
    if (![bundleID length]) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = SBXCustomIconsDir();
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSDictionary *map = [NSDictionary dictionaryWithContentsOfFile:
        @"/var/mobile/Library/Application Support/SystemBox/CustomIcons.plist"];
    NSString *mapped = SBXStringValue(map[bundleID]);
    if (mapped) [candidates addObject:[dir stringByAppendingPathComponent:mapped]];
    [candidates addObject:[dir stringByAppendingPathComponent:
        [bundleID stringByAppendingPathExtension:@"png"]]];
    NSDictionary *prefMap = [NSDictionary dictionaryWithContentsOfFile:
        @"/var/mobile/Library/Preferences/com.wkk.systembox.customicons.plist"];
    NSString *prefMapped = SBXStringValue(prefMap[bundleID]);
    if (prefMapped) [candidates addObject:[dir stringByAppendingPathComponent:prefMapped]];
    for (NSString *path in candidates) {
        if ([fm fileExistsAtPath:path]) {
            UIImage *image = [UIImage imageWithContentsOfFile:path];
            if (image) return image;
        }
    }
    return nil;
}
static UIImage *SBXResizedImage(UIImage *image, CGSize size) {
    if (!image || size.width <= 0 || size.height <= 0) return image;
    if (CGSizeEqualToSize(image.size, size)) return image;
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = [UIScreen mainScreen].scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
}

// SBCustomIconImageForBundleIdentifier 0x3c45c(284B)：近似。
// bundleID 非空且有自定义图时按 origImage 尺寸缩放返回，否则 nil（调用方回退原图）。
UIImage *SBCustomIconImageForBundleIdentifier(NSString *bundleID, UIImage *origImage) {
    if (![bundleID length]) return nil;
    UIImage *custom = SBXCustomIconFileImage(bundleID);
    if (!custom) return nil;
    if (origImage && origImage.size.width > 0)
        return SBXResizedImage(custom, origImage.size);
    return custom;
}

// SBCustomIconImage 0x3c578(156B)：近似。按目标尺寸取自定义图。
UIImage *SBCustomIconImage(NSString *bundleID, CGSize size) {
    UIImage *custom = SBXCustomIconFileImage(bundleID);
    if (!custom) return nil;
    return SBXResizedImage(custom, size);
}

// SBIsDNDActive 0x3cd54(240B)：近似。经 DND 状态服务/UIApplication 私有
// 接口判断专注模式是否激活（报告 selector 仅 sharedApplication 可见）。
BOOL SBIsDNDActive(void) {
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

// SBShouldBlockHomeStatusBarPullDown 0x3cf5c(572B)：近似。
// 左/右状态栏下拉禁用开关开，且当前确在主屏（无可见 App 窗口遮挡）时拦截。
// 报告 selector: window/isHidden/alpha。
BOOL SBShouldBlockHomeStatusBarPullDown(BOOL leftSide) {
    BOOL disabled = leftSide ? sb_disableHomeStatusBarLeftPullDown
                             : sb_disableHomeStatusBarRightPullDown;
    if (!disabled) return NO;
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *keyWindow = nil;
    for (UIWindow *window in [app windows]) {
        if ([window isKeyWindow]) { keyWindow = window; break; }
    }
    if (!keyWindow) return YES;
    // 主屏窗口类名含 SBHomeScreenWindow / 根 VC 为图标控制器时才拦截，
    // App 内下拉不拦（近似判定）。
    NSString *windowClass = NSStringFromClass([keyWindow class]);
    if ([windowClass containsString:@"HomeScreen"] ||
        [windowClass containsString:@"SpringBoard"]) return YES;
    id rootVC = [keyWindow rootViewController];
    if (SBXClassNameContains(rootVC, @"SBIconController") ||
        SBXClassNameContains(rootVC, @"SBRootFolderController")) return YES;
    return [keyWindow isHidden] || [keyWindow alpha] <= 0.01;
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
    return [dict[key] boolValue];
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
    BOOL enabled = [dict[key] boolValue];
    dict[key] = @(!enabled);
    [dict writeToFile:SBXOpenProtectionPlistPath() atomically:YES];
    SBOpenProtectionHaptic();
    return YES;
}

// ---- 文件夹/图标阴影/Dock 倒影 ----
// SBClearFolderIconBackgroundView 0x3e3a0(292B)：近似（selector 确证）。
void SBClearFolderIconBackgroundView(UIView *view) {
    if (![view isKindOfClass:[UIView class]]) return;
    [view setBackgroundColor:[UIColor clearColor]];
    [view setOpaque:NO];
    CALayer *layer = [view layer];
    [layer setBackgroundColor:[UIColor clearColor].CGColor];
    [layer setShadowOpacity:0];
    [layer setBorderWidth:0];
    SBXWalkSubviews(view, ^(UIView *sub) {
        if (SBXClassNameContains(sub, @"Background") ||
            SBXClassNameContains(sub, @"Blur")) {
            [sub setBackgroundColor:[UIColor clearColor]];
            [[sub layer] setShadowOpacity:0];
        }
    });
}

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

// SBIconShadowThemeResource 0x3e5e0(624B)：近似(低)。
// 在主题目录中查找阴影资源图（/Library/Themes，字符串表确证主题图存在）。
id SBIconShadowThemeResource(id iconView) {
    (void)iconView;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *dirs = [NSMutableArray arrayWithObjects:
        @"/Library/Themes", @"/var/jb/Library/Themes",
        @"/var/mobile/Library/Themes", nil];
    NSString *jbThemes = SBJBRootPath(@"/Library/Themes");
    if (jbThemes.length) [dirs insertObject:jbThemes atIndex:0];
    NSArray<NSString *> *names = @[@"Systemxicon.png", @"Systemxicon2.png",
                                   @"shadow.png", @"IconShadow.png"];
    for (NSString *dir in dirs) {
        for (NSString *name in names) {
            NSString *path = [dir stringByAppendingPathComponent:name];
            if ([fm fileExistsAtPath:path]) {
                UIImage *image = [UIImage imageWithContentsOfFile:path];
                if (image) return image;
            }
        }
    }
    return nil;
}

static CALayer *SBXShadowLayerOf(id iconView) {
    id layer = SBXMsg(iconView, NSSelectorFromString(@"shadowLayer"));
    if ([layer isKindOfClass:[CALayer class]]) return layer;
    return objc_getAssociatedObject(iconView, &sbxKeyShadowLayer);
}
static void SBXSetShadowLayerOf(id iconView, CALayer *layer) {
    objc_setAssociatedObject(iconView, &sbxKeyShadowLayer, layer,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SBXMsgVoidId(iconView, NSSelectorFromString(@"setShadowLayer:"), layer);
}

// SBIsWidgetIcon 0x3f0f8(196B)：近似（类名 SBWidgetIcon 确证）。
BOOL SBIsWidgetIcon(id icon) {
    if (!icon) return NO;
    if (SBXIsKind(icon, @"SBWidgetIcon")) return YES;
    return SBXClassNameContains(icon, @"WidgetIcon");
}
static BOOL SBHelper_0x3f0f8(id icon) { return SBIsWidgetIcon(icon); } // 同址转发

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

// SBShouldSkipIconShadow 0x3ebf8(436B)：近似。
BOOL SBShouldSkipIconShadow(id iconView, BOOL arg) {
    if (!sb_desktopIconShadow) return YES;
    if (!iconView) return YES;
    if (arg) return NO;
    id icon = SBXIconOfIconView(iconView);
    if (SBIsWidgetIcon(icon)) return YES;
    if ([iconView isKindOfClass:[UIView class]] &&
        ([(UIView *)iconView isHidden] || [(UIView *)iconView alpha] <= 0.01))
        return YES;
    return NO;
}

// SBIconListShouldApplyShadow 0x3edac(240B)：近似。
BOOL SBIconListShouldApplyShadow(id iconListView) {
    if (!sb_desktopIconShadow || !iconListView) return NO;
    NSString *name = NSStringFromClass([iconListView class]);
    if ([name containsString:@"FloatingDock"]) return YES;
    UIView *view = [iconListView isKindOfClass:[UIView class]]
        ? iconListView : nil;
    for (UIView *ancestor = view; ancestor; ancestor = [ancestor superview]) {
        NSString *ancestorName = NSStringFromClass([ancestor class]);
        if ([ancestorName containsString:@"Folder"]) return NO;
        if ([ancestorName containsString:@"RootFolder"] ||
            [ancestorName containsString:@"HomeScreen"] ||
            [ancestorName containsString:@"Dock"]) return YES;
    }
    return YES;
}

// SBIconShadowScale 0x3ee9c(172B)：近似。偏好缩放<=0 时回退 1。
double SBIconShadowScale(id view) {
    (void)view;
    double scale = sb_desktopIconShadowScale;
    if (!isfinite(scale) || scale <= 0) return 1.0;
    return scale;
}

// SBLayoutIconShadowLayer 0x3e850(936B)：近似。
// 阴影层铺满图标图区域并按样式设置 shadow 参数（selector 部分确证）。
void SBLayoutIconShadowLayer(id iconView, CALayer *shadowLayer) {
    if (!iconView || !shadowLayer) return;
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    id imageView = SBXMsg(iconView, NSSelectorFromString(@"iconImageView"));
    CGRect frame = [imageView isKindOfClass:[UIView class]]
        ? [(UIView *)imageView frame]
        : (view ? [view bounds] : CGRectZero);
    [shadowLayer setFrame:frame];
    [shadowLayer setBounds:CGRectMake(0, 0, frame.size.width, frame.size.height)];
    [shadowLayer setCornerRadius:frame.size.width * 0.2237];
    [shadowLayer setCornerCurve:kCACornerCurveContinuous];
    [shadowLayer setBackgroundColor:[UIColor blackColor].CGColor];
    if (sb_desktopIconShadowStyle2) {
        [shadowLayer setShadowColor:[UIColor blackColor].CGColor];
        [shadowLayer setShadowOpacity:0.45];
        [shadowLayer setShadowRadius:12];
        [shadowLayer setShadowOffset:CGSizeMake(0, 6)];
    } else {
        [shadowLayer setShadowColor:[UIColor blackColor].CGColor];
        [shadowLayer setShadowOpacity:0.30];
        [shadowLayer setShadowRadius:8];
        [shadowLayer setShadowOffset:CGSizeMake(0, 4)];
    }
    [shadowLayer setMasksToBounds:NO];
}

// SBApplyIconShadow 0x3f488(644B)：近似。建/复用 shadowLayer 并布局。
void SBApplyIconShadow(id iconView, BOOL arg, double scale) {
    if (!iconView) return;
    if (SBShouldSkipIconShadow(iconView, arg)) {
        [SBXShadowLayerOf(iconView) removeFromSuperlayer];
        return;
    }
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    if (!view) return;
    [view setClipsToBounds:NO];
    [[view layer] setMasksToBounds:NO];
    CALayer *shadowLayer = SBXShadowLayerOf(iconView);
    if (!shadowLayer) {
        shadowLayer = [CALayer layer];
        SBXSetShadowLayerOf(iconView, shadowLayer);
    }
    [shadowLayer setHidden:NO];
    [shadowLayer setOpacity:1];
    if (scale > 0 && isfinite(scale) && scale != 1.0)
        [shadowLayer setTransform:CATransform3DMakeScale(scale, scale, 1)];
    SBLayoutIconShadowLayer(iconView, shadowLayer);
    if ([shadowLayer superlayer] != [view layer])
        [[view layer] insertSublayer:shadowLayer atIndex:0];
}

// SBApplyIconShadowToIconList 0x3f70c(264B)：近似（enumerate 确证）。
void SBApplyIconShadowToIconList(id iconListView, double scale) {
    if (!iconListView) return;
    if ([iconListView isKindOfClass:[UIView class]]) {
        [(UIView *)iconListView setClipsToBounds:NO];
        [[(UIView *)iconListView layer] setMasksToBounds:NO];
    }
    SEL sel = NSSelectorFromString(@"enumerateDisplayedIconViewsUsingBlock:");
    if ([iconListView respondsToSelector:sel]) {
        void (^block)(id) = ^(id iconView) {
            SBApplyIconShadow(iconView, YES, scale);
        };
        ((void (*)(id, SEL, id))objc_msgSend)(iconListView, sel, block);
        return;
    }
    if ([iconListView isKindOfClass:[UIView class]]) {
        for (UIView *sub in [(UIView *)iconListView subviews]) {
            if (SBXClassNameContains(sub, @"SBIconView"))
                SBApplyIconShadow(sub, YES, scale);
        }
    }
}

// SBRefreshIconShadow 0x3f828(240B)：近似。
void SBRefreshIconShadow(id iconView, BOOL arg) {
    if (!iconView) return;
    CALayer *shadowLayer = SBXShadowLayerOf(iconView);
    if (SBShouldSkipIconShadow(iconView, arg)) {
        [shadowLayer setHidden:YES];
        return;
    }
    if (shadowLayer) {
        [shadowLayer setHidden:NO];
        SBLayoutIconShadowLayer(iconView, shadowLayer);
    } else {
        SBApplyIconShadow(iconView, arg, SBIconShadowScale(iconView));
    }
    if ([iconView isKindOfClass:[UIView class]])
        [(UIView *)iconView setNeedsLayout];
}

// SBRefreshIconShadowLayout 0x3f918(64B)：精确——
// SBRefreshIconShadow(*(id*)(iconView+0x20), NO) 后对同一对象 setNeedsLayout
// （尾跳 0x51730 为 objc_msgSend stub；+0x20 为 iconImageView ivar 近似）。
void SBRefreshIconShadowLayout(id iconView) {
    id target = SBValueForIvar(iconView, "_iconImageView") ?: iconView;
    SBRefreshIconShadow(target, NO);
    if ([target isKindOfClass:[UIView class]])
        [(UIView *)target setNeedsLayout];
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

// SBIconViewNeedsDockReflection 0x4027c(416B)：近似。
BOOL SBIconViewNeedsDockReflection(id iconView) {
    if (!SBXDockReflectionEnabled() || !iconView) return NO;
    if (!SBIsDockIconView(iconView)) return NO;
    UIView *view = [iconView isKindOfClass:[UIView class]] ? iconView : nil;
    if (!view || [view isHidden] || [view alpha] <= 0.01) return NO;
    id imageView = SBXMsg(iconView, NSSelectorFromString(@"iconImageView"));
    UIImage *image = SBXMsg(imageView, @selector(image));
    return image != nil;
}

// SBEnsureDockReflectionView 0x3fa28(732B)：近似。
id SBEnsureDockReflectionView(id iconView, const void *key) {
    if (![iconView isKindOfClass:[UIView class]]) return nil;
    const void *assocKey = key ?: &sbxKeyDockReflection;
    id existing = objc_getAssociatedObject(iconView, assocKey);
    if ([existing isKindOfClass:[UIImageView class]]) return existing;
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
    UIImageView *reflection = SBXDockReflectionViewOf(iconView);
    [reflection setHidden:YES];
    [reflection removeFromSuperview];
    objc_setAssociatedObject(iconView, &sbxKeyDockReflection, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// SBInvalidateDockReflection 0x40740(216B)：近似。递增代次使待执行更新失效。
void SBInvalidateDockReflection(id iconView) {
    if (!iconView) return;
    SBXBumpDockReflectionGeneration(iconView);
    [SBXDockReflectionViewOf(iconView) setHidden:YES];
}

// SBClearDockReflection 0x40818(356B)：近似。
void SBClearDockReflection(id iconView) {
    if (!iconView) return;
    SBXBumpDockReflectionGeneration(iconView);
    UIImageView *reflection = SBXDockReflectionViewOf(iconView);
    [reflection setImage:nil];
    [reflection setHidden:YES];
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
        id imageView = SBXMsg(strongIconView,
                              NSSelectorFromString(@"iconImageView"));
        UIImage *image = SBXMsg(imageView, @selector(image));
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

// ---- 液态玻璃材质（SBXL*）----
// 路由表由 SBXLRegisterMaterialHost(0xde78，导出 API 非本批原型) 注册；
// 此处以静态数组保存，SBXLHandleMaterialView 按 matcher 匹配后注入玻璃。
static NSMutableArray *sbxMaterialRoutes;
static void SBXRegisterMaterialRouteInternal(id route) {
    if (!route) return;
    if (!sbxMaterialRoutes) sbxMaterialRoutes = [NSMutableArray array];
    [sbxMaterialRoutes addObject:route];
}

// SBXLHandleMaterialView 0x41168(1160B)：近似(低)。
// liquidGlassDockEnabled 且 view 在窗口中时，遍历已注册路由：
// matcher 命中则按 outset/cornerRadiusProvider/groupName 注入或同步玻璃，
// postInstall 回调收尾。arg=YES 表示刚入窗/入父视图（强制重装）。
void SBXLHandleMaterialView(UIView *view, BOOL arg) {
    if (!sb_liquidGlassDockEnabled) return;
    if (![view isKindOfClass:[UIView class]] || ![view window]) return;
    for (id route in [sbxMaterialRoutes copy]) {
        id matcher = SBXMsg(route, NSSelectorFromString(@"matcher"));
        BOOL matches = YES;
        if (matcher) {
            // matcher 为 BOOL(^)(UIView*)
            matches = ((BOOL (^)(UIView *))matcher)(view);
        }
        if (!matches) continue;
        if (!arg && SBXLMaterialHasGlass(view, kSBXLGlassKey)) {
            SBXLHandleMaterialGeometry(view);
            continue;
        }
        id groupName = SBXMsg(route, NSSelectorFromString(@"groupName"));
        (void)groupName;
        // 注入标记：真实玻璃视图由 SBXLiveBackdropView 承担（类本体为
        // 另一子任务范围），此处以关联对象记录已注入状态。
        UIView *glass = objc_getAssociatedObject(view, kSBXLGlassKey);
        if (!glass) {
            Class backdropCls = SBXCls(@"SBXLiveBackdropView");
            glass = backdropCls ? [[backdropCls alloc] initWithFrame:[view bounds]]
                                : [[UIView alloc] initWithFrame:[view bounds]];
            [glass setUserInteractionEnabled:NO];
            [glass setAutoresizingMask:UIViewAutoresizingFlexibleWidth |
                                       UIViewAutoresizingFlexibleHeight];
            [view insertSubview:glass atIndex:0];
            objc_setAssociatedObject(view, kSBXLGlassKey, glass,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [glass setFrame:[view bounds]];
        [[glass layer] setCornerRadius:[[view layer] cornerRadius]];
        [[glass layer] setCornerCurve:[[view layer] cornerCurve]];
        [[glass layer] setMasksToBounds:YES];
        id postInstall = SBXMsg(route, NSSelectorFromString(@"postInstall"));
        if (postInstall)
            ((void (^)(UIView *, id))postInstall)(view, glass);
    }
    (void)SBXRegisterMaterialRouteInternal;
}

// SBXLHandleMaterialGeometry 0x416c4(204B)：近似。同步玻璃子视图几何。
void SBXLHandleMaterialGeometry(UIView *view) {
    if (![view isKindOfClass:[UIView class]]) return;
    UIView *glass = objc_getAssociatedObject(view, kSBXLGlassKey);
    if (![glass isKindOfClass:[UIView class]]) return;
    [glass setFrame:[view bounds]];
    [[glass layer] setCornerRadius:[[view layer] cornerRadius]];
    [[glass layer] setCornerCurve:[[view layer] cornerCurve]];
}

// ---- 更换桌面图标快捷菜单 ----
static BOOL SBXIsChangeIconItemType(NSString *type) {
    return [type isEqualToString:@"com.wkk.systembox.changeDesktopIcons"] ||
           [type isEqualToString:@"com.wkk.systembox.changeDesktopBadge"];
}
// SBIsChangeIconShortcutItem 0x41b5c(208B)：近似（isEqualToString: 确证）。
BOOL SBIsChangeIconShortcutItem(id item) {
    NSString *type = SBXStringValue(SBXMsg(item, @selector(type)));
    return SBXIsChangeIconItemType(type);
}

// SBChangeIconShortcutItems 0x41790(972B)：近似。
NSArray *SBChangeIconShortcutItems(NSArray *items, id iconView) {
    if (!sb_changeDesktopIcons && !sb_batchChangeDesktopIcons &&
        !sb_irregularChangeDesktopIcons) return items;
    if (sb_changeDesktopIconsShortcutHidden) return items;
    NSMutableArray *result = items ? [items mutableCopy] : [NSMutableArray array];
    for (id item in [result copy]) {
        if (SBIsChangeIconShortcutItem(item)) [result removeObject:item];
    }
    Class itemCls = SBXCls(@"SBSApplicationShortcutItem");
    if (!itemCls) return result;
    id item = [[itemCls alloc] init];
    SBXMsgVoidId(item, @selector(setType:),
                 @"com.wkk.systembox.changeDesktopIcons");
    SBXMsgVoidId(item, @selector(setLocalizedTitle:), @"更换图标");
    [result addObject:item];
    (void)iconView;
    return [result copy];
}

// SBHandleChangeIconShortcutItem 0x41c84(560B)：近似。
// 命中时打开换图标 UI（照片选择器代理类 SBCustomDesktopIconPhotoPickerDelegate
// 本体为另一子任务范围，此处以通知/代理实例触发为结构级重构）。
BOOL SBHandleChangeIconShortcutItem(id item, NSString *bundleID,
                                    id iconView, BOOL arg) {
    if (!SBIsChangeIconShortcutItem(item)) return NO;
    NSString *targetBundleID = SBXStringValue(bundleID);
    if (!targetBundleID) {
        id icon = SBXIconOfIconView(iconView);
        targetBundleID = SBXBundleIDOfIcon(icon);
    }
    if (![targetBundleID length]) return YES;
    Class delegateCls = SBXCls(@"SBCustomDesktopIconPhotoPickerDelegate");
    id delegate = delegateCls ? [[delegateCls alloc] init] : nil;
    SBXMsgVoidId(delegate, NSSelectorFromString(@"setBundleIdentifier:"),
                 targetBundleID);
    // 保留代理直至选择完成（关联到 iconView 或通知中心对象）
    if (iconView && delegate)
        objc_setAssociatedObject(iconView, &sbxKeyGestureTarget, delegate,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"com.wkk.systembox.changeDesktopIcons"
                      object:targetBundleID
                    userInfo:delegate ? @{@"delegate": delegate} : nil];
    (void)arg;
    return YES;
}

// ---- 通知自定义图标 ----
static NSString *SBXBundleIDFromNotificationRequest(id request) {
    if (!request) return nil;
    for (NSString *selName in @[@"sectionIdentifier", @"bundleIdentifier",
                                @"applicationIdentifier"]) {
        NSString *value = SBXStringValue(SBXMsg(request, NSSelectorFromString(selName)));
        if (value) return value;
    }
    id associated = objc_getAssociatedObject(request, kSBXSectionIdentifierKey_742e8);
    NSString *value = SBXStringValue(associated);
    if (value) return value;
    id content = SBXMsg(request, NSSelectorFromString(@"content"));
    return SBXStringValue(SBXMsg(content, NSSelectorFromString(@"sectionIdentifier")));
}
static UIImageView *SBXBadgeImageViewIn(UIView *view) {
    if (![view isKindOfClass:[UIView class]]) return nil;
    if ([view isKindOfClass:[UIImageView class]] &&
        (SBXClassNameContains(view, @"Badge") ||
         SBXClassNameContains(view, @"Icon"))) return (UIImageView *)view;
    __block UIImageView *found = nil;
    SBXWalkSubviews(view, ^(UIView *sub) {
        if (found || ![sub isKindOfClass:[UIImageView class]]) return;
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"Badge"] || [name containsString:@"Icon"])
            found = (UIImageView *)sub;
    });
    if (found) return found;
    // 退而取第一个有图的 imageView
    SBXWalkSubviews(view, ^(UIView *sub) {
        if (!found && [sub isKindOfClass:[UIImageView class]] &&
            [(UIImageView *)sub image]) found = (UIImageView *)sub;
    });
    return found;
}
static void SBXApplyCustomImageToBadgeView(id badgeView, NSString *bundleID) {
    if (!badgeView || ![bundleID length]) return;
    UIImageView *imageView = SBXBadgeImageViewIn(badgeView);
    if (!imageView && [badgeView isKindOfClass:[UIImageView class]])
        imageView = badgeView;
    if (!imageView) return;
    CGSize size = [imageView bounds].size;
    if (size.width <= 0 && [imageView image]) size = [imageView image].size;
    UIImage *custom = SBCustomIconImage(bundleID, size);
    if (!custom) return;
    [imageView setImage:custom];
    [[imageView layer] setCornerRadius:size.width * 0.2237];
    [[imageView layer] setCornerCurve:kCACornerCurveContinuous];
    [[imageView layer] setMasksToBounds:YES];
    objc_setAssociatedObject(imageView, &sbxKeyBadgeCustom, bundleID,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
}

// SBUpdateNotificationCustomIcon 0x429d4(500B)：近似。
void SBUpdateNotificationCustomIcon(id lookView, id request) {
    if (!lookView || !request) return;
    NSString *bundleID = SBXBundleIDFromNotificationRequest(request);
    if (![bundleID length]) return;
    id badgedIconView = SBXMsg(lookView, NSSelectorFromString(@"badgedIconView")) ?:
                        SBValueForIvar(lookView, "_badgedIconView");
    if (badgedIconView) {
        SBApplyCustomIconToBadgedIconView(badgedIconView);
        SBApplyCustomIconToBadgeViews(badgedIconView);
        return;
    }
    if ([lookView isKindOfClass:[UIView class]]) {
        SBXWalkSubviews(lookView, ^(UIView *sub) {
            if (SBXClassNameContains(sub, @"BadgedIcon") ||
                SBXClassNameContains(sub, @"Badge")) {
                SBXApplyCustomImageToBadgeView(sub, bundleID);
            }
        });
    }
}

// SBMarkCommunicationAvatarCustom 0x42c00(132B)：近似。
// 给通讯头像打标记，使其后续 setImage 走自定义图标（关联对象标记）。
void SBMarkCommunicationAvatarCustom(id avatar) {
    if (!avatar) return;
    objc_setAssociatedObject(avatar, &sbxKeyBadgeCustom, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// SBApplyCustomIconToBadgedIconView 0x42c84(756B)：近似。
void SBApplyCustomIconToBadgedIconView(id badgedIconView) {
    if (!badgedIconView) return;
    NSString *bundleID = SBXStringValue(
        objc_getAssociatedObject(badgedIconView, kSBXBundleIdentifierKey_742f8));
    if (!bundleID) {
        id request = SBXMsg(badgedIconView,
                            NSSelectorFromString(@"notificationRequest"));
        bundleID = SBXBundleIDFromNotificationRequest(request);
    }
    if (!bundleID) {
        bundleID = SBXStringValue(SBXMsg(badgedIconView,
            NSSelectorFromString(@"sectionIdentifier")));
    }
    if (![bundleID length]) return;
    id iconView = SBXMsg(badgedIconView, NSSelectorFromString(@"iconView")) ?:
                  SBValueForIvar(badgedIconView, "_iconView");
    SBXApplyCustomImageToBadgeView(iconView ?: badgedIconView, bundleID);
}
void SBXApplyCustomBadgeIcon_42c84(id badgedIconView) { // 同址转发
    SBApplyCustomIconToBadgedIconView(badgedIconView);
}

// SBApplyCustomIconToBadgeViews 0x42f78(712B)：近似。遍历 badgeViews 逐个应用。
void SBApplyCustomIconToBadgeViews(id badgedIconView) {
    if (!badgedIconView) return;
    NSString *bundleID = SBXStringValue(
        objc_getAssociatedObject(badgedIconView, kSBXBundleIdentifierKey_742f8));
    if (!bundleID) {
        id request = SBXMsg(badgedIconView,
                            NSSelectorFromString(@"notificationRequest"));
        bundleID = SBXBundleIDFromNotificationRequest(request);
    }
    id badgeViews = SBXMsg(badgedIconView, NSSelectorFromString(@"badgeViews")) ?:
                    SBValueForIvar(badgedIconView, "_badgeViews");
    if ([badgeViews isKindOfClass:[NSArray class]]) {
        for (id badgeView in badgeViews) {
            NSString *badgeBundleID = bundleID ?:
                SBXStringValue(objc_getAssociatedObject(badgeView,
                                                       kSBXBundleIdentifierKey_742f8));
            if ([badgeBundleID length])
                SBXApplyCustomImageToBadgeView(badgeView, badgeBundleID);
        }
        return;
    }
    if ([badgedIconView isKindOfClass:[UIView class]] && [bundleID length]) {
        SBXWalkSubviews(badgedIconView, ^(UIView *sub) {
            if (SBXClassNameContains(sub, @"Badge"))
                SBXApplyCustomImageToBadgeView(sub, bundleID);
        });
    }
}
void SBXFixBrandingBadge_42f78(id badgedIconView) { // 同址转发
    SBApplyCustomIconToBadgeViews(badgedIconView);
}

// SBBrandingBadgeCustomImage 0x437f8(384B)：近似。
// 由 badge 关联的 bundleID 取自定义图并按原图/bounds 尺寸缩放；无则 nil。
UIImage *SBBrandingBadgeCustomImage(id badge, UIImage *image) {
    if (!badge) return nil;
    NSString *bundleID = SBXStringValue(
        objc_getAssociatedObject(badge, kSBXBundleIdentifierKey_742f8));
    if (!bundleID) {
        id badgedIconView = SBXMsg(badge, NSSelectorFromString(@"badgedIconView")) ?:
                            SBValueForIvar(badge, "_badgedIconView");
        bundleID = SBXStringValue(objc_getAssociatedObject(
            badgedIconView, kSBXBundleIdentifierKey_742f8));
        if (!bundleID) {
            id request = SBXMsg(badgedIconView,
                                NSSelectorFromString(@"notificationRequest"));
            bundleID = SBXBundleIDFromNotificationRequest(request);
        }
    }
    if (![bundleID length]) return nil;
    CGSize size = image ? image.size : CGSizeZero;
    if (size.width <= 0 && [badge isKindOfClass:[UIView class]])
        size = [(UIView *)badge bounds].size;
    return SBCustomIconImage(bundleID, size);
}

// SBSubordinateCustomIcon 0x43978(208B)：近似。
// icon 为 UIImage 时按 view 关联 bundleID 换自定义图；为图标对象时同理。
id SBSubordinateCustomIcon(id view, id icon) {
    NSString *bundleID = SBXStringValue(
        objc_getAssociatedObject(view, kSBXBundleIdentifierKey_742f8));
    if (!bundleID) bundleID = SBXBundleIDOfIcon(icon);
    if (![bundleID length]) return nil;
    CGSize size = [icon isKindOfClass:[UIImage class]]
        ? [(UIImage *)icon size] : CGSizeZero;
    if (size.width <= 0 && [view isKindOfClass:[UIView class]])
        size = [(UIView *)view bounds].size;
    return SBCustomIconImage(bundleID, size);
}
UIImage *SBXCustomSubordinateIcon_43978(id view, UIImage *icon) { // 同址转发
    return SBSubordinateCustomIcon(view, icon);
}

// SBXApplyCustomTitleIcon_43a48(228B)：近似。切换器标题项图标换自定义图。
void SBXApplyCustomTitleIcon_43a48(id titleItem) {
    if (!titleItem) return;
    NSString *bundleID = SBXStringValue(
        objc_getAssociatedObject(titleItem, kSBXBundleIdentifierKey_742f8));
    if (!bundleID) {
        id displayItem = SBXMsg(titleItem, NSSelectorFromString(@"displayItem"));
        bundleID = SBXStringValue(SBXMsg(displayItem,
            NSSelectorFromString(@"bundleIdentifier")));
    }
    if (![bundleID length]) return;
    id iconView = SBXMsg(titleItem, NSSelectorFromString(@"iconView")) ?:
                  SBValueForIvar(titleItem, "_iconView");
    SBXApplyCustomImageToBadgeView(iconView ?: titleItem, bundleID);
}

// SBXCustomIconForBundle_43b2c(300B)：近似（stringByAppendingString: 确证，
// 原实现拼路径取图；此处复用文件布局逻辑）。
UIImage *SBXCustomIconForBundle_43b2c(NSString *bundleId, CGSize size) {
    if (![bundleId length]) return nil;
    UIImage *custom = SBXCustomIconFileImage(bundleId);
    if (!custom) return nil;
    return SBXResizedImage(custom, size);
}

// SBXApplyBlurCustomIcon_43cf4(472B)：近似。
// 应用模糊背景图标换自定义图（bounds 取尺寸）。
void SBXApplyBlurCustomIcon_43cf4(id view) {
    if (!view) return;
    NSString *bundleID = SBXStringValue(
        objc_getAssociatedObject(view, kSBXBundleIdentifierKey_742f8));
    if (!bundleID) {
        id app = SBXMsg(view, NSSelectorFromString(@"application"));
        bundleID = SBXBundleIDOfIcon(app);
    }
    if (![bundleID length]) return;
    SBXApplyCustomImageToBadgeView(view, bundleID);
}

// ---- 文件夹首图标 overlay / 缩放收尾 ----
// SBUpdateFirstAppOverlay 0x4b364(2400B)：近似(低)。
// showFolderAsFirstIcon 时把文件夹内第一个 App 的图标盖到文件夹图标上。
void SBUpdateFirstAppOverlay(id folderIconImageView, BOOL arg) {
    if (![folderIconImageView isKindOfClass:[UIView class]]) return;
    UIView *host = folderIconImageView;
    static const NSInteger overlayTag = 0x534258; // 'SBX' 近似
    UIView *existing = [host viewWithTag:overlayTag];
    if (!sb_showFolderAsFirstIcon) {
        [existing removeFromSuperview];
        objc_setAssociatedObject(host, &sbxKeyFirstAppOverlay, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    id folderIcon = SBXMsg(host, NSSelectorFromString(@"_folderIcon")) ?:
                    SBValueForIvar(host, "_folderIcon") ?:
                    SBXIconOfIconView(SBOwningIconView(host));
    id firstIcon = nil;
    id icons = SBXMsg(folderIcon, NSSelectorFromString(@"icons"));
    if ([icons isKindOfClass:[NSArray class]] && [icons count])
        firstIcon = [icons firstObject];
    if (!firstIcon) {
        id folder = SBXMsg(folderIcon, NSSelectorFromString(@"folder"));
        id list = SBXMsg(folder, NSSelectorFromString(@"icons"));
        if ([list isKindOfClass:[NSArray class]] && [list count])
            firstIcon = [list firstObject];
    }
    NSString *bundleID = SBXBundleIDOfIcon(firstIcon);
    UIImage *image = nil;
    if ([bundleID length])
        image = SBCustomIconImage(bundleID, [host bounds].size);
    if (!image && firstIcon) {
        // 经系统图标图接口取图（近似 selector）
        SEL sel = NSSelectorFromString(@"iconImageWithInfo:");
        (void)sel;
        image = SBXMsg(firstIcon, NSSelectorFromString(@"iconImage"));
    }
    if (![image isKindOfClass:[UIImage class]]) {
        [existing removeFromSuperview];
        return;
    }
    UIImageView *overlay = [existing isKindOfClass:[UIImageView class]]
        ? (UIImageView *)existing : nil;
    if (!overlay) {
        overlay = [[UIImageView alloc] initWithFrame:[host bounds]];
        [overlay setTag:overlayTag];
        [overlay setContentMode:UIViewContentModeScaleAspectFit];
        [overlay setUserInteractionEnabled:NO];
        [host addSubview:overlay];
        objc_setAssociatedObject(host, &sbxKeyFirstAppOverlay, overlay,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGFloat scale = sb_folderPreviewIconScale > 0 ? sb_folderPreviewIconScale : 0.85;
    CGRect bounds = [host bounds];
    CGFloat width = bounds.size.width * scale;
    CGFloat height = bounds.size.height * scale;
    [overlay setFrame:CGRectMake((bounds.size.width - width) / 2,
                                 (bounds.size.height - height) / 2,
                                 width, height)];
    [overlay setImage:image];
    [[overlay layer] setCornerRadius:width * 0.2237];
    [[overlay layer] setCornerCurve:kCACornerCurveContinuous];
    [[overlay layer] setMasksToBounds:YES];
    [overlay setHidden:NO];
    [host bringSubviewToFront:overlay];
    (void)arg;
}

// SBFinalizeFolderIconScale 0x4cec8(220B)：近似（selector 确证）。
void SBFinalizeFolderIconScale(id iconView) {
    if (!iconView) return;
    SBXMsgVoidId(iconView, NSSelectorFromString(@"removeAllIconAnimations"), nil);
    if ([iconView respondsToSelector:@selector(setTransform:)])
        [(UIView *)iconView setTransform:CGAffineTransformIdentity];
    id container = SBXMsg(iconView, NSSelectorFromString(@"contentContainerView"));
    if ([container isKindOfClass:[UIView class]])
        [(UIView *)container setTransform:CGAffineTransformIdentity];
    if ([iconView respondsToSelector:
            NSSelectorFromString(@"_systemBoxUpdateHomeIconScale")])
        SBXMsg(iconView, NSSelectorFromString(@"_systemBoxUpdateHomeIconScale"));
}

// ---- 自定义图标图生成（iconImageInfo 路径）----
static UIImage *SBXMaskedIconImage(UIImage *image, SBIconImageInfo info) {
    if (!image) return nil;
    CGSize size = info.size.width > 0 ? info.size : image.size;
    CGFloat radius = info.continuousCornerRadius > 0
        ? info.continuousCornerRadius : size.width * 0.2237;
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = info.scale > 0 ? info.scale : [UIScreen mainScreen].scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGRect rect = CGRectMake(0, 0, size.width, size.height);
        [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius] addClip];
        [image drawInRect:rect];
    }];
}
static UIImage *SBXCustomImageForBundleID(NSString *bundleID, SBIconImageInfo info,
                                          BOOL masked) {
    if (![bundleID length]) return nil;
    UIImage *custom = SBXCustomIconFileImage(bundleID);
    if (!custom) return nil;
    if (masked) return SBXMaskedIconImage(custom, info);
    CGSize size = info.size.width > 0 ? info.size : custom.size;
    return SBXResizedImage(custom, size);
}

// SBXCustomIconImage_43ecc(364B)：近似。带圆角遮罩的自定义图标。
UIImage *SBXCustomIconImage_43ecc(id icon, SBIconImageInfo info) {
    return SBXCustomImageForBundleID(SBXBundleIDOfIcon(icon), info, YES);
}
// SBXCustomUnmaskedIconImage_44038(600B)：近似。无遮罩版（renderer 确证）。
UIImage *SBXCustomUnmaskedIconImage_44038(id icon, SBIconImageInfo info) {
    return SBXCustomImageForBundleID(SBXBundleIDOfIcon(icon), info, NO);
}
// SBXCustomImageForIcon_44478(156B)：近似。转发遮罩版。
UIImage *SBXCustomImageForIcon_44478(id icon, SBIconImageInfo info) {
    return SBXCustomIconImage_43ecc(icon, info);
}
// SBXCustomUnmaskedImageForIcon_358c4(108B)：精确结构——
// bundleID=helper0x3286c(icon) 后 helper0x34b20(bundleID) 取图
// （反汇编两段 bl 确证；两内部函数不在本批原型内，以文件布局等价实现）。
UIImage *SBXCustomUnmaskedImageForIcon_358c4(id icon) {
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    if (![bundleID length]) return nil;
    return SBXCustomIconFileImage(bundleID);
}
// SBXFolderGridCellCustomImage_44514(276B)：近似。
UIImage *SBXFolderGridCellCustomImage_44514(Class cls, CGSize size, id icon) {
    (void)cls;
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    if (![bundleID length]) return nil;
    UIImage *custom = SBXCustomIconFileImage(bundleID);
    if (!custom) return nil;
    SBIconImageInfo info = {size, [UIScreen mainScreen].scale,
                            size.width * 0.2237};
    return SBXMaskedIconImage(custom, info);
}

// SBXIconOfImageView_35930(200B)：近似。imageView.icon 或其 iconView 的 icon。
id SBXIconOfImageView_35930(id imageView) {
    if (!imageView) return nil;
    id icon = SBXMsg(imageView, @selector(icon)) ?:
              SBValueForIvar(imageView, "_icon");
    if (icon) return icon;
    id iconView = SBOwningIconView(imageView);
    return SBXIconOfIconView(iconView);
}

// SBXIconImageInfoOf_35ab0(212B)：近似。
// 从对象取 size/scale/cornerRadius 组装 SBIconImageInfo（4×double）。
SBIconImageInfo SBXIconImageInfoOf_35ab0(id obj) {
    SBIconImageInfo info = {CGSizeZero, [UIScreen mainScreen].scale, 0};
    if ([obj isKindOfClass:[UIView class]]) {
        info.size = [(UIView *)obj bounds].size;
        info.continuousCornerRadius = [[(UIView *)obj layer] cornerRadius];
    }
    id image = SBXMsg(obj, @selector(image));
    if ([image isKindOfClass:[UIImage class]] && info.size.width <= 0)
        info.size = [(UIImage *)image size];
    if (info.size.width <= 0) info.size = CGSizeMake(60, 60);
    if (info.continuousCornerRadius <= 0)
        info.continuousCornerRadius = info.size.width * 0.2237;
    return info;
}

// ---- 时钟图标 ----
static NSMutableSet *sbxClockIcons;
static NSLock *sbxClockIconsLock;
// SBXRegisterClockIcon_36094(180B)：近似（lock/addObject:/unlock 确证）。
void SBXRegisterClockIcon_36094(id icon) {
    if (!icon) return;
    if (!SBXClassNameContains(icon, @"Clock") &&
        ![SBXBundleIDOfIcon(icon) isEqualToString:@"com.apple.mobiletimer"])
        return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sbxClockIcons = [NSMutableSet set];
        sbxClockIconsLock = [[NSLock alloc] init];
    });
    [sbxClockIconsLock lock];
    [sbxClockIcons addObject:icon];
    [sbxClockIconsLock unlock];
}

// SBXHideClockHandsIfCustom_442ac(460B)：近似。
// 时钟图标被自定义图替换时隐藏指针子视图。
void SBXHideClockHandsIfCustom_442ac(id imageView) {
    if (![imageView isKindOfClass:[UIView class]]) return;
    id icon = SBXIconOfImageView_35930(imageView);
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    BOOL isClock = [bundleID isEqualToString:@"com.apple.mobiletimer"] ||
                   SBXClassNameContains(icon, @"Clock");
    if (!isClock) return;
    BOOL hasCustom = SBXCustomIconFileImage(bundleID) != nil;
    SBXWalkSubviews(imageView, ^(UIView *sub) {
        NSString *name = NSStringFromClass([sub class]);
        if ([name containsString:@"ClockHand"] ||
            [name containsString:@"HandView"] ||
            [name containsString:@"SecondHand"]) {
            [sub setHidden:hasCustom];
            if (hasCustom) [sub setAlpha:0];
        }
    });
    objc_setAssociatedObject(imageView, &sbxKeyClockHandsHidden, @(hasCustom),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// ---- 自定义图标 overlay ----
static UIImageView *SBXCustomOverlayOf(id imageView) {
    id overlay = objc_getAssociatedObject(imageView, &sbxKeyCustomOverlay);
    return [overlay isKindOfClass:[UIImageView class]] ? overlay : nil;
}
// SBXClearCustomIconOverlay_44628(128B)：近似。
void SBXClearCustomIconOverlay_44628(id imageView) {
    UIImageView *overlay = SBXCustomOverlayOf(imageView);
    [overlay setImage:nil];
    [overlay setHidden:YES];
    [overlay removeFromSuperview];
    objc_setAssociatedObject(imageView, &sbxKeyCustomOverlay, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// SBXApplyCustomIconOverlay_33cbc(216B)：近似。
void SBXApplyCustomIconOverlay_33cbc(id imageView) {
    if (![imageView isKindOfClass:[UIView class]]) return;
    id icon = SBXIconOfImageView_35930(imageView);
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    UIImage *custom = [bundleID length] ? SBXCustomIconFileImage(bundleID) : nil;
    if (!custom) {
        SBXClearCustomIconOverlay_44628(imageView);
        return;
    }
    UIView *host = imageView;
    UIImageView *overlay = SBXCustomOverlayOf(imageView);
    if (!overlay) {
        overlay = [[UIImageView alloc] initWithFrame:[host bounds]];
        [overlay setContentMode:UIViewContentModeScaleAspectFill];
        [overlay setUserInteractionEnabled:NO];
        [overlay setAutoresizingMask:UIViewAutoresizingFlexibleWidth |
                                     UIViewAutoresizingFlexibleHeight];
        [host addSubview:overlay];
        objc_setAssociatedObject(imageView, &sbxKeyCustomOverlay, overlay,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [overlay setFrame:[host bounds]];
    [overlay setImage:SBXMaskedIconImage(custom,
                                          SBXIconImageInfoOf_35ab0(imageView))];
    [[overlay layer] setCornerRadius:[host bounds].size.width * 0.2237];
    [[overlay layer] setCornerCurve:kCACornerCurveContinuous];
    [[overlay layer] setMasksToBounds:YES];
    [overlay setHidden:NO];
    [host bringSubviewToFront:overlay];
}
// SBXCustomContentsImage_35158(440B)：近似。contentsImage 的自定义替代图。
UIImage *SBXCustomContentsImage_35158(id imageView) {
    id icon = SBXIconOfImageView_35930(imageView);
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    if (![bundleID length]) return nil;
    UIImage *custom = SBXCustomIconFileImage(bundleID);
    if (!custom) return nil;
    return SBXMaskedIconImage(custom, SBXIconImageInfoOf_35ab0(imageView));
}
// SBXApplyIconCornerRadius_35310(416B)：近似（selector 确证）。
void SBXApplyIconCornerRadius_35310(id imageView) {
    if (![imageView isKindOfClass:[UIView class]]) return;
    UIView *view = imageView;
    CGFloat width = [view bounds].size.width;
    CALayer *layer = [view layer];
    [layer setCornerRadius:width * 0.2237];
    [layer setCornerCurve:kCACornerCurveContinuous];
    [layer setMasksToBounds:YES];
    UIImageView *overlay = SBXCustomOverlayOf(imageView);
    if (overlay) {
        [[overlay layer] setCornerRadius:width * 0.2237];
        [[overlay layer] setCornerCurve:kCACornerCurveContinuous];
        [[overlay layer] setMasksToBounds:YES];
    }
}
// SBXSyncIconViewVisibility_354b0(284B)：近似。
// overlay 与所属 iconView 的 hidden/alpha 同步（类名 SBIconView 确证）。
void SBXSyncIconViewVisibility_354b0(id imageView) {
    if (![imageView isKindOfClass:[UIView class]]) return;
    id iconView = SBOwningIconView(imageView);
    UIView *reference = [iconView isKindOfClass:[UIView class]]
        ? iconView : (UIView *)imageView;
    UIImageView *overlay = SBXCustomOverlayOf(imageView);
    if (overlay) {
        [overlay setHidden:[reference isHidden]];
        [overlay setAlpha:[reference alpha]];
    }
}

// ---- 桌面角标自定义快捷菜单 ----
// SBXIsChangeDesktopBadgeShortcut_449fc(140B)：近似。
BOOL SBXIsChangeDesktopBadgeShortcut_449fc(id shortcutItem) {
    NSString *type = SBXStringValue(SBXMsg(shortcutItem, @selector(type)));
    return [type isEqualToString:@"com.wkk.systembox.changeDesktopBadge"];
}
// SBXBundleIdForIconView_44a88(224B)：近似（selector 确证）。
NSString *SBXBundleIdForIconView_44a88(id iconView) {
    NSString *bundleID = SBXStringValue(SBXMsg(iconView,
        NSSelectorFromString(@"applicationBundleIdentifierForShortcuts")));
    if (bundleID) return bundleID;
    return SBXBundleIDOfIcon(SBXIconOfIconView(iconView));
}
// SBXShortcutItemsWithBadgeEntry_446a8(852B)：近似。
NSArray *SBXShortcutItemsWithBadgeEntry_446a8(NSArray *items, id iconView) {
    if (!sb_desktopBadgeCustom) return items;
    if (sb_desktopBadgeCustomShortcutHidden) return items;
    if (![SBXBundleIdForIconView_44a88(iconView) length]) return items;
    NSMutableArray *result = items ? [items mutableCopy] : [NSMutableArray array];
    for (id item in [result copy]) {
        if (SBXIsChangeDesktopBadgeShortcut_449fc(item))
            [result removeObject:item];
    }
    Class itemCls = SBXCls(@"SBSApplicationShortcutItem");
    if (!itemCls) return result;
    id item = [[itemCls alloc] init];
    SBXMsgVoidId(item, @selector(setType:),
                 @"com.wkk.systembox.changeDesktopBadge");
    SBXMsgVoidId(item, @selector(setLocalizedTitle:), @"更换角标");
    [result addObject:item];
    return [result copy];
}
// SBXPresentChangeBadgeUI_44b68(1624B)：近似(低)。
// 弹出角标更换 UI（照片选择器）；代理类本体为另一子任务范围，
// 此处以 keyWindow/rootViewController 呈现选择器为结构级重构。
void SBXPresentChangeBadgeUI_44b68(NSString *bundleId, id iconView) {
    if (![bundleId length]) return;
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *keyWindow = nil;
    for (UIWindow *window in [app windows]) {
        if ([window isKeyWindow]) { keyWindow = window; break; }
    }
    UIViewController *rootVC = [keyWindow rootViewController];
    while ([rootVC presentedViewController])
        rootVC = [rootVC presentedViewController];
    if (!rootVC) return;
    Class delegateCls = SBXCls(@"SBCustomDesktopIconPhotoPickerDelegate");
    id delegate = delegateCls ? [[delegateCls alloc] init] : nil;
    SBXMsgVoidId(delegate, NSSelectorFromString(@"setBundleIdentifier:"), bundleId);
    if (iconView && delegate)
        objc_setAssociatedObject(iconView, &sbxKeyGestureTarget, delegate,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    [picker setSourceType:UIImagePickerControllerSourceTypePhotoLibrary];
    if (delegate && [delegate conformsToProtocol:
                        @protocol(UIImagePickerControllerDelegate)])
        [picker setDelegate:delegate];
    [rootVC presentViewController:picker animated:YES completion:nil];
}

// SBXLabelParametersWithCustomColor_45808(340B)：近似（selector 确证）。
id SBXLabelParametersWithCustomColor_45808(id params) {
    if (!sb_desktopTextCustom || !params) return params;
    id copy = SBXSafeCopy(params);
    if (!copy) return params;
    UIColor *color = [UIColor colorWithRed:sb_desktopTextColorRed
                                     green:sb_desktopTextColorGreen
                                      blue:sb_desktopTextColorBlue
                                     alpha:sb_desktopTextColorAlpha];
    SBXMsgVoidId(copy, NSSelectorFromString(@"setTextColor:"), color);
    SEL sel = NSSelectorFromString(@"setLegibilityStyle:");
    if ([copy respondsToSelector:sel])
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(copy, sel, 0);
    return copy;
}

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

// SBXHideView_3e4c4(116B)：精确（selector 确证）。
void SBXHideView_3e4c4(UIView *view) {
    if (![view isKindOfClass:[UIView class]]) return;
    [view setHidden:YES];
    [view setAlpha:0];
    [view setUserInteractionEnabled:NO];
}
static void SBHelper_0x3e4c4(UIView *v) { SBXHideView_3e4c4(v); } // 同址转发

// ---- 主屏手势安装（target 类本体为另一子任务范围，按类名实例化）----
static void SBXInstallHomeGesture(id rootFolderView, NSString *targetClassName,
                                  NSString *actionName, BOOL halfPull) {
    if (![rootFolderView isKindOfClass:[UIView class]]) return;
    UIView *view = rootFolderView;
    Class targetCls = SBXCls(targetClassName);
    if (!targetCls) return;
    // 已装同类 target 的手势则不重复装
    for (UIGestureRecognizer *gesture in [view gestureRecognizers]) {
        id target = objc_getAssociatedObject(gesture, &sbxKeyGestureTarget);
        if ([target isKindOfClass:targetCls]) return;
    }
    id target = [[targetCls alloc] init];
    UIPanGestureRecognizer *gesture = [[UIPanGestureRecognizer alloc]
        initWithTarget:target action:NSSelectorFromString(actionName)];
    [gesture setDelegate:target];
    if (halfPull) {
        [gesture setMinimumNumberOfTouches:1];
        [gesture setMaximumNumberOfTouches:1];
    }
    [gesture setCancelsTouchesInView:NO];
    [gesture setDelaysTouchesBegan:NO];
    [gesture setDelaysTouchesEnded:NO];
    objc_setAssociatedObject(gesture, &sbxKeyGestureTarget, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [view addGestureRecognizer:gesture];
}
// 以下五名按报告 §5 类顺序推断，近似。
void SBXInstallHomePullDownCCGesture_45bec(id rootFolderView) {
    SBXInstallHomeGesture(rootFolderView,
        @"SBHomePullDownControlCenterGestureTarget", @"handleHomePullDown:", NO);
}
void SBXInstallHomePullUpNCGesture_45d34(id rootFolderView) {
    SBXInstallHomeGesture(rootFolderView,
        @"SBHomePullUpNotificationCenterGestureTarget", @"handleHomePullUpNC:", NO);
}
void SBXInstallHomePullUpCCGesture_45e7c(id rootFolderView) {
    SBXInstallHomeGesture(rootFolderView,
        @"SBHomePullUpControlCenterGestureTarget", @"handleHomePullUpCC:", NO);
}
void SBXInstallHomePullDownNCGesture_45fc4(id rootFolderView) {
    SBXInstallHomeGesture(rootFolderView,
        @"SBHomePullDownNotificationCenterGestureTarget", @"handleHomePullDownNC:", NO);
}
void SBXInstallHomeHalfPullGesture_4610c(id rootFolderView) {
    SBXInstallHomeGesture(rootFolderView,
        @"SBHomeHalfPullGestureTarget", @"handleHomeHalfPull:", YES);
}

// SBXPrepareCustomIconsDirs_1a6fc(2660B)：近似。
// 建 CustomIcons/BatchIcons/IrregularIcons 目录，并把批量/异形目录中的
// 图片按文件名（bundleID）同步登记到 CustomIcons.plist。
void SBXPrepareCustomIconsDirs_1a6fc(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *dirs = @[
        SBXCustomIconsDir(),
        @"/var/mobile/Documents/SystemBox/BatchIcons",
        @"/var/mobile/Documents/SystemBox/IrregularIcons",
        @"/var/mobile/Library/Application Support/SystemBox"];
    for (NSString *dir in dirs) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES
                       attributes:nil error:nil];
    }
    NSString *plistPath =
        @"/var/mobile/Library/Application Support/SystemBox/CustomIcons.plist";
    NSMutableDictionary *map =
        [[NSDictionary dictionaryWithContentsOfFile:plistPath] mutableCopy] ?:
        [NSMutableDictionary dictionary];
    BOOL changed = NO;
    for (NSString *dir in @[@"/var/mobile/Documents/SystemBox/BatchIcons",
                            @"/var/mobile/Documents/SystemBox/IrregularIcons"]) {
        NSURL *url = [NSURL fileURLWithPath:dir isDirectory:YES];
        NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:url
            includingPropertiesForKeys:nil options:0 error:nil];
        files = [files sortedArrayUsingComparator:
            ^NSComparisonResult(NSURL *a, NSURL *b) {
                return [[a lastPathComponent] compare:[b lastPathComponent]];
            }];
        for (NSURL *file in files) {
            NSString *name = [file lastPathComponent];
            if (![[name pathExtension].lowercaseString isEqualToString:@"png"])
                continue;
            NSString *bundleID = [name stringByDeletingPathExtension];
            if (![bundleID length]) continue;
            NSString *dest = [SBXCustomIconsDir()
                stringByAppendingPathComponent:name];
            if (![fm fileExistsAtPath:dest])
                [fm copyItemAtPath:[file path] toPath:dest error:nil];
            if (![map[bundleID] isEqual:name]) {
                map[bundleID] = name;
                changed = YES;
            }
        }
    }
    if (changed) [map writeToFile:plistPath atomically:YES];
}

// ---- 锁屏/主屏手势安装与移除 ----
// 三个 Install* (0x37294/0x37828/0x378a4,各124B)：精确结构——
// 对应开关开且 target 全局为空、且未调度过时，置调度标志并
// dispatch_after(1.0s, main, block) 延迟安装（反汇编 0x3b9aca00ns 确证）。
static BOOL sbxDoubleTapLockScheduled, sbxLongPressLockScheduled;
static BOOL sbxKillBackgroundScheduled;
static id sbxDoubleTapLockTarget, sbxLongPressLockTarget, sbxKillBackgroundTarget;
void SBXInstallDoubleTapLock_37294(void) {
    if (sb_doubleTapToLock && sbxDoubleTapLockTarget) return;
    if (sbxDoubleTapLockScheduled) return;
    sbxDoubleTapLockScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        Class cls = SBXCls(@"SBDoubleTapLockGestureTarget");
        if (cls && !sbxDoubleTapLockTarget)
            sbxDoubleTapLockTarget = [[cls alloc] init];
        SBXRefreshIconControllerGestures_37920();
    });
}
void SBXInstallLongPressLock_37828(void) {
    if (sb_longPressToLock && sbxLongPressLockTarget) return;
    if (sbxLongPressLockScheduled) return;
    sbxLongPressLockScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        Class cls = SBXCls(@"SBLongPressLockGestureTarget");
        if (cls && !sbxLongPressLockTarget)
            sbxLongPressLockTarget = [[cls alloc] init];
        SBXRefreshIconControllerGestures_37920();
    });
}
void SBXInstallKillBackground_378a4(void) {
    if (sb_killBackgroundLongPress && sbxKillBackgroundTarget) return;
    if (sbxKillBackgroundScheduled) return;
    sbxKillBackgroundScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        Class cls = SBXCls(@"SBKillBackgroundGestureTarget");
        if (cls && !sbxKillBackgroundTarget)
            sbxKillBackgroundTarget = [[cls alloc] init];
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
    for (NSString *selName in @[@"_systemBoxRefreshGestures",
                                @"refreshGestures",
                                @"_updateGestureRecognizers"]) {
        SEL sel = NSSelectorFromString(selName);
        if ([controller respondsToSelector:sel]) {
            SBXMsg(controller, sel);
            return;
        }
    }
    UIView *view = SBXMsg(controller, @selector(view));
    if ([view isKindOfClass:[UIView class]]) {
        if (sb_doubleTapToLock) SBXInstallDoubleTapLockOnView_37310(view);
        if (sb_twoFingerDoubleTapClearNotifications)
            SBXInstallTwoFingerClearOnView_375a4(view);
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
    else if ([targetClassName isEqualToString:@"SBLongPressLockGestureTarget"])
        sbx_longPressLockGesture_743c0 = gesture;
    else if ([targetClassName isEqualToString:@"SBKillBackgroundGestureTarget"])
        sbx_killBackgroundGesture_743c8 = gesture;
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
        if (targetCls && [target isKindOfClass:targetCls])
            [view removeGestureRecognizer:gesture];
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

// SBXApplyLowPowerOnLock_367b0(192B)：近似（反汇编结构确证）。
// lowPowerOnLock 关时走 0x36b04 恢复路径；锁定时若当前非低电量，
// setPowerMode:1 fromSource:@"SystemBoxLockLPM" 并置已接管标志 0x7584e；
// 解锁时同样走恢复路径。
static BOOL sbxLowPowerTakenOver; // 0x7584e
static id SBXPowerModeService(void) { // 0x36ba0 sharedInstance
    for (NSString *name in @[@"_CDBatterySaver", @"CDBatterySaver",
                             @"PSLowPowerMode"]) {
        Class cls = SBXCls(name);
        id service = SBXMsg(cls, NSSelectorFromString(@"sharedInstance"));
        if (service) return service;
    }
    return nil;
}
static void SBXRestoreLowPower(void) { // 0x36b04
    if (!sbxLowPowerTakenOver) return;
    id service = SBXPowerModeService();
    SEL sel = NSSelectorFromString(@"setPowerMode:fromSource:");
    if ([service respondsToSelector:sel])
        ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(
            service, sel, 0, @"SystemBoxLockLPM");
    sbxLowPowerTakenOver = NO;
}
void SBXApplyLowPowerOnLock_367b0(BOOL locked) {
    if (!sb_lowPowerOnLock) { SBXRestoreLowPower(); return; }
    id service = SBXPowerModeService();
    if (!service) return;
    if (!locked) { SBXRestoreLowPower(); return; }
    SEL getSel = NSSelectorFromString(@"getPowerMode");
    NSInteger mode = [service respondsToSelector:getSel]
        ? ((NSInteger (*)(id, SEL))objc_msgSend)(service, getSel) : 0;
    if (mode != 0) return;
    SEL setSel = NSSelectorFromString(@"setPowerMode:fromSource:");
    if (![service respondsToSelector:setSel]) return;
    BOOL ok = ((BOOL (*)(id, SEL, NSInteger, id))objc_msgSend)(
        service, setSel, 1, @"SystemBoxLockLPM");
    if (ok) sbxLowPowerTakenOver = YES;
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

// ---- 切换器清屏按钮 ----
static NSMutableSet *sbxClearButtons;
static void SBXTrackClearButton(UIButton *button) {
    if (!sbxClearButtons) sbxClearButtons = [NSMutableSet set];
    if (button) [sbxClearButtons addObject:button];
}
// SBXSetClearButtonVisible_37ccc(488B)：近似（selector 确证）。
void SBXSetClearButtonVisible_37ccc(BOOL visible) {
    for (UIButton *button in [sbxClearButtons copy]) {
        [[button layer] removeAllAnimations];
        [button setTransform:visible ? CGAffineTransformIdentity
                                     : CGAffineTransformMakeScale(0.8, 0.8)];
        [button setAlpha:visible ? 1 : 0];
        [button setHidden:!visible];
    }
}
// SBXRemoveClearButton_46704(232B)：近似。
void SBXRemoveClearButton_46704(id obj) {
    UIView *host = [obj isKindOfClass:[UIView class]] ? obj
        : SBXMsg(obj, @selector(view));
    UIButton *button = objc_getAssociatedObject(obj, &sbxKeyClearButton);
    if (!button && host)
        button = objc_getAssociatedObject(host, &sbxKeyClearButton);
    if (button) {
        [[button layer] removeAllAnimations];
        [button removeFromSuperview];
        [sbxClearButtons removeObject:button];
    }
    objc_setAssociatedObject(obj, &sbxKeyClearButton, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (host) objc_setAssociatedObject(host, &sbxKeyClearButton, nil,
                                       OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// SBXInstallClearButton_46988(2136B)：近似(低)。
void SBXInstallClearButton_46988(id vc, UIView *view, id target) {
    if (!sb_switcherClearButtonEnabled) return;
    if (![view isKindOfClass:[UIView class]]) return;
    UIButton *existing = objc_getAssociatedObject(view, &sbxKeyClearButton);
    if (existing) {
        [view bringSubviewToFront:existing];
        return;
    }
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTranslatesAutoresizingMaskIntoConstraints:NO];
    [button setTintColor:[UIColor whiteColor]];
    [button setBackgroundColor:[UIColor clearColor]];
    CGFloat size = sb_switcherClearButtonSize > 0
        ? sb_switcherClearButtonSize : 80;
    CGFloat fontSize = sb_switcherClearButtonFontSize > 0
        ? sb_switcherClearButtonFontSize : 16;
    [[button titleLabel] setFont:[UIFont systemFontOfSize:fontSize
                                                   weight:UIFontWeightSemibold]];
    [button setTitle:@"清除全部" forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    UIImage *image = [UIImage systemImageNamed:@"xmark.circle.fill"];
    if (image) [button setImage:image forState:UIControlStateNormal];
    [[button layer] setCornerRadius:size / 2];
    [[button layer] setMasksToBounds:YES];
    id actionTarget = target ?: vc;
    SEL action = NSSelectorFromString(@"sb_switcherClearButtonTapped:");
    if ([actionTarget respondsToSelector:action])
        [button addTarget:actionTarget action:action
         forControlEvents:UIControlEventTouchUpInside];
    [view addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [[button widthAnchor] constraintEqualToConstant:size],
        [[button heightAnchor] constraintEqualToConstant:size],
        [[button centerXAnchor] constraintEqualToAnchor:[view centerXAnchor]],
        [[button bottomAnchor] constraintEqualToAnchor:[view bottomAnchor]
                                               constant:-40],
    ]];
    objc_setAssociatedObject(view, &sbxKeyClearButton, button,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (vc) objc_setAssociatedObject(vc, &sbxKeyClearButton, button,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SBXTrackClearButton(button);
}
// SBXScheduleClearButtonUpdate_467ec(280B)：近似。
void SBXScheduleClearButtonUpdate_467ec(id scrollView, NSTimeInterval delay) {
    if (!scrollView) return;
    __weak id weakScrollView = scrollView;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id strongScrollView = weakScrollView;
        if (!strongScrollView) return;
        UIView *view = [strongScrollView isKindOfClass:[UIView class]]
            ? strongScrollView : nil;
        if (!view || ![view window]) {
            SBXSetClearButtonVisible_37ccc(NO);
            return;
        }
        if (sb_switcherClearButtonEnabled)
            SBXSetClearButtonVisible_37ccc(YES);
    });
}
// SBXClearButtonPressBlockInvoke_471e0(64B)：精确——
// 对 block 捕获对象(+0x20) setTransform:CGAffineTransformIdentity。
void SBXClearButtonPressBlockInvoke_471e0(id sender) {
    UIView *view = [sender isKindOfClass:[UIView class]] ? sender : nil;
    [view setTransform:CGAffineTransformIdentity];
}

// SBXAutoDismissBlockInvoke_46478(172B)：近似（selector 确证）。
// Face ID 自动消退：生物识别可用时恢复匹配并消退锁屏提示。
void SBXAutoDismissBlockInvoke_46478(id self_) {
    if (!self_) return;
    NSInteger lockout = 0;
    SEL lockoutSel = NSSelectorFromString(@"biometricLockoutState");
    if ([self_ respondsToSelector:lockoutSel])
        lockout = ((NSInteger (*)(id, SEL))objc_msgSend)(self_, lockoutSel);
    BOOL matchingAllowed = SBXMsgBool(self_,
        NSSelectorFromString(@"isMatchingAllowed"));
    if (lockout == 0 && matchingAllowed) {
        SEL resumeSel = NSSelectorFromString(@"resumeMatchingAdvisory:");
        if ([self_ respondsToSelector:resumeSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self_, resumeSel, YES);
    }
    sbx_autoDismissScheduled2_758f2 = NO;
}

// ---- 杀后台 ----
// SBXKillBackgroundApps_2f990(2112B)：近似(低)。
// 遍历最近 App 布局，跳过 SpringBoard/白名单/正在播放（preserve 时），
// 逐个终止并返回被杀 bundleID 数组（字符串确证）。
NSArray *SBXKillBackgroundApps_2f990(BOOL preserveNowPlaying, NSArray *whitelist) {
    NSMutableArray<NSString *> *killed = [NSMutableArray array];
    NSSet *whiteSet = whitelist ? [NSSet setWithArray:whitelist] : [NSSet set];
    NSString *nowPlayingBundleID = nil;
    if (preserveNowPlaying) {
        Class mediaCls = SBXCls(@"SBMediaController");
        id media = SBXMsg(mediaCls, NSSelectorFromString(@"sharedInstance"));
        if (SBXMsgBool(media, @selector(isPlaying))) {
            id app = SBXMsg(media, NSSelectorFromString(@"nowPlayingApplication"));
            nowPlayingBundleID = SBXStringValue(SBXMsg(app,
                NSSelectorFromString(@"bundleIdentifier")));
        }
    }
    Class mainCls = SBXCls(@"SBMainSwitcherViewController");
    id switcher = SBXMsg(mainCls, NSSelectorFromString(@"sharedInstance"));
    id layouts = SBXMsg(switcher, NSSelectorFromString(@"recentAppLayouts"));
    if (![layouts isKindOfClass:[NSArray class]]) {
        Class controllerCls = SBXCls(@"SBApplicationController");
        id controller = SBXMsg(controllerCls,
                               NSSelectorFromString(@"sharedInstance"));
        layouts = SBXMsg(controller,
                         NSSelectorFromString(@"allApplications"));
    }
    if (![layouts isKindOfClass:[NSArray class]]) return killed;
    for (id layout in [layouts copy]) {
        NSString *bundleID = SBXStringValue(SBXMsg(layout,
            NSSelectorFromString(@"bundleIdentifier")));
        if (!bundleID) {
            id item = SBXMsg(layout, NSSelectorFromString(@"displayItem"));
            bundleID = SBXStringValue(SBXMsg(item,
                NSSelectorFromString(@"bundleIdentifier")));
        }
        if (![bundleID length]) continue;
        if ([bundleID isEqualToString:@"com.apple.springboard"]) continue;
        if ([whiteSet containsObject:bundleID]) continue;
        if (nowPlayingBundleID &&
            [bundleID isEqualToString:nowPlayingBundleID]) continue;
        BOOL didKill = NO;
        SEL killSel = NSSelectorFromString(@"killApplicationWithBundleIdentifier:");
        if ([switcher respondsToSelector:killSel]) {
            SBXMsgId(switcher, killSel, bundleID);
            didKill = YES;
        } else {
            Class appCls = SBXCls(@"SBApplicationController");
            id controller = SBXMsg(appCls,
                                   NSSelectorFromString(@"sharedInstance"));
            id app = SBXMsgId(controller,
                NSSelectorFromString(@"applicationWithBundleIdentifier:"),
                bundleID);
            if (app) {
                SBXMsg(app, NSSelectorFromString(@"kill"));
                didKill = YES;
            }
        }
        if (didKill) [killed addObject:bundleID];
    }
    return [killed copy];
}

// ---- 静音状态栏图标 ----
// SBXRefreshSilentStatusBarIcon_36c64(252B)：近似。
void SBXRefreshSilentStatusBarIcon_36c64(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SBXRefreshSilentStatusBarIcon_36c64();
        });
        return;
    }
    // 通知状态栏数据刷新（静音/VPN 图标由数据改写 helper 注入）
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"com.wkk.systembox.silentStatusBarIconRefresh"
                      object:nil];
    Class cls = SBXCls(@"SBStatusBarStateAggregator");
    id aggregator = SBXMsg(cls, NSSelectorFromString(@"sharedInstance"));
    SBXMsg(aggregator, NSSelectorFromString(@"updateStatusBarItem:"));
    SBXMsg(aggregator, NSSelectorFromString(@"_updateStatusBarItems"));
}
// SBXRefreshSilentStatusBarIcon2_2f370(44B)：精确结构——
// 一次性标志(0x7d978)守卫后 dispatch_async(main, block 0x68ed0)。
void SBXRefreshSilentStatusBarIcon2_2f370(void) {
    static BOOL scheduled;
    if (scheduled) return;
    scheduled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        SBXRefreshSilentStatusBarIcon_36c64();
    });
}

// SBXCheck_4d424(412B)：精确语义——编译器 @available 检查
// (__availability_version_check / 系统版本三段比较)，a=平台，b.c.d=版本。
BOOL SBXCheck_4d424(int a, int b, int c, int d) {
    (void)a;
    NSOperatingSystemVersion version =
        [[NSProcessInfo processInfo] operatingSystemVersion];
    if (version.majorVersion != b) return version.majorVersion > b;
    if (version.minorVersion != c) return version.minorVersion > c;
    return version.patchVersion >= d;
}

// ---- 状态栏数据改写（VPN/静音/专注）----
// 伪专注条目约定：quietModeEntry.focusName=@"!Mute" 表示静音图标、
// @"!VPN" 表示 VPN 图标，借专注图标位显示（调用点注释确证）。
static id SBXQuietModeEntry(id data) {
    return SBXMsg(data, NSSelectorFromString(@"quietModeEntry"));
}
static NSString *SBXFocusName(id data) {
    return SBXStringValue(SBXMsg(SBXQuietModeEntry(data),
                                 NSSelectorFromString(@"focusName")));
}
static BOOL SBXDataHasVPNEntry(id data) {
    return SBXMsg(data, NSSelectorFromString(@"vpnEntry")) != nil;
}
static id SBXReplaceEntry(id data, id entry, NSString *key) {
    SEL sel = NSSelectorFromString(@"dataByReplacingEntry:forKey:");
    if ([data respondsToSelector:sel])
        return ((id (*)(id, SEL, id, id))objc_msgSend)(data, sel, entry, key);
    id copy = SBXSafeCopy(data);
    NSString *setter = [NSString stringWithFormat:@"set%@%@:",
        [[key substringToIndex:1] uppercaseString],
        [key substringFromIndex:1]];
    SBXMsgVoidId(copy, NSSelectorFromString(setter), entry);
    return copy;
}
static id SBXMakeQuietEntryLike(id entry, NSString *focusName) {
    Class cls = entry ? [entry class] : SBXCls(@"STUIStatusBarQuietModeEntry");
    SEL sel = NSSelectorFromString(@"entryWithFocusName:imageNamed:boolValue:");
    if (cls && [cls respondsToSelector:sel]) {
        return ((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(
            cls, sel, focusName, nil, YES);
    }
    id copy = SBXSafeCopy(entry);
    SBXMsgVoidId(copy, NSSelectorFromString(@"setFocusName:"), focusName);
    return copy;
}

// SBHelper_0x47390(568B) / SBXIsSilentOrVPNData_47390 同址：近似。
static BOOL SBHelper_0x47390(id data) {
    NSString *focusName = SBXFocusName(data);
    return [focusName isEqualToString:@"!Mute"] ||
           [focusName isEqualToString:@"!VPN"];
}
BOOL SBXIsSilentOrVPNData_47390(id data) { return SBHelper_0x47390(data); }

// SBHelper_0x487d0(296B)：近似。查 vpnEntry 并刷新 sb_vpnActive。
static BOOL SBHelper_0x487d0(id data) {
    BOOL hasVPN = SBXDataHasVPNEntry(data);
    if (sb_colorizeVPNStatusBar || sb_vpnStatusBarIcon)
        sb_vpnActive = hasVPN;
    return hasVPN;
}

// SBHelper_0x475c8(844B)：近似(低)。
// VPN 存在时给 cellular/secondaryCellular/wifi entry 打变色标记
// （dataByReplacingEntry:forKey: 确证）；无 VPN 时原样返回。
static id SBHelper_0x475c8(id data, id currentData) {
    if (!data) return data;
    BOOL hasVPN = SBXDataHasVPNEntry(data) ||
                  SBXDataHasVPNEntry(currentData);
    sb_vpnActive = hasVPN && (sb_colorizeVPNStatusBar || sb_vpnStatusBarIcon);
    if (!hasVPN || !sb_colorizeVPNStatusBar) return data;
    id result = data;
    for (NSString *key in @[@"cellularEntry", @"secondaryCellularEntry",
                            @"wifiEntry"]) {
        id entry = SBXMsg(result, NSSelectorFromString(key));
        if (!entry) continue;
        id copy = SBXSafeCopy(entry);
        if (!copy) continue;
        // 变色标记：styleAttributes 注入 VPN 色（近似字段）
        id style = SBXMsg(copy, NSSelectorFromString(@"styleAttributes"));
        id colored = SBHelper_0x481cc(style, SBVPNColor(),
                                      [key isEqualToString:@"wifiEntry"]);
        SBXMsgVoidId(copy, NSSelectorFromString(@"setStyleAttributes:"), colored);
        result = SBXReplaceEntry(result, copy, key) ?: result;
    }
    return result;
}

// SBHelper_0x47914(352B)：近似。vpnEntry 处理：
// vpnStatusBarIcon 开时隐藏原生 VPN entry（改由 !VPN 专注位显示）。
static id SBHelper_0x47914(id data, id currentData) {
    if (!data) return data;
    BOOL hasVPN = SBXDataHasVPNEntry(data) ||
                  SBXDataHasVPNEntry(currentData);
    sb_vpnActive = hasVPN && (sb_colorizeVPNStatusBar || sb_vpnStatusBarIcon);
    if (!hasVPN) return data;
    if (sb_vpnStatusBarIcon)
        return SBXReplaceEntry(data, nil, @"vpnEntry") ?: data;
    return data;
}

// SBHelper_0x47a74(728B)：近似。
// 静音/VPN 图标借 quietModeEntry 显示：优先 !VPN，其次 !Mute；
// 真实专注模式存在时不覆盖。
static id SBHelper_0x47a74(id data, id currentData) {
    if (!data) return data;
    NSString *existing = SBXFocusName(data);
    if ([existing length] &&
        ![existing isEqualToString:@"!Mute"] &&
        ![existing isEqualToString:@"!VPN"]) return data; // 真专注，不动
    BOOL hasVPN = SBXDataHasVPNEntry(data) ||
                  SBXDataHasVPNEntry(currentData) || sb_vpnActive;
    NSString *focusName = nil;
    if (sb_vpnStatusBarIcon && hasVPN) focusName = @"!VPN";
    else if (sb_silentStatusBarIcon && sbx_ringerMuted_75768)
        focusName = @"!Mute";
    if (!focusName) {
        if ([existing isEqualToString:@"!Mute"] ||
            [existing isEqualToString:@"!VPN"])
            return SBXReplaceEntry(data, nil, @"quietModeEntry") ?: data;
        return data;
    }
    id entry = SBXMakeQuietEntryLike(SBXQuietModeEntry(data), focusName);
    if (!entry) return data;
    return SBXReplaceEntry(data, entry, @"quietModeEntry") ?: data;
}

// SBHelper_0x488f8(844B)：近似(低)。_UIStatusBar 版：copy+setter 改写。
static id SBHelper_0x488f8(id data, id currentData) {
    if (!data) return data;
    BOOL hasVPN = SBXDataHasVPNEntry(data) ||
                  SBXDataHasVPNEntry(currentData);
    sb_vpnActive = hasVPN && (sb_colorizeVPNStatusBar || sb_vpnStatusBarIcon);
    if (!hasVPN || !sb_colorizeVPNStatusBar) return data;
    id copy = SBXSafeCopy(data);
    if (!copy) return data;
    struct { NSString *getter; NSString *setter; BOOL isWifi; } entries[] = {
        {@"cellularEntry", @"setCellularEntry:", NO},
        {@"secondaryCellularEntry", @"setSecondaryCellularEntry:", NO},
        {@"wifiEntry", @"setWifiEntry:", YES},
    };
    for (int i = 0; i < 3; i++) {
        id entry = SBXMsg(copy, NSSelectorFromString(entries[i].getter));
        if (!entry) continue;
        id entryCopy = SBXSafeCopy(entry);
        if (!entryCopy) continue;
        id style = SBXMsg(entryCopy, NSSelectorFromString(@"styleAttributes"));
        SBXMsgVoidId(entryCopy, NSSelectorFromString(@"setStyleAttributes:"),
                     SBHelper_0x481cc(style, SBVPNColor(), entries[i].isWifi));
        SBXMsgVoidId(copy, NSSelectorFromString(entries[i].setter), entryCopy);
    }
    return copy;
}

// SBHelper_0x48c44(768B)：近似。_UIStatusBar 版 quietMode 改写。
static id SBHelper_0x48c44(id data, id currentData) {
    if (!data) return data;
    NSString *existing = SBXFocusName(data);
    if ([existing length] &&
        ![existing isEqualToString:@"!Mute"] &&
        ![existing isEqualToString:@"!VPN"]) return data;
    BOOL hasVPN = SBXDataHasVPNEntry(data) ||
                  SBXDataHasVPNEntry(currentData) || sb_vpnActive;
    NSString *focusName = nil;
    if (sb_vpnStatusBarIcon && hasVPN) focusName = @"!VPN";
    else if (sb_silentStatusBarIcon && sbx_ringerMuted_75768)
        focusName = @"!Mute";
    id copy = SBXSafeCopy(data);
    if (!copy) return data;
    if (!focusName) {
        if ([existing isEqualToString:@"!Mute"] ||
            [existing isEqualToString:@"!VPN"])
            SBXMsgVoidId(copy, NSSelectorFromString(@"setQuietModeEntry:"), nil);
        return copy;
    }
    id entry = SBXMakeQuietEntryLike(SBXQuietModeEntry(data), focusName);
    SBXMsgVoidId(copy, NSSelectorFromString(@"setQuietModeEntry:"), entry);
    return copy;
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

// SBHelper_0x481cc(392B)：近似。把颜色并入 styleAttributes 副本。
static id SBHelper_0x481cc(id styleAttributes, UIColor *color, BOOL isWifi) {
    if (!color) return styleAttributes;
    UIColor *effective = isWifi ? [color colorWithAlphaComponent:1.0] : color;
    if ([styleAttributes isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *copy = [styleAttributes mutableCopy];
        copy[NSForegroundColorAttributeName] = effective;
        return [copy copy];
    }
    id copy = SBXSafeCopy(styleAttributes);
    if (!copy) {
        Class cls = SBXCls(@"STUIStatusBarStyleAttributes");
        copy = cls ? [[cls alloc] init] : nil;
        if (!copy) return styleAttributes;
    }
    for (NSString *selName in @[@"setTextColor:", @"setForegroundColor:",
                                @"setColor:"]) {
        if ([copy respondsToSelector:NSSelectorFromString(selName)]) {
            SBXMsgVoidId(copy, NSSelectorFromString(selName), effective);
            break;
        }
    }
    return copy;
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
    if (!SBHelper_0x480b8([label text]) &&
        ![[label text] isEqualToString:@"5GA"]) return;
    UIFont *font = [label font] ?: [UIFont systemFontOfSize:12];
    UIColor *color = [label textColor] ?: [UIColor whiteColor];
    NSDictionary *attributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    };
    [label setAttributedText:
        [[NSAttributedString alloc] initWithString:@"5GA"
                                        attributes:attributes]];
    [label setText:@"5GA"];
}

// SBHelper_0x490d0(192B)：近似。update.data 是否含 VPN（并置 sb_vpnActive）。
static BOOL SBHelper_0x490d0(id update) {
    id data = SBXMsg(update, @selector(data)) ?: update;
    BOOL hasVPN = SBXDataHasVPNEntry(data);
    if (sb_colorizeVPNStatusBar || sb_vpnStatusBarIcon)
        sb_vpnActive = hasVPN;
    return hasVPN;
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

// ---- 运行指示点 ----
// SBHelper_0x49424(232B)：近似。是否应显示运行指示点。
static BOOL SBHelper_0x49424(id iconView, id icon) {
    if (!sb_runIndicatorEnabled || !iconView || !icon) return NO;
    if (SBIsWidgetIcon(icon)) return NO;
    if (SBXMsgBool(icon, NSSelectorFromString(@"isFolderIcon"))) return NO;
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    if (![bundleID length]) return NO;
    // 仅运行中的应用显示（近似判定）
    id app = SBXMsg(icon, NSSelectorFromString(@"application"));
    for (NSString *selName in @[@"isRunning", @"isForegroundRunning",
                                @"isNowPlaying"]) {
        if (SBXMsgBool(app, NSSelectorFromString(selName))) return YES;
    }
    return app != nil;
}
// SBHelper_0x4950c(168B)：近似。icon 类名相关判定（SBIconView 字符串确证）。
static BOOL SBHelper_0x4950c(id icon) {
    if (!icon) return NO;
    NSString *name = NSStringFromClass([icon class]);
    return [name containsString:@"SBIcon"] &&
           ![name containsString:@"Widget"] &&
           ![name containsString:@"Folder"];
}
// SBHelper_0x495b4(336B)：近似。取 location 字符串。
static id SBHelper_0x495b4(id iconView) {
    return SBIconLocationForIconView(iconView);
}
static UIView *SBXRunIndicatorOf(id iconView) {
    id view = objc_getAssociatedObject(iconView, &sbxKeyRunIndicator);
    return [view isKindOfClass:[UIView class]] ? view : nil;
}
// SBHelper_0x49704(1348B)：近似。建/更新运行指示点。
static void SBHelper_0x49704(id iconView, BOOL isDock) {
    if (![iconView isKindOfClass:[UIView class]]) return;
    UIView *host = iconView;
    if (!sb_runIndicatorEnabled) {
        [SBXRunIndicatorOf(iconView) setHidden:YES];
        return;
    }
    UIView *dot = SBXRunIndicatorOf(iconView);
    if (!dot) {
        dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 6, 6)];
        [dot setUserInteractionEnabled:NO];
        [host addSubview:dot];
        objc_setAssociatedObject(iconView, &sbxKeyRunIndicator, dot,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [dot setBackgroundColor:[UIColor colorWithRed:sb_runIndicatorColorRed
                                            green:sb_runIndicatorColorGreen
                                             blue:sb_runIndicatorColorBlue
                                            alpha:sb_runIndicatorColorAlpha]];
    [[dot layer] setCornerRadius:3];
    [[dot layer] setMasksToBounds:YES];
    [dot setHidden:NO];
    objc_setAssociatedObject(iconView, sb_runIndicatorDockKey, @(isDock),
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    SBHelper_0x4a1e4(iconView);
}
// SBHelper_0x4a1e4(300B)：近似。指示点居中（bounds/setCenter: 确证）。
static void SBHelper_0x4a1e4(id iconView) {
    if (![iconView isKindOfClass:[UIView class]]) return;
    UIView *dot = SBXRunIndicatorOf(iconView);
    if (!dot) return;
    BOOL isDock = [objc_getAssociatedObject(iconView, sb_runIndicatorDockKey)
                   boolValue];
    CGRect bounds = [(UIView *)iconView bounds];
    CGFloat offsetY = isDock ? sb_runIndicatorDockOffsetY
                             : sb_runIndicatorHomeOffsetY;
    [dot setCenter:CGPointMake(CGRectGetMidX(bounds),
                               CGRectGetMaxY(bounds) - 4 + offsetY)];
    [(UIView *)iconView bringSubviewToFront:dot];
}

// ---- 桌面角标 ----
// SBHelper_0x33ed0(340B)：近似。角标缓存 key（%p 格式确证）。
static NSString *SBHelper_0x33ed0(id icon) {
    if (!icon) return nil;
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    if ([bundleID length]) return bundleID;
    return [NSString stringWithFormat:@"%p", icon];
}
static NSDictionary *SBXCustomBadgesDict(void) {
    return [NSDictionary dictionaryWithContentsOfFile:
        @"/var/mobile/Library/Preferences/com.wkk.systembox.custombadges.plist"];
}
// SBHelper_0x33008(3252B)：近似(低)。桌面角标自定义/美化主逻辑。
static void SBHelper_0x33008(id badgeView) {
    if (![badgeView isKindOfClass:[UIView class]]) return;
    if (sb_hideAllBadges) {
        SBXHideView_3e4c4(badgeView);
        return;
    }
    if (!sb_desktopBadgeTint && !sb_desktopBadgeCustom) return;
    id icon = objc_getAssociatedObject(badgeView, sb_badgeIconKey);
    NSString *bundleID = SBXBundleIDOfIcon(icon);
    UIView *background = SBValueForIvar(badgeView, "_backgroundView");
    UIView *textView = SBValueForIvar(badgeView, "_textView") ?:
                       SBValueForIvar(badgeView, "_incomingTextView");
    if (![background isKindOfClass:[UIView class]])
        background = SBXFirstSubviewOfClassName(badgeView, @"Background", YES);
    if (sb_desktopBadgeTint && [background isKindOfClass:[UIView class]]) {
        [background setBackgroundColor:[UIColor systemRedColor]];
        [[background layer] setCornerRadius:
            [background bounds].size.height / 2];
        [[background layer] setMasksToBounds:YES];
    }
    if (sb_desktopBadgeCustom && [bundleID length]) {
        if (!sb_badgeCache) sb_badgeCache = [NSMutableDictionary dictionary];
        NSString *cacheKey = SBHelper_0x33ed0(icon);
        UIImage *custom = cacheKey ? sb_badgeCache[cacheKey] : nil;
        if (!custom) {
            NSDictionary *map = SBXCustomBadgesDict();
            NSString *fileName = SBXStringValue(map[bundleID]);
            if (fileName) {
                NSString *path = [SBXCustomIconsDir()
                    stringByAppendingPathComponent:fileName];
                custom = [UIImage imageWithContentsOfFile:path];
            }
            if (!custom) custom = SBXCustomIconFileImage(bundleID);
            if (custom && cacheKey) sb_badgeCache[cacheKey] = custom;
        }
        if (custom) {
            UIImageView *imageView = SBXBadgeImageViewIn(badgeView);
            if (imageView) {
                CGFloat scale = [UIScreen mainScreen].scale;
                CGSize size = [badgeView bounds].size;
                if (size.width <= 0) size = CGSizeMake(24, 24);
                [imageView setImage:SBXResizedImage(custom, size)];
                (void)scale;
            } else if ([background isKindOfClass:[UIView class]]) {
                [[background layer] setContents:(id)custom.CGImage];
                [[background layer] setContentsGravity:
                    kCAGravityResizeAspectFill];
            }
            if ([textView isKindOfClass:[UIView class]])
                [(UIView *)textView setHidden:YES];
        }
    }
    [(UIView *)badgeView setNeedsLayout];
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
        [label setFont:[UIFont boldSystemFontOfSize:13]];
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
        // value 可能为 NSNumber 或 double，两种都试
        id objectValue = SBXMsg(sliderView, valueSel);
        if ([objectValue isKindOfClass:[NSNumber class]]) {
            value = [objectValue doubleValue];
        } else {
            value = ((double (*)(id, SEL))objc_msgSend)(sliderView, valueSel);
        }
    }
    if (value > 1.0) value = value / 100.0;
    NSInteger percent = (NSInteger)lround(MAX(0, MIN(1, value)) * 100);
    [label setText:[NSString stringWithFormat:@"%ld%%", (long)percent]];
    CGRect bounds = [host bounds];
    [label setFrame:CGRectMake(0, bounds.size.height - 24,
                               bounds.size.width, 20)];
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
            if (sb_hideHomePageDots ||
                sb_hideLockScreenControlCenterGrabber) {
                [sub setHidden:YES];
                [sub setAlpha:0];
            }
        }
    }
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
    objc_setAssociatedObject(gesture, &sbxKeyGestureTarget, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [view addGestureRecognizer:gesture];
}
// SBHelper_0x4a89c(216B)：近似。文件夹模糊开关应用（主线程确证）。
static void SBHelper_0x4a89c(id iconManager, BOOL opening) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SBHelper_0x4a89c(iconManager, opening);
        });
        return;
    }
    sb_blurredFolderAllowed = !(sb_disableBlurredFolderIcons && opening);
    sb_folderBlurSuppressed = sb_disableBlurredFolderIcons && opening;
    (void)iconManager;
}
// SBHelper_0x4a9f0(116B)：近似。location 判定（Dock/FloatingDock 时允许模糊）。
static BOOL SBHelper_0x4a9f0(id location) {
    NSString *string = SBXStringValue(location);
    if (!string) return NO;
    return [string containsString:@"Dock"] ||
           [string isEqualToString:@"SBIconLocationRoot"];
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
// SBHelper_0x4c2c0(164B)：近似。首图标文件夹判定。
static BOOL SBHelper_0x4c2c0(id iconView) {
    if (!sb_showFolderAsFirstIcon || !iconView) return NO;
    return SBIsFolderIconView(iconView);
}
// SBHelper_0x4c364(360B)：近似（selector 确证）。文件夹图标点击判定。
static BOOL SBHelper_0x4c364(id iconView) {
    if (!iconView) return NO;
    if (SBXMsgBool(iconView, NSSelectorFromString(@"isShowingContextMenu")))
        return NO;
    if (!SBIsFolderIconView(iconView)) return NO;
    return sb_doubleTapOpenFolder || sb_showFolderAsFirstIcon ||
           sb_gracefulCloseFolder;
}

// ---- 状态栏日期时间 ----
static NSString *SBXFormattedDate(NSString *format, NSDate *date) {
    if (![format length]) return @"";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    [formatter setDateFormat:format];
    return [formatter stringFromDate:date ?: [NSDate date]] ?: @"";
}
static UIFont *SBXStatusBarFont(double size, double weight) {
    if (size <= 0) size = 15;
    CGFloat clampedWeight = MAX(-0.8, MIN(0.62, weight));
    return [UIFont systemFontOfSize:size weight:clampedWeight];
}
// SBHelper_0x3a698(256B)：近似。文本像时间（含 :/. 与数字）。
static BOOL SBHelper_0x3a698(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || ![text length]) return NO;
    if (![text containsString:@":"] && ![text containsString:@"."])
        return NO;
    NSRange digitRange = [text rangeOfCharacterFromSet:
        [NSCharacterSet decimalDigitCharacterSet]];
    return digitRange.location != NSNotFound;
}
// SBHelper_0x3a798(372B)：近似。保存原始 numberOfLines 等到关联对象并登记弱表。
static void SBHelper_0x3a798(id stringView) {
    if (![stringView isKindOfClass:[UIView class]]) return;
    UILabel *label = [stringView isKindOfClass:[UILabel class]]
        ? (UILabel *)stringView : nil;
    if (label) {
        if (!objc_getAssociatedObject(stringView, sb_dateTimeOrigLinesKey)) {
            objc_setAssociatedObject(stringView, sb_dateTimeOrigLinesKey,
                @([label numberOfLines]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(stringView, sb_dateTimeOrigAdjustsKey,
                @([label adjustsFontSizeToFitWidth]),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (!sb_stuiTimeStringViews)
        sb_stuiTimeStringViews = [NSHashTable weakObjectsHashTable];
    [sb_stuiTimeStringViews addObject:stringView];
    if (!sb_dateTimeStringViews)
        sb_dateTimeStringViews = [NSHashTable weakObjectsHashTable];
    [sb_dateTimeStringViews addObject:stringView];
}
static void SBXApplyDateTimeText(id stringView, BOOL stui) {
    if (!sb_statusBarDateTimeEnabled) return;
    if (![stringView isKindOfClass:[UIView class]]) return;
    NSDate *now = [NSDate date];
    NSString *timeFormat = [sb_statusBarDateTimeTimeFormat length]
        ? sb_statusBarDateTimeTimeFormat : @"HH:mm";
    NSString *timeText = SBXFormattedDate(timeFormat, now);
    NSString *dateText = SBXFormattedDate(
        sb_statusBarDateTimeDateFormat ?: @"E MM/dd", now);
    NSString *text = [dateText length]
        ? [NSString stringWithFormat:@"%@\n%@", timeText, dateText]
        : timeText;
    UILabel *label = [stringView isKindOfClass:[UILabel class]]
        ? (UILabel *)stringView : nil;
    if (label) {
        [label setNumberOfLines:2];
        [label setAdjustsFontSizeToFitWidth:YES];
        [label setTextAlignment:NSTextAlignmentCenter];
        [label setFont:SBXStatusBarFont(sb_statusBarDateTimeTimeFontSize,
                                        sb_statusBarDateTimeTimeFontWeight)];
        [label setText:text];
        [label setNeedsLayout];
    } else {
        SBXMsgVoidId(stringView, @selector(setText:), text);
    }
    (void)stui;
}
// SBHelper_0x39ba0(1436B)：近似。_UIStatusBar 日期时间文本。
static void SBHelper_0x39ba0(id stringView, BOOL force) {
    if (!force && !sb_statusBarDateTimeEnabled) return;
    if (!sb_uiTimeStringViews)
        sb_uiTimeStringViews = [NSHashTable weakObjectsHashTable];
    if (stringView) [sb_uiTimeStringViews addObject:stringView];
    SBXApplyDateTimeText(stringView, NO);
}
// SBHelper_0x3a90c(2100B)：近似。STUI 日期时间文本（%@\n%@ 确证）。
static void SBHelper_0x3a90c(id stringView) {
    SBHelper_0x3a798(stringView);
    SBXApplyDateTimeText(stringView, YES);
}
static void SBXRestoreDateTimeStyle(id stringView, BOOL force) {
    if (![stringView isKindOfClass:[UILabel class]]) return;
    UILabel *label = stringView;
    if (sb_statusBarDateTimeEnabled && !force) {
        [label setNumberOfLines:2];
        [label setAdjustsFontSizeToFitWidth:YES];
        return;
    }
    NSNumber *lines = objc_getAssociatedObject(stringView,
                                               sb_dateTimeOrigLinesKey);
    NSNumber *adjusts = objc_getAssociatedObject(stringView,
                                                 sb_dateTimeOrigAdjustsKey);
    if (lines) [label setNumberOfLines:[lines integerValue]];
    if (adjusts) [label setAdjustsFontSizeToFitWidth:[adjusts boolValue]];
}
// SBHelper_0x3a13c(412B)：近似。_UIStatusBar 日期时间样式。
static void SBHelper_0x3a13c(id stringView, BOOL force) {
    SBXRestoreDateTimeStyle(stringView, force);
}
// SBHelper_0x3b140(436B)：近似。STUI 日期时间样式。
static void SBHelper_0x3b140(id stringView, BOOL force) {
    SBXRestoreDateTimeStyle(stringView, force);
}
static NSTimer *sbxDateTimeTimerUI, *sbxDateTimeTimerSTUI;
static void SBXScheduleDateTimeTimer(BOOL stui) {
    NSTimer *existing = stui ? sbxDateTimeTimerSTUI : sbxDateTimeTimerUI;
    [existing invalidate];
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:1.0
        repeats:YES block:^(NSTimer *t) {
            if (!sb_statusBarDateTimeEnabled) { [t invalidate]; return; }
            NSHashTable *views = stui ? sb_stuiTimeStringViews
                                      : sb_uiTimeStringViews;
            for (id view in [views allObjects]) {
                if (stui) SBHelper_0x3a90c(view);
                else SBHelper_0x39ba0(view, YES);
            }
        }];
    [timer setTolerance:0.1];
    if (stui) sbxDateTimeTimerSTUI = timer;
    else sbxDateTimeTimerUI = timer;
}
// SBHelper_0x36f30(232B)：近似。日期时间定时器(_UIStatusBar)。
static void SBHelper_0x36f30(void) { SBXScheduleDateTimeTimer(NO); }
// SBHelper_0x371a0(244B)：近似。日期时间定时器(STUI)。
static void SBHelper_0x371a0(void) { SBXScheduleDateTimeTimer(YES); }
// SBHelper_0x4cfa4(388B)：近似（格式确证）。英文日期串。
static NSString *SBHelper_0x4cfa4(NSDate *date, NSTimeZone *tz) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    [formatter setTimeZone:tz ?: [NSTimeZone localTimeZone]];
    [formatter setDateFormat:@"EEEE, MMM d"];
    return [formatter stringFromDate:date ?: [NSDate date]] ?: @"";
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
    SBXMsg(batteryView, NSSelectorFromString(@"_updatePercentString"));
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
    if (percentView) SBXMsgVoidId(percentView, @selector(setText:), text);
    else SBXMsgVoidId(batteryView, @selector(setText:), text);
    SBHelper_0x3855c(batteryView);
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
    SBXMsg(host, NSSelectorFromString(@"_updateCurrentBackgroundStyle"));
    [host setNeedsLayout];
}
// SBHelper_0x4d128(116B)：精确——percent clamp[0,100] 后格式化 %ld%%
// 存入全局(0x74378)，返回原 percent（反汇编确证；调用方多丢弃返回值）。
static NSString *sbxLastPercentString; // 0x74378
static NSString *SBHelper_0x4d128(NSInteger percent) {
    NSInteger clamped = percent > 0 ? percent : 0;
    if (clamped >= 100) clamped = 100;
    sbxLastPercentString = [NSString stringWithFormat:@"%ld%%",
                            (long)clamped];
    return (__bridge NSString *)(void *)(uintptr_t)percent; // 原样返回入参
}
// ---------- 内部 helper 本体完 ----------

// ---------- 新增类(15 个,方法 IMP 见各 @implementation 注释;batch5 §5) ----------
@interface SBSilentStatusBarIconWeakBox : NSObject
@property (nonatomic, weak) id object; // T@,W,N,V_object
@end

@interface SBHomePullDownControlCenterGestureTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL didPresent; // TB,N,V_didPresent
@end
@interface SBHomePullUpNotificationCenterGestureTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL didPresent;
@end
@interface SBHomePullUpControlCenterGestureTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL didPresent;
@end
@interface SBHomePullDownNotificationCenterGestureTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL didPresent;
@end
@interface SBHomeHalfPullGestureTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL rightHalf;    // TB,N,V_rightHalf
@property (nonatomic) BOOL downward;     // TB,N,V_downward
@property (nonatomic) BOOL didPresent;   // TB,N,V_didPresent
@property (nonatomic) NSUInteger action; // TQ,N,V_action(0=无 1=通知中心 2=控制中心)
@end
@interface SBDoubleTapLockGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface SBTwoFingerDoubleTapClearNotificationsTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface SBLockScreenDoubleTapLockGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface SBLongPressLockGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end
@interface SBKillBackgroundGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end

@interface SBXLiveBackdropView : UIView
@property (nonatomic, copy) NSNumber *lgSpecularEnabledOverride; // T@"NSNumber",C,N
- (instancetype)initWithFrame:(CGRect)frame groupName:(NSString *)groupName; // 0xaaf8
- (void)invalidateEffectiveFilterType;   // 0xb2cc
- (NSString *)effectiveFilterType;       // 0xb31c
- (BOOL)lgMotionHighlightsVisible;       // 0xb824
- (void)updateNativeBlurOverlayWithRadius:(double)radius filterClass:(Class)filterClass; // 0xb960
- (void)updateSpecular;                  // 0xc000
- (void)applySpecularAngle:(double)angle; // 0xc948
- (void)applyFilters;                    // 0xca70
- (void)reapplyFilterForParameterReload;  // 0xcf30
@end

@interface SBXLMaterialHostRoute : NSObject
@property (nonatomic, copy) BOOL (^matcher)(UIView *);                    // T@?,C,N
@property (nonatomic) UIEdgeInsets outset;                                // T{UIEdgeInsets=dddd},N
@property (nonatomic, copy) double (^cornerRadiusProvider)(UIView *);     // T@?,C,N
@property (nonatomic, copy) NSString *groupName;                          // T@"NSString",C,N
@property (nonatomic, copy) void (^postInstall)(UIView *, SBXLiveBackdropView *); // T@?,C,N
@end

@interface SBGracefulCloseFolderTapTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) id containerView; // T@"SBFolderContainerView",W,N
@end
@interface SBCustomDesktopIconPhotoPickerDelegate : NSObject
    <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, copy) NSString *bundleIdentifier; // T@"NSString",C,N
@end

@interface UIImage (SystemBoxDockReflectionBlur)
- (UIImage *)systemBox_dockReflectionGaussianBlurImage; // IMP 0xdb50
@end

// 液态玻璃导出 API(供同包其它 dylib 调用;SBXLLog 0xbf70/SBXLMaterialHasGlass 0xdac0
// 与 kSBXLGlassKey 已在上方 helper 段定义,此处不重复定义)
void SBXLInjectGlassIntoMaterialGroupType(UIView *material, const void *key,
    UIEdgeInsets outset, double cornerRadius, NSString *groupName); // 0xd0a4
void SBXLResyncGlassGeometry(UIView *material, const void *key);     // 0xd5a8
void SBXLRemoveGlassFromMaterial(UIView *material, const void *key); // 0xda10
void SBXLRegisterMaterialHost(long hostType, BOOL (^matcher)(UIView *), UIEdgeInsets outset,
    double (^cornerRadiusProvider)(UIView *), NSString *groupName,
    void (^postInstall)(UIView *, SBXLiveBackdropView *));           // 0xde78

// ---- 手势 target 共用 helper(原内部函数,batch5 §5.1) ----
// recognizer 全局为空时视为自家手势(已展开安装 helper 旧路径未写全局,见文件头注)
static BOOL SBIsOwnGesture(UIGestureRecognizer *gesture, id globalGesture) {
    return !globalGesture || gesture == globalGesture;
}
// 0x80d4:touch.view 沿 superview 链是否命中图标类(SBIconView/类名含 IconView/FolderIcon)
static BOOL SBTouchIsOnIconView(UITouch *touch) {
    Class iconViewClass = NSClassFromString(@"SBIconView");
    for (UIView *view = touch.view; view; view = view.superview) {
        if (iconViewClass && [view isKindOfClass:iconViewClass]) return YES;
        // classref 0x737e0 的第二类判定名未解出,原版在此还有一次 isKindOfClass:
        NSString *className = NSStringFromClass([view class]);
        if ([className containsString:@"IconView"] ||
            [className containsString:@"FolderIcon"]) return YES;
    }
    return NO;
}
// 0x8220:触点 x 落在半屏动作区(SBHalfPullActionForStartX 0x2f39c 非 0)
static BOOL SBTouchInHalfPullActionArea(UITouch *touch, UIGestureRecognizer *gesture, BOOL downward) {
    UIView *view = gesture.view;
    if (!view) return NO;
    UIView *refView = view.window ?: view;
    double x = [touch locationInView:refView].x;
    double width = CGRectGetWidth(refView.bounds);
    return SBHalfPullActionForStartX(downward, x, width) != 0;
}
// 0x85fc:呈现控制中心
static void SBPresentControlCenter(void) {
    Class cls = NSClassFromString(@"SBControlCenterController");
    if (![cls respondsToSelector:@selector(sharedInstance)]) return;
    id controller = [cls performSelector:@selector(sharedInstance)];
    if (!controller) return;
    if ([controller respondsToSelector:@selector(presentAnimated:completion:)])
        [controller presentAnimated:YES completion:nil];
    else if ([controller respondsToSelector:@selector(presentAnimated:)])
        [controller presentAnimated:YES];
}
// 0x8a3c:呈现通知中心(cover sheet)
static void SBPresentNotificationCenter(void) {
    Class cls = NSClassFromString(@"SBCoverSheetPresentationManager");
    if (![cls respondsToSelector:@selector(sharedInstance)]) return;
    id manager = [cls performSelector:@selector(sharedInstance)];
    if (!manager) return;
    if ([manager respondsToSelector:@selector(isPresented)] && [manager isPresented]) return;
    if ([manager respondsToSelector:@selector(setCoverSheetPresented:animated:withCompletion:)])
        [manager setCoverSheetPresented:YES animated:YES withCompletion:nil];
}
// 0x9420:半屏动作判定 rightHalf/downward -> 0 无 / 1 通知中心 / 2 控制中心
static NSUInteger SBHalfPullActionForHalf(BOOL rightHalf, BOOL downward) {
    if (rightHalf) {
        if (downward) return sb_homeRightPullDownControlCenter ? 2 : 0;
        return sb_homeRightPullUpControlCenter ? 2 : 0;
    }
    if (downward) return sb_homeLeftPullDownNotificationCenter ? 1 : 0;
    return sb_homeLeftPullUpNotificationCenter ? 1 : 0;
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
    if (sbx_passcodeVisible_75778) return YES;
    id vc = sbx_coverSheetVC_743f0 ?: sbx_coverSheetVC2_743f8;
    SEL sel1 = NSSelectorFromString(@"isPresented");
    if ([vc respondsToSelector:sel1] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(vc, sel1)) return YES;
    SEL sel2 = NSSelectorFromString(@"isCoverSheetPresented");
    if ([vc respondsToSelector:sel2] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(vc, sel2)) return YES;
    return NO;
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
// 选图保存(0xe74c block 本体未逐指令还原,近似):写 CustomIcons/<bundleID>.png 并发通知
static void SBXSaveCustomDesktopIcon(NSString *bundleID, UIImage *image) {
    if (!bundleID.length || ![image isKindOfClass:[UIImage class]]) return;
    NSString *dir = SBXCustomIconsDir();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:
                      [bundleID stringByAppendingPathExtension:@"png"]];
    [UIImagePNGRepresentation(image) writeToFile:path atomically:YES];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"com.wkk.systembox.changeDesktopIcons"
                      object:bundleID userInfo:nil];
}

@implementation SBSilentStatusBarIconWeakBox
@end // weak object 访问器由编译器生成(0x8000 loadWeakRetained / 0x802c storeWeak)

// ---- 四个整屏上下滑 target(同构;shouldReceiveTouch 四类相同,downward 恒 YES 为原版行为) ----
@implementation SBHomePullDownControlCenterGestureTarget
// 0x8040:图标上不接收;半屏动作区内不接收(让半屏手势处理)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (SBTouchIsOnIconView(touch)) return NO;
    return !SBTouchInHalfPullActionArea(touch, gesture, YES);
}
// 0x8334:功能开且未禁下拉搜索、pan 速度向下 >120 且 |vy|>|vx|*1.25 才开始
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_homePullDownControlCenter || sb_disableHomePullDownSearch) return NO;
    if (![gesture isKindOfClass:[UIPanGestureRecognizer class]]) return NO;
    CGPoint v = [(UIPanGestureRecognizer *)gesture velocityInView:gesture.view];
    return v.y > 120.0 && fabs(v.y) > fabs(v.x) * 1.25;
}
// 0x845c:恒 YES
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
// 0x8464:began 清 didPresent;changed 未呈现且位移>44 或速度>900(__const 0x5b0e8)则呈现一次
- (void)handleHomePullDown:(UIPanGestureRecognizer *)gesture {
    if (!sb_homePullDownControlCenter || sb_disableHomePullDownSearch) return;
    if (gesture.state == UIGestureRecognizerStateBegan) self.didPresent = NO;
    if (gesture.state == UIGestureRecognizerStateChanged && !self.didPresent) {
        double ty = [gesture translationInView:gesture.view].y;
        double vy = [gesture velocityInView:gesture.view].y;
        if (ty > 44.0 || vy > SBConst_0x5b0e8) {
            self.didPresent = YES;
            SBPresentControlCenter(); // 0x85fc
        }
    }
    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) self.didPresent = NO;
}
@end

@implementation SBHomePullUpNotificationCenterGestureTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (SBTouchIsOnIconView(touch)) return NO;
    return !SBTouchInHalfPullActionArea(touch, gesture, YES); // 0x86e0,downward 恒 YES(原版)
}
// 0x8774
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_homePullUpNotificationCenter || sb_disableHomePullDownSearch) return NO;
    if (![gesture isKindOfClass:[UIPanGestureRecognizer class]]) return NO;
    CGPoint v = [(UIPanGestureRecognizer *)gesture velocityInView:gesture.view];
    return v.y < -120.0 && fabs(v.y) > fabs(v.x) * 1.25;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture // 0x889c 恒 YES
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
// 0x88a4:位移<-44 或速度<-900(__const 0x5b0f0)呈现通知中心一次
- (void)handleHomePullUpNC:(UIPanGestureRecognizer *)gesture {
    if (!sb_homePullUpNotificationCenter || sb_disableHomePullDownSearch) return;
    if (gesture.state == UIGestureRecognizerStateBegan) self.didPresent = NO;
    if (gesture.state == UIGestureRecognizerStateChanged && !self.didPresent) {
        double ty = [gesture translationInView:gesture.view].y;
        double vy = [gesture velocityInView:gesture.view].y;
        if (ty < -44.0 || vy < SBConst_0x5b0f0) {
            self.didPresent = YES;
            SBPresentNotificationCenter(); // 0x8a3c
        }
    }
    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) self.didPresent = NO;
}
@end

@implementation SBHomePullUpControlCenterGestureTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (SBTouchIsOnIconView(touch)) return NO;
    return !SBTouchInHalfPullActionArea(touch, gesture, YES); // 0x8b20,downward 恒 YES(原版)
}
// 0x8bb4:上滑通知中心开时让行
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_homePullUpControlCenter || sb_homePullUpNotificationCenter ||
        sb_disableHomePullDownSearch) return NO;
    if (![gesture isKindOfClass:[UIPanGestureRecognizer class]]) return NO;
    CGPoint v = [(UIPanGestureRecognizer *)gesture velocityInView:gesture.view];
    return v.y < -120.0 && fabs(v.y) > fabs(v.x) * 1.25;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture // 0x8ce8 恒 YES
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
// 0x8cf0
- (void)handleHomePullUpCC:(UIPanGestureRecognizer *)gesture {
    if (!sb_homePullUpControlCenter || sb_homePullUpNotificationCenter ||
        sb_disableHomePullDownSearch) return;
    if (gesture.state == UIGestureRecognizerStateBegan) self.didPresent = NO;
    if (gesture.state == UIGestureRecognizerStateChanged && !self.didPresent) {
        double ty = [gesture translationInView:gesture.view].y;
        double vy = [gesture velocityInView:gesture.view].y;
        if (ty < -44.0 || vy < SBConst_0x5b0f0) {
            self.didPresent = YES;
            SBPresentControlCenter(); // 0x85fc
        }
    }
    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) self.didPresent = NO;
}
@end

@implementation SBHomePullDownNotificationCenterGestureTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (SBTouchIsOnIconView(touch)) return NO;
    return !SBTouchInHalfPullActionArea(touch, gesture, YES); // 0x8ea4,downward 恒 YES(原版)
}
// 0x8f38:下拉控制中心开时让行
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_homePullDownNotificationCenter || sb_homePullDownControlCenter ||
        sb_disableHomePullDownSearch) return NO;
    if (![gesture isKindOfClass:[UIPanGestureRecognizer class]]) return NO;
    CGPoint v = [(UIPanGestureRecognizer *)gesture velocityInView:gesture.view];
    return v.y > 120.0 && fabs(v.y) > fabs(v.x) * 1.25;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture // 0x906c 恒 YES
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
// 0x9074
- (void)handleHomePullDownNC:(UIPanGestureRecognizer *)gesture {
    if (!sb_homePullDownNotificationCenter || sb_homePullDownControlCenter ||
        sb_disableHomePullDownSearch) return;
    if (gesture.state == UIGestureRecognizerStateBegan) self.didPresent = NO;
    if (gesture.state == UIGestureRecognizerStateChanged && !self.didPresent) {
        double ty = [gesture translationInView:gesture.view].y;
        double vy = [gesture velocityInView:gesture.view].y;
        if (ty > 44.0 || vy > SBConst_0x5b0e8) {
            self.didPresent = YES;
            SBPresentNotificationCenter(); // 0x8a3c
        }
    }
    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) self.didPresent = NO;
}
@end

@implementation SBHomeHalfPullGestureTarget
// 0x9228:图标上不接收;按触点 x 定 rightHalf;该半边任一方向功能开才接收
// (原版此处不查 disableHomePullDownSearch,与整屏类不同,勿补)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (SBTouchIsOnIconView(touch)) return NO;
    UIView *view = gesture.view;
    if (!view) return NO;
    UIView *refView = view.window ?: view;
    double x = [touch locationInView:refView].x;
    double width = CGRectGetWidth(refView.bounds);
    if (!(x >= 0) || x > width || !(width > 0)) return NO; // 原版含 NaN/Inf 检查
    self.rightHalf = x >= width * 0.5;
    if (self.rightHalf)
        return sb_homeRightPullDownControlCenter || sb_homeRightPullUpControlCenter;
    return sb_homeLeftPullDownNotificationCenter || sb_homeLeftPullUpNotificationCenter;
}
// 0x9498:|vy|>120 且 |vy|>|vx|*1.25 时定 downward/action,action 非 0 才开始
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (![gesture isKindOfClass:[UIPanGestureRecognizer class]]) return NO;
    CGPoint v = [(UIPanGestureRecognizer *)gesture velocityInView:gesture.view];
    if (fabs(v.y) <= 120.0 || fabs(v.y) <= fabs(v.x) * 1.25) return NO;
    self.downward = v.y > 0;
    self.action = SBHalfPullActionForHalf(self.rightHalf, self.downward); // 0x9420
    return self.action != 0;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture // 0x95f4 恒 YES
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
// 0x95fc:同整屏类阈值;action==1 呈现通知中心,否则控制中心;结束清 didPresent 与 action
- (void)handleHomeHalfPull:(UIPanGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) self.didPresent = NO;
    if (gesture.state == UIGestureRecognizerStateChanged && !self.didPresent && self.action) {
        double ty = [gesture translationInView:gesture.view].y;
        double vy = [gesture velocityInView:gesture.view].y;
        BOOL triggered = self.downward
            ? (ty > 44.0 || vy > SBConst_0x5b0e8)
            : (ty < -44.0 || vy < SBConst_0x5b0f0);
        if (triggered) {
            self.didPresent = YES;
            if (self.action == 1) SBPresentNotificationCenter();
            else SBPresentControlCenter();
        }
    }
    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) {
        self.didPresent = NO;
        self.action = 0;
    }
}
@end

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
            ((void (*)(id, SEL, id))objc_msgSend)(master, masterClearSel, list);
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
    if (SBIsPasscodeOrCoverSheetPresented()) return NO;
    return SBXTwoFingerTouchAllowed_9c68(gesture, touch);
}
// 0xa558:ended 时锁屏(另查 0x9b88)
- (void)handleLockScreenDoubleTapToLock:(UIGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateEnded &&
        !SBIsPasscodeOrCoverSheetPresented()) SBSimulateLockButtonPress();
}
@end

@implementation SBLongPressLockGestureTarget
// 0xa648:同双击锁屏形态(longPressToLock 0x74460 + 自家 recognizer;槽 0x743c0 为推断)
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return sb_longPressToLock &&
           SBIsOwnGesture(gesture, sbx_longPressLockGesture_743c0);
}
// 0xa668:图标链判定
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_longPressToLock ||
        !SBIsOwnGesture(gesture, sbx_longPressLockGesture_743c0)) return NO;
    Class iconViewClass = NSClassFromString(@"SBIconView");
    for (UIView *view = touch.view; view; view = view.superview)
        if (iconViewClass && [view isKindOfClass:iconViewClass]) return NO;
    return YES;
}
// 0xa770:state==began 时锁屏(state 值按长按语义推断)
- (void)handleLongPressToLock:(UIGestureRecognizer *)gesture {
    if (!sb_longPressToLock) return;
    if (gesture.state == UIGestureRecognizerStateBegan) SBSimulateLockButtonPress();
}
@end

@implementation SBKillBackgroundGestureTarget
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture { // 0xa848,槽 0x743c8 为推断
    return sb_killBackgroundLongPress &&
           SBIsOwnGesture(gesture, sbx_killBackgroundGesture_743c8);
}
// 0xa868:图标链判定
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_killBackgroundLongPress ||
        !SBIsOwnGesture(gesture, sbx_killBackgroundGesture_743c8)) return NO;
    Class iconViewClass = NSClassFromString(@"SBIconView");
    for (UIView *view = touch.view; view; view = view.superview)
        if (iconViewClass && [view isKindOfClass:iconViewClass]) return NO;
    return YES;
}
// 0xa970:began 时震动 + 杀后台;clearButton 存在则禁用并 1 秒后恢复
// (原版 0x743c8 槽在此为 clearButton 视图;合并版复用已展开 helper 的 sbxClearButtons 集)
- (void)handleKillBackground:(UIGestureRecognizer *)gesture {
    if (!sb_killBackgroundLongPress) return;
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIImpactFeedbackGenerator *haptic =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic prepare];
    [haptic impactOccurred];
    SBXKillBackgroundApps_2f990(sb_killBackgroundPreserveNowPlaying, sb_killBackgroundWhitelist);
    NSSet *buttons = [sbxClearButtons copy];
    if (buttons.count) {
        for (UIButton *button in buttons) [button setEnabled:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            for (UIButton *button in buttons) [button setEnabled:YES];
        });
    }
}
@end

@implementation SBXLMaterialHostRoute
@end // 五属性访问器编译器生成;block 属性 copy 语义见声明

@implementation SBGracefulCloseFolderTapTarget
// 0xe03c:tapCount==1、文件夹未编辑/未滚动、触点在文件夹外才接收(点外部关闭;
// 后段沿 superview 链的类名判定调 0x30a58 三次,未还原,近似)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (![gesture isKindOfClass:[UITapGestureRecognizer class]]) return NO;
    if ([(UITapGestureRecognizer *)gesture tapCount] != 1) return NO;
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
    return !CGRectContainsPoint(view.bounds, point);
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

@implementation SBCustomDesktopIconPhotoPickerDelegate
// 0xe74c:选图回调:关 picker,取首个结果的 itemProvider 异步加载 UIImage 后保存为自定义图标
- (void)picker:(id)picker didFinishPicking:(NSArray *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    id result = [results firstObject];
    if (!self.bundleIdentifier.length || !result) return;
    id itemProvider = [result itemProvider];
    if (![itemProvider canLoadObjectOfClass:[UIImage class]]) return;
    NSString *bundleID = self.bundleIdentifier;
    [itemProvider loadObjectOfClass:[UIImage class]
                  completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
        if ([object isKindOfClass:[UIImage class]])
            SBXSaveCustomDesktopIcon(bundleID, object);
    }];
}
// UIImagePickerController 路径(已展开 helper 以此呈现,近似补齐)
- (void)imagePickerController:(UIImagePickerController *)picker
    didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    [picker dismissViewControllerAnimated:YES completion:nil];
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    if ([image isKindOfClass:[UIImage class]])
        SBXSaveCustomDesktopIcon(self.bundleIdentifier, image);
}
- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}
@end

// ---- SBXLiveBackdropView(0xaa78–0xcfc4,结构级重构,非逐行等价;batch5 §5.13) ----
static NSHashTable *sbxLiveBackdropViews; // 弱集合(供 ParametersReloaded 遍历)
static void SBXLiveBackdropParametersReloaded(CFNotificationCenterRef center,
                                              void *observer, CFNotificationName name,
                                              const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (SBXLiveBackdropView *view in [sbxLiveBackdropViews copy])
            [view reapplyFilterForParameterReload];
    });
}
@implementation SBXLiveBackdropView {
    NSString *_lgGroupName;
    CAGradientLayer *_specular, *_specularBoost;
    CALayer *_specularMask, *_specularBoostMask, *_nativeBlurLayer;
    double _nativeBlurRadius, _desiredNativeBlurRadius, _appliedScale, _appliedSpecularAngle;
    CGSize _scaleInputSize;
    BOOL _backdropConfigured, _filterAttached, _waitingForFilterRegistration;
    BOOL _hasScaleInputSize, _usesDynamicRadius, _defaultSpecularEnabled, _hasEffectiveFilterCache;
    unsigned _lgId;
    NSString *_cachedEffectiveFilterType, *_appliedFilterType;
    NSInteger _cachedRadiusStep, _cachedInterfaceStyle;
}
+ (Class)layerClass { // 0xaa78 -> helper 0xaab0
    return NSClassFromString(@"CABackdropLayer") ?: [CALayer class];
}
// 0xaaf8
- (instancetype)initWithFrame:(CGRect)frame groupName:(NSString *)groupName {
    self = [super initWithFrame:frame];
    if (self) {
        static unsigned nextId;
        _lgId = ++nextId;
        _lgGroupName = groupName.length ? [groupName copy]
            : [NSString stringWithFormat:@"com.wkk.systembox.liquidglass.g%u", _lgId];
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _defaultSpecularEnabled = YES;
        _cachedRadiusStep = -1;
        _cachedInterfaceStyle = -1;
        if (!sbxLiveBackdropViews)
            sbxLiveBackdropViews = [NSHashTable weakObjectsHashTable];
        [sbxLiveBackdropViews addObject:self];
        static dispatch_once_t observerOnce;
        dispatch_once(&observerOnce, ^{
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                SBXLiveBackdropParametersReloaded,
                CFSTR("com.wkk.systembox.liquidglass/ParametersReloaded"), NULL,
                (CFNotificationSuspensionBehavior)4);
        });
    }
    return self;
}
- (void)dealloc { // 0xaf30:从弱集合移除(ARC,不调 super;Darwin 观察者为进程级单次注册)
    [sbxLiveBackdropViews removeObject:self];
}
// 0xb230:值变化才更新并 updateSpecular
- (void)setLgSpecularEnabledOverride:(NSNumber *)override {
    if (_lgSpecularEnabledOverride == override ||
        [_lgSpecularEnabledOverride isEqualToNumber:override]) return;
    _lgSpecularEnabledOverride = [override copy];
    [self updateSpecular];
}
- (void)invalidateEffectiveFilterType { // 0xb2cc
    _hasEffectiveFilterCache = NO;
    _cachedEffectiveFilterType = nil;
    _cachedRadiusStep = -1;
}
// 0xb31c:com.wkk.systembox.liquidglass + .r<step> + (.dark),带缓存/迟滞
- (NSString *)effectiveFilterType {
    CGRect bounds = self.bounds;
    double radius = self.layer.cornerRadius;
    double minSide = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    double ratio = minSide > 0 ? radius / minSide : 0;
    ratio = MIN(MAX(ratio, 0), 0.5);
    NSInteger step = (NSInteger)llround(ratio * 32.0);
    if (_cachedRadiusStep >= 0 && llabs(step - _cachedRadiusStep) < 1)
        step = _cachedRadiusStep;
    NSInteger style = self.traitCollection.userInterfaceStyle;
    if (_hasEffectiveFilterCache && step == _cachedRadiusStep &&
        style == _cachedInterfaceStyle && _cachedEffectiveFilterType)
        return _cachedEffectiveFilterType;
    NSMutableString *type = [@"com.wkk.systembox.liquidglass" mutableCopy];
    [type appendFormat:@".r%ld", (long)step];
    if (style == UIUserInterfaceStyleDark) [type appendString:@".dark"];
    _cachedRadiusStep = step;
    _cachedInterfaceStyle = style;
    _cachedEffectiveFilterType = [type copy];
    _hasEffectiveFilterCache = YES;
    return _cachedEffectiveFilterType;
}
- (void)didMoveToWindow { // 0xb550
    [super didMoveToWindow];
    if (self.window) { [self applyFilters]; [self setNeedsLayout]; }
}
- (void)didMoveToSuperview { [super didMoveToSuperview]; } // 0xb5c4(+运动 helper,未还原)
- (void)setHidden:(BOOL)hidden { // 0xb600:变化才 super
    if (self.isHidden == hidden) return;
    [super setHidden:hidden];
}
- (void)setAlpha:(double)alpha { // 0xb65c:变化才 super
    if (self.alpha == alpha) return;
    [super setAlpha:alpha];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous { // 0xb6cc
    [super traitCollectionDidChange:previous];
    if (previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self invalidateEffectiveFilterType];
        [self applyFilters];
    }
}
- (void)layoutSubviews { // 0xb7d0
    [super layoutSubviews];
    [self applyFilters];
    [self updateSpecular];
}
// 0xb824
- (BOOL)lgMotionHighlightsVisible {
    if (self.isHidden || !self.window || self.alpha <= 0) return NO;
    if (CGRectIsEmpty(self.bounds)) return NO;
    UIView *superview = self.superview;
    return !(superview && (superview.isHidden || superview.alpha <= 0));
}
// 0xb960:nativeBlur overlay(groupName 后缀 .nativeblur、gaussianBlur filter;结构近似)
- (void)updateNativeBlurOverlayWithRadius:(double)radius filterClass:(Class)filterClass {
    _desiredNativeBlurRadius = radius;
    if (radius <= 0) {
        [_nativeBlurLayer removeFromSuperlayer];
        _nativeBlurLayer = nil;
        _nativeBlurRadius = 0;
        return;
    }
    if (!_nativeBlurLayer) {
        Class backdropClass = NSClassFromString(@"CABackdropLayer");
        if (!backdropClass) return;
        _nativeBlurLayer = [backdropClass layer];
        [self.layer addSublayer:_nativeBlurLayer];
    }
    _nativeBlurLayer.frame = self.bounds;
    _nativeBlurLayer.cornerRadius = self.layer.cornerRadius;
    _nativeBlurLayer.cornerCurve = self.layer.cornerCurve;
    _nativeBlurLayer.masksToBounds = YES;
    [_nativeBlurLayer setValue:[_lgGroupName stringByAppendingString:@".nativeblur"]
                        forKey:@"groupName"];
    if (radius != _nativeBlurRadius) {
        SEL sel = NSSelectorFromString(@"filterWithName:");
        id filter = [filterClass respondsToSelector:sel]
            ? ((id (*)(id, SEL, id))objc_msgSend)(filterClass, sel, @"gaussianBlur") : nil;
        if (filter) {
            [filter setValue:@(radius) forKey:@"inputRadius"];
            [filter setValue:@YES forKey:@"inputNormalizeEdges"];
            _nativeBlurLayer.filters = @[filter];
            _nativeBlurRadius = radius;
        }
    }
}
// 0xc000:specular 双层(boost)+ mask(几何/opacity 数值未逐指令还原,结构近似)
- (void)updateSpecular {
    BOOL enabled = _lgSpecularEnabledOverride
        ? _lgSpecularEnabledOverride.boolValue : _defaultSpecularEnabled;
    if (!enabled || CGRectIsEmpty(self.bounds)) {
        _specular.hidden = YES;
        _specularBoost.hidden = YES;
        return;
    }
    if (!_specular) {
        _specular = [CAGradientLayer layer];
        _specular.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.35].CGColor,
                             (id)[UIColor clearColor].CGColor];
        _specularMask = [CALayer layer];
        _specularMask.backgroundColor = [UIColor whiteColor].CGColor;
        _specular.mask = _specularMask;
        [self.layer addSublayer:_specular];
    }
    if (!_specularBoost) {
        _specularBoost = [CAGradientLayer layer];
        _specularBoost.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.18].CGColor,
                                  (id)[UIColor clearColor].CGColor];
        _specularBoostMask = [CALayer layer];
        _specularBoostMask.backgroundColor = [UIColor whiteColor].CGColor;
        _specularBoost.mask = _specularBoostMask;
        [self.layer addSublayer:_specularBoost];
    }
    for (CAGradientLayer *layer in @[_specular, _specularBoost]) {
        layer.hidden = NO;
        layer.frame = self.bounds;
        layer.cornerRadius = self.layer.cornerRadius;
        layer.cornerCurve = self.layer.cornerCurve;
        layer.masksToBounds = YES;
        layer.mask.frame = self.bounds;
        layer.mask.cornerRadius = self.layer.cornerRadius;
        layer.mask.cornerCurve = self.layer.cornerCurve;
    }
    [self applySpecularAngle:_appliedSpecularAngle];
}
// 0xc948:sincos 定 gradient start/endPoint
- (void)applySpecularAngle:(double)angle {
    if (self.isHidden) return;
    double s = sin(angle), c = cos(angle);
    _appliedSpecularAngle = angle;
    _specular.startPoint = CGPointMake(0.5 - c * 0.5, 0.5 - s * 0.5);
    _specular.endPoint = CGPointMake(0.5 + c * 0.5, 0.5 + s * 0.5);
    _specularBoost.startPoint = _specular.startPoint;
    _specularBoost.endPoint = _specular.endPoint;
}
// 0xca70
- (void)applyFilters {
    @try {
        CALayer *layer = self.layer;
        Class backdropClass = NSClassFromString(@"CABackdropLayer");
        if (!backdropClass || ![layer isKindOfClass:backdropClass]) return;
        _backdropConfigured = YES;
        [layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
        [layer setValue:@NO forKey:@"windowServerAware"];
        [layer setValue:_lgGroupName forKey:@"groupName"];
        [layer setValue:@"com.wkk.systembox.liquidglass" forKey:@"groupNamespace"];
        [layer setValue:@YES forKey:@"ignoresScreenClip"];
        double scale = _appliedScale > 0 ? _appliedScale : 1.0;
        [layer setValue:@(scale) forKey:@"scale"];
        NSString *type = [self effectiveFilterType];
        if (![type isEqualToString:_appliedFilterType]) {
            Class filterClass = NSClassFromString(@"CAFilter");
            SEL sel = NSSelectorFromString(@"filterWithType:");
            id filter = [filterClass respondsToSelector:sel]
                ? ((id (*)(id, SEL, id))objc_msgSend)(filterClass, sel, type) : nil;
            if (filter) {
                layer.filters = @[filter];
                _appliedFilterType = [type copy];
                _filterAttached = YES;
                _waitingForFilterRegistration = NO;
            } else {
                _waitingForFilterRegistration = YES;
            }
        }
        [self updateNativeBlurOverlayWithRadius:_desiredNativeBlurRadius
                                    filterClass:NSClassFromString(@"CAFilter")];
    } @catch (NSException *e) {
        SBXLLog(@"applyFilters exception: %s", e.reason.UTF8String);
    }
}
- (void)reapplyFilterForParameterReload { // 0xcf30
    _appliedFilterType = nil;
    [self invalidateEffectiveFilterType];
    [self applyFilters];
    [self.layer setNeedsDisplay];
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

// ---- 液态玻璃导出 API 定义(batch5 §7;SBXLLog/SBXLMaterialHasGlass/kSBXLGlassKey 已定义,不重复) ----
static const void *kSBXLOutsetKey = &kSBXLOutsetKey;             // 0x74100
static const void *kSBXLCornerRadiusKey = &kSBXLCornerRadiusKey; // 0x74108
static SBXLMaterialHostRoute *sb_liquidGlassRoute;               // 0x744b8 单例槽

void SBXLRemoveGlassFromMaterial(UIView *material, const void *key) { // 0xda10
    id glass = objc_getAssociatedObject(material, key);
    if (!glass) return;
    objc_setAssociatedObject(material, key, nil, OBJC_ASSOCIATION_ASSIGN);
    [material setHidden:NO];
    [glass removeFromSuperview];
}

// 0xd0a4/0xd5a8 共用:按 outset 外扩 frame 并校正 glass 几何
static void SBXLApplyGlassGeometry(UIView *material, SBXLiveBackdropView *glass,
                                   UIEdgeInsets outset, double cornerRadius) {
    if (cornerRadius < 0) cornerRadius = material.layer.cornerRadius;
    CGRect mf = material.frame;
    CGRect glassFrame = CGRectMake(mf.origin.x - outset.left, mf.origin.y - outset.top,
                                   mf.size.width + outset.left + outset.right,
                                   mf.size.height + outset.top + outset.bottom);
    UIView *superview = material.superview;
    if (superview && glass.superview != superview)
        [superview insertSubview:glass aboveSubview:material];
    if (!CGRectEqualToRect(glass.frame, glassFrame)) glass.frame = glassFrame;
    if (fabs(glass.layer.cornerRadius - cornerRadius) > 0.5)
        glass.layer.cornerRadius = cornerRadius;
    if (![glass.layer.cornerCurve isEqualToString:kCACornerCurveContinuous])
        glass.layer.cornerCurve = kCACornerCurveContinuous;
    if (!glass.layer.masksToBounds) glass.layer.masksToBounds = YES;
}

void SBXLInjectGlassIntoMaterialGroupType(UIView *material, const void *key,
                                          UIEdgeInsets outset, double cornerRadius,
                                          NSString *groupName) { // 0xd0a4
    if (!material.superview) return;
    SBXLiveBackdropView *glass = objc_getAssociatedObject(material, key);
    if (glass) {
        SBXLApplyGlassGeometry(material, glass, outset, cornerRadius);
        [glass setNeedsLayout];
    } else {
        CGRect mf = material.frame;
        CGRect glassFrame = CGRectMake(mf.origin.x - outset.left, mf.origin.y - outset.top,
                                       mf.size.width + outset.left + outset.right,
                                       mf.size.height + outset.top + outset.bottom);
        glass = [[SBXLiveBackdropView alloc] initWithFrame:glassFrame groupName:groupName];
        glass.layer.cornerRadius = cornerRadius < 0 ? material.layer.cornerRadius : cornerRadius;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.layer.masksToBounds = YES;
        objc_setAssociatedObject(material, key, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(glass, kSBXLOutsetKey,
            [NSValue valueWithUIEdgeInsets:outset], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(glass, kSBXLCornerRadiusKey,
            @(cornerRadius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [material.superview insertSubview:glass aboveSubview:material];
    }
    if (!material.isHidden) material.hidden = YES;
}

void SBXLResyncGlassGeometry(UIView *material, const void *key) { // 0xd5a8
    SBXLiveBackdropView *glass = objc_getAssociatedObject(material, key);
    if (!glass) return;
    NSValue *outsetValue = objc_getAssociatedObject(glass, kSBXLOutsetKey);
    NSNumber *radiusValue = objc_getAssociatedObject(glass, kSBXLCornerRadiusKey);
    if (!outsetValue || !radiusValue) return;
    SBXLApplyGlassGeometry(material, glass,
                           [outsetValue UIEdgeInsetsValue], [radiusValue doubleValue]);
}

void SBXLRegisterMaterialHost(long hostType, BOOL (^matcher)(UIView *), UIEdgeInsets outset,
                              double (^cornerRadiusProvider)(UIView *), NSString *groupName,
                              void (^postInstall)(UIView *, SBXLiveBackdropView *)) { // 0xde78
    (void)hostType; // x0 未使用
    if (!matcher || sb_liquidGlassRoute) return;
    SBXLMaterialHostRoute *route = [SBXLMaterialHostRoute new];
    route.matcher = matcher;
    route.outset = outset;
    route.cornerRadiusProvider = cornerRadiusProvider;
    route.groupName = groupName;
    route.postInstall = postInstall;
    sb_liquidGlassRoute = route;
    SBXRegisterMaterialRouteInternal(route); // 合并:已展开 helper 的路由表同步登记
}


// ---------- Hooks(240 组;gate 见每组注释) ----------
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
    if (sb_hideZoomLevelControl) {
        [self setHidden:YES];
        [self setAlpha:0];
        return;
    }
    %orig;
}
// IMP 0x19898 (reconstructed, see analysis/reconstruction/)
- (void)_updateSubviews {
    if (sb_hideZoomLevelControl) {
        [self setHidden:YES];
        [self setAlpha:0];
        return;
    }
    %orig;
}
// IMP 0x19910 (reconstructed, see analysis/reconstruction/)
- (void)setSelectedZoomLevel:(id)arg1 {
    if (sb_hideZoomLevelControl) {
        [self setHidden:YES];
        [self setAlpha:0];
        return;
    }
    %orig(arg1);
}
%end
%end

// segment=Phone/Messages gate=(常驻)
%group G12__UICollectionViewListLayoutSectionConfiguration
%hook _UICollectionViewListLayoutSectionConfiguration
// IMP 0x178b8 (reconstructed, see analysis/reconstruction/)
- (void)setSeparatorStyle:(NSInteger)arg1 {
    if ((sb_isPhoneProcess && sb_disablePhoneSeparators) ||
        (sb_isMessagesProcess && sb_disableMessagesSeparators)) {
        arg1 = 0;
    }
    %orig(arg1);
}
%end
%end

// segment=Phone/Messages gate=(常驻)
%group G13_UITableViewCell
%hook UITableViewCell
// IMP 0x17908 (reconstructed, see analysis/reconstruction/)
- (void)_updateSeparatorContent {
    if ((sb_isPhoneProcess && sb_disablePhoneSeparators) ||
        (sb_isMessagesProcess && sb_disableMessagesSeparators)) {
        return;
    }
    %orig;
}
// IMP 0x17954 (reconstructed, see analysis/reconstruction/)
- (void)_updateSeparatorContent:(id)arg1 {
    if ((sb_isPhoneProcess && sb_disablePhoneSeparators) ||
        (sb_isMessagesProcess && sb_disableMessagesSeparators)) {
        return;
    }
    %orig(arg1);
}
%end
%end

// segment=Phone/Messages gate=(常驻)
%group G14__UICollectionViewListSeparatorView
%hook _UICollectionViewListSeparatorView
// IMP 0x179a0 (reconstructed, see analysis/reconstruction/)
- (void)applyLayoutAttributes:(id)arg1 {
    %orig(arg1);
    if ((sb_isPhoneProcess && sb_disablePhoneSeparators) ||
        (sb_isMessagesProcess && sb_disableMessagesSeparators)) {
        [self setHidden:YES];
    }
}
%end
%end

// segment=Phone/Messages gate=(常驻)
%group G15__UITableViewCellSeparatorView
%hook _UITableViewCellSeparatorView
// IMP 0x17a60 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if ((sb_isPhoneProcess && sb_disablePhoneSeparators) ||
        (sb_isMessagesProcess && sb_disableMessagesSeparators)) {
        [self setHidden:YES];
    }
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G16_UICalloutBarButton
%hook UICalloutBarButton
// IMP 0x1a124 (reconstructed, see analysis/reconstruction/)
- (void)setDividerOffset:(double)arg1 {
    %orig(0);
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G17_UITableViewCell
%hook UITableViewCell
// IMP 0x1a134 (reconstructed, see analysis/reconstruction/)
- (void)_updateSeparatorContent {
}
// IMP 0x1a138 (reconstructed, see analysis/reconstruction/)
- (void)_updateSeparatorContent:(id)arg1 {
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G18__UIAlertControllerInterfaceActionGroupView
%hook _UIAlertControllerInterfaceActionGroupView
// IMP 0x1a13c (reconstructed, see analysis/reconstruction/)
- (BOOL)_shouldShowSeparatorAboveActionsSequenceView {
    return NO;
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G19__UICollectionViewListLayoutSectionConfiguration
%hook _UICollectionViewListLayoutSectionConfiguration
// IMP 0x1a144 (reconstructed, see analysis/reconstruction/)
- (void)setSeparatorStyle:(NSInteger)arg1 {
    %orig(0);
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G20__UIInterfaceActionSeparatableSequenceView
%hook _UIInterfaceActionSeparatableSequenceView
// IMP 0x1a154 (reconstructed, see analysis/reconstruction/)
- (id)_addSeparatorToStackAndMutableArray:(id)arg1 preferSectionStyle:(id)arg2 {
    return nil; // 原 IMP 仅 ret,未设 x0
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G21__UIInterfaceActionBlankSeparatorView
%hook _UIInterfaceActionBlankSeparatorView
// IMP 0x1a158 (reconstructed, see analysis/reconstruction/)
- (void)setConstantAxisDimension:(double)arg1 {
    %orig(0);
}
%end
%end

// segment=SB+Preferences(分隔线) gate=disableSeparators
%group G22__UIVisualEffectContentView
%hook _UIVisualEffectContentView
// IMP 0x1a168 (reconstructed, see analysis/reconstruction/)
- (void)applyRequestedFilterEffects {
}
%end
%end

// segment=Preferences gate=(常驻)
%group G23__UIScrollViewScrollIndicator
%hook _UIScrollViewScrollIndicator
// IMP 0x1a16c (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBUpdateSettingsScrollIndicator(self);
}
%end
%end

// segment=Preferences gate=(常驻)
%group G24_PSKeyboardNavigationSearchController
%hook PSKeyboardNavigationSearchController
// IMP 0x1a228 (reconstructed, see analysis/reconstruction/)
- (id)initWithSearchResultsController:(id)arg1 {
    if (sb_disableSettingsSearch) return nil;
    return %orig(arg1);
}
%end
%end

// segment=Preferences gate=(常驻)
%group G25_PSUIPrefsListController
%hook PSUIPrefsListController
// IMP 0x1a2d0 (reconstructed, see analysis/reconstruction/)
- (id)init {
    self = %orig;
    SBHideSettingsSearchUI(self);
    return self;
}
// IMP 0x1a318 (reconstructed, see analysis/reconstruction/)
- (void)loadView {
    %orig;
    SBHideSettingsSearchUI(self);
}
// IMP 0x1a358 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews {
    %orig;
    SBHideSettingsSearchUI(self);
}
// IMP 0x1a398 (reconstructed, see analysis/reconstruction/)
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    SBHideSettingsSearchUI(self);
}
// IMP 0x1a3d8 (reconstructed, see analysis/reconstruction/)
- (void)setSpotlightSearchController:(id)arg1 {
    %orig(sb_disableSettingsSearch ? nil : arg1);
    SBHideSettingsSearchUI(self);
}
// IMP 0x1a464 (reconstructed, see analysis/reconstruction/)
- (id)spotlightSearchController {
    if (sb_disableSettingsSearch) return nil;
    return %orig;
}
// IMP 0x1a4b0 (reconstructed, see analysis/reconstruction/)
- (void)continueSearchInSettingsWithTerm:(id)arg1 {
    if (sb_disableSettingsSearch) return;
    %orig(arg1);
}
- (void)_delayedSpotlightSearch { // IMP 0x1a534 orig 0x74690
    if (sb_disableSettingsSearch) return;
    %orig;
}
%end
%end

// segment=Preferences gate=(常驻)
%group G26_UIImage
%hook UIImage
// IMP 0x1a550 (reconstructed, see analysis/reconstruction/)
+ (id)_applicationIconImageForBundleIdentifier:(id)arg1 format:(long)arg2 {
    UIImage *origImage = %orig(arg1, arg2);
    UIImage *custom = SBCustomIconImageForBundleIdentifier(arg1, origImage);
    return custom ?: origImage;
}
// IMP 0x1a61c (reconstructed, see analysis/reconstruction/)
+ (id)_applicationIconImageForBundleIdentifier:(id)arg1 format:(long)arg2 scale:(double)arg3 {
    UIImage *origImage = %orig(arg1, arg2, arg3);
    UIImage *custom = SBCustomIconImageForBundleIdentifier(arg1, origImage);
    return custom ?: origImage;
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

// segment=SpringBoard gate=hideChargingAlert
%group G29_SBUIController
%hook SBUIController
- (void)possiblyWakeForPowerStatusChangeWithUnlockSource:(id)arg1 { // IMP 0x1b51c orig 0x746d8
    if (sb_disableLockScreenChargingWake) return;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=notificationNoWakeEnabled
%group G30_SBNCScreenController
%hook SBNCScreenController
// IMP 0x1b620 (reconstructed, see analysis/reconstruction/)
- (BOOL)canTurnOnScreenForNotificationRequest:(id)arg1 {
    if (sb_notificationNoWakeEnabled) return NO;
    return %orig(arg1);
}
- (void)_turnOnScreen { // IMP 0x1b6a8 orig 0x74700
    if (sb_notificationNoWakeEnabled) return;
    %orig;
}
%end
%end

// segment=SpringBoard gate=notificationNoWakeEnabled
%group G31_SBLockScreenNotificationListController
%hook SBLockScreenNotificationListController
- (void)_turnOnScreen { // IMP 0x1b6c4 orig 0x74708
    if (sb_notificationNoWakeEnabled) return;
    %orig;
}
%end
%end

// segment=SpringBoard gate=silentNotifs
%group G32_SBNCSoundController
%hook SBNCSoundController
// IMP 0x1b6e0 (reconstructed, see analysis/reconstruction/)
- (BOOL)canPlaySoundForNotificationRequest:(id)arg1 {
    if (sb_silentNotifs &&
        ![[arg1 sectionIdentifier] isEqualToString:@"com.apple.mobiletimer"]) {
        id media = [NSClassFromString(@"SBMediaController") performSelector:@selector(sharedInstance)];
        if ([media isPlaying]) return NO;
    }
    return %orig(arg1);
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
        sb_dndAssertionTaken = YES;
        if (sb_dndWasActiveBeforeRecording) return;
        Class detailsCls = NSClassFromString(@"DNDModeAssertionDetails");
        id service = SBGetDNDAssertionService();
        if (!detailsCls || !service) return;
        id details = [detailsCls userRequestedAssertionDetailsWithIdentifier:@"com.apple.control-center.manual-toggle"
                                                               modeIdentifier:@"com.apple.donotdisturb.mode.default"
                                                                     lifetime:0];
        [service takeModeAssertionWithDetails:details error:nil];
    } else {
        if (!sb_dndAssertionTaken) return;
        sb_dndAssertionTaken = NO;
        if (sb_dndWasActiveBeforeRecording) return;
        if (!SBIsDNDActive()) return;
        id service = SBGetDNDAssertionService();
        if (service) [service invalidateAllActiveModeAssertionsWithError:nil];
    }
}
%end
%end

// segment=SpringBoard gate=disableAppLibrary
%group G34_SBRootFolderControllerConfiguration
%hook SBRootFolderControllerConfiguration
- (BOOL)ignoresOverscrollOnLastPageOrientations { // IMP 0x1b978 orig 0x74738
    if (sb_disableAppLibrary) return NO;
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
    // FIX (vs original): keep trailing page so home pull-down search can present;
    // overscroll hooks below still block swiping into App Library.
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

// segment=SpringBoard gate=disableTodayView
%group G37_SBRootFolderControllerConfiguration
%hook SBRootFolderControllerConfiguration
- (BOOL)ignoresOverscrollOnFirstPageOrientations { // IMP 0x1bc50 orig 0x74778
    if (sb_disableTodayView) return NO;
    return %orig;
}
// IMP 0x1bc70 (reconstructed, see analysis/reconstruction/)
- (void)setIgnoresOverscrollOnFirstPageOrientations:(NSInteger)arg1 {
    %orig(sb_disableTodayView ? 0 : arg1);
}
%end
%end

// segment=SpringBoard gate=disableTodayView
%group G38_SBMainDisplayPolicyAggregator
%hook SBMainDisplayPolicyAggregator
- (BOOL)_allowsCapabilityTodayViewWithExplanation:(id)arg1 { // IMP 0x1bc8c orig 0x74788
    if (sb_disableTodayView) return NO;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableTodayView
%group G39_SBRootFolderController
%hook SBRootFolderController
- (BOOL)isTodayViewPageHidden { // IMP 0x1bcac orig 0x74790
    if (sb_disableTodayView) return YES;
    return %orig;
}
// IMP 0x1bccc (reconstructed, see analysis/reconstruction/)
- (void)setTodayViewPageHidden:(BOOL)arg1 {
    %orig(arg1 || sb_disableTodayView);
}
%end
%end

// segment=SpringBoard gate=disableTodayView
%group G40_SBIconController
%hook SBIconController
// IMP 0x1bcec (reconstructed, see analysis/reconstruction/)
- (BOOL)_shouldTodayViewController:(id)arg1 receiveTouch:(id)arg2 {
    if (sb_disableTodayView) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1bd98 (reconstructed, see analysis/reconstruction/)
- (void)activateTodayViewWithCompletion:(void (^)(void))arg1 {
    if (sb_disableTodayView) {
        if (arg1) arg1();
        return;
    }
    %orig(arg1);
}
// IMP 0x1be34 (reconstructed, see analysis/reconstruction/)
- (void)presentTodayOverlayForIconManager:(id)arg1 {
    if (sb_disableTodayView) return;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableTodayView
%group G41_SBHIconManager
%hook SBHIconManager
// IMP 0x1beb8 (reconstructed, see analysis/reconstruction/)
- (void)presentTodayOverlayForIconDragManager:(id)arg1 {
    if (sb_disableTodayView) return;
    %orig(arg1);
}
- (void)presentTodayOverlay { // IMP 0x1bf3c orig 0x747c0
    if (sb_disableTodayView) return;
    %orig;
}
%end
%end

// segment=SpringBoard gate=disableTodayViewEditButton
%group G42_WGShortLookStyleButton
%hook WGShortLookStyleButton
// IMP 0x1bf58 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_disableTodayViewEditButton) [self setHidden:YES];
}
%end
%end

// segment=SpringBoard gate=disableAppLibraryPullDown
%group G43_SBHLibrarySearchController
%hook SBHLibrarySearchController
- (double)_searchPresentationProgressForOffset:(id)arg1 { // IMP 0x1bfb4 orig 0x747e0
    if (sb_disableAppLibraryPullDown) return 0.0;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G44_SBSearchGesture
%hook SBSearchGesture
// IMP 0x1bfd4 (reconstructed, see analysis/reconstruction/)
- (BOOL)searchScrollViewShouldRecognize:(id)arg1 {
    if (sb_disableHomePullDownSearch || sb_homePullDownControlCenter ||
        sb_homePullDownNotificationCenter) {
        return NO;
    }
    if (sb_homeLeftPullDownNotificationCenter || sb_homeRightPullDownControlCenter) {
        if ([arg1 isKindOfClass:[UIView class]]) { // classref 0x738a0,名待核
            id gesture = [arg1 performSelector:NSSelectorFromString(@"panGestureRecognizer")]; // selref 0x72ae8,名待核
            if ([gesture isKindOfClass:[UIGestureRecognizer class]] && // classref 0x737d8,名待核
                [gesture numberOfTouches] != 0) {
                UIView *refView = [arg1 window] ?: arg1;
                CGPoint location = [gesture locationInView:refView];
                CGPoint translation = [gesture translationInView:refView];
                double width = CGRectGetWidth([refView bounds]);
                if (SBHalfPullActionForStartX(YES, location.x - translation.x, width) != 0) {
                    return NO;
                }
            }
        }
    }
    return %orig(arg1);
}
// IMP 0x1c200 (reconstructed, see analysis/reconstruction/)
- (void)revealAnimated:(BOOL)arg1 {
    if (sb_disableHomePullDownSearch || sb_homePullDownControlCenter ||
        sb_homePullDownNotificationCenter) {
        return;
    }
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableHomeStatusBarLeftPullDown
%group G45_SBCoverSheetSystemGesturesDelegate
%hook SBCoverSheetSystemGesturesDelegate
// IMP 0x1c238 (reconstructed, see analysis/reconstruction/)
- (BOOL)_canPresentGestureBegin {
    if (SBShouldBlockHomeStatusBarPullDown(YES)) return NO;
    return %orig;
}
// IMP 0x1c298 (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizerShouldBegin:(id)arg1 {
    if (SBShouldBlockHomeStatusBarPullDown(YES) &&
        (arg1 == [self presentGestureRecognizer] ||
         arg1 == [self indirectPresentGestureRecognizer])) {
        return NO;
    }
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableHomeStatusBarRightPullDown
%group G46_SBControlCenterController
%hook SBControlCenterController
// IMP 0x1c384 (reconstructed, see analysis/reconstruction/)
- (BOOL)_shouldAllowControlCenterGesture {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return NO;
    return %orig;
}
// IMP 0x1c3e4 (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizerShouldBegin:(id)arg1 {
    if (SBShouldBlockHomeStatusBarPullDown(NO) &&
        (arg1 == [self statusBarPullGestureRecognizer] ||
         arg1 == [self indirectStatusBarPullGestureRecognizer])) {
        return NO;
    }
    return %orig(arg1);
}
// IMP 0x1c4d0 (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizer:(id)arg1 shouldReceiveTouch:(id)arg2 {
    if (SBShouldBlockHomeStatusBarPullDown(NO) &&
        (arg1 == [self statusBarPullGestureRecognizer] ||
         arg1 == [self indirectStatusBarPullGestureRecognizer])) {
        return NO;
    }
    return %orig(arg1, arg2);
}
// IMP 0x1c5e0 (reconstructed, see analysis/reconstruction/)
- (void)_handleStatusBarPullDownGesture:(id)arg1 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return;
    %orig(arg1);
}
// IMP 0x1c664 (reconstructed, see analysis/reconstruction/)
- (BOOL)grabberTongue:(id)arg1 shouldReceiveTouch:(id)arg2 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1c710 (reconstructed, see analysis/reconstruction/)
- (BOOL)grabberTongueOrPullEnabled:(BOOL)arg1 forGestureRecognizer:(id)arg2 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1c7bc (reconstructed, see analysis/reconstruction/)
- (BOOL)grabberTongue:(id)arg1 shouldShowTongueOnFirstSwipeWithEdgeLocation:(double)arg2 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1c854 (reconstructed, see analysis/reconstruction/)
- (BOOL)grabberTongue:(id)arg1 shouldAllowSecondSwipeWithEdgeLocation:(double)arg2 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1c8ec (reconstructed, see analysis/reconstruction/)
- (void)grabberTongueBeganPulling:(id)arg1 withDistance:(double)arg2 andVelocity:(double)arg3 andGesture:(id)arg4 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return;
    %orig(arg1, arg2, arg3, arg4);
}
// IMP 0x1c9ac (reconstructed, see analysis/reconstruction/)
- (void)grabberTongueUpdatedPulling:(id)arg1 withDistance:(double)arg2 andVelocity:(double)arg3 andGesture:(id)arg4 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return;
    %orig(arg1, arg2, arg3, arg4);
}
// IMP 0x1ca6c (reconstructed, see analysis/reconstruction/)
- (void)grabberTongueEndedPulling:(id)arg1 withDistance:(double)arg2 andVelocity:(double)arg3 andGesture:(id)arg4 {
    if (SBShouldBlockHomeStatusBarPullDown(NO)) return;
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=disableHomeStatusBarRightPullDown
%group G47_SBGrabberTongue
%hook SBGrabberTongue
// IMP 0x1cb2c (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizerShouldBegin:(id)arg1 {
    id delegate = [self respondsToSelector:@selector(delegate)] ? [self delegate] : nil;
    Class cls = NSClassFromString(@"SBControlCenterController");
    if (cls && [delegate isKindOfClass:cls] && SBShouldBlockHomeStatusBarPullDown(NO)) {
        return NO;
    }
    return %orig(arg1);
}
// IMP 0x1cc18 (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizer:(id)arg1 shouldReceiveTouch:(id)arg2 {
    id delegate = [self respondsToSelector:@selector(delegate)] ? [self delegate] : nil;
    Class cls = NSClassFromString(@"SBControlCenterController");
    if (cls && [delegate isKindOfClass:cls] && SBShouldBlockHomeStatusBarPullDown(NO)) {
        return NO;
    }
    return %orig(arg1, arg2);
}
// IMP 0x1cd30 (reconstructed, see analysis/reconstruction/)
- (BOOL)_shouldReceiveTouch:(id)arg1 {
    id delegate = [self respondsToSelector:@selector(delegate)] ? [self delegate] : nil;
    Class cls = NSClassFromString(@"SBControlCenterController");
    if (cls && [delegate isKindOfClass:cls] && SBShouldBlockHomeStatusBarPullDown(NO)) {
        return NO;
    }
    return %orig(arg1);
}
// IMP 0x1ce1c (reconstructed, see analysis/reconstruction/)
- (BOOL)_tongueOrPullEnabledForGestureRecognizer:(id)arg1 {
    id delegate = [self respondsToSelector:@selector(delegate)] ? [self delegate] : nil;
    Class cls = NSClassFromString(@"SBControlCenterController");
    if (cls && [delegate isKindOfClass:cls] && SBShouldBlockHomeStatusBarPullDown(NO)) {
        return NO;
    }
    return %orig(arg1);
}
// IMP 0x1cf08 (reconstructed, see analysis/reconstruction/)
- (void)_handlePullGesture:(id)arg1 {
    id delegate = [self respondsToSelector:@selector(delegate)] ? [self delegate] : nil;
    Class cls = NSClassFromString(@"SBControlCenterController");
    if (cls && [delegate isKindOfClass:cls] && SBShouldBlockHomeStatusBarPullDown(NO)) {
        return;
    }
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G48_SBHomeGestureFinalDestinationSwitcherModifier
%hook SBHomeGestureFinalDestinationSwitcherModifier
// IMP 0x1cff0 (reconstructed, see analysis/reconstruction/)
- (NSInteger)currentFinalDestination {
    NSInteger result = %orig;
    if (sb_disableBottomHomeBarSwipe && result >= 1 && result <= 3) return 0;
    return result;
}
%end
%end

// segment=SpringBoard gate=disableTodayViewPullDownSearch
%group G49_SBTodayViewController
%hook SBTodayViewController
// IMP 0x1d028 (reconstructed, see analysis/reconstruction/)
- (BOOL)spotlightPresenterAllowsPullToSearch:(id)arg1 {
    if (sb_disableTodayViewPullDownSearch) return NO;
    return %orig(arg1);
}
- (void)presentSpotlightAnimated:(BOOL)arg1 { // IMP 0x1d0b0 orig 0x748b0
    if (sb_disableTodayViewPullDownSearch) return;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableHomeScreenLongPress,longPressToLock
%group G50_SBIconController
%hook SBIconController
// IMP 0x1d0cc (reconstructed, see analysis/reconstruction/)
- (BOOL)gestureRecognizer:(id)arg1 shouldReceiveTouch:(id)arg2 {
    if (sb_disableHomeScreenLongPress || sb_longPressToLock) {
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
%property (nonatomic, retain) CALayer *shadowLayer; // class_addProperty 0x11728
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
%new - (void)setUpShadow { // IMP 0x1e1c8 ctor 0x117d8
    if (!SBIconShadowThemeResource(self)) return;          // helper 0x3e5e0
    CALayer *shadowLayer = [CALayer layer];
    [self setShadowLayer:shadowLayer];
    SBLayoutIconShadowLayer(self, shadowLayer);            // helper 0x3e850
    if (!SBShouldSkipIconShadow(self, NO))                 // helper 0x3ebf8
        [[self layer] insertSublayer:[self shadowLayer] atIndex:0];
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
    id imageView = [self performSelector:NSSelectorFromString(@"iconImageView")];
    if (!imageView) { SBRemoveDockReflection(self); return; }
    [self setClipsToBounds:NO];
    id gaussianView = gaussian ? SBEnsureDockReflectionView(self, kSBDockReflectionGaussianKey)
                               : objc_getAssociatedObject(self, kSBDockReflectionGaussianKey);
    id ultraView = ultraClear ? SBEnsureDockReflectionView(self, kSBDockReflectionUltraClearKey)
                              : objc_getAssociatedObject(self, kSBDockReflectionUltraClearKey);
    UIImage *image = nil;
    if (![imageView isHidden] && [imageView alpha] >= SBConst_0x5b110 && // __const 0x5b110=0.01
        CGRectGetWidth([imageView bounds]) > 0 && CGRectGetHeight([imageView bounds]) > 0) {
        image = [(UIImageView *)imageView image];
        if (![image isKindOfClass:[UIImage class]]) {
            id contents = [[imageView layer] contents];
            image = [contents isKindOfClass:[UIImage class]] ? (UIImage *)contents : nil;
        }
    }
    UIImage *blurred = (gaussian && image)
        ? [image systemBox_dockReflectionGaussianBlurImage] : nil; // 0xdb50
    SBLayoutDockReflection(gaussianView, self, imageView, blurred,
                           gaussian, sb_dockReflectionGaussianSpacingOffset);   // helper 0x3fd04
    SBLayoutDockReflection(ultraView, self, imageView, image,
                           ultraClear, sb_dockReflectionUltraClearSpacingOffset);
}
%new - (void)_systemBoxBringIconAccessoryToFront { // IMP 0x2cd40 ctor 0x1674c
    if (!sb_showFolderAsFirstIcon) return;
    id accessory = SBValueForIvar(self, "_accessoryView"); // helper 0x3ce44
    if (![accessory isKindOfClass:[UIView class]]) accessory = SBFindIconAccessoryView(self); // 0x4c998
    if (![accessory isKindOfClass:[UIView class]]) return;
    UIView *child = accessory;
    for (UIView *parent = child.superview; parent; parent = child.superview) {
        [parent bringSubviewToFront:child];
        if (parent == self) break;
        child = parent;
    }
}
%new - (void)_systemBoxUpdateHomeIconScale { // IMP 0x2d4b4 ctor 0x16894
    NSString *location = SBIconLocationForIconView(self);  // helper 0x3f1bc
    double scale = sb_homeIconScale;
    if (scale < 0.5 || scale > 2.0) scale = 1.0;
    BOOL isDock = SBIsDockIconView(self) || SBIsFloatingDockLocation(self, location);
    BOOL isFolder = SBIsFolderIconView(self);              // helper 0x4cd0c
    BOOL apply = SBIsRootLocation(location) || SBIsHomeOrFolderLocation(location) ||
                 SBIsFolderLocation(location) || isDock;
    if (isFolder && sb_homeIconScaleIgnoreFolderIcons) apply = NO;
    if (isDock && sb_homeIconScaleIgnoreDockIcons) apply = NO;
    if (!apply) scale = 1.0;
    if (SBIsWidgetIcon([self icon])) scale = 1.0;          // helper 0x3f0f8
    CALayer *layer = [self layer];
    CATransform3D transform = [layer transform];
    if (transform.m11 == scale && transform.m22 == scale) return;
    [layer setTransform:CATransform3DMakeScale(scale, scale, 1.0)];
    // 原实现随后按 bounds 重算 shadowPath/圆角路径,细节未还原(近似)
}
%new - (void)_systemBoxFinalizeFolderIconScaleAfterContextMenu { // IMP 0x2d838 ctor 0x168bc
    if (!SBIsFolderIconView(self)) return;
    [UIView performWithoutAnimation:^{
        SBFinalizeFolderIconScale(self);                   // helper 0x4cec8
    }];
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
        id name = [arg1 performSelector:NSSelectorFromString(@"displayName")]; // selref 0x73630,名待核
        if ([name isKindOfClass:[NSString class]] && [name length] > 0) {
            key = [@"folder_" stringByAppendingString:name];
        }
    }
    if (SBIsOpenProtectionEnabledForKey(key)) {
        SBOpenProtectionHaptic();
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

// segment=SpringBoard gate=disableOpenFolderBackground
%group G55_SBFolderBackgroundView
%hook SBFolderBackgroundView
// IMP 0x1dcc0 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_disableOpenFolderBackground) {
        [self setHidden:YES];
        [self setAlpha:0];
        [self setUserInteractionEnabled:NO];
    }
}
%end
%end

// segment=SpringBoard gate=hideFolderIconBackground
%group G56_SBFolderIconImageView
%hook SBFolderIconImageView
// IMP 0x1dd34 (reconstructed, see analysis/reconstruction/)
- (void)setBackgroundView:(id)arg1 {
    %orig(arg1);
    [self _systemBoxHideFolderIconBackgroundIfNeeded];
}
// IMP 0x1ddb4 (reconstructed, see analysis/reconstruction/)
- (void)_updateCurrentBackgroundStyle {
    %orig;
    [self _systemBoxHideFolderIconBackgroundIfNeeded];
}
// IMP 0x1ddf4 (reconstructed, see analysis/reconstruction/)
- (void)updateImageAnimated:(BOOL)arg1 {
    %orig(arg1);
    [self _systemBoxHideFolderIconBackgroundIfNeeded];
}
// IMP 0x1de34 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    [self _systemBoxHideFolderIconBackgroundIfNeeded];
}
%new - (void)_systemBoxHideFolderIconBackgroundIfNeeded { // IMP 0x1de74 ctor 0x114c8
    if (!sb_hideFolderIconBackground) return;
    id backgroundView = [self respondsToSelector:@selector(backgroundView)]
        ? [self backgroundView] : SBValueForIvar(self, "_backgroundView");
    SBClearFolderIconBackgroundView(backgroundView);       // helper 0x3e3a0
    SBClearFolderIconBackgroundView(SBValueForIvar(self, "_solidColorBackgroundView"));
}
%new - (void)_systemBoxUpdateFirstAppOverlay { // IMP 0x2c8b8 ctor 0x16618,仅 8B 尾调用
    SBUpdateFirstAppOverlay(self, YES); // helper 0x4b364
}
%end
%end

// segment=SpringBoard gate=hideOpenFolderTitle
%group G57_SBFolderView
%hook SBFolderView
// IMP 0x1df14 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    SBHideFolderTitleTextField([self _titleTextField]);
}
// IMP 0x1df80 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBHideFolderTitleTextField([self _titleTextField]);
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

// segment=SpringBoard gate=desktopIconShadow
%group G59_SBIconView
%hook SBIconView
// IMP 0x1e2f0 (reconstructed, see analysis/reconstruction/)
- (id)initWithConfigurationOptions:(id)arg1 listLayoutProvider:(id)arg2 {
    self = %orig(arg1, arg2);
    if ([self respondsToSelector:@selector(setUpShadow)]) {
        [self setUpShadow];
    }
    return self;
}
// IMP 0x1e34c (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    [[self shadowLayer] removeFromSuperlayer];
    if (SBShouldSkipIconShadow(self, NO)) return;
    CALayer *layer = [self layer];
    CALayer *shadowLayer = [self shadowLayer];
    if (layer && shadowLayer) {
        SBLayoutIconShadowLayer(self, shadowLayer);
        [layer insertSublayer:shadowLayer atIndex:0];
    }
}
%end
%end

// segment=SpringBoard gate=desktopIconShadow
%group G60_SBIconListView
%hook SBIconListView
// IMP 0x1e450 (reconstructed, see analysis/reconstruction/)
- (id)makeIconView {
    id result = %orig;
    if (SBIconListShouldApplyShadow(self)) {
        SBApplyIconShadow(result, YES, SBIconShadowScale(self));
    }
    return result;
}
// IMP 0x1e4d0 (reconstructed, see analysis/reconstruction/)
- (void)configureIconView:(id)arg1 forIcon:(id)arg2 {
    %orig(arg1, arg2);
    if (SBIconListShouldApplyShadow(self)) {
        SBApplyIconShadow(arg1, YES, SBIconShadowScale(self));
    }
}
// IMP 0x1e58c (reconstructed, see analysis/reconstruction/)
- (void)didAddIconView:(id)arg1 {
    %orig(arg1);
    if (SBIconListShouldApplyShadow(self)) {
        SBApplyIconShadow(arg1, YES, SBIconShadowScale(self));
    }
}
// IMP 0x1e624 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (SBIconListShouldApplyShadow(self)) {
        SBApplyIconShadowToIconList(self, SBIconShadowScale(self));
    }
}
%end
%end

// segment=SpringBoard gate=desktopIconShadow
%group G61_SBFloatingDockIconListView
%hook SBFloatingDockIconListView
// IMP 0x1e684 (reconstructed, see analysis/reconstruction/)
- (void)configureIconView:(id)arg1 forIcon:(id)arg2 {
    %orig(arg1, arg2);
    SBApplyIconShadow(arg1, YES, SBIconShadowScale(self));
}
// IMP 0x1e734 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBApplyIconShadowToIconList(self, SBIconShadowScale(self));
}
%end
%end

// segment=SpringBoard gate=desktopIconShadow
%group G62_SBFloatingDockSuggestionsViewController
%hook SBFloatingDockSuggestionsViewController
// IMP 0x1e77c (reconstructed, see analysis/reconstruction/)
- (void)configureIconView:(id)arg1 forIcon:(id)arg2 {
    %orig(arg1, arg2);
    SBApplyIconShadow(arg1, YES, 1.0);
}
// IMP 0x1e828 (reconstructed, see analysis/reconstruction/)
- (void)dockViewDidBecomeVisible {
    %orig;
    SEL sel = NSSelectorFromString(@"dockIconListView"); // selref 0x728e8,名待核
    if ([self respondsToSelector:sel]) {
        id obj = [self performSelector:sel];
        if (obj) SBApplyIconShadowToIconList(obj, SBIconShadowScale(obj));
    }
}
%end
%end

// segment=SpringBoard gate=desktopIconShadow
%group G63_SBFloatingDockView
%hook SBFloatingDockView
// IMP 0x1e8cc (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    double scale = SBIconShadowScale(self);
    SBApplyIconShadowToIconList([self userIconListView], scale);
    SBApplyIconShadowToIconList([self recentIconListView], scale);
    SBApplyIconShadow([self accessoryIconView], YES, scale);
}
%end
%end

// segment=SpringBoard gate=desktopIconShadow
%group G64_SBFolderIconZoomAnimator
%hook SBFolderIconZoomAnimator
// IMP 0x1e9a4 (reconstructed, see analysis/reconstruction/)
- (void)_prepareAnimation {
    id target = [self targetIconView];
    SBRefreshIconShadow(target, YES);
    %orig;
    SBRefreshIconShadow(target, YES);
}
// IMP 0x1ea30 (reconstructed, see analysis/reconstruction/)
- (void)_setAnimationFraction:(double)arg1 {
    id target = [self targetIconView];
    SBRefreshIconShadow(target, YES);
    %orig(arg1);
    SBRefreshIconShadow(target, YES);
}
// IMP 0x1eacc (reconstructed, see analysis/reconstruction/)
- (void)_cleanupAnimation {
    id target = [self targetIconView];
    SBRefreshIconShadow(target, YES);
    %orig;
    dispatch_async(dispatch_get_main_queue(), ^{
        SBRefreshIconShadowLayout(target); // helper 0x3f918
    });
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G65_SBIconView
%hook SBIconView
// IMP 0x1f168 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    [self setClipsToBounds:NO];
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
// IMP 0x2b13c (reconstructed, see analysis/reconstruction/)
- (BOOL)_shouldShowLabel {
    BOOL isWidget = SBIsWidgetIcon([self icon]);
    if (sb_hideWidgetLabels && isWidget) return NO;
    if (sb_hideHomeIconLabels && !isWidget) return NO;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G66_SBIconImageView
%hook SBIconImageView
// IMP 0x1f430 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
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
    if ([self icon] != arg1) SBClearDockReflection(oldIconView);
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

// segment=SpringBoard gate=(常驻)
%group G67_MTMaterialView
%hook MTMaterialView
// IMP 0x1f894 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (objc_getAssociatedObject(self, (const void *)0x742d0)) {
        objc_setAssociatedObject(self, (const void *)0x742d0, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    SBXLHandleMaterialView(self, YES);
}
// IMP 0x1f93c (reconstructed, see analysis/reconstruction/)
- (void)didMoveToSuperview {
    %orig;
    if (objc_getAssociatedObject(self, (const void *)0x742d0)) {
        objc_setAssociatedObject(self, (const void *)0x742d0, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    SBXLHandleMaterialView(self, YES);
}
// IMP 0x1f9e4 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBXLHandleMaterialView(self, NO);
}
// IMP 0x1fa28 (reconstructed, see analysis/reconstruction/)
- (void)setHidden:(BOOL)arg1 {
    %orig(arg1 || SBXLMaterialHasGlass(self, kSBXLGlassKey));
}
// IMP 0x1fa88 (reconstructed, see analysis/reconstruction/)
- (void)setFrame:(CGRect)arg1 {
    CGRect oldFrame = [self frame];
    %orig(arg1);
    if (CGRectEqualToRect(oldFrame, [self frame])) return;
    if (SBXLMaterialHasGlass(self, kSBXLGlassKey)) {
        SBXLHandleMaterialView(self, NO);
    } else {
        SBXLHandleMaterialGeometry(self);
    }
}
// IMP 0x1fbbc (reconstructed, see analysis/reconstruction/)
- (void)setBounds:(CGRect)arg1 {
    CGRect oldBounds = [self bounds];
    %orig(arg1);
    if (CGRectEqualToRect(oldBounds, [self bounds])) return;
    if (SBXLMaterialHasGlass(self, kSBXLGlassKey)) {
        SBXLHandleMaterialView(self, NO);
    } else {
        SBXLHandleMaterialGeometry(self);
    }
}
// IMP 0x1fcf0 (reconstructed, see analysis/reconstruction/)
- (void)setCenter:(CGPoint)arg1 {
    CGPoint oldCenter = [self center];
    %orig(arg1);
    if (CGPointEqualToPoint(oldCenter, [self center])) return;
    if (SBXLMaterialHasGlass(self, kSBXLGlassKey)) {
        SBXLHandleMaterialView(self, NO);
    }
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G68_SBIconView
%hook SBIconView
// IMP 0x1fda8 (reconstructed, see analysis/reconstruction/)
- (id)applicationShortcutItems {
    return SBChangeIconShortcutItems(%orig, self);
}
// IMP 0x1fe24 (reconstructed, see analysis/reconstruction/)
- (void)setApplicationShortcutItems:(id)arg1 {
    %orig(SBChangeIconShortcutItems(arg1, self));
}
// IMP 0x1fea8 (reconstructed, see analysis/reconstruction/)
- (BOOL)shouldActivateApplicationShortcutItem:(id)arg1 atIndex:(long)arg2 {
    if (SBHandleChangeIconShortcutItem(arg1, nil, self, YES)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x1ff40 (reconstructed, see analysis/reconstruction/)
+ (void)activateShortcut:(id)arg1 withBundleIdentifier:(id)arg2 forIconView:(id)arg3 {
    if (SBHandleChangeIconShortcutItem(arg1, arg2, arg3, NO)) return;
    %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G69_SBHIconManager
%hook SBHIconManager
// IMP 0x20020 (reconstructed, see analysis/reconstruction/)
- (BOOL)iconView:(id)arg1 shouldActivateApplicationShortcutItem:(id)arg2 atIndex:(long)arg3 {
    if (SBHandleChangeIconShortcutItem(arg2, nil, arg1, YES)) return NO;
    return %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G70_SBIconController
%hook SBIconController
// IMP 0x200e4 (reconstructed, see analysis/reconstruction/)
- (BOOL)iconManager:(id)arg1 shouldActivateApplicationShortcutItem:(id)arg2 atIndex:(long)arg3 forIconView:(id)arg4 {
    if (SBHandleChangeIconShortcutItem(arg2, nil, arg4, YES)) return NO;
    return %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G71_SBSApplicationShortcutItem
%hook SBSApplicationShortcutItem
// IMP 0x201d0 (reconstructed, see analysis/reconstruction/)
- (BOOL)sbh_isSystemShortcut {
    if (SBIsChangeIconShortcutItem(self)) return YES;
    return %orig;
}
// IMP 0x2022c (reconstructed, see analysis/reconstruction/)
- (NSInteger)sbh_shortcutSection {
    if (SBIsChangeIconShortcutItem(self)) return 2;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G72_UIImage
%hook UIImage
// IMP 0x20288 (reconstructed, see analysis/reconstruction/)
+ (id)_applicationIconImageForBundleIdentifier:(id)arg1 format:(long)arg2 scale:(double)arg3 {
    UIImage *custom = SBCustomIconImage(arg1, CGSizeZero);
    if (custom) return custom;
    return %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G73_NCNotificationViewController
%hook NCNotificationViewController
// IMP 0x2036c (reconstructed, see analysis/reconstruction/)
- (void)setNotificationRequest:(id)arg1 {
    %orig(arg1);
    id lookView = SBSafePerformSelector(self, NSSelectorFromString(@"lookView")); // selref 0x71970,名待核
    SBUpdateNotificationCustomIcon(lookView, arg1);
}
// IMP 0x20420 (reconstructed, see analysis/reconstruction/)
- (void)_updateLookView:(id)arg1 withTitleFromProvidedStaticContent:(id)arg2 {
    %orig(arg1, arg2);
    id request = SBSafePerformSelector(self, NSSelectorFromString(@"notificationRequest")); // selref 0x72a10,名待核
    SBUpdateNotificationCustomIcon(arg1, request);
}
// IMP 0x20500 (reconstructed, see analysis/reconstruction/)
- (void)updateContent {
    %orig;
    id lookView = SBSafePerformSelector(self, NSSelectorFromString(@"lookView")); // selref 0x71970,名待核
    id request = SBSafePerformSelector(self, NSSelectorFromString(@"notificationRequest")); // selref 0x72a10,名待核
    SBUpdateNotificationCustomIcon(lookView, request);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G74_NCNotificationRequestContentProvider
%hook NCNotificationRequestContentProvider
// IMP 0x205b8 (reconstructed, see analysis/reconstruction/)
- (id)communicationAvatar {
    id result = %orig;
    SBMarkCommunicationAvatarCustom(result);
    return result;
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G75_NCNotificationRequestCoalescingContentProvider
%hook NCNotificationRequestCoalescingContentProvider
// IMP 0x20618 (reconstructed, see analysis/reconstruction/)
- (id)communicationAvatar {
    id result = %orig;
    SBMarkCommunicationAvatarCustom(result);
    return result;
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G76_NCAvatarView
%hook NCAvatarView
// IMP 0x20678 (reconstructed, see analysis/reconstruction/)
- (id)initWithNotificationRequest:(id)arg1 {
    self = %orig(arg1);
    SBMarkCommunicationAvatarCustom(self);
    return self;
}
// IMP 0x206c0 (reconstructed, see analysis/reconstruction/)
- (id)initWithNotificationRequest:(id)arg1 compatibleWithInitialTraitCollection:(id)arg2 {
    self = %orig(arg1, arg2);
    SBMarkCommunicationAvatarCustom(self);
    return self;
}
// IMP 0x20708 (reconstructed, see analysis/reconstruction/)
- (id)initWithNotificationRequest:(id)arg1 pointSize:(double)arg2 compatibleWithInitialTraitCollection:(id)arg3 {
    self = %orig(arg1, arg2, arg3);
    SBMarkCommunicationAvatarCustom(self);
    return self;
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G77_NCBadgedIconView
%hook NCBadgedIconView
// IMP 0x20750 (reconstructed, see analysis/reconstruction/)
- (id)initWithIconView:(id)arg1 {
    self = %orig(arg1);
    SBApplyCustomIconToBadgedIconView(self);
    SBApplyCustomIconToBadgeViews(self);
    return self;
}
// IMP 0x207a0 (reconstructed, see analysis/reconstruction/)
- (id)initWithIconView:(id)arg1 andIntegerIndicatorBadgeWithCount:(long)arg2 {
    self = %orig(arg1, arg2);
    SBApplyCustomIconToBadgedIconView(self);
    SBApplyCustomIconToBadgeViews(self);
    return self;
}
// IMP 0x207f0 (reconstructed, see analysis/reconstruction/)
- (void)setIconView:(id)arg1 {
    %orig(arg1);
    SBApplyCustomIconToBadgedIconView(self);
    SBApplyCustomIconToBadgeViews(self);
}
// IMP 0x20878 (reconstructed, see analysis/reconstruction/)
- (void)setBadgeViews:(id)arg1 {
    %orig(arg1);
    SBApplyCustomIconToBadgeViews(self);
}
// IMP 0x208f8 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBApplyCustomIconToBadgedIconView(self);
    SBApplyCustomIconToBadgeViews(self);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G78_NCImageBrandingBadge
%hook NCImageBrandingBadge
// IMP 0x20940 (reconstructed, see analysis/reconstruction/)
- (id)initWithImage:(id)arg1 {
    UIImage *custom = SBBrandingBadgeCustomImage(self, arg1);
    self = %orig(custom ?: arg1);
    return self;
}
// IMP 0x20a08 (reconstructed, see analysis/reconstruction/)
- (void)setBadgedIconView:(id)arg1 {
    %orig(arg1);
    SEL imageSel = NSSelectorFromString(@"image"); // selref 0x724a0,名待核
    id current = [self respondsToSelector:imageSel] ? [self performSelector:imageSel] : nil;
    UIImage *custom = SBBrandingBadgeCustomImage(self, current);
    if (custom) {
        sb_brandingBadgeSettingImage = YES;
        SEL setSel = NSSelectorFromString(@"setImage:"); // selref 0x73078,名待核
        ((void (*)(id, SEL, id))objc_msgSend)(self, setSel, custom);
        sb_brandingBadgeSettingImage = NO;
    }
}
// IMP 0x20afc (reconstructed, see analysis/reconstruction/)
- (void)setImage:(id)arg1 {
    if (!sb_brandingBadgeSettingImage) {
        UIImage *custom = SBBrandingBadgeCustomImage(self, arg1);
        if (custom) arg1 = custom;
    }
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G79_NCNotificationShortLookView
%hook NCNotificationShortLookView
// IMP 0x20bc8 (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    id custom = SBSubordinateCustomIcon(self, arg1);
    %orig(custom ?: arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G80_NCNotificationLongLookView
%hook NCNotificationLongLookView
// IMP 0x20c74 (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    id custom = SBSubordinateCustomIcon(self, arg1);
    %orig(custom ?: arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G81_NCExpandedPlatterView
%hook NCExpandedPlatterView
// IMP 0x20d20 (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    id custom = SBSubordinateCustomIcon(self, arg1);
    %orig(custom ?: arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G82_NCNotificationContentView
%hook NCNotificationContentView
// IMP 0x20dcc (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    id custom = SBSubordinateCustomIcon(self, arg1);
    %orig(custom ?: arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G83_NCNotificationSeamlessContentView
%hook NCNotificationSeamlessContentView
// IMP 0x20e78 (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    id custom = SBSubordinateCustomIcon(self, arg1);
    %orig(custom ?: arg1);
}
// IMP 0x20f24 (reconstructed, see analysis/reconstruction/)
- (void)_configureBadgeIconViewIfNecessary {
    %orig;
    id badgedIconView = SBValueForIvar(self, "_badgedIconView");
    SBApplyCustomIconToBadgedIconView(badgedIconView);
    SBApplyCustomIconToBadgeViews(badgedIconView);
}
// IMP 0x20fa0 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    id badgedIconView = SBValueForIvar(self, "_badgedIconView");
    SBApplyCustomIconToBadgedIconView(badgedIconView);
    SBApplyCustomIconToBadgeViews(badgedIconView);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G84_NCNotificationRichContentView
%hook NCNotificationRichContentView
// IMP 0x2101c (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    UIImage *custom = SBXCustomSubordinateIcon_43978(self, arg1);
    %orig(custom ?: arg1);
}
// IMP 0x210c8 (reconstructed, see analysis/reconstruction/)
- (void)_configureBadgeIconViewIfNecessary {
    %orig;
    id badgedIconView = SBXIvarValue_3ce44(self, "_badgedIconView");
    SBXApplyCustomBadgeIcon_42c84(badgedIconView);
    SBXFixBrandingBadge_42f78(badgedIconView);
}
// IMP 0x21144 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    id badgedIconView = SBXIvarValue_3ce44(self, "_badgedIconView");
    SBXApplyCustomBadgeIcon_42c84(badgedIconView);
    SBXFixBrandingBadge_42f78(badgedIconView);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G85_NCDigestMosaicFeaturedNotificationContentView
%hook NCDigestMosaicFeaturedNotificationContentView
// IMP 0x211c0 (reconstructed, see analysis/reconstruction/)
- (void)setSectionIdentifier:(NSString *)arg1 {
    %orig(arg1);
    if ([arg1 length])
        objc_setAssociatedObject(self, kSBXSectionIdentifierKey_742e8, arg1, OBJC_ASSOCIATION_COPY_NONATOMIC);
}
// IMP 0x2125c (reconstructed, see analysis/reconstruction/)
- (void)setSubordinateIcon:(id)arg1 {
    UIImage *custom = SBXCustomSubordinateIcon_43978(self, arg1);
    %orig(custom ?: arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G86_NCFullScreenStagingBannerView
%hook NCFullScreenStagingBannerView
// IMP 0x21308 (reconstructed, see analysis/reconstruction/)
- (void)_setSubordinateIcon:(id)arg1 {
    UIImage *custom = SBXCustomSubordinateIcon_43978(self, arg1);
    %orig(custom ?: arg1);
}
// IMP 0x213b4 (reconstructed, see analysis/reconstruction/)
- (void)_configureBadgedIconViewIfNecessary {
    %orig;
    id badgedIconView = SBXIvarValue_3ce44(self, "_badgedIconView");
    SBXApplyCustomBadgeIcon_42c84(badgedIconView);
    SBXFixBrandingBadge_42f78(badgedIconView);
}
// IMP 0x21430 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    id badgedIconView = SBXIvarValue_3ce44(self, "_badgedIconView");
    SBXApplyCustomBadgeIcon_42c84(badgedIconView);
    SBXFixBrandingBadge_42f78(badgedIconView);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G87_SBFluidSwitcherSpaceTitleItem
%hook SBFluidSwitcherSpaceTitleItem
// IMP 0x214ac (reconstructed, see analysis/reconstruction/)
- (id)initWithDisplayItem:(id)arg1 {
    id result = %orig(arg1);
    SBXApplyCustomTitleIcon_43a48(result);
    return result;
}
// IMP 0x214f4 (reconstructed, see analysis/reconstruction/)
- (void)setImage:(UIImage *)arg1 {
    NSString *bundleId = SBXSafeMsgSend_327e0(self, @selector(bundleIdentifier)); // selref 0x72100，名近似
    UIImage *custom = SBXCustomIconForBundle_43b2c(bundleId, [arg1 size]);
    %orig(custom ?: arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G88_SBFluidSwitcherSpaceTitleItemController
%hook SBFluidSwitcherSpaceTitleItemController
// IMP 0x215dc (reconstructed, see analysis/reconstruction/)
- (id)_computeHeaderItems {
    id items = %orig;
    for (id item in items) SBXApplyCustomTitleIcon_43a48(item);
    return items;
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G89_SBApplicationBlurContentView
%hook SBApplicationBlurContentView
// IMP 0x21714 (reconstructed, see analysis/reconstruction/)
- (id)initWithFrame:(CGRect)arg1 bundleIdentifier:(id)arg2 icon:(id)arg3 targetViewToBlur:(id)arg4 initialIconScale:(double)arg5 {
    id result = %orig(arg1, arg2, arg3, arg4, arg5);
    if ([arg2 length])
        objc_setAssociatedObject(result, kSBXBundleIdentifierKey_742f8, arg2, OBJC_ASSOCIATION_COPY_NONATOMIC);
    SBXApplyBlurCustomIcon_43cf4(result);
    return result;
}
// IMP 0x2181c (reconstructed, see analysis/reconstruction/)
- (id)initWithFrame:(CGRect)arg1 bundleIdentifier:(id)arg2 targetViewToBlur:(id)arg3 {
    id result = %orig(arg1, arg2, arg3);
    if ([arg2 length])
        objc_setAssociatedObject(result, kSBXBundleIdentifierKey_742f8, arg2, OBJC_ASSOCIATION_COPY_NONATOMIC);
    SBXApplyBlurCustomIcon_43cf4(result);
    return result;
}
// IMP 0x21904 (reconstructed, see analysis/reconstruction/)
- (id)initWithFrame:(CGRect)arg1 bundleIdentifier:(id)arg2 targetViewToBlur:(id)arg3 initialIconScale:(double)arg4 {
    id result = %orig(arg1, arg2, arg3, arg4);
    if ([arg2 length])
        objc_setAssociatedObject(result, kSBXBundleIdentifierKey_742f8, arg2, OBJC_ASSOCIATION_COPY_NONATOMIC);
    SBXApplyBlurCustomIcon_43cf4(result);
    return result;
}
// IMP 0x219fc (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBXApplyBlurCustomIcon_43cf4(self);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G90_SBIcon
%hook SBIcon
// IMP 0x21a3c (reconstructed, see analysis/reconstruction/)
- (UIImage *)iconImageWithInfo:(SBIconImageInfo)arg1 {
    UIImage *custom = SBXCustomIconImage_43ecc(self, arg1);
    return custom ?: %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G91_SBLeafIcon
%hook SBLeafIcon
// IMP 0x21af4 (reconstructed, see analysis/reconstruction/)
- (UIImage *)generateIconImageWithInfo:(SBIconImageInfo)arg1 {
    UIImage *custom = SBXCustomIconImage_43ecc(self, arg1);
    return custom ?: %orig(arg1);
}
// IMP 0x21bac (reconstructed, see analysis/reconstruction/)
- (UIImage *)unmaskedIconImageWithInfo:(SBIconImageInfo)arg1 {
    UIImage *custom = SBXCustomUnmaskedIconImage_44038(self, arg1);
    return custom ?: %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G92_SBHClockApplicationIconImageView
%hook SBHClockApplicationIconImageView
// IMP 0x21c64 (reconstructed, see analysis/reconstruction/)
- (void)setIcon:(id)arg1 location:(NSString *)arg2 animated:(BOOL)arg3 {
    %orig(arg1, arg2, arg3);
    SBXRegisterClockIcon_36094(arg1);
    SBXHideClockHandsIfCustom_442ac(self);
}
// IMP 0x21d20 (reconstructed, see analysis/reconstruction/)
- (UIImage *)contentsImage {
    id icon = SBXIconOfImageView_35930(self);
    UIImage *custom = SBXCustomIconImage_43ecc(icon, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig;
}
// IMP 0x21de0 (reconstructed, see analysis/reconstruction/)
- (UIImage *)squareContentsImage {
    id icon = SBXIconOfImageView_35930(self);
    UIImage *custom = SBXCustomUnmaskedIconImage_44038(icon, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig;
}
// IMP 0x21ea0 (reconstructed, see analysis/reconstruction/)
- (void)updateUnanimated {
    %orig;
    SBXHideClockHandsIfCustom_442ac(self);
}
// IMP 0x21ee0 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    SBXHideClockHandsIfCustom_442ac(self);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G93_SBHCalendarApplicationIcon
%hook SBHCalendarApplicationIcon
// IMP 0x21f20 (reconstructed, see analysis/reconstruction/)
- (UIImage *)generateIconImageWithInfo:(SBIconImageInfo)arg1 {
    UIImage *custom = SBXCustomIconImage_43ecc(self, arg1);
    return custom ?: %orig(arg1);
}
// IMP 0x21fd8 (reconstructed, see analysis/reconstruction/)
- (UIImage *)unmaskedIconImageWithInfo:(SBIconImageInfo)arg1 {
    UIImage *custom = SBXCustomUnmaskedIconImage_44038(self, arg1);
    return custom ?: %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G94_SBUIController
%hook SBUIController
// IMP 0x1b538 (reconstructed, see analysis/reconstruction/)
- (void)ACPowerChanged {
    sbx_chargingWakeDepth++;
    @try { %orig; } @finally { sbx_chargingWakeDepth--; }
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G95_SBBacklightController
%hook SBBacklightController
// IMP 0x1b5c0 (reconstructed, see analysis/reconstruction/)
- (void)turnOnScreenFullyWithBacklightSource:(id)arg1 {
    if (sb_disableLockScreenChargingWake && sbx_chargingWakeDepth != 0) return;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G96_SBHIconImageCache
%hook SBHIconImageCache
// IMP 0x22090 (reconstructed, see analysis/reconstruction/)
- (id)initWithName:(NSString *)arg1 iconImageInfo:(SBIconImageInfo)arg2 {
    id result = %orig(arg1, arg2);
    if (result) [sbx_iconImageCaches_74510 addObject:result];
    return result;
}
// IMP 0x220e8 (reconstructed, see analysis/reconstruction/)
- (id)imageForIcon:(id)arg1 {
    UIImage *custom = SBXCustomImageForIcon_44478(arg1, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig(arg1);
}
// IMP 0x221ac (reconstructed, see analysis/reconstruction/)
- (id)imageForIcon:(id)arg1 options:(long)arg2 {
    UIImage *custom = SBXCustomImageForIcon_44478(arg1, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig(arg1, arg2);
}
// IMP 0x22280 (reconstructed, see analysis/reconstruction/)
- (id)realImageForIcon:(id)arg1 {
    UIImage *custom = SBXCustomImageForIcon_44478(arg1, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig(arg1);
}
// IMP 0x22344 (reconstructed, see analysis/reconstruction/)
- (id)realImageForIcon:(id)arg1 options:(long)arg2 {
    UIImage *custom = SBXCustomImageForIcon_44478(arg1, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig(arg1, arg2);
}
// IMP 0x22418 (reconstructed, see analysis/reconstruction/)
- (id)unmaskedImageForIcon:(id)arg1 {
    UIImage *custom = SBXCustomUnmaskedImageForIcon_358c4(arg1);
    return custom ?: %orig(arg1);
}
// IMP 0x224d0 (reconstructed, see analysis/reconstruction/)
- (id)unmaskedImageForIcon:(id)arg1 options:(long)arg2 {
    UIImage *custom = SBXCustomUnmaskedImageForIcon_358c4(arg1);
    return custom ?: %orig(arg1, arg2);
}
// IMP 0x22598 (reconstructed, see analysis/reconstruction/)
- (id)sb_iconImageForIcon:(id)arg1 {
    UIImage *custom = SBXCustomImageForIcon_44478(arg1, SBXIconImageInfoOf_35ab0(self));
    return custom ?: %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G97_SBFolderIconImageCache
%hook SBFolderIconImageCache
// IMP 0x2265c (reconstructed, see analysis/reconstruction/)
+ (UIImage *)gridCellImageOfSize:(CGSize)arg1 forIcon:(id)arg2 iconImageInfo:(SBIconImageInfo)arg3 {
    UIImage *custom = SBXFolderGridCellCustomImage_44514(self, arg1, arg2);
    return custom ?: %orig(arg1, arg2, arg3);
}
// IMP 0x2276c (reconstructed, see analysis/reconstruction/)
- (id)init {
    id result = %orig();
    if (result) [sbx_folderIconImageCaches_74518 addObject:result];
    return result;
}
// IMP 0x227c4 (reconstructed, see analysis/reconstruction/)
- (id)initWithListLayout:(id)arg1 {
    id result = %orig(arg1);
    if (result) [sbx_folderIconImageCaches_74518 addObject:result];
    return result;
}
// IMP 0x2281c (reconstructed, see analysis/reconstruction/)
- (id)initWithListLayout:(id)arg1 sharedCache:(id)arg2 {
    id result = %orig(arg1, arg2);
    if (result) [sbx_folderIconImageCaches_74518 addObject:result];
    return result;
}
// IMP 0x22874 (reconstructed, see analysis/reconstruction/)
- (UIImage *)gridCellImageOfSize:(CGSize)arg1 forIcon:(id)arg2 iconImageInfo:(SBIconImageInfo)arg3 {
    UIImage *custom = SBXFolderGridCellCustomImage_44514(object_getClass(self), arg1, arg2);
    return custom ?: %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G98_SBFolderIconImageSharedCache
%hook SBFolderIconImageSharedCache
// IMP 0x22988 (reconstructed, see analysis/reconstruction/)
- (UIImage *)gridCellImageOfSize:(CGSize)arg1 forIcon:(id)arg2 iconImageInfo:(SBIconImageInfo)arg3 {
    UIImage *custom = SBXFolderGridCellCustomImage_44514(object_getClass(self), arg1, arg2);
    return custom ?: %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=batchChangeDesktopIcons,irregularChangeDesktopIcons
%group G99_SBIconImageView
%hook SBIconImageView
// IMP 0x22a9c (reconstructed, see analysis/reconstruction/)
- (void)setIcon:(id)arg1 {
    SBXClearCustomIconOverlay_44628(self);
    %orig(arg1);
    SBXApplyCustomIconOverlay_33cbc(self);
}
// IMP 0x22b24 (reconstructed, see analysis/reconstruction/)
- (void)prepareForReuse {
    SBXClearCustomIconOverlay_44628(self);
    %orig;
}
// IMP 0x22b6c (reconstructed, see analysis/reconstruction/)
- (void)ACPowerChanged { // selector 名存疑，见依据
    %orig;
    SBXApplyCustomIconOverlay_33cbc(self);
}
// IMP 0x22bac (reconstructed, see analysis/reconstruction/)
- (void)updateImageAnimated:(BOOL)arg1 {
    %orig(arg1);
    SBXApplyCustomIconOverlay_33cbc(self);
}
// IMP 0x22bec (reconstructed, see analysis/reconstruction/)
- (void)turnOnScreenFullyWithBacklightSource:(UIImage *)arg1 { // selector 名存疑，见依据
    BOOL replaced = NO;
    if (!sbx_customIconSuppressed_757a0) {
        UIImage *custom = SBXCustomContentsImage_35158(self);
        if (custom) { arg1 = custom; replaced = YES; }
    }
    %orig(arg1);
    if (!replaced) {
        id icon = SBXIconOfImageView_35930(self);
        if (!SBXCustomUnmaskedImageForIcon_358c4(icon)) return;
    }
    SBXApplyIconCornerRadius_35310(self);
    if (replaced) SBXSyncIconViewVisibility_354b0(self);
}
%end
%end

// segment=SpringBoard gate=desktopBadgeCustom
%group G100_SBIconView
%hook SBIconView
// IMP 0x22d20 (reconstructed, see analysis/reconstruction/)
- (NSArray *)applicationShortcutItems {
    return SBXShortcutItemsWithBadgeEntry_446a8(%orig, self);
}
// IMP 0x22d9c (reconstructed, see analysis/reconstruction/)
- (void)setApplicationShortcutItems:(NSArray *)arg1 {
    %orig(SBXShortcutItemsWithBadgeEntry_446a8(arg1, self));
}
// IMP 0x22e20 (reconstructed, see analysis/reconstruction/)
+ (void)activateShortcut:(id)arg1 withBundleIdentifier:(NSString *)arg2 forIconView:(id)arg3 {
    if (!SBXIsChangeDesktopBadgeShortcut_449fc(arg1)) {
        %orig(arg1, arg2, arg3);
        return;
    }
    NSString *bundleId = arg2;
    if (![bundleId length]) {
        id value = [arg1 userInfo][@"bundleIdentifier"];
        bundleId = [value isKindOfClass:[NSString class]] ? value : [arg1 bundleIdentifierToLaunch];
    }
    if (![bundleId length]) bundleId = SBXBundleIdForIconView_44a88(arg3);
    SBXPresentChangeBadgeUI_44b68(bundleId, arg3);
}
%end
%end

// segment=SpringBoard gate=desktopBadgeCustom
%group G101_SBSApplicationShortcutItem
%hook SBSApplicationShortcutItem
// IMP 0x2302c (reconstructed, see analysis/reconstruction/)
- (BOOL)sbh_isSystemShortcut {
    if (SBXIsChangeDesktopBadgeShortcut_449fc(self)) return YES;
    return %orig;
}
// IMP 0x23088 (reconstructed, see analysis/reconstruction/)
- (NSInteger)sbh_shortcutSection {
    if (SBXIsChangeDesktopBadgeShortcut_449fc(self)) return 2;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G102_SBIconLabelImageParametersBuilder
%hook SBIconLabelImageParametersBuilder
// IMP 0x230e4 (reconstructed, see analysis/reconstruction/)
- (id)buildParameters {
    return SBXLabelParametersWithCustomColor_45808(%orig);
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G103_SBIconLabelViewFactory
%hook SBIconLabelViewFactory
// IMP 0x23158 (reconstructed, see analysis/reconstruction/)
+ (id)iconLabelViewWithSettings:(id)arg1 imageParameters:(id)arg2 forIconView:(id)arg3 {
    return %orig(arg1, SBXLabelParametersWithCustomColor_45808(arg2), arg3);
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G104_SBIconLabelViewDefaultFactory
%hook SBIconLabelViewDefaultFactory
// IMP 0x23244 (reconstructed, see analysis/reconstruction/)
- (BOOL)canUseIconSimpleLabelViewToDisplayLabelWithSettings:(id)arg1 imageParameters:(id)arg2 forIconView:(id)arg3 {
    if (sb_desktopTextCustom) return YES;
    return %orig(arg1, arg2, arg3);
}
// IMP 0x2331c (reconstructed, see analysis/reconstruction/)
- (id)iconLabelViewWithSettings:(id)arg1 imageParameters:(id)arg2 forIconView:(id)arg3 {
    return %orig(arg1, SBXLabelParametersWithCustomColor_45808(arg2), arg3);
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G105_SBIconLabelImage
%hook SBIconLabelImage
+ (double)legibilityStrengthForLegibilityStyle:(id)arg1 { // IMP 0x23408 orig 0x74da0
    if (sb_desktopTextCustom) return 0.0;
    return %orig(arg1);
}
// IMP 0x23428 (reconstructed, see analysis/reconstruction/)
+ (BOOL)needsLegibilityImageForParameters:(id)arg1 {
    if (sb_desktopTextCustom) return NO;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G106_SBIconLegibilityLabelView
%hook SBIconLegibilityLabelView
// IMP 0x234b0 (reconstructed, see analysis/reconstruction/)
- (void)updateIconLabelWithSettings:(id)arg1 imageParameters:(id)arg2 {
    %orig(arg1, SBXLabelParametersWithCustomColor_45808(arg2));
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G107_SBIconSimpleLabelView
%hook SBIconSimpleLabelView
// IMP 0x23564 (reconstructed, see analysis/reconstruction/)
- (void)updateIconLabelWithSettings:(id)arg1 imageParameters:(id)arg2 {
    %orig(arg1, SBXLabelParametersWithCustomColor_45808(arg2));
}
%end
%end

// segment=SpringBoard gate=desktopTextCustom
%group G108_SBIconSuggestionLabelView
%hook SBIconSuggestionLabelView
// IMP 0x23618 (reconstructed, see analysis/reconstruction/)
- (void)updateIconLabelWithSettings:(id)arg1 imageParameters:(id)arg2 {
    %orig(arg1, SBXLabelParametersWithCustomColor_45808(arg2));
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
%group G110_SBSearchGesture
%hook SBSearchGesture
// IMP 0x23964 (reconstructed, see analysis/reconstruction/)
- (void)revealAnimated:(BOOL)arg1 {
    if ((sb_homePullDownControlCenter || sb_homePullDownNotificationCenter) && !sb_disableHomePullDownSearch) {
        [self resetAnimated:NO];
        return;
    }
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G111_SBRootFolderView
%hook SBRootFolderView
// IMP 0x239a0 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    SBXInstallHomePullDownCCGesture_45bec(self);
    SBXInstallHomePullUpNCGesture_45d34(self);
    SBXInstallHomePullUpCCGesture_45e7c(self);
    SBXInstallHomePullDownNCGesture_45fc4(self);
    SBXInstallHomeHalfPullGesture_4610c(self);
}
// IMP 0x23a00 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToSuperview {
    %orig;
    SBXInstallHomePullDownCCGesture_45bec(self);
    SBXInstallHomePullUpNCGesture_45d34(self);
    SBXInstallHomePullUpCCGesture_45e7c(self);
    SBXInstallHomePullDownNCGesture_45fc4(self);
    SBXInstallHomeHalfPullGesture_4610c(self);
}
%end
%end

// segment=SpringBoard gate=transparentDock
%group G112_SBDockView
%hook SBDockView
// IMP 0x23a60 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_transparentDock) SBXHideView_3e4c4([self backgroundView]);
}
// IMP 0x23ae4 (reconstructed, see analysis/reconstruction/)
- (void)setBackgroundAlpha:(double)arg1 {
    %orig(sb_transparentDock ? 0 : arg1);
}
// IMP 0x23b04 (reconstructed, see analysis/reconstruction/)
- (void)traitCollectionDidChange:(id)arg1 {
    %orig(arg1);
    if (sb_transparentDock) {
        SBXHideView_3e4c4([self backgroundView]);
        [self setNeedsLayout];
    }
}
// IMP 0x23bc0 (reconstructed, see analysis/reconstruction/)
- (void)_backgroundContrastDidChange:(id)arg1 {
    %orig(arg1);
    if (sb_transparentDock) {
        SBXHideView_3e4c4([self backgroundView]);
        [self setNeedsLayout];
    }
}
%end
%end

// segment=SpringBoard gate=transparentDock
%group G113_SBFloatingDockPlatterView
%hook SBFloatingDockPlatterView
// IMP 0x23c7c (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_transparentDock) {
        SBXHideView_3e4c4([self backgroundView]);
        SBXHideView_3e4c4([self shadowView]);
    }
}
// IMP 0x23d24 (reconstructed, see analysis/reconstruction/)
- (void)_dynamicUserInterfaceTraitDidChange {
    %orig;
    if (sb_transparentDock) {
        SBXHideView_3e4c4([self backgroundView]);
        SBXHideView_3e4c4([self shadowView]);
        [self setNeedsLayout];
    }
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
    if (sb_fiveIconDock && rows == 1) return 5;
    return orig;
}
%end
%end

// segment=SpringBoard gate=disableFlashlight
%group G115_CSQuickActionsViewController
%hook CSQuickActionsViewController
- (BOOL)hasFlashlight { // IMP 0x23ea4 orig 0x74e40
    if (sb_disableFlashlight) return NO;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=disableCamera
%group G116_CSQuickActionsViewController
%hook CSQuickActionsViewController
- (BOOL)hasCamera { // IMP 0x23ec4 orig 0x74e50
    if (sb_disableCamera) return NO;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G117_SpringBoard
%hook SpringBoard
// IMP 0x23ee4 (reconstructed, see analysis/reconstruction/)
- (void)applicationDidFinishLaunching:(id)arg1 {
    if (sb_changeDesktopIcons) SBXPrepareCustomIconsDirs_1a6fc();
    %orig(arg1);
    sbx_springBoardLaunched_75862 = YES;
    if (sb_doubleTapToLock) SBXInstallDoubleTapLock_37294();
    if (sb_longPressToLock) SBXInstallLongPressLock_37828();
    if (sb_killBackgroundLongPress) SBXInstallKillBackground_378a4();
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
        for (id entry in [arg1 valueForKey:@"_targets"]) {
            if ([[entry target] isKindOfClass:objc_getClass("CSCoverSheetViewController")]) return;
        }
    }
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=disableLockScreenTodayView
%group G119_SBMainDisplayPolicyAggregator
%hook SBMainDisplayPolicyAggregator
- (BOOL)_allowsCapabilityLockScreenTodayViewWithExplanation:(id)arg1 { // IMP 0x241dc orig 0x74e78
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
        SBXHideView_3e4c4([self controlCenterGrabberView]);
        SBXHideView_3e4c4([self controlCenterGrabberContainerView]);
        SBXHideView_3e4c4([self controlCenterGlyphContainerView]);
        SBXHideView_3e4c4([self controlCenterTutorsContainerView]);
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

// segment=SpringBoard gate=hideHomeBar
%group G123_SBHomeGrabberView
%hook SBHomeGrabberView
// IMP 0x2448c (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    UIView *pill = SBXIvarValue_3ce44(self, "_pillView");
    if (![pill isKindOfClass:[UIView class]]) return;
    if (sb_hideHomeBar) {
        [pill setHidden:YES];
        [pill setAlpha:0];
        objc_setAssociatedObject(pill, kSBXHomeBarHiddenKey_758f0, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if ([objc_getAssociatedObject(pill, kSBXHomeBarHiddenKey_758f0) boolValue]) {
        [pill setHidden:NO];
        [pill setAlpha:1.0];
        objc_setAssociatedObject(pill, kSBXHomeBarHiddenKey_758f0, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
// IMP 0x24664 (reconstructed, see analysis/reconstruction/)
- (id)_newPillView {
    id pill = %orig;
    if (sb_hideHomeBar && [pill isKindOfClass:[UIView class]]) {
        [pill setHidden:YES];
        [pill setAlpha:0];
        objc_setAssociatedObject(pill, kSBXHomeBarHiddenKey_758f0, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return pill;
}
%end
%end

// segment=SpringBoard gate=hideHomeBar
%group G124_CSHomeAffordanceView
%hook CSHomeAffordanceView
// IMP 0x2471c (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_hideHomeBar) {
        SBXHideView_3e4c4([self dynamicHomeAffordance]);
        SBXHideView_3e4c4([self staticHomeAffordance]);
        SBXHideView_3e4c4([self alwaysOnHomeAffordance]);
    }
    [self setHidden:sb_hideHomeBar];
    [self setAlpha:sb_hideHomeBar ? 0 : 1.0];
}
// IMP 0x24814 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (sb_hideHomeBar) {
        SBXHideView_3e4c4([self dynamicHomeAffordance]);
        SBXHideView_3e4c4([self staticHomeAffordance]);
        SBXHideView_3e4c4([self alwaysOnHomeAffordance]);
    }
    [self setHidden:sb_hideHomeBar];
    [self setAlpha:sb_hideHomeBar ? 0 : 1.0];
}
// IMP 0x2490c (reconstructed, see analysis/reconstruction/)
- (BOOL)pointInside:(CGPoint)arg1 withEvent:(id)arg2 {
    if (sb_hideHomeBar) return NO;
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=autoDismissFaceID
%group G125_SBDashBoardLockScreenEnvironment
%hook SBDashBoardLockScreenEnvironment
// IMP 0x249ac (reconstructed, see analysis/reconstruction/)
- (BOOL)biometricUnlockBehavior:(id)arg1 requestsUnlock:(BOOL)arg2 withFeedback:(id)arg3 {
    BOOL result = %orig(arg1, arg2, arg3);
    if (result && sb_autoDismissFaceID && !sbx_autoDismissScheduled1_758f1) {
        sbx_autoDismissScheduled1_758f1 = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), SBXAutoDismissBlock_68d70);
    }
    return result;
}
%end
%end

// segment=SpringBoard gate=autoDismissFaceID
%group G126_SBUIBiometricResource
%hook SBUIBiometricResource
// IMP 0x24a28 (reconstructed, see analysis/reconstruction/)
- (void)biometricKitInterface:(id)arg1 handleEvent:(NSInteger)arg2 {
    %orig(arg1, arg2);
    if (arg2 != 10 || !sb_autoDismissFaceID || sbx_autoDismissScheduled2_758f2) return;
    if ([self respondsToSelector:@selector(hasPearlSupport)] && ![self hasPearlSupport]) return;
    sbx_autoDismissScheduled2_758f2 = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        SBXAutoDismissBlockInvoke_46478(self); // block 本体近似
    });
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
%new - (void)sb_switcherClearButtonTapped:(id)arg1 { // IMP 0x2634c ctor 0x146b0
    sbx_clearButtonTapped_75858 = YES;                 // 0x75858
    SBXSetClearButtonVisible_37ccc(NO);                // helper 0x37ccc
    if ([arg1 isKindOfClass:[UIView class]]) {
        [(UIView *)arg1 setTransform:CGAffineTransformMakeScale(SBXConst_5b188, SBXConst_5b188)]; // 0.94
        [UIView animateWithDuration:SBXConst_5b178 animations:^{ // 0.18
            [(UIView *)arg1 setTransform:CGAffineTransformIdentity]; // block invoke 0x471e0 本体
        }];
    }
    NSArray *killed = SBXKillBackgroundApps_2f990(sb_switcherClearButtonPreserveNowPlaying,
                                                  sb_switcherClearButtonWhitelist);
    AudioServicesPlaySystemSound([killed count] == 0 ? 0x5f1 : 0x5ef);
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

// segment=SpringBoard gate=magicInteractionAnimation
%group G129_SBFluidSwitcherAnimationSettings
%hook SBFluidSwitcherAnimationSettings
// IMP 0x24c28 (reconstructed, see analysis/reconstruction/)
- (void)setHomeScreenScaleInApplication:(double)arg1 {
    %orig(sb_magicInteractionAnimation ? SBXConst_5b150 : arg1);
}
// IMP 0x24c4c (reconstructed, see analysis/reconstruction/)
- (void)setHomeScreenScaleInSwitcher:(double)arg1 {
    %orig(sb_magicInteractionAnimation ? SBXConst_5b150 : arg1);
}
%end
%end

// segment=SpringBoard gate=disconnectWiFiBT
%group G130_BluetoothManager
%hook BluetoothManager
// IMP 0x24c70 (reconstructed, see analysis/reconstruction/)
- (void)bluetoothStateActionWithCompletion:(id)arg1 {
    if (!sb_disconnectWiFiBT) { %orig(arg1); return; }
    int state = [[self valueForKey:@"_state"] intValue];
    if (state == 3) [self setValue:@5 forKey:@"_state"]; // 值近似
    %orig(arg1);
    if (state == 3) {
        [self setValue:@3 forKey:@"_state"]; // 值近似
        [self setPowered:NO];
        [self postNotification:@"BluetoothStateChangedNotification"];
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

// segment=SpringBoard gate=lowPowerOnLock
%group G132_SBLockScreenManager
%hook SBLockScreenManager
// IMP 0x24f58 (reconstructed, see analysis/reconstruction/)
- (void)_setUILocked:(BOOL)arg1 {
    %orig(arg1);
    SBXApplyLowPowerOnLock_367b0(arg1);
}
// IMP 0x24f98 (reconstructed, see analysis/reconstruction/)
- (void)_reallySetUILocked:(BOOL)arg1 {
    %orig(arg1);
    SBXApplyLowPowerOnLock_367b0(arg1);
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
        [[self iconLocation] isEqualToString:@"SBIconLocationDock"])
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
        id obj = [self respondsToSelector:SBXSel_72008] ? [self performSelector:SBXSel_72008] : nil;
        if ([obj respondsToSelector:SBXSel_72768] &&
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
        SBXInstallDoubleTapLockOnView_37310([self view]);
    else
        SBXRemoveDoubleTapLock_37514(self);
}
// IMP 0x25794 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews {
    %orig;
    sbx_coverSheetVC_743f0 = self;
    if (sb_doubleTapToLock && !sb_doubleTapToLockExcludeLockScreen)
        SBXInstallDoubleTapLockOnView_37310([self view]);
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
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 forceBiometricPresentation:(id)arg3 completion:(id /*block*/)arg4 {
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

// segment=SpringBoard gate=(常驻)
%group G148_CSCoverSheetViewController
%hook CSCoverSheetViewController
// IMP 0x25ad4 (reconstructed, see analysis/reconstruction/)
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    sbx_coverSheetVC2_743f8 = self;
    sbx_passcodeVisible_75778 = NO;
    if (sb_twoFingerDoubleTapClearNotifications)
        SBXInstallTwoFingerClearOnView_375a4([self view]);
    else
        SBXRemoveTwoFingerClear_37798(self);
}
// IMP 0x25b80 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews {
    %orig;
    sbx_coverSheetVC2_743f8 = self;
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
- (void)setPasscodeLockVisible:(BOOL)arg1 animated:(BOOL)arg2 forceBiometricPresentation:(id)arg3 completion:(id /*block*/)arg4 {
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

// segment=SpringBoard gate=iPadCardSwitcherEnabled
%group G151_UIDevice
%hook UIDevice
// IMP 0x25d2c (reconstructed, see analysis/reconstruction/)
- (NSInteger)userInterfaceIdiom {
    if (sb_iPadCardSwitcherEnabled && sbx_cardSwitcherDepth != 0) return 1;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=iPadCardSwitcherEnabled
%group G152_SBMainSwitcherControllerCoordinator
%hook SBMainSwitcherControllerCoordinator
// IMP 0x25d90 (reconstructed, see analysis/reconstruction/)
- (void)_loadContentViewControllerIfNecessaryForWindowScene:(id)arg1 {
    sbx_cardSwitcherDepth++;
    @try { %orig(arg1); } @finally { sbx_cardSwitcherDepth--; }
}
%end
%end

// segment=SpringBoard gate=iPadCardSwitcherEnabled
%group G153_SBAppSwitcherSettings
%hook SBAppSwitcherSettings
- (long)effectiveSwitcherStyle { // IMP 0x25e54 orig 0x750e8
    if (sb_iPadCardSwitcherEnabled) return 2;
    return %orig;
}
// IMP 0x25e74 (reconstructed, see analysis/reconstruction/)
- (double)gridSwitcherPageScale {
    return %orig * (sb_iPadCardSwitcherEnabled ? sb_iPadCardSwitcherSize : 1.0);
}
// IMP 0x25eb4 (reconstructed, see analysis/reconstruction/)
- (double)gridSwitcherHorizontalInterpageSpacingPortrait {
    return %orig * (sb_iPadCardSwitcherEnabled ? sb_iPadCardSwitcherHorizontalSpacing : 1.0);
}
// IMP 0x25ef4 (reconstructed, see analysis/reconstruction/)
- (double)gridSwitcherVerticalNaturalSpacingPortrait {
    return %orig * (sb_iPadCardSwitcherEnabled ? sb_iPadCardSwitcherVerticalSpacing : 1.0);
}
// IMP 0x25f34 (reconstructed, see analysis/reconstruction/)
- (void)setDefaultValues {
    %orig;
    if (!sb_iPadCardSwitcherEnabled) return;
    SEL sel1 = NSSelectorFromString(@"setSpacingBetweenLeadingEdgeAndIcon:");
    if ([self respondsToSelector:sel1])
        ((void (*)(id, SEL, double))objc_msgSend)(self, sel1, 0);
    SEL sel2 = NSSelectorFromString(@"setSpacingBetweenTrailingEdgeAndLabels:");
    if ([self respondsToSelector:sel2])
        ((void (*)(id, SEL, double))objc_msgSend)(self, sel2, 0);
}
%end
%end

// segment=SpringBoard gate=iPadCardSwitcherEnabled
%group G154_SBFluidSwitcherIconImageContainerView
%hook SBFluidSwitcherIconImageContainerView
// IMP 0x25ff0 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (sb_iPadCardSwitcherEnabled)
        [self setTransform:CGAffineTransformMakeScale(SBXConst_5b168, SBXConst_5b168)];
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G155_SBAppSwitcherScrollView
%hook SBAppSwitcherScrollView
// IMP 0x26060 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (![self window]) {
        SBXRemoveClearButton_46704(self);
        SBXSetClearButtonVisible_37ccc(NO);
    } else if (sb_switcherClearButtonEnabled) {
        SBXScheduleClearButtonUpdate_467ec(self, SBXConst_5b170);
        SBXScheduleClearButtonUpdate_467ec(self, SBXConst_5b178);
    }
}
// IMP 0x26114 (reconstructed, see analysis/reconstruction/)
- (void)setScrollEnabled:(BOOL)arg1 {
    %orig(arg1);
    if ([self window] && arg1 && sb_switcherClearButtonEnabled)
        SBXScheduleClearButtonUpdate_467ec(self, SBXConst_5b180);
    else if (!arg1)
        SBXSetClearButtonVisible_37ccc(NO);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G156_SBFluidSwitcherViewController
%hook SBFluidSwitcherViewController
// IMP 0x261cc (reconstructed, see analysis/reconstruction/)
- (void)viewDidLoad {
    %orig;
    SBXInstallClearButton_46988(self, [self view], self);
}
// IMP 0x26244 (reconstructed, see analysis/reconstruction/)
- (void)viewWillAppear:(BOOL)arg1 {
    %orig(arg1);
    SBLoadPrefs();
    sbx_clearButtonTapped_75858 = NO;
    SBXInstallClearButton_46988(self, [self view], self);
    SBXSetClearButtonVisible_37ccc(YES);
}
// IMP 0x262d0 (reconstructed, see analysis/reconstruction/)
- (void)viewWillDisappear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetClearButtonVisible_37ccc(NO);
}
// IMP 0x26304 (reconstructed, see analysis/reconstruction/)
- (void)viewDidDisappear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetClearButtonVisible_37ccc(NO);
    SBXRemoveClearButton_46704(self);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G157_SBMainSwitcherControllerCoordinator
%hook SBMainSwitcherControllerCoordinator
// IMP 0x264c0 (reconstructed, see analysis/reconstruction/)
- (void)layoutStateTransitionCoordinator:(id)arg1 transitionDidBeginWithTransitionContext:(id)arg2 {
    %orig(arg1, arg2);
}
// IMP 0x264cc (reconstructed, see analysis/reconstruction/)
- (void)layoutStateTransitionCoordinator:(id)arg1 transitionWillEndWithTransitionContext:(id)arg2 {
    %orig(arg1, arg2);
    if (sb_switcherClearButtonEnabled && !sbx_clearButtonTapped_75858 &&
        [self respondsToSelector:@selector(isAnySwitcherVisible)] && [self isAnySwitcherVisible])
        SBXSetClearButtonVisible_37ccc(YES);
}
// IMP 0x265a8 (reconstructed, see analysis/reconstruction/)
- (void)layoutStateTransitionCoordinator:(id)arg1 transitionDidEndWithTransitionContext:(id)arg2 {
    %orig(arg1, arg2);
    if (sb_switcherClearButtonEnabled && !sbx_clearButtonTapped_75858 &&
        [self respondsToSelector:@selector(isAnySwitcherVisible)] && [self isAnySwitcherVisible])
        SBXSetClearButtonVisible_37ccc(YES);
}
// IMP 0x26684 (reconstructed, see analysis/reconstruction/)
- (void)dismissMainSwitcherNoninteractivelyAnimated:(BOOL)arg1 {
    SBXSetClearButtonVisible_37ccc(NO);
    %orig(arg1);
}
// IMP 0x266e0 (reconstructed, see analysis/reconstruction/)
- (void)dismissAllSwitchersNoninteractivelyAnimated:(BOOL)arg1 {
    SBXSetClearButtonVisible_37ccc(NO);
    %orig(arg1);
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

// segment=SpringBoard gate=disableUnlockIconFlyIn
%group G159_CSCoverSheetTransitionSettings
%hook CSCoverSheetTransitionSettings
- (BOOL)iconsFlyIn { // IMP 0x2675c orig 0x75188
    if (sb_disableUnlockIconFlyIn) return NO;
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
    id settings = [self centralAnimationSettings];
    if (settings) {
        [settings setStiffness:SBXConst_5b190];
        [settings setDamping:SBXConst_5b198];
    }
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G161_SSScreenCapturer
%hook SSScreenCapturer
// IMP 0x26820 (reconstructed, see analysis/reconstruction/)
+ (void)playScreenshotSound {
    if (sb_disableScreenshotPreview && sb_disableScreenshotPreviewMode != 1) return;
    %orig;
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G162_SSDittoRemoteConnection
%hook SSDittoRemoteConnection
// IMP 0x2684c (reconstructed, see analysis/reconstruction/)
- (void)sendDittoProcessEnvironmentDescription:(id)arg1 completion:(void (^)(void))arg2 {
    if (sb_disableScreenshotPreview && [arg1 presentationMode] == 0) {
        if (sb_disableScreenshotPreviewMode == 2)
            dispatch_async(dispatch_get_main_queue(), SBXScreenshotBlockMode2_68de0);
        else if (sb_disableScreenshotPreviewMode == 3)
            dispatch_async(dispatch_get_main_queue(), SBXScreenshotBlockMode3_68dc0);
        if (arg2) arg2();
        return;
    }
    %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G163__UIStatusBarIndicatorQuietModeItem
%hook _UIStatusBarIndicatorQuietModeItem
// IMP 0x26950 (reconstructed, see analysis/reconstruction/)
- (BOOL)canEnableDisplayItem:(id)arg1 fromData:(id)arg2 {
    if (SBXIsSilentOrVPNData_47390(arg2)) return NO;
    return %orig(arg1, arg2);
}
// IMP 0x269f8 (reconstructed, see analysis/reconstruction/)
- (NSString *)systemImageNameForUpdate:(id)arg1 {
    NSString *focusName = [[[arg1 data] quietModeEntry] focusName];
    BOOL isMute = [focusName length] == 0 || [focusName isEqualToString:@"!Mute"];
    BOOL isVPN = !isMute && [focusName isEqualToString:@"!VPN"];
    if (isMute || isVPN) {
        if (sb_silentStatusBarIcon && sbx_ringerMuted_75768)
            return sb_silentStatusBarIconSymbol ?: @"bell.slash.fill";
        if (sb_vpnStatusBarIcon && sbx_vpnActive_757cc)
            return sb_vpnStatusBarIconSymbol ?: @"shield.fill";
        return %orig(arg1);
    }
    if (sb_hideFocusIcon) return nil;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G164__UIStatusBarDataQuietModeEntry
%hook _UIStatusBarDataQuietModeEntry
// IMP 0x26bb8 (reconstructed, see analysis/reconstruction/)
- (id)initFromData:(const void *)arg1 type:(NSInteger)arg2 focusName:(const char *)arg3 maxFocusLength:(NSInteger)arg4 imageName:(const char *)arg5 maxImageLength:(NSInteger)arg6 boolValue:(BOOL)arg7 {
    if (SBXCheck_4d424(2, 0x11, 0, 0) || !arg1 || ((const unsigned char *)arg1)[2] != 0)
        return %orig(arg1, arg2, arg3, arg4, arg5, arg6, arg7);
    NSString *name = nil;
    if (sb_silentStatusBarIcon && sbx_ringerMuted_75768) name = @"!Mute";
    else if (sb_vpnStatusBarIcon && sbx_vpnActive_757cc) name = @"!VPN";
    if (!name) return %orig(arg1, arg2, arg3, arg4, arg5, arg6, arg7);
    static unsigned char buffer[0x8000]; // 0x75910
    bzero(buffer, sizeof(buffer));
    buffer[2] = 1;
    return %orig(buffer, arg2, [name UTF8String], arg4, arg5, arg6, arg7);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G165_SBRingerControl
%hook SBRingerControl
// IMP 0x26d5c (reconstructed, see analysis/reconstruction/)
- (id)initWithBannerManager:(id)arg1 soundController:(id)arg2 {
    id result = %orig(arg1, arg2);
    sbx_ringerControl_74450 = result;
    if ([result respondsToSelector:@selector(isRingerMuted)]) // selref 0x727e0，名近似
        sbx_ringerMuted_75768 = [result isRingerMuted];
    SBXRefreshSilentStatusBarIcon_36c64();
    return result;
}
// IMP 0x26e64 (reconstructed, see analysis/reconstruction/)
- (id)initWithHUDController:(id)arg1 soundController:(id)arg2 {
    id result = %orig(arg1, arg2);
    sbx_ringerControl_74450 = result;
    if ([result respondsToSelector:@selector(isRingerMuted)]) // selref 0x727e0，名近似
        sbx_ringerMuted_75768 = [result isRingerMuted];
    SBXRefreshSilentStatusBarIcon_36c64();
    return result;
}
// IMP 0x26f6c (reconstructed, see analysis/reconstruction/)
- (void)setRingerMuted:(BOOL)arg1 {
    %orig(arg1);
    sbx_ringerControl_74450 = self;
    sbx_ringerMuted_75768 = arg1;
    SBXRefreshSilentStatusBarIcon2_2f370();
}
// IMP 0x26fc4 (reconstructed, see analysis/reconstruction/)
- (void)setRingerMuted:(BOOL)arg1 withFeedback:(BOOL)arg2 reason:(NSInteger)arg3 clientType:(NSInteger)arg4 {
    %orig(arg1, arg2, arg3, arg4);
    sbx_ringerControl_74450 = self;
    sbx_ringerMuted_75768 = arg1;
    SBXRefreshSilentStatusBarIcon2_2f370();
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G166_UIStatusBar_Base
%hook UIStatusBar_Base
// IMP 0x2701c (reconstructed, see analysis/reconstruction/)
- (id)_initWithFrame:(CGRect)arg1 showForegroundView:(BOOL)arg2 wantsServer:(BOOL)arg3 inProcessStateProvider:(id)arg4 {
    id result = %orig(arg1, arg2, arg3, arg4);
    if (result) {
        id box = [SBSilentStatusBarIconWeakBox new];
        [box setObject:result];
        [sbx_statusBars_74410 addObject:box];
    }
    return result;
}
%new - (void)sb_reloadSilentStatusBarIcon { // IMP 0x270c4 ctor 0x14b08
    // selector 名按 objc stub 字母序位置解出:getStatusBarData/statusBar/
    // statusBarServer:didReceiveStatusBarData:withActions:(batch5 §11,中高置信)
    Class serverClass = NSClassFromString(@"UIStatusBarServer");
    SEL dataSel = NSSelectorFromString(@"getStatusBarData");
    id data = [serverClass respondsToSelector:dataSel]
        ? ((id (*)(id, SEL))objc_msgSend)(serverClass, dataSel) : nil;
    SEL statusBarSel = NSSelectorFromString(@"statusBar");
    id server = [self respondsToSelector:statusBarSel]
        ? ((id (*)(id, SEL))objc_msgSend)(self, statusBarSel) : nil;
    SEL receiveSel = NSSelectorFromString(
        @"statusBarServer:didReceiveStatusBarData:withActions:");
    if (data && server && [self respondsToSelector:receiveSel])
        ((void (*)(id, SEL, id, id, NSInteger))objc_msgSend)(
            self, receiveSel, server, data, 0);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G167_STUIStatusBarIndicatorRingerSilenceItem
%hook STUIStatusBarIndicatorRingerSilenceItem
// IMP 0x27158 (reconstructed, see analysis/reconstruction/)
- (id)systemImageNameForUpdate:(id)arg1 {
    id entry = [[arg1 data] ringerSilenceEntry];
    BOOL silent = entry ? [entry boolValue] : [[arg1 ringerSilenceEntry] enabled]; // entry 为空走另一路径(0x271bc)
    if (sb_silentStatusBarIcon && silent)
        return sb_silentStatusBarIconSymbol ?: @"bell.slash.fill";
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G168_STUIStatusBar
%hook STUIStatusBar
// IMP 0x27280 (reconstructed, see analysis/reconstruction/)
- (void)_updateWithAggregatedData:(id)arg1 {
    id current = [self respondsToSelector:@selector(currentData)] ? [self currentData] : nil;
    id data = SBHelper_0x475c8(arg1, current);
    data = SBHelper_0x47914(data, current);
    data = SBHelper_0x47a74(data, current);
    %orig(data);
}
// IMP 0x273a0 (reconstructed, see analysis/reconstruction/)
- (void)_updateWithData:(id)arg1 completionHandler:(id)arg2 {
    id current = [self respondsToSelector:@selector(currentData)] ? [self currentData] : nil;
    id data = SBHelper_0x475c8(arg1, current);
    data = SBHelper_0x47914(data, current);
    data = SBHelper_0x47a74(data, current);
    %orig(data, arg2);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G169_STUIStatusBarIndicatorQuietModeItem
%hook STUIStatusBarIndicatorQuietModeItem
// IMP 0x274ec (reconstructed, see analysis/reconstruction/)
- (BOOL)canEnableDisplayItem:(id)arg1 fromData:(id)arg2 {
    if (SBHelper_0x47390(arg2)) return NO; // 专注名为 !Mute/!VPN 的伪条目不启用
    return %orig(arg1, arg2);
}
// IMP 0x27594 (reconstructed, see analysis/reconstruction/)
- (id)systemImageNameForUpdate:(id)arg1 {
    NSString *focusName = [[[arg1 data] quietModeEntry] focusName];
    if (sb_hideFocusIcon && focusName.length &&
        ![focusName isEqualToString:@"!Mute"] && [focusName isEqualToString:@"!VPN"])
        return nil; // 0x276e8:隐藏专注图标(但 !Mute 例外)
    if ([focusName isEqualToString:@"!VPN"] && sb_vpnStatusBarIcon && sb_vpnActive)
        return sb_vpnStatusBarIconSymbol ?: @"shield.fill";
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G170_STUIStatusBarCellularNetworkTypeView
%hook STUIStatusBarCellularNetworkTypeView
// IMP 0x27730 (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 prefixLength:(id)arg2 withStyleAttributes:(id)arg3 forType:(id)arg4 animated:(BOOL)arg5 {
    BOOL colorize = SBVPNColorizeActive() && SBHelper_0x480b8(arg1);
    if (colorize) arg3 = SBHelper_0x481cc(arg3, SBVPNColor(), NO);
    %orig(arg1, arg2, arg3, arg4, arg5);
    if (colorize) [[self stringView] setTextColor:SBVPNColor()];
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G171_STUIStatusBarStringView
%hook STUIStatusBarStringView
// IMP 0x27930 (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 {
    BOOL colorize = SBVPNColorizeActive() && SBHelper_0x480b8([self text]);
    if (colorize) arg1 = SBHelper_0x481cc(arg1, SBVPNColor(), NO);
    %orig(arg1);
    if (colorize) [self setTextColor:SBVPNColor()];
}
// IMP 0x27adc (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 {
    %orig(arg1);
    if (SBVPNColorizeActive() && SBHelper_0x480b8(arg1)) [self setTextColor:SBVPNColor()];
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G172_STUIStatusBarWifiSignalView
%hook STUIStatusBarWifiSignalView
// IMP 0x27bdc (reconstructed, see analysis/reconstruction/)
- (void)setActiveColor:(id)arg1 {
    if (SBVPNColorizeActive()) arg1 = SBVPNColor();
    %orig(arg1);
}
// IMP 0x27cb8 (reconstructed, see analysis/reconstruction/)
- (void)setInactiveColor:(id)arg1 {
    if (SBVPNColorizeActive()) arg1 = [SBVPNColor() colorWithAlphaComponent:SBConst_0x5b1a0]; // __const 0x5b1a0=0.2(原包读回)
    %orig(arg1);
}
// IMP 0x27dcc (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 {
    if (SBVPNColorizeActive()) arg1 = SBHelper_0x481cc(arg1, SBVPNColor(), YES);
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G173_STUIStatusBarCellularNetworkTypeView
%hook STUIStatusBarCellularNetworkTypeView
// IMP 0x27ee4 (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 prefixLength:(id)arg2 withStyleAttributes:(id)arg3 forType:(id)arg4 animated:(BOOL)arg5 {
    BOOL force5GA = sb_force5GAStatusBar && SBHelper_0x480b8(arg1);
    %orig(arg1, arg2, arg3, arg4, arg5);
    if (force5GA) SBHelper_0x48354([self stringView]); // 文本改写为 5GA
    NSLayoutConstraint *width = objc_getAssociatedObject(self, sb_5gaWidthKey);
    if (force5GA) {
        id attributed = [[self stringView] attributedText];
        if (!attributed) return;
        [[self widthConstraint] setActive:NO];
        if (!width) {
            width = [NSLayoutConstraint constraintWithItem:self attribute:NSLayoutAttributeWidth
                relatedBy:NSLayoutRelationEqual toItem:nil attribute:NSLayoutAttributeNotAnAttribute
                multiplier:1.0 constant:0];
            [width setPriority:1000]; // fmov s0,0x447a0000=1000.0
            objc_setAssociatedObject(self, sb_5gaWidthKey, width, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [width setConstant:[attributed size].width * SBConst_0x5b1a8]; // __const 0x5b1a8=0.9(原包读回)
        [width setActive:YES];
    } else {
        [width setActive:NO];
        [[self widthConstraint] setActive:YES];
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

// segment=SpringBoard gate=(常驻)
%group G175__UIStatusBar
%hook _UIStatusBar
// IMP 0x28298 (reconstructed, see analysis/reconstruction/)
- (void)_updateWithAggregatedData:(id)arg1 {
    id current = [self respondsToSelector:@selector(currentData)] ? [self currentData] : nil;
    if (!SBHelper_0x487d0(arg1)) SBHelper_0x487d0(current); // 两处都查 vpnEntry 以刷新 sb_vpnActive
    id data = SBHelper_0x488f8(arg1, current);
    data = SBHelper_0x48c44(data, current);
    %orig(data);
}
// IMP 0x283bc (reconstructed, see analysis/reconstruction/)
- (void)_updateWithData:(id)arg1 completionHandler:(id)arg2 {
    id current = [self respondsToSelector:@selector(currentData)] ? [self currentData] : nil;
    if (!SBHelper_0x487d0(arg1)) SBHelper_0x487d0(current);
    id data = SBHelper_0x488f8(arg1, current);
    data = SBHelper_0x48c44(data, current);
    %orig(data, arg2);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G176__UIStatusBarWifiItem
%hook _UIStatusBarWifiItem
// IMP 0x2850c (reconstructed, see analysis/reconstruction/)
- (id)_fillColorForUpdate:(id)arg1 entry:(id)arg2 {
    if (SBHelper_0x490d0(arg1)) return SBVPNColor();
    return %orig(arg1, arg2);
}
// IMP 0x28600 (reconstructed, see analysis/reconstruction/)
- (void)applyUpdate:(id)arg1 toDisplayItem:(id)arg2 {
    %orig(arg1, arg2);
    if (!SBHelper_0x490d0(arg1)) return;
    UIColor *color = SBVPNColor();
    [[self networkIconView] setTintColor:color];
    id iconView = [self networkIconView];
    if (iconView && color) {
        if ([iconView respondsToSelector:@selector(setTintColor:)]) [iconView setTintColor:color];
        if ([iconView respondsToSelector:@selector(setActiveColor:)]) [iconView setActiveColor:color];       // selref 推断
        if ([iconView respondsToSelector:@selector(setInactiveColor:)])
            [iconView setInactiveColor:[color colorWithAlphaComponent:SBConst_0x5b1a0]];                      // selref 推断
        if ([iconView respondsToSelector:@selector(setNeedsDisplay)]) [iconView setNeedsDisplay];            // selref 推断
    }
    for (id item in [[self displayItems] allValues]) {
        if ([item view] == [self networkIconView] &&
            [[item view] respondsToSelector:@selector(setTintColor:)])
            [[item view] setTintColor:color];
    }
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G177__UIStatusBarCellularItem
%hook _UIStatusBarCellularItem
// IMP 0x28a50 (reconstructed, see analysis/reconstruction/)
- (void)applyUpdate:(id)arg1 toDisplayItem:(id)arg2 {
    %orig(arg1, arg2);
    if (!SBHelper_0x490d0(arg1)) return;
    UIColor *color = SBVPNColor();
    [[[self networkTypeView] stringView] setTextColor:color]; // networkTypeView 后 setTextColor:(中间层推断)
    Class netTypeCls = NSClassFromString(@"_UIStatusBarCellularNetworkTypeView");
    Class stringCls = NSClassFromString(@"_UIStatusBarStringView");
    for (id item in [[self displayItems] allValues]) {
        id view = [item view];
        if (netTypeCls && [view isKindOfClass:netTypeCls]) {
            if ([view respondsToSelector:@selector(stringView)]) [[view stringView] setTextColor:color];
        } else if (stringCls && [view isKindOfClass:stringCls]) {
            if (SBHelper_0x480b8([view text])) [view setTextColor:color];
        }
    }
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G178__UIStatusBarCellularNetworkTypeView
%hook _UIStatusBarCellularNetworkTypeView
// IMP 0x28de8 (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 {
    %orig(arg1);
    if (SBVPNColorizeActive()) [[self stringView] setTextColor:SBVPNColor()];
}
// IMP 0x28f04 (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 prefixLength:(id)arg2 withStyleAttributes:(id)arg3 forType:(id)arg4 animated:(BOOL)arg5 {
    %orig(arg1, arg2, arg3, arg4, arg5);
    if (SBVPNColorizeActive()) [[self stringView] setTextColor:SBVPNColor()];
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G179__UIStatusBarStringView
%hook _UIStatusBarStringView
// IMP 0x2906c (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 {
    %orig(arg1);
    if (SBVPNColorizeActive() && SBHelper_0x480b8([self text])) [self setTextColor:SBVPNColor()];
}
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
            for (id sub in items) if (SBHelper_0x4921c(sub)) return NO;
        }
        return %orig(arg1, arg2);
    }
    return NO;
}
%end
%end

// segment=SpringBoard gate=hidePrivacyIndicators
%group G182_SBRecordingIndicatorViewController
%hook SBRecordingIndicatorViewController
// IMP 0x2975c (reconstructed, see analysis/reconstruction/)
- (void)setIndicatorColor:(id)arg1 {
    %orig(sb_hidePrivacyIndicators ? [UIColor clearColor] : arg1);
}
%end
%end

// segment=SpringBoard gate=hidePrivacyIndicators
%group G183_SBSensorActivityAttribution
%hook SBSensorActivityAttribution
- (BOOL)usedRecently { // IMP 0x29828 orig 0x752d0
    if (sb_hidePrivacyIndicators) return NO;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=hidePrivacyIndicators
%group G184_CCUISensorAttributionCompactControl
%hook CCUISensorAttributionCompactControl
- (BOOL)isDisplayingSensorStatus { // IMP 0x29848 orig 0x752d8
    if (sb_hidePrivacyIndicators) return NO;
    return %orig;
}
// IMP 0x29868 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_hidePrivacyIndicators) [self setHidden:YES];
}
%end
%end

// segment=SpringBoard gate=hidePrivacyIndicators
%group G185_CCUIHeaderPocketView
%hook CCUIHeaderPocketView
- (BOOL)isDisplayingSensorStatus { // IMP 0x298c4 orig 0x752e8
    if (sb_hidePrivacyIndicators) return NO;
    return %orig;
}
%end
%end

// segment=SpringBoard gate=hideLocationIcon
%group G186__UIStatusBarIndicatorLocationItem
%hook _UIStatusBarIndicatorLocationItem
// IMP 0x298e4 (reconstructed, see analysis/reconstruction/)
- (BOOL)canEnableDisplayItem:(id)arg1 fromData:(id)arg2 {
    if (sb_hideLocationIcon) return NO;
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=hideLocationIcon
%group G187_STUIStatusBarIndicatorLocationItem
%hook STUIStatusBarIndicatorLocationItem
// IMP 0x29990 (reconstructed, see analysis/reconstruction/)
- (BOOL)canEnableDisplayItem:(id)arg1 fromData:(id)arg2 {
    if (sb_hideLocationIcon) return NO;
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=hideStatusBarBreadcrumb
%group G188_SBDeviceApplicationSceneStatusBarBreadcrumbProvider
%hook SBDeviceApplicationSceneStatusBarBreadcrumbProvider
// IMP 0x29a3c (reconstructed, see analysis/reconstruction/)
+ (id)_shouldAddBreadcrumbToActivatingSceneEntity:(id)arg1 sceneHandle:(id)arg2 withTransitionContext:(id)arg3 {
    if (sb_hideStatusBarBreadcrumb) return nil; // 返回值实为 BOOL 语义的 0
    return %orig(arg1, arg2, arg3);
}
%end
%end

// segment=SpringBoard gate=touch3DAcceleration
%group G189_UIContextMenuInteraction
%hook UIContextMenuInteraction
// IMP 0x29b14 (reconstructed, see analysis/reconstruction/)
- (id)activationStyleForClickPresentationInteraction:(id)arg1 {
    if (sb_touch3DAcceleration && [[self view] isKindOfClass:objc_getClass("SBIconView")])
        return (__bridge id)(void *)(uintptr_t)2; // 立即激活样式(枚举值 2)
    return %orig(arg1);
}
// IMP 0x29bf0 (reconstructed, see analysis/reconstruction/)
- (id)_clickPresentationInteractionEnded:(id)arg1 forPresentation:(id)arg2 reason:(long)arg3 {
    id result = %orig(arg1, arg2, arg3);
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
- (void)setValue:(id)arg1 { %orig(arg1); SBHelper_0x390d8(self); }
// IMP 0x29fb4 (reconstructed, see analysis/reconstruction/)
- (void)_handleFluidSliderInteractionUpdate:(id)arg1 { %orig(arg1); SBHelper_0x390d8(self); }
// IMP 0x2a034 (reconstructed, see analysis/reconstruction/)
- (void)setValue:(id)arg1 animated:(BOOL)arg2 { %orig(arg1, arg2); SBHelper_0x390d8(self); }
%end
%end

// segment=SpringBoard gate=(常驻)
%group G191_CCUIContinuousSliderView
%hook CCUIContinuousSliderView
// IMP 0x29f74 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews { %orig; SBHelper_0x390d8(self); }
%end
%end

// segment=SpringBoard gate=(常驻)
%group G192_SBCoverSheetPrimarySlidingViewController
%hook SBCoverSheetPrimarySlidingViewController
// IMP 0x2a074 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews { %orig; SBHelper_0x394d8(self); }
%end
%end

// segment=SpringBoard gate=hideAllBadges
%group G193_SBDarkeningImageView
%hook SBDarkeningImageView
// IMP 0x2a0b4 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_hideAllBadges) { [self setHidden:YES]; [self setAlpha:0]; }
}
%end
%end

// segment=SpringBoard gate=hideAllBadges
%group G194_SBIconBadgeView
%hook SBIconBadgeView
// IMP 0x2a11c (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_hideAllBadges) { [self setHidden:YES]; [self setAlpha:0]; }
}
%end
%end

// segment=SpringBoard gate=desktopBadgeTint,desktopBadgeCustom
%group G195_SBIconBadgeView
%hook SBIconBadgeView
// IMP 0x2a184 (reconstructed, see analysis/reconstruction/)
- (void)configureForIcon:(id)arg1 infoProvider:(id)arg2 {
    objc_setAssociatedObject(self, sb_badgeInfoKey, arg2, OBJC_ASSOCIATION_RETAIN_NONATOMIC); // w3=1
    objc_setAssociatedObject(self, sb_badgeIconKey, arg1, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(arg1, arg2);
    SBHelper_0x33008(self);
}
// IMP 0x2a258 (reconstructed, see analysis/reconstruction/)
- (void)configureAnimatedForIcon:(id)arg1 infoProvider:(id)arg2 animator:(id)arg3 {
    objc_setAssociatedObject(self, sb_badgeInfoKey, arg2, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, sb_badgeIconKey, arg1, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(arg1, arg2, arg3);
    SBHelper_0x33008(self);
}
// IMP 0x2a358 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews { %orig; SBHelper_0x33008(self); }
// IMP 0x2a398 (reconstructed, see analysis/reconstruction/)
- (id)_crossfadeToTextImage:(id)arg1 animator:(id)arg2 {
    id result = %orig(arg1, arg2);
    SBHelper_0x33008(self);
    return result;
}
%end
%end

// segment=SpringBoard gate=desktopBadgeTint,desktopBadgeCustom
%group G196_SBIcon
%hook SBIcon
// IMP 0x2a43c (reconstructed, see analysis/reconstruction/)
- (id)noteBadgeDidChange {
    sb_badgeCache[SBHelper_0x33ed0(self)] = nil; // 清该 icon 的角标缓存
    return %orig;
}
// IMP 0x2a4cc (reconstructed, see analysis/reconstruction/)
- (void)reloadIconImage {
    sb_badgeCache[SBHelper_0x33ed0(self)] = nil;
    %orig;
}
%end
%end

// segment=SpringBoard gate=runIndicatorEnabled
%group G197_SBIconListView
%hook SBIconListView
// IMP 0x2a55c (reconstructed, see analysis/reconstruction/)
- (void)configureIconView:(id)arg1 forIcon:(id)arg2 {
    %orig(arg1, arg2);
    if (!arg1 || !arg2 || !sb_runIndicatorEnabled) return;
    if (!SBHelper_0x49424(arg1, arg2)) return;
    if (!SBHelper_0x4950c(arg2)) return;
    NSString *location = SBHelper_0x495b4(arg1);
    BOOL isDock = location && [location rangeOfString:@"Dock"].location != NSNotFound;
    // 关联对象标记 isDock(numberWithBool:,w3=3=COPY_NONATOMIC 的一处)
    objc_setAssociatedObject(arg1, sb_runIndicatorDockKey, @(isDock), OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (!sb_runIndicatorIconViews) sb_runIndicatorIconViews = [NSHashTable weakObjectsHashTable];
    [sb_runIndicatorIconViews addObject:arg1];
    SBHelper_0x49704(arg1, isDock);
}
%end
%end

// segment=SpringBoard gate=runIndicatorEnabled
%group G198_SBIconView
%hook SBIconView
// IMP 0x2a818 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_runIndicatorEnabled) SBHelper_0x4a1e4(self);
}
// IMP 0x2a870 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (sb_runIndicatorEnabled && [self window]) SBHelper_0x49704(self, NO);
}
%end
%end

// segment=SpringBoard gate=hideHomePageDots
%group G199_SBFolderView
%hook SBFolderView
- (BOOL)isPageControlHidden { // IMP 0x2a9f8 orig 0x753d0
    if (sb_hideHomePageDots) return YES;
    return %orig;
}
- (double)pageControlAlpha { // IMP 0x2aa18 orig 0x753d8
    if (sb_hideHomePageDots) return 0.0;
    return %orig;
}
// IMP 0x2aa38 (reconstructed, see analysis/reconstruction/)
- (void)setPageControlHidden:(BOOL)arg1 { %orig(arg1 || sb_hideHomePageDots); }
// IMP 0x2aa58 (reconstructed, see analysis/reconstruction/)
- (void)setPageControlAlpha:(double)arg1 { %orig(sb_hideHomePageDots ? 0 : arg1); }
// IMP 0x2aa78 (reconstructed, see analysis/reconstruction/)
- (void)_updatePageControlCurrentPage {
    %orig;
    if (sb_hideHomePageDots) { [self setPageControlHidden:YES]; [self setPageControlAlpha:0]; }
}
// IMP 0x2aae0 (reconstructed, see analysis/reconstruction/)
- (void)_updatePageControlNumberOfPages {
    %orig;
    if (sb_hideHomePageDots) { [self setPageControlHidden:YES]; [self setPageControlAlpha:0]; }
}
// IMP 0x2ab48 (reconstructed, see analysis/reconstruction/)
- (void)_updatePageControlToIndex:(long)arg1 {
    %orig(arg1);
    if (sb_hideHomePageDots) { [self setPageControlHidden:YES]; [self setPageControlAlpha:0]; }
}
%end
%end

// segment=SpringBoard gate=hideHomePageDots
%group G200_SBRootFolderView
%hook SBRootFolderView
- (BOOL)isPageControlHidden { // IMP 0x2abb0 orig 0x75408
    if (sb_hideHomePageDots) return YES;
    return %orig;
}
- (double)pageControlAlpha { // IMP 0x2abd0 orig 0x75410
    if (sb_hideHomePageDots) return 0.0;
    return %orig;
}
// IMP 0x2abf0 (reconstructed, see analysis/reconstruction/)
- (void)setPageControlHidden:(BOOL)arg1 { %orig(arg1 || sb_hideHomePageDots); }
// IMP 0x2ac10 (reconstructed, see analysis/reconstruction/)
- (void)setPageControlAlpha:(double)arg1 { %orig(sb_hideHomePageDots ? 0 : arg1); }
// IMP 0x2ac30 (reconstructed, see analysis/reconstruction/)
- (id)requirePageDotsVisibilityForReason:(id)arg1 {
    if (sb_hideHomePageDots) return nil;
    return %orig(arg1);
}
// IMP 0x2acd0 (reconstructed, see analysis/reconstruction/)
- (void)_applyPageDotsVisibilityAssertions {
    %orig;
    if (sb_hideHomePageDots) { [self setPageControlHidden:YES]; [self setPageControlAlpha:0]; }
}
// IMP 0x2ad38 (reconstructed, see analysis/reconstruction/)
- (id)_flashPageDotsForReason:(id)arg1 {
    if (sb_hideHomePageDots) return nil;
    return %orig(arg1);
}
// IMP 0x2adbc (reconstructed, see analysis/reconstruction/)
- (void)updatePageControlConfiguration {
    %orig;
    if (sb_hideHomePageDots) { [self setPageControlHidden:YES]; [self setPageControlAlpha:0]; }
}
%end
%end

// segment=SpringBoard gate=hideHomePageDots
%group G201_SBFolderScrollAccessoryView
%hook SBFolderScrollAccessoryView
// IMP 0x2ae24 (reconstructed, see analysis/reconstruction/)
- (id)_pageIndicatorsView {
    if (sb_hideHomePageDots) return nil;
    return %orig;
}
// IMP 0x2ae70 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (!sb_hideHomePageDots) return;
    SBHelper_0x3e4c4([self pageControl]);
    SBHelper_0x3e4c4([self layoutPageControl]); // 第二 selector 名按发送列表推断
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G202_SBHIconManager
%hook SBHIconManager
// IMP 0x2af18 (reconstructed, see analysis/reconstruction/)
- (BOOL)iconViewDisplaysLabel:(id)arg1 {
    if (sb_hideWidgetLabels && SBHelper_0x3f0f8([arg1 icon])) return NO;
    if (sb_hideHomeIconLabels && !SBHelper_0x3f0f8([arg1 icon])) return NO;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G203_SBIconController
%hook SBIconController
// IMP 0x2b018 (reconstructed, see analysis/reconstruction/)
- (BOOL)iconManager:(id)arg1 iconViewDisplaysLabel:(id)arg2 {
    if (sb_hideWidgetLabels && SBHelper_0x3f0f8([arg2 icon])) return NO;
    if (sb_hideHomeIconLabels && !SBHelper_0x3f0f8([arg2 icon])) return NO;
    return %orig(arg1, arg2);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G204_SBHWidgetContainerView
%hook SBHWidgetContainerView
// IMP 0x2b21c (reconstructed, see analysis/reconstruction/)
- (id)initWithGridSizeClass:(id)arg1 applicationName:(id)arg2 {
    self = %orig(arg1, arg2);
    if (self && sb_hideWidgetLabels) SBHelper_0x4a368(self);
    return self;
}
// IMP 0x2b2bc (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (sb_hideWidgetLabels) SBHelper_0x4a368(self);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G205_SBHWidgetWrapperView
%hook SBHWidgetWrapperView
- (BOOL)titleAndSubtitleVisible { // IMP 0x2b314 orig 0x75480
    if (sb_hideWidgetLabels) return NO;
    return %orig;
}
// IMP 0x2b334 (reconstructed, see analysis/reconstruction/)
- (id)init {
    self = %orig;
    if (self && sb_hideWidgetLabels) {
        SBHelper_0x3e4c4([self titleLabel]);
        SBHelper_0x3e4c4([self subtitleLabel]);
    }
    return self;
}
// IMP 0x2b40c (reconstructed, see analysis/reconstruction/)
- (id)initWithTitleAndSubtitleVisible:(BOOL)arg1 {
    self = %orig(arg1 && !sb_hideWidgetLabels);
    if (self && sb_hideWidgetLabels) {
        SBHelper_0x3e4c4([self titleLabel]);
        SBHelper_0x3e4c4([self subtitleLabel]);
    }
    return self;
}
// IMP 0x2b500 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (sb_hideWidgetLabels) {
        SBHelper_0x3e4c4([self titleLabel]);
        SBHelper_0x3e4c4([self subtitleLabel]);
    }
}
// IMP 0x2b5a8 (reconstructed, see analysis/reconstruction/)
- (void)setTitleLabel:(id)arg1 {
    %orig(arg1);
    if (sb_hideWidgetLabels) SBHelper_0x3e4c4(arg1);
}
// IMP 0x2b634 (reconstructed, see analysis/reconstruction/)
- (void)setSubtitleLabel:(id)arg1 {
    %orig(arg1);
    if (sb_hideWidgetLabels) SBHelper_0x3e4c4(arg1);
}
%end
%end

// segment=SpringBoard gate=(常驻)
%group G206_SBHWidgetWrapperViewController
%hook SBHWidgetWrapperViewController
- (id)initWithGalleryItem:(id)arg1 titleAndSubtitleVisible:(BOOL)arg2 listLayoutProvider:(id)arg3 iconViewProvider:(id)arg4 { // IMP 0x2b6c0 orig 0x754b0
    arg2 = arg2 && (!sb_hideWidgetLabels);
    return %orig(arg1, arg2, arg3, arg4);
}
- (BOOL)titleAndSubtitleVisible { // IMP 0x2b6e0 orig 0x754b8
    if (sb_hideWidgetLabels) return NO;
    return %orig;
}
- (void)setTitleAndSubtitleVisible:(BOOL)arg1 { // IMP 0x2b700 orig 0x754c0
    arg1 = arg1 && (!sb_hideWidgetLabels);
    %orig(arg1);
}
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
    id folderController = [iconController respondsToSelector:@selector(folderController)] ? [iconController folderController] : nil; // selref 推断
    BOOL closeFolder = sb_closeFolderAfterAppLaunch && folderController != nil;
    sb_folderBlurSuppressed = closeFolder; // 0x7d930
    if (closeFolder && [folderController respondsToSelector:@selector(setBackgroundBlurEnabled:)])
        [folderController setBackgroundBlurEnabled:YES];
    %orig(arg1, arg2, arg3, arg4, arg5);
    if (!closeFolder) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        // block invoke 0x4a650:关闭文件夹(closeFolderAnimated:withCompletion: 类调用,细节推断)
        [iconController closeFolderAnimated:NO withCompletion:nil];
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

// segment=SpringBoard gate=disableBlurredFolderIcons
%group G213_SBHIconManager
%hook SBHIconManager
// IMP 0x2bfb0 (reconstructed, see analysis/reconstruction/)
- (void)openFolderIcon:(id)arg1 location:(long)arg2 animated:(BOOL)arg3 withCompletion:(id)arg4 {
    sb_openFolderIconFlag = YES; // 0x7d933
    id location = (__bridge id)(void *)(uintptr_t)arg2; // 实际为 NSString* location
    BOOL allowed;
    if ([location isKindOfClass:[NSString class]] && SBHelper_0x4a974(location)) {
        allowed = YES;
    } else if ([location isKindOfClass:[NSNumber class]]) { // 类判定推断
        allowed = SBHelper_0x3f330(location);
    } else if ([location isKindOfClass:[NSString class]]) {
        allowed = SBHelper_0x4a9f0(location);
    } else {
        allowed = NO;
    }
    sb_blurredFolderAllowed = allowed; // 0x74310
    SBHelper_0x4a89c(self, allowed);
    %orig(arg1, arg2, arg3, arg4);
    if (allowed) SBHelper_0x4a89c(self, YES);
}
// IMP 0x2c194 (reconstructed, see analysis/reconstruction/)
- (id)folderControllerWillOpen:(id)arg1 {
    BOOL allowed = sb_blurredFolderAllowed; // 0x74310
    SBHelper_0x4a89c(self, allowed);
    id result = %orig(arg1);
    if (allowed) SBHelper_0x4a89c(self, YES);
    else SBHelper_0x4a89c(self, NO);
    return result;
}
// IMP 0x2c268 (reconstructed, see analysis/reconstruction/)
- (id)folderControllerWillClose:(id)arg1 {
    SBHelper_0x4a89c(self, NO);
    id result = %orig(arg1);
    sb_blurredFolderAllowed = YES; // 0x74310 复位初值
    return result;
}
%end
%end

// segment=SpringBoard gate=saveIconLayout
%group G214_SBDefaultIconModelStore
%hook SBDefaultIconModelStore
// IMP 0x2c370 (reconstructed, see analysis/reconstruction/)
- (id)loadCurrentIconState:(NSError **)arg1 { // arg1 为 NSError** 出参,写 id 会被 ARC retain 栈地址致 SpringBoard 启动崩溃
    id state = %orig(arg1);
    NSMutableDictionary *saved = SBHelper_0x4afa8();
    if (!saved[@"IconOrder"] && state) {
        saved[@"IconOrder"] = state;
        SBHelper_0x4b084(saved);
    }
    return state;
}
// IMP 0x2c458 (reconstructed, see analysis/reconstruction/)
- (BOOL)saveCurrentIconState:(id)arg1 error:(NSError **)arg2 { // arg2 为 NSError** 出参(ips: objc_retain 栈地址 x20 崩溃)
    if (arg1) {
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
    frame.origin.x = (screen.size.width - frame.size.width) / 2; // 推断:居中(常量 -30/15 参与)
    frame.origin.y += 15.0;
    frame.size.width += -30.0;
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
    return CGSizeMake(sb_enableFolder4x4 ? SBConst_0x5b1b8 : 0, 0);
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

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G219_SBFolderIconImageView
%hook SBFolderIconImageView
// IMP 0x2c798 (reconstructed, see analysis/reconstruction/)
- (void)updateImageAnimated:(BOOL)arg1 {
    %orig(arg1);
    [self _systemBoxUpdateFirstAppOverlay]; // %new IMP 0x2c8b8(范围外批次)
}
// IMP 0x2c7d8 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    [self _systemBoxUpdateFirstAppOverlay];
}
// IMP 0x2c818 (reconstructed, see analysis/reconstruction/)
- (void)setFloatyFolderCrossfadeFraction:(double)arg1 {
    %orig(arg1);
    UIView *overlay = [self viewWithTag:0x51b0f1];
    if (overlay) [overlay setAlpha:(arg1 < SBConst_0x5b1a0 ? 1.0 : 0)]; // __const 0x5b1a0=0.2(原包读回)
}
// IMP 0x2da90 (reconstructed, see analysis/reconstruction/)
- (void)prepareToCrossfadeWithFloatyFolderView:(id)arg1 allowFolderInteraction:(BOOL)arg2 {
    BOOL active = sb_folderOpenFlag || sb_zoomUpAnimatorFlag; // 0x7d969/0x7d968 判定推断
    if (active) SBHelper_0x38cc8(self, YES);
    %orig(arg1, arg2);
    if (active) SBHelper_0x38cc8(self, NO);
}
// IMP 0x2db90 (reconstructed, see analysis/reconstruction/)
- (void)cleanupAfterFloatyFolderCrossfade {
    %orig;
    static long sb_crossfadeCounter; // 0x7d960
    if (--sb_crossfadeCounter >= 0)
        dispatch_async(dispatch_get_main_queue(), ^{ /* 全局 block 0x68880:刷新图标缩放推断 */ });
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G220_SBHIconManager
%hook SBHIconManager
// IMP 0x2c8c0 (reconstructed, see analysis/reconstruction/)
- (void)iconTapped:(id)arg1 {
    BOOL isIconView = [arg1 isKindOfClass:NSClassFromString(@"SBIconView")];
    if (isIconView && SBHelper_0x4c2c0(arg1)) { /* 首图标文件夹:继续判定 */ }
    if (isIconView && SBHelper_0x4c364(arg1)) {
        // 文件夹图标:双击打开/单击防连点(0x74528 记录上次 icon,CACurrentMediaTime 间隔判定)
        NSTimeInterval now = CACurrentMediaTime();
        if (sb_lastTappedIcon == arg1) {
            %orig(arg1);
            return;
        }
        sb_lastTappedIcon = arg1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0xef00), dispatch_get_main_queue(), ^{
            sb_lastTappedIcon = nil;
        });
        return; // 吞掉首次点击,等双击
    }
    %orig(arg1);
}
// IMP 0x2cb40 (reconstructed, see analysis/reconstruction/)
- (void)iconTapped:(id)arg1 modifierFlags:(long)arg2 {
    if ([arg1 isKindOfClass:NSClassFromString(@"SBIconView")] && SBHelper_0x4c364(arg1))
        return; // 文件夹图标吞点击(与 8.6 配套)
    %orig(arg1, arg2);
}
// IMP 0x2d8d8 (reconstructed, see analysis/reconstruction/)
- (void)closeFolderAnimated:(BOOL)arg1 withCompletion:(id)arg2 {
    if (arg1) {
        double scale = MIN(2.0, MAX(0.5, sb_homeIconScale)); // fcmp/fccmp 钳制 [0.5,2]
        if (scale != 1.0) sb_folderOpenFlag = YES; // 0x7d969
    }
    %orig(arg1, arg2);
}
// IMP 0x2d990 (reconstructed, see analysis/reconstruction/)
- (void)_closeFolderController:(id)arg1 animated:(BOOL)arg2 withCompletion:(id)arg3 {
    if (arg2) {
        double scale = MIN(2.0, MAX(0.5, sb_homeIconScale));
        if (scale != 1.0) sb_folderOpenFlag = YES;
    }
    %orig(arg1, arg2, arg3);
}
// IMP 0x2da74 (reconstructed, see analysis/reconstruction/)
- (void)openFolderIcon:(id)arg1 location:(long)arg2 animated:(BOOL)arg3 withCompletion:(id)arg4 {
    sb_folderOpenFlag = NO;     // 0x7d969
    sb_zoomUpAnimatorFlag = NO; // 0x7d968
    %orig(arg1, arg2, arg3, arg4);
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G221_SBIconView
%hook SBIconView
// IMP 0x2cc00 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews { %orig; [self _systemBoxBringIconAccessoryToFront]; }
// IMP 0x2cc40 (reconstructed, see analysis/reconstruction/)
- (void)_updateAccessoryViewAnimated:(BOOL)arg1 { %orig(arg1); [self _systemBoxBringIconAccessoryToFront]; }
// IMP 0x2cc80 (reconstructed, see analysis/reconstruction/)
- (void)_updateIconImageViewAnimated:(BOOL)arg1 { %orig(arg1); [self _systemBoxBringIconAccessoryToFront]; }
// IMP 0x2ccc0 (reconstructed, see analysis/reconstruction/)
- (void)_insertIconImageView:(id)arg1 {
    %orig(arg1);
    [self _systemBoxBringIconAccessoryToFront];
}
// IMP 0x2cf78 (reconstructed, see analysis/reconstruction/)
- (double)iconContentScale {
    double orig = %orig;
    double scale = MIN(2.0, MAX(0.5, sb_homeIconScale));
    if (scale == 1.0) return orig;
    id icon = [self icon];
    if (SBHelper_0x3f0f8(icon)) return orig;                    // 小组件不缩放
    id location = SBHelper_0x3f1bc(self);
    BOOL inDock = SBHelper_0x4cbb0(self);
    if (sb_homeIconScaleIgnoreDockIcons && inDock) return orig;
    if (SBHelper_0x4cd0c(self)) {                               // 文件夹图标
        if (SBHelper_0x4a974(location)) return scale;           // 桌面文件夹
        if (SBHelper_0x4cdf0(self)) return orig;                // 文件夹内
        return scale;
    }
    if (sb_homeIconScaleIgnoreFolderIcons && SBHelper_0x4cdf0(self)) return orig;
    return scale;
}
// IMP 0x2d140 (reconstructed, see analysis/reconstruction/)
- (void)setIconContentScale:(double)arg1 { %orig(arg1); [self _systemBoxUpdateHomeIconScale]; }
// IMP 0x2d180 (reconstructed, see analysis/reconstruction/)
- (void)didMoveToSuperview { %orig; [self _systemBoxUpdateHomeIconScale]; }
// IMP 0x2d1c0 (reconstructed, see analysis/reconstruction/)
- (id)contextMenuInteraction:(id)arg1 willDisplayMenuForConfiguration:(id)arg2 animator:(id)arg3 {
    id result = %orig(arg1, arg2, arg3);
    if (SBHelper_0x4cd0c(self)) [self _systemBoxFinalizeFolderIconScaleAfterContextMenu];
    return result;
}
// IMP 0x2d29c (reconstructed, see analysis/reconstruction/)
- (id)contextMenuInteraction:(id)arg1 willEndForConfiguration:(id)arg2 animator:(id)arg3 {
    id result = %orig(arg1, arg2, arg3);
    if (SBHelper_0x4cd0c(self)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self _systemBoxFinalizeFolderIconScaleAfterContextMenu];
            [self _systemBoxUpdateHomeIconScale];
        });
    }
    return result;
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G222_SBIconView
%hook SBIconView
// IMP 0x2d100 (reconstructed, see analysis/reconstruction/)
- (void)_updateIconImageViewAnimated:(BOOL)arg1 { %orig(arg1); [self _systemBoxUpdateHomeIconScale]; }
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G223_SBFolderController
%hook SBFolderController
// IMP 0x2d8c0 (reconstructed, see analysis/reconstruction/)
- (id)_newAnimatorForZoomUp:(BOOL)arg1 {
    sb_zoomUpAnimatorFlag = !arg1; // 0x7d968,eor w8,w2,#1
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=statusBarDateTimeEnabled
%group G224_STUIStatusBarStringView
%hook STUIStatusBarStringView
// IMP 0x2dbec (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 {
    %orig(arg1);
    if (!sb_statusBarDateTimeEnabled) return;
    if (!SBHelper_0x3a698(arg1)) return; // 非时间文本不处理
    SBHelper_0x3a798(self);
    SBHelper_0x3a90c(self);
    SBHelper_0x371a0();
    if ([[self text] length] == 0) return;
    SBHelper_0x3b140(self, NO);
}
// IMP 0x2dcf8 (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 {
    %orig(arg1);
    if (!sb_statusBarDateTimeEnabled) return;
    if ([[self text] length] == 0) return;
    SBHelper_0x3a90c(self);
}
%end
%end

// segment=SpringBoard gate=statusBarDateTimeEnabled
%group G225_STUIStatusBarTimeItem
%hook STUIStatusBarTimeItem
// IMP 0x2dd94 (reconstructed, see analysis/reconstruction/)
- (void)applyUpdate:(id)arg1 toDisplayItem:(id)arg2 {
    %orig(arg1, arg2);
    id view = [arg2 view];
    if (![view isKindOfClass:NSClassFromString(@"STUIStatusBarStringView")]) return;
    if (!sb_stuiTimeStringViews) sb_stuiTimeStringViews = [NSHashTable weakObjectsHashTable];
    [sb_stuiTimeStringViews addObject:view];
    [arg2 _updateComputedTransform];
}
%end
%end

// segment=SpringBoard gate=statusBarDateTimeEnabled
%group G226_STUIStatusBarDisplayItem
%hook STUIStatusBarDisplayItem
// IMP 0x2df40 (reconstructed, see analysis/reconstruction/)
- (void)_updateComputedTransform {
    %orig;
    if (!sb_statusBarDateTimeEnabled) return;
    UIView *view = [self view];
    if (!view) return;
    CGAffineTransform t = CGAffineTransformTranslate([view transform], 0, sb_statusBarDateTimeOffsetY);
    if (!CGAffineTransformEqualToTransform([view transform], t)) [view setTransform:t];
}
%end
%end

// segment=SpringBoard gate=statusBarDateTimeEnabled
%group G227__UIStatusBarStringView
%hook _UIStatusBarStringView
// IMP 0x2e098 (reconstructed, see analysis/reconstruction/)
- (void)setText:(id)arg1 {
    %orig(arg1);
    if (!sb_statusBarDateTimeEnabled) return;
    NSString *text = [self text];
    BOOL isTime = text.length && ([text containsString:@":"] || [text containsString:@"."]) &&
                  [text rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound;
    if (!isTime) { SBHelper_0x3a13c(self, NO); return; }
    if (!sb_dateTimeStringViews) sb_dateTimeStringViews = [NSHashTable weakObjectsHashTable];
    // 保存原始 numberOfLines/adjustsFontSizeToFitWidth 到关联对象(numberWithInteger:/numberWithBool:)
    objc_setAssociatedObject(self, sb_dateTimeOrigLinesKey, @([self numberOfLines]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, sb_dateTimeOrigAdjustsKey, @([self adjustsFontSizeToFitWidth]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sb_dateTimeStringViews addObject:self];
    SBHelper_0x39ba0(self, YES);
    SBHelper_0x36f30();
}
// IMP 0x2e3ac (reconstructed, see analysis/reconstruction/)
- (void)applyStyleAttributes:(id)arg1 {
    %orig(arg1);
    if (!sb_statusBarDateTimeEnabled) return;
    if (![self text].length) return;
    SBHelper_0x39ba0(self, YES);
}
// IMP 0x2e4e0 (reconstructed, see analysis/reconstruction/)
- (void)setTextColor:(id)arg1 {
    %orig(arg1);
    if (!sb_statusBarDateTimeEnabled || !arg1) return;
    SBHelper_0x39ba0(self, YES);
}
%end
%end

// segment=SpringBoard gate=statusBarDateTimeEnabled
%group G228__UIStatusBarTimeItem
%hook _UIStatusBarTimeItem
// IMP 0x2e5c8 (reconstructed, see analysis/reconstruction/)
- (void)applyUpdate:(id)arg1 toDisplayItem:(id)arg2 {
    %orig(arg1, arg2);
    id view = [arg2 view];
    if (![view isKindOfClass:NSClassFromString(@"_UIStatusBarStringView")]) return;
    if (!sb_uiTimeStringViews) sb_uiTimeStringViews = [NSHashTable weakObjectsHashTable];
    [sb_uiTimeStringViews addObject:view];
    [arg2 _updateComputedTransform];
}
%end
%end

// segment=SpringBoard gate=statusBarDateTimeEnabled
%group G229__UIStatusBarDisplayItem
%hook _UIStatusBarDisplayItem
// IMP 0x2e774 (reconstructed, see analysis/reconstruction/)
- (void)_updateComputedTransform {
    %orig;
    if (!sb_statusBarDateTimeEnabled) return;
    UIView *view = [self view];
    if (!view) return;
    CGAffineTransform t = CGAffineTransformTranslate([view transform], 0, sb_statusBarDateTimeOffsetY);
    if (!CGAffineTransformEqualToTransform([view transform], t)) [view setTransform:t];
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G230_CSProminentSubtitleDateView
%hook CSProminentSubtitleDateView
// IMP 0x2e8cc (reconstructed, see analysis/reconstruction/)
- (void)_updateLabel {
    %orig;
    if (!sb_lockDateViews) sb_lockDateViews = [NSHashTable weakObjectsHashTable];
    [sb_lockDateViews addObject:self];
    if (!sb_lockScreenEnglishDateEnabled) return;
    id label = [self textLabel];
    NSString *english = SBHelper_0x4cfa4([[self formatter] date], [[self formatter] timeZone]); // date/formatter/timeZone 取法推断
    if (!english.length) return;
    if (![[label text] isEqualToString:english]) [label setText:english];
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G231_SBFLockScreenDateSubtitleView
%hook SBFLockScreenDateSubtitleView
// IMP 0x2ea90 (reconstructed, see analysis/reconstruction/)
- (void)setString:(id)arg1 {
    if ([self isKindOfClass:NSClassFromString(@"SBFLockScreenDateSubtitleDateView")]) {
        if (!sb_lockDateSubtitleViews) sb_lockDateSubtitleViews = [NSHashTable weakObjectsHashTable];
        [sb_lockDateSubtitleViews addObject:self];
        if (sb_lockScreenEnglishDateEnabled) {
            NSString *english = SBHelper_0x4cfa4([NSDate date], [NSTimeZone localTimeZone]);
            if (english.length) arg1 = english;
        }
    }
    %orig(arg1);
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

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G234_SBChargingSystemApertureElementProvider
%hook SBChargingSystemApertureElementProvider
// IMP 0x2edec (reconstructed, see analysis/reconstruction/)
- (id)powerElementWithBatteryCapacity:(id)arg1 {
    if (sb_hideChargingAlert) return nil;
    return %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G235_SBLockScreenBatteryChargingViewController
%hook SBLockScreenBatteryChargingViewController
- (void)presentWithAnimation:(id)arg1 { // IMP 0x2ee38 orig 0x75700
    if (sb_hideChargingAlert) return;
    %orig(arg1);
}
- (void)showChargeLevelWithBatteryVisible:(id)arg1 { // IMP 0x2ee54 orig 0x75708
    if (sb_hideChargingAlert) return;
    %orig(arg1);
}
%end
%end

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G236_SBUIController
%hook SBUIController
- (void)playChargingChimeIfAppropriate { // IMP 0x2ee70 orig 0x75710
    if (sb_hideChargingAlert) return;
    %orig;
}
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

// segment=SpringBoard gate=showFolderAsFirstIcon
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

// segment=SpringBoard gate=showFolderAsFirstIcon
%group G238_UIStatusBarBatteryPercentItemView
%hook UIStatusBarBatteryPercentItemView
// IMP 0x2ef58 (reconstructed, see analysis/reconstruction/)
- (void)updateForNewData:(id)arg1 actions:(id)arg2 {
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

// segment=SpringBoard gate=showFolderAsFirstIcon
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

// segment=SpringBoard gate=showFolderAsFirstIcon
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
    return rows * columns;
}
%end
%end

// ---- prefschanged 回调(batch5 §15):Phone/Messages->0x17838,Preferences->0x1a1ac,其余->0x19988 ----
static void SBLoadSeparatorPrefs(CFNotificationCenterRef center, void *observer,
                                 CFNotificationName name, const void *object,
                                 CFDictionaryRef userInfo) { // 0x17838
    NSDictionary *d = SBLoadPrefsDict();
    sb_disablePhoneSeparators = SBBool(d, @"disablePhoneSeparators");
    sb_disableMessagesSeparators = SBBool(d, @"disableMessagesSeparators");
}
static void SBPreferencesPrefsChanged(CFNotificationCenterRef center, void *observer,
                                      CFNotificationName name, const void *object,
                                      CFDictionaryRef userInfo) { // 0x1a1ac
    NSDictionary *d = SBLoadPrefsDict();
    sb_hideSettingsScrollIndicators = SBBool(d, @"hideSettingsScrollIndicators");
    dispatch_async(dispatch_get_main_queue(), ^{
        // 刷新设置滚动条(枚举弱表 setHidden:/setAlpha:,细节未展开,近似)
    });
}
static void SBPrefsChanged(CFNotificationCenterRef center, void *observer,
                           CFNotificationName name, const void *object,
                           CFDictionaryRef userInfo) { // 0x19988,1948B
    BOOL oldSilent = sb_silentStatusBarIcon;
    SBLoadPrefs(); // 只重读全局并刷新 UI,不补装 hook(报告 §1.4)
    dispatch_async(dispatch_get_main_queue(), ^{
        for (id v in [sb_batteryPercentViews allObjects]) SBHelper_0x38a7c(v);
        for (id v in [sb_dateTimeStringViews allObjects]) SBHelper_0x39ba0(v, YES);
        for (id v in [sb_stuiTimeStringViews allObjects]) SBHelper_0x3a90c(v);
        if (oldSilent != sb_silentStatusBarIcon) SBXRefreshSilentStatusBarIcon2_2f370();
        // 其余弱表(角标/运行指示点/锁屏日期等)刷新清单未逐项还原(近似)
    });
}

// ---------- %ctor(对应 0xf360;分流/gate 见 main.md §1) ----------
%ctor {
    @autoreleasepool {
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
        BOOL isSpringBoard = [bundleID isEqualToString:@"com.apple.springboard"];
        BOOL isPreferences = [bundleID isEqualToString:@"com.apple.Preferences"];
        BOOL isPhotos = [bundleID isEqualToString:@"com.apple.mobileslideshow"];
        BOOL isPhone = [bundleID isEqualToString:@"com.apple.mobilephone"];
        BOOL isMessages = [bundleID isEqualToString:@"com.apple.MobileSMS"];
        if (!isSpringBoard && !isPreferences && !isPhotos && !isPhone && !isMessages) return;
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
            if (!valid) return;
        }
        if (isPhone || isMessages) {
            sb_isPhoneProcess = isPhone;
            sb_isMessagesProcess = isMessages;
            SBLoadSeparatorPrefs(NULL, NULL, NULL, NULL, NULL); // 0x17838 首次加载
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                SBLoadSeparatorPrefs, CFSTR("com.wkk.systembox.prefschanged"),
                NULL, (CFNotificationSuspensionBehavior)4);
            %init(G12__UICollectionViewListLayoutSectionConfiguration);
            %init(G13_UITableViewCell);
            %init(G14__UICollectionViewListSeparatorView);
            %init(G15__UITableViewCellSeparatorView);
            return;
        }
        SBLoadPrefs();
        if (isSpringBoard && sb_enableFolder4x4) %init(GNew_SBIconListFlowExtendedLayout);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            isPreferences ? SBPreferencesPrefsChanged : SBPrefsChanged,
            CFSTR("com.wkk.systembox.prefschanged"), NULL,
            (CFNotificationSuspensionBehavior)4);
        // SpringBoard 且 silentStatusBarIcon 开:监听静音状态(ctor 0x1706c)
        if (isSpringBoard && sb_silentStatusBarIcon) {
            static int ringerToken = 0;
            notify_register_dispatch("com.apple.springboard.ringerState", &ringerToken,
                dispatch_get_main_queue(), ^(int token) {
                    uint64_t state = 1;
                    notify_get_state(token, &state);
                    sbx_ringerMuted_75768 = (state == 0);
                    SBXRefreshSilentStatusBarIcon2_2f370(); // block 本体推断
                });
            uint64_t state = 1;
            notify_get_state(ringerToken, &state);
            sbx_ringerMuted_75768 = (state == 0); // 0x170c8:cmp 0/cset eq
        }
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
        if ((isSpringBoard || isPreferences) && sb_disableSeparators) {
            %init(G16_UICalloutBarButton);
            %init(G17_UITableViewCell);
            %init(G18__UIAlertControllerInterfaceActionGroupView);
            %init(G19__UICollectionViewListLayoutSectionConfiguration);
            %init(G20__UIInterfaceActionSeparatableSequenceView);
            %init(G21__UIInterfaceActionBlankSeparatorView);
            %init(G22__UIVisualEffectContentView);
        }
        if (isPreferences) {
            %init(G23__UIScrollViewScrollIndicator);
            %init(G24_PSKeyboardNavigationSearchController);
            %init(G25_PSUIPrefsListController);
            %init(G26_UIImage);
        }
        if (isSpringBoard) {
            %init(G27_SBSystemApertureController);
            %init(G28_SBSystemActionPreviewCoordinator);
            %init(G29_SBUIController); // hook 内判 disableLockScreenChargingWake，原版无条件装
            if (sb_notificationNoWakeEnabled) %init(G30_SBNCScreenController); // gate notificationNoWakeEnabled
            if (sb_notificationNoWakeEnabled) %init(G31_SBLockScreenNotificationListController); // gate notificationNoWakeEnabled
            if (sb_silentNotifs) %init(G32_SBNCSoundController); // gate silentNotifs
            if (sb_screenRecordingDND) %init(G33_RPScreenRecorder); // gate screenRecordingDND
            if (sb_disableAppLibrary) %init(G34_SBRootFolderControllerConfiguration); // gate disableAppLibrary
            if (sb_disableAppLibrary) %init(G35_SBRootFolderView); // gate disableAppLibrary
            if (sb_disableAppLibrary) %init(G36_SBIconController); // gate disableAppLibrary
            if (sb_disableTodayView) %init(G37_SBRootFolderControllerConfiguration); // gate disableTodayView
            if (sb_disableTodayView) %init(G38_SBMainDisplayPolicyAggregator); // gate disableTodayView
            if (sb_disableTodayView) %init(G39_SBRootFolderController); // gate disableTodayView
            if (sb_disableTodayView) %init(G40_SBIconController); // gate disableTodayView
            if (sb_disableTodayView) %init(G41_SBHIconManager); // gate disableTodayView
            if (sb_disableTodayViewEditButton) %init(G42_WGShortLookStyleButton); // gate disableTodayViewEditButton
            if (sb_disableAppLibraryPullDown) %init(G43_SBHLibrarySearchController); // gate disableAppLibraryPullDown
            %init(G44_SBSearchGesture);
            if (sb_disableHomeStatusBarLeftPullDown) %init(G45_SBCoverSheetSystemGesturesDelegate); // gate disableHomeStatusBarLeftPullDown
            if (sb_disableHomeStatusBarRightPullDown) %init(G46_SBControlCenterController); // gate disableHomeStatusBarRightPullDown
            if (sb_disableHomeStatusBarRightPullDown) %init(G47_SBGrabberTongue); // gate disableHomeStatusBarRightPullDown
            %init(G48_SBHomeGestureFinalDestinationSwitcherModifier);
            if (sb_disableTodayViewPullDownSearch) %init(G49_SBTodayViewController); // gate disableTodayViewPullDownSearch
            if (sb_disableHomeScreenLongPress || sb_longPressToLock) %init(G50_SBIconController); // gate disableHomeScreenLongPress,longPressToLock
            if (sb_disableOpenProtection) %init(G51_SBIconController); // gate disableOpenProtection
            %init(G52_SBIconView); // 含 %new 阴影/Dock倒影/缩放方法，常驻组直调，必须常驻
            if (sb_disableOpenProtection) %init(G53_SBHIconManager); // gate disableOpenProtection
            if (sb_disableOpenProtection) %init(G54_SBUIController); // gate disableOpenProtection
            if (sb_disableOpenFolderBackground) %init(G55_SBFolderBackgroundView); // gate disableOpenFolderBackground
            %init(G56_SBFolderIconImageView); // 含 %new _systemBoxUpdateFirstAppOverlay，G219 直调，必须常驻
            if (sb_hideOpenFolderTitle) %init(G57_SBFolderView); // gate hideOpenFolderTitle
            if (sb_hideOpenFolderTitle) %init(G58_SBFolderTitleTextField); // gate hideOpenFolderTitle
            if (sb_desktopIconShadow) %init(G59_SBIconView); // gate desktopIconShadow
            if (sb_desktopIconShadow) %init(G60_SBIconListView); // gate desktopIconShadow
            if (sb_desktopIconShadow) %init(G61_SBFloatingDockIconListView); // gate desktopIconShadow
            if (sb_desktopIconShadow) %init(G62_SBFloatingDockSuggestionsViewController); // gate desktopIconShadow
            if (sb_desktopIconShadow) %init(G63_SBFloatingDockView); // gate desktopIconShadow
            if (sb_desktopIconShadow) %init(G64_SBFolderIconZoomAnimator); // gate desktopIconShadow
            %init(G65_SBIconView);
            %init(G66_SBIconImageView);
            %init(G67_MTMaterialView);
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G68_SBIconView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G69_SBHIconManager); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G70_SBIconController); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G71_SBSApplicationShortcutItem); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G72_UIImage); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G73_NCNotificationViewController); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G74_NCNotificationRequestContentProvider); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G75_NCNotificationRequestCoalescingContentProvider); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G76_NCAvatarView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G77_NCBadgedIconView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G78_NCImageBrandingBadge); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G79_NCNotificationShortLookView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G80_NCNotificationLongLookView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G81_NCExpandedPlatterView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G82_NCNotificationContentView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G83_NCNotificationSeamlessContentView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G84_NCNotificationRichContentView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G85_NCDigestMosaicFeaturedNotificationContentView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G86_NCFullScreenStagingBannerView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G87_SBFluidSwitcherSpaceTitleItem); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G88_SBFluidSwitcherSpaceTitleItemController); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G89_SBApplicationBlurContentView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G90_SBIcon); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G91_SBLeafIcon); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G92_SBHClockApplicationIconImageView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G93_SBHCalendarApplicationIcon); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            %init(G94_SBUIController); // 充电亮屏 fallback，hook 内判 disableLockScreenChargingWake // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            %init(G95_SBBacklightController); // 充电亮屏 fallback，hook 内判 disableLockScreenChargingWake // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G96_SBHIconImageCache); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G97_SBFolderIconImageCache); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G98_SBFolderIconImageSharedCache); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if ((sb_changeDesktopIcons || sb_batchChangeDesktopIcons || sb_irregularChangeDesktopIcons)) %init(G99_SBIconImageView); // gate batchChangeDesktopIcons,irregularChangeDesktopIcons
            if (sb_desktopBadgeCustom) %init(G100_SBIconView); // gate desktopBadgeCustom
            if (sb_desktopBadgeCustom) %init(G101_SBSApplicationShortcutItem); // gate desktopBadgeCustom
            if (sb_desktopTextCustom) %init(G102_SBIconLabelImageParametersBuilder); // gate desktopTextCustom
            if (sb_desktopTextCustom) %init(G103_SBIconLabelViewFactory); // gate desktopTextCustom
            if (sb_desktopTextCustom) %init(G104_SBIconLabelViewDefaultFactory); // gate desktopTextCustom
            if (sb_desktopTextCustom) %init(G105_SBIconLabelImage); // gate desktopTextCustom
            if (sb_desktopTextCustom) %init(G106_SBIconLegibilityLabelView); // gate desktopTextCustom
            if (sb_desktopTextCustom) %init(G107_SBIconSimpleLabelView); // gate desktopTextCustom
            if (sb_desktopTextCustom) %init(G108_SBIconSuggestionLabelView); // gate desktopTextCustom
            if (sb_hideBannerNotificationBadges) %init(G109_NCBadgedIconView); // gate hideBannerNotificationBadges
            %init(G110_SBSearchGesture);
            %init(G111_SBRootFolderView);
            if (sb_transparentDock) %init(G112_SBDockView); // gate transparentDock
            if (sb_transparentDock) %init(G113_SBFloatingDockPlatterView); // gate transparentDock
            %init(G114_SBIconListGridLayoutConfiguration);
            if (sb_disableFlashlight) %init(G115_CSQuickActionsViewController); // gate disableFlashlight
            if (sb_disableCamera) %init(G116_CSQuickActionsViewController); // gate disableCamera
            %init(G117_SpringBoard);
            if (sb_disableLockScreenCamera) %init(G118_CSScrollView); // gate disableLockScreenCamera
            if (sb_disableLockScreenTodayView) %init(G119_SBMainDisplayPolicyAggregator); // gate disableLockScreenTodayView
            if (sb_disableLockScreenLongPress) %init(G120_CSCoverSheetViewController); // gate disableLockScreenLongPress
            if (sb_hideLockScreenControlCenterGrabber) %init(G121_CSTeachableMomentsContainerView); // gate hideLockScreenControlCenterGrabber
            if (sb_hideLockScreenControlCenterGrabber) %init(G122_SBControlCenterController); // gate hideLockScreenControlCenterGrabber
            if (sb_hideHomeBar) %init(G123_SBHomeGrabberView); // gate hideHomeBar
            if (sb_hideHomeBar) %init(G124_CSHomeAffordanceView); // gate hideHomeBar
            if (sb_autoDismissFaceID) %init(G125_SBDashBoardLockScreenEnvironment); // gate autoDismissFaceID
            if (sb_autoDismissFaceID) %init(G126_SBUIBiometricResource); // gate autoDismissFaceID
            %init(G127_SBFluidSwitcherViewController); // 含 %new 清除按钮 action，常驻
            if (sb_forceZoomToSystemAperture) %init(G128_SBSwitcherModifier); // gate forceZoomToSystemAperture
            if (sb_magicInteractionAnimation) %init(G129_SBFluidSwitcherAnimationSettings); // gate magicInteractionAnimation
            if (sb_disconnectWiFiBT) %init(G130_BluetoothManager); // gate disconnectWiFiBT
            if (sb_disconnectWiFiBT) %init(G131_WFControlCenterStateMonitor); // gate disconnectWiFiBT
            if (sb_lowPowerOnLock) %init(G132_SBLockScreenManager); // gate lowPowerOnLock
            if (sb_iPadFloatingDockEnabled) %init(G133_SBFloatingDockController); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G134_SBFloatingDockBehaviorAssertion); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G135__SBGridFloorSwitcherModifier); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G136_SBDeckSwitcherModifier); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G137_SBFloatingDockViewController); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G138_SBFloatingDockDefaults); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G139_SBFloatingDockView); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G140_SBIconListView); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G141_SBFloatingDockSuggestionsModel); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G142_SBFloatingDockSuggestionsViewController); // gate iPadFloatingDockEnabled
            if (sb_iPadFloatingDockEnabled) %init(G143_SBRecentDisplayItemsController); // gate iPadFloatingDockEnabled
            if (sb_doubleTapToLock) %init(G144_CSCoverSheetViewController); // gate doubleTapToLock
            if (sb_doubleTapToLock) %init(G145_CSPasscodeViewController); // gate doubleTapToLock
            %init(G146_NCNotificationMasterList);
            %init(G147_NCNotificationStructuredListViewController);
            %init(G148_CSCoverSheetViewController);
            %init(G149_CSPasscodeViewController);
            %init(G150_SBFTapToWakeGestureRecognizer);
            if (sb_iPadCardSwitcherEnabled) %init(G151_UIDevice); // gate iPadCardSwitcherEnabled
            if (sb_iPadCardSwitcherEnabled) %init(G152_SBMainSwitcherControllerCoordinator); // gate iPadCardSwitcherEnabled
            if (sb_iPadCardSwitcherEnabled) %init(G153_SBAppSwitcherSettings); // gate iPadCardSwitcherEnabled
            if (sb_iPadCardSwitcherEnabled) %init(G154_SBFluidSwitcherIconImageContainerView); // gate iPadCardSwitcherEnabled
            %init(G155_SBAppSwitcherScrollView);
            %init(G156_SBFluidSwitcherViewController);
            %init(G157_SBMainSwitcherControllerCoordinator);
            if (sb_noLockAfterRespring) %init(G158_SBBootDefaults); // gate noLockAfterRespring
            if (sb_disableUnlockIconFlyIn) %init(G159_CSCoverSheetTransitionSettings); // gate disableUnlockIconFlyIn
            if (sb_springBoardRestartAnimation) %init(G160_SBHUnlockSettings); // gate springBoardRestartAnimation
            %init(G161_SSScreenCapturer);
            %init(G162_SSDittoRemoteConnection);
            %init(G163__UIStatusBarIndicatorQuietModeItem);
            %init(G164__UIStatusBarDataQuietModeEntry);
            %init(G165_SBRingerControl);
            %init(G166_UIStatusBar_Base);
            %init(G167_STUIStatusBarIndicatorRingerSilenceItem);
            %init(G168_STUIStatusBar);
            %init(G169_STUIStatusBarIndicatorQuietModeItem);
            %init(G170_STUIStatusBarCellularNetworkTypeView);
            %init(G171_STUIStatusBarStringView);
            %init(G172_STUIStatusBarWifiSignalView);
            %init(G173_STUIStatusBarCellularNetworkTypeView);
            %init(G174_STUIStatusBarStringView);
            %init(G175__UIStatusBar);
            %init(G176__UIStatusBarWifiItem);
            %init(G177__UIStatusBarCellularItem);
            %init(G178__UIStatusBarCellularNetworkTypeView);
            %init(G179__UIStatusBarStringView);
            if (sb_hideVPNFlyInAnimation) %init(G180__UIStatusBarIndicatorVPNItem); // gate hideVPNFlyInAnimation
            if (sb_hideVPNFlyInAnimation) %init(G181_STUIStatusBarItem); // gate hideVPNFlyInAnimation
            if (sb_hidePrivacyIndicators) %init(G182_SBRecordingIndicatorViewController); // gate hidePrivacyIndicators
            if (sb_hidePrivacyIndicators) %init(G183_SBSensorActivityAttribution); // gate hidePrivacyIndicators
            if (sb_hidePrivacyIndicators) %init(G184_CCUISensorAttributionCompactControl); // gate hidePrivacyIndicators
            if (sb_hidePrivacyIndicators) %init(G185_CCUIHeaderPocketView); // gate hidePrivacyIndicators
            if (sb_hideLocationIcon) %init(G186__UIStatusBarIndicatorLocationItem); // gate hideLocationIcon
            if (sb_hideLocationIcon) %init(G187_STUIStatusBarIndicatorLocationItem); // gate hideLocationIcon
            if (sb_hideStatusBarBreadcrumb) %init(G188_SBDeviceApplicationSceneStatusBarBreadcrumbProvider); // gate hideStatusBarBreadcrumb
            if (sb_touch3DAcceleration) %init(G189_UIContextMenuInteraction); // gate touch3DAcceleration
            %init(G190_CCUIContinuousSliderView);
            %init(G191_CCUIContinuousSliderView);
            %init(G192_SBCoverSheetPrimarySlidingViewController);
            if (sb_hideAllBadges) %init(G193_SBDarkeningImageView); // gate hideAllBadges
            if (sb_hideAllBadges) %init(G194_SBIconBadgeView); // gate hideAllBadges
            if (sb_desktopBadgeTint || sb_desktopBadgeCustom) %init(G195_SBIconBadgeView); // gate desktopBadgeTint,desktopBadgeCustom
            if (sb_desktopBadgeTint || sb_desktopBadgeCustom) %init(G196_SBIcon); // gate desktopBadgeTint,desktopBadgeCustom
            if (sb_runIndicatorEnabled) %init(G197_SBIconListView); // gate runIndicatorEnabled
            if (sb_runIndicatorEnabled) %init(G198_SBIconView); // gate runIndicatorEnabled
            if (sb_hideHomePageDots) %init(G199_SBFolderView); // gate hideHomePageDots
            if (sb_hideHomePageDots) %init(G200_SBRootFolderView); // gate hideHomePageDots
            if (sb_hideHomePageDots) %init(G201_SBFolderScrollAccessoryView); // gate hideHomePageDots
            %init(G202_SBHIconManager);
            %init(G203_SBIconController);
            %init(G204_SBHWidgetContainerView);
            %init(G205_SBHWidgetWrapperView);
            %init(G206_SBHWidgetWrapperViewController);
            %init(G207_SBIconLegibilityLabelView);
            %init(G208_SBIconSimpleLabelView);
            %init(G209_SBIconDotLabelAccessoryView);
            %init(G210_SBUIController);
            %init(G211_SBFolderController);
            if (sb_gracefulCloseFolder) %init(G212_SBFolderContainerView); // gate gracefulCloseFolder
            if (sb_disableBlurredFolderIcons) %init(G213_SBHIconManager); // gate disableBlurredFolderIcons
            if (sb_saveIconLayout) %init(G214_SBDefaultIconModelStore); // gate saveIconLayout
            if (sb_enableFolder4x4) %init(G215_SBIconListFlowLayout); // gate enableFolder4x4
            if (sb_enableFolder4x4) %init(G216_SBFloatyFolderView); // gate enableFolder4x4
            if (sb_enableFolder4x4) %init(G217_SBFolderBackgroundView); // gate enableFolder4x4
            if (sb_enableFolder4x4) %init(G218__SBIconGridWrapperView); // gate enableFolder4x4
            if (sb_showFolderAsFirstIcon || sb_homeIconScale != 1.0) %init(G219_SBFolderIconImageView); // gate showFolderAsFirstIcon
            if (sb_showFolderAsFirstIcon || sb_homeIconScale != 1.0) %init(G220_SBHIconManager); // gate showFolderAsFirstIcon
            if (sb_showFolderAsFirstIcon || sb_homeIconScale != 1.0) %init(G221_SBIconView); // gate showFolderAsFirstIcon
            if (sb_showFolderAsFirstIcon || sb_homeIconScale != 1.0) %init(G222_SBIconView); // gate showFolderAsFirstIcon
            if (sb_showFolderAsFirstIcon || sb_homeIconScale != 1.0) %init(G223_SBFolderController); // gate showFolderAsFirstIcon
            if (sb_statusBarDateTimeEnabled) %init(G224_STUIStatusBarStringView); // gate statusBarDateTimeEnabled
            if (sb_statusBarDateTimeEnabled) %init(G225_STUIStatusBarTimeItem); // gate statusBarDateTimeEnabled
            if (sb_statusBarDateTimeEnabled) %init(G226_STUIStatusBarDisplayItem); // gate statusBarDateTimeEnabled
            if (sb_statusBarDateTimeEnabled) %init(G227__UIStatusBarStringView); // gate statusBarDateTimeEnabled
            if (sb_statusBarDateTimeEnabled) %init(G228__UIStatusBarTimeItem); // gate statusBarDateTimeEnabled
            if (sb_statusBarDateTimeEnabled) %init(G229__UIStatusBarDisplayItem); // gate statusBarDateTimeEnabled
            %init(G230_CSProminentSubtitleDateView); // hook 内判 lockScreenEnglishDateEnabled // gate showFolderAsFirstIcon
            %init(G231_SBFLockScreenDateSubtitleView); // hook 内判 lockScreenEnglishDateEnabled // gate showFolderAsFirstIcon
            if (sb_hideLowBatteryAlert) %init(G232_SBAlertItemsController); // gate hideLowBatteryAlert
            if (sb_hideLowBatteryAlert) %init(G233_SBLowPowerAlertItem); // gate hideLowBatteryAlert
            if (sb_hideChargingAlert) %init(G234_SBChargingSystemApertureElementProvider); // gate showFolderAsFirstIcon
            if (sb_hideChargingAlert) %init(G235_SBLockScreenBatteryChargingViewController); // gate showFolderAsFirstIcon
            if (sb_hideChargingAlert || (sb_fakeBatteryPercent >= 1 && sb_fakeBatteryPercent <= 100)) %init(G236_SBUIController); // gate showFolderAsFirstIcon
            if (sb_fakeBatteryPercent >= 1 && sb_fakeBatteryPercent <= 100) %init(G237__UIStatusBarDataBatteryEntry); // gate showFolderAsFirstIcon
            if (sb_fakeBatteryPercent >= 1 && sb_fakeBatteryPercent <= 100) %init(G238_UIStatusBarBatteryPercentItemView); // gate showFolderAsFirstIcon
            if (sb_fakeBatteryPercent >= 1 && sb_fakeBatteryPercent <= 100) %init(G239_UIDevice); // gate showFolderAsFirstIcon
            if (sb_fakeBatteryPercent >= 1 && sb_fakeBatteryPercent <= 100) %init(G240_BCBatteryDevice); // gate showFolderAsFirstIcon
        }
    }
}
