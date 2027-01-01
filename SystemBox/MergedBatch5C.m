// 系统军刀并入批次5C:CraneSwitch / GitFari / AnimationSpeed /
// CCRespring+MenuSleep。只导出 MMInstallBatch5C(幂等,无 ctor),
// 宿主须在启动与 com.systembox.prefschanged 回调里调用它,并把本文件
// 加入构建清单;SpringBoard 内本文件另自注册 prefschanged 观察者
// (动画系数/手势方向/CC 类晚加载靠它刷新),Safari 内不注册。
// 门控:MMOnDefaultOff 缺键=关,MMNumber 缺键=0,唯 craneAutoLaunch
// 按规格默认开故用 MMOn。数值键(direction/coefficient)只读偏好
// 快照,沙盒读不到文件/域时回落默认值(方向=下,系数=0.58)。
// 私有类一律 objc_getClass 动态查找,不硬链私有框架;标量/BOOL/
// CGRect/struct 签名写准,禁止误写 id。进程分流:Crane/动画/CC 只在
// SpringBoard,GitFari 只在 Safari,其它进程 install 直接返回。
// Filter 前提:SystemBox.plist 已含 com.apple.springboard 与
// com.apple.mobilesafari(已核),无需改 plist。
//
// 开关 key(待设置页接入,全部默认关,除注明外):
//   craneSwitchEnabled      Crane 容器滑动切换
//   craneSwipeDirection     数值 0=下滑 1=上滑(缺键=0)
//   craneAutoLaunchEnabled  切换后自动打开,默认开(MMOn)
//   gitFariEnabled          Safari GitHub 兼容 JS(iOS<17.4)
//   animationSpeedEnabled   动画速度系数
//   animationSpeedCoefficient 数值,缺键/<=0 时 0.58,钳制 0.1~1.0
//                           (与设置页滑杆范围统一)
//   ccRespringEnabled       控制中心注销磁贴(点按注销/长按菜单)
//   menuSleepEnabled        长按菜单置顶「休眠」项(依附上磁贴,
//                           单独开不开磁贴时无入口,照规格合并)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <compression.h>
#import <dlfcn.h>
#import <math.h>
#import <notify.h>
#import <spawn.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import "MergedMore.h"

void MMInstallBatch5C(void);

static NSString *const kB5CCrane = @"craneSwitchEnabled";
static NSString *const kB5CCraneDirection = @"craneSwipeDirection";
static NSString *const kB5CCraneAutoLaunch = @"craneAutoLaunchEnabled";
static NSString *const kB5CGitFari = @"gitFariEnabled";
static NSString *const kB5CAnim = @"animationSpeedEnabled";
static NSString *const kB5CAnimCoeff = @"animationSpeedCoefficient";
static NSString *const kB5CCCRespring = @"ccRespringEnabled";
static NSString *const kB5CMenuSleep = @"menuSleepEnabled";

#pragma mark - 通用工具

static BOOL B5CIsSB(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL B5CIsSafari(void) {
    return [MMBundleID() isEqualToString:@"com.apple.mobilesafari"];
}
// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char B5CReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL B5CReturnsObject(id obj, SEL sel) {
    return B5CReturnType(obj, sel) == '@';
}
static BOOL B5CReturnsBool(id obj, SEL sel) {
    char t = B5CReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id B5CMsgId(id obj, SEL sel) {
    if (!B5CReturnsObject(obj, sel)) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static id B5CMsgId1(id obj, SEL sel, id arg) {
    if (!B5CReturnsObject(obj, sel)) return nil;
    @try { return ((id (*)(id, SEL, id))objc_msgSend)(obj, sel, arg); }
    @catch (__unused NSException *e) { return nil; }
}
static BOOL B5CMsgBool(id obj, SEL sel) {
    if (!B5CReturnsBool(obj, sel)) return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return NO; }
}
static BOOL B5CMsgBool1(id obj, SEL sel, id arg) {
    if (!B5CReturnsBool(obj, sel)) return NO;
    @try { return ((BOOL (*)(id, SEL, id))objc_msgSend)(obj, sel, arg); }
    @catch (__unused NSException *e) { return NO; }
}
static NSString *B5CStr(id obj) {
    return ([obj isKindOfClass:[NSString class]] &&
            [(NSString *)obj length]) ? obj : nil;
}

// 顶层可 present 的 VC;顶层已是 UIAlertController 时返回 nil,
// 避免叠弹失败/警告(调用方直接放弃本次弹窗)。
static UIViewController *B5CPresenter(void) {
    UIWindow *fallback = nil, *key = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) key = window;
            else if (!fallback && !window.hidden) fallback = window;
        }
    }
    UIViewController *vc = (key ?: fallback).rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if ([vc isKindOfClass:[UIAlertController class]]) return nil;
    return vc;
}

// jbroot 候选路径(dladdr 推导,同 MergedBatch4):jbroot 前缀、
// /var/jb、原路径,取第一个存在的;都不存在返回 nil。
static NSString *B5CExistingPath(NSString *posixPath) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)MMInstallBatch5C, &info) && info.dli_fname) {
        NSString *imagePath = @(info.dli_fname);
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange rest = NSMakeRange(marker.location + 1,
                imagePath.length - marker.location - 1);
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                                               range:rest];
            if (slash.location != NSNotFound)
                [candidates addObject:
                    [[imagePath substringToIndex:slash.location]
                        stringByAppendingString:posixPath]];
        }
    }
    [candidates addObject:[@"/var/jb" stringByAppendingString:posixPath]];
    [candidates addObject:posixPath];
    for (NSString *path in candidates)
        if (access(path.UTF8String, F_OK) == 0) return path;
    return nil;
}
// spawn 工具(argv[0]=args[0]),不等待;工具不存在返回 NO。
static BOOL B5CSpawn(NSString *posixPath, NSArray<NSString *> *args) {
    NSString *path = B5CExistingPath(posixPath);
    if (!path || !args.count) return NO;
    char **argv = calloc(args.count + 1, sizeof(char *));
    if (!argv) return NO;
    for (NSUInteger i = 0; i < args.count; i++)
        argv[i] = (char *)args[i].UTF8String;
    pid_t pid = 0;
    int rc = posix_spawn(&pid, path.UTF8String, NULL, NULL, argv, NULL);
    free(argv);
    return rc == 0;
}

#pragma mark - 1. CraneSwitch(SpringBoard)
// SBIconView didMoveToWindow 给每个图标挂一个 UISwipeGestureRecognizer
// (方向按 craneSwipeDirection,防重靠 associated object;开关关时
// 直接把手势从图标上摘掉并清 associated object,不留 disabled
// 手势干扰原生滑动;重新开启时给已记录图标补挂)。
// shouldBegin 查:开关、方向与设置一致、非编辑态、CraneManager
// isApplicationSupportedByCrane:、bundleID 在
// identfiersOfApplicationsThatHaveNonDefaultContainers(原拼写)内、
// containerIdentifiersOfApplicationWithIdentifier: 非空。
// Crane/libcrane 未装时 CraneManager 取不到,手势永不 begin。
// 触发弹 UIAlertController 容器列表(当前容器 ✓ 前缀),点选
// setActiveContainerIdentifier:...usingBiometricsIfNeededWithSuccess
// Handler: 成功回调后 reloadApplicationWithIdentifier:,自动打开
// 开时模拟 iconTapped:(SBIconController 优先,兜底 SBSLaunch)。

@interface SBXBatch5CObserver : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)mm5c_craneSwipe:(UISwipeGestureRecognizer *)recognizer;
@end

static IMP b5cOrigIconDidMoveToWindow;
static char kB5CCraneGestureKey;
static NSHashTable<UIView *> *b5cIconViews; // 弱引用,方向/开关刷新用
static __weak UIAlertController *b5cCraneAlert;
static id b5cCraneManagerCache;
static id b5cNonDefaultCache;
static NSTimeInterval b5cNonDefaultCacheTime;

static UISwipeGestureRecognizerDirection B5CCraneDirection(void) {
    return MMNumber(kB5CCraneDirection) >= 0.5
        ? UISwipeGestureRecognizerDirectionUp
        : UISwipeGestureRecognizerDirectionDown;
}
static void B5CDetachCraneGesture(UIView *iconView) {
    UISwipeGestureRecognizer *g =
        objc_getAssociatedObject(iconView, &kB5CCraneGestureKey);
    if (!g) return;
    [iconView removeGestureRecognizer:g];
    objc_setAssociatedObject(iconView, &kB5CCraneGestureKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void B5CAttachCraneGesture(UIView *iconView) {
    UISwipeGestureRecognizer *existing =
        objc_getAssociatedObject(iconView, &kB5CCraneGestureKey);
    if (existing) { // 防重:只同步方向
        existing.direction = B5CCraneDirection();
        existing.enabled = YES;
        return;
    }
    UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc]
        initWithTarget:[SBXBatch5CObserver shared]
                action:@selector(mm5c_craneSwipe:)];
    swipe.direction = B5CCraneDirection();
    swipe.delegate = [SBXBatch5CObserver shared];
    swipe.cancelsTouchesInView = YES;
    [iconView addGestureRecognizer:swipe];
    objc_setAssociatedObject(iconView, &kB5CCraneGestureKey, swipe,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void B5CRefreshCraneGestures(void) {
    if (!b5cIconViews) return;
    BOOL on = MMOnDefaultOff(kB5CCrane);
    for (UIView *iconView in b5cIconViews.allObjects) {
        if (on) {
            if (iconView.window) B5CAttachCraneGesture(iconView);
        } else {
            B5CDetachCraneGesture(iconView); // 关:摘手势,不留 disabled
        }
    }
}
static id B5CCraneManager(void) {
    if (b5cCraneManagerCache) return b5cCraneManagerCache;
    Class cls = objc_getClass("CraneManager");
    if (!cls) { // libcrane 未被其它 tweak 加载时试 dlopen 候选路径
        NSString *lib = B5CExistingPath(@"/usr/lib/libcrane.dylib");
        if (lib) dlopen(lib.UTF8String, RTLD_LAZY);
        cls = objc_getClass("CraneManager");
    }
    if (!cls) return nil;
    id mgr = B5CMsgId(cls, NSSelectorFromString(@"sharedManager"));
    if (!mgr) mgr = B5CMsgId(cls, NSSelectorFromString(@"sharedInstance"));
    if (mgr) b5cCraneManagerCache = mgr;
    return mgr;
}
static NSString *B5CBundleIDForIconView(UIView *iconView) {
    id icon = B5CMsgId(iconView, NSSelectorFromString(@"icon"));
    NSString *bid = B5CStr(B5CMsgId(icon,
        NSSelectorFromString(@"applicationBundleID")));
    if (!bid) {
        id app = B5CMsgId(icon, NSSelectorFromString(@"application"));
        bid = B5CStr(B5CMsgId(app, @selector(bundleIdentifier)));
    }
    if (!bid) bid = B5CStr(B5CMsgId(iconView,
        NSSelectorFromString(@"applicationBundleID")));
    if (!bid) bid = B5CStr(B5CMsgId(icon,
        NSSelectorFromString(@"bundleIdentifier")));
    return bid;
}
static BOOL B5CIsEditing(UIView *iconView) {
    if (B5CMsgBool(iconView, NSSelectorFromString(@"isEditing")) ||
        B5CMsgBool(iconView, NSSelectorFromString(@"isInEditingMode")))
        return YES;
    Class cls = objc_getClass("SBIconController");
    id controller = B5CMsgId(cls, NSSelectorFromString(@"sharedInstance"));
    if (B5CMsgBool(controller, NSSelectorFromString(@"isEditing")))
        return YES;
    id manager = B5CMsgId(controller, NSSelectorFromString(@"iconManager"));
    return B5CMsgBool(manager, NSSelectorFromString(@"isEditing"));
}
// 合格才返回容器 ID 数组(去重保序),否则 nil。managerOut 可空。
static NSArray<NSString *> *B5CCraneContainers(NSString *bid,
                                               id *managerOut) {
    if (managerOut) *managerOut = nil;
    if (!bid.length) return nil;
    id mgr = B5CCraneManager();
    if (!mgr) return nil;
    SEL supportedSel = NSSelectorFromString(@"isApplicationSupportedByCrane:");
    if (![mgr respondsToSelector:supportedSel] ||
        !B5CMsgBool1(mgr, supportedSel, bid))
        return nil;
    SEL nonDefaultSel = NSSelectorFromString(
        @"identfiersOfApplicationsThatHaveNonDefaultContainers");
    if ([mgr respondsToSelector:nonDefaultSel]) {
        // 该列表查询可能读盘,3 秒缓存;切换成功后主动失效。
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (!b5cNonDefaultCache || now - b5cNonDefaultCacheTime > 3.0) {
            b5cNonDefaultCache = B5CMsgId(mgr, nonDefaultSel);
            b5cNonDefaultCacheTime = now;
        }
        id list = b5cNonDefaultCache;
        BOOL contains = NO;
        if ([list isKindOfClass:[NSArray class]] ||
            [list isKindOfClass:[NSSet class]] ||
            [list isKindOfClass:[NSOrderedSet class]])
            contains = [list containsObject:bid];
        else if ([list isKindOfClass:[NSDictionary class]])
            contains = [(NSDictionary *)list objectForKey:bid] != nil;
        else if (list) contains = NO; // 类型未知:不放行
        else contains = YES; // 返回 nil:不以此拦,靠容器列表判定
        if (!contains) return nil;
    }
    id raw = B5CMsgId1(mgr,
        NSSelectorFromString(@"containerIdentifiersOfApplicationWithIdentifier:"),
        bid);
    if (![raw isKindOfClass:[NSArray class]] &&
        ![raw isKindOfClass:[NSSet class]] &&
        ![raw isKindOfClass:[NSOrderedSet class]])
        return nil;
    NSMutableArray<NSString *> *containers = [NSMutableArray array];
    for (id item in raw) {
        NSString *cid = B5CStr(item);
        if (cid && ![containers containsObject:cid])
            [containers addObject:cid];
    }
    if (!containers.count) return nil;
    if (managerOut) *managerOut = mgr;
    return containers;
}
static BOOL B5CCraneShouldBegin(UIGestureRecognizer *recognizer) {
    if (!MMOnDefaultOff(kB5CCrane)) return NO;
    UIView *iconView = recognizer.view;
    if (!iconView || !iconView.window) return NO;
    if ([recognizer isKindOfClass:[UISwipeGestureRecognizer class]]) {
        UISwipeGestureRecognizer *swipe =
            (UISwipeGestureRecognizer *)recognizer;
        UISwipeGestureRecognizerDirection want = B5CCraneDirection();
        if (swipe.direction != want) { // 设置已改:同步,本次不触发
            swipe.direction = want;
            return NO;
        }
    }
    if (B5CIsEditing(iconView)) return NO;
    return B5CCraneContainers(B5CBundleIDForIconView(iconView),
                              NULL) != nil;
}
static void B5CCraneLaunch(NSString *bid, UIView *iconView) {
    // 模拟 iconTapped::SBIconController 的 iconTapped:(iconView)
    // 是桌面点按入口;取不到再试 iconView 自身 iconTapped:nil,
    // 最后兜底 SBSLaunchApplicationWithIdentifier(原包亦引用)。
    Class cls = objc_getClass("SBIconController");
    id controller = B5CMsgId(cls, NSSelectorFromString(@"sharedInstance"));
    SEL tapSel = NSSelectorFromString(@"iconTapped:");
    if (iconView && controller &&
        [controller respondsToSelector:tapSel]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(controller, tapSel,
                                                  iconView);
            return;
        } @catch (__unused NSException *e) {}
    }
    if (iconView && [iconView respondsToSelector:tapSel]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(iconView, tapSel, nil);
            return;
        } @catch (__unused NSException *e) {}
    }
    void *handle = dlopen("/System/Library/PrivateFrameworks/"
        "SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (!handle) handle = RTLD_DEFAULT;
    typedef int (*SBSLaunchFn)(CFStringRef, BOOL);
    SBSLaunchFn launch = (SBSLaunchFn)dlsym(handle,
        "SBSLaunchApplicationWithIdentifier");
    if (launch && bid.length) launch((__bridge CFStringRef)bid, NO);
}
static void B5CCraneAfterSwitch(id mgr, NSString *bid, UIView *iconView) {
    b5cNonDefaultCache = nil;
    SEL reloadSel = NSSelectorFromString(@"reloadApplicationWithIdentifier:");
    if (mgr && [mgr respondsToSelector:reloadSel]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(mgr, reloadSel, bid);
        } @catch (__unused NSException *e) {}
    }
    if (!MMOn(kB5CCraneAutoLaunch)) return; // 默认开
    __weak UIView *weakIcon = iconView;
    NSString *bidCopy = [bid copy];
    // reload 后稍等容器进程退出再拉起,避免旧容器被重新打开。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                     (int64_t)(0.38 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        B5CCraneLaunch(bidCopy, weakIcon);
    });
}
static void B5CCraneSwitch(id mgr, NSString *bid, NSString *containerID,
                           UIView *iconView) {
    __weak UIView *weakIcon = iconView;
    SEL bioSel = NSSelectorFromString(
        @"setActiveContainerIdentifier:forApplicationWithIdentifier:"
         "usingBiometricsIfNeededWithSuccessHandler:");
    if ([mgr respondsToSelector:bioSel]) {
        // 回调签名未知(BOOL 或无参):无参 block 两种调用都安全,
        // 且只在成功时被调用才继续 reload/打开。
        void (^handler)(void) = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                B5CCraneAfterSwitch(mgr, bid, weakIcon);
            });
        };
        @try {
            ((void (*)(id, SEL, id, id, id))objc_msgSend)(
                mgr, bioSel, containerID, bid, handler);
        } @catch (__unused NSException *e) {}
        return;
    }
    SEL plainSel = NSSelectorFromString(
        @"setActiveContainerIdentifier:forApplicationWithIdentifier:");
    if ([mgr respondsToSelector:plainSel]) {
        @try {
            ((void (*)(id, SEL, id, id))objc_msgSend)(
                mgr, plainSel, containerID, bid);
            B5CCraneAfterSwitch(mgr, bid, iconView);
        } @catch (__unused NSException *e) {}
    }
}
static void B5CCranePresentPicker(UIView *iconView) {
    if (!MMOnDefaultOff(kB5CCrane) || B5CIsEditing(iconView)) return;
    if (b5cCraneAlert) return;
    NSString *bid = B5CBundleIDForIconView(iconView);
    id mgr = nil;
    NSArray<NSString *> *containers = B5CCraneContainers(bid, &mgr);
    if (!containers || !mgr) return;
    UIViewController *presenter = B5CPresenter();
    if (!presenter) return;
    NSString *appName = B5CStr(B5CMsgId1(mgr,
        NSSelectorFromString(@"displayNameForApplicationWithIdentifier:"),
        bid)) ?: bid;
    NSString *active = B5CStr(B5CMsgId1(mgr,
        NSSelectorFromString(@"activeContainerIdentifierForApplicationWithIdentifier:"),
        bid));
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:appName message:nil
        preferredStyle:UIAlertControllerStyleActionSheet];
    SEL nameSel = NSSelectorFromString(
        @"displayNameForContainerWithIdentifier:"
         "ofApplicationWithIdentifier:shouldUseShortVersion:");
    __weak UIView *weakIcon = iconView;
    for (NSString *containerID in containers) {
        NSString *name = nil;
        if ([mgr respondsToSelector:nameSel]) {
            @try {
                name = B5CStr(((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(
                    mgr, nameSel, containerID, bid, YES));
                if (!name)
                    name = B5CStr(((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(
                        mgr, nameSel, containerID, bid, NO));
            } @catch (__unused NSException *e) { name = nil; }
        }
        name = name ?: containerID;
        BOOL isActive = [containerID isEqualToString:active];
        NSString *title = isActive
            ? [@"✓ " stringByAppendingString:name] : name;
        UIAlertAction *action = [UIAlertAction
            actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *a) {
                B5CCraneSwitch(mgr, bid, containerID, weakIcon);
            }];
        if (isActive) { // 私有 checked 尽力而为,✓ 前缀兜底
            @try { [action setValue:[NSNumber numberWithBool:YES] forKey:@"checked"]; }
            @catch (__unused NSException *e) {}
        }
        [alert addAction:action];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    if (alert.popoverPresentationController && iconView) {
        alert.popoverPresentationController.sourceView = iconView;
        alert.popoverPresentationController.sourceRect = iconView.bounds;
    }
    b5cCraneAlert = alert;
    [presenter presentViewController:alert animated:YES completion:nil];
}
static void B5CIconDidMoveToWindow(UIView *self, SEL _cmd) {
    if (b5cOrigIconDidMoveToWindow)
        ((void (*)(id, SEL))b5cOrigIconDidMoveToWindow)(self, _cmd);
    if (!self.window) return;
    if (!b5cIconViews)
        b5cIconViews = [NSHashTable weakObjectsHashTable];
    [b5cIconViews addObject:self];
    if (MMOnDefaultOff(kB5CCrane))
        B5CAttachCraneGesture(self);
    else
        B5CDetachCraneGesture(self); // 关:不挂/摘掉已有手势
}
static void B5CInstallCrane(void) {
    Class cls = objc_getClass("SBIconView");
    if (!cls) return; // 晚加载靠 install 重试/prefschanged 补装
    MMSwizzle(cls, @selector(didMoveToWindow),
              (IMP)B5CIconDidMoveToWindow, &b5cOrigIconDidMoveToWindow);
    B5CRefreshCraneGestures();
}

@implementation SBXBatch5CObserver
+ (instancetype)shared {
    static SBXBatch5CObserver *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[SBXBatch5CObserver alloc] init]; });
    return shared;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    return B5CCraneShouldBegin(recognizer);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)other {
    return NO;
}
- (void)mm5c_craneSwipe:(UISwipeGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateRecognized) return;
    B5CCranePresentPicker(recognizer.view);
}
@end

#pragma mark - 2. GitFari(仅 Safari,iOS<17.4)
// WKWebView initWithFrame:configuration: 在 orig 前把内嵌 JS 以
// WKUserScript(documentStart,mainFrameOnly)加到 configuration 的
// userContentController;开关关时把此前已注入同一 configuration 的
// 本脚本摘掉(复用 configuration 新建 webview 不再带脚本;已加载
// 页面内的 JS 须刷新才消失)。JS 为原包 HelloGitFari 1.1.6
// dylib 内嵌脚本原文(110699 字节,sha256 8ca9541f…a046bc1),
// zlib 压缩后 base64 内嵌,首次注入时解压缓存。WebKit 类动态查找,
// 不硬链。已注入的 configuration 靠查 userScripts 源串防重
// (Safari 复用 configuration / removeAllUserScripts 后都能自洽)。

static const char *kB5CGitFariJSB64 =
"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";
static const NSUInteger kB5CGitFariJSLength = 110699;

static NSString *B5CGitFariJS(void) {
    static NSString *js;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *b64 = [NSString stringWithUTF8String:kB5CGitFariJSB64];
        NSData *zipped = [[NSData alloc]
            initWithBase64EncodedString:b64
            options:NSDataBase64DecodingIgnoreUnknownCharacters];
        NSData *raw = nil;
        // 首选 NSData zlib 解压(算法枚举 Zlib=3,iOS 13+)。
        SEL decompressSel =
            NSSelectorFromString(@"decompressedDataUsingAlgorithm:error:");
        if (zipped && [zipped respondsToSelector:decompressSel]) {
            @try {
                raw = ((id (*)(id, SEL, NSInteger, NSError **))objc_msgSend)(
                    zipped, decompressSel, 3, NULL);
            } @catch (__unused NSException *e) { raw = nil; }
        }
        if (raw.length != kB5CGitFariJSLength) {
            // 兜底:Compression 框架 raw deflate(剥 zlib 头 2 字节
            // 与 Adler32 尾 4 字节),再试整包直解。
            raw = nil;
            if (zipped.length > 6) {
                NSMutableData *buf =
                    [NSMutableData dataWithLength:kB5CGitFariJSLength];
                const uint8_t *src = zipped.bytes;
                size_t out = compression_decode_buffer(
                    buf.mutableBytes, buf.length, src + 2,
                    zipped.length - 6, NULL, COMPRESSION_ZLIB);
                if (out != kB5CGitFariJSLength)
                    out = compression_decode_buffer(
                        buf.mutableBytes, buf.length, src,
                        zipped.length, NULL, COMPRESSION_ZLIB);
                if (out == kB5CGitFariJSLength) raw = buf;
            }
        }
        if (raw.length == kB5CGitFariJSLength) {
            NSString *decoded = [[NSString alloc] initWithData:raw
                encoding:NSUTF8StringEncoding];
            if ([decoded containsString:@"github.com"]) js = decoded;
        }
    });
    return js;
}
static IMP b5cOrigWKInit;
static void B5CGitFariInject(id configuration) {
    id controller = B5CMsgId(configuration,
        NSSelectorFromString(@"userContentController"));
    if (!controller) return;
    NSString *js = B5CGitFariJS();
    if (!js.length) return;
    id scripts = B5CMsgId(controller,
        NSSelectorFromString(@"userScripts"));
    if ([scripts isKindOfClass:[NSArray class]]) {
        for (id script in scripts) {
            NSString *source = B5CStr(B5CMsgId(script,
                NSSelectorFromString(@"source")));
            if ([source isEqualToString:js]) return; // 已注入防重
        }
    }
    Class scriptCls = objc_getClass("WKUserScript");
    SEL addSel = NSSelectorFromString(@"addUserScript:");
    if (!scriptCls || ![controller respondsToSelector:addSel]) return;
    id script = nil;
    @try {
        script = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(
            [scriptCls alloc],
            NSSelectorFromString(@"initWithSource:injectionTime:forMainFrameOnly:"),
            js, 0 /* WKUserScriptInjectionTimeAtDocumentStart */, YES);
    } @catch (__unused NSException *e) { script = nil; }
    if (!script) return;
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, addSel, script);
    } @catch (__unused NSException *e) {}
}
// 关时摘除已注入脚本:先试私有单删(removeUserScript:/
// _removeUserScript:),没有则 removeAllUserScripts 后把非本脚本
// 按原序加回,不误删 Safari/其它注入的脚本。
static void B5CGitFariRemoveInjected(id configuration) {
    id controller = B5CMsgId(configuration,
        NSSelectorFromString(@"userContentController"));
    if (!controller) return;
    NSString *js = B5CGitFariJS();
    if (!js.length) return;
    id scripts = B5CMsgId(controller,
        NSSelectorFromString(@"userScripts"));
    if (![scripts isKindOfClass:[NSArray class]]) return;
    NSMutableArray *mine = [NSMutableArray array];
    NSMutableArray *others = [NSMutableArray array];
    for (id script in scripts) {
        NSString *source = B5CStr(B5CMsgId(script,
            NSSelectorFromString(@"source")));
        if ([source isEqualToString:js]) [mine addObject:script];
        else [others addObject:script];
    }
    if (!mine.count) return;
    for (NSString *name in @[@"removeUserScript:",
                             @"_removeUserScript:"]) {
        SEL sel = NSSelectorFromString(name);
        if (![controller respondsToSelector:sel]) continue;
        @try {
            for (id script in mine)
                ((void (*)(id, SEL, id))objc_msgSend)(controller, sel,
                                                      script);
            return;
        } @catch (__unused NSException *e) {}
    }
    SEL removeAllSel = NSSelectorFromString(@"removeAllUserScripts");
    SEL addSel = NSSelectorFromString(@"addUserScript:");
    if (![controller respondsToSelector:removeAllSel] ||
        ![controller respondsToSelector:addSel])
        return;
    @try {
        ((void (*)(id, SEL))objc_msgSend)(controller, removeAllSel);
        for (id script in others)
            ((void (*)(id, SEL, id))objc_msgSend)(controller, addSel,
                                                  script);
    } @catch (__unused NSException *e) {}
}
static id B5CWKInit(id self, SEL _cmd, CGRect frame, id configuration) {
    if (configuration) {
        if (MMOnDefaultOff(kB5CGitFari))
            B5CGitFariInject(configuration); // orig 前注入
        else
            B5CGitFariRemoveInjected(configuration); // 关:摘已注入
    }
    if (b5cOrigWKInit)
        return ((id (*)(id, SEL, CGRect, id))b5cOrigWKInit)(
            self, _cmd, frame, configuration);
    return self;
}
static BOOL B5CIOSBelow174(void) {
    NSOperatingSystemVersion v =
        [NSProcessInfo processInfo].operatingSystemVersion;
    return v.majorVersion < 17 ||
           (v.majorVersion == 17 && v.minorVersion < 4);
}
static void B5CInstallGitFari(void) {
    if (!B5CIOSBelow174()) return;
    Class cls = objc_getClass("WKWebView");
    if (!cls) return; // WebKit 晚加载靠 install 重试补装
    MMSwizzle(cls, NSSelectorFromString(@"initWithFrame:configuration:"),
              (IMP)B5CWKInit, &b5cOrigWKInit);
}

#pragma mark - 3. AnimationSpeed(SpringBoard)
// 开=animationSpeedCoefficient(缺键 0.58,钳制 0.1~1.0 与设置页
// 滑杆统一),写 com.apple.UIKit 的 UIAnimationDragCoefficient。
// 从未开启不写:本进程没观察到开、且 com.systembox 里没有
// animationSpeedEnabled 显式键(设置页拨动过才会落键)时,关状态
// 直接返回,不读不写不 kill,不动别人设的系数。关(曾开启)删键
// 不写 1.0:CFPreferences 两层 SetValue NULL + Managed plist 摘键,
// 不留残留键。写入分层尝试:CFPreferencesSetValue(domain
// com.apple.UIKit,user mobile,anyHost)+CFPreferencesSetAppValue,
// 同步后直写 Managed Preferences plist
// (/var/Managed Preferences/mobile/com.apple.UIKit.plist,合并原键),
// 最后 killall -9 cfprefsd(候选路径)迫使其重读。只在目标值与
// 当前读回值不同、且与本进程上次已写值不同时才写,避免
// prefschanged 反复 kill cfprefsd。系数对已运行进程多半不即时
// 生效,新启动 App/注销后生效。CFPreferences 读回可能被 managed
// 域遮蔽,故另记上次写值。

static double b5cAnimLastWritten = 0;
static BOOL b5cAnimHasWritten = NO;
static BOOL b5cAnimEverEnabled = NO; // 本进程观察到开过

static BOOL B5CAnimReadCurrent(double *out) {
    CFStringRef key = CFSTR("UIAnimationDragCoefficient");
    CFStringRef domain = CFSTR("com.apple.UIKit");
    CFPropertyListRef value = CFPreferencesCopyValue(
        key, domain, CFSTR("mobile"), kCFPreferencesAnyHost);
    if (!value)
        value = CFPreferencesCopyAppValue(key, domain);
    if (!value) return NO;
    BOOL ok = NO;
    if (CFGetTypeID(value) == CFNumberGetTypeID()) {
        double v = 0;
        if (CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &v)) {
            if (out) *out = v;
            ok = YES;
        }
    } else if (CFGetTypeID(value) == CFStringGetTypeID()) {
        if (out) *out = [(__bridge NSString *)value doubleValue];
        ok = YES;
    }
    CFRelease(value);
    return ok;
}
static void B5CAnimWriteManagedPlist(double desired) {
    NSString *dir = @"/var/Managed Preferences/mobile";
    NSString *path = [dir stringByAppendingPathComponent:
                      @"com.apple.UIKit.plist"];
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    NSData *existing = [NSData dataWithContentsOfFile:path];
    if (existing) {
        id parsed = [NSPropertyListSerialization
            propertyListWithData:existing options:0 format:NULL error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]])
            [dict addEntriesFromDictionary:parsed];
    }
    dict[@"UIAnimationDragCoefficient"] = @(desired);
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
        withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *data = [NSPropertyListSerialization
        dataWithPropertyList:dict
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (data) [data writeToFile:path atomically:YES];
}
static NSString *B5CAnimManagedPlistPath(void) {
    return @"/var/Managed Preferences/mobile/com.apple.UIKit.plist";
}
static BOOL B5CAnimManagedPlistHasKey(void) {
    NSData *existing =
        [NSData dataWithContentsOfFile:B5CAnimManagedPlistPath()];
    if (!existing) return NO;
    id parsed = [NSPropertyListSerialization
        propertyListWithData:existing options:0 format:NULL error:nil];
    return [parsed isKindOfClass:[NSDictionary class]] &&
           parsed[@"UIAnimationDragCoefficient"] != nil;
}
// 关时删键:Managed plist 摘键(摘空删文件),无键不写文件。
// 返回是否真的改了文件。
static BOOL B5CAnimDeleteManagedPlistKey(void) {
    NSString *path = B5CAnimManagedPlistPath();
    NSData *existing = [NSData dataWithContentsOfFile:path];
    if (!existing) return NO;
    id parsed = [NSPropertyListSerialization
        propertyListWithData:existing options:0 format:NULL error:nil];
    if (![parsed isKindOfClass:[NSDictionary class]] ||
        !parsed[@"UIAnimationDragCoefficient"])
        return NO;
    NSMutableDictionary *dict = [parsed mutableCopy];
    [dict removeObjectForKey:@"UIAnimationDragCoefficient"];
    if (!dict.count) {
        [[NSFileManager defaultManager] removeItemAtPath:path
                                                   error:nil];
        return YES;
    }
    NSData *data = [NSPropertyListSerialization
        dataWithPropertyList:dict
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    return data && [data writeToFile:path atomically:YES];
}
// 设置页拨动过开关才会在 com.systembox 落显式键(开 true/关
// false);缺键=从未开启。跨注销靠它判断,不靠本进程记忆。
static BOOL B5CAnimSwitchKeyExists(void) {
    CFStringRef key = (__bridge CFStringRef)kB5CAnim;
    CFPropertyListRef value = CFPreferencesCopyValue(
        key, CFSTR("com.systembox"), CFSTR("mobile"),
        kCFPreferencesAnyHost);
    if (!value)
        value = CFPreferencesCopyAppValue(key, CFSTR("com.systembox"));
    if (value) CFRelease(value);
    return value != NULL;
}
static void B5CApplyAnimationSpeed(void) {
    if (!B5CIsSB()) return;
    BOOL on = MMOnDefaultOff(kB5CAnim);
    CFStringRef key = CFSTR("UIAnimationDragCoefficient");
    CFStringRef domain = CFSTR("com.apple.UIKit");
    if (!on) {
        // 从未开启不写:不删别人设的系数,不 kill cfprefsd。
        if (!b5cAnimEverEnabled && !B5CAnimSwitchKeyExists()) return;
        double current = 0;
        BOOL exists = B5CAnimReadCurrent(&current);
        if (!exists && !b5cAnimHasWritten &&
            !B5CAnimManagedPlistHasKey()) {
            b5cAnimEverEnabled = NO; // 已删净,后续关状态不再干预
            return;
        }
        // 关删键,不写 1.0。
        CFPreferencesSetValue(key, NULL, domain, CFSTR("mobile"),
                              kCFPreferencesAnyHost);
        CFPreferencesSynchronize(domain, CFSTR("mobile"),
                                 kCFPreferencesAnyHost);
        CFPreferencesSetAppValue(key, NULL, domain);
        CFPreferencesAppSynchronize(domain);
        B5CAnimDeleteManagedPlistKey();
        b5cAnimHasWritten = NO;
        b5cAnimLastWritten = 0;
        B5CSpawn(@"/usr/bin/killall",
                 @[@"killall", @"-9", @"cfprefsd"]);
        // 删后仍读得到键则保留 EverEnabled,下次 prefschanged 重试;
        // 删净则清掉,之后外部再设系数不再被本功能删。
        double verify = 0;
        if (!B5CAnimReadCurrent(&verify) &&
            !B5CAnimManagedPlistHasKey())
            b5cAnimEverEnabled = NO;
        return;
    }
    b5cAnimEverEnabled = YES;
    double coeff = MMNumber(kB5CAnimCoeff);
    if (coeff <= 0) coeff = 0.58;
    coeff = fmin(fmax(coeff, 0.1), 1.0); // 与设置页滑杆 0.1~1.0 统一
    double current = 0;
    BOOL exists = B5CAnimReadCurrent(&current);
    if (exists && fabs(current - coeff) < 1e-6) {
        b5cAnimLastWritten = coeff;
        b5cAnimHasWritten = YES;
        return; // 值未变不写
    }
    if (b5cAnimHasWritten && fabs(b5cAnimLastWritten - coeff) < 1e-6)
        return; // 已写过此值,读回不一致也不重复写/kill
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberDoubleType,
                                        &coeff);
    if (number) {
        CFPreferencesSetValue(key, number, domain, CFSTR("mobile"),
                              kCFPreferencesAnyHost);
        CFPreferencesSynchronize(domain, CFSTR("mobile"),
                                 kCFPreferencesAnyHost);
        CFPreferencesSetAppValue(key, number, domain);
        CFPreferencesAppSynchronize(domain);
        CFRelease(number);
    }
    B5CAnimWriteManagedPlist(coeff);
    b5cAnimLastWritten = coeff;
    b5cAnimHasWritten = YES;
    B5CSpawn(@"/usr/bin/killall", @[@"killall", @"-9", @"cfprefsd"]);
}

#pragma mark - 4. CCRespring + MenuSleep(SpringBoard)
// 动态创建 CCUIToggleModule 子类 SBXCCRespringModule
// (objc_allocateClassPair):iconGlyph=arrow.clockwise,isSelected
// 恒 NO,setSelected:YES(点按)直接注销,长按 contentViewController
// 的 view 弹菜单:休眠(menuSleepEnabled 开时置顶,不确认、只 post
// lilliana.reverie.external)/注销/重启/关机/安全模式/软重启/
// 用户空间,其余每项先确认弹窗(TIPS + 确定要%@吗？)再执行。
// 注册:正规路径靠 CCSupport 加载 bundle 磁贴,本文件无 bundle,
// 改为 SpringBoard 内注入——hook CCUIModuleCollection 的
// moduleIdentifiers(末尾追加本 ID)/metadataForModuleIdentifier:/
// moduleMetadataByIdentifier/disabledModuleIdentifiers/
// containsModuleIdentifier:,与 CCUIModuleInstanceManager 的
// moduleInstanceForIdentifier:(返回本模块单例)。尽力而为:
// 设置里控制中心列表不会出现此磁贴、位置固定末尾、尺寸靠伪造
// metadata 的 moduleSize 1x1;若系统版本校验 bundle/metadata
// 更严导致不显示,仍需补 CCSupport bundle 磁贴(注释即结论)。
// 开关关时各 hook 全走 orig,磁贴下次重建控制中心时消失;
// 已创建实例 setSelected/长按亦判开关,不动作。

static NSString *const kB5CCCModuleID = @"com.systembox.ccrespring";

typedef NS_ENUM(NSInteger, B5CPowerAction) {
    B5CPowerRespring, B5CPowerSleep, B5CPowerReboot, B5CPowerShutdown,
    B5CPowerSafeMode, B5CPowerSoftRestart, B5CPowerUserspace,
};
static NSString *B5CPowerTitle(B5CPowerAction action) {
    switch (action) {
        case B5CPowerRespring: return @"注销";
        case B5CPowerSleep: return @"休眠";
        case B5CPowerReboot: return @"重启";
        case B5CPowerShutdown: return @"关机";
        case B5CPowerSafeMode: return @"安全模式";
        case B5CPowerSoftRestart: return @"软重启";
        case B5CPowerUserspace: return @"用户空间";
    }
    return @"";
}
static NSString *B5CPowerMessage(B5CPowerAction action) {
    return [NSString stringWithFormat:@"确定要%@吗？",
                     B5CPowerTitle(action)];
}
static void B5CPerformPowerAction(B5CPowerAction action) {
    if (!MMOnDefaultOff(kB5CCCRespring)) return;
    switch (action) {
        case B5CPowerRespring:
            B5CSpawn(@"/usr/bin/killall", @[@"killall", @"SpringBoard"]);
            break;
        case B5CPowerSleep:
            // 只 post 通知,由 Reverie 侧处理休眠;不额外锁屏。
            if (!MMOnDefaultOff(kB5CMenuSleep)) return;
            notify_post("lilliana.reverie.external");
            break;
        case B5CPowerReboot:
        case B5CPowerShutdown: {
            BOOL reboot = action == B5CPowerReboot;
            Class cls = objc_getClass("FBSystemService");
            if (!cls) {
                dlopen("/System/Library/PrivateFrameworks/"
                       "FrontBoardServices.framework/FrontBoardServices",
                       RTLD_LAZY);
                cls = objc_getClass("FBSystemService");
            }
            id service = B5CMsgId(cls,
                NSSelectorFromString(@"sharedInstance"));
            if (!service) service = B5CMsgId(cls,
                NSSelectorFromString(@"sharedService"));
            SEL sel = NSSelectorFromString(@"shutdownAndReboot:");
            if (service && [service respondsToSelector:sel]) {
                @try {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(
                        service, sel, reboot);
                    break;
                } @catch (__unused NSException *e) {}
            }
            // 兜底:FBSSystemService reboot/shutdown(同 MergedBatch4)
            Class fbsCls = objc_getClass("FBSSystemService");
            id fbs = B5CMsgId(fbsCls, NSSelectorFromString(@"sharedService"));
            SEL fbsSel = reboot ? NSSelectorFromString(@"reboot")
                                : NSSelectorFromString(@"shutdown");
            if (fbs && [fbs respondsToSelector:fbsSel]) {
                @try {
                    ((void (*)(id, SEL))objc_msgSend)(fbs, fbsSel);
                    break;
                } @catch (__unused NSException *e) {}
            }
            if (reboot) B5CSpawn(@"/sbin/reboot", @[@"reboot"]);
            break;
        }
        case B5CPowerSafeMode:
            B5CSpawn(@"/usr/bin/killall",
                     @[@"killall", @"-SEGV", @"SpringBoard"]);
            break;
        case B5CPowerSoftRestart:
            B5CSpawn(@"/usr/bin/ldrestart", @[@"ldrestart"]);
            break;
        case B5CPowerUserspace:
            if (!B5CSpawn(@"/usr/bin/launchctl",
                          @[@"launchctl", @"reboot", @"userspace"]))
                B5CSpawn(@"/bin/launchctl",
                         @[@"launchctl", @"reboot", @"userspace"]);
            break;
    }
}
static void B5CPresentPowerConfirm(B5CPowerAction action,
                                   UIViewController *presenter) {
    if (!presenter) presenter = B5CPresenter();
    if (!presenter) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"TIPS"
        message:B5CPowerMessage(action)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定"
        style:UIAlertActionStyleDestructive
        handler:^(__unused UIAlertAction *a) {
            B5CPerformPowerAction(action);
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}
static void B5CPresentPowerMenu(UIViewController *presenter,
                                UIView *sourceView) {
    if (!MMOnDefaultOff(kB5CCCRespring)) return;
    if (!presenter) presenter = B5CPresenter();
    if (!presenter) return;
    NSMutableArray<NSNumber *> *actions = [NSMutableArray array];
    if (MMOnDefaultOff(kB5CMenuSleep))
        [actions addObject:@(B5CPowerSleep)]; // 休眠置顶
    [actions addObjectsFromArray:@[@(B5CPowerRespring), @(B5CPowerReboot),
        @(B5CPowerShutdown), @(B5CPowerSafeMode),
        @(B5CPowerSoftRestart), @(B5CPowerUserspace)]];
    UIAlertController *menu = [UIAlertController
        alertControllerWithTitle:@"注销" message:nil
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak UIViewController *weakPresenter = presenter;
    for (NSNumber *number in actions) {
        B5CPowerAction action = (B5CPowerAction)number.integerValue;
        [menu addAction:[UIAlertAction
            actionWithTitle:B5CPowerTitle(action)
            style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *a) {
                if (action == B5CPowerSleep) {
                    B5CPerformPowerAction(action); // 休眠不确认
                    return;
                }
                // 菜单消失动画后再弹确认,避免叠弹失败。
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.3 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    B5CPresentPowerConfirm(action, weakPresenter);
                });
            }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    if (menu.popoverPresentationController && sourceView) {
        menu.popoverPresentationController.sourceView = sourceView;
        menu.popoverPresentationController.sourceRect = sourceView.bounds;
    }
    [presenter presentViewController:menu animated:YES completion:nil];
}

#pragma mark CC 动态模块类

static Class b5cCCModuleClass;
static id b5cCCModuleInstance;
static id b5cCCMetadata;
static char kB5CLongPressAttachedKey;

static UIImage *B5CCCIconGlyph(id self, SEL _cmd) {
    return [UIImage systemImageNamed:@"arrow.clockwise"];
}
static BOOL B5CCCIsSelected(id self, SEL _cmd) { return NO; }
static BOOL B5CCCShouldExpand(id self, SEL _cmd) { return NO; }
static void B5CCCSetSelected(id self, SEL _cmd, BOOL selected) {
    // 点按注销:仅响应选中方向,防系统同步状态时误注销。
    if (!selected) return;
    B5CPerformPowerAction(B5CPowerRespring);
}
static void B5CCCLongPress(id self, SEL _cmd,
                           UILongPressGestureRecognizer *recognizer) {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    UIViewController *presenter = nil;
    UIResponder *responder = recognizer.view;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            presenter = (UIViewController *)responder;
            break;
        }
        responder = responder.nextResponder;
    }
    if ([presenter isKindOfClass:[UIAlertController class]])
        presenter = nil;
    B5CPresentPowerMenu(presenter, recognizer.view);
}
static BOOL B5CCCSimultaneous(id self, SEL _cmd,
                              UIGestureRecognizer *recognizer,
                              UIGestureRecognizer *other) {
    return YES;
}
static id B5CCCContentViewController(id self, SEL _cmd) {
    struct objc_super superInfo = {self, class_getSuperclass([self class])};
    id vc = nil;
    @try {
        vc = ((id (*)(struct objc_super *, SEL))objc_msgSendSuper)(
            &superInfo, _cmd);
    } @catch (__unused NSException *e) { vc = nil; }
    if ([vc isKindOfClass:[UIViewController class]] &&
        !objc_getAssociatedObject(vc, &kB5CLongPressAttachedKey)) {
        UIView *view = [(UIViewController *)vc view];
        if (view) {
            UILongPressGestureRecognizer *longPress =
                [[UILongPressGestureRecognizer alloc]
                    initWithTarget:self
                            action:NSSelectorFromString(@"mm5c_longPress:")];
            longPress.minimumPressDuration = 0.45;
            longPress.delegate = (id<UIGestureRecognizerDelegate>)self;
            [view addGestureRecognizer:longPress];
            objc_setAssociatedObject(vc, &kB5CLongPressAttachedKey, [NSNumber numberWithBool:YES],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    return vc;
}
static Class B5CEnsureCCModuleClass(void) {
    if (b5cCCModuleClass) return b5cCCModuleClass;
    Class existing = objc_getClass("SBXCCRespringModule");
    if (existing) { b5cCCModuleClass = existing; return existing; }
    Class superCls = objc_getClass("CCUIToggleModule");
    if (!superCls) {
        dlopen("/System/Library/PrivateFrameworks/"
               "ControlCenterUIKit.framework/ControlCenterUIKit",
               RTLD_LAZY);
        superCls = objc_getClass("CCUIToggleModule");
    }
    if (!superCls) return nil; // 晚加载靠 install 重试
    Class cls = objc_allocateClassPair(superCls, "SBXCCRespringModule", 0);
    if (!cls) return objc_getClass("SBXCCRespringModule");
    class_addMethod(cls, NSSelectorFromString(@"iconGlyph"),
                    (IMP)B5CCCIconGlyph, "@@:");
    class_addMethod(cls, NSSelectorFromString(@"isSelected"),
                    (IMP)B5CCCIsSelected, "B@:");
    class_addMethod(cls, NSSelectorFromString(@"setSelected:"),
                    (IMP)B5CCCSetSelected, "v@:B");
    class_addMethod(cls, NSSelectorFromString(@"contentViewController"),
                    (IMP)B5CCCContentViewController, "@@:");
    class_addMethod(cls, NSSelectorFromString(@"mm5c_longPress:"),
                    (IMP)B5CCCLongPress, "v@:@");
    class_addMethod(cls,
        @selector(gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:),
        (IMP)B5CCCSimultaneous, "B@:@@");
    class_addMethod(cls,
        NSSelectorFromString(@"shouldBeginTransitionToExpandedContentModule"),
        (IMP)B5CCCShouldExpand, "B@:");
    objc_registerClassPair(cls);
    b5cCCModuleClass = cls;
    return cls;
}
static id B5CCCModuleInstance(void) {
    if (b5cCCModuleInstance) return b5cCCModuleInstance;
    Class cls = B5CEnsureCCModuleClass();
    if (!cls) return nil;
    @try { b5cCCModuleInstance = [[cls alloc] init]; }
    @catch (__unused NSException *e) { b5cCCModuleInstance = nil; }
    return b5cCCModuleInstance;
}
typedef struct { NSUInteger width; NSUInteger height; } B5CModuleSize;
static id B5CCCModuleMetadata(void) {
    if (b5cCCMetadata) return b5cCCMetadata;
    Class cls = objc_getClass("CCUIModuleMetadata");
    if (!cls) {
        dlopen("/System/Library/PrivateFrameworks/"
               "ControlCenterServices.framework/ControlCenterServices",
               RTLD_LAZY);
        dlopen("/System/Library/PrivateFrameworks/"
               "ControlCenterUIKit.framework/ControlCenterUIKit",
               RTLD_LAZY);
        cls = objc_getClass("CCUIModuleMetadata");
    }
    if (!cls) return nil;
    id metadata = nil;
    @try { metadata = [[cls alloc] init]; }
    @catch (__unused NSException *e) { return nil; }
    if (!metadata) return nil;
    @try {
        SEL idSel = NSSelectorFromString(@"setModuleIdentifier:");
        if ([metadata respondsToSelector:idSel])
            ((void (*)(id, SEL, id))objc_msgSend)(metadata, idSel,
                                                  kB5CCCModuleID);
        else
            [metadata setValue:kB5CCCModuleID forKey:@"moduleIdentifier"];
    } @catch (__unused NSException *e) {}
    @try {
        SEL nameSel = NSSelectorFromString(@"setDisplayName:");
        if ([metadata respondsToSelector:nameSel])
            ((void (*)(id, SEL, id))objc_msgSend)(metadata, nameSel,
                                                  @"注销");
    } @catch (__unused NSException *e) {}
    @try {
        SEL sizeSel = NSSelectorFromString(@"setModuleSize:");
        if ([metadata respondsToSelector:sizeSel]) {
            B5CModuleSize size = {1, 1};
            ((void (*)(id, SEL, B5CModuleSize))objc_msgSend)(
                metadata, sizeSel, size);
        }
    } @catch (__unused NSException *e) {}
    b5cCCMetadata = metadata;
    return metadata;
}

#pragma mark CC 注入 hook

static IMP b5cOrigModuleIdentifiers;
static IMP b5cOrigMetadataForID;
static IMP b5cOrigMetadataByID;
static IMP b5cOrigDisabledIDs;
static IMP b5cOrigContainsID;
static IMP b5cOrigInstanceForID;

static BOOL B5CCollectionContains(id collection, id item) {
    if ([collection isKindOfClass:[NSArray class]] ||
        [collection isKindOfClass:[NSSet class]] ||
        [collection isKindOfClass:[NSOrderedSet class]])
        return [collection containsObject:item];
    return NO;
}
static id B5CCollectionByAdding(id collection, id item) {
    NSMutableArray *items = [NSMutableArray array];
    if ([collection isKindOfClass:[NSOrderedSet class]])
        [items addObjectsFromArray:[collection array]];
    else if ([collection isKindOfClass:[NSArray class]])
        [items addObjectsFromArray:collection];
    else if ([collection isKindOfClass:[NSSet class]])
        [items addObjectsFromArray:[collection allObjects]];
    else return collection;
    if (![items containsObject:item]) [items addObject:item];
    if ([collection isKindOfClass:[NSOrderedSet class]])
        return [NSOrderedSet orderedSetWithArray:items];
    if ([collection isKindOfClass:[NSSet class]])
        return [NSSet setWithArray:items];
    return [items copy];
}
static id B5CCollectionByRemoving(id collection, id item) {
    NSMutableArray *items = [NSMutableArray array];
    if ([collection isKindOfClass:[NSOrderedSet class]])
        [items addObjectsFromArray:[collection array]];
    else if ([collection isKindOfClass:[NSArray class]])
        [items addObjectsFromArray:collection];
    else if ([collection isKindOfClass:[NSSet class]])
        [items addObjectsFromArray:[collection allObjects]];
    else return collection;
    [items removeObject:item];
    if ([collection isKindOfClass:[NSOrderedSet class]])
        return [NSOrderedSet orderedSetWithArray:items];
    if ([collection isKindOfClass:[NSSet class]])
        return [NSSet setWithArray:items];
    return [items copy];
}
static id B5CCCModuleIdentifiers(id self, SEL _cmd) {
    id orig = b5cOrigModuleIdentifiers
        ? ((id (*)(id, SEL))b5cOrigModuleIdentifiers)(self, _cmd) : nil;
    if (!orig || !MMOnDefaultOff(kB5CCCRespring)) return orig;
    if (B5CCollectionContains(orig, kB5CCCModuleID)) return orig;
    return B5CCollectionByAdding(orig, kB5CCCModuleID);
}
static id B5CCCMetadataForID(id self, SEL _cmd, id identifier) {
    if (MMOnDefaultOff(kB5CCCRespring) &&
        [identifier isEqual:kB5CCCModuleID]) {
        id metadata = B5CCCModuleMetadata();
        if (metadata) return metadata;
    }
    return b5cOrigMetadataForID
        ? ((id (*)(id, SEL, id))b5cOrigMetadataForID)(self, _cmd,
                                                      identifier)
        : nil;
}
static id B5CCCMetadataByID(id self, SEL _cmd) {
    id orig = b5cOrigMetadataByID
        ? ((id (*)(id, SEL))b5cOrigMetadataByID)(self, _cmd) : nil;
    if (!MMOnDefaultOff(kB5CCCRespring) ||
        ![orig isKindOfClass:[NSDictionary class]] ||
        [(NSDictionary *)orig objectForKey:kB5CCCModuleID])
        return orig;
    id metadata = B5CCCModuleMetadata();
    if (!metadata) return orig;
    NSMutableDictionary *copy = [orig mutableCopy];
    copy[kB5CCCModuleID] = metadata;
    return [copy copy];
}
static id B5CCCDisabledIDs(id self, SEL _cmd) {
    id orig = b5cOrigDisabledIDs
        ? ((id (*)(id, SEL))b5cOrigDisabledIDs)(self, _cmd) : nil;
    if (!orig || !MMOnDefaultOff(kB5CCCRespring) ||
        !B5CCollectionContains(orig, kB5CCCModuleID))
        return orig;
    return B5CCollectionByRemoving(orig, kB5CCCModuleID);
}
static BOOL B5CCCContainsID(id self, SEL _cmd, id identifier) {
    if (MMOnDefaultOff(kB5CCCRespring) &&
        [identifier isEqual:kB5CCCModuleID])
        return YES;
    return b5cOrigContainsID
        ? ((BOOL (*)(id, SEL, id))b5cOrigContainsID)(self, _cmd,
                                                     identifier)
        : NO;
}
static id B5CCCInstanceForID(id self, SEL _cmd, id identifier) {
    if (MMOnDefaultOff(kB5CCCRespring) &&
        [identifier isEqual:kB5CCCModuleID]) {
        id instance = B5CCCModuleInstance();
        if (instance) return instance;
    }
    return b5cOrigInstanceForID
        ? ((id (*)(id, SEL, id))b5cOrigInstanceForID)(self, _cmd,
                                                      identifier)
        : nil;
}
static void B5CInstallCC(void) {
    B5CEnsureCCModuleClass(); // 类不存在时 hook 先装,实例懒创建
    Class collection = objc_getClass("CCUIModuleCollection");
    if (collection) {
        MMSwizzle(collection, NSSelectorFromString(@"moduleIdentifiers"),
                  (IMP)B5CCCModuleIdentifiers, &b5cOrigModuleIdentifiers);
        MMSwizzle(collection,
                  NSSelectorFromString(@"metadataForModuleIdentifier:"),
                  (IMP)B5CCCMetadataForID, &b5cOrigMetadataForID);
        MMSwizzle(collection,
                  NSSelectorFromString(@"moduleMetadataByIdentifier"),
                  (IMP)B5CCCMetadataByID, &b5cOrigMetadataByID);
        MMSwizzle(collection,
                  NSSelectorFromString(@"disabledModuleIdentifiers"),
                  (IMP)B5CCCDisabledIDs, &b5cOrigDisabledIDs);
        MMSwizzle(collection,
                  NSSelectorFromString(@"containsModuleIdentifier:"),
                  (IMP)B5CCCContainsID, &b5cOrigContainsID);
    }
    Class manager = objc_getClass("CCUIModuleInstanceManager");
    if (manager)
        MMSwizzle(manager,
                  NSSelectorFromString(@"moduleInstanceForIdentifier:"),
                  (IMP)B5CCCInstanceForID, &b5cOrigInstanceForID);
}

#pragma mark - 入口(幂等,无 ctor)

static void B5CInstallSBInternal(void) {
    B5CInstallCrane();
    B5CInstallCC();
    B5CRefreshCraneGestures();
    // ctor 期不写偏好/kill cfprefsd:app 未就绪延迟应用
    UIApplication *app = [UIApplication sharedApplication];
    if (app && app.windows.count > 0) B5CApplyAnimationSpeed();
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                       (int64_t)(2.0 * NSEC_PER_SEC)),
                         dispatch_get_main_queue(),
                         ^{ B5CApplyAnimationSpeed(); });
}
static void B5CPrefsChanged(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object,
                            CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MMGateReload();
        B5CInstallSBInternal();
    });
}
void MMInstallBatch5C(void) {
    @autoreleasepool {
        MMGateReload(); // 保证 MMNumber/门控读最新快照
        if (B5CIsSB()) {
            static dispatch_once_t observerOnce;
            dispatch_once(&observerOnce, ^{
                CFNotificationCenterAddObserver(
                    CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                    B5CPrefsChanged, CFSTR("com.systembox.prefschanged"),
                    NULL,
                    CFNotificationSuspensionBehaviorDeliverImmediately);
            });
            B5CInstallSBInternal();
            // 私有类晚加载补装(只排一次;各 install 幂等,
            // 动画系数有值变化守卫,不会重复写/kill cfprefsd)。
            static dispatch_once_t retryOnce;
            dispatch_once(&retryOnce, ^{
                for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
                    dispatch_after(
                        dispatch_time(DISPATCH_TIME_NOW,
                            (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                        dispatch_get_main_queue(), ^{
                            MMGateReload();
                            B5CInstallSBInternal();
                        });
                }
            });
        } else if (B5CIsSafari()) {
            B5CInstallGitFari();
            static dispatch_once_t retryOnce;
            dispatch_once(&retryOnce, ^{
                for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
                    dispatch_after(
                        dispatch_time(DISPATCH_TIME_NOW,
                            (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                        dispatch_get_main_queue(), ^{
                            B5CInstallGitFari();
                        });
                }
            });
        }
    }
}
