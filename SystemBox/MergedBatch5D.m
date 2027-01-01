// Batch5D 并入实现:GradientSound / StayPut / WXNoInterrupt。
// 接口:#import "MergedMore.h",仅导出 MMInstallBatch5D(void),
// 幂等、无 ctor(宿主在 ctor/prefschanged 时调用;本文件首次安装
// 后自带 0.5/2/5s 延迟重试补装晚加载的私有类)。
// 开关全部默认关(MMOnDefaultOff),hook 内实时判开关,关走 orig/
// 不处理。私有类一律 objc_getClass/NSClassFromString 动态查找;
// AVFoundation/CallKit 不硬链,dlopen 后动态查类,调用签名按真实
// 类型声明(标量/BOOL/float/NSInteger 禁止写 id)。
//
// 宿主接入前提(本文件不改其它文件):
//  1. SystemBox.plist Filter 需含 com.apple.springboard、
//     com.apple.mobiletimer、com.apple.AppStore、com.tencent.xin
//     (现有均有),另需增加 appstored 可执行文件(Executables),
//     否则 StayPut 在 appstored 进程不会加载,仅 AppStore 侧过滤。
//  2. 设置页加 3 个开关:key 见下方常量,默认关。
//  3. prefschanged 回调需调用 MMInstallBatch5D()(幂等)。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import <unistd.h>
#import "MergedMore.h"

void MMInstallBatch5D(void);

static NSString *const kB5DGradient = @"gradientSoundEnabled";
static NSString *const kB5DStayPut = @"stayPutEnabled";
static NSString *const kB5DWX = @"wxNoInterruptEnabled";
static NSString *const kB5DBlockedKey = @"stayPutBlockedApps";
static NSString *const kB5DStayPutNotify =
    @"com.systembox.stayput.changed";
static NSString *const kB5DSilenceNotify =
    @"com.systembox.wxnointerrupt.silence";

#pragma mark - 通用工具

static BOOL B5DIsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL B5DIsMobileTimer(void) {
    return [MMBundleID() isEqualToString:@"com.apple.mobiletimer"];
}
static BOOL B5DIsAppStore(void) {
    return [MMBundleID() isEqualToString:@"com.apple.AppStore"];
}
static BOOL B5DIsWeChat(void) {
    return [MMBundleID() isEqualToString:@"com.tencent.xin"];
}
static BOOL B5DIsAppStored(void) {
    NSString *name = [NSProcessInfo processInfo].processName ?: @"";
    NSString *exe = [[NSProcessInfo processInfo].arguments.firstObject
        lastPathComponent] ?: @"";
    return [name isEqualToString:@"appstored"] ||
           [exe isEqualToString:@"appstored"] ||
           [MMBundleID() isEqualToString:@"com.apple.appstored"];
}

static id B5DMsg(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}
static BOOL B5DMsgBool(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}
static NSInteger B5DMsgInt(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return 0;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
}
static BOOL B5DIsBlock(id obj) {
    if ((uintptr_t)obj < 0x10000) return NO; // 标量参不当对象
    // block 类名形如 __NSGlobalBlock__/__NSMallocBlock__ 等。
    const char *name = object_getClassName(obj);
    return name && strstr(name, "Block") != NULL;
}
static void B5DPostDarwin(NSString *name) {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)name, NULL, NULL, true);
}

// orig 注册表:key=类名|selector。通用 IMP 按 self 类向上查找,
// 兼容继承方法被 MMSwizzle 以 class_addMethod 覆盖到子类的情形。
static NSMutableDictionary<NSString *, NSValue *> *b5dOrigs;
static NSLock *b5dOrigLock;
static void B5DOrigInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        b5dOrigs = [NSMutableDictionary dictionary];
        b5dOrigLock = [[NSLock alloc] init];
    });
}
static IMP B5DOrigFor(id self, SEL cmd) {
    B5DOrigInit();
    NSString *selName = NSStringFromSelector(cmd);
    [b5dOrigLock lock];
    IMP found = NULL;
    for (Class c = [self class]; c && !found; c = class_getSuperclass(c)) {
        NSString *key = [NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(c), selName];
        found = (IMP)[b5dOrigs[key] pointerValue];
    }
    [b5dOrigLock unlock];
    return found;
}
// MMSwizzle 封装:成功且拿到 orig 时登记(已装同一 IMP 时
// MMSwizzle 返回 YES 但不给 orig,登记表里已有首次的,不覆盖)。
static NSInteger B5DArgCount(Method m);
static char B5DReturnType(Method m);
static NSMutableDictionary<NSString *, NSNumber *> *b5dArgcs;
static NSInteger B5DArgcFor(id self, SEL cmd) {
    B5DOrigInit();
    NSString *selName = NSStringFromSelector(cmd);
    [b5dOrigLock lock];
    NSInteger found = -1;
    for (Class c = [self class]; c && found < 0; c = class_getSuperclass(c)) {
        NSNumber *n = b5dArgcs[[NSString stringWithFormat:@"%@|%@", NSStringFromClass(c), selName]];
        if (n) found = n.integerValue;
    }
    [b5dOrigLock unlock];
    return found;
}
static BOOL B5DSwizzle(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return NO;
    Method meth = class_getInstanceMethod(cls, sel);
    if (!meth) return NO;
    // 签名校验:通用 IMP 只装返回 v/@/B/整数、参数<=4、无浮点/结构体
    NSInteger argc = B5DArgCount(meth);
    char rt = B5DReturnType(meth);
    if (argc < 0 || argc > 4) return NO;
    if (!strchr("v@BqQiIlLsScC", rt)) return NO;
    const char *types = method_getTypeEncoding(meth);
    if (types) {
        for (const char *p = types + 1; *p; p++) {
            if (*p == '"') { while (*++p && *p != '"') {} if (!*p) break; continue; }
            if (*p == 'f' || *p == 'd' || *p == '{' || *p == '(') return NO;
        }
    }
    B5DOrigInit();
    if (!b5dArgcs) b5dArgcs = [NSMutableDictionary dictionary];
    [b5dOrigLock lock];
    b5dArgcs[[NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls), NSStringFromSelector(sel)]] = @(argc);
    [b5dOrigLock unlock];
    IMP orig = NULL;
    if (!MMSwizzle(cls, sel, imp, &orig)) return NO;
    if (orig && orig != imp) {
        NSString *key = [NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(cls), NSStringFromSelector(sel)];
        [b5dOrigLock lock];
        if (!b5dOrigs[key])
            b5dOrigs[key] = [NSValue valueWithPointer:(void *)orig];
        [b5dOrigLock unlock];
    }
    return YES;
}
static BOOL B5DSwizzleNamed(Class cls, NSString *selName, IMP imp) {
    return B5DSwizzle(cls, NSSelectorFromString(selName), imp);
}
// 方法参数个数(不含 self/_cmd),按 type encoding 数 ':' 前的
// 结构;含结构体参数返回 -1(通用 IMP 不敢碰,直接跳过)。
static NSInteger B5DArgCount(Method m) {
    if (!m) return -1;
    // method_getNumberOfArguments 含 self/_cmd;encoding 里只有一个 ':'
    unsigned n = method_getNumberOfArguments(m);
    return n >= 2 ? (NSInteger)n - 2 : -1;
}
static char B5DReturnType(Method m) {
    const char *types = method_getTypeEncoding(m);
    return types ? types[0] : 0;
}

#pragma mark - 1. GradientSound gradientSoundEnabled
// 机制:TLAlertQueuePlayerController 三类 hook——播放(play 类)、
// 停止(stop 类)、销毁(destroy/dealloc)。仅 alert type==14,或
// type==13 且 preview 时渐入:播放前把播放器音量压到原音量 1%,
// 50ms timer 按二次曲线前半段(volume 比例 = 1% + 99%*p^2,
// p 为渐入进度)抬升,在播放时长前半段内抬满并 restore 原音量;
// stop/destroy 时停 timer 并 restore。开关关全部走 orig。
// 可选数值键 gradientSoundRampSeconds>0 时渐入时长取该值
// (MMNumber 读取),否则取播放器 duration 的一半(夹 3~30s,
// 取不到 duration 按 20s 的一半)。
// 播放/停止/销毁的具体 selector 名随系统版本变化,故按候选名
// 逐个试装(类/方法不存在跳过);通用 IMP 以寄存器参数透传
// (最多 4 个对象/整数参数,arm64 下多传寄存器无害),返回值
// 按指针宽透传(void/BOOL/id 均可)。type 取第 1 参(小整数
// 直接读;对象则读 type/alertType 属性),preview 取 options
// 字典或对象属性。

static BOOL B5DGradientOn(void) { return MMOnDefaultOff(kB5DGradient); }

// 每个 controller 的渐入状态,关联对象持有。
@interface B5DGradientState : NSObject
@property (nonatomic, weak) id controller;
@property (nonatomic, weak) id player;      // 实际音量载体
@property (nonatomic, assign) float origVolume;
@property (nonatomic, assign) BOOL hasOrigVolume;
@property (nonatomic, assign) NSTimeInterval startTime;
@property (nonatomic, assign) NSTimeInterval rampDuration;
@property (nonatomic, strong) NSTimer *timer;
@end
@implementation B5DGradientState
@end
static char b5dGradientStateKey;

// 音量载体发现:controller 自身或其对象 ivar 中响应
// volume/setVolume:(float 或 double 签名)者。只认签名首字符
// f/d 的 getter,避免误调返回 id 的同名方法。
static BOOL B5DVolumeAccessors(id obj, SEL *getSel, SEL *setSel,
                               BOOL *isDouble) {
    if (!obj) return NO;
    Method g = class_getInstanceMethod([obj class], @selector(volume));
    Method s = class_getInstanceMethod([obj class],
                                       @selector(setVolume:));
    if (!g || !s) return NO;
    char rt = B5DReturnType(g);
    if (rt != 'f' && rt != 'd') return NO;
    *getSel = @selector(volume);
    *setSel = @selector(setVolume:);
    *isDouble = (rt == 'd');
    return YES;
}
static id B5DFindVolumePlayer(id controller) {
    SEL g, s; BOOL dbl;
    if (B5DVolumeAccessors(controller, &g, &s, &dbl)) return controller;
    // 常见 ivar 名优先,再扫全部对象 ivar(深度 1)。
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithArray:@[
        @"_player", @"player", @"_audioPlayer", @"audioPlayer",
        @"_queuePlayer", @"_alertPlayer", @"_currentPlayer",
        @"_tonePlayer", @"_soundPlayer"]];
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([controller class], &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *type = ivar_getTypeEncoding(ivars[i]);
        if (type && type[0] == '@') {
            NSString *n = @(ivar_getName(ivars[i]));
            if (![names containsObject:n]) [names addObject:n];
        }
    }
    if (ivars) free(ivars);
    for (NSString *name in names) {
        Ivar ivar = class_getInstanceVariable([controller class],
                                              name.UTF8String);
        if (!ivar) continue;
        const char *type = ivar_getTypeEncoding(ivar);
        if (!type || type[0] != '@') continue;
        id value = object_getIvar(controller, ivar);
        if (value && B5DVolumeAccessors(value, &g, &s, &dbl))
            return value;
    }
    return nil;
}
static float B5DGetVolume(id player) {
    SEL g, s; BOOL dbl;
    if (!B5DVolumeAccessors(player, &g, &s, &dbl)) return 1.0f;
    double v = dbl ? ((double (*)(id, SEL))objc_msgSend)(player, g)
                   : (double)((float (*)(id, SEL))objc_msgSend)(player, g);
    return (float)v;
}
static void B5DSetVolume(id player, float volume) {
    SEL g, s; BOOL dbl;
    if (!B5DVolumeAccessors(player, &g, &s, &dbl)) return;
    if (dbl)
        ((void (*)(id, SEL, double))objc_msgSend)(player, s, volume);
    else
        ((void (*)(id, SEL, float))objc_msgSend)(player, s, volume);
}
static NSTimeInterval B5DPlayerDuration(id player) {
    if (player && [player respondsToSelector:@selector(duration)]) {
        Method m = class_getInstanceMethod([player class],
                                           @selector(duration));
        char rt = m ? B5DReturnType(m) : 0;
        if (rt == 'd')
            return ((double (*)(id, SEL))objc_msgSend)(
                player, @selector(duration));
        if (rt == 'f')
            return (NSTimeInterval)((float (*)(id, SEL))objc_msgSend)(
                player, @selector(duration));
    }
    return 0;
}

static void B5DGradientRestore(B5DGradientState *state) {
    [state.timer invalidate];
    state.timer = nil;
    if (state.hasOrigVolume && state.player)
        B5DSetVolume(state.player, state.origVolume);
    state.hasOrigVolume = NO;
}
static void B5DGradientTick(NSTimer *timer) {
    B5DGradientState *state = timer.userInfo;
    if (!state || !state.controller || !B5DGradientOn()) {
        if (state) B5DGradientRestore(state);
        return;
    }
    NSTimeInterval elapsed =
        [NSDate timeIntervalSinceReferenceDate] - state.startTime;
    double p = state.rampDuration > 0 ? elapsed / state.rampDuration : 1;
    if (p >= 1.0) {
        B5DGradientRestore(state); // 抬满即 restore 原音量
        return;
    }
    if (p < 0) p = 0;
    // 二次曲线前半段:1% 起步,p^2 抬升。
    double fraction = 0.01 + 0.99 * p * p;
    if (state.player)
        B5DSetVolume(state.player,
                     (float)(state.origVolume * fraction));
}
static void B5DGradientBegin(id controller) {
    id player = B5DFindVolumePlayer(controller);
    if (!player) return;
    B5DGradientState *state =
        objc_getAssociatedObject(controller, &b5dGradientStateKey);
    if (!state) {
        state = [[B5DGradientState alloc] init];
        objc_setAssociatedObject(controller, &b5dGradientStateKey,
                                 state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [state.timer invalidate];
    state.controller = controller;
    state.player = player;
    // 已在渐入中重播:原音量沿用上次记录,不把压低值当原值。
    if (!state.hasOrigVolume) {
        float v = B5DGetVolume(player);
        state.origVolume = v > 0.001f ? v : 1.0f;
        state.hasOrigVolume = YES;
    }
    double custom = MMNumber(@"gradientSoundRampSeconds");
    NSTimeInterval duration = B5DPlayerDuration(player);
    NSTimeInterval ramp = custom > 0 ? custom
        : (duration > 2 ? duration / 2.0 : 10.0);
    state.rampDuration = MAX(3.0, MIN(30.0, ramp));
    state.startTime = [NSDate timeIntervalSinceReferenceDate];
    B5DSetVolume(player, state.origVolume * 0.01f); // 1% 起步
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.05
                                             target:[B5DGradientState class]
                                           selector:@selector(b5d_tick:)
                                           userInfo:state
                                            repeats:YES];
    state.timer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
}
// timer target 用类方法转发,避免 state 被 timer 强引用成环外
// 还拖住 controller(state 对 controller/player 均弱引用)。
@interface B5DGradientState (B5DTick)
+ (void)b5d_tick:(NSTimer *)timer;
@end
@implementation B5DGradientState (B5DTick)
+ (void)b5d_tick:(NSTimer *)timer { B5DGradientTick(timer); }
@end

// type/preview 判定:第 1 参小整数即 type,options 在第 2 参;
// 第 1 参为对象时读其 type/alertType 与 preview/isPreview。
static BOOL B5DGradientShouldRamp(id a1, id a2) {
    NSInteger type = -1;
    BOOL preview = NO;
    if ((uintptr_t)a1 < 0x10000) {
        type = (NSInteger)(uintptr_t)a1;
    } else if (a1) {
        for (NSString *name in @[@"type", @"alertType",
                                 @"toneAlertType", @"_type"]) {
            SEL sel = NSSelectorFromString(name);
            if ([a1 respondsToSelector:sel]) {
                Method m = class_getInstanceMethod([a1 class], sel);
                char rt = m ? B5DReturnType(m) : 0;
                if (rt == 'q' || rt == 'i' || rt == 'l' || rt == 's' ||
                    rt == 'c' || rt == 'Q' || rt == 'I') {
                    type = B5DMsgInt(a1, sel);
                    break;
                }
            }
        }
        for (NSString *name in @[@"preview", @"isPreview",
                                 @"previewing", @"isPreviewing"]) {
            SEL sel = NSSelectorFromString(name);
            if ([a1 respondsToSelector:sel] && B5DMsgBool(a1, sel))
                preview = YES;
        }
    }
    if ((uintptr_t)a2 < 0x10000) {
        if ((uintptr_t)a2 == 1) preview = YES;
    } else if ([a2 isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in @[@"preview", @"isPreview",
                                @"TLAlertOptionPreview",
                                @"kTLAlertOptionPreview",
                                @"previewing"]) {
            id v = ((NSDictionary *)a2)[key];
            if ([v respondsToSelector:@selector(boolValue)] &&
                [v boolValue])
                preview = YES;
        }
    }
    return type == 14 || (type == 13 && preview);
}

static uintptr_t B5DGradientPlay(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4) {
    { NSInteger _ac = B5DArgcFor(self, _cmd); if (_ac >= 0) { if (_ac < 1) a1 = 0; if (_ac < 2) a2 = 0; if (_ac < 3) a3 = 0; if (_ac < 4) a4 = 0; } }
    IMP orig = B5DOrigFor(self, _cmd);
    BOOL ramp = B5DGradientOn() && B5DGradientShouldRamp((__bridge id)(void *)a1, (__bridge id)(void *)a2);
    if (ramp) {
        // 播放前先压到 1%(播放器已存在时),orig 后再压一次并
        // 起 timer(播放器可能由 orig 内部新建)。
        id player = B5DFindVolumePlayer(self);
        if (player) {
            float v = B5DGetVolume(player);
            B5DSetVolume(player, (v > 0.001f ? v : 1.0f) * 0.01f);
        }
    }
    uintptr_t result = orig ? ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
                           self, _cmd, a1, a2, a3, a4)
                     : 0;
    if (ramp) {
        if (B5DGradientOn()) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (B5DGradientOn()) B5DGradientBegin(self);
            });
        }
    }
    return result;
}
static uintptr_t B5DGradientStop(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4) {
    // stop/destroy:先停 timer 并 restore,再走 orig。
    B5DGradientState *state =
        objc_getAssociatedObject(self, &b5dGradientStateKey);
    if (state) B5DGradientRestore(state);
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
                      self, _cmd, a1, a2, a3, a4)
                : 0;
}

static void B5DInstallGradient(void) {
    if (!B5DIsSpringBoard() && !B5DIsMobileTimer()) return;
    Class cls = objc_getClass("TLAlertQueuePlayerController");
    if (!cls) {
        for (NSString *path in @[
                 @"/System/Library/PrivateFrameworks/ToneLibrary.framework/ToneLibrary",
                 @"/System/Library/PrivateFrameworks/ToneKit.framework/ToneKit"]) {
            dlopen(path.UTF8String, RTLD_LAZY);
            cls = objc_getClass("TLAlertQueuePlayerController");
            if (cls) break;
        }
    }
    if (!cls) return;
    // 三类 hook:play / stop / destroy(候选名逐个试,无则跳过)。
    for (NSString *name in @[
             @"playAlertWithType:options:",
             @"_playAlertWithType:options:",
             @"playAlertForType:options:",
             @"enqueueAlertWithType:options:",
             @"playAlertWithConfiguration:",
             @"_playAlertWithConfiguration:",
             @"playAlert:", @"_playAlert:",
             @"playAlertWithType:options:completion:",
             @"playAlertForType:options:completion:"]) {
        B5DSwizzleNamed(cls, name, (IMP)B5DGradientPlay);
    }
    for (NSString *name in @[
             @"stopAlert", @"stopPlaying", @"stop",
             @"stopAlertForType:", @"stopAlerts",
             @"_stopAlert", @"_stopPlaying",
             @"stopAlertWithType:options:"]) {
        B5DSwizzleNamed(cls, name, (IMP)B5DGradientStop);
    }
    for (NSString *name in @[
             @"destroyPlayer", @"_destroyPlayer",
             @"destroy", @"invalidate", @"_invalidate"]) {
        B5DSwizzleNamed(cls, name, (IMP)B5DGradientStop);
    }
}

#pragma mark - 2. StayPut stayPutEnabled
// 机制:AppStore + appstored 进程。屏蔽列表存 com.systembox
// 偏好键 stayPutBlockedApps(NSArray<NSString*> bundleID);
// MMNumber 读不到数组,故自读 CFPreferences com.systembox 域,
// 读不到再直读偏好文件(jbroot 扫描同 MergedMore 写法)。
// 过滤点:AppUpdatesDatabaseTransaction mergeAvailableUpdates:...
// 第 1 参;AppUpdatesDatabaseSession enumerate...(block 包装
// 跳过被屏蔽项)/updateForBundleID 类(被屏蔽返回 nil);
// UpdatesManager/UpdatesService/ASDUpdatesService/
// ASDSoftwareUpdatesStore 的 get(返回集合过滤)/reload/
// updateAll(集合参数过滤;无参时靠上游 merge/get 已过滤)。
// 类/方法不存在跳过。开关关或列表空全部走 orig 原样。

static BOOL B5DStayPutOn(void) { return MMOnDefaultOff(kB5DStayPut); }

// 偏好文件候选路径(jbroot 推导优先,同 MergedMore 顺序)。
static NSArray<NSString *> *B5DPrefsPaths(void) {
    NSString *plistPath =
        @"/var/mobile/Library/Preferences/com.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)MMInstallBatch5D, &info) && info.dli_fname) {
        NSString *imagePath = @(info.dli_fname);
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
    [paths addObject:plistPath];
    return paths;
}

static NSSet<NSString *> *b5dBlockedCache;
static NSTimeInterval b5dBlockedCacheTime;
static NSLock *b5dBlockedLock;
static NSSet<NSString *> *B5DBlockedApps(BOOL forceReload) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ b5dBlockedLock = [[NSLock alloc] init]; });
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [b5dBlockedLock lock];
    if (!forceReload && b5dBlockedCache &&
        now - b5dBlockedCacheTime < 5.0) {
        NSSet *cached = b5dBlockedCache;
        [b5dBlockedLock unlock];
        return cached;
    }
    [b5dBlockedLock unlock];
    NSArray *list = nil;
    // 1) CFPreferences com.systembox 域。
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    CFPropertyListRef value = CFPreferencesCopyValue(
        (__bridge CFStringRef)kB5DBlockedKey, CFSTR("com.systembox"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (value) {
        id obj = CFBridgingRelease(value);
        if ([obj isKindOfClass:[NSArray class]]) list = obj;
    }
    // 2) 直读偏好文件兜底(沙盒读不到域时)。
    if (!list) {
        for (NSString *path in B5DPrefsPaths()) {
            NSDictionary *dict =
                [NSDictionary dictionaryWithContentsOfFile:path];
            id v = dict[kB5DBlockedKey];
            if ([v isKindOfClass:[NSArray class]]) { list = v; break; }
        }
    }
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for (id item in list ?: @[])
        if ([item isKindOfClass:[NSString class]] &&
            [item length])
            [set addObject:item];
    [b5dBlockedLock lock];
    b5dBlockedCache = [set copy];
    b5dBlockedCacheTime = now;
    NSSet *result = b5dBlockedCache;
    [b5dBlockedLock unlock];
    return result;
}
static void B5DInvalidateBlockedCache(void) {
    if (!b5dBlockedLock) return;
    [b5dBlockedLock lock];
    b5dBlockedCacheTime = 0;
    [b5dBlockedLock unlock];
}
// 保存屏蔽列表:CFPreferences 域 + 偏好文件双写(任一成功即可),
// 写后发 Darwin 通知让 appstored/AppStore 另一侧刷新缓存。
static void B5DSaveBlockedApps(NSSet<NSString *> *blocked) {
    NSArray<NSString *> *list =
        [blocked.allObjects sortedArrayUsingSelector:@selector(compare:)];
    CFPreferencesSetValue((__bridge CFStringRef)kB5DBlockedKey,
                          (__bridge CFPropertyListRef)list,
                          CFSTR("com.systembox"),
                          kCFPreferencesCurrentUser,
                          kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    for (NSString *path in B5DPrefsPaths()) {
        NSMutableDictionary *dict =
            [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        dict[kB5DBlockedKey] = list;
        if ([dict writeToFile:path atomically:YES]) break;
    }
    B5DInvalidateBlockedCache();
    B5DBlockedApps(YES);
    B5DPostDarwin(kB5DStayPutNotify);
    B5DPostDarwin(@"com.systembox.prefschanged");
}

// 从更新对象提取 bundleID:字符串本身、字典键、常见属性,
// 及一层嵌套(item/metadata/app 等)。取不到返回 nil(不过滤)。
static NSString *B5DBundleIDOf(id obj, int depth) {
    if (!obj || depth > 2) return nil;
    if ([obj isKindOfClass:[NSString class]])
        return [(NSString *)obj containsString:@"."] ? obj : nil;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = obj;
        for (NSString *key in @[@"bundleIdentifier", @"bundleID",
                                @"appBundleID",
                                @"applicationBundleID",
                                @"bundleId"]) {
            id v = dict[key];
            if ([v isKindOfClass:[NSString class]] && [v length])
                return v;
        }
        for (NSString *key in @[@"item", @"metadata", @"app",
                                @"application", @"softwareUpdate",
                                @"update"]) {
            NSString *nested = B5DBundleIDOf(dict[key], depth + 1);
            if (nested) return nested;
        }
        return nil;
    }
    if ([obj isKindOfClass:[NSArray class]] ||
        [obj isKindOfClass:[NSSet class]] ||
        B5DIsBlock(obj))
        return nil;
    for (NSString *name in @[@"bundleIdentifier", @"bundleID",
                             @"appBundleID",
                             @"applicationBundleID",
                             @"bundleId"]) {
        SEL sel = NSSelectorFromString(name);
        if ([obj respondsToSelector:sel]) {
            id v = B5DMsg(obj, sel);
            if ([v isKindOfClass:[NSString class]] && [v length])
                return v;
        }
    }
    for (NSString *name in @[@"item", @"metadata", @"app",
                             @"application", @"softwareUpdate",
                             @"update"]) {
        SEL sel = NSSelectorFromString(name);
        if ([obj respondsToSelector:sel]) {
            NSString *nested = B5DBundleIDOf(B5DMsg(obj, sel),
                                             depth + 1);
            if (nested) return nested;
        }
    }
    return nil;
}
static BOOL B5DIsBlocked(id obj) {
    if (!B5DStayPutOn()) return NO;
    NSSet *blocked = B5DBlockedApps(NO);
    if (!blocked.count) return NO;
    NSString *bundleID = B5DBundleIDOf(obj, 0);
    return bundleID && [blocked containsObject:bundleID];
}
// 集合过滤:NSArray/NSSet 按元素 bundleID 过滤,NSDictionary
// 按键或值的 bundleID 过滤;非集合原样返回。无变化返回原对象。
static id B5DFilterCollection(id obj) {
    if (!obj || !B5DStayPutOn()) return obj;
    NSSet *blocked = B5DBlockedApps(NO);
    if (!blocked.count) return obj;
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (id item in (NSArray *)obj) {
            NSString *bid = B5DBundleIDOf(item, 0);
            if (!bid || ![blocked containsObject:bid])
                [kept addObject:item];
        }
        if (kept.count == [(NSArray *)obj count]) return obj;
        return [obj isKindOfClass:[NSMutableArray class]]
            ? kept : [kept copy];
    }
    if ([obj isKindOfClass:[NSSet class]]) {
        NSMutableSet *kept = [NSMutableSet set];
        for (id item in (NSSet *)obj) {
            NSString *bid = B5DBundleIDOf(item, 0);
            if (!bid || ![blocked containsObject:bid])
                [kept addObject:item];
        }
        if (kept.count == [(NSSet *)obj count]) return obj;
        return [obj isKindOfClass:[NSMutableSet class]]
            ? kept : [kept copy];
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *kept = [NSMutableDictionary dictionary];
        for (id key in (NSDictionary *)obj) {
            id value = ((NSDictionary *)obj)[key];
            NSString *bid = B5DBundleIDOf(key, 0) ?:
                            B5DBundleIDOf(value, 0);
            if (!bid || ![blocked containsObject:bid])
                kept[key] = value;
        }
        if (kept.count == [(NSDictionary *)obj count]) return obj;
        return [obj isKindOfClass:[NSMutableDictionary class]]
            ? kept : [kept copy];
    }
    return obj;
}

// 通用 IMP:merge 类——过滤第 1 参集合后调 orig。
static uintptr_t B5DSPMerge(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4) {
    { NSInteger _ac = B5DArgcFor(self, _cmd); if (_ac >= 0) { if (_ac < 1) a1 = 0; if (_ac < 2) a2 = 0; if (_ac < 3) a3 = 0; if (_ac < 4) a4 = 0; } }
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return 0;
    id filtered = B5DFilterCollection((__bridge id)(void *)a1);
    return ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
        self, _cmd, (uintptr_t)(__bridge void *)filtered, a2, a3, a4);
}
// 通用 IMP:集合参数类(reload/updateAll 等)——过滤各集合参。
static uintptr_t B5DSPArgFilter(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4) {
    { NSInteger _ac = B5DArgcFor(self, _cmd); if (_ac >= 0) { if (_ac < 1) a1 = 0; if (_ac < 2) a2 = 0; if (_ac < 3) a3 = 0; if (_ac < 4) a4 = 0; } }
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return 0;
    uintptr_t args[4] = {a1, a2, a3, a4};
    NSMutableArray *keepAlive = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        if (args[i] < 0x10000) continue; // 标量参原样透传
        if (B5DIsBlock((__bridge id)(void *)args[i])) {
            void (^origBlock)(uintptr_t, uintptr_t, uintptr_t) =
                (__bridge void (^)(uintptr_t, uintptr_t, uintptr_t))(void *)args[i];
            id wrapper = ^(uintptr_t x, uintptr_t y, uintptr_t z) {
                origBlock(x >= 0x10000 ? (uintptr_t)(__bridge void *)B5DFilterCollection((__bridge id)(void *)x) : x, y, z);
            };
            [keepAlive addObject:wrapper]; // orig 返回前保活,防栈 block 悬垂
            args[i] = (uintptr_t)(__bridge void *)wrapper;
        } else {
            args[i] = (uintptr_t)(__bridge void *)B5DFilterCollection((__bridge id)(void *)args[i]);
        }
    }
    return ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
        self, _cmd, args[0], args[1], args[2], args[3]);
}
// 通用 IMP:get 类(无参)——orig 结果集合过滤后返回。
static id B5DSPGetter(id self, SEL _cmd) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    id result = ((id (*)(id, SEL))orig)(self, _cmd);
    return B5DFilterCollection(result);
}
// 通用 IMP:updateForBundleID 类——被屏蔽直接返回 nil,不调 orig。
static uintptr_t B5DSPUpdateFor(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4) {
    { NSInteger _ac = B5DArgcFor(self, _cmd); if (_ac >= 0) { if (_ac < 1) a1 = 0; if (_ac < 2) a2 = 0; if (_ac < 3) a3 = 0; if (_ac < 4) a4 = 0; } }
    if (a1 >= 0x10000 && B5DIsBlocked((__bridge id)(void *)a1)) return 0;
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return 0;
    return ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
        self, _cmd, a1, a2, a3, a4);
}
// 通用 IMP:enumerate 类——包装 block 参数,被屏蔽项不回调。
// block 形参按 (id,id,id) 透传:实际 1~2 参时多传寄存器无害,
// BOOL* stop 指针原样透传。block 返回值按 void 处理(枚举
// block 惯例无返回值)。
static uintptr_t B5DSPEnumerate(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4) {
    { NSInteger _ac = B5DArgcFor(self, _cmd); if (_ac >= 0) { if (_ac < 1) a1 = 0; if (_ac < 2) a2 = 0; if (_ac < 3) a3 = 0; if (_ac < 4) a4 = 0; } }
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return 0;
    if (!B5DStayPutOn() || !B5DBlockedApps(NO).count)
        return ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
            self, _cmd, a1, a2, a3, a4);
    uintptr_t args[4] = {a1, a2, a3, a4};
    NSMutableArray *keepAlive = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        if (!B5DIsBlock((__bridge id)(void *)args[i])) continue;
        void (^origBlock)(uintptr_t, uintptr_t, uintptr_t) =
            (__bridge void (^)(uintptr_t, uintptr_t, uintptr_t))(void *)args[i];
        void (^wrapped)(uintptr_t, uintptr_t, uintptr_t) = ^(uintptr_t x, uintptr_t y, uintptr_t z) {
            if ((x >= 0x10000 && B5DIsBlocked((__bridge id)(void *)x)) ||
                (y >= 0x10000 && B5DIsBlocked((__bridge id)(void *)y))) return;
            origBlock(x, y, z);
        };
        [keepAlive addObject:wrapped];
        args[i] = (uintptr_t)(__bridge void *)wrapped;
        break;
    }
    return ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t))orig)(
        self, _cmd, args[0], args[1], args[2], args[3]);
}

// 按类扫描 own 方法,按名分类装 hook。只碰返回 @/v/B 且无
// 结构体参数的方法;名字不命中任何类别的不装。
static void B5DSPInstallOnClass(Class cls) {
    if (!cls) return;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    for (unsigned int i = 0; i < count; i++) {
        Method m = methods[i];
        SEL sel = method_getName(m);
        NSString *name = NSStringFromSelector(sel);
        NSString *lower = name.lowercaseString;
        NSInteger argc = B5DArgCount(m);
        char rt = B5DReturnType(m);
        if (argc < 0 || argc > 4) continue;
        // 含 float/double 参数的方法通用 IMP 透传会丢寄存器,跳过。
        const char *types = method_getTypeEncoding(m);
        if (types && (strchr(types + 1, 'f') ||
                      strchr(types + 1, 'd')))
            continue;
        if (rt != '@' && rt != 'v') continue;
        if (types) { // 逐参判标量,跳过 @"ClassName" 引号内类名
            BOOL scalarArg = NO;
            for (const char *p = types + 1; *p; p++) {
                if (*p == '"') { while (*++p && *p != '"') {} if (!*p) break; continue; }
                if (strchr("qQiIlLsScCBfd^*#", *p)) { scalarArg = YES; break; }
            }
            if (scalarArg) continue;
        }
        IMP imp = NULL;
        if ([lower hasPrefix:@"mergeavailableupdates"] ||
            [lower hasPrefix:@"mergeupdates"]) {
            imp = (IMP)B5DSPMerge;
        } else if ([lower containsString:@"enumerate"] &&
                   ([lower containsString:@"update"] ||
                    [lower containsString:@"available"])) {
            imp = (IMP)B5DSPEnumerate;
        } else if (([lower containsString:@"updateforbundle"] ||
                    [lower containsString:@"updatewithbundle"] ||
                    [lower containsString:@"availableupdatefor"]) &&
                   argc >= 1) {
            imp = (IMP)B5DSPUpdateFor;
        } else if (argc == 0 && rt == '@' &&
                   ([lower containsString:@"availableupdates"] ||
                    [lower containsString:@"softwareupdates"] ||
                    [lower isEqualToString:@"updates"] ||
                    [lower isEqualToString:@"allupdates"] ||
                    [lower hasPrefix:@"getavailableupdates"] ||
                    [lower hasPrefix:@"getupdates"])) {
            imp = (IMP)B5DSPGetter;
        } else if (argc >= 1 &&
                   ([lower containsString:@"availableupdates"] ||
                    [lower containsString:@"softwareupdates"])) {
            imp = (IMP)B5DSPArgFilter;
        } else if ([lower containsString:@"updateall"] ||
                   [lower containsString:@"reloadupdates"] ||
                   [lower containsString:@"reloadavailable"] ||
                   [lower containsString:@"performallupdates"] ||
                   [lower containsString:@"updateallapps"]) {
            imp = (IMP)B5DSPArgFilter;
        }
        if (imp) B5DSwizzle(cls, sel, imp);
    }
    if (methods) free(methods);
}

static void B5DSPDarwinCallback(CFNotificationCenterRef center,
                                void *observer, CFStringRef name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    B5DInvalidateBlockedCache();
    B5DBlockedApps(YES);
}
static void B5DInstallStayPutFilters(void) {
    if (!B5DIsAppStore() && !B5DIsAppStored()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            B5DSPDarwinCallback, (__bridge CFStringRef)kB5DStayPutNotify,
            NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            B5DSPDarwinCallback, CFSTR("com.systembox.prefschanged"),
            NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    });
    // appstored 侧类可能在私有框架里,先 dlopen 常见路径再查。
    for (NSString *path in @[
             @"/System/Library/PrivateFrameworks/AppStoreDaemon.framework/AppStoreDaemon",
             @"/System/Library/PrivateFrameworks/AppStoreFoundation.framework/AppStoreFoundation",
             @"/System/Library/PrivateFrameworks/CommerceKit.framework/CommerceKit"]) {
        dlopen(path.UTF8String, RTLD_LAZY);
    }
    for (NSString *name in @[@"AppUpdatesDatabaseTransaction",
                             @"AppUpdatesDatabaseSession",
                             @"UpdatesManager", @"UpdatesService",
                             @"ASDUpdatesService",
                             @"ASDSoftwareUpdatesStore"]) {
        Class cls = objc_getClass(name.UTF8String);
        if (cls) B5DSPInstallOnClass(cls); // 不存在跳过
    }
    // 显式候选名兜底(扫描已覆盖 own 方法,这里补继承方法)。
    Class txn = objc_getClass("AppUpdatesDatabaseTransaction");
    for (NSString *name in @[
             @"mergeAvailableUpdates:removedBundleIDs:",
             @"mergeAvailableUpdates:withRemovedBundleIDs:",
             @"mergeAvailableUpdates:",
             @"mergeAvailableUpdates:options:"]) {
        B5DSwizzleNamed(txn, name, (IMP)B5DSPMerge);
    }
    Class session = objc_getClass("AppUpdatesDatabaseSession");
    for (NSString *name in @[
             @"enumerateAvailableUpdatesWithBlock:",
             @"enumerateUpdatesWithBlock:",
             @"enumerateAvailableUpdates:",
             @"updateForBundleID:",
             @"availableUpdateForBundleID:"]) {
        IMP imp = [name hasPrefix:@"enumerate"]
            ? (IMP)B5DSPEnumerate : (IMP)B5DSPUpdateFor;
        B5DSwizzleNamed(session, name, imp);
    }
}

#pragma mark - 2b. StayPut AppStore 账户页 UI(简化)
// 账户页 VC(类名含 Account 或标题含「账户」/Account)右下角
// 悬浮「屏蔽更新」按钮;点开列表:LSApplicationWorkspace
// allInstalledApplications 筛 applicationType==User,勾选即
// 保存 stayPutBlockedApps 并发 Darwin 通知。开关关时移除按钮。

@interface B5DStayPutListViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSDictionary *> *apps;
@property (nonatomic, strong) NSMutableSet<NSString *> *blocked;
@end

@implementation B5DStayPutListViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"屏蔽更新";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                 target:self
                                 action:@selector(b5d_close)];
    self.blocked = [B5DBlockedApps(YES) mutableCopy];
    NSMutableArray<NSDictionary *> *apps = [NSMutableArray array];
    Class workspaceCls = NSClassFromString(@"LSApplicationWorkspace");
    id workspace = workspaceCls
        ? B5DMsg(workspaceCls,
                 NSSelectorFromString(@"defaultWorkspace"))
        : nil;
    id all = workspace
        ? B5DMsg(workspace,
                 NSSelectorFromString(@"allInstalledApplications"))
        : nil;
    if ([all isKindOfClass:[NSArray class]]) {
        for (id proxy in (NSArray *)all) {
            NSString *type = B5DMsg(proxy,
                NSSelectorFromString(@"applicationType"));
            if (![type isEqualToString:@"User"]) continue;
            NSString *bundleID = B5DMsg(proxy,
                NSSelectorFromString(@"bundleIdentifier"));
            if (![bundleID isKindOfClass:[NSString class]] ||
                !bundleID.length)
                continue;
            NSString *name = B5DMsg(proxy,
                NSSelectorFromString(@"localizedName"));
            if (![name isKindOfClass:[NSString class]] || !name.length)
                name = bundleID;
            [apps addObject:@{@"name": name, @"bundleID": bundleID}];
        }
    }
    [apps sortUsingComparator:^NSComparisonResult(
        NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    self.apps = apps;
}
- (void)b5d_close {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.apps.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const reuseID = @"B5DStayPutCell";
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell)
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:reuseID];
    NSDictionary *app = self.apps[(NSUInteger)indexPath.row];
    cell.textLabel.text = app[@"name"];
    cell.detailTextLabel.text = app[@"bundleID"];
    cell.accessoryType = [self.blocked containsObject:app[@"bundleID"]]
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *bundleID =
        self.apps[(NSUInteger)indexPath.row][@"bundleID"];
    if ([self.blocked containsObject:bundleID])
        [self.blocked removeObject:bundleID];
    else
        [self.blocked addObject:bundleID];
    B5DSaveBlockedApps(self.blocked); // 保存 + notify
    [tableView reloadRowsAtIndexPaths:@[indexPath]
                     withRowAnimation:UITableViewRowAnimationNone];
}
@end

static const NSInteger kB5DStayPutButtonTag = 0xB5D57A9;
static void B5DSPPresentList(UIViewController *presenter) {
    B5DStayPutListViewController *list =
        [[B5DStayPutListViewController alloc]
            initWithStyle:UITableViewStylePlain];
    UINavigationController *nav =
        [[UINavigationController alloc]
            initWithRootViewController:list];
    [presenter presentViewController:nav animated:YES completion:nil];
}
// 给 UIViewController 新增的按钮动作(MMAddMethod 挂载)。
static void B5DSPButtonTap(id self, SEL _cmd, id sender) {
    if (B5DStayPutOn()) B5DSPPresentList((UIViewController *)self);
}
static BOOL B5DSPIsAccountPage(UIViewController *vc) {
    if ([vc isKindOfClass:[B5DStayPutListViewController class]])
        return NO;
    NSString *className = NSStringFromClass([vc class]);
    if ([className containsString:@"Account"]) return YES;
    NSString *title = vc.title ?: vc.navigationItem.title ?: @"";
    return [title containsString:@"账户"] ||
           [title containsString:@"Account"];
}
static void B5DSPViewDidAppear(UIViewController *self, SEL _cmd,
                               BOOL animated) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    if (!B5DIsAppStore()) return;
    UIView *existing = [self.view viewWithTag:kB5DStayPutButtonTag];
    if (!B5DStayPutOn() || !B5DSPIsAccountPage(self)) {
        [existing removeFromSuperview];
        return;
    }
    if (existing) return;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tag = kB5DStayPutButtonTag;
    [button setTitle:@"屏蔽更新" forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.backgroundColor =
        [UIColor.systemBlueColor colorWithAlphaComponent:0.9];
    [button setTitleColor:[UIColor whiteColor]
                 forState:UIControlStateNormal];
    button.layer.cornerRadius = 20;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self
               action:NSSelectorFromString(@"b5d_stayPutButtonTap:")
     forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.trailingAnchor
            constraintEqualToAnchor:self.view.safeAreaLayoutGuide
                                        .trailingAnchor
                           constant:-16],
        [button.bottomAnchor
            constraintEqualToAnchor:self.view.safeAreaLayoutGuide
                                        .bottomAnchor
                           constant:-24],
        [button.widthAnchor constraintEqualToConstant:104],
        [button.heightAnchor constraintEqualToConstant:40],
    ]];
}
static void B5DInstallStayPutUI(void) {
    if (!B5DIsAppStore()) return;
    MMAddMethod([UIViewController class],
                NSSelectorFromString(@"b5d_stayPutButtonTap:"),
                (IMP)B5DSPButtonTap, "v@:@");
    B5DSwizzle([UIViewController class], @selector(viewDidAppear:),
               (IMP)B5DSPViewDidAppear);
}

#pragma mark - 3. WXNoInterrupt wxNoInterruptEnabled
// 机制:微信进程内,外部来电不打断微信通话。
//  - 登记自有 UUID:CXProvider reportNewIncomingCallWithUUID:/
//    reportCallWithUUID: 与 CXCallController
//    requestTransaction:(actions 的 callUUID)。
//  - 自建 CXCallObserver 监测外部通话;外部响铃(未接通、未
//    结束、非呼出)且微信通话存在时,播 Reflection.m4r
//    (AVAudioPlayer,音量 0.5,循环)提醒,并吞掉响铃期
//    AVAudioSessionInterruptionNotification(微信不被中断)。
//  - 外部接通:停铃,伪造中断 Began 通知给微信;接通期间封锁
//    AVAudioPlayer/AVPlayer play 与 AVAudioSession
//    setActive:YES(微信抢不回音频);外部结束:伪造中断 Ended,
//    解除封锁。
//  - CXCallObserver delegate proxy:微信自己的 delegate 收不到
//    外部未接通通话的 callChanged(已接通/自有通话照常转发),
//    calls 列表同样过滤外部未接通项。
//  - SpringBoard 音量/电源键按下时 post Darwin 静音通知,
//    微信侧停铃(本次响铃不再重启)。
// CallKit/AVFoundation 不硬链:dlopen + NSClassFromString,
// 签名按真实类型。开关关:全部走 orig/不处理(停铃清状态)。

static BOOL B5DWXOn(void) { return MMOnDefaultOff(kB5DWX); }

static NSMutableSet<NSUUID *> *b5dWXOwnUUIDs;
static NSUUID *b5dWXExternalUUID;
static BOOL b5dWXRinging;
static BOOL b5dWXAnswered;
static BOOL b5dWXSilenced;
static BOOL b5dWXFakeBegan;
static BOOL b5dWXFakePosting;
static id b5dWXRingtonePlayer;
static id b5dWXObserver;   // 自建 CXCallObserver
static id b5dWXMonitor;    // 自建 observer 的 delegate

static void B5DWXEnsureState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ b5dWXOwnUUIDs = [NSMutableSet set]; });
}
static BOOL B5DWXOwnPresent(void) {
    B5DWXEnsureState();
    return b5dWXOwnUUIDs.count > 0;
}
static NSUUID *B5DWXCallUUID(id call) {
    id uuid = B5DMsg(call, NSSelectorFromString(@"UUID"));
    return [uuid isKindOfClass:[NSUUID class]] ? uuid : nil;
}
static BOOL B5DWXIsOwnUUID(NSUUID *uuid) {
    B5DWXEnsureState();
    return uuid && [b5dWXOwnUUIDs containsObject:uuid];
}

static void B5DWXStopRing(void) {
    id player = b5dWXRingtonePlayer;
    b5dWXRingtonePlayer = nil;
    if (player && [player respondsToSelector:@selector(stop)])
        ((void (*)(id, SEL))objc_msgSend)(player, @selector(stop));
}
static NSString *B5DWXRingtonePath(void) {
    for (NSString *path in @[
             @"/Library/Ringtones/Reflection.m4r",
             @"/System/Library/Audio/UISounds/Reflection.m4r",
             @"/var/jb/Library/Ringtones/Reflection.m4r"]) {
        if (access(path.UTF8String, F_OK) == 0) return path;
    }
    for (NSString *dir in @[@"/Library/Ringtones",
                            @"/System/Library/Audio/UISounds"]) {
        NSDirectoryEnumerator *e =
            [[NSFileManager defaultManager] enumeratorAtPath:dir];
        for (NSString *file in e) {
            if ([file.lastPathComponent
                    isEqualToString:@"Reflection.m4r"])
                return [dir stringByAppendingPathComponent:file];
        }
    }
    return nil;
}
static void B5DWXStartRing(void) {
    if (b5dWXRingtonePlayer || b5dWXSilenced || !B5DWXOn()) return;
    NSString *path = B5DWXRingtonePath();
    Class playerCls = NSClassFromString(@"AVAudioPlayer");
    if (!path || !playerCls) return;
    NSURL *url = [NSURL fileURLWithPath:path];
    id player = ((id (*)(id, SEL, NSURL *, NSError **))objc_msgSend)(
        [playerCls alloc], @selector(initWithContentsOfURL:error:),
        url, NULL);
    if (!player) return;
    if ([player respondsToSelector:@selector(setVolume:)])
        ((void (*)(id, SEL, float))objc_msgSend)(
            player, @selector(setVolume:), 0.5f); // 音量 0.5
    if ([player respondsToSelector:@selector(setNumberOfLoops:)])
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(
            player, @selector(setNumberOfLoops:), -1);
    if ([player respondsToSelector:@selector(prepareToPlay)])
        ((BOOL (*)(id, SEL))objc_msgSend)(
            player, @selector(prepareToPlay));
    b5dWXRingtonePlayer = player;
    // 直接调 orig play 绕过本文件封锁(响铃期本不封锁,双保险)。
    IMP orig = B5DOrigFor(player, @selector(play));
    if (orig)
        ((BOOL (*)(id, SEL))orig)(player, @selector(play));
    else if ([player respondsToSelector:@selector(play)])
        ((BOOL (*)(id, SEL))objc_msgSend)(player, @selector(play));
}
// 伪造 AVAudioSession 中断通知:Began type=1,Ended type=0
// (AVAudioSessionInterruptionType 真实值),绕过吞通知 hook。
static void B5DWXPostFakeInterruption(BOOL began) {
    b5dWXFakePosting = YES;
    NSDictionary *userInfo =
        @{@"AVAudioSessionInterruptionTypeKey": @(began ? 1 : 0)};
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"AVAudioSessionInterruptionNotification"
                      object:nil
                    userInfo:userInfo];
    b5dWXFakePosting = NO;
}
static void B5DWXClearExternal(BOOL postEnded) {
    B5DWXStopRing();
    if (postEnded && b5dWXFakeBegan)
        B5DWXPostFakeInterruption(NO);
    b5dWXExternalUUID = nil;
    b5dWXRinging = NO;
    b5dWXAnswered = NO;
    b5dWXSilenced = NO;
    b5dWXFakeBegan = NO;
}

static void B5DWXHandleCallChanged(id call) {
    NSUUID *uuid = B5DWXCallUUID(call);
    if (!uuid) return;
    BOOL ended = B5DMsgBool(call,
        NSSelectorFromString(@"hasEnded"));
    BOOL connected = B5DMsgBool(call,
        NSSelectorFromString(@"hasConnected"));
    BOOL outgoing = B5DMsgBool(call,
        NSSelectorFromString(@"isOutgoing"));
    if (B5DWXIsOwnUUID(uuid)) {
        if (ended) {
            B5DWXEnsureState();
            [b5dWXOwnUUIDs removeObject:uuid];
            if (!B5DWXOwnPresent() && b5dWXExternalUUID)
                B5DWXClearExternal(YES);
        }
        return;
    }
    if (!B5DWXOn()) {
        if (b5dWXExternalUUID) B5DWXClearExternal(YES);
        return;
    }
    if (ended) {
        if ([uuid isEqual:b5dWXExternalUUID])
            B5DWXClearExternal(YES);
        return;
    }
    if (!B5DWXOwnPresent()) return; // 无微信通话不干预
    if (connected) {
        // 外部接通:停铃 + 伪造中断 Began + 进入封锁期。
        b5dWXExternalUUID = uuid;
        b5dWXRinging = NO;
        b5dWXAnswered = YES;
        B5DWXStopRing();
        if (!b5dWXFakeBegan) {
            b5dWXFakeBegan = YES;
            B5DWXPostFakeInterruption(YES);
        }
        return;
    }
    if (outgoing) return; // 只处理外部来电响铃
    // 外部响铃:播 Reflection.m4r,响铃期中断通知被吞(见下)。
    if (![uuid isEqual:b5dWXExternalUUID]) {
        b5dWXExternalUUID = uuid;
        b5dWXSilenced = NO;
        b5dWXAnswered = NO;
    }
    b5dWXRinging = YES;
    B5DWXStartRing();
}

@interface B5DWXMonitor : NSObject
- (void)callObserver:(id)observer callChanged:(id)call;
@end
@implementation B5DWXMonitor
- (void)callObserver:(id)observer callChanged:(id)call {
    dispatch_async(dispatch_get_main_queue(), ^{
        B5DWXHandleCallChanged(call);
    });
}
@end

// 微信 delegate 的 proxy:过滤外部未接通通话,其余转发。
@interface B5DWXProxy : NSObject
@property (nonatomic, weak) id delegate;
- (void)callObserver:(id)observer callChanged:(id)call;
@end
@implementation B5DWXProxy
- (void)callObserver:(id)observer callChanged:(id)call {
    if (B5DWXOn() && B5DWXOwnPresent()) {
        NSUUID *uuid = B5DWXCallUUID(call);
        BOOL ended = B5DMsgBool(call,
            NSSelectorFromString(@"hasEnded"));
        BOOL connected = B5DMsgBool(call,
            NSSelectorFromString(@"hasConnected"));
        if (uuid && !B5DWXIsOwnUUID(uuid) && !connected && !ended)
            return; // 外部未接通:不让微信知道
    }
    id delegate = self.delegate;
    SEL sel = @selector(callObserver:callChanged:);
    if ([delegate respondsToSelector:sel])
        ((void (*)(id, SEL, id, id))objc_msgSend)(
            delegate, sel, observer, call);
}
- (BOOL)respondsToSelector:(SEL)sel {
    if (sel == @selector(callObserver:callChanged:)) return YES;
    return [self.delegate respondsToSelector:sel] ||
           [super respondsToSelector:sel];
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    NSMethodSignature *sig = [super methodSignatureForSelector:sel];
    if (!sig && self.delegate)
        sig = [self.delegate methodSignatureForSelector:sel];
    return sig;
}
- (void)forwardInvocation:(NSInvocation *)invocation {
    if ([self.delegate respondsToSelector:invocation.selector])
        [invocation invokeWithTarget:self.delegate];
}
@end
static char b5dWXProxyKey;

#pragma mark WX hooks(微信进程)

static id B5DWXProviderInit(id self, SEL _cmd, id configuration) {
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, configuration)
                : self;
}
static void B5DWXReportIncoming(id self, SEL _cmd, NSUUID *uuid,
                                id update, id completion) {
    if ([uuid isKindOfClass:[NSUUID class]]) {
        B5DWXEnsureState();
        [b5dWXOwnUUIDs addObject:uuid]; // 登记自有 UUID
    }
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(
            self, _cmd, uuid, update, completion);
}
static void B5DWXReportUpdated(id self, SEL _cmd, NSUUID *uuid,
                               id update) {
    if ([uuid isKindOfClass:[NSUUID class]]) {
        B5DWXEnsureState();
        [b5dWXOwnUUIDs addObject:uuid];
    }
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, id))orig)(self, _cmd, uuid, update);
}
static void B5DWXReportEnded(id self, SEL _cmd, NSUUID *uuid,
                             NSDate *date, NSInteger reason) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, id, NSInteger))orig)(
            self, _cmd, uuid, date, reason);
    if ([uuid isKindOfClass:[NSUUID class]]) {
        B5DWXEnsureState();
        [b5dWXOwnUUIDs removeObject:uuid];
        if (!B5DWXOwnPresent() && b5dWXExternalUUID)
            B5DWXClearExternal(YES);
    }
}
static id B5DWXControllerInit(id self, SEL _cmd) {
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : self;
}
static void B5DWXRequestTransaction(id self, SEL _cmd, id transaction,
                                    id completion) {
    // 登记 transaction 中各 action 的 callUUID 为自有。
    id actions = B5DMsg(transaction, @selector(actions));
    if ([actions isKindOfClass:[NSArray class]]) {
        B5DWXEnsureState();
        for (id action in (NSArray *)actions) {
            id uuid = B5DMsg(action,
                NSSelectorFromString(@"callUUID"));
            if ([uuid isKindOfClass:[NSUUID class]])
                [b5dWXOwnUUIDs addObject:uuid];
        }
    }
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, id))orig)(
            self, _cmd, transaction, completion);
}
static void B5DWXObserverSetDelegate(id self, SEL _cmd, id delegate,
                                     id queue) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    if (!delegate ||
        [delegate isKindOfClass:[B5DWXMonitor class]] ||
        [delegate isKindOfClass:[B5DWXProxy class]]) {
        ((void (*)(id, SEL, id, id))orig)(self, _cmd, delegate, queue);
        return;
    }
    B5DWXProxy *proxy =
        objc_getAssociatedObject(self, &b5dWXProxyKey);
    if (!proxy || proxy.delegate != delegate) {
        proxy = [[B5DWXProxy alloc] init];
        proxy.delegate = delegate;
        objc_setAssociatedObject(self, &b5dWXProxyKey, proxy,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ((void (*)(id, SEL, id, id))orig)(self, _cmd, proxy, queue);
}
static id B5DWXObserverCalls(id self, SEL _cmd) {
    IMP orig = B5DOrigFor(self, _cmd);
    id calls = orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
    if (!B5DWXOn() || !B5DWXOwnPresent() ||
        ![calls isKindOfClass:[NSArray class]])
        return calls;
    NSMutableArray *kept = [NSMutableArray array];
    for (id call in (NSArray *)calls) {
        NSUUID *uuid = B5DWXCallUUID(call);
        BOOL ended = B5DMsgBool(call,
            NSSelectorFromString(@"hasEnded"));
        BOOL connected = B5DMsgBool(call,
            NSSelectorFromString(@"hasConnected"));
        if (uuid && !B5DWXIsOwnUUID(uuid) && !connected && !ended)
            continue; // 过滤外部未接通
        [kept addObject:call];
    }
    return kept;
}
// 响铃期吞中断通知(伪造通知以 b5dWXFakePosting 放行)。
static BOOL B5DWXShouldSwallow(NSString *name) {
    return B5DWXOn() && b5dWXRinging && !b5dWXFakePosting &&
           [name isEqualToString:
               @"AVAudioSessionInterruptionNotification"];
}
static void B5DWXPostNotification(id self, SEL _cmd,
                                  NSNotification *notification) {
    if (B5DWXShouldSwallow(notification.name)) return;
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id))orig)(self, _cmd, notification);
}
static void B5DWXPostNotificationName2(id self, SEL _cmd, NSString *name,
                                       id object) {
    if (B5DWXShouldSwallow(name)) return;
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, id))orig)(self, _cmd, name, object);
}
static void B5DWXPostNotificationName(id self, SEL _cmd, NSString *name,
                                      id object, NSDictionary *userInfo) {
    if (B5DWXShouldSwallow(name)) return;
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(
            self, _cmd, name, object, userInfo);
}
// 外部已接通期间封锁微信抢音频:play / setActive:YES。
static BOOL B5DWXBlocking(void) {
    return B5DWXOn() && b5dWXAnswered && b5dWXExternalUUID != nil;
}
static BOOL B5DWXAudioPlayerPlay(id self, SEL _cmd) {
    if (B5DWXBlocking() && self != b5dWXRingtonePlayer) return NO;
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}
static void B5DWXPlayerPlay(id self, SEL _cmd) {
    if (B5DWXBlocking()) return;
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}
static BOOL B5DWXSetActive(id self, SEL _cmd, BOOL active,
                           NSError **error) {
    if (active && B5DWXBlocking()) return NO;
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((BOOL (*)(id, SEL, BOOL, NSError **))orig)(
                      self, _cmd, active, error)
                : NO;
}
static BOOL B5DWXSetActiveOptions(id self, SEL _cmd, BOOL active,
                                  NSUInteger options, NSError **error) {
    if (active && B5DWXBlocking()) return NO;
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((BOOL (*)(id, SEL, BOOL, NSUInteger, NSError **))orig)(
                      self, _cmd, active, options, error)
                : NO;
}

static void B5DWXDarwinCallback(CFNotificationCenterRef center,
                                void *observer, CFStringRef name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    NSString *notifyName = (__bridge NSString *)name;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([notifyName isEqualToString:kB5DSilenceNotify]) {
            // SpringBoard 音量/电源键:停铃,本次不再重启。
            b5dWXSilenced = YES;
            B5DWXStopRing();
        } else if (!B5DWXOn()) {
            // 关开关:停铃清状态,伪造过 Began 的补 Ended。
            B5DWXClearExternal(YES);
        }
    });
}

static void B5DInstallWXWeChat(void) {
    if (!B5DIsWeChat()) return;
    B5DWXEnsureState();
    dlopen("/System/Library/Frameworks/CallKit.framework/CallKit",
           RTLD_LAZY);
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation",
           RTLD_LAZY);
    Class provider = NSClassFromString(@"CXProvider");
    B5DSwizzleNamed(provider, @"initWithConfiguration:",
                    (IMP)B5DWXProviderInit);
    B5DSwizzleNamed(provider,
                    @"reportNewIncomingCallWithUUID:update:completion:",
                    (IMP)B5DWXReportIncoming);
    B5DSwizzleNamed(provider, @"reportCallWithUUID:updated:",
                    (IMP)B5DWXReportUpdated);
    B5DSwizzleNamed(provider,
                    @"reportCallWithUUID:endedAtDate:reason:",
                    (IMP)B5DWXReportEnded);
    Class controller = NSClassFromString(@"CXCallController");
    B5DSwizzle(controller, @selector(init),
               (IMP)B5DWXControllerInit);
    B5DSwizzleNamed(controller, @"requestTransaction:completion:",
                    (IMP)B5DWXRequestTransaction);
    Class observer = NSClassFromString(@"CXCallObserver");
    B5DSwizzleNamed(observer, @"setDelegate:queue:",
                    (IMP)B5DWXObserverSetDelegate);
    B5DSwizzleNamed(observer, @"calls", (IMP)B5DWXObserverCalls);
    B5DSwizzle([NSNotificationCenter class],
               @selector(postNotification:),
               (IMP)B5DWXPostNotification);
    B5DSwizzle([NSNotificationCenter class],
               @selector(postNotificationName:object:),
               (IMP)B5DWXPostNotificationName2);
    B5DSwizzle([NSNotificationCenter class],
               @selector(postNotificationName:object:userInfo:),
               (IMP)B5DWXPostNotificationName);
    B5DSwizzle(NSClassFromString(@"AVAudioPlayer"),
               @selector(play), (IMP)B5DWXAudioPlayerPlay);
    B5DSwizzle(NSClassFromString(@"AVPlayer"),
               @selector(play), (IMP)B5DWXPlayerPlay);
    Class session = NSClassFromString(@"AVAudioSession");
    B5DSwizzleNamed(session, @"setActive:error:",
                    (IMP)B5DWXSetActive);
    B5DSwizzleNamed(session, @"setActive:withOptions:error:",
                    (IMP)B5DWXSetActiveOptions);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterRef center =
            CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(
            center, NULL, B5DWXDarwinCallback,
            (__bridge CFStringRef)kB5DSilenceNotify, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(
            center, NULL, B5DWXDarwinCallback,
            CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    });
    // 开时自建 observer 监测外部通话(关时不建;已建的靠
    // callback 内判开关停铃清状态)。
    if (B5DWXOn() && !b5dWXObserver && observer) {
        b5dWXMonitor = [[B5DWXMonitor alloc] init];
        b5dWXObserver = [[observer alloc] init];
        SEL sel = NSSelectorFromString(@"setDelegate:queue:");
        if ([b5dWXObserver respondsToSelector:sel])
            ((void (*)(id, SEL, id, id))objc_msgSend)(
                b5dWXObserver, sel, b5dWXMonitor,
                dispatch_get_main_queue());
    }
    if (!B5DWXOn()) B5DWXClearExternal(YES);
}

#pragma mark WX hooks(SpringBoard 静音通知)

// 音量/电源键:post 静音通知停铃,再走 orig(不吞按键本身)。
static uintptr_t B5DWXSilenceKey(id self, SEL _cmd, uintptr_t a1, uintptr_t a2) {
    if (B5DWXOn()) B5DPostDarwin(kB5DSilenceNotify);
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((uintptr_t (*)(id, SEL, uintptr_t, uintptr_t))orig)(self, _cmd, a1, a2)
                : 0;
}
static void B5DInstallWXSpringBoard(void) {
    if (!B5DIsSpringBoard()) return;
    Class volume = objc_getClass("SBVolumeControl");
    for (NSString *name in @[@"increaseVolume", @"decreaseVolume",
                             @"_increaseVolume", @"_decreaseVolume",
                             ]) {
        B5DSwizzleNamed(volume, name, (IMP)B5DWXSilenceKey);
    }
    Class springBoard = objc_getClass("SpringBoard");
    for (NSString *name in @[@"_powerButtonDown", @"powerButtonDown",
                             @"handleLockButtonPress",
                             @"lockButtonDown", @"_lockButtonDown",
                             @"handlePowerButtonPress"]) {
        B5DSwizzleNamed(springBoard, name, (IMP)B5DWXSilenceKey);
    }
    for (NSString *className in @[@"SBLockHardwareButton",
                                  @"SBPowerHardwareButton"]) {
        Class cls = objc_getClass(className.UTF8String);
        for (NSString *name in @[@"buttonDown",
                                 @"performActionsForButtonDown",
                                 @"performActionsForButtonDownWithType:"]) {
            B5DSwizzleNamed(cls, name, (IMP)B5DWXSilenceKey);
        }
    }
}

#pragma mark - 入口

// 幂等:各段 MMSwizzle/MMAddMethod 本身幂等,observer/通知
// 注册以 dispatch_once/静态标志防重;按进程分流。无 ctor。
void MMInstallBatch5D(void) {
    B5DOrigInit();
    B5DInstallGradient();       // SpringBoard + mobiletimer
    B5DInstallStayPutFilters(); // AppStore + appstored
    B5DInstallStayPutUI();      // AppStore
    B5DInstallWXWeChat();       // 微信
    B5DInstallWXSpringBoard();  // SpringBoard
    // 私有类可能晚于首次调用加载:首次安装后延迟重试补装
    // (仅相关进程,UIKit 全进程注入的其它进程不空转)。
    if (!B5DIsSpringBoard() && !B5DIsMobileTimer() &&
        !B5DIsAppStore() && !B5DIsAppStored() && !B5DIsWeChat())
        return;
    static dispatch_once_t retryOnce;
    dispatch_once(&retryOnce, ^{
        for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallBatch5D(); });
        }
    });
}
