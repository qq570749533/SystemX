// InternalStorageSettings_CN — 系统军刀「内部存储设置」(已并入主 dylib)。
//
// ctor 只在 com.apple.Preferences 运行,fishhook 把
// STStorageIsInternalInstall 固定返回真,显示隐藏的内部存储/调试
// 详情,并对存储调试页做定向汉化(白名单三类,其余面板原样)。
// 主 dylib 已消除私有类直接引用(改 objc_getClass 动态查找)、
// 非 UIKit 框架全弱链,Preferences 里可正常 dlopen;CI 断言
// 主 dylib 出现私有类引用即失败,防回归。
//
// 开关门控:读单键 notify gate com.systembox.gate.internalStorageEnabled
// (2=开、1=关,由 SpringBoard 与设置页发布,缺键按 UI 默认关发 1);
// 调用时限频重读,gate 读不到时回退偏好文件/域,仍读不到按默认关。
// 关开关后 fishhook 返回零售原值、汉化钩子全部放行原样,
// 重开设置即恢复原样。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <fishhook/fishhook.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <time.h>

#pragma mark - 开关门控

static BOOL ISCEnabledCache = NO;
static double ISCLastGateCheck = -1;
static int ISCGateToken = -1;

static double ISCNow(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static BOOL ISCBoolFromValue(id value, BOOL *found) {
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSString class]]) {
        if (found) *found = YES;
        return [value boolValue];
    }
    if (found) *found = NO;
    return NO;
}

// gate 读不到时的回退:偏好文件优先(与设置页同一份 jbroot plist,
// 经自身 dylib 路径推导 jbroot),文件不可读才读 CFPreferences 域,
// 都读不到按 UI 默认关。
static BOOL ISCPrefsEnabled(void) {
    NSString *relative =
        @"/var/mobile/Library/Preferences/com.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)ISCPrefsEnabled, &info) && info.dli_fname) {
        NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                range:NSMakeRange(marker.location + 1,
                                  imagePath.length - marker.location - 1)];
            if (slash.location != NSNotFound)
                [paths addObject:[[imagePath substringToIndex:slash.location]
                    stringByAppendingString:relative]];
        }
    }
    [paths addObject:[@"/var/jb" stringByAppendingString:relative]];
    [paths addObject:relative];
    for (NSString *path in paths) {
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
        if (![dict isKindOfClass:[NSDictionary class]]) continue;
        // 文件可读即权威:缺键就是 UI 默认关,不让域里残留旧值复活
        BOOL found = NO;
        BOOL on = ISCBoolFromValue(dict[@"internalStorageEnabled"], &found);
        return found ? on : NO;
    }
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        CFSTR("internalStorageEnabled"), CFSTR("com.systembox"));
    BOOL found = NO;
    BOOL on = ISCBoolFromValue((__bridge id)value, &found);
    if (value) CFRelease(value);
    return found ? on : NO;
}

// 调用时限频(0.5s)重读 gate:开关后重开设置必生效,
// 不依赖 ctor 时读到的旧值;prefschanged 时强制刷新。
static BOOL ISCEnabled(BOOL force) {
    double now = ISCNow();
    if (!force && ISCLastGateCheck >= 0 && now - ISCLastGateCheck < 0.5)
        return ISCEnabledCache;
    ISCLastGateCheck = now;
    if (ISCGateToken == -1 &&
        notify_register_check(
            "com.systembox.gate.internalStorageEnabled",
            &ISCGateToken) != NOTIFY_STATUS_OK)
        ISCGateToken = -1;
    uint64_t state = 0;
    if (ISCGateToken != -1 &&
        notify_get_state(ISCGateToken, &state) == NOTIFY_STATUS_OK &&
        (state == 1 || state == 2)) {
        ISCEnabledCache = (state == 2);
    } else {
        ISCEnabledCache = ISCPrefsEnabled();
    }
    return ISCEnabledCache;
}

static void ISCPrefsChanged(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object,
                            CFDictionaryRef userInfo) {
    ISCEnabled(YES);
    // 发布端竞态兜底:稍后补读一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ ISCEnabled(YES); });
}

#pragma mark - fishhook:内部安装判定

static BOOL (*ISCOrigIsInternalInstall)(void);
static BOOL ISCIsInternalInstall(void) {
    if (ISCEnabled(NO)) return YES;
    // 显式关返回零售原值(恒 NO);不调用 fishhook 回填的 orig 指针,
    // arm64e 下该指针未经签名认证,直调有 PAC 崩溃风险。
    return NO;
}

#pragma mark - 存储页判定(白名单三类,按名解析)

static NSArray<NSString *> *ISCTargetClassNames(void) {
    return @[@"STStorageController",
             @"STStorageOtherDetailController",
             @"STStorageSystemDetailController"];
}

static BOOL ISCTargetLoaded(void) {
    static BOOL loaded = NO;
    if (loaded) return YES;
    for (NSString *name in ISCTargetClassNames())
        if (NSClassFromString(name)) { loaded = YES; return YES; }
    return NO;
}

static BOOL ISCIsTargetVC(id vc) {
    if (!vc) return NO;
    NSString *cls = NSStringFromClass([vc class]);
    for (NSString *name in ISCTargetClassNames())
        if ([cls isEqualToString:name]) return YES;
    return NO;
}

static BOOL ISCVCChainContainsTarget(id vc) {
    @try {
        NSMutableSet *seen = [NSMutableSet set];
        while ([vc isKindOfClass:[UIViewController class]] &&
               ![seen containsObject:vc]) {
            [seen addObject:vc];
            if (ISCIsTargetVC(vc)) return YES;
            vc = [(UIViewController *)vc parentViewController];
        }
    } @catch (__unused NSException *e) {}
    return NO;
}

static id ISCSend(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

// 存储页在导航栈里:presented/子控制器/导航栈/栈顶/可见控制器全收集,
// 只查 child/presented 会漏判。
static void ISCCollectVCs(id vc, NSMutableSet *out, int depth) {
    if (![vc isKindOfClass:[UIViewController class]] || depth > 12) return;
    if ([out containsObject:vc]) return;
    [out addObject:vc];
    @try {
        id presented = [(UIViewController *)vc presentedViewController];
        if (presented) ISCCollectVCs(presented, out, depth + 1);
        for (id child in [(UIViewController *)vc childViewControllers])
            ISCCollectVCs(child, out, depth + 1);
        for (NSString *name in @[@"viewControllers", @"topViewController",
                                 @"visibleViewController"]) {
            id value = ISCSend(vc, NSSelectorFromString(name));
            if ([value isKindOfClass:[NSArray class]])
                for (id child in value) ISCCollectVCs(child, out, depth + 1);
            else if (value)
                ISCCollectVCs(value, out, depth + 1);
        }
    } @catch (__unused NSException *e) {}
}

static BOOL ISCTargetVisibleNow(void) {
    if (!ISCEnabled(NO) || !ISCTargetLoaded()) return NO;
    static BOOL cached = NO;
    static double cachedAt = -1;
    double now = ISCNow();
    if (cachedAt >= 0 && now - cachedAt < 0.15) return cached;
    cachedAt = now;
    cached = NO;
    @try {
        UIWindow *window = nil;
        for (UIWindow *w in [[UIApplication sharedApplication] windows])
            if (w.isKeyWindow) { window = w; break; }
        if (!window) window = [[UIApplication sharedApplication] keyWindow];
        if (!window) return NO;
        NSMutableSet *set = [NSMutableSet set];
        ISCCollectVCs([window rootViewController], set, 0);
        for (id vc in set)
            if (ISCIsTargetVC(vc)) { cached = YES; break; }
    } @catch (__unused NSException *e) {}
    return cached;
}

static BOOL ISCOnTargetPage(id view) {
    if (!ISCEnabled(NO) || !ISCTargetLoaded()) return NO;
    static BOOL cached = NO;
    static double cachedAt = -1;
    double now = ISCNow();
    if (cachedAt >= 0 && now - cachedAt < 0.15) return cached;
    cachedAt = now;
    cached = NO;
    @try {
        id responder = view;
        while ([responder isKindOfClass:[UIResponder class]]) {
            if ([responder isKindOfClass:[UIViewController class]]) {
                cached = ISCVCChainContainsTarget(responder);
                break;
            }
            responder = [(UIResponder *)responder nextResponder];
        }
    } @catch (__unused NSException *e) {}
    if (!cached) cached = ISCTargetVisibleNow();
    return cached;
}

#pragma mark - 定向汉化

static NSString *ISCZh(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || !s.length) return s;
    NSString *t = [s stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL hasBody = [t hasPrefix:@"This will generate a radar"];
    BOOL hasAsk = [t containsString:@"Would you like to proceed"];
    if (hasBody && hasAsk)
        return @"这将生成一份附带磁盘空间报告的雷达反馈，准备过程最多可能需要 10 分钟。\n\n是否继续？";
    if (hasBody)
        return @"这将生成一份附带磁盘空间报告的雷达反馈，准备过程最多可能需要 10 分钟。";
    if (hasAsk) return @"是否继续？";
    if ([t hasPrefix:@"The manual sizing of the apps and media"])
        return @"手动估算应用与媒体占用空间可能需要几分钟，具体取决于待评估的数据量。";
    if ([t hasPrefix:@"Spotlight"]) return @"聚焦搜索";
    NSDictionary *map = @{@"RADAR": @"诊断报告", @"INTERNAL ONLY": @"仅内部使用",
                          @"OK": @"好的", @"Cancel": @"取消",
                          @"Reported": @"已上报", @"Calculated": @"已计算",
                          @"Media apps": @"媒体应用"};
    if (map[t]) return map[t];
    if ([s containsString:@"Reported"] || [s containsString:@"Calculated"] ||
        [s containsString:@"Size:"]) {
        NSMutableString *m = [s mutableCopy];
        [m replaceOccurrencesOfString:@"Reported" withString:@"已上报"
            options:0 range:NSMakeRange(0, m.length)];
        [m replaceOccurrencesOfString:@"Calculated" withString:@"已计算"
            options:0 range:NSMakeRange(0, m.length)];
        [m replaceOccurrencesOfString:@"Size:" withString:@"大小："
            options:0 range:NSMakeRange(0, m.length)];
        return [m copy];
    }
    return s;
}

static NSString *ISCZhForView(id view, NSString *s) {
    return ISCOnTargetPage(view) ? ISCZh(s) : s;
}

static NSAttributedString *ISCZhAttributed(id view, NSAttributedString *s) {
    if (![s isKindOfClass:[NSAttributedString class]] || !s.length) return s;
    // 带附件(图标/徽标)的属性串整串不碰,替换正文会抹掉附件致该行空白
    __block BOOL hasAttachment = NO;
    [s enumerateAttribute:NSAttachmentAttributeName
                  inRange:NSMakeRange(0, s.length) options:0
               usingBlock:^(id value, NSRange range, BOOL *stop) {
        if (value) { hasAttachment = YES; *stop = YES; }
    }];
    if (hasAttachment) return s;
    if (!ISCOnTargetPage(view)) return s;
    NSString *translated = ISCZh([s string]);
    if (!translated || [translated isEqualToString:[s string]]) return s;
    NSMutableAttributedString *result = [s mutableCopy];
    [result replaceCharactersInRange:NSMakeRange(0, result.length)
                          withString:translated];
    return [result copy];
}

// viewDidAppear 重扫:异步填充的明细行靠多次扫描覆盖
static void ISCWalkZh(UIView *view, NSMutableSet *visited) {
    if (![view isKindOfClass:[UIView class]] ||
        [visited containsObject:view]) return;
    [visited addObject:view];
    @try {
        for (UIView *sub in [view subviews]) {
            @try {
                if ([sub isKindOfClass:[UILabel class]]) {
                    UILabel *label = (UILabel *)sub;
                    NSString *old = label.text;
                    NSString *newText = ISCZh(old);
                    if (old.length && ![newText isEqualToString:old])
                        label.text = newText;
                } else if ([sub isKindOfClass:[UIButton class]]) {
                    UIButton *button = (UIButton *)sub;
                    NSString *old = [button titleForState:UIControlStateNormal];
                    NSString *newText = ISCZh(old);
                    if (old.length && ![newText isEqualToString:old])
                        [button setTitle:newText forState:UIControlStateNormal];
                }
            } @catch (__unused NSException *e) {}
            ISCWalkZh(sub, visited);
        }
    } @catch (__unused NSException *e) {}
}

static void ISCRescanVC(id vc) {
    if (!ISCEnabled(NO) || !ISCIsTargetVC(vc)) return;
    __weak id weakVC = vc;
    static const double delays[4] = {0.15, 0.6, 1.5, 3.0};
    for (int i = 0; i < 4; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delays[i] * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (!ISCEnabled(NO)) return; // 期间关了开关就不再汉化
                id strongVC = weakVC;
                UIView *view = ISCSend(strongVC, @selector(view));
                if ([view isKindOfClass:[UIView class]])
                    ISCWalkZh(view, [NSMutableSet set]);
            });
    }
}

static NSString *ISCZhErasePopup(NSString *s) {
    // HideSerialNumber 在抹掉页弹的英文菜单精确汉化(截图实锤)
    if ([s isEqualToString:@"HideSerialNumber"]) return @"隐藏序列号";
    if ([s isEqualToString:@"Userspace Reboot"]) return @"用户空间重启";
    if ([s isEqualToString:@"Cancel"]) return @"取消";
    return s;
}
static void ISCTranslateAlert(id presentingVC, id alert) {
    @try {
        if (![alert isKindOfClass:[UIAlertController class]]) return;
        // 抹掉弹窗汉化不依赖内部存储开关/目标页:精确文案才翻
        {
            NSString *t = ISCSend(alert, @selector(title));
            NSString *nt = ISCZhErasePopup(t);
            if (t.length && ![nt isEqualToString:t])
                [alert setValue:nt forKey:@"title"];
            for (id action in ISCSend(alert, @selector(actions)) ?: @[]) {
                NSString *at = ISCSend(action, @selector(title));
                if (![at isKindOfClass:[NSString class]]) continue;
                NSString *nat = ISCZhErasePopup(
                    [at stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]]);
                if (![nat isEqualToString:at])
                    [action setValue:nat forKey:@"title"];
            }
        }
        if (!ISCEnabled(NO)) return;
        if (!ISCVCChainContainsTarget(presentingVC) &&
            !ISCTargetVisibleNow()) return;
        NSString *title = ISCSend(alert, @selector(title));
        NSString *message = ISCSend(alert, @selector(message));
        NSString *newTitle = ISCZh(title);
        NSString *newMessage = ISCZh(message);
        if (title.length && ![newTitle isEqualToString:title])
            [alert setValue:newTitle forKey:@"title"];
        if (message.length && ![newMessage isEqualToString:message])
            [alert setValue:newMessage forKey:@"message"];
        for (id action in ISCSend(alert, @selector(actions)) ?: @[]) {
            NSString *actionTitle = ISCSend(action, @selector(title));
            if (![actionTitle isKindOfClass:[NSString class]]) continue;
            NSString *trimmed = [actionTitle stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([trimmed isEqualToString:@"OK"])
                [action setValue:@"好的" forKey:@"title"];
            else if ([trimmed isEqualToString:@"Cancel"])
                [action setValue:@"取消" forKey:@"title"];
        }
    } @catch (__unused NSException *e) {}
}

#pragma mark - 钩子(纯运行时 swizzle,不用 Logos)

static void (*ISCOrigLabelSetText)(id, SEL, NSString *);
static void ISCLabelSetText(id self, SEL _cmd, NSString *text) {
    ISCOrigLabelSetText(self, _cmd, ISCZhForView(self, text));
}

static void (*ISCOrigLabelSetAttributedText)(id, SEL, NSAttributedString *);
static void ISCLabelSetAttributedText(id self, SEL _cmd,
                                      NSAttributedString *text) {
    ISCOrigLabelSetAttributedText(self, _cmd, ISCZhAttributed(self, text));
}

static void (*ISCOrigButtonSetTitle)(id, SEL, NSString *, NSUInteger);
static void ISCButtonSetTitle(id self, SEL _cmd, NSString *title,
                              NSUInteger state) {
    ISCOrigButtonSetTitle(self, _cmd, ISCZhForView(self, title), state);
}

static void (*ISCOrigButtonSetAttributedTitle)(id, SEL, NSAttributedString *,
                                               NSUInteger);
static void ISCButtonSetAttributedTitle(id self, SEL _cmd,
                                        NSAttributedString *title,
                                        NSUInteger state) {
    ISCOrigButtonSetAttributedTitle(self, _cmd,
                                    ISCZhAttributed(self, title), state);
}

static void (*ISCOrigBarItemSetTitle)(id, SEL, NSString *);
static void ISCBarItemSetTitle(id self, SEL _cmd, NSString *title) {
    // bar item 无 responder 链:customView/target 判定,兜底查当前页面
    id probe = ISCSend(self, @selector(customView)) ?:
               ISCSend(self, @selector(target));
    BOOL onPage = (probe && ISCOnTargetPage(probe)) ||
                  ISCTargetVisibleNow();
    ISCOrigBarItemSetTitle(self, _cmd, onPage ? ISCZh(title) : title);
}

static void (*ISCOrigPresentVC)(id, SEL, id, BOOL, void (^)(void));
static void ISCPresentVC(id self, SEL _cmd, id vc, BOOL animated,
                         void (^completion)(void)) {
    ISCTranslateAlert(self, vc); // 内含开关门控,抹掉弹窗精确汉化常开
    ISCOrigPresentVC(self, _cmd, vc, animated, completion);
}

static void (*ISCOrigViewDidAppear)(id, SEL, BOOL);
static void ISCViewDidAppear(id self, SEL _cmd, BOOL animated) {
    ISCOrigViewDidAppear(self, _cmd, animated);
    ISCRescanVC(self);
}

static id (*ISCOrigAlertWithTitle)(id, SEL, NSString *, NSString *, NSInteger);
static id ISCAlertWithTitle(id self, SEL _cmd, NSString *title,
                            NSString *message, NSInteger style) {
    // 抹掉弹窗标题精确汉化常开;其余只翻译已知诊断弹窗文案
    title = ISCZhErasePopup(title);
    if (ISCEnabled(NO)) {
        NSString *newTitle = ISCZh(title);
        NSString *newMessage = ISCZh(message);
        BOOL titleChanged = newTitle != title &&
            ![newTitle isEqualToString:title];
        BOOL messageChanged = newMessage != message &&
            ![newMessage isEqualToString:message];
        if (titleChanged || messageChanged)
            return ISCOrigAlertWithTitle(self, _cmd, newTitle, newMessage,
                                         style);
    }
    return ISCOrigAlertWithTitle(self, _cmd, title, message, style);
}

// 只换本类实现;继承来的方法先在本类加 override 再换,不碰父类
static void ISCSwizzle(Class cls, SEL sel, IMP replacement, IMP *origOut) {
    if (!cls || !sel || !origOut) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    IMP orig = method_getImplementation(method);
    if (class_addMethod(cls, sel, replacement,
                        method_getTypeEncoding(method))) {
        *origOut = orig;
    } else {
        *origOut = method_setImplementation(method, replacement);
    }
}

#pragma mark - 入口

__attribute__((constructor)) static void ISCInit(void) {
    @autoreleasepool {
        // 主 dylib 注入范围较宽,这里守只在 Preferences 运行
        if (![[NSBundle mainBundle].bundleIdentifier
                isEqualToString:@"com.apple.Preferences"])
            return;
        ISCEnabled(YES);
        struct rebinding rebindings[1] = {
            {"STStorageIsInternalInstall",
             (void *)ISCIsInternalInstall,
             (void **)&ISCOrigIsInternalInstall}
        };
        rebind_symbols(rebindings, 1);
        ISCSwizzle([UILabel class], @selector(setText:),
                   (IMP)ISCLabelSetText, (IMP *)&ISCOrigLabelSetText);
        ISCSwizzle([UILabel class], @selector(setAttributedText:),
                   (IMP)ISCLabelSetAttributedText,
                   (IMP *)&ISCOrigLabelSetAttributedText);
        ISCSwizzle([UIButton class], @selector(setTitle:forState:),
                   (IMP)ISCButtonSetTitle, (IMP *)&ISCOrigButtonSetTitle);
        ISCSwizzle([UIButton class],
                   @selector(setAttributedTitle:forState:),
                   (IMP)ISCButtonSetAttributedTitle,
                   (IMP *)&ISCOrigButtonSetAttributedTitle);
        ISCSwizzle([UIBarButtonItem class], @selector(setTitle:),
                   (IMP)ISCBarItemSetTitle, (IMP *)&ISCOrigBarItemSetTitle);
        ISCSwizzle([UIViewController class],
                   @selector(presentViewController:animated:completion:),
                   (IMP)ISCPresentVC, (IMP *)&ISCOrigPresentVC);
        ISCSwizzle([UIViewController class], @selector(viewDidAppear:),
                   (IMP)ISCViewDidAppear, (IMP *)&ISCOrigViewDidAppear);
        ISCSwizzle(object_getClass([UIAlertController class]),
                   @selector(alertControllerWithTitle:message:preferredStyle:),
                   (IMP)ISCAlertWithTitle, (IMP *)&ISCOrigAlertWithTitle);
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            ISCPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
