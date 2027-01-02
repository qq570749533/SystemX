// Batch4 并入实现:PowerSettings / sileo头像旋转(ceshi) / FreePIP /
// ExplosiveIcons。逆向自 4 个 deb(只读解析,未执行包内代码),照搬原版
// 行为;与原版差异仅:宿主开关门控(hook 内实时判 MMOn,关走原逻辑/
// 还原)、PowerSettings 菜单用 UIKit 复刻 SwiftUI 列表(视觉 approx,
// 动作 exact)、新增方法名加 mm4_ 前缀防撞(FreePIP/ExplosiveIcons)。
// 私有类一律 objc_getClass 动态查找;FrontBoardServices 用 dlopen,
// 不硬链。签名按真实类型声明(标量/结构体禁止写 id)。
//
// 宿主接入前提(见 report.md):
//  1. SystemBox.plist Filter 增加 org.coolstar.SileoStore,否则
//     sileo头像旋转在 Sileo 进程不会加载(其余三项进程已在 Filter 内;
//     本文件按 bundleID 分流,UIKit 全进程注入不会误伤)。
//  2. prefschanged 回调需调用 MMInstallBatch4()(幂等),否则开关
//     热切换时按钮/边框的即时还原不触发(hook 内判开关仍生效,
//     前提是 MMGateReload 已刷新缓存)。
//  3. 设置页加 5 个开关:key 见下方常量,默认开(MMOn 缺键=开)。
//  4. control Conflicts/Replaces 增加 4 个原包标识(见 report.md)。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <spawn.h>
#import <stdlib.h>
#import <time.h>
#import <unistd.h>
#import "MergedMore.h"
#import <math.h>

void MMInstallBatch4(void);

// 开关 key(建议名,待设置页确认;全部默认开=原版装上即生效/种子值)
static NSString *const kMM4PowerSettings = @"powerSettingsEnabled";
static NSString *const kMM4SileoAvatarSpin = @"sileoAvatarSpinEnabled";
static NSString *const kMM4FreePIP = @"freePIPEnabled";
static NSString *const kMM4FreePIPStash = @"freePIPDisablePIPStashEnabled";
static NSString *const kMM4ExplosiveIcons = @"explosiveIconsEnabled";

#pragma mark - 通用工具

// jbroot 工具路径:dladdr 推导当前 jbroot(同 MergedMore 写法),
// 依次试 jbroot 前缀、/var/jb、原路径。原版 PowerSettings 用 libroot
// jbrootpath 解析,失败则路径为空、spawn 失败;此处多试两个候选属
// 等价增强(approx)。找不到返回 nil。
static NSString *MM4ToolPath(NSString *posixPath) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)MMInstallBatch4, &info) && info.dli_fname) {
        NSString *imagePath = @(info.dli_fname);
        NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange rest = NSMakeRange(marker.location + 1,
                imagePath.length - marker.location - 1);
            NSRange slash = [imagePath rangeOfString:@"/" options:0
                                               range:rest];
            if (slash.location != NSNotFound) {
                NSString *jbroot =
                    [imagePath substringToIndex:slash.location];
                [candidates addObject:
                    [jbroot stringByAppendingString:posixPath]];
            }
        }
    }
    [candidates addObject:[@"/var/jb" stringByAppendingString:posixPath]];
    [candidates addObject:posixPath];
    for (NSString *path in candidates) {
        if (access(path.UTF8String, F_OK) == 0) return path;
    }
    return nil;
}

// 原版 spawn:posix_spawn(pid, path, NULL, NULL, argv+NULL, NULL),
// 不等待。argv[0] 为工具名(killall/launchctl)。
static void MM4Spawn(NSString *posixPath, NSArray<NSString *> *args) {
    NSString *path = MM4ToolPath(posixPath);
    if (!path) return;
    NSUInteger count = args.count;
    char **argv = calloc(count + 1, sizeof(char *));
    if (!argv) return;
    for (NSUInteger i = 0; i < count; i++)
        argv[i] = (char *)args[i].UTF8String;
    pid_t pid = 0;
    posix_spawn(&pid, path.UTF8String, NULL, NULL, argv, NULL);
    free(argv);
}

#pragma mark - 1. 设置电源菜单 PowerSettings(com.sini.powersettings)
// 原版:Filter com.apple.Preferences;iOS>=18 hook SwiftUI
// NavigationStackHostingController,更低 hook PSUIPrefsListController
// 的 viewDidLoad;orig 后在 navigationItem 右侧放 gear 图标按钮
// (AlwaysTemplate,style Plain,覆盖原 rightBarButtonItem);点击
// present UIHostingController(SwiftUI List,animated)。5 项顺序/
// 标题/副标题/确认文案/动作照搬;用户空间项在 launchctl 不存在时
// 原版标题副标题置空(空白行仍可点),此处照搬。
// 行布局原版:HStack{ VStack(leading){标题 labelColor; 副标题
// subheadline secondaryLabelColor} Spacer; chevron.right
// tertiaryLabelColor } padding 全边 5。UIKit 复刻为 subtitle cell
// + disclosure accessory,视觉 approx。

typedef NS_ENUM(NSInteger, MM4PowerAction) {
    MM4PowerRespring, MM4PowerSafeMode, MM4PowerUserspace,
    MM4PowerReboot, MM4PowerShutdown,
};

static void MM4PerformPowerAction(MM4PowerAction action) {
    switch (action) {
        case MM4PowerRespring:
            MM4Spawn(@"/usr/bin/killall", @[@"killall", @"SpringBoard"]);
            break;
        case MM4PowerSafeMode:
            MM4Spawn(@"/usr/bin/killall",
                     @[@"killall", @"-SEGV", @"SpringBoard"]);
            break;
        case MM4PowerUserspace:
            MM4Spawn(@"/usr/bin/launchctl",
                     @[@"launchctl", @"reboot", @"userspace"]);
            break;
        case MM4PowerReboot:
        case MM4PowerShutdown: {
            // 原版硬链 FrontBoardServices 调
            // [[FBSSystemService sharedService] reboot/shutdown];
            // 并入改动态查找,不硬链私有框架。
            Class cls = objc_getClass("FBSSystemService");
            if (!cls) {
                dlopen("/System/Library/PrivateFrameworks/"
                       "FrontBoardServices.framework/FrontBoardServices",
                       RTLD_LAZY);
                cls = objc_getClass("FBSSystemService");
            }
            if (!cls) return;
            id service = ((id (*)(id, SEL))objc_msgSend)(
                cls, @selector(sharedService));
            if (!service) return;
            SEL sel = action == MM4PowerReboot
                ? @selector(reboot) : @selector(shutdown);
            if ([service respondsToSelector:sel])
                ((void (*)(id, SEL))objc_msgSend)(service, sel);
            break;
        }
    }
}

@interface MM4PowerMenuViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSDictionary *> *items;
@end

@implementation MM4PowerMenuViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    // 原版构造菜单时检查 launchctl 是否存在,不存在则该项文案置空。
    BOOL hasLaunchctl =
        MM4ToolPath(@"/usr/bin/launchctl") != nil;
    self.items = @[
        @{@"title": @"注销设备", @"subtitle": @"杀死 SpringBoard 进程",
          @"message": @"确定要注销设备吗？",
          @"action": @(MM4PowerRespring)},
        @{@"title": @"安全模式", @"subtitle": @"进入设备安全模式",
          @"message": @"确定要进入安全模式吗？",
          @"action": @(MM4PowerSafeMode)},
        @{@"title": hasLaunchctl ? @"用户空间" : @"",
          @"subtitle": hasLaunchctl ? @"重新启动用户空间" : @"",
          @"message": @"确定要重启用户空间吗？",
          @"action": @(MM4PowerUserspace)},
        @{@"title": @"重启设备", @"subtitle": @"重新启动设备",
          @"message": @"确定要重启设备吗？",
          @"action": @(MM4PowerReboot)},
        @{@"title": @"设备关机", @"subtitle": @"关闭设备电源",
          @"message": @"确定要关机吗", // 原版无问号,照搬
          @"action": @(MM4PowerShutdown)},
    ];
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.items.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const reuseID = @"MM4PowerCell";
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:reuseID];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    NSDictionary *item = self.items[(NSUInteger)indexPath.row];
    cell.textLabel.text = item[@"title"];
    cell.detailTextLabel.text = item[@"subtitle"];
    return cell;
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = self.items[(NSUInteger)indexPath.row];
    // 原版 SwiftUI alert(item:):标题=动作标题,message 如上,
    // 主按钮 destructive「OK」,副按钮 cancel(系统本地化文案)。
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:item[@"title"]
                         message:item[@"message"]
                  preferredStyle:UIAlertControllerStyleAlert];
    MM4PowerAction action =
        (MM4PowerAction)[item[@"action"] integerValue];
    [alert addAction:[UIAlertAction
        actionWithTitle:@"OK"
                  style:UIAlertActionStyleDestructive
                handler:^(UIAlertAction *a) {
                    MM4PerformPowerAction(action);
                }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:@"取消"
                  style:UIAlertActionStyleCancel
                handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

static IMP mm4OrigPrefsViewDidLoad;
static __weak UIViewController *mm4PrefsVC;
static char kMM4PowerButtonKey;
static char kMM4PowerSavedItemKey;

static void MM4ApplyPowerButton(UIViewController *vc) {
    if (!vc) return;
    UIBarButtonItem *ours =
        objc_getAssociatedObject(vc, &kMM4PowerButtonKey);
    if (MMOn(kMM4PowerSettings)) {
        if (vc.navigationItem.rightBarButtonItem == ours && ours) return;
        if (!ours) {
            UIImage *image = [[UIImage systemImageNamed:@"gear"]
                imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            if (!image) return; // 原版图取不到直接不装按钮
            ours = [[UIBarButtonItem alloc]
                initWithImage:image
                        style:UIBarButtonItemStylePlain
                       target:vc
                       action:@selector(_ps_handleButtonClick:)];
            objc_setAssociatedObject(vc, &kMM4PowerButtonKey, ours,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // 保存被覆盖的原 right item,关闭时还原(原版无开关,
            // 直接覆盖;还原为并入新增)。
            UIBarButtonItem *saved = vc.navigationItem.rightBarButtonItem;
            if (saved)
                objc_setAssociatedObject(vc, &kMM4PowerSavedItemKey,
                    saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        vc.navigationItem.rightBarButtonItem = ours;
    } else if (ours &&
               vc.navigationItem.rightBarButtonItem == ours) {
        vc.navigationItem.rightBarButtonItem =
            objc_getAssociatedObject(vc, &kMM4PowerSavedItemKey);
    }
}

static void MM4PrefsViewDidLoad(UIViewController *self, SEL _cmd) {
    if (mm4OrigPrefsViewDidLoad)
        ((void (*)(id, SEL))mm4OrigPrefsViewDidLoad)(self, _cmd);
    mm4PrefsVC = self;
    MM4ApplyPowerButton(self);
}

static void MM4PowerButtonClick(UIViewController *self, SEL _cmd,
                                id sender) {
    if (!MMOn(kMM4PowerSettings)) return;
    MM4PowerMenuViewController *menu =
        [[MM4PowerMenuViewController alloc]
            initWithStyle:UITableViewStyleInsetGrouped];
    [self presentViewController:menu animated:YES completion:nil];
}

static void MM4InstallPowerSettings(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.Preferences"]) return;
    // 原版:iOS>=18 用 SwiftUI 托管类,否则 PSUIPrefsListController;
    // 类取不到原版直接崩(force unwrap),此处回退另一类(approx)。
    NSOperatingSystemVersion v =
        [NSProcessInfo processInfo].operatingSystemVersion;
    Class cls = nil;
    if (v.majorVersion >= 18)
        cls = objc_getClass(
            "_TtGC7SwiftUI32NavigationStackHostingControllerVS_7AnyView_");
    if (!cls) cls = objc_getClass("PSUIPrefsListController");
    if (!cls) return;
    MMAddMethod(cls, @selector(_ps_handleButtonClick:),
                (IMP)MM4PowerButtonClick, "v@:@");
    MMSwizzle(cls, @selector(viewDidLoad),
              (IMP)MM4PrefsViewDidLoad, &mm4OrigPrefsViewDidLoad);
    // 热开关:已存在的设置页即时加/撤按钮。
    UIViewController *vc = mm4PrefsVC;
    if (vc && vc.isViewLoaded) MM4ApplyPowerButton(vc);
}

#pragma mark - 2. Sileo 头像旋转 ceshi(com.wkk.ceshi)
// 包名 ceshi 为测试式命名,功能完整:Filter 仅
// org.coolstar.SileoStore;hook UINavigationController
// viewDidAppear:,orig 后递归遍历 view 层级,找到 UINavigationBar
// 后只处理其 UIButton 子视图内的 UIImageView,给 layer 加
// transform.rotation.z 动画(toValue 2π float、duration 5、
// cumulative、repeatCount HUGE_VALF、key rotationAnimation,
// 已有同 key 不重复加)。原版无开关/无移除;关闭移除为并入新增。

static IMP mm4OrigNavViewDidAppear;
static __weak UINavigationController *mm4SileoNav;

static void MM4SpinWalk(UIView *view, BOOL add) {
    if ([view isKindOfClass:[UINavigationBar class]]) {
        for (UIView *sub in view.subviews) {
            if (![sub isKindOfClass:[UIButton class]]) continue;
            for (UIView *inner in sub.subviews) {
                if (![inner isKindOfClass:[UIImageView class]]) continue;
                CALayer *layer = inner.layer;
                if (add) {
                    if ([layer animationForKey:@"rotationAnimation"])
                        continue;
                    CABasicAnimation *anim = [CABasicAnimation
                        animationWithKeyPath:@"transform.rotation.z"];
                    anim.toValue = [NSNumber numberWithFloat:6.2831855f];
                    anim.duration = 5.0;
                    anim.cumulative = YES;
                    anim.repeatCount = HUGE_VALF;
                    [layer addAnimation:anim
                                 forKey:@"rotationAnimation"];
                } else {
                    [layer removeAnimationForKey:@"rotationAnimation"];
                }
            }
        }
        return; // 原版进导航栏分支后不再向深层递归
    }
    for (UIView *sub in view.subviews) MM4SpinWalk(sub, add);
}

static void MM4NavViewDidAppear(UINavigationController *self, SEL _cmd,
                                BOOL animated) {
    if (mm4OrigNavViewDidAppear)
        ((void (*)(id, SEL, BOOL))mm4OrigNavViewDidAppear)(
            self, _cmd, animated);
    if (![MMBundleID() isEqualToString:@"org.coolstar.SileoStore"])
        return;
    mm4SileoNav = self;
    MM4SpinWalk(self.view, MMOn(kMM4SileoAvatarSpin));
}

static void MM4InstallSileoAvatarSpin(void) {
    if (![MMBundleID() isEqualToString:@"org.coolstar.SileoStore"])
        return;
    MMSwizzle([UINavigationController class],
              @selector(viewDidAppear:),
              (IMP)MM4NavViewDidAppear, &mm4OrigNavViewDidAppear);
    // 热开关关闭时即时移除已加动画(开启靠下次 viewDidAppear,
    // 与原版触发时机一致)。
    UINavigationController *nav = mm4SileoNav;
    if (nav && nav.isViewLoaded && !MMOn(kMM4SileoAvatarSpin))
        MM4SpinWalk(nav.view, NO);
}

#pragma mark - 3. 自由画中画 FreePIP(com.sini921.freepip)
// Filter com.apple.springboard。原偏好 suite
// com.sini921.freepipprefs,postinst 每次安装无条件覆盖种子:
// TweakEnable=true、lockedMode="0"(初始锁定)、disablePIPStash=
// true、borderWidthtz=1.5、cornerRadiustz=15、
// lockedBorderColor="#FF732E:100"、unlockedBorderColor=
// "#A9A9A9:100",后 killall -9 cfprefsd。缺键默认 TweakEnable=NO、
// disablePIPStash=NO(与种子相反)。并入按种子有效值:两开关默认
// 开,其余参数做常量(未暴露设置项)。原版 ctor 时按 enable 决定
// 是否装 hook、之后改偏好不装卸;并入无条件装 hook、hook 内判
// 开关支持热切换(approx)。长按 PiP 翻转锁定;锁定时手势走原
// 逻辑,未锁定时 pan/pinch 直接改 transform、rotation 被吞
// (原版即如此);setContentViewPadding: 未锁定时置零。

static BOOL mm4PIPLocked = YES; // lockedMode 种子 "0" => 锁定
static __weak UIViewController *mm4PIPContainer;
static __weak UIView *mm4PIPTargetView;
static IMP mm4OrigPIPLoadView;
static IMP mm4OrigPIPSetPadding;
static IMP mm4OrigPIPPan;
static IMP mm4OrigPIPPinch;
static IMP mm4OrigPIPRotation;
static IMP mm4OrigPIPStashAcquire;
static IMP mm4OrigPIPStashPadding;
static IMP mm4OrigPIPStashInsets;

// 原版 ColorUtils +colorFromHex:useAlpha: 照搬(此处静态函数):
// 去 # 转大写;含 ":" 或长度 6 时按 ":" 切分,恰 2 段则
// alpha=(int)(后段 float/100*255) 否则 255,拼 RRGGBBAA 后
// NSScanner scanHexInt 解析。
static UIColor *MM4ColorFromHex(NSString *hex, BOOL useAlpha) {
    NSString *clean = [[hex stringByReplacingOccurrencesOfString:@"#"
        withString:@""] uppercaseString];
    if ([clean containsString:@":"] || clean.length == 6) {
        NSArray<NSString *> *parts =
            [clean componentsSeparatedByString:@":"];
        int alpha = 255;
        if (parts.count == 2)
            alpha = (int)([parts.lastObject floatValue] / 100.0f * 255.0);
        clean = [NSString stringWithFormat:@"%@%02X",
                 parts.firstObject, alpha];
    }
    unsigned int value = 0;
    [[NSScanner scannerWithString:clean] scanHexInt:&value];
    return [UIColor colorWithRed:((value >> 24) & 0xFF) / 255.0
                           green:((value >> 16) & 0xFF) / 255.0
                            blue:((value >> 8) & 0xFF) / 255.0
                           alpha:useAlpha
                               ? (value & 0xFF) / 255.0 : 1.0];
}

// 容器目标 view:pictureInPictureViewController.view,
// 否则 contentViewController.view(原版辅助函数)。
static UIView *MM4PIPContainerTargetView(id container) {
    SEL sel = NSSelectorFromString(@"pictureInPictureViewController");
    if ([container respondsToSelector:sel]) {
        id vc = ((id (*)(id, SEL))objc_msgSend)(container, sel);
        if (vc) return ((id (*)(id, SEL))objc_msgSend)(
            vc, @selector(view));
    }
    sel = NSSelectorFromString(@"contentViewController");
    if ([container respondsToSelector:sel]) {
        id vc = ((id (*)(id, SEL))objc_msgSend)(container, sel);
        if (vc) return ((id (*)(id, SEL))objc_msgSend)(
            vc, @selector(view));
    }
    return nil;
}

// 交互目标 view:targetView,取不到则从 gesture.view 沿
// nextResponder 向上找到非 UIView 的 responder 再取其 view。
static UIView *MM4PIPInteractionTargetView(id controller,
                                           UIGestureRecognizer *gesture) {
    SEL sel = NSSelectorFromString(@"targetView");
    if ([controller respondsToSelector:sel]) {
        id view = ((id (*)(id, SEL))objc_msgSend)(controller, sel);
        if (view) return view;
    }
    UIResponder *responder = gesture.view;
    while ([responder isKindOfClass:[UIView class]])
        responder = responder.nextResponder;
    if ([responder respondsToSelector:@selector(view)])
        return ((id (*)(id, SEL))objc_msgSend)(responder,
                                                @selector(view));
    return nil;
}

static void MM4PIPSetupBorder(id container, SEL _cmd) {
    UIView *view = MM4PIPContainerTargetView(container);
    if (!view) return;
    mm4PIPTargetView = view;
    CALayer *layer = view.layer;
    if (!MMOn(kMM4FreePIP)) { // 关闭还原(并入新增)
        layer.borderWidth = 0;
        layer.cornerRadius = 0;
        return;
    }
    layer.borderWidth = 1.5;
    layer.cornerRadius = 15;
    layer.masksToBounds = NO;
    UIColor *color = MM4ColorFromHex(
        mm4PIPLocked ? @"#FF732E:100" : @"#A9A9A9:100", YES);
    layer.borderColor = color.CGColor;
}

static void MM4PIPHandleLongPress(id container, SEL _cmd,
                                  UILongPressGestureRecognizer *gesture) {
    if (!MMOn(kMM4FreePIP)) return;
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    mm4PIPLocked = !mm4PIPLocked;
    MM4PIPSetupBorder(container, NULL);
}

static char kMM4PIPGestureKey;

static void MM4PIPLoadView(UIViewController *self, SEL _cmd) {
    if (mm4OrigPIPLoadView)
        ((void (*)(id, SEL))mm4OrigPIPLoadView)(self, _cmd);
    mm4PIPContainer = self;
    if (!MMOn(kMM4FreePIP)) return;
    UIView *view = MM4PIPContainerTargetView(self);
    if (!view) return;
    if (!objc_getAssociatedObject(self, &kMM4PIPGestureKey)) {
        UILongPressGestureRecognizer *gesture =
            [[UILongPressGestureRecognizer alloc]
                initWithTarget:self
                        action:@selector(mm4_handleLongPressGesture:)];
        [view addGestureRecognizer:gesture];
        objc_setAssociatedObject(self, &kMM4PIPGestureKey, gesture,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    MM4PIPSetupBorder(self, NULL);
}

static void MM4PIPSetContentViewPadding(id self, SEL _cmd,
                                        UIEdgeInsets insets) {
    UIEdgeInsets use = insets;
    if (MMOn(kMM4FreePIP) && !mm4PIPLocked) use = UIEdgeInsetsZero;
    if (mm4OrigPIPSetPadding)
        ((void (*)(id, SEL, UIEdgeInsets))mm4OrigPIPSetPadding)(
            self, _cmd, use);
}

static void MM4PIPHandlePan(id self, SEL _cmd,
                            UIPanGestureRecognizer *gesture) {
    if (!MMOn(kMM4FreePIP) || mm4PIPLocked) {
        if (mm4OrigPIPPan)
            ((void (*)(id, SEL, id))mm4OrigPIPPan)(self, _cmd, gesture);
        return;
    }
    if (gesture.state != UIGestureRecognizerStateChanged) return;
    UIView *view = MM4PIPInteractionTargetView(self, gesture);
    if (!view) return;
    mm4PIPTargetView = view;
    CGPoint translation = [gesture translationInView:view];
    view.transform = CGAffineTransformTranslate(
        view.transform, translation.x, translation.y);
    [gesture setTranslation:CGPointZero inView:view];
}

static void MM4PIPHandlePinch(id self, SEL _cmd,
                              UIPinchGestureRecognizer *gesture) {
    if (!MMOn(kMM4FreePIP) || mm4PIPLocked) {
        if (mm4OrigPIPPinch)
            ((void (*)(id, SEL, id))mm4OrigPIPPinch)(self, _cmd, gesture);
        return;
    }
    if (gesture.state != UIGestureRecognizerStateChanged) return;
    UIView *view = MM4PIPInteractionTargetView(self, gesture);
    if (!view) return;
    mm4PIPTargetView = view;
    view.transform = CGAffineTransformScale(
        view.transform, gesture.scale, gesture.scale);
    gesture.scale = 1.0;
}

static void MM4PIPHandleRotation(id self, SEL _cmd,
                                 UIRotationGestureRecognizer *gesture) {
    if (!MMOn(kMM4FreePIP) || mm4PIPLocked) {
        if (mm4OrigPIPRotation)
            ((void (*)(id, SEL, id))mm4OrigPIPRotation)(
                self, _cmd, gesture);
        return;
    }
    // 未锁定时原版直接吞掉旋转手势,不应用旋转,照搬。
}

// disablePIPStash 三 hook:开启时空实现,关闭走原逻辑。
static BOOL MM4PIPStashOn(void) {
    return MMOn(kMM4FreePIP) && MMOn(kMM4FreePIPStash);
}
// 原方法返回 BOOL(是否已取得收纳断言),不是对象;写成 id 时 ARC
// 对返回值 YES(1) 做 retain,下拉控制中心/通知中心触发布局转换
// 即崩溃注销(日志实锤 objc_retain at 0x1)。禁用收纳返回 NO。
static BOOL MM4PIPStashAcquire(id self, SEL _cmd, id context, id scene) {
    if (MM4PIPStashOn()) return NO;
    if (mm4OrigPIPStashAcquire)
        return ((BOOL (*)(id, SEL, id, id))mm4OrigPIPStashAcquire)(
            self, _cmd, context, scene);
    return NO;
}
static void MM4PIPStashPadding(id self, SEL _cmd, id scene) {
    if (MM4PIPStashOn()) return;
    if (mm4OrigPIPStashPadding)
        ((void (*)(id, SEL, id))mm4OrigPIPStashPadding)(
            self, _cmd, scene);
}
// withCurrentLayoutState: 是标量(日志实锤 x3=1),不是对象;写成 id
// 会被 ARC retain(1) 崩溃卡注销。原方法返回 UIEdgeInsets(iOS17
// 头文件同名方法为结构体返回),写 void 时禁用收纳早退会把垃圾
// 边距返回调用方;改结构体返回,禁用时回零边距。
static UIEdgeInsets MM4PIPStashInsets(id self, SEL _cmd, id scene,
                                      NSInteger state, BOOL shouldUpdate) {
    if (MM4PIPStashOn()) return UIEdgeInsetsZero;
    if (mm4OrigPIPStashInsets)
        return ((UIEdgeInsets (*)(id, SEL, id, NSInteger, BOOL))
            mm4OrigPIPStashInsets)(self, _cmd, scene, state, shouldUpdate);
    return UIEdgeInsetsZero;
}

static int mm4PIPLastOn = -1; // -1 未知,仅开->关时做一次还原

static void MM4InstallFreePIP(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.springboard"])
        return;
    Class container = objc_getClass("SBPIPContainerViewController");
    if (container) {
        MMAddMethod(container, @selector(mm4_handleLongPressGesture:),
                    (IMP)MM4PIPHandleLongPress, "v@:@");
        MMAddMethod(container, @selector(mm4_setupBorder),
                    (IMP)MM4PIPSetupBorder, "v@:");
        MMSwizzle(container, @selector(loadView),
                  (IMP)MM4PIPLoadView, &mm4OrigPIPLoadView);
        MMSwizzle(container,
                  NSSelectorFromString(@"setContentViewPadding:"),
                  (IMP)MM4PIPSetContentViewPadding,
                  &mm4OrigPIPSetPadding);
    }
    Class interaction = objc_getClass("SBPIPInteractionController");
    if (interaction) {
        MMSwizzle(interaction,
                  NSSelectorFromString(@"handlePanGesture:"),
                  (IMP)MM4PIPHandlePan, &mm4OrigPIPPan);
        MMSwizzle(interaction,
                  NSSelectorFromString(@"handlePinchGesture:"),
                  (IMP)MM4PIPHandlePinch, &mm4OrigPIPPinch);
        MMSwizzle(interaction,
                  NSSelectorFromString(@"handleRotationGesture:"),
                  (IMP)MM4PIPHandleRotation, &mm4OrigPIPRotation);
    }
    Class controller = objc_getClass("SBPIPController");
    if (controller) {
        MMSwizzle(controller, NSSelectorFromString(
            @"_acquirePIPStashAssertionIfNecessaryForTransitionContext:"
            @"onWindowScene:"),
            (IMP)MM4PIPStashAcquire, &mm4OrigPIPStashAcquire);
        MMSwizzle(controller, NSSelectorFromString(
            @"_updateContainerViewControllersContentPaddingOnWindowScene:"),
            (IMP)MM4PIPStashPadding, &mm4OrigPIPStashPadding);
        MMSwizzle(controller, NSSelectorFromString(
            @"_updatePictureInPictureOverlayInsetsOnWindowScene:"
            @"withCurrentLayoutState:shouldUpdate:"),
            (IMP)MM4PIPStashInsets, &mm4OrigPIPStashInsets);
    }
    // 开->关还原:清边框/圆角/transform(原版无开关;已存在的
    // PiP 窗口靠弱引用找回,找不到则下次 loadView 时不加)。
    BOOL on = MMOn(kMM4FreePIP);
    if (mm4PIPLastOn == 1 && !on) {
        UIView *view = mm4PIPTargetView;
        if (view) {
            view.layer.borderWidth = 0;
            view.layer.cornerRadius = 0;
            view.transform = CGAffineTransformIdentity;
        }
    }
    mm4PIPLastOn = on ? 1 : 0;
}

#pragma mark - 4. 图标卸载爆炸动画 ExplosiveIcons(com.wkk.explosiveicons)
// Filter com.apple.springboard,不支持 Atria(control 声明)。
// 原偏好 suite com.wrp1002.explosiveicons,registerDefaults:
// kAmount=100、kBallSize=15、kBounce=0.8、kColorCount=20、
// kEnabled=true、kExplosionForce=0.05、kFadeTime=0.75、
// kGravity=true、kRandomColors=false;postinst 种子覆盖
// kRandomColors=true(实际随机颜色)。并入按实际有效值做常量,
// 仅 kEnabled 对应开关默认开。原版 ctor hook SpringBoard
// applicationDidFinishLaunching:,orig 后 hook SBIconListView
// iconList:didRemoveIcon: 并建 animator/behaviors;并入直接装
// didRemove hook + animator 懒建(approx,行为等价),同时保留
// applicationDidFinishLaunching hook 补建。animator
// referenceView 原版传 [UIScreen mainScreen](怪癖照搬)。

static UIDynamicAnimator *mm4Animator;
static UIGravityBehavior *mm4Gravity;
static UICollisionBehavior *mm4Collision;
static UIDynamicItemBehavior *mm4ItemBehavior;
static IMP mm4OrigAppDidFinish;
static IMP mm4OrigDidRemoveIcon;

@interface MM4ExplosionParticleView : UIView
@property (nonatomic, strong) UIPushBehavior *pushBehavior;
- (instancetype)initAtPos:(CGPoint)pos;
@end

@implementation MM4ExplosionParticleView
- (instancetype)initAtPos:(CGPoint)pos {
    int size = (int)(1 + drand48() * 15); // kBallSize
    CGRect frame = CGRectMake(pos.x - size / 2, pos.y - size / 2,
                              size, size);
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = size / 2;
        float fade = (float)(0.5 + drand48() * 0.75); // kFadeTime
        __weak typeof(self) weakSelf = self;
        [UIView animateWithDuration:fade / 2
                              delay:fade / 2
                            options:UIViewAnimationOptionCurveLinear
                         animations:^{ weakSelf.alpha = 0; }
                         completion:^(BOOL finished) {
            MM4ExplosionParticleView *particle = weakSelf;
            if (!particle) return;
            [particle removeFromSuperview];
            [mm4Gravity removeItem:particle];
            [mm4Collision removeItem:particle];
            [mm4ItemBehavior removeItem:particle];
            if (particle.pushBehavior)
                [mm4Animator removeBehavior:particle.pushBehavior];
        }];
    }
    return self;
}
@end

static void MM4EnsureAnimator(void) {
    if (mm4Animator) return;
    mm4Animator = [[UIDynamicAnimator alloc]
        initWithReferenceView:(UIView *)(id)[UIScreen mainScreen]];
    mm4Gravity = [[UIGravityBehavior alloc] initWithItems:@[]];
    mm4Gravity.gravityDirection = CGVectorMake(0, 5); // kGravity 开
    mm4Collision = [[UICollisionBehavior alloc] initWithItems:@[]];
    mm4Collision.translatesReferenceBoundsIntoBoundary = YES;
    mm4Collision.collisionMode = (UICollisionBehaviorMode)-1;
    mm4ItemBehavior = [[UIDynamicItemBehavior alloc] initWithItems:@[]];
    mm4ItemBehavior.elasticity = 0.8; // kBounce
    [mm4Animator addBehavior:mm4Gravity];
    [mm4Animator addBehavior:mm4Collision];
    [mm4Animator addBehavior:mm4ItemBehavior];
}

// 原版 getColorsFromImage 照搬:RGBA bitmap 采样 kColorCount 次,
// 索引 arc4random_uniform(w*h/4)(只采前四分之一像素,原版
// bug 照搬);nil/零尺寸判空为并入安全增强(原版未判)。
static NSArray<UIColor *> *MM4ColorsFromImage(UIImage *image,
                                              NSInteger count) {
    NSMutableArray<UIColor *> *colors = [NSMutableArray array];
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) return colors;
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    if (width == 0 || height == 0) return colors;
    unsigned char *pixels = calloc(width * height * 4, 1);
    if (!pixels) return colors;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        pixels, width, height, 8, width * 4, colorSpace,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!context) { free(pixels); return colors; }
    CGContextDrawImage(context, CGRectMake(0, 0, width, height),
                       cgImage);
    CGContextRelease(context);
    for (NSInteger i = 0; i < count; i++) {
        uint32_t index = arc4random_uniform(
            (uint32_t)(width * height / 4));
        unsigned char *pixel = pixels + index * 4;
        [colors addObject:[UIColor colorWithRed:pixel[0] / 255.0
                                           green:pixel[1] / 255.0
                                            blue:pixel[2] / 255.0
                                           alpha:1.0]];
    }
    free(pixels);
    return colors;
}

static void MM4ExplodeIcon(UIView *listView, SEL _cmd,
                           UIView *iconView, UIImage *image) {
    MM4EnsureAnimator();
    CGPoint center = CGPointMake(
        CGRectGetMidX(iconView.frame), CGRectGetMidY(iconView.frame));
    // kRandomColors 种子为 true:原版此时 colors 为空数组走随机色。
    NSArray<UIColor *> *colors = @[];
    BOOL randomColors = YES;
    if (!randomColors)
        colors = MM4ColorsFromImage(image, 20); // kColorCount
    for (NSInteger i = 0; i < 100; i++) { // kAmount
        CGPoint pos = CGPointMake(center.x + (drand48() * 2 - 1),
                                  center.y + (drand48() * 2 - 1));
        MM4ExplosionParticleView *particle =
            [[MM4ExplosionParticleView alloc] initAtPos:pos];
        if (randomColors || colors.count == 0) {
            particle.backgroundColor =
                [UIColor colorWithRed:drand48()
                                green:drand48()
                                 blue:drand48()
                                alpha:1.0];
        } else {
            // 原版 arc4random_uniform(count-1):最后一个颜色永远
            // 取不到(bug 照搬;count 为常量 20 不会为 0)。
            particle.backgroundColor = colors[
                arc4random_uniform((uint32_t)colors.count - 1)];
        }
        [listView addSubview:particle];
        [mm4Gravity addItem:particle];
        [mm4Collision addItem:particle];
        [mm4ItemBehavior addItem:particle];
        UIPushBehavior *push = [[UIPushBehavior alloc]
            initWithItems:@[particle]
                     mode:UIPushBehaviorModeInstantaneous];
        push.angle = drand48() * 2 * M_PI;
        push.magnitude = 0.05 * drand48(); // kExplosionForce
        particle.pushBehavior = push;
        [mm4Animator addBehavior:push];
    }
}

static id MM4MsgId(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static void MM4DidRemoveIcon(UIView *self, SEL _cmd, id list, id icon) {
    if (mm4OrigDidRemoveIcon)
        ((void (*)(id, SEL, id, id))mm4OrigDidRemoveIcon)(
            self, _cmd, list, icon);
    if (!MMOn(kMM4ExplosiveIcons)) return;
    Class appIconClass = objc_getClass("SBApplicationIcon");
    if (!appIconClass || ![icon isKindOfClass:appIconClass]) return;
    id application = MM4MsgId(icon,
        NSSelectorFromString(@"application"));
    NSString *bundleID = MM4MsgId(application,
        @selector(bundleIdentifier));
    if (!bundleID) return;
    BOOL isEditing = NO;
    SEL editingSel = NSSelectorFromString(@"isEditing");
    if ([self respondsToSelector:editingSel])
        isEditing = ((BOOL (*)(id, SEL))objc_msgSend)(self, editingSel);
    if (self.subviews.count <= 1 && !isEditing) return;
    id iconView = nil;
    SEL iconViewSel = NSSelectorFromString(@"iconViewForIcon:");
    if ([self respondsToSelector:iconViewSel])
        iconView = ((id (*)(id, SEL, id))objc_msgSend)(
            self, iconViewSel, icon);
    if (!iconView) return;
    id viewIcon = MM4MsgId(iconView, NSSelectorFromString(@"icon"));
    NSString *viewBundleID = MM4MsgId(viewIcon,
        NSSelectorFromString(@"applicationBundleID"));
    if (![viewBundleID isEqualToString:bundleID]) return;
    id imageView = MM4MsgId(iconView,
        NSSelectorFromString(@"_iconImageView"));
    UIImage *image = MM4MsgId(imageView,
        NSSelectorFromString(@"displayedImage"));
    MM4ExplodeIcon(self, NULL, iconView, image);
}

static void MM4AppDidFinishLaunching(id self, SEL _cmd, id application) {
    if (mm4OrigAppDidFinish)
        ((void (*)(id, SEL, id))mm4OrigAppDidFinish)(
            self, _cmd, application);
    MM4EnsureAnimator();
}

static void MM4InstallExplosiveIcons(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.springboard"])
        return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ srand48(time(0)); });
    Class springBoard = objc_getClass("SpringBoard");
    if (springBoard)
        MMSwizzle(springBoard,
                  @selector(applicationDidFinishLaunching:),
                  (IMP)MM4AppDidFinishLaunching, &mm4OrigAppDidFinish);
    Class listView = objc_getClass("SBIconListView");
    if (listView) {
        MMAddMethod(listView, @selector(mm4_explodeIcon:image:),
                    (IMP)MM4ExplodeIcon, "v@:@@");
        MMSwizzle(listView,
                  NSSelectorFromString(@"iconList:didRemoveIcon:"),
                  (IMP)MM4DidRemoveIcon, &mm4OrigDidRemoveIcon);
    }
    // 关闭时 hook 走原逻辑;已生成粒子自行淡出清理,animator
    // 保留不再新增(原版 atexit 清理并入不需要)。
}

#pragma mark - 入口

// 幂等:各段 MMSwizzle/MMAddMethod 本身幂等;按 bundleID 分流,
// 同一进程只装对应段。prefschanged 与 ctor 延迟重试可反复调用。
void MMInstallBatch4(void) {
    if (SBXIsGuardedFamily()) return;
    NSString *bundleID = MMBundleID();
    if ([bundleID isEqualToString:@"com.apple.Preferences"]) {
        MM4InstallPowerSettings();
    } else if ([bundleID isEqualToString:@"org.coolstar.SileoStore"]) {
        MM4InstallSileoAvatarSpin();
    } else if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        MM4InstallFreePIP();
        MM4InstallExplosiveIcons();
    }
}

// ctor:gate 初始化 + 安装 + 延迟补装(私有类可能晚于 ctor 加载,
// 仿 MergedMore2/3 模式)。若宿主已有统一 ctor 调
// MMInstallBatch4,可去掉 constructor 属性只保留函数体调用。
__attribute__((constructor)) void MMInstallBatch4Ctor(void) {
    @autoreleasepool {
        NSString *bundleID = MMBundleID();
        if (![bundleID isEqualToString:@"com.apple.Preferences"] &&
            ![bundleID isEqualToString:@"org.coolstar.SileoStore"] &&
            ![bundleID isEqualToString:@"com.apple.springboard"])
            return;
        MMGateInit();
        MMInstallBatch4();
        for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MMInstallBatch4(); });
        }
    }
}
