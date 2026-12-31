//  OledKeyboard（主体 + 空格键修复，单一 dylib）
//
//  原插件 5 个钩子按作者 dayanch96 的 Tweak.x 语义重写为纯 Objective-C，
//  再并入"底部空格 / 语言键立刻变黑"的修复。
//
//  本轮优化：
//   1) 每个类只挂钩一次（CFSet 去重），重复扫描不再叠加跳板、不再重复执行修复；
//   2) 模糊层类判定改成 CFDictionary 全量记忆，不再单槽缓存抖动；
//   3) 涂黑合并为一遍后序遍历，边遍历边返回"是否改过"，删掉预扫描子树；
//   4) 颜色比较先比指针（本来就是同一个 blackColor 单例）再退化为 CGColor 比较；
//   5) 空格键判定用 UTF-8 前缀比较，省掉 NSString 比较开销；
//   6) 符号、类、方法实现在构造函数里一次解析，运行期不再出现 NSString 查找。
//  发布整理：遍历深度 / 宽度 / 重扫时延等阈值提为具名常量；Release 构建关调试；
//  候选键盘为空时显式跳过写底色，不做行为改动。

#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

// 系统军刀开关门控:读 com.wkk.systembox 域 oledKeyboardEnabled,通知更新
static BOOL SBXFeatureEnabled = YES; // 原 OledKeyboard 无开关常开;沙盒读不到门控时默认开,显式关才关
static void SBXFeatureReload(void) {
    // 沙盒进程域读被拒,notify 状态优先(设置页/SpringBoard 发布)
    {
        static int gateToken = -1;
        if (gateToken == -1 &&
                notify_register_check("com.wkk.systembox.gate.oledKeyboardEnabled", &gateToken) != NOTIFY_STATUS_OK)
                gateToken = -1;
        uint64_t gateState = 0;
        if (gateToken != -1 &&
            notify_get_state(gateToken, &gateState) == NOTIFY_STATUS_OK &&
            (gateState == 1 || gateState == 2)) {
            SBXFeatureEnabled = gateState == 2;
            return;
        }
    }
    CFPreferencesAppSynchronize(CFSTR("com.wkk.systembox"));
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("oledKeyboardEnabled"), CFSTR("com.wkk.systembox"));
    id value = (__bridge id)v;
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSString class]])
        SBXFeatureEnabled = [value boolValue];
    // 域/门控都读不到(沙盒)时保持默认开,与原版常开一致,不恒关
    if (v) CFRelease(v);
}
static void SBXFeaturePrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    SBXFeatureReload();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ SBXFeatureReload(); }); // 域竞态延迟重读
}
static void SBXFeatureWatch(void) {
    SBXFeatureReload();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        SBXFeaturePrefsChanged, CFSTR("com.wkk.systembox.prefschanged"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}


// 遍历 / 判定阈值
static const int OKLabelDepthMax = 4;      // 子树含 UILabel 的最大递归深度
static const int OKPaintDepthMax = 6;      // 涂黑后序遍历的最大递归深度
static const CGFloat OKSpaceMinWidth = 100.0; // 宽体模糊键的最小宽度
static const NSUInteger OKNameMaxLen = 32; // 参与前缀判定的键名最大长度
static const NSTimeInterval OKRescanShort = 0.3;  // 二次扫描：补齐稍后加载的键类
static const NSTimeInterval OKRescanLate = 1.2;   // 三次扫描：兜底

#pragma mark - 运行时小工具

static inline id OKSend(id obj, SEL sel) {
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

// 只替换 c 自己实现的方法（不碰父类），返回原 IMP；本类没有该方法时返回 NULL
static IMP OKSwapOwn(Class c, SEL sel, IMP imp) {
    if (!c || !sel) return NULL;
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(c, &cnt);
    if (!list) return NULL;
    IMP orig = NULL;
    for (unsigned int i = 0; i < cnt; i++) {
        if (method_getName(list[i]) != sel) continue;
        orig = method_getImplementation(list[i]);
        method_setImplementation(list[i], imp);
        break;
    }
    free(list);
    return orig;
}

// 原版 Logos %hook 对继承方法也会在子类加 override;只换 own 方法会漏掉
// UIKBVisualEffectView.layoutSubviews(继承自 UIVisualEffectView)等,
// 模糊背景层没人涂黑,表现为 OLED 失效。此处 own 则换、继承则 addMethod。
static BOOL OKHookMethod(Class c, SEL sel, IMP imp, IMP *origOut) {
    if (!c || !sel || !imp) return NO;
    IMP own = OKSwapOwn(c, sel, imp);
    if (own) { if (origOut) *origOut = own; return YES; }
    Method inherited = class_getInstanceMethod(c, sel);
    if (!inherited) return NO;
    IMP orig = method_getImplementation(inherited);
    const char *types = method_getTypeEncoding(inherited);
    if (!class_addMethod(c, sel, imp, types)) return NO;
    if (origOut) *origOut = orig;
    return YES;
}

#pragma mark - 静态缓存的符号

static SEL kSelDark, kSelVCForAncestor, kSelActiveKeyboard, kSelEffects, kSelKey, kSelName;
static Class kClsUIKeyboard, kClsEmojiSearchInputView, kClsAutoFillInputView, kClsKeyView;
static BOOL kResolved = NO;

static void OKResolveSymbols(void) {
    if (kResolved && kClsKeyView && kClsEmojiSearchInputView &&
        kClsAutoFillInputView) return; // 缺哪个补哪个,不把 Nil 钉死
    kResolved = YES;

    kSelDark                 = NSSelectorFromString(@"_mapkit_isDarkModeEnabled");
    kSelVCForAncestor        = NSSelectorFromString(@"_viewControllerForAncestor");
    kSelActiveKeyboard       = NSSelectorFromString(@"activeKeyboard");
    kSelEffects              = NSSelectorFromString(@"setBackgroundEffects:");
    kSelKey                  = NSSelectorFromString(@"key");
    kSelName                 = NSSelectorFromString(@"name");

    if (!kClsUIKeyboard) kClsUIKeyboard = NSClassFromString(@"UIKeyboard");
    if (!kClsKeyView) kClsKeyView = NSClassFromString(@"UIKBKeyView");
    if (!kClsEmojiSearchInputView)
        kClsEmojiSearchInputView = NSClassFromString(@"TUIEmojiSearchInputView");
    if (!kClsAutoFillInputView)
        kClsAutoFillInputView = NSClassFromString(@"_SFAutoFillInputView");
}

static inline UIColor *OKBlack(void) { return [UIColor blackColor]; }
static inline UIColor *OKClear(void) { return [UIColor clearColor]; }

// 暗色判定：优先用系统私有开关，退化到祖先控制器，再退化到自身 trait
static BOOL OKIsDark(UIView *view) {
    if (!SBXFeatureEnabled) return NO;
    if ([view respondsToSelector:kSelDark]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(view, kSelDark);
    }
    if ([view respondsToSelector:kSelVCForAncestor]) {
        UIViewController *vc = OKSend(view, kSelVCForAncestor);
        if (vc) return vc.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    }
    return view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
}

static inline BOOL OKIsBlack(UIColor *c) {
    if (!c) return NO;
    UIColor *black = OKBlack();
    if (c == black) return YES;                       // 绝大多数情况命中，O(1)
    return CGColorEqualToColor(c.CGColor, black.CGColor);
}

#pragma mark - 钩子：UIKeyboard

static void (*orig_displayLayer)(id, SEL, id);

static void hook_displayLayer(id self, SEL _cmd, id arg) {
    if (orig_displayLayer) orig_displayLayer(self, _cmd, arg);
    UIView *v = (UIView *)self;
    v.backgroundColor = OKIsDark(v) ? OKBlack() : OKClear();
}

#pragma mark - 钩子：UIPredictionViewController

static id (*orig_suggestions)(id, SEL);

static id hook_suggestions(id self, SEL _cmd) {
    UIView *keyboard = nil;
    if (kClsUIKeyboard && [kClsUIKeyboard respondsToSelector:kSelActiveKeyboard]) {
        keyboard = ((id (*)(id, SEL))objc_msgSend)((id)kClsUIKeyboard, kSelActiveKeyboard);
    }
    UIColor *color = (keyboard && OKIsDark(keyboard)) ? OKBlack() : OKClear();
    [(UIViewController *)self view].backgroundColor = color;
    if (keyboard) keyboard.backgroundColor = color;

    // 原方法返回 id（候选建议数组），必须原样透传，否则调用方拿到野指针直接崩
    return orig_suggestions ? orig_suggestions(self, _cmd) : nil;
}

#pragma mark - 钩子：UIKeyboardDockView

static void (*orig_dockLayout)(id, SEL);

static void hook_dockLayout(id self, SEL _cmd) {
    if (orig_dockLayout) orig_dockLayout(self, _cmd);
    UIView *v = (UIView *)self;
    v.backgroundColor = OKIsDark(v) ? OKBlack() : OKClear();
}

#pragma mark - 钩子：UIInputView（只管表情搜索面板 / 自动填充面板）

static void (*orig_inputLayout)(id, SEL);

static void hook_inputLayout(id self, SEL _cmd) {
    if (orig_inputLayout) orig_inputLayout(self, _cmd);
    UIView *v = (UIView *)self;
    Class c = [v class];
    BOOL hit = (kClsEmojiSearchInputView && [c isSubclassOfClass:kClsEmojiSearchInputView]) ||
               (kClsAutoFillInputView    && [c isSubclassOfClass:kClsAutoFillInputView]);
    if (hit) v.backgroundColor = OKIsDark(v) ? OKBlack() : OKClear();
}

#pragma mark - 钩子：UIKBVisualEffectView（原插件去模糊背景）

static void (*orig_effectLayout)(id, SEL);

static void hook_effectLayout(id self, SEL _cmd) {
    if (orig_effectLayout) orig_effectLayout(self, _cmd);
    UIView *v = (UIView *)self;
    if (!SBXFeatureEnabled) { v.backgroundColor = OKClear(); return; } // 关后恢复
    if (!OKIsDark(v)) return;
    if ([v respondsToSelector:kSelEffects]) {
        ((void (*)(id, SEL, id))objc_msgSend)(v, kSelEffects, nil);
    }
    v.backgroundColor = OKBlack();
}

#pragma mark - 空格键修复：类判定记忆

static CFMutableDictionaryRef okBlurMemo = NULL;

static BOOL OKIsBlurClass(Class c) {
    if (!c) return NO;
    if (!okBlurMemo) {
        okBlurMemo = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    }
    const void *slot = CFDictionaryGetValue(okBlurMemo, (const void *)c);
    if (slot) return slot == (const void *)1;

    const char *n = class_getName(c);
    BOOL r = (strstr(n, "Backdrop") || strstr(n, "VisualEffect") || strstr(n, "Blur")) ? YES : NO;
    CFDictionarySetValue(okBlurMemo, (const void *)c, r ? (const void *)1 : (const void *)2);
    return r;
}

// 子树里是否含 UILabel：含则不清底色，避免把候选文字一起涂黑
static BOOL OKHasLabel(UIView *v, int depth) {
    if (depth > OKLabelDepthMax) return NO;
    for (UIView *s in v.subviews) {
        if ([s isKindOfClass:[UILabel class]]) return YES;
        if (OKHasLabel(s, depth + 1)) return YES;
    }
    return NO;
}

static NSString *OKKeyName(UIView *v) {
    if (![v respondsToSelector:kSelKey]) return nil;
    id tree = OKSend(v, kSelKey);
    if (!tree || ![tree respondsToSelector:kSelName]) return nil;
    id n = OKSend(tree, kSelName);
    return [n isKindOfClass:[NSString class]] ? (NSString *)n : nil;
}

// 空格 / 语言键：键名以 Space、International、Language 开头，
// 或本身是宽体模糊键（26 键底部那片米色就是它）
static BOOL OKIsSpaceKey(UIView *v) {
    NSString *n = OKKeyName(v);
    NSUInteger len = n.length;
    if (len > 0 && len <= OKNameMaxLen) {
        const char *s = n.UTF8String;
        if (s) {
            char c0 = s[0];
            if (c0 == 'S' && strncmp(s, "Space", 5) == 0) return YES;
            if (c0 == 'I' && strncmp(s, "International", 13) == 0) return YES;
            if (c0 == 'L' && strncmp(s, "Language", 8) == 0) return YES;
        }
    }
    return OKIsBlurClass([v class]) && v.frame.size.width >= OKSpaceMinWidth;
}

static BOOL OKNeedsPaint(UIView *v) {
    if (!OKIsBlack(v.backgroundColor)) return YES;
    for (UIView *sub in v.subviews) {
        if (OKIsBlurClass([sub class]) && !OKIsBlack(sub.backgroundColor)) return YES;
    }
    return NO;
}

// 一遍后序遍历：清模糊层 + 涂黑，返回是否真的改过
static BOOL OKPaintDeep(UIView *v, int depth) {
    if (depth > OKPaintDepthMax) return NO;
    BOOL painted = NO;
    for (UIView *sub in v.subviews) {
        if (OKPaintDeep(sub, depth + 1)) painted = YES;
    }
    if (!OKIsBlurClass([v class])) return painted;
    if ([v respondsToSelector:kSelEffects]) {
        ((void (*)(id, SEL, id))objc_msgSend)(v, kSelEffects, nil);
    }
    if (!OKIsBlack(v.backgroundColor) && !OKHasLabel(v, 0)) {
        v.backgroundColor = OKBlack();
        painted = YES;
    }
    return painted;
}

static char kRepassKey;      // 同一只键只补刷一次
static BOOL okBusy = NO;     // 防重入：改底色会触发新一轮 layout

static void OKApply(UIView *v) {
    if (!v || okBusy) return;
    if (!OKIsSpaceKey(v)) return;
    if (!OKIsDark(v)) return;
    if (!OKNeedsPaint(v)) return;

    okBusy = YES;
    @try {
        OKPaintDeep(v, 0);
    } @finally {
        // 遍历中抛异常也不能把防重入标志留在 YES，否则插件永久失效
        okBusy = NO;
    }

    // 键类可能在本轮 runloop 稍后把底色写回去，异步补刷一次即可
    if (!objc_getAssociatedObject(v, &kRepassKey)) {
        objc_setAssociatedObject(v, &kRepassKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        dispatch_async(dispatch_get_main_queue(), ^{ OKApply(v); });
    }
}

#pragma mark - 逐类挂钩：每类独占 original，super 回调不会回到同一跳板

static CFMutableSetRef okHookedClasses = NULL;

static BOOL OKMarkHooked(Class c) {          // YES = 首次挂钩
    if (!okHookedClasses) okHookedClasses = CFSetCreateMutable(NULL, 0, NULL);
    if (CFSetContainsValue(okHookedClasses, (const void *)c)) return NO;
    CFSetAddValue(okHookedClasses, (const void *)c);
    return YES;
}

static void OKHookKeyClass(Class c) {
    if (!c || !OKMarkHooked(c)) return;
    unsigned int cnt = 0;
    Method *list = class_copyMethodList(c, &cnt);
    if (!list) return;
    SEL sel = @selector(layoutSubviews);
    for (unsigned int i = 0; i < cnt; i++) {
        if (method_getName(list[i]) != sel) continue;
        void (*orig)(id, SEL) = (void (*)(id, SEL))method_getImplementation(list[i]);
        void (^tramp)(id) = ^(id self) {
            orig(self, sel);
            OKApply((UIView *)self);
        };
        method_setImplementation(list[i], imp_implementationWithBlock(tramp));
        break;
    }
    free(list);
}

static void OKScanKeyClasses(void) {
    if (!kClsKeyView) return;
    // 只挂钩基类 UIKBKeyView。
    // 不再用 objc_getClassList 全量枚举：该 API 会强制 realize 进程内所有未初始化类，
    // 在 SwiftUI 应用（如 TestFlight）启动早期会提前 realize 元数据尚未就绪的 Swift 类，
    // 导致空指针崩溃（EXC_BAD_ACCESS KERN_INVALID_ADDRESS at 0x0）。
    // 子类若自行覆写了 layoutSubviews，由其自身实现负责；基类钩子覆盖未覆写的键视图。
    OKHookKeyClass(kClsKeyView);
}

#pragma mark - 安装

// 键盘已显示后才补装 hook 时 layout 不一定再跑,主动重绘整棵键盘树:
// 模糊/视觉效果层清 effects 涂黑(有文字标签的不涂),Dock 层涂黑。
static void OKPaintTree(UIView *v, int depth) {
    if (!v || depth > 8) return;
    for (UIView *sub in v.subviews) OKPaintTree(sub, depth + 1);
    Class c = [v class];
    BOOL isEffect = OKIsBlurClass(c) ||
        (NSClassFromString(@"UIKBVisualEffectView") &&
         [c isSubclassOfClass:NSClassFromString(@"UIKBVisualEffectView")]);
    BOOL isDock = NSClassFromString(@"UIKeyboardDockView") &&
        [c isSubclassOfClass:NSClassFromString(@"UIKeyboardDockView")];
    if (isEffect) {
        if ([v respondsToSelector:kSelEffects])
            ((void (*)(id, SEL, id))objc_msgSend)(v, kSelEffects, nil);
        if (!OKHasLabel(v, 0)) v.backgroundColor = OKBlack();
    } else if (isDock) {
        v.backgroundColor = OKBlack();
    }
}
static void OKPaintActiveKeyboard(void) {
    if (!SBXFeatureEnabled) return;
    OKResolveSymbols();
    UIView *keyboard = nil;
    if (kClsUIKeyboard && [kClsUIKeyboard respondsToSelector:kSelActiveKeyboard])
        keyboard = ((id (*)(id, SEL))objc_msgSend)((id)kClsUIKeyboard, kSelActiveKeyboard);
    if (!keyboard || !OKIsDark(keyboard)) return;
    keyboard.backgroundColor = OKBlack();
    OKPaintTree(keyboard, 0);
    UIView *host = keyboard.superview;
    NSString *hostName = host ? NSStringFromClass([host class]) : nil;
    if (host && ([hostName containsString:@"Input"] ||
                 [hostName containsString:@"Keyboard"]))
        OKPaintTree(host, 0); // 只涂键盘宿主,不误伤窗口其它模糊层
}

// 幂等补装:类晚加载时重复调用补齐,已装的跳过(旧版只在 ctor 后试一次,
// 类没到就永久失效)。只 swizzle,不创建 UIKit 对象。
static void OKInstallHooks(void) {
    OKResolveSymbols();
    static BOOL predDone = NO, dockDone = NO, inputDone = NO, effectDone = NO, kbDone = NO;
    Class pred   = NSClassFromString(@"UIPredictionViewController");
    Class dock   = NSClassFromString(@"UIKeyboardDockView");
    Class input  = NSClassFromString(@"UIInputView");
    Class effect = NSClassFromString(@"UIKBVisualEffectView");
    if (kClsUIKeyboard && !kbDone) {
        kbDone = OKHookMethod(kClsUIKeyboard, sel_registerName("displayLayer:"),
                              (IMP)hook_displayLayer, (IMP *)&orig_displayLayer);
    }
    if (pred && !predDone) {
        predDone = OKHookMethod(pred, sel_registerName("_currentTextSuggestions"),
                                (IMP)hook_suggestions, (IMP *)&orig_suggestions);
    }
    if (dock && !dockDone) {
        dockDone = OKHookMethod(dock, @selector(layoutSubviews),
                                (IMP)hook_dockLayout, (IMP *)&orig_dockLayout);
    }
    if (input && !inputDone) {
        inputDone = OKHookMethod(input, @selector(layoutSubviews),
                                 (IMP)hook_inputLayout, (IMP *)&orig_inputLayout);
    }
    if (effect && !effectDone) {
        effectDone = OKHookMethod(effect, @selector(layoutSubviews),
                                  (IMP)hook_effectLayout, (IMP *)&orig_effectLayout);
    }
    OKScanKeyClasses();
}

__attribute__((constructor)) static void OKEntry(void) {
    // 原版只滤 UIKit,含 SpringBoard/设置/应用;守护进程无 bundleID 不装
    NSString *bundlePath = [NSBundle mainBundle].bundlePath;
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if (!bundleID.length ||
        (![bundlePath hasSuffix:@".app"] && ![bundlePath hasSuffix:@".appex"] &&
         ![bundleID isEqualToString:@"com.apple.springboard"])) return;
    SBXFeatureWatch();
    // 键盘类晚加载:每次键盘将出现时补装(幂等,已装跳过)
    [[NSNotificationCenter defaultCenter] addObserverForName:
        UIKeyboardWillShowNotification object:nil
        queue:[NSOperationQueue mainQueue]
        usingBlock:^(__unused NSNotification *note) {
            SBXFeatureReload();
            OKInstallHooks();
            dispatch_async(dispatch_get_main_queue(), ^{ OKPaintActiveKeyboard(); });
        }];
    [[NSNotificationCenter defaultCenter] addObserverForName:
        UIKeyboardDidShowNotification object:nil
        queue:[NSOperationQueue mainQueue]
        usingBlock:^(__unused NSNotification *note) {
            SBXFeatureReload(); // 类已加载齐,DidShow 再补装一次
            OKInstallHooks();
            OKPaintActiveKeyboard();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ OKPaintActiveKeyboard(); });
        }];
    dispatch_async(dispatch_get_main_queue(), ^{
        OKInstallHooks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OKRescanShort * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ OKInstallHooks(); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OKRescanLate * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ OKInstallHooks(); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ OKInstallHooks(); });
    });
}
