// 系统军刀并入批次2: Evanesco(不活动后清除主屏幕) +
// OneNotificationListFFS(锁屏通知可见) +
// NotiflyX(横屏弹幕通知)。逆向自原 deb,仅 SpringBoard 注入。
// 开关(默认开,缺键=开): evanescoEnabled / oneNotificationListEnabled /
// notiflyxEnabled。关时各 hook 走原逻辑并还原已改状态。
// 私有类全部 objc_getClass/NSClassFromString 动态查找;签名类型严谨。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <math.h>
#import "MergedMore.h"

void MMInstallBatch2(void);
void MMInstallBatch2Ctor(void);

// ---------- 通用安全发送 ----------
static id MM2Msg(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); } @catch (__unused NSException *e) { return nil; }
}
static id MM2Msg1(id obj, SEL sel, id a) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    @try { return ((id (*)(id, SEL, id))objc_msgSend)(obj, sel, a); } @catch (__unused NSException *e) { return nil; }
}
static BOOL MM2Bool(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); } @catch (__unused NSException *e) { return NO; }
}
static NSInteger MM2Int(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return 0;
    @try { return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel); } @catch (__unused NSException *e) { return 0; }
}
static void MM2Void1(id obj, SEL sel, id a) {
    if (!obj || ![obj respondsToSelector:sel]) return;
    @try { ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, a); } @catch (__unused NSException *e) {}
}
static void MM2VoidBool(id obj, SEL sel, BOOL v) {
    if (!obj || ![obj respondsToSelector:sel]) return;
    @try { ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, sel, v); } @catch (__unused NSException *e) {}
}
static id MM2Ivar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    if (!iv) return nil;
    const char *type = ivar_getTypeEncoding(iv);
    if (!type || (type[0] != '@' && type[0] != '#')) return nil;
    ptrdiff_t offset = ivar_getOffset(iv);
    if (offset < 0 || (size_t)offset + sizeof(void *) >
        class_getInstanceSize(object_getClass(obj))) return nil;
    void *raw = *(void **)((char *)(__bridge void *)obj + offset);
    __unsafe_unretained id v = (__bridge id)raw;
    return (v && (uintptr_t)(__bridge const void *)v >= 0x10000)
        ? v : nil;
}
static id MM2Shared(NSString *clsName) {
    Class c = NSClassFromString(clsName);
    if (!c) return nil;
    id v = MM2Msg(c, @selector(sharedInstanceIfExists));
    if (v) return v;
    return MM2Msg(c, @selector(sharedInstance));
}
// 只取已存在实例,绝不触发创建。原版 OneNotificationListFFS 二进制
// 只有 sharedInstanceIfExists、没有 sharedInstance:锁屏通知钩子在
// SBLockScreenManager 的 dispatch_once 创建中途被调用(CSCoverSheet
// init -> revealNotificationHistory -> isListDisplayStyleHidden...),
// 此时 IfExists 返回 nil,若再兜底 sharedInstance 会重入同一
// dispatch_once,libdispatch 递归锁断言崩溃卡注销(CI #119 日志实锤)。
static id MM2SharedIfExists(NSString *clsName) {
    Class c = NSClassFromString(clsName);
    if (!c) return nil;
    return MM2Msg(c, @selector(sharedInstanceIfExists));
}
static BOOL MM2IsKind(id obj, NSString *clsName) {
    Class c = NSClassFromString(clsName);
    return c && obj && [obj isKindOfClass:c];
}
static NSInteger MM2OSMajor(void) {
    return [NSProcessInfo processInfo].operatingSystemVersion.majorVersion;
}

// ============================================================
// 1) Evanesco 不活动后清除主屏幕
// 原版: enabled/hideDock/hideStatusBar 默认开, fadeAmount=0,
// timeDelay 代码 fallback 3、postinst 固化 30 -> 合并固化 30 秒。
// ============================================================
static BOOL MM2EvOn(void) { return MMOn(@"evanescoEnabled"); }

@interface MM2Evanesco : NSObject
@property (nonatomic, strong) NSTimer *idleTimer;
@property (nonatomic) BOOL spellApplied, homeActive, screenOff, preventDockFloatUp;
@property (nonatomic) NSInteger editDepth;
@property (nonatomic) CGFloat savedIconAlpha;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *savedDockAlphas;
@property (nonatomic, strong) id statusAssertion;
+ (instancetype)shared;
- (void)activate; - (void)deactivate; - (void)tearDown;
- (void)noteUserActive; - (void)beginEditing; - (void)endEditing;
- (void)startTimer; - (void)stopTimer; - (void)timerFired:(NSTimer *)t;
- (void)castSpell; - (void)removeSpellAnimated:(BOOL)animated;
- (void)reloadSettings;
@end

@implementation MM2Evanesco
+ (instancetype)shared {
    static MM2Evanesco *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MM2Evanesco new]; s.savedIconAlpha = 1.0; s.savedDockAlphas = [NSMutableArray array]; });
    return s;
}
- (void)stopTimer { [self.idleTimer invalidate]; self.idleTimer = nil; }
- (void)startTimer {
    [self stopTimer];
    if (!MM2EvOn() || !self.homeActive || self.screenOff || self.editDepth > 0) return;
    self.idleTimer = [NSTimer scheduledTimerWithTimeInterval:30.0 target:self
        selector:@selector(timerFired:) userInfo:nil repeats:NO];
}
- (void)timerFired:(NSTimer *)t { self.idleTimer = nil; [self castSpell]; }
- (void)activate { self.homeActive = YES; self.screenOff = NO; [self startTimer]; }
- (void)deactivate {
    self.homeActive = NO; [self stopTimer];
    if (self.spellApplied) [self removeSpellAnimated:YES];
}
- (void)tearDown {
    self.screenOff = YES; self.homeActive = NO; [self stopTimer];
    if (self.spellApplied) [self removeSpellAnimated:NO];
}
- (void)noteUserActive {
    if (self.spellApplied) [self removeSpellAnimated:YES];
    [self startTimer];
}
- (void)beginEditing { self.editDepth++; [self stopTimer]; }
- (void)endEditing { if (self.editDepth > 0) self.editDepth--; [self startTimer]; }
- (void)reloadSettings {
    if (!MM2EvOn() && self.spellApplied) [self removeSpellAnimated:YES];
    [self startTimer];
}
- (id)rootFolderController {
    id ic = MM2Shared(@"SBIconController");
    return ic ? MM2Msg(ic, NSSelectorFromString(@"_rootFolderController")) : nil;
}
- (NSArray<UIView *> *)dockViewsForRoot:(id)root {
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    id dockList = MM2Msg(root, NSSelectorFromString(@"dockListView"));
    if ([dockList isKindOfClass:[UIView class]]) [views addObject:dockList];
    id content = MM2Msg(root, NSSelectorFromString(@"contentView"));
    id dockView = MM2Msg(content, NSSelectorFromString(@"dockView"));
    if ([dockView isKindOfClass:[UIView class]] && ![views containsObject:dockView]) [views addObject:dockView];
    id windows = nil;
    @try { windows = [[UIApplication sharedApplication] valueForKey:@"windows"]; } @catch (__unused NSException *e) {}
    for (id w in ([windows isKindOfClass:[NSArray class]] ? windows : @[])) {
        if ([w isKindOfClass:[UIView class]] &&
            [NSStringFromClass([w class]) containsString:@"FloatingDock"]) [views addObject:w];
    }
    return views;
}
- (void)setPageControlHidden:(BOOL)hidden on:(id)contentView {
    MM2VoidBool(contentView, NSSelectorFromString(@"setPageControlHidden:"), hidden);
}
- (UIWindow *)statusBarWindow {
    id w = nil;
    @try { w = [[UIApplication sharedApplication] valueForKey:@"statusBarWindow"]; } @catch (__unused NSException *e) {}
    return [w isKindOfClass:[UIWindow class]] ? w : nil;
}
- (void)setStatusBarHidden:(BOOL)hidden {
    UIWindow *w = [self statusBarWindow];
    if (w) { w.hidden = hidden; return; }
    id mgr = MM2Shared(@"SBAppStatusBarAssertionManager");
    if (!mgr) return;
    if (hidden) {
        if (self.statusAssertion) return;
        Class ac = NSClassFromString(@"SBAppStatusBarSettingsAssertion");
        if (!ac) return;
        id assertion = nil;
        @try {
            assertion = ((id (*)(id, SEL, BOOL, NSInteger, id))objc_msgSend)(
                [ac alloc], NSSelectorFromString(@"initWithStatusBarHidden:atLevel:reason:"),
                YES, (NSInteger)5, @"Evanesco");
        } @catch (__unused NSException *e) {}
        if (!assertion) return;
        self.statusAssertion = assertion;
        MM2Void1(mgr, NSSelectorFromString(@"_addStatusBarSettingsAssertion:"), assertion);
    } else if (self.statusAssertion) {
        MM2Void1(mgr, NSSelectorFromString(@"_removeStatusBarSettingsAssertion:"), self.statusAssertion);
        self.statusAssertion = nil;
    }
}
- (void)castSpell {
    if (self.spellApplied || !MM2EvOn() || !self.homeActive || self.screenOff || self.editDepth > 0) return;
    id root = [self rootFolderController];
    if (!root) return;
    id iconList = MM2Msg(root, NSSelectorFromString(@"currentIconListView"));
    NSArray<UIView *> *dockViews = [self dockViewsForRoot:root];
    self.savedIconAlpha = [iconList isKindOfClass:[UIView class]] ? [(UIView *)iconList alpha] : 1.0;
    [self.savedDockAlphas removeAllObjects];
    for (UIView *v in dockViews) [self.savedDockAlphas addObject:@(v.alpha)];
    [UIView animateWithDuration:0.35 animations:^{
        if ([iconList isKindOfClass:[UIView class]]) [(UIView *)iconList setAlpha:0.0];
        for (UIView *v in dockViews) v.alpha = 0.0; // hideDock=YES, fadeAmount=0
    }];
    [self setStatusBarHidden:YES]; // hideStatusBar=YES
    [self setPageControlHidden:YES on:MM2Msg(root, NSSelectorFromString(@"contentView"))];
    self.preventDockFloatUp = YES;
    self.spellApplied = YES;
}
- (void)removeSpellAnimated:(BOOL)animated {
    if (!self.spellApplied) return;
    id root = [self rootFolderController];
    id iconList = root ? MM2Msg(root, NSSelectorFromString(@"currentIconListView")) : nil;
    NSArray<UIView *> *dockViews = root ? [self dockViewsForRoot:root] : @[];
    CGFloat savedIcon = self.savedIconAlpha;
    NSArray<NSNumber *> *savedDock = [self.savedDockAlphas copy];
    void (^restore)(void) = ^{
        if ([iconList isKindOfClass:[UIView class]]) [(UIView *)iconList setAlpha:savedIcon];
        [dockViews enumerateObjectsUsingBlock:^(UIView *v, NSUInteger i, BOOL *stop) {
            v.alpha = i < savedDock.count ? savedDock[i].doubleValue : 1.0;
        }];
    };
    if (animated) [UIView animateWithDuration:0.25 animations:restore]; else restore();
    [self setStatusBarHidden:NO];
    if (root) [self setPageControlHidden:NO on:MM2Msg(root, NSSelectorFromString(@"contentView"))];
    self.preventDockFloatUp = NO;
    self.spellApplied = NO;
}
@end

static IMP MM2EvOrigLaunch, MM2EvOrigFront, MM2EvOrigSendEvent, MM2EvOrigHomeUp,
    MM2EvOrigHomeDouble, MM2EvOrigDockProgress, MM2EvOrigUnlock, MM2EvOrigScreenOff,
    MM2EvOrigEditing;
static void MM2EvLaunch(id self, SEL _cmd, id app) {
    if (MM2EvOrigLaunch) ((void (*)(id, SEL, id))MM2EvOrigLaunch)(self, _cmd, app);
    if (MM2EvOn()) [[MM2Evanesco shared] activate];
}
static void MM2EvFront(id self, SEL _cmd, id app) {
    if (MM2EvOrigFront) ((void (*)(id, SEL, id))MM2EvOrigFront)(self, _cmd, app);
    if (!MM2EvOn()) return;
    if (app && MM2IsKind(app, @"SBApplication")) [[MM2Evanesco shared] deactivate];
    else if (!app) [[MM2Evanesco shared] activate];
}
static void MM2EvSendEvent(id self, SEL _cmd, UIEvent *event) {
    if (MM2EvOrigSendEvent) ((void (*)(id, SEL, UIEvent *))MM2EvOrigSendEvent)(self, _cmd, event);
    if (!MM2EvOn()) return;
    NSSet<UITouch *> *touches = event.allTouches;
    if (touches.count > 0 && touches.anyObject.phase == UITouchPhaseBegan)
        [[MM2Evanesco shared] noteUserActive];
}
static BOOL MM2EvHomeUp(id self, SEL _cmd) {
    if (MM2EvOn()) [[MM2Evanesco shared] noteUserActive];
    return MM2EvOrigHomeUp ? ((BOOL (*)(id, SEL))MM2EvOrigHomeUp)(self, _cmd) : NO;
}
static BOOL MM2EvHomeDouble(id self, SEL _cmd) {
    if (MM2EvOn()) [[MM2Evanesco shared] noteUserActive];
    return MM2EvOrigHomeDouble ? ((BOOL (*)(id, SEL))MM2EvOrigHomeDouble)(self, _cmd) : NO;
}
static void MM2EvDockProgress(id self, SEL _cmd, double progress, BOOL animated,
                              BOOL interactive, id completion) {
    // 原版 completion 被误传 self,此处正确传参(见 report)。
    if (MM2EvOn() && [MM2Evanesco shared].preventDockFloatUp) return;
    if (MM2EvOrigDockProgress)
        ((void (*)(id, SEL, double, BOOL, BOOL, id))MM2EvOrigDockProgress)(
            self, _cmd, progress, animated, interactive, completion);
}
static void MM2EvUnlock(id self, SEL _cmd, NSInteger source) {
    if (MM2EvOrigUnlock) ((void (*)(id, SEL, NSInteger))MM2EvOrigUnlock)(self, _cmd, source);
    if (MM2EvOn()) [[MM2Evanesco shared] activate];
}
static void MM2EvScreenOff(id self, SEL _cmd, BOOL screenOff, BOOL autoUnlock, NSInteger source) {
    if (MM2EvOrigScreenOff)
        ((void (*)(id, SEL, BOOL, BOOL, NSInteger))MM2EvOrigScreenOff)(self, _cmd, screenOff, autoUnlock, source);
    if (!MM2EvOn()) return;
    if (screenOff) [[MM2Evanesco shared] tearDown];
    else [[MM2Evanesco shared] activate];
}
static void MM2EvEditing(id self, SEL _cmd, BOOL editing, BOOL animated) {
    if (MM2EvOrigEditing) ((void (*)(id, SEL, BOOL, BOOL))MM2EvOrigEditing)(self, _cmd, editing, animated);
    if (!MM2EvOn()) return;
    if (editing) [[MM2Evanesco shared] beginEditing];
    else [[MM2Evanesco shared] endEditing];
}
static void MM2InstallEvanesco(void) {
    struct { const char *cls; const char *sel; IMP imp; IMP *orig; } hooks[] = {
        {"SpringBoard", "applicationDidFinishLaunching:", (IMP)MM2EvLaunch, &MM2EvOrigLaunch},
        {"SpringBoard", "frontDisplayDidChange:", (IMP)MM2EvFront, &MM2EvOrigFront},
        {"SBHomeScreenWindow", "sendEvent:", (IMP)MM2EvSendEvent, &MM2EvOrigSendEvent},
        {"SBUIController", "handleHomeButtonSinglePressUp", (IMP)MM2EvHomeUp, &MM2EvOrigHomeUp},
        {"SBUIController", "handleHomeButtonDoublePressDown", (IMP)MM2EvHomeDouble, &MM2EvOrigHomeDouble},
        {"SBFloatingDockRootViewController",
         "setPresentationProgress:animated:interactive:withCompletion:",
         (IMP)MM2EvDockProgress, &MM2EvOrigDockProgress},
        {"CSCoverSheetViewController", "finishUIUnlockFromSource:", (IMP)MM2EvUnlock, &MM2EvOrigUnlock},
        {"CSCoverSheetViewController", "setInScreenOffMode:forAutoUnlock:fromUnlockSource:",
         (IMP)MM2EvScreenOff, &MM2EvOrigScreenOff},
        {"SBFolderController", "setEditing:animated:", (IMP)MM2EvEditing, &MM2EvOrigEditing},
    };
    for (unsigned i = 0; i < sizeof(hooks) / sizeof(hooks[0]); i++) {
        Class c = objc_getClass(hooks[i].cls);
        if (c) MMSwizzle(c, sel_registerName(hooks[i].sel), hooks[i].imp, hooks[i].orig);
    }
    if (!MM2EvOn()) [[MM2Evanesco shared] reloadSettings];
}

// ============================================================
// 2) OneNotificationListFFS 锁屏通知可见
// 原版 enabled 默认开; iOS15/16/17 三套 hook。下拉清除已按用户要求移除。
// 核心: 通知不迁入 history、displayStyle=0、history 永不 revealed,
// 分组默认折叠、用户展开的堆叠在当前 generation 内保持展开。
// ============================================================
static BOOL MM2ONLOn(void) { return MMOn(@"oneNotificationListEnabled"); }
static NSUInteger MM2ONLGeneration = 0;
static NSHashTable *MM2ONLGroups = nil; // weak
static const char *MM2ONLGenKey = "ONLiOS17UserExpandedStackGeneration";
static const char *MM2ONLAllowKey = "ONLiOS17UserExpansionAllowed";
static const char *MM2ONL16Key = "ONLiOS16UserExpandedStack";
static const char *MM2ONLAllow16Key = "ONLiOS16UserExpansionAllowed";

static void MM2ONLBumpGeneration(void) {
    MM2ONLGeneration = MAX(MM2ONLGeneration + 1, (NSUInteger)1);
}
static BOOL MM2ONLIsStack(id group) { // orderedRequests.count > 1
    if (![group respondsToSelector:NSSelectorFromString(@"orderedRequests")]) return NO;
    id reqs = MM2Msg(group, NSSelectorFromString(@"orderedRequests"));
    return [reqs respondsToSelector:@selector(count)] && [reqs count] > 1;
}
static void MM2ONLScheduleSync(void);
static void MM2ONLRegisterGroup(id group) {
    if (!group || MM2OSMajor() == 16) return; // iOS16 原版无注册表
    if (!MM2ONLGroups) MM2ONLGroups = [NSHashTable weakObjectsHashTable];
    if ([MM2ONLGroups containsObject:group]) return;
    [MM2ONLGroups addObject:group];
    // 注销后首次进锁屏: 堆叠实际状态可能与 isGrouped 强制值不一致
    // (实际展开/isGrouped 报折叠), 布局按折叠算而 cell 停在展开位置
    // 造成错位堆叠, 之后同步过才正常。新组注册即安排对齐。
    MM2ONLScheduleSync();
}
static BOOL MM2ONLUserExpanded(id group) {
    if (MM2OSMajor() >= 17) {
        id v = objc_getAssociatedObject(group, MM2ONLGenKey);
        return [v isKindOfClass:[NSNumber class]] &&
               [v unsignedIntegerValue] == MM2ONLGeneration && MM2ONLGeneration > 0;
    }
    id v16 = objc_getAssociatedObject(group, MM2ONL16Key);
    return [v16 respondsToSelector:@selector(boolValue)] && [v16 boolValue];
}
static void MM2ONLMarkExpanded(id group) {
    MM2ONLRegisterGroup(group);
    if (MM2OSMajor() >= 17) {
        if (MM2ONLGeneration == 0) MM2ONLBumpGeneration();
        objc_setAssociatedObject(group, MM2ONLGenKey, @(MM2ONLGeneration),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!MM2ONLGroups) MM2ONLGroups = [NSHashTable weakObjectsHashTable];
        [MM2ONLGroups addObject:group];
    } else {
        objc_setAssociatedObject(group, MM2ONL16Key, [NSNumber numberWithBool:YES], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static void MM2ONLClearExpanded(id group) {
    objc_setAssociatedObject(group, MM2ONLGenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(group, MM2ONL16Key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [MM2ONLGroups removeObject:group];
}
static BOOL MM2ONLExpansionAllowed(id group) {
    id v = objc_getAssociatedObject(group,
        MM2OSMajor() == 16 ? MM2ONLAllow16Key : MM2ONLAllowKey);
    return [v respondsToSelector:@selector(boolValue)] && [v boolValue];
}
static void MM2ONLClearAllowed(id group) {
    objc_setAssociatedObject(group, MM2ONLAllow16Key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(group, MM2ONLAllowKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void MM2ONLAllowExpansionBriefly(id group) { // 原版: 置位后约 0.8s 清除
    const char *key = MM2OSMajor() == 16 ? MM2ONLAllow16Key : MM2ONLAllowKey;
    objc_setAssociatedObject(group, key, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak id weakGroup = group;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        objc_setAssociatedObject(weakGroup, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    });
}
static const char *MM2ONLTapKey = "ONLiOS16StackTapRecognizer";
static const char *MM2ONLExpandedTapKey = "ONLiOS16ExpandedCollapsedStackTap";
static void MM2ONLInstallStackTap(id group, id view) {
    // 原版 iOS16:setGroupListView/groupListView 后给 groupListView 挂
    // UITapGestureRecognizer(target=group, onl_handleStackGroupTap:),
    // cancels/delays 全 NO,关联对象防重复。旧版只加了 handler 方法
    // 没挂手势,折叠堆叠点按无反应根因。
    if (!group || ![view isKindOfClass:[UIView class]]) return;
    id existing = objc_getAssociatedObject(view, MM2ONLTapKey);
    if (MM2OSMajor() == 16) {
        // 原版 installTap: enabled+isStack 才挂,已有 return,不摘除
        if (!MM2ONLOn() || !MM2ONLIsStack(group)) return;
        if ([existing isKindOfClass:[UIGestureRecognizer class]]) return;
    } else if (!MM2ONLOn()) {
        // 关开关必须摘掉已挂手势:残留手势取消触摸会让通知点不动
        if ([existing isKindOfClass:[UIGestureRecognizer class]])
            [(UIView *)view removeGestureRecognizer:existing];
        objc_setAssociatedObject(view, MM2ONLTapKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if ([existing isKindOfClass:[UIGestureRecognizer class]]) {
        ((UIGestureRecognizer *)existing).cancelsTouchesInView = NO;
        return;
    }
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:group
                action:NSSelectorFromString(@"onl_handleStackGroupTap:")];
    // 照原版 cancels/delays 全 NO:同一次点按靠 ExpandedCollapsedStackTap
    // 标记+ShouldDefault 吞默认打开。YES 会取消系统触摸,堆叠判定对不上
    // 时 handler 早退、系统也收不到点按,多通知点按完全无反应(真机实锤)。
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    [(UIView *)view addGestureRecognizer:tap];
    objc_setAssociatedObject(view, MM2ONLTapKey, tap,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL MM2ONLCollapseGroup(id group) { // 经首条 request 的 _delegate 折叠
    if (!MM2ONLIsStack(group)) return NO;
    id reqs = MM2Msg(group, NSSelectorFromString(@"orderedRequests"));
    if (![reqs respondsToSelector:@selector(count)] || [reqs count] == 0) return NO;
    id first = [reqs objectAtIndex:0];
    id delegate = MM2Ivar(first, "_delegate");
    SEL sel = NSSelectorFromString(@"collapseGroupForNotificationRequest:withCompletion:");
    if (!delegate || ![delegate respondsToSelector:sel]) return NO;
    @try { ((void (*)(id, SEL, id, id))objc_msgSend)(delegate, sel, first, nil); }
    @catch (__unused NSException *e) { return NO; }
    return YES;
}
static BOOL MM2ONLCoverSheetVisible(void) {
    // SBCoverSheetWindow 可见(alpha>0.01) 或 presentationManager/lockScreen 状态
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in [(UIWindowScene *)scene windows]) {
            if ([NSStringFromClass([w class]) isEqualToString:@"SBCoverSheetWindow"] &&
                !w.hidden && w.alpha > 0.01) return YES;
        }
    }
    id mgr = MM2SharedIfExists(@"SBCoverSheetPresentationManager");
    if (mgr && (MM2Bool(mgr, NSSelectorFromString(@"isPresented")) ||
                MM2Bool(mgr, NSSelectorFromString(@"isTransitioning")))) return YES;
    id lock = MM2SharedIfExists(@"SBLockScreenManager");
    if (lock && (MM2Bool(lock, NSSelectorFromString(@"isLockScreenPresentationPending")) ||
                 MM2Bool(lock, NSSelectorFromString(@"isLockScreenActive")) ||
                 MM2Bool(lock, NSSelectorFromString(@"isLockScreenVisible")))) return YES;
    return NO;
}
static IMP MM2ONLOrigIsGrouped = NULL;
static BOOL MM2ONLRawIsGrouped(id group) {
    if (MM2ONLOrigIsGrouped) return ((BOOL (*)(id, SEL))MM2ONLOrigIsGrouped)(group, @selector(isGrouped));
    return MM2Bool(group, NSSelectorFromString(@"isGrouped"));
}
// 点按路径专用堆叠判定:折叠状态下 orderedRequests 可能只剩首条
// (其余被 coalescing 收起),只看 count>1 会误判单条,handler 早退
// 且 ShouldDefault 放行,点按无反应。raw isGrouped 为折叠即按堆叠处理。
static BOOL MM2ONLLooksStacked(id group) {
    if (!group || ![group respondsToSelector:
            NSSelectorFromString(@"orderedRequests")]) return NO;
    return MM2ONLIsStack(group) || MM2ONLRawIsGrouped(group);
}
// 锁屏重新出现时: bump generation 并把未被用户展开的堆叠重新折叠
static void MM2ONLRevealAll(void) {
    MM2ONLBumpGeneration();
    for (id group in [MM2ONLGroups allObjects]) {
        if (!MM2ONLIsStack(group)) continue;
        MM2ONLClearExpanded(group);
        if (!MM2ONLCollapseGroup(group) &&
            [group respondsToSelector:NSSelectorFromString(@"setGrouped:animated:")]) {
            @try { ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
                group, NSSelectorFromString(@"setGrouped:animated:"), YES, NO); }
            @catch (__unused NSException *e) {}
        }
    }
}
static void MM2ONLSyncGroupNow(id group) {
    if (!group || MM2OSMajor() == 16) return; // iOS16 原版无 sync
    // 开关关时也要同步一次:InstallStackTap 内摘掉残留手势
    { id v=MM2Ivar(group,"_groupListView"); if(v) MM2ONLInstallStackTap(group,v); }
    if (!MM2ONLOn()) return;
    if (!MM2ONLIsStack(group)) return;
    BOOL expanded = MM2ONLUserExpanded(group);
    BOOL changed = NO;
    if (MM2ONLRawIsGrouped(group) != !expanded &&
        [group respondsToSelector:NSSelectorFromString(@"setGrouped:animated:")]) {
        @try { ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
            group, NSSelectorFromString(@"setGrouped:animated:"), !expanded, NO);
            changed = YES; }
        @catch (__unused NSException *e) {}
    }
    if (changed) {
        id view = MM2Msg(group, NSSelectorFromString(@"groupListView"));
        if ([view isKindOfClass:[UIView class]]) {
            [(UIView *)view setNeedsLayout];
            [[(UIView *)view superview] setNeedsLayout];
        }
    }
}
static BOOL MM2ONLSyncScheduled = NO;
static void MM2ONLScheduleSync(void) {
    if (MM2OSMajor() == 16 || MM2ONLSyncScheduled) return;
    MM2ONLSyncScheduled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        MM2ONLSyncScheduled = NO;
        if (!MM2ONLOn()) return;
        for (id group in [MM2ONLGroups allObjects]) MM2ONLSyncGroupNow(group);
    });
}
static void MM2ONLSyncGroup(id group) {
    __weak id weakGroup = group;
    dispatch_async(dispatch_get_main_queue(), ^{ MM2ONLSyncGroupNow(weakGroup); });
}
static id MM2ONLSectionFor(id master, id origResult) {
    // 原版: 结果若为 historySectionList 则改返回 incomingSectionList
    id history = MM2Msg(master, NSSelectorFromString(@"historySectionList"));
    if (origResult && history && origResult == history) {
        id incoming = MM2Msg(master, NSSelectorFromString(@"incomingSectionList"));
        if (incoming) return incoming;
    }
    return origResult;
}
static void MM2ONLHideSwipeActions(id group) {
    // 原版 hideSwipeAsync: dispatch_async,含 cellWithActionsRevealed
    __weak id weakGroup = group;
    dispatch_async(dispatch_get_main_queue(), ^{
        id g = weakGroup; if (!g) return;
        SEL cellSel = NSSelectorFromString(@"_currentCellForNotificationRequest:");
        SEL hide = NSSelectorFromString(@"hideActionButtonsAnimated:fastAnimation:completion:");
        NSMutableArray *cells = [NSMutableArray array];
        id revealed = MM2Msg(g, NSSelectorFromString(@"cellWithActionsRevealed"));
        if (revealed) [cells addObject:revealed];
        id reqs = MM2Msg(g, NSSelectorFromString(@"orderedRequests"));
        if ([reqs respondsToSelector:@selector(count)] &&
            [g respondsToSelector:cellSel]) {
            for (id req in reqs) {
                id cell = MM2Msg1(g, cellSel, req);
                if (cell && ![cells containsObject:cell]) [cells addObject:cell];
            }
        }
        for (id cell in cells) {
            if ([cell respondsToSelector:hide]) {
                @try { ((void (*)(id, SEL, BOOL, BOOL, id))objc_msgSend)(cell, hide, NO, YES, nil); }
                @catch (__unused NSException *e) {}
            }
            MM2VoidBool(cell, NSSelectorFromString(@"setSideSwipedWithoutTouch:"), NO);
        }
        MM2Void1(g, NSSelectorFromString(@"setCellWithActionsRevealed:"), nil);
    });
}
// ---- iOS16 原版 helper(逆向 OneNotificationListFFS 0.0.12) ----
static BOOL MM2ONLIsCollapsedVisual(id group) {
    if (!MM2ONLIsStack(group)) return NO;
    id view = MM2Ivar(group, "_groupListView");
    if (![view isKindOfClass:[UIScrollView class]]) return NO;
    UIScrollView *sv = view;
    CGFloat contentH = sv.contentSize.height, boundsH = sv.bounds.size.height;
    CGFloat cellH = 0;
    id reqs = MM2Msg(group, NSSelectorFromString(@"orderedRequests"));
    SEL cellSel = NSSelectorFromString(@"_currentCellForNotificationRequest:");
    if ([reqs respondsToSelector:@selector(count)] && [reqs count] &&
        [group respondsToSelector:cellSel]) {
        id cell = MM2Msg1(group, cellSel, [reqs objectAtIndex:0]);
        if ([cell isKindOfClass:[UIView class]])
            cellH = MIN([(UIView *)cell bounds].size.height,
                        [(UIView *)cell frame].size.height);
    }
    if (cellH <= 0)
        return boundsH < 180 && contentH <= boundsH + 1;
    return MAX(contentH, boundsH) <= cellH + 24;
}
static BOOL MM2ONLExpandAsync(id group, id vc) {
    if (!MM2ONLOn() || !group || !MM2ONLIsCollapsedVisual(group)) return NO;
    id req = vc ? MM2Msg(vc, NSSelectorFromString(@"notificationRequest")) : nil;
    if (!req) req = MM2Msg(group, NSSelectorFromString(@"leadingNotificationRequest"));
    if (!req) {
        id reqs = MM2Msg(group, NSSelectorFromString(@"orderedRequests"));
        if ([reqs respondsToSelector:@selector(count)] && [reqs count])
            req = [reqs objectAtIndex:0];
    }
    if (!req) return NO;
    __weak id weakGroup = group;
    dispatch_async(dispatch_get_main_queue(), ^{
        id g = weakGroup; if (!g) return;
        SEL sel = NSSelectorFromString(@"_handleTapToExpandGroupForNotificationRequest:");
        if ([g respondsToSelector:sel])
            ((void (*)(id, SEL, id))objc_msgSend)(g, sel, req);
    });
    return YES;
}
static BOOL MM2ONLTryExpand(id group, id component) {
    (void)component;
    if (!MM2ONLOn() || !group || !MM2ONLIsCollapsedVisual(group)) return NO;
    id view = MM2Ivar(group, "_groupListView");
    for (UIView *v = [view isKindOfClass:[UIView class]] ? view : nil;
         v; v = v.superview) {
        if ([v isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)v;
            NSInteger st = sv.panGestureRecognizer.state;
            if (sv.dragging || sv.decelerating || (st >= 1 && st <= 3))
                return NO; // 滚动中不展开
        }
    }
    MM2ONLAllowExpansionBriefly(group);
    if (!MM2ONLExpandAsync(group, nil)) {
        MM2ONLClearAllowed(group);
        return NO;
    }
    return YES;
}
static BOOL MM2ONLPerformDefault(id group, id cell) {
    if (!group || !cell) return NO;
    SEL sel = NSSelectorFromString(@"defaultActionForNotificationListCell:");
    if (![group respondsToSelector:sel]) return NO;
    id action = MM2Msg1(group, sel, cell);
    SEL perform = NSSelectorFromString(@"performWithSender:target:");
    if (!action || ![action respondsToSelector:perform]) return NO;
    MM2ONLHideSwipeActions(group);
    @try { ((void (*)(id, SEL, id, id))objc_msgSend)(action, perform, cell, nil); }
    @catch (__unused NSException *e) { return NO; }
    return YES;
}
static BOOL MM2ONLPerformDefaultForVC(id group, id vc) {
    if (!group || !vc) return NO;
    id req = MM2Msg(vc, NSSelectorFromString(@"notificationRequest"));
    SEL cellSel = NSSelectorFromString(@"_currentCellForNotificationRequest:");
    id cell = (req && [group respondsToSelector:cellSel])
        ? MM2Msg1(group, cellSel, req) : nil;
    if (!cell && [vc isKindOfClass:[UIViewController class]])
        cell = [(UIViewController *)vc view];
    return MM2ONLPerformDefault(group, cell);
}

// ---- MasterList 通用 hook(iOS15/16/17 共用实现) ----
static IMP MM2ONLOrigMigrate, MM2ONLOrigMigrateHide, MM2ONLOrigSetStyle,
    MM2ONLOrigStyle, MM2ONLOrigSetHiddenUI, MM2ONLOrigHiddenUI,
    MM2ONLOrigSectionReq, MM2ONLOrigSectionStored;
static void MM2ONLMigrate(id self, SEL _cmd) {
    if (MM2ONLOn()) return; // 不迁入 history,保持可见
    if (MM2ONLOrigMigrate) ((void (*)(id, SEL))MM2ONLOrigMigrate)(self, _cmd);
}
static void MM2ONLMigrateHide(id self, SEL _cmd, BOOL hide) {
    if (MM2ONLOn()) return;
    if (MM2ONLOrigMigrateHide) ((void (*)(id, SEL, BOOL))MM2ONLOrigMigrateHide)(self, _cmd, hide);
}
static void MM2ONLSetStyle(id self, SEL _cmd, NSInteger style) {
    if (MM2ONLOn()) style = 0;
    if (MM2ONLOrigSetStyle) ((void (*)(id, SEL, NSInteger))MM2ONLOrigSetStyle)(self, _cmd, style);
}
static NSInteger MM2ONLStyle(id self, SEL _cmd) {
    if (MM2ONLOn()) return 0;
    return MM2ONLOrigStyle ? ((NSInteger (*)(id, SEL))MM2ONLOrigStyle)(self, _cmd) : 0;
}
static void MM2ONLSetHiddenUI(id self, SEL _cmd, BOOL hidden) {
    if (MM2ONLOn() && (MM2OSMajor() == 16 || MM2ONLCoverSheetVisible())) hidden = NO;
    if (MM2ONLOrigSetHiddenUI) ((void (*)(id, SEL, BOOL))MM2ONLOrigSetHiddenUI)(self, _cmd, hidden);
}
static BOOL MM2ONLHiddenUI(id self, SEL _cmd) {
    if (MM2ONLOn() && (MM2OSMajor() == 16 || MM2ONLCoverSheetVisible())) return NO;
    return MM2ONLOrigHiddenUI ? ((BOOL (*)(id, SEL))MM2ONLOrigHiddenUI)(self, _cmd) : NO;
}
static id MM2ONLSectionReq(id self, SEL _cmd, id req) {
    id r = MM2ONLOrigSectionReq ? ((id (*)(id, SEL, id))MM2ONLOrigSectionReq)(self, _cmd, req) : nil;
    return MM2ONLOn() ? MM2ONLSectionFor(self, r) : r;
}
static id MM2ONLSectionStored(id self, SEL _cmd, NSInteger type) {
    id r = MM2ONLOrigSectionStored
        ? ((id (*)(id, SEL, NSInteger))MM2ONLOrigSectionStored)(self, _cmd, type) : nil;
    return MM2ONLOn() ? MM2ONLSectionFor(self, r) : r;
}
// iOS16 专有: history revealed/allow reveal 恒关
static IMP MM2ONLOrigSetRevealed, MM2ONLOrigRevealed, MM2ONLOrigSetAllow,
    MM2ONLOrigAllow, MM2ONLOrigShouldReveal, MM2ONLOrigShouldTransition,
    MM2ONLOrigRequestsRevealed;
static void MM2ONLSetBoolOff(id self, SEL _cmd, BOOL v, IMP orig) {
    if (MM2ONLOn()) v = NO;
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, v);
}
static void MM2ONLSetRevealed(id s, SEL c, BOOL v) { MM2ONLSetBoolOff(s, c, v, MM2ONLOrigSetRevealed); }
static void MM2ONLSetAllow(id s, SEL c, BOOL v) { MM2ONLSetBoolOff(s, c, v, MM2ONLOrigSetAllow); }
static BOOL MM2ONLBoolOff(id self, SEL _cmd, IMP orig) {
    if (MM2ONLOn()) return NO;
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}
static BOOL MM2ONLRevealed(id s, SEL c) { return MM2ONLBoolOff(s, c, MM2ONLOrigRevealed); }
static BOOL MM2ONLAllow(id s, SEL c) { return MM2ONLBoolOff(s, c, MM2ONLOrigAllow); }
static BOOL MM2ONLShouldReveal(id s, SEL c, id a) {
    if (MM2ONLOn()) return NO;
    return MM2ONLOrigShouldReveal ? ((BOOL (*)(id, SEL, id))MM2ONLOrigShouldReveal)(s, c, a) : NO;
}
static BOOL MM2ONLShouldTransition(id s, SEL c, id a) {
    if (MM2ONLOn()) return NO;
    return MM2ONLOrigShouldTransition ? ((BOOL (*)(id, SEL, id))MM2ONLOrigShouldTransition)(s, c, a) : NO;
}
static BOOL MM2ONLRequestsRevealed(id s, SEL c, id a) {
    if (MM2ONLOn()) return NO;
    return MM2ONLOrigRequestsRevealed ? ((BOOL (*)(id, SEL, id))MM2ONLOrigRequestsRevealed)(s, c, a) : NO;
}

// ---- GroupList hook ----
static IMP MM2ONLOrigSetGroupView, MM2ONLOrigGroupView, MM2ONLOrigSetGrouped,
    MM2ONLOrigToggle, MM2ONLOrigTapExpand, MM2ONLOrigShouldDefault,
    MM2ONLOrigHandleTapVC;
static void MM2ONLSetGroupView(id self, SEL _cmd, id view) {
    if (MM2ONLOrigSetGroupView) ((void (*)(id, SEL, id))MM2ONLOrigSetGroupView)(self, _cmd, view);
    if (MM2ONLOn()) { MM2ONLRegisterGroup(self); MM2ONLInstallStackTap(self, view); }
}
static id MM2ONLGroupView(id self, SEL _cmd) {
    id r = MM2ONLOrigGroupView ? ((id (*)(id, SEL))MM2ONLOrigGroupView)(self, _cmd) : nil;
    if (MM2ONLOn()) { MM2ONLRegisterGroup(self); MM2ONLInstallStackTap(self, r); }
    return r;
}
static void MM2ONLSetGrouped(id self, SEL _cmd, BOOL grouped, BOOL animated) {
    if (MM2OSMajor() == 16) {
        // 原版三段式:折叠清标记;非用户展开吞掉;放行展开 orig 前标记
        if (MM2ONLOn() && MM2ONLIsStack(self)) {
            if (grouped) MM2ONLClearExpanded(self);
            else if (!MM2ONLExpansionAllowed(self)) return;
            else objc_setAssociatedObject(self, MM2ONL16Key, @YES,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (MM2ONLOrigSetGrouped)
            ((void (*)(id, SEL, BOOL, BOOL))MM2ONLOrigSetGrouped)(self, _cmd, grouped, animated);
        return;
    }
    if (MM2ONLOn() && MM2ONLIsStack(self)) {
        MM2ONLRegisterGroup(self);
        if (grouped) MM2ONLClearExpanded(self);
        else if (!MM2ONLUserExpanded(self) && !MM2ONLExpansionAllowed(self)) {
            return;
        }
    }
    if (MM2ONLOrigSetGrouped)
        ((void (*)(id, SEL, BOOL, BOOL))MM2ONLOrigSetGrouped)(self, _cmd, grouped, animated);
    if (MM2ONLOn() && !grouped) MM2ONLMarkExpanded(self);
}
static IMP MM2ONLOrigInsert;
static void MM2ONLInsert(id self, SEL _cmd, id req) {
    if (MM2ONLOrigInsert) ((void (*)(id, SEL, id))MM2ONLOrigInsert)(self, _cmd, req);
    if (MM2ONLOn()) {
        MM2ONLRegisterGroup(self);
        id v = MM2Ivar(self, "_groupListView");
        if (v) MM2ONLInstallStackTap(self, v);
        MM2ONLScheduleSync();
    }
}
static BOOL MM2ONLIsGrouped(id self, SEL _cmd) {
    if (MM2OSMajor() == 16) {
        // 原版纯查询零副作用
        if (MM2ONLOn() && MM2ONLIsStack(self) && !MM2ONLUserExpanded(self))
            return YES;
        return MM2ONLOrigIsGrouped ? ((BOOL (*)(id, SEL))MM2ONLOrigIsGrouped)(self, _cmd) : NO;
    }
    if (MM2ONLOn()) {
        MM2ONLRegisterGroup(self);
        { id v=MM2Ivar(self,"_groupListView"); if(v) MM2ONLInstallStackTap(self,v); }
        if (MM2ONLIsStack(self) && !MM2ONLUserExpanded(self)) return YES;
    }
    return MM2ONLOrigIsGrouped ? ((BOOL (*)(id, SEL))MM2ONLOrigIsGrouped)(self, _cmd) : NO;
}
static void MM2ONLToggle(id self, SEL _cmd) {
    if (MM2OSMajor() == 16) {
        // 原版:折叠视觉且非用户允许则吞掉,否则 orig
        if (MM2ONLOn() && MM2ONLIsCollapsedVisual(self) &&
            !MM2ONLExpansionAllowed(self)) return;
        if (MM2ONLOrigToggle) ((void (*)(id, SEL))MM2ONLOrigToggle)(self, _cmd);
        return;
    }
    BOOL wasExpanded = MM2ONLOn() && MM2ONLUserExpanded(self);
    if (MM2ONLOn() && MM2ONLIsStack(self)) {
        if (wasExpanded) MM2ONLClearExpanded(self);
        else { MM2ONLAllowExpansionBriefly(self); MM2ONLMarkExpanded(self); }
        if ([self respondsToSelector:NSSelectorFromString(@"setGrouped:animated:")]) {
            @try { ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
                self, NSSelectorFromString(@"setGrouped:animated:"),
                wasExpanded, YES); }
            @catch (__unused NSException *e) {}
        } else if (MM2ONLOrigToggle)
            ((void (*)(id, SEL))MM2ONLOrigToggle)(self, _cmd);
        MM2ONLSyncGroup(self);
        return;
    }
    if (MM2ONLOrigToggle) ((void (*)(id, SEL))MM2ONLOrigToggle)(self, _cmd);
}
static void MM2ONLTapExpand(id self, SEL _cmd, id req) {
    if (MM2OSMajor() == 16) {
        // 原版:!Allowed 且堆叠吞 orig;Allowed 标记+orig;均 hideSwipe
        if (MM2ONLOn() && MM2ONLIsStack(self) && !MM2ONLExpansionAllowed(self)) {
            MM2ONLHideSwipeActions(self);
            return;
        }
        if (MM2ONLOn() && MM2ONLExpansionAllowed(self))
            objc_setAssociatedObject(self, MM2ONL16Key, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (MM2ONLOrigTapExpand) ((void (*)(id, SEL, id))MM2ONLOrigTapExpand)(self, _cmd, req);
        MM2ONLHideSwipeActions(self);
        return;
    }
    BOOL stack = MM2ONLOn() && MM2ONLIsStack(self);
    BOOL wasExpanded = stack && MM2ONLUserExpanded(self);
    if (stack && !wasExpanded) { MM2ONLAllowExpansionBriefly(self); MM2ONLMarkExpanded(self); }
    if (MM2ONLOrigTapExpand) ((void (*)(id, SEL, id))MM2ONLOrigTapExpand)(self, _cmd, req);
    if (stack) {
        if (wasExpanded) MM2ONLClearExpanded(self);
        else if ([self respondsToSelector:NSSelectorFromString(@"setGrouped:animated:")]) {
            @try { ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
                self, NSSelectorFromString(@"setGrouped:animated:"), NO, YES); }
            @catch (__unused NSException *e) {}
        }
        MM2ONLHideSwipeActions(self);
        MM2ONLSyncGroup(self);
    }
}
static BOOL MM2ONLShouldDefault(id self, SEL _cmd, id vc) {
    if (MM2OSMajor() == 16) {
        // 原版:Allowed+折叠视觉+expandAsync 成功才置标记返回 NO
        if (MM2ONLOn() && MM2ONLExpansionAllowed(self) &&
            MM2ONLIsCollapsedVisual(self) && MM2ONLExpandAsync(self, vc)) {
            objc_setAssociatedObject(self, MM2ONLExpandedTapKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak id weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                objc_setAssociatedObject(weakSelf, MM2ONLExpandedTapKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            });
            return NO;
        }
        return MM2ONLOrigShouldDefault
            ? ((BOOL (*)(id, SEL, id))MM2ONLOrigShouldDefault)(self, _cmd, vc) : NO;
    }
    if (MM2ONLOn() && MM2ONLLooksStacked(self) && !MM2ONLUserExpanded(self))
        return NO;
    return MM2ONLOrigShouldDefault
        ? ((BOOL (*)(id, SEL, id))MM2ONLOrigShouldDefault)(self, _cmd, vc) : NO;
}
static void MM2ONLHandleTapVC(id self, SEL _cmd, id vc) {
    if (MM2OSMajor() == 16) {
        // 原版:标记消费 -> expandAsync 吞 -> performDefault 吞 -> orig
        if (MM2ONLOn() && objc_getAssociatedObject(self, MM2ONLExpandedTapKey)) {
            objc_setAssociatedObject(self, MM2ONLExpandedTapKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        if (MM2ONLOn() && MM2ONLExpansionAllowed(self) &&
            MM2ONLIsCollapsedVisual(self) && MM2ONLExpandAsync(self, vc))
            return;
        if (MM2ONLOn() && MM2ONLPerformDefaultForVC(self, vc)) return;
        if (MM2ONLOrigHandleTapVC) ((void (*)(id, SEL, id))MM2ONLOrigHandleTapVC)(self, _cmd, vc);
        return;
    }
    if (MM2ONLOn() && objc_getAssociatedObject(self, MM2ONLExpandedTapKey)) {
        objc_setAssociatedObject(self, MM2ONLExpandedTapKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (MM2ONLOn() && MM2ONLLooksStacked(self) && !MM2ONLUserExpanded(self)) {
        MM2ONLAllowExpansionBriefly(self);
        MM2ONLMarkExpanded(self);
        if ([self respondsToSelector:NSSelectorFromString(@"setGrouped:animated:")]) {
            @try { ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
                self, NSSelectorFromString(@"setGrouped:animated:"), NO, YES); }
            @catch (__unused NSException *e) {}
        }
        return;
    }
    if (MM2ONLOrigHandleTapVC) ((void (*)(id, SEL, id))MM2ONLOrigHandleTapVC)(self, _cmd, vc);
}
// iOS16 新增方法 onl_handleStackGroupTap: / iOS17 onl_handleHeaderControlTap:
static void MM2ONLStackGroupTap(id self, SEL _cmd, id sender) {
    // 原版:state==Ended -> tryExpand -> hitTest 找 cell performDefault
    if (!MM2ONLOn()) return;
    UIGestureRecognizer *g = [sender isKindOfClass:[UIGestureRecognizer class]]
        ? sender : nil;
    if (g && g.state != UIGestureRecognizerStateEnded) return;
    if (MM2ONLTryExpand(self, nil)) return;
    if (g && g.view) {
        CGPoint p = [g locationInView:g.view];
        UIView *hit = [g.view hitTest:p withEvent:nil];
        Class cellCls = NSClassFromString(@"NCNotificationListCell");
        for (UIView *v = hit; v; v = v.superview) {
            if (cellCls && [v isKindOfClass:cellCls]) {
                MM2ONLPerformDefault(self, v);
                return;
            }
        }
    }
}

// ---- iOS17 呈现/列表 hook ----
static IMP MM2ONLOrigCoversheetDismiss, MM2ONLOrigNotifyDismiss,
    MM2ONLOrigCommitting, MM2ONLOrigHomeAppear, MM2ONLOrigNotePresent,
    MM2ONLOrigCombinedWillAppear, MM2ONLOrigCustomTransition;
static void MM2ONLAfterDismiss(id self, SEL _cmd, IMP orig) {
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (MM2ONLOn()) MM2ONLRevealAll();
}
static void MM2ONLCoversheetDismiss(id s, SEL c) { MM2ONLAfterDismiss(s, c, MM2ONLOrigCoversheetDismiss); }
static void MM2ONLNotifyDismiss(id s, SEL c) { MM2ONLAfterDismiss(s, c, MM2ONLOrigNotifyDismiss); }
static void MM2ONLCommitting(id self, SEL _cmd, id vc, BOOL presented) {
    if (MM2ONLOrigCommitting)
        ((void (*)(id, SEL, id, BOOL))MM2ONLOrigCommitting)(self, _cmd, vc, presented);
    if (MM2ONLOn() && !presented) MM2ONLRevealAll();
}
static void MM2ONLHomeAppear(id self, SEL _cmd, BOOL animated) {
    if (MM2ONLOrigHomeAppear) ((void (*)(id, SEL, BOOL))MM2ONLOrigHomeAppear)(self, _cmd, animated);
    if (MM2ONLOn()) MM2ONLRevealAll();
}
static void MM2ONLNotePresent(id self, SEL _cmd) {
    if (MM2ONLOn()) MM2ONLBumpGeneration();
    if (MM2ONLOrigNotePresent) ((void (*)(id, SEL))MM2ONLOrigNotePresent)(self, _cmd);
}
static void MM2ONLCombinedWillAppear(id self, SEL _cmd, BOOL animated) {
    if (MM2ONLOn()) MM2ONLBumpGeneration();
    if (MM2ONLOrigCombinedWillAppear)
        ((void (*)(id, SEL, BOOL))MM2ONLOrigCombinedWillAppear)(self, _cmd, animated);
    if (MM2ONLOn()) MM2ONLScheduleSync();
}
static IMP MM2ONLOrigCombinedDidAppear;
static void MM2ONLCombinedDidAppear(id self, SEL _cmd, BOOL animated) {
    if (MM2ONLOrigCombinedDidAppear)
        ((void (*)(id, SEL, BOOL))MM2ONLOrigCombinedDidAppear)(self, _cmd, animated);
    if (MM2ONLOn()) MM2ONLScheduleSync();
}
static void MM2ONLCustomTransition(id self, SEL _cmd, BOOL visible, id settings, id completion) {
    if (MM2ONLOn() && visible) MM2ONLBumpGeneration();
    if (MM2ONLOrigCustomTransition)
        ((void (*)(id, SEL, BOOL, id, id))MM2ONLOrigCustomTransition)(
            self, _cmd, visible, settings, completion);
}
// NCNotificationListView / header 控件(iOS17)
static IMP MM2ONLOrigListDidMoveWindow, MM2ONLOrigPointInside, MM2ONLOrigHitTest,
    MM2ONLOrigGestureShouldBegin, MM2ONLOrigGestureShouldBegin2,
    MM2ONLOrigToggleTap, MM2ONLOrigToggleTouches, MM2ONLOrigHeaderTouches,
    MM2ONLOrigControlsTouches;
static id MM2ONLDataSource(id listView) { return MM2Ivar(listView, "_dataSource"); }
static void MM2ONLListDidMoveWindow(id self, SEL _cmd) {
    if (MM2ONLOrigListDidMoveWindow) ((void (*)(id, SEL))MM2ONLOrigListDidMoveWindow)(self, _cmd);
    if (!MM2ONLOn() || ![(UIView *)self window]) return;
    id group = MM2ONLDataSource(self);
    if (!group) return;
    MM2ONLRegisterGroup(group);
    if (MM2ONLIsStack(group) && !MM2ONLUserExpanded(group)) {
        MM2ONLCollapseGroup(group);
        MM2ONLSyncGroup(group);
    }
}
static UIView *MM2ONLHeaderHit(id listView, CGPoint point, UIEvent *event) {
    // 在列表子视图中找 coalescing controls/header 并 hitTest(原版逻辑近似)
    Class cls = NSClassFromString(@"NCNotificationListCoalescingControlsView");
    if (!cls) return nil;
    for (UIView *sub in [[(UIView *)listView subviews] reverseObjectEnumerator]) {
        if (![sub isKindOfClass:cls] || sub.hidden || sub.alpha <= 0.01 ||
            !sub.userInteractionEnabled) continue;
        CGPoint p = [sub convertPoint:point fromView:(UIView *)listView];
        UIView *hit = [sub hitTest:p withEvent:event];
        if (hit) return hit;
    }
    return nil;
}
static BOOL MM2ONLPointInside(id self, SEL _cmd, CGPoint point, UIEvent *event) {
    if (MM2ONLOn() && MM2ONLCoverSheetVisible() && MM2ONLHeaderHit(self, point, event))
        return YES;
    return MM2ONLOrigPointInside
        ? ((BOOL (*)(id, SEL, CGPoint, UIEvent *))MM2ONLOrigPointInside)(self, _cmd, point, event) : NO;
}
static id MM2ONLHitTest(id self, SEL _cmd, CGPoint point, UIEvent *event) {
    if (MM2ONLOn() && MM2ONLCoverSheetVisible()) {
        UIView *hit = MM2ONLHeaderHit(self, point, event);
        if (hit) return hit;
    }
    return MM2ONLOrigHitTest
        ? ((id (*)(id, SEL, CGPoint, UIEvent *))MM2ONLOrigHitTest)(self, _cmd, point, event) : nil;
}
static BOOL MM2ONLGestureShouldBegin(id self, SEL _cmd, UIGestureRecognizer *g) {
    // header 区域手势不让列表滚动手势抢占(approx)
    return MM2ONLOrigGestureShouldBegin
        ? ((BOOL (*)(id, SEL, UIGestureRecognizer *))MM2ONLOrigGestureShouldBegin)(self, _cmd, g) : YES;
}
static BOOL MM2ONLGestureShouldBegin2(id self, SEL _cmd, UIGestureRecognizer *g) {
    return MM2ONLOrigGestureShouldBegin2
        ? ((BOOL (*)(id, SEL, UIGestureRecognizer *))MM2ONLOrigGestureShouldBegin2)(self, _cmd, g) : YES;
}
static void MM2ONLHeaderControlTap(id self, SEL _cmd, id sender) {
    if (!MM2ONLOn()) return;
    UIGestureRecognizer *g = [sender isKindOfClass:[UIGestureRecognizer class]] ? sender : nil;
    if (g && g.state != UIGestureRecognizerStateEnded) return;
    UIView *view = g ? g.view : ([sender isKindOfClass:[UIView class]] ? sender : nil);
    if (!view) return;
    CGPoint point = g ? [g locationInView:nil] : CGPointZero;
    UIView *hit = MM2ONLHeaderHit(view, [view convertPoint:point fromView:nil], nil);
    id target = hit ?: view;
    if ([target isKindOfClass:[UIControl class]]) {
        [(UIControl *)target sendActionsForControlEvents:UIControlEventTouchUpInside];
        [(UIControl *)target sendActionsForControlEvents:(UIControlEvents)0x2000];
    }
}
static void MM2ONLToggleTap(id self, SEL _cmd, id sender) {
    if (MM2ONLOn()) { MM2ONLHeaderControlTap(self, _cmd, sender); return; }
    if (MM2ONLOrigToggleTap) ((void (*)(id, SEL, id))MM2ONLOrigToggleTap)(self, _cmd, sender);
}
static void MM2ONLTouchesEnded(id self, SEL _cmd, NSSet *touches, UIEvent *event, IMP orig) {
    if (orig) ((void (*)(id, SEL, NSSet *, UIEvent *))orig)(self, _cmd, touches, event);
}
static void MM2ONLToggleTouches(id s, SEL c, NSSet *t, UIEvent *e) {
    MM2ONLTouchesEnded(s, c, t, e, MM2ONLOrigToggleTouches);
}
static void MM2ONLHeaderTouches(id s, SEL c, NSSet *t, UIEvent *e) {
    MM2ONLTouchesEnded(s, c, t, e, MM2ONLOrigHeaderTouches);
}
static void MM2ONLControlsTouches(id s, SEL c, NSSet *t, UIEvent *e) {
    MM2ONLTouchesEnded(s, c, t, e, MM2ONLOrigControlsTouches);
}
// iOS16 structured/shortlook tap
static IMP MM2ONLOrigStructuredTap, MM2ONLOrigShortLookTap;
static id MM2ONLGroupFromDelegate(id obj) {
    id d = MM2Msg(obj, NSSelectorFromString(@"delegate"));
    Class cls = NSClassFromString(@"NCNotificationGroupList");
    return (d && cls && [d isKindOfClass:cls]) ? d : nil;
}
static void MM2ONLStructuredTap(id self, SEL _cmd, id component) {
    if (!MM2ONLOn()) { // 关时走 orig,不拦截点按
        if (MM2ONLOrigStructuredTap)
            ((void (*)(id, SEL, id))MM2ONLOrigStructuredTap)(self, _cmd, component);
        return;
    }
    // 原版解析:component 本身/ListView dataSource/delegate/notificationGroups
    id group = nil;
    Class groupCls = NSClassFromString(@"NCNotificationGroupList");
    if (component && groupCls && [component isKindOfClass:groupCls]) group = component;
    if (!group) {
        id ds = MM2Ivar(component, "_dataSource");
        if (ds && groupCls && [ds isKindOfClass:groupCls]) group = ds;
    }
    if (!group) group = MM2ONLGroupFromDelegate(component);
    if (!group) {
        id req = MM2Msg(component, NSSelectorFromString(@"notificationRequest"));
        id groups = MM2Msg(self, NSSelectorFromString(@"notificationGroups"));
        SEL match = NSSelectorFromString(@"isGroupForNotificationRequest:");
        if (req && [groups respondsToSelector:@selector(count)]) {
            for (id g in groups) {
                if ([g respondsToSelector:match] &&
                    ((BOOL (*)(id, SEL, id))objc_msgSend)(g, match, req)) {
                    group = g; break;
                }
            }
        }
    }
    if (group && MM2ONLTryExpand(group, component)) return;
    if (group && MM2ONLPerformDefaultForVC(group, component)) return;
    if (MM2ONLOrigStructuredTap)
        ((void (*)(id, SEL, id))MM2ONLOrigStructuredTap)(self, _cmd, component);
}
static void MM2ONLShortLookTap(id self, SEL _cmd, id view) {
    if (!MM2ONLOn()) { // 关时走 orig,不拦截点按
        if (MM2ONLOrigShortLookTap) ((void (*)(id, SEL, id))MM2ONLOrigShortLookTap)(self, _cmd, view);
        return;
    }
    id group = MM2ONLGroupFromDelegate(self);
    if (group && MM2ONLTryExpand(group, nil)) return;
    if (group && MM2ONLPerformDefaultForVC(group, self)) return;
    if (MM2ONLOrigShortLookTap) ((void (*)(id, SEL, id))MM2ONLOrigShortLookTap)(self, _cmd, view);
}

static void MM2ONLSwizzle(const char *cls, const char *sel, IMP imp, IMP *orig) {
    Class c = objc_getClass(cls);
    if (c) MMSwizzle(c, sel_registerName(sel), imp, orig);
}
static void MM2InstallOneNotif(void) {
    NSInteger major = MM2OSMajor();
    // MasterList/GroupList 通用
    MM2ONLSwizzle("NCNotificationMasterList", "migrateNotificationsFromIncomingSectionToHistorySection",
                  (IMP)MM2ONLMigrate, &MM2ONLOrigMigrate);
    MM2ONLSwizzle("NCNotificationMasterList", "migrateNotificationsFromIncomingSectionToHistorySectionAndHideHistorySection:",
                  (IMP)MM2ONLMigrateHide, &MM2ONLOrigMigrateHide);
    MM2ONLSwizzle("NCNotificationMasterList", "_sectionForNotificationRequest:",
                  (IMP)MM2ONLSectionReq, &MM2ONLOrigSectionReq);
    MM2ONLSwizzle("NCNotificationMasterList", "_sectionForStoredNotificationRequestOfSectionType:",
                  (IMP)MM2ONLSectionStored, &MM2ONLOrigSectionStored);
    if (major >= 16) {
        MM2ONLSwizzle("NCNotificationMasterList", "setCurrentListDisplayStyleSetting:",
                      (IMP)MM2ONLSetStyle, &MM2ONLOrigSetStyle);
        MM2ONLSwizzle("NCNotificationMasterList", "currentListDisplayStyleSetting",
                      (IMP)MM2ONLStyle, &MM2ONLOrigStyle);
        MM2ONLSwizzle("NCNotificationMasterList", "setListDisplayStyleHiddenForUserInteraction:",
                      (IMP)MM2ONLSetHiddenUI, &MM2ONLOrigSetHiddenUI);
        MM2ONLSwizzle("NCNotificationMasterList", "isListDisplayStyleHiddenForUserInteraction",
                      (IMP)MM2ONLHiddenUI, &MM2ONLOrigHiddenUI);
        MM2ONLSwizzle("NCNotificationGroupList", "setGroupListView:",
                      (IMP)MM2ONLSetGroupView, &MM2ONLOrigSetGroupView);
        MM2ONLSwizzle("NCNotificationGroupList", "groupListView",
                      (IMP)MM2ONLGroupView, &MM2ONLOrigGroupView);
        MM2ONLSwizzle("NCNotificationGroupList", "setGrouped:animated:",
                      (IMP)MM2ONLSetGrouped, &MM2ONLOrigSetGrouped);
        // 先保存原 isGrouped 再 swizzle(原版 iOS17 同样预存)
        Class groupCls = objc_getClass("NCNotificationGroupList");
        if (groupCls && !MM2ONLOrigIsGrouped) {
            Method m = class_getInstanceMethod(groupCls, @selector(isGrouped));
            if (m) MM2ONLOrigIsGrouped = method_getImplementation(m);
        }
        MM2ONLSwizzle("NCNotificationGroupList", "isGrouped",
                      (IMP)MM2ONLIsGrouped, &MM2ONLOrigIsGrouped);
        if (major != 16)
            MM2ONLSwizzle("NCNotificationGroupList", "insertNotificationRequest:",
                          (IMP)MM2ONLInsert, &MM2ONLOrigInsert);
        MM2ONLSwizzle("NCNotificationGroupList", "toggleGroupedState",
                      (IMP)MM2ONLToggle, &MM2ONLOrigToggle);
        MM2ONLSwizzle("NCNotificationGroupList", "_handleTapToExpandGroupForNotificationRequest:",
                      (IMP)MM2ONLTapExpand, &MM2ONLOrigTapExpand);
        MM2ONLSwizzle("NCNotificationGroupList", "notificationViewControllerShouldInterpretTapAsDefaultAction:",
                      (IMP)MM2ONLShouldDefault, &MM2ONLOrigShouldDefault);
        MM2ONLSwizzle("NCNotificationGroupList", "handleTapOnNotificationViewController:",
                      (IMP)MM2ONLHandleTapVC, &MM2ONLOrigHandleTapVC);
        if (major != 16) {
            MM2ONLSwizzle("CSCombinedListViewController", "viewWillAppear:",
                          (IMP)MM2ONLCombinedWillAppear, &MM2ONLOrigCombinedWillAppear);
            MM2ONLSwizzle("CSCombinedListViewController", "viewDidAppear:",
                          (IMP)MM2ONLCombinedDidAppear, &MM2ONLOrigCombinedDidAppear);
        }
    }
    if (major == 16) {
        MM2ONLSwizzle("NCNotificationMasterList", "setNotificationHistoryRevealed:",
                      (IMP)MM2ONLSetRevealed, &MM2ONLOrigSetRevealed);
        MM2ONLSwizzle("NCNotificationMasterList", "isNotificationHistoryRevealed",
                      (IMP)MM2ONLRevealed, &MM2ONLOrigRevealed);
        MM2ONLSwizzle("NCNotificationMasterList", "setShouldAllowNotificationHistoryReveal:",
                      (IMP)MM2ONLSetAllow, &MM2ONLOrigSetAllow);
        MM2ONLSwizzle("NCNotificationMasterList", "shouldAllowNotificationHistoryReveal",
                      (IMP)MM2ONLAllow, &MM2ONLOrigAllow);
        MM2ONLSwizzle("NCNotificationMasterList", "notificationListRevealCoordinatorShouldAllowReveal:",
                      (IMP)MM2ONLShouldReveal, &MM2ONLOrigShouldReveal);
        MM2ONLSwizzle("NCNotificationMasterList", "notificationListRevealCoordinatorShouldAllowRevealTransition:",
                      (IMP)MM2ONLShouldTransition, &MM2ONLOrigShouldTransition);
        MM2ONLSwizzle("NCNotificationMasterList", "notificationListInteractiveTransitionCoordinatorRequestsIsHiddenListRevealed:",
                      (IMP)MM2ONLRequestsRevealed, &MM2ONLOrigRequestsRevealed);
        Class groupCls = objc_getClass("NCNotificationGroupList");
        if (groupCls) MMAddMethod(groupCls, NSSelectorFromString(@"onl_handleStackGroupTap:"),
                                  (IMP)MM2ONLStackGroupTap, "v@:@");
        MM2ONLSwizzle("NCNotificationStructuredSectionList", "handleTapOnNotificationListBaseComponent:",
                      (IMP)MM2ONLStructuredTap, &MM2ONLOrigStructuredTap);
        MM2ONLSwizzle("NCNotificationShortLookViewController", "_handleTapOnView:",
                      (IMP)MM2ONLShortLookTap, &MM2ONLOrigShortLookTap);
    }
    if (major >= 17) {
        MM2ONLSwizzle("SBMainWorkspace", "_coversheetDidDismiss",
                      (IMP)MM2ONLCoversheetDismiss, &MM2ONLOrigCoversheetDismiss);
        MM2ONLSwizzle("SBCoverSheetPresentationManager", "_notifyDelegateDidDismiss",
                      (IMP)MM2ONLNotifyDismiss, &MM2ONLOrigNotifyDismiss);
        MM2ONLSwizzle("SBCoverSheetPresentationManager", "coverSheetSlidingViewController:committingToEndPresented:",
                      (IMP)MM2ONLCommitting, &MM2ONLOrigCommitting);
        MM2ONLSwizzle("SBHomeScreenViewController", "viewDidAppear:",
                      (IMP)MM2ONLHomeAppear, &MM2ONLOrigHomeAppear);
        MM2ONLSwizzle("CSCoverSheetViewController", "noteWillPresentForUserGesture",
                      (IMP)MM2ONLNotePresent, &MM2ONLOrigNotePresent);
        MM2ONLSwizzle("CSCombinedListViewController", "performCustomTransitionToVisible:withAnimationSettings:completion:",
                      (IMP)MM2ONLCustomTransition, &MM2ONLOrigCustomTransition);
        MM2ONLSwizzle("NCNotificationListView", "didMoveToWindow",
                      (IMP)MM2ONLListDidMoveWindow, &MM2ONLOrigListDidMoveWindow);
        MM2ONLSwizzle("NCNotificationListView", "pointInside:withEvent:",
                      (IMP)MM2ONLPointInside, &MM2ONLOrigPointInside);
        MM2ONLSwizzle("NCNotificationListView", "hitTest:withEvent:",
                      (IMP)MM2ONLHitTest, &MM2ONLOrigHitTest);
        MM2ONLSwizzle("NCNotificationListView", "gestureRecognizerShouldBegin:",
                      (IMP)MM2ONLGestureShouldBegin, &MM2ONLOrigGestureShouldBegin);
        MM2ONLSwizzle("NCNotificationListView", "_gestureRecognizerShouldBegin:",
                      (IMP)MM2ONLGestureShouldBegin2, &MM2ONLOrigGestureShouldBegin2);
        Class listCls = objc_getClass("NCNotificationListView");
        if (listCls) MMAddMethod(listCls, NSSelectorFromString(@"onl_handleHeaderControlTap:"),
                                 (IMP)MM2ONLHeaderControlTap, "v@:@");
        MM2ONLSwizzle("NCToggleControl", "onl_handleHeaderControlTap:",
                      (IMP)MM2ONLToggleTap, &MM2ONLOrigToggleTap);
        MM2ONLSwizzle("NCToggleControl", "touchesEnded:withEvent:",
                      (IMP)MM2ONLToggleTouches, &MM2ONLOrigToggleTouches);
        MM2ONLSwizzle("NCNotificationListCoalescingHeaderCell", "touchesEnded:withEvent:",
                      (IMP)MM2ONLHeaderTouches, &MM2ONLOrigHeaderTouches);
        MM2ONLSwizzle("NCNotificationListCoalescingControlsCell", "touchesEnded:withEvent:",
                      (IMP)MM2ONLControlsTouches, &MM2ONLOrigControlsTouches);
    }
}

// ============================================================
// 3) NotiflyX 横屏弹幕通知
// 原版固化: NotificationEnabled/WhiteStyle=true, Scale=100,
// Opacity=88。横屏+未锁屏+非闹钟/非紧急时以弹幕显示并抑制横幅。
// ============================================================
static BOOL MM2NFOn(void) { return MMOn(@"notiflyxEnabled"); }
static const NSInteger MM2NFBulletTag = 92127; // 0x166df
static CFAbsoluteTime MM2NFStartTime = 0;
static NSInteger MM2NFLastOrientation = 0;
static NSMutableArray<NSDictionary *> *MM2NFDedup = nil;

@interface MM2NFWindow : UIWindow @end
@implementation MM2NFWindow
// 不能调 super hitTest: 它会回调 pointInside, 而 pointInside 又调
// hitTest, 无限递归爆栈(2027-01-01 真机崩溃日志实锤)。
// 弹幕靠 CABasicAnimation 滑动, model frame 已在屏外终点, 必须按
// presentationLayer 的可见位置命中, 点按/长按手势才落得到弹幕上。
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithArray:self.subviews];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (v.tag == MM2NFBulletTag && !v.hidden && v.alpha > 0.01 &&
            v.userInteractionEnabled && v.superview) {
            CALayer *pres = v.layer.presentationLayer ?: v.layer;
            CGPoint p = [v.superview convertPoint:point fromView:self];
            if (CGRectContainsPoint(pres.frame, p)) return v;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return [self hitTest:point withEvent:event] != nil;
}
@end
@interface MM2NFController : UIViewController @end
@implementation MM2NFController
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAllButUpsideDown; // 0x1e
}
@end
@interface MM2NFTestRequest : NSObject @end
@implementation MM2NFTestRequest
- (NSString *)sectionIdentifier { return @"com.banshengnianhua.danmunotify.test"; }
- (NSString *)title { return @"NotiflyX 测试"; }
- (NSString *)message { return @"横屏弹幕测试 · 长按关闭"; }
@end

static MM2NFWindow *MM2NFWin = nil;
static UIView *MM2NFContainer = nil;
static NSMutableArray<UIView *> *MM2NFBullets = nil;
static CFAbsoluteTime MM2NFTrackFreeAt[3] = {0, 0, 0};

static id MM2NFDeep(id obj, NSArray<NSString *> *keys) {
    // 逐级下钻 content/bulletin 等包装对象
    id cur = obj;
    for (int depth = 0; depth < 4 && cur; depth++) {
        BOOL moved = NO;
        for (NSString *k in keys) {
            id v = MM2Msg(cur, NSSelectorFromString(k));
            if (v && v != cur) { cur = v; moved = YES; break; }
        }
        if (!moved) break;
    }
    return cur;
}
static NSString *MM2NFString(id obj, NSArray<NSString *> *keys) {
    NSMutableArray *objs = [NSMutableArray array];
    if (obj) [objs addObject:obj];
    id deep = MM2NFDeep(obj, @[@"content", @"notificationContent", @"bulletin",
                               @"bulletinRequest", @"notificationRequest",
                               @"userNotification", @"request", @"alert"]);
    if (deep && deep != obj) [objs addObject:deep];
    for (id o in objs) {
        for (NSString *k in keys) {
            id v = MM2Msg(o, NSSelectorFromString(k));
            if ([v isKindOfClass:[NSString class]] && [v length]) return v;
        }
    }
    return nil;
}
static NSString *MM2NFSectionID(id req) {
    return MM2NFString(req, @[@"sectionIdentifier", @"sectionID", @"bundleIdentifier",
                              @"bundleID", @"sourceIdentifier"]);
}
static BOOL MM2NFIsAlarm(id req) {
    if ([MM2NFSectionID(req) isEqualToString:@"com.apple.mobiletimer"]) return YES;
    id action = MM2Msg(req, NSSelectorFromString(@"defaultAction"));
    NSString *launch = MM2NFString(action, @[@"launchBundleID", @"bundleIdentifier"]);
    return [launch isEqualToString:@"com.apple.mobiletimer"];
}
static BOOL MM2NFLocked(void) {
    id mgr = MM2SharedIfExists(@"SBLockScreenManager");
    if (!mgr) return YES; // 取不到当已锁,不显示(原版)
    if ([mgr respondsToSelector:NSSelectorFromString(@"isUILocked")])
        return MM2Bool(mgr, NSSelectorFromString(@"isUILocked"));
    return YES;
}
static NSInteger MM2NFOrientation(void) {
    if (MM2NFLastOrientation == 3 || MM2NFLastOrientation == 4) return MM2NFLastOrientation;
    UIApplication *app = [UIApplication sharedApplication];
    NSInteger o = MM2Int(app, NSSelectorFromString(@"_frontMostAppOrientation"));
    if (o >= 1 && o <= 4) return o;
    for (UIScene *scene in app.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            o = [(UIWindowScene *)scene interfaceOrientation];
            if (o >= 1 && o <= 4) return o;
        }
    }
    return [app statusBarOrientation];
}
static BOOL MM2NFLandscape(void) {
    NSInteger o = MM2NFOrientation();
    return o == 3 || o == 4;
}
static NSTimeInterval MM2NFRequestTime(id req) {
    for (NSString *k in @[@"date", @"timestamp", @"notificationDate", @"time"]) {
        id v = MM2Msg(req, NSSelectorFromString(k));
        if ([v isKindOfClass:[NSDate class]]) return [v timeIntervalSinceReferenceDate];
        if ([v isKindOfClass:[NSNumber class]]) return [v doubleValue];
    }
    return 0;
}
static BOOL MM2NFIsDuplicate(NSString *title, NSString *body, NSTimeInterval ts) {
    if (!MM2NFDedup) MM2NFDedup = [NSMutableArray array];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    for (NSDictionary *e in MM2NFDedup) {
        if (![e[@"title"] isEqual:title ?: @""] || ![e[@"body"] isEqual:body ?: @""]) continue;
        double ets = [e[@"ts"] doubleValue], erec = [e[@"rec"] doubleValue];
        if (ts > 0 && ets > 0 && fabs(ts - ets) < 0.05) return YES;
        if (now - erec < 3.0) return YES;
    }
    [MM2NFDedup addObject:@{@"title": title ?: @"", @"body": body ?: @"",
                            @"ts": @(ts), @"rec": @(now)}];
    while (MM2NFDedup.count > 128) [MM2NFDedup removeObjectAtIndex:0];
    return NO;
}
static void MM2NFRemoveBullet(UIView *bullet) {
    [bullet.layer removeAnimationForKey:@"NotiflyXLandscapeBulletSlide"];
    [bullet removeFromSuperview];
    [MM2NFBullets removeObject:bullet];
    if (MM2NFBullets.count == 0) MM2NFWin.hidden = YES;
}
static void MM2NFClearBullets(void) {
    for (UIView *b in [MM2NFBullets copy]) [b removeFromSuperview];
    [MM2NFBullets removeAllObjects];
    MM2NFWin.hidden = YES;
}
static void MM2NFOpenRequest(id req) {
    id action = MM2Msg(req, NSSelectorFromString(@"defaultAction"));
    id runner = MM2Msg(action, NSSelectorFromString(@"actionRunner"));
    SEL exec = NSSelectorFromString(@"executeAction:fromOrigin:endpoint:withResult:");
    if (runner && action && [runner respondsToSelector:exec]) {
        @try { ((void (*)(id, SEL, id, id, id, id))objc_msgSend)(
            runner, exec, action, @"BulletinDestinationBanner", nil, nil); return; }
        @catch (__unused NSException *e) {}
    }
    NSString *urlStr = MM2NFString(action, @[@"launchURL", @"url"]);
    NSURL *url = urlStr ? [NSURL URLWithString:urlStr] : nil;
    if (url && [[UIApplication sharedApplication] canOpenURL:url]) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        return;
    }
    NSString *bundle = MM2NFString(action, @[@"launchBundleID"]) ?: MM2NFSectionID(req);
    if (!bundle || [bundle isEqualToString:@"com.apple.springboard"]) return;
    id app = [UIApplication sharedApplication];
    SEL launch = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
    if ([app respondsToSelector:launch]) {
        @try { ((BOOL (*)(id, SEL, id, BOOL))objc_msgSend)(app, launch, bundle, NO); return; }
        @catch (__unused NSException *e) {}
    }
    id workspace = MM2Msg(NSClassFromString(@"LSApplicationWorkspace"),
                          NSSelectorFromString(@"defaultWorkspace"));
    MM2Void1(workspace, NSSelectorFromString(@"openApplicationWithBundleID:"), bundle);
}
@interface MM2NFInteraction : NSObject
@property (nonatomic, strong) id request;
@property (nonatomic, weak) UIView *bullet;
- (void)ti_landscapeBulletTap:(UITapGestureRecognizer *)g;
- (void)ti_landscapeBulletLongPress:(UILongPressGestureRecognizer *)g;
@end
@implementation MM2NFInteraction
- (void)ti_landscapeBulletTap:(UITapGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateEnded) return;
    id req = self.request;
    MM2NFRemoveBullet(self.bullet);
    if (req) MM2NFOpenRequest(req);
}
- (void)ti_landscapeBulletLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) MM2NFRemoveBullet(self.bullet);
}
@end
static const char *MM2NFInteractionKey = "MM2NFInteraction";

static void MM2NFEnsureWindow(void) {
    if (MM2NFWin) return;
    UIWindowScene *scene = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
    }
    if (!scene) return;
    MM2NFWin = [[MM2NFWindow alloc] initWithWindowScene:scene];
    MM2NFController *vc = [MM2NFController new];
    vc.view.backgroundColor = [UIColor clearColor];
    MM2NFWin.rootViewController = vc;
    MM2NFWin.windowLevel = 3100;
    MM2NFWin.opaque = NO;
    MM2NFWin.backgroundColor = [UIColor clearColor];
    MM2NFWin.userInteractionEnabled = YES;
    MM2NFWin.hidden = YES;
    MM2NFContainer = [[UIView alloc] initWithFrame:vc.view.bounds];
    MM2NFContainer.backgroundColor = [UIColor clearColor];
    MM2NFContainer.autoresizingMask = UIViewAutoresizingNone;
    [vc.view addSubview:MM2NFContainer];
    if (!MM2NFBullets) MM2NFBullets = [NSMutableArray array];
}
static void MM2NFShowBullet(id req, NSString *title, NSString *body, NSString *sectionID) {
    if (!MM2NFOn() || MM2NFLocked() || !MM2NFLandscape()) return;
    MM2NFEnsureWindow();
    CGFloat scale = 1.0; // ScalePercent=100 固化
    CGSize screen = [UIScreen mainScreen].bounds.size;
    CGFloat screenW = MAX(screen.width, screen.height);
    UIFont *titleFont = [UIFont boldSystemFontOfSize:12.5 * scale];
    UIFont *bodyFont = [UIFont systemFontOfSize:12.0 * scale];
    CGFloat maxTextW = MIN(330 * scale, screenW * 0.48);
    CGFloat titleW = MIN([title sizeWithAttributes:@{NSFontAttributeName: titleFont}].width, maxTextW);
    CGFloat bodyW = MIN([body sizeWithAttributes:@{NSFontAttributeName: bodyFont}].width, maxTextW);
    CGFloat width = MIN(MAX(MAX(titleW, bodyW) + 62 * scale, 190 * scale),
                        MIN(420 * scale, screenW * 0.78));
    CGFloat height = 44 * scale;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSInteger track = 0;
    for (NSInteger i = 1; i < 3; i++)
        if (MM2NFTrackFreeAt[i] < MM2NFTrackFreeAt[track]) track = i;
    CGFloat x = screenW + 18 * scale;
    CGFloat y = 10 * scale + track * (height + 10 * scale);
    UIView *bullet = [[UIView alloc] initWithFrame:CGRectMake(x, y, width, height)];
    bullet.tag = MM2NFBulletTag;
    // 白样式固化开: 浅底深字; Opacity=88
    bullet.backgroundColor = [UIColor colorWithWhite:0.98 alpha:0.88];
    bullet.layer.cornerRadius = height / 2.0;
    bullet.layer.masksToBounds = NO;
    bullet.layer.shadowColor = [UIColor blackColor].CGColor;
    bullet.layer.shadowOpacity = 0.18;
    bullet.layer.shadowRadius = 5 * scale;
    bullet.layer.shadowOffset = CGSizeMake(0, 2 * scale);
    UIImageView *iconView = [[UIImageView alloc]
        initWithFrame:CGRectMake(8 * scale, 7 * scale, 30 * scale, 30 * scale)];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.layer.cornerRadius = 7 * scale;
    iconView.layer.masksToBounds = YES;
    if (sectionID) {
        SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
        if ([UIImage respondsToSelector:iconSel]) {
            @try { iconView.image = ((id (*)(id, SEL, id, NSInteger, CGFloat))objc_msgSend)(
                [UIImage class], iconSel, sectionID, (NSInteger)0, [UIScreen mainScreen].scale); }
            @catch (__unused NSException *e) {}
        }
    }
    [bullet addSubview:iconView];
    UILabel *titleLabel = [[UILabel alloc]
        initWithFrame:CGRectMake(46 * scale, 5 * scale, width - 58 * scale, 16 * scale)];
    titleLabel.font = titleFont;
    titleLabel.text = title;
    titleLabel.textColor = [UIColor colorWithWhite:0.04 alpha:0.96];
    titleLabel.numberOfLines = 1;
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [bullet addSubview:titleLabel];
    UILabel *bodyLabel = [[UILabel alloc]
        initWithFrame:CGRectMake(46 * scale, 22 * scale, width - 58 * scale, 16 * scale)];
    bodyLabel.font = bodyFont;
    bodyLabel.text = body;
    bodyLabel.textColor = [UIColor colorWithWhite:0.08 alpha:0.7];
    bodyLabel.numberOfLines = 1;
    bodyLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [bullet addSubview:bodyLabel];
    MM2NFInteraction *interaction = [MM2NFInteraction new];
    interaction.request = req;
    interaction.bullet = bullet;
    objc_setAssociatedObject(bullet, MM2NFInteractionKey, interaction,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:interaction action:@selector(ti_landscapeBulletTap:)];
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc]
        initWithTarget:interaction action:@selector(ti_landscapeBulletLongPress:)];
    press.minimumPressDuration = 0.45;
    [tap requireGestureRecognizerToFail:press];
    [bullet addGestureRecognizer:tap];
    [bullet addGestureRecognizer:press];
    MM2NFContainer.frame = CGRectMake(0, 0, screenW, MIN(screen.width, screen.height));
    [MM2NFContainer addSubview:bullet];
    [MM2NFBullets addObject:bullet];
    MM2NFWin.hidden = NO;
    CGFloat duration = MIN(MAX((screenW + width + 36) / 125.0, 4.5), 8.0);
    MM2NFTrackFreeAt[track] = now + MIN(duration * 0.42, 2.2);
    CGPoint from = bullet.center;
    CGPoint to = CGPointMake(-width / 2.0, from.y);
    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"position"];
    anim.fromValue = [NSValue valueWithCGPoint:from];
    anim.toValue = [NSValue valueWithCGPoint:to];
    anim.duration = duration;
    anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    bullet.layer.position = to;
    [bullet.layer addAnimation:anim forKey:@"NotiflyXLandscapeBulletSlide"];
    __weak UIView *weakBullet = bullet;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                   (int64_t)((duration + 0.08) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ MM2NFRemoveBullet(weakBullet); });
}
// 返回 YES 表示已弹幕处理(抑制原生横幅)
static BOOL MM2NFHandleRequest(id req) {
    if (!MM2NFOn() || !req) return NO;
    if (MM2NFStartTime > 0 && CFAbsoluteTimeGetCurrent() - MM2NFStartTime < 3.0) return NO;
    if (MM2NFLocked() || !MM2NFLandscape()) return NO;
    if (MM2Bool(req, NSSelectorFromString(@"isCriticalAlert"))) return NO;
    if (MM2NFIsAlarm(req)) return NO;
    NSString *title = MM2NFString(req, @[@"primaryTitleText", @"title", @"header",
                                         @"headline", @"primaryText"]) ?: @"";
    NSString *body = MM2NFString(req, @[@"body", @"primarySubtitleText", @"subtitle",
                                        @"summaryText", @"secondaryText", @"summary",
                                        @"text", @"message"]) ?: @"";
    if (!title.length && !body.length) return NO;
    if (!title.length) { title = body; body = @""; }
    NSTimeInterval ts = MM2NFRequestTime(req);
    if (ts > 0 && fabs([NSDate timeIntervalSinceReferenceDate] - ts) > 5.0 &&
        ts > 100000000) return NO; // 非新鲜通知不弹(approx)
    if (MM2NFIsDuplicate(title, body, ts)) return YES; // 重复: 抑制横幅但不重复弹
    NSString *sectionID = MM2NFSectionID(req);
    dispatch_async(dispatch_get_main_queue(), ^{
        MM2NFShowBullet(req, title, body, sectionID);
    });
    return YES;
}
static IMP MM2NFOrigDispatcherPost, MM2NFOrigCanReceive, MM2NFOrigBannerPost,
    MM2NFOrigBannerPostModal, MM2NFOrigAlertQueuePost, MM2NFOrigOrientation,
    MM2NFOrigLaunch;
static void MM2NFDispatcherPost(id self, SEL _cmd, id req) {
    BOOL handled = MM2NFHandleRequest(req);
    if (!handled && MM2NFOrigDispatcherPost)
        ((void (*)(id, SEL, id))MM2NFOrigDispatcherPost)(self, _cmd, req);
}
static BOOL MM2NFCanReceive(id self, SEL _cmd, id req) {
    BOOL orig = MM2NFOrigCanReceive
        ? ((BOOL (*)(id, SEL, id))MM2NFOrigCanReceive)(self, _cmd, req) : YES;
    if (!orig || !MM2NFOn()) return orig;
    if (MM2NFIsAlarm(req)) return YES;
    return !MM2NFHandleRequest(req);
}
static void MM2NFBannerPost(id self, SEL _cmd, id req, id coalesced) {
    if (MM2NFHandleRequest(req)) return;
    if (MM2NFOrigBannerPost)
        ((void (*)(id, SEL, id, id))MM2NFOrigBannerPost)(self, _cmd, req, coalesced);
}
static void MM2NFBannerPostModal(id self, SEL _cmd, id req, id coalesced,
                                 BOOL modal, id sourceAction, id completion) {
    if (MM2NFHandleRequest(req)) {
        if (completion) ((void (^)(void))completion)();
        return;
    }
    if (MM2NFOrigBannerPostModal)
        ((void (*)(id, SEL, id, id, BOOL, id, id))MM2NFOrigBannerPostModal)(
            self, _cmd, req, coalesced, modal, sourceAction, completion);
}
static void MM2NFAlertQueuePost(id self, SEL _cmd, id req, id coalesced) {
    if (MM2NFHandleRequest(req)) return;
    if (MM2NFOrigAlertQueuePost)
        ((void (*)(id, SEL, id, id))MM2NFOrigAlertQueuePost)(self, _cmd, req, coalesced);
}
static void MM2NFOrientationChanged(id self, SEL _cmd, NSInteger orientation,
                                    double duration, BOOL mirrored, BOOL force, id logMessage) {
    MM2NFLastOrientation = orientation;
    if (MM2NFOrigOrientation)
        ((void (*)(id, SEL, NSInteger, double, BOOL, BOOL, id))MM2NFOrigOrientation)(
            self, _cmd, orientation, duration, mirrored, force, logMessage);
    if (!MM2NFOn() || (orientation != 3 && orientation != 4)) MM2NFClearBullets();
}
static void MM2NFLaunch(id self, SEL _cmd, id app) {
    if (MM2NFOrigLaunch) ((void (*)(id, SEL, id))MM2NFOrigLaunch)(self, _cmd, app);
    MM2NFLastOrientation = MM2NFOrientation();
}
static void MM2NFTestCallback(CFNotificationCenterRef center, void *observer,
                              CFNotificationName name, const void *object,
                              CFDictionaryRef userInfo) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (MM2NFOn() && !MM2NFLocked() && MM2NFLandscape())
            MM2NFShowBullet([MM2NFTestRequest new], @"NotiflyX 测试",
                            @"横屏弹幕测试 · 长按关闭",
                            @"com.banshengnianhua.danmunotify.test");
    });
}
static void MM2InstallNotiflyX(void) {
    if (MM2NFStartTime == 0) MM2NFStartTime = CFAbsoluteTimeGetCurrent();
    struct { const char *cls; const char *sel; IMP imp; IMP *orig; } hooks[] = {
        {"NCNotificationDispatcher", "postNotificationWithRequest:",
         (IMP)MM2NFDispatcherPost, &MM2NFOrigDispatcherPost},
        {"SBNotificationBannerDestination", "canReceiveNotificationRequest:",
         (IMP)MM2NFCanReceive, &MM2NFOrigCanReceive},
        {"SBNotificationBannerDestination", "postNotificationRequest:forCoalescedNotification:",
         (IMP)MM2NFBannerPost, &MM2NFOrigBannerPost},
        {"SBNotificationBannerDestination",
         "_postNotificationRequest:forCoalescedNotification:modal:sourceAction:completion:",
         (IMP)MM2NFBannerPostModal, &MM2NFOrigBannerPostModal},
        {"NCNotificationAlertQueue", "postNotificationRequest:forCoalescedNotification:",
         (IMP)MM2NFAlertQueuePost, &MM2NFOrigAlertQueuePost},
        {"SpringBoard", "noteInterfaceOrientationChanged:duration:updateMirroredDisplays:force:logMessage:",
         (IMP)MM2NFOrientationChanged, &MM2NFOrigOrientation},
        {"SpringBoard", "applicationDidFinishLaunching:", (IMP)MM2NFLaunch, &MM2NFOrigLaunch},
    };
    for (unsigned i = 0; i < sizeof(hooks) / sizeof(hooks[0]); i++) {
        Class c = objc_getClass(hooks[i].cls);
        if (c && class_getInstanceMethod(c, sel_registerName(hooks[i].sel)))
            MMSwizzle(c, sel_registerName(hooks[i].sel), hooks[i].imp, hooks[i].orig);
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL, MM2NFTestCallback,
            CFSTR("com.banshengnianhua.danmunotify/test-notification"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    });
    if (!MM2NFOn()) MM2NFClearBullets();
}

// ============================================================
// 入口(幂等;关时各 hook 走原逻辑并还原)
// ============================================================
void MMInstallBatch2(void) {
    if (SBXIsGuardedFamily()) return;
    if (![MMBundleID() isEqualToString:@"com.apple.springboard"]) return;
    MMGateInit();
    MM2InstallEvanesco();
    MM2InstallOneNotif();
    MM2InstallNotiflyX();
}
void MMInstallBatch2Ctor(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.springboard"]) return;
    MMGateInit();
    dispatch_async(dispatch_get_main_queue(), ^{
        MMInstallBatch2();
        // 私有类可能晚注册: 前约 45 秒每 0.5s 补装(原 NotiflyX 同策略)
        __block NSInteger retries = 0;
        __block NSTimer *timer = [NSTimer
            scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
                MMInstallBatch2();
                if (++retries >= 90) { [t invalidate]; timer = nil; }
            }];
    });
}
