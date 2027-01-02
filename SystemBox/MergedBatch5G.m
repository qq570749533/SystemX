// Batch5G 并入实现:BoardSwipe / PassByCC(passby) / AppLock /
// TikTokNoCreatButton。接口:#import "MergedMore.h",导出
// void MMInstallBatch5G(void),幂等、无 ctor —— 须由宿主在
// ctor/prefschanged/延迟重试时调用(同 Batch1-5 模式);私有类一律
// objc_getClass 动态查找,禁止直接引用私有类符号;非 UIKit 框架不
// 硬链(LocalAuthentication/SpringBoardServices 用 dlopen)。
// 签名按真实类型声明(标量禁止写 id)。关时一律走原 IMP / 移除手势。
//
// 开关:主开关默认关(MMOnDefaultOff,缺键=关):
//   boardSwipeEnabled
//     子项照原版缺键默认(逆向实锤:enabled/hapticEnabled/
//     keyboardSwitchEnabled 缺键=开,predictionBarEnabled 缺键=关;
//     设置页并不种子写子项,旧版子项全默认关致只开主开关时
//     震动/上滑切换恒失效):boardSwipeHapticEnabled /
//     boardSwipeKeyboardSwitchEnabled 缺键=开(MMOn,显式关仍关),
//     boardSwipePredictionBarEnabled 缺键=关。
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
//  3. 设置页需提供上述开关;震动/上滑子项 plist default 应为
//     true 与缺键=开一致(本文件已按缺键=开读,plist 未改)。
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
#import "SBXProbe.h"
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

// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char MM5GReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL MM5GReturnsObject(id obj, SEL sel) {
    return MM5GReturnType(obj, sel) == '@';
}
static BOOL MM5GReturnsBool(id obj, SEL sel) {
    char t = MM5GReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id MM5GMsg(id obj, SEL sel) {
    return MM5GReturnsObject(obj, sel)
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static NSString *MM5GString(id obj, SEL sel) {
    id v = MM5GMsg(obj, sel);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
// com.systembox 域数组键写(AppLock 受保护列表)。
static void MM5GSetStringArrayPref(NSString *key, NSArray<NSString *> *value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
        (__bridge CFArrayRef)value, CFSTR("com.systembox"));
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    // 文件双写:域被设置页 prune 时列表不丢。RootHide 随机
    // jbroot 路径优先(只写 /var/jb 在 RootHide 可能落空)。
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
                    stringByAppendingString:
                        @"/var/mobile/Library/Preferences/com.systembox.plist"]];
        }
    }
    [paths addObject:@"/var/jb/var/mobile/Library/Preferences/com.systembox.plist"];
    [paths addObject:@"/var/mobile/Library/Preferences/com.systembox.plist"];
    for (NSString *path in paths) {
        NSMutableDictionary *d = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        d[key] = value;
        [d writeToFile:path atomically:YES]; // 全路径都写,不只第一条
    }
}

// AppLock 受保护列表:com.systembox 域 appLockProtectedApps 优先
// (键存在即认,含空数组=用户已清空,不回退);键缺失时回退读
// 原版 plist(com.p2kdev.applock 域 protectedApps),免得原版
// 已保护的 App 并入后全部失效。
static NSArray<NSString *> *MM5GStringArrayFromDict(NSDictionary *d,
                                                     NSString *key) {
    id v = [d isKindOfClass:[NSDictionary class]] ? d[key] : nil;
    if (![v isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (id item in (NSArray *)v)
        if ([item isKindOfClass:[NSString class]] && [(NSString *)item length])
            [out addObject:item];
    return out;
}
static NSMutableSet<NSString *> *mm5gAppLockProtectedCache;
static NSArray<NSString *> *MM5GAppLockProtectedApps(void) {
    // 内存集权威:长按切换立即更新内存,不依赖偏好落盘成败
    // (SB 沙盒写 jbroot plist/CFPreferences 可能落空,选项
    // 点了没效果)。首次从各来源并集初始化。
    if (mm5gAppLockProtectedCache)
        return mm5gAppLockProtectedCache.allObjects;
    NSMutableSet<NSString *> *all = [NSMutableSet set];
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    id v = CFBridgingRelease(CFPreferencesCopyAppValue(
        (__bridge CFStringRef)kAppLockApps, CFSTR("com.systembox")));
    if ([v isKindOfClass:[NSArray class]])
        [all addObjectsFromArray:MM5GStringArrayFromDict(@{kAppLockApps: v}, kAppLockApps) ?: @[]];
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)MMInstallBatch5G, &info) && info.dli_fname) {
        NSString *image = @(info.dli_fname);
        NSRange m = [image rangeOfString:@"/.jbroot-"];
        if (m.location != NSNotFound) {
            NSRange rest = NSMakeRange(m.location + 1,
                image.length - m.location - 1);
            NSRange slash = [image rangeOfString:@"/" options:0 range:rest];
            if (slash.location != NSNotFound)
                [roots addObject:[image substringToIndex:slash.location]];
        }
    }
    [roots addObject:@"/var/jb"]; [roots addObject:@""];
    for (NSString *root in roots) {
        for (NSString *rel in @[@"/var/mobile/Library/Preferences/com.systembox.plist",
                                @"/var/mobile/Library/Preferences/com.p2kdev.applock.plist"]) {
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[root stringByAppendingString:rel]];
            NSArray *a = MM5GStringArrayFromDict(d, kAppLockApps)
                ?: MM5GStringArrayFromDict(d, @"protectedApps");
            if (a) [all addObjectsFromArray:a];
        }
    }
    CFPreferencesAppSynchronize(CFSTR("com.p2kdev.applock"));
    v = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("protectedApps"), CFSTR("com.p2kdev.applock")));
    if ([v isKindOfClass:[NSArray class]])
        [all addObjectsFromArray:MM5GStringArrayFromDict(@{@"protectedApps": v}, @"protectedApps") ?: @[]];
    mm5gAppLockProtectedCache = all;
    return all.allObjects;
}
static void MM5GAppLockSetProtected(NSString *bundleID, BOOL protect) {
    (void)MM5GAppLockProtectedApps(); // 初始化缓存
    if (protect) [mm5gAppLockProtectedCache addObject:bundleID];
    else [mm5gAppLockProtectedCache removeObject:bundleID];
    MM5GSetStringArrayPref(kAppLockApps,
                           mm5gAppLockProtectedCache.allObjects);
    // 原版域同步写,防并集初始化时旧值复活已取消保护
    CFPreferencesSetAppValue(CFSTR("protectedApps"),
        (__bridge CFArrayRef)mm5gAppLockProtectedCache.allObjects,
        CFSTR("com.p2kdev.applock"));
    CFPreferencesAppSynchronize(CFSTR("com.p2kdev.applock"));
}

#pragma mark - 1. BoardSwipe(UIKit 进程)

// 手势目标单例类运行时创建,避免污染宿主类。
static Class mm5gBoardHandlerClass;
static id mm5gBoardHandler;
static void MM5GBoardHaptic(UIImpactFeedbackStyle style) {
    if (!MMOn(kBoardHaptic)) return; // 原版缺键=开,显式关才关
    UIImpactFeedbackGenerator *gen =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [gen prepare];
    [gen impactOccurred];
}
// 原版手势处理:先沿 gesture.view 的 responder 链找
// UIInputViewController(第三方键盘扩展进程内没有
// UIKeyboardImpl,靠它收键盘/切输入法);找不到才走
// UIKeyboardImpl + 全窗口 endEditing(下滑)/输入法控制器循环
// (上滑)。performSelector 前一律 responds+签名校验,防崩。
// 原版分流:键盘扩展进程(PlugIns/*.appex)才走 UIInputViewController
// 的 dismiss/advance;App 进程里系统键盘 VC 的 advanceToNextInputMode
// 无效(上滑不切换实锤),须走 UIKeyboardInputModeController 循环,
// 下滑走 UIKeyboardImpl dismiss + endEditing。
static BOOL MM5GBoardIsKeyboardExtension(void) {
    static int cached = -1;
    if (cached < 0) {
        NSString *path = [NSBundle mainBundle].executablePath ?: @"";
        cached = ([path containsString:@".appex/"] ||
                  [path containsString:@"/PlugIns/"]) ? 1 : 0;
    }
    return cached == 1;
}
static id MM5GBoardInputVC(UIView *view) {
    if (!MM5GBoardIsKeyboardExtension()) return nil;
    Class vcCls = objc_getClass("UIInputViewController");
    UIResponder *responder = view;
    while (responder) {
        if (vcCls && [responder isKindOfClass:vcCls]) return responder;
        responder = responder.nextResponder;
    }
    return nil;
}
static BOOL MM5GBoardCallVoid(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc || enc[0] != 'v') return NO;
    ((void (*)(id, SEL))objc_msgSend)(obj, sel);
    return YES;
}
static void MM5GBoardSwipeDown(id self, SEL _cmd, UISwipeGestureRecognizer *gesture) {
    if (!MMOnDefaultOff(kBoardSwipe)) return;
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    MM5GBoardHaptic(UIImpactFeedbackStyleMedium); // 下滑 Medium
    id inputVC = MM5GBoardInputVC(gesture.view);
    if (inputVC) {
        // 原版:先 requestSupplementaryLexiconWithCompletion:,
        // 再 dismissKeyboard,没有则 advanceToNextInputMode。
        // completion 绝不能传 nil:词库 XPC 回复在 lexicon 线程
        // 调用该 block,nil 时崩 0x10(Preferences 下滑键盘 ips
        // 实锤,故障线程 com.apple.TextInput.lexicon-request)。
        SEL lexSel = NSSelectorFromString(@"requestSupplementaryLexiconWithCompletion:");
        if ([inputVC respondsToSelector:lexSel]) {
            Method m = class_getInstanceMethod(object_getClass(inputVC), lexSel);
            const char *enc = m ? method_getTypeEncoding(m) : NULL;
            if (enc && enc[0] == 'v')
                ((void (*)(id, SEL, id))objc_msgSend)(inputVC, lexSel,
                    ^(__unused id lexicon) {});
        }
        if (!MM5GBoardCallVoid(inputVC, @selector(dismissKeyboard)))
            MM5GBoardCallVoid(inputVC, @selector(advanceToNextInputMode));
        return;
    }
    Class implCls = objc_getClass("UIKeyboardImpl");
    id impl = MM5GMsg(implCls, @selector(activeInstance));
    MM5GBoardCallVoid(impl, @selector(dismissKeyboard));
    // 原版遍历全部窗口 endEditing:YES(只清 keyWindow 时焦点在
    // 其它窗口会收不掉)。
    for (UIWindow *window in [UIApplication sharedApplication].windows)
        [window endEditing:YES];
}
static void MM5GBoardSwipeUp(id self, SEL _cmd, UISwipeGestureRecognizer *gesture) {
    if (!MMOnDefaultOff(kBoardSwipe) || !MMOn(kBoardSwitch)) return; // 子项原版缺键=开
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    MM5GBoardHaptic(UIImpactFeedbackStyleLight); // 上滑 Light
    // 原版优先扩展内 inputVC 的 advanceToNextInputMode;
    // 非扩展才按 activeInputModes 原序循环(不重排)。
    id inputVC = MM5GBoardInputVC(gesture.view);
    if (inputVC && MM5GBoardCallVoid(inputVC, @selector(advanceToNextInputMode)))
        return;
    Class ctrlCls = objc_getClass("UIKeyboardInputModeController");
    id ctrl = MM5GMsg(ctrlCls, @selector(sharedInputModeController));
    NSArray *modes = MM5GMsg(ctrl, @selector(activeInputModes));
    if (![modes isKindOfClass:[NSArray class]] || modes.count < 2)
        modes = MM5GMsg(objc_getClass("UITextInputMode"),
                        @selector(activeInputModes));
    id current = MM5GMsg(ctrl, @selector(currentInputMode));
    if (ctrl && [modes isKindOfClass:[NSArray class]] && modes.count > 1 &&
        [ctrl respondsToSelector:@selector(setCurrentInputMode:)]) {
        NSUInteger idx = current ? [modes indexOfObject:current] : NSNotFound;
        // 按键盘顺序切换:搜狗等第三方键盘在列表里占多个
        // 子模式(中文/英文/手写),逐个切会一直是搜狗。
        // 跳过与当前同键盘的子模式,切到顺序里下一个键盘;
        // 系统键盘同语言子模式(拼音/手写)同样跳过。
        NSString * (^groupOf)(id) = ^NSString *(id mode) {
            id ident = MM5GMsg(mode, @selector(identifier));
            if ([ident isKindOfClass:[NSString class]] &&
                [ident containsString:@"."]) {
                NSArray *parts = [ident componentsSeparatedByString:@"."];
                NSUInteger take = MIN(parts.count, (NSUInteger)3);
                return [[parts subarrayWithRange:NSMakeRange(0, take)]
                    componentsJoinedByString:@"."];
            }
            id lang = MM5GMsg(mode, @selector(primaryLanguage));
            if (![lang isKindOfClass:[NSString class]]) return @"";
            return [[lang componentsSeparatedByString:@"-"].firstObject
                lowercaseString] ?: @"";
        };
        NSString *curGroup = current ? groupOf(current) : @"";
        id next = nil;
        if (idx != NSNotFound && curGroup.length) {
            for (NSUInteger step = 1; step < modes.count; step++) {
                id cand = modes[(idx + step) % modes.count];
                if (![groupOf(cand) isEqualToString:curGroup]) {
                    next = cand;
                    break;
                }
            }
        }
        if (!next)
            next = (idx == NSNotFound) ? modes.firstObject
                                       : modes[(idx + 1) % modes.count];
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
        MM5GBoardCallVoid(responder, @selector(advanceToNextInputMode));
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
// 给视图加/删本段手势(以关联标记识别,关时全移除恢复)。
// 禁止 valueForKey:@"target":UIGestureRecognizer 无此 KVC 键,
// 裸取抛 NSUnknownKeyException,注销启动即崩循环(CI #192 实锤)。
static const void *kMM5GBoardGestureMark = &kMM5GBoardGestureMark;
static void MM5GBoardUpdateGestures(UIView *view, BOOL add) {
    if (!view) return;
    id handler = MM5GBoardHandler();
    if (!handler) return;
    for (UIGestureRecognizer *g in [view.gestureRecognizers copy])
        if (objc_getAssociatedObject(g, kMM5GBoardGestureMark))
            [view removeGestureRecognizer:g];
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
        objc_setAssociatedObject(g, kMM5GBoardGestureMark, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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

// 键盘窗口显隐时挂/卸手势:viewDidAppear 之外的主要入口,键盘
// 窗口复用、子视图晚建时靠这里补挂(标记法识别,见上,勿改)。
static IMP mm5gOrigRemoteSetHidden, mm5gOrigEffectsSetHidden;
static void MM5GWindowSetHidden(id self, SEL _cmd, BOOL hidden, IMP orig) {
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, hidden);
    if (![self isKindOfClass:[UIWindow class]]) return;
    UIWindow *window = (UIWindow *)self;
    BOOL add = !hidden && MMOnDefaultOff(kBoardSwipe);
    MM5GBoardUpdateGestures(window, add);
    for (UIView *sub in window.subviews) MM5GBoardUpdateGestures(sub, add);
    if (add) { // 显示后子视图可能才建,下一轮再补挂一次
        __weak UIWindow *weakWindow = window;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIWindow *w = weakWindow;
            if (!w || w.hidden || !MMOnDefaultOff(kBoardSwipe)) return;
            MM5GBoardUpdateGestures(w, YES);
            for (UIView *sub in w.subviews) MM5GBoardUpdateGestures(sub, YES);
        });
    }
}
static void MM5GRemoteSetHidden(id self, SEL _cmd, BOOL hidden) {
    MM5GWindowSetHidden(self, _cmd, hidden, mm5gOrigRemoteSetHidden);
}
static void MM5GEffectsSetHidden(id self, SEL _cmd, BOOL hidden) {
    MM5GWindowSetHidden(self, _cmd, hidden, mm5gOrigEffectsSetHidden);
}

static IMP mm5gOrigViewDidAppear;
static void MM5GViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5gOrigViewDidAppear)
        ((void (*)(id, SEL, BOOL))mm5gOrigViewDidAppear)(self, _cmd, animated);
    BOOL on = MMOnDefaultOff(kBoardSwipe);
    MM5GBoardUpdateGestures(MM5GMsg(self, @selector(view)), on);
    if (on) MM5GBoardScanWindows(YES);
}

// 预测栏子项(原版精确语义,勿改回强制 YES):6 个
// UIKeyboardImpl 法 + UIPredictionViewController 法都是
// pre 改 m_traits -> 调原 IMP -> post 还原 -> 返回原结果;
// 真正放行靠 UITextInputTraits getter/setter 掩码(见下)。
// pre:autocorrectionType==1(No) 时改 2 并记 bit0,
// disablePrediction==YES 时改 NO 并记 bit1;post 按 bit 还原。
// 因 getter 已掩码,pre 常读到 2/NO 而无操作,这正是原版行为。
static BOOL MM5GPredictionOn(void) {
    return MMOnDefaultOff(kBoardSwipe) && MMOnDefaultOff(kBoardPrediction);
}
static id MM5GKeyboardTraits(id impl) {
    if (!impl) return nil;
    Ivar ivar = class_getInstanceVariable([impl class], "m_traits");
    if (!ivar) ivar = class_getInstanceVariable([impl class], "_traits");
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') return nil;
    @try { return object_getIvar(impl, ivar); }
    @catch (__unused NSException *e) { return nil; }
}
// traits 四法原 IMP 前置声明(pre/post 要绕过掩码直调原 IMP
// 读真实存储值;原 IMP 未装时退回 objc_msgSend)。
static IMP mm5gOrigAutocorrectionType, mm5gOrigSetAutocorrectionType;
static IMP mm5gOrigDisablePrediction, mm5gOrigSetDisablePrediction;
static NSInteger MM5GTraitsAutocorrectionType(id traits) {
    if (!traits) return 0;
    if (mm5gOrigAutocorrectionType)
        return ((NSInteger (*)(id, SEL))mm5gOrigAutocorrectionType)(
            traits, @selector(autocorrectionType));
    return [traits respondsToSelector:@selector(autocorrectionType)]
        ? ((NSInteger (*)(id, SEL))objc_msgSend)(traits, @selector(autocorrectionType)) : 0;
}
static BOOL MM5GTraitsDisablePrediction(id traits) {
    if (!traits) return NO;
    if (mm5gOrigDisablePrediction)
        return ((BOOL (*)(id, SEL))mm5gOrigDisablePrediction)(
            traits, @selector(disablePrediction));
    return [traits respondsToSelector:@selector(disablePrediction)]
        ? ((BOOL (*)(id, SEL))objc_msgSend)(traits, @selector(disablePrediction)) : NO;
}
static void MM5GTraitsSetAutocorrectionType(id traits, NSInteger type) {
    if (!traits) return;
    if (mm5gOrigSetAutocorrectionType)
        ((void (*)(id, SEL, NSInteger))mm5gOrigSetAutocorrectionType)(
            traits, @selector(setAutocorrectionType:), type);
    else if ([traits respondsToSelector:@selector(setAutocorrectionType:)])
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(
            traits, @selector(setAutocorrectionType:), type);
}
static void MM5GTraitsSetDisablePrediction(id traits, BOOL disable) {
    if (!traits) return;
    if (mm5gOrigSetDisablePrediction)
        ((void (*)(id, SEL, BOOL))mm5gOrigSetDisablePrediction)(
            traits, @selector(setDisablePrediction:), disable);
    else if ([traits respondsToSelector:@selector(setDisablePrediction:)])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(
            traits, @selector(setDisablePrediction:), disable);
}
static NSUInteger MM5GPredictionPre(id impl) {
    if (!MM5GPredictionOn()) return 0;
    id traits = MM5GKeyboardTraits(impl);
    if (!traits) return 0;
    NSUInteger flags = 0;
    // 经掩码 getter 读(同原版):开时读到 2/NO,pre 多为无操作。
    NSInteger type = [traits respondsToSelector:@selector(autocorrectionType)]
        ? ((NSInteger (*)(id, SEL))objc_msgSend)(traits, @selector(autocorrectionType)) : 0;
    if (type == 1) {
        MM5GTraitsSetAutocorrectionType(traits, 2);
        flags |= 1;
    }
    BOOL disable = [traits respondsToSelector:@selector(disablePrediction)]
        ? ((BOOL (*)(id, SEL))objc_msgSend)(traits, @selector(disablePrediction)) : NO;
    if (disable) {
        MM5GTraitsSetDisablePrediction(traits, NO);
        flags |= 2;
    }
    return flags;
}
static void MM5GPredictionPost(id impl, NSUInteger flags) {
    if (!flags) return;
    id traits = MM5GKeyboardTraits(impl);
    if (!traits) return;
    if (flags & 1) MM5GTraitsSetAutocorrectionType(traits, 1);
    if (flags & 2) MM5GTraitsSetDisablePrediction(traits, YES);
}
#define MM5G_BOOL_HOOK(name)                                            \
    static IMP mm5gOrig##name;                                          \
    static BOOL MM5G##name(id self, SEL _cmd) {                         \
        NSUInteger flags = MM5GPredictionPre(self);                     \
        BOOL result = mm5gOrig##name                                    \
            ? ((BOOL (*)(id, SEL))mm5gOrig##name)(self, _cmd) : NO;     \
        MM5GPredictionPost(self, flags);                                \
        return result;                                                  \
    }
MM5G_BOOL_HOOK(CanUseCandidateBar)
MM5G_BOOL_HOOK(ShouldLoadPredictions)
MM5G_BOOL_HOOK(ShouldShowCandidateBar)
MM5G_BOOL_HOOK(ShowsCandidateBar)
MM5G_BOOL_HOOK(ShowsCandidateInline)
#undef MM5G_BOOL_HOOK
static IMP mm5gOrigCandidateSelection;
static NSInteger MM5GCandidateSelection(id self, SEL _cmd) {
    NSUInteger flags = MM5GPredictionPre(self);
    NSInteger result = mm5gOrigCandidateSelection
        ? ((NSInteger (*)(id, SEL))mm5gOrigCandidateSelection)(self, _cmd) : 0;
    MM5GPredictionPost(self, flags);
    return result;
}
static IMP mm5gOrigPredictionVisible;
static BOOL MM5GPredictionVisible(id self, SEL _cmd, id delegate, id views) {
    // 原版以 [UIKeyboardImpl activeInstance] 做 pre/post。
    id impl = MM5GMsg(objc_getClass("UIKeyboardImpl"),
                      @selector(activeInstance));
    NSUInteger flags = MM5GPredictionPre(impl);
    BOOL result = mm5gOrigPredictionVisible
        ? ((BOOL (*)(id, SEL, id, id))mm5gOrigPredictionVisible)(self, _cmd, delegate, views)
        : NO;
    MM5GPredictionPost(impl, flags);
    return result;
}
// 以下两法原版只打日志、返回原结果,不改行为。
static IMP mm5gOrigSuppressSoftwareKeyboard;
static BOOL MM5GSuppressSoftwareKeyboard(id self, SEL _cmd) {
    return mm5gOrigSuppressSoftwareKeyboard
        ? ((BOOL (*)(id, SEL))mm5gOrigSuppressSoftwareKeyboard)(self, _cmd)
        : NO;
}
static IMP mm5gOrigAutocorrectionController;
static id MM5GAutocorrectionController(id self, SEL _cmd) {
    return mm5gOrigAutocorrectionController
        ? ((id (*)(id, SEL))mm5gOrigAutocorrectionController)(self, _cmd)
        : nil;
}
// UITextInputTraits 四法原版精确语义:
//  getter autocorrectionType:原值==1 且开 -> 2,否则原值(含 0)
//  setter autocorrectionType:入参==1 且开 -> 存 2,否则存入参
//  getter disablePrediction:原值 && !开
//  setter disablePrediction:存 入参 && !开(开时实存 NO,
//  关后不复活旧 YES,同原版)
static NSInteger MM5GAutocorrectionType(id self, SEL _cmd) {
    NSInteger type = MM5GTraitsAutocorrectionType(self);
    if (MM5GPredictionOn() && type == 1) return 2;
    return type;
}
static void MM5GSetAutocorrectionType(id self, SEL _cmd, NSInteger type) {
    if (MM5GPredictionOn() && type == 1) type = 2;
    MM5GTraitsSetAutocorrectionType(self, type);
}
static BOOL MM5GDisablePrediction(id self, SEL _cmd) {
    return MM5GTraitsDisablePrediction(self) && !MM5GPredictionOn();
}
static void MM5GSetDisablePrediction(id self, SEL _cmd, BOOL disable) {
    MM5GTraitsSetDisablePrediction(self, disable && !MM5GPredictionOn());
}

static char MM5GClassReturnType(Class cls, SEL sel) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static void MM5GSwizzleChecked(Class cls, SEL sel, IMP imp, IMP *orig,
                               const char *retChars) {
    char t = MM5GClassReturnType(cls, sel);
    if (!t || !strchr(retChars, t)) return;
    MMSwizzle(cls, sel, imp, orig);
}
static void MM5GInstallBoardSwipe(void) {
    // 键盘类晚加载补装:宿主 ctor 后只重试 0.5/2/5s,进程启动
    // 数分钟后才首次弹键盘时 UIKeyboardImpl/UIPredictionView-
    // Controller/UIRemoteKeyboardWindow 等类在重试期尚不存在,
    // 此后无人再调 install,手势/预测栏整段失效(同 OledKeyboard
    // 的 WillShow/DidShow 补装模式)。WillShow 时类已加载齐,
    // DidShow 再补一次并扫已显示键盘挂手势(setHidden 已过)。
    static dispatch_once_t boardObserverOnce;
    dispatch_once(&boardObserverOnce, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        for (NSString *name in @[UIKeyboardWillShowNotification,
                                 UIKeyboardDidShowNotification])
            [center addObserverForName:name object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(__unused NSNotification *note) {
                                MMGateReload();
                                MM5GInstallBoardSwipe();
                            }];
    });
    // SpringBoard/Preferences 等无键盘输入的进程装了也无害,但
    // UIInputViewController 只在键盘进程/应用内出现;类不存在跳过。
    Class inputVC = objc_getClass("UIInputViewController");
    if (inputVC)
        MMSwizzle(inputVC, @selector(viewDidAppear:),
                  (IMP)MM5GViewDidAppear, &mm5gOrigViewDidAppear);
    Class impl = objc_getClass("UIKeyboardImpl");
    if (impl) {
        // 返回类型与 hook 签名不符一律不装(标量误 id/反之都会崩)。
        // 下方逐个 MMSwizzle 前以 MM5GReturnType 校验。
        MM5GSwizzleChecked(impl, @selector(canUseCandidateBarAsSupplementToInlineView),
                  (IMP)MM5GCanUseCandidateBar, &mm5gOrigCanUseCandidateBar, "Bc");
        MM5GSwizzleChecked(impl, @selector(_shouldLoadPredictionsBasedOnCurrentTraits),
                  (IMP)MM5GShouldLoadPredictions, &mm5gOrigShouldLoadPredictions, "Bc");
        MM5GSwizzleChecked(impl, @selector(shouldShowCandidateBar),
                  (IMP)MM5GShouldShowCandidateBar, &mm5gOrigShouldShowCandidateBar, "Bc");
        MM5GSwizzleChecked(impl, @selector(showsCandidateBar),
                  (IMP)MM5GShowsCandidateBar, &mm5gOrigShowsCandidateBar, "Bc");
        MM5GSwizzleChecked(impl, @selector(showsCandidateInline),
                  (IMP)MM5GShowsCandidateInline, &mm5gOrigShowsCandidateInline, "Bc");
        MM5GSwizzleChecked(impl, @selector(candidateSelectionPredictionForTraits),
                  (IMP)MM5GCandidateSelection, &mm5gOrigCandidateSelection, "qQiIlL");
        MM5GSwizzleChecked(impl, NSSelectorFromString(@"_shouldSuppressSoftwareKeyboard"),
                  (IMP)MM5GSuppressSoftwareKeyboard,
                  &mm5gOrigSuppressSoftwareKeyboard, "Bc");
        MM5GSwizzleChecked(impl, NSSelectorFromString(@"autocorrectionController"),
                  (IMP)MM5GAutocorrectionController,
                  &mm5gOrigAutocorrectionController, "@");
    }
    Class remoteWindow = objc_getClass("UIRemoteKeyboardWindow");
    if (remoteWindow)
        MMSwizzle(remoteWindow, @selector(setHidden:),
                  (IMP)MM5GRemoteSetHidden, &mm5gOrigRemoteSetHidden);
    Class effectsWindow = objc_getClass("UITextEffectsWindow");
    if (effectsWindow)
        MMSwizzle(effectsWindow, @selector(setHidden:),
                  (IMP)MM5GEffectsSetHidden, &mm5gOrigEffectsSetHidden);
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
    // 设置开关开且 CC 模块点亮才绕过;任一关恢复原生清除。
    if (MMOnDefaultOff(kPassBy) &&
        MMOnDefaultOff(@"passByCCActive")) return;
    if (mm5gOrigClearAuthAssertion)
        ((void (*)(id, SEL))mm5gOrigClearAuthAssertion)(self, _cmd);
}
static void MM5GInstallPassBy(void) {
    Class cls = objc_getClass("SBLockScreenManager");
    if (cls)
        MMSwizzle(cls, @selector(_clearAuthenticationLockAssertion),
                  (IMP)MM5GClearAuthAssertion, &mm5gOrigClearAuthAssertion);
}

#pragma mark - 3. AppLock(SpringBoard,默认关)

static BOOL MM5GAppLockOn(void) {
    // 权威优先级:当前jbroot文件(设置页实际写的那份)显式值 >
    // gate快照 > 域 > 其它文件。旧版域显式@NO短路永不看文件,
    // 域残留旧值时设置显示开、长按永远无入口。
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Dl_info info;
    if (dladdr((void *)MMInstallBatch5G, &info) && info.dli_fname) {
        NSString *image = @(info.dli_fname);
        NSRange m = [image rangeOfString:@"/.jbroot-"];
        if (m.location != NSNotFound) {
            NSRange rest = NSMakeRange(m.location + 1,
                image.length - m.location - 1);
            NSRange slash = [image rangeOfString:@"/" options:0
                                           range:rest];
            if (slash.location != NSNotFound)
                [paths addObject:[[image substringToIndex:slash.location]
                    stringByAppendingString:
                    @"/var/mobile/Library/Preferences/com.systembox.plist"]];
        }
    }
    for (NSString *path in paths) {
        id d = [NSDictionary dictionaryWithContentsOfFile:path];
        id val = [d isKindOfClass:[NSDictionary class]] ? d[kAppLock] : nil;
        if ([val isKindOfClass:[NSNumber class]] ||
            [val isKindOfClass:[NSString class]])
            return [val boolValue];
    }
    if (MMOnDefaultOff(kAppLock)) return YES;
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    id v = CFBridgingRelease(CFPreferencesCopyAppValue(
        (__bridge CFStringRef)kAppLock, CFSTR("com.systembox")));
    if ([v isKindOfClass:[NSNumber class]] ||
        [v isKindOfClass:[NSString class]])
        return [v boolValue];
    for (NSString *path in @[
            @"/var/jb/var/mobile/Library/Preferences/com.systembox.plist",
            @"/var/mobile/Library/Preferences/com.systembox.plist"]) {
        id d = [NSDictionary dictionaryWithContentsOfFile:path];
        id val = [d isKindOfClass:[NSDictionary class]] ? d[kAppLock] : nil;
        if ([val isKindOfClass:[NSNumber class]] ||
            [val isKindOfClass:[NSString class]])
            return [val boolValue];
    }
    return NO;
}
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
    return [MM5GAppLockProtectedApps() containsObject:bundleID];
}
// 认证理由尽量用 App 显示名,取不到才退 bundle id。
static NSString *MM5GAppLockDisplayName(NSString *bundleID) {
    if (!bundleID.length) return bundleID ?: @"";
    @try {
        Class ctrlCls = objc_getClass("SBApplicationController");
        id ctrl = MM5GMsg(ctrlCls, @selector(sharedInstance));
        SEL appSel = NSSelectorFromString(@"applicationWithBundleIdentifier:");
        id app = (ctrl && [ctrl respondsToSelector:appSel])
            ? ((id (*)(id, SEL, id))objc_msgSend)(ctrl, appSel, bundleID)
            : nil;
        NSString *name = MM5GString(app, @selector(displayName));
        if (name.length) return name;
        Class proxyCls = objc_getClass("LSApplicationProxy");
        SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
        id proxy = (proxyCls && [proxyCls respondsToSelector:proxySel])
            ? ((id (*)(id, SEL, id))objc_msgSend)(proxyCls, proxySel, bundleID)
            : nil;
        name = MM5GString(proxy, @selector(localizedName))
            ?: MM5GString(proxy, @selector(localizedShortName));
        if (name.length) return name;
    } @catch (__unused NSException *e) {}
    return bundleID;
}
// LA 认证(原版语义):仅 policy 1(生物识别);不可用时弹
// 原版错误框且不放行(completion(NO),原版永不回调会卡
// pending,这里回调 NO 以便重试);回复延迟 0.1s 主队列,
// 原样回 success。30s 无回复同样回调 NO,不失败放行
// (放行会让锁形同虚设);无框架时亦 NO。
static void MM5GAppLockShowBiometricError(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [UIApplication sharedApplication].keyWindow;
        UIViewController *root = window.rootViewController;
        if (!root) return;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"错误"
            message:@"未检测到生物识别，请在设置中启用面容ID或触控ID"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
            style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:alert animated:YES completion:nil];
    });
}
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
        completion(NO);
        return;
    }
    BOOL can = ((BOOL (*)(id, SEL, NSInteger, NSError **))objc_msgSend)(
        ctx, canSel, 1, NULL);
    if (!can) {
        MM5GAppLockShowBiometricError();
        completion(NO);
        return;
    }
    __block BOOL replied = NO;
    void (^reply)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
        (void)ctx; // 强捕获 LAContext,防认证中途释放取消
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.1 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (replied) return;
            replied = YES;
            completion(success);
        });
    };
    ((void (*)(id, SEL, NSInteger, NSString *, id))objc_msgSend)(
        ctx, evalSel, 1, reason ?: @"", reply);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        (void)ctx;
        if (replied) return;
        replied = YES;
        completion(NO);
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
static NSString *MM5GAppLockBundleIDForIconView(id iconView) {
    // 原版双取:applicationBundleIdentifier /
    // applicationBundleIdentifierForShortcuts;再兜底 icon 本体
    // (文件夹内/部分图标前两者为空,长按选项曾因此不出现)。
    NSString *bundleID =
        MM5GString(iconView, @selector(applicationBundleIdentifier))
        ?: MM5GString(iconView,
                       @selector(applicationBundleIdentifierForShortcuts));
    if (bundleID.length) return bundleID;
    id icon = MM5GMsg(iconView, @selector(icon));
    return MM5GString(icon, @selector(applicationBundleID))
        ?: MM5GString(icon, @selector(bundleIdentifier))
        ?: MM5GString(MM5GMsg(icon, @selector(application)),
                       @selector(bundleIdentifier));
}
static NSArray *MM5GAppLockAppendItem(NSArray *items, NSString *bundleID) {
    if (!MM5GAppLockOn()) return items;
    // 菜单入口对齐原版不豁免设置(启动拦截豁免保留防锁死)
    if (!bundleID.length ||
        [bundleID isEqualToString:@"com.apple.springboard"])
        return items;
    // 去重:三条菜单路径(getter/controller/setter)可能串联,
    // 先摘旧的应用锁项再追加,防重复出现两条。
    NSMutableArray *deduped = [NSMutableArray array];
    for (id existing in items ?: @[]) {
        NSString *t = MM5GString(existing, @selector(type));
        if (![t isEqualToString:@"com.p2kdev.applock.toggleProtection"])
            [deduped addObject:existing];
    }
    items = deduped;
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
            // 原版传 nil(只触发 activateShortcut,不直接拉起)。
            ((void (*)(id, SEL, NSString *))objc_msgSend)(item,
                @selector(setBundleIdentifierToLaunch:), nil);
    } @catch (__unused NSException *e) {
        return items;
    }
    @try { // icon单独失败只丢图标不丢入口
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
    } @catch (__unused NSException *e) {}
    return items.count ? [items arrayByAddingObject:item] : @[item];
}
// iOS16 长按菜单三条路径都接:SBIconView getter(原版)、
// SBIconController iconManager:applicationShortcutItemsForIconView:
// (菜单实际构建处)、SBIconView setApplicationShortcutItems:
// (赋值处)。只钩 getter 时菜单不走它,选项不出现(真机无效)。
static IMP mm5gOrigShortcutItems;
static NSArray *MM5GShortcutItems(id self, SEL _cmd) {
    NSArray *items = mm5gOrigShortcutItems
        ? ((NSArray *(*)(id, SEL))mm5gOrigShortcutItems)(self, _cmd) : nil;
    return MM5GAppLockAppendItem(items,
                                 MM5GAppLockBundleIDForIconView(self));
}
static IMP mm5gOrigControllerShortcutItems;
static NSArray *MM5GControllerShortcutItems(id self, SEL _cmd, id manager,
                                           id iconView) {
    NSArray *items = mm5gOrigControllerShortcutItems
        ? ((NSArray *(*)(id, SEL, id, id))mm5gOrigControllerShortcutItems)(
              self, _cmd, manager, iconView)
        : nil;
    return MM5GAppLockAppendItem(items,
                                 MM5GAppLockBundleIDForIconView(iconView));
}
static IMP mm5gOrigSetShortcutItems;
static void MM5GSetShortcutItems(id self, SEL _cmd, NSArray *items) {
    items = MM5GAppLockAppendItem(items,
                                  MM5GAppLockBundleIDForIconView(self));
    if (mm5gOrigSetShortcutItems)
        ((void (*)(id, SEL, id))mm5gOrigSetShortcutItems)(self, _cmd, items);
}
static void MM5GAppLockToggle(NSString *bundleID);
static BOOL MM5GAppLockHandleItem(id item, id iconView) {
    if (!MM5GAppLockOn()) return NO;
    NSString *type = MM5GString(item, @selector(type));
    if (![type isEqualToString:@"com.p2kdev.applock.toggleProtection"])
        return NO;
    NSString *bundleID = MM5GAppLockBundleIDForIconView(iconView);
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"handleItem bid=%@ protected=%d", bundleID, MM5GAppLockIsProtected(bundleID)]);
    if (MM5GAppLockExempt(bundleID)) return YES;
    MM5GAppLockToggle(bundleID);
    return YES;
}
// 探针递增序号:should/activate/install 共用,看触发先后与双触发。
static NSUInteger mm5gAppLockProbeSeq;
static IMP mm5gOrigShouldActivate;
static BOOL MM5GShouldActivate(id self, SEL _cmd, id item, NSInteger index) {
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"#%lu shouldActivate type=%@ bid=%@ index=%ld", (unsigned long)++mm5gAppLockProbeSeq, MM5GString(item, @selector(type)), MM5GAppLockBundleIDForIconView(self), (long)index]);
    if (MM5GAppLockHandleItem(item, self)) return NO;
    return mm5gOrigShouldActivate
        ? ((BOOL (*)(id, SEL, id, NSInteger))mm5gOrigShouldActivate)(
              self, _cmd, item, index)
        : YES;
}
static IMP mm5gOrigControllerShouldActivate;
static BOOL MM5GControllerShouldActivate(id self, SEL _cmd, id manager,
                                        id item, NSInteger index,
                                        id iconView) {
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"#%lu controllerShouldActivate type=%@ bid=%@ index=%ld", (unsigned long)++mm5gAppLockProbeSeq, MM5GString(item, @selector(type)), MM5GAppLockBundleIDForIconView(iconView), (long)index]);
    if (MM5GAppLockHandleItem(item, iconView)) return NO;
    return mm5gOrigControllerShouldActivate
        ? ((BOOL (*)(id, SEL, id, id, NSInteger, id))
               mm5gOrigControllerShouldActivate)(self, _cmd, manager, item,
                                                 index, iconView)
        : YES;
}
static void MM5GAppLockToggle(NSString *bundleID) {
    // 文件夹/桌面两条激活路径可能同次点击都触发:0.8s内同bid只toggle一次,防双触发抵消
    static NSString *lastBid; static NSTimeInterval lastTime;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if ([lastBid isEqualToString:bundleID] && now - lastTime < 0.8) {
        SBXProbeLog(@"applock", [NSString stringWithFormat:@"toggle dedupe bid=%@", bundleID]);
        return;
    }
    lastBid = [bundleID copy]; lastTime = now;
    BOOL protectedApp = MM5GAppLockIsProtected(bundleID);
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"toggle bid=%@ protected=%d", bundleID, protectedApp]);
    void (^toggle)(void) = ^{
        MM5GAppLockSetProtected(bundleID, !protectedApp);
        if (!protectedApp) [MM5GAppLockUnlocked() removeObject:bundleID];
    };
    if (protectedApp) // 取消保护需认证(同原版)
        MM5GAppLockAuthenticate(@"取消保护需要面容ID",
                                ^(BOOL success) {
                                    if (success) toggle();
                                });
    else
        toggle();
}
static IMP mm5gOrigManagerShouldActivate;
static BOOL MM5GManagerShouldActivate(id self, SEL _cmd, id iconView, id item, NSInteger index) {
    // 文件夹内长按走 SBHIconManager delegate(桌面走 SBIconController,已有效不碰)
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"managerShouldActivate type=%@ bid=%@", MM5GString(item, @selector(type)), MM5GAppLockBundleIDForIconView(iconView)]);
    if (MM5GAppLockHandleItem(item, iconView)) return NO;
    return mm5gOrigManagerShouldActivate
        ? ((BOOL (*)(id, SEL, id, id, NSInteger))mm5gOrigManagerShouldActivate)(self, _cmd, iconView, item, index)
        : YES;
}
static IMP mm5gOrigActivateShortcut;
// 原方法签名为 void(旧版误写 BOOL)。文件夹内传入的 bundleID
// 为空,旧版被 MM5GAppLockExempt 判豁免放行 orig,orig 对
// bundleIdentifierToLaunch=nil 无动作,长按开关保护无效果;
// 桌面 bid 非空故有效。空时从 iconView 解析 resolved 再判
// 豁免/toggle(0.8s dedupe 在 toggle 内按 resolved 生效);
// 原生项仍把原始 bundleID 原样传 orig,不改其行为。
static void MM5GActivateShortcut(id self, SEL _cmd, id shortcut,
                                NSString *bundleID, id iconView) {
    NSString *type = MM5GString(shortcut, @selector(type));
    NSString *resolved = bundleID.length ? bundleID
        : MM5GAppLockBundleIDForIconView(iconView);
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"#%lu activateShortcut type=%@ bid=%@ resolved=%@ location=%@", (unsigned long)++mm5gAppLockProbeSeq, type, bundleID, resolved, MM5GString(iconView, @selector(location))]);
    if (MM5GAppLockOn() &&
        [type isEqualToString:@"com.p2kdev.applock.toggleProtection"] &&
        !MM5GAppLockExempt(resolved)) {
        MM5GAppLockToggle(resolved);
        return;
    }
    // 文件夹内 bundleID 为空:原生/其它插件项也靠此参数拉起,
    // 原样透传空值 orig 直接无动作(全部快捷方式点不动)。
    // 传解析出的 resolved,桌面 bid 非空时与原参数一致。
    if (mm5gOrigActivateShortcut)
        ((void (*)(id, SEL, id, NSString *, id))mm5gOrigActivateShortcut)(
              self, _cmd, shortcut, resolved.length ? resolved : bundleID,
              iconView);
}

// 启动拦截:从 transaction 提取目标 bundle id(多路径容错)。
// 注意:禁止递归遍历 transaction 对象图 ivar。CI #309 的 ivar
// 扫描把 FBSSceneIdentity 等异类对象放进 NSMutableSet,
// containsObject: 触发其 isEqual: 不做类检查、把异类对象当
// 身份读字符串 ivar,启动转场必崩注销循环(16:44 ips 实锤)。
// 只走直接路径:transitionRequest / bundleIdentifier /
// toApplicationSceneEntities 全实体 -> application。
static NSString *MM5GAppLockBundleIDFromTransaction(id transaction) {
    if (!transaction) return nil;
    // 原版只拦截 SBAppToAppWorkspaceTransaction,其它
    // transaction(锁屏/注销/启动转场等)一律放行;类未加载
    // 时同样放行,不得继续猜测提取。
    Class txnCls = objc_getClass("SBAppToAppWorkspaceTransaction");
    if (!txnCls || ![transaction isKindOfClass:txnCls]) return nil;
    id request = MM5GMsg(transaction, @selector(transitionRequest))
        ?: MM5GMsg(transaction, NSSelectorFromString(@"request"));
    for (id source in @[request ?: [NSNull null], transaction]) {
        if ([source isKindOfClass:[NSNull class]]) continue;
        NSString *bid = MM5GString(source, @selector(bundleIdentifier));
        if (bid.length) return bid;
        id entities = MM5GMsg(source, @selector(toApplicationSceneEntities))
            ?: MM5GMsg(source, NSSelectorFromString(@"applicationSceneEntities"))
            ?: MM5GMsg(source, NSSelectorFromString(@"toApplicationSceneEntity"));
        NSArray *list = nil;
        if ([entities isKindOfClass:[NSSet class]])
            list = [(NSSet *)entities allObjects];
        else if ([entities isKindOfClass:[NSArray class]])
            list = entities;
        else if (entities)
            list = @[entities];
        for (id entity in list) {
            id app = MM5GMsg(entity, @selector(application));
            bid = MM5GString(app, @selector(bundleIdentifier))
                ?: MM5GString(entity, @selector(bundleIdentifier))
                ?: MM5GString(MM5GMsg(entity,
                       NSSelectorFromString(@"sceneIdentity")),
                       @selector(bundleIdentifier));
            if (bid.length) return bid;
        }
        id toApp = MM5GMsg(source, NSSelectorFromString(@"toApplication"))
            ?: MM5GMsg(source, @selector(application));
        bid = MM5GString(toApp, @selector(bundleIdentifier));
        if (bid.length) return bid;
    }
    return nil;
}
static IMP mm5gOrigSetCurrentTransaction;
static void MM5GSetCurrentTransaction(id self, SEL _cmd, id transaction) {
    NSString *bundleID = nil;
    if (MM5GAppLockOn()) {
        @try {
            bundleID = MM5GAppLockBundleIDFromTransaction(transaction);
        } @catch (__unused NSException *e) {
            bundleID = nil; // 提取异常放行原 transaction,不拦启动
        }
    }
    if (!bundleID || !MM5GAppLockIsProtected(bundleID) ||
        [MM5GAppLockUnlocked() containsObject:bundleID] ||
        [mm5gAppLockPending isEqualToString:bundleID]) {
        if (mm5gOrigSetCurrentTransaction)
            ((void (*)(id, SEL, id))mm5gOrigSetCurrentTransaction)(self, _cmd, transaction);
        return;
    }
    // 拦截本次启动:挂起前台 App 后认证;成功记入已解锁集并
    // 重新应用原 transaction(失效则按 bundle id 拉起),取消/
    // 失败保持拦截,系统性失败/超时放行(见 Authenticate)。
    // 原版不预先挂起前台 App,直接认证,成功后重应用
    // 原 transaction。
    mm5gAppLockPending = [bundleID copy];
    NSString *reason = [NSString stringWithFormat:@"打开 %@ 需要面容ID",
                        MM5GAppLockDisplayName(bundleID)];
    MM5GAppLockAuthenticate(reason, ^(BOOL success) {
        BOOL wasPending = [mm5gAppLockPending isEqualToString:bundleID];
        if (wasPending) mm5gAppLockPending = nil;
        if (!success || !wasPending) return; // 锁屏清 pending 后不放行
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
    if (mm5gOrigLockUI)
        ((void (*)(id, SEL, NSInteger, NSDictionary *))mm5gOrigLockUI)(
            self, _cmd, source, options);
    [MM5GAppLockUnlocked() removeAllObjects]; // 锁屏后重新上锁(同原版)
    mm5gAppLockPending = nil;
}
static void MM5GUnlockUI(id self, SEL _cmd, NSInteger source, NSDictionary *options) {
    if (mm5gOrigUnlockUI)
        ((void (*)(id, SEL, NSInteger, NSDictionary *))mm5gOrigUnlockUI)(
            self, _cmd, source, options);
    // 原版:解锁后若前台正是受保护 App,挂起它(防绕过启动
    // 拦截直接回到已打开的受保护 App)。
    if (!MM5GAppLockOn()) return;
    id app = MM5GMsg(objc_getClass("SpringBoard"),
                     @selector(sharedApplication));
    id front = MM5GMsg(app, NSSelectorFromString(@"_accessibilityFrontMostApplication"));
    NSString *bundleID = MM5GString(front, @selector(bundleIdentifier));
    if (bundleID && MM5GAppLockIsProtected(bundleID) &&
        ![MM5GAppLockUnlocked() containsObject:bundleID])
        MM5GAppLockSuspendFrontmost();
}
static void MM5GAppDidExit(id self, SEL _cmd, id context) {
    NSString *bundleID = MM5GString(self, @selector(bundleIdentifier));
    if (bundleID) [MM5GAppLockUnlocked() removeObject:bundleID];
    if (mm5gOrigAppDidExit)
        ((void (*)(id, SEL, id))mm5gOrigAppDidExit)(self, _cmd, context);
}
// 记录每个 MMSwizzle 返回值(1=已装/本次装上,0=类或方法缺失)。
static void MM5GAppLockSwizzleProbe(NSString *name, BOOL ok) {
    SBXProbeLog(@"applock", [NSString stringWithFormat:@"#%lu install %@=%d", (unsigned long)++mm5gAppLockProbeSeq, name, ok]);
}
static void MM5GInstallAppLock(void) {
    Class iconView = objc_getClass("SBIconView");
    if (iconView) {
        MM5GAppLockSwizzleProbe(@"SBIconView.applicationShortcutItems",
            MMSwizzle(iconView, @selector(applicationShortcutItems),
                  (IMP)MM5GShortcutItems, &mm5gOrigShortcutItems));
        // 原版 hook 的是类方法:必须装在 metaclass 上,装实例
        // 类永远触发不了(长按开关保护失效根因)。
        MM5GAppLockSwizzleProbe(@"+SBIconView.activateShortcut:withBundleIdentifier:forIconView:",
            MMSwizzle(object_getClass(iconView),
                  @selector(activateShortcut:withBundleIdentifier:forIconView:),
                  (IMP)MM5GActivateShortcut, &mm5gOrigActivateShortcut));
        MM5GAppLockSwizzleProbe(@"SBIconView.setApplicationShortcutItems:",
            MMSwizzle(iconView, @selector(setApplicationShortcutItems:),
                  (IMP)MM5GSetShortcutItems, &mm5gOrigSetShortcutItems));
        MM5GAppLockSwizzleProbe(@"SBIconView.shouldActivateApplicationShortcutItem:atIndex:",
            MMSwizzle(iconView,
                  @selector(shouldActivateApplicationShortcutItem:atIndex:),
                  (IMP)MM5GShouldActivate, &mm5gOrigShouldActivate));
    }
    Class iconController = objc_getClass("SBIconController");
    if (iconController) {
        MM5GAppLockSwizzleProbe(@"SBIconController.iconManager:applicationShortcutItemsForIconView:",
            MMSwizzle(iconController,
                  @selector(iconManager:applicationShortcutItemsForIconView:),
                  (IMP)MM5GControllerShortcutItems,
                  &mm5gOrigControllerShortcutItems));
        MM5GAppLockSwizzleProbe(@"SBIconController.iconManager:shouldActivateApplicationShortcutItem:atIndex:forIconView:",
            MMSwizzle(iconController,
                  @selector(iconManager:shouldActivateApplicationShortcutItem:atIndex:forIconView:),
                  (IMP)MM5GControllerShouldActivate,
                  &mm5gOrigControllerShouldActivate));
    }
    Class iconManager = objc_getClass("SBHIconManager");
    if (iconManager)
        MM5GAppLockSwizzleProbe(@"SBHIconManager.iconView:shouldActivateApplicationShortcutItem:atIndex:",
            MMSwizzle(iconManager,
                  @selector(iconView:shouldActivateApplicationShortcutItem:atIndex:),
                  (IMP)MM5GManagerShouldActivate, &mm5gOrigManagerShouldActivate));
    else // 类缺失也要留痕,否则与未走到安装无法区分
        MM5GAppLockSwizzleProbe(@"SBHIconManager(missing)", NO);
    Class workspace = objc_getClass("SBMainWorkspace");
    if (workspace)
        MM5GAppLockSwizzleProbe(@"SBMainWorkspace.setCurrentTransaction:",
            MMSwizzle(workspace, @selector(setCurrentTransaction:),
                  (IMP)MM5GSetCurrentTransaction, &mm5gOrigSetCurrentTransaction));
    Class lockManager = objc_getClass("SBLockScreenManager");
    if (lockManager) {
        MM5GAppLockSwizzleProbe(@"SBLockScreenManager.lockUIFromSource:withOptions:",
            MMSwizzle(lockManager, @selector(lockUIFromSource:withOptions:),
                  (IMP)MM5GLockUI, &mm5gOrigLockUI));
        MM5GAppLockSwizzleProbe(@"SBLockScreenManager.unlockUIFromSource:withOptions:",
            MMSwizzle(lockManager, @selector(unlockUIFromSource:withOptions:),
                  (IMP)MM5GUnlockUI, &mm5gOrigUnlockUI));
    }
    Class sbApp = objc_getClass("SBApplication");
    if (sbApp)
        MM5GAppLockSwizzleProbe(@"SBApplication._didExitWithContext:",
            MMSwizzle(sbApp, @selector(_didExitWithContext:),
                  (IMP)MM5GAppDidExit, &mm5gOrigAppDidExit));
    if (!MM5GAppLockOn()) { // 关时清状态,恢复原样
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
    // AppLock第一且四子项各自隔离:前置子项抛异常不再整批跳过
    @try { MM5GInstallAppLock(); } @catch (__unused NSException *e) {}
    @try { MM5GInstallBoardSwipe(); } @catch (__unused NSException *e) {}
    @try { MM5GInstallPassBy(); } @catch (__unused NSException *e) {}
    @try { MM5GInstallTikTok(); } @catch (__unused NSException *e) {}
}
