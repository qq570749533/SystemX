// Batch5A 并入实现(按原包二进制逐钩子逆向对齐):
//  LockScreenHelper 0.0.1-21 仅两项:右滑清通知(灵敏度默认350)
//    + 密码随机位置;其余原功能不在本批次范围。
//  NoMoreDisabled 1.0.4 / NotiTapDelay 1.2 / AlarmVibrate 1.0 /
//  HideAVControls 1.1。
// 开关默认关 MMOnDefaultOff,关时走 orig 恢复原生;数值 MMNumber。
// 私有类 objc_getClass 动态查找,不硬链私有框架(ToneLibrary 仅
// dlopen 触发类注册)。签名按原包真实类型声明,标量/结构体不写 id。
// 不做原包没有的签名 encoding 校验拒装(原包 MSHookMessageEx 无条件
// 装);仅对象属性读取保留返回类型校验,防标量当 id retain 崩。
// 进程分流:全部 SpringBoard;AlarmVibrate 另 mobiletimerd(原包
// filter Executables SpringBoard+mobiletimerd,时钟 App 不装)。
// HideAVControls 原 filter 还含 ControlCenter/ControlCenterUI/
// ReplayKit/AudioSettingsModule bundle,宿主 plist 未含(本文件不可
// 改 plist);iOS16 控制中心在 SpringBoard 内运行,主路径可达。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <stdlib.h>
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
    return [[NSProcessInfo processInfo].processName
        isEqualToString:@"mobiletimerd"];
}

// 每 hook 独立 installed 旗:只成功 swizzle 一次,防补装重试时把
// 后装的其它批次 hook 顶掉/orig 链打环。
static BOOL B5ASwizzleOnce(Class cls, SEL sel, IMP imp, IMP *origOut,
                           BOOL *installedFlag) {
    if (*installedFlag) return YES;
    if (!cls || !sel || !imp) return NO;
    if (!MMSwizzle(cls, sel, imp, origOut)) return NO;
    *installedFlag = YES;
    return YES;
}

// 安全读 id 属性:返回类型确认为 '@' 才读,标量/结构体绝不当 id。
static id B5AProp(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = NSSelectorFromString(name);
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return nil;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    if (*enc != '@') return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static id B5AIvarId(id obj, const char *name) {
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

#pragma mark - 1. 右滑清通知 (LockScreenHelper pfClearNotification)
// 原包 5 钩子(filter com.apple.springboard;pfGestureDistance 默认
// 350,ctor 读入全局):
//  NCNotificationListCell shouldReveal -> 恒 YES(不调 orig)
//  NCNotificationListCell didMoveToNewXPosition: orig 后 x>阈值
//    (严格大于,无 latch,每次越界都触发) hide + 立即广播
//  NCNotificationListCell actions location0 -> 「清除全部」UIAction
//    (identifier nil),location!=0 走 orig
//  NCNotificationListPresentableGroup init -> orig 后无条件注册
//    clearAll 观察者(name/object 见下,原包不校验 clearAll 签名)
//  同类 dealloc -> 移除观察者后 orig
// 广播 object 照原包 com.sini921.lockscreenhelper。
// 注:hook 装上之前已创建的 group 不会补注册(原包 ctor 装钩无此
// 问题);靠下方晚加载重试尽量早装,残余风险见报告。

static NSString *const kB5AClearAllName = @"requestclearallnotifications";
static NSString *const kB5AClearAllObject = @"com.sini921.lockscreenhelper";

static IMP b5aOrigShouldReveal, b5aOrigActions, b5aOrigDidMoveX;
static IMP b5aOrigGroupInit, b5aOrigGroupDealloc;
static BOOL b5aInstShouldReveal, b5aInstActions, b5aInstDidMoveX;
static BOOL b5aInstGroupInit, b5aInstGroupDealloc;
static char kB5AGroupObserverKey;

static void B5APostClearAll(void) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:kB5AClearAllName
                      object:kB5AClearAllObject];
}
static void B5AHideActionButtons(id cell) {
    SEL sel = NSSelectorFromString(
        @"hideActionButtonsAnimated:fastAnimation:completion:");
    if (cell && [cell respondsToSelector:sel])
        ((void (*)(id, SEL, BOOL, BOOL, id))objc_msgSend)(
            cell, sel, YES, NO, nil);
}

static BOOL B5ACellShouldReveal(id self, SEL _cmd, id interaction,
                                NSInteger location) {
    if (MMOnDefaultOff(kB5ASwipeClear)) return YES; // 原包恒 YES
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
                 identifier:nil
                    handler:^(__unused UIAction *a) {
                        B5AHideActionButtons(weakCell);
                        B5APostClearAll();
                    }];
        return @[action];
    }
    if (b5aOrigActions)
        return ((id (*)(id, SEL, id, NSInteger))b5aOrigActions)(
            self, _cmd, interaction, location);
    return nil;
}

// 真实签名 (id, SEL, id, double),原包无条件装,此处同样不校验。
static void B5ACellDidMoveX(id self, SEL _cmd, id interaction, double x) {
    if (b5aOrigDidMoveX)
        ((void (*)(id, SEL, id, double))b5aOrigDidMoveX)(
            self, _cmd, interaction, x);
    if (!MMOnDefaultOff(kB5ASwipeClear)) return;
    double threshold = MMNumber(kB5ASwipeSensitivity);
    if (threshold <= 0) threshold = 350.0; // 缺键 0 -> 原默认 350
    if (x > threshold) { // 原包严格大于,无 latch
        B5AHideActionButtons(self);
        B5APostClearAll();
    }
}

static id B5AGroupInit(id self, SEL _cmd) {
    id result = b5aOrigGroupInit
        ? ((id (*)(id, SEL))b5aOrigGroupInit)(self, _cmd) : self;
    // 原包无条件注册(不校验 clearAll 是否存在/签名);关联旗仅防
    // 本实现重复 init 路径下重复注册,不改变首次注册行为。
    if (result &&
        !objc_getAssociatedObject(result, &kB5AGroupObserverKey)) {
        objc_setAssociatedObject(result, &kB5AGroupObserverKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [[NSNotificationCenter defaultCenter]
            addObserver:result
               selector:NSSelectorFromString(@"clearAll")
                   name:kB5AClearAllName
                 object:kB5AClearAllObject];
    }
    return result;
}

// dealloc 时 rc 已为 0:self 必须 __unsafe_unretained,防 ARC 对
// 参数 retain/release 踩已释放内存。
static void B5AGroupDealloc(__unsafe_unretained id self, SEL _cmd) {
    [[NSNotificationCenter defaultCenter]
        removeObserver:self name:kB5AClearAllName
                object:kB5AClearAllObject];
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
        B5ASwizzleOnce(cell,
            NSSelectorFromString(
                @"swipeInteraction:didMoveToNewXPosition:"),
            (IMP)B5ACellDidMoveX, &b5aOrigDidMoveX, &b5aInstDidMoveX);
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

#pragma mark - 2. 密码随机位置 (LockScreenHelper pfRandomPassword)
// 原包 1 钩子:SBUIPasscodeLockNumberPad
// initWithDefaultSizeAndLightStyle:(BOOL) orig 后:
//  indices=[0..9] 前向 Fisher-Yates(i=0..8,
//  j=i+arc4random_uniform(10-i) 交换);buttons 过滤
//  SBPasscodeNumberPadButton 类;k=0..4 交换
//  filtered[indices[k]] 与 filtered[indices[k+5]] 的 frame。
//  即 5 组不相交对换,10 个数字键全部移位;紧急/删除键不动。
// 原包不查个数(默认恰 10 个);此处 <10 不动,防越界崩。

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
    if (!buttonClass) return result;
    NSMutableArray<UIView *> *filtered = [NSMutableArray array];
    for (id button in (NSArray *)buttons)
        if ([button isKindOfClass:buttonClass] &&
            [button isKindOfClass:[UIView class]])
            [filtered addObject:button];
    if (filtered.count < 10) return result;
    NSInteger indices[10];
    for (NSInteger i = 0; i < 10; i++) indices[i] = i;
    for (NSInteger i = 0; i < 9; i++) {
        NSInteger j = i + arc4random_uniform((uint32_t)(10 - i));
        NSInteger tmp = indices[i];
        indices[i] = indices[j];
        indices[j] = tmp;
    }
    for (NSInteger k = 0; k < 5; k++) {
        UIView *a = filtered[indices[k]];
        UIView *b = filtered[indices[k + 5]];
        CGRect frame = a.frame;
        a.frame = b.frame;
        b.frame = frame;
    }
    return result;
}

static void B5AInstallRandomPasscode(void) {
    Class pad = objc_getClass("SBUIPasscodeLockNumberPad");
    if (!pad) return;
    B5ASwizzleOnce(pad,
        NSSelectorFromString(@"initWithDefaultSizeAndLightStyle:"),
        (IMP)B5APadInit, &b5aOrigPadInit, &b5aInstPadInit);
}

#pragma mark - 3. NoMoreDisabled
// 原包 filter com.apple.springboard,无偏好,2 钩子:
// SBFUserAuthenticationController _isTemporarilyBlocked /
// _isPermanentlyBlocked 恒 NO(不调 orig)。关时走 orig。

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

#pragma mark - 4. NotiTapDelay
// 原包 filter com.apple.springboard,无偏好,1 钩子:
// NCNotificationShortLookView setFrame:(CGRect) orig 后,恰走五级
// superview,该祖先的 class 与 SBNotificationBannerWindow 精确相等
// (非 isKindOfClass)时 setUserInteractionEnabled:NO,0.5s 后主队列
// 无条件 YES(强捕获 view,无 generation/不保存旧值,重复 setFrame
// 各自排定时器)。照原包还原,不做全祖先链搜索。

static IMP b5aOrigShortLookSetFrame;
static BOOL b5aInstShortLookSetFrame;

static void B5AShortLookSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    if (b5aOrigShortLookSetFrame)
        ((void (*)(id, SEL, CGRect))b5aOrigShortLookSetFrame)(
            self, _cmd, frame);
    if (!MMOnDefaultOff(kB5ANotiTapDelay)) return;
    UIView *ancestor = self.superview.superview.superview.superview
                           .superview; // 恰五级,nil 链自动短路
    Class banner = objc_getClass("SBNotificationBannerWindow");
    if (!banner || [ancestor class] != banner) return;
    self.userInteractionEnabled = NO;
    UIView *view = self; // 原包强捕获
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        view.userInteractionEnabled = YES;
    });
}

static void B5AInstallNotiTapDelay(void) {
    Class cls = objc_getClass("NCNotificationShortLookView");
    if (!cls) return;
    B5ASwizzleOnce(cls, @selector(setFrame:),
                   (IMP)B5AShortLookSetFrame,
                   &b5aOrigShortLookSetFrame, &b5aInstShortLookSetFrame);
}

#pragma mark - 5. AlarmVibrate
// 原包 filter Executables SpringBoard+mobiletimerd,无偏好,3 钩子
// (TLVibrationManager):
//  _sanitizeVibrationIdentifier:forAlertType:topic:
//  correspondingToneIdentifier:didFallbackToCurrentVibrationIdentifier:
//   orig 先行(参数原样),返回后 alertType==13(闹钟,64 位比较)
//   置全局旗;非 13 不清旗。
//  shouldVibrateOnRing:旗置位 -> YES 且不清旗;否则 orig。
//  shouldVibrateForCurrentRingerSwitchState:旗==1 -> 清旗 + YES;
//   否则 orig。
// 末参原包原样透传(void* 不 retain)。开关关时 should* 清旗走
// orig 恢复原生;sanitize 置旗不看开关(照原包状态机,关时由
// should* 消费清掉)。

static BOOL b5aAlarmType13;
static IMP b5aOrigSanitize;
static IMP b5aOrigShouldVibrateOnRing, b5aOrigShouldVibrateForSwitch;
static BOOL b5aInstSanitize;
static BOOL b5aInstShouldVibrateOnRing, b5aInstShouldVibrateForSwitch;

static id B5ASanitize(id self, SEL _cmd, id identifier,
                      NSInteger alertType, id topic, id tone,
                      void *didFallback) {
    id result = b5aOrigSanitize
        ? ((id (*)(id, SEL, id, NSInteger, id, id, void *))
               b5aOrigSanitize)(self, _cmd, identifier, alertType,
                                topic, tone, didFallback)
        : identifier;
    if (alertType == 13) b5aAlarmType13 = YES; // orig 后置,非13不清
    return result;
}
static BOOL B5AShouldVibrateOnRing(id self, SEL _cmd) {
    if (!MMOnDefaultOff(kB5AAlarmVibrate)) {
        b5aAlarmType13 = NO;
    } else if (b5aAlarmType13) {
        return YES; // 不清旗
    }
    return b5aOrigShouldVibrateOnRing
        ? ((BOOL (*)(id, SEL))b5aOrigShouldVibrateOnRing)(self, _cmd)
        : NO;
}
static BOOL B5AShouldVibrateForSwitch(id self, SEL _cmd) {
    BOOL forced = MMOnDefaultOff(kB5AAlarmVibrate) && b5aAlarmType13;
    b5aAlarmType13 = NO;
    if (forced) return YES;
    return b5aOrigShouldVibrateForSwitch
        ? ((BOOL (*)(id, SEL))b5aOrigShouldVibrateForSwitch)(self, _cmd)
        : NO;
}

static void B5AInstallAlarmVibrate(void) {
    if (!B5AIsSpringBoard() && !B5AIsMobileTimerd()) return;
    Class cls = objc_getClass("TLVibrationManager");
    if (!cls) {
        dlopen("/System/Library/PrivateFrameworks/"
               "ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
        cls = objc_getClass("TLVibrationManager");
    }
    if (!cls) return;
    B5ASwizzleOnce(cls,
        NSSelectorFromString(
            @"_sanitizeVibrationIdentifier:forAlertType:topic:"
            @"correspondingToneIdentifier:"
            @"didFallbackToCurrentVibrationIdentifier:"),
        (IMP)B5ASanitize, &b5aOrigSanitize, &b5aInstSanitize);
    B5ASwizzleOnce(cls, NSSelectorFromString(@"shouldVibrateOnRing"),
                   (IMP)B5AShouldVibrateOnRing,
                   &b5aOrigShouldVibrateOnRing,
                   &b5aInstShouldVibrateOnRing);
    B5ASwizzleOnce(cls,
                   NSSelectorFromString(
                       @"shouldVibrateForCurrentRingerSwitchState"),
                   (IMP)B5AShouldVibrateForSwitch,
                   &b5aOrigShouldVibrateForSwitch,
                   &b5aInstShouldVibrateForSwitch);
}

#pragma mark - 6. HideAVControls
// 原包无偏好,4 钩子:
//  CCUIModuleInstanceManager moduleInstances /
//  enabledModuleInstances:orig 后过滤(仅 NSArray 才过滤,返回
//  NSMutableArray;非 NSArray 原样返回)。
//  CCUIModuleInstance prototypeModuleSize:AV 模块返回 {0,0}
//  (struct{NSInteger,NSInteger}),否则 orig。
//  CCUIHeaderPocketView sensorAttributionsChanged::空实现。
// AV 判定(原包唯一路径,@try 包裹,异常=NO):[item module] 非 nil
// 且 NSStringFromClass([module class]) 精确等于
// RPCCAudioSettingsModule / RPCCVideoSettingsModule /
// RPVideoEffectsModule 之一。不查 item 类名/moduleClass/identifier。

typedef struct { NSInteger width; NSInteger height; } B5AModuleSize;

static IMP b5aOrigModuleInstances, b5aOrigEnabledModuleInstances;
static IMP b5aOrigPrototypeModuleSize, b5aOrigSensorAttributions;
static BOOL b5aInstModuleInstances, b5aInstEnabledModuleInstances;
static BOOL b5aInstPrototypeModuleSize, b5aInstSensorAttributions;

static BOOL B5AIsAVModuleItem(id item) {
    if (!item) return NO;
    @try {
        id module = B5AProp(item, @"module");
        if (!module) return NO;
        NSString *name = NSStringFromClass([module class]);
        return [name isEqualToString:@"RPCCAudioSettingsModule"] ||
               [name isEqualToString:@"RPCCVideoSettingsModule"] ||
               [name isEqualToString:@"RPVideoEffectsModule"];
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static id B5AFilterModuleInstances(id result) {
    if (!MMOnDefaultOff(kB5AHideAVControls)) return result;
    if (![result isKindOfClass:[NSArray class]]) return result;
    NSMutableArray *filtered =
        [NSMutableArray arrayWithCapacity:[result count]];
    for (id item in (NSArray *)result)
        if (!B5AIsAVModuleItem(item)) [filtered addObject:item];
    return filtered;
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

static B5AModuleSize B5APrototypeModuleSize(id self, SEL _cmd) {
    B5AModuleSize zero = {0, 0};
    if (MMOnDefaultOff(kB5AHideAVControls) && B5AIsAVModuleItem(self))
        return zero;
    if (b5aOrigPrototypeModuleSize)
        return ((B5AModuleSize (*)(id, SEL))
                b5aOrigPrototypeModuleSize)(self, _cmd);
    return zero;
}

static void B5ASensorAttributionsChanged(id self, SEL _cmd, void *arg) {
    if (MMOnDefaultOff(kB5AHideAVControls)) return; // 原包空实现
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
    if (instance)
        B5ASwizzleOnce(instance,
                       NSSelectorFromString(@"prototypeModuleSize"),
                       (IMP)B5APrototypeModuleSize,
                       &b5aOrigPrototypeModuleSize,
                       &b5aInstPrototypeModuleSize);
    Class pocket = objc_getClass("CCUIHeaderPocketView");
    if (pocket)
        B5ASwizzleOnce(pocket,
                       NSSelectorFromString(@"sensorAttributionsChanged:"),
                       (IMP)B5ASensorAttributionsChanged,
                       &b5aOrigSensorAttributions,
                       &b5aInstSensorAttributions);
}

#pragma mark - 入口

// 幂等;私有类晚加载补装:首次调用后自排重试(0.5/2/5/15s)+
// NSBundleDidLoadNotification 触发重装,每 hook installed 旗保证
// 不重复 swizzle、不打断 orig 链。无 ctor,不建 UIKit 对象。
void MMInstallBatch5A(void) {
    if (B5AIsSpringBoard()) {
        B5AInstallSwipeClear();
        B5AInstallRandomPasscode();
        B5AInstallNoMoreDisabled();
        B5AInstallNotiTapDelay();
        B5AInstallAlarmVibrate();
        B5AInstallHideAVControls();
    } else if (B5AIsMobileTimerd()) {
        B5AInstallAlarmVibrate();
    } else {
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MMInstallBatch5A();
                    }];
        for (NSNumber *delay in @[@0.5, @2, @5, @15])
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallBatch5A(); });
    });
}
