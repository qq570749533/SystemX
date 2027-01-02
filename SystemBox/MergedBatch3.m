// 系统军刀并入第三批(机制逆向自用户提供的原包,干净自写):
//  1) AppBadge 应用胶囊 com.developlab.appbadges 1.0 (appBadgeEnabled)
//  2) ExactTime 通知时间/闹钟倒计时 com.lclrc.exacttime 2.0.4
//     (exactTimeNotificationsEnabled / exactTimeAlarmsEnabled)
//  3) Please Stop The Music 滑动关闭正在播放
//     com.b4db1r3.swipeawaynowplaying 0.1.1 (swipeAwayNowPlayingEnabled)
// 门控 MMOn 缺键=开(与原版无设置/默认开一致);关时各 hook 走原逻辑。
// 私有类一律 objc_getClass/NSClassFromString 动态查找,禁止直接引用私有类
// 符号;私有方法用 NSSelectorFromString + 准确签名的 objc_msgSend 调用,
// 标量/结构体(BOOL/NSInteger/CGPoint/CGRect/UIEdgeInsets)写准,误写 id 会崩。
// 入口 MMInstallBatch3 幂等;MMInstallBatch3Ctor 供宿主 ctor 调用
// (MMGateInit + install + 有限重试补装晚加载的类)。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import "MergedMore.h"

#pragma mark - 通用工具

static Class B3Cls(const char *name) { return objc_getClass(name); }
static SEL B3Sel(NSString *name) { return NSSelectorFromString(name); }

// orig 注册表:同 selector 在多类 hook 时按实例类向上找 orig,防自递归。
static NSMutableDictionary<NSString *, NSValue *> *b3Origs;
static NSMutableSet<NSString *> *b3Installed;
static NSMutableDictionary<NSString *, NSMutableArray<NSValue *> *> *b3Chains;

static NSString *B3Key(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
            NSStringFromSelector(sel)];
}
static BOOL B3Swizzle(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return NO;
    if (!b3Origs) b3Origs = [NSMutableDictionary dictionary];
    if (!b3Installed) b3Installed = [NSMutableSet set];
    if (!b3Chains) b3Chains = [NSMutableDictionary dictionary];
    NSString *key = B3Key(cls, sel);
    if ([b3Installed containsObject:key]) return YES;
    NSString *chainKey = [NSString stringWithFormat:@"%@|%p",
                          NSStringFromSelector(sel), (void *)imp];
    for (NSValue *v in b3Chains[chainKey]) {
        Class other = (Class)[v pointerValue];
        if ([cls isSubclassOfClass:other] || [other isSubclassOfClass:cls])
            return YES; // 同链已装,祖先 hook 覆盖子类
    }
    if (!class_getInstanceMethod(cls, sel)) return NO;
    IMP orig = NULL;
    if (!MMSwizzle(cls, sel, imp, &orig)) return NO;
    [b3Installed addObject:key];
    if (!b3Chains[chainKey]) b3Chains[chainKey] = [NSMutableArray array];
    [b3Chains[chainKey] addObject:[NSValue valueWithPointer:(void *)cls]];
    if (orig && orig != imp)
        b3Origs[key] = [NSValue valueWithPointer:(void *)orig];
    return YES;
}
static IMP B3Orig(id self, SEL sel, IMP cur) {
    for (Class c = [self class]; c; c = class_getSuperclass(c)) {
        NSValue *v = b3Origs[B3Key(c, sel)];
        if (v && [v pointerValue] && [v pointerValue] != (void *)cur)
            return (IMP)[v pointerValue];
    }
    return NULL;
}
// 安全读 id 属性(私有类):respondsToSelector + @try,取不到 nil。
static id B3Prop(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = B3Sel(name);
    if (![obj respondsToSelector:sel]) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static BOOL B3BoolProp(id obj, NSString *name) {
    if (!obj || !name) return NO;
    SEL sel = B3Sel(name);
    if (![obj respondsToSelector:sel]) return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return NO; }
}
static NSInteger B3LongProp(id obj, NSString *name) {
    if (!obj || !name) return 0;
    SEL sel = B3Sel(name);
    if (![obj respondsToSelector:sel]) return 0;
    @try { return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return 0; }
}
static void B3CallVoid(id obj, NSString *name) {
    if (!obj || !name) return;
    SEL sel = B3Sel(name);
    if (![obj respondsToSelector:sel]) return;
    @try { ((void (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) {}
}
static void B3CallBool(id obj, NSString *name, BOOL value) {
    if (!obj || !name) return;
    SEL sel = B3Sel(name);
    if (![obj respondsToSelector:sel]) return;
    @try { ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, sel, value); }
    @catch (__unused NSException *e) {}
}
static void B3CallId(id obj, NSString *name, id arg) {
    if (!obj || !name) return;
    SEL sel = B3Sel(name);
    if (![obj respondsToSelector:sel]) return;
    @try { ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, arg); }
    @catch (__unused NSException *e) {}
}
// ivar 安全读:原版直接 class_getInstanceVariable+偏移解引用,ivar 缺失会崩;
// 这里缺失返回 NO/0/nil(行为等价于类结构正常时)。
static BOOL B3IvarPtr(id obj, const char *name, void **out) {
    if (!obj || !name || !out) return NO;
    Ivar iv = class_getInstanceVariable([obj class], name);
    if (!iv) return NO;
    *out = (void *)((char *)(__bridge void *)obj + ivar_getOffset(iv));
    return YES;
}
static id B3IvarId(id obj, const char *name) {
    void *p = NULL;
    if (!B3IvarPtr(obj, name, &p) || !p) return nil;
    return (__bridge id)(*(void **)p);
}
static NSInteger B3IvarLong(id obj, const char *name) {
    void *p = NULL;
    if (!B3IvarPtr(obj, name, &p) || !p) return 0;
    return *(NSInteger *)p;
}
static BOOL B3IvarBool(id obj, const char *name) {
    void *p = NULL;
    if (!B3IvarPtr(obj, name, &p) || !p) return NO;
    return *(BOOL *)p;
}
static BOOL B3IsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static void B3After(double sec, void (^block)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(sec * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), block);
}
static void B3AfterList(NSArray<NSNumber *> *delays, void (^block)(void)) {
    for (NSNumber *n in delays) B3After(n.doubleValue, block);
}

#pragma mark - 1. AppBadge 应用胶囊 (appBadgeEnabled)
// 原版:filter com.apple.UIKit(全 UIKit 进程),无偏好。hook
// UIWindow didAddSubview: 与 UIApplication
// application:didFinishLaunchingWithOptions:,另注册
// UIApplicationDidChangeStatusBarOrientationNotification。
// 刘海/灵动岛下居中蓝色胶囊:图标 20x20 + 名称(+版本),高 28。

static __weak UIView *b3BadgeView;
static BOOL b3BadgeShown;
static BOOL b3BadgeObserverAdded;

static void B3BadgeRemove(void) {
    [b3BadgeView removeFromSuperview];
    b3BadgeView = nil;
    b3BadgeShown = NO;
}

static void B3BadgeShow(UIWindow *window) {
    if (!MMOn(@"appBadgeEnabled")) { B3BadgeRemove(); return; }
    if (!window || b3BadgeShown) return;
    CGRect bounds = window.bounds;
    if (bounds.size.height <= bounds.size.width) return; // 横屏不显示
    CGFloat safeTop = window.safeAreaInsets.top;
    if (safeTop == 0 || safeTop == 20.0) return; // 无刘海机型
    if ([UIDevice currentDevice].userInterfaceIdiom ==
        UIUserInterfaceIdiomPad)
        return;
    if ([window viewWithTag:9999]) return;

    UIView *capsule = [[UIView alloc] init];
    capsule.tag = 9999;
    capsule.backgroundColor =
        [[UIColor systemBlueColor] colorWithAlphaComponent:0.7];
    capsule.layer.cornerRadius = 14.0;
    capsule.layer.masksToBounds = YES;

    NSBundle *bundle = [NSBundle mainBundle];
    NSDictionary *icons =
        [bundle objectForInfoDictionaryKey:@"CFBundleIcons"];
    NSDictionary *primary = icons[@"CFBundlePrimaryIcon"];
    NSArray *iconFiles = primary[@"CFBundleIconFiles"];
    NSString *iconName = [iconFiles lastObject];
    UIImage *icon = iconName ? [UIImage imageNamed:iconName] : nil;
    if (!icon) {
        NSLog(@"[Tweak] Failed to load app icon from CFBundleIcons. "
              @"iconFiles: %@", iconFiles);
        return; // 原版无图标直接放弃,不显示胶囊
    }
    UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.layer.cornerRadius = 8.0;
    iconView.clipsToBounds = YES;
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [iconView.widthAnchor constraintEqualToConstant:20.0].active = YES;
    [iconView.heightAnchor constraintEqualToConstant:20.0].active = YES;

    NSString *name = [bundle localizedStringForKey:@"CFBundleDisplayName"
                                             value:@""
                                             table:@"InfoPlist"];
    if (!name || [name isEqualToString:@"CFBundleDisplayName"])
        name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if (!name)
        name = [bundle objectForInfoDictionaryKey:@"CFBundleName"];
    if (!name)
        name = [bundle objectForInfoDictionaryKey:@"CFBundleExecutable"];
    NSString *version =
        [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (!version)
        version = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];

    UILabel *label = [[UILabel alloc] init];
    if ([bundle.bundleIdentifier containsString:@"com.apple"]) {
        label.text = name ?: @"App"; // 系统应用不带版本
    } else {
        label.text = [NSString stringWithFormat:@"%@ %@",
                      name ?: @"App", version ?: @""];
    }
    label.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightMedium];
    label.textColor = [UIColor whiteColor];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [label setContentCompressionResistancePriority:250.0
                                           forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *stack =
        [[UIStackView alloc] initWithArrangedSubviews:@[iconView, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 8.0;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [capsule addSubview:stack];
    [stack.centerYAnchor constraintEqualToAnchor:capsule.centerYAnchor]
        .active = YES;
    [stack.leadingAnchor
        constraintEqualToAnchor:capsule.leadingAnchor constant:12.0]
        .active = YES;
    [stack.trailingAnchor
        constraintEqualToAnchor:capsule.trailingAnchor constant:-12.0]
        .active = YES;

    [window addSubview:capsule];
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    CGFloat top = (safeTop <= 58.0) ? 4.0 : 20.0; // 刘海 4 / 灵动岛 20
    [NSLayoutConstraint activateConstraints:@[
        [capsule.centerXAnchor
            constraintEqualToAnchor:window.centerXAnchor],
        [capsule.topAnchor constraintEqualToAnchor:window.topAnchor
                                          constant:top],
        [capsule.heightAnchor constraintEqualToConstant:28.0],
    ]];
    if (safeTop >= 54.0 && bounds.size.width <= bounds.size.height) {
        [capsule.widthAnchor constraintLessThanOrEqualToConstant:160.0]
            .active = YES;
    } else {
        [capsule.widthAnchor
            constraintLessThanOrEqualToAnchor:window.widthAnchor
                                   multiplier:0.8]
            .active = YES;
    }
    capsule.alpha = 0;
    [UIView animateWithDuration:0.3 animations:^{ capsule.alpha = 1.0; }];
    b3BadgeShown = YES;
    b3BadgeView = capsule;
}

static void B3BadgeOrientationChanged(void) {
    if (!MMOn(@"appBadgeEnabled")) { B3BadgeRemove(); return; }
    UIInterfaceOrientation o =
        [UIApplication sharedApplication].statusBarOrientation;
    if (o == UIInterfaceOrientationLandscapeLeft ||
        o == UIInterfaceOrientationLandscapeRight) {
        B3BadgeRemove();
        return;
    }
    if (b3BadgeShown) return;
    UIWindow *key = [UIApplication sharedApplication].keyWindow;
    if (key) B3BadgeShow(key);
}

static void B3WindowDidAddSubview(UIWindow *self, SEL _cmd, UIView *sub) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3WindowDidAddSubview);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, sub);
    if (MMOn(@"appBadgeEnabled")) B3BadgeShow(self);
    else B3BadgeRemove();
}
static BOOL B3AppDidFinish(UIApplication *self, SEL _cmd, id app, id opts) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3AppDidFinish);
    BOOL r = orig ? ((BOOL (*)(id, SEL, id, id))orig)(self, _cmd, app, opts)
                  : YES;
    if (!b3BadgeShown && MMOn(@"appBadgeEnabled")) {
        dispatch_async(dispatch_get_main_queue(), ^{
            B3BadgeShow([UIApplication sharedApplication].keyWindow);
        });
    }
    return r;
}
static void B3InstallAppBadge(void) {
    // 原版 ctor1:注册方向通知;ctor2:两个 hook。幂等。
    if (!b3BadgeObserverAdded) {
        b3BadgeObserverAdded = YES;
        [[NSNotificationCenter defaultCenter]
            addObserverForName:
                UIApplicationDidChangeStatusBarOrientationNotification
                        object:nil
                         queue:nil
                    usingBlock:^(__unused NSNotification *n) {
                        B3BadgeOrientationChanged();
                    }];
    }
    B3Swizzle(B3Cls("UIWindow"), @selector(didAddSubview:),
              (IMP)B3WindowDidAddSubview);
    B3Swizzle(B3Cls("UIApplication"),
              @selector(application:didFinishLaunchingWithOptions:),
              (IMP)B3AppDidFinish);
    if (!MMOn(@"appBadgeEnabled")) B3BadgeRemove();
}

#pragma mark - 2. ExactTime 通知时间 (exactTimeNotificationsEnabled)
// 原版 ExactTime.dylib filter com.apple.springboard;偏好
// com.lclrc.exacttimeprefs: notifications/alarms/affectTime="10"/
// addToCurrent/addMinutes(postinst 强制写入,全开)。合并版子项照
// postinst 固化:affectTime=10,addMinutes=YES,addToCurrent=YES。
// 原版 ctor 先查 /var/jb/var/lib/dpkg/info/com.lclrc.exacttime.list
// 不存在直接退出(防盗版),合并版不做此检查。
// 按系统版本选类(iOS16.5 走 NCNotificationSeamlessContentView):
//  >=15 NCNotificationSeamlessContentView
//  >=12 PLPlatterHeaderContentView, >=11 MTPlatterHeaderContentView,
//  >=9  NCLookHeaderContentView(_updateDateLabelFontForShortLook)
// hook _updateTextAttributesForDateLabel + dateLabelDidChange:。

static BOOL b3ExactIs24Hour;
static BOOL b3Exact24HourComputed;

static BOOL B3ExactCompute24Hour(void) {
    if (b3Exact24HourComputed) return b3ExactIs24Hour;
    b3Exact24HourComputed = YES;
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = [NSLocale currentLocale];
    fmt.dateStyle = NSDateFormatterNoStyle;
    fmt.timeStyle = NSDateFormatterShortStyle;
    NSString *s = [fmt stringFromDate:[NSDate date]];
    BOOL hasAM = [s rangeOfString:fmt.AMSymbol].location != NSNotFound;
    BOOL hasPM = [s rangeOfString:fmt.PMSymbol].location != NSNotFound;
    b3ExactIs24Hour = !(hasAM || hasPM);
    return b3ExactIs24Hour;
}

static void B3ExactUpdateLabel(id self) {
    if (!MMOn(@"exactTimeNotificationsEnabled")) return;
    NSDate *date = B3IvarId(self, "_date");
    if (![date isKindOfClass:[NSDate class]]) {
        id propDate = B3Prop(self, @"date");
        date = [propDate isKindOfClass:[NSDate class]] ? propDate : nil;
    }
    if (!date) return;
    // 全天通知没有具体时刻,不追加秒。
    if (B3BoolProp(self, @"isDateAllDay")) return;
    NSInteger style = B3IvarLong(self, "_dateFormatStyle");
    UILabel *label = B3IvarId(self, "_dateLabel");
    if (!label) label = B3IvarId(self, "_timeStampLabel");
    if (!label) return;
    // 系统按通知新旧选 dateFormatStyle:较新的走 style 1(相对时间),
    // 昨天及更早的走其它 style(「昨天 19:30」)。原版只处理 style 1,
    // 昨天通知永远到不了秒。非 style 1 或非今天的通知保留系统前缀
    // (昨天/日期/星期),只把分钟时刻升级到秒。
    BOOL isToday = [[NSCalendar currentCalendar] isDateInToday:date];
    if (style != 1 || !isToday) {
        NSString *text = label.text;
        if (!text.length) return;
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        NSArray<NSArray<NSString *> *> *pairs = @[
            @[@"HH:mm", @"HH:mm:ss"],
            @[@"h:mm a", @"h:mm:ss a"],
            @[@"ah:mm", @"ah:mm:ss"],
            @[@"a h:mm", @"a h:mm:ss"],
            @[@"h:mma", @"h:mm:ssa"],
            @[@"h:mm", @"h:mm:ss"],
        ];
        for (NSArray<NSString *> *pair in pairs) {
            fmt.dateFormat = pair[1];
            if ([text rangeOfString:[fmt stringFromDate:date]].location
                    != NSNotFound)
                return; // 已精确到秒,防重复追加
        }
        for (NSArray<NSString *> *pair in pairs) {
            fmt.dateFormat = pair[0];
            NSString *minute = [fmt stringFromDate:date];
            NSRange range = [text rangeOfString:minute];
            if (range.location == NSNotFound) continue;
            fmt.dateFormat = pair[1];
            label.text = [text stringByReplacingCharactersInRange:range
                withString:[fmt stringFromDate:date]];
            [label sizeToFit];
            return;
        }
        // 系统文本里没有时刻(如只有「昨天」):末尾补精确时刻。
        fmt.dateFormat = B3ExactCompute24Hour() ? @"HH:mm:ss" : @"h:mm:ss a";
        label.text = [text stringByAppendingFormat:@" %@",
                      [fmt stringFromDate:date]];
        [label sizeToFit];
        return;
    }
    const BOOL addMinutes = YES, addToCurrent = YES;
    int interval = (int)[date timeIntervalSinceNow];
    int absSec = interval < 0 ? -interval : interval;
    int hours = absSec / 3600;
    int rem = absSec % 3600;
    int mins = rem / 60;
    BOOL future = interval >= 1;
    // 相对时间:>=1 小时且 addMinutes 带分钟分量,addToCurrent 只到小时;
    // <1 小时且 >=60 秒显示分钟;<60 秒保留原文本。
    if (addMinutes || addToCurrent) {
        if (absSec > 3599) {
            if (addMinutes && rem > 59) {
                label.text = [NSString stringWithFormat:
                    future ? @"%i小时%i分钟后" : @"%i小时%i分钟前",
                    hours, mins];
            } else {
                label.text = [NSString stringWithFormat:
                    future ? @"%i小时后" : @"%i小时前", hours];
            }
        } else if (rem >= 60) {
            label.text = [NSString stringWithFormat:
                future ? @"%i分钟后" : @"%i分钟前", mins];
        }
    }
    // 精确时间:全部通知都追加,精确到秒。
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = B3ExactCompute24Hour() ? @"HH:mm:ss" : @"h:mm:ss a";
    NSString *exact = [fmt stringFromDate:date];
    if (addToCurrent && label.text.length && ![label.text isEqualToString:exact]
            && ![label.text hasSuffix:exact]) {
        label.text = [[label.text stringByAppendingString:@" • "]
            stringByAppendingString:exact];
    } else {
        label.text = exact;
    }
    [label sizeToFit];
}

static void B3ExactUpdate(id self, SEL _cmd) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3ExactUpdate);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    B3ExactUpdateLabel(self);
}
static void B3ExactDateLabelDidChange(id self, SEL _cmd, id arg) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3ExactDateLabelDidChange);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
    if (!MMOn(@"exactTimeNotificationsEnabled")) return;
    // 原版回调同类更新方法(新版 _updateTextAttributesForDateLabel,
    // NCLook 版 _updateDateLabelFontForShortLook),走已 hook 的实现。
    if ([self respondsToSelector:B3Sel(@"_updateTextAttributesForDateLabel")])
        B3CallVoid(self, @"_updateTextAttributesForDateLabel");
    else
        B3CallVoid(self, @"_updateDateLabelFontForShortLook");
}
static void B3InstallExactNotifications(void) {
    if (!B3IsSpringBoard()) return;
    float v = [[UIDevice currentDevice].systemVersion floatValue];
    const char *clsName = NULL;
    SEL updateSel = B3Sel(@"_updateTextAttributesForDateLabel");
    if (v >= 15.0f) clsName = "NCNotificationSeamlessContentView";
    else if (v >= 12.0f) clsName = "PLPlatterHeaderContentView";
    else if (v >= 11.0f) clsName = "MTPlatterHeaderContentView";
    else if (v >= 9.0f) {
        clsName = "NCLookHeaderContentView";
        updateSel = B3Sel(@"_updateDateLabelFontForShortLook");
    } else return;
    Class cls = B3Cls(clsName);
    if (!cls) return;
    B3Swizzle(cls, updateSel, (IMP)B3ExactUpdate);
    B3Swizzle(cls, B3Sel(@"dateLabelDidChange:"),
              (IMP)B3ExactDateLabelDidChange);
    // 分组摘要头的时间戳同样有 date/dateFormatStyle,昨天分组也要到秒。
    Class summaryCls = B3Cls("NCNotificationSummaryExpandedHeaderView");
    if (summaryCls) {
        B3Swizzle(summaryCls, B3Sel(@"_updateTextAttributesForDateLabel"),
                  (IMP)B3ExactUpdate);
        B3Swizzle(summaryCls, B3Sel(@"dateLabelDidChange:"),
                  (IMP)B3ExactDateLabelDidChange);
    }
}

#pragma mark - 2b. ExactTime 闹钟倒计时 (exactTimeAlarmsEnabled)
// 原版 ExactTimeAlarm.dylib filter com.apple.mobiletimer;alarms 偏好
// 默认开,内部四个写死 BOOL 全 1:显示秒/睡眠闹钟/格式
// 「还有%02d时%02d分%02d秒」/普通闹钟 >86400 秒不显示。
// MTAAlarmTableViewCell:新增 eta_label/postNotification/
// updateCountdown,hook initWithStyle:reuseIdentifier:/dealloc/
// setDetailLabel:;init 里起 1 秒 NSTimer 广播
// NappyTimeUpdateCountdownNotification,每 cell 监听刷新。
// MTASleepAlarmTableViewCell:新增 eta_label,hook didMoveToWindow
// (orig 后 performSelector didMoveToWindow 延迟 1 秒自循环刷新)。
// UITableView setContentOffset: 滚动速度 <=2000pt/s 且间隔 >0.01s
// 时广播刷新(原版算了 nextResponder 是否闹钟页但未用结果,照搬)。

static const void *kB3EtaKey = &kB3EtaKey;
static __weak id b3AlarmDigitalClock; // 原版全局存 digitalClockLabel
static CGPoint b3AlarmLastOffset;
static NSTimeInterval b3AlarmLastTime;

static NSString *B3AlarmEtaString(NSDate *from, NSDate *to) {
    NSDateComponents *c = [[NSCalendar currentCalendar]
        components:(NSCalendarUnitHour | NSCalendarUnitMinute |
                    NSCalendarUnitSecond)
          fromDate:from
            toDate:to
           options:0];
    return [NSString stringWithFormat:@"还有%02d时%02d分%02d秒",
            (int)c.hour, (int)c.minute, (int)c.second];
}
static void B3AlarmApplyEta(id cell, NSDate *fire) {
    if (!fire) return;
    UILabel *detail = B3Prop(cell, @"detailLabel");
    if (!detail) return;
    NSString *eta = B3AlarmEtaString([NSDate date], fire);
    NSString *base = B3Prop(cell, @"eta_label");
    detail.text = [NSString stringWithFormat:@"%@ • %@", base, eta];
    NSUInteger len = detail.text.length;
    if (len >= 25)
        detail.font = [detail.font fontWithSize:13.0];
    else if (len >= 20)
        detail.font = [detail.font fontWithSize:14.0];
}
// eta_label:首次调用快照 detailLabel 原文本并关联存储,之后不变。
static id B3AlarmEtaLabel(id self, SEL _cmd) {
    id v = objc_getAssociatedObject(self, kB3EtaKey);
    if (!v) {
        UILabel *detail = B3Prop(self, @"detailLabel");
        v = [NSString stringWithFormat:@"%@", detail.text];
        objc_setAssociatedObject(self, kB3EtaKey, v,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return v;
}
static id B3AlarmManagerCache(void) {
    id app = [UIApplication sharedApplication];
    id mgr = B3IvarId(app, "_alarmManager");
    return B3Prop(mgr, @"cache");
}
// 从 digitalClockLabel 的 _hour/_minute 匹配闹钟取 nextFireDate。
static NSDate *B3AlarmFireDate(id cell, BOOL sleepOnly) {
    id clock = B3Prop(cell, @"digitalClockLabel");
    b3AlarmDigitalClock = clock;
    NSInteger hour = B3IvarLong(clock, "_hour");
    NSInteger minute = B3IvarLong(clock, "_minute");
    id cache = B3AlarmManagerCache();
    if (sleepOnly) {
        // 睡眠 cell:枚举 sleepAlarms 匹配时分且已启用,取最后一个;
        // 匹配到未启用的直接放弃(原版 break 出循环且不显示)。
        for (id alarm in B3Prop(cache, @"sleepAlarms")) {
            if (B3LongProp(alarm, @"hour") != hour ||
                B3LongProp(alarm, @"minute") != minute)
                continue;
            if (!B3BoolProp(alarm, @"isEnabled")) return nil;
            return B3Prop(alarm, @"nextFireDate");
        }
        return nil;
    }
    if (B3BoolProp(cell, @"isSleepAlarm")) {
        id sleep = B3Prop(cache, @"sleepAlarm");
        return B3Prop(sleep, @"nextFireDate");
    }
    NSDate *fire = nil;
    for (id alarm in B3Prop(cache, @"orderedAlarms")) {
        if (B3LongProp(alarm, @"hour") == hour &&
            B3LongProp(alarm, @"minute") == minute)
            fire = B3Prop(alarm, @"nextFireDate");
    }
    return fire;
}
static void B3AlarmUpdateCountdown(id self, SEL _cmd) {
    if (!MMOn(@"exactTimeAlarmsEnabled")) return;
    id sw = B3Prop(self, @"enabledSwitch");
    if (!B3IvarBool(sw, "_on")) return;
    NSDate *fire = B3AlarmFireDate(self, NO);
    if (!fire) return;
    if (!B3BoolProp(self, @"isSleepAlarm") &&
        [fire timeIntervalSinceDate:[NSDate date]] > 86400.0)
        return;
    B3AlarmApplyEta(self, fire);
}
static void B3AlarmPostNotification(id self, SEL _cmd) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"NappyTimeUpdateCountdownNotification"
                      object:nil];
}
static id B3AlarmInit(id self, SEL _cmd, NSInteger style, id reuse) {
    // 原版每个 cell init 都起一个 1 秒 repeating timer 且 target=self
    // 强引用永不 invalidate:cell 永不 dealloc、监听永不移除,时钟
    // App 里 timer 与 cell 随滚动无限累积,每秒 N 次广播。改为全进程
    // 单个共享 timer 广播同一通知,cell 照常监听/dealloc 移除,
    // 显示效果不变。
    static NSTimer *b3AlarmTimer;
    if (!b3AlarmTimer)
        b3AlarmTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                       repeats:YES
                                                         block:^(NSTimer *t) {
            [[NSNotificationCenter defaultCenter]
                postNotificationName:@"NappyTimeUpdateCountdownNotification"
                              object:nil];
        }];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:B3Sel(@"updateCountdown")
               name:@"NappyTimeUpdateCountdownNotification"
             object:nil];
    IMP orig = B3Orig(self, _cmd, (IMP)B3AlarmInit);
    return orig ? ((id (*)(id, SEL, NSInteger, id))orig)(self, _cmd,
                                                         style, reuse)
                : self;
}
// 同 Batch5A:dealloc 的 self 必须 __unsafe_unretained,防 ARC
// 参数 retain/release 在 orig 释放后踩已释放内存。
static void B3AlarmDealloc(__unsafe_unretained id self, SEL _cmd) {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    IMP orig = B3Orig(self, _cmd, (IMP)B3AlarmDealloc);
    // 原版 hook 只 removeObserver 不调 orig(靠 Logos ARC dealloc 语义
    // 兜底);合并版显式调 orig,避免父类清理丢失。
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}
static void B3AlarmSetDetailLabel(id self, SEL _cmd, id label) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3AlarmSetDetailLabel);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, label);
    B3CallVoid(self, @"updateCountdown");
}
static void B3SleepDidMoveToWindow(id self, SEL _cmd) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SleepDidMoveToWindow);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (!MMOn(@"exactTimeAlarmsEnabled")) return;
    // 多次 didMove 只保留一条 1 秒链,防多链叠加重复刷新
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:_cmd object:nil];
    [self performSelector:_cmd withObject:nil afterDelay:1.0];
    NSDate *fire = B3AlarmFireDate(self, YES);
    if (fire) B3AlarmApplyEta(self, fire);
}
static void B3TableSetContentOffset(UITableView *self, SEL _cmd,
                                    CGPoint offset) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3TableSetContentOffset);
    if (orig) ((void (*)(id, SEL, CGPoint))orig)(self, _cmd, offset);
    if (!MMOn(@"exactTimeAlarmsEnabled")) return;
    // 原版:取 nextResponder 并判 MTAAlarmTableViewController 但未用
    // 结果,任意 tableView 都触发;照搬(仅限 mobiletimer 进程)。
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval dt = now - b3AlarmLastTime;
    if (dt <= 0.01) return;
    double velocity = fabs((offset.y - b3AlarmLastOffset.y) / dt);
    if (velocity <= 2000.0) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:@"NappyTimeUpdateCountdownNotification"
                          object:self];
    }
    b3AlarmLastOffset = offset;
    b3AlarmLastTime = now;
}
static void B3InstallExactAlarms(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.mobiletimer"]) return;
    Class sleepCls = B3Cls("MTASleepAlarmTableViewCell");
    if (sleepCls) {
        MMAddMethod(sleepCls, B3Sel(@"eta_label"),
                    (IMP)B3AlarmEtaLabel, "@@:");
        B3Swizzle(sleepCls, @selector(didMoveToWindow),
                  (IMP)B3SleepDidMoveToWindow);
    }
    Class cellCls = B3Cls("MTAAlarmTableViewCell");
    if (cellCls) {
        B3Swizzle(cellCls, @selector(initWithStyle:reuseIdentifier:),
                  (IMP)B3AlarmInit);
        B3Swizzle(cellCls, B3Sel(@"dealloc"), (IMP)B3AlarmDealloc);
        B3Swizzle(cellCls, B3Sel(@"setDetailLabel:"),
                  (IMP)B3AlarmSetDetailLabel);
        MMAddMethod(cellCls, B3Sel(@"eta_label"),
                    (IMP)B3AlarmEtaLabel, "@@:");
        MMAddMethod(cellCls, B3Sel(@"postNotification"),
                    (IMP)B3AlarmPostNotification, "v@:");
        MMAddMethod(cellCls, B3Sel(@"updateCountdown"),
                    (IMP)B3AlarmUpdateCountdown, "v@:");
    }
    B3Swizzle(B3Cls("UITableView"), @selector(setContentOffset:),
              (IMP)B3TableSetContentOffset);
}

#pragma mark - 3. 滑动关闭正在播放 (swipeAwayNowPlayingEnabled)
// 原版 MusicSwipe.dylib filter: com.apple.springboard +
// com.apple.MediaRemoteUI,无偏好,iOS 16/17/18/26 才装。
// SpringBoard:CSCombinedListViewController viewDidLoad 注册弱引用;
// NCNotificationListCell 左滑(trailing)时若 cell 宿主正在播放
// (contentViewController.configuration.groupingIdentifier ==
// com.apple.MediaRemoteUI 且 responder 链含 CSCombinedListViewController)
// 返回「清除」UIAction 并设 pl_defaultAction(全滑直接清除)。
// 清除:SBMediaController pauseForEventSource:0 暂停,广播
// SuppressSystemAperture,定时隐藏 Live Activity 并移除
// supplementary item;恢复播放/换应用时广播 Release 并移除后重现。
// MediaRemoteUI:注册 MRUActivity/MRUNowPlaying/MRULockscreen VC,
// 播放状态变化广播 PlaybackPaused/Resumed/ApplicationChanged;
// 收到 Suppress 后压灵动岛(setPresentationPossible:NO)、封面
// artwork 淡出(setArtworkVisible: hook,0.28s),Release 后还原。

static NSString *const kB3SWPaused =
    @"com.b4db1r3.swipeawaynowplaying/PlaybackPaused";
static NSString *const kB3SWResumed =
    @"com.b4db1r3.swipeawaynowplaying/PlaybackResumed";
static NSString *const kB3SWAppChanged =
    @"com.b4db1r3.swipeawaynowplaying/ApplicationChanged";
static NSString *const kB3SWSuppress =
    @"com.b4db1r3.swipeawaynowplaying/SuppressSystemAperture";
static NSString *const kB3SWRelease =
    @"com.b4db1r3.swipeawaynowplaying/ReleaseSystemAperture";

static BOOL B3SWOn(void) { return MMOn(@"swipeAwayNowPlayingEnabled"); }
static void B3SWPost(NSString *name) {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)name, NULL, NULL, true);
}
static NSString *B3SWGroupingID(id obj) {
    id v = B3Prop(obj, @"groupingIdentifier");
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
static BOOL B3SWItemIsNowPlaying(id item) {
    return item &&
           [B3SWGroupingID(item) isEqualToString:@"com.apple.MediaRemoteUI"];
}

#pragma mark 3a. SpringBoard 侧

static __weak id b3SWCombinedVC;
static BOOL b3SBDismissed;
static BOOL b3SBLastPlaying;
static NSUInteger b3SBGeneration;

static id B3SBSBManager(void) {
    return B3Prop(b3SWCombinedVC, @"supplementaryItemManager");
}
static void B3SWSetActivityHidden(BOOL hidden) {
    id manager = B3SBSBManager();
    NSDictionary *map =
        B3Prop(manager, @"activityIdentifiersToSupplemantaryItems");
    if (![map isKindOfClass:[NSDictionary class]]) return;
    for (id identifier in map.allKeys) {
        id item = map[identifier];
        if (!B3SWItemIsNowPlaying(item)) continue;
        SEL sel = B3Sel(@"setActivityHidden:forIdentifier:");
        if ([manager respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL, BOOL, id))objc_msgSend)(
                    manager, sel, hidden, identifier);
            } @catch (__unused NSException *e) {}
        } else {
            SEL alt = B3Sel(@"_setHidden:forItem:");
            if ([manager respondsToSelector:alt]) {
                @try {
                    ((void (*)(id, SEL, BOOL, id))objc_msgSend)(
                        manager, alt, hidden, item);
                } @catch (__unused NSException *e) {}
            }
        }
    }
}
static void B3SWRemoveItems(void) {
    id manager = B3SBSBManager();
    if (!manager) return;
    NSDictionary *map =
        B3Prop(manager, @"activityIdentifiersToSupplemantaryItems");
    NSSet *activityItems = nil;
    if ([map isKindOfClass:[NSDictionary class]])
        activityItems = [NSSet setWithArray:map.allValues];
    for (id item in [B3Prop(manager, @"allItems") copy]) {
        if (!B3SWItemIsNowPlaying(item)) continue;
        if ([activityItems containsObject:item]) continue;
        B3CallId(manager, @"removeItem:", item);
        if (B3Prop(manager, @"nowPlayingItem") == item)
            B3CallId(manager, @"setNowPlayingItem:", nil);
    }
}
static void B3SWRestore(void) {
    if (!b3SBDismissed) return;
    b3SBGeneration++;
    b3SBDismissed = NO;
    B3SWPost(kB3SWRelease);
    B3After(0.45, ^{ B3SWRemoveItems(); }); // 原版 0.45s 后移除残留
}
static BOOL B3SBSBIsPlaying(void) {
    id ctrl = B3Prop(B3Cls("SBMediaController"), @"sharedInstance");
    return B3BoolProp(ctrl, @"isPlaying");
}
static void B3SWDismiss(void) {
    if (!B3SWOn() || b3SBDismissed) return;
    id manager = B3SBSBManager();
    id item = B3Prop(manager, @"nowPlayingItem");
    if (!B3SWItemIsNowPlaying(item)) {
        item = nil;
        for (id candidate in B3Prop(manager, @"allItems")) {
            if (B3SWItemIsNowPlaying(candidate)) { item = candidate; break; }
        }
    }
    if (!manager || !item) return;
    b3SBDismissed = YES;
    b3SBLastPlaying = NO;
    NSUInteger gen = ++b3SBGeneration;
    id ctrl = B3Prop(B3Cls("SBMediaController"), @"sharedInstance");
    SEL pauseSel = B3Sel(@"pauseForEventSource:");
    if ([ctrl respondsToSelector:pauseSel]) {
        @try {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(ctrl, pauseSel, 0);
        } @catch (__unused NSException *e) {}
    }
    B3SWPost(kB3SWSuppress);
    // 原版三组定时(均校验 generation + 仍 dismissed):
    //  [1.0,1.6] 查是否已恢复播放->恢复; [0.2,0.5,1.0,1.75] 隐藏
    //  Live Activity; [0.7,1.9] 移除 supplementary item。
    B3AfterList(@[@1.0, @1.6], ^{
        if (gen == b3SBGeneration && b3SBDismissed && B3SBSBIsPlaying())
            B3SWRestore();
    });
    B3AfterList(@[@0.2, @0.5, @1.0, @1.75], ^{
        if (gen == b3SBGeneration && b3SBDismissed)
            B3SWSetActivityHidden(YES);
    });
    B3AfterList(@[@0.7, @1.9], ^{
        if (gen == b3SBGeneration && b3SBDismissed) B3SWRemoveItems();
    });
}
static void B3SBSBCallback(CFNotificationCenterRef center, void *observer,
                           CFStringRef name, const void *object,
                           CFDictionaryRef userInfo) {
    NSString *n = (__bridge NSString *)name;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!B3SWOn()) return;
        if ([n isEqualToString:kB3SWResumed]) b3SBLastPlaying = YES;
        else if ([n isEqualToString:kB3SWPaused]) b3SBLastPlaying = NO;
        if (!b3SBDismissed) return;
        NSUInteger gen = b3SBGeneration;
        if ([n isEqualToString:kB3SWPaused]) {
            B3AfterList(@[@0, @0.1, @0.3, @0.6], ^{
                if (gen == b3SBGeneration && b3SBDismissed)
                    B3SWSetActivityHidden(YES);
            });
        } else if ([n isEqualToString:kB3SWResumed] ||
                   [n isEqualToString:kB3SWAppChanged]) {
            B3AfterList(@[@0, @0.05, @0.12, @0.25, @0.5, @0.9, @1.4], ^{
                if (gen == b3SBGeneration && b3SBDismissed &&
                    (b3SBLastPlaying || B3SBSBIsPlaying()))
                    B3SWRestore();
            });
        }
    });
}
static BOOL B3SWCellHostsNowPlaying(id cell) {
    id content = B3Prop(cell, @"contentViewController");
    id config = B3Prop(content, @"configuration");
    if (![B3SWGroupingID(config)
            isEqualToString:@"com.apple.MediaRemoteUI"])
        return NO;
    Class combinedCls = B3Cls("CSCombinedListViewController");
    id responder = cell;
    for (int i = 0; i < 64 && responder; i++) {
        if (combinedCls && [responder isKindOfClass:combinedCls]) {
            b3SWCombinedVC = responder;
            break;
        }
        responder = B3Prop(responder, @"nextResponder");
    }
    return YES;
}
static NSArray *B3SWClearActions(void) {
    UIAction *action = [UIAction
        actionWithTitle:@"清除"
                  image:nil
             identifier:@"com.b4db1r3.swipeawaynowplaying.clear"
                handler:^(__unused UIAction *a) {
                    dispatch_async(dispatch_get_main_queue(),
                                   ^{ B3SWDismiss(); });
                }];
    B3CallId(action, @"setPl_defaultAction:", action);
    return @[action];
}
static void B3SWCombinedViewDidLoad(id self, SEL _cmd) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWCombinedViewDidLoad);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    b3SWCombinedVC = self;
}
static id B3SWCellActions(id self, SEL _cmd, id interaction,
                          NSInteger location) {
    if (B3SWOn() && B3SWCellHostsNowPlaying(self) && location == 1)
        return B3SWClearActions(); // 1 = trailing(左滑)
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWCellActions);
    return orig ? ((id (*)(id, SEL, id, NSInteger))orig)(self, _cmd,
                                                         interaction,
                                                         location)
                : nil;
}
static BOOL B3SWCellShouldReveal(id self, SEL _cmd, id interaction,
                                 NSInteger location) {
    // 原版:宿主正在播放时无条件 YES(调了 trailing 判断但未用结果)。
    if (B3SWOn() && B3SWCellHostsNowPlaying(self)) return YES;
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWCellShouldReveal);
    return orig ? ((BOOL (*)(id, SEL, id, NSInteger))orig)(self, _cmd,
                                                           interaction,
                                                           location)
                : NO;
}

#pragma mark 3b. MediaRemoteUI 侧

static __weak id b3SWActivityVC;
static __weak id b3SWApertureSource;
static __weak id b3SWBackgroundVC;
static NSHashTable *b3SWNowPlayingVCs;
static BOOL b3SWSuppressed;
static BOOL b3SWApertureFlag;
static BOOL b3SWPausedMark;
static NSUInteger b3SWGeneration;
static NSInteger b3SWSavedMaxLayout;

static id B3SWFindApertureSource(void) {
    Class cls = B3Cls("SBUISystemApertureElementSource");
    id sources = B3Prop(cls, @"openSources");
    if ([sources respondsToSelector:@selector(objectEnumerator)]) {
        for (id source in sources) {
            id provider =
                B3Prop(source, @"systemApertureElementViewControllerProvider");
            if (!provider) continue;
            if (provider == b3SWActivityVC) return source;
            if ([NSStringFromClass([provider class])
                    isEqualToString:@"MRUActivityNowPlayingViewController"])
                return source;
        }
    }
    return b3SWApertureSource;
}
static void B3SWApplyPresentation(BOOL possible) {
    id source = B3SWFindApertureSource();
    if (!source) source = b3SWApertureSource;
    if (!source) return;
    b3SWApertureSource = source;
    B3CallBool(source, @"setPresentationPossible:", possible);
    if (possible) B3CallVoid(source, @"setElementNeedsUpdate");
}
static void B3SWRequestTransition(void) {
    id source = B3SWFindApertureSource();
    if (!source) source = b3SWApertureSource;
    if (!source) return;
    b3SWApertureSource = source;
    B3CallVoid(source, @"requestTransitionToPreferredLayoutMode");
    B3CallVoid(source, @"setElementNeedsUpdate");
}
static void B3SWCollectVCs(id vc, NSMutableArray *out, NSMutableSet *seen) {
    if (!vc || [seen containsObject:vc]) return;
    [seen addObject:vc];
    [out addObject:vc];
    for (id child in B3Prop(vc, @"childViewControllers"))
        B3SWCollectVCs(child, out, seen);
    B3SWCollectVCs(B3Prop(vc, @"presentedViewController"), out, seen);
}
static NSArray *B3SWAllVCs(void) {
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    UIApplication *app = [UIApplication sharedApplication];
    for (UIWindow *w in B3Prop(app, @"windows"))
        B3SWCollectVCs(w.rootViewController, out, seen);
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            B3SWCollectVCs(w.rootViewController, out, seen);
    }
    return out;
}
static BOOL B3SWIsBackgroundVC(id vc) {
    NSString *n = NSStringFromClass([vc class]);
    return [n isEqualToString:@"MediaRemoteUI.CoverSheetBackgroundViewController"] ||
           [n isEqualToString:@"MRUCoverSheetBackgroundViewController"];
}
static BOOL B3SWIsPlatterVC(id vc) {
    NSString *n = NSStringFromClass([vc class]);
    return [n isEqualToString:@"MediaRemoteUI.CoverSheetPlatterViewController"] ||
           [n isEqualToString:@"MRULockscreenViewController"] ||
           [n isEqualToString:@"MRUCoverSheetViewController"] ||
           [n isEqualToString:@"MRUCoverSheetPlatterViewController"];
}
static void B3SWResetArtwork(void) {
    for (id vc in B3SWAllVCs()) {
        if ([NSStringFromClass([vc class])
                isEqualToString:@"MRULockscreenViewController"])
            B3CallBool(vc, @"setShowArtworkView:", YES);
        else if (B3SWIsBackgroundVC(vc) || B3SWIsPlatterVC(vc))
            B3CallBool(vc, @"setArtworkVisible:", YES);
        UIView *view = B3Prop(vc, @"view");
        if ([view isKindOfClass:[UIView class]]) {
            [view.layer removeAnimationForKey:@"opacity"];
            view.alpha = 1.0;
        }
    }
}
static void B3SWSetSuppressed(BOOL suppressed) {
    if (b3SWSuppressed == suppressed) {
        if (suppressed && !b3SWApertureFlag) B3SWApplyPresentation(NO);
        return;
    }
    b3SWSuppressed = suppressed;
    b3SWPausedMark = NO;
    NSUInteger gen = ++b3SWGeneration;
    if (suppressed) {
        b3SWApertureFlag = YES;
        id source = B3SWFindApertureSource();
        id provider =
            B3Prop(source, @"systemApertureElementViewControllerProvider");
        if (!provider) provider = b3SWActivityVC;
        id info = B3Prop(B3Prop(B3Prop(provider, @"controller"),
                                @"metadataController"),
                         @"nowPlayingInfo");
        if (info && !B3BoolProp(info, @"isPlaying")) b3SWPausedMark = YES;
        b3SWSavedMaxLayout = B3LongProp(provider, @"maximumLayoutMode");
        B3SWRequestTransition();
        B3After(0.24, ^{
            if (gen == b3SWGeneration && b3SWSuppressed)
                B3SWApplyPresentation(NO);
        });
        B3AfterList(@[@0.59, @1.14], ^{
            if (gen == b3SWGeneration && b3SWSuppressed)
                B3SWApplyPresentation(NO);
        });
    } else {
        b3SWApertureFlag = NO;
        b3SWSavedMaxLayout = NSIntegerMax;
        B3SWApplyPresentation(YES);
        B3SWResetArtwork();
        B3AfterList(@[@1.1, @1.14, @1.85, @1.9], ^{
            if (gen == b3SWGeneration && !b3SWSuppressed)
                B3SWResetArtwork();
        });
    }
}
static BOOL B3SWReadState(id obj) {
    if (!obj) return NO;
    if ([obj respondsToSelector:B3Sel(@"isPlaying")])
        return B3BoolProp(obj, @"isPlaying");
    id info = B3Prop(B3Prop(B3Prop(obj, @"nowPlayingController"),
                            @"metadataController"),
                     @"nowPlayingInfo");
    return B3BoolProp(info, @"isPlaying");
}
static void B3SWPostPlayback(BOOL isPlaying) {
    if (b3SWSuppressed) {
        if (isPlaying) { B3SWSetSuppressed(NO); }
        else b3SWPausedMark = YES;
    }
    B3SWPost(isPlaying ? kB3SWResumed : kB3SWPaused);
}
static void B3SWPostAppChange(id bundleID) {
    if (![bundleID isKindOfClass:[NSString class]] ||
        [(NSString *)bundleID length] == 0)
        return;
    if (b3SWSuppressed) B3SWRequestTransition();
    B3SWPost(kB3SWAppChanged);
}
static void B3SWMRUCallback(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object,
                            CFDictionaryRef userInfo) {
    NSString *n = (__bridge NSString *)name;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!B3SWOn()) {
            if (b3SWSuppressed) B3SWSetSuppressed(NO);
            return;
        }
        if ([n isEqualToString:kB3SWSuppress]) B3SWSetSuppressed(YES);
        else if ([n isEqualToString:kB3SWRelease]) {
            B3SWSetSuppressed(NO);
            B3SWResetArtwork();
        }
    });
}
static void B3SWRegisterNowPlaying(id vc) {
    if (!vc) return;
    if (!b3SWNowPlayingVCs)
        b3SWNowPlayingVCs = [NSHashTable weakObjectsHashTable];
    [b3SWNowPlayingVCs addObject:vc];
}
// setArtworkVisible: 替换(原版 method_setImplementation,合并版走
// MMSwizzle 不碰父类):suppressed 时封面淡出,否则还原并调 orig。
static void B3SWSetArtworkVisible(id self, SEL _cmd, BOOL visible) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWSetArtworkVisible);
    UIView *view = B3Prop(self, @"view");
    if (B3SWOn() && b3SWSuppressed && visible &&
        [view isKindOfClass:[UIView class]]) {
        b3SWBackgroundVC = self;
        [UIView animateWithDuration:0.28
                              delay:0
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:^{ view.alpha = 0; }
                         completion:nil];
        return;
    }
    if ([view isKindOfClass:[UIView class]]) {
        [view.layer removeAnimationForKey:@"opacity"];
        view.alpha = 1.0;
    }
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, visible);
}
static void B3SWActivityInfoChanged(id self, SEL _cmd, id ctrl, id meta,
                                    id info) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWActivityInfoChanged);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, ctrl, meta, info);
    if (B3SWOn()) B3SWPostPlayback(B3SWReadState(info));
}
static void B3SWActivityDidMove(id self, SEL _cmd, id parent) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWActivityDidMove);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, parent);
    b3SWActivityVC = self;
    if (b3SWApertureFlag)
        dispatch_async(dispatch_get_main_queue(),
                       ^{ B3SWRequestTransition(); });
}
static void B3SWActivityUpdateLayout(id self, SEL _cmd, BOOL immediate,
                                     BOOL defer, id reason) {
    if (B3SWOn() && b3SWApertureFlag) B3SWRequestTransition();
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWActivityUpdateLayout);
    if (orig)
        ((void (*)(id, SEL, BOOL, BOOL, id))orig)(self, _cmd, immediate,
                                                  defer, reason);
}
static void B3SWNowPlayingViewDidLoad(id self, SEL _cmd) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWNowPlayingViewDidLoad);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    B3SWRegisterNowPlaying(self);
}
static void B3SWSetPlaying(id self, SEL _cmd, BOOL playing) {
    B3SWRegisterNowPlaying(self);
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWSetPlaying);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, playing);
    if (B3SWOn()) B3SWPostPlayback(playing);
}
static void B3SWInfoChanged(id self, SEL _cmd, id ctrl, id meta, id info) {
    B3SWRegisterNowPlaying(self);
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWInfoChanged);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, ctrl, meta, info);
    if (B3SWOn()) B3SWPostPlayback(B3SWReadState(info));
}
static void B3SWBundleChanged(id self, SEL _cmd, id ctrl, id meta,
                              id bundleID) {
    IMP orig = B3Orig(self, _cmd, (IMP)B3SWBundleChanged);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, ctrl, meta,
                                              bundleID);
    if (B3SWOn()) B3SWPostAppChange(bundleID);
}

static BOOL b3SWObserversAdded;
static void B3InstallSwipeAway(void) {
    NSInteger major =
        [NSProcessInfo processInfo].operatingSystemVersion.majorVersion;
    if (!(major == 16 || major == 17 || major == 18 || major == 26))
        return; // 原版版本门
    NSString *bundle = MMBundleID();
    BOOL isSB = [bundle isEqualToString:@"com.apple.springboard"];
    BOOL isMRU = [bundle isEqualToString:@"com.apple.MediaRemoteUI"];
    if (!isSB && !isMRU) return;
    if (!b3SWObserversAdded) {
        b3SWObserversAdded = YES;
        CFNotificationCenterRef center =
            CFNotificationCenterGetDarwinNotifyCenter();
        if (isSB) {
            for (NSString *n in @[kB3SWPaused, kB3SWResumed,
                                  kB3SWAppChanged])
                CFNotificationCenterAddObserver(
                    center, NULL, B3SBSBCallback,
                    (__bridge CFStringRef)n, NULL,
                    CFNotificationSuspensionBehaviorDeliverImmediately);
        } else {
            for (NSString *n in @[kB3SWSuppress, kB3SWRelease])
                CFNotificationCenterAddObserver(
                    center, NULL, B3SWMRUCallback,
                    (__bridge CFStringRef)n, NULL,
                    CFNotificationSuspensionBehaviorDeliverImmediately);
        }
    }
    if (isSB) {
        B3Swizzle(B3Cls("CSCombinedListViewController"),
                  @selector(viewDidLoad), (IMP)B3SWCombinedViewDidLoad);
        Class cell = B3Cls("NCNotificationListCell");
        B3Swizzle(cell,
                  B3Sel(@"swipeInteraction:actionsToRevealFromLayoutLocation:"),
                  (IMP)B3SWCellActions);
        B3Swizzle(cell,
                  B3Sel(@"swipeInteraction:shouldRevealActionsFromLayoutLocation:"),
                  (IMP)B3SWCellShouldReveal);
        if (!B3SWOn() && b3SBDismissed) B3SWRestore();
        return;
    }
    Class activity = B3Cls("MRUActivityNowPlayingViewController");
    B3Swizzle(activity,
              B3Sel(@"nowPlayingController:metadataController:didChangeNowPlayingInfo:"),
              (IMP)B3SWActivityInfoChanged);
    B3Swizzle(activity, @selector(didMoveToParentViewController:),
              (IMP)B3SWActivityDidMove);
    B3Swizzle(activity,
              B3Sel(@"updateLayoutModesPreferringImmediateTransition:deferInCustomLayout:reason:"),
              (IMP)B3SWActivityUpdateLayout);
    Class nowPlaying = B3Cls("MRUNowPlayingViewController");
    B3Swizzle(nowPlaying, @selector(viewDidLoad),
              (IMP)B3SWNowPlayingViewDidLoad);
    B3Swizzle(nowPlaying, B3Sel(@"setPlaying:"), (IMP)B3SWSetPlaying);
    B3Swizzle(nowPlaying,
              B3Sel(@"nowPlayingController:metadataController:didChangeNowPlayingInfo:"),
              (IMP)B3SWInfoChanged);
    B3Swizzle(nowPlaying,
              B3Sel(@"nowPlayingController:metadataController:didChangeBundleID:"),
              (IMP)B3SWBundleChanged);
    if (NSClassFromString(@"MRULockscreenViewController")) {
        Class lock = B3Cls("MRULockscreenViewController");
        B3Swizzle(lock, @selector(viewDidLoad),
                  (IMP)B3SWNowPlayingViewDidLoad);
        B3Swizzle(lock,
                  B3Sel(@"nowPlayingController:metadataController:didChangeNowPlayingInfo:"),
                  (IMP)B3SWInfoChanged);
        B3Swizzle(lock,
                  B3Sel(@"nowPlayingController:metadataController:didChangeBundleID:"),
                  (IMP)B3SWBundleChanged);
    }
    Class bg = NSClassFromString(
        @"MediaRemoteUI.CoverSheetBackgroundViewController");
    if (!bg) bg = B3Cls("MRUCoverSheetBackgroundViewController");
    if (bg)
        B3Swizzle(bg, B3Sel(@"setArtworkVisible:"),
                  (IMP)B3SWSetArtworkVisible);
    if (!B3SWOn() && b3SWSuppressed) B3SWSetSuppressed(NO);
}

#pragma mark - 入口

void MMInstallBatch3(void) {
    if (SBXIsGuardedFamily()) return;
    // 幂等:各 install 内部 swizzle/observer 均防重;gate 关时 hook
    // 仍装但走原逻辑(AppBadge 移除胶囊/滑动关闭恢复),以便热开关。
    B3InstallAppBadge();
    B3InstallExactNotifications();
    B3InstallExactAlarms();
    B3InstallSwipeAway();
}

void MMInstallBatch3Ctor(void) {
    if (SBXIsGuardedFamily()) return;
    MMGateInit();
    MMInstallBatch3();
    // 私有类可能晚加载(MediaRemoteUI/通知类),有限重试补装。
    for (NSNumber *delay in @[@0.5, @1.5, @3.0]) {
        B3After(delay.doubleValue, ^{ MMInstallBatch3(); });
    }
}
