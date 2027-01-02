// Batch5F 并入实现:PopOutButtons / StoreID / ZoneLongPress / KBRC。
// 接口:#import "MergedMore.h",导出 void MMInstallBatch5F(void),
// 幂等、无 ctor —— 须由宿主在 ctor/prefschanged/延迟重试时调用
// (同 Batch1-5E 模式);私有类一律 objc_getClass/NSClassFromString
// 动态查找,禁止直接引用私有类符号;非 UIKit 框架不硬链(StoreKit
// 仅 dlopen + objc_getClass)。签名按真实类型声明(标量/结构体禁止
// 写 id;个别返回类型未实锤处用 void* 原样透传,不 retain)。
//
// 开关全部默认关(MMOnDefaultOff,缺键=关),关时各 hook 只走原 IMP
// 并恢复已改的窗口/图层/背景/遮罩(Zone 的 Enabled/VideoModeEnabled
// 是外部 Zone 引擎状态,关开关不回滚该状态,同原版卸载语义):
//   popOutButtonsEnabled   (SpringBoard)
//   storeIDEnabled         (com.apple.AppStore)
//   zoneLongPressEnabled   (SpringBoard,依赖外部 ZoneCCModule)
//   kbrcEnabled            (UIKit 全进程,同原版 filter)
// 子项数值键(MMNumber,缺键=0,括号内为 0 时的本文件默认):
//   PopOut: popOutVolUpYOffset/popOutVolUpSizeOffset/
//     popOutVolUpCurvedness/popOutVolDownYOffset/
//     popOutVolDownSizeOffset/popOutVolDownCurvedness/
//     popOutLockYOffset/popOutLockSizeOffset/popOutLockCurvedness
//     (均 0)、popOutBorderWidth(0)、popOutHapticsStyle
//     (0=关,1=Soft/2=Light/3=Medium/4=Heavy/5=Rigid)、
//     popOutVolUpY/popOutVolDownY/popOutLockY(0=按机型表自动);
//     布尔子项 popOutHapticsOnRelease(MMOnDefaultOff)。
//   StoreID: storeIDRowHeight(0→34)、storeIDRetrySeconds(0→60)、
//     storeIDLookupTimeoutSeconds(0→10)。
//   Zone: zoneLongPressDuration(0→0.3)、zoneLongPressGlyphSize
//     (0→26)。
//   KBRC: kbrcKeyRadius(0→10)、kbrcPanelRadius(0→26)、
//     kbrcBlurStyle(0→6 systemThinMaterial;非 0 直接作
//     UIBlurEffectStyle 原始值,故无法用本键选 style 0)。
// 注意 MMNumber 缺键与显式 0 不可区分,上述「0→默认」即因此;
// 偏移类键默认本就是 0,不受影响。
//
// 宿主接入前提(本文件不改其它文件,见交付报告):
//  1. 构建文件列表加入 MergedBatch5F.m;MergedMore 的
//     MMCallOptionalInstalls / ctor 需调用 MMInstallBatch5F()。
//  2. SystemBox.plist Filter 已含 springboard/UIKit/AppStore,
//     无需改;Zone 另需外部 Zone 插件的 ZoneCCModule 与
//     com.iosdump.zoneprefs 引擎,本文件只移植长按补丁本身。
//  3. 设置页需提供上述开关与子项键,默认关/缺省即原版默认。
#import <Foundation/Foundation.h>
#import "SBXProbe.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import <sys/utsname.h>
#include <unistd.h>
#include <stdlib.h>
#import "MergedMore.h"

void MMInstallBatch5F(void);

#pragma mark - 开关 / 数值键

static NSString *const kFPopOut = @"popOutButtonsEnabled";
static NSString *const kFStoreID = @"storeIDEnabled";
static NSString *const kFZone = @"zoneLongPressEnabled";
static NSString *const kFKbrc = @"kbrcEnabled";

static BOOL FOn(NSString *key) { return MMOnDefaultOff(key); }
// 数值键:缺键/显式 0 时用 def(见文件头说明)。
static double FNum(NSString *key, double def) {
    double v = MMNumber(key);
    return v == 0 ? def : v;
}
static BOOL FIsSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL FIsAppStore(void) {
    return [MMBundleID() isEqualToString:@"com.apple.AppStore"];
}

#pragma mark - 通用工具

// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char FReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL FReturnsObject(id obj, SEL sel) {
    return FReturnType(obj, sel) == '@';
}
static BOOL FReturnsBool(id obj, SEL sel) {
    char t = FReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id FMsg(id obj, SEL sel) {
    return FReturnsObject(obj, sel)
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL FMsgBool(id obj, SEL sel) {
    return FReturnsBool(obj, sel)
        ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}
static NSInteger FMsgInt(id obj, SEL sel) {
    char t = FReturnType(obj, sel);
    if (!t || !strchr("qQiIlLsScCB", t)) return 0;
    if (t == 'i' || t == 'I' || t == 's' || t == 'S' ||
        t == 'c' || t == 'C' || t == 'B')
        return ((int (*)(id, SEL))objc_msgSend)(obj, sel);
    return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
}
static double FMsgDouble(id obj, SEL sel) {
    char t = FReturnType(obj, sel);
    if (t == 'f')
        return (double)((float (*)(id, SEL))objc_msgSend)(obj, sel);
    return t == 'd'
        ? ((double (*)(id, SEL))objc_msgSend)(obj, sel) : 0;
}
// 对象型 ivar(类型编码以 @ 开头才读,防标量/结构体误读)。
static id FIvarObject(id obj, const char *name) {
    if (!obj || !name) return nil;
    Class cls = object_getClass(obj);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') return nil;
    // 偏移越界/标量小整数误读不交 ARC retain(CI #205 同类)。
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 ||
        (size_t)offset + sizeof(void *) > class_getInstanceSize(cls))
        return nil;
    void *raw = *(void **)((char *)(__bridge void *)obj + offset);
    __unsafe_unretained id value = (__bridge id)raw;
    if (!value || (uintptr_t)(__bridge const void *)value < 0x10000)
        return nil;
    return value;
}
static BOOL FClassNameContains(id obj, NSString *needleLower) {
    if (!obj) return NO;
    return [NSStringFromClass([obj class]).lowercaseString
        containsString:needleLower];
}
static void FCollectSubviews(UIView *view, NSMutableArray *out) {
    for (UIView *sub in view.subviews) {
        [out addObject:sub];
        FCollectSubviews(sub, out);
    }
}
// 动态子类:已存在同名类直接复用(幂等),否则 allocate+register。
static Class FDynamicSubclass(const char *name, Class superclass) {
    Class existing = objc_getClass(name);
    if (existing) return existing;
    if (!superclass) return Nil;
    Class cls = objc_allocateClassPair(superclass, name, 0);
    if (!cls) return objc_getClass(name);
    objc_registerClassPair(cls);
    return cls;
}
static void FCallSuperVoid(id self, SEL sel) {
    Class superclass = objc_getClass("SBSecureWindow") ?: [UIWindow class]; // 固定类,防动态子类 super 递归
    if (!superclass) return;
    struct objc_super sup = { self, superclass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
}
// 方法 type encoding 解析:跳过限定符/偏移,逐个取类型 token
// (结构体/联合体整段取,@"Class" 归一为 @)。首个为返回类型,
// 其后依次 self/_cmd/显式参数;解析失败返回 nil。
static NSArray<NSString *> *FEncodingTokens(const char *enc) {
    if (!enc) return nil;
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    const char *p = enc;
    while (*p) {
        while (*p == 'r' || *p == 'n' || *p == 'N' || *p == 'o' ||
               *p == 'O' || *p == 'R' || *p == 'V' || *p == 'A')
            p++;
        if (!*p) break;
        const char *start = p;
        if (*p == '{' || *p == '(') {
            char open = *p, close = (*p == '{') ? '}' : ')';
            int depth = 0;
            while (*p) {
                if (*p == open) depth++;
                else if (*p == close && --depth == 0) { p++; break; }
                p++;
            }
            if (depth != 0) return nil;
        } else if (*p == '@' && p[1] == '"') {
            p += 2;
            while (*p && *p != '"') p++;
            if (*p == '"') p++;
            [tokens addObject:@"@"];
            while (*p >= '0' && *p <= '9') p++;
            continue;
        } else if (*p == '@' && p[1] == '?') {
            p += 2;
        } else if (*p == '^') {
            p++;
            if (*p == '{' || *p == '(') {
                char open = *p, close = (*p == '{') ? '}' : ')';
                int depth = 0;
                while (*p) {
                    if (*p == open) depth++;
                    else if (*p == close && --depth == 0) { p++; break; }
                    p++;
                }
                if (depth != 0) return nil;
            } else if (*p) {
                p++;
            }
        } else {
            p++;
        }
        [tokens addObject:[[NSString alloc]
            initWithBytes:start length:(NSUInteger)(p - start)
                 encoding:NSUTF8StringEncoding]];
        while (*p >= '0' && *p <= '9') p++;
    }
    return tokens.count >= 3 ? tokens : nil;
}
// 完整签名校验:expected[0]=返回类型,其后为显式参数类型
// (self/_cmd 由本函数补 @/:);BOOL 接受 B/c 两种编码。
// 不是只看首字符/含某字符:参数个数与逐个类型都必须对上。
static BOOL FSignatureMatches(Class cls, SEL sel,
                              NSArray<NSString *> *expected) {
    if (!cls || !sel || !expected.count) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    NSArray<NSString *> *tokens =
        FEncodingTokens(method_getTypeEncoding(m));
    if (tokens.count != expected.count + 2) return NO;
    if (![tokens[1] isEqualToString:@"@"] ||
        ![tokens[2] isEqualToString:@":"])
        return NO;
    for (NSUInteger i = 0; i < expected.count; i++) {
        NSString *want = expected[i];
        NSString *got = tokens[i == 0 ? 0 : i + 2];
        if ([want isEqualToString:@"B"] &&
            ([got isEqualToString:@"B"] || [got isEqualToString:@"c"]))
            continue;
        if ([want isEqualToString:@"@"] && [got hasPrefix:@"@"])
            continue;
        if (![got isEqualToString:want]) return NO;
    }
    return YES;
}

#pragma mark - PopOutButtons
// 原版机制:SBSecureWindow 子类 POBWindow(shouldAutorotate=NO、
// setAutorotates: 拦截)+ SBFTouchPassThroughViewController 子类
// 根 VC(_canShowWhileLocked=YES),windowLevel=alert+1、不吃触摸、
// makeKeyAndVisible(只建窗时一次,关开关恢复原 key window,
// layer disableUpdateMask=(1<<1)|(1<<4) 隐藏于截图/录屏);
// 三块 CAShapeLayer(音量+/音量- 在左、电源在右,宽 5、
// 高 85+sizeOffset、x 左 -2/右 W-3)按机型表 Y origin(顶边)
// 定位:frame.y = 表值 + YOffset,不是中心;
// SBLockHardwareButton buttonDown: 驱动电源块,SpringBoard
// _handlePhysicalButtonEvent: 以 press type/force 驱动音量块并在
// HUD 可见时把 SBHUDWindow 横移;显示 path 动画 0.1s、隐藏 0.2s,
// 松开后 1.5s 定时隐藏;按下震动、松开震动可选。颜色/边框原版走
// libgcuniversal 颜色键(填充默认 000000、边框默认 5C5C5CFF、
// 边宽默认 0),本移植固定同色,不引 libgcuniversal。

static UIWindow *gPopWindow = nil;
static CAShapeLayer *gPopLayers[3] = { nil, nil, nil }; // 0上 1下 2电源
static BOOL gPopShowing[3] = { NO, NO, NO };
static NSUInteger gPopHideGen[3] = { 0, 0, 0 };
static IMP gPopOrigLaunch = NULL;
static IMP gPopOrigPhysical = NULL;
static IMP gPopOrigLockButtonDown = NULL;
static BOOL gPopHooksInstalled = NO;
static UIImpactFeedbackGenerator *gPopHaptics = nil;
static NSInteger gPopHapticsStyle = -1;
static __weak UIWindow *gPopPrevKeyWindow = nil; // 建窗前 key,关时恢复

// 机型 Y origin 表(原版 deviceVolumeButtonPositioning.plist 的 iPhone
// 部分,值=volumeUp/volumeDown/power;plist 不随宿主分发,故内嵌)。
static NSDictionary *FPopPositionTable(void) {
    static NSDictionary *table = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{
            @"iPhone8,1": @[@77, @158, @77], @"iPhone8,2": @[@77, @158, @77],
            @"iPhone8,4": @[@77, @158, @77], @"iPhone9,1": @[@77, @158, @77],
            @"iPhone9,2": @[@77, @158, @77], @"iPhone9,3": @[@77, @158, @77],
            @"iPhone9,4": @[@77, @158, @77],
            @"iPhone10,1": @[@77, @158, @77], @"iPhone10,2": @[@77, @158, @77],
            @"iPhone10,4": @[@77, @158, @77], @"iPhone10,5": @[@77, @158, @77],
            @"iPhone10,3": @[@188, @277, @211], @"iPhone10,6": @[@188, @277, @211],
            @"iPhone11,2": @[@188, @277, @211], @"iPhone11,4": @[@188, @277, @211],
            @"iPhone11,6": @[@150, @227, @170],
            @"iPhone11,8": @[@165, @246, @187], @"iPhone12,1": @[@165, @246, @187],
            @"iPhone12,3": @[@188, @277, @211], @"iPhone12,5": @[@188, @277, @211],
            @"iPhone12,8": @[@77, @158, @77],
            @"iPhone13,1": @[@184, @275, @207], @"iPhone14,4": @[@184, @275, @207],
            @"iPhone13,2": @[@185, @269, @208], @"iPhone13,3": @[@185, @269, @208],
            @"iPhone14,2": @[@185, @269, @208], @"iPhone14,5": @[@185, @269, @208],
            @"iPhone14,7": @[@185, @269, @208],
            @"iPhone13,4": @[@227, @311, @250], @"iPhone14,3": @[@227, @311, @250],
            @"iPhone14,8": @[@227, @311, @250],
            @"iPhone14,6": @[@77, @158, @77],
            @"iPhone15,2": @[@218, @303, @263], @"iPhone15,4": @[@218, @303, @263],
            @"iPhone15,3": @[@217, @302, @262], @"iPhone15,5": @[@217, @302, @262],
            @"iPhone16,1": @[@203, @282, @244], @"iPhone16,2": @[@203, @282, @244],
        };
    });
    return table;
}
static NSString *FDeviceMachine(void) {
    struct utsname info;
    if (uname(&info) != 0) return @"";
    return @(info.machine) ?: @"";
}
// 第 idx 块的 Y origin(顶边):数值键覆盖 > 机型表 > 按屏高比例近似。
static CGFloat FPopOriginY(NSInteger idx, CGFloat screenHeight) {
    NSString *overrideKey = @[@"popOutVolUpY", @"popOutVolDownY",
                              @"popOutLockY"][idx];
    double override = MMNumber(overrideKey);
    if (override != 0) return (CGFloat)override;
    NSArray *row = FPopPositionTable()[FDeviceMachine()];
    if (row.count == 3) return [row[idx] doubleValue];
    // 未知机型(iPad/新机):按 14 Pro Max 表值比例近似。
    static const CGFloat base[3] = { 217, 302, 262 };
    return base[idx] * (screenHeight > 0 ? screenHeight / 932.0 : 1);
}
static void FPopLayerParams(NSInteger idx, CGFloat *yOffset,
                            CGFloat *sizeOffset, CGFloat *curvedness) {
    NSArray *prefixes = @[@"popOutVolUp", @"popOutVolDown", @"popOutLock"];
    NSString *p = prefixes[idx];
    *yOffset = (CGFloat)MMNumber([p stringByAppendingString:@"YOffset"]);
    *sizeOffset = (CGFloat)MMNumber([p stringByAppendingString:@"SizeOffset"]);
    *curvedness = (CGFloat)MMNumberOr(
        [p stringByAppendingString:@"Curvedness"], 14);
    if (*curvedness == 0) *curvedness = 14; // 凸起圆润默认
}
// 显示/隐藏 path(原版 updatePathsWithFrame:hidden: 精确曲线):
// h=frame 高,inner=backwards?2:-2,outer=backwards?-5:5,
// curved=curvedness。showing:move(inner,-20) curve to
// (outer,h/3) cp(0,h/6+curved)/(0,h/6-curved),line
// (outer,h-h/3),curve to (inner,h+20)
// cp(outer,h-h/6+curved)/(0,h-h/6-curved),close。
// hiding:outer 换 0、首曲线 cp 全 0,其余同。
static UIBezierPath *FPopPath(CGRect frame, BOOL backwards,
                              CGFloat curvedness, BOOL showing) {
    CGFloat h = frame.size.height;
    CGFloat inner = backwards ? 2 : -2;
    CGFloat outer = backwards ? -5 : 5;
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat outX = showing ? outer : 0;
    // 单一平滑凸弧:两段四分之一椭圆(kappa),峰值在h/2,
    // 无直线中段/无S形拐点(旧三段拼接中间凹陷)。
    CGFloat pad = MIN(MAX(curvedness * 0.6, 6.0), 20.0);
    CGFloat ry = h / 2 + pad;
    const CGFloat kappa = 0.5522847498;
    CGPoint top = CGPointMake(inner, -pad);
    CGPoint peak = CGPointMake(outX, h / 2);
    CGPoint bottom = CGPointMake(inner, h + pad);
    [path moveToPoint:top];
    [path addCurveToPoint:peak
            controlPoint1:CGPointMake(
                inner + kappa * (outX - inner), -pad)
            controlPoint2:CGPointMake(outX, h / 2 - kappa * ry)];
    [path addLineToPoint:peak]; // 退化段保动画元素数
    [path addCurveToPoint:bottom
            controlPoint1:CGPointMake(outX, h / 2 + kappa * ry)
            controlPoint2:CGPointMake(
                inner + kappa * (outX - inner), h + pad)];
    [path closePath];
    return path;
}
// frame x(原版 setFrame:/setBorderWithShowing:/
// removeBorderWithTimer:):显示时 x=backwards?W:0(边框
// 露出),隐藏 0.2s 后 x=backwards?W+bw:-bw(边框移出屏外)。
static CGFloat FPopFrameX(NSInteger idx, CGFloat width, BOOL showing) {
    CGFloat bw = (CGFloat)MMNumber(@"popOutBorderWidth");
    BOOL backwards = (idx == 2) ||
        ([UIDevice currentDevice].userInterfaceIdiom ==
             UIUserInterfaceIdiomPad && idx != 2);
    if (backwards) return showing ? width : width + bw;
    return showing ? 0 : -bw;
}
static void FPopLayoutLayers(void) {
    if (!gPopWindow) return;
    CGRect bounds = gPopWindow.bounds;
    if (CGRectIsEmpty(bounds)) bounds = [UIScreen mainScreen].bounds;
    BOOL isPad = [UIDevice currentDevice].userInterfaceIdiom ==
        UIUserInterfaceIdiomPad;
    for (NSInteger i = 0; i < 3; i++) {
        CAShapeLayer *layer = gPopLayers[i];
        if (!layer) continue;
        CGFloat yOff, sizeOff, curved;
        FPopLayerParams(i, &yOff, &sizeOff, &curved);
        // 原版:iPhone 音量 h=85+size,y=表值-2+yOff;电源
        // h=136+size,y=表值-12+yOff。iPad 硬编码:音量在右
        // (backwards),volUp y=-5,volDown y=85,h=85+size;
        // 电源 w=10,h=200,y=-2。iPod touch/iPhone8,4 隐电源。
        CGFloat height, originY, width = 5;
        BOOL backwards = (i == 2) || isPad;
        if (isPad) {
            if (i == 0)      { height = 85 + sizeOff; originY = -5; }
            else if (i == 1) { height = 85 + sizeOff; originY = 85; }
            else             { height = 200; originY = -2; width = 10; }
        } else if (i == 2) {
            height = 136 + sizeOff;
            originY = FPopOriginY(i, bounds.size.height) - 12 + yOff;
        } else {
            height = 85 + sizeOff;
            originY = FPopOriginY(i, bounds.size.height) - 2 + yOff;
        }
        CGRect frame = CGRectMake(
            FPopFrameX(i, bounds.size.width, gPopShowing[i]),
            originY, width, height);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.frame = frame;
        layer.hidden = (i == 2) &&
            ([[UIDevice currentDevice].model
                 isEqualToString:@"iPod touch"] ||
             [FDeviceMachine() containsString:@"iPhone8,4"]);
        layer.lineJoin = kCALineJoinRound;
        layer.lineCap = kCALineCapRound;
        layer.fillColor = [UIColor blackColor].CGColor;
        layer.strokeColor =
            [UIColor colorWithWhite:0x5C / 255.0 alpha:1].CGColor;
        layer.lineWidth = (CGFloat)MMNumber(@"popOutBorderWidth");
        layer.path = FPopPath(frame, backwards, curved,
                              gPopShowing[i]).CGPath;
        [CATransaction commit];
    }
}
static void FPopSetShowing(NSInteger idx, BOOL showing, BOOL animate) {
    CAShapeLayer *layer = gPopLayers[idx];
    if (!layer) return;
    if (gPopShowing[idx] == showing && animate) return;
    gPopShowing[idx] = showing;
    // 边框:显示立即把 frame x 移到露出位;隐藏 0.2s 后移出
    // (原版 setBorderWithShowing:/removeBorderWithTimer:)。
    if (gPopWindow && layer) {
        CGFloat width = gPopWindow.bounds.size.width;
        if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;
        if (showing) {
            CGRect f = layer.frame;
            f.origin.x = FPopFrameX(idx, width, YES);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            layer.frame = f;
            [CATransaction commit];
        } else {
            NSUInteger gen = gPopHideGen[idx];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (gPopShowing[idx] || gPopHideGen[idx] != gen) return;
                CAShapeLayer *l = gPopLayers[idx];
                if (!l) return;
                CGRect f = l.frame;
                f.origin.x = FPopFrameX(idx, width, NO);
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                l.frame = f;
                [CATransaction commit];
            });
        }
    }
    CGFloat yOff, sizeOff, curved;
    FPopLayerParams(idx, &yOff, &sizeOff, &curved);
    BOOL backwards = (idx == 2) ||
        ([UIDevice currentDevice].userInterfaceIdiom ==
             UIUserInterfaceIdiomPad && idx != 2);
    UIBezierPath *to = FPopPath(layer.frame, backwards, curved, showing);
    if (animate) {
        CABasicAnimation *anim =
            [CABasicAnimation animationWithKeyPath:@"path"];
        anim.fromValue = (__bridge id)layer.path;
        anim.toValue = (__bridge id)to.CGPath;
        anim.duration = showing ? 0.14 : 0.22;
        anim.timingFunction = [CAMediaTimingFunction
            functionWithName:kCAMediaTimingFunctionEaseOut];
        [layer addAnimation:anim forKey:@"pathAnimation"];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.path = to.CGPath;
    [CATransaction commit];
}
static void FPopScheduleHide(NSInteger idx) {
    NSUInteger gen = ++gPopHideGen[idx];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gPopHideGen[idx] == gen) FPopSetShowing(idx, NO, YES);
    });
}
static void FPopVibrate(void) {
    NSInteger style = (NSInteger)MMNumber(@"popOutHapticsStyle");
    if (style <= 0) { gPopHaptics = nil; gPopHapticsStyle = -1; return; }
    // 1=Soft/2=Light/3=Medium/4=Heavy/5=Rigid(枚举值非顺序:
    // Light0/Medium1/Heavy2/Soft3/Rigid4,逐个映射不做减一)。
    static const UIImpactFeedbackStyle styles[5] = {
        UIImpactFeedbackStyleSoft, UIImpactFeedbackStyleLight,
        UIImpactFeedbackStyleMedium, UIImpactFeedbackStyleHeavy,
        UIImpactFeedbackStyleRigid,
    };
    NSInteger mapped = styles[MIN(5, style) - 1];
    if (!gPopHaptics || gPopHapticsStyle != mapped) {
        gPopHaptics = [[UIImpactFeedbackGenerator alloc]
            initWithStyle:(UIImpactFeedbackStyle)mapped];
        gPopHapticsStyle = mapped;
    }
    [gPopHaptics prepare];
    [gPopHaptics impactOccurred];
}
// HUD 横移(原版 _pob_setHUDShiftOut:):音量块显示时把 HUD 根视图
// 右移 5,隐藏/关开关恢复 identity。方向为近似(见报告)。
static void FPopSetHUDShift(BOOL out) {
    Class sbClass = objc_getClass("SpringBoard");
    id app = FMsg(sbClass, @selector(sharedApplication));
    id controller = FMsg(app, NSSelectorFromString(@"HUDController"));
    id hudWindow = FMsg(controller, NSSelectorFromString(@"HUDWindow"));
    if (!hudWindow)
        hudWindow = FMsg(controller, NSSelectorFromString(@"hudWindow"));
    // 原版:anyHUDsVisible 现移;不可见 0.05s 后再查,仍可见才移
    // (orig 随后才建 HUD),down 值捕获不变。
    if (!FMsgBool(controller, NSSelectorFromString(@"anyHUDsVisible"))) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.05 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (FOn(kFPopOut) &&
                FMsgBool(controller,
                         NSSelectorFromString(@"anyHUDsVisible")))
                FPopSetHUDShift(out);
        });
        return;
    }
    UIView *rootView = FMsg(FMsg(hudWindow,
        @selector(rootViewController)), @selector(view));
    if (![rootView isKindOfClass:[UIView class]]) return;
    [UIView animateWithDuration:out ? 0.1 : 0.2 animations:^{
        rootView.transform = out
            ? CGAffineTransformMakeTranslation(5, 0)
            : CGAffineTransformIdentity;
    }];
}
static BOOL FPopShouldAutorotate(id self, SEL _cmd) { return NO; }
static BOOL FPopCanShowWhileLocked(id self, SEL _cmd) { return YES; }
static void FPopSetAutorotates(id self, SEL _cmd, BOOL autorotates) {
    // 原版拦截:setAutorotates: 一律按 NO 处理(不转发原值)。
    Class superclass = objc_getClass("SBSecureWindow") ?: [UIWindow class]; // 固定类,防动态子类 super 递归
    Method m = superclass
        ? class_getInstanceMethod(superclass, _cmd) : NULL;
    if (m) ((void (*)(id, SEL, BOOL))method_getImplementation(m))
        (self, _cmd, NO);
}
static void FPopEnsureWindowBuild(BOOL allowBuild) {
    if (!FOn(kFPopOut)) {
        if (gPopWindow) {
            for (NSInteger i = 0; i < 3; i++) {
                gPopHideGen[i]++;
                FPopSetShowing(i, NO, NO);
            }
            BOOL wasKey = gPopWindow.isKeyWindow;
            gPopWindow.hidden = YES;
            FPopSetHUDShift(NO);
            // 关开关恢复建窗前的 key window(仍可见才恢复)。
            if (wasKey && gPopPrevKeyWindow &&
                !gPopPrevKeyWindow.hidden)
                [gPopPrevKeyWindow makeKeyWindow];
            gPopPrevKeyWindow = nil;
        }
        return;
    }
    if (gPopWindow && !allowBuild) return; // 按键路径不重排/不碰窗(原版只更新 layer)
    if (!gPopWindow) {
        if (!allowBuild) return; // 按键路径不建窗不抢 key(原版只启动建一次)
        // ctor/启动早期无 scene 建窗会断言或建无 scene 死窗:
        // app/窗口未就绪不建,launch hook 与按键路径会再调。
        UIApplication *app = [UIApplication sharedApplication];
        if (!app || app.windows.count == 0) return;
        Class windowSuper = objc_getClass("SBSecureWindow");
        if (!windowSuper) windowSuper = [UIWindow class];
        Class windowClass =
            FDynamicSubclass("MM5FPopWindow", windowSuper);
        Class vcSuper = objc_getClass("SBFTouchPassThroughViewController");
        if (!vcSuper) vcSuper = [UIViewController class];
        Class vcClass = FDynamicSubclass("MM5FPopRootViewController",
                                         vcSuper);
        if (!windowClass || !vcClass) return;
        MMAddMethod(windowClass, @selector(shouldAutorotate),
                    (IMP)FPopShouldAutorotate, "B16@0:8");
        if (class_getInstanceMethod(windowClass,
                NSSelectorFromString(@"setAutorotates:")))
            MMSwizzle(windowClass, NSSelectorFromString(@"setAutorotates:"),
                      (IMP)FPopSetAutorotates, NULL);
        MMAddMethod(vcClass, NSSelectorFromString(@"_canShowWhileLocked"),
                    (IMP)FPopCanShowWhileLocked, "B16@0:8");
        UIViewController *rootVC = [[vcClass alloc] init];
        rootVC.view.backgroundColor = [UIColor clearColor];
        rootVC.view.userInteractionEnabled = NO;
        UIWindow *window = nil;
        UIWindowScene *scene = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes)
            if ([s isKindOfClass:[UIWindowScene class]]) {
                scene = (UIWindowScene *)s; break;
            }
        SEL roleSel = NSSelectorFromString(
            @"initWithWindowScene:role:debugName:");
        // role 是对象型参数:签名 @@@@ 校验后传 nil,不传整数。
        if (scene && FSignatureMatches(windowClass, roleSel,
                                       @[@"@", @"@", @"@", @"@"])) {
            window = ((id (*)(id, SEL, id, id, id))objc_msgSend)
                ([windowClass alloc], roleSel, scene, nil,
                 @"MM5FPopWindow");
        } else if (scene) {
            window = [[windowClass alloc] initWithWindowScene:scene];
        } else {
            window = [[windowClass alloc]
                initWithFrame:[UIScreen mainScreen].bounds];
        }
        if (!window) return;
        window.rootViewController = rootVC;
        window.backgroundColor = nil; // 原版 nil
        window.userInteractionEnabled = NO;
        window.windowLevel = UIWindowLevelAlert + 1;
        if ([window respondsToSelector:
                NSSelectorFromString(@"setAutorotates:")])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(window,
                NSSelectorFromString(@"setAutorotates:"), NO);
        gPopWindow = window;
        for (NSInteger i = 0; i < 3; i++) {
            CAShapeLayer *layer = [CAShapeLayer layer];
            gPopLayers[i] = layer;
            [rootVC.view.layer addSublayer:layer];
        }
        // 隐藏于截图/录屏:原版对每个 shape layer 设
        // disableUpdateMask=0x12(invisibleToScreenCaptures
        // 缺键默认开),不是 window layer。签名校验后直调。
        SEL maskSel = NSSelectorFromString(@"setDisableUpdateMask:");
        for (NSInteger i = 0; i < 3; i++) {
            CALayer *shape = gPopLayers[i];
            if (!shape) continue;
            if (FSignatureMatches([shape class], maskSel, @[@"v", @"i"]) ||
                FSignatureMatches([shape class], maskSel, @[@"v", @"I"])) {
                IMP imp = [shape methodForSelector:maskSel];
                ((void (*)(id, SEL, int))imp)(shape, maskSel, 0x12);
            } else if (FSignatureMatches([shape class], maskSel, @[@"v", @"q"]) ||
                       FSignatureMatches([shape class], maskSel, @[@"v", @"Q"])) {
                IMP imp = [shape methodForSelector:maskSel];
                ((void (*)(id, SEL, NSInteger))imp)(shape, maskSel, 0x12);
            }
        }
        // makeKey 只在建窗时一次:先记下原 key window 供关时恢复,
        // 后续 ensure/按键不再反复抢 key。
        for (UIWindow *w in
             [UIApplication sharedApplication].windows)
            if (w.isKeyWindow && w != window) {
                gPopPrevKeyWindow = w;
                break;
            }
        window.hidden = NO; // 不抢 key:secure key window 会干扰锁屏唤醒,保唤醒优先
    }
    gPopWindow.hidden = NO;
    FPopLayoutLayers();
}
static void FPopApplicationDidFinishLaunching(id self, SEL _cmd, id app) {
    if (gPopOrigLaunch)
        ((void (*)(id, SEL, id))gPopOrigLaunch)(self, _cmd, app);
    FPopEnsureWindowBuild(YES); // 原版 didFinishLaunching 同步建窗一次
}
static void FPopLockButtonDown(id self, SEL _cmd, id arg) {
    if (gPopOrigLockButtonDown)
        ((void (*)(id, SEL, id))gPopOrigLockButtonDown)(self, _cmd, arg);
    if (!FOn(kFPopOut)) return;
    FPopEnsureWindowBuild(NO);
    if (!gPopWindow) return;
    BOOL down = FMsgBool(self, NSSelectorFromString(@"isButtonDown"));
    gPopHideGen[2]++;
    FPopSetShowing(2, down, YES);
    // 原版松开立即隐藏(0.2s 动画);1.5s 定时只用于偏好
    // 预览,不是按键松开。
    if (down) FPopVibrate();
    else if (FOn(@"popOutHapticsOnRelease")) FPopVibrate();
}
// _handlePhysicalButtonEvent: 返回 BOOL。照原版:先取 press/显示/
// HUD 横移,最后 %orig(HUD 由 orig 创建,横移靠 anyHUDsVisible
// 现查或 0.05s 后补移)。iOS16 [event _triggeringPhysicalButton]
// 直接返回 UIPress(type/force 在 press 上);iOS17+ _lastPreparedPress。
static BOOL FPopHandlePhysicalButtonEvent(id self, SEL _cmd, id event) {
    if (!FOn(kFPopOut) || !event)
        return gPopOrigPhysical
            ? ((BOOL (*)(id, SEL, id))gPopOrigPhysical)(self, _cmd, event)
            : NO;
    id press = nil;
    if (@available(iOS 17.0, *))
        press = FMsg(event, NSSelectorFromString(@"_lastPreparedPress"));
    else
        press = FMsg(event, NSSelectorFromString(
                                @"_triggeringPhysicalButton"));
    NSInteger type = FMsgInt(press, @selector(type));
    double force = FMsgDouble(press, @selector(force));
    if (type != 102 && type != 103 && type != 104)
        return gPopOrigPhysical
            ? ((BOOL (*)(id, SEL, id))gPopOrigPhysical)(self, _cmd, event)
            : NO;
    BOOL down = (force == 1.0);
    if (down) FPopVibrate();
    BOOL reverse = NO;
    BOOL isPad = [UIDevice currentDevice].userInterfaceIdiom ==
        UIUserInterfaceIdiomPad;
    if (isPad) {
        id mapper = FMsg(self, NSSelectorFromString(
                                   @"volumeButtonEventMapper"));
        NSInteger o = FMsgInt(mapper, NSSelectorFromString(
                                          @"effectiveInterfaceOrientation"));
        reverse = (o == 2 || o == 3);
    } else if (!down && FOn(@"popOutHapticsOnRelease")) {
        FPopVibrate();
    }
    FPopEnsureWindowBuild(NO);
    // 原版:type 104 只走 HUD 横移,不更新音量 layer(旧版误映射音量+)
    if (gPopWindow && (type == 102 || type == 103)) {
        NSInteger idx = (type == (reverse ? 103 : 102)) ? 0 : 1;
        gPopHideGen[idx]++;
        FPopSetShowing(idx, down, YES);
    }
    if (!(((gPopShowing[0] || gPopShowing[1]) && !down) || isPad))
        FPopSetHUDShift(down);
    return gPopOrigPhysical
        ? ((BOOL (*)(id, SEL, id))gPopOrigPhysical)(self, _cmd, event)
        : NO;
}
static void FInstallPopOut(void) {
    if (!FIsSpringBoard()) return;
    if (!gPopHooksInstalled) {
        Class sbClass = objc_getClass("SpringBoard");
        Class lockClass = objc_getClass("SBLockHardwareButton");
        BOOL ok = YES;
        if (sbClass) {
            ok &= MMSwizzle(sbClass,
                @selector(applicationDidFinishLaunching:),
                (IMP)FPopApplicationDidFinishLaunching, &gPopOrigLaunch);
            SEL physicalSel =
                NSSelectorFromString(@"_handlePhysicalButtonEvent:");
            if (FSignatureMatches(sbClass, physicalSel,
                                  @[@"B", @"@"]))
                ok &= MMSwizzle(sbClass, physicalSel,
                                (IMP)FPopHandlePhysicalButtonEvent,
                                &gPopOrigPhysical);
            else
                ok = NO;
        } else ok = NO;
        if (lockClass)
            ok &= MMSwizzle(lockClass, NSSelectorFromString(@"buttonDown:"),
                            (IMP)FPopLockButtonDown,
                            &gPopOrigLockButtonDown);
        gPopHooksInstalled = ok;
    }
    // 已启动后才开开关也要建窗;关开关则隐藏并恢复 HUD。
    dispatch_async(dispatch_get_main_queue(), ^{ FPopEnsureWindowBuild(YES); });
}

#pragma mark - StoreID
// 原版机制(Swift):hook AppStore.ProductLockupCollectionViewCell
// 的 layoutSubviews/prepareForReuse/setAlpha: 与
// AppStore.OfferButton 的 setAlpha:;以 Swift Mirror 递归反射
// cell/offerButton 的存储属性,找 AppStoreKitInternal.AdamId
// (underlyingAdamID)得 adamId;Storefront.current.countryCode
// (alpha-3)经映射表转 alpha-2,GET itunes.apple.com/lookup
// ?id=&country= 取 results[0].bundleId,NSCache 缓存+waiters
// 合并并发+失败键记录;cell 内加 BundleRow(caption「Bundle ID」
// + value,点按复制到剪贴板并弹「已复制 Bundle ID」毛玻璃提示)。
// 本移植以 ObjC ivar 递归近似 Mirror(见 FStoreFindAdamID)。

@interface MM5FBundleRow : UIControl
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, copy) NSString *copiedValue;
@end

static void FStoreShowCopyFeedback(UIView *anchorView);

@implementation MM5FBundleRow
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _captionLabel = [[UILabel alloc] init];
    _captionLabel.text = @"Bundle ID";
    _captionLabel.textColor = [UIColor secondaryLabelColor];
    _captionLabel.numberOfLines = 1;
    _valueLabel = [[UILabel alloc] init];
    _valueLabel.textColor = [UIColor labelColor];
    _valueLabel.numberOfLines = 1;
    _valueLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self addSubview:_captionLabel];
    [self addSubview:_valueLabel];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityHint = @"点按复制 Bundle ID";
    [self addTarget:self action:@selector(copyTapped)
        forControlEvents:UIControlEventTouchUpInside];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    UIFont *captionFont =
        [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    UIFont *valueFont =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.captionLabel.font = captionFont;
    self.valueLabel.font = valueFont;
    CGFloat w = self.bounds.size.width;
    CGFloat captionH = ceil(captionFont.lineHeight);
    CGFloat valueH = ceil(valueFont.lineHeight);
    // 灰黑并排按ascender对齐基线(字母对齐),caption实测宽
    CGFloat captionW = ceil([@"Bundle ID"
        sizeWithAttributes:@{NSFontAttributeName: captionFont}]
        .width) + 1;
    CGFloat valueY = MAX(0, (self.bounds.size.height - valueH) / 2);
    CGFloat captionY = valueY +
        (valueFont.ascender - captionFont.ascender);
    self.captionLabel.frame =
        CGRectMake(0, captionY, captionW, captionH);
    self.valueLabel.frame = CGRectMake(captionW + 6, valueY,
        MAX(0, w - captionW - 6), valueH);
}
- (void)setCopiedValue:(NSString *)copyValue {
    _copiedValue = [copyValue copy];
    self.valueLabel.text = copyValue;
    self.accessibilityLabel =
        [NSString stringWithFormat:@"%@ Bundle ID", copyValue ?: @""];
    [self setNeedsLayout];
}
- (void)copyTapped {
    if (!self.copiedValue.length) return;
    [UIPasteboard generalPasteboard].string = self.copiedValue;
    FStoreShowCopyFeedback(self);
}
@end

// 复制提示:毛玻璃胶囊(checkmark.circle.fill + 已复制 Bundle ID),
// 居中于 window 安全区,约 1.2s 后淡出(原版时长 approx)。
static void FStoreShowCopyFeedback(UIView *anchorView) {
    UIWindow *window = anchorView.window;
    if (!window) return;
    static UIView *feedback = nil;
    [feedback removeFromSuperview];
    UIVisualEffectView *pill = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect
            effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    pill.layer.cornerRadius = 18;
    pill.clipsToBounds = YES;
    pill.userInteractionEnabled = NO;
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"checkmark.circle.fill"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:17
                                    weight:UIImageSymbolWeightSemibold]]];
    icon.tintColor = [UIColor systemGreenColor];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [[UILabel alloc] init];
    label.text = @"已复制 Bundle ID";
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.textColor = [UIColor labelColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.contentView addSubview:icon];
    [pill.contentView addSubview:label];
    [window addSubview:pill];
    feedback = pill;
    [NSLayoutConstraint activateConstraints:@[
        [pill.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
        [pill.centerYAnchor constraintEqualToAnchor:window.centerYAnchor],
        [pill.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:window.leadingAnchor
                                        constant:20],
        [pill.trailingAnchor
            constraintLessThanOrEqualToAnchor:window.trailingAnchor
                                     constant:-20],
        [icon.leadingAnchor
            constraintEqualToAnchor:pill.contentView.leadingAnchor
                           constant:14],
        [icon.centerYAnchor
            constraintEqualToAnchor:pill.contentView.centerYAnchor],
        [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor
                                            constant:8],
        [label.trailingAnchor
            constraintEqualToAnchor:pill.contentView.trailingAnchor
                           constant:-14],
        [label.topAnchor constraintEqualToAnchor:pill.contentView.topAnchor
                                        constant:10],
        [label.bottomAnchor
            constraintEqualToAnchor:pill.contentView.bottomAnchor
                           constant:-10],
    ]];
    pill.alpha = 0;
    [UIView animateWithDuration:0.2 animations:^{ pill.alpha = 1; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (feedback != pill) return;
        [UIView animateWithDuration:0.25 animations:^{
            pill.alpha = 0;
        } completion:^(BOOL finished) {
            [pill removeFromSuperview];
            if (feedback == pill) feedback = nil;
        }];
    });
}

static const void *kFStoreRowKey = &kFStoreRowKey;
static const void *kFStoreAdamKey = &kFStoreAdamKey;
static const void *kFStoreGenKey = &kFStoreGenKey;
static NSCache *gStoreCache = nil;
static NSMutableDictionary *gStoreWaiters = nil;
static NSMutableDictionary *gStoreFailedAt = nil;
static IMP gStoreOrigLayout = NULL;
static IMP gStoreOrigPrepare = NULL;
static IMP gStoreOrigCellSetAlpha = NULL;
static IMP gStoreOrigOfferSetAlpha = NULL;
static BOOL gStoreHooksInstalled = NO;
static NSHashTable *gStoreCells = nil; // weak,关开关主动移除行

// adamId 合理范围(数字 id):约 1e8..2e10。
static BOOL FStorePlausibleAdam(long long v) {
    return v >= 100000000LL && v <= 20000000000LL;
}
static NSString *FStoreAdamFromValue(id value, NSString *keyHint) {
    if ([value isKindOfClass:[NSNumber class]]) {
        long long v = [value longLongValue];
        if (FStorePlausibleAdam(v))
            return [NSString stringWithFormat:@"%lld", v];
    } else if ([value isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)value
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        if (s.length >= 6 && s.length <= 12 &&
            [s rangeOfCharacterFromSet:
                [[NSCharacterSet decimalDigitCharacterSet] invertedSet]]
                .location == NSNotFound &&
            FStorePlausibleAdam([s longLongValue]))
            return s;
    }
    (void)keyHint;
    return nil;
}
// 递归 ivar  walk 近似 Swift Mirror:对象型 ivar 递归(深度<=6、
// visited 防环、跳过 UIView/VC 子树防爆炸),名字含 adam 的 ivar
// 优先取值;结构体型 ivar 若类型名含 AdamId,读首个 int64 字段
// (Swift struct 内联存储,approx)。KVC 常见键先试。
static NSString *FStoreFindAdamID(id root, NSInteger depth,
                                  NSMutableSet *visited) {
    if (!root || depth > 6) return nil;
    NSValue *ptr = [NSValue valueWithPointer:(__bridge void *)root];
    if ([visited containsObject:ptr]) return nil;
    [visited addObject:ptr];
    if ([root isKindOfClass:[UIView class]] && depth > 0 &&
        ![root isKindOfClass:NSClassFromString(@"AppStore.OfferButton")])
        return nil;
    if ([root isKindOfClass:[UIViewController class]]) return nil;
    // 类名即 AdamId 的对象:找 underlying/raw 数值 ivar。
    BOOL isAdamClass = FClassNameContains(root, @"adamid");
    Class cls = [root class];
    while (cls && cls != [NSObject class]) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *nameC = ivar_getName(ivars[i]);
            const char *typeC = ivar_getTypeEncoding(ivars[i]);
            if (!nameC || !typeC) continue;
            NSString *name = @(nameC);
            NSString *lower = name.lowercaseString;
            BOOL adamName = [lower containsString:@"adam"];
            if (typeC[0] == '@') {
                id value = object_getIvar(root, ivars[i]);
                if (!value) continue;
                if (adamName || isAdamClass) {
                    NSString *found = FStoreAdamFromValue(value, name);
                    if (found) { free(ivars); return found; }
                }
                if ([value isKindOfClass:[NSString class]] ||
                    [value isKindOfClass:[NSNumber class]] ||
                    [value isKindOfClass:[NSDate class]] ||
                    [value isKindOfClass:[NSData class]] ||
                    [value isKindOfClass:[NSURL class]])
                    continue;
                NSString *found =
                    FStoreFindAdamID(value, depth + 1, visited);
                if (found) { free(ivars); return found; }
            } else if (typeC[0] == '{' &&
                       (adamName ||
                        [@(typeC) containsString:@"AdamId"])) {
                // struct 内联:首字段 int64 近似 underlyingAdamID。
                ptrdiff_t offset = ivar_getOffset(ivars[i]);
                long long v = 0;
                memcpy(&v, (char *)(__bridge void *)root + offset,
                       sizeof(v));
                if (FStorePlausibleAdam(v)) {
                    free(ivars);
                    return [NSString stringWithFormat:@"%lld", v];
                }
            }
        }
        free(ivars);
        cls = class_getSuperclass(cls);
        if (cls == [UIView class] || cls == [UIResponder class] ||
            cls == [NSObject class])
            break;
    }
    return nil;
}
// Swift Mirror 提取器(StoreAdamID.swift,与原版同机制):
// ObjC ivar 递归读不到 Swift struct AdamId 字段,是此前无效主因。
extern long long SBXStoreAdamID(void *obj);
static NSString *FStoreAdamIDForCell(UIView *cell) {
    long long swiftAdam = SBXStoreAdamID((__bridge void *)cell);
    if (FStorePlausibleAdam(swiftAdam))
        return [NSString stringWithFormat:@"%lld", swiftAdam];
    for (NSString *key in @[@"accessibilityOfferButton", @"offerButton"]) {
        id offer = FMsg(cell, NSSelectorFromString(key));
        if (offer) {
            long long offerAdam = SBXStoreAdamID((__bridge void *)offer);
            if (FStorePlausibleAdam(offerAdam))
                return [NSString stringWithFormat:@"%lld", offerAdam];
        }
    }
    NSMutableSet *visited = [NSMutableSet set];
    NSString *found = FStoreFindAdamID(cell, 0, visited);
    if (found) return found;
    // accessibilityOfferButton 等入口再试一次(原版字符串证据)。
    for (NSString *key in @[@"accessibilityOfferButton", @"offerButton"]) {
        SEL sel = NSSelectorFromString(key);
        id offer = FMsg(cell, sel);
        if (offer) {
            found = FStoreFindAdamID(offer, 0,
                                     [NSMutableSet set]);
            if (found) return found;
        }
    }
    return nil;
}
// alpha-3 -> alpha-2(常用子集;原版全表,未命中回退 locale)。
static NSString *FStoreCountryAlpha2(NSString *alpha3) {
    static NSDictionary *map = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"USA": @"us", @"CHN": @"cn", @"HKG": @"hk", @"TWN": @"tw",
            @"JPN": @"jp", @"KOR": @"kr", @"GBR": @"gb", @"DEU": @"de",
            @"FRA": @"fr", @"CAN": @"ca", @"AUS": @"au", @"IND": @"in",
            @"BRA": @"br", @"RUS": @"ru", @"ITA": @"it", @"ESP": @"es",
            @"MEX": @"mx", @"SGP": @"sg", @"MYS": @"my", @"THA": @"th",
            @"VNM": @"vn", @"IDN": @"id", @"PHL": @"ph", @"NZL": @"nz",
            @"CHE": @"ch", @"NLD": @"nl", @"SWE": @"se", @"NOR": @"no",
            @"DNK": @"dk", @"FIN": @"fi", @"POL": @"pl", @"TUR": @"tr",
            @"SAU": @"sa", @"ARE": @"ae", @"ISR": @"il", @"ZAF": @"za",
            @"ARG": @"ar", @"CHL": @"cl", @"COL": @"co", @"PER": @"pe",
            @"UKR": @"ua", @"CZE": @"cz", @"AUT": @"at", @"BEL": @"be",
            @"IRL": @"ie", @"PRT": @"pt", @"GRC": @"gr", @"HUN": @"hu",
            @"ROU": @"ro", @"MAC": @"mo",
        };
    });
    if (alpha3.length == 2) return alpha3.lowercaseString;
    return map[alpha3.uppercaseString ?: @""];
}
static NSString *FStoreCurrentCountry(void) {
    // StoreKit 不硬链:dlopen 后经 SKPaymentQueue.storefront 读
    // countryCode(alpha-3),近似原版 Storefront.current。
    dlopen("/System/Library/Frameworks/StoreKit.framework/StoreKit",
           RTLD_LAZY);
    Class queueClass = objc_getClass("SKPaymentQueue");
    id queue = FMsg(queueClass, NSSelectorFromString(@"defaultQueue"));
    id storefront = FMsg(queue, NSSelectorFromString(@"storefront"));
    NSString *code = FMsg(storefront,
                          NSSelectorFromString(@"countryCode"));
    NSString *alpha2 = FStoreCountryAlpha2(code);
    if (alpha2) return alpha2;
    NSString *localeCountry =
        [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode];
    return localeCountry.lowercaseString ?: @"us";
}
static void FStoreLookupCountries(NSString *adamID,
                                  NSArray<NSString *> *countries,
                                  NSUInteger index);
static void FStoreLookup(NSString *adamID,
                         void (^completion)(NSString *bundleID)) {
    if (!gStoreCache) {
        gStoreCache = [[NSCache alloc] init];
        gStoreCache.countLimit = 512;
        gStoreWaiters = [NSMutableDictionary dictionary];
        gStoreFailedAt = [NSMutableDictionary dictionary];
    }
    NSString *cached = [gStoreCache objectForKey:adamID];
    if (cached) { completion(cached); return; }
    NSDate *failedAt = gStoreFailedAt[adamID];
    double retry = FNum(@"storeIDRetrySeconds", 60);
    if (failedAt &&
        [[NSDate date] timeIntervalSinceDate:failedAt] < retry) {
        completion(nil);
        return;
    }
    NSMutableArray *waiters = gStoreWaiters[adamID];
    if (waiters) { [waiters addObject:[completion copy]]; return; }
    gStoreWaiters[adamID] = [NSMutableArray arrayWithObject:[completion copy]];
    FStoreLookupCountries(adamID,
        @[FStoreCurrentCountry(), @"", @"us"], 0);
}
static void FStoreLookupCountries(NSString *adamID,
                                  NSArray<NSString *> *countries,
                                  NSUInteger index) {
    NSString *country = index < countries.count ? countries[index] : @"";
    NSURLComponents *components = [[NSURLComponents alloc] init];
    components.scheme = @"https";
    components.host = @"itunes.apple.com";
    components.path = @"/lookup";
    NSMutableArray *queryItems = [NSMutableArray arrayWithObject:
        [NSURLQueryItem queryItemWithName:@"id" value:adamID]];
    if (country.length)
        [queryItems addObject:
            [NSURLQueryItem queryItemWithName:@"country" value:country]];
    components.queryItems = queryItems;
    NSURL *url = components.URL;
    NSURLSessionConfiguration *config =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    double timeout = FNum(@"storeIDLookupTimeoutSeconds", 10);
    config.timeoutIntervalForRequest = timeout;
    config.timeoutIntervalForResource = timeout + 5;
    config.HTTPCookieStorage = nil;
    config.URLCache = nil;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    __weak NSURLSession *weakSession = session;
    NSURLSessionDataTask *task = [session dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        NSString *bundleID = nil;
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        if (!error && data && (status == 0 || status == 200)) {
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0
                                                        error:nil];
            id results = [json isKindOfClass:[NSDictionary class]]
                ? json[@"results"] : nil;
            id first = [results isKindOfClass:[NSArray class]]
                ? [results firstObject] : nil;
            id bid = [first isKindOfClass:[NSDictionary class]]
                ? first[@"bundleId"] : nil;
            if ([bid isKindOfClass:[NSString class]] &&
                [(NSString *)bid length])
                bundleID = bid;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!bundleID && index + 1 < countries.count) {
                [weakSession invalidateAndCancel];
                FStoreLookupCountries(adamID, countries, index + 1);
                return;
            }
            NSArray *callbacks = [gStoreWaiters[adamID] copy];
            [gStoreWaiters removeObjectForKey:adamID];
            if (bundleID) {
                [gStoreCache setObject:bundleID forKey:adamID];
                [gStoreFailedAt removeObjectForKey:adamID];
            } else {
                gStoreFailedAt[adamID] = [NSDate date];
            }
            for (void (^cb)(NSString *) in callbacks) cb(bundleID);
            [weakSession invalidateAndCancel];
        });
    }];
    [task resume];
}
// 是否在产品页:responder 链找 VC,类名为 Product* 才显示;
// 尚未挂到 VC 时放行(layout 先于 attach 的情况)。
static BOOL FStoreCellInProductPage(UIView *cell) {
    UIResponder *responder = cell.nextResponder;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            NSString *name = NSStringFromClass([responder class]);
            return [name containsString:@"Product"];
        }
        responder = responder.nextResponder;
    }
    return YES;
}
static void FStoreRemoveRow(UIView *cell) {
    // 代次+1 使在途 lookup 回调失效,关开关后不回填行。
    NSUInteger gen = [objc_getAssociatedObject(cell, kFStoreGenKey)
        unsignedIntegerValue] + 1;
    objc_setAssociatedObject(cell, kFStoreGenKey, @(gen),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MM5FBundleRow *row = objc_getAssociatedObject(cell, kFStoreRowKey);
    [row removeFromSuperview];
    objc_setAssociatedObject(cell, kFStoreRowKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, kFStoreAdamKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// 行 frame:左缘对齐标题标签(图标右侧),不压图标;上缘在
// tagline/developer/title 下方,放不下贴底部。
static CGRect FStoreRowFrame(UIView *cell, UIView *content,
                             CGFloat rowHeight) {
    // 右下:下载图标(offerButton)后面/下方,右对齐
    UIEdgeInsets margins = content.layoutMargins;
    rowHeight = MIN(rowHeight, 20); // 只需文字高
    CGFloat width = MIN(320, content.bounds.size.width * 0.85);
    CGFloat x = content.bounds.size.width - margins.right - width;
    CGFloat y = content.bounds.size.height - rowHeight - 4;
    for (NSString *key in @[@"accessibilityOfferButton",
                            @"offerButton"]) {
        id btn = FMsg(cell, NSSelectorFromString(key));
        if ([btn isKindOfClass:[UIView class]] &&
            ![(UIView *)btn isHidden]) {
            CGRect r = [(UIView *)btn
                convertRect:[(UIView *)btn bounds] toView:content];
            if (r.size.width > 0) {
                x = CGRectGetMinX(r); // 左缘与获取按钮轴对齐
                width = MAX(0, MIN(320,
                    content.bounds.size.width - margins.right - x));
                CGFloat below = CGRectGetMaxY(r) + 6;
                CGFloat maxY = content.bounds.size.height
                    - 2 - rowHeight; // 分隔横线上方
                y = MIN(below, MAX(maxY, CGRectGetMaxY(r) + 2));
                break;
            }
        }
    }
    return CGRectMake(MAX(0, x), MAX(0, y), width, rowHeight);
}
static void FStoreLayoutCell(UIView *cell) {
    if (!gStoreCells) gStoreCells = [NSHashTable weakObjectsHashTable];
    [gStoreCells addObject:cell];
    if (!FOn(kFStoreID) || cell.alpha < 0.01 ||
        !FStoreCellInProductPage(cell)) {
        FStoreRemoveRow(cell);
        return;
    }
    NSString *knownAdamEarly =
        objc_getAssociatedObject(cell, kFStoreAdamKey);
    MM5FBundleRow *existingRow =
        objc_getAssociatedObject(cell, kFStoreRowKey);
    if (knownAdamEarly.length && existingRow.copiedValue.length > 1 &&
        !existingRow.hidden) {
        // 已显示正确行:只重排 frame,不重复反射搜索
        UIView *contentEarly = FMsg(cell, @selector(contentView));
        if (![contentEarly isKindOfClass:[UIView class]])
            contentEarly = cell;
        if (existingRow.superview == contentEarly) {
            existingRow.frame = FStoreRowFrame(cell, contentEarly,
                (CGFloat)FNum(@"storeIDRowHeight", 34));
            [contentEarly bringSubviewToFront:existingRow];
            return;
        }
    }
    NSString *adamID = FStoreAdamIDForCell(cell);
    if (!adamID.length) { FStoreRemoveRow(cell); return; }
    UIView *content = FMsg(cell, @selector(contentView));
    if (![content isKindOfClass:[UIView class]]) content = cell;
    MM5FBundleRow *row = objc_getAssociatedObject(cell, kFStoreRowKey);
    if (!row) {
        row = [[MM5FBundleRow alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(cell, kFStoreRowKey, row,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (row.superview != content) [content addSubview:row];
    [content bringSubviewToFront:row];
    row.frame = FStoreRowFrame(cell, content,
        (CGFloat)FNum(@"storeIDRowHeight", 34));
    NSString *knownAdam = objc_getAssociatedObject(cell, kFStoreAdamKey);
    if ([knownAdam isEqualToString:adamID] && row.copiedValue.length)
        return;
    objc_setAssociatedObject(cell, kFStoreAdamKey, adamID,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSUInteger gen = [objc_getAssociatedObject(cell, kFStoreGenKey)
        unsignedIntegerValue] + 1;
    objc_setAssociatedObject(cell, kFStoreGenKey, @(gen),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    row.copiedValue = @"…";
    row.userInteractionEnabled = NO;
    __weak UIView *weakCell = cell;
    FStoreLookup(adamID, ^(NSString *bundleID) {
        UIView *strongCell = weakCell;
        if (!strongCell) return;
        if ([objc_getAssociatedObject(strongCell, kFStoreGenKey)
                unsignedIntegerValue] != gen)
            return;
        MM5FBundleRow *currentRow =
            objc_getAssociatedObject(strongCell, kFStoreRowKey);
        if (!currentRow) return;
        if (bundleID.length) {
            currentRow.copiedValue = bundleID;
            currentRow.userInteractionEnabled = YES;
            currentRow.hidden = NO;
        } else {
            // 查不到:隐藏行,下次 layout 在 retry 间隔后重试。
            currentRow.hidden = YES;
            objc_setAssociatedObject(strongCell, kFStoreAdamKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    });
}
static void FStoreCellLayoutSubviews(id self, SEL _cmd) {
    if (gStoreOrigLayout)
        ((void (*)(id, SEL))gStoreOrigLayout)(self, _cmd);
    if ([self isKindOfClass:[UIView class]])
        FStoreLayoutCell((UIView *)self);
}
static void FStoreCellPrepareForReuse(id self, SEL _cmd) {
    if ([self isKindOfClass:[UIView class]]) {
        NSUInteger gen = [objc_getAssociatedObject(self, kFStoreGenKey)
            unsignedIntegerValue] + 1;
        objc_setAssociatedObject(self, kFStoreGenKey, @(gen),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        FStoreRemoveRow((UIView *)self);
    }
    if (gStoreOrigPrepare)
        ((void (*)(id, SEL))gStoreOrigPrepare)(self, _cmd);
}
static void FStoreCellSetAlpha(id self, SEL _cmd, CGFloat alpha) {
    if (gStoreOrigCellSetAlpha)
        ((void (*)(id, SEL, CGFloat))gStoreOrigCellSetAlpha)
            (self, _cmd, alpha);
    if (alpha < 0.01 && [self isKindOfClass:[UIView class]])
        FStoreRemoveRow((UIView *)self);
    else if ([self isKindOfClass:[UIView class]])
        [(UIView *)self setNeedsLayout];
}
static void FStoreOfferSetAlpha(id self, SEL _cmd, CGFloat alpha) {
    if (gStoreOrigOfferSetAlpha)
        ((void (*)(id, SEL, CGFloat))gStoreOrigOfferSetAlpha)
            (self, _cmd, alpha);
    // OfferButton 显隐变化时让所属 cell 重新 layout(原版同理)。
    UIView *view = [self isKindOfClass:[UIView class]]
        ? [(UIView *)self superview] : nil;
    while (view && ![view isKindOfClass:[UICollectionViewCell class]])
        view = view.superview;
    [view setNeedsLayout];
}
static void FInstallStoreID(void) {
    if (!FIsAppStore()) return;
    // 关开关主动移除所有已加行(不等下次 layout/prepareForReuse)。
    if (!FOn(kFStoreID)) {
        for (UIView *cell in [gStoreCells allObjects])
            FStoreRemoveRow(cell);
    }
    Class cellClass =
        NSClassFromString(@"AppStore.ProductLockupCollectionViewCell");
    if (!cellClass) return; // 晚加载靠宿主重复调用
    if (!gStoreHooksInstalled) {
        BOOL ok = YES;
        ok &= MMSwizzle(cellClass, @selector(layoutSubviews),
                        (IMP)FStoreCellLayoutSubviews, &gStoreOrigLayout);
        ok &= MMSwizzle(cellClass, @selector(prepareForReuse),
                        (IMP)FStoreCellPrepareForReuse, &gStoreOrigPrepare);
        ok &= MMSwizzle(cellClass, @selector(setAlpha:),
                        (IMP)FStoreCellSetAlpha, &gStoreOrigCellSetAlpha);
        gStoreHooksInstalled = ok;
    }
    static BOOL offerHookInstalled = NO;
    if (!offerHookInstalled) {
        Class offerClass = NSClassFromString(@"AppStore.OfferButton");
        if (offerClass)
            offerHookInstalled = MMSwizzle(offerClass, @selector(setAlpha:),
                        (IMP)FStoreOfferSetAlpha, &gStoreOrigOfferSetAlpha);
    }
}

#pragma mark - ZoneLongPress
// 原版机制:交互壁纸补丁,依赖外部 Zone 引擎(ZoneCCModule 控制
// 中心模块 + com.iosdump.zoneprefs 的 Enabled/VideoModeEnabled/
// ZonePath + /var/mobile/Library/Preferences/
// com.iosdump.zone.media/Wallpapers 壁纸包目录)。hook
// CCUIToggleViewController buttonTapped:forEvent: 与
// CCUIButtonModuleView touchesBegan:withEvent:(记按下时刻),
// 并覆盖 ZoneCCModule 的 isSelected/iconGlyph/selectedIconGlyph。
// 短按(<0.3s)在 关→静态→视频→关 三态循环写 prefs;长按(>=0.3s
// 且 Enabled)按排序循环切换下一个壁纸包写 ZonePath;写后发
// Darwin 通知 com.iosdump.zoneprefs/ReloadPrefs 并刷新模块图标
// (film.fill=视频 / hand.tap=静态,26pt weight5,50x50 居中,
// AlwaysTemplate)与 selected 态。识别 Zone 模块:类名小写含
// zonecc/zonevideo/zonepackage/zonecall/zonerender/zoneengine,
// 或 _contentModule/_module ivar 指向此类。

static IMP gZoneOrigButtonTapped = NULL;
static IMP gZoneOrigTouchesBegan = NULL;
static IMP gZoneOrigIsSelected = NULL;
static IMP gZoneOrigIconGlyph = NULL;
static IMP gZoneOrigSelectedIconGlyph = NULL;
static BOOL gZoneHooksInstalled = NO;
static BOOL gZoneModuleHooksInstalled = NO;
static NSInteger gZoneRetryCount = 0;
static const void *kFZoneTouchBeganKey = &kFZoneTouchBeganKey;
static BOOL gZoneHandling = NO;
static CFAbsoluteTime gZoneTouchBeganAt = 0; // 原版全局按下时刻
static BOOL gZoneRetryScheduled = NO;

static NSString *const kZonePrefsDomain = @"com.iosdump.zoneprefs";
static NSString *const kZonePrefsPath =
    @"/var/mobile/Library/Preferences/com.iosdump.zoneprefs.plist";
static NSString *const kZoneWallpapersPath =
    @"/var/mobile/Library/Preferences/com.iosdump.zone.media/Wallpapers";

static BOOL FZonePrefBool(NSString *key) {
    CFPreferencesAppSynchronize((CFStringRef)kZonePrefsDomain);
    CFTypeRef value = CFPreferencesCopyAppValue(
        (CFStringRef)key, (CFStringRef)kZonePrefsDomain);
    BOOL result = NO;
    if (value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID())
            result = CFBooleanGetValue((CFBooleanRef)value);
        else if (CFGetTypeID(value) == CFNumberGetTypeID())
            result = [(__bridge NSNumber *)value boolValue];
        CFRelease(value);
    }
    return result;
}
static NSString *FZonePrefString(NSString *key) {
    CFPreferencesAppSynchronize((CFStringRef)kZonePrefsDomain);
    CFTypeRef value = CFPreferencesCopyAppValue(
        (CFStringRef)key, (CFStringRef)kZonePrefsDomain);
    NSString *result = nil;
    if (value) {
        if (CFGetTypeID(value) == CFStringGetTypeID())
            result = [(__bridge NSString *)value copy];
        CFRelease(value);
    }
    return result;
}
// 写 prefs:CFPreferences + plist 文件合并写 + Darwin 通知(原版)。
static void FZoneWritePrefs(NSDictionary *values) {
    for (NSString *key in values) {
        id value = values[key];
        // 本文件写入的 NSNumber 均为布尔(Enabled/VideoModeEnabled)。
        CFTypeRef cfValue = [value isKindOfClass:[NSNumber class]]
            ? ([value boolValue] ? kCFBooleanTrue : kCFBooleanFalse)
            : (__bridge CFTypeRef)value;
        CFPreferencesSetAppValue((CFStringRef)key, cfValue,
                                 (CFStringRef)kZonePrefsDomain);
    }
    CFPreferencesAppSynchronize((CFStringRef)kZonePrefsDomain);
    NSMutableDictionary *filePrefs = [[NSDictionary
        dictionaryWithContentsOfFile:kZonePrefsPath] mutableCopy];
    if (!filePrefs) filePrefs = [NSMutableDictionary dictionary];
    [filePrefs addEntriesFromDictionary:values];
    [filePrefs writeToFile:kZonePrefsPath atomically:YES];
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.iosdump.zoneprefs/ReloadPrefs"), NULL, NULL, true);
}
static UIImage *FZoneGlyphImage(void) {
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [NSMutableDictionary dictionary];
    BOOL video = FZonePrefBool(@"VideoModeEnabled");
    CGFloat size = (CGFloat)FNum(@"zoneLongPressGlyphSize", 26);
    NSString *cacheKey =
        [NSString stringWithFormat:@"%@-%.1f", video ? @"film" : @"hand",
                                   size];
    UIImage *cached = cache[cacheKey];
    if (cached) return cached;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
        configurationWithPointSize:size weight:5];
    UIImage *symbol = [UIImage
        systemImageNamed:video ? @"film.fill" : @"hand.tap"
        withConfiguration:config];
    if (!symbol) return nil;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(50, 50)];
    UIImage *image = [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *context) {
        CGSize s = symbol.size;
        [symbol drawInRect:CGRectMake((50 - s.width) / 2,
                                      (50 - s.height) / 2,
                                      s.width, s.height)];
    }];
    image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    cache[cacheKey] = image;
    return image;
}
static BOOL FZoneIsZoneObject(id obj) {
    if (!obj) return NO;
    Class moduleClass = objc_getClass("ZoneCCModule");
    if (moduleClass && [obj isKindOfClass:moduleClass]) return YES;
    NSString *lower = NSStringFromClass([obj class]).lowercaseString;
    for (NSString *needle in @[@"zonecc", @"zonevideo", @"zonepackage",
                               @"zonecall", @"zonerender", @"zoneengine"])
        if ([lower containsString:needle]) return YES;
    return NO;
}
static BOOL FZoneResponderIsZone(id start) {
    id current = start;
    NSInteger guard = 0;
    while (current && guard++ < 64) {
        if (FZoneIsZoneObject(current)) return YES;
        const char *ivarNames[] = { "_contentModule", "_module" };
        for (int i = 0; i < 2; i++) {
            id module = FIvarObject(current, ivarNames[i]);
            if (module && FZoneIsZoneObject(module)) return YES;
        }
        current = FMsg(current, @selector(nextResponder));
    }
    return NO;
}
static void FZoneRefreshView(UIView *view) {
    if (!view) return;
    Class buttonViewClass = objc_getClass("CCUIButtonModuleView");
    if (buttonViewClass && [view isKindOfClass:buttonViewClass]) {
        UIImage *glyph = FZoneGlyphImage();
        if (glyph) {
            SEL setGlyph = NSSelectorFromString(@"setGlyphImage:");
            SEL setSelectedGlyph =
                NSSelectorFromString(@"setSelectedGlyphImage:");
            if ([view respondsToSelector:setGlyph])
                ((void (*)(id, SEL, id))objc_msgSend)(view, setGlyph, glyph);
            if ([view respondsToSelector:setSelectedGlyph])
                ((void (*)(id, SEL, id))objc_msgSend)
                    (view, setSelectedGlyph, glyph);
        }
        // selected 直 IMP:签名 v@:B 校验后直接调,不走 KVC
        // (KVC 会绕到未知 setter/抛异常,且慢)。
        SEL setSelected = NSSelectorFromString(@"setSelected:");
        if (FSignatureMatches([view class], setSelected,
                              @[@"v", @"B"])) {
            IMP imp = [view methodForSelector:setSelected];
            ((void (*)(id, SEL, BOOL))imp)(
                view, setSelected, FZonePrefBool(@"Enabled"));
        }
    }
    for (UIView *sub in view.subviews) FZoneRefreshView(sub);
}
static UIView *FZoneViewForController(id controller) {
    UIView *view = FMsg(controller, @selector(view));
    if ([view isKindOfClass:[UIView class]]) return view;
    UIResponder *responder = FMsg(controller, @selector(nextResponder));
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]])
            return [(UIViewController *)responder view];
        responder = responder.nextResponder;
    }
    return nil;
}
// 长按:循环切换下一个壁纸包(原版逻辑)。
static void FZoneSwitchNextPackage(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *zonePath = FZonePrefString(@"ZonePath");
    NSString *directory = kZoneWallpapersPath;
    if (zonePath.length) {
        NSString *parent = [zonePath stringByDeletingLastPathComponent];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:parent isDirectory:&isDir] && isDir)
            directory = parent;
    }
    NSArray *entries = [fm contentsOfDirectoryAtPath:directory error:nil];
    NSMutableArray *packages = [NSMutableArray array];
    for (NSString *entry in entries ?: @[]) {
        if ([entry hasPrefix:@"."]) continue;
        BOOL isDir = NO;
        NSString *full = [directory stringByAppendingPathComponent:entry];
        if ([fm fileExistsAtPath:full isDirectory:&isDir] && isDir)
            [packages addObject:entry];
    }
    [packages sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    if (!packages.count) return;
    NSString *current = zonePath.lastPathComponent ?: @"";
    NSUInteger index = [packages indexOfObject:current];
    NSUInteger next = (index == NSNotFound)
        ? 0 : (index + 1) % packages.count;
    NSString *nextPath =
        [directory stringByAppendingPathComponent:packages[next]];
    FZoneWritePrefs(@{ @"ZonePath": nextPath });
}
static void FZoneButtonTapped(id self, SEL _cmd, id button, id event) {
    if (!FOn(kFZone) || !FZoneResponderIsZone(self)) {
        if (gZoneOrigButtonTapped)
            ((void (*)(id, SEL, id, id))gZoneOrigButtonTapped)
                (self, _cmd, button, event);
        return;
    }
    if (gZoneHandling) return; // 原版防重入
    gZoneHandling = YES;
    @try {
        BOOL enabled = FZonePrefBool(@"Enabled");
        double duration = FNum(@"zoneLongPressDuration", 0.3);
        // 按下时刻 per-view:从 button 及其祖先/控制器 view
        // 子树找 touchesBegan 时存的关联值,不用全局变量
        // (多模块/多指时全局会被后一次按下覆盖)。
        CFAbsoluteTime beganAt = gZoneTouchBeganAt;
        for (id probe = button; probe && beganAt == 0;
             probe = FMsg(probe, @selector(superview))) {
            NSNumber *v = objc_getAssociatedObject(probe,
                                                   kFZoneTouchBeganKey);
            if (v) beganAt = v.doubleValue;
            if (![probe isKindOfClass:[UIView class]]) break;
        }
        if (beganAt == 0) {
            UIView *root = FZoneViewForController(self);
            NSMutableArray *subs = [NSMutableArray array];
            if (root) {
                [subs addObject:root];
                FCollectSubviews(root, subs);
            }
            for (UIView *sub in subs) {
                NSNumber *v = objc_getAssociatedObject(
                    sub, kFZoneTouchBeganKey);
                if (v) { beganAt = v.doubleValue; break; }
            }
        }
        BOOL longPress = beganAt > 0 &&
            (CFAbsoluteTimeGetCurrent() - beganAt) >= duration;
        if (longPress) {
            if (enabled) FZoneSwitchNextPackage();
            // 长按且未开启:原版什么都不做(不走原 IMP)。
        } else {
            BOOL video = enabled && FZonePrefBool(@"VideoModeEnabled");
            BOOL newEnabled, newVideo;
            if (!enabled)      { newEnabled = YES; newVideo = NO; }
            else if (!video)   { newEnabled = YES; newVideo = YES; }
            else               { newEnabled = NO;  newVideo = NO; }
            FZoneWritePrefs(@{
                @"Enabled": @(newEnabled),
                @"VideoModeEnabled": @(newVideo),
            });
            FZoneRefreshView(FZoneViewForController(self));
        }
    } @finally {
        // 用完清掉 per-view 按下时刻,防下次误判长按。
        if (button)
            objc_setAssociatedObject(button, kFZoneTouchBeganKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        gZoneHandling = NO;
    }
}
static void FZoneTouchesBegan(id self, SEL _cmd, NSSet *touches,
                              UIEvent *event) {
    if (gZoneOrigTouchesBegan)
        ((void (*)(id, SEL, NSSet *, UIEvent *))gZoneOrigTouchesBegan)
            (self, _cmd, touches, event);
    if (FOn(kFZone) && FZoneResponderIsZone(self)) {
        // 原版用全局时刻(buttonTapped 的 view 未必是
        // touchesBegan 的 view,per-view 找不到会误判短按,
        // 长按切包失效);per-view 关联保留作兜底。
        gZoneTouchBeganAt = CFAbsoluteTimeGetCurrent();
        objc_setAssociatedObject(
            self, kFZoneTouchBeganKey,
            @(gZoneTouchBeganAt),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static BOOL FZoneIsSelected(id self, SEL _cmd) {
    if (!FOn(kFZone))
        return gZoneOrigIsSelected
            ? ((BOOL (*)(id, SEL))gZoneOrigIsSelected)(self, _cmd) : NO;
    return FZonePrefBool(@"Enabled");
}
static id FZoneIconGlyph(id self, SEL _cmd) {
    if (!FOn(kFZone))
        return gZoneOrigIconGlyph
            ? ((id (*)(id, SEL))gZoneOrigIconGlyph)(self, _cmd) : nil;
    return FZoneGlyphImage();
}
static id FZoneSelectedIconGlyph(id self, SEL _cmd) {
    if (!FOn(kFZone))
        return gZoneOrigSelectedIconGlyph
            ? ((id (*)(id, SEL))gZoneOrigSelectedIconGlyph)(self, _cmd)
            : nil;
    return FZoneGlyphImage();
}
static void FInstallZone(void) {
    if (!FIsSpringBoard()) return;
    if (!gZoneHooksInstalled) {
        Class toggleClass = objc_getClass("CCUIToggleViewController");
        Class buttonViewClass = objc_getClass("CCUIButtonModuleView");
        BOOL ok = YES;
        if (toggleClass)
            ok &= MMSwizzle(toggleClass,
                NSSelectorFromString(@"buttonTapped:forEvent:"),
                (IMP)FZoneButtonTapped, &gZoneOrigButtonTapped);
        else ok = NO;
        if (buttonViewClass)
            ok &= MMSwizzle(buttonViewClass,
                @selector(touchesBegan:withEvent:),
                (IMP)FZoneTouchesBegan, &gZoneOrigTouchesBegan);
        else ok = NO;
        gZoneHooksInstalled = ok;
    }
    if (!gZoneModuleHooksInstalled) {
        Class moduleClass = objc_getClass("ZoneCCModule");
        if (moduleClass) {
            BOOL ok = YES;
            ok &= MMSwizzle(moduleClass, NSSelectorFromString(@"isSelected"),
                            (IMP)FZoneIsSelected, &gZoneOrigIsSelected);
            ok &= MMSwizzle(moduleClass, NSSelectorFromString(@"iconGlyph"),
                            (IMP)FZoneIconGlyph, &gZoneOrigIconGlyph);
            ok &= MMSwizzle(moduleClass,
                            NSSelectorFromString(@"selectedIconGlyph"),
                            (IMP)FZoneSelectedIconGlyph,
                            &gZoneOrigSelectedIconGlyph);
            gZoneModuleHooksInstalled = ok;
            gZoneRetryCount = 0;
        } else if (!gZoneRetryScheduled) {
            // 原版 ctor 多档延迟重试:0.6/1.6/3/6/12s。
            gZoneRetryScheduled = YES;
            for (NSNumber *delay in @[@0.6, @1.6, @3, @6, @12]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{
                    if (!gZoneModuleHooksInstalled) FInstallZone();
                });
            }
        }
    }
}

#pragma mark - KBRC (GlassBoard)
// 原版机制:filter UIKit 全进程,无偏好(装上即生效)。两 hook:
//  1. UIKBRenderGeometry setRoundRectRadius:(double) 一律改 10
//     (键帽圆角),装前校验方法签名 v@:d,ABI 不符跳过。
//  2. UIInputSetHostView layoutSubviews 后:找 UIKBInputBackdropView
//     /TUISystemInputAssistantView 面板区(顶贴候选栏顶),清候选栏/
//     backdrop 各自背景与材质(存原值),在 host 最底层插入同一块
//     统一背景玻璃容器覆盖候选+按键区,只以遮罩裁顶部圆角一层,
//     无描边/无阴影/无内层圆角,内里只有柔光渐变不模糊按键。
//     原版另有 dpkg 包身份防篡改校验
//     (校验不过禁用/弹窗),移植到系统增强必须剔除,本文件不含;
//     候选栏背景图快照修正(CandidateLabel/renderInContext)未移植,
//     见报告风险。

static IMP gKbrcOrigSetRadius = NULL;
static IMP gKbrcOrigHostLayout = NULL;
static NSMutableDictionary *gKbrcLayoutOrigByClass = nil;
static BOOL gKbrcRadiusDone = NO; // 已装或 ABI 不符已判定,不重复试
static BOOL gKbrcHostDone = NO;
static NSHashTable *gKbrcHosts = nil; // weak,关开关时逐个恢复
static const void *kKbrcGlassKey = &kKbrcGlassKey;
static const void *kKbrcSavedBgKey = &kKbrcSavedBgKey;
static const void *kKbrcSavedHiddenKey = &kKbrcSavedHiddenKey;
static const void *kKbrcMaskKey = &kKbrcMaskKey;
static const void *kKbrcSavedEffectKey = &kKbrcSavedEffectKey;
static const void *kKbrcSavedBgEffectsKey = &kKbrcSavedBgEffectsKey;

static const void *kKbrcSampledBgKey = &kKbrcSampledBgKey;
static const void *kKbrcContentMaskKey = &kKbrcContentMaskKey;
// 第三方键盘(搜狗等)内容是远程视图,backgroundColor 取不到,
// 采样其顶部一条的平均色作统一底色,使插件栏与键盘内容同底
// (照原生键盘图二:候选/工具栏与按键区同一背景、顶部圆角)。
// 按内容尺寸缓存,布局热路径不反复渲染;采样失败返回 nil。
static UIColor *FKbrcSampleTopColor(UIView *content) {
    CGSize size = content.bounds.size;
    if (size.width < 50 || size.height < 50) return nil;
    NSString *sig = [NSString stringWithFormat:@"%.0fx%.0f",
                     size.width, size.height];
    NSDictionary *cached =
        objc_getAssociatedObject(content, kKbrcSampledBgKey);
    if ([cached[@"sig"] isEqualToString:sig])
        return [cached[@"color"] isKindOfClass:[UIColor class]]
            ? cached[@"color"] : nil;
    UIColor *result = nil;
    @try {
        const int W = 32, H = 8;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        uint8_t *buf = calloc(W * H * 4, 1);
        CGContextRef ctx = CGBitmapContextCreate(
            buf, W, H, 8, W * 4, cs,
            kCGImageAlphaPremultipliedLast);
        if (ctx) {
            // 只画内容顶部 12pt 一条,横向全宽平均。
            CGContextScaleCTM(ctx, W / size.width, H / 12.0);
            CGContextTranslateCTM(ctx, -content.bounds.origin.x,
                                  -content.bounds.origin.y);
            [content.layer renderInContext:ctx];
            double r = 0, g = 0, b = 0, a = 0;
            for (int i = 0; i < W * H; i++) {
                double alpha = buf[i * 4 + 3] / 255.0;
                if (alpha < 0.5) continue;
                r += buf[i * 4] / 255.0 / alpha;
                g += buf[i * 4 + 1] / 255.0 / alpha;
                b += buf[i * 4 + 2] / 255.0 / alpha;
                a += 1;
            }
            if (a > W * H * 0.5)
                result = [UIColor colorWithRed:r / a green:g / a
                                          blue:b / a alpha:1.0];
            CGContextRelease(ctx);
        }
        free(buf);
        CGColorSpaceRelease(cs);
    } @catch (__unused NSException *e) { result = nil; }
    objc_setAssociatedObject(content, kKbrcSampledBgKey,
        @{@"sig": sig, @"color": result ?: [NSNull null]},
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

static void FKbrcSetRoundRectRadius(id self, SEL _cmd, double radius) {
    double effective = FOn(kFKbrc)
        ? FNum(@"kbrcKeyRadius", 10) : radius;
    if (gKbrcOrigSetRadius)
        ((void (*)(id, SEL, double))gKbrcOrigSetRadius)
            (self, _cmd, effective);
}
// 顶部圆角 path(底部直角,向下延伸 extend 防底边被裁)。
static UIBezierPath *FKbrcTopRoundedPath(CGRect rect, CGFloat radius,
                                         CGFloat extend) {
    CGFloat r = MAX(0, MIN(radius, rect.size.width / 2));
    CGFloat minX = CGRectGetMinX(rect), maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect);
    CGFloat maxY = CGRectGetMaxY(rect) + extend;
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(minX, maxY)];
    [path addLineToPoint:CGPointMake(minX, minY + r)];
    [path addArcWithCenter:CGPointMake(minX + r, minY + r) radius:r
                startAngle:M_PI endAngle:-M_PI_2 clockwise:YES];
    [path addLineToPoint:CGPointMake(maxX - r, minY)];
    [path addArcWithCenter:CGPointMake(maxX - r, minY + r) radius:r
                startAngle:-M_PI_2 endAngle:0 clockwise:YES];
    [path addLineToPoint:CGPointMake(maxX, maxY)];
    [path closePath];
    return path;
}
static void FKbrcRestoreHost(UIView *host) {
    UIView *glass = objc_getAssociatedObject(host, kKbrcGlassKey);
    [glass removeFromSuperview];
    objc_setAssociatedObject(host, kKbrcGlassKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CALayer *mask = objc_getAssociatedObject(host, kKbrcMaskKey);
    if (mask && glass && glass.layer.mask == mask) glass.layer.mask = nil;
    objc_setAssociatedObject(host, kKbrcMaskKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray *subs = [NSMutableArray array];
    FCollectSubviews(host, subs);
    for (UIView *sub in subs) {
        CALayer *contentMask =
            objc_getAssociatedObject(sub, kKbrcContentMaskKey);
        if (contentMask && sub.layer.mask == contentMask)
            sub.layer.mask = nil;
        objc_setAssociatedObject(sub, kKbrcContentMaskKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id saved = objc_getAssociatedObject(sub, kKbrcSavedBgKey);
        if (saved) {
            sub.backgroundColor =
                [saved isKindOfClass:[UIColor class]] ? saved : nil;
            objc_setAssociatedObject(sub, kKbrcSavedBgKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        sub.layer.cornerRadius = 0;
        sub.layer.masksToBounds = NO;
        // 还原被清掉的材质(effect/backgroundEffects),关开关
        // 后候选栏/backdrop 回原生,不残留透明背景。
        id savedEffect = objc_getAssociatedObject(sub, kKbrcSavedEffectKey);
        if (savedEffect) {
            @try {
                if ([sub respondsToSelector:@selector(setEffect:)])
                    ((void (*)(id, SEL, id))objc_msgSend)(sub,
                        @selector(setEffect:),
                        [savedEffect isKindOfClass:[NSNull class]]
                            ? nil : savedEffect);
            } @catch (__unused NSException *e) {}
            objc_setAssociatedObject(sub, kKbrcSavedEffectKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        id savedBgEffects =
            objc_getAssociatedObject(sub, kKbrcSavedBgEffectsKey);
        if (savedBgEffects) {
            @try {
                SEL sel = NSSelectorFromString(@"setBackgroundEffects:");
                if ([sub respondsToSelector:sel])
                    ((void (*)(id, SEL, id))objc_msgSend)(sub, sel,
                        [savedBgEffects isKindOfClass:[NSNull class]]
                            ? nil : savedBgEffects);
            } @catch (__unused NSException *e) {}
            objc_setAssociatedObject(sub, kKbrcSavedBgEffectsKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        id savedHidden = objc_getAssociatedObject(sub, kKbrcSavedHiddenKey);
        if (savedHidden) {
            sub.hidden = [savedHidden boolValue];
            objc_setAssociatedObject(sub, kKbrcSavedHiddenKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}
// 液态玻璃视图:统一背景之上的柔光层,只画全幅对角渐变,
// 无描边 mask/无高光边线/无阴影/无圆角(圆角只由容器遮罩
// 一层裁切);普通 CALayer 不采样下方内容,不模糊按键/候选字。
@interface SBXKBGlassView : UIView {
    CAGradientLayer *_sheen;
}
@property (nonatomic, assign) BOOL sbxDark;
@end
@implementation SBXKBGlassView
+ (Class)layerClass {
    // 普通 CALayer,禁止 CABackdropLayer:backdrop 会采样并
    // 模糊下方按键,普通层只画柔光渐变子层。
    return [CALayer class];
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    @try {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        CALayer *layer = self.layer;
        layer.filters = nil;
        layer.backgroundColor = [UIColor clearColor].CGColor;
        layer.borderWidth = 0;
        layer.borderColor = nil;
        layer.cornerRadius = 0;
        layer.shadowOpacity = 0;
        layer.shadowRadius = 0;
        layer.shadowOffset = CGSizeZero;
        layer.shadowColor = nil;
        layer.shadowPath = nil;
        _sheen = [CAGradientLayer layer];
        _sheen.locations = @[@0.0, @0.5, @1.0];
        _sheen.startPoint = CGPointMake(0.85, 0.0);
        _sheen.endPoint = CGPointMake(0.15, 1.0);
        _sheen.borderWidth = 0;
        _sheen.borderColor = nil;
        _sheen.cornerRadius = 0;
        _sheen.shadowOpacity = 0;
        [layer addSublayer:_sheen];
    } @catch (__unused NSException *e) {}
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    @try {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _sheen.frame = self.bounds;
        // 柔光只在面板内部渐变,不形成边缘亮线/描边。
        CGFloat hi = self.sbxDark ? 0.05 : 0.10;
        CGFloat lo = self.sbxDark ? 0.02 : 0.04;
        _sheen.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:hi].CGColor,
            (id)[UIColor clearColor].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:lo].CGColor];
        [CATransaction commit];
    } @catch (__unused id e) {}
}
@end
static void FKbrcLayoutHost(UIView *host) {
    if (!gKbrcHosts)
        gKbrcHosts = [NSHashTable weakObjectsHashTable];
    [gKbrcHosts addObject:host];
    if (!FOn(kFKbrc)) { FKbrcRestoreHost(host); return; }
    Class backdropClass = objc_getClass("UIKBInputBackdropView");
    Class assistantClass = objc_getClass("TUISystemInputAssistantView");
    NSMutableArray *subs = [NSMutableArray array];
    FCollectSubviews(host, subs);
    CGRect panel = CGRectNull;
    CGRect backdropRect = CGRectNull;
    NSMutableArray *candidates = [NSMutableArray array];
    for (UIView *sub in subs) {
        BOOL isBackdrop = backdropClass &&
            [sub isKindOfClass:backdropClass];
        BOOL isAssistant = assistantClass &&
            [sub isKindOfClass:assistantClass];
        if (!isBackdrop && !isAssistant) continue;
        // 被我们藏掉的 backdrop 仍是面板候选,不然下轮布局
        // 面板塌掉/玻璃被 restore。
        if ((sub.hidden &&
             !objc_getAssociatedObject(sub, kKbrcSavedHiddenKey)) ||
            sub.alpha < 0.01) continue;
        CGRect r = [sub convertRect:sub.bounds toView:host];
        // 面板候选:backdrop 高>150;候选栏(assistant)高>30
        // 也并入,玻璃圆角顶贴候选栏顶,不然中文键盘玻璃
        // 只盖按键区看不出加上。
        if (r.size.width <= 150 ||
            (isBackdrop && r.size.height <= 150) ||
            (isAssistant && r.size.height <= 30))
            continue;
        // assistant含候选栏+插件工具栏时也并入panel:模糊
        // 面板上移到候选栏顶(旧>64排除使面板没上移,候选栏
        // 一条不透明背景与玻璃错位)。上延上限在下方钳制。
        [candidates addObject:sub];
        if (isBackdrop)
            backdropRect = CGRectIsNull(backdropRect)
                ? r : CGRectUnion(backdropRect, r);
        panel = CGRectIsNull(panel) ? r : CGRectUnion(panel, r);
    }
    if (CGRectIsNull(panel) || !candidates.count) {
        FKbrcRestoreHost(host);
        return;
    }
    // 面板横向铺满、底部贴 host 底(原版同类钳制)。
    panel.origin.x = 0;
    panel.size.width = host.bounds.size.width;
    CGFloat hostBottom = CGRectGetMaxY(host.bounds);
    if (fabs(CGRectGetMaxY(panel) - hostBottom) <= 2)
        panel.size.height = hostBottom - panel.origin.y;
    // 顶边最多高出backdrop 120pt(候选栏+工具栏),防无限上延
    if (!CGRectIsNull(backdropRect)) {
        CGFloat panelBottom = CGRectGetMaxY(panel);
        panel.origin.y = MAX(panel.origin.y,
                             CGRectGetMinY(backdropRect) - 120);
        panel.size.height = panelBottom - panel.origin.y;
    }
    // 第三方键盘(搜狗):无 UIKBInputBackdropView,面板只剩插件
    // 工具栏一条深色带,搜狗内容白色直角紧贴其下(图一)。
    // 识别整幅内容视图(远程视图),面板并入内容区并向上延伸
    // 14pt 给工具栏留呼吸空间,底色采搜狗自身顶部色统一,
    // 顶部圆角一层——照原生键盘图二。原生键盘有 backdrop,
    // 不走此路,行为不变。
    UIView *thirdPartyContent = nil;
    CGRect contentRect = CGRectNull;
    if (CGRectIsNull(backdropRect)) {
        CGFloat bestArea = 0;
        for (UIView *sub in host.subviews) {
            if ([candidates containsObject:sub] || sub.hidden ||
                sub.alpha < 0.01) continue;
            if (sub == objc_getAssociatedObject(host, kKbrcGlassKey))
                continue;
            CGRect r = sub.frame;
            if (r.size.width < host.bounds.size.width * 0.8 ||
                r.size.height <= 150) continue;
            CGFloat area = r.size.width * r.size.height;
            if (area > bestArea) {
                bestArea = area;
                thirdPartyContent = sub;
                contentRect = r;
            }
        }
        if (thirdPartyContent) {
            CGFloat panelBottom = MAX(CGRectGetMaxY(panel),
                                      CGRectGetMaxY(contentRect));
            panel = CGRectUnion(panel, contentRect);
            panel.origin.x = 0;
            panel.size.width = host.bounds.size.width;
            panel.origin.y -= 14; // 背景上延,不盖插件栏内容本身
            panel.size.height = panelBottom - panel.origin.y;
        }
    }
    BOOL dark = host.traitCollection.userInterfaceStyle ==
        UIUserInterfaceStyleDark;
    // 统一背景色:优先取 backdrop 原本不透明底色(如 OLED 纯黑,
    // 已被清过则取存下的原色),候选+按键共用同一色;取不到时
    // 深色纯黑/浅色原生键盘灰。不再让候选栏透明透出应用底色
    // (深色棕/浅色异色),也不再按键区一套、候选栏一套。
    UIColor *unified = nil;
    for (UIView *sub in subs) {
        NSString *cls = NSStringFromClass([sub class]).lowercaseString;
        if (![cls containsString:@"backdrop"] &&
            ![cls containsString:@"visualeffect"]) continue;
        CGRect r = [sub convertRect:sub.bounds toView:host];
        // 只认整幅面板级 backdrop,免误采空格键等小块模糊层底色。
        if (r.size.width < panel.size.width * 0.8 ||
            r.size.height <= 100) continue;
        id saved = objc_getAssociatedObject(sub, kKbrcSavedBgKey);
        for (id cand in @[saved ?: [NSNull null],
                          sub.backgroundColor ?: [NSNull null]]) {
            if (![cand isKindOfClass:[UIColor class]]) continue;
            CGFloat alpha = 0;
            if ([cand getRed:NULL green:NULL blue:NULL alpha:&alpha] &&
                alpha >= 0.99) { unified = cand; break; }
        }
        if (unified) break;
    }
    if (!unified)
        unified = dark ? [UIColor blackColor]
            : [UIColor colorWithRed:0.827 green:0.835 blue:0.863
                              alpha:1.0];
    if (thirdPartyContent) {
        // 搜狗底色优先:内容视图不透明底色 -> 顶部采样平均色
        // -> 浅灰兜底(搜狗默认浅色主题;深色主题靠采样命中)。
        UIColor *own = thirdPartyContent.backgroundColor;
        CGFloat ownAlpha = 0;
        if (!own || ![own getRed:NULL green:NULL blue:NULL
                           alpha:&ownAlpha] || ownAlpha < 0.99)
            own = FKbrcSampleTopColor(thirdPartyContent);
        unified = own ?: [UIColor colorWithWhite:0.96 alpha:1.0];
        CGFloat lum = 0;
        [unified getWhite:&lum alpha:NULL];
        dark = lum < 0.5; // 柔光深浅跟搜狗底色,不跟宿主 trait
    }
    // 清候选/backdrop/材质层各自背景:统一背景在最底层透出,
    // 候选+按键同一底。只清背景类视图(候选/辅助/backdrop/
    // 模糊材质/dock/预测栏/分隔线/键盘底),按键与按钮子视图
    // 背景不动;横贯面板的发丝分隔线一并清,免候选与按键之间
    // 留一条线。原色/原材质存关联对象,关开关时还原。
    NSMutableArray *clearViews = [candidates mutableCopy];
    for (UIView *sub in subs) {
        if ([clearViews containsObject:sub]) continue;
        CGRect r = [sub convertRect:sub.bounds toView:host];
        if (!CGRectIntersectsRect(r, panel)) continue;
        NSString *cls = NSStringFromClass([sub class]).lowercaseString;
        BOOL bgClass = [cls containsString:@"candidate"] ||
            [cls containsString:@"assistant"] ||
            [cls containsString:@"backdrop"] ||
            [cls containsString:@"visualeffect"] ||
            [cls containsString:@"blur"] ||
            [cls containsString:@"dock"] ||
            [cls containsString:@"prediction"] ||
            [cls containsString:@"separator"] ||
            [cls containsString:@"keyplane"] ||
            [cls containsString:@"uikeyboard"];
        BOOL hairline = r.size.height <= 1.5 &&
            r.size.width >= panel.size.width * 0.8;
        // 第三方键盘:插件工具栏的整幅容器底色(类名不含上述
        // 关键词)不清会留一条深色带,与搜狗内容底色不统一、
        // 顶部圆角被直角带盖住。只清内容区上方整幅矮容器,
        // 工具栏按钮本身宽度不足整幅,不受影响;原色存关联
        // 对象,关开关还原。
        BOOL toolbarBand = thirdPartyContent &&
            sub != thirdPartyContent &&
            r.size.width >= panel.size.width * 0.8 &&
            r.size.height <= 90 &&
            CGRectGetMaxY(r) <= CGRectGetMinY(contentRect) + 2;
        if (bgClass || hairline || toolbarBand)
            [clearViews addObject:sub];
    }
    for (UIView *sub in clearViews) {
        NSNumber *savedHidden =
            objc_getAssociatedObject(sub, kKbrcSavedHiddenKey);
        if (savedHidden) sub.hidden = savedHidden.boolValue;
        if (!objc_getAssociatedObject(sub, kKbrcSavedBgKey))
            objc_setAssociatedObject(sub, kKbrcSavedBgKey,
                sub.backgroundColor ?: [NSNull null],
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        sub.backgroundColor = [UIColor clearColor];
        // 材质层(effect/backgroundEffects)一并清:只清底色时
        // backdrop 模糊材质仍只盖按键区,与候选栏不一致。
        @try {
            if ([sub respondsToSelector:@selector(effect)] &&
                [sub respondsToSelector:@selector(setEffect:)]) {
                if (!objc_getAssociatedObject(sub, kKbrcSavedEffectKey)) {
                    id eff = ((id (*)(id, SEL))objc_msgSend)(sub,
                        @selector(effect));
                    objc_setAssociatedObject(sub, kKbrcSavedEffectKey,
                        eff ?: [NSNull null],
                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                ((void (*)(id, SEL, id))objc_msgSend)(sub,
                    @selector(setEffect:), nil);
            }
            SEL bgEffGet = NSSelectorFromString(@"backgroundEffects");
            SEL bgEffSet = NSSelectorFromString(@"setBackgroundEffects:");
            if ([sub respondsToSelector:bgEffGet] &&
                [sub respondsToSelector:bgEffSet]) {
                if (!objc_getAssociatedObject(sub,
                        kKbrcSavedBgEffectsKey)) {
                    id effs = ((id (*)(id, SEL))objc_msgSend)(sub,
                        bgEffGet);
                    objc_setAssociatedObject(sub,
                        kKbrcSavedBgEffectsKey,
                        effs ?: [NSNull null],
                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                ((void (*)(id, SEL, id))objc_msgSend)(sub,
                    bgEffSet, nil);
            }
        } @catch (__unused NSException *e) {}
        // 内层无描边/无阴影/无圆角:只保留最外玻璃遮罩一层圆角,
        // 免顶部两层圆角+白描边+阴影叠出边框感。
        CALayer *l = sub.layer;
        l.borderWidth = 0;
        l.borderColor = nil;
        l.cornerRadius = 0;
        l.masksToBounds = NO;
        l.shadowOpacity = 0;
        l.shadowRadius = 0;
        l.shadowOffset = CGSizeZero;
        l.shadowColor = nil;
        l.shadowPath = nil;
    }
    // 玻璃容器:统一背景+柔光,置于 host 最底层,候选栏与
    // 按键/候选文字都在其上,不盖内容、不模糊、不吃触摸;
    // frame 只到候选栏顶(panel),不盖上方插件栏。
    UIView *glass = objc_getAssociatedObject(host, kKbrcGlassKey);
    if (!glass) {
        glass = [[UIView alloc] initWithFrame:CGRectZero];
        glass.userInteractionEnabled = NO;
        SBXKBGlassView *liquid = [[SBXKBGlassView alloc]
            initWithFrame:CGRectZero];
        liquid.tag = 90211;
        liquid.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [glass addSubview:liquid];
        objc_setAssociatedObject(host, kKbrcGlassKey, glass,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // 清旧版材质/白 tint 子视图
    [[glass viewWithTag:90212] removeFromSuperview];
    for (UIView *sub in glass.subviews.copy)
        if (sub.tag != 90211) [sub removeFromSuperview];
    // 确定性 z 序:host 最底层(旧版插 anchor 之上只剩描边,
    // 现统一背景必须在候选+按键之下才不盖内容)。
    if (glass.superview != host)
        [host insertSubview:glass atIndex:0];
    else
        [host sendSubviewToBack:glass];
    SBXProbeLog(@"keyboard", [NSString stringWithFormat:@"host=%@ panel=%@ glassIdx=%lu subviews=%lu dark=%d thirdParty=%@ content=%@", NSStringFromClass([host class]), NSStringFromCGRect(panel), (unsigned long)[host.subviews indexOfObject:glass], (unsigned long)host.subviews.count, dark, thirdPartyContent ? NSStringFromClass([thirdPartyContent class]) : @"-", NSStringFromCGRect(contentRect)]);
    glass.frame = panel;
    glass.hidden = NO;
    glass.opaque = YES;
    glass.backgroundColor = unified;
    // 外层同样无描边/无阴影/无 layer 圆角:顶部圆角只由下方
    // 遮罩一层裁切(clipsToBounds 也不开,免双层裁切)。
    glass.clipsToBounds = NO;
    CALayer *gl = glass.layer;
    gl.borderWidth = 0;
    gl.borderColor = nil;
    gl.cornerRadius = 0;
    gl.masksToBounds = NO;
    gl.shadowOpacity = 0;
    gl.shadowRadius = 0;
    gl.shadowOffset = CGSizeZero;
    gl.shadowColor = nil;
    gl.shadowPath = nil;
    host.layer.borderWidth = 0;
    host.layer.borderColor = nil;
    host.layer.shadowOpacity = 0;
    host.layer.shadowRadius = 0;
    host.layer.shadowOffset = CGSizeZero;
    host.layer.shadowColor = nil;
    host.layer.shadowPath = nil;
    for (UIView *sub in glass.subviews) sub.frame = glass.bounds;
    CGFloat radius = 32; // 键盘圆角固定32
    SBXKBGlassView *liquidView =
        (SBXKBGlassView *)[glass viewWithTag:90211];
    if ([liquidView isKindOfClass:[SBXKBGlassView class]]) {
        liquidView.sbxDark = dark;
        [liquidView setNeedsLayout];
    }
    CGRect glassBounds = glass.bounds;
    // 唯一圆角裁切:遮罩只留面板顶部圆角 path(底部直角并
    // 向下延伸防裁),不裁按键/候选内容,不渲染到 panel 外。
    CAShapeLayer *mask = objc_getAssociatedObject(host, kKbrcMaskKey);
    if (!mask) {
        mask = [CAShapeLayer layer];
        mask.fillColor = [UIColor blackColor].CGColor;
        mask.fillRule = kCAFillRuleNonZero;
        objc_setAssociatedObject(host, kKbrcMaskKey, mask,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIBezierPath *maskPath =
        FKbrcTopRoundedPath(glassBounds, radius, 4000);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = glassBounds;
    mask.path = maskPath.CGPath;
    if (glass.layer.mask != mask) glass.layer.mask = mask;
    // 第三方键盘内容(搜狗远程视图)在玻璃之上且不透明,只裁
    // 玻璃时白色直角仍盖住圆角(图一)。给内容视图本身套同弧
    // 顶部圆角遮罩,角部透出下方统一背景,照原生键盘图二;
    // 遮罩存关联对象,FKbrcRestoreHost 关开关时移除还原。
    if (thirdPartyContent) {
        CAShapeLayer *contentMask = objc_getAssociatedObject(
            thirdPartyContent, kKbrcContentMaskKey);
        if (!contentMask) {
            contentMask = [CAShapeLayer layer];
            contentMask.fillColor = [UIColor blackColor].CGColor;
            contentMask.fillRule = kCAFillRuleNonZero;
            objc_setAssociatedObject(thirdPartyContent,
                kKbrcContentMaskKey, contentMask,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CGRect cb = thirdPartyContent.bounds;
        contentMask.frame = cb;
        contentMask.path =
            FKbrcTopRoundedPath(cb, radius, 4000).CGPath;
        if (thirdPartyContent.layer.mask != contentMask)
            thirdPartyContent.layer.mask = contentMask;
    }
    // 旧版描边/阴影层(glow/highlight/hairline/rim)全部移除,
    // 不再叠顶部白描边与第二层圆角。
    for (CALayer *l in [glass.layer.sublayers copy]) {
        if ([l.name isEqualToString:@"kbrc.glow"] ||
            [l.name isEqualToString:@"kbrc.highlight"] ||
            [l.name isEqualToString:@"kbrc.hairline"] ||
            [l.name isEqualToString:@"kbrc.rim"])
            [l removeFromSuperlayer];
    }
    [CATransaction commit];
}
// CI #205 栈溢出根因:懒 hook 具体子类时,若子类只是继承
// UIInputSetHostView 的 layoutSubviews,class_addMethod 捕获的
// "orig" 是宿主链顶端 IMP(可能是 SquidExtender/其它 hook,
// 其 orig 又指回本函数),子类入口直达本函数后按类查 orig
// 再调链顶,形成 FKbrc<->Squid 互调无限递归。修:只懒 hook
// 自行覆写 layoutSubviews 的子类(继承者宿主 hook 已覆盖);
// 另加同 host 重入守卫兜底(super 回调/外来链成环/玻璃布局
// 同步触发 layout),重入时只补调宿主 orig 一次,不再查表。
static BOOL FKbrcOwnsLayoutSubviews(Class cls) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    BOOL own = NO;
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(list[i]) == @selector(layoutSubviews)) {
            own = YES;
            break;
        }
    if (list) free(list);
    return own;
}
static void FKbrcHostLayoutSubviews(id self, SEL _cmd) {
    // 同 host 重入栈(主线程 layout;thread-local 防跨线程误判)。
    static __thread void *inLayout[16];
    static __thread BOOL fallbackDone[16];
    static __thread int inLayoutDepth;
    for (int i = 0; i < inLayoutDepth; i++) {
        if (inLayout[i] != (__bridge void *)self) continue;
        if (!fallbackDone[i]) {
            fallbackDone[i] = YES;
            IMP hostOrig = gKbrcOrigHostLayout;
            if (hostOrig &&
                hostOrig != (IMP)FKbrcHostLayoutSubviews)
                ((void (*)(id, SEL))hostOrig)(self, _cmd);
        }
        return;
    }
    BOOL pushed = inLayoutDepth < 16;
    int slot = inLayoutDepth;
    if (pushed) {
        inLayout[slot] = (__bridge void *)self;
        fallbackDone[slot] = NO;
        inLayoutDepth++;
    }
    @try {
        // 按具体类找原 IMP(子类 override 时原 IMP 是子类自己的,
        // 不能共用基类槽,否则递归/漏调)。
        IMP orig = NULL;
        Class cls = [self class];
        while (cls && !orig) {
            NSValue *v = gKbrcLayoutOrigByClass[NSStringFromClass(cls)];
            if (v) orig = (IMP)[v pointerValue];
            cls = class_getSuperclass(cls);
        }
        if (!orig || orig == (IMP)FKbrcHostLayoutSubviews)
            orig = gKbrcOrigHostLayout;
        if (orig && orig != (IMP)FKbrcHostLayoutSubviews)
            ((void (*)(id, SEL))orig)(self, _cmd);
        if ([self isKindOfClass:[UIView class]]) {
            // 懒 hook 自行覆写的具体子类(不调 super 时基类
            // hook 触发不了);仅继承者不 hook,防 orig 链成环。
            Class concrete = [self class];
            Class hostClass = objc_getClass("UIInputSetHostView");
            if (hostClass && concrete != hostClass &&
                [concrete isSubclassOfClass:hostClass] &&
                FKbrcOwnsLayoutSubviews(concrete) &&
                !gKbrcLayoutOrigByClass[NSStringFromClass(concrete)] &&
                FSignatureMatches(concrete, @selector(layoutSubviews),
                                  @[@"v"])) {
                IMP subOrig = NULL;
                if (MMSwizzle(concrete, @selector(layoutSubviews),
                              (IMP)FKbrcHostLayoutSubviews, &subOrig) &&
                    subOrig &&
                    subOrig != (IMP)FKbrcHostLayoutSubviews) {
                    if (!gKbrcLayoutOrigByClass)
                        gKbrcLayoutOrigByClass =
                            [NSMutableDictionary dictionary];
                    gKbrcLayoutOrigByClass[NSStringFromClass(concrete)] =
                        [NSValue valueWithPointer:(void *)subOrig];
                }
            }
            FKbrcLayoutHost((UIView *)self);
        }
    } @finally {
        if (pushed) {
            inLayoutDepth--;
            inLayout[slot] = NULL;
            fallbackDone[slot] = NO;
        }
    }
}
// hook 晚装时已显示的键盘不会再走 layoutSubviews,主动扫窗口
// 里的 host 补一次布局(玻璃面板立即出现,不等下次弹键盘)。
static void FKbrcScanHosts(void) {
    if (!FOn(kFKbrc)) return;
    Class hostClass = objc_getClass("UIInputSetHostView");
    if (!hostClass) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray array];
    UIApplication *app = [UIApplication sharedApplication];
    for (UIWindow *window in app.windows) [stack addObject:window];
    for (UIScene *scene in app.connectedScenes)
        if ([scene isKindOfClass:[UIWindowScene class]])
            for (UIWindow *window in ((UIWindowScene *)scene).windows)
                if (![stack containsObject:window])
                    [stack addObject:window];
    NSUInteger visited = 0;
    while (stack.count && visited < 4096) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if ([view isKindOfClass:hostClass]) FKbrcLayoutHost(view);
        [stack addObjectsFromArray:view.subviews];
    }
}
static void FInstallKbrc(void) {
    // 关开关主动 restore 全部已改 host(不等下次 layoutSubviews;
    // hooks 未装时 hosts 为空,同样安全)。
    if (!FOn(kFKbrc))
        for (UIView *host in [gKbrcHosts allObjects])
            FKbrcRestoreHost(host);
    // 键盘类晚加载补装:宿主 ctor 后只重试 0.5/2/5s,首次弹
    // 键盘晚于重试期时两类尚不存在,此后无人再调 install,
    // KBRC 整段失效。原版两 hook 各自独立装、类不存在时
    // dispatch_async 下一轮重试;旧合并版要求两类齐才装,
    // 任一晚到都拖死另一个。现拆独立安装 + WillShow/DidShow
    // 补装(同 OledKeyboard 模式),DidShow 再扫已显示 host。
    static dispatch_once_t kbrcObserverOnce;
    dispatch_once(&kbrcObserverOnce, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserverForName:UIKeyboardWillShowNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(__unused NSNotification *note) {
                            MMGateReload();
                            FInstallKbrc();
                        }];
        [center addObserverForName:UIKeyboardDidShowNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(__unused NSNotification *note) {
                            MMGateReload();
                            FInstallKbrc();
                            FKbrcScanHosts();
                        }];
    });
    if (!gKbrcRadiusDone) {
        Class geometryClass = objc_getClass("UIKBRenderGeometry");
        if (geometryClass) {
            SEL sel = NSSelectorFromString(@"setRoundRectRadius:");
            // 完整签名校验:v@:d 逐 token 对上(返回/参数个数/类型),
            // 不只看首字符或是否含 d。ABI 不符判定后不再重试,
            // 防每次弹键盘刷日志;swizzle 失败则留待下次补装。
            if (FSignatureMatches(geometryClass, sel, @[@"v", @"d"]))
                gKbrcRadiusDone = MMSwizzle(geometryClass, sel,
                                (IMP)FKbrcSetRoundRectRadius,
                                &gKbrcOrigSetRadius);
            else {
                NSLog(@"[MM5F/KBRC] radius setter ABI mismatch; skipped.");
                gKbrcRadiusDone = YES;
            }
        }
    }
    if (!gKbrcHostDone) {
        Class hostClass = objc_getClass("UIInputSetHostView");
        if (hostClass &&
            [hostClass isSubclassOfClass:[UIView class]] &&
            FSignatureMatches(hostClass, @selector(layoutSubviews),
                              @[@"v"]))
            gKbrcHostDone = MMSwizzle(hostClass,
                            @selector(layoutSubviews),
                            (IMP)FKbrcHostLayoutSubviews,
                            &gKbrcOrigHostLayout);
    }
}

#pragma mark - 入口

void MMInstallBatch5F(void) {
    // 各 install 自行按进程分流与幂等;开关关时 hook 只走原 IMP
    // 并恢复已改状态(PopOut 隐窗/HUD、KBRC 拆玻璃/还原背景,
    // StoreID 主动移除行,Zone 回原 selected/glyph)。
    FInstallPopOut();
    FInstallStoreID();
    FInstallZone();
    FInstallKbrc();
}
