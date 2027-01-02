// SystemBoxCommon:偏好门控/swizzle/进程守卫公共核心。
// 拆分第一阶段:静态编入每个 dylib 一份(隐藏符号),不新增公共 dylib,
// 避免加载顺序问题。偏好域名/key/默认值不变;发布端仍只在
// SpringBoard 主 dylib(Tweak.x SBLoadPrefs),本文件只读不发布。
#import "MergedMore.h"
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>

#pragma mark - 门控(文件直读为准,notify gate 兜底;仿 MergedTen.m)

// autoScroll 热路径缓存:gate reload 时更新,hook 内只读此静态变量,
// 不读文件/notify。默认开,reload 前为 YES。
BOOL mmAutoScrollOn = YES;
// 通知多行 getter 在通知布局热路径高频调用,同 autoScroll 缓存静态变量,
// reload 时更新,hook 内不加锁不查字典。默认开,reload 前为 YES。
BOOL mmMoreLinesOn = YES;

static NSArray<NSString *> *MMDefaultOnKeys(void) {
    return @[@"moreLinesNotificationsEnabled", @"storageAppCountEnabled",
             @"allowLocationOnceEnabled", @"allowNetworkEnabled",
             @"oledDarkModeEnabled", @"autoScrollEnabled",
             @"avPhotosPiPEnabled",
             @"recorderBubbleEnabled", @"ccMuteModuleEnabled",
             @"tvLockEnabled", @"slideshowProgressEnabled",
             @"removeWidgetBGEnabled", @"quickAppsKillEnabled",
             @"cameraFullscreenPhotoEnabled", @"cameraFullscreenVideoEnabled", @"cameraDoubleTapEnabled", @"cameraPauseEnabled", @"cameraTorchEnabled", @"cameraElapsedEnabled", @"cameraTapConfigEnabled", @"cameraShutterMuteEnabled", @"cameraWeChatMuteEnabled", @"cameraFullscreenPhotoOutputEnabled", @"cameraKeep169PhotoEnabled", @"cameraDefaultAspect169Enabled", @"touchIndicatorEnabled", @"ios27StatusBarEnabled", @"notificationGroupCountEnabled", @"evanescoEnabled", @"oneNotificationListEnabled", @"notiflyxEnabled", @"appBadgeEnabled", @"exactTimeNotificationsEnabled", @"exactTimeAlarmsEnabled", @"swipeAwayNowPlayingEnabled", @"powerSettingsEnabled", @"sileoAvatarSpinEnabled", @"freePIPEnabled", @"freePIPDisablePIPStashEnabled", @"explosiveIconsEnabled"];
}
static NSArray<NSString *> *MMDefaultOffKeys(void) {
    return @[@"removeWidgetBGMaterialEnabled",
             @"removeWidgetBGDarkEnabled"];
}

// 最近一次 reload 的偏好文件快照(nil=文件读不到,走 notify gate)。
static NSDictionary *mmPrefsDict;
static NSMutableDictionary<NSString *, NSNumber *> *mmGateCache;
static NSMutableDictionary<NSString *, NSNumber *> *mmGateOffCache;
static NSLock *mmGateLock;

static BOOL MMComputeGate(NSString *key, BOOL defaultOn) {
    // 调用方须持有 mmGateLock(或在 reload 内)。
    // 单键 notify 显式状态优先:设置页每次切换都发布 state 1=关/2=开。
    // 旧版文件可读就只看文件、缺键默认开,读到残留 jbroot 旧 plist
    // (缺键)时显式关被吞,表现为网络/位置自动允许关了还生效。
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    if (!tokens) tokens = [NSMutableDictionary dictionary];
    int token = tokens[key] ? tokens[key].intValue : -1;
    if (token == -1) {
        NSString *name = [@"com.systembox.gate." stringByAppendingString:key];
        if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
            token = -1;
        if (token != -1) tokens[key] = @(token); // 注册失败不缓存,下次重试
    }
    // CI176:偏好字典显式值优先于 notify state。旧版 state 优先,
    // 设置页发布显式关(state=1)后,SpringBoard/设置进程任一端
    // 读到残留旧值重发 state=2 即覆盖显式关,相机读到恒开,
    // 关「禁用快门提示音」拍照仍无声(CI175 真机)。字典缺键
    // (沙盒读不到文件/域)才靠 notify state,未发布走默认值。
    id v = mmPrefsDict ? mmPrefsDict[key] : nil;
    if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])
        return [v boolValue];
    uint64_t state = 0;
    BOOL got = token != -1 &&
        notify_get_state(token, &state) == NOTIFY_STATUS_OK;
    if (got && state == 1) return NO;  // 显式关
    if (got && state == 2) return YES; // 显式开
    return defaultOn; // 文件缺键/读不到且未发布=默认值
}

static void MMReloadGates(void) {
    static dispatch_once_t gateOnce;
    dispatch_once(&gateOnce, ^{ mmGateLock = [[NSLock alloc] init]; });
    NSString *plistPath = @"/var/mobile/Library/Preferences/com.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    // dladdr 推导当前 jbroot 优先(与 Tweak.x SBJBRootPath/设置页同一套):
    // 残留 jbroot 旧 plist 缺键默认开,会让界面关、tweak 读到开。
    Dl_info info;
    if (dladdr((void *)MMReloadGates, &info) && info.dli_fname) {
        NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                range:NSMakeRange(marker.location + 1,
                                  imagePath.length - marker.location - 1)];
            if (slash.location != NSNotFound)
                [paths addObject:[[imagePath substringToIndex:slash.location]
                                      stringByAppendingString:plistPath]];
        }
    }
    [paths addObject:[@"/var/jb" stringByAppendingString:plistPath]];
    NSArray *entries = [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in entries) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [paths addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry] stringByAppendingString:plistPath]];
    }
    [paths addObject:plistPath];
    NSDictionary *dict = nil;
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([d isKindOfClass:[NSDictionary class]]) { dict = d; break; }
    }
    // CFPreferences 域兜底补缺键:设置页双写文件+域,读到残留 jbroot
    // 旧文件缺键时,域里的显式关不能被默认开吞掉。文件显式值优先。
    {
        CFPreferencesAppSynchronize(CFSTR("com.systembox"));
        CFArrayRef domainKeys = CFPreferencesCopyKeyList(
            CFSTR("com.systembox"), kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost);
        if (domainKeys) {
            NSDictionary *domain = CFBridgingRelease(
                CFPreferencesCopyMultiple(domainKeys,
                    CFSTR("com.systembox"), kCFPreferencesCurrentUser,
                    kCFPreferencesAnyHost));
            CFRelease(domainKeys);
            if ([domain isKindOfClass:[NSDictionary class]] &&
                domain.count) {
                // CI176:域覆盖文件。设置页双写文件+域,域经
                // cfprefsd 是最新值;残留 jbroot 旧文件显式 @YES
                // 盖掉域里显式关会让关开关不恢复。
                NSMutableDictionary *merged =
                    dict ? [dict mutableCopy]
                         : [NSMutableDictionary dictionary];
                [merged addEntriesFromDictionary:domain];
                dict = merged;
            }
        }
    }
    [mmGateLock lock];
    mmPrefsDict = dict;
    if (!mmGateCache) mmGateCache = [NSMutableDictionary dictionary];
    if (!mmGateOffCache)
        mmGateOffCache = [NSMutableDictionary dictionary];
    [mmGateCache removeAllObjects];
    [mmGateOffCache removeAllObjects];
    for (NSString *key in MMDefaultOnKeys())
        mmGateCache[key] = @(MMComputeGate(key, YES));
    for (NSString *key in MMDefaultOffKeys())
        mmGateOffCache[key] = @(MMComputeGate(key, NO));
    mmAutoScrollOn = MMComputeGate(@"autoScrollEnabled", YES);
    mmMoreLinesOn = MMComputeGate(@"moreLinesNotificationsEnabled", YES);
    [mmGateLock unlock];
}

static BOOL MMGateLookup(NSString *key, BOOL defaultOn) {
    if (!key.length) return defaultOn;
    if (!mmGateLock) MMReloadGates();
    // 热路径(sendEvent/postNotification 等)禁字符串分配:
    // 默认关用独立缓存字典,key 本身作键。
    if (!mmGateOffCache)
        mmGateOffCache = [NSMutableDictionary dictionary];
    NSMutableDictionary *cache = defaultOn ? mmGateCache
                                           : mmGateOffCache;
    [mmGateLock lock];
    NSNumber *v = cache[key];
    if (!v) { // MergedMore2/3 的未知 key:按当前快照现算并缓存
        v = @(MMComputeGate(key, defaultOn));
        cache[key] = v;
    }
    [mmGateLock unlock];
    return v.boolValue;
}
void MMGateReload(void) { MMReloadGates(); }
BOOL MMOn(NSString *key) { return MMGateLookup(key, YES); }
BOOL MMOnDefaultOff(NSString *key) { return MMGateLookup(key, NO); }
double MMNumberOr(NSString *key, double fallback) {
    if (!mmGateLock) MMReloadGates();
    [mmGateLock lock];
    id v = mmPrefsDict ? mmPrefsDict[key] : nil;
    double r = ([v isKindOfClass:[NSNumber class]] ||
                [v isKindOfClass:[NSString class]]) ? [v doubleValue] : fallback;
    [mmGateLock unlock];
    return r;
}
double MMNumber(NSString *key) {
    if (!mmGateLock) MMReloadGates();
    [mmGateLock lock];
    id v = mmPrefsDict ? mmPrefsDict[key] : nil;
    double r = ([v isKindOfClass:[NSNumber class]] ||
                [v isKindOfClass:[NSString class]]) ? [v doubleValue] : 0;
    [mmGateLock unlock];
    return r;
}

// 微信主进程只装两项:静音五 C 函数(开才装)+WXNoInterrupt
// (开才装),各入口内读单键 gate。appex 不装任何一项。

// 各 dylib 自有安装回调:MMGateInit 注册 prefschanged 后回调本 dylib
// 的安装函数(幂等),不再全批调度。微信/TikTok 不调用 MMGateInit。
static void (*sbxInstallCallback)(void);
void SBXSetInstallCallback(void (*cb)(void)) { sbxInstallCallback = cb; }
extern void SBXRecorderBubbleRefresh(void) __attribute__((weak));
static void MMPrefsChanged(CFNotificationCenterRef c, void *o,
                           CFStringRef n, const void *obj,
                           CFDictionaryRef u) {
    MMReloadGates();
    if (SBXRecorderBubbleRefresh) SBXRecorderBubbleRefresh();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       MMReloadGates();
                       if (sbxInstallCallback) {
                           @try { sbxInstallCallback(); }
                           @catch (__unused NSException *e) {}
                       }
                   });
}
void MMGateInit(void) {
    if (SBXIsGuardedFamily()) return;
    MMReloadGates();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, MMPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sbxInstallCallback) {
                @try { sbxInstallCallback(); }
                @catch (__unused NSException *e) {}
            }
        });
    });
}

#pragma mark - swizzle / 调用小工具

BOOL MMSwizzle(Class cls, SEL sel, IMP imp, IMP *origOut) {
    if (!cls || !sel || !imp) return NO;
    // 只装一次:重装会把后加载插件的 hook 从链上摘掉(斩链)
    static NSMutableSet<NSString *> *installed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ installed = [NSMutableSet set]; });
    NSString *regKey = [NSString stringWithFormat:@"%p:%s:%p", cls, sel_getName(sel), imp];
    @synchronized (installed) {
        if ([installed containsObject:regKey]) return YES;
        [installed addObject:regKey];
    }
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { @synchronized (installed) { [installed removeObject:regKey]; } return NO; }
    IMP orig = method_getImplementation(m);
    if (orig == imp) return YES;
    if (origOut && !*origOut) *origOut = orig;
    if (class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) return YES;
    method_setImplementation(m, imp);
    return YES;
}
BOOL MMAddMethod(Class cls, SEL sel, IMP imp, const char *types) {
    if (!cls || !sel || !imp || !types) return NO;
    if (class_addMethod(cls, sel, imp, types)) return YES;
    Method m = class_getInstanceMethod(cls, sel);
    return m && method_getImplementation(m) == imp;
}
NSString *MMBundleID(void) {
    return [NSBundle mainBundle].bundleIdentifier ?: @"";
}

static NSString *SBXProcessBundleID(void) {
    static NSString *bundleID;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bundleID = [[NSBundle mainBundle].bundleIdentifier copy] ?: @"";
    });
    return bundleID;
}
static BOOL SBXBundleIDIsFamily(NSString *bundleID, NSString *base) {
    return [bundleID isEqualToString:base] ||
        [bundleID hasPrefix:[base stringByAppendingString:@"."]];
}
BOOL SBXIsWeChatFamily(void) {
    return SBXBundleIDIsFamily(SBXProcessBundleID(),
                               @"com.tencent.xin");
}
BOOL SBXIsBlockedFamily(void) {
    NSString *bundleID = SBXProcessBundleID();
    return SBXBundleIDIsFamily(bundleID, @"com.tencent.mqq") ||
        SBXBundleIDIsFamily(bundleID, @"com.ss.iphone.ugc.Aweme") ||
        SBXBundleIDIsFamily(bundleID, @"com.ss.iphone.ugc.Ame") ||
        SBXBundleIDIsFamily(bundleID, @"com.zhiliaoapp.musically");
}
BOOL SBXIsGuardedFamily(void) {
    return SBXIsWeChatFamily() || SBXIsBlockedFamily();
}
BOOL SBXGateStateOn(NSString *key, BOOL defaultOn) {
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tokens = [NSMutableDictionary dictionary]; });
    int token = -1;
    @synchronized (tokens) {
        token = tokens[key] ? tokens[key].intValue : -1;
        if (token == -1) {
            NSString *name = [@"com.systembox.gate."
                stringByAppendingString:key];
            if (notify_register_check(name.UTF8String, &token) !=
                    NOTIFY_STATUS_OK)
                token = -1;
            if (token != -1) tokens[key] = @(token);
        }
    }
    uint64_t state = 0;
    if (token != -1 &&
        notify_get_state(token, &state) == NOTIFY_STATUS_OK) {
        if (state == 1) return NO;
        if (state == 2) return YES;
    }
    return defaultOn;
}
