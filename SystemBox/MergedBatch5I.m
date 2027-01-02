// Batch5I 并入实现:Flashlight18 1.3.0(iya.banana.flashlight18,
// 仿 iOS 18 手电筒控制)。接口:#import "MergedMore.h"
// void MMInstallBatch5I(void),幂等、无 ctor —— 须由宿主在
// ctor/prefschanged/延迟重试时调用(同 Batch1-5 模式);私有类一律
// objc_getClass 动态查找,禁止直接引用私有类符号;非 UIKit 框架不
// 硬链(BaseBoardUI 用 dlopen,MSHookFunction 用 dlsym)。签名按真实
// 类型声明(标量/结构体禁止写 id),装 hook 前校验 type encoding。
// 关时一律走原 IMP、拆面板/浮窗、恢复被隐藏的原生子视图,并向
// mediaserverd 发恢复请求(见下)。
//
// 开关全部默认关(MMOnDefaultOff,缺键=关):
//   flashlight18Enabled            主开关
//   flashlight18AutoExpandEnabled  子项:手电筒打开时自动展开
//   flashlight18BeamTrialEnabled   子项:光束宽度(试验,mediaserverd)
//   原版三键 Enabled/AutoExpand/BeamTrialEnabled 缺键均默认开;
//   本移植主开关默认关,两个子项 MMOn 缺键默认开、显式 false
//   才关,设置页子项 default 亦为 true。数值键无(MMNumber
//   未用:原版无数值偏好)。
//
// 宿主接入前提(本文件不改其它文件,见交付报告):
//  1. 构建文件列表加入 MergedBatch5I.m;MergedMore 的
//     MMCallOptionalInstalls / ctor 需调用 MMInstallBatch5I();
//     MergedMore.h 需声明 void MMInstallBatch5I(void);
//     偏好白名单/notify gate 列表需加入上面三个键(默认关组)。
//  2. .ca 美术资源:原版从 mainBundle 的 Flashlight27.bundle 或
//     jbroot 下 Library/PreferenceBundles/Flashlight18Prefs.bundle/
//     Flashlight27.bundle/Flashlight-Dynamic.ca 加载
//     (BSUICAPackageView)。本移植素材与原版
//     Flashlight-Dynamic.ca 逐文件一致,随包解包到
//     SystemBoxPrefs.bundle/Flashlight27.bundle/ 下加载,
//     原版路径保留 fallback。原包另有 Flashlight-Leading-D83.ca
//     与 Flashlight-Leading-Expanded-D83.ca 两个 .ca,但原版
//     1.3.0 二进制无任何引用(未使用),故不随包。
//  3. 光束宽度:原版是独立 dylib 注入 mediaserverd。本文件含
//     mediaserverd 段(进程名 mediaserverd 时只跑该段),但宿主
//     主 dylib 链接 UIKit 且 Filter 无 mediaserverd;把
//     mediaserverd 加进主 Filter 会把整个 SystemBox 注入守护
//     进程,风险高、不建议。正确做法是宿主另出一个只含本文件
//     mediaserverd 段的瘦 dylib(或接受宽度不可用:面板宽度
//     指示器显示不可调节,与原版 mediaserverd 未就绪时一致)。
//  4. 与原版 iya.banana.flashlight18 冲突:同装会双 hook 同一
//     批方法,宿主 control 应 Conflicts 该标识。
//
// 逆向结论摘要(只读,产物 /tmp/fl18):
//  - 包:SpringBoard 主 dylib(217264 B,符号未剥离,13 个 F18*
//    类)+ mediaserverd 光束 dylib(71072 B)+ PreferenceBundles
//    里只有 Flashlight27.bundle 的 3 个 .ca 资源(无设置页二进制、
//    无入口 plist;WriteEnabled 等写偏好函数无调用者)。Depends
//    firmware >=15.0,<<18.0。偏好域 iya.banana.flashlight18,
//    键 Enabled/AutoExpand/BeamTrialEnabled,缺键全默认开,变更
//    通知 iya.banana.flashlight18/preferences-changed。
//  - 呈现分流:机型 iPhone15,2/15,3/15,4/15,5/16,1/16,2 且
//    SBFlashlightActivityElement 存在 -> 原生灵动岛呈现,不建
//    浮窗;否则浮窗:顶部 pill(黑底圆角+flashlight.on.fill),
//    点按/长按展开面板,8 秒无操作自动收起,息屏隐藏,0.4 秒
//    轮询兜底。面板尺寸 238.667x339.333。
//  - 原生岛 hook(SBFlashlightActivityElement):
//    preferredEdgeOutsetsForLayoutMode:suggestedOutsets:
//    maximumOutsets:(mode=3 展开时按面板尺寸+传感器遮挡
//    _sensorObstructionWidth/Height(默认 125x37)算负 outset)、
//    layoutHostContainerViewDidLayoutSubviews:(mode=3 且容器
//    高>=240 时把自有面板 attach 进容器并隐藏原生子视图,否则
//    detach 恢复)、setLayoutMode:reason:、setActivityHost:、
//    setLayoutHost:、setFlashlightOn:、preferredLayoutMode
//    (自动展开时返回 3)、新增 inhibitSystemPanGesture /
//    inhibitSystemLongPressGesture / interactiveDismissalEnabled
//    / isInteractiveDismissalEnabled 并 class_addProtocol
//    SBSystemApertureGestureCustomizing;SBSystemApertureViewController
//    gestureRecognizerShouldBegin:(面板交互中拒绝系统手势)、
//    _collapseExpandedElementIfPossible(B 返回优先,v 兜底,
//    交互中不收起)。自动展开走 activityHost 的
//    alertWithReason:implicitlyDismissable:/alertWithReason: +
//    addInvalidationBlock:,交互租约靠 resetAutomaticInvalidationTimer
//    续期。另 hook SBUIFlashlightController 三个 _post*ChangeNotification:
//    同步状态,SBSystemApertureContainerView layoutSubviews 跟踪
//    锚点,SBSystemApertureController
//    systemApertureViewController:containsAnyContent: 判断岛占用。
//  - 亮度后端:SBUIFlashlightController sharedInstance;其
//    _flashlight ivar 对象有 flashlightLevel(f)且控制器有
//    _setFlashlightLevel:(f) 时为连续亮度 0..1(KVO 监听
//    flashlightLevel),否则离散 level(Q,0..4)/setLevel:(Q);
//    isAvailable/isOverheated(B)。关灯优先
//    turnFlashlightOffForReason:@"Flashlight18"。不可用/过热时
//    operationFailed 回调提示。toggle 恢复 lastLevel。
//  - 面板:BSUICAPackageView 加载 Flashlight-Dynamic.ca,已发布
//    图层 indicator/circle/arc_crop_*/tick/ticksring/glyph/
//    wide rainbow/rainL/rainR/spreadBeamImage/straightBeamImage
//    及各 dimmer;状态 State 0/State 1/State 1 - narrowest/Off、
//    touching、showing_max。竖直 UISlider(旋转 -pi/2)、百分比
//    标签、光束宽度指示器(刻度点)、手电筒按钮:轻点开关、
//    上下拖亮度、左右拖宽度(tanh 映射)、长按输入百分比
//    (0-100 可小数,0 关灯)、下滑收起;无障碍自定义动作
//    增/减亮度、加宽/收窄光束、输入百分比。
//  - 光束宽度(mediaserverd,仅 iPhone15,2/15,3/16,1/16,2):
//    dlopen H13ISP/H16ISP.mediacapture,MSHookFunction 钩
//    SetIndividualTorchLEDLevels / SetSegmentTorchLEDLevels /
//    DisableTorch / ISPDeviceClose 及析构,按宽度改分段 LED
//    电平。SpringBoard 与 mediaserverd 经文件通道
//    /var/tmp/f18b/c(或 /var/tmp/iya.banana.flashlight18/channel,
//    请求偏移 0x40、回复偏移 0x80、包 56 字节)+ Darwin 通知
//    iya.banana.flashlight18/beam-wake、beam-reply 交换,带
//    audit token 校验对端 bundle(mediaserverd/springboard)。
//    本移植按原版协议实现:jbroot 前缀路径、目录 0711/文件
//    0600 权限校验、56 字节包(6 个 uint32 逐字字节反转 +
//    32 字节 audit token)、宽度 micro(0..1000000)、
//    op/status 状态码与原版一致。
#import <Foundation/Foundation.h>
#import "SBXProbe.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <string.h>
#import <pthread.h>
#import <math.h>
#import <mach/mach.h>
#import <errno.h>
#import "MergedMore.h"
#include <pthread.h>
void MMInstallBatch5I(void);
void MM5IRequestNativeExpansion(void);

#pragma mark - 开关 / 常量

static NSString *const kF18Enabled = @"flashlight18Enabled";
static NSString *const kF18AutoExpand = @"flashlight18AutoExpandEnabled";
static NSString *const kF18BeamTrial = @"flashlight18BeamTrialEnabled";

static BOOL MM5IOn(void) {
    if (MMOnDefaultOff(kF18Enabled)) return YES;
    // 门控快照恒关兜底:直读偏好文件/域(主开关后开时展开
    // 面板/光束通道不激活,照原版截图大面板不可调宽)。
    for (NSString *path in @[
            @"/var/jb/var/mobile/Library/Preferences/"
             "com.systembox.plist",
            @"/var/mobile/Library/Preferences/com.systembox.plist"]) {
        id dict = [NSDictionary dictionaryWithContentsOfFile:path];
        id v = [dict isKindOfClass:[NSDictionary class]]
            ? dict[kF18Enabled] : nil;
        if ([v isKindOfClass:[NSNumber class]] ||
            [v isKindOfClass:[NSString class]])
            return [v boolValue];
    }
    return NO;
}
// 子项默认开(同原版缺键默认开):MMOn 缺键=开、显式 false 才关。
static BOOL MM5IAutoExpand(void) {
    return MM5IOn() && MMOn(kF18AutoExpand);
}
static BOOL MM5IBeamTrial(void) {
    return MM5IOn() && MMOn(kF18BeamTrial);
}
static BOOL MM5IIsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL MM5IIsMediaServer(void) {
    NSString *name = [NSProcessInfo processInfo].processName ?: @"";
    return [name isEqualToString:@"mediaserverd"];
}
static NSString *MM5IText(NSString *zh, NSString *en) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"";
    return [lang hasPrefix:@"zh"] ? zh : en;
}
static float MM5IClampF(float v, float lo, float hi) {
    if (!(v >= lo)) return lo; // NaN -> lo
    return v > hi ? hi : v;
}
static NSString *MM5IMachine(void) {
    char buf[128] = {0};
    size_t size = sizeof(buf);
    if (sysctlbyname("hw.machine", buf, &size, NULL, 0) != 0) return @"";
    return [NSString stringWithUTF8String:buf] ?: @"";
}
static BOOL MM5IIslandHardware(void) {
    static BOOL result = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        result = [@[@"iPhone15,2", @"iPhone15,3", @"iPhone15,4",
                    @"iPhone15,5", @"iPhone16,1", @"iPhone16,2"]
                      containsObject:MM5IMachine()];
    });
    return result;
}
static BOOL MM5IBeamEligibleHardware(void) {
    return [@[@"iPhone15,2", @"iPhone15,3", @"iPhone16,1", @"iPhone16,2"]
        containsObject:MM5IMachine()];
}
static BOOL MM5IUsesNativeIsland(void) {
    return MM5IIslandHardware() &&
           objc_getClass("SBFlashlightActivityElement") != Nil;
}
static CGSize MM5IPanelSize(void) {
    // 缩短面板(原 339.3):下移后不与状态栏/岛重叠,黑边对齐。
    return CGSizeMake(238.66666666666666, 280.0);
}

// 签名校验(仿原版 F18Hook):返回类型与参数类型逐字匹配才装。
// types 为期望的返回+参数类型字符数组,如 @[@"v", @"Q"]。
static BOOL MM5ISignatureMatches(Class cls, SEL sel, NSArray<NSString *> *types) {
    if (!cls || !sel || !types.count) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (!enc) return NO;
    NSMethodSignature *sig =
        [NSMethodSignature signatureWithObjCTypes:enc];
    if (!sig || sig.numberOfArguments != types.count + 1) return NO;
    const char *ret = sig.methodReturnType;
    while (*ret && strchr("rnNoORV", *ret)) ret++;
    if (strcmp(ret, types[0].UTF8String) != 0) return NO;
    for (NSUInteger i = 1; i < types.count; i++) {
        const char *arg = [sig getArgumentTypeAtIndex:i + 1];
        while (*arg && strchr("rnNoORV", *arg)) arg++;
        if (strcmp(arg, types[i].UTF8String) != 0) return NO;
    }
    return YES;
}
static BOOL MM5ISwizzleOnce(Class cls, SEL sel, IMP imp, IMP *origOut,
                            BOOL *installedFlag) {
    if (*installedFlag) return YES;
    if (!cls || !sel || !imp) return NO;
    if (!MMSwizzle(cls, sel, imp, origOut)) return NO;
    *installedFlag = YES;
    return YES;
}
// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char MM5IReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL MM5IReturnsObject(id obj, SEL sel) {
    return MM5IReturnType(obj, sel) == '@';
}
static BOOL MM5IReturnsBool(id obj, SEL sel) {
    char t = MM5IReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id MM5IProp(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = NSSelectorFromString(name);
    if (!MM5IReturnsObject(obj, sel)) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static BOOL MM5IBoolProp(id obj, NSString *name, BOOL *out) {
    if (!obj || !name) return NO;
    SEL sel = NSSelectorFromString(name);
    if (!MM5ISignatureMatches([obj class], sel, @[@"B"])) return NO;
    @try {
        *out = ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
        return YES;
    } @catch (__unused NSException *e) { return NO; }
}
static id MM5IIvarId(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') return nil;
    @try { return object_getIvar(obj, ivar); }
    @catch (__unused NSException *e) { return nil; }
}
static double MM5IIvarDouble(id obj, const char *name, double fallback) {
    if (!obj || !name) return fallback;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return fallback;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != 'd') return fallback;
    @try {
        double v = 0;
        memcpy(&v, (char *)(__bridge void *)obj + ivar_getOffset(ivar),
               sizeof(v));
        return (v > 0 && v < 10000) ? v : fallback;
    } @catch (__unused NSException *e) { return fallback; }
}

#pragma mark - 亮度后端(原 F18TorchBackend)

@interface MM5ITorchBackend : NSObject
@property (nonatomic, strong) id controller;
@property (nonatomic) float level;
@property (nonatomic) BOOL available;
@property (nonatomic) BOOL overheated;
@property (nonatomic) BOOL continuous;
@property (nonatomic) float lastLevel;
@property (nonatomic, copy) void (^stateChanged)(void);
@property (nonatomic, copy) void (^operationFailed)(NSString *reason);
- (instancetype)initWithController:(id)controller;
- (void)refresh;
- (void)setBrightness:(float)brightness;
- (BOOL)reapplyBrightness;
- (void)toggle;
@end

@implementation MM5ITorchBackend {
    id _observedFlashlight;
}
- (instancetype)initWithController:(id)controller {
    if ((self = [super init])) {
        _controller = controller;
        _lastLevel = 1.0f;
        [self refresh];
    }
    return self;
}
- (id)nativeFlashlight {
    return MM5IIvarId(_controller, "_flashlight");
}
- (void)refresh {
    id native = [self nativeFlashlight];
    if (_observedFlashlight != native) {
        if (_observedFlashlight) {
            @try {
                [_observedFlashlight removeObserver:self
                                         forKeyPath:@"flashlightLevel"
                                            context:NULL];
            } @catch (__unused NSException *e) {}
        }
        _observedFlashlight = nil;
        SEL levelSel = NSSelectorFromString(@"flashlightLevel");
        if (native &&
            MM5ISignatureMatches([native class], levelSel, @[@"f"])) {
            _observedFlashlight = native;
            @try {
                [native addObserver:self
                         forKeyPath:@"flashlightLevel"
                            options:0
                            context:NULL];
            } @catch (__unused NSException *e) {
                _observedFlashlight = nil;
            }
        }
    }
    BOOL available = NO, overheated = NO;
    BOOL hasAvailable = MM5IBoolProp(_controller, @"isAvailable", &available);
    if (!hasAvailable)
        hasAvailable = MM5IBoolProp(native, @"isAvailable", &available);
    BOOL hasOverheated =
        MM5IBoolProp(_controller, @"isOverheated", &overheated);
    if (!hasOverheated)
        hasOverheated = MM5IBoolProp(native, @"isOverheated", &overheated);
    if (!hasAvailable) available = _controller != nil;
    if (!hasOverheated) overheated = NO;

    SEL flashLevelSel = NSSelectorFromString(@"flashlightLevel");
    SEL setFlashLevelSel = NSSelectorFromString(@"_setFlashlightLevel:");
    BOOL continuous =
        native &&
        MM5ISignatureMatches([native class], flashLevelSel, @[@"f"]) &&
        MM5ISignatureMatches([_controller class], setFlashLevelSel,
                             @[@"v", @"f"]);
    float level = 0;
    if (continuous) {
        @try {
            level = ((float (*)(id, SEL))objc_msgSend)(native, flashLevelSel);
        } @catch (__unused NSException *e) { level = 0; }
    } else {
        SEL levelSel = NSSelectorFromString(@"level");
        if (MM5ISignatureMatches([_controller class], levelSel, @[@"Q"])) {
            @try {
                NSUInteger discrete =
                    ((NSUInteger (*)(id, SEL))objc_msgSend)(_controller,
                                                            levelSel);
                if (discrete > 4) discrete = 4;
                level = (float)discrete / 4.0f;
            } @catch (__unused NSException *e) { level = 0; }
        }
    }
    level = MM5IClampF(level, 0, 1);
    BOOL changed = fabsf(level - _level) > 0.001f ||
                   available != _available || overheated != _overheated ||
                   continuous != _continuous;
    _level = level;
    _available = available;
    _overheated = overheated;
    _continuous = continuous;
    if (level > 0) _lastLevel = level;
    if (changed && _stateChanged) _stateChanged();
}
- (void)setBrightness:(float)brightness {
    if (!isfinite(brightness)) return;
    [self refresh];
    float target = MM5IClampF(brightness, 0, 1);
    if (target > 0 && (!_available || _overheated)) {
        if (_operationFailed)
            _operationFailed(_overheated ? @"overheated" : @"unavailable");
        return;
    }
    if (!_controller) {
        if (_operationFailed) _operationFailed(@"unavailable");
        return;
    }
    @try {
        if (target == 0) {
            SEL offSel = NSSelectorFromString(@"turnFlashlightOffForReason:");
            if (MM5ISignatureMatches([_controller class], offSel,
                                     @[@"v", @"@"])) {
                ((void (*)(id, SEL, id))objc_msgSend)(_controller, offSel,
                                                      @"Flashlight18");
                [self refresh];
                return;
            }
        }
        if (_continuous) {
            SEL sel = NSSelectorFromString(@"_setFlashlightLevel:");
            ((void (*)(id, SEL, float))objc_msgSend)(_controller, sel,
                                                     target);
        } else {
            SEL sel = NSSelectorFromString(@"setLevel:");
            if (!MM5ISignatureMatches([_controller class], sel,
                                      @[@"v", @"Q"])) {
                if (_operationFailed) _operationFailed(@"unavailable");
                return;
            }
            NSUInteger discrete =
                (NSUInteger)lroundf(target * 4.0f);
            if (target > 0 && discrete == 0) discrete = 1;
            if (discrete > 4) discrete = 4;
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(_controller, sel,
                                                          discrete);
        }
    } @catch (__unused NSException *e) {
        if (_operationFailed) _operationFailed(@"unavailable");
        return;
    }
    [self refresh];
    // 原版写后延迟复核:目标与实际差太多报失败并刷新。
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong __typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self refresh];
        if (target > 0 && self.level == 0 && self.operationFailed)
            self.operationFailed(self.overheated ? @"overheated"
                                                 : @"unavailable");
    });
}
- (BOOL)reapplyBrightness {
    [self refresh];
    if (_level <= 0 || !_available || _overheated) return NO;
    id native = [self nativeFlashlight];
    SEL sel = NSSelectorFromString(@"setFlashlightLevel:withError:");
    if (native &&
        MM5ISignatureMatches([native class], sel, @[@"B", @"f", @"^@"])) {
        @try {
            NSError *error = nil;
            BOOL ok = ((BOOL (*)(id, SEL, float, NSError **))objc_msgSend)(
                native, sel, _level, &error);
            [self refresh];
            return ok;
        } @catch (__unused NSException *e) {}
    }
    [self setBrightness:_level];
    return YES;
}
- (void)toggle {
    [self refresh];
    [self setBrightness:_level > 0 ? 0
                                   : (_lastLevel > 0 ? _lastLevel : 1.0f)];
}
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    if ([keyPath isEqualToString:@"flashlightLevel"]) {
        if ([NSThread isMainThread]) {
            [self refresh];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; });
        }
        return;
    }
    [super observeValueForKeyPath:keyPath
                         ofObject:object
                           change:change
                          context:context];
}
- (void)dealloc {
    if (_observedFlashlight) {
        @try {
            [_observedFlashlight removeObserver:self
                                     forKeyPath:@"flashlightLevel"
                                        context:NULL];
        } @catch (__unused NSException *e) {}
    }
}
@end

static id MM5IFlashlightController(void) {
    Class cls = objc_getClass("SBUIFlashlightController");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"sharedInstance");
    if (!MM5ISignatureMatches(object_getClass(cls), sel, @[@"@"]))
        return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(cls, sel); }
    @catch (__unused NSException *e) { return nil; }
}

#pragma mark - 光束通道(原 F18BeamExchange / F18BeamClient)

// 原版协议:56 字节包 = 6 个 uint32 头(逐字字节反转上网)+
// 32 字节 audit token。头字段:magic 'F18B'(0x46313842)、
// version=1、sequence、op/status、widthMicro(0..1000000)、
// status/附加。op:1=查询 2=设宽度 3=恢复;回复 status:
// 0=不可用 4=已确认(带宽度) 5=可用未确认 6/7=异常。
typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t sequence;
    uint32_t op;
    uint32_t widthMicro;
    uint32_t status;
    uint8_t auditToken[32];
} MM5IBeamPacket;
_Static_assert(sizeof(MM5IBeamPacket) == 56, "beam packet size");

static NSString *MM5IJbrootPrefix(void) {
    Dl_info info;
    if (!dladdr((void *)MMInstallBatch5I, &info) || !info.dli_fname)
        return nil;
    NSString *image = @(info.dli_fname);
    NSRange marker = [image rangeOfString:@"/.jbroot-"];
    if (marker.location == NSNotFound) return nil;
    NSRange rest = NSMakeRange(marker.location + 1,
                               image.length - marker.location - 1);
    NSRange slash = [image rangeOfString:@"/" options:0 range:rest];
    if (slash.location == NSNotFound) return nil;
    return [image substringToIndex:slash.location];
}
static NSString *MM5IBeamChannelPath(void) {
    // 原版 _F18BeamSocketPath:jbroot 下 <jbroot>/var/tmp/f18b/c
    // (注意带 jbroot 前缀,裸 /var/tmp 在 RootHide 下不可写,
    // 这是此前光束宽度一直不可用的根因之一);否则长路径。
    NSString *jbroot = MM5IJbrootPrefix();
    if (jbroot)
        return [jbroot stringByAppendingString:@"/var/tmp/f18b/c"];
    return @"/var/tmp/iya.banana.flashlight18/channel";
}
static int MM5IBeamOpenChannel(BOOL create) {
    NSString *path = MM5IBeamChannelPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    if (create) {
        mkdir(dir.fileSystemRepresentation, 0777);
        chmod(dir.fileSystemRepresentation, 0777);
    }
    struct stat st;
    if (lstat(dir.fileSystemRepresentation, &st) != 0 ||
        !S_ISDIR(st.st_mode))
        return -1;
    // 通道跨进程(SpringBoard mobile / mediaserverd 其它 uid):
    // uid/0600 校验会让先建文件的一方把另一方挡在门外,实际
    // 光束永远收不到请求。文件放宽 0666,安全靠 audit token
    // 对端 bundle 校验;旧 0600 文件打不开则删后重建。
    int fd = open(path.fileSystemRepresentation,
                  O_RDWR | (create ? O_CREAT : 0) | O_NOFOLLOW, 0666);
    if (fd < 0 && create) {
        unlink(path.fileSystemRepresentation);
        fd = open(path.fileSystemRepresentation,
                  O_RDWR | O_CREAT | O_NOFOLLOW, 0666);
    }
    if (fd < 0) return -1;
    fchmod(fd, 0666);
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return -1;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}
static BOOL MM5IBeamOwnAuditToken(uint8_t token[32]) {
    mach_msg_type_number_t count = TASK_AUDIT_TOKEN_COUNT;
    return task_info(mach_task_self(), TASK_AUDIT_TOKEN,
                     (task_info_t)token, &count) == KERN_SUCCESS;
}
// 原版:csops_audittoken 取对端 bundle id 校验。该符号在
// libSystem:直接 extern 弱导入链接,不靠 dlsym(RTLD_DEFAULT)
// (可能取不到,旧版取不到就静默全拒,exchange 永远 ok=0)。
// 弱导入取不到时地址为 NULL,再 dlsym 兜底;仍取不到或调用
// 失败时用 audit token 的 pid 做进程路径/comm 校验,不静默
// 全拒。csops 成功但 bundle 不符是确定性拒绝,不走 pid 兜底。
extern int csops_audittoken(pid_t, unsigned int, void *, size_t,
                            audit_token_t *)
    __attribute__((weak_import));
extern int proc_pidpath(int, void *, uint32_t)
    __attribute__((weak_import));
typedef int (*MM5IBeamCsopsFn)(pid_t, unsigned int, void *, size_t,
                               audit_token_t *);
typedef int (*MM5IBeamPidPathFn)(int, void *, uint32_t);
static MM5IBeamCsopsFn MM5IBeamCsopsFnResolved(const char **via) {
    static MM5IBeamCsopsFn fn;
    static const char *source = "none";
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (&csops_audittoken) {
            fn = csops_audittoken;
            source = "extern";
        } else {
            fn = (MM5IBeamCsopsFn)dlsym(RTLD_DEFAULT,
                                        "csops_audittoken");
            source = fn ? "dlsym" : "none";
        }
    });
    if (via) *via = source;
    return fn;
}
static BOOL MM5IBeamPeerPidIsMediaServer(pid_t pid, const char **via,
                                         char *name,
                                         size_t nameSize) {
    if (name && nameSize) name[0] = '\0';
    if (pid <= 1 || pid == getpid()) {
        *via = "badpid";
        return NO;
    }
    static MM5IBeamPidPathFn pidPathFn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pidPathFn = &proc_pidpath ? proc_pidpath
            : (MM5IBeamPidPathFn)dlsym(RTLD_DEFAULT, "proc_pidpath");
    });
    if (pidPathFn) {
        char path[4096] = {0};
        if (pidPathFn((int)pid, path, sizeof(path)) > 0) {
            const char *base = strrchr(path, '/');
            base = base ? base + 1 : path;
            if (name) snprintf(name, nameSize, "%s", base);
            *via = "pidpath";
            return strcmp(base, "mediaserverd") == 0;
        }
    }
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid};
    struct kinfo_proc info;
    size_t size = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (sysctl(mib, 4, &info, &size, NULL, 0) == 0 && size > 0) {
        if (name) snprintf(name, nameSize, "%s", info.kp_proc.p_comm);
        *via = "comm";
        return strcmp(info.kp_proc.p_comm, "mediaserverd") == 0;
    }
    *via = "pid-unresolved";
    return NO;
}
static BOOL MM5IBeamPeerIsMediaServer(const uint8_t token[32]) {
    audit_token_t peer;
    memcpy(&peer, token, sizeof(peer));
    pid_t pid = (pid_t)peer.val[5]; // audit_token_to_pid
    const char *via = "none";
    MM5IBeamCsopsFn fn = MM5IBeamCsopsFnResolved(&via);
    if (fn) {
        char bundle[256] = {0};
        errno = 0;
        // CS_OPS_BUNDLEID = 11
        int rc = fn(0, 11, bundle, sizeof(bundle), &peer);
        if (rc == 0) {
            BOOL ok = strcmp(bundle, "com.apple.mediaserverd") == 0;
            SBXProbeLog(@"flashlight", [NSString stringWithFormat:
                @"peer pid=%d via=csops-%s bundle=%s ok=%d",
                (int)pid, via, bundle[0] ? bundle : "(empty)", ok]);
            return ok;
        }
        SBXProbeLog(@"flashlight", [NSString stringWithFormat:
            @"peer pid=%d via=csops-%s rc=%d errno=%d, pid fallback",
            (int)pid, via, rc, errno]);
    } else {
        SBXProbeLog(@"flashlight", [NSString stringWithFormat:
            @"peer pid=%d csops unavailable, pid fallback", (int)pid]);
    }
    const char *pidVia = "none";
    char name[64] = {0};
    BOOL ok = MM5IBeamPeerPidIsMediaServer(pid, &pidVia, name,
                                           sizeof(name));
    SBXProbeLog(@"flashlight", [NSString stringWithFormat:
        @"peer pid=%d via=%s name=%s ok=%d",
        (int)pid, pidVia, name[0] ? name : "(unknown)", ok]);
    return ok;
}
static void MM5IBeamReverseHeader(MM5IBeamPacket *packet) {
    uint32_t *words = (uint32_t *)packet;
    for (int i = 0; i < 6; i++) words[i] = __builtin_bswap32(words[i]);
}
// 同步交换(须在后台队列调用,原 F18BeamExchange):先清回复槽,
// 写请求@0x40,notify wake,等 reply 通知后读回复@0x80 并校验
// magic/version/sequence/op/width 与对端 audit token。
static BOOL MM5IBeamExchange(MM5IBeamPacket *packet,
                             const char **reason) {
    // reason 区分失败环节:lock-busy/open-failed/token-failed/
    // write-failed/timeout-no-reply(服务端没回)/peer-rejected
    // (回了但本端校验拒)/reply-mismatch,探针 exchange 行带出。
    if (reason) *reason = "unknown";
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    if (pthread_mutex_trylock(&lock) != 0) {
        if (reason) *reason = "lock-busy";
        return NO;
    }
    BOOL ok = NO;
    BOOL sawPeerReject = NO, sawMismatch = NO;
    // channel 路径与服务端 candidate/handle-recv 行对照,
    // 两端路径不一致一眼可见(同内容探针自动去重,只记一次)。
    SBXProbeLog(@"flashlight", [NSString stringWithFormat:
        @"channel path=%@", MM5IBeamChannelPath()]);
    int fd = MM5IBeamOpenChannel(YES);
    int token = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    if (fd < 0) {
        if (reason) *reason = "open-failed";
    } else if (!MM5IBeamOwnAuditToken(packet->auditToken)) {
        if (reason) *reason = "token-failed";
    } else {
        notify_register_dispatch(
            "iya.banana.flashlight18/beam-reply", &token,
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
            ^(int t) { dispatch_semaphore_signal(sem); });
        MM5IBeamPacket wire = *packet;
        MM5IBeamReverseHeader(&wire);
        MM5IBeamPacket empty;
        memset(&empty, 0, sizeof(empty));
        pwrite(fd, &empty, sizeof(empty), 0x80);
        if (pwrite(fd, &wire, sizeof(wire), 0x40) ==
            (ssize_t)sizeof(wire)) {
            notify_post("iya.banana.flashlight18/beam-wake");
            NSTimeInterval deadline = CFAbsoluteTimeGetCurrent() + 0.35;
            while (!ok) {
                NSTimeInterval remain =
                    deadline - CFAbsoluteTimeGetCurrent();
                if (remain <= 0) break;
                if (dispatch_semaphore_wait(
                        sem,
                        dispatch_time(DISPATCH_TIME_NOW,
                                      (int64_t)(remain * NSEC_PER_SEC))) != 0)
                    break;
                MM5IBeamPacket reply;
                memset(&reply, 0, sizeof(reply));
                if (pread(fd, &reply, sizeof(reply), 0x80) !=
                    (ssize_t)sizeof(reply))
                    continue;
                // 回复槽已被清零:全零 token 是空槽(杂散/迟到
                // 通知),不是对端拒绝,不记 peer-rejected。
                static const uint8_t zeroToken[32] = {0};
                if (memcmp(reply.auditToken, zeroToken, 32) == 0)
                    continue;
                if (!MM5IBeamPeerIsMediaServer(reply.auditToken)) {
                    sawPeerReject = YES;
                    continue;
                }
                MM5IBeamReverseHeader(&reply);
                if (reply.magic == packet->magic &&
                    reply.version == packet->version &&
                    reply.sequence == packet->sequence &&
                    reply.op <= 7 && reply.widthMicro <= 1000000) {
                    *packet = reply;
                    ok = YES;
                } else {
                    sawMismatch = YES;
                }
            }
        } else if (reason) {
            *reason = "write-failed";
        }
    }
    if (!ok && reason && strcmp(*reason, "unknown") == 0)
        *reason = sawPeerReject ? "peer-rejected"
            : sawMismatch ? "reply-mismatch" : "timeout-no-reply";
    if (token) notify_cancel(token);
    if (fd >= 0) close(fd);
    pthread_mutex_unlock(&lock);
    return ok;
}

static NSString *const MM5IBeamStateChanged = @"MM5IBeamStateChanged";

@interface MM5IBeamClient : NSObject
@property (nonatomic) BOOL available;
@property (nonatomic) float width;
@property (nonatomic) int status; // 原版 status:0/4/5/6/7
@property (nonatomic, strong) MM5ITorchBackend *backend;
+ (instancetype)shared;
- (void)reloadSettings;
- (void)refresh;
- (void)requestWidth:(float)width;
- (void)restore;
@end

@implementation MM5IBeamClient {
    dispatch_queue_t _queue;
    uint32_t _sequence;
    NSUInteger _revision;
    BOOL _active;
    BOOL _settingsLoaded;
    BOOL _restoreNeeded;
    BOOL _widthPending;
    BOOL _widthScheduled;
    BOOL _widthInFlight;
    BOOL _refreshInFlight;
    BOOL _capturePrimed;
    float _pendingWidth;
    NSTimeInterval _lastWidthSent;
    NSTimeInterval _lastPrimeAt;
    int _refreshRetries;
}
+ (instancetype)shared {
    static MM5IBeamClient *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [MM5IBeamClient new]; });
    return shared;
}
- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("iya.banana.flashlight18.client",
                                       DISPATCH_QUEUE_SERIAL);
        _width = MM5IClampF((float)MMNumberOr(
            @"flashlight18BeamWidth", 0.5), 0, 1);
        __weak __typeof(self) weakSelf = self;
        int token = 0;
        notify_register_dispatch(
            "iya.banana.flashlight18/preferences-changed", &token,
            dispatch_get_main_queue(),
            ^(int t) { [weakSelf reloadSettings]; });
    }
    return self;
}
- (void)publish {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:MM5IBeamStateChanged
                          object:self];
    });
}
- (void)reloadSettings {
    BOOL active = MM5IBeamTrial() && MM5IBeamEligibleHardware();
    if (_settingsLoaded && _active == active) {
        if (active) [self refresh];
        return;
    }
    _settingsLoaded = YES;
    _revision++;
    _active = active;
    _available = NO;
    _widthPending = NO;
    _widthScheduled = NO;
    _widthInFlight = NO;
    _refreshInFlight = NO;
    _capturePrimed = NO;
    _lastPrimeAt = 0;
    _refreshRetries = 0;
    if (!active) {
        _status = 0;
        if (_restoreNeeded) [self restore];
        [self publish];
        return;
    }
    if (!_backend) {
        _backend = [[MM5ITorchBackend alloc]
            initWithController:MM5IFlashlightController()];
        __weak __typeof(self) weakSelf = self;
        _backend.stateChanged = ^{ [weakSelf nativeStateChanged]; };
    }
    [self refresh];
}
- (void)nativeStateChanged {
    if (!_active) return;
    [_backend refresh];
    if (_backend.level > 0 && _backend.available &&
        !_backend.overheated) {
        [self refresh];
        if (fabsf(_width - 0.5f) > 0.001f)
            [self requestWidth:_width]; // 开灯重申持久宽度
    } else if (_restoreNeeded) {
        [self restore];
    }
}
- (void)exchangeOp:(uint32_t)op
             width:(float)width
        completion:(void (^)(BOOL ok, MM5IBeamPacket reply))completion {
    uint32_t sequence = ++_sequence;
    dispatch_async(_queue, ^{
        MM5IBeamPacket packet;
        memset(&packet, 0, sizeof(packet));
        packet.magic = 0x46313842; // 'F18B'
        packet.version = 1;
        packet.sequence = sequence;
        packet.op = op;
        packet.widthMicro =
            (uint32_t)lroundf(MM5IClampF(width, 0, 1) * 1000000.0f);
        const char *reason = "unknown";
        BOOL ok = MM5IBeamExchange(&packet, &reason);
        // 拖动 op2 成功日志限频 4Hz:每帧一条会让探针队列对
        // 300 行数组做 CFPreferences 全量同步,与宽度下发抢
        // cfprefsd;失败与 op1/op3 不限频,诊断信息不丢。
        static NSTimeInterval lastWidthLogAt;
        NSTimeInterval logNow = CFAbsoluteTimeGetCurrent();
        if (!ok || op != 2 || logNow - lastWidthLogAt > 0.25) {
            if (op == 2) lastWidthLogAt = logNow;
            SBXProbeLog(@"flashlight", [NSString stringWithFormat:@"exchange op=%u ok=%d status=%u width=%u reason=%s", op, ok, packet.status, packet.widthMicro, ok ? "ok" : reason]);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(ok, packet);
        });
    });
}
- (void)refresh {
    // guard 不含 _widthPending:requestWidth 未 available 时先
    // 置 _widthPending=YES 再 refresh,旧 guard 把这次 refresh
    // 挡死,avail 永不恢复、pending 永不发出(光束不变根因)。
    // pending 时 refresh 成功后 completion 里 scheduleWidth 补发。
    if (!_active || _refreshInFlight || _widthInFlight)
        return;
    _refreshInFlight = YES;
    NSUInteger revision = _revision;
    __weak __typeof(self) weakSelf = self;
    [self exchangeOp:1
               width:_width
          completion:^(BOOL ok, MM5IBeamPacket reply) {
              __strong __typeof(weakSelf) self = weakSelf;
              if (!self) return;
              self->_refreshInFlight = NO;
              if (!self->_active || revision != self->_revision) return;
              if (ok && (reply.status == 4 || reply.status == 5)) {
                  self->_refreshRetries = 0;
                  self.available = YES;
                  self.status = (int)reply.status;
                  // 有 pending 拖动时不拿服务端旧宽度覆盖用户
                  // 宽度,scheduleWidth 发出后以其回复为准。
                  if (reply.status == 4 && !self->_widthPending)
                      self.width = reply.widthMicro / 1000000.0f;
                  if (reply.status == 5) self->_capturePrimed = NO;
              } else {
                  self.available = NO;
                  self.status = ok ? (int)reply.status : 0;
                  self->_capturePrimed = NO;
                  if (self->_refreshRetries < 10) {
                      self->_refreshRetries++;
                      dispatch_after(
                          dispatch_time(DISPATCH_TIME_NOW,
                                        (int64_t)(0.4 * NSEC_PER_SEC)),
                          dispatch_get_main_queue(),
                          ^{
                              if (revision == self->_revision)
                                  [self refresh];
                          });
                  } else if (self->_widthPending) {
                      // 重试耗尽但拖动 pending 还在:低频续重试
                      // refresh,不丢 pending,直到成功补发或
                      // restore/reloadSettings 清掉 pending
                      // (revision 变化即取消)。
                      dispatch_after(
                          dispatch_time(DISPATCH_TIME_NOW,
                                        (int64_t)(2.0 * NSEC_PER_SEC)),
                          dispatch_get_main_queue(),
                          ^{
                              if (revision == self->_revision &&
                                  self->_widthPending) {
                                  self->_refreshRetries = 0;
                                  [self refresh];
                              }
                          });
                  }
              }
              [self publish];
              if (self.available && self->_widthPending) [self scheduleWidth];
          }];
}
- (void)requestWidth:(float)width {
    if (!_active) return;
    // 宽度持久化:拖动值落偏好,未确认/失败也不回弹旧值。
    // 同步落盘移出主线程:CFPreferencesAppSynchronize 是同步
    // IPC,拖动中每 0.5s 在主线程卡一帧,触摸事件被推迟合并,
    // 表现为跟手差。串行队列保证最后写入的是最终值。
    _width = MM5IClampF(width, 0, 1);
    static NSTimeInterval lastSave;
    static dispatch_queue_t saveQueue;
    static dispatch_once_t saveOnce;
    dispatch_once(&saveOnce, ^{
        saveQueue = dispatch_queue_create(
            "iya.banana.flashlight18.width-save",
            DISPATCH_QUEUE_SERIAL);
    });
    NSTimeInterval nowSave = CFAbsoluteTimeGetCurrent();
    if (nowSave - lastSave > 0.5) {
        lastSave = nowSave;
        float saveWidth = _width;
        dispatch_async(saveQueue, ^{
            CFPreferencesSetAppValue(CFSTR("flashlight18BeamWidth"),
                (__bridge CFPropertyListRef)@(saveWidth),
                CFSTR("com.systembox"));
            CFPreferencesAppSynchronize(CFSTR("com.systembox"));
        });
    }
    if (!_available) {
        // 通道未就绪不丢弃拖动:排队并重试 refresh,就绪后
        // scheduleWidth 发出(展开面板左右拖宽窄照原版)。
        _pendingWidth = MM5IClampF(width, 0, 1);
        _widthPending = YES;
        _restoreNeeded = YES;
        _refreshRetries = 0;
        [self refresh];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           [self scheduleWidth];
                       });
        return;
    }
    // 热路径不每帧 refresh(签名校验+KVO 检查):后端状态由
    // KVO/轮询/nativeStateChanged 维护,scheduleWidth 发出前
    // 还会 refresh 复核并 defer 保留 pending。仅缓存判定
    // 不通过时 refresh 一次再判,防缓存过期误丢拖动。
    if (_backend.level <= 0 || !_backend.available ||
        _backend.overheated) {
        [_backend refresh];
        if (_backend.level <= 0 || !_backend.available ||
            _backend.overheated)
            return;
    }
    _pendingWidth = MM5IClampF(width, 0, 1);
    _widthPending = YES;
    _restoreNeeded = YES;
    [self scheduleWidth];
}
- (void)scheduleWidth {
    if (!_active || !_widthPending || _widthScheduled || _widthInFlight)
        return;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    // 单飞(_widthInFlight)+pending 最新值合并已是主限流:
    // 交换往返多长,下发就多快,中间值不排队。此处只留
    // ~60Hz 上限防往返极快时刷爆 segment 硬件/探针;旧
    // 30ms(33Hz)叠加往返与主线程 completion,拖动明显
    // 一格一格跟不上手指。
    NSTimeInterval delay = 0.016 - (now - _lastWidthSent);
    if (delay > 0) {
        _widthScheduled = YES;
        NSUInteger revision = _revision;
        __weak __typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           __strong __typeof(weakSelf) self = weakSelf;
                           if (!self) return;
                           self->_widthScheduled = NO;
                           if (revision == self->_revision)
                               [self scheduleWidth];
                       });
        return;
    }
    [_backend refresh];
    if (!_available || _backend.level <= 0 || !_backend.available ||
        _backend.overheated) {
        // 同状态只记一次,pending 变化不刷爆探针。
        static int lastDeferKey = -1;
        int deferKey = (_available ? 1 : 0) |
                       (_backend.level > 0 ? 2 : 0) |
                       (_backend.available ? 4 : 0) |
                       (_backend.overheated ? 8 : 0);
        if (deferKey != lastDeferKey) {
            lastDeferKey = deferKey;
            SBXProbeLog(@"flashlight", [NSString stringWithFormat:@"scheduleWidth deferred avail=%d level=%.3f backendAvail=%d over=%d pending=%.3f", _available, _backend.level, _backend.available, _backend.overheated, _pendingWidth]);
        }
        // defer 不只是保留 pending:通道未 available 时主动
        // 触发 refresh 重试链(重置重试计数),refresh 成功后
        // completion 里 scheduleWidth 补发,不等下一次拖动/
        // 开灯事件才恢复。refreshInFlight guard 防重复交换。
        if (!_available) {
            _refreshRetries = 0;
            [self refresh];
        }
        return; // 保留pending,refresh成功后补发,不丢拖动
    }
    _widthPending = NO;
    // 先重申亮度触发原生 SetIndividual 捕获,再发宽度让
    // 服务端以新宽度重申段位(顺序反了会被原生覆盖)。
    // 但重申是主线程同步 XPC(setFlashlightLevel)+两次
    // refresh,每帧做会卡住触摸与 completion,串行拖慢
    // 下一帧下发。捕获在关灯/close/析构前一直有效,亮度
    // 变化本身也会经原生调用刷新捕获;故仅未确认
    // (status!=4)、交换失败后或距上次重申 >1s 时重申,
    // 已确认的连续拖动直接发 op2,服务端用已捕获参数
    // 以新宽度重申段位。最终值仍由 pending+completion
    // 补发保证,不因跳过重申丢失。
    if (!_capturePrimed || now - _lastPrimeAt > 1.0) {
        _lastPrimeAt = now;
        [_backend reapplyBrightness];
    }
    _widthInFlight = YES;
    _lastWidthSent = now;
    float width = _pendingWidth;
    NSUInteger revision = _revision;
    __weak __typeof(self) weakSelf = self;
    [self exchangeOp:2
               width:width
          completion:^(BOOL ok, MM5IBeamPacket reply) {
              __strong __typeof(weakSelf) self = weakSelf;
              if (!self) return;
              self->_widthInFlight = NO;
              if (revision != self->_revision) return;
              if (ok && reply.status != 0 && reply.status != 7) {
                  self.available = YES;
                  self.status = (int)reply.status;
                  // status 4=段位已按宽度确认,捕获有效,后续
                  // 拖动帧跳过重申;status 5=未确认,下帧继续
                  // 重申捕获(同旧行为)。
                  self->_capturePrimed = reply.status == 4;
                  if (reply.status == 4)
                      self.width = reply.widthMicro / 1000000.0f;
                  else
                      self.width = width;
                  // 不再宽度后重申亮度:原生段位+Individual
                  // 会覆盖重映射(实际光束不变根因之一)。
              } else {
                  // 交换失败保留用户宽度并重试,不回弹。available
                  // 置 NO:旧版保留 YES,紧接着的 scheduleWidth
                  // 会立刻重发 op2 自旋;置 NO 后走 defer->
                  // refresh->成功补发链,0.6s 定时亦 refresh。
                  self.available = NO;
                  self.status = ok ? (int)reply.status : 0;
                  self->_capturePrimed = NO;
                  self->_pendingWidth = width;
                  self->_widthPending = YES;
                  self->_refreshRetries = 0;
                  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(0.6 * NSEC_PER_SEC)),
                      dispatch_get_main_queue(), ^{
                          if (revision == self->_revision) {
                              [self refresh];
                              [self scheduleWidth];
                          }
                      });
              }
              [self publish];
              if (self->_widthPending) [self scheduleWidth];
          }];
}
- (void)restore {
    _restoreNeeded = NO;
    _revision++;
    _widthPending = NO;
    _widthScheduled = NO;
    _widthInFlight = NO;
    _refreshInFlight = NO;
    _capturePrimed = NO;
    _lastPrimeAt = 0;
    [self exchangeOp:3 width:0.5f completion:nil];
}
@end

#pragma mark - 美术层(原 F18ArtworkView / F18BeamView)

@interface MM5IArtworkView : UIView
@property (nonatomic, readonly) BOOL ready;
@property (nonatomic, readonly) CGPoint displayedPoint;
- (void)setExpanded:(BOOL)expanded;
- (void)updateBrightness:(float)brightness
                   width:(float)width
                touching:(BOOL)touching
          widthAvailable:(BOOL)widthAvailable;
@end

@implementation MM5IArtworkView {
    UIView *_packageView;
    NSDictionary<NSString *, CALayer *> *_layers;
    BOOL _ready;
    BOOL _presenting;
    NSString *_rootState;
    NSString *_appliedRootState;
    NSString *_touchState;
    NSString *_maximumState;
    float _displayedBrightness;
    float _displayedWidth;
    float _targetBrightness;
    float _targetWidth;
    BOOL _widthAvailable;
    CADisplayLink *_returnLink;
    NSTimeInterval _returnStart;
    float _returnBrightness;
    float _returnWidth;
}
- (BOOL)ready { return _ready; }
- (CGPoint)displayedPoint {
    return CGPointMake(_displayedBrightness, _displayedWidth);
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        @try { [self loadPackage]; }
        @catch (__unused NSException *e) { _ready = NO; }
    }
    return self;
}
- (NSURL *)packageURL {
    // 原版顺序:先 mainBundle 的 Flashlight27.bundle,再
    // <jbroot>/Library/PreferenceBundles/Flashlight18Prefs.bundle/
    // Flashlight27.bundle/Flashlight-Dynamic.ca。本移植素材随包
    // 在 SystemBoxPrefs.bundle 内,故 jbroot 下先查该路径,
    // 原版路径保留 fallback;无 jbroot 时原版默认 /var/jb。
    NSURL *bundled = [[NSBundle mainBundle] URLForResource:@"Flashlight27"
                                             withExtension:@"bundle"];
    if (bundled) {
        NSURL *url = [bundled URLByAppendingPathComponent:
                                  @"Flashlight-Dynamic.ca" isDirectory:YES];
        if ([[NSFileManager defaultManager]
                fileExistsAtPath:[url.path
                                     stringByAppendingPathComponent:
                                         @"main.caml"]])
            return url;
    }
    // 素材路径全候选:dladdr jbroot、/var/jb、裸路径、扫描
    // .jbroot-* 目录。只认单一 root 时 RootHide 下 .ca 找不到,
    // 面板退化自绘(素材没用到实锤)。
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    NSString *jbroot = MM5IJbrootPrefix();
    if (jbroot) [roots addObject:jbroot];
    [roots addObject:@"/var/jb"];
    [roots addObject:@""];
    for (NSString *entry in [[[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:
                @"/var/containers/Bundle/Application" error:nil]
            sortedArrayUsingSelector:@selector(compare:)])
        if ([entry hasPrefix:@".jbroot-"])
            [roots addObject:[@"/var/containers/Bundle/Application"
                stringByAppendingPathComponent:entry]];
    NSArray<NSString *> *rels = @[
        (@"Library/PreferenceBundles/SystemBoxPrefs.bundle/"
         @"Flashlight27.bundle/Flashlight-Dynamic.ca"),
        (@"Library/PreferenceBundles/Flashlight18Prefs.bundle/"
         @"Flashlight27.bundle/Flashlight-Dynamic.ca")];
    for (NSString *root in roots)
        for (NSString *rel in rels) {
            NSString *path = root.length
                ? [root stringByAppendingPathComponent:rel]
                : [@"/" stringByAppendingPathComponent:rel];
            if ([[NSFileManager defaultManager]
                    fileExistsAtPath:
                        [path stringByAppendingPathComponent:
                            @"main.caml"]])
                return [NSURL fileURLWithPath:path isDirectory:YES];
        }
    return nil;
}
- (void)loadPackage {
    dlopen("/System/Library/PrivateFrameworks/BaseBoardUI.framework/"
           "BaseBoardUI",
           RTLD_LAZY);
    Class cls = objc_getClass("BSUICAPackageView");
    NSURL *url = [self packageURL];
    SEL initSel = NSSelectorFromString(@"initWithURL:");
    SEL publishedSel = NSSelectorFromString(@"publishedObjectWithName:");
    SEL setStateSel = NSSelectorFromString(@"setState:animated:");
    SEL setStateLayerSel = NSSelectorFromString(
        @"setState:onLayer:animated:transitionSpeed:completion:");
    // 签名守卫放宽为方法存在:原版无 encoding 校验,严格匹配
    // (transitionSpeed d/f、block 编码差异)会把 .ca 挡在门外
    // 退化自绘。参数类型按原版真实签名传,不误传标量。
    if (!cls || !url ||
        ![cls instancesRespondToSelector:initSel] ||
        ![cls instancesRespondToSelector:publishedSel] ||
        ![cls instancesRespondToSelector:setStateSel] ||
        ![cls instancesRespondToSelector:setStateLayerSel]) {
        SBXProbeLog(@"flashlight", [NSString stringWithFormat:@"ca unavailable cls=%@ url=%@", cls, url.path]);
        NSLog(@"[Flashlight18] Artwork unavailable: package");
        return;
    }
    UIView *packageView =
        ((id (*)(id, SEL, id))objc_msgSend)([cls alloc], initSel, url);
    if (![packageView isKindOfClass:[UIView class]]) return;
    NSArray<NSString *> *names = @[
        @"indicator", @"circle", @"arc_crop_left", @"arc_crop_right",
        @"tick", @"ticksring", @"glyph_holder", @"glyph", @"contents",
        @"wide rainbow", @"rainL", @"rainR", @"spreadBeamImage",
        @"straightBeamImage", @"spreadBeamDimmer", @"straightBeamDimmer",
        @"rainLdimmer", @"rainRdimmer", @"flashlightImage",
        @"widerainbowdimmer", @"middleglowDimmer"
    ];
    NSMutableDictionary *layers = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        id layer = ((id (*)(id, SEL, id))objc_msgSend)(packageView,
                                                       publishedSel, name);
        if ([layer isKindOfClass:[CALayer class]]) layers[name] = layer;
    }
    // 已发布图层缺个别不整包拒绝:有核心图层就用 .ca 渲染,
    // 缺的图层对应状态不播。整包拒绝=素材没用到退化自绘。
    if (!layers.count) {
        NSLog(@"[Flashlight18] Artwork unavailable: no layers");
        return;
    }
    _packageView = packageView;
    _layers = layers;
    _packageView.userInteractionEnabled = NO;
    [self addSubview:_packageView];
    _ready = YES;
    SBXProbeLog(@"flashlight", [NSString stringWithFormat:@"ca ready url=%@ layers=%lu", url.path, (unsigned long)layers.count]);
    SEL stateSel = NSSelectorFromString(@"setState:animated:");
    ((void (*)(id, SEL, id, BOOL))objc_msgSend)(_packageView, stateSel,
                                                @"State 0", NO);
    _appliedRootState = @"State 0";
    [self updateBrightness:0 width:0.5f touching:NO widthAvailable:NO];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (!_packageView) return;
    CGSize size = MM5IPanelSize();
    _packageView.bounds = CGRectMake(0, 0, size.width, size.height);
    CGFloat scale = MIN(CGRectGetWidth(self.bounds) / size.width,
                        CGRectGetHeight(self.bounds) / size.height);
    if (scale <= 0) scale = 1;
    _packageView.transform = CGAffineTransformMakeScale(scale, scale);
    _packageView.center = CGPointMake(CGRectGetMidX(self.bounds),
                                      CGRectGetMidY(self.bounds) + 3);
}
- (void)applyState:(NSString *)state onLayer:(NSString *)layerName {
    CALayer *layer = _layers[layerName];
    if (!_packageView || !layer || !state) return;
    SEL sel = NSSelectorFromString(
        @"setState:onLayer:animated:transitionSpeed:completion:");
    ((void (*)(id, SEL, id, id, BOOL, double, id))objc_msgSend)(
        _packageView, sel, state, layer, !UIAccessibilityIsReduceMotionEnabled(),
        1.0, nil);
}
- (void)setExpanded:(BOOL)expanded {
    if (!_ready) { @try { [self loadPackage]; } @catch (__unused NSException *e) {} }
    if (!_ready) return;
    _presenting = expanded;
    SEL sel = NSSelectorFromString(@"setState:animated:");
    BOOL animated = !UIAccessibilityIsReduceMotionEnabled();
    if (expanded) {
        // 原版:先无动画复位 State 0 并布局,再动画到目标状态
        // (Off/State 1/State 1 - narrowest),展开动画才完整。
        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(_packageView, sel,
                                                    @"State 0", NO);
        [_packageView layoutIfNeeded];
        NSString *target = _rootState ?: @"State 1";
        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(_packageView, sel,
                                                    target, animated);
        _appliedRootState = target;
    } else {
        [self stopReturn];
        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(_packageView, sel,
                                                    @"State 0", animated);
        _appliedRootState = @"State 0";
    }
}
- (void)updateBrightness:(float)brightness
                   width:(float)width
                touching:(BOOL)touching
          widthAvailable:(BOOL)widthAvailable {
    if (!_ready) return;
    _targetBrightness = MM5IClampF(brightness, 0, 1);
    _targetWidth = MM5IClampF(width, 0, 1);
    _widthAvailable = widthAvailable;
    if (touching || UIAccessibilityIsReduceMotionEnabled() ||
        !_presenting || !self.window || self.window.hidden) {
        [self stopReturn];
        [self drawBrightness:_targetBrightness
                       width:_targetWidth
                    touching:touching
                   available:widthAvailable];
        return;
    }
    if (fabsf(_displayedBrightness - _targetBrightness) < 0.001f &&
        fabsf(_displayedWidth - _targetWidth) < 0.001f)
        return;
    _returnBrightness = _displayedBrightness;
    _returnWidth = _displayedWidth;
    _returnStart = CACurrentMediaTime();
    if (!_returnLink) {
        _returnLink = [CADisplayLink displayLinkWithTarget:self
                                                  selector:@selector(returnFrame:)];
        NSInteger fps = [UIScreen mainScreen].maximumFramesPerSecond;
        if (fps > 0 && @available(iOS 15.0, *))
            _returnLink.preferredFrameRateRange =
                CAFrameRateRangeMake(fps, fps, fps);
        [_returnLink addToRunLoop:[NSRunLoop mainRunLoop]
                          forMode:NSRunLoopCommonModes];
    }
}
- (void)stopReturn {
    [_returnLink invalidate];
    _returnLink = nil;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self stopReturn];
}
- (void)returnFrame:(CADisplayLink *)link {
    NSTimeInterval elapsed = CACurrentMediaTime() - _returnStart;
    double t = 1.0 - exp(-elapsed * 14.0);
    float brightness = _returnBrightness +
                       (_targetBrightness - _returnBrightness) * (float)t;
    float width = _returnWidth + (_targetWidth - _returnWidth) * (float)t;
    [self drawBrightness:brightness
                   width:width
                touching:NO
               available:_widthAvailable];
    if (fabsf(brightness - _targetBrightness) < 0.002f &&
        fabsf(width - _targetWidth) < 0.002f) {
        [self drawBrightness:_targetBrightness
                       width:_targetWidth
                    touching:NO
                   available:_widthAvailable];
        [self stopReturn];
    }
}
- (void)drawBrightness:(float)brightness
                 width:(float)width
              touching:(BOOL)touching
             available:(BOOL)available {
    // 原版 F18ArtworkView drawBrightness:width:touching:available:
    // 逐项公式(逆向 0x19604),禁止近似自绘替代。
    float rawB = fmaxf(-0.05f, fminf(1.05f, brightness));
    float rawW = fmaxf(-0.05f, fminf(1.05f, width));
    double B = isfinite(brightness) ? MM5IClampF(brightness, 0, 1) : rawB;
    double W = isfinite(width) ? MM5IClampF(width, 0, 1) : rawW;
    _displayedBrightness = (float)B;
    _displayedWidth = (float)W;
    NSString *root = rawB <= 0 ? @"Off"
                     : (rawW < 0.12f ? @"State 1 - narrowest"
                                     : @"State 1");
    _rootState = root;
    const double deg = 0.017453292519943295;
    double scale = 1.35 - 0.35 * W;
    double circleSize = (180 + 820 * B) * scale;
    double tickY = (-641 + 641 * scale) * 0.5 + 822.1;
    double glyphX = 276.1637 + 20 + B * ((1 - W) * 10 - 20);
    double glyphY = 320.5 + (1 - B) * (-50 * W) +
                    (-220 + B * ((-641 + 641 * scale) * 0.5 + 220) +
                     12 * pow(scale, 3) * pow(B, 3));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_presenting && ![_appliedRootState isEqualToString:root]) {
        SEL sel = NSSelectorFromString(@"setState:animated:");
        BOOL animated = touching
                            ? NO
                            : (self.window
                                   ? !UIAccessibilityIsReduceMotionEnabled()
                                   : NO);
        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(_packageView, sel, root,
                                                    animated);
        _appliedRootState = root;
    }
    _layers[@"arc_crop_left"].affineTransform =
        CGAffineTransformMakeRotation((5 + 37 * W) * deg);
    _layers[@"arc_crop_right"].affineTransform =
        CGAffineTransformMakeRotation((-5 - 30 * W) * deg);
    _layers[@"glyph_holder"].affineTransform = CGAffineTransformMakeRotation(
        ((-6.4 - 31.6 * W) + (-10 + 10 * B)) * deg);
    _layers[@"circle"].bounds = CGRectMake(0, 0, circleSize, circleSize);
    _layers[@"circle"].cornerRadius = circleSize * 0.5;
    _layers[@"tick"].position = CGPointMake(19, tickY);
    ((CAReplicatorLayer *)_layers[@"ticksring"]).instanceTransform =
        CATransform3DMakeRotation((2.5 + 1.3 * W) * deg, 0, 0, 1);
    _layers[@"ticksring"].transform =
        CATransform3DMakeRotation((10.5 - 10.5 * W) * deg, 0, 0, 1);
    _layers[@"glyph"].position = CGPointMake(glyphX, glyphY);
    CALayer *wideRainbow = _layers[@"wide rainbow"];
    wideRainbow.affineTransform =
        CGAffineTransformMakeScale(0.3 + 0.7 * W, 0.5 + 0.5 * W);
    wideRainbow.position = CGPointMake(237.6717, 390 - 78 * W);
    wideRainbow.opacity = MM5IClampF((float)(0.25 + 0.28 * W), 0, 1);
    _layers[@"spreadBeamImage"].transform = CATransform3DMakeScale(
        1.969 + 1.78 * W, 1.37, 1.81);
    CALayer *straight = _layers[@"straightBeamImage"];
    straight.affineTransform =
        CGAffineTransformMakeScale(0.63 + 2.7 * W, 2.96 - 1.96 * W);
    straight.opacity = MM5IClampF((float)(pow(1 - W, 3) * 0.525), 0, 1);
    _layers[@"rainL"].affineTransform = CGAffineTransformScale(
        CGAffineTransformMakeRotation((-50.9 + 50.9 * W) * deg), 3.56, 3.56);
    _layers[@"rainR"].affineTransform = CGAffineTransformScale(
        CGAffineTransformMakeRotation((54.1 - 54.1 * W) * deg), 3.56, 3.56);
    float rainOpacity = MM5IClampF((float)(0.03 + 0.25 * W), 0, 1);
    _layers[@"rainL"].opacity = rainOpacity;
    _layers[@"rainR"].opacity = rainOpacity;
    float dimmer1 = MM5IClampF((float)((1 - B) * 0.7), 0, 1);
    _layers[@"spreadBeamDimmer"].opacity = dimmer1;
    _layers[@"straightBeamDimmer"].opacity = dimmer1;
    _layers[@"widerainbowdimmer"].opacity = dimmer1;
    float dimmer2 = MM5IClampF((float)((1 - B) * 0.95), 0, 1);
    _layers[@"rainLdimmer"].opacity = dimmer2;
    _layers[@"rainRdimmer"].opacity = dimmer2;
    _layers[@"flashlightImage"].opacity =
        MM5IClampF((float)(0.25 + B * W), 0, 1);
    _layers[@"middleglowDimmer"].opacity =
        MM5IClampF((float)(1 - B), 0, 1);
    _layers[@"circle"].opacity = available ? 1.0f : 3.56f;
    NSString *maximum = rawB >= 0.98f ? @"showing_max" : @"normal";
    if (![_maximumState isEqualToString:maximum]) {
        _maximumState = maximum;
        [self applyState:maximum onLayer:@"contents"];
    }
    NSString *touch = touching ? @"touching" : @"normal";
    if (![_touchState isEqualToString:touch]) {
        _touchState = touch;
        [self applyState:touch onLayer:@"indicator"];
    }
    [CATransaction commit];
}
@end

// 无 .ca 资源时的自绘光束(原 F18BeamView:径向+线性渐变)。
@interface MM5IBeamView : UIView
@property (nonatomic) float intensity;
@property (nonatomic) float width;
@end
@implementation MM5IBeamView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        _width = 0.5f;
    }
    return self;
}
- (void)setIntensity:(float)intensity {
    _intensity = MM5IClampF(intensity, 0, 1);
    [self setNeedsDisplay];
}
- (void)setWidth:(float)width {
    _width = MM5IClampF(width, 0, 1);
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    if (_intensity <= 0) return;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGFloat cx = CGRectGetMidX(rect);
    CGFloat top = CGRectGetMinY(rect);
    CGFloat bottom = CGRectGetMaxY(rect);
    CGFloat half = CGRectGetWidth(rect) * (0.08 + 0.42 * _width);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGFloat components[] = {1.0, 0.85, 0.55, 0.85f * _intensity,
                            1.0, 0.75, 0.40, 0.0};
    CGFloat locations[] = {0, 1};
    CGGradientRef gradient = CGGradientCreateWithColorComponents(
        space, components, locations, 2);
    CGContextSaveGState(ctx);
    CGContextSetBlendMode(ctx, kCGBlendModeScreen);
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, cx, top);
    CGPathAddLineToPoint(path, NULL, cx - half, bottom);
    CGPathAddLineToPoint(path, NULL, cx + half, bottom);
    CGPathCloseSubpath(path);
    CGContextAddPath(ctx, path);
    CGContextClip(ctx);
    CGContextDrawLinearGradient(ctx, gradient, CGPointMake(cx, top),
                                CGPointMake(cx, bottom), 0);
    CGContextDrawRadialGradient(
        ctx, gradient, CGPointMake(cx, top), 0,
        CGPointMake(cx, top), CGRectGetHeight(rect),
        kCGGradientDrawsAfterEndLocation);
    CGContextRestoreGState(ctx);
    CGPathRelease(path);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(space);
}
@end

#pragma mark - 宽度指示器(原 F18WidthIndicator)

@interface MM5IWidthIndicator : UIControl
@property (nonatomic) float value;
@property (nonatomic) float requestedValue;
@property (nonatomic) BOOL confirmed;
@property (nonatomic) BOOL previewing;
@end
@implementation MM5IWidthIndicator
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.isAccessibilityElement = YES;
        [self setEnabled:NO];
    }
    return self;
}
- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.accessibilityTraits = enabled ? UIAccessibilityTraitAdjustable
                                       : UIAccessibilityTraitNotEnabled;
    self.accessibilityLabel =
        enabled ? MM5IText(@"光束宽度", @"Beam width")
                : MM5IText(@"光束宽度，当前不可调节",
                           @"Beam width, adjustment unavailable");
    self.accessibilityIdentifier =
        enabled ? @"flashlight18.width" : @"flashlight18.width.unavailable";
    [self setNeedsDisplay];
}
- (void)setValue:(float)value {
    _value = MM5IClampF(value, 0, 1);
    self.accessibilityValue =
        [NSString stringWithFormat:@"%.0f%%", _value * 100.0f];
    [self setNeedsDisplay];
}
- (void)setConfirmed:(BOOL)confirmed {
    _confirmed = confirmed;
    [self setNeedsDisplay];
}
- (void)setPreviewing:(BOOL)previewing {
    _previewing = previewing;
    [self setNeedsDisplay];
}
- (void)requestAtTouch:(UITouch *)touch {
    // 原版:轨道左右各内缩 24pt 映射 0..1。
    CGFloat x = [touch locationInView:self].x;
    CGFloat w = CGRectGetWidth(self.bounds);
    _requestedValue = w > 48
                          ? MM5IClampF((float)((x - 24) / (w - 48)), 0, 1)
                          : 0;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    BOOL ok = [super beginTrackingWithTouch:touch withEvent:event];
    if (ok && self.isEnabled) [self requestAtTouch:touch];
    return ok;
}
- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    if (self.isEnabled) [self requestAtTouch:touch];
    return YES;
}
- (void)accessibilityIncrement {
    float next = MM5IClampF(_value + 0.1f, 0, 1);
    if (next == _value) return;
    _requestedValue = next;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (void)accessibilityDecrement {
    float next = MM5IClampF(_value - 0.1f, 0, 1);
    if (next == _value) return;
    _requestedValue = next;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (void)drawRect:(CGRect)rect {
    // 原版 F18WidthIndicator drawRect:轨道 y=10 高 4.5 圆角
    // 2.25、左右内缩 24;刻度 y=22 宽 4 高 9 圆角 2。
    CGFloat w = CGRectGetWidth(rect);
    CGFloat trackWidth = MAX(0, w - 48);
    CGFloat trackAlpha = !self.isEnabled ? 0.12 : (_confirmed ? 0.3 : 0.2);
    [[UIColor colorWithWhite:1 alpha:trackAlpha] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(24, 10, trackWidth,
                                                        4.5)
                                cornerRadius:2.25] fill];
    UIColor *fill = _previewing && !_confirmed
                        ? [UIColor colorWithRed:0.87 green:0.84 blue:1
                                          alpha:0.65]
                        : [UIColor colorWithRed:0.87 green:0.84 blue:1
                                          alpha:0.98];
    if (!self.isEnabled)
        fill = [UIColor colorWithWhite:1 alpha:0.2];
    [fill setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(24, 10,
                                                        trackWidth * _value,
                                                        4.5)
                                cornerRadius:2.25] fill];
    for (NSNumber *offset in @[@-3, @3]) {
        CGFloat x = 24 + trackWidth * _value + offset.doubleValue - 2;
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x, 22, 4, 9)
                                    cornerRadius:2] fill];
    }
}
@end

#pragma mark - 手电筒按钮(原 F18TorchButton / F18ImmediatePan)

@interface MM5IImmediatePan : UIPanGestureRecognizer
@end
@implementation MM5IImmediatePan
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (self.state == UIGestureRecognizerStatePossible)
        self.state = UIGestureRecognizerStateBegan;
}
@end

@interface MM5ITorchButton : UIControl <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL lit;
@property (nonatomic) BOOL nativeArtwork;
@property (nonatomic, readonly) BOOL panActive;
@property (nonatomic, copy) void (^touchBegan)(void);
@property (nonatomic, copy) void (^dragChanged)(CGFloat deltaY);
@property (nonatomic, copy) void (^widthDragged)(CGFloat deltaX);
@property (nonatomic, copy) void (^touchEnded)(BOOL cancelled, BOOL moved);
@property (nonatomic, copy) void (^tapRequested)(void);
@property (nonatomic, copy) void (^holdRequested)(void);
@end

@implementation MM5ITorchButton {
    MM5IImmediatePan *_panRecognizer;
    UILongPressGestureRecognizer *_holdRecognizer;
    CGPoint _startPoint;
    BOOL _moved;
    BOOL _draggedFar;
    BOOL _vertical;
    BOOL _horizontal;
    BOOL _cancelled;
    BOOL _holdTriggered;
    BOOL _panActive;
}
- (BOOL)panActive { return _panActive; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        _panRecognizer = [[MM5IImmediatePan alloc]
            initWithTarget:self action:@selector(panned:)];
        _panRecognizer.maximumNumberOfTouches = 1;
        _panRecognizer.delegate = self;
        [self addGestureRecognizer:_panRecognizer];
        _holdRecognizer = [[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(held:)];
        _holdRecognizer.minimumPressDuration = 0.55;
        _holdRecognizer.allowableMovement = 8;
        _holdRecognizer.delegate = self;
        [self addGestureRecognizer:_holdRecognizer];
    }
    return self;
}
- (void)setNativeArtwork:(BOOL)nativeArtwork {
    _nativeArtwork = nativeArtwork;
    _holdRecognizer.enabled = !nativeArtwork;
    [self setNeedsDisplay];
}
- (void)setLit:(BOOL)lit {
    _lit = lit;
    [self setNeedsDisplay];
}
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [self setNeedsDisplay];
}
- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    [self setNeedsDisplay];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)other {
    return (gestureRecognizer == _panRecognizer &&
            other == _holdRecognizer) ||
           (gestureRecognizer == _holdRecognizer &&
            other == _panRecognizer);
}
- (void)held:(UILongPressGestureRecognizer *)recognizer {
    // 长按判定沿用旧 8pt 语义(_draggedFar),不被 3pt
    // 轴向锁定提前挡掉。
    if (recognizer.state == UIGestureRecognizerStateBegan &&
        !_draggedFar) {
        _holdTriggered = YES;
        if (_holdRequested) _holdRequested();
    }
}
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    return NO; // 手势全权处理,同原版
}
- (void)applyPan:(UIPanGestureRecognizer *)recognizer {
    CGPoint point = [recognizer locationInView:self.window];
    CGFloat dx = point.x - _startPoint.x;
    CGFloat dy = point.y - _startPoint.y;
    CGFloat distance = hypot(dx, dy);
    if (distance > 8) _draggedFar = YES;
    // 死区 8pt->3pt:旧版前 8pt 完全无回调(手指已动、
    // 光束不动),过阈后又把含死区的全量 dx 一次下发,
    // 先滞后后跳变。3pt 锁定轴向并在下方扣除死区,
    // 值从起始连续跟手。轻点/长按仍按 _draggedFar
    // (>8pt)判定,小抖动不吞开关。
    if (!_moved && distance > 3) {
        _moved = YES;
        // 左右滑调光束粗细、上下滑调亮度:横向占优即判横向,
        // 不被轻微斜滑锁成竖向。
        _horizontal = fabs(dx) > fabs(dy) * 0.8;
        _vertical = !_horizontal;
    } else if (_moved && distance <= 16) {
        // 起手斜滑时 3pt 判轴可能判反,整段拖动锁错轴=
        // 宽度完全不动。16pt 内另一轴明确占优(>6pt 且
        // >1.25 倍)允许纠正:先把旧轴恢复到起始值,
        // 再切新轴,避免亮度/宽度被半路改掉不回。
        BOOL wantHorizontal =
            fabs(dx) > 6 && fabs(dx) > fabs(dy) * 1.25;
        BOOL wantVertical =
            fabs(dy) > 6 && fabs(dy) > fabs(dx) * 1.25;
        if ((_vertical && wantHorizontal) ||
            (_horizontal && wantVertical)) {
            if (_vertical && _dragChanged) _dragChanged(0);
            if (_horizontal && _widthDragged) _widthDragged(0);
            _horizontal = wantHorizontal;
            _vertical = !wantHorizontal;
        }
    }
    if (!_moved) return;
    self.highlighted = YES;
    // 扣除 3pt 死区后下发:过阈瞬间增量≈0 而非跳 8pt
    // 对应的宽度,回拖到起点附近增量归零恢复起始值。
    CGFloat effX = copysign(MAX(0, fabs(dx) - 3), dx);
    CGFloat effY = copysign(MAX(0, fabs(dy) - 3), dy);
    if (_vertical && _dragChanged) _dragChanged(effY);
    if (_horizontal && _widthDragged) _widthDragged(effX);
}
- (void)panned:(MM5IImmediatePan *)recognizer {
    switch (recognizer.state) {
        case UIGestureRecognizerStateBegan: {
            if (!self.isEnabled) return;
            _panActive = YES;
            _cancelled = NO;
            _holdTriggered = NO;
            _moved = NO;
            _draggedFar = NO;
            _vertical = _horizontal = NO;
            _startPoint = [recognizer locationInView:self.window];
            if (_touchBegan) _touchBegan();
            break;
        }
        case UIGestureRecognizerStateChanged:
            if (_panActive) [self applyPan:recognizer];
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            BOOL wasActive = _panActive;
            _panActive = NO;
            self.highlighted = NO;
            if (!wasActive) return;
            BOOL cancelled = recognizer.state != UIGestureRecognizerStateEnded;
            // 抬手位置补发一次:Changed 可能合并丢失最后几
            // pt,最终宽度以抬手点为准(pending 合并+completion
            // 补发保证该最终值一定下发)。仅已建立拖动时补,
            // 不把轻点小抖动变成调宽。
            if (!cancelled && _moved) [self applyPan:recognizer];
            // 3~8pt 小位移按旧语义仍算轻点:恢复起始值再走
            // 轻点,避免调宽一点又把灯关掉。>8pt 才提交拖动。
            if (_moved && !_draggedFar) {
                if (_vertical && _dragChanged) _dragChanged(0);
                if (_horizontal && _widthDragged) _widthDragged(0);
            }
            if (_touchEnded) _touchEnded(cancelled, _draggedFar);
            if (!cancelled && !_draggedFar && !_holdTriggered &&
                self.isEnabled && _tapRequested)
                _tapRequested();
            break;
        }
        default:
            break;
    }
}
- (BOOL)accessibilityActivate {
    if (!self.isEnabled) return NO;
    _moved = NO;
    _draggedFar = NO;
    _cancelled = NO;
    if (_tapRequested) _tapRequested();
    return YES;
}
- (void)drawRect:(CGRect)rect {
    if (_nativeArtwork) return; // .ca 图层已画手电筒本体
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGRect body = CGRectInset(rect, CGRectGetWidth(rect) * 0.30,
                              CGRectGetHeight(rect) * 0.10);
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat w = CGRectGetWidth(body), h = CGRectGetHeight(body);
    CGFloat x = CGRectGetMinX(body), y = CGRectGetMinY(body);
    [path moveToPoint:CGPointMake(x + w * 0.18, y)];
    [path addLineToPoint:CGPointMake(x + w * 0.82, y)];
    [path addCurveToPoint:CGPointMake(x + w * 0.72, y + h * 0.30)
            controlPoint1:CGPointMake(x + w * 0.88, y + h * 0.16)
            controlPoint2:CGPointMake(x + w * 0.78, y + h * 0.22)];
    [path addLineToPoint:CGPointMake(x + w * 0.72, y + h * 0.92)];
    [path addQuadCurveToPoint:CGPointMake(x + w * 0.60, y + h)
                 controlPoint:CGPointMake(x + w * 0.72, y + h)];
    [path addLineToPoint:CGPointMake(x + w * 0.40, y + h)];
    [path addQuadCurveToPoint:CGPointMake(x + w * 0.28, y + h * 0.92)
                 controlPoint:CGPointMake(x + w * 0.28, y + h)];
    [path addLineToPoint:CGPointMake(x + w * 0.28, y + h * 0.30)];
    [path addCurveToPoint:CGPointMake(x + w * 0.18, y)
            controlPoint1:CGPointMake(x + w * 0.22, y + h * 0.22)
            controlPoint2:CGPointMake(x + w * 0.12, y + h * 0.16)];
    [path closePath];
    CGContextSaveGState(ctx);
    if (_lit && self.isEnabled) {
        CGContextSetShadowWithColor(
            ctx, CGSizeZero, 18,
            [UIColor colorWithRed:1 green:0.8 blue:0.4 alpha:0.9].CGColor);
    }
    UIColor *fill = !self.isEnabled
                        ? [UIColor colorWithWhite:0.35 alpha:1]
                        : (_lit ? [UIColor colorWithRed:1 green:0.82
                                                   blue:0.42 alpha:1]
                                : [UIColor colorWithWhite:0.92 alpha:1]);
    if (self.isHighlighted)
        fill = [fill colorWithAlphaComponent:0.75];
    [fill setFill];
    [path fill];
    [path addClip];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGFloat components[] = {1, 1, 1, 0.35, 0, 0, 0, 0.18};
    CGFloat locations[] = {0, 1};
    CGGradientRef gradient = CGGradientCreateWithColorComponents(
        space, components, locations, 2);
    CGContextDrawLinearGradient(ctx, gradient, CGPointMake(x, y),
                                CGPointMake(x, y + h), 0);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(space);
    CGContextRestoreGState(ctx);
}
@end

#pragma mark - 面板(原 F18Panel)

@interface MM5IPanel : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy) void (^brightnessChanged)(float brightness);
@property (nonatomic, copy) void (^widthChanged)(float width);
@property (nonatomic, copy) void (^toggleRequested)(void);
@property (nonatomic, copy) void (^collapseRequested)(void);
@property (nonatomic, copy) void (^editRequested)(void);
@property (nonatomic, copy) void (^interactionChanged)(BOOL interacting);
@property (nonatomic, readonly) BOOL tracking;
- (void)updateLevel:(float)level
          available:(BOOL)available
         overheated:(BOOL)overheated
         continuous:(BOOL)continuous;
- (void)updateBeamWidth:(float)width
              available:(BOOL)available
              confirmed:(BOOL)confirmed;
- (void)setExpandedAppearance:(BOOL)expanded;
- (void)showMessage:(NSString *)message;
@end

@implementation MM5IPanel {
    MM5IArtworkView *_artwork;
    MM5IBeamView *_beam;
    MM5IWidthIndicator *_widthIndicator;
    UISlider *_slider;
    UILabel *_percent;
    UILabel *_message;
    MM5ITorchButton *_power;
    NSTimer *_messageTimer;
    NSTimer *_holdTimer;
    float _holdStartValue;
    float _level;
    float _iconStartLevel;
    float _iconStartWidth;
    BOOL _beamAvailable;
    BOOL _torchAvailable;
    BOOL _widthPreviewing;
    float _previewWidth;
    float _visualBrightness;
    float _visualWidth;
}
- (BOOL)tracking {
    return _slider.isTracking || _power.panActive ||
           _widthIndicator.isTracking;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithWhite:0.012 alpha:1];
        self.layer.cornerRadius = 44;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.accessibilityIdentifier = @"flashlight18.panel";

        _artwork = [[MM5IArtworkView alloc] initWithFrame:self.bounds];
        // 原版:美术就绪才加入面板;未就绪退化自绘控件。
        if (_artwork.ready) [self addSubview:_artwork];

        _beam = [[MM5IBeamView alloc] initWithFrame:CGRectZero];
        [self addSubview:_beam];

        _widthIndicator = [[MM5IWidthIndicator alloc] initWithFrame:CGRectZero];
        [_widthIndicator addTarget:self
                            action:@selector(widthRequested:)
                  forControlEvents:UIControlEventValueChanged];
        [_widthIndicator addTarget:self
                            action:@selector(widthBegan)
                  forControlEvents:UIControlEventTouchDown];
        [_widthIndicator addTarget:self
                            action:@selector(ended)
                  forControlEvents:UIControlEventTouchUpInside |
                                           UIControlEventTouchUpOutside |
                                           UIControlEventTouchCancel];
        [self addSubview:_widthIndicator];

        _slider = [UISlider new];
        _slider.minimumValue = 0;
        _slider.maximumValue = 1;
        _slider.transform = CGAffineTransformMakeRotation(-M_PI_2);
        // 原版:自定义轨道/滑块图片(UIGraphicsImageRenderer),
        // 非 tint 色。轨道 12x7 圆角 3.5、capInsets(3,5,3,5);
        // 滑块 7x7 椭圆;色 RGBA(0.87,0.84,1,0.98),最大轨
        // 白 alpha 0.14。
        UIColor *accent = [UIColor colorWithRed:0.87 green:0.84 blue:1
                                          alpha:0.98];
        UIImage * (^trackImage)(UIColor *) = ^UIImage *(UIColor *color) {
            UIGraphicsImageRenderer *renderer =
                [[UIGraphicsImageRenderer alloc]
                    initWithSize:CGSizeMake(12, 7)];
            UIImage *image = [renderer
                imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                    [color setFill];
                    [[UIBezierPath
                        bezierPathWithRoundedRect:CGRectMake(0, 0, 12, 7)
                                     cornerRadius:3.5] fill];
                }];
            return [image resizableImageWithCapInsets:UIEdgeInsetsMake(
                                                          3, 5, 3, 5)];
        };
        [_slider setMinimumTrackImage:trackImage(accent)
                             forState:UIControlStateNormal];
        [_slider setMaximumTrackImage:trackImage([UIColor colorWithWhite:1
                                                                    alpha:0.14])
                             forState:UIControlStateNormal];
        UIGraphicsImageRenderer *thumbRenderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(7, 7)];
        UIImage *thumb = [thumbRenderer
            imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [accent setFill];
                [[UIBezierPath
                    bezierPathWithOvalInRect:CGRectMake(0, 0, 7, 7)] fill];
            }];
        [_slider setThumbImage:thumb forState:UIControlStateNormal];
        [_slider setThumbImage:thumb forState:UIControlStateHighlighted];
        _slider.accessibilityLabel =
            MM5IText(@"手电筒亮度，长按可输入百分比",
                     @"Flashlight brightness. Hold to enter a percentage.");
        _slider.accessibilityIdentifier = @"flashlight18.brightness";
        [_slider addTarget:self
                    action:@selector(sliderChanged:)
          forControlEvents:UIControlEventValueChanged];
        [_slider addTarget:self
                    action:@selector(began)
          forControlEvents:UIControlEventTouchDown];
        [_slider addTarget:self
                    action:@selector(ended)
          forControlEvents:UIControlEventTouchUpInside |
                           UIControlEventTouchUpOutside |
                           UIControlEventTouchCancel];
        _slider.accessibilityCustomActions = @[
            [[UIAccessibilityCustomAction alloc]
                initWithName:MM5IText(@"输入亮度百分比",
                                      @"Enter brightness percentage")
                      target:self
                    selector:@selector(accessibilityEdit)],
        ];
        [self addSubview:_slider];

        _percent = [UILabel new];
        _percent.textAlignment = NSTextAlignmentCenter;
        _percent.textColor =
            [UIColor colorWithRed:0.87 green:0.84 blue:1 alpha:0.8];
        _percent.font = [UIFont monospacedDigitSystemFontOfSize:11
                                                         weight:UIFontWeightMedium];
        _percent.alpha = 0;
        [self addSubview:_percent];

        _power = [[MM5ITorchButton alloc] initWithFrame:CGRectZero];
        _power.isAccessibilityElement = YES;
        _power.accessibilityTraits = UIAccessibilityTraitButton;
        _power.accessibilityHint =
            MM5IText(@"轻点开关手电筒，上下拖动调节亮度",
                     @"Tap to turn off or on. Drag vertically to adjust "
                     @"brightness.");
        _power.accessibilityIdentifier = @"flashlight18.power";
        __weak __typeof(self) weakSelf = self;
        _power.touchBegan = ^{
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_iconStartLevel = self->_level;
            self->_iconStartWidth = self->_beam.width;
            self->_visualBrightness = self->_level;
            self->_visualWidth = self->_iconStartWidth;
            if (self->_artwork.ready) {
                // 原版:从美术当前显示点续拖,atanh 偏移防跳变。
                CGPoint displayed = self->_artwork.displayedPoint;
                self->_visualBrightness = (float)displayed.x;
                self->_visualWidth = (float)displayed.y;
                float shownB = MM5IClampF((float)displayed.x, 0.001f, 0.999f);
                float startB = MM5IClampF(self->_level, 0.001f, 0.999f);
                self->_iconStartLevel =
                    (float)tanh(atanh(startB) +
                                (atanh(shownB) - atanh(startB)));
                float shownW = MM5IClampF((float)displayed.y, 0.001f, 0.999f);
                float startW =
                    MM5IClampF(self->_iconStartWidth, 0.001f, 0.999f);
                self->_iconStartWidth =
                    (float)tanh(atanh(startW) +
                                (atanh(shownW) - atanh(startW)));
            }
            [self updateArtwork];
            if (self.interactionChanged) self.interactionChanged(YES);
        };
        _power.dragChanged = ^(CGFloat deltaY) {
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self || !self->_slider.isEnabled) return;
            if (!self->_artwork.ready) self->_percent.alpha = 1;
            float start = MM5IClampF(self->_iconStartLevel, 0.001f, 0.999f);
            float value = (float)tanh(atanh(start) - deltaY / 133.333);
            value = MM5IClampF(value, 0, 1);
            self->_visualBrightness = value;
            if (self.brightnessChanged) self.brightnessChanged(value);
            [self updateArtwork];
        };
        _power.widthDragged = ^(CGFloat deltaX) {
            __strong __typeof(weakSelf) self = weakSelf;
            // 左右滑调粗细不被 beam 通道可用性挡:开着就能拖,
            // 视觉宽度先变,硬件宽度排队发出。
            if (!self || self->_level <= 0) return;
            float start = MM5IClampF(self->_iconStartWidth, 0.001f, 0.999f);
            float value = (float)tanh(atanh(start) + deltaX / 66.667);
            value = MM5IClampF(value, 0, 1);
            self->_visualWidth = value;
            [self requestPreviewWidth:value];
        };
        _power.touchEnded = ^(BOOL cancelled, BOOL moved) {
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [UIView animateWithDuration:0.25
                             animations:^{ self->_percent.alpha = 0; }];
            if (self.interactionChanged) self.interactionChanged(NO);
            [self updateArtwork];
        };
        _power.holdRequested = ^{
            __strong __typeof(weakSelf) self = weakSelf;
            if (self && self.editRequested) self.editRequested();
        };
        _power.tapRequested = ^{ [weakSelf toggle]; };
        [_power setNativeArtwork:_artwork.ready];
        // 原版:美术就绪时隐藏自绘光束、宽度指示器与滑杆,
        // 只留 .ca 界面(此前只藏光束,新版界面叠控件是根因)。
        if (_artwork.ready) {
            _beam.hidden = YES;
            _widthIndicator.hidden = YES;
            _slider.hidden = YES;
        }
        _power.accessibilityCustomActions = @[
            [[UIAccessibilityCustomAction alloc]
                initWithName:MM5IText(@"增加亮度", @"Increase brightness")
                      target:self
                    selector:@selector(increaseBrightness)],
            [[UIAccessibilityCustomAction alloc]
                initWithName:MM5IText(@"降低亮度", @"Decrease brightness")
                      target:self
                    selector:@selector(decreaseBrightness)],
            [[UIAccessibilityCustomAction alloc]
                initWithName:MM5IText(@"加宽光束", @"Widen beam")
                      target:self
                    selector:@selector(increaseWidth)],
            [[UIAccessibilityCustomAction alloc]
                initWithName:MM5IText(@"收窄光束", @"Narrow beam")
                      target:self
                    selector:@selector(decreaseWidth)],
            [[UIAccessibilityCustomAction alloc]
                initWithName:MM5IText(@"输入亮度百分比",
                                      @"Enter brightness percentage")
                      target:self
                    selector:@selector(accessibilityEdit)],
        ];
        self.accessibilityElements = @[_power, _slider, _widthIndicator];
        [self addSubview:_power];

        _message = [UILabel new];
        _message.textAlignment = NSTextAlignmentCenter;
        _message.textColor = [UIColor colorWithWhite:1 alpha:0.85];
        _message.font = [UIFont systemFontOfSize:11];
        _message.numberOfLines = 2;
        [self addSubview:_message];

        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc]
            initWithTarget:self action:@selector(close)];
        swipe.direction = UISwipeGestureRecognizerDirectionDown;
        swipe.delegate = self;
        [self addGestureRecognizer:swipe];

        [self updateLevel:0 available:NO overheated:NO continuous:NO];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    // 原版 F18Panel layoutSubviews 精确布局。
    CGRect bounds = self.bounds;
    CGFloat w = CGRectGetWidth(bounds), h = CGRectGetHeight(bounds);
    _artwork.frame = bounds;
    _widthIndicator.frame = CGRectMake((w - 212) / 2, 70, 212, 38);
    _beam.frame = CGRectMake((w - 224) / 2, 93, 224, h - 211);
    _slider.bounds = CGRectMake(0, 0, 112, 44);
    _slider.center = CGPointMake(w - 38, 170);
    _percent.frame = CGRectMake(w - 68, 231, 60, 22);
    _power.frame = _artwork.ready
                       ? CGRectMake(0, 48, w, h - 48)
                       : CGRectMake((w - 92) / 2, h - 128, 92, 116);
    _message.frame = CGRectMake(26, 37, w - 52, 30);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldReceiveTouch:(UITouch *)touch {
    UIView *view = touch.view;
    return ![view isDescendantOfView:_power] &&
           ![view isDescendantOfView:_slider] &&
           ![view isDescendantOfView:_widthIndicator];
}
- (void)updateLevel:(float)level
          available:(BOOL)available
         overheated:(BOOL)overheated
         continuous:(BOOL)continuous {
    _level = MM5IClampF(level, 0, 1);
    _torchAvailable = available && !overheated;
    if (!_slider.isTracking) _slider.value = _level;
    _percent.text = [NSString stringWithFormat:@"%.0f%%", _level * 100];
    _slider.accessibilityValue = _percent.text;
    _beam.intensity = _level;
    _slider.enabled = _torchAvailable || _level > 0;
    _power.enabled = _torchAvailable || _level > 0;
    _power.lit = _level > 0;
    _widthIndicator.enabled = _beamAvailable && _torchAvailable;
    _power.accessibilityLabel =
        _level > 0 ? MM5IText(@"关闭手电筒", @"Turn flashlight off")
                   : MM5IText(@"打开手电筒", @"Turn flashlight on");
    if (!_messageTimer) {
        // 彻底关闭(level=0)显示已关闭,不报不可用。
        _message.text = overheated
                            ? MM5IText(@"温度过高，请稍后再试",
                                       @"Too warm. Try again later.")
                            : (_level <= 0
                                   ? MM5IText(@"手电筒已关闭",
                                              @"Flashlight off")
                                   : (!available
                                          ? MM5IText(@"手电筒暂不可用",
                                                     @"Flashlight unavailable")
                                          : nil));
    }
    [self updateArtwork];
}
- (void)updateBeamWidth:(float)width
              available:(BOOL)available
              confirmed:(BOOL)confirmed {
    // 原版 updateBeamWidth:available:confirmed:宽度指示器
    // enabled 不要求 level>0;预览中不被外部值覆盖。
    _beamAvailable = available;
    _widthIndicator.enabled = available && _torchAvailable;
    if (_power.panActive && _widthPreviewing) {
        [self updateArtwork];
        return;
    }
    if (_widthPreviewing && _torchAvailable) {
        if (_power.panActive || _widthIndicator.isTracking) {
            [self updateArtwork];
            return;
        }
        if (confirmed && fabsf(width - _previewWidth) > 0.001f) {
            [self updateArtwork];
            return;
        }
    }
    _widthPreviewing = NO;
    _widthIndicator.previewing = NO;
    _widthIndicator.confirmed = confirmed;
    _widthIndicator.value = MM5IClampF(width, 0, 1);
    _beam.width = _widthIndicator.value; // 未确认保持用户宽度不回弹
    if (!confirmed)
        _widthIndicator.accessibilityValue =
            MM5IText(@"尚未确认", @"Unconfirmed");
    _power.accessibilityHint =
        available
            ? MM5IText(@"轻点开关；上下拖动调亮度，左右拖动调宽度",
                       @"Tap to switch. Drag vertically for brightness, "
                       @"horizontally for width.")
            : MM5IText(@"轻点开关手电筒，上下拖动调节亮度",
                       @"Tap to turn off or on. Drag vertically to adjust "
                       @"brightness.");
    [self updateArtwork];
}
- (void)updateArtwork {
    // 原版 updateArtwork:pan 中且对应控件 enabled 才用视觉值。
    BOOL touching = _power.panActive;
    float brightness =
        (_power.panActive && _slider.isEnabled) ? _visualBrightness : _level;
    float width = _power.panActive ? _visualWidth : _beam.width;
    [_artwork updateBrightness:brightness
                         width:width
                      touching:touching
                widthAvailable:_beamAvailable];
}
- (void)setExpandedAppearance:(BOOL)expanded {
    [_artwork setExpanded:expanded];
}
- (void)widthBegan {
    if (_interactionChanged) _interactionChanged(YES);
}
- (void)requestPreviewWidth:(float)width {
    // 原版 requestPreviewWidth:无定时清除预览,靠
    // updateBeamWidth 的 confirmed 值收敛。
    _widthPreviewing = YES;
    _previewWidth = MM5IClampF(width, 0, 1);
    _widthIndicator.previewing = YES;
    _widthIndicator.confirmed = NO;
    _widthIndicator.value = _previewWidth;
    _beam.width = _previewWidth;
    _widthIndicator.accessibilityValue = [NSString
        stringWithFormat:MM5IText(@"%.0f%%，正在调节", @"%.0f%%, adjusting"),
                         _previewWidth * 100];
    if (_widthChanged) _widthChanged(_previewWidth);
    [self updateArtwork];
}
- (void)widthRequested:(MM5IWidthIndicator *)sender {
    if (sender.isEnabled) [self requestPreviewWidth:sender.requestedValue];
}
- (void)showMessage:(NSString *)message {
    [_messageTimer invalidate];
    _message.text = message;
    __weak __typeof(self) weakSelf = self;
    _messageTimer = [NSTimer
        scheduledTimerWithTimeInterval:2.5
                               repeats:NO
                                 block:^(NSTimer *timer) {
                                     __strong __typeof(weakSelf) self =
                                         weakSelf;
                                     if (!self) return;
                                     self->_message.text = nil;
                                     self->_messageTimer = nil;
                                 }];
}
- (void)sliderChanged:(UISlider *)slider {
    if (fabsf(slider.value - _holdStartValue) > 0.02f) {
        [_holdTimer invalidate];
        _holdTimer = nil;
    }
    _visualBrightness = slider.value;
    _percent.text =
        [NSString stringWithFormat:@"%.0f%%", slider.value * 100];
    if (_brightnessChanged) _brightnessChanged(slider.value);
    [self updateArtwork];
}
- (void)toggle {
    if (_toggleRequested) _toggleRequested();
}
- (BOOL)accessibilityEdit {
    if (_editRequested) _editRequested();
    return _editRequested != nil;
}
- (BOOL)increaseBrightness {
    if (_brightnessChanged)
        _brightnessChanged(MM5IClampF(_level + 0.1f, 0, 1));
    return YES;
}
- (BOOL)decreaseBrightness {
    if (_brightnessChanged)
        _brightnessChanged(MM5IClampF(_level - 0.1f, 0, 1));
    return YES;
}
- (BOOL)increaseWidth {
    if (!_widthIndicator.isEnabled) return NO;
    [self requestPreviewWidth:_beam.width + 0.1f];
    return YES;
}
- (BOOL)decreaseWidth {
    if (!_widthIndicator.isEnabled) return NO;
    [self requestPreviewWidth:_beam.width - 0.1f];
    return YES;
}
- (void)close {
    if (_collapseRequested) _collapseRequested();
}
- (void)began {
    _percent.alpha = 1;
    _holdStartValue = _slider.value;
    _visualBrightness = _slider.value;
    if (_interactionChanged) _interactionChanged(YES);
    [_holdTimer invalidate];
    __weak __typeof(self) weakSelf = self;
    _holdTimer = [NSTimer timerWithTimeInterval:0.55
                                        repeats:NO
                                          block:^(NSTimer *timer) {
                                              __strong __typeof(weakSelf) self =
                                                  weakSelf;
                                              if (self && self->_slider.isTracking &&
                                                  self.editRequested)
                                                  self.editRequested();
                                          }];
    [[NSRunLoop mainRunLoop] addTimer:_holdTimer
                              forMode:NSRunLoopCommonModes];
}
- (void)ended {
    [_holdTimer invalidate];
    _holdTimer = nil;
    [UIView animateWithDuration:0.25
                     animations:^{ self->_percent.alpha = 0; }];
    if (_interactionChanged) _interactionChanged(NO);
    [self updateArtwork];
}
@end

#pragma mark - 百分比输入(原 editBrightness / parsePercentage)

static BOOL MM5IParsePercentage(NSString *text, float *out) {
    if (!text) return NO;
    NSString *trimmed = [text
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    trimmed = [trimmed
        stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                            locale:[NSLocale
                                       localeWithLocaleIdentifier:@"en_US_POSIX"]];
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@","
                                                 withString:@"."];
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@"。"
                                                 withString:@"."];
    if (!trimmed.length) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:trimmed];
    scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    double value = 0;
    if (![scanner scanDouble:&value] || !scanner.isAtEnd) return NO;
    if (!(value >= 0 && value <= 100)) return NO;
    *out = (float)(value / 100.0);
    return YES;
}

#pragma mark - 浮窗呈现(原 F18Overlay / F18PassthroughWindow /
// F18RootController / F18PillButton)

@interface MM5IPillButton : UIButton
@property (nonatomic) BOOL nativeIconOnly;
@end
@implementation MM5IPillButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGRect bounds = self.bounds;
    if (_nativeIconOnly) {
        // 岛占用时只让图标区可点,其余透传给系统岛。
        CGFloat side = CGRectGetHeight(bounds);
        bounds = CGRectMake(CGRectGetWidth(bounds) - side, 0, side, side);
    }
    return CGRectContainsPoint(CGRectInset(bounds, -6, -6), point);
}
@end

@interface MM5IRootController : UIViewController
@property (nonatomic, copy) void (^geometryChanged)(void);
@end
@implementation MM5IRootController
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_geometryChanged) _geometryChanged();
}
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    if (_geometryChanged) _geometryChanged();
}
- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:
           (id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak __typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:nil
                                 completion:^(
                                     id<UIViewControllerTransitionCoordinatorContext>
                                         context) {
                                     if (weakSelf.geometryChanged)
                                         weakSelf.geometryChanged();
                                 }];
}
- (BOOL)prefersStatusBarHidden { return NO; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}
@end

@interface MM5IPassthroughWindow : UIWindow
@end
@implementation MM5IPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self.rootViewController.view ? nil : hit;
}
@end

@interface MM5IOverlay : NSObject
@property (nonatomic, readonly) BOOL started;
@property (nonatomic, readonly) BOOL nativePresentation;
+ (instancetype)shared;
- (void)start;
- (void)reloadSettings;
- (void)nativeStateChanged;
- (void)updateNativeAnchor:(UIView *)anchor;
- (void)setNativeIslandOccupied:(BOOL)occupied;
- (void)teardown;
@end

@implementation MM5IOverlay {
    MM5ITorchBackend *_backend;
    MM5IPassthroughWindow *_window;
    MM5IRootController *_root;
    MM5IPanel *_panel;
    MM5IPillButton *_pill;
    UIButton *_backdrop;
    NSTimer *_pollTimer;
    NSTimer *_collapseTimer;
    __weak UIWindow *_previousKeyWindow;
    __weak UIView *_nativeAnchor;
    UIAlertController *_editor;
    BOOL _started;
    BOOL _enabled;
    BOOL _autoExpand;
    BOOL _nativePresentation;
    BOOL _expanded;
    BOOL _screenBlanked;
    BOOL _islandHardware;
    BOOL _islandOccupied;
    BOOL _wasOn;
    BOOL _writing;
    BOOL _refreshPending;
    BOOL _geometryPending;
    NSUInteger _transition;
    BOOL _observing;
}
+ (instancetype)shared {
    static MM5IOverlay *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [MM5IOverlay new]; });
    return shared;
}
- (BOOL)started { return _started; }
- (BOOL)nativePresentation { return _nativePresentation; }

- (void)start {
    if (_started) {
        [self reloadSettings];
        return;
    }
    _started = YES;
    _enabled = MM5IOn();
    _autoExpand = MM5IAutoExpand();
    _islandHardware = MM5IIslandHardware();
    _nativePresentation = MM5IUsesNativeIsland();
    id controller = MM5IFlashlightController();
    if (!controller) {
        NSLog(@"[Flashlight18] Native flashlight controller missing; "
              @"overlay disabled.");
        _started = NO;
        return;
    }
    _backend = [[MM5ITorchBackend alloc] initWithController:controller];
    __weak __typeof(self) weakSelf = self;
    _backend.stateChanged = ^{ [weakSelf syncState]; };
    _backend.operationFailed = ^(NSString *reason) {
        __strong __typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSString *message =
            [reason isEqualToString:@"overheated"]
                ? MM5IText(@"温度过高，请稍后再试",
                           @"Too warm. Try again later.")
                : (self->_backend.level <= 0
                       ? MM5IText(@"手电筒已关闭", @"Flashlight off")
                       : MM5IText(@"手电筒暂不可用",
                                  @"Flashlight unavailable"));
        [self->_panel showMessage:message];
        [self syncState];
    };
    if (_nativePresentation) {
        NSLog(@"[Flashlight18] Native aperture presentation selected; "
              @"no floating window created.");
        [self observeSettingsAndScreen];
        [self syncState];
        return;
    }
    _root = [MM5IRootController new];
    _root.view.backgroundColor = [UIColor clearColor];
    _root.geometryChanged = ^{ [weakSelf scheduleGeometry]; };
    _window = [[MM5IPassthroughWindow alloc]
        initWithFrame:[UIScreen mainScreen].bounds];
    // 找 SpringBoard 主 scene(排除 Aperture/Curtain/Keyboard 窗口)。
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        BOOL usable = YES;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSString *name = NSStringFromClass([window class]);
            if ([name containsString:@"Aperture"] ||
                [name containsString:@"Curtain"] ||
                [name containsString:@"Keyboard"]) {
                usable = NO;
                break;
            }
        }
        if (usable) {
            _window.windowScene = (UIWindowScene *)scene;
            break;
        }
    }
    _window.rootViewController = _root;
    _window.backgroundColor = [UIColor clearColor];
    _window.windowLevel = UIWindowLevelStatusBar + 75;
    _window.accessibilityIdentifier = @"flashlight18.window";
    _window.hidden = YES;

    _backdrop = [UIButton buttonWithType:UIButtonTypeCustom];
    _backdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    _backdrop.hidden = YES;
    _backdrop.accessibilityLabel =
        MM5IText(@"收起手电筒面板", @"Dismiss flashlight controls");
    [_backdrop addTarget:self
                  action:@selector(collapse)
        forControlEvents:UIControlEventTouchUpInside];
    [_root.view addSubview:_backdrop];

    _pill = [MM5IPillButton buttonWithType:UIButtonTypeCustom];
    _pill.backgroundColor = [UIColor blackColor];
    _pill.layer.cornerCurve = kCACornerCurveContinuous;
    _pill.tintColor = [UIColor colorWithRed:1 green:0.82 blue:0.42 alpha:1];
    _pill.accessibilityLabel =
        MM5IText(@"展开手电筒控制", @"Expand flashlight controls");
    _pill.accessibilityIdentifier = @"flashlight18.pill";
    [_pill setImage:[UIImage systemImageNamed:@"flashlight.on.fill"]
           forState:UIControlStateNormal];
    [_pill addTarget:self
              action:@selector(expand)
    forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *longPress =
        [[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(longPress:)];
    [_pill addGestureRecognizer:longPress];
    [_root.view addSubview:_pill];

    _panel = [[MM5IPanel alloc] initWithFrame:CGRectZero];
    _panel.hidden = YES;
    _panel.brightnessChanged = ^(float brightness) {
        __strong __typeof(weakSelf) self = weakSelf;
        if (!self || !self->_enabled) return;
        self->_writing = YES;
        [self->_backend setBrightness:brightness];
        self->_writing = NO;
        [self syncState];
        [self resetCollapseTimer];
    };
    _panel.toggleRequested = ^{
        __strong __typeof(weakSelf) self = weakSelf;
        if (!self || !self->_enabled) return;
        [self->_backend toggle];
        [self resetCollapseTimer];
    };
    _panel.widthChanged = ^(float width) {
        if (MM5IBeamTrial())
            [[MM5IBeamClient shared] requestWidth:width];
    };
    _panel.collapseRequested = ^{ [weakSelf collapse]; };
    _panel.editRequested = ^{ [weakSelf editBrightness]; };
    _panel.interactionChanged = ^(BOOL interacting) {
        __strong __typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (interacting) {
            [self->_collapseTimer invalidate];
            self->_collapseTimer = nil;
        } else {
            [self resetCollapseTimer];
        }
    };
    [_root.view addSubview:_panel];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(beamStateChanged:)
               name:MM5IBeamStateChanged
             object:nil];
    [self observeSettingsAndScreen];
    [self syncState];
}
- (void)observeSettingsAndScreen {
    if (_observing) return;
    _observing = YES;
    __weak __typeof(self) weakSelf = self;
    int token = 0;
    notify_register_dispatch(
        "com.apple.springboard.hasBlankedScreen", &token,
        dispatch_get_main_queue(), ^(int t) {
            uint64_t state = 0;
            notify_get_state(t, &state);
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_screenBlanked = state != 0;
            if (self->_screenBlanked) [self collapse];
            [self->_backend refresh];
            [self syncState];
        });
    uint64_t state = 0;
    if (token) notify_get_state(token, &state);
    _screenBlanked = state != 0;
    int prefsToken = 0;
    notify_register_dispatch(
        "iya.banana.flashlight18/preferences-changed", &prefsToken,
        dispatch_get_main_queue(),
        ^(int t) { [weakSelf reloadSettings]; });
}
- (void)beamStateChanged:(NSNotification *)notification {
    [self syncState];
}
- (void)reloadSettings {
    _enabled = MM5IOn();
    _autoExpand = MM5IAutoExpand();
    if (!_enabled) [self collapse];
    [_backend refresh];
    [self syncState];
}
- (void)nativeStateChanged {
    if (_refreshPending) return;
    _refreshPending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_refreshPending = NO;
        if (!self->_started) return;
        [self->_backend refresh];
        [self syncState];
    });
}
- (void)syncState {
    if (!_started || !_backend) return;
    BOOL on = _backend.level > 0;
    BOOL turnedOn = on && !_wasOn;
    _wasOn = on;
    if (_nativePresentation) {
        if (turnedOn && _autoExpand) MM5IRequestNativeExpansion();
        return;
    }
    [_panel updateLevel:_backend.level
              available:_backend.available
             overheated:_backend.overheated
             continuous:_backend.continuous];
    MM5IBeamClient *beam = [MM5IBeamClient shared];
    [_panel updateBeamWidth:beam.width
                  available:beam.available && MM5IBeamTrial()
                  confirmed:beam.status == 4];
    _pill.accessibilityValue =
        [NSString stringWithFormat:@"%.0f%%", _backend.level * 100];
    [self layoutOverlay];
    if (!_enabled || _screenBlanked) {
        [_pollTimer invalidate];
        _pollTimer = nil;
        [_collapseTimer invalidate];
        _collapseTimer = nil;
        if (_expanded) [self collapse];
        _window.hidden = YES;
        return;
    }
    if (!on && !_expanded) {
        _window.hidden = YES;
        [_pollTimer invalidate];
        _pollTimer = nil;
        return;
    }
    _window.hidden = NO;
    if (turnedOn && _autoExpand && !_writing && !_expanded)
        [self expand];
    if (!_pollTimer) {
        __weak __typeof(self) weakSelf = self;
        _pollTimer = [NSTimer
            scheduledTimerWithTimeInterval:0.4
                                   repeats:YES
                                     block:^(NSTimer *timer) {
                                         __strong __typeof(weakSelf) self =
                                             weakSelf;
                                         [self->_backend refresh];
                                         [self syncState];
                                     }];
        _pollTimer.tolerance = 0.15;
    }
}
- (void)scheduleGeometry {
    if (_geometryPending || _nativePresentation) return;
    _geometryPending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_geometryPending = NO;
        [self layoutOverlay];
    });
}
- (BOOL)landscape {
    UIInterfaceOrientation orientation =
        _window.windowScene.interfaceOrientation;
    if (orientation != UIInterfaceOrientationUnknown)
        return UIInterfaceOrientationIsLandscape(orientation);
    CGRect bounds = _root.view.bounds;
    return CGRectGetWidth(bounds) > CGRectGetHeight(bounds);
}
- (CGRect)collapsedFrame {
    CGRect bounds = _root.view.bounds;
    if (_islandHardware && _islandOccupied && _nativeAnchor &&
        _nativeAnchor.window) {
        CGRect anchor = [_root.view convertRect:_nativeAnchor.bounds
                                       fromView:_nativeAnchor];
        if (!CGRectIsEmpty(anchor)) return anchor;
    }
    if ([self landscape]) {
        UIEdgeInsets safe = _root.view.safeAreaInsets;
        CGFloat height = 110;
        return CGRectMake(CGRectGetWidth(bounds) - safe.right - 64,
                          (CGRectGetHeight(bounds) - height) / 2, 44, height);
    }
    CGFloat width = _islandHardware ? 148 : 110;
    CGFloat height = _islandHardware ? 36 : 44;
    // 收起横条缩短并下移到灵动岛下方留 8pt 间距,不重叠黑边
    // (岛 y=11 高37,底边48;横条 y=56)。
    CGFloat top = _islandHardware
                      ? 56
                      : MAX(12, _root.view.safeAreaInsets.top + 8);
    return CGRectMake((CGRectGetWidth(bounds) - width) / 2, top, width,
                      height);
}
- (CGRect)expandedFrame {
    CGRect bounds = _root.view.bounds;
    CGSize size = MM5IPanelSize();
    size.width = MIN(size.width, CGRectGetWidth(bounds) - 24);
    size.height = MIN(size.height, CGRectGetHeight(bounds) - 24);
    if ([self landscape]) {
        UIEdgeInsets safe = _root.view.safeAreaInsets;
        return CGRectMake(CGRectGetWidth(bounds) - safe.right - size.width - 12,
                          (CGRectGetHeight(bounds) - size.height) / 2,
                          size.width, size.height);
    }
    CGRect collapsed = [self collapsedFrame];
    CGFloat y = CGRectGetMaxY(collapsed) + 8; // 横条下方留间距不重叠
    if (y + size.height > CGRectGetHeight(bounds) - 12)
        y = CGRectGetHeight(bounds) - size.height - 12;
    return CGRectMake((CGRectGetWidth(bounds) - size.width) / 2, MAX(12, y),
                      size.width, size.height);
}
- (void)layoutOverlay {
    if (_nativePresentation || !_window) return;
    _backdrop.frame = _root.view.bounds;
    _window.hidden = !_enabled || _screenBlanked ||
                     (_backend.level <= 0 && !_expanded);
    CGRect collapsed = [self collapsedFrame];
    _pill.frame = collapsed;
    _pill.layer.cornerRadius = CGRectGetHeight(collapsed) / 2;
    BOOL iconOnly = _islandHardware && _islandOccupied && !_expanded &&
                    ![self landscape];
    _pill.nativeIconOnly = iconOnly;
    _pill.contentHorizontalAlignment =
        iconOnly ? UIControlContentHorizontalAlignmentRight
                 : UIControlContentHorizontalAlignmentCenter;
    if (CGAffineTransformIsIdentity(_panel.transform))
        _panel.frame = [self expandedFrame];
}
- (void)expand {
    [[MM5IBeamClient shared] refresh];
    if (!_started || !_enabled || _screenBlanked || _nativePresentation)
        return;
    [self resetCollapseTimer];
    if (_expanded) return;
    _expanded = YES;
    NSUInteger transition = ++_transition;
    _window.hidden = NO;
    CGRect expanded = [self expandedFrame];
    CGRect collapsed = [self collapsedFrame];
    _panel.hidden = NO;
    _panel.transform = CGAffineTransformIdentity;
    _panel.frame = expanded;
    [_panel setExpandedAppearance:YES];
    _panel.layer.anchorPoint = CGPointMake(0.5, 0);
    _panel.center = CGPointMake(CGRectGetMidX(expanded),
                                CGRectGetMinY(expanded));
    CGFloat scale = MAX(0.2, CGRectGetWidth(collapsed) /
                                 CGRectGetWidth(expanded));
    _panel.transform = CGAffineTransformMakeScale(scale, scale);
    _panel.alpha = 0;
    _pill.hidden = YES;
    _backdrop.hidden = NO;
    _backdrop.alpha = 0;
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    [UIView animateWithDuration:reduceMotion ? 0.15 : 0.42
                          delay:0
         usingSpringWithDamping:0.82
          initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self->_panel.transform = CGAffineTransformIdentity;
                         self->_panel.center =
                             CGPointMake(CGRectGetMidX(expanded),
                                         CGRectGetMinY(expanded));
                         self->_panel.alpha = 1;
                         self->_backdrop.alpha = 1;
                     }
                     completion:^(BOOL finished) {
                         if (transition == self->_transition)
                             UIAccessibilityPostNotification(
                                 UIAccessibilityLayoutChangedNotification,
                                 self->_panel);
                     }];
}
- (void)collapse {
    if (_editor) [self finishEditing];
    [_root dismissViewControllerAnimated:YES completion:nil];
    [_collapseTimer invalidate];
    _collapseTimer = nil;
    if (!_expanded) {
        _panel.hidden = YES;
        _backdrop.hidden = YES;
        _pill.hidden = NO;
        [self layoutOverlay];
        return;
    }
    _expanded = NO;
    [_panel setExpandedAppearance:NO];
    NSUInteger transition = ++_transition;
    _pill.hidden = NO;
    _pill.alpha = 0;
    CGRect collapsed = [self collapsedFrame];
    CGRect expanded = [self expandedFrame];
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    [UIView animateWithDuration:reduceMotion ? 0.15 : 0.32
                          delay:0
         usingSpringWithDamping:0.9
          initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         CGFloat scale =
                             MAX(0.2, CGRectGetWidth(collapsed) /
                                          CGRectGetWidth(expanded));
                         self->_panel.transform =
                             CGAffineTransformMakeScale(scale, scale);
                         self->_panel.center =
                             CGPointMake(CGRectGetMidX(collapsed),
                                         CGRectGetMinY(collapsed));
                         self->_panel.alpha = 0;
                         self->_backdrop.alpha = 0;
                         self->_pill.alpha = 1;
                     }
                     completion:^(BOOL finished) {
                         if (transition != self->_transition) return;
                         self->_panel.hidden = YES;
                         self->_panel.transform = CGAffineTransformIdentity;
                         self->_backdrop.hidden = YES;
                         [self layoutOverlay];
                     }];
}
- (void)resetCollapseTimer {
    [_collapseTimer invalidate];
    _collapseTimer = nil;
    if (!_enabled || _editor || _nativePresentation) return;
    __weak __typeof(self) weakSelf = self;
    _collapseTimer = [NSTimer
        scheduledTimerWithTimeInterval:8.0
                               repeats:NO
                                 block:^(NSTimer *timer) {
                                     __strong __typeof(weakSelf) self =
                                         weakSelf;
                                     if (!self) return;
                                     if (self->_panel.tracking) {
                                         [self resetCollapseTimer];
                                     } else {
                                         [self collapse];
                                     }
                                 }];
}
- (void)longPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) [self expand];
}
- (void)editBrightness {
    if (!_enabled || _editor) return;
    [_collapseTimer invalidate];
    _collapseTimer = nil;
    UIAlertController *editor = [UIAlertController
        alertControllerWithTitle:MM5IText(@"亮度", @"Brightness")
                         message:MM5IText(
                                     @"输入 0–100，可含小数；0 为关闭。",
                                     @"Enter 0–100. Decimals allowed; 0 "
                                     @"turns off.")
                  preferredStyle:UIAlertControllerStyleAlert];
    _editor = editor;
    __weak __typeof(self) weakSelf = self;
    float currentLevel = _backend.level; // 直读,不走 KVC
    [editor addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeDecimalPad;
        field.text = [NSString
            stringWithFormat:@"%.1f", currentLevel * 100];
        field.accessibilityLabel =
            MM5IText(@"亮度百分比", @"Brightness percentage");
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        [field addTarget:weakSelf
                  action:@selector(percentageChanged:)
        forControlEvents:UIControlEventEditingChanged];
    }];
    [editor addAction:[UIAlertAction
                          actionWithTitle:MM5IText(@"取消", @"Cancel")
                                    style:UIAlertActionStyleCancel
                                  handler:^(UIAlertAction *action) {
                                      [weakSelf finishEditing];
                                  }]];
    [editor addAction:[UIAlertAction
                          actionWithTitle:MM5IText(@"完成", @"Done")
                                    style:UIAlertActionStyleDefault
                                  handler:^(UIAlertAction *action) {
                                      __strong __typeof(weakSelf) self =
                                          weakSelf;
                                      float value = 0;
                                      if (MM5IParsePercentage(
                                              editor.textFields.firstObject.text,
                                              &value))
                                          [self->_backend
                                              setBrightness:value];
                                      [self finishEditing];
                                  }]];
    for (UIScene *scene in
         [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) _previousKeyWindow = window;
        }
    }
    [_window makeKeyWindow];
    [_root presentViewController:editor animated:YES completion:nil];
}
- (void)percentageChanged:(UITextField *)field {
    float value = 0;
    BOOL valid = MM5IParsePercentage(field.text, &value);
    _editor.actions.lastObject.enabled = valid;
    _editor.message =
        valid ? MM5IText(@"输入 0–100，可含小数；0 为关闭。",
                         @"Enter 0–100. Decimals allowed; 0 turns off.")
              : MM5IText(@"范围为 0–100，请输入有效数字。",
                         @"Enter a valid number between 0 and 100.");
}
- (void)finishEditing {
    _editor = nil;
    [_window endEditing:YES];
    if (_previousKeyWindow) [_previousKeyWindow makeKeyWindow];
    else [_window resignKeyWindow];
    _previousKeyWindow = nil;
    [self resetCollapseTimer];
}
- (void)updateNativeAnchor:(UIView *)anchor {
    if (_nativePresentation || !_islandHardware) return;
    _nativeAnchor = anchor;
    [self scheduleGeometry];
}
- (void)setNativeIslandOccupied:(BOOL)occupied {
    if (_nativePresentation) return;
    if (_islandOccupied == occupied) return;
    _islandOccupied = occupied;
    if (occupied && _expanded) [self collapse];
    [self scheduleGeometry];
}
- (void)teardown {
    [self collapse];
    [_pollTimer invalidate];
    _pollTimer = nil;
    [_collapseTimer invalidate];
    _collapseTimer = nil;
    _expanded = NO;
    _panel.hidden = YES;
    _backdrop.hidden = YES;
    _window.hidden = YES;
    if (_previousKeyWindow) [_previousKeyWindow makeKeyWindow];
    _previousKeyWindow = nil;
}
@end

#pragma mark - 原生岛 coordinator(原 F18NativeCoordinator)

@interface MM5INativeCoordinator : NSObject
@property (nonatomic, weak) id element;
@property (nonatomic, readonly) MM5IPanel *panel;
@property (nonatomic, readonly) BOOL interacting;
@property (nonatomic, readonly) BOOL hasEditor;
- (instancetype)initWithElement:(id)element;
- (void)attachToHost:(UIView *)host;
- (void)detach;
- (void)invalidateLayout;
- (UIViewController *)hostController;
- (void)collapse;
- (void)refreshInteractionLease;
@end

@implementation MM5INativeCoordinator {
    MM5IPanel *_panel;
    MM5ITorchBackend *_backend;
    NSMapTable<UIView *, NSNumber *> *_hiddenViews;
    UIAlertController *_editor;
    __weak UIViewController *_presenter;
    __weak UIWindow *_previousKeyWindow;
    BOOL _interacting;
    NSTimer *_alertKeepAlive;
}
- (MM5IPanel *)panel { return _panel; }
- (BOOL)interacting { return _interacting; }
- (BOOL)hasEditor { return _editor != nil; }
- (instancetype)initWithElement:(id)element {
    if ((self = [super init])) {
        _element = element;
        _hiddenViews = [NSMapTable weakToStrongObjectsMapTable];
        _backend = [[MM5ITorchBackend alloc]
            initWithController:MM5IFlashlightController()];
        _panel = [[MM5IPanel alloc]
            initWithFrame:CGRectMake(0, 0, MM5IPanelSize().width,
                                     MM5IPanelSize().height)];
        _panel.layer.cornerRadius = 44;
        __weak __typeof(self) weakSelf = self;
        _backend.stateChanged = ^{ [weakSelf updatePanel]; };
        _backend.operationFailed = ^(NSString *reason) {
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self->_panel
                showMessage:[reason isEqualToString:@"overheated"]
                                ? MM5IText(@"温度过高，请稍后再试",
                                           @"Too warm. Try again later.")
                                : (self->_backend.level <= 0
                                       ? MM5IText(@"手电筒已关闭",
                                                  @"Flashlight off")
                                       : MM5IText(@"手电筒暂不可用",
                                                  @"Flashlight unavailable"))];
            [self updatePanel];
        };
        _panel.brightnessChanged = ^(float brightness) {
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self || !MM5IOn()) return;
            [self->_backend setBrightness:brightness];
            [self updatePanel];
        };
        _panel.widthChanged = ^(float width) {
            if (MM5IBeamTrial())
                [[MM5IBeamClient shared] requestWidth:width];
        };
        _panel.toggleRequested = ^{
            __strong __typeof(weakSelf) self = weakSelf;
            if (self && MM5IOn()) [self->_backend toggle];
        };
        _panel.collapseRequested = ^{ [weakSelf collapse]; };
        _panel.editRequested = ^{ [weakSelf editBrightness]; };
        _panel.interactionChanged = ^(BOOL interacting) {
            [weakSelf interactionChanged:interacting];
        };
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(beamStateChanged:)
                   name:MM5IBeamStateChanged
                 object:nil];
        [self updatePanel];
    }
    return self;
}
- (void)dealloc {
    [_alertKeepAlive invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)beamStateChanged:(NSNotification *)notification {
    [self updatePanel];
}
- (void)updatePanel {
    [_panel updateLevel:_backend.level
              available:_backend.available
             overheated:_backend.overheated
             continuous:_backend.continuous];
    MM5IBeamClient *beam = [MM5IBeamClient shared];
    [_panel updateBeamWidth:beam.width
                  available:beam.available && MM5IBeamTrial()
                  confirmed:beam.status == 4];
}
- (void)interactionChanged:(BOOL)interacting {
    _interacting = interacting;
    [self refreshInteractionLease];
    [self updatePanel];
}
- (void)refreshInteractionLease {
    // 交互中续期系统自动收起计时,防拖动一半岛收起。
    id host = MM5IProp(_element, @"activityHost");
    SEL resetSel = NSSelectorFromString(@"resetAutomaticInvalidationTimer");
    if (host && MM5ISignatureMatches([host class], resetSel, @[@"v"])) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(host, resetSel);
        } @catch (__unused NSException *e) {}
    }
    [_alertKeepAlive invalidate];
    _alertKeepAlive = nil;
    if (!_interacting && !_panel.tracking && !_editor) return;
    __weak __typeof(self) weakSelf = self;
    _alertKeepAlive = [NSTimer timerWithTimeInterval:0.25
                                             repeats:YES
                                               block:^(NSTimer *timer) {
                                                   __strong __typeof(weakSelf)
                                                       self = weakSelf;
                                                   if (!self ||
                                                       (!self->_interacting &&
                                                        !self->_panel.tracking &&
                                                        !self->_editor)) {
                                                       [timer invalidate];
                                                       return;
                                                   }
                                                   [self refreshInteractionLease];
                                               }];
    [[NSRunLoop mainRunLoop] addTimer:_alertKeepAlive
                              forMode:NSRunLoopCommonModes];
}
- (void)attachToHost:(UIView *)host {
    if (!host || !MM5IOn()) {
        [self detach];
        return;
    }
    // 原版:仅 superview 变化时才 addSubview/设 frame/刷新光束/
    // setExpandedAppearance:YES;同 host 重复 layout 只补隐藏
    // 新子视图并 updatePanel,避免展开动画被反复重启。
    BOOL hostChanged = _panel.superview != host;
    if (hostChanged) {
        [self detach];
        [host addSubview:_panel];
    }
    for (UIView *subview in host.subviews) {
        if (subview == _panel) continue;
        if (![_hiddenViews objectForKey:subview])
            [_hiddenViews setObject:@(subview.hidden) forKey:subview];
        subview.hidden = YES;
    }
    if (hostChanged) {
        [[MM5IBeamClient shared] refresh];
        _panel.frame = host.bounds;
        _panel.hidden = NO;
        if (host.subviews.lastObject != _panel)
            [host bringSubviewToFront:_panel];
        [_backend refresh];
    }
    [self updatePanel];
    if (hostChanged) [_panel setExpandedAppearance:YES];
}
- (void)detach {
    _interacting = NO;
    if (_editor && _presenter.presentedViewController == _editor)
        [_presenter dismissViewControllerAnimated:YES completion:nil];
    if (_editor) [self finishEditing];
    [_panel setExpandedAppearance:NO];
    [_panel removeFromSuperview];
    for (UIView *view in _hiddenViews.keyEnumerator.allObjects) {
        NSNumber *hidden = [_hiddenViews objectForKey:view];
        if (hidden) view.hidden = hidden.boolValue;
    }
    [_hiddenViews removeAllObjects];
    [_alertKeepAlive invalidate];
    _alertKeepAlive = nil;
}
- (void)invalidateLayout {
    SEL sel = NSSelectorFromString(
        @"preferredContentSizeDidInvalidateForContentViewProvider:");
    id host = MM5IProp(_element, @"layoutHost");
    if (host && MM5ISignatureMatches([host class], sel, @[@"v", @"@"])) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(host, sel, _element);
        } @catch (__unused NSException *e) {}
    }
}
- (UIViewController *)hostController {
    // 原版:layoutHost 是 VC 用之;否则 panel.window 的
    // rootViewController。
    id host = MM5IProp(_element, @"layoutHost");
    if ([host isKindOfClass:[UIViewController class]]) return host;
    return _panel.window.rootViewController;
}
- (void)collapse {
    UIViewController *host = [self hostController];
    while (host.parentViewController) host = host.parentViewController;
    SEL sel = NSSelectorFromString(@"_collapseExpandedElementIfPossible");
    if (host && MM5ISignatureMatches([host class], sel, @[@"B"])) {
        @try {
            ((BOOL (*)(id, SEL))objc_msgSend)(host, sel);
            return;
        } @catch (__unused NSException *e) {}
    }
    if (host && MM5ISignatureMatches([host class], sel, @[@"v"])) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(host, sel);
            return;
        } @catch (__unused NSException *e) {}
    }
    // 原版兜底:layoutHost preferredLayoutModeDidInvalidate
    // ForLayoutSpecifier:element,系统重算 preferredLayoutMode。
    SEL invalidateSel = NSSelectorFromString(
        @"preferredLayoutModeDidInvalidateForLayoutSpecifier:");
    id layoutHost = MM5IProp(_element, @"layoutHost");
    if (layoutHost &&
        MM5ISignatureMatches([layoutHost class], invalidateSel,
                             @[@"v", @"@"])) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(layoutHost, invalidateSel,
                                                  _element);
        } @catch (__unused NSException *e) {}
    }
    [self detach];
    [self invalidateLayout];
}
- (void)editBrightness {
    if (_editor || !MM5IOn()) return;
    UIViewController *presenter = [self hostController];
    while (presenter.presentedViewController)
        presenter = presenter.presentedViewController;
    if (!presenter) return;
    _presenter = presenter;
    UIAlertController *editor = [UIAlertController
        alertControllerWithTitle:MM5IText(@"亮度", @"Brightness")
                         message:MM5IText(
                                     @"输入 0–100，可含小数；0 为关闭。",
                                     @"Enter 0–100. Decimals allowed; 0 "
                                     @"turns off.")
                  preferredStyle:UIAlertControllerStyleAlert];
    _editor = editor;
    __weak __typeof(self) weakSelf = self;
    float currentLevel = _backend.level; // 直读,不走 KVC
    [editor addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeDecimalPad;
        field.text = [NSString
            stringWithFormat:@"%.1f", currentLevel * 100];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        [field addTarget:weakSelf
                  action:@selector(inputChanged:)
        forControlEvents:UIControlEventEditingChanged];
    }];
    [editor addAction:[UIAlertAction
                          actionWithTitle:MM5IText(@"取消", @"Cancel")
                                    style:UIAlertActionStyleCancel
                                  handler:^(UIAlertAction *action) {
                                      [weakSelf finishEditing];
                                  }]];
    [editor addAction:[UIAlertAction
                          actionWithTitle:MM5IText(@"完成", @"Done")
                                    style:UIAlertActionStyleDefault
                                  handler:^(UIAlertAction *action) {
                                      __strong __typeof(weakSelf) self =
                                          weakSelf;
                                      float value = 0;
                                      if (MM5IParsePercentage(
                                              editor.textFields.firstObject.text,
                                              &value))
                                          [self->_backend
                                              setBrightness:value];
                                      [self finishEditing];
                                  }]];
    [self refreshInteractionLease];
    for (UIScene *scene in
         [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) _previousKeyWindow = window;
        }
    }
    [_panel.window makeKeyWindow];
    [presenter presentViewController:editor animated:YES completion:nil];
}
- (void)inputChanged:(UITextField *)field {
    float value = 0;
    BOOL valid = MM5IParsePercentage(field.text, &value);
    _editor.actions.lastObject.enabled = valid;
    _editor.message =
        valid ? MM5IText(@"输入 0–100，可含小数；0 为关闭。",
                         @"Enter 0–100. Decimals allowed; 0 turns off.")
              : MM5IText(@"范围为 0–100，请输入有效数字。",
                         @"Enter a valid number between 0 and 100.");
}
- (void)finishEditing {
    [_panel.window endEditing:YES];
    if (_previousKeyWindow) [_previousKeyWindow makeKeyWindow];
    else [_panel.window resignKeyWindow];
    _previousKeyWindow = nil;
    _presenter = nil;
    _editor = nil;
    [self refreshInteractionLease];
}
@end

static char kMM5ICoordinatorKey;
static NSHashTable<MM5INativeCoordinator *> *MM5ICoordinators(void) {
    static NSHashTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = [NSHashTable weakObjectsHashTable];
    });
    return table;
}
static MM5INativeCoordinator *MM5ICoordinatorForElement(id element,
                                                          BOOL create) {
    if (!element) return nil;
    MM5INativeCoordinator *coordinator =
        objc_getAssociatedObject(element, &kMM5ICoordinatorKey);
    if (!coordinator && create) {
        coordinator = [[MM5INativeCoordinator alloc] initWithElement:element];
        objc_setAssociatedObject(element, &kMM5ICoordinatorKey, coordinator,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [MM5ICoordinators() addObject:coordinator];
    }
    return coordinator;
}
static void MM5IDetachAllCoordinators(void) {
    for (MM5INativeCoordinator *coordinator in
         MM5ICoordinators().allObjects) {
        [coordinator detach];
        [coordinator invalidateLayout];
    }
}

#pragma mark - 原生岛 hook

static IMP origPreferredEdgeOutsets;
static IMP origLayoutHostContainer;
static IMP origSetLayoutMode;
static IMP origSetActivityHost;
static IMP origSetLayoutHost;
static IMP origSetFlashlightOn;
static IMP origPreferredLayoutMode;
static IMP origGestureShouldBegin;
static IMP origCollapseExpanded; // B 或 v,返回类型见下
static BOOL collapseReturnsBool;
static IMP origPostLevel;
static IMP origPostAvailability;
static IMP origPostOverheated;
static IMP origContainerLayout;
static IMP origContainsAnyContent;

static NSInteger MM5ILayoutMode(id element) {
    SEL sel = NSSelectorFromString(@"layoutMode");
    if (!MM5ISignatureMatches([element class], sel, @[@"q"]))
        return -1;
    @try {
        return ((NSInteger (*)(id, SEL))objc_msgSend)(element, sel);
    } @catch (__unused NSException *e) { return -1; }
}
static BOOL MM5IIsFlashlightElement(id element) {
    Class cls = objc_getClass("SBFlashlightActivityElement");
    return cls && [element isKindOfClass:cls];
}
static BOOL MM5INativeActive(id element) {
    return MM5IOn() && MM5IUsesNativeIsland() &&
           MM5IIsFlashlightElement(element);
}
static BOOL MM5IElementFlashlightOn(id element) {
    // 原版 helper:查 element isFlashlightOn;无此方法时退回
    // SBUIFlashlightController level/flashlightLevel。
    BOOL on = NO;
    if (MM5IBoolProp(element, @"isFlashlightOn", &on)) return on;
    id controller = MM5IFlashlightController();
    SEL levelSel = NSSelectorFromString(@"level");
    if (MM5ISignatureMatches([controller class], levelSel, @[@"Q"])) {
        @try {
            if (((NSUInteger (*)(id, SEL))objc_msgSend)(controller,
                                                        levelSel) > 0)
                return YES;
        } @catch (__unused NSException *e) {}
    }
    id native = MM5IIvarId(controller, "_flashlight");
    SEL flashSel = NSSelectorFromString(@"flashlightLevel");
    if (native && MM5ISignatureMatches([native class], flashSel, @[@"f"])) {
        @try {
            return ((float (*)(id, SEL))objc_msgSend)(native, flashSel) > 0;
        } @catch (__unused NSException *e) {}
    }
    return NO;
}

// 原版自动展开状态机:元素弱注册表 + pending/deadline +
// alert 持有。setFlashlightOn/setActivityHost/setLayoutHost/
// layout 均注册元素,请求时遍历注册表(最近元素优先)经
// activityHost 发 alert;preferredLayoutMode 仅 pending 期间
// 返回 3(此前只要开灯就返回 3,岛无法收起;且请求时靠猜
// _currentFirstElement,首次展开前协调器表为空,自动展开
// 经常无目标——两处均为根因)。
static NSHashTable *MM5IElements(void) {
    static NSHashTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = [NSHashTable weakObjectsHashTable];
    });
    return table;
}
static __weak id MM5ILastElement;
static __weak id MM5IExpansionElement;
static __weak id MM5IExpansionHost;
static id MM5IExpansionAlert;
static BOOL MM5IExpansionPending;
static BOOL MM5IExpansionScheduled;
static NSTimeInterval MM5IExpansionDeadline;
static NSUInteger MM5IExpansionGeneration;

static void MM5IAttemptNativeExpansion(void);
static void MM5IScheduleNativeExpansionAttempt(void) {
    if (MM5IExpansionScheduled || !MM5IExpansionPending) return;
    MM5IExpansionScheduled = YES;
    NSUInteger generation = MM5IExpansionGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{
        MM5IExpansionScheduled = NO;
        if (generation == MM5IExpansionGeneration)
            MM5IAttemptNativeExpansion();
    });
}
static void MM5IRegisterElement(id element) {
    if (!MM5IIsFlashlightElement(element)) return;
    [MM5IElements() addObject:element];
    MM5ILastElement = element;
    if (MM5IExpansionPending) MM5IScheduleNativeExpansionAttempt();
}
static void MM5IClearExpansion(void) {
    MM5IExpansionPending = NO;
    MM5IExpansionGeneration++;
    MM5IExpansionAlert = nil;
    MM5IExpansionElement = nil;
    MM5IExpansionHost = nil;
}
static void MM5IAttemptNativeExpansion(void) {
    if (!MM5IAutoExpand() || !MM5IUsesNativeIsland() ||
        !MM5IExpansionPending)
        return;
    if (CFAbsoluteTimeGetCurrent() > MM5IExpansionDeadline) {
        MM5IClearExpansion();
        return;
    }
    // 已有 alert 且仍有效、元素已展开:收尾。
    if (MM5IExpansionAlert && MM5IExpansionElement &&
        MM5ILayoutMode(MM5IExpansionElement) == 3) {
        MM5IExpansionPending = NO;
        return;
    }
    NSMutableArray *elements = [NSMutableArray array];
    if (MM5ILastElement) [elements addObject:MM5ILastElement];
    for (id element in MM5IElements().allObjects) {
        if (element != MM5ILastElement) [elements addObject:element];
    }
    for (id element in elements) {
        if (!MM5IIsFlashlightElement(element) ||
            !MM5IElementFlashlightOn(element))
            continue;
        if (MM5ILayoutMode(element) == 3) {
            MM5IExpansionPending = NO;
            return;
        }
        id host = MM5IProp(element, @"activityHost");
        if (!host) continue;
        // 旧 alert 作废(原版 invalidateWithReason:obsolete)。
        if (MM5IExpansionAlert &&
            (MM5IExpansionElement != element ||
             MM5IExpansionHost != host)) {
            SEL invalidateSel =
                NSSelectorFromString(@"invalidateWithReason:");
            if (MM5ISignatureMatches([MM5IExpansionAlert class],
                                     invalidateSel, @[@"v", @"@"])) {
                @try {
                    ((void (*)(id, SEL, id))objc_msgSend)(
                        MM5IExpansionAlert, invalidateSel,
                        @"Flashlight18 obsolete expansion");
                } @catch (__unused NSException *e) {}
            }
            MM5IExpansionAlert = nil;
        }
        if (MM5IExpansionAlert && MM5IExpansionElement == element &&
            MM5IExpansionHost == host) {
            BOOL valid = YES;
            BOOL parsed = MM5IBoolProp(MM5IExpansionAlert, @"isValid",
                                       &valid);
            if (!parsed || valid) {
                [MM5ICoordinatorForElement(element, NO) invalidateLayout];
                break;
            }
            MM5IExpansionAlert = nil;
        }
        SEL alertSel =
            NSSelectorFromString(@"alertWithReason:implicitlyDismissable:");
        SEL alertSel2 = NSSelectorFromString(@"alertWithReason:");
        id alert = nil;
        @try {
            if (MM5ISignatureMatches([host class], alertSel,
                                     @[@"@", @"@", @"B"])) {
                alert = ((id (*)(id, SEL, id, BOOL))objc_msgSend)(
                    host, alertSel, @"Flashlight18 automatic expansion", YES);
            } else if (MM5ISignatureMatches([host class], alertSel2,
                                            @[@"@", @"@"])) {
                alert = ((id (*)(id, SEL, id))objc_msgSend)(
                    host, alertSel2, @"Flashlight18 automatic expansion");
            }
        } @catch (__unused NSException *e) {}
        if (!alert) continue;
        MM5IExpansionAlert = alert;
        MM5IExpansionElement = element;
        MM5IExpansionHost = host;
        SEL addBlockSel = NSSelectorFromString(@"addInvalidationBlock:");
        if (MM5ISignatureMatches([alert class], addBlockSel,
                                 @[@"v", @"@?"])) {
            __weak id weakElement = element;
            __weak id weakAlert = alert;
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    alert, addBlockSel, ^{
                        if (MM5ILayoutMode(weakElement) != 3) {
                            MM5INativeCoordinator *coordinator =
                                MM5ICoordinatorForElement(weakElement, NO);
                            if (coordinator && !coordinator.interacting &&
                                !coordinator.panel.tracking)
                                [coordinator detach];
                        }
                        if (MM5IExpansionAlert == weakAlert) {
                            MM5IExpansionAlert = nil;
                            MM5IExpansionElement = nil;
                            MM5IExpansionHost = nil;
                        }
                    });
            } @catch (__unused NSException *e) {}
        }
        [MM5ICoordinatorForElement(element, NO) invalidateLayout];
        break;
    }
    // pending 期间周期重试,直到展开或 deadline(原版同)。
    if (MM5IExpansionPending &&
        CFAbsoluteTimeGetCurrent() < MM5IExpansionDeadline) {
        NSUInteger generation = MM5IExpansionGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           if (generation == MM5IExpansionGeneration)
                               MM5IAttemptNativeExpansion();
                       });
    }
}
void MM5IRequestNativeExpansion(void) {
    if (!MM5IAutoExpand() || !MM5IUsesNativeIsland()) return;
    MM5IExpansionPending = YES;
    MM5IExpansionDeadline = CFAbsoluteTimeGetCurrent() + 3.0;
    MM5IExpansionGeneration++;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(),
                       ^{ MM5IAttemptNativeExpansion(); });
        return;
    }
    MM5IScheduleNativeExpansionAttempt();
}
static void MM5IRequestNativeExpansionForElement(id element) {
    MM5IRegisterElement(element);
    MM5IRequestNativeExpansion();
}

// NSDirectionalEdgeInsets{top,leading,bottom,trailing};原版
// mode=3 时按传感器遮挡与窗口方向算负 outset 把岛撑到面板
// 尺寸,超出 maximum 或数值异常时返回原结果。
typedef struct {
    double top, leading, bottom, trailing;
} MM5IDirectionalInsets;

static UIWindow *MM5IRootSceneWindow(id element) {
    id layoutHost = MM5IProp(element, @"layoutHost");
    UIView *hostView = nil;
    if ([layoutHost isKindOfClass:[UIViewController class]])
        hostView = ((UIViewController *)layoutHost).viewIfLoaded;
    else if ([layoutHost isKindOfClass:[UIView class]])
        hostView = layoutHost;
    if (hostView.window) return hostView.window;
    Class rootClass = objc_getClass("SBRootSceneWindow");
    for (UIScene *scene in
         [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden && rootClass &&
                [window isKindOfClass:rootClass])
                return window;
        }
    }
    return nil;
}
static MM5IDirectionalInsets MM5IPreferredEdgeOutsets(
    id self, SEL _cmd, NSInteger mode, MM5IDirectionalInsets suggested,
    MM5IDirectionalInsets maximum) {
    if (!origPreferredEdgeOutsets) return suggested;
    MM5IDirectionalInsets result =
        ((MM5IDirectionalInsets (*)(id, SEL, NSInteger,
                                    MM5IDirectionalInsets,
                                    MM5IDirectionalInsets))
             origPreferredEdgeOutsets)(self, _cmd, mode, suggested, maximum);
    if (!MM5INativeActive(self) || mode != 3) return result;
    MM5IRegisterElement(self);
    double sensorHeight =
        MM5IIvarDouble(self, "_sensorObstructionHeight", 37);
    double sensorWidth =
        MM5IIvarDouble(self, "_sensorObstructionWidth", 125);
    if (!(sensorWidth > 0 && sensorWidth < 238.66666666666666))
        sensorWidth = 125;
    CGSize panel = MM5IPanelSize();
    UIWindow *window = MM5IRootSceneWindow(self);
    UIInterfaceOrientation orientation =
        window.windowScene.interfaceOrientation;
    BOOL landscape = orientation == UIInterfaceOrientationLandscapeLeft ||
                     orientation == UIInterfaceOrientationLandscapeRight ||
                     (window && CGRectGetWidth(window.bounds) >
                                    CGRectGetHeight(window.bounds));
    if (!landscape) {
        // 竖屏:top 内缩 44 把面板下移(不与状态栏/传感器重叠),
        // leading=trailing=-(面板宽-传感器宽)/2 黑边对齐,
        // bottom 补回下移量使总高=面板高(已缩短)。
        if (!(sensorHeight > 0 && sensorHeight <= 100)) return result;
        double leading = -(panel.width - sensorWidth) / 2.0;
        double topInset = 44.0;
        double bottom = -(panel.height - sensorHeight + topInset);
        if (!(leading >= -100 && leading <= -20)) return result;
        if (maximum.bottom > bottom || maximum.leading > leading ||
            maximum.trailing > leading)
            return result;
        result.top = topInset;
        result.leading = leading;
        result.bottom = bottom;
        result.trailing = leading;
        return result;
    }
    // 横屏:目标高=min(窗口高-24,面板高),超出传感器部分在
    // top/bottom 间按 maximum 上限分配;leading/trailing 按
    // 传感器较小边算。
    double targetHeight = panel.height;
    if (window)
        targetHeight = MIN(CGRectGetHeight(window.bounds) - 24, panel.height);
    double sensorMin = MIN(sensorWidth, sensorHeight);
    double sensorMax = MAX(sensorWidth, sensorHeight);
    if (!isfinite(targetHeight) || targetHeight <= 0 ||
        !(sensorMax > 0 && sensorMax <= 200) ||
        !(sensorMin > 0 && sensorMin <= 100))
        return result;
    double extra = targetHeight - sensorMax;
    if (extra < 0) return result;
    double topShare = MIN(extra / 2.0, MAX(0, -maximum.top));
    double bottomShare = extra - topShare;
    if (bottomShare > MAX(0, -maximum.bottom)) {
        bottomShare = MAX(0, -maximum.bottom);
        topShare = extra - bottomShare;
        if (topShare > MAX(0, -maximum.top)) return result;
    }
    double leading = -(panel.width - sensorMin);
    if (maximum.leading > leading || maximum.trailing > leading)
        return result;
    result.top = -topShare;
    result.leading = leading;
    result.bottom = -bottomShare;
    result.trailing = leading;
    return result;
}
static void MM5ILayoutHostContainer(id self, SEL _cmd, UIView *container) {
    if (origLayoutHostContainer)
        ((void (*)(id, SEL, UIView *))origLayoutHostContainer)(self, _cmd,
                                                               container);
    MM5IRegisterElement(self);
    MM5INativeCoordinator *coordinator =
        MM5ICoordinatorForElement(self, NO);
    if (!MM5INativeActive(self) || MM5ILayoutMode(self) != 3 ||
        ![container isKindOfClass:[UIView class]] ||
        CGRectGetHeight(container.bounds) < 240) {
        [coordinator detach];
        return;
    }
    if (!coordinator) coordinator = MM5ICoordinatorForElement(self, YES);
    [coordinator attachToHost:container];
}
static void MM5ISetLayoutMode(id self, SEL _cmd, NSInteger mode, id reason) {
    if (origSetLayoutMode)
        ((void (*)(id, SEL, NSInteger, id))origSetLayoutMode)(self, _cmd,
                                                              mode, reason);
    MM5IRegisterElement(self);
    if (mode == 3) {
        if (MM5ILastElement == self || MM5IExpansionElement == self)
            MM5IExpansionPending = NO;
    } else {
        [MM5ICoordinatorForElement(self, NO) detach];
    }
}
static void MM5ISetActivityHost(id self, SEL _cmd, id host) {
    id oldHost = MM5IProp(self, @"activityHost");
    if (origSetActivityHost)
        ((void (*)(id, SEL, id))origSetActivityHost)(self, _cmd, host);
    MM5IRegisterElement(self);
    if (!host || (oldHost && oldHost != host))
        [MM5ICoordinatorForElement(self, NO) detach];
    if (host && MM5IExpansionPending)
        MM5IScheduleNativeExpansionAttempt();
}
static void MM5ISetLayoutHost(id self, SEL _cmd, id host) {
    id oldHost = MM5IProp(self, @"layoutHost");
    if (origSetLayoutHost)
        ((void (*)(id, SEL, id))origSetLayoutHost)(self, _cmd, host);
    MM5IRegisterElement(self);
    if (oldHost && oldHost != host)
        [MM5ICoordinatorForElement(self, NO) detach];
    if (host && MM5IExpansionPending)
        MM5IScheduleNativeExpansionAttempt();
}
static void MM5ISetFlashlightOn(id self, SEL _cmd, BOOL on) {
    if (origSetFlashlightOn)
        ((void (*)(id, SEL, BOOL))origSetFlashlightOn)(self, _cmd, on);
    MM5IRegisterElement(self);
    if (on && MM5IAutoExpand())
        MM5IRequestNativeExpansionForElement(self);
    if (!on) {
        if (MM5ILastElement == self || MM5IExpansionElement == self)
            MM5IClearExpansion();
        [MM5ICoordinatorForElement(self, NO) detach];
    }
}
static NSInteger MM5IPreferredLayoutMode(id self, SEL _cmd) {
    NSInteger mode = origPreferredLayoutMode
        ? ((NSInteger (*)(id, SEL))origPreferredLayoutMode)(self, _cmd)
        : 0;
    MM5IRegisterElement(self);
    // 原版:仅自动展开 pending 期间、且该元素手电筒开着时
    // 偏好展开(mode=3);平时返回系统原值,岛可正常收起。
    if (MM5IAutoExpand() && MM5INativeActive(self) &&
        MM5IExpansionPending &&
        CFAbsoluteTimeGetCurrent() < MM5IExpansionDeadline &&
        MM5IElementFlashlightOn(self)) {
        id host = MM5IProp(self, @"activityHost");
        BOOL valid = YES;
        if (host && MM5IBoolProp(host, @"isValid", &valid) && !valid)
            return mode;
        return 3;
    }
    return mode;
}
static BOOL MM5ICoordinatorPanelActive(id element) {
    MM5INativeCoordinator *coordinator =
        MM5ICoordinatorForElement(element, NO);
    return coordinator && coordinator.panel.window &&
           MM5ILayoutMode(element) == 3;
}
static BOOL MM5IInhibitPan(id self, SEL _cmd) {
    return MM5INativeActive(self) && MM5ICoordinatorPanelActive(self);
}
static BOOL MM5IInhibitLongPress(id self, SEL _cmd) {
    return MM5INativeActive(self) && MM5ICoordinatorPanelActive(self);
}
static BOOL MM5IInteractiveDismissal(id self, SEL _cmd) {
    return MM5INativeActive(self) && MM5ICoordinatorPanelActive(self);
}
static BOOL MM5IGestureShouldBegin(id self, SEL _cmd,
                                   UIGestureRecognizer *recognizer) {
    BOOL result = origGestureShouldBegin
        ? ((BOOL (*)(id, SEL, id))origGestureShouldBegin)(
              self, _cmd, recognizer)
        : YES;
    if (!result || !MM5IOn()) return result;
    for (MM5INativeCoordinator *coordinator in
         MM5ICoordinators().allObjects) {
        UIView *panel = coordinator.panel;
        if (!panel.window || !panel.superview) continue;
        if (coordinator.interacting || coordinator.panel.tracking ||
            coordinator.hasEditor)
            return NO;
        if (CGRectContainsPoint(panel.bounds,
                                [recognizer locationInView:panel]))
            return NO;
    }
    return result;
}
static BOOL MM5ICollapseExpandedBool(id self, SEL _cmd) {
    if (MM5IOn()) {
        for (MM5INativeCoordinator *coordinator in
             MM5ICoordinators().allObjects) {
            if (coordinator.interacting || coordinator.panel.tracking ||
                coordinator.hasEditor) {
                [coordinator refreshInteractionLease];
                return NO;
            }
            if (coordinator.panel.window)
                [coordinator refreshInteractionLease];
        }
        MM5IExpansionPending = NO;
    }
    return origCollapseExpanded
        ? ((BOOL (*)(id, SEL))origCollapseExpanded)(self, _cmd) : YES;
}
static void MM5ICollapseExpandedVoid(id self, SEL _cmd) {
    if (MM5IOn()) {
        for (MM5INativeCoordinator *coordinator in
             MM5ICoordinators().allObjects) {
            if (coordinator.interacting || coordinator.panel.tracking ||
                coordinator.hasEditor) {
                [coordinator refreshInteractionLease];
                return;
            }
            if (coordinator.panel.window)
                [coordinator refreshInteractionLease];
        }
        MM5IExpansionPending = NO;
    }
    if (origCollapseExpanded)
        ((void (*)(id, SEL))origCollapseExpanded)(self, _cmd);
}

#pragma mark - 状态同步 hook

static void MM5IPostLevel(id self, SEL _cmd, NSUInteger level) {
    if (origPostLevel)
        ((void (*)(id, SEL, NSUInteger))origPostLevel)(self, _cmd, level);
    if (MM5IOn()) [[MM5IOverlay shared] nativeStateChanged];
}
static void MM5IPostAvailability(id self, SEL _cmd, BOOL available) {
    if (origPostAvailability)
        ((void (*)(id, SEL, BOOL))origPostAvailability)(self, _cmd,
                                                        available);
    if (MM5IOn()) [[MM5IOverlay shared] nativeStateChanged];
}
static void MM5IPostOverheated(id self, SEL _cmd, BOOL overheated) {
    if (origPostOverheated)
        ((void (*)(id, SEL, BOOL))origPostOverheated)(self, _cmd,
                                                      overheated);
    if (MM5IOn()) [[MM5IOverlay shared] nativeStateChanged];
}
static void MM5IContainerLayout(id self, SEL _cmd) {
    if (origContainerLayout)
        ((void (*)(id, SEL))origContainerLayout)(self, _cmd);
    if (MM5IOn() && [self isKindOfClass:[UIView class]])
        [[MM5IOverlay shared] updateNativeAnchor:(UIView *)self];
}
static BOOL MM5IContainsAnyContent(id self, SEL _cmd, id viewController) {
    BOOL result = origContainsAnyContent
        ? ((BOOL (*)(id, SEL, id))origContainsAnyContent)(self, _cmd,
                                                          viewController)
        : NO;
    if (MM5IOn()) {
        // 判断当前第一元素是否为手电筒活动(岛被占用)。
        BOOL occupied = NO;
        SEL sel = NSSelectorFromString(@"_currentFirstElement");
        id element = nil;
        if (MM5ISignatureMatches([self class], sel, @[@"@"])) {
            @try {
                element = ((id (*)(id, SEL))objc_msgSend)(self, sel);
            } @catch (__unused NSException *e) {}
        }
        Class elementClass = objc_getClass("SBFlashlightActivityElement");
        if (element && elementClass &&
            [element isKindOfClass:elementClass]) {
            occupied = YES;
            id elementVC = MM5IProp(element, @"elementViewController");
            UIView *view = MM5IProp(elementVC, @"viewIfLoaded");
            if ([view isKindOfClass:[UIView class]])
                [[MM5IOverlay shared] updateNativeAnchor:view];
        }
        [[MM5IOverlay shared] setNativeIslandOccupied:occupied];
    }
    return result;
}

static void MM5IInstallNativeIslandHooks(void) {
    static BOOL installed;
    if (installed) return;
    Class element = objc_getClass("SBFlashlightActivityElement");
    Class apertureVC = objc_getClass("SBSystemApertureViewController");
    if (!element) return; // 主类未就绪不置 flag,靠重复调用补装
    BOOL insetsOK = NO, layoutOK = NO, modeOK = NO;
    struct {
        const char *selector;
        __unsafe_unretained NSArray<NSString *> *types;
        IMP imp;
        IMP *orig;
        BOOL *flag;
    } hooks[] = {
        {"preferredEdgeOutsetsForLayoutMode:suggestedOutsets:maximumOutsets:",
         @[@"{NSDirectionalEdgeInsets=dddd}", @"q",
           @"{NSDirectionalEdgeInsets=dddd}",
           @"{NSDirectionalEdgeInsets=dddd}"],
         (IMP)MM5IPreferredEdgeOutsets, &origPreferredEdgeOutsets, &insetsOK},
        {"layoutHostContainerViewDidLayoutSubviews:", @[@"v", @"@"],
         (IMP)MM5ILayoutHostContainer, &origLayoutHostContainer, &layoutOK},
        {"setLayoutMode:reason:", @[@"v", @"q", @"@"],
         (IMP)MM5ISetLayoutMode, &origSetLayoutMode, NULL},
        {"setActivityHost:", @[@"v", @"@"],
         (IMP)MM5ISetActivityHost, &origSetActivityHost, NULL},
        {"setLayoutHost:", @[@"v", @"@"],
         (IMP)MM5ISetLayoutHost, &origSetLayoutHost, NULL},
        {"setFlashlightOn:", @[@"v", @"B"],
         (IMP)MM5ISetFlashlightOn, &origSetFlashlightOn, NULL},
        {"preferredLayoutMode", @[@"q"],
         (IMP)MM5IPreferredLayoutMode, &origPreferredLayoutMode, &modeOK},
    };
    for (size_t i = 0; i < sizeof(hooks) / sizeof(hooks[0]); i++) {
        SEL sel = NSSelectorFromString(@(hooks[i].selector));
        BOOL done = NO;
        if (MM5ISignatureMatches(element, sel, hooks[i].types))
            done = MMSwizzle(element, sel, hooks[i].imp, hooks[i].orig);
        if (hooks[i].flag) *hooks[i].flag = done;
    }
    // 新增手势定制方法(原版 class_addMethod + addProtocol)。
    struct {
        const char *selector;
        IMP imp;
    } additions[] = {
        {"inhibitSystemPanGesture", (IMP)MM5IInhibitPan},
        {"inhibitSystemLongPressGesture", (IMP)MM5IInhibitLongPress},
        {"interactiveDismissalEnabled", (IMP)MM5IInteractiveDismissal},
        {"isInteractiveDismissalEnabled", (IMP)MM5IInteractiveDismissal},
    };
    for (size_t i = 0; i < sizeof(additions) / sizeof(additions[0]); i++) {
        SEL sel = NSSelectorFromString(@(additions[i].selector));
        if (!class_getInstanceMethod(element, sel))
            MMAddMethod(element, sel, additions[i].imp, "B@:");
    }
    Protocol *protocol =
        objc_getProtocol("SBSystemApertureGestureCustomizing");
    if (protocol) class_addProtocol(element, protocol);

    if (apertureVC) {
        SEL gestureSel = NSSelectorFromString(@"gestureRecognizerShouldBegin:");
        if (MM5ISignatureMatches(apertureVC, gestureSel, @[@"B", @"@"]))
            MMSwizzle(apertureVC, gestureSel, (IMP)MM5IGestureShouldBegin,
                      &origGestureShouldBegin);
        SEL collapseSel =
            NSSelectorFromString(@"_collapseExpandedElementIfPossible");
        if (MM5ISignatureMatches(apertureVC, collapseSel, @[@"B"])) {
            collapseReturnsBool = YES;
            MMSwizzle(apertureVC, collapseSel,
                      (IMP)MM5ICollapseExpandedBool, &origCollapseExpanded);
        } else if (MM5ISignatureMatches(apertureVC, collapseSel, @[@"v"])) {
            collapseReturnsBool = NO;
            MMSwizzle(apertureVC, collapseSel,
                      (IMP)MM5ICollapseExpandedVoid, &origCollapseExpanded);
        }
    }
    // 次类未就绪不置 flag:已装部分幂等,重复调用补齐剩余。
    if (apertureVC) installed = YES;
    NSLog(@"[Flashlight18] Native aperture hooks: insets=%d layout=%d "
          @"mode=%d",
          insetsOK, layoutOK, modeOK);
}

static void MM5IInstallStateHooks(void) {
    static BOOL installed;
    if (installed) return;
    Class controller = objc_getClass("SBUIFlashlightController");
    Class container = objc_getClass("SBSystemApertureContainerView");
    Class aperture = objc_getClass("SBSystemApertureController");
    if (!controller) return; // 主类未就绪不置 flag
    struct {
        const char *selector;
        __unsafe_unretained NSArray<NSString *> *types;
        IMP imp;
        IMP *orig;
    } hooks[] = {
        {"_postLevelChangeNotification:", @[@"v", @"Q"],
         (IMP)MM5IPostLevel, &origPostLevel},
        {"_postAvailabilityChangeNotification:", @[@"v", @"B"],
         (IMP)MM5IPostAvailability, &origPostAvailability},
        {"_postOverheatedChangeNotification:", @[@"v", @"B"],
         (IMP)MM5IPostOverheated, &origPostOverheated},
    };
    for (size_t i = 0; i < sizeof(hooks) / sizeof(hooks[0]); i++) {
        SEL sel = NSSelectorFromString(@(hooks[i].selector));
        if (MM5ISignatureMatches(controller, sel, hooks[i].types))
            MMSwizzle(controller, sel, hooks[i].imp, hooks[i].orig);
    }
    SEL layoutSel = NSSelectorFromString(@"layoutSubviews");
    if (container &&
        MM5ISignatureMatches(container, layoutSel, @[@"v"]))
        MMSwizzle(container, layoutSel, (IMP)MM5IContainerLayout,
                  &origContainerLayout);
    SEL containsSel = NSSelectorFromString(
        @"systemApertureViewController:containsAnyContent:");
    if (aperture &&
        MM5ISignatureMatches(aperture, containsSel, @[@"B", @"@"]))
        MMSwizzle(aperture, containsSel, (IMP)MM5IContainsAnyContent,
                  &origContainsAnyContent);
    // 次类未就绪不置 flag:已装部分幂等,重复调用补齐剩余。
    if (container && aperture) installed = YES;
    NSLog(@"[Flashlight18] Native level hook=%d. Beam trial on by "
          @"default; media readiness checked separately.",
          origPostLevel != NULL);
}

#pragma mark - mediaserverd 光束段
// 已抽到独立瘦 dylib SystemBoxBeam.m(Foundation only,Filter
// mediaserverd),主 dylib 不再含守护段、永不注入 mediaserverd。

#pragma mark - 安装入口

void MMInstallBatch5I(void) {
    if (MM5IIsMediaServer()) return; // 光束守护在 SystemBoxBeam
    if (!MM5IIsSpringBoard()) return;
    // hook 只装一次且关时走原 IMP;开关变化靠每次调用本函数
    // (宿主 prefschanged)刷新呈现与光束客户端。
    MM5IInstallStateHooks();
    MM5IInstallNativeIslandHooks();
    if (MM5IOn()) {
        // ctor 阶段 UIApplication/UIScreen 未就绪,start 建窗会
        // 断言崩(同 DynamicX CI #195);未就绪延迟重试补装。
        UIApplication *app = [UIApplication sharedApplication];
        if (!app || app.windows.count == 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(2.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(),
                           ^{ MMInstallBatch5I(); });
            return;
        }
        [[MM5IOverlay shared] start];
        [[MM5IBeamClient shared] reloadSettings];
    } else {
        // 关时恢复:拆协调器面板(恢复原生子视图)、收浮窗、
        // 光束发恢复请求。
        MM5IDetachAllCoordinators();
        if ([MM5IOverlay shared].started)
            [[MM5IOverlay shared] teardown];
        [[MM5IOverlay shared] reloadSettings];
        [[MM5IBeamClient shared] reloadSettings];
    }
}
