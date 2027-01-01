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
static BOOL B1HookVoid(NSString *clsName, NSString *selName, IMP imp,
                       unsigned argCount) {
    Class cls = NSClassFromString(clsName);
    SEL sel = NSSelectorFromString(selName);
    if (!cls || !sel) return NO;
    unsigned count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL ok = NO;
    for (unsigned i = 0; i < count; i++) {
        if (method_getName(methods[i]) != sel) continue;
        if (method_getNumberOfArguments(methods[i]) != argCount) break;
        char *ret = method_copyReturnType(methods[i]);
        ok = ret && ret[0] == 'v' && ret[1] == '\0';
        if (ret) free(ret);
        break;
    }
    if (methods) free(methods);
    return ok && B1Hook(clsName, selName, imp);
}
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
static BOOL B1SetIvarBool(id obj, NSString *name, BOOL value) {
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
    B1TouchWindow *win = scene
        ? [[B1TouchWindow alloc] initWithWindowScene:scene]
        : [[B1TouchWindow alloc]
              initWithFrame:[UIScreen mainScreen].bounds];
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
// 原版无偏好,常开:信号/Wi-Fi/双卡视图上叠加自绘 iOS27 字形图,
// 隐藏原生条/弧;电池强制 showsPercentage 并按 body/pin 色改百分比
// 文字色。iOS16 走 _UIStatusBar* 类,iOS17+ 走 STUIStatusBar* 类,
// 电池 _UIBatteryView 两者都装。字形几何照原版描摹贝塞尔参数逆向
// 还原,颜色/格数/隐藏与还原逻辑照原版。

static const void *kB1OverlayKey = &kB1OverlayKey;
static const void *kB1ActiveColorKey = &kB1ActiveColorKey;
static const void *kB1DesiredPctKey = &kB1DesiredPctKey;
static const void *kB1NetworkIconKey = &kB1NetworkIconKey;
static const void *kB1RenderedKey = &kB1RenderedKey;
static const void *kB1BarsKey = &kB1BarsKey;
static const void *kB1GlyphKey = &kB1GlyphKey;
static const NSInteger kB1OverlayTag = 0x4d4d4231;

static NSInteger B1SignalKind(UIView *view) { // 0 无 1 WiFi 2 蜂窝 3 双卡
    if (!view) return 0;
    NSString *name = NSStringFromClass([view class]);
    if ([name containsString:@"DualCellularSignal"] ||
        ([view respondsToSelector:NSSelectorFromString(@"topSignalView")] &&
         [view respondsToSelector:NSSelectorFromString(@"bottomSignalView")]))
        return 3;
    if (![name containsString:@"StatusBar"] ||
        ![name containsString:@"Signal"])
        return 0;
    if ([name containsString:@"Wifi"] || [name containsString:@"WiFi"])
        return 1;
    if ([name containsString:@"Cellular"]) return 2;
    return 2;
}
static NSInteger B1ActiveBars(UIView *view) {
    if (!view) return 0;
    BOOL found = NO;
    NSInteger v = B1IntProp(view, @"numberOfActiveBars", &found);
    if (!found) {
        for (NSString *ivar in @[@"_numberOfActiveBars", @"numberOfActiveBars",
                                 @"_activeBars", @"activeBars",
                                 @"_displayValue"]) {
            if (B1IvarInt(view, ivar, &v)) { found = YES; break; }
        }
    }
    if (!found) return 0;
    return MAX(0, MIN(v, 4));
}
static UIColor *B1UsableColor(id obj) {
    if (![obj isKindOfClass:[UIColor class]]) return nil;
    return CGColorGetAlpha([(UIColor *)obj CGColor]) > 0.01 ? obj : nil;
}
static UIColor *B1SignalColor(UIView *view) {
    UIColor *c = B1UsableColor(
        objc_getAssociatedObject(view, kB1ActiveColorKey));
    if (c) return c;
    c = B1UsableColor(B1Prop(view, @"activeColor"));
    if (c) return c;
    // 沿祖先找状态栏 styleAttributes 的颜色(同原版)
    for (UIView *v = view; v; v = v.superview) {
        id attrs = B1Prop(v, @"styleAttributes");
        if (attrs) {
            for (NSString *k in @[@"imageTintColor", @"textColor",
                                  @"foregroundColor"]) {
                c = B1UsableColor(B1Prop(attrs, k));
                if (c) return c;
            }
        }
        NSString *n = NSStringFromClass([v class]);
        if ([n isEqualToString:@"STUIStatusBar"] ||
            [n isEqualToString:@"_UIStatusBar"])
            break;
    }
    return view.traitCollection.userInterfaceStyle ==
                   UIUserInterfaceStyleLight
               ? [UIColor blackColor]
               : [UIColor whiteColor];
}
// 字形几何照原版 iOS27StatusBar 1.4.0 逆向参数(设计画布坐标):
// 蜂窝 72x54,单卡 SingleSIM 高柱/双卡上排 Cellular 短柱+下排
// Cellular2 等高小柱,柱宽 12.8、圆角 6.4、未激活 alpha 0.26;
// Wi-Fi 67x50,两道贝塞尔弧(线宽 12.8/9.0)+贝塞尔圆点,
// 未激活 alpha 0.4。旧版近似重绘(等比柱高/三道圆弧)与原版
// 差别大:双卡下排应等高、Wi-Fi 应两道弧。
static void B1DrawBar(CGContextRef ctx, CGFloat x, CGFloat y, CGFloat h,
                      CGFloat alpha) {
    CGContextSetRGBFillColor(ctx, 1, 1, 1, alpha);
    CGPathRef path = CGPathCreateWithRoundedRect(
        CGRectMake(x, y, 12.8, h), 6.4, 6.4, NULL);
    CGContextAddPath(ctx, path);
    CGContextFillPath(ctx);
    CGPathRelease(path);
}
static void B1DrawCellularRow(CGContextRef ctx, NSInteger active,
                              const CGFloat *ys, const CGFloat *hs) {
    static const CGFloat xs[4] = {-2.95, 18.0, 40.45, 62.15};
    for (NSInteger i = 0; i < 4; i++)
        B1DrawBar(ctx, xs[i], ys[i], hs[i], i < active ? 1.0 : 0.26);
}
static void B1DrawWifiArc(CGContextRef ctx, CGFloat x0, CGFloat y0,
                          CGFloat c1x, CGFloat c1y, CGFloat c2x,
                          CGFloat c2y, CGFloat topY, CGFloat lineWidth,
                          CGFloat alpha) {
    CGContextSetRGBStrokeColor(ctx, 1, 1, 1, alpha);
    CGContextSetLineWidth(ctx, lineWidth);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, x0, y0);
    CGContextAddCurveToPoint(ctx, c1x, c1y, c2x, c2y, 33.5, topY);
    CGContextAddCurveToPoint(ctx, 67.0 - c2x, c2y, 67.0 - c1x, c1y,
                             67.0 - x0, y0);
    CGContextStrokePath(ctx);
}
static UIImage *B1GlyphImage(NSInteger kind, NSInteger active,
                             NSInteger active2, CGSize size) {
    if (size.width < 1 || size.height < 1) return nil;
    UIGraphicsBeginImageContextWithOptions(size, NO, 0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) { UIGraphicsEndImageContext(); return nil; }
    CGContextSetShouldAntialias(ctx, YES);
    CGContextSetAllowsAntialiasing(ctx, YES);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    if (kind == 1) { // Wi-Fi:两道弧 + 圆点,active 0..3
        // 原版图 (w+1.5)x(h+2) 居中贴回 w x h,等效变换如下
        CGContextScaleCTM(ctx, size.width / (size.width + 1.5),
                          size.height / (size.height + 2.0));
        CGContextTranslateCTM(ctx, 0.75, 1.0);
        CGContextScaleCTM(ctx, size.width / 67.0, size.height / 50.0);
        B1DrawWifiArc(ctx, 5.4, 15.9, 12.7, 8.9, 22.9, 5.35, 5.35,
                      12.8, active == 3 ? 1.0 : 0.4);
        B1DrawWifiArc(ctx, 16.73, 27.85, 21.3, 24.8, 26.6, 22.4, 22.4,
                      9.0, active > 1 ? 1.0 : 0.4);
        CGContextSetRGBFillColor(ctx, 1, 1, 1, active == 0 ? 0.4 : 1.0);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, 33.5, 35.65);
        CGContextAddCurveToPoint(ctx, 28.53875, 35.65, 24.05, 38.3575,
                                 24.05, 41.35);
        CGContextAddCurveToPoint(ctx, 24.05, 42.4, 29.41, 49.15,
                                 33.5, 49.65);
        CGContextAddCurveToPoint(ctx, 37.59, 49.15, 42.95, 42.4,
                                 42.95, 41.35);
        CGContextAddCurveToPoint(ctx, 42.95, 38.3575, 38.46125, 35.65,
                                 33.5, 35.65);
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else {
        // 蜂窝/双卡:原版把字形尺寸钳到 4:3 并居中,图 (w+2.5)x(h+2)
        CGFloat w = size.width, h = size.height;
        if (w / h > 4.0 / 3.0) w = h * 4.0 / 3.0;
        else h = w * 3.0 / 4.0;
        CGContextTranslateCTM(ctx, (size.width - w) / 2,
                              (size.height - h) / 2);
        CGContextScaleCTM(ctx, w / (w + 2.5), h / (h + 2.0));
        CGContextTranslateCTM(ctx, 1.25, 1.0);
        CGContextScaleCTM(ctx, w / 72.0, h / 54.0);
        if (kind == 3) { // 双卡:上排短柱 + 下排等高小柱
            static const CGFloat topY[4] = {16.3, 11.7, 5.9, 0.7};
            static const CGFloat topH[4] = {17.3, 21.9, 27.7, 32.9};
            static const CGFloat botY[4] = {38.8, 38.8, 38.8, 38.8};
            static const CGFloat botH[4] = {14.7, 14.7, 14.7, 14.7};
            B1DrawCellularRow(ctx, active, topY, topH);
            B1DrawCellularRow(ctx, active2, botY, botH);
        } else { // 单卡高柱
            static const CGFloat ys[4] = {29.0, 22.0, 13.0, 5.0};
            static const CGFloat hs[4] = {22.0, 29.0, 38.0, 46.0};
            B1DrawCellularRow(ctx, active, ys, hs);
        }
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}
static void B1HideNative(UIView *view, BOOL hide) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == kB1OverlayTag) continue;
        if (sub.hidden != hide) sub.hidden = hide;
        CGFloat alpha = hide ? 0 : 1;
        if (sub.alpha != alpha) sub.alpha = alpha;
        B1HideNative(sub, hide);
    }
    for (CALayer *layer in view.layer.sublayers) {
        if (layer == [objc_getAssociatedObject(view, kB1OverlayKey) layer])
            continue;
        [layer removeAllAnimations];
        if (layer.hidden != hide) layer.hidden = hide;
        float opacity = hide ? 0 : 1;
        if (layer.opacity != opacity) layer.opacity = opacity;
    }
}
// 渲染重入守卫:渲染里改 tintColor/hidden/alpha 会同步反触发
// _colorsDidChange/layoutSubviews 钩子,嵌套渲染只跳过渲染段
// (各钩子的 orig 照常先行),防与 B1NativeUpdate 无限互递归爆栈。
static BOOL b1Rendering;
static NSMutableArray<UIView *> *b1PendingViews;
static NSMutableSet<UIView *> *b1PendingRestore;
static void B1RenderSignalImpl(UIView *view);
static void B1RestoreSignalImpl(UIView *view);
static void B1DrainPending(void) {
    // 嵌套期间被跳过的其他信号视图补渲染,上限防异常情况下自激循环
    for (NSInteger i = 0; i < 8 && b1PendingViews.count; i++) {
        UIView *v = b1PendingViews.firstObject;
        [b1PendingViews removeObjectAtIndex:0];
        if ([b1PendingRestore containsObject:v]) {
            [b1PendingRestore removeObject:v];
            B1RestoreSignalImpl(v);
        } else {
            B1RenderSignalImpl(v);
        }
    }
    [b1PendingViews removeAllObjects];
    [b1PendingRestore removeAllObjects];
}
static void B1EnqueuePending(UIView *view, BOOL restore) {
    if (!view) return;
    if (!b1PendingViews) b1PendingViews = [NSMutableArray array];
    if (!b1PendingRestore) b1PendingRestore = [NSMutableSet set];
    if (![b1PendingViews containsObject:view])
        [b1PendingViews addObject:view];
    if (restore) [b1PendingRestore addObject:view];
    else [b1PendingRestore removeObject:view];
}
static void B1RenderSignal(UIView *view);
static void B1RestoreSignalImpl(UIView *view) {
    if (!view) return;
    UIImageView *overlay = objc_getAssociatedObject(view, kB1OverlayKey);
    if (overlay) {
        [overlay removeFromSuperview];
        objc_setAssociatedObject(view, kB1OverlayKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(view, kB1RenderedKey)) {
        objc_setAssociatedObject(view, kB1RenderedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kB1GlyphKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        B1HideNative(view, NO);
        view.layer.contents = nil;
        [view setNeedsDisplay];
        [view setNeedsLayout];
    }
}
static void B1RestoreSignal(UIView *view) {
    if (b1Rendering) { B1EnqueuePending(view, YES); return; }
    b1Rendering = YES;
    @try { B1RestoreSignalImpl(view); B1DrainPending(); }
    @finally { b1Rendering = NO; }
}
static void B1RenderSignalImpl(UIView *view) {
    if (!view || ![NSThread isMainThread]) return;
    if (!B1StatusOn()) { B1RestoreSignalImpl(view); return; }
    NSInteger kind = B1SignalKind(view);
    if (!kind) return;
    // 双卡顶层只画双排;其 top/bottom 子视图不单独画(同原版)
    if (kind != 3) {
        for (UIView *v = view.superview; v; v = v.superview)
            if (B1SignalKind(v) == 3) return;
    }
    CGRect bounds = view.bounds;
    if (bounds.size.width < 0.1 || bounds.size.height < 0.1) return;
    NSInteger active = B1ActiveBars(view), active2 = 0;
    if (kind == 3) {
        UIView *top = B1Prop(view, @"topSignalView");
        if (!top) {
            id iv = nil;
            for (Class c = [view class]; c && !iv;
                 c = class_getSuperclass(c)) {
                Ivar var = class_getInstanceVariable(c, "_topSignalView");
                if (var) iv = object_getIvar(view, var);
            }
            top = [iv isKindOfClass:[UIView class]] ? iv : nil;
        }
        UIView *bottom = B1Prop(view, @"bottomSignalView");
        if (!bottom) {
            id iv = nil;
            for (Class c = [view class]; c && !iv;
                 c = class_getSuperclass(c)) {
                Ivar var = class_getInstanceVariable(c, "_bottomSignalView");
                if (var) iv = object_getIvar(view, var);
            }
            bottom = [iv isKindOfClass:[UIView class]] ? iv : nil;
        }
        if (top || bottom) {
            active = B1ActiveBars(top);
            active2 = B1ActiveBars(bottom);
        }
    }
    if (kind == 1) active = MIN(active, 3);
    NSString *glyphKey = [NSString stringWithFormat:@"%ld|%ld|%ld|%.1fx%.1f",
        (long)kind, (long)active, (long)active2,
        bounds.size.width, bounds.size.height];
    UIImageView *existing = objc_getAssociatedObject(view, kB1OverlayKey);
    UIImage *img = nil;
    if (existing.image &&
        [objc_getAssociatedObject(view, kB1GlyphKey) isEqual:glyphKey])
        img = existing.image;
    else
        img = B1GlyphImage(kind, active, active2, bounds.size);
    if (!img) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    view.layer.contents = nil;
    B1HideNative(view, YES);
    UIImageView *overlay = objc_getAssociatedObject(view, kB1OverlayKey);
    if (!overlay) {
        overlay = [[UIImageView alloc] initWithFrame:bounds];
        overlay.tag = kB1OverlayTag;
        overlay.contentMode = UIViewContentModeScaleAspectFit;
        overlay.userInteractionEnabled = NO;
        overlay.clipsToBounds = NO;
        overlay.isAccessibilityElement = NO;
        overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                   UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(view, kB1OverlayKey, overlay,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (overlay.superview != view) [view addSubview:overlay];
    if (overlay.hidden) overlay.hidden = NO;
    if (overlay.alpha != 1) overlay.alpha = 1;
    if (!CGRectEqualToRect(overlay.frame, bounds)) overlay.frame = bounds;
    if (overlay.image != img) overlay.image = img;
    objc_setAssociatedObject(view, kB1GlyphKey, glyphKey,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIColor *tint = B1SignalColor(view);
    if (![overlay.tintColor isEqual:tint]) overlay.tintColor = tint;
    if (view.subviews.lastObject != overlay)
        [view bringSubviewToFront:overlay];
    objc_setAssociatedObject(view, kB1RenderedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [CATransaction commit];
}
static void B1RenderSignal(UIView *view) {
    if (b1Rendering) { B1EnqueuePending(view, NO); return; }
    b1Rendering = YES;
    @try { B1RenderSignalImpl(view); B1DrainPending(); }
    @finally { b1Rendering = NO; }
}
// 通用信号 hook 处理:orig 先行(关时只走 orig 并还原),开时再渲染。
static void B1SignalHook0(id self, NSString *cls, NSString *sel) {
    IMP orig = B1Orig(cls, sel);
    if (orig) ((void (*)(id, SEL))orig)(self, NSSelectorFromString(sel));
    if (B1StatusOn()) B1RenderSignal(self);
    else B1RestoreSignal(self);
}
static void B1SignalHookId(id self, NSString *cls, NSString *sel, id arg) {
    if ([sel isEqualToString:@"setActiveColor:"] && B1StatusOn()) {
        UIColor *c = B1UsableColor(arg);
        if (c)
            objc_setAssociatedObject(self, kB1ActiveColorKey, c,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    IMP orig = B1Orig(cls, sel);
    if (orig)
        ((void (*)(id, SEL, id))orig)(self, NSSelectorFromString(sel), arg);
    if (B1StatusOn()) B1RenderSignal(self);
    else B1RestoreSignal(self);
}
#define B1_WRAP0(NAME, CLSNAME, SELNAME) \
    static void NAME(id self, SEL _cmd) { \
        (void)_cmd; B1SignalHook0(self, @CLSNAME, @SELNAME); }
#define B1_WRAPID(NAME, CLSNAME, SELNAME) \
    static void NAME(id self, SEL _cmd, id arg) { \
        (void)_cmd; B1SignalHookId(self, @CLSNAME, @SELNAME, arg); }
// _UIStatusBar*(iOS16)
B1_WRAP0(B1UILayout, "_UIStatusBarSignalView", "layoutSubviews")
B1_WRAP0(B1UIDidMove, "_UIStatusBarSignalView", "didMoveToWindow")
B1_WRAPID(B1UITrait, "_UIStatusBarSignalView", "traitCollectionDidChange:")
B1_WRAPID(B1UIActiveColor, "_UIStatusBarSignalView", "setActiveColor:")
B1_WRAP0(B1UIWifiLayout, "_UIStatusBarWifiSignalView", "layoutSubviews")
B1_WRAP0(B1UIWifiDidMove, "_UIStatusBarWifiSignalView", "didMoveToWindow")
B1_WRAPID(B1UIWifiActiveColor, "_UIStatusBarWifiSignalView", "setActiveColor:")
B1_WRAPID(B1UIWifiStyle, "_UIStatusBarWifiSignalView", "applyStyleAttributes:")
B1_WRAP0(B1UICellLayout, "_UIStatusBarCellularSignalView", "layoutSubviews")
B1_WRAP0(B1UICellDidMove, "_UIStatusBarCellularSignalView", "didMoveToWindow")
B1_WRAP0(B1UIDualLayout, "_UIStatusBarDualCellularSignalView", "layoutSubviews")
B1_WRAP0(B1UIDualDidMove, "_UIStatusBarDualCellularSignalView", "didMoveToWindow")
B1_WRAPID(B1UIDualTrait, "_UIStatusBarDualCellularSignalView", "traitCollectionDidChange:")
// STUIStatusBar*(iOS17+ 及 SpringBoard 状态栏)
B1_WRAP0(B1STLayout, "STUIStatusBarSignalView", "layoutSubviews")
B1_WRAPID(B1STActiveColor, "STUIStatusBarSignalView", "setActiveColor:")
B1_WRAP0(B1STCellLayout, "STUIStatusBarCellularSignalView", "layoutSubviews")
B1_WRAP0(B1STSmallLayout, "STUIStatusBarCellularSmallSignalView", "layoutSubviews")
B1_WRAP0(B1STFlatLayout, "STUIStatusBarCellularFlatSignalView", "layoutSubviews")
B1_WRAPID(B1STWifiActiveColor, "STUIStatusBarWifiSignalView", "setActiveColor:")
B1_WRAPID(B1STWifiStyle, "STUIStatusBarWifiSignalView", "applyStyleAttributes:")
B1_WRAP0(B1STWifiLayout, "STUIStatusBarWifiSignalView", "layoutSubviews")
B1_WRAP0(B1STDualLayout, "STUIStatusBarDualCellularSignalView", "layoutSubviews")
// 原生更新入口:orig 后重渲染(原版只 hook own 方法且 void 返回的)。
// orig 必须按安装类查、每类独立包装:子类 orig 调 [super _colorsDidChange]
// 会进父类包装,若按 self 类链查 orig 会又查回子类 orig 无限递归爆栈
// (CI #121 真机日志实锤:_UIStatusBarCellularSignalView _colorsDidChange)。
#define B1_NATIVE(NAME, CLSNAME) \
    static void NAME(id self, SEL _cmd) { \
        IMP orig = B1Orig(@CLSNAME, NSStringFromSelector(_cmd)); \
        if (orig) ((void (*)(id, SEL))orig)(self, _cmd); \
        if (B1StatusOn()) B1RenderSignal(self); \
        else B1RestoreSignal(self); \
    }
B1_NATIVE(B1NativeSignal, "_UIStatusBarSignalView")
B1_NATIVE(B1NativeWifi, "_UIStatusBarWifiSignalView")
B1_NATIVE(B1NativeCellular, "_UIStatusBarCellularSignalView")
B1_NATIVE(B1NativeCellSmall, "_UIStatusBarCellularSmallSignalView")
B1_NATIVE(B1NativeCellFlat, "_UIStatusBarCellularFlatSignalView")
B1_NATIVE(B1NativeSTSignal, "STUIStatusBarSignalView")
B1_NATIVE(B1NativeSTCellular, "STUIStatusBarCellularSignalView")
B1_NATIVE(B1NativeSTWifi, "STUIStatusBarWifiSignalView")
static void B1SetNumberOfActiveBars(id self, SEL _cmd, NSInteger bars) {
    IMP orig = B1Orig(@"_UIStatusBarSignalView",
                      @"setNumberOfActiveBars:");
    if (orig)
        ((void (*)(id, SEL, NSInteger))orig)(self, _cmd, bars);
    if (B1StatusOn()) B1RenderSignal(self);
    else B1RestoreSignal(self);
}
static void B1ImageLayout(id self, SEL _cmd);
// Wi-Fi item:原版 applyUpdate:toDisplayItem: 返回 id(更新结果对象),
// 调用方 _UIStatusBarDisplayItemState updateWithData: 会继续用返回值;
// 写成 void 丢弃返回值会让状态栏更新拿到垃圾对象抛异常注销
// (CI #123 真机日志:_copyDescription forwarding)。networkIconView/
// signalView 在 self(_UIStatusBarWifiItem)上,不在 displayItem 参数上。
static id B1WifiItemApply(id self, SEL _cmd, id update, id item) {
    IMP orig = B1Orig(@"_UIStatusBarWifiItem", @"applyUpdate:toDisplayItem:");
    id result = orig
        ? ((id (*)(id, SEL, id, id))orig)(self, _cmd, update, item)
        : nil;
    if (!B1StatusOn()) return result;
    id icon = B1Prop(self, @"networkIconView");
    if ([icon isKindOfClass:[UIImageView class]]) {
        objc_setAssociatedObject(icon, kB1NetworkIconKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id data = B1Prop(update, @"data");
        id entry = B1Prop(data, @"wifiEntry");
        BOOL found = NO;
        NSInteger display = B1IntProp(entry, @"displayValue", &found);
        if (!found || display < 0 || display >= 4) {
            // 同原版:displayValue 缺失/越界时用 signalView 当前格数兜底
            id signal = B1Prop(self, @"signalView");
            display = [signal isKindOfClass:[UIView class]]
                          ? B1ActiveBars(signal) : 3;
        }
        objc_setAssociatedObject(icon, kB1BarsKey,
                                 @(MAX(0, MIN(display, 3))),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        B1ImageLayout(icon, @selector(layoutSubviews));
    }
    return result;
}
// _UIStatusBarImageView:仅处理被标记的 networkIconView,防原生覆盖
static BOOL B1IsNetworkIcon(id self) {
    return objc_getAssociatedObject(self, kB1NetworkIconKey) != nil;
}
static void B1ImageLayout(id self, SEL _cmd) {
    IMP orig = B1Orig(@"_UIStatusBarImageView", @"layoutSubviews");
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (B1StatusOn() && B1IsNetworkIcon(self) && !b1Rendering) {
        b1Rendering = YES;
        @try {
            UIImageView *iv = self;
            NSNumber *bars = objc_getAssociatedObject(self, kB1BarsKey);
            NSInteger active = bars ? MAX(0, MIN(bars.integerValue, 3)) : 3;
            NSString *glyphKey = [NSString stringWithFormat:@"wifi|%ld|%.1fx%.1f",
                (long)active, iv.bounds.size.width, iv.bounds.size.height];
            if (!iv.image ||
                ![objc_getAssociatedObject(self, kB1GlyphKey)
                    isEqual:glyphKey]) {
                iv.image = B1GlyphImage(1, active, 0, iv.bounds.size);
                objc_setAssociatedObject(self, kB1GlyphKey, glyphKey,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            UIColor *tint = B1SignalColor(iv);
            if (![iv.tintColor isEqual:tint]) iv.tintColor = tint;
            if (iv.hidden) iv.hidden = NO;
            if (iv.alpha != 1) iv.alpha = 1;
        } @finally { b1Rendering = NO; }
    }
}
static void B1ImageSetImage(id self, SEL _cmd, id image) {
    if (B1StatusOn() && B1IsNetworkIcon(self)) return;
    IMP orig = B1Orig(@"_UIStatusBarImageView", @"setImage:");
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, image);
}
static void B1ImageSetHidden(id self, SEL _cmd, BOOL hidden) {
    if (B1StatusOn() && B1IsNetworkIcon(self)) hidden = NO;
    IMP orig = B1Orig(@"_UIStatusBarImageView", @"setHidden:");
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, hidden);
}
static void B1ImageSetAlpha(id self, SEL _cmd, double alpha) {
    if (B1StatusOn() && B1IsNetworkIcon(self)) alpha = 1;
    IMP orig = B1Orig(@"_UIStatusBarImageView", @"setAlpha:");
    if (orig) ((void (*)(id, SEL, double))orig)(self, _cmd, alpha);
}
static void B1ImageDidMove(id self, SEL _cmd) {
    IMP orig = B1Orig(@"_UIStatusBarImageView",
                       NSStringFromSelector(_cmd));
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (B1StatusOn() && B1IsNetworkIcon(self)) B1ImageLayout(self, _cmd);
}
#pragma mark 电池
static BOOL B1BatteryDesired(UIView *view, BOOL *known) {
    NSNumber *n = objc_getAssociatedObject(view, kB1DesiredPctKey);
    if (known) *known = n != nil;
    if (n) return n.boolValue;
    NSInteger iv = 0;
    if (B1IvarInt(view, @"_showsPercentage", &iv) ||
        B1IvarInt(view, @"showsPercentage", &iv)) {
        if (known) *known = YES;
        return iv != 0;
    }
    return NO;
}
static void B1BatteryApplyLabel(UIView *view) {
    UIView *label = B1Prop(view, @"percentageLabel");
    if (![label isKindOfClass:[UIView class]]) return;
    BOOL known = NO;
    BOOL show = B1BatteryDesired(view, &known);
    if (!known && !B1StatusOn()) return; // 关且未知:不碰原生
    label.hidden = !show;
    label.alpha = show ? 1 : 0;
}
static void B1BatterySetShows(id self, SEL _cmd, BOOL shows) {
    objc_setAssociatedObject(self, kB1DesiredPctKey, @(shows),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    IMP orig = B1Orig(@"_UIBatteryView", @"setShowsPercentage:");
    if (!B1StatusOn()) {
        if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, shows);
        B1BatteryApplyLabel(self);
        return;
    }
    // 原版:orig 恒传 YES(电池内百分比常开),外侧 label 按期望显隐
    if (shows) B1SetIvarBool(self, @"_showsPercentage", NO);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, YES);
    if (shows) {
        SEL s1 = NSSelectorFromString(@"_updateBolt");
        SEL s2 = NSSelectorFromString(
            @"_updateLightningBoltAndPercentagePosition");
        if ([self respondsToSelector:s1])
            ((void (*)(id, SEL))objc_msgSend)(self, s1);
        if ([self respondsToSelector:s2])
            ((void (*)(id, SEL))objc_msgSend)(self, s2);
        B1BatteryApplyLabel(self);
        [(UIView *)self setNeedsLayout];
    } else {
        B1BatteryApplyLabel(self);
    }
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
    BOOL known = NO;
    BOOL desired = B1BatteryDesired(self, &known);
    if (B1StatusOn() && known) return desired;
    IMP orig = B1Orig(@"_UIBatteryView", NSStringFromSelector(_cmd));
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : desired;
}
static UIColor *B1BatteryTextColor(id self, SEL _cmd) {
    IMP orig = B1Orig(@"_UIBatteryView", @"_batteryTextColor");
    if (!B1StatusOn() || !B1BatteryDesired(self, NULL))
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
    NSInteger major = [NSProcessInfo processInfo].operatingSystemVersion
                          .majorVersion;
    if (major == 16) {
        B1Hook(@"_UIStatusBarSignalView", @"layoutSubviews", (IMP)B1UILayout);
        B1Hook(@"_UIStatusBarSignalView", @"didMoveToWindow", (IMP)B1UIDidMove);
        B1Hook(@"_UIStatusBarSignalView", @"traitCollectionDidChange:",
               (IMP)B1UITrait);
        B1Hook(@"_UIStatusBarWifiSignalView", @"layoutSubviews",
               (IMP)B1UIWifiLayout);
        B1Hook(@"_UIStatusBarWifiSignalView", @"didMoveToWindow",
               (IMP)B1UIWifiDidMove);
        B1Hook(@"_UIStatusBarCellularSignalView", @"layoutSubviews",
               (IMP)B1UICellLayout);
        B1Hook(@"_UIStatusBarCellularSignalView", @"didMoveToWindow",
               (IMP)B1UICellDidMove);
        B1Hook(@"_UIStatusBarWifiItem", @"applyUpdate:toDisplayItem:",
               (IMP)B1WifiItemApply);
        B1Hook(@"_UIStatusBarSignalView", @"setNumberOfActiveBars:",
               (IMP)B1SetNumberOfActiveBars);
        B1Hook(@"_UIStatusBarSignalView", @"setActiveColor:",
               (IMP)B1UIActiveColor);
        B1Hook(@"_UIStatusBarWifiSignalView", @"setActiveColor:",
               (IMP)B1UIWifiActiveColor);
        B1Hook(@"_UIStatusBarWifiSignalView", @"applyStyleAttributes:",
               (IMP)B1UIWifiStyle);
        B1Hook(@"_UIStatusBarDualCellularSignalView", @"layoutSubviews",
               (IMP)B1UIDualLayout);
        B1Hook(@"_UIStatusBarDualCellularSignalView", @"didMoveToWindow",
               (IMP)B1UIDualDidMove);
        B1Hook(@"_UIStatusBarDualCellularSignalView",
               @"traitCollectionDidChange:", (IMP)B1UIDualTrait);
        B1Hook(@"_UIStatusBarImageView", @"layoutSubviews",
               (IMP)B1ImageLayout);
        B1Hook(@"_UIStatusBarImageView", @"setImage:", (IMP)B1ImageSetImage);
        B1Hook(@"_UIStatusBarImageView", @"setHidden:", (IMP)B1ImageSetHidden);
        B1Hook(@"_UIStatusBarImageView", @"setAlpha:", (IMP)B1ImageSetAlpha);
        B1Hook(@"_UIStatusBarImageView", @"didMoveToSuperview",
               (IMP)B1ImageDidMove);
        B1Hook(@"_UIStatusBarImageView", @"didMoveToWindow",
               (IMP)B1ImageDidMove);
        // 原生更新入口(own 方法才装,同原版 class_copyMethodList 检查)
        for (NSString *cls in @[@"_UIStatusBarSignalView",
                                @"_UIStatusBarWifiSignalView",
                                @"_UIStatusBarCellularSignalView",
                                @"_UIStatusBarCellularSmallSignalView",
                                @"_UIStatusBarCellularFlatSignalView"]) {
            Class c = NSClassFromString(cls);
            if (!c) continue;
            unsigned count = 0;
            Method *methods = class_copyMethodList(c, &count);
            NSMutableSet<NSString *> *own = [NSMutableSet set];
            for (unsigned i = 0; i < count; i++) {
                // 同原版原生更新钩子守卫:own 方法、参数恰为 self/_cmd、
                // 返回类型恰为 void 才装,防标量/对象返回误写 void
                if (method_getNumberOfArguments(methods[i]) != 2) continue;
                char *ret = method_copyReturnType(methods[i]);
                BOOL voidRet = ret && ret[0] == 'v' && ret[1] == '\0';
                if (ret) free(ret);
                if (!voidRet) continue;
                [own addObject:NSStringFromSelector(
                                   method_getName(methods[i]))];
            }
            if (methods) free(methods);
            IMP nativeImp =
                [cls isEqualToString:@"_UIStatusBarSignalView"]
                    ? (IMP)B1NativeSignal
                : [cls isEqualToString:@"_UIStatusBarWifiSignalView"]
                    ? (IMP)B1NativeWifi
                : [cls isEqualToString:@"_UIStatusBarCellularSignalView"]
                    ? (IMP)B1NativeCellular
                : [cls isEqualToString:
                       @"_UIStatusBarCellularSmallSignalView"]
                    ? (IMP)B1NativeCellSmall
                    : (IMP)B1NativeCellFlat;
            for (NSString *sel in @[@"_updateBars", @"_updateActiveBars",
                                    @"_colorsDidChange",
                                    @"_updateCycleAnimationIfNeeded",
                                    @"_updateCycleAnimationNow"]) {
                if ([own containsObject:sel])
                    B1Hook(cls, sel, nativeImp);
            }
            if ([cls isEqualToString:@"_UIStatusBarCellularSmallSignalView"] ||
                [cls isEqualToString:@"_UIStatusBarCellularFlatSignalView"]) {
                if ([own containsObject:@"layoutSubviews"])
                    B1Hook(cls, @"layoutSubviews", nativeImp);
                if ([own containsObject:@"didMoveToWindow"])
                    B1Hook(cls, @"didMoveToWindow", nativeImp);
            }
        }
    }
    // STUI(SpringBoard 状态栏,iOS16 上也可能存在,同原版无条件尝试)
    if (B1Cls("STUIStatusBarSignalView")) {
        B1HookVoid(@"STUIStatusBarSignalView", @"_updateBars",
               (IMP)B1NativeSTSignal, 2);
        B1HookVoid(@"STUIStatusBarSignalView", @"_updateActiveBars",
               (IMP)B1NativeSTSignal, 2);
        B1HookVoid(@"STUIStatusBarSignalView", @"layoutSubviews",
               (IMP)B1STLayout, 2);
        B1HookVoid(@"STUIStatusBarSignalView", @"setActiveColor:",
               (IMP)B1STActiveColor, 3);
        B1HookVoid(@"STUIStatusBarCellularSignalView", @"_updateBars",
               (IMP)B1NativeSTCellular, 2);
        B1HookVoid(@"STUIStatusBarCellularSignalView", @"_updateActiveBars",
               (IMP)B1NativeSTCellular, 2);
        B1HookVoid(@"STUIStatusBarCellularSignalView", @"layoutSubviews",
               (IMP)B1STCellLayout, 2);
        B1HookVoid(@"STUIStatusBarCellularSmallSignalView", @"layoutSubviews",
               (IMP)B1STSmallLayout, 2);
        B1HookVoid(@"STUIStatusBarCellularFlatSignalView", @"layoutSubviews",
               (IMP)B1STFlatLayout, 2);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"setActiveColor:",
               (IMP)B1STWifiActiveColor, 3);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"applyStyleAttributes:",
               (IMP)B1STWifiStyle, 3);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"_updateBars",
               (IMP)B1NativeSTWifi, 2);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"_updateActiveBars",
               (IMP)B1NativeSTWifi, 2);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"_updateCycleAnimationIfNeeded", (IMP)B1NativeSTWifi, 2);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"_updateCycleAnimationNow",
               (IMP)B1NativeSTWifi, 2);
        B1HookVoid(@"STUIStatusBarWifiSignalView", @"layoutSubviews",
               (IMP)B1STWifiLayout, 2);
        B1HookVoid(@"STUIStatusBarDualCellularSignalView", @"layoutSubviews",
               (IMP)B1STDualLayout, 2);
    }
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
    if (B1SignalKind(view)) {
        if (B1StatusOn()) B1RenderSignal(view);
        else B1RestoreSignal(view);
    }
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
    MMGateInit();
    B1InstallTouch();
    B1InstallStatusBar();
    B1InstallNGC();
}
void MMInstallBatch1Ctor(void) {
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
