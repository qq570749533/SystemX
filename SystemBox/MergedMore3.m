// 系统军刀并入四项(机制逆向自用户提供的原包,干净自写):
// 相册视频进度条 / 透明小组件 / 备忘录只读 / 键盘滑动移光标。
// 门控与 swizzle 工具在 MergedMore.h/.m:MMOn 默认开,MMOnDefaultOff 默认关,
// MMSwizzle/MMAddMethod/MMGateInit/MMBundleID 照约定使用。
// 私有类一律 objc_getClass,禁止直接引用私有类符号;标量/结构体签名写准
// (BOOL/double/NSInteger/CGRect/CMTime),写 id 会崩。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <string.h>
#import <dlfcn.h>
#import <notify.h>
#import "MergedMore.h"

#pragma mark - 通用小工具

static Class MM3Cls(const char *name) { return objc_getClass(name); }

// orig 注册表:同一 selector 在多个类(常为继承关系)上 hook 时,
// 按对象实际类向上找第一个不是本 replacement 的 orig,避免子类 hook
// 捕获到父类已 hook 的 IMP 后自递归。
static NSMutableDictionary<NSString *, NSValue *> *mm3Origs;
static NSMutableSet<NSString *> *mm3Installed;
// sel|imp -> 已装类列表:同链多类 hook 同一 selector 时 orig 按实例类
// 解析会自递归(备忘录 setEditable: 栈溢出闪退实证:ICTextView orig
// 调 super 进父类 replacement,MM3Orig 又解析回 ICTextView orig)。
// 同链只装第一个,祖先 hook 覆盖子类、子类 hook 不再装祖先。
static NSMutableDictionary<NSString *, NSMutableArray<NSValue *> *>
    *mm3InstalledClasses;

static NSString *MM3Key(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
            NSStringFromSelector(sel)];
}

static BOOL MM3Swizzle(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return NO;
    if (!mm3Origs) mm3Origs = [NSMutableDictionary dictionary];
    if (!mm3Installed) mm3Installed = [NSMutableSet set];
    NSString *key = MM3Key(cls, sel);
    if ([mm3Installed containsObject:key]) return YES;
    if (!mm3InstalledClasses)
        mm3InstalledClasses = [NSMutableDictionary dictionary];
    NSString *chainKey = [NSString stringWithFormat:@"%@|%p",
                          NSStringFromSelector(sel), (void *)imp];
    for (NSValue *v in mm3InstalledClasses[chainKey]) {
        Class other = (Class)[v pointerValue];
        if ([cls isSubclassOfClass:other] ||
            [other isSubclassOfClass:cls])
            return YES; // 同链已装,跳过防 orig 自递归
    }
    if (!class_getInstanceMethod(cls, sel)) return NO; // 方法不存在,延迟重试
    IMP orig = NULL;
    if (!MMSwizzle(cls, sel, imp, &orig)) return NO;
    [mm3Installed addObject:key];
    if (!mm3InstalledClasses[chainKey])
        mm3InstalledClasses[chainKey] = [NSMutableArray array];
    [mm3InstalledClasses[chainKey]
        addObject:[NSValue valueWithPointer:(void *)cls]];
    if (orig && orig != imp)
        mm3Origs[key] = [NSValue valueWithPointer:(void *)orig];
    return YES;
}

static IMP MM3Orig(id self, SEL sel, IMP cur) {
    for (Class c = [self class]; c; c = class_getSuperclass(c)) {
        NSValue *v = mm3Origs[MM3Key(c, sel)];
        if (v && [v pointerValue] && [v pointerValue] != (void *)cur)
            return (IMP)[v pointerValue];
    }
    return NULL;
}

static id MM3Prop(id obj, NSString *name) {
    if (!obj || !name) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}

static BOOL MM3BoolProp(id obj, NSString *name) {
    if (!obj || !name) return NO;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return NO; }
}

static NSString *MM3StringProp(id obj, NSString *name) {
    id v = MM3Prop(obj, name);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static BOOL MM3IsKind(id obj, const char *clsName) {
    Class c = MM3Cls(clsName);
    return c && obj && [obj isKindOfClass:c];
}

static BOOL MM3NameContains(id obj, NSString *token) {
    return obj && [NSStringFromClass([obj class]) containsString:token];
}

static NSArray<UIWindow *> *MM3AllWindows(void) {
    NSMutableArray<UIWindow *> *out = [NSMutableArray array];
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return out;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if (![out containsObject:w]) [out addObject:w];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in app.windows)
        if (![out containsObject:w]) [out addObject:w];
#pragma clang diagnostic pop
    return out;
}

static UIWindow *MM3KeyWindow(void) {
    for (UIWindow *w in MM3AllWindows()) if (w.isKeyWindow) return w;
    return MM3AllWindows().firstObject;
}

// 开关缓存(小组件热路径 layoutSubviews/RBLayer 只查缓存 BOOL,
// prefs 变更通知与 MMInstallMore3 时刷新)。
static BOOL mm3CacheWidgetOn = YES;
static BOOL mm3CacheWidgetMaterialOn = NO;
static BOOL mm3CacheWidgetDarkOn = NO;
static BOOL mm3IsSpringBoard = NO;
static BOOL mm3IsRenderer = NO; // chronod / WidgetRenderer-*

static void MM3WidgetRestoreAll(void);
static void MM3WidgetScheduleRestore(BOOL force);
// renderer/chronod 沙盒读到的偏好字典可能是残留 jbroot 旧文件显式
// @YES,字典优先会盖掉设置页发布的显式关(state=1),全关仍透明。
// 小组件三键:notify 显式关一票否决;显式开仍以字典为准(防旧 state)。
static BOOL MM3NotifyExplicitOff(NSString *key) {
    static NSMutableDictionary<NSString *, NSNumber *> *tokens;
    if (!tokens) tokens = [NSMutableDictionary dictionary];
    int token = tokens[key] ? tokens[key].intValue : -1;
    if (token == -1) {
        NSString *name = [@"com.systembox.gate." stringByAppendingString:key];
        if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
            token = -1;
        if (token != -1) tokens[key] = @(token);
    }
    uint64_t state = 0;
    return token != -1 &&
           notify_get_state(token, &state) == NOTIFY_STATUS_OK && state == 1;
}
static void MM3RefreshCaches(void) {
    BOOL wasOn = mm3CacheWidgetOn;
    mm3CacheWidgetOn = MMOn(@"removeWidgetBGEnabled") &&
                       !MM3NotifyExplicitOff(@"removeWidgetBGEnabled");
    mm3CacheWidgetMaterialOn =
        MMOnDefaultOff(@"removeWidgetBGMaterialEnabled") &&
        !MM3NotifyExplicitOff(@"removeWidgetBGMaterialEnabled");
    mm3CacheWidgetDarkOn = MMOnDefaultOff(@"removeWidgetBGDarkEnabled") &&
                           !MM3NotifyExplicitOff(@"removeWidgetBGDarkEnabled");
    // 关时主动还原,不能只认开->关跳变:注销不重启 chronod/
    // WidgetRenderer,新 SpringBoard 进程 host 注册表为空、ctor 时
    // 窗口/host 尚未创建,跳变那一次还原扫不到任何东西;已渲染的
    // 透明快照也不会自己失效。关状态下每次刷新都排一次节流还原,
    // host 出现(viewWillAppear)时再强制扫一遍。
    if (!mm3CacheWidgetOn) MM3WidgetScheduleRestore(YES);
}

#pragma mark - 1. 相册视频进度条(slideshowProgressEnabled)

static NSString *MM3FormatTime(double seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    long total = (long)llround(seconds);
    long h = total / 3600, m = (total % 3600) / 60, s = total % 60;
    if (h > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", h, m, s];
    return [NSString stringWithFormat:@"%ld:%02ld", m, s];
}

@interface MM3ProgressSlider : UISlider
@end
@implementation MM3ProgressSlider
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(CGRectInset(self.bounds, -20.0, -14.0), point);
}
// 图1原版:轨道加粗(约5pt),不是系统细轨道。
- (CGRect)trackRectForBounds:(CGRect)bounds {
    CGRect r = [super trackRectForBounds:bounds];
    r.origin.y = CGRectGetMidY(bounds) - 2.5;
    r.size.height = 5.0;
    return r;
}
@end
// 图1原版大白圆钮(约28pt)。
static UIImage *MM3ThumbImage(void) {
    static UIImage *img;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGFloat d = 28.0;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(d, d), NO, 0);
        [[UIColor whiteColor] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, d, d)] fill];
        img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    });
    return img;
}

@interface MM3SlideshowManager : NSObject
@property (nonatomic, strong) UIView *container;
@property (nonatomic, strong) UILabel *currentLabel;
@property (nonatomic, strong) UILabel *totalLabel;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, weak) CALayer *playerLayer;
@property (nonatomic, weak) id player;
@property (nonatomic, weak) UIWindow *hostWindow;
@property (nonatomic, assign) BOOL scrubbing;
@property (nonatomic, assign) BOOL wasPlaying;
@property (nonatomic, assign) NSUInteger seekSession;
@property (nonatomic, assign) double duration;
@property (nonatomic, assign) double lastSeekTarget;
@property (nonatomic, assign) NSTimeInterval lastScan;
@property (nonatomic, assign) NSUInteger emptyScans;
@property (nonatomic, assign) BOOL userHidden;
@property (nonatomic, assign) BOOL landscapeUserHidden;
@property (nonatomic, assign) BOOL scrubSeekInFlight;
@property (nonatomic, assign) BOOL scrubSeekPending;
@property (nonatomic, assign) double pendingScrubTime;
@property (nonatomic, assign) double lastRenderedTime;
@property (nonatomic, strong) UITapGestureRecognizer *screenTapGesture;
@property (nonatomic, strong) UIPanGestureRecognizer *dismissPanGesture;
@property (nonatomic, weak) id lastPlayerItem;
+ (instancetype)shared;
- (void)requestRefresh;
- (void)hideAndStop;
@end

@implementation MM3SlideshowManager

+ (instancetype)shared {
    static MM3SlideshowManager *mgr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mgr = [[MM3SlideshowManager alloc] init]; });
    return mgr;
}

- (void)buildBarIfNeeded {
    if (self.container) return;
    UIView *bar = [[UIView alloc] initWithFrame:CGRectZero];
    // 图1原版:深色大胶囊(高56/圆角28/黑55%),左右时间+大白圆钮。
    bar.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    bar.layer.cornerRadius = 28.0;
    bar.layer.masksToBounds = YES;
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                           UIViewAutoresizingFlexibleTopMargin;
    bar.hidden = YES;

    UIFont *font = [UIFont monospacedDigitSystemFontOfSize:15.0
                                                    weight:UIFontWeightMedium];
    UILabel *cur = [[UILabel alloc] initWithFrame:CGRectZero];
    cur.font = font;
    cur.textColor = [UIColor whiteColor];
    cur.textAlignment = NSTextAlignmentLeft;
    cur.text = @"0:00";
    UILabel *tot = [[UILabel alloc] initWithFrame:CGRectZero];
    tot.font = font;
    tot.textColor = [UIColor whiteColor];
    tot.textAlignment = NSTextAlignmentRight;
    tot.text = @"0:00";

    UISlider *slider = [[MM3ProgressSlider alloc] initWithFrame:CGRectZero];
    slider.minimumValue = 0.0f;
    slider.maximumValue = 1.0f;
    slider.value = 0.0f;
    slider.minimumTrackTintColor = [UIColor whiteColor];
    slider.maximumTrackTintColor =
        [[UIColor whiteColor] colorWithAlphaComponent:0.32];
    slider.thumbTintColor = [UIColor whiteColor];
    [slider setThumbImage:MM3ThumbImage() forState:UIControlStateNormal];
    [slider setThumbImage:MM3ThumbImage()
                 forState:UIControlStateHighlighted];
    [slider addTarget:self action:@selector(sliderTouchDown:)
        forControlEvents:UIControlEventTouchDown];
    [slider addTarget:self action:@selector(sliderValueChanged:)
        forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(sliderTouchUp:)
        forControlEvents:UIControlEventTouchUpInside |
                         UIControlEventTouchUpOutside |
                         UIControlEventTouchCancel];

    UITapGestureRecognizer *sliderTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(sliderTapped:)];
    [slider addGestureRecognizer:sliderTap];
    self.dismissPanGesture =
        [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(dismissPanChanged:)];
    [bar addGestureRecognizer:self.dismissPanGesture];
    [bar addSubview:cur];
    [bar addSubview:slider];
    [bar addSubview:tot];
    self.container = bar;
    self.currentLabel = cur;
    self.totalLabel = tot;
    self.slider = slider;
}

- (void)layoutBar {
    UIWindow *win = self.hostWindow ?: MM3KeyWindow();
    if (!win || !self.container) return;
    if (self.container.superview != win) [win addSubview:self.container];
    // 原版几何:高44,左右 safeArea±14,底距 safeArea 竖118/横56,
    // 悬在相册底栏/胶片条上方;贴底12会被 chrome 盖住表现为无效。
    CGFloat w = CGRectGetWidth(win.bounds);
    CGFloat h = CGRectGetHeight(win.bounds);
    UIEdgeInsets safe = win.safeAreaInsets;
    BOOL landscape = w > h;
    CGFloat bottomGap = landscape ? 56.0 : 118.0;
    CGFloat x = safe.left + 14.0;
    CGFloat width = w - safe.left - safe.right - 28.0;
    self.container.frame =
        CGRectMake(x, h - safe.bottom - bottomGap - 56.0, width, 56.0);
    CGFloat bw = CGRectGetWidth(self.container.bounds);
    self.currentLabel.frame = CGRectMake(20.0, 12.0, 48.0, 32.0);
    self.totalLabel.frame = CGRectMake(bw - 68.0, 12.0, 48.0, 32.0);
    self.slider.frame = CGRectMake(76.0, 12.0, bw - 152.0, 32.0);
    self.container.alpha = 1;
    self.container.userInteractionEnabled = YES;
    self.container.layer.zPosition = 9999;
    [win bringSubviewToFront:self.container];
    // 不再装全屏点按切换显隐:点视频播/停就会把条藏掉,表现为无效。
    // 下滑手势仍可隐藏,新视频 item 会重置显隐。
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
       shouldReceiveTouch:(UITouch *)touch {
    // 点在进度条上不触发显隐切换。
    return ![touch.view isDescendantOfView:self.container];
}
- (void)screenTapped:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    UIWindow *win = self.hostWindow;
    BOOL landscape = win && CGRectGetWidth(win.bounds) > CGRectGetHeight(win.bounds);
    if (landscape) self.landscapeUserHidden = !self.landscapeUserHidden;
    else self.userHidden = !self.userHidden;
    [self updateUI];
}
- (void)dismissPanChanged:(UIPanGestureRecognizer *)gr {
    CGFloat ty = [gr translationInView:self.container].y;
    if (gr.state == UIGestureRecognizerStateChanged && ty > 0)
        self.container.transform = CGAffineTransformMakeTranslation(0, ty);
    if (gr.state == UIGestureRecognizerStateEnded ||
        gr.state == UIGestureRecognizerStateCancelled) {
        CGFloat vy = [gr velocityInView:self.container].y;
        self.container.transform = CGAffineTransformIdentity;
        if (ty > 40.0 || vy > 600.0) {
            UIWindow *win = self.hostWindow;
            if (win && CGRectGetWidth(win.bounds) > CGRectGetHeight(win.bounds))
                self.landscapeUserHidden = YES;
            else self.userHidden = YES;
            [self updateUI];
        }
    }
}
- (void)sliderTapped:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    CGFloat x = [gr locationInView:self.slider].x;
    CGFloat w = CGRectGetWidth(self.slider.bounds);
    if (w <= 0) return;
    float ratio = (float)fmin(1.0, fmax(0.0, x / w));
    [self.slider setValue:ratio * self.slider.maximumValue animated:YES];
    [self sliderTouchDown:self.slider];
    [self sliderValueChanged:self.slider];
    [self sliderTouchUp:self.slider];
}

- (void)hideAndStop {
    // 退后台:停 timer、pause displayLink(原版),回前台 requestRefresh 重启。
    self.container.hidden = YES;
    self.displayLink.paused = YES;
    [self.timer invalidate];
    self.timer = nil;
    self.scrubbing = NO;
}
- (void)hideOnly {
    // 关开关只隐藏不杀轮询:杀掉后只能靠 setPlayer/通知复活,
    // 沙盒门控读到残留显式关就永久不显示。timer 常驻,开后自愈。
    self.container.hidden = YES;
    self.displayLink.paused = YES;
    self.scrubbing = NO;
}

- (void)requestRefresh {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self requestRefresh]; });
        return;
    }
    // 沙盒进程门控缓存可能锁死旧值:节流重读文件/域/notify。
    static NSTimeInterval lastGateReload = 0;
    NSTimeInterval nowGate = [NSDate timeIntervalSinceReferenceDate];
    if (nowGate - lastGateReload >= 2.0) {
        lastGateReload = nowGate;
        MMGateReload();
    }
    if (!self.timer) {
        self.timer = [NSTimer timerWithTimeInterval:0.4
                                             target:self
                                           selector:@selector(timerTick:)
                                           userInfo:nil
                                            repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:self.timer
                                  forMode:NSRunLoopCommonModes];
    }
    if (!MMOn(@"slideshowProgressEnabled")) {
        [self hideOnly];
        return;
    }
    self.emptyScans = 0;
    if (!self.displayLink) {
        self.displayLink =
            [CADisplayLink displayLinkWithTarget:self
                                        selector:@selector(displayLinkTick:)];
        [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop]
                               forMode:NSRunLoopCommonModes];
    }
    self.displayLink.paused = NO;
    [self scanAndUpdate];
}

- (void)displayLinkTick:(CADisplayLink *)link {
    if (!MMOn(@"slideshowProgressEnabled")) { [self hideOnly]; return; }
    // 每帧只更新时间/滑块;层级扫描节流到 0.5s,避免热路径遍历。
    if ([NSDate timeIntervalSinceReferenceDate] - self.lastScan >= 0.5)
        [self scanAndUpdate];
    else
        [self updateUI];
}

- (void)timerTick:(NSTimer *)timer {
    if (!MMOn(@"slideshowProgressEnabled")) { [self hideOnly]; return; }
    [self scanAndUpdate];
}

// 类名黑名单:详情/编辑/分享/弹窗/原生控制条等界面不显示自绘进度条。
- (BOOL)blacklisted:(UIView *)view window:(UIWindow *)window {
    static NSArray<NSString *> *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[@"PhotosDetails", @"AssetInfo", @"PhotoEdit", @"VideoEdit",
                   @"Trim", @"UIActivityViewController", @"ShareSheet",
                   @"AlertController", @"ContextMenu", @"LivePhoto",
                   @"Scrubber", @"Filmstrip", @"Timeline", @"PlaybackControl",
                   @"PlayerControl", @"VideoControl", @"ControlBar",
                   @"NavigationBar", @"Toolbar", @"Chrome"];
    });
    // 祖先 view 只查编辑/分享/详情类:Chrome/Toolbar/Scrubber 等词
    // 可能出现在 one-up 正常层级祖先类名里,全查会整条永不显示。
    static NSArray<NSString *> *ancestorTokens;
    static dispatch_once_t ancestorOnce;
    dispatch_once(&ancestorOnce, ^{
        ancestorTokens = @[@"PhotosDetails", @"AssetInfo", @"PhotoEdit",
                           @"VideoEdit", @"Trim", @"ShareSheet",
                           @"AlertController", @"ContextMenu", @"LivePhoto"];
    });
    for (UIView *v = view; v; v = v.superview) {
        NSString *name = NSStringFromClass([v class]);
        for (NSString *t in ancestorTokens)
            if ([name containsString:t]) return YES;
    }
    // 顶层呈现链(分享/警告/上下文菜单等)命中同样隐藏。
    // 呈现链只查编辑/分享/弹窗类:Chrome/Toolbar/Scrubber 等词在
    // one-up 正常层级里会出现,全查会整条永不显示(原版 tokens 全表
    // 用于祖先 view 判定,呈现链收窄)。
    UIViewController *vc = window.rootViewController;
    while (vc) {
        NSString *name = NSStringFromClass([vc class]);
        for (NSString *t in ancestorTokens)
            if ([name containsString:t]) return YES;
        vc = vc.presentedViewController;
    }
    (void)tokens;
    return NO;
}

// 原版选层:只扫 window.layer 子树找 AVPlayerLayer,候选必须
// player 非空+时长>0.25+presentationSize>1+非 LivePhoto+可见交集
// 宽高>=100/面积>=30000/比例>=0.65,按交集面积取最大。
// 旧版扫 view 树且不要求 player,预加载空层面积大胜出挤掉真层。
- (BOOL)layerCandidate:(CALayer *)layer window:(UIWindow *)win
                  area:(CGFloat *)outArea {
    if (!layer || layer.hidden || layer.opacity <= 0.02f) return NO;
    id player = MM3Prop(layer, @"player");
    if (!player) return NO;
    id item = MM3Prop(player, @"currentItem");
    if (!item) return NO;
    double duration = 0;
    if ([item respondsToSelector:@selector(duration)]) {
        CMTime t = ((CMTime (*)(id, SEL))objc_msgSend)(item, @selector(duration));
        if (CMTIME_IS_VALID(t) && !CMTIME_IS_INDEFINITE(t))
            duration = CMTimeGetSeconds(t);
    }
    if (!(duration > 0.25)) { // item 未就绪退 asset.duration
        id asset = MM3Prop(item, @"asset");
        if (asset && [asset respondsToSelector:@selector(duration)]) {
            CMTime t = ((CMTime (*)(id, SEL))objc_msgSend)(asset, @selector(duration));
            if (CMTIME_IS_VALID(t) && !CMTIME_IS_INDEFINITE(t))
                duration = CMTimeGetSeconds(t);
        }
    }
    if (!(duration > 0.25)) return NO;
    // presentationSize 是 AVPlayerItem 的属性,AVPlayerLayer 没有:
    // 旧版向 layer 要它恒为零、候选恒被拒,进度条永不出现(多轮无效根因)。
    // 改从 item 取,未就绪退 layer.videoRect / bounds。
    CGSize pres = CGSizeZero;
    if ([item respondsToSelector:@selector(presentationSize)])
        pres = ((CGSize (*)(id, SEL))objc_msgSend)(
            item, @selector(presentationSize));
    if (!(pres.width > 1.0 && pres.height > 1.0) &&
        [layer respondsToSelector:@selector(videoRect)])
        pres = ((CGRect (*)(id, SEL))objc_msgSend)(
            layer, @selector(videoRect)).size;
    if (!(pres.width > 1.0 && pres.height > 1.0))
        pres = layer.bounds.size;
    if (!(pres.width > 1.0 && pres.height > 1.0)) return NO;
    for (CALayer *l = layer; l; l = l.superlayer) {
        if (l.hidden || l.opacity <= 0.02f) return NO;
        if ([NSStringFromClass([l class]) containsString:@"LivePhoto"])
            return NO;
    }
    id delegate = MM3Prop(layer, @"delegate");
    if ([delegate isKindOfClass:[UIView class]]) {
        if ([self blacklisted:(UIView *)delegate window:win]) return NO;
        for (UIView *v = (UIView *)delegate; v; v = v.superview)
            if (v.hidden || v.alpha <= 0.02) return NO;
    }
    CGRect rect = [layer convertRect:layer.bounds toLayer:win.layer];
    CGRect inter = CGRectIntersection(rect, win.bounds);
    if (CGRectIsNull(inter)) return NO;
    CGFloat iw = CGRectGetWidth(inter), ih = CGRectGetHeight(inter);
    CGFloat area = iw * ih;
    CGFloat layerArea = CGRectGetWidth(rect) * CGRectGetHeight(rect);
    if (iw < 100.0 || ih < 100.0 || area < 30000.0) return NO;
    if (layerArea > 0 && area / layerArea < 0.65) return NO;
    CGPoint center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    if (!CGRectContainsPoint(win.bounds, center)) return NO;
    if (outArea) *outArea = area;
    return YES;
}

- (void)findPlayerLayerInLayer:(CALayer *)layer
                        window:(UIWindow *)win
                          best:(CALayer **)best
                      bestArea:(CGFloat *)bestArea {
    Class playerLayerCls = MM3Cls("AVPlayerLayer");
    if (playerLayerCls && [layer isKindOfClass:playerLayerCls]) {
        CGFloat area = 0;
        if ([self layerCandidate:layer window:win area:&area] &&
            area > *bestArea) {
            *bestArea = area;
            *best = layer;
        }
    }
    for (CALayer *sub in layer.sublayers)
        [self findPlayerLayerInLayer:sub window:win
                                best:best bestArea:bestArea];
}

- (void)scanAndUpdate {
    self.lastScan = [NSDate timeIntervalSinceReferenceDate];
    // timer 常驻扫描时也节流重读门控:初始缓存若锁死显式关,
    // 只靠 requestRefresh 永远醒不过来。
    static NSTimeInterval lastGateReload = 0;
    if (self.lastScan - lastGateReload >= 2.0) {
        lastGateReload = self.lastScan;
        MMGateReload();
    }
    if (!MMOn(@"slideshowProgressEnabled")) { [self hideOnly]; return; }
    CALayer *best = nil;
    CGFloat bestArea = 0;
    UIWindow *bestWindow = nil;
    for (UIWindow *win in MM3AllWindows()) {
        if (win.hidden || win.alpha < 0.01) continue;
        CALayer *candidate = nil;
        CGFloat area = 0;
        [self findPlayerLayerInLayer:win.layer window:win
                                best:&candidate bestArea:&area];
        if (candidate && area > bestArea) {
            best = candidate; bestArea = area; bestWindow = win;
        }
    }
    // 滞后:旧层仍合格且面积>=0.85*最优时保留,防相邻页跳变。
    CALayer *old = self.playerLayer;
    if (best && old && old != best && self.hostWindow) {
        CGFloat oldArea = 0;
        if ([self layerCandidate:old window:self.hostWindow area:&oldArea] &&
            oldArea >= bestArea * 0.85) {
            best = old;
            bestWindow = self.hostWindow;
        }
    }
    self.playerLayer = best;
    self.hostWindow = bestWindow;
    id player = best ? MM3Prop(best, @"player") : nil;
    self.player = player;
    if (!best || !player) {
        self.container.hidden = YES;
        if (++self.emptyScans >= 20) self.displayLink.paused = YES;
        return;
    }
    self.emptyScans = 0;
    if (!self.displayLink) {
        self.displayLink =
            [CADisplayLink displayLinkWithTarget:self
                                        selector:@selector(displayLinkTick:)];
        [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop]
                               forMode:NSRunLoopCommonModes];
    }
    self.displayLink.paused = NO;
    [self buildBarIfNeeded];
    [self layoutBar];
    [self updateUI];
}

- (double)playerDuration {
    id item = MM3Prop(self.player, @"currentItem");
    if (!item || ![item respondsToSelector:@selector(duration)]) return 0;
    CMTime t = ((CMTime (*)(id, SEL))objc_msgSend)(item, @selector(duration));
    double s = (CMTIME_IS_VALID(t) && !CMTIME_IS_INDEFINITE(t))
        ? CMTimeGetSeconds(t) : 0;
    if (!(isfinite(s) && s > 0)) { // item.duration 未就绪时退 asset.duration
        id asset = MM3Prop(item, @"asset");
        if (asset && [asset respondsToSelector:@selector(duration)]) {
            CMTime at = ((CMTime (*)(id, SEL))objc_msgSend)(
                asset, @selector(duration));
            if (CMTIME_IS_VALID(at) && !CMTIME_IS_INDEFINITE(at))
                s = CMTimeGetSeconds(at);
        }
    }
    return isfinite(s) && s > 0 ? s : 0;
}

- (double)playerCurrentTime {
    id player = self.player;
    if (!player || ![player respondsToSelector:@selector(currentTime)]) return 0;
    CMTime t = ((CMTime (*)(id, SEL))objc_msgSend)(player, @selector(currentTime));
    if (!CMTIME_IS_VALID(t) || CMTIME_IS_INDEFINITE(t)) return 0;
    double s = CMTimeGetSeconds(t);
    return isfinite(s) && s > 0 ? s : 0;
}

- (float)playerRate {
    id player = self.player;
    if (!player || ![player respondsToSelector:@selector(rate)]) return 0;
    return ((float (*)(id, SEL))objc_msgSend)(player, @selector(rate));
}

- (void)updateUI {
    if (!self.player || !self.playerLayer) {
        self.container.hidden = YES;
        return;
    }
    double duration = [self playerDuration];
    self.duration = duration;
    // 时长未就绪也先显示条(0:00),就绪后 timer/displayLink 自动刷新;
    // 旧版 duration<=0 直接隐藏,时长读不到就整条永不出现。
    id item = MM3Prop(self.player, @"currentItem");
    if (item && item != self.lastPlayerItem) {
        self.lastPlayerItem = item;
        self.userHidden = NO;
        self.landscapeUserHidden = NO;
        self.lastRenderedTime = -1;
        [[NSNotificationCenter defaultCenter] removeObserver:self
            name:@"AVPlayerItemDidPlayToEndTimeNotification" object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(playerItemEnded:)
            name:@"AVPlayerItemDidPlayToEndTimeNotification" object:item];
    }
    [self buildBarIfNeeded];
    [self layoutBar];
    UIWindow *win = self.hostWindow;
    BOOL landscape = win &&
        CGRectGetWidth(win.bounds) > CGRectGetHeight(win.bounds);
    self.container.hidden = landscape ? self.landscapeUserHidden
                                      : self.userHidden;
    double current = [self playerCurrentTime];
    if (duration > 0 && current > duration) current = duration;
    self.totalLabel.text = MM3FormatTime(duration);
    if (!self.scrubbing &&
        fabs(current - self.lastRenderedTime) >= 0.04) {
        self.lastRenderedTime = current;
        self.currentLabel.text = MM3FormatTime(current);
        // 原版秒域:min=0,max=duration,value=currentTime
        self.slider.maximumValue = duration > 0 ? (float)duration : 1.0f;
        self.slider.value = (float)current;
    }
}

- (void)playerItemEnded:(NSNotification *)n {
    self.lastRenderedTime = -1;
    [self requestRefresh];
}
- (void)seekToSeconds:(double)seconds session:(NSUInteger)session
           completion:(void (^)(BOOL finished))completion {
    // 原版 scrub 队列:seek 在飞时只记最新目标,完成后再补发,
    // 防拖动中 seek 堆积导致画面卡顿/回调乱序。
    if (self.scrubSeekInFlight && !completion) {
        self.pendingScrubTime = seconds;
        self.scrubSeekPending = YES;
        return;
    }
    self.scrubSeekInFlight = YES;
    id player = self.player;
    SEL sel = @selector(seekToTime:toleranceBefore:toleranceAfter:completionHandler:);
    if (!player || ![player respondsToSelector:sel]) {
        self.scrubSeekInFlight = NO;
        if (completion) completion(NO);
        return;
    }
    CMTime target = CMTimeMakeWithSeconds(seconds, 600);
    __weak MM3SlideshowManager *weakSelf = self;
    ((void (*)(id, SEL, CMTime, CMTime, CMTime, id))objc_msgSend)(
        player, sel, target, kCMTimeZero,
        CMTimeMakeWithSeconds(1.0 / 30.0, 600),
        ^(BOOL finished) {
            // session 防竞态:旧 seek 回调传 NO,不覆盖新拖动状态;
            // 但 completion 必须调用,否则 sliderTouchUp 的 finish
            // 永不执行,scrubbing 卡住、松手不恢复播放。
            weakSelf.scrubSeekInFlight = NO;
            if (weakSelf.scrubSeekPending) {
                weakSelf.scrubSeekPending = NO;
                [weakSelf seekToSeconds:weakSelf.pendingScrubTime
                                session:weakSelf.seekSession
                             completion:nil];
            }
            if (completion)
                completion(weakSelf.seekSession == session && finished);
        });
}

- (void)sliderTouchDown:(UISlider *)slider {
    self.scrubbing = YES;
    self.seekSession++;
    self.wasPlaying = [self playerRate] > 0.0f;
    self.lastSeekTarget = -1;
    id player = self.player;
    if (player && [player respondsToSelector:@selector(pause)])
        ((void (*)(id, SEL))objc_msgSend)(player, @selector(pause));
}

- (void)sliderValueChanged:(UISlider *)slider {
    if (!self.scrubbing) self.scrubbing = YES;
    double duration = self.duration > 0 ? self.duration : [self playerDuration];
    if (duration <= 0) return;
    double target = fmin(slider.value, duration);
    self.currentLabel.text = MM3FormatTime(target);
    // 拖动中 seek,但节流:目标变化不足 0.25s 不重复发。
    if (fabs(target - self.lastSeekTarget) < 0.25) return;
    self.lastSeekTarget = target;
    [self seekToSeconds:target session:self.seekSession completion:nil];
}

- (void)sliderTouchUp:(UISlider *)slider {
    double duration = self.duration > 0 ? self.duration : [self playerDuration];
    NSUInteger session = self.seekSession;
    BOOL resume = self.wasPlaying;
    __weak MM3SlideshowManager *weakSelf = self;
    void (^finish)(BOOL) = ^(BOOL finished) {
        weakSelf.scrubbing = NO;
        if (resume) {
            id player = weakSelf.player;
            if (player && [player respondsToSelector:@selector(play)])
                ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
        }
        [weakSelf requestRefresh];
    };
    if (duration > 0) {
        double target = fmin(slider.value, duration);
        self.lastSeekTarget = target;
        [self seekToSeconds:target session:session completion:finish];
    } else {
        finish(NO);
    }
}

@end

static void MM3AVPlayerLayerSetPlayer(id self, SEL _cmd, id player) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3AVPlayerLayerSetPlayer);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, player);
    if (MMOn(@"slideshowProgressEnabled"))
        [[MM3SlideshowManager shared] requestRefresh];
}

static id MM3AVPlayerLayerInitWithPlayer(id self, SEL _cmd, id player) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3AVPlayerLayerInitWithPlayer);
    id result = orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, player) : self;
    if (MMOn(@"slideshowProgressEnabled"))
        [[MM3SlideshowManager shared] requestRefresh];
    return result;
}

static void MM3InstallSlideshow(void) {
    // 弱链 AVFoundation 时 ctor 阶段类可能未加载,先 dlopen 再 hook。
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation",
           RTLD_LAZY);
    Class cls = MM3Cls("AVPlayerLayer");
    if (cls) {
        MM3Swizzle(cls, @selector(setPlayer:),
                   (IMP)MM3AVPlayerLayerSetPlayer);
        // 相册多经 initWithPlayer: 建 layer,不走 setPlayer: 也要唤醒。
        MM3Swizzle(cls, NSSelectorFromString(@"initWithPlayer:"),
                   (IMP)MM3AVPlayerLayerInitWithPlayer);
    }
    // 常驻轮询只在 app 活跃期:退后台停,回前台重启(对齐原版)。
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *n) {
            if (MMOn(@"slideshowProgressEnabled"))
                [[MM3SlideshowManager shared] requestRefresh];
        }];
        [nc addObserverForName:UIApplicationWillResignActiveNotification
                        object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *n) {
            [[MM3SlideshowManager shared] hideAndStop];
        }];
    });
    if (MMOn(@"slideshowProgressEnabled"))
        [[MM3SlideshowManager shared] requestRefresh];
}

#pragma mark - 2. 透明小组件(removeWidgetBGEnabled 等三开关)

// 命中 ID 集合:第三方 3 + 系统 14。系统 ID 前缀有个别不确定
// (Mail/ScreenTime/Fitness/Passbook/Sleep/Music 等),故全 ID 集合之外
// 再按 ".<末段>" 后缀兜底匹配,避免前缀猜错整项失效;真机待核对。
static NSSet<NSString *> *MM3WidgetIDs(void) {
    static NSSet<NSString *> *ids;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ids = [NSSet setWithArray:@[
            @"com.growing.topwidgetsplus.Widget",
            @"dk.simonbs.Scriptable.ScriptableWidget",
            @"wiki.qaq.trapp.LaunchPad",
            @"com.apple.mobiletimer.WorldClockWidget",
            @"com.apple.mobilecal.CalendarWidgetExtension",
            @"com.apple.mobilemail.MailWidgetExtension",
            @"com.apple.ScreenTimeWidgetExtension",
            @"com.apple.reminders.WidgetExtension",
            @"com.apple.weather.widget",
            @"com.apple.FitnessWidget",
            @"com.apple.PassbookWidgets",
            @"com.apple.SleepWidgetExtension",
            @"com.apple.tips.TipsSwift",
            @"com.apple.MusicWidgets",
            @"com.apple.gamecenter.widgets.extension",
            @"com.apple.tv.TVWidgetExtension",
            @"com.apple.news.widget",
        ]];
    });
    return ids;
}

static BOOL MM3WidgetIDHit(NSString *wid) {
    if (![wid isKindOfClass:[NSString class]] || wid.length == 0) return NO;
    if ([MM3WidgetIDs() containsObject:wid]) return YES;
    static NSArray<NSString *> *suffixes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        suffixes = @[@".WorldClockWidget", @".CalendarWidgetExtension",
                     @".MailWidgetExtension", @".ScreenTimeWidgetExtension",
                     @".reminders.WidgetExtension", @".weather.widget",
                     @".FitnessWidget", @".PassbookWidgets",
                     @".SleepWidgetExtension", @".tips.TipsSwift",
                     @".MusicWidgets", @".gamecenter.widgets.extension",
                     @".tv.TVWidgetExtension", @".news.widget"];
    });
    for (NSString *suffix in suffixes)
        if ([wid hasSuffix:suffix]) return YES;
    return NO;
}

static NSString *MM3WidgetIDFromObject(id obj, int depth) {
    if (!obj || depth > 2) return nil;
    for (NSString *key in @[@"extensionBundleIdentifier",
                            @"widgetExtensionBundleIdentifier",
                            @"extensionIdentifier"]) {
        NSString *v = MM3StringProp(obj, key);
        if (v.length) return v;
    }
    for (NSString *key in @[@"widget", @"widgetExtension", @"extension",
                            @"descriptor", @"configuration", @"scene"]) {
        id sub = MM3Prop(obj, key);
        if (sub && sub != obj) {
            NSString *v = MM3WidgetIDFromObject(sub, depth + 1);
            if (v.length) return v;
        }
    }
    return nil;
}

static BOOL MM3WidgetHit(id self) {
    return MM3WidgetIDHit(MM3WidgetIDFromObject(self, 0));
}

#pragma mark 小组件 SpringBoard 支

static char mm3KeyWidgetAlphaZero;   // view -> @YES(alpha 被我们置 0)
static char mm3KeyWidgetSavedBG;     // view -> UIColor/NSNull(原背景色)
static NSHashTable *mm3WidgetHostVCs; // 弱表:命中 host VC,关时重刷材质

static BOOL MM3WidgetRegisterHost(id vc) {
    if (!vc) return NO;
    if (!mm3WidgetHostVCs)
        mm3WidgetHostVCs = [NSHashTable weakObjectsHashTable];
    BOOL isNew = ![mm3WidgetHostVCs containsObject:vc];
    [mm3WidgetHostVCs addObject:vc];
    // 关状态下新出现的 host(如天气在堆叠/Today 后出现)立即排还原,
    // 否则登记发生在最后一次还原之后,透明快照没人给它强制重刷。
    if (isNew && !mm3CacheWidgetOn) MM3WidgetScheduleRestore(YES);
    return isNew;
}
static void MM3WidgetZeroAlpha(UIView *view) {
    if (!view) return;
    objc_setAssociatedObject(view, &mm3KeyWidgetAlphaZero, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.alpha = 0.0;
}
static void MM3WidgetRestoreAlphaTree(UIView *view) {
    if (objc_getAssociatedObject(view, &mm3KeyWidgetAlphaZero)) {
        view.alpha = 1.0;
        objc_setAssociatedObject(view, &mm3KeyWidgetAlphaZero, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id saved = objc_getAssociatedObject(view, &mm3KeyWidgetSavedBG);
    if (saved) {
        view.backgroundColor =
            [saved isKindOfClass:[UIColor class]] ? saved : nil;
        objc_setAssociatedObject(view, &mm3KeyWidgetSavedBG, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [view setNeedsLayout];
    [view setNeedsDisplay];
    for (UIView *sub in view.subviews) MM3WidgetRestoreAlphaTree(sub);
}
// 注销后新 SpringBoard 进程关联标记全丢,此前 alpha 置 0 的材质/
// effect 视图若被系统复用仍是 0 且无标记可认:host 子树内 alpha==0
// 的 MTMaterialView/UIVisualEffectView 一并恢复(原生不应为 0)。
static void MM3WidgetRestoreMaterialAlpha(UIView *view) {
    if (view.alpha == 0.0 &&
        ([view isKindOfClass:[UIVisualEffectView class]] ||
         MM3IsKind(view, "MTMaterialView")))
        view.alpha = 1.0;
    for (UIView *sub in view.subviews) MM3WidgetRestoreMaterialAlpha(sub);
}
static BOOL MM3WidgetIsHostVC(id vc) {
    NSString *name = NSStringFromClass([vc class]);
    return [name containsString:@"CHUISAvocadoHostViewController"] ||
           [name containsString:@"CHUISWidgetHostViewController"] ||
           [name containsString:@"SBHWidgetViewController"] ||
           [name containsString:@"SBHWidgetStackViewController"] ||
           [name containsString:@"WGWidgetListItemViewController"];
}
static void MM3WidgetCollectHosts(id vc, NSMutableSet *out, int depth) {
    if (!vc || depth > 12 || [out containsObject:vc]) return;
    if (MM3WidgetIsHostVC(vc)) {
        [out addObject:vc];
        MM3WidgetRegisterHost(vc);
    }
    id children = MM3Prop(vc, @"childViewControllers");
    if ([children isKindOfClass:[NSArray class]])
        for (id child in children)
            MM3WidgetCollectHosts(child, out, depth + 1);
    MM3WidgetCollectHosts(MM3Prop(vc, @"presentedViewController"), out,
                          depth + 1);
}
// host VC 未必在 rootVC 子 VC 链上(桌面小组件挂 icon list 视图层级):
// 遍历窗口视图树,沿 responder 链找 host VC。
static void MM3WidgetCollectHostsFromView(UIView *view, NSMutableSet *out,
                                          int depth) {
    if (!view || depth > 24) return;
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if ([r isKindOfClass:[UIViewController class]] &&
            MM3WidgetIsHostVC(r)) {
            [out addObject:r];
            MM3WidgetRegisterHost(r);
            break;
        }
        if ([r isKindOfClass:[UIWindow class]]) break;
    }
    for (UIView *sub in view.subviews)
        MM3WidgetCollectHostsFromView(sub, out, depth + 1);
}
// 关:还原 alpha/背景色/窗口深色,重刷 host 材质与持久快照,逼重绘。
// host 不靠注册表:注销后新进程注册表为空,遍历窗口 VC 树现找;
// 材质/快照更新在关状态下 hook 直通 orig,不会被自己吞掉。
static void MM3WidgetRestoreAll(void) {
    if (mm3CacheWidgetOn) return;
    NSMutableSet *hosts = [NSMutableSet set];
    for (id vc in [mm3WidgetHostVCs allObjects]) [hosts addObject:vc];
    for (UIWindow *win in MM3AllWindows()) {
        if ([win respondsToSelector:@selector(setOverrideUserInterfaceStyle:)])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                win, @selector(setOverrideUserInterfaceStyle:), 0);
        MM3WidgetRestoreAlphaTree(win);
        MM3WidgetCollectHosts(win.rootViewController, hosts, 0);
        MM3WidgetCollectHostsFromView(win, hosts, 0);
    }
    // 快照强制重刷节流按 host 计:IfNecessary 可能因快照已存在而跳过,
    // 必须直调 _updatePersistedSnapshotContent 才换掉透明快照。
    // 全局节流会被注销后先扫到的其它 host 消耗,天气 host 稍后出现
    // 就只剩 IfNecessary 跳过、透明快照残留;每 host 首次还原必刷。
    static char mm3KeyWidgetSnapshotAt;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    for (id vc in hosts) {
        NSTimeInterval last =
            [objc_getAssociatedObject(vc, &mm3KeyWidgetSnapshotAt) doubleValue];
        BOOL snapshotDue = (now - last) > 10.0;
        if (snapshotDue)
            objc_setAssociatedObject(vc, &mm3KeyWidgetSnapshotAt, @(now),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (NSString *name in @[@"_updateBackgroundMaterialAndColor",
                                 @"_updatePersistedSnapshotContentIfNecessary",
                                 @"_updatePersistedSnapshotContent",
                                 @"updatePersistedSnapshotContent",
                                 @"_invalidatePersistedSnapshot",
                                 @"invalidateSnapshot"]) {
            if (!snapshotDue &&
                [name isEqualToString:@"_updatePersistedSnapshotContent"])
                continue;
            SEL sel = NSSelectorFromString(name);
            if ([vc respondsToSelector:sel])
                ((void (*)(id, SEL))objc_msgSend)(vc, sel);
        }
        UIView *view = MM3Prop(vc, @"view");
        if ([view isKindOfClass:[UIView class]]) {
            MM3WidgetRestoreAlphaTree(view);
            MM3WidgetRestoreMaterialAlpha(view);
            [view setNeedsLayout];
            [view setNeedsDisplay];
            [view layoutIfNeeded];
        }
    }
}
// 节流排还原:force(跳变/host 出现)立即排;普通刷新 3 秒内只排一次,
// 避免 install 重试与 layout 周期刷新反复全树扫描。
static void MM3WidgetScheduleRestore(BOOL force) {
    static NSTimeInterval lastScheduled;
    static BOOL pending;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!force && pending && (now - lastScheduled) < 1.0) return;
    if (!force && (now - lastScheduled) < 3.0) return;
    if (force && pending && (now - lastScheduled) < 2.0) return;
    lastScheduled = now;
    pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        pending = NO;
        MM3WidgetRestoreAll();
    });
    if (force) { // host/窗口稍后才建、renderer 门控稍后翻关,延迟多扫兜底
        for (NSNumber *delay in @[@0.5, @2.0, @12.0])
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MM3WidgetRestoreAll(); });
    }
}

// _updateBackgroundMaterialAndColor / _updatePersistedSnapshotContent /
// _updatePersistedSnapshotContentIfNecessary:命中吞掉。
static void MM3WidgetSwallowVoid(id self, SEL _cmd) {
    MM3WidgetRegisterHost(self); // 关时也登记,还原扫描才找得到
    if (mm3CacheWidgetOn && MM3WidgetHit(self)) return;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetSwallowVoid);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static id MM3WidgetScreenshotManager(id self, SEL _cmd) {
    MM3WidgetRegisterHost(self);
    if (mm3CacheWidgetOn && MM3WidgetHit(self)) return nil;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetScreenshotManager);
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
}

static id MM3WidgetSnapshotImage(id self, SEL _cmd, id url) {
    MM3WidgetRegisterHost(self);
    if (mm3CacheWidgetOn && MM3WidgetHit(self)) return nil;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetSnapshotImage);
    return orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, url) : nil;
}

// colorScheme getter(NSInteger):dark 开返回 2。
// SpringBoard 支须命中;renderer 支 scene/属性对象未必带 widget ID,
// 以进程分流为准,不再要求命中。
static NSInteger MM3WidgetColorScheme(id self, SEL _cmd) {
    if (mm3CacheWidgetOn && mm3CacheWidgetDarkOn &&
        (mm3IsRenderer || MM3WidgetHit(self)))
        return 2;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetColorScheme);
    return orig ? ((NSInteger (*)(id, SEL))orig)(self, _cmd) : 0;
}

static void MM3ClearMaterialViews(UIView *view) {
    if (MM3IsKind(view, "MTMaterialView")) MM3WidgetZeroAlpha(view);
    for (UIView *sub in view.subviews) MM3ClearMaterialViews(sub);
}

// SBHWidgetViewController:首子视图 UIVisualEffectView alpha 0(命中时);
// SBHWidgetStackViewController/WGWidgetListItemViewController:
// material 开时 MTMaterialView alpha 0。
static void MM3WidgetViewWillAppear(id self, SEL _cmd, BOOL animated) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetViewWillAppear);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    UIView *view = MM3Prop(self, @"view");
    if (![view isKindOfClass:[UIView class]]) return;
    if (!mm3CacheWidgetOn) { // 关:还原 alpha 并强制重刷材质/快照
        MM3WidgetRegisterHost(self);
        MM3WidgetRestoreAlphaTree(view);
        MM3WidgetScheduleRestore(YES);
        return;
    }
    MM3WidgetRegisterHost(self);
    if (MM3NameContains(self, @"SBHWidgetViewController") &&
        !MM3NameContains(self, @"Stack") && MM3WidgetHit(self)) {
        UIView *first = view.subviews.firstObject;
        if ([first isKindOfClass:[UIVisualEffectView class]])
            MM3WidgetZeroAlpha(first);
    }
    if (mm3CacheWidgetMaterialOn &&
        (MM3NameContains(self, @"SBHWidgetStackViewController") ||
         MM3NameContains(self, @"WGWidgetListItemViewController")))
        MM3ClearMaterialViews(view);
}

// SBIconView iconLabelAlpha/effectiveIconLabelAlpha(double):
// icon 为 SBWidgetIcon 时返回 0(小组件不显示桌面标签)。
static double MM3WidgetIconLabelAlpha(id self, SEL _cmd) {
    if (mm3CacheWidgetOn && MM3IsKind(MM3Prop(self, @"icon"), "SBWidgetIcon"))
        return 0.0;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetIconLabelAlpha);
    return orig ? ((double (*)(id, SEL))orig)(self, _cmd) : 1.0;
}

static void MM3InstallWidgetSpringBoard(void) {
    Class avocado = MM3Cls("CHUISAvocadoHostViewController");
    if (avocado) {
        MM3Swizzle(avocado,
                   NSSelectorFromString(@"_updateBackgroundMaterialAndColor"),
                   (IMP)MM3WidgetSwallowVoid);
        MM3Swizzle(avocado, NSSelectorFromString(@"screenshotManager"),
                   (IMP)MM3WidgetScreenshotManager);
    }
    Class host = MM3Cls("CHUISWidgetHostViewController");
    if (host) {
        MM3Swizzle(host, NSSelectorFromString(@"colorScheme"),
                   (IMP)MM3WidgetColorScheme);
        MM3Swizzle(host,
                   NSSelectorFromString(@"_updateBackgroundMaterialAndColor"),
                   (IMP)MM3WidgetSwallowVoid);
        MM3Swizzle(host,
                   NSSelectorFromString(@"_updatePersistedSnapshotContent"),
                   (IMP)MM3WidgetSwallowVoid);
        MM3Swizzle(host, NSSelectorFromString(
                       @"_updatePersistedSnapshotContentIfNecessary"),
                   (IMP)MM3WidgetSwallowVoid);
        MM3Swizzle(host, NSSelectorFromString(@"_snapshotImageFromURL:"),
                   (IMP)MM3WidgetSnapshotImage);
        MM3Swizzle(host, NSSelectorFromString(@"screenshotManager"),
                   (IMP)MM3WidgetScreenshotManager);
    }
    Class sbhWidget = MM3Cls("SBHWidgetViewController");
    if (sbhWidget)
        MM3Swizzle(sbhWidget, @selector(viewWillAppear:),
                   (IMP)MM3WidgetViewWillAppear);
    Class stack = MM3Cls("SBHWidgetStackViewController");
    if (stack)
        MM3Swizzle(stack, @selector(viewWillAppear:),
                   (IMP)MM3WidgetViewWillAppear);
    Class listItem = MM3Cls("WGWidgetListItemViewController");
    if (listItem)
        MM3Swizzle(listItem, @selector(viewWillAppear:),
                   (IMP)MM3WidgetViewWillAppear);
    Class iconView = MM3Cls("SBIconView");
    if (iconView) {
        MM3Swizzle(iconView, NSSelectorFromString(@"iconLabelAlpha"),
                   (IMP)MM3WidgetIconLabelAlpha);
        MM3Swizzle(iconView, NSSelectorFromString(@"effectiveIconLabelAlpha"),
                   (IMP)MM3WidgetIconLabelAlpha);
    }
}

#pragma mark 小组件 renderer 支(chronod / WidgetRenderer-*)
// 绝不能在 SpringBoard 装 UIView/RBLayer/RBShape 组:仅 mm3IsRenderer 时装。

static char mm3KeyWidgetWindowMark;

static id MM3WidgetWindowInit(id self, SEL _cmd, id scene) {
    BOOL sceneIsWidget = MM3NameContains(scene, @"CHUISAvocadoWindowScene") ||
                         MM3NameContains(scene, @"CHUISWidgetScene");
    BOOL hit = sceneIsWidget && MM3WidgetIDHit(MM3WidgetIDFromObject(scene, 0));
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetWindowInit);
    id result = orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, scene) : self;
    if (result && mm3CacheWidgetOn && hit) {
        objc_setAssociatedObject(result, &mm3KeyWidgetWindowMark, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // 仅命中窗口且强制深色子开关开才设深色,不无条件强改
        if (mm3CacheWidgetDarkOn &&
            [result respondsToSelector:@selector(setOverrideUserInterfaceStyle:)])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                result, @selector(setOverrideUserInterfaceStyle:), 2);
    }
    return result;
}

// renderer 进程注销不重启,prefschanged 未必送达沙盒、notify gate
// 状态也可能在 SpringBoard 重启时丢失读到默认开:热路径按时间
// 节流真重读门控(1 秒一次),不能只靠 900 次 layout 计数。
static void MM3WidgetMaybeReloadGates(void) {
    static NSTimeInterval lastReload;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if ((now - lastReload) < 1.0) return;
    lastReload = now;
    BOOL wasOn = mm3CacheWidgetOn;
    MMGateReload();
    MM3RefreshCaches();
    // renderer 门控开->关:已清零的 RBShape/已清背景色不会自己恢复,
    // 静态天气视图不重新 layout 就一直透明;逼所有窗口重排重绘,
    // layout 还原分支恢复背景色,新归档按关状态渲染。
    if (wasOn && !mm3CacheWidgetOn && mm3IsRenderer) {
        dispatch_async(dispatch_get_main_queue(), ^{
            for (UIWindow *win in MM3AllWindows()) {
                if ([win respondsToSelector:
                        @selector(setOverrideUserInterfaceStyle:)])
                    ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                        win, @selector(setOverrideUserInterfaceStyle:), 0);
                [win setNeedsLayout];
                [win setNeedsDisplay];
                for (UIView *sub in win.subviews) {
                    [sub setNeedsLayout];
                    [sub setNeedsDisplay];
                }
            }
        });
    }
}
static void MM3WidgetLayoutSubviews(id self, SEL _cmd) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3WidgetLayoutSubviews);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    static NSUInteger counter;
    if ((++counter % 60) == 0) MM3WidgetMaybeReloadGates();
    if (!mm3IsRenderer) return;
    if (!mm3CacheWidgetOn) { // 关:还原此前被清掉的背景色
        UIView *view = (UIView *)self;
        id saved = objc_getAssociatedObject(view, &mm3KeyWidgetSavedBG);
        if (saved) {
            view.backgroundColor =
                [saved isKindOfClass:[UIColor class]] ? saved : nil;
            objc_setAssociatedObject(view, &mm3KeyWidgetSavedBG, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [view setNeedsDisplay];
        }
        return;
    }
    Class hosting = MM3Cls("UIHostingView");
    if (hosting && [self isKindOfClass:hosting]) return;
    if (!hosting && MM3NameContains(self, @"UIHostingView")) return;
    UIView *view = (UIView *)self;
    if (!objc_getAssociatedObject(view, &mm3KeyWidgetSavedBG))
        objc_setAssociatedObject(
            view, &mm3KeyWidgetSavedBG,
            view.backgroundColor ?: [NSNull null],
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.backgroundColor = [UIColor clearColor];
}

// RBLayer display / RBShape setRect:(CGRect):线程字典计数,
// 宽高均 >150 的大矩形第 1 个放行、之后改 CGRectZero(iOS 16 逻辑,
// 背景大圆角矩形只留一个,其余透明)。
static NSString *const MM3RBCountKey = @"MM3RBBigRectCount";

static void MM3RBLayerDisplay(id self, SEL _cmd) {
    if (mm3IsRenderer) MM3WidgetMaybeReloadGates();
    NSMutableDictionary *dict = [NSThread currentThread].threadDictionary;
    BOOL active = mm3CacheWidgetOn && mm3IsRenderer;
    if (active) dict[MM3RBCountKey] = @0;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3RBLayerDisplay);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (active) [dict removeObjectForKey:MM3RBCountKey];
}

static void MM3RBShapeSetRect(id self, SEL _cmd, CGRect rect) {
    if (mm3IsRenderer) MM3WidgetMaybeReloadGates(); // 防陈旧开状态烘焙归档
    if (mm3CacheWidgetOn && mm3IsRenderer &&
        CGRectGetWidth(rect) > 150.0 && CGRectGetHeight(rect) > 150.0) {
        NSMutableDictionary *dict = [NSThread currentThread].threadDictionary;
        NSInteger count = [dict[MM3RBCountKey] integerValue] + 1;
        dict[MM3RBCountKey] = @(count);
        if (count > 1) rect = CGRectZero;
    }
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3RBShapeSetRect);
    if (orig) ((void (*)(id, SEL, CGRect))orig)(self, _cmd, rect);
}

static void MM3InstallWidgetRenderer(void) {
    if (!mm3IsRenderer) return;
    MM3Swizzle([UIWindow class], @selector(initWithWindowScene:),
               (IMP)MM3WidgetWindowInit);
    static const char *colorSchemeNames[] = {
        "CHUISWidgetScene", "CHSMutableScreenshotPresentationAttributes",
        "CHSScreenshotPresentationAttributes", NULL};
    for (int i = 0; colorSchemeNames[i]; i++) {
        Class cls = MM3Cls(colorSchemeNames[i]);
        if (cls) MM3Swizzle(cls, NSSelectorFromString(@"colorScheme"),
                            (IMP)MM3WidgetColorScheme);
    }
    MM3Swizzle([UIView class], @selector(layoutSubviews),
               (IMP)MM3WidgetLayoutSubviews);
    Class rbLayer = MM3Cls("RBLayer");
    if (rbLayer) MM3Swizzle(rbLayer, NSSelectorFromString(@"display"),
                            (IMP)MM3RBLayerDisplay);
    Class rbShape = MM3Cls("RBShape");
    if (rbShape) MM3Swizzle(rbShape, NSSelectorFromString(@"setRect:"),
                            (IMP)MM3RBShapeSetRect);
}

#pragma mark - 3. 备忘录只读(notesReadOnlyEnabled,com.apple.mobilenotes)
// 功能开关 notesReadOnlyEnabled 走 MMOn;锁定状态键 ReadOnlyEnabled
// 存 suite com.unknown.notesreadonly(默认 false),不要用 MMOn 判锁定。

@interface MM3WeakHolder : NSObject
@property (nonatomic, weak) id object;
@end
@implementation MM3WeakHolder
@end

static char mm3KeyNotesButton;     // UINavigationItem -> 锁按钮
static char mm3KeyNotesButtonVC;   // 按钮 -> MM3WeakHolder(VC)
static char mm3KeyNotesButtonKind; // 按钮 -> @"editor"/@"browse"

@interface MM3NotesManager : NSObject
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, assign) BOOL releasedCurrentNote;
@property (nonatomic, copy) NSString *releasedNoteID;
@property (nonatomic, strong) NSHashTable<UIBarButtonItem *> *buttons;
+ (instancetype)shared;
- (BOOL)featureOn;
- (BOOL)effectiveLocked;
- (void)saveLocked;
- (void)refreshAll;
- (void)updateButton:(UIBarButtonItem *)button;
- (void)lockButtonTapped:(UIBarButtonItem *)sender;
@end

static BOOL MM3NotesIsEditorVC(id vc) {
    return MM3IsKind(vc, "ICNoteEditorViewController") ||
           MM3NameContains(vc, @"ICNoteEditorViewController");
}
static BOOL MM3NotesIsBrowseVC(id vc) {
    return MM3IsKind(vc, "ICNoteBrowseViewController") ||
           MM3NameContains(vc, @"ICNoteBrowseViewController");
}

static id MM3NotesCurrentNote(id vc) {
    for (NSString *key in @[@"note", @"currentNote", @"noteObject",
                            @"editingNote", @"representedNote"]) {
        id note = MM3Prop(vc, key);
        if (note) return note;
    }
    return nil;
}

static NSString *MM3NotesNoteID(id vc) {
    id note = MM3NotesCurrentNote(vc);
    for (id obj in @[note ?: [NSNull null], vc ?: [NSNull null]]) {
        if ([obj isKindOfClass:[NSNull class]]) continue;
        for (NSString *key in @[@"identifier", @"noteIdentifier", @"uuid",
                                @"uniqueIdentifier"]) {
            id v = MM3Prop(obj, key);
            if ([v isKindOfClass:[NSString class]] && [v length]) return v;
            if ([v isKindOfClass:[NSUUID class]]) return [v UUIDString];
        }
        id objectID = MM3Prop(obj, @"objectID");
        id uri = MM3Prop(objectID, @"URIRepresentation");
        if ([uri isKindOfClass:[NSURL class]])
            return [(NSURL *)uri absoluteString];
    }
    return nil;
}

static BOOL MM3NotesNoteIsNew(id vc) {
    id note = MM3NotesCurrentNote(vc);
    if (!note) return NO;
    for (NSString *key in @[@"creationDate", @"createdDate", @"dateCreated"]) {
        id v = MM3Prop(note, key);
        if ([v isKindOfClass:[NSDate class]]) {
            NSTimeInterval age = -[(NSDate *)v timeIntervalSinceNow];
            return age >= -5.0 && age <= 20.0; // 新建 20s 内自动放行
        }
    }
    return NO;
}

static BOOL MM3NotesIsNoteTextView(UIView *view) {
    static const char *names[] = {"ICTextView", "ICTK2TextView",
                                  "ICTableColumnTextView", "ICBaseTextView",
                                  "NoteHTMLEditorView", NULL};
    for (int i = 0; names[i]; i++)
        if (MM3IsKind(view, names[i])) return YES;
    return NO;
}

static void MM3NotesCollectTextViews(UIView *view, NSMutableArray *out) {
    if (MM3NotesIsNoteTextView(view)) [out addObject:view];
    for (UIView *sub in view.subviews) MM3NotesCollectTextViews(sub, out);
}

@implementation MM3NotesManager

+ (instancetype)shared {
    static MM3NotesManager *mgr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mgr = [[MM3NotesManager alloc] init];
        mgr.buttons = [NSHashTable weakObjectsHashTable];
        NSUserDefaults *suite =
            [[NSUserDefaults alloc] initWithSuiteName:@"com.unknown.notesreadonly"];
        mgr.locked = [suite boolForKey:@"ReadOnlyEnabled"]; // 默认 false
    });
    return mgr;
}

- (BOOL)featureOn { return MMOn(@"notesReadOnlyEnabled"); }

- (BOOL)effectiveLocked {
    return [self featureOn] && self.locked && !self.releasedCurrentNote;
}

- (void)saveLocked {
    NSUserDefaults *suite =
        [[NSUserDefaults alloc] initWithSuiteName:@"com.unknown.notesreadonly"];
    [suite setBool:self.locked forKey:@"ReadOnlyEnabled"];
    [suite synchronize];
}

- (void)updateButton:(UIBarButtonItem *)button {
    if (!button) return;
    NSString *kind = objc_getAssociatedObject(button, &mm3KeyNotesButtonKind);
    BOOL browse = [kind isEqualToString:@"browse"];
    NSString *symbol;
    BOOL orange;
    if (browse) {
        symbol = @"lock.shield";
        orange = [self featureOn] && self.locked;
    } else if ([self effectiveLocked]) {
        symbol = @"lock.fill";
        orange = YES;
    } else {
        symbol = @"lock.open";
        orange = NO;
    }
    UIImage *image = [UIImage systemImageNamed:symbol];
    if (image) button.image = image;
    button.tintColor = orange ? [UIColor systemOrangeColor] : nil;
}

- (void)refreshAll {
    for (UIBarButtonItem *button in [self.buttons allObjects])
        [self updateButton:button];
    BOOL locked = [self effectiveLocked];
    NSMutableArray *textViews = [NSMutableArray array];
    for (UIWindow *win in MM3AllWindows())
        MM3NotesCollectTextViews(win, textViews);
    for (UIView *tv in textViews) {
        @try {
            if ([tv respondsToSelector:@selector(setEditable:)])
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    tv, @selector(setEditable:), !locked);
            if ([tv respondsToSelector:@selector(setSelectable:)])
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    tv, @selector(setSelectable:), YES);
            if (locked && tv.isFirstResponder) [tv resignFirstResponder];
        } @catch (__unused NSException *e) {}
    }
}

- (void)discardMarkedText {
    NSMutableArray *textViews = [NSMutableArray array];
    for (UIWindow *win in MM3AllWindows())
        MM3NotesCollectTextViews(win, textViews);
    for (UIView *tv in textViews) {
        @try {
            if ([tv respondsToSelector:@selector(unmarkText)])
                ((void (*)(id, SEL))objc_msgSend)(tv, @selector(unmarkText));
        } @catch (__unused NSException *e) {}
    }
}

- (void)lockButtonTapped:(UIBarButtonItem *)sender {
    if (![self featureOn]) return;
    MM3WeakHolder *holder =
        objc_getAssociatedObject(sender, &mm3KeyNotesButtonVC);
    id vc = holder.object;
    NSString *kind = objc_getAssociatedObject(sender, &mm3KeyNotesButtonKind);
    if ([kind isEqualToString:@"browse"]) {
        // 浏览页 masterToggle:翻转全局锁定。
        self.locked = !self.locked;
        self.releasedCurrentNote = NO;
        self.releasedNoteID = nil;
        [self saveLocked];
    } else if ([self effectiveLocked]) {
        // 编辑页有效锁定时:只放行当前笔记,不解全局锁。
        self.releasedCurrentNote = YES;
        self.releasedNoteID = MM3NotesNoteID(vc);
    } else if (self.locked && self.releasedCurrentNote) {
        // 当前笔记已放行时再点:重新锁上当前笔记。
        self.releasedCurrentNote = NO;
        self.releasedNoteID = nil;
    } else {
        // 未锁定时:丢弃 marked text 后置锁定。
        [self discardMarkedText];
        self.locked = YES;
        self.releasedCurrentNote = NO;
        self.releasedNoteID = nil;
        [self saveLocked];
    }
    [self refreshAll];
}

@end

static BOOL MM3NotesLockedNow(void) {
    return [[MM3NotesManager shared] effectiveLocked];
}

// 注入/移除右栏锁按钮。分享恢复、工具栏显隐等细节从简:
// 靠 UINavigationItem setter 拦截重注入防被刷掉。
static void MM3NotesInjectButton(UIViewController *vc, BOOL browse) {
    MM3NotesManager *mgr = [MM3NotesManager shared];
    UINavigationItem *item = vc.navigationItem;
    if (!item) return;
    UIBarButtonItem *button =
        objc_getAssociatedObject(item, &mm3KeyNotesButton);
    if (![mgr featureOn]) {
        if (button) {
            objc_setAssociatedObject(item, &mm3KeyNotesButton, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSMutableArray *items =
                [NSMutableArray arrayWithArray:item.rightBarButtonItems ?: @[]];
            [items removeObject:button];
            item.rightBarButtonItems = items;
        }
        return;
    }
    if (!button) {
        button = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"lock.open"]
                    style:UIBarButtonItemStylePlain
                   target:mgr
                   action:@selector(lockButtonTapped:)];
        objc_setAssociatedObject(item, &mm3KeyNotesButton, button,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [mgr.buttons addObject:button];
    }
    MM3WeakHolder *holder = [[MM3WeakHolder alloc] init];
    holder.object = vc;
    objc_setAssociatedObject(button, &mm3KeyNotesButtonVC, holder,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &mm3KeyNotesButtonKind,
                             browse ? @"browse" : @"editor",
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [mgr updateButton:button];
    NSArray *items = item.rightBarButtonItems ?: @[];
    if (![items containsObject:button]) {
        NSMutableArray *merged = [NSMutableArray arrayWithObject:button];
        [merged addObjectsFromArray:items];
        item.rightBarButtonItems = merged;
    }
}

#pragma mark 备忘录 hooks

static void MM3NotesSetEditable(id self, SEL _cmd, BOOL editable) {
    if (MM3NotesLockedNow()) editable = NO;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesSetEditable);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, editable);
}

// _shouldBecomeEditableUponFocus / shouldBecomeEditableUponFocus / isEditable
static BOOL MM3NotesEditableGetter(id self, SEL _cmd) {
    if (MM3NotesLockedNow()) return NO;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesEditableGetter);
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}

// insertText:/paste:/cut:(id 参数)
static void MM3NotesSwallowId(id self, SEL _cmd, id arg) {
    if (MM3NotesLockedNow()) return;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesSwallowId);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
}

// deleteBackward(无参)
static void MM3NotesSwallowVoid(id self, SEL _cmd) {
    if (MM3NotesLockedNow()) return;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesSwallowVoid);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

// ICNoteEditorNavigationItemConfiguration
// checklistAction:/inlineSketchAction:(id 参数),锁定时吞。
static void MM3NotesConfigAction(id self, SEL _cmd, id arg) {
    if (MM3NotesLockedNow()) return;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesConfigAction);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
}

// NSUndoManager(仅备忘录进程装):undo/redo 吞,canUndo/canRedo NO。
static void MM3NotesUndoVoid(id self, SEL _cmd) {
    if (MM3NotesLockedNow()) return;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesUndoVoid);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}
static BOOL MM3NotesUndoBool(id self, SEL _cmd) {
    if (MM3NotesLockedNow()) return NO;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesUndoBool);
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}

static void MM3NotesViewDidAppear(id self, SEL _cmd, BOOL animated) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesViewDidAppear);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    BOOL editor = MM3NotesIsEditorVC(self);
    BOOL browse = !editor && MM3NotesIsBrowseVC(self);
    if (!editor && !browse) return;
    MM3NotesManager *mgr = [MM3NotesManager shared];
    if (editor && [mgr featureOn] && mgr.locked) {
        NSString *noteID = MM3NotesNoteID(self);
        if (!noteID || !mgr.releasedNoteID ||
            ![mgr.releasedNoteID isEqualToString:noteID])
            mgr.releasedCurrentNote = NO; // ID 取不到也清,防放行串篇
        if (mgr.releasedNoteID && noteID &&
            [mgr.releasedNoteID isEqualToString:noteID])
            mgr.releasedCurrentNote = YES;
        if (MM3NotesNoteIsNew(self)) {
            mgr.releasedCurrentNote = YES;
            mgr.releasedNoteID = noteID;
        }
    }
    MM3NotesInjectButton((UIViewController *)self, browse);
    if ([mgr featureOn]) [mgr refreshAll];
}

// UINavigationItem setter 拦截:系统刷掉右栏时把锁按钮重注入。
static NSArray *MM3NotesAugmentedItems(id navItem, NSArray *items) {
    if (![[MM3NotesManager shared] featureOn]) return items;
    UIBarButtonItem *button =
        objc_getAssociatedObject(navItem, &mm3KeyNotesButton);
    if (!button || [items containsObject:button]) return items;
    NSMutableArray *merged = [NSMutableArray arrayWithObject:button];
    if (items) [merged addObjectsFromArray:items];
    return merged;
}

static void MM3NotesSetRightItems(id self, SEL _cmd, NSArray *items) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesSetRightItems);
    if (orig)
        ((void (*)(id, SEL, NSArray *))orig)(
            self, _cmd, MM3NotesAugmentedItems(self, items));
}

static void MM3NotesSetRightItemsAnimated(id self, SEL _cmd, NSArray *items,
                                          BOOL animated) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesSetRightItemsAnimated);
    if (orig)
        ((void (*)(id, SEL, NSArray *, BOOL))orig)(
            self, _cmd, MM3NotesAugmentedItems(self, items), animated);
}

static void MM3NotesSetRightItem(id self, SEL _cmd, id item) {
    UIBarButtonItem *button =
        objc_getAssociatedObject(self, &mm3KeyNotesButton);
    if (button && item != button &&
        [[MM3NotesManager shared] featureOn]) {
        NSMutableArray *items = [NSMutableArray arrayWithObject:button];
        if (item) [items addObject:item];
        ((UINavigationItem *)self).rightBarButtonItems = items;
        return;
    }
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3NotesSetRightItem);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, item);
}

static void MM3InstallNotes(void) {
    static const char *textViewNames[] = {"ICTextView", "ICTK2TextView",
                                          "ICTableColumnTextView",
                                          "ICBaseTextView",
                                          "NoteHTMLEditorView", NULL};
    for (int i = 0; textViewNames[i]; i++) {
        Class cls = MM3Cls(textViewNames[i]);
        if (!cls) continue;
        MM3Swizzle(cls, @selector(setEditable:), (IMP)MM3NotesSetEditable);
        MM3Swizzle(cls, NSSelectorFromString(@"_shouldBecomeEditableUponFocus"),
                   (IMP)MM3NotesEditableGetter);
        MM3Swizzle(cls, NSSelectorFromString(@"shouldBecomeEditableUponFocus"),
                   (IMP)MM3NotesEditableGetter);
        MM3Swizzle(cls, @selector(isEditable), (IMP)MM3NotesEditableGetter);
        MM3Swizzle(cls, @selector(insertText:), (IMP)MM3NotesSwallowId);
        MM3Swizzle(cls, @selector(paste:), (IMP)MM3NotesSwallowId);
        MM3Swizzle(cls, @selector(cut:), (IMP)MM3NotesSwallowId);
        MM3Swizzle(cls, @selector(deleteBackward), (IMP)MM3NotesSwallowVoid);
    }
    Class config = MM3Cls("ICNoteEditorNavigationItemConfiguration");
    if (config) {
        MM3Swizzle(config, NSSelectorFromString(@"checklistAction:"),
                   (IMP)MM3NotesConfigAction);
        MM3Swizzle(config, NSSelectorFromString(@"inlineSketchAction:"),
                   (IMP)MM3NotesConfigAction);
    }
    MM3Swizzle([NSUndoManager class], @selector(undo), (IMP)MM3NotesUndoVoid);
    MM3Swizzle([NSUndoManager class], @selector(redo), (IMP)MM3NotesUndoVoid);
    MM3Swizzle([NSUndoManager class], @selector(canUndo),
               (IMP)MM3NotesUndoBool);
    MM3Swizzle([NSUndoManager class], @selector(canRedo),
               (IMP)MM3NotesUndoBool);
    MM3Swizzle([UIViewController class], @selector(viewDidAppear:),
               (IMP)MM3NotesViewDidAppear);
    MM3Swizzle([UINavigationItem class], @selector(setRightBarButtonItems:),
               (IMP)MM3NotesSetRightItems);
    MM3Swizzle([UINavigationItem class],
               @selector(setRightBarButtonItems:animated:),
               (IMP)MM3NotesSetRightItemsAnimated);
    MM3Swizzle([UINavigationItem class], @selector(setRightBarButtonItem:),
               (IMP)MM3NotesSetRightItem);
}

#pragma mark - 4. 键盘滑动移光标(swipeSelectionEnabled,.app 主进程+SpringBoard)

@interface SSPanGestureRecognizer : UIPanGestureRecognizer
@end

@implementation SSPanGestureRecognizer
// AKFlickGestureRecognizer(日文 flick 输入)不许抢占本手势;其他手势可。
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)gesture {
    if (MM3NameContains(gesture, @"AKFlickGestureRecognizer")) return NO;
    return YES;
}
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)gesture {
    return NO;
}
@end

static char mm3KeySwipePan;
static char mm3KeySwipeLastX;
static char mm3KeySwipeAnchorStart;
static char mm3KeySwipeAnchorEnd;
static NSString *mm3SwipeStartKey;      // 起始键 representedString
static BOOL mm3SwipeDeleteSelecting;    // 从删除键滑出选字中
static BOOL mm3SwipePanActive;

static id MM3SwipeDelegate(id keyboard) {
    for (NSString *key in @[@"inputDelegate", @"delegate", @"_inputDelegate"]) {
        id delegate = MM3Prop(keyboard, key);
        if (delegate && ([delegate respondsToSelector:@selector(selectedTextRange)] ||
                         MM3NameContains(delegate, @"WKContentView")))
            return delegate;
    }
    return nil;
}

static BOOL MM3SwipeMoveOnce(id delegate, NSInteger direction, BOOL word,
                             BOOL selecting, id anchorStart, id anchorEnd) {
    if (!delegate) return NO;
    @try {
        if (MM3NameContains(delegate, @"WKContentView")) {
            SEL sel = direction < 0
                ? NSSelectorFromString(@"_moveLeft:withHistory:")
                : NSSelectorFromString(@"_moveRight:withHistory:");
            if ([delegate respondsToSelector:sel]) {
                // 私有签名近似:两参传 nil/NO 均落在零寄存器;选字延伸
                // 在 WKContentView 上从简为普通移动,待真机验证。
                ((void (*)(id, SEL, id, id))objc_msgSend)(delegate, sel, nil, nil);
                return YES;
            }
            return NO;
        }
        if (![delegate respondsToSelector:@selector(selectedTextRange)] ||
            ![delegate respondsToSelector:@selector(setSelectedTextRange:)] ||
            ![delegate respondsToSelector:@selector(textRangeFromPosition:toPosition:)])
            return NO;
        id<UITextInput> input = (id<UITextInput>)delegate;
        UITextRange *range = input.selectedTextRange;
        if (!range) return NO;
        id anchor = selecting ? (direction > 0 ? anchorStart : anchorEnd) : nil;
        UITextPosition *moving = direction > 0 ? range.end : range.start;
        UITextPosition *newPos = nil;
        if (word && [delegate respondsToSelector:@selector(tokenizer)]) {
            id<UITextInputTokenizer> tokenizer = input.tokenizer;
            if (tokenizer)
                newPos = [tokenizer positionFromPosition:moving
                                              toBoundary:UITextGranularityWord
                                             inDirection:direction > 0
                                                 ? UITextStorageDirectionForward
                                                 : UITextStorageDirectionBackward];
        }
        if (!newPos &&
            [delegate respondsToSelector:@selector(positionFromPosition:offset:)])
            newPos = [input positionFromPosition:moving offset:direction];
        if (!newPos) return NO;
        UITextPosition *startPos = selecting && anchor ? anchor : newPos;
        UITextPosition *endPos = newPos;
        if (selecting && anchor &&
            [delegate respondsToSelector:@selector(comparePosition:toPosition:)] &&
            [input comparePosition:startPos toPosition:endPos] == NSOrderedDescending) {
            UITextPosition *tmp = startPos;
            startPos = endPos;
            endPos = tmp;
        }
        UITextRange *newRange = [input textRangeFromPosition:startPos
                                                  toPosition:endPos];
        if (!newRange) return NO;
        input.selectedTextRange = newRange;
        return YES;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

// shiftState 私有类型未核实(可能是 int 枚举而非 NSNumber):
// 按 method type encoding 分发,标量绝不按 id 接收 retain。
static BOOL MM3ShiftStateActive(id obj) {
    if (!obj) return NO;
    SEL sel = NSSelectorFromString(@"shiftState");
    Method m = class_getInstanceMethod([obj class], sel);
    if (!m) return NO;
    const char *types = method_getTypeEncoding(m);
    if (!types) return NO;
    @try {
        if (types[0] == '@') {
            id state = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
            return [state isKindOfClass:[NSNumber class]] &&
                   [state integerValue] != 0;
        }
        if (types[0] == 'B' || types[0] == 'c')
            return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
        return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel) != 0;
    } @catch (__unused NSException *e) { return NO; }
}
static BOOL MM3SwipeShiftActive(id keyboard) {
    if (MM3BoolProp(keyboard, @"isShifted") ||
        MM3BoolProp(keyboard, @"_isShifted"))
        return YES;
    if (MM3ShiftStateActive(keyboard)) return YES;
    id layout = MM3Prop(keyboard, @"_layout") ?: MM3Prop(keyboard, @"layout");
    if (MM3BoolProp(layout, @"isShifted")) return YES;
    return MM3ShiftStateActive(layout);
}

static BOOL MM3SwipeBlocked(id keyboard) {
    if (MM3BoolProp(keyboard, @"isLongPress") ||
        MM3BoolProp(keyboard, @"_isLongPress"))
        return YES;
    // 滑行输入(QuickPath)进行中不移光标,防打字与移光标打架
    if (MM3BoolProp(keyboard, @"isSwipeTyping") ||
        MM3BoolProp(keyboard, @"_isSwipeTyping") ||
        MM3BoolProp(keyboard, @"isGlideTyping") ||
        MM3BoolProp(MM3Prop(keyboard, @"_layout"), @"isSwipeTyping"))
        return YES;
    id layout = MM3Prop(keyboard, @"_layout") ?: MM3Prop(keyboard, @"layout");
    if (MM3NameContains(layout, @"Handwriting") ||
        MM3NameContains(layout, @"Scribble"))
        return YES;
    id inputMode = MM3Prop(keyboard, @"inputMode");
    NSString *modeID = MM3StringProp(inputMode, @"identifier") ?:
                       MM3StringProp(keyboard, @"inputModeIdentifier");
    if (modeID && ([modeID containsString:@"Handwriting"] ||
                   [modeID containsString:@"Scribble"]))
        return YES;
    // 起始键判定:more 键 / 假名起始键不移光标。
    // 起始键取不到时跳过该判定(见 touches 记录处注释),fail-closed
    // 只针对私有 API 调用本身,不因取不到键而整项失效。
    NSString *startKey = mm3SwipeStartKey;
    if (startKey.length) {
        if ([startKey isEqualToString:@"more"] ||
            [startKey containsString:@"MoreKey"])
            return YES;
        for (NSUInteger i = 0; i < startKey.length; i++) {
            unichar c = [startKey characterAtIndex:i];
            if (c >= 0x3040 && c <= 0x30FF) return YES; // 平/片假名
        }
    }
    return NO;
}

// 新增到 UIKeyboardImpl 的方法(SS_KeyboardGestureDidPan:)。
static void MM3KeyboardGestureDidPan(id self, SEL _cmd,
                                     UIPanGestureRecognizer *pan) {
    UIGestureRecognizerState state = pan.state;
    if (!MMOn(@"swipeSelectionEnabled")) {
        if (state == UIGestureRecognizerStateEnded ||
            state == UIGestureRecognizerStateCancelled ||
            state == UIGestureRecognizerStateFailed) {
            mm3SwipePanActive = NO;
            mm3SwipeDeleteSelecting = NO;
        }
        return; // 开关关入口早退(结束态仍清理,防状态泄漏)
    }
    if (state == UIGestureRecognizerStateEnded ||
        state == UIGestureRecognizerStateCancelled ||
        state == UIGestureRecognizerStateFailed) {
        mm3SwipePanActive = NO;
        mm3SwipeDeleteSelecting = NO;
        objc_setAssociatedObject(self, &mm3KeySwipeLastX, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &mm3KeySwipeAnchorStart, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &mm3KeySwipeAnchorEnd, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (MM3SwipeBlocked(self)) return;
    id delegate = MM3SwipeDelegate(self);
    if (!delegate) return;
    CGPoint translation = [pan translationInView:(UIView *)self];
    if (state == UIGestureRecognizerStateBegan) {
        mm3SwipePanActive = YES;
        objc_setAssociatedObject(self, &mm3KeySwipeLastX, @(translation.x),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        @try {
            if ([delegate respondsToSelector:@selector(selectedTextRange)]) {
                UITextRange *range =
                    ((id<UITextInput>)delegate).selectedTextRange;
                objc_setAssociatedObject(self, &mm3KeySwipeAnchorStart,
                                         range.start,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(self, &mm3KeySwipeAnchorEnd,
                                         range.end,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        } @catch (__unused NSException *e) {}
        return;
    }
    if (state != UIGestureRecognizerStateChanged) return;
    mm3SwipePanActive = YES;
    if ([mm3SwipeStartKey isEqualToString:@"delete"] && translation.x < 0)
        mm3SwipeDeleteSelecting = YES;
    NSNumber *lastNum = objc_getAssociatedObject(self, &mm3KeySwipeLastX);
    double lastX = lastNum ? lastNum.doubleValue : 0.0;
    double threshold =
        UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad ? 18.0 : 30.0;
    NSInteger steps = (NSInteger)((translation.x - lastX) / threshold);
    if (steps == 0) return;
    if (steps > 20) steps = 20;
    if (steps < -20) steps = -20;
    objc_setAssociatedObject(self, &mm3KeySwipeLastX,
                             @(lastX + steps * threshold),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSInteger direction = steps > 0 ? 1 : -1;
    BOOL word = pan.numberOfTouches >= 2; // 1 指按字符,2 指按词
    BOOL selecting = MM3SwipeShiftActive(self) || mm3SwipeDeleteSelecting;
    id anchorStart = objc_getAssociatedObject(self, &mm3KeySwipeAnchorStart);
    id anchorEnd = objc_getAssociatedObject(self, &mm3KeySwipeAnchorEnd);
    for (NSInteger i = 0; i < labs(steps); i++) {
        if (!MM3SwipeMoveOnce(delegate, direction, word, selecting,
                              anchorStart, anchorEnd))
            break;
    }
}

static void MM3SwipeAddPan(id keyboard) {
    if (![keyboard isKindOfClass:[UIView class]]) return;
    if (objc_getAssociatedObject(keyboard, &mm3KeySwipePan)) return;
    for (UIGestureRecognizer *g in ((UIView *)keyboard).gestureRecognizers)
        if ([g isKindOfClass:[SSPanGestureRecognizer class]]) {
            objc_setAssociatedObject(keyboard, &mm3KeySwipePan, g,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
    SEL action = NSSelectorFromString(@"SS_KeyboardGestureDidPan:");
    if (![keyboard respondsToSelector:action]) return;
    SSPanGestureRecognizer *pan =
        [[SSPanGestureRecognizer alloc] initWithTarget:keyboard action:action];
    pan.maximumNumberOfTouches = 2;
    pan.minimumNumberOfTouches = 1;
    pan.cancelsTouchesInView = NO;
    pan.delaysTouchesBegan = NO;
    pan.delaysTouchesEnded = NO;
    [(UIView *)keyboard addGestureRecognizer:pan];
    objc_setAssociatedObject(keyboard, &mm3KeySwipePan, pan,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static id MM3KeyboardInitFrame(id self, SEL _cmd, CGRect frame) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3KeyboardInitFrame);
    id result = orig ? ((id (*)(id, SEL, CGRect))orig)(self, _cmd, frame) : self;
    if (result) MM3SwipeAddPan(result);
    return result;
}

static id MM3KeyboardInitFrameCustom(id self, SEL _cmd, CGRect frame,
                                     BOOL custom) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3KeyboardInitFrameCustom);
    id result = orig
        ? ((id (*)(id, SEL, CGRect, BOOL))orig)(self, _cmd, frame, custom)
        : self;
    if (result) MM3SwipeAddPan(result);
    return result;
}

static NSString *MM3SwipeKeyString(id layout, NSSet *touches) {
    @try {
        UITouch *touch = [touches anyObject];
        if (!touch || ![layout isKindOfClass:[UIView class]]) return nil;
        CGPoint point = [touch locationInView:(UIView *)layout];
        id key = nil;
        for (NSString *name in @[@"keyHitTest:", @"_keyHitTest:"]) {
            SEL sel = NSSelectorFromString(name);
            if ([layout respondsToSelector:sel]) {
                key = ((id (*)(id, SEL, CGPoint))objc_msgSend)(layout, sel, point);
                if (key) break;
            }
        }
        if ([key isKindOfClass:[NSString class]]) return key;
        for (NSString *prop in @[@"representedString", @"name",
                                 @"displayString", @"keyName"]) {
            NSString *v = MM3StringProp(key, prop);
            if (v.length) return v;
        }
    } @catch (__unused NSException *e) {}
    return nil; // 取不到起始键:more/假名/delete 判定跳过,注释见 MM3SwipeBlocked
}

static void MM3LayoutTouchesBegan(id self, SEL _cmd, NSSet *touches,
                                  UIEvent *event) {
    if (MMOn(@"swipeSelectionEnabled")) {
        mm3SwipeStartKey = MM3SwipeKeyString(self, touches);
        mm3SwipeDeleteSelecting = NO;
    }
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3LayoutTouchesBegan);
    if (orig) ((void (*)(id, SEL, NSSet *, UIEvent *))orig)(self, _cmd, touches, event);
}

static void MM3LayoutTouchesMoved(id self, SEL _cmd, NSSet *touches,
                                  UIEvent *event) {
    if (MMOn(@"swipeSelectionEnabled") &&
        [mm3SwipeStartKey isEqualToString:@"delete"])
        mm3SwipeDeleteSelecting = mm3SwipePanActive;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3LayoutTouchesMoved);
    if (orig) ((void (*)(id, SEL, NSSet *, UIEvent *))orig)(self, _cmd, touches, event);
}

static void MM3LayoutTouchesEnded(id self, SEL _cmd, NSSet *touches,
                                  UIEvent *event) {
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3LayoutTouchesEnded);
    if (orig) ((void (*)(id, SEL, NSSet *, UIEvent *))orig)(self, _cmd, touches, event);
    // 起始键清掉;deleteSwipeSelecting 等 pan 结束再清,
    // 免得 touches 先结束、删除重复又恢复。
    mm3SwipeStartKey = nil;
    if (!mm3SwipePanActive) mm3SwipeDeleteSelecting = NO;
}

static void MM3KeyboardHandleDelete(id self, SEL _cmd) {
    if (MMOn(@"swipeSelectionEnabled") && mm3SwipeDeleteSelecting &&
        mm3SwipePanActive)
        return; // 删除滑动选字期间抑制删除
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3KeyboardHandleDelete);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static void MM3KeyboardHandleDeleteRepeat(id self, SEL _cmd, BOOL repeat,
                                          id context) {
    if (MMOn(@"swipeSelectionEnabled") && mm3SwipeDeleteSelecting &&
        mm3SwipePanActive)
        return;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3KeyboardHandleDeleteRepeat);
    if (orig) ((void (*)(id, SEL, BOOL, id))orig)(self, _cmd, repeat, context);
}

static BOOL MM3SelectionShouldBegin(id self, SEL _cmd,
                                    UIGestureRecognizer *gesture) {
    if (MMOn(@"swipeSelectionEnabled") &&
        [gesture isKindOfClass:[SSPanGestureRecognizer class]] &&
        gesture.state == UIGestureRecognizerStateChanged)
        return NO;
    IMP orig = MM3Orig(self, _cmd, (IMP)MM3SelectionShouldBegin);
    return orig ? ((BOOL (*)(id, SEL, UIGestureRecognizer *))orig)(
                      self, _cmd, gesture)
                : YES;
}

static void MM3InstallSwipe(void) {
    Class keyboard = MM3Cls("UIKeyboardImpl");
    if (keyboard) {
        SEL panSel = NSSelectorFromString(@"SS_KeyboardGestureDidPan:");
        NSString *addKey = MM3Key(keyboard, panSel);
        if (![mm3Installed containsObject:addKey]) {
            if (!mm3Installed) mm3Installed = [NSMutableSet set];
            if ([keyboard instancesRespondToSelector:panSel] ||
                MMAddMethod(keyboard, panSel, (IMP)MM3KeyboardGestureDidPan,
                            "v@:@"))
                [mm3Installed addObject:addKey];
        }
        MM3Swizzle(keyboard, @selector(initWithFrame:),
                   (IMP)MM3KeyboardInitFrame);
        MM3Swizzle(keyboard,
                   NSSelectorFromString(@"initWithFrame:forCustomInputView:"),
                   (IMP)MM3KeyboardInitFrameCustom);
        MM3Swizzle(keyboard, NSSelectorFromString(@"handleDelete"),
                   (IMP)MM3KeyboardHandleDelete);
        MM3Swizzle(keyboard,
                   NSSelectorFromString(@"handleDeleteAsRepeat:executionContext:"),
                   (IMP)MM3KeyboardHandleDeleteRepeat);
    }
    Class layout = MM3Cls("UIKeyboardLayoutStar");
    if (layout) {
        MM3Swizzle(layout, @selector(touchesBegan:withEvent:),
                   (IMP)MM3LayoutTouchesBegan);
        MM3Swizzle(layout, @selector(touchesMoved:withEvent:),
                   (IMP)MM3LayoutTouchesMoved);
        MM3Swizzle(layout, @selector(touchesCancelled:withEvent:),
                   (IMP)MM3LayoutTouchesEnded);
        MM3Swizzle(layout, @selector(touchesEnded:withEvent:),
                   (IMP)MM3LayoutTouchesEnded);
    }
    Class selection = MM3Cls("_UIKeyboardTextSelectionInteraction");
    if (selection)
        MM3Swizzle(selection,
                   NSSelectorFromString(@"gestureRecognizerShouldBegin:"),
                   (IMP)MM3SelectionShouldBegin);
}

#pragma mark - 总安装 / ctor 分流

void MMInstallMore3(void) {
    @autoreleasepool {
        MM3RefreshCaches();
        NSString *bundleID = MMBundleID() ?:
            [NSBundle mainBundle].bundleIdentifier ?: @"";
        NSString *processName = [NSProcessInfo processInfo].processName ?: @"";
        mm3IsSpringBoard = [bundleID isEqualToString:@"com.apple.springboard"];
        mm3IsRenderer =
            [bundleID containsString:@"chronod"] ||
            [bundleID containsString:@"WidgetRenderer"] ||
            [processName isEqualToString:@"chronod"] ||
            [processName containsString:@"WidgetRenderer"];
        BOOL isApp = [[NSBundle mainBundle].bundlePath hasSuffix:@".app"];

        if ([bundleID isEqualToString:@"com.apple.mobileslideshow"])
            MM3InstallSlideshow();
        if ([bundleID isEqualToString:@"com.apple.mobilenotes"])
            MM3InstallNotes();
        if (mm3IsSpringBoard) MM3InstallWidgetSpringBoard();
        if (mm3IsRenderer) MM3InstallWidgetRenderer();
        if (mm3IsSpringBoard || isApp) MM3InstallSwipe();
    }
}

static void MM3PrefsChanged(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object,
                            CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MMGateReload(); // 先清缓存再刷新,消 observer 顺序竞态
        MM3RefreshCaches();
        MMInstallMore3();
        NSString *bundleID = MMBundleID() ?:
            [NSBundle mainBundle].bundleIdentifier ?: @"";
        if ([bundleID isEqualToString:@"com.apple.mobileslideshow"]) {
            if (MMOn(@"slideshowProgressEnabled"))
                [[MM3SlideshowManager shared] requestRefresh];
            else
                [[MM3SlideshowManager shared] hideOnly];
        }
        if ([bundleID isEqualToString:@"com.apple.mobilenotes"])
            [[MM3NotesManager shared] refreshAll];
    });
}

__attribute__((constructor)) static void MM3Init(void) {
    // 合并后主 dylib 也注入 replayd:本模块在守护进程不装,只跑 RecordReplay
    if ([[NSProcessInfo processInfo].processName isEqualToString:@"replayd"]) return;
    @autoreleasepool {
        MMGateInit();
        // ctor 内不碰 UIKit/窗口扫描(相册进度条曾同步启动
        // displayLink+扫窗口):安装移主队列异步。
        dispatch_async(dispatch_get_main_queue(), ^{ MMInstallMore3(); });
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            MM3PrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // 单键 gate 发布也监听:注销后 SpringBoard 重发 gate 状态,
        // renderer 收到即重读,不等下一次 layout/渲染周期。
        CFStringRef gateNames[] = {
            CFSTR("com.systembox.gate.removeWidgetBGEnabled"),
            CFSTR("com.systembox.gate.removeWidgetBGMaterialEnabled"),
            CFSTR("com.systembox.gate.removeWidgetBGDarkEnabled")};
        for (int i = 0; i < 3; i++)
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                MM3PrefsChanged, gateNames[i], NULL,
                CFNotificationSuspensionBehaviorDeliverImmediately);
        // 私有类可能晚加载(AVFoundation/Notes/键盘/RBLayer):
        // 延迟重试安装,MMInstallMore3 幂等。
        NSString *bundleID = MMBundleID() ?:
            [NSBundle mainBundle].bundleIdentifier ?: @"";
        // mm3Is* 在 MMInstallMore3 才赋值,ctor 时恒 NO:按 bundle/进程名现判,
        // 否则 chronod/renderer 无延迟重试,私有类晚加载补装不到。
        NSString *procName = [NSProcessInfo processInfo].processName ?: @"";
        BOOL relevant = [bundleID isEqualToString:@"com.apple.springboard"] ||
            [bundleID containsString:@"chronod"] ||
            [bundleID containsString:@"WidgetRenderer"] ||
            [procName isEqualToString:@"chronod"] ||
            [procName containsString:@"WidgetRenderer"] ||
            [bundleID isEqualToString:@"com.apple.mobileslideshow"] ||
            [bundleID isEqualToString:@"com.apple.mobilenotes"] ||
            [[NSBundle mainBundle].bundlePath hasSuffix:@".app"];
        if (relevant) {
            for (NSNumber *delay in @[@0.5, @2.0, @5.0, @10.0]) {
                dispatch_after(
                    dispatch_time(DISPATCH_TIME_NOW,
                                  (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{ MMInstallMore3(); });
            }
        }
    }
}
