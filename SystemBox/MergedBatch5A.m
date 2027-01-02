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
#import <notify.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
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

// 门控直读兜底:MMOnDefaultOff 走 reload 快照+缓存,mobiletimerd
// 等进程读不到偏好文件/域时缓存会锁死默认关(闹钟在守护进程判
// 定,注销后 notify state 丢失、快照缺键即恒关)。快照说关时再
// 直读单键 notify state(2=开/1=显式关)与 CFPreferences 域显式
// 值;显式关两路都发关,不会被兜底顶回开。直读节流 2s,防
// setFrame 等热路径反复查域。
static BOOL B5AGateOn(NSString *key) {
    if (MMOnDefaultOff(key)) return YES;
    static NSMutableDictionary<NSString *, NSNumber *> *cache;
    static NSMutableDictionary<NSString *, NSNumber *> *stamps;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        stamps = [NSMutableDictionary dictionary];
    });
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    @synchronized (cache) {
        NSNumber *stamp = stamps[key];
        if (stamp && now - stamp.doubleValue < 2.0)
            return cache[key].boolValue;
        stamps[key] = @(now);
    }
    BOOL on = NO;
    // token 静态持有不 cancel:cancel 掉最后一个注册会销毁已发布
    // 的 notify state(与设置页/MMComputeGate 同一约定)。
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    static dispatch_once_t tokenOnce;
    dispatch_once(&tokenOnce, ^{
        tokens = [NSMutableDictionary dictionary];
    });
    int token = -1;
    @synchronized (tokens) {
        NSNumber *saved = tokens[key];
        if (saved) {
            token = saved.intValue;
        } else {
            NSString *name =
                [@"com.systembox.gate." stringByAppendingString:key];
            if (notify_register_check(name.UTF8String, &token) !=
                NOTIFY_STATUS_OK)
                token = -1;
            if (token != -1) tokens[key] = @(token);
        }
    }
    if (token != -1) {
        uint64_t state = 0;
        if (notify_get_state(token, &state) == NOTIFY_STATUS_OK &&
            state == 2)
            on = YES;
    }
    if (!on) {
        CFPreferencesAppSynchronize(CFSTR("com.systembox"));
        CFPropertyListRef value = CFPreferencesCopyAppValue(
            (__bridge CFStringRef)key, CFSTR("com.systembox"));
        if (value) {
            if (CFGetTypeID(value) == CFBooleanGetTypeID())
                on = CFBooleanGetValue((CFBooleanRef)value);
            else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
                int v = 0;
                CFNumberGetValue((CFNumberRef)value, kCFNumberIntType,
                                 &v);
                on = v != 0;
            }
            CFRelease(value);
        }
    }
    @synchronized (cache) { cache[key] = @(on); }
    return on;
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
// 原包 filter com.apple.springboard,无偏好:双钩
// _isPermanentlyBlocked + _isTemporarilyBlocked 恒 NO
// (原包字符串实锤)。用户要求:不显示 iPhone 不可用页、
// 输错多次输正确马上解锁不用等待,故临时+永久都钩,
// 两类 x 两组名全装(此前只装基类带下划线名时判定不进,
// 才会出现藏了提示底层仍锁)。
// 合并版失效点:只钩基类带下划线名,若实际实例是子类
// (SBUserAuthenticationController)且子类覆写、或 iOS16.5 判定
// 走公开名 isTemporarilyBlocked/isPermanentlyBlocked,基类钩子
// 根本不进。补装:两类 x 两组名,方法存在才装;orig 按
// (类,SEL) 查表,沿继承链找最近条目,关时精确走各自 orig。

typedef struct {
    Class cls;
    SEL sel;
    IMP orig;
    BOOL installed;
} B5ABlockedEntry;
static B5ABlockedEntry b5aBlockedEntries[16];
static NSInteger b5aBlockedEntryCount;

static BOOL B5ABlocked(id self, SEL _cmd) {
    if (B5AGateOn(kB5ANoMoreDisabled)) return NO;
    for (Class cls = object_getClass(self); cls;
         cls = class_getSuperclass(cls))
        for (NSInteger i = 0; i < b5aBlockedEntryCount; i++)
            if (b5aBlockedEntries[i].cls == cls &&
                b5aBlockedEntries[i].sel == _cmd &&
                b5aBlockedEntries[i].orig)
                return ((BOOL (*)(id, SEL))b5aBlockedEntries[i].orig)(
                    self, _cmd);
    return NO;
}

static void B5AInstallBlockedOn(Class cls, SEL sel) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    // 继承到已钩的基类实现:基类钩子已覆盖,再装会把 orig 记成
    // B5ABlocked 自身,关时自递归。跳过,查表沿继承链命中基类。
    if (method_getImplementation(method) == (IMP)B5ABlocked) return;
    for (NSInteger i = 0; i < b5aBlockedEntryCount; i++)
        if (b5aBlockedEntries[i].cls == cls &&
            b5aBlockedEntries[i].sel == sel) {
            if (!b5aBlockedEntries[i].installed)
                b5aBlockedEntries[i].installed = B5ASwizzleOnce(
                    cls, sel, (IMP)B5ABlocked,
                    &b5aBlockedEntries[i].orig,
                    &b5aBlockedEntries[i].installed);
            return;
        }
    if (b5aBlockedEntryCount >= 16) return;
    B5ABlockedEntry *entry =
        &b5aBlockedEntries[b5aBlockedEntryCount++];
    entry->cls = cls;
    entry->sel = sel;
    entry->installed = B5ASwizzleOnce(cls, sel, (IMP)B5ABlocked,
                                      &entry->orig, &entry->installed);
}


// 等待由失败计数累计触发:keybag 延迟认证,只藏 UI 不够。
// 钩失败记录入口:开时不累计/计数恒 0,正确密码立即解锁。
static IMP b5aOrigNoteFailed[4];
static void B5ANoteFailed0(id self, SEL _cmd) {
    if (B5AGateOn(kB5ANoMoreDisabled)) return;
    if (b5aOrigNoteFailed[0])
        ((void (*)(id, SEL))b5aOrigNoteFailed[0])(self, _cmd);
}
static void B5ANoteFailed1(id self, SEL _cmd, id arg) {
    if (B5AGateOn(kB5ANoMoreDisabled)) return;
    if (b5aOrigNoteFailed[1])
        ((void (*)(id, SEL, id))b5aOrigNoteFailed[1])(self, _cmd, arg);
}
static IMP b5aOrigSetFailedAttempts;
static void B5ASetFailedAttempts(id self, SEL _cmd, NSInteger n) {
    if (B5AGateOn(kB5ANoMoreDisabled)) n = 0;
    if (b5aOrigSetFailedAttempts)
        ((void (*)(id, SEL, NSInteger))b5aOrigSetFailedAttempts)(
            self, _cmd, n);
}
static IMP b5aOrigFailedAttempts;
static NSInteger B5AFailedAttempts(id self, SEL _cmd) {
    if (B5AGateOn(kB5ANoMoreDisabled)) return 0;
    return b5aOrigFailedAttempts
        ? ((NSInteger (*)(id, SEL))b5aOrigFailedAttempts)(self, _cmd)
        : 0;
}
static void B5AInstallFailedAttemptHooks(Class cls) {
    if (!cls) return;
    struct { const char *sel; IMP imp; IMP *orig; } hooks[] = {
        {"_noteFailedPasscodeAttempt", (IMP)B5ANoteFailed0,
         &b5aOrigNoteFailed[0]},
        {"noteFailedPasscodeAttempt", (IMP)B5ANoteFailed0,
         &b5aOrigNoteFailed[0]},
        {"_noteFailedAuthenticationAttempt", (IMP)B5ANoteFailed0,
         &b5aOrigNoteFailed[0]},
        {"noteFailedAuthenticationAttempt:", (IMP)B5ANoteFailed1,
         &b5aOrigNoteFailed[1]},
        {"_incrementFailedPasscodeAttempts", (IMP)B5ANoteFailed0,
         &b5aOrigNoteFailed[0]},
        {"setFailedPasscodeAttempts:", (IMP)B5ASetFailedAttempts,
         &b5aOrigSetFailedAttempts},
        {"failedPasscodeAttempts", (IMP)B5AFailedAttempts,
         &b5aOrigFailedAttempts},
        {"_failedPasscodeAttempts", (IMP)B5AFailedAttempts,
         &b5aOrigFailedAttempts},
    };
    for (NSUInteger i = 0; i < sizeof(hooks)/sizeof(hooks[0]); i++) {
        SEL sel = NSSelectorFromString(@(hooks[i].sel));
        Method m = class_getInstanceMethod(cls, sel);
        if (!m) continue;
        if (method_getImplementation(m) == hooks[i].imp) continue;
        static BOOL installed[8];
        // 每 selector 只装一次(两类共享 orig 槽,防串扰)
        if (installed[i]) continue;
        if (MMSwizzle(cls, sel, hooks[i].imp, hooks[i].orig))
            installed[i] = YES;
    }
}
static IMP b5aOrigRemainingTime;
static double B5ARemainingTime(id self, SEL _cmd) {
    if (B5AGateOn(kB5ANoMoreDisabled)) return 0;
    return b5aOrigRemainingTime
        ? ((double (*)(id, SEL))b5aOrigRemainingTime)(self, _cmd) : 0;
}
// 锁屏时主动清零失败计数与 blocked ivar:keybag 延迟由累计
// 失败触发,只藏判定不够,计数不清正确密码仍等 1 分钟。
static void B5AResetFailedAttempts(void) {
    if (!B5AGateOn(kB5ANoMoreDisabled)) return;
    for (NSString *name in @[@"SBUserAuthenticationController",
                             @"SBFUserAuthenticationController"]) {
        Class cls = objc_getClass(name.UTF8String);
        if (!cls) continue;
        id ctrl = nil;
        for (NSString *selName in @[@"sharedController", @"sharedInstance",
                                    @"sharedAuthenticationController"]) {
            SEL sel = NSSelectorFromString(selName);
            if ([cls respondsToSelector:sel]) {
                ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
                if (ctrl) break;
            }
        }
        if (!ctrl) continue;
        for (NSString *selName in @[@"setFailedPasscodeAttempts:",
                                    @"_setFailedPasscodeAttempts:",
                                    @"resetFailedPasscodeAttempts",
                                    @"_resetFailedPasscodeAttempts"]) {
            SEL sel = NSSelectorFromString(selName);
            if (![ctrl respondsToSelector:sel]) continue;
            if ([selName hasSuffix:@":"])
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(ctrl, sel, 0);
            else
                ((void (*)(id, SEL))objc_msgSend)(ctrl, sel);
        }
        Class c = [ctrl class];
        while (c && c != [NSObject class]) {
            unsigned int count = 0;
            Ivar *ivars = class_copyIvarList(c, &count);
            for (unsigned int i = 0; i < count; i++) {
                NSString *ivarName = @(ivar_getName(ivars[i]) ?: "");
                NSString *lower = ivarName.lowercaseString;
                if (![lower containsString:@"failed"] &&
                    ![lower containsString:@"blocked"]) continue;
                const char *type = ivar_getTypeEncoding(ivars[i]);
                if (!type) continue;
                ptrdiff_t offset = ivar_getOffset(ivars[i]);
                void *addr = (void *)((char *)(__bridge void *)ctrl + offset);
                if (type[0] == '@') {
                    @try { object_setIvar(ctrl, ivars[i], nil); }
                    @catch (__unused NSException *e) {}
                } else if (strchr("cCsSiIlLqQ", type[0])) {
                    memset(addr, 0, 8);
                } else if (type[0] == 'B') {
                    *(BOOL *)addr = NO;
                }
            }
            if (ivars) free(ivars);
            c = class_getSuperclass(c);
        }
    }
}
static IMP b5aOrigLockUIForReset;
static void B5ALockUIForReset(id self, SEL _cmd, NSInteger source,
                              NSDictionary *options) {
    if (b5aOrigLockUIForReset)
        ((void (*)(id, SEL, NSInteger, NSDictionary *))b5aOrigLockUIForReset)(
            self, _cmd, source, options);
    B5AResetFailedAttempts();
}
static void B5AInstallNoMoreDisabled(void) {
    Class lockManager = objc_getClass("SBLockScreenManager");
    if (lockManager)
        MMSwizzle(lockManager, @selector(lockUIFromSource:withOptions:),
                  (IMP)B5ALockUIForReset, &b5aOrigLockUIForReset);
    B5AResetFailedAttempts();
    for (NSString *name in @[@"SBFUserAuthenticationController",
                             @"SBUserAuthenticationController"]) {
        Class cls = objc_getClass(name.UTF8String);
        if (!cls) continue;
        for (NSString *selName in @[@"_isPermanentlyBlocked",
                                    @"isPermanentlyBlocked",
                                    @"_isTemporarilyBlocked",
                                    @"isTemporarilyBlocked",
                                    @"_blockedUntilDate",
                                    @"blockedUntilDate"])
            B5AInstallBlockedOn(cls, NSSelectorFromString(selName));
        for (NSString *selName in @[@"remainingBlockedTime",
                                    @"_remainingBlockedTime",
                                    @"timeUntilUnblocked",
                                    @"_timeUntilUnblocked",
                                    @"blockedTimeRemaining"]) {
            SEL sel = NSSelectorFromString(selName);
            Method m = class_getInstanceMethod(cls, sel);
            if (m && method_getImplementation(m) != (IMP)B5ARemainingTime)
                MMSwizzle(cls, sel, (IMP)B5ARemainingTime,
                          &b5aOrigRemainingTime);
        }
        B5AInstallFailedAttemptHooks(cls);
    }
}

#pragma mark - 4. NotiTapDelay
// 原包 filter com.apple.springboard,无偏好,1 钩子:
// NCNotificationShortLookView setFrame:(CGRect) orig 后,恰走五级
// superview,该祖先的 class 与 SBNotificationBannerWindow 精确相等
// 时 setUserInteractionEnabled:NO,0.5s 后主队列无条件 YES。
// 合并版失效点:同批通知功能(多行/分组计数/精确时间等)改动
// 横幅层级后恰五级不再命中横幅窗;且 setFrame 可能在入窗前
// 调用。改全祖先链找横幅窗(精确类或其子类),并补
// didMoveToWindow 触发;generation 防旧定时器在后续 setFrame
// 续禁期间提前恢复(0.5s 从最后一次布局起算)。

static IMP b5aOrigShortLookSetFrame, b5aOrigShortLookDidMoveToWindow;
static BOOL b5aInstShortLookSetFrame, b5aInstShortLookDidMoveToWindow;
static char kB5ANotiTapGenerationKey;

static void B5ANotiTapDisableIfBanner(UIView *view) {
    if (!B5AGateOn(kB5ANotiTapDelay)) return;
    Class banner = objc_getClass("SBNotificationBannerWindow");
    if (!banner) return;
    BOOL inBanner = NO;
    for (UIView *ancestor = view.superview; ancestor;
         ancestor = ancestor.superview)
        if ([ancestor isKindOfClass:banner]) {
            inBanner = YES;
            break;
        }
    if (!inBanner && view.window &&
        [view.window isKindOfClass:banner])
        inBanner = YES;
    if (!inBanner) return;
    // 照原版语义:每次 setFrame/didMoveToWindow 命中横幅窗都
    // 立即禁交互,0.5s 后无条件恢复。不得去重/续期判定:
    // 横幅呈现动画中系统会重置 userInteractionEnabled,去重后
    // 首次禁用被系统覆盖、0.5s 内仍可点(防误触无效实锤);
    // 原版靠动画期反复 setFrame 反复禁用,首个定时器 0.5s
    // 到期恢复,横幅自动消失不受影响。
    view.userInteractionEnabled = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        view.userInteractionEnabled = YES;
    });
    // 横幅自动消失:原生定时被同批通知改动/交互禁用打断后
    // 横幅常驻不消失(实锤)。入窗起 5s 后若仍在横幅窗,
    // 逐个试原生 dismiss 入口(window/rootVC),都不响应则
    // 上滑动画后隐藏横幅窗内容兜底。generation 防旧横幅
    // 定时器误关新横幅:setFrame 反复触发只认首次入窗。
    NSNumber *genNum = objc_getAssociatedObject(
        view, &kB5ANotiTapGenerationKey);
    if (genNum) return;
    static NSUInteger b5aBannerGen;
    NSUInteger gen = ++b5aBannerGen;
    objc_setAssociatedObject(view, &kB5ANotiTapGenerationKey,
        @(gen), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *v = weakView;
        if (!v || !v.window) return;
        if ([objc_getAssociatedObject(v,
                &kB5ANotiTapGenerationKey) unsignedIntegerValue] != gen)
            return;
        Class bannerCls = objc_getClass("SBNotificationBannerWindow");
        if (!bannerCls || ![v.window isKindOfClass:bannerCls]) return;
        NSArray<NSString *> *sels = @[
            @"_dismissBannerAnimated:", @"dismissBannerAnimated:",
            @"_dismissCurrentBannerAnimated:",
            @"dismissCurrentBannerAnimated:",
            @"_dismissBanner", @"dismissBanner",
            @"dismissCurrentBanner", @"_dismissCurrentBanner",
        ];
        NSMutableArray *targets = [NSMutableArray array];
        [targets addObject:v.window];
        if (v.window.rootViewController)
            [targets addObject:v.window.rootViewController];
        for (id target in targets) {
            for (NSString *name in sels) {
                SEL sel = NSSelectorFromString(name);
                if (![target respondsToSelector:sel]) continue;
                @try {
                    if ([name hasSuffix:@":"])
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(
                            target, sel, YES);
                    else
                        ((void (*)(id, SEL))objc_msgSend)(target, sel);
                } @catch (__unused NSException *e) {}
                return;
            }
        }
        // 兜底:上滑移出后隐藏,下次入窗由系统重排
        UIView *bannerView = v;
        while (bannerView.superview &&
               bannerView.superview != v.window)
            bannerView = bannerView.superview;
        [UIView animateWithDuration:0.35 animations:^{
            bannerView.transform = CGAffineTransformMakeTranslation(
                0, -bannerView.bounds.size.height - 60);
            bannerView.alpha = 0;
        } completion:^(__unused BOOL finished) {
            bannerView.hidden = YES;
            bannerView.transform = CGAffineTransformIdentity;
            bannerView.alpha = 1;
        }];
    });
}

static void B5AShortLookSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    if (b5aOrigShortLookSetFrame)
        ((void (*)(id, SEL, CGRect))b5aOrigShortLookSetFrame)(
            self, _cmd, frame);
    B5ANotiTapDisableIfBanner(self);
}
static void B5AShortLookDidMoveToWindow(UIView *self, SEL _cmd) {
    if (b5aOrigShortLookDidMoveToWindow)
        ((void (*)(id, SEL))b5aOrigShortLookDidMoveToWindow)(self,
                                                             _cmd);
    if (self.window) B5ANotiTapDisableIfBanner(self);
    else objc_setAssociatedObject(self, &kB5ANotiTapGenerationKey,
                                  nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void B5AInstallNotiTapDelay(void) {
    Class cls = objc_getClass("NCNotificationShortLookView");
    if (!cls) return;
    B5ASwizzleOnce(cls, @selector(setFrame:),
                   (IMP)B5AShortLookSetFrame,
                   &b5aOrigShortLookSetFrame, &b5aInstShortLookSetFrame);
    B5ASwizzleOnce(cls, @selector(didMoveToWindow),
                   (IMP)B5AShortLookDidMoveToWindow,
                   &b5aOrigShortLookDidMoveToWindow,
                   &b5aInstShortLookDidMoveToWindow);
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
// 闹钟判定在 mobiletimerd:快照/缓存门控在守护进程可能恒关
// (ctor 时偏好未就绪、prefschanged 通知守护进程收不到),
// 表现为开关开了闹钟仍不震。should* 调用不频繁,每次直读
// 偏好文件候选路径+CFPreferences 域+notify 显式状态,不走
// 缓存;显式关任一路都关,缺键默认关。
static BOOL B5AAlarmGateOn(void) {
    for (NSString *path in @[
            @"/var/jb/var/mobile/Library/Preferences/"
             "com.systembox.plist",
            @"/var/mobile/Library/Preferences/com.systembox.plist"]) {
        id dict = [NSDictionary dictionaryWithContentsOfFile:path];
        id v = [dict isKindOfClass:[NSDictionary class]]
            ? dict[kB5AAlarmVibrate] : nil;
        if ([v isKindOfClass:[NSNumber class]] ||
            [v isKindOfClass:[NSString class]])
            return [v boolValue];
    }
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)kB5AAlarmVibrate,
        CFSTR("com.systembox"));
    if (value) {
        BOOL on = NO;
        if (CFGetTypeID(value) == CFBooleanGetTypeID())
            on = CFBooleanGetValue((CFBooleanRef)value);
        else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            int v = 0;
            CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &v);
            on = v != 0;
        }
        CFRelease(value);
        return on;
    }
    return B5AGateOn(kB5AAlarmVibrate);
}
static BOOL B5AShouldVibrateOnRing(id self, SEL _cmd) {
    if (!B5AAlarmGateOn()) {
        b5aAlarmType13 = NO;
    } else if (b5aAlarmType13) {
        return YES; // 不清旗
    }
    return b5aOrigShouldVibrateOnRing
        ? ((BOOL (*)(id, SEL))b5aOrigShouldVibrateOnRing)(self, _cmd)
        : NO;
}
static BOOL B5AShouldVibrateForSwitch(id self, SEL _cmd) {
    BOOL forced = B5AAlarmGateOn() && b5aAlarmType13;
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

static BOOL B5AIsAVName(NSString *name) {
    return [name isEqualToString:@"RPCCAudioSettingsModule"] ||
           [name isEqualToString:@"RPCCVideoSettingsModule"] ||
           [name isEqualToString:@"RPVideoEffectsModule"];
}
static BOOL B5AIsAVModuleItem(id item) {
    if (!item) return NO;
    @try {
        // 原包唯一路径:[item module] 类名精确匹配。
        id module = B5AProp(item, @"module");
        if (module && B5AIsAVName(NSStringFromClass([module class])))
            return YES;
        // 合并版兜底:prototypeModuleSize 的 self 可能是 module
        // 本身(无 module 属性),或 iOS16.5 module 类名/实例
        // 标识与原包预期不一致时原路径恒 NO。补自身类名与
        // identifier/moduleIdentifier 精确/包含判定,只在开关
        // 开时参与过滤,误伤面限于 AV 命名模块。
        if (B5AIsAVName(NSStringFromClass([item class]))) return YES;
        for (NSString *key in @[@"moduleIdentifier", @"identifier"]) {
            id identifier = B5AProp(item, key);
            if (![identifier isKindOfClass:[NSString class]]) continue;
            if (B5AIsAVName(identifier) ||
                [identifier containsString:@"AudioSettingsModule"] ||
                [identifier containsString:@"VideoSettingsModule"] ||
                [identifier containsString:@"VideoEffectsModule"])
                return YES;
        }
        if (module) {
            for (NSString *key in @[@"moduleIdentifier",
                                    @"identifier"]) {
                id identifier = B5AProp(module, key);
                if ([identifier isKindOfClass:[NSString class]] &&
                    ([identifier
                         containsString:@"AudioSettingsModule"] ||
                     [identifier
                         containsString:@"VideoSettingsModule"] ||
                     [identifier containsString:@"VideoEffectsModule"]))
                    return YES;
            }
        }
        return NO;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static id B5AFilterModuleInstances(id result) {
    if (!B5AGateOn(kB5AHideAVControls)) return result;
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
    if (B5AGateOn(kB5AHideAVControls) && B5AIsAVModuleItem(self))
        return zero;
    if (b5aOrigPrototypeModuleSize)
        return ((B5AModuleSize (*)(id, SEL))
                b5aOrigPrototypeModuleSize)(self, _cmd);
    return zero;
}

static void B5ASensorAttributionsChanged(id self, SEL _cmd, void *arg) {
    if (B5AGateOn(kB5AHideAVControls)) return; // 原包空实现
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

// 四功能关键钩子是否已装齐(晚加载补装的停条件)。
static BOOL B5AFourFeaturesInstalled(void) {
    if (B5AIsMobileTimerd())
        return b5aInstSanitize && b5aInstShouldVibrateOnRing &&
               b5aInstShouldVibrateForSwitch;
    if (!B5AIsSpringBoard()) return YES;
    return b5aBlockedEntryCount > 0 && b5aInstShortLookSetFrame &&
           b5aInstSanitize && b5aInstModuleInstances &&
           b5aInstEnabledModuleInstances &&
           b5aInstPrototypeModuleSize && b5aInstSensorAttributions;
}

// dyld 新镜像加载回调:原包靠 filter bundle
// (ControlCenterUI/ReplayKit 等)在类所在框架加载时注入,
// ctor 时类必在;合并宿主 plist 无这些 bundle,ctor+15s 重试
// 窗口外首次打开控制中心/闹钟才加载框架时钩子永远缺席。
// add-image 回调在 dyld 锁内,只投递主队列合并重装。
static void B5ADyldAddImage(const struct mach_header *header,
                            intptr_t slide) {
    (void)header;
    (void)slide;
    if (B5AFourFeaturesInstalled()) return;
    static volatile int32_t scheduled;
    if (!__sync_bool_compare_and_swap(&scheduled, 0, 1)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        scheduled = 0;
        MMInstallBatch5A();
    });
}

// 幂等;私有类晚加载补装:首次调用后自排重试(0.5/2/5/15s)+
// NSBundleDidLoadNotification + dyld add-image 触发重装,每
// hook installed 旗保证不重复 swizzle、不打断 orig 链。
// 无 ctor,不建 UIKit 对象。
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
        _dyld_register_func_for_add_image(B5ADyldAddImage);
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
