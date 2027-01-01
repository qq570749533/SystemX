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

// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char B5DMsgReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL B5DMsgReturnsObject(id obj, SEL sel) {
    return B5DMsgReturnType(obj, sel) == '@';
}
static BOOL B5DMsgReturnsBool(id obj, SEL sel) {
    char t = B5DMsgReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id B5DMsg(id obj, SEL sel) {
    if (!B5DMsgReturnsObject(obj, sel)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}
static BOOL B5DMsgBool(id obj, SEL sel) {
    if (!B5DMsgReturnsBool(obj, sel)) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}
static NSInteger B5DMsgInt(id obj, SEL sel) {
    char t = B5DMsgReturnType(obj, sel);
    if (!t || !strchr("qQiIlLsScCB", t)) return 0;
    if (t == 'i' || t == 'I' || t == 's' || t == 'S' ||
        t == 'c' || t == 'C' || t == 'B')
        return ((int (*)(id, SEL))objc_msgSend)(obj, sel);
    return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
}
// block 指针校验:先挡小整数/BOOL/未对齐指针(通用 IMP 里混入的
// NSInteger、BOOL*、tagged 值不能当对象解引用),再只做 isa 指针
// 等值比较(不解引用 isa 本身),命中已知 concrete block 类才算
// block。旧写法 object_getClassName 对任意指针解引用会崩,且类名
// 含 Block 的普通对象会误判。
static BOOL B5DIsBlock(id obj) {
    if (!obj) return NO;
    uintptr_t ptr = (uintptr_t)obj;
    if (ptr < 0x10000 || (ptr & 0x7) != 0) return NO;
    Class cls = object_getClass(obj);
    if (!cls) return NO;
    static Class blockClasses[8];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *names[] = {"__NSGlobalBlock__", "__NSMallocBlock__",
            "__NSStackBlock__", "__NSAutoBlock__",
            "__NSFinalizingBlock__", "__NSWeakBlockVariable__",
            "NSBlock", NULL};
        for (int i = 0; names[i] && i < 8; i++)
            blockClasses[i] = objc_getClass(names[i]);
    });
    for (int i = 0; i < 8; i++)
        if (blockClasses[i] && cls == blockClasses[i]) return YES;
    return NO;
}
static BOOL B5DIsObjectPtr(id obj) {
    return obj && (uintptr_t)obj >= 0x10000;
}
// 类型编码拆分:返回各类型首字符数组(结构体="{",指针="^",
// block/对象="@"),跳过偏移数字与 @"ClassName"、{Name=...} 内部。
// 方法编码为 [返回,self,_cmd,参...],block 签名为 [返回,block,参...]。
static NSArray<NSString *> *B5DTypeList(const char *types) {
    if (!types) return nil;
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    for (const char *p = types; *p; p++) {
        char c = *p;
        if (c >= '0' && c <= '9') continue;
        if (c == 'r' || c == 'n' || c == 'N' || c == 'o' || c == 'O' ||
            c == 'R' || c == 'V')
            continue; // 限定符
        if (c == '@') {
            [list addObject:@"@"];
            if (p[1] == '?') p++; // block
            else if (p[1] == '"') { // @"ClassName"
                p += 2;
                while (*p && *p != '"') p++;
            }
            continue;
        }
        if (c == '{' || c == '(') {
            [list addObject:[NSString stringWithFormat:@"%c", c]];
            char close = (c == '{') ? '}' : ')';
            int depth = 1;
            while (p[1] && depth > 0) {
                p++;
                if (*p == c) depth++;
                else if (*p == close) depth--;
            }
            continue;
        }
        if (c == '^') {
            [list addObject:@"^"];
            // 跳过被指类型(单个类型,结构体整体跳过)
            if (p[1] == '{' || p[1] == '(') {
                char open = p[1], close = (open == '{') ? '}' : ')';
                int depth = 0;
                p++;
                do {
                    if (*p == open) depth++;
                    else if (*p == close) depth--;
                    p++;
                } while (*p && depth > 0);
                p--;
            } else if (p[1]) {
                p++;
                if (*p == '@' && p[1] == '?') p++;
            }
            continue;
        }
        [list addObject:[NSString stringWithFormat:@"%c", c]];
    }
    return list;
}
// block 签名(BLOCK_HAS_SIGNATURE 才有);取不到返回 nil,调用方
// 不包装、原样透传,避免按猜的签名调 block。
static NSArray<NSString *> *B5DBlockTypes(id block) {
    if (!B5DIsBlock(block)) return nil;
    struct { void *isa; int flags; int reserved; void *invoke;
             void *descriptor; } *layout = (__bridge void *)block;
    if (!(layout->flags & (1 << 30))) return nil; // 无签名
    if (!layout->descriptor || !layout->invoke) return nil;
    uintptr_t *fields = layout->descriptor;
    // descriptor: reserved,size,[copy,dispose,]signature
    const char *sig = (layout->flags & (1 << 25))
        ? (const char *)fields[4] : (const char *)fields[2];
    return sig ? B5DTypeList(sig) : nil;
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
static BOOL B5DSwizzle(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return NO;
    if (!class_getInstanceMethod(cls, sel)) return NO;
    B5DOrigInit();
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
static char B5DReturnType(Method m) {
    const char *types = method_getTypeEncoding(m);
    return types ? types[0] : 0;
}
// 精确表安装:方法不存在、参数个数/类型与表不符一律不装。
// argTypes 每字符一参:@=对象,B=BOOL(B/c),q=整数(qQ/iI/lL/sS),
// d=double,f=float,*=任意(但 f/d/结构体不许,通用寄存器透传会丢)。
// returnType 0=任意(@/v/B/c),否则须一致。
static BOOL B5DSwizzleExact(Class cls, NSString *selName, IMP imp,
                            NSString *argTypes, char returnType) {
    if (!cls || !selName || !imp) return NO;
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    NSArray<NSString *> *types =
        B5DTypeList(method_getTypeEncoding(m));
    if (types.count < 3) return NO;
    if (types.count - 3 != argTypes.length) return NO;
    char rt = [types[0] characterAtIndex:0];
    if (returnType) {
        if (rt != returnType) return NO;
    } else if (rt != '@' && rt != 'v' && rt != 'B' && rt != 'c') {
        return NO;
    }
    for (NSUInteger i = 0; i < argTypes.length; i++) {
        char want = [argTypes characterAtIndex:i];
        char got = [types[i + 3] characterAtIndex:0];
        BOOL ok = NO;
        switch (want) {
            case '@': ok = (got == '@'); break;
            case 'B': ok = (got == 'B' || got == 'c'); break;
            case 'q': ok = strchr("qQiIlLsScC", got) != NULL; break;
            case 'd': ok = (got == 'd'); break;
            case 'f': ok = (got == 'f'); break;
            case '*': ok = (got != 'f' && got != 'd' &&
                            got != '{' && got != '('); break;
            default: ok = (got == want); break;
        }
        if (!ok) return NO;
    }
    return B5DSwizzle(cls, sel, imp);
}

#pragma mark - 1. GradientSound gradientSoundEnabled
// 精确三 hook(TLAlertQueuePlayerController,不再候选名扫描):
//  _initiateAudioPlaybackForStateDescriptor:audioVolumeRampingDuration:
//    (id,double) 合格时 orig 传 rampingDuration=0 关系统渐入,
//    自己渐入;不合格/开关关原样传。
//  _stopPlaybackForStateDescriptor:withOptions:
//    playerWasAlreadyPausedExternally: (id,NSUInteger,BOOL)
//  _destroyQueuePlayerForStateDescriptor: (id)
// 合格判定:descriptor.playingAlert.configuration.type==14,或
// type==13 且 preview(configuration/playingAlert 的 preview/
// isPreview 为真)。播放器只认 controller 的 _queuePlayer ivar
// (向上找类,校验对象 ivar 且 volume/setVolume: 为 float/double
// 签名),不扫其它 ivar。target 音量记录后压到 1%,50ms timer 按
// 0.01+0.99p^2 抬升,ramp 时长=asset duration/2(currentItem.asset
// 的 CMTime,取不到不压音量直接放行),抬满/stop/destroy/关开关
// 均恢复 target。安装时按 type encoding 校验三方法签名,不符不装。

static BOOL B5DGradientOn(void) { return MMOnDefaultOff(kB5DGradient); }

@interface B5DGradientState : NSObject
@property (nonatomic, weak) id controller;
@property (nonatomic, weak) id player;
@property (nonatomic, weak) id descriptor;
@property (nonatomic, assign) float targetVolume;
@property (nonatomic, assign) BOOL hasTarget;
@property (nonatomic, assign) NSTimeInterval startTime;
@property (nonatomic, assign) NSTimeInterval rampDuration;
@property (nonatomic, strong) NSTimer *timer;
@end
@implementation B5DGradientState
@end
static char b5dGradientStateKey;
static NSMutableSet<B5DGradientState *> *b5dGradientActive;

static BOOL B5DVolumeAccessors(id obj, BOOL *isDouble) {
    if (!B5DIsObjectPtr(obj)) return NO;
    Method g = class_getInstanceMethod([obj class], @selector(volume));
    Method s = class_getInstanceMethod([obj class],
                                       @selector(setVolume:));
    if (!g || !s) return NO;
    NSArray<NSString *> *gt =
        B5DTypeList(method_getTypeEncoding(g));
    NSArray<NSString *> *st =
        B5DTypeList(method_getTypeEncoding(s));
    if (gt.count != 3 || st.count != 4) return NO;
    char rt = [gt[0] characterAtIndex:0];
    char at = [st[3] characterAtIndex:0];
    if ((rt != 'f' && rt != 'd') || at != rt) return NO;
    if (isDouble) *isDouble = (rt == 'd');
    return YES;
}
static float B5DGetVolume(id player) {
    BOOL dbl = NO;
    if (!B5DVolumeAccessors(player, &dbl)) return 1.0f;
    double v = dbl ? ((double (*)(id, SEL))objc_msgSend)(
                         player, @selector(volume))
                   : (double)((float (*)(id, SEL))objc_msgSend)(
                         player, @selector(volume));
    return (float)v;
}
static void B5DSetVolume(id player, float volume) {
    BOOL dbl = NO;
    if (!B5DVolumeAccessors(player, &dbl)) return;
    if (dbl)
        ((void (*)(id, SEL, double))objc_msgSend)(
            player, @selector(setVolume:), volume);
    else
        ((void (*)(id, SEL, float))objc_msgSend)(
            player, @selector(setVolume:), volume);
}
// 只认 _queuePlayer ivar(本类或父类),校验对象类型与音量签名。
static id B5DQueuePlayer(id controller) {
    if (!B5DIsObjectPtr(controller)) return nil;
    for (Class c = [controller class]; c; c = class_getSuperclass(c)) {
        Ivar ivar = class_getInstanceVariable(c, "_queuePlayer");
        if (!ivar) continue;
        const char *type = ivar_getTypeEncoding(ivar);
        if (!type || type[0] != '@') return nil;
        id player = object_getIvar(controller, ivar);
        return B5DVolumeAccessors(player, NULL) ? player : nil;
    }
    return nil;
}
static BOOL B5DGradientShouldRamp(id descriptor) {
    if (!B5DIsObjectPtr(descriptor)) return NO;
    id playingAlert = B5DMsg(descriptor,
        NSSelectorFromString(@"playingAlert"));
    if (!B5DIsObjectPtr(playingAlert)) return NO;
    id configuration = B5DMsg(playingAlert,
        NSSelectorFromString(@"configuration"));
    if (!B5DIsObjectPtr(configuration)) return NO;
    SEL typeSel = NSSelectorFromString(@"type");
    if (![configuration respondsToSelector:typeSel]) return NO;
    Method m = class_getInstanceMethod([configuration class], typeSel);
    NSArray<NSString *> *types =
        m ? B5DTypeList(method_getTypeEncoding(m)) : nil;
    if (types.count != 3 ||
        !strchr("qQiIlLsScC", [types[0] characterAtIndex:0]))
        return NO;
    NSInteger type = B5DMsgInt(configuration, typeSel);
    if (type == 14) return YES;
    if (type != 13) return NO;
    for (id obj in @[configuration, playingAlert]) {
        for (NSString *name in @[@"preview", @"isPreview"]) {
            SEL sel = NSSelectorFromString(name);
            if (![obj respondsToSelector:sel]) continue;
            Method pm = class_getInstanceMethod(object_getClass(obj), sel);
            NSArray<NSString *> *pt =
                pm ? B5DTypeList(method_getTypeEncoding(pm)) : nil;
            if (pt.count == 3 &&
                ([pt[0] isEqualToString:@"B"] ||
                 [pt[0] isEqualToString:@"c"]) &&
                B5DMsgBool(obj, sel))
                return YES;
        }
    }
    return NO;
}
typedef struct {
    int64_t value;
    int32_t timescale;
    uint32_t flags;
    int64_t epoch;
} B5DCMTime;
// asset duration(currentItem.asset 优先,其次 currentItem),
// CMTime 结构体返回,校验编码含 CMTime 且非 indefinite/无穷。
static NSTimeInterval B5DAssetDuration(id player) {
    id item = B5DMsg(player, NSSelectorFromString(@"currentItem"));
    id asset = B5DIsObjectPtr(item)
        ? B5DMsg(item, NSSelectorFromString(@"asset")) : nil;
    for (id obj in @[asset ?: [NSNull null], item ?: [NSNull null]]) {
        if (!B5DIsObjectPtr(obj) ||
            [obj isKindOfClass:[NSNull class]])
            continue;
        SEL sel = NSSelectorFromString(@"duration");
        if (![obj respondsToSelector:sel]) continue;
        Method m = class_getInstanceMethod(object_getClass(obj), sel);
        const char *enc = m ? method_getTypeEncoding(m) : NULL;
        if (!enc || enc[0] != '{' || !strstr(enc, "CMTime")) continue;
        B5DCMTime t = ((B5DCMTime (*)(id, SEL))objc_msgSend)(obj, sel);
        // flags: Valid=1, PositiveInfinity=4, NegativeInfinity=8,
        // Indefinite=16。
        if (t.timescale > 0 && t.value > 0 &&
            !(t.flags & (4 | 8 | 16)))
            return (NSTimeInterval)t.value / (NSTimeInterval)t.timescale;
    }
    return 0;
}

static void B5DGradientRestore(B5DGradientState *state) {
    if (!state) return;
    [state.timer invalidate];
    state.timer = nil;
    if (state.hasTarget && state.player)
        B5DSetVolume(state.player, state.targetVolume);
    state.hasTarget = NO;
    [b5dGradientActive removeObject:state];
}
static void B5DGradientRestoreAll(void) {
    for (B5DGradientState *state in [b5dGradientActive copy])
        B5DGradientRestore(state);
}
static void B5DGradientTick(NSTimer *timer) {
    B5DGradientState *state = timer.userInfo;
    if (!state) return;
    if (!B5DGradientOn() || !state.controller || !state.player) {
        B5DGradientRestore(state); // 关开关恢复
        return;
    }
    NSTimeInterval elapsed =
        [NSDate timeIntervalSinceReferenceDate] - state.startTime;
    double p = state.rampDuration > 0 ? elapsed / state.rampDuration : 1;
    if (p >= 1.0) {
        B5DGradientRestore(state); // 抬满恢复 target
        return;
    }
    if (p < 0) p = 0;
    double fraction = 0.01 + 0.99 * p * p;
    B5DSetVolume(state.player,
                 (float)(state.targetVolume * fraction));
}
@interface B5DGradientState (B5DTick)
+ (void)b5d_tick:(NSTimer *)timer;
@end
@implementation B5DGradientState (B5DTick)
+ (void)b5d_tick:(NSTimer *)timer { B5DGradientTick(timer); }
@end

// target 已由调用方记录(播放前/orig 后),此处压 1% 并起 timer。
static void B5DGradientBegin(id controller, id descriptor, id player,
                             float target) {
    NSTimeInterval duration = B5DAssetDuration(player);
    B5DGradientState *state =
        objc_getAssociatedObject(controller, &b5dGradientStateKey);
    if (!state) {
        state = [[B5DGradientState alloc] init];
        objc_setAssociatedObject(controller, &b5dGradientStateKey,
                                 state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [state.timer invalidate];
    state.timer = nil;
    if (duration <= 0) {
        // asset 时长取不到:恢复本次压低的 player 到 target。
        if (player) B5DSetVolume(player, target);
        else if (state.hasTarget && state.player)
            B5DSetVolume(state.player, state.targetVolume);
        state.hasTarget = NO;
        [b5dGradientActive removeObject:state];
        return;
    }
    if (!b5dGradientActive)
        b5dGradientActive = [NSMutableSet set];
    state.controller = controller;
    state.player = player;
    state.descriptor = descriptor;
    state.targetVolume = fminf(fmaxf(target, 0.0f), 1.0f);
    state.hasTarget = YES;
    state.rampDuration = duration / 2.0;
    state.startTime = [NSDate timeIntervalSinceReferenceDate];
    B5DSetVolume(player, state.targetVolume * 0.01f); // 压 1%
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.05
                                             target:[B5DGradientState class]
                                           selector:@selector(b5d_tick:)
                                           userInfo:state
                                            repeats:YES];
    state.timer = timer;
    [b5dGradientActive addObject:state];
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
}

static void B5DGradientInitiate(id self, SEL _cmd, id descriptor,
                                double rampDuration) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    if (!B5DGradientOn() || !B5DGradientShouldRamp(descriptor)) {
        // 不合格/关:先恢复本 controller 的旧渐入,再原样 orig。
        B5DGradientState *state =
            objc_getAssociatedObject(self, &b5dGradientStateKey);
        if (state) B5DGradientRestore(state);
        ((void (*)(id, SEL, id, double))orig)(self, _cmd, descriptor,
                                              rampDuration);
        return;
    }
    // 播放前已有 _queuePlayer 时先记录 target 并压 1%,避免 orig
    // 起播瞬间满音量;orig 传 0 关系统自带渐入。
    id playerBefore = B5DQueuePlayer(self);
    B5DGradientState *state =
        objc_getAssociatedObject(self, &b5dGradientStateKey);
    float target = 0;
    BOOL haveTarget = NO;
    if (playerBefore) {
        target = (state && state.hasTarget &&
                  state.player == playerBefore)
            ? state.targetVolume
            : B5DGetVolume(playerBefore);
        haveTarget = YES;
        B5DSetVolume(playerBefore, target * 0.01f);
    }
    ((void (*)(id, SEL, id, double))orig)(self, _cmd, descriptor, 0);
    id player = B5DQueuePlayer(self);
    if (!player) {
        if (playerBefore && haveTarget)
            B5DSetVolume(playerBefore, target);
        return;
    }
    if (player != playerBefore || !haveTarget)
        target = B5DGetVolume(player); // 新播放器:记录其 target
    if (B5DGradientOn())
        B5DGradientBegin(self, descriptor, player, target);
    else
        B5DSetVolume(player, target); // 起播间隙关了开关:恢复
}
static void B5DGradientStopPlayback(id self, SEL _cmd, id descriptor,
                                    NSUInteger options,
                                    BOOL playerWasAlreadyPaused) {
    B5DGradientState *state =
        objc_getAssociatedObject(self, &b5dGradientStateKey);
    BOOL match = state && (!state.descriptor || !descriptor ||
                           state.descriptor == descriptor);
    if (match) {
        [state.timer invalidate]; // 先停 timer,orig 后再恢复音量
        state.timer = nil;
    }
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id, NSUInteger, BOOL))orig)(
            self, _cmd, descriptor, options, playerWasAlreadyPaused);
    if (match) B5DGradientRestore(state);
}
static void B5DGradientDestroy(id self, SEL _cmd, id descriptor) {
    B5DGradientState *state =
        objc_getAssociatedObject(self, &b5dGradientStateKey);
    BOOL match = state && (!state.descriptor || !descriptor ||
                           state.descriptor == descriptor);
    if (match) {
        [state.timer invalidate];
        state.timer = nil;
    }
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, id))orig)(self, _cmd, descriptor);
    if (match) B5DGradientRestore(state);
}

static void B5DInstallGradient(void) {
    if (!B5DIsSpringBoard() && !B5DIsMobileTimer()) return;
    if (!B5DGradientOn()) B5DGradientRestoreAll(); // 关恢复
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
    B5DSwizzleExact(cls,
        @"_initiateAudioPlaybackForStateDescriptor:"
         "audioVolumeRampingDuration:",
        (IMP)B5DGradientInitiate, @"@d", 'v');
    B5DSwizzleExact(cls,
        @"_stopPlaybackForStateDescriptor:withOptions:"
         "playerWasAlreadyPausedExternally:",
        (IMP)B5DGradientStopPlayback, @"@*B", 'v'); // withOptions 整数/对象均同寄存器
    B5DSwizzleExact(cls,
        @"_destroyQueuePlayerForStateDescriptor:",
        (IMP)B5DGradientDestroy, @"@", 'v');
}

#pragma mark - 2. StayPut stayPutEnabled
// 机制:AppStore + appstored 进程。屏蔽列表存 com.systembox
// 偏好键 stayPutBlockedApps(NSArray<NSString*> bundleID);
// MMNumber 读不到数组,故自读 CFPreferences com.systembox 域,
// 读不到再直读偏好文件(jbroot 扫描同 MergedMore 写法)。
// 过滤点为精确类/选择器表(不再按类扫描方法名):AppStore 侧
// AppUpdatesDatabaseTransaction merge(7 参,过滤第 1 参集合,
// removedBundleIDs 参并入屏蔽列表)、AppUpdatesDatabaseSession
// enumerate(block 包装跳过被屏蔽项)/updateForBundleID(被屏蔽
// 返回 nil);UpdatesManager/UpdatesService 与 appstored 侧
// ASDUpdatesService/ASDSoftwareUpdatesStore 各四式:getter 返回
// 过滤、reload(completion 结果过滤)、updateAll(首参 NSInteger,
// predicate block 返回 BOOL 时被屏蔽项判 NO)、predicate getter;
// 另角标 reloadApplicationBadgeWithReason: 先刷新屏蔽缓存再
// orig。表内每条按 type encoding 校验参数个数/类型,不符不装;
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
// 保存屏蔽列表:只经 CFPreferences 写单个键并同步,不整文件
// 回写 com.systembox.plist(整文件回写会覆盖读后被设置页改的
// 其它键,且沙盒直写偏好文件不可靠)。写后发 Darwin 通知让
// appstored/AppStore 另一侧刷新缓存。
static void B5DSaveBlockedApps(NSSet<NSString *> *blocked) {
    NSArray<NSString *> *list =
        [blocked.allObjects sortedArrayUsingSelector:@selector(compare:)];
    CFPreferencesSetValue((__bridge CFStringRef)kB5DBlockedKey,
                          (__bridge CFPropertyListRef)list,
                          CFSTR("com.systembox"),
                          kCFPreferencesCurrentUser,
                          kCFPreferencesAnyHost);
    CFPreferencesSynchronize(CFSTR("com.systembox"),
                             kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost);
    B5DInvalidateBlockedCache();
    B5DBlockedApps(YES);
    B5DPostDarwin(kB5DStayPutNotify);
    B5DPostDarwin(@"com.systembox.prefschanged");
}

// 从更新对象提取 bundleID:字符串本身、字典键、常见属性,
// 及一层嵌套(item/metadata/app 等)。取不到返回 nil(不过滤)。
static NSString *B5DBundleIDOf(id obj, int depth) {
    if (!B5DIsObjectPtr(obj) || depth > 2) return nil;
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
    if (!B5DIsObjectPtr(obj) || !B5DStayPutOn()) return obj;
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

// predicate block 包装:签名须为 BOOL (^)(id),被屏蔽项判 NO,
// 其余交原 predicate;签名不符原样透传,不按猜的签名调用。
static id B5DSPWrapPredicate(id predicate) {
    NSArray<NSString *> *types = B5DBlockTypes(predicate);
    if (types.count != 3 || ![types[0] isEqualToString:@"B"] ||
        ![types[2] isEqualToString:@"@"])
        return predicate;
    BOOL (^origBlock)(id) = (BOOL (^)(id))predicate;
    return ^BOOL(id item) {
        if (B5DIsBlocked(item)) return NO;
        return origBlock(item);
    };
}
// completion block 包装:签名须为 void (^)(id,...),只过滤第 1
// 个对象参(集合才过滤,非集合原样),其余参按签名个数透传。
static id B5DSPWrapCompletion(id completion) {
    NSArray<NSString *> *types = B5DBlockTypes(completion);
    if (types.count < 3 || ![types[0] isEqualToString:@"v"] ||
        ![types[2] isEqualToString:@"@"])
        return completion;
    NSUInteger argc = types.count - 2;
    if (argc == 1) {
        void (^origBlock)(id) = (void (^)(id))completion;
        return ^(id x) { origBlock(B5DFilterCollection(x)); };
    }
    if (argc == 2 && [types[3] isEqualToString:@"@"]) {
        void (^origBlock)(id, id) = (void (^)(id, id))completion;
        return ^(id x, id y) { origBlock(B5DFilterCollection(x), y); };
    }
    if (argc == 3 && [types[3] isEqualToString:@"@"] &&
        [types[4] isEqualToString:@"@"]) {
        void (^origBlock)(id, id, id) =
            (void (^)(id, id, id))completion;
        return ^(id x, id y, id z) {
            origBlock(B5DFilterCollection(x), y, z);
        };
    }
    return completion;
}
// enumerate block 包装:按签名区分 (update)、(update,stop*)、
// (key,update)、(key,update,stop*);stop 指针不判 bundleID。
// 签名不符原样透传。
static id B5DSPWrapEnumerateBlock(id block) {
    NSArray<NSString *> *types = B5DBlockTypes(block);
    if (types.count < 3 || ![types[0] isEqualToString:@"v"] ||
        ![types[2] isEqualToString:@"@"])
        return block;
    NSUInteger argc = types.count - 2;
    if (argc == 1) {
        void (^origBlock)(id) = (void (^)(id))block;
        return ^(id x) {
            if (!B5DIsBlocked(x)) origBlock(x);
        };
    }
    if (argc == 2 && [types[3] isEqualToString:@"^"]) {
        void (^origBlock)(id, BOOL *) = (void (^)(id, BOOL *))block;
        return ^(id x, BOOL *stop) {
            if (!B5DIsBlocked(x)) origBlock(x, stop);
        };
    }
    if (argc == 2 && [types[3] isEqualToString:@"@"]) {
        void (^origBlock)(id, id) = (void (^)(id, id))block;
        return ^(id k, id x) {
            if (!B5DIsBlocked(k) && !B5DIsBlocked(x))
                origBlock(k, x);
        };
    }
    if (argc == 3 && [types[3] isEqualToString:@"@"] &&
        [types[4] isEqualToString:@"^"]) {
        void (^origBlock)(id, id, BOOL *) =
            (void (^)(id, id, BOOL *))block;
        return ^(id k, id x, BOOL *stop) {
            if (!B5DIsBlocked(k) && !B5DIsBlocked(x))
                origBlock(k, x, stop);
        };
    }
    return block;
}

// merge(7 参):过滤第 1 参集合;选择器含 removedBundleIDs 且
// 第 2 参为字符串集合时把屏蔽列表并入,让已入库的被屏蔽更新
// 一并移除。其余参原样透传(安装时已校验无 float/double/结构体)。
// a3-a7 类型未知(对象/整数/options/block 混杂):void* 原样透传,
// 禁止写 id(ARC retain 标量伪对象崩)。返回分 id/void 两版,
// 安装时按真实 encoding 选,禁止 void 方法套 id 返回(伪对象
// 被 autorelease,pool pop 崩)。
static id B5DSPMerge7(id self, SEL _cmd, id a1, id a2, void *a3,
                      void *a4, void *a5, void *a6, void *a7) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    id removed = a2;
    if (B5DStayPutOn() &&
        [NSStringFromSelector(_cmd)
            containsString:@"removedBundleIDs"]) {
        NSSet<NSString *> *blocked = B5DBlockedApps(NO);
        BOOL stringCollection =
            [a2 isKindOfClass:[NSArray class]] ||
            [a2 isKindOfClass:[NSSet class]];
        if (blocked.count && stringCollection) {
            BOOL allStrings = YES;
            for (id item in a2)
                if (![item isKindOfClass:[NSString class]])
                    allStrings = NO;
            if (allStrings) {
                NSMutableSet *merged =
                    [NSMutableSet setWithSet:blocked];
                [merged addObjectsFromArray:
                    [a2 isKindOfClass:[NSArray class]]
                        ? (NSArray *)a2 : [(NSSet *)a2 allObjects]];
                removed = [a2 isKindOfClass:[NSArray class]]
                    ? (id)[merged allObjects] : (id)[merged copy];
            }
        }
    }
    return ((id (*)(id, SEL, id, id, void *, void *, void *, void *,
                    void *))orig)(
        self, _cmd, B5DFilterCollection(a1), removed, a3, a4, a5,
        a6, a7);
}
static void B5DSPMerge7Void(id self, SEL _cmd, id a1, id a2, void *a3,
                            void *a4, void *a5, void *a6, void *a7) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    // 与 id 版相同的过滤/合并已在 B5DSPMerge7 内;此处不能调它
    // (orig 为 void 时 id 版会 autorelease 垃圾 x0),故只做
    // 第 1 参过滤后直调 void orig,removed 合并在 void 版省略
    // (角标/getter 过滤兜底)。
    ((void (*)(id, SEL, id, id, void *, void *, void *, void *,
               void *))orig)(
        self, _cmd, B5DFilterCollection(a1), a2, a3, a4, a5, a6, a7);
}
// enumerate(1 参 block):包装 block,被屏蔽项不回调。
static id B5DSPEnumerateWrapped(id block) {
    return (B5DStayPutOn() && B5DBlockedApps(NO).count)
        ? B5DSPWrapEnumerateBlock(block) : block;
}
static id B5DSPEnumerate(id self, SEL _cmd, id block) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    return ((id (*)(id, SEL, id))orig)(
        self, _cmd, B5DSPEnumerateWrapped(block));
}
static void B5DSPEnumerateVoid(id self, SEL _cmd, id block) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    ((void (*)(id, SEL, id))orig)(
        self, _cmd, B5DSPEnumerateWrapped(block));
}
// updateForBundleID(1 参):被屏蔽直接返回 nil,不调 orig。
static id B5DSPUpdateFor(id self, SEL _cmd, id bundleID) {
    if (B5DIsBlocked(bundleID)) return nil;
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, bundleID)
                : nil;
}
// getter(无参):orig 结果集合过滤后返回。
static id B5DSPGetter(id self, SEL _cmd) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    return B5DFilterCollection(((id (*)(id, SEL))orig)(self, _cmd));
}
// predicate getter(1 参 BOOL block):包装 predicate,结果再过滤。
static id B5DSPPredicateGetter(id self, SEL _cmd, id predicate) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    id result = ((id (*)(id, SEL, id))orig)(
        self, _cmd, B5DSPWrapPredicate(predicate));
    return B5DFilterCollection(result);
}
// reload(无参):原样 orig,靠 merge/getter/predicate 已过滤。
static id B5DSPReload(id self, SEL _cmd) {
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
}
static void B5DSPReloadVoid(id self, SEL _cmd) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}
// reload/get completion(1 参 block):回调集合结果过滤。
static id B5DSPCompletion(id self, SEL _cmd, id completion) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    return ((id (*)(id, SEL, id))orig)(
        self, _cmd, B5DSPWrapCompletion(completion));
}
static void B5DSPCompletionVoid(id self, SEL _cmd, id completion) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    ((void (*)(id, SEL, id))orig)(
        self, _cmd, B5DSPWrapCompletion(completion));
}
// updateAll:首参 NSInteger(reason/options,不是集合,禁止当 id
// 过滤),其余参中 predicate block(BOOL 返回)包装判 NO、
// completion block 结果过滤、集合参过滤。表内条目最多 4 参。
// 参数个数必须与 selector 精确一致:多声明的 id 参数会 retain
// 调用方未设置的垃圾寄存器。2/3 参各一版,返回再分 id/void。
static id B5DSPWrapUpdateArg(SEL cmd, id arg) {
    if (B5DIsBlock(arg)) {
        NSArray<NSString *> *types = B5DBlockTypes(arg);
        BOOL hasPredicate =
            [NSStringFromSelector(cmd) containsString:@"redicate"];
        if (hasPredicate && types.count &&
            [types[0] isEqualToString:@"B"])
            return B5DSPWrapPredicate(arg);
        return B5DSPWrapCompletion(arg);
    }
    return B5DFilterCollection(arg);
}
static id B5DSPUpdateAll3(id self, SEL _cmd, NSInteger a1, id a2,
                          id a3) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    return ((id (*)(id, SEL, NSInteger, id, id))orig)(
        self, _cmd, a1, B5DSPWrapUpdateArg(_cmd, a2),
        B5DSPWrapUpdateArg(_cmd, a3));
}
static void B5DSPUpdateAll3Void(id self, SEL _cmd, NSInteger a1,
                                id a2, id a3) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    ((void (*)(id, SEL, NSInteger, id, id))orig)(
        self, _cmd, a1, B5DSPWrapUpdateArg(_cmd, a2),
        B5DSPWrapUpdateArg(_cmd, a3));
}
static id B5DSPUpdateAll2(id self, SEL _cmd, NSInteger a1, id a2) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return nil;
    return ((id (*)(id, SEL, NSInteger, id))orig)(
        self, _cmd, a1, B5DSPWrapUpdateArg(_cmd, a2));
}
static void B5DSPUpdateAll2Void(id self, SEL _cmd, NSInteger a1,
                                id a2) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (!orig) return;
    ((void (*)(id, SEL, NSInteger, id))orig)(
        self, _cmd, a1, B5DSPWrapUpdateArg(_cmd, a2));
}
static id B5DSPUpdateAll1(id self, SEL _cmd, NSInteger a1) {
    IMP orig = B5DOrigFor(self, _cmd);
    return orig
        ? ((id (*)(id, SEL, NSInteger))orig)(self, _cmd, a1) : nil;
}
static void B5DSPUpdateAll1Void(id self, SEL _cmd, NSInteger a1) {
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, NSInteger))orig)(self, _cmd, a1);
}
// 角标:先刷新屏蔽缓存(角标计数走 getter/merge 过滤后的数据),
// 再 orig。reason 整数/对象同寄存器,按 id 透传。
static id B5DSPBadge(id self, SEL _cmd, void *reason) {
    B5DInvalidateBlockedCache();
    B5DBlockedApps(YES);
    IMP orig = B5DOrigFor(self, _cmd);
    return orig ? ((id (*)(id, SEL, void *))orig)(self, _cmd, reason)
                : nil;
}
static void B5DSPBadgeVoid(id self, SEL _cmd, void *reason) {
    B5DInvalidateBlockedCache();
    B5DBlockedApps(YES);
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, void *))orig)(self, _cmd, reason);
}

static void B5DSPDarwinCallback(CFNotificationCenterRef center,
                                void *observer, CFStringRef name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    B5DInvalidateBlockedCache();
    B5DBlockedApps(YES);
}
// 按真实返回类型选版安装:id 返回装 idImp,void 装 voidImp,
// 其它返回(BOOL/标量/结构体)不装,防伪对象 autorelease。
static BOOL B5DSwizzleReturnVariants(Class cls, NSString *selName,
                                     IMP idImp, NSString *argTypes,
                                     IMP voidImp) {
    if (B5DSwizzleExact(cls, selName, idImp, argTypes, '@'))
        return YES;
    return B5DSwizzleExact(cls, selName, voidImp, argTypes, 'v');
}
// UpdatesManager/UpdatesService/ASD 两类共用四式表:
// getter / reload / updateAll(首参 NSInteger)/ predicate。
static void B5DSPInstallFourForms(Class cls) {
    if (!cls) return;
    for (NSString *name in @[@"availableUpdates",
                             @"getAvailableUpdates",
                             @"allAvailableUpdates",
                             @"softwareUpdates",
                             @"updates"])
        B5DSwizzleExact(cls, name, (IMP)B5DSPGetter, @"", '@');
    for (NSString *name in @[@"reloadAvailableUpdates",
                             @"reloadUpdates",
                             @"reloadSoftwareUpdates"])
        B5DSwizzleReturnVariants(cls, name, (IMP)B5DSPReload, @"",
                                 (IMP)B5DSPReloadVoid);
    for (NSString *name in @[@"reloadAvailableUpdatesWithCompletion:",
                             @"reloadUpdatesWithCompletion:",
                             @"getAvailableUpdatesWithCompletion:",
                             @"availableUpdatesWithCompletion:"])
        B5DSwizzleReturnVariants(cls, name, (IMP)B5DSPCompletion, @"@",
                                 (IMP)B5DSPCompletionVoid);
    for (NSString *name in @[@"availableUpdatesWithPredicate:",
                             @"availableUpdatesMatchingPredicate:",
                             @"updatesWithPredicate:",
                             @"softwareUpdatesWithPredicate:"])
        B5DSwizzleExact(cls, name, (IMP)B5DSPPredicateGetter,
                        @"@", '@');
    // updateAll 首参 NSInteger;含 predicate 的条目包装 BOOL block。
    B5DSwizzleReturnVariants(cls, @"updateAllWithReason:predicate:completion:",
                    (IMP)B5DSPUpdateAll3, @"q@@", (IMP)B5DSPUpdateAll3Void);
    B5DSwizzleReturnVariants(cls,
                    @"updateAllAppsWithReason:predicate:completion:",
                    (IMP)B5DSPUpdateAll3, @"q@@", (IMP)B5DSPUpdateAll3Void);
    B5DSwizzleReturnVariants(cls, @"updateAllWithOptions:predicate:completion:",
                    (IMP)B5DSPUpdateAll3, @"q@@", (IMP)B5DSPUpdateAll3Void);
    B5DSwizzleReturnVariants(cls, @"updateAllWithReason:predicate:",
                    (IMP)B5DSPUpdateAll2, @"q@", (IMP)B5DSPUpdateAll2Void);
    B5DSwizzleReturnVariants(cls, @"updateAllAppsWithReason:predicate:",
                    (IMP)B5DSPUpdateAll2, @"q@", (IMP)B5DSPUpdateAll2Void);
    B5DSwizzleReturnVariants(cls, @"updateAllWithReason:completion:",
                    (IMP)B5DSPUpdateAll2, @"q@", (IMP)B5DSPUpdateAll2Void);
    B5DSwizzleReturnVariants(cls, @"updateAllAppsWithReason:completion:",
                    (IMP)B5DSPUpdateAll2, @"q@", (IMP)B5DSPUpdateAll2Void);
    B5DSwizzleReturnVariants(cls, @"updateAllWithReason:",
                             (IMP)B5DSPUpdateAll1, @"q",
                             (IMP)B5DSPUpdateAll1Void);
    B5DSwizzleReturnVariants(cls, @"updateAllAppsWithReason:",
                             (IMP)B5DSPUpdateAll1, @"q",
                             (IMP)B5DSPUpdateAll1Void);
    B5DSwizzleReturnVariants(cls, @"reloadApplicationBadgeWithReason:",
                             (IMP)B5DSPBadge, @"*",
                             (IMP)B5DSPBadgeVoid);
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
    if (B5DIsAppStore()) {
        // merge 7 参:表内候选名逐个按编码校验(7 参、无浮点/
        // 结构体),只有真名+真签名才装得上。
        Class txn = objc_getClass("AppUpdatesDatabaseTransaction");
        for (NSString *name in @[
                 @"mergeAvailableUpdates:removedBundleIDs:date:"
                  "accountIdentifier:storefrontIdentifier:"
                  "environment:completion:",
                 @"mergeAvailableUpdates:removedBundleIDs:"
                  "updatedBundleIDs:date:accountIdentifier:"
                  "storefrontIdentifier:completion:",
                 @"mergeAvailableUpdates:withRemovedBundleIDs:date:"
                  "accountIdentifier:storefrontIdentifier:"
                  "environment:completion:",
                 @"mergeAvailableUpdates:removedBundleIDs:source:"
                  "date:accountIdentifier:storefrontIdentifier:"
                  "completion:",
                 @"mergeAvailableUpdates:removedBundleIDs:options:"
                  "date:accountIdentifier:storefrontIdentifier:"
                  "completion:"]) {
            B5DSwizzleReturnVariants(txn, name, (IMP)B5DSPMerge7,
                                     @"@@*****",
                                     (IMP)B5DSPMerge7Void);
        }
        Class session = objc_getClass("AppUpdatesDatabaseSession");
        for (NSString *name in @[
                 @"enumerateAvailableUpdatesUsingBlock:",
                 @"enumerateAvailableUpdatesWithBlock:",
                 @"enumerateUpdatesUsingBlock:",
                 @"enumerateAvailableUpdates:"])
            B5DSwizzleReturnVariants(session, name,
                                     (IMP)B5DSPEnumerate, @"@",
                                     (IMP)B5DSPEnumerateVoid);
        for (NSString *name in @[@"updateForBundleID:",
                                 @"availableUpdateForBundleID:",
                                 @"updateWithBundleID:"])
            B5DSwizzleExact(session, name, (IMP)B5DSPUpdateFor,
                            @"@", '@');
        // AppStore 侧 UpdatesManager/UpdatesService 四式。
        B5DSPInstallFourForms(objc_getClass("UpdatesManager"));
        B5DSPInstallFourForms(objc_getClass("UpdatesService"));
    }
    if (B5DIsAppStored()) {
        // appstored 侧 ASD 两类四式(含角标)。
        B5DSPInstallFourForms(objc_getClass("ASDUpdatesService"));
        B5DSPInstallFourForms(
            objc_getClass("ASDSoftwareUpdatesStore"));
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
//  - SpringBoard 精确四 hook:SBVolumeHardwareButtonActions
//    volumeIncrease/DecreasePressDownWithModifiers:(NSInteger)、
//    SBLockHardwareButton singlePress:/buttonDown:,按下 post
//    Darwin 静音通知,微信侧停铃(本次响铃不再重启)。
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
@property (nonatomic, strong) id queue; // 原 setDelegate:queue: 的 queue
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
static NSHashTable *b5dWXObservers; // 弱引用:被 wrap 过的 observer
// 关开关时尽量摘掉已 wrap 的 delegate:对记录过的 observer 用
// 原 delegate+queue 重新 setDelegate:(hook 内关状态直通 orig)。
static void B5DWXUnwrapDelegates(void) {
    if (!b5dWXObservers) return;
    SEL sel = NSSelectorFromString(@"setDelegate:queue:");
    for (id observer in [b5dWXObservers allObjects]) {
        B5DWXProxy *proxy =
            objc_getAssociatedObject(observer, &b5dWXProxyKey);
        if (!proxy) continue;
        id delegate = proxy.delegate;
        id queue = proxy.queue;
        objc_setAssociatedObject(observer, &b5dWXProxyKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if ([observer respondsToSelector:sel])
            ((void (*)(id, SEL, id, id))objc_msgSend)(
                observer, sel, delegate, queue);
    }
    [b5dWXObservers removeAllObjects];
}

#pragma mark WX hooks(微信进程)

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
    if (!B5DWXOn() || !delegate ||
        [delegate isKindOfClass:[B5DWXMonitor class]] ||
        [delegate isKindOfClass:[B5DWXProxy class]]) {
        // 关:不 wrap,原 delegate 直通(顺带清旧 proxy 记录)。
        if (!B5DWXOn())
            objc_setAssociatedObject(self, &b5dWXProxyKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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
    proxy.queue = queue;
    if (!b5dWXObservers)
        b5dWXObservers = [NSHashTable weakObjectsHashTable];
    [b5dWXObservers addObject:self];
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
            // 关开关:停铃清状态,伪造过 Began 的补 Ended,
            // 并尽量摘掉已 wrap 的 delegate。
            B5DWXClearExternal(YES);
            B5DWXUnwrapDelegates();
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
    B5DSwizzleNamed(provider,
                    @"reportNewIncomingCallWithUUID:update:completion:",
                    (IMP)B5DWXReportIncoming);
    B5DSwizzleNamed(provider, @"reportCallWithUUID:updated:",
                    (IMP)B5DWXReportUpdated);
    B5DSwizzleNamed(provider,
                    @"reportCallWithUUID:endedAtDate:reason:",
                    (IMP)B5DWXReportEnded);
    Class controller = NSClassFromString(@"CXCallController");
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
    if (!B5DWXOn()) {
        B5DWXClearExternal(YES);
        B5DWXUnwrapDelegates(); // 关:尽量摘已 wrap 的 delegate
    }
}

#pragma mark WX hooks(SpringBoard 静音通知)

// 精确四 hook:音量键 SBVolumeHardwareButtonActions
// volumeIncrease/DecreasePressDownWithModifiers:(NSInteger
// modifiers);电源键 SBLockHardwareButton singlePress:/
// buttonDown:(参数对象/整数同寄存器,按 id 透传)。按下 post
// 静音通知停铃,再走 orig(不吞按键本身)。安装按 type encoding
// 校验:1 参、音量参须整数、返回 void,不符不装。不再扫
// SBVolumeControl/SpringBoard/SBPowerHardwareButton 候选名。
static void B5DWXVolumePress(id self, SEL _cmd, NSInteger modifiers) {
    if (B5DWXOn()) B5DPostDarwin(kB5DSilenceNotify);
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig)
        ((void (*)(id, SEL, NSInteger))orig)(self, _cmd, modifiers);
}
static void B5DWXLockPress(id self, SEL _cmd, void *arg) {
    // 参数类型未知(对象/整数):void* 透传,禁止 id retain 标量。
    if (B5DWXOn()) B5DPostDarwin(kB5DSilenceNotify);
    IMP orig = B5DOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, void *))orig)(self, _cmd, arg);
}
static void B5DInstallWXSpringBoard(void) {
    if (!B5DIsSpringBoard()) return;
    Class volume = objc_getClass("SBVolumeHardwareButtonActions");
    B5DSwizzleExact(volume,
                    @"volumeIncreasePressDownWithModifiers:",
                    (IMP)B5DWXVolumePress, @"q", 'v');
    B5DSwizzleExact(volume,
                    @"volumeDecreasePressDownWithModifiers:",
                    (IMP)B5DWXVolumePress, @"q", 'v');
    Class lock = objc_getClass("SBLockHardwareButton");
    B5DSwizzleExact(lock, @"singlePress:",
                    (IMP)B5DWXLockPress, @"*", 'v');
    B5DSwizzleExact(lock, @"buttonDown:",
                    (IMP)B5DWXLockPress, @"*", 'v');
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
