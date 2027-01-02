// 系统军刀并入十项之二:双指展开清角标(com.fizz.ripple 机制)/
// 相机镜头锁定(wiki.qaq.lenslock 机制)/闹钟搜索(com.icraze.alarmsearch 机制)。
// 均干净自写;双指清角标默认关(缺键=关),镜头锁定/闹钟搜索默认开。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>

#pragma mark - 门控
static NSArray<NSString *> *MT2Keys(void) {
    return @[@"rippleEnabled", @"lensLockEnabled", @"alarmSearchEnabled"];
}
static NSDictionary<NSString *, NSNumber *> *mt2GateCache;
static void MT2ReloadGates(void) {
    NSMutableDictionary<NSString *, NSNumber *> *cache =
        [NSMutableDictionary dictionary];
    NSString *plistPath = @"/var/mobile/Library/Preferences/com.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    [paths addObject:[@"/var/jb" stringByAppendingString:plistPath]];
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [paths addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry] stringByAppendingString:plistPath]];
    }
    [paths addObject:plistPath];
    NSDictionary *dict = nil;
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([d isKindOfClass:[NSDictionary class]]) { dict = d; break; }
    }
    for (NSString *key in MT2Keys()) {
        id v = dict ? dict[key] : nil;
        if ([key isEqualToString:@"rippleEnabled"]) {
            // 双指清角标默认关。notify 单键 gate 显式值(state 1/2)
            // 优先于文件:MT2 路径枚举可能读到残留 jbroot 旧 plist 的
            // 显式 false,设置页/Tweak 发布端读的才是当前文件,
            // 旧版文件 false 吞掉 notify 显式开致开关开着恒无效。
            static int rippleToken = -1;
            if (rippleToken == -1 &&
                notify_register_check("com.systembox.gate.rippleEnabled",
                                      &rippleToken) != NOTIFY_STATUS_OK)
                rippleToken = -1;
            uint64_t st = 0;
            BOOL haveState = rippleToken != -1 &&
                notify_get_state(rippleToken, &st) == NOTIFY_STATUS_OK &&
                (st == 1 || st == 2);
            if (haveState) {
                cache[key] = @(st == 2);
                continue;
            }
            if (!v) { cache[key] = @NO; continue; }
        }
        if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]]) {
            cache[key] = @([v boolValue]); continue;
        }
        // 文件可读但缺键时也不能直接默认开:残留旧 plist 缺键会吞
        // 设置页显式关,须先查单键 notify gate(同 MergedMore 修法)。
        static NSMutableDictionary<NSString *, NSNumber *> *tokens;
        if (!tokens) tokens = [NSMutableDictionary dictionary];
        int token = tokens[key] ? tokens[key].intValue : -1;
        if (token == -1) {
            NSString *name = [@"com.systembox.gate." stringByAppendingString:key];
            if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
                token = -1;
            if (token != -1) tokens[key] = @(token); // 注册失败不缓存,下次重试
        }
        uint64_t state = 0;
        BOOL explicitOff = token != -1 &&
            notify_get_state(token, &state) == NOTIFY_STATUS_OK && state == 1;
        cache[key] = @(!explicitOff);
    }
    mt2GateCache = [cache copy]; // 不可变快照,任意线程读安全
}
static BOOL MT2On(NSString *key) {
    NSNumber *v = mt2GateCache[key];
    if (v) return v.boolValue;
    return ![key isEqualToString:@"rippleEnabled"]; // 双指清角标默认关
}
static void MT2RestoreBadgesIfOff(void);
static void MT2InstallAll(void);
static void MT2PrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                            const void *obj, CFDictionaryRef u) {
    MT2ReloadGates();
    MT2RestoreBadgesIfOff();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       MT2ReloadGates(); MT2RestoreBadgesIfOff(); MT2InstallAll();
                   });
}
static BOOL MT2Install(Class cls, SEL sel, IMP imp, IMP *origOut) {
    if (!cls || !sel || !imp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == imp) return YES;
    if (origOut && !*origOut) *origOut = orig;
    if (class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) return YES;
    method_setImplementation(m, imp);
    return YES;
}
static id MT2Call(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL MT2CallBool(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}
static BOOL MT2OwnsMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    BOOL own = NO;
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(list[i]) == sel) { own = YES; break; }
    free(list);
    return own;
}

#pragma mark - 双指展开清角标
static BOOL mt2InsideClear;
static NSMutableDictionary<NSString *, NSNumber *> *mt2Suppression;
static NSLock *mt2SuppressionLock;
static NSString *MT2SuppressionPath(void) {
    NSString *rel = @"/var/mobile/Library/SystemBox/badge-suppression.plist";
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [dirs addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry] stringByAppendingString:rel]];
    }
    [dirs addObject:[@"/var/jb" stringByAppendingString:rel]];
    [dirs addObject:rel];
    for (NSString *path in dirs) {
        NSString *dir = [path stringByDeletingLastPathComponent];
        if ([[NSFileManager defaultManager] createDirectoryAtPath:dir
            withIntermediateDirectories:YES attributes:nil error:nil])
            return path;
    }
    return [NSTemporaryDirectory() stringByAppendingPathComponent:
            @"SystemBox-badge-suppression.plist"];
}
static NSMutableDictionary *MT2SuppressionTable(void) {
    if (!mt2SuppressionLock) mt2SuppressionLock = [[NSLock alloc] init];
    if (!mt2Suppression) {
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:
                               MT2SuppressionPath()];
        mt2Suppression = [saved isKindOfClass:[NSDictionary class]]
            ? [saved mutableCopy] : [NSMutableDictionary dictionary];
    }
    return mt2Suppression;
}
static void MT2PersistSuppression(void) {
    [MT2SuppressionTable() writeToFile:MT2SuppressionPath() atomically:YES];
}
static long long MT2BadgeNumber(id value) {
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSString class]])
        return [value longLongValue];
    return 0;
}
static BOOL MT2ShouldSuppress(NSString *bundleID, id newValue) {
    if (mt2InsideClear || !bundleID.length) return NO;
    if (!newValue || MT2BadgeNumber(newValue) <= 0) {
        // 角标清零:删抑制记录,同数字新角标不再被误压
        if (!mt2SuppressionLock) mt2SuppressionLock = [[NSLock alloc] init];
        [mt2SuppressionLock lock];
        if (MT2SuppressionTable()[bundleID]) {
            [MT2SuppressionTable() removeObjectForKey:bundleID];
            MT2PersistSuppression();
        }
        [mt2SuppressionLock unlock];
        return NO;
    }
    if (!MT2On(@"rippleEnabled")) return NO;
    if (!mt2SuppressionLock) mt2SuppressionLock = [[NSLock alloc] init];
    [mt2SuppressionLock lock];
    NSNumber *record = MT2SuppressionTable()[bundleID];
    BOOL suppress = NO;
    if (record) {
        if (record.longLongValue == MT2BadgeNumber(newValue)) suppress = YES;
        else {
            [MT2SuppressionTable() removeObjectForKey:bundleID];
            MT2PersistSuppression();
        }
    }
    [mt2SuppressionLock unlock];
    return suppress;
}
static IMP mt2OrigBadgePrepare, mt2OrigBadgeConfigure, mt2OrigBadgeConfigureAnimated;
static IMP mt2OrigSetBadgeValue, mt2OrigRemoteBadge, mt2OrigIconSetBadge;
static void MT2CleanBadgeView(id view) {
    if (![view isKindOfClass:[UIView class]]) return;
    [[(UIView *)view layer] removeAnimationForKey:@"com.systembox.badge.pop"];
    [[(UIView *)view layer] removeAnimationForKey:@"com.systembox.badge.pop.scale"];
    [(UIView *)view setHidden:NO];
    [(UIView *)view setAlpha:1];
}
static void MT2BadgePrepare(id self, SEL _cmd) {
    MT2CleanBadgeView(self);
    if (mt2OrigBadgePrepare) ((void (*)(id, SEL))mt2OrigBadgePrepare)(self, _cmd);
}
static void MT2BadgeConfigure(id self, SEL _cmd, id icon, id provider) {
    MT2CleanBadgeView(self);
    if (mt2OrigBadgeConfigure)
        ((void (*)(id, SEL, id, id))mt2OrigBadgeConfigure)(self, _cmd, icon, provider);
}
static void MT2BadgeConfigureAnimated(id self, SEL _cmd, id icon, id provider, id animator) {
    MT2CleanBadgeView(self);
    if (mt2OrigBadgeConfigureAnimated)
        ((void (*)(id, SEL, id, id, id))mt2OrigBadgeConfigureAnimated)
            (self, _cmd, icon, provider, animator);
}
static void MT2SetBadgeValue(id self, SEL _cmd, id value) {
    NSString *bundleID = MT2Call(self, @selector(bundleIdentifier));
    if ([bundleID isKindOfClass:[NSString class]] &&
        MT2ShouldSuppress(bundleID, value)) return;
    if (mt2OrigSetBadgeValue)
        ((void (*)(id, SEL, id))mt2OrigSetBadgeValue)(self, _cmd, value);
}
static void MT2RemoteBadge(id self, SEL _cmd) {
    NSString *bundleID = MT2Call(self, @selector(bundleIdentifier));
    id value = MT2Call(self, NSSelectorFromString(@"badgeValue"));
    if ([bundleID isKindOfClass:[NSString class]] &&
        MT2ShouldSuppress(bundleID, value)) return;
    if (mt2OrigRemoteBadge) ((void (*)(id, SEL))mt2OrigRemoteBadge)(self, _cmd);
}
static void MT2IconSetBadge(id self, SEL _cmd, id badge) {
    id application = MT2Call(self, NSSelectorFromString(@"application"));
    NSString *bundleID = MT2Call(application, @selector(bundleIdentifier));
    if ([bundleID isKindOfClass:[NSString class]] &&
        MT2ShouldSuppress(bundleID, badge)) return;
    if (mt2OrigIconSetBadge)
        ((void (*)(id, SEL, id))mt2OrigIconSetBadge)(self, _cmd, badge);
}
static BOOL MT2IsEditing(void) {
    Class cls = objc_getClass("SBIconController");
    id controller = MT2Call(cls, NSSelectorFromString(@"sharedInstance"));
    if (MT2CallBool(controller, NSSelectorFromString(@"isEditing"))) return YES;
    id manager = MT2Call(controller, NSSelectorFromString(@"iconManager"));
    return MT2CallBool(manager, NSSelectorFromString(@"isEditing"));
}
static NSArray *MT2LeafIcons(void) {
    Class cls = objc_getClass("SBIconController");
    id controller = MT2Call(cls, NSSelectorFromString(@"sharedInstance"));
    id manager = MT2Call(controller, NSSelectorFromString(@"iconManager"));
    id model = MT2Call(manager, NSSelectorFromString(@"iconModel"));
    if (!model) model = MT2Call(controller, NSSelectorFromString(@"iconModel"));
    id icons = MT2Call(model, NSSelectorFromString(@"leafIcons"));
    return [icons isKindOfClass:[NSArray class]] ? icons : @[];
}
static BOOL MT2HasBadges(void) {
    for (id icon in MT2LeafIcons()) {
        id badge = MT2Call(icon, NSSelectorFromString(@"badgeNumberOrString"));
        if (badge && MT2BadgeNumber(badge) > 0) return YES;
    }
    return NO;
}
static NSHashTable *mt2PoppingBadges;
static void MT2ClearBadges(void) {
    if (!mt2SuppressionLock) mt2SuppressionLock = [[NSLock alloc] init];
    [mt2SuppressionLock lock];
    for (id icon in MT2LeafIcons()) {
        id badge = MT2Call(icon, NSSelectorFromString(@"badgeNumberOrString"));
        if (!badge) continue;
        id application = MT2Call(icon, NSSelectorFromString(@"application"));
        NSString *bundleID = MT2Call(application, @selector(bundleIdentifier));
        if ([bundleID isKindOfClass:[NSString class]] && bundleID.length) {
            MT2SuppressionTable()[bundleID] = @(MT2BadgeNumber(badge));
        }
    }
    MT2PersistSuppression();
    [mt2SuppressionLock unlock];
    mt2InsideClear = YES;
    for (id icon in MT2LeafIcons()) {
        id badge = MT2Call(icon, NSSelectorFromString(@"badgeNumberOrString"));
        if (!badge) continue;
        id application = MT2Call(icon, NSSelectorFromString(@"application"));
        if ([application respondsToSelector:NSSelectorFromString(@"setBadgeValue:")])
            ((void (*)(id, SEL, id))objc_msgSend)
                (application, NSSelectorFromString(@"setBadgeValue:"), nil);
        if ([icon respondsToSelector:NSSelectorFromString(@"setBadge:")])
            ((void (*)(id, SEL, id))objc_msgSend)
                (icon, NSSelectorFromString(@"setBadge:"), nil);
        if ([icon respondsToSelector:NSSelectorFromString(@"noteBadgeDidChange")])
            ((void (*)(id, SEL))objc_msgSend)
                (icon, NSSelectorFromString(@"noteBadgeDidChange"));
    }
    mt2InsideClear = NO;
    for (UIView *badgeView in [mt2PoppingBadges allObjects]) {
        [[badgeView layer] removeAnimationForKey:@"com.systembox.badge.pop"];
        [[badgeView layer] removeAnimationForKey:@"com.systembox.badge.pop.scale"];
        if (badgeView.window) badgeView.hidden = YES;
    }
    [mt2PoppingBadges removeAllObjects];
}
static NSUInteger mt2RippleGeneration;
static void MT2RestoreBadgesIfOff(void) {
    if (MT2On(@"rippleEnabled")) return;
    mt2RippleGeneration++; // 关开关使进行中的触发清除失效(关开快速切换不误清)
    if (!mt2SuppressionLock) mt2SuppressionLock = [[NSLock alloc] init];
    [mt2SuppressionLock lock];
    NSDictionary *saved = [MT2SuppressionTable() copy];
    if (saved.count) {
        [MT2SuppressionTable() removeAllObjects];
        MT2PersistSuppression();
    }
    [mt2SuppressionLock unlock];
    if (!saved.count) return;
    // 关开关还原:按抑制表恢复原数值(数值已变化的条目早已被删,不会旧值覆盖)
    mt2InsideClear = YES;
    for (id icon in MT2LeafIcons()) {
        id application = MT2Call(icon, NSSelectorFromString(@"application"));
        NSString *bid = MT2Call(application, @selector(bundleIdentifier));
        NSNumber *num = [bid isKindOfClass:[NSString class]] ? saved[bid] : nil;
        if (!num) continue;
        if ([application respondsToSelector:NSSelectorFromString(@"setBadgeValue:")])
            ((void (*)(id, SEL, id))objc_msgSend)
                (application, NSSelectorFromString(@"setBadgeValue:"), num);
        if ([icon respondsToSelector:NSSelectorFromString(@"noteBadgeDidChange")])
            ((void (*)(id, SEL))objc_msgSend)
                (icon, NSSelectorFromString(@"noteBadgeDidChange"));
    }
    mt2InsideClear = NO;
}
static void MT2RippleResetCleanup(void);
@interface SBXRipplePinch : UIPinchGestureRecognizer
@property (nonatomic) CGFloat baseSpan;
@property (nonatomic) CGFloat lastSpan;
@property (nonatomic) BOOL tracking;
@end
@implementation SBXRipplePinch
- (CGFloat)currentSpan:(NSSet<UITouch *> *)touches {
    NSMutableArray<UITouch *> *active = [NSMutableArray array];
    for (UITouch *touch in touches)
        if (touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled)
            [active addObject:touch];
    if (active.count < 2) return 0;
    CGPoint a = [active[0] locationInView:self.view];
    CGPoint b = [active[1] locationInView:self.view];
    return hypot(b.x - a.x, b.y - a.y);
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    CGFloat span = [self currentSpan:event.allTouches];
    if (span > 0 && !self.tracking) {
        self.tracking = YES; self.baseSpan = span; self.lastSpan = span;
    }
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    CGFloat span = [self currentSpan:event.allTouches];
    if (span > 0) {
        if (!self.tracking) { self.tracking = YES; self.baseSpan = span; }
        self.lastSpan = span;
    }
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    // 原版 touchesEnded 先用含 Ended 的触点更新 span 再 super,
    // 防快速抬指时 lastSpan 停在上一次 Moved 导致 delta 偏小不触发。
    NSMutableArray<UITouch *> *active = [NSMutableArray array];
    for (UITouch *touch in event.allTouches)
        if (touch.phase != UITouchPhaseCancelled) [active addObject:touch];
    if (active.count >= 2 && self.tracking) {
        CGPoint a = [active[0] locationInView:self.view];
        CGPoint b = [active[1] locationInView:self.view];
        CGFloat span = hypot(b.x - a.x, b.y - a.y);
        if (span > 0) self.lastSpan = span;
    }
    [super touchesEnded:touches withEvent:event];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
}
- (void)reset {
    [super reset];
    self.tracking = NO; self.baseSpan = 0; self.lastSpan = 0;
    // 原版 reset:停跟随+还原 pan。防 recognizer 被系统 reset
    // (未走 Ended/Cancelled)时图标位移/pan 禁用残留。
    MT2RippleResetCleanup();
}
@end
@interface SBXRippleObserver : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)handlePinch:(SBXRipplePinch *)recognizer;
@end
static NSMutableArray<NSDictionary *> *mt2FollowIcons;
static CADisplayLink *mt2FollowLink;
static CGFloat mt2FollowShare, mt2FollowVelocity, mt2FollowTarget;
static NSTimeInterval mt2FollowLastTime;
static NSHashTable *mt2DisabledPans;
static void MT2CollectViews(UIView *view, int depth, NSMutableArray *icons,
                            NSMutableArray *badges) {
    if (!view || depth > 12) return;
    NSString *name = NSStringFromClass([view class]);
    if ([name isEqualToString:@"SBIconBadgeView"]) {
        if (badges && view.window && !view.hidden) [badges addObject:view];
    } else if ([name isEqualToString:@"SBIconView"]) {
        // 只收精确 SBIconView:文件夹小图标/Dock/资源库不参与位移
        if (view.window && !view.hidden && view.alpha >= 0.01) [icons addObject:view];
    }
    for (UIView *sub in view.subviews) MT2CollectViews(sub, depth + 1, icons, badges);
}
static NSArray<NSDictionary *> *MT2IconOffsets(UIView *scrollView, BOOL windowCenter,
                                               NSMutableArray *badgesOut) {
    NSMutableArray *icons = [NSMutableArray array];
    NSMutableArray *badges = [NSMutableArray array];
    // 只在目标桌面 scrollView 内收集,不扫全窗口(文件夹/Dock 不误伤)
    UIScrollView *root = (UIScrollView *)scrollView;
    MT2CollectViews(root, 0, icons, badges);
    if (badgesOut) [badgesOut addObjectsFromArray:badges];
    (void)windowCenter;
    CGPoint reference = CGPointMake(CGRectGetMidX(root.bounds) +
                                    root.contentOffset.x,
                                    CGRectGetMidY(root.bounds) +
                                    root.contentOffset.y);
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    CGFloat maxDistance = 1;
    for (UIView *icon in icons) {
        if (![icon isDescendantOfView:scrollView]) continue;
        CGRect frame = [icon convertRect:icon.bounds toView:root];
        CGRect visible = CGRectMake(root.contentOffset.x, root.contentOffset.y,
                                    root.bounds.size.width, root.bounds.size.height);
        if (!CGRectIntersectsRect(frame, visible)) continue;
        CGAffineTransform t = icon.transform;
        if (fabs(t.a - 1) > 0.01 || fabs(t.d - 1) > 0.01 ||
            fabs(t.b) > 0.01 || fabs(t.c) > 0.01) continue;
        CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        CGFloat distance = hypot(center.x - reference.x, center.y - reference.y);
        maxDistance = MAX(maxDistance, distance);
        [items addObject:@{@"view": icon, @"center": [NSValue valueWithCGPoint:center],
                           @"distance": @(distance),
                           @"origTransform": [NSValue valueWithCATransform3D:
                               icon.layer.transform]}];
    }
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    for (NSDictionary *item in items) {
        CGPoint center = [item[@"center"] CGPointValue];
        CGFloat scale = 26.0 / maxDistance;
        CGPoint offset = CGPointMake((center.x - reference.x) * scale,
                                     (center.y - reference.y) * scale);
        [result addObject:@{@"view": item[@"view"],
                            @"offset": [NSValue valueWithCGPoint:offset],
                            @"distance": item[@"distance"],
                            @"origTransform": item[@"origTransform"],
                            @"maxDistance": @(maxDistance)}];
    }
    return result;
}
static void MT2ApplyFollowItem(NSDictionary *item, CGPoint translation) {
    UIView *icon = item[@"view"];
    CATransform3D orig = [item[@"origTransform"] CATransform3DValue];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // 在原 transform 上叠加位移,恢复时精确还原,不清文件夹/Dock 变换
    icon.layer.transform = CATransform3DTranslate(orig, translation.x,
                                                 translation.y, 0);
    [CATransaction commit];
}
static void MT2FollowTick(void) {
    NSTimeInterval now = CACurrentMediaTime();
    CGFloat dt = mt2FollowLastTime ? now - mt2FollowLastTime : 1.0 / 60;
    mt2FollowLastTime = now;
    dt = MAX(1.0 / 240, MIN(1.0 / 30, dt));
    CGFloat acceleration = 400 * (mt2FollowTarget - mt2FollowShare) -
                           28 * mt2FollowVelocity;
    mt2FollowVelocity += acceleration * dt;
    mt2FollowShare += mt2FollowVelocity * dt;
    mt2FollowShare = MAX(-0.2, MIN(1.05, mt2FollowShare));
    for (NSDictionary *item in mt2FollowIcons) {
        CGPoint offset = [item[@"offset"] CGPointValue];
        MT2ApplyFollowItem(item,
            CGPointMake(offset.x * mt2FollowShare, offset.y * mt2FollowShare));
    }
}
@interface SBXRippleDriver : NSObject
- (void)tick:(CADisplayLink *)link;
@end
@implementation SBXRippleDriver
- (void)tick:(CADisplayLink *)link { MT2FollowTick(); }
@end
static SBXRippleDriver *mt2Driver;
static void MT2StartFollow(UIView *scrollView) {
    mt2FollowIcons = [MT2IconOffsets(scrollView, NO, nil) mutableCopy];
    for (NSDictionary *item in mt2FollowIcons) {
        UIView *icon = item[@"view"];
        [icon.layer removeAnimationForKey:@"com.systembox.ripple.back"];
        [icon.layer removeAnimationForKey:@"com.systembox.ripple.back.x"];
        [icon.layer removeAnimationForKey:@"com.systembox.ripple.back.y"];
        [icon.layer removeAnimationForKey:@"com.systembox.ripple.follow.x"];
        [icon.layer removeAnimationForKey:@"com.systembox.ripple.follow.y"];
    }
    mt2FollowShare = 0; mt2FollowVelocity = 0; mt2FollowTarget = 0;
    mt2FollowLastTime = 0;
    if (!mt2Driver) mt2Driver = [[SBXRippleDriver alloc] init];
    [mt2FollowLink invalidate];
    mt2FollowLink = [CADisplayLink displayLinkWithTarget:mt2Driver
                                                selector:@selector(tick:)];
    [mt2FollowLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}
static void MT2StopFollow(BOOL springBack) {
    [mt2FollowLink invalidate];
    mt2FollowLink = nil;
    if (springBack) {
        CFTimeInterval now = CACurrentMediaTime();
        for (NSDictionary *item in mt2FollowIcons) {
            UIView *icon = item[@"view"];
            CGPoint offset = [item[@"offset"] CGPointValue];
            CGFloat length = hypot(offset.x, offset.y);
            CGFloat delay = MIN(1, length / 26.0) * 0.12;
            CGPoint pos = CGPointMake(offset.x * mt2FollowShare,
                                      offset.y * mt2FollowShare);
            CGPoint vel = CGPointMake(offset.x * mt2FollowVelocity,
                                      offset.y * mt2FollowVelocity);
            CGFloat speed = hypot(vel.x, vel.y);
            if (speed > 400) { vel.x *= 400 / speed; vel.y *= 400 / speed; }
            [icon.layer removeAnimationForKey:@"com.systembox.ripple.back"];
            [icon.layer removeAnimationForKey:@"com.systembox.ripple.follow.x"];
            [icon.layer removeAnimationForKey:@"com.systembox.ripple.follow.y"];
            for (int axis = 0; axis < 2; axis++) {
                CGFloat from = axis == 0 ? pos.x : pos.y;
                CGFloat v = axis == 0 ? vel.x : vel.y;
                CASpringAnimation *anim = [CASpringAnimation
                    animationWithKeyPath:axis == 0
                        ? @"transform.translation.x"
                        : @"transform.translation.y"];
                anim.mass = 1; anim.stiffness = 170; anim.damping = 12.5;
                // CASpring initialVelocity 为相对位移归一化速度
                anim.initialVelocity = fabs(from) > 0.01
                    ? MAX(-10, MIN(10, v / (0 - from))) : 0;
                anim.fromValue = @(from);
                anim.toValue = @0;
                anim.duration = anim.settlingDuration;
                anim.beginTime = now + delay;
                anim.fillMode = kCAFillModeBackwards;
                [icon.layer addAnimation:anim forKey:axis == 0
                    ? @"com.systembox.ripple.back.x"
                    : @"com.systembox.ripple.back.y"];
            }
            MT2ApplyFollowItem(item, CGPointZero); // 精确还原原 transform
        }
    }
    mt2FollowIcons = nil;
    mt2FollowShare = 0; mt2FollowVelocity = 0; mt2FollowTarget = 0;
}
static void MT2DisableAncestorPans(UIView *view) {
    if (!mt2DisabledPans) mt2DisabledPans = [NSHashTable weakObjectsHashTable];
    UIView *current = view;
    for (int i = 0; current && i < 12; i++, current = current.superview) {
        for (UIGestureRecognizer *recognizer in current.gestureRecognizers) {
            if ([recognizer isKindOfClass:[UIPanGestureRecognizer class]] &&
                recognizer.enabled) {
                recognizer.enabled = NO;
                [mt2DisabledPans addObject:recognizer];
            }
        }
    }
}
static NSMutableDictionary<NSValue *, NSNumber *> *mt2PanOrigMaxTouches;
static void MT2LimitAncestorPans(UIView *view) {
    if (!mt2PanOrigMaxTouches)
        mt2PanOrigMaxTouches = [NSMutableDictionary dictionary];
    UIView *current = view;
    for (int i = 0; current && i < 12; i++, current = current.superview) {
        for (UIGestureRecognizer *recognizer in current.gestureRecognizers) {
            if (![recognizer isKindOfClass:[UIPanGestureRecognizer class]]) continue;
            UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)recognizer;
            if (pan.minimumNumberOfTouches <= 1 &&
                pan.maximumNumberOfTouches != 1) {
                mt2PanOrigMaxTouches[[NSValue valueWithNonretainedObject:pan]] =
                    @(pan.maximumNumberOfTouches);
                pan.maximumNumberOfTouches = 1;
            }
        }
    }
}
static void MT2RestorePans(void) {
    for (UIGestureRecognizer *recognizer in [mt2DisabledPans allObjects])
        recognizer.enabled = YES;
    [mt2DisabledPans removeAllObjects];
    // 还原 pan 最大触点数,不永久改桌面/文件夹翻页手势
    for (NSValue *key in mt2PanOrigMaxTouches) {
        UIPanGestureRecognizer *pan = key.nonretainedObjectValue;
        if (pan) pan.maximumNumberOfTouches =
            mt2PanOrigMaxTouches[key].unsignedIntegerValue;
    }
    [mt2PanOrigMaxTouches removeAllObjects];
}
static void MT2RippleResetCleanup(void) {
    if (mt2FollowIcons.count) MT2StopFollow(YES);
    MT2RestorePans();
}
static void MT2TriggerRipple(UIView *scrollView, CGFloat carriedShare) {
    (void)carriedShare;
    NSUInteger generation = mt2RippleGeneration;
    NSMutableArray *badges = [NSMutableArray array];
    // 复用跟随阶段收集的 items:origTransform 为位移前原值;触发时
    // 重新收集会把跟随位移污染进 origTransform,model 回不到 identity。
    NSArray<NSDictionary *> *items = [mt2FollowIcons copy];
    if (items.count) {
        NSMutableArray *icons = [NSMutableArray array];
        MT2CollectViews(scrollView, 0, icons, badges);
    } else {
        items = MT2IconOffsets(scrollView, YES, badges);
    }
    BOOL hadBadges = MT2HasBadges();
    NSTimeInterval total = badges.count ? 0.35 : 0;
    NSTimeInterval settle = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (!mt2PoppingBadges) mt2PoppingBadges = [NSHashTable weakObjectsHashTable];
    for (NSDictionary *item in items) {
        UIView *icon = item[@"view"];
        CGPoint offset = [item[@"offset"] CGPointValue];
        CGFloat length = hypot(offset.x, offset.y);
        CGFloat delay = MIN(1, length / 26.0) * 0.12;
        // 弹簧模拟生成关键帧(k=170 c=12.5,与非触发回弹共用)
        CGPoint pos = CGPointMake(offset.x * mt2FollowShare,
                                  offset.y * mt2FollowShare);
        CGPoint vel = CGPointMake(offset.x * mt2FollowVelocity,
                                  offset.y * mt2FollowVelocity);
        CGFloat speed = hypot(vel.x, vel.y);
        if (speed > 400) { vel.x *= 400 / speed; vel.y *= 400 / speed; }
        NSMutableArray *xs = [NSMutableArray array], *ys = [NSMutableArray array];
        NSMutableArray *times = [NSMutableArray array];
        CGFloat dt = 1.0 / 240, t = 0;
        BOOL crossedZero = NO;
        while (t < 1.4) {
            if ((int)lround(t * 240) % 4 == 0) {
                [xs addObject:@(pos.x)]; [ys addObject:@(pos.y)];
                [times addObject:@(t)];
            }
            CGPoint accel = CGPointMake(-170 * pos.x - 12.5 * vel.x,
                                        -170 * pos.y - 12.5 * vel.y);
            vel.x += accel.x * dt; vel.y += accel.y * dt;
            pos.x += vel.x * dt; pos.y += vel.y * dt;
            CGFloat radial = length > 0
                ? (pos.x * offset.x + pos.y * offset.y) / length : 0;
            if (radial > length && length > 0) {
                pos.x *= length / radial; pos.y *= length / radial;
            }
            if (!crossedZero && radial <= 0 && t > 0) {
                crossedZero = YES;
                settle = MAX(settle, delay + t);
            }
            t += dt;
            if (hypot(pos.x, pos.y) < 0.15 && hypot(vel.x, vel.y) < 2) break;
        }
        [xs addObject:@0]; [ys addObject:@0]; [times addObject:@(t)];
        total = MAX(total, delay + t);
        NSMutableArray *keyTimes = [NSMutableArray array];
        for (NSNumber *time in times)
            [keyTimes addObject:@(t > 0 ? time.doubleValue / t : 0)];
        for (int axis = 0; axis < 2; axis++) {
            CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:
                axis == 0 ? @"transform.translation.x" : @"transform.translation.y"];
            anim.values = axis == 0 ? xs : ys;
            anim.keyTimes = keyTimes;
            anim.duration = MAX(t, 0.01);
            anim.beginTime = now + delay;
            anim.fillMode = kCAFillModeBackwards;
            anim.calculationMode = kCAAnimationLinear;
            [icon.layer addAnimation:anim forKey:axis == 0
                ? @"com.systembox.ripple.follow.x"
                : @"com.systembox.ripple.follow.y"];
        }
        MT2ApplyFollowItem(item, CGPointZero);
    }
    for (UIView *badge in badges) {
        [mt2PoppingBadges addObject:badge];
        CGRect frame = [badge convertRect:badge.bounds toView:badge.window];
        CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        CGPoint windowCenter = CGPointMake(CGRectGetMidX(badge.window.bounds),
                                           CGRectGetMidY(badge.window.bounds));
        CGFloat distance = hypot(center.x - windowCenter.x,
                                 center.y - windowCenter.y);
        CGFloat delay = MIN(1, distance / 400.0) * 0.12;
        CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        scale.fromValue = @1; scale.toValue = @1.45;
        scale.duration = 0.25; scale.beginTime = now + delay;
        scale.fillMode = kCAFillModeForwards; scale.removedOnCompletion = NO;
        scale.timingFunction = [CAMediaTimingFunction
            functionWithName:kCAMediaTimingFunctionEaseOut];
        [badge.layer addAnimation:scale forKey:@"com.systembox.badge.pop.scale"];
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(badge.alpha); fade.toValue = @0;
        fade.duration = 0.25; fade.beginTime = now + delay;
        fade.fillMode = kCAFillModeForwards; fade.removedOnCompletion = NO;
        fade.timingFunction = [CAMediaTimingFunction
            functionWithName:kCAMediaTimingFunctionEaseOut];
        [badge.layer addAnimation:fade forKey:@"com.systembox.badge.pop"];
        total = MAX(total, delay + 0.25);
    }
    if (settle > 0 || items.count) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(MAX(settle, 0.05) * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc]
                    initWithStyle:hadBadges ? UIImpactFeedbackStyleRigid
                                            : UIImpactFeedbackStyleSoft];
                [generator prepare];
                [generator impactOccurred];
            });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)((total + 0.02) * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (!MT2On(@"rippleEnabled") || generation != mt2RippleGeneration) { // 动画途中关开关(或关开快速切换):不清除,还原角标视图
                for (UIView *bv in [mt2PoppingBadges allObjects]) MT2CleanBadgeView(bv);
                [mt2PoppingBadges removeAllObjects];
                return;
            }
            MT2ClearBadges();
        });
}
static void MT2SnapPaging(UIView *view, NSTimeInterval delay) {
    if (![view isKindOfClass:[UIScrollView class]]) return;
    __weak UIScrollView *weakScroll = (UIScrollView *)view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIScrollView *scroll = weakScroll;
        if (!scroll || !scroll.pagingEnabled ||
            scroll.bounds.size.width <= 0) return;
        if (scroll.isDragging || scroll.isDecelerating ||
            mt2FollowIcons.count) return; // 用户已接管/新一轮跟随,不抢
        CGFloat width = scroll.bounds.size.width;
        UIEdgeInsets inset = scroll.adjustedContentInset;
        CGFloat minX = -inset.left;
        CGFloat maxX = MAX(minX, scroll.contentSize.width - width +
                                 inset.right);
        CGFloat page = round((scroll.contentOffset.x - minX) / width);
        CGFloat target = MIN(maxX, MAX(minX, minX + page * width));
        CGFloat drift = fabs(target - scroll.contentOffset.x);
        if (drift > 0.5) {
            [scroll setContentOffset:CGPointMake(target,
                                                 scroll.contentOffset.y)
                            animated:drift > 2.0]; // 小漂移非 animated
        }
    });
}
@implementation SBXRippleObserver
+ (instancetype)shared {
    static SBXRippleObserver *observer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ observer = [[SBXRippleObserver alloc] init]; });
    return observer;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    BOOL ok = MT2On(@"rippleEnabled") && !MT2IsEditing();
    return ok;
}
- (void)handlePinch:(SBXRipplePinch *)recognizer {
    if (!MT2On(@"rippleEnabled") || MT2IsEditing()) {
        MT2StopFollow(YES); // 中途关开关/进编辑:停跟随并还原图标
        MT2RestorePans();
        MT2SnapPaging(recognizer.view, 0.35);
        return;
    }
    UIView *scrollView = recognizer.view;
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        if (!recognizer.tracking) {
            recognizer.tracking = YES;
            recognizer.baseSpan = recognizer.lastSpan;
        }
        MT2LimitAncestorPans(scrollView);
        // 不再禁用 ancestor pan:禁用正在进行的翻页会把 offset
        // 冻在两页之间(截图分页错位),且恢复后不吸附。
        MT2StartFollow(scrollView);
        UIImpactFeedbackGenerator *warm = [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleSoft];
        [warm prepare];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (recognizer.state == UIGestureRecognizerStatePossible ||
                recognizer.state == UIGestureRecognizerStateFailed)
                MT2RestorePans();
        });
    } else if (recognizer.state == UIGestureRecognizerStateChanged) {
        CGFloat span = MAX(recognizer.lastSpan, recognizer.baseSpan * recognizer.scale);
        recognizer.lastSpan = span;
        CGFloat progress = recognizer.baseSpan > 0
            ? (span - recognizer.baseSpan) / 70.0 : 0;
        mt2FollowTarget = progress > 0
            ? 1.0 * progress / (progress + 0.6364) : progress;
    } else if (recognizer.state == UIGestureRecognizerStateEnded) {
        CGFloat delta = recognizer.lastSpan - recognizer.baseSpan;
        // 原版 FIZZSpreadFinish:span 有效时 delta>=40 才触发;
        // span 无效(<=0)才退回 scale>1.02。
        // 双指起始间距大时再展开 40pt 很难,阈值放宽:
        // delta>=24 或 scale>=1.15 且 delta>=14。
        BOOL trigger = recognizer.lastSpan > 0
            ? (delta >= 24 || (recognizer.scale >= 1.15 && delta >= 14))
            : recognizer.scale > 1.02;
        CGFloat carried = mt2FollowShare;
        [mt2FollowLink invalidate]; mt2FollowLink = nil;
        if (trigger) {
            MT2TriggerRipple(scrollView, carried);
            mt2FollowIcons = nil;
        } else {
            MT2StopFollow(YES);
        }
        MT2RestorePans();
        MT2SnapPaging(scrollView, trigger ? 0.45 : 0.35);
    } else if (recognizer.state == UIGestureRecognizerStateCancelled ||
               recognizer.state == UIGestureRecognizerStateFailed) {
        MT2StopFollow(YES);
        MT2RestorePans();
        MT2SnapPaging(scrollView, 0.35);
    }
}
@end
static NSHashTable *mt2AttachedScrollViews;
static void MT2AttachRipple(UIView *scrollView) {
    if (!scrollView) return; // 挂载不看开关,handler 内判,开关后开也能用
    // 文件夹内分页 scrollView 不装:双指展开只在桌面生效。
    // 桌面祖先是 SBRootFolderView 同样含 Folder,旧判定把桌面也跳过
    // 致手势从未挂上;改为首个 Folder 祖先是 RootFolder 才放行,
    // 文件夹打开时内层 SBFolderView 先被遇到仍正确跳过。
    for (UIView *v = scrollView; v; v = v.superview) {
        NSString *name = NSStringFromClass([v class]);
        if (![name containsString:@"Folder"]) continue;
        if ([name containsString:@"RootFolder"]) break;
        return;
    }
    if (!mt2AttachedScrollViews)
        mt2AttachedScrollViews = [NSHashTable weakObjectsHashTable];
    if ([mt2AttachedScrollViews containsObject:scrollView]) {
        // 校验 pinch 还在,被系统摘掉则补挂
        for (UIGestureRecognizer *g in scrollView.gestureRecognizers)
            if ([g isKindOfClass:[SBXRipplePinch class]]) return;
        [mt2AttachedScrollViews removeObject:scrollView];
    }
    [mt2AttachedScrollViews addObject:scrollView];
    SBXRipplePinch *pinch = [[SBXRipplePinch alloc]
        initWithTarget:[SBXRippleObserver shared] action:@selector(handlePinch:)];
    pinch.delegate = [SBXRippleObserver shared];
    pinch.cancelsTouchesInView = YES;
    pinch.delaysTouchesBegan = NO;
    pinch.delaysTouchesEnded = NO;
    [scrollView addGestureRecognizer:pinch];
    // 不再永久改 ancestor pan 的 maximumNumberOfTouches;
    // pinch 开始时临时限制、结束还原(MT2LimitAncestorPans)
}
static void MT2ScanScrollViews(UIView *view, int depth) {
    if (!view || depth > 24) return;
    if ([NSStringFromClass([view class]) containsString:@"SBIconScrollView"])
        MT2AttachRipple(view);
    for (UIView *sub in view.subviews) MT2ScanScrollViews(sub, depth + 1);
}
static NSArray<UIWindow *> *MT2AllWindows(void) {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]])
            [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    for (UIWindow *window in [UIApplication sharedApplication].windows)
        if (![windows containsObject:window]) [windows addObject:window];
    return windows;
}
static void MT2ScanAllWindows(void) {
    NSArray<UIWindow *> *windows = MT2AllWindows();
    for (UIWindow *window in windows) MT2ScanScrollViews(window, 0);
}
static IMP mt2OrigScrollInit, mt2OrigScrollLayout, mt2OrigRootWillAppear;
static id MT2ScrollInit(id self, SEL _cmd, CGRect frame) {
    id result = ((id (*)(id, SEL, CGRect))mt2OrigScrollInit)(self, _cmd, frame);
    if (result) {
        __weak UIView *weakSelf = result;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf) MT2AttachRipple(weakSelf);
        });
    }
    return result;
}
static void MT2ScrollLayout(id self, SEL _cmd) {
    ((void (*)(id, SEL))mt2OrigScrollLayout)(self, _cmd);
    MT2AttachRipple(self);
}
static void MT2RootWillAppear(id self, SEL _cmd, id controller) {
    ((void (*)(id, SEL, id))mt2OrigRootWillAppear)(self, _cmd, controller);
    dispatch_async(dispatch_get_main_queue(), ^{ MT2ScanAllWindows(); });
}
static BOOL mt2RippleInstalled;
static void MT2InstallRipple(void) {
    if (mt2RippleInstalled) {
        // 每次调用都重扫桌面 scrollView 补挂手势(注销后新窗口/开关后开)
        dispatch_async(dispatch_get_main_queue(), ^{ MT2ScanAllWindows(); });
        return;
    }
    Class badgeCls = objc_getClass("SBIconBadgeView");
    Class appCls = objc_getClass("SBApplication");
    Class iconCls = objc_getClass("SBIcon");
    if (!badgeCls && !appCls) return;
    if (!MT2On(@"rippleEnabled")) {
        // 启动时关状态:抑制表是注销前残留,新进程角标为真实值,直接清表
        // 防日后开开关误压同数值角标(不还原,底层值本就真实)。
        if (!mt2SuppressionLock) mt2SuppressionLock = [[NSLock alloc] init];
        [mt2SuppressionLock lock];
        if (MT2SuppressionTable().count) {
            [MT2SuppressionTable() removeAllObjects];
            MT2PersistSuppression();
        }
        [mt2SuppressionLock unlock];
    }
    if (badgeCls) {
        MT2Install(badgeCls, NSSelectorFromString(@"prepareForReuse"),
                   (IMP)MT2BadgePrepare, &mt2OrigBadgePrepare);
        MT2Install(badgeCls, NSSelectorFromString(@"configureForIcon:infoProvider:"),
                   (IMP)MT2BadgeConfigure, &mt2OrigBadgeConfigure);
        MT2Install(badgeCls, NSSelectorFromString(
            @"configureAnimatedForIcon:infoProvider:animator:"),
            (IMP)MT2BadgeConfigureAnimated, &mt2OrigBadgeConfigureAnimated);
    }
    if (appCls) {
        MT2Install(appCls, NSSelectorFromString(@"setBadgeValue:"),
                   (IMP)MT2SetBadgeValue, &mt2OrigSetBadgeValue);
        Class owner = appCls;
        SEL remoteSel = NSSelectorFromString(@"remoteBadgeValueDidChange");
        while (owner && !MT2OwnsMethod(owner, remoteSel))
            owner = class_getSuperclass(owner);
        if (!owner) owner = objc_getClass("SBHSimpleApplication");
        if (owner) MT2Install(owner, remoteSel,
                              (IMP)MT2RemoteBadge, &mt2OrigRemoteBadge);
    }
    if (iconCls)
        MT2Install(iconCls, NSSelectorFromString(@"setBadge:"),
                   (IMP)MT2IconSetBadge, &mt2OrigIconSetBadge);
    Class managerCls = objc_getClass("SBHIconManager");
    if (managerCls)
        MT2Install(managerCls, NSSelectorFromString(@"rootFolderControllerViewWillAppear:"),
                   (IMP)MT2RootWillAppear, &mt2OrigRootWillAppear);
    Class scrollCls = objc_getClass("SBIconScrollView");
    if (scrollCls) {
        // 不再要求本类自有方法:继承方法 class_addMethod 在子类
        // 加覆盖、orig 为父类 IMP,同样安全;旧 OwnsMethod 门控
        // 在不自有 layoutSubviews 时挂载只剩浅扫描,手势永不挂。
        BOOL okInit = MT2Install(scrollCls, @selector(initWithFrame:),
                       (IMP)MT2ScrollInit, &mt2OrigScrollInit);
        BOOL okLayout = MT2Install(scrollCls, @selector(layoutSubviews),
                       (IMP)MT2ScrollLayout, &mt2OrigScrollLayout);
        mt2RippleInstalled = YES;
    } else {
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ MT2ScanAllWindows(); });
}

#pragma mark - 相机镜头锁定(仅 com.apple.camera)
static BOOL mt2LensLocked = YES; // 原版默认锁定,会话内临时解锁
static BOOL mt2LensNearFocus;
static NSTimeInterval mt2LensNearSince;
static __weak id mt2LensViewfinder;
static __weak id mt2LensEngine;
static __weak UIView *mt2LensZoomControl;
static UIImageView *mt2LensLockIcon;
static UILabel *mt2LensToast;
static char mt2KeySavedFallback, mt2KeySavedSwitching, mt2KeySavedRecSwitching;
static char mt2KeySwipeVeto;
static BOOL MT2LensEnabled(void) { return MT2On(@"lensLockEnabled"); }
static NSString *MT2LensText(NSString *zh, NSString *en) {
    NSString *lang = [NSLocale preferredLanguages].firstObject ?: @"";
    return [lang hasPrefix:@"zh"] ? zh : en;
}
static NSArray *MT2FilterUltraWide(NSArray *devices) {
    NSMutableArray *out = [NSMutableArray array];
    for (id device in devices ?: @[]) {
        NSString *type = MT2Call(device, NSSelectorFromString(@"deviceType"));
        if (![type isEqualToString:@"AVCaptureDeviceTypeBuiltInUltraWideCamera"])
            [out addObject:device];
    }
    return out;
}
static IMP mt2OrigSetFallback, mt2OrigSetFallbackPrivate, mt2OrigSetSwitching;
static IMP mt2OrigSetRecSwitching, mt2OrigStartRecording;
static void MT2SetFallback(id self, SEL _cmd, NSArray *devices) {
    objc_setAssociatedObject(self, &mt2KeySavedFallback, devices,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSArray *actual = !MT2LensEnabled() ? devices
        : (mt2LensLocked ? @[] : MT2FilterUltraWide(devices));
    if (mt2OrigSetFallback)
        ((void (*)(id, SEL, NSArray *))mt2OrigSetFallback)(self, _cmd, actual);
}
// 私有版返回 int 状态码(iOS 17 头文件实锤),误写 id 会让 ARC
// retain 小整数崩溃(与 FreePIP stash 同型)。
static int MT2SetFallbackPrivate(id self, SEL _cmd, NSArray *devices) {
    objc_setAssociatedObject(self, &mt2KeySavedFallback, devices,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSArray *actual = !MT2LensEnabled() ? devices
        : (mt2LensLocked ? @[] : MT2FilterUltraWide(devices));
    return mt2OrigSetFallbackPrivate
        ? ((int (*)(id, SEL, NSArray *))mt2OrigSetFallbackPrivate)(self, _cmd, actual)
        : 0;
}
static void MT2SetSwitching(id self, SEL _cmd, NSInteger behavior, NSUInteger conditions) {
    objc_setAssociatedObject(self, &mt2KeySavedSwitching,
                             @[@(behavior), @(conditions)],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (MT2LensEnabled() && behavior != 0 && mt2LensLocked) {
        behavior = 2; conditions = 0;
    }
    if (mt2OrigSetSwitching)
        ((void (*)(id, SEL, NSInteger, NSUInteger))mt2OrigSetSwitching)
            (self, _cmd, behavior, conditions);
}
static void MT2SetRecSwitching(id self, SEL _cmd, NSInteger behavior, NSUInteger conditions) {
    objc_setAssociatedObject(self, &mt2KeySavedRecSwitching,
                             @[@(behavior), @(conditions)],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (MT2LensEnabled() && behavior != 0 && mt2LensLocked) {
        behavior = 2; conditions = 0;
    }
    if (mt2OrigSetRecSwitching)
        ((void (*)(id, SEL, NSInteger, NSUInteger))mt2OrigSetRecSwitching)
            (self, _cmd, behavior, conditions);
}
static void MT2StartRecording(id self, SEL _cmd, NSURL *url, id delegate) {
    @try {
        SEL getSel = NSSelectorFromString(
            @"primaryConstituentDeviceSwitchingBehaviorForRecording");
        SEL setSel = NSSelectorFromString(
            @"setPrimaryConstituentDeviceSwitchingBehaviorForRecording:restrictedSwitchingBehaviorConditions:");
        if (MT2LensEnabled() && [self respondsToSelector:getSel] &&
            [self respondsToSelector:setSel]) {
            NSInteger behavior = ((NSInteger (*)(id, SEL))objc_msgSend)(self, getSel);
            if (behavior != 0) {
                if (mt2LensLocked) {
                    ((void (*)(id, SEL, NSInteger, NSUInteger))objc_msgSend)
                        (self, setSel, 2, 0);
                } else {
                    NSArray *saved = objc_getAssociatedObject(self, &mt2KeySavedRecSwitching);
                    if (saved.count == 2)
                        ((void (*)(id, SEL, NSInteger, NSUInteger))objc_msgSend)
                            (self, setSel, [saved[0] longValue],
                             [saved[1] unsignedLongValue]);
                }
            }
        }
    } @catch (__unused NSException *e) {}
    if (mt2OrigStartRecording)
        ((void (*)(id, SEL, NSURL *, id))mt2OrigStartRecording)(self, _cmd, url, delegate);
}
static id MT2LensEngine(void) {
    if (mt2LensEngine) return mt2LensEngine;
    id controller = MT2Call(mt2LensViewfinder,
                            NSSelectorFromString(@"_captureController"));
    id engine = MT2Call(controller, NSSelectorFromString(@"_captureEngine"));
    if (engine) mt2LensEngine = engine;
    return engine;
}
static void MT2ApplyLensState(void) {
    // 关开关也走恢复路径:把保存的 fallback/切换模式写回,不留锁定态
    id engine = MT2LensEngine();
    SEL queueSel = NSSelectorFromString(@"_captureSessionQueue");
    if (!engine || ![engine respondsToSelector:queueSel]) return;
    dispatch_queue_t queue = ((dispatch_queue_t (*)(id, SEL))objc_msgSend)
        (engine, queueSel);
    if (!queue) return;
    dispatch_async(queue, ^{
        @try {
            id device = MT2Call(engine, NSSelectorFromString(@"currentCameraDevice"));
            SEL switchSel = NSSelectorFromString(
                @"setPrimaryConstituentDeviceSwitchingBehavior:restrictedSwitchingBehaviorConditions:");
            SEL behaviorSel = NSSelectorFromString(
                @"primaryConstituentDeviceSwitchingBehavior");
            if (!device || ![device respondsToSelector:switchSel] ||
                ![device respondsToSelector:behaviorSel]) return;
            if (((NSInteger (*)(id, SEL))objc_msgSend)(device, behaviorSel) == 0) return;
            NSArray *supported = MT2Call(device, NSSelectorFromString(
                @"supportedFallbackPrimaryConstituentDevices"));
            if (![supported isKindOfClass:[NSArray class]] || !supported.count) return;
            SEL lockSel = NSSelectorFromString(@"lockForConfiguration:");
            SEL unlockSel = NSSelectorFromString(@"unlockForConfiguration");
            NSError *error = nil;
            BOOL lockedConfig = [device respondsToSelector:lockSel] &&
                ((BOOL (*)(id, SEL, NSError **))objc_msgSend)(device, lockSel, &error);
            if (!lockedConfig) return;
            @try {
                NSArray *fallback = objc_getAssociatedObject(device, &mt2KeySavedFallback)
                    ?: supported;
                SEL fallbackSel = NSSelectorFromString(
                    @"setFallbackPrimaryConstituentDevices:");
                if ([device respondsToSelector:fallbackSel])
                    ((void (*)(id, SEL, NSArray *))objc_msgSend)
                        (device, fallbackSel, fallback);
                NSArray *saved = objc_getAssociatedObject(device, &mt2KeySavedSwitching);
                ((void (*)(id, SEL, NSInteger, NSUInteger))objc_msgSend)
                    (device, switchSel,
                     saved.count == 2 ? [saved[0] longValue] : 1,
                     saved.count == 2 ? [saved[1] unsignedLongValue] : 0);
                SEL zoomSel = NSSelectorFromString(@"videoZoomFactor");
                SEL setZoomSel = NSSelectorFromString(@"setVideoZoomFactor:");
                if (MT2LensEnabled() && mt2LensLocked &&
                    !MT2CallBool(device, NSSelectorFromString(@"isRampingVideoZoom")) &&
                    [device respondsToSelector:zoomSel] &&
                    [device respondsToSelector:setZoomSel]) {
                    CGFloat zoom = ((CGFloat (*)(id, SEL))objc_msgSend)(device, zoomSel);
                    CGFloat lo = ((CGFloat (*)(id, SEL))objc_msgSend)
                        (device, NSSelectorFromString(@"minAvailableVideoZoomFactor"));
                    CGFloat hi = ((CGFloat (*)(id, SEL))objc_msgSend)
                        (device, NSSelectorFromString(@"maxAvailableVideoZoomFactor"));
                    CGFloat nudged = zoom + 0.0002 <= hi
                        ? zoom + 0.0002 : MAX(lo, zoom - 0.0002);
                    if (fabs(nudged - zoom) > 0.00001) {
                        ((void (*)(id, SEL, CGFloat))objc_msgSend)
                            (device, setZoomSel, nudged);
                        ((void (*)(id, SEL, CGFloat))objc_msgSend)
                            (device, setZoomSel, zoom);
                    }
                }
            } @finally {
                if ([device respondsToSelector:unlockSel])
                    ((void (*)(id, SEL))objc_msgSend)(device, unlockSel);
            }
        } @catch (__unused NSException *e) {}
    });
}
static void MT2UpdateLensIcon(BOOL animated);
static void MT2ShowLensToast(void) {
    UIView *zoom = mt2LensZoomControl;
    if (!zoom.window) return;
    if (!mt2LensToast) {
        mt2LensToast = [[UILabel alloc] init];
        mt2LensToast.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
        mt2LensToast.textColor = [UIColor whiteColor];
        mt2LensToast.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        mt2LensToast.textAlignment = NSTextAlignmentCenter;
        mt2LensToast.layer.cornerRadius = 12;
        mt2LensToast.clipsToBounds = YES;
        mt2LensToast.userInteractionEnabled = NO;
    }
    mt2LensToast.text = mt2LensLocked
        ? MT2LensText(@"镜头已锁定", @"Lens Locked")
        : MT2LensText(@"自动切换镜头", @"Auto Lens Switching");
    [mt2LensToast sizeToFit];
    CGRect frame = mt2LensToast.frame;
    frame.size.width += 24; frame.size.height += 12;
    CGRect zoomFrame = [zoom convertRect:zoom.bounds toView:zoom.window];
    frame.origin = CGPointMake(CGRectGetMidX(zoomFrame) - frame.size.width / 2,
                               CGRectGetMinY(zoomFrame) - frame.size.height - 36);
    mt2LensToast.frame = frame;
    [zoom.window addSubview:mt2LensToast];
    mt2LensToast.alpha = 0;
    [UIView animateWithDuration:0.2 animations:^{ mt2LensToast.alpha = 1; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.3 animations:^{ mt2LensToast.alpha = 0; }
                         completion:^(__unused BOOL done) {
                             [mt2LensToast removeFromSuperview];
                         }];
    });
}
static void MT2SetLensLocked(BOOL locked, BOOL userInitiated) {
    BOOL old = mt2LensLocked;
    mt2LensLocked = locked;
    MT2ApplyLensState();
    MT2UpdateLensIcon(YES);
    if (userInitiated && old != locked) MT2ShowLensToast();
}
static void MT2UpdateLensIcon(BOOL animated) {
    UIView *zoom = mt2LensZoomControl;
    if (!zoom) return;
    if (!MT2LensEnabled() || !zoom.window || zoom.hidden || zoom.alpha <= 0) {
        if (mt2LensLockIcon) mt2LensLockIcon.alpha = 0;
        return;
    }
    if (!mt2LensLockIcon) {
        mt2LensLockIcon = [[UIImageView alloc] init];
        mt2LensLockIcon.tintColor = [UIColor whiteColor];
        mt2LensLockIcon.contentMode = UIViewContentModeScaleAspectFit;
        mt2LensLockIcon.userInteractionEnabled = NO;
    }
    UIImage *image = [UIImage systemImageNamed:
                      mt2LensLocked ? @"lock.fill" : @"lock.open.fill"];
    if (mt2LensLockIcon.image != image) mt2LensLockIcon.image = image;
    CGRect zoomFrame = [zoom convertRect:zoom.bounds toView:zoom.window];
    mt2LensLockIcon.frame = CGRectMake(CGRectGetMidX(zoomFrame) - 7,
                                       CGRectGetMinY(zoomFrame) - 23, 14, 14);
    if (mt2LensLockIcon.superview != zoom.window)
        [zoom.window addSubview:mt2LensLockIcon];
    if (animated) {
        [UIView animateWithDuration:0.2 animations:^{ mt2LensLockIcon.alpha = 1; }];
    } else {
        mt2LensLockIcon.alpha = 1;
    }
}
static BOOL MT2ShouldShowNearHint(void) {
    if (!MT2LensEnabled() || !mt2LensNearFocus) return NO;
    id preview = MT2Call(mt2LensViewfinder,
                         NSSelectorFromString(@"_previewViewController"));
    for (NSString *name in @[@"isFocusLockedByUser", @"isExposureLockedByUser",
                             @"isFocusLockedOnCinematicSubject",
                             @"isFocusAndExposureExternallyLocked"]) {
        if (MT2CallBool(preview, NSSelectorFromString(name))) return NO;
        if (MT2CallBool(mt2LensViewfinder, NSSelectorFromString(name))) return NO;
    }
    return YES;
}
static id MT2LensBadge(void) {
    id fullscreen = MT2Call(mt2LensViewfinder,
                            NSSelectorFromString(@"_fullscreenViewfinder"));
    id tray = MT2Call(fullscreen, NSSelectorFromString(@"badgeTray"));
    id badge = MT2Call(tray, NSSelectorFromString(@"focusLockBadge"));
    if (!badge) badge = MT2Call(mt2LensViewfinder,
                                NSSelectorFromString(@"_focusAndExposureLockBadge"));
    return badge;
}
static IMP mt2OrigShouldHideBadge, mt2OrigUpdateBadge, mt2OrigUpdateBadgeVisibility;
static IMP mt2OrigShouldShowMacro, mt2OrigForeground, mt2OrigGraphChange;
static IMP mt2OrigCaptureStart, mt2OrigCameraViewDidAppear;
static IMP mt2OrigCreateVertical, mt2OrigCreateCommon, mt2OrigBadgeUpdateText;
static IMP mt2OrigMacroSetHidden, mt2OrigMacroSetAlpha, mt2OrigMacroLayout;
static BOOL mt2BadgeBorrowed;
static BOOL MT2ShouldHideBadge(id self, SEL _cmd, id config) {
    mt2LensViewfinder = self;
    BOOL hide = mt2OrigShouldHideBadge
        ? ((BOOL (*)(id, SEL, id))mt2OrigShouldHideBadge)(self, _cmd, config) : NO;
    return (hide && MT2ShouldShowNearHint()) ? NO : hide;
}
static void MT2RefreshBadgeText(void) {
    id badge = MT2LensBadge();
    if (!badge) return;
    SEL updateSel = NSSelectorFromString(@"_updateText");
    if ([badge respondsToSelector:updateSel])
        ((void (*)(id, SEL))objc_msgSend)(badge, updateSel);
    if ([badge isKindOfClass:[UIView class]])
        [(UIView *)badge invalidateIntrinsicContentSize];
}
static void MT2UpdateBadge(id self, SEL _cmd, BOOL animated) {
    mt2LensViewfinder = self;
    if (MT2ShouldShowNearHint()) {
        mt2BadgeBorrowed = YES;
        SEL createSel = NSSelectorFromString(
            @"_createFocusAndExposureLockBadgeIfNecessary");
        if ([self respondsToSelector:createSel])
            ((void (*)(id, SEL))objc_msgSend)(self, createSel);
        MT2RefreshBadgeText();
        return;
    }
    mt2BadgeBorrowed = NO;
    if (mt2OrigUpdateBadge)
        ((void (*)(id, SEL, BOOL))mt2OrigUpdateBadge)(self, _cmd, animated);
    MT2RefreshBadgeText();
}
static void MT2UpdateBadgeVisibility(id self, SEL _cmd, BOOL animated) {
    mt2LensViewfinder = self;
    if (MT2ShouldShowNearHint()) {
        mt2BadgeBorrowed = YES;
        MT2RefreshBadgeText();
        return;
    }
    mt2BadgeBorrowed = NO;
    if (mt2OrigUpdateBadgeVisibility)
        ((void (*)(id, SEL, BOOL))mt2OrigUpdateBadgeVisibility)(self, _cmd, animated);
}
static BOOL MT2ShouldShowMacro(id self, SEL _cmd, id config) {
    if (MT2LensEnabled()) return NO;
    return mt2OrigShouldShowMacro
        ? ((BOOL (*)(id, SEL, id))mt2OrigShouldShowMacro)(self, _cmd, config) : NO;
}
static void MT2CameraForeground(id self, SEL _cmd, id note) {
    mt2LensViewfinder = self;
    if (mt2OrigForeground)
        ((void (*)(id, SEL, id))mt2OrigForeground)(self, _cmd, note);
    if (MT2LensEnabled()) MT2SetLensLocked(YES, NO);
}
static void MT2GraphChange(id self, SEL _cmd, id controller, id graph,
                           id desired, NSInteger requestID) {
    mt2LensViewfinder = self;
    if (mt2OrigGraphChange)
        ((void (*)(id, SEL, id, id, id, NSInteger))mt2OrigGraphChange)
            (self, _cmd, controller, graph, desired, requestID);
    MT2ApplyLensState();
}
static void MT2CaptureStart(id self, SEL _cmd, id controller) {
    mt2LensViewfinder = self;
    if (mt2OrigCaptureStart)
        ((void (*)(id, SEL, id))mt2OrigCaptureStart)(self, _cmd, controller);
    MT2ApplyLensState();
}
static NSTimer *mt2LensTimer;
static void MT2LensTick(void) {
    if (!MT2LensEnabled()) {
        mt2LensNearFocus = NO;
        [mt2LensTimer invalidate]; mt2LensTimer = nil; // 关开关停 timer
        return;
    }
    id engine = MT2LensEngine();
    id device = MT2Call(engine, NSSelectorFromString(@"currentCameraDevice"));
    BOOL raw = NO;
    SEL lensSel = NSSelectorFromString(@"lensPosition");
    if (device && [device respondsToSelector:lensSel] &&
        !MT2CallBool(device, NSSelectorFromString(@"isAdjustingFocus"))) {
        float position = ((float (*)(id, SEL))objc_msgSend)(device, lensSel);
        raw = position <= 0.03f;
    }
    NSTimeInterval now = CACurrentMediaTime();
    if (raw) {
        if (!mt2LensNearSince) mt2LensNearSince = now;
        BOOL near = now - mt2LensNearSince >= 0.5;
        if (near != mt2LensNearFocus) {
            mt2LensNearFocus = near;
            SEL updateSel = NSSelectorFromString(
                @"_updateFocusAndExposureLockBadgeAnimated:");
            if ([mt2LensViewfinder respondsToSelector:updateSel])
                ((void (*)(id, SEL, BOOL))objc_msgSend)
                    (mt2LensViewfinder, updateSel, YES);
        }
    } else {
        mt2LensNearSince = 0;
        if (mt2LensNearFocus) {
            mt2LensNearFocus = NO;
            SEL updateSel = NSSelectorFromString(
                @"_updateFocusAndExposureLockBadgeAnimated:");
            if ([mt2LensViewfinder respondsToSelector:updateSel])
                ((void (*)(id, SEL, BOOL))objc_msgSend)
                    (mt2LensViewfinder, updateSel, YES);
        }
    }
}
@interface SBXLensTimerTarget : NSObject
- (void)tick:(NSTimer *)timer;
@end
@implementation SBXLensTimerTarget
- (void)tick:(NSTimer *)timer { MT2LensTick(); }
@end
static SBXLensTimerTarget *mt2LensTimerTarget;
static void MT2CameraViewDidAppear(id self, SEL _cmd, BOOL animated) {
    mt2LensViewfinder = self;
    if (mt2OrigCameraViewDidAppear)
        ((void (*)(id, SEL, BOOL))mt2OrigCameraViewDidAppear)(self, _cmd, animated);
    if (!mt2LensTimer && MT2LensEnabled()) {
        if (!mt2LensTimerTarget) mt2LensTimerTarget = [[SBXLensTimerTarget alloc] init];
        mt2LensTimer = [NSTimer timerWithTimeInterval:0.3 target:mt2LensTimerTarget
                                             selector:@selector(tick:)
                                             userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:mt2LensTimer forMode:NSRunLoopCommonModes];
    }
    MT2UpdateLensIcon(YES);
}
static BOOL mt2BadgeTextGuard;
static void MT2BadgeUpdateText(id self, SEL _cmd) {
    if (mt2BadgeBorrowed && MT2ShouldShowNearHint() && !mt2BadgeTextGuard) {
        mt2BadgeTextGuard = YES;
        NSString *text = MT2LensText(@"过近，可能失焦", @"May be out of focus");
        for (NSString *name in @[@"setText:", @"setTitle:"]) {
            SEL sel = NSSelectorFromString(name);
            if ([self respondsToSelector:sel]) {
                ((void (*)(id, SEL, NSString *))objc_msgSend)(self, sel, text);
                mt2BadgeTextGuard = NO;
                return;
            }
        }
        // 找内部 UILabel
        if ([self isKindOfClass:[UIView class]]) {
            NSMutableArray *stack = [NSMutableArray arrayWithObject:self];
            while (stack.count) {
                UIView *view = stack.lastObject;
                [stack removeLastObject];
                if ([view isKindOfClass:[UILabel class]]) {
                    [(UILabel *)view setText:text];
                    break;
                }
                [stack addObjectsFromArray:view.subviews];
            }
        }
        mt2BadgeTextGuard = NO;
        return;
    }
    if (mt2OrigBadgeUpdateText)
        ((void (*)(id, SEL))mt2OrigBadgeUpdateText)(self, _cmd);
}
static void MT2MacroSetHidden(id self, SEL _cmd, BOOL hidden) {
    if (mt2OrigMacroSetHidden)
        ((void (*)(id, SEL, BOOL))mt2OrigMacroSetHidden)
            (self, _cmd, MT2LensEnabled() ? YES : hidden);
}
static void MT2MacroSetAlpha(id self, SEL _cmd, CGFloat alpha) {
    if (mt2OrigMacroSetAlpha)
        ((void (*)(id, SEL, CGFloat))mt2OrigMacroSetAlpha)
            (self, _cmd, MT2LensEnabled() ? 0 : alpha);
}
static void MT2MacroLayout(id self, SEL _cmd) {
    if (mt2OrigMacroLayout) ((void (*)(id, SEL))mt2OrigMacroLayout)(self, _cmd);
    if (MT2LensEnabled() && [self isKindOfClass:[UIView class]]) {
        UIView *view = self;
        if (!view.hidden && mt2OrigMacroSetHidden)
            ((void (*)(id, SEL, BOOL))mt2OrigMacroSetHidden)(self, @selector(setHidden:), YES);
        view.userInteractionEnabled = NO;
    }
}
@interface SBXSwipeVeto : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) id original;
@end
@implementation SBXSwipeVeto
- (id)forwardingTargetForSelector:(SEL)selector { return self.original; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
       shouldReceiveTouch:(UITouch *)touch {
    if ([self.original respondsToSelector:
            @selector(gestureRecognizer:shouldReceiveTouch:)] &&
        ![self.original gestureRecognizer:recognizer shouldReceiveTouch:touch])
        return NO;
    if (!MT2LensEnabled() || !mt2LensZoomControl.window) return YES;
    BOOL isUpSwipe = [recognizer isKindOfClass:[UISwipeGestureRecognizer class]] &&
        (((UISwipeGestureRecognizer *)recognizer).direction &
         UISwipeGestureRecognizerDirectionUp);
    BOOL isPan = [recognizer isKindOfClass:[UIPanGestureRecognizer class]];
    if (!isUpSwipe && !isPan) return YES;
    CGRect frame = [mt2LensZoomControl convertRect:mt2LensZoomControl.bounds
                                            toView:mt2LensZoomControl.window];
    CGPoint point = [touch locationInView:mt2LensZoomControl.window];
    return !CGRectContainsPoint(CGRectInset(frame, -8, -8), point);
}
@end
static void MT2InstallSwipeVeto(id viewfinder) {
    for (NSString *name in @[@"_swipeUpGestureRecognizer",
                             @"_swipeDownGestureRecognizer",
                             @"_cameraRollSwipeUpGestureRecognizer"]) {
        id recognizer = MT2Call(viewfinder, NSSelectorFromString(name));
        if (![recognizer isKindOfClass:[UIGestureRecognizer class]]) continue;
        UIGestureRecognizer *gesture = recognizer;
        if ([gesture.delegate isKindOfClass:[SBXSwipeVeto class]]) continue;
        SBXSwipeVeto *veto = [[SBXSwipeVeto alloc] init];
        veto.original = gesture.delegate;
        objc_setAssociatedObject(gesture, &mt2KeySwipeVeto, veto,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        gesture.delegate = veto;
    }
}
static void MT2CreateVertical(id self, SEL _cmd) {
    mt2LensViewfinder = self;
    if (mt2OrigCreateVertical)
        ((void (*)(id, SEL))mt2OrigCreateVertical)(self, _cmd);
    MT2InstallSwipeVeto(self);
}
static void MT2CreateCommon(id self, SEL _cmd) {
    mt2LensViewfinder = self;
    if (mt2OrigCreateCommon)
        ((void (*)(id, SEL))mt2OrigCreateCommon)(self, _cmd);
    MT2InstallSwipeVeto(self);
}
#pragma mark - 镜头锁定 zoom 推按
static IMP mt2OrigZoomBegin, mt2OrigZoomContinue, mt2OrigZoomEnd, mt2OrigZoomCancel;
static IMP mt2OrigDial1, mt2OrigDial2, mt2OrigDial3, mt2OrigDial4;
static IMP mt2OrigZoomLayout, mt2OrigZoomOrientation, mt2OrigFullscreenZoomVisible;
static NSInteger mt2PushState; // 0 idle 1 candidate 2 push 3 cancelled
static CGPoint mt2PushStart;
static BOOL mt2PushCrossed, mt2PushLockedAtBegin;
static CGAffineTransform mt2PushOriginalTransform;
static BOOL MT2ZoomBegin(id self, SEL _cmd, UITouch *touch, UIEvent *event) {
    mt2LensZoomControl = self;
    MT2InstallSwipeVeto(mt2LensViewfinder);
    BOOL result = mt2OrigZoomBegin
        ? ((BOOL (*)(id, SEL, UITouch *, UIEvent *))mt2OrigZoomBegin)
            (self, _cmd, touch, event) : NO;
    mt2PushState = 0; mt2PushCrossed = NO;
    if (result && MT2LensEnabled() && [self isKindOfClass:[UIView class]]) {
        UIView *view = self;
        mt2PushStart = [touch locationInView:view.superview ?: view];
        mt2PushLockedAtBegin = mt2LensLocked;
        mt2PushOriginalTransform = view.transform;
        mt2PushState = 1;
    }
    return result;
}
static BOOL MT2ZoomContinue(id self, SEL _cmd, UITouch *touch, UIEvent *event) {
    if (mt2PushState == 1 || mt2PushState == 2) {
        UIView *view = self;
        CGPoint point = [touch locationInView:view.superview ?: view];
        CGFloat dx = point.x - mt2PushStart.x;
        CGFloat dy = point.y - mt2PushStart.y;
        if (mt2PushState == 1) {
            if (fabs(dx) >= 8 && fabs(dx) > fabs(dy)) {
                mt2PushState = 3;
            } else if (fabs(dy) >= 6) {
                mt2PushState = 2;
            }
        }
        if (mt2PushState == 2) {
            CGFloat offset = MAX(-16, MIN(16, dy));
            view.transform = CGAffineTransformTranslate(
                mt2PushOriginalTransform, 0, offset);
            BOOL crossed = fabs(dy) >= 28;
            if (crossed && !mt2PushCrossed) {
                UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc]
                    initWithStyle:UIImpactFeedbackStyleLight];
                [generator impactOccurred];
            }
            mt2PushCrossed = crossed;
            MT2UpdateLensIcon(NO);
            return YES; // push 中不走普通 zoom
        }
    }
    return mt2OrigZoomContinue
        ? ((BOOL (*)(id, SEL, UITouch *, UIEvent *))mt2OrigZoomContinue)
            (self, _cmd, touch, event) : NO;
}
static void MT2ZoomFinish(id self, BOOL cancelled) {
    UIView *view = self;
    BOOL shouldToggle = mt2PushState == 2 && mt2PushCrossed && !cancelled &&
                        MT2LensEnabled();
    mt2PushState = 0; mt2PushCrossed = NO;
    [UIView animateWithDuration:0.35 delay:0
        usingSpringWithDamping:0.7 initialSpringVelocity:0 options:0
        animations:^{ view.transform = mt2PushOriginalTransform; }
        completion:nil];
    if (shouldToggle) MT2SetLensLocked(!mt2PushLockedAtBegin, YES);
    else MT2UpdateLensIcon(YES);
}
static void MT2ZoomEnd(id self, SEL _cmd, UITouch *touch, UIEvent *event) {
    if (mt2PushState == 2) {
        MT2ZoomFinish(self, NO);
        if (mt2OrigZoomCancel)
            ((void (*)(id, SEL, UIEvent *))mt2OrigZoomCancel)(self, @selector(cancelTrackingWithEvent:), event);
        return;
    }
    mt2PushState = 0;
    if (mt2OrigZoomEnd)
        ((void (*)(id, SEL, UITouch *, UIEvent *))mt2OrigZoomEnd)
            (self, _cmd, touch, event);
}
static void MT2ZoomCancel(id self, SEL _cmd, UIEvent *event) {
    if (mt2PushState == 2) MT2ZoomFinish(self, YES);
    mt2PushState = 0;
    if (mt2OrigZoomCancel)
        ((void (*)(id, SEL, UIEvent *))mt2OrigZoomCancel)(self, _cmd, event);
}
static BOOL MT2DialRejected(BOOL show) {
    return show && mt2PushState == 2;
}
static void MT2Dial1(id self, SEL _cmd, BOOL show, NSTimeInterval duration) {
    mt2LensZoomControl = self;
    if (MT2DialRejected(show)) return;
    if (mt2OrigDial1)
        ((void (*)(id, SEL, BOOL, NSTimeInterval))mt2OrigDial1)
            (self, _cmd, show, duration);
    MT2UpdateLensIcon(YES);
}
static void MT2Dial2(id self, SEL _cmd, BOOL show, NSTimeInterval duration,
                     NSTimeInterval delay) {
    mt2LensZoomControl = self;
    if (MT2DialRejected(show)) return;
    if (mt2OrigDial2)
        ((void (*)(id, SEL, BOOL, NSTimeInterval, NSTimeInterval))mt2OrigDial2)
            (self, _cmd, show, duration, delay);
    MT2UpdateLensIcon(YES);
}
static void MT2Dial3(id self, SEL _cmd, BOOL show) {
    mt2LensZoomControl = self;
    if (MT2DialRejected(show)) return;
    if (mt2OrigDial3)
        ((void (*)(id, SEL, BOOL))mt2OrigDial3)(self, _cmd, show);
    MT2UpdateLensIcon(YES);
}
static void MT2Dial4(id self, SEL _cmd, BOOL show, NSTimeInterval duration) {
    mt2LensZoomControl = self;
    if (MT2DialRejected(show)) return;
    if (mt2OrigDial4)
        ((void (*)(id, SEL, BOOL, NSTimeInterval))mt2OrigDial4)
            (self, _cmd, show, duration);
    MT2UpdateLensIcon(YES);
}
static void MT2ZoomLayout(id self, SEL _cmd) {
    mt2LensZoomControl = self;
    if (mt2OrigZoomLayout) ((void (*)(id, SEL))mt2OrigZoomLayout)(self, _cmd);
    MT2UpdateLensIcon(NO);
}
static void MT2ZoomOrientation(id self, SEL _cmd, NSInteger orientation, BOOL animated) {
    mt2LensZoomControl = self;
    if (mt2OrigZoomOrientation)
        ((void (*)(id, SEL, NSInteger, BOOL))mt2OrigZoomOrientation)
            (self, _cmd, orientation, animated);
    MT2UpdateLensIcon(animated);
}
static void MT2FullscreenZoomVisible(id self, SEL _cmd, BOOL visible, BOOL animated) {
    if (mt2OrigFullscreenZoomVisible)
        ((void (*)(id, SEL, BOOL, BOOL))mt2OrigFullscreenZoomVisible)
            (self, _cmd, visible, animated);
    MT2UpdateLensIcon(animated);
}
static BOOL mt2LensInstalled;
static void MT2InstallLens(void) {
    if (mt2LensInstalled) {
        MT2ApplyLensState(); // prefschanged 关开关走恢复路径
        return;
    }
    dlopen("/System/Library/PrivateFrameworks/CameraUI.framework/CameraUI", RTLD_LAZY);
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    Class viewfinder = objc_getClass("CAMViewfinderViewController");
    if (!viewfinder) return;
    // 核心类齐全才置位,缺失时靠重试/回前台补装,不静默放弃
    if (!objc_getClass("AVCaptureFigVideoDevice") ||
        !objc_getClass("AVCaptureMovieFileOutput") ||
        !objc_getClass("CAMFocusLockBadge") ||
        !objc_getClass("CAMAutoMacroButton") ||
        !objc_getClass("CAMZoomControl") ||
        !objc_getClass("CAMFullscreenViewfinder")) return;
    mt2LensInstalled = YES;
    Class device = objc_getClass("AVCaptureFigVideoDevice");
    if (device) {
        MT2Install(device, NSSelectorFromString(@"setFallbackPrimaryConstituentDevices:"),
                   (IMP)MT2SetFallback, &mt2OrigSetFallback);
        MT2Install(device, NSSelectorFromString(@"_setFallbackPrimaryConstituentDevices:"),
                   (IMP)MT2SetFallbackPrivate, &mt2OrigSetFallbackPrivate);
        MT2Install(device, NSSelectorFromString(
            @"setPrimaryConstituentDeviceSwitchingBehavior:restrictedSwitchingBehaviorConditions:"),
            (IMP)MT2SetSwitching, &mt2OrigSetSwitching);
    }
    Class movie = objc_getClass("AVCaptureMovieFileOutput");
    if (movie) {
        MT2Install(movie, NSSelectorFromString(
            @"setPrimaryConstituentDeviceSwitchingBehaviorForRecording:restrictedSwitchingBehaviorConditions:"),
            (IMP)MT2SetRecSwitching, &mt2OrigSetRecSwitching);
        MT2Install(movie, NSSelectorFromString(
            @"startRecordingToOutputFileURL:recordingDelegate:"),
            (IMP)MT2StartRecording, &mt2OrigStartRecording);
    }
    MT2Install(viewfinder, NSSelectorFromString(
        @"_shouldHideFocusAndExposureLockBadgeForGraphConfiguration:"),
        (IMP)MT2ShouldHideBadge, &mt2OrigShouldHideBadge);
    MT2Install(viewfinder, NSSelectorFromString(
        @"_updateFocusAndExposureLockBadgeAnimated:"),
        (IMP)MT2UpdateBadge, &mt2OrigUpdateBadge);
    MT2Install(viewfinder, NSSelectorFromString(@"_updateBadgeVisibilityAnimated:"),
        (IMP)MT2UpdateBadgeVisibility, &mt2OrigUpdateBadgeVisibility);
    MT2Install(viewfinder, NSSelectorFromString(
        @"_shouldShowAutoMacroButtonForGraphConfiguration:"),
        (IMP)MT2ShouldShowMacro, &mt2OrigShouldShowMacro);
    MT2Install(viewfinder, NSSelectorFromString(
        @"_handleApplicationWillEnterForeground:"),
        (IMP)MT2CameraForeground, &mt2OrigForeground);
    MT2Install(viewfinder, NSSelectorFromString(
        @"captureController:didChangeToGraphConfiguration:forDesiredConfiguration:requestID:"),
        (IMP)MT2GraphChange, &mt2OrigGraphChange);
    MT2Install(viewfinder, NSSelectorFromString(@"captureControllerDidStartRunning:"),
        (IMP)MT2CaptureStart, &mt2OrigCaptureStart);
    MT2Install(viewfinder, @selector(viewDidAppear:),
        (IMP)MT2CameraViewDidAppear, &mt2OrigCameraViewDidAppear);
    MT2Install(viewfinder, NSSelectorFromString(
        @"_createVerticalSwipeGestureRecognizersIfNecessary"),
        (IMP)MT2CreateVertical, &mt2OrigCreateVertical);
    MT2Install(viewfinder, NSSelectorFromString(
        @"_createCommonGestureRecognizersIfNecessary"),
        (IMP)MT2CreateCommon, &mt2OrigCreateCommon);
    Class badge = objc_getClass("CAMFocusLockBadge");
    if (badge) MT2Install(badge, NSSelectorFromString(@"_updateText"),
                          (IMP)MT2BadgeUpdateText, &mt2OrigBadgeUpdateText);
    Class macro = objc_getClass("CAMAutoMacroButton");
    if (macro) {
        MT2Install(macro, @selector(setHidden:),
                   (IMP)MT2MacroSetHidden, &mt2OrigMacroSetHidden);
        MT2Install(macro, @selector(setAlpha:),
                   (IMP)MT2MacroSetAlpha, &mt2OrigMacroSetAlpha);
        MT2Install(macro, @selector(layoutSubviews),
                   (IMP)MT2MacroLayout, &mt2OrigMacroLayout);
    }
    Class zoom = objc_getClass("CAMZoomControl");
    if (zoom) {
        MT2Install(zoom, @selector(beginTrackingWithTouch:withEvent:),
                   (IMP)MT2ZoomBegin, &mt2OrigZoomBegin);
        MT2Install(zoom, @selector(continueTrackingWithTouch:withEvent:),
                   (IMP)MT2ZoomContinue, &mt2OrigZoomContinue);
        MT2Install(zoom, @selector(endTrackingWithTouch:withEvent:),
                   (IMP)MT2ZoomEnd, &mt2OrigZoomEnd);
        MT2Install(zoom, @selector(cancelTrackingWithEvent:),
                   (IMP)MT2ZoomCancel, &mt2OrigZoomCancel);
        MT2Install(zoom, NSSelectorFromString(
            @"_setShouldShowZoomDial:animationDuration:"),
            (IMP)MT2Dial1, &mt2OrigDial1);
        MT2Install(zoom, NSSelectorFromString(
            @"_setShouldShowZoomDial:animationDuration:afterDelay:"),
            (IMP)MT2Dial2, &mt2OrigDial2);
        MT2Install(zoom, NSSelectorFromString(@"_setShouldShowZoomDial:"),
                   (IMP)MT2Dial3, &mt2OrigDial3);
        MT2Install(zoom, NSSelectorFromString(
            @"setShouldShowZoomDial:animationDuration:"),
            (IMP)MT2Dial4, &mt2OrigDial4);
        MT2Install(zoom, @selector(layoutSubviews),
                   (IMP)MT2ZoomLayout, &mt2OrigZoomLayout);
        MT2Install(zoom, NSSelectorFromString(@"setOrientation:animated:"),
                   (IMP)MT2ZoomOrientation, &mt2OrigZoomOrientation);
    }
    Class fullscreen = objc_getClass("CAMFullscreenViewfinder");
    if (fullscreen)
        MT2Install(fullscreen, NSSelectorFromString(@"setZoomControlVisible:animated:"),
                   (IMP)MT2FullscreenZoomVisible, &mt2OrigFullscreenZoomVisible);
    static BOOL mt2LensObserversInstalled;
    if (mt2LensObserversInstalled) return;
    mt2LensObserversInstalled = YES;
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationWillEnterForegroundNotification object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    if (MT2LensEnabled()) MT2SetLensLocked(YES, NO);
                }];
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    if (MT2LensEnabled()) MT2SetLensLocked(YES, NO);
                }];
}

#pragma mark - 闹钟搜索(仅 com.apple.mobiletimer)
@interface SBXAlarmProxy : NSObject
@property (nonatomic, strong) id target;
@property (nonatomic, strong) id alarm;
@end
@implementation SBXAlarmProxy
- (id)alarmAtRow:(NSUInteger)row { return self.alarm; }
- (id)forwardingTargetForSelector:(SEL)selector { return self.target; }
@end
static char mt2KeySearchController, mt2KeyOriginalIndexPaths, mt2KeyFilterStamp;
static UISearchController *MT2SearchController(id vc) {
    return objc_getAssociatedObject(vc, &mt2KeySearchController);
}
static BOOL MT2IsSearching(id vc) {
    UISearchController *search = MT2SearchController(vc);
    return MT2On(@"alarmSearchEnabled") && search.isActive &&
           search.searchBar.text.length > 0;
}
static NSArray<NSIndexPath *> *MT2OriginalIndexPaths(id vc) {
    return objc_getAssociatedObject(vc, &mt2KeyOriginalIndexPaths) ?: @[];
}
static NSInteger MT2CollectionAlarmSection(id vc) {
    id sections = MT2Call(vc, NSSelectorFromString(@"sections"));
    if ([sections isKindOfClass:[NSArray class]]) {
        for (NSInteger i = (NSInteger)[sections count] - 1; i >= 0; i--) {
            id value = sections[i];
            if ([value respondsToSelector:@selector(integerValue)] &&
                [value integerValue] != 0)
                return i;
        }
    }
    return 0;
}
static NSArray<NSIndexPath *> *MT2RebuildFilter(id vc, NSInteger alarmSection) {
    UISearchController *search = MT2SearchController(vc);
    NSString *text = search.searchBar.text;
    // 过滤缓存:行数查询每 cell 都调,同文本+同闹钟数直接回缓存,
    // 不再全量重扫(列表卡顿/空白一因)
    id ds0 = MT2Call(vc, NSSelectorFromString(@"dataSource"));
    SEL countSel0 = NSSelectorFromString(@"numberOfAlarms");
    NSUInteger alarmCount = (ds0 && [ds0 respondsToSelector:countSel0])
        ? ((NSUInteger (*)(id, SEL))objc_msgSend)(ds0, countSel0) : 0;
    NSString *stamp = [NSString stringWithFormat:@"%@|%lu|%ld",
                       text ?: @"", (unsigned long)alarmCount,
                       (long)alarmSection];
    if ([objc_getAssociatedObject(vc, &mt2KeyFilterStamp) isEqual:stamp])
        return MT2OriginalIndexPaths(vc);
    objc_setAssociatedObject(vc, &mt2KeyFilterStamp, stamp,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray<NSIndexPath *> *result = [NSMutableArray array];
    id dataSource = MT2Call(vc, NSSelectorFromString(@"dataSource"));
    SEL countSel = NSSelectorFromString(@"numberOfAlarms");
    SEL alarmSel = NSSelectorFromString(@"alarmAtRow:");
    if (text.length && dataSource &&
        [dataSource respondsToSelector:countSel] &&
        [dataSource respondsToSelector:alarmSel]) {
        NSUInteger count = ((NSUInteger (*)(id, SEL))objc_msgSend)(dataSource, countSel);
        for (NSUInteger row = 0; row < count; row++) {
            id alarm = ((id (*)(id, SEL, NSUInteger))objc_msgSend)
                (dataSource, alarmSel, row);
            NSString *title = MT2Call(alarm, @selector(title));
            if (![title isKindOfClass:[NSString class]] || !title.length)
                title = MT2Call(alarm, NSSelectorFromString(@"displayTitle"));
            if ([title isKindOfClass:[NSString class]] &&
                [title rangeOfString:text options:
                    NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location
                    != NSNotFound)
                [result addObject:[NSIndexPath indexPathForRow:row
                                                     inSection:alarmSection]];
        }
    }
    objc_setAssociatedObject(vc, &mt2KeyOriginalIndexPaths, result,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}
static NSIndexPath *MT2MapIndexPath(id vc, NSIndexPath *indexPath,
                                    NSInteger alarmSection) {
    if (!MT2IsSearching(vc) || indexPath.section != alarmSection) return indexPath;
    NSArray<NSIndexPath *> *originals = MT2OriginalIndexPaths(vc);
    return indexPath.row < (NSInteger)originals.count
        ? originals[indexPath.row] : indexPath;
}
static void MT2InstallSearch(id vc) {
    if (!MT2On(@"alarmSearchEnabled") || MT2SearchController(vc)) return;
    if (![vc isKindOfClass:[UIViewController class]]) return;
    UISearchController *search = [[UISearchController alloc]
        initWithSearchResultsController:nil];
    search.searchResultsUpdater = vc;
    search.obscuresBackgroundDuringPresentation = NO;
    UIViewController *controller = vc;
    controller.navigationItem.searchController = search;
    controller.navigationItem.hidesSearchBarWhenScrolling = NO;
    controller.definesPresentationContext = YES;
    objc_setAssociatedObject(vc, &mt2KeySearchController, search,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void MT2UpdateSearchResults(id self, SEL _cmd, UISearchController *search) {
    BOOL isCollection = [NSStringFromClass([self class])
        isEqualToString:@"MTAAlarmCollectionViewController"];
    NSInteger section = isCollection ? MT2CollectionAlarmSection(self) : 1;
    MT2RebuildFilter(self, section);
    id view = MT2Call(self, isCollection ? NSSelectorFromString(@"collectionView")
                                         : NSSelectorFromString(@"tableView"));
    if ([view respondsToSelector:@selector(reloadData)])
        ((void (*)(id, SEL))objc_msgSend)(view, @selector(reloadData));
    // 过滤后内容变短:钳制 contentOffset,防停在空白页
    if ([view isKindOfClass:[UIScrollView class]]) {
        UIScrollView *scroll = view;
        [scroll layoutIfNeeded];
        CGFloat maxY = MAX(-scroll.adjustedContentInset.top,
            scroll.contentSize.height - scroll.bounds.size.height +
            scroll.adjustedContentInset.bottom);
        if (scroll.contentOffset.y > maxY)
            [scroll setContentOffset:CGPointMake(scroll.contentOffset.x,
                -scroll.adjustedContentInset.top) animated:NO];
    }
}
static id MT2WithProxy(id vc, NSIndexPath *displayIndexPath,
                       NSInteger alarmSection, id (^block)(void)) {
    NSIndexPath *original = MT2MapIndexPath(vc, displayIndexPath, alarmSection);
    id dataSource = MT2Call(vc, NSSelectorFromString(@"dataSource"));
    if (!MT2IsSearching(vc) || [original isEqual:displayIndexPath] || !dataSource)
        return block();
    SEL alarmSel = NSSelectorFromString(@"alarmAtRow:");
    id alarm = [dataSource respondsToSelector:alarmSel]
        ? ((id (*)(id, SEL, NSUInteger))objc_msgSend)
            (dataSource, alarmSel, (NSUInteger)original.row) : nil;
    SBXAlarmProxy *proxy = [[SBXAlarmProxy alloc] init];
    proxy.target = dataSource;
    proxy.alarm = alarm;
    SEL setSel = NSSelectorFromString(@"setDataSource:");
    if ([vc respondsToSelector:setSel])
        ((void (*)(id, SEL, id))objc_msgSend)(vc, setSel, proxy);
    id result = block();
    if ([vc respondsToSelector:setSel])
        ((void (*)(id, SEL, id))objc_msgSend)(vc, setSel, dataSource);
    return result;
}
static IMP mt2OrigTableViewDidLoad, mt2OrigTableRows, mt2OrigTableCell;
static IMP mt2OrigTableSelect, mt2OrigTableCommit, mt2OrigTableSetEnabled;
static IMP mt2OrigTableHeaderHeight, mt2OrigTableFooterHeight;
static IMP mt2OrigTableHeaderView, mt2OrigTableFooterView;
static void MT2TableViewDidLoad(id self, SEL _cmd) {
    if (mt2OrigTableViewDidLoad)
        ((void (*)(id, SEL))mt2OrigTableViewDidLoad)(self, _cmd);
    MT2InstallSearch(self);
}
static NSInteger MT2TableRows(id self, SEL _cmd, UITableView *table, NSInteger section) {
    if (!MT2IsSearching(self))
        return ((NSInteger (*)(id, SEL, UITableView *, NSInteger))mt2OrigTableRows)
            (self, _cmd, table, section);
    return section == 1 ? (NSInteger)MT2RebuildFilter(self, 1).count : 0;
}
static id MT2TableCell(id self, SEL _cmd, UITableView *table, NSIndexPath *indexPath) {
    return ((id (*)(id, SEL, UITableView *, NSIndexPath *))mt2OrigTableCell)
        (self, _cmd, table, MT2MapIndexPath(self, indexPath, 1));
}
static void MT2TableSelect(id self, SEL _cmd, UITableView *table, NSIndexPath *indexPath) {
    ((void (*)(id, SEL, UITableView *, NSIndexPath *))mt2OrigTableSelect)
        (self, _cmd, table, MT2MapIndexPath(self, indexPath, 1));
}
static void MT2TableCommit(id self, SEL _cmd, UITableView *table,
                           UITableViewCellEditingStyle style, NSIndexPath *indexPath) {
    ((void (*)(id, SEL, UITableView *, UITableViewCellEditingStyle, NSIndexPath *))
        mt2OrigTableCommit)(self, _cmd, table, style,
                            MT2MapIndexPath(self, indexPath, 1));
}
static void MT2TableSetEnabled(id self, SEL _cmd, BOOL enabled, id cell) {
    if (!MT2IsSearching(self)) {
        ((void (*)(id, SEL, BOOL, id))mt2OrigTableSetEnabled)
            (self, _cmd, enabled, cell);
        return;
    }
    id table = MT2Call(self, NSSelectorFromString(@"tableView"));
    NSIndexPath *display = [table respondsToSelector:@selector(indexPathForCell:)]
        ? [table indexPathForCell:cell] : nil;
    MT2WithProxy(self, display, 1, ^id {
        ((void (*)(id, SEL, BOOL, id))mt2OrigTableSetEnabled)
            (self, _cmd, enabled, cell);
        return nil;
    });
}
static CGFloat MT2TableHeaderHeight(id self, SEL _cmd, UITableView *table, NSInteger section) {
    if (MT2IsSearching(self) && section != 1) return DBL_MIN;
    return ((CGFloat (*)(id, SEL, UITableView *, NSInteger))mt2OrigTableHeaderHeight)
        (self, _cmd, table, section);
}
static CGFloat MT2TableFooterHeight(id self, SEL _cmd, UITableView *table, NSInteger section) {
    if (MT2IsSearching(self) && section != 1) return DBL_MIN;
    return ((CGFloat (*)(id, SEL, UITableView *, NSInteger))mt2OrigTableFooterHeight)
        (self, _cmd, table, section);
}
static id MT2TableHeaderView(id self, SEL _cmd, UITableView *table, NSInteger section) {
    if (MT2IsSearching(self) && section != 1) return nil;
    return ((id (*)(id, SEL, UITableView *, NSInteger))mt2OrigTableHeaderView)
        (self, _cmd, table, section);
}
static id MT2TableFooterView(id self, SEL _cmd, UITableView *table, NSInteger section) {
    if (MT2IsSearching(self) && section != 1) return nil;
    return ((id (*)(id, SEL, UITableView *, NSInteger))mt2OrigTableFooterView)
        (self, _cmd, table, section);
}
static IMP mt2OrigCollectionViewDidLoad, mt2OrigCollectionItems, mt2OrigCollectionCell;
static IMP mt2OrigCollectionSelect, mt2OrigCollectionRemove, mt2OrigCollectionSetEnabled;
static IMP mt2OrigCollectionHeaderSize, mt2OrigCollectionDismiss;
static void MT2CollectionViewDidLoad(id self, SEL _cmd) {
    if (mt2OrigCollectionViewDidLoad)
        ((void (*)(id, SEL))mt2OrigCollectionViewDidLoad)(self, _cmd);
    MT2InstallSearch(self);
}
static NSInteger MT2CollectionItems(id self, SEL _cmd, UICollectionView *collection,
                                    NSInteger section) {
    if (!MT2IsSearching(self))
        return ((NSInteger (*)(id, SEL, UICollectionView *, NSInteger))
            mt2OrigCollectionItems)(self, _cmd, collection, section);
    NSInteger alarmSection = MT2CollectionAlarmSection(self);
    return section == alarmSection
        ? (NSInteger)MT2RebuildFilter(self, alarmSection).count : 0;
}
static id MT2CollectionCell(id self, SEL _cmd, UICollectionView *collection,
                            NSIndexPath *indexPath) {
    return MT2WithProxy(self, indexPath, MT2CollectionAlarmSection(self), ^id {
        return ((id (*)(id, SEL, UICollectionView *, NSIndexPath *))
            mt2OrigCollectionCell)(self, _cmd, collection, indexPath);
    });
}
static void MT2CollectionSelect(id self, SEL _cmd, UICollectionView *collection,
                                NSIndexPath *indexPath) {
    MT2WithProxy(self, indexPath, MT2CollectionAlarmSection(self), ^id {
        ((void (*)(id, SEL, UICollectionView *, NSIndexPath *))
            mt2OrigCollectionSelect)(self, _cmd, collection, indexPath);
        return nil;
    });
}
static void MT2CollectionRemove(id self, SEL _cmd, NSIndexPath *indexPath) {
    NSIndexPath *mapped = MT2IsSearching(self)
        ? MT2MapIndexPath(self, indexPath, MT2CollectionAlarmSection(self))
        : indexPath;
    ((void (*)(id, SEL, NSIndexPath *))mt2OrigCollectionRemove)
        (self, _cmd, mapped);
}
static void MT2CollectionSetEnabled(id self, SEL _cmd, BOOL enabled, id cell) {
    if (!MT2IsSearching(self)) {
        ((void (*)(id, SEL, BOOL, id))mt2OrigCollectionSetEnabled)
            (self, _cmd, enabled, cell);
        return;
    }
    id collection = MT2Call(self, NSSelectorFromString(@"collectionView"));
    NSIndexPath *display = [collection respondsToSelector:@selector(indexPathForCell:)]
        ? [collection indexPathForCell:cell] : nil;
    MT2WithProxy(self, display, MT2CollectionAlarmSection(self), ^id {
        ((void (*)(id, SEL, BOOL, id))mt2OrigCollectionSetEnabled)
            (self, _cmd, enabled, cell);
        return nil;
    });
}
static CGSize MT2CollectionHeaderSize(id self, SEL _cmd, UICollectionView *collection,
                                      UICollectionViewLayout *layout, NSInteger section) {
    if (MT2IsSearching(self) && section != MT2CollectionAlarmSection(self))
        return CGSizeZero;
    return ((CGSize (*)(id, SEL, UICollectionView *, UICollectionViewLayout *, NSInteger))
        mt2OrigCollectionHeaderSize)(self, _cmd, collection, layout, section);
}
static void MT2CollectionDismiss(id self, SEL _cmd, BOOL animated, id completion) {
    id edit = MT2Call(self, NSSelectorFromString(@"addEditAlarmController"));
    id target = MT2Call(edit, @selector(navigationController)) ?: edit;
    if (target && MT2Call(target, @selector(presentingViewController)) &&
        [target respondsToSelector:@selector(dismissViewControllerAnimated:completion:)]) {
        ((void (*)(id, SEL, BOOL, id))objc_msgSend)
            (target, @selector(dismissViewControllerAnimated:completion:),
             animated, completion);
        return;
    }
    if (mt2OrigCollectionDismiss)
        ((void (*)(id, SEL, BOOL, id))mt2OrigCollectionDismiss)
            (self, _cmd, animated, completion);
}
static IMP mt2OrigTableDeleteRows, mt2OrigTableScroll;
static BOOL MT2IsAlarmTable(id table) {
    id delegate = [table respondsToSelector:@selector(delegate)]
        ? [table delegate] : nil;
    Class cls = objc_getClass("MTAAlarmTableViewController");
    return cls && [delegate isKindOfClass:cls] && MT2IsSearching(delegate);
}
static void MT2TableDeleteRows(id self, SEL _cmd, NSArray<NSIndexPath *> *indexPaths,
                               UITableViewRowAnimation animation) {
    if (!MT2IsAlarmTable(self)) {
        ((void (*)(id, SEL, NSArray *, UITableViewRowAnimation))mt2OrigTableDeleteRows)
            (self, _cmd, indexPaths, animation);
        return;
    }
    id delegate = [self delegate];
    NSMutableArray<NSIndexPath *> *mapped = [NSMutableArray array];
    for (NSIndexPath *indexPath in indexPaths) {
        if (indexPath.section != 1) { [mapped addObject:indexPath]; continue; }
        NSUInteger row = [MT2OriginalIndexPaths(delegate) indexOfObject:indexPath];
        if (row != NSNotFound)
            [mapped addObject:[NSIndexPath indexPathForRow:row inSection:1]];
    }
    if (mapped.count)
        ((void (*)(id, SEL, NSArray *, UITableViewRowAnimation))mt2OrigTableDeleteRows)
            (self, _cmd, mapped, animation);
}
static void MT2TableScroll(id self, SEL _cmd, NSIndexPath *indexPath,
                           UITableViewScrollPosition position, BOOL animated) {
    if (!MT2IsAlarmTable(self)) {
        ((void (*)(id, SEL, NSIndexPath *, UITableViewScrollPosition, BOOL))
            mt2OrigTableScroll)(self, _cmd, indexPath, position, animated);
        return;
    }
    id delegate = [self delegate];
    NSUInteger row = [MT2RebuildFilter(delegate, 1) indexOfObject:indexPath];
    if (row != NSNotFound) {
        ((void (*)(id, SEL, NSIndexPath *, UITableViewScrollPosition, BOOL))
            mt2OrigTableScroll)(self, _cmd,
                [NSIndexPath indexPathForRow:row inSection:1], position, animated);
    } else if (!(indexPath.section == 1 &&
                 indexPath.row >= [self numberOfRowsInSection:1])) {
        ((void (*)(id, SEL, NSIndexPath *, UITableViewScrollPosition, BOOL))
            mt2OrigTableScroll)(self, _cmd, indexPath, position, animated);
    }
}
static BOOL mt2AlarmInstalled;
static void MT2InstallAlarm(void) {
    if (mt2AlarmInstalled) return;
    Class tableCls = objc_getClass("MTAAlarmTableViewController");
    Class collectionCls = objc_getClass("MTAAlarmCollectionViewController");
    if (!tableCls && !collectionCls) return;
    mt2AlarmInstalled = YES;
    SEL updaterSel = NSSelectorFromString(@"updateSearchResultsForSearchController:");
    if (tableCls) {
        class_addMethod(tableCls, updaterSel, (IMP)MT2UpdateSearchResults, "v@:@");
        MT2Install(tableCls, @selector(viewDidLoad),
                   (IMP)MT2TableViewDidLoad, &mt2OrigTableViewDidLoad);
        MT2Install(tableCls, @selector(tableView:numberOfRowsInSection:),
                   (IMP)MT2TableRows, &mt2OrigTableRows);
        MT2Install(tableCls, @selector(tableView:cellForRowAtIndexPath:),
                   (IMP)MT2TableCell, &mt2OrigTableCell);
        MT2Install(tableCls, @selector(tableView:didSelectRowAtIndexPath:),
                   (IMP)MT2TableSelect, &mt2OrigTableSelect);
        MT2Install(tableCls, @selector(tableView:commitEditingStyle:forRowAtIndexPath:),
                   (IMP)MT2TableCommit, &mt2OrigTableCommit);
        MT2Install(tableCls, NSSelectorFromString(@"setAlarmEnabled:forCell:"),
                   (IMP)MT2TableSetEnabled, &mt2OrigTableSetEnabled);
        MT2Install(tableCls, @selector(tableView:heightForHeaderInSection:),
                   (IMP)MT2TableHeaderHeight, &mt2OrigTableHeaderHeight);
        MT2Install(tableCls, @selector(tableView:heightForFooterInSection:),
                   (IMP)MT2TableFooterHeight, &mt2OrigTableFooterHeight);
        MT2Install(tableCls, @selector(tableView:viewForHeaderInSection:),
                   (IMP)MT2TableHeaderView, &mt2OrigTableHeaderView);
        MT2Install(tableCls, @selector(tableView:viewForFooterInSection:),
                   (IMP)MT2TableFooterView, &mt2OrigTableFooterView);
    }
    if (collectionCls) {
        class_addMethod(collectionCls, updaterSel, (IMP)MT2UpdateSearchResults, "v@:@");
        MT2Install(collectionCls, @selector(viewDidLoad),
                   (IMP)MT2CollectionViewDidLoad, &mt2OrigCollectionViewDidLoad);
        MT2Install(collectionCls, @selector(collectionView:numberOfItemsInSection:),
                   (IMP)MT2CollectionItems, &mt2OrigCollectionItems);
        MT2Install(collectionCls, @selector(collectionView:cellForItemAtIndexPath:),
                   (IMP)MT2CollectionCell, &mt2OrigCollectionCell);
        MT2Install(collectionCls, @selector(collectionView:didSelectItemAtIndexPath:),
                   (IMP)MT2CollectionSelect, &mt2OrigCollectionSelect);
        MT2Install(collectionCls, NSSelectorFromString(@"removeAlarmAtIndexPath:"),
                   (IMP)MT2CollectionRemove, &mt2OrigCollectionRemove);
        MT2Install(collectionCls, NSSelectorFromString(@"setAlarmEnabled:forCell:"),
                   (IMP)MT2CollectionSetEnabled, &mt2OrigCollectionSetEnabled);
        MT2Install(collectionCls, @selector(
            collectionView:layout:referenceSizeForHeaderInSection:),
            (IMP)MT2CollectionHeaderSize, &mt2OrigCollectionHeaderSize);
        MT2Install(collectionCls, @selector(dismissViewControllerAnimated:completion:),
                   (IMP)MT2CollectionDismiss, &mt2OrigCollectionDismiss);
    }
    MT2Install([UITableView class],
               @selector(deleteRowsAtIndexPaths:withRowAnimation:),
               (IMP)MT2TableDeleteRows, &mt2OrigTableDeleteRows);
    MT2Install([UITableView class],
               @selector(scrollToRowAtIndexPath:atScrollPosition:animated:),
               (IMP)MT2TableScroll, &mt2OrigTableScroll);
}

#pragma mark - 分流
static void MT2InstallAll(void) {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if ([bundleID isEqualToString:@"com.apple.springboard"]) MT2InstallRipple();
    else if ([bundleID isEqualToString:@"com.apple.camera"]) MT2InstallLens();
    else if ([bundleID isEqualToString:@"com.apple.mobiletimer"]) MT2InstallAlarm();
}
__attribute__((constructor)) static void MT2Init(void) {
    @autoreleasepool {
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
        if (![bundleID isEqualToString:@"com.apple.springboard"] &&
            ![bundleID isEqualToString:@"com.apple.camera"] &&
            ![bundleID isEqualToString:@"com.apple.mobiletimer"])
            return;
        MT2ReloadGates();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, MT2PrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        MT2InstallAll();
        if ([bundleID isEqualToString:@"com.apple.camera"]) {
            [[NSNotificationCenter defaultCenter]
                addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(__unused NSNotification *note) { MT2InstallAll(); }];
        }
        for (NSNumber *delay in @[@0.5, @2.0, @5.0, @10.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MT2InstallAll(); });
        }
    }
}
