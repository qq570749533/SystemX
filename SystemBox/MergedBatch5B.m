// Batch5B 并入实现(按原包二进制逐钩子逆向对齐):
//  KeyBar 1.1(com.dao.keybar)/ LeftPan 2.0-2(com.25mao.leftpan)/
//  ChoicyPatch 0.0.2(com.crctdd.choicy-patch)。
// 主开关默认关 MMOnDefaultOff,关恢复原生;子开关默认开 MMOn;
// 数值 MMNumber(缺键 0,自理默认)。私有类 objc_getClass 动态查找,
// hook MMSwizzle(类上无方法时 MMAddMethod 补 delegate/属性方法),
// 标量/结构体签名写准,不把标量写 id,无裸 KVC,无 ctor 建 UIKit。
// 设置键:
//  KeyBar: keyBarEnabled(关) keyBarBottomGap(0,正=键盘上移留底距)
//          keyBarKeysOffset(0,正=地球/听写键下移)
//          keyBarQuickActionsEnabled(默认开)
//  LeftPan: leftPanEnabled 单开关(返回/关弹窗/回桌面全含,
//          触发宽度固定 20) leftPanHapticEnabled(关)
//  ChoicyPatch: choicyPatchEnabled(关,仅 Preferences)
// 注:LeftPan 原包是「右边缘向左滑」返回/关弹窗/回桌面(shouldReceive
// 查距右边缘<=sensitivity、shouldBegin 查 vx<=0),非左边缘右滑;
// 设置页文案不在本文件可改范围。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import <sys/sysctl.h>
#import "MergedMore.h"

void MMInstallBatch5B(void);

#pragma mark - 通用工具

// 合并单开关:只留键盘快捷按钮 keyBarQuickActionsEnabled(默认开)
static BOOL MM5BKeyBarOn(void) { return MMOn(@"keyBarQuickActionsEnabled"); }
static BOOL MM5BLeftPanOn(void) { return MMOnDefaultOff(@"leftPanEnabled"); }
static BOOL MM5BChoicyOn(void) { return MMOnDefaultOff(@"choicyPatchEnabled"); }

// jbroot 候选路径:suffix 形如 @"/var/mobile/Library/Preferences/x"。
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
static NSString *MM5BJBRootPath(NSString *suffix) {
    // 取第一个存在的候选;都不存在时返回原路径(写缓存时用)。
    for (NSString *path in MM5BJBRootCandidates(suffix))
        if ([[NSFileManager defaultManager] fileExistsAtPath:path])
            return path;
    return suffix;
}

// 幂等安装单个 hook:已装返回 YES;类/方法不存在返回 NO 供重试。
// allowAdd 时类上无此方法则 MMAddMethod 新增(orig 保持 NULL)。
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

// 安全读 id 属性:返回类型确认为 '@' 才读。
static id MM5BMsg(id obj, SEL sel) {
    if (!obj || !sel) return nil;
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

#pragma mark - 1. KeyBar
// 原包 filter Bundles springboard/UIKit/TextInput(宿主 plist 缺
// TextInput,本文件不可改;键盘在 app/SpringBoard 进程内主路径可达),
// 无主开关(注入即生效),偏好 BottomGap/KeysOffset(double 缺键 0)、
// QuickActionsEnabled(缺键 YES)。3 钩子:
//  UIKeyboardDockView layoutSubviews:orig 后刷地球/听写键+快捷栏
//  UIInputSetHostView layoutSubviews:orig 后 apply BottomGap
//  UIInputSetHostView setTransform::基线/基线-gap 识别,其它系统
//    transform 置 watchdog 截止=now+0.8s 不抢动画
// 另:CADisplayLink watchdog(30fps,弱表 host,截止后重 apply)、
// UIKeyboardDidShow/DidChangeFrame 通知全窗口扫 dock 刷新。
// 本实现以 keyBarEnabled 为主开关:关时 gap/offset 按 0 还原、
// 快捷栏拆除,watchdog 只做还原不抢原生。

static IMP mm5bOrigDockLayout, mm5bOrigHostLayout, mm5bOrigHostSetTransform;
static BOOL mm5bDockLayoutInstalled, mm5bHostLayoutInstalled;
static BOOL mm5bHostSetTransformInstalled;
static char kMM5BHostBaseline;   // NSValue(CGAffineTransform) 首存基线
static char kMM5BKeyBaseline;    // NSValue(CGRect) DockItem 基线 frame
static char kMM5BKeyLastOffset;  // NSNumber 上次应用 offset
static const NSInteger kMM5BQuickBarTag = 0xab17;

static double MM5BBottomGap(void) {
    return 0; // 滑条已删,固定原版 0
}
static double MM5BKeysOffset(void) {
    return 0; // 滑条已删,固定原版 0
}

// transform 近似相等(原包:abcd 差<0.0001,tx/ty 差<0.25)。
static BOOL MM5BTransformApprox(CGAffineTransform a, CGAffineTransform b) {
    return fabs(a.a - b.a) < 0.0001 && fabs(a.b - b.b) < 0.0001 &&
           fabs(a.c - b.c) < 0.0001 && fabs(a.d - b.d) < 0.0001 &&
           fabs(a.tx - b.tx) < 0.25 && fabs(a.ty - b.ty) < 0.25;
}

static NSHashTable<UIView *> *MM5BKeyBarHosts(void) {
    static NSHashTable<UIView *> *hosts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        hosts = [NSHashTable weakObjectsHashTable];
    });
    return hosts;
}
static NSTimeInterval mm5bKeyBarDeadline; // watchdog 截止(media time)
static CADisplayLink *mm5bKeyBarDisplayLink;

static void MM5BApplyBottomGap(UIView *host);
@interface MM5BKeyBarWatchdog : NSObject
+ (instancetype)shared;
- (void)mm5b_tick:(CADisplayLink *)link;
@end
@implementation MM5BKeyBarWatchdog
+ (instancetype)shared {
    static MM5BKeyBarWatchdog *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[MM5BKeyBarWatchdog alloc] init]; });
    return shared;
}
- (void)mm5b_tick:(CADisplayLink *)link {
    NSHashTable<UIView *> *hosts = MM5BKeyBarHosts();
    if (hosts.count == 0) { // 原包:无 host 自行 invalidate
        [link invalidate];
        if (mm5bKeyBarDisplayLink == link) mm5bKeyBarDisplayLink = nil;
        return;
    }
    if (CACurrentMediaTime() < mm5bKeyBarDeadline) return;
    for (UIView *host in hosts.allObjects)
        if (host.window) MM5BApplyBottomGap(host);
}
@end

// 原包 applyBottomGap:登记弱表+确保 displayLink;基线首存不更新;
// 当前 abcd 与基线差>=0.0001 不 apply;目标=基线 ty-gap,当前近似
// 目标则不动;否则 CATransaction 禁动画 setTransform:(经 hook,
// hook 识别为基线-gap 不延截止)。
static void MM5BApplyBottomGap(UIView *host) {
    if (!host) return;
    @try {
        [MM5BKeyBarHosts() addObject:host];
        if (!mm5bKeyBarDisplayLink) {
            CADisplayLink *link = [CADisplayLink
                displayLinkWithTarget:[MM5BKeyBarWatchdog shared]
                             selector:@selector(mm5b_tick:)];
            link.preferredFramesPerSecond = 30;
            [link addToRunLoop:[NSRunLoop mainRunLoop]
                       forMode:NSRunLoopCommonModes];
            mm5bKeyBarDisplayLink = link;
        }
        NSValue *baselineVal =
            objc_getAssociatedObject(host, &kMM5BHostBaseline);
        CGAffineTransform baseline;
        if (baselineVal) {
            baseline = baselineVal.CGAffineTransformValue;
        } else {
            baseline = host.transform;
            objc_setAssociatedObject(
                host, &kMM5BHostBaseline,
                [NSValue valueWithCGAffineTransform:baseline],
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CGAffineTransform current = host.transform;
        if (fabs(current.a - baseline.a) >= 0.0001 ||
            fabs(current.b - baseline.b) >= 0.0001 ||
            fabs(current.c - baseline.c) >= 0.0001 ||
            fabs(current.d - baseline.d) >= 0.0001)
            return;
        CGAffineTransform target = baseline;
        target.ty -= (CGFloat)MM5BBottomGap();
        if (MM5BTransformApprox(current, target)) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        host.transform = target;
        [CATransaction commit];
    } @catch (__unused NSException *e) {
    }
}

// setTransform: 钩子(原包):gap==0 且无基线直通;入参近似基线 ->
// 改为基线-gap;入参近似基线-gap 直通;其它入参(系统动画中)置
// 截止 now+0.8 后直通,watchdog 到期再 apply。关开关 gap=0:
// 入参近似基线时写基线(还原),其余直通。
static void MM5BHostSetTransform(id self, SEL _cmd, CGAffineTransform t) {
    UIView *host = (UIView *)self;
    CGAffineTransform out = t;
    @try {
        double gap = MM5BBottomGap();
        NSValue *baselineVal =
            objc_getAssociatedObject(host, &kMM5BHostBaseline);
        if (!(gap == 0 && !baselineVal) && baselineVal) {
            CGAffineTransform baseline =
                baselineVal.CGAffineTransformValue;
            CGAffineTransform shifted = baseline;
            shifted.ty -= (CGFloat)gap;
            if (MM5BTransformApprox(t, baseline)) {
                out = shifted;
            } else if (!MM5BTransformApprox(t, shifted)) {
                mm5bKeyBarDeadline = CACurrentMediaTime() + 0.8;
            }
        }
    } @catch (__unused NSException *e) {
        out = t;
    }
    if (mm5bOrigHostSetTransform)
        ((void (*)(id, SEL, CGAffineTransform))mm5bOrigHostSetTransform)
            (self, _cmd, out);
}

// 祖先文本(原包):自身及全部 superview 的类名+accessibilityLabel+
// accessibilityIdentifier,空格连接转小写。
static NSString *MM5BAncestryText(UIView *view) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (UIView *v = view; v; v = v.superview) {
        [parts addObject:NSStringFromClass([v class])];
        if (v.accessibilityLabel.length)
            [parts addObject:v.accessibilityLabel];
        if (v.accessibilityIdentifier.length)
            [parts addObject:v.accessibilityIdentifier];
    }
    return [[parts componentsJoinedByString:@" "] lowercaseString];
}

// 地球/听写键刷新(原包):先找 host/container 祖先 apply gap;
// dock 直接子视图中类名含 DockItem 者按 minX 排序;地球判定
// 文本含 globe/international/inputmode 或(>1 个且为首个),听写
// 含 dictation/microphone/voiceinput 或(>1 个且为末个);命中者
// offset=KeysOffset 否则 0;基线 frame+上次 offset 容差 0.25 判定
// 是否沿用基线;目标 frame=基线 y+offset,不等才写。
static void MM5BRefreshKeys(UIView *dock) {
    if (!dock) return;
    @try {
        UIView *host = nil, *container = nil;
        for (UIView *v = dock.superview; v; v = v.superview) {
            NSString *name = NSStringFromClass([v class]);
            if ([name containsString:@"UIInputSetHostView"]) {
                host = v;
                break;
            }
            if (!container &&
                [name containsString:@"UIInputSetContainerView"])
                container = v;
        }
        MM5BApplyBottomGap(host ?: container);

        NSMutableArray<UIView *> *items = [NSMutableArray array];
        for (UIView *sub in dock.subviews)
            if ([NSStringFromClass([sub class]) containsString:@"DockItem"])
                [items addObject:sub];
        [items sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
            CGFloat ax = CGRectGetMinX(a.frame), bx = CGRectGetMinX(b.frame);
            return ax < bx ? NSOrderedAscending
                 : ax > bx ? NSOrderedDescending : NSOrderedSame;
        }];
        double offset = MM5BKeysOffset();
        for (UIView *item in items) {
            NSString *text = MM5BAncestryText(item);
            BOOL globe = [text containsString:@"globe"] ||
                         [text containsString:@"international"] ||
                         [text containsString:@"inputmode"] ||
                         (items.count > 1 && item == items.firstObject);
            BOOL dictation = [text containsString:@"dictation"] ||
                             [text containsString:@"microphone"] ||
                             [text containsString:@"voiceinput"] ||
                             (items.count > 1 && item == items.lastObject);
            double applied = (globe || dictation) ? offset : 0;
            CGRect current = item.frame;
            NSValue *baselineVal =
                objc_getAssociatedObject(item, &kMM5BKeyBaseline);
            NSNumber *lastVal =
                objc_getAssociatedObject(item, &kMM5BKeyLastOffset);
            CGRect baseline;
            if (baselineVal && lastVal) {
                CGRect stored = baselineVal.CGRectValue;
                if (fabs(current.origin.x - stored.origin.x) < 0.25 &&
                    fabs(current.size.width - stored.size.width) < 0.25 &&
                    fabs(current.size.height - stored.size.height) < 0.25 &&
                    fabs(current.origin.y -
                         (stored.origin.y + lastVal.doubleValue)) < 0.25)
                    baseline = stored;
                else
                    baseline = current;
            } else {
                baseline = current;
            }
            objc_setAssociatedObject(item, &kMM5BKeyBaseline,
                                     [NSValue valueWithCGRect:baseline],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGRect target = baseline;
            target.origin.y += (CGFloat)applied;
            if (!CGRectEqualToRect(current, target)) item.frame = target;
            objc_setAssociatedObject(item, &kMM5BKeyLastOffset, @(applied),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } @catch (__unused NSException *e) {
    }
}

#pragma mark KeyBar 快捷栏

@interface MM5BQuickButton : UIButton
@property (nonatomic, copy) NSString *mm5bAction;
@end
@implementation MM5BQuickButton
@end

@interface MM5BQuickTapHandler : NSObject {
    dispatch_block_t _pendingLongPress;
    BOOL _longPressFired;
}
+ (instancetype)shared;
- (void)mm5b_buttonTapped:(MM5BQuickButton *)button;
- (void)mm5b_buttonTouchDown:(MM5BQuickButton *)button;
- (void)mm5b_buttonTouchLifted:(MM5BQuickButton *)button;
- (void)mm5b_buttonTouchBroken:(MM5BQuickButton *)button;
@end
@implementation MM5BQuickTapHandler
+ (instancetype)shared {
    static MM5BQuickTapHandler *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[MM5BQuickTapHandler alloc] init]; });
    return shared;
}
- (void)mm5b_cancelPendingLongPress {
    if (_pendingLongPress) {
        dispatch_block_cancel(_pendingLongPress);
        _pendingLongPress = nil;
    }
}
- (void)mm5b_buttonTapped:(MM5BQuickButton *)button {
    if (_longPressFired) { // 长按已触发,吞掉这次 tap(原包)
        _longPressFired = NO;
        return;
    }
    if (!button.mm5bAction.length) return;
    static UIImpactFeedbackGenerator *lightGen;
    static dispatch_once_t lightOnce;
    dispatch_once(&lightOnce, ^{
        lightGen = [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleLight];
        [lightGen prepare];
    });
    [lightGen impactOccurred];
    [lightGen prepare];
    [[UIApplication sharedApplication]
        sendAction:NSSelectorFromString(button.mm5bAction) to:nil
              from:self forEvent:nil];
}
- (void)mm5b_buttonTouchDown:(MM5BQuickButton *)button {
    _longPressFired = NO;
    [self mm5b_cancelPendingLongPress];
    __weak MM5BQuickTapHandler *weakSelf = self;
    __weak MM5BQuickButton *weakButton = button;
    dispatch_block_t block = dispatch_block_create(0, ^{
        MM5BQuickTapHandler *strongSelf = weakSelf;
        if (!strongSelf || !weakButton) return;
        strongSelf->_longPressFired = YES;
        [strongSelf mm5b_longPressFiredForButton:weakButton];
    });
    _pendingLongPress = block;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), block);
}
- (void)mm5b_buttonTouchLifted:(MM5BQuickButton *)button {
    [self mm5b_cancelPendingLongPress];
}
- (void)mm5b_buttonTouchBroken:(MM5BQuickButton *)button {
    // 原包空实现。
}
- (void)mm5b_longPressFiredForButton:(MM5BQuickButton *)button {
    static UIImpactFeedbackGenerator *mediumGen;
    static dispatch_once_t mediumOnce;
    dispatch_once(&mediumOnce, ^{
        mediumGen = [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleMedium];
        [mediumGen prepare];
    });
    [mediumGen impactOccurred];
    [mediumGen prepare];
    [self mm5b_dismissKeyboard];
}
// 原包 dismiss:收集 app.windows+scene windows,找 _firstResponder
// resign;UIKeyboardImpl sharedInstance _dismissKeyboard;sendAction
// 兜底;各 window endEditing:YES。
- (void)mm5b_dismissKeyboard {
    // 原版 either/or:dismissKeyboard 优先,成功直接返回;
    // 兜底 resign -> sendAction -> endEditing,任一 YES 即停。
    Class keyboardImpl = objc_getClass("UIKeyboardImpl");
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    SEL dismissSel = NSSelectorFromString(@"dismissKeyboard");
    if (keyboardImpl && [keyboardImpl respondsToSelector:sharedSel]) {
        id impl = MM5BMsg(keyboardImpl, sharedSel);
        if ([impl respondsToSelector:dismissSel]) {
            ((void (*)(id, SEL))objc_msgSend)(impl, dismissSel);
            return;
        }
    }
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    [windows addObjectsFromArray:app.windows];
    for (UIScene *scene in app.connectedScenes)
        if ([scene isKindOfClass:[UIWindowScene class]])
            [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    SEL firstResponderSel = NSSelectorFromString(@"_firstResponder");
    for (UIWindow *window in windows) {
        if ([window respondsToSelector:firstResponderSel]) {
            id responder = MM5BMsg(window, firstResponderSel);
            if ([responder respondsToSelector:
                    @selector(resignFirstResponder)] &&
                [responder resignFirstResponder])
                return;
        }
    }
    if ([app sendAction:@selector(resignFirstResponder) to:nil
                   from:self forEvent:nil])
        return;
    for (UIWindow *window in windows)
        if ([window endEditing:YES]) return;
}
@end

static UIColor *MM5BDynamicWhite(CGFloat lightWhite, CGFloat lightAlpha,
                                 CGFloat darkWhite, CGFloat darkAlpha) {
    return [UIColor colorWithDynamicProvider:^UIColor *(
                        UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:darkWhite alpha:darkAlpha]
            : [UIColor colorWithWhite:lightWhite alpha:lightAlpha];
    }];
}

// 内层 rect(原包):item bounds 转 dock 坐标;只要当前视图恰一个
// 子视图就下钻并重转,返回最终 rect。
static CGRect MM5BInnerRect(UIView *item, UIView *dock) {
    UIView *current = item;
    CGRect rect = [current convertRect:current.bounds toView:dock];
    while (current.subviews.count == 1) {
        current = current.subviews.firstObject;
        rect = [current convertRect:current.bounds toView:dock];
    }
    return rect;
}

// 快捷栏刷新(原包):tag 0xab17 查找;QuickActions 关(或主开关关)
// 拆除;不存在则建(透明底,zPosition 1000,四钮 全选/复制/剪切/
// 粘贴 -> selectAll:/copy:/cut:/paste:,系统钮,动态色,13pt
// Medium,exclusiveTouch,四种 control event);每次刷新钮边框
// 0.5+动态边框色;布局在左右 DockItem 之间(见下),缺一侧时
// 宽 216 高 36 贴左钮右侧/左上角且不排钮。
static void MM5BRefreshQuickBar(UIView *dock) {
    if (!dock) return;
    @try {
        UIView *bar = [dock viewWithTag:kMM5BQuickBarTag];
        BOOL show = MM5BKeyBarOn();
        if (!show) {
            [bar removeFromSuperview];
            return;
        }
        UIView *leftmost = nil, *rightmost = nil;
        for (UIView *sub in dock.subviews) {
            if (sub.tag == kMM5BQuickBarTag) continue;
            if (![NSStringFromClass([sub class])
                    containsString:@"DockItem"])
                continue;
            if (!leftmost ||
                CGRectGetMinX(sub.frame) < CGRectGetMinX(leftmost.frame))
                leftmost = sub;
            if (!rightmost ||
                CGRectGetMaxX(sub.frame) > CGRectGetMaxX(rightmost.frame))
                rightmost = sub;
        }
        if (!bar) {
            bar = [[UIView alloc] initWithFrame:CGRectZero];
            bar.tag = kMM5BQuickBarTag;
            bar.backgroundColor = nil;
            bar.layer.zPosition = 1000;
            NSArray<NSArray<NSString *> *> *defs = @[
                @[@"全选", @"selectAll:"], @[@"复制", @"copy:"],
                @[@"剪切", @"cut:"], @[@"粘贴", @"paste:"]];
            for (NSArray<NSString *> *def in defs) {
                MM5BQuickButton *button =
                    [MM5BQuickButton buttonWithType:UIButtonTypeSystem];
                [button setTitle:def[0] forState:UIControlStateNormal];
                [button setTitleColor:MM5BDynamicWhite(0.25, 0.95,
                                                       0.85, 0.95)
                             forState:UIControlStateNormal];
                button.backgroundColor =
                    MM5BDynamicWhite(0.0, 0.10, 1.0, 0.16);
                button.titleLabel.font =
                    [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
                button.exclusiveTouch = YES;
                button.mm5bAction = def[1];
                MM5BQuickTapHandler *handler =
                    [MM5BQuickTapHandler shared];
                [button addTarget:handler
                           action:@selector(mm5b_buttonTapped:)
                 forControlEvents:UIControlEventTouchUpInside];
                [button addTarget:handler
                           action:@selector(mm5b_buttonTouchDown:)
                 forControlEvents:UIControlEventTouchDown];
                // 原包事件值 0xc0 / 0x120。
                [button addTarget:handler
                           action:@selector(mm5b_buttonTouchLifted:)
                 forControlEvents:UIControlEventTouchUpInside |
                                  UIControlEventTouchUpOutside];
                [button addTarget:handler
                           action:@selector(mm5b_buttonTouchBroken:)
                 forControlEvents:UIControlEventTouchDragExit |
                                  UIControlEventTouchCancel];
                [bar addSubview:button];
            }
            [dock addSubview:bar];
        }
        UIColor *border = MM5BDynamicWhite(1.0, 0.5, 1.0, 0.25);
        UIColor *resolved =
            [border resolvedColorWithTraitCollection:dock.traitCollection];
        for (UIView *sub in bar.subviews)
            if ([sub isKindOfClass:[MM5BQuickButton class]]) {
                sub.layer.borderWidth = 0.5;
                sub.layer.borderColor = resolved.CGColor;
            }
        if (leftmost && rightmost) {
            CGRect leftInner = MM5BInnerRect(leftmost, dock);
            CGRect rightInner = MM5BInnerRect(rightmost, dock);
            CGFloat midY = (CGRectGetMidY(leftInner) +
                            CGRectGetMidY(rightInner)) / 2;
            CGFloat buttonWidth = floor(
                (CGRectGetMinX(rightmost.frame) -
                 CGRectGetMaxX(leftmost.frame) - 40) * 0.25);
            if (buttonWidth < 44) buttonWidth = 44;
            CGRect barFrame = CGRectMake(
                CGRectGetMaxX(leftmost.frame) + 8, midY - 22,
                24 + 4 * buttonWidth, 36);
            if (!CGRectEqualToRect(bar.frame, barFrame))
                bar.frame = barFrame;
            NSUInteger i = 0;
            for (UIView *sub in bar.subviews) {
                if (![sub isKindOfClass:[MM5BQuickButton class]]) continue;
                CGRect frame = CGRectMake(i * (buttonWidth + 8), 3,
                                          buttonWidth, 30);
                if (!CGRectEqualToRect(sub.frame, frame)) {
                    sub.frame = frame;
                    sub.layer.cornerRadius = 15;
                }
                i++;
            }
        } else {
            CGFloat x = 8, y = dock.bounds.size.height - 48;
            if (leftmost) {
                x = CGRectGetMaxX(leftmost.frame) + 8;
                y = CGRectGetMidY(MM5BInnerRect(leftmost, dock)) - 22;
            }
            CGRect barFrame = CGRectMake(x, y, 216, 36);
            if (!CGRectEqualToRect(bar.frame, barFrame))
                bar.frame = barFrame;
        }
    } @catch (__unused NSException *e) {
    }
}

static void MM5BRefreshDock(UIView *dock) {
    MM5BRefreshKeys(dock);
    MM5BRefreshQuickBar(dock);
}
static void MM5BDockLayoutSubviews(id self, SEL _cmd) {
    if (mm5bOrigDockLayout)
        ((void (*)(id, SEL))mm5bOrigDockLayout)(self, _cmd);
    MM5BRefreshDock((UIView *)self);
}
static void MM5BHostLayoutSubviews(id self, SEL _cmd) {
    if (mm5bOrigHostLayout)
        ((void (*)(id, SEL))mm5bOrigHostLayout)(self, _cmd);
    MM5BApplyBottomGap((UIView *)self);
}

// 全窗口扫 dock(原包:键盘通知/reload 时;app.windows + scene
// windows,递归找类名含 UIKeyboardDockView 者刷 keys+bar)。
static void MM5BSweepDocksInView(UIView *view) {
    if ([NSStringFromClass([view class])
            containsString:@"UIKeyboardDockView"])
        MM5BRefreshDock(view);
    for (UIView *sub in view.subviews) MM5BSweepDocksInView(sub);
}
static void MM5BSweepKeyboardViews(void) {
    if (!MM5BKeyBarOn()) return; // 关时禁全窗口递归扫描(微信视图树大)
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(),
                       ^{ MM5BSweepKeyboardViews(); });
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;
    for (UIWindow *window in app.windows) MM5BSweepDocksInView(window);
    for (UIScene *scene in app.connectedScenes)
        if ([scene isKindOfClass:[UIWindowScene class]])
            for (UIWindow *window in ((UIWindowScene *)scene).windows)
                MM5BSweepDocksInView(window);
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
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        for (NSString *name in @[UIKeyboardDidShowNotification,
                                 UIKeyboardDidChangeFrameNotification])
            [center addObserverForName:name object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(__unused NSNotification *note) {
                                dispatch_async(dispatch_get_main_queue(),
                                               ^{ MM5BSweepKeyboardViews(); });
                            }];
    });
}

#pragma mark - 2. LeftPan(右边缘向左滑:返回/关弹窗/回桌面)
// 原包 filter Bundles com.apple.UIKit;ctor 进程门控:argv0 父目录
// 扩展名 appex 直接退;进程名在排除表(AdSheet/CoreAuthUI/
// InCallService/MessagesNotificationViewService/PassbookUIService/
// ScreenshotServicesService/Spotlight/Camera/StoreKitUIService)或
// 路径含 .appex/、进程名含 fileprovider(小写)、SpringBoard、
// 路径不含 /Application/ 与 /Applications/ 者不装。偏好 enabled
// (缺键 NO)、filterMode+selectedApplications(装 iff filterMode ==
// 选中含本 bundle;宿主无此二键,按不滤处理)、sensitivity(0->20)、
// dismissModalEnabled/goHomeEnabled/hapticFeedbackEnabled(缺键 NO;
// 宿主子开关默认开,见报告)、hapticFeedbackStrength(0..2)。
// 钩子:_UINavigationInteractiveTransition initWithViewController:
// animator: / handleNavigationTransition: /
// gestureRecognizerShouldBegin: / gestureRecognizer:
// shouldReceiveTouch:(MSHook)+ 新增 shouldBeRequiredToFailBy /
// shouldRecognizeSimultaneously(同 IMP 逻辑)+ UIView 新增属性
// screenDismissPanGestureRecognizer(关联对象存取)+
// UINavigationController _finishInteractiveTransition:
// transitionContext:(orig 后震动)。
// 全局状态:mode(0 pop/1 dismiss/2 home)+ weak nav + 指示器。

static IMP mm5bOrigNavInit, mm5bOrigHandleNav, mm5bOrigShouldBegin;
static IMP mm5bOrigShouldReceive, mm5bOrigFinishInteractive;
static BOOL mm5bNavInitInstalled, mm5bHandleNavInstalled;
static BOOL mm5bShouldBeginInstalled, mm5bShouldReceiveInstalled;
static BOOL mm5bShouldFailInstalled, mm5bSimultaneousInstalled;
static BOOL mm5bFinishInteractiveInstalled;
static BOOL mm5bPanPropertyInstalled;
static char kMM5BDismissPanKey; // UIView 关联:screenDismissPan
static NSInteger mm5bPanMode;   // 0 pop / 1 dismiss / 2 home
static __weak UINavigationController *mm5bPanNav;
static UIView *mm5bPanIndicator;
static NSInteger mm5bPanIndicatorMode;

static BOOL MM5BLeftPanProcessAllowed(void) {
    static BOOL allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NSProcessInfo processInfo].arguments.firstObject
            ?: @"";
        NSString *name = path.lastPathComponent ?: @"";
        NSString *parentExt =
            path.stringByDeletingLastPathComponent.pathExtension ?: @"";
        if ([parentExt isEqualToString:@"appex"]) { allowed = NO; return; }
        static NSSet<NSString *> *excluded;
        excluded = [NSSet setWithArray:@[
            @"AdSheet", @"CoreAuthUI", @"InCallService",
            @"MessagesNotificationViewService", @"PassbookUIService",
            @"ScreenshotServicesService", @"Spotlight", @"Camera",
            @"StoreKitUIService"]];
        if ([excluded containsObject:name] ||
            [path containsString:@".appex/"] ||
            [name.lowercaseString containsString:@"fileprovider"] ||
            [name isEqualToString:@"SpringBoard"] ||
            (![path containsString:@"/Application/"] &&
             ![path containsString:@"/Applications/"])) {
            allowed = NO;
            return;
        }
        allowed = YES;
    });
    return allowed;
}

static double MM5BLeftPanSensitivity(void) {
    return 20; // 合并单开关后固定原版默认 20,不再调节
}

// UIView screenDismissPanGestureRecognizer 属性(原包关联对象,
// RETAIN_NONATOMIC)。
static id MM5BGetDismissPan(id self, SEL _cmd) {
    return objc_getAssociatedObject(self, &kMM5BDismissPanKey);
}
static void MM5BSetDismissPan(id self, SEL _cmd, id pan) {
    objc_setAssociatedObject(self, &kMM5BDismissPanKey, pan,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static UIPanGestureRecognizer *MM5BDismissPanOf(UIView *view) {
    return view ? objc_getAssociatedObject(view, &kMM5BDismissPanKey)
                : nil;
}
static BOOL MM5BIsOurPan(UIGestureRecognizer *gesture) {
    return gesture && MM5BDismissPanOf(gesture.view) == gesture;
}

// init(原包):orig 后,取 screenEdgePanGestureRecognizer.view,
// 无则取 viewController.view;该 view 无 screenDismissPan 时新建
// UIPanGestureRecognizer(target=self,action=handleNavigation
// Transition:),存入 view 属性,delegate=self,addGestureRecognizer。
// 已有则不动。主开关关时仍加(原包 enabled 在 ctor 门控;此处靠
// shouldReceive/shouldBegin 关时拒绝,恢复原生)。
static id MM5BNavTransitionInit(id self, SEL _cmd, id viewController,
                                id animator) {
    id result = mm5bOrigNavInit
        ? ((id (*)(id, SEL, id, id))mm5bOrigNavInit)
              (self, _cmd, viewController, animator)
        : self;
    if (!result) return result;
    @try {
        UIView *targetView = nil;
        id edge = MM5BMsg(result,
                          NSSelectorFromString(
                              @"screenEdgePanGestureRecognizer"));
        if ([edge isKindOfClass:[UIGestureRecognizer class]])
            targetView = ((UIGestureRecognizer *)edge).view;
        if (!targetView &&
            [viewController isKindOfClass:[UIViewController class]])
            targetView = ((UIViewController *)viewController).view;
        if (!targetView || MM5BDismissPanOf(targetView)) return result;
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
            initWithTarget:result
                    action:NSSelectorFromString(
                               @"handleNavigationTransition:")];
        MM5BSetDismissPan(targetView, NULL, pan);
        pan.delegate = (id<UIGestureRecognizerDelegate>)result;
        [targetView addGestureRecognizer:pan];
    } @catch (__unused NSException *e) {
    }
    return result;
}

// shouldReceiveTouch(原包):非我们的 pan 走 orig;我们的 pan:
// touch.view 是 UISlider -> NO;layoutDirection 为 3/4 -> NO;
// 距右边缘(screenWidth - locationInView:nil.x) <= sensitivity
// 才走 orig(即收),否则 NO。
static BOOL MM5BShouldReceiveTouch(id self, SEL _cmd,
                                   UIGestureRecognizer *gesture,
                                   UITouch *touch) {
    if (!MM5BIsOurPan(gesture)) {
        if (mm5bOrigShouldReceive)
            return ((BOOL (*)(id, SEL, UIGestureRecognizer *, UITouch *))
                        mm5bOrigShouldReceive)(self, _cmd, gesture, touch);
        return YES;
    }
    if (!MM5BLeftPanOn()) return NO;
    if ([touch.view isKindOfClass:[UISlider class]]) return NO;
    NSInteger direction =
        [UIApplication sharedApplication].userInterfaceLayoutDirection;
    if (direction == 3 || direction == 4) return NO;
    CGFloat x = [touch locationInView:nil].x;
    CGFloat width = [UIScreen mainScreen].bounds.size.width;
    if (width - x <= MM5BLeftPanSensitivity()) {
        if (mm5bOrigShouldReceive)
            return ((BOOL (*)(id, SEL, UIGestureRecognizer *, UITouch *))
                        mm5bOrigShouldReceive)(self, _cmd, gesture, touch);
        return YES;
    }
    return NO;
}

// 速度判定(原包):|vx|>|vy| 且非 RTL 且 vx<=0(向左)。
static BOOL MM5BPanVelocityOK(UIPanGestureRecognizer *pan) {
    CGPoint v = [pan velocityInView:pan.view];
    if (fabs(v.x) <= fabs(v.y)) return NO;
    if ([UIApplication sharedApplication].userInterfaceLayoutDirection == 1)
        return NO;
    return v.x <= 0;
}

static BOOL MM5BVCIsDismissable(UIViewController *vc) {
    if (!vc) return NO;
    if (vc.presentingViewController) return YES;
    UINavigationController *nav = vc.navigationController;
    if (!nav || !nav.presentingViewController) return NO;
    return nav.presentingViewController.presentedViewController == nav;
}

// shouldBegin(原包):非我们的 pan 恒 YES(不调 orig);我们的 pan:
// _parent nav 栈深>=2 -> mode0,weak=nil,返回速度判定;栈深<2:
// 速度不过 NO;从 gesture.view.window(无则 parent.view.window)
// rootVC 向下走(上限64):nav 或其 navigationController 栈深>1
// -> NO;presented/visible/selected/可见 child 逐层下钻;走完后
// parent 为 nil 或栈深>1 -> NO;parent 或 topVC 可 dismiss 且
// dismissModal 开 -> mode1;否则 goHome 开 -> mode2;weak=parent。
static BOOL MM5BShouldBegin(id self, SEL _cmd,
                            UIGestureRecognizer *gesture) {
    if (!MM5BIsOurPan(gesture)) return YES;
    if (!MM5BLeftPanOn()) return NO;
    UINavigationController *parent = nil;
    SEL parentSel = NSSelectorFromString(@"_parent");
    if ([self respondsToSelector:parentSel]) {
        id p = MM5BMsg(self, parentSel);
        if ([p isKindOfClass:[UINavigationController class]]) parent = p;
    }
    if (parent && parent.viewControllers.count >= 2) {
        mm5bPanMode = 0;
        mm5bPanNav = nil;
        return MM5BPanVelocityOK((UIPanGestureRecognizer *)gesture);
    }
    if (!MM5BPanVelocityOK((UIPanGestureRecognizer *)gesture))
        return NO;
    UIWindow *window = gesture.view.window ?: parent.view.window;
    UIViewController *current = window.rootViewController;
    for (NSInteger depth = 0; current && depth < 64; depth++) {
        if ([current isKindOfClass:[UINavigationController class]] &&
            ((UINavigationController *)current).viewControllers.count > 1) {
            mm5bPanMode = 0;
            mm5bPanNav = nil;
            return NO;
        }
        if (current.navigationController.viewControllers.count > 1) {
            mm5bPanMode = 0;
            mm5bPanNav = nil;
            return NO;
        }
        UIViewController *next = nil;
        if (current.presentedViewController) {
            next = current.presentedViewController;
        } else if ([current isKindOfClass:[UINavigationController class]]) {
            UIViewController *visible =
                ((UINavigationController *)current).visibleViewController;
            if (visible && visible != current) next = visible;
        }
        if (!next &&
            [current isKindOfClass:[UITabBarController class]]) {
            UIViewController *selected =
                ((UITabBarController *)current).selectedViewController;
            if (selected && selected != current) next = selected;
        }
        if (!next) {
            for (UIViewController *child in current.childViewControllers) {
                if (!child.isViewLoaded || !child.view.window ||
                    child.view.hidden || child.view.alpha <= 0.01)
                    continue;
                next = child; // 原包取最后一个可见 child
            }
        }
        if (!next) break;
        current = next;
    }
    if (!parent || parent.viewControllers.count > 1) return NO;
    if (MM5BVCIsDismissable(parent) ||
        MM5BVCIsDismissable(parent.topViewController)) {
        mm5bPanMode = 1;
    } else {
        mm5bPanMode = 2;
    }
    mm5bPanNav = parent;
    return YES;
}

// shouldBeRequiredToFailBy / shouldRecognizeSimultaneously(原包
// 两者同逻辑):Preferences 恒 NO;否则
// [self _gestureRecognizer:screenEdgePan
//  shouldBeRequiredToFailByGestureRecognizer:other]。
static BOOL MM5BShouldFailOrSimultaneous(id self, SEL _cmd,
                                         UIGestureRecognizer *gesture,
                                         UIGestureRecognizer *other) {
    if ([MMBundleID() isEqualToString:@"com.apple.Preferences"])
        return NO;
    id edge = MM5BMsg(self, NSSelectorFromString(
                                @"screenEdgePanGestureRecognizer"));
    SEL sel = NSSelectorFromString(
        @"_gestureRecognizer:shouldBeRequiredToFailByGestureRecognizer:");
    if ([self respondsToSelector:sel])
        return ((BOOL (*)(id, SEL, id, id))objc_msgSend)(
            self, sel, edge, other);
    return NO;
}

static void MM5BHidePanIndicator(BOOL animated) {
    UIView *indicator = mm5bPanIndicator;
    mm5bPanIndicator = nil;
    mm5bPanIndicatorMode = 0;
    if (!indicator) return;
    if (!animated) {
        [indicator removeFromSuperview];
        return;
    }
    [UIView animateWithDuration:0.18 delay:0
                        options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
                         indicator.alpha = 0;
                         indicator.transform =
                             CGAffineTransformMakeTranslation(0, -8);
                     }
                     completion:^(__unused BOOL finished) {
                         [indicator removeFromSuperview];
                     }];
}

static UIWindow *MM5BPanKeyWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]] ||
            scene.activationState != UISceneActivationStateForegroundActive)
            continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows)
            if (window.isKeyWindow) return window;
        if (windowScene.windows.count)
            return windowScene.windows.firstObject;
    }
    return app.keyWindow;
}

// handleNavigationTransition:(原包):非我们的 pan 或 mode0 ->
// setShouldReverseTranslation:(pan==我们的)(若 responds)后 orig;
// mode1/2:progress=clamp((RTL?tx:-tx)/max(view宽,1),0,1),
// 阈值 0.3;Began/Changed 未达阈值隐藏指示器,达阈值在 keyWindow
// 顶部中央建 44x44 黑 0.55 圆角22 指示器(xmark/house.fill,
// 18pt weight6 白图标),alpha0+上移8 动画 0.2s 现形;Ended 清
// 状态隐藏,达阈值 mode1 dismiss 最顶层 parent 链、mode2 suspend;
// 其它状态清状态隐藏。
static void MM5BHandleNavigationTransition(id self, SEL _cmd,
                                           UIPanGestureRecognizer *pan) {
    BOOL ours = MM5BIsOurPan(pan);
    if (!ours || mm5bPanMode == 0 || !MM5BLeftPanOn()) {
        SEL reverseSel = NSSelectorFromString(@"shouldReverseTranslation");
        SEL setReverseSel =
            NSSelectorFromString(@"setShouldReverseTranslation:");
        if ([self respondsToSelector:reverseSel] &&
            [self respondsToSelector:setReverseSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                self, setReverseSel, ours && MM5BLeftPanOn());
        if (mm5bOrigHandleNav)
            ((void (*)(id, SEL, UIPanGestureRecognizer *))mm5bOrigHandleNav)
                (self, _cmd, pan);
        return;
    }
    NSInteger mode = mm5bPanMode;
    UINavigationController *nav = mm5bPanNav;
    if (!nav) {
        mm5bPanMode = 0;
        mm5bPanNav = nil;
        MM5BHidePanIndicator(YES);
        return;
    }
    UIView *view = pan.view;
    BOOL belowThreshold = YES;
    if (view) {
        CGFloat tx = [pan translationInView:view].x;
        CGFloat width = MAX(view.bounds.size.width, 1);
        BOOL rtl = [UIApplication sharedApplication]
                       .userInterfaceLayoutDirection == 1;
        CGFloat progress = (rtl ? tx : -tx) / width;
        progress = MIN(1, MAX(0, progress));
        belowThreshold = progress < 0.3;
    }
    if (pan.state == UIGestureRecognizerStateBegan ||
        pan.state == UIGestureRecognizerStateChanged) {
        if (belowThreshold) {
            MM5BHidePanIndicator(YES);
            return;
        }
        if (mm5bPanIndicator && mm5bPanIndicatorMode == mode) return;
        if (mm5bPanIndicator) MM5BHidePanIndicator(NO);
        UIWindow *window = MM5BPanKeyWindow();
        if (!window) return;
        UIView *indicator =
            [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
        indicator.backgroundColor =
            [[UIColor blackColor] colorWithAlphaComponent:0.55];
        indicator.layer.cornerRadius = 22;
        indicator.layer.cornerCurve = kCACornerCurveContinuous;
        indicator.userInteractionEnabled = NO;
        indicator.alpha = 0;
        indicator.transform = CGAffineTransformMakeTranslation(0, -8);
        UIImageView *icon = [[UIImageView alloc]
            initWithFrame:CGRectMake(11, 11, 22, 22)];
        icon.contentMode = UIViewContentModeScaleAspectFit;
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
            configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
        icon.image = [UIImage
            systemImageNamed:(mode == 1 ? @"xmark" : @"house.fill")
           withConfiguration:config];
        icon.tintColor = [UIColor whiteColor];
        [indicator addSubview:icon];
        CGFloat top = MAX(window.safeAreaInsets.top, 12) + 6 + 22;
        indicator.center =
            CGPointMake(CGRectGetMidX(window.bounds), top);
        indicator.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                                     UIViewAutoresizingFlexibleRightMargin;
        [window addSubview:indicator];
        mm5bPanIndicator = indicator;
        mm5bPanIndicatorMode = mode;
        [UIView animateWithDuration:0.2 delay:0
                            options:0x20000
                         animations:^{
                             indicator.alpha = 1;
                             indicator.transform =
                                 CGAffineTransformIdentity;
                         }
                         completion:nil];
        return;
    }
    // Ended / Cancelled / Failed
    BOOL ended = pan.state == UIGestureRecognizerStateEnded;
    mm5bPanMode = 0;
    mm5bPanNav = nil;
    MM5BHidePanIndicator(YES);
    if (!ended || belowThreshold) return;
    if (mode == 2) {
        UIApplication *app = [UIApplication sharedApplication];
        SEL suspend = NSSelectorFromString(@"suspend");
        if ([app respondsToSelector:suspend])
            ((void (*)(id, SEL))objc_msgSend)(app, suspend);
    } else if (mode == 1) {
        UIViewController *top = nav;
        while (top.parentViewController)
            top = top.parentViewController;
        [top dismissViewControllerAnimated:YES completion:nil];
    }
}

// _finishInteractiveTransition:transitionContext:(原包):orig 后,
// haptic 开且 strength 0..2 时震动(宿主无 strength 键,按原包
// 缺键 integerValue=0 即 Light)。
static void MM5BFinishInteractive(id self, SEL _cmd, id transition,
                                  id context) {
    if (mm5bOrigFinishInteractive)
        ((void (*)(id, SEL, id, id))mm5bOrigFinishInteractive)(
            self, _cmd, transition, context);
    if (MM5BLeftPanOn() && MMOnDefaultOff(@"leftPanHapticEnabled"))
        [[[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
}

static void MM5BInstallLeftPan(void) {
    if (!MM5BLeftPanProcessAllowed()) return;
    // UIView 属性 screenDismissPanGestureRecognizer(原包
    // class_addProperty + getter/setter 方法)。
    if (!mm5bPanPropertyInstalled) {
        Class viewCls = [UIView class];
        objc_property_attribute_t attrs[] = {
            {"T", "@\"UIPanGestureRecognizer\""}, {"&", ""}, {"N", ""}};
        class_addProperty(viewCls, "screenDismissPanGestureRecognizer",
                          attrs, 3);
        BOOL getter = MMAddMethod(
            viewCls, NSSelectorFromString(@"screenDismissPanGestureRecognizer"),
            (IMP)MM5BGetDismissPan, "@@:");
        BOOL setter = MMAddMethod(
            viewCls,
            NSSelectorFromString(@"setScreenDismissPanGestureRecognizer:"),
            (IMP)MM5BSetDismissPan, "v@:@");
        if (getter && setter) mm5bPanPropertyInstalled = YES;
    }
    Class cls = objc_getClass("_UINavigationInteractiveTransition");
    if (cls) {
        MM5BHook(cls,
                 NSSelectorFromString(@"initWithViewController:animator:"),
                 (IMP)MM5BNavTransitionInit, &mm5bOrigNavInit, NO, NULL,
                 &mm5bNavInitInstalled);
        MM5BHook(cls, NSSelectorFromString(@"handleNavigationTransition:"),
                 (IMP)MM5BHandleNavigationTransition, &mm5bOrigHandleNav,
                 NO, NULL, &mm5bHandleNavInstalled);
        MM5BHook(cls, @selector(gestureRecognizerShouldBegin:),
                 (IMP)MM5BShouldBegin, &mm5bOrigShouldBegin, NO, NULL,
                 &mm5bShouldBeginInstalled);
        MM5BHook(cls, @selector(gestureRecognizer:shouldReceiveTouch:),
                 (IMP)MM5BShouldReceiveTouch, &mm5bOrigShouldReceive, NO,
                 NULL, &mm5bShouldReceiveInstalled);
        // 原包 class_addMethod 新增(类上本无此二 delegate 方法)。
        MM5BHook(cls,
                 @selector(gestureRecognizer:
                           shouldBeRequiredToFailByGestureRecognizer:),
                 (IMP)MM5BShouldFailOrSimultaneous, NULL, YES, "B@:@@",
                 &mm5bShouldFailInstalled);
        MM5BHook(cls,
                 @selector(gestureRecognizer:
                           shouldRecognizeSimultaneouslyWithGestureRecognizer:),
                 (IMP)MM5BShouldFailOrSimultaneous, NULL, YES, "B@:@@",
                 &mm5bSimultaneousInstalled);
    }
    MM5BHook([UINavigationController class],
             NSSelectorFromString(
                 @"_finishInteractiveTransition:transitionContext:"),
             (IMP)MM5BFinishInteractive, &mm5bOrigFinishInteractive, NO,
             NULL, &mm5bFinishInteractiveInstalled);
}

#pragma mark - 3. ChoicyPatch(仅 Preferences)
// 原包 filter com.apple.Preferences,无偏好开关(注入即生效),ctor
// 查 bundle id、建锁/字典、注册 NSBundleDidLoadNotification、
// 立即 tryInstall。7 钩子(装前校验 Choicy bundle id
// com.opa334.choicyprefs、ivar 类型、方法返回类型/参数个数):
//  CHPDaemonList updateDaemonListIfNeeded:进程列表缓存
//    (com.opa334.choicy-processpage.plist)命中则灌 _daemonList
//    +_loaded 并 sendReloadToObservers 跳过扫描;未命中 orig 扫描
//    后把 daemonList 存缓存(schemaVersion/scanComplete/context/
//    processes,context 含 osBuild/preferencesDirectory/Choicy
//    可执行文件大小与修改时间;二进制 plist,<=8MB,原子写)。
//  CHPDaemonListController viewDidLoad:orig 前 tryLock 灌缓存。
//  CHPDaemonListController specifiers/viewWillAppear:/
//    updateSuggestedDaemons(已设置 daemon 名并入 _suggestedDaemons)
//  CHPApplicationListSubcontrollerController specifiers/
//    viewWillAppear:
//  specifiers:orig 后按 com.opa334.choicyprefs.plist 分组排序
//  「已设置/未设置」,结果写回 _specifiers 并关联缓存;
//  viewWillAppear:orig 后重读偏好,(daemon 先 updateSuggested)
//  reloadSpecifiers。
//  configured 判定(原包):entry 为 dict 且
//  tweakInjectionDisabled==@YES 或 customTweakConfiguration
//  Enabled==@YES 或 (overwriteGlobalTweakConfiguration==@YES 且
//  偏好顶层 globalDeniedTweaks 含非空字符串)。
//  条目标识:applicationIdentifier->appSettings、
//  executablePath.lastPathComponent->daemonSettings、
//  pluginIdentifier->other(不参与已设置分区)。

static IMP mm5bOrigDaemonSpecifiers, mm5bOrigAppSpecifiers;
static IMP mm5bOrigDaemonViewWillAppear, mm5bOrigAppViewWillAppear;
static IMP mm5bOrigDaemonViewDidLoad, mm5bOrigUpdateSuggested;
static IMP mm5bOrigUpdateDaemonList;
static BOOL mm5bDaemonSpecifiersInstalled, mm5bAppSpecifiersInstalled;
static BOOL mm5bDaemonViewWillAppearInstalled, mm5bAppViewWillAppearInstalled;
static BOOL mm5bDaemonViewDidLoadInstalled, mm5bUpdateSuggestedInstalled;
static BOOL mm5bUpdateDaemonListInstalled;
static Ivar mm5bSpecifiersIvar, mm5bSuggestedIvar;
static Ivar mm5bDaemonListIvar, mm5bLoadedIvar, mm5bLoadingIvar;
static char kMM5BChoicyCacheSource, kMM5BChoicyCacheResult;
static char kMM5BChoicyCachePrefs, kMM5BChoicyLockKey;
static char kMM5BChoicyCacheAttempted;

static NSDictionary *mm5bChoicyPrefs;
static NSObject *MM5BChoicySyncObject(void) {
    static NSObject *object;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ object = [[NSObject alloc] init]; });
    return object;
}
static NSString *MM5BChoicyPrefsDir(void) {
    return MM5BJBRootPath(@"/var/mobile/Library/Preferences");
}
static NSDictionary *MM5BChoicyReloadPrefs(void) {
    NSString *path = [MM5BChoicyPrefsDir()
        stringByAppendingPathComponent:@"com.opa334.choicyprefs.plist"];
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![dict isKindOfClass:[NSDictionary class]]) dict = nil;
    @synchronized (MM5BChoicySyncObject()) {
        if (![mm5bChoicyPrefs isEqual:dict]) mm5bChoicyPrefs = dict;
        return mm5bChoicyPrefs;
    }
}
static NSDictionary *MM5BChoicyPrefs(void) {
    @synchronized (MM5BChoicySyncObject()) {
        return mm5bChoicyPrefs;
    }
}

static BOOL MM5BChoicyBoolYes(id value) {
    return [value isKindOfClass:[NSNumber class]] &&
           [value isEqualToNumber:@YES];
}
static BOOL MM5BChoicyConfigured(id entry, NSDictionary *prefs) {
    if (![entry isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *dict = entry;
    if (MM5BChoicyBoolYes(dict[@"tweakInjectionDisabled"])) return YES;
    if (MM5BChoicyBoolYes(dict[@"customTweakConfigurationEnabled"]))
        return YES;
    if (!MM5BChoicyBoolYes(dict[@"overwriteGlobalTweakConfiguration"]))
        return NO;
    id denied = prefs[@"globalDeniedTweaks"];
    if (![denied isKindOfClass:[NSArray class]]) return NO;
    for (id item in (NSArray *)denied)
        if ([item isKindOfClass:[NSString class]] && [item length])
            return YES;
    return NO;
}
static BOOL MM5BChoicyRowConfigured(NSDictionary *row,
                                    NSDictionary *prefs) {
    NSString *domain = row[@"domain"];
    NSString *identifier = row[@"identifier"];
    if (!domain.length || !identifier.length) return NO;
    id settings = prefs[domain];
    if (![settings isKindOfClass:[NSDictionary class]]) return NO;
    return MM5BChoicyConfigured(settings[identifier], prefs);
}

static NSInteger MM5BSpecifierCellType(id specifier) {
    SEL sel = NSSelectorFromString(@"cellType");
    if (![specifier respondsToSelector:sel]) return -1;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(specifier, sel);
}

// 分组重排:按原 group 分段,段内 kind=row 条目按 configured 分区
// 并按 name localizedCaseInsensitiveCompare: 排序,kind=other
// 条目随未设置段;段名「原组名 · 已设置/未设置」(无原组名则只
// 已设置/未设置);footer 属性只保留在段内最后一组。
static id MM5BChoicyGroupSpecifiers(id controller, id result, BOOL daemon) {
    if (!MM5BChoicyOn() || ![result isKindOfClass:[NSArray class]])
        return result;
    NSDictionary *prefs = MM5BChoicyPrefs() ?: MM5BChoicyReloadPrefs();
    id cachedSource =
        objc_getAssociatedObject(controller, &kMM5BChoicyCacheSource);
    id cachedResult =
        objc_getAssociatedObject(controller, &kMM5BChoicyCacheResult);
    id cachedPrefs =
        objc_getAssociatedObject(controller, &kMM5BChoicyCachePrefs);
    if (cachedResult && result == cachedResult &&
        [cachedPrefs isEqual:prefs])
        return cachedResult;
    NSArray *source = (result == cachedResult && cachedSource)
        ? cachedSource : result;

    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    NSInteger groupIndex = -1;
    NSUInteger index = 0;
    for (id specifier in source) {
        if (MM5BSpecifierCellType(specifier) == 0) {
            groupIndex++;
            NSMutableDictionary *row = [NSMutableDictionary dictionary];
            row[@"kind"] = @"group";
            id name = MM5BMsg(specifier, @selector(name));
            row[@"name"] = [name isKindOfClass:[NSString class]]
                ? name : @"";
            row[@"index"] = @(index);
            row[@"sourceGroup"] = @(groupIndex);
            id properties = MM5BMsg(specifier, @selector(properties));
            if ([properties isKindOfClass:[NSDictionary class]])
                for (NSString *key in @[@"footerText", @"footerView",
                                        @"footerCellClass",
                                        @"footerAlignment"])
                    if (properties[key]) row[key] = properties[key];
            [rows addObject:row];
        } else {
            NSMutableDictionary *row = [NSMutableDictionary dictionary];
            row[@"index"] = @(index);
            row[@"sourceGroup"] = @(groupIndex);
            id name = MM5BMsg(specifier, @selector(name));
            row[@"name"] = [name isKindOfClass:[NSString class]]
                ? name : @"";
            id properties = MM5BMsg(specifier, @selector(properties));
            NSDictionary *props =
                [properties isKindOfClass:[NSDictionary class]]
                    ? properties : nil;
            id appID = props[@"applicationIdentifier"];
            id pluginID = props[@"pluginIdentifier"];
            id execPath = props[@"executablePath"];
            if ([appID isKindOfClass:[NSString class]] &&
                [appID length]) {
                row[@"kind"] = @"row";
                row[@"domain"] = @"appSettings";
                row[@"identifier"] = appID;
            } else if ([execPath isKindOfClass:[NSString class]] &&
                       [execPath length]) {
                row[@"kind"] = @"row";
                row[@"domain"] = @"daemonSettings";
                row[@"identifier"] = [execPath lastPathComponent];
            } else if ([pluginID isKindOfClass:[NSString class]] &&
                       [pluginID length]) {
                row[@"kind"] = @"other";
            } else {
                row[@"kind"] = @"other";
            }
            [rows addObject:row];
        }
        index++;
    }

    // 分段
    NSMutableArray<NSMutableArray<NSDictionary *> *> *segments =
        [NSMutableArray array];
    NSMutableArray<NSDictionary *> *segment = [NSMutableArray array];
    [segments addObject:segment];
    for (NSDictionary *row in rows) {
        if ([row[@"kind"] isEqualToString:@"group"] && segment.count) {
            segment = [NSMutableArray array];
            [segments addObject:segment];
        }
        [segment addObject:row];
    }

    NSMutableArray *reordered = [NSMutableArray array];
    Class specifierCls = objc_getClass("PSSpecifier");
    for (NSArray<NSDictionary *> *seg in segments) {
        NSDictionary *groupRow = nil;
        NSMutableArray<NSDictionary *> *configured = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *unconfigured =
            [NSMutableArray array];
        NSMutableArray<NSDictionary *> *other = [NSMutableArray array];
        for (NSDictionary *row in seg) {
            if ([row[@"kind"] isEqualToString:@"group"])
                groupRow = row;
            else if ([row[@"kind"] isEqualToString:@"row"])
                [(MM5BChoicyRowConfigured(row, prefs) ? configured
                                                      : unconfigured)
                    addObject:row];
            else
                [other addObject:row];
        }
        if (!configured.count && !unconfigured.count && !other.count)
            continue;
        NSComparator byName = ^NSComparisonResult(NSDictionary *a,
                                                  NSDictionary *b) {
            return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
        };
        [configured sortUsingComparator:byName];
        [unconfigured sortUsingComparator:byName];
        NSMutableArray<NSArray *> *sections = [NSMutableArray array];
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        NSString *groupName = groupRow[@"name"] ?: @"";
        if (configured.count) {
            [sections addObject:configured];
            [titles addObject:groupName.length
                ? [NSString stringWithFormat:@"%@ · %@", groupName,
                                             @"已设置"]
                : @"已设置"];
        }
        NSMutableArray *rest = [NSMutableArray array];
        [rest addObjectsFromArray:unconfigured];
        [rest addObjectsFromArray:other];
        if (rest.count) {
            [sections addObject:rest];
            [titles addObject:groupName.length
                ? [NSString stringWithFormat:@"%@ · %@", groupName,
                                             @"未设置"]
                : @"未设置"];
        }
        for (NSUInteger s = 0; s < sections.count; s++) {
            BOOL last = s == sections.count - 1;
            id group = nil;
            SEL emptySel = NSSelectorFromString(@"emptyGroupSpecifier");
            if (specifierCls &&
                [specifierCls respondsToSelector:emptySel])
                group = MM5BMsg(specifierCls, emptySel);
            if (!group && specifierCls) {
                SEL groupSel =
                    NSSelectorFromString(@"groupSpecifierWithName:");
                if ([specifierCls respondsToSelector:groupSel])
                    group = ((id (*)(id, SEL, NSString *))objc_msgSend)(
                        specifierCls, groupSel, titles[s]);
            }
            if (group) {
                if (groupRow) {
                    id sourceGroup =
                        source[[groupRow[@"index"] unsignedIntegerValue]];
                    id properties =
                        MM5BMsg(sourceGroup, @selector(properties));
                    if ([properties isKindOfClass:[NSDictionary class]]) {
                        NSMutableDictionary *copy =
                            [properties mutableCopy];
                        [copy removeObjectForKey:@"id"];
                        if (!last)
                            for (NSString *key in @[@"footerText",
                                                    @"footerView",
                                                    @"footerCellClass",
                                                    @"footerAlignment"])
                                [copy removeObjectForKey:key];
                        SEL setProps = NSSelectorFromString(@"setProperties:");
                        if ([group respondsToSelector:setProps])
                            ((void (*)(id, SEL, id))objc_msgSend)(
                                group, setProps, copy);
                    }
                    SEL removeSel =
                        NSSelectorFromString(@"removePropertyForKey:");
                    if ([group respondsToSelector:removeSel])
                        ((void (*)(id, SEL, NSString *))objc_msgSend)(
                            group, removeSel, @"id");
                }
                SEL setName = NSSelectorFromString(@"setName:");
                if ([group respondsToSelector:setName])
                    ((void (*)(id, SEL, NSString *))objc_msgSend)(
                        group, setName, titles[s]);
                [reordered addObject:group];
            }
            for (NSDictionary *row in sections[s])
                [reordered addObject:
                    source[[row[@"index"] unsignedIntegerValue]]];
        }
    }
    if (!reordered.count) return result;
    objc_setAssociatedObject(controller, &kMM5BChoicyCacheSource, source,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, &kMM5BChoicyCacheResult, reordered,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(controller, &kMM5BChoicyCachePrefs, prefs,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (mm5bSpecifiersIvar)
        object_setIvarWithStrongDefault(controller, mm5bSpecifiersIvar,
                                        reordered);
    return reordered;
}

static id MM5BDaemonSpecifiers(id self, SEL _cmd) {
    id result = mm5bOrigDaemonSpecifiers
        ? ((id (*)(id, SEL))mm5bOrigDaemonSpecifiers)(self, _cmd) : nil;
    return MM5BChoicyGroupSpecifiers(self, result, YES);
}
static id MM5BAppSpecifiers(id self, SEL _cmd) {
    id result = mm5bOrigAppSpecifiers
        ? ((id (*)(id, SEL))mm5bOrigAppSpecifiers)(self, _cmd) : nil;
    return MM5BChoicyGroupSpecifiers(self, result, NO);
}

// 关开关时若 _specifiers 里是我们的分组结果,还原为原列表。
static void MM5BChoicyRestoreIfNeeded(id controller) {
    if (MM5BChoicyOn() || !mm5bSpecifiersIvar) return;
    id current = object_getIvar(controller, mm5bSpecifiersIvar);
    id grouped =
        objc_getAssociatedObject(controller, &kMM5BChoicyCacheResult);
    id source =
        objc_getAssociatedObject(controller, &kMM5BChoicyCacheSource);
    if (current && current == grouped && source)
        object_setIvarWithStrongDefault(controller, mm5bSpecifiersIvar,
                                        source);
}

static void MM5BDaemonViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5bOrigDaemonViewWillAppear)
        ((void (*)(id, SEL, BOOL))mm5bOrigDaemonViewWillAppear)(
            self, _cmd, animated);
    MM5BChoicyReloadPrefs();
    MM5BChoicyRestoreIfNeeded(self);
    if (!MM5BChoicyOn()) return;
    if (mm5bUpdateSuggestedInstalled) {
        SEL sel = NSSelectorFromString(@"updateSuggestedDaemons");
        if ([self respondsToSelector:sel])
            ((void (*)(id, SEL))objc_msgSend)(self, sel);
    }
    SEL reload = NSSelectorFromString(@"reloadSpecifiers");
    if ([self respondsToSelector:reload])
        ((void (*)(id, SEL))objc_msgSend)(self, reload);
}
static void MM5BAppViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5bOrigAppViewWillAppear)
        ((void (*)(id, SEL, BOOL))mm5bOrigAppViewWillAppear)(
            self, _cmd, animated);
    MM5BChoicyReloadPrefs();
    MM5BChoicyRestoreIfNeeded(self);
    if (!MM5BChoicyOn()) return;
    SEL reload = NSSelectorFromString(@"reloadSpecifiers");
    if ([self respondsToSelector:reload])
        ((void (*)(id, SEL))objc_msgSend)(self, reload);
}

// updateSuggestedDaemons(原包):orig 后,_suggestedDaemons(NSSet)
// mutableCopy,把已设置 daemon 的 executablePath.lastPathComponent
// 并入,copy 写回 ivar。
static void MM5BUpdateSuggestedDaemons(id self, SEL _cmd) {
    if (mm5bOrigUpdateSuggested)
        ((void (*)(id, SEL))mm5bOrigUpdateSuggested)(self, _cmd);
    if (!MM5BChoicyOn() || !mm5bSuggestedIvar) return;
    @try {
        id suggested = object_getIvar(self, mm5bSuggestedIvar);
        if (![suggested isKindOfClass:[NSSet class]]) return;
        NSMutableSet *mutable = [suggested mutableCopy];
        NSDictionary *prefs = MM5BChoicyPrefs() ?: MM5BChoicyReloadPrefs();
        id settings = prefs[@"daemonSettings"];
        if (![settings isKindOfClass:[NSDictionary class]]) return;
        Class listCls = objc_getClass("CHPDaemonList");
        SEL sharedSel = NSSelectorFromString(@"sharedInstance");
        id shared = listCls ? MM5BMsg(listCls, sharedSel) : nil;
        id daemonList = shared
            ? MM5BMsg(shared, NSSelectorFromString(@"daemonList")) : nil;
        if (![daemonList isKindOfClass:[NSArray class]]) return;
        for (id info in (NSArray *)daemonList) {
            id path = MM5BMsg(info, NSSelectorFromString(@"executablePath"));
            if (![path isKindOfClass:[NSString class]]) continue;
            NSString *name = [path lastPathComponent];
            if (!name.length) continue;
            if (MM5BChoicyConfigured(settings[name], prefs))
                [mutable addObject:name];
        }
        object_setIvarWithStrongDefault(self, mm5bSuggestedIvar,
                                        [mutable copy]);
    } @catch (__unused NSException *e) {
    }
}

#pragma mark ChoicyPatch 进程列表缓存

static NSLock *MM5BChoicyLockFor(id daemonList) {
    NSLock *lock = objc_getAssociatedObject(daemonList, &kMM5BChoicyLockKey);
    if (!lock) {
        lock = [[NSLock alloc] init];
        objc_setAssociatedObject(daemonList, &kMM5BChoicyLockKey, lock,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return lock;
}
static NSDictionary *MM5BChoicyCacheContext(void) {
    Class listCls = objc_getClass("CHPDaemonList");
    NSString *exePath = listCls
        ? [[NSBundle bundleForClass:listCls] executablePath] : nil;
    NSDictionary *attrs = exePath
        ? [[NSFileManager defaultManager] attributesOfItemAtPath:exePath
                                                           error:nil]
        : nil;
    char buffer[128] = {0};
    size_t size = sizeof(buffer);
    NSString *osBuild = @"";
    if (sysctlbyname("kern.osversion", buffer, &size, NULL, 0) == 0)
        osBuild = [NSString stringWithUTF8String:buffer] ?: @"";
    return @{
        @"osBuild": osBuild,
        @"preferencesDirectory": MM5BChoicyPrefsDir(),
        @"choicyExecutableSize": @([attrs fileSize]),
        @"choicyExecutableModified":
            @([[attrs fileModificationDate] timeIntervalSince1970]),
    };
}
static NSString *MM5BChoicyCachePath(void) {
    return [MM5BChoicyPrefsDir() stringByAppendingPathComponent:
        @"com.opa334.choicy-processpage.plist"];
}
static BOOL MM5BChoicyCacheValid(id cache) {
    if (![cache isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *dict = cache;
    if (![dict[@"schemaVersion"] isEqual:@1]) return NO;
    if (!MM5BChoicyBoolYes(dict[@"scanComplete"])) return NO;
    if (![dict[@"context"] isEqual:MM5BChoicyCacheContext()]) return NO;
    id processes = dict[@"processes"];
    if (![processes isKindOfClass:[NSArray class]] ||
        [processes count] > 20000)
        return NO;
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id entry in (NSArray *)processes) {
        if (![entry isKindOfClass:[NSDictionary class]]) return NO;
        id path = entry[@"executablePath"];
        if (![path isKindOfClass:[NSString class]] ||
            ![path isAbsolutePath] || ![path length] ||
            ![[path lastPathComponent] length] ||
            [seen containsObject:path])
            return NO;
        [seen addObject:path];
        id plistID = entry[@"plistIdentifier"];
        if (plistID && ![plistID isKindOfClass:[NSString class]])
            return NO;
        id frameworks = entry[@"linkedFrameworkIdentifiers"];
        if (frameworks) {
            if (![frameworks isKindOfClass:[NSArray class]] ||
                [frameworks count] > 10000)
                return NO;
            for (id item in (NSArray *)frameworks)
                if (![item isKindOfClass:[NSString class]] ||
                    ![item length])
                    return NO;
        }
    }
    return YES;
}
static void MM5BSetBoolIvar(id obj, Ivar ivar, BOOL value) {
    if (!obj || !ivar) return;
    *(BOOL *)((char *)(__bridge void *)obj + ivar_getOffset(ivar)) = value;
}
static BOOL MM5BGetBoolIvar(id obj, Ivar ivar) {
    if (!obj || !ivar) return NO;
    return *(BOOL *)((char *)(__bridge void *)obj + ivar_getOffset(ivar));
}

// 灌缓存(原包):每实例只试一次;校验通过才建 CHPDaemonInfo 数组
// 写 _daemonList,_loaded=YES,_loading=NO,返回 YES。
static BOOL MM5BChoicyLoadCache(id daemonList) {
    if (!daemonList || !mm5bDaemonListIvar) return NO;
    if (objc_getAssociatedObject(daemonList, &kMM5BChoicyCacheAttempted))
        return NO;
    objc_setAssociatedObject(daemonList, &kMM5BChoicyCacheAttempted, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NSData *data = [NSData dataWithContentsOfFile:MM5BChoicyCachePath()];
        if (!data) return NO;
        id cache = [NSPropertyListSerialization
            propertyListWithData:data options:0 format:nil error:nil];
        if (!MM5BChoicyCacheValid(cache)) return NO;
        Class infoCls = objc_getClass("CHPDaemonInfo");
        if (!infoCls) return NO;
        NSMutableArray *infos = [NSMutableArray array];
        for (NSDictionary *entry in cache[@"processes"]) {
            id info = [[infoCls alloc] init];
            SEL setPath = NSSelectorFromString(@"setExecutablePath:");
            SEL setPlist = NSSelectorFromString(@"setPlistIdentifier:");
            SEL setFrameworks =
                NSSelectorFromString(@"setLinkedFrameworkIdentifiers:");
            if ([info respondsToSelector:setPath])
                ((void (*)(id, SEL, id))objc_msgSend)(
                    info, setPath, entry[@"executablePath"]);
            if (entry[@"plistIdentifier"] &&
                [info respondsToSelector:setPlist])
                ((void (*)(id, SEL, id))objc_msgSend)(
                    info, setPlist, entry[@"plistIdentifier"]);
            if ([info respondsToSelector:setFrameworks])
                ((void (*)(id, SEL, id))objc_msgSend)(
                    info, setFrameworks,
                    [NSSet setWithArray:
                        entry[@"linkedFrameworkIdentifiers"] ?: @[]]);
            [infos addObject:info];
        }
        object_setIvarWithStrongDefault(daemonList, mm5bDaemonListIvar,
                                        [infos copy]);
        MM5BSetBoolIvar(daemonList, mm5bLoadedIvar, YES);
        MM5BSetBoolIvar(daemonList, mm5bLoadingIvar, NO);
        return YES;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static void MM5BChoicySaveCache(id daemonList) {
    @try {
        id list = MM5BMsg(daemonList, NSSelectorFromString(@"daemonList"));
        if (![list isKindOfClass:[NSArray class]]) return;
        NSMutableArray *processes = [NSMutableArray array];
        for (id info in (NSArray *)list) {
            id path = MM5BMsg(info, NSSelectorFromString(@"executablePath"));
            if (![path isKindOfClass:[NSString class]]) continue;
            id frameworks = MM5BMsg(
                info, NSSelectorFromString(@"linkedFrameworkIdentifiers"));
            NSArray *frameworkList = @[];
            if ([frameworks isKindOfClass:[NSSet class]])
                frameworkList = [frameworks allObjects];
            else if ([frameworks isKindOfClass:[NSArray class]])
                frameworkList = frameworks;
            NSMutableDictionary *entry = [@{
                @"executablePath": path,
                @"linkedFrameworkIdentifiers": frameworkList,
            } mutableCopy];
            id plistID = MM5BMsg(info,
                                 NSSelectorFromString(@"plistIdentifier"));
            if ([plistID isKindOfClass:[NSString class]])
                entry[@"plistIdentifier"] = plistID;
            [processes addObject:entry];
        }
        NSDictionary *cache = @{
            @"schemaVersion": @1,
            @"scanComplete": @YES,
            @"context": MM5BChoicyCacheContext(),
            @"processes": processes,
        };
        if (!MM5BChoicyCacheValid(cache)) return;
        NSString *path = MM5BChoicyCachePath();
        NSError *error = nil;
        if (![[NSFileManager defaultManager]
                createDirectoryAtPath:path.stringByDeletingLastPathComponent
          withIntermediateDirectories:YES attributes:nil error:&error]) {
            NSLog(@"[Choicy Patch] Cannot create cache directory: %@",
                  error);
            return;
        }
        NSData *data = [NSPropertyListSerialization
            dataWithPropertyList:cache
                          format:NSPropertyListBinaryFormat_v1_0
                         options:0 error:&error];
        if (!data || data.length > 8 * 1024 * 1024 ||
            ![data writeToFile:path options:NSDataWritingAtomic
                         error:&error])
            NSLog(@"[Choicy Patch] Cannot save process cache: %@", error);
    } @catch (__unused NSException *e) {
    }
}

// updateDaemonListIfNeeded(原包):持锁;缓存命中 sendReload 跳过
// orig;已 loaded/loading 不动;否则 orig 扫描后存缓存。
static void MM5BUpdateDaemonListIfNeeded(id self, SEL _cmd) {
    if (!MM5BChoicyOn()) {
        if (mm5bOrigUpdateDaemonList)
            ((void (*)(id, SEL))mm5bOrigUpdateDaemonList)(self, _cmd);
        return;
    }
    NSLock *lock = MM5BChoicyLockFor(self);
    [lock lock];
    @try {
        if (MM5BChoicyLoadCache(self)) {
            SEL reload = NSSelectorFromString(@"sendReloadToObservers");
            if ([self respondsToSelector:reload])
                ((void (*)(id, SEL))objc_msgSend)(self, reload);
            return;
        }
        if (MM5BGetBoolIvar(self, mm5bLoadedIvar) ||
            MM5BGetBoolIvar(self, mm5bLoadingIvar))
            return;
        if (mm5bOrigUpdateDaemonList)
            ((void (*)(id, SEL))mm5bOrigUpdateDaemonList)(self, _cmd);
        if (MM5BGetBoolIvar(self, mm5bLoadedIvar))
            MM5BChoicySaveCache(self);
    } @finally {
        [lock unlock];
    }
}

// viewDidLoad(daemon,原包):orig 前 tryLock 灌缓存。
static void MM5BDaemonViewDidLoad(id self, SEL _cmd) {
    if (MM5BChoicyOn()) {
        Class listCls = objc_getClass("CHPDaemonList");
        id shared = listCls
            ? MM5BMsg(listCls, NSSelectorFromString(@"sharedInstance"))
            : nil;
        if (shared) {
            NSLock *lock = MM5BChoicyLockFor(shared);
            if ([lock tryLock]) {
                @try { MM5BChoicyLoadCache(shared); }
                @finally { [lock unlock]; }
            }
        }
    }
    if (mm5bOrigDaemonViewDidLoad)
        ((void (*)(id, SEL))mm5bOrigDaemonViewDidLoad)(self, _cmd);
}

// 装前校验(原包):方法存在、返回类型首字符、参数个数。
static BOOL MM5BMethodValid(Class cls, SEL sel, char ret, NSUInteger argc) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) return NO;
    char buffer[32] = {0};
    method_getReturnType(m, buffer, sizeof(buffer));
    if (buffer[0] != ret) return NO;
    return method_getNumberOfArguments(m) == argc;
}
static Ivar MM5BObjectIvar(Class cls, const char *name) {
    Ivar ivar = cls ? class_getInstanceVariable(cls, name) : NULL;
    const char *enc = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    return enc && enc[0] == '@' ? ivar : NULL;
}
static Ivar MM5BBoolIvar(Class cls, const char *name) {
    Ivar ivar = cls ? class_getInstanceVariable(cls, name) : NULL;
    const char *enc = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    return enc && (enc[0] == 'B' || enc[0] == 'c') ? ivar : NULL;
}

static void MM5BInstallChoicyPatch(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.Preferences"]) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MMInstallBatch5B();
                    }];
    });
    Class daemonListCls = objc_getClass("CHPDaemonList");
    Class daemonCls = objc_getClass("CHPDaemonListController");
    Class appCls =
        objc_getClass("CHPApplicationListSubcontrollerController");
    Class infoCls = objc_getClass("CHPDaemonInfo");
    if (!daemonListCls || !daemonCls || !appCls || !infoCls) return;
    NSString *bundleID =
        [[NSBundle bundleForClass:daemonListCls] bundleIdentifier];
    if (![bundleID isEqualToString:@"com.opa334.choicyprefs"]) return;

    Class psListCls = objc_getClass("PSListController");
    if (!mm5bSpecifiersIvar)
        mm5bSpecifiersIvar = MM5BObjectIvar(psListCls, "_specifiers");

    // daemon 列表缓存钩子
    if (!mm5bUpdateDaemonListInstalled) {
        Ivar daemonListIvar = MM5BObjectIvar(daemonListCls, "_daemonList");
        Ivar loadedIvar = MM5BBoolIvar(daemonListCls, "_loaded");
        Ivar loadingIvar = MM5BBoolIvar(daemonListCls, "_loading");
        BOOL infoValid = YES;
        for (NSString *prop in @[@"executablePath", @"plistIdentifier",
                                 @"linkedFrameworkIdentifiers"]) {
            SEL getter = NSSelectorFromString(prop);
            NSString *setterName = [NSString stringWithFormat:
                @"set%@%@:", [[prop substringToIndex:1] uppercaseString],
                [prop substringFromIndex:1]];
            if (!MM5BMethodValid(infoCls, getter, '@', 2) ||
                !MM5BMethodValid(infoCls, NSSelectorFromString(setterName),
                                 'v', 3))
                infoValid = NO;
        }
        if (daemonListIvar && loadedIvar && loadingIvar && infoValid &&
            MM5BMethodValid(daemonListCls,
                            NSSelectorFromString(@"updateDaemonListIfNeeded"),
                            'v', 2) &&
            MM5BMethodValid(daemonListCls,
                            NSSelectorFromString(@"sendReloadToObservers"),
                            'v', 2) &&
            MM5BMethodValid(daemonListCls,
                            NSSelectorFromString(@"daemonList"), '@', 2) &&
            [daemonListCls respondsToSelector:
                NSSelectorFromString(@"sharedInstance")] &&
            MM5BMethodValid(daemonCls, @selector(viewDidLoad), 'v', 2)) {
            mm5bDaemonListIvar = daemonListIvar;
            mm5bLoadedIvar = loadedIvar;
            mm5bLoadingIvar = loadingIvar;
            MM5BHook(daemonListCls,
                     NSSelectorFromString(@"updateDaemonListIfNeeded"),
                     (IMP)MM5BUpdateDaemonListIfNeeded,
                     &mm5bOrigUpdateDaemonList, NO, NULL,
                     &mm5bUpdateDaemonListInstalled);
            MM5BHook(daemonCls, @selector(viewDidLoad),
                     (IMP)MM5BDaemonViewDidLoad,
                     &mm5bOrigDaemonViewDidLoad, NO, NULL,
                     &mm5bDaemonViewDidLoadInstalled);
        }
    }
    // daemon 控制器 specifiers/viewWillAppear
    if (mm5bSpecifiersIvar &&
        MM5BMethodValid(daemonCls, @selector(specifiers), '@', 2) &&
        MM5BMethodValid(daemonCls, @selector(viewWillAppear:), 'v', 3)) {
        MM5BHook(daemonCls, @selector(specifiers),
                 (IMP)MM5BDaemonSpecifiers, &mm5bOrigDaemonSpecifiers, NO,
                 NULL, &mm5bDaemonSpecifiersInstalled);
        MM5BHook(daemonCls, @selector(viewWillAppear:),
                 (IMP)MM5BDaemonViewWillAppear,
                 &mm5bOrigDaemonViewWillAppear, NO, NULL,
                 &mm5bDaemonViewWillAppearInstalled);
    }
    // updateSuggestedDaemons
    if (!mm5bUpdateSuggestedInstalled &&
        MM5BMethodValid(daemonCls,
                        NSSelectorFromString(@"updateSuggestedDaemons"),
                        'v', 2)) {
        Ivar suggested = MM5BObjectIvar(daemonCls, "_suggestedDaemons");
        if (suggested) {
            mm5bSuggestedIvar = suggested;
            MM5BHook(daemonCls,
                     NSSelectorFromString(@"updateSuggestedDaemons"),
                     (IMP)MM5BUpdateSuggestedDaemons,
                     &mm5bOrigUpdateSuggested, NO, NULL,
                     &mm5bUpdateSuggestedInstalled);
        }
    }
    // app 列表 specifiers/viewWillAppear
    if (mm5bSpecifiersIvar &&
        MM5BMethodValid(appCls, @selector(specifiers), '@', 2) &&
        MM5BMethodValid(appCls, @selector(viewWillAppear:), 'v', 3)) {
        MM5BHook(appCls, @selector(specifiers), (IMP)MM5BAppSpecifiers,
                 &mm5bOrigAppSpecifiers, NO, NULL,
                 &mm5bAppSpecifiersInstalled);
        MM5BHook(appCls, @selector(viewWillAppear:),
                 (IMP)MM5BAppViewWillAppear, &mm5bOrigAppViewWillAppear,
                 NO, NULL, &mm5bAppViewWillAppearInstalled);
    }
    MM5BChoicyReloadPrefs();
}

#pragma mark - 入口

// 幂等;晚加载补装:首次后自排重试 0.5/2/5/15s + bundle 加载
// 通知(Choicy/KeyBar/LeftPan 私有类),每 hook installed 旗防重复
// swizzle。无 ctor,不建 UIKit 对象(观察者/定时器除外)。
void MMInstallBatch5B(void) {
    // 微信保打开:LeftPan/KeyBar/ChoicyPatch 整批不进微信
    // (此前靠分流不调用,此处明示防其它入口误装)。
    if ([MMBundleID() isEqualToString:@"com.tencent.xin"] ||
        [MMBundleID() isEqualToString:@"com.tencent.mqq"] || [MMBundleID() isEqualToString:@"com.ss.iphone.ugc.Aweme"]) return;
    MMGateInit();
    MM5BInstallKeyBar();
    MM5BInstallLeftPan();
    MM5BInstallChoicyPatch();
    MM5BSweepKeyboardViews();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MMInstallBatch5B();
                    }];
        for (NSNumber *delay in @[@0.5, @2, @5, @15])
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallBatch5B(); });
    });
}
