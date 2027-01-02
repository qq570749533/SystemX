// 系统军刀并入更多项(机制逆向自用户提供的原包,干净自写):
// 通知多行 / 存储 App 计数 / 定位允许一次 / 无线数据弹窗自动关 /
// OLED 纯黑 / 滚动惯性 / 相册画中画 / 录屏悬浮球 /
// 控制中心静音模块 / 后台内存标签。
// 开关默认开,hook 内判开关,
// 关时走 orig;install 幂等,类晚加载靠 ctor 后 0.5/2/5s 重试补装。
// 私有类一律 objc_getClass/NSClassFromString;AVKit/AVFoundation/
// AudioToolbox 不硬链,dlopen + objc_getClass/dlsym。
// 签名标量/BOOL/double/CGRect 均按真实类型声明,禁止写成 id。
#import "MergedMore.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <notify.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import <mach/mach.h>
#import <sys/sysctl.h>
#import <spawn.h>
#import <sys/stat.h>

#pragma mark - 门控(文件直读为准,notify gate 兜底;仿 MergedTen.m)

static void MMInstallAll(void);
static void MMEnsureRecorderBubble(void);
static BOOL MMIsSpringBoard(void);
// autoScroll 热路径缓存:gate reload 时更新,hook 内只读此静态变量,
// 不读文件/notify。默认开,reload 前为 YES。
static BOOL mmAutoScrollOn = YES;
// 通知多行 getter 在通知布局热路径高频调用,同 autoScroll 缓存静态变量,
// reload 时更新,hook 内不加锁不查字典。默认开,reload 前为 YES。
static BOOL mmMoreLinesOn = YES;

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
static BOOL mmWeChatLaunched;
static void MMInstallWeChatOnlyNow(void) {
    if (![MMBundleID() isEqualToString:@"com.tencent.xin"]) return;
    @try { if (MMInstallMore2) MMInstallMore2(); }
    @catch (__unused NSException *e) {}
    @try { MMInstallBatch5D(); } @catch (__unused NSException *e) {}
}
static void MMInstallWeChatOnly(void) {
    if (![MMBundleID() isEqualToString:@"com.tencent.xin"]) return;
    // 微信卡住不动:ctor 阶段同步装两项会 dlopen 五个框架、
    // swizzle 27 个 ObjC 方法、MSHookFunction 五 C 函数并建
    // CXCallObserver 查 calls,全压在微信启动期主线程。ctor
    // 只登记 DidFinishLaunching,启动完成后再主队列异步装;
    // 开关热切换(prefschanged)时已 launched,直接异步补装。
    if (mmWeChatLaunched) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MMInstallWeChatOnlyNow();
        });
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        mmWeChatLaunched = YES;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            MMInstallWeChatOnlyNow();
                        });
                    }];
    });
}
static void MMWeChatPrefsChanged(CFNotificationCenterRef c, void *o,
                                 CFStringRef n, const void *obj,
                                 CFDictionaryRef u) {
    // 轻回调:只重读两单键 gate 并补装/更新缓存,不全量 reload
    dispatch_async(dispatch_get_main_queue(), ^{
        MMInstallWeChatOnly();
    });
}
static void MMCallOptionalInstalls(void) {
    if ([MMBundleID() isEqualToString:@"com.zhiliaoapp.musically"]) {
        // musically 只放行去创建按钮一项(5G 内分流),其余整批不装
        @try { MMInstallBatch5G(); } @catch (__unused NSException *e) {}
        return;
    }
    if (SBXIsBlockedFamily()) return; // QQ/抖音族整批不装
    // 微信保打开:只装微信静音(More2 分流)+WXNoInterrupt(5D 内分流),
    // 其余批次全跳过(全量 hook 致微信打开卡死,用户实证)。
    // 逐批次异常隔离:一处抛异常不拖死后续全部批次。
    void (^safe)(void (^)(void)) = ^(void (^block)(void)) {
        @try { block(); } @catch (__unused NSException *e) {}
    };
    if (SBXIsWeChatFamily()) {
        MMInstallWeChatOnly(); // appex 在其内直接 return
        return;
    }
    if (MMInstallMore2) safe(^{ MMInstallMore2(); });
    if (MMInstallMore3) safe(^{ MMInstallMore3(); });
    safe(^{ MMInstallBatch1(); }); safe(^{ MMInstallBatch2(); });
    safe(^{ MMInstallBatch3(); }); safe(^{ MMInstallBatch4(); });
    safe(^{ MMInstallBatch5A(); }); safe(^{ MMInstallBatch5B(); });
    safe(^{ MMInstallBatch5C(); }); safe(^{ MMInstallBatch5D(); });
    safe(^{ MMInstallBatch5E(); }); safe(^{ MMInstallBatch5F(); });
    safe(^{ MMInstallBatch5G(); }); safe(^{ MMInstallBatch5H(); });
    safe(^{ MMInstallBatch5I(); });
}
static void MMPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                           const void *obj, CFDictionaryRef u) {
    MMReloadGates();
    // 录屏悬浮球不等 0.3s:开关关闭须立即拆除、录屏中重开须立即显示。
    // MMEnsureRecorderBubble 内部切主队列刷新;仅 SpringBoard 处理。
    if (MMIsSpringBoard()) MMEnsureRecorderBubble();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       MMReloadGates();
                       @try { MMInstallAll(); } @catch (__unused NSException *e) {}
                       MMCallOptionalInstalls();
                   });
}
void MMGateInit(void) {
    if (SBXIsGuardedFamily()) return; // 微信/QQ/抖音族:不全量 reload/不注册全量回调
    MMReloadGates();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, MMPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // 首次初始化后异步补装一次(不在 ctor 里同步碰 UIKit 场景);
        // 本文件 ctor 另有同步 install,各 install 幂等不怕重复。
        dispatch_async(dispatch_get_main_queue(), ^{
            @try { MMInstallAll(); } @catch (__unused NSException *e) {}
            MMCallOptionalInstalls();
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
static id MMCall(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL MMCallBool(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}
static id MMObjectIvar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Class cls = object_getClass(obj);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || (type[0] != '@' && type[0] != '#')) return nil;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 || (size_t)offset + sizeof(void *) >
        class_getInstanceSize(cls)) return nil;
    void *raw = *(void **)((char *)(__bridge void *)obj + offset);
    __unsafe_unretained id v = (__bridge id)raw;
    return (v && (uintptr_t)(__bridge const void *)v >= 0x10000)
        ? v : nil;
}
static BOOL MMIsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL MMIsAppProcess(void) {
    // .app 主进程(含 SpringBoard/Preferences);appex/守护进程为 NO。
    return [[NSBundle mainBundle].bundlePath hasSuffix:@".app"];
}
static UIWindow *MMKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
            if (!fallback && !window.hidden) fallback = window;
        }
    }
    return fallback;
}

#pragma mark - 1. 通知多行 moreLinesNotificationsEnabled(SpringBoard)

// setter/getter 各一 hook 函数,按 _cmd 查表找各自 orig。
typedef struct { const char *name; IMP orig; } MMOrigEntry;
static IMP MMOrigFor(MMOrigEntry *table, int count, SEL cmd) {
    const char *name = sel_getName(cmd);
    for (int i = 0; i < count; i++)
        if (strcmp(table[i].name, name) == 0) return table[i].orig;
    return NULL;
}
static MMOrigEntry mmLineSetters[] = {
    {"setMessageNumberOfLines:", NULL},
    {"setMaximumNumberOfPrimaryTextLines:", NULL},
    {"setMaximumNumberOfPrimaryLargeTextLines:", NULL},
    {"setMaximumNumberOfSecondaryTextLines:", NULL},
    {"setMaximumNumberOfSecondaryLargeTextLines:", NULL},
};
static MMOrigEntry mmLineGetters[] = {
    {"maximumNumberOfPrimaryTextLines", NULL},
    {"maximumNumberOfPrimaryLargeTextLines", NULL},
    {"maximumNumberOfSecondaryTextLines", NULL},
    {"maximumNumberOfSecondaryLargeTextLines", NULL},
};
// VC 侧选择器名按 ShortLookView 的 maximumNumberOf... 命名规律推定,
// 类/方法不存在时 MMSwizzle 返回 NO 跳过,不影响其余 hook。
static MMOrigEntry mmLineVCGetters[] = {
    {"_maximumNumberOfPrimaryTextLinesForProvidedStaticContent", NULL},
    {"_maximumNumberOfPrimaryLargeTextLinesForProvidedStaticContent", NULL},
    {"_maximumNumberOfSecondaryTextLinesForProvidedStaticContent", NULL},
    {"_maximumNumberOfSecondaryLargeTextLinesForProvidedStaticContent", NULL},
};
static void MMLineSetter(id self, SEL _cmd, NSUInteger lines) {
    IMP orig = MMOrigFor(mmLineSetters, 5, _cmd);
    if (!orig) return;
    if (mmMoreLinesOn) lines = 80;
    ((void (*)(id, SEL, NSUInteger))orig)(self, _cmd, lines);
}
static NSUInteger MMLineGetter(id self, SEL _cmd) {
    if (mmMoreLinesOn) return 80;
    IMP orig = MMOrigFor(mmLineGetters, 4, _cmd);
    return orig ? ((NSUInteger (*)(id, SEL))orig)(self, _cmd) : 0;
}
// VC getter 实际无参(选择器无冒号),x2 是寄存器垃圾值。末参绝不能
// 写 id:ARC 会对垃圾值(如 0x103)做 objc_retain 直接崩 SpringBoard
// (2027-01-01 关全部功能日志实锤)。用 void * 原样透传不 retain。
static NSUInteger MMLineVCGetter(id self, SEL _cmd, void *content) {
    if (mmMoreLinesOn) return 80;
    IMP orig = MMOrigFor(mmLineVCGetters, 4, _cmd);
    return orig ? ((NSUInteger (*)(id, SEL, void *))orig)(self, _cmd, content) : 0;
}
static BOOL mmMoreLinesViewInstalled, mmMoreLinesVCInstalled;
static void MMInstallMoreLines(void) {
    // 对照原版 morelinesnotifications:13 hook 全 80 行
    // (view 5 setter + 4 getter,VC 4 getter),filter 为
    // SpringBoard + UIKit 全进程。installed 只在全部 swizzle
    // 成功后置位:类/方法晚加载时靠重试补装,不先置位堵死。
    Class viewCls = objc_getClass("NCNotificationShortLookView");
    Class vcCls = objc_getClass("NCNotificationShortLookViewController");
    if (viewCls && !mmMoreLinesViewInstalled) {
        BOOL ok = YES;
        for (int i = 0; i < 5; i++)
            ok = MMSwizzle(viewCls, NSSelectorFromString(@(mmLineSetters[i].name)),
                      (IMP)MMLineSetter, &mmLineSetters[i].orig) && ok;
        for (int i = 0; i < 4; i++)
            ok = MMSwizzle(viewCls, NSSelectorFromString(@(mmLineGetters[i].name)),
                      (IMP)MMLineGetter, &mmLineGetters[i].orig) && ok;
        if (ok) mmMoreLinesViewInstalled = YES;
    }
    if (vcCls && !mmMoreLinesVCInstalled) {
        BOOL ok = YES;
        for (int i = 0; i < 4; i++)
            ok = MMSwizzle(vcCls, NSSelectorFromString(@(mmLineVCGetters[i].name)),
                      (IMP)MMLineVCGetter, &mmLineVCGetters[i].orig) && ok;
        if (ok) mmMoreLinesVCInstalled = YES;
    }
}

#pragma mark - 2. 存储 App 计数 storageAppCountEnabled(Preferences)

static NSArray *mmFilteredAppSpecs; // 最近一次过滤后的 appSpecs
static IMP mmOrigCreateLegends, mmOrigStorageCell;
static id MMStorageCell(id self, SEL _cmd, UITableView *tableView,
                        NSIndexPath *indexPath) {
    if (MMOn(@"storageAppCountEnabled")) {
        @try {
            id specs = MMCall(self, NSSelectorFromString(@"appSpecs"));
            static __weak id lastSpecs;
            static NSUInteger lastSpecsCount;
            if ([specs isKindOfClass:[NSArray class]] &&
                specs == lastSpecs &&
                [(NSArray *)specs count] == lastSpecsCount &&
                mmFilteredAppSpecs) {
                // 同一份 specs 已过滤过,cell 复用不重扫全部应用
            } else if ([specs isKindOfClass:[NSArray class]]) {
                lastSpecs = specs;
                lastSpecsCount = [(NSArray *)specs count];
                Class cloudCls = objc_getClass("STStorageCloudDiskDetailController");
                NSPredicate *predicate = [NSPredicate predicateWithBlock:
                    ^BOOL(id spec, NSDictionary *bindings) {
                        @try {
                            id identifier = [spec valueForKey:@"identifier"];
                            if ([identifier isEqual:@"com.apple.FileProvider.LocalStorage"] ||
                                [identifier isEqual:@"com.apple.ToneSettingsUsage"])
                                return NO;
                            id detailCls = [spec valueForKey:@"detailControllerClass"];
                            if (cloudCls && detailCls == (id)cloudCls) return NO;
                        } @catch (__unused NSException *e) {}
                        return YES;
                    }];
                mmFilteredAppSpecs = [specs filteredArrayUsingPredicate:predicate];
            }
        } @catch (__unused NSException *e) {}
    }
    return mmOrigStorageCell
        ? ((id (*)(id, SEL, UITableView *, NSIndexPath *))mmOrigStorageCell)
              (self, _cmd, tableView, indexPath)
        : nil;
}
static void MMCreateLegends(id self, SEL _cmd, id legends) {
    if (mmOrigCreateLegends)
        ((void (*)(id, SEL, id))mmOrigCreateLegends)(self, _cmd, legends);
    if (!MMOn(@"storageAppCountEnabled") || !mmFilteredAppSpecs) return;
    UILabel *titleLabel = MMObjectIvar(self, "_titleLabel");
    UILabel *sizeLabel = MMObjectIvar(self, "_sizeLabel");
    if ([titleLabel isKindOfClass:[UILabel class]] &&
        [titleLabel.text isEqualToString:@"iPod touch"]) {
        titleLabel.font = titleLabel.font
            ? [titleLabel.font fontWithSize:13]
            : [UIFont systemFontOfSize:13];
    }
    if (![sizeLabel isKindOfClass:[UILabel class]] || !sizeLabel.text.length)
        return;
    NSString *text = sizeLabel.text;
    // 防重复追加:已含 ", N Apps" 后缀先剥掉旧的再追加。
    if ([text hasSuffix:@" Apps"]) {
        NSRange comma = [text rangeOfString:@", "
                                     options:NSBackwardsSearch];
        if (comma.location != NSNotFound)
            text = [text substringToIndex:comma.location];
    }
    sizeLabel.text = [NSString stringWithFormat:@"%@, %ld Apps", text,
                      (long)mmFilteredAppSpecs.count];
}
static BOOL mmStorageCellInstalled, mmStorageLegendsInstalled;
static void MMInstallStorage(void) {
    if (mmStorageCellInstalled && mmStorageLegendsInstalled) return;
    NSBundle *bundle = [NSBundle bundleWithPath:
        @"/System/Library/PreferenceBundles/StorageSettings.bundle"];
    [bundle load];
    if (!mmStorageLegendsInstalled) {
        Class cls = objc_getClass("PSCapacityBarCell");
        if (cls && MMSwizzle(cls, NSSelectorFromString(@"createLegends:"),
                             (IMP)MMCreateLegends, &mmOrigCreateLegends))
            mmStorageLegendsInstalled = YES;
    }
    if (!mmStorageCellInstalled) {
        Class cls = objc_getClass("STStorageController");
        if (cls && MMSwizzle(cls, @selector(tableView:cellForRowAtIndexPath:),
                             (IMP)MMStorageCell, &mmOrigStorageCell))
            mmStorageCellInstalled = YES;
    }
}

#pragma mark - 3. 定位允许一次 allowLocationOnceEnabled(SpringBoard)

static IMP mmOrigPresent;
static void MMPresent(id self, SEL _cmd, UIViewController *vc,
                      BOOL animated, void (^completion)(void)) {
    // 弹窗不频繁,判定前强制重读:关开关后缓存/通知丢失也不能再生效。
    MMReloadGates();
    // 先判定再呈现:旧版先动画呈现、0.35s 后才关,弹窗必闪一下。
    UIAlertAction *allowOnce = nil;
    if (MMOn(@"allowLocationOnceEnabled") &&
        [vc isKindOfClass:[UIAlertController class]]) {
        BOOL hasOther = NO;
        for (UIAlertAction *action in ((UIAlertController *)vc).actions) {
            NSString *title = action.title;
            if (!title.length) continue;
            if ([title containsString:@"允许一次"] ||
                [title containsString:@"Allow Once"]) {
                allowOnce = action;
            } else if ([title containsString:@"不允许"] ||
                       [title containsString:@"Don't Allow"] ||
                       [title containsString:@"使用 App 时允许"] ||
                       [title containsString:@"Allow While Using App"]) {
                hasOther = YES;
            }
        }
        if (!hasOther) allowOnce = nil;
    }
    if (!allowOnce) {
        if (mmOrigPresent)
            ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))mmOrigPresent)
                (self, _cmd, vc, animated, completion);
        return;
    }
    // 呈现前藏好 + 无动画呈现,下一 runloop 立即选「允许一次」关闭;
    // 关不掉必须恢复可见,防隐形模态挡屏(fail-open)。
    vc.view.alpha = 0;
    vc.view.hidden = YES;
    if (mmOrigPresent)
        ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))mmOrigPresent)
            (self, _cmd, vc, NO, completion);
    __weak UIAlertController *weakAlert = (UIAlertController *)vc;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *strongAlert = weakAlert;
        if (!strongAlert) return;
        SEL sel = NSSelectorFromString(@"_dismissWithAction:");
        if (strongAlert.isBeingDismissed ||
            !strongAlert.presentingViewController ||
            ![strongAlert respondsToSelector:sel]) {
            strongAlert.view.hidden = NO;
            strongAlert.view.alpha = 1;
            return;
        }
        @try {
            ((void (*)(id, SEL, UIAlertAction *))objc_msgSend)
                (strongAlert, sel, allowOnce);
        } @catch (__unused NSException *e) {
            strongAlert.view.hidden = NO;
            strongAlert.view.alpha = 1;
        }
    });
}
static BOOL mmLocationOnceInstalled;
static void MMInstallLocationOnce(void) {
    if (mmLocationOnceInstalled) return;
    if (MMSwizzle([UIViewController class],
              @selector(presentViewController:animated:completion:),
              (IMP)MMPresent, &mmOrigPresent))
        mmLocationOnceInstalled = YES;
}

#pragma mark - 4. 无线数据弹窗自动关 allowNetworkEnabled(SpringBoard)

static IMP mmOrigAlertWillAppear, mmOrigAlertDidAppear;
static BOOL MMIsNetworkAlert(id self, UIAlertAction **firstActionOut) {
    id message = MMCall(self, @selector(message));
    if (![message isEqual:@"关闭无线数据时，部分功能可能无法使用。"])
        return NO;
    id actions = MMCall(self, @selector(actions));
    id first = [actions isKindOfClass:[NSArray class]]
        ? [(NSArray *)actions firstObject] : nil;
    if (!first) return NO;
    if (firstActionOut) *firstActionOut = first;
    return YES;
}
static void MMAlertWillAppear(id self, SEL _cmd, BOOL animated) {
    MMReloadGates(); // 关开关后缓存/通知丢失也不能再生效
    // 对照原包 ghallownetwork:原版也是 orig 后 _setHidden:YES、
    // didAppear 才关,呈现动画期间会闪一下。改 orig 前先隐藏 +
    // 无动画呈现,动画还没跑弹窗已不可见。
    BOOL hit = MMOn(@"allowNetworkEnabled") && MMIsNetworkAlert(self, NULL) &&
        [self respondsToSelector:
            NSSelectorFromString(@"_dismissAnimated:triggeringAction:")];
    if (hit) {
        SEL sel = NSSelectorFromString(@"_setHidden:");
        if ([self respondsToSelector:sel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, sel, YES);
        UIView *view = [(UIViewController *)self viewIfLoaded];
        view.alpha = 0;
        view.hidden = YES;
        animated = NO;
    }
    if (mmOrigAlertWillAppear)
        ((void (*)(id, SEL, BOOL))mmOrigAlertWillAppear)(self, _cmd, animated);
    if (hit) { // orig 可能把隐藏状态重置,再压一次
        SEL sel = NSSelectorFromString(@"_setHidden:");
        if ([self respondsToSelector:sel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, sel, YES);
        UIView *view = [(UIViewController *)self viewIfLoaded];
        view.alpha = 0;
        view.hidden = YES;
    }
}
static void MMAlertDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mmOrigAlertDidAppear)
        ((void (*)(id, SEL, BOOL))mmOrigAlertDidAppear)(self, _cmd, animated);
    UIAlertAction *first = nil;
    if (!MMOn(@"allowNetworkEnabled") || !MMIsNetworkAlert(self, &first)) {
        // willAppear 已藏、didAppear 时开关关/不命中:恢复可见,防隐形模态挡屏
        SEL unhide = NSSelectorFromString(@"_setHidden:");
        if ([self respondsToSelector:unhide])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, unhide, NO);
        UIView *view = [(UIViewController *)self viewIfLoaded];
        view.hidden = NO;
        view.alpha = 1;
        return;
    }
    SEL sel = NSSelectorFromString(@"_dismissAnimated:triggeringAction:");
    if (![self respondsToSelector:sel]) {
        SEL unhide = NSSelectorFromString(@"_setHidden:");
        if ([self respondsToSelector:unhide])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, unhide, NO);
        UIView *view = [(UIViewController *)self viewIfLoaded];
        view.hidden = NO;
        view.alpha = 1;
        return;
    }
    @try {
        // animated 按 BOOL 传 NO(objc_msgSend 强类型);原包 performSelector
        // 传 @NO 实际是指针非空=YES,此处选无动画,待真机验证。
        ((void (*)(id, SEL, BOOL, UIAlertAction *))objc_msgSend)
            (self, sel, NO, first);
    } @catch (__unused NSException *e) {
        SEL unhide = NSSelectorFromString(@"_setHidden:");
        if ([self respondsToSelector:unhide])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, unhide, NO);
        UIView *view = [(UIViewController *)self viewIfLoaded];
        view.hidden = NO;
        view.alpha = 1;
    }
}
static BOOL mmNetworkAlertInstalled;
static void MMInstallNetworkAlert(void) {
    if (mmNetworkAlertInstalled) return;
    Class cls = objc_getClass("_SBAlertController");
    if (!cls) return;
    BOOL ok = MMSwizzle(cls, @selector(viewWillAppear:),
              (IMP)MMAlertWillAppear, &mmOrigAlertWillAppear);
    ok = MMSwizzle(cls, @selector(viewDidAppear:),
              (IMP)MMAlertDidAppear, &mmOrigAlertDidAppear) && ok;
    if (ok) mmNetworkAlertInstalled = YES;
}

#pragma mark - 5. OLED 纯黑 oledDarkModeEnabled(.app + SpringBoard + Preferences)

// kind:0=深色纯黑 1=深色 0.06 灰 2=深色亮度×0.75
static MMOrigEntry mmOledColors[] = {
    {"systemBackgroundColor", NULL},
    {"systemGroupedBackgroundColor", NULL},
    {"groupTableViewBackgroundColor", NULL},
    {"tableBackgroundColor", NULL},
    {"secondarySystemBackgroundColor", NULL},
    {"secondarySystemGroupedBackgroundColor", NULL},
    {"tertiarySystemBackgroundColor", NULL},
    {"tertiarySystemGroupedBackgroundColor", NULL},
    {"tableCellPlainBackgroundColor", NULL},
    {"tableCellGroupedBackgroundColor", NULL},
    {"systemGrayColor", NULL},
    {"systemGray2Color", NULL},
    {"systemGray3Color", NULL},
    {"systemGray4Color", NULL},
    {"systemGray5Color", NULL},
    {"separatorColor", NULL},
    {"opaqueSeparatorColor", NULL},
    {"tableSeparatorColor", NULL},
};
static const int mmOledKinds[18] = {
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2,
};
static NSMutableDictionary<NSString *, UIColor *> *mmOledCache;
static UIColor *MMOledColor(id self, SEL _cmd, int kind) {
    IMP orig = MMOrigFor(mmOledColors, 18, _cmd);
    UIColor *origColor = orig
        ? ((UIColor * (*)(id, SEL))orig)(self, _cmd) : nil;
    if (!origColor || !MMOn(@"oledDarkModeEnabled")) return origColor;
    NSString *name = NSStringFromSelector(_cmd);
    @synchronized ([UIColor class]) {
        if (!mmOledCache) mmOledCache = [NSMutableDictionary dictionary];
        UIColor *cached = mmOledCache[name];
        if (cached) return cached;
        // orig 本身是动态色:provider 里先按当前 trait 解析 orig,
        // 浅色原样返回,深色换变体(变暗基于深色解析值)。
        UIColor *dynamic = [UIColor colorWithDynamicProvider:
            ^UIColor *(UITraitCollection *trait) {
                UIColor *resolved =
                    [origColor resolvedColorWithTraitCollection:trait];
                if (trait.userInterfaceStyle != UIUserInterfaceStyleDark)
                    return resolved;
                if (kind == 0) return [UIColor blackColor];
                if (kind == 1)
                    return [UIColor colorWithWhite:0.06 alpha:1.0];
                CGFloat h = 0, s = 0, b = 0, a = 1;
                if ([resolved getHue:&h saturation:&s brightness:&b alpha:&a])
                    return [UIColor colorWithHue:h saturation:s
                                      brightness:b * 0.75 alpha:a];
                return resolved; // getHue 失败兜底 orig
            }];
        mmOledCache[name] = dynamic;
        return dynamic;
    }
}
static UIColor *MMOledBlack(id self, SEL _cmd) { return MMOledColor(self, _cmd, 0); }
static UIColor *MMOledCell(id self, SEL _cmd)  { return MMOledColor(self, _cmd, 1); }
static UIColor *MMOledGray(id self, SEL _cmd)  { return MMOledColor(self, _cmd, 2); }
static BOOL mmOledInstalled, mmOledWorkspaceHooked;
static void MMInstallOLEDNow(void) {
    if (mmOledInstalled) return;
    mmOledInstalled = YES;
    Class meta = object_getClass([UIColor class]);
    for (int i = 0; i < 18; i++) {
        IMP imp = mmOledKinds[i] == 0 ? (IMP)MMOledBlack
                : mmOledKinds[i] == 1 ? (IMP)MMOledCell
                                      : (IMP)MMOledGray;
        MMSwizzle(meta, NSSelectorFromString(@(mmOledColors[i].name)),
                  imp, &mmOledColors[i].orig);
    }
}
static IMP mmOrigFinishInit;
static void MMFinishInit(id self, SEL _cmd) {
    if (mmOrigFinishInit)
        ((void (*)(id, SEL))mmOrigFinishInit)(self, _cmd);
    MMInstallOLEDNow();
}
static void MMInstallOLED(void) {
    if (mmOledInstalled) return;
    if (!MMIsSpringBoard()) { MMInstallOLEDNow(); return; }
    // SpringBoard 等 SBMainWorkspace _finishInitialization 后再装,
    // 免得启动早期换色影响系统自身界面初始化。
    if (!mmOledWorkspaceHooked) {
        Class cls = objc_getClass("SBMainWorkspace");
        if (cls && MMSwizzle(cls, NSSelectorFromString(@"_finishInitialization"),
                             (IMP)MMFinishInit, &mmOrigFinishInit)) {
            mmOledWorkspaceHooked = YES;
            // 兜底:5s 后 workspace 仍未 finish(或已 finish 错过)直接装。
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                           (int64_t)(5.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ MMInstallOLEDNow(); });
            return;
        }
        if (mmOledWorkspaceHooked) return; // 已 hook,等 finish/5s 兜底
    }
    // 类还没加载:靠 ctor 重试;若重试耗尽仍无类,MMInstallAll 的
    // 5s 重试后由下方兜底定时器装上(只排一次)。
    static BOOL fallbackScheduled;
    if (!fallbackScheduled) {
        fallbackScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                       (int64_t)(6.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ MMInstallOLEDNow(); });
    }
}

#pragma mark - 6. 滚动惯性 autoScrollEnabled(照搬原版 com.tsangbaby.autoscroll)

// 原版机制全量照搬(反汇编实证):无适用判定、无边界恢复、双轴写入、
// 拖拽开始预置 1-2^-24 近无摩擦。唯一保留系统军刀开关:关时只走
// orig 不写入(中途关不会停下正在滚的页面,与原版残留行为一致)。
// 注入范围对齐原版 UIKit filter:桌面/设置/appex 都装。
static IMP mmOrigSmoothScroll, mmOrigWillBeginDragging;
static Ivar mmVelocityIvar, mmDecelerationIvar;
static void MMSmoothScroll(id self, SEL _cmd, double updateTime) {
    if (mmOrigSmoothScroll)
        ((void (*)(id, SEL, double))mmOrigSmoothScroll)(self, _cmd, updateTime);
    if (!mmAutoScrollOn || !mmVelocityIvar || !mmDecelerationIvar) return;
    double *velocity = (double *)((char *)(__bridge void *)self +
                                  ivar_getOffset(mmVelocityIvar));
    double v = fabs(*velocity);
    if (!(v >= (double)0.1f && v < 1.0)) return;
    double *deceleration = (double *)((char *)(__bridge void *)self +
                                      ivar_getOffset(mmDecelerationIvar));
    double factor = (double)(float)(0.99999940395355224609375 +
                                    v * 0.000000536441802978515625);
    deceleration[0] = factor; // 双轴同值(原版 stp 双写)
    deceleration[1] = factor;
}
static void MMWillBeginDragging(id self, SEL _cmd) {
    if (mmOrigWillBeginDragging)
        ((void (*)(id, SEL))mmOrigWillBeginDragging)(self, _cmd);
    if (!mmAutoScrollOn || !mmDecelerationIvar) return;
    double *deceleration = (double *)((char *)(__bridge void *)self +
                                      ivar_getOffset(mmDecelerationIvar));
    deceleration[0] = deceleration[1] = 0.999999940395355224609375;
}
static BOOL mmAutoScrollInstalled;
static void MMInstallAutoScroll(void) {
    if (mmAutoScrollInstalled) return;
    Class cls = [UIScrollView class];
    mmVelocityIvar = class_getInstanceVariable(cls, "_verticalVelocity");
    mmDecelerationIvar = class_getInstanceVariable(cls, "_decelerationFactor");
    // ivar 类型校验:布局与假设不符就不装,防写坏相邻 ivar
    const char *vType = mmVelocityIvar
        ? ivar_getTypeEncoding(mmVelocityIvar) : NULL;
    const char *dType = mmDecelerationIvar
        ? ivar_getTypeEncoding(mmDecelerationIvar) : NULL;
    if (!vType || vType[0] != 'd' || !dType ||
        !strstr(dType, "CGSize")) {
        mmVelocityIvar = NULL;
        mmDecelerationIvar = NULL;
        return;
    }
    BOOL ok = MMSwizzle(cls, NSSelectorFromString(@"_smoothScrollWithUpdateTime:"),
              (IMP)MMSmoothScroll, &mmOrigSmoothScroll);
    ok = MMSwizzle(cls, NSSelectorFromString(@"_scrollViewWillBeginDragging"),
              (IMP)MMWillBeginDragging, &mmOrigWillBeginDragging) || ok;
    if (ok) mmAutoScrollInstalled = YES; // 成功才置位,晚加载可重试
}

#pragma mark - 8. 相册画中画 avPhotosPiPEnabled(com.apple.mobileslideshow)

static IMP mmOrigSetToolbarItems, mmOrigPiPSupported;
static __weak id mmBarsController; // PUOneUpBarsController 弱引用
static char mmKeyPlayerVC;
static char mmKeyPiPFlexSpace;
static void MMPlayInAVPlayer(id self, SEL _cmd) {
    if (!MMOn(@"avPhotosPiPEnabled")) return;
    id bars = mmBarsController;
    if (!bars) return;
    // 暂停原播放
    NSURL *url = nil;
    @try {
        id itemsController = [bars valueForKey:@"_playPauseBarItemsController"];
        id videoPlayer = [itemsController valueForKey:@"_videoPlayer"];
        id playerItem = [videoPlayer valueForKey:@"playerItem"];
        id value = [playerItem valueForKey:@"_URL"];
        if ([value isKindOfClass:[NSURL class]]) url = value;
    } @catch (__unused NSException *e) {}
    if (!url) return;
    SEL pauseSel = NSSelectorFromString(@"_performPlayPauseAction:");
    if ([bars respondsToSelector:pauseSel])
        ((void (*)(id, SEL, id))objc_msgSend)(bars, pauseSel, nil);
    // AVAudioSession 类别 Playback + active(类与常量均动态取,不硬链)
    Class sessionCls = objc_getClass("AVAudioSession");
    id session = sessionCls ? MMCall(sessionCls, @selector(sharedInstance)) : nil;
    if (session) {
        if ([session respondsToSelector:@selector(setCategory:error:)])
            ((BOOL (*)(id, SEL, NSString *, NSError **))objc_msgSend)
                (session, @selector(setCategory:error:),
                 @"AVAudioSessionCategoryPlayback", NULL);
        if ([session respondsToSelector:@selector(setActive:error:)])
            ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)
                (session, @selector(setActive:error:), YES, NULL);
    }
    Class itemCls = objc_getClass("AVPlayerItem");
    Class playerCls = objc_getClass("AVPlayer");
    Class playerVCCls = objc_getClass("AVPlayerViewController");
    if (!itemCls || !playerCls || !playerVCCls) return;
    id playerItem = ((id (*)(id, SEL, NSURL *))objc_msgSend)
        ([itemCls alloc], @selector(initWithURL:), url);
    id player = ((id (*)(id, SEL, id))objc_msgSend)
        ([playerCls alloc], @selector(initWithPlayerItem:), playerItem);
    UIViewController *playerVC = [[playerVCCls alloc] init];
    if (!playerItem || !player || !playerVC) return;
    if ([playerVC respondsToSelector:@selector(setPlayer:)])
        ((void (*)(id, SEL, id))objc_msgSend)(playerVC, @selector(setPlayer:), player);
    if ([playerVC respondsToSelector:@selector(setDelegate:)])
        ((void (*)(id, SEL, id))objc_msgSend)(playerVC, @selector(setDelegate:), self);
    // 关联对象存 toolbar 上保活(toolbar 是 delegate,需防 playerVC 释放)
    objc_setAssociatedObject(self, &mmKeyPlayerVC, playerVC,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([player respondsToSelector:@selector(play)])
        ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
    UIViewController *root = MMKeyWindow().rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    [root presentViewController:playerVC animated:YES completion:nil];
}
static void MMRestorePiP(id self, SEL _cmd, UIViewController *playerVC,
                         void (^completion)(BOOL)) {
    UIViewController *root = MMKeyWindow().rootViewController;
    while (root.presentedViewController &&
           root.presentedViewController != playerVC)
        root = root.presentedViewController;
    if (root && root.presentedViewController != playerVC)
        [root presentViewController:playerVC animated:YES completion:nil];
    if (completion) completion(YES);
}
static void MMSetToolbarItems(id self, SEL _cmd, NSArray *items) {
    NSArray *result = items;
    if ([items isKindOfClass:[NSArray class]]) {
        Class barsCls = objc_getClass("PUOneUpBarsController");
        for (UIBarButtonItem *item in items) {
            if (![item isKindOfClass:[UIBarButtonItem class]]) continue;
            id target = item.target;
            if (target && ((barsCls && [target isKindOfClass:barsCls]) ||
                [NSStringFromClass([target class])
                    isEqualToString:@"PUOneUpBarsController"]))
                mmBarsController = target;
        }
        BOOL showing = MMCallBool(mmBarsController,
            NSSelectorFromString(@"isShowingPlayPauseButton")) ||
            MMCallBool(self, NSSelectorFromString(@"isShowingPlayPauseButton"));
        BOOL alreadyHasPiP = NO;
        for (UIBarButtonItem *item in items)
            if ([item isKindOfClass:[UIBarButtonItem class]] &&
                item.target == self &&
                item.action == @selector(mm_playInAVPlayer))
                alreadyHasPiP = YES;
        if (!MMOn(@"avPhotosPiPEnabled") && alreadyHasPiP) {
            NSMutableArray *mutable = [items mutableCopy];
            [mutable removeObjectsAtIndexes:[mutable
                indexesOfObjectsPassingTest:^BOOL(id item, NSUInteger idx, BOOL *stop) {
                    if (![item isKindOfClass:[UIBarButtonItem class]])
                        return NO;
                    UIBarButtonItem *bi = (UIBarButtonItem *)item;
                    // 连我们加的弹性间距一起删,不留空档
                    if (objc_getAssociatedObject(bi, &mmKeyPiPFlexSpace))
                        return YES;
                    return bi.target == self &&
                        bi.action == @selector(mm_playInAVPlayer);
                }]];
            result = mutable;
        } else if (MMOn(@"avPhotosPiPEnabled") && showing && !alreadyHasPiP) {
            NSMutableArray *mutable = [items mutableCopy];
            UIBarButtonItem *pipItem = [[UIBarButtonItem alloc]
                initWithImage:[UIImage systemImageNamed:@"pip"]
                        style:UIBarButtonItemStylePlain
                       target:self
                       action:@selector(mm_playInAVPlayer)];
            // 图1原版工具栏均匀分布:画中画前加弹性间距,与其它
            // 图标等距;旧版直接追加,删除/画中画挤在一起(图3)。
            UIBarButtonItem *flex = [[UIBarButtonItem alloc]
                initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                     target:nil action:nil];
            objc_setAssociatedObject(flex, &mmKeyPiPFlexSpace, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // 全部按钮间距一致:剥掉原有弹性/固定间距,按钮(含画中画)
            // 之间逐个插入等量弹性间距,不只在画中画前加一个
            // (旧版删除/画中画间距明显小于其它按钮)。
            NSMutableArray *buttons = [NSMutableArray array];
            for (UIBarButtonItem *item in mutable) {
                if (![item isKindOfClass:[UIBarButtonItem class]]) continue;
                if (objc_getAssociatedObject(item, &mmKeyPiPFlexSpace)) continue;
                // systemItem 弹性=5/固定=6,无 target/action 的间距项剥掉
                if (!item.target && !item.action && !item.image &&
                    !item.title.length && !item.customView) continue;
                [buttons addObject:item];
            }
            [buttons addObject:pipItem];
            NSMutableArray *spaced = [NSMutableArray array];
            for (NSUInteger i = 0; i < buttons.count; i++) {
                if (i) {
                    UIBarButtonItem *f = [[UIBarButtonItem alloc]
                        initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                             target:nil action:nil];
                    objc_setAssociatedObject(f, &mmKeyPiPFlexSpace, @YES,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [spaced addObject:f];
                }
                [spaced addObject:buttons[i]];
            }
            (void)flex;
            result = spaced;
        }
    }
    if (mmOrigSetToolbarItems)
        ((void (*)(id, SEL, NSArray *))mmOrigSetToolbarItems)
            (self, _cmd, result);
}
static BOOL MMPiPSupported(id self, SEL _cmd) {
    if (MMOn(@"avPhotosPiPEnabled")) return YES;
    return mmOrigPiPSupported
        ? ((BOOL (*)(id, SEL))mmOrigPiPSupported)(self, _cmd) : NO;
}
static BOOL mmAVPiPToolbarInstalled, mmAVPiPSupportedInstalled;
static void MMInstallAVPiP(void) {
    dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_NOW);
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation",
           RTLD_NOW);
    if (!mmAVPiPToolbarInstalled) {
        Class cls = objc_getClass("PUExtendedToolbar");
        if (cls) {
            MMAddMethod(cls, @selector(mm_playInAVPlayer),
                        (IMP)MMPlayInAVPlayer, "v@:");
            MMAddMethod(cls, NSSelectorFromString(
                @"playerViewController:restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:"),
                (IMP)MMRestorePiP, "v@:@?");
            if (MMSwizzle(cls, NSSelectorFromString(@"_setToolbarItems:"),
                          (IMP)MMSetToolbarItems, &mmOrigSetToolbarItems))
                mmAVPiPToolbarInstalled = YES;
        }
    }
    if (!mmAVPiPSupportedInstalled) {
        Class cls = objc_getClass("AVPictureInPictureController");
        if (cls && MMSwizzle(object_getClass(cls),
                             NSSelectorFromString(@"isPictureInPictureSupported"),
                             (IMP)MMPiPSupported, &mmOrigPiPSupported))
            mmAVPiPSupportedInstalled = YES;
    }
}

#pragma mark - 9. 录屏悬浮球 recorderBubbleEnabled(SpringBoard)

// 原版 com.sini.recorder-bubble 花瓣参数照写:44x44 clear 容器、
// CAReplicatorLayer 6 副本、双白圆 screenBlendMode、5.5s 关键帧
// (position.x/scale/opacity/容器 rotation 均为摆动而非整圈旋转)。
// 显隐:shouldShow = 开关开 && 正在录屏。未录屏不建窗口;开关关闭
// 立即拆除窗口/球/手势/rootVC(不停录屏);录屏中重开立即显示。
// 录屏信号优先 hook RPDaemonProxy(原版机制),不可用时兜底
// RPScreenRecorder setRecording: 包装(orig 无条件先行、BOOL 原样
// 透传,录屏勿扰 hook 在调用链中照常工作)。

static BOOL mmBubbleRecording;
static CFAbsoluteTime mmBubbleLastEventTime;
static CGPoint mmBubbleSavedCenter;
static BOOL mmBubbleHasSavedCenter;
static void MMRefreshRecorderBubble(void);

@interface MMRecorderBubbleView : UIView
@property (nonatomic) BOOL didPan;
@end
@implementation MMRecorderBubbleView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = 22;
        self.layer.masksToBounds = NO;
        self.clipsToBounds = NO;
        self.userInteractionEnabled = YES;
        CAReplicatorLayer *replicator = [CAReplicatorLayer layer];
        replicator.frame = CGRectMake(0, 0, 44, 44);
        replicator.instanceCount = 6;
        replicator.instanceColor =
            [UIColor colorWithRed:0.17 green:0.59 blue:0.60 alpha:1].CGColor;
        replicator.instanceRedOffset = (float)((0.31 - 0.17) / 6.0);
        replicator.instanceGreenOffset = (float)((0.85 - 0.59) / 6.0);
        replicator.instanceBlueOffset = (float)((0.62 - 0.60) / 6.0);
        replicator.instanceTransform = CATransform3DMakeRotation(
            (CGFloat)(-2.0 * M_PI / 6.0), 0, 0, 1);
        // 子圆1:圆心(22,22)半径8,完整圆 path。
        CAShapeLayer *circle1 = [CAShapeLayer layer];
        circle1.frame = CGRectMake(0, 0, 44, 44);
        CGPathRef path1 = CGPathCreateWithEllipseInRect(
            CGRectMake(14, 14, 16, 16), NULL);
        circle1.path = path1;
        CGPathRelease(path1);
        circle1.fillColor = [UIColor whiteColor].CGColor;
        circle1.compositingFilter = @"screenBlendMode";
        CAKeyframeAnimation *move =
            [CAKeyframeAnimation animationWithKeyPath:@"position.x"];
        move.values = @[@22, @10, @10, @22];
        move.keyTimes = @[@0.1, @0.4, @0.5, @0.95];
        CAKeyframeAnimation *scale1 =
            [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        scale1.values = @[@1, @1.5, @1.5, @1];
        scale1.keyTimes = @[@0.1, @0.4, @0.5, @0.95];
        CAAnimationGroup *group1 = [CAAnimationGroup animation];
        group1.animations = @[move, scale1];
        group1.duration = 5.5;
        group1.repeatCount = HUGE_VALF;
        [circle1 addAnimation:group1 forKey:@"mmPetalMove"];
        [replicator addSublayer:circle1];
        // 子圆2:圆心(10,22)半径12,model opacity=0,展开位残影。
        CAShapeLayer *circle2 = [CAShapeLayer layer];
        circle2.frame = CGRectMake(0, 0, 44, 44);
        CGPathRef path2 = CGPathCreateWithEllipseInRect(
            CGRectMake(-2, 10, 24, 24), NULL);
        circle2.path = path2;
        CGPathRelease(path2);
        circle2.fillColor = [UIColor whiteColor].CGColor;
        circle2.compositingFilter = @"screenBlendMode";
        circle2.opacity = 0;
        CAKeyframeAnimation *fade =
            [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fade.values = @[@0, @0.3, @0];
        fade.keyTimes = @[@0.45, @0.5, @0.8];
        CAKeyframeAnimation *scale2 =
            [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        scale2.values = @[@1, @1, @0.78];
        scale2.keyTimes = @[@0, @0.5, @0.8];
        CAAnimationGroup *group2 = [CAAnimationGroup animation];
        group2.animations = @[fade, scale2];
        group2.duration = 5.5;
        group2.repeatCount = HUGE_VALF;
        [circle2 addAnimation:group2 forKey:@"mmPetalGhost"];
        [replicator addSublayer:circle2];
        // 容器 rotation:-π/3 与 π/3 之间摆动,不是整圈旋转。
        CAKeyframeAnimation *rotation = [CAKeyframeAnimation
            animationWithKeyPath:@"transform.rotation.z"];
        rotation.values = @[@(-M_PI / 3.0), @(-M_PI / 3.0),
                            @(M_PI / 3.0), @(M_PI / 3.0), @(-M_PI / 3.0)];
        rotation.keyTimes = @[@0, @0.1, @0.4, @0.5, @0.95];
        rotation.duration = 5.5;
        rotation.repeatCount = HUGE_VALF;
        [replicator addAnimation:rotation forKey:@"mmPetalRotation"];
        [self.layer addSublayer:replicator];
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(mm_tapped:)]];
        [self addGestureRecognizer:[[UIPanGestureRecognizer alloc]
            initWithTarget:self action:@selector(mm_panned:)]];
    }
    return self;
}
- (void)mm_tapped:(UITapGestureRecognizer *)recognizer {
    if (self.didPan) { self.didPan = NO; return; } // 拖拽松手不误触
    // 球仅录屏时可见,点按只停止录屏(无开始入口)。
    dlopen("/System/Library/Frameworks/ReplayKit.framework/ReplayKit",
           RTLD_NOW);
    Class cls = objc_getClass("RPScreenRecorder");
    id recorder = cls ? MMCall(cls, @selector(sharedRecorder)) : nil;
    if (!recorder) return;
    SEL sel = NSSelectorFromString(@"stopSystemRecording:");
    if (![recorder respondsToSelector:sel]) return;
    @try {
        ((void (*)(id, SEL, void (^)(NSError *)))objc_msgSend)
            (recorder, sel, ^(__unused NSError *error) {});
    } @catch (__unused NSException *e) { return; }
    // 正常靠 stop/didStop/setRecording 事件隐藏;事件若漏,延迟刷新
    // 按 isRecording 对账拆除,不把球留在桌面。
    for (NSNumber *delay in @[@1.0, @3.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ MMRefreshRecorderBubble(); });
    }
}
- (void)mm_panned:(UIPanGestureRecognizer *)recognizer {
    UIView *host = self.superview;
    if (!host) return;
    CGPoint translation = [recognizer translationInView:host];
    if (fabs(translation.x) > 8 || fabs(translation.y) > 8)
        self.didPan = YES;
    CGPoint center = self.center;
    center.x += translation.x;
    center.y += translation.y;
    [recognizer setTranslation:CGPointZero inView:host];
    if (recognizer.state == UIGestureRecognizerStateEnded ||
        recognizer.state == UIGestureRecognizerStateCancelled) {
        CGRect bounds = host.bounds; // 松手钳制回 bounds
        center.x = MIN(MAX(center.x, 22), MAX(22, bounds.size.width - 22));
        center.y = MIN(MAX(center.y, 22), MAX(22, bounds.size.height - 22));
    }
    self.center = center;
    mmBubbleSavedCenter = center; // 静态保存,重建不回(100,100)
    mmBubbleHasSavedCenter = YES;
}
@end

@interface MMRecorderBubbleWindow : UIWindow
@property (nonatomic, strong) MMRecorderBubbleView *bubbleView;
@end
@implementation MMRecorderBubbleWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // 触点不在球内穿透,不挡 SpringBoard 其它操作。
    if (!self.bubbleView || self.bubbleView.hidden ||
        !CGRectContainsPoint(self.bubbleView.frame, point))
        return nil;
    return [super hitTest:point withEvent:event];
}
@end

static MMRecorderBubbleWindow *mmBubbleWindow;
static NSUInteger mmBubbleGeneration;
static BOOL mmBubbleFadingOut;
static BOOL mmBubbleSceneRetryPending;

static BOOL MMQueryIsRecording(BOOL *available) {
    dlopen("/System/Library/Frameworks/ReplayKit.framework/ReplayKit",
           RTLD_NOW);
    Class cls = objc_getClass("RPScreenRecorder");
    id recorder = cls ? MMCall(cls, @selector(sharedRecorder)) : nil;
    if (!recorder || ![recorder respondsToSelector:@selector(isRecording)]) {
        if (available) *available = NO;
        return NO;
    }
    if (available) *available = YES;
    return MMCallBool(recorder, @selector(isRecording));
}

static void MMTeardownRecorderBubbleOnMain(void) {
    mmBubbleGeneration++;
    mmBubbleFadingOut = NO;
    if (!mmBubbleWindow) return;
    MMRecorderBubbleWindow *window = mmBubbleWindow;
    mmBubbleWindow = nil;
    if (window.bubbleView) {
        mmBubbleSavedCenter = window.bubbleView.center;
        mmBubbleHasSavedCenter = YES;
        for (UIGestureRecognizer *gesture in
             [window.bubbleView.gestureRecognizers copy])
            [window.bubbleView removeGestureRecognizer:gesture];
        [window.bubbleView removeFromSuperview];
        window.bubbleView = nil;
    }
    window.hidden = YES;
    window.rootViewController = nil;
}

static void MMRefreshRecorderBubbleOnMain(void) {
    if (!MMIsSpringBoard()) return;
    BOOL enabled = MMOn(@"recorderBubbleEnabled");
    if (!enabled) {
        // 开关关闭立即拆除,不调用 stopSystemRecording、不中断录屏;
        // mmBubbleRecording 保留,录屏中重开可立即按当前状态显示。
        MMTeardownRecorderBubbleOnMain();
        return;
    }
    // 事件后 3s 内信任 hook 状态(start/stop 时 isRecording 可能滞后);
    // 其余时候以 isRecording 对账(补装/重开/漏事件)。
    BOOL available = NO;
    BOOL queried = MMQueryIsRecording(&available);
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (available && (mmBubbleLastEventTime == 0 ||
                      now - mmBubbleLastEventTime > 3.0))
        mmBubbleRecording = queried;
    BOOL shouldShow = enabled && mmBubbleRecording;
    if (!shouldShow) {
        if (mmBubbleWindow && !mmBubbleFadingOut) {
            mmBubbleFadingOut = YES;
            NSUInteger generation = ++mmBubbleGeneration;
            MMRecorderBubbleWindow *window = mmBubbleWindow;
            [UIView animateWithDuration:0.3 animations:^{
                window.alpha = 0;
            } completion:^(BOOL finished) {
                if (generation != mmBubbleGeneration) return;
                if (finished && mmBubbleWindow == window &&
                    !(MMOn(@"recorderBubbleEnabled") && mmBubbleRecording))
                    MMTeardownRecorderBubbleOnMain();
                else
                    mmBubbleFadingOut = NO;
            }];
        }
        return;
    }
    if (mmBubbleWindow) {
        mmBubbleGeneration++; // 作废进行中的淡出拆除
        mmBubbleFadingOut = NO;
        mmBubbleWindow.hidden = NO;
        [UIView animateWithDuration:0.4 animations:^{
            mmBubbleWindow.alpha = 1;
        }];
        return;
    }
    UIWindowScene *scene = nil;
    for (UIScene *candidate in
         [UIApplication sharedApplication].connectedScenes) {
        if ([candidate isKindOfClass:[UIWindowScene class]] &&
            candidate.activationState ==
                UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) {
        // 场景未就绪:仅 shouldShow 时重试,重试时重新判定,
        // 关开关/停录屏后不会把球建回来。
        if (!mmBubbleSceneRetryPending) {
            mmBubbleSceneRetryPending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                           (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                               mmBubbleSceneRetryPending = NO;
                               MMRefreshRecorderBubbleOnMain();
                           });
        }
        return;
    }
    MMRecorderBubbleWindow *window =
        [[MMRecorderBubbleWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelStatusBar + 1;
    window.backgroundColor = [UIColor clearColor];
    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor clearColor];
    root.view.userInteractionEnabled = NO;
    window.rootViewController = root;
    CGPoint center = mmBubbleHasSavedCenter ? mmBubbleSavedCenter
                                            : CGPointMake(100, 100);
    // 旋转/换屏后保存中心可能出界,钳制到当前窗口内
    CGRect wb = window.bounds;
    center.x = MAX(22, MIN(center.x, MAX(22, wb.size.width - 22)));
    center.y = MAX(22, MIN(center.y, MAX(22, wb.size.height - 22)));
    MMRecorderBubbleView *bubble = [[MMRecorderBubbleView alloc]
        initWithFrame:CGRectMake(center.x - 22, center.y - 22, 44, 44)];
    [window addSubview:bubble];
    window.bubbleView = bubble;
    mmBubbleWindow = window;
    mmBubbleGeneration++;
    mmBubbleFadingOut = NO;
    window.alpha = 0;
    window.hidden = NO;
    [UIView animateWithDuration:0.4 animations:^{
        window.alpha = 1;
    }];
    // 录屏启动失败时事件已到但 isRecording 为假:5s 后对账拆除残留球
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                   (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       if (mmBubbleWindow) MMRefreshRecorderBubbleOnMain();
                   });
}

static void MMRefreshRecorderBubble(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MMRefreshRecorderBubbleOnMain();
    });
}

static void MMRecorderBubbleEvent(BOOL recording) {
    mmBubbleRecording = recording;
    mmBubbleLastEventTime = CFAbsoluteTimeGetCurrent();
    if (MMIsSpringBoard()) MMRefreshRecorderBubble();
}

static IMP mmOrigRPStart, mmOrigRPStop, mmOrigRPDidStop, mmOrigSetRecording;
static BOOL mmRPStartInstalled, mmRPStopInstalled, mmRPDidStopInstalled;
static BOOL mmSetRecordingInstalled;

// contextID 按寄存器宽度 uintptr_t 透传(整数/指针均原样,不写 id
// 免 ARC 把标量当对象 retain);handler 原样透传不包装。
static void MMRPStart(id self, SEL _cmd, uintptr_t contextID,
                      CGSize windowSize, BOOL microphoneEnabled,
                      BOOL cameraEnabled, id handler) {
    if (mmOrigRPStart)
        ((void (*)(id, SEL, uintptr_t, CGSize, BOOL, BOOL, id))mmOrigRPStart)
            (self, _cmd, contextID, windowSize, microphoneEnabled,
             cameraEnabled, handler);
    MMRecorderBubbleEvent(YES);
}
static void MMRPStop(id self, SEL _cmd, id handler) {
    if (mmOrigRPStop)
        ((void (*)(id, SEL, id))mmOrigRPStop)(self, _cmd, handler);
    MMRecorderBubbleEvent(NO);
}
static void MMRPDidStop(id self, SEL _cmd, id error, id movieURL) {
    if (mmOrigRPDidStop)
        ((void (*)(id, SEL, id, id))mmOrigRPDidStop)
            (self, _cmd, error, movieURL);
    MMRecorderBubbleEvent(NO);
}
// 兜底:setRecording: 无条件先调 orig、BOOL 原样,保证 Tweak.x
// 录屏勿扰 hook(同在调用链)不受影响。
static void MMSetRecording(id self, SEL _cmd, BOOL recording) {
    if (mmOrigSetRecording)
        ((void (*)(id, SEL, BOOL))mmOrigSetRecording)(self, _cmd, recording);
    MMRecorderBubbleEvent(recording);
}

static void MMInstallRecorderBubbleHooks(void) {
    if (!MMIsSpringBoard()) return;
    dlopen("/System/Library/Frameworks/ReplayKit.framework/ReplayKit",
           RTLD_NOW);
    Class daemon = objc_getClass("RPDaemonProxy");
    if (daemon) {
        if (!mmRPStartInstalled)
            mmRPStartInstalled = MMSwizzle(daemon, NSSelectorFromString(
                @"startSystemRecordingWithContextID:windowSize:"
                @"microphoneEnabled:cameraEnabled:withHandler:"),
                (IMP)MMRPStart, &mmOrigRPStart);
        if (!mmRPStopInstalled)
            mmRPStopInstalled = MMSwizzle(daemon, NSSelectorFromString(
                @"stopSystemRecordingWithHandler:"),
                (IMP)MMRPStop, &mmOrigRPStop);
        if (!mmRPDidStopInstalled)
            mmRPDidStopInstalled = MMSwizzle(daemon, NSSelectorFromString(
                @"recordingDidStopWithError:movieURL:"),
                (IMP)MMRPDidStop, &mmOrigRPDidStop);
    }
    if (mmRPStartInstalled && (mmRPStopInstalled || mmRPDidStopInstalled))
        return; // 原版机制齐全,不装兜底
    if (!mmSetRecordingInstalled) {
        Class recorder = objc_getClass("RPScreenRecorder");
        if (recorder)
            mmSetRecordingInstalled = MMSwizzle(recorder,
                @selector(setRecording:), (IMP)MMSetRecording,
                &mmOrigSetRecording);
    }
}

static void MMEnsureRecorderBubble(void) {
    if (!MMIsSpringBoard()) return;
    MMInstallRecorderBubbleHooks(); // 幂等,ctor 重试/prefschanged 补装
    MMRefreshRecorderBubble();
}

#pragma mark - 10. 控制中心静音模块 ccMuteModuleEnabled(SpringBoard)

// 开关即安装/卸载原生静音模块,同原包 enableccmutemodule:
// 开=安装托管 plist(SBIconVisibility=YES),关=卸载(删键,空则删文件,
// 不留显式 NO)。改动需注销后控制中心才重新读模块列表。直接改文件
// 不走 CFPreferences,cfprefsd 缓存不失效,注销也不重启 cfprefsd,
// 改完必须杀 cfprefsd;每进程首次同步强制杀一次,清存量脏缓存。
static void MMKillCfprefsd(void) {
    static const char *candidates[] = {
        "/var/jb/usr/bin/killall", "/usr/bin/killall", NULL};
    for (int i = 0; candidates[i]; i++) {
        if (access(candidates[i], X_OK) != 0) continue;
        char *argv[] = {(char *)candidates[i], "-9", "cfprefsd", NULL};
        pid_t pid = 0;
        if (posix_spawn(&pid, candidates[i], NULL, NULL, argv, NULL) == 0)
            return;
    }
    // jbroot 随机目录兜底
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:bundleDir error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *path = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:@"/usr/bin/killall"];
        if (access(path.UTF8String, X_OK) != 0) continue;
        char *argv[] = {(char *)path.UTF8String, "-9", "cfprefsd", NULL};
        pid_t pid = 0;
        if (posix_spawn(&pid, path.UTF8String, NULL, NULL, argv, NULL) == 0)
            return;
    }
    NSLog(@"[MergedMore] ccMute killall cfprefsd failed: no killall found");
}
static void MMSyncCCMute(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static BOOL forcedRefreshDone;
        NSString *path = @"/var/Managed Preferences/mobile/"
                         @"com.apple.control-center.MuteModule.plist";
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *error = nil;
        BOOL fileExists = [fm fileExistsAtPath:path];
        NSMutableDictionary *dict = [[NSDictionary
            dictionaryWithContentsOfFile:path] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        BOOL want = MMOn(@"ccMuteModuleEnabled");
        id current = dict[@"SBIconVisibility"];
        BOOL installed = [current isKindOfClass:[NSNumber class]] &&
                         [current boolValue];
        BOOL changed = NO;
        if (want && !installed) {
            // 安装:写托管 plist,同原包文件内容
            dict[@"SBIconVisibility"] = @YES;
            NSString *dir = [path stringByDeletingLastPathComponent];
            if (![fm createDirectoryAtPath:dir
                withIntermediateDirectories:YES attributes:nil error:&error])
                NSLog(@"[MergedMore] ccMute mkdir %@ failed: %@", dir, error);
            NSData *data = [NSPropertyListSerialization
                dataWithPropertyList:dict
                              format:NSPropertyListBinaryFormat_v1_0
                             options:0 error:&error];
            if (data && [data writeToFile:path
                                  options:NSDataWritingAtomic error:&error]) {
                chmod(path.UTF8String, 0644); // cfprefsd 须可读,root 预写后 mobile 读不到会不显示
                NSDictionary *readback =
                    [NSDictionary dictionaryWithContentsOfFile:path];
                if ([readback[@"SBIconVisibility"] boolValue])
                    changed = YES;
                else
                    NSLog(@"[MergedMore] ccMute install readback mismatch: %@",
                          readback);
            } else {
                NSLog(@"[MergedMore] ccMute install write %@ failed: %@",
                      path, error);
            }
        } else if (!want && fileExists) {
            // 卸载:删键;无其它键则删整个文件,不留显式 NO
            [dict removeObjectForKey:@"SBIconVisibility"];
            if (dict.count == 0) {
                if ([fm removeItemAtPath:path error:&error])
                    changed = ![fm fileExistsAtPath:path];
                else
                    NSLog(@"[MergedMore] ccMute uninstall rm %@ failed: %@",
                          path, error);
            } else {
                NSData *data = [NSPropertyListSerialization
                    dataWithPropertyList:dict
                                  format:NSPropertyListBinaryFormat_v1_0
                                 options:0 error:&error];
                if (data && [data writeToFile:path
                                      options:NSDataWritingAtomic error:&error]) {
                    chmod(path.UTF8String, 0644);
                    NSDictionary *readback =
                        [NSDictionary dictionaryWithContentsOfFile:path];
                    changed = readback[@"SBIconVisibility"] == nil;
                } else {
                    NSLog(@"[MergedMore] ccMute uninstall write %@ failed: %@",
                          path, error);
                }
            }
        }
        forcedRefreshDone = YES;
        if (changed) MMKillCfprefsd(); // 无变化不杀 cfprefsd
    });
}

// 临时绕过面容模块显隐。根因(CI238 仍在):第三方 CC 模块由
// CCSupport 把 jbroot /Library/ControlCenter/Bundles 加进
// CCSModuleRepository 目录扫描发现,managed plist
// SBIconVisibility 只管原生模块(静音有效、PassBy 无效),且
// CCSupport 配置文件是 ModuleConfiguration_CCSupport.plist
// 而非 ModuleConfiguration.plist。有效路径:关时 hook
// CCSModuleRepository _queue_loadAllModuleMetadata 过滤掉
// com.systembox.passbycc 的 metadata(添加列表不再出现),
// 并从两个 ModuleConfiguration 文件摘除;managed plist 照
// 静音路径同步(开=YES,关=删键/删文件不留显式 NO)。
static IMP mmOrigLoadAllMetadata;
static IMP mmOrigLoadAllMetadataLegacy;
static NSArray *MMFilterPassByMetadata(NSArray *orig) {
    if (MMOnDefaultOff(@"passByCCSEnabled")) return orig;
    if (![orig isKindOfClass:[NSArray class]]) return orig;
    NSMutableArray *filtered = [NSMutableArray array];
    for (id meta in orig) {
        NSString *ident = nil;
        @try {
            SEL sel = NSSelectorFromString(@"moduleIdentifier");
            if ([meta respondsToSelector:sel]) {
                id v = ((id (*)(id, SEL))objc_msgSend)(meta, sel);
                if ([v isKindOfClass:[NSString class]]) ident = v;
            }
        } @catch (NSException *e) {}
        if ([ident isEqualToString:@"com.systembox.passbycc"])
            continue;
        [filtered addObject:meta];
    }
    return filtered;
}
static id MMLoadAllMetadata(id self, SEL _cmd) {
    id orig = mmOrigLoadAllMetadata
        ? ((id (*)(id, SEL))mmOrigLoadAllMetadata)(self, _cmd) : nil;
    return MMFilterPassByMetadata(orig);
}
static id MMLoadAllMetadataLegacy(id self, SEL _cmd) {
    id orig = mmOrigLoadAllMetadataLegacy
        ? ((id (*)(id, SEL))mmOrigLoadAllMetadataLegacy)(self, _cmd)
        : nil;
    return MMFilterPassByMetadata(orig);
}
static BOOL MMRemovePassByFromPlistObject(id obj) {
    BOOL changed = NO;
    if ([obj isKindOfClass:[NSMutableArray class]]) {
        NSMutableArray *arr = obj;
        for (NSInteger i = (NSInteger)arr.count - 1; i >= 0; i--) {
            id item = arr[i];
            if ([item isKindOfClass:[NSString class]] &&
                [item isEqualToString:@"com.systembox.passbycc"]) {
                [arr removeObjectAtIndex:(NSUInteger)i];
                changed = YES;
            } else if ([item isKindOfClass:[NSDictionary class]] &&
                       [item[@"identifier"]
                           isEqualToString:@"com.systembox.passbycc"]) {
                [arr removeObjectAtIndex:(NSUInteger)i];
                changed = YES;
            } else if (MMRemovePassByFromPlistObject(item)) {
                changed = YES;
            }
        }
    } else if ([obj isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *dict = obj;
        if (dict[@"com.systembox.passbycc"]) {
            [dict removeObjectForKey:@"com.systembox.passbycc"];
            changed = YES;
        }
        for (id key in dict.allKeys)
            if (MMRemovePassByFromPlistObject(dict[key]))
                changed = YES;
    }
    return changed;
}
static id MMMutablePlistCopy(id obj) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        for (id key in obj) dict[key] = MMMutablePlistCopy(obj[key]);
        return dict;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *arr = [NSMutableArray array];
        for (id item in obj) [arr addObject:MMMutablePlistCopy(item)];
        return arr;
    }
    return obj;
}
static void MMInstallPassByMetadataFilter(void) {
    Class cls = objc_getClass("CCSModuleRepository");
    if (!cls) return;
    SEL sel = NSSelectorFromString(@"_queue_loadAllModuleMetadata");
    Method m = class_getInstanceMethod(cls, sel);
    if (m) {
        const char *enc = method_getTypeEncoding(m);
        if (enc && enc[0] == '@')
            MMSwizzle(cls, sel, (IMP)MMLoadAllMetadata,
                      &mmOrigLoadAllMetadata);
    }
    SEL legacy = NSSelectorFromString(@"_loadAllModuleMetadata");
    Method lm = class_getInstanceMethod(cls, legacy);
    if (lm) {
        const char *enc = method_getTypeEncoding(lm);
        if (enc && enc[0] == '@')
            MMSwizzle(cls, legacy, (IMP)MMLoadAllMetadataLegacy,
                      &mmOrigLoadAllMetadataLegacy);
    }
}
static void MMSyncPassByCC(void) {
    MMInstallPassByMetadataFilter();
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL want = MMOnDefaultOff(@"passByCCSEnabled");
        NSString *path = @"/var/Managed Preferences/mobile/"
                         @"com.systembox.passbycc.plist";
        NSFileManager *fm = [NSFileManager defaultManager];
        NSMutableDictionary *dict = [[NSDictionary
            dictionaryWithContentsOfFile:path] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        BOOL changed = NO;
        if (want) {
            if (![dict[@"SBIconVisibility"] boolValue]) {
                dict[@"SBIconVisibility"] = @YES;
                [fm createDirectoryAtPath:
                        [path stringByDeletingLastPathComponent]
                    withIntermediateDirectories:YES
                                     attributes:nil error:nil];
                NSData *data = [NSPropertyListSerialization
                    dataWithPropertyList:dict
                                  format:NSPropertyListBinaryFormat_v1_0
                                 options:0 error:nil];
                if (data && [data writeToFile:path
                                      options:NSDataWritingAtomic
                                        error:nil]) {
                    chmod(path.UTF8String, 0644);
                    changed = YES;
                }
            }
        } else if ([fm fileExistsAtPath:path]) {
            // 照静音卸载路径:删键,空则删文件,不留显式 NO
            [dict removeObjectForKey:@"SBIconVisibility"];
            if (dict.count == 0) {
                if ([fm removeItemAtPath:path error:nil])
                    changed = YES;
            } else {
                NSData *data = [NSPropertyListSerialization
                    dataWithPropertyList:dict
                                  format:NSPropertyListBinaryFormat_v1_0
                                 options:0 error:nil];
                if (data && [data writeToFile:path
                                      options:NSDataWritingAtomic
                                        error:nil]) {
                    chmod(path.UTF8String, 0644);
                    changed = YES;
                }
            }
        }
        if (!want) {
            NSMutableArray<NSString *> *cfgs = [NSMutableArray array];
            for (NSString *base in @[
                     @"", @"/var/jb",
                     @"/var/containers/Bundle/Application"]) {
                if ([base hasSuffix:@"Application"]) {
                    for (NSString *entry in [fm
                             contentsOfDirectoryAtPath:base error:nil])
                        if ([entry hasPrefix:@".jbroot-"])
                            [cfgs addObject:[NSString stringWithFormat:
                                @"%@/%@/var/mobile/Library/ControlCenter/",
                                base, entry]];
                } else {
                    [cfgs addObject:[base stringByAppendingString:
                        @"/var/mobile/Library/ControlCenter/"]];
                }
            }
            for (NSString *dir in cfgs) {
                for (NSString *name in @[
                         @"ModuleConfiguration_CCSupport.plist",
                         @"ModuleConfiguration.plist"]) {
                    NSString *cfg = [dir stringByAppendingString:name];
                    NSData *raw = [NSData dataWithContentsOfFile:cfg];
                    if (!raw) continue;
                    id plist = [NSPropertyListSerialization
                        propertyListWithData:raw options:0
                                      format:NULL error:nil];
                    if (!plist) continue;
                    id mutable = MMMutablePlistCopy(plist);
                    if (!MMRemovePassByFromPlistObject(mutable))
                        continue;
                    NSData *data = [NSPropertyListSerialization
                        dataWithPropertyList:mutable
                                      format:NSPropertyListBinaryFormat_v1_0
                                     options:0 error:nil];
                    if (data && [data writeToFile:cfg
                                          options:NSDataWritingAtomic
                                            error:nil]) {
                        chmod(cfg.UTF8String, 0644);
                        changed = YES;
                    }
                }
            }
        }
        if (changed) MMKillCfprefsd();
    });
}

#pragma mark - 11. 后台内存标签 quickAppsKillEnabled(SpringBoard)

static IMP mmOrigSwitcherDidMove, mmOrigSwitcherLayout, mmOrigSwitcherScroll;
static char mmKeyMemoryLabel;
static NSTimeInterval mmMemoryUpdatedAt;
static NSString *MMFormatMemory(uint64_t bytes) {
    double mb = (double)bytes / (1024.0 * 1024.0);
    if (mb < 1024) return [NSString stringWithFormat:@"%.0fMB", mb];
    return [NSString stringWithFormat:@"%.2fGB", mb / 1024.0];
}
static NSString *MMMemoryText(void) {
    uint64_t total = 0;
    size_t size = sizeof(total);
    sysctlbyname("hw.memsize", &total, &size, NULL, 0);
    vm_statistics_data_t stats;
    mach_msg_type_number_t count = HOST_VM_INFO_COUNT;
    uint64_t available = 0;
    if (host_statistics(mach_host_self(), HOST_VM_INFO,
                        (host_info_t)&stats, &count) == KERN_SUCCESS) {
        vm_size_t pageSize = 0;
        host_page_size(mach_host_self(), &pageSize);
        available = (uint64_t)stats.free_count * (uint64_t)pageSize;
    }
    return [NSString stringWithFormat:@"%@ 可用 ｜ %@ 全部",
            MMFormatMemory(available), MMFormatMemory(total)];
}
static void MMEnsureSwitcherViews(UIView *scrollView) {
    UIView *host = scrollView.superview;
    if (!host) return;
    UILabel *label = objc_getAssociatedObject(scrollView, &mmKeyMemoryLabel);
    if (!label && MMOn(@"quickAppsKillEnabled")) {
        label = [[UILabel alloc] init];
        label.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
        label.textColor = [UIColor whiteColor];
        label.textAlignment = NSTextAlignmentCenter;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [host addSubview:label];
        // bottom 距 superview 底 125(原规格 bottom+125 按距底距离理解)
        [NSLayoutConstraint activateConstraints:@[
            [label.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
            [label.bottomAnchor constraintEqualToAnchor:host.bottomAnchor
                                               constant:-125],
        ]];
        objc_setAssociatedObject(scrollView, &mmKeyMemoryLabel, label,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (label) {
        if (label.superview != host) [host addSubview:label];
        label.hidden = !MMOn(@"quickAppsKillEnabled");
        [host bringSubviewToFront:label];
    }
}
static void MMSwitcherDidMoveToWindow(id self, SEL _cmd) {
    if (mmOrigSwitcherDidMove)
        ((void (*)(id, SEL))mmOrigSwitcherDidMove)(self, _cmd);
    MMEnsureSwitcherViews(self);
}
static void MMSwitcherLayout(id self, SEL _cmd) {
    if (mmOrigSwitcherLayout)
        ((void (*)(id, SEL))mmOrigSwitcherLayout)(self, _cmd);
    // layout 内不每帧改层级/bringToFront( relayout 抖动):
    // 仅视图缺失或宿主变化时 ensure,平时只更新显隐/文本
    UILabel *existingLabel = objc_getAssociatedObject(self, &mmKeyMemoryLabel);
    UIView *host = [(UIView *)self superview];
    BOOL needEnsure = (MMOn(@"quickAppsKillEnabled") && !existingLabel) ||
        (existingLabel && existingLabel.superview != host);
    if (needEnsure) MMEnsureSwitcherViews(self);
    else if (existingLabel)
        existingLabel.hidden = !MMOn(@"quickAppsKillEnabled");
    UILabel *label = objc_getAssociatedObject(self, &mmKeyMemoryLabel);
    if (label && !label.hidden) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - mmMemoryUpdatedAt >= 1.0) { // 1s 节流,不重算
            mmMemoryUpdatedAt = now;
            label.text = MMMemoryText();
        }
    }
}
static void MMSwitcherSetScrollEnabled(id self, SEL _cmd, BOOL enabled) {
    if (mmOrigSwitcherScroll)
        ((void (*)(id, SEL, BOOL))mmOrigSwitcherScroll)(self, _cmd, enabled);
    UILabel *label = objc_getAssociatedObject(self, &mmKeyMemoryLabel);
    if (!label) return;
    [UIView animateWithDuration:0.25 animations:^{
        label.alpha = enabled ? 1.0 : 0.0;
    }];
}
static BOOL mmSwitcherInstalled;
static void MMInstallQuickApps(void) {
    if (!mmSwitcherInstalled) {
        Class cls = objc_getClass("SBAppSwitcherScrollView");
        if (cls) {
            BOOL any = MMSwizzle(cls, @selector(didMoveToWindow),
                                 (IMP)MMSwitcherDidMoveToWindow,
                                 &mmOrigSwitcherDidMove);
            any |= MMSwizzle(cls, @selector(layoutSubviews),
                             (IMP)MMSwitcherLayout, &mmOrigSwitcherLayout);
            any |= MMSwizzle(cls, @selector(setScrollEnabled:),
                             (IMP)MMSwitcherSetScrollEnabled,
                             &mmOrigSwitcherScroll);
            if (any) mmSwitcherInstalled = YES;
        }
    }
}

#pragma mark - 分流安装

static void MMInstallAll(void) {
    NSString *bundleID = MMBundleID();
    if (SBXIsGuardedFamily()) return; // 微信/QQ/抖音族整批不装
    if (MMIsSpringBoard()) {
        MMInstallAutoScroll(); // 原版 UIKit filter 含桌面
        MMInstallMoreLines();
        MMInstallLocationOnce();
        MMInstallNetworkAlert();
        MMInstallOLED();
        MMEnsureRecorderBubble();
        MMSyncCCMute();
        MMSyncPassByCC();
        MMInstallQuickApps();
        return;
    }
    MMInstallAutoScroll(); // 原版 UIKit filter 含 appex/设置
    if (!MMIsAppProcess()) return; // 其余功能 appex/守护进程不装
    MMInstallMoreLines(); // 原版 filter 含 UIKit 全进程
    MMInstallOLED();
    if ([bundleID isEqualToString:@"com.apple.Preferences"])
        MMInstallStorage();
    else if ([bundleID isEqualToString:@"com.apple.mobileslideshow"])
        MMInstallAVPiP();
}
__attribute__((constructor)) static void MMInit(void) {
    if ([MMBundleID() isEqualToString:@"com.zhiliaoapp.musically"]) {
        @autoreleasepool { MMCallOptionalInstalls(); }
        return;
    }
    if (SBXIsBlockedFamily()) return; // QQ/抖音族整包不装
    if ([[NSProcessInfo processInfo].processName isEqualToString:@"replayd"]) return;
    if (SBXIsWeChatFamily()) {
        // 微信 ctor 轻量化:只读两单键 gate 装两项,零文件扫描/
        // 零 CFPreferences 同步/零重试/零全量 prefschanged;
        // appex 不装。开关热切换靠轻回调重读两 gate。
        if ([MMBundleID() isEqualToString:@"com.tencent.xin"]) {
            @autoreleasepool {
                MMInstallWeChatOnly();
                CFNotificationCenterAddObserver(
                    CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                    MMWeChatPrefsChanged,
                    CFSTR("com.systembox.prefschanged"), NULL,
                    CFNotificationSuspensionBehaviorDeliverImmediately);
            }
        }
        return;
    }
    @autoreleasepool {
        MMGateInit();
        MMInstallBatch1Ctor(); MMInstallBatch3Ctor();
        MMInstallBatch2Ctor(); MMInstallBatch4Ctor();
        MMInstallAll();
        MMCallOptionalInstalls();
        // 私有类晚加载补装
        for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallAll(); MMCallOptionalInstalls(); });
        }
    }
}
