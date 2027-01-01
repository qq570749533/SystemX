// 系统军刀并入批次5B:KeyBar / LeftPan / ChoicyPatch。
// 接口约定(见 MergedMore.h):主开关默认关走 MMOnDefaultOff,数值走
// MMNumber(缺键=0),子开关默认开走 MMOn;私有类一律 objc_getClass
// 动态查找,hook 一律 MMSwizzle(类上无此方法时才 MMAddMethod 补
// delegate 方法);签名标量/结构体写准,不把标量写成 id。
// 本文件无 ctor:宿主须把本文件加入构建列表,并在 ctor 与
// prefschanged 回调里调用 MMInstallBatch5B()(幂等,可反复调)。
// hook 内实时判开关,所以即使宿主只在启动时调一次,开关/数值热
// 切换也会在下一次 layout/手势/specifiers 时生效;宿主在
// prefschanged 时再调一次则可立即扫一遍现有键盘视图做还原/拆除。
//
// 设置键:
//  KeyBar:      keyBarEnabled(默认关)
//               keyBarBottomGap(数值,默认 0;正值=键盘上移、底部
//                 留出 gap,即 transform.ty = 基线.ty - gap)
//               keyBarKeysOffset(数值,默认 0;正值=地球/听写键下移)
//               keyBarQuickActionsEnabled(默认开,MMOn)
//  LeftPan:     leftPanEnabled(默认关)
//               leftPanSensitivity(数值,默认 20;MMNumber 缺键=0,
//                 故 <=0 时按 20 处理,有效范围钳制 5~100)
//               leftPanDismissModalEnabled(默认开,MMOn)
//               leftPanGoHomeEnabled(默认开,MMOn)
//               leftPanHapticEnabled(默认关,MMOnDefaultOff;越阈值触觉)
//  ChoicyPatch: choicyPatchEnabled(默认关,仅 Preferences)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import "MergedMore.h"

void MMInstallBatch5B(void);

#pragma mark - 通用工具

static BOOL MM5BKeyBarOn(void) { return MMOnDefaultOff(@"keyBarEnabled"); }
static BOOL MM5BLeftPanOn(void) { return MMOnDefaultOff(@"leftPanEnabled"); }
static BOOL MM5BChoicyOn(void) { return MMOnDefaultOff(@"choicyPatchEnabled"); }

// jbroot 候选路径(仿 MergedMore.m):dladdr 推导当前 jbroot 优先,
// 其次 /var/jb、扫描残留 .jbroot-*、最后原路径。suffix 形如
// @"/var/mobile/Library/Preferences/xxx.plist"。
static NSArray<NSString *> *MM5BJBRootCandidates(NSString *suffix) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)MMInstallBatch5B, &info) && info.dli_fname) {
        NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                range:NSMakeRange(marker.location + 1,
                                  imagePath.length - marker.location - 1)];
            if (slash.location != NSNotFound)
                [paths addObject:[[imagePath substringToIndex:slash.location]
                                      stringByAppendingString:suffix]];
        }
    }
    [paths addObject:[@"/var/jb" stringByAppendingString:suffix]];
    NSArray<NSString *> *entries = [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application"
                           error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in entries) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [paths addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry]
            stringByAppendingString:suffix]];
    }
    [paths addObject:suffix];
    return paths;
}

// 幂等安装单个 hook:已装直接返回 YES;类/方法不存在返回 NO 供
// 宿主下次调用时重试(晚加载的私有类)。allowAdd=YES 时类上无此
// 方法则 MMAddMethod 新增(origOut 保持 NULL,hook 内须处理无 orig)。
static BOOL MM5BHook(Class cls, SEL sel, IMP imp, IMP *origOut,
                     BOOL allowAdd, const char *addTypes, BOOL *flag) {
    if (*flag) return YES;
    if (!cls || !sel || !imp) return NO;
    if (class_getInstanceMethod(cls, sel)) {
        if (!MMSwizzle(cls, sel, imp, origOut)) return NO;
    } else if (allowAdd && addTypes) {
        if (!MMAddMethod(cls, sel, imp, addTypes)) return NO;
    } else {
        return NO;
    }
    *flag = YES;
    return YES;
}

// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char MM5BReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL MM5BReturnsObject(id obj, SEL sel) {
    return MM5BReturnType(obj, sel) == '@';
}
static BOOL MM5BReturnsBool(id obj, SEL sel) {
    char t = MM5BReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id MM5BMsg(id obj, SEL sel) {
    if (!MM5BReturnsObject(obj, sel)) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}

#pragma mark - 1. KeyBar(键盘底栏:快捷栏 + 地球/听写键偏移 + 底部 gap)
// 全 UIKit app + SpringBoard 均装(不按 bundle 分流);键盘视图只在
// 键盘出现时存在,无键盘的进程装了 hook 也不会触发。

static IMP mm5bOrigDockLayout;    // UIKeyboardDockView layoutSubviews
static IMP mm5bOrigHostLayout;    // UIInputSetHostView layoutSubviews
static IMP mm5bOrigHostSetTransform; // UIInputSetHostView setTransform:
static BOOL mm5bDockLayoutInstalled, mm5bHostLayoutInstalled;
static BOOL mm5bHostSetTransformInstalled;

static char kMM5BKeyBaselineY;    // NSNumber:地球/听写键原始 frame.origin.y
static char kMM5BKeyLastY;        // NSNumber:上次由我们写入的 y
static char kMM5BHostBaseline;    // NSValue(CGAffineTransform):系统基线
static char kMM5BHostLast;        // NSValue:上次由我们写入的 transform
static char kMM5BHostRefreshing;  // NSNumber:该 host 正在 RefreshHost
static char kMM5BHostTransformDepth; // NSNumber:该 host 写 transform 深度
static const NSInteger kMM5BQuickBarTag = 0xab17;

// 地球/听写键识别:accessibility label/identifier 关键字(中英文,
// 含 identifier 常见写法 international/inputmode/voiceinput)。
// 表情键与地球键在 iPhone 上同为左下切换键,故一并匹配;若某系统
// 版本把表情键单独放出,它也会跟着偏移(风险见交付报告)。
static BOOL MM5BTextMatchesGlobeOrDictation(NSString *text) {
    if (!text.length) return NO;
    NSString *lower = text.lowercaseString;
    static NSArray<NSString *> *keywords;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keywords = @[@"globe", @"dictation", @"microphone",
                     @"next keyboard", @"switch keyboard", @"emoji",
                     @"international", @"inputmode", @"input-mode",
                     @"voiceinput", @"voice-input",
                     @"听写", @"地球", @"切换键盘", @"下一个键盘",
                     @"表情", @"语音输入"];
    });
    for (NSString *kw in keywords)
        if ([lower containsString:kw]) return YES;
    return NO;
}

// 只认 DockItem:类名含 DockItem 的视图才算候选键(收窄,防把
// 键盘区/工具栏里带 globe 等文案的普通按钮误偏移)。文案可能挂
// 在 DockItem 本身或其内层按钮上,故聚合整支 label/identifier。
static BOOL MM5BIsDockItem(UIView *view) {
    return [NSStringFromClass([view class]) containsString:@"DockItem"];
}
static BOOL MM5BDockItemMatches(UIView *view) {
    if (view.hidden || CGRectIsEmpty(view.bounds)) return NO;
    NSMutableString *text = [NSMutableString string];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (v.accessibilityLabel) {
            [text appendString:v.accessibilityLabel];
            [text appendString:@" "];
        }
        if (v.accessibilityIdentifier) {
            [text appendString:v.accessibilityIdentifier];
            [text appendString:@" "];
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return MM5BTextMatchesGlobeOrDictation(text);
}

// 收集 dock 内候选键:DockItem 且关键字命中,或曾被我们偏移过
// (有关联基线,关开关时即使 accessibility 文案变化也要能还原)。
// 不进快捷栏内部,不进已命中的 DockItem 内部(防父子双倍偏移)。
static void MM5BCollectKeys(UIView *view, NSMutableArray<UIView *> *out) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == kMM5BQuickBarTag) continue;
        if (objc_getAssociatedObject(sub, &kMM5BKeyBaselineY)) {
            [out addObject:sub];
            continue;
        }
        if (MM5BIsDockItem(sub)) {
            if (MM5BDockItemMatches(sub)) [out addObject:sub];
            continue; // DockItem 整支处理,不再深入找普通子按钮
        }
        MM5BCollectKeys(sub, out);
    }
}

// 按基线应用/还原单个键的 y 偏移,防叠加:当前 y 与上次写入值一致
// 说明系统没动过它,沿用旧基线;不一致说明系统重新布局给了新位置,
// 以当前 y 为新基线。offset=0 或关开关时写回基线。
static void MM5BApplyKeyOffset(UIView *key, double offset) {
    CGRect frame = key.frame;
    NSNumber *baselineNum =
        objc_getAssociatedObject(key, &kMM5BKeyBaselineY);
    NSNumber *lastNum = objc_getAssociatedObject(key, &kMM5BKeyLastY);
    double baseline;
    if (baselineNum && lastNum &&
        fabs(frame.origin.y - lastNum.doubleValue) < 0.5) {
        baseline = baselineNum.doubleValue;
    } else {
        baseline = frame.origin.y;
    }
    double target = baseline + offset;
    objc_setAssociatedObject(key, &kMM5BKeyBaselineY, @(baseline),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(key, &kMM5BKeyLastY, @(target),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (fabs(frame.origin.y - target) > 0.01) {
        frame.origin.y = (CGFloat)target;
        key.frame = frame;
    }
}

#pragma mark KeyBar 快捷栏(全选/复制/剪切/粘贴)

@interface MM5BQuickActionHandler : NSObject
@end
@implementation MM5BQuickActionHandler
+ (instancetype)sharedHandler {
    static MM5BQuickActionHandler *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ handler = [[MM5BQuickActionHandler alloc] init]; });
    return handler;
}
- (void)mm5b_quickAction:(UIButton *)sender {
    SEL action = NULL;
    switch (sender.tag) {
        case 0: action = @selector(selectAll:); break;
        case 1: action = @selector(copy:); break;
        case 2: action = @selector(cut:); break;
        case 3: action = @selector(paste:); break;
        default: return;
    }
    // to:nil 走第一响应者链,文本框/文本视图自行处理;无响应者时
    // sendAction 返回 NO,无副作用。粘贴可能触发系统粘贴授权提示,
    // 属系统行为。
    [[UIApplication sharedApplication] sendAction:action to:nil
                                             from:sender forEvent:nil];
}
@end

static UIView *MM5BBuildQuickBar(void) {
    UIView *bar = [[UIView alloc] initWithFrame:CGRectZero];
    bar.tag = kMM5BQuickBarTag;
    bar.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    bar.layer.cornerRadius = 10;
    bar.clipsToBounds = YES;
    NSArray<NSString *> *titles = @[@"全选", @"复制", @"剪切", @"粘贴"];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = (NSInteger)i;
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor labelColor]
                     forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:13];
        button.accessibilityLabel = titles[i];
        [button addTarget:[MM5BQuickActionHandler sharedHandler]
                   action:@selector(mm5b_quickAction:)
         forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:button];
    }
    return bar;
}

// dock 刷新:layoutSubviews orig 后调用,也供安装时全窗口扫描调用。
// 开:偏移地球/听写键 + 按子开关显示快捷栏;关:还原键 + 拆快捷栏。
static void MM5BRefreshDock(UIView *dock) {
    if (!dock) return;
    BOOL on = MM5BKeyBarOn();
    double offset = on ? MMNumber(@"keyBarKeysOffset") : 0;
    NSMutableArray<UIView *> *keys = [NSMutableArray array];
    MM5BCollectKeys(dock, keys);
    for (UIView *key in keys) MM5BApplyKeyOffset(key, offset);

    UIView *bar = [dock viewWithTag:kMM5BQuickBarTag];
    BOOL showBar = on && MMOn(@"keyBarQuickActionsEnabled");
    if (!showBar) {
        [bar removeFromSuperview];
        return;
    }
    if (!bar) {
        bar = MM5BBuildQuickBar();
        [dock addSubview:bar];
    }
    // 居中放 dock 中部,两侧给地球/听写键留位;高度不超 dock。
    CGFloat avail = dock.bounds.size.width - 120;
    CGFloat width = MIN(260, MAX(80, avail));
    CGFloat height = MIN(38, dock.bounds.size.height);
    if (height <= 0) height = 38;
    CGRect barFrame = CGRectMake((dock.bounds.size.width - width) / 2,
                                 (dock.bounds.size.height - height) / 2,
                                 width, height);
    if (!CGRectEqualToRect(bar.frame, barFrame)) bar.frame = barFrame;
    CGFloat buttonWidth = width / bar.subviews.count;
    for (NSUInteger i = 0; i < bar.subviews.count; i++) {
        CGRect buttonFrame =
            CGRectMake(buttonWidth * i, 0, buttonWidth, height);
        if (!CGRectEqualToRect(bar.subviews[i].frame, buttonFrame))
            bar.subviews[i].frame = buttonFrame;
    }
    if (dock.subviews.lastObject != bar) [dock bringSubviewToFront:bar];
}

static void MM5BDockLayoutSubviews(id self, SEL _cmd) {
    if (mm5bOrigDockLayout)
        ((void (*)(id, SEL))mm5bOrigDockLayout)(self, _cmd);
    MM5BRefreshDock((UIView *)self);
}

#pragma mark KeyBar 底部 gap(UIInputSetHostView transform)

// transform 递归旗:每 host 深度计数(非 BOOL,嵌套写入不误清
// 外层、跨 host 不误抑制)+每 host 刷新旗;均 @try/@finally 复位,
// 异常也不留卡死状态。我们写 transform 时 orig 可能同步回调
// setTransform:/layout,深度>0 时 setTransform 直通 orig、
// RefreshHost 直接返回,防递归叠加 gap。
static NSInteger MM5BHostTransformDepth(UIView *host) {
    return [objc_getAssociatedObject(host, &kMM5BHostTransformDepth)
        integerValue];
}
static void MM5BSetHostTransformDepth(UIView *host, NSInteger depth) {
    objc_setAssociatedObject(host, &kMM5BHostTransformDepth,
                             depth > 0 ? @(depth) : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// 由基线算目标 transform:开时 ty 减 gap(上移留底距),关时即基线。
static CGAffineTransform MM5BHostTargetTransform(CGAffineTransform baseline) {
    if (!MM5BKeyBarOn()) return baseline;
    double gap = MMNumber(@"keyBarBottomGap");
    baseline.ty -= (CGFloat)gap;
    return baseline;
}

static void MM5BHostWriteTransform(UIView *host, CGAffineTransform t) {
    objc_setAssociatedObject(host, &kMM5BHostLast,
                             [NSValue valueWithCGAffineTransform:t],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MM5BSetHostTransformDepth(host, MM5BHostTransformDepth(host) + 1);
    @try {
        if (mm5bOrigHostSetTransform)
            ((void (*)(id, SEL, CGAffineTransform))
                 mm5bOrigHostSetTransform)
                (host, @selector(setTransform:), t);
        else
            host.transform = t;
    } @finally {
        MM5BSetHostTransformDepth(host,
                                  MM5BHostTransformDepth(host) - 1);
    }
}

// host 刷新:当前 transform 与上次写入一致则沿用旧基线,否则当前
// 即系统新给的基线;再写回目标值。关开关时目标=基线,即还原。
// 递归中(我们写 transform 触发的 layout)或同 host 已在刷新时
// 直接返回,防重入叠加。
static void MM5BRefreshHost(UIView *host) {
    if (!host || MM5BHostTransformDepth(host) > 0) return;
    if (objc_getAssociatedObject(host, &kMM5BHostRefreshing)) return;
    objc_setAssociatedObject(host, &kMM5BHostRefreshing, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NSValue *baselineVal =
            objc_getAssociatedObject(host, &kMM5BHostBaseline);
        NSValue *lastVal = objc_getAssociatedObject(host, &kMM5BHostLast);
        CGAffineTransform current = host.transform;
        CGAffineTransform baseline;
        if (baselineVal && lastVal &&
            CGAffineTransformEqualToTransform(
                current, lastVal.CGAffineTransformValue)) {
            baseline = baselineVal.CGAffineTransformValue;
        } else {
            baseline = current;
        }
        objc_setAssociatedObject(
            host, &kMM5BHostBaseline,
            [NSValue valueWithCGAffineTransform:baseline],
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGAffineTransform target = MM5BHostTargetTransform(baseline);
        if (!CGAffineTransformEqualToTransform(current, target))
            MM5BHostWriteTransform(host, target);
        else
            objc_setAssociatedObject(
                host, &kMM5BHostLast,
                [NSValue valueWithCGAffineTransform:target],
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } @finally {
        objc_setAssociatedObject(host, &kMM5BHostRefreshing, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void MM5BHostLayoutSubviews(id self, SEL _cmd) {
    if (mm5bOrigHostLayout)
        ((void (*)(id, SEL))mm5bOrigHostLayout)(self, _cmd);
    MM5BRefreshHost((UIView *)self);
}

// 系统每次给 host 设 transform 都经此:入参即新基线(除非入参恰是
// 我们上次写入值的回声,此时沿用旧基线防叠加),写出目标值。
// 递归旗计数>0(我们自己的写入回调进来)时直通 orig,不再改写。
static void MM5BHostSetTransform(id self, SEL _cmd, CGAffineTransform t) {
    UIView *host = (UIView *)self;
    if (MM5BHostTransformDepth(host) > 0) {
        if (mm5bOrigHostSetTransform)
            ((void (*)(id, SEL, CGAffineTransform))
                 mm5bOrigHostSetTransform)(self, _cmd, t);
        return;
    }
    NSValue *baselineVal = objc_getAssociatedObject(host, &kMM5BHostBaseline);
    NSValue *lastVal = objc_getAssociatedObject(host, &kMM5BHostLast);
    CGAffineTransform baseline;
    if (baselineVal && lastVal &&
        CGAffineTransformEqualToTransform(t, lastVal.CGAffineTransformValue))
        baseline = baselineVal.CGAffineTransformValue;
    else
        baseline = t;
    objc_setAssociatedObject(host, &kMM5BHostBaseline,
                             [NSValue valueWithCGAffineTransform:baseline],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MM5BHostWriteTransform(host, MM5BHostTargetTransform(baseline));
}

static void MM5BInstallKeyBar(void) {
    Class dock = objc_getClass("UIKeyboardDockView");
    MM5BHook(dock, @selector(layoutSubviews), (IMP)MM5BDockLayoutSubviews,
             &mm5bOrigDockLayout, NO, NULL, &mm5bDockLayoutInstalled);
    Class host = objc_getClass("UIInputSetHostView");
    MM5BHook(host, @selector(layoutSubviews), (IMP)MM5BHostLayoutSubviews,
             &mm5bOrigHostLayout, NO, NULL, &mm5bHostLayoutInstalled);
    MM5BHook(host, @selector(setTransform:), (IMP)MM5BHostSetTransform,
             &mm5bOrigHostSetTransform, NO, NULL,
             &mm5bHostSetTransformInstalled);
}

// 安装/开关切换时扫现有窗口:键盘正显示时立即应用或还原,不必等
// 下一次 layout。先收集再处理,避免遍历中改视图树。
static void MM5BSweepKeyboardViews(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(),
                       ^{ MM5BSweepKeyboardViews(); });
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (!app || app.windows.count == 0) return;
    Class dockCls = objc_getClass("UIKeyboardDockView");
    Class hostCls = objc_getClass("UIInputSetHostView");
    if (!dockCls && !hostCls) return;
    NSMutableArray<UIView *> *docks = [NSMutableArray array];
    NSMutableArray<UIView *> *hosts = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray array];
    @try {
        for (UIScene *scene in
             [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            [stack addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    } @catch (__unused NSException *e) { return; }
    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (dockCls && [view isKindOfClass:dockCls]) [docks addObject:view];
        if (hostCls && [view isKindOfClass:hostCls]) [hosts addObject:view];
        [stack addObjectsFromArray:view.subviews];
    }
    for (UIView *dock in docks) MM5BRefreshDock(dock);
    for (UIView *host in hosts) MM5BRefreshHost(host);
}

#pragma mark - 2. LeftPan(左边缘右滑:返回 / 关弹窗 / 回桌面)
// 在 _UINavigationInteractiveTransition(导航交互返回的驱动对象,
// 同时是 interactivePopGestureRecognizer 的 delegate/target)上:
// init 时给导航视图加一个 pan 手势,target/delegate 都是 transition
// 本身;shouldReceiveTouch 只收左边缘 sensitivity 内的触摸;
// shouldBegin 判定 pop/dismiss/home;handleNavigationTransition:
// 中 pop 走 orig(系统交互返回动画),dismiss/home 自绘指示器跟随,
// 松手超阈值才 dismiss / suspend。简化点:不做弹窗视图跟随位移、
// 不做百分比驱动的 dismiss 动画,只做指示器 + 阈值触发。

static IMP mm5bOrigNavInit;       // initWithViewController:animator:
static IMP mm5bOrigShouldReceive; // gestureRecognizer:shouldReceiveTouch:
static IMP mm5bOrigShouldBegin;   // gestureRecognizerShouldBegin:
static IMP mm5bOrigSimultaneous;  // gestureRecognizer:shouldRecognizeSimultaneously...
static IMP mm5bOrigHandleNav;     // handleNavigationTransition:
static BOOL mm5bNavInitInstalled, mm5bShouldReceiveInstalled;
static BOOL mm5bShouldBeginInstalled, mm5bSimultaneousInstalled;
static BOOL mm5bHandleNavInstalled;

static char kMM5BOurPan;      // transition -> 我们加的 pan(强引用)
static char kMM5BPanMode;     // pan -> NSNumber 模式
static char kMM5BIndicator;   // pan -> 指示器 UIView(强引用)
static char kMM5BCrossed;     // pan -> NSNumber 是否已越阈值(触觉一次)

typedef NS_ENUM(NSInteger, MM5BPanMode) {
    MM5BPanModeNone = 0,
    MM5BPanModePop,
    MM5BPanModeDismiss,
    MM5BPanModeHome,
};

static BOOL MM5BLeftPanExcluded(void) {
    NSString *bundleID = MMBundleID();
    static NSSet<NSString *> *excluded;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        excluded = [NSSet setWithArray:@[
            @"com.apple.springboard",   // 桌面本身无导航返回语义
            @"com.apple.camera",        // 相机左滑有系统手势
            @"com.apple.Spotlight",     // 聚焦搜索
            @"com.apple.spotlight",
            @"com.apple.InCallService", // 通话界面
            @"com.apple.ScreenshotServicesService",
        ]];
    });
    if ([excluded containsObject:bundleID]) return YES;
    NSString *path = [NSBundle mainBundle].bundlePath ?: @"";
    if ([path hasSuffix:@".appex"] ||
        [path containsString:@".appex/"] ||
        [path containsString:@"/PlugIns/"])
        return YES; // appex 进程不装
    return NO;
}

static double MM5BLeftPanSensitivity(void) {
    double v = MMNumber(@"leftPanSensitivity");
    if (v <= 0) v = 20; // 缺键=0,按默认 20
    return MIN(100, MAX(5, v));
}

static BOOL MM5BIsOurPan(UIGestureRecognizer *gesture) {
    return gesture &&
        [objc_getAssociatedObject(gesture, &kMM5BPanMode) isKindOfClass:
            [NSNumber class]];
}

// 由手势所在视图沿响应链找导航控制器;找不到再看窗口根控制器。
static UINavigationController *MM5BNavForGesture(
        UIGestureRecognizer *gesture) {
    UIResponder *responder = gesture.view;
    while (responder) {
        if ([responder isKindOfClass:[UINavigationController class]])
            return (UINavigationController *)responder;
        responder = responder.nextResponder;
    }
    UIViewController *root = gesture.view.window.rootViewController;
    if ([root isKindOfClass:[UINavigationController class]])
        return (UINavigationController *)root;
    if ([root isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected =
            ((UITabBarController *)root).selectedViewController;
        if ([selected isKindOfClass:[UINavigationController class]])
            return (UINavigationController *)selected;
    }
    return nil;
}

// 模式判定:栈深>1 优先 pop;否则是弹窗且允许关弹窗则 dismiss;
// 否则允许回桌面则 home;都不允许返回 None(手势不开始)。
static MM5BPanMode MM5BDecidePanMode(UINavigationController *nav) {
    if (!nav || nav.transitionCoordinator) return MM5BPanModeNone;
    if (nav.viewControllers.count > 1) return MM5BPanModePop;
    if (MMOn(@"leftPanDismissModalEnabled") &&
        nav.presentingViewController)
        return MM5BPanModeDismiss;
    if (MMOn(@"leftPanGoHomeEnabled")) return MM5BPanModeHome;
    return MM5BPanModeNone;
}

static id MM5BNavTransitionInit(id self, SEL _cmd, id viewController,
                                id animator) {
    id result = self;
    if (mm5bOrigNavInit)
        result = ((id (*)(id, SEL, id, id))mm5bOrigNavInit)
            (self, _cmd, viewController, animator);
    if (!result || MM5BLeftPanExcluded()) return result;
    // viewController 通常是 UINavigationController;兼容普通 VC。
    UIView *targetView = nil;
    if ([viewController isKindOfClass:[UIViewController class]])
        targetView = ((UIViewController *)viewController).view;
    if (!targetView) return result;
    UIPanGestureRecognizer *pan =
        objc_getAssociatedObject(result, &kMM5BOurPan);
    if (pan && pan.view == targetView) return result; // 已加过,幂等
    [pan.view removeGestureRecognizer:pan];
    pan = [[UIPanGestureRecognizer alloc]
        initWithTarget:result
                action:NSSelectorFromString(@"handleNavigationTransition:")];
    pan.delegate = (id<UIGestureRecognizerDelegate>)result;
    pan.maximumNumberOfTouches = 1;
    // 标记为我们的手势(模式先置 None,shouldBegin 时再判定);
    // delegate/handle hook 靠此标记与系统边缘手势区分。
    objc_setAssociatedObject(pan, &kMM5BPanMode, @(MM5BPanModeNone),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [targetView addGestureRecognizer:pan];
    objc_setAssociatedObject(result, &kMM5BOurPan, pan,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

static BOOL MM5BShouldReceiveTouch(id self, SEL _cmd,
                                   UIGestureRecognizer *gesture,
                                   UITouch *touch) {
    if (!MM5BIsOurPan(gesture)) {
        if (mm5bOrigShouldReceive)
            return ((BOOL (*)(id, SEL, UIGestureRecognizer *, UITouch *))
                        mm5bOrigShouldReceive)(self, _cmd, gesture, touch);
        return YES;
    }
    if (!MM5BLeftPanOn() || MM5BLeftPanExcluded()) return NO;
    if ([touch.view isKindOfClass:[UISlider class]]) return NO;
    CGPoint point = [touch locationInView:gesture.view];
    return point.x >= 0 && point.x < MM5BLeftPanSensitivity();
}

static BOOL MM5BShouldBegin(id self, SEL _cmd,
                            UIGestureRecognizer *gesture) {
    if (!MM5BIsOurPan(gesture)) {
        if (mm5bOrigShouldBegin)
            return ((BOOL (*)(id, SEL, UIGestureRecognizer *))
                        mm5bOrigShouldBegin)(self, _cmd, gesture);
        return YES;
    }
    if (!MM5BLeftPanOn() || MM5BLeftPanExcluded()) return NO;
    // 只认向右的横向滑动,避免与纵向滚动抢手势。
    CGPoint velocity = [(UIPanGestureRecognizer *)gesture
        velocityInView:gesture.view];
    if (velocity.x <= 0 || fabs(velocity.x) < fabs(velocity.y))
        return NO;
    MM5BPanMode mode = MM5BDecidePanMode(MM5BNavForGesture(gesture));
    objc_setAssociatedObject(gesture, &kMM5BPanMode, @(mode),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return mode != MM5BPanModeNone;
}

static BOOL MM5BSimultaneous(id self, SEL _cmd,
                             UIGestureRecognizer *gesture,
                             UIGestureRecognizer *other) {
    if (MM5BIsOurPan(gesture) || MM5BIsOurPan(other)) return NO;
    if (mm5bOrigSimultaneous)
        return ((BOOL (*)(id, SEL, UIGestureRecognizer *,
                          UIGestureRecognizer *))mm5bOrigSimultaneous)
            (self, _cmd, gesture, other);
    return NO;
}

#pragma mark LeftPan 指示器(dismiss/home)

static CGFloat MM5BPanThreshold(UIView *view) {
    CGFloat width = view.window ? view.window.bounds.size.width
                                : view.bounds.size.width;
    return MAX(70, MIN(120, width * 0.25));
}

static UIView *MM5BMakeIndicator(void) {
    UIView *indicator = [[UIView alloc]
        initWithFrame:CGRectMake(0, 0, 46, 46)];
    indicator.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    indicator.layer.cornerRadius = 23;
    indicator.userInteractionEnabled = NO;
    UILabel *label = [[UILabel alloc] initWithFrame:indicator.bounds];
    label.text = @"›";
    label.textColor = [UIColor whiteColor];
    label.font = [UIFont systemFontOfSize:30 weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    [indicator addSubview:label];
    return indicator;
}

static void MM5BRemoveIndicator(UIGestureRecognizer *gesture, BOOL animated) {
    UIView *indicator = objc_getAssociatedObject(gesture, &kMM5BIndicator);
    objc_setAssociatedObject(gesture, &kMM5BIndicator, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(gesture, &kMM5BCrossed, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!indicator) return;
    if (animated) {
        [UIView animateWithDuration:0.2 animations:^{
            indicator.alpha = 0;
        } completion:^(__unused BOOL finished) {
            [indicator removeFromSuperview];
        }];
    } else {
        [indicator removeFromSuperview];
    }
}

static void MM5BHandleDismissOrHome(UIPanGestureRecognizer *pan,
                                    MM5BPanMode mode) {
    UIView *view = pan.view;
    if (!view) return;
    CGFloat tx = [pan translationInView:view].x;
    CGFloat threshold = MM5BPanThreshold(view);
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            UIView *host = view.window ?: view;
            UIView *indicator = MM5BMakeIndicator();
            CGPoint point = [pan locationInView:host];
            indicator.center = CGPointMake(24, point.y);
            indicator.alpha = 0;
            [host addSubview:indicator];
            objc_setAssociatedObject(pan, &kMM5BIndicator, indicator,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            break;
        }
        case UIGestureRecognizerStateChanged: {
            UIView *indicator =
                objc_getAssociatedObject(pan, &kMM5BIndicator);
            if (!indicator) break;
            CGFloat progress = MAX(0, MIN(1, tx / threshold));
            CGPoint center = indicator.center;
            center.x = 24 + MAX(0, tx) * 0.6; // 跟随但带阻尼感
            indicator.center = center;
            indicator.alpha = 0.25 + 0.75 * progress;
            BOOL crossed = tx >= threshold;
            indicator.backgroundColor = crossed
                ? [UIColor colorWithRed:0.2 green:0.6 blue:1 alpha:0.85]
                : [UIColor colorWithWhite:0 alpha:0.45];
            CGFloat scale = crossed ? 1.15 : 1.0;
            indicator.transform = CGAffineTransformMakeScale(scale, scale);
            NSNumber *wasCrossed =
                objc_getAssociatedObject(pan, &kMM5BCrossed);
            if (crossed && !wasCrossed.boolValue &&
                MMOnDefaultOff(@"leftPanHapticEnabled")) {
                // 触觉默认关,开 leftPanHapticEnabled 才震。
                UIImpactFeedbackGenerator *feedback =
                    [[UIImpactFeedbackGenerator alloc]
                        initWithStyle:UIImpactFeedbackStyleLight];
                [feedback impactOccurred];
            }
            objc_setAssociatedObject(pan, &kMM5BCrossed, @(crossed),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            break;
        }
        case UIGestureRecognizerStateEnded: {
            CGFloat velocityX = [pan velocityInView:view].x;
            BOOL commit = tx >= threshold ||
                          (tx >= 40 && velocityX > 800);
            MM5BRemoveIndicator(pan, YES);
            if (!commit || !MM5BLeftPanOn()) break;
            if (mode == MM5BPanModeDismiss) {
                UINavigationController *nav = MM5BNavForGesture(pan);
                [nav dismissViewControllerAnimated:YES completion:nil];
            } else if (mode == MM5BPanModeHome) {
                // UIApplication 私有 suspend:挂起回桌面。动态判
                // responds,不硬引用私有方法;不存在则什么都不做。
                UIApplication *app = [UIApplication sharedApplication];
                SEL suspend = NSSelectorFromString(@"suspend");
                if ([app respondsToSelector:suspend])
                    ((void (*)(id, SEL))objc_msgSend)(app, suspend);
            }
            break;
        }
        default: // Cancelled / Failed
            MM5BRemoveIndicator(pan, YES);
            break;
    }
}

static void MM5BHandleNavigationTransition(id self, SEL _cmd,
                                           UIPanGestureRecognizer *pan) {
    if (!MM5BIsOurPan(pan)) { // 系统边缘手势:原样走 orig
        if (mm5bOrigHandleNav)
            ((void (*)(id, SEL, UIPanGestureRecognizer *))mm5bOrigHandleNav)
                (self, _cmd, pan);
        return;
    }
    MM5BPanMode mode = (MM5BPanMode)
        [objc_getAssociatedObject(pan, &kMM5BPanMode) integerValue];
    if (mode == MM5BPanModeNone)
        mode = MM5BDecidePanMode(MM5BNavForGesture(pan));
    if (mode == MM5BPanModePop) {
        if (mm5bOrigHandleNav) {
            // pop 走 orig:系统用我们的 pan 的 translation/velocity
            // 驱动交互返回动画。
            ((void (*)(id, SEL, UIPanGestureRecognizer *))mm5bOrigHandleNav)
                (self, _cmd, pan);
        } else if (pan.state == UIGestureRecognizerStateEnded) {
            // orig 缺失兜底:松手直接 pop(无交互动画)。
            [MM5BNavForGesture(pan) popViewControllerAnimated:YES];
        }
        return;
    }
    if (mode == MM5BPanModeDismiss || mode == MM5BPanModeHome) {
        MM5BHandleDismissOrHome(pan, mode);
        return;
    }
    MM5BRemoveIndicator(pan, NO);
}

static void MM5BInstallLeftPan(void) {
    if (MM5BLeftPanExcluded()) return;
    Class cls = objc_getClass("_UINavigationInteractiveTransition");
    if (!cls) return; // 类不存在不装,宿主下次调用再试
    MM5BHook(cls, NSSelectorFromString(@"initWithViewController:animator:"),
             (IMP)MM5BNavTransitionInit, &mm5bOrigNavInit, NO, NULL,
             &mm5bNavInitInstalled);
    // delegate 方法类上可能没有:有则 swizzle 保 orig,无则新增。
    // 新增时 BOOL 返回 encoding 用 'B'(现代 runtime),不用 'c'。
    MM5BHook(cls, @selector(gestureRecognizer:shouldReceiveTouch:),
             (IMP)MM5BShouldReceiveTouch, &mm5bOrigShouldReceive, YES,
             "B@:@@", &mm5bShouldReceiveInstalled);
    MM5BHook(cls, @selector(gestureRecognizerShouldBegin:),
             (IMP)MM5BShouldBegin, &mm5bOrigShouldBegin, YES, "B@:@",
             &mm5bShouldBeginInstalled);
    MM5BHook(cls,
             @selector(gestureRecognizer:
                       shouldRecognizeSimultaneouslyWithGestureRecognizer:),
             (IMP)MM5BSimultaneous, &mm5bOrigSimultaneous, YES, "B@:@@",
             &mm5bSimultaneousInstalled);
    MM5BHook(cls, NSSelectorFromString(@"handleNavigationTransition:"),
             (IMP)MM5BHandleNavigationTransition, &mm5bOrigHandleNav, YES,
             "v@:@", &mm5bHandleNavInstalled);
}

#pragma mark - 3. ChoicyPatch(Choicy 列表已设置置顶,仅 Preferences)
// hook Choicy 两个列表控制器的 specifiers:orig 后按偏好文件判定
// 每个条目是否已设置,已设置置顶并生成「已设置 / 未设置」两个
// section;viewWillAppear: 时 reload,使从子页改完设置返回列表
// 立即按新状态重排。类不存在不装;Choicy 的 PreferenceBundle
// 晚加载时靠 NSBundleDidLoadNotification 重试。
// configured 判定收窄:仅 tweakInjectionDisabled,或
// (customTweakConfigurationEnabled 且 overwriteGlobal* 且
// globalDenied* 列表非空)才算已设置;只开 custom 开关本身
// (Choicy 打开子页就可能写 custom=1)不算。
// 注:不缓存进程/应用列表——orig specifiers 已构建好列表,我们只
// 重排其结果;偏好文件每次 specifiers 时现读。分组时条目保持
// orig 相对顺序(不另行字母排序),原 group 的 footerText 尽量
// 保留到重排后的末组上。

static IMP mm5bOrigAppSpecifiers;    // CHPApplicationListSubcontrollerController
static IMP mm5bOrigDaemonSpecifiers; // CHPDaemonListController
static IMP mm5bOrigAppViewWillAppear, mm5bOrigDaemonViewWillAppear;
static BOOL mm5bAppSpecifiersInstalled, mm5bDaemonSpecifiersInstalled;
static BOOL mm5bAppViewWillAppearInstalled;
static BOOL mm5bDaemonViewWillAppearInstalled;

static BOOL MM5BChoicyEntryBool(NSDictionary *entry,
                                NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id value = entry[key];
        if ([value isKindOfClass:[NSNumber class]] && [value boolValue])
            return YES;
        if ([value isKindOfClass:[NSString class]] &&
            ([value isEqualToString:@"1"] ||
             [[value lowercaseString] isEqualToString:@"true"]))
            return YES;
    }
    return NO;
}
static BOOL MM5BChoicyValueNonEmpty(id value) {
    if ([value isKindOfClass:[NSArray class]] ||
        [value isKindOfClass:[NSDictionary class]] ||
        [value isKindOfClass:[NSSet class]])
        return [value count] > 0;
    if ([value isKindOfClass:[NSString class]])
        return [value length] > 0;
    return NO;
}
// globalDenied* 非空:先看条目自身,再看偏好顶层及顶层嵌套的
// global* 字典(不同 Choicy 版本键名略有差异,认 global+denied
// 组合键,不认条目的普通 deniedTweaks,免把 custom 名单算进来)。
static BOOL MM5BChoicyGlobalDeniedNonEmpty(NSDictionary *prefs,
                                           NSDictionary *entry) {
    NSArray<NSString *> *keys = @[@"globalDenied",
                                  @"globalDeniedTweaks",
                                  @"globalDeniedList",
                                  @"globalTweakConfigurationDeniedTweaks",
                                  @"globalTweakConfigurationDeniedList"];
    for (NSString *key in keys)
        if (MM5BChoicyValueNonEmpty(entry[key])) return YES;
    for (NSString *key in keys)
        if (MM5BChoicyValueNonEmpty(prefs[key])) return YES;
    for (id value in prefs.allValues) {
        if (![value isKindOfClass:[NSDictionary class]]) continue;
        for (NSString *key in keys)
            if (MM5BChoicyValueNonEmpty(value[key])) return YES;
    }
    return NO;
}

// 读 jbroot Preferences/com.opa334.choicyprefs.plist 并取出已设置
// 标识集合:app 列表看 appSettings,daemon 列表看 daemonSettings。
static NSSet<NSString *> *MM5BChoicyConfiguredIDs(BOOL daemon) {
    NSDictionary *prefs = nil;
    for (NSString *path in MM5BJBRootCandidates(
             @"/var/mobile/Library/Preferences/"
             @"com.opa334.choicyprefs.plist")) {
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([dict isKindOfClass:[NSDictionary class]]) {
            prefs = dict;
            break;
        }
    }
    if (!prefs) return [NSSet set];
    NSDictionary *settings = prefs[daemon ? @"daemonSettings"
                                          : @"appSettings"];
    if (![settings isKindOfClass:[NSDictionary class]])
        return [NSSet set];
    NSMutableSet<NSString *> *configured = [NSMutableSet set];
    for (NSString *identifier in settings) {
        NSDictionary *entry = settings[identifier];
        if (![entry isKindOfClass:[NSDictionary class]] ||
            ![identifier isKindOfClass:[NSString class]])
            continue;
        BOOL disabled = MM5BChoicyEntryBool(
            entry, @[@"tweakInjectionDisabled"]);
        BOOL custom = MM5BChoicyEntryBool(
            entry, @[@"customTweakConfigurationEnabled"]);
        BOOL overwrite = MM5BChoicyEntryBool(
            entry, @[@"overwriteGlobalConfiguration",
                     @"overwriteGlobalTweakConfiguration",
                     @"customTweakConfigurationOverwriteGlobal",
                     @"overwriteGlobalConfig"]);
        BOOL isConfigured = disabled ||
            (custom && overwrite &&
             MM5BChoicyGlobalDeniedNonEmpty(prefs, entry));
        if (isConfigured) [configured addObject:identifier];
    }
    return configured;
}

// specifier 的标识只认 Choicy 实际写入 properties 的三键:
// applicationIdentifier(app)/ pluginIdentifier(插件)/
// executablePath(daemon);三键皆无时才退到 specifier identifier。
// 不再拿 name/label 等显示文案猜,防同名误命中。
static BOOL MM5BSpecifierIsConfigured(id specifier,
                                      NSSet<NSString *> *configured) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    id properties = MM5BMsg(specifier, @selector(properties));
    if ([properties isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in @[@"applicationIdentifier",
                                @"pluginIdentifier",
                                @"executablePath"]) {
            id value = properties[key];
            if ([value isKindOfClass:[NSString class]] &&
                [value length])
                [candidates addObject:value];
        }
    }
    if (!candidates.count) {
        id identifier = MM5BMsg(specifier, @selector(identifier));
        if ([identifier isKindOfClass:[NSString class]])
            [candidates addObject:identifier];
    }
    for (NSString *candidate in candidates)
        if ([configured containsObject:candidate]) return YES;
    return NO;
}

static BOOL MM5BSpecifierIsGroup(id specifier) {
    SEL sel = NSSelectorFromString(@"cellType");
    if (![specifier respondsToSelector:sel]) return NO;
    // PSSpecifier cellType:PSGroupCell == 0。
    NSInteger cellType =
        ((NSInteger (*)(id, SEL))objc_msgSend)(specifier, sel);
    return cellType == 0;
}

static id MM5BMakeGroupSpecifier(NSString *name, NSString *identifier) {
    Class cls = objc_getClass("PSSpecifier");
    if (!cls) return nil;
    id specifier = nil;
    SEL groupSel = NSSelectorFromString(@"groupSpecifierWithName:");
    if ([cls respondsToSelector:groupSel]) {
        specifier = ((id (*)(id, SEL, NSString *))objc_msgSend)
            (cls, groupSel, name);
    } else {
        SEL prefSel = NSSelectorFromString(
            @"preferenceSpecifierNamed:target:set:get:detail:cell:edit:");
        if ([cls respondsToSelector:prefSel])
            specifier = ((id (*)(id, SEL, NSString *, id, SEL, SEL, Class,
                                 NSInteger, Class))objc_msgSend)
                (cls, prefSel, name, nil, NULL, NULL, Nil, 0, Nil);
    }
    if (specifier &&
        [specifier respondsToSelector:@selector(setIdentifier:)])
        ((void (*)(id, SEL, NSString *))objc_msgSend)
            (specifier, @selector(setIdentifier:), identifier);
    return specifier;
}

// 把原 group 的 footerText 挂到重排后的组上尽量保留。
static void MM5BSetGroupFooter(id group, NSString *footer) {
    if (!group || !footer.length) return;
    SEL sel = NSSelectorFromString(@"setProperty:forKey:");
    if ([group respondsToSelector:sel]) {
        ((void (*)(id, SEL, id, NSString *))objc_msgSend)(
            group, sel, footer, @"footerText");
        return;
    }
    id properties = MM5BMsg(group, @selector(properties));
    if ([properties isKindOfClass:[NSMutableDictionary class]])
        properties[@"footerText"] = footer;
}

static id MM5BChoicySpecifiers(id self, SEL _cmd) {
    BOOL daemon = [NSStringFromClass([self class])
        containsString:@"Daemon"];
    IMP orig = daemon ? mm5bOrigDaemonSpecifiers : mm5bOrigAppSpecifiers;
    if (!orig) orig = daemon ? mm5bOrigAppSpecifiers
                             : mm5bOrigDaemonSpecifiers;
    id result = orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
    if (!MM5BChoicyOn() || ![result isKindOfClass:[NSArray class]])
        return result;
    NSSet<NSString *> *configured = MM5BChoicyConfiguredIDs(daemon);
    if (!configured.count) return result; // 无已设置项,保持原样

    NSMutableArray *configuredSpecs = [NSMutableArray array];
    NSMutableArray *otherSpecs = [NSMutableArray array];
    NSMutableArray<NSString *> *footers = [NSMutableArray array];
    for (id specifier in (NSArray *)result) {
        // 剥掉原有 group(含我们上次生成的,防重复调用叠加 section),
        // 但收走其 footerText;其余条目保持 orig 相对顺序分入两组
        // (排序尽量沿用 orig,不另行重排)。
        if (MM5BSpecifierIsGroup(specifier)) {
            id properties = MM5BMsg(specifier, @selector(properties));
            id footer = [properties isKindOfClass:[NSDictionary class]]
                ? properties[@"footerText"] : nil;
            if ([footer isKindOfClass:[NSString class]] &&
                [footer length] && ![footers containsObject:footer])
                [footers addObject:footer];
            continue;
        }
        if (MM5BSpecifierIsConfigured(specifier, configured))
            [configuredSpecs addObject:specifier];
        else
            [otherSpecs addObject:specifier];
    }
    if (!configuredSpecs.count) return result;

    NSMutableArray *reordered = [NSMutableArray array];
    id configuredGroup = MM5BMakeGroupSpecifier(@"已设置",
                                                @"mm5b-choicy-configured");
    if (configuredGroup) [reordered addObject:configuredGroup];
    [reordered addObjectsFromArray:configuredSpecs];
    id lastGroup = configuredGroup;
    if (otherSpecs.count) {
        id otherGroup = MM5BMakeGroupSpecifier(@"未设置",
                                               @"mm5b-choicy-unconfigured");
        if (otherGroup) {
            [reordered addObject:otherGroup];
            lastGroup = otherGroup;
        }
        [reordered addObjectsFromArray:otherSpecs];
    }
    if (footers.count)
        MM5BSetGroupFooter(lastGroup,
                           [footers componentsJoinedByString:@"\n"]);
    return reordered;
}

// 返回列表时 reload:从子页改完 Choicy 设置 pop 回来,viewWillAppear
// 后 reloadSpecifiers(无则 reload)重新走 specifiers 重排。
static void MM5BChoicyViewWillAppear(id self, SEL _cmd, BOOL animated) {
    BOOL daemon = [NSStringFromClass([self class])
        containsString:@"Daemon"];
    IMP orig = daemon ? mm5bOrigDaemonViewWillAppear
                      : mm5bOrigAppViewWillAppear;
    if (!orig) orig = daemon ? mm5bOrigAppViewWillAppear
                             : mm5bOrigDaemonViewWillAppear;
    if (orig)
        ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    if (!MM5BChoicyOn()) return;
    SEL reloadSel = NSSelectorFromString(@"reloadSpecifiers");
    if (![self respondsToSelector:reloadSel])
        reloadSel = NSSelectorFromString(@"reload");
    if ([self respondsToSelector:reloadSel])
        ((void (*)(id, SEL))objc_msgSend)(self, reloadSel);
}

static void MM5BInstallChoicyPatch(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.Preferences"]) return;
    // Choicy bundle 晚加载:监听 bundle 加载后重试安装(只注册一次)。
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MMInstallBatch5B();
                    }];
    });
    Class appCls = objc_getClass("CHPApplicationListSubcontrollerController");
    if (appCls) {
        MM5BHook(appCls, @selector(specifiers),
                 (IMP)MM5BChoicySpecifiers, &mm5bOrigAppSpecifiers, NO,
                 NULL, &mm5bAppSpecifiersInstalled);
        MM5BHook(appCls, @selector(viewWillAppear:),
                 (IMP)MM5BChoicyViewWillAppear,
                 &mm5bOrigAppViewWillAppear, NO, NULL,
                 &mm5bAppViewWillAppearInstalled);
    }
    Class daemonCls = objc_getClass("CHPDaemonListController");
    if (daemonCls) {
        MM5BHook(daemonCls, @selector(specifiers),
                 (IMP)MM5BChoicySpecifiers, &mm5bOrigDaemonSpecifiers, NO,
                 NULL, &mm5bDaemonSpecifiersInstalled);
        MM5BHook(daemonCls, @selector(viewWillAppear:),
                 (IMP)MM5BChoicyViewWillAppear,
                 &mm5bOrigDaemonViewWillAppear, NO, NULL,
                 &mm5bDaemonViewWillAppearInstalled);
    }
}

#pragma mark - 入口

// 幂等:各 hook 有独立安装标志,类晚加载时靠宿主反复调用补装;
// gate 关时 hook 仍装但走原逻辑/还原,以便热开关。无 ctor。
void MMInstallBatch5B(void) {
    MMGateInit();
    MM5BInstallKeyBar();     // 全 UIKit app + SpringBoard
    MM5BInstallLeftPan();    // 内部排除 SpringBoard/appex/Camera 等
    MM5BInstallChoicyPatch(); // 内部仅 Preferences
    MM5BSweepKeyboardViews(); // 键盘正显示时立即应用/还原
}
