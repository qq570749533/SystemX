// 系统军刀并入批次1(机制逆向自用户提供的三个原包,干净自写):
//  1. TrollCM 1.1.8        触摸轨迹      touchIndicatorEnabled        默认关
//  2. iOS27StatusBar 1.4.0 iOS27状态栏   ios27StatusBarEnabled        默认关
//  3. NotificationsGroupCount 1.0.6 通知组计数 notificationGroupCountEnabled 默认开
// 门控/工具见 MergedMore.h:MMOn 缺键=开,MMOnDefaultOff 缺键=关,
// MMSwizzle/MMAddMethod/MMBundleID/MMGateInit 照约定使用。
// 私有类一律 objc_getClass/NSClassFromString;IOKit/BackBoardServices
// 只 dlopen+dlsym,不硬链私有框架;签名标量/BOOL/double/CGRect 写准。
// 样式参数继续读原插件偏好文件(装过原版的设置不丢),文件不存在时用
// 原包 postinst 的出厂默认值。开关关闭时走 orig 并主动还原已改的视图。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <string.h>
#import "MergedMore.h"

#pragma mark - 通用工具

static BOOL B1TouchOn(void) { return MMOn(@"touchIndicatorEnabled"); }
static BOOL B1StatusOn(void) { return MMOn(@"ios27StatusBarEnabled"); }
static BOOL B1NGCOn(void) { return MMOn(@"notificationGroupCountEnabled"); }
static BOOL B1IsSB(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static Class B1Cls(const char *name) { return objc_getClass(name); }

static NSMutableDictionary<NSString *, NSValue *> *b1Origs;
static NSMutableSet<NSString *> *b1Installed;
static NSString *B1Key(NSString *cls, NSString *sel) {
    return [NSString stringWithFormat:@"%@|%@", cls, sel];
}
// 幂等安装:方法不存在(类晚加载)返回 NO 供延迟重试;orig 按安装类保存,
// 包装函数用安装类名查 orig,避免子类 own 方法调 super 时自递归。
static BOOL B1Hook(NSString *clsName, NSString *selName, IMP imp) {
    Class cls = NSClassFromString(clsName);
    SEL sel = NSSelectorFromString(selName);
    if (!cls || !sel || !imp) return NO;
    if (!b1Origs) b1Origs = [NSMutableDictionary dictionary];
    if (!b1Installed) b1Installed = [NSMutableSet set];
    NSString *key = B1Key(clsName, selName);
    if ([b1Installed containsObject:key]) return YES;
    if (!class_getInstanceMethod(cls, sel)) return NO;
    IMP orig = NULL;
    if (!MMSwizzle(cls, sel, imp, &orig)) return NO;
    [b1Installed addObject:key];
    if (orig && orig != imp)
        b1Origs[key] = [NSValue valueWithPointer:(void *)orig];
    return YES;
}
// STUI 分支专用:方法须 own、返回 void、参数个数与预期一致才装,
// 防标量/对象返回误写 void(id,SEL)(同原生分支守卫)。
static IMP B1Orig(NSString *clsName, NSString *selName) {
    NSValue *v = b1Origs[B1Key(clsName, selName)];
    return v ? (IMP)[v pointerValue] : NULL;
}
static id B1Prop(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static BOOL B1BoolProp(id obj, NSString *name) {
    if (!obj || !name) return NO;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return NO; }
}
static NSInteger B1IntProp(id obj, NSString *name, BOOL *found) {
    if (found) *found = NO;
    if (!obj || !name) return 0;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return 0;
    @try {
        NSInteger v = ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
        if (found) *found = YES;
        return v;
    } @catch (__unused NSException *e) { return 0; }
}
// 沿类链找 ivar 并按类型编码读整数(B/c/C/s/S/i/I/l/L/q/Q)。
static BOOL B1IvarInt(id obj, NSString *name, NSInteger *out) {
    if (!obj || !name) return NO;
    for (Class c = [obj class]; c; c = class_getSuperclass(c)) {
        Ivar iv = class_getInstanceVariable(c, name.UTF8String);
        if (!iv) continue;
        const char *t = ivar_getTypeEncoding(iv);
        if (!t || !t[0]) return NO;
        const void *p = (const char *)(__bridge const void *)obj +
                        ivar_getOffset(iv);
        switch (t[0]) {
            case 'B': case 'c': *out = *(const int8_t *)p; return YES;
            case 'C': *out = *(const uint8_t *)p; return YES;
            case 's': *out = *(const int16_t *)p; return YES;
            case 'S': *out = *(const uint16_t *)p; return YES;
            case 'i': *out = *(const int32_t *)p; return YES;
            case 'I': *out = *(const uint32_t *)p; return YES;
            case 'l': case 'q': *out = *(const int64_t *)p; return YES;
            case 'L': case 'Q': *out = (NSInteger)*(const uint64_t *)p; return YES;
            default: return NO;
        }
    }
    return NO;
}
static BOOL __attribute__((unused)) B1SetIvarBool(id obj, NSString *name, BOOL value) {
    if (!obj || !name) return NO;
    for (Class c = [obj class]; c; c = class_getSuperclass(c)) {
        Ivar iv = class_getInstanceVariable(c, name.UTF8String);
        if (!iv) continue;
        const char *t = ivar_getTypeEncoding(iv);
        if (!t || (t[0] != 'B' && t[0] != 'c' && t[0] != 'C')) return NO;
        *(int8_t *)((char *)(__bridge void *)obj + ivar_getOffset(iv)) =
            value ? 1 : 0;
        return YES;
    }
    return NO;
}
// 原插件偏好文件路径:dladdr 推导当前 jbroot 优先(同 MergedMore.m),
// 再 /var/jb,最后 /var/mobile。rel 形如
// @"/var/mobile/Library/Preferences/com.iosdump.trollcm.plist"。
static NSString *B1JBRootPath(NSString *rel) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)B1JBRootPath, &info) && info.dli_fname) {
        NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                range:NSMakeRange(marker.location + 1,
                                  imagePath.length - marker.location - 1)];
            if (slash.location != NSNotFound)
                [paths addObject:[[imagePath substringToIndex:slash.location]
                                      stringByAppendingString:rel]];
        }
    }
    [paths addObject:[@"/var/jb" stringByAppendingString:rel]];
    [paths addObject:rel];
    for (NSString *p in paths)
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
    return rel;
}
static NSDictionary *B1OrigPrefs(NSString *rel) {
    NSDictionary *d =
        [NSDictionary dictionaryWithContentsOfFile:B1JBRootPath(rel)];
    return [d isKindOfClass:[NSDictionary class]] ? d : nil;
}
static double B1PrefDouble(NSDictionary *p, NSString *k, double def) {
    id v = p[k];
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue]
                                                          : def;
}
static BOOL B1PrefBool(NSDictionary *p, NSString *k, BOOL def) {
    id v = p[k];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : def;
}
static NSInteger B1PrefInt(NSDictionary *p, NSString *k, NSInteger def) {
    id v = p[k];
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue]
                                                           : def;
}
static UIColor *B1ColorFromArray(id v, UIColor *def) {
    if (![v isKindOfClass:[NSArray class]] || [(NSArray *)v count] < 3)
        return def;
    NSArray *a = v;
    double alpha = a.count > 3 ? [a[3] doubleValue] : 1.0;
    return [UIColor colorWithRed:[a[0] doubleValue]
                           green:[a[1] doubleValue]
                            blue:[a[2] doubleValue]
                           alpha:alpha];
}

#pragma mark - 1. 触摸轨迹(TrollCM)
// 原版:SpringBoard 内 IOHIDEventSystemClient 监听 digitizer 事件
// (type 11),在状态栏层级+1000000 的穿透窗口上画圆/图片/表情,
// 移动时按轨迹生成渐隐缩小残影,抬起时放大渐隐。displayMode:
// 0=颜色圆 1=图片(custom_image.png,缺失用 star.fill) 2=表情。

@interface B1TouchWindow : UIWindow
@end
@implementation B1TouchWindow
- (BOOL)_ignoresHitTest { return YES; }
- (BOOL)_canBecomeKeyWindow { return NO; }
- (BOOL)shouldAutorotate { return NO; }
- (BOOL)_isEffectivelyHiddenForKeyWindowStack { return NO; }
- (BOOL)isContentHidden { return NO; }
- (void)setAlphaAndObeyBecauseIAmTheWindowManager:(double)alpha {
    [super setAlpha:1.0];
}
@end
@interface B1TouchRootVC : UIViewController
@end
@implementation B1TouchRootVC
- (BOOL)shouldAutorotate { return NO; }
@end

typedef CFTypeRef B1HIDEventRef;
typedef void (*B1HIDCallback)(void *target, void *refcon,
                              void *sender, B1HIDEventRef event);
static CFTypeRef (*b1HIDClientCreate)(CFAllocatorRef);
static void (*b1HIDClientSchedule)(CFTypeRef, dispatch_queue_t);
static void (*b1HIDClientRegister)(CFTypeRef, B1HIDCallback, void *,
                                    void *, void *);
static uint32_t (*b1HIDGetType)(B1HIDEventRef);
static CFArrayRef (*b1HIDGetChildren)(B1HIDEventRef);
static double (*b1HIDGetFloat)(B1HIDEventRef, uint32_t);
static int64_t (*b1HIDGetInt)(B1HIDEventRef, uint32_t);

static struct {
    BOOL enabled, singleFinger, onlyInRecord, tracking, emojiShowBorder;
    NSInteger displayMode;
    double size, alpha, animDuration, liftScale, borderWidth;
    double emojiBorderWidth, emojiFillAlpha, emojiBorderAlpha;
    UIColor *fillColor, *borderColor, *emojiFillColor, *emojiBorderColor;
    NSString *emojiString;
    UIImage *image;
} b1Touch;
static UIWindow *b1TouchWindow;
static NSMutableDictionary<NSNumber *, CALayer *> *b1TouchLayers;
static NSMutableDictionary<NSNumber *, NSValue *> *b1TouchLastPos;
static NSMutableArray<CALayer *> *b1TrailLayers;
static NSUInteger b1TrailIndex;
static CFTypeRef b1HIDClient;

static void B1TouchUpdateVisibility(void) {
    if (!b1TouchWindow) return;
    BOOL hide = !B1TouchOn() || !b1Touch.enabled;
    if (!hide && b1Touch.onlyInRecord)
        hide = ![UIScreen mainScreen].isCaptured;
    b1TouchWindow.hidden = hide;
}
static void B1TouchClearAll(void);
static void B1TouchLoadPrefs(void) {
    // 原版 TrollCM 是守护进程,application:didFinishLaunching 后才建
    // 窗口/渲染指示图;合并版 ctor 时 SpringBoard 尚未初始化,
    // UIGraphicsBeginImageContextWithOptions(scale=0) 会调
    // +[UIScreen mainScreen] 断言崩溃(卡注销,CI #118 日志实锤)。
    // 场景未就绪时延迟重试,照搬原版启动后时机。
    if (![UIApplication sharedApplication].connectedScenes.count) {
        static BOOL b1TouchLoadPending;
        if (!b1TouchLoadPending) {
            b1TouchLoadPending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                               b1TouchLoadPending = NO;
                               B1TouchLoadPrefs();
                           });
        }
        return;
    }
    NSDictionary *p = B1OrigPrefs(
        @"/var/mobile/Library/Preferences/com.iosdump.trollcm.plist");
    // 出厂默认值取原包 postinst 写入值(代码缺键默认值与之略有出入,
    // 如 onlyShowInRecord 代码缺键=关、postinst=开,以 postinst 为准)。
    b1Touch.enabled = B1PrefBool(p, @"enabled", YES);
    b1Touch.singleFinger = B1PrefBool(p, @"singleFingerMode", NO);
    b1Touch.onlyInRecord = B1PrefBool(p, @"onlyShowInRecord", YES);
    b1Touch.displayMode = B1PrefInt(p, @"displayMode", 0);
    NSString *sizeKey = b1Touch.displayMode == 1 ? @"imageSize"
                        : b1Touch.displayMode == 2 ? @"emojiSize"
                                                   : @"colorSize";
    NSString *alphaKey = b1Touch.displayMode == 1 ? @"imageAlpha"
                         : b1Touch.displayMode == 2 ? @"emojiAlpha"
                                                    : @"colorAlpha";
    NSString *animKey = b1Touch.displayMode == 1 ? @"imageAnimDuration"
                        : b1Touch.displayMode == 2 ? @"emojiAnimDuration"
                                                   : @"colorAnimDuration";
    NSString *liftKey = b1Touch.displayMode == 1 ? @"imageLiftScale"
                        : b1Touch.displayMode == 2 ? @"emojiLiftScale"
                                                   : @"colorLiftScale";
    NSString *trackKey = b1Touch.displayMode == 1 ? @"imageTracking"
                         : b1Touch.displayMode == 2 ? @"emojiTracking"
                                                    : @"colorTracking";
    double defSize = b1Touch.displayMode == 1 ? 80.0
                     : b1Touch.displayMode == 2 ? 60.0 : 34.0;
    double defAlpha = b1Touch.displayMode == 2 ? 0.8 : 0.55;
    b1Touch.size = B1PrefDouble(p, sizeKey, defSize);
    b1Touch.alpha = B1PrefDouble(p, alphaKey, defAlpha);
    b1Touch.animDuration = B1PrefDouble(p, animKey, 0.5);
    b1Touch.liftScale = B1PrefDouble(p, liftKey, 2.0);
    b1Touch.tracking = B1PrefBool(p, trackKey, YES);
    b1Touch.borderWidth = B1PrefDouble(p, @"colorBorderWidth", 4.0);
    b1Touch.fillColor = B1ColorFromArray(
        p[@"fillColor"], [UIColor systemBlueColor]);
    b1Touch.borderColor =
        B1ColorFromArray(p[@"borderColor"], [UIColor whiteColor]);
    b1Touch.emojiString =
        [p[@"emojiString"] isKindOfClass:[NSString class]] &&
                [p[@"emojiString"] length]
            ? p[@"emojiString"] : @"🍎";
    b1Touch.emojiShowBorder = B1PrefBool(p, @"emojiShowBorder", NO);
    b1Touch.emojiBorderWidth = B1PrefDouble(p, @"emojiBorderWidth", 5.0);
    b1Touch.emojiFillAlpha = B1PrefDouble(p, @"emojiFillAlpha", 0.5);
    b1Touch.emojiBorderAlpha = B1PrefDouble(p, @"emojiBorderAlpha", 0.5);
    b1Touch.emojiFillColor = [B1ColorFromArray(
        p[@"emojiFillColor"], [UIColor lightGrayColor])
        colorWithAlphaComponent:b1Touch.emojiFillAlpha];
    b1Touch.emojiBorderColor = [B1ColorFromArray(
        p[@"emojiBorderColor"], [UIColor whiteColor])
        colorWithAlphaComponent:b1Touch.emojiBorderAlpha];
    // 渲染指示图(size x size,scale=0 即设备倍率,同原版)
    double size = MAX(b1Touch.size, 1.0);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
    if (b1Touch.displayMode == 1) {
        NSString *path = B1JBRootPath(
            @"/var/mobile/Library/Preferences/TrollCM/custom_image.png");
        UIImage *img = [UIImage imageWithContentsOfFile:path];
        if (!img) img = [UIImage systemImageNamed:@"star.fill"];
        [img drawInRect:CGRectMake(0, 0, size, size)
              blendMode:kCGBlendModeNormal alpha:1.0];
    } else if (b1Touch.displayMode == 2) {
        if (b1Touch.emojiShowBorder) {
            double bw = b1Touch.emojiBorderWidth;
            UIBezierPath *path = [UIBezierPath
                bezierPathWithOvalInRect:CGRectMake(bw / 2, bw / 2,
                                                    size - bw, size - bw)];
            path.lineWidth = bw;
            [b1Touch.emojiFillColor setFill];
            [b1Touch.emojiBorderColor setStroke];
            [path fill];
            [path stroke];
        }
        UIFont *font = [UIFont systemFontOfSize:size * 0.7];
        NSDictionary *attrs = @{NSFontAttributeName: font};
        CGSize ts = [b1Touch.emojiString sizeWithAttributes:attrs];
        [b1Touch.emojiString
            drawAtPoint:CGPointMake((size - ts.width) / 2,
                                    (size - ts.height) / 2)
         withAttributes:attrs];
    } else {
        double bw = b1Touch.borderWidth;
        UIBezierPath *path = [UIBezierPath
            bezierPathWithOvalInRect:CGRectMake(bw / 2, bw / 2,
                                                size - bw, size - bw)];
        path.lineWidth = bw;
        [b1Touch.fillColor setFill];
        [b1Touch.borderColor setStroke];
        [path fill];
        [path stroke];
    }
    b1Touch.image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    // 已有图层换新图/新尺寸(同原版 reload 时遍历残影池)
    for (CALayer *layer in b1TrailLayers) {
        layer.contents = (__bridge id)b1Touch.image.CGImage;
        layer.bounds = CGRectMake(0, 0, size, size);
    }
    for (CALayer *layer in b1TouchLayers.allValues) {
        layer.contents = (__bridge id)b1Touch.image.CGImage;
        layer.bounds = CGRectMake(0, 0, size, size);
    }
    if (!B1TouchOn() || !b1Touch.enabled) B1TouchClearAll();
    B1TouchUpdateVisibility();
}
static void B1TouchEnsureWindow(void) {
    if (b1TouchWindow) return;
    UIWindowScene *scene = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        Class sbScene = B1Cls("SBWindowScene");
        if ((sbScene && [s isKindOfClass:sbScene]) ||
            [s isKindOfClass:[UIWindowScene class]]) {
            scene = (UIWindowScene *)s;
            break;
        }
    }
    if (!scene) return; // 无 scene 不建死窗/UIScreen 断言
    B1TouchWindow *win = [[B1TouchWindow alloc] initWithWindowScene:scene];
    B1TouchRootVC *vc = [[B1TouchRootVC alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    vc.view.userInteractionEnabled = NO;
    win.rootViewController = vc;
    win.frame = [UIScreen mainScreen].bounds;
    win.windowLevel = UIWindowLevelStatusBar + 1000000.0;
    win.backgroundColor = [UIColor clearColor];
    win.userInteractionEnabled = NO;
    win.layer.zPosition = 999999.0;
    b1TouchWindow = win;
    if (!b1TouchLayers) b1TouchLayers = [NSMutableDictionary dictionary];
    if (!b1TouchLastPos) b1TouchLastPos = [NSMutableDictionary dictionary];
    // 残影池:原版预建 256 个 CALayer 轮转复用
    b1TrailLayers = [NSMutableArray array];
    for (int i = 0; i < 256; i++) {
        CALayer *layer = [CALayer layer];
        layer.bounds = CGRectMake(0, 0, b1Touch.size, b1Touch.size);
        layer.opacity = 0;
        layer.contents = (__bridge id)b1Touch.image.CGImage;
        [win.layer addSublayer:layer];
        [b1TrailLayers addObject:layer];
    }
    B1TouchUpdateVisibility();
}
static void B1TouchRemove(NSInteger touchID) {
    CALayer *layer = b1TouchLayers[@(touchID)];
    [b1TouchLayers removeObjectForKey:@(touchID)];
    [b1TouchLastPos removeObjectForKey:@(touchID)];
    if (!layer) return;
    CABasicAnimation *fade =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(layer.opacity);
    fade.toValue = @0;
    fade.duration = 0.2;
    CABasicAnimation *scale =
        [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @1;
    scale.toValue = @(b1Touch.liftScale);
    scale.duration = 0.2;
    layer.opacity = 0;
    [layer addAnimation:fade forKey:@"fadeOut"];
    [layer addAnimation:scale forKey:@"scaleOut"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{ [layer removeFromSuperlayer]; });
}
static void B1TouchClearAll(void) {
    for (NSNumber *key in b1TouchLayers.allKeys.copy)
        B1TouchRemove(key.integerValue);
}
static void B1TouchSpawnTrail(CGPoint point) {
    if (!b1TrailLayers.count) return;
    CALayer *layer = b1TrailLayers[b1TrailIndex % b1TrailLayers.count];
    b1TrailIndex = (b1TrailIndex + 1) % 256;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [layer removeAllAnimations];
    layer.position = point;
    layer.opacity = (float)b1Touch.alpha;
    layer.transform = CATransform3DIdentity;
    [CATransaction commit];
    CABasicAnimation *fade =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(b1Touch.alpha);
    fade.toValue = @0;
    fade.duration = b1Touch.animDuration;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    CABasicAnimation *scale =
        [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @1;
    scale.toValue = @0.1;
    scale.duration = b1Touch.animDuration;
    scale.fillMode = kCAFillModeForwards;
    scale.removedOnCompletion = NO;
    [layer addAnimation:fade forKey:@"fade"];
    [layer addAnimation:scale forKey:@"scale"];
}
static void B1HIDEventCallback(void *target, void *refcon, void *sender,
                               B1HIDEventRef event) {
    (void)target; (void)refcon; (void)sender;
    if (!event || !b1HIDGetType) return;
    if (!B1TouchOn() || !b1Touch.enabled) {
        if (b1TouchLayers.count) B1TouchClearAll();
        return;
    }
    if (b1TouchWindow && b1TouchWindow.hidden) return;
    if (b1HIDGetType(event) != 11) return; // digitizer
    // 父事件字段 0xb0009:触摸掩码,0 表示全部抬起
    int64_t parentMask = b1HIDGetInt(event, 0xb0009);
    CFArrayRef children = b1HIDGetChildren(event);
    if (!children || CFArrayGetCount(children) < 1) {
        if (!parentMask) B1TouchClearAll();
        return;
    }
    for (CFIndex i = 0; i < CFArrayGetCount(children); i++) {
        B1HIDEventRef child =
            (B1HIDEventRef)CFArrayGetValueAtIndex(children, i);
        if (!child || b1HIDGetType(child) != 11) continue;
        double x = b1HIDGetFloat(child, 0xb0000);
        double y = b1HIDGetFloat(child, 0xb0001);
        int64_t state = b1HIDGetInt(child, 0xb0009);
        int64_t rawID = b1HIDGetInt(child, 0xb0005);
        if (rawID >= 21) rawID = b1HIDGetInt(child, 0xb0006);
        NSInteger touchID = rawID >= 1 ? (NSInteger)rawID + 1 : (NSInteger)i + 1;
        if (!state) { // 抬起
            B1TouchRemove(touchID);
            continue;
        }
        B1TouchEnsureWindow();
        if (!b1TouchWindow || b1TouchWindow.hidden) continue;
        // 归一化坐标(0..2 视为比例)换算到屏幕点,再转窗口坐标
        if (x >= 0 && x <= 2 && y >= 0 && y <= 2) {
            CGRect bounds = [UIScreen mainScreen].bounds;
            double w = MIN(bounds.size.width, bounds.size.height);
            double h = MAX(bounds.size.width, bounds.size.height);
            x *= w;
            y *= h;
        }
        id fixedSpace = B1Prop([UIScreen mainScreen], @"fixedCoordinateSpace");
        if (fixedSpace) {
            CGPoint p = ((CGPoint (*)(id, SEL, CGPoint, id))objc_msgSend)(
                fixedSpace,
                NSSelectorFromString(@"convertPoint:toCoordinateSpace:"),
                CGPointMake(x, y), b1TouchWindow);
            x = p.x; y = p.y;
        }
        if (b1Touch.singleFinger && b1TouchLayers.count &&
            !b1TouchLayers[@(touchID)])
            continue;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        CALayer *layer = b1TouchLayers[@(touchID)];
        if (!layer) {
            layer = [CALayer layer];
            layer.bounds = CGRectMake(0, 0, b1Touch.size, b1Touch.size);
            layer.contents = (__bridge id)b1Touch.image.CGImage;
            layer.opacity = (float)b1Touch.alpha;
            [b1TouchWindow.layer addSublayer:layer];
            b1TouchLayers[@(touchID)] = layer;
        }
        layer.position = CGPointMake(x, y);
        [CATransaction commit];
        if (!b1Touch.tracking) continue;
        NSValue *last = b1TouchLastPos[@(touchID)];
        if (last) {
            CGPoint lp = last.CGPointValue;
            double dx = x - lp.x, dy = y - lp.y;
            if (dx * dx + dy * dy < 40.0) continue; // 原版阈值 dist^2>=40
        }
        b1TouchLastPos[@(touchID)] = [NSValue valueWithCGPoint:CGPointMake(x, y)];
        B1TouchSpawnTrail(CGPointMake(x, y));
    }
    if (!parentMask) B1TouchClearAll();
}
static void B1TouchPrefsChanged(CFNotificationCenterRef c, void *o,
                                CFStringRef n, const void *obj,
                                CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{ B1TouchLoadPrefs(); });
}
static void B1InstallTouch(void) {
    if (!B1IsSB()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            B1TouchPrefsChanged,
            CFSTR("com.iosdump.trollcm.settingschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIScreenCapturedDidChangeNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        B1TouchUpdateVisibility();
                    }];
    });
    B1TouchLoadPrefs();
    if (!B1TouchOn()) {
        B1TouchClearAll();
        B1TouchUpdateVisibility();
        return;
    }
    if (b1HIDClient) return;
    // IOKit 不硬链:dlopen + dlsym(原版硬链 IOKit+BackBoardServices;
    // BackBoardServices 仅为客户端权限,先加载它再建 client)
    dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/"
           "BackBoardServices", RTLD_LAZY);
    void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit",
                      RTLD_LAZY);
    if (!io) return;
    b1HIDClientCreate = dlsym(io, "IOHIDEventSystemClientCreate");
    b1HIDClientSchedule =
        dlsym(io, "IOHIDEventSystemClientScheduleWithDispatchQueue");
    b1HIDClientRegister =
        dlsym(io, "IOHIDEventSystemClientRegisterEventCallback");
    b1HIDGetType = dlsym(io, "IOHIDEventGetType");
    b1HIDGetChildren = dlsym(io, "IOHIDEventGetChildren");
    b1HIDGetFloat = dlsym(io, "IOHIDEventGetFloatValue");
    b1HIDGetInt = dlsym(io, "IOHIDEventGetIntegerValue");
    if (!b1HIDClientCreate || !b1HIDClientSchedule ||
        !b1HIDClientRegister || !b1HIDGetType)
        return;
    b1HIDClient = b1HIDClientCreate(kCFAllocatorDefault);
    if (!b1HIDClient) return;
    b1HIDClientSchedule(b1HIDClient, dispatch_get_main_queue());
    b1HIDClientRegister(b1HIDClient, B1HIDEventCallback, NULL, NULL, NULL);
}

#pragma mark - 2. iOS27 状态栏(iOS27StatusBar)
// 只改电池:信号/Wi-Fi 保持原生,不装任何信号钩子。
// 只改关闭电量百分比时的样式:系统百分比关时电池内显示 iOS27 数字
// 并按 body/pin 色改文字色;系统百分比开时完全走原生,不碰。

static const void *kB1DesiredPctKey = &kB1DesiredPctKey;
static const void *kB1ForcedPctKey = &kB1ForcedPctKey;
static UIColor *B1UsableColor(id obj) {
    if (![obj isKindOfClass:[UIColor class]]) return nil;
    return CGColorGetAlpha([(UIColor *)obj CGColor]) > 0.01 ? obj : nil;
}
#pragma mark 电池
// 系统电量百分比开关直读:用户在设置里关百分比后,状态栏不一定
// 对现有 _UIBatteryView 再调 setShowsPercentage:,关联对象里
// 残留旧的 YES,外侧百分比 label 不隐藏(关闭百分比仍显示实锤)。
// 以 com.apple.springboard 域 SBShowBatteryPercentage 为准。
static BOOL B1SystemShowsPercentage(BOOL *known) {
    if (known) *known = NO;
    CFPreferencesAppSynchronize(CFSTR("com.apple.springboard"));
    CFPropertyListRef v = CFPreferencesCopyAppValue(
        CFSTR("SBShowBatteryPercentage"),
        CFSTR("com.apple.springboard"));
    if (v) {
        BOOL on = NO;
        if (CFGetTypeID(v) == CFBooleanGetTypeID()) {
            on = CFBooleanGetValue((CFBooleanRef)v);
            if (known) *known = YES;
        } else if (CFGetTypeID(v) == CFNumberGetTypeID()) {
            int n = 0;
            CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n);
            on = n != 0;
            if (known) *known = YES;
        }
        CFRelease(v);
        if (known && *known) return on;
    }
    for (NSString *path in @[
            @"/var/jb/var/mobile/Library/Preferences/"
             "com.apple.springboard.plist",
            @"/var/mobile/Library/Preferences/"
             "com.apple.springboard.plist"]) {
        id dict = [NSDictionary dictionaryWithContentsOfFile:path];
        id val = [dict isKindOfClass:[NSDictionary class]]
            ? dict[@"SBShowBatteryPercentage"] : nil;
        if ([val isKindOfClass:[NSNumber class]] ||
            [val isKindOfClass:[NSString class]]) {
            if (known) *known = YES;
            return [val boolValue];
        }
    }
    return NO;
}
static BOOL B1BatteryDesired(UIView *view, BOOL *known) {
    // setter参数是原生当下权威状态,优先于可能滞后的偏好
    NSNumber *n = objc_getAssociatedObject(view, kB1DesiredPctKey);
    if (n) { if (known) *known = YES; return n.boolValue; }
    BOOL sysKnown = NO;
    BOOL sys = B1SystemShowsPercentage(&sysKnown);
    if (sysKnown) {
        if (known) *known = YES;
        return sys;
    }
    // 已强制内显时 ivar 被写 YES,不能反推系统开百分比
    if ([objc_getAssociatedObject(view, kB1ForcedPctKey) boolValue]) {
        if (known) *known = YES;
        return NO;
    }
    NSInteger iv = 0;
    if (B1IvarInt(view, @"_showsPercentage", &iv) ||
        B1IvarInt(view, @"showsPercentage", &iv)) {
        if (known) *known = YES;
        return iv != 0;
    }
    return NO;
}
static void B1BatteryApplyLabel(UIView *view) {
    static BOOL applying;
    if (applying) return;
    BOOL known = NO;
    BOOL show = B1BatteryDesired(view, &known);
    if (!known) return; // 未知系统百分比状态:不碰原生
    // 用户规格:关百分比也要开百分比时的外框,只是无数字。
    // 功能开+系统关:内部强制 showsPercentage=YES 保留开时
    // 外框/宽度,只藏内侧数字标签;系统开:完全原生带数字;
    // 功能关:完全原生。
    BOOL forced = B1StatusOn() && !show;
    BOOL wantIvar = forced ? YES : show;
    NSInteger iv = 0;
    BOOL hasIv = B1IvarInt(view, @"_showsPercentage", &iv) ||
                 B1IvarInt(view, @"showsPercentage", &iv);
    if (!hasIv || ((iv != 0) != wantIvar)) {
        IMP orig = B1Orig(@"_UIBatteryView", @"setShowsPercentage:");
        if (orig) {
            applying = YES;
            ((void (*)(id, SEL, BOOL))orig)(
                view, NSSelectorFromString(@"setShowsPercentage:"),
                wantIvar);
            applying = NO;
        }
        [view setNeedsLayout];
    }
    objc_setAssociatedObject(view, kB1ForcedPctKey, @(forced),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // 外侧百分比文本(电池视图同级的 % label):系统百分比关时
    // 只留电池内 iOS27 数字,外侧必须隐藏;开时恢复原生显隐。
    static const void *kB1OuterHiddenKey = &kB1OuterHiddenKey;
    // 外侧百分比 label 可能嵌在容器里:同级+同级子视图两层都查
    // 外侧百分比可能与电池不在同一容器:向上 3 层祖先全子树查
    // (排除电池自身子树内侧数字),纯数字/% 文本才命中。
    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    UIView *ancestor = view.superview;
    for (int depth = 0; ancestor && depth < 3; depth++) {
        NSMutableArray<UIView *> *stack =
            [NSMutableArray arrayWithArray:ancestor.subviews];
        while (stack.count) {
            UIView *s = stack.lastObject;
            [stack removeLastObject];
            if (s == view) continue;
            [candidates addObject:s];
            [stack addObjectsFromArray:s.subviews];
        }
        ancestor = ancestor.superview;
    }
    for (UIView *sibling in candidates) {
        if (sibling == view) continue;
        NSString *text = nil;
        if ([sibling isKindOfClass:[UILabel class]])
            text = [(UILabel *)sibling text];
        else {
            id t = B1Prop(sibling, @"text");
            if ([t isKindOfClass:[NSString class]]) text = t;
        }
        // 状态栏外侧百分比只显示数字不带%(如 90),旧判定
        // 要求含 % 永远命中不了,关百分比仍显示 90 实锤。
        NSString *trimmed = [text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        BOOL isPercentText = [trimmed containsString:@"%"];
        if (!isPercentText && trimmed.length >= 1 &&
            trimmed.length <= 3) {
            isPercentText = YES;
            for (NSUInteger i = 0; i < trimmed.length; i++) {
                unichar c = [trimmed characterAtIndex:i];
                if (c < '0' || c > '9') { isPercentText = NO; break; }
            }
        }
        if (!isPercentText) continue;
        if (!show) { // 系统关百分比:外侧必藏,与样式开关无关
            if (![objc_getAssociatedObject(sibling, kB1OuterHiddenKey)
                    boolValue]) {
                objc_setAssociatedObject(sibling, kB1OuterHiddenKey,
                    @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                sibling.hidden = YES;
                sibling.alpha = 0;
            }
        } else if ([objc_getAssociatedObject(sibling,
                        kB1OuterHiddenKey) boolValue]) {
            objc_setAssociatedObject(sibling, kB1OuterHiddenKey,
                @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            sibling.hidden = NO;
            sibling.alpha = 1;
        }
    }
    // 内侧数字:percentageLabel + 电池子树内数字/%标签全藏
    // (forced 时只留外框与闪电,无数字);系统开时恢复。
    NSMutableArray<UIView *> *inner =
        [NSMutableArray arrayWithArray:view.subviews];
    UIView *pctLabel = B1Prop(view, @"percentageLabel");
    if ([pctLabel isKindOfClass:[UIView class]] &&
        ![inner containsObject:pctLabel])
        [inner addObject:pctLabel];
    while (inner.count) {
        UIView *s = inner.lastObject;
        [inner removeLastObject];
        [inner addObjectsFromArray:s.subviews];
        BOOL isPct = (s == pctLabel);
        if (!isPct && [s isKindOfClass:[UILabel class]]) {
            NSString *t = [[(UILabel *)s text]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
            if (t.length >= 1 && t.length <= 4) {
                isPct = YES;
                for (NSUInteger i = 0; i < t.length; i++) {
                    unichar c = [t characterAtIndex:i];
                    if ((c < '0' || c > '9') && c != '%') {
                        isPct = NO;
                        break;
                    }
                }
            }
        }
        if (!isPct) continue;
        s.hidden = forced || !show;
        s.alpha = s.hidden ? 0 : 1;
    }
}
static void B1BatterySetShows(id self, SEL _cmd, BOOL shows) {
    objc_setAssociatedObject(self, kB1DesiredPctKey, @(shows),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    IMP orig = B1Orig(@"_UIBatteryView", @"setShowsPercentage:");
    if (!B1StatusOn() || shows) {
        // 功能关,或系统百分比开:完全走原生
        if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, shows);
        B1BatteryApplyLabel(self);
        return;
    }
    // 系统百分比关:orig 传 YES 保留开时外框,数字由 Apply 藏
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, YES);
    SEL s1 = NSSelectorFromString(@"_updateBolt");
    SEL s2 = NSSelectorFromString(
        @"_updateLightningBoltAndPercentagePosition");
    if ([self respondsToSelector:s1])
        ((void (*)(id, SEL))objc_msgSend)(self, s1);
    if ([self respondsToSelector:s2])
        ((void (*)(id, SEL))objc_msgSend)(self, s2);
    B1BatteryApplyLabel(self);
    [(UIView *)self setNeedsLayout];
}
static void B1BatteryBolt(id self, SEL _cmd) {
    IMP orig = B1Orig(@"_UIBatteryView", NSStringFromSelector(_cmd));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    [CATransaction commit];
    if (B1StatusOn()) B1BatteryApplyLabel(self);
}
static void B1BatteryLayout(id self, SEL _cmd) {
    IMP orig = B1Orig(@"_UIBatteryView", @"layoutSubviews");
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    B1BatteryApplyLabel(self);
}
static void B1BatteryTrait(id self, SEL _cmd, id trait) {
    IMP orig = B1Orig(@"_UIBatteryView", @"traitCollectionDidChange:");
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, trait);
    B1BatteryApplyLabel(self);
}
static BOOL B1BatteryShows(id self, SEL _cmd) {
    // getter必须透传真值:撒谎会让原生状态diff以为已切换而跳过
    // setShowsPercentage:,开百分比全黑无数字/关残留都是它。
    IMP orig = B1Orig(@"_UIBatteryView", NSStringFromSelector(_cmd));
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}
static UIColor *B1BatteryTextColor(id self, SEL _cmd) {
    IMP orig = B1Orig(@"_UIBatteryView", @"_batteryTextColor");
    BOOL known = NO;
    BOOL show = B1BatteryDesired(self, &known);
    if (!B1StatusOn() || !known || show) // 只改百分比关时文字色
        return orig ? ((UIColor * (*)(id, SEL))orig)(self, _cmd) : nil;
    UIColor *body = B1UsableColor(B1Prop(self, @"bodyColor"));
    UIColor *pin = B1UsableColor(B1Prop(self, @"pinColor"));
    UIColor *c = body ?: pin;
    if (c) return [c colorWithAlphaComponent:1.0];
    return [[UIColor labelColor]
        resolvedColorWithTraitCollection:[(UIView *)self traitCollection]];
}
static void B1ScanStatusViews(UIView *view);
static void B1InstallStatusBar(void) {
    // 电池(所有进程,类不存在自动跳过)
    B1Hook(@"_UIBatteryView", @"_batteryTextColor", (IMP)B1BatteryTextColor);
    B1Hook(@"_UIBatteryView", @"setShowsPercentage:", (IMP)B1BatterySetShows);
    B1Hook(@"_UIBatteryView", @"_updateBolt", (IMP)B1BatteryBolt);
    B1Hook(@"_UIBatteryView", @"_updateLightningBoltAndPercentagePosition",
           (IMP)B1BatteryBolt);
    B1Hook(@"_UIBatteryView", @"layoutSubviews", (IMP)B1BatteryLayout);
    B1Hook(@"_UIBatteryView", @"traitCollectionDidChange:",
           (IMP)B1BatteryTrait);
    B1Hook(@"_UIBatteryView", @"showsPercentage", (IMP)B1BatteryShows);
    B1Hook(@"_UIBatteryView", @"_currentlyShowsPercentage",
           (IMP)B1BatteryShows);
    // 开关切换后扫一遍现有窗口立即生效/还原(同原版 ctor 扫描)
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in
             [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *win in ((UIWindowScene *)scene).windows)
                B1ScanStatusViews(win);
        }
    });
}
static void B1ScanStatusViews(UIView *view) {
    if (!view) return;
    if ([NSStringFromClass([view class])
            isEqualToString:@"_UIBatteryView"])
        B1BatteryApplyLabel(view);
    for (UIView *sub in view.subviews.copy) B1ScanStatusViews(sub);
}

#pragma mark - 3. 通知组计数(NotificationsGroupCount)
// 原版:SpringBoard 锁屏通知堆栈里,在首条通知的 app 图标右上角
// 加 20pt 圆形角标显示组内通知数(仿 iOS18)。badgeStyle:
// 0=MTMaterialView 毛玻璃 1=随壁纸平均色选黑/白字 2=自定义色
// (isCustomColors 开时强制 2)。组内 >=2 显示,展开/只剩 1 条隐藏。

static const void *kB1BadgeKey = &kB1BadgeKey;
static struct {
    BOOL customColors;
    NSInteger style;
    double shadowOpacity;
    UIColor *bgColor, *textColor;
} b1NGC;

static UIColor *B1HexColor(NSString *hex) {
    if (![hex isKindOfClass:[NSString class]] || !hex.length) return nil;
    NSDictionary *named = @{
        @"red": [UIColor systemRedColor],
        @"orange": [UIColor systemOrangeColor],
        @"yellow": [UIColor systemYellowColor],
        @"green": [UIColor systemGreenColor],
        @"blue": [UIColor systemBlueColor],
        @"teal": [UIColor systemTealColor],
        @"indigo": [UIColor systemIndigoColor],
        @"purple": [UIColor systemPurpleColor],
        @"pink": [UIColor systemPinkColor],
        @"default": [UIColor labelColor],
        @"tertiary": [UIColor tertiaryLabelColor],
    };
    if (named[hex]) return named[hex];
    NSString *s = [hex stringByReplacingOccurrencesOfString:@"#"
                                                  withString:@""];
    if (s.length == 3) {
        NSMutableString *expanded = [NSMutableString string];
        for (NSUInteger i = 0; i < 3; i++) {
            unichar c = [s characterAtIndex:i];
            [expanded appendFormat:@"%C%C", c, c];
        }
        s = expanded;
    }
    if (s.length == 6) s = [s stringByAppendingString:@"ff"];
    if (s.length != 8) return nil;
    unsigned int value = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&value]) return nil;
    return [UIColor colorWithRed:((value >> 24) & 0xff) / 255.0
                           green:((value >> 16) & 0xff) / 255.0
                            blue:((value >> 8) & 0xff) / 255.0
                           alpha:(value & 0xff) / 255.0];
}
static void B1NGCLoadPrefs(void) {
    NSDictionary *p = B1OrigPrefs(
        @"/var/mobile/Library/Preferences/"
        @"com.0xkuj.notificationsgroupcountprefs.plist");
    // 出厂默认值取 postinst(customColors 开、半透明白底白字)
    b1NGC.customColors = B1PrefBool(p, @"isCustomColors", YES);
    b1NGC.style = B1PrefInt(p, @"badgeStyle", 0);
    b1NGC.shadowOpacity = B1PrefDouble(p, @"shadowOpacity", 0.8);
    b1NGC.bgColor = B1HexColor(p[@"badgeBackgroundColor"]) ?:
                    B1HexColor(@"FFFFFF7F");
    b1NGC.textColor = B1HexColor(p[@"badgeTextColor"]) ?:
                      B1HexColor(@"FFFFFF");
}
@interface B1BadgeView : UIView
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UIView *blurView; // MTMaterialView
@property (nonatomic, copy) NSString *badgeText;
- (instancetype)initWithBadgeText:(NSString *)text
                       badgeColor:(UIColor *)badgeColor
                        textColor:(UIColor *)textColor
                            style:(NSUInteger)style
                    shadowOpacity:(double)shadowOpacity;
- (void)setBadgeText:(NSString *)text;
@end
@implementation B1BadgeView
- (instancetype)initWithBadgeText:(NSString *)text
                       badgeColor:(UIColor *)badgeColor
                        textColor:(UIColor *)textColor
                            style:(NSUInteger)style
                    shadowOpacity:(double)shadowOpacity {
    self = [super init];
    if (!self) return nil;
    if (style == 0) {
        self.clipsToBounds = YES;
        Class material = B1Cls("MTMaterialView");
        SEL make = NSSelectorFromString(@"materialViewWithRecipe:configuration:");
        if (material && [material respondsToSelector:make]) {
            UIView *blur = ((id (*)(id, SEL, NSInteger, NSInteger))objc_msgSend)(
                material, make, 6, 1);
            if ([blur isKindOfClass:[UIView class]]) {
                _blurView = blur;
                SEL setWeighting = NSSelectorFromString(@"setWeighting:");
                if ([blur respondsToSelector:setWeighting])
                    ((void (*)(id, SEL, double))objc_msgSend)(
                        blur, setWeighting, 1.0);
                SEL setDynamic = NSSelectorFromString(@"setRecipeDynamic:");
                if ([blur respondsToSelector:setDynamic])
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(
                        blur, setDynamic, YES);
                SEL setZoom = NSSelectorFromString(@"setZoomEnabled:");
                if ([blur respondsToSelector:setZoom])
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(
                        blur, setZoom, YES);
                blur.translatesAutoresizingMaskIntoConstraints = NO;
                [self addSubview:blur];
                [NSLayoutConstraint activateConstraints:@[
                    [blur.leadingAnchor
                        constraintEqualToAnchor:self.leadingAnchor],
                    [blur.trailingAnchor
                        constraintEqualToAnchor:self.trailingAnchor],
                    [blur.topAnchor constraintEqualToAnchor:self.topAnchor],
                    [blur.bottomAnchor
                        constraintEqualToAnchor:self.bottomAnchor],
                ]];
            }
        }
        if (!_blurView) self.backgroundColor = badgeColor;
    } else {
        self.backgroundColor = badgeColor;
    }
    _badgeLabel = [[UILabel alloc] initWithFrame:self.bounds];
    _badgeLabel.textAlignment = NSTextAlignmentCenter;
    _badgeLabel.textColor = textColor ?: [UIColor whiteColor];
    _badgeLabel.font = [UIFont boldSystemFontOfSize:13];
    _badgeLabel.adjustsFontSizeToFitWidth = YES;
    _badgeLabel.minimumScaleFactor = 0.5;
    _badgeLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                   UIViewAutoresizingFlexibleHeight;
    [self addSubview:_badgeLabel];
    [self setBadgeText:text];
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOffset = CGSizeMake(0, 2);
    self.layer.shadowRadius = 3;
    self.layer.shadowOpacity = (float)shadowOpacity;
    self.clipsToBounds = NO;
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat radius = self.frame.size.height * 0.5;
    if (_blurView) _blurView.layer.cornerRadius = radius;
    else self.layer.cornerRadius = radius;
    if (B1BoolProp(self.superview, @"isNotificationContentViewHidden"))
        _badgeLabel.text = @"0";
}
- (void)setBadgeText:(NSString *)text {
    _badgeText = [text copy];
    _badgeLabel.text = text;
    self.hidden = !text.length || [text isEqualToString:@"0"];
    _badgeLabel.font = [UIFont
        boldSystemFontOfSize:text.integerValue >= 10 ? 11.5 : 13];
}
- (NSString *)getBadgeText { return _badgeLabel.text; }
@end

static UIView *B1ShortLookBadgeHost(id listCell) {
    id vc = B1Prop(listCell, @"contentViewController");
    id shortLook = B1Prop(vc, @"_notificationShortLookViewIfLoaded");
    return [shortLook isKindOfClass:[UIView class]] ? shortLook : nil;
}
static NSArray *B1VisibleCells(UIView *listView) {
    id visible = B1Prop(listView, @"visibleViews");
    if ([visible isKindOfClass:[NSDictionary class]])
        return [(NSDictionary *)visible allValues];
    if ([visible isKindOfClass:[NSArray class]]) return visible;
    return @[];
}
static void B1NGCDeleteBadges(UIView *listView) {
    for (id cell in B1VisibleCells(listView)) {
        UIView *host = B1ShortLookBadgeHost(cell);
        if (!host) continue;
        B1BadgeView *badge = objc_getAssociatedObject(host, kB1BadgeKey);
        [badge setBadgeText:@"0"];
    }
}
static void B1NGCUpdateBadge(UIView *listView) {
    if (!listView) return;
    if (!B1NGCOn()) { B1NGCDeleteBadges(listView); return; }
    BOOL grouped = B1BoolProp(listView, @"isGrouped");
    BOOL found = NO;
    NSInteger count = B1IntProp(listView, @"count", &found);
    if (!found) {
        NSInteger iv = 0;
        if (B1IvarInt(listView, @"_count", &iv)) count = iv;
    }
    if (grouped && count >= 2) {
        id first = nil;
        id visible = B1Prop(listView, @"visibleViews");
        if ([visible isKindOfClass:[NSDictionary class]]) {
            // 原版按 key 取首条;键为序号时取最小键
            NSArray *keys = [(NSDictionary *)visible allKeys];
            id best = nil;
            for (id k in keys)
                if (!best || ([k respondsToSelector:@selector(compare:)] &&
                              [k compare:best] == NSOrderedAscending))
                    best = k;
            first = best ? visible[best] : nil;
        } else {
            first = B1VisibleCells(listView).firstObject;
        }
        UIView *host = B1ShortLookBadgeHost(first);
        B1BadgeView *badge = objc_getAssociatedObject(host, kB1BadgeKey);
        [badge setBadgeText:[NSString stringWithFormat:@"%ld",
                                                        (long)count]];
    } else if (!grouped || count == 1) {
        B1NGCDeleteBadges(listView);
    }
}
static void B1NGCUpdateFromGroup(id groupList) {
    id listView = B1Prop(groupList, @"groupListView");
    if ([listView isKindOfClass:[UIView class]])
        B1NGCUpdateBadge(listView);
}
static void B1NGCGroupId(id self, SEL _cmd, id arg) {
    IMP orig = B1Orig(@"NCNotificationGroupList",
                       NSStringFromSelector(_cmd));
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
    B1NGCUpdateFromGroup(self);
}
static void B1NGCGroupVoid(id self, SEL _cmd) {
    IMP orig = B1Orig(@"NCNotificationGroupList",
                       NSStringFromSelector(_cmd));
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    B1NGCUpdateFromGroup(self);
}
static id B1NGCLeading(id self, SEL _cmd) {
    if (@available(iOS 15.0, *)) B1NGCUpdateFromGroup(self);
    IMP orig = B1Orig(@"NCNotificationGroupList",
                       @"leadingNotificationRequest");
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
}
static void B1NGCListLayout(id self, SEL _cmd) {
    IMP orig = B1Orig(@"NCNotificationListView", @"layoutSubviews");
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    B1NGCUpdateBadge(self);
}
static void B1NGCSetVisible(id self, SEL _cmd, id view, NSInteger index) {
    IMP orig = B1Orig(@"NCNotificationListView", @"_setVisibleView:atIndex:");
    if (orig)
        ((void (*)(id, SEL, id, NSInteger))orig)(self, _cmd, view, index);
    B1NGCUpdateBadge(self);
}
static void B1NGCLayoutContent(id self, SEL _cmd) {
    IMP orig = B1Orig(@"NCNotificationShortLookView",
                       @"_layoutNotificationContentView");
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (!B1NGCOn()) {
        B1BadgeView *badge = objc_getAssociatedObject(self, kB1BadgeKey);
        [badge setBadgeText:@"0"];
        return;
    }
    if (objc_getAssociatedObject(self, kB1BadgeKey)) return;
    UIColor *bg = nil, *text = nil;
    NSUInteger style = (NSUInteger)MAX(b1NGC.style, 0);
    if (b1NGC.customColors) {
        bg = b1NGC.bgColor;
        text = b1NGC.textColor;
        style = 2;
    } else if (b1NGC.style == 1) {
        Class wallpaper = B1Cls("SBWallpaperController");
        id shared = wallpaper ? B1Prop(wallpaper, @"sharedInstance") : nil;
        SEL avg = NSSelectorFromString(@"averageColorForVariant:");
        UIColor *average = nil;
        if ([shared respondsToSelector:avg])
            average = ((id (*)(id, SEL, NSInteger))objc_msgSend)(
                shared, avg, 0);
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if ([average isKindOfClass:[UIColor class]] &&
            [average getRed:&r green:&g blue:&b alpha:&a]) {
            double luminance = 0.299 * r + 0.587 * g + 0.114 * b;
            text = luminance > 0.5 ? [UIColor blackColor]
                                   : [UIColor whiteColor];
        }
    }
    id content = B1Prop(self, @"_notificationContentView");
    if (![content isKindOfClass:[UIView class]]) return;
    UIView *icon = nil;
    for (Class c = [content class]; c && !icon;
         c = class_getSuperclass(c)) {
        Ivar iv = class_getInstanceVariable(c, "_badgedIconView");
        if (iv) {
            id v = object_getIvar(content, iv);
            if ([v isKindOfClass:[UIView class]]) icon = v;
        }
    }
    if (!icon) return;
    B1BadgeView *badge =
        [[B1BadgeView alloc] initWithBadgeText:@"0"
                                    badgeColor:bg
                                     textColor:text
                                         style:style
                                 shadowOpacity:b1NGC.shadowOpacity];
    objc_setAssociatedObject(self, kB1BadgeKey, badge,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [(UIView *)self addSubview:badge];
    BOOL ios16 = NO;
    if (@available(iOS 16.0, *)) ios16 = YES;
    [NSLayoutConstraint activateConstraints:@[
        [badge.widthAnchor constraintEqualToConstant:20],
        [badge.heightAnchor constraintEqualToConstant:20],
        [badge.trailingAnchor
            constraintEqualToAnchor:icon.trailingAnchor
                           constant:ios16 ? 5 : 4],
        [badge.topAnchor constraintEqualToAnchor:icon.topAnchor
                                        constant:ios16 ? -8 : -6],
    ]];
}
static void B1NGCSetContentHidden(id self, SEL _cmd, BOOL hidden) {
    IMP orig = B1Orig(@"NCNotificationShortLookView",
                       @"setNotificationContentViewHidden:");
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, hidden);
    if (hidden) {
        B1BadgeView *badge = objc_getAssociatedObject(self, kB1BadgeKey);
        [badge setBadgeText:@"0"];
    }
}
static void B1InstallNGC(void) {
    if (!B1IsSB()) return;
    B1NGCLoadPrefs();
    B1Hook(@"NCNotificationGroupList", @"insertNotificationRequest:",
           (IMP)B1NGCGroupId);
    B1Hook(@"NCNotificationGroupList", @"_toggleGroupedState",
           (IMP)B1NGCGroupVoid);
    B1Hook(@"NCNotificationGroupList", @"toggleGroupedState",
           (IMP)B1NGCGroupVoid);
    B1Hook(@"NCNotificationGroupList",
           @"_reloadNotificationViewForNotificationRequest:",
           (IMP)B1NGCGroupId);
    B1Hook(@"NCNotificationGroupList", @"leadingNotificationRequest",
           (IMP)B1NGCLeading);
    B1Hook(@"NCNotificationListView", @"layoutSubviews",
           (IMP)B1NGCListLayout);
    B1Hook(@"NCNotificationListView", @"_setVisibleView:atIndex:",
           (IMP)B1NGCSetVisible);
    B1Hook(@"NCNotificationShortLookView", @"_layoutNotificationContentView",
           (IMP)B1NGCLayoutContent);
    B1Hook(@"NCNotificationShortLookView",
           @"setNotificationContentViewHidden:",
           (IMP)B1NGCSetContentHidden);
}

#pragma mark - 入口

// 集成:宿主 prefschanged 回调目前只调 MMInstallAll/MMInstallMore2/3,
// 须把 MMInstallBatch1 加入回调(或在 MMInstallAll 里调用),开关切换
// 才会即时生效;ctor 单独调用只保证启动时装上。两者都调安全(幂等)。
void MMInstallBatch1(void) {
    if (SBXIsGuardedFamily()) return;
    MMGateInit();
    B1InstallTouch();
    B1InstallStatusBar();
    B1InstallNGC();
}
void MMInstallBatch1Ctor(void) {
    if (SBXIsGuardedFamily()) return;
    MMGateInit();
    // ctor 内不碰 UIKit/渲染(触摸轨迹 scale=0 渲染曾卡注销):
    // 安装移主队列异步,延迟重试兜底晚加载类。
    dispatch_async(dispatch_get_main_queue(), ^{ MMInstallBatch1(); });
    // 私有类可能晚加载:同宿主节奏延迟重试,安装本身幂等
    for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW,
                          (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ MMInstallBatch1(); });
    }
}
