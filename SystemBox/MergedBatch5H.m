// Batch5H 并入实现:Indicators / CowbellX(SimpleCowbell)。
// 接口:#import "MergedMore.h",导出 void MMInstallBatch5H(void),
// 幂等、无 ctor —— 须由宿主在 ctor/prefschanged/延迟重试时调用
// (同 Batch1-5G 模式);私有类一律 objc_getClass 动态查找,禁止
// 直接引用私有类符号;BluetoothManager 私有框架 dlopen 后取类。
// 签名按真实类型声明(标量/BOOL/double/CGRect 禁止写 id)。
// 两插件原 Filter 均为 com.apple.springboard,本文件亦只在
// SpringBoard 安装。关时:Indicators 停动画/移除 8 个圆点与观察者,
// CowbellX 移除自绘电池视图并恢复被隐藏子视图与背景色。
//
// 开关(默认关,MMOnDefaultOff,缺键=关):
//   indicatorsEnabled   (原 showIndicatorEnable)
//   cowbellXEnabled     (原包无偏好,恒开;此处由宿主开关门控)
// Indicators 子项(indicators 前缀;布尔缺键=固化值 true,故用
// MMOn 默认开读,显式 false 才关;数值 MMNumber 缺键/显式 0 时用
// 固化值,故数值子项无法显式设 0,设置页应种子写固化值):
//   indicatorsShowFlashlight / indicatorsShowRecording /
//   indicatorsShowVPN / indicatorsShowMute /
//   indicatorsShowOrientationLock / indicatorsShowBluetooth /
//   indicatorsShowLowPower / indicatorsShowDND   (均 true)
//   indicatorsShowCustomOrder                    (true)
//   indicatorsCustomOrder  字符串数组,缺键/非法时用固化顺序
//     [Mute, OrientationLock, DND, VPN, Flashlight, Bluetooth,
//      Recording, LowPower](读 com.systembox 域,无数组门控 API)
//   indicatorsSize=3 / indicatorsSpacing=9 /
//   indicatorsOffsetX=-350 / indicatorsOffsetY=-25
// 颜色固化包未写,固定原版代码默认值(浅/深各一,见下方表),
// 不提供颜色子项键。
//
// 宿主接入前提(本文件不改其它文件,见交付报告):
//  1. 构建文件列表加入 MergedBatch5H.m;MergedMore.h 声明
//     MMInstallBatch5H,MMCallOptionalInstalls 调用之。
//  2. 设置页提供上述开关/子项,数值种子写固化值。
//
// 逆向结论摘要(只读):
//  - Indicators 1.2-23(com.sini921.indicators,SpringBoard):
//    postinst 固化偏好 com.sini921.indicatorsprefs(见上子项);
//    原版缺键时布尔全 false、数值全 0、CustomOrder 默认
//    [Flashlight,Recording,VPN,Mute,OrientationLock,Bluetooth,
//    LowPower,DND],showIndicatorEnable=false 时不装任何 hook。
//    hook SBRecordingIndicatorViewController
//    calculateInitialIndicatorPositionAndSize(原方法后建 8 个
//    SBRecordingIndicatorView 圆点 alpha=0 并注册通知观察者,
//    仅建一次)与 viewDidAppear:(原方法后查 DND 初始态);
//    圆点中心约束 = VC _center 相对 view bounds 中心的偏移 +
//    offsetX/offsetY + spacing*倍数,宽高约束初始 0,动画改
//    宽高约束常数(size 为 VC 原生 _size,另加 indicatorSize)。
//    状态源:FlashlightLevel 通知 userInfo FlashlightValue>0、
//    UIScreenCapturedDidChange+isCaptured、
//    SBVPNConnectionChanged+SBTelephonyManager
//    isUsingVPNConnection、MuteStateChanged(自发,SBRingerControl
//    init/setRingerMuted 两法/SpringBoard 启动时发)、
//    OrientationLockChanged(自发,SBOrientationLockManager
//    lock/unlock/启动时发,isUserLocked)、BluetoothChanged
//    (自发,BluetoothManager bluetoothState 变化时发,_state==3)、
//    NSProcessInfoPowerStateDidChange+isLowPowerModeEnabled、
//    DNDRemoteServiceConnection addEventListener +
//    viewDidAppear 时 queryState 初始查询。
//    显示动画三段 UIViewPropertyAnimator:over 0.7s alpha=1
//    尺寸 _size*1.2+indicatorSize -> normal 0.7s alpha=1
//    _size+indicatorSize -> rest 2.0s alpha=0.8
//    _size*0.8+indicatorSize;隐藏 zero 1.0s alpha=0 尺寸 0;
//    每次 show/hide 前 stopAll(state==1 的 animator
//    stopAnimation:YES),均 dispatch_async 主队列。
//  - CowbellX 1.0.0(com.yaowell.cowbellx,SpringBoard,无偏好):
//    hook CCUICAPackageView layoutSubviews,packageName 含
//    LowPower/Battery,或 responder 链类名含 LowPower(链中先
//    遇 Brightness/Display 则否)判定为低电量模块,判定结果
//    associated object 缓存;命中则隐藏全部非 tag=9999 子视图、
//    背景 clear,叠加 CBCustomBatteryView(tag=9999,frame=bounds):
//    电池外框+端帽描边/填充、填充条宽随电量、百分比文字在
//    图标下方;低电量模式填充黄(1,0.8,0)字黑框黑,否则全白;
//    电量未知(<0)按 100%;UIDevice 电池监听恒开,电量/低电量
//    通知触发 updateBatteryData(变化才 setNeedsLayout/Display)。
// 与原版差异(宿主开关需要):hook 恒装、内部判开关(原版
// Indicators 关时不装 hook、CowbellX 无开关);开启/子项变更时
// 主动刷新当前状态与约束(原版改偏好须注销);关时拆除/恢复
// (原版卸载语义);圆点 animator 存 associated object 而非给
// SBRecordingIndicatorView 加属性方法;通知观察者为本文件
// handler 对象而非 VC 本身新增 ir_* 方法。
#import <Foundation/Foundation.h>
#import "SBXProbe.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import "MergedMore.h"

void MMInstallBatch5H(void);

#pragma mark - 开关 / 子项键

static NSString *const kHIndicators = @"indicatorsEnabled";
static NSString *const kHCowbell = @"cowbellXEnabled";

static BOOL HIsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL HIndicatorsOn(void) {
    if (MMOnDefaultOff(kHIndicators)) return YES;
    // 门控快照恒关兜底:直读偏好文件/域显式值(开关后开时
    // prefschanged 未刷新到本批次,圆点永不建)。
    for (NSString *path in @[
            @"/var/jb/var/mobile/Library/Preferences/"
             "com.systembox.plist",
            @"/var/mobile/Library/Preferences/com.systembox.plist"]) {
        id dict = [NSDictionary dictionaryWithContentsOfFile:path];
        id v = [dict isKindOfClass:[NSDictionary class]]
            ? dict[kHIndicators] : nil;
        if ([v isKindOfClass:[NSNumber class]] ||
            [v isKindOfClass:[NSString class]])
            return [v boolValue];
    }
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    CFPropertyListRef v = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)kHIndicators, CFSTR("com.systembox"));
    if (v) {
        BOOL on = NO;
        if (CFGetTypeID(v) == CFBooleanGetTypeID())
            on = CFBooleanGetValue((CFBooleanRef)v);
        else if (CFGetTypeID(v) == CFNumberGetTypeID()) {
            int n = 0;
            CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n);
            on = n != 0;
        }
        CFRelease(v);
        return on;
    }
    return NO;
}
static BOOL HCowbellOn(void) { return MMOnDefaultOff(kHCowbell); }
// 数值子项:MMNumber 缺键与显式 0 不可区分,0 时用固化值。
static double HNum(NSString *key, double solidified) {
    return MMNumberOr(key, solidified); // 显式 0 不当缺键
}
// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char HReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL HReturnsObject(id obj, SEL sel) {
    return HReturnType(obj, sel) == '@';
}
static BOOL HReturnsBool(id obj, SEL sel) {
    char t = HReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id HMsg(id obj, SEL sel) {
    return HReturnsObject(obj, sel)
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL HMsgBool(id obj, SEL sel) {
    return HReturnsBool(obj, sel)
        ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}

#pragma mark - Indicators:类型表

// 类型序同原版创建/约束序(默认顺序亦同此序)。
enum {
    HIndFlashlight = 0, HIndRecording, HIndVPN, HIndMute,
    HIndOrientationLock, HIndBluetooth, HIndLowPower, HIndDND,
    HIndCount
};
static NSString *HIndName(NSInteger type) {
    return @[@"Flashlight", @"Recording", @"VPN", @"Mute",
             @"OrientationLock", @"Bluetooth", @"LowPower",
             @"DND"][type];
}
static NSString *HIndShowKey(NSInteger type) {
    return @[@"indicatorsShowFlashlight", @"indicatorsShowRecording",
             @"indicatorsShowVPN", @"indicatorsShowMute",
             @"indicatorsShowOrientationLock",
             @"indicatorsShowBluetooth", @"indicatorsShowLowPower",
             @"indicatorsShowDND"][type];
}
// 布尔子项固化值全 true:MMOn 缺键=开、显式 false=关。
static BOOL HIndShow(NSInteger type) { (void)type; return YES; } // 子项开关已删,固化全开
// 原版代码颜色默认值(浅,深),固化包未覆盖。
static NSArray<NSString *> *HIndColors(NSInteger type) {
    return @[@[@"#285FF4FF", @"#4E85F5FF"],   // Flashlight
             @[@"#85B952FF", @"#A3D16EFF"],   // Recording
             @[@"#D6246EFF", @"#ED5393FF"],   // VPN
             @[@"#00B4D0FF", @"#59C4D0FF"],   // Mute
             @[@"#5A5AADFF", @"#7373B9FF"],   // OrientationLock
             @[@"#00C784FF", @"#00DA84FF"],   // Bluetooth
             @[@"#FFA500FF", @"#FFB733FF"],   // LowPower
             @[@"#7D3CBDFF", @"#AE74E8FF"]][type]; // DND
}
// SNUIColorUtils colorFromHex:useAlpha:YES 的等价实现:
// 去 #、大写、scanHexInt,RGBA 各字节/255。
static UIColor *HColorFromHex(NSString *hex) {
    NSString *s = [[hex stringByReplacingOccurrencesOfString:@"#"
                                                  withString:@""]
                      uppercaseString];
    unsigned int value = 0;
    [[NSScanner scannerWithString:s] scanHexInt:&value];
    return [UIColor colorWithRed:((value >> 24) & 0xFF) / 255.0
                           green:((value >> 16) & 0xFF) / 255.0
                            blue:((value >> 8) & 0xFF) / 255.0
                           alpha:(value & 0xFF) / 255.0];
}
static UIColor *HIndDynamicColor(NSInteger type) {
    NSArray<NSString *> *pair = HIndColors(type);
    UIColor *light = HColorFromHex(pair[0]);
    UIColor *dark = HColorFromHex(pair[1]);
    SEL sel = NSSelectorFromString(@"dynamicColorWithLightColor:darkColor:");
    if ([UIColor respondsToSelector:sel])
        return ((id (*)(id, SEL, id, id))objc_msgSend)(
            [UIColor class], sel, light, dark);
    return light;
}
static double HIndSize(void) { return 3.0; }
static double HIndSpacing(void) { return 9.0; }
static double HIndOffsetX(void) { return -350.0; } // 原包固化
static double HIndOffsetY(void) { return -25.0; }  // 原包固化
// 自定义顺序:com.systembox 域 indicatorsCustomOrder 数组优先,
// 缺键/非法用固化顺序。
static NSArray<NSString *> *HIndCustomOrder(void) {
    // 固化顺序写死,不读偏好
    return @[@"Mute", @"OrientationLock", @"DND", @"VPN",
             @"Flashlight", @"Bluetooth", @"Recording", @"LowPower"];
}
// 间距倍数,照原版 ir_spacingMultiplierForIndicatorType:
// 自定义顺序时按顺序累计已启用类型数(含目标本身,目标未启用
// 不计、未出现在顺序中则为启用总数);否则 1+默认序中排在
// 目标之前且已启用的类型数。
static NSInteger HIndSpacingMultiplier(NSInteger type) {
    if (YES) { // 固化自定义顺序
        NSInteger count = 0;
        NSString *target = HIndName(type);
        for (NSString *name in HIndCustomOrder()) {
            NSInteger idx = -1;
            for (NSInteger i = 0; i < HIndCount; i++)
                if ([HIndName(i) isEqualToString:name]) { idx = i; break; }
            if (idx >= 0 && HIndShow(idx)) count++;
            if ([name isEqualToString:target]) break;
        }
        return count;
    }
    NSInteger count = 1;
    for (NSInteger i = 0; i < type; i++)
        if (HIndShow(i)) count++;
    return count;
}

#pragma mark - Indicators:状态与圆点

static __weak id hIndVC;                 // SBRecordingIndicatorViewController
static __weak id hIndRinger;             // 捕获的 SBRingerControl
static UIView *hIndDots[HIndCount];
static BOOL hIndActive[HIndCount];
static BOOL hIndObserversAdded;
static BOOL hIndDNDListenerAdded;
static BOOL hIndWasOn;
static NSUInteger hIndAnimGen[HIndCount]; // 防 stop 触发 completion 链重启已隐藏圆点
static int hIndBluetoothState;           // 原版变化检测缓存,初值 0
static void HIndUpdateCenterConstants(void);

static const void *kHAnimOver = &kHAnimOver;
static const void *kHAnimNormal = &kHAnimNormal;
static const void *kHAnimRest = &kHAnimRest;
static const void *kHAnimZero = &kHAnimZero;
static const void *kHCenterX = &kHCenterX;
static const void *kHCenterY = &kHCenterY;

// VC 原生 _size/_center:按 ivar 类型编码直读,不走裸 KVC
// (KVC 对未知键/结构体 ivar 的装箱行为不可控);取不到为 0。
static double HIndNativeSize(void) {
    id vc = hIndVC;
    if (!vc) return 0;
    Ivar ivar = class_getInstanceVariable([vc class], "_size");
    if (!ivar) return 0;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type) return 0;
    const void *slot = (const char *)(__bridge void *)vc +
                       ivar_getOffset(ivar);
    if (type[0] == 'd') { double v; memcpy(&v, slot, sizeof(v)); return v; }
    if (type[0] == 'f') { float v; memcpy(&v, slot, sizeof(v)); return v; }
    if (type[0] == '{') { // CGSize{dd} 取宽
        double v; memcpy(&v, slot, sizeof(v)); return v;
    }
    return 0;
}
static CGPoint HIndNativeCenter(void) {
    id vc = hIndVC;
    if (!vc) return CGPointZero;
    Ivar ivar = class_getInstanceVariable([vc class], "_center");
    if (!ivar) return CGPointZero;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '{') return CGPointZero;
    CGPoint v;
    memcpy(&v, (const char *)(__bridge void *)vc +
           ivar_getOffset(ivar), sizeof(v));
    return v;
}

static void HIndStopAnimations(UIView *dot) {
    if (!dot) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        const void *keys[] = {kHAnimOver, kHAnimNormal, kHAnimRest,
                              kHAnimZero};
        for (int i = 0; i < 4; i++) {
            UIViewPropertyAnimator *anim =
                objc_getAssociatedObject(dot, keys[i]);
            if (anim && anim.state == UIViewAnimatingStateActive)
                [anim stopAnimation:YES];
        }
    });
}
// 动画段内改 alpha 与全部宽高约束常数(圆点自身 constraints
// 只有宽/高两条,中心约束归 superview),照原版三段/隐藏段。
static void HIndApplyDot(UIView *dot, double alpha, double constant) {
    [dot setNeedsLayout];
    dot.alpha = (CGFloat)alpha;
    for (NSLayoutConstraint *c in dot.constraints)
        c.constant = (CGFloat)constant;
    [dot layoutIfNeeded];
}
static UIViewPropertyAnimator *HIndAnimator(UIView *dot,
                                            const void *key,
                                            NSTimeInterval duration) {
    // 每次新建:复用会累积 addAnimations block 且 dot<->animator 循环泄漏
    UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc]
        initWithDuration:duration
                   curve:UIViewAnimationCurveEaseInOut
              animations:nil];
    objc_setAssociatedObject(dot, key, anim,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return anim;
}
static void HIndShowDot(NSInteger type) {
    UIView *dot = hIndDots[type];
    if (!dot) return;
    NSUInteger gen = ++hIndAnimGen[type];
    HIndStopAnimations(dot);
    double size = HIndNativeSize();
    double extra = HIndSize();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!hIndDots[type] || gen != hIndAnimGen[type]) return;
        UIViewPropertyAnimator *over =
            HIndAnimator(dot, kHAnimOver, 0.7);
        [over addAnimations:^{
            HIndApplyDot(dot, 1.0, size * 1.2 + extra);
        }];
        [over addCompletion:^(UIViewAnimatingPosition pos) {
            if (pos != UIViewAnimatingPositionEnd ||
                gen != hIndAnimGen[type]) return;
            UIViewPropertyAnimator *normal =
                objc_getAssociatedObject(dot, kHAnimNormal);
            [normal startAnimation];
        }];
        UIViewPropertyAnimator *normal =
            HIndAnimator(dot, kHAnimNormal, 0.7);
        [normal addAnimations:^{
            HIndApplyDot(dot, 1.0, size + extra);
        }];
        [normal addCompletion:^(UIViewAnimatingPosition pos) {
            if (pos != UIViewAnimatingPositionEnd ||
                gen != hIndAnimGen[type]) return;
            UIViewPropertyAnimator *rest =
                objc_getAssociatedObject(dot, kHAnimRest);
            [rest startAnimation];
        }];
        UIViewPropertyAnimator *rest =
            HIndAnimator(dot, kHAnimRest, 2.0);
        [rest addAnimations:^{
            HIndApplyDot(dot, 0.8, size * 0.8 + extra);
        }];
        [over startAnimation];
    });
}
static void HIndHideDot(NSInteger type) {
    UIView *dot = hIndDots[type];
    if (!dot) return;
    NSUInteger gen = ++hIndAnimGen[type];
    HIndStopAnimations(dot);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!hIndDots[type] || gen != hIndAnimGen[type]) return;
        UIViewPropertyAnimator *zero =
            HIndAnimator(dot, kHAnimZero, 1.0);
        [zero addAnimations:^{ HIndApplyDot(dot, 0.0, 0.0); }];
        [zero startAnimation];
    });
}
// 状态入口:缓存 active,主开关/子项关时只缓存不显示(原版
// update 以 showX 门控);圆点未建时等建好后按缓存补显。
static void HIndSetActive(NSInteger type, BOOL active) {
    if (![NSThread isMainThread]) { // FlashlightLevel 在 CoreMedia 后台队列发,后台改约束抛异常 SIGABRT(18:13 ips)
        dispatch_async(dispatch_get_main_queue(), ^{
            HIndSetActive(type, active);
        });
        return;
    }
    hIndActive[type] = active;
    if (!HIndicatorsOn() || !HIndShow(type)) return;
    if (!hIndDots[type]) return;
    HIndUpdateCenterConstants(); // 固定槽位,active 数变化不移位
    if (active) HIndShowDot(type);
    else HIndHideDot(type);
}

#pragma mark - Indicators:状态查询(照原版各 update)

static void HIndQueryFlashlight(void) {
    // 原版只有 FlashlightLevel 通知、无初始查询;宿主开关后开时
    // 手电已开则圆点不显,故补查控制器 level/flashlightLevel。
    Class cls = objc_getClass("SBUIFlashlightController");
    id controller = HMsg(cls, @selector(sharedInstance));
    BOOL on = hIndActive[HIndFlashlight];
    SEL levelSel = NSSelectorFromString(@"level");
    char rt = HReturnType(controller, levelSel);
    if (rt == 'Q' || rt == 'q' || rt == 'I' || rt == 'i') {
        NSUInteger level = ((NSUInteger (*)(id, SEL))objc_msgSend)(
            controller, levelSel);
        on = level > 0;
    } else if (controller) {
        Ivar ivar = class_getInstanceVariable([controller class],
                                             "_flashlight");
        id native = nil;
        if (ivar && ivar_getTypeEncoding(ivar)[0] == '@')
            native = object_getIvar(controller, ivar);
        SEL flashSel = NSSelectorFromString(@"flashlightLevel");
        if (HReturnType(native, flashSel) == 'f')
            on = ((float (*)(id, SEL))objc_msgSend)(native, flashSel) > 0;
    }
    HIndSetActive(HIndFlashlight, on);
}
static void HIndQueryRecording(void) {
    HIndSetActive(HIndRecording, [UIScreen mainScreen].isCaptured);
}
static void HIndQueryVPN(void) {
    Class cls = objc_getClass("SBTelephonyManager");
    id mgr = HMsg(cls, @selector(sharedTelephonyManager));
    HIndSetActive(HIndVPN, HMsgBool(mgr, @selector(isUsingVPNConnection)));
}
static void HIndQueryMute(void) {
    HIndSetActive(HIndMute,
                  HMsgBool(hIndRinger, @selector(isRingerMuted)));
}
static void HIndQueryOrientationLock(void) {
    Class cls = objc_getClass("SBOrientationLockManager");
    id mgr = HMsg(cls, @selector(sharedInstance));
    HIndSetActive(HIndOrientationLock,
                  HMsgBool(mgr, @selector(isUserLocked)));
}
static void HIndQueryBluetooth(void) {
    dlopen("/System/Library/PrivateFrameworks/"
           "BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
    Class cls = objc_getClass("BluetoothManager");
    id mgr = HMsg(cls, @selector(sharedInstance));
    NSInteger state = 0;
    if (mgr) { // _state 整数 ivar 按类型直读,不走裸 KVC
        Ivar ivar = class_getInstanceVariable([mgr class], "_state");
        const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
        if (type && strchr("qQiIlLsScCB", type[0])) {
            const void *slot = (const char *)(__bridge void *)mgr +
                               ivar_getOffset(ivar);
            if (type[0] == 'q' || type[0] == 'Q' ||
                type[0] == 'l' || type[0] == 'L') {
                NSInteger v; memcpy(&v, slot, sizeof(v)); state = v;
            } else {
                int v; memcpy(&v, slot, sizeof(v)); state = v;
            }
        }
    }
    HIndSetActive(HIndBluetooth, state == 3);
}
static void HIndQueryLowPower(void) {
    HIndSetActive(HIndLowPower,
                  [NSProcessInfo processInfo].isLowPowerModeEnabled);
}
// DND 初始查询(原版 viewDidAppear):无 error 且 isActive 才显,
// 否则不动(初始 alpha=0);此处另缓存 active 供刷新补显。
static void HIndQueryDND(void) {
    if (!HIndShow(HIndDND)) return;
    Class detailsCls = objc_getClass("DNDRequestDetails");
    Class connCls = objc_getClass("DNDRemoteServiceConnection");
    if (!detailsCls || !connCls) return;
    SEL detailsSel =
        @selector(detailsRepresentingNowWithClientIdentifier:);
    if (![detailsCls respondsToSelector:detailsSel]) return;
    id details = ((id (*)(id, SEL, id))objc_msgSend)(
        detailsCls, detailsSel,
        @"com.apple.donotdisturb.control-center.module");
    id conn = HMsg(connCls, @selector(sharedInstance));
    SEL querySel = @selector(queryStateWithRequestDetails:completionHandler:);
    if (!conn || ![conn respondsToSelector:querySel]) return;
    void (^completion)(id, NSError *) = ^(id state, NSError *error) {
        if (error) return;
        if (HMsgBool(state, @selector(isActive)))
            HIndSetActive(HIndDND, YES);
        else
            hIndActive[HIndDND] = NO;
    };
    ((void (*)(id, SEL, id, id))objc_msgSend)(conn, querySel, details,
                                              completion);
}

#pragma mark - Indicators:通知 handler

@interface MM5HIndicatorHandler : NSObject
@end
@implementation MM5HIndicatorHandler
// DND 监听协议 required 方法,缺失服务可能拒绝回调(原源码)
- (NSString *)clientIdentifier { return @"com.lacertosusrepo.indicators"; }
- (void)hFlashlight:(NSNotification *)note {
    if (!HIndShow(HIndFlashlight)) return;
    id v = note.userInfo[@"FlashlightValue"];
    float level = [v respondsToSelector:@selector(floatValue)]
        ? [v floatValue] : 0;
    HIndSetActive(HIndFlashlight, level > 0);
}
- (void)hRecording:(__unused NSNotification *)note {
    if (HIndShow(HIndRecording)) HIndQueryRecording();
}
- (void)hVPN:(__unused NSNotification *)note {
    if (HIndShow(HIndVPN)) HIndQueryVPN();
}
- (void)hMute:(__unused NSNotification *)note {
    if (HIndShow(HIndMute)) HIndQueryMute();
}
- (void)hOrientationLock:(__unused NSNotification *)note {
    if (HIndShow(HIndOrientationLock)) HIndQueryOrientationLock();
}
- (void)hBluetooth:(__unused NSNotification *)note {
    if (HIndShow(HIndBluetooth)) HIndQueryBluetooth();
}
- (void)hLowPower:(__unused NSNotification *)note {
    if (HIndShow(HIndLowPower)) HIndQueryLowPower();
}
// DNDRemoteServiceConnection 事件监听(原版加在 VC 上)。
- (void)remoteService:(__unused id)service
    didReceiveDoNotDisturbStateUpdate:(id)update {
    if (!HIndShow(HIndDND)) return;
    id state = HMsg(update, @selector(state));
    HIndSetActive(HIndDND, HMsgBool(state, @selector(isActive)));
}
@end
static MM5HIndicatorHandler *HIndHandler(void) {
    static MM5HIndicatorHandler *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ handler = [[MM5HIndicatorHandler alloc] init]; });
    return handler;
}
static void HIndAddObservers(void) {
    if (hIndObserversAdded) return;
    hIndObserversAdded = YES;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    MM5HIndicatorHandler *handler = HIndHandler();
    // 通知名/object 照原版(Mute/Orientation/Bluetooth 为自发
    // 通知,object=com.sini921.indicatorsprefs)。
    [center addObserver:handler selector:@selector(hFlashlight:)
                   name:@"FlashlightLevel" object:nil];
    [center addObserver:handler selector:@selector(hVPN:)
                   name:@"SBVPNConnectionChangedNotification" object:nil];
    [center addObserver:handler selector:@selector(hRecording:)
                   name:UIScreenCapturedDidChangeNotification object:nil];
    [center addObserver:handler selector:@selector(hMute:)
                   name:@"MuteStateChanged"
                 object:@"com.sini921.indicatorsprefs"];
    [center addObserver:handler selector:@selector(hLowPower:)
                   name:NSProcessInfoPowerStateDidChangeNotification
                 object:nil];
    [center addObserver:handler selector:@selector(hOrientationLock:)
                   name:@"OrientationLockChanged"
                 object:@"com.sini921.indicatorsprefs"];
    [center addObserver:handler selector:@selector(hBluetooth:)
                   name:@"BluetoothChanged"
                 object:@"com.sini921.indicatorsprefs"];
    if (!hIndDNDListenerAdded) {
        Class connCls = objc_getClass("DNDRemoteServiceConnection");
        id conn = HMsg(connCls, @selector(sharedInstance));
        if (conn && [conn respondsToSelector:@selector(addEventListener:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                conn, @selector(addEventListener:), handler);
            hIndDNDListenerAdded = YES;
        }
    }
}
static void HIndRemoveObservers(void) {
    if (!hIndObserversAdded) return;
    hIndObserversAdded = NO;
    // DND addEventListener 无已知移除 API,handler 保留注册,
    // 回调内以主开关/子项门控,关时不显示。
    [[NSNotificationCenter defaultCenter] removeObserver:HIndHandler()];
}

#pragma mark - Indicators:建点 / 刷新 / 拆除

// 状态栏带秒时间标签(HH:MM:SS):圆点行以分钟与秒之间的
// 冒号为中心居中(用户规格)。boundary 走缓存稳定化(见
// HIndStableBoundaryX),无缓存且找不到标签时才回退固定 x=100。
static __weak UILabel *hIndTimeLabel;
static BOOL HIndIsTimeText(NSString *text) {
    if (text.length < 7 || text.length > 9) return NO;
    NSArray<NSString *> *parts =
        [text componentsSeparatedByString:@":"];
    if (parts.count != 3) return NO;
    for (NSString *p in parts) {
        if (p.length < 1 || p.length > 2) return NO;
        for (NSUInteger i = 0; i < p.length; i++) {
            unichar c = [p characterAtIndex:i];
            if (c < '0' || c > '9') return NO;
        }
    }
    return YES;
}
static void HIndFindTimeLabelIn(UIView *view, UILabel **best,
                                CGFloat *bestWidth) {
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        if (HIndIsTimeText(label.text) && label.window) {
            CGRect r = [label convertRect:label.bounds toView:nil];
            if (r.origin.y < 60 && r.origin.x < 240 &&
                r.size.width > 50 && r.size.width > *bestWidth) {
                *best = label;
                *bestWidth = r.size.width;
            }
        }
    }
    for (UIView *sub in view.subviews)
        HIndFindTimeLabelIn(sub, best, bestWidth);
}
// 原始冒号 x:标签有效时按文本宽度算,标签失效才重搜(节流
// 2s)。找不到返回 found=NO,不回退 100——回退/误认值与真值
// 差几十 pt,每 layout 直接采纳就是圆点跳位(截图一在时间
// 上方、一跑顶部右侧)。
static CGFloat HIndRawTimeBoundaryX(UIView *hostView, BOOL *found) {
    *found = NO;
    UILabel *label = hIndTimeLabel;
    if (!label || !label.window || !HIndIsTimeText(label.text)) {
        // 找不到时节流重搜,layout 热路径不反复遍历窗口树
        static NSTimeInterval lastSearch;
        NSTimeInterval now =
            [NSDate timeIntervalSinceReferenceDate];
        if (now - lastSearch < 2.0) return 0;
        lastSearch = now;
        label = nil;
        CGFloat bestWidth = 0;
        NSMutableArray<UIWindow *> *windows =
            [NSMutableArray array];
        if (hostView.window) [windows addObject:hostView.window];
        for (UIScene *scene in
             [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]])
                continue;
            for (UIWindow *w in
                 ((UIWindowScene *)scene).windows)
                if (![windows containsObject:w])
                    [windows addObject:w];
        }
        for (UIWindow *w in windows)
            HIndFindTimeLabelIn(w, &label, &bestWidth);
        hIndTimeLabel = label;
    }
    if (!label || !label.font) return 0;
    NSString *text = label.text;
    NSRange secondColon =
        [text rangeOfString:@":" options:0
                      range:NSMakeRange(3, text.length - 3)];
    if (secondColon.location == NSNotFound) return 0;
    NSDictionary *attrs = @{NSFontAttributeName: label.font};
    CGFloat textWidth =
        [text sizeWithAttributes:attrs].width;
    NSString *prefix =
        [text substringToIndex:secondColon.location + 1];
    CGFloat prefixWidth =
        [prefix sizeWithAttributes:attrs].width;
    CGRect r = [label convertRect:label.bounds toView:nil];
    CGFloat startX = r.origin.x;
    if (label.textAlignment == NSTextAlignmentCenter)
        startX = CGRectGetMidX(r) - textWidth / 2.0;
    else if (label.textAlignment == NSTextAlignmentRight)
        startX = CGRectGetMaxX(r) - textWidth;
    *found = YES;
    return startX + prefixWidth;
}

// boundary 缓存稳定化:已采纳值守住不跳。新值与缓存差过大
// (或出合理域)不采纳,只记候选;候选同标签同值稳定 >=1s、
// 且(无缓存或标签已更换)才采纳——旧标签突然大跳多半误认/
// 过渡帧。持续拒绝 >=5s 失效标签强制重搜真标签,缓存不动。
static CGFloat hIndBoundaryCache; // 已采纳冒号 x,0=未建立
static __weak UILabel *hIndBoundaryLabel; // 建立缓存时的标签
static CGFloat hIndBoundaryCandidate;     // 待确认新值
static __weak UILabel *hIndCandidateLabel;
static NSTimeInterval hIndCandidateSince;
static NSTimeInterval hIndBoundaryRejectedSince;
static NSTimeInterval hIndBoundaryLastCompute;
static CGFloat hIndBoundaryLastRejectLog; // 探针去重
static void HIndBoundaryAccept(CGFloat x, UILabel *label,
                               const char *why) {
    CGFloat old = hIndBoundaryCache;
    hIndBoundaryCache = x;
    hIndBoundaryLabel = label;
    hIndBoundaryCandidate = 0;
    hIndCandidateLabel = nil;
    hIndCandidateSince = 0;
    hIndBoundaryRejectedSince = 0;
    if (fabs(old - x) > 0.5)
        SBXProbeLog(@"indicators", [NSString stringWithFormat:
            @"boundary accept %.1f->%.1f %s", old, x, why]);
}
static CGFloat HIndStableBoundaryX(UIView *hostView) {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    // 节流:layout 热路径 0.5s 内直接用缓存,不重算文本宽度
    if (hIndBoundaryCache > 0 &&
        now - hIndBoundaryLastCompute < 0.5)
        return hIndBoundaryCache;
    hIndBoundaryLastCompute = now;
    BOOL found = NO;
    CGFloat raw = HIndRawTimeBoundaryX(hostView, &found);
    UILabel *label = hIndTimeLabel;
    if (!found) {
        // 标签失效/重搜节流中:守缓存;无缓存才用 100 且不入缓存
        return hIndBoundaryCache > 0 ? hIndBoundaryCache : 100.0;
    }
    // 合理域:左上时间分钟后冒号不可能跑到屏右半(截图顶部
    // 右侧即误认标签/过渡帧),域外永不采纳。
    BOOL sane = raw >= 24.0 && raw <= 200.0;
    if (sane && hIndBoundaryCache > 0 &&
        fabs(raw - hIndBoundaryCache) <= 12.0) {
        // 小漂移(9->10 时等)直接跟随
        HIndBoundaryAccept(raw, label, "small-delta");
        return hIndBoundaryCache;
    }
    // 大跳变/域外/首次:先作候选待确认,不动缓存
    if (hIndBoundaryCandidate == 0 ||
        label != hIndCandidateLabel ||
        fabs(raw - hIndBoundaryCandidate) > 2.0) {
        hIndBoundaryCandidate = raw;
        hIndCandidateLabel = label;
        hIndCandidateSince = now;
        if (!hIndBoundaryRejectedSince)
            hIndBoundaryRejectedSince = now;
    }
    BOOL labelChanged = (label != hIndBoundaryLabel);
    if (sane && now - hIndCandidateSince >= 1.0 &&
        (hIndBoundaryCache == 0 || labelChanged)) {
        HIndBoundaryAccept(raw, label,
            hIndBoundaryCache == 0 ? "first-confirmed"
                                   : "new-label-confirmed");
        return hIndBoundaryCache;
    }
    if (fabs(raw - hIndBoundaryLastRejectLog) > 1.0) {
        hIndBoundaryLastRejectLog = raw;
        SBXProbeLog(@"indicators", [NSString stringWithFormat:
            @"boundary reject raw=%.1f cache=%.1f sane=%d "
             "labelChanged=%d",
            raw, hIndBoundaryCache, sane, labelChanged]);
    }
    if (now - hIndBoundaryRejectedSince >= 5.0) {
        // 持续对不上:当前标签多半误认,失效它下轮重搜;
        // 缓存不动圆点不跳。重置计时,下次失效至少 5s 后。
        SBXProbeLog(@"indicators", [NSString stringWithFormat:
            @"boundary invalidate label raw=%.1f cache=%.1f",
            raw, hIndBoundaryCache]);
        hIndTimeLabel = nil;
        hIndBoundaryCandidate = 0;
        hIndCandidateLabel = nil;
        hIndCandidateSince = 0;
        hIndBoundaryRejectedSince = now;
    }
    return hIndBoundaryCache > 0 ? hIndBoundaryCache : 100.0;
}

static void HIndUpdateCenterConstants(void) {
    id vc = hIndVC;
    UIView *view = HMsg(vc, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return;
    CGPoint center = HIndNativeCenter();
    CGRect bounds = view.bounds;
    if (!view.window) return; // 未进window不算,layout时重算
    CGFloat boundaryX = HIndStableBoundaryX(view);
    NSInteger activeCount = 0;
    for (NSInteger j = 0; j < HIndCount; j++)
        if (hIndActive[j]) activeCount++;
    // 固定槽位:间距倍数 1..8 的固定中心 4.5,整行中心恒在
    // 冒号右侧 offset 处(用户:两紫点在分钟后冒号上方偏左,
    // 再往右移一点);不再用 active 平均倍数——active 数一变
    // 整行左右移,单个圆点位置随其它开关漂移。槽位只由类型
    // 决定,offset 为整行常量,不随 active 数变化。
    const CGFloat fixedCenterMult = (HIndCount + 1) / 2.0; // 4.5
    const CGFloat rowOffsetX = 5.0; // 整行右移 5pt(用户:再往左一点点)
    static CGFloat lastLoggedBoundary;
    static NSInteger lastLoggedActive = -1;
    if (fabs(boundaryX - lastLoggedBoundary) > 0.5 ||
        activeCount != lastLoggedActive) {
        lastLoggedBoundary = boundaryX;
        lastLoggedActive = activeCount;
        SBXProbeLog(@"indicators", [NSString stringWithFormat:
            @"boundary=%.1f offset=%.1f center=%.1f active=%ld "
             "y=3.8 fixedSlots=1",
            boundaryX, rowOffsetX, boundaryX + rowOffsetX,
            (long)activeCount]);
    }
    for (NSInteger i = 0; i < HIndCount; i++) {
        UIView *dot = hIndDots[i];
        if (!dot) continue;
        NSLayoutConstraint *cx = objc_getAssociatedObject(dot, kHCenterX);
        NSLayoutConstraint *cy = objc_getAssociatedObject(dot, kHCenterY);
        // 原版公式:centerX 常数 = offsetX + (center.x - 宽/2)
        //   + spacing*倍数;centerY 常数 = offsetY - (高/2 - center.y)
        // 原生 _center 取不到(0,0)时公式把圆点推到屏外左上
        // (指示灯无效实锤):回退原版固定位置——时间上方圆点,
        // 左上时间区域居中排布,顶部安全区内。
        CGFloat fx = HIndOffsetX() +
            (center.x - bounds.size.width / 2.0) +
            HIndSpacing() * HIndSpacingMultiplier(i);
        CGFloat fy = HIndOffsetY() -
            (bounds.size.height / 2.0 - center.y);
        // 固化偏移算出屏外时回退时间上方,不让圆点消失
        (void)fx; (void)fy;
        // 屏幕坐标->window->view,不假设window原点。用户规格:
        // 圆点行在时间与秒钟之间(分钟后冒号)附近、再往右移
        // 一点(rowOffsetX),再往上一点:中心y=4.8(旧6.5压
        // 数字上沿)。每点固定槽位,行中心(倍数均值4.5处)恒
        // 在 boundary+rowOffsetX,不随 active 数移。
        CGPoint target = CGPointMake(
            boundaryX + rowOffsetX +
                HIndSpacing() *
                    (HIndSpacingMultiplier(i) - fixedCenterMult),
            3.8); // 用户:再往上一点点(4.8->3.8)
        CGPoint inWindow = [view.window convertPoint:target
                                            fromView:nil];
        CGPoint inView = [view convertPoint:inWindow
                                   fromView:view.window];
        CGFloat ncx = inView.x - bounds.size.width / 2.0;
        CGFloat ncy = inView.y - bounds.size.height / 2.0;
        if (fabs(cx.constant - ncx) > 0.25) cx.constant = ncx;
        if (fabs(cy.constant - ncy) > 0.25) cy.constant = ncy;
    }
}
static BOOL HIndEnsureDots(void) {
    if (!HIndicatorsOn()) return NO;
    id vc = hIndVC;
    UIView *view = HMsg(vc, @selector(view));
    if (![view isKindOfClass:[UIView class]]) return NO;
    HIndAddObservers();
    Class dotCls = objc_getClass("SBRecordingIndicatorView");
    if (!dotCls) dotCls = [UIView class];
    BOOL created = NO;
    for (NSInteger i = 0; i < HIndCount; i++) {
        UIView *dot = hIndDots[i];
        if (dot && dot.superview == view) {
            dot.backgroundColor = HIndDynamicColor(i);
            continue;
        }
        if (dot) [dot removeFromSuperview];
        dot = [[dotCls alloc] init];
        dot.alpha = 0;
        dot.backgroundColor = HIndDynamicColor(i);
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        [view addSubview:dot];
        NSLayoutConstraint *cx = [dot.centerXAnchor
            constraintEqualToAnchor:view.centerXAnchor constant:0];
        NSLayoutConstraint *cy = [dot.centerYAnchor
            constraintEqualToAnchor:view.centerYAnchor constant:0];
        [NSLayoutConstraint activateConstraints:@[
            cx, cy,
            [dot.widthAnchor constraintEqualToConstant:0],
            [dot.heightAnchor constraintEqualToConstant:0]]];
        objc_setAssociatedObject(dot, kHCenterX, cx,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(dot, kHCenterY, cy,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        hIndDots[i] = dot;
        created = YES;
    }
    HIndUpdateCenterConstants();
    if (created) {
        // 建点后按当前状态补显(手电筒无查询 API,用缓存;
        // DND 由 viewDidAppear/开启刷新查询)。
        HIndQueryFlashlight();
        HIndQueryRecording();
        HIndQueryVPN();
        HIndQueryMute();
        HIndQueryOrientationLock();
        HIndQueryBluetooth();
        HIndQueryLowPower();
        if (hIndActive[HIndDND]) HIndSetActive(HIndDND, YES);
    }
    return created;
}
static void HIndTeardown(void) {
    HIndRemoveObservers();
    for (NSInteger i = 0; i < HIndCount; i++) {
        hIndAnimGen[i]++;
        UIView *dot = hIndDots[i];
        if (!dot) continue;
        HIndStopAnimations(dot);
        [dot removeFromSuperview];
        hIndDots[i] = nil;
    }
}
// 偏好变更刷新:中心常数/颜色即时更新;子项关的圆点立即隐藏,
// 子项开且当前 active 的补显。
static void HIndRefresh(void) {
    if (!HIndicatorsOn()) {
        if (hIndWasOn) HIndTeardown();
        hIndWasOn = NO;
        return;
    }
    BOOL turnedOn = !hIndWasOn;
    hIndWasOn = YES;
    if (!hIndVC) {
        // VC 在 hook 安装前已创建、calculateInitial 已跑过时,
        // 遍历窗口 VC 树捕获现有实例,不等下次出现。
        Class vcCls = objc_getClass(
            "SBRecordingIndicatorViewController");
        if (vcCls) {
            NSMutableArray *stack = [NSMutableArray array];
            for (UIScene *scene in [UIApplication
                    sharedApplication].connectedScenes) {
                if (![scene isKindOfClass:[UIWindowScene class]])
                    continue;
                for (UIWindow *win in
                        ((UIWindowScene *)scene).windows)
                    if (win.rootViewController)
                        [stack addObject:win.rootViewController];
            }
            while (stack.count && !hIndVC) {
                UIViewController *vc = stack.lastObject;
                [stack removeLastObject];
                if ([vc isKindOfClass:vcCls]) { hIndVC = vc; break; }
                [stack addObjectsFromArray:vc.childViewControllers];
                if (vc.presentedViewController)
                    [stack addObject:vc.presentedViewController];
            }
        }
    }
    if (!hIndVC) return; // VC 未出现,等 calculateInitial/viewDidAppear
    BOOL created = HIndEnsureDots();
    for (NSInteger i = 0; i < HIndCount; i++) {
        UIView *dot = hIndDots[i];
        if (!dot) continue;
        dot.backgroundColor = HIndDynamicColor(i);
        if (!HIndShow(i)) {
            if (dot.alpha > 0) HIndHideDot(i);
        } else if (hIndActive[i] && dot.alpha == 0) {
            HIndShowDot(i);
        }
    }
    if (turnedOn && !created) {
        HIndQueryFlashlight();
        HIndQueryRecording();
        HIndQueryVPN();
        HIndQueryMute();
        HIndQueryOrientationLock();
        HIndQueryBluetooth();
        HIndQueryLowPower();
        HIndQueryDND();
    } else if (turnedOn) {
        HIndQueryDND();
    }
}

#pragma mark - Indicators:hook

static IMP hOrigCalculateInitial;
static void HCalculateInitial(id self, SEL _cmd) {
    if (hOrigCalculateInitial)
        ((void (*)(id, SEL))hOrigCalculateInitial)(self, _cmd);
    hIndVC = self;
    if (HIndicatorsOn()) {
        hIndWasOn = YES;
        HIndEnsureDots();
    } else if (hIndWasOn) {
        hIndWasOn = NO;
        HIndTeardown();
    }
}
static IMP hOrigViewDidLoad;
static void HViewDidLoad(id self, SEL _cmd) {
    if (hOrigViewDidLoad)
        ((void (*)(id, SEL))hOrigViewDidLoad)(self, _cmd);
    hIndVC = self;
    if (HIndicatorsOn()) { hIndWasOn = YES; HIndEnsureDots(); }
}
static IMP hOrigViewWillAppear;
static void HViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (hOrigViewWillAppear)
        ((void (*)(id, SEL, BOOL))hOrigViewWillAppear)(self, _cmd, animated);
    hIndVC = self;
    if (HIndicatorsOn()) { hIndWasOn = YES; HIndEnsureDots(); }
}
static IMP hOrigViewDidAppear;
static void HViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (hOrigViewDidAppear)
        ((void (*)(id, SEL, BOOL))hOrigViewDidAppear)(self, _cmd, animated);
    hIndVC = self;
    if (!HIndicatorsOn()) return;
    hIndWasOn = YES;
    HIndEnsureDots();
    HIndQueryDND(); // 原版 viewDidAppear 只查 DND 初始态
}
static IMP hOrigViewDidLayout;
static void HViewDidLayout(id self, SEL _cmd) {
    if (hOrigViewDidLayout)
        ((void (*)(id, SEL))hOrigViewDidLayout)(self, _cmd);
    if (self == hIndVC && HIndicatorsOn())
        HIndUpdateCenterConstants(); // frame/window定版后自愈
}
static void HPostIndicatorNotification(NSString *name) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:name
                      object:@"com.sini921.indicatorsprefs"];
}
static IMP hOrigRingerInitHUD, hOrigRingerInitBanner;
static id HRingerInitHUD(id self, SEL _cmd, id hud, id sound) {
    id result = hOrigRingerInitHUD
        ? ((id (*)(id, SEL, id, id))hOrigRingerInitHUD)(self, _cmd, hud, sound)
        : self;
    hIndRinger = result ?: self;
    return result;
}
static id HRingerInitBanner(id self, SEL _cmd, id banner, id sound) {
    id result = hOrigRingerInitBanner
        ? ((id (*)(id, SEL, id, id))hOrigRingerInitBanner)(self, _cmd,
                                                           banner, sound)
        : self;
    hIndRinger = result ?: self;
    return result;
}
static IMP hOrigSetRingerMuted, hOrigSetRingerMutedFull;
static void HSetRingerMuted(id self, SEL _cmd, BOOL muted) {
    hIndRinger = self;
    if (hOrigSetRingerMuted)
        ((void (*)(id, SEL, BOOL))hOrigSetRingerMuted)(self, _cmd, muted);
    if (HIndicatorsOn() && HIndShow(HIndMute))
        HPostIndicatorNotification(@"MuteStateChanged");
}
static void HSetRingerMutedFull(id self, SEL _cmd, BOOL muted,
                                BOOL feedback, NSInteger reason,
                                NSInteger clientType) {
    hIndRinger = self;
    if (hOrigSetRingerMutedFull)
        ((void (*)(id, SEL, BOOL, BOOL, NSInteger, NSInteger))
             hOrigSetRingerMutedFull)(self, _cmd, muted, feedback,
                                      reason, clientType);
    if (HIndicatorsOn() && HIndShow(HIndMute))
        HPostIndicatorNotification(@"MuteStateChanged");
}
static IMP hOrigOrientationLock, hOrigOrientationUnlock;
static void HOrientationLock(id self, SEL _cmd) {
    if (hOrigOrientationLock)
        ((void (*)(id, SEL))hOrigOrientationLock)(self, _cmd);
    if (HIndicatorsOn() && HIndShow(HIndOrientationLock))
        HPostIndicatorNotification(@"OrientationLockChanged");
}
static void HOrientationUnlock(id self, SEL _cmd) {
    if (hOrigOrientationUnlock)
        ((void (*)(id, SEL))hOrigOrientationUnlock)(self, _cmd);
    if (HIndicatorsOn() && HIndShow(HIndOrientationLock))
        HPostIndicatorNotification(@"OrientationLockChanged");
}
static IMP hOrigBluetoothState;
static int HBluetoothState(id self, SEL _cmd) {
    int state = hOrigBluetoothState
        ? ((int (*)(id, SEL))hOrigBluetoothState)(self, _cmd) : 0;
    if (state != hIndBluetoothState) {
        hIndBluetoothState = state;
        if (HIndicatorsOn() && HIndShow(HIndBluetooth))
            HPostIndicatorNotification(@"BluetoothChanged");
    }
    return state;
}
static IMP hOrigAppDidFinishLaunching;
static void HAppDidFinishLaunching(id self, SEL _cmd, id application) {
    if (hOrigAppDidFinishLaunching)
        ((void (*)(id, SEL, id))hOrigAppDidFinishLaunching)(self, _cmd,
                                                            application);
    if (!HIndicatorsOn()) return;
    // 原版两个独立 SpringBoard hook:静音/方向锁初始态才发通知。
    if (HIndShow(HIndMute) &&
        HMsgBool(hIndRinger, @selector(isRingerMuted)))
        HPostIndicatorNotification(@"MuteStateChanged");
    if (HIndShow(HIndOrientationLock)) {
        Class cls = objc_getClass("SBOrientationLockManager");
        id mgr = HMsg(cls, @selector(sharedInstance));
        if (HMsgBool(mgr, @selector(isUserLocked)))
            HPostIndicatorNotification(@"OrientationLockChanged");
    }
}
static int hIndRetries;
static void HInstallIndicators(void) {
    BOOL missing = NO;
    Class vcCls = objc_getClass("SBRecordingIndicatorViewController");
    if (vcCls) {
        MMSwizzle(vcCls,
                  NSSelectorFromString(
                      @"calculateInitialIndicatorPositionAndSize"),
                  (IMP)HCalculateInitial, &hOrigCalculateInitial);
        MMSwizzle(vcCls, @selector(viewDidAppear:),
                  (IMP)HViewDidAppear, &hOrigViewDidAppear);
        // VC 可能在 hook 前已创建、calculateInitial 已跑过:
        // viewDidLoad/viewWillAppear 多点捕获,防 hIndVC 恒 nil。
        MMSwizzle(vcCls, @selector(viewDidLoad),
                  (IMP)HViewDidLoad, &hOrigViewDidLoad);
        MMSwizzle(vcCls, @selector(viewWillAppear:),
                  (IMP)HViewWillAppear, &hOrigViewWillAppear);
        MMSwizzle(vcCls, @selector(viewDidLayoutSubviews),
                  (IMP)HViewDidLayout, &hOrigViewDidLayout);
    } else missing = YES;
    Class ringerCls = objc_getClass("SBRingerControl");
    if (ringerCls) {
        MMSwizzle(ringerCls,
                  NSSelectorFromString(@"initWithHUDController:soundController:"),
                  (IMP)HRingerInitHUD, &hOrigRingerInitHUD);
        MMSwizzle(ringerCls,
                  NSSelectorFromString(@"initWithBannerManager:soundController:"),
                  (IMP)HRingerInitBanner, &hOrigRingerInitBanner);
        MMSwizzle(ringerCls, @selector(setRingerMuted:),
                  (IMP)HSetRingerMuted, &hOrigSetRingerMuted);
        MMSwizzle(ringerCls,
                  NSSelectorFromString(
                      @"setRingerMuted:withFeedback:reason:clientType:"),
                  (IMP)HSetRingerMutedFull, &hOrigSetRingerMutedFull);
    } else missing = YES;
    Class orientationCls = objc_getClass("SBOrientationLockManager");
    if (orientationCls) {
        MMSwizzle(orientationCls, @selector(lock),
                  (IMP)HOrientationLock, &hOrigOrientationLock);
        MMSwizzle(orientationCls, @selector(unlock),
                  (IMP)HOrientationUnlock, &hOrigOrientationUnlock);
    } else missing = YES;
    // 原版仅 showBluetooth 时 dlopen 并 hook;此处开启时才加载,
    // 关时不碰私有框架,开启后 install 会补装。
    if (HIndicatorsOn() && HIndShow(HIndBluetooth)) {
        dlopen("/System/Library/PrivateFrameworks/"
               "BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
        Class btCls = objc_getClass("BluetoothManager");
        if (btCls)
            MMSwizzle(btCls, NSSelectorFromString(@"bluetoothState"),
                      (IMP)HBluetoothState, &hOrigBluetoothState);
        else missing = YES;
    }
    Class sbCls = objc_getClass("SpringBoard");
    if (sbCls)
        MMSwizzle(sbCls, @selector(applicationDidFinishLaunching:),
                  (IMP)HAppDidFinishLaunching,
                  &hOrigAppDidFinishLaunching);
    else missing = YES;
    if ((missing || (HIndicatorsOn() && !hIndVC)) && hIndRetries < 60) {
        hIndRetries++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     2 * NSEC_PER_SEC),
                       dispatch_get_main_queue(),
                       ^{ HInstallIndicators(); });
    }
    dispatch_async(dispatch_get_main_queue(), ^{ HIndRefresh(); });
}

#pragma mark - CowbellX:自绘电池视图

// 原 CBCustomBatteryView 的等价实现(几何/颜色常量照逆向)。
@interface MM5HCowbellView : UIView
@property (nonatomic, strong) UIView *fillView;
@property (nonatomic, strong) UILabel *percentLabel;
@property (nonatomic, assign) int lastPercent;
@property (nonatomic, assign) BOOL lastLowPowerState;
- (void)updateBatteryData;
@end
@implementation MM5HCowbellView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _lastPercent = -1;
        _lastLowPowerState = NO;
        _fillView = [[UIView alloc] init];
        _fillView.clipsToBounds = YES;
        [self addSubview:_fillView];
        _percentLabel = [[UILabel alloc] init];
        _percentLabel.textAlignment = NSTextAlignmentCenter;
        [self addSubview:_percentLabel];
        // 不在 init 同步开电池监控(同步通知+UIKit 未就绪断言风险,
        // CI #204 同类);didMoveToWindow 时再开。
    }
    return self;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (self.window) {
        [center removeObserver:self]; // 防反复进出 window 重复注册
        if (![UIDevice currentDevice].isBatteryMonitoringEnabled)
            [UIDevice currentDevice].batteryMonitoringEnabled = YES;
        [center addObserver:self selector:@selector(updateBatteryData)
                       name:UIDeviceBatteryLevelDidChangeNotification
                     object:nil];
        [center addObserver:self selector:@selector(updateBatteryData)
                       name:NSProcessInfoPowerStateDidChangeNotification
                     object:nil];
        [self updateBatteryData];
    } else {
        [center removeObserver:self];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
// 原版 updateBatteryData:有 window 才 dispatch 主队列比对
// 百分比/低电量态,变化才 setNeedsLayout+setNeedsDisplay。
- (void)updateBatteryData {
    if (!self.window) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.window) return;
        if (![UIDevice currentDevice].isBatteryMonitoringEnabled)
            [UIDevice currentDevice].batteryMonitoringEnabled = YES;
        float level = [UIDevice currentDevice].batteryLevel;
        int percent = level < 0 ? 100 : (int)roundf(level * 100.0f);
        BOOL lowPower =
            [NSProcessInfo processInfo].isLowPowerModeEnabled;
        if (percent == self.lastPercent &&
            lowPower == self.lastLowPowerState)
            return;
        [self setNeedsLayout];
        [self setNeedsDisplay];
    });
}
// 原版 calculateGeometryWithBounds:iconScale:iconRect:
// scale=min(高/72,宽/32),图标 32x14*scale 居中且 y 再减 scale。
- (void)calculateGeometryWithBounds:(CGRect)bounds
                          iconScale:(double *)iconScale
                           iconRect:(CGRect *)iconRect {
    double scale = MIN(bounds.size.height / 72.0,
                       bounds.size.width / 32.0);
    if (iconScale) *iconScale = scale;
    if (iconRect) {
        double w = 32.0 * scale;
        double h = 14.0 * scale;
        *iconRect = CGRectMake((bounds.size.width - w) / 2.0,
                               (bounds.size.height - h) / 2.0 - scale,
                               w, h);
    }
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    if (self.window &&
        ![UIDevice currentDevice].isBatteryMonitoringEnabled)
        [UIDevice currentDevice].batteryMonitoringEnabled = YES;
    float level = [UIDevice currentDevice].batteryLevel;
    if (level < 0) level = 1.0f;
    int percent = (int)roundf(level * 100.0f);
    BOOL lowPower = [NSProcessInfo processInfo].isLowPowerModeEnabled;
    self.lastPercent = percent;
    self.lastLowPowerState = lowPower;
    self.percentLabel.text =
        [NSString stringWithFormat:@"%d%%", percent];
    UIColor *fillColor, *textColor;
    if (lowPower) {
        fillColor = [UIColor colorWithRed:1.0 green:0.8 blue:0.0 alpha:1.0];
        textColor = [UIColor blackColor];
    } else {
        fillColor = [UIColor whiteColor];
        textColor = [UIColor whiteColor];
    }
    self.percentLabel.textColor = textColor;
    self.fillView.backgroundColor = fillColor;
    double scale = 0;
    CGRect icon = CGRectZero;
    [self calculateGeometryWithBounds:bounds
                            iconScale:&scale
                             iconRect:&icon];
    double inset = 2.1 * scale;
    double fillWidth = (icon.size.width - 3.3 * scale - 2.0 * inset) *
                       (double)level;
    fillWidth = MAX(fillWidth, 2.0 * scale);
    self.fillView.frame = CGRectMake(icon.origin.x + inset,
                                     icon.origin.y + inset,
                                     fillWidth,
                                     icon.size.height - 2.0 * inset);
    self.fillView.layer.cornerRadius = 2.0 * scale;
    self.percentLabel.font =
        [UIFont systemFontOfSize:9.5 * scale weight:UIFontWeightRegular];
    self.percentLabel.frame =
        CGRectMake(0, icon.origin.y + icon.size.height + 5.5 * scale,
                   bounds.size.width, 11.0 * scale);
}
- (void)drawRect:(CGRect)rect {
    [super drawRect:rect];
    CGRect bounds = self.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    double scale = 0;
    CGRect icon = CGRectZero;
    [self calculateGeometryWithBounds:bounds
                            iconScale:&scale
                             iconRect:&icon];
    BOOL lowPower = [NSProcessInfo processInfo].isLowPowerModeEnabled;
    UIColor *color = lowPower ? [UIColor blackColor]
                              : [UIColor whiteColor];
    double bodyWidth = icon.size.width - 3.3 * scale;
    UIBezierPath *body = [UIBezierPath
        bezierPathWithRoundedRect:CGRectMake(icon.origin.x, icon.origin.y,
                                             bodyWidth, icon.size.height)
                     cornerRadius:4.2 * scale];
    body.lineWidth = 1.4 * scale;
    [color setStroke];
    [body stroke];
    double capWidth = 1.8 * scale;
    double capHeight = 4.8 * scale;
    CGRect capRect = CGRectMake(
        icon.origin.x + bodyWidth + 1.5 * scale,
        icon.origin.y + (icon.size.height - capHeight) / 2.0,
        capWidth, capHeight);
    UIBezierPath *cap = [UIBezierPath
        bezierPathWithRoundedRect:capRect
                byRoundingCorners:(UIRectCornerTopRight |
                                   UIRectCornerBottomRight)
                      cornerRadii:CGSizeMake(1.2 * scale, 1.2 * scale)];
    [color setFill];
    [cap fill];
}
@end

#pragma mark - CowbellX:hook 与恢复

static const void *kHCowTarget = &kHCowTarget;
static const void *kHCowHidden = &kHCowHidden;
static const void *kHCowBackground = &kHCowBackground;
static const void *kHCowApplied = &kHCowApplied;
static NSHashTable<UIView *> *hCowViews; // 见过的 package view(弱)

// 判定照原版:packageName 含 LowPower/Battery 直接命中;否则
// responder 链类名含 Brightness/Display 否、含 LowPower 是。
static BOOL HCowIsTarget(UIView *view) {
    // 原源码每次 layout 重判,不缓存(view 复用/packageName 变化防误判)
    NSString *packageName = @"";
    if ([view respondsToSelector:@selector(packageName)]) {
        id name = HMsg(view, @selector(packageName));
        if ([name isKindOfClass:[NSString class]]) packageName = name;
    }
    BOOL target;
    if ([packageName containsString:@"LowPower"] ||
        [packageName containsString:@"Battery"]) {
        target = YES;
    } else {
        target = NO;
        UIResponder *responder = view;
        while (responder) {
            NSString *className = NSStringFromClass([responder class]);
            if ([className containsString:@"Brightness"] ||
                [className containsString:@"Display"]) {
                target = NO;
                break;
            }
            if ([className containsString:@"LowPower"]) {
                target = YES;
                break;
            }
            responder = responder.nextResponder;
        }
    }
    return target;
}
static MM5HCowbellView *HCowCustomView(UIView *view) {
    for (UIView *sub in view.subviews)
        if ([sub isKindOfClass:[MM5HCowbellView class]])
            return (MM5HCowbellView *)sub;
    return nil;
}
static void HCowRestore(UIView *view) {
    if (!objc_getAssociatedObject(view, kHCowApplied)) return;
    [HCowCustomView(view) removeFromSuperview];
    NSArray<UIView *> *hidden =
        objc_getAssociatedObject(view, kHCowHidden);
    for (UIView *sub in hidden)
        if (sub.superview == view) sub.hidden = NO;
    id background = objc_getAssociatedObject(view, kHCowBackground);
    view.backgroundColor =
        [background isKindOfClass:[UIColor class]] ? background : nil;
    objc_setAssociatedObject(view, kHCowHidden, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, kHCowBackground, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, kHCowApplied, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void HCowApply(UIView *view) {
    if (!objc_getAssociatedObject(view, kHCowApplied)) {
        objc_setAssociatedObject(
            view, kHCowBackground,
            view.backgroundColor ?: [NSNull null],
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kHCowApplied, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableArray<UIView *> *hidden =
        [objc_getAssociatedObject(view, kHCowHidden) mutableCopy]
            ?: [NSMutableArray array];
    for (UIView *sub in view.subviews) {
        if (sub.tag == 9999 ||
            [sub isKindOfClass:[MM5HCowbellView class]])
            continue;
        if (!sub.hidden && ![hidden containsObject:sub])
            [hidden addObject:sub];
        sub.hidden = YES;
    }
    objc_setAssociatedObject(view, kHCowHidden, [hidden copy],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.backgroundColor = [UIColor clearColor];
    MM5HCowbellView *custom = HCowCustomView(view);
    if (!custom) {
        custom = [[MM5HCowbellView alloc] initWithFrame:view.bounds];
        custom.tag = 9999;
        [view addSubview:custom];
    }
    custom.frame = view.bounds;
    custom.hidden = NO;
    custom.alpha = 1.0;
}
static IMP hOrigPackageLayout;
static void HPackageLayout(UIView *self, SEL _cmd) {
    if (hOrigPackageLayout)
        ((void (*)(id, SEL))hOrigPackageLayout)(self, _cmd);
    if (!hCowViews)
        hCowViews = [NSHashTable weakObjectsHashTable];
    [hCowViews addObject:self];
    if (!HCowbellOn()) {
        HCowRestore(self);
        return;
    }
    if (HCowIsTarget(self)) HCowApply(self);
    else HCowRestore(self); // 复用为非目标时恢复子视图
}
static int hCowRetries;
static void HInstallCowbell(void) {
    Class cls = objc_getClass("CCUICAPackageView");
    if (cls) {
        MMSwizzle(cls, @selector(layoutSubviews),
                  (IMP)HPackageLayout, &hOrigPackageLayout);
    } else if (hCowRetries < 10) {
        hCowRetries++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     2 * NSEC_PER_SEC),
                       dispatch_get_main_queue(),
                       ^{ HInstallCowbell(); });
    }
    // 开关/偏好变更时刷新已见视图:关时立即恢复,开时重排。
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIView *view in [hCowViews allObjects]) {
            if (!HCowbellOn()) HCowRestore(view);
            else if (HCowIsTarget(view)) {
                HCowApply(view);
                [view setNeedsLayout];
            }
        }
    });
}

#pragma mark - 入口(幂等,无 ctor)

void MMInstallBatch5H(void) {
    MMGateInit();
    if (!HIsSpringBoard()) return;
    HInstallIndicators();
    HInstallCowbell();
}
