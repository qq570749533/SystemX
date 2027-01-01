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
#import <math.h>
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
static BOOL MM2IsRecording(id vc, BOOL *found) {
    if (found) *found = NO;
    BOOL f = NO;
    BOOL v = MM2KVCBool(vc, @[@"isRecording", @"_isRecording", @"recording"], &f);
    if (f) { if (found) *found = YES; return v; }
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
static BOOL mm2Aspect169Applied;
static void MM2ApplyAspect169(id vc) {
    if (!MM2CamOn()) { mm2Aspect169Applied = NO; return; }
    // 不再进程内只应用一次:viewDidAppear 时 graph 未就绪会空转,
    // 之后切模式仍是 4:3(真机实锤)。每次 appear/切模式都校正。
    @try {
        SEL getSel = NSSelectorFromString(@"photoModeAspectRatioCrop");
        SEL setSel = NSSelectorFromString(
            @"_handleUserChangedToAspectRatioCrop:");
        if (![vc respondsToSelector:setSel]) return;
        NSInteger cur = 0;
        if ([vc respondsToSelector:getSel])
            cur = ((NSInteger (*)(id, SEL))objc_msgSend)(vc, getSel);
        if (cur != 2)
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(vc, setSel, 2);
        mm2Aspect169Applied = YES;
        // graph 晚就绪时首调可能被吞,延迟再校正一次
        __weak id weakVC = vc;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            id v = weakVC;
            if (!v || !MM2CamOn()) return;
            @try {
                NSInteger c = [v respondsToSelector:getSel]
                    ? ((NSInteger (*)(id, SEL))objc_msgSend)(v, getSel) : 2;
                if (c != 2 && [v respondsToSelector:setSel])
                    ((void (*)(id, SEL, NSInteger))objc_msgSend)(v, setSel, 2);
            } @catch (__unused NSException *e) {}
        });
    } @catch (__unused NSException *e) {}
}
static void MM2ApplyPreviewGravity(id videoPreviewView) {
    if (!videoPreviewView) return;
    @try {
        id layer = MM2KVC(videoPreviewView,
                          @[@"videoPreviewLayer", @"_videoPreviewLayer"]);
        if (!layer) return;
        SEL sel = NSSelectorFromString(@"setVideoGravity:");
        if (![layer respondsToSelector:sel]) return;
        // AVLayerVideoGravityResizeAspectFill / ResizeAspect 字面量
        NSString *gravity = MM2CamOn()
            ? @"AVLayerVideoGravityResizeAspectFill"
            : @"AVLayerVideoGravityResizeAspect";
        ((void (*)(id, SEL, id))objc_msgSend)(layer, sel, gravity);
    } @catch (__unused NSException *e) {}
}
static void MM2HideReticleMasks(id reticle) {
    if (!MM2CamOn() || !reticle) return;
    for (NSString *key in @[@"__topMaskingView", @"__bottomMaskingView"]) {
        id mask = MM2KVC(reticle, @[key]);
        if ([mask isKindOfClass:[UIView class]])
            ((UIView *)mask).hidden = YES;
    }
}
static void MM2SetViewportFrame(id self, SEL _cmd, CGRect frame) {
    if (MM2CamOn() && [self isKindOfClass:[UIView class]])
        frame = [(UIView *)self bounds];
    if (camOrigSetViewportFrame)
        ((void (*)(id, SEL, CGRect))camOrigSetViewportFrame)
            (self, _cmd, frame);
}
static void MM2SetOverlayFrame(id self, SEL _cmd, CGRect frame) {
    if (MM2CamOn() && [self isKindOfClass:[UIView class]])
        frame = [(UIView *)self bounds];
    if (camOrigSetOverlayFrame)
        ((void (*)(id, SEL, CGRect))camOrigSetOverlayFrame)
            (self, _cmd, frame);
}
static void MM2ReticleInsets(id self, SEL _cmd, double top, double bottom,
                             BOOL animated) {
    if (MM2CamOn()) { top = 0; bottom = 0; }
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
    if (!MM2CamOn()) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    SEL flipSel = NSSelectorFromString(@"_handleFlipButtonReleased:");
    if ([self respondsToSelector:flipSel])
        ((void (*)(id, SEL, id))objc_msgSend)(self, flipSel, nil);
}
static BOOL MM2GestureSimultaneous(id self, SEL _cmd, id gesture, id other) {
    // 只为双击切镜头放行同时识别;关开关/其它手势不改相机仲裁
    if (!MM2CamOn()) return NO;
    return [gesture isKindOfClass:[UITapGestureRecognizer class]] &&
           ((UITapGestureRecognizer *)gesture).numberOfTapsRequired == 2;
}

static char mm2KeyDoubleTapGesture;
static void MM2EnsureDoubleTap(id vc) {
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

// 快门声:AVCapturePhotoSettings -shutterSound 假设返回 BOOL,开时返回 NO。
// 待真机验证:若实际签名是 id/其它标量,此 hook 必须改(误写签名会崩)。
static BOOL MM2ShutterSound(id self, SEL _cmd) {
    if (MM2CamOn()) return NO;
    if (camOrigShutterSound)
        return ((BOOL (*)(id, SEL))camOrigShutterSound)(self, _cmd);
    return NO;
}

#pragma mark 录制计时毫秒(mode3)

// CAMElapsedTimeView ivar:KVC __startTime(NSDate)/__updateTimer(NSTimer)/
// _timeLabel(UILabel)。键名逐个兜底,写不进 ivar 时退关联对象。
static char mm2KeyElapsedStart, mm2KeyElapsedTimer, mm2KeyElapsedPauseDate;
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
    if (!MM2CamOn()) {
        if (camOrigElapsedUpdate)
            ((void (*)(id, SEL))camOrigElapsedUpdate)(self, _cmd);
        return;
    }
    @try {
        NSDate *start = MM2ElapsedStartDate(self);
        if (!start) return;
        NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:start];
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
        id label = MM2KVC(self, @[@"timeLabel", @"_timeLabel", @"__timeLabel"]);
        if (label && [label respondsToSelector:@selector(setText:)])
            ((void (*)(id, SEL, id))objc_msgSend)(label, @selector(setText:), text);
    } @catch (__unused NSException *e) {}
}

// timer 回调:原类 _updateForTimer: 若存在就用它(它内部调 _updateText,
// 已被上面 hook 成毫秒版);不存在则用新增 mm2ElapsedTick: 直调 hook 版。
static void MM2ElapsedTick(id self, SEL _cmd, id timer) {
    MM2ElapsedUpdateText(self, NSSelectorFromString(@"_updateText"));
}
static void MM2ElapsedStartTimer(id self, SEL _cmd) {
    if (!MM2CamOn()) {
        if (camOrigElapsedStart)
            ((void (*)(id, SEL))camOrigElapsedStart)(self, _cmd);
        return;
    }
    @try {
        [MM2ElapsedTimer(self) invalidate];
        MM2ElapsedSetStartDate(self, [NSDate date]);
        SEL tickSel = NSSelectorFromString(@"_updateForTimer:");
        if (![self respondsToSelector:tickSel])
            tickSel = NSSelectorFromString(@"mm2ElapsedTick:");
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.01
                                                 target:self
                                               selector:tickSel
                                               userInfo:nil
                                                repeats:YES];
        NSRunLoop *loop = [NSRunLoop mainRunLoop];
        [loop addTimer:timer forMode:NSDefaultRunLoopMode];
        [loop addTimer:timer forMode:UITrackingRunLoopMode];
        MM2ElapsedSetTimer(self, timer);
    } @catch (__unused NSException *e) {}
}
// 兜底:自建 timer 若没写进 ivar,orig stopTimer 停不掉它,这里先停再 orig。
static void MM2ElapsedStopTimer(id self, SEL _cmd) {
    if (MM2CamOn()) {
        @try { [MM2ElapsedTimer(self) invalidate]; }
        @catch (__unused NSException *e) {}
    }
    if (camOrigElapsedStop)
        ((void (*)(id, SEL))camOrigElapsedStop)(self, _cmd);
}
// 新增 pauseTimer/resumeTimer(录制暂停按钮联动计时):
// pause 冻结 fireDate 并记暂停时刻;resume 平移 __startTime 扣除暂停时长。
static void MM2ElapsedPauseTimer(id self, SEL _cmd) {
    @try {
        if (objc_getAssociatedObject(self, &mm2KeyElapsedPauseDate)) return;
        objc_setAssociatedObject(self, &mm2KeyElapsedPauseDate, [NSDate date],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MM2ElapsedTimer(self).fireDate = [NSDate distantFuture];
    } @catch (__unused NSException *e) {}
}
static void MM2ElapsedResumeTimer(id self, SEL _cmd) {
    @try {
        NSDate *pausedAt = objc_getAssociatedObject(self,
                                                    &mm2KeyElapsedPauseDate);
        if (!pausedAt) return;
        objc_setAssociatedObject(self, &mm2KeyElapsedPauseDate, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSDate *start = MM2ElapsedStartDate(self);
        if (start) {
            NSTimeInterval paused = [[NSDate date]
                timeIntervalSinceDate:pausedAt];
            MM2ElapsedSetStartDate(self,
                [start dateByAddingTimeInterval:paused]);
        }
        MM2ElapsedTimer(self).fireDate = [NSDate date];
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
static void MM2StartCapturing(id self, SEL _cmd, id request) {
    if (camOrigStartCapturing)
        ((void (*)(id, SEL, id))camOrigStartCapturing)(self, _cmd, request);
    if (MM2CamOn()) {
        MM2EnsurePauseButton(self, _cmd);
        // 录制刚开始 isCapturingVideo 可能还没翻转,延迟再同步一次。
        __weak id weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (weakSelf) MM2SyncPauseButton(weakSelf);
            });
    }
    if (!MM2CamOn() || !MM2FlashPredicate(self, nil)) return;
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
    if (MM2CamOn() && type == 0 && MM2FlashPredicate(self, config)) {
        BOOL found = NO;
        if (MM2IsRecording(self, &found) && found) return YES;
    }
    if (camOrigShouldShowInd)
        return ((BOOL (*)(id, SEL, NSInteger, id))camOrigShouldShowInd)
            (self, _cmd, type, config);
    return NO;
}
static BOOL MM2ShouldHideFlash(id self, SEL _cmd, id config) {
    if (MM2CamOn() && MM2FlashPredicate(self, config)) {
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
    if (MM2CamOn() && MM2FlashPredicate(self, config)) capturing = NO;
    if (camOrigUpdateTopBar)
        ((void (*)(id, SEL, id, BOOL, BOOL))camOrigUpdateTopBar)
            (self, _cmd, config, capturing, animated);
}
static void MM2HandleFlashIndicator(id self, SEL _cmd) {
    if (!MM2CamOn()) {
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
    if (!MM2CamOn()) {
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
    if (MM2CamOn() && mode == 2 && mm2FlashFlag) mode = 1;
    if (camOrigUserFlashMode)
        ((void (*)(id, SEL, NSInteger))camOrigUserFlashMode)
            (self, _cmd, mode);
}
static BOOL MM2IsCapturingVideo(id self, SEL _cmd) {
    if (MM2CamOn() && mm2FlashFlag) return NO;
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
// 原版暂停按钮(图2):底部左侧、与快门同排同大小的白圈暂停图标,
// 不是旧版快门上方 47pt 小钮。布局时在 host 子树找快门控件
// (CAMDynamicShutterControl/CUShutterButton)取其高度与中心 Y 对齐,
// 左边距 24;找不到退 68pt、贴底。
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
static void MM2LayoutPauseButton(id control) {
    UIButton *button = MM2PauseButtonOf(control);
    if (![button isKindOfClass:[UIView class]]) return;
    UIView *host = (UIView *)control;
    CGRect hb = host.bounds;
    if (hb.size.width <= 0 || hb.size.height <= 0) return;
    CGFloat size = 68.0;
    CGFloat centerY = hb.size.height - 74.0;
    CGFloat centerX = 24.0 + size / 2.0;
    UIView *shutter = MM2FindShutterView(host, button);
    if (shutter) {
        CGRect sf = [shutter convertRect:shutter.bounds toView:host];
        if (CGRectGetHeight(sf) >= 40.0 &&
            CGRectGetMidY(sf) > hb.size.height / 2.0) {
            // 与快门同大小但封顶 68(DynamicShutter 容器比快门圈大)
            size = MIN(CGRectGetHeight(sf), 68.0);
            centerY = CGRectGetMidY(sf);
            centerX = 24.0 + size / 2.0;
        }
    }
    // 与右侧缩略图/翻转按钮镜像对齐:找同排右侧按钮取其中心镜像
    UIView *right = nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithArray:host.subviews];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        if (v == button || v == shutter || v.hidden || v.alpha <= 0.01) continue;
        CGRect vf = [v convertRect:v.bounds toView:host];
        if (CGRectGetMidX(vf) > hb.size.width * 0.75 &&
            fabs(CGRectGetMidY(vf) - centerY) < 30.0 &&
            CGRectGetWidth(vf) >= 36.0 && CGRectGetWidth(vf) <= 96.0 &&
            CGRectGetHeight(vf) >= 36.0 && CGRectGetHeight(vf) <= 96.0) {
            if (!right || CGRectGetWidth(vf) <
                CGRectGetWidth([right convertRect:right.bounds toView:host]))
                right = v;
        }
    }
    if (right) {
        CGRect rf = [right convertRect:right.bounds toView:host];
        centerX = hb.size.width - CGRectGetMidX(rf);
        centerY = CGRectGetMidY(rf);
        size = MIN(MAX(CGRectGetHeight(rf), 56.0), 68.0);
    }
    button.frame = CGRectMake(centerX - size / 2.0,
                              centerY - size / 2.0, size, size);
    button.layer.cornerRadius = size / 2.0;
    UIView *icon = [button viewWithTag:2024];
    if (icon) icon.frame = button.bounds;
}
static id MM2BottomBar(id vc) {
    id viewfinder = MM2KVC(vc, @[@"viewfinderView", @"_viewfinderView"]);
    id bar = viewfinder ? MM2KVC(viewfinder, @[@"bottomBar", @"_bottomBar"])
                        : nil;
    if (!bar) bar = MM2KVC(vc, @[@"bottomBar", @"_bottomBar"]);
    return bar;
}
static void MM2SyncPauseButton(id vc); // 前置声明
static void MM2EnsurePauseButton(id self, SEL _cmd) {
    if (!MM2CamOn()) return;
    if (![self isKindOfClass:[UIViewController class]]) return;
    @try {
        UIButton *button = MM2PauseButtonOf(self);
        if (!button) {
            // 图2原版:透明底白圈(边宽4)+白色暂停图标,与快门同大小。
            button = [UIButton buttonWithType:UIButtonTypeCustom];
            button.backgroundColor = [UIColor clearColor];
            button.layer.borderColor = [UIColor whiteColor].CGColor;
            button.layer.borderWidth = 4.0;
            button.layer.cornerRadius = 34.0;
            UIImageSymbolConfiguration *cfg =
                [UIImageSymbolConfiguration
                    configurationWithPointSize:30.0
                                        weight:UIImageSymbolWeightSemibold];
            UIImageView *icon = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"pause.fill"
                        withConfiguration:cfg]];
            icon.tintColor = [UIColor whiteColor];
            icon.contentMode = UIViewContentModeCenter;
            icon.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                    UIViewAutoresizingFlexibleHeight;
            icon.tag = 2024;
            icon.frame = button.bounds;
            [button addSubview:icon];
            button.exclusiveTouch = YES;
            [button addTarget:self
                       action:NSSelectorFromString(
                           @"handlePauseResumeDuringVideoButtonPressed:")
             forControlEvents:UIControlEventTouchUpInside];
            MM2SetPauseButtonOf(self, button);
        }
        // 原版嵌进 bottomBar(_shouldCreateAndEmbedControls 时),
        // 否则嵌 dynamicShutterControl;旧版嵌小控件导致压快门。
        id hostObj = MM2BottomBar(self);
        if (![hostObj isKindOfClass:[UIView class]])
            hostObj = MM2DynamicShutterControl(self);
        UIView *host = [hostObj isKindOfClass:[UIView class]]
            ? (UIView *)hostObj : [(UIViewController *)self view];
        if (host && button.superview != host) [host addSubview:button];
        if (hostObj && [hostObj isKindOfClass:[UIView class]]) {
            MM2SetPauseButtonOf(hostObj, button);
            MM2LayoutPauseButton(hostObj);
        } else if (host) {
            CGRect hb = host.bounds;
            button.frame = CGRectMake(24.0, hb.size.height - 108.0,
                                      68.0, 68.0);
        }
        MM2SyncPauseButton(self);
    } @catch (__unused NSException *e) {}
}
// 同步显隐与图标:录制中显示;暂停时 play.fill,否则 pause.fill。
static void MM2SyncPauseButton(id vc) {
    UIButton *button = MM2PauseButtonOf(vc);
    if (!button) return;
    if (!MM2CamOn()) { button.hidden = YES; return; }
    BOOL recFound = NO;
    BOOL recording = MM2IsRecording(vc, &recFound);
    BOOL pausedFound = NO;
    BOOL paused = MM2RecordingPaused(vc, &pausedFound);
    BOOL show = recFound ? (recording || paused) : paused;
    button.hidden = !show;
    button.alpha = show ? 1.0 : 0.0;
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:30.0 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = (UIImageView *)[button viewWithTag:2024];
    if ([icon isKindOfClass:[UIImageView class]])
        icon.image = [UIImage systemImageNamed:
            (paused ? @"play.fill" : @"pause.fill") withConfiguration:cfg];
    if (button.superview) MM2LayoutPauseButton(button.superview);
}
static void MM2SyncPauseButtonIMP(id self, SEL _cmd) {
    MM2SyncPauseButton(self);
}
// 原版点按:_captureController -> _captureEngine -> movieFileOutput。
static void MM2PauseButtonTapped(id self, SEL _cmd, id sender) {
    if (!MM2CamOn()) return;
    @try {
        id controller = MM2KVC(self, @[@"_captureController",
                                       @"captureController"]);
        BOOL ctmFound = NO;
        if (controller &&
            MM2CallBool(controller,
                        NSSelectorFromString(@"isCapturingCTMVideo"),
                        &ctmFound) && ctmFound)
            return;
        id engine = controller
            ? MM2KVC(controller, @[@"_captureEngine", @"captureEngine"])
            : nil;
        id out = engine ? MM2KVC(engine, @[@"movieFileOutput",
                                           @"_movieFileOutput"]) : nil;
        if (!out) out = MM2MovieFileOutput(self);
        if (!out) return;
        BOOL pausedFound = NO;
        BOOL paused = MM2CallBool(out,
            NSSelectorFromString(@"isRecordingPaused"), &pausedFound);
        if (!pausedFound) {
            BOOL f = NO;
            paused = MM2RecordingPaused(self, &f);
        }
        id elapsed = MM2ElapsedView(self);
        if (paused) {
            SEL tSel = NSSelectorFromString(@"resumeTimer");
            if (elapsed && [elapsed respondsToSelector:tSel])
                ((void (*)(id, SEL))objc_msgSend)(elapsed, tSel);
            SEL sel = NSSelectorFromString(@"resumeRecording");
            if ([out respondsToSelector:sel])
                ((void (*)(id, SEL))objc_msgSend)(out, sel);
        } else {
            BOOL recFound = NO;
            BOOL recording = MM2CallBool(out,
                NSSelectorFromString(@"isRecording"), &recFound);
            if (recFound && !recording) return;
            SEL tSel = NSSelectorFromString(@"pauseTimer");
            if (elapsed && [elapsed respondsToSelector:tSel])
                ((void (*)(id, SEL))objc_msgSend)(elapsed, tSel);
            SEL sel = NSSelectorFromString(@"pauseRecording");
            if ([out respondsToSelector:sel])
                ((void (*)(id, SEL))objc_msgSend)(out, sel);
        }
        // 图标立即翻转,不等系统回调。
        UIButton *button = MM2PauseButtonOf(self);
        if (button) {
            UIImageSymbolConfiguration *cfg =
                [UIImageSymbolConfiguration configurationWithPointSize:30.0 weight:UIImageSymbolWeightSemibold];
            UIImageView *icon = (UIImageView *)[button viewWithTag:2024];
            if ([icon isKindOfClass:[UIImageView class]])
                icon.image = [UIImage systemImageNamed:
                    (paused ? @"pause.fill" : @"play.fill")
                    withConfiguration:cfg];
            button.hidden = NO;
            button.alpha = 1.0;
        }
    } @catch (__unused NSException *e) {}
}
// CAMDynamicShutterControl layoutSubviews:原版在此布局暂停按钮。
static void MM2DynLayoutSubviews(id self, SEL _cmd) {
    if (camOrigDynLayout)
        ((void (*)(id, SEL))camOrigDynLayout)(self, _cmd);
    if (MM2CamOn()) MM2LayoutPauseButton(self);
}
// _showControls/_hideControls:orig 后同步暂停按钮显隐(原版挂载点)。
static void MM2ShowControlsCfg(id self, SEL _cmd, id config, BOOL animated) {
    if (camOrigShowControlsCfg)
        ((void (*)(id, SEL, id, BOOL))camOrigShowControlsCfg)
            (self, _cmd, config, animated);
    if (MM2CamOn()) { MM2EnsurePauseButton(self, _cmd); MM2EnsureTapConfigGesture(self); }
}
static void MM2ShowControlsMode(id self, SEL _cmd, NSInteger mode,
                                NSInteger device, BOOL animated) {
    if (camOrigShowControlsMode)
        ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))
            camOrigShowControlsMode)(self, _cmd, mode, device, animated);
    if (MM2CamOn()) { MM2EnsurePauseButton(self, _cmd); MM2EnsureTapConfigGesture(self); }
}
static void MM2HideControlsCfg(id self, SEL _cmd, id config, BOOL animated) {
    if (camOrigHideControlsCfg)
        ((void (*)(id, SEL, id, BOOL))camOrigHideControlsCfg)
            (self, _cmd, config, animated);
    if (MM2CamOn()) MM2SyncPauseButton(self);
}
static void MM2HideControlsMode(id self, SEL _cmd, NSInteger mode,
                                NSInteger device, BOOL animated) {
    if (camOrigHideControlsMode)
        ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))
            camOrigHideControlsMode)(self, _cmd, mode, device, animated);
    if (MM2CamOn()) MM2SyncPauseButton(self);
}

#pragma mark 点按帧率选配置(随相机增强开关)

static BOOL MM2TapConfigOn(void) {
    return MM2CamOn(); // 已与相机增强合并为一个开关
}
static BOOL MM2InteractiveFmt(id self, SEL _cmd) {
    if (MM2CamOn())
        return YES;
    if (camOrigInteractiveFmt)
        return ((BOOL (*)(id, SEL))camOrigInteractiveFmt)(self, _cmd);
    return NO;
}

// 配置支持探针:isSupportedVideoConfiguration:forMode:device:
// 依次在 capabilities 对象 / CAMCaptureCapabilities 类 / VC 上找,
// 签名 BOOL(NSInteger,NSInteger,NSInteger)。取不到 fail-closed。
static BOOL MM2ConfigSupported(id vc, NSInteger cfg, NSInteger mode,
                               NSInteger device, BOOL *found) {
    if (found) *found = NO;
    SEL sel = NSSelectorFromString(
        @"isSupportedVideoConfiguration:forMode:device:");
    NSMutableArray *targets = [NSMutableArray array];
    id caps = MM2KVC(vc, @[@"captureCapabilities", @"_captureCapabilities",
                           @"capabilities", @"_capabilities"]);
    if (caps) [targets addObject:caps];
    Class capsCls = objc_getClass("CAMCaptureCapabilities");
    if (capsCls) [targets addObject:(id)capsCls];
    if (vc) [targets addObject:vc];
    for (id target in targets) {
        if ([target respondsToSelector:sel]) {
            if (found) *found = YES;
            return ((BOOL (*)(id, SEL, NSInteger, NSInteger, NSInteger))
                    objc_msgSend)(target, sel, cfg, mode, device);
        }
    }
    return NO;
}

// 新增 VC 方法:点帧率指示器弹配置列表(0-14,支持过滤),选中写
// CFPreferences com.apple.camera 的 CAMUserPreferenceVideoConfiguration
// 并 readUserPreferencesAndHandleChangesWithOverrides: 刷新。
// 配置编号对应分辨率/帧率的文案未逆向确认,暂用「配置 N」占位。
static void MM2TapConfig(id self, SEL _cmd, UIGestureRecognizer *gesture) {
    if (!MM2TapConfigOn()) return;
    if (gesture && gesture.state != UIGestureRecognizerStateEnded) return;
    if (![self isKindOfClass:[UIViewController class]]) return;
    @try {
        // 原版从 _currentGraphConfiguration 取 mode/device。
        id graphConfig = MM2KVC(self, @[@"_currentGraphConfiguration",
                                        @"currentGraphConfiguration"]);
        BOOL modeFound = NO, devFound = NO;
        NSInteger mode = graphConfig
            ? MM2KVCInt(graphConfig, @[@"mode", @"_mode"], &modeFound) : 0;
        NSInteger device = graphConfig
            ? MM2KVCInt(graphConfig, @[@"device", @"_device"], &devFound) : 0;
        if (!modeFound)
            mode = MM2KVCInt(self, @[@"_currentMode", @"currentMode"],
                             &modeFound);
        if (!devFound)
            device = MM2KVCInt(self, @[@"_currentDevice", @"currentDevice"],
                               &devFound);
        if (!modeFound) { mode = 1; modeFound = YES; } // 视频模式兜底
        if (!devFound) { device = 0; devFound = YES; }
        NSMutableArray<NSNumber *> *supported = [NSMutableArray array];
        for (NSInteger cfg = 0; cfg <= 14; cfg++) {
            BOOL found = NO;
            BOOL ok = MM2ConfigSupported(self, cfg, mode, device, &found);
            // 探针不存在不再 fail-closed 静默无反应(真机点按没反应):
            // 全部列出供选,选中写偏好+刷新,无效配置系统自行忽略。
            if (!found || ok) [supported addObject:@(cfg)];
        }
        if (!supported.count) return;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"视频配置"
                             message:nil
                      preferredStyle:UIAlertControllerStyleActionSheet];
        __weak id weakSelf = self;
        for (NSNumber *num in supported) {
            NSInteger cfg = num.integerValue;
            [alert addAction:[UIAlertAction
                actionWithTitle:[NSString stringWithFormat:@"配置 %ld",
                                 (long)cfg]
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                CFPreferencesSetAppValue(
                    CFSTR("CAMUserPreferenceVideoConfiguration"),
                    (__bridge CFPropertyListRef)@(cfg),
                    CFSTR("com.apple.camera"));
                CFPreferencesAppSynchronize(CFSTR("com.apple.camera"));
                id vc = weakSelf;
                SEL sel = NSSelectorFromString(
                    @"readUserPreferencesAndHandleChangesWithOverrides:");
                // overrides 参数内容未确认,传 nil 待真机验证。
                if (vc && [vc respondsToSelector:sel]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(vc, sel, nil);
                } else {
                    id controller = MM2KVC(vc, @[@"_captureController",
                                                 @"captureController",
                                                 @"_captureEngine",
                                                 @"captureEngine"]);
                    if (controller && [controller respondsToSelector:sel])
                        ((void (*)(id, SEL, id))objc_msgSend)
                            (controller, sel, nil);
                }
            }]];
        }
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel handler:nil]];
        UIViewController *presenter = (UIViewController *)self;
        if (presenter.presentedViewController)
            presenter = presenter.presentedViewController;
        // iPad/横屏 actionSheet 需 popover 锚点,锚到取景器中央。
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
    UIView *parent = indicator.superview;
    if (parent && !objc_getAssociatedObject(parent, &mm2KeyTapConfigGesture)) {
        UITapGestureRecognizer *ptap = [[UITapGestureRecognizer alloc]
            initWithTarget:vc action:NSSelectorFromString(@"mm2TapConfig:")];
        ptap.numberOfTouchesRequired = 1;
        ptap.cancelsTouchesInView = NO;
        [parent addGestureRecognizer:ptap];
        objc_setAssociatedObject(parent, &mm2KeyTapConfigGesture, ptap,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static void MM2EnsureTapConfigGesture(id vc) {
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
    if (MM2CamOn()) {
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
    if (MM2CamOn() && (mode == 1 || mode == 2)) return NO;
    if (camOrigHideFramerateMode)
        return ((BOOL (*)(id, SEL, NSInteger, NSInteger))
                    camOrigHideFramerateMode)(self, _cmd, mode, device);
    return NO;
}
static void MM2CreateFramerate(id self, SEL _cmd) {
    if (camOrigCreateFramerate)
        ((void (*)(id, SEL))camOrigCreateFramerate)(self, _cmd);
    if (MM2CamOn()) MM2EnsureTapConfigGesture(self);
}
static void MM2CreateStatusInd(id self, SEL _cmd) {
    if (camOrigCreateStatusInd)
        ((void (*)(id, SEL))camOrigCreateStatusInd)(self, _cmd);
    if (MM2CamOn()) MM2EnsureTapConfigGesture(self);
}
static void MM2DidTapFramerate(id self, SEL _cmd, id indicator) {
    if (MM2CamOn()) { MM2TapConfig(self, _cmd, nil); return; }
    if (camOrigDidTapFramerate)
        ((void (*)(id, SEL, id))camOrigDidTapFramerate)(self, _cmd, indicator);
}
static void MM2DidTapResolution(id self, SEL _cmd, id indicator) {
    if (MM2CamOn()) { MM2TapConfig(self, _cmd, nil); return; }
    if (camOrigDidTapResolution)
        ((void (*)(id, SEL, id))camOrigDidTapResolution)(self, _cmd, indicator);
}
static NSInteger mm2FramerateOverride;
static NSInteger MM2FramesPerSecond(id self, SEL _cmd) {
    if (MM2CamOn() && mm2FramerateOverride) return mm2FramerateOverride;
    if (camOrigFramesPerSecond)
        return ((NSInteger (*)(id, SEL))camOrigFramesPerSecond)(self, _cmd);
    return 0;
}
static void MM2FramerateSetStyle(id self, SEL _cmd, NSInteger style) {
    if (MM2CamOn() && style == 0) {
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
    if (MM2CamOn()) MM2LayoutPauseButton(self);
}

#pragma mark VC 生命周期 hook(双击/暂停按钮/点按配置的挂载点)

static void MM2ViewDidAppear(id self, SEL _cmd, BOOL animated) {
    MMGateReload(); // 重开相机读最新开关,16:9 随总开关生效/恢复
    if (camOrigViewDidAppear)
        ((void (*)(id, SEL, BOOL))camOrigViewDidAppear)(self, _cmd, animated);
    if (!MM2CamOn()) { mm2Aspect169Applied = NO; return; }
    MM2ApplyAspect169(self);
    MM2EnsureDoubleTap(self);
    MM2EnsurePauseButton(self, _cmd);
    MM2EnsureTapConfigGesture(self);
    // 16:9 立即生效:强制取景器重新布局,不等切模式。
    UIView *view = [(UIViewController *)self view];
    [view setNeedsLayout];
    [view layoutIfNeeded];
}
static void MM2ViewWillAppear(id self, SEL _cmd, BOOL animated) {
    MMGateReload();
    if (camOrigViewWillAppear)
        ((void (*)(id, SEL, BOOL))camOrigViewWillAppear)(self, _cmd, animated);
    if (MM2CamOn()) MM2ApplyAspect169(self);
}
static void MM2ChangeMode(id self, SEL _cmd, NSInteger mode,
                          NSInteger device, BOOL animated) {
    if (camOrigChangeMode)
        ((void (*)(id, SEL, NSInteger, NSInteger, BOOL))camOrigChangeMode)
            (self, _cmd, mode, device, animated);
    if (MM2CamOn()) {
        MM2ApplyAspect169(self);
        MM2EnsureTapConfigGesture(self);
    }
}
static void MM2CreateControls(id self, SEL _cmd) {
    if (camOrigCreateControls)
        ((void (*)(id, SEL))camOrigCreateControls)(self, _cmd);
    if (!MM2CamOn()) return;
    MM2EnsurePauseButton(self, _cmd);
    MM2EnsureTapConfigGesture(self);
}
static void MM2UpdateVisibility(id self, SEL _cmd, BOOL animated) {
    if (camOrigUpdateVisibility)
        ((void (*)(id, SEL, BOOL))camOrigUpdateVisibility)
            (self, _cmd, animated);
    if (!MM2CamOn()) return;
    // 控件可能此时才建好:ensure 一次再同步显隐。
    MM2EnsurePauseButton(self, _cmd);
    MM2SyncPauseButton(self);
    MM2EnsureTapConfigGesture(self);
}

static BOOL mm2CamInstalled;
static void MM2InstallCamera(void) {
    if (mm2CamInstalled) return;
    MM2Dlopen("/System/Library/PrivateFrameworks/CameraUI.framework/CameraUI");
    MM2Dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation");
    Class vc = objc_getClass("CAMViewfinderViewController");
    if (!vc) return; // 等 gate 回调/重试
    // 核心类齐全才置位;缺类时先装已有的,未置位靠重试补(MMSwizzle 幂等)。
    if (objc_getClass("CAMElapsedTimeView") &&
        objc_getClass("CUCaptureController") &&
        objc_getClass("CAMCaptureCapabilities") &&
        objc_getClass("AVCapturePhotoSettings"))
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

    Class photoSettings = objc_getClass("AVCapturePhotoSettings");
    if (photoSettings)
        MMSwizzle(photoSettings, NSSelectorFromString(@"shutterSound"),
                  (IMP)MM2ShutterSound, &camOrigShutterSound);

    Class elapsed = objc_getClass("CAMElapsedTimeView");
    if (elapsed) {
        MMAddMethod(elapsed, NSSelectorFromString(@"pauseTimer"),
                    (IMP)MM2ElapsedPauseTimer, "v@:");
        MMAddMethod(elapsed, NSSelectorFromString(@"resumeTimer"),
                    (IMP)MM2ElapsedResumeTimer, "v@:");
        MMAddMethod(elapsed, NSSelectorFromString(@"mm2ElapsedTick:"),
                    (IMP)MM2ElapsedTick, "v@:@");
        MMSwizzle(elapsed, NSSelectorFromString(@"_updateText"),
                  (IMP)MM2ElapsedUpdateText, &camOrigElapsedUpdate);
        MMSwizzle(elapsed, NSSelectorFromString(@"startTimer"),
                  (IMP)MM2ElapsedStartTimer, &camOrigElapsedStart);
        MMSwizzle(elapsed, NSSelectorFromString(@"stopTimer"),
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
    if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        MM2InstallTVLock();
    } else if ([bundleID isEqualToString:@"com.apple.camera"]) {
        MM2InstallCamera();
        MM2InstallResumeRec();
    }
}

__attribute__((constructor)) static void MM2Init(void) {
    @autoreleasepool {
        MMGateInit();
        NSString *bundleID = MMBundleID()
            ?: [NSBundle mainBundle].bundleIdentifier;
        if (![bundleID isEqualToString:@"com.apple.springboard"] &&
            ![bundleID isEqualToString:@"com.apple.camera"])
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
