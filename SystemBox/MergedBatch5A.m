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
// 另只允许 mobiletimerd 守护进程(进程名精确匹配,时钟 App
// com.apple.mobiletimer 不装)。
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
static BOOL B5AIsMobileTimerd(void) {
    NSString *name = [NSProcessInfo processInfo].processName ?: @"";
    return [name isEqualToString:@"mobiletimerd"];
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
// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char B5AReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL B5AReturnsObject(id obj, SEL sel) {
    return B5AReturnType(obj, sel) == '@';
}
static BOOL B5AReturnsBool(id obj, SEL sel) {
    char t = B5AReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id B5AProp(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = NSSelectorFromString(name);
    if (!B5AReturnsObject(obj, sel)) return nil;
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
// 第 index 个显式参数(0 起)的类型字符:跳过返回类型与 self/_cmd
// 及各偏移数字;指针(^B)返回 '^',结构体返回 '{',无此参返回 0。
// 只处理本文件需要校验的简单类型,不解析结构体内部字段。
static char B5AArgEncoding(Class cls, SEL sel, NSUInteger index) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    const char *p = enc;
    // 依次跳过:返回类型、self(@)、_cmd(:),再逐个显式参数
    // (第 index 个显式参数是 encoding 里的第 index+3 项)。
    for (NSUInteger skip = 0; skip <= index + 3; skip++) {
        // 类型修饰符(const/in/out 等)不影响本文件校验的类型判定。
        while (*p == 'r' || *p == 'n' || *p == 'N' || *p == 'o' ||
               *p == 'O' || *p == 'R' || *p == 'V')
            p++;
        if (!*p) return 0;
        if (skip == index + 3) return *p;
        if (*p == '{' || *p == '(' || *p == '[') {
            char open = *p, close = open == '{' ? '}'
                                  : open == '(' ? ')' : ']';
            int depth = 0;
            do {
                if (*p == open) depth++;
                else if (*p == close) depth--;
                p++;
            } while (*p && depth > 0);
        } else if (*p == '@' && p[1] == '"') {
            p += 2;
            while (*p && *p != '"') p++;
            if (*p == '"') p++;
        } else if (*p == '^') {
            p++; // 指针:再跳过所指类型(简单类型/结构体)
            if (*p == '{' || *p == '(' || *p == '[') {
                char open = *p, close = open == '{' ? '}'
                                      : open == '(' ? ')' : ']';
                int depth = 0;
                do {
                    if (*p == open) depth++;
                    else if (*p == close) depth--;
                    p++;
                } while (*p && depth > 0);
            } else if (*p) {
                p++;
            }
        } else {
            p++;
        }
        while (*p >= '0' && *p <= '9') p++; // 偏移数字
    }
    return 0;
}

#pragma mark - 1. 右滑通知清除 (swipeClearNotificationsEnabled)
// NCNotificationListCell:shouldReveal 开时无条件 YES(允许 leading
// 右滑);actions 在 location 0(leading)且开时返回「清除全部」
// UIAction(location 1 trailing 走 orig,与 Batch3 滑动关闭正在播放
// 的同名 hook 链式共存:谁后装谁在外层,location 分工不冲突),
// 点按时先 hideActionButtons(fastAnimation:NO)再立即广播。
// swipeInteraction:didMoveToNewXPosition:(id interaction, x)
// orig 后 x >= 灵敏度阈值(默认 350)且开时,hideActionButtons
// (fastAnimation:NO)后立即广播 requestclearallnotifications
// (object com.systembox,不等 hide completion);latch 防一次滑动
// 重复触发,x 回落到阈值以下重置 latch。
// NCNotificationListPresentableGroup init 时只在校验其确有
// -clearAll(void 无参)时注册为该通知观察者,不猜其它清除方法,
// dealloc 移除。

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

// hideActionButtonsAnimated:fastAnimation:completion: 一律
// fastAnimation:NO、completion nil(不等回调,调用方紧接着 post)。
static void B5AHideActionButtons(id cell) {
    SEL hideSel = NSSelectorFromString(
        @"hideActionButtonsAnimated:fastAnimation:completion:");
    if (cell && [cell respondsToSelector:hideSel])
        ((void (*)(id, SEL, BOOL, BOOL, id))objc_msgSend)(
            cell, hideSel, YES, NO, nil);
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
        __weak id weakCell = self;
        UIAction *action = [UIAction
            actionWithTitle:@"清除全部"
                      image:nil
                 identifier:@"com.systembox.swipeClearAll"
                    handler:^(__unused UIAction *a) {
                        B5AHideActionButtons(weakCell); // 先 hide
                        B5APostClearAll();              // 再立即 post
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
    if (x < threshold) { // 回落到阈值以下重置 latch(关时同样重置)
        objc_setAssociatedObject(self, &kB5ASwipeLatchKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    // x >= threshold 触发。
    if (!MMOnDefaultOff(kB5ASwipeClear)) return;
    if (objc_getAssociatedObject(self, &kB5ASwipeLatchKey)) return;
    objc_setAssociatedObject(self, &kB5ASwipeLatchKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    B5AHideActionButtons(self); // fastAnimation:NO
    B5APostClearAll();          // 不等 completion,立即 post
}
// 真实签名 (id, SEL, id interaction, double/float x),装 hook 前
// 按第二显式参数 encoding 选版,见 B5AInstallSwipeClear。
static void B5ACellDidMoveXDouble(id self, SEL _cmd, id interaction,
                                  double x) {
    if (b5aOrigDidMoveX)
        ((void (*)(id, SEL, id, double))b5aOrigDidMoveX)(
            self, _cmd, interaction, x);
    B5ACellDidMoveXCommon(self, x);
}
static void B5ACellDidMoveXFloat(id self, SEL _cmd, id interaction,
                                 float x) {
    if (b5aOrigDidMoveX)
        ((void (*)(id, SEL, id, float))b5aOrigDidMoveX)(
            self, _cmd, interaction, x);
    B5ACellDidMoveXCommon(self, (double)x);
}

// 只校验系统 -clearAll(void 无参):无此方法或签名不符就不注册,
// 不猜 clearAllNotifications 等其它清除方法。
static BOOL B5AGroupHasClearAll(id group) {
    SEL sel = NSSelectorFromString(@"clearAll");
    if (!group || ![group respondsToSelector:sel]) return NO;
    Class cls = [group class];
    return B5AReturnEncoding(cls, sel) == 'v' &&
           B5AArgEncoding(cls, sel, 0) == 0;
}

static id B5AGroupInit(id self, SEL _cmd) {
    id result = b5aOrigGroupInit
        ? ((id (*)(id, SEL))b5aOrigGroupInit)(self, _cmd)
        : self;
    if (result &&
        !objc_getAssociatedObject(result, &kB5AGroupObserverKey) &&
        B5AGroupHasClearAll(result)) {
        objc_setAssociatedObject(result, &kB5AGroupObserverKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // 始终注册(不看开关):广播只在开关开时发出,热开关开启后
        // 已存在的 group 也能收到。object 不过滤(名称已足够唯一,
        // 避免字符串 object 过滤的相等语义问题)。
        [[NSNotificationCenter defaultCenter]
            addObserver:result
               selector:NSSelectorFromString(@"clearAll")
                   name:kB5AClearAllName
                 object:kB5AClearAllObject];
    }
    return result;
}

// dealloc 时 rc 已为 0:self 必须 __unsafe_unretained。ARC 对
// C 函数 id 参数 storeStrong retain/release,orig dealloc 释放
// 对象后参数 release 会踩已释放内存(野 isa,pool/set 释放时崩)。
static void B5AGroupDealloc(__unsafe_unretained id self, SEL _cmd) {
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
            SEL sel = NSSelectorFromString(
                @"swipeInteraction:didMoveToNewXPosition:");
            // 签名 (id, SEL, id, x):校验返回 void、第一参 id、
            // 第二参 x 为 double('d',arm64 CGFloat)或 float('f')
            // 才装对应版,其它一律不装(防签名误写)。
            char arg = B5AArgEncoding(cell, sel, 1);
            IMP imp = NULL;
            if (B5AReturnEncoding(cell, sel) == 'v' &&
                B5AArgEncoding(cell, sel, 0) == '@')
                imp = arg == 'd' ? (IMP)B5ACellDidMoveXDouble
                    : arg == 'f' ? (IMP)B5ACellDidMoveXFloat : NULL;
            if (imp)
                B5ASwizzleOnce(cell, sel, imp, &b5aOrigDidMoveX,
                               &b5aInstDidMoveX);
        }
    }
    Class group = objc_getClass("NCNotificationListPresentableGroup");
    if (group) {
        B5ASwizzleOnce(group, @selector(init), (IMP)B5AGroupInit,
                       &b5aOrigGroupInit, &b5aInstGroupInit);
        B5ASwizzleOnce(group, NSSelectorFromString(@"dealloc"),
                       (IMP)B5AGroupDealloc, &b5aOrigGroupDealloc,
                       &b5aInstGroupDealloc);
    }
}

#pragma mark - 2. 密码随机位置 (randomPasscodeEnabled)
// SBUIPasscodeLockNumberPad initWithDefaultSizeAndLightStyle: orig
// 后,开时只取 buttons 里 SBPasscodeNumberPadButton 类的前 10 个
// (数字键),其 frame 做 Fisher-Yates 洗牌后回填;第 11 个起
// (紧急/删除等)与非该类按钮一律不动。后续 layout 若系统重排
// frame 会覆盖洗牌结果(照机制只在 init 做,风险点)。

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
    Class buttonClass = objc_getClass("SBPasscodeNumberPadButton");
    if (!buttonClass) return result; // 类不在不洗,不拿普通 UIView 凑
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (id button in (NSArray *)buttons) {
        if ([button isKindOfClass:buttonClass] &&
            [button isKindOfClass:[UIView class]])
            [views addObject:button];
        if (views.count == 10) break; // 只洗前 10 个数字键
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
// TLVibrationManager 机制(只 SpringBoard + mobiletimerd,入口分流):
// _sanitizeVibrationIdentifier:forAlertType:topic:
// correspondingToneIdentifier:didFallbackToCurrentVibrationIdentifier:
// 先校验 encoding(返回 id;参 id/整数/id/id/指针或 BOOL),校验
// 不过不装。alertType==13(闹钟)且开关开时置旗,其它 alertType
// 或开关关时清旗。shouldVibrateOnRing 开+旗时强制 YES 且不清旗
// (它先被问,清了后面的开关状态查询就失效);
// shouldVibrateForCurrentRingerSwitchState 开+旗时强制 YES 并清旗
// (消费掉本轮闹钟标记);开关关时两者都清旗走 orig。

static BOOL b5aAlarmType13;
static IMP b5aOrigSanitize;
static IMP b5aOrigShouldVibrateOnRing, b5aOrigShouldVibrateForSwitch;
static BOOL b5aInstSanitize;
static BOOL b5aInstShouldVibrateOnRing, b5aInstShouldVibrateForSwitch;

// alertType 为 64 位整数(q/Q/l/L)版;末参 void* 原样透传
// (BOOL* 出参或 BOOL 值都在寄存器里,透传不 retain 不改值)。
static id B5ASanitizeLong(id self, SEL _cmd, id identifier,
                          NSInteger alertType, id topic, id tone,
                          void *didFallback) {
    b5aAlarmType13 = MMOnDefaultOff(kB5AAlarmVibrate) &&
                     alertType == 13;
    return b5aOrigSanitize
        ? ((id (*)(id, SEL, id, NSInteger, id, id, void *))
               b5aOrigSanitize)(self, _cmd, identifier, alertType,
                                topic, tone, didFallback)
        : identifier;
}
// alertType 为 32 位及以下整数(i/I/s/S/c/C/B)版,防把 int 读成
// NSInteger 时高位垃圾导致 ==13 误判。
static id B5ASanitizeInt(id self, SEL _cmd, id identifier,
                         int alertType, id topic, id tone,
                         void *didFallback) {
    b5aAlarmType13 = MMOnDefaultOff(kB5AAlarmVibrate) &&
                     alertType == 13;
    return b5aOrigSanitize
        ? ((id (*)(id, SEL, id, int, id, id, void *))b5aOrigSanitize)(
              self, _cmd, identifier, alertType, topic, tone,
              didFallback)
        : identifier;
}
static BOOL B5AShouldVibrateOnRing(id self, SEL _cmd) {
    if (!MMOnDefaultOff(kB5AAlarmVibrate)) {
        b5aAlarmType13 = NO; // 关清旗
    } else if (b5aAlarmType13) {
        return YES; // 不清旗,留给 ForCurrentRingerSwitchState 消费
    }
    return b5aOrigShouldVibrateOnRing
        ? ((BOOL (*)(id, SEL))b5aOrigShouldVibrateOnRing)(self, _cmd)
        : NO;
}
static BOOL B5AShouldVibrateForSwitch(id self, SEL _cmd) {
    BOOL forced = MMOnDefaultOff(kB5AAlarmVibrate) && b5aAlarmType13;
    b5aAlarmType13 = NO; // 清旗(关时同样清)
    if (forced) return YES;
    return b5aOrigShouldVibrateForSwitch
        ? ((BOOL (*)(id, SEL))b5aOrigShouldVibrateForSwitch)(self, _cmd)
        : NO;
}

static void B5AInstallAlarmVibrate(void) {
    if (!B5AIsSpringBoard() && !B5AIsMobileTimerd()) return;
    Class cls = objc_getClass("TLVibrationManager");
    if (!cls) {
        // ToneLibrary 未加载时 dlopen 触发类注册,不硬链。
        dlopen("/System/Library/PrivateFrameworks/"
               "ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
        cls = objc_getClass("TLVibrationManager");
    }
    if (!cls) return;
    if (!b5aInstSanitize) {
        SEL sel = NSSelectorFromString(
            @"_sanitizeVibrationIdentifier:forAlertType:topic:"
            @"correspondingToneIdentifier:"
            @"didFallbackToCurrentVibrationIdentifier:");
        char alert = B5AArgEncoding(cls, sel, 1);
        char last = B5AArgEncoding(cls, sel, 4);
        BOOL longAlert = alert == 'q' || alert == 'Q' ||
                         alert == 'l' || alert == 'L';
        BOOL intAlert = alert == 'i' || alert == 'I' ||
                        alert == 's' || alert == 'S' ||
                        alert == 'c' || alert == 'C' || alert == 'B';
        // encoding 全校验:返回 id,identifier/topic/tone 为 id,
        // alertType 整数,末参指针(^B 出参)或 BOOL;不符不装。
        if (B5AReturnEncoding(cls, sel) == '@' &&
            B5AArgEncoding(cls, sel, 0) == '@' &&
            (longAlert || intAlert) &&
            B5AArgEncoding(cls, sel, 2) == '@' &&
            B5AArgEncoding(cls, sel, 3) == '@' &&
            (last == '^' || last == 'B' || last == 'c'))
            B5ASwizzleOnce(cls, sel,
                           longAlert ? (IMP)B5ASanitizeLong
                                     : (IMP)B5ASanitizeInt,
                           &b5aOrigSanitize, &b5aInstSanitize);
    }
    // should* 只在返回 BOOL(B/c)无参时装,防签名误写。
    struct { const char *name; IMP imp; IMP *orig; BOOL *flag; }
    shoulds[] = {
        {"shouldVibrateOnRing", (IMP)B5AShouldVibrateOnRing,
         &b5aOrigShouldVibrateOnRing, &b5aInstShouldVibrateOnRing},
        {"shouldVibrateForCurrentRingerSwitchState",
         (IMP)B5AShouldVibrateForSwitch,
         &b5aOrigShouldVibrateForSwitch,
         &b5aInstShouldVibrateForSwitch},
    };
    for (NSUInteger i = 0; i < 2; i++) {
        if (*shoulds[i].flag) continue;
        SEL sel = NSSelectorFromString(
            [NSString stringWithUTF8String:shoulds[i].name]);
        char ret = B5AReturnEncoding(cls, sel);
        if ((ret != 'B' && ret != 'c') ||
            B5AArgEncoding(cls, sel, 0) != 0)
            continue;
        B5ASwizzleOnce(cls, sel, shoulds[i].imp, shoulds[i].orig,
                       shoulds[i].flag);
    }
}

#pragma mark - 6. HideAVControls (hideAVControlsEnabled)
// 隐藏控制中心音视频控件(RPCCAudioSettingsModule /
// RPCCVideoSettingsModule / RPVideoEffectsModule):
// CCUIModuleInstanceManager moduleInstances/enabledModuleInstances
// 开时过滤掉上述模块的 instance(按 instance 类名、其 module
// 对象类名、moduleClass、moduleIdentifier/identifier 精确匹配),
// 过滤结果一律以 NSMutableArray 返回(调用方可能继续增删,不能
// 给不可变 copy/NSSet);CCUIModuleInstance prototypeModuleSize
// 对上述模块开时返回 {0,0}(结构体返回,精确解析 encoding 字段
// qq=NSInteger 对 / dd=CGSize,两者寄存器传参不同不可混写,
// 其它字段组合不装);CCUIHeaderPocketView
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
    return filtered; // 一律 NSMutableArray,不 copy 成不可变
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
        // 精确解析结构体字段({Name=qq}/{CGSize=dd},字段名引号
        // 跳过):qq -> struct{NSInteger,NSInteger} 版,
        // dd -> CGSize 版;其它字段组合/非结构体一律不装
        // (不能用 strstr 猜,结构体名里也可能含 dd/qq)。
        IMP imp = NULL;
        if (enc && enc[0] == '{') {
            const char *eq = strchr(enc, '=');
            const char *close = eq ? strchr(eq, '}') : NULL;
            if (eq && close) {
                char fields[8] = {0};
                NSUInteger n = 0;
                for (const char *p = eq + 1; p < close; p++) {
                    if (*p == '"') { // 跳过 "fieldName"
                        p++;
                        while (p < close && *p != '"') p++;
                        continue;
                    }
                    if (n < sizeof(fields) - 1) fields[n++] = *p;
                    else { n = sizeof(fields); break; }
                }
                if (n == 2 && fields[0] == 'q' && fields[1] == 'q')
                    imp = (IMP)B5APrototypeModuleSizeInt;
                else if (n == 2 && fields[0] == 'd' && fields[1] == 'd')
                    imp = (IMP)B5APrototypeModuleSizeCG;
            }
        }
        if (imp)
            B5ASwizzleOnce(instance, sel, imp,
                           &b5aOrigPrototypeModuleSize,
                           &b5aInstPrototypeModuleSize);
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
    } else if (B5AIsMobileTimerd()) { // 只 mobiletimerd,不含时钟 App
        B5AInstallAlarmVibrate();
    }
}
