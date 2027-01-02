// Batch5D 并入实现:GradientSound / StayPut / WXNoInterrupt。
// 接口:#import "MergedMore.h",仅导出 MMInstallBatch5D(void),幂等、
// 无 ctor(宿主在 ctor/prefschanged 时调用;首次安装后自带
// 0.5/2/5s 延迟重试补装晚加载私有类)。三开关默认关
// (MMOnDefaultOff):gradientSoundEnabled / stayPutEnabled /
// wxNoInterruptEnabled。hook 本身常驻,关时一律直通 orig 且不产生
// 原版副作用(不写 StayPut status/config、不注入按钮/shortcut、
// 不注册 WX KVO/notify、不发静音通知);由开转关时恢复已改状态
// (Gradient 恢复音量、StayPut 摘按钮/shortcut、WX 停铃/摘 proxy/
// 注销 KVO 与 notify/恢复 prefersNoInterruptions)。
//
// 原包逆向对齐(逐包钩子全表见各段注释):
//  1. GradientSound cn.zqbb.hello.gradientsound 0.0.1,Filter
//     com.apple.springboard + com.apple.mobiletimer,无偏好。
//  2. StayPut com.tsangbaby.stayput 0.2.1,Filter AppStore +
//     appstored(主 dylib)+ AppStore(UI dylib);配置为原版
//     jbroot Preferences/com.tsangbaby.stayput.config.plist 与
//     CFPreferences 域 com.tsangbaby.stayput 的 enabled/blocked,
//     变更通知 com.tsangbaby.stayput/changed(notify_post)。
//     宿主 stayPutBlockedApps / gradientSoundRampSeconds 原版
//     不存在,本文件不使用(不把宿主旧键冒充原版行为)。
//  3. WXNoInterrupt com.example.wxnointerrupt 1.5,Filter
//     com.tencent.xin + com.apple.springboard,无偏好;静音通知
//     com.example.wxnointerrupt.silence(notify_post /
//     notify_register_dispatch)。
// 宿主接入前提已满足:SystemBox.plist Filter 已含 springboard/
// mobiletimer/AppStore/com.tencent.xin 与 Executables appstored;
// 设置白名单已含三开关(默认关)。原版 postinst/postrm 的
// killall appstored/AppStore 属包级行为,合并 dylib 内不复刻。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import <unistd.h>
#import <sys/stat.h>
#import <notify.h>
#import "MergedMore.h"

void MMInstallBatch5D(void);

static NSString *const kB5DGradient = @"gradientSoundEnabled";
static NSString *const kB5DStayPut = @"stayPutEnabled";
static NSString *const kB5DWX = @"wxNoInterruptEnabled";

static BOOL B5DGradientOn(void) { return MMOnDefaultOff(kB5DGradient); }
static BOOL B5DStayPutOn(void) { return MMOnDefaultOff(kB5DStayPut); }
static volatile int b5dWXOnCachedEarly;
static BOOL B5DWXOn(void) {
    // 微信内只读缓存(单键 gate 在 install/轻回调时更新),不走全量门控
    if ([MMBundleID() isEqualToString:@"com.tencent.xin"])
        return b5dWXOnCachedEarly != 0;
    return MMOnDefaultOff(kB5DWX);
}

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
    // 原版只认 processName == appstored,不认 bundle id/argv。
    return [[NSProcessInfo processInfo].processName ?: @""
        isEqualToString:@"appstored"];
}

// jbroot 路径:dladdr 推导当前 jbroot 前缀优先(与宿主其它段同一套),
// 其次 /var/jb(存在时),最后原路径。原版用 libroothide jbroot()。
static NSString *B5DJBRootPath(NSString *posixPath) {
    Dl_info info;
    if (dladdr((void *)MMInstallBatch5D, &info) && info.dli_fname) {
        NSString *imagePath = @(info.dli_fname);
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                range:NSMakeRange(marker.location + 1,
                                  imagePath.length - marker.location - 1)];
            if (slash.location != NSNotFound)
                return [[imagePath substringToIndex:slash.location]
                    stringByAppendingString:posixPath];
        }
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb"])
        return [@"/var/jb" stringByAppendingString:posixPath];
    return posixPath;
}

// 类型编码拆分:每类型取首字符(@/B/q/d/f/^/{...),跳过偏移与限定符。
static NSArray<NSString *> *B5DTypeList(const char *types) {
    if (!types) return nil;
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    for (const char *p = types; *p; p++) {
        char c = *p;
        if (c >= '0' && c <= '9') continue;
        if (strchr("rnNoORV", c)) continue;
        if (c == '@') {
            [list addObject:@"@"];
            if (p[1] == '?') p++;
            else if (p[1] == '"') {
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
static char B5DReturnTypeOf(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    NSArray<NSString *> *types =
        m ? B5DTypeList(method_getTypeEncoding(m)) : nil;
    return types.count ? [types[0] characterAtIndex:0] : 0;
}
// 安全 getter:返回类型不符不调用,标量/结构体绝不当 id 读。
static id B5DCallObj(id obj, NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    if (B5DReturnTypeOf(obj, sel) != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}
static BOOL B5DCallBool(id obj, NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    char t = B5DReturnTypeOf(obj, sel);
    if (t != 'B' && t != 'c') return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}
static NSInteger B5DCallInt(id obj, NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:sel]) return 0;
    char t = B5DReturnTypeOf(obj, sel);
    if (!t || !strchr("qQiIlLsScCB", t)) return 0;
    if (strchr("iIsScCB", t))
        return ((int (*)(id, SEL))objc_msgSend)(obj, sel);
    return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
}

// orig 注册表:key=类指针|selector。通用 IMP 按 self 类向上查找,
// 跳过 replacement 本身,兼容继承方法被 class_addMethod 覆盖子类。
static NSMutableDictionary<NSString *, NSValue *> *b5dOrigs;
static NSMutableSet<NSString *> *b5dInstalled;
static NSLock *b5dOrigLock;
static void B5DOrigInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        b5dOrigs = [NSMutableDictionary dictionary];
        b5dInstalled = [NSMutableSet set];
        b5dOrigLock = [[NSLock alloc] init];
    });
}
static NSString *B5DKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%p|%s", cls, sel_getName(sel)];
}
static IMP B5DOrigFor(id self, SEL cmd, IMP cur) {
    B5DOrigInit();
    [b5dOrigLock lock];
    IMP found = NULL;
    for (Class c = [self class]; c && !found; c = class_getSuperclass(c)) {
        IMP imp = (IMP)[b5dOrigs[B5DKey(c, cmd)] pointerValue];
        if (imp && imp != cur) found = imp;
    }
    [b5dOrigLock unlock];
    return found;
}
static Method B5DOwnMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    Method found = NULL;
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(list[i]) == sel) { found = list[i]; break; }
    if (list) free(list);
    return found;
}
// 签名校验:args 每字符一参,@ 对象,B BOOL,q 整数,d double,
// ^ 指针,* 任意非 float/double/结构体(通用寄存器透传安全)。
// ret 为 0 时任意 @/v/B/c/q。校验失败不装,避免按猜签名调用。
static BOOL B5DCheckMethod(Class cls, SEL sel, const char *args, char ret) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    NSArray<NSString *> *types = B5DTypeList(method_getTypeEncoding(m));
    NSUInteger want = args ? strlen(args) : 0;
    if (types.count != want + 3) return NO;
    char rt = [types[0] characterAtIndex:0];
    if (ret) {
        if (ret == 'B') { if (rt != 'B' && rt != 'c') return NO; }
        else if (rt != ret) return NO;
    } else if (!strchr("@vBcqQ", rt)) return NO;
    for (NSUInteger i = 0; i < want; i++) {
        char w = args[i], got = [types[i + 3] characterAtIndex:0];
        BOOL ok = NO;
        switch (w) {
            case '@': ok = (got == '@'); break;
            case 'B': ok = (got == 'B' || got == 'c'); break;
            case 'q': ok = strchr("qQiIlLsScC", got) != NULL; break;
            case 'd': ok = (got == 'd'); break;
            case '^': ok = (got == '^'); break;
            case '*': ok = !strchr("fd{(", got); break;
            default: ok = (got == w); break;
        }
        if (!ok) return NO;
    }
    return YES;
}
static BOOL B5DSwizzle(Class cls, NSString *selName, IMP imp,
                       const char *args, char ret) {
    if (!cls || !selName || !imp) return NO;
    SEL sel = NSSelectorFromString(selName);
    if (!B5DCheckMethod(cls, sel, args, ret)) return NO;
    B5DOrigInit();
    NSString *key = B5DKey(cls, sel);
    [b5dOrigLock lock];
    BOOL done = [b5dInstalled containsObject:key];
    [b5dOrigLock unlock];
    if (done) return YES;
    Method m = class_getInstanceMethod(cls, sel);
    // 祖先已装同一 replacement 时子类继承即生效,不再装防 orig 自递归。
    if (method_getImplementation(m) == imp) {
        [b5dOrigLock lock];
        [b5dInstalled addObject:key];
        [b5dOrigLock unlock];
        return YES;
    }
    IMP orig = NULL;
    if (!MMSwizzle(cls, sel, imp, &orig)) return NO;
    [b5dOrigLock lock];
    [b5dInstalled addObject:key];
    if (orig && orig != imp && !b5dOrigs[key])
        b5dOrigs[key] = [NSValue valueWithPointer:(void *)orig];
    [b5dOrigLock unlock];
    return YES;
}
// 原版 StayPutUI 的 add-or-swizzle:无方法则 class_addMethod 新增
// (orig 为 NULL),继承方法覆盖子类,own 方法换 IMP。
static BOOL B5DAddOrSwizzle(Class cls, NSString *selName, IMP imp,
                            const char *types) {
    if (!cls || !selName || !imp || !types) return NO;
    SEL sel = NSSelectorFromString(selName);
    B5DOrigInit();
    NSString *key = B5DKey(cls, sel);
    [b5dOrigLock lock];
    BOOL done = [b5dInstalled containsObject:key];
    [b5dOrigLock unlock];
    if (done) return YES;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        if (!MMAddMethod(cls, sel, imp, types)) return NO;
    } else {
        if (method_getImplementation(m) == imp && !B5DOwnMethod(cls, sel)) {
            [b5dOrigLock lock];
            [b5dInstalled addObject:key];
            [b5dOrigLock unlock];
            return YES;
        }
        IMP orig = NULL;
        if (!MMSwizzle(cls, sel, imp, &orig)) return NO;
        [b5dOrigLock lock];
        if (orig && orig != imp && !b5dOrigs[key])
            b5dOrigs[key] = [NSValue valueWithPointer:(void *)orig];
        [b5dOrigLock unlock];
    }
    [b5dOrigLock lock];
    [b5dInstalled addObject:key];
    [b5dOrigLock unlock];
    return YES;
}

#pragma mark - 1. GradientSound gradientSoundEnabled
// 原版钩子全表(TLAlertQueuePlayerController,全有或全无):
//  _initiateAudioPlaybackForStateDescriptor:audioVolumeRampingDuration:
//    (id,double)->void;播放前 _queuePlayer ivar + descriptor.
//    playingAlert.configuration.type==14,或 type==13 且
//    configuration.isForPreview 时合格。合格且已有 ramp 同
//    alert/player 且未 stopped:只 orig(…,0) 不重置;合格不匹配:
//    旧 ramp restoreVolume 后新建 ramp(立即压到 target*0.01),
//    orig(…,0) 后 start;不合格/player 为 nil:旧 ramp
//    restoreVolume+清 associated,orig 传原始时长。
//  _stopPlaybackForStateDescriptor:withOptions:
//    playerWasAlreadyPausedExternally: 无条件 ramp stop 后 orig,
//    不查 descriptor、不 restore、不清 associated。
//  _destroyQueuePlayerForStateDescriptor: 无条件 ramp stop+清
//    associated 后 orig,不 restore。
// ramp:dispatch source timer 主队列,首触发/间隔 50ms、leeway
// 5ms,systemUptime 计时;时长取 currentItem.duration(CMTime
// flags&0x1d==1),否则 asset statusOfValueForKey:@"duration"
// Loaded 时取 asset.duration,Failed/未知状态 restore,未加载
// 保持 1% 每 50ms 轮询;_duration=seconds*0.5,p=clamp(elapsed/
// duration),fraction=0.01+0.99*p*p,volume=target*fraction
// (target 不 clamp);p>=1 取消 timer,stopped 仍为 NO。
// 宿主适配:开关关时 initiate 直通原始时长并 restore 旧 ramp,
// stop/destroy 关时 restore+清(关恢复);延迟重试补装为宿主增强,
// 原版 ctor 一次、类/ivar/任一方法缺失则全不装。

static char b5dGradientAssocKey;
static Ivar b5dQueuePlayerIvar;
static BOOL b5dGradientInstalled;
static NSMutableSet *b5dGradientRamps; // 强引用,供关开关恢复音量

static float B5DPlayerVolume(id player) {
    SEL sel = @selector(volume);
    if (!player || ![player respondsToSelector:sel]) return 0;
    if (B5DReturnTypeOf(player, sel) != 'f') return 0;
    return ((float (*)(id, SEL))objc_msgSend)(player, sel);
}
static void B5DSetPlayerVolume(id player, float volume) {
    SEL sel = @selector(setVolume:);
    if (!player || ![player respondsToSelector:sel]) return;
    Method m = class_getInstanceMethod(object_getClass(player), sel);
    NSArray<NSString *> *types =
        m ? B5DTypeList(method_getTypeEncoding(m)) : nil;
    if (types.count != 4 || ![types[3] isEqualToString:@"f"]) return;
    ((void (*)(id, SEL, float))objc_msgSend)(player, sel, volume);
}

@interface B5DGradientRamp : NSObject
@property (nonatomic, weak) id player;
@property (nonatomic, weak) id alert;
@property (nonatomic) float targetVolume;
@property (nonatomic) double startedAt;
@property (nonatomic) double duration;
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic) BOOL stopped;
- (instancetype)initWithPlayer:(id)player alert:(id)alert;
- (BOOL)matchesAlert:(id)alert player:(id)player;
- (void)start;
- (void)stop;
- (void)restoreVolume;
@end

// CMTime 返回值校验后才调用,防结构体当 id。
static BOOL B5DCallCMTime(id obj, NSString *selName, CMTime *out) {
    SEL sel = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    if (B5DReturnTypeOf(obj, sel) != '{') return NO;
    *out = ((CMTime (*)(id, SEL))objc_msgSend)(obj, sel);
    return YES;
}

@implementation B5DGradientRamp
- (instancetype)initWithPlayer:(id)player alert:(id)alert {
    if ((self = [super init])) {
        _player = player;
        _alert = alert;
        _targetVolume = B5DPlayerVolume(player); // 原版不 clamp
        B5DSetPlayerVolume(player, _targetVolume * 0.01f);
    }
    return self;
}
- (BOOL)matchesAlert:(id)alert player:(id)player {
    @synchronized (self) {
        if (_stopped) return NO;
        return _alert == alert && _player == player;
    }
}
- (void)start {
    @synchronized (self) {
        if (_stopped || _timer) return;
        _startedAt = [NSProcessInfo processInfo].systemUptime;
        dispatch_source_t timer = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(
            timer, dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
            50 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
        __weak B5DGradientRamp *weakSelf = self;
        dispatch_source_set_event_handler(timer, ^{ [weakSelf advance]; });
        _timer = timer;
        dispatch_resume(timer);
    }
}
- (void)stop {
    @synchronized (self) {
        _stopped = YES;
        if (_timer) {
            dispatch_source_cancel(_timer);
            _timer = nil;
        }
    }
}
- (void)restoreVolume {
    @synchronized (self) {
        [self stop];
        B5DSetPlayerVolume(_player, _targetVolume);
    }
    @synchronized ([B5DGradientRamp class]) {
        [b5dGradientRamps removeObject:self];
    }
}
- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}
- (void)advance {
    @synchronized (self) {
        id player = _player;
        if (_stopped || !_timer || !player) {
            [self stop];
            return;
        }
        if (_duration <= 0) {
            id item = B5DCallObj(player, @"currentItem");
            if (!item) return; // 保持 1%,下个 50ms 再试
            if (B5DCallInt(item, @"status") == 2) { // Failed
                [self restoreVolume];
                return;
            }
            CMTime cm = kCMTimeZero;
            BOOL have = B5DCallCMTime(item, @"duration", &cm) &&
                        (cm.flags & 0x1d) == 1;
            if (!have) {
                id asset = B5DCallObj(item, @"asset");
                NSInteger status = 0;
                SEL sel = @selector(statusOfValueForKey:error:);
                if (asset && [asset respondsToSelector:sel] &&
                    B5DCheckMethod(object_getClass(asset), sel, "@^", 'q'))
                    status = ((NSInteger (*)(id, SEL, id, id *))objc_msgSend)(
                        asset, sel, @"duration", nil);
                if (status == 2) { // Loaded
                    if (!B5DCallCMTime(asset, @"duration", &cm))
                        cm = kCMTimeZero;
                } else if (status == 3 || status == 4) {
                    [self restoreVolume];
                    return;
                } else {
                    return; // 未加载,继续轮询
                }
            }
            double seconds = CMTimeGetSeconds(cm);
            if (!isfinite(seconds)) {
                [self restoreVolume];
                return;
            }
            _duration = seconds * 0.5;
            // 同一次 advance 内立即按已 elapsed 时间设音量(原版)。
        }
        double elapsed =
            [NSProcessInfo processInfo].systemUptime - _startedAt;
        double p;
        if (_duration > 0) p = elapsed / _duration;
        else if (_duration == 0) p = 1;
        else p = 0;
        p = fmin(fmax(p, 0), 1);
        double fraction = 0.009999999776482582 +
                          0.9900000095367432 * p * p;
        B5DSetPlayerVolume(player,
                           _targetVolume * (float)fraction);
        if (p >= 1 && _timer) {
            dispatch_source_cancel(_timer);
            _timer = nil; // stopped 仍为 NO(原版)
        }
    }
}
@end

static B5DGradientRamp *B5DGradientRampFor(id controller) {
    id ramp = objc_getAssociatedObject(controller, &b5dGradientAssocKey);
    return [ramp isKindOfClass:[B5DGradientRamp class]] ? ramp : nil;
}
static void B5DGradientClearRamp(id controller) {
    objc_setAssociatedObject(controller, &b5dGradientAssocKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void B5DGradientRestoreAll(void) {
    NSArray *ramps;
    @synchronized ([B5DGradientRamp class]) {
        ramps = b5dGradientRamps.allObjects ?: @[];
    }
    for (B5DGradientRamp *ramp in ramps) [ramp restoreVolume];
}

static void B5DGradientInitiate(id self, SEL cmd, id descriptor,
                                double rampDuration) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DGradientInitiate);
    if (!orig) return;
    typedef void (*Fn)(id, SEL, id, double);
    B5DGradientRamp *old = B5DGradientRampFor(self);
    if (!B5DGradientOn()) {
        if (old) { [old restoreVolume]; B5DGradientClearRamp(self); }
        ((Fn)orig)(self, cmd, descriptor, rampDuration);
        return;
    }
    id player = b5dQueuePlayerIvar
        ? object_getIvar(self, b5dQueuePlayerIvar) : nil;
    id alert = B5DCallObj(descriptor, @"playingAlert");
    id config = B5DCallObj(alert, @"configuration");
    NSInteger type = B5DCallInt(config, @"type");
    BOOL preview = B5DCallBool(config, @"isForPreview");
    BOOL inPreferences = [MMBundleID()
        isEqualToString:@"com.apple.Preferences"];
    // 设置里电话铃声试听:Preferences 进程内 preview 一律渐强
    // (type 与计时器/闹钟不同,不按 13/14 限定)。
    BOOL eligible = player && config &&
        (type == 14 || (type == 13 && preview) ||
         (inPreferences && preview));
    if (!eligible) {
        if (old) { [old restoreVolume]; B5DGradientClearRamp(self); }
        ((Fn)orig)(self, cmd, descriptor, rampDuration);
        return;
    }
    if (old && [old matchesAlert:alert player:player]) {
        ((Fn)orig)(self, cmd, descriptor, 0);
        return;
    }
    if (old) { [old restoreVolume]; B5DGradientClearRamp(self); }
    B5DGradientRamp *ramp =
        [[B5DGradientRamp alloc] initWithPlayer:player alert:alert];
    @synchronized ([B5DGradientRamp class]) {
        if (!b5dGradientRamps) b5dGradientRamps = [NSMutableSet set];
        [b5dGradientRamps addObject:ramp];
    }
    objc_setAssociatedObject(self, &b5dGradientAssocKey, ramp,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((Fn)orig)(self, cmd, descriptor, 0);
    [ramp start];
}
static void B5DGradientStop(id self, SEL cmd, id descriptor,
                            void *options, BOOL paused) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DGradientStop);
    B5DGradientRamp *ramp = B5DGradientRampFor(self);
    if (B5DGradientOn()) {
        [ramp stop]; // 原版不 restore、不清 associated
    } else if (ramp) {
        [ramp restoreVolume];
        B5DGradientClearRamp(self);
    }
    if (orig)
        ((void (*)(id, SEL, id, void *, BOOL))orig)(
            self, cmd, descriptor, options, paused);
}
static void B5DGradientDestroy(id self, SEL cmd, id descriptor) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DGradientDestroy);
    B5DGradientRamp *ramp = B5DGradientRampFor(self);
    if (B5DGradientOn()) {
        [ramp stop]; // 原版不 restore
    } else if (ramp) {
        [ramp restoreVolume];
    }
    B5DGradientClearRamp(self);
    if (orig) ((void (*)(id, SEL, id))orig)(self, cmd, descriptor);
}
static void B5DInstallGradient(void) {
    if (!B5DIsSpringBoard() && !B5DIsMobileTimer() &&
        ![MMBundleID() isEqualToString:@"com.apple.Preferences"]) return;
    // 设置进程 TLAlert 类在 ToneLibrary,先加载再取类。
    dlopen("/System/Library/PrivateFrameworks/ToneLibrary.framework/ToneLibrary",
           RTLD_LAZY);
    if (!B5DGradientOn()) B5DGradientRestoreAll();
    if (b5dGradientInstalled) return;
    Class cls = NSClassFromString(@"TLAlertQueuePlayerController");
    if (!cls) return;
    Ivar ivar = class_getInstanceVariable(cls, "_queuePlayer");
    if (!ivar) return;
    // 全有或全无:三方法签名都对才装。
    SEL s1 = NSSelectorFromString(
        @"_initiateAudioPlaybackForStateDescriptor:"
        @"audioVolumeRampingDuration:");
    SEL s2 = NSSelectorFromString(
        @"_stopPlaybackForStateDescriptor:withOptions:"
        @"playerWasAlreadyPausedExternally:");
    SEL s3 = NSSelectorFromString(
        @"_destroyQueuePlayerForStateDescriptor:");
    if (!B5DCheckMethod(cls, s1, "@d", 'v') ||
        !B5DCheckMethod(cls, s2, "@*B", 'v') ||
        !B5DCheckMethod(cls, s3, "@", 'v'))
        return;
    b5dQueuePlayerIvar = ivar;
    BOOL ok = B5DSwizzle(cls, NSStringFromSelector(s1),
                         (IMP)B5DGradientInitiate, "@d", 'v');
    ok = B5DSwizzle(cls, NSStringFromSelector(s2),
                    (IMP)B5DGradientStop, "@*B", 'v') && ok;
    ok = B5DSwizzle(cls, NSStringFromSelector(s3),
                    (IMP)B5DGradientDestroy, "@", 'v') && ok;
    b5dGradientInstalled = ok;
}

#pragma mark - 2. StayPut 主过滤 stayPutEnabled
// 原版钩子全表(appstored 侧 D 类 12 / AppStore 侧 C 类 10,两边分开装):
// appstored(D 类):
//  AppUpdatesDatabaseTransaction mergeAvailableUpdates:withReason:
//   updatableApps:expectedCodeSignatureUpdateEvidForItemID:
//   availableCount:notifyChanges:bundleIDs: (7 参,id 返回)
//   过滤第 1 参 NSArray,其余原样透传。
//  AppUpdatesDatabaseSession enumerateUpdatesUsingBlock: /
//   _enumerateUpdatesMatchingPredicate:usingBlock: (包装 block,
//   被屏蔽项不回调)/ updateForBundleID: (被屏蔽返回 nil)。
//  UpdatesManager getUpdatesWithRequestToken:replyHandler: /
//   reloadFromServerWithRequestToken:replyHandler: /
//   reloadFromServerInBackgroundWithToken:completionBlock:
//   (包装 reply,过滤回调第 1 参);updateAllWithOrder:
//   requestToken:replyHandler: (过滤 order 集合,不包装 reply)。
//  UpdatesService getUpdatesWithReplyHandler: /
//   reloadFromServerWithReplyHandler: /
//   reloadFromServerInBackgroundWithCompletionBlock: /
//   updateAllWithOrder:replyHandler: (同上,无 token)。
// AppStore(C 类):ASDUpdatesService 与 ASDSoftwareUpdatesStore 各装
//  getUpdatesWithCompletionBlock: /
//  getUpdatesIncludingMetricsWithCompletionBlock: /
//  reloadFromServerWithCompletionBlock: /
//  reloadFromServerInBackgroundWithCompletionBlock: /
//  updateAllWithOrder:completionBlock:。
// 配置:jbroot config.plist 优先(stat mtime 热刷新,isBlocked
// 1s 节流检查),否则 CFPreferences 域 com.tsangbaby.stayput;
// enabled 缺失默认 YES(原版),blocked 只收非空 NSString 数组。
// 宿主开关叠加其上:宿主关时不读配置、不计数、不写 status、
// 不过滤;宿主开时仍须原版 enabled=YES 才过滤。
// bundleID 提取:NSString 本身;NSDictionary 键序 bundle-id/
// bundleId/bundleID/bundle_id/bundleIdentifier;对象 selector
// 序 bundleID/bundleIdentifier;最后 valueForProperty:@"bundle_id"。
// filterCollection 只过滤 NSArray,无屏蔽项返回原对象,
// NSMutableArray 返回 mutable,否则 copy。
// 诊断 status:11 键 dict 写 jbroot status-<process>.plist +
// CFPreferences 域 com.tsangbaby.stayput.status;noteCall 每次
// 钩子触发 calls++,writeStatus 非 force 时 3s 节流。
// 配置变更通知回调:loadConfig+writeStatus(force);appstored
// 侧 0.5s 后 UpdatesManager.sharedManager
// reloadApplicationBadgeWithReason:@"StayPut config changed"。

static NSObject *b5dSPLock;
static NSMutableArray<NSString *> *b5dSPHooks;
static NSMutableDictionary<NSString *, NSNumber *> *b5dSPCounters;
static NSMutableSet<NSString *> *b5dSPHiddenSeen;
static NSSet<NSString *> *b5dSPBlocked;
static BOOL b5dSPEnabledOrig = YES;
static NSString *b5dSPConfigSource;
static NSString *b5dSPProcessLabel;
static unsigned long long b5dSPCalls;
static unsigned long long b5dSPHiddenTotal;
static BOOL b5dSPStatusDirty;
static double b5dSPLastStatusWrite;
static double b5dSPLastConfigCheck;
static long b5dSPConfigMtimeSec;
static long b5dSPConfigMtimeNsec;
static BOOL b5dSPNotifyRegistered;
static BOOL b5dSPStatusClearedOld;
static BOOL b5dSPInitialized;

static NSString *B5DSPConfigPath(void) {
    return B5DJBRootPath(
        @"/var/mobile/Library/Preferences/"
        @"com.tsangbaby.stayput.config.plist");
}
static void B5DSPWriteStatus(BOOL force);
static void B5DSPApplyConfig(NSDictionary *config, NSString *source) {
    BOOL enabled = YES;
    id enabledValue = config[@"enabled"];
    if ([enabledValue respondsToSelector:@selector(boolValue)])
        enabled = [enabledValue boolValue];
    NSMutableSet<NSString *> *blocked = [NSMutableSet set];
    id list = config[@"blocked"];
    if ([list isKindOfClass:[NSArray class]])
        for (id item in list)
            if ([item isKindOfClass:[NSString class]] && [item length])
                [blocked addObject:item];
    @synchronized (b5dSPLock) {
        b5dSPEnabledOrig = enabled;
        b5dSPBlocked = [blocked copy];
        b5dSPConfigSource = source;
    }
}
static void B5DSPLoadConfig(void) {
    NSString *path = B5DSPConfigPath();
    struct stat st;
    if (stat(path.UTF8String, &st) == 0) {
        b5dSPConfigMtimeSec = (long)st.st_mtimespec.tv_sec;
        b5dSPConfigMtimeNsec = (long)st.st_mtimespec.tv_nsec;
        NSDictionary *dict =
            [NSDictionary dictionaryWithContentsOfFile:path];
        if ([dict isKindOfClass:[NSDictionary class]]) {
            B5DSPApplyConfig(dict, @"file");
            return;
        }
    }
    CFPreferencesAppSynchronize(CFSTR("com.tsangbaby.stayput"));
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    CFPropertyListRef enabled = CFPreferencesCopyAppValue(
        CFSTR("enabled"), CFSTR("com.tsangbaby.stayput"));
    if (enabled) dict[@"enabled"] = CFBridgingRelease(enabled);
    CFPropertyListRef blocked = CFPreferencesCopyAppValue(
        CFSTR("blocked"), CFSTR("com.tsangbaby.stayput"));
    if (blocked) dict[@"blocked"] = CFBridgingRelease(blocked);
    B5DSPApplyConfig(dict, dict.count ? @"cfprefs" : @"none");
}
static void B5DSPWriteStatus(BOOL force) {
    if (!B5DStayPutOn()) return;
    double now = CFAbsoluteTimeGetCurrent();
    if (!force && !(b5dSPStatusDirty && now - b5dSPLastStatusWrite >= 3.0))
        return;
    b5dSPLastStatusWrite = now;
    b5dSPStatusDirty = NO;
    NSDictionary *dict;
    @synchronized (b5dSPLock) {
        dict = @{
            @"process": b5dSPProcessLabel ?: @"?",
            @"pid": @(getpid()),
            @"iosVersion": [NSProcessInfo processInfo]
                .operatingSystemVersionString ?: @"?",
            @"hooks": [b5dSPHooks copy] ?: @[],
            @"counters": [b5dSPCounters copy] ?: @{},
            @"hiddenSeen": [b5dSPHiddenSeen.allObjects
                sortedArrayUsingSelector:@selector(compare:)] ?: @[],
            @"enabled": @(b5dSPEnabledOrig),
            @"blockedCount": @(b5dSPBlocked.count),
            @"calls": @(b5dSPCalls),
            @"configSource": b5dSPConfigSource ?: @"?",
            @"updated": [NSDate date],
        };
    }
    @try {
        NSString *path = B5DJBRootPath([NSString stringWithFormat:
            @"/var/mobile/Library/Preferences/"
            @"com.tsangbaby.stayput.status-%@.plist",
            b5dSPProcessLabel ?: @"?"]);
        [dict writeToFile:path atomically:YES];
        NSMutableDictionary *cfDict = [dict mutableCopy];
        [cfDict removeObjectForKey:@"updated"];
        cfDict[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
        CFPreferencesSetAppValue(
            (__bridge CFStringRef)(b5dSPProcessLabel ?: @"?"),
            (__bridge CFPropertyListRef)cfDict,
            CFSTR("com.tsangbaby.stayput.status"));
        CFPreferencesAppSynchronize(
            CFSTR("com.tsangbaby.stayput.status"));
        if (!b5dSPStatusClearedOld) {
            b5dSPStatusClearedOld = YES;
            CFStringRef domain = B5DIsAppStored()
                ? CFSTR("com.apple.appstored")
                : CFSTR("com.apple.AppStore");
            CFPreferencesSetAppValue(CFSTR("StayPutStatus"), NULL, domain);
            CFPreferencesAppSynchronize(domain);
        }
    } @catch (id e) {
    }
}
static void B5DSPNoteCall(void) {
    @synchronized (b5dSPLock) {
        b5dSPCalls++;
        b5dSPStatusDirty = YES;
    }
    B5DSPWriteStatus(NO);
}
static void B5DSPNoteHidden(NSString *bundleID) {
    if (!bundleID) return;
    @synchronized (b5dSPLock) {
        if (![b5dSPHiddenSeen containsObject:bundleID]) {
            [b5dSPHiddenSeen addObject:bundleID];
            b5dSPStatusDirty = YES;
        }
    }
}
static void B5DSPCountCall(NSString *label, NSUInteger delta) {
    if (!delta) return;
    @synchronized (b5dSPLock) {
        b5dSPCounters[label] =
            @(b5dSPCounters[label].unsignedLongLongValue + delta);
        b5dSPHiddenTotal += delta;
        b5dSPStatusDirty = YES;
    }
    B5DSPWriteStatus(NO);
}
static BOOL B5DSPIsBlocked(NSString *bundleID) {
    if (!bundleID.length) return NO;
    double now = CFAbsoluteTimeGetCurrent();
    if (now - b5dSPLastConfigCheck >= 1.0) {
        b5dSPLastConfigCheck = now;
        struct stat st;
        if (stat(B5DSPConfigPath().UTF8String, &st) == 0 &&
            ((long)st.st_mtimespec.tv_sec != b5dSPConfigMtimeSec ||
             (long)st.st_mtimespec.tv_nsec != b5dSPConfigMtimeNsec))
            B5DSPLoadConfig();
    }
    @synchronized (b5dSPLock) {
        return b5dSPEnabledOrig && [b5dSPBlocked containsObject:bundleID];
    }
}
static NSString *B5DSPExtractBundleID(id obj) {
    if (!obj) return nil;
    @try {
        if ([obj isKindOfClass:[NSString class]]) return obj;
        if ([obj isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in @[ @"bundle-id", @"bundleId",
                                     @"bundleID", @"bundle_id",
                                     @"bundleIdentifier" ]) {
                id value = obj[key];
                if ([value isKindOfClass:[NSString class]] &&
                    [value length])
                    return value;
            }
            return nil;
        }
        for (NSString *selName in @[ @"bundleID", @"bundleIdentifier" ]) {
            id value = B5DCallObj(obj, selName);
            if ([value isKindOfClass:[NSString class]] && [value length])
                return value;
        }
        SEL sel = @selector(valueForProperty:);
        if ([obj respondsToSelector:sel] &&
            B5DCheckMethod(object_getClass(obj), sel, "@", '@')) {
            id value = ((id (*)(id, SEL, id))objc_msgSend)(
                obj, sel, @"bundle_id");
            if ([value isKindOfClass:[NSString class]] && [value length])
                return value;
        }
    } @catch (id e) {
    }
    return nil;
}
static id B5DSPFilterCollection(id collection, NSString *label) {
    if (![collection isKindOfClass:[NSArray class]] ||
        ![collection count])
        return collection;
    NSArray *array = collection;
    NSMutableArray *result = nil;
    NSUInteger hidden = 0;
    for (NSUInteger i = 0; i < array.count; i++) {
        id item = array[i];
        NSString *bundleID = B5DSPExtractBundleID(item);
        if (B5DSPIsBlocked(bundleID)) {
            if (!result)
                result = [[array subarrayWithRange:NSMakeRange(0, i)]
                    mutableCopy];
            B5DSPNoteHidden(bundleID);
            hidden++;
        } else if (result) {
            [result addObject:item];
        }
    }
    if (!result) return array;
    B5DSPCountCall(label, hidden);
    if ([array isKindOfClass:[NSMutableArray class]]) return result;
    return [result copy];
}
static id B5DSPWrapReply(id block, NSString *label) {
    B5DSPNoteCall();
    if (!block) return nil;
    // ips 实锤:ASDSoftwareUpdatesStore completion 第三参是标量,
    // 按 (id,id,id) 包装时 ARC 对 x3 做 objc_retain PAC 崩。
    // 只过滤第一参,其余 void* 原样透传不 retain。
    void (^origBlock)(id, void *, void *) = block;
    return [^(id a, void *b, void *c) {
        origBlock(B5DSPFilterCollection(a, label), b, c);
    } copy];
}
static id B5DSPWrapEnumerate(id block, NSString *label) {
    if (!block) return nil;
    void (^origBlock)(id, void *, void *) = block;
    return [^(id update, void *b, void *c) {
        NSString *bundleID = B5DSPExtractBundleID(update);
        if (B5DSPIsBlocked(bundleID)) {
            B5DSPNoteHidden(bundleID);
            B5DSPCountCall(label, 1);
            return;
        }
        origBlock(update, b, c);
    } copy];
}

// merge:7 参,过滤第 1 参;标量参数 void* 原样透传不 retain。
static id B5DSPMerge(id self, SEL cmd, id updates, void *reason,
                     id updatableApps, id evid, void *availableCount,
                     BOOL notifyChanges, void *bundleIDs) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPMerge);
    if (!orig) return nil;
    typedef id (*Fn)(id, SEL, id, void *, id, id, void *, BOOL, void *);
    if (!B5DStayPutOn())
        return ((Fn)orig)(self, cmd, updates, reason, updatableApps,
                          evid, availableCount, notifyChanges, bundleIDs);
    B5DSPNoteCall();
    id filtered = updates;
    @try {
        filtered = B5DSPFilterCollection(updates, @"D1.merge");
    } @catch (id e) {
        filtered = updates;
    }
    return ((Fn)orig)(self, cmd, filtered, reason, updatableApps, evid,
                      availableCount, notifyChanges, bundleIDs);
}
static void B5DSPEnumerate(id self, SEL cmd, id block) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPEnumerate);
    if (!orig) return;
    if (!B5DStayPutOn()) {
        ((void (*)(id, SEL, id))orig)(self, cmd, block);
        return;
    }
    B5DSPNoteCall();
    ((void (*)(id, SEL, id))orig)(
        self, cmd, B5DSPWrapEnumerate(block, @"D2.enumerate"));
}
static void B5DSPEnumeratePredicate(id self, SEL cmd, id predicate,
                                    id block) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPEnumeratePredicate);
    if (!orig) return;
    if (!B5DStayPutOn()) {
        ((void (*)(id, SEL, id, id))orig)(self, cmd, predicate, block);
        return;
    }
    B5DSPNoteCall();
    ((void (*)(id, SEL, id, id))orig)(
        self, cmd, predicate,
        B5DSPWrapEnumerate(block, @"D2.enumeratePredicate"));
}
static id B5DSPUpdateForBundleID(id self, SEL cmd, id bundleID) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPUpdateForBundleID);
    if (!orig) return nil;
    if (B5DStayPutOn()) {
        B5DSPNoteCall();
        if ([bundleID isKindOfClass:[NSString class]] &&
            B5DSPIsBlocked(bundleID)) {
            B5DSPNoteHidden(bundleID);
            B5DSPCountCall(@"D2.updateForBundleID", 1);
            return nil;
        }
    }
    return ((id (*)(id, SEL, id))orig)(self, cmd, bundleID);
}
// get/reload 类:包装 reply/completion(过滤回调第 1 参)。
#define B5DSP_REPLY2(name, label)                                          \
    static void name(id self, SEL cmd, id token, id reply) {               \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        if (!orig) return;                                                 \
        if (!B5DStayPutOn()) {                                             \
            ((void (*)(id, SEL, id, id))orig)(self, cmd, token, reply);    \
            return;                                                        \
        }                                                                  \
        ((void (*)(id, SEL, id, id))orig)(                                 \
            self, cmd, token, B5DSPWrapReply(reply, label));               \
    }
#define B5DSP_REPLY1(name, label)                                          \
    static void name(id self, SEL cmd, id reply) {                         \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        if (!orig) return;                                                 \
        if (!B5DStayPutOn()) {                                             \
            ((void (*)(id, SEL, id))orig)(self, cmd, reply);               \
            return;                                                        \
        }                                                                  \
        ((void (*)(id, SEL, id))orig)(                                     \
            self, cmd, B5DSPWrapReply(reply, label));                      \
    }
// updateAll 类:过滤 order 集合,不包装 reply/completion。
#define B5DSP_UPDATEALL3(name, label)                                      \
    static void name(id self, SEL cmd, id order, id token, id reply) {     \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        if (!orig) return;                                                 \
        if (!B5DStayPutOn()) {                                             \
            ((void (*)(id, SEL, id, id, id))orig)(                         \
                self, cmd, order, token, reply);                           \
            return;                                                        \
        }                                                                  \
        B5DSPNoteCall();                                                   \
        ((void (*)(id, SEL, id, id, id))orig)(                             \
            self, cmd, B5DSPFilterCollection(order, label), token, reply); \
    }
#define B5DSP_UPDATEALL2(name, label)                                      \
    static void name(id self, SEL cmd, id order, id reply) {               \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        if (!orig) return;                                                 \
        if (!B5DStayPutOn()) {                                             \
            ((void (*)(id, SEL, id, id))orig)(self, cmd, order, reply);    \
            return;                                                        \
        }                                                                  \
        B5DSPNoteCall();                                                   \
        ((void (*)(id, SEL, id, id))orig)(                                 \
            self, cmd, B5DSPFilterCollection(order, label), reply);        \
    }
B5DSP_REPLY2(B5DSPManagerGet, @"D3.manager.getUpdates")
B5DSP_REPLY2(B5DSPManagerReload, @"D3.manager.reload")
B5DSP_REPLY2(B5DSPManagerReloadBG, @"D3.manager.reloadBackground")
B5DSP_UPDATEALL3(B5DSPManagerUpdateAll, @"D3.manager.updateAll")
B5DSP_REPLY1(B5DSPServiceGet, @"D3.service.getUpdates")
B5DSP_REPLY1(B5DSPServiceReload, @"D3.service.reload")
B5DSP_REPLY1(B5DSPServiceReloadBG, @"D3.service.reloadBackground")
B5DSP_UPDATEALL2(B5DSPServiceUpdateAll, @"D3.service.updateAll")
B5DSP_REPLY1(B5DSPC1Get, @"C1.getUpdates")
B5DSP_REPLY1(B5DSPC1GetMetrics, @"C1.getUpdatesIncludingMetrics")
B5DSP_REPLY1(B5DSPC1Reload, @"C1.reload")
B5DSP_REPLY1(B5DSPC1ReloadBG, @"C1.reloadBackground")
B5DSP_UPDATEALL2(B5DSPC1UpdateAll, @"C1.updateAll")
B5DSP_REPLY1(B5DSPC2Get, @"C2.getUpdates")
B5DSP_REPLY1(B5DSPC2GetMetrics, @"C2.getUpdatesIncludingMetrics")
B5DSP_REPLY1(B5DSPC2Reload, @"C2.reload")
B5DSP_REPLY1(B5DSPC2ReloadBG, @"C2.reloadBackground")
B5DSP_UPDATEALL2(B5DSPC2UpdateAll, @"C2.updateAll")

static void B5DSPHook(NSString *className, NSString *selName, IMP imp,
                      const char *args, char ret) {
    Class cls = NSClassFromString(className);
    if (!cls) return;
    B5DOrigInit();
    NSString *key = B5DKey(cls, NSSelectorFromString(selName));
    [b5dOrigLock lock];
    BOOL already = [b5dInstalled containsObject:key];
    [b5dOrigLock unlock];
    if (B5DSwizzle(cls, selName, imp, args, ret) && !already) {
        NSString *entry =
            [NSString stringWithFormat:@"-[%@ %@]", className, selName];
        @synchronized (b5dSPLock) {
            if (![b5dSPHooks containsObject:entry])
                [b5dSPHooks addObject:entry];
        }
    }
}
static void B5DSPConfigChanged(void) {
    if (!B5DStayPutOn()) return;
    B5DSPLoadConfig();
    @synchronized (b5dSPLock) { b5dSPStatusDirty = YES; }
    B5DSPWriteStatus(YES);
    if (B5DIsAppStored()) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(
                           DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            @try {
                Class cls = NSClassFromString(@"UpdatesManager");
                id manager = nil;
                SEL shared = @selector(sharedManager);
                if (cls && [cls respondsToSelector:shared] &&
                    B5DReturnTypeOf((id)cls, shared) == '@')
                    manager = ((id (*)(id, SEL))objc_msgSend)(
                        (id)cls, shared);
                SEL reload = @selector(reloadApplicationBadgeWithReason:);
                if (manager && [manager respondsToSelector:reload] &&
                    B5DCheckMethod(object_getClass(manager), reload,
                                   "@", 'v'))
                    ((void (*)(id, SEL, id))objc_msgSend)(
                        manager, reload, @"StayPut config changed");
            } @catch (id e) {
            }
        });
    }
}
static void B5DSPInitState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        b5dSPLock = [[NSObject alloc] init];
        b5dSPHooks = [NSMutableArray array];
        b5dSPCounters = [NSMutableDictionary dictionary];
        b5dSPHiddenSeen = [NSMutableSet set];
        b5dSPBlocked = [NSSet set];
        b5dSPProcessLabel = B5DIsAppStored() ? @"appstored" : @"AppStore";
    });
}
static void B5DInstallStayPutCore(void) {
    if (!B5DIsAppStore() && !B5DIsAppStored()) return;
    B5DSPInitState();
    // 两分支对调对齐原版:appstored 装 D 类 12 钩,AppStore 装 C 类 10 钩
    if (B5DIsAppStored()) {
        B5DSPHook(@"AppUpdatesDatabaseTransaction",
            @"mergeAvailableUpdates:withReason:updatableApps:"
            @"expectedCodeSignatureUpdateEvidForItemID:availableCount:"
            @"notifyChanges:bundleIDs:",
            (IMP)B5DSPMerge, "@*@@***", '@');
        B5DSPHook(@"AppUpdatesDatabaseSession",
                  @"enumerateUpdatesUsingBlock:",
                  (IMP)B5DSPEnumerate, "@", 'v');
        B5DSPHook(@"AppUpdatesDatabaseSession",
                  @"_enumerateUpdatesMatchingPredicate:usingBlock:",
                  (IMP)B5DSPEnumeratePredicate, "@@", 'v');
        B5DSPHook(@"AppUpdatesDatabaseSession", @"updateForBundleID:",
                  (IMP)B5DSPUpdateForBundleID, "@", '@');
        B5DSPHook(@"UpdatesManager",
                  @"getUpdatesWithRequestToken:replyHandler:",
                  (IMP)B5DSPManagerGet, "@@", 'v');
        B5DSPHook(@"UpdatesManager",
                  @"reloadFromServerWithRequestToken:replyHandler:",
                  (IMP)B5DSPManagerReload, "@@", 'v');
        B5DSPHook(@"UpdatesManager",
                  @"reloadFromServerInBackgroundWithToken:completionBlock:",
                  (IMP)B5DSPManagerReloadBG, "@@", 'v');
        B5DSPHook(@"UpdatesManager",
                  @"updateAllWithOrder:requestToken:replyHandler:",
                  (IMP)B5DSPManagerUpdateAll, "@@@", 'v');
        B5DSPHook(@"UpdatesService", @"getUpdatesWithReplyHandler:",
                  (IMP)B5DSPServiceGet, "@", 'v');
        B5DSPHook(@"UpdatesService",
                  @"reloadFromServerWithReplyHandler:",
                  (IMP)B5DSPServiceReload, "@", 'v');
        B5DSPHook(@"UpdatesService",
                  @"reloadFromServerInBackgroundWithCompletionBlock:",
                  (IMP)B5DSPServiceReloadBG, "@", 'v');
        B5DSPHook(@"UpdatesService", @"updateAllWithOrder:replyHandler:",
                  (IMP)B5DSPServiceUpdateAll, "@@", 'v');
    } else {
        struct { NSString *cls; IMP get, metrics, reload, reloadBG,
                 updateAll; } sides[] = {
            { @"ASDUpdatesService", (IMP)B5DSPC1Get, (IMP)B5DSPC1GetMetrics,
              (IMP)B5DSPC1Reload, (IMP)B5DSPC1ReloadBG,
              (IMP)B5DSPC1UpdateAll },
            { @"ASDSoftwareUpdatesStore", (IMP)B5DSPC2Get,
              (IMP)B5DSPC2GetMetrics, (IMP)B5DSPC2Reload,
              (IMP)B5DSPC2ReloadBG, (IMP)B5DSPC2UpdateAll },
        };
        for (int i = 0; i < 2; i++) {
            B5DSPHook(sides[i].cls, @"getUpdatesWithCompletionBlock:",
                      sides[i].get, "@", 'v');
            B5DSPHook(sides[i].cls,
                      @"getUpdatesIncludingMetricsWithCompletionBlock:",
                      sides[i].metrics, "@", 'v');
            B5DSPHook(sides[i].cls,
                      @"reloadFromServerWithCompletionBlock:",
                      sides[i].reload, "@", 'v');
            B5DSPHook(sides[i].cls,
                      @"reloadFromServerInBackgroundWithCompletionBlock:",
                      sides[i].reloadBG, "@", 'v');
            B5DSPHook(sides[i].cls,
                      @"updateAllWithOrder:completionBlock:",
                      sides[i].updateAll, "@@", 'v');
        }
    }
    if (!b5dSPNotifyRegistered) {
        b5dSPNotifyRegistered = YES;
        int token = 0;
        // Darwin 通知立即投递到全局队列:appstored 无主队列
        // runloop 保障,挂主队列会延迟/永不投递。
        notify_register_dispatch(
            "com.tsangbaby.stayput/changed", &token,
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
            ^(int t) { B5DSPConfigChanged(); });
    }
    B5DSPLoadConfig(); // 无条件 loadConfig:关时也须读配置供热开
    if (B5DStayPutOn()) {
        B5DSPWriteStatus(YES);
        b5dSPInitialized = YES;
    }
}

#pragma mark - 2b. StayPutUI(AppStore 内管理界面)
// 原版钩子全表:
//  UIViewController viewWillAppear:/viewDidAppear: orig 后注入
//   账户页 navigation bar「屏蔽更新」按钮。
//  scene delegate(Info.plist UIApplicationSceneManifest 解析,
//   无则 DidFinishLaunching 时补 app delegate):
//   scene:willConnectToSession:options: orig 后 shortcut type
//    为 com.tsangbaby.stayput.manage 时 present;
//   windowScene:performActionForShortcutItem:completionHandler:
//    manage 时 present+completion(YES) 不调 orig,否则 orig
//    或 completion(NO)。
//  app delegate application:performActionForShortcutItem:
//   completionHandler: 同上。
//  shortcut item:DidFinishLaunching/DidBecomeActive 时追加
//   type com.tsangbaby.stayput.manage、标题「屏蔽更新」、
//   icon nosign;已有同 type 不重复、不改顺序。
// 账户页判定:类名 AccountViewController /
// AccountCollectionViewController / AccountPageViewController
// (或 Swift 命名空间后缀);否则须为被 present 的 navigation
// 根 VC 且标题 Account/账户/帳號/帳戶/本地化 Account。
// 列表:LSApplicationWorkspace User 应用,过滤 TrollStore 与
// 无 itemID 且无 iTunesMetadata.plist 者;已屏蔽置顶,名称
// localizedCaseInsensitiveCompare 排序;搜索名称(不区分大小写
// +变音符)/包名(不区分大小写);点选立即保存 config 文件 +
// CFPreferences 双写 + notify_post 原通知;关闭后账户页
// refreshControl 延迟 0.3s 刷新(仅 changed 且经按钮打开)。
// 宿主适配:类名加 B5D 前缀防与原版同装冲突;开关关时不注入
// 按钮/shortcut、已注入的摘除、shortcut 触发直通 orig、列表
// 不打开/不保存。

static char b5dSPButtonAssocKey;
static BOOL b5dSPUIHooksInstalled;
static BOOL b5dSPShortcutInstalledByUs;
static BOOL b5dSPDelegateHooked;
static BOOL b5dSPObserversRegistered;

@interface B5DSPApp : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *name;
@end
@implementation B5DSPApp
@end

@interface B5DSPAppCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UIImageView *checkView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *idLabel;
@property (nonatomic, copy) NSString *bundleID;
- (void)setBlocked:(BOOL)blocked animated:(BOOL)animated;
@end
@implementation B5DSPAppCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style
                      reuseIdentifier:reuseIdentifier])) {
        _iconView = [[UIImageView alloc] init];
        _iconView.layer.cornerRadius = 7.5;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.clipsToBounds = YES;
        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = [UIFont systemFontOfSize:15
                                           weight:UIFontWeightSemibold];
        _idLabel = [[UILabel alloc] init];
        _idLabel.font = [UIFont systemFontOfSize:11.5];
        _idLabel.textColor = [UIColor secondaryLabelColor];
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:19
                                                           weight:UIFontWeightSemibold];
        _checkView = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"checkmark.circle"
                    withConfiguration:config]];
        _checkView.tintColor = [UIColor systemBlueColor];
        _checkView.contentMode = UIViewContentModeScaleAspectFit;
        for (UIView *view in @[ _iconView, _nameLabel, _idLabel,
                                _checkView ]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [self.contentView addSubview:view];
        }
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor
                constraintEqualToAnchor:margins.leadingAnchor],
            [_iconView.centerYAnchor
                constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:32],
            [_iconView.heightAnchor constraintEqualToConstant:32],
            [_checkView.trailingAnchor
                constraintEqualToAnchor:margins.trailingAnchor],
            [_checkView.centerYAnchor
                constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_checkView.widthAnchor constraintEqualToConstant:22],
            [_checkView.heightAnchor constraintEqualToConstant:22],
            [_nameLabel.leadingAnchor
                constraintEqualToAnchor:_iconView.trailingAnchor
                               constant:12],
            [_nameLabel.trailingAnchor
                constraintLessThanOrEqualToAnchor:_checkView.leadingAnchor
                                         constant:-10],
            [_nameLabel.bottomAnchor
                constraintEqualToAnchor:self.contentView.centerYAnchor
                               constant:-1],
            [_idLabel.leadingAnchor
                constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_idLabel.trailingAnchor
                constraintLessThanOrEqualToAnchor:_checkView.leadingAnchor
                                         constant:-10],
            [_idLabel.topAnchor
                constraintEqualToAnchor:self.contentView.centerYAnchor
                               constant:2],
        ]];
        self.separatorInset = UIEdgeInsetsMake(0, 60, 0, 0);
    }
    return self;
}
- (void)setBlocked:(BOOL)blocked animated:(BOOL)animated {
    if (!animated) {
        self.checkView.alpha = blocked ? 1 : 0;
        self.checkView.transform = CGAffineTransformIdentity;
        return;
    }
    if (blocked) {
        self.checkView.alpha = 0;
        self.checkView.transform =
            CGAffineTransformMakeScale(0.3, 0.3);
        [UIView animateWithDuration:0.45 delay:0
            usingSpringWithDamping:0.55 initialSpringVelocity:0.8
            options:UIViewAnimationOptionAllowUserInteraction
            animations:^{
                self.checkView.alpha = 1;
                self.checkView.transform = CGAffineTransformIdentity;
            } completion:nil];
    } else {
        [UIView animateWithDuration:0.2 delay:0
            options:UIViewAnimationOptionAllowUserInteraction
            animations:^{
                self.checkView.alpha = 0;
                self.checkView.transform =
                    CGAffineTransformMakeScale(0.3, 0.3);
            } completion:^(BOOL finished) {
                self.checkView.transform = CGAffineTransformIdentity;
            }];
    }
}
@end

static id B5DSPSafeValue(id obj, NSString *key) {
    SEL sel = NSSelectorFromString(key);
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (id e) {
        return nil;
    }
}
static void B5DSPPresentFrom(UIViewController *presenter,
                             UIViewController *refreshPage);
static void B5DSPScheduleRefresh(UIViewController *page, BOOL changed);

@interface B5DSPBlockController : UITableViewController
    <UISearchResultsUpdating, UIAdaptivePresentationControllerDelegate>
@property (nonatomic) BOOL changed;
@property (nonatomic, strong) NSMutableDictionary *config;
@property (nonatomic, strong) NSArray<B5DSPApp *> *apps;
@property (nonatomic, strong) NSArray<B5DSPApp *> *shown;
@property (nonatomic, strong) UISearchController *search;
@property (nonatomic, strong) NSCache *icons;
@property (nonatomic, strong) UISelectionFeedbackGenerator *haptic;
@property (nonatomic, copy) void (^onClose)(BOOL changed);
@end
@implementation B5DSPBlockController
- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}
- (BOOL)isBlocked:(NSString *)bundleID {
    return [self.config[@"blocked"] containsObject:bundleID];
}
- (NSString *)headerText {
    return [NSString stringWithFormat:
        @"点一下屏蔽或取消（✓ 为已屏蔽，共 %lu 个）",
        (unsigned long)[self.config[@"blocked"] count]];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"屏蔽更新";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"完成"
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(done)];
    self.icons = [[NSCache alloc] init];
    self.haptic = [[UISelectionFeedbackGenerator alloc] init];
    self.tableView.rowHeight = 50;
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    [self.tableView registerClass:[B5DSPAppCell class]
           forCellReuseIdentifier:@"app"];
    self.search = [[UISearchController alloc]
        initWithSearchResultsController:nil];
    self.search.obscuresBackgroundDuringPresentation = NO;
    self.search.searchResultsUpdater = self;
    self.search.searchBar.placeholder = @"搜索应用名或包名";
    self.search.searchBar.autocapitalizationType =
        UITextAutocapitalizationTypeNone;
    self.navigationItem.searchController = self.search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    NSDictionary *dict = [NSDictionary
        dictionaryWithContentsOfFile:B5DSPConfigPath()];
    self.config = [dict isKindOfClass:[NSDictionary class]]
        ? [dict mutableCopy] : [NSMutableDictionary dictionary];
    if (![self.config[@"blocked"] isKindOfClass:[NSArray class]])
        self.config[@"blocked"] = @[];
    self.config[@"enabled"] = @YES; // 原版打开 UI 即置 true
    NSSet *blockedSet = [NSSet setWithArray:self.config[@"blocked"]];
    NSMutableArray<B5DSPApp *> *apps = [NSMutableArray array];
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    id workspace = nil;
    SEL defaultSel = @selector(defaultWorkspace);
    if (workspaceClass && [workspaceClass respondsToSelector:defaultSel] &&
        B5DReturnTypeOf((id)workspaceClass, defaultSel) == '@')
        workspace = ((id (*)(id, SEL))objc_msgSend)(
            (id)workspaceClass, defaultSel);
    NSArray *installed = nil;
    SEL allSel = @selector(allInstalledApplications);
    if (workspace && [workspace respondsToSelector:allSel] &&
        B5DReturnTypeOf(workspace, allSel) == '@')
        installed = ((id (*)(id, SEL))objc_msgSend)(workspace, allSel);
    NSFileManager *fm = [NSFileManager defaultManager];
    for (id proxy in installed ?: @[]) {
        if (![B5DSPSafeValue(proxy, @"applicationType")
                isEqual:@"User"])
            continue;
        id bundleID = B5DSPSafeValue(proxy, @"applicationIdentifier");
        if (![bundleID isKindOfClass:[NSString class]] ||
            ![bundleID length])
            continue;
        id itemID = B5DSPSafeValue(proxy, @"itemID");
        BOOL hasItemID = [itemID respondsToSelector:
                              @selector(longLongValue)] &&
                         [itemID longLongValue] > 0;
        id containerURL = B5DSPSafeValue(proxy, @"bundleContainerURL");
        if ([containerURL isKindOfClass:[NSURL class]]) {
            NSString *path = [(NSURL *)containerURL path];
            if ([fm fileExistsAtPath:
                    [path stringByAppendingPathComponent:@"_TrollStore"]] ||
                [fm fileExistsAtPath:[path
                    stringByAppendingPathComponent:@"_TrollStoreLite"]])
                continue;
            if (!hasItemID &&
                ![fm fileExistsAtPath:[path stringByAppendingPathComponent:
                    @"iTunesMetadata.plist"]])
                continue;
        } else if (!hasItemID) {
            continue;
        }
        B5DSPApp *app = [[B5DSPApp alloc] init];
        app.bundleID = bundleID;
        id name = B5DSPSafeValue(proxy, @"localizedName");
        app.name = ([name isKindOfClass:[NSString class]] &&
                    [name length]) ? name : bundleID;
        [apps addObject:app];
    }
    [apps sortUsingComparator:^NSComparisonResult(B5DSPApp *a,
                                                  B5DSPApp *b) {
        BOOL aBlocked = [blockedSet containsObject:a.bundleID];
        BOOL bBlocked = [blockedSet containsObject:b.bundleID];
        if (aBlocked != bBlocked)
            return aBlocked ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    self.apps = apps;
    self.shown = apps;
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.navigationController.presentationController.delegate = self;
}
- (void)updateSearchResultsForSearchController:
    (UISearchController *)searchController {
    NSString *text = [searchController.searchBar.text
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
    if (!text.length) {
        self.shown = self.apps;
    } else {
        self.shown = [self.apps filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(B5DSPApp *app, NSDictionary *bindings) {
                    return [app.name rangeOfString:text
                        options:NSCaseInsensitiveSearch |
                                NSDiacriticInsensitiveSearch].location !=
                               NSNotFound ||
                           [app.bundleID rangeOfString:text
                               options:NSCaseInsensitiveSearch].location !=
                               NSNotFound;
                }]];
    }
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return self.shown.count;
}
- (NSString *)tableView:(UITableView *)tableView
titleForHeaderInSection:(NSInteger)section {
    return [self headerText];
}
- (NSString *)tableView:(UITableView *)tableView
titleForFooterInSection:(NSInteger)section {
    if (self.shown.count)
        return @"被屏蔽的应用不出现在更新列表、不计角标、不自动更新。";
    return self.search.searchBar.text.length
        ? @"没有匹配的应用。" : @"没有读取到 App Store 应用。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    B5DSPAppCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"app"
                                        forIndexPath:indexPath];
    B5DSPApp *app = self.shown[indexPath.row];
    cell.bundleID = app.bundleID;
    cell.nameLabel.text = app.name;
    cell.idLabel.text = app.bundleID;
    [cell setBlocked:[self isBlocked:app.bundleID] animated:NO];
    UIImage *icon = [self.icons objectForKey:app.bundleID];
    if (icon) {
        cell.iconView.image = icon;
    } else {
        cell.iconView.image = nil;
        NSString *bundleID = app.bundleID;
        __weak B5DSPBlockController *weakSelf = self;
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            UIImage *image = nil;
            @try {
                SEL sel = NSSelectorFromString(
                    @"_applicationIconImageForBundleIdentifier:"
                    @"format:scale:");
                if ([UIImage respondsToSelector:sel] &&
                    B5DCheckMethod(object_getClass((id)[UIImage class]),
                                   sel, "@qd", '@'))
                    image = ((id (*)(id, SEL, id, NSInteger, double))
                        objc_msgSend)((id)[UIImage class], sel, bundleID,
                                      2, [UIScreen mainScreen].scale);
            } @catch (id e) {
            }
            if (!image) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                B5DSPBlockController *strongSelf = weakSelf;
                if (!strongSelf) return;
                [strongSelf.icons setObject:image forKey:bundleID];
                if ([cell.bundleID isEqualToString:bundleID])
                    cell.iconView.image = image;
            });
        });
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView
didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!B5DStayPutOn()) return; // 关时不保存
    B5DSPApp *app = self.shown[indexPath.row];
    NSMutableArray *blocked = [self.config[@"blocked"] mutableCopy];
    BOOL wasBlocked = [blocked containsObject:app.bundleID];
    if (wasBlocked) [blocked removeObject:app.bundleID];
    else [blocked addObject:app.bundleID];
    [blocked sortUsingSelector:@selector(compare:)];
    self.config[@"blocked"] = blocked;
    NSString *path = B5DSPConfigPath();
    [[NSFileManager defaultManager]
        createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    [self.config writeToFile:path atomically:YES];
    CFPreferencesSetAppValue(CFSTR("enabled"),
        (__bridge CFPropertyListRef)self.config[@"enabled"],
        CFSTR("com.tsangbaby.stayput"));
    CFPreferencesSetAppValue(CFSTR("blocked"),
        (__bridge CFPropertyListRef)self.config[@"blocked"],
        CFSTR("com.tsangbaby.stayput"));
    CFPreferencesAppSynchronize(CFSTR("com.tsangbaby.stayput"));
    notify_post("com.tsangbaby.stayput/changed");
    self.changed = YES;
    [self.haptic selectionChanged];
    UITableViewCell *cell =
        [tableView cellForRowAtIndexPath:indexPath];
    if ([cell isKindOfClass:[B5DSPAppCell class]])
        [(B5DSPAppCell *)cell setBlocked:!wasBlocked animated:YES];
    UIView *header = [tableView headerViewForSection:0];
    if ([header isKindOfClass:[UITableViewHeaderFooterView class]]) {
        [(UITableViewHeaderFooterView *)header textLabel].text =
            [self headerText];
        [header setNeedsLayout];
    }
}
- (void)finish {
    void (^onClose)(BOOL) = self.onClose;
    self.onClose = nil;
    if (onClose) onClose(self.changed);
}
- (void)presentationControllerDidDismiss:
    (UIPresentationController *)presentationController {
    [self finish];
}
- (void)done {
    self.search.active = NO;
    __weak B5DSPBlockController *weakSelf = self;
    [self.navigationController dismissViewControllerAnimated:YES
        completion:^{ [weakSelf finish]; }];
}
@end

@interface B5DSPButtonTarget : NSObject
@property (nonatomic, weak) UIViewController *page;
- (void)tap;
@end
@implementation B5DSPButtonTarget
- (void)tap {
    if (!B5DStayPutOn()) return;
    B5DSPPresentFrom(self.page, self.page);
}
@end

static UIScrollView *B5DSPFindRefreshView(UIView *view) {
    if (!view || view.hidden) return nil;
    if ([view isKindOfClass:[UIScrollView class]]) {
        UIRefreshControl *refresh =
            [(UIScrollView *)view refreshControl];
        if (refresh.isEnabled &&
            (refresh.allControlEvents & UIControlEventValueChanged))
            return (UIScrollView *)view;
    }
    for (UIView *subview in view.subviews) {
        UIScrollView *found = B5DSPFindRefreshView(subview);
        if (found) return found;
    }
    return nil;
}
static void B5DSPScheduleRefresh(UIViewController *page, BOOL changed) {
    if (!changed) return;
    __weak UIViewController *weakPage = page;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongPage = weakPage;
        if (!strongPage.viewIfLoaded.window) return;
        UIScrollView *scroll = B5DSPFindRefreshView(strongPage.view);
        UIRefreshControl *refresh = scroll.refreshControl;
        if (refresh && !refresh.isRefreshing) {
            [refresh beginRefreshing];
            [refresh sendActionsForControlEvents:
                         UIControlEventValueChanged];
        }
    });
}
static void B5DSPPresentFrom(UIViewController *presenter,
                             UIViewController *refreshPage) {
    if (!presenter || !B5DStayPutOn()) return;
    if ([presenter isKindOfClass:[UINavigationController class]] &&
        [[(UINavigationController *)presenter viewControllers]
            .firstObject isKindOfClass:[B5DSPBlockController class]])
        return;
    B5DSPBlockController *controller =
        [[B5DSPBlockController alloc] init];
    __weak UIViewController *weakPage = refreshPage;
    controller.onClose = ^(BOOL changed) {
        B5DSPScheduleRefresh(weakPage, changed);
    };
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:controller];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.sheetPresentationController.prefersGrabberVisible = NO;
    [presenter presentViewController:nav animated:YES completion:nil];
}
static void B5DSPPresentRetry(int attemptsLeft) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!B5DStayPutOn()) return;
        UIViewController *top = nil;
        for (UIScene *scene in
             [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *window in
                 [(UIWindowScene *)scene windows]) {
                if (!window.isKeyWindow) continue;
                top = window.rootViewController;
                while (top.presentedViewController &&
                       !top.presentedViewController.isBeingDismissed)
                    top = top.presentedViewController;
                break;
            }
            if (top) break;
        }
        BOOL ready = top && top.viewIfLoaded.window &&
                     !top.isBeingPresented &&
                     !top.transitionCoordinator;
        if (!ready) {
            if (attemptsLeft > 1)
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             (int64_t)(0.2 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                                   B5DSPPresentRetry(attemptsLeft - 1);
                               });
            return;
        }
        B5DSPPresentFrom(top, nil);
    });
}
static void B5DSPRemoveButton(UIViewController *vc) {
    UIBarButtonItem *button =
        objc_getAssociatedObject(vc, &b5dSPButtonAssocKey);
    if (!button) return;
    NSMutableArray *items =
        [vc.navigationItem.rightBarButtonItems mutableCopy];
    [items removeObject:button];
    vc.navigationItem.rightBarButtonItems = items;
    objc_setAssociatedObject(vc, &b5dSPButtonAssocKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void B5DSPInjectButton(UIViewController *vc) {
    if (!vc || [vc isKindOfClass:[B5DSPBlockController class]]) return;
    if (!B5DStayPutOn()) {
        B5DSPRemoveButton(vc);
        return;
    }
    NSString *className = NSStringFromClass([vc class]);
    BOOL accountClass = NO;
    for (NSString *name in @[ @"AccountViewController",
                              @"AccountCollectionViewController",
                              @"AccountPageViewController" ])
        if ([className isEqualToString:name] ||
            [className hasSuffix:[@"." stringByAppendingString:name]]) {
            accountClass = YES;
            break;
        }
    if (!accountClass) {
        UINavigationController *nav = vc.navigationController;
        if (!nav || nav.viewControllers.firstObject != vc ||
            !nav.presentingViewController)
            return;
        NSString *title = vc.navigationItem.title ?: vc.title;
        if (!title.length) return;
        NSString *localized = [[NSBundle mainBundle]
            localizedStringForKey:@"Account" value:@"Account" table:nil];
        if (![title isEqualToString:@"Account"] &&
            ![title isEqualToString:@"账户"] &&
            ![title isEqualToString:@"帳號"] &&
            ![title isEqualToString:@"帳戶"] &&
            ![title isEqualToString:localized])
            return;
    }
    UIBarButtonItem *button =
        objc_getAssociatedObject(vc, &b5dSPButtonAssocKey);
    NSArray *items = vc.navigationItem.rightBarButtonItems ?: @[];
    if (button && [items containsObject:button]) return;
    if (!button) {
        B5DSPButtonTarget *target = [[B5DSPButtonTarget alloc] init];
        target.page = vc;
        button = [[UIBarButtonItem alloc] initWithTitle:@"屏蔽更新"
                                                  style:UIBarButtonItemStylePlain
                                                 target:target
                                                 action:@selector(tap)];
        objc_setAssociatedObject(button, @selector(tap), target,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, &b5dSPButtonAssocKey, button,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableArray *newItems = [items mutableCopy];
    [newItems addObject:button];
    vc.navigationItem.rightBarButtonItems = newItems;
}
static void B5DSPViewWillAppear(id self, SEL cmd, BOOL animated) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPViewWillAppear);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, cmd, animated);
    B5DSPInjectButton(self);
}
static void B5DSPViewDidAppear(id self, SEL cmd, BOOL animated) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPViewDidAppear);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, cmd, animated);
    B5DSPInjectButton(self);
}
static BOOL B5DSPIsManageShortcut(id shortcutItem) {
    id type = B5DCallObj(shortcutItem, @"type");
    return [type isEqual:@"com.tsangbaby.stayput.manage"];
}
static void B5DSPSceneWillConnect(id self, SEL cmd, id scene,
                                  id session, id options) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPSceneWillConnect);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, cmd, scene, session,
                                              options);
    if (B5DStayPutOn() &&
        B5DSPIsManageShortcut(B5DCallObj(options, @"shortcutItem")))
        B5DSPPresentRetry(25);
}
static void B5DSPWindowSceneShortcut(id self, SEL cmd, id scene,
                                     id shortcutItem, id completion) {
    if (B5DStayPutOn() && B5DSPIsManageShortcut(shortcutItem)) {
        B5DSPPresentRetry(25);
        if (completion) ((void (^)(BOOL))completion)(YES);
        return;
    }
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPWindowSceneShortcut);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, cmd, scene,
                                              shortcutItem, completion);
    else if (completion)
        ((void (^)(BOOL))completion)(NO);
}
static void B5DSPAppShortcut(id self, SEL cmd, id application,
                             id shortcutItem, id completion) {
    if (B5DStayPutOn() && B5DSPIsManageShortcut(shortcutItem)) {
        B5DSPPresentRetry(25);
        if (completion) ((void (^)(BOOL))completion)(YES);
        return;
    }
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DSPAppShortcut);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, cmd, application,
                                              shortcutItem, completion);
    else if (completion)
        ((void (^)(BOOL))completion)(NO);
}
static void B5DSPInstallShortcutItem(void) {
    if (!B5DStayPutOn()) return;
    @try {
        UIApplication *app = [UIApplication sharedApplication];
        NSMutableArray *items = [app.shortcutItems mutableCopy]
            ?: [NSMutableArray array];
        for (UIApplicationShortcutItem *item in items)
            if ([item.type isEqualToString:
                      @"com.tsangbaby.stayput.manage"])
                return;
        UIApplicationShortcutItem *item =
            [[UIApplicationShortcutItem alloc]
                initWithType:@"com.tsangbaby.stayput.manage"
              localizedTitle:@"屏蔽更新"
           localizedSubtitle:nil
                        icon:[UIApplicationShortcutIcon
                                 iconWithSystemImageName:@"nosign"]
                    userInfo:nil];
        [items addObject:item];
        app.shortcutItems = items;
        b5dSPShortcutInstalledByUs = YES;
    } @catch (id e) {
    }
}
static void B5DSPRemoveShortcutItem(void) {
    if (!b5dSPShortcutInstalledByUs) return;
    b5dSPShortcutInstalledByUs = NO;
    @try {
        UIApplication *app = [UIApplication sharedApplication];
        NSMutableArray *items = [app.shortcutItems mutableCopy];
        [items filterUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(UIApplicationShortcutItem *item, NSDictionary *b) {
                return ![item.type isEqualToString:
                             @"com.tsangbaby.stayput.manage"];
            }]];
        app.shortcutItems = items;
    } @catch (id e) {
    }
}
static void B5DSPHookSceneDelegateClass(Class cls) {
    if (!cls) return;
    B5DAddOrSwizzle(cls, @"scene:willConnectToSession:options:",
                    (IMP)B5DSPSceneWillConnect, "v@:@@@");
    B5DAddOrSwizzle(cls,
        @"windowScene:performActionForShortcutItem:completionHandler:",
        (IMP)B5DSPWindowSceneShortcut, "v@:@@@?");
    b5dSPDelegateHooked = YES;
}
static void B5DSPDidFinishLaunching(void) {
    if (!B5DStayPutOn()) return;
    if (!b5dSPDelegateHooked) {
        id delegate = [UIApplication sharedApplication].delegate;
        if (delegate) {
            b5dSPDelegateHooked = YES;
            B5DAddOrSwizzle([delegate class],
                @"application:performActionForShortcutItem:"
                @"completionHandler:",
                (IMP)B5DSPAppShortcut, "v@:@@@?");
            for (UIScene *scene in
                 [UIApplication sharedApplication].connectedScenes) {
                id sceneDelegate = B5DCallObj(scene, @"delegate");
                if (sceneDelegate) {
                    B5DAddOrSwizzle([sceneDelegate class],
                        @"windowScene:performActionForShortcutItem:"
                        @"completionHandler:",
                        (IMP)B5DSPWindowSceneShortcut, "v@:@@@?");
                    break;
                }
            }
        }
    }
    B5DSPInstallShortcutItem();
}
static void B5DInstallStayPutUI(void) {
    if (!B5DIsAppStore()) return;
    if (!B5DStayPutOn()) {
        B5DSPRemoveShortcutItem();
        return;
    }
    if (!b5dSPUIHooksInstalled) {
        b5dSPUIHooksInstalled = YES;
        B5DSwizzle([UIViewController class], @"viewWillAppear:",
                   (IMP)B5DSPViewWillAppear, "B", 'v');
        B5DSwizzle([UIViewController class], @"viewDidAppear:",
                   (IMP)B5DSPViewDidAppear, "B", 'v');
        NSDictionary *info = [NSBundle mainBundle].infoDictionary;
        NSDictionary *manifest = info[@"UIApplicationSceneManifest"];
        NSDictionary *configs = manifest[@"UISceneConfigurations"];
        for (id value in configs.allValues ?: @[]) {
            if (![value isKindOfClass:[NSArray class]]) continue;
            for (id entry in value) {
                if (![entry isKindOfClass:[NSDictionary class]])
                    continue;
                NSString *name = entry[@"UISceneDelegateClassName"];
                if ([name isKindOfClass:[NSString class]])
                    B5DSPHookSceneDelegateClass(
                        NSClassFromString(name));
            }
        }
    }
    if (!b5dSPObserversRegistered) {
        b5dSPObserversRegistered = YES;
        NSNotificationCenter *center =
            [NSNotificationCenter defaultCenter];
        [center addObserverForName:
                    UIApplicationDidFinishLaunchingNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *note) {
                            B5DSPDidFinishLaunching();
                        }];
        [center addObserverForName:
                    UIApplicationDidBecomeActiveNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *note) {
                            B5DSPInstallShortcutItem();
                        }];
    }
    // 宿主开关在启动后才打开时补装(原版 ctor 在启动前)。
    B5DSPDidFinishLaunching();
}

#pragma mark - 3. WXNoInterrupt wxNoInterruptEnabled
// 原版钩子全表(微信侧 27 ObjC + 5 C,SpringBoard 侧 4):
//  AVAudioPlayer play;AVPlayer play;AVAudioEngine
//  startAndReturnError:;AVCaptureSession addInput:/startRunning;
//  UIApplication sendEvent:;
//  CXProvider reportNewIncomingCallWithUUID:update:completion: /
//   reportOutgoingCallWithUUID:startedConnectingAtDate: /
//   reportOutgoingCallWithUUID:connectedAtDate:;
//  CXCallController requestTransaction:completion: /
//   requestTransactionWithActions:completion: /
//   requestTransactionWithAction:completion:;
//  AVAudioSession setCategory:error: / setCategory:withOptions:
//   error: / setCategory:mode:options:error: / setCategory:mode:
//   routeSharingPolicy:options:error: / setActive:error: /
//   setActive:withOptions:error: / setActive:withFlags:error: /
//   setPreferredInput:error: / setMode:error: /
//   overrideOutputAudioPort:error:;
//  NSNotificationCenter postNotificationName:object:userInfo:;
//  CXCallObserver setDelegate:queue:/calls;
//  CTCallCenter setCallEventHandler:/currentCalls;
//  C:AudioSessionSetActive / AudioSessionSetActiveWithFlags /
//   AudioSessionSetProperty / AudioOutputUnitStart / AudioQueueStart;
//  SB:SBVolumeHardwareButtonActions volumeIncrease/Decrease
//   PressDownWithModifiers:,SBLockHardwareButton singlePress:/
//   buttonDown:(先 notify_post 静音通知再 orig,不吞按键)。
// 状态机:ownUUIDs 只加不删;externalRinging/externalConnected
// 两集合。shouldRing=响铃非空且已接通为空(且 category 为
// PlayAndRecord 才播铃);externalActive=自建 observer calls 中
// 存在非自有、未结束、已接通或呼出中的通话,此时封锁微信音频
// 并拒绝微信新来电(completion CXErrorDomainIncomingCall/3)。
// 外部响铃转接通时伪造中断 Began(@1),从不伪造 Ended;响铃期
// 真实中断 Began 被吞,Ended 直通。铃声 Reflection.m4r 优先、
// Opening.m4r 兜底,volume 0.5、loops -1;outputVolume KVO、
// SB 静音通知、触摸 began 停铃。
// 宿主适配:CallKit/CoreTelephony/AVFoundation/AudioToolbox
// dlopen 后动态取类(原版 dylib 直接链接);C hook 经 dlsym
// MSHookFunction;开关关时全部直通、停铃、摘 proxy 恢复原
// delegate、注销 KVO/notify、恢复 prefersNoInterruptions 与
// capture session 的 automaticallyConfigures 标记。

static NSMutableSet *b5dWXOwnUUIDs;
static NSMutableSet *b5dWXRingingUUIDs;
static NSMutableSet *b5dWXConnectedUUIDs;
static id b5dWXVolumeObserver;
static id b5dWXMonitor;
static id b5dWXOwnObserver;
static id b5dWXRingtone;
static int b5dWXNotifyToken;
static BOOL b5dWXNotifyRegistered;
static BOOL b5dWXKVORegistered;
static BOOL b5dWXPreferenceSet;
static NSHashTable *b5dWXObservers;       // 弱引用,关时摘 proxy
static NSHashTable *b5dWXCaptureSessions; // 弱引用,关时恢复标记
static BOOL b5dWXInstalled;
static volatile int b5dWXOnCached; // 热路径只读,不走 MMOn 锁/分配
static volatile int b5dWXExternalActiveCached; // monitor 状态驱动更新
static IMP b5dWXOrigSendEvent;
static IMP b5dWXOrigPostNotification;
static BOOL b5dWXSBInstalled;

static void B5DWXStopRingtone(void) {
    id ringtone = b5dWXRingtone;
    b5dWXRingtone = nil;
    SEL stop = @selector(stop);
    if (ringtone && [ringtone respondsToSelector:stop])
        ((void (*)(id, SEL))objc_msgSend)(ringtone, stop);
}
static void B5DWXEnsureState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        b5dWXOwnUUIDs = [NSMutableSet set];
        b5dWXRingingUUIDs = [NSMutableSet set];
        b5dWXConnectedUUIDs = [NSMutableSet set];
        b5dWXObservers = [NSHashTable weakObjectsHashTable];
        b5dWXCaptureSessions = [NSHashTable weakObjectsHashTable];
    });
}
static BOOL B5DWXIsOwnCall(id call) {
    id uuid = B5DCallObj(call, @"UUID");
    if (!uuid) return NO;
    @synchronized (b5dWXOwnUUIDs) {
        return [b5dWXOwnUUIDs containsObject:uuid];
    }
}
static BOOL B5DWXShouldRing(void) {
    @synchronized (b5dWXRingingUUIDs) {
        return b5dWXRingingUUIDs.count > 0 &&
               b5dWXConnectedUUIDs.count == 0;
    }
}
static BOOL B5DWXExternalActive(void) {
    if (!b5dWXOwnObserver) return NO;
    id calls = nil;
    IMP orig = B5DOrigFor(b5dWXOwnObserver, @selector(calls),
                          NULL);
    // 自建 observer 的 calls 走 hook 时不过滤;这里直接用 orig
    // 或普通调用均可,优先 orig 避免递归判定。
    if (orig)
        calls = ((id (*)(id, SEL))orig)(b5dWXOwnObserver,
                                        @selector(calls));
    else
        calls = B5DCallObj(b5dWXOwnObserver, @"calls");
    for (id call in calls ?: @[]) {
        if (B5DWXIsOwnCall(call)) continue;
        if (B5DCallBool(call, @"hasEnded")) continue;
        if (B5DCallBool(call, @"hasConnected") ||
            B5DCallBool(call, @"isOutgoing"))
            return YES;
    }
    return NO;
}
static BOOL B5DWXBlocked(void) {
    // 热路径(音频/C 钩高频,含非主线程):只读 volatile 状态,
    // 绝不在此轮询 CXCallObserver.calls(CallKit XPC 同步查询
    // 会卡微信主线程,此前每 0.5s 查一次即卡住主因之一),
    // 也不走 MMOn 锁/字典。externalActive 由 monitor 在
    // callChanged 时异步重算更新(状态驱动,同原版)。
    return b5dWXOnCached && b5dWXExternalActiveCached;
}
static void B5DWXRefreshExternalActive(void) {
    // CXCallObserver.calls 是 CallKit 同步 XPC 查询,不能放主队列
    // (微信主线程会被拖住);后台队列查完只更新 volatile 缓存。
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        b5dWXExternalActiveCached = B5DWXExternalActive() ? 1 : 0;
    });
}
static void B5DWXRegisterOwnUUID(id uuid) {
    if (!uuid) return;
    @synchronized (b5dWXOwnUUIDs) {
        [b5dWXOwnUUIDs addObject:uuid];
    }
}
static void B5DWXRegisterOwnActions(id actions) {
    Class startClass = NSClassFromString(@"CXStartCallAction");
    if (!startClass) return;
    for (id action in actions ?: @[])
        if ([action isKindOfClass:startClass])
            B5DWXRegisterOwnUUID(B5DCallObj(action, @"callUUID"));
}
static id B5DWXAudioSession(void) {
    Class cls = NSClassFromString(@"AVAudioSession");
    SEL sel = @selector(sharedInstance);
    if (cls && [cls respondsToSelector:sel] &&
        B5DReturnTypeOf((id)cls, sel) == '@')
        return ((id (*)(id, SEL))objc_msgSend)((id)cls, sel);
    return nil;
}
static void B5DWXSetPreference(id session) {
    if (b5dWXPreferenceSet) return; // 已设过不重复 XPC 同步调用
    SEL sel = @selector(setPrefersNoInterruptionsFromSystemAlerts:error:);
    if (!session || ![session respondsToSelector:sel] ||
        !B5DCheckMethod(object_getClass(session), sel, "B^", 'B'))
        return;
    NSError *error = nil;
    BOOL ok = ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(
        session, sel, YES, &error);
    b5dWXPreferenceSet = YES;
    if (!ok) NSLog(@"[WXNI] set preference failed: %@", error);
}
static void B5DWXStartRingtone(void) {
    for (NSString *path in @[ @"/Library/Ringtones/Reflection.m4r",
                              @"/Library/Ringtones/Opening.m4r" ]) {
        Class cls = NSClassFromString(@"AVAudioPlayer");
        if (!cls) break;
        NSError *error = nil;
        id player = [[cls alloc]
            initWithContentsOfURL:[NSURL fileURLWithPath:path]
                            error:&error];
        if (!player) {
            NSLog(@"[WXNI] ringtone %@: %@", path, error);
            continue;
        }
        B5DSetPlayerVolume(player, 0.5f);
        SEL loops = @selector(setNumberOfLoops:);
        if ([player respondsToSelector:loops] &&
            B5DCheckMethod(object_getClass(player), loops, "q", 'v'))
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                player, loops, -1);
        SEL play = @selector(play);
        BOOL playing = [player respondsToSelector:play] &&
            ((BOOL (*)(id, SEL))objc_msgSend)(player, play);
        if (playing) {
            b5dWXRingtone = player;
            return;
        }
    }
    NSLog(@"[WXNI] ringtone failed to play");
}

@interface B5DWXVolume : NSObject
@end
@implementation B5DWXVolume
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (b5dWXOnCached) B5DWXStopRingtone();
    });
}
@end

@interface B5DWXMonitor : NSObject
@end
@implementation B5DWXMonitor
- (void)callObserver:(id)observer callChanged:(id)call {
    if (!b5dWXOnCached || B5DWXIsOwnCall(call)) return;
    id uuid = B5DCallObj(call, @"UUID");
    BOOL hasEnded = B5DCallBool(call, @"hasEnded");
    BOOL hasConnected = B5DCallBool(call, @"hasConnected");
    BOOL isOutgoing = B5DCallBool(call, @"isOutgoing");
    BOOL wasRinging = NO;
    BOOL startRing = NO;
    @synchronized (b5dWXRingingUUIDs) {
        if (hasEnded) {
            if (uuid) {
                [b5dWXRingingUUIDs removeObject:uuid];
                [b5dWXConnectedUUIDs removeObject:uuid];
            }
        } else if (hasConnected) {
            wasRinging = uuid &&
                [b5dWXRingingUUIDs containsObject:uuid];
            if (uuid) {
                [b5dWXRingingUUIDs removeObject:uuid];
                [b5dWXConnectedUUIDs addObject:uuid];
            }
        } else if (isOutgoing) {
            // 外部呼出未接通不入集合
        } else {
            BOOL already = uuid &&
                [b5dWXRingingUUIDs containsObject:uuid];
            if (uuid) [b5dWXRingingUUIDs addObject:uuid];
            if (!already && B5DWXShouldRing() && !b5dWXRingtone) {
                id session = B5DWXAudioSession();
                id category = B5DCallObj(session, @"category");
                if ([category isEqual:
                        @"AVAudioSessionCategoryPlayAndRecord"])
                    startRing = YES;
            }
        }
    }
    if (startRing) B5DWXStartRingtone();
    if (!B5DWXShouldRing()) B5DWXStopRingtone();
    B5DWXRefreshExternalActive();
    if (wasRinging) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:@"AVAudioSessionInterruptionNotification"
                          object:B5DWXAudioSession()
                        userInfo:@{
                            @"AVAudioSessionInterruptionTypeKey": @1
                        }];
    }
}
@end

@interface B5DWXProxy : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic, strong) dispatch_queue_t queue;
@end
@implementation B5DWXProxy
- (void)callObserver:(id)observer callChanged:(id)call {
    if (!b5dWXOnCached || B5DWXIsOwnCall(call) ||
        B5DCallBool(call, @"hasConnected")) {
        id target = self.target;
        SEL sel = @selector(callObserver:callChanged:);
        if (target && [target respondsToSelector:sel])
            ((void (*)(id, SEL, id, id))objc_msgSend)(
                target, sel, observer, call);
    }
}
@end

// 音频封锁类钩子
static BOOL B5DWXAudioPlayerPlay(id self, SEL cmd) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXAudioPlayerPlay);
    if (B5DWXBlocked()) return NO;
    return orig ? ((BOOL (*)(id, SEL))orig)(self, cmd) : NO;
}
static void B5DWXAVPlayerPlay(id self, SEL cmd) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXAVPlayerPlay);
    if (B5DWXBlocked()) return;
    if (orig) ((void (*)(id, SEL))orig)(self, cmd);
}
static BOOL B5DWXEngineStart(id self, SEL cmd, id *error) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXEngineStart);
    if (B5DWXBlocked()) return NO;
    return orig ? ((BOOL (*)(id, SEL, id *))orig)(self, cmd, error)
                : NO;
}
static void B5DWXCaptureAddInput(id self, SEL cmd, id input) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXCaptureAddInput);
    if (B5DWXBlocked()) {
        Class inputClass = NSClassFromString(@"AVCaptureDeviceInput");
        id device = B5DCallObj(input, @"device");
        SEL hasMedia = @selector(hasMediaType:);
        BOOL isAudio = inputClass &&
            [input isKindOfClass:inputClass] && device &&
            [device respondsToSelector:hasMedia] &&
            B5DCheckMethod(object_getClass(device), hasMedia, "@", 'B') &&
            ((BOOL (*)(id, SEL, id))objc_msgSend)(
                device, hasMedia, @"soun"); // AVMediaTypeAudio
        if (isAudio) return;
    }
    if (orig) ((void (*)(id, SEL, id))orig)(self, cmd, input);
}
static void B5DWXCaptureStartRunning(id self, SEL cmd) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXCaptureStartRunning);
    if (B5DWXBlocked()) {
        SEL sel = @selector(
            setAutomaticallyConfiguresApplicationAudioSession:);
        if ([self respondsToSelector:sel] &&
            B5DCheckMethod(object_getClass(self), sel, "B", 'v')) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, sel, NO);
            @synchronized (b5dWXCaptureSessions) {
                [b5dWXCaptureSessions addObject:self];
            }
        }
    }
    if (orig) ((void (*)(id, SEL))orig)(self, cmd);
}
static void B5DWXSendEvent(id self, SEL cmd, id event) {
    // 热路径(每触摸事件):只读 volatile 缓存 + 缓存 orig,
    // 禁 MMOn 锁/字符串分配/B5DOrigFor 字典查找(微信卡顿源)。
    if (b5dWXOnCached && b5dWXRingtone &&
        B5DCallInt(event, @"type") == 0) { // UIEventTypeTouches
        for (id touch in B5DCallObj(event, @"allTouches") ?: @[])
            if (B5DCallInt(touch, @"phase") == 0) { // began
                B5DWXStopRingtone();
                break;
            }
    }
    IMP orig = b5dWXOrigSendEvent;
    if (orig) ((void (*)(id, SEL, id))orig)(self, cmd, event);
}
// CallKit 登记/拒绝
static void B5DWXReportIncoming(id self, SEL cmd, id uuid, id update,
                                id completion) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXReportIncoming);
    if (B5DWXBlocked()) {
        if (completion) {
            NSError *error = [NSError
                errorWithDomain:@"CXErrorDomainIncomingCall"
                           code:3 userInfo:nil];
            ((void (^)(NSError *))completion)(error);
        }
        return;
    }
    if (b5dWXOnCached) B5DWXRegisterOwnUUID(uuid);
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, cmd, uuid, update,
                                              completion);
}
#define B5DWX_REPORT_OUTGOING(name)                                        \
    static void name(id self, SEL cmd, id uuid, id date) {                 \
        if (b5dWXOnCached) B5DWXRegisterOwnUUID(uuid);                         \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        if (orig)                                                          \
            ((void (*)(id, SEL, id, id))orig)(self, cmd, uuid, date);      \
    }
B5DWX_REPORT_OUTGOING(B5DWXReportOutgoingConnecting)
B5DWX_REPORT_OUTGOING(B5DWXReportOutgoingConnected)
static void B5DWXRequestTransaction(id self, SEL cmd, id transaction,
                                    id completion) {
    if (b5dWXOnCached)
        B5DWXRegisterOwnActions(B5DCallObj(transaction, @"actions"));
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXRequestTransaction);
    if (orig)
        ((void (*)(id, SEL, id, id))orig)(self, cmd, transaction,
                                          completion);
}
static void B5DWXRequestActions(id self, SEL cmd, id actions,
                                id completion) {
    if (b5dWXOnCached) B5DWXRegisterOwnActions(actions);
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXRequestActions);
    if (orig)
        ((void (*)(id, SEL, id, id))orig)(self, cmd, actions, completion);
}
static void B5DWXRequestAction(id self, SEL cmd, id action,
                               id completion) {
    if (b5dWXOnCached && action) B5DWXRegisterOwnActions(@[ action ]);
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXRequestAction);
    if (orig)
        ((void (*)(id, SEL, id, id))orig)(self, cmd, action, completion);
}
// AVAudioSession 封锁
#define B5DWX_SESSION_CATEGORY2(name)                                      \
    static BOOL name(id self, SEL cmd, id category, id *error) {           \
        if (B5DWXBlocked()) return YES;                                    \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        BOOL result = orig ? ((BOOL (*)(id, SEL, id, id *))orig)(          \
                                 self, cmd, category, error) : NO;         \
        if (b5dWXOnCached) B5DWXSetPreference(self);                            \
        return result;                                                     \
    }
B5DWX_SESSION_CATEGORY2(B5DWXSetCategory)
static BOOL B5DWXSetCategoryOptions(id self, SEL cmd, id category,
                                    NSInteger options, id *error) {
    if (B5DWXBlocked()) return YES;
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetCategoryOptions);
    BOOL result = orig ? ((BOOL (*)(id, SEL, id, NSInteger, id *))orig)(
                             self, cmd, category, options, error) : NO;
    if (b5dWXOnCached) B5DWXSetPreference(self);
    return result;
}
static BOOL B5DWXSetCategoryModeOptions(id self, SEL cmd, id category,
                                        id mode, NSInteger options,
                                        id *error) {
    if (B5DWXBlocked()) return YES;
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetCategoryModeOptions);
    BOOL result = orig
        ? ((BOOL (*)(id, SEL, id, id, NSInteger, id *))orig)(
              self, cmd, category, mode, options, error) : NO;
    if (b5dWXOnCached) B5DWXSetPreference(self);
    return result;
}
static BOOL B5DWXSetCategoryRoute(id self, SEL cmd, id category,
                                  id mode, NSInteger policy,
                                  NSInteger options, id *error) {
    if (B5DWXBlocked()) return YES;
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetCategoryRoute);
    BOOL result = orig
        ? ((BOOL (*)(id, SEL, id, id, NSInteger, NSInteger, id *))orig)(
              self, cmd, category, mode, policy, options, error) : NO;
    if (b5dWXOnCached) B5DWXSetPreference(self);
    return result;
}
static BOOL B5DWXSetActive(id self, SEL cmd, BOOL active, id *error) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetActive);
    if (!active)
        return orig ? ((BOOL (*)(id, SEL, BOOL, id *))orig)(
                          self, cmd, active, error) : NO;
    if (B5DWXBlocked()) return YES;
    BOOL result = orig ? ((BOOL (*)(id, SEL, BOOL, id *))orig)(
                             self, cmd, active, error) : NO;
    if (b5dWXOnCached) B5DWXSetPreference(self);
    return result;
}
static BOOL B5DWXSetActiveOptions(id self, SEL cmd, BOOL active,
                                  NSInteger options, id *error) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetActiveOptions);
    if (!active)
        return orig ? ((BOOL (*)(id, SEL, BOOL, NSInteger, id *))orig)(
                          self, cmd, active, options, error) : NO;
    if (B5DWXBlocked()) return YES;
    BOOL result = orig
        ? ((BOOL (*)(id, SEL, BOOL, NSInteger, id *))orig)(
              self, cmd, active, options, error) : NO;
    if (b5dWXOnCached) B5DWXSetPreference(self);
    return result;
}
static BOOL B5DWXSetActiveFlags(id self, SEL cmd, BOOL active,
                                NSInteger flags, id *error) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetActiveFlags);
    if (active && B5DWXBlocked()) return YES;
    // 原版此式不设 preference。
    return orig ? ((BOOL (*)(id, SEL, BOOL, NSInteger, id *))orig)(
                      self, cmd, active, flags, error) : NO;
}
#define B5DWX_SESSION_OBJ(name)                                            \
    static BOOL name(id self, SEL cmd, id value, id *error) {              \
        if (B5DWXBlocked()) return YES;                                    \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        return orig ? ((BOOL (*)(id, SEL, id, id *))orig)(                 \
                          self, cmd, value, error) : NO;                   \
    }
B5DWX_SESSION_OBJ(B5DWXSetPreferredInput)
B5DWX_SESSION_OBJ(B5DWXSetMode)
static BOOL B5DWXOverridePort(id self, SEL cmd, NSInteger port,
                              id *error) {
    if (B5DWXBlocked()) return YES;
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXOverridePort);
    return orig ? ((BOOL (*)(id, SEL, NSInteger, id *))orig)(
                      self, cmd, port, error) : NO;
}
// 通知/观察者/电话中心
static void B5DWXPostNotification(id self, SEL cmd, id name, id object,
                                  id userInfo) {
    // 热路径(微信内高频):volatile 缓存开关,关时零锁零分配直通。
    if (b5dWXOnCached &&
        [name isEqual:@"AVAudioSessionInterruptionNotification"] &&
        [userInfo[@"AVAudioSessionInterruptionTypeKey"]
            unsignedIntegerValue] == 1 &&
        B5DWXShouldRing()) {
        return;
    }
    IMP orig = b5dWXOrigPostNotification;
    if (orig)
        ((void (*)(id, SEL, id, id, id))orig)(self, cmd, name, object,
                                              userInfo);
}
static void B5DWXSetDelegate(id self, SEL cmd, id delegate, id queue) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetDelegate);
    if (!orig) return;
    if (!b5dWXOnCached || !delegate ||
        [delegate isKindOfClass:[B5DWXMonitor class]]) {
        ((void (*)(id, SEL, id, id))orig)(self, cmd, delegate, queue);
        return;
    }
    B5DWXProxy *proxy = [[B5DWXProxy alloc] init];
    proxy.target = delegate;
    proxy.queue = queue;
    objc_setAssociatedObject(self, @selector(setDelegate:queue:), proxy,
                             OBJC_ASSOCIATION_RETAIN);
    @synchronized (b5dWXObservers) { [b5dWXObservers addObject:self]; }
    ((void (*)(id, SEL, id, id))orig)(self, cmd, proxy, queue);
}
static id B5DWXCalls(id self, SEL cmd) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXCalls);
    id calls = orig ? ((id (*)(id, SEL))orig)(self, cmd) : nil;
    if (!b5dWXOnCached || self == b5dWXOwnObserver) return calls;
    NSMutableArray *filtered = [NSMutableArray array];
    for (id call in calls ?: @[])
        if (B5DWXIsOwnCall(call) || B5DCallBool(call, @"hasConnected"))
            [filtered addObject:call];
    return filtered;
}
static void B5DWXSetCallEventHandler(id self, SEL cmd, id handler) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXSetCallEventHandler);
    if (!orig) return;
    if (!b5dWXOnCached || !handler) {
        ((void (*)(id, SEL, id))orig)(self, cmd, handler);
        return;
    }
    void (^origHandler)(id) = handler;
    void (^wrapped)(id) = ^(id call) {
        if (b5dWXOnCached &&
            [B5DCallObj(call, @"callState")
                isEqual:@"CTCallStateIncoming"])
            return;
        origHandler(call);
    };
    ((void (*)(id, SEL, id))orig)(self, cmd, wrapped);
}
static id B5DWXCurrentCalls(id self, SEL cmd) {
    IMP orig = B5DOrigFor(self, cmd, (IMP)B5DWXCurrentCalls);
    id calls = orig ? ((id (*)(id, SEL))orig)(self, cmd) : nil;
    if (!b5dWXOnCached) return calls;
    NSMutableSet *filtered = [NSMutableSet set];
    for (id call in calls ?: @[])
        if (![B5DCallObj(call, @"callState")
                isEqual:@"CTCallStateIncoming"])
            [filtered addObject:call];
    return filtered.count ? filtered : nil;
}
// C 函数钩子
typedef int32_t (*B5DWXSetActiveFn)(unsigned char);
typedef int32_t (*B5DWXSetActiveFlagsFn)(unsigned char, uint32_t);
typedef int32_t (*B5DWXSetPropertyFn)(uint32_t, uint32_t, const void *);
typedef int32_t (*B5DWXUnitStartFn)(void *);
typedef int32_t (*B5DWXQueueStartFn)(void *, const void *);
static B5DWXSetActiveFn b5dWXOrigSetActive;
static B5DWXSetActiveFlagsFn b5dWXOrigSetActiveFlags;
static B5DWXSetPropertyFn b5dWXOrigSetProperty;
static B5DWXUnitStartFn b5dWXOrigUnitStart;
static B5DWXQueueStartFn b5dWXOrigQueueStart;
static int32_t B5DWXCSetActive(unsigned char active) {
    if (active && B5DWXBlocked()) return 0;
    return b5dWXOrigSetActive ? b5dWXOrigSetActive(active) : 0;
}
static int32_t B5DWXCSetActiveFlags(unsigned char active,
                                    uint32_t flags) {
    if (active && B5DWXBlocked()) return 0;
    return b5dWXOrigSetActiveFlags
        ? b5dWXOrigSetActiveFlags(active, flags) : 0;
}
static int32_t B5DWXCSetProperty(uint32_t property, uint32_t size,
                                 const void *data) {
    if (B5DWXBlocked()) return 0;
    return b5dWXOrigSetProperty
        ? b5dWXOrigSetProperty(property, size, data) : 0;
}
static int32_t B5DWXCUnitStart(void *unit) {
    if (B5DWXBlocked()) return 0;
    return b5dWXOrigUnitStart ? b5dWXOrigUnitStart(unit) : 0;
}
static int32_t B5DWXCQueueStart(void *queue, const void *timestamp) {
    if (B5DWXBlocked()) return 0;
    return b5dWXOrigQueueStart
        ? b5dWXOrigQueueStart(queue, timestamp) : 0;
}
static void B5DWXInstallCHooks(void) {
    static BOOL done;
    if (done) return;
    typedef void (*HookFn)(void *, void *, void **);
    HookFn hook = (HookFn)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (!hook) return;
    struct { const char *name; void *replacement; void **orig; } table[] = {
        { "AudioSessionSetActive", (void *)B5DWXCSetActive,
          (void **)&b5dWXOrigSetActive },
        { "AudioSessionSetActiveWithFlags",
          (void *)B5DWXCSetActiveFlags,
          (void **)&b5dWXOrigSetActiveFlags },
        { "AudioSessionSetProperty", (void *)B5DWXCSetProperty,
          (void **)&b5dWXOrigSetProperty },
        { "AudioOutputUnitStart", (void *)B5DWXCUnitStart,
          (void **)&b5dWXOrigUnitStart },
        { "AudioQueueStart", (void *)B5DWXCQueueStart,
          (void **)&b5dWXOrigQueueStart },
    };
    BOOL allHooked = YES;
    for (int i = 0; i < 5; i++) {
        void *target = dlsym(RTLD_DEFAULT, table[i].name);
        if (target && !*table[i].orig)
            hook(target, table[i].replacement, table[i].orig);
        if (!*table[i].orig) allHooked = NO;
    }
    done = allHooked; // 未全钩上可重试,不静默放弃
}
static void B5DWXRestoreOff(void) {
    b5dWXExternalActiveCached = 0;
    B5DWXStopRingtone();
    // 摘 proxy 恢复原 delegate/queue。
    NSArray *observers;
    @synchronized (b5dWXObservers) {
        observers = b5dWXObservers.allObjects ?: @[];
    }
    for (id observer in observers) {
        id proxy = objc_getAssociatedObject(
            observer, @selector(setDelegate:queue:));
        if (![proxy isKindOfClass:[B5DWXProxy class]]) continue;
        IMP orig = B5DOrigFor(observer, @selector(setDelegate:queue:),
                              (IMP)B5DWXSetDelegate);
        if (orig)
            ((void (*)(id, SEL, id, id))orig)(
                observer, @selector(setDelegate:queue:),
                [(B5DWXProxy *)proxy target],
                [(B5DWXProxy *)proxy queue]);
        objc_setAssociatedObject(observer,
                                 @selector(setDelegate:queue:), nil,
                                 OBJC_ASSOCIATION_RETAIN);
    }
    @synchronized (b5dWXObservers) { [b5dWXObservers removeAllObjects]; }
    // 恢复 capture session 标记。
    NSArray *sessions;
    @synchronized (b5dWXCaptureSessions) {
        sessions = b5dWXCaptureSessions.allObjects ?: @[];
        [b5dWXCaptureSessions removeAllObjects];
    }
    SEL captureSel = @selector(
        setAutomaticallyConfiguresApplicationAudioSession:);
    for (id session in sessions)
        if ([session respondsToSelector:captureSel] &&
            B5DCheckMethod(object_getClass(session), captureSel,
                           "B", 'v'))
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                session, captureSel, YES);
    // 注销 KVO/notify,摘自建 observer,清集合。
    id session = B5DWXAudioSession();
    if (b5dWXKVORegistered && session && b5dWXVolumeObserver) {
        @try {
            [session removeObserver:b5dWXVolumeObserver
                         forKeyPath:@"outputVolume"];
        } @catch (id e) {
        }
    }
    b5dWXKVORegistered = NO;
    if (b5dWXNotifyRegistered) notify_cancel(b5dWXNotifyToken);
    b5dWXNotifyRegistered = NO;
    if (b5dWXOwnObserver) {
        IMP orig = B5DOrigFor(b5dWXOwnObserver,
                              @selector(setDelegate:queue:),
                              (IMP)B5DWXSetDelegate);
        if (orig)
            ((void (*)(id, SEL, id, id))orig)(
                b5dWXOwnObserver, @selector(setDelegate:queue:),
                nil, nil);
    }
    b5dWXOwnObserver = nil;
    b5dWXMonitor = nil;
    b5dWXVolumeObserver = nil;
    @synchronized (b5dWXRingingUUIDs) {
        [b5dWXRingingUUIDs removeAllObjects];
        [b5dWXConnectedUUIDs removeAllObjects];
    }
    if (b5dWXPreferenceSet && session) {
        SEL sel = @selector(
            setPrefersNoInterruptionsFromSystemAlerts:error:);
        if ([session respondsToSelector:sel] &&
            B5DCheckMethod(object_getClass(session), sel, "B^", 'B'))
            ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(
                session, sel, NO, nil);
        b5dWXPreferenceSet = NO;
    }
}
static void B5DInstallWXWeChat(void) {
    if (!B5DIsWeChat()) return;
    B5DWXEnsureState();
    b5dWXOnCached = SBXGateStateOn(kB5DWX, NO) ? 1 : 0;
    b5dWXOnCachedEarly = b5dWXOnCached;
    // 对齐原版 ctor 同步安装:旧延迟2.5s致主线程顿挫且
    // 2.5s内通话未登记ownUUID被当外部通话封锁。微信内
    // 已隔离只装静音+本批,同步装。
    // 开关关时不装任何 WX 钩子(原常驻 27 ObjC+5 C 钩含
    // sendEvent/postNotification 热路径,关着也拖微信主线程);
    // 之后开开关经 prefschanged 重装补齐。
    if (!b5dWXOnCached && !b5dWXInstalled) return;
    if (!b5dWXInstalled) {
        // 原版 dylib 直接链接这些框架;宿主弱链,dlopen 后取类。
        dlopen("/System/Library/Frameworks/AVFoundation.framework/"
               "AVFoundation", RTLD_LAZY);
        dlopen("/System/Library/Frameworks/CallKit.framework/CallKit",
               RTLD_LAZY);
        dlopen("/System/Library/Frameworks/CoreTelephony.framework/"
               "CoreTelephony", RTLD_LAZY);
        dlopen("/System/Library/Frameworks/AudioToolbox.framework/"
               "AudioToolbox", RTLD_LAZY);
        dlopen("/System/Library/Frameworks/AVFAudio.framework/"
               "AVFAudio", RTLD_LAZY); // 原版硬链接
        struct { NSString *cls, *sel; IMP imp; const char *args;
                 char ret; } table[] = {
            { @"AVAudioPlayer", @"play", (IMP)B5DWXAudioPlayerPlay,
              "", 'B' },
            { @"CXProvider",
              @"reportNewIncomingCallWithUUID:update:completion:",
              (IMP)B5DWXReportIncoming, "@@@", 'v' },
            { @"CXProvider",
              @"reportOutgoingCallWithUUID:startedConnectingAtDate:",
              (IMP)B5DWXReportOutgoingConnecting, "@@", 'v' },
            { @"CXProvider",
              @"reportOutgoingCallWithUUID:connectedAtDate:",
              (IMP)B5DWXReportOutgoingConnected, "@@", 'v' },
            { @"CXCallController", @"requestTransaction:completion:",
              (IMP)B5DWXRequestTransaction, "@@", 'v' },
            { @"CXCallController",
              @"requestTransactionWithActions:completion:",
              (IMP)B5DWXRequestActions, "@@", 'v' },
            { @"CXCallController",
              @"requestTransactionWithAction:completion:",
              (IMP)B5DWXRequestAction, "@@", 'v' },
            { @"AVAudioEngine", @"startAndReturnError:",
              (IMP)B5DWXEngineStart, "^", 'B' },
            { @"AVPlayer", @"play", (IMP)B5DWXAVPlayerPlay, "", 'v' },
            { @"AVCaptureSession", @"addInput:",
              (IMP)B5DWXCaptureAddInput, "@", 'v' },
            { @"AVCaptureSession", @"startRunning",
              (IMP)B5DWXCaptureStartRunning, "", 'v' },
            { @"UIApplication", @"sendEvent:", (IMP)B5DWXSendEvent,
              "@", 'v' },
            { @"AVAudioSession", @"setCategory:error:",
              (IMP)B5DWXSetCategory, "@^", 'B' },
            { @"AVAudioSession", @"setCategory:withOptions:error:",
              (IMP)B5DWXSetCategoryOptions, "@q^", 'B' },
            { @"AVAudioSession", @"setCategory:mode:options:error:",
              (IMP)B5DWXSetCategoryModeOptions, "@@q^", 'B' },
            { @"AVAudioSession", @"setActive:error:",
              (IMP)B5DWXSetActive, "B^", 'B' },
            { @"AVAudioSession", @"setActive:withOptions:error:",
              (IMP)B5DWXSetActiveOptions, "Bq^", 'B' },
            { @"AVAudioSession",
              @"setCategory:mode:routeSharingPolicy:options:error:",
              (IMP)B5DWXSetCategoryRoute, "@@qq^", 'B' },
            { @"AVAudioSession", @"setActive:withFlags:error:",
              (IMP)B5DWXSetActiveFlags, "Bq^", 'B' },
            { @"AVAudioSession", @"setPreferredInput:error:",
              (IMP)B5DWXSetPreferredInput, "@^", 'B' },
            { @"AVAudioSession", @"setMode:error:",
              (IMP)B5DWXSetMode, "@^", 'B' },
            { @"AVAudioSession", @"overrideOutputAudioPort:error:",
              (IMP)B5DWXOverridePort, "q^", 'B' },
            { @"NSNotificationCenter",
              @"postNotificationName:object:userInfo:",
              (IMP)B5DWXPostNotification, "@@@", 'v' },
            { @"CXCallObserver", @"setDelegate:queue:",
              (IMP)B5DWXSetDelegate, "@@", 'v' },
            { @"CXCallObserver", @"calls", (IMP)B5DWXCalls, "", '@' },
            { @"CTCallCenter", @"setCallEventHandler:",
              (IMP)B5DWXSetCallEventHandler, "@", 'v' },
            { @"CTCallCenter", @"currentCalls",
              (IMP)B5DWXCurrentCalls, "", '@' },
        };
        BOOL all = YES;
        for (NSUInteger i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
            Class cls = NSClassFromString(table[i].cls);
            if (!cls ||
                !B5DSwizzle(cls, table[i].sel, table[i].imp,
                            table[i].args, table[i].ret))
                all = NO;
        }
        B5DWXInstallCHooks();
        b5dWXInstalled = all;
        // 热钩 orig 缓存:sendEvent/postNotification 不再查字典
        Class appCls = NSClassFromString(@"UIApplication");
        id app = appCls && [appCls respondsToSelector:
                                @selector(sharedApplication)]
            ? ((id (*)(id, SEL))objc_msgSend)(
                  (id)appCls, @selector(sharedApplication))
            : nil;
        if (app)
            b5dWXOrigSendEvent = B5DOrigFor(
                app, @selector(sendEvent:), (IMP)B5DWXSendEvent);
        Class ncCls = NSClassFromString(@"NSNotificationCenter");
        if (ncCls)
            b5dWXOrigPostNotification = B5DOrigFor(
                [ncCls defaultCenter],
                @selector(postNotificationName:object:userInfo:),
                (IMP)B5DWXPostNotification);
    }
    if (!B5DWXOn()) {
        B5DWXRestoreOff();
        return;
    }
    // 原版 ctor 顺序:volume KVO -> silence notify -> 钩子 ->
    // 自建 observer。钩子已装(常驻),此处补 KVO/notify/observer。
    if (!b5dWXVolumeObserver) {
        b5dWXVolumeObserver = [[B5DWXVolume alloc] init];
        id session = B5DWXAudioSession();
        if (session) {
            [session addObserver:b5dWXVolumeObserver
                      forKeyPath:@"outputVolume"
                         options:NSKeyValueObservingOptionNew
                         context:nil];
            b5dWXKVORegistered = YES;
        }
    }
    if (!b5dWXNotifyRegistered) {
        b5dWXNotifyRegistered = YES;
        notify_register_dispatch(
            "com.example.wxnointerrupt.silence", &b5dWXNotifyToken,
            dispatch_get_main_queue(), ^(int token) {
                if (B5DWXOn()) B5DWXStopRingtone();
            });
    }
    if (!b5dWXOwnObserver) {
        Class observerClass = NSClassFromString(@"CXCallObserver");
        if (observerClass) {
            b5dWXOwnObserver = [[observerClass alloc] init];
            b5dWXMonitor = [[B5DWXMonitor alloc] init];
            SEL sel = @selector(setDelegate:queue:);
            if ([b5dWXOwnObserver respondsToSelector:sel])
                ((void (*)(id, SEL, id, id))objc_msgSend)(
                    b5dWXOwnObserver, sel, b5dWXMonitor, dispatch_get_main_queue());
        }
        B5DWXRefreshExternalActive();
    }
}
// SpringBoard 侧:先发静音通知再 orig,不吞按键。
#define B5DWX_SB_HOOK(name)                                                \
    static void name(id self, SEL cmd, void *arg) {                        \
        if (B5DWXOn())                                                     \
            notify_post("com.example.wxnointerrupt.silence");              \
        IMP orig = B5DOrigFor(self, cmd, (IMP)name);                       \
        if (orig) ((void (*)(id, SEL, void *))orig)(self, cmd, arg);       \
    }
B5DWX_SB_HOOK(B5DWXVolumeIncrease)
B5DWX_SB_HOOK(B5DWXVolumeDecrease)
B5DWX_SB_HOOK(B5DWXLockSinglePress)
B5DWX_SB_HOOK(B5DWXLockButtonDown)
static void B5DInstallWXSpringBoard(void) {
    if (!B5DIsSpringBoard() || b5dWXSBInstalled) return;
    BOOL ok = YES;
    Class volume = NSClassFromString(@"SBVolumeHardwareButtonActions");
    Class lock = NSClassFromString(@"SBLockHardwareButton");
    if (!volume || !lock) return;
    ok = B5DSwizzle(volume, @"volumeIncreasePressDownWithModifiers:",
                    (IMP)B5DWXVolumeIncrease, "*", 'v') && ok;
    ok = B5DSwizzle(volume, @"volumeDecreasePressDownWithModifiers:",
                    (IMP)B5DWXVolumeDecrease, "*", 'v') && ok;
    ok = B5DSwizzle(lock, @"singlePress:", (IMP)B5DWXLockSinglePress,
                    "*", 'v') && ok;
    ok = B5DSwizzle(lock, @"buttonDown:", (IMP)B5DWXLockButtonDown,
                    "*", 'v') && ok;
    b5dWXSBInstalled = ok;
}

#pragma mark - 安装入口

void MMInstallBatch5D(void) {
    if (SBXIsBlockedFamily()) return;
    if (SBXIsWeChatFamily()) {
        B5DInstallWXWeChat(); // 微信只装 WX(开才装),appex 内 return
        return;
    }
#if defined(SBX_ROLE_MAIN)
    B5DInstallGradient();
    B5DInstallWXSpringBoard();
#elif defined(SBX_ROLE_PREFS) || defined(SBX_ROLE_SYSAPPS) || defined(SBX_ROLE_STORE)
    B5DInstallGradient();
    B5DInstallStayPutCore();
    B5DInstallStayPutUI();
#endif
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSNumber *delay in @[ @0.5, @2, @5 ])
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallBatch5D(); });
    });
}
