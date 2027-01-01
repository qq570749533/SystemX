// 系统军刀并入更多之二:老电视关屏动画(tvLockEnabled,SpringBoard)/
// 相机增强(psCameraEnabled,含点按选视频配置,com.apple.camera)/
// 录像翻转续录合成(resumeRecEnabled,com.apple.camera)。
// 干净自写,机制照逆向规格。iOS 16.5 arm64e ARC -undefined dynamic_lookup。
// 私有类一律 objc_getClass 动态查找,禁止直接引用私有类符号;
// AVFoundation/Photos 类同样 objc_getClass(框架 dlopen,弱链由 build.sh 处理),
// 枚举/常量用等值字面量,避免引入框架符号。CMTime 结构体用 CoreMedia
// 头文件与 API,链接由主 agent 在 build.sh 处理(需链 CoreMedia)。
// 签名标量/BOOL/float/double/结构体一律准确写,误写 id 会崩(ARC retain)。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <fishhook/fishhook.h>
#import <math.h>
#import <notify.h>
#import <string.h>
#import <unistd.h>
#if __has_feature(ptrauth_calls)
#import <ptrauth.h>
#endif
#import "MergedMore.h"

// 约定接口(MergedMore.h,另一 agent 维护):
//   BOOL MMOn(NSString *key);            // 默认开
//   BOOL MMOnDefaultOff(NSString *key);  // 默认关
//   void MMGateInit(void);
//   BOOL MMSwizzle(Class, SEL, IMP, IMP *);
//   BOOL MMAddMethod(Class, SEL, IMP, const char *);
//   NSString *MMBundleID(void);
// 本文件导出:void MMInstallMore2(void)(幂等,ctor 调用 + gate 变化回调)。

#pragma mark - 通用小工具

static id MM2Ivar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    return iv ? object_getIvar(obj, iv) : nil;
}
static void MM2Dlopen(const char *path) {
    if (path) dlopen(path, RTLD_LAZY);
}
static id MM2CallId(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL MM2CallBool(id obj, SEL sel, BOOL *found) {
    if (found) *found = NO;
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    if (found) *found = YES;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}
// KVC 安全读:逐个 key 试,异常吞掉;取不到返回 nil。
// 注意:KVC 对 BOOL/NSInteger 返回值自动装箱 NSNumber。
static id MM2KVC(id obj, NSArray<NSString *> *keys) {
    if (!obj) return nil;
    for (NSString *key in keys) {
        @try {
            id v = [obj valueForKey:key];
            if (v) return v;
        } @catch (__unused NSException *e) {}
    }
    return nil;
}
// KVC 安全写:任一 key 成功即返回 YES。
static BOOL MM2KVCSet(id obj, NSArray<NSString *> *keys, id value) {
    if (!obj) return NO;
    for (NSString *key in keys) {
        @try {
            [obj setValue:value forKey:key];
            return YES;
        } @catch (__unused NSException *e) {}
    }
    return NO;
}
// 数值型 KVC 探针:found 报告是否取到(区分「值为 0」与「取不到」)。
static NSInteger MM2KVCInt(id obj, NSArray<NSString *> *keys, BOOL *found) {
    if (found) *found = NO;
    id v = MM2KVC(obj, keys);
    if ([v isKindOfClass:[NSNumber class]]) {
        if (found) *found = YES;
        return [v integerValue];
    }
    return 0;
}
static BOOL MM2KVCBool(id obj, NSArray<NSString *> *keys, BOOL *found) {
    if (found) *found = NO;
    id v = MM2KVC(obj, keys);
    if ([v isKindOfClass:[NSNumber class]]) {
        if (found) *found = YES;
        return [v boolValue];
    }
    return NO;
}
static UIView *MM2KVCView(id obj, NSArray<NSString *> *keys) {
    id v = MM2KVC(obj, keys);
    return [v isKindOfClass:[UIView class]] ? (UIView *)v : nil;
}

#pragma mark - 探针版(临时诊断,定位后删除)
// 三项真机无效(全屏录像/快门声/微信静音)多轮猜测未果,探针把
// 进程内真实状态打到屏幕左上+日志文件,用户截图即可定位:
// mode/开关门控/取景器类与容器帧/预览帧/gravity/音频ID/拍照路径。
// 旧探针浮层挂 VC view(被取景器盖住/VC 未存就不上屏),日志直写
// /var/mobile 被相机/微信沙盒拒,tmp 又在容器内取不到,故无浮层无
// 日志。现浮层改独立高层级 UIWindow 进进程即显示;日志经 Darwin
// notify state 分片中继(每片 6 字节+序号+末片标志)到 SpringBoard
// 落盘 /var/mobile/SystemBoxProbe.log,相机/微信状态都能取回。
static void MM2ProbeWriteFile(NSString *full) {
    @try {
        NSString *path = @"/var/mobile/SystemBoxProbe.log";
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [[NSFileManager defaultManager] createFileAtPath:path
                contents:nil attributes:nil];
            fh = [NSFileHandle fileHandleForWritingAtPath:path];
        }
        if (fh) {
            if ([fh seekToEndOfFile] > 262144) [fh truncateFileAtOffset:0];
            [fh writeData:[full dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        }
    } @catch (__unused NSException *e) {}
}
static BOOL MM2ProbeIsSpringBoard(void) {
    static int cached = -1;
    if (cached < 0)
        cached = [[NSBundle mainBundle].bundleIdentifier
            isEqualToString:@"com.apple.springboard"] ? 1 : 0;
    return cached == 1;
}
static void MM2ProbeRelaySend(NSString *full) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    NSData *data = [full dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length > 360) data = [data subdataWithRange:NSMakeRange(0, 360)];
    uint8_t pidByte = (uint8_t)(getpid() & 0xFF);
    const uint8_t *bytes = data.bytes;
    [lock lock];
    int token = 0;
    if (notify_register_check("com.systembox.probelog", &token) ==
        NOTIFY_STATUS_OK) {
        static uint8_t seq;
        NSUInteger off = 0;
        do {
            // CI168:每片 5 字节+pid 字节,接收端按进程分缓冲。
            // 旧版多进程(相机/微信/SpringBoard/Spotlight)分片在
            // 单缓冲交错,overcapture/default169 行整行丢失/串行,
            // 日志证明不了强制执行没执行。
            NSUInteger chunk = MIN((NSUInteger)5, data.length - off);
            BOOL last = (off + chunk >= data.length);
            uint64_t state = ((uint64_t)(seq++) << 56) |
                ((uint64_t)(chunk | (last ? 0x80 : 0)) << 48) |
                ((uint64_t)pidByte << 40);
            for (NSUInteger i = 0; i < chunk; i++)
                state |= (uint64_t)bytes[off + i] << (32 - 8 * i);
            notify_set_state(token, state);
            notify_post("com.systembox.probelog");
            off += chunk;
            if (!last) usleep(3000); // 防 notify 合并丢片
        } while (off < data.length);
    }
    [lock unlock];
}
static void MM2ProbeInstallRelayReceiver(void) {
    if (!MM2ProbeIsSpringBoard()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static int token;
        static NSMutableDictionary<NSNumber *, NSMutableData *> *buffers;
        buffers = [NSMutableDictionary dictionary];
        dispatch_queue_t queue = dispatch_queue_create(
            "com.systembox.probelog", DISPATCH_QUEUE_SERIAL);
        notify_register_dispatch("com.systembox.probelog", &token, queue,
            ^(int t) {
                uint64_t state = 0;
                if (notify_get_state(t, &state) != NOTIFY_STATUS_OK) return;
                NSUInteger chunk = (NSUInteger)((state >> 48) & 0x7F);
                BOOL last = (state >> 55) & 1;
                NSNumber *pidKey = @((uint8_t)(state >> 40));
                NSMutableData *buffer = buffers[pidKey];
                if (!buffer) {
                    buffer = [NSMutableData data];
                    buffers[pidKey] = buffer;
                }
                if (chunk > 5) { [buffer setLength:0]; return; }
                for (NSUInteger i = 0; i < chunk; i++) {
                    uint8_t b = (uint8_t)(state >> (32 - 8 * i));
                    [buffer appendBytes:&b length:1];
                }
                if (last) {
                    NSString *text = [[NSString alloc] initWithData:buffer
                        encoding:NSUTF8StringEncoding];
                    if (text) MM2ProbeWriteFile(text);
                    [buffer setLength:0];
                } else if (buffer.length > 4096) {
                    [buffer setLength:0];
                }
            });
    });
}
static void MM2ProbeLog(NSString *line) {
    // 同文案 1s 内去重:aspect/layout 热路径不刷屏、不拖慢相机。
    static NSString *lastLine;
    static NSTimeInterval lastTime;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if ([line isEqualToString:lastLine] && now - lastTime < 1.0) return;
    lastLine = [line copy];
    lastTime = now;
    NSString *full = [NSString stringWithFormat:@"[SBXProbe] %@\n", line];
    NSLog(@"%@", full);
    if (MM2ProbeIsSpringBoard()) MM2ProbeWriteFile(full);
    else {
        // 中继分片带 usleep,同步跑会阻塞调用线程(音频钩/捕获队列
        // 嫌疑);改后台串行队列,调用方立即返回。
        static dispatch_queue_t probeQueue;
        static dispatch_once_t probeOnce;
        dispatch_once(&probeOnce, ^{
            probeQueue = dispatch_queue_create(
                "com.systembox.probesend", DISPATCH_QUEUE_SERIAL);
        });
        dispatch_async(probeQueue, ^{ MM2ProbeRelaySend(full); });
    }
}
static UIWindow *mm2ProbeWindow;
static UILabel *mm2ProbeLabel;
static void MM2ProbeEnsureWindow(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MM2ProbeEnsureWindow();
        });
        return;
    }
    @try {
        UIWindowScene *scene = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if (![s isKindOfClass:[UIWindowScene class]]) continue;
            if (s.activationState == UISceneActivationStateForegroundActive) {
                scene = (UIWindowScene *)s;
                break;
            }
            if (!scene) scene = (UIWindowScene *)s;
        }
        if (!scene) return; // install 重试/进相机时再建
        if (!mm2ProbeWindow) {
            mm2ProbeWindow = [[UIWindow alloc] initWithWindowScene:scene];
            mm2ProbeWindow.frame = [UIScreen mainScreen].bounds;
            mm2ProbeWindow.windowLevel = UIWindowLevelAlert + 1;
            mm2ProbeWindow.backgroundColor = [UIColor clearColor];
            mm2ProbeWindow.userInteractionEnabled = NO;
            UIViewController *root = [[UIViewController alloc] init];
            root.view.backgroundColor = [UIColor clearColor];
            root.view.userInteractionEnabled = NO;
            mm2ProbeWindow.rootViewController = root;
            CGFloat w = CGRectGetWidth([UIScreen mainScreen].bounds);
            mm2ProbeLabel = [[UILabel alloc] initWithFrame:CGRectMake(
                6, 52, MAX(w - 12, 200), 345)];
            mm2ProbeLabel.numberOfLines = 0;
            mm2ProbeLabel.font = [UIFont monospacedSystemFontOfSize:11
                weight:UIFontWeightRegular];
            mm2ProbeLabel.textColor = [UIColor whiteColor];
            mm2ProbeLabel.backgroundColor = [[UIColor blackColor]
                colorWithAlphaComponent:0.65];
            mm2ProbeLabel.userInteractionEnabled = NO;
            [root.view addSubview:mm2ProbeLabel];
        } else if (mm2ProbeWindow.windowScene != scene) {
            mm2ProbeWindow.windowScene = scene;
        }
        mm2ProbeWindow.hidden = NO;
    } @catch (__unused NSException *e) {}
}
static void MM2ProbeShow(UIView *host, NSString *text) {
    (void)host; // 不再挂 VC view,独立窗口恒在最上层
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MM2ProbeShow(nil, text);
        });
        return;
    }
    MM2ProbeEnsureWindow();
    @try { mm2ProbeLabel.text = text; } @catch (__unused NSException *e) {}
}

#pragma mark - 1. 老电视关屏动画(tvLockEnabled,SpringBoard)

// 硬编码子选项实际值(原包固化配置):低电量禁用=开、横屏=开、平滑=开、
// 发光=开、线宽 4、点 3、anim1=0.15 pause1=0.05 anim2=0.15 anim3=0.4
// total=0.75。orig 在 total-0.25=0.5s 后调用,动画尾段盖在锁屏之上收尾。
static const NSTimeInterval kTVAnim1 = 0.15;
static const NSTimeInterval kTVPause1 = 0.05;
static const NSTimeInterval kTVAnim2 = 0.15;
static const NSTimeInterval kTVAnim3 = 0.4;
static const NSTimeInterval kTVTotal = 0.75;
static const CGFloat kTVLineWidth = 4.0;
static const CGFloat kTVDotSize = 3.0;

static IMP tvOrigPerformSleep;   // SBSleepWakeHardwareButtonInteraction -_performSleep
static IMP tvOrigIdleExpire;     // SBIdleTimerPolicyAggregator -idleTimerDidExpire:
static UIWindow *tvWindow;
static UIView *tvContainer;
static UIImageView *tvImageView;
static UIView *tvGlowView;
static BOOL tvAnimating;

static UIImage *MM2TVScreenshot(void) {
    // 私有函数 dlsym 取,不直接引用符号。
    static UIImage *(*fn)(void);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (UIImage *(*)(void))dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
    });
    if (!fn) return nil;
    @try { return fn(); } @catch (__unused NSException *e) { return nil; }
}

// 取当前前台 UIWindowScene(仿录屏悬浮球已验证做法,兜底 keyWindow)。
// 原包在 applicationDidFinishLaunching 时显式 setWindowScene:
// keyWindow.windowScene;无 scene 的窗口在 iOS 16 SpringBoard 不上屏,
// 是老电视动画完全不显示的根因。
static UIWindowScene *MM2TVScene(void) {
    UIWindowScene *fallback = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive)
            return (UIWindowScene *)s;
        if (!fallback) fallback = (UIWindowScene *)s;
    }
    if (!fallback) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        fallback = [UIApplication sharedApplication].keyWindow.windowScene;
#pragma clang diagnostic pop
    }
    return fallback;
}

// 建窗并绑 scene;已建但 scene 失效/变化时重新赋值,不缓存无 scene 窗口。
static void MM2TVEnsureWindow(void) {
    UIWindowScene *scene = MM2TVScene();
    if (tvWindow) {
        if (scene && tvWindow.windowScene != scene)
            tvWindow.windowScene = scene;
        return;
    }
    CGRect bounds = [UIScreen mainScreen].bounds;
    tvWindow = scene ? [[UIWindow alloc] initWithWindowScene:scene]
                     : [[UIWindow alloc] initWithFrame:bounds];
    tvWindow.frame = bounds;
    tvWindow.windowLevel = UIWindowLevelAlert + 2;
    tvWindow.backgroundColor = [UIColor blackColor];
    tvWindow.userInteractionEnabled = NO;
    tvWindow.hidden = YES;
    SEL secureSel = NSSelectorFromString(@"_setSecure:");
    if ([tvWindow respondsToSelector:secureSel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(tvWindow, secureSel, YES);

    tvContainer = [[UIView alloc] initWithFrame:bounds];
    tvContainer.backgroundColor = [UIColor blackColor];
    tvContainer.clipsToBounds = YES;
    [tvWindow addSubview:tvContainer];

    tvImageView = [[UIImageView alloc] initWithFrame:bounds];
    tvImageView.contentMode = UIViewContentModeScaleAspectFill;
    tvImageView.backgroundColor = [UIColor blackColor];
    [tvContainer addSubview:tvImageView];

    // 发光层:中央白色横线,alpha 与截图压扁同步。
    tvGlowView = [[UIView alloc] initWithFrame:CGRectMake(
        0, (bounds.size.height - kTVLineWidth) / 2.0,
        bounds.size.width, kTVLineWidth)];
    tvGlowView.backgroundColor = [UIColor whiteColor];
    tvGlowView.alpha = 0;
    tvGlowView.layer.shadowColor = [UIColor whiteColor].CGColor;
    tvGlowView.layer.shadowRadius = 12.0;
    tvGlowView.layer.shadowOpacity = 1.0;
    tvGlowView.layer.shadowOffset = CGSizeZero;
    [tvContainer addSubview:tvGlowView];
}

static void MM2TVReset(void) {
    tvAnimating = NO;
    tvWindow.hidden = YES;
    tvContainer.transform = CGAffineTransformIdentity;
    tvImageView.transform = CGAffineTransformIdentity;
    tvImageView.alpha = 1.0;
    tvImageView.image = nil;
    tvGlowView.transform = CGAffineTransformIdentity;
    tvGlowView.alpha = 0;
}

// 播动画并在 0.5s 后调 orig。防重入:动画进行中再来锁屏请求直接 orig,
// 不排队(避免锁屏被动画反复推迟)。
static void MM2TVPlay(id self, SEL _cmd, id arg, BOOL hasArg, BOOL playSound,
                      IMP orig) {
    __block BOOL origCalled = NO;
    void (^callOrig)(void) = ^{
        if (origCalled || !orig) return; // 动画中再来锁屏请求不重复 sleep
        origCalled = YES;
        if (hasArg) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
        else ((void (*)(id, SEL))orig)(self, _cmd);
    };
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MM2TVPlay(self, _cmd, arg, hasArg, playSound, orig);
        });
        return;
    }
    if (tvAnimating) { callOrig(); return; } // 动画中再锁屏直接 orig,不吞请求
    // 截不到图也播(原包 setImage:nil 仍播黑底白线),不整段放弃。
    UIImage *shot = MM2TVScreenshot();

    MM2TVEnsureWindow();
    CGRect bounds = [UIScreen mainScreen].bounds;
    tvWindow.frame = bounds;

    // 横屏(子选项开):旋转容器使横线沿长边。近似实现:_UICreateScreenUIImage
    // 返回图的朝向未真机确认,旋转方向/尺寸互换可能需按真机微调。
    UIInterfaceOrientation orient = UIInterfaceOrientationPortrait;
    UIWindowScene *scene = tvWindow.windowScene ?: MM2TVScene();
    if (scene) orient = scene.interfaceOrientation;
    BOOL landscape = UIInterfaceOrientationIsLandscape(orient);
    if (landscape) {
        tvContainer.bounds = CGRectMake(0, 0, bounds.size.height, bounds.size.width);
        tvContainer.center = CGPointMake(bounds.size.width / 2.0,
                                         bounds.size.height / 2.0);
        CGFloat angle = (orient == UIInterfaceOrientationLandscapeLeft)
            ? -M_PI_2 : M_PI_2;
        tvContainer.transform = CGAffineTransformMakeRotation(angle);
    } else {
        tvContainer.bounds = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
        tvContainer.center = CGPointMake(bounds.size.width / 2.0,
                                         bounds.size.height / 2.0);
        tvContainer.transform = CGAffineTransformIdentity;
    }
    CGRect cBounds = tvContainer.bounds;
    tvImageView.frame = cBounds;
    tvImageView.transform = CGAffineTransformIdentity;
    tvImageView.alpha = 1.0;
    tvImageView.image = shot;
    tvGlowView.frame = CGRectMake(0, (cBounds.size.height - kTVLineWidth) / 2.0,
                                  cBounds.size.width, kTVLineWidth);
    tvGlowView.transform = CGAffineTransformIdentity;
    tvGlowView.alpha = 0;

    tvAnimating = YES;
    tvWindow.hidden = NO;

    if (playSound) {
        // _performSleep 路径调 _playLockSound(在 self 上探针,取不到跳过)。
        SEL soundSel = NSSelectorFromString(@"_playLockSound");
        if ([self respondsToSelector:soundSel]) {
            @try { ((void (*)(id, SEL))objc_msgSend)(self, soundSel); }
            @catch (__unused NSException *e) {}
        }
    }

    // orig 延迟 total-0.25 = 0.5s:屏幕先压成线再真正锁,尾段盖锁屏收尾。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)((kTVTotal - 0.25) * NSEC_PER_SEC)),
        dispatch_get_main_queue(), callOrig);

    // 平滑=开: easeInOut;多段:截图 scaleY 压成横线(高约线宽)→
    // scaleX 压成点(宽约点大小)→ 发光/截图淡出。白色 overlay alpha 同步。
    UIViewAnimationOptions opts = UIViewAnimationOptionCurveEaseInOut;
    CGFloat sy = kTVLineWidth / MAX(cBounds.size.height, 1.0);
    CGFloat sx = kTVDotSize / MAX(cBounds.size.width, 1.0);
    [UIView animateWithDuration:kTVAnim1 delay:0 options:opts animations:^{
        tvImageView.transform = CGAffineTransformMakeScale(1.0, sy);
        tvGlowView.alpha = 1.0;
    } completion:^(__unused BOOL finished1) {
        [UIView animateWithDuration:kTVAnim2 delay:kTVPause1 options:opts
            animations:^{
                tvImageView.transform = CGAffineTransformMakeScale(sx, sy);
                tvGlowView.transform = CGAffineTransformMakeScale(sx, 1.0);
            } completion:^(__unused BOOL finished2) {
                [UIView animateWithDuration:kTVAnim3 delay:0 options:opts
                    animations:^{
                        tvGlowView.alpha = 0;
                        tvImageView.alpha = 0;
                    } completion:^(__unused BOOL finished3) {
                        MM2TVReset();
                    }];
            }];
    }];
}

static BOOL MM2TVShouldPlay(void) {
    if (!MMOn(@"tvLockEnabled")) return NO;
    // 低电量禁用=开:低电量模式直接 orig。
    if ([NSProcessInfo processInfo].isLowPowerModeEnabled) return NO;
    return YES;
}

static void MM2TVPerformSleep(id self, SEL _cmd) {
    if (!MM2TVShouldPlay()) {
        if (tvOrigPerformSleep)
            ((void (*)(id, SEL))tvOrigPerformSleep)(self, _cmd);
        return;
    }
    MM2TVPlay(self, _cmd, nil, NO, YES, tvOrigPerformSleep);
}
static void MM2TVIdleExpire(id self, SEL _cmd, id arg) {
    if (!MM2TVShouldPlay()) {
        if (tvOrigIdleExpire)
            ((void (*)(id, SEL, id))tvOrigIdleExpire)(self, _cmd, arg);
        return;
    }
    MM2TVPlay(self, _cmd, arg, YES, NO, tvOrigIdleExpire);
}

static BOOL mm2TVInstalled;
static void MM2InstallTVLock(void) {
    if (mm2TVInstalled) return;
    Class sleepCls = objc_getClass("SBSleepWakeHardwareButtonInteraction");
    Class idleCls = objc_getClass("SBIdleTimerPolicyAggregator");
    if (!sleepCls && !idleCls) return; // 类还没加载,等 gate 回调/重试再装
    // 两处 swizzle 都成功才置位;缺一/失败靠重试补(MMSwizzle 幂等)。
    BOOL sleepOK = sleepCls && MMSwizzle(
        sleepCls, NSSelectorFromString(@"_performSleep"),
        (IMP)MM2TVPerformSleep, &tvOrigPerformSleep);
    BOOL idleOK = idleCls && MMSwizzle(
        idleCls, NSSelectorFromString(@"idleTimerDidExpire:"),
        (IMP)MM2TVIdleExpire, &tvOrigIdleExpire);
    if (sleepOK && idleOK) {
        mm2TVInstalled = YES;
        // 预建窗口并绑 scene(贴近原包启动时预建),首帧不赶工;
        // scene 未就绪时 Ensure 内留无 scene 窗口,Play 前会重绑。
        dispatch_async(dispatch_get_main_queue(), ^{
            MM2TVEnsureWindow();
        });
    }
}

#pragma mark - 2. 相机增强(psCameraEnabled,com.apple.camera)

// 子功能全开(原 postinst 固化):全屏、双击切镜头、禁用快门声、录制暂停
// 按钮、录制快速手电、录制计时毫秒 mode3。模式筛选惰性不做(原包该项
// 本就无实际效果,此处不实现)。全部 hook 内判 psCameraEnabled,关走 orig。

static IMP camOrigSetViewportFrame; // CAMPreviewView -setViewportFrame:(CGRect)
static IMP camOrigSetOverlayFrame;  // CAMPreviewView -setOverlayFrame:(CGRect)
static IMP camOrigReticleInsets;    // CAMViewfinderReticleView -setViewportTopInset:bottomInset:animated:
static IMP camOrigReticleLayout;    // CAMViewfinderReticleView -layoutSubviews
static IMP camOrigReticleMaterial;  // CAMViewfinderReticleView -_updateMaterialOpacityWithDuration:
static IMP camOrigReticleSetMaterial;// CAMViewfinderReticleView -setMaterial:withDuration:
static IMP camOrigSetVideoPreviewLayer; // CAMVideoPreviewView -setVideoPreviewLayer:(id)
static IMP camOrigSetPreviewAspectMode; // CAMVideoPreviewView -setPreviewViewAspectMode:(NSInteger)
static IMP camOrigUpdateAspectSublayers;// CAMVideoPreviewView -_updateAspectModeForSublayers
static IMP camOrigVideoPreviewLayout;   // CAMVideoPreviewView -layoutSubviews
static IMP camOrigShowControlsCfg;  // -_showControlsForGraphConfiguration:animated:
static IMP camOrigShowControlsMode; // -_showControlsForMode:device:animated:
static IMP camOrigHideControlsCfg;  // -_hideControlsForGraphConfiguration:animated:
static IMP camOrigHideControlsMode; // -_hideControlsForMode:device:animated:
static IMP camOrigDynLayout;        // CAMDynamicShutterControl -layoutSubviews
static IMP camOrigViewDidAppear;    // -viewDidAppear:(BOOL)
static IMP camOrigViewWillAppear;   // -viewWillAppear:(BOOL)
static IMP camOrigChangeMode;       // -changeToMode:device:animated:
static IMP camOrigShutterSound;     // AVCapturePhotoSettings -shutterSound -> BOOL(假设)
static IMP camOrigElapsedUpdate;    // CAMElapsedTimeView -_updateText
static IMP camOrigElapsedStart;     // CAMElapsedTimeView -startTimer
static IMP camOrigElapsedStop;      // CAMElapsedTimeView -stopTimer(兜底停自建 timer)
static IMP camOrigStartCapturing;   // -_startCapturingVideoWithRequest:(id)
static IMP camOrigShouldShowInd;    // -(BOOL)_shouldShowIndicatorOfType:(NSInteger)forGraphConfiguration:(id)
static IMP camOrigShouldHideFlash;  // -(BOOL)_shouldHideFlashButtonForGraphConfiguration:(id)
static IMP camOrigUpdateTopBar;     // -_updateTopBarStyleForGraphConfiguration:(id)capturing:(BOOL)animated:(BOOL)
static IMP camOrigHandleFlashInd;   // -_handleFlashIndicator
static IMP camOrigUpdateTorch;      // -_updateTorchModeOnControllerForMode:(NSInteger)
static IMP camOrigUserFlashMode;    // -_handleUserChangedToFlashMode:(NSInteger)
static IMP camOrigIsCapturing;      // CUCaptureController -(BOOL)isCapturingVideo
static IMP camOrigCreateControls;   // -_createVideoControlsIfNecessary
static IMP camOrigUpdateVisibility; // -updateControlVisibilityAnimated:(BOOL)
static IMP camOrigInteractiveFmt;   // CAMCaptureCapabilities -(BOOL)interactiveVideoFormatControlAlwaysEnabled
static IMP camOrigBottomBarLayout;  // CAMBottomBar -layoutSubviews
static IMP camOrigHideFramerateCfg; // -_shouldHideFramerateIndicatorForGraphConfiguration:
static IMP camOrigHideFramerateMode;// -_shouldHideFramerateIndicatorForMode:device:
static IMP camOrigCreateFramerate;  // -_createFramerateIndicatorViewIfNecessary
static IMP camOrigCreateStatusInd;  // -_createVideoConfigurationStatusIndicatorIfNecessary
static IMP camOrigDidTapFramerate;  // -videoConfigurationStatusIndicatorDidTapFramerate:
static IMP camOrigDidTapResolution; // -videoConfigurationStatusIndicatorDidTapResolution:
static IMP camOrigFramesPerSecond;  // CAMFramerateIndicatorView -_framesPerSecond
static IMP camOrigFramerateSetStyle;// CAMFramerateIndicatorView -setStyle:

static BOOL MM2CamOn(void) { return MMOn(@"psCameraEnabled"); }
static BOOL MM2FullscreenPhotoOn(void) {
    return MMOn(@"cameraFullscreenPhotoEnabled");
}
static BOOL MM2FullscreenVideoOn(void) {
    return MMOn(@"cameraFullscreenVideoEnabled");
}
static BOOL MM2FullscreenAnyOn(void) {
    return MM2FullscreenPhotoOn() || MM2FullscreenVideoOn();
}
static BOOL MM2DoubleTapOn(void) { return MMOn(@"cameraDoubleTapEnabled"); }
static BOOL MM2PauseOn(void) { return MMOn(@"cameraPauseEnabled"); }
static BOOL MM2TorchOn(void) { return MMOn(@"cameraTorchEnabled"); }
static BOOL MM2ElapsedOn(void) { return MMOn(@"cameraElapsedEnabled"); }
static BOOL MM2ShutterMuteOn(void) { return MMOn(@"cameraShutterMuteEnabled"); }
static BOOL MM2WeChatMuteOn(void) { return MMOn(@"cameraWeChatMuteEnabled"); }
static BOOL MM2FSPhotoOutputOn(void) { return MMOn(@"cameraFullscreenPhotoOutputEnabled"); }
static BOOL MM2Keep169PhotoOn(void) { return MMOn(@"cameraKeep169PhotoEnabled"); }
static BOOL MM2Default169On(void) { return MMOn(@"cameraDefaultAspect169Enabled"); }
// 数值键(控件偏移/默认模式)通道:相机沙盒读不到 jbroot 偏好文件,
// CFPreferences 跨域读也被拒,MMNumber 在相机进程恒 0(控件偏移无效
// 根因)。设置页/SpringBoard 把值编码进 notify state 发布
// (state=value+151,0=未发布),此处优先读 state,兜底 MMNumber。
static double MM2NumberValue(NSString *key) {
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    if (!tokens) tokens = [NSMutableDictionary dictionary];
    int token = tokens[key] ? tokens[key].intValue : -1;
    if (token == -1) {
        NSString *name = [@"com.systembox.offset." stringByAppendingString:key];
        if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
            token = -1;
        if (token != -1) tokens[key] = @(token);
    }
    uint64_t state = 0;
    if (token != -1 &&
        notify_get_state(token, &state) == NOTIFY_STATUS_OK && state > 0)
        return (double)state - 151.0;
    return MMNumber(key);
}
// camerafullscreen 原版弱引用 + mode 谓词:mode0照片/1视频才全屏,
// 其他 mode(慢动作/全景等)不全屏。VC 未存/不响应时放行(防钩子
// 在 didLoad 前命中被误杀,原版此处返回 NO)。
static __weak id mm2WeakVC, mm2WeakView, mm2WeakPreviewVC;
static NSInteger mm2LastCaptureMode = -1;
static NSInteger MM2CurrentCaptureMode(void) {
    // camerafullscreen 原版现查 currentCaptureMode,不用缓存:
    // mm2LastCaptureMode 只留探针显示。缓存一旦记错(直达视频/
    // 默认模式/graph 重建)全屏判定整段按错 mode 走、录像恒黑边。
    id vc = mm2WeakVC;
    for (NSString *name in @[@"currentCaptureMode", @"_currentMode",
                             @"configuredCaptureMode"]) {
        SEL sel = NSSelectorFromString(name);
        if (vc && [vc respondsToSelector:sel]) {
            NSInteger mode =
                ((NSInteger (*)(id, SEL))objc_msgSend)(vc, sel);
            if (mode >= 0 && mode <= 10) return mode;
        }
    }
    return -1;
}
static void MM2SyncCaptureMode(void) {
    id vc = mm2WeakVC;
    for (NSString *name in @[@"currentCaptureMode", @"_currentMode",
                             @"configuredCaptureMode"]) {
        SEL sel = NSSelectorFromString(name);
        if (vc && [vc respondsToSelector:sel]) {
            NSInteger mode =
                ((NSInteger (*)(id, SEL))objc_msgSend)(vc, sel);
            if (mode >= 0 && mode <= 10) {
                mm2LastCaptureMode = mode;
                return;
            }
        }
    }
}
static IMP MM2PrimaryOrig(id self, NSString *key);
static char mm2KeyOrigPrimaryAspect; // 定义在 OverCapture 段,探针回读用
static char mm2KeyAppliedPrimaryAspect; // CI172 实际下发 primary aspect 回读
static void MM2ApplyAspectFillRecursively(id obj);
static BOOL MM2ShouldFullscreen(void) {
    // camerafullscreen 原版谓词:现查 mode,0 照片开关/1 录像开关,
    // 其他 mode 与取不到都 NO(探针显示 mode 值供核对)。
    NSInteger mode = MM2CurrentCaptureMode();
    if (mode == 0) return MM2FullscreenPhotoOn();
    if (mode == 1) return MM2FullscreenVideoOn();
    return NO;
}

static NSString *MM2ProbeRect(CGRect r) {
    return [NSString stringWithFormat:@"%.0f,%.0f %.0fx%.0f",
        r.origin.x, r.origin.y, r.size.width, r.size.height];
}
static void MM2ProbeCamera(NSString *where) {
    static NSTimeInterval last;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - last < 0.4) return;
    last = now;
    @try {
        id vc = mm2WeakVC;
        UIView *view = [vc isKindOfClass:[UIViewController class]]
            ? [(UIViewController *)vc view] : nil;
        UIView *finder = nil;
        NSMutableArray<UIView *> *stack = view
            ? [NSMutableArray arrayWithObject:view] : nil;
        UIView *preview = nil, *videoPreview = nil;
        while (stack.count) {
            UIView *cur = stack.lastObject; [stack removeLastObject];
            NSString *n = NSStringFromClass(object_getClass(cur));
            if (!finder && ([n isEqualToString:@"CAMViewfinderView"] ||
                [n isEqualToString:@"CAMFullscreenViewfinder"])) finder = cur;
            if (!preview && [n isEqualToString:@"CAMPreviewView"]) preview = cur;
            if (!videoPreview &&
                [n isEqualToString:@"CAMVideoPreviewView"]) videoPreview = cur;
            [stack addObjectsFromArray:cur.subviews];
        }
        id clip = finder ? MM2Ivar(finder, "__contentClippingContainer") : nil;
        id content = finder ? MM2Ivar(finder, "__contentView") : nil;
        id layer = videoPreview
            ? MM2KVC(videoPreview, @[@"videoPreviewLayer", @"_videoPreviewLayer"])
            : nil;
        // CI168:探针时刻(didAppear+0.6/changeMode+0.85,系统布局
        // 已定型)从 VC 根视图递归再强制一次 gravity/OverCapture。
        // 旧版只在取景器子树递归,视频预览若不在取景器子树内或
        // 系统在扩容器后重置 primary,强制整段漏掉、内容恒黑边。
        if (view) MM2ApplyAspectFillRecursively(view);
        NSString *gravity = @"-";
        if (layer && [layer respondsToSelector:NSSelectorFromString(@"videoGravity")])
            gravity = ((id (*)(id, SEL))objc_msgSend)(
                layer, NSSelectorFromString(@"videoGravity")) ?: @"-";
        NSString *text = [NSString stringWithFormat:
            @"PROBE CI177 %@ mode=%ld last=%ld fsP=%d fsV=%d should=%d mute=%d wx=%d\n"
            @"muteDbg=%@ wxDbg=%@ origShutter=%d\n"
            @"vc=%@ view=%@\nfinder=%@ %@\nclip=%@ %@\ncontent=%@ %@\n"
            @"preview=%@ %@ vp=%@\nvideoPreview=%@ %@ layer=%@ %@ g=%@",
            where, (long)MM2CurrentCaptureMode(), (long)mm2LastCaptureMode,
            MM2FullscreenPhotoOn(), MM2FullscreenVideoOn(),
            MM2ShouldFullscreen(), MM2ShutterMuteOn(), MM2WeChatMuteOn(),
            MMGateDebug(@"cameraShutterMuteEnabled"),
            MMGateDebug(@"cameraWeChatMuteEnabled"),
            camOrigShutterSound != NULL,
            vc ? NSStringFromClass(object_getClass(vc)) : @"nil",
            view ? MM2ProbeRect(view.frame) : @"-",
            finder ? NSStringFromClass(object_getClass(finder)) : @"nil",
            finder ? MM2ProbeRect(finder.frame) : @"-",
            clip ? NSStringFromClass(object_getClass(clip)) : @"nil",
            [clip isKindOfClass:[UIView class]]
                ? MM2ProbeRect([(UIView *)clip frame]) : @"-",
            content ? NSStringFromClass(object_getClass(content)) : @"nil",
            [content isKindOfClass:[UIView class]]
                ? MM2ProbeRect([(UIView *)content frame]) : @"-",
            preview ? NSStringFromClass(object_getClass(preview)) : @"nil",
            preview ? MM2ProbeRect(preview.frame) : @"-",
            preview ? MM2ProbeRect(
                [MM2KVC(preview, @[@"viewportFrame"]) CGRectValue]) : @"-",
            videoPreview
                ? NSStringFromClass(object_getClass(videoPreview)) : @"nil",
            videoPreview ? MM2ProbeRect(videoPreview.frame) : @"-",
            layer ? NSStringFromClass(object_getClass(layer)) : @"nil",
            [layer isKindOfClass:[CALayer class]]
                ? MM2ProbeRect([(CALayer *)layer frame]) : @"-",
            gravity];
        // 回读行直接上浮层(截图可证,不靠易丢的中继日志):
        // ocOrig=primary/compositing orig 是否装上,comp/dims 当前值
        // (全屏应为 0/0),cr=contentsRect(全屏应 0,0 1x1),
        // crop=photoModeAspectRatioCrop(默认16:9 应为 2)。
        NSInteger cropVal = -99;
        SEL cropSel = NSSelectorFromString(@"photoModeAspectRatioCrop");
        if (vc && [vc respondsToSelector:cropSel])
            cropVal = ((NSInteger (*)(id, SEL))objc_msgSend)(vc, cropSel);
        int compVal = -1, dimsVal = -1;
        SEL compSel = NSSelectorFromString(
            @"isPrimaryAndOverCaptureCompositingEnabled");
        SEL dimsSel = NSSelectorFromString(
            @"automaticallyDimsOverCaptureRegion");
        if (layer && [layer respondsToSelector:compSel])
            compVal = ((BOOL (*)(id, SEL))objc_msgSend)(layer, compSel);
        if (layer && [layer respondsToSelector:dimsSel])
            dimsVal = ((BOOL (*)(id, SEL))objc_msgSend)(layer, dimsSel);
        CGRect cr = [layer isKindOfClass:[CALayer class]]
            ? [(CALayer *)layer contentsRect] : CGRectZero;
        text = [text stringByAppendingFormat:
            @"\nocOrig=%d/%d comp=%d dims=%d cr=%.2f,%.2f %.2fx%.2f "
            @"crop=%ld d169=%d respCrop=%d/%d",
            layer && MM2PrimaryOrig(layer, @"primary") != NULL,
            layer && MM2PrimaryOrig(layer,
                @"setPrimaryAndOverCaptureCompositingEnabled:") != NULL,
            compVal, dimsVal, cr.origin.x, cr.origin.y,
            cr.size.width, cr.size.height, (long)cropVal,
            MM2Default169On(),
            [vc respondsToSelector:NSSelectorFromString(
                @"_handleUserChangedToAspectRatioCrop:")],
            [vc respondsToSelector:cropSel]];
        // CI171 区分回读:assocAsp=系统请求过的 primary aspect
        // (-1=系统从未请求,原版条件不强制);aspMode=视频预览
        // aspectMode 枚举;conn=connection 方向/镜像;sub=layer
        // 子层数与首子层 frame;contents 尺寸。
        NSNumber *assocAsp = layer ? objc_getAssociatedObject(
            layer, &mm2KeyOrigPrimaryAspect) : nil;
        BOOL aspFound = NO;
        NSInteger aspMode = videoPreview ? MM2KVCInt(videoPreview,
            @[@"previewViewAspectMode", @"_previewViewAspectMode"],
            &aspFound) : -99;
        id conn = layer ? MM2KVC(layer, @[@"connection"]) : nil;
        BOOL oriFound = NO, mirFound = NO;
        NSInteger ori = conn ? MM2KVCInt(conn,
            @[@"videoOrientation"], &oriFound) : -99;
        BOOL mir = conn ? MM2KVCBool(conn,
            @[@"isVideoMirrored", @"videoMirrored"], &mirFound) : NO;
        NSArray *subs = [layer isKindOfClass:[CALayer class]]
            ? [(CALayer *)layer sublayers] : nil;
        CALayer *firstSub = subs.firstObject;
        id contents = [layer isKindOfClass:[CALayer class]]
            ? [(CALayer *)layer contents] : nil;
        text = [text stringByAppendingFormat:
            @"\nassocAsp=%.3f appliedAsp=%.3f aspMode=%ld/%d conn=%@ ori=%ld/%d mir=%d/%d "
            @"sub=%lu %@ contents=%@ overlay=%@",
            assocAsp ? assocAsp.doubleValue : -1.0,
            layer && objc_getAssociatedObject(layer,
                &mm2KeyAppliedPrimaryAspect)
                ? [objc_getAssociatedObject(layer,
                      &mm2KeyAppliedPrimaryAspect) doubleValue] : -1.0,
            (long)aspMode, aspFound,
            conn ? NSStringFromClass(object_getClass(conn)) : @"nil",
            (long)ori, oriFound, mir, mirFound,
            (unsigned long)subs.count,
            firstSub ? MM2ProbeRect(firstSub.frame) : @"-",
            contents ? NSStringFromClass(object_getClass(contents))
                     : @"nil",
            preview ? MM2ProbeRect(
                [MM2KVC(preview, @[@"overlayFrame"]) CGRectValue])
                    : @"-"];
        MM2ProbeLog(text);
        if (view) MM2ProbeShow(view, text);
    } @catch (__unused NSException *e) {}
}

// 快速手电谓词:device!=1 && device<=7 && mode∈{1,2,5}。
// device/mode 经 KVC 从 config 或 VC 取(_currentDevice/_currentMode 等);
// 取不到则放行(近似:宁可多显示手电入口,不误杀;待真机确认 ivar 名)。
static BOOL MM2FlashPredicate(id vc, id config) {
    BOOL devFound = NO, modeFound = NO;
    NSInteger device = 0, mode = 0;
    NSArray<NSString *> *devKeys = @[@"_currentDevice", @"currentDevice",
                                     @"_device", @"device"];
    NSArray<NSString *> *modeKeys = @[@"_currentMode", @"currentMode",
                                      @"_mode", @"mode"];
    if (config) {
        device = MM2KVCInt(config, devKeys, &devFound);
        mode = MM2KVCInt(config, modeKeys, &modeFound);
    }
    if (!devFound) device = MM2KVCInt(vc, devKeys, &devFound);
    if (!modeFound) mode = MM2KVCInt(vc, modeKeys, &modeFound);
    if (!devFound || !modeFound) return YES; // 取不到放行(近似)
    if (device == 1 || device > 7) return NO;
    return mode == 1 || mode == 2 || mode == 5;
}

// 录制中探针:VC 自身键 → captureController/engine 的 isCapturingVideo。
// found 报告是否探到(取不到时调用方自行决定近似策略)。
static id MM2MovieFileOutput(id vc);
static BOOL MM2IsRecording(id vc, BOOL *found) {
    if (found) *found = NO;
    BOOL f = NO;
    BOOL v = MM2KVCBool(vc, @[@"isRecording", @"_isRecording", @"recording"], &f);
    if (f) { if (found) *found = YES; return v; }
    id out0 = MM2MovieFileOutput(vc);
    if (out0) {
        v = MM2CallBool(out0, NSSelectorFromString(@"isRecording"), &f);
        if (f) { if (found) *found = YES; return v; }
        v = MM2CallBool(out0, NSSelectorFromString(@"isRecordingPaused"), &f);
        if (f && v) { if (found) *found = YES; return YES; }
    }
    id controller = MM2KVC(vc, @[@"_captureController", @"captureController",
                                 @"_captureEngine", @"captureEngine"]);
    if (controller) {
        v = MM2CallBool(controller,
                        NSSelectorFromString(@"isCapturingVideo"), &f);
        if (f) { if (found) *found = YES; return v; }
        v = MM2KVCBool(controller, @[@"isRecording", @"_isRecording"], &f);
        if (f) { if (found) *found = YES; return v; }
    }
    return NO;
}

#pragma mark 全屏 / 双击切镜头 / 快门声

// 全屏16:9照 camerafullscreen 1.0.3+fix1 原版机制(逆向实锤):
// ①默认16:9画幅:photoModeAspectRatioCrop!=2 时调
//   _handleUserChangedToAspectRatioCrop:2(枚举2=16:9,不是旧版猜的
//   _aspectRatioForMode: 返回3,那个选择器原版根本不钩);
// ②全屏取景:CAMPreviewView viewport/overlay frame 扩到 bounds、
//   CAMViewfinderReticleView 上下 inset 清零+隐藏 __topMaskingView/
//   __bottomMaskingView 遮罩、CAMVideoPreviewView 的
//   videoPreviewLayer videoGravity=ResizeAspectFill(关时恢复
//   ResizeAspect)。开关关全部走 orig/恢复,不残留。
static void MM2ApplyAspectFillRecursively(id obj);
static void MM2ApplyOverCaptureSettings(id layer);
static BOOL mm2Aspect169Applied;
static IMP camOrigPhotoModeCrop;
static NSInteger MM2PhotoModeCrop(id self, SEL _cmd) {
    // setter 在 iOS16.5 VC 上不存在(respSet=0),原版默认16:9
    // 在此系统同样调不到。getter 源头返回2(照 PSCamera aspect
    // 返回枚举的做法),开关关走 orig。
    if (MM2Default169On() && MM2CurrentCaptureMode() == 0)
        return 2;
    return camOrigPhotoModeCrop
        ? ((NSInteger (*)(id, SEL))camOrigPhotoModeCrop)(self, _cmd) : 0;
}
static void MM2ApplyAspect169(id vc) {
    // camerafullscreen defaultAspect169:独立开关,关全屏不影响。
    // 旧版进函数先置 applied,vc 未就绪/selector 不响应/默认模式切换
    // 把 crop 重置回 4:3 后永不重试,表现为默认画幅无效。现确认
    // crop 真为 2 才置位,未生效靠多次延迟调度重试。
    MM2ProbeLog([NSString stringWithFormat:
        @"default169 entry on=%d mode=%ld respSet=%d respGet=%d",
        MM2Default169On(), (long)MM2CurrentCaptureMode(),
        [vc respondsToSelector:
            NSSelectorFromString(@"_handleUserChangedToAspectRatioCrop:")],
        [vc respondsToSelector:
            NSSelectorFromString(@"photoModeAspectRatioCrop")]]);
    if (!MM2Default169On()) return;
    // 不再用 applied 一次性闩锁:首试时 crop 读到 2/引擎未就绪就
    // 置位,之后默认模式切换把 crop 重置回 4:3 也永不重试,表现为
    // 默认画幅无效。每次进相机/切回照片都现查 crop,不是 2 就设。
    if (MM2CurrentCaptureMode() == 1) return; // 视频模式不设照片画幅
    @try {
        SEL getSel = NSSelectorFromString(@"photoModeAspectRatioCrop");
        SEL setSel = NSSelectorFromString(@"_handleUserChangedToAspectRatioCrop:");
        // 日志实锤 respSet=0/respGet=1:VC 上只有 getter,setter
        // 不在 VC。逐个候选接收者找 setter(controller/engine)。
        id setterTarget = nil;
        NSMutableArray *cands = [NSMutableArray array];
        if (vc) [cands addObject:vc];
        for (NSString *k in @[@"_captureController", @"captureController",
                              @"_captureEngine", @"_engine", @"_delegate",
                              @"delegate"]) {
            id o = MM2Ivar(vc, k.UTF8String) ?: MM2KVC(vc, @[k]);
            if (o && ![cands containsObject:o]) [cands addObject:o];
        }
        for (id o in cands)
            if ([o respondsToSelector:setSel]) { setterTarget = o; break; }
        MM2ProbeLog([NSString stringWithFormat:
            @"default169 setterTarget=%@ cands=%lu",
            setterTarget ? NSStringFromClass(object_getClass(setterTarget))
                         : @"nil", (unsigned long)cands.count]);
        NSInteger cur = -1;
        if ([vc respondsToSelector:getSel])
            cur = ((NSInteger (*)(id, SEL))objc_msgSend)(vc, getSel);
        if (cur != 2 && setterTarget)
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(setterTarget, setSel, 2);
        if ([vc respondsToSelector:getSel])
            cur = ((NSInteger (*)(id, SEL))objc_msgSend)(vc, getSel);
        if (cur == 2) mm2Aspect169Applied = YES;
        MM2ProbeLog([NSString stringWithFormat:
            @"default169 crop=%ld applied=%d on=%d mode=%ld",
            (long)cur, mm2Aspect169Applied, MM2Default169On(),
            (long)MM2CurrentCaptureMode()]);
        MM2ApplyAspectFillRecursively(vc);
        // 原版 ApplyDefaults 后 Relayout 双布局,否则帧不刷新
        if ([vc isKindOfClass:[UIViewController class]]) {
            UIView *view = [(UIViewController *)vc view];
            [view setNeedsLayout];
            [view layoutIfNeeded];
            [view setNeedsLayout];
            [view layoutIfNeeded];
        }
    } @catch (__unused NSException *e) {}
}
static void MM2ApplyAspect169Delayed(id vc, NSTimeInterval delay) {
    // 不预判开关:入口日志要能证明调度到没到/开关读到什么。
    __weak id weakVC = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakVC) MM2ApplyAspect169(weakVC);
    });
}
static void MM2ApplyAspectFillLayer(CALayer *layer, NSInteger depth) {
    (void)depth;
    if (!layer) return;
    @try {
        SEL sel = NSSelectorFromString(@"setVideoGravity:");
        if ([layer respondsToSelector:sel]) {
            NSString *gravity = MM2ShouldFullscreen()
                ? @"AVLayerVideoGravityResizeAspectFill"
                : @"AVLayerVideoGravityResizeAspect";
            ((void (*)(id, SEL, id))objc_msgSend)(layer, sel, gravity);
        }
    } @catch (__unused NSException *e) {}
}
static void MM2ApplyAspectFillRecursively(id obj) {
    // 原版:只认类名精确 CAMVideoPreviewView,只改 videoPreviewLayer gravity
    if (!obj) return;
    @try {
        if ([obj isKindOfClass:[UIViewController class]]) {
            MM2ApplyAspectFillRecursively([(UIViewController *)obj view]);
            return;
        }
        if (![obj isKindOfClass:[UIView class]]) return;
        UIView *v = (UIView *)obj;
        if ([NSStringFromClass([v class]) isEqualToString:@"CAMVideoPreviewView"]) {
            id layer = MM2KVC(v, @[@"videoPreviewLayer", @"_videoPreviewLayer"]);
            if ([layer isKindOfClass:[CALayer class]]) {
                MM2ApplyAspectFillLayer(layer, 0);
                MM2ApplyOverCaptureSettings(layer);
            }
        }
        for (UIView *sub in [v.subviews copy])
            MM2ApplyAspectFillRecursively(sub);
    } @catch (__unused NSException *e) {}
}
static void MM2ApplyPreviewGravity(id videoPreviewView) {
    if (!videoPreviewView) return;
    @try {
        id layer = MM2KVC(videoPreviewView,
                          @[@"videoPreviewLayer", @"_videoPreviewLayer"]);
        if ([layer isKindOfClass:[CALayer class]]) {
            MM2ApplyAspectFillLayer(layer, 0);
            // 原版 gravity 路径无条件补调 OverCapture,此前漏调
            MM2ApplyOverCaptureSettings(layer);
        }
    } @catch (__unused NSException *e) {}
}
// 原版 camerafullscreen: setPrimaryCaptureRectAspectRatio:centerPoint:
// 全屏时 aspect=max/min(bounds)(原版反汇编 fcsel/fdiv 实锤,CI171 浮层 assocAsp=2.167=932/430,旧版写反 min/max 致内容横条),center=0.5,0.5;overcapture 合成/自动
// 变暗强制关。候选类逐个装(方法不存在跳过),orig 按类名存防串。
static NSMutableDictionary *mm2PrimaryOrigs;
static IMP MM2PrimaryOrig(id self, NSString *key) {
    // 探针实锤 layer 类是 NSKVONotifying_AV... 子类,orig 按
    // AVSpatialOverCaptureVideoPreviewLayer 存、按实际类名查永远
    // 查不到,compositing/dims/primary/layoutSublayers 的 orig
    // 全没调用,OverCapture 强制从未生效(帧铺满内容仍黑边)。
    // 沿父类链逐个查,KVO 子类自动落到基类键。
    for (Class c = object_getClass(self); c; c = class_getSuperclass(c)) {
        NSValue *v = mm2PrimaryOrigs[[NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(c), key]];
        if (v) return (IMP)[v pointerValue];
    }
    return NULL;
}
static char mm2KeyOrigPrimaryCenter,
    mm2KeyOrigCompositing, mm2KeyOrigDims, mm2KeyOrigContentsRect;
static void MM2SetPrimaryCaptureRect(id self, SEL _cmd, double aspect,
                                     CGPoint center) {
    BOOL fs = MM2ShouldFullscreen();
    if (fs && !objc_getAssociatedObject(self, &mm2KeyOrigPrimaryAspect)) {
        // 原版:先保存系统请求值,Apply 时凭此判断系统已请求过
        objc_setAssociatedObject(self, &mm2KeyOrigPrimaryAspect, @(aspect),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &mm2KeyOrigPrimaryCenter,
                                 [NSValue valueWithCGPoint:center],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (fs) {
        CGRect b = CGRectZero;
        if ([self isKindOfClass:[UIView class]]) b = [(UIView *)self bounds];
        else if ([self isKindOfClass:[CALayer class]]) b = [(CALayer *)self bounds];
        CGFloat w = CGRectGetWidth(b), h = CGRectGetHeight(b);
        if (w > 1 && h > 1) {
            aspect = MAX(w, h) / MIN(w, h); // 原版 fcsel 实锤 max/min
            center = CGPointMake(0.5, 0.5);
        }
    }
    if (fs) objc_setAssociatedObject(self, &mm2KeyAppliedPrimaryAspect,
                                     @(aspect),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    IMP orig = MM2PrimaryOrig(self, @"primary");
    if (orig) ((void (*)(id, SEL, double, CGPoint))orig)(self, _cmd, aspect, center);
    if (fs) MM2ApplyOverCaptureSettings(self); // 原版 orig 后再强制
}

// OverCapture 钩子安装抽函数:install 时 AVSpatial 类可能未加载
// (dlopen AVFoundation 不保证),ctor 重试又只在启动后 5s 内;类
// 真正出现时(Apply 命中 layer)懒补装,否则 orig 恒空、强制
// primary/compositing/dims 整段不执行,帧铺满内容仍黑边。
static void MM2OverCaptureLayoutSublayers(id self, SEL _cmd);
static void MM2SetOverCaptureBool(id self, SEL _cmd, BOOL v);
static void MM2InstallOverCaptureHooks(void) {
    if (!mm2PrimaryOrigs) mm2PrimaryOrigs = [NSMutableDictionary dictionary];
    Class c = objc_getClass("AVSpatialOverCaptureVideoPreviewLayer");
    if (!c) return;
    struct { NSString *sel; IMP imp; NSString *key; } hooks[] = {
        {@"setPrimaryCaptureRectAspectRatio:centerPoint:",
         (IMP)MM2SetPrimaryCaptureRect, @"primary"},
        {@"setPrimaryAndOverCaptureCompositingEnabled:",
         (IMP)MM2SetOverCaptureBool,
         @"setPrimaryAndOverCaptureCompositingEnabled:"},
        {@"setAutomaticallyDimsOverCaptureRegion:",
         (IMP)MM2SetOverCaptureBool,
         @"setAutomaticallyDimsOverCaptureRegion:"},
        {@"layoutSublayers",
         (IMP)MM2OverCaptureLayoutSublayers,
         @"layoutSublayers"},
    };
    for (unsigned i = 0; i < 4; i++) {
        SEL sel = NSSelectorFromString(hooks[i].sel);
        if (!class_getInstanceMethod(c, sel)) continue;
        IMP orig = NULL;
        if (MMSwizzle(c, sel, hooks[i].imp, &orig) && orig) {
            NSString *k = [NSString stringWithFormat:@"%@|%@",
                           @"AVSpatialOverCaptureVideoPreviewLayer",
                           hooks[i].key];
            if (!mm2PrimaryOrigs[k])
                mm2PrimaryOrigs[k] =
                    [NSValue valueWithPointer:(void *)orig];
        }
    }
}
static BOOL mm2ApplyingOverCapture;
static void MM2ApplyOverCaptureSettings(id layer) {
    if (!layer || mm2ApplyingOverCapture) return;
    Class oc = objc_getClass("AVSpatialOverCaptureVideoPreviewLayer");
    if (!oc || ![layer isKindOfClass:oc]) return;
    if (!MM2PrimaryOrig(layer, @"primary"))
        MM2InstallOverCaptureHooks(); // 类晚加载懒补装
    {
        CGRect pb = [(CALayer *)layer bounds];
        MM2ProbeLog([NSString stringWithFormat:
            @"overcapture fs=%d origPrimary=%d origComp=%d bounds=%.0fx%.0f",
            MM2ShouldFullscreen(),
            MM2PrimaryOrig(layer, @"primary") != NULL,
            MM2PrimaryOrig(layer,
                @"setPrimaryAndOverCaptureCompositingEnabled:") != NULL,
            CGRectGetWidth(pb), CGRectGetHeight(pb)]);
    }
    @try {
        mm2ApplyingOverCapture = YES;
        // 原版:保存原值(只存一次),仅当前为 YES 才设 NO;primary
        // 仅系统先请求过(assoc 存在)才强制,避免 bounds 仍是
        // letterbox 时把 primary 锁成 0.75 裁回 4:3;非全屏恢复。
        struct { NSString *setSel; NSString *getSel; char *key; } bools[] = {
            {@"setPrimaryAndOverCaptureCompositingEnabled:",
             @"isPrimaryAndOverCaptureCompositingEnabled", &mm2KeyOrigCompositing},
            {@"setAutomaticallyDimsOverCaptureRegion:",
             @"automaticallyDimsOverCaptureRegion", &mm2KeyOrigDims},
        };
        if (MM2ShouldFullscreen()) {
            for (unsigned i = 0; i < 2; i++) {
                SEL getSel = NSSelectorFromString(bools[i].getSel);
                BOOL cur = YES;
                if ([layer respondsToSelector:getSel])
                    cur = ((BOOL (*)(id, SEL))objc_msgSend)(layer, getSel);
                if (!objc_getAssociatedObject(layer, bools[i].key))
                    objc_setAssociatedObject(layer, bools[i].key, @(cur),
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                IMP orig = MM2PrimaryOrig(layer, bools[i].setSel);
                if (orig && cur)
                    ((void (*)(id, SEL, BOOL))orig)
                        (layer, NSSelectorFromString(bools[i].setSel), NO);
            }
            // 系统在视频模式可能从不调 setPrimaryCaptureRect,assoc
            // 不存在时旧版永不强制 primary,内容恒 16:9 黑边。探针
            // 帧已 430x932 铺满,全屏时无条件强制 primary 全屏比例。
            // 原版条件:系统先请求过 primary(assoc 存在)才强制;
            // CI166 无条件强制+CI169 contentsRect 复位后视频只剩
            // 中间一条,两处自创改动回退到原版最小集。
            if (objc_getAssociatedObject(layer,
                    &mm2KeyOrigPrimaryAspect)) {
                CGRect b = [(CALayer *)layer bounds];
                CGFloat w = CGRectGetWidth(b), h = CGRectGetHeight(b);
                IMP orig = MM2PrimaryOrig(layer, @"primary");
                if (orig && w > 1 && h > 1) {
                    objc_setAssociatedObject(layer,
                        &mm2KeyAppliedPrimaryAspect,
                        @(MAX(w, h) / MIN(w, h)),
                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    ((void (*)(id, SEL, double, CGPoint))orig)(layer,
                        NSSelectorFromString(@"setPrimaryCaptureRectAspectRatio:centerPoint:"),
                        MAX(w, h) / MIN(w, h), CGPointMake(0.5, 0.5));
                }
            }
        } else {
            for (unsigned i = 0; i < 2; i++) {
                NSNumber *saved = objc_getAssociatedObject(layer, bools[i].key);
                IMP orig = MM2PrimaryOrig(layer, bools[i].setSel);
                if (saved && orig)
                    ((void (*)(id, SEL, BOOL))orig)
                        (layer, NSSelectorFromString(bools[i].setSel),
                         saved.boolValue);
                objc_setAssociatedObject(layer, bools[i].key, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            NSNumber *savedAspect =
                objc_getAssociatedObject(layer, &mm2KeyOrigPrimaryAspect);
            NSValue *savedCenter =
                objc_getAssociatedObject(layer, &mm2KeyOrigPrimaryCenter);
            IMP orig = MM2PrimaryOrig(layer, @"primary");
            if (savedAspect && orig)
                ((void (*)(id, SEL, double, CGPoint))orig)(layer,
                    NSSelectorFromString(@"setPrimaryCaptureRectAspectRatio:centerPoint:"),
                    savedAspect.doubleValue,
                    savedCenter ? savedCenter.CGPointValue
                                : CGPointMake(0.5, 0.5));
            objc_setAssociatedObject(layer, &mm2KeyOrigPrimaryAspect, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(layer, &mm2KeyOrigPrimaryCenter, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        mm2ApplyingOverCapture = NO;
    } @catch (__unused NSException *e) { mm2ApplyingOverCapture = NO; }
}
static void MM2OverCaptureLayoutSublayers(id self, SEL _cmd) {
    IMP orig = MM2PrimaryOrig(self, @"layoutSublayers");
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    MM2ApplyOverCaptureSettings(self); // 原版每次 layer 布局重强制
}
static void MM2SetOverCaptureBool(id self, SEL _cmd, BOOL v) {
    NSString *key = NSStringFromSelector(_cmd);
    if (MM2ShouldFullscreen()) {
        char *assocKey = [key containsString:@"Compositing"]
            ? &mm2KeyOrigCompositing : &mm2KeyOrigDims;
        if (!objc_getAssociatedObject(self, assocKey))
            objc_setAssociatedObject(self, assocKey, @(v),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        v = NO;
    }
    IMP orig = MM2PrimaryOrig(self, key);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, v);
}
static IMP camOrigPreviewVCUpdateAspect, camOrigViewfinderLayout,
    camOrigFullscreenLayout, camOrigViewWillDisappear,
    camOrigPreviewVCDidLoad, camOrigPreviewVCDidAppear;
static void MM2PreviewVCUpdateAspect(id self, SEL _cmd) {
    if (camOrigPreviewVCUpdateAspect)
        ((void (*)(id, SEL))camOrigPreviewVCUpdateAspect)(self, _cmd);
    // 原版对 gViewfinderView 递归,不是对 preview VC 自身;
    // 关对应模式全屏时也要递归恢复 gravity,不能只在开时处理。
    MM2ApplyAspectFillRecursively(mm2WeakView ?: self);
}
static void MM2PreviewVCDidLoad(id self, SEL _cmd) {
    if (camOrigPreviewVCDidLoad)
        ((void (*)(id, SEL))camOrigPreviewVCDidLoad)(self, _cmd);
    mm2WeakPreviewVC = self; // 原版只存弱引用
}
static void MM2PreviewVCDidAppear(id self, SEL _cmd, BOOL animated) {
    if (camOrigPreviewVCDidAppear)
        ((void (*)(id, SEL, BOOL))camOrigPreviewVCDidAppear)(self, _cmd, animated);
    mm2WeakPreviewVC = self;
}
// camerafullscreen 原版 RelayoutCameraUI:viewfinder view 与 preview
// VC view 双布局(setNeedsLayout+layoutIfNeeded 两遍)+ aspectFill。
// 只改 crop/gravity 不重布局,graph 按旧画幅的帧不会刷新(恒4:3)。
static void MM2ExpandViewfinder(id self);
static BOOL MM2IsViewfinderAncestor(UIView *view);
static void MM2RelayoutCamera(id vc) {
    if (!vc) return;
    @try {
        UIView *view = [vc isKindOfClass:[UIViewController class]]
            ? [(UIViewController *)vc view]
            : ([vc isKindOfClass:[UIView class]] ? (UIView *)vc : nil);
        if (!view) return;
        // 原版 Relayout:双布局夹 previewVC _updatePreviewViewAspectMode
        [view setNeedsLayout];
        [view layoutIfNeeded];
        id previewVC = mm2WeakPreviewVC;
        SEL updSel = NSSelectorFromString(@"_updatePreviewViewAspectMode");
        if (previewVC && [previewVC respondsToSelector:updSel])
            ((void (*)(id, SEL))objc_msgSend)(previewVC, updSel);
        MM2ApplyAspectFillRecursively(view);
        // 切到视频时取景器 frame 本身不变,仅标记 VC view 不保证
        // CAMViewfinderView.layoutSubviews 再跑,扩容器就不会执行
        // (全屏录像无效)。强制取景器布局并直接扩张/恢复一次。
        UIView *finder = [mm2WeakView isKindOfClass:[UIView class]]
            ? (UIView *)mm2WeakView : nil;
        if (finder && !MM2IsViewfinderAncestor(finder)) {
            // mm2WeakView 常被 didLoad/didAppear 写成 VC view,直接
            // Expand 它会覆盖取景器弱引用且扩不到容器。改在子树里
            // 找真正的取景器;找不到就对 VC view 递归强制预览铺满。
            UIView *found = nil;
            NSMutableArray<UIView *> *stack =
                [NSMutableArray arrayWithObject:view];
            while (stack.count && !found) {
                UIView *cur = stack.lastObject;
                [stack removeLastObject];
                if (MM2IsViewfinderAncestor(cur)) { found = cur; break; }
                [stack addObjectsFromArray:cur.subviews];
            }
            finder = found;
        }
        if (finder) {
            [finder setNeedsLayout];
            [finder layoutIfNeeded];
            MM2ExpandViewfinder(finder);
        }
        [view setNeedsLayout];
        [view layoutIfNeeded];
        if (finder) MM2ExpandViewfinder(finder);
    } @catch (__unused NSException *e) {}
}
static void MM2RelayoutCameraDelayed(id vc, NSTimeInterval delay) {
    __weak id weakVC = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakVC) MM2RelayoutCamera(weakVC);
    });
}
// 扩容器:原版钩 CAMFullscreenViewfinder(iOS17 类名);iOS16.5 上
// 该类可能不存在,取景器是 CAMViewfinderView,同一套
// __contentClippingContainer/__contentView ivar。两类都装同一逻辑,
// 否则 iOS16 全屏扩容器永不执行、预览恒4:3。
// camerafullscreen 原版控件位置(逆向 HookViewfinderLayoutSubviews):
// 仅全屏时,contentView 可见子视图且高度<屏高55%才参与;上半区
// 加顶部偏移,下半区加底部偏移+贴底量。贴底量以快门控件底边
// (无快门时下半区控件最大底边)对齐取景器底边,最大下移200。
// 模式条容器 isa 换子类钉住:setFrame/setCenter 时顶边固定为
// 快门顶边-50+模式条偏移;模式条本体 y 钉 0/中心钉半高。
static char mm2KeyAppliedOffset;
static BOOL mm2ModeDialAdjusting;
static Class mm2ModeDialContainerClass, mm2ModeDialViewClass;
static IMP mm2OrigModeDialSetFrame, mm2OrigModeDialSetCenter;
static BOOL MM2IsViewfinderAncestor(UIView *view) {
    NSString *name = NSStringFromClass(object_getClass(view));
    return [name isEqualToString:@"CAMFullscreenViewfinder"] ||
           [name isEqualToString:@"CAMViewfinderView"];
}
static UIView *MM2FindViewfinderAncestor(UIView *view, BOOL includeSelf) {
    UIView *cur = includeSelf ? view : view.superview;
    while (cur) {
        if (MM2IsViewfinderAncestor(cur)) return cur;
        cur = cur.superview;
    }
    return nil;
}
static CGFloat MM2AdjustedModeDialY(UIView *container, CGFloat y) {
    if (mm2ModeDialAdjusting || !container.superview) return y;
    mm2ModeDialAdjusting = YES;
    CGFloat result = y;
    @try {
        UIView *finder = MM2FindViewfinderAncestor(container, NO);
        if (finder && MM2ShouldFullscreen()) {
            id shutter = MM2Ivar(finder, "_shutterControl");
            if ([shutter isKindOfClass:[UIView class]] &&
                ![(UIView *)shutter isHidden] &&
                [(UIView *)shutter alpha] > 0.01) {
                CGRect rect = [(UIView *)shutter
                    convertRect:[(UIView *)shutter bounds]
                         toView:container.superview];
                if (CGRectGetHeight(rect) > 0)
                    result = CGRectGetMinY(rect) - 50 +
                        MM2NumberValue(@"cameraModeDialOffset");
            }
        }
    } @catch (__unused NSException *e) {}
    mm2ModeDialAdjusting = NO;
    return result;
}
static void MM2ModeDialContainerSetFrame(id self, SEL _cmd, CGRect frame) {
    frame.origin.y = MM2AdjustedModeDialY((UIView *)self, frame.origin.y);
    struct objc_super sup = {self, [UIView class]};
    ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)
        (&sup, _cmd, frame);
}
static void MM2ModeDialContainerSetCenter(id self, SEL _cmd, CGPoint center) {
    CGFloat half = CGRectGetHeight([(UIView *)self bounds]) / 2;
    center.y = MM2AdjustedModeDialY((UIView *)self, center.y - half) + half;
    struct objc_super sup = {self, [UIView class]};
    ((void (*)(struct objc_super *, SEL, CGPoint))objc_msgSendSuper)
        (&sup, _cmd, center);
}
static BOOL MM2ModeDialPinningActive(UIView *dial) {
    return MM2ShouldFullscreen() &&
           MM2FindViewfinderAncestor(dial, YES) != nil;
}
static void MM2ModeDialViewSetFrame(id self, SEL _cmd, CGRect frame) {
    if (!mm2ModeDialAdjusting &&
        MM2ModeDialPinningActive((UIView *)self))
        frame.origin.y = 0;
    if (mm2OrigModeDialSetFrame)
        ((void (*)(id, SEL, CGRect))mm2OrigModeDialSetFrame)
            (self, _cmd, frame);
}
static void MM2ModeDialViewSetCenter(id self, SEL _cmd, CGPoint center) {
    if (!mm2ModeDialAdjusting &&
        MM2ModeDialPinningActive((UIView *)self))
        center.y = CGRectGetHeight([(UIView *)self bounds]) / 2;
    if (mm2OrigModeDialSetCenter)
        ((void (*)(id, SEL, CGPoint))mm2OrigModeDialSetCenter)
            (self, _cmd, center);
}
static void MM2InstallModeDialPinning(UIView *finder, UIView *content) {
    id dialObj = mm2WeakVC ? MM2Ivar(mm2WeakVC, "_modeDial") : nil;
    if (![dialObj isKindOfClass:[UIView class]]) return;
    UIView *dial = (UIView *)dialObj;
    UIView *container = dial.superview;
    if (!container || container.superview != content) return;
    if (!mm2ModeDialContainerClass) {
        mm2ModeDialContainerClass = objc_allocateClassPair(
            [UIView class], "SBXModeDialContainer", 0);
        if (mm2ModeDialContainerClass) {
            class_addMethod(mm2ModeDialContainerClass,
                @selector(setFrame:), (IMP)MM2ModeDialContainerSetFrame,
                "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
            class_addMethod(mm2ModeDialContainerClass,
                @selector(setCenter:), (IMP)MM2ModeDialContainerSetCenter,
                "v@:{CGPoint=dd}");
            objc_registerClassPair(mm2ModeDialContainerClass);
        }
    }
    if (mm2ModeDialContainerClass &&
        object_getClass(container) == [UIView class]) {
        object_setClass(container, mm2ModeDialContainerClass);
        container.frame = container.frame;
    }
    Class dialClass = objc_getClass("CAMModeDial");
    if (!dialClass) return;
    if (!mm2ModeDialViewClass) {
        mm2OrigModeDialSetFrame = class_getMethodImplementation(
            dialClass, @selector(setFrame:));
        mm2OrigModeDialSetCenter = class_getMethodImplementation(
            dialClass, @selector(setCenter:));
        mm2ModeDialViewClass = objc_allocateClassPair(
            dialClass, "SBXModeDialView", 0);
        if (mm2ModeDialViewClass) {
            class_addMethod(mm2ModeDialViewClass, @selector(setFrame:),
                (IMP)MM2ModeDialViewSetFrame,
                "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
            class_addMethod(mm2ModeDialViewClass, @selector(setCenter:),
                (IMP)MM2ModeDialViewSetCenter, "v@:{CGPoint=dd}");
            objc_registerClassPair(mm2ModeDialViewClass);
        }
    }
    if (mm2ModeDialViewClass && object_getClass(dial) == dialClass) {
        object_setClass(dial, mm2ModeDialViewClass);
        dial.frame = dial.frame;
    }
    (void)finder;
}
static void MM2ApplyControlOffsets(id self) {
    if (![self isKindOfClass:[UIView class]] ||
        !MM2ShouldFullscreen()) return;
    @try {
        UIView *v = (UIView *)self;
        id contentObj = MM2Ivar(self, "__contentView");
        if (![contentObj isKindOfClass:[UIView class]]) return;
        UIView *content = (UIView *)contentObj;
        CGFloat height = CGRectGetHeight(v.bounds);
        if (height <= 0) return;
        double top = MM2NumberValue(@"cameraTopOffset");
        double bottom = MM2NumberValue(@"cameraBottomOffset");
        double bottomAnchor = bottom;
        for (UIView *sub in content.subviews) {
            if (sub.hidden) continue;
            CGRect rect = [sub convertRect:sub.bounds toView:v];
            if (CGRectGetHeight(rect) <= 0 ||
                CGRectGetHeight(rect) >= height * 0.55) continue;
            if (CGRectGetMidY(rect) < height / 2) continue;
            bottomAnchor = MAX(bottomAnchor, CGRectGetMaxY(rect));
        }
        id shutter = MM2Ivar(self, "_shutterControl");
        if ([shutter isKindOfClass:[UIView class]] &&
            ![(UIView *)shutter isHidden]) {
            CGRect rect = [(UIView *)shutter
                convertRect:[(UIView *)shutter bounds] toView:v];
            if (CGRectGetHeight(rect) > 0)
                bottomAnchor = CGRectGetMaxY(rect);
        }
        double bottomShift = 0;
        if (bottomAnchor > 0 && bottomAnchor < height - 0.5)
            bottomShift = MIN(height - bottomAnchor, 200);
        for (UIView *sub in content.subviews) {
            if (sub.hidden) continue;
            CGRect rect = [sub convertRect:sub.bounds toView:v];
            if (CGRectGetHeight(rect) <= 0 ||
                CGRectGetHeight(rect) >= height * 0.55) continue;
            double offset = CGRectGetMidY(rect) < height / 2
                ? top : bottom + bottomShift;
            if (offset == 0) continue;
            CGRect frame = sub.frame;
            frame.origin.y += (CGFloat)offset;
            sub.frame = frame;
            objc_setAssociatedObject(sub, &mm2KeyAppliedOffset,
                                     @(offset),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        MM2InstallModeDialPinning(v, content);
    } @catch (__unused NSException *e) {}
}

static char mm2KeyOrigClipFrame, mm2KeyOrigContentFrame;
static void MM2HideReticleMasks(id reticle);
static void MM2ExpandViewfinder(id self) {
    mm2WeakView = self;
    if (![self isKindOfClass:[UIView class]]) return;
    @try {
        UIView *v = (UIView *)self;
        id clip = MM2Ivar(self, "__contentClippingContainer");
        id content = MM2Ivar(self, "__contentView");
        id reticle = MM2Ivar(self, "__reticleView");
        if (!MM2ShouldFullscreen()) {
            // 切到未开全屏的模式/关开关:恢复扩张前容器帧、遮罩与
            // gravity。只靠 orig layout 不一定重置已被改成 bounds 的帧。
            NSValue *clipFrame =
                objc_getAssociatedObject(self, &mm2KeyOrigClipFrame);
            NSValue *contentFrame =
                objc_getAssociatedObject(self, &mm2KeyOrigContentFrame);
            if (clipFrame && [clip isKindOfClass:[UIView class]])
                [(UIView *)clip setFrame:clipFrame.CGRectValue];
            if (contentFrame && [content isKindOfClass:[UIView class]])
                [(UIView *)content setFrame:contentFrame.CGRectValue];
            objc_setAssociatedObject(self, &mm2KeyOrigClipFrame, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(self, &mm2KeyOrigContentFrame, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            MM2HideReticleMasks(reticle);
            MM2ApplyAspectFillRecursively(v);
            return;
        }
        // camerafullscreen 原版扩张:ivar + superview 精确匹配,
        // orig layout 后 clip 扩到 self.bounds、content 扩到
        // clip.bounds。不做窗口换算/递归改预览帧等自创铺满,
        // 那会与系统布局打架、视频模式帧被改回 letterbox。
        UIView *clipView = [clip isKindOfClass:[UIView class]]
            ? (UIView *)clip : nil;
        UIView *contentView = [content isKindOfClass:[UIView class]]
            ? (UIView *)content : nil;
        if (clipView && clipView.superview == v) {
            if (!objc_getAssociatedObject(self, &mm2KeyOrigClipFrame) &&
                !CGRectEqualToRect(clipView.frame, v.bounds))
                objc_setAssociatedObject(
                    self, &mm2KeyOrigClipFrame,
                    [NSValue valueWithCGRect:clipView.frame],
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            clipView.frame = v.bounds;
        }
        if (contentView && clipView &&
            contentView.superview == clipView) {
            if (!objc_getAssociatedObject(self, &mm2KeyOrigContentFrame) &&
                !CGRectEqualToRect(contentView.frame, clipView.bounds))
                objc_setAssociatedObject(
                    self, &mm2KeyOrigContentFrame,
                    [NSValue valueWithCGRect:contentView.frame],
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            contentView.frame = clipView.bounds;
        } else if (contentView && contentView.superview == v) {
            if (!objc_getAssociatedObject(self, &mm2KeyOrigContentFrame) &&
                !CGRectEqualToRect(contentView.frame, v.bounds))
                objc_setAssociatedObject(
                    self, &mm2KeyOrigContentFrame,
                    [NSValue valueWithCGRect:contentView.frame],
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            contentView.frame = v.bounds;
        }
        if ([reticle isKindOfClass:[UIView class]])
            [(UIView *)reticle setHidden:YES];
        MM2ApplyAspectFillRecursively(v);
        // 视频预览不保证在取景器子树内:再从 VC 根视图递归一次,
        // 否则 OverCapture 强制漏掉(日志无 overcapture 行嫌疑之一)。
        UIView *rootView = [mm2WeakVC isKindOfClass:[UIViewController class]]
            ? [(UIViewController *)mm2WeakVC view] : nil;
        if (rootView && rootView != v)
            MM2ApplyAspectFillRecursively(rootView);
        MM2ApplyControlOffsets(self);
        MM2ProbeCamera(@"expand");
    } @catch (__unused NSException *e) {}
}
// 原版 layout 顺序:先撤销上次偏移(assoc 记账)再 orig 布局,最后
// 扩容器+重新施加。旧版只在 orig 后按 baseY 记账施加,系统重布局
// 与记账打架时偏移被吞/累积。
static void MM2UndoControlOffsets(id self) {
    @try {
        id contentObj = MM2Ivar(self, "__contentView");
        if (![contentObj isKindOfClass:[UIView class]]) return;
        for (UIView *sub in [(UIView *)contentObj subviews]) {
            NSNumber *applied =
                objc_getAssociatedObject(sub, &mm2KeyAppliedOffset);
            if (applied && applied.doubleValue != 0) {
                CGRect frame = sub.frame;
                frame.origin.y -= (CGFloat)applied.doubleValue;
                sub.frame = frame;
            }
            objc_setAssociatedObject(sub, &mm2KeyAppliedOffset, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } @catch (__unused NSException *e) {}
}
static void MM2ViewfinderLayout(id self, SEL _cmd) {
    MM2UndoControlOffsets(self);
    if (camOrigViewfinderLayout)
        ((void (*)(id, SEL))camOrigViewfinderLayout)(self, _cmd);
    MM2ExpandViewfinder(self);
}
static void MM2FullscreenLayout(id self, SEL _cmd) {
    MM2UndoControlOffsets(self);
    if (camOrigFullscreenLayout)
        ((void (*)(id, SEL))camOrigFullscreenLayout)(self, _cmd);
    MM2ExpandViewfinder(self);
}
static void MM2HideReticleMasks(id reticle) {
    if (!reticle) return;
    BOOL hide = MM2ShouldFullscreen();
    for (NSString *key in @[@"__topMaskingView", @"__bottomMaskingView"]) {
        id mask = MM2Ivar(reticle, key.UTF8String);
        if (!mask) mask = MM2KVC(reticle, @[key]);
        if ([mask isKindOfClass:[UIView class]])
            ((UIView *)mask).hidden = hide;
    }
    if ([reticle isKindOfClass:[UIView class]])
        ((UIView *)reticle).hidden = hide; // 原版藏 reticle 本身,关时恢复
}
static char mm2KeyOrigViewportFrame, mm2KeyOrigOverlayFrame;
static CGRect MM2FullscreenFrame(id self, CGRect frame, char *key) {
    if (![self isKindOfClass:[UIView class]]) return frame;
    CGRect bounds = [(UIView *)self bounds];
    if (MM2ShouldFullscreen()) {
        if (!objc_getAssociatedObject(self, key) &&
            !CGRectEqualToRect(frame, bounds))
            objc_setAssociatedObject(self, key,
                                     [NSValue valueWithCGRect:frame],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return bounds;
    }
    NSValue *saved = objc_getAssociatedObject(self, key);
    if (saved && CGRectEqualToRect(frame, bounds)) {
        objc_setAssociatedObject(self, key, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return saved.CGRectValue;
    }
    return frame;
}
static void MM2SetViewportFrame(id self, SEL _cmd, CGRect frame) {
    frame = MM2FullscreenFrame(self, frame, &mm2KeyOrigViewportFrame);
    if (camOrigSetViewportFrame)
        ((void (*)(id, SEL, CGRect))camOrigSetViewportFrame)
            (self, _cmd, frame);
}
static void MM2SetOverlayFrame(id self, SEL _cmd, CGRect frame) {
    frame = MM2FullscreenFrame(self, frame, &mm2KeyOrigOverlayFrame);
    if (camOrigSetOverlayFrame)
        ((void (*)(id, SEL, CGRect))camOrigSetOverlayFrame)
            (self, _cmd, frame);
}
static void MM2ReticleInsets(id self, SEL _cmd, double top, double bottom,
                             BOOL animated) {
    if (MM2ShouldFullscreen()) { top = 0; bottom = 0; }
    if (camOrigReticleInsets)
        ((void (*)(id, SEL, double, double, BOOL))camOrigReticleInsets)
            (self, _cmd, top, bottom, animated);
    MM2HideReticleMasks(self);
}
static void MM2ReticleLayout(id self, SEL _cmd) {
    if (camOrigReticleLayout)
        ((void (*)(id, SEL))camOrigReticleLayout)(self, _cmd);
    MM2HideReticleMasks(self);
}
static void MM2ReticleMaterial(id self, SEL _cmd, double duration) {
    if (camOrigReticleMaterial)
        ((void (*)(id, SEL, double))camOrigReticleMaterial)
            (self, _cmd, duration);
    MM2HideReticleMasks(self);
}
static void MM2ReticleSetMaterial(id self, SEL _cmd, id material,
                                  double duration) {
    if (camOrigReticleSetMaterial)
        ((void (*)(id, SEL, id, double))camOrigReticleSetMaterial)
            (self, _cmd, material, duration);
    MM2HideReticleMasks(self);
}
static void MM2SetVideoPreviewLayer(id self, SEL _cmd, id layer) {
    if (camOrigSetVideoPreviewLayer)
        ((void (*)(id, SEL, id))camOrigSetVideoPreviewLayer)
            (self, _cmd, layer);
    MM2ApplyPreviewGravity(self);
}
static void MM2SetPreviewAspectMode(id self, SEL _cmd, NSInteger mode) {
    if (camOrigSetPreviewAspectMode)
        ((void (*)(id, SEL, NSInteger))camOrigSetPreviewAspectMode)
            (self, _cmd, mode);
    MM2ApplyPreviewGravity(self);
}
static void MM2UpdateAspectSublayers(id self, SEL _cmd) {
    if (camOrigUpdateAspectSublayers)
        ((void (*)(id, SEL))camOrigUpdateAspectSublayers)(self, _cmd);
    MM2ApplyPreviewGravity(self);
}
static void MM2VideoPreviewLayout(id self, SEL _cmd) {
    if (camOrigVideoPreviewLayout)
        ((void (*)(id, SEL))camOrigVideoPreviewLayout)(self, _cmd);
    MM2ApplyPreviewGravity(self);
}

// 新增到 CAMViewfinderViewController 的方法(双击手势 target/action 与
// gesture delegate)。delegate=self 需 simultaneous 返回 YES,否则双击
// 会被取景器原有手势吞掉。若该类原本已实现此 delegate 方法,
// MMAddMethod 会失败并保留原实现(不覆盖)。
static void MM2DoubleTap(id self, SEL _cmd, UIGestureRecognizer *gesture) {
    if (!MM2DoubleTapOn()) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    SEL flipSel = NSSelectorFromString(@"_handleFlipButtonReleased:");
    if ([self respondsToSelector:flipSel])
        ((void (*)(id, SEL, id))objc_msgSend)(self, flipSel, nil);
}
static BOOL MM2GestureSimultaneous(id self, SEL _cmd, id gesture, id other) {
    // 只为双击切镜头放行同时识别;关开关/其它手势不改相机仲裁
    if (!MM2DoubleTapOn()) return NO;
    return [gesture isKindOfClass:[UITapGestureRecognizer class]] &&
           ((UITapGestureRecognizer *)gesture).numberOfTapsRequired == 2;
}

static char mm2KeyDoubleTapGesture;
static void MM2EnsureDoubleTap(id vc) {
    if (!MM2DoubleTapOn()) return;
    if (![vc isKindOfClass:[UIViewController class]]) return;
    UIView *view = [(UIViewController *)vc view];
    if (!view) return;
    if (objc_getAssociatedObject(vc, &mm2KeyDoubleTapGesture)) return;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:vc action:NSSelectorFromString(@"mm2DoubleTap:")];
    tap.numberOfTapsRequired = 2;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = (id<UIGestureRecognizerDelegate>)vc;
    [view addGestureRecognizer:tap];
    objc_setAssociatedObject(vc, &mm2KeyDoubleTapGesture, tap,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static int mm2AudioProcess;
// 快门声:AVCapturePhotoSettings -shutterSound 签名未证实。只在
// 方法真实返回 BOOL/char 时才钩;若返回 id/其它标量却按 BOOL 返回,
// 调用方 retain 未定义 x0 会闪退(微信拍照闪退嫌疑)。
static BOOL MM2MethodReturnsBool(Class cls, SEL sel) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) return NO;
    char type[8] = {0};
    method_getReturnType(m, type, sizeof(type));
    return type[0] == 'B' || type[0] == 'c';
}
static BOOL MM2MethodFirstArgBool(Class cls, SEL sel) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m || method_getNumberOfArguments(m) < 3) return NO;
    char type[8] = {0};
    method_getArgumentType(m, 2, type, sizeof(type));
    return type[0] == 'B' || type[0] == 'c';
}
static BOOL MM2ShutterSound(id self, SEL _cmd) {
    MMGateReload(); // 拍照前现读开关,关静音立即恢复不靠缓存
    if (mm2AudioProcess != 2) // CI172 微信内不打日志(隔离变量)
    MM2ProbeLog([NSString stringWithFormat:
        @"shutterSound getter proc=%d mute=%d wx=%d",
        mm2AudioProcess, MM2ShutterMuteOn(), MM2WeChatMuteOn()]);
    // 系统相机走快门独立开关;微信进程(系统相机 UI 内嵌)走微信静音开关
    if (mm2AudioProcess == 2 ? MM2WeChatMuteOn() : MM2ShutterMuteOn())
        return NO;
    if (camOrigShutterSound)
        return ((BOOL (*)(id, SEL))camOrigShutterSound)(self, _cmd);
    return NO;
}
static id MM2ShutterSoundVoid(id self, SEL _cmd) {
    // pscamera 原版 replacement 只有一条 ret(void 空实现,不调 orig)。
    // 真机签名若为 void,旧版 BOOL 守卫会拒绝安装,快门声恒响。
    // CI177:非 BOOL 返回类型未知(void/id/标量),旧版按 void 钩
    // 关静音时调 orig 却丢弃返回值,调用方读 x0 垃圾可能判定
    // 不发声(CI176 gate=0 拍照仍无声嫌疑之一)。改通用 id
    // 返回:关时原样透传 orig 返回值,开时返回 nil/0;真 void
    // 时调用方忽略返回值,无害。
    MMGateReload(); // 拍照前现读开关,关静音立即恢复不靠缓存
    if (mm2AudioProcess != 2)
    MM2ProbeLog([NSString stringWithFormat:
        @"shutterSound(void) proc=%d mute=%d wx=%d",
        mm2AudioProcess, MM2ShutterMuteOn(), MM2WeChatMuteOn()]);
    if (mm2AudioProcess == 2 ? MM2WeChatMuteOn() : MM2ShutterMuteOn())
        return nil;
    if (camOrigShutterSound)
        return ((id (*)(id, SEL))camOrigShutterSound)(self, _cmd);
    return nil;
}
static void MM2InstallShutterSoundHook(void) {
    // 微信崩溃 ips:异常在 CAMPreparePhotoSettingsCommand ->
    // AVCaptureSession isBeingConfigured,点相机即闪退。原版
    // camerafullscreen 微信侧只有 AudioServices/AVAudioPlayer,
    // 无 shutterSound 钩。CI166 撤此钩微信仍闪退、CI167 剥
    // capturePhoto/AVAudioPlayer/探针窗/同步日志后不闪退,故
    // 只读 getter 不是实锤 culprit。微信快门仍响,加回只读
    // getter(void 空实现/BOOL 返回 NO,不改 settings、不打
    // 日志,不触发 prepare 的 isBeingConfigured 异常链);
    // 系统相机照 PSCamera 原版保留。
    Class cls = objc_getClass("AVCapturePhotoSettings");
    SEL sel = NSSelectorFromString(@"shutterSound");
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    char type[8] = {0};
    if (m) method_getReturnType(m, type, sizeof(type));
    if (mm2AudioProcess != 2)
    MM2ProbeLog([NSString stringWithFormat:
        @"install shutterSound cls=%d method=%d retType=%s proc=%d",
        cls != nil, m != NULL, type, mm2AudioProcess]);
    if (!cls || !m) return;
    if (type[0] == 'B' || type[0] == 'c')
        MMSwizzle(cls, sel, (IMP)MM2ShutterSound, &camOrigShutterSound);
    else
        MMSwizzle(cls, sel, (IMP)MM2ShutterSoundVoid, &camOrigShutterSound);
}

#pragma mark camerafullscreen 剩余移植(默认模式/照片裁切/快门与微信静音)

// 打开相机默认模式(原版 ApplyCameraDefaultsIfNeeded):目标 mode
// defaultCaptureMode==1?视频1:照片0,无不干预选项,每次进相机必切;
// 已是目标跳过;device=configuredCaptureDevice(NSInteger,不响应兜底0);
// animated=NO。一次性标志,willAppear/willDisappear/didLoad/回前台重置。
static BOOL mm2DefaultModeApplied;
static void MM2ApplyDefaultMode(id vc) {
    if (!vc || mm2DefaultModeApplied) return;
    mm2DefaultModeApplied = YES; // 调用前置位防 changeToMode 重入
    @try {
        NSInteger target = (MM2NumberValue(@"cameraDefaultCaptureMode") == 1) ? 1 : 0;
        SEL curSel = NSSelectorFromString(@"currentCaptureMode");
        if ([vc respondsToSelector:curSel]) {
            NSInteger cur = ((NSInteger (*)(id, SEL))objc_msgSend)(vc, curSel);
            if (cur == target) return;
        }
        NSInteger device = 0;
        SEL devSel = NSSelectorFromString(@"configuredCaptureDevice");
        if ([vc respondsToSelector:devSel])
            device = ((NSInteger (*)(id, SEL))objc_msgSend)(vc, devSel);
        SEL changeSel = NSSelectorFromString(@"changeToMode:device:animated:");
        if ([vc respondsToSelector:changeSel])
            ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))objc_msgSend)
                (vc, changeSel, target, device, NO);
    } @catch (__unused NSException *e) {}
}
static void MM2ApplyDefaultModeDelayed(id vc, NSTimeInterval delay) {
    if (mm2DefaultModeApplied) return;
    __weak id weakVC = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakVC) MM2ApplyDefaultMode(weakVC);
    });
}

// 照片输出裁切(原版 MaybeCropPhotoData):全屏比例(需全屏相机开)
// 优先于 16:9;居中裁、复制全部 EXIF 属性仅删 PixelWidth/Height、
// 质量1.0 重编码,失败回退原 data。ImageIO 函数自声明+dlopen,
// 不引入链接符号(主 dylib 须能在沙盒进程 dlopen)。
// dlsym 取 ImageIO 函数:不 import 头文件(防类型冲突)、不引入链接符号
typedef void *(*MM2ImgSrcCreateFn)(CFDataRef, CFDictionaryRef);
typedef CGImageRef (*MM2ImgSrcImageFn)(void *, size_t, CFDictionaryRef);
typedef CFDictionaryRef (*MM2ImgSrcPropsFn)(void *, size_t, CFDictionaryRef);
typedef CFStringRef (*MM2ImgSrcTypeFn)(void *);
typedef void *(*MM2ImgDstCreateFn)(CFMutableDataRef, CFStringRef, size_t, CFDictionaryRef);
typedef void (*MM2ImgDstAddFn)(void *, CGImageRef, CFDictionaryRef);
typedef bool (*MM2ImgDstFinalFn)(void *);
static double MM2FullscreenPhotoRatio(void) {
    static double cached;
    if (cached > 0) return cached;
    CGSize s = [UIScreen mainScreen].nativeBounds.size;
    if (s.width < 1 || s.height < 1) s = [UIScreen mainScreen].bounds.size;
    double r = (s.width > 0 && s.height > 0)
        ? MAX(s.width, s.height) / MIN(s.width, s.height) : 2.1667;
    cached = r;
    return r;
}
static NSData *MM2MaybeCropPhotoData(NSData *data, NSURL *url) {
    if (!data || !url) return data;
    double target = 0;
    if (MM2FSPhotoOutputOn() && MM2FullscreenPhotoOn())
        target = MM2FullscreenPhotoRatio();
    else if (MM2Keep169PhotoOn())
        target = 16.0 / 9.0;
    if (target < 1.01) return data;
    NSString *ext = url.pathExtension.lowercaseString;
    if (![@[@"heic", @"heif", @"jpg", @"jpeg"] containsObject:ext])
        return data;
    if (data.length <= 31) return data;
    NSData *result = data;
    void *src = NULL, *dst = NULL;
    CGImageRef image = NULL, cropped = NULL;
    CFDictionaryRef props = NULL;
    @try {
        MM2Dlopen("/System/Library/Frameworks/ImageIO.framework/ImageIO");
        MM2ImgSrcCreateFn srcCreate = (MM2ImgSrcCreateFn)
            dlsym(RTLD_DEFAULT, "CGImageSourceCreateWithData");
        MM2ImgSrcImageFn srcImage = (MM2ImgSrcImageFn)
            dlsym(RTLD_DEFAULT, "CGImageSourceCreateImageAtIndex");
        MM2ImgSrcPropsFn srcProps = (MM2ImgSrcPropsFn)
            dlsym(RTLD_DEFAULT, "CGImageSourceCopyPropertiesAtIndex");
        MM2ImgSrcTypeFn srcType = (MM2ImgSrcTypeFn)
            dlsym(RTLD_DEFAULT, "CGImageSourceGetType");
        MM2ImgDstCreateFn dstCreate = (MM2ImgDstCreateFn)
            dlsym(RTLD_DEFAULT, "CGImageDestinationCreateWithData");
        MM2ImgDstAddFn dstAdd = (MM2ImgDstAddFn)
            dlsym(RTLD_DEFAULT, "CGImageDestinationAddImage");
        MM2ImgDstFinalFn dstFinal = (MM2ImgDstFinalFn)
            dlsym(RTLD_DEFAULT, "CGImageDestinationFinalize");
        if (!srcCreate || !srcImage || !dstCreate || !dstAdd || !dstFinal)
            return data;
        src = srcCreate((__bridge CFDataRef)data, NULL);
        if (!src) return data;
        image = srcImage(src, 0, NULL);
        if (!image) return data;
        size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
        if (w < 32 || h < 32) return data;
        double curRatio = (double)MAX(w, h) / (double)MIN(w, h);
        if (fabs(curRatio - target) < 0.015) return data;
        CGRect rect;
        if ((double)w / (double)h <= target) {
            size_t newH = (size_t)llround((double)w / target);
            if (newH < 32 || newH >= h) return data;
            rect = CGRectMake(0, floor(((double)h - (double)newH) / 2),
                              (CGFloat)w, (CGFloat)newH);
        } else {
            size_t newW = (size_t)llround(target * (double)h);
            if (newW < 32 || newW >= w) return data;
            rect = CGRectMake(floor(((double)w - (double)newW) / 2), 0,
                              (CGFloat)newW, (CGFloat)h);
        }
        cropped = CGImageCreateWithImageInRect(image, rect);
        if (!cropped) return data;
        NSMutableDictionary *newProps = [NSMutableDictionary dictionary];
        props = srcProps ? srcProps(src, 0, NULL) : NULL;
        if (props)
            [newProps addEntriesFromDictionary:(__bridge NSDictionary *)props];
        [newProps removeObjectForKey:@"PixelWidth"];
        [newProps removeObjectForKey:@"PixelHeight"];
        newProps[@"kCGImageDestinationLossyCompressionQuality"] = @1.0;
        CFStringRef type = srcType ? srcType(src) : NULL;
        if (!type) type = CFSTR("public.jpeg");
        NSMutableData *out = [NSMutableData data];
        dst = dstCreate(
            (__bridge CFMutableDataRef)out, type, 1, NULL);
        if (!dst) return data;
        dstAdd(dst, cropped,
                                   (__bridge CFDictionaryRef)newProps);
        if (!dstFinal(dst)) return data;
        if (out.length >= 32) result = out;
    } @catch (__unused NSException *e) {
        result = data;
    } @finally {
        if (cropped) CGImageRelease(cropped);
        if (image) CGImageRelease(image);
        if (props) CFRelease(props);
        if (dst) CFRelease(dst);
        if (src) CFRelease(src);
    }
    return result;
}
static IMP camOrigWriteData, camOrigWriteJPEG;
static BOOL MM2WriteDataToURL(id self, SEL _cmd, NSURL *url, NSData *data,
                              BOOL duringBurst, NSError **error) {
    NSData *newData = MM2MaybeCropPhotoData(data, url);
    if (camOrigWriteData)
        return ((BOOL (*)(id, SEL, NSURL *, NSData *, BOOL, NSError **))
                camOrigWriteData)(self, _cmd, url, newData, duringBurst, error);
    return NO;
}
static BOOL MM2WriteJPEGToURL(id self, SEL _cmd, NSURL *url, NSData *data,
                              id thumbnail, id properties, BOOL duringBurst,
                              NSError **error) {
    NSData *newData = MM2MaybeCropPhotoData(data, url);
    if (camOrigWriteJPEG)
        return ((BOOL (*)(id, SEL, NSURL *, NSData *, id, id, BOOL, NSError **))
                camOrigWriteJPEG)(self, _cmd, url, newData, thumbnail,
                                  properties, duringBurst, error);
    return NO;
}

// 快门/微信静音(原版同一机制):fishhook 钩 AudioToolbox 四个播放
// 函数,SystemSoundID 1108-1120(拍照快门+录像开始/结束)吞掉;
// WithCompletion 版吞后主队列执行 completion 防调用方卡住。
// 微信另登记 CreateSystemSoundID 时路径含 camera/shutter 的自定义
// ID(上限8)并钩 AVAudioPlayer play/playAtTime:。进程判定在安装时
// 定死:1=系统相机(muteShutter 独立开关) 2=微信(微信静音开关,
// 沙盒读不到偏好文件,gate 靠单键 notify state)。
typedef void (^MM2SoundCompletion)(void);
static uint32_t mm2RegisteredSoundIDs[16];
static int mm2RegisteredSoundCount;
static void (*mm2OrigPlaySystemSound)(uint32_t);
static void (*mm2OrigPlaySystemSoundWithCompletion)(uint32_t, MM2SoundCompletion);
static void (*mm2OrigPlayAlertSound)(uint32_t);
static void (*mm2OrigPlayAlertSoundWithCompletion)(uint32_t, MM2SoundCompletion);
static int32_t (*mm2OrigCreateSystemSoundID)(CFURLRef, uint32_t *);
static BOOL MM2SoundIDMuted(uint32_t sid) {
    BOOL inRange = (sid >= 1108 && sid <= 1120);
    BOOL registered = NO;
    for (int i = 0; i < mm2RegisteredSoundCount; i++)
        if (mm2RegisteredSoundIDs[i] == sid) registered = YES;
    // 录像开始/结束声可能是 CreateSystemSoundID 从
    // begin/end_video_record.caf 登记的自定义 ID(>1120),不只
    // 1117/1118;系统相机与微信都认登记表。
    if (mm2AudioProcess == 1)
        return (inRange || registered) && MM2ShutterMuteOn();
    if (mm2AudioProcess == 2)
        return (inRange || registered) && MM2WeChatMuteOn();
    // 3=SpringBoard:录像开始/结束与微信快门提示音可能由系统
    // 代播。CI174 真机完美后用户关「禁用快门提示音」拍照仍无
    // 声:此处旧版任一开关开即吞,微信静音开着就把系统相机
    // 快门也吞了,两开关不独立。现两开关都开才在 SB 吞;只开
    // 一个时靠该进程内钩子静音(相机/微信内 MSHookFunction
    // CI174 均已验证),关掉的那个恢复声音。
    if (mm2AudioProcess == 3)
        return (inRange || registered) &&
               (MM2ShutterMuteOn() && MM2WeChatMuteOn());
    return NO;
}
// fishhook 在 arm64e __auth_got 里存回的 orig 指针带该 GOT 槽位
// discriminator 签名,直接按普通函数指针调用会 ptrauth 认证失败
// 闪退(微信内其它系统声走 orig 时)。调用前 strip 后以 0 重签。
static void *MM2CallableOrig(void *ptr) {
#if __has_feature(ptrauth_calls)
    if (!ptr) return NULL;
    void *stripped = ptrauth_strip(ptr, ptrauth_key_process_independent_code);
    return ptrauth_sign_unauthenticated(
        stripped, ptrauth_key_process_independent_code, 0);
#else
    return ptr;
#endif
}
static void MM2ProbeSoundID(uint32_t sid, const char *fn) {
    if (mm2AudioProcess == 2) return; // 微信回 CI167 最小集:钩内不打日志
    // CI177:1108-1120 每次都记(带两 gate 值),证明关静音时
    // 播放函数在哪个进程被调、muted 是否 0;其余 sid 去重。
    if (sid < 1108 || sid > 1120) {
        static uint32_t seen[32];
        static int seenCount;
        for (int i = 0; i < seenCount; i++) if (seen[i] == sid) return;
        if (seenCount < 32) seen[seenCount++] = sid;
    }
    MM2ProbeLog([NSString stringWithFormat:
        @"sound sid=%u fn=%s proc=%d muted=%d muteGate=%d wxGate=%d",
        sid, fn, mm2AudioProcess, MM2SoundIDMuted(sid),
        MM2ShutterMuteOn(), MM2WeChatMuteOn()]);
}
static void MM2PlaySystemSound(uint32_t sid) {
    if (mm2AudioProcess != 2) MMGateReload();
    MM2ProbeSoundID(sid, "play");
    if (MM2SoundIDMuted(sid)) return;
    void (*orig)(uint32_t) =
        (void (*)(uint32_t))MM2CallableOrig((void *)mm2OrigPlaySystemSound);
    if (orig) orig(sid);
}
static void MM2PlaySystemSoundWithCompletion(uint32_t sid,
                                             MM2SoundCompletion completion) {
    if (mm2AudioProcess != 2) MMGateReload();
    MM2ProbeSoundID(sid, "playWC");
    if (MM2SoundIDMuted(sid)) {
        if (completion)
            dispatch_async(dispatch_get_main_queue(), ^{ completion(); });
        return;
    }
    void (*orig)(uint32_t, MM2SoundCompletion) =
        (void (*)(uint32_t, MM2SoundCompletion))MM2CallableOrig(
            (void *)mm2OrigPlaySystemSoundWithCompletion);
    if (orig) orig(sid, completion);
}
static void MM2PlayAlertSound(uint32_t sid) {
    if (mm2AudioProcess != 2) MMGateReload();
    MM2ProbeSoundID(sid, "alert");
    if (MM2SoundIDMuted(sid)) return;
    void (*orig)(uint32_t) =
        (void (*)(uint32_t))MM2CallableOrig((void *)mm2OrigPlayAlertSound);
    if (orig) orig(sid);
}
static void MM2PlayAlertSoundWithCompletion(uint32_t sid,
                                            MM2SoundCompletion completion) {
    if (mm2AudioProcess != 2) MMGateReload();
    MM2ProbeSoundID(sid, "alertWC");
    if (MM2SoundIDMuted(sid)) {
        if (completion)
            dispatch_async(dispatch_get_main_queue(), ^{ completion(); });
        return;
    }
    void (*orig)(uint32_t, MM2SoundCompletion) =
        (void (*)(uint32_t, MM2SoundCompletion))MM2CallableOrig(
            (void *)mm2OrigPlayAlertSoundWithCompletion);
    if (orig) orig(sid, completion);
}
static int32_t MM2CreateSystemSoundID(CFURLRef url, uint32_t *outID) {
    int32_t (*orig)(CFURLRef, uint32_t *) =
        (int32_t (*)(CFURLRef, uint32_t *))MM2CallableOrig(
            (void *)mm2OrigCreateSystemSoundID);
    int32_t status = orig ? orig(url, outID) : -1;
    BOOL muteOn = (mm2AudioProcess == 1 && MM2ShutterMuteOn()) ||
                  (mm2AudioProcess == 2 && MM2WeChatMuteOn()) ||
                  (mm2AudioProcess == 3 &&
                   (MM2ShutterMuteOn() && MM2WeChatMuteOn()));
    if (muteOn && url && outID && *outID &&
        mm2RegisteredSoundCount < 16) {
        NSString *path = [(__bridge NSURL *)url path].lowercaseString;
        if ([path containsString:@"camera"] ||
            [path containsString:@"shutter"] ||
            [path containsString:@"record"] ||
            [path containsString:@"video"] ||
            [path containsString:@"movie"] ||
            [path containsString:@"begin"] ||
            [path containsString:@"end_"]) {
            BOOL dup = NO;
            for (int i = 0; i < mm2RegisteredSoundCount; i++)
                if (mm2RegisteredSoundIDs[i] == *outID) dup = YES;
            if (!dup) mm2RegisteredSoundIDs[mm2RegisteredSoundCount++] = *outID;
        }
    }
    return status;
}
static BOOL mm2AudioHooksInstalled;
static void MM2InstallAudioMute(int process) {
    mm2AudioProcess = process;
    if (mm2AudioHooksInstalled) return;
    mm2AudioHooksInstalled = YES;
    MM2Dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox");
    struct rebinding rebindings[] = {
        {"AudioServicesPlaySystemSound", (void *)MM2PlaySystemSound,
         (void **)&mm2OrigPlaySystemSound},
        {"AudioServicesPlaySystemSoundWithCompletion",
         (void *)MM2PlaySystemSoundWithCompletion,
         (void **)&mm2OrigPlaySystemSoundWithCompletion},
        {"AudioServicesPlayAlertSound", (void *)MM2PlayAlertSound,
         (void **)&mm2OrigPlayAlertSound},
        {"AudioServicesPlayAlertSoundWithCompletion",
         (void *)MM2PlayAlertSoundWithCompletion,
         (void **)&mm2OrigPlayAlertSoundWithCompletion},
        {"AudioServicesCreateSystemSoundID",
         (void *)MM2CreateSystemSoundID,
         (void **)&mm2OrigCreateSystemSoundID},
    };
    // 原版 camerafullscreen 用 MSHookFunction 内联钩函数本身;
    // fishhook 只改导入方 GOT,CameraUI/微信内部调用吞不到
    // (录像提示音/微信快门仍响、sound sid 日志一行没有)。
    // dlsym 取 MSHookFunction(ElleKit 提供),取不到才 fishhook。
    typedef void (*MM2MSHookFn)(void *, void *, void **);
    // 隔离史:CI167/171 微信 fishhook only 不崩但静音无效(GOT
    // 覆盖不到 CameraUI 内部调用);CI172 单加 shutterSound
    // getter 崩、CI173 单加 AVAudioPlayer 崩——两次 culprit
    // 都是 ObjC 方法 swizzle。CI174 微信只改 MSHookFunction
    // 内联钩 AudioServices 五个 C 函数(含 CreateSystemSoundID
    // 登记),无任何 ObjC 方法钩;原版 camerafullscreen 即此
    // 机制。SpringBoard 代播静音 CI169 起已装、微信仍响,
    // 证明声音在微信进程内播,单靠代播不够。系统相机/
    // SpringBoard 保持 MSHookFunction 不变(已验证勿动)。
    MM2MSHookFn msHook =
        (MM2MSHookFn)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (msHook) {
        struct { const char *name; void *repl; void **orig; } hooks[] = {
            {"AudioServicesPlaySystemSound", (void *)MM2PlaySystemSound,
             (void **)&mm2OrigPlaySystemSound},
            {"AudioServicesPlaySystemSoundWithCompletion",
             (void *)MM2PlaySystemSoundWithCompletion,
             (void **)&mm2OrigPlaySystemSoundWithCompletion},
            {"AudioServicesPlayAlertSound", (void *)MM2PlayAlertSound,
             (void **)&mm2OrigPlayAlertSound},
            {"AudioServicesPlayAlertSoundWithCompletion",
             (void *)MM2PlayAlertSoundWithCompletion,
             (void **)&mm2OrigPlayAlertSoundWithCompletion},
            {"AudioServicesCreateSystemSoundID",
             (void *)MM2CreateSystemSoundID,
             (void **)&mm2OrigCreateSystemSoundID},
        };
        for (unsigned i = 0; i < 5; i++) {
            void *target = dlsym(RTLD_DEFAULT, hooks[i].name);
            if (target) msHook(target, hooks[i].repl, hooks[i].orig);
        }
        MM2ProbeLog([NSString stringWithFormat:
            @"audio MSHookFunction proc=%d orig=%d", process,
            mm2OrigPlaySystemSound != NULL]);
    } else {
        rebind_symbols(rebindings, 5);
        MM2ProbeLog([NSString stringWithFormat:
            @"audio fishhook proc=%d orig=%d", process,
            mm2OrigPlaySystemSound != NULL]);
    }
}
static IMP camOrigAVPlayerPlay, camOrigAVPlayerPlayAtTime;
static BOOL MM2AVPlayerMuted(id self) {
    BOOL muteOn = (mm2AudioProcess == 1 && MM2ShutterMuteOn()) ||
                  (mm2AudioProcess == 2 && MM2WeChatMuteOn());
    if (!muteOn) return NO;
    SEL urlSel = NSSelectorFromString(@"url");
    id url = [self respondsToSelector:urlSel]
        ? ((id (*)(id, SEL))objc_msgSend)(self, urlSel) : nil;
    NSString *path = [url isKindOfClass:[NSURL class]]
        ? [(NSURL *)url path].lowercaseString : nil;
    return [path containsString:@"camera"] ||
           [path containsString:@"shutter"] ||
           [path containsString:@"photo"] ||
           [path containsString:@"capture"] ||
           [path containsString:@"record"] ||
           [path containsString:@"snap"];
}
static BOOL MM2AVPlayerPlay(id self, SEL _cmd);
static BOOL MM2AVPlayerPlayAtTime(id self, SEL _cmd, double time);
static void MM2InstallAVPlayerMute(void) {
    MM2Dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation");
    Class player = objc_getClass("AVAudioPlayer");
    if (player) {
        MMSwizzle(player, NSSelectorFromString(@"play"),
                  (IMP)MM2AVPlayerPlay, &camOrigAVPlayerPlay);
        MMSwizzle(player, NSSelectorFromString(@"playAtTime:"),
                  (IMP)MM2AVPlayerPlayAtTime, &camOrigAVPlayerPlayAtTime);
    }
}
static BOOL MM2AVPlayerPlay(id self, SEL _cmd) {
    if (MM2AVPlayerMuted(self)) return YES;
    return camOrigAVPlayerPlay
        ? ((BOOL (*)(id, SEL))camOrigAVPlayerPlay)(self, _cmd) : NO;
}
static BOOL MM2AVPlayerPlayAtTime(id self, SEL _cmd, double time) {
    if (MM2AVPlayerMuted(self)) return YES;
    return camOrigAVPlayerPlayAtTime
        ? ((BOOL (*)(id, SEL, double))camOrigAVPlayerPlayAtTime)
              (self, _cmd, time) : NO;
}
static IMP camOrigCapturePhoto;
static void MM2CapturePhoto(id self, SEL _cmd, id settings, id delegate) {
    {
        SEL getSel = NSSelectorFromString(@"shutterSound");
        BOOL responds = settings && [settings respondsToSelector:getSel];
        NSString *text = [NSString stringWithFormat:
            @"PROBE capturePhoto proc=%d wx=%d settings=%@ shutterResp=%d boolType=%d",
            mm2AudioProcess, MM2WeChatMuteOn(),
            settings ? NSStringFromClass(object_getClass(settings)) : @"nil",
            responds,
            settings ? MM2MethodReturnsBool(object_getClass(settings), getSel) : NO];
        MM2ProbeLog(text); // 微信内只记日志,不弹探针窗不改 settings
    }
    // setShutterSound: 与 shutterSound 钩同属后加路径,ips 指向
    // preparePhotoSettings 异常,先撤掉保不闪退;静音靠原版
    // AudioServices/AVAudioPlayer,日志确认 capturePhoto 路径后再议。
    if (camOrigCapturePhoto)
        ((void (*)(id, SEL, id, id))camOrigCapturePhoto)
            (self, _cmd, settings, delegate);
}
static void MM2InstallWeChatMute(void) {
    // 微信进程只装拍照静音,不装相机增强钩子(原包过滤器漏微信,
    // 此处按原版代码意图补注入,进程判定隔离其他功能)。
    // CI166 微信仍闪退(ips 与旧版同一 preparePhotoSettings 异常):
    // 剥到最小集后真机不闪退但微信快门仍响:AudioServices 没吞到。
    // 加回 AVAudioPlayer play/playAtTime:(只按 url 路径判定,不打
    // 日志、不碰 capture session/settings,不触发 prepare 异常链);
    // shutterSound/capturePhoto/探针窗仍不装。AudioServices 改
    // dyld 新镜像补绑,覆盖点相机时才加载的 CameraUI/AVFoundation。
    // CI171:微信只装 fishhook AudioServices(CI167 已验证不崩
    // 组合);getter/AVAudioPlayer/MSHookFunction 全部撤出微信,
    // 微信快门可能仍响,不崩优先。
    MM2InstallAudioMute(2);
    // CI172 隔离实锤:只加回 shutterSound getter 微信即崩;
    // CI173 隔离实锤:只加 AVAudioPlayer 微信也崩(新 ips 与
    // 旧版同形 preparePhotoSettings/isBeingConfigured 异常)。
    // 两者都是 ObjC 方法 swizzle,微信内永久撤出。CI174 只
    // MSHookFunction 内联钩 AudioServices C 函数(见
    // MM2InstallAudioMute),探针窗/capturePhoto/getter/
    // AVAudioPlayer 仍不装。崩则 C 内联钩也排除、只剩
    // SpringBoard 代播;不崩无声则静音达成;不崩仍响说明
    // 快门声不走 AudioServices。
}
// 相机内偏好变化即时重布局(控件偏移/全屏开关改后切回相机生效,
// 不等下次进相机);回前台重置默认模式/16:9 一次性标志并重应用。
static void MM2CameraPrefsChanged(CFNotificationCenterRef c, void *o,
                                  CFStringRef n, const void *obj,
                                  CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MMGateReload();
        if (mm2WeakVC) MM2RelayoutCamera(mm2WeakVC);
    });
}
static BOOL mm2CameraObserversInstalled;
static void MM2InstallCameraObservers(void) {
    if (mm2CameraObserversInstalled) return;
    mm2CameraObserversInstalled = YES;
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        MM2CameraPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationWillEnterForegroundNotification
        object:nil queue:[NSOperationQueue mainQueue]
        usingBlock:^(__unused NSNotification *note) {
            mm2Aspect169Applied = NO;
            mm2DefaultModeApplied = NO;
            if (mm2WeakVC) {
                MM2ApplyDefaultModeDelayed(mm2WeakVC, 0.35);
                MM2ApplyAspect169Delayed(mm2WeakVC, 0.4);
                MM2ApplyAspect169Delayed(mm2WeakVC, 0.7);
                MM2RelayoutCameraDelayed(mm2WeakVC, 0.4);
            }
        }];
}

#pragma mark 录制计时毫秒(mode3)

// CAMElapsedTimeView ivar:KVC __startTime(NSDate)/__updateTimer(NSTimer)/
// _timeLabel(UILabel)。键名逐个兜底,写不进 ivar 时退关联对象。
static char mm2KeyElapsedStart, mm2KeyElapsedTimer, mm2KeyElapsedPauseDate, mm2KeyTimerPrevFire;
static NSDate *MM2ElapsedStartDate(id view) {
    id v = MM2KVC(view, @[@"__startTime", @"_startTime", @"startTime"]);
    if ([v isKindOfClass:[NSDate class]]) return v;
    v = objc_getAssociatedObject(view, &mm2KeyElapsedStart);
    return [v isKindOfClass:[NSDate class]] ? v : nil;
}
static void MM2ElapsedSetStartDate(id view, NSDate *date) {
    if (!MM2KVCSet(view, @[@"__startTime", @"_startTime"], date))
        objc_setAssociatedObject(view, &mm2KeyElapsedStart, date,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static NSTimer *MM2ElapsedTimer(id view) {
    id v = MM2KVC(view, @[@"__updateTimer", @"_updateTimer", @"updateTimer"]);
    if ([v isKindOfClass:[NSTimer class]]) return v;
    v = objc_getAssociatedObject(view, &mm2KeyElapsedTimer);
    return [v isKindOfClass:[NSTimer class]] ? v : nil;
}
static void MM2ElapsedSetTimer(id view, NSTimer *timer) {
    if (!MM2KVCSet(view, @[@"__updateTimer", @"_updateTimer"], timer))
        objc_setAssociatedObject(view, &mm2KeyElapsedTimer, timer,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void MM2ElapsedUpdateText(id self, SEL _cmd) {
    if (!MM2ElapsedOn()) {
        if (camOrigElapsedUpdate)
            ((void (*)(id, SEL))camOrigElapsedUpdate)(self, _cmd);
        return;
    }
    @try {
        NSDate *start = MM2ElapsedStartDate(self);
        // 原版 start 为 nil 时也不早退,照样写全宽毫秒文本,胶囊在
        // 首次录像前就按 12 字符定宽。旧版早退留短文本定宽,首次
        // 录像胶囊塌成小红白条,第二次才正常。
        NSTimeInterval elapsed = start
            ? [[NSDate date] timeIntervalSinceDate:start] : 0;
        if (elapsed < 0) elapsed = 0;
        static NSDateFormatter *fmt;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            fmt = [[NSDateFormatter alloc] init];
            fmt.dateFormat = @"HH:mm:ss.SSS";
            fmt.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
            fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        });
        NSString *text = [fmt stringFromDate:
            [NSDate dateWithTimeIntervalSince1970:elapsed]];
        // pscamera 原版:只写 _timeLabel 文本,零布局代码;定宽靠原生
        // _updateForTimer: tick 路径,自加 invalidate 反而打乱首次定宽。
        id label = nil;
        SEL labelSel = NSSelectorFromString(@"_timeLabel");
        if ([self respondsToSelector:labelSel])
            label = ((id (*)(id, SEL))objc_msgSend)(self, labelSel);
        if (!label) label = MM2KVC(self, @[@"_timeLabel", @"__timeLabel"]);
        if (label && [label respondsToSelector:@selector(setText:)]) {
            NSString *old = [label respondsToSelector:@selector(text)]
                ? ((id (*)(id, SEL))objc_msgSend)(label, @selector(text))
                : nil;
            ((void (*)(id, SEL, id))objc_msgSend)(label, @selector(setText:), text);
            // 文本长度变化(短文本->毫秒全宽)时失效 intrinsic 并让
            // 父视图重布局;同长度 tick 不触发,免每毫秒布局抖动。
            if (old.length != text.length) {
                if ([label respondsToSelector:
                        @selector(invalidateIntrinsicContentSize)])
                    ((void (*)(id, SEL))objc_msgSend)
                        (label, @selector(invalidateIntrinsicContentSize));
                if ([self respondsToSelector:
                        @selector(invalidateIntrinsicContentSize)])
                    ((void (*)(id, SEL))objc_msgSend)
                        (self, @selector(invalidateIntrinsicContentSize));
                UIView *sup = [self isKindOfClass:[UIView class]]
                    ? [(UIView *)self superview] : nil;
                [sup setNeedsLayout];
            }
        }
    } @catch (__unused NSException *e) {}
}

// timer 回调:原类 _updateForTimer: 若存在就用它(它内部调 _updateText,
// 已被上面 hook 成毫秒版);不存在则用新增 mm2ElapsedTick: 直调 hook 版。
static void MM2ElapsedTick(id self, SEL _cmd, id timer) {
    MM2ElapsedUpdateText(self, NSSelectorFromString(@"_updateText"));
}
static void MM2ElapsedStartTimer(id self, SEL _cmd) {
    if (!MM2ElapsedOn()) {
        if (camOrigElapsedStart)
            ((void (*)(id, SEL))camOrigElapsedStart)(self, _cmd);
        return;
    }
    @try {
        // pscamera 原版 startTimer:不调 orig、不预刷文本;fireDate=start
        // 立即首发原生 _updateForTimer:,间隔 exp10(-3)=0.001(mode3)。
        [MM2ElapsedTimer(self) invalidate];
        objc_setAssociatedObject(self, &mm2KeyElapsedPauseDate, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSDate *startDate = [NSDate date];
        MM2ElapsedSetStartDate(self, startDate);
        SEL tickSel = NSSelectorFromString(@"_updateForTimer:");
        if (![self respondsToSelector:tickSel])
            tickSel = NSSelectorFromString(@"mm2ElapsedTick:");
        NSTimer *timer = [[NSTimer alloc] initWithFireDate:startDate
                                                  interval:0.001
                                                    target:self
                                                  selector:tickSel
                                                  userInfo:nil
                                                   repeats:YES];
        // pscamera 原版顺序:先写 __updateTimer 再 addTimer
        MM2ElapsedSetTimer(self, timer);
        // 同步写一次全宽文本,首帧胶囊即按毫秒宽度显示,不等首 tick
        MM2ElapsedUpdateText(self, NSSelectorFromString(@"_updateText"));
        NSRunLoop *loop = [NSRunLoop mainRunLoop];
        [loop addTimer:timer forMode:NSDefaultRunLoopMode];
        [loop addTimer:timer forMode:UITrackingRunLoopMode];
    } @catch (__unused NSException *e) {}
}
// pscamera 原版 updateUI:recording:(0x5b30 新增方法):只改颜色。
// badge 外观:_backgroundView tint 暂停黄/录制红/结束透明;
// 非 badge:_timeLabel 文字色 + _recordingImageView/_backgroundView
// 用 _flatImageWithColor: 换图。当前版此前没加此方法,暂停/结束
// 颜色复位一直是 no-op。
static void MM2ElapsedUpdateUI(id self, SEL _cmd, BOOL paused, BOOL recording) {
    @try {
        BOOL badge = NO;
        SEL badgeSel = NSSelectorFromString(@"usingBadgeAppearance");
        if ([self respondsToSelector:badgeSel])
            badge = ((BOOL (*)(id, SEL))objc_msgSend)(self, badgeSel);
        id bg = MM2KVC(self, @[@"_backgroundView", @"backgroundView"]);
        id label = MM2KVC(self, @[@"_timeLabel", @"timeLabel"]);
        UIColor *color = paused ? [UIColor systemYellowColor]
            : (recording ? [UIColor systemRedColor] : [UIColor clearColor]);
        if (badge) {
            if ([bg isKindOfClass:[UIView class]])
                ((UIView *)bg).tintColor = color;
            return;
        }
        UIColor *textColor = paused ? [UIColor systemYellowColor]
            : [UIColor whiteColor];
        if (label && [label respondsToSelector:@selector(setTextColor:)])
            ((void (*)(id, SEL, id))objc_msgSend)
                (label, @selector(setTextColor:), textColor);
        SEL flatSel = NSSelectorFromString(@"_flatImageWithColor:");
        for (id host in @[MM2KVC(self, @[@"_recordingImageView",
                                         @"recordingImageView"]) ?: [NSNull null],
                          bg ?: [NSNull null]]) {
            if (host == [NSNull null]) continue;
            id img = nil;
            @try {
                if ([host respondsToSelector:flatSel])
                    img = ((id (*)(id, SEL, id))objc_msgSend)(host, flatSel, color);
            } @catch (__unused NSException *e) {}
            if (img && [host respondsToSelector:@selector(setImage:)])
                ((void (*)(id, SEL, id))objc_msgSend)
                    (host, @selector(setImage:), img);
        }
    } @catch (__unused NSException *e) {}
}
// pscamera 原版 endTimer(0x5de8):timer=nil 时什么都不做、连 orig
// 都不调(首次录制前原生复位被吞,避免文本/帧被压回短宽);非 nil
// 清暂停 assoc -> updateUI:NO recording:NO -> orig。
static void MM2ElapsedStopTimer(id self, SEL _cmd) {
    if (MM2ElapsedOn()) {
        NSTimer *timer = nil;
        @try { timer = MM2ElapsedTimer(self); } @catch (__unused NSException *e) {}
        if (!timer) return;
        @try {
            objc_setAssociatedObject(timer, &mm2KeyElapsedPauseDate, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(timer, &mm2KeyTimerPrevFire, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            SEL uiSel = NSSelectorFromString(@"updateUI:recording:");
            if ([self respondsToSelector:uiSel])
                ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)
                    (self, uiSel, NO, NO);
        } @catch (__unused NSException *e) {}
    }
    if (camOrigElapsedStop)
        ((void (*)(id, SEL))camOrigElapsedStop)(self, _cmd);
}
// 新增 pauseTimer/resumeTimer(录制暂停按钮联动计时):
// pause 冻结 fireDate 并记暂停时刻;resume 平移 __startTime 扣除暂停时长。
static void MM2ElapsedPauseTimer(id self, SEL _cmd) {
    @try {
        NSTimer *timer = MM2ElapsedTimer(self);
        if (!timer) return; // 原版:timer nil 无操作
        objc_setAssociatedObject(timer, &mm2KeyElapsedPauseDate, [NSDate date],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(timer, &mm2KeyTimerPrevFire, timer.fireDate,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        timer.fireDate = [NSDate distantFuture];
    } @catch (__unused NSException *e) {}
}
static void MM2ElapsedResumeTimer(id self, SEL _cmd) {
    @try {
        NSTimer *timer = MM2ElapsedTimer(self);
        NSDate *pausedAt = timer ? objc_getAssociatedObject(timer,
                                                    &mm2KeyElapsedPauseDate) : nil;
        if (!timer || !pausedAt) return;
        NSDate *prevFire = objc_getAssociatedObject(timer, &mm2KeyTimerPrevFire);
        objc_setAssociatedObject(timer, &mm2KeyElapsedPauseDate, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(timer, &mm2KeyTimerPrevFire, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSTimeInterval paused = -[pausedAt timeIntervalSinceNow];
        NSDate *start = MM2ElapsedStartDate(self);
        if (start)
            MM2ElapsedSetStartDate(self,
                [start dateByAddingTimeInterval:paused]);
        timer.fireDate = prevFire
            ? [prevFire dateByAddingTimeInterval:paused] : [NSDate date];
    } @catch (__unused NSException *e) {}
}

#pragma mark 录制快速手电

// flag 期间:CUCaptureController isCapturingVideo 假报 NO,
// _handleUserChangedToFlashMode: 的 mode 2 改 1(原包机制)。
static BOOL mm2FlashFlag;
static NSInteger mm2FlashFlagDepth;
static void MM2FlashFlagEnter(void) {
    mm2FlashFlagDepth++;
    mm2FlashFlag = YES;
}
static void MM2FlashFlagExit(void) {
    if (--mm2FlashFlagDepth <= 0) {
        mm2FlashFlagDepth = 0;
        mm2FlashFlag = NO;
    }
}

static void MM2EnsurePauseButton(id self, SEL _cmd);
static void MM2SyncPauseButton(id vc);
static void MM2EnsureTapConfigGesture(id vc);
static void MM2RelayoutCameraDelayed(id vc, NSTimeInterval delay);
static void MM2StartCapturing(id self, SEL _cmd, id request) {
    MMGateReload(); // 录像开始声在 orig 内触发,先刷新静音开关
    MM2InstallAudioMute(1);
    if (camOrigStartCapturing)
        ((void (*)(id, SEL, id))camOrigStartCapturing)(self, _cmd, request);
    MM2RelayoutCameraDelayed(self, 0.1);
    MM2RelayoutCameraDelayed(self, 0.35);
    if (MM2PauseOn()) {
        MM2EnsurePauseButton(self, _cmd);
        // 录制刚开始 isCapturingVideo 可能还没翻转,延迟再同步一次。
        __weak id weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (weakSelf) MM2SyncPauseButton(weakSelf);
            });
    }
    if (!MM2TorchOn() || !MM2FlashPredicate(self, nil)) return;
    @try {
        id flashButton = MM2KVC(self, @[@"flashButton", @"_flashButton"]);
        SEL sel = NSSelectorFromString(@"setAllowsAutomaticFlash:");
        if (flashButton && [flashButton respondsToSelector:sel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(flashButton, sel, NO);
        else if (flashButton)
            MM2KVCSet(flashButton, @[@"allowsAutomaticFlash"], @NO);
    } @catch (__unused NSException *e) {}
}
static BOOL MM2ShouldShowIndicator(id self, SEL _cmd, NSInteger type, id config) {
    if (MM2TorchOn() && type == 0 && MM2FlashPredicate(self, config)) {
        BOOL found = NO;
        if (MM2IsRecording(self, &found) && found) return YES;
    }
    if (camOrigShouldShowInd)
        return ((BOOL (*)(id, SEL, NSInteger, id))camOrigShouldShowInd)
            (self, _cmd, type, config);
    return NO;
}
static BOOL MM2ShouldHideFlash(id self, SEL _cmd, id config) {
    if (MM2TorchOn() && MM2FlashPredicate(self, config)) {
        BOOL found = NO;
        if (MM2IsRecording(self, &found) && found) return NO;
    }
    if (camOrigShouldHideFlash)
        return ((BOOL (*)(id, SEL, id))camOrigShouldHideFlash)
            (self, _cmd, config);
    return NO;
}
static void MM2UpdateTopBar(id self, SEL _cmd, id config, BOOL capturing,
                            BOOL animated) {
    // 谓词内把 capturing 改 NO,顶栏不进入录制态从而保留手电入口。
    if (MM2TorchOn() && MM2FlashPredicate(self, config)) capturing = NO;
    if (camOrigUpdateTopBar)
        ((void (*)(id, SEL, id, BOOL, BOOL))camOrigUpdateTopBar)
            (self, _cmd, config, capturing, animated);
}
static void MM2HandleFlashIndicator(id self, SEL _cmd) {
    if (!MM2TorchOn()) {
        if (camOrigHandleFlashInd)
            ((void (*)(id, SEL))camOrigHandleFlashInd)(self, _cmd);
        return;
    }
    MM2FlashFlagEnter();
    if (camOrigHandleFlashInd)
        ((void (*)(id, SEL))camOrigHandleFlashInd)(self, _cmd);
    MM2FlashFlagExit();
}
static void MM2UpdateTorch(id self, SEL _cmd, NSInteger mode) {
    if (!MM2TorchOn()) {
        if (camOrigUpdateTorch)
            ((void (*)(id, SEL, NSInteger))camOrigUpdateTorch)
                (self, _cmd, mode);
        return;
    }
    MM2FlashFlagEnter();
    if (camOrigUpdateTorch)
        ((void (*)(id, SEL, NSInteger))camOrigUpdateTorch)(self, _cmd, mode);
    MM2FlashFlagExit();
}
static void MM2UserFlashMode(id self, SEL _cmd, NSInteger mode) {
    if (MM2TorchOn() && mode == 2 && mm2FlashFlag) mode = 1;
    if (camOrigUserFlashMode)
        ((void (*)(id, SEL, NSInteger))camOrigUserFlashMode)
            (self, _cmd, mode);
}
static BOOL MM2IsCapturingVideo(id self, SEL _cmd) {
    if (MM2TorchOn() && mm2FlashFlag) return NO;
    if (camOrigIsCapturing)
        return ((BOOL (*)(id, SEL))camOrigIsCapturing)(self, _cmd);
    return NO;
}

#pragma mark 录制暂停按钮

// movieFileOutput 探针:captureEngine/controller KVC 链两层,@try 兜底。
static id MM2MovieFileOutput(id vc) {
    NSArray<NSString *> *outKeys = @[@"movieFileOutput", @"_movieFileOutput",
                                     @"movieOutput", @"_movieOutput"];
    id out = MM2KVC(vc, outKeys);
    if (out) return out;
    id engine = MM2KVC(vc, @[@"_captureEngine", @"captureEngine",
                              @"_captureController", @"captureController"]);
    if (engine) {
        out = MM2KVC(engine, outKeys);
        if (out) return out;
        id inner = MM2KVC(engine, @[@"_captureEngine", @"captureEngine",
                                    @"_engine", @"engine"]);
        if (inner) return MM2KVC(inner, outKeys);
    }
    return nil;
}
static BOOL MM2RecordingPaused(id vc, BOOL *found) {
    if (found) *found = NO;
    id out = MM2MovieFileOutput(vc);
    if (!out) return NO;
    BOOL f = NO;
    BOOL v = MM2CallBool(out, NSSelectorFromString(@"isRecordingPaused"), &f);
    if (f) { if (found) *found = YES; return v; }
    v = MM2KVCBool(out, @[@"isRecordingPaused", @"recordingPaused"], &f);
    if (found) *found = f;
    return v;
}
static id MM2ElapsedView(id vc) {
    return MM2KVC(vc, @[@"elapsedTimeView", @"_elapsedTimeView",
                        @"recordingTimeView", @"_recordingTimeView",
                        @"elapsedView", @"_elapsedView"]);
}

static char mm2KeyPauseButton;
// 原版机制(逆向 com.sini921.pscamera 0.0.1-6):暂停按钮是
// CUShutterButton smallShutterButton,嵌进 CAMDynamicShutterControl,
// 由 _createVideoControlsIfNecessary 创建、updateControlVisibility/
// _showControls/_hideControls 同步显隐,点按走
// handlePauseResumeDuringVideoButtonPressed: -> _captureController
// -> _captureEngine -> movieFileOutput pause/resumeRecording +
// _elapsedTimeView pause/resumeTimer。自绘 UIButton 挂 VC view +
// 猜输出对象是旧版暂停无效根因,此处照原版重写。
static id MM2PauseButtonOf(id obj) {
    return objc_getAssociatedObject(obj, &mm2KeyPauseButton);
}
static void MM2SetPauseButtonOf(id obj, id button) {
    objc_setAssociatedObject(obj, &mm2KeyPauseButton, button,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static id MM2PauseButtonGetter(id self, SEL _cmd) {
    return MM2PauseButtonOf(self);
}
static void MM2PauseButtonSetter(id self, SEL _cmd, id button) {
    MM2SetPauseButtonOf(self, button);
}
static id MM2DynamicShutterControl(id vc) {
    id control = MM2KVC(vc, @[@"_dynamicShutterControl",
                              @"dynamicShutterControl"]);
    if (control) return control;
    id bottomBar = MM2KVC(vc, @[@"bottomBar", @"_bottomBar"]);
    if (bottomBar)
        return MM2KVC(bottomBar, @[@"dynamicShutterControl",
                                   @"_dynamicShutterControl"]);
    return nil;
}
extern CGRect UIRectIntegralWithScale(CGRect rect, CGFloat scale);
// 原版布局(pscamera 逆向):bottomBar layoutSubviews 与
// CAMDynamicShutterControl layoutSubviews 内按 intrinsicContentSize
// 对齐快门 alignmentRect 中心 Y;dynamic 宿主靠左 15,bottomBar 靠右
// 15(_shouldReverseLayoutDirection 时靠左);竖条布局 47x47 居中
// 距底 126。旧版猜右侧按钮镜像导致前后摄位置错/跳动,已删。
static UIView *MM2FindShutterView(UIView *view, UIView *exclude) {
    for (UIView *sub in view.subviews) {
        if (sub == exclude) continue;
        NSString *name = NSStringFromClass([sub class]);
        if (([name containsString:@"DynamicShutter"] ||
             [name containsString:@"ShutterButton"]) &&
            CGRectGetHeight(sub.bounds) >= 40.0)
            return sub;
        UIView *found = MM2FindShutterView(sub, exclude);
        if (found) return found;
    }
    return nil;
}
static void MM2LayoutPauseInHost(UIView *host, UIView *shutter, BOOL leftSide) {
    UIView *button = MM2PauseButtonOf(host);
    if (![button isKindOfClass:[UIView class]] || button.superview != host)
        return;
    @try {
        Class barCls = objc_getClass("CAMBottomBar");
        if (barCls && [host isKindOfClass:barCls]) {
            BOOL vertical = NO;
            SEL styleSel = NSSelectorFromString(@"layoutStyle");
            SEL wantsStyle = NSSelectorFromString(
                @"wantsVerticalBarForLayoutStyle:");
            SEL wantsTrait = NSSelectorFromString(
                @"wantsVerticalBarForTraitCollection:");
            if ([host respondsToSelector:styleSel] &&
                [barCls respondsToSelector:wantsStyle]) {
                NSInteger style = ((NSInteger (*)(id, SEL))objc_msgSend)
                    (host, styleSel);
                vertical = ((BOOL (*)(id, SEL, NSInteger))objc_msgSend)
                    (barCls, wantsStyle, style);
            } else if ([barCls respondsToSelector:wantsTrait]) {
                vertical = ((BOOL (*)(id, SEL, id))objc_msgSend)
                    (barCls, wantsTrait, host.traitCollection);
            }
            if (vertical) {
                button.frame = CGRectMake(
                    CGRectGetWidth(host.frame) * 0.5 - 23.5,
                    CGRectGetMaxY(host.frame) - 126.0, 47.0, 47.0);
                [host bringSubviewToFront:button];
                return;
            }
        }
        CGSize size = button.intrinsicContentSize;
        if (size.width <= 0 || size.height <= 0) size = CGSizeMake(47, 47);
        CGFloat scale = host.traitCollection.displayScale;
        if (scale <= 0) scale = [UIScreen mainScreen].scale;
        size = UIRectIntegralWithScale(
            CGRectMake(0, 0, size.width, size.height), scale).size;
        CGFloat midY = CGRectGetMidY(host.bounds);
        if (shutter) {
            CGRect sf = shutter.frame;
            SEL alignSel = NSSelectorFromString(@"alignmentRectForFrame:");
            if ([shutter respondsToSelector:alignSel])
                sf = ((CGRect (*)(id, SEL, CGRect))objc_msgSend)
                    (shutter, alignSel, sf);
            if (shutter.superview && shutter.superview != host)
                sf = [shutter.superview convertRect:sf toView:host];
            if (CGRectGetHeight(sf) > 0) midY = CGRectGetMidY(sf);
        }
        CGFloat y = round((midY - size.height * 0.5) * scale) / scale;
        BOOL reverse = NO;
        SEL revSel = NSSelectorFromString(@"_shouldReverseLayoutDirection");
        if ([host respondsToSelector:revSel])
            reverse = ((BOOL (*)(id, SEL))objc_msgSend)(host, revSel);
        CGFloat x = (reverse || leftSide)
            ? CGRectGetMinX(host.bounds) + 15.0
            : CGRectGetMaxX(host.bounds) - size.width - 15.0;
        SEL insetSel = NSSelectorFromString(@"setTappableEdgeInsets:");
        if ([button respondsToSelector:insetSel])
            ((void (*)(id, SEL, UIEdgeInsets))objc_msgSend)(
                button, insetSel, UIEdgeInsetsMake(20, 20, 20, 20));
        CGRect frame = CGRectMake(x, y, size.width, size.height);
        SEL frameSel = NSSelectorFromString(@"frameForAlignmentRect:");
        if ([button respondsToSelector:frameSel])
            frame = ((CGRect (*)(id, SEL, CGRect))objc_msgSend)
                (button, frameSel, frame);
        button.frame = frame;
        button.userInteractionEnabled = YES;
        [host bringSubviewToFront:button];
    } @catch (__unused NSException *e) {}
}
static void MM2LayoutPauseButton(id control) {
    if (![control isKindOfClass:[UIView class]]) return;
    UIView *host = (UIView *)control;
    Class dynCls = objc_getClass("CAMDynamicShutterControl");
    if (dynCls && [host isKindOfClass:dynCls]) {
        UIView *shutter = MM2KVCView(host, @[@"_centerOuterView",
                                             @"centerOuterView"]);
        MM2LayoutPauseInHost(host, shutter, YES);
        return;
    }
    UIView *shutter = MM2KVCView(host, @[@"shutterButton", @"_shutterButton"]);
    if (!shutter) shutter = MM2FindShutterView(host, MM2PauseButtonOf(host));
    MM2LayoutPauseInHost(host, shutter, NO);
}
static id MM2BottomBar(id vc) {
    id viewfinder = MM2KVC(vc, @[@"viewfinderView", @"_viewfinderView"]);
    id bar = viewfinder ? MM2KVC(viewfinder, @[@"bottomBar", @"_bottomBar"])
                        : nil;
    if (!bar) bar = MM2KVC(vc, @[@"bottomBar", @"_bottomBar"]);
    return bar;
}
// 原版 _updatePauseResumeDuringVideoButton:(!paused):
// 录制中 pause 图标显示、_innerView 隐藏;暂停时反之(inner 为播放态)。
static void MM2UpdatePauseButtonState(UIView *button, BOOL paused) {
    if (!button) return;
    UIView *icon = [button viewWithTag:2024];
    if (icon) icon.hidden = paused;
    id inner = MM2KVC(button, @[@"_innerView", @"innerView"]);
    if ([inner isKindOfClass:[UIView class]])
        ((UIView *)inner).hidden = !paused;
}
static void MM2SyncPauseButton(id vc); // 前置声明
static void MM2EnsurePauseButton(id self, SEL _cmd) {
    if (!MM2PauseOn()) return;
    if (![self isKindOfClass:[UIViewController class]]) return;
    @try {
        UIView *button = MM2PauseButtonOf(self);
        if (!button) {
            // 原版:CUShutterButton smallShutterButtonWithLayoutStyle:
            // (无则 smallShutterButton),pause.fill 24pt 白色图标 tag2024,
            // _innerView 先隐藏,setMode:1,exclusiveTouch。
            NSInteger layoutStyle = 1;
            SEL styleSel = NSSelectorFromString(@"_layoutStyle");
            if ([self respondsToSelector:styleSel])
                layoutStyle = ((NSInteger (*)(id, SEL))objc_msgSend)
                    (self, styleSel);
            Class shutterCls = objc_getClass("CUShutterButton");
            SEL withStyle = NSSelectorFromString(
                @"smallShutterButtonWithLayoutStyle:");
            SEL plain = NSSelectorFromString(@"smallShutterButton");
            if (shutterCls && [shutterCls respondsToSelector:withStyle])
                button = ((id (*)(id, SEL, NSInteger))objc_msgSend)
                    (shutterCls, withStyle, layoutStyle);
            else if (shutterCls && [shutterCls respondsToSelector:plain])
                button = ((id (*)(id, SEL))objc_msgSend)(shutterCls, plain);
            if (![button isKindOfClass:[UIView class]]) {
                UIButton *fallback = [UIButton buttonWithType:
                    UIButtonTypeCustom];
                fallback.backgroundColor = [UIColor clearColor];
                fallback.layer.borderColor = [UIColor whiteColor].CGColor;
                fallback.layer.borderWidth = 4.0;
                fallback.layer.cornerRadius = 23.5;
                button = fallback;
            }
            UIImageSymbolConfiguration *cfg =
                [UIImageSymbolConfiguration
                    configurationWithPointSize:24.0];
            UIImageView *icon = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"pause.fill"
                        withConfiguration:cfg]];
            icon.tintColor = [UIColor whiteColor];
            icon.contentMode = UIViewContentModeCenter;
            icon.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                    UIViewAutoresizingFlexibleHeight;
            icon.tag = 2024;
            id inner = MM2KVC(button, @[@"_innerView", @"innerView"]);
            icon.frame = [inner isKindOfClass:[UIView class]]
                ? ((UIView *)inner).bounds : button.bounds;
            [button addSubview:icon];
            if ([inner isKindOfClass:[UIView class]])
                ((UIView *)inner).hidden = YES;
            SEL modeSel = NSSelectorFromString(@"setMode:");
            if ([button respondsToSelector:modeSel])
                ((void (*)(id, SEL, NSInteger))objc_msgSend)
                    (button, modeSel, 1);
            button.userInteractionEnabled = YES;
            if ([button isKindOfClass:[UIControl class]]) {
                ((UIControl *)button).exclusiveTouch = YES;
                [(UIControl *)button addTarget:self
                    action:NSSelectorFromString(
                        @"handlePauseResumeDuringVideoButtonPressed:")
                    forControlEvents:UIControlEventTouchUpInside];
            }
            // CUShutterButton 自身触摸处理可能吞掉 UIControl 事件:
            // 再挂点按手势兜底,handler 内防抖防双触发翻两次。
            UITapGestureRecognizer *ptap = [[UITapGestureRecognizer alloc]
                initWithTarget:self
                        action:NSSelectorFromString(@"mm2PauseButtonTapped:")];
            ptap.cancelsTouchesInView = NO;
            ptap.delaysTouchesBegan = NO;
            ptap.delaysTouchesEnded = NO;
            [button addGestureRecognizer:ptap];
            MM2SetPauseButtonOf(self, button);
            SEL setBtn = NSSelectorFromString(
                @"set_pauseResumeDuringVideoButton:");
            if ([self respondsToSelector:setBtn])
                ((void (*)(id, SEL, id))objc_msgSend)(self, setBtn, button);
        }
        // 原版嵌法:layoutStyle==2 不嵌;isEmulatingImagePicker 时不嵌;
        // _shouldCreateAndEmbedControls==NO 嵌 dynamicShutterControl,
        // 否则嵌 viewfinderView.bottomBar。前后摄切换后重嵌+立即布局,
        // 不留旧宿主/旧 frame(跳动根因)。
        NSInteger layoutStyle = 1;
        SEL styleSel = NSSelectorFromString(@"_layoutStyle");
        if ([self respondsToSelector:styleSel])
            layoutStyle = ((NSInteger (*)(id, SEL))objc_msgSend)
                (self, styleSel);
        BOOL embed = layoutStyle != 2;
        SEL pickerSel = NSSelectorFromString(@"isEmulatingImagePicker");
        if (embed && [self respondsToSelector:pickerSel] &&
            ((BOOL (*)(id, SEL))objc_msgSend)(self, pickerSel))
            embed = NO;
        id hostObj = nil;
        SEL embedSel = NSSelectorFromString(
            @"_shouldCreateAndEmbedControls");
        if ([self respondsToSelector:embedSel] &&
            !((BOOL (*)(id, SEL))objc_msgSend)(self, embedSel))
            hostObj = MM2DynamicShutterControl(self);
        else
            hostObj = MM2BottomBar(self);
        if (![hostObj isKindOfClass:[UIView class]])
            hostObj = MM2DynamicShutterControl(self);
        if (![hostObj isKindOfClass:[UIView class]])
            hostObj = MM2BottomBar(self);
        if (embed && [hostObj isKindOfClass:[UIView class]]) {
            UIView *host = (UIView *)hostObj;
            UIView *old = MM2PauseButtonOf(host);
            if (old && old != button) [old removeFromSuperview];
            SEL setHostBtn = NSSelectorFromString(
                @"setPauseResumeDuringVideoButton:");
            if ([host respondsToSelector:setHostBtn])
                ((void (*)(id, SEL, id))objc_msgSend)
                    (host, setHostBtn, button);
            MM2SetPauseButtonOf(host, button);
            if (button.superview != host) [host addSubview:button];
            MM2LayoutPauseButton(host);
            [host setNeedsLayout];
        } else if (button.superview) {
            [button removeFromSuperview];
        }
        MM2SyncPauseButton(self);
    } @catch (__unused NSException *e) {}
}
// 同步显隐与状态:录制/暂停中显示;图标状态照原版 inner/icon 互斥。
static void MM2SyncPauseButton(id vc) {
    UIView *button = MM2PauseButtonOf(vc);
    if (!button) return;
    if (!MM2PauseOn()) { button.hidden = YES; button.alpha = 0; return; }
    BOOL recFound = NO;
    BOOL recording = MM2IsRecording(vc, &recFound);
    BOOL pausedFound = NO;
    BOOL paused = MM2RecordingPaused(vc, &pausedFound);
    BOOL show = recFound ? (recording || paused) : paused;
    button.hidden = !show;
    button.alpha = show ? 1.0 : 0.0;
    MM2UpdatePauseButtonState(button, paused);
    if (button.superview) MM2LayoutPauseButton(button.superview);
}
static void MM2SyncPauseButtonIMP(id self, SEL _cmd) {
    // 原版签名 _updatePauseResumeDuringVideoButton:(BOOL),BOOL 在 x2;
    // 此 IMP 无参声明会丢弃该参数,状态以真实 paused 为准同步。
    MM2SyncPauseButton(self);
}
// 原版点按:_captureController(isCapturingCTMVideo/isCapturingVideo
// 守卫)-> _captureEngine -> movieFileOutput;elapsed updateUI:recording:、
// 快门内圈色(暂停黄/恢复原色)、_updatePauseResume(!paused)、
// pause/resumeTimer + pause/resumeRecording。
static void MM2PauseButtonTapped(id self, SEL _cmd, id sender) {
    if (!MM2PauseOn()) return;
    static NSTimeInterval mm2LastPauseTap;
    NSTimeInterval nowTap = [NSDate date].timeIntervalSince1970;
    // 只去重同一次触摸的手势+UIControl 双触发(间隔毫秒级);
    // 旧版0.45s且失败也记时,快速暂停/继续或首点失败后重点被吞=偶尔无效
    if (nowTap - mm2LastPauseTap < 0.2) return;
    @try {
        id controller = MM2KVC(self, @[@"_captureController",
                                       @"captureController"]);
        BOOL f = NO;
        if (controller &&
            MM2CallBool(controller,
                        NSSelectorFromString(@"isCapturingCTMVideo"), &f) && f)
            return;
        f = NO;
        BOOL capturing = controller &&
            MM2CallBool(controller,
                        NSSelectorFromString(@"isCapturingVideo"), &f);
        id engine = controller
            ? MM2KVC(controller, @[@"_captureEngine", @"captureEngine"])
            : nil;
        id out = engine ? MM2KVC(engine, @[@"movieFileOutput",
                                           @"_movieFileOutput"]) : nil;
        if (!out && controller)
            out = MM2KVC(controller, @[@"movieFileOutput", @"_movieFileOutput"]);
        SEL pauseSel = NSSelectorFromString(@"pauseRecording");
        SEL resumeSel = NSSelectorFromString(@"resumeRecording");
        if (!out || ![out respondsToSelector:pauseSel] ||
            ![out respondsToSelector:resumeSel])
            out = MM2MovieFileOutput(self);
        if (!out) return;
        BOOL pausedFound = NO;
        BOOL paused = MM2CallBool(out,
            NSSelectorFromString(@"isRecordingPaused"), &pausedFound);
        if (!pausedFound) {
            BOOL pf = NO;
            paused = MM2RecordingPaused(self, &pf);
        }
        (void)f; (void)capturing; // 不以 isCapturingVideo 门控:暂停态/探针误报会吞点按
        id elapsed = MM2ElapsedView(self);
        if (!elapsed)
            elapsed = MM2KVC([(UIViewController *)self view],
                             @[@"_elapsedTimeView", @"elapsedTimeView"]);
        SEL updateSel = NSSelectorFromString(@"updateUI:recording:");
        if (elapsed && [elapsed respondsToSelector:updateSel])
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)
                (elapsed, updateSel, !paused, YES);
        // 快门内圈色:暂停 systemYellow,恢复 _innerCircleColorForMode:
        // spinning:(无则 _colorForMode:)。
        id shutter = MM2KVC(self, @[@"shutterButton", @"_shutterButton"]);
        if (!shutter) {
            id bar = MM2BottomBar(self);
            if ([bar isKindOfClass:[UIView class]])
                shutter = MM2KVC(bar, @[@"shutterButton", @"_shutterButton"]);
        }
        id inner = shutter ? MM2KVC(shutter, @[@"_innerView", @"innerView"])
                           : nil;
        if ([inner isKindOfClass:[UIView class]]) {
            UIColor *color = nil;
            if (!paused) {
                color = [UIColor systemYellowColor];
            } else {
                SEL cSel = NSSelectorFromString(
                    @"_innerCircleColorForMode:spinning:");
                SEL cSel2 = NSSelectorFromString(@"_colorForMode:");
                BOOL mf = NO;
                NSInteger mode = MM2KVCInt(self,
                    @[@"_currentMode", @"currentMode"], &mf);
                if ([self respondsToSelector:cSel])
                    color = ((id (*)(id, SEL, NSInteger, BOOL))objc_msgSend)
                        (self, cSel, mode, NO);
                else if ([self respondsToSelector:cSel2])
                    color = ((id (*)(id, SEL, NSInteger))objc_msgSend)
                        (self, cSel2, mode);
            }
            if ([color isKindOfClass:[UIColor class]])
                ((UIView *)inner).layer.backgroundColor = color.CGColor;
        }
        UIView *button = MM2PauseButtonOf(self);
        MM2UpdatePauseButtonState(button, !paused);
        if (paused) {
            SEL tSel = NSSelectorFromString(@"resumeTimer");
            if (elapsed && [elapsed respondsToSelector:tSel])
                ((void (*)(id, SEL))objc_msgSend)(elapsed, tSel);
            if ([out respondsToSelector:resumeSel])
                ((void (*)(id, SEL))objc_msgSend)(out, resumeSel);
        } else {
            SEL tSel = NSSelectorFromString(@"pauseTimer");
            if (elapsed && [elapsed respondsToSelector:tSel])
                ((void (*)(id, SEL))objc_msgSend)(elapsed, tSel);
            if ([out respondsToSelector:pauseSel])
                ((void (*)(id, SEL))objc_msgSend)(out, pauseSel);
        }
        mm2LastPauseTap = [NSDate date].timeIntervalSince1970;
        if (button) { button.hidden = NO; button.alpha = 1.0; }
        // 校验真实状态:探针误读时首调可能调反(resume当pause),0.3s后纠正一次
        __weak id weakSelf = self; __weak id weakOut = out;
        BOOL intendedPaused = !paused;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            id o = weakOut; if (!o || !weakSelf) return;
            BOOL pf2 = NO;
            BOOL actual = MM2CallBool(o, NSSelectorFromString(@"isRecordingPaused"), &pf2);
            if (!pf2 || actual == intendedPaused) return;
            SEL fix = NSSelectorFromString(intendedPaused ? @"pauseRecording" : @"resumeRecording");
            if ([o respondsToSelector:fix])
                ((void (*)(id, SEL))objc_msgSend)(o, fix);
        });
    } @catch (__unused NSException *e) {}
}
// CAMDynamicShutterControl layoutSubviews:原版在此布局暂停按钮。
static void MM2DynLayoutSubviews(id self, SEL _cmd) {
    if (camOrigDynLayout)
        ((void (*)(id, SEL))camOrigDynLayout)(self, _cmd);
    if (MM2PauseOn()) MM2LayoutPauseButton(self);
}
// _showControls/_hideControls:orig 后同步暂停按钮显隐(原版挂载点)。
static void MM2ShowControlsCfg(id self, SEL _cmd, id config, BOOL animated) {
    mm2WeakVC = self;
    BOOL modeFound = NO;
    NSInteger cfgMode = MM2KVCInt(config,
        @[@"_currentMode", @"currentMode", @"_mode", @"mode",
          @"captureMode", @"_captureMode"], &modeFound);
    if (modeFound && cfgMode >= 0 && cfgMode <= 10)
        mm2LastCaptureMode = cfgMode;
    if (camOrigShowControlsCfg)
        ((void (*)(id, SEL, id, BOOL))camOrigShowControlsCfg)
            (self, _cmd, config, animated);
    MM2EnsurePauseButton(self, _cmd); MM2EnsureTapConfigGesture(self);
    MM2RelayoutCameraDelayed(self, 0.05);
}
static void MM2ShowControlsMode(id self, SEL _cmd, NSInteger mode,
                                NSInteger device, BOOL animated) {
    // mode 只靠 changeToMode 记录时,直达视频/默认模式/图重建路径
    // 会留旧 mode,全屏判定按照片开关走、录像不扩张。此处以
    // 系统给的 mode 为准同步,orig 布局期间即按目标模式判定。
    mm2WeakVC = self;
    if (mode >= 0 && mode <= 10) mm2LastCaptureMode = mode;
    if (camOrigShowControlsMode)
        ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))
            camOrigShowControlsMode)(self, _cmd, mode, device, animated);
    MM2EnsurePauseButton(self, _cmd); MM2EnsureTapConfigGesture(self);
    MM2RelayoutCamera(self);
    MM2RelayoutCameraDelayed(self, 0.15);
}
static void MM2HideControlsCfg(id self, SEL _cmd, id config, BOOL animated) {
    if (camOrigHideControlsCfg)
        ((void (*)(id, SEL, id, BOOL))camOrigHideControlsCfg)
            (self, _cmd, config, animated);
    if (MM2PauseOn()) MM2SyncPauseButton(self);
}
static void MM2HideControlsMode(id self, SEL _cmd, NSInteger mode,
                                NSInteger device, BOOL animated) {
    if (camOrigHideControlsMode)
        ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))
            camOrigHideControlsMode)(self, _cmd, mode, device, animated);
    if (MM2PauseOn()) MM2SyncPauseButton(self);
}

#pragma mark 点按帧率选配置(随相机增强开关)

static BOOL MM2TapConfigOn(void) {
    return MMOn(@"cameraTapConfigEnabled");
}
static BOOL MM2InteractiveFmt(id self, SEL _cmd) {
    if (MM2TapConfigOn())
        return YES;
    if (camOrigInteractiveFmt)
        return ((BOOL (*)(id, SEL))camOrigInteractiveFmt)(self, _cmd);
    return NO;
}

// 配置支持探针照原版:CAMCaptureCapabilities +capabilities 单例
// isSupportedVideoConfiguration:forMode:device:(BOOL 三 NSInteger)。
static BOOL MM2ConfigSupported(id vc, NSInteger cfg, NSInteger mode,
                               NSInteger device, BOOL *found) {
    if (found) *found = NO;
    SEL sel = NSSelectorFromString(
        @"isSupportedVideoConfiguration:forMode:device:");
    NSMutableArray *targets = [NSMutableArray array];
    Class capsCls = objc_getClass("CAMCaptureCapabilities");
    if (capsCls) {
        SEL capSel = NSSelectorFromString(@"capabilities");
        if ([capsCls respondsToSelector:capSel]) {
            id caps = ((id (*)(id, SEL))objc_msgSend)(capsCls, capSel);
            if (caps) [targets addObject:caps];
        }
        [targets addObject:(id)capsCls];
    }
    id caps = MM2KVC(vc, @[@"captureCapabilities", @"_captureCapabilities",
                           @"capabilities", @"_capabilities"]);
    if (caps) [targets addObject:caps];
    for (id target in targets) {
        if ([target respondsToSelector:sel]) {
            if (found) *found = YES;
            return ((BOOL (*)(id, SEL, NSInteger, NSInteger, NSInteger))
                    objc_msgSend)(target, sel, cfg, mode, device);
        }
    }
    return NO;
}
// 原版配置编号->文案(pscamera 逆向实锤)。
static NSString *MM2VideoConfigLabel(NSInteger cfg) {
    switch (cfg) {
        case 0: return @"系统默认";
        case 1: return @"1080p60";
        case 2: return @"720p120";
        case 3: return @"720p240";
        case 4: return @"1080p120";
        case 5: return @"4k30";
        case 6: return @"720p30";
        case 7: return @"1080p30";
        case 8: return @"1080p240";
        case 9: return @"4k60";
        case 10: return @"4k24";
        case 11: return @"1080p25";
        case 12: return @"4k25";
        case 13: return @"4k120";
        case 14: return @"4k100";
        default: return @"Unknown";
    }
}

// 新增 VC 方法:点帧率指示器弹「更改视频配置/选择视频配置」列表,
// 支持过滤、按文案排序(原版顺序),选中写 CFPreferences
// com.apple.camera(慢动作 mode2 写 CAMUserPreferenceSlomoConfiguration,
// 否则 CAMUserPreferenceVideoConfiguration)并
// readUserPreferencesAndHandleChangesWithOverrides:nil 刷新。
static void MM2TapConfig(id self, SEL _cmd, UIGestureRecognizer *gesture) {
    if (!MM2TapConfigOn()) return;
    // 指示器手势+DidTap回调同一次点按会多次进入:防抖只弹一次。
    static NSTimeInterval mm2LastTapConfig;
    NSTimeInterval nowCfg = [NSDate date].timeIntervalSince1970;
    if (nowCfg - mm2LastTapConfig < 0.8) return;
    mm2LastTapConfig = nowCfg;
    if ([self isKindOfClass:[UIViewController class]] &&
        [(UIViewController *)self presentedViewController]) return;
    if (gesture && gesture.state != UIGestureRecognizerStateEnded) return;
    if (![self isKindOfClass:[UIViewController class]]) return;
    @try {
        // 原版从 _currentGraphConfiguration 取 mode/device,device 经
        // 映射表转支持探针的 device 枚举。
        id graphConfig = MM2KVC(self, @[@"_currentGraphConfiguration",
                                        @"currentGraphConfiguration"]);
        BOOL modeFound = NO, devFound = NO;
        NSInteger mode = graphConfig
            ? MM2KVCInt(graphConfig, @[@"mode", @"_mode"], &modeFound) : 0;
        NSInteger rawDevice = graphConfig
            ? MM2KVCInt(graphConfig, @[@"device", @"_device"], &devFound) : 0;
        if (!modeFound)
            mode = MM2KVCInt(self, @[@"_currentMode", @"currentMode"],
                             &modeFound);
        if (!modeFound) mode = 1; // 视频模式兜底
        NSInteger device = 0;
        if (devFound && rawDevice != 0) {
            static const NSInteger kDeviceMap[] =
                {0, 1, 0, 0, 0, 1, 1, 0, 0, 0};
            if (rawDevice > 0 &&
                rawDevice < (NSInteger)(sizeof(kDeviceMap) /
                                        sizeof(kDeviceMap[0])))
                device = kDeviceMap[rawDevice];
        }
        NSMutableArray<NSNumber *> *supported = [NSMutableArray array];
        for (NSInteger cfg = 0; cfg <= 14; cfg++) {
            BOOL found = NO;
            BOOL ok = MM2ConfigSupported(self, cfg, mode, device, &found);
            if (!found || ok) [supported addObject:@(cfg)];
        }
        if (!supported.count) return;
        // 原版按文案排序:1080p25/30/60、4k24/25/30/60、720p30。
        [supported sortUsingComparator:^NSComparisonResult(
            NSNumber *a, NSNumber *b) {
            return [MM2VideoConfigLabel(a.integerValue)
                compare:MM2VideoConfigLabel(b.integerValue)];
        }];
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"更改视频配置"
                             message:@"选择视频配置"
                      preferredStyle:UIAlertControllerStyleAlert]; // 原版居中小弹窗,非底部大菜单
        __weak id weakSelf = self;
        for (NSNumber *num in supported) {
            NSInteger cfg = num.integerValue;
            [alert addAction:[UIAlertAction
                actionWithTitle:MM2VideoConfigLabel(cfg)
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                CFStringRef key = (mode == 2)
                    ? CFSTR("CAMUserPreferenceSlomoConfiguration")
                    : CFSTR("CAMUserPreferenceVideoConfiguration");
                CFPreferencesSetAppValue(
                    key, (__bridge CFPropertyListRef)@(cfg),
                    CFSTR("com.apple.camera"));
                CFPreferencesAppSynchronize(CFSTR("com.apple.camera"));
                id vc = weakSelf;
                SEL sel = NSSelectorFromString(
                    @"readUserPreferencesAndHandleChangesWithOverrides:");
                if (vc && [vc respondsToSelector:sel])
                    ((void (*)(id, SEL, id))objc_msgSend)(vc, sel, nil);
            }]];
        }
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel handler:nil]];
        UIViewController *presenter = (UIViewController *)self;
        if (presenter.presentedViewController)
            presenter = presenter.presentedViewController;
        if (alert.popoverPresentationController) {
            alert.popoverPresentationController.sourceView = presenter.view;
            CGRect b = presenter.view.bounds;
            alert.popoverPresentationController.sourceRect =
                CGRectMake(b.size.width / 2.0, b.size.height / 2.0, 1, 1);
        }
        [presenter presentViewController:alert animated:YES completion:nil];
    } @catch (__unused NSException *e) {}
}

static char mm2KeyTapConfigGesture;
static UIView *MM2FindIndicator(UIView *view, NSInteger depth) {
    if (!view || depth > 8) return nil;
    NSString *name = NSStringFromClass([view class]);
    if ([name containsString:@"Framerate"] ||
        [name containsString:@"VideoConfigurationStatus"] ||
        [name containsString:@"FormatIndicator"])
        return view;
    for (UIView *sub in view.subviews) {
        UIView *hit = MM2FindIndicator(sub, depth + 1);
        if (hit) return hit;
    }
    return nil;
}
static void MM2AttachTapConfigGesture(id vc, UIView *indicator) {
    if (!indicator) return;
    if (objc_getAssociatedObject(indicator, &mm2KeyTapConfigGesture)) return;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:vc action:NSSelectorFromString(@"mm2TapConfig:")];
    tap.numberOfTouchesRequired = 1;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    indicator.userInteractionEnabled = YES;
    [indicator addGestureRecognizer:tap];
    objc_setAssociatedObject(indicator, &mm2KeyTapConfigGesture, tap,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // 指示器常嵌在 userInteractionEnabled=NO 的顶栏容器里,手势
    // 挂上也收不到触摸:祖先链逐个打开交互,并给父视图也挂一份。
    for (UIView *a = indicator.superview; a; a = a.superview)
        a.userInteractionEnabled = YES;
    // 不给父视图挂手势:与指示器手势同触摸双触发弹两次。
}
static void MM2EnsureTapConfigGesture(id vc) {
    if (!MM2TapConfigOn()) return;
    if (!MM2TapConfigOn()) return;
    if (![vc isKindOfClass:[UIViewController class]]) return;
    // 原版 ivar:_framerateIndicatorView / __videoConfigurationStatusIndicator
    // (旧版键名与类名 FrameRate 大小写都错,手势从未挂上)。
    UIView *indicator = MM2KVCView(vc, @[@"_framerateIndicatorView",
                                         @"framerateIndicatorView"]);
    if (!indicator)
        indicator = MM2FindIndicator([(UIViewController *)vc view], 0);
    MM2AttachTapConfigGesture(vc, indicator);
    UIView *status = MM2KVCView(vc,
        @[@"__videoConfigurationStatusIndicator",
          @"_videoConfigurationStatusIndicator",
          @"videoConfigurationStatusIndicator"]);
    MM2AttachTapConfigGesture(vc, status);
}

// 原版帧率指示器钩子:不隐藏(视频/慢动作模式)、创建后挂点按手势、
// 点按回调直达选配置、style0 强制 style1 并报 30fps 使指示器显示。
static BOOL MM2HideFramerateCfg(id self, SEL _cmd, id config) {
    if (MM2TapConfigOn()) {
        BOOL f = NO;
        NSInteger mode = config
            ? MM2KVCInt(config, @[@"mode", @"_mode"], &f) : 0;
        if (!f || mode == 1 || mode == 2) return NO;
    }
    if (camOrigHideFramerateCfg)
        return ((BOOL (*)(id, SEL, id))camOrigHideFramerateCfg)
            (self, _cmd, config);
    return NO;
}
static BOOL MM2HideFramerateMode(id self, SEL _cmd, NSInteger mode,
                                 NSInteger device) {
    if (MM2TapConfigOn() && (mode == 1 || mode == 2)) return NO;
    if (camOrigHideFramerateMode)
        return ((BOOL (*)(id, SEL, NSInteger, NSInteger))
                    camOrigHideFramerateMode)(self, _cmd, mode, device);
    return NO;
}
static void MM2CreateFramerate(id self, SEL _cmd) {
    if (camOrigCreateFramerate)
        ((void (*)(id, SEL))camOrigCreateFramerate)(self, _cmd);
    if (MM2TapConfigOn()) MM2EnsureTapConfigGesture(self);
}
static void MM2CreateStatusInd(id self, SEL _cmd) {
    if (camOrigCreateStatusInd)
        ((void (*)(id, SEL))camOrigCreateStatusInd)(self, _cmd);
    if (MM2TapConfigOn()) MM2EnsureTapConfigGesture(self);
}
static void MM2DidTapFramerate(id self, SEL _cmd, id indicator) {
    if (MM2TapConfigOn()) { MM2TapConfig(self, _cmd, nil); return; }
    if (camOrigDidTapFramerate)
        ((void (*)(id, SEL, id))camOrigDidTapFramerate)(self, _cmd, indicator);
}
static void MM2DidTapResolution(id self, SEL _cmd, id indicator) {
    if (MM2TapConfigOn()) { MM2TapConfig(self, _cmd, nil); return; }
    if (camOrigDidTapResolution)
        ((void (*)(id, SEL, id))camOrigDidTapResolution)(self, _cmd, indicator);
}
static NSInteger mm2FramerateOverride;
static NSInteger MM2FramesPerSecond(id self, SEL _cmd) {
    if (MM2TapConfigOn() && mm2FramerateOverride) return mm2FramerateOverride;
    if (camOrigFramesPerSecond)
        return ((NSInteger (*)(id, SEL))camOrigFramesPerSecond)(self, _cmd);
    return 0;
}
static void MM2FramerateSetStyle(id self, SEL _cmd, NSInteger style) {
    if (MM2TapConfigOn() && style == 0) {
        mm2FramerateOverride = 30;
        if (camOrigFramerateSetStyle)
            ((void (*)(id, SEL, NSInteger))camOrigFramerateSetStyle)
                (self, _cmd, 1);
        MM2KVCSet(self, @[@"_style"], @0);
        mm2FramerateOverride = 0;
        return;
    }
    if (camOrigFramerateSetStyle)
        ((void (*)(id, SEL, NSInteger))camOrigFramerateSetStyle)
            (self, _cmd, style);
}
static void MM2BottomBarLayout(id self, SEL _cmd) {
    if (camOrigBottomBarLayout)
        ((void (*)(id, SEL))camOrigBottomBarLayout)(self, _cmd);
    if (MM2PauseOn()) MM2LayoutPauseButton(self);
}

#pragma mark VC 生命周期 hook(双击/暂停按钮/点按配置的挂载点)

static IMP camOrigAspectForMode, camOrigAspectForModeDevice, camOrigViewDidLoad;
static NSMutableDictionary *mm2AspectOrigs;
static IMP MM2AspectOrig(id self, NSString *key, IMP fallback) {
    NSValue *v = mm2AspectOrigs[[NSString stringWithFormat:@"%@|%@",
        NSStringFromClass(object_getClass(self)), key]];
    return v ? (IMP)[v pointerValue] : fallback;
}
static void MM2InstallCamera(void);
// pscamera 原版 _aspectRatioForMode: 全屏画幅;16:9 枚举2。
// 只改 crop setter 时 graph 仍按旧画幅建(真机恒4:3),此处源头返回2。
static NSInteger MM2AspectForMode(id self, SEL _cmd, NSInteger mode) {
    MM2ProbeLog([NSString stringWithFormat:
        @"aspectForMode mode=%ld fsP=%d fsV=%d curMode=%ld",
        (long)mode, MM2FullscreenPhotoOn(), MM2FullscreenVideoOn(),
        (long)MM2CurrentCaptureMode()]);
    // CI170 只照片返回4 后视频内容只剩 16:9 横条(比 CI165 更
    // 薄):视频 graph 按 orig 16:9 画幅建预览。PSCamera 原版恒
    // 返回4;照片 mode0/视频 mode1 各自开关开时都返回4。
    if ((mode == 0 && MM2FullscreenPhotoOn()) ||
        (mode == 1 && MM2FullscreenVideoOn()))
        return 4;
    IMP orig = MM2AspectOrig(self, @"aspect", camOrigAspectForMode);
    return orig
        ? ((NSInteger (*)(id, SEL, NSInteger))orig)(self, _cmd, mode) : 0;
}
static NSInteger MM2AspectForModeDevice(id self, SEL _cmd, NSInteger mode, NSInteger device) {
    // iOS16.5 若走双参版,单参钩永不被调(CI149 只装单参仍4:3);
    // 双参同样返回 pscamera 全屏枚举4,方法不存在时 swizzle 跳过。
    MM2ProbeLog([NSString stringWithFormat:
        @"aspectForModeDevice mode=%ld device=%ld fsP=%d fsV=%d",
        (long)mode, (long)device, MM2FullscreenPhotoOn(),
        MM2FullscreenVideoOn()]);
    if ((mode == 0 && MM2FullscreenPhotoOn()) ||
        (mode == 1 && MM2FullscreenVideoOn()))
        return 4;
    IMP orig = MM2AspectOrig(self, @"aspectDevice", camOrigAspectForModeDevice);
    return orig
        ? ((NSInteger (*)(id, SEL, NSInteger, NSInteger))orig)(self, _cmd, mode, device) : 0;
}
static void MM2CamViewDidLoad(id self, SEL _cmd) {
    if (camOrigViewDidLoad) ((void (*)(id, SEL))camOrigViewDidLoad)(self, _cmd);
    mm2WeakVC = self;
    MM2SyncCaptureMode();
    // 原版 didLoad 重置一次性标志再延迟应用;不重置则第二次进相机
    // 标志残留、crop 永不重调。
    mm2Aspect169Applied = NO;
    mm2DefaultModeApplied = NO;
    MMGateReload();
    // 原版同一函数内先切默认模式再设 16:9;旧版画幅先于模式,
    // changeToMode 把 crop 重置回 4:3,默认画幅无效。
    MM2ApplyDefaultModeDelayed(self, 0.25);
    MM2ApplyAspect169Delayed(self, 0.3);
    MM2ApplyAspect169Delayed(self, 0.6);
    MM2RelayoutCameraDelayed(self, 0.3);
}
static void MM2ViewDidAppear(id self, SEL _cmd, BOOL animated) {
    mm2WeakVC = self;
    MM2SyncCaptureMode();
    MMGateReload(); // 重开相机读最新开关,全屏拍照/录像分别生效/恢复
    if (camOrigViewDidAppear)
        ((void (*)(id, SEL, BOOL))camOrigViewDidAppear)(self, _cmd, animated);
    MM2ApplyDefaultModeDelayed(self, 0.1);
    MM2ApplyAspect169(self); // 进页立即设,不只靠延迟调度
    MM2ApplyAspect169Delayed(self, 0.15);
    MM2ApplyAspect169Delayed(self, 0.45);
    MM2ApplyAspect169Delayed(self, 0.9);
    MM2ApplyAspect169Delayed(self, 1.5);
    MM2RelayoutCamera(self);
    MM2RelayoutCameraDelayed(self, 0.15);
    MM2RelayoutCameraDelayed(self, 0.45);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MM2ProbeCamera(@"didAppear");
        });
    MM2EnsureDoubleTap(self);
    MM2EnsurePauseButton(self, _cmd);
    MM2EnsureTapConfigGesture(self);
    // 16:9 立即生效:原版 Relayout 双布局,不等切模式。
}
static void MM2ViewWillAppear(id self, SEL _cmd, BOOL animated) {
    mm2WeakVC = self;
    mm2Aspect169Applied = NO; // 原版 willAppear 重置标志
    mm2DefaultModeApplied = NO;
    MM2InstallCamera(); // 晚加载类补装全屏钩子
    MMGateReload();
    if (camOrigViewWillAppear)
        ((void (*)(id, SEL, BOOL))camOrigViewWillAppear)(self, _cmd, animated);
    MM2ApplyDefaultModeDelayed(self, 0.15);
    MM2ApplyAspect169Delayed(self, 0.2);
    MM2ApplyAspect169Delayed(self, 0.5);
    MM2RelayoutCameraDelayed(self, 0.05); // 控件偏移改后切回即生效
}
static void MM2CamViewWillDisappear(id self, SEL _cmd, BOOL animated) {
    if (camOrigViewWillDisappear)
        ((void (*)(id, SEL, BOOL))camOrigViewWillDisappear)(self, _cmd, animated);
    mm2Aspect169Applied = NO; // 原版 willDisappear 重置一次性标志
    mm2DefaultModeApplied = NO;
}
static void MM2ChangeMode(id self, SEL _cmd, NSInteger mode,
                          NSInteger device, BOOL animated) {
    mm2WeakVC = self;
    mm2LastCaptureMode = mode; // orig 布局期间就按目标 mode 判定全屏
    if (camOrigChangeMode)
        ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))camOrigChangeMode)
            (self, _cmd, mode, device, animated);
    if (mode == 0) { // 切回照片重设默认画幅(changeToMode 会重置 crop)
        MM2ApplyAspect169Delayed(self, 0.2);
        MM2ApplyAspect169Delayed(self, 0.6);
    }
    MM2RelayoutCamera(self);
    MM2RelayoutCameraDelayed(self, 0.1);
    MM2RelayoutCameraDelayed(self, 0.35);
    MM2RelayoutCameraDelayed(self, 0.7);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.85 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MM2ProbeCamera(@"changeMode");
        });
    {
        // 原版 changeMode 不重调 crop,但 Relayout 刷新帧;
        // 切到视频模式后容器/gravity 需重刷,否则视频恒4:3。
        MM2EnsurePauseButton(self, _cmd);
        MM2EnsureTapConfigGesture(self);
    }
}
static void MM2CreateControls(id self, SEL _cmd) {
    if (camOrigCreateControls)
        ((void (*)(id, SEL))camOrigCreateControls)(self, _cmd);
    MM2EnsurePauseButton(self, _cmd);
    MM2EnsureTapConfigGesture(self);
}
static void MM2UpdateVisibility(id self, SEL _cmd, BOOL animated) {
    if (camOrigUpdateVisibility)
        ((void (*)(id, SEL, BOOL))camOrigUpdateVisibility)
            (self, _cmd, animated);
    // 控件可能此时才建好:ensure 一次再同步显隐。
    MM2EnsurePauseButton(self, _cmd);
    MM2SyncPauseButton(self);
    MM2EnsureTapConfigGesture(self);
}

static BOOL mm2CamInstalled;
static void MM2InstallCamera(void) {
    // 不早退:首次 ctor 时 CAMPreviewView/CAMFullscreenViewfinder/
    // AVSpatial 等类可能未加载,置位早退会让全屏钩子永不补装
    // (暂停/计时类先到故有效,全屏恒4:3)。MMSwizzle 幂等,重试安全。
    MM2Dlopen("/System/Library/PrivateFrameworks/CameraUI.framework/CameraUI");
    MM2Dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation");
    // 静音三钩不依赖 VC 类,先装:旧版在 vc 检查之后,CameraUI 类
    // 未就绪时整段 return,快门/录像声钩子可能永不安装(恒响)。
    // shutterSound 照 PSCamera void 空实现/BOOL 返回 NO,开关开
    // 不调 orig;AudioServices 四函数吞 1108-1120,fishhook 覆盖
    // 后加载镜像;门控 MMOn 缺键默认开、只认显式关。
    MM2InstallShutterSoundHook();
    MM2InstallAudioMute(1);
    MM2InstallAVPlayerMute();
    Class vc = objc_getClass("CAMViewfinderViewController");
    if (!vc) return; // 等 gate 回调/重试
    // 核心类齐全才置位;缺类时先装已有的,未置位靠重试补(MMSwizzle 幂等)。
    if (objc_getClass("CAMElapsedTimeView") &&
        objc_getClass("CUCaptureController") &&
        objc_getClass("CAMCaptureCapabilities") &&
        objc_getClass("AVCapturePhotoSettings") &&
        objc_getClass("CAMPreviewView") &&
        objc_getClass("CAMFullscreenViewfinder") &&
        objc_getClass("CAMVideoPreviewView") &&
        objc_getClass("CAMViewfinderReticleView"))
        mm2CamInstalled = YES;

    // 新增方法先加(手势/按钮 target 依赖),已存在则 MMAddMethod 失败保留原样。
    MMAddMethod(vc, NSSelectorFromString(@"mm2DoubleTap:"),
                (IMP)MM2DoubleTap, "v@:@");
    MMAddMethod(vc, NSSelectorFromString(
                    @"gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:"),
                (IMP)MM2GestureSimultaneous, "B@:@@");
    MMAddMethod(vc, NSSelectorFromString(@"mm2EnsurePauseButton"),
                (IMP)MM2EnsurePauseButton, "v@:");
    MMAddMethod(vc, NSSelectorFromString(@"mm2SyncPauseButton"),
                (IMP)MM2SyncPauseButtonIMP, "v@:");
    MMAddMethod(vc, NSSelectorFromString(@"mm2PauseButtonTapped:"),
                (IMP)MM2PauseButtonTapped, "v@:@");
    MMAddMethod(vc, NSSelectorFromString(
                    @"handlePauseResumeDuringVideoButtonPressed:"),
                (IMP)MM2PauseButtonTapped, "v@:@");
    MMAddMethod(vc, NSSelectorFromString(
                    @"_createPauseResumeDuringVideoButtonIfNecessary"),
                (IMP)MM2EnsurePauseButton, "v@:");
    MMAddMethod(vc, NSSelectorFromString(@"_updatePauseResumeDuringVideoButton:"),
                (IMP)MM2SyncPauseButtonIMP, "v@:B");
    MMAddMethod(vc, NSSelectorFromString(@"mm2TapConfig:"),
                (IMP)MM2TapConfig, "v@:@");

    Class previewView = objc_getClass("CAMPreviewView");
    if (previewView) {
        MMSwizzle(previewView, NSSelectorFromString(@"setViewportFrame:"),
                  (IMP)MM2SetViewportFrame, &camOrigSetViewportFrame);
        MMSwizzle(previewView, NSSelectorFromString(@"setOverlayFrame:"),
                  (IMP)MM2SetOverlayFrame, &camOrigSetOverlayFrame);
    }
    Class reticle = objc_getClass("CAMViewfinderReticleView");
    if (reticle) {
        MMSwizzle(reticle, NSSelectorFromString(
                      @"setViewportTopInset:bottomInset:animated:"),
                  (IMP)MM2ReticleInsets, &camOrigReticleInsets);
        MMSwizzle(reticle, @selector(layoutSubviews),
                  (IMP)MM2ReticleLayout, &camOrigReticleLayout);
        MMSwizzle(reticle, NSSelectorFromString(
                      @"_updateMaterialOpacityWithDuration:"),
                  (IMP)MM2ReticleMaterial, &camOrigReticleMaterial);
        MMSwizzle(reticle, NSSelectorFromString(@"setMaterial:withDuration:"),
                  (IMP)MM2ReticleSetMaterial, &camOrigReticleSetMaterial);
    }
    Class previewVC = objc_getClass("CAMPreviewViewController");
    if (previewVC) {
        MMSwizzle(previewVC, NSSelectorFromString(
                      @"_updatePreviewViewAspectMode"),
                  (IMP)MM2PreviewVCUpdateAspect,
                  &camOrigPreviewVCUpdateAspect);
        MMSwizzle(previewVC, @selector(viewDidLoad),
                  (IMP)MM2PreviewVCDidLoad, &camOrigPreviewVCDidLoad);
        MMSwizzle(previewVC, @selector(viewDidAppear:),
                  (IMP)MM2PreviewVCDidAppear, &camOrigPreviewVCDidAppear);
    }
    // 原版只钩 CAMFullscreenViewfinder;双钩父子类 layout 会让
    // undo/expand 跑两遍(CI170 视频仍黑边嫌疑之一)。fullscreen
    // 类不存在才退回钩 CAMViewfinderView。
    Class fullscreenView = objc_getClass("CAMFullscreenViewfinder");
    Class viewfinderView = objc_getClass("CAMViewfinderView");
    if (fullscreenView)
        MMSwizzle(fullscreenView, @selector(layoutSubviews),
                  (IMP)MM2FullscreenLayout, &camOrigFullscreenLayout);
    else if (viewfinderView)
        MMSwizzle(viewfinderView, @selector(layoutSubviews),
                  (IMP)MM2ViewfinderLayout, &camOrigViewfinderLayout);
    MM2InstallOverCaptureHooks();
    Class videoPreview = objc_getClass("CAMVideoPreviewView");
    if (videoPreview) {
        MMSwizzle(videoPreview, NSSelectorFromString(@"setVideoPreviewLayer:"),
                  (IMP)MM2SetVideoPreviewLayer, &camOrigSetVideoPreviewLayer);
        MMSwizzle(videoPreview, NSSelectorFromString(
                      @"setPreviewViewAspectMode:"),
                  (IMP)MM2SetPreviewAspectMode, &camOrigSetPreviewAspectMode);
        MMSwizzle(videoPreview, NSSelectorFromString(
                      @"_updateAspectModeForSublayers"),
                  (IMP)MM2UpdateAspectSublayers,
                  &camOrigUpdateAspectSublayers);
        MMSwizzle(videoPreview, @selector(layoutSubviews),
                  (IMP)MM2VideoPreviewLayout, &camOrigVideoPreviewLayout);
    }
    MMSwizzle(vc, NSSelectorFromString(
                  @"_showControlsForGraphConfiguration:animated:"),
              (IMP)MM2ShowControlsCfg, &camOrigShowControlsCfg);
    MMSwizzle(vc, NSSelectorFromString(@"_showControlsForMode:device:animated:"),
              (IMP)MM2ShowControlsMode, &camOrigShowControlsMode);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_hideControlsForGraphConfiguration:animated:"),
              (IMP)MM2HideControlsCfg, &camOrigHideControlsCfg);
    MMSwizzle(vc, NSSelectorFromString(@"_hideControlsForMode:device:animated:"),
              (IMP)MM2HideControlsMode, &camOrigHideControlsMode);
    Class dynControl = objc_getClass("CAMDynamicShutterControl");
    if (dynControl)
        MMSwizzle(dynControl, @selector(layoutSubviews),
                  (IMP)MM2DynLayoutSubviews, &camOrigDynLayout);
    MMSwizzle(vc, @selector(viewDidAppear:),
              (IMP)MM2ViewDidAppear, &camOrigViewDidAppear);
    MMSwizzle(vc, @selector(viewWillAppear:),
              (IMP)MM2ViewWillAppear, &camOrigViewWillAppear);
    MMSwizzle(vc, @selector(viewWillDisappear:),
              (IMP)MM2CamViewWillDisappear, &camOrigViewWillDisappear);
    MMSwizzle(vc, @selector(viewDidLoad),
              (IMP)MM2CamViewDidLoad, &camOrigViewDidLoad);
    // 全屏相机移植:iOS16 路径 _aspectRatioForMode: 恒返回4
    // (pscamera 原版),单/双参都装,子类重写逐个补装。
    MMSwizzle(vc, NSSelectorFromString(@"_aspectRatioForMode:"),
              (IMP)MM2AspectForMode, &camOrigAspectForMode);
    MMSwizzle(vc, NSSelectorFromString(@"_aspectRatioForMode:devicePosition:"),
              (IMP)MM2AspectForModeDevice, &camOrigAspectForModeDevice);
    MMSwizzle(vc, NSSelectorFromString(@"photoModeAspectRatioCrop"),
              (IMP)MM2PhotoModeCrop, &camOrigPhotoModeCrop);
    if (!mm2AspectOrigs) mm2AspectOrigs = [NSMutableDictionary dictionary];
    {
        int count = objc_getClassList(NULL, 0);
        Class *classes = count > 0
            ? (Class *)malloc(sizeof(Class) * (unsigned)count) : NULL;
        if (classes) {
            count = objc_getClassList(classes, count);
            for (int i = 0; i < count; i++) {
                Class c = classes[i];
                if (c == vc) continue;
                BOOL isSub = NO;
                for (Class sup = class_getSuperclass(c); sup;
                     sup = class_getSuperclass(sup))
                    if (sup == vc) { isSub = YES; break; }
                if (!isSub) continue;
                struct { NSString *sel; IMP imp; NSString *key; } ah[] = {
                    {@"_aspectRatioForMode:", (IMP)MM2AspectForMode, @"aspect"},
                    {@"_aspectRatioForMode:devicePosition:",
                     (IMP)MM2AspectForModeDevice, @"aspectDevice"},
                };
                for (unsigned j = 0; j < 2; j++) {
                    SEL sel = NSSelectorFromString(ah[j].sel);
                    unsigned mcount = 0;
                    Method *methods = class_copyMethodList(c, &mcount);
                    BOOL own = NO;
                    for (unsigned k = 0; k < mcount; k++)
                        if (method_getName(methods[k]) == sel) own = YES;
                    if (methods) free(methods);
                    if (!own) continue;
                    IMP orig2 = NULL;
                    if (MMSwizzle(c, sel, ah[j].imp, &orig2) && orig2) {
                        NSString *k = [NSString stringWithFormat:@"%@|%@",
                                       NSStringFromClass(c), ah[j].key];
                        if (!mm2AspectOrigs[k])
                            mm2AspectOrigs[k] =
                                [NSValue valueWithPointer:(void *)orig2];
                    }
                }
            }
            free(classes);
        }
    }
    MMSwizzle(vc, NSSelectorFromString(@"changeToMode:device:animated:"),
              (IMP)MM2ChangeMode, &camOrigChangeMode);
    MMSwizzle(vc, NSSelectorFromString(@"_startCapturingVideoWithRequest:"),
              (IMP)MM2StartCapturing, &camOrigStartCapturing);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_shouldShowIndicatorOfType:forGraphConfiguration:"),
              (IMP)MM2ShouldShowIndicator, &camOrigShouldShowInd);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_shouldHideFlashButtonForGraphConfiguration:"),
              (IMP)MM2ShouldHideFlash, &camOrigShouldHideFlash);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_updateTopBarStyleForGraphConfiguration:capturing:animated:"),
              (IMP)MM2UpdateTopBar, &camOrigUpdateTopBar);
    MMSwizzle(vc, NSSelectorFromString(@"_handleFlashIndicator"),
              (IMP)MM2HandleFlashIndicator, &camOrigHandleFlashInd);
    MMSwizzle(vc, NSSelectorFromString(@"_updateTorchModeOnControllerForMode:"),
              (IMP)MM2UpdateTorch, &camOrigUpdateTorch);
    MMSwizzle(vc, NSSelectorFromString(@"_handleUserChangedToFlashMode:"),
              (IMP)MM2UserFlashMode, &camOrigUserFlashMode);
    MMSwizzle(vc, NSSelectorFromString(@"_createVideoControlsIfNecessary"),
              (IMP)MM2CreateControls, &camOrigCreateControls);
    MMSwizzle(vc, NSSelectorFromString(@"updateControlVisibilityAnimated:"),
              (IMP)MM2UpdateVisibility, &camOrigUpdateVisibility);

    MM2InstallShutterSoundHook();
    // 快门静音独立开关:AudioServices 1108-1120+登记自定义ID吞声
    MM2InstallAudioMute(1);
    MM2InstallAVPlayerMute();
    MM2InstallCameraObservers();
    // 照片输出裁切(全屏比例/16:9,照原版 hook 保存路径)
    MM2Dlopen("/System/Library/Frameworks/ImageIO.framework/ImageIO");
    Class persistence = objc_getClass("CAMPersistenceController");
    if (persistence) {
        MMSwizzle(persistence,
                  NSSelectorFromString(@"_writeDataToURL:withData:duringBurst:error:"),
                  (IMP)MM2WriteDataToURL, &camOrigWriteData);
        MMSwizzle(persistence,
                  NSSelectorFromString(@"_writeJPEGToURL:withData:thumbnail:properties:duringBurst:error:"),
                  (IMP)MM2WriteJPEGToURL, &camOrigWriteJPEG);
    }

    Class elapsed = objc_getClass("CAMElapsedTimeView");
    if (elapsed) {
        MMAddMethod(elapsed, NSSelectorFromString(@"pauseTimer"),
                    (IMP)MM2ElapsedPauseTimer, "v@:");
        MMAddMethod(elapsed, NSSelectorFromString(@"resumeTimer"),
                    (IMP)MM2ElapsedResumeTimer, "v@:");
        MMAddMethod(elapsed, NSSelectorFromString(@"mm2ElapsedTick:"),
                    (IMP)MM2ElapsedTick, "v@:@");
        MMAddMethod(elapsed, NSSelectorFromString(@"updateUI:recording:"),
                    (IMP)MM2ElapsedUpdateUI, "v@:BB");
        MMSwizzle(elapsed, NSSelectorFromString(@"_updateText"),
                  (IMP)MM2ElapsedUpdateText, &camOrigElapsedUpdate);
        MMSwizzle(elapsed, NSSelectorFromString(@"startTimer"),
                  (IMP)MM2ElapsedStartTimer, &camOrigElapsedStart);
        // 原生停表是 endTimer(pscamera 原版钩它,无 stopTimer)
        MMSwizzle(elapsed, NSSelectorFromString(@"endTimer"),
                  (IMP)MM2ElapsedStopTimer, &camOrigElapsedStop);
    }

    Class captureController = objc_getClass("CUCaptureController");
    if (captureController)
        MMSwizzle(captureController, NSSelectorFromString(@"isCapturingVideo"),
                  (IMP)MM2IsCapturingVideo, &camOrigIsCapturing);

    Class capabilities = objc_getClass("CAMCaptureCapabilities");
    if (capabilities)
        MMSwizzle(capabilities, NSSelectorFromString(
                      @"interactiveVideoFormatControlAlwaysEnabled"),
                  (IMP)MM2InteractiveFmt, &camOrigInteractiveFmt);

    Class bottomBar = objc_getClass("CAMBottomBar");
    if (bottomBar)
        MMSwizzle(bottomBar, @selector(layoutSubviews),
                  (IMP)MM2BottomBarLayout, &camOrigBottomBarLayout);
    // 原版给 CAMBottomBar/CAMDynamicShutterControl/VC 加
    // pauseResumeDuringVideoButton 属性(关联对象实现)。
    for (Class hostCls in @[bottomBar ?: [NSObject class],
                            dynControl ?: [NSObject class], vc]) {
        if (hostCls == [NSObject class]) continue;
        MMAddMethod(hostCls, NSSelectorFromString(
                        @"pauseResumeDuringVideoButton"),
                    (IMP)MM2PauseButtonGetter, "@@:");
        MMAddMethod(hostCls, NSSelectorFromString(
                        @"setPauseResumeDuringVideoButton:"),
                    (IMP)MM2PauseButtonSetter, "v@:@");
    }
    MMAddMethod(vc, NSSelectorFromString(@"_pauseResumeDuringVideoButton"),
                (IMP)MM2PauseButtonGetter, "@@:");
    MMAddMethod(vc, NSSelectorFromString(@"set_pauseResumeDuringVideoButton:"),
                (IMP)MM2PauseButtonSetter, "v@:@");
    MMSwizzle(vc, NSSelectorFromString(
                  @"_shouldHideFramerateIndicatorForGraphConfiguration:"),
              (IMP)MM2HideFramerateCfg, &camOrigHideFramerateCfg);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_shouldHideFramerateIndicatorForMode:device:"),
              (IMP)MM2HideFramerateMode, &camOrigHideFramerateMode);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_createFramerateIndicatorViewIfNecessary"),
              (IMP)MM2CreateFramerate, &camOrigCreateFramerate);
    MMSwizzle(vc, NSSelectorFromString(
                  @"_createVideoConfigurationStatusIndicatorIfNecessary"),
              (IMP)MM2CreateStatusInd, &camOrigCreateStatusInd);
    MMSwizzle(vc, NSSelectorFromString(
                  @"videoConfigurationStatusIndicatorDidTapFramerate:"),
              (IMP)MM2DidTapFramerate, &camOrigDidTapFramerate);
    MMSwizzle(vc, NSSelectorFromString(
                  @"videoConfigurationStatusIndicatorDidTapResolution:"),
              (IMP)MM2DidTapResolution, &camOrigDidTapResolution);
    Class framerateView = objc_getClass("CAMFramerateIndicatorView");
    if (framerateView) {
        MMSwizzle(framerateView, NSSelectorFromString(@"_framesPerSecond"),
                  (IMP)MM2FramesPerSecond, &camOrigFramesPerSecond);
        MMSwizzle(framerateView, NSSelectorFromString(@"setStyle:"),
                  (IMP)MM2FramerateSetStyle, &camOrigFramerateSetStyle);
    }
}

#pragma mark - 3. 录像翻转续录合成(resumeRecEnabled,com.apple.camera)

// 机制:录像中翻转镜头会打断录制(AVFoundationErrorDomain -11818),
// 原包把各分段复制暂存、自动续录,正常停止后合成一段写回相册并删掉
// 本次会话的原始分段资产。开关关时三 hook 只 orig 不复制。
// AVFoundation/Photos 类 objc_getClass,常量用等值字面量;
// CMTime 用 CoreMedia API(需链接 CoreMedia,build.sh 处理)。
// 日志 NSLog 前缀 [ResumeRec],不写文件日志。

static IMP rrOrigFlip;        // CAMViewfinderViewController -_handleFlipButtonReleased:(id)
static IMP rrOrigDidStart;    // CAMCaptureEngine captureOutput:didStartRecordingToOutputFileAtURL:fromConnections:
static IMP rrOrigDidFinish;   // CAMCaptureEngine captureOutput:didFinishRecordingToOutputFileAtURL:fromConnections:error:

static NSMutableArray<NSURL *> *rrSegments; // 暂存分段副本(主队列访问)
static BOOL rrArmed;
static __weak id rrVC;
static NSDate *rrFlipTime;
static NSDate *rrSessionStart; // 会话起点(录制开始时 now-10s)
static BOOL rrResuming;
static NSInteger rrGeneration; // 取消续录尝试/超时的代次号

static BOOL MM2ResumeOn(void) { return MMOn(@"resumeRecEnabled"); }
static NSString *MM2RRDir(void) {
    NSString *dir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"rrf_seg"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
        withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static void MM2RRCleanupFiles(NSArray<NSURL *> *urls) {
    for (NSURL *url in urls)
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
}
// 清状态(主队列调用);deleteFiles 时连暂存副本一起删。
static void MM2RRReset(BOOL deleteFiles) {
    if (deleteFiles && rrSegments.count) MM2RRCleanupFiles(rrSegments);
    [rrSegments removeAllObjects];
    rrArmed = NO;
    rrFlipTime = nil;
    rrSessionStart = nil;
    rrResuming = NO;
    rrGeneration++;
}

#pragma mark 合成导出与相册写入

// 成功写入相册后删本次分段对应的视频资产。原包删时间窗内全部视频,
// 会误删其它 App 拍的视频;收窄为最多删分段数个、merged 为 nil 不删。
static void MM2RRDeleteRecentVideos(NSDate *sessionStart,
                                    NSString *mergedLocalID,
                                    NSArray<NSURL *> *segmentFiles,
                                    NSURL *mergedURL) {
    void (^cleanup)(void) = ^{
        MM2RRCleanupFiles(segmentFiles);
        if (mergedURL) MM2RRCleanupFiles(@[mergedURL]);
    };
    Class libraryCls = objc_getClass("PHPhotoLibrary");
    Class assetCls = objc_getClass("PHAsset");
    Class optionsCls = objc_getClass("PHFetchOptions");
    Class requestCls = objc_getClass("PHAssetChangeRequest");
    id library = MM2CallId(libraryCls, NSSelectorFromString(@"sharedPhotoLibrary"));
    if (!library || !assetCls || !optionsCls || !requestCls || !sessionStart ||
        !mergedLocalID) { // 认不出 merged 本身就不删,防把合成视频删掉
        cleanup();
        return;
    }
    @try {
        id options = [[optionsCls alloc] init];
        NSPredicate *predicate = [NSPredicate
            predicateWithFormat:@"creationDate > %@", sessionStart];
        SEL predSel = NSSelectorFromString(@"setPredicate:");
        if ([options respondsToSelector:predSel])
            ((void (*)(id, SEL, id))objc_msgSend)(options, predSel, predicate);
        // PHAssetMediaTypeVideo = 2
        SEL fetchSel = NSSelectorFromString(@"fetchAssetsWithMediaType:options:");
        id result = ((id (*)(id, SEL, NSInteger, id))objc_msgSend)
            (assetCls, fetchSel, 2, options);
        NSMutableArray *toDelete = [NSMutableArray array];
        NSUInteger count = 0;
        if ([result respondsToSelector:@selector(count)])
            count = ((NSUInteger (*)(id, SEL))objc_msgSend)
                (result, @selector(count));
        for (NSUInteger i = 0; i < count; i++) {
            id asset = ((id (*)(id, SEL, NSUInteger))objc_msgSend)
                (result, @selector(objectAtIndex:), i);
            NSString *localID = MM2CallId(asset,
                                          NSSelectorFromString(@"localIdentifier"));
            if ([localID isEqualToString:mergedLocalID])
                continue; // 排除 merged 本身
            // 最多删分段数个:时间窗内其它视频不连带删
            if (asset && toDelete.count < segmentFiles.count)
                [toDelete addObject:asset];
        }
        NSLog(@"[ResumeRec] delete %lu recent video assets",
              (unsigned long)toDelete.count);
        if (!toDelete.count) { cleanup(); return; }
        SEL performSel = NSSelectorFromString(@"performChanges:completionHandler:");
        void (^changes)(void) = ^{
            SEL delSel = NSSelectorFromString(@"deleteAssets:");
            if ([requestCls respondsToSelector:delSel])
                ((void (*)(id, SEL, id))objc_msgSend)
                    (requestCls, delSel, toDelete);
        };
        void (^done)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
            NSLog(@"[ResumeRec] delete assets success=%d error=%@",
                  success, error);
            cleanup();
        };
        ((void (*)(id, SEL, id, id))objc_msgSend)
            (library, performSel, changes, done);
    } @catch (NSException *e) {
        NSLog(@"[ResumeRec] delete recent exception %@", e);
        cleanup();
    }
}

static void MM2RRWriteToLibrary(NSURL *mergedURL, NSDate *sessionStart,
                                NSArray<NSURL *> *segmentFiles) {
    Class libraryCls = objc_getClass("PHPhotoLibrary");
    Class requestCls = objc_getClass("PHAssetChangeRequest");
    id library = MM2CallId(libraryCls, NSSelectorFromString(@"sharedPhotoLibrary"));
    if (!library || !requestCls) {
        NSLog(@"[ResumeRec] PHPhotoLibrary unavailable");
        MM2RRCleanupFiles(segmentFiles);
        MM2RRCleanupFiles(@[mergedURL]);
        return;
    }
    __block NSString *mergedLocalID = nil;
    SEL performSel = NSSelectorFromString(@"performChanges:completionHandler:");
    void (^changes)(void) = ^{
        SEL createSel = NSSelectorFromString(
            @"creationRequestForAssetFromVideoAtFileURL:");
        if (![requestCls respondsToSelector:createSel]) return;
        id request = ((id (*)(id, SEL, id))objc_msgSend)
            (requestCls, createSel, mergedURL);
        id placeholder = MM2CallId(request,
            NSSelectorFromString(@"placeholderForCreatedAsset"));
        mergedLocalID = MM2CallId(placeholder,
                                  NSSelectorFromString(@"localIdentifier"));
    };
    void (^done)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
        NSLog(@"[ResumeRec] write merged success=%d error=%@ id=%@",
              success, error, mergedLocalID);
        if (success)
            MM2RRDeleteRecentVideos(sessionStart, mergedLocalID,
                                    segmentFiles, mergedURL);
        else {
            MM2RRCleanupFiles(segmentFiles);
            MM2RRCleanupFiles(@[mergedURL]);
        }
    };
    @try {
        ((void (*)(id, SEL, id, id))objc_msgSend)
            (library, performSel, changes, done);
    } @catch (NSException *e) {
        NSLog(@"[ResumeRec] write exception %@", e);
        MM2RRCleanupFiles(segmentFiles);
        MM2RRCleanupFiles(@[mergedURL]);
    }
}

// AVMutableComposition 视频+音频轨逐段插入,Passthrough 优先导出
// merged.MOV,失败退 HighestQuality。后台队列执行。
static void MM2RRMerge(NSArray<NSURL *> *segments, NSDate *sessionStart) {
    if (segments.count < 2) {
        MM2RRCleanupFiles(segments);
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MM2Dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation");
        MM2Dlopen("/System/Library/Frameworks/Photos.framework/Photos");
        Class compositionCls = objc_getClass("AVMutableComposition");
        Class assetCls = objc_getClass("AVURLAsset");
        Class exportCls = objc_getClass("AVAssetExportSession");
        if (!compositionCls || !assetCls || !exportCls) {
            NSLog(@"[ResumeRec] AVFoundation classes unavailable");
            MM2RRCleanupFiles(segments);
            return;
        }
        @try {
            id composition = [[compositionCls alloc] init];
            // AVMediaTypeVideo=@"vide" AVMediaTypeAudio=@"soun"
            // kCMPersistentTrackID_Invalid=0
            SEL addTrackSel = NSSelectorFromString(
                @"addMutableTrackWithMediaType:preferredTrackID:");
            id videoTrack = ((id (*)(id, SEL, id, int32_t))objc_msgSend)
                (composition, addTrackSel, @"vide", 0);
            id audioTrack = ((id (*)(id, SEL, id, int32_t))objc_msgSend)
                (composition, addTrackSel, @"soun", 0);
            SEL tracksSel = NSSelectorFromString(@"tracksWithMediaType:");
            SEL insertSel = NSSelectorFromString(
                @"insertTimeRange:ofTrack:atTime:error:");
            CMTime cursor = CMTimeMake(0, 600);
            for (NSURL *url in segments) {
                id asset = ((id (*)(id, SEL, id, id))objc_msgSend)
                    (assetCls, NSSelectorFromString(@"URLAssetWithURL:options:"),
                     url, nil);
                if (!asset) continue;
                CMTime duration = ((CMTime (*)(id, SEL))objc_msgSend)
                    (asset, NSSelectorFromString(@"duration"));
                if (!CMTIME_IS_VALID(duration) ||
                    CMTimeCompare(duration, CMTimeMake(0, 600)) <= 0)
                    continue;
                CMTimeRange range = CMTimeRangeMake(CMTimeMake(0, 600),
                                                    duration);
                NSArray *vTracks = ((id (*)(id, SEL, id))objc_msgSend)
                    (asset, tracksSel, @"vide");
                if ([vTracks isKindOfClass:[NSArray class]] && vTracks.count) {
                    NSError *err = nil;
                    BOOL ok = ((BOOL (*)(id, SEL, CMTimeRange, id, CMTime,
                                         NSError **))objc_msgSend)
                        (videoTrack, insertSel, range, vTracks.firstObject,
                         cursor, &err);
                    NSLog(@"[ResumeRec] insert video %@ ok=%d err=%@",
                          url.lastPathComponent, ok, err);
                }
                NSArray *aTracks = ((id (*)(id, SEL, id))objc_msgSend)
                    (asset, tracksSel, @"soun");
                if (audioTrack &&
                    [aTracks isKindOfClass:[NSArray class]] && aTracks.count) {
                    NSError *err = nil;
                    BOOL ok = ((BOOL (*)(id, SEL, CMTimeRange, id, CMTime,
                                         NSError **))objc_msgSend)
                        (audioTrack, insertSel, range, aTracks.firstObject,
                         cursor, &err);
                    NSLog(@"[ResumeRec] insert audio %@ ok=%d err=%@",
                          url.lastPathComponent, ok, err);
                }
                cursor = CMTimeAdd(cursor, duration);
            }
            if (CMTimeCompare(cursor, CMTimeMake(0, 600)) <= 0) {
                NSLog(@"[ResumeRec] composition empty");
                MM2RRCleanupFiles(segments);
                return;
            }
            NSURL *mergedURL = [NSURL fileURLWithPath:
                [MM2RRDir() stringByAppendingPathComponent:@"merged.MOV"]];
            [[NSFileManager defaultManager] removeItemAtURL:mergedURL
                                                      error:nil];

            // Passthrough 优先,失败退 HighestQuality(preset 字面量)。
            __block void (^tryExport)(NSString *, BOOL);
            tryExport = ^(NSString *preset, BOOL isFallback) {
                id session = ((id (*)(id, SEL, id, id))objc_msgSend)(
                    [exportCls alloc],
                    NSSelectorFromString(@"initWithAsset:presetName:"),
                    composition, preset);
                if (!session) {
                    NSLog(@"[ResumeRec] export session nil preset=%@", preset);
                    if (!isFallback)
                        tryExport(@"AVAssetExportPresetHighestQuality", YES);
                    else MM2RRCleanupFiles(segments);
                    return;
                }
                MM2KVCSet(session, @[@"outputURL"], mergedURL);
                // AVFileTypeQuickTimeMovie
                MM2KVCSet(session, @[@"outputFileType"],
                          @"com.apple.quicktime-movie");
                SEL exportSel = NSSelectorFromString(
                    @"exportAsynchronouslyWithCompletionHandler:");
                void (^done)(void) = ^{
                    BOOL statusFound = NO;
                    NSInteger status = MM2KVCInt(session, @[@"status"],
                                                 &statusFound);
                    id error = MM2KVC(session, @[@"error"]);
                    NSLog(@"[ResumeRec] export preset=%@ status=%ld err=%@",
                          preset, (long)status, error);
                    // AVAssetExportSessionStatusCompleted = 3
                    if (statusFound && status == 3) {
                        MM2RRWriteToLibrary(mergedURL, sessionStart, segments);
                    } else if (!isFallback) {
                        [[NSFileManager defaultManager]
                            removeItemAtURL:mergedURL error:nil];
                        tryExport(@"AVAssetExportPresetHighestQuality", YES);
                    } else {
                        MM2RRCleanupFiles(segments);
                        MM2RRCleanupFiles(@[mergedURL]);
                    }
                };
                ((void (*)(id, SEL, id))objc_msgSend)(session, exportSel, done);
            };
            tryExport(@"AVAssetExportPresetPassthrough", NO);
        } @catch (NSException *e) {
            NSLog(@"[ResumeRec] merge exception %@", e);
            MM2RRCleanupFiles(segments);
        }
    });
}

// 快照当前分段并清状态,再合成(新录制不与合成互相干扰)。
static void MM2RRMergeSnapshot(void) {
    NSArray<NSURL *> *segments = [rrSegments copy];
    NSDate *sessionStart = rrSessionStart;
    [rrSegments removeAllObjects];
    rrArmed = NO;
    rrFlipTime = nil;
    rrSessionStart = nil;
    rrResuming = NO;
    rrGeneration++;
    MM2RRMerge(segments, sessionStart);
}

#pragma mark 续录尝试

// NSInvocation 调 startRecording 或 pressShutterButtonWithTouchUpDelay:
// (照逆向:不设参,参数槽为零值)。目标依次 VC / captureController /
// captureEngine。返回是否成功发出调用。
static BOOL MM2RRTryResumeOnce(void) {
    id vc = rrVC;
    if (!vc) return NO;
    NSMutableArray *targets = [NSMutableArray arrayWithObject:vc];
    id controller = MM2KVC(vc, @[@"_captureController", @"captureController",
                                 @"_captureEngine", @"captureEngine"]);
    if (controller) [targets addObject:controller];
    NSArray<NSString *> *selNames = @[@"startRecording",
                                      @"pressShutterButtonWithTouchUpDelay:"];
    for (NSString *name in selNames) {
        SEL sel = NSSelectorFromString(name);
        for (id target in targets) {
            if (![target respondsToSelector:sel]) continue;
            NSMethodSignature *sig = [target methodSignatureForSelector:sel];
            if (!sig) continue;
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            inv.target = target;
            inv.selector = sel;
            // 不设参(与原包一致)。
            @try {
                [inv invoke];
                NSLog(@"[ResumeRec] resume invoke %@ on %@",
                      name, NSStringFromClass([target class]));
                return YES;
            } @catch (NSException *e) {
                NSLog(@"[ResumeRec] resume invoke exception %@", e);
            }
        }
    }
    return NO;
}

// 主队列 10 次续录尝试,延迟 0.5+i*0.45;6s 超时未 didStart 则失败合成。
static void MM2RRScheduleResume(void) {
    rrResuming = YES;
    NSInteger gen = ++rrGeneration;
    for (NSInteger i = 0; i < 10; i++) {
        NSTimeInterval delay = 0.5 + i * 0.45;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delay * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (gen != rrGeneration || !rrResuming) return;
                BOOL found = NO;
                if (MM2IsRecording(rrVC, &found) && found) return;
                MM2RRTryResumeOnce();
            });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(6.0 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (gen != rrGeneration || !rrResuming) return;
            NSLog(@"[ResumeRec] resume timeout, segments=%lu",
                  (unsigned long)rrSegments.count);
            rrResuming = NO;
            if (rrSegments.count >= 2) MM2RRMergeSnapshot();
            else MM2RRReset(YES);
        });
}

#pragma mark 三 hook

static void MM2RRFlip(id self, SEL _cmd, id sender) {
    if (MM2ResumeOn()) {
        BOOL found = NO;
        BOOL recording = MM2IsRecording(self, &found);
        // 探不到录制态时按录像中处理(近似):翻转打断只在录像时有意义,
        // 多记一次 flipNear 的代价是 15s 内 interrupted 会尝试续录。
        if (!found || recording) {
            rrArmed = YES;
            rrVC = self;
            rrFlipTime = [NSDate date];
            NSLog(@"[ResumeRec] flip while recording armed");
        }
    }
    if (rrOrigFlip)
        ((void (*)(id, SEL, id))rrOrigFlip)(self, _cmd, sender);
}

static void MM2RRDidStart(id self, SEL _cmd, id output, NSURL *url,
                          NSArray *connections) {
    if (rrOrigDidStart)
        ((void (*)(id, SEL, id, id, id))rrOrigDidStart)
            (self, _cmd, output, url, connections);
    if (!MM2ResumeOn()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!rrSegments) rrSegments = [NSMutableArray array];
        // 会话过期(>1 小时)清旧分段,防下次录制误合成/误删
        if (rrSessionStart &&
            [[NSDate date] timeIntervalSinceDate:rrSessionStart] > 3600)
            MM2RRReset(YES);
        if (!rrSessionStart)
            rrSessionStart = [NSDate dateWithTimeIntervalSinceNow:-10.0];
        if (rrResuming) {
            NSLog(@"[ResumeRec] resume succeeded");
            rrResuming = NO;
            rrGeneration++; // 取消剩余尝试与超时
        }
    });
}

static void MM2RRDidFinish(id self, SEL _cmd, id output, NSURL *url,
                           NSArray *connections, NSError *error) {
    NSURL *copyURL = nil;
    // 仅翻转续录会话(armed/已有分段)才复制分段,普通录像不整文件拷贝
    if (MM2ResumeOn() && url && (rrArmed || rrResuming ||
        (rrSegments && rrSegments.count))) {
        // orig 前先复制分段:orig 可能把原文件移走/入库。
        @try {
            NSString *name = [NSString stringWithFormat:@"seg-%lld-%lu.MOV",
                (long long)([[NSDate date] timeIntervalSince1970] * 1000.0),
                (unsigned long)(rrSegments ? rrSegments.count : 0)];
            copyURL = [NSURL fileURLWithPath:
                [MM2RRDir() stringByAppendingPathComponent:name]];
            NSError *copyErr = nil;
            if (![[NSFileManager defaultManager] copyItemAtURL:url
                                                         toURL:copyURL
                                                         error:&copyErr]) {
                NSLog(@"[ResumeRec] copy segment failed %@", copyErr);
                copyURL = nil;
            }
        } @catch (NSException *e) {
            NSLog(@"[ResumeRec] copy segment exception %@", e);
            copyURL = nil;
        }
    }
    if (rrOrigDidFinish)
        ((void (*)(id, SEL, id, id, id, id))rrOrigDidFinish)
            (self, _cmd, output, url, connections, error);
    if (!MM2ResumeOn()) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (!rrSegments) rrSegments = [NSMutableArray array];
        if (!rrSessionStart)
            rrSessionStart = [NSDate dateWithTimeIntervalSinceNow:-10.0];
        if (copyURL) [rrSegments addObject:copyURL];
        BOOL interrupted = error &&
            [error.domain isEqualToString:@"AVFoundationErrorDomain"] &&
            error.code == -11818;
        BOOL flipNear = rrFlipTime &&
            [[NSDate date] timeIntervalSinceDate:rrFlipTime] <= 15.0;
        NSLog(@"[ResumeRec] finish error=%@ interrupted=%d flipNear=%d "
              @"armed=%d segments=%lu", error, interrupted, flipNear,
              rrArmed, (unsigned long)rrSegments.count);
        if (interrupted && flipNear) {
            MM2RRScheduleResume();
        } else if (interrupted) {
            // 非翻转打断:不清 segments 不合成,等后续正常停止再处理。
            NSLog(@"[ResumeRec] interrupted not near flip, keep segments");
        } else {
            // 正常停止:>=2 延迟 2.5s 合成;<2 删副本清状态。
            if (rrSegments.count >= 2) {
                NSArray<NSURL *> *segments = [rrSegments copy];
                NSDate *sessionStart = rrSessionStart;
                [rrSegments removeAllObjects];
                rrArmed = NO;
                rrFlipTime = nil;
                rrSessionStart = nil;
                rrResuming = NO;
                rrGeneration++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(2.5 * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{
                        MM2RRMerge(segments, sessionStart);
                    });
            } else {
                MM2RRReset(YES);
            }
        }
    });
}

static BOOL mm2ResumeInstalled;
static void MM2InstallResumeRec(void) {
    if (mm2ResumeInstalled) return;
    MM2Dlopen("/System/Library/PrivateFrameworks/CameraUI.framework/CameraUI");
    MM2Dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation");
    MM2Dlopen("/System/Library/Frameworks/Photos.framework/Photos");
    Class vc = objc_getClass("CAMViewfinderViewController");
    Class engine = objc_getClass("CAMCaptureEngine");
    if (!vc && !engine) return; // 等 gate 回调/重试
    if (vc && engine) mm2ResumeInstalled = YES; // 缺一靠重试补装
    if (!rrSegments) rrSegments = [NSMutableArray array];
    if (vc)
        MMSwizzle(vc, NSSelectorFromString(@"_handleFlipButtonReleased:"),
                  (IMP)MM2RRFlip, &rrOrigFlip);
    if (engine) {
        MMSwizzle(engine, NSSelectorFromString(
            @"captureOutput:didStartRecordingToOutputFileAtURL:fromConnections:"),
            (IMP)MM2RRDidStart, &rrOrigDidStart);
        MMSwizzle(engine, NSSelectorFromString(
            @"captureOutput:didFinishRecordingToOutputFileAtURL:fromConnections:error:"),
            (IMP)MM2RRDidFinish, &rrOrigDidFinish);
    }
}

#pragma mark - 分流与 ctor

// 幂等:各段 installed 标志防重复 swizzle;类未加载时不置位,
// gate 变化回调与 ctor 延迟重试会再进来补装。hook 内实时判开关,
// 故开关切换无需重装。
void MMInstallMore2(void) {
    NSString *bundleID = MMBundleID() ?: [NSBundle mainBundle].bundleIdentifier;
    // 非目标进程(Spotlight/Photos 等)不打 install 行:多进程分片
    // 交错会冲掉相机关键行(CI167 日志实锤)。
    if ([bundleID isEqualToString:@"com.apple.springboard"] ||
        [bundleID isEqualToString:@"com.apple.camera"] ||
        [bundleID isEqualToString:@"com.tencent.xin"])
    MM2ProbeLog([NSString stringWithFormat:
        @"install CI177 bundle=%@ fsP=%d fsV=%d mute=%d wx=%d finder=%d fsFinder=%d "
        @"preview=%d videoPreview=%d photoSettings=%d photoOutput=%d",
        bundleID, MM2FullscreenPhotoOn(), MM2FullscreenVideoOn(),
        MM2ShutterMuteOn(), MM2WeChatMuteOn(),
        objc_getClass("CAMViewfinderView") != nil,
        objc_getClass("CAMFullscreenViewfinder") != nil,
        objc_getClass("CAMPreviewView") != nil,
        objc_getClass("CAMVideoPreviewView") != nil,
        objc_getClass("AVCapturePhotoSettings") != nil,
        objc_getClass("AVCapturePhotoOutput") != nil]);
    if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        MM2ProbeInstallRelayReceiver(); // 探针日志中继落盘
        MM2InstallTVLock();
        // CI177:撤 SpringBoard 代播静音(proc=3)。相机/微信进程内
        // MSHookFunction CI174 已验证静音有效,代播冗余;CI176
        // 相机 gate=0 拍照仍无声,SB 代播读旧门控吞声是头号
        // 嫌疑(其判定两开关都开才吞,wx 开着时 SB 若读到
        // mute 旧值 YES 即吞)。撤后只靠进程内钩,关即恢复。
    } else if ([bundleID isEqualToString:@"com.apple.camera"]) {
        MM2InstallCamera();
        MM2InstallResumeRec();
        // 进相机即显示探针(独立窗口,scene 未就绪靠重试补建)
        MM2ProbeShow(nil, [NSString stringWithFormat:
            @"PROBE CI177 install camera fsP=%d fsV=%d mute=%d wx=%d mode=%ld",
            MM2FullscreenPhotoOn(), MM2FullscreenVideoOn(),
            MM2ShutterMuteOn(), MM2WeChatMuteOn(),
            (long)MM2CurrentCaptureMode()]);
    } else if ([bundleID isEqualToString:@"com.tencent.xin"]) {
        MM2InstallWeChatMute(); // 微信只装 AudioServices 静音,不弹探针窗
    }
}

__attribute__((constructor)) static void MM2Init(void) {
    @autoreleasepool {
        MMGateInit();
        NSString *bundleID = MMBundleID()
            ?: [NSBundle mainBundle].bundleIdentifier;
        if (![bundleID isEqualToString:@"com.apple.springboard"] &&
            ![bundleID isEqualToString:@"com.apple.camera"] &&
            ![bundleID isEqualToString:@"com.tencent.xin"])
            return;
        MMInstallMore2();
        // 私有类可能晚于 ctor 加载:延迟重试补装(已装段幂等跳过)。
        for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallMore2(); });
        }
    }
}
