// 系统军刀并入更多项(机制逆向自用户提供的原包,干净自写):
// 通知多行 / 存储 App 计数 / 定位允许一次 / 无线数据弹窗自动关 /
// OLED 纯黑 / 滚动惯性 / 计算器算式预览 / 相册画中画 / 录屏悬浮球 /
// 控制中心静音模块 / 后台内存标签+一键清理。
// 开关默认开(quickAppsKillButton/Gesture 默认关),hook 内判开关,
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

#pragma mark - 门控(文件直读为准,notify gate 兜底;仿 MergedTen.m)

static void MMInstallAll(void);
static void MMEnsureRecorderBubble(void);
static BOOL MMIsSpringBoard(void);
// autoScroll 热路径缓存:gate reload 时更新,hook 内只读此静态变量,
// 不读文件/notify。默认开,reload 前为 YES。
static BOOL mmAutoScrollOn = YES;

static NSArray<NSString *> *MMDefaultOnKeys(void) {
    return @[@"moreLinesNotificationsEnabled", @"storageAppCountEnabled",
             @"allowLocationOnceEnabled", @"allowNetworkEnabled",
             @"oledDarkModeEnabled", @"autoScrollEnabled",
             @"calcLogEnabled", @"avPhotosPiPEnabled",
             @"recorderBubbleEnabled", @"ccMuteModuleEnabled",
             @"quickAppsKillEnabled"];
}
static NSArray<NSString *> *MMDefaultOffKeys(void) {
    return @[@"quickAppsKillButtonEnabled", @"quickAppsKillGestureEnabled"];
}

// 最近一次 reload 的偏好文件快照(nil=文件读不到,走 notify gate)。
static NSDictionary *mmPrefsDict;
static NSMutableDictionary<NSString *, NSNumber *> *mmGateCache;
static NSLock *mmGateLock;

static BOOL MMComputeGate(NSString *key, BOOL defaultOn) {
    // 调用方须持有 mmGateLock(或在 reload 内)。
    id v = mmPrefsDict ? mmPrefsDict[key] : nil;
    if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])
        return [v boolValue];
    if (mmPrefsDict) return defaultOn; // 文件可读缺键=默认值
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    if (!tokens) tokens = [NSMutableDictionary dictionary];
    int token = tokens[key] ? tokens[key].intValue : -1;
    if (token == -1) {
        NSString *name = [@"com.wkk.systembox.gate." stringByAppendingString:key];
        if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
            token = -1;
        tokens[key] = @(token);
    }
    uint64_t state = 0;
    BOOL got = token != -1 &&
        notify_get_state(token, &state) == NOTIFY_STATUS_OK;
    if (defaultOn) return !(got && state == 1); // state==1 才关
    return got && state == 2;                   // state==2 才开
}

static void MMReloadGates(void) {
    static dispatch_once_t gateOnce;
    dispatch_once(&gateOnce, ^{ mmGateLock = [[NSLock alloc] init]; });
    NSString *plistPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    [paths addObject:[@"/var/jb" stringByAppendingString:plistPath]];
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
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
    [mmGateLock lock];
    mmPrefsDict = dict;
    if (!mmGateCache) mmGateCache = [NSMutableDictionary dictionary];
    [mmGateCache removeAllObjects];
    for (NSString *key in MMDefaultOnKeys())
        mmGateCache[key] = @(MMComputeGate(key, YES));
    for (NSString *key in MMDefaultOffKeys())
        mmGateCache[[@"off:" stringByAppendingString:key]] =
            @(MMComputeGate(key, NO));
    mmAutoScrollOn = MMComputeGate(@"autoScrollEnabled", YES);
    [mmGateLock unlock];
}

static BOOL MMGateLookup(NSString *key, BOOL defaultOn) {
    if (!key.length) return defaultOn;
    if (!mmGateLock) MMReloadGates();
    NSString *cacheKey = defaultOn ? key
                                   : [@"off:" stringByAppendingString:key];
    [mmGateLock lock];
    NSNumber *v = mmGateCache[cacheKey];
    if (!v) { // MergedMore2/3 的未知 key:按当前快照现算并缓存
        v = @(MMComputeGate(key, defaultOn));
        mmGateCache[cacheKey] = v;
    }
    [mmGateLock unlock];
    return v.boolValue;
}
BOOL MMOn(NSString *key) { return MMGateLookup(key, YES); }
BOOL MMOnDefaultOff(NSString *key) { return MMGateLookup(key, NO); }

static void MMCallOptionalInstalls(void) {
    if (MMInstallMore2) MMInstallMore2();
    if (MMInstallMore3) MMInstallMore3();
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
                       MMInstallAll();
                       MMCallOptionalInstalls();
                   });
}
void MMGateInit(void) {
    MMReloadGates();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, MMPrefsChanged, CFSTR("com.wkk.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // 首次初始化后异步补装一次(不在 ctor 里同步碰 UIKit 场景);
        // 本文件 ctor 另有同步 install,各 install 幂等不怕重复。
        dispatch_async(dispatch_get_main_queue(), ^{
            MMInstallAll();
            MMCallOptionalInstalls();
        });
    });
}

#pragma mark - swizzle / 调用小工具

BOOL MMSwizzle(Class cls, SEL sel, IMP imp, IMP *origOut) {
    if (!cls || !sel || !imp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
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
    Ivar ivar = class_getInstanceVariable([obj class], name);
    return ivar ? object_getIvar(obj, ivar) : nil;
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
    if (MMOn(@"moreLinesNotificationsEnabled")) lines = 80;
    ((void (*)(id, SEL, NSUInteger))orig)(self, _cmd, lines);
}
static NSUInteger MMLineGetter(id self, SEL _cmd) {
    if (MMOn(@"moreLinesNotificationsEnabled")) return 80;
    IMP orig = MMOrigFor(mmLineGetters, 4, _cmd);
    return orig ? ((NSUInteger (*)(id, SEL))orig)(self, _cmd) : 0;
}
// 末参 content 仅为兼容可能带参的签名:无参时 x2 垃圾值 orig 不读,
// 带参时原样透传;arm64 下两种情况都安全。
static NSUInteger MMLineVCGetter(id self, SEL _cmd, id content) {
    if (MMOn(@"moreLinesNotificationsEnabled")) return 80;
    IMP orig = MMOrigFor(mmLineVCGetters, 4, _cmd);
    return orig ? ((NSUInteger (*)(id, SEL, id))orig)(self, _cmd, content) : 0;
}
static BOOL mmMoreLinesViewInstalled, mmMoreLinesVCInstalled;
static void MMInstallMoreLines(void) {
    Class viewCls = objc_getClass("NCNotificationShortLookView");
    Class vcCls = objc_getClass("NCNotificationShortLookViewController");
    if (viewCls && !mmMoreLinesViewInstalled) {
        mmMoreLinesViewInstalled = YES;
        for (int i = 0; i < 5; i++)
            MMSwizzle(viewCls, NSSelectorFromString(@(mmLineSetters[i].name)),
                      (IMP)MMLineSetter, &mmLineSetters[i].orig);
        for (int i = 0; i < 4; i++)
            MMSwizzle(viewCls, NSSelectorFromString(@(mmLineGetters[i].name)),
                      (IMP)MMLineGetter, &mmLineGetters[i].orig);
    }
    if (vcCls && !mmMoreLinesVCInstalled) {
        mmMoreLinesVCInstalled = YES;
        for (int i = 0; i < 4; i++)
            MMSwizzle(vcCls, NSSelectorFromString(@(mmLineVCGetters[i].name)),
                      (IMP)MMLineVCGetter, &mmLineVCGetters[i].orig);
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
    if (mmOrigPresent)
        ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))mmOrigPresent)
            (self, _cmd, vc, animated, completion);
    if (!MMOn(@"allowLocationOnceEnabled")) return;
    if (![vc isKindOfClass:[UIAlertController class]]) return;
    UIAlertController *alert = (UIAlertController *)vc;
    UIAlertAction *allowOnce = nil;
    BOOL hasOther = NO;
    for (UIAlertAction *action in alert.actions) {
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
    if (!allowOnce || !hasOther) return;
    __weak UIAlertController *weakAlert = alert;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                   (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIAlertController *strongAlert = weakAlert;
        SEL sel = NSSelectorFromString(@"_dismissWithAction:");
        // 用户已手动选择(正在消失/已不在呈现链)就不覆盖其选择
        if (!strongAlert || strongAlert.isBeingDismissed ||
            !strongAlert.presentingViewController ||
            ![strongAlert respondsToSelector:sel]) return;
        @try {
            ((void (*)(id, SEL, UIAlertAction *))objc_msgSend)
                (strongAlert, sel, allowOnce);
        } @catch (__unused NSException *e) {}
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
    if (mmOrigAlertWillAppear)
        ((void (*)(id, SEL, BOOL))mmOrigAlertWillAppear)(self, _cmd, animated);
    if (!MMOn(@"allowNetworkEnabled") || !MMIsNetworkAlert(self, NULL)) return;
    // 确认能关掉才隐藏:关不掉还隐藏=隐形模态永久挡桌面,必须 fail-open
    if (![self respondsToSelector:
            NSSelectorFromString(@"_dismissAnimated:triggeringAction:")])
        return;
    SEL sel = NSSelectorFromString(@"_setHidden:");
    if ([self respondsToSelector:sel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(self, sel, YES);
}
static void MMAlertDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mmOrigAlertDidAppear)
        ((void (*)(id, SEL, BOOL))mmOrigAlertDidAppear)(self, _cmd, animated);
    UIAlertAction *first = nil;
    if (!MMOn(@"allowNetworkEnabled") || !MMIsNetworkAlert(self, &first))
        return;
    SEL sel = NSSelectorFromString(@"_dismissAnimated:triggeringAction:");
    if (![self respondsToSelector:sel]) {
        SEL unhide = NSSelectorFromString(@"_setHidden:");
        if ([self respondsToSelector:unhide])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, unhide, NO);
        return;
    }
    @try {
        // animated 按 BOOL 传 NO(objc_msgSend 强类型);原包 performSelector
        // 传 @NO 实际是指针非空=YES,此处选无动画,待真机验证。
        ((void (*)(id, SEL, BOOL, UIAlertAction *))objc_msgSend)
            (self, sel, NO, first);
    } @catch (__unused NSException *e) {}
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

#pragma mark - 6. 滚动惯性 autoScrollEnabled(仅第三方/系统 App,不含设置与桌面)

// 原版机制是滑一下持续滚动,但无边界处理会把有限列表(设置扩展页)
// 冲过底部定格空白。修复:不装进 SpringBoard(桌面/文件夹分页)与
// Preferences(设置列表);分页/缩放 scrollView 跳过;到顶/底恢复原
// 减速率停住;只写 Y 轴;关开关/拖拽开始恢复原值,不留毒。
static IMP mmOrigSmoothScroll, mmOrigWillBeginDragging;
static Ivar mmVelocityIvar, mmDecelerationIvar;
static char mmKeyOrigDeceleration;
static double *MMDecelerationPtr(id self) {
    if (!mmDecelerationIvar) return NULL;
    return (double *)((char *)(__bridge void *)self +
                      ivar_getOffset(mmDecelerationIvar));
}
static void MMRestoreDeceleration(id self) {
    double *deceleration = MMDecelerationPtr(self);
    NSNumber *orig = objc_getAssociatedObject(self,
                                              &mmKeyOrigDeceleration);
    if (deceleration && [orig isKindOfClass:[NSNumber class]])
        deceleration[1] = orig.doubleValue;
}
static BOOL MMAutoScrollEligible(UIScrollView *scrollView) {
    if (![scrollView isKindOfClass:[UIScrollView class]]) return NO;
    if (scrollView.pagingEnabled) return NO; // 桌面/文件夹/相册分页不碰
    if (scrollView.zoomScale != 1.0) return NO;
    if (scrollView.contentSize.height <=
        scrollView.bounds.size.height + 1.0) return NO; // 内容不满屏不滚
    return YES;
}
static void MMSmoothScroll(id self, SEL _cmd, double updateTime) {
    if (mmOrigSmoothScroll)
        ((void (*)(id, SEL, double))mmOrigSmoothScroll)(self, _cmd, updateTime);
    if (!mmVelocityIvar || !mmDecelerationIvar) return;
    UIScrollView *scrollView = self;
    if (!mmAutoScrollOn || !MMAutoScrollEligible(scrollView)) {
        MMRestoreDeceleration(self); // 关开关/不适用:恢复原减速率解毒
        return;
    }
    double *velocity = (double *)((char *)(__bridge void *)self +
                                  ivar_getOffset(mmVelocityIvar));
    double *deceleration = MMDecelerationPtr(self);
    if (!velocity || !deceleration) return;
    // 到顶/底立即恢复原减速率,让系统回弹定格,不冲进空白区
    CGFloat top = -scrollView.adjustedContentInset.top;
    CGFloat bottom = scrollView.contentSize.height -
        scrollView.bounds.size.height +
        scrollView.adjustedContentInset.bottom;
    CGFloat y = scrollView.contentOffset.y;
    if (y <= top + 0.5 || y >= bottom - 0.5) {
        MMRestoreDeceleration(self);
        return;
    }
    double v = fabs(*velocity);
    if (v >= 0.1 && v < 1.0) {
        if (!objc_getAssociatedObject(self, &mmKeyOrigDeceleration))
            objc_setAssociatedObject(self, &mmKeyOrigDeceleration,
                @(deceleration[1]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        float factor = (float)(0.99999940395 + v * 5.364e-07);
        deceleration[1] = factor; // 只写 Y,横轴不动
    }
}
static void MMWillBeginDragging(id self, SEL _cmd) {
    if (mmOrigWillBeginDragging)
        ((void (*)(id, SEL))mmOrigWillBeginDragging)(self, _cmd);
    // 拖拽开始先恢复原减速率(点按停滚/关开关后不留 ≈1 的毒),
    // 开且适用时才写原版的拖拽减速率,且只写 Y。
    MMRestoreDeceleration(self);
    if (!mmAutoScrollOn || !MMAutoScrollEligible(self)) return;
    double *deceleration = MMDecelerationPtr(self);
    if (!deceleration) return;
    if (!objc_getAssociatedObject(self, &mmKeyOrigDeceleration))
        objc_setAssociatedObject(self, &mmKeyOrigDeceleration,
            @(deceleration[1]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    deceleration[1] = 0.99609375;
}
static BOOL mmAutoScrollInstalled;
static void MMInstallAutoScroll(void) {
    if (mmAutoScrollInstalled) return;
    // 设置列表与桌面分页不装:扩展页空白与文件夹翻页手感的根源
    NSString *bundleID = MMBundleID();
    if (MMIsSpringBoard() ||
        [bundleID isEqualToString:@"com.apple.Preferences"]) return;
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

#pragma mark - 7. 计算器算式预览 calcLogEnabled(com.apple.calculator)

static IMP mmOrigCalcButton, mmOrigCalcViewDidLoad;
static NSString *mmCalcPreviewText = @"";
static BOOL mmCalcOperatorFlag;
static NSInteger mmCalcLastKey = -1;
static __weak UILabel *mmCalcPreviewLabel;
static __weak UIView *mmCalcMainLabelView;
static NSString *MMCalcDisplayText(void) {
    UIView *main = mmCalcMainLabelView;
    if ([main isKindOfClass:[UILabel class]])
        return ((UILabel *)main).text ?: @"";
    @try {
        id text = [main valueForKey:@"text"];
        if ([text isKindOfClass:[NSString class]]) return text;
    } @catch (__unused NSException *e) {}
    return @"";
}
static void MMCalcRefreshLabel(void) {
    UILabel *label = mmCalcPreviewLabel;
    if (!label) return;
    label.hidden = !MMOn(@"calcLogEnabled");
    label.text = mmCalcPreviewText;
}
static void MMCalcViewDidLoad(id self, SEL _cmd) {
    if (mmOrigCalcViewDidLoad)
        ((void (*)(id, SEL))mmOrigCalcViewDidLoad)(self, _cmd);
    UIView *view = MMCall(self, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return;
    if (mmCalcPreviewLabel && mmCalcPreviewLabel.superview == view) {
        MMCalcRefreshLabel();
        return;
    }
    UIView *mainLabel = view.subviews.firstObject;
    if (!mainLabel) return;
    mmCalcMainLabelView = mainLabel;
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont systemFontOfSize:18];
    label.textAlignment = NSTextAlignmentRight;
    label.numberOfLines = 7;
    label.textColor = [UIColor labelColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.bottomAnchor constraintEqualToAnchor:mainLabel.topAnchor
                                           constant:-2],
        [label.leadingAnchor constraintEqualToAnchor:view.leadingAnchor
                                            constant:20],
        [label.trailingAnchor constraintEqualToAnchor:view.trailingAnchor
                                             constant:-20],
    ]];
    mmCalcPreviewLabel = label;
    MMCalcRefreshLabel();
}
static void MMCalcButton(id self, SEL _cmd, NSInteger key) {
    if (!MMOn(@"calcLogEnabled")) {
        mmCalcPreviewText = @"";
        mmCalcOperatorFlag = NO;
        mmCalcLastKey = -1;
        MMCalcRefreshLabel(); // 隐藏预览
        if (mmOrigCalcButton)
            ((void (*)(id, SEL, NSInteger))mmOrigCalcButton)(self, _cmd, key);
        return;
    }
    if (mmCalcLastKey == 9) { // 上一键等号:先清预览再处理本键
        mmCalcPreviewText = @"";
        mmCalcOperatorFlag = NO;
    }
    static NSDictionary<NSNumber *, NSString *> *operators;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        operators = @{@4: @"%", @5: @"÷", @6: @"×", @7: @"−", @8: @"+"};
    });
    NSString *op = operators[@(key)];
    if (key == 51 || key == 1) { // 清除键
        mmCalcPreviewText = @"";
        mmCalcOperatorFlag = NO;
        MMCalcRefreshLabel();
        if (mmOrigCalcButton)
            ((void (*)(id, SEL, NSInteger))mmOrigCalcButton)(self, _cmd, key);
    } else if (key == 9) { // 等号
        NSString *display = MMCalcDisplayText();
        mmCalcPreviewText = mmCalcPreviewText.length
            ? [NSString stringWithFormat:@"%@ %@ =", mmCalcPreviewText, display]
            : [NSString stringWithFormat:@"%@ =", display];
        MMCalcRefreshLabel();
        if (mmOrigCalcButton)
            ((void (*)(id, SEL, NSInteger))mmOrigCalcButton)(self, _cmd, key);
        NSString *result = MMCalcDisplayText();
        if (result.length)
            mmCalcPreviewText =
                [NSString stringWithFormat:@"%@ %@", mmCalcPreviewText, result];
        mmCalcOperatorFlag = NO;
        MMCalcRefreshLabel();
    } else if (op) { // 运算符 4..8
        if (mmCalcOperatorFlag && mmCalcPreviewText.length) {
            // 连续运算符:删末字符(旧运算符)再追加新运算符
            mmCalcPreviewText = [[mmCalcPreviewText
                substringToIndex:mmCalcPreviewText.length - 1]
                stringByAppendingString:op];
        } else {
            NSString *display = MMCalcDisplayText();
            mmCalcPreviewText = mmCalcPreviewText.length
                ? [NSString stringWithFormat:@"%@ %@ %@",
                   mmCalcPreviewText, display, op]
                : [NSString stringWithFormat:@"%@ %@", display, op];
        }
        mmCalcOperatorFlag = YES;
        MMCalcRefreshLabel();
        if (mmOrigCalcButton)
            ((void (*)(id, SEL, NSInteger))mmOrigCalcButton)(self, _cmd, key);
    } else {
        if ((key >= 0 && key <= 3) || key > 8)
            mmCalcOperatorFlag = NO;
        MMCalcRefreshLabel();
        if (mmOrigCalcButton)
            ((void (*)(id, SEL, NSInteger))mmOrigCalcButton)(self, _cmd, key);
    }
    mmCalcLastKey = key;
}
static BOOL mmCalcModelInstalled, mmCalcVCInstalled;
static void MMInstallCalc(void) {
    if (!mmCalcModelInstalled) {
        Class cls = NSClassFromString(@"Calculator.CalculatorModel");
        if (cls && MMSwizzle(cls, NSSelectorFromString(@"buttonPressed:"),
                             (IMP)MMCalcButton, &mmOrigCalcButton))
            mmCalcModelInstalled = YES;
    }
    if (!mmCalcVCInstalled) {
        Class cls = NSClassFromString(@"Calculator.DisplayViewController");
        if (cls && MMSwizzle(cls, @selector(viewDidLoad),
                             (IMP)MMCalcViewDidLoad, &mmOrigCalcViewDidLoad))
            mmCalcVCInstalled = YES;
    }
    MMCalcRefreshLabel(); // prefschanged 后同步显隐
}

#pragma mark - 8. 相册画中画 avPhotosPiPEnabled(com.apple.mobileslideshow)

static IMP mmOrigSetToolbarItems, mmOrigPiPSupported;
static __weak id mmBarsController; // PUOneUpBarsController 弱引用
static char mmKeyPlayerVC;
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
                    return [item isKindOfClass:[UIBarButtonItem class]] &&
                        ((UIBarButtonItem *)item).target == self &&
                        ((UIBarButtonItem *)item).action ==
                            @selector(mm_playInAVPlayer);
                }]];
            result = mutable;
        } else if (MMOn(@"avPhotosPiPEnabled") && showing && !alreadyHasPiP) {
            NSMutableArray *mutable = [items mutableCopy];
            UIBarButtonItem *pipItem = [[UIBarButtonItem alloc]
                initWithImage:[UIImage systemImageNamed:@"pip"]
                        style:UIBarButtonItemStylePlain
                       target:self
                       action:@selector(mm_playInAVPlayer)];
            [mutable addObject:pipItem];
            result = mutable;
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

// 同步托管偏好文件;改动需注销(respring)后控制中心才重新读模块列表。
static void MMSyncCCMute(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *path = @"/var/Managed Preferences/mobile/"
                         @"com.apple.control-center.MuteModule.plist";
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *error = nil;
        NSMutableDictionary *dict = [[NSDictionary
            dictionaryWithContentsOfFile:path] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        if (MMOn(@"ccMuteModuleEnabled")) {
            if ([dict[@"SBIconVisibility"] boolValue]) return;
            dict[@"SBIconVisibility"] = @YES; // 合并写,不覆盖他人键
            [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent]
          withIntermediateDirectories:YES attributes:nil error:nil];
            NSData *data = [NSPropertyListSerialization
                dataWithPropertyList:dict
                              format:NSPropertyListBinaryFormat_v1_0
                             options:0 error:&error];
            if (!data || ![data writeToFile:path options:NSDataWritingAtomic
                                       error:&error])
                NSLog(@"[MergedMore] ccMute write failed: %@", error);
        } else if ([fm fileExistsAtPath:path] && dict[@"SBIconVisibility"]) {
            // 只删自己写的键;文件空了才删文件,不动他人托管偏好
            [dict removeObjectForKey:@"SBIconVisibility"];
            if (!dict.count) {
                if (![fm removeItemAtPath:path error:&error])
                    NSLog(@"[MergedMore] ccMute remove failed: %@", error);
            } else {
                NSData *data = [NSPropertyListSerialization
                    dataWithPropertyList:dict
                                  format:NSPropertyListBinaryFormat_v1_0
                                 options:0 error:&error];
                if (data) [data writeToFile:path options:NSDataWritingAtomic
                                       error:nil];
            }
        }
    });
}

#pragma mark - 11. 后台内存标签/一键清理 quickAppsKill*(SpringBoard)

static IMP mmOrigSwitcherDidMove, mmOrigSwitcherLayout, mmOrigSwitcherScroll;
static IMP mmOrigSnapshotTransform;
static char mmKeyMemoryLabel, mmKeyClearButton;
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
// 清后台:枚举 recentAppLayouts 逐个删,排除正在播放与微信。
// (原包按钮缺失 kill-all 实现,此处补上。)
static void MMKillAllApps(void) {
    @try {
        id switcher = nil;
        for (NSString *className in @[@"SBMainSwitcherControllerCoordinator",
                                      @"SBMainSwitcherViewController"]) {
            Class cls = objc_getClass(className.UTF8String);
            if (!cls) continue;
            for (NSString *accessor in @[@"sharedInstance",
                                         @"sharedSwitcherController",
                                         @"sharedViewController"]) {
                switcher = MMCall(cls, NSSelectorFromString(accessor));
                if (switcher) break;
            }
            if (switcher) break;
        }
        if (!switcher) return;
        id layouts = MMCall(switcher, NSSelectorFromString(@"recentAppLayouts"));
        if (![layouts isKindOfClass:[NSArray class]]) {
            id vc = nil;
            @try { vc = [switcher valueForKey:@"mainSwitcherViewController"]; }
            @catch (__unused NSException *e) {}
            layouts = MMCall(vc, NSSelectorFromString(@"recentAppLayouts"));
            if ([layouts isKindOfClass:[NSArray class]]) switcher = vc;
        }
        if (![layouts isKindOfClass:[NSArray class]]) return;
        NSString *nowPlayingID = nil;
        Class mediaCls = objc_getClass("SBMediaController");
        id media = mediaCls ? MMCall(mediaCls, @selector(sharedInstance)) : nil;
        id nowPlaying = MMCall(media, NSSelectorFromString(@"nowPlayingApplication"));
        @try {
            id bid = [nowPlaying valueForKey:@"bundleIdentifier"];
            if ([bid isKindOfClass:[NSString class]]) nowPlayingID = bid;
        } @catch (__unused NSException *e) {}
        NSMutableSet<NSString *> *bundleIDs = [NSMutableSet set];
        for (id layout in (NSArray *)layouts) {
            NSString *bid = nil;
            @try {
                id value = [layout valueForKey:@"bundleIdentifier"];
                if ([value isKindOfClass:[NSString class]]) bid = value;
                if (!bid) {
                    id items = [layout valueForKey:@"items"];
                    id first = [items isKindOfClass:[NSArray class]]
                        ? [(NSArray *)items firstObject] : nil;
                    value = [first valueForKey:@"bundleIdentifier"];
                    if ([value isKindOfClass:[NSString class]]) bid = value;
                }
            } @catch (__unused NSException *e) {}
            if (bid.length) [bundleIDs addObject:bid];
        }
        SEL deleteSel =
            NSSelectorFromString(@"_deleteAppLayoutsMatchingBundleIdentifier:");
        if (![switcher respondsToSelector:deleteSel]) return;
        for (NSString *bid in bundleIDs) {
            if ([bid isEqualToString:@"com.tencent.xin"]) continue;
            if (nowPlayingID && [bid isEqualToString:nowPlayingID]) continue;
            ((void (*)(id, SEL, NSString *))objc_msgSend)
                (switcher, deleteSel, bid);
        }
    } @catch (NSException *e) {
        NSLog(@"[MergedMore] killAll failed: %@", e);
    }
}
static void MMQuickAppsClearTapped(id self, SEL _cmd) {
    MMKillAllApps();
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
    UIButton *button = objc_getAssociatedObject(scrollView, &mmKeyClearButton);
    if (!button && MMOnDefaultOff(@"quickAppsKillButtonEnabled")) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        button.clipsToBounds = YES;
        button.layer.cornerRadius = 12;
        UIVisualEffectView *blur = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect
                effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
        blur.userInteractionEnabled = NO;
        blur.translatesAutoresizingMaskIntoConstraints = NO;
        [button insertSubview:blur atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [blur.leadingAnchor constraintEqualToAnchor:button.leadingAnchor],
            [blur.trailingAnchor constraintEqualToAnchor:button.trailingAnchor],
            [blur.topAnchor constraintEqualToAnchor:button.topAnchor],
            [blur.bottomAnchor constraintEqualToAnchor:button.bottomAnchor],
        ]];
        UIButtonConfiguration *config =
            [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"trash.slash"];
        config.title = @"CLEAR";
        config.imagePlacement = NSDirectionalRectEdgeTop;
        config.imagePadding = 2;
        config.baseForegroundColor = [UIColor whiteColor];
        config.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *
              (NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *mutable = [attrs mutableCopy];
                mutable[NSFontAttributeName] =
                    [UIFont systemFontOfSize:8 weight:UIFontWeightMedium];
                return mutable;
            };
        button.configuration = config;
        [button addTarget:scrollView
                   action:@selector(mm_quickAppsClearTapped)
         forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:button];
        [NSLayoutConstraint activateConstraints:@[
            [button.widthAnchor constraintEqualToConstant:35],
            [button.heightAnchor constraintEqualToConstant:45],
            [button.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
            [button.bottomAnchor constraintEqualToAnchor:host.bottomAnchor
                                                constant:-16],
        ]];
        objc_setAssociatedObject(scrollView, &mmKeyClearButton, button,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (button) {
        if (button.superview != host) [host addSubview:button];
        button.hidden = !MMOnDefaultOff(@"quickAppsKillButtonEnabled");
        [host bringSubviewToFront:button];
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
    UIButton *existingButton = objc_getAssociatedObject(self, &mmKeyClearButton);
    UIView *host = [(UIView *)self superview];
    BOOL needEnsure = (MMOn(@"quickAppsKillEnabled") && !existingLabel) ||
        (MMOnDefaultOff(@"quickAppsKillButtonEnabled") && !existingButton) ||
        (existingLabel && existingLabel.superview != host) ||
        (existingButton && existingButton.superview != host);
    if (needEnsure) MMEnsureSwitcherViews(self);
    else {
        if (existingLabel)
            existingLabel.hidden = !MMOn(@"quickAppsKillEnabled");
        if (existingButton)
            existingButton.hidden =
                !MMOnDefaultOff(@"quickAppsKillButtonEnabled");
    }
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
    UIButton *button = objc_getAssociatedObject(self, &mmKeyClearButton);
    if (!label && !button) return;
    [UIView animateWithDuration:0.25 animations:^{
        label.alpha = enabled ? 1.0 : 0.0;
        button.alpha = enabled ? 1.0 : 0.0;
    }];
}
static void MMSnapshotTransform(id self, SEL _cmd) {
    if (mmOrigSnapshotTransform)
        ((void (*)(id, SEL))mmOrigSnapshotTransform)(self, _cmd);
    if (!MMOnDefaultOff(@"quickAppsKillGestureEnabled")) return;
    SEL sel = NSSelectorFromString(@"killingProgress");
    if (![self respondsToSelector:sel]) return;
    double progress = ((double (*)(id, SEL))objc_msgSend)(self, sel);
    if (progress > -0.1) return;
    static NSTimeInterval lastTriggeredAt;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastTriggeredAt < 1.5) return; // 防重复触发冷却
    lastTriggeredAt = now;
    // AudioServicesPlaySystemSound 经 dlsym 取,不硬链 AudioToolbox。
    static void (*playSound)(uint32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen(
            "/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox",
            RTLD_NOW);
        if (handle)
            playSound = (void (*)(uint32_t))dlsym(
                handle, "AudioServicesPlaySystemSound");
    });
    if (playSound) playSound(1520);
    MMKillAllApps();
}
static BOOL mmSwitcherInstalled, mmSnapshotInstalled;
static void MMInstallQuickApps(void) {
    if (!mmSwitcherInstalled) {
        Class cls = objc_getClass("SBAppSwitcherScrollView");
        if (cls) {
            MMAddMethod(cls, @selector(mm_quickAppsClearTapped),
                        (IMP)MMQuickAppsClearTapped, "v@:");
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
    if (!mmSnapshotInstalled) {
        Class cls = objc_getClass("SBReusableSnapshotItemContainer");
        if (cls && MMSwizzle(cls, NSSelectorFromString(
                                 @"_updateTransformForCurrentHighlight"),
                             (IMP)MMSnapshotTransform,
                             &mmOrigSnapshotTransform))
            mmSnapshotInstalled = YES;
    }
}

#pragma mark - 分流安装

static void MMInstallAll(void) {
    NSString *bundleID = MMBundleID();
    if (MMIsSpringBoard()) {
        MMInstallMoreLines();
        MMInstallLocationOnce();
        MMInstallNetworkAlert();
        MMInstallOLED();
        MMEnsureRecorderBubble();
        MMSyncCCMute();
        MMInstallQuickApps();
        return;
    }
    if (!MMIsAppProcess()) return; // appex/守护进程不装本文件功能
    MMInstallOLED();
    MMInstallAutoScroll();
    if ([bundleID isEqualToString:@"com.apple.Preferences"])
        MMInstallStorage();
    else if ([bundleID isEqualToString:@"com.apple.calculator"])
        MMInstallCalc();
    else if ([bundleID isEqualToString:@"com.apple.mobileslideshow"])
        MMInstallAVPiP();
}
__attribute__((constructor)) static void MMInit(void) {
    @autoreleasepool {
        if (!MMIsSpringBoard() && !MMIsAppProcess()) return;
        MMGateInit();
        MMInstallAll();
        MMCallOptionalInstalls();
        // 私有类晚加载补装
        for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallAll(); });
        }
    }
}
