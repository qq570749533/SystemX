// Batch5A 并入实现(按原包二进制逐钩子逆向对齐):
//  LockScreenHelper 0.0.1-21 仅两项:右滑清通知(灵敏度默认350)
//    + 密码随机位置;其余原功能不在本批次范围。
//  NoMoreDisabled 1.0.4 / NotiTapDelay 1.2 / AlarmVibrate 1.0 /
//  HideAVControls 1.1。
// 开关默认关 MMOnDefaultOff,关时走 orig 恢复原生;数值 MMNumber。
// 私有类 objc_getClass 动态查找,不硬链私有框架(ToneLibrary 仅
// dlopen 触发类注册)。签名按原包真实类型声明,标量/结构体不写 id。
// 除 NoMoreDisabled 做 return-type encoding 门控外(见第 3 节),
// 不做原包没有的签名 encoding 校验拒装(原包 MSHookMessageEx
// 无条件装);对象属性读取保留返回类型校验,防标量当 id retain 崩。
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
#import "SBXProbe.h"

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
// 输错多次输正确马上解锁不用等待,故临时+永久都钩。
// 两类(SBF/SBUserAuthenticationController)x 全部候选名都装,
// orig 按 (类,SEL) 查表、沿继承链找最近条目;继承命中已钩
// 实现时跳过(基类钩子已覆盖,再装 orig 会记成钩子自身、关时
// 自递归)。失败/remaining 同样 per-(cls,sel) 表,不再共享
// orig 槽/全局 installed 旗(首类装上后第二类被跳过、orig
// 串扰实锤)。
// return-type encoding 门控(跳过 rnNoORV 前缀):blocked 四名
// 仅 B/c 装 BOOL 钩子;blockedUntilDate 两名仅 @ 装 id 钩子
// (开 nil、关 orig,此前塞 BOOL 表关时指针截断);remaining
// 五名 d 装 double 钩子、q/l/i 装 NSInteger 钩子,其余不装。
// 失败入口:noteFailed 开时吞掉、setFailed(n>0) 开时强制 0,
// 随后 dispatch_async 主队列清零(此前只在锁屏后清,输错后
// 计数不清、正确密码仍等)。ivar 清理按类型大小 memset 标量,
// 对象 ivar 不碰(此前 memset 8 写穿小标量、对象置 nil 误杀)。
// 探针带序号:install 每 cls/sel encoding/结果、blocked/
// remaining 命中 orig 值、noteFailed/setFailed、reset 单例与
// ivar 名/类型/清前值。install/reset 重复内容去重防刷爆环形
// 日志,事件行每行带序号全记。

static volatile int32_t b5aProbeSeq;
static void B5AProbe(NSString *tag, NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
static void B5AProbe(NSString *tag, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message =
        [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    int32_t seq = __sync_add_and_fetch(&b5aProbeSeq, 1);
    SBXProbeLog(tag, [NSString stringWithFormat:@"#%d %@",
                                                (int)seq, message]);
}
// 同 key 只记一次(install 结果/didMove window 类等重复行)。
static void B5AProbeOnce(NSString *key, NSString *tag,
                         NSString *format, ...) NS_FORMAT_FUNCTION(3, 4);
static void B5AProbeOnce(NSString *key, NSString *tag,
                         NSString *format, ...) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });
    @synchronized (seen) {
        if ([seen containsObject:key]) return;
        if (seen.count > 512) [seen removeAllObjects];
        [seen addObject:key];
    }
    va_list args;
    va_start(args, format);
    NSString *message =
        [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    B5AProbe(tag, @"%@", message);
}

typedef struct {
    Class cls;
    SEL sel;
    IMP orig;
    BOOL installed;
} B5ANoMoreEntry;
// 两类 x (blocked4+date2+remaining5+失败8)=38 上限,留余量。
static B5ANoMoreEntry b5aNoMoreEntries[64];
static volatile NSInteger b5aNoMoreEntryCount;

// 在途栈:子类覆写且 orig 调 super 时,基类钩子以子类 self
// 再入,查表若又命中子类条目会自递归;跳过本线程已在途的
// (self,sel,cls) 条目,取上一级 orig。
static __thread struct { void *self; SEL sel; Class cls; }
    b5aNoMoreStack[32];
static __thread int b5aNoMoreStackDepth;
static IMP B5ANoMoreOrig(id self, SEL _cmd, Class *entryClsOut) {
    if (entryClsOut) *entryClsOut = Nil;
    NSInteger count = b5aNoMoreEntryCount;
    for (Class cls = object_getClass(self); cls;
         cls = class_getSuperclass(cls)) {
        BOOL inFlight = NO;
        for (int i = 0; i < b5aNoMoreStackDepth; i++)
            if (b5aNoMoreStack[i].self == (__bridge void *)self &&
                b5aNoMoreStack[i].sel == _cmd &&
                b5aNoMoreStack[i].cls == cls)
                inFlight = YES;
        if (inFlight) continue;
        for (NSInteger i = 0; i < count; i++)
            if (b5aNoMoreEntries[i].cls == cls &&
                b5aNoMoreEntries[i].sel == _cmd &&
                b5aNoMoreEntries[i].orig) {
                if (entryClsOut) *entryClsOut = cls;
                return b5aNoMoreEntries[i].orig;
            }
    }
    return NULL;
}
static BOOL B5ANoMorePush(id self, SEL _cmd, Class entryCls) {
    if (!entryCls || b5aNoMoreStackDepth >= 32) return NO;
    b5aNoMoreStack[b5aNoMoreStackDepth].self =
        (__bridge void *)self;
    b5aNoMoreStack[b5aNoMoreStackDepth].sel = _cmd;
    b5aNoMoreStack[b5aNoMoreStackDepth].cls = entryCls;
    b5aNoMoreStackDepth++;
    return YES;
}
static void B5ANoMorePop(BOOL pushed) {
    if (pushed && b5aNoMoreStackDepth > 0) b5aNoMoreStackDepth--;
}

// 返回类型字符:跳过 rnNoORV 前缀,无 encoding 返回 0。
static char B5AReturnType(Method method) {
    const char *enc = method ? method_getTypeEncoding(method) : NULL;
    if (!enc) return 0;
    while (*enc && strchr("rnNoORV", *enc)) enc++;
    return *enc;
}

static void B5AResetFailedAttempts(void);
static void B5AScheduleResetFailedAttempts(void) {
    // 合并同一轮多入口触发,避免重复清零;异步避开认证失败
    // 处理中途重入 setter/ivar。
    static volatile int32_t scheduled;
    if (!__sync_bool_compare_and_swap(&scheduled, 0, 1)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        scheduled = 0;
        B5AResetFailedAttempts();
    });
}

static BOOL B5ABlocked(id self, SEL _cmd) {
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    BOOL origValue = orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
    B5ANoMorePop(pushed);
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"blocked hit cls=%@ sel=%@ orig=%d gate=%d return=%d",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd), origValue, on,
             on ? NO : origValue);
    return on ? NO : origValue;
}
static id B5ABlockedUntilDate(id self, SEL _cmd) {
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    id origValue = orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
    B5ANoMorePop(pushed);
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"blocked hit cls=%@ sel=%@ orig=%@ gate=%d return=%@",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd), origValue ?: @"nil", on,
             on ? @"nil" : (origValue ?: @"nil"));
    return on ? nil : origValue;
}
static double B5ARemainingTimeDouble(id self, SEL _cmd) {
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    double origValue =
        orig ? ((double (*)(id, SEL))orig)(self, _cmd) : 0;
    B5ANoMorePop(pushed);
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"remaining hit cls=%@ sel=%@ orig=%.3f gate=%d "
             @"return=%.3f",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd), origValue, on,
             on ? 0.0 : origValue);
    return on ? 0 : origValue;
}
static NSInteger B5ARemainingTimeInt(id self, SEL _cmd) {
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    NSInteger origValue =
        orig ? ((NSInteger (*)(id, SEL))orig)(self, _cmd) : 0;
    B5ANoMorePop(pushed);
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"remaining hit cls=%@ sel=%@ orig=%ld gate=%d "
             @"return=%ld",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd), (long)origValue, on,
             (long)(on ? 0 : origValue));
    return on ? 0 : origValue;
}
static void B5ANoteFailed0(id self, SEL _cmd) {
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"noteFailed cls=%@ sel=%@ gate=%d action=%@",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd), on,
             on ? @"swallow+reset" : @"orig");
    if (on) {
        B5AScheduleResetFailedAttempts();
        return;
    }
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    B5ANoMorePop(pushed);
}
static void B5ANoteFailed1(id self, SEL _cmd, id arg) {
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"noteFailed cls=%@ sel=%@ argCls=%@ gate=%d action=%@",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd),
             arg ? NSStringFromClass(object_getClass(arg)) : @"nil",
             on, on ? @"swallow+reset" : @"orig");
    if (on) {
        B5AScheduleResetFailedAttempts();
        return;
    }
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
    B5ANoMorePop(pushed);
}
static void B5ASetFailedAttempts(id self, SEL _cmd, NSInteger n) {
    BOOL on = B5AGateOn(kB5ANoMoreDisabled);
    B5AProbe(@"nomoredisabled",
             @"setFailed cls=%@ sel=%@ n=%ld gate=%d action=%@",
             NSStringFromClass(object_getClass(self)),
             NSStringFromSelector(_cmd), (long)n, on,
             on ? (n > 0 ? @"force0+reset" : @"force0") : @"orig");
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    if (orig)
        ((void (*)(id, SEL, NSInteger))orig)(self, _cmd,
                                             on ? 0 : n);
    B5ANoMorePop(pushed);
    if (on && n > 0) B5AScheduleResetFailedAttempts();
}
static NSInteger B5AFailedAttempts(id self, SEL _cmd) {
    if (B5AGateOn(kB5ANoMoreDisabled)) return 0;
    Class entryCls = Nil;
    IMP orig = B5ANoMoreOrig(self, _cmd, &entryCls);
    BOOL pushed = B5ANoMorePush(self, _cmd, entryCls);
    NSInteger value =
        orig ? ((NSInteger (*)(id, SEL))orig)(self, _cmd) : 0;
    B5ANoMorePop(pushed);
    return value;
}

// kind 决定允许的返回类型与钩子 IMP;remaining 按 ret 分流。
typedef NS_ENUM(NSInteger, B5ANoMoreKind) {
    B5ANoMoreBlockedBool,
    B5ANoMoreBlockedDate,
    B5ANoMoreRemaining,
    B5ANoMoreNoteFailed0,
    B5ANoMoreNoteFailed1,
    B5ANoMoreSetFailed,
    B5ANoMoreFailedAttempts,
};
static void B5AInstallNoMoreHook(Class cls, NSString *selName,
                                 B5ANoMoreKind kind) {
    if (!cls) return;
    SEL sel = NSSelectorFromString(selName);
    Method method = class_getInstanceMethod(cls, sel);
    NSString *clsName = NSStringFromClass(cls);
    if (!method) {
        B5AProbeOnce(
            [NSString stringWithFormat:@"install %@ %@ no-method",
                                       clsName, selName],
            @"nomoredisabled", @"install cls=%@ sel=%@ enc=- "
            @"result=no-method", clsName, selName);
        return;
    }
    const char *enc = method_getTypeEncoding(method);
    char ret = B5AReturnType(method);
    IMP imp = NULL;
    const char *allowed = NULL;
    switch (kind) {
        case B5ANoMoreBlockedBool:
            imp = (IMP)B5ABlocked; allowed = "Bc"; break;
        case B5ANoMoreBlockedDate:
            imp = (IMP)B5ABlockedUntilDate; allowed = "@"; break;
        case B5ANoMoreRemaining:
            if (ret == 'd') imp = (IMP)B5ARemainingTimeDouble;
            else if (ret && strchr("qli", ret))
                imp = (IMP)B5ARemainingTimeInt;
            allowed = "dqli"; break;
        case B5ANoMoreNoteFailed0:
            imp = (IMP)B5ANoteFailed0; allowed = "v"; break;
        case B5ANoMoreNoteFailed1:
            imp = (IMP)B5ANoteFailed1; allowed = "v"; break;
        case B5ANoMoreSetFailed:
            imp = (IMP)B5ASetFailedAttempts; allowed = "v"; break;
        case B5ANoMoreFailedAttempts:
            imp = (IMP)B5AFailedAttempts; allowed = "qli"; break;
    }
    if (!imp || !ret || !strchr(allowed, ret)) {
        B5AProbeOnce(
            [NSString stringWithFormat:@"install %@ %@ enc=%s skip",
                                       clsName, selName, enc ?: "-"],
            @"nomoredisabled",
            @"install cls=%@ sel=%@ enc=%s ret=%c result=skip-encoding",
            clsName, selName, enc ?: "-", ret ?: '?');
        return;
    }
    NSInteger count = b5aNoMoreEntryCount;
    B5ANoMoreEntry *entry = NULL;
    for (NSInteger i = 0; i < count; i++)
        if (b5aNoMoreEntries[i].cls == cls &&
            b5aNoMoreEntries[i].sel == sel) {
            entry = &b5aNoMoreEntries[i];
            break;
        }
    if (entry && entry->installed) {
        B5AProbeOnce(
            [NSString stringWithFormat:@"install %@ %@ enc=%s ok",
                                       clsName, selName, enc ?: "-"],
            @"nomoredisabled",
            @"install cls=%@ sel=%@ enc=%s ret=%c result=already",
            clsName, selName, enc ?: "-", ret);
        return;
    }
    if (!entry && method_getImplementation(method) == imp) {
        // 继承命中已钩实现:基类条目沿继承链覆盖,跳过防递归。
        B5AProbeOnce(
            [NSString stringWithFormat:@"install %@ %@ enc=%s inh",
                                       clsName, selName, enc ?: "-"],
            @"nomoredisabled",
            @"install cls=%@ sel=%@ enc=%s ret=%c "
            @"result=skip-inherited-hooked",
            clsName, selName, enc ?: "-", ret);
        return;
    }
    if (!entry) {
        if (count >= 64) {
            B5AProbeOnce(
                [NSString stringWithFormat:@"install %@ %@ full",
                                           clsName, selName],
                @"nomoredisabled",
                @"install cls=%@ sel=%@ enc=%s ret=%c result=table-full",
                clsName, selName, enc ?: "-", ret);
            return;
        }
        entry = &b5aNoMoreEntries[count];
        entry->cls = cls;
        entry->sel = sel;
        entry->orig = NULL;
        entry->installed = NO;
        __sync_synchronize();
        b5aNoMoreEntryCount = count + 1;
    }
    BOOL ok = B5ASwizzleOnce(cls, sel, imp, &entry->orig,
                             &entry->installed);
    B5AProbeOnce(
        [NSString stringWithFormat:@"install %@ %@ enc=%s %@",
                                   clsName, selName, enc ?: "-",
                                   ok ? @"ok" : @"fail"],
        @"nomoredisabled",
        @"install cls=%@ sel=%@ enc=%s ret=%c result=%@",
        clsName, selName, enc ?: "-", ret,
        ok ? @"installed" : @"swizzle-failed");
}

// 标量 ivar 类型大小;对象/结构体/指针等返回 0(不碰)。
static size_t B5AScalarIvarSize(char type) {
    switch (type) {
        case 'c': case 'C': case 'B': return 1;
        case 's': case 'S': return 2;
        case 'i': case 'I': case 'f': return 4;
        case 'l': case 'L': case 'q': case 'Q': case 'd': return 8;
        default: return 0;
    }
}
static NSString *B5AIvarPreValue(id ctrl, Ivar ivar, const char *type,
                                 void *addr) {
    switch (type[0]) {
        case 'B': return [NSString stringWithFormat:@"%d",
                                                    *(BOOL *)addr];
        case 'c': return [NSString stringWithFormat:@"%d",
                                                    *(int8_t *)addr];
        case 'C': return [NSString stringWithFormat:@"%u",
                                                    *(uint8_t *)addr];
        case 's': return [NSString stringWithFormat:@"%d",
                                                    *(int16_t *)addr];
        case 'S': return [NSString stringWithFormat:@"%u",
                                                    *(uint16_t *)addr];
        case 'i': return [NSString stringWithFormat:@"%d",
                                                    *(int32_t *)addr];
        case 'I': return [NSString stringWithFormat:@"%u",
                                                    *(uint32_t *)addr];
        case 'f': return [NSString stringWithFormat:@"%.3f",
                                                    *(float *)addr];
        case 'd': return [NSString stringWithFormat:@"%.3f",
                                                    *(double *)addr];
        case 'l': case 'q':
            return [NSString stringWithFormat:@"%lld",
                                              *(long long *)addr];
        case 'L': case 'Q':
            return [NSString stringWithFormat:@"%llu",
                                              *(unsigned long long *)addr];
        case '@': case '#': {
            void *raw = *(void **)addr;
            if (!raw) return @"nil";
            if ((uintptr_t)raw < 0x10000)
                return [NSString stringWithFormat:@"ptr=%p", raw];
            __unsafe_unretained id value = (__bridge id)raw;
            @try {
                return [NSString stringWithFormat:@"<%@ %p>",
                        NSStringFromClass(object_getClass(value)),
                        raw];
            } @catch (__unused NSException *e) {
                return [NSString stringWithFormat:@"ptr=%p", raw];
            }
        }
        default: (void)ctrl; (void)ivar; return @"?";
    }
}

// 清零失败计数与 blocked 标量 ivar:keybag 延迟由累计失败
// 触发,只藏判定不够。setter 先行,再按类型大小 memset 标量;
// 对象 ivar 只记录不清。探针 detail 内容不变时去重(安装重试/
// bundle 加载反复调用不刷爆),值变化必记。
static void B5AResetFailedAttempts(void) {
    if (!B5AGateOn(kB5ANoMoreDisabled)) {
        B5AProbeOnce(@"reset gate-off", @"nomoredisabled",
                     @"reset gate=0 action=skip");
        return;
    }
    NSMutableString *detail = [NSMutableString stringWithString:@"reset"];
    NSMutableSet<NSValue *> *seenCtrls = [NSMutableSet set];
    for (NSString *name in @[@"SBUserAuthenticationController",
                             @"SBFUserAuthenticationController"]) {
        Class cls = objc_getClass(name.UTF8String);
        if (!cls) {
            [detail appendFormat:@" | %@ cls=nil", name];
            continue;
        }
        id ctrl = nil;
        NSString *via = nil;
        for (NSString *selName in @[@"sharedController", @"sharedInstance",
                                    @"sharedAuthenticationController"]) {
            SEL sel = NSSelectorFromString(selName);
            if ([cls respondsToSelector:sel]) {
                ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
                if (ctrl) { via = selName; break; }
            }
        }
        if (!ctrl) {
            [detail appendFormat:@" | %@ singleton=nil", name];
            continue;
        }
        NSValue *ptr = [NSValue valueWithPointer:(__bridge void *)ctrl];
        if ([seenCtrls containsObject:ptr]) {
            [detail appendFormat:@" | %@ singleton=%@ via=%@ dup-skip",
             name, NSStringFromClass(object_getClass(ctrl)), via];
            continue;
        }
        [seenCtrls addObject:ptr];
        [detail appendFormat:@" | %@ singleton=%@ via=%@", name,
         NSStringFromClass(object_getClass(ctrl)), via];
        // 先快照 ivar 清前值(setter 可能已清零,快照在 setter 前)。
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
                size_t size = B5AScalarIvarSize(type[0]);
                BOOL inBounds = offset >= 0 &&
                    (size_t)offset + (size ? size : sizeof(void *)) <=
                        class_getInstanceSize([ctrl class]);
                void *addr =
                    (void *)((char *)(__bridge void *)ctrl + offset);
                [detail appendFormat:
                    @" ivar=%@.%@ type=%s pre=%@ action=%@",
                    NSStringFromClass(c), ivarName, type,
                    inBounds ? B5AIvarPreValue(ctrl, ivars[i], type, addr)
                             : @"oob",
                    !inBounds ? @"skip-oob"
                        : size ? [NSString stringWithFormat:
                                      @"memset%zu", size]
                        : (type[0] == '@' || type[0] == '#')
                            ? @"skip-object" : @"skip-other"];
            }
            if (ivars) free(ivars);
            c = class_getSuperclass(c);
        }
        for (NSString *selName in @[@"setFailedPasscodeAttempts:",
                                    @"_setFailedPasscodeAttempts:",
                                    @"resetFailedPasscodeAttempts",
                                    @"_resetFailedPasscodeAttempts"]) {
            SEL sel = NSSelectorFromString(selName);
            if (![ctrl respondsToSelector:sel]) continue;
            [detail appendFormat:@" setter=%@", selName];
            if ([selName hasSuffix:@":"])
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(ctrl, sel, 0);
            else
                ((void (*)(id, SEL))objc_msgSend)(ctrl, sel);
        }
        c = [ctrl class];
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
                size_t size = B5AScalarIvarSize(type[0]);
                if (!size) continue; // 对象/其它 ivar 不碰
                ptrdiff_t offset = ivar_getOffset(ivars[i]);
                if (offset < 0 ||
                    (size_t)offset + size >
                        class_getInstanceSize([ctrl class]))
                    continue;
                memset((char *)(__bridge void *)ctrl + offset, 0, size);
            }
            if (ivars) free(ivars);
            c = class_getSuperclass(c);
        }
    }
    B5AProbeOnce([NSString stringWithFormat:@"reset-detail %@",
                                            detail],
                 @"nomoredisabled", @"%@", detail);
}
static IMP b5aOrigLockUIForReset;
static BOOL b5aInstLockUIForReset;
static void B5ALockUIForReset(id self, SEL _cmd, NSInteger source,
                              NSDictionary *options) {
    if (b5aOrigLockUIForReset)
        ((void (*)(id, SEL, NSInteger, NSDictionary *))b5aOrigLockUIForReset)(
            self, _cmd, source, options);
    B5AResetFailedAttempts();
}
static void B5AInstallNoMoreDisabled(void) {
    Class lockManager = objc_getClass("SBLockScreenManager");
    if (lockManager && !b5aInstLockUIForReset) {
        SEL sel = @selector(lockUIFromSource:withOptions:);
        Method method = class_getInstanceMethod(lockManager, sel);
        char ret = B5AReturnType(method);
        const char *enc = method ? method_getTypeEncoding(method) : NULL;
        BOOL ok = method && ret == 'v' &&
            B5ASwizzleOnce(lockManager, sel, (IMP)B5ALockUIForReset,
                           &b5aOrigLockUIForReset,
                           &b5aInstLockUIForReset);
        B5AProbeOnce(
            [NSString stringWithFormat:
                @"install SBLockScreenManager lockUI enc=%s %@",
                enc ?: "-", ok ? @"ok" : @"skip"],
            @"nomoredisabled",
            @"install cls=SBLockScreenManager sel=%@ enc=%s ret=%c "
            @"result=%@",
            NSStringFromSelector(sel), enc ?: "-", ret ?: '?',
            ok ? @"installed"
               : (method ? @"skip-encoding" : @"no-method"));
    }
    B5AResetFailedAttempts();
    for (NSString *name in @[@"SBFUserAuthenticationController",
                             @"SBUserAuthenticationController"]) {
        Class cls = objc_getClass(name.UTF8String);
        if (!cls) {
            B5AProbeOnce(
                [NSString stringWithFormat:@"install %@ cls-nil", name],
                @"nomoredisabled", @"install cls=%@ result=cls-nil",
                name);
            continue;
        }
        for (NSString *selName in @[@"_isPermanentlyBlocked",
                                    @"isPermanentlyBlocked",
                                    @"_isTemporarilyBlocked",
                                    @"isTemporarilyBlocked"])
            B5AInstallNoMoreHook(cls, selName, B5ANoMoreBlockedBool);
        for (NSString *selName in @[@"_blockedUntilDate",
                                    @"blockedUntilDate"])
            B5AInstallNoMoreHook(cls, selName, B5ANoMoreBlockedDate);
        for (NSString *selName in @[@"remainingBlockedTime",
                                    @"_remainingBlockedTime",
                                    @"timeUntilUnblocked",
                                    @"_timeUntilUnblocked",
                                    @"blockedTimeRemaining"])
            B5AInstallNoMoreHook(cls, selName, B5ANoMoreRemaining);
        struct { NSString *sel; B5ANoMoreKind kind; } failed[] = {
            {@"_noteFailedPasscodeAttempt", B5ANoMoreNoteFailed0},
            {@"noteFailedPasscodeAttempt", B5ANoMoreNoteFailed0},
            {@"_noteFailedAuthenticationAttempt", B5ANoMoreNoteFailed0},
            {@"noteFailedAuthenticationAttempt:", B5ANoMoreNoteFailed1},
            {@"_incrementFailedPasscodeAttempts", B5ANoMoreNoteFailed0},
            {@"setFailedPasscodeAttempts:", B5ANoMoreSetFailed},
            {@"failedPasscodeAttempts", B5ANoMoreFailedAttempts},
            {@"_failedPasscodeAttempts", B5ANoMoreFailedAttempts},
        };
        for (NSUInteger i = 0; i < sizeof(failed)/sizeof(failed[0]); i++)
            B5AInstallNoMoreHook(cls, failed[i].sel, failed[i].kind);
    }
}

#pragma mark - 4. NotiTapDelay
// 原包 filter com.apple.springboard,无偏好,1 钩子:
// NCNotificationShortLookView setFrame:(CGRect) orig 后,恰走五级
// superview,该祖先的 class 与 SBNotificationBannerWindow 精确相等
// 时 setUserInteractionEnabled:NO,0.5s 后主队列无条件 YES。
// 合并版改全祖先链找横幅窗(精确类或其子类),并补
// didMoveToWindow 触发。deadline 一次性语义:首次命中设
// deadline=now+0.5、禁交互、单一定时器到期恢复;窗口内
// setFrame 只重禁不续期(呈现动画中系统重置交互时仍挡住),
// 窗口外永不重挡(此前每次 setFrame 都续禁+新定时器,横幅
// 整个生命周期点不了);didMoveToWindow window==nil 清
// deadline(下次呈现重新计时)并恢复交互防复用残留禁用。
// 此前 5s 强关横幅块已删:只在 5s 后探针记录 window/hidden
// 状态,不 dismiss/不隐藏。

static IMP b5aOrigShortLookSetFrame, b5aOrigShortLookDidMoveToWindow;
static BOOL b5aInstShortLookSetFrame, b5aInstShortLookDidMoveToWindow;
static char kB5ANotiTapDeadlineKey;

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
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    NSNumber *deadlineNum =
        objc_getAssociatedObject(view, &kB5ANotiTapDeadlineKey);
    if (deadlineNum) {
        // 窗口内只重禁不续期;窗口外永不重挡。
        if (now < deadlineNum.doubleValue)
            view.userInteractionEnabled = NO;
        return;
    }
    NSTimeInterval deadline = now + 0.5;
    objc_setAssociatedObject(view, &kB5ANotiTapDeadlineKey,
                             @(deadline),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.userInteractionEnabled = NO;
    B5AProbe(@"notitapdelay",
             @"first-hit view=%@ window=%@ hidden=%d deadline=%.3f",
             NSStringFromClass(object_getClass(view)),
             view.window
                 ? NSStringFromClass(object_getClass(view.window))
                 : @"nil",
             view.hidden, deadline);
    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *v = weakView;
        if (!v) return;
        NSNumber *current =
            objc_getAssociatedObject(v, &kB5ANotiTapDeadlineKey);
        // deadline 已清(离窗)或已被新呈现替换:不恢复,新呈现
        // 的定时器/离窗清理负责;deadline 本身保留作过期标记,
        // 窗口外 setFrame 不得重挡。
        if (!current || current.doubleValue != deadline) return;
        v.userInteractionEnabled = YES;
        B5AProbe(@"notitapdelay",
                 @"restore view=%@ window=%@ hidden=%d",
                 NSStringFromClass(object_getClass(v)),
                 v.window
                     ? NSStringFromClass(object_getClass(v.window))
                     : @"nil",
                 v.hidden);
    });
    // 5s 后只记录状态,不强关(原强关块已删)。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *v = weakView;
        if (!v) {
            B5AProbe(@"notitapdelay",
                     @"after5s view=nil window=nil hidden=-");
            return;
        }
        NSNumber *current =
            objc_getAssociatedObject(v, &kB5ANotiTapDeadlineKey);
        B5AProbe(@"notitapdelay",
                 @"after5s view=%@ window=%@ hidden=%d "
                 @"interaction=%d deadlineMatch=%d",
                 NSStringFromClass(object_getClass(v)),
                 v.window
                     ? NSStringFromClass(object_getClass(v.window))
                     : @"nil",
                 v.hidden, v.userInteractionEnabled,
                 current && current.doubleValue == deadline);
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
    if (self.window) {
        // window 类每种只记一次:横幅判定失效时能看到实际类名,
        // 通知列表大量 didMove 不刷爆。
        NSString *windowCls =
            NSStringFromClass(object_getClass(self.window));
        if (B5AGateOn(kB5ANotiTapDelay))
            B5AProbeOnce(
                [NSString stringWithFormat:@"notitap didMove %@",
                                           windowCls],
                @"notitapdelay", @"didMoveToWindow window=%@",
                windowCls);
        B5ANotiTapDisableIfBanner(self);
    } else {
        NSNumber *deadlineNum =
            objc_getAssociatedObject(self, &kB5ANotiTapDeadlineKey);
        if (deadlineNum) {
            B5AProbe(@"notitapdelay",
                     @"didMoveToWindow window=nil clear-deadline "
                     @"hidden=%d",
                     self.hidden);
            objc_setAssociatedObject(self, &kB5ANotiTapDeadlineKey,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            self.userInteractionEnabled = YES;
        }
    }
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
    return b5aNoMoreEntryCount > 0 && b5aInstShortLookSetFrame &&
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
