// Tweak.x — SystemX (com.wkk.systembox 1.5-8end) 主 dylib SystemBox.dylib arm64e 逆向重构
// 522 个 hook + 13 个 %new + 15 个新增类,补全见 analysis/reconstruction/batch1-5;
// 标「近似/低」者为结构级重构,个别 selector 名/区域判定仍为推断(见各处注释)。
// 特别保留:录屏勿扰只判任意专注 isActive(原版 bug,勿改)。
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <AudioToolbox/AudioToolbox.h>
#import <dlfcn.h>
#import <notify.h>
#import <fishhook/fishhook.h>
#import <math.h>
#import <limits.h>
#import <fcntl.h>
#import <unistd.h>
#import <stdio.h>
#import <mach-o/dyld.h>
#import <string.h>


// libroothide 的 jbroot(NSString*) 为 C++ 符号 __Z6jbrootP8NSString(0x4dbb0);
// 本工程 Makefile 未链 libroothide,故 dlsym 动态解析(已加载时语义同原版,未加载返回 nil)。
static NSString *SBJBRootPath(NSString *path) {
    // 自身 dylib 就在当前 jbroot 内,dladdr 路径推导优先(与设置页同一套,
    // 保证两边读写同一份偏好文件);dlsym jbroot 可能指向残留 jbroot
    {
        Dl_info info;
        if (dladdr((void *)SBJBRootPath, &info) && info.dli_fname) {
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
    {
        typedef NSString *(*SBJBRootFn)(NSString *);
        static SBJBRootFn fn;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            fn = (SBJBRootFn)dlsym(RTLD_DEFAULT, "__Z6jbrootP8NSString");
        });
        if (fn) { NSString *r = fn(path); if (r.length) return r; }
    }
    // libroothide 未预加载时扫描 RootHide 随机 jbroot 目录兜底
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    // 与设置页 jbroot() 兜底一致:排序后取第一个已存在候选,避免两边选到
    // 不同残留 jbroot、读写的不是同一份偏好文件
    NSArray *entries = [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:bundleDir error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in entries) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *candidate = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:path];
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate])
            return candidate;
    }
    return nil;
}

// 析构中对象不能建 weak 引用:weak_register_no_lock 会直接 abort。
// SBIconView dealloc -> setIcon:animated: -> setCustomIconImageViewController:
// 链路里会触发 Dock 倒影调度对正在析构的 iconView 建 __weak,实机崩溃实锤。
// 所有建 weak / 弱表 addObject / 关联对象写入 / addSubview 的入口先查此守卫。
static BOOL SBXObjectIsDeallocating(id obj) {
    if (!obj || ![NSThread isMainThread]) return YES; // UIKit 入口应在主线程,非主线程直接放弃更新
    SEL sel = NSSelectorFromString(@"_isDeallocating");
    if ([obj respondsToSelector:sel])
        return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
    return YES; // 私有方法不存在时 fail-closed:少刷新一次远好于崩 SpringBoard
}
static void SBXSetWeak(id __weak *slot, id obj) {
    *slot = SBXObjectIsDeallocating(obj) ? nil : obj;
}

// __const double 真值:2026-12-31 从原包 com.wkk.systembox_1.5-8-23end deb 解出
// SystemBox.dylib arm64e slice(base 0x80000,__TEXT,__const addr=offset=0x5b0e8,size 0x1a8)
// 逐 8 字节读回;模糊半径为 __DATA_CONST,__objc_doubleobj 对象 0x6cec8 的值槽(+8)=3.0。
static const double SBConst_0x5b0e8 = 900.0;   // 下滑呈现速度阈值
static const double SBConst_0x5b0f0 = -900.0;  // 上滑呈现速度阈值
static const double SBConst_0x5b110 = 0.01;    // alpha 阈值
static const double SBConst_0x5b158 = 9999.0;  // unlockZoomScale 最大缩放
static const double SBConst_0x5b1b8 = 450.0;   // folderSize 宽度

// Dock 倒影关联对象 key(helper 0x3fa28/0x3fd04 与 %new 共用同一对 key)
static const void *kSBDockReflectionUltraClearKey = &kSBDockReflectionUltraClearKey;

// 手势 recognizer 全局(0x743a8/0x743b0/0x743b8 实测,0x743c0/0x743c8 相邻槽推断);
// 安装 helper(SBXInstallTapGestureOnView)写入,新增类 shouldBegin/handle 以指针相等校验,
// 全局为空(其它路径安装)时不拦截,避免与已展开 helper 未写全局的现状冲突。
static id sbx_twoFingerClearGesture_743b8;

// ---- reconstruction declarations (batch1-3, helper prototypes) ----
// ---- 本批新增声明（进程/状态全局）----
static BOOL sb_dndWasActiveBeforeRecording;  // 0x75898
static BOOL sb_dndAssertionTaken;            // 0x75899
static NSString *sb_dndModeBeforeRecording; // 录屏前专注模式标识,停止后恢复

// ---- 内部 helper 原型（命名为语义推断,地址为反汇编实址）----
BOOL SBIsDNDActive(void);                                       // 0x3cd54
id SBValueForIvar(id object, const char *ivarName);             // 0x3ce44
NSArray *SBOpenProtectionShortcutItems(NSArray *items, id iconView); // 0x3d198
NSString *SBOpenProtectionKeyForIconView(id iconView);          // 0x3d458
BOOL SBIsOpenProtectionEnabledForKey(NSString *key);            // 0x3d784
NSString *SBOpenProtectionKeyForFolderIcon(id folderIcon);      // 0x3d868
BOOL SBHandleOpenProtectionShortcutItem(id item, id iconView);  // 0x3dd4c
void SBOpenProtectionHaptic(void);                              // 0x3e254
BOOL SBIsApplicationOpenProtected(id application);              // 0x3e2bc
BOOL SBIsWidgetIcon(id icon);                                   // 0x3f0f8
NSString *SBIconLocationForIconView(id iconView);               // 0x3f1bc
id SBEnsureDockReflectionView(id iconView, const void *key);    // 0x3fa28
void SBLayoutDockReflection(id reflectionView, id iconView, id imageView,
                            UIImage *image, BOOL enabled, double spacingOffset,
                            double expand); // 0x3fd04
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
BOOL SBIsRootLocation(NSString *location);                      // 0x4a974
BOOL SBIsHomeOrFolderLocation(NSString *location);              // 0x3f330
BOOL SBIsFolderLocation(NSString *location);                    // 0x4cdf0
// SBIconImageInfo：4×double(d0-d3)，字段名近似
typedef struct { CGSize size; CGFloat scale; CGFloat continuousCornerRadius; } SBIconImageInfo;

// 状态全局（地址为原二进制 vmaddr）
static __thread NSInteger sbx_chargingWakeDepth;      // TLS 0x74330
static __thread NSInteger sbx_cardSwitcherDepth;      // TLS 0x74348
static BOOL sbx_passcodeVisible_75778;                // 0x75778
static __weak id sbx_coverSheetVC2_743f8;
static __weak id sbx_notifListVC_74400, sbx_masterList_74408;

// 关联对象 key（原为静态地址/selector 指针）
static const void *kSBXSectionIdentifierKey_742e8 = &kSBXSectionIdentifierKey_742e8;
static const void *kSBXBundleIdentifierKey_742f8 = &kSBXBundleIdentifierKey_742f8;

// __const double(真值已从原包 arm64e slice __const 读回,定义见下方 extern 定义段)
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
void SBXInstallTwoFingerClearOnView_375a4(UIView *view);
void SBXRemoveTwoFingerClear_37798(id vc);
static NSHashTable *sb_batteryPercentViews; // 0x74448:弱引用表(UIStatusBarBatteryPercentItemView)
static id sb_lastTappedIcon;           // 0x74528:上次点击的 icon(iconTapped 防连点)
static BOOL sb_zoomUpAnimatorFlag;     // 0x7d968:_newAnimatorForZoomUp: 写入 !arg
static BOOL sb_folderOpenFlag;         // 0x7d969:openFolderIcon: 清零
// 状态栏数据(0x47xxx-0x49xxx)
// 角标/标签
static void SBHelper_0x390d8(id sliderView);                 // 控制中心滑杆百分比标签(968B,串 '%ld%%')
static void SBHelper_0x3e4c4(UIView *v);                     // 隐藏视图:setHidden:YES/setAlpha:0/setUserInteractionEnabled:NO(116B)
static id   SBHelper_0x3f1bc(id iconView);                   // 取 icon 位置枚举(numberWithInteger:,372B)
static BOOL SBHelper_0x3f330(id location);                   // location 为 Root/Folder(212B)
static void SBHelper_0x4a368(id containerView);              // 小组件容器标签隐藏(184B)
// 文件夹/图标布局
static void SBHelper_0x4a730(id containerView);              // 优雅关闭文件夹:装 tap 手势(364B)
static BOOL SBHelper_0x4a974(id location);                   // location 含 SBIconLocationRoot(124B)
static NSMutableDictionary *SBHelper_0x4afa8(void);          // 读图标布局 plist 字典(220B)
static BOOL SBHelper_0x4b084(NSDictionary *dict);            // 写图标布局 plist(252B)
static BOOL SBHelper_0x4cd0c(id iconView);                   // 文件夹图标判定(isFolderIcon/icon,228B)
static BOOL SBHelper_0x4cdf0(id iconView);                   // location 为 SBIconLocationFolder(124B)
// 状态栏电量
static void SBHelper_0x3855c(id batteryView);                // 电量视图刷新(setNeedsDisplay/Layout,164B)
static void SBHelper_0x38a7c(id batteryView);                // 伪装电量文本刷新('%d%%',252B)
static void SBHelper_0x38cc8(id folderIconImageView, BOOL flag); // 文件夹图标 crossfade 子视图处理(352B)
static NSInteger SBHelper_0x4d128(NSInteger percent); // 返回原 percent 整数,写 NSString* 会被 ARC retain        // stringWithFormat:@"%ld%%"(116B;多处调用后丢弃返回值)

// ---------- 偏好全局(地址见 main.md §2) ----------
static BOOL sb_allowSelectAll; // allowSelectAll default=NO global=0x75848
static BOOL sb_controlCenterPercentEnabled; // controlCenterPercentEnabled default=NO global=0x757cd
static BOOL sb_disableLockScreenChargingWake; // disableLockScreenChargingWake default=NO global=0x757c9
static BOOL sb_disableLockScreenTodayView; // disableLockScreenTodayView default=NO global=0x74e70
static BOOL sb_disableOpenProtection; // disableOpenProtection default=NO global=0x748c8
static BOOL sb_disableSwipeUp; // disableSwipeUp default=NO global=0x7584a
static BOOL sb_disableTodayViewEditButton; // disableTodayViewEditButton default=NO global=0x747c8
static BOOL sb_dockReflectionUltraClearEnabled; // dockReflectionUltraClearEnabled default=NO global=0x746d6
static double sb_dockReflectionUltraClearSpacingOffset; // dockReflectionUltraClearSpacingOffset default=0 global=0x75838
static BOOL sb_enableFolder4x4; // enableFolder4x4 default=NO global=0x75580
static int sb_fakeBatteryPercent; // fakeBatteryPercent default=0 global=0x746d0
static double sb_folderPreviewIconScale; // folderPreviewIconScale default=0.85 global=0x74268
static BOOL sb_gracefulCloseFolder; // gracefulCloseFolder default=NO global=0x75528
static BOOL sb_hideBannerNotificationBadges; // hideBannerNotificationBadges default=NO global=0x74dc8
static BOOL sb_hideForYouTab; // hideForYouTab default=NO global=0x75846
static BOOL sb_hideOneUpScrubber; // hideOneUpScrubber default=NO global=0x75844
static BOOL sb_hidePeopleAndPlaces; // hidePeopleAndPlaces default=NO global=0x75847
static BOOL sb_hideSearchTab; // hideSearchTab default=NO global=0x75845
static BOOL sb_hideDesktopSearchPill; // hideDesktopSearchPill default=NO
static BOOL sb_hideZoomLevelControl; // hideZoomLevelControl default=NO global=0x7584b
static double sb_lockScreenBottomCornerRadius; // lockScreenBottomCornerRadius default=60 global=0x74228
static BOOL sb_lockScreenBottomCornersEnabled; // lockScreenBottomCornersEnabled default=NO global=0x757ce
static BOOL sb_lockScreenTimeSeconds; // lockScreenTimeSeconds default=NO
static BOOL sb_magSafeChargingAnimation; // magSafeChargingAnimation default=NO
static BOOL sb_brightnessEnhanceEnabled; // brightnessEnhanceEnabled default=NO
static BOOL sbx_springBoardLaunched; // applicationDidFinishLaunching 后才置真,ctor 早期禁止触碰 UIKit 显示模块
static void SBXRefreshBrightnessEnhance(void);
static BOOL sb_pipHookEnabled; // pipHookEnabled default=NO
static BOOL sb_fiveGAEnabled; // fiveGAEnabled default=NO
static BOOL sb_kbDefaultEnabled = YES; // 原 KBDefault 无开关常开;沙盒读不到门控时默认开,显式关才关
static BOOL sb_photoHideEnabled; // photoHideEnabled default=NO
static BOOL sb_noLockAfterRespring; // noLockAfterRespring default=NO
static BOOL sb_markAlbumsAsNotUserCreated; // markAlbumsAsNotUserCreated default=NO global=0x75842
static BOOL sb_saveIconLayout; // saveIconLayout default=NO global=0x75568
static BOOL sb_screenRecordingDND; // screenRecordingDND default=NO global=0x74720
static BOOL sb_touch3DAcceleration; // touch3DAcceleration default=NO global=0x75318
static BOOL sb_twoFingerDoubleTapClearNotifications; // twoFingerDoubleTapClearNotifications default=NO global=0x7445e
static BOOL sb_unlockZoomScale; // unlockZoomScale default=NO global=0x75849
// FolderPro 移植四项(机制逆向自 com.sini921.folderpro 0.0.1-39,干净自写)
static BOOL sb_widgetMultiItemDrag; // widgetMultiItemDrag default=NO
static BOOL sb_folderMultiItemDrag; // folderMultiItemDrag default=NO
static BOOL sb_folderExpandedTitleEnabled; // folderExpandedTitleEnabled default=NO
static NSInteger sb_folderExpandedTitleMode; // 0=隐藏展开标题 1=自定展开标题
static BOOL sb_disableAppLibrary; // disableAppLibrary default=NO
static BOOL sb_hideFolderTitleBackground; // hideFolderTitleBackground default=NO

// ---------- 偏好读取(对应 0x36148/0x36564/0x365bc/0x36870/0x368e8/0x17aec) ----------
static NSDictionary *SBLoadPrefsDict(void) {
    // 相册是沙盒进程:jbroot 偏好文件多半读不到,只能经 cfprefsd 读域;
    // 参考包(相册优化)无偏好门控、ctor 直接 hook 才生效。相册内改为
    // 域+文件合并(文件可读时以文件为准,设置页双写两边一致),且 hook
    // 调用时限频重读,避免 ctor 时读到旧值后整进程失效。
    if ([[NSBundle mainBundle].bundleIdentifier
            isEqualToString:@"com.apple.mobileslideshow"]) {
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        CFPreferencesAppSynchronize(CFSTR("com.wkk.systembox"));
        CFArrayRef keys = CFPreferencesCopyKeyList(CFSTR("com.wkk.systembox"),
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (keys) {
            NSDictionary *d = CFBridgingRelease(CFPreferencesCopyMultiple(keys,
                CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost));
            if ([d isKindOfClass:[NSDictionary class]])
                [dict addEntriesFromDictionary:d];
            CFRelease(keys);
        }
        NSString *plistPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        NSString *jbPath = SBJBRootPath(plistPath);
        if (jbPath.length) [paths addObject:jbPath];
        [paths addObject:[@"/var/jb" stringByAppendingString:plistPath]];
        // PhotoX 原包相册内直读 jbroot 文件已证明可通;RootHide 随机目录扫描兜底
        for (NSString *entry in [[NSFileManager defaultManager]
                contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
            if (![entry hasPrefix:@".jbroot-"]) continue;
            [paths addObject:[[@"/var/containers/Bundle/Application"
                stringByAppendingPathComponent:entry]
                stringByAppendingString:plistPath]];
        }
        [paths addObject:plistPath];
        for (NSString *path in paths) {
            NSDictionary *fileDict = [NSDictionary dictionaryWithContentsOfFile:path];
            if ([fileDict isKindOfClass:[NSDictionary class]])
                return fileDict; // 文件为准,不与域旧值合并
        }
        return dict;
    }
    // 设置页只读写 jbroot 下这一份 plist;它存在时以它为准,不再与 CFPreferences/
    // suite/残留 jbroot 旧文件合并——合并会让旧文件里已删/已关的键的
    // 固化残留值复活,界面显示关、tweak 却读到开,表现为无法锁屏等。
    // 文件不存在时才走下面的合并兜底。
    {
        NSString *plistPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
        NSString *currentPath = SBJBRootPath(plistPath);
        if (!currentPath.length) {
            const char *(*jbrootFn)(const char *) =
                (const char *(*)(const char *))dlsym(RTLD_DEFAULT, "jbroot");
            if (jbrootFn) {
                const char *converted = jbrootFn([plistPath fileSystemRepresentation]);
                if (converted) currentPath = [NSString stringWithUTF8String:converted];
            }
        }
        if (currentPath.length) {
            NSDictionary *current = [NSDictionary dictionaryWithContentsOfFile:currentPath];
            if ([current isKindOfClass:[NSDictionary class]]) return current;
        }
    }
    {
        // 当前 jbroot 文件不存在时,扫描全部残留 jbroot 候选:排序后第一个
        // 可读 plist 作为唯一来源,不与 CFPreferences/suite 合并(合并会让
        // 旧键复活,双阴影只剩一个生效)
        NSString *bundleDir = @"/var/containers/Bundle/Application";
        NSArray *entries = [[[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:bundleDir error:nil]
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *entry in entries) {
            if (![entry hasPrefix:@".jbroot-"]) continue;
            NSString *candidate = [[bundleDir stringByAppendingPathComponent:entry]
                stringByAppendingString:@"/var/mobile/Library/Preferences/com.wkk.systembox.plist"];
            NSDictionary *candidateDict = [NSDictionary dictionaryWithContentsOfFile:candidate];
            if ([candidateDict isKindOfClass:[NSDictionary class]]) return candidateDict;
        }
    }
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
    // 兜底合并时 CFPreferences 最后覆盖:设置页双写文件+域,域经 cfprefsd
    // 是沙盒进程(相册)唯一能读到的新鲜来源,不能被残留文件旧值盖掉
    {
        CFPreferencesAppSynchronize(CFSTR("com.wkk.systembox"));
        CFArrayRef keys = CFPreferencesCopyKeyList(CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (keys) { NSDictionary *d = CFBridgingRelease(CFPreferencesCopyMultiple(keys, CFSTR("com.wkk.systembox"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
            if (d) [dict addEntriesFromDictionary:d]; CFRelease(keys); }
    }
    return dict;
}
static BOOL SBBool(NSDictionary *d, NSString *k) { id v=d[k]; return ([v isKindOfClass:[NSNumber class]]||[v isKindOfClass:[NSString class]]) ? [v boolValue] : NO; } // 类型守卫:损坏 plist 的数组/字典值 boolValue 会抛异常崩 SpringBoard
// 沙盒进程(相册/第三方App/设置)读不到 jbroot 偏好文件,cfprefsd 也拒绝
// 跨域读 com.wkk.systembox,开关门控恒 NO 是相册/输入法/OLED 全失效根因。
// Darwin notify state 跨沙盒可读:SpringBoard/设置页发布开关位掩码,
// 沙盒侧读掩码覆盖。bit63 为有效位,0 表示从未发布。
static NSArray<NSString *> *SBXGateKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[@"allowSelectAll", @"autoLockEnabled",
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
            @"appStoreAdEnabled", @"noCShareEnabled", @"batmanEnabled", @"filesBrowsingOnlyEnabled", @"rippleEnabled", @"silkCursorEnabled", @"lensLockEnabled", @"alarmSearchEnabled", @"hideUpdateEraseEnabled", @"recordAnywhereEnabled",
            @"tvLockEnabled", @"slideshowProgressEnabled", @"avPhotosPiPEnabled", @"resumeRecEnabled", @"moreLinesNotificationsEnabled", @"removeWidgetBGEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"allowNetworkEnabled", @"quickAppsKillEnabled", @"notesReadOnlyEnabled", @"swipeSelectionEnabled", @"storageAppCountEnabled", @"allowLocationOnceEnabled", @"ccMuteModuleEnabled", @"oledDarkModeEnabled", @"psCameraEnabled", @"autoScrollEnabled", @"recorderBubbleEnabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled"];
    });
    return keys;
}
static void SBXPublishGateMask(NSDictionary *d) {
    uint64_t mask = (uint64_t)1 << 63;
    NSArray<NSString *> *keys = SBXGateKeys();
    for (NSUInteger i = 0; i < keys.count && i < 63; i++)
        if (SBBool(d, keys[i])) mask |= (uint64_t)1 << i;
    // notify state 只在存在注册时存活:发布后立即 cancel 会让状态当场
    // 销毁,晚启动的沙盒进程读到 0,门控恒关(相册/输入法/OLED/Safari
    // 全失效根因)。token 必须进程级静态持有永不 cancel,SpringBoard
    // 常驻天然做持有者。
    static int maskToken = -1;
    if (maskToken == -1 &&
        notify_register_check("com.wkk.systembox.gates", &maskToken) != NOTIFY_STATUS_OK)
        maskToken = -1;
    if (maskToken != -1) {
        notify_set_state(maskToken, mask);
        notify_post("com.wkk.systembox.gates");
    }
    // 单键状态供独立 .m 模块(OLED/Safari)直读
    static int gateTokens[80];
    static BOOL gateTokensInit = NO;
    if (!gateTokensInit) { for (int i = 0; i < 80; i++) gateTokens[i] = -1; gateTokensInit = YES; }
    NSArray<NSString *> *gateKeys = @[@"kbDefaultEnabled", @"oledKeyboardEnabled",
                                      @"safariDownloadClearEnabled",
                                      @"internalStorageEnabled",
                                      @"appStoreAdEnabled", @"noCShareEnabled",
                                      @"batmanEnabled", @"filesBrowsingOnlyEnabled",
                                      @"rippleEnabled", @"silkCursorEnabled",
                                      @"lensLockEnabled", @"alarmSearchEnabled",
                                      @"hideUpdateEraseEnabled",
                                      @"recordAnywhereEnabled",
                                      @"tvLockEnabled", @"slideshowProgressEnabled", @"avPhotosPiPEnabled", @"resumeRecEnabled", @"moreLinesNotificationsEnabled", @"removeWidgetBGEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"allowNetworkEnabled", @"quickAppsKillEnabled", @"notesReadOnlyEnabled", @"swipeSelectionEnabled", @"storageAppCountEnabled", @"allowLocationOnceEnabled", @"ccMuteModuleEnabled", @"oledDarkModeEnabled", @"psCameraEnabled", @"autoScrollEnabled", @"recorderBubbleEnabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled"];
    for (NSUInteger i = 0; i < gateKeys.count; i++) {
        NSString *name = [@"com.wkk.systembox.gate." stringByAppendingString:gateKeys[i]];
        if (gateTokens[i] == -1 &&
            notify_register_check(name.UTF8String, &gateTokens[i]) != NOTIFY_STATUS_OK)
            gateTokens[i] = -1;
        if (gateTokens[i] != -1) {
            BOOL mmDefaultOff = (i == 3) || [@[@"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled"] containsObject:gateKeys[i]];
            // 缺键默认开不发布:旧版缺键发 2 会覆盖设置页刚发布的显式关
            // (state=1),关开关后功能仍生效。未发布 state=0 读者默认开。
            if (!d[gateKeys[i]] && !mmDefaultOff) continue;
            notify_set_state(gateTokens[i], (d[gateKeys[i]] ? SBBool(d, gateKeys[i]) : !mmDefaultOff) ? 2 : 1);
            notify_post(name.UTF8String);
        }
    }
}
static BOOL SBXReadGateMask(uint64_t *outMask) {
    static int token = -1;
    if (token == -1 &&
        notify_register_check("com.wkk.systembox.gates", &token) != NOTIFY_STATUS_OK)
        token = -1;
    uint64_t state = 0;
    if (token != -1 &&
        notify_get_state(token, &state) == NOTIFY_STATUS_OK &&
        (state & ((uint64_t)1 << 63))) {
        if (outMask) *outMask = state;
        return YES;
    }
    return NO;
}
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
// SpringBoard 无沙盒:把偏好镜像进 CFPreferences 域,相册等沙盒进程经
// cfprefsd 读域拿到新鲜值(设置页双写在 Preferences 沙盒里可能被 cfprefsd 拒)
// 偏好白名单:已删功能的旧键不镜像进域并从域里 prune,防残留复活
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
            @"tvLockEnabled", @"slideshowProgressEnabled", @"avPhotosPiPEnabled", @"resumeRecEnabled", @"moreLinesNotificationsEnabled", @"removeWidgetBGEnabled", @"removeWidgetBGMaterialEnabled", @"removeWidgetBGDarkEnabled", @"allowNetworkEnabled", @"quickAppsKillEnabled", @"notesReadOnlyEnabled", @"swipeSelectionEnabled", @"storageAppCountEnabled", @"allowLocationOnceEnabled", @"ccMuteModuleEnabled", @"oledDarkModeEnabled", @"psCameraEnabled", @"autoScrollEnabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled"]];
    });
    return keys;
}
static void SBMirrorPrefsToDomain(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return;
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if (![bundleID isEqualToString:@"com.apple.springboard"]) return;
    CFStringRef domain = CFSTR("com.wkk.systembox");
    NSSet<NSString *> *whitelist = SBXPrefWhitelist();
    NSMutableDictionary *filtered = [NSMutableDictionary dictionary];
    for (NSString *key in d)
        if ([whitelist containsObject:key]) filtered[key] = d[key];
    // 域有文件无(或不在白名单)的键一并删除:双写只增不删会让已关/已删
    // 功能的旧值留在域里,沙盒进程读到残留
    NSMutableArray<NSString *> *keysToRemove = [NSMutableArray array];
    CFArrayRef domainKeys = CFPreferencesCopyKeyList(domain,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (domainKeys) {
        for (NSString *key in (__bridge NSArray *)domainKeys)
            if (!filtered[key]) [keysToRemove addObject:key];
        CFRelease(domainKeys);
    }
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)filtered,
        keysToRemove.count ? (__bridge CFArrayRef)keysToRemove : NULL,
        domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!CFPreferencesAppSynchronize(domain)) {
        NSLog(@"[SystemBox] CFPreferences synchronize failed, retrying");
        if (!CFPreferencesAppSynchronize(domain))
            NSLog(@"[SystemBox] CFPreferences synchronize failed again");
    }
}
static void SBLoadPrefs(void) {
    NSMutableDictionary *d = [SBLoadPrefsDict() mutableCopy];
    // 全部默认开开关(48 个,与 plist default=true 一一对应)缺键种子
    // @YES 再镜像/发布:统一文件/域/mask/single gate 口径,防发布端
    // 缺键误发显式关;显式关不覆盖。
    for (NSString *seedKey in @[@"alarmSearchEnabled", @"allowLocationOnceEnabled", @"allowNetworkEnabled", @"appBadgeEnabled", @"appStoreAdEnabled", @"autoScrollEnabled", @"avPhotosPiPEnabled", @"batmanEnabled", @"brightnessEnhanceEnabled", @"ccMuteModuleEnabled", @"evanescoEnabled", @"exactTimeAlarmsEnabled", @"exactTimeNotificationsEnabled", @"explosiveIconsEnabled", @"filesBrowsingOnlyEnabled", @"freePIPDisablePIPStashEnabled", @"freePIPEnabled", @"hideUpdateEraseEnabled", @"ios27StatusBarEnabled", @"kbDefaultEnabled", @"lensLockEnabled", @"moreLinesNotificationsEnabled", @"noCShareEnabled", @"notesReadOnlyEnabled", @"notificationGroupCountEnabled", @"notiflyxEnabled", @"oledDarkModeEnabled", @"oledKeyboardEnabled", @"oneNotificationListEnabled", @"photoHideEnabled", @"pipHookEnabled", @"powerSettingsEnabled", @"psCameraEnabled", @"quickAppsKillEnabled", @"recordAnywhereEnabled", @"recorderBubbleEnabled", @"removeWidgetBGEnabled", @"resumeRecEnabled", @"rippleEnabled", @"safariDownloadClearEnabled", @"sileoAvatarSpinEnabled", @"silkCursorEnabled", @"slideshowProgressEnabled", @"storageAppCountEnabled", @"swipeAwayNowPlayingEnabled", @"swipeSelectionEnabled", @"touchIndicatorEnabled", @"tvLockEnabled"])
        if (!d[seedKey]) d[seedKey] = @YES;
    SBMirrorPrefsToDomain(d);
    sb_allowSelectAll = SBBool(d, @"allowSelectAll");
    sb_controlCenterPercentEnabled = SBBool(d, @"controlCenterPercentEnabled");
    sb_disableLockScreenChargingWake = SBBool(d, @"disableLockScreenChargingWake");
    sb_disableLockScreenTodayView = SBBool(d, @"disableLockScreenTodayView");
    sb_disableOpenProtection = SBBool(d, @"disableOpenProtection");
    sb_disableSwipeUp = SBBool(d, @"disableSwipeUp");
    sb_disableTodayViewEditButton = SBBool(d, @"disableTodayViewEditButton");
    sb_dockReflectionUltraClearEnabled = SBBool(d, @"dockReflectionUltraClearEnabled");
    // 间距基准对齐原版:原版填 0 的位置 = 旧版填 -13,故布局时减 13;
    // 旧偏好里存的 -13 归一为 0,避免升级后叠加成 -26 的效果
    double ultraSpacing = SBDouble(d, @"dockReflectionUltraClearSpacingOffset", 0);
    if (ultraSpacing == -13) ultraSpacing = 0;
    sb_dockReflectionUltraClearSpacingOffset = MAX(-100, MIN(100, ultraSpacing));
    sb_enableFolder4x4 = SBBool(d, @"enableFolder4x4");
    sb_fakeBatteryPercent = (int)SBInt(d, @"fakeBatteryPercent", 0, 0, 100);
    sb_folderPreviewIconScale = MAX(0.6, MIN(1.0, SBDouble(d, @"folderPreviewIconScale", 0.85)));
    sb_gracefulCloseFolder = SBBool(d, @"gracefulCloseFolder");
    sb_hideBannerNotificationBadges = SBBool(d, @"hideBannerNotificationBadges");
    sb_hideForYouTab = SBBool(d, @"hideForYouTab");
    sb_hideOneUpScrubber = SBBool(d, @"hideOneUpScrubber");
    sb_hidePeopleAndPlaces = SBBool(d, @"hidePeopleAndPlaces");
    sb_hideSearchTab = SBBool(d, @"hideSearchTab");
    sb_hideDesktopSearchPill = SBBool(d, @"hideDesktopSearchPill");
    sb_hideZoomLevelControl = SBBool(d, @"hideZoomLevelControl");
    sb_lockScreenBottomCornerRadius = MAX(0, MIN(200, SBDouble(d, @"lockScreenBottomCornerRadius", 60)));
    sb_lockScreenBottomCornersEnabled = SBBool(d, @"lockScreenBottomCornersEnabled");
    sb_lockScreenTimeSeconds = SBBool(d, @"lockScreenTimeSeconds");
    sb_magSafeChargingAnimation = SBBool(d, @"magSafeChargingAnimation");
    sb_brightnessEnhanceEnabled = SBBool(d, @"brightnessEnhanceEnabled");
    sb_pipHookEnabled = SBBool(d, @"pipHookEnabled");
    sb_fiveGAEnabled = SBBool(d, @"fiveGAEnabled");
    sb_kbDefaultEnabled = d[@"kbDefaultEnabled"] ? SBBool(d, @"kbDefaultEnabled") : YES;
    sb_photoHideEnabled = SBBool(d, @"photoHideEnabled");
    sb_noLockAfterRespring = SBBool(d, @"noLockAfterRespring");
    sb_markAlbumsAsNotUserCreated = SBBool(d, @"markAlbumsAsNotUserCreated");
    sb_saveIconLayout = SBBool(d, @"saveIconLayout");
    sb_screenRecordingDND = SBBool(d, @"screenRecordingDND");
    sb_touch3DAcceleration = SBBool(d, @"touch3DAcceleration");
    sb_twoFingerDoubleTapClearNotifications = SBBool(d, @"twoFingerDoubleTapClearNotifications");
    sb_unlockZoomScale = SBBool(d, @"unlockZoomScale");
    sb_widgetMultiItemDrag = SBBool(d, @"widgetMultiItemDrag");
    sb_folderMultiItemDrag = SBBool(d, @"folderMultiItemDrag");
    sb_folderExpandedTitleEnabled = SBBool(d, @"folderExpandedTitleEnabled");
    sb_folderExpandedTitleMode = SBInt(d, @"folderExpandedTitleMode", 0, 0, 1);
    sb_disableAppLibrary = SBBool(d, @"disableAppLibrary");
    sb_hideFolderTitleBackground = SBBool(d, @"hideFolderTitleBackground");
    // 沙盒门控通道:SpringBoard 发布掩码,其它进程读掩码覆盖文件/域结果
    if ([[NSBundle mainBundle].bundleIdentifier
            isEqualToString:@"com.apple.springboard"]) {
        SBXPublishGateMask(d);
    } else {
        uint64_t mask = 0;
        if (SBXReadGateMask(&mask)) {
            struct { NSString *key; BOOL *slot; } slots[] = {
                {@"allowSelectAll", &sb_allowSelectAll},
                {@"brightnessEnhanceEnabled", &sb_brightnessEnhanceEnabled},
                {@"disableSwipeUp", &sb_disableSwipeUp},
                {@"hideForYouTab", &sb_hideForYouTab},
                {@"hideOneUpScrubber", &sb_hideOneUpScrubber},
                {@"hidePeopleAndPlaces", &sb_hidePeopleAndPlaces},
                {@"hideSearchTab", &sb_hideSearchTab},
                {@"hideZoomLevelControl", &sb_hideZoomLevelControl},
                {@"markAlbumsAsNotUserCreated", &sb_markAlbumsAsNotUserCreated},
                {@"photoHideEnabled", &sb_photoHideEnabled},
                {@"pipHookEnabled", &sb_pipHookEnabled},
                {@"unlockZoomScale", &sb_unlockZoomScale},
            };
            NSArray<NSString *> *keys = SBXGateKeys();
            for (NSUInteger i = 0; i < sizeof(slots)/sizeof(slots[0]); i++) {
                if (d[slots[i].key]) continue; // 文件/域已读到的键为准,旧掩码不得覆盖(相册全失效根因)
                NSUInteger idx = [keys indexOfObject:slots[i].key];
                if (idx != NSNotFound && idx < 63)
                    *slots[i].slot = (mask >> idx) & 1;
            }
        }
    }
}
// 相册 hook 调用时限频重读偏好(1 秒):ctor/挂起期间读到旧值也能自愈,
// 不依赖 prefschanged 通知是否送达沙盒进程
static void SBRefreshPhotosPrefsIfStale(void) {
    static NSTimeInterval last = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - last < 1.0) return;
    last = now;
    SBLoadPrefs(); // 掩码为最终权威,域旧值不得覆盖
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

// 录屏勿扰:按用户仓库 DNDMyRecording 修复源码移植。此前实现多处对不上:
// 状态查询用 sharedService/currentState(不存在,模式永远 nil)、client 标识
// 写错、恢复走断言服务单参 activateModeWithDetails:、撤断言撤的不是取断言
// 的 client,所以一直没修好。以下与修复源码一致:CC module client +
// queryCurrentStateWithError: 查状态,自有 client 取断言并回查确认,
// 被拒回退 CC client,停录只撤实际取到的 client,恢复走
// DNDModeSelectionService activateModeWithDetails:error:。
static NSString *const kSBDNDClient = @"com.apple.donotdisturb.control-center.module";
static NSString *const kSBDNDOwnClient = @"com.wkk.systembox";
static NSString *const kSBDNDDetails = @"com.wkk.systembox.recording";
static NSString *const kSBDNDFallbackDetails = @"com.apple.control-center.manual-toggle";
static NSString *const kSBDNDDefaultMode = @"com.apple.donotdisturb.mode.default";
static NSUInteger sb_dndClientsTaken = 0;
enum { SBDNDClientOwn = 1 << 0, SBDNDClientFallback = 1 << 1 };

static id SBDNDServiceForClient(NSString *className, NSString *client) {
    dlopen("/System/Library/PrivateFrameworks/DoNotDisturb.framework/DoNotDisturb", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/DoNotDisturbKit.framework/DoNotDisturbKit", RTLD_LAZY);
    Class cls = NSClassFromString(className);
    SEL sel = NSSelectorFromString(@"serviceForClientIdentifier:");
    if (!cls || !client.length || ![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(cls, sel, client);
}
static NSString *SBDNDString(id v) {
    return [v isKindOfClass:[NSString class]] && [v length] ? v : nil;
}
static NSString *SBDNDModeFromObject(id obj) {
    NSString *v = SBDNDString(SBXMsg(obj, NSSelectorFromString(@"modeIdentifier")));
    return v ?: SBDNDString(SBXMsg(obj, NSSelectorFromString(@"identifier")));
}
static NSString *SBDNDModeFromContainer(id obj) {
    if (!obj) return nil;
    if ([obj isKindOfClass:[NSArray class]] || [obj isKindOfClass:[NSSet class]]) {
        for (id item in obj) {
            NSString *mode = SBDNDModeFromObject(item);
            if (mode) return mode;
        }
        return nil;
    }
    return SBDNDModeFromObject(obj);
}
static NSString *SBActiveDNDModeIdentifier(void) {
    id service = SBDNDServiceForClient(@"DNDStateService", kSBDNDClient);
    SEL sel = NSSelectorFromString(@"queryCurrentStateWithError:");
    if (!service || ![service respondsToSelector:sel]) return nil;
    NSError *error = nil;
    id state = ((id (*)(id, SEL, NSError **))objc_msgSend)(service, sel, &error);
    if (error || !state) return nil;
    NSString *mode = SBDNDString(SBXMsg(state, NSSelectorFromString(@"activeModeIdentifier")));
    if (mode) return mode;
    id identifiers = SBXMsg(state, NSSelectorFromString(@"activeModeIdentifiers"));
    if ([identifiers respondsToSelector:@selector(count)] &&
        ((NSUInteger (*)(id, SEL))objc_msgSend)(identifiers, @selector(count)) > 0) {
        mode = SBDNDModeFromContainer(SBXMsg(identifiers, @selector(firstObject)));
        if (mode) return mode;
    }
    id metadata = SBXMsg(state, NSSelectorFromString(@"activeModeAssertionMetadata"));
    if (metadata) {
        mode = SBDNDModeFromContainer(SBXMsg(metadata, NSSelectorFromString(@"modeIdentifiers")));
        if (!mode) mode = SBDNDModeFromContainer(metadata);
        if (mode) return mode;
    }
    id configuration = SBXMsg(state, NSSelectorFromString(@"activeModeConfiguration"));
    if (configuration) {
        mode = SBDNDModeFromObject(SBXMsg(configuration, NSSelectorFromString(@"mode")));
        if (mode) return mode;
    }
    return nil;
}
static id SBDNDDetails(NSString *detailsID, NSString *modeID) {
    if (!modeID.length) return nil;
    Class cls = NSClassFromString(@"DNDModeAssertionDetails");
    SEL sel = NSSelectorFromString(@"userRequestedAssertionDetailsWithIdentifier:modeIdentifier:lifetime:");
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL, id, id, id))objc_msgSend)(cls, sel, detailsID, modeID, nil);
}
// 0=被拒/出错 1=已发出未确认 2=回查确认已切默认勿扰
static int SBDNDTakeForClient(NSString *client, NSString *detailsID) {
    id service = SBDNDServiceForClient(@"DNDModeAssertionService", client);
    id details = SBDNDDetails(detailsID, kSBDNDDefaultMode);
    SEL sel = NSSelectorFromString(@"takeModeAssertionWithDetails:error:");
    if (!service || !details || ![service respondsToSelector:sel]) return 0;
    NSError *error = nil;
    ((void (*)(id, SEL, id, NSError **))objc_msgSend)(service, sel, details, &error);
    if (error) return 0;
    NSString *current = SBActiveDNDModeIdentifier();
    return (current && [current isEqualToString:kSBDNDDefaultMode]) ? 2 : 1;
}
static BOOL SBDNDTakeDefaultAssertion(void) {
    int own = SBDNDTakeForClient(kSBDNDOwnClient, kSBDNDDetails);
    if (own > 0) {
        // 自有 client 已发出(哪怕回查未确认)就不再叠加 CC client:
        // CC client 的断言与手动勿扰共用,停录时无法只撤自己那条
        sb_dndClientsTaken |= SBDNDClientOwn;
        return YES;
    }
    int fallback = SBDNDTakeForClient(kSBDNDClient, kSBDNDFallbackDetails);
    if (fallback > 0) {
        sb_dndClientsTaken |= SBDNDClientFallback;
        return YES;
    }
    return NO;
}
static BOOL SBDNDInvalidateForClient(NSString *client) {
    id service = SBDNDServiceForClient(@"DNDModeAssertionService", client);
    SEL sel = NSSelectorFromString(@"invalidateAllActiveModeAssertionsWithError:");
    if (!service || ![service respondsToSelector:sel]) return NO;
    NSError *error = nil;
    ((void (*)(id, SEL, NSError **))objc_msgSend)(service, sel, &error);
    return error == nil;
}
static BOOL SBDNDInvalidateAssertions(void) {
    // 只撤自有 client 的断言。回退走 CC client 时绝不 invalidateAll:
    // 那会把用户手动开启的勿扰断言一并撤掉;回退断言靠恢复录前模式
    // 覆盖(无录前模式时可能残留默认勿扰,已在报告中注明)。
    BOOL ok = YES;
    if (sb_dndClientsTaken & SBDNDClientOwn) {
        if (SBDNDInvalidateForClient(kSBDNDOwnClient) ||
            SBDNDInvalidateForClient(kSBDNDOwnClient)) // 失败重试一次
            sb_dndClientsTaken &= ~SBDNDClientOwn;
        else ok = NO;
    }
    if (sb_dndClientsTaken & SBDNDClientFallback)
        sb_dndClientsTaken &= ~SBDNDClientFallback;
    return ok;
}
static BOOL SBDNDActivateModeForClient(NSString *modeID, NSString *client) {
    if (!modeID.length) return NO;
    id service = SBDNDServiceForClient(@"DNDModeSelectionService", client);
    id details = SBDNDDetails(kSBDNDDetails, modeID);
    SEL sel = NSSelectorFromString(@"activateModeWithDetails:error:");
    if (!service || !details || ![service respondsToSelector:sel]) return NO;
    NSError *error = nil;
    ((void (*)(id, SEL, id, NSError **))objc_msgSend)(service, sel, details, &error);
    return error == nil;
}
static BOOL SBDNDActivateMode(NSString *modeID) {
    // 优先自有 client,被拒才回退 CC client
    return SBDNDActivateModeForClient(modeID, kSBDNDOwnClient) ||
           SBDNDActivateModeForClient(modeID, kSBDNDClient);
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
    return sb_dockReflectionUltraClearEnabled;
}
// Dock 图标弱注册表:偏好变更时立即刷新全部 Dock 图标的双层倒影,
// 不等下一次 layoutSubviews——否则开第二个阴影要注销/重排才出现,
// 表现为只能开一个。addObject 建 weak,析构中对象必须先挡掉。
static NSHashTable *sb_dockIconViews;
static void SBXRegisterDockIconView(id iconView) {
    if (!iconView || SBXObjectIsDeallocating(iconView)) return;
    if (!sb_dockIconViews) sb_dockIconViews = [NSHashTable weakObjectsHashTable];
    if (![sb_dockIconViews containsObject:iconView])
        [sb_dockIconViews addObject:iconView];
}
// Dock 超清关后恢复 clipsToBounds 原值(只恢复自己改过的)
static char sbxKeyDockOrigClips;
static void SBXDockSetClipsOff(id iconView) {
    if (![iconView isKindOfClass:[UIView class]]) return;
    if (!objc_getAssociatedObject(iconView, &sbxKeyDockOrigClips))
        objc_setAssociatedObject(iconView, &sbxKeyDockOrigClips,
            @([(UIView *)iconView clipsToBounds]),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [(UIView *)iconView setClipsToBounds:NO];
}
static void SBXDockRestoreClips(id iconView) {
    if (![iconView isKindOfClass:[UIView class]]) return;
    NSNumber *orig = objc_getAssociatedObject(iconView, &sbxKeyDockOrigClips);
    if (![orig isKindOfClass:[NSNumber class]]) return;
    objc_setAssociatedObject(iconView, &sbxKeyDockOrigClips, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [(UIView *)iconView setClipsToBounds:[orig boolValue]];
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
    if (SBXObjectIsDeallocating(iconView)) return nil;
    if (![iconView isKindOfClass:[UIView class]]) return nil;
    const void *assocKey = key ?: &sbxKeyDockReflection;
    id existing = objc_getAssociatedObject(iconView, assocKey);
    if ([existing isKindOfClass:[UIImageView class]]) {
        if ([existing superview] != iconView) [(UIView *)iconView addSubview:existing]; // 被 Remove 移出层级后要重新挂回,否则关再开永久不显示
        return existing;
    }
    UIImageView *reflection = [[UIImageView alloc] initWithFrame:CGRectZero];
    // 原版(0x3fa28):contentMode=ScaleToFill,图标拉满整个倒影 bounds(大倒影),
    // AspectFit 会按图标原比例内缩、看起来小一圈
    [reflection setContentMode:UIViewContentModeScaleToFill];
    [reflection setUserInteractionEnabled:NO];
    [reflection setHidden:YES];
    [reflection setAlpha:1];
    // 倒影为上下翻转
    [reflection setTransform:CGAffineTransformMakeScale(1, -1)];
    // 原版渐隐遮罩:colors=[white,white,clear] locations=[0,0.15,1]
    // start(0.5,1) end(0.5,0);视图已翻转,视觉上贴近图标处全强、
    // 保持到 15% 后向下渐隐到底部透明。旧写法 alpha 上限 0.35 太淡。
    CAGradientLayer *mask = [CAGradientLayer layer];
    mask.colors = @[(id)[UIColor whiteColor].CGColor,
                    (id)[UIColor whiteColor].CGColor,
                    (id)[UIColor clearColor].CGColor];
    mask.locations = @[@0, @0.15, @1];
    mask.startPoint = CGPointMake(0.5, 1);
    mask.endPoint = CGPointMake(0.5, 0);
    [[reflection layer] setMask:mask];
    [(UIView *)iconView addSubview:reflection];
    objc_setAssociatedObject(iconView, assocKey, reflection,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return reflection;
}

// SBLayoutDockReflection 0x3fd04(1400B)：按原版反汇编还原大倒影几何。
// 尺寸=图标视图 frame 尺寸 x min(iconContentScale,2)(无效 scale 取 1);
// 顶边=maxY(图标视图 frame)+2+间距-13(间距填 0 即原版位置,旧版需填 -13),水平居中于
// 图标视图宽度;用 bounds+center 定位避开翻转 transform 的 frame 歧义。
void SBLayoutDockReflection(id reflectionView, id iconView, id imageView,
                            UIImage *image, BOOL enabled, double spacingOffset,
                            double expand) {
    if (SBXObjectIsDeallocating(iconView)) return;
    if (![reflectionView isKindOfClass:[UIView class]]) return;
    UIView *reflection = reflectionView;
    if (!enabled || !image || ![iconView isKindOfClass:[UIView class]]) {
        [reflection setHidden:YES];
        return;
    }
    CGRect iconFrame = [(UIView *)iconView frame];
    if (CGRectGetWidth(iconFrame) <= 0 || CGRectGetHeight(iconFrame) <= 0) {
        [reflection setHidden:YES];
        return;
    }
    double contentScale = 1;
    SEL scaleSel = NSSelectorFromString(@"iconContentScale");
    if ([iconView respondsToSelector:scaleSel]) {
        double v = ((double (*)(id, SEL))objc_msgSend)(iconView, scaleSel);
        if (isfinite(v) && v > 0) contentScale = v;
    }
    double scale = MIN(contentScale, 2);
    CGSize size = CGSizeMake(CGRectGetWidth(iconFrame) * scale + expand * 2,
                             CGRectGetHeight(iconFrame) * scale + expand);
    if ([reflection isKindOfClass:[UIImageView class]])
        [(UIImageView *)reflection setImage:image];
    [reflection setBounds:CGRectMake(0, 0, size.width, size.height)];
    [reflection setCenter:CGPointMake(CGRectGetWidth(iconFrame) / 2,
        CGRectGetMaxY(iconFrame) + 2 + spacingOffset - 13 - expand + size.height / 2)];
    // 圆角(原版):showsSquareCorners 时为 0;否则取图标图层 cornerRadius/
    // continuousCornerRadius/iconImageCornerRadius,按倒影与图标图尺寸比缩放,
    // 上限为倒影短边一半,无来源时用短边 x 0.2237
    double radius = 0;
    BOOL squareCorners = SBXMsgBool(imageView,
        NSSelectorFromString(@"showsSquareCorners"));
    if (!squareCorners) {
        double sourceRadius = 0;
        if ([imageView isKindOfClass:[UIView class]])
            sourceRadius = [[(UIView *)imageView layer] cornerRadius];
        if (sourceRadius <= 0 && [imageView respondsToSelector:
                NSSelectorFromString(@"continuousCornerRadius")])
            sourceRadius = ((double (*)(id, SEL))objc_msgSend)(imageView,
                NSSelectorFromString(@"continuousCornerRadius"));
        if (sourceRadius <= 0 && [iconView respondsToSelector:
                NSSelectorFromString(@"iconImageCornerRadius")])
            sourceRadius = ((double (*)(id, SEL))objc_msgSend)(iconView,
                NSSelectorFromString(@"iconImageCornerRadius"));
        CGRect imageFrame = [imageView isKindOfClass:[UIView class]]
            ? [(UIView *)imageView frame] : iconFrame;
        double imageSide = MAX(CGRectGetWidth(imageFrame),
                               CGRectGetHeight(imageFrame));
        double shortSide = MIN(size.width, size.height);
        if (imageSide > 0 && shortSide > 0) {
            radius = sourceRadius > 0
                ? shortSide * sourceRadius / imageSide
                : shortSide * 0.2237;
            radius = MIN(radius, shortSide / 2);
        }
    }
    CALayer *layer = [reflection layer];
    [layer setCornerRadius:radius];
    [layer setCornerCurve:kCACornerCurveContinuous];
    [layer setMasksToBounds:radius > 0];
    if ([layer mask]) [layer mask].frame = [reflection bounds];
    [reflection setHidden:NO];
    [reflection setAlpha:1];
}

// SBRemoveDockReflection 0x3f958(208B)：近似。
void SBRemoveDockReflection(id iconView) {
    if (!iconView || SBXObjectIsDeallocating(iconView)) return; // 析构中子视图随父视图一起释放,不必再动关联对象
    const void *keys[2] = {kSBDockReflectionUltraClearKey, &sbxKeyDockReflection};
    for (int i = 0; i < 2; i++) { const void *key = keys[i];
        UIImageView *reflection = objc_getAssociatedObject(iconView, key);
        [reflection setHidden:YES];
        [reflection removeFromSuperview];
        objc_setAssociatedObject(iconView, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// SBInvalidateDockReflection 0x40740(216B)：近似。递增代次使待执行更新失效。
void SBInvalidateDockReflection(id iconView) {
    if (!iconView || SBXObjectIsDeallocating(iconView)) return;
    SBXBumpDockReflectionGeneration(iconView);
    [objc_getAssociatedObject(iconView, kSBDockReflectionUltraClearKey) setHidden:YES];
    [SBXDockReflectionViewOf(iconView) setHidden:YES];
}

// SBClearDockReflection 0x40818(356B)：近似。
void SBClearDockReflection(id iconView) {
    if (!iconView || SBXObjectIsDeallocating(iconView)) return;
    SBXBumpDockReflectionGeneration(iconView);
    for (id reflection in @[objc_getAssociatedObject(iconView, kSBDockReflectionUltraClearKey) ?: [NSNull null],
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
    if (!SBXDockReflectionEnabled()) return; // 热路径:开关关直接返回
    if (!iconView || SBXObjectIsDeallocating(iconView)) return; // 析构中建 __weak 必崩,见 SBXObjectIsDeallocating
    SBXRegisterDockIconView(iconView);
    NSUInteger generation = SBXDockReflectionGeneration(iconView) + 1;
    objc_setAssociatedObject(iconView, &sbxKeyDockReflectionGen, @(generation),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak id weakIconView = iconView;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongIconView = weakIconView;
        if (!strongIconView) return;
        if (SBXDockReflectionGeneration(strongIconView) != generation) return;
        if (!SBIconViewNeedsDockReflection(strongIconView)) {
            [objc_getAssociatedObject(strongIconView, kSBDockReflectionUltraClearKey) setHidden:YES];
            [SBXDockReflectionViewOf(strongIconView) setHidden:YES];
            return;
        }
        BOOL ultraClear = sb_dockReflectionUltraClearEnabled;
        id ultraView = ultraClear ? SBEnsureDockReflectionView(strongIconView, kSBDockReflectionUltraClearKey)
                                  : objc_getAssociatedObject(strongIconView, kSBDockReflectionUltraClearKey);
        id imageView = SBXDockIconImageView(strongIconView);
        UIImage *image = SBXDockIconImage(imageView);
        SBLayoutDockReflection(ultraView, strongIconView, imageView, image,
                               ultraClear, sb_dockReflectionUltraClearSpacingOffset, 0);
    });
}
// 偏好变更后立即刷新全部已注册 Dock 图标:开/关任一阴影都即时增删对应层
static void SBXRefreshDockReflections(void) {
    for (id iconView in [sb_dockIconViews allObjects]) {
        if (SBXObjectIsDeallocating(iconView)) continue;
        if ([iconView respondsToSelector:@selector(_systemBoxUpdateDockReflection)])
            [iconView _systemBoxUpdateDockReflection];
        SBScheduleDockReflectionUpdate(iconView);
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
    [gesture setDelaysTouchesBegan:NO]; // 原版三项均为 NO,不吞通知列表触摸
    [gesture setDelaysTouchesEnded:NO];
    [gesture setDelegate:target]; // 新增类 shouldBegin/shouldReceiveTouch 靠 delegate 生效
    // 记录 recognizer 全局,供新增类指针相等校验(batch5 §1/§5)
    if ([targetClassName isEqualToString:@"SBTwoFingerDoubleTapClearNotificationsTarget"])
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
            if (gesture == sbx_twoFingerClearGesture_743b8) sbx_twoFingerClearGesture_743b8 = nil;
        }
    }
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
// 图标布局备份:旧实现只在 save 时写、load 时从不刷新,且写失败静默,
// 系统保存被注销/崩溃打断后 load 又优先系统旧状态,新布局偶尔回退。
// 现备份带时间戳与"系统保存失败"标记,原子写+fsync,load 时按新旧裁决。
static NSLock *SBXIconOrderLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}
static BOOL SBXValidIconState(id state) {
    return [state isKindOfClass:[NSDictionary class]] &&
           [(NSDictionary *)state count] > 0 &&
           [NSPropertyListSerialization propertyList:state
               isValidForFormat:NSPropertyListBinaryFormat_v1_0];
}
static NSMutableDictionary *SBHelper_0x4afa8(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:
                          SBXIconOrderPlistPath()];
    return [dict isKindOfClass:[NSDictionary class]] ? [dict mutableCopy]
                                                      : [NSMutableDictionary dictionary];
}
static BOOL SBHelper_0x4b084(NSDictionary *dict) {
    if (!dict) return NO;
    NSString *path = SBXIconOrderPlistPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
        withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    if (!data) return NO;
    NSString *tmp = [path stringByAppendingFormat:@".tmp-%d", (int)getpid()];
    int fd = open([tmp fileSystemRepresentation], O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return NO;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger left = data.length;
    BOOL ok = YES;
    while (left > 0) {
        ssize_t written = write(fd, bytes, left);
        if (written <= 0) { ok = NO; break; }
        bytes += written; left -= (NSUInteger)written;
    }
    if (ok && fsync(fd) != 0) ok = NO;
    if (close(fd) != 0) ok = NO;
    if (ok && rename([tmp fileSystemRepresentation],
                     [path fileSystemRepresentation]) != 0) ok = NO;
    if (!ok) { unlink([tmp fileSystemRepresentation]); return NO; }
    int dirFd = open([dir fileSystemRepresentation], O_RDONLY);
    if (dirFd >= 0) { fsync(dirFd); close(dirFd); }
    return YES;
}
static void SBXBackupIconState(id state, BOOL systemSaveFailed) {
    if (!SBXValidIconState(state)) return;
    [SBXIconOrderLock() lock];
    NSMutableDictionary *saved = SBHelper_0x4afa8();
    saved[@"IconOrder"] = state;
    saved[@"IconOrderSavedAt"] = [NSDate date];
    saved[@"IconOrderSystemSaveFailed"] = @(systemSaveFailed);
    SBHelper_0x4b084(saved);
    [SBXIconOrderLock() unlock];
}
static NSTimeInterval SBXSystemIconStateMTime(id store) {
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithArray:@[
        @"/var/mobile/Library/SpringBoard/IconState.plist",
        @"/var/mobile/Library/SpringBoard/DesiredIconState.plist"]];
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([store class], &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *type = ivar_getTypeEncoding(ivars[i]);
        if (!type || type[0] != '@') continue;
        id value = object_getIvar(store, ivars[i]);
        NSString *path = nil;
        if ([value isKindOfClass:[NSURL class]]) path = [(NSURL *)value path];
        else if ([value isKindOfClass:[NSString class]]) path = value;
        if (path.length && [path containsString:@"IconState"] &&
            ![paths containsObject:path]) [paths addObject:path];
    }
    if (ivars) free(ivars);
    NSTimeInterval newest = 0;
    for (NSString *path in paths) {
        NSDate *mtime = [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil][NSFileModificationDate];
        if ([mtime isKindOfClass:[NSDate class]])
            newest = MAX(newest, [mtime timeIntervalSince1970]);
    }
    return newest;
}
static id SBXMutableIconStateCopy(id state) {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:state
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data) return state;
    id copy = [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListMutableContainersAndLeaves format:nil error:nil];
    return copy ?: state;
}
// 文件夹 4x4 布局恢复:卸载军刀/关 4x4 后注销,系统按 3x3 把文件夹
// 16 图标拆成 9+7 两页并保存;重装后 rows/cols 变回 4,但模型里已有
// 两页不会自动合并,满格一页变两页。load/save 时把带 3x3 拆页特征
// 的文件夹分页合并回 16/页:总数<=16 且每页<=9,或总数>16 且除末页
// 外每页恰 9。用户故意留的分页(如 10+10)不符合特征,不动。顶层
// 桌面 iconLists 不合并,只处理带 displayName 的文件夹字典。
static BOOL SBXMergeFolderListsInNode(id node) {
    BOOL changed = NO;
    if ([node isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *dict = node;
        id lists = dict[@"iconLists"];
        if ([dict[@"displayName"] isKindOfClass:[NSString class]] &&
            [lists isKindOfClass:[NSArray class]] &&
            [lists count] > 1) {
            NSMutableArray *flat = [NSMutableArray array];
            BOOL shapeOK = YES, allButLastNine = YES;
            for (NSUInteger i = 0; i < [lists count]; i++) {
                id page = lists[i];
                if (![page isKindOfClass:[NSArray class]]) {
                    shapeOK = NO; break;
                }
                if (i + 1 < [lists count] && [page count] != 9)
                    allButLastNine = NO;
                [flat addObjectsFromArray:page];
            }
            BOOL splitBy3x3 = shapeOK && flat.count > 0 &&
                ((flat.count <= 16 && allButLastNine) ||
                 (flat.count > 16 && allButLastNine));
            if (splitBy3x3) {
                NSMutableArray *merged = [NSMutableArray array];
                for (NSUInteger i = 0; i < flat.count; i += 16) {
                    NSUInteger len = MIN((NSUInteger)16, flat.count - i);
                    [merged addObject:[[flat subarrayWithRange:
                        NSMakeRange(i, len)] mutableCopy]];
                }
                dict[@"iconLists"] = merged;
                changed = YES;
            }
        }
        for (id value in [dict allValues])
            changed = SBXMergeFolderListsInNode(value) || changed;
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id value in node)
            changed = SBXMergeFolderListsInNode(value) || changed;
    }
    return changed;
}
static id SBXIconStateWithMergedFolders(id state) {
    if (!SBXValidIconState(state)) return state;
    id copy = SBXMutableIconStateCopy(state);
    if (copy == state) return state; // 深拷贝失败不改原对象
    return SBXMergeFolderListsInNode(copy) ? copy : state;
}
static BOOL SBXFolder4x4On(void) {
    if (sb_enableFolder4x4) return YES;
    // load 图标状态可能早于偏好通知/全局赋值,低频路径直读一次
    sb_enableFolder4x4 = SBBool(SBLoadPrefsDict(), @"enableFolder4x4");
    return sb_enableFolder4x4;
}
// ---- 电量/文件夹 crossfade ----
// SBHelper_0x3855c(164B)：精确结构——清 _percentString ivar 后
// respondsToSelector 守卫调用一 selector，再 setNeedsDisplay/Layout
// （尾跳 stub 0x51710/0x51730 近似对应两 selector）。
static void SBHelper_0x3855c(id batteryView) {
    if (!batteryView) return;
    Ivar ivar = class_getInstanceVariable([batteryView class],
                                         "_percentString");
    if (ivar) {
        // 裸写 nil 不释放旧字符串,每次刷新泄漏一份:先释放再清
        id old = object_getIvar(batteryView, ivar);
        object_setIvar(batteryView, ivar, nil);
        if (old) CFRelease((__bridge CFTypeRef)old);
    }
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
@interface SBTwoFingerDoubleTapClearNotificationsTarget : NSObject <UIGestureRecognizerDelegate>
@end

// ---- 手势 target 共用 helper(原内部函数,batch5 §5.1) ----
// recognizer 全局为空时视为自家手势(已展开安装 helper 旧路径未写全局,见文件头注)
static BOOL SBIsOwnGesture(UIGestureRecognizer *gesture, id globalGesture) {
    return !globalGesture || gesture == globalGesture;
}
// 0x9b88:密码界面/cover sheet 已呈现判定(全局 0x75778 + 弱引用 VC 0x743f0/0x743f8;
// selref 0x727b8/0x72778 名为推断)
static BOOL SBIsPasscodeOrCoverSheetPresented(void) {
    // 只判密码界面:锁屏/通知中心本就是 cover sheet 呈现态,判它会让锁屏手势恒失效
    if (sbx_passcodeVisible_75778) return YES;
    id vc = sbx_coverSheetVC2_743f8;
    if (SBXMsgBool(vc, NSSelectorFromString(@"isPasscodeLockVisible")))
        return YES;
    if (SBXMsgBool(vc, NSSelectorFromString(@"isInlinePasscodeLockVisible")))
        return YES;
    return NO;
}
// 0x2f404/0x2f4e0:通知列表控制器/主列表查找(复用 hook 段写入的弱缓存 0x74400/0x74408;
// 原查找链未逐指令还原,缓存未命中时按 selector 名回退查找,近似)
// 0x2f4e0:结构化通知列表 VC(弱缓存 0x74400);未缓存时在 cover sheet
// 子 VC 层级里按类名递归查找并回填弱缓存(原版 0x2f598 递归)
static id SBXFindChildVCOfClass(id vc, Class cls, int depth) {
    if (!vc || !cls || depth > 8) return nil;
    if ([vc isKindOfClass:cls]) return vc;
    for (id child in SBXMsg(vc, @selector(childViewControllers)) ?: @[]) {
        id hit = SBXFindChildVCOfClass(child, cls, depth + 1);
        if (hit) return hit;
    }
    id presented = SBXMsg(vc, @selector(presentedViewController));
    if (presented && presented != vc)
        return SBXFindChildVCOfClass(presented, cls, depth + 1);
    return nil;
}
static id SBXNotificationStructuredList_2f4e0(void) {
    id cached = sbx_notifListVC_74400;
    if (cached) {
        // 校验弱缓存仍是当前 cover sheet 层级里的列表,防旧列表残留误清
        id cover = sbx_coverSheetVC2_743f8;
        UIView *coverView = SBXMsg(cover, @selector(view));
        UIView *listView = SBXMsg(cached, @selector(view));
        BOOL inCurrentHierarchy = !coverView || !listView ||
            [listView isDescendantOfView:coverView] ||
            SBXFindChildVCOfClass(cover, [cached class], 0) == cached;
        if (inCurrentHierarchy) return cached;
        sbx_notifListVC_74400 = nil;
        sbx_masterList_74408 = nil;
    }
    Class cls = SBXCls(@"NCNotificationStructuredListViewController");
    id found = SBXFindChildVCOfClass(sbx_coverSheetVC2_743f8, cls, 0);
    if (found) SBXSetWeak(&sbx_notifListVC_74400, found);
    return found;
}
// 0x2f404:清除目标是 masterList(弱缓存 0x74408),不是结构化列表 VC;
// 旧重构把两者弄反,_clearAllNotifications 发给了不响应的对象,恒失效
static id SBXNotificationMasterList_2f404(void) {
    id structured = SBXNotificationStructuredList_2f4e0();
    id master = SBXMsg(structured, NSSelectorFromString(@"masterList"));
    if (master) {
        if (sbx_masterList_74408 != master)
            SBXSetWeak(&sbx_masterList_74408, master);
        return master;
    }
    // structured 取不到 master 时才用弱缓存,且须仍响应清除相关 selector
    id cached = sbx_masterList_74408;
    if (cached && ([cached respondsToSelector:
            NSSelectorFromString(@"_clearAllNotifications:")] ||
        [cached respondsToSelector:NSSelectorFromString(@"notificationCount")]))
        return cached;
    sbx_masterList_74408 = nil;
    return nil;
}
// 0x9c68 区域判定(0x9eb0/0xa0b0 未逐指令还原,近似):触点须在手势视图内,
// 且不在日期/快捷操作/密码类视图链上
static BOOL SBXTwoFingerTouchAllowed_9c68(UIGestureRecognizer *gesture, UITouch *touch) {
    UIView *view = gesture.view;
    if (!view) return NO;
    if (!CGRectContainsPoint(view.bounds, [touch locationInView:view])) return NO;
    // 原版排除链(0x9eb0/0x9c68):密码/紧急呼叫/媒体控制/快捷操作区域不触发,
    // 日期与通知区域可触发
    for (UIView *v = touch.view; v && v != view; v = v.superview) {
        NSString *name = NSStringFromClass([v class]);
        if ([name containsString:@"Passcode"] ||
            [name containsString:@"EmergencyCall"] ||
            [name containsString:@"CSMediaControls"] ||
            [name containsString:@"MRUCoverSheet"] ||
            [name containsString:@"MRUNowPlaying"] ||
            [name containsString:@"CSQuickActionsButton"] ||
            [name containsString:@"CSQuickActionsView"]) return NO;
    }
    return YES;
}
@implementation SBSilentStatusBarIconWeakBox
@end // weak object 访问器由编译器生成(0x8000 loadWeakRetained / 0x802c storeWeak)
@implementation SBTwoFingerDoubleTapClearNotificationsTarget
// 0x9a3c:功能开、自家 recognizer、非密码/cover sheet 呈现、通知列表非空才开始
// (selref 0x729f8 名 notificationCount 为推断)
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!sb_twoFingerDoubleTapClearNotifications ||
        !SBIsOwnGesture(gesture, sbx_twoFingerClearGesture_743b8)) return NO;
    if (SBIsPasscodeOrCoverSheetPresented()) return NO;      // 0x9b88
    if (!sbx_coverSheetVC2_743f8) return NO;
    if (![sbx_coverSheetVC2_743f8 view].window) return NO;
    id list = SBXNotificationMasterList_2f404();
    if (!list) return NO;
    SEL countSel = NSSelectorFromString(@"notificationCount");
    if (![list respondsToSelector:countSel]) return YES;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(list, countSel) != 0;
}
// 0x9c68:同门控;触点须在通知列表区域内(0x9eb0/0xa0b0 区域判定近似,见 helper 注)
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_twoFingerDoubleTapClearNotifications ||
        !SBIsOwnGesture(gesture, sbx_twoFingerClearGesture_743b8)) return NO;
    return SBXTwoFingerTouchAllowed_9c68(gesture, touch);
}
- (void)handleTwoFingerDoubleTapClearNotifications:(UIGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (!sb_twoFingerDoubleTapClearNotifications) return;
    if (SBIsPasscodeOrCoverSheetPresented()) return;
    id master = SBXNotificationMasterList_2f404();
    SEL performingSel = NSSelectorFromString(@"isPerformingClearAll");
    if (master && [master respondsToSelector:performingSel] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(master, performingSel)) return;
    SEL clearSel = NSSelectorFromString(@"_clearAllNotifications:");
    if (master && [master respondsToSelector:clearSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(master, clearSel, nil);
        return;
    }
    id structured = SBXNotificationStructuredList_2f4e0();
    SEL reqSel = NSSelectorFromString(
        @"notificationListComponentRequestsClearingAllNotificationRequests:");
    if (structured && [structured respondsToSelector:reqSel])
        ((void (*)(id, SEL, id))objc_msgSend)(structured, reqSel, nil);
}
- (void)handleTwoFingerDoubleTapClear:(UIGestureRecognizer *)gesture {
    [self handleTwoFingerDoubleTapClearNotifications:gesture];
}
@end
@implementation SBGracefulCloseFolderTapTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (!sb_gracefulCloseFolder) return NO;
    if (![gesture isKindOfClass:[UITapGestureRecognizer class]]) return NO;
    if ([(UITapGestureRecognizer *)gesture numberOfTapsRequired] != 1) return NO;
    id container = self.containerView;
    id folderView = [container respondsToSelector:@selector(folderView)]
        ? [container folderView] : nil;
    if ([folderView respondsToSelector:@selector(isEditing)] && [folderView isEditing]) return NO;
    if ([folderView respondsToSelector:@selector(isScrolling)] && [folderView isScrolling]) return NO;
    // 优雅关闭=点文件夹内空白处关闭(设置说明),旧判定只收文件夹外触点,
    // 而手势装在容器上收不到外部触点,故恒无效。点在图标上不关,其余都关
    for (UIView *v = touch.view; v && v != gesture.view; v = v.superview) {
        NSString *name = NSStringFromClass([v class]);
        if ([name containsString:@"SBIconView"] ||
            [name containsString:@"SBFolderIcon"] ||
            [name containsString:@"PageControl"] ||
            [name containsString:@"FolderTitle"] ||
            [name containsString:@"TitleView"] ||
            [name containsString:@"HeaderView"] ||
            [name isEqualToString:@"SBIconImageView"]) return NO; // 页码/标题不触发关闭
    }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES; // 与系统手势并行,不被滚动/长按手势吞掉
}
// 0xe424:ended 时经 delegate/iconManager 关闭文件夹
- (void)handleGracefulCloseFolderTap:(UIGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (!sb_gracefulCloseFolder) return;
    id container = self.containerView;
    id folderView = [container respondsToSelector:@selector(folderView)]
        ? [container folderView] : nil;
    id delegate = [folderView respondsToSelector:@selector(delegate)]
        ? [folderView delegate] : nil;
    id iconManager = [delegate respondsToSelector:@selector(iconManager)]
        ? [delegate iconManager] : nil;
    if (!iconManager) { // 经 SBIconController 兜底取 iconManager
        Class ctrlCls = NSClassFromString(@"SBIconController");
        id ctrl = SBXMsg(ctrlCls, NSSelectorFromString(@"sharedInstance"));
        iconManager = SBXMsg(ctrl, NSSelectorFromString(@"iconManager"));
        if (!delegate) delegate = ctrl;
    }
    for (id target in @[iconManager ?: [NSNull null], delegate ?: [NSNull null],
                        container ?: [NSNull null]]) {
        if (![target isKindOfClass:[NSObject class]]) continue;
        if ([target respondsToSelector:@selector(closeFolderAnimated:withCompletion:)]) {
            [target closeFolderAnimated:YES withCompletion:nil]; return;
        }
        if ([target respondsToSelector:@selector(closeFolderAnimated:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(target,
                @selector(closeFolderAnimated:), YES); return;
        }
    }
}
// 已展开安装 helper(SBHelper_0x4a730)用的 action 名(别名转发,勿删)
- (void)handleTap:(UIGestureRecognizer *)gesture {
    [self handleGracefulCloseFolderTap:gesture];
}
@end


// ---------- Hooks(gate 见每组注释) ----------
// 相册弱表:偏好变更时即时刷新已存在的缩放控件/滑动条控制器,
// 不必等重开相册(标签栏构建时机不在我们手里,脚注提示重开)
static NSHashTable *sbx_zoomLevelViews;
static NSHashTable *sbx_scrubberControllers;
static char sbxKeyZoomHiddenByUs;
static void SBXApplyZoomLevelVisibility(UIView *view) {
    if (![view isKindOfClass:[UIView class]] ||
        SBXObjectIsDeallocating(view)) return;
    if (sb_hideZoomLevelControl) {
        objc_setAssociatedObject(view, &sbxKeyZoomHiddenByUs, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view setHidden:YES];
        [view setAlpha:0];
    } else if (objc_getAssociatedObject(view, &sbxKeyZoomHiddenByUs)) {
        // 只恢复自己藏过的;系统本来隐藏时不强制 visible
        objc_setAssociatedObject(view, &sbxKeyZoomHiddenByUs, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view setHidden:NO];
        [view setAlpha:1];
    }
}
static void SBXRegisterZoomLevelView(id view) {
    if (!view || SBXObjectIsDeallocating(view)) return;
    if (!sbx_zoomLevelViews)
        sbx_zoomLevelViews = [NSHashTable weakObjectsHashTable];
    if (![sbx_zoomLevelViews containsObject:view])
        [sbx_zoomLevelViews addObject:view];
}
static void SBXRegisterPhotosScrubberController(id controller) {
    if (!controller || SBXObjectIsDeallocating(controller)) return;
    if (!sbx_scrubberControllers)
        sbx_scrubberControllers = [NSHashTable weakObjectsHashTable];
    if (![sbx_scrubberControllers containsObject:controller])
        [sbx_scrubberControllers addObject:controller];
}
static void SBXRefreshPhotosUI(void) {
    for (id view in [sbx_zoomLevelViews allObjects])
        SBXApplyZoomLevelVisibility(view);
    for (id controller in [sbx_scrubberControllers allObjects]) {
        SEL sel = NSSelectorFromString(@"setShouldShowScrubber:");
        if ([controller respondsToSelector:sel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, sel,
                !sb_hideOneUpScrubber);
    }
}
// segment=Photos gate=(常驻)
%group G1_PHAssetCollection
%hook PHAssetCollection
- (BOOL)px_isUserCreated { // IMP 0x195cc orig 0x74588
    SBRefreshPhotosPrefsIfStale();
    if (sb_markAlbumsAsNotUserCreated) return NO;
    return %orig;
}
%end
%end


// segment=Photos gate=(常驻)
%group G4_PUOneUpBarsController
%hook PUOneUpBarsController
- (void)setShouldShowScrubber:(BOOL)arg1 { // IMP 0x1962c orig 0x745a0
    SBRefreshPhotosPrefsIfStale();
    SBXRegisterPhotosScrubberController(self);
    arg1 = arg1 && (!sb_hideOneUpScrubber);
    %orig(arg1);
}
- (BOOL)shouldShowScrubber {
    SBRefreshPhotosPrefsIfStale();
    if (sb_hideOneUpScrubber) return NO;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G5_PUTabbedLibrarySettings
%hook PUTabbedLibrarySettings
- (void)setEnableSearchTab:(BOOL)arg1 { // IMP 0x1964c orig 0x745a8
    SBRefreshPhotosPrefsIfStale();
    arg1 = arg1 && (!sb_hideSearchTab);
    %orig(arg1);
}
- (void)setEnableForYouTab:(BOOL)arg1 { // IMP 0x1966c orig 0x745b0
    SBRefreshPhotosPrefsIfStale();
    arg1 = arg1 && (!sb_hideForYouTab);
    %orig(arg1);
}
// 设置对象在相册启动时就已创建并写入 ivar,只拦 setter 时开关后开相册
// 仍显示;getter 动态判定,偏好变更后下次构建标签栏即生效
- (BOOL)enableSearchTab {
    SBRefreshPhotosPrefsIfStale();
    if (sb_hideSearchTab) return NO;
    return %orig;
}
- (BOOL)enableForYouTab {
    SBRefreshPhotosPrefsIfStale();
    if (sb_hideForYouTab) return NO;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G6_PXPhotoKitCollectionsDataSourceManager
%hook PXPhotoKitCollectionsDataSourceManager
// Photohide:相簿页隐藏个人收藏/已隐藏/重复项目/导入项目/截屏,
// 保留最近项目/最近删除(按用户 Photohide 枚举判定)
- (BOOL)_shouldIncludeCollection:(id)arg1 {
    SBRefreshPhotosPrefsIfStale();
    BOOL orig = %orig(arg1);
    if (!orig || !sb_photoHideEnabled || !arg1) return orig;
    SEL subSel = NSSelectorFromString(@"assetCollectionSubtype");
    SEL typeSel = NSSelectorFromString(@"assetCollectionType");
    if (![arg1 respondsToSelector:subSel]) return orig;
    long subtype = ((long (*)(id, SEL))objc_msgSend)(arg1, subSel);
    long type = [arg1 respondsToSelector:typeSel]
        ? ((long (*)(id, SEL))objc_msgSend)(arg1, typeSel) : -1;
    if (subtype == 1000000201 || subtype == 209) return orig;
    if (subtype == 203 || subtype == 205 || subtype == 211 ||
        subtype == 1000000212) return NO;
    if (type == 9 && subtype == 200) return NO;
    return orig;
}
// PhotoX 原包一对:人物地点开时 _containsAnyAssets 恒 NO、
// containsAnyAssets 恒 YES(方向相反),与 includePeopleAlbum 并存才完整
- (BOOL)_containsAnyAssets:(id)arg1 {
    SBRefreshPhotosPrefsIfStale();
    if (sb_hidePeopleAndPlaces) return NO;
    return %orig(arg1);
}
- (BOOL)containsAnyAssets:(id)arg1 {
    SBRefreshPhotosPrefsIfStale();
    if (sb_hidePeopleAndPlaces) return YES;
    return %orig(arg1);
}
%end
%end

// segment=Photos gate=(常驻)
%group G7_PXPhotoKitCollectionsDataSourceManagerConfiguration
%hook PXPhotoKitCollectionsDataSourceManagerConfiguration
- (BOOL)includePeopleAlbum { // IMP 0x1979c orig 0x745c8
    SBRefreshPhotosPrefsIfStale();
    if (sb_hidePeopleAndPlaces) return NO;
    return %orig;
}
%end
%end

// segment=Photos gate=(常驻)
%group G8_PXPhotosViewModel
%hook PXPhotosViewModel
- (BOOL)allowsSelectAllAction { // IMP 0x197bc orig 0x745d0
    SBRefreshPhotosPrefsIfStale();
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
    SBRefreshPhotosPrefsIfStale();
    if (sb_unlockZoomScale) arg1 = SBConst_0x5b158; // __const 0x5b158=9999.0(原包读回)
    %orig(arg1);
}
%end
%end

// segment=Photos gate=(常驻)
%group G10_PXVerticalSwipeGestureRecognizerHelper
%hook PXVerticalSwipeGestureRecognizerHelper
- (BOOL)allowSwipeUp { // IMP 0x19800 orig 0x745e0
    SBRefreshPhotosPrefsIfStale();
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
    SBRefreshPhotosPrefsIfStale();
    %orig;
    SBXRegisterZoomLevelView(self);
    SBXApplyZoomLevelVisibility(self);
}
// IMP 0x19898 (reconstructed, see analysis/reconstruction/)
- (void)_updateSubviews {
    SBRefreshPhotosPrefsIfStale();
    %orig;
    SBXRegisterZoomLevelView(self);
    SBXApplyZoomLevelVisibility(self);
}
// IMP 0x19910 (reconstructed, see analysis/reconstruction/)
- (void)setSelectedZoomLevel:(NSInteger)arg1 { // zoom level 为枚举,避免 ARC retain
    SBRefreshPhotosPrefsIfStale();
    %orig(arg1); // 状态照常更新,只藏视图
    SBXRegisterZoomLevelView(self);
    SBXApplyZoomLevelVisibility(self);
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
// 按 DNDMyRecording 修复源码:勿扰读写走串行队列(同步 XPC 不阻塞录制
// 线程,开/停顺序不乱),周期守卫防重复抓取冲掉录前模式
- (void)setRecording:(BOOL)arg1 {
    %orig(arg1);
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.wkk.systembox.dnd", DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue,
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    });
    BOOL recording = arg1;
    dispatch_async(queue, ^{
        @autoreleasepool {
            @try {
                static BOOL cycleActive = NO;
                static BOOL tookAssertion = NO;
                static NSString *previousMode = nil;
                if (recording) {
                    if (cycleActive || !sb_screenRecordingDND) return;
                    if (tookAssertion) {
                        // 上轮撤断言失败的残留:先清理再抓录前模式,
                        // 否则会把自己断言造成的默认勿扰当手动勿扰
                        if (SBDNDInvalidateAssertions()) tookAssertion = NO;
                        else return;
                    }
                    NSString *current = [SBActiveDNDModeIdentifier() copy];
                    if (current && [current isEqualToString:kSBDNDDefaultMode]) {
                        previousMode = current;
                        tookAssertion = NO;
                        cycleActive = YES;
                        return;
                    }
                    BOOL took = SBDNDTakeDefaultAssertion();
                    previousMode = current;
                    tookAssertion = took;
                    cycleActive = YES;
                } else {
                    if (!cycleActive) return;
                    cycleActive = NO;
                    NSString *previous = previousMode;
                    BOOL restorePrevious = previous.length &&
                        ![previous isEqualToString:kSBDNDDefaultMode];
                    // 恢复顺序:先切回录前模式再撤自己断言,中间不出现
                    // 无专注空窗;切回失败时撤断言后再重试一次
                    BOOL restored = !restorePrevious || SBDNDActivateMode(previous);
                    BOOL invalidated = YES;
                    if (tookAssertion) {
                        invalidated = SBDNDInvalidateAssertions();
                        if (invalidated) tookAssertion = NO;
                    }
                    if (!restored && restorePrevious)
                        restored = SBDNDActivateMode(previous);
                    if (invalidated && restored) previousMode = nil;
                    // 撤断言/恢复失败保留状态,下轮录屏开始前先清理,
                    // 不把残留误判为用户手动勿扰
                }
            } @catch (__unused NSException *exception) {
            }
        }
    });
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
    if (SBXObjectIsDeallocating(self)) return;
    if (SBIsDockIconView(self)) SBXRegisterDockIconView(self);
    BOOL ultraClear = sb_dockReflectionUltraClearEnabled;
    if (!ultraClear || !SBIsDockIconView(self)) { // helper 0x35d30
        [objc_getAssociatedObject(self, kSBDockReflectionUltraClearKey) setHidden:YES];
        SBRemoveDockReflection(self);                      // helper 0x3f958
        SBXDockRestoreClips(self);
        return;
    }
    id imageView = SBXDockIconImageView(self);
    if (!imageView) { SBRemoveDockReflection(self); SBXDockRestoreClips(self); return; }
    SBXDockSetClipsOff(self);
    id ultraView = SBEnsureDockReflectionView(self, kSBDockReflectionUltraClearKey);
    UIImage *image = nil;
    if (![imageView isHidden] && [imageView alpha] >= SBConst_0x5b110 && // __const 0x5b110=0.01
        CGRectGetWidth([imageView bounds]) > 0 && CGRectGetHeight([imageView bounds]) > 0) {
        image = SBXDockIconImage(imageView);
    }
    SBLayoutDockReflection(ultraView, self, imageView, image,
                           ultraClear, sb_dockReflectionUltraClearSpacingOffset, 0);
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
- (void)openFolderIcon:(id)arg1 location:(id)arg2 animated:(BOOL)arg3 withCompletion:(void (^)(void))arg4 { // location 为 NSString 对象,写 long 会截断指针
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
- (void)activateApplication:(id)arg1 fromIcon:(id)arg2 location:(id)arg3 activationSettings:(id)arg4 actions:(id)arg5 { // location 为 NSString 对象透传
    if (SBIsApplicationOpenProtected(arg1)) {
        SBOpenProtectionHaptic();
        return;
    }
    %orig(arg1, arg2, arg3, arg4, arg5);
}
%end
%end










// segment=SpringBoard gate=(常驻)
%group G65_SBIconView
%hook SBIconView
// IMP 0x1f168 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (SBXObjectIsDeallocating(self)) return;
    if (SBIsDockIconView(self)) SBXRegisterDockIconView(self); // 双关时也要注册,偏好变更开阴影才能即时刷新
    if (!sb_dockReflectionUltraClearEnabled) {
        if (objc_getAssociatedObject(self, kSBDockReflectionUltraClearKey)) {
            SBRemoveDockReflection(self); // 关开关后清掉已挂的倒影,不能一直残留
            SBXDockRestoreClips(self);
        }
        return;
    }
    if (SBIsDockIconView(self)) SBXDockSetClipsOff(self);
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
    SBXDockRestoreClips(self);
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
    if (!sb_dockReflectionUltraClearEnabled) return; // 热路径快速返回
    id iconView = SBOwningIconView(self);
    if (iconView && SBIsDockIconView(iconView)) SBXRegisterDockIconView(iconView);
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
%group G117_SpringBoard
%hook SpringBoard
// IMP 0x23ee4 (reconstructed, see analysis/reconstruction/)
- (void)applicationDidFinishLaunching:(id)arg1 {
    %orig(arg1);
    sbx_springBoardLaunched = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), SBXLaunchDelayedBlock_68d50);
    // 亮度三滑条等启动完成后再装 hook/碰显示模块,ctor 里调用会卡注销
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ SBXRefreshBrightnessEnhance(); });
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











// segment=SpringBoard gate=(常驻)
%group G146_NCNotificationMasterList
%hook NCNotificationMasterList
// IMP 0x258cc (reconstructed, see analysis/reconstruction/)
- (id)init {
    id result = %orig;
    if (result) SBXSetWeak(&sbx_masterList_74408, result);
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
    if ([result isKindOfClass:objc_getClass("NCNotificationStructuredListViewController")])
        SBXSetWeak(&sbx_notifListVC_74400, result);
    return result;
}
// IMP 0x25980 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLoad {
    %orig;
    SBXSetWeak(&sbx_notifListVC_74400, self);
    if ([self respondsToSelector:@selector(masterList)]) {
        id masterList = [self masterList];
        if (masterList) SBXSetWeak(&sbx_masterList_74408, masterList);
    }
}
// IMP 0x25a48 (reconstructed, see analysis/reconstruction/)
- (void)setMasterList:(id)arg1 {
    %orig(arg1);
    if (arg1) SBXSetWeak(&sbx_masterList_74408, arg1);
}
%end
%end

// 锁屏底部圆角:只裁 CSCoverSheetViewController.view 不够——壁纸/背景材质
// 在滑动容器层,静止与上滑时底部仍是方角,表现为失效。cover sheet 本体、
// 其全屏子视图(背景/scrollView)与滑动容器(SBCoverSheetPrimarySliding-
// ViewController)一起裁,偏好变更时对已存 VC 重刷,不等下次布局。
static void SBXApplyLockScreenBottomCornersToView(UIView *view) {
    if (![view isKindOfClass:[UIView class]]) return;
    CALayer *layer = [view layer];
    if (sb_lockScreenBottomCornersEnabled && sb_lockScreenBottomCornerRadius > 0) {
        [layer setCornerRadius:sb_lockScreenBottomCornerRadius];
        [layer setCornerCurve:kCACornerCurveContinuous];
        [layer setMaskedCorners:kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
        [layer setMasksToBounds:YES];
        [view setClipsToBounds:YES];
    } else if ([layer cornerRadius] != 0 && [layer maskedCorners] == (kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner)) {
        [layer setCornerRadius:0];
        [layer setMasksToBounds:NO];
        [view setClipsToBounds:NO];
    }
}
static void SBXApplyLockScreenBottomCorners(id vc) {
    UIView *view = SBXMsg(vc, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return;
    SBXApplyLockScreenBottomCornersToView(view);
    for (UIView *sub in [view subviews]) {
        if (CGRectEqualToRect([sub frame], [view bounds]))
            SBXApplyLockScreenBottomCornersToView(sub);
    }
}
@interface SBCoverSheetPrimarySlidingViewController : UIViewController
@end
static __weak id sbx_slidingVC;


// 锁屏时间显示秒(机制参考 LSTimeSeconds,干净自写):iOS16 锁屏大时间在
// CSProminentDisplayViewController.view 的 _timeView(CSProminentTimeView),
// 其 _timeFormatter 决定格式。开启时把格式改成带 :ss 并每秒对齐整秒刷新
// _updateTimeString;关闭时恢复原格式。原格式按 formatter 关联保存,只存一次,
// 避免系统 updateTimeFormatter 重置后把带秒格式当原格式存下。
static __weak id sbx_prominentDisplayVC;
static NSTimer *sbx_lockSecondsTimer;
static char sbxKeyOriginalTimeFormat;
static UIView *SBXProminentTimeViewOf(id vc) {
    UIView *view = SBXMsg(vc, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return nil;
    id timeView = SBValueForIvar(view, "_timeView");
    if ([timeView isKindOfClass:[UIView class]]) return timeView;
    return SBXFirstSubviewOfClassName(view, @"CSProminentTimeView", YES);
}
static NSString *SBXSecondsTimeFormat(NSString *original) {
    if ([original containsString:@"ss"]) return original;
    if ([original containsString:@"HH"]) return @"HH:mm:ss";
    if ([original containsString:@"H"]) return @"H:mm:ss";
    if ([original containsString:@"hh"]) return @"hh:mm:ss";
    return @"h:mm:ss";
}
static void SBXApplyLockScreenSeconds(id vc, BOOL enabled) {
    UIView *timeView = SBXProminentTimeViewOf(vc);
    if (!timeView || SBXObjectIsDeallocating(timeView)) return;
    id formatter = SBValueForIvar(timeView, "_timeFormatter");
    if (![formatter isKindOfClass:[NSDateFormatter class]])
        formatter = SBValueForIvar(timeView, "_formatter");
    if (![formatter isKindOfClass:[NSDateFormatter class]])
        formatter = SBXMsg(timeView, NSSelectorFromString(@"timeFormatter"));
    if ([formatter isKindOfClass:[NSDateFormatter class]]) {
        if (enabled) {
            NSString *current = [(NSDateFormatter *)formatter dateFormat] ?: @"";
            NSString *original = objc_getAssociatedObject(formatter, &sbxKeyOriginalTimeFormat);
            if (![original isKindOfClass:[NSString class]] ||
                ![current containsString:@"ss"]) {
                // 当前格式不带秒说明系统刚按 12/24 小时制重置过,以它为新原格式
                original = current;
                objc_setAssociatedObject(formatter, &sbxKeyOriginalTimeFormat, original,
                                         OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
            [(NSDateFormatter *)formatter setDateFormat:SBXSecondsTimeFormat(original)];
        } else {
            NSString *original = objc_getAssociatedObject(formatter, &sbxKeyOriginalTimeFormat);
            if ([original isKindOfClass:[NSString class]] && original.length)
                [(NSDateFormatter *)formatter setDateFormat:original];
            objc_setAssociatedObject(formatter, &sbxKeyOriginalTimeFormat, nil,
                                     OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
    }
    SEL updateSel = NSSelectorFromString(@"_updateTimeString");
    if ([timeView respondsToSelector:updateSel])
        SBXMsgVoid(timeView, updateSel); // void 方法不能按 id 接收返回值
    else if ([timeView respondsToSelector:@selector(updateTimeLabel)])
        SBXMsgVoid(timeView, @selector(updateTimeLabel));
    // 私有刷新方法名/行为不可靠(实机秒不跳):开启时直接把带秒文本
    // 写进时间标签,不依赖 _updateTimeString 是否存在或是否真刷新
    if (enabled && [formatter isKindOfClass:[NSDateFormatter class]]) {
        id label = SBValueForIvar(timeView, "_textLabel");
        if (![label isKindOfClass:[UILabel class]])
            label = SBValueForIvar(timeView, "_timeLabel");
        if (![label isKindOfClass:[UILabel class]])
            label = SBXFirstSubviewOfClassName(timeView, @"AnimatingLabel", YES);
        if (![label isKindOfClass:[UILabel class]])
            label = SBXFirstSubviewOfClassName(timeView, @"UILabel", YES);
        if ([label isKindOfClass:[UILabel class]]) {
            NSString *text = [(NSDateFormatter *)formatter
                stringFromDate:[NSDate date]];
            if (text.length && ![[label text] isEqualToString:text])
                [label setText:text];
        }
    }
    [timeView setNeedsLayout];
}
static void SBXStopLockSecondsTimer(void) {
    [sbx_lockSecondsTimer invalidate];
    sbx_lockSecondsTimer = nil;
}
static void SBXStartLockSecondsTimer(id vc) {
    SBXStopLockSecondsTimer();
    if (!sb_lockScreenTimeSeconds || !vc) return;
    SBXApplyLockScreenSeconds(vc, YES);
    __weak id weakVC = vc;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval delay = 1.0 - fmod(now, 1.0) + 0.02; // 对齐整秒,秒数不滞后
    sbx_lockSecondsTimer = [[NSTimer alloc]
        initWithFireDate:[NSDate dateWithTimeIntervalSinceNow:delay]
                interval:1.0 repeats:YES
                   block:^(NSTimer *timer) {
                       id strongVC = weakVC;
                       if (!sb_lockScreenTimeSeconds || !strongVC) {
                           SBXStopLockSecondsTimer();
                           return;
                       }
                       if ([[strongVC view] window])
                           SBXApplyLockScreenSeconds(strongVC, YES);
                       else
                           SBXStopLockSecondsTimer(); // 息屏/消失后停表,出现时再启
                   }];
    [[NSRunLoop mainRunLoop] addTimer:sbx_lockSecondsTimer
                              forMode:NSRunLoopCommonModes];
}
static void SBXRefreshLockScreenSeconds(void) {
    id vc = sbx_prominentDisplayVC;
    if (sb_lockScreenTimeSeconds && vc)
        SBXStartLockSecondsTimer(vc);
    else {
        SBXStopLockSecondsTimer();
        if (vc) SBXApplyLockScreenSeconds(vc, NO);
    }
}
@interface CSProminentDisplayViewController : UIViewController
@end
@interface CSProminentTimeView (SystemBoxSeconds)
- (void)updateTimeFormatter;
@end
%group GLockScreenSeconds
%hook CSProminentDisplayViewController
- (void)viewWillAppear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetWeak(&sbx_prominentDisplayVC, self);
    if (sb_lockScreenTimeSeconds) SBXStartLockSecondsTimer(self);
    else SBXApplyLockScreenSeconds(self, NO);
}
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetWeak(&sbx_prominentDisplayVC, self);
    if (sb_lockScreenTimeSeconds && !sbx_lockSecondsTimer)
        SBXStartLockSecondsTimer(self);
}
- (void)viewWillDisappear:(BOOL)arg1 {
    SBXStopLockSecondsTimer(); // 消失/息屏停表;viewWillAppear/cover sheet 出现/didMoveToWindow 再启
    %orig(arg1);
}
- (void)viewDidDisappear:(BOOL)arg1 {
    SBXStopLockSecondsTimer();
    %orig(arg1);
}
- (void)dealloc {
    if (sbx_prominentDisplayVC == self) sbx_prominentDisplayVC = nil;
    %orig;
}
%end
%hook CSProminentTimeView
- (void)didMoveToWindow {
    %orig;
    if (![self window]) { SBXStopLockSecondsTimer(); return; }
    if (sb_lockScreenTimeSeconds &&
        sbx_prominentDisplayVC && !sbx_lockSecondsTimer)
        SBXStartLockSecondsTimer(sbx_prominentDisplayVC);
}
- (void)updateTimeFormatter {
    %orig; // 系统按分钟重置格式后,开启状态下立即补回带秒格式
    if (!sb_lockScreenTimeSeconds) return;
    id formatter = SBValueForIvar(self, "_timeFormatter");
    if (![formatter isKindOfClass:[NSDateFormatter class]])
        formatter = SBValueForIvar(self, "_formatter");
    if (![formatter isKindOfClass:[NSDateFormatter class]]) return;
    NSString *current = [(NSDateFormatter *)formatter dateFormat] ?: @"";
    NSString *original = objc_getAssociatedObject(formatter, &sbxKeyOriginalTimeFormat);
    if (![original isKindOfClass:[NSString class]] ||
        ![current containsString:@"ss"]) {
        original = current; // 系统按 12/24 小时制重置后更新原格式
        objc_setAssociatedObject(formatter, &sbxKeyOriginalTimeFormat, original,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    [(NSDateFormatter *)formatter setDateFormat:SBXSecondsTimeFormat(original)];
}
- (void)layoutSubviews {
    %orig;
    if (!sb_lockScreenTimeSeconds) return;
    if ([self window] && sbx_prominentDisplayVC && !sbx_lockSecondsTimer)
        SBXStartLockSecondsTimer(sbx_prominentDisplayVC);
    // 带秒后文本变宽:把时间标签扩到实测宽度并居中,防截断/偏左
    id label = SBValueForIvar(self, "_textLabel");
    if (![label isKindOfClass:[UILabel class]])
        label = SBXFirstSubviewOfClassName(self, @"AnimatingLabel", YES);
    if (![label isKindOfClass:[UILabel class]]) return;
    UILabel *timeLabel = label;
    NSString *text = [timeLabel text];
    if ([text componentsSeparatedByString:@":"].count < 3) return;
    UIFont *font = [timeLabel font];
    if (!font) return;
    CGFloat width = ceil([text sizeWithAttributes:@{NSFontAttributeName: font}].width) + 4;
    CGFloat maxWidth = [self bounds].size.width;
    if (maxWidth > 0) width = MIN(width, maxWidth);
    CGRect frame = [timeLabel frame];
    if (fabs(frame.size.width - width) < 0.5 &&
        fabs(CGRectGetMidX(frame) - maxWidth / 2) < 0.5) return;
    frame.size.width = width;
    frame.origin.x = (maxWidth - width) / 2;
    [timeLabel setFrame:frame];
}
%end
%end

// MagSafe 充电动画(机制参考 MagSafeEnabler,干净自写):有线/普通无线
// 充电也显示原生 MagSafe 圆环动画。CSPowerChangeObserver 更新后把
// 无线充电标记置真,充电动画类型固定为 MagSafe 圆环(1)。
@interface CSPowerChangeObserver : NSObject
- (void)setIsConnectedToWirelessInternalCharger:(BOOL)arg1;
@end
%group GMagSafeAnimation
%hook CSPowerChangeObserver
- (void)update {
    %orig;
    if (!sb_magSafeChargingAnimation ||
        ![self respondsToSelector:@selector(setIsConnectedToWirelessInternalCharger:)])
        return;
    // 先判充电状态再置无线标记:未充电不置。私有充电 selector 未验证,
    // 用公开 UIDevice batteryState;Unknown 时保留原行为(fail-closed 不猜)。
    UIDeviceBatteryState state = [[UIDevice currentDevice] batteryState];
    if (state == UIDeviceBatteryStateUnplugged) return;
    [self setIsConnectedToWirelessInternalCharger:YES];
}
%end
%hook CSLockScreenChargingSettings
- (NSInteger)wirelessChargingAnimationType {
    return sb_magSafeChargingAnimation ? 1 : %orig;
}
- (void)setWirelessChargingAnimationType:(NSInteger)arg1 {
    %orig(sb_magSafeChargingAnimation ? 1 : arg1);
}
%end
%end

// 亮度增强(按 com.love.betterccbrightness 1.0.2 规格干净自写):
// 长按控制中心亮度模块展开页三滑条——左降低白点强度、中间原生亮度、
// 右夜览强度,左右滑条下带对应开关按钮。降低白点走 MediaAccessibility/
// libAccessibility 的 AXS 接口,夜览走 CoreBrightness CBClient,全部
// dlsym/NSClassFromString 动态解析、fail-closed:接口缺失只不显示对应
// 滑条,绝不崩 SpringBoard。安装延迟到 applicationDidFinishLaunching
// 之后(ctor 里触碰 UIScreen/显示模块会触发 SpringBoard 未初始化断言
// 卡注销,ips 实锤),类晚加载时有限次重试补装。
static __weak id sbx_displayVC = nil;
static BOOL sbx_brightnessHookInstalled = NO;
static BOOL sbx_brightnessLayoutBusy = NO;
static NSInteger sbx_brightnessAttempts = 0;
static const void *kSBXWhiteSlider = &kSBXWhiteSlider;
static const void *kSBXNightSlider = &kSBXNightSlider;
static const void *kSBXWhiteButtonVC = &kSBXWhiteButtonVC;
static const void *kSBXNightButtonVC = &kSBXNightButtonVC;
static const void *kSBXAutoBrightButtonVC = &kSBXAutoBrightButtonVC;
static const void *kSBXAutoLockButtonVC = &kSBXAutoLockButtonVC;
static const void *kSBXNativeNightFooterView = &kSBXNativeNightFooterView;
static NSTimeInterval sbx_whiteUserSetAt = 0;
static NSTimeInterval sbx_nightUserSetAt = 0;
static long long sbx_prevMaxInactivity = 0;
// 圆钮乐观状态:点按先刷 UI、系统调用异步,防 AXS/BKS/CB/MC 同步调用卡主线程不跟手;
// opt 新鲜期内布局刷新不回读覆盖,免状态翻回去。last 为最近已知状态(-1 未知)
static NSInteger sbx_lastWhite = -1, sbx_lastNight = -1, sbx_lastAutoBright = -1, sbx_lastAutoLock = -1;
static NSInteger sbx_optWhite = -1, sbx_optNight = -1, sbx_optAutoBright = -1, sbx_optAutoLock = -1;
static NSTimeInterval sbx_optWhiteAt = 0, sbx_optNightAt = 0, sbx_optAutoBrightAt = 0, sbx_optAutoLockAt = 0;
static NSTimeInterval sbx_stateReadAt = 0;
static BOOL SBXOptFresh(NSInteger opt, NSTimeInterval at) {
    return opt >= 0 && [NSDate timeIntervalSinceReferenceDate] - at < 1.5;
}
static const void *kSBXNativeSliderFrame = &kSBXNativeSliderFrame;
static const void *kSBXSliderEditing = &kSBXSliderEditing;
static const void *kSBXOurSliderTag = &kSBXOurSliderTag;

typedef BOOL (*SBXAXSGetEnabledFn)(void);
typedef void (*SBXAXSSetEnabledFn)(BOOL);
typedef double (*SBXMAGetIntensityFn)(void);
typedef void (*SBXMASetIntensityFn)(double);
typedef BOOL (*SBXAutoBrightGetFn)(void);
typedef void (*SBXAutoBrightSetFn)(BOOL);
static SBXAutoBrightGetFn sbxAXSAutoBrightness = NULL;
static SBXAutoBrightSetFn sbxBKSSetAutoBrightness = NULL;
static SBXAXSGetEnabledFn sbxAXSGetWhitePoint = NULL;
static SBXAXSSetEnabledFn sbxAXSSetWhitePoint = NULL;
static SBXMAGetIntensityFn sbxMAGetWhiteIntensity = NULL;
static SBXMASetIntensityFn sbxMASetWhiteIntensity = NULL;
static id sbxCBClient = nil;
static BOOL sbxBrightnessAPIsResolved = NO;

static void SBXResolveBrightnessAPIs(void) {
    if (sbxBrightnessAPIsResolved) return;
    // 不把失败钉死:缺哪块补哪块,框架晚加载后下次布局再解析;
    // dlsym 用 dlopen 句柄,不依赖符号已进入全局作用域
    static NSTimeInterval lastTry = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastTry < 0.5) return;
    lastTry = now;
    if (!sbxAXSGetWhitePoint || !sbxAXSSetWhitePoint) {
        void *h = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY);
        if (h) {
            // 原包导入符号 __AXS...(C 名带下划线),dlsym 少下划线恒 NULL:
            // 白点开关恒关、左滑条恒 0% 弹回的根因
            if (!sbxAXSGetWhitePoint)
                sbxAXSGetWhitePoint = (SBXAXSGetEnabledFn)dlsym(h, "_AXSReduceWhitePointEnabled");
            if (!sbxAXSSetWhitePoint)
                sbxAXSSetWhitePoint = (SBXAXSSetEnabledFn)dlsym(h, "_AXSSetReduceWhitePointEnabled");
            if (!sbxAXSAutoBrightness)
                sbxAXSAutoBrightness = (SBXAutoBrightGetFn)dlsym(h, "_AXSAutoBrightnessEnabled");
        }
    }
    if (!sbxMAGetWhiteIntensity || !sbxMASetWhiteIntensity) {
        void *h = dlopen("/System/Library/Frameworks/MediaAccessibility.framework/MediaAccessibility", RTLD_LAZY);
        if (h) {
            if (!sbxMAGetWhiteIntensity)
                sbxMAGetWhiteIntensity = (SBXMAGetIntensityFn)dlsym(h, "MADisplayFilterPrefGetReduceWhitePointIntensity");
            if (!sbxMASetWhiteIntensity)
                sbxMASetWhiteIntensity = (SBXMASetIntensityFn)dlsym(h, "MADisplayFilterPrefSetReduceWhitePointIntensity");
        }
    }
    if (!sbxBKSSetAutoBrightness) {
        void *h = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
        if (h) sbxBKSSetAutoBrightness = (SBXAutoBrightSetFn)dlsym(h, "BKSDisplayBrightnessSetAutoBrightnessEnabled");
    }
    if (!sbxCBClient) {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY);
        @try {
            // 原包走 SBHarmonyController 现有 client,不新建 CBClient
            Class harmonyCls = NSClassFromString(@"SBHarmonyController");
            id harmony = nil;
            for (NSString *name in @[@"sharedInstance", @"sharedController"]) {
                SEL sel = NSSelectorFromString(name);
                if ([harmonyCls respondsToSelector:sel]) {
                    harmony = ((id (*)(id, SEL))objc_msgSend)(harmonyCls, sel);
                    if (harmony) break;
                }
            }
            for (NSString *name in @[@"blueLightClient", @"harmonyClient", @"client"]) {
                SEL sel = NSSelectorFromString(name);
                if ([harmony respondsToSelector:sel]) {
                    id c = ((id (*)(id, SEL))objc_msgSend)(harmony, sel);
                    if ([c respondsToSelector:NSSelectorFromString(@"getStrength:")]) {
                        sbxCBClient = c;
                        break;
                    }
                }
            }
            if (!sbxCBClient &&
                [harmony respondsToSelector:NSSelectorFromString(@"getStrength:")])
                sbxCBClient = harmony;
        } @catch (__unused NSException *e) {}
    }
    if (!sbxCBClient) {
        @try {
            Class cls = NSClassFromString(@"CBClient");
            id client = cls ? [[cls alloc] init] : nil;
            // getStrength:/setStrength:commit: 在 blueLightClient 上,
            // CBClient 本体不响应会让夜览滑条永不出现
            id blue = nil;
            SEL blueSel = NSSelectorFromString(@"blueLightClient");
            if ([client respondsToSelector:blueSel])
                blue = ((id (*)(id, SEL))objc_msgSend)(client, blueSel);
            if (!blue) {
                Class blueCls = NSClassFromString(@"CBBlueLightClient");
                if (blueCls) blue = [[blueCls alloc] init];
            }
            static id sbxCBClientOwner;
            sbxCBClientOwner = client;
            sbxCBClient = blue ?: client;
        } @catch (__unused NSException *e) { sbxCBClient = nil; }
    }
    sbxBrightnessAPIsResolved = sbxAXSGetWhitePoint && sbxAXSSetWhitePoint &&
        sbxMAGetWhiteIntensity && sbxMASetWhiteIntensity && sbxCBClient;
}
static BOOL SBXWhitePointAvailable(void) {
    SBXResolveBrightnessAPIs();
    return sbxAXSGetWhitePoint && sbxAXSSetWhitePoint &&
           sbxMAGetWhiteIntensity && sbxMASetWhiteIntensity;
}
static BOOL SBXWhitePointEnabled(void) {
    return SBXWhitePointAvailable() && sbxAXSGetWhitePoint();
}
// 原包反向映射:滑条上=强度小,值=1-(强度-0.25)/0.75
static float SBXWhitePointSliderValue(void) {
    if (!SBXWhitePointAvailable()) return 0;
    double intensity = sbxMAGetWhiteIntensity(); // 原包 double,写 float 读到垃圾值
    if (!isfinite(intensity)) intensity = 0.25;
    return MAX(0.0f, MIN(1.0f, (float)(1.0 - (intensity - 0.25) / 0.75)));
}
static void SBXSetWhitePointSliderValue(float value) {
    if (!SBXWhitePointAvailable() || !isfinite(value)) return;
    double intensity = 0.25 + (1.0 - MAX(0.0f, MIN(1.0f, value))) * 0.75;
    sbxMASetWhiteIntensity(intensity);
    if (!sbxAXSGetWhitePoint()) sbxAXSSetWhitePoint(YES); // 滑动即开启
}
static BOOL SBXNightShiftAvailable(void) {
    SBXResolveBrightnessAPIs();
    return sbxCBClient &&
        [sbxCBClient respondsToSelector:NSSelectorFromString(@"getStrength:")] &&
        [sbxCBClient respondsToSelector:NSSelectorFromString(@"setStrength:commit:")];
}
static float SBXNightShiftStrength(void) {
    if (!SBXNightShiftAvailable()) return 0;
    float strength = 0;
    @try {
        BOOL ok = ((BOOL (*)(id, SEL, float *))objc_msgSend)(
            sbxCBClient, NSSelectorFromString(@"getStrength:"), &strength);
        if (!ok || !isfinite(strength)) return 0;
    } @catch (__unused NSException *e) { return 0; }
    return MAX(0.0f, MIN(1.0f, strength));
}
static BOOL SBXNightShiftEnabled(void) {
    if (SBXNightShiftAvailable()) {
        @try {
            SEL getSel = NSSelectorFromString(@"getEnabled:");
            if ([sbxCBClient respondsToSelector:getSel]) {
                BOOL enabled = NO;
                BOOL ok = ((BOOL (*)(id, SEL, BOOL *))objc_msgSend)(sbxCBClient, getSel, &enabled);
                if (ok) return enabled;
            }
            for (NSString *name in @[@"isEnabled", @"blueLightReductionEnabled"]) {
                SEL sel = NSSelectorFromString(name);
                if ([sbxCBClient respondsToSelector:sel])
                    return ((BOOL (*)(id, SEL))objc_msgSend)(sbxCBClient, sel);
            }
        } @catch (__unused NSException *e) {}
    }
    // 兜底:镜像原生 footer 夜览钮副标题(原包夜览钮就是原生钮,状态系统刷)
    @try {
        id vc = sbx_displayVC;
        for (NSString *key in @[@"_footerButtons", @"footerButtons", @"_buttons", @"buttons"]) {
            id arr = nil;
            @try { arr = [vc valueForKey:key]; } @catch (__unused NSException *e) {}
            if (![arr isKindOfClass:[NSArray class]]) continue;
            for (id btn in arr) {
                NSString *title = nil, *subtitle = nil;
                @try { title = [btn valueForKey:@"title"]; } @catch (__unused NSException *e) {}
                if (![title isKindOfClass:[NSString class]]) continue;
                if (![title containsString:@"夜览"] &&
                    ![title localizedCaseInsensitiveContainsString:@"Night"]) continue;
                @try { subtitle = [btn valueForKey:@"subtitle"]; } @catch (__unused NSException *e) {}
                if ([subtitle isKindOfClass:[NSString class]])
                    return [subtitle containsString:@"打开"] ||
                           [subtitle localizedCaseInsensitiveContainsString:@"On"];
            }
        }
    } @catch (__unused NSException *e) {}
    return NO;
}
static BOOL SBXAutoBrightnessEnabled(void) {
    SBXResolveBrightnessAPIs();
    return sbxAXSAutoBrightness && sbxAXSAutoBrightness();
}
static void SBXSetAutoBrightnessEnabled(BOOL enabled) {
    SBXResolveBrightnessAPIs();
    if (sbxBKSSetAutoBrightness) sbxBKSSetAutoBrightness(enabled);
}
// 自动锁定钮:maxInactivity 永不=INT_MAX,开=恢复上次有限值(无记录 300 秒)
static id SBXMCConnection(NSString **settingOut) {
    static id conn = nil;
    static NSString *setting = nil;
    if (!conn) {
        void *h = dlopen("/System/Library/PrivateFrameworks/ManagedConfiguration.framework/ManagedConfiguration", RTLD_LAZY);
        if (h) {
            Class cls = NSClassFromString(@"MCProfileConnection");
            if (cls) {
                @try { conn = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedConnection)); }
                @catch (__unused NSException *e) {}
                setting = @"maxInactivity";
                NSString * __unsafe_unretained *sym =
                    (NSString * __unsafe_unretained *)dlsym(h, "MCFeatureAutoLockTime");
                if (sym && *sym) setting = *sym;
            }
        }
    }
    if (settingOut) *settingOut = setting;
    return conn;
}
static long long SBXMaxInactivity(void) {
    NSString *setting = nil;
    id conn = SBXMCConnection(&setting);
    if (!conn || !setting) return -1;
    id cur = nil;
    @try { cur = [conn performSelector:@selector(effectiveValueForSetting:) withObject:setting]; }
    @catch (__unused NSException *e) { return -1; }
    if ([cur isKindOfClass:[NSNumber class]]) return [cur longLongValue];
    if ([cur isKindOfClass:[NSDictionary class]] &&
        [cur[@"value"] isKindOfClass:[NSNumber class]])
        return [cur[@"value"] longLongValue];
    return -1;
}
static BOOL SBXAutoLockEnabled(void) {
    long long v = SBXMaxInactivity();
    if (v > 0 && v < 2147483647LL) sbx_prevMaxInactivity = v;
    return v > 0 && v < 2147483647LL;
}
static void SBXSetAutoLockEnabled(BOOL enabled) {
    NSString *setting = nil;
    id conn = SBXMCConnection(&setting);
    SEL sel = @selector(setValue:forSetting:passcode:completion:);
    if (!conn || !setting || ![conn respondsToSelector:sel]) return;
    long long cur = SBXMaxInactivity();
    if (cur > 0 && cur < 2147483647LL) sbx_prevMaxInactivity = cur;
    NSNumber *val = enabled ? @(sbx_prevMaxInactivity > 0 ? sbx_prevMaxInactivity : 300)
                            : @(2147483647LL);
    @try {
        NSMethodSignature *sig = [conn methodSignatureForSelector:sel];
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = conn;
        inv.selector = sel;
        [inv setArgument:&val atIndex:2];
        [inv setArgument:&setting atIndex:3];
        id passcode = nil;
        [inv setArgument:&passcode atIndex:4];
        void (^completion)(void) = ^{};
        [inv setArgument:&completion atIndex:5];
        [inv retainArguments];
        [inv invoke];
    } @catch (__unused NSException *e) {}
}
static void SBXSetNightShiftEnabled(BOOL enabled) {
    if (!SBXNightShiftAvailable()) return;
    @try {
        for (NSString *name in @[@"setEnabled:", @"setBlueLightReductionEnabled:"]) {
            SEL sel = NSSelectorFromString(name);
            if ([sbxCBClient respondsToSelector:sel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(sbxCBClient, sel, enabled);
                return;
            }
        }
    } @catch (__unused NSException *e) {}
}
static void SBXSetNightShiftStrength(float strength, BOOL commit) {
    if (!SBXNightShiftAvailable() || !isfinite(strength)) return;
    @try {
        ((void (*)(id, SEL, float, BOOL))objc_msgSend)(
            sbxCBClient, NSSelectorFromString(@"setStrength:commit:"),
            MAX(0.0f, MIN(1.0f, strength)), commit);
    } @catch (__unused NSException *e) {}
    if (strength > 0.001f && !SBXNightShiftEnabled()) SBXSetNightShiftEnabled(YES);
}

static float SBXSliderValue(id slider) {
    if (![slider respondsToSelector:@selector(value)]) return 0;
    float v = ((float (*)(id, SEL))objc_msgSend)(slider, @selector(value));
    return isfinite(v) ? MAX(0.0f, MIN(1.0f, v)) : 0;
}
static void SBXSetSliderValue(id slider, float value) {
    if (!slider || !isfinite(value)) return;
    value = MAX(0.0f, MIN(1.0f, value));
    if (fabsf(SBXSliderValue(slider) - value) < 0.001f) return;
    // 原包只发无动画 setValue:,不用 setValue:animated:
    if ([slider respondsToSelector:@selector(setValue:)])
        ((void (*)(id, SEL, float))objc_msgSend)(slider, @selector(setValue:), value);
}
static UIView *SBXFindNativeBrightnessSlider(UIView *view) {
    UIView *best = nil;
    CGFloat bestArea = 0;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        for (UIView *sub in v.subviews) [stack addObject:sub];
        if (v == view || objc_getAssociatedObject(v, kSBXOurSliderTag)) continue;
        Class sliderCls = NSClassFromString(@"CCUIContinuousSliderView");
        if (!sliderCls || ![v isKindOfClass:sliderCls]) continue;
        CGFloat area = v.bounds.size.width * v.bounds.size.height;
        if (area > bestArea) { bestArea = area; best = v; }
    }
    return best;
}
// 原生亮度滑条不在展开页 VC 子树里(在模块容器层),只搜 root 永远
// 找不到、三滑条永不出现。改从 window 全树找与展开页相交的最大滑条。
static UIView *SBXFindNativeBrightnessSliderInWindow(UIView *root) {
    UIView *found = SBXFindNativeBrightnessSlider(root);
    if (found) return found;
    UIWindow *window = root.window;
    if (!window) return nil;
    CGRect rootInWindow = [root convertRect:root.bounds toView:window];
    UIView *best = nil;
    CGFloat bestArea = 0;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
    Class sliderCls = NSClassFromString(@"CCUIContinuousSliderView");
    if (!sliderCls) return nil;
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        for (UIView *sub in v.subviews) [stack addObject:sub];
        if (objc_getAssociatedObject(v, kSBXOurSliderTag)) continue;
        if (![v isKindOfClass:sliderCls] || v.hidden || v.alpha < 0.01) continue;
        CGRect inWindow = [v convertRect:v.bounds toView:window];
        if (!CGRectIntersectsRect(inWindow, rootInWindow)) continue;
        CGFloat area = inWindow.size.width * inWindow.size.height;
        if (area > bestArea) { bestArea = area; best = v; }
    }
    return best;
}
// 原包滑条就是 [CCUIContinuousSliderView new],外观全靠 -init 默认构造,
// 不用 initWithFrame:,滑条内不加任何 glyph(图标只在上方原生圆钮里)
static id SBXMakeSideSlider(id vc, SEL changeSel) {
    Class cls = NSClassFromString(@"CCUIContinuousSliderView");
    if (!cls) return nil;
    id slider = [cls new];
    if (!slider) return nil;
    objc_setAssociatedObject(slider, kSBXOurSliderTag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [slider setTranslatesAutoresizingMaskIntoConstraints:YES];
    SEL glyphSel = NSSelectorFromString(@"setGlyphVisible:");
    if ([slider respondsToSelector:glyphSel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(slider, glyphSel, NO);
    if ([slider isKindOfClass:[UIControl class]]) {
        [(UIControl *)slider addTarget:vc action:changeSel
                      forControlEvents:UIControlEventValueChanged];
        [(UIControl *)slider addTarget:vc action:@selector(sbx_sliderEditingDidBegin:)
                      forControlEvents:UIControlEventEditingDidBegin];
        [(UIControl *)slider addTarget:vc action:@selector(sbx_sliderEditingDidEnd:)
                      forControlEvents:UIControlEventEditingDidEnd |
                                       UIControlEventTouchUpInside |
                                       UIControlEventTouchUpOutside |
                                       UIControlEventTouchCancel];
    }
    return slider;
}
static UIView *SBXButtonVCView(id btnVC) {
    if (![btnVC isKindOfClass:[UIViewController class]]) return nil;
    UIView *view = nil;
    @try { view = [(UIViewController *)btnVC view]; } @catch (__unused NSException *e) {}
    return [view isKindOfClass:[UIView class]] ? view : nil;
}
// 原生圆钮 CCUILabeledRoundButtonViewController,动态解析 fail-closed:
// 类/init/glyph 任一缺失就回退无按钮,绝不崩 SpringBoard。返回的 VC 由
// 调用方用 associated object 强引用防释放,view 挂到展开页 root。
static id SBXMakeSideButtonVC(id vc, NSString *symbol, NSString *title,
                              UIColor *highlightColor, SEL action) {
    Class cls = NSClassFromString(@"CCUILabeledRoundButtonViewController");
    SEL initSel = NSSelectorFromString(@"initWithGlyphImage:highlightColor:useLightStyle:");
    UIImage *glyph = [UIImage systemImageNamed:symbol];
    if (!cls || !glyph || ![cls instancesRespondToSelector:initSel]) return nil;
    id btnVC = nil;
    @try {
        // 强引用承接 alloc 再赋值 init 结果,ARC  retain/release 自行配平
        btnVC = [cls alloc];
        btnVC = ((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(
            btnVC, initSel, glyph, highlightColor, NO);
    } @catch (__unused NSException *e) { return nil; }
    UIView *view = SBXButtonVCView(btnVC);
    if (!btnVC || !view) return nil;
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(btnVC, @selector(setTitle:), title);
        SEL labelsSel = NSSelectorFromString(@"setLabelsVisible:");
        if ([btnVC respondsToSelector:labelsSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(btnVC, labelsSel, YES);
        SEL subtitleSel = NSSelectorFromString(@"setSubtitle:");
        if ([btnVC respondsToSelector:subtitleSel])
            ((void (*)(id, SEL, id))objc_msgSend)(btnVC, subtitleSel, @"关闭");
    } @catch (__unused NSException *e) {}
    [view setTranslatesAutoresizingMaskIntoConstraints:YES];
    [view setUserInteractionEnabled:YES];
    [view setAccessibilityLabel:title];
    // 点按接线:优先 VC 转发 addTarget,其次 view 本体/子孙 UIControl,
    // 都没有才挂 tap 手势(不取消原触摸,保留原生按压反馈)
    SEL addTargetSel = NSSelectorFromString(@"addTarget:action:forControlEvents:");
    BOOL wired = NO;
    @try {
        if ([btnVC respondsToSelector:addTargetSel]) {
            ((void (*)(id, SEL, id, SEL, NSUInteger))objc_msgSend)(
                btnVC, addTargetSel, vc, action, UIControlEventTouchUpInside);
            wired = YES;
        }
    } @catch (__unused NSException *e) {}
    if (!wired && [view isKindOfClass:[UIControl class]]) {
        [(UIControl *)view addTarget:vc action:action
                    forControlEvents:UIControlEventTouchUpInside];
        wired = YES;
    }
    if (!wired) {
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithArray:view.subviews];
        while (stack.count && !wired) {
            UIView *v = stack.firstObject;
            [stack removeObjectAtIndex:0];
            if ([v isKindOfClass:[UIControl class]]) {
                [(UIControl *)v addTarget:vc action:action
                         forControlEvents:UIControlEventTouchUpInside];
                wired = YES;
            } else {
                [stack addObjectsFromArray:v.subviews];
            }
        }
    }
    if (!wired) {
        UITapGestureRecognizer *tap =
            [[UITapGestureRecognizer alloc] initWithTarget:vc action:action];
        tap.cancelsTouchesInView = NO;
        [view addGestureRecognizer:tap];
    }
    return btnVC;
}
// 换圆钮 glyph(自动锁定开=已锁 lock.fill,关=未锁 lock.open.fill):
// 优先原生 setter/KVC,兜底换 view 里最大的 UIImageView 图
static void SBXSetButtonGlyph(id btnVC, NSString *symbol) {
    UIImage *glyph = [UIImage systemImageNamed:symbol];
    if (!btnVC || !glyph) return;
    @try {
        for (NSString *name in @[@"setGlyphImage:", @"setGlyph:"]) {
            SEL sel = NSSelectorFromString(name);
            if ([btnVC respondsToSelector:sel]) {
                ((void (*)(id, SEL, id))objc_msgSend)(btnVC, sel, glyph);
                return;
            }
        }
        for (NSString *key in @[@"glyphImage", @"_glyphImage", @"glyph", @"_glyph"]) {
            @try { [btnVC setValue:glyph forKey:key]; return; }
            @catch (__unused NSException *e) {}
        }
        UIView *view = SBXButtonVCView(btnVC);
        UIImageView *best = nil; CGFloat bestArea = 0;
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view ?: [NSNull null]];
        while (stack.count) {
            id v = stack.lastObject; [stack removeLastObject];
            if (![v isKindOfClass:[UIView class]]) continue;
            [stack addObjectsFromArray:((UIView *)v).subviews];
            if ([v isKindOfClass:[UIImageView class]]) {
                CGFloat area = ((UIView *)v).bounds.size.width * ((UIView *)v).bounds.size.height;
                if (area > bestArea) { bestArea = area; best = v; }
            }
        }
        if (best) best.image = glyph;
    } @catch (__unused NSException *e) {}
}
// 状态刷新参照原生:subtitle 打开/关闭,开启高亮色、关闭灰(highlight)
static void SBXUpdateSideButtonVC(id btnVC, BOOL enabled) {
    if (!btnVC) return;
    @try {
        SEL subtitleSel = NSSelectorFromString(@"setSubtitle:");
        if ([btnVC respondsToSelector:subtitleSel])
            ((void (*)(id, SEL, id))objc_msgSend)(
                btnVC, subtitleSel, enabled ? @"打开" : @"关闭");
        // 原包状态:setEnabled: 控高亮色(setHighlighted: 无效致恒彩色),
        // setUseAlternateBackground:NO,副标题打开/关闭
        SEL enabledSel = NSSelectorFromString(@"setEnabled:");
        if ([btnVC respondsToSelector:enabledSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(btnVC, enabledSel, enabled);
        SEL altSel = NSSelectorFromString(@"setUseAlternateBackground:");
        if ([btnVC respondsToSelector:altSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(btnVC, altSel, NO);
    } @catch (__unused NSException *e) {}
}
// 原生 glyph package 显隐:启用且布局成功才藏,关开关/布局失败恢复
static void SBXSetPackageViewHidden(id vc, BOOL hidden) {
    @try {
        id packageView = [vc valueForKey:@"_packageView"];
        if ([packageView isKindOfClass:[UIView class]])
            [(UIView *)packageView setHidden:hidden];
    } @catch (__unused NSException *e) {}
}
// 按钮尺寸参照 footer styleModeButton.view,取不到宽用 64
static CGSize SBXSideButtonSize(id vc, UIView *btnView) {
    CGFloat width = 0, height = 0;
    @try {
        id styleButton = nil;
        for (NSString *key in @[@"styleModeButton", @"_styleModeButton"]) {
            @try { styleButton = [vc valueForKey:key]; } @catch (__unused NSException *e) {}
            if (styleButton) break;
        }
        UIView *styleView = [styleButton isKindOfClass:[UIView class]]
            ? (UIView *)styleButton : SBXButtonVCView(styleButton);
        width = styleView.bounds.size.width;
        height = styleView.bounds.size.height;
    } @catch (__unused NSException *e) {}
    if (!(width >= 40 && width <= 160)) width = 64;
    if (!(height >= 44 && height <= 220)) {
        height = btnView.bounds.size.height;
        if (!(height >= 44 && height <= 220)) {
            CGSize fit = CGSizeZero;
            @try { fit = [btnView sizeThatFits:CGSizeMake(width, 1000)]; }
            @catch (__unused NSException *e) {}
            height = (fit.height >= 44 && fit.height <= 220)
                ? fit.height : width + 28; // 圆钮 + 标题/副标题两行
        }
    }
    return CGSizeMake(width, height);
}
static void SBXLayoutBrightnessSliders(id vc);
static void SBXRefreshBrightnessValues(id vc) {
    if (!vc) return;
    id white = objc_getAssociatedObject(vc, kSBXWhiteSlider);
    id night = objc_getAssociatedObject(vc, kSBXNightSlider);
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (white && !objc_getAssociatedObject(white, kSBXSliderEditing) &&
        now - sbx_whiteUserSetAt > 1.0)
        SBXSetSliderValue(white, SBXWhitePointSliderValue());
    if (night && !objc_getAssociatedObject(night, kSBXSliderEditing) &&
        now - sbx_nightUserSetAt > 1.0)
        SBXSetSliderValue(night, SBXNightShiftStrength());
    // 状态读缓存 0.5 秒:布局高频调用,MC effectiveValue 是同步 XPC,
    // 每次布局都读会拖慢展开页;乐观状态新鲜期内以乐观值为准
    if (now - sbx_stateReadAt > 0.5 || sbx_lastWhite < 0) {
        sbx_stateReadAt = now;
        if (!SBXOptFresh(sbx_optWhite, sbx_optWhiteAt)) sbx_lastWhite = SBXWhitePointEnabled();
        if (!SBXOptFresh(sbx_optNight, sbx_optNightAt)) sbx_lastNight = SBXNightShiftEnabled();
        if (!SBXOptFresh(sbx_optAutoBright, sbx_optAutoBrightAt)) sbx_lastAutoBright = SBXAutoBrightnessEnabled();
        if (!SBXOptFresh(sbx_optAutoLock, sbx_optAutoLockAt)) sbx_lastAutoLock = SBXAutoLockEnabled();
    }
    SBXUpdateSideButtonVC(objc_getAssociatedObject(vc, kSBXWhiteButtonVC),
                          SBXOptFresh(sbx_optWhite, sbx_optWhiteAt) ? sbx_optWhite : sbx_lastWhite);
    SBXUpdateSideButtonVC(objc_getAssociatedObject(vc, kSBXNightButtonVC),
                          SBXOptFresh(sbx_optNight, sbx_optNightAt) ? sbx_optNight : sbx_lastNight);
    SBXUpdateSideButtonVC(objc_getAssociatedObject(vc, kSBXAutoBrightButtonVC),
                          SBXOptFresh(sbx_optAutoBright, sbx_optAutoBrightAt) ? sbx_optAutoBright : sbx_lastAutoBright);
    id autoLockBtnVC = objc_getAssociatedObject(vc, kSBXAutoLockButtonVC);
    BOOL autoLockOn = SBXOptFresh(sbx_optAutoLock, sbx_optAutoLockAt) ? sbx_optAutoLock : sbx_lastAutoLock;
    SBXUpdateSideButtonVC(autoLockBtnVC, autoLockOn);
    // 锁定图标随状态:开=已锁,关=未锁;只在变化时换图,免布局热路径反复设
    static NSInteger sbx_lockGlyphState = -1;
    if (autoLockBtnVC && sbx_lockGlyphState != autoLockOn) {
        sbx_lockGlyphState = autoLockOn;
        SBXSetButtonGlyph(autoLockBtnVC, autoLockOn ? @"lock.fill" : @"lock.open.fill");
    }
    // 左右百分比:值没变时 setValue: 早退不触发 hook,这里补刷一次
    if (white) SBHelper_0x390d8(white);
    if (night) SBHelper_0x390d8(night);
}
static void SBXSetFrameIfNeeded(UIView *view, CGRect frame) {
    if (view && !CGRectEqualToRect(view.frame, frame)) view.frame = frame;
}
static const void *kSBXWhiteMaterial = &kSBXWhiteMaterial;
static const void *kSBXNightMaterial = &kSBXNightMaterial;
static UIView *SBXMakeSideMaterial(void) {
    Class cls = NSClassFromString(@"CCUIControlCenterMaterialView");
    SEL sel = NSSelectorFromString(@"_darkMaterialView");
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    id v = nil;
    @try { v = ((id (*)(id, SEL))objc_msgSend)(cls, sel); } @catch (__unused NSException *e) {}
    if (![v isKindOfClass:[UIView class]]) return nil;
    [(UIView *)v setTranslatesAutoresizingMaskIntoConstraints:YES];
    [(UIView *)v setUserInteractionEnabled:NO];
    return v;
}
static void SBXLayoutBrightnessSliders(id vc) {
    if (!vc || sbx_brightnessLayoutBusy) return;
    if (![NSThread isMainThread]) return;
    UIView *root = nil;
    @try { root = [(UIViewController *)vc view]; } @catch (__unused NSException *e) {}
    if (![root isKindOfClass:[UIView class]]) return;
    sbx_brightnessLayoutBusy = YES;
    @try {
        id white = objc_getAssociatedObject(vc, kSBXWhiteSlider);
        id night = objc_getAssociatedObject(vc, kSBXNightSlider);
        id whiteBtnVC = objc_getAssociatedObject(vc, kSBXWhiteButtonVC);
        id nightBtnVC = objc_getAssociatedObject(vc, kSBXNightButtonVC);
        UIView *whiteBtnView = SBXButtonVCView(whiteBtnVC);
        UIView *nightBtnView = SBXButtonVCView(nightBtnVC);
        id autoBrightBtnVC = objc_getAssociatedObject(vc, kSBXAutoBrightButtonVC);
        id autoLockBtnVC = objc_getAssociatedObject(vc, kSBXAutoLockButtonVC);
        UIView *autoBrightBtnView = SBXButtonVCView(autoBrightBtnVC);
        UIView *autoLockBtnView = SBXButtonVCView(autoLockBtnVC);
        UIView *nativeNightFooter = objc_getAssociatedObject(vc, kSBXNativeNightFooterView);
        UIView *whiteMat = objc_getAssociatedObject(vc, kSBXWhiteMaterial);
        UIView *nightMat = objc_getAssociatedObject(vc, kSBXNightMaterial);
        if (!sb_brightnessEnhanceEnabled) {
            // 关开关恢复原生:packageView 显示,左右滑条/材质/按钮全藏
            for (UIView *v in @[white ?: [NSNull null], night ?: [NSNull null],
                                whiteBtnView ?: [NSNull null],
                                nightBtnView ?: [NSNull null],
                                autoBrightBtnView ?: [NSNull null],
                                autoLockBtnView ?: [NSNull null],
                                whiteMat ?: [NSNull null], nightMat ?: [NSNull null]])
                if ([v isKindOfClass:[UIView class]]) [v setHidden:YES];
            if (white) SBHelper_0x390d8(white); // 左右百分比一并隐藏
            if (night) SBHelper_0x390d8(night);
            if ([nativeNightFooter isKindOfClass:[UIView class]])
                [nativeNightFooter setHidden:NO];
            SBXSetPackageViewHidden(vc, NO);
            return;
        }
        (void)SBXWhitePointAvailable(); (void)SBXNightShiftAvailable();
        if (!white) {
            white = SBXMakeSideSlider(vc, @selector(sbx_whitePointSliderChanged:));
            if (white) objc_setAssociatedObject(vc, kSBXWhiteSlider, white, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!night) {
            night = SBXMakeSideSlider(vc, @selector(sbx_nightShiftSliderChanged:));
            if (night) objc_setAssociatedObject(vc, kSBXNightSlider, night, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // 原生圆钮:白点 sun.haze.fill + 蓝,夜览 moon.fill + 橙,不偷 footer 按钮
        if (!whiteBtnVC && white) {
            whiteBtnVC = SBXMakeSideButtonVC(vc, @"sun.haze.fill", @"降低白点值",
                                             [UIColor systemBlueColor],
                                             @selector(sbx_whitePointButtonPressed:));
            if (whiteBtnVC)
                objc_setAssociatedObject(vc, kSBXWhiteButtonVC, whiteBtnVC,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            whiteBtnView = SBXButtonVCView(whiteBtnVC);
        }
        if (!nightBtnVC && night) {
            nightBtnVC = SBXMakeSideButtonVC(vc, @"moon.fill", @"夜览",
                                             [UIColor systemOrangeColor],
                                             @selector(sbx_nightShiftButtonPressed:));
            if (nightBtnVC)
                objc_setAssociatedObject(vc, kSBXNightButtonVC, nightBtnVC,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            nightBtnView = SBXButtonVCView(nightBtnVC);
        }
        // 补自动亮度(顶中,绿,sun.max.fill)+自动锁定(底中,开 lock.fill/关 lock.open.fill)
        if (!autoBrightBtnVC) {
            autoBrightBtnVC = SBXMakeSideButtonVC(vc, @"sun.max.fill", @"自动亮度调节",
                                                  [UIColor systemGreenColor],
                                                  @selector(sbx_autoBrightnessButtonPressed:));
            if (autoBrightBtnVC)
                objc_setAssociatedObject(vc, kSBXAutoBrightButtonVC, autoBrightBtnVC,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            autoBrightBtnView = SBXButtonVCView(autoBrightBtnVC);
        }
        if (!autoLockBtnVC) {
            autoLockBtnVC = SBXMakeSideButtonVC(vc, SBXAutoLockEnabled() ? @"lock.fill" : @"lock.open.fill", @"自动锁定",
                                                [UIColor systemGreenColor],
                                                @selector(sbx_autoLockButtonPressed:));
            if (autoLockBtnVC)
                objc_setAssociatedObject(vc, kSBXAutoLockButtonVC, autoLockBtnVC,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            autoLockBtnView = SBXButtonVCView(autoLockBtnVC);
        }
        if (!whiteMat && white) {
            whiteMat = SBXMakeSideMaterial();
            if (whiteMat) objc_setAssociatedObject(vc, kSBXWhiteMaterial, whiteMat, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!nightMat && night) {
            nightMat = SBXMakeSideMaterial();
            if (nightMat) objc_setAssociatedObject(vc, kSBXNightMaterial, nightMat, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // 原包几何:以展开单模块尺寸 W/H/R 为基准,不用 root.bounds 三等分。
        // 侧滑条 0.66W x 0.66H,中心距中轴 W-7,垂直居中(横屏下移 H/6),
        // 开关按钮在滑条上方 H/12,圆角 0.66R,滑条内无 glyph。
        // 几何拿不到就回退原生(packageView 恢复、左右件隐藏),不留半成品。
        typedef CGFloat (*SBXDimFn)(void);
        SBXDimFn widthFn = (SBXDimFn)dlsym(RTLD_DEFAULT,
            "CCUISliderExpandedContentModuleWidth");
        SBXDimFn heightFn = (SBXDimFn)dlsym(RTLD_DEFAULT,
            "CCUISliderExpandedContentModuleHeight");
        SBXDimFn radiusFn = (SBXDimFn)dlsym(RTLD_DEFAULT,
            "CCUISliderExpandedModuleContinuousCornerRadius");
        CGFloat W = widthFn ? widthFn() : 0;
        CGFloat H = heightFn ? heightFn() : 0;
        if (!(W > 0) || !(H > 0) || (!white && !night)) {
            for (UIView *v in @[white ?: [NSNull null], night ?: [NSNull null],
                                whiteBtnView ?: [NSNull null],
                                nightBtnView ?: [NSNull null],
                                autoBrightBtnView ?: [NSNull null],
                                autoLockBtnView ?: [NSNull null],
                                whiteMat ?: [NSNull null], nightMat ?: [NSNull null]])
                if ([v isKindOfClass:[UIView class]]) [v setHidden:YES];
            if ([nativeNightFooter isKindOfClass:[UIView class]])
                [nativeNightFooter setHidden:NO];
            SBXSetPackageViewHidden(vc, NO);
            return;
        }
        BOOL portrait = YES;
        typedef BOOL (*SBXPortraitFn)(id);
        SBXPortraitFn portraitFn = (SBXPortraitFn)dlsym(RTLD_DEFAULT,
            "CCUILayoutShouldBePortrait");
        if (portraitFn) { @try { portrait = portraitFn(root); } @catch (__unused NSException *e) {} }
        CGFloat sliderW = 0.66 * W, sliderH = 0.66 * H;
        CGFloat cx = root.bounds.size.width / 2.0;
        CGFloat cy = root.bounds.size.height / 2.0 + (portrait ? 0 : H / 6.0);
        CGFloat dx = W - 7;
        CGRect whiteFrame = CGRectMake(cx - dx - sliderW / 2.0, cy - sliderH / 2.0,
                                       sliderW, sliderH);
        CGRect nightFrame = CGRectMake(cx + dx - sliderW / 2.0, cy - sliderH / 2.0,
                                       sliderW, sliderH);
        // 材质与滑条同 frame 垫底,同圆角 0.66R
        SBXSetFrameIfNeeded(whiteMat, whiteFrame);
        SBXSetFrameIfNeeded(nightMat, nightFrame);
        SBXSetFrameIfNeeded(white, whiteFrame);
        SBXSetFrameIfNeeded(night, nightFrame);
        if (radiusFn) {
            CGFloat r = 0.66 * radiusFn();
            SEL sel = NSSelectorFromString(@"setContinuousSliderCornerRadius:");
            for (id sl in @[white ?: [NSNull null], night ?: [NSNull null]])
                if ([sl respondsToSelector:sel])
                    ((void (*)(id, SEL, CGFloat))objc_msgSend)(sl, sel, r);
            SEL msel = NSSelectorFromString(@"_setContinuousCornerRadius:");
            for (UIView *m in @[whiteMat ?: [NSNull null], nightMat ?: [NSNull null]]) {
                if (![m isKindOfClass:[UIView class]]) continue;
                if ([m respondsToSelector:msel]) {
                    ((void (*)(id, SEL, CGFloat))objc_msgSend)(m, msel, r);
                } else {
                    // 兜底防方角露出:layer 圆角 + continuous + 裁剪
                    m.layer.cornerRadius = r;
                    m.layer.cornerCurve = kCACornerCurveContinuous;
                    m.layer.masksToBounds = YES;
                }
            }
        }
        SEL glyphSel = NSSelectorFromString(@"setGlyphVisible:");
        for (id sl in @[white ?: [NSNull null], night ?: [NSNull null]])
            if ([sl respondsToSelector:glyphSel])
                ((void (*)(id, SEL, BOOL))objc_msgSend)(sl, glyphSel, NO);
        // 原生圆钮在滑条上方:centerX=滑条 centerX,底边=滑条顶-H/12,
        // 宽=styleModeButton.view.width(取不到 64)
        for (NSArray *pair in @[@[whiteBtnView ?: [NSNull null],
                                  @(CGRectGetMidX(whiteFrame)),
                                  @(CGRectGetMinY(whiteFrame))],
                                @[nightBtnView ?: [NSNull null],
                                  @(CGRectGetMidX(nightFrame)),
                                  @(CGRectGetMinY(nightFrame))]]) {
            UIView *btnView = pair[0];
            if (![btnView isKindOfClass:[UIView class]]) continue;
            CGSize btnSize = SBXSideButtonSize(vc, btnView);
            CGFloat midX = [pair[1] doubleValue];
            CGFloat top = [pair[2] doubleValue];
            SBXSetFrameIfNeeded(btnView,
                CGRectMake(midX - btnSize.width / 2.0,
                           top - H / 12.0 - btnSize.height,
                           btnSize.width, btnSize.height));
        }
        // 自动亮度顶中:底边贴左右钮顶边(照正确图高一截)
        if ([autoBrightBtnView isKindOfClass:[UIView class]]) {
            CGSize sz = SBXSideButtonSize(vc, autoBrightBtnView);
            CGFloat sideBtnTop = CGRectGetMinY(whiteFrame) - H / 12.0 -
                SBXSideButtonSize(vc, whiteBtnView).height;
            SBXSetFrameIfNeeded(autoBrightBtnView,
                CGRectMake(cx - sz.width / 2.0, sideBtnTop - sz.height - 2,
                           sz.width, sz.height));
        }
        // 自动锁定底中:盖原生 footer 夜览钮同 frame 并藏它(夜览已在顶右);
        // 找不到 footer 数组就放滑条下方居中
        if ([autoLockBtnView isKindOfClass:[UIView class]]) {
            CGRect lockFrame = CGRectZero;
            @try {
                for (NSString *key in @[@"_footerButtons", @"footerButtons"]) {
                    id arr = nil;
                    @try { arr = [vc valueForKey:key]; } @catch (__unused NSException *e) {}
                    if (![arr isKindOfClass:[NSArray class]] || [(NSArray *)arr count] < 2) continue;
                    for (id btn in arr) {
                        NSString *title = nil;
                        @try { title = [btn valueForKey:@"title"]; }
                        @catch (__unused NSException *e) {}
                        if (![title isKindOfClass:[NSString class]]) continue;
                        if (![title containsString:@"夜览"] &&
                            ![title localizedCaseInsensitiveContainsString:@"Night"]) continue;
                        UIView *fv = SBXButtonVCView(btn);
                        if (!fv || !fv.superview) continue;
                        lockFrame = [fv.superview convertRect:fv.frame toView:root];
                        nativeNightFooter = fv;
                        objc_setAssociatedObject(vc, kSBXNativeNightFooterView, fv,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        break;
                    }
                    if (!CGRectIsEmpty(lockFrame)) break;
                }
            } @catch (__unused NSException *e) {}
            if (CGRectIsEmpty(lockFrame)) {
                CGSize sz = SBXSideButtonSize(vc, autoLockBtnView);
                lockFrame = CGRectMake(cx - sz.width / 2.0,
                                       cy + sliderH / 2.0 + H / 12.0,
                                       sz.width, sz.height);
            } else if ([nativeNightFooter isKindOfClass:[UIView class]]) {
                [nativeNightFooter setHidden:YES];
            }
            SBXSetFrameIfNeeded(autoLockBtnView, lockFrame);
        }
        // 层级:材质垫底,滑条其上,按钮最上;原生滑条在父级容器全程不碰。
        // 布局成功才藏原生 glyph package(只藏它一个,不全树扫描,
        // 会误伤 footer 圆钮 glyph)
        for (UIView *v in @[whiteMat ?: [NSNull null], nightMat ?: [NSNull null],
                            white ?: [NSNull null], night ?: [NSNull null],
                            whiteBtnView ?: [NSNull null],
                            nightBtnView ?: [NSNull null],
                            autoBrightBtnView ?: [NSNull null],
                            autoLockBtnView ?: [NSNull null]]) {
            if (![v isKindOfClass:[UIView class]]) continue;
            if (v.superview != root) [root addSubview:v];
            [root bringSubviewToFront:v];
            [v setHidden:NO];
        }
        SBXSetPackageViewHidden(vc, YES);
        SBXRefreshBrightnessValues(vc);
    } @catch (__unused NSException *e) {
    } @finally {
        sbx_brightnessLayoutBusy = NO;
    }
}

// 展开页 VC 上的动作方法(运行时加到 CCUIDisplayBackgroundViewController)
static void sbx_whitePointSliderChanged(id self, SEL _cmd, id sender) {
    sbx_whiteUserSetAt = [NSDate timeIntervalSinceReferenceDate];
    SBXSetWhitePointSliderValue(SBXSliderValue(sender));
    // 拖动即开启:乐观刷按钮,不每帧同步回读 AXS(拖动中回读滞后会弹回)
    sbx_optWhite = sbx_lastWhite = YES;
    sbx_optWhiteAt = [NSDate timeIntervalSinceReferenceDate];
    SBXUpdateSideButtonVC(objc_getAssociatedObject(self, kSBXWhiteButtonVC), YES);
    SBHelper_0x390d8(sender);
}
static void sbx_nightShiftSliderChanged(id self, SEL _cmd, id sender) {
    sbx_nightUserSetAt = [NSDate timeIntervalSinceReferenceDate];
    float nightValue = SBXSliderValue(sender);
    SBXSetNightShiftStrength(nightValue, NO);
    if (nightValue > 0.001f) {
        sbx_optNight = sbx_lastNight = YES;
        sbx_optNightAt = [NSDate timeIntervalSinceReferenceDate];
        SBXUpdateSideButtonVC(objc_getAssociatedObject(self, kSBXNightButtonVC), YES);
    }
}
static void sbx_sliderEditingDidBegin(id self, SEL _cmd, id sender) {
    objc_setAssociatedObject(sender, kSBXSliderEditing, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void sbx_sliderEditingDidEnd(id self, SEL _cmd, id sender) {
    objc_setAssociatedObject(sender, kSBXSliderEditing, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (sender == objc_getAssociatedObject(self, kSBXNightSlider))
        SBXSetNightShiftStrength(SBXSliderValue(sender), YES); // 松手提交
    SBXRefreshBrightnessValues(self);
}
// 点按跟手:先乐观刷 UI(图标/颜色/副标题),系统调用丢后台串行队列,
// 1.6 秒后(乐观期过)回读校准;连点以最后一次目标为准不竞态翻转
static dispatch_queue_t SBXButtonQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("com.wkk.systembox.brightness-buttons", DISPATCH_QUEUE_SERIAL); });
    return q;
}
static void SBXScheduleStateRecheck(id vc, NSTimeInterval optAt) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        // 期间又点了就等最后一次的校准
        NSTimeInterval latest = MAX(MAX(sbx_optWhiteAt, sbx_optNightAt),
                                    MAX(sbx_optAutoBrightAt, sbx_optAutoLockAt));
        if (latest > optAt + 0.01) return;
        sbx_stateReadAt = 0;
        SBXRefreshBrightnessValues(vc);
    });
}
static void sbx_whitePointButtonPressed(id self, SEL _cmd, id sender) {
    BOOL cur = SBXOptFresh(sbx_optWhite, sbx_optWhiteAt) ? sbx_optWhite
             : (sbx_lastWhite >= 0 ? sbx_lastWhite : SBXWhitePointEnabled());
    BOOL target = !cur;
    sbx_optWhite = sbx_lastWhite = target;
    sbx_optWhiteAt = [NSDate timeIntervalSinceReferenceDate];
    SBXUpdateSideButtonVC(objc_getAssociatedObject(self, kSBXWhiteButtonVC), target);
    dispatch_async(SBXButtonQueue(), ^{
        if (SBXWhitePointAvailable()) sbxAXSSetWhitePoint(target);
    });
    SBXScheduleStateRecheck(self, sbx_optWhiteAt);
}
static void sbx_nightShiftButtonPressed(id self, SEL _cmd, id sender) {
    BOOL cur = SBXOptFresh(sbx_optNight, sbx_optNightAt) ? sbx_optNight
             : (sbx_lastNight >= 0 ? sbx_lastNight : SBXNightShiftEnabled());
    BOOL target = !cur;
    sbx_optNight = sbx_lastNight = target;
    sbx_optNightAt = [NSDate timeIntervalSinceReferenceDate];
    SBXUpdateSideButtonVC(objc_getAssociatedObject(self, kSBXNightButtonVC), target);
    dispatch_async(SBXButtonQueue(), ^{ SBXSetNightShiftEnabled(target); });
    SBXScheduleStateRecheck(self, sbx_optNightAt);
}
static void sbx_autoBrightnessButtonPressed(id self, SEL _cmd, id sender) {
    BOOL cur = SBXOptFresh(sbx_optAutoBright, sbx_optAutoBrightAt) ? sbx_optAutoBright
             : (sbx_lastAutoBright >= 0 ? sbx_lastAutoBright : SBXAutoBrightnessEnabled());
    BOOL target = !cur;
    sbx_optAutoBright = sbx_lastAutoBright = target;
    sbx_optAutoBrightAt = [NSDate timeIntervalSinceReferenceDate];
    SBXUpdateSideButtonVC(objc_getAssociatedObject(self, kSBXAutoBrightButtonVC), target);
    dispatch_async(SBXButtonQueue(), ^{ SBXSetAutoBrightnessEnabled(target); });
    SBXScheduleStateRecheck(self, sbx_optAutoBrightAt);
}
static void sbx_autoLockButtonPressed(id self, SEL _cmd, id sender) {
    BOOL cur = SBXOptFresh(sbx_optAutoLock, sbx_optAutoLockAt) ? sbx_optAutoLock
             : (sbx_lastAutoLock >= 0 ? sbx_lastAutoLock : SBXAutoLockEnabled());
    BOOL target = !cur;
    sbx_optAutoLock = sbx_lastAutoLock = target;
    sbx_optAutoLockAt = [NSDate timeIntervalSinceReferenceDate];
    id btnVC = objc_getAssociatedObject(self, kSBXAutoLockButtonVC);
    SBXUpdateSideButtonVC(btnVC, target);
    SBXSetButtonGlyph(btnVC, target ? @"lock.fill" : @"lock.open.fill");
    dispatch_async(SBXButtonQueue(), ^{ SBXSetAutoLockEnabled(target); });
    SBXScheduleStateRecheck(self, sbx_optAutoLockAt);
}

static IMP sbx_origDisplayUpdateConstraints = NULL;
static IMP sbx_origDisplayViewDidLoad = NULL;
static IMP sbx_origDisplayViewWillAppear = NULL;
static IMP sbx_origDisplayViewDidLayout = NULL;
static void sbx_displayViewDidLoad(id self, SEL _cmd) {
    if (sbx_origDisplayViewDidLoad)
        ((void (*)(id, SEL))sbx_origDisplayViewDidLoad)(self, _cmd);
    sbx_displayVC = self;
}
static void sbx_displayViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (sbx_origDisplayViewWillAppear)
        ((void (*)(id, SEL, BOOL))sbx_origDisplayViewWillAppear)(self, _cmd, animated);
    sbx_displayVC = self;
    SBLoadPrefs();
    dispatch_async(dispatch_get_main_queue(), ^{ SBXLayoutBrightnessSliders(self); });
}
static void sbx_displayUpdateConstraints(id self, SEL _cmd) {
    if (sbx_origDisplayUpdateConstraints)
        ((void (*)(id, SEL))sbx_origDisplayUpdateConstraints)(self, _cmd);
    sbx_displayVC = self;
    SBXLayoutBrightnessSliders(self); // 原包在 updateViewConstraints 布局
}
static void sbx_displayViewDidLayout(id self, SEL _cmd) {
    if (sbx_origDisplayViewDidLayout)
        ((void (*)(id, SEL))sbx_origDisplayViewDidLayout)(self, _cmd);
    sbx_displayVC = self;
    SBXLayoutBrightnessSliders(self);
}
// 安全 swizzle:继承方法只在目标类加垫层,不污染父类;已装不重复
static BOOL SBXSwizzleOwn(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    if (!cls || !sel || !newImp || !origOut) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == newImp) return YES;
    unsigned int count = 0;
    Method *own = class_copyMethodList(cls, &count);
    BOOL isOwn = NO;
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(own[i]) == sel) { isOwn = YES; break; }
    if (own) free(own);
    *origOut = orig;
    if (isOwn) {
        method_setImplementation(m, newImp);
        return method_getImplementation(m) == newImp;
    }
    const char *types = method_getTypeEncoding(m);
    return types && class_addMethod(cls, sel, newImp, types);
}
static BOOL SBXInstallBrightnessHooks(void) {
    if (sbx_brightnessHookInstalled) return YES;
    // 只 swizzle 已加载类,不 dlopen 显示模块不碰 UIScreen(ctor 卡注销教训);
    // 类未加载时由 dyld add_image 回调在 DisplayModule 加载后补装
    dlopen("/System/Library/PrivateFrameworks/ControlCenterUIKit.framework/ControlCenterUIKit", RTLD_LAZY);
    Class cls = NSClassFromString(@"CCUIDisplayBackgroundViewController");
    if (!cls) return NO;
    class_addMethod(cls, @selector(sbx_whitePointSliderChanged:),
                    (IMP)sbx_whitePointSliderChanged, "v@:@");
    class_addMethod(cls, @selector(sbx_nightShiftSliderChanged:),
                    (IMP)sbx_nightShiftSliderChanged, "v@:@");
    class_addMethod(cls, @selector(sbx_sliderEditingDidBegin:),
                    (IMP)sbx_sliderEditingDidBegin, "v@:@");
    class_addMethod(cls, @selector(sbx_sliderEditingDidEnd:),
                    (IMP)sbx_sliderEditingDidEnd, "v@:@");
    class_addMethod(cls, @selector(sbx_whitePointButtonPressed:),
                    (IMP)sbx_whitePointButtonPressed, "v@:@");
    class_addMethod(cls, @selector(sbx_nightShiftButtonPressed:),
                    (IMP)sbx_nightShiftButtonPressed, "v@:@");
    class_addMethod(cls, @selector(sbx_autoBrightnessButtonPressed:),
                    (IMP)sbx_autoBrightnessButtonPressed, "v@:@");
    class_addMethod(cls, @selector(sbx_autoLockButtonPressed:),
                    (IMP)sbx_autoLockButtonPressed, "v@:@");
    BOOL ok = SBXSwizzleOwn(cls, @selector(viewDidLoad),
                            (IMP)sbx_displayViewDidLoad, &sbx_origDisplayViewDidLoad);
    ok = SBXSwizzleOwn(cls, @selector(viewWillAppear:),
                       (IMP)sbx_displayViewWillAppear, &sbx_origDisplayViewWillAppear) && ok;
    ok = SBXSwizzleOwn(cls, @selector(viewDidLayoutSubviews),
                       (IMP)sbx_displayViewDidLayout, &sbx_origDisplayViewDidLayout) && ok;
    SBXSwizzleOwn(cls, @selector(updateViewConstraints),
                  (IMP)sbx_displayUpdateConstraints, &sbx_origDisplayUpdateConstraints);
    sbx_brightnessHookInstalled = ok;
    return ok;
}
static void SBXRefreshBrightnessEnhance(void);
static void SBXDisplayModuleAdded(const struct mach_header *mh, intptr_t slide) {
    Dl_info info;
    if (!dladdr(mh, &info) || !info.dli_fname) return;
    if (!strstr(info.dli_fname,
                "/ControlCenter/Bundles/DisplayModule.bundle/DisplayModule"))
        return;
    dispatch_async(dispatch_get_main_queue(), ^{
        SBXRefreshBrightnessEnhance();
    });
}
static void SBXRefreshBrightnessEnhance(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ SBXRefreshBrightnessEnhance(); });
        return;
    }
    if (!SBXInstallBrightnessHooks() && sb_brightnessEnhanceEnabled) {
        // 显示模块类晚加载:有限次重试(0.5 秒一次,最多约 20 秒);
        // prefschanged 时重置计数,开关后开能重新补装
        if (sbx_brightnessAttempts < 40) {
            sbx_brightnessAttempts++;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (!sbx_brightnessHookInstalled) SBXRefreshBrightnessEnhance();
            });
        }
        return;
    }
    sbx_brightnessAttempts = 0;
    if (sbx_displayVC) SBXLayoutBrightnessSliders(sbx_displayVC);
}

// 隐藏画中画背景(按 piphook 1.0-1 逆向机制自写):PG 三类在
// Pegasus.framework(非 PictureInPicture,16.5 无此框架,dlopen 静默失败
// 致 hook 整组没装上是失效主因)。原包语义:只压直接子视图、stash 根
// 不动、箭头按外侧公式保留染白;UIView 一对 hook 是晚加载兜底——
// 直接子视图 layout 时自压,不依赖 PG hook 是否装上。
static BOOL SBXPiPIsBackgroundView(UIView *view) {
    if (!view) return NO;
    static Class portalCls, backdropCls, stashCls;
    if (!portalCls) portalCls = NSClassFromString(@"PGPortalView");
    if (!backdropCls) backdropCls = NSClassFromString(@"PGBackdropView");
    if (!stashCls) stashCls = NSClassFromString(@"PGStashView");
    return (portalCls && [view isKindOfClass:portalCls]) ||
           (backdropCls && [view isKindOfClass:backdropCls]) ||
           (stashCls && [view isKindOfClass:stashCls]);
}
static BOOL SBXPiPArrowVisible(UIView *img, UIView *parent) {
    CGFloat half = parent.bounds.size.width / 2.0;
    return parent.frame.origin.x > 0 ? img.frame.origin.x > half
                                     : img.frame.origin.x < half;
}
static void SBXPiPRestoreDirectChildren(UIView *root) {
    for (UIView *sub in [root subviews])
        if (![sub isKindOfClass:[UIImageView class]] && sub.alpha == 0.002)
            [sub setAlpha:1];
    if (root.alpha == 0.002) [root setAlpha:1];
}
@interface PGPortalView : UIView @end
@interface PGBackdropView : UIView @end
@interface PGStashView : UIView @end
%group GHidePiPBackground
%hook PGPortalView
- (id)initWithFrame:(CGRect)arg1 {
    id r = %orig(arg1);
    if (sb_pipHookEnabled) [r setAlpha:0.002];
    return r;
}
- (void)layoutSubviews {
    %orig;
    if (!sb_pipHookEnabled) { SBXPiPRestoreDirectChildren(self); return; }
    [self setAlpha:0]; // superview 为 stash 时被 UIView hook 转 0.002
    for (UIView *sub in [self subviews]) {
        if ([sub isKindOfClass:[UIImageView class]]) {
            [(UIImageView *)sub setTintColor:[UIColor whiteColor]];
            [sub setAlpha:SBXPiPArrowVisible(sub, self) ? 1 : 0];
        } else {
            [sub setAlpha:0.002];
        }
    }
}
%end
%hook PGBackdropView
- (id)initWithFrame:(CGRect)arg1 {
    id r = %orig(arg1);
    if (sb_pipHookEnabled) [r setAlpha:0];
    return r;
}
- (void)layoutSubviews {
    %orig;
    if (!sb_pipHookEnabled) { SBXPiPRestoreDirectChildren(self); return; }
    [self setAlpha:0];
    for (UIView *sub in [self subviews]) [sub setAlpha:0];
}
%end
%hook PGStashView
- (void)layoutSubviews {
    %orig;
    if (!sb_pipHookEnabled) { SBXPiPRestoreDirectChildren(self); return; }
    // stash 根 alpha 不动,只压直接子视图;图片染白
    for (UIView *sub in [self subviews]) {
        if ([sub isKindOfClass:[UIImageView class]])
            [(UIImageView *)sub setTintColor:[UIColor whiteColor]];
        else
            [sub setAlpha:0];
    }
}
%end
%hook UIView
- (void)setAlpha:(double)arg1 {
    if (sb_pipHookEnabled && ![self isKindOfClass:[UIImageView class]] &&
        SBXPiPIsBackgroundView(self.superview))
        arg1 = 0.002;
    %orig(arg1);
}
- (void)layoutSubviews {
    %orig;
    if (sb_pipHookEnabled && ![self isKindOfClass:[UIImageView class]] &&
        SBXPiPIsBackgroundView(self.superview))
        [self setAlpha:0]; // 被上面的 hook 转成 0.002,与原包一致
}
%end
%end

// 5GA 标识(按用户 fiveglogo 机制):状态栏纯 5G 显示为 5Gᴀ,其它透传
static NSString *SBXFiveGAText(id text) {
    if (!sb_fiveGAEnabled || ![text isKindOfClass:[NSString class]]) return text;
    static NSString *fiveGA = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fiveGA = [NSString stringWithUTF8String:"5G\xE1\xB4\x80"];
    });
    NSString *s = text;
    return (s.length == 2 && [s isEqualToString:@"5G"]) ? fiveGA : text;
}
%group GFiveGA
%hook _UIStatusBarStringView
- (void)setText:(id)arg1 { %orig(SBXFiveGAText(arg1)); }
%end
%hook STUIStatusBarStringView
- (void)setText:(id)arg1 { %orig(SBXFiveGAText(arg1)); }
%end
%end

// InternalStorage 已拆独立 dylib InternalStorageSettings_CN(同原版只滤
// com.apple.Preferences,只链 UIKit/Foundation+fishhook):主 dylib 含
// SpringBoard/通知中心私有类引用,Preferences 里 dlopen 静默失败,
// 合并版内部详情/汉化整段失效。主 dylib 不再装 fishhook/UI 钩子防双份,
// 开关经单键 gate com.wkk.systembox.gate.internalStorageEnabled 发布。

// KBDefault 第三方输入法优先(按用户 KBDefault 机制):键盘收起后把
// 下一次输入法预置为第三方输入法,下次唤起直接构建无切换白帧;
// 地球键切换照旧,密码/安全输入框不干预。
static BOOL sb_kbSecureShowing = NO;
static BOOL sb_kbPresetDoneForCycle = NO;
// 偏好竞态/沙盒读不到 jbroot 文件:直读 CFPreferences 域,限频重读,
// 开关即时生效,不依赖 ctor 时 SBLoadPrefs 的合并结果
static BOOL SBXKBEnabled(void) {
    static NSTimeInterval last = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - last >= 0.5) {
        last = now;
        // 沙盒 App 域读被拒,notify 状态优先
        static int gateToken = -1;
        if (gateToken == -1 &&
                notify_register_check("com.wkk.systembox.gate.kbDefaultEnabled", &gateToken) != NOTIFY_STATUS_OK)
                gateToken = -1;
        uint64_t gateState = 0;
        if (gateToken != -1 &&
            notify_get_state(gateToken, &gateState) == NOTIFY_STATUS_OK &&
            (gateState == 1 || gateState == 2)) {
            sb_kbDefaultEnabled = gateState == 2;
            return sb_kbDefaultEnabled;
        }
        CFPreferencesAppSynchronize(CFSTR("com.wkk.systembox"));
        CFPropertyListRef v = CFPreferencesCopyAppValue(
            CFSTR("kbDefaultEnabled"), CFSTR("com.wkk.systembox"));
        id value = (__bridge id)v;
        if ([value isKindOfClass:[NSNumber class]] ||
            [value isKindOfClass:[NSString class]])
            sb_kbDefaultEnabled = [value boolValue];
        // 域/门控都读不到(沙盒)时保持默认开,与原版常开一致,不恒关
        if (v) CFRelease(v);
    }
    return sb_kbDefaultEnabled;
}
static BOOL SBXKBIsThirdParty(id mode) {
    return mode && [NSStringFromClass(object_getClass(mode))
        containsString:@"Extension"];
}
static NSString *SBXKBIdentifier(id mode) {
    id v = SBXMsg(mode, NSSelectorFromString(@"identifier"));
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
static id SBXKBController(void) {
    Class cls = NSClassFromString(@"UIKeyboardInputModeController");
    return SBXMsg(cls, NSSelectorFromString(@"sharedInputModeController"));
}
static id SBXKBThirdPartyMode(void) {
    Class cls = NSClassFromString(@"UITextInputMode");
    id modes = SBXMsg(cls, NSSelectorFromString(@"activeInputModes"));
    if ([modes isKindOfClass:[NSArray class]])
        for (id mode in modes) if (SBXKBIsThirdParty(mode)) return mode;
    id list = SBXMsg(SBXKBController(), NSSelectorFromString(@"inputModeList"));
    if ([list isKindOfClass:[NSArray class]])
        for (id mode in list) if (SBXKBIsThirdParty(mode)) return mode;
    return nil;
}
static UIView *SBXKBFirstResponder(UIView *view) {
    if (!view) return nil;
    if ([view isFirstResponder]) return view;
    for (UIView *sub in [view subviews]) {
        UIView *found = SBXKBFirstResponder(sub);
        if (found) return found;
    }
    return nil;
}
static BOOL SBXKBSecureActive(void) {
    for (UIWindow *window in [[UIApplication sharedApplication] windows]) {
        UIView *responder = SBXKBFirstResponder(window);
        if (!responder) continue;
        return SBXMsgBool(responder, NSSelectorFromString(@"isSecureTextEntry"));
    }
    return NO;
}
static void SBXKBPreset(void) {
    BOOL secure = sb_kbSecureShowing;
    sb_kbSecureShowing = NO;
    sb_kbPresetDoneForCycle = YES;
    if (!SBXKBEnabled() || secure) return;
    // 原版只认弹出时记录的安全判定,收起时不再现场复查(响应者已 resign 易误判)
    id controller = SBXKBController();
    SEL setSel = NSSelectorFromString(@"setCurrentInputModeInPreference:");
    if (!controller || ![controller respondsToSelector:setSel]) return;
    id thirdParty = SBXKBThirdPartyMode();
    if (!thirdParty) return;
    id current = SBXMsg(controller,
        NSSelectorFromString(@"currentInputModeInPreference"));
    if (SBXKBIsThirdParty(current)) return;
    NSString *curID = SBXKBIdentifier(current);
    NSString *targetID = SBXKBIdentifier(thirdParty);
    if (curID && targetID && [curID isEqualToString:targetID]) return;
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, setSel, thirdParty);
    } @catch (__unused NSException *e) {}
}
static void SBXInstallKBDefault(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserverForName:UIKeyboardWillShowNotification object:nil
            queue:[NSOperationQueue mainQueue]
            usingBlock:^(__unused NSNotification *note) {
                sb_kbPresetDoneForCycle = NO;
                sb_kbSecureShowing = SBXKBSecureActive();
                (void)SBXKBEnabled(); // 弹出时刷新开关,收起时判定最新
            }];
        [center addObserverForName:UIKeyboardDidHideNotification object:nil
            queue:[NSOperationQueue mainQueue]
            usingBlock:^(__unused NSNotification *note) {
                // willHide 漏发时 didHide 兜底预置;正常路径已预置则只清标志
                if (!sb_kbPresetDoneForCycle) SBXKBPreset();
                else sb_kbSecureShowing = NO;
            }];
        [center addObserverForName:UIKeyboardWillHideNotification object:nil
            queue:[NSOperationQueue mainQueue]
            usingBlock:^(__unused NSNotification *note) {
                SBXKBPreset();
            }];
    });
}

// segment=SpringBoard gate=(常驻)
%group G148_CSCoverSheetViewController
%hook CSCoverSheetViewController
// IMP 0x25ad4 (reconstructed, see analysis/reconstruction/)
- (void)viewWillAppear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetWeak(&sbx_coverSheetVC2_743f8, self);
    SBXApplyLockScreenBottomCorners(self);
}
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetWeak(&sbx_coverSheetVC2_743f8, self);
    SBXApplyLockScreenBottomCorners(self);
    if (sb_lockScreenTimeSeconds && sbx_prominentDisplayVC &&
        !sbx_lockSecondsTimer)
        SBXStartLockSecondsTimer(sbx_prominentDisplayVC);
    if (sb_twoFingerDoubleTapClearNotifications)
        SBXInstallTwoFingerClearOnView_375a4([self view]);
    else
        SBXRemoveTwoFingerClear_37798(self);
}
// IMP 0x25b80 (reconstructed, see analysis/reconstruction/)
- (void)viewDidLayoutSubviews {
    %orig;
    SBXSetWeak(&sbx_coverSheetVC2_743f8, self);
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
%group G148b_SBCoverSheetPrimarySlidingViewController
%hook SBCoverSheetPrimarySlidingViewController
- (void)viewWillAppear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetWeak(&sbx_slidingVC, self);
    SBXApplyLockScreenBottomCorners(self);
}
- (void)viewDidAppear:(BOOL)arg1 {
    %orig(arg1);
    SBXSetWeak(&sbx_slidingVC, self);
    SBXApplyLockScreenBottomCorners(self);
}
- (void)viewDidLayoutSubviews {
    %orig;
    SBXSetWeak(&sbx_slidingVC, self);
    SBXApplyLockScreenBottomCorners(self);
}
%end
%end

// 注销不锁屏(原版 SBBootDefaults dontLockAfterCrash):系统只在 SpringBoard
// 启动/崩溃恢复时查询此值决定是否进锁屏;仅按开关返回 YES,不写
// SBDontLockEver 等任何持久键,手动电源键/辅助触控/自动锁屏不查此值、
// 不受影响,关开关或卸插件即完全恢复,无残留。
@interface SBBootDefaults : NSObject
@end
%group G148c_SBBootDefaults
%hook SBBootDefaults
- (BOOL)dontLockAfterCrash {
    if (sb_noLockAfterRespring) return YES;
    return %orig;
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
- (void)layoutSubviews {
    %orig;
    SBHelper_0x390d8(self);
    // DisplayModule 晚加载兜底:打开控制中心见到滑条时补装亮度三滑条,
    // 已装/开关关时只做两次布尔检查,不卡注销不拖布局
    if (sb_brightnessEnhanceEnabled && !sbx_brightnessHookInstalled &&
        sbx_springBoardLaunched) {
        static NSTimeInterval lastTry = 0;
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - lastTry >= 0.5) {
            lastTry = now;
            sbx_brightnessAttempts = 0;
            SBXRefreshBrightnessEnhance();
        }
    }
}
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
















// 隐藏桌面底部搜索:椭圆背景不是 pill 子视图,而是容器
// SBFolderScrollAccessoryView 的 backgroundView(pill 的兄弟视图,与页码
// 圆点共用胶囊);点击目标是容器内 SBIconListPageControl(actsAsButton
// + tap 手势)。只藏 pill 本体必然剩椭圆且可点。压制点上移到容器:
// 藏 backgroundView+auxiliaryView 本体(不碰 pill 子视图/searchAffordance
// 共享件,防下拉搜索透明),拦容器所有恢复入口后重压,禁 pageControl
// 按钮模式与椭圆区 hitTest。下拉搜索不经此容器,天然不误伤。
static NSHashTable *sb_searchAccessoryViews;
static NSHashTable *sb_searchPillViews;
static char sbxKeyPillSystemState;
static BOOL sbx_pillApplying = NO;
static void SBXSearchPillRecordSystemState(UIView *pill, NSString *key, id value) {
    if (sbx_pillApplying) return;
    NSMutableDictionary *state = objc_getAssociatedObject(pill,
                                                          &sbxKeyPillSystemState);
    if (![state isKindOfClass:[NSMutableDictionary class]]) {
        state = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(pill, &sbxKeyPillSystemState, state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    state[key] = value;
}
static UIView *SBXSearchAccessoryForPill(UIView *pill) {
    Class cls = NSClassFromString(@"SBFolderScrollAccessoryView");
    if (!cls) return nil;
    for (UIView *v = pill.superview; v; v = v.superview)
        if ([v isKindOfClass:cls]) return v;
    return nil;
}
static BOOL SBXSearchPillSuppressed(void) {
    return sb_hideDesktopSearchPill;
}
// _applyCurrentMode 已被下面 swizzle,恢复分支若再经 selector 调它,
// 钩子又进本函数无限递归爆栈(关隐藏搜索卡注销实锤)。恢复时直调
// 原 IMP,并加防重入守卫挡住 orig 内部 setMode/setBackgroundView
// 等钩子的嵌套进入。
static IMP sbx_origAccessoryApplyMode;
static BOOL sbx_accessoryApplying = NO;
// orig _applyCurrentMode 内部会经 selector 自调用/改 mode 属性再进
// 钩子:只守 SBXApplyAccessoryVisibility 挡不住钩子->orig->钩子
// 循环(14:02 一键全关日志实锤,恢复分支强制可见与 orig 按 mode
// 隐藏互相翻转,无限递归爆栈)。钩子入口与恢复分支直调 orig 时
// 都置此旗,嵌套进入直接返回,orig 只跑一遍。
static BOOL sbx_inAccessoryApplyMode = NO;
static void SBXApplyAccessoryVisibility(UIView *accessory) {
    if (![accessory isKindOfClass:[UIView class]] ||
        SBXObjectIsDeallocating(accessory) || sbx_accessoryApplying) return;
    sbx_accessoryApplying = YES;
    if (!sb_searchAccessoryViews)
        sb_searchAccessoryViews = [NSHashTable weakObjectsHashTable];
    [sb_searchAccessoryViews addObject:accessory];
    UIView *bg = SBXMsg(accessory, @selector(backgroundView));
    UIView *aux = SBXMsg(accessory, @selector(auxiliaryView));
    id pc = SBXMsg(accessory, @selector(pageControl));
    if (![bg isKindOfClass:[UIView class]]) bg = nil;
    if (![aux isKindOfClass:[UIView class]]) aux = nil;
    if (!SBXSearchPillSuppressed()) {
        for (UIView *v in @[bg ?: [NSNull null], aux ?: [NSNull null]])
            if ([v isKindOfClass:[UIView class]]) {
                [v setHidden:NO];
                [v setAlpha:1];
                [v setUserInteractionEnabled:YES];
                [[v layer] setHidden:NO];
            }
        if (pc) {
            SBXMsgVoidBool(pc, @selector(setActsAsButton:), YES);
            id tap = SBXMsg(pc, @selector(tapGestureRecognizer));
            if ([tap isKindOfClass:[UIGestureRecognizer class]])
                [(UIGestureRecognizer *)tap setEnabled:YES];
        }
        // 不 setNeedsLayout:layoutSubviews 钩子会再进本函数,
        // 无条件排 layout 形成持续重排自激(功能关时也跑)。
        // 直调原 IMP,不经已 swizzle 的 selector,防钩子重入递归;
        // 系统按当前 mode 决定椭圆/页码点最终显隐与按钮模式
        if (sbx_origAccessoryApplyMode && !sbx_inAccessoryApplyMode) {
            sbx_inAccessoryApplyMode = YES;
            ((void (*)(id, SEL))sbx_origAccessoryApplyMode)(
                accessory, NSSelectorFromString(@"_applyCurrentMode"));
            sbx_inAccessoryApplyMode = NO;
        }
        sbx_accessoryApplying = NO;
        return;
    }
    for (UIView *v in @[bg ?: [NSNull null], aux ?: [NSNull null]])
        if ([v isKindOfClass:[UIView class]]) {
            [v setHidden:YES];
            [v setAlpha:0];
            [v setUserInteractionEnabled:NO];
            [[v layer] setHidden:YES];
        }
    if (pc) {
        SBXMsgVoidBool(pc, @selector(setActsAsButton:), NO);
        id tap = SBXMsg(pc, @selector(tapGestureRecognizer));
        if ([tap isKindOfClass:[UIGestureRecognizer class]])
            [(UIGestureRecognizer *)tap setEnabled:NO];
    }
    sbx_accessoryApplying = NO;
}
static void SBXApplySearchPillVisibility(UIView *pill) {
    if (![pill isKindOfClass:[UIView class]] ||
        SBXObjectIsDeallocating(pill)) return;
    if (!sb_searchPillViews)
        sb_searchPillViews = [NSHashTable weakObjectsHashTable];
    [sb_searchPillViews addObject:pill];
    UIView *accessory = SBXSearchAccessoryForPill(pill);
    if (accessory) SBXApplyAccessoryVisibility(accessory);
    // pill 本体全程隐藏:下拉搜索时 pill 被移出桌面容器接管呈现,
    // 只藏桌面容器必然在下拉时复活。只藏 pill 本体,不碰容器
    // backgroundView/搜索呈现背景,下拉搜索界面保持不透明可用。
    if (SBXSearchPillSuppressed()) {
        sbx_pillApplying = YES;
        [pill setHidden:YES];
        [pill setAlpha:0];
        [pill setUserInteractionEnabled:NO];
        [[pill layer] setHidden:YES];
        // 下拉搜索时图标与"搜索"文字可能不在 pill 本体内:递归藏 pill
        // 全部子视图,并藏同级中文字恰为搜索/Search 的标签(不碰搜索框)
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:pill];
        while (stack.count) {
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            for (UIView *sub in view.subviews) {
                [sub setHidden:YES];
                [sub setAlpha:0];
                [[sub layer] setHidden:YES];
                [stack addObject:sub];
            }
        }
        for (UIView *sibling in pill.superview.subviews) {
            if (sibling == pill) continue;
            NSMutableArray<UIView *> *siblingStack =
                [NSMutableArray arrayWithObject:sibling];
            while (siblingStack.count) {
                UIView *view = siblingStack.lastObject;
                [siblingStack removeLastObject];
                if ([view isKindOfClass:[UILabel class]]) {
                    NSString *text = [(UILabel *)view text];
                    if ([text isEqualToString:@"搜索"] ||
                        [text isEqualToString:@"Search"]) {
                        [view setHidden:YES];
                        [view setAlpha:0];
                        [[view layer] setHidden:YES];
                    }
                }
                [siblingStack addObjectsFromArray:view.subviews];
            }
        }
        sbx_pillApplying = NO;
        return;
    }
    {
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:pill];
        while (stack.count) {
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            for (UIView *sub in view.subviews) {
                [sub setHidden:NO];
                [sub setAlpha:1];
                [[sub layer] setHidden:NO];
                [stack addObject:sub];
            }
        }
        for (UIView *sibling in pill.superview.subviews) {
            if ([sibling isKindOfClass:[UILabel class]]) {
                NSString *text = [(UILabel *)sibling text];
                if ([text isEqualToString:@"搜索"] ||
                    [text isEqualToString:@"Search"]) {
                    [sibling setHidden:NO];
                    [sibling setAlpha:1];
                    [[sibling layer] setHidden:NO];
                }
            }
        }
    }
    NSDictionary *system = objc_getAssociatedObject(pill,
                                                    &sbxKeyPillSystemState);
    if ([system isKindOfClass:[NSDictionary class]]) {
        sbx_pillApplying = YES;
        [[pill layer] setHidden:NO];
        if (system[@"hidden"]) [pill setHidden:[system[@"hidden"] boolValue]];
        if (system[@"alpha"]) [pill setAlpha:[system[@"alpha"] doubleValue]];
        if (system[@"interaction"])
            [pill setUserInteractionEnabled:[system[@"interaction"] boolValue]];
        sbx_pillApplying = NO;
    }
}
static void SBXRefreshSearchPills(void) {
    for (id accessory in [sb_searchAccessoryViews allObjects])
        SBXApplyAccessoryVisibility(accessory);
    for (id pill in [sb_searchPillViews allObjects])
        SBXApplySearchPillVisibility(pill);
}
// 容器 hook 手动 swizzle 安装:私有方法 16.5 不存在时跳过不崩
static IMP sbx_origAccessoryLayout, sbx_origAccessoryDidMove;
static IMP sbx_origAccessorySetMode, sbx_origAccessorySetAux;
static IMP sbx_origAccessorySetBg;
static IMP sbx_origAccessoryModeChanged, sbx_origAccessoryHitTest;
static IMP sbx_origPageControlActsAsButton;
static void sbx_accessoryLayout(id self, SEL _cmd) {
    if (sbx_origAccessoryLayout) ((void (*)(id, SEL))sbx_origAccessoryLayout)(self, _cmd);
    SBXApplyAccessoryVisibility(self);
}
static void sbx_accessoryDidMove(id self, SEL _cmd) {
    if (sbx_origAccessoryDidMove) ((void (*)(id, SEL))sbx_origAccessoryDidMove)(self, _cmd);
    SBXApplyAccessoryVisibility(self);
}
static void sbx_accessorySetMode(id self, SEL _cmd, long long mode) {
    if (sbx_origAccessorySetMode) ((void (*)(id, SEL, long long))sbx_origAccessorySetMode)(self, _cmd, mode);
    SBXApplyAccessoryVisibility(self);
}
static void sbx_accessorySetAux(id self, SEL _cmd, id v) {
    if (sbx_origAccessorySetAux) ((void (*)(id, SEL, id))sbx_origAccessorySetAux)(self, _cmd, v);
    SBXApplyAccessoryVisibility(self);
}
static void sbx_accessorySetBg(id self, SEL _cmd, id v) {
    if (sbx_origAccessorySetBg) ((void (*)(id, SEL, id))sbx_origAccessorySetBg)(self, _cmd, v);
    SBXApplyAccessoryVisibility(self);
}
static void sbx_accessoryApplyMode(id self, SEL _cmd) {
    if (sbx_inAccessoryApplyMode) return; // orig 自调用嵌套进入,防递归
    sbx_inAccessoryApplyMode = YES;
    if (sbx_origAccessoryApplyMode) ((void (*)(id, SEL))sbx_origAccessoryApplyMode)(self, _cmd);
    sbx_inAccessoryApplyMode = NO;
    SBXApplyAccessoryVisibility(self);
}
static void sbx_accessoryModeChanged(id self, SEL _cmd) {
    if (sbx_origAccessoryModeChanged) ((void (*)(id, SEL))sbx_origAccessoryModeChanged)(self, _cmd);
    SBXApplyAccessoryVisibility(self);
}
static id sbx_accessoryHitTest(id self, SEL _cmd, CGPoint p, id event) {
    if (SBXSearchPillSuppressed()) {
        UIView *bg = SBXMsg(self, @selector(backgroundView));
        UIView *aux = SBXMsg(self, @selector(auxiliaryView));
        for (UIView *v in @[bg ?: [NSNull null], aux ?: [NSNull null]])
            if ([v isKindOfClass:[UIView class]] &&
                CGRectContainsPoint([v convertRect:[v bounds] toView:self], p))
                return nil; // 只拦椭圆区,容器其它区域不受影响
    }
    return sbx_origAccessoryHitTest
        ? ((id (*)(id, SEL, CGPoint, id))sbx_origAccessoryHitTest)(self, _cmd, p, event)
        : nil;
}
static void sbx_pageControlSetActsAsButton(id self, SEL _cmd, BOOL b) {
    if (sbx_origPageControlActsAsButton)
        ((void (*)(id, SEL, BOOL))sbx_origPageControlActsAsButton)(
            self, _cmd, SBXSearchPillSuppressed() ? NO : b);
}
static BOOL sbx_searchAccessoryHooksInstalled = NO;
static void SBXInstallSearchAccessoryHooks(void) {
    if (sbx_searchAccessoryHooksInstalled) return;
    Class cls = NSClassFromString(@"SBFolderScrollAccessoryView");
    if (!cls) return; // 类晚加载时由 prefschanged/补装重试
    SBXSwizzleOwn(cls, @selector(layoutSubviews),
                  (IMP)sbx_accessoryLayout, &sbx_origAccessoryLayout);
    SBXSwizzleOwn(cls, @selector(didMoveToWindow),
                  (IMP)sbx_accessoryDidMove, &sbx_origAccessoryDidMove);
    SBXSwizzleOwn(cls, NSSelectorFromString(@"setMode:"),
                  (IMP)sbx_accessorySetMode, &sbx_origAccessorySetMode);
    SBXSwizzleOwn(cls, NSSelectorFromString(@"setAuxiliaryView:"),
                  (IMP)sbx_accessorySetAux, &sbx_origAccessorySetAux);
    SBXSwizzleOwn(cls, NSSelectorFromString(@"setBackgroundView:"),
                  (IMP)sbx_accessorySetBg, &sbx_origAccessorySetBg);
    SBXSwizzleOwn(cls, NSSelectorFromString(@"_applyCurrentMode"),
                  (IMP)sbx_accessoryApplyMode, &sbx_origAccessoryApplyMode);
    SBXSwizzleOwn(cls, NSSelectorFromString(@"_updateForModePropertyChanged"),
                  (IMP)sbx_accessoryModeChanged, &sbx_origAccessoryModeChanged);
    SBXSwizzleOwn(cls, @selector(hitTest:withEvent:),
                  (IMP)sbx_accessoryHitTest, &sbx_origAccessoryHitTest);
    Class pcCls = NSClassFromString(@"SBIconListPageControl");
    if (pcCls)
        SBXSwizzleOwn(pcCls, NSSelectorFromString(@"setActsAsButton:"),
                      (IMP)sbx_pageControlSetActsAsButton,
                      &sbx_origPageControlActsAsButton);
    sbx_searchAccessoryHooksInstalled = YES;
    NSLog(@"[SystemBox] search accessory hooks installed");
}
@interface SBHSearchPillView : UIView @end
%group GSearchPill
%hook SBHSearchPillView
- (void)layoutSubviews { %orig; SBXApplySearchPillVisibility(self); }
- (void)didMoveToWindow { %orig; SBXApplySearchPillVisibility(self); }
- (void)setHidden:(BOOL)arg1 { SBXSearchPillRecordSystemState(self, @"hidden", @(arg1)); %orig(SBXSearchPillSuppressed() ? YES : arg1); }
- (void)setAlpha:(CGFloat)arg1 { SBXSearchPillRecordSystemState(self, @"alpha", @(arg1)); %orig(SBXSearchPillSuppressed() ? 0 : arg1); }
- (void)setUserInteractionEnabled:(BOOL)arg1 { SBXSearchPillRecordSystemState(self, @"interaction", @(arg1)); %orig(SBXSearchPillSuppressed() ? NO : arg1); }
- (UIView *)hitTest:(CGPoint)arg1 withEvent:(UIEvent *)arg2 {
    return SBXSearchPillSuppressed() ? nil : %orig(arg1, arg2);
}
- (BOOL)pointInside:(CGPoint)arg1 withEvent:(UIEvent *)arg2 {
    return SBXSearchPillSuppressed() ? NO : %orig(arg1, arg2);
}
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
    // 开关通知可能未送达/偏好晚加载,低频路径直读一次防漏备份
    if (!sb_saveIconLayout)
        sb_saveIconLayout = SBBool(SBLoadPrefsDict(), @"saveIconLayout");
    if (!sb_saveIconLayout)
        // 没开保存布局也要恢复 4x4 分页:卸载重装后 9+7 合并回满格一页
        return SBXFolder4x4On() ? SBXIconStateWithMergedFolders(state)
                                 : state;
    [SBXIconOrderLock() lock];
    NSMutableDictionary *saved = SBHelper_0x4afa8();
    id backup = saved[@"IconOrder"];
    BOOL backupValid = SBXValidIconState(backup);
    NSDate *savedAt = saved[@"IconOrderSavedAt"];
    NSTimeInterval backupTime = [savedAt isKindOfClass:[NSDate class]]
        ? [savedAt timeIntervalSince1970] : 0;
    BOOL systemSaveFailed = [saved[@"IconOrderSystemSaveFailed"] boolValue];
    [SBXIconOrderLock() unlock];
    if (!SBXValidIconState(state)) {
        id result = backupValid ? SBXMutableIconStateCopy(backup) : state;
        return SBXFolder4x4On() ? SBXIconStateWithMergedFolders(result)
                                 : result;
    }
    NSTimeInterval systemTime = SBXSystemIconStateMTime(self);
    // 上次系统保存失败/被打断,或备份明显新于系统文件:备份才是新布局,
    // 不能让系统旧状态把刚挪好的图标打回去
    if (backupValid && (systemSaveFailed ||
        (backupTime > 0 && systemTime > 0 && backupTime > systemTime + 5))) {
        SBXBackupIconState(backup, NO);
        id result = SBXMutableIconStateCopy(backup);
        return SBXFolder4x4On() ? SBXIconStateWithMergedFolders(result)
                                 : result;
    }
    // 系统状态不旧于备份时刷新备份:旧实现从不刷新,功能关闭期间改的
    // 布局没进备份,之后系统状态偶发丢失会复活很久以前的布局
    if (!backupValid || backupTime <= systemTime + 5)
        SBXBackupIconState(state, NO);
    return SBXFolder4x4On() ? SBXIconStateWithMergedFolders(state)
                             : state;
}
// IMP 0x2c458 (reconstructed, see analysis/reconstruction/)
- (BOOL)saveCurrentIconState:(id)arg1 error:(NSError **)arg2 { // arg2 为 NSError** 出参(ips: objc_retain 栈地址 x20 崩溃)
    if (SBXFolder4x4On()) arg1 = SBXIconStateWithMergedFolders(arg1);
    BOOL ok = %orig(arg1, arg2);
    if (!sb_saveIconLayout)
        sb_saveIconLayout = SBBool(SBLoadPrefsDict(), @"saveIconLayout");
    if (sb_saveIconLayout) SBXBackupIconState(arg1, !ok);
    else if (ok) {
        // 功能关闭期间系统保存成功:清掉旧失败标记,防重新开启时误恢复旧备份
        [SBXIconOrderLock() lock];
        NSMutableDictionary *saved = SBHelper_0x4afa8();
        if ([saved[@"IconOrderSystemSaveFailed"] boolValue]) {
            saved[@"IconOrderSystemSaveFailed"] = @NO;
            SBHelper_0x4b084(saved);
        }
        [SBXIconOrderLock() unlock];
    }
    return ok;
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
    long orig = %orig;
    // 4x4 单页 16、最多 2 页 32;原值更大(桌面/iPad)不压低
    if (sb_enableFolder4x4 && orig < 32) return 32;
    return orig;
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
    // folder4 1.3 逻辑:绝对 frame,左右各留 15、上移 44、高 450。
    // 旧重构写成相对缩小(width-30、y+15),展开后文件夹背景比原版还小,
    // 4x4 图标挤在小背景里显得太小。
    CGRect screen = [[UIScreen mainScreen] bounds];
    return CGRectMake(15.0, frame.origin.y - 44.0,
                      screen.size.width - 30.0, SBConst_0x5b1b8);
}
- (BOOL)_shouldConvertToMultipleIconListsInLandscapeOrientation { // IMP 0x2c674 orig 0x755a8
    if (sb_enableFolder4x4) return NO;
    return %orig;
}
// IMP 0x2c694 (reconstructed, see analysis/reconstruction/)
- (void)setCornerRadius:(double)arg1 {
    // folder4:丢弃传入值,强制 cornerRadiusToInsetContent(G217 门控下=30)
    %orig(sb_enableFolder4x4 ? 30.0 : arg1);
}
%new - (double)folderSize { // folder4 类型编码 d@:,返回 double 450,非 CGSize
    return sb_enableFolder4x4 ? SBConst_0x5b1b8 : 0;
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
static char sbxKeyFolderPreviewOrig;
%group G218__SBIconGridWrapperView
%hook _SBIconGridWrapperView
// IMP 0x2c6c0 (reconstructed, see analysis/reconstruction/)
- (void)layoutSubviews {
    %orig;
    if (!sb_enableFolder4x4) {
        // 关后复位自己改过的 transform/约束模式,只恢复一次
        NSDictionary *orig = objc_getAssociatedObject(self,
                                                      &sbxKeyFolderPreviewOrig);
        if ([orig isKindOfClass:[NSDictionary class]]) {
            objc_setAssociatedObject(self, &sbxKeyFolderPreviewOrig, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [self setTransform:[orig[@"transform"] CGAffineTransformValue]];
            [self setTranslatesAutoresizingMaskIntoConstraints:
                [orig[@"translates"] boolValue]];
        }
        return;
    }
    if (!objc_getAssociatedObject(self, &sbxKeyFolderPreviewOrig))
        objc_setAssociatedObject(self, &sbxKeyFolderPreviewOrig, @{
            @"transform": [NSValue valueWithCGAffineTransform:[self transform]],
            @"translates": @([self translatesAutoresizingMaskIntoConstraints])},
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // folder4:先脱离约束布局并复位 identity 再缩放,否则约束会把预览网格拉回
    [self setTranslatesAutoresizingMaskIntoConstraints:YES];
    [self setTransform:CGAffineTransformIdentity];
    double scale = sb_folderPreviewIconScale; // 默认 0.85=folder4 恒定值
    [self setTransform:CGAffineTransformMakeScale(scale, scale)];
}
%end
%end


















// segment=SpringBoard gate=widgetMultiItemDrag/folderMultiItemDrag/folderExpandedTitleEnabled/disableAppLibrary
// FolderPro 四项移植:原版 constructor 门控(改开关需注销),此处统一运行时
// 门控与 SystemX 现有开关一致,关时走原实现;禁 App 资源库摘 trailing 页
// 在分页已建好后未必即时重建,开关后建议注销(设置页说明已注明)。
static char sbxKeyFolderTitleSubtitle;
static BOOL SBXFolderTitleCustomOn(void) {
    return sb_folderExpandedTitleEnabled && sb_folderExpandedTitleMode == 1;
}
static void SBXUpdateFolderTitleSubtitle(id textField) {
    if (![textField isKindOfClass:[UIView class]] ||
        ![NSThread isMainThread]) return;
    UILabel *label = objc_getAssociatedObject(textField,
                                              &sbxKeyFolderTitleSubtitle);
    if (!SBXFolderTitleCustomOn()) {
        if ([label isKindOfClass:[UILabel class]]) [label setHidden:YES];
        return;
    }
    UIView *host = [(UIView *)textField superview];
    if (!host) return;
    if (![label isKindOfClass:[UILabel class]]) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        [label setFont:[UIFont systemFontOfSize:25
                                         weight:UIFontWeightRegular]];
        [label setTextColor:[UIColor whiteColor]];
        [label setTranslatesAutoresizingMaskIntoConstraints:NO];
        objc_setAssociatedObject(textField, &sbxKeyFolderTitleSubtitle,
                                 label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if ([label superview] != host) {
        [label removeFromSuperview];
        [host addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [[label topAnchor] constraintEqualToAnchor:
                [(UIView *)textField bottomAnchor] constant:-15],
            [[label leadingAnchor] constraintEqualToAnchor:
                [(UIView *)textField leadingAnchor] constant:20],
            [[label widthAnchor] constraintEqualToAnchor:
                [(UIView *)textField widthAnchor]],
        ]];
    }
    // 副标题计数:delegate.folder 的 iconCount(标量,按 NSUInteger 读)
    NSUInteger count = 0;
    id delegate = SBXMsg(textField, @selector(delegate));
    id folder = SBXMsg(delegate, NSSelectorFromString(@"folder"));
    SEL countSel = NSSelectorFromString(@"iconCount");
    if (folder && [folder respondsToSelector:countSel])
        count = ((NSUInteger (*)(id, SEL))objc_msgSend)(folder, countSel);
    NSString *text = count
        ? [NSString stringWithFormat:@"%lu 应用程序", (unsigned long)count]
        : @"应用程序";
    if (![[label text] isEqualToString:text]) [label setText:text];
    BOOL editing = [textField respondsToSelector:@selector(isEditing)] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(textField, @selector(isEditing));
    if ([label isHidden] != editing) [label setHidden:editing];
    CGFloat alpha = editing ? 0 : 1;
    if ([label alpha] != alpha) [label setAlpha:alpha];
}
@interface SBFolderTitleTextField : UITextField @end
// 隐藏标题背景:编辑文件夹标题时深色圆角底是标题输入框自身的背景
// (backgroundColor/borderStyle/材质子视图),藏底保留标题文字、清除
// 按钮与自定模式副标题;关开关按记录原样恢复。系统在 layout/setShows
// EditUI 时会重设背景,故拦截 setBackgroundColor:/setBorderStyle: 并在
// layout 后重压,防复活。
static char sbxKeyFolderTitleBgState;
static BOOL sbx_titleBgApplying = NO;
static NSMutableDictionary *SBXFolderTitleBgState(id tf) {
    NSMutableDictionary *state = objc_getAssociatedObject(
        tf, &sbxKeyFolderTitleBgState);
    if (![state isKindOfClass:[NSMutableDictionary class]]) {
        state = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(tf, &sbxKeyFolderTitleBgState, state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}
static BOOL SBXIsTitleBackgroundSubview(UIView *v) {
    if ([v isKindOfClass:[UIButton class]] ||
        [v isKindOfClass:[UILabel class]] ||
        [v isKindOfClass:[UIImageView class]]) return NO;
    NSString *name = NSStringFromClass([v class]);
    return [name containsString:@"Backdrop"] ||
           [name containsString:@"Material"] ||
           [name containsString:@"VisualEffect"] ||
           [name containsString:@"BackgroundView"] ||
           [name containsString:@"TextFieldBackground"];
}
static void SBXApplyFolderTitleBackground(id tf) {
    if (![tf isKindOfClass:[UITextField class]] ||
        ![NSThread isMainThread] || SBXObjectIsDeallocating(tf)) return;
    UITextField *field = (UITextField *)tf;
    if (!sb_hideFolderTitleBackground &&
        !objc_getAssociatedObject(field, &sbxKeyFolderTitleBgState))
        return; // 关且从未压过:不建关联对象、不碰原样
    NSMutableDictionary *state = SBXFolderTitleBgState(field);
    sbx_titleBgApplying = YES;
    if (sb_hideFolderTitleBackground) {
        if (!state[@"bgColor"])
            state[@"bgColor"] = [field backgroundColor] ?: [NSNull null];
        if (!state[@"borderStyle"])
            state[@"borderStyle"] = @([field borderStyle]);
        if (!state[@"layerBg"])
            state[@"layerBg"] = [field layer].backgroundColor
                ? [UIColor colorWithCGColor:[field layer].backgroundColor]
                : (id)[NSNull null];
        // 只在变化时写,防 layoutSubviews 内反复 setBorderStyle 触发重排循环
        if (![[field backgroundColor] isEqual:[UIColor clearColor]])
            [field setBackgroundColor:[UIColor clearColor]];
        if ([field borderStyle] != UITextBorderStyleNone)
            [field setBorderStyle:UITextBorderStyleNone];
        if ([field layer].backgroundColor)
            [[field layer] setBackgroundColor:[[UIColor clearColor] CGColor]];
        if ([field layer].borderWidth != 0)
            [[field layer] setBorderWidth:0];
        for (UIView *v in [field subviews])
            if (SBXIsTitleBackgroundSubview(v) && ![v isHidden]) {
                [v setHidden:YES];
                [v setAlpha:0];
                [[v layer] setHidden:YES];
            }
    } else if (state.count) {
        id bg = state[@"bgColor"];
        [field setBackgroundColor:
            [bg isKindOfClass:[UIColor class]] ? bg : nil];
        if (state[@"borderStyle"])
            [field setBorderStyle:
                (UITextBorderStyle)[state[@"borderStyle"] integerValue]];
        id layerBg = state[@"layerBg"];
        [[field layer] setBackgroundColor:
            [layerBg isKindOfClass:[UIColor class]]
                ? [layerBg CGColor] : NULL];
        for (UIView *v in [field subviews])
            if (SBXIsTitleBackgroundSubview(v)) {
                [v setHidden:NO];
                [v setAlpha:1];
                [[v layer] setHidden:NO];
            }
        [state removeAllObjects];
    }
    sbx_titleBgApplying = NO;
}
%group GFolderPro
%hook SBWidgetIcon
- (BOOL)canBeAddedToMultiItemDrag {
    return sb_widgetMultiItemDrag ? YES : %orig;
}
%end
%hook SBFolderIcon
- (BOOL)canBeAddedToMultiItemDrag {
    return sb_folderMultiItemDrag ? YES : %orig;
}
%end
%hook SBFloatyFolderView
- (BOOL)_showsTitle {
    if (sb_folderExpandedTitleEnabled && sb_folderExpandedTitleMode == 0)
        return NO; // 隐藏展开标题:靠系统按此查询不呈现标题
    return %orig;
}
%end
%hook SBFolderTitleTextField
- (void)setBackgroundColor:(UIColor *)arg1 {
    if (sb_hideFolderTitleBackground && !sbx_titleBgApplying) {
        // 记录系统原色供关开关恢复,实际压成透明
        if (arg1 && ![arg1 isEqual:[UIColor clearColor]])
            SBXFolderTitleBgState(self)[@"bgColor"] = arg1;
        %orig([UIColor clearColor]);
        return;
    }
    %orig(arg1);
}
- (void)setBorderStyle:(UITextBorderStyle)arg1 {
    if (sb_hideFolderTitleBackground && !sbx_titleBgApplying) {
        if (arg1 != UITextBorderStyleNone)
            SBXFolderTitleBgState(self)[@"borderStyle"] = @(arg1);
        %orig(UITextBorderStyleNone);
        return;
    }
    %orig(arg1);
}
- (void)setShowsEditUI:(BOOL)arg1 animated:(BOOL)arg2 {
    %orig(arg1, arg2);
    SBXApplyFolderTitleBackground(self);
}
- (void)setFont:(UIFont *)arg1 {
    if (SBXFolderTitleCustomOn())
        %orig([UIFont systemFontOfSize:50 weight:UIFontWeightSemibold]);
    else
        %orig(arg1);
}
- (void)setTextAlignment:(NSTextAlignment)arg1 {
    %orig(SBXFolderTitleCustomOn() ? NSTextAlignmentLeft : arg1);
}
- (void)didMoveToWindow {
    %orig;
    if ([(UIView *)self window]) SBXUpdateFolderTitleSubtitle(self);
    SBXApplyFolderTitleBackground(self);
}
- (void)layoutSubviews {
    %orig;
    SBXUpdateFolderTitleSubtitle(self);
    SBXApplyFolderTitleBackground(self);
}
%end
%hook SBRootFolderController
- (id)trailingCustomViewController {
    // 仅摘桌面分页的 trailing custom page(App 资源库);iPad Dock 入口
    // 走 floating dock 独立路径,不经此处,不受影响
    return sb_disableAppLibrary ? nil : %orig;
}
%end
%hook SBRootFolderView
- (id)trailingCustomView {
    return sb_disableAppLibrary ? nil : %orig;
}
%end
%hook SBRootFolderControllerConfiguration
- (NSUInteger)ignoresOverscrollOnLastPageOrientations {
    return sb_disableAppLibrary ? 0 : %orig;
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
    if (!SBXObjectIsDeallocating(self)) [sb_batteryPercentViews addObject:self];
    fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) SBHelper_0x38a7c(self);
}
// IMP 0x2f028 (reconstructed, see analysis/reconstruction/)
- (id)contentsImage {
    if (!sb_batteryPercentViews) sb_batteryPercentViews = [NSHashTable weakObjectsHashTable];
    if (!SBXObjectIsDeallocating(self)) [sb_batteryPercentViews addObject:self];
    int fake = sb_fakeBatteryPercent;
    if (fake >= 1 && fake <= 100) SBHelper_0x38a7c(self);
    return %orig;
}
// IMP 0x2f09c (reconstructed, see analysis/reconstruction/)
- (void)didMoveToWindow {
    %orig;
    if (!sb_batteryPercentViews) sb_batteryPercentViews = [NSHashTable weakObjectsHashTable];
    if (!SBXObjectIsDeallocating(self)) [sb_batteryPercentViews addObject:self];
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
    // %new 覆盖了继承来的父类方法:关开关/取不到配置一律走父类原值,
    // 绝不返回 16 压低桌面上限
    Class superCls = class_getSuperclass([self class]);
    SEL sel = @selector(maximumIconCount);
    unsigned long long superCount = 0;
    BOOL hasSuper = superCls &&
        [superCls instancesRespondToSelector:sel];
    if (hasSuper) {
        struct objc_super superInfo = {self, superCls};
        superCount = ((unsigned long long (*)(struct objc_super *, SEL))
            objc_msgSendSuper)(&superInfo, sel);
    }
    if (!sb_enableFolder4x4) return superCount;
    SEL configSel = NSSelectorFromString(@"layoutConfiguration");
    id layoutConfiguration = [self respondsToSelector:configSel]
        ? ((id (*)(id, SEL))objc_msgSend)(self, configSel) : nil;
    if (!layoutConfiguration) return superCount;
    SEL rowsSel = NSSelectorFromString(@"numberOfPortraitRows");
    SEL columnsSel = NSSelectorFromString(@"numberOfPortraitColumns");
    unsigned long long rows = [layoutConfiguration respondsToSelector:rowsSel]
        ? ((unsigned long long (*)(id, SEL))objc_msgSend)(layoutConfiguration, rowsSel) : 0;
    unsigned long long columns = [layoutConfiguration respondsToSelector:columnsSel]
        ? ((unsigned long long (*)(id, SEL))objc_msgSend)(layoutConfiguration, columnsSel) : 0;
    if (!rows || !columns) return superCount;
    // 文件夹 3x3 配置在 4x4 下单页 16、最多 2 页 32;桌面等大布局
    // (行列乘积 >9)不压低,取父类与乘积较大者
    if (rows * columns <= 9) return MAX(superCount, 32);
    return MAX(superCount, rows * columns);
}
%end
%end

// SBXIsBrandingBadge_45b80(108B)：近似（类名确证）。
BOOL SBXIsBrandingBadge_45b80(id view) {
    return SBXIsKind(view, @"NCImageBrandingBadge") ||
           SBXClassNameContains(view, @"BrandingBadge");
}
// SBXHideBrandingBadges_4595c(548B)：近似。
static char sbxKeyBadgeHiddenByUs;
void SBXHideBrandingBadges_4595c(id badgedIconView) {
    if (![badgedIconView isKindOfClass:[UIView class]]) return;
    // 开关关时不藏(旧版无条件藏、关开关不恢复、每轮 layout 全树遍历);
    // 只恢复被我们藏过的视图,不动系统本应隐藏的。
    BOOL hide = sb_hideBannerNotificationBadges;
    SBXWalkSubviews(badgedIconView, ^(UIView *sub) {
        if (!SBXIsBrandingBadge_45b80(sub)) return;
        if (hide) {
            objc_setAssociatedObject(sub, &sbxKeyBadgeHiddenByUs, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [sub setHidden:YES];
            [sub setAlpha:0];
        } else if (objc_getAssociatedObject(sub, &sbxKeyBadgeHiddenByUs)) {
            objc_setAssociatedObject(sub, &sbxKeyBadgeHiddenByUs, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [sub setHidden:NO];
            [sub setAlpha:1];
        }
    });
    if (!hide) return;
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
static NSHashTable *sbx_ccSliderViews;
static void SBHelper_0x390d8(id sliderView) {
    // 亮度三滑条左右两条也要居中百分比:自家滑条且亮度增强开启时
    // 不 early-return,复用下面居中/>50 黑字逻辑;关闭时隐藏标签。
    // 拖动刷新靠 setValue:/layoutSubviews 等 hook 调本 helper。
    if (objc_getAssociatedObject(sliderView, kSBXOurSliderTag) &&
        !sb_brightnessEnhanceEnabled) {
        UILabel *existing = objc_getAssociatedObject(sliderView,
                                                     &sbxKeySliderPercentLabel);
        [existing setHidden:YES];
        return;
    }
    if (SBXObjectIsDeallocating(sliderView)) return;
    if (![sliderView isKindOfClass:[UIView class]]) return;
    if (!sbx_ccSliderViews)
        sbx_ccSliderViews = [NSHashTable weakObjectsHashTable];
    if (![sbx_ccSliderViews containsObject:sliderView])
        [sbx_ccSliderViews addObject:sliderView]; // 关时也登记,开开关即时刷新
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


// ---- prefschanged 回调:Preferences->0x1a1ac,其余->0x19988 ----
static void SBPreferencesPrefsChanged(CFNotificationCenterRef center, void *observer,
                                      CFNotificationName name, const void *object,
                                      CFDictionaryRef userInfo) { // 0x1a1ac
    SBLoadPrefs();
    // 域竞态:通知到达时 cfprefsd 可能未落盘,延迟重读(内部存储/KB 开关即时)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ SBLoadPrefs(); });
}
static void SBPrefsChanged(CFNotificationCenterRef center, void *observer,
                           CFNotificationName name, const void *object,
                           CFDictionaryRef userInfo) { // 0x19988,1948B
    SBLoadPrefs(); // 只重读全局并刷新 UI,不补装 hook(报告 §1.4)
    sbx_brightnessAttempts = 0; // 开关变化后亮度补装重新计数
    dispatch_async(dispatch_get_main_queue(), ^{
        SBXRefreshDockReflections(); // Dock 双阴影开/关即时增删对应层,不等重排/注销
        SBXRefreshSearchPills(); // 搜索椭圆开/关即时隐藏/恢复
        SBXRefreshLockScreenSeconds(); // 锁屏秒开/关即时启停定时器并恢复格式
        SBXRefreshBrightnessEnhance(); // 亮度三滑条开/关即时生效/恢复(未启动完成时内部放弃)
        SBXRefreshPhotosUI(); // 相册缩放控件/滑动条即时刷新(相册进程内)
        for (id slider in [sbx_ccSliderViews allObjects])
            SBHelper_0x390d8(slider); // CC 百分比开关即时显隐
        if (sbx_coverSheetVC2_743f8)
            SBXApplyLockScreenBottomCorners(sbx_coverSheetVC2_743f8);
        if (sbx_slidingVC)
            SBXApplyLockScreenBottomCorners(sbx_slidingVC); // 滑动容器同步圆角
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
        if (!isSpringBoard && !isPreferences && !isPhotos) {
            // 通用 UIKit 进程门控:只在 .app 主进程装 KB/PiP,
            // appex/守护进程直接返回,不主动 dlopen AVKit
            NSString *bundlePath = [NSBundle mainBundle].bundlePath;
            if (!bundleID.length || (![bundlePath hasSuffix:@".app"] &&
                ![bundlePath hasSuffix:@".appex"])) return;
            SBLoadPrefs();
            // KBDefault/OledKeyboard 已并入主 dylib,各自 ctor 独立运行
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                SBPreferencesPrefsChanged,
                CFSTR("com.wkk.systembox.prefschanged"), NULL,
                (CFNotificationSuspensionBehavior)4);
            return;
        }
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
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            isPreferences ? SBPreferencesPrefsChanged : SBPrefsChanged,
            CFSTR("com.wkk.systembox.prefschanged"), NULL,
            (CFNotificationSuspensionBehavior)4);
        if (isPhotos) {
            // 挂起期间错过 prefschanged 时,回前台重读偏好
            [[NSNotificationCenter defaultCenter] addObserverForName:
                UIApplicationDidBecomeActiveNotification object:nil
                queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) { SBLoadPrefs(); }];
        }
        if (isPhotos) {
            // 相册 hook 类晚加载:dlopen 后逐组检查类是否存在,缺失的组
            // 延迟重试补装(只补缺失组,不重复 %init 已装组防双 hook);
            // 参考相册优化包 ctor 直装机制,杀相册重开必走此路径
            static BOOL photosGroupDone[9] = {0};
            void (^installPhotosGroups)(void) = ^{
                dlopen("/System/Library/Frameworks/Photos.framework/Photos", RTLD_LAZY);
                dlopen("/System/Library/PrivateFrameworks/PhotosUI.framework/PhotosUI", RTLD_LAZY);
                dlopen("/System/Library/PrivateFrameworks/PhotosUICore.framework/PhotosUICore", RTLD_LAZY);
                dlopen("/System/Library/PrivateFrameworks/PhotoLibraryServices.framework/PhotoLibraryServices", RTLD_LAZY);
                if (!photosGroupDone[0] && NSClassFromString(@"PHAssetCollection")) {
                    photosGroupDone[0] = YES; %init(G1_PHAssetCollection);
                }
                if (!photosGroupDone[1] && NSClassFromString(@"PUOneUpBarsController")) {
                    photosGroupDone[1] = YES; %init(G4_PUOneUpBarsController);
                }
                if (!photosGroupDone[2] && NSClassFromString(@"PUTabbedLibrarySettings")) {
                    photosGroupDone[2] = YES; %init(G5_PUTabbedLibrarySettings);
                }
                if (!photosGroupDone[3] && NSClassFromString(@"PXPhotoKitCollectionsDataSourceManager")) {
                    photosGroupDone[3] = YES; %init(G6_PXPhotoKitCollectionsDataSourceManager);
                }
                if (!photosGroupDone[4] && NSClassFromString(@"PXPhotoKitCollectionsDataSourceManagerConfiguration")) {
                    photosGroupDone[4] = YES; %init(G7_PXPhotoKitCollectionsDataSourceManagerConfiguration);
                }
                if (!photosGroupDone[5] && NSClassFromString(@"PXPhotosViewModel")) {
                    photosGroupDone[5] = YES; %init(G8_PXPhotosViewModel);
                }
                if (!photosGroupDone[6] && NSClassFromString(@"PUUserTransformView")) {
                    photosGroupDone[6] = YES; %init(G9_PUUserTransformView);
                }
                if (!photosGroupDone[7] && NSClassFromString(@"PXVerticalSwipeGestureRecognizerHelper")) {
                    photosGroupDone[7] = YES; %init(G10_PXVerticalSwipeGestureRecognizerHelper);
                }
                if (!photosGroupDone[8] && NSClassFromString(@"PXCuratedLibraryZoomLevelControl")) {
                    photosGroupDone[8] = YES; %init(G11_PXCuratedLibraryZoomLevelControl);
                }
            };
            installPhotosGroups();
            for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), installPhotosGroups);
            }
            [[NSNotificationCenter defaultCenter] addObserverForName:
                UIApplicationDidBecomeActiveNotification object:nil
                queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    installPhotosGroups();
                    SBLoadPrefs();
                }];
        }
        if (isPreferences) {
            // 内部存储已并入主 dylib,其 ctor 只在 Preferences 运行
            // Preferences 类/偏好晚就绪:延迟重读,开关重开设置必生效
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.5 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ SBLoadPrefs(); });
        }
        if (isSpringBoard) {
            // 先加载各 hook 类所在框架再 %init:类未加载时 Logos 静默装不上、
            // 功能整段失效(Dock 图标在 SpringBoardHome、CC 滑条在
            // ControlCenterUIKit、状态栏在 StatusBarUI、通知角标在
            // NotificationCenterUI)。只 dlopen+swizzle,不创建 UIKit 对象。
            dlopen("/System/Library/PrivateFrameworks/SpringBoardHome.framework/SpringBoardHome", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/ControlCenterUIKit.framework/ControlCenterUIKit", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/StatusBarUI.framework/StatusBarUI", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/NotificationCenterUI.framework/NotificationCenterUI", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/CoverSheet.framework/CoverSheet", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/Widgets.framework/Widgets", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/BatteryCenter.framework/BatteryCenter", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/Pegasus.framework/Pegasus", RTLD_LAZY); // PG 三类在此,PictureInPicture 框架 16.5 不存在
            _dyld_register_func_for_add_image(SBXDisplayModuleAdded);
            %init(GHidePiPBackground);
            %init(GNew_SBIconListFlowExtendedLayout); // SpringBoardHome dlopen 后再装 %new,类未加载时不空装
            %init(G29_SBUIController); // hook 内判 disableLockScreenChargingWake，原版无条件装
            dlopen("/System/Library/Frameworks/ReplayKit.framework/ReplayKit", RTLD_LAZY);
            %init(G33_RPScreenRecorder); // gate screenRecordingDND,类须先加载否则 Logos 静默装不上
            %init(G42_WGShortLookStyleButton); // gate disableTodayViewEditButton
            %init(G51_SBIconController); // gate disableOpenProtection
            %init(G52_SBIconView); // 含 %new Dock倒影方法，常驻
            %init(G53_SBHIconManager); // gate disableOpenProtection
            %init(G54_SBUIController); // gate disableOpenProtection
            %init(G65_SBIconView);
            %init(G66_SBIconImageView);
            %init(G94_SBUIController); // 充电亮屏 fallback，hook 内判 disableLockScreenChargingWake
            %init(G95_SBBacklightController); // 充电亮屏 fallback，hook 内判 disableLockScreenChargingWake
            %init(G109_NCBadgedIconView); // gate hideBannerNotificationBadges
            %init(G117_SpringBoard);
            %init(G119_SBMainDisplayPolicyAggregator); // gate disableLockScreenTodayView
            %init(G146_NCNotificationMasterList);
            %init(G147_NCNotificationStructuredListViewController);
            %init(G148_CSCoverSheetViewController);
            %init(G148b_SBCoverSheetPrimarySlidingViewController);
            %init(G148c_SBBootDefaults);
            %init(G149_CSPasscodeViewController);
            %init(G189_UIContextMenuInteraction); // gate touch3DAcceleration
            %init(G190_CCUIContinuousSliderView);
            %init(GSearchPill);
            SBXInstallSearchAccessoryHooks();
            if (!sbx_searchAccessoryHooksInstalled) {
                for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                        (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                        dispatch_get_main_queue(), ^{
                            SBXInstallSearchAccessoryHooks();
                            SBXRefreshSearchPills();
                        });
                }
            }
            %init(GLockScreenSeconds);
            %init(GMagSafeAnimation);
            %init(GFiveGA);
            // 亮度三滑条不在 ctor 安装:触碰显示模块/UIScreen 会在 SpringBoard
            // 未初始化时断言卡注销;applicationDidFinishLaunching 后再装。
            %init(G212_SBFolderContainerView); // gate gracefulCloseFolder
            %init(G214_SBDefaultIconModelStore); // gate saveIconLayout
            %init(G215_SBIconListFlowLayout); // gate enableFolder4x4
            %init(G216_SBFloatyFolderView); // gate enableFolder4x4
            %init(G217_SBFolderBackgroundView); // gate enableFolder4x4
            %init(G218__SBIconGridWrapperView); // gate enableFolder4x4
            %init(GFolderPro); // FolderPro 四项,hook 内运行时门控
            %init(G236_SBUIController); // gate fakeBatteryPercent
            %init(G237__UIStatusBarDataBatteryEntry); // gate fakeBatteryPercent
            %init(G238_UIStatusBarBatteryPercentItemView); // gate fakeBatteryPercent
            %init(G239_UIDevice); // gate fakeBatteryPercent
            %init(G240_BCBatteryDevice); // gate fakeBatteryPercent
        }
    }
}
