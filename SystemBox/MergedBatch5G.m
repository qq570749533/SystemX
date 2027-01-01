// Batch5G 并入实现:BoardSwipe / PassByCC(passby) / AppLock /
// TikTokNoCreatButton。接口:#import "MergedMore.h",导出
// void MMInstallBatch5G(void),幂等、无 ctor —— 须由宿主在
// ctor/prefschanged/延迟重试时调用(同 Batch1-5 模式);私有类一律
// objc_getClass 动态查找,禁止直接引用私有类符号;非 UIKit 框架不
// 硬链(LocalAuthentication/SpringBoardServices 用 dlopen)。
// 签名按真实类型声明(标量禁止写 id)。关时一律走原 IMP / 移除手势。
//
// 开关全部默认关(MMOnDefaultOff,缺键=关):
//   boardSwipeEnabled
//     子项(同默认关,设置页开启主开关时应种子写 true,同原版
//     缺键 boolValue=NO 的行为):boardSwipeHapticEnabled /
//     boardSwipeKeyboardSwitchEnabled / boardSwipePredictionBarEnabled
//   passByCCSEnabled
//   appLockEnabled(受保护列表键 appLockProtectedApps,字符串数组,
//     存 com.systembox 域;长按图标快捷项增删)
//   tiktokNoCreateButtonEnabled
//
// 宿主接入前提(本文件不改其它文件,见交付报告):
//  1. 构建文件列表加入 MergedBatch5G.m;MergedMore 的
//     MMCallOptionalInstalls / ctor 需调用 MMInstallBatch5G()。
//  2. SystemBox.plist Filter 需含 com.zhiliaoapp.musically,
//     否则 TikTok 段不加载(其余三段进程已在 Filter 内:
//     UIKit/Safari、SpringBoard)。
//  3. 设置页需提供上述开关;BoardSwipe 子项默认种子 true。
//
// 逆向结论摘要(只读,产物 /tmp/rev4):
//  - BoardSwipe 1.0.0(com.boardswipe,Filter UIKit+Safari):键盘
//    窗口/输入 VC 上加上下滑手势(1 指、不取消触摸),下滑收键盘、
//    上滑切输入法(第三方优先),可选触感;另 hook UIKeyboardImpl
//    预测栏相关 8 法 + UIPredictionViewController 1 法 +
//    UITextInputTraits 4 法实现 predictionBarEnabled。
//  - PassByCC 1.0.2:CC 模块把钥匙串值写 PassBy/NOPassBy;
//    passby.dylib(SpringBoard)仅 hook SBLockScreenManager
//    _clearAuthenticationLockAssertion,值为 PassBy 时不调用原
//    方法(认证断言不清除=临时绕过面容/密码)。类名 XOR 加密已
//    解密;反盗版库(llydecode 等)不带入,CC 模块由宿主开关替代。
//  - AppLock 1.1.1(SpringBoard):长按图标快捷项启用/禁用面容ID,
//    protectedApps 存 plist;SBMainWorkspace setCurrentTransaction:
//    拦截受保护 App 启动并 LA 认证,锁屏/退出清已解锁集。
//  - TikTokNoCreatButton 1.0.0(com.zhiliaoapp.musically):三类
//    AWETabBarPlusButton / AWETabBarGeneralPlusButton /
//    AWENormalModeTabBarGeneralPlusButton 的类方法 +button 返回 nil。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <string.h>
#import "MergedMore.h"

void MMInstallBatch5G(void);

#pragma mark - 开关 / 偏好键

static NSString *const kBoardSwipe = @"boardSwipeEnabled";
static NSString *const kBoardHaptic = @"boardSwipeHapticEnabled";
static NSString *const kBoardSwitch = @"boardSwipeKeyboardSwitchEnabled";
static NSString *const kBoardPrediction = @"boardSwipePredictionBarEnabled";
static NSString *const kPassBy = @"passByCCSEnabled";
static NSString *const kAppLock = @"appLockEnabled";
static NSString *const kAppLockApps = @"appLockProtectedApps";
static NSString *const kTikTok = @"tiktokNoCreateButtonEnabled";

#pragma mark - 通用工具

static id MM5GMsg(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static NSString *MM5GString(id obj, SEL sel) {
    id v = MM5GMsg(obj, sel);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
// com.systembox 域数组键读写(AppLock 受保护列表)。读:域优先,
// 文件兜底(jbroot 扫描同 MergedMore 写法);写:CFPreferences 域
// + 同步。失败一律返回空集/忽略,绝不因此锁死用户。
static NSArray<NSString *> *MM5GStringArrayPref(NSString *key) {
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    id v = CFBridgingRelease(CFPreferencesCopyAppValue(
        (__bridge CFStringRef)key, CFSTR("com.systembox")));
    if (![v isKindOfClass:[NSArray class]]) {
        NSString *rel = @"/var/mobile/Library/Preferences/com.systembox.plist";
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        Dl_info info;
        if (dladdr((void *)MMInstallBatch5G, &info) && info.dli_fname) {
            NSString *image = @(info.dli_fname);
            NSRange m = [image rangeOfString:@"/.jbroot-"];
            if (m.location != NSNotFound) {
                NSRange rest = NSMakeRange(m.location + 1,
                    image.length - m.location - 1);
                NSRange slash = [image rangeOfString:@"/" options:0 range:rest];
                if (slash.location != NSNotFound)
                    [paths addObject:[[image substringToIndex:slash.location]
                        stringByAppendingString:rel]];
            }
        }
        [paths addObject:[@"/var/jb" stringByAppendingString:rel]];
        [paths addObject:rel];
        for (NSString *path in paths) {
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
            if ([d isKindOfClass:[NSDictionary class]]) { v = d[key]; break; }
        }
    }
    if (![v isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (id item in (NSArray *)v)
        if ([item isKindOfClass:[NSString class]] && [(NSString *)item length])
            [out addObject:item];
    return out;
}
static void MM5GSetStringArrayPref(NSString *key, NSArray<NSString *> *value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
        (__bridge CFArrayRef)value, CFSTR("com.systembox"));
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
}

#pragma mark - 1. BoardSwipe(UIKit 进程)

// 手势目标单例类运行时创建,避免污染宿主类。
static Class mm5gBoardHandlerClass;
static id mm5gBoardHandler;
static void MM5GBoardHaptic(void) {
    if (!MMOn(kBoardHaptic)) return;
    UIImpactFeedbackGenerator *gen =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen prepare];
    [gen impactOccurred];
}
static void MM5GBoardSwipeDown(id self, SEL _cmd, UISwipeGestureRecognizer *gesture) {
    if (!MMOnDefaultOff(kBoardSwipe)) return;
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    MM5GBoardHaptic();
    Class implCls = objc_getClass("UIKeyboardImpl");
    id impl = MM5GMsg(implCls, @selector(activeInstance));
    if (impl && [impl respondsToSelector:@selector(dismissKeyboard)]) {
        ((void (*)(id, SEL))objc_msgSend)(impl, @selector(dismissKeyboard));
        return;
    }
    UIWindow *window = gesture.view.window ?: [UIApplication sharedApplication].keyWindow;
    [window endEditing:YES];
}
static void MM5GBoardSwipeUp(id self, SEL _cmd, UISwipeGestureRecognizer *gesture) {
    if (!MMOnDefaultOff(kBoardSwipe) || !MMOnDefaultOff(kBoardSwitch)) return;
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    MM5GBoardHaptic();
    // 原版:上滑切换键盘,已装第三方输入法优先。activeInputModes
    // 重排为第三方(com.apple.* 以外)在前、相对顺序不变,取当前
    // 的下一个循环;取不到控制器时退回 advanceToNextInputMode。
    Class ctrlCls = objc_getClass("UIInputModeController");
    id ctrl = MM5GMsg(ctrlCls, @selector(sharedInputModeController));
    NSArray *modes = MM5GMsg(ctrl, @selector(activeInputModes));
    id current = MM5GMsg(ctrl, @selector(currentInputMode));
    if (ctrl && [modes isKindOfClass:[NSArray class]] && modes.count > 1 &&
        [ctrl respondsToSelector:@selector(setCurrentInputMode:)]) {
        NSMutableArray *ordered = [NSMutableArray array];
        for (id mode in modes) {
            NSString *identifier = MM5GString(mode, @selector(identifier)) ?: @"";
            if (![identifier hasPrefix:@"com.apple."]) [ordered addObject:mode];
        }
        for (id mode in modes)
            if (![ordered containsObject:mode]) [ordered addObject:mode];
        NSUInteger idx = current ? [ordered indexOfObject:current] : NSNotFound;
        id next = (idx == NSNotFound) ? ordered.firstObject
                                      : ordered[(idx + 1) % ordered.count];
        if (next && next != current) {
            ((void (*)(id, SEL, id))objc_msgSend)(ctrl,
                @selector(setCurrentInputMode:), next);
            return;
        }
    }
    UIResponder *responder = gesture.view;
    while (responder && ![responder respondsToSelector:@selector(advanceToNextInputMode)])
        responder = responder.nextResponder;
    if (responder)
        ((void (*)(id, SEL))objc_msgSend)(responder, @selector(advanceToNextInputMode));
}
static id MM5GBoardHandler(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mm5gBoardHandlerClass = objc_allocateClassPair(
            [NSObject class], "MM5GBoardSwipeHandler", 0);
        if (mm5gBoardHandlerClass) {
            class_addMethod(mm5gBoardHandlerClass, @selector(handleSwipeDownGesture:),
                (IMP)MM5GBoardSwipeDown, "v24@0:8@16");
            class_addMethod(mm5gBoardHandlerClass, @selector(handleSwipeUpGesture:),
                (IMP)MM5GBoardSwipeUp, "v24@0:8@16");
            objc_registerClassPair(mm5gBoardHandlerClass);
            mm5gBoardHandler = [[mm5gBoardHandlerClass alloc] init];
        }
    });
    return mm5gBoardHandler;
}
// 给视图加/删本段手势(以 target 类识别,关时全移除恢复)。
static void MM5GBoardUpdateGestures(UIView *view, BOOL add) {
    if (!view) return;
    id handler = MM5GBoardHandler();
    if (!handler) return;
    for (UIGestureRecognizer *g in [view.gestureRecognizers copy])
        if ([g valueForKey:@"target"] == handler) [view removeGestureRecognizer:g];
    if (!add) return;
    for (NSNumber *dir in @[@(UISwipeGestureRecognizerDirectionDown),
                            @(UISwipeGestureRecognizerDirectionUp)]) {
        UISwipeGestureRecognizer *g = [[UISwipeGestureRecognizer alloc]
            initWithTarget:handler
                    action:(dir.unsignedIntegerValue == UISwipeGestureRecognizerDirectionDown)
                        ? @selector(handleSwipeDownGesture:)
                        : @selector(handleSwipeUpGesture:)];
        g.direction = dir.unsignedIntegerValue;
        g.numberOfTouchesRequired = 1;
        g.cancelsTouchesInView = NO;
        g.delaysTouchesBegan = NO;
        g.delaysTouchesEnded = NO;
        [view addGestureRecognizer:g];
    }
}
static void MM5GBoardScanWindows(BOOL add) {
    Class remoteCls = objc_getClass("UIRemoteKeyboardWindow");
    Class effectsCls = objc_getClass("UITextEffectsWindow");
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        BOOL keyboard = (remoteCls && [window isKindOfClass:remoteCls]) ||
                        (effectsCls && [window isKindOfClass:effectsCls]) ||
                        [NSStringFromClass(window.class) containsString:@"Keyboard"];
        if (!keyboard) continue;
        MM5GBoardUpdateGestures(window, add);
        for (UIView *sub in window.subviews) MM5GBoardUpdateGestures(sub, add);
    }
}

static IMP mm5gOrigViewDidAppear;
static void MM5GViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5gOrigViewDidAppear)
        ((void (*)(id, SEL, BOOL))mm5gOrigViewDidAppear)(self, _cmd, animated);
    BOOL on = MMOnDefaultOff(kBoardSwipe);
    MM5GBoardUpdateGestures(MM5GMsg(self, @selector(view)), on);
    if (on) MM5GBoardScanWindows(YES);
}

// 预测栏子项:开时强制显示预测/候选栏,关时原样。
static BOOL MM5GPredictionOn(void) {
    return MMOnDefaultOff(kBoardSwipe) && MMOnDefaultOff(kBoardPrediction);
}
#define MM5G_BOOL_HOOK(name)                                            \
    static IMP mm5gOrig##name;                                          \
    static BOOL MM5G##name(id self, SEL _cmd) {                         \
        if (MM5GPredictionOn()) return YES;                             \
        return mm5gOrig##name                                           \
            ? ((BOOL (*)(id, SEL))mm5gOrig##name)(self, _cmd) : NO;     \
    }
MM5G_BOOL_HOOK(CanUseCandidateBar)
MM5G_BOOL_HOOK(ShouldLoadPredictions)
MM5G_BOOL_HOOK(ShouldShowCandidateBar)
MM5G_BOOL_HOOK(ShowsCandidateBar)
MM5G_BOOL_HOOK(ShowsCandidateInline)
#undef MM5G_BOOL_HOOK
static IMP mm5gOrigCandidateSelection;
static NSInteger MM5GCandidateSelection(id self, SEL _cmd) {
    if (MM5GPredictionOn()) return 1;
    return mm5gOrigCandidateSelection
        ? ((NSInteger (*)(id, SEL))mm5gOrigCandidateSelection)(self, _cmd) : 0;
}
static IMP mm5gOrigPredictionVisible;
static BOOL MM5GPredictionVisible(id self, SEL _cmd, id delegate, id views) {
    if (MM5GPredictionOn()) return YES;
    return mm5gOrigPredictionVisible
        ? ((BOOL (*)(id, SEL, id, id))mm5gOrigPredictionVisible)(self, _cmd, delegate, views)
        : NO;
}
static IMP mm5gOrigAutocorrectionType, mm5gOrigSetAutocorrectionType;
static IMP mm5gOrigDisablePrediction, mm5gOrigSetDisablePrediction;
static NSInteger MM5GAutocorrectionType(id self, SEL _cmd) {
    if (MM5GPredictionOn()) return 1; // UITextAutocorrectionTypeYes
    return mm5gOrigAutocorrectionType
        ? ((NSInteger (*)(id, SEL))mm5gOrigAutocorrectionType)(self, _cmd) : 0;
}
static void MM5GSetAutocorrectionType(id self, SEL _cmd, NSInteger type) {
    if (mm5gOrigSetAutocorrectionType)
        ((void (*)(id, SEL, NSInteger))mm5gOrigSetAutocorrectionType)(
            self, _cmd, MM5GPredictionOn() ? 1 : type);
}
static BOOL MM5GDisablePrediction(id self, SEL _cmd) {
    if (MM5GPredictionOn()) return NO;
    return mm5gOrigDisablePrediction
        ? ((BOOL (*)(id, SEL))mm5gOrigDisablePrediction)(self, _cmd) : NO;
}
static void MM5GSetDisablePrediction(id self, SEL _cmd, BOOL disable) {
    if (mm5gOrigSetDisablePrediction)
        ((void (*)(id, SEL, BOOL))mm5gOrigSetDisablePrediction)(
            self, _cmd, MM5GPredictionOn() ? NO : disable);
}

static void MM5GInstallBoardSwipe(void) {
    // SpringBoard/Preferences 等无键盘输入的进程装了也无害,但
    // UIInputViewController 只在键盘进程/应用内出现;类不存在跳过。
    Class inputVC = objc_getClass("UIInputViewController");
    if (inputVC)
        MMSwizzle(inputVC, @selector(viewDidAppear:),
                  (IMP)MM5GViewDidAppear, &mm5gOrigViewDidAppear);
    Class impl = objc_getClass("UIKeyboardImpl");
    if (impl) {
        MMSwizzle(impl, @selector(canUseCandidateBarAsSupplementToInlineView),
                  (IMP)MM5GCanUseCandidateBar, &mm5gOrigCanUseCandidateBar);
        MMSwizzle(impl, @selector(_shouldLoadPredictionsBasedOnCurrentTraits),
                  (IMP)MM5GShouldLoadPredictions, &mm5gOrigShouldLoadPredictions);
        MMSwizzle(impl, @selector(shouldShowCandidateBar),
                  (IMP)MM5GShouldShowCandidateBar, &mm5gOrigShouldShowCandidateBar);
        MMSwizzle(impl, @selector(showsCandidateBar),
                  (IMP)MM5GShowsCandidateBar, &mm5gOrigShowsCandidateBar);
        MMSwizzle(impl, @selector(showsCandidateInline),
                  (IMP)MM5GShowsCandidateInline, &mm5gOrigShowsCandidateInline);
        MMSwizzle(impl, @selector(candidateSelectionPredictionForTraits),
                  (IMP)MM5GCandidateSelection, &mm5gOrigCandidateSelection);
    }
    Class predictionVC = objc_getClass("UIPredictionViewController");
    if (predictionVC)
        MMSwizzle(predictionVC, @selector(isVisibleForInputDelegate:inputViews:),
                  (IMP)MM5GPredictionVisible, &mm5gOrigPredictionVisible);
    Class traits = objc_getClass("UITextInputTraits");
    if (traits) {
        MMSwizzle(traits, @selector(autocorrectionType),
                  (IMP)MM5GAutocorrectionType, &mm5gOrigAutocorrectionType);
        MMSwizzle(traits, @selector(setAutocorrectionType:),
                  (IMP)MM5GSetAutocorrectionType, &mm5gOrigSetAutocorrectionType);
        MMSwizzle(traits, @selector(disablePrediction),
                  (IMP)MM5GDisablePrediction, &mm5gOrigDisablePrediction);
        MMSwizzle(traits, @selector(setDisablePrediction:),
                  (IMP)MM5GSetDisablePrediction, &mm5gOrigSetDisablePrediction);
    }
    // 已显示的键盘立即加/删手势(关时恢复)。
    dispatch_async(dispatch_get_main_queue(), ^{
        MM5GBoardScanWindows(MMOnDefaultOff(kBoardSwipe));
    });
}

#pragma mark - 2. PassByCC(SpringBoard)

// 原版:钥匙串值为 PassBy 时 _clearAuthenticationLockAssertion
// 不执行,认证断言保留,下次解锁免面容/密码。宿主开关替代 CC
// 模块与钥匙串通道:开=不清除,关=原样。注意本段不主动解锁:
// 开启前断言已被清除的,须先正常认证一次才生效。
static IMP mm5gOrigClearAuthAssertion;
static void MM5GClearAuthAssertion(id self, SEL _cmd) {
    if (MMOnDefaultOff(kPassBy)) return;
    if (mm5gOrigClearAuthAssertion)
        ((void (*)(id, SEL))mm5gOrigClearAuthAssertion)(self, _cmd);
}
static void MM5GInstallPassBy(void) {
    Class cls = objc_getClass("SBLockScreenManager");
    if (cls)
        MMSwizzle(cls, @selector(_clearAuthenticationLockAssertion),
                  (IMP)MM5GClearAuthAssertion, &mm5gOrigClearAuthAssertion);
    // 只在开->关转换时主动清除一次,ctor/重试/任意偏好变更不清
    static BOOL mm5gPassByWasOn = NO;
    BOOL passByOn = MMOnDefaultOff(kPassBy);
    BOOL passByTurnedOff = mm5gPassByWasOn && !passByOn;
    mm5gPassByWasOn = passByOn;
    if (passByTurnedOff && mm5gOrigClearAuthAssertion && cls) {
        SEL shared = NSSelectorFromString(@"sharedInstance");
        id mgr = [cls respondsToSelector:shared]
            ? ((id (*)(id, SEL))objc_msgSend)(cls, shared) : nil;
        if (mgr) ((void (*)(id, SEL))mm5gOrigClearAuthAssertion)(
            mgr, @selector(_clearAuthenticationLockAssertion));
    }
}

#pragma mark - 3. AppLock(SpringBoard,默认关/失败放行)

static NSMutableSet<NSString *> *mm5gAppLockUnlocked;
static NSString *mm5gAppLockPending; // 正在认证的 bundle id
static NSMutableSet<NSString *> *MM5GAppLockUnlocked(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mm5gAppLockUnlocked = [NSMutableSet set]; });
    return mm5gAppLockUnlocked;
}
// 永不保护:SpringBoard 与设置(用户须能进设置关开关),防锁死。
static BOOL MM5GAppLockExempt(NSString *bundleID) {
    return !bundleID.length ||
           [bundleID isEqualToString:@"com.apple.springboard"] ||
           [bundleID isEqualToString:@"com.apple.Preferences"];
}
static BOOL MM5GAppLockIsProtected(NSString *bundleID) {
    if (MM5GAppLockExempt(bundleID)) return NO;
    return [MM5GStringArrayPref(kAppLockApps) containsObject:bundleID];
}
// LA 认证:先生物识别(policy 1),不可用再设备密码(policy 2),
// 都不可用/框架缺失 -> completion(YES) 失败放行,绝不锁死;
// 用户取消/认证失败 -> completion(NO) 保持拦截(同原版)。
static void MM5GAppLockAuthenticate(NSString *reason,
                                    void (^completion)(BOOL success)) {
    dlopen("/System/Library/Frameworks/LocalAuthentication.framework/LocalAuthentication",
           RTLD_LAZY);
    Class ctxCls = objc_getClass("LAContext");
    id ctx = ctxCls ? [[ctxCls alloc] init] : nil;
    SEL canSel = @selector(canEvaluatePolicy:error:);
    SEL evalSel = @selector(evaluatePolicy:localizedReason:reply:);
    if (!ctx || ![ctx respondsToSelector:canSel] ||
        ![ctx respondsToSelector:evalSel]) {
        completion(YES);
        return;
    }
    NSInteger policy = 1; // LAPolicyDeviceOwnerAuthenticationWithBiometrics
    BOOL can = ((BOOL (*)(id, SEL, NSInteger, NSError **))objc_msgSend)(
        ctx, canSel, policy, NULL);
    if (!can) {
        policy = 2; // LAPolicyDeviceOwnerAuthentication(含密码)
        can = ((BOOL (*)(id, SEL, NSInteger, NSError **))objc_msgSend)(
            ctx, canSel, policy, NULL);
    }
    if (!can) { completion(YES); return; }
    __block BOOL replied = NO;
    __block id retainedCtx = ctx; // 强持有到回调,防 ARC 提前释放取消认证
    void (^reply)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
        retainedCtx = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (replied) return;
            replied = YES;
            // 生物识别锁定/未录入/不可用等系统性失败放行;
            // 仅用户取消(-2)/认证失败(-1)保持拦截。
            // 仅框架不可用类(-6/-7/-8)放行防锁死;取消/失败/锁定保持拦截
            BOOL failOpen = !success && error &&
                (error.code == -6 || error.code == -7);
            completion(success || failOpen);
        });
    };
    ((void (*)(id, SEL, NSInteger, NSString *, id))objc_msgSend)(
        ctx, evalSel, policy, reason ?: @"", reply);
    // 兜底超时:30 秒无回复放行并清 pending,防卡死在拦截态。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        if (replied) return;
        replied = YES;
        retainedCtx = nil;
        completion(NO); // 超时保持拦截,不记已解锁
    });
}
static void MM5GAppLockSuspendFrontmost(void) {
    void *handle = dlopen(
        "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
        RTLD_LAZY);
    if (!handle) return;
    void (*suspend)(void) = (void (*)(void))dlsym(handle, "SBSSuspendFrontmostApplication");
    if (suspend) suspend();
}

// 长按图标快捷项:追加 启用/禁用面容ID(同原版文案/图标/type)。
static IMP mm5gOrigShortcutItems;
static NSArray *MM5GShortcutItems(id self, SEL _cmd) {
    NSArray *items = mm5gOrigShortcutItems
        ? ((NSArray *(*)(id, SEL))mm5gOrigShortcutItems)(self, _cmd) : nil;
    if (!MMOnDefaultOff(kAppLock)) return items;
    NSString *bundleID = MM5GString(self, @selector(applicationBundleIdentifierForShortcuts))
        ?: MM5GString(self, @selector(applicationBundleIdentifier));
    if (MM5GAppLockExempt(bundleID)) return items;
    Class itemCls = objc_getClass("SBSApplicationShortcutItem");
    if (!itemCls) return items;
    BOOL protectedApp = MM5GAppLockIsProtected(bundleID);
    id item = [[itemCls alloc] init];
    if (!item) return items;
    @try {
        if ([item respondsToSelector:@selector(setLocalizedTitle:)])
            ((void (*)(id, SEL, NSString *))objc_msgSend)(item,
                @selector(setLocalizedTitle:),
                protectedApp ? @"禁用面容ID" : @"启用面容ID");
        if ([item respondsToSelector:@selector(setType:)])
            ((void (*)(id, SEL, NSString *))objc_msgSend)(item, @selector(setType:),
                @"com.p2kdev.applock.toggleProtection");
        if ([item respondsToSelector:@selector(setBundleIdentifierToLaunch:)])
            ((void (*)(id, SEL, NSString *))objc_msgSend)(item,
                @selector(setBundleIdentifierToLaunch:), bundleID);
        Class iconCls = objc_getClass("SBSApplicationShortcutCustomImageIcon");
        UIImage *image = [UIImage systemImageNamed:protectedApp ? @"lock.open" : @"lock"];
        NSData *png = image ? UIImagePNGRepresentation(image) : nil;
        if (iconCls && png) {
            id icon = [[iconCls alloc] init];
            SEL iconSel = @selector(initWithImageData:dataType:isTemplate:);
            if ([icon respondsToSelector:iconSel]) {
                icon = ((id (*)(id, SEL, NSData *, NSInteger, BOOL))objc_msgSend)(
                    icon, iconSel, png, 0, YES);
                if (icon && [item respondsToSelector:@selector(setIcon:)])
                    ((void (*)(id, SEL, id))objc_msgSend)(item, @selector(setIcon:), icon);
            }
        }
    } @catch (__unused NSException *e) {
        return items;
    }
    return items.count ? [items arrayByAddingObject:item] : @[item];
}
static IMP mm5gOrigActivateShortcut;
static BOOL MM5GActivateShortcut(id self, SEL _cmd, id shortcut,
                                NSString *bundleID, id iconView) {
    NSString *type = MM5GString(shortcut, @selector(type));
    if (MMOnDefaultOff(kAppLock) &&
        [type isEqualToString:@"com.p2kdev.applock.toggleProtection"] &&
        !MM5GAppLockExempt(bundleID)) {
        BOOL protectedApp = MM5GAppLockIsProtected(bundleID);
        void (^toggle)(void) = ^{
            NSMutableArray<NSString *> *apps =
                [MM5GStringArrayPref(kAppLockApps) mutableCopy];
            if (protectedApp) [apps removeObject:bundleID];
            else if (![apps containsObject:bundleID]) [apps addObject:bundleID];
            MM5GSetStringArrayPref(kAppLockApps, apps);
            if (!protectedApp) [MM5GAppLockUnlocked() removeObject:bundleID];
        };
        if (protectedApp) // 取消保护需认证(同原版),失败放行见上
            MM5GAppLockAuthenticate(@"取消保护需要面容ID", ^(BOOL success) {
                if (success) toggle();
            });
        else
            toggle();
        return YES;
    }
    return mm5gOrigActivateShortcut
        ? ((BOOL (*)(id, SEL, id, NSString *, id))mm5gOrigActivateShortcut)(
              self, _cmd, shortcut, bundleID, iconView)
        : NO;
}

// 启动拦截:从 transaction 提取目标 bundle id(多路径容错)。
static NSString *MM5GAppLockBundleIDFromTransaction(id transaction) {
    id request = MM5GMsg(transaction, @selector(transitionRequest));
    for (id source in @[request ?: [NSNull null], transaction ?: [NSNull null]]) {
        if ([source isKindOfClass:[NSNull class]]) continue;
        NSString *bid = MM5GString(source, @selector(bundleIdentifier));
        if (bid.length) return bid;
        id entities = MM5GMsg(source, @selector(toApplicationSceneEntities));
        id entity = nil;
        if ([entities isKindOfClass:[NSSet class]])
            entity = [(NSSet *)entities anyObject];
        else if ([entities isKindOfClass:[NSArray class]])
            entity = [(NSArray *)entities firstObject];
        else
            entity = entities;
        id app = MM5GMsg(entity, @selector(application));
        bid = MM5GString(app, @selector(bundleIdentifier))
            ?: MM5GString(entity, @selector(bundleIdentifier));
        if (bid.length) return bid;
    }
    return nil;
}
static IMP mm5gOrigSetCurrentTransaction;
static void MM5GSetCurrentTransaction(id self, SEL _cmd, id transaction) {
    NSString *bundleID = MMOnDefaultOff(kAppLock)
        ? MM5GAppLockBundleIDFromTransaction(transaction) : nil;
    if (bundleID && [mm5gAppLockPending isEqualToString:bundleID])
        return; // 认证中同 App 再来:丢弃,绝不放行
    if (!bundleID || !MM5GAppLockIsProtected(bundleID) ||
        [MM5GAppLockUnlocked() containsObject:bundleID]) {
        if (mm5gOrigSetCurrentTransaction)
            ((void (*)(id, SEL, id))mm5gOrigSetCurrentTransaction)(self, _cmd, transaction);
        return;
    }
    // 拦截本次启动:挂起前台 App 后认证;成功记入已解锁集并
    // 重新应用原 transaction(失效则按 bundle id 拉起),取消/
    // 失败保持拦截,系统性失败/超时放行(见 Authenticate)。
    mm5gAppLockPending = [bundleID copy];
    MM5GAppLockSuspendFrontmost();
    NSString *reason = [NSString stringWithFormat:@"打开 %@ 需要面容ID", bundleID];
    MM5GAppLockAuthenticate(reason, ^(BOOL success) {
        BOOL wasPending = [mm5gAppLockPending isEqualToString:bundleID];
        if (wasPending) mm5gAppLockPending = nil;
        if (!success || !wasPending || !MMOnDefaultOff(kAppLock)) return;
        [MM5GAppLockUnlocked() addObject:bundleID];
        if (transaction && mm5gOrigSetCurrentTransaction) {
            ((void (*)(id, SEL, id))mm5gOrigSetCurrentTransaction)(
                self, _cmd, transaction);
        } else {
            UIApplication *app = [UIApplication sharedApplication];
            SEL launchSel = @selector(launchApplicationWithIdentifier:suspended:);
            if ([app respondsToSelector:launchSel])
                ((BOOL (*)(id, SEL, NSString *, BOOL))objc_msgSend)(
                    app, launchSel, bundleID, NO);
        }
    });
}
static IMP mm5gOrigLockUI, mm5gOrigUnlockUI, mm5gOrigAppDidExit;
static void MM5GLockUI(id self, SEL _cmd, NSInteger source, NSDictionary *options) {
    [MM5GAppLockUnlocked() removeAllObjects]; // 锁屏后重新上锁(同原版)
    mm5gAppLockPending = nil;
    if (mm5gOrigLockUI)
        ((void (*)(id, SEL, NSInteger, NSDictionary *))mm5gOrigLockUI)(
            self, _cmd, source, options);
}
static void MM5GUnlockUI(id self, SEL _cmd, NSInteger source, NSDictionary *options) {
    if (mm5gOrigUnlockUI)
        ((void (*)(id, SEL, NSInteger, NSDictionary *))mm5gOrigUnlockUI)(
            self, _cmd, source, options);
}
static void MM5GAppDidExit(id self, SEL _cmd, id context) {
    NSString *bundleID = MM5GString(self, @selector(bundleIdentifier));
    if (bundleID) [MM5GAppLockUnlocked() removeObject:bundleID];
    if (mm5gOrigAppDidExit)
        ((void (*)(id, SEL, id))mm5gOrigAppDidExit)(self, _cmd, context);
}
static void MM5GInstallAppLock(void) {
    Class iconView = objc_getClass("SBIconView");
    if (iconView) {
        MMSwizzle(iconView, @selector(applicationShortcutItems),
                  (IMP)MM5GShortcutItems, &mm5gOrigShortcutItems);
        MMSwizzle(iconView, @selector(activateShortcut:withBundleIdentifier:forIconView:),
                  (IMP)MM5GActivateShortcut, &mm5gOrigActivateShortcut);
    }
    Class workspace = objc_getClass("SBMainWorkspace");
    if (workspace)
        MMSwizzle(workspace, @selector(setCurrentTransaction:),
                  (IMP)MM5GSetCurrentTransaction, &mm5gOrigSetCurrentTransaction);
    Class lockManager = objc_getClass("SBLockScreenManager");
    if (lockManager) {
        MMSwizzle(lockManager, @selector(lockUIFromSource:withOptions:),
                  (IMP)MM5GLockUI, &mm5gOrigLockUI);
        MMSwizzle(lockManager, @selector(unlockUIFromSource:withOptions:),
                  (IMP)MM5GUnlockUI, &mm5gOrigUnlockUI);
    }
    Class sbApp = objc_getClass("SBApplication");
    if (sbApp)
        MMSwizzle(sbApp, @selector(_didExitWithContext:),
                  (IMP)MM5GAppDidExit, &mm5gOrigAppDidExit);
    if (!MMOnDefaultOff(kAppLock)) { // 关时清状态,恢复原样
        [MM5GAppLockUnlocked() removeAllObjects];
        mm5gAppLockPending = nil;
    }
}

#pragma mark - 4. TikTokNoCreatButton(com.zhiliaoapp.musically)

// 三类 +button 原版直接返回 nil;关时走原 IMP 恢复创建按钮。
// 每类独立 orig 槽,避免共用 IMP 串类。
static IMP mm5gOrigTikTokButton[3];
static id MM5GTikTokButton0(id self, SEL _cmd) {
    if (MMOnDefaultOff(kTikTok)) return nil;
    return mm5gOrigTikTokButton[0]
        ? ((id (*)(id, SEL))mm5gOrigTikTokButton[0])(self, _cmd) : nil;
}
static id MM5GTikTokButton1(id self, SEL _cmd) {
    if (MMOnDefaultOff(kTikTok)) return nil;
    return mm5gOrigTikTokButton[1]
        ? ((id (*)(id, SEL))mm5gOrigTikTokButton[1])(self, _cmd) : nil;
}
static id MM5GTikTokButton2(id self, SEL _cmd) {
    if (MMOnDefaultOff(kTikTok)) return nil;
    return mm5gOrigTikTokButton[2]
        ? ((id (*)(id, SEL))mm5gOrigTikTokButton[2])(self, _cmd) : nil;
}
static int mm5gTikTokRetries;
static void MM5GInstallTikTok(void) {
    if (![MMBundleID() isEqualToString:@"com.zhiliaoapp.musically"]) return;
    NSArray<NSString *> *names = @[@"AWETabBarPlusButton",
                                   @"AWETabBarGeneralPlusButton",
                                   @"AWENormalModeTabBarGeneralPlusButton"];
    IMP imps[3] = {(IMP)MM5GTikTokButton0, (IMP)MM5GTikTokButton1,
                   (IMP)MM5GTikTokButton2};
    BOOL missing = NO;
    for (NSUInteger i = 0; i < names.count; i++) {
        Class cls = objc_getClass(names[i].UTF8String);
        if (!cls) { missing = YES; continue; }
        MMSwizzle(object_getClass(cls), @selector(button), imps[i],
                  &mm5gOrigTikTokButton[i]);
    }
    // 类晚加载时有界重试(宿主延迟重试亦可补装)。
    if (missing && mm5gTikTokRetries < 10) {
        mm5gTikTokRetries++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{ MM5GInstallTikTok(); });
    }
}

#pragma mark - 入口(幂等,无 ctor)

void MMInstallBatch5G(void) {
    MMGateInit();
    MM5GInstallBoardSwipe();
    MM5GInstallPassBy();
    MM5GInstallAppLock();
    MM5GInstallTikTok();
}
