// Batch5A 并入实现:右滑通知清除 / 密码随机位置 / NoMoreDisabled /
// NotiTapDelay / AlarmVibrate / HideAVControls。
// 接口约定:导出 MMInstallBatch5A(void),幂等,无 ctor(由宿主在
// ctor/prefschanged 时调用;私有类晚加载时靠重复调用补装)。
// 开关全部默认关 MMOnDefaultOff,数值 MMNumber(缺键 0,自理默认)。
// 私有类一律 objc_getClass 动态查找,不硬链私有框架(ToneLibrary
// 仅 dlopen 触发类注册)。签名按真实类型声明:标量/结构体禁止写 id
// (ARC 会对标量值 retain 崩溃);个别参数类型未实锤处用 void* 原样
// 透传(不 retain)或先校验 method type encoding 再决定是否装 hook。
// 进程分流:全部 SpringBoard(com.apple.springboard);AlarmVibrate
// 另允许 mobiletimer 进程(bundle com.apple.mobiletimer 或进程名
// 含 mobiletimer)。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <stdlib.h>
#import <string.h>
#import "MergedMore.h"

void MMInstallBatch5A(void);

static NSString *const kB5ASwipeClear = @"swipeClearNotificationsEnabled";
static NSString *const kB5ASwipeSensitivity = @"swipeClearSensitivity";
static NSString *const kB5ARandomPasscode = @"randomPasscodeEnabled";
static NSString *const kB5ANoMoreDisabled = @"noMoreDisabledEnabled";
static NSString *const kB5ANotiTapDelay = @"notiTapDelayEnabled";
static NSString *const kB5AAlarmVibrate = @"alarmVibrateEnabled";
static NSString *const kB5AHideAVControls = @"hideAVControlsEnabled";

#pragma mark - 通用工具

static BOOL B5AIsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL B5AIsMobileTimer(void) {
    if ([MMBundleID() isEqualToString:@"com.apple.mobiletimer"])
        return YES;
    NSString *name = [NSProcessInfo processInfo].processName ?: @"";
    return [name.lowercaseString containsString:@"mobiletimer"];
}

// 每 hook 独立 installed 旗:只成功 swizzle 一次。防重复调用时把
// 后装的其它批次 hook 顶掉/orig 链打环(MMSwizzle 本身幂等,但
// 他人 hook 叠在上面后再调 MMSwizzle 会把 IMP 换回自己)。
static BOOL B5ASwizzleOnce(Class cls, SEL sel, IMP imp, IMP *origOut,
                           BOOL *installedFlag) {
    if (*installedFlag) return YES;
    if (!cls || !sel || !imp) return NO;
    if (!MMSwizzle(cls, sel, imp, origOut)) return NO;
    *installedFlag = YES;
    return YES;
}

// 安全读 id 属性(私有类):respondsToSelector + @try,取不到 nil。
// 只用于确认为对象返回的属性。
static id B5AProp(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static id B5AIvarId(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    return ivar ? object_getIvar(obj, ivar) : nil;
}

// method type encoding 首字符(返回类型);取不到返回 0。
static char B5AReturnEncoding(Class cls, SEL sel) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    return enc ? enc[0] : 0;
}
// 第一个显式参数的类型字符(跳过 encoding 里的偏移数字);无参返回 0。
static char B5AFirstArgEncoding(Class cls, SEL sel) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    const char *colon = strchr(enc, ':');
    if (!colon) return 0;
    const char *p = colon + 1;
    while (*p >= '0' && *p <= '9') p++;
    return *p;
}

#pragma mark - 1. 右滑通知清除 (swipeClearNotificationsEnabled)
// NCNotificationListCell:shouldReveal 开时无条件 YES(允许 leading
// 右滑);actions 在 location 0(leading)且开时返回「清除全部」
// UIAction(location 1 trailing 走 orig,与 Batch3 滑动关闭正在播放
// 的同名 hook 链式共存:谁后装谁在外层,location 分工不冲突)。
// didMoveToNewXPosition: orig 后 x 超过灵敏度阈值(默认 350)且开
// 时,hideActionButtons 后广播 requestclearallnotifications
// (object com.systembox);latch 防一次滑动重复触发,x 回落到阈值
// 以下重置 latch。NCNotificationListPresentableGroup init 时注册
// 为该通知观察者(selector 优先系统 clearAll,无此方法时用自加的
// mm5a_clearAll: 兜底尝试同类清除方法),dealloc 移除。

static NSString *const kB5AClearAllName = @"requestclearallnotifications";
static NSString *const kB5AClearAllObject = @"com.systembox";

static IMP b5aOrigShouldReveal, b5aOrigActions, b5aOrigDidMoveX;
static IMP b5aOrigGroupInit, b5aOrigGroupDealloc;
static BOOL b5aInstShouldReveal, b5aInstActions, b5aInstDidMoveX;
static BOOL b5aInstGroupInit, b5aInstGroupDealloc;
static char kB5ASwipeLatchKey, kB5AGroupObserverKey;

static void B5APostClearAll(void) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:kB5AClearAllName
                      object:kB5AClearAllObject];
}

static BOOL B5ACellShouldReveal(id self, SEL _cmd, id interaction,
                                NSInteger location) {
    if (MMOnDefaultOff(kB5ASwipeClear)) return YES;
    if (b5aOrigShouldReveal)
        return ((BOOL (*)(id, SEL, id, NSInteger))b5aOrigShouldReveal)(
            self, _cmd, interaction, location);
    return NO;
}

static id B5ACellActions(id self, SEL _cmd, id interaction,
                         NSInteger location) {
    if (location == 0 && MMOnDefaultOff(kB5ASwipeClear)) {
        UIAction *action = [UIAction
            actionWithTitle:@"清除全部"
                      image:nil
                 identifier:@"com.systembox.swipeClearAll"
                    handler:^(__unused UIAction *a) {
                        B5APostClearAll();
                    }];
        return @[action];
    }
    if (b5aOrigActions)
        return ((id (*)(id, SEL, id, NSInteger))b5aOrigActions)(
            self, _cmd, interaction, location);
    return nil;
}

static void B5ACellDidMoveXCommon(id self, double x) {
    double threshold = MMNumber(kB5ASwipeSensitivity);
    if (threshold <= 0) threshold = 350.0; // 缺键 0 -> 默认 350
    if (x <= threshold) { // 回落重置 latch(关时同样重置)
        objc_setAssociatedObject(self, &kB5ASwipeLatchKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!MMOnDefaultOff(kB5ASwipeClear)) return;
    if (objc_getAssociatedObject(self, &kB5ASwipeLatchKey)) return;
    objc_setAssociatedObject(self, &kB5ASwipeLatchKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SEL hideSel = NSSelectorFromString(
        @"hideActionButtonsAnimated:fastAnimation:completion:");
    if ([self respondsToSelector:hideSel]) {
        // hide 完成后再广播清除;completion 若系统不回调则清除不
        // 发生(风险点,真机需验)。BOOL,BOOL,block 签名写准。
        ((void (*)(id, SEL, BOOL, BOOL, id))objc_msgSend)(
            self, hideSel, YES, YES, ^(__unused BOOL finished) {
                B5APostClearAll();
            });
    } else {
        B5APostClearAll();
    }
}
static void B5ACellDidMoveXDouble(id self, SEL _cmd, double x) {
    if (b5aOrigDidMoveX)
        ((void (*)(id, SEL, double))b5aOrigDidMoveX)(self, _cmd, x);
    B5ACellDidMoveXCommon(self, x);
}
static void B5ACellDidMoveXFloat(id self, SEL _cmd, float x) {
    if (b5aOrigDidMoveX)
        ((void (*)(id, SEL, float))b5aOrigDidMoveX)(self, _cmd, x);
    B5ACellDidMoveXCommon(self, (double)x);
}

// 系统无 clearAll 时的兜底:依次尝试同类无参清除方法(均先
// respondsToSelector,签名按 void 无参假设,风险点)。
static void B5AGroupClearAllFallback(id self, SEL _cmd,
                                     NSNotification *note) {
    if (!MMOnDefaultOff(kB5ASwipeClear)) return;
    id object = note.object;
    if (object && ![object isEqual:kB5AClearAllObject]) return;
    for (NSString *name in @[@"clearAll", @"clearAllNotifications",
                             @"removeAllNotifications",
                             @"dismissAllNotifications"]) {
        SEL sel = NSSelectorFromString(name);
        if ([self respondsToSelector:sel]) {
            @try { ((void (*)(id, SEL))objc_msgSend)(self, sel); }
            @catch (__unused NSException *e) {}
            return;
        }
    }
}

static id B5AGroupInit(id self, SEL _cmd) {
    id result = b5aOrigGroupInit
        ? ((id (*)(id, SEL))b5aOrigGroupInit)(self, _cmd)
        : self;
    if (result &&
        !objc_getAssociatedObject(result, &kB5AGroupObserverKey)) {
        objc_setAssociatedObject(result, &kB5AGroupObserverKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // 始终注册(不看开关):广播只在开关开时发出,热开关开启后
        // 已存在的 group 也能收到。object 不过滤(名称已足够唯一,
        // 避免字符串 object 过滤的相等语义问题)。
        SEL clearSel = NSSelectorFromString(@"clearAll");
        SEL useSel = [result respondsToSelector:clearSel]
            ? clearSel
            : NSSelectorFromString(@"mm5a_clearAll:");
        [[NSNotificationCenter defaultCenter]
            addObserver:result
               selector:useSel
                   name:kB5AClearAllName
                 object:nil];
    }
    return result;
}

static void B5AGroupDealloc(id self, SEL _cmd) {
    [[NSNotificationCenter defaultCenter]
        removeObserver:self name:kB5AClearAllName object:nil];
    if (b5aOrigGroupDealloc)
        ((void (*)(id, SEL))b5aOrigGroupDealloc)(self, _cmd);
}

static void B5AInstallSwipeClear(void) {
    Class cell = objc_getClass("NCNotificationListCell");
    if (cell) {
        B5ASwizzleOnce(cell,
            NSSelectorFromString(
                @"swipeInteraction:shouldRevealActionsFromLayoutLocation:"),
            (IMP)B5ACellShouldReveal, &b5aOrigShouldReveal,
            &b5aInstShouldReveal);
        B5ASwizzleOnce(cell,
            NSSelectorFromString(
                @"swipeInteraction:actionsToRevealFromLayoutLocation:"),
            (IMP)B5ACellActions, &b5aOrigActions, &b5aInstActions);
        if (!b5aInstDidMoveX) {
            SEL sel = NSSelectorFromString(@"didMoveToNewXPosition:");
            // 参数 CGFloat:arm64 为 double('d');若 encoding 为
            // float('f') 用 float 版,其它类型不装(防签名误写)。
            char arg = B5AFirstArgEncoding(cell, sel);
            IMP imp = arg == 'd' ? (IMP)B5ACellDidMoveXDouble
                    : arg == 'f' ? (IMP)B5ACellDidMoveXFloat : NULL;
            if (imp)
                B5ASwizzleOnce(cell, sel, imp, &b5aOrigDidMoveX,
                               &b5aInstDidMoveX);
        }
    }
    Class group = objc_getClass("NCNotificationListPresentableGroup");
    if (group) {
        MMAddMethod(group, NSSelectorFromString(@"mm5a_clearAll:"),
                    (IMP)B5AGroupClearAllFallback, "v@:@");
        B5ASwizzleOnce(group, @selector(init), (IMP)B5AGroupInit,
                       &b5aOrigGroupInit, &b5aInstGroupInit);
        B5ASwizzleOnce(group, NSSelectorFromString(@"dealloc"),
                       (IMP)B5AGroupDealloc, &b5aOrigGroupDealloc,
                       &b5aInstGroupDealloc);
    }
}

#pragma mark - 2. 密码随机位置 (randomPasscodeEnabled)
// SBUIPasscodeLockNumberPad initWithDefaultSizeAndLightStyle: orig
// 后,开时把 buttons(>=10 个 UIView)的 frame 做 Fisher-Yates
// 洗牌后回填,数字键位置随机。后续 layout 若系统重排 frame 会
// 覆盖洗牌结果(照机制只在 init 做,风险点)。

static IMP b5aOrigPadInit;
static BOOL b5aInstPadInit;

static id B5APadInit(id self, SEL _cmd, BOOL lightStyle) {
    id result = b5aOrigPadInit
        ? ((id (*)(id, SEL, BOOL))b5aOrigPadInit)(self, _cmd, lightStyle)
        : self;
    if (!result || !MMOnDefaultOff(kB5ARandomPasscode)) return result;
    id buttons = B5AProp(result, @"buttons");
    if (![buttons isKindOfClass:[NSArray class]])
        buttons = B5AIvarId(result, "_buttons");
    if (![buttons isKindOfClass:[NSArray class]]) return result;
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (id button in (NSArray *)buttons) {
        if ([button isKindOfClass:[UIView class]])
            [views addObject:button];
    }
    if (views.count < 10) return result;
    NSMutableArray<NSValue *> *frames =
        [NSMutableArray arrayWithCapacity:views.count];
    for (UIView *view in views)
        [frames addObject:[NSValue valueWithCGRect:view.frame]];
    for (NSInteger i = (NSInteger)frames.count - 1; i > 0; i--) {
        NSUInteger j = arc4random_uniform((uint32_t)(i + 1));
        [frames exchangeObjectAtIndex:(NSUInteger)i
                    withObjectAtIndex:j];
    }
    for (NSUInteger i = 0; i < views.count; i++)
        views[i].frame = frames[i].CGRectValue;
    return result;
}

static void B5AInstallRandomPasscode(void) {
    Class pad = objc_getClass("SBUIPasscodeLockNumberPad");
    if (!pad) return;
    B5ASwizzleOnce(pad,
        NSSelectorFromString(@"initWithDefaultSizeAndLightStyle:"),
        (IMP)B5APadInit, &b5aOrigPadInit, &b5aInstPadInit);
}

#pragma mark - 3. NoMoreDisabled (noMoreDisabledEnabled)
// SBFUserAuthenticationController 临时/永久锁定判定:开时恒 NO
// (输错密码不再禁用),关时走 orig。

static IMP b5aOrigTempBlocked, b5aOrigPermBlocked;
static BOOL b5aInstTempBlocked, b5aInstPermBlocked;

static BOOL B5ATempBlocked(id self, SEL _cmd) {
    if (MMOnDefaultOff(kB5ANoMoreDisabled)) return NO;
    return b5aOrigTempBlocked
        ? ((BOOL (*)(id, SEL))b5aOrigTempBlocked)(self, _cmd) : NO;
}
static BOOL B5APermBlocked(id self, SEL _cmd) {
    if (MMOnDefaultOff(kB5ANoMoreDisabled)) return NO;
    return b5aOrigPermBlocked
        ? ((BOOL (*)(id, SEL))b5aOrigPermBlocked)(self, _cmd) : NO;
}

static void B5AInstallNoMoreDisabled(void) {
    Class cls = objc_getClass("SBFUserAuthenticationController");
    if (!cls) return;
    B5ASwizzleOnce(cls, NSSelectorFromString(@"_isTemporarilyBlocked"),
                   (IMP)B5ATempBlocked, &b5aOrigTempBlocked,
                   &b5aInstTempBlocked);
    B5ASwizzleOnce(cls, NSSelectorFromString(@"_isPermanentlyBlocked"),
                   (IMP)B5APermBlocked, &b5aOrigPermBlocked,
                   &b5aInstPermBlocked);
}

#pragma mark - 4. NotiTapDelay (notiTapDelayEnabled)
// NCNotificationShortLookView setFrame: orig 后,开且祖先链含
// SBNotificationBannerWindow(横幅通知)时禁用交互 0.5s,防横幅
// 刚出现就被误触。generation 计数防多帧 setFrame 时旧定时器
// 提前恢复;恢复时还原禁用前的 userInteractionEnabled。关时
// 不处理(已在禁用中的靠原定时器恢复)。

static IMP b5aOrigShortLookSetFrame;
static BOOL b5aInstShortLookSetFrame;
static char kB5ATapGenKey, kB5ATapSavedKey, kB5ATapDisabledKey;

static void B5AShortLookSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    if (b5aOrigShortLookSetFrame)
        ((void (*)(id, SEL, CGRect))b5aOrigShortLookSetFrame)(
            self, _cmd, frame);
    if (!MMOnDefaultOff(kB5ANotiTapDelay)) return;
    static Class bannerWindowClass;
    if (!bannerWindowClass)
        bannerWindowClass = objc_getClass("SBNotificationBannerWindow");
    if (!bannerWindowClass) return;
    BOOL inBanner = NO;
    for (UIView *ancestor = self.superview; ancestor;
         ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:bannerWindowClass]) {
            inBanner = YES;
            break;
        }
    }
    if (!inBanner) return;
    if (!objc_getAssociatedObject(self, &kB5ATapDisabledKey)) {
        objc_setAssociatedObject(self, &kB5ATapSavedKey,
                                 @(self.userInteractionEnabled),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &kB5ATapDisabledKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    self.userInteractionEnabled = NO;
    NSUInteger generation =
        [objc_getAssociatedObject(self, &kB5ATapGenKey)
            unsignedIntegerValue] + 1;
    objc_setAssociatedObject(self, &kB5ATapGenKey, @(generation),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *view = weakSelf;
        if (!view) return;
        NSUInteger current =
            [objc_getAssociatedObject(view, &kB5ATapGenKey)
                unsignedIntegerValue];
        if (current != generation) return; // 有更新的帧,等其定时器
        NSNumber *saved =
            objc_getAssociatedObject(view, &kB5ATapSavedKey);
        view.userInteractionEnabled = saved ? saved.boolValue : YES;
        objc_setAssociatedObject(view, &kB5ATapDisabledKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, &kB5ATapSavedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    });
}

static void B5AInstallNotiTapDelay(void) {
    Class cls = objc_getClass("NCNotificationShortLookView");
    if (!cls) return;
    B5ASwizzleOnce(cls, @selector(setFrame:),
                   (IMP)B5AShortLookSetFrame,
                   &b5aOrigShortLookSetFrame, &b5aInstShortLookSetFrame);
}

#pragma mark - 5. AlarmVibrate (alarmVibrateEnabled)
// TLVibrationManager 三方法机制:vibrationPatternForType:(或
// vibrationPatternForAlertType:,哪个存在装哪个,均先校验返回 id
// + 整数参数 encoding)被以 type 13(闹钟)调用时置旗,其它 type
// 清旗;shouldVibrateOnRing / shouldVibrateForCurrentRingerSwitchState
// 在开关开且旗置位时强制 YES,关(或旗未置位)走 orig。这样只
// 闹钟震动被强制,来电/通知等其它 type 不受影响。旗为进程级
// 静态:pattern 查询与 should 查询之间若插入其它 type 查询会
// 清旗(原机制同此风险)。SpringBoard 与 mobiletimer 均装。

static BOOL b5aAlarmType13;
static IMP b5aOrigPatternForType, b5aOrigPatternForAlertType;
static IMP b5aOrigShouldVibrateOnRing, b5aOrigShouldVibrateForSwitch;
static BOOL b5aInstPatternForType, b5aInstPatternForAlertType;
static BOOL b5aInstShouldVibrateOnRing, b5aInstShouldVibrateForSwitch;

static id B5APatternCommon(id self, SEL _cmd, NSInteger type, IMP orig) {
    b5aAlarmType13 = (type == 13);
    return orig ? ((id (*)(id, SEL, NSInteger))orig)(self, _cmd, type)
                : nil;
}
static id B5APatternForType(id self, SEL _cmd, NSInteger type) {
    return B5APatternCommon(self, _cmd, type, b5aOrigPatternForType);
}
static id B5APatternForAlertType(id self, SEL _cmd, NSInteger type) {
    return B5APatternCommon(self, _cmd, type,
                            b5aOrigPatternForAlertType);
}
static BOOL B5AShouldVibrateCommon(id self, SEL _cmd, IMP orig) {
    if (b5aAlarmType13 && MMOnDefaultOff(kB5AAlarmVibrate)) return YES;
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}
static BOOL B5AShouldVibrateOnRing(id self, SEL _cmd) {
    return B5AShouldVibrateCommon(self, _cmd,
                                  b5aOrigShouldVibrateOnRing);
}
static BOOL B5AShouldVibrateForSwitch(id self, SEL _cmd) {
    return B5AShouldVibrateCommon(self, _cmd,
                                  b5aOrigShouldVibrateForSwitch);
}

static void B5AInstallAlarmVibrate(void) {
    Class cls = objc_getClass("TLVibrationManager");
    if (!cls) {
        // ToneLibrary 未加载时 dlopen 触发类注册,不硬链。
        dlopen("/System/Library/PrivateFrameworks/"
               "ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
        cls = objc_getClass("TLVibrationManager");
    }
    if (!cls) return;
    // type 方法候选:只装 encoding 为「返回 id + 整数参」的,
    // 防同名方法签名不同误写(标量/结构体返回写 id 会崩)。
    struct { const char *name; IMP imp; IMP *orig; BOOL *flag; }
    candidates[] = {
        {"vibrationPatternForType:", (IMP)B5APatternForType,
         &b5aOrigPatternForType, &b5aInstPatternForType},
        {"vibrationPatternForAlertType:", (IMP)B5APatternForAlertType,
         &b5aOrigPatternForAlertType, &b5aInstPatternForAlertType},
    };
    for (NSUInteger i = 0; i < 2; i++) {
        if (*candidates[i].flag) continue;
        SEL sel = NSSelectorFromString(
            [NSString stringWithUTF8String:candidates[i].name]);
        char arg = B5AFirstArgEncoding(cls, sel);
        BOOL intArg = arg == 'q' || arg == 'Q' || arg == 'i' ||
                      arg == 'I' || arg == 'l' || arg == 'L' ||
                      arg == 's' || arg == 'S' || arg == 'c' ||
                      arg == 'C' || arg == 'B';
        if (B5AReturnEncoding(cls, sel) != '@' || !intArg) continue;
        B5ASwizzleOnce(cls, sel, candidates[i].imp, candidates[i].orig,
                       candidates[i].flag);
    }
    B5ASwizzleOnce(cls, NSSelectorFromString(@"shouldVibrateOnRing"),
                   (IMP)B5AShouldVibrateOnRing,
                   &b5aOrigShouldVibrateOnRing,
                   &b5aInstShouldVibrateOnRing);
    B5ASwizzleOnce(cls,
        NSSelectorFromString(@"shouldVibrateForCurrentRingerSwitchState"),
        (IMP)B5AShouldVibrateForSwitch,
        &b5aOrigShouldVibrateForSwitch, &b5aInstShouldVibrateForSwitch);
}

#pragma mark - 6. HideAVControls (hideAVControlsEnabled)
// 隐藏控制中心音视频控件(RPCCAudioSettingsModule /
// RPCCVideoSettingsModule / RPVideoEffectsModule):
// CCUIModuleInstanceManager moduleInstances/enabledModuleInstances
// 开时过滤掉上述模块的 instance(按 instance 类名、其 module
// 对象类名、moduleClass、moduleIdentifier/identifier 精确匹配);
// CCUIModuleInstance prototypeModuleSize 对上述模块开时返回
// {0,0}(结构体返回,按 encoding 区分 NSInteger 对 / CGSize,
// 两者寄存器传参不同不可混写);CCUIHeaderPocketView
// sensorAttributionsChanged: 开时空实现(不调 orig),关走 orig
// (参数类型未实锤,用 void* 原样透传不 retain)。

typedef struct { NSInteger width; NSInteger height; } B5AModuleSize;

static IMP b5aOrigModuleInstances, b5aOrigEnabledModuleInstances;
static IMP b5aOrigPrototypeModuleSize, b5aOrigSensorAttributions;
static BOOL b5aInstModuleInstances, b5aInstEnabledModuleInstances;
static BOOL b5aInstPrototypeModuleSize, b5aInstSensorAttributions;

static BOOL B5AIsAVModuleItem(id item) {
    if (!item) return NO;
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithObjects:@"RPCCAudioSettingsModule",
                 @"RPCCVideoSettingsModule", @"RPVideoEffectsModule",
                 nil];
    });
    if ([names containsObject:NSStringFromClass([item class])])
        return YES;
    id module = B5AProp(item, @"module");
    if (module &&
        [names containsObject:NSStringFromClass([module class])])
        return YES;
    id moduleClass = B5AProp(item, @"moduleClass");
    if (moduleClass && object_isClass(moduleClass) &&
        [names containsObject:NSStringFromClass((Class)moduleClass)])
        return YES;
    for (NSString *key in @[@"moduleIdentifier", @"identifier"]) {
        id identifier = B5AProp(item, key);
        if ([identifier isKindOfClass:[NSString class]] &&
            [names containsObject:identifier])
            return YES;
    }
    return NO;
}

static id B5AFilterModuleInstances(id result) {
    if (!MMOnDefaultOff(kB5AHideAVControls)) return result;
    NSArray *items = nil;
    if ([result isKindOfClass:[NSArray class]])
        items = result;
    else if ([result isKindOfClass:[NSOrderedSet class]])
        items = [(NSOrderedSet *)result array];
    else if ([result isKindOfClass:[NSSet class]])
        items = [(NSSet *)result allObjects];
    else
        return result; // 未知集合类型不乱改
    NSMutableArray *filtered = [NSMutableArray array];
    for (id item in items) {
        if (!B5AIsAVModuleItem(item)) [filtered addObject:item];
    }
    if ([result isKindOfClass:[NSOrderedSet class]])
        return [NSOrderedSet orderedSetWithArray:filtered];
    if ([result isKindOfClass:[NSSet class]])
        return [NSSet setWithArray:filtered];
    return [filtered copy];
}
static id B5AModuleInstances(id self, SEL _cmd) {
    id result = b5aOrigModuleInstances
        ? ((id (*)(id, SEL))b5aOrigModuleInstances)(self, _cmd) : nil;
    return B5AFilterModuleInstances(result);
}
static id B5AEnabledModuleInstances(id self, SEL _cmd) {
    id result = b5aOrigEnabledModuleInstances
        ? ((id (*)(id, SEL))b5aOrigEnabledModuleInstances)(self, _cmd)
        : nil;
    return B5AFilterModuleInstances(result);
}

static B5AModuleSize B5APrototypeModuleSizeInt(id self, SEL _cmd) {
    if (MMOnDefaultOff(kB5AHideAVControls) && B5AIsAVModuleItem(self)) {
        B5AModuleSize zero = {0, 0};
        return zero;
    }
    if (b5aOrigPrototypeModuleSize)
        return ((B5AModuleSize (*)(id, SEL))
                b5aOrigPrototypeModuleSize)(self, _cmd);
    B5AModuleSize zero = {0, 0};
    return zero;
}
static CGSize B5APrototypeModuleSizeCG(id self, SEL _cmd) {
    if (MMOnDefaultOff(kB5AHideAVControls) && B5AIsAVModuleItem(self))
        return CGSizeZero;
    if (b5aOrigPrototypeModuleSize)
        return ((CGSize (*)(id, SEL))b5aOrigPrototypeModuleSize)(
            self, _cmd);
    return CGSizeZero;
}

static void B5ASensorAttributionsChanged(id self, SEL _cmd, void *arg) {
    if (MMOnDefaultOff(kB5AHideAVControls)) return; // 开时空实现
    if (b5aOrigSensorAttributions)
        ((void (*)(id, SEL, void *))b5aOrigSensorAttributions)(
            self, _cmd, arg);
}

static void B5AInstallHideAVControls(void) {
    Class manager = objc_getClass("CCUIModuleInstanceManager");
    if (manager) {
        B5ASwizzleOnce(manager, NSSelectorFromString(@"moduleInstances"),
                       (IMP)B5AModuleInstances, &b5aOrigModuleInstances,
                       &b5aInstModuleInstances);
        B5ASwizzleOnce(manager,
                       NSSelectorFromString(@"enabledModuleInstances"),
                       (IMP)B5AEnabledModuleInstances,
                       &b5aOrigEnabledModuleInstances,
                       &b5aInstEnabledModuleInstances);
    }
    Class instance = objc_getClass("CCUIModuleInstance");
    if (instance && !b5aInstPrototypeModuleSize) {
        SEL sel = NSSelectorFromString(@"prototypeModuleSize");
        Method m = class_getInstanceMethod(instance, sel);
        const char *enc = m ? method_getTypeEncoding(m) : NULL;
        // 结构体返回才装;encoding 含 dd 为 CGSize 版,否则按
        // struct{NSInteger,NSInteger} 版(预期真实类型)。
        if (enc && enc[0] == '{') {
            IMP imp = strstr(enc, "dd")
                ? (IMP)B5APrototypeModuleSizeCG
                : (IMP)B5APrototypeModuleSizeInt;
            B5ASwizzleOnce(instance, sel, imp,
                           &b5aOrigPrototypeModuleSize,
                           &b5aInstPrototypeModuleSize);
        }
    }
    Class pocket = objc_getClass("CCUIHeaderPocketView");
    if (pocket) {
        B5ASwizzleOnce(pocket,
                       NSSelectorFromString(@"sensorAttributionsChanged:"),
                       (IMP)B5ASensorAttributionsChanged,
                       &b5aOrigSensorAttributions,
                       &b5aInstSensorAttributions);
    }
}

#pragma mark - 入口

// 幂等:每 hook 只装一次(B5ASwizzleOnce),类未加载时跳过、
// 下次调用补装。无 ctor,由宿主调用。
void MMInstallBatch5A(void) {
    if (B5AIsSpringBoard()) {
        B5AInstallSwipeClear();
        B5AInstallRandomPasscode();
        B5AInstallNoMoreDisabled();
        B5AInstallNotiTapDelay();
        B5AInstallAlarmVibrate();
        B5AInstallHideAVControls();
    } else if (B5AIsMobileTimer()) {
        B5AInstallAlarmVibrate();
    }
}
