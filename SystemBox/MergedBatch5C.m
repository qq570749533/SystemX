// 系统增强并入批次5C:CraneSwitch / GitFari / AnimationSpeed /
// CCRespring+MenuSleep+Reverie。只导出 MMInstallBatch5C(幂等,无
// ctor)。2027-01-02 按原包逐包逆向对齐(钩子/类/selector/签名/
// filter/偏好/触发逻辑),合并约束:默认关、关恢复、一键全开不崩。
// 原包钩子数:CraneSwitch 1(SBIconView didMoveToWindow)、GitFari 1
// (WKWebView initWithFrame:configuration:,iOS>=17.4 不装)、
// AnimationSpeed 0(仅 postinst/prerm 写 Managed plist)、CCRespring
// bundle 0(CCSupport 磁贴,6 菜单项)、MenuSleepInject 4
// (populateActions/viewWillAppear:/viewDidAppear:/viewDidDisappear:)、
// Reverie 2(SBBacklightController turnOnScreenFullyWithBacklightSource:
// + SBVolumeHardwareButton volumeIncreasePress:,另电池通知与
// Darwin lilliana.reverie.external)。
// 开关 key(全部默认关,除注明外):
//   craneSwitchEnabled(仅下滑) / gitFariEnabled /
//   animationSpeedEnabled / animationSpeedCoefficient(缺键0.58) /
//   ccRespringEnabled / menuSleepEnabled
#import <Foundation/Foundation.h>
#import "SBXProbe.h"
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <compression.h>
#import <dlfcn.h>
#import <math.h>
#import <notify.h>
#import <spawn.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>
#import <sys/wait.h>
#import "MergedMore.h"

void MMInstallBatch5C(void);

static NSString *const kB5CCrane = @"craneSwitchEnabled";
static NSString *const kB5CCraneAutoLaunch = @"craneAutoLaunchEnabled";
static NSString *const kB5CGitFari = @"gitFariEnabled";
static NSString *const kB5CAnim = @"animationSpeedEnabled";
static NSString *const kB5CAnimCoeff = @"animationSpeedCoefficient";
static NSString *const kB5CCCRespring = @"ccRespringEnabled";
static NSString *const kB5CMenuSleep = @"menuSleepEnabled";

// 探针带序号:SBXProbeLog 同内容去重,nav/slider 每步同文案会被
// 吞,序号保证每条都落盘。
static void B5CCraneLog(NSString *message) {
    static volatile int seq;
    int n = __sync_add_and_fetch(&seq, 1);
    SBXProbeLog(@"crane", [NSString stringWithFormat:@"#%d %@",
        n, message ?: @""]);
}
static void B5CSliderLog(NSString *message) {
    static volatile int seq;
    int n = __sync_add_and_fetch(&seq, 1);
    SBXProbeLog(@"slider", [NSString stringWithFormat:@"#%d %@",
        n, message ?: @""]);
}

#pragma mark - 通用工具

static BOOL B5CIsSB(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL B5CIsSafari(void) {
    return [MMBundleID() isEqualToString:@"com.apple.mobilesafari"];
}
// 返回类型校验:标量/结构体返回值绝不当 id 读。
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
static id B5CMsgId(id obj, SEL sel) {
    if (!obj || B5CReturnType(obj, sel) != '@') return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return nil; }
}
static id B5CMsgId1(id obj, SEL sel, id arg) {
    if (!obj || B5CReturnType(obj, sel) != '@') return nil;
    @try { return ((id (*)(id, SEL, id))objc_msgSend)(obj, sel, arg); }
    @catch (__unused NSException *e) { return nil; }
}
static BOOL B5CMsgBool(id obj, SEL sel) {
    char t = obj ? B5CReturnType(obj, sel) : 0;
    if (t != 'B' && t != 'c') return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (__unused NSException *e) { return NO; }
}
static BOOL B5CMsgBool1(id obj, SEL sel, id arg) {
    char t = obj ? B5CReturnType(obj, sel) : 0;
    if (t != 'B' && t != 'c') return NO;
    @try { return ((BOOL (*)(id, SEL, id))objc_msgSend)(obj, sel, arg); }
    @catch (__unused NSException *e) { return NO; }
}
static NSString *B5CStr(id obj) {
    return ([obj isKindOfClass:[NSString class]] &&
            [(NSString *)obj length]) ? obj : nil;
}
// jbroot 前缀(dladdr 推导),无则 nil。
static NSString *B5CJBRoot(void) {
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
                return [imagePath substringToIndex:slash.location];
        }
    }
    return nil;
}
static NSArray<NSString *> *B5CCranePendingPaths(void);
// jbroot 候选:jbroot 前缀、/var/jb、原路径,取第一个存在的。
static NSString *B5CExistingPath(NSString *posixPath) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *root = B5CJBRoot();
    if (root) [candidates addObject:[root stringByAppendingString:posixPath]];
    [candidates addObject:[@"/var/jb" stringByAppendingString:posixPath]];
    [candidates addObject:posixPath];
    for (NSString *path in candidates)
        if (access(path.UTF8String, F_OK) == 0) return path;
    return nil;
}
// spawn:argv[0] 按原包字面路径,wait=YES 时 waitpid(pid,NULL,4)
// (原 CC bundle 即如此);工具不存在返回 NO。
static BOOL B5CSpawnWait(NSString *posixPath,
                         NSArray<NSString *> *args, BOOL wait) {
    NSString *path = B5CExistingPath(posixPath);
    if (!path || !args.count) return NO;
    char **argv = calloc(args.count + 1, sizeof(char *));
    if (!argv) return NO;
    for (NSUInteger i = 0; i < args.count; i++)
        argv[i] = (char *)args[i].UTF8String;
    pid_t pid = 0;
    int rc = posix_spawn(&pid, path.UTF8String, NULL, NULL, argv, NULL);
    free(argv);
    if (rc != 0) return NO;
    if (wait && pid > 0) {
        int status = 0;
        waitpid(pid, &status, 4);
    }
    return YES;
}
static BOOL B5CSpawn(NSString *p, NSArray<NSString *> *a) {
    return B5CSpawnWait(p, a, NO);
}
// 写 com.systembox 单键(域+偏好文件合并)并 post prefschanged,
// 供 Crane 面板下滑开关与设置页同步。文件候选同门控扫描思路。
static void B5CWriteSystemBoxPref(NSString *key, id value) {
    CFPreferencesSetValue((__bridge CFStringRef)key,
        (__bridge CFPropertyListRef)value, CFSTR("com.systembox"),
        CFSTR("mobile"), kCFPreferencesAnyHost);
    CFPreferencesSynchronize(CFSTR("com.systembox"), CFSTR("mobile"),
                             kCFPreferencesAnyHost);
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *root = B5CJBRoot();
    if (root) [paths addObject:[root stringByAppendingString:
        @"/var/mobile/Library/Preferences/com.systembox.plist"]];
    [paths addObject:@"/var/jb/var/mobile/Library/Preferences/"
                     @"com.systembox.plist"];
    [paths addObject:@"/var/mobile/Library/Preferences/com.systembox.plist"];
    for (NSString *path in paths) {
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        id parsed = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([parsed isKindOfClass:[NSDictionary class]])
            [dict addEntriesFromDictionary:parsed];
        if (!parsed && ![path isEqualToString:paths.lastObject] &&
            access(path.stringByDeletingLastPathComponent.UTF8String,
                   F_OK) != 0)
            continue;
        dict[key] = value;
        NSData *data = [NSPropertyListSerialization
            dataWithPropertyList:dict
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        if (data && [data writeToFile:path atomically:YES]) break;
    }
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.systembox.prefschanged"), NULL, NULL, YES);
    MMGateReload();
}

#pragma mark - 1. CraneSwitch(SpringBoard)
// 原包:ctor 校验 processName==SpringBoard 后 MSHookMessageEx 钩
// SBIconView didMoveToWindow(唯一钩子)。每图标只挂下滑
// CRDIconSwipeGestureRecognizer(direction 8,associated object
// retain;上滑已按用户要求删除),canPrevent/canBePrevented 与祖先 requireGestureRecognizer
// ToFail 防分页/滚动吃滑动。shouldBegin:window 非空、方向一致、
// iconView isEditing/isInEditingMode 均否、bundleID 非空、
// CraneManager supported 且在 non-default 列表且容器数>0。
// 触发:轻震动+图标快照+自定义 blur card 面板(容器列表/当前容器
// checkmark+detail/设置一开关(向下滑动图标)),点选 dismiss 后
// setActiveContainerIdentifier:...usingBiometricsIfNeededWithSuccess
// Handler:,成功后 reload+380ms 后 icon delegate
// iconTapped:/SBSLaunch/LSApplicationWorkspace 打开;另有 650ms 兜底(活跃容器已是目标则视为成功)。合并差异:偏好
// 映射 SystemBox 键,面板开关写回并 post prefschanged;默认关时
// 不挂/摘除手势(requireFail 关系随手势摘除失效)。

// 切换后自动打开:面板/设置页开关加回,默认开(MMOn 缺键=开)。
static BOOL B5CCraneAutoLaunch(void) { return MMOn(kB5CCraneAutoLaunch); }
static id B5CCraneManager(void) {
    Class cls = objc_getClass("CraneManager");
    if (!cls) { // 原版硬链 libcrane;合并版动态加载候选路径
        NSString *lib = B5CExistingPath(@"/usr/lib/libcrane.dylib");
        if (lib) dlopen(lib.UTF8String, RTLD_LAZY);
        cls = objc_getClass("CraneManager");
    }
    if (!cls || ![cls respondsToSelector:
            NSSelectorFromString(@"sharedManager")])
        return nil;
    return B5CMsgId(cls, NSSelectorFromString(@"sharedManager"));
}
static NSString *B5CBundleIDForIconView(UIView *iconView) {
    id icon = B5CMsgId(iconView, NSSelectorFromString(@"icon"));
    if (!icon) return nil;
    for (NSString *name in @[@"applicationBundleID",
                             @"applicationBundleIdentifier",
                             @"applicationBundleIdentifierForShortcuts",
                             @"bundleIdentifier"]) {
        NSString *bid = B5CStr(B5CMsgId(icon,
            NSSelectorFromString(name)));
        if (bid) return bid;
    }
    return nil;
}
// 合格才返回容器数组,否则 nil(原版每次现查,不缓存)。
static NSArray *B5CCraneContainers(NSString *bid, id *managerOut) {
    if (managerOut) *managerOut = nil;
    if (!bid.length) return nil;
    id mgr = B5CCraneManager();
    if (!mgr) return nil;
    id nonDefault = B5CMsgId(mgr, NSSelectorFromString(
        @"identfiersOfApplicationsThatHaveNonDefaultContainers"));
    if (!B5CMsgBool1(mgr,
            NSSelectorFromString(@"isApplicationSupportedByCrane:"), bid))
        return nil;
    if (![nonDefault respondsToSelector:@selector(containsObject:)] ||
        ![nonDefault containsObject:bid])
        return nil;
    id containers = B5CMsgId1(mgr, NSSelectorFromString(
        @"containerIdentifiersOfApplicationWithIdentifier:"), bid);
    if (![containers respondsToSelector:@selector(count)] ||
        [containers count] == 0)
        return nil;
    if (managerOut) *managerOut = mgr;
    return containers;
}
static BOOL B5CGesturePredicate(UIGestureRecognizer *other,
                                UIGestureRecognizer *ours) {
    if ([other isKindOfClass:[UIPanGestureRecognizer class]] ||
        other == ours)
        return NO;
    if (!ours.view || !other.view) return NO;
    if (ours.view == other.view) return YES;
    return [ours.view isDescendantOfView:other.view];
}

@interface SBXCraneSwipeGesture : UISwipeGestureRecognizer
- (void)updateEnabled;
@end
@implementation SBXCraneSwipeGesture
- (void)setDirection:(UISwipeGestureRecognizerDirection)direction {
    [super setDirection:direction];
    [self updateEnabled];
}
- (void)updateEnabled {
    self.enabled = MMOnDefaultOff(kB5CCrane) &&
        self.direction == UISwipeGestureRecognizerDirectionDown;
}
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other {
    if (B5CGesturePredicate(other, self)) return YES;
    return [super canPreventGestureRecognizer:other];
}
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other {
    if (B5CGesturePredicate(other, self)) return NO;
    return [super canBePreventedByGestureRecognizer:other];
}
@end

@class SBXCranePickerView;
@interface SBXCraneHandler : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)sharedHandler;
- (void)handleSwipe:(UISwipeGestureRecognizer *)recognizer;
@end

@interface SBXCranePickerView : UIView
    <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *applicationName;
@property (nonatomic, copy) NSArray *containerIdentifiers;
@property (nonatomic, copy) NSString *activeContainerIdentifier;
@property (nonatomic, strong) UIImage *applicationIcon;
@property (nonatomic, weak) UIView *sourceIconView;
+ (void)presentFromIconView:(UIView *)iconView bundleID:(NSString *)bid
                    appIcon:(UIImage *)appIcon;
- (void)dismissAnimated:(BOOL)animated;
@end

static __weak SBXCranePickerView *b5cCranePicker;

@implementation SBXCraneHandler
+ (instancetype)sharedHandler {
    static SBXCraneHandler *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[SBXCraneHandler alloc] init]; });
    return shared;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)other {
    return NO;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (!MMOnDefaultOff(kB5CCrane)) return NO;
    UIView *iconView = recognizer.view;
    if (!iconView.window) return NO;
    if (![recognizer isKindOfClass:[UISwipeGestureRecognizer class]])
        return NO;
    if (((UISwipeGestureRecognizer *)recognizer).direction !=
        UISwipeGestureRecognizerDirectionDown)
        return NO;
    for (NSString *name in @[@"isEditing", @"isInEditingMode"])
        if (B5CMsgBool(iconView, NSSelectorFromString(name))) return NO;
    return B5CCraneContainers(B5CBundleIDForIconView(iconView),
                              NULL) != nil;
}
- (void)handleSwipe:(UISwipeGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateRecognized) return;
    UIView *iconView = recognizer.view;
    NSString *bid = B5CBundleIDForIconView(iconView);
    if (!bid.length) return;
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    UIImage *appIcon = nil;
    id snapshot = B5CMsgId(iconView,
        NSSelectorFromString(@"iconImageSnapshot"));
    if ([snapshot isKindOfClass:[UIImage class]]) {
        appIcon = snapshot;
    } else {
        UIView *target = nil;
        for (NSString *name in @[@"currentImageView", @"iconImageView",
                                 @"displayedIconImageView",
                                 @"_iconImageView"]) {
            id view = B5CMsgId(iconView, NSSelectorFromString(name));
            if ([view isKindOfClass:[UIView class]]) {
                target = view; break;
            }
        }
        if (!target) target = [self findIconImageViewIn:iconView];
        if (target && !CGRectIsEmpty(target.bounds)) {
            UIGraphicsImageRendererFormat *format =
                [UIGraphicsImageRendererFormat preferredFormat];
            format.opaque = NO;
            UIGraphicsImageRenderer *renderer =
                [[UIGraphicsImageRenderer alloc]
                    initWithSize:target.bounds.size format:format];
            appIcon = [renderer imageWithActions:
                ^(UIGraphicsImageRendererContext *ctx) {
                if (![target drawViewHierarchyInRect:target.bounds
                                  afterScreenUpdates:NO])
                    [target.layer renderInContext:ctx.CGContext];
            }];
        }
    }
    [SBXCranePickerView presentFromIconView:iconView bundleID:bid
                                    appIcon:appIcon];
}
- (UIView *)findIconImageViewIn:(UIView *)view {
    for (UIView *sub in view.subviews) {
        if ([NSStringFromClass([sub class])
                localizedCaseInsensitiveContainsString:@"IconImageView"] &&
            sub.bounds.size.width > 20 && sub.bounds.size.height > 20)
            return sub;
        UIView *found = [self findIconImageViewIn:sub];
        if (found) return found;
    }
    return nil;
}
@end

static void B5CCraneLaunch(NSString *bid, UIView *iconView) {
    if (iconView && iconView.window &&
        [iconView respondsToSelector:NSSelectorFromString(@"delegate")]) {
        id delegate = B5CMsgId(iconView,
            NSSelectorFromString(@"delegate"));
        SEL tapSel = NSSelectorFromString(@"iconTapped:");
        if (delegate && [delegate respondsToSelector:tapSel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(delegate, tapSel,
                                                      iconView);
                return;
            } @catch (__unused NSException *e) {}
        }
    }
    typedef int (*SBSLaunchFn)(CFStringRef, BOOL);
    SBSLaunchFn launch = (SBSLaunchFn)dlsym(RTLD_DEFAULT,
        "SBSLaunchApplicationWithIdentifier");
    if (launch) { launch((__bridge CFStringRef)bid, NO); return; }
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (cls && [cls respondsToSelector:defaultSel]) {
        id workspace = ((id (*)(id, SEL))objc_msgSend)(cls, defaultSel);
        if (workspace && [workspace respondsToSelector:openSel])
            ((void (*)(id, SEL, id))objc_msgSend)(workspace, openSel, bid);
    }
}

@interface SBXCranePickerView ()
@property (nonatomic, strong) UIVisualEffectView *cardView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIView *settingsView;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UISwitch *swipeDownSwitch;
@property (nonatomic, strong) UISwitch *autoLaunchSwitch;
@property (nonatomic, strong) NSLayoutConstraint *contentHeightConstraint;
@property (nonatomic, assign) double listHeight;
@property (nonatomic, assign) BOOL isSwitching;
@property (nonatomic, assign) BOOL isShowingSettings;
@end

static void B5CRefreshCraneGestures(void);
@implementation SBXCranePickerView
+ (void)presentFromIconView:(UIView *)iconView bundleID:(NSString *)bid
                    appIcon:(UIImage *)appIcon {
    NSAssert([NSThread isMainThread], @"main thread only");
    if (!MMOnDefaultOff(kB5CCrane) || !iconView.window) return;
    id mgr = nil;
    NSArray *containers = B5CCraneContainers(bid, &mgr);
    if (!containers || !mgr) return;
    [b5cCranePicker dismissAnimated:NO];
    SBXCranePickerView *picker = [[SBXCranePickerView alloc]
        initWithFrame:iconView.window.bounds];
    picker.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                              UIViewAutoresizingFlexibleHeight;
    picker.bundleID = bid;
    picker.sourceIconView = iconView;
    if (appIcon) {
        UIGraphicsImageRendererFormat *format =
            [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
            initWithSize:CGSizeMake(40, 40) format:format];
        picker.applicationIcon = [renderer imageWithActions:
            ^(UIGraphicsImageRendererContext *ctx) {
            [appIcon drawInRect:CGRectMake(0, 0, 40, 40)];
        }];
    }
    picker.containerIdentifiers = containers;
    picker.activeContainerIdentifier = B5CStr(B5CMsgId1(mgr,
        NSSelectorFromString(
            @"activeContainerIdentifierForApplicationWithIdentifier:"),
        bid));
    picker.applicationName = B5CStr(B5CMsgId1(mgr,
        NSSelectorFromString(@"displayNameForApplicationWithIdentifier:"),
        bid)) ?: bid;
    [picker buildInterface];
    b5cCranePicker = picker;
    [iconView.window addSubview:picker];
    [picker presentAnimated];
}
- (UISwitch *)addSettingsRowWithTitle:(NSString *)title
                                index:(NSUInteger)index
                               action:(SEL)action {
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    label.textColor = [UIColor labelColor];
    label.numberOfLines = 1;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.8;
    [self.settingsView addSubview:label];
    UISwitch *sw = [[UISwitch alloc] init];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    [sw addTarget:self action:action
        forControlEvents:UIControlEventValueChanged];
    [self.settingsView addSubview:sw];
    CGFloat centerY = (index + 0.5) * 52 + 8;
    [NSLayoutConstraint activateConstraints:@[
        [sw.trailingAnchor constraintEqualToAnchor:
            self.settingsView.trailingAnchor constant:-20],
        [sw.centerYAnchor constraintEqualToAnchor:
            self.settingsView.topAnchor constant:centerY],
        [label.leadingAnchor constraintEqualToAnchor:
            self.settingsView.leadingAnchor constant:20],
        [label.centerYAnchor constraintEqualToAnchor:sw.centerYAnchor],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:
            sw.leadingAnchor constant:-16],
    ]];
    return sw;
}
- (void)buildInterface {
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0];
    UIControl *backdrop = [[UIControl alloc] initWithFrame:self.bounds];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                UIViewAutoresizingFlexibleHeight;
    [backdrop addTarget:self action:@selector(backdropTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:backdrop];
    UIVisualEffectView *card = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect
            effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 24;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    self.cardView = card;
    [self addSubview:card];
    UIView *content = card.contentView;
    UIView *grabber = [[UIView alloc] init];
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    grabber.backgroundColor = [UIColor tertiaryLabelColor];
    grabber.layer.cornerRadius = 2.5;
    [content addSubview:grabber];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = self.applicationName;
    title.font = [UIFont preferredFontForTextStyle:
        UIFontTextStyleHeadline];
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 1;
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.75;
    self.titleLabel = title;
    [content addSubview:title];
    UIButton *settings = [UIButton buttonWithType:UIButtonTypeSystem];
    settings.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
        configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
    [settings setImage:[UIImage systemImageNamed:@"gearshape"
                               withConfiguration:config]
              forState:UIControlStateNormal];
    settings.tintColor = [UIColor secondaryLabelColor];
    settings.accessibilityLabel = @"设置";
    [settings addTarget:self action:@selector(settingsButtonTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    self.settingsButton = settings;
    [content addSubview:settings];
    UITableView *table = [[UITableView alloc]
        initWithFrame:CGRectZero style:UITableViewStylePlain];
    table.translatesAutoresizingMaskIntoConstraints = NO;
    table.backgroundColor = [UIColor clearColor];
    // 容器间分隔线
    table.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    table.separatorInset = UIEdgeInsetsMake(0, 76, 0, 16);
    table.separatorColor = [UIColor separatorColor];
    table.rowHeight = 62;
    table.dataSource = self;
    table.delegate = self;
    BOOL many = self.containerIdentifiers.count > 6;
    table.alwaysBounceVertical = many;
    table.showsVerticalScrollIndicator = many;
    table.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tableView = table;
    [content addSubview:table];
    UIView *settingsView = [[UIView alloc] init];
    settingsView.translatesAutoresizingMaskIntoConstraints = NO;
    settingsView.hidden = YES;
    self.settingsView = settingsView;
    [content addSubview:settingsView];
    self.swipeDownSwitch = [self addSettingsRowWithTitle:@"向下滑动图标"
        index:0 action:@selector(swipeDownSwitchChanged:)];
    self.autoLaunchSwitch = [self
        addSettingsRowWithTitle:@"切换后自动打开应用"
        index:1 action:@selector(autoLaunchSwitchChanged:)];
    [self reloadSettingsSwitchesAnimated:NO];
    self.listHeight = fmin(self.containerIdentifiers.count *
                           table.rowHeight, 400);
    self.contentHeightConstraint =
        [table.heightAnchor constraintEqualToConstant:self.listHeight];
    NSLayoutConstraint *cardWidth = [card.widthAnchor
        constraintEqualToAnchor:self.safeAreaLayoutGuide.widthAnchor
                       constant:-24];
    cardWidth.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        cardWidth,
        [card.centerXAnchor constraintEqualToAnchor:
            self.safeAreaLayoutGuide.centerXAnchor],
        [card.leadingAnchor constraintGreaterThanOrEqualToAnchor:
            self.safeAreaLayoutGuide.leadingAnchor constant:12],
        [card.trailingAnchor constraintLessThanOrEqualToAnchor:
            self.safeAreaLayoutGuide.trailingAnchor constant:-12],
        [card.bottomAnchor constraintEqualToAnchor:
            self.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [card.widthAnchor constraintLessThanOrEqualToConstant:520],
        [grabber.topAnchor constraintEqualToAnchor:content.topAnchor
                                          constant:8],
        [grabber.centerXAnchor constraintEqualToAnchor:
            content.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:36],
        [grabber.heightAnchor constraintEqualToConstant:5],
        [title.topAnchor constraintEqualToAnchor:grabber.bottomAnchor
                                        constant:11],
        [title.leadingAnchor constraintEqualToAnchor:content.leadingAnchor
                                            constant:52],
        [title.trailingAnchor constraintEqualToAnchor:
            content.trailingAnchor constant:-52],
        [title.heightAnchor constraintEqualToConstant:28],
        [settings.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [settings.leadingAnchor constraintEqualToAnchor:
            content.leadingAnchor constant:14],
        [settings.widthAnchor constraintEqualToConstant:36],
        [settings.heightAnchor constraintEqualToConstant:36],
        [table.topAnchor constraintEqualToAnchor:title.bottomAnchor
                                        constant:10],
        [table.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [table.trailingAnchor constraintEqualToAnchor:
            content.trailingAnchor],
        [table.bottomAnchor constraintEqualToAnchor:content.bottomAnchor
                                           constant:-8],
        self.contentHeightConstraint,
        [settingsView.topAnchor constraintEqualToAnchor:table.topAnchor],
        [settingsView.leadingAnchor constraintEqualToAnchor:
            table.leadingAnchor],
        [settingsView.trailingAnchor constraintEqualToAnchor:
            table.trailingAnchor],
        [settingsView.bottomAnchor constraintEqualToAnchor:
            table.bottomAnchor],
    ]];
}
- (void)reloadSettingsSwitchesAnimated:(BOOL)animated {
    [self.swipeDownSwitch setOn:MMOnDefaultOff(kB5CCrane)
                       animated:animated];
    [self.autoLaunchSwitch setOn:B5CCraneAutoLaunch()
                        animated:animated];
}
- (void)presentAnimated {
    [self layoutIfNeeded];
    self.cardView.transform = CGAffineTransformMakeTranslation(0,
        CGRectGetHeight(self.cardView.bounds) + 24);
    [UIView animateWithDuration:0.32 delay:0
        usingSpringWithDamping:0.88 initialSpringVelocity:0.5
        options:UIViewAnimationOptionCurveEaseOut |
                UIViewAnimationOptionBeginFromCurrentState
        animations:^{
            self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.34];
            self.cardView.transform = CGAffineTransformIdentity;
        } completion:nil];
}
- (void)dismissAnimated:(BOOL)animated {
    if (!self.superview) return;
    void (^finish)(BOOL) = ^(__unused BOOL done) {
        [self removeFromSuperview];
        if (b5cCranePicker == self) b5cCranePicker = nil;
    };
    if (!animated) { finish(YES); return; }
    [UIView animateWithDuration:0.22 animations:^{
        self.backgroundColor = [UIColor colorWithWhite:0 alpha:0];
        self.cardView.transform = CGAffineTransformMakeTranslation(0,
            CGRectGetHeight(self.cardView.bounds) + 24);
    } completion:finish];
}
- (void)backdropTapped:(id)sender {
    if (self.isSwitching) return;
    [self dismissAnimated:YES];
}
- (void)settingsButtonTapped:(id)sender {
    if (self.isSwitching) return;
    self.isShowingSettings = !self.isShowingSettings;
    self.titleLabel.text = self.isShowingSettings
        ? @"设置" : self.applicationName;
    self.tableView.hidden = self.isShowingSettings;
    self.settingsView.hidden = !self.isShowingSettings;
    [self reloadSettingsSwitchesAnimated:NO];
    self.contentHeightConstraint.constant =
        self.isShowingSettings ? 120 : self.listHeight;
    [UIView animateWithDuration:0.25 delay:0
        usingSpringWithDamping:0.9 initialSpringVelocity:0.3
        options:UIViewAnimationOptionCurveEaseOut
        animations:^{ [self layoutIfNeeded]; } completion:nil];
}
- (void)swipeDownSwitchChanged:(UISwitch *)sender {
    B5CWriteSystemBoxPref(kB5CCrane, @(sender.isOn));
    B5CRefreshCraneGestures();
}
- (void)autoLaunchSwitchChanged:(UISwitch *)sender {
    B5CWriteSystemBoxPref(kB5CCraneAutoLaunch, @(sender.isOn));
}
- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.containerIdentifiers.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
    cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"CRDContainerCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
            reuseIdentifier:@"CRDContainerCell"];
        cell.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.font = [UIFont preferredFontForTextStyle:
            UIFontTextStyleBody];
        cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:
            UIFontTextStyleCaption1];
        cell.imageView.layer.cornerRadius = 10;
        cell.imageView.layer.cornerCurve = kCACornerCurveContinuous;
        cell.imageView.clipsToBounds = YES;
    }
    NSString *containerID = self.containerIdentifiers[indexPath.row];
    id mgr = B5CCraneManager();
    NSString *name = nil;
    SEL nameSel = NSSelectorFromString(
        @"displayNameForContainerWithIdentifier:"
         "ofApplicationWithIdentifier:shouldUseShortVersion:");
    if (mgr && [mgr respondsToSelector:nameSel]) {
        @try {
            name = B5CStr(((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(
                mgr, nameSel, containerID, self.bundleID, YES));
        } @catch (__unused NSException *e) { name = nil; }
    }
    cell.textLabel.text = name.length ? name : containerID;
    cell.imageView.image = self.applicationIcon;
    BOOL active = [containerID isEqualToString:
        self.activeContainerIdentifier];
    cell.accessoryType = active
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    cell.detailTextLabel.text = active ? @"当前容器" : nil;
    cell.userInteractionEnabled = !self.isSwitching;
    cell.textLabel.enabled = !self.isSwitching;
    return cell;
}
// 左滑删除容器(libcrane deleteContainerWithIdentifier:
// forApplicationWithIdentifier:),当前容器不删。
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:
        (NSIndexPath *)indexPath {
    if (self.isSwitching) return nil;
    NSString *containerID = self.containerIdentifiers[indexPath.row];
    if ([containerID isEqualToString:self.activeContainerIdentifier])
        return nil;
    __weak __typeof(self) weakSelf = self;
    UIContextualAction *del = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"删除"
        handler:^(__unused UIContextualAction *action,
                  __unused UIView *source,
                  void (^completion)(BOOL)) {
            __strong __typeof(weakSelf) self = weakSelf;
            if (!self) { completion(NO); return; }
            id mgr = B5CCraneManager();
            SEL sel = NSSelectorFromString(
                @"deleteContainerWithIdentifier:"
                 "forApplicationWithIdentifier:");
            if (!mgr || ![mgr respondsToSelector:sel]) {
                completion(NO);
                return;
            }
            @try {
                ((void (*)(id, SEL, id, id))objc_msgSend)(
                    mgr, sel, containerID, self.bundleID);
            } @catch (__unused NSException *e) {
                completion(NO);
                return;
            }
            NSMutableArray *ids =
                [self.containerIdentifiers mutableCopy];
            [ids removeObject:containerID];
            self.containerIdentifiers = ids;
            self.listHeight = fmin(ids.count * tableView.rowHeight, 400);
            if (!self.isShowingSettings)
                self.contentHeightConstraint.constant = self.listHeight;
            [tableView deleteRowsAtIndexPaths:@[indexPath]
                             withRowAnimation:
                                 UITableViewRowAnimationAutomatic];
            completion(YES);
        }];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[del]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
// 右滑进 Crane 该应用设置页(截图页):打开设置 Crane 面板。
// 面板内齿轮设置两开关保留不变。
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    leadingSwipeActionsConfigurationForRowAtIndexPath:
        (NSIndexPath *)indexPath {
    if (self.isSwitching) return nil;
    __weak __typeof(self) weakSelf = self;
    UIContextualAction *settings = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
        title:@"设置"
        handler:^(__unused UIContextualAction *action,
                  __unused UIView *source,
                  void (^completion)(BOOL)) {
            __strong __typeof(weakSelf) self = weakSelf;
            if (self) {
                NSString *bid = self.bundleID ?: @"";
                [self dismissAnimated:YES];
                // 写pending(独立域避prune)+通知+拉起设置,
                // Preferences进程内程序化导航到该应用页
                CFPreferencesSetAppValue(CFSTR("pendingBundleID"),
                    (__bridge CFStringRef)bid,
                    CFSTR("com.systembox.pending"));
                CFPreferencesSetAppValue(CFSTR("pendingTime"),
                    (__bridge CFNumberRef)@([NSDate date]
                        .timeIntervalSince1970),
                    CFSTR("com.systembox.pending"));
                CFPreferencesAppSynchronize(
                    CFSTR("com.systembox.pending"));
                // 文件双写:SB 写 CFPreferences 域可能落空,
                // Preferences 读不到 pending 就永不导航。
                NSDictionary *pending = @{
                    @"pendingBundleID": bid,
                    @"pendingTime": @([NSDate date]
                        .timeIntervalSince1970)};
                for (NSString *path in B5CCranePendingPaths()) {
                    BOOL wrote = [pending writeToFile:path atomically:YES];
                    B5CCraneLog([NSString stringWithFormat:@"pending write %@ ok=%d bid=%@", path, wrote, bid]);
                }
                CFNotificationCenterPostNotification(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    CFSTR("com.systembox.crane.openAppSettings"),
                    NULL, NULL, YES);
                UIApplication *app = [UIApplication sharedApplication];
                SEL launchSel = @selector(
                    launchApplicationWithIdentifier:suspended:);
                if ([app respondsToSelector:launchSel])
                    ((BOOL (*)(id, SEL, NSString *, BOOL))objc_msgSend)(
                        app, launchSel, @"com.apple.Preferences", NO);
            }
            completion(YES);
        }];
    settings.backgroundColor = [UIColor systemBlueColor];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration
            configurationWithActions:@[settings]];
    config.performsFirstActionWithFullSwipe = YES;
    return config;
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.isSwitching) return;
    NSString *containerID = self.containerIdentifiers[indexPath.row];
    id mgr = B5CCraneManager();
    if (!mgr) { [self dismissAnimated:YES]; return; }
    self.isSwitching = YES;
    self.tableView.userInteractionEnabled = NO;
    NSString *bid = [self.bundleID copy];
    BOOL autoLaunch = B5CCraneAutoLaunch();
    __weak UIView *weakIcon = self.sourceIconView;
    [self dismissAnimated:YES];
    __block BOOL done = NO;
    void (^successHandler)(BOOL) = ^(BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!success || !autoLaunch || done) return;
            done = YES;
            id manager = B5CCraneManager();
            SEL reloadSel = NSSelectorFromString(
                @"reloadApplicationWithIdentifier:");
            if (manager && [manager respondsToSelector:reloadSel])
                ((void (*)(id, SEL, id))objc_msgSend)(manager, reloadSel,
                                                      bid);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.38 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    B5CCraneLaunch(bid, weakIcon);
                });
        });
    };
    SEL bioSel = NSSelectorFromString(
        @"setActiveContainerIdentifier:forApplicationWithIdentifier:"
         "usingBiometricsIfNeededWithSuccessHandler:");
    if ([mgr respondsToSelector:bioSel])
        ((void (*)(id, SEL, id, id, id))objc_msgSend)(
            mgr, bioSel, containerID, bid, successHandler);
    if (autoLaunch) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.65 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                id manager = B5CCraneManager();
                NSString *active = B5CStr(B5CMsgId1(manager,
                    NSSelectorFromString(
                        @"activeContainerIdentifierForApplicationWith"
                         "Identifier:"), bid));
                if ([active isEqualToString:containerID])
                    successHandler(YES);
            });
    }
}
@end

static IMP b5cOrigIconDidMoveToWindow;
static char kB5CCraneDownKey;
static NSHashTable<UIView *> *b5cIconViews;

static void B5CRequireFailAncestors(UIGestureRecognizer *ours) {
    for (UIView *view = ours.view.superview; view;
         view = view.superview)
        for (UIGestureRecognizer *other in view.gestureRecognizers)
            if (B5CGesturePredicate(other, ours))
                [other requireGestureRecognizerToFail:ours];
}
static void B5CEnsureCraneGesture(UIView *iconView,
                                  UISwipeGestureRecognizerDirection dir,
                                  const void *key) {
    if (objc_getAssociatedObject(iconView, key)) return;
    SBXCraneSwipeGesture *gesture = [[SBXCraneSwipeGesture alloc]
        initWithTarget:[SBXCraneHandler sharedHandler]
                action:@selector(handleSwipe:)];
    gesture.direction = dir;
    gesture.numberOfTouchesRequired = 1;
    gesture.cancelsTouchesInView = YES;
    gesture.delegate = [SBXCraneHandler sharedHandler];
    [iconView addGestureRecognizer:gesture];
    objc_setAssociatedObject(iconView, key, gesture,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void B5CDetachCraneGestures(UIView *iconView) {
    for (NSValue *keyValue in
         @[[NSValue valueWithPointer:&kB5CCraneDownKey]]) {
        const void *key = keyValue.pointerValue;
        UIGestureRecognizer *gesture =
            objc_getAssociatedObject(iconView, key);
        if (gesture) [iconView removeGestureRecognizer:gesture];
        objc_setAssociatedObject(iconView, key, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static void B5CAttachCraneGestures(UIView *iconView) {
    B5CEnsureCraneGesture(iconView,
        UISwipeGestureRecognizerDirectionDown, &kB5CCraneDownKey);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!MMOnDefaultOff(kB5CCrane)) return;
        for (NSValue *keyValue in
             @[[NSValue valueWithPointer:&kB5CCraneDownKey]]) {
            UIGestureRecognizer *gesture = objc_getAssociatedObject(
                iconView, keyValue.pointerValue);
            if (gesture.view.window) B5CRequireFailAncestors(gesture);
        }
    });
}
static void B5CRefreshCraneGestures(void) {
    BOOL on = MMOnDefaultOff(kB5CCrane);
    for (UIView *iconView in b5cIconViews.allObjects) {
        if (on) {
            if (iconView.window) B5CAttachCraneGestures(iconView);
            SBXCraneSwipeGesture *gesture = objc_getAssociatedObject(
                iconView, &kB5CCraneDownKey);
            [gesture updateEnabled];
        } else {
            B5CDetachCraneGestures(iconView);
        }
    }
    if (!on) [b5cCranePicker dismissAnimated:NO];
}
static void B5CIconDidMoveToWindow(UIView *self, SEL _cmd) {
    if (b5cOrigIconDidMoveToWindow)
        ((void (*)(id, SEL))b5cOrigIconDidMoveToWindow)(self, _cmd);
    if (!self.window) return;
    if (!b5cIconViews)
        b5cIconViews = [NSHashTable weakObjectsHashTable];
    [b5cIconViews addObject:self];
    if (MMOnDefaultOff(kB5CCrane)) B5CAttachCraneGestures(self);
    else B5CDetachCraneGestures(self);
}
static void B5CInstallCrane(void) {
    Class cls = objc_getClass("SBIconView");
    if (cls)
        MMSwizzle(cls, @selector(didMoveToWindow),
                  (IMP)B5CIconDidMoveToWindow,
                  &b5cOrigIconDidMoveToWindow);
    B5CRefreshCraneGestures();
}

#pragma mark - 2. GitFari(仅 Safari,iOS<17.4)
// 原包 ctor:iOS>=17.4 直接返回;否则 MSHookMessageEx 钩 WKWebView
// initWithFrame:configuration:(唯一钩子,filter 仅 Safari)。hook
// 在 orig 前取 configuration.userContentController,dispatch_once
// 单例 WKUserScript(JS 原文 110725 字节含首行注释
// /* HelloGitFari.GitHub */,sha256 78fc841d…e966,injectionTime
// documentStart,forMainFrameOnly YES),userScripts 不含该单例才
// addUserScript:。合并差异:开关关时摘除本单例脚本(私有单删优先,
// 否则 removeAll 后加回他人脚本),已加载页面须刷新才消失。

static const char *kB5CGitFariJSB64 =
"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";
static const NSUInteger kB5CGitFariJSLength = 110699; // 不含首行注释

static NSString *B5CGitFariJS(void) {
    static NSString *js;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *b64 = [NSString stringWithUTF8String:kB5CGitFariJSB64];
        NSData *zipped = [[NSData alloc]
            initWithBase64EncodedString:b64
            options:NSDataBase64DecodingIgnoreUnknownCharacters];
        NSData *raw = nil;
        SEL decompressSel =
            NSSelectorFromString(@"decompressedDataUsingAlgorithm:error:");
        if (zipped && [zipped respondsToSelector:decompressSel]) {
            @try {
                raw = ((id (*)(id, SEL, NSInteger, NSError **))objc_msgSend)(
                    zipped, decompressSel, 3, NULL);
            } @catch (__unused NSException *e) { raw = nil; }
        }
        if (raw.length != kB5CGitFariJSLength && zipped.length > 6) {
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
            raw = out == kB5CGitFariJSLength ? buf : nil;
        }
        if (raw.length == kB5CGitFariJSLength) {
            NSString *decoded = [[NSString alloc] initWithData:raw
                encoding:NSUTF8StringEncoding];
            if ([decoded containsString:@"github.com"])
                js = [@"/* HelloGitFari.GitHub */\n"
                    stringByAppendingString:decoded];
        }
    });
    return js;
}
static id B5CGitFariScript(void) {
    static id script;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *js = B5CGitFariJS();
        Class cls = objc_getClass("WKUserScript");
        if (!js.length || !cls) return;
        @try {
            script = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(
                [cls alloc],
                NSSelectorFromString(
                    @"initWithSource:injectionTime:forMainFrameOnly:"),
                js, 0, YES);
        } @catch (__unused NSException *e) { script = nil; }
    });
    return script;
}
static IMP b5cOrigWKInit;
static id B5CWKInit(id self, SEL _cmd, CGRect frame, id configuration) {
    id controller = B5CMsgId(configuration,
        NSSelectorFromString(@"userContentController"));
    id script = B5CGitFariScript();
    if (controller && script) {
        id scripts = B5CMsgId(controller,
            NSSelectorFromString(@"userScripts"));
        BOOL contained = [scripts respondsToSelector:
            @selector(containsObject:)] && [scripts containsObject:script];
        if (MMOnDefaultOff(kB5CGitFari)) {
            if (!contained) {
                SEL addSel = NSSelectorFromString(@"addUserScript:");
                if ([controller respondsToSelector:addSel])
                    @try {
                        ((void (*)(id, SEL, id))objc_msgSend)(
                            controller, addSel, script);
                    } @catch (__unused NSException *e) {}
            }
        } else if (contained) {
            BOOL removed = NO;
            for (NSString *name in @[@"removeUserScript:",
                                     @"_removeUserScript:"]) {
                SEL sel = NSSelectorFromString(name);
                if (![controller respondsToSelector:sel]) continue;
                @try {
                    ((void (*)(id, SEL, id))objc_msgSend)(
                        controller, sel, script);
                    removed = YES;
                } @catch (__unused NSException *e) {}
                if (removed) break;
            }
            if (!removed && [scripts isKindOfClass:[NSArray class]]) {
                SEL removeAllSel =
                    NSSelectorFromString(@"removeAllUserScripts");
                SEL addSel = NSSelectorFromString(@"addUserScript:");
                if ([controller respondsToSelector:removeAllSel] &&
                    [controller respondsToSelector:addSel]) {
                    @try {
                        ((void (*)(id, SEL))objc_msgSend)(
                            controller, removeAllSel);
                        for (id other in scripts)
                            if (other != script)
                                ((void (*)(id, SEL, id))objc_msgSend)(
                                    controller, addSel, other);
                    } @catch (__unused NSException *e) {}
                }
            }
        }
    }
    if (b5cOrigWKInit)
        return ((id (*)(id, SEL, CGRect, id))b5cOrigWKInit)(
            self, _cmd, frame, configuration);
    return self;
}
static void B5CInstallGitFari(void) {
    NSOperatingSystemVersion v =
        [NSProcessInfo processInfo].operatingSystemVersion;
    if (v.majorVersion > 17 ||
        (v.majorVersion == 17 && v.minorVersion >= 4))
        return; // 原版 iOS>=17.4 不装钩子
    Class cls = objc_getClass("WKWebView");
    if (cls)
        MMSwizzle(cls, NSSelectorFromString(@"initWithFrame:configuration:"),
                  (IMP)B5CWKInit, &b5cOrigWKInit);
}

#pragma mark - 3. AnimationSpeed(SpringBoard)
// 原包无 dylib/钩子/filter/偏好键:postinst 把仅含
// UIAnimationDragCoefficient=0.58 的 plist 整文件 cp 覆盖真实
// rootfs 的 /var/Managed Preferences/mobile/com.apple.UIKit.plist,
// chown mobile:mobile、chmod 644、killall -9 cfprefsd;prerm 同法
// 写回 1.0(不删键)。合并版:开关开写系数(缺键 0.58,钳制
// 0.1~1.0),关且曾开启写回 1.0 对齐 prerm,从未开启不干预。
// 路径候选:plain /var/...(宿主 ccMute 同写法)、jbroot/rootfs/var/...
// 与 /.jbroot-*/rootfs/var/...(原脚本 rootfs 定位),存在的目录都写;
// 另写 CFPreferences com.apple.UIKit 两层兜底。只在值变化时写+kill。

static double b5cAnimLastWritten = 0;
static BOOL b5cAnimHasWritten = NO;
static BOOL b5cAnimEverEnabled = NO;

static NSArray<NSString *> *B5CAnimManagedPaths(void) {
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithObject:
        @"/var/Managed Preferences/mobile/com.apple.UIKit.plist"];
    NSString *root = B5CJBRoot();
    if (root)
        [paths addObject:[root stringByAppendingString:
            @"/rootfs/var/Managed Preferences/mobile/"
             "com.apple.UIKit.plist"]];
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:bundleDir error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *path = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:
                @"/rootfs/var/Managed Preferences/mobile/"
                 "com.apple.UIKit.plist"];
        if (![paths containsObject:path]) [paths addObject:path];
    }
    return paths;
}
static BOOL B5CAnimReadManaged(double *out) {
    for (NSString *path in B5CAnimManagedPaths()) {
        id parsed = [NSDictionary dictionaryWithContentsOfFile:path];
        id value = [parsed isKindOfClass:[NSDictionary class]]
            ? parsed[@"UIAnimationDragCoefficient"] : nil;
        if ([value respondsToSelector:@selector(doubleValue)]) {
            if (out) *out = [value doubleValue];
            return YES;
        }
    }
    return NO;
}
static void B5CAnimWriteManaged(double desired) {
    // 原版整文件覆盖(目标仅此一键);合并版保留其它键防误伤。
    for (NSString *path in B5CAnimManagedPaths()) {
        NSString *dir = path.stringByDeletingLastPathComponent;
        BOOL isPlain = [path hasPrefix:@"/var/Managed"];
        if (!isPlain && access(dir.UTF8String, F_OK) != 0) continue;
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        id parsed = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([parsed isKindOfClass:[NSDictionary class]])
            [dict addEntriesFromDictionary:parsed];
        dict[@"UIAnimationDragCoefficient"] = @(desired);
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
            withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *data = [NSPropertyListSerialization
            dataWithPropertyList:dict
            format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
        if (data && [data writeToFile:path atomically:YES])
            chmod(path.UTF8String, 0644);
    }
}
static BOOL B5CAnimSwitchKeyExists(void) {
    CFPropertyListRef value = CFPreferencesCopyValue(
        (__bridge CFStringRef)kB5CAnim, CFSTR("com.systembox"),
        CFSTR("mobile"), kCFPreferencesAnyHost);
    if (!value)
        value = CFPreferencesCopyAppValue(
            (__bridge CFStringRef)kB5CAnim, CFSTR("com.systembox"));
    if (value) CFRelease(value);
    return value != NULL;
}
static void B5CApplyAnimationSpeed(void) {
    if (!B5CIsSB()) return;
    BOOL on = MMOnDefaultOff(kB5CAnim);
    double desired;
    if (on) {
        b5cAnimEverEnabled = YES;
        desired = MMNumber(kB5CAnimCoeff);
        if (desired <= 0) desired = 0.58;
        desired = fmin(fmax(desired, 0.1), 1.0);
    } else {
        if (!b5cAnimEverEnabled && !B5CAnimSwitchKeyExists()) return;
        desired = 1.0; // 对齐 prerm 写回 1.0
    }
    double current = 0;
    BOOL exists = B5CAnimReadManaged(&current);
    if (exists && fabs(current - desired) < 1e-6 &&
        b5cAnimHasWritten && fabs(b5cAnimLastWritten - desired) < 1e-6)
        return;
    if (b5cAnimHasWritten && fabs(b5cAnimLastWritten - desired) < 1e-6)
        return;
    CFStringRef key = CFSTR("UIAnimationDragCoefficient");
    CFStringRef domain = CFSTR("com.apple.UIKit");
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberDoubleType,
                                        &desired);
    if (number) {
        CFPreferencesSetValue(key, number, domain, CFSTR("mobile"),
                              kCFPreferencesAnyHost);
        CFPreferencesSynchronize(domain, CFSTR("mobile"),
                                 kCFPreferencesAnyHost);
        CFPreferencesSetAppValue(key, number, domain);
        CFPreferencesAppSynchronize(domain);
        CFRelease(number);
    }
    B5CAnimWriteManaged(desired);
    b5cAnimLastWritten = desired;
    b5cAnimHasWritten = YES;
    B5CSpawn(@"/usr/bin/killall", @[@"/usr/bin/killall", @"-9",
                                    @"cfprefsd"]);
}

#pragma mark - 4. CCRespring + MenuSleep + Reverie(SpringBoard)
// CCRespring 原包:CCSupport bundle 磁贴(com.skypain.ccrespring,
// 1x1,expandOnTap=NO)。模块 CCRespring:CCUIToggleModule,init 建
// 菜单 VC 并 setModule:,iconGlyph/selectedIconGlyph 为 bundle 内
// icon/icon-selected 图(包内仅 icon@3x.png,selected 取不到为 nil),
// selectedColor=blue,isSelected 恒 NO,setSelected: 不看参数直接
// killall SpringBoard(不 waitpid)。菜单 VC:CCUIMenuModuleView
// Controller,init 设 glyph/selectedGlyph/blue/title=localize
// (CCRESPRING),viewWillAppear 只 super,preferredExpandedContent
// Width=CCUIDefaultExpandedContentModuleWidth,buttonTapped:=respring,
// shouldBeginTransition 调 populateActions 返回 YES,
// viewWillTransition animateAlongside 里 view setNeedsLayout+
// layoutIfNeeded。populateActions 依次 addAction:注销
// arrow.clockwise.circle(直执行)/重启 togglepower/关机
// power.circle/安全模式 exclamationmark.arrow.triangle.2.
// circlepath/软重启 power.dotted/重启用户空间
// arrow.counterclockwise.circle,后五项先确认弹窗(TIPSTITLE/
// TIPS%@/取消 style1/确认 style2 destructive,present 自
// keyWindow.rootViewController)。动作:respring/safeMode killall
// [-SEGV] SpringBoard、reboot/shutdown FBSystemService
// sharedInstance shutdownAndReboot:YES/NO、ldRestart /usr/bin/
// ldrestart、rebootUserspace launchctl reboot userspace;spawn
// 路径 jbroot 化、argv[0] 字面原路径、waitpid(pid,NULL,4)。
// MenuSleepInject:重试找菜单 VC 类(0.5s x40)钩 populateActions/
// viewWillAppear:/viewDidAppear:/viewDidDisappear:;确保休眠项
// (休眠/moon.zzz.fill,handler post lilliana.reverie.external,
// deliverImmediately)置顶:_menuItems/_visibleMenuItems 同步、
// arrangedSubviews 移顶、分隔线 unhide、preferredContentSize
// 高=容器高+77、快照重建防重复。合并版菜单 VC 为自有动态子类,
// populate 内建上述确保逻辑;menuSleep 关时摘除休眠项恢复 6 项。
// Reverie:见文件头;偏好 lilliana.reverie(canFastCharge/isEnabled
// 默认开,sleepLevel 7,wakeLevel 20),合并门控 menuSleepEnabled
// 默认关,关时摘观察者并恢复飞行/低电量/播放状态。
// 注册近似(无 bundle):hook CCUIModuleCollection/InstanceManager
// 注入磁贴 ID com.systembox.ccrespring,设置列表不出现、位置末尾。

static NSString *const kB5CCCModuleID = @"com.systembox.ccrespring";
static const char *kB5CCCIconB64 =
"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";
static UIImage *B5CCCIcon(void) {
    static UIImage *icon;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [[NSData alloc] initWithBase64EncodedString:
            [NSString stringWithUTF8String:kB5CCCIconB64] options:0];
        icon = [UIImage imageWithData:data scale:3.0];
    });
    return icon;
}
static NSString *B5CCCLocalize(NSString *key) {
    static NSDictionary *zh, *en;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        zh = @{@"CCRESPRING": @"快捷电源", @"RESPRING": @"注销",
               @"REBOOT": @"重启", @"SHUTDOWN": @"关机",
               @"SAFEMODE": @"安全模式", @"LDRESTART": @"软重启设备",
               @"REBOOTUSERSPACE": @"重启用户空间",
               @"TIPSTITLE": @"CCRespring",
               @"TIPS%@": @"正在进行 %@ 操作\n请确认是否继续操作",
               @"CANCEL": @"取消", @"CONFIRM": @"确认"};
        en = @{@"CCRESPRING": @"CCRespring", @"RESPRING": @"Respring",
               @"REBOOT": @"Reboot", @"SHUTDOWN": @"Shutdown",
               @"SAFEMODE": @"SafeMode", @"LDRESTART": @"LDRestart",
               @"REBOOTUSERSPACE": @"RebootUserspace",
               @"TIPSTITLE": @"CCRespring",
               @"TIPS%@": @"Operation in progress: %@. \n"
                           @"Please confirm whether to continue.",
               @"CANCEL": @"Cancel", @"CONFIRM": @"Confirm"};
    });
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    NSDictionary *dict = [lang hasPrefix:@"zh"] ? zh : en;
    return dict[key] ?: en[key] ?: key;
}

// ---- Reverie ----
typedef unsigned int B5CIOConnect;
typedef B5CIOConnect (*B5CIORegisterFn)(void *, void *, void *,
                                        B5CIOConnect *);
static int b5cReverieState = 1; // 1 waking(初始,亮屏不抑制) 2 guided 3 sleeping 4 manual;0 仅休眠流程内
static int b5cReverieVolumeCount;
static BOOL b5cReverieSavedAirplane, b5cReverieSavedLowPower;
static BOOL b5cReverieSavedPlaying;
static B5CIOConnect b5cReverieRootPort;
static void *b5cReverieNotifyPort;
static B5CIOConnect b5cReverieNotifier;
static BOOL b5cReverieExternalRegistered;
static id b5cReverieBatteryObserver;
static BOOL b5cReverieActive;
static IMP b5cOrigBacklightTurnOn;
static IMP b5cOrigVolumeIncrease;

static NSDictionary *B5CReveriePrefs(void) {
    NSMutableDictionary *prefs = [@{
        @"canFastCharge": @YES, @"isEnabled": @YES,
        @"sleepLevel": @7, @"wakeLevel": @20} mutableCopy];
    for (NSString *path in @[
            @"/var/mobile/Library/Preferences/lilliana.reverie.plist",
            @"/var/jb/var/mobile/Library/Preferences/"
             "lilliana.reverie.plist"]) {
        id parsed = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            [prefs addEntriesFromDictionary:parsed];
            break;
        }
    }
    // 休眠快速充电整项已删:canFastCharge/sleepLevel/wakeLevel
    // 只认原版 lilliana.reverie 偏好与默认(开/7/20)。
    return prefs;
}
static void *B5CIOKitFn(const char *name) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/Frameworks/IOKit.framework/"
                        "IOKit", RTLD_LAZY);
    });
    return handle ? dlsym(handle, name) : NULL;
}
static id B5CSharedInstance(NSString *className) {
    Class cls = objc_getClass(className.UTF8String);
    return B5CMsgId(cls, NSSelectorFromString(@"sharedInstance"));
}
static void B5CGuidedAccess(BOOL enable, void (^completion)(void)) {
    typedef void (*Fn)(BOOL, void (^)(BOOL));
    Fn fn = (Fn)dlsym(RTLD_DEFAULT,
                      "UIAccessibilityRequestGuidedAccessSession");
    if (fn) fn(enable, ^(__unused BOOL ok) {
        if (completion) completion();
    });
    else if (completion) completion();
}
static void B5CReverieWake(void);
static void B5CReveriePowerCallback(void *refcon, B5CIOConnect service,
                                    unsigned int messageType,
                                    void *messageArgument) {
    if (!b5cReverieRootPort) return;
    if (messageType == 0x280) { // kIOMessageCanSystemSleep
        typedef int (*Fn)(B5CIOConnect, long);
        Fn allow = (Fn)B5CIOKitFn("IOAllowPowerChange");
        if (allow) allow(b5cReverieRootPort, 0x280);
    } else {
        if (messageType == 0x320) { // kIOMessageSystemWillSleep
            typedef int (*Fn)(B5CIOConnect, long);
            Fn cancel = (Fn)B5CIOKitFn("IOCancelPowerChange");
            if (cancel) cancel(b5cReverieRootPort, 0x320);
        }
        typedef int (*SleepFn)(B5CIOConnect);
        SleepFn sleepFn = (SleepFn)B5CIOKitFn("IOPMSleepSystem");
        if (sleepFn) sleepFn(b5cReverieRootPort);
    }
}
static void B5CReverieEnterSleep(void) {
    if (!b5cReverieActive) return;
    id airplane = B5CSharedInstance(@"SBAirplaneModeController");
    id backlight = B5CSharedInstance(@"SBBacklightController");
    id lock = B5CSharedInstance(@"SBLockScreenManager");
    id media = B5CSharedInstance(@"SBMediaController");
    if (airplane && backlight && lock && media) {
    b5cReverieSavedAirplane = B5CMsgBool(airplane,
        NSSelectorFromString(@"isInAirplaneMode"));
    b5cReverieSavedLowPower = [[NSProcessInfo processInfo]
        isLowPowerModeEnabled];
    b5cReverieSavedPlaying = B5CMsgBool(media,
        NSSelectorFromString(@"isPlaying"));
    Class lowPowerCls = objc_getClass("PSLowPowerModeSettingsDetail");
    SEL setEnabledSel = NSSelectorFromString(@"setEnabled:");
    if (lowPowerCls && [lowPowerCls respondsToSelector:setEnabledSel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(lowPowerCls,
                                                setEnabledSel, YES);
    typedef int (*AggrFn)(B5CIOConnect, unsigned int, unsigned long);
    AggrFn aggressiveness = (AggrFn)B5CIOKitFn("IOPMSetAggressiveness");
    if (aggressiveness) aggressiveness(b5cReverieRootPort, 0, 0);
    SEL airplaneSel = NSSelectorFromString(@"setInAirplaneMode:");
    if ([airplane respondsToSelector:airplaneSel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(airplane, airplaneSel,
                                                YES);
    if (!B5CMsgBool(lock, NSSelectorFromString(@"isUILocked"))) {
        SEL lockSel = NSSelectorFromString(
            @"lockUIFromSource:withOptions:");
        if ([lock respondsToSelector:lockSel])
            ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(
                lock, lockSel, 2, nil);
    }
    if (b5cReverieSavedPlaying) {
        SEL toggleSel = NSSelectorFromString(
            @"togglePlayPauseForEventSource:");
        if ([media respondsToSelector:toggleSel])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                media, toggleSel, 0);
    }
    SEL fadeSel = NSSelectorFromString(
        @"_startFadeOutAnimationFromLockSource:");
    if ([backlight respondsToSelector:fadeSel])
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(
            backlight, fadeSel, 0);
    }
    // 原版 completion 为空:状态保持 userSlept/autoSlept。旧合并版
    // 在回调里改 state=2,亮屏抑制与音量唤醒判定(3/0)随即失效,
    // 休眠看起来无效。
    B5CGuidedAccess(YES, nil);
    [[UIDevice currentDevice] setProximityMonitoringEnabled:NO];
    B5CIORegisterFn reg = (B5CIORegisterFn)
        B5CIOKitFn("IORegisterForSystemPower");
    if (reg) {
        // 第 4 参是 notifier 对象指针,与返回值 connect 是两个
        // 变量(原版 &object)。旧版传 &rootPort 把 notifier 写进
        // connect 变量又被返回值覆盖,注销时传的还是 notifyPort。
        b5cReverieRootPort = reg(NULL, &b5cReverieNotifyPort,
                                 (void *)B5CReveriePowerCallback,
                                 &b5cReverieNotifier);
        if (b5cReverieRootPort) {
            typedef int (*SleepFn)(B5CIOConnect);
            SleepFn sleepFn = (SleepFn)B5CIOKitFn("IOPMSleepSystem");
            if (sleepFn) sleepFn(b5cReverieRootPort);
        }
    }
}
static void B5CReverieWake(void) {
    id airplane = B5CSharedInstance(@"SBAirplaneModeController");
    id backlight = B5CSharedInstance(@"SBBacklightController");
    id lock = B5CSharedInstance(@"SBLockScreenManager");
    id media = B5CSharedInstance(@"SBMediaController");
    if (airplane && backlight && lock && media) {
        SEL airplaneSel = NSSelectorFromString(@"setInAirplaneMode:");
        if ([airplane respondsToSelector:airplaneSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                airplane, airplaneSel, b5cReverieSavedAirplane);
        Class lowPowerCls = objc_getClass("PSLowPowerModeSettingsDetail");
        SEL setEnabledSel = NSSelectorFromString(@"setEnabled:");
        if (lowPowerCls && [lowPowerCls respondsToSelector:setEnabledSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                lowPowerCls, setEnabledSel, b5cReverieSavedLowPower);
        if (b5cReverieSavedPlaying) {
            SEL toggleSel = NSSelectorFromString(
                @"togglePlayPauseForEventSource:");
            if ([media respondsToSelector:toggleSel])
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                    media, toggleSel, 0);
        }
        SEL turnOnSel = NSSelectorFromString(
            @"turnOnScreenFullyWithBacklightSource:");
        if ([backlight respondsToSelector:turnOnSel])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                backlight, turnOnSel, 0);
        SEL unlockSel = NSSelectorFromString(
            @"unlockUIFromSource:withOptions:");
        if ([lock respondsToSelector:unlockSel])
            ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(
                lock, unlockSel, 2, nil);
    }
    B5CGuidedAccess(NO, nil);
    typedef int (*DeregFn)(B5CIOConnect *);
    DeregFn dereg = (DeregFn)B5CIOKitFn("IODeregisterForSystemPower");
    if (dereg && b5cReverieNotifier) dereg(&b5cReverieNotifier);
    b5cReverieNotifier = 0;
    b5cReverieNotifyPort = NULL;
    typedef int (*CloseFn)(B5CIOConnect);
    CloseFn closeFn = (CloseFn)B5CIOKitFn("IOServiceClose");
    if (closeFn && b5cReverieRootPort) closeFn(b5cReverieRootPort);
    b5cReverieRootPort = 0;
    if (b5cReverieState >= 4) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(600 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                b5cReverieState = 1; // userWoken -> dreamless(原版)
            });
    }
}
static void B5CReverieBatteryChanged(void) {
    if (!b5cReverieActive) return;
    NSDictionary *prefs = B5CReveriePrefs();
    UIDevice *device = [UIDevice currentDevice];
    if (device.batteryState == UIDeviceBatteryStateCharging &&
        ![prefs[@"canFastCharge"] boolValue])
        return;
    NSInteger level = (NSInteger)(device.batteryLevel * 100);
    if (level == [prefs[@"sleepLevel"] integerValue] &&
        (b5cReverieState == 1 || b5cReverieState == 2)) {
        b5cReverieState = 0;
        B5CReverieEnterSleep();
    } else if (level == [prefs[@"wakeLevel"] integerValue] &&
               (b5cReverieState == 3 || b5cReverieState == 0)) {
        b5cReverieState = 1;
        B5CReverieWake();
    }
}
static void B5CReverieExternal(CFNotificationCenterRef center,
                               void *observer, CFStringRef name,
                               const void *object,
                               CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!b5cReverieActive) return;
        b5cReverieState = 3;
        B5CReverieEnterSleep();
    });
}
static void B5CBacklightTurnOn(id self, SEL _cmd, NSInteger source) {
    if (b5cReverieActive &&
        (b5cReverieState == 3 || b5cReverieState == 0))
        return; // 休眠期抑制亮屏(原版)
    if (b5cOrigBacklightTurnOn)
        ((void (*)(id, SEL, NSInteger))b5cOrigBacklightTurnOn)(
            self, _cmd, source);
}
static void B5CVolumeIncrease(id self, SEL _cmd, id arg) {
    if (b5cReverieActive &&
        (b5cReverieState == 3 || b5cReverieState == 0)) {
        if (b5cReverieVolumeCount < 4) {
            b5cReverieVolumeCount++;
        } else {
            b5cReverieVolumeCount = 0;
            b5cReverieState = 4;
            B5CReverieWake();
        }
    }
    if (b5cOrigVolumeIncrease)
        ((void (*)(id, SEL, id))b5cOrigVolumeIncrease)(self, _cmd, arg);
}
static void B5CInstallReverie(void) {
    // 门控只认系统增强休眠开关。旧版还要求外部 lilliana.reverie
    // 偏好 isEnabled,残留 plist 写了 NO 时休眠整体装不上。
    BOOL want = YES /*休眠直接加入电源菜单,无开关*/;
    if (want == b5cReverieActive &&
        (!want ? !b5cReverieBatteryObserver
               : b5cReverieExternalRegistered))
        return;
    if (want) {
        Class backlight = objc_getClass("SBBacklightController");
        if (backlight)
            MMSwizzle(backlight, NSSelectorFromString(
                @"turnOnScreenFullyWithBacklightSource:"),
                (IMP)B5CBacklightTurnOn, &b5cOrigBacklightTurnOn);
        Class volume = objc_getClass("SBVolumeHardwareButton");
        if (volume)
            MMSwizzle(volume, NSSelectorFromString(
                @"volumeIncreasePress:"),
                (IMP)B5CVolumeIncrease, &b5cOrigVolumeIncrease);
        b5cReverieActive = YES;
        if (b5cReverieState == 0) b5cReverieState = 1; // 重开不抑制亮屏
        // ctor 阶段同步开电池监控会同步发通知,他人观察者在 UIKit
        // 未就绪时调 UIScreen 断言崩(CI #204 卡注销实锤)。延迟到
        // SB 启动后主队列再开+注册观察者。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!b5cReverieActive) return;
            [[UIDevice currentDevice] setBatteryMonitoringEnabled:YES];
            if (!b5cReverieBatteryObserver)
                b5cReverieBatteryObserver = [[NSNotificationCenter
                    defaultCenter] addObserverForName:
                        UIDeviceBatteryLevelDidChangeNotification
                    object:nil queue:nil
                    usingBlock:^(__unused NSNotification *note) {
                        B5CReverieBatteryChanged();
                    }];
        });
        // 立即注册且只注册一次:旧版每次开都延迟 1.5s 重复加
        // 观察者,窗口内点休眠的通知直接丢失。
        if (!b5cReverieExternalRegistered) {
            b5cReverieExternalRegistered = YES;
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                B5CReverieExternal, CFSTR("lilliana.reverie.external"),
                NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        }
    } else {
        BOOL wasSleeping = b5cReverieState == 0 ||
                           b5cReverieState == 3;
        b5cReverieActive = NO;
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            CFSTR("lilliana.reverie.external"), NULL);
        b5cReverieExternalRegistered = NO;
        if (b5cReverieBatteryObserver) {
            [[NSNotificationCenter defaultCenter]
                removeObserver:b5cReverieBatteryObserver];
            b5cReverieBatteryObserver = nil;
        }
        if (wasSleeping) B5CReverieWake(); // 关恢复:还原状态
        b5cReverieState = 1;
        b5cReverieVolumeCount = 0;
    }
}

static void B5CReverieTriggerUserSleep(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!YES /*休眠直接加入电源菜单,无开关*/ ||
            !MMOnDefaultOff(kB5CCCRespring)) return;
        B5CInstallReverie();
        if (!b5cReverieActive) return;
        b5cReverieState = 3; // userSlept
        B5CReverieEnterSleep();
    });
}

// ---- CC 电源动作 ----
static void B5CCCRespring(void) {
    B5CSpawnWait(@"/usr/bin/killall",
                 @[@"/usr/bin/killall", @"SpringBoard"], YES);
}
static void B5CCCShutdownReboot(BOOL reboot) {
    id service = B5CSharedInstance(@"FBSystemService");
    SEL sel = NSSelectorFromString(@"shutdownAndReboot:");
    if (service && [service respondsToSelector:sel])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(service, sel, reboot);
}
static void B5CCCPerformEvent(NSInteger type) {
    switch (type) {
        case 0:
            B5CSpawnWait(@"/usr/bin/killall",
                @[@"/usr/bin/killall", @"-SEGV", @"SpringBoard"], YES);
            break;
        case 1: B5CCCShutdownReboot(YES); break;
        case 2: B5CCCShutdownReboot(NO); break;
        case 3:
            B5CSpawnWait(@"/usr/bin/ldrestart",
                         @[@"/usr/bin/ldrestart"], YES);
            break;
        case 4:
            B5CSpawnWait(@"/usr/bin/launchctl",
                @[@"/usr/bin/launchctl", @"reboot", @"userspace"], YES);
            break;
        default: break;
    }
}
static void B5CCCShowAlert(id vc, NSInteger type) {
    NSArray *keys = @[@"SAFEMODE", @"REBOOT", @"SHUTDOWN",
                      @"LDRESTART", @"REBOOTUSERSPACE"];
    NSString *arg = type >= 0 && type < (NSInteger)keys.count
        ? B5CCCLocalize(keys[type]) : @"";
    NSString *message = [NSString stringWithFormat:
        B5CCCLocalize(@"TIPS%@"), arg];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:B5CCCLocalize(@"TIPSTITLE")
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction
        actionWithTitle:B5CCCLocalize(@"CANCEL")
        style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction
        actionWithTitle:B5CCCLocalize(@"CONFIRM")
        style:UIAlertActionStyleDestructive
        handler:^(__unused UIAlertAction *action) {
            if (MMOnDefaultOff(kB5CCCRespring))
                B5CCCPerformEvent(type);
        }]];
    UIViewController *root = [UIApplication sharedApplication]
        .keyWindow.rootViewController;
    [root presentViewController:alert animated:YES completion:nil];
}

static void B5CCCPopulateActions(id self, SEL _cmd);
static void B5CCCShowMenuPanel(void) {
    if (!MMOnDefaultOff(kB5CCCRespring)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = objc_getClass("SBXCCRespringMenuViewController");
        if (!cls) return;
        static id panelVC;
        if (!panelVC) {
            panelVC = [[cls alloc] init];
            ((UIViewController *)panelVC).modalPresentationStyle =
                UIModalPresentationPageSheet;
        }
        B5CCCPopulateActions(panelVC,
            NSSelectorFromString(@"populateActions"));
        UIViewController *root = [UIApplication sharedApplication]
            .keyWindow.rootViewController;
        while (root.presentedViewController)
            root = root.presentedViewController;
        if (!root || root == panelVC ||
            [(UIViewController *)panelVC presentingViewController])
            return;
        [root presentViewController:panelVC animated:YES
                         completion:nil];
    });
}
static void B5CCCRegisterShowNotify(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int token = 0;
        notify_register_dispatch("com.systembox.ccrespring.show",
            &token, dispatch_get_main_queue(),
            ^(__unused int t) { B5CCCShowMenuPanel(); });
    });
}

// ---- MenuSleep 菜单确保逻辑(作用于自有菜单 VC) ----
static id B5CIvarObject(id obj, const char *name) {
    if (!obj || !name) return nil;
    Class cls = object_getClass(obj);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || (type[0] != '@' && type[0] != '#')) return nil;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 || (size_t)offset + sizeof(void *) >
        class_getInstanceSize(cls)) return nil;
    void *raw = *(void **)((char *)(__bridge void *)obj + offset);
    __unsafe_unretained id v = (__bridge id)raw;
    return (v && (uintptr_t)(__bridge const void *)v >= 0x10000)
        ? v : nil;
}
static NSString *B5CMenuItemTitle(id item) {
    if (!item) return nil;
    id title = nil;
    if ([item respondsToSelector:NSSelectorFromString(@"title")])
        title = B5CMsgId(item, NSSelectorFromString(@"title"));
    if (!title) title = B5CIvarObject(item, "_title");
    return [title description];
}
static BOOL B5CIsSleepItem(id item) {
    return [B5CMenuItemTitle(item) isEqualToString:@"休眠"];
}
static void B5CSyncVisibleMenuItems(id vc, NSArray *menuItems) {
    Ivar ivar = class_getInstanceVariable(object_getClass(vc),
                                          "_visibleMenuItems");
    if (!ivar) return;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || !type[0] || type[1]) return;
    char *slot = (char *)(__bridge void *)vc + ivar_getOffset(ivar);
    NSUInteger count = menuItems.count;
    switch (type[0]) {
        case 'q': case 'l': *(long long *)slot = (long long)count; break;
        case 'Q': case 'L': *(unsigned long long *)slot = count; break;
        case 'i': *(int *)slot = (int)count; break;
        case 'I': *(unsigned int *)slot = (unsigned int)count; break;
        case 's': *(short *)slot = (short)count; break;
        case 'S': *(unsigned short *)slot = (unsigned short)count; break;
        case 'c': case 'B': *(char *)slot = (char)(count != 0); break;
        case 'f': *(float *)slot = (float)count; break;
        case 'd': *(double *)slot = (double)count; break;
        default: break;
    }
}
static void B5CStopActivity(id view) {
    for (UIView *sub in [view subviews]) {
        if ([sub isKindOfClass:[UIActivityIndicatorView class]]) {
            [(UIActivityIndicatorView *)sub stopAnimating];
            sub.hidden = YES;
        } else {
            B5CStopActivity(sub);
        }
    }
}
static void B5CMenuFixup(id vc) {
    NSMutableArray *menuItems = B5CIvarObject(vc, "_menuItems");
    UIStackView *container = B5CIvarObject(vc, "_menuItemsContainer");
    if (![menuItems isKindOfClass:[NSMutableArray class]]) return;
    BOOL wantSleep = YES /*休眠直接加入电源菜单,无开关*/ &&
                     MMOnDefaultOff(kB5CCCRespring);
    // 移顶/摘除休眠项(menuItems 与 arrangedSubviews 同步)
    for (NSInteger i = (NSInteger)menuItems.count - 1; i >= 0; i--) {
        if (!B5CIsSleepItem(menuItems[i])) continue;
        id item = menuItems[i];
        [menuItems removeObjectAtIndex:(NSUInteger)i];
        if (wantSleep) [menuItems insertObject:item atIndex:0];
        break;
    }
    if ([container isKindOfClass:[UIStackView class]]) {
        for (UIView *sub in [container.arrangedSubviews copy]) {
            id item = B5CIvarObject(sub, "_menuItem");
            if (!B5CIsSleepItem(item)) continue;
            [container removeArrangedSubview:sub];
            if (wantSleep) [container insertArrangedSubview:sub
                                                    atIndex:0];
            else [sub removeFromSuperview];
            break;
        }
        // 分隔线 unhide(高<=1 且非 label/image/activity)
        for (UIView *row in container.arrangedSubviews)
            for (UIView *sub in row.subviews)
                if (sub.frame.size.height <= 1 &&
                    ![sub isKindOfClass:[UILabel class]] &&
                    ![sub isKindOfClass:[UIImageView class]] &&
                    ![sub isKindOfClass:[UIActivityIndicatorView class]])
                    sub.hidden = NO;
    }
    B5CSyncVisibleMenuItems(vc, menuItems);
    UIView *view = B5CMsgId(vc, @selector(view));
    B5CStopActivity(view);
    if ([container isKindOfClass:[UIView class]] &&
        container.frame.size.height > 1) {
        CGFloat height = container.frame.size.height + 77;
        SEL sizeSel = NSSelectorFromString(@"preferredContentSize");
        SEL setSizeSel = NSSelectorFromString(@"setPreferredContentSize:");
        if ([vc respondsToSelector:sizeSel] &&
            [vc respondsToSelector:setSizeSel]) {
            CGSize size = ((CGSize (*)(id, SEL))objc_msgSend)(vc, sizeSel);
            if (fabs(height - size.height) >= 0.5) {
                size.height = height;
                ((void (*)(id, SEL, CGSize))objc_msgSend)(
                    vc, setSizeSel, size);
                SEL updateSel = NSSelectorFromString(
                    @"setNeedsUpdateOfPreferredContentSize");
                if ([vc respondsToSelector:updateSel])
                    ((void (*)(id, SEL))objc_msgSend)(vc, updateSel);
            }
        }
    }
}

// ---- CC 动态模块/菜单 VC 类 ----
static Class b5cCCModuleClass;
static Class b5cCCMenuVCClass;
static id b5cCCModuleInstance;
static id b5cCCMetadata;
static __weak id b5cCCMenuVC;

static id B5CCCModuleInit(id self, SEL _cmd) {
    // 固定类取 superclass:动态子类(KVO/CC包装)时 object_getClass
    // 的父类就是本类,super 调用会回到自身无限递归(CI #243 实证)。
    struct objc_super superInfo = {self,
        class_getSuperclass(b5cCCModuleClass)};
    self = ((id (*)(struct objc_super *, SEL))objc_msgSendSuper)(
        &superInfo, _cmd);
    if (self && b5cCCMenuVCClass) {
        id vc = [[b5cCCMenuVCClass alloc] init];
        SEL setModuleSel = NSSelectorFromString(@"setModule:");
        if ([vc respondsToSelector:setModuleSel])
            ((void (*)(id, SEL, id))objc_msgSend)(vc, setModuleSel, self);
        objc_setAssociatedObject(self, @selector(contentViewController),
                                 vc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return self;
}
static id B5CCCContentVC(id self, SEL _cmd) {
    return objc_getAssociatedObject(self,
                                    @selector(contentViewController));
}
static UIImage *B5CCCIconGlyph(id self, SEL _cmd) { return B5CCCIcon(); }
static UIImage *B5CCCSelectedIconGlyph(id self, SEL _cmd) {
    return nil; // 原包 icon-selected 图不存在
}
static UIColor *B5CCCSelectedColor(id self, SEL _cmd) {
    return [UIColor blueColor];
}
static BOOL B5CCCIsSelected(id self, SEL _cmd) { return NO; }
static void B5CCCSetSelected(id self, SEL _cmd, BOOL selected) {
    (void)selected;
    // 点按弹电源菜单面板(长按走 contentViewController 展开)。
    B5CCCShowMenuPanel();
}
static BOOL B5CCCExpandOnTap(id self, SEL _cmd) {
    NSNumber *value = objc_getAssociatedObject(self,
                                               @selector(expandOnTap));
    return value.boolValue;
}
static void B5CCCSetExpandOnTap(id self, SEL _cmd, BOOL value) {
    objc_setAssociatedObject(self, @selector(expandOnTap), @(value),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static id B5CCCVcInit(id self, SEL _cmd, id nibName, id bundle) {
    struct objc_super superInfo = {self,
        class_getSuperclass(b5cCCMenuVCClass)};
    self = ((id (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(
        &superInfo, _cmd, nibName, bundle);
    if (!self) return nil;
    struct { SEL sel; id arg; } calls[] = {
        {NSSelectorFromString(@"setGlyphImage:"), B5CCCIcon()},
        {NSSelectorFromString(@"setSelectedGlyphImage:"), nil},
        {NSSelectorFromString(@"setSelectedGlyphColor:"),
         [UIColor blueColor]},
        {NSSelectorFromString(@"setTitle:"),
         B5CCCLocalize(@"CCRESPRING")},
    };
    for (int i = 0; i < 4; i++)
        if ([self respondsToSelector:calls[i].sel])
            ((void (*)(id, SEL, id))objc_msgSend)(self, calls[i].sel,
                                                  calls[i].arg);
    b5cCCMenuVC = self;
    return self;
}
static void B5CCCVcViewWillAppear(id self, SEL _cmd, BOOL animated) {
    struct objc_super superInfo = {self,
        class_getSuperclass(b5cCCMenuVCClass)};
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(
        &superInfo, _cmd, animated);
    [UIView performWithoutAnimation:^{ B5CMenuFixup(self); }];
}
static void B5CCCVcViewDidAppear(id self, SEL _cmd, BOOL animated) {
    struct objc_super superInfo = {self,
        class_getSuperclass(b5cCCMenuVCClass)};
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(
        &superInfo, _cmd, animated);
    [UIView performWithoutAnimation:^{ B5CMenuFixup(self); }];
}
static void B5CCCVcViewDidDisappear(id self, SEL _cmd, BOOL animated) {
    struct objc_super superInfo = {self,
        class_getSuperclass(b5cCCMenuVCClass)};
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(
        &superInfo, _cmd, animated);
    B5CMenuFixup(self);
}
static CGFloat B5CCCPreferredWidth(id self, SEL _cmd) {
    typedef CGFloat (*Fn)(void);
    Fn fn = (Fn)dlsym(RTLD_DEFAULT,
                      "CCUIDefaultExpandedContentModuleWidth");
    return fn ? fn() : 0;
}
static void B5CCCButtonTapped(id self, SEL _cmd, id button, id event) {
    if (MMOnDefaultOff(kB5CCCRespring)) B5CCCRespring();
}
static void B5CCCAddAction(id vc, NSString *title, NSString *glyph,
                           void (^handler)(void)) {
    SEL sel = NSSelectorFromString(@"addActionWithTitle:glyph:handler:");
    if (![vc respondsToSelector:sel]) return;
    UIImage *image = [UIImage systemImageNamed:glyph];
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(
        vc, sel, title, image, handler);
}
static void B5CCCPopulateActions(id self, SEL _cmd) {
    if (!MMOnDefaultOff(kB5CCCRespring)) return;
    NSMutableArray *menuItems = B5CIvarObject(self, "_menuItems");
    if ([menuItems isKindOfClass:[NSArray class]] &&
        menuItems.count > 0) {
        // 已填充:只确保休眠项位置/高度,防重复(MenuSleep 语义)
        BOOL hasSleep = NO;
        for (id item in menuItems) hasSleep |= B5CIsSleepItem(item);
        if (YES /*休眠直接加入电源菜单,无开关*/ && !hasSleep) {
            // 菜单已建后才开休眠:追加后由 fixup 移顶
            __weak id weakSelf = self;
            B5CCCAddAction(self, @"休眠", @"moon.zzz.fill", ^{
                (void)weakSelf;
                B5CReverieTriggerUserSleep();
            });
        }
        [UIView performWithoutAnimation:^{ B5CMenuFixup(self); }];
        return;
    }
    __weak id weakSelf = self;
    if (YES /*休眠直接加入电源菜单,无开关*/)
        B5CCCAddAction(self, @"休眠", @"moon.zzz.fill", ^{
            (void)weakSelf;
            B5CReverieTriggerUserSleep();
        });
    B5CCCAddAction(self, B5CCCLocalize(@"RESPRING"),
        @"arrow.clockwise.circle", ^{
            if (MMOnDefaultOff(kB5CCCRespring)) B5CCCRespring();
        });
    struct { NSString *key; NSString *glyph; NSInteger type; } items[] = {
        {@"REBOOT", @"togglepower", 1},
        {@"SHUTDOWN", @"power.circle", 2},
        {@"SAFEMODE",
         @"exclamationmark.arrow.triangle.2.circlepath", 0},
        {@"LDRESTART", @"power.dotted", 3},
        {@"REBOOTUSERSPACE", @"arrow.counterclockwise.circle", 4},
    };
    for (int i = 0; i < 5; i++) {
        NSInteger type = items[i].type;
        B5CCCAddAction(self, B5CCCLocalize(items[i].key),
            items[i].glyph, ^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    B5CCCShowAlert(weakSelf, type);
                });
            });
    }
    [UIView performWithoutAnimation:^{ B5CMenuFixup(self); }];
}
static void B5CCCViewWillTransition(id self, SEL _cmd, CGSize size,
                                    id coordinator) {
    struct objc_super superInfo = {self,
        class_getSuperclass(b5cCCMenuVCClass)};
    ((void (*)(struct objc_super *, SEL, CGSize, id))objc_msgSendSuper)(
        &superInfo, _cmd, size, coordinator);
    SEL sel = NSSelectorFromString(
        @"animateAlongsideTransition:completion:");
    if (coordinator && [coordinator respondsToSelector:sel]) {
        __weak id weakSelf = self;
        ((void (*)(id, SEL, id, id))objc_msgSend)(coordinator, sel,
            ^(__unused id context) {
                UIView *view = B5CMsgId(weakSelf, @selector(view));
                [view setNeedsLayout];
                [view layoutIfNeeded];
            }, nil);
    }
}
static BOOL B5CCCShouldBeginTransition(id self, SEL _cmd) {
    B5CCCPopulateActions(self, NSSelectorFromString(@"populateActions"));
    return YES;
}
// weak 语义(模块持有 VC,不可强引用成环):用 weak 盒子存,
// 原 NSValue 裸指针在模块释放后成野指针,getter 返回即
// ARC retain 垃圾(CI #205 DynamicX 同类)。
@interface B5CWeakBox : NSObject
@property (nonatomic, weak) id object;
@end
@implementation B5CWeakBox
@end
static id B5CCCModuleGetter(id self, SEL _cmd) {
    B5CWeakBox *box = objc_getAssociatedObject(self,
        @selector(module));
    return [box isKindOfClass:[B5CWeakBox class]]
        ? box.object : nil;
}
static void B5CCCModuleSetter(id self, SEL _cmd, id module) {
    B5CWeakBox *box = nil;
    if (module) {
        box = [[B5CWeakBox alloc] init];
        box.object = module;
    }
    objc_setAssociatedObject(self, @selector(module), box,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL B5CEnsureCCClasses(void) {
    if (b5cCCModuleClass && b5cCCMenuVCClass) return YES;
    Class toggleSuper = objc_getClass("CCUIToggleModule");
    Class menuSuper = objc_getClass("CCUIMenuModuleViewController");
    if (!toggleSuper || !menuSuper) {
        dlopen("/System/Library/PrivateFrameworks/"
               "ControlCenterUIKit.framework/ControlCenterUIKit",
               RTLD_LAZY);
        toggleSuper = objc_getClass("CCUIToggleModule");
        menuSuper = objc_getClass("CCUIMenuModuleViewController");
    }
    if (!toggleSuper || !menuSuper) return NO;
    if (!b5cCCMenuVCClass) {
        Class cls = objc_getClass("SBXCCRespringMenuViewController");
        if (!cls) {
            cls = objc_allocateClassPair(menuSuper,
                "SBXCCRespringMenuViewController", 0);
            if (!cls) return NO;
            class_addMethod(cls,
                NSSelectorFromString(@"initWithNibName:bundle:"),
                (IMP)B5CCCVcInit, "@@:@@");
            class_addMethod(cls, @selector(viewWillAppear:),
                (IMP)B5CCCVcViewWillAppear, "v@:B");
            class_addMethod(cls, @selector(viewDidAppear:),
                (IMP)B5CCCVcViewDidAppear, "v@:B");
            class_addMethod(cls, @selector(viewDidDisappear:),
                (IMP)B5CCCVcViewDidDisappear, "v@:B");
            class_addMethod(cls, NSSelectorFromString(
                @"preferredExpandedContentWidth"),
                (IMP)B5CCCPreferredWidth, "d@:");
            class_addMethod(cls, NSSelectorFromString(
                @"buttonTapped:forEvent:"),
                (IMP)B5CCCButtonTapped, "v@:@@");
            class_addMethod(cls, NSSelectorFromString(@"populateActions"),
                (IMP)B5CCCPopulateActions, "v@:");
            class_addMethod(cls, NSSelectorFromString(
                @"viewWillTransitionToSize:withTransitionCoordinator:"),
                (IMP)B5CCCViewWillTransition,
                "v@:{CGSize=dd}@");
            class_addMethod(cls, NSSelectorFromString(
                @"shouldBeginTransitionToExpandedContentModule"),
                (IMP)B5CCCShouldBeginTransition, "B@:");
            class_addMethod(cls, NSSelectorFromString(@"module"),
                (IMP)B5CCCModuleGetter, "@@:");
            class_addMethod(cls, NSSelectorFromString(@"setModule:"),
                (IMP)B5CCCModuleSetter, "v@:@");
            objc_registerClassPair(cls);
        }
        b5cCCMenuVCClass = cls;
    }
    if (!b5cCCModuleClass) {
        Class cls = objc_getClass("SBXCCRespringModule");
        if (!cls) {
            cls = objc_allocateClassPair(toggleSuper,
                                         "SBXCCRespringModule", 0);
            if (!cls) return NO;
            class_addMethod(cls, @selector(init),
                (IMP)B5CCCModuleInit, "@@:");
            class_addMethod(cls, NSSelectorFromString(
                @"contentViewController"), (IMP)B5CCCContentVC, "@@:");
            class_addMethod(cls, NSSelectorFromString(@"iconGlyph"),
                (IMP)B5CCCIconGlyph, "@@:");
            class_addMethod(cls, NSSelectorFromString(
                @"selectedIconGlyph"), (IMP)B5CCCSelectedIconGlyph,
                "@@:");
            class_addMethod(cls, NSSelectorFromString(@"selectedColor"),
                (IMP)B5CCCSelectedColor, "@@:");
            class_addMethod(cls, NSSelectorFromString(@"isSelected"),
                (IMP)B5CCCIsSelected, "B@:");
            class_addMethod(cls, NSSelectorFromString(@"setSelected:"),
                (IMP)B5CCCSetSelected, "v@:B");
            class_addMethod(cls, NSSelectorFromString(@"expandOnTap"),
                (IMP)B5CCCExpandOnTap, "B@:");
            class_addMethod(cls, NSSelectorFromString(@"setExpandOnTap:"),
                (IMP)B5CCCSetExpandOnTap, "v@:B");
            objc_registerClassPair(cls);
        }
        b5cCCModuleClass = cls;
    }
    return YES;
}
static id B5CCCModuleInstance(void) {
    if (b5cCCModuleInstance) return b5cCCModuleInstance;
    if (!B5CEnsureCCClasses()) return nil;
    @try { b5cCCModuleInstance = [[b5cCCModuleClass alloc] init]; }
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
    SEL idSel = NSSelectorFromString(@"setModuleIdentifier:");
    if ([metadata respondsToSelector:idSel])
        ((void (*)(id, SEL, id))objc_msgSend)(metadata, idSel,
                                              kB5CCCModuleID);
    SEL nameSel = NSSelectorFromString(@"setDisplayName:");
    if ([metadata respondsToSelector:nameSel])
        ((void (*)(id, SEL, id))objc_msgSend)(metadata, nameSel,
            B5CCCLocalize(@"CCRESPRING"));
    SEL sizeSel = NSSelectorFromString(@"setModuleSize:");
    if ([metadata respondsToSelector:sizeSel]) {
        B5CModuleSize size = {1, 1};
        ((void (*)(id, SEL, B5CModuleSize))objc_msgSend)(
            metadata, sizeSel, size);
    }
    b5cCCMetadata = metadata;
    return metadata;
}

#pragma mark CC 注入 hook(无 bundle 的注册近似)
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
    B5CCCRegisterShowNotify();
    B5CEnsureCCClasses();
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
    if (b5cCCMenuVC) B5CMenuFixup(b5cCCMenuVC);
    B5CInstallReverie();
}

#pragma mark - 入口(幂等,无 ctor)
static void B5CInstallSBInternal(void) {
    B5CInstallCrane();
    B5CInstallCC();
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

#pragma mark - CC 两滑条 tick(亮度/音量声音+触感)
// generator 预创建+prepare:首次拖动现建会丢第一格触感。
static UISelectionFeedbackGenerator *b5cSliderGen;
static void B5CSliderPrepareGen(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(),
                       ^{ B5CSliderPrepareGen(); });
        return;
    }
    if (!b5cSliderGen)
        b5cSliderGen = [[UISelectionFeedbackGenerator alloc] init];
    [b5cSliderGen prepare];
}
static void B5CSliderTick(UIView *slider, float value) {
    static const void *kLast = &kLast;
    // 先算格/同格判定,再查 window+拖动;通过后才写 kLast。
    // 旧版先写 kLast 后查拖动:程序化 setValue 先占格,真拖到
    // 同格被同格判定吞掉,整段拖动无声。
    NSInteger step = (NSInteger)lroundf(value * 16.0f);
    NSNumber *last = objc_getAssociatedObject(slider, kLast);
    BOOL tracking = [slider isKindOfClass:[UIControl class]] &&
        [(UIControl *)slider isTracking];
    B5CSliderLog([NSString stringWithFormat:
        @"entry cls=%@ step=%ld value=%.4f last=%@ window=%d "
         "tracking=%d",
        NSStringFromClass([slider class]), (long)step, value,
        last ?: @"-", slider.window != nil, tracking]);
    if (last && last.integerValue == step) {
        B5CSliderLog([NSString stringWithFormat:
            @"skip sameStep cls=%@ step=%ld value=%.4f",
            NSStringFromClass([slider class]), (long)step, value]);
        return;
    }
    if (!slider.window) {
        B5CSliderLog([NSString stringWithFormat:
            @"skip noWindow cls=%@ step=%ld value=%.4f",
            NSStringFromClass([slider class]), (long)step, value]);
        return;
    }
    // 只在手指拖动时:isTracking 或任一手势 Began/Changed。
    BOOL dragging = tracking;
    // CC 滑条的 pan 手势挂在模块/祖先视图上,不在滑条本身:
    // 只查 slider.gestureRecognizers 恒 notDragging 无声。
    for (UIView *v = slider; !dragging && v; v = v.superview)
        for (UIGestureRecognizer *g in v.gestureRecognizers)
            if (g.state == UIGestureRecognizerStateBegan ||
                g.state == UIGestureRecognizerStateChanged)
                dragging = YES;
    if (!dragging) {
        B5CSliderLog([NSString stringWithFormat:
            @"skip notDragging cls=%@ step=%ld value=%.4f",
            NSStringFromClass([slider class]), (long)step, value]);
        return;
    }
    objc_setAssociatedObject(slider, kLast, @(step),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    B5CSliderPrepareGen();
    [b5cSliderGen selectionChanged];
    [b5cSliderGen prepare];
    // 直链 AudioToolbox(build.sh 已 weak_framework),原生滚轮
    // tick 声 1157;旧 dlopen/dlsym 1104 tock 与闹钟滚轮不一致。
    AudioServicesPlaySystemSound(1157);
    B5CSliderLog([NSString stringWithFormat:
        @"play cls=%@ step=%ld value=%.4f",
        NSStringFromClass([slider class]), (long)step, value]);
}
// CCUIContinuousSliderView 与 MRUContinuousSliderView 两类都试,
// 每类独立 orig 槽/hook 函数;仅本类自有定义才装
// (class_copyMethodList 判定):子类继承父类已 hook 的 IMP 时再
// 装,orig 槽会指向 hook 本身自递归/双播。继承情形父类 hook
// 已覆盖子类实例。
static IMP b5cOrigCCSetValue;
static IMP b5cOrigCCSetValueAnimated;
static IMP b5cOrigMRUSetValue;
static IMP b5cOrigMRUSetValueAnimated;
static void B5CCCSetValue(id self, SEL _cmd, float value) {
    if (b5cOrigCCSetValue)
        ((void (*)(id, SEL, float))b5cOrigCCSetValue)(
            self, _cmd, value);
    if ([self isKindOfClass:[UIView class]])
        B5CSliderTick((UIView *)self, value);
}
static void B5CCCSetValueAnimated(id self, SEL _cmd, float value,
                                  BOOL animated) {
    if (b5cOrigCCSetValueAnimated)
        ((void (*)(id, SEL, float, BOOL))b5cOrigCCSetValueAnimated)(
            self, _cmd, value, animated);
    if ([self isKindOfClass:[UIView class]])
        B5CSliderTick((UIView *)self, value);
}
static void B5CMRUSetValue(id self, SEL _cmd, float value) {
    if (b5cOrigMRUSetValue)
        ((void (*)(id, SEL, float))b5cOrigMRUSetValue)(
            self, _cmd, value);
    if ([self isKindOfClass:[UIView class]])
        B5CSliderTick((UIView *)self, value);
}
static void B5CMRUSetValueAnimated(id self, SEL _cmd, float value,
                                   BOOL animated) {
    if (b5cOrigMRUSetValueAnimated)
        ((void (*)(id, SEL, float, BOOL))b5cOrigMRUSetValueAnimated)(
            self, _cmd, value, animated);
    if ([self isKindOfClass:[UIView class]])
        B5CSliderTick((UIView *)self, value);
}
static IMP b5cOrigUISliderSetValue;
static void B5CUISliderSetValue(id self, SEL _cmd, float value) {
    if (b5cOrigUISliderSetValue)
        ((void (*)(id, SEL, float))b5cOrigUISliderSetValue)(
            self, _cmd, value);
    UISlider *slider = (UISlider *)self;
    if (!slider.isTracking || !slider.window) return;
    float range = slider.maximumValue - slider.minimumValue;
    if (!(range > 0)) return;
    // 按 1/24 量程步进 tick(闹钟滚轮感),与 CC 滑条共用发声
    B5CSliderTick(slider, (value - slider.minimumValue) / range);
}
static void B5CInstallUISliderTick(void) {
    MMSwizzle([UISlider class], @selector(setValue:),
              (IMP)B5CUISliderSetValue, &b5cOrigUISliderSetValue);
}
// 本类自有定义判定+签名校验(v 返回、含 float 参;animated 版
// 另须含 BOOL 参),防标量误传/继承 orig 自递归。
static BOOL B5CClassOwnsSliderMethod(Class cls, SEL sel,
                                     BOOL animated) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL owns = NO;
    const char *enc = NULL;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) {
            owns = YES;
            enc = method_getTypeEncoding(methods[i]);
            break;
        }
    }
    BOOL ok = owns && enc && enc[0] == 'v' && strchr(enc, 'f') &&
        (!animated || strchr(enc, 'B') || strchr(enc, 'c'));
    if (methods) free(methods);
    return ok;
}
static void B5CInstallSliderTick(void) {
    B5CSliderPrepareGen();
    B5CInstallUISliderTick();
    struct {
        NSString *name;
        IMP setValue;
        IMP *origSetValue;
        IMP setValueAnimated;
        IMP *origSetValueAnimated;
    } targets[] = {
        { @"CCUIContinuousSliderView", (IMP)B5CCCSetValue,
          &b5cOrigCCSetValue, (IMP)B5CCCSetValueAnimated,
          &b5cOrigCCSetValueAnimated },
        { @"MRUContinuousSliderView", (IMP)B5CMRUSetValue,
          &b5cOrigMRUSetValue, (IMP)B5CMRUSetValueAnimated,
          &b5cOrigMRUSetValueAnimated },
    };
    for (NSUInteger i = 0; i < sizeof(targets) / sizeof(targets[0]);
         i++) {
        Class cls = objc_getClass(targets[i].name.UTF8String);
        BOOL ownSet = cls && B5CClassOwnsSliderMethod(
            cls, @selector(setValue:), NO);
        BOOL ownAnim = cls && B5CClassOwnsSliderMethod(
            cls, @selector(setValue:animated:), YES);
        BOOL okSet = ownSet && MMSwizzle(cls, @selector(setValue:),
            targets[i].setValue, targets[i].origSetValue);
        BOOL okAnim = ownAnim && MMSwizzle(
            cls, @selector(setValue:animated:),
            targets[i].setValueAnimated,
            targets[i].origSetValueAnimated);
        B5CSliderLog([NSString stringWithFormat:
            @"install cls=%@ exists=%d ownSetValue=%d okSetValue=%d "
             "origSetValue=%p ownAnimated=%d okAnimated=%d "
             "origAnimated=%p",
            targets[i].name, cls != Nil, ownSet, okSet,
            (void *)*targets[i].origSetValue, ownAnim, okAnim,
            (void *)*targets[i].origSetValueAnimated]);
    }
}

#pragma mark - Crane右滑直达该应用设置(程序化导航)
// 深链path段与Crane Root.plist identifier(无id时取label
// APPLICATIONS)不匹配且openURL success不代表路径解析,
// 进设置没进该应用页。改:SB写pending+拉起Preferences,
// Preferences进程内按specifier结构逐级模拟点选(AltList
// 应用页specifier identifier=bundleID已实锤)。
// 原版入口:label=应用多开、bundle=com.opa334.craneprefs/
// CranePrefs、detail=CRPRootListController、无 identifier。
static NSArray<NSString *> *B5CCranePendingPaths(void) {
    NSMutableArray *paths = [NSMutableArray array];
    NSString *root = B5CJBRoot();
    if (root) [paths addObject:[root stringByAppendingString:@"/var/mobile/Library/Preferences/com.systembox.pending.plist"]];
    [paths addObject:@"/var/jb/var/mobile/Library/Preferences/com.systembox.pending.plist"];
    [paths addObject:@"/var/mobile/Library/Preferences/com.systembox.pending.plist"];
    return paths;
}
static BOOL B5CIsPreferences(void) {
    return [MMBundleID() isEqualToString:@"com.apple.Preferences"];
}
static NSString *B5CSpecStr(id spec, SEL sel) {
    return B5CStr(B5CMsgId(spec, sel));
}
static id B5CSpecProp(id spec, NSString *key) {
    return B5CMsgId1(spec, @selector(propertyForKey:), key);
}
// specifier property 降级:NSString 原样;NSBundle 取
// bundleIdentifier+bundlePath(旧版降级成类名 "NSBundle",
// bundle 含 Crane 永远不成立);Class 取类名(detail 即此类);
// 其余取 description 供探针辨认。nil 返回空串。
static NSString *B5CPropStr(id prop) {
    if (!prop) return @"";
    if ([prop isKindOfClass:[NSString class]]) return prop;
    if ([prop isKindOfClass:[NSBundle class]]) {
        NSBundle *bundle = (NSBundle *)prop;
        return [NSString stringWithFormat:@"%@ %@",
            bundle.bundleIdentifier ?: @"",
            bundle.bundlePath ?: @""];
    }
    if (object_isClass(prop))
        return NSStringFromClass((Class)prop) ?: @"";
    @try { return [prop description] ?: @""; }
    @catch (__unused NSException *e) {
        return NSStringFromClass([prop class]) ?: @"";
    }
}
static UINavigationController *B5CFindNav(UIViewController *vc) {
    if (!vc) return nil;
    if ([vc isKindOfClass:[UINavigationController class]])
        return (UINavigationController *)vc;
    if (vc.navigationController) return vc.navigationController;
    for (UIViewController *child in vc.childViewControllers) {
        UINavigationController *nav = B5CFindNav(child);
        if (nav) return nav;
    }
    return B5CFindNav(vc.presentedViewController);
}
static UIViewController *B5CCraneTopVC(void) {
    for (UIScene *scene in
         [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *win in ((UIWindowScene *)scene).windows) {
            UINavigationController *nav =
                B5CFindNav(win.rootViewController);
            if (nav) return nav.topViewController;
        }
    }
    return nil;
}
static BOOL B5CSelectSpecifier(UIViewController *top, id spec,
                               NSArray *specs) {
    NSUInteger idx = [specs indexOfObject:spec];
    if (idx == NSNotFound) return NO;
    NSIndexPath *ip = nil;
    SEL ipSel = @selector(indexPathForIndex:);
    if ([top respondsToSelector:ipSel] &&
        B5CReturnType(top, ipSel) == '@')
        ip = ((id (*)(id, SEL, NSInteger))objc_msgSend)(
            top, ipSel, (NSInteger)idx);
    if (!ip) ip = [NSIndexPath indexPathForRow:(NSInteger)idx
                                     inSection:0];
    id table = B5CMsgId(top, @selector(table));
    if (![table isKindOfClass:[UITableView class]]) {
        // 找子视图里的table
        NSMutableArray *stack =
            [NSMutableArray arrayWithObject:top.view ?: @[]];
        while (stack.count && !table) {
            id v = stack.lastObject; [stack removeLastObject];
            if ([v isKindOfClass:[UITableView class]]) table = v;
            else if ([v isKindOfClass:[UIView class]])
                [stack addObjectsFromArray:[v subviews]];
        }
    }
    SEL selSel = @selector(tableView:didSelectRowAtIndexPath:);
    if (![top respondsToSelector:selSel]) {
        // 兜底:直接走 specifier 的 controller/action
        id controller = B5CMsgId(top, @selector(controller));
        SEL actionSel = NSSelectorFromString(@"performActionForSpecifier:");
        if (controller && [controller respondsToSelector:actionSel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(controller, actionSel, spec);
                return YES;
            } @catch (__unused NSException *e) { return NO; }
        }
        return NO;
    }
    @try {
        ((void (*)(id, SEL, id, id))objc_msgSend)(
            top, selSel, table, ip);
        return YES;
    } @catch (__unused NSException *e) { return NO; }
}
static int b5cCraneNavStage; // 0入口 1应用列表 2应用页 3完成
static NSString *b5cCraneNavBid;
static int b5cCraneNavTries;
static int b5cCraneNavGeneration; // 并发链校验:旧链步进直接丢弃
static NSString *b5cCraneEntrySegment; // 真实入口段 ident?:label
static NSString *b5cCraneLastConsumedKey; // bid|ts 消费去重
static NSString *B5CCranePercentEncode(NSString *segment) {
    NSMutableCharacterSet *allowed =
        [[NSCharacterSet alphanumericCharacterSet] mutableCopy];
    [allowed addCharactersInString:@"-._~"];
    return [segment stringByAddingPercentEncodingWithAllowedCharacters:
        allowed] ?: @"";
}
static void B5CCraneNavStep(int generation) {
    if (generation != b5cCraneNavGeneration) return;
    if (b5cCraneNavStage >= 3 || !b5cCraneNavBid.length) return;
    if (++b5cCraneNavTries > 60) { // 超时兜底深链
        // root 用记住的真实入口段,缺省应用多开,不再写死 Crane;
        // 段与 bid 都百分号编码(中文/斜杠)。
        NSString *rootSegment =
            b5cCraneEntrySegment.length ? b5cCraneEntrySegment
                                        : @"应用多开";
        NSString *url = [NSString stringWithFormat:
            @"prefs:root=%@&path=APPLICATIONS/%@",
            B5CCranePercentEncode(rootSegment),
            B5CCranePercentEncode(b5cCraneNavBid)];
        b5cCraneNavStage = 3;
        B5CCraneLog([NSString stringWithFormat:
            @"fallback gen=%d url=%@ bid=%@",
            generation, url, b5cCraneNavBid]);
        [[UIApplication sharedApplication]
            openURL:[NSURL URLWithString:url] options:@{}
            completionHandler:^(BOOL success) {
                B5CCraneLog([NSString stringWithFormat:
                    @"fallback gen=%d open success=%d url=%@",
                    generation, success, url]);
            }];
        return;
    }
    UIViewController *top = B5CCraneTopVC();
    NSString *topClass = NSStringFromClass([top class]) ?: @"-";
    // 已在 Crane(CRP)/AltList(ATL)页内时不再匹配入口 prio1,
    // 防页内同名条目把导航带回入口打转。
    BOOL insideCrane = [topClass hasPrefix:@"CRP"] ||
                       [topClass hasPrefix:@"ATL"];
    NSArray *specs = B5CMsgId(top, @selector(specifiers));
    BOOL acted = NO;
    int bestPrio = 0;
    int bestScore = -1;
    id bestSpec = nil;
    NSString *bestIdent = nil;
    NSString *bestLabel = nil;
    NSMutableArray<NSString *> *treeLines = [NSMutableArray array];
    NSUInteger matchedCount = 0;
    if ([specs isKindOfClass:[NSArray class]]) {
        NSUInteger idx = 0;
        for (id spec in specs) {
            NSString *ident = B5CSpecStr(spec, @selector(identifier));
            NSString *label = B5CSpecStr(spec, @selector(name));
            NSString *bundleStr =
                B5CPropStr(B5CSpecProp(spec, @"bundle"));
            NSString *detailStr =
                B5CPropStr(B5CSpecProp(spec, @"detail"));
            id appId = B5CSpecProp(spec, @"applicationIdentifier");
            NSString *hay = [[NSString stringWithFormat:
                @"%@ %@ %@ %@", ident ?: @"", label ?: @"",
                bundleStr, detailStr] lowercaseString];
            // 无状态优先级:当前页有该应用 spec 直接点(直达
            // Gemini 页);否则应用列表入口;否则 Crane 入口。
            // 旧分阶段在已停 Crane/列表页时找不到入口空转超时。
            int prio = 0;
            int score = 0;
            if ([ident isEqualToString:b5cCraneNavBid] ||
                [appId isEqual:b5cCraneNavBid])
                prio = 3;
            else if ([detailStr containsString:
                          @"ApplicationListSubcontroller"] ||
                     [ident isEqualToString:@"APPLICATIONS"] ||
                     [ident isEqualToString:@"Applications"])
                prio = 2;
            else if (!insideCrane &&
                     ([label isEqualToString:@"应用多开"] ||
                      [label isEqualToString:@"Crane"] ||
                      [hay containsString:@"crane"])) {
                prio = 1;
                // 同 prio1 多候选时精确入口优先于 hay 泛匹配。
                if ([label isEqualToString:@"应用多开"] ||
                    [label isEqualToString:@"Crane"])
                    score += 4;
                if ([hay containsString:@"craneprefs"]) score += 4;
                if ([detailStr isEqualToString:
                        @"CRPRootListController"])
                    score += 2;
            }
            BOOL hayMatched = [hay containsString:@"crane"] ||
                [hay containsString:@"应用多开"];
            if (hayMatched) matchedCount++;
            // tree 候选:只打 hay 含 crane/应用多开 条目;
            // Crane 根页(CRP)全打。
            if (hayMatched || [topClass hasPrefix:@"CRP"])
                [treeLines addObject:[NSString stringWithFormat:
                    @"tree gen=%d top=%@ idx=%lu ident=%@ label=%@ "
                     "bundle=%@ detail=%@ prio=%d",
                    generation, topClass, (unsigned long)idx,
                    ident ?: @"-", label ?: @"-", bundleStr,
                    detailStr, prio]];
            if (prio > bestPrio ||
                (prio == 1 && prio == bestPrio &&
                 score > bestScore)) {
                bestPrio = prio;
                bestScore = score;
                bestSpec = spec;
                bestIdent = ident;
                bestLabel = label;
            }
            idx++;
        }
        // tree 探针按签名去重(同页同候选每 0.35s 重打会冲掉
        // 300 行环形日志):top/总数/匹配数/最佳变化才打。
        static NSString *lastTreeSig;
        NSString *treeSig = [NSString stringWithFormat:
            @"%d|%@|%lu|%lu|%d|%@|%@",
            generation, topClass, (unsigned long)specs.count,
            (unsigned long)matchedCount, bestPrio,
            bestIdent ?: @"-", bestLabel ?: @"-"];
        if (![treeSig isEqualToString:lastTreeSig]) {
            lastTreeSig = [treeSig copy];
            B5CCraneLog([NSString stringWithFormat:
                @"tree gen=%d top=%@ total=%lu candidates=%lu",
                generation, topClass, (unsigned long)specs.count,
                (unsigned long)matchedCount]);
            for (NSString *line in treeLines) B5CCraneLog(line);
        }
        if (bestSpec) {
            if (bestPrio == 1) {
                // 记住真实入口段 ident?:label,供深链兜底 root。
                NSString *segment = bestIdent.length ? bestIdent
                                                     : bestLabel;
                if (segment.length)
                    b5cCraneEntrySegment = [segment copy];
            }
            NSUInteger bestIdx = [specs indexOfObject:bestSpec];
            acted = B5CSelectSpecifier(top, bestSpec, specs);
            B5CCraneLog([NSString stringWithFormat:
                @"select gen=%d top=%@ prio=%d idx=%lu ident=%@ "
                 "label=%@ acted=%d entrySegment=%@",
                generation, topClass, bestPrio,
                (unsigned long)bestIdx, bestIdent ?: @"-",
                bestLabel ?: @"-", acted,
                b5cCraneEntrySegment ?: @"-"]);
            if (acted) {
                if (bestPrio == 3) b5cCraneNavStage = 3;
                else b5cCraneNavStage = bestPrio;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(0.4 * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{
                        UIViewController *after = B5CCraneTopVC();
                        NSArray *afterSpecs =
                            B5CMsgId(after, @selector(specifiers));
                        B5CCraneLog([NSString stringWithFormat:
                            @"topAfter gen=%d currentGen=%d top=%@ "
                             "specs=%lu stage=%d",
                            generation, b5cCraneNavGeneration,
                            NSStringFromClass([after class]) ?: @"-",
                            (unsigned long)([afterSpecs
                                isKindOfClass:[NSArray class]]
                                ? afterSpecs.count : 0),
                            b5cCraneNavStage]);
                    });
            }
        }
    }
    B5CCraneLog([NSString stringWithFormat:
        @"nav gen=%d top=%@ specs=%lu bestPrio=%d bestIdent=%@ "
         "bestLabel=%@ acted=%d stage=%d tries=%d bid=%@",
        generation, topClass,
        (unsigned long)([specs isKindOfClass:[NSArray class]]
            ? specs.count : 0),
        bestPrio, bestIdent ?: @"-", bestLabel ?: @"-", acted,
        b5cCraneNavStage, b5cCraneNavTries, b5cCraneNavBid]);
    if (b5cCraneNavStage < 3)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.35 * NSEC_PER_SEC)),
            dispatch_get_main_queue(),
            ^{ B5CCraneNavStep(generation); });
}
// 消费即清:CF pendingBundleID+pendingTime 与三路径文件全删,
// 防 Darwin/DidBecomeActive 重复触发同一 pending 重起导航链。
static void B5CCraneClearPending(void) {
    CFPreferencesSetAppValue(CFSTR("pendingBundleID"), NULL,
                             CFSTR("com.systembox.pending"));
    CFPreferencesSetAppValue(CFSTR("pendingTime"), NULL,
                             CFSTR("com.systembox.pending"));
    CFPreferencesAppSynchronize(CFSTR("com.systembox.pending"));
    for (NSString *path in B5CCranePendingPaths())
        [[NSFileManager defaultManager] removeItemAtPath:path
                                                   error:nil];
}
static void B5CCraneCheckPending(void) {
    if (!B5CIsPreferences()) return;
    CFPreferencesAppSynchronize(CFSTR("com.systembox.pending"));
    id bid = CFBridgingRelease(CFPreferencesCopyAppValue(
        CFSTR("pendingBundleID"), CFSTR("com.systembox.pending")));
    id ts = CFBridgingRelease(CFPreferencesCopyAppValue(
        CFSTR("pendingTime"), CFSTR("com.systembox.pending")));
    NSString *src = @"none";
    if ([bid isKindOfClass:[NSString class]] && [bid length])
        src = @"cf";
    else {
        for (NSString *path in B5CCranePendingPaths()) {
            NSDictionary *d =
                [NSDictionary dictionaryWithContentsOfFile:path];
            if ([d[@"pendingBundleID"] isKindOfClass:[NSString class]] &&
                [d[@"pendingBundleID"] length]) {
                bid = d[@"pendingBundleID"];
                ts = d[@"pendingTime"];
                src = [NSString stringWithFormat:@"file:%@", path];
                break;
            }
        }
    }
    double age = [ts isKindOfClass:[NSNumber class]]
        ? [NSDate date].timeIntervalSince1970 - [ts doubleValue]
        : -1;
    NSString *decision = nil;
    if (![bid isKindOfClass:[NSString class]] || ![bid length]) {
        decision = @"no-bid";
    } else if ([ts isKindOfClass:[NSNumber class]] &&
               fabs(age) > 30) {
        decision = @"stale-clear";
        B5CCraneClearPending();
    } else {
        NSString *key = [NSString stringWithFormat:@"%@|%@",
            bid, [ts isKindOfClass:[NSNumber class]] ? ts : @"-"];
        BOOL chainUnfinished = b5cCraneNavStage < 3 &&
            b5cCraneNavBid.length > 0;
        // 同 bid|ts 且链未完成不重起;同 bid 链未完成同样不重起
        // (CF 与文件双写 ts 差毫秒,key 可能不等,目标相同)。
        if (chainUnfinished &&
            ([key isEqualToString:b5cCraneLastConsumedKey] ||
             [bid isEqualToString:b5cCraneNavBid])) {
            decision = @"dedup-unfinished";
            B5CCraneClearPending();
        } else {
            decision = @"accept";
            b5cCraneLastConsumedKey = [key copy];
            B5CCraneClearPending();
            b5cCraneNavBid = [bid copy];
            b5cCraneNavStage = 0;
            b5cCraneNavTries = 0;
            int generation = ++b5cCraneNavGeneration;
            dispatch_async(dispatch_get_main_queue(),
                ^{ B5CCraneNavStep(generation); });
        }
    }
    B5CCraneLog([NSString stringWithFormat:
        @"checkPending src=%@ bid=%@ ts=%@ age=%.1f decision=%@ "
         "gen=%d stage=%d",
        src, bid ?: @"-", ts ?: @"-", age, decision,
        b5cCraneNavGeneration, b5cCraneNavStage]);
}
static void B5CCranePendingChanged(CFNotificationCenterRef c, void *o,
                                   CFStringRef n, const void *obj,
                                   CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(),
                   ^{ B5CCraneCheckPending(); });
}
static void B5CInstallCraneNav(void) {
    static BOOL installed;
    B5CCraneLog([NSString stringWithFormat:
        @"navInstall already=%d", installed]);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        installed = YES;
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            B5CCranePendingChanged,
            CFSTR("com.systembox.crane.openAppSettings"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:[NSOperationQueue mainQueue]
            usingBlock:^(__unused NSNotification *note) {
                B5CCraneCheckPending();
            }];
    });
    B5CCraneCheckPending();
}

void MMInstallBatch5C(void) {
    @autoreleasepool {
        MMGateReload();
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
            B5CInstallSliderTick();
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
        } else if (B5CIsPreferences()) {
            B5CInstallCraneNav();
            // 不再装 B5CInstallUISliderTick:Preferences 内
            // PSSliderCell 滑条 tracking 路径不走此 hook(必死),
            // 且与 SystemBoxPrefs 自有 setValue:/sendActions:
            // tick 双播。函数保留供 SpringBoard 分支
            // B5CInstallSliderTick 使用。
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
