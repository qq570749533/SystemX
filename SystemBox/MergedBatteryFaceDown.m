// 系统增强新增两项(2027-01-02 用户要求):
// 1) 隐藏电池维修提示:自 insulation 仓 InsulationBattery 模块移入
//    (原实现完整移植自 CPUthermal Battery 组件,签名校验+防卡死自恢复保留),
//    只改偏好来源为 com.systembox 的 hideBatteryWarningEnabled(默认开)。
// 2) 设备朝下锁屏:照用户仓 FaceDownLock 1.1.5 原实现(朝下静置 3 秒锁屏),
//    加 faceDownLockEnabled 开关(默认开,原版无开关常开)。
// 两项均只在 SpringBoard / Preferences 安装,守卫家族(微信/QQ/抖音)不装。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <math.h>
#import <stdbool.h>
#import <stdint.h>
extern BOOL SBXIsGuardedFamily(void);

#pragma mark - 门控(文件直读为准,单键 notify gate 兜底,缺键默认开)
static BOOL SBXBFOn(NSString *key) {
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
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if (![d isKindOfClass:[NSDictionary class]]) continue;
        id v = d[key];
        if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])
            return [v boolValue];
        break; // 文件可读但缺键:查单键 gate 的显式关
    }
    int token = -1;
    NSString *name = [@"com.systembox.gate." stringByAppendingString:key];
    if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
        return YES;
    uint64_t state = 0;
    BOOL explicitOff = notify_get_state(token, &state) == NOTIFY_STATUS_OK && state == 1;
    notify_cancel(token);
    return !explicitOff;
}

#pragma mark - 隐藏电池原依赖的本地等价物
#define INS_LOG(fmt, ...) do {} while (0)
#define INSDiag(fmt, ...) do {} while (0)
static BOOL INSProcessIs(NSString *name) {
    return [[NSProcessInfo processInfo].processName isEqualToString:name];
}
// 确定性 swizzle:本类自有方法原地换,继承来的 addMethod 覆盖,不污染父类
// (与 insulation INSSubstrate.h 同一实现)。
static BOOL INSHookInstanceMethod(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (!cls || !selector || !replacement) return NO;
    Method own = class_getInstanceMethod(cls, selector);
    if (!own) return NO;
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    BOOL ownImplementation = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(list[i]) == selector) { ownImplementation = YES; break; }
    }
    free(list);
    IMP previous = NULL;
    if (ownImplementation) {
        previous = method_setImplementation(own, replacement);
    } else {
        const char *types = method_getTypeEncoding(own);
        previous = class_getMethodImplementation(cls, selector);
        if (!class_addMethod(cls, selector, replacement, types)) return NO;
    }
    if (!previous || previous == replacement) return NO;
    if (original) *original = previous;
    return YES;
}
static BOOL INSHookClassMethod(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (!cls || !selector || !replacement) return NO;
    Class meta = object_getClass(cls);
    Method own = class_getClassMethod(cls, selector);
    if (!own) return NO;
    unsigned int count = 0;
    Method *list = class_copyMethodList(meta, &count);
    BOOL ownImplementation = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(list[i]) == selector) { ownImplementation = YES; break; }
    }
    free(list);
    IMP previous = NULL;
    if (ownImplementation) {
        previous = method_setImplementation(own, replacement);
    } else {
        const char *types = method_getTypeEncoding(own);
        previous = class_getMethodImplementation(meta, selector);
        if (!class_addMethod(meta, selector, replacement, types)) return NO;
    }
    if (!previous || previous == replacement) return NO;
    if (original) *original = previous;
    return YES;
}

#pragma mark - 隐藏电池维修提示(insulation InsulationBattery 移入)
// 系统增强 | 隐藏电池维修 / 未知部件 / 非正品提示
// 完整移植自 CPUthermal 的 CPUthermalBatteryComponent.xm（两份还原样本合一）：
//   数据层：BatteryUIResourceClass、BatteryUIController、FLGroupViewModelImpl、
//           SystemHealthUI、PSGAboutDataSource、PSUIPrefsListController
//   UI 层：PSGAboutController（specifier 过滤 + 行高代理 + 出现时重排）、CRUAlertCell
//   SpringBoard：SBIconController / SBApplication / BSUIBadgeController 角标
// 只改变 UI 呈现，不写电池数据、不改硬件保护。

static BOOL ins_batteryWarningSuppress = NO;
static int ins_batteryToken = -1;
static char kInsBatteryCellKey;
static char kInsBatterySectionKey;
static NSInteger ins_batteryUnknownPartSection = NSNotFound;

static BOOL ins_batteryWarningOn(void) {
    return __atomic_load_n(&ins_batteryWarningSuppress, __ATOMIC_ACQUIRE);
}

static void ins_reloadBatteryWarning(void) {
    __atomic_store_n(&ins_batteryWarningSuppress,
                     SBXBFOn(@"hideBatteryWarningEnabled"), __ATOMIC_RELEASE);
}

// 不再自建后台队列：iOS 15 的设置启动阶段会持有一批 Foundation 锁，我们在另一条线程读偏好
// 会和主线程形成锁顺序死锁（0x8badf00d 看门狗），所以偏好与通知都留在主线程处理。

// ---------------------------------------------------------------- 动态取用
static id ins_msg0(id object, const char *selector) {
    if (!object) return nil;
    SEL sel = sel_registerName(selector);
    if (![object respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
}

static id ins_msg1(id object, const char *selector, id argument) {
    if (!object) return nil;
    SEL sel = sel_registerName(selector);
    if (![object respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(object, sel, argument);
}

static NSString *ins_stringOf(id value) {
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

static void INSLogSpecifiers(NSString *tag, id collection);

// ---------------------------------------------------------------- 文案判定
static BOOL ins_textLooksLikeUnknownPart(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return NO;
    return [text containsString:@"未知部件"] || [text containsString:@"Unknown Part"] ||
           [text containsString:@"非正品"] || [text containsString:@"Non-Genuine"] ||
           [text containsString:@"无法确定"];
}

static BOOL ins_textIsPartsSectionTitle(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return NO;
    return [text containsString:@"部件和服务历史"] || [text containsString:@"部件与服务历史"] ||
           [text containsString:@"Parts and Service"];
}

// 维修提示条目（系统健康里的「重要电池信息」等）。
static BOOL ins_isBatteryWarningItem(id item) {
    if (!item) return NO;
    NSString *identifier = ins_stringOf(ins_msg0(item, "clientIdentifier"));
    if (!identifier) identifier = ins_stringOf(ins_msg0(item, "bundleIdentifier"));
    // 只认维修提示来源；软件更新条目不是电池警告，不能连带隐藏。
    if ([identifier isEqualToString:@"com.apple.mobilerepair"]) return YES;

    NSString *label = ins_stringOf(ins_msg0(item, "name"));
    if (!label.length) label = ins_stringOf(ins_msg0(item, "label"));
    NSString *detail = ins_stringOf(ins_msg0(item, "detailText"));
    NSArray<NSString *> *texts = @[ label ?: @"", detail ?: @"" ];
    for (NSString *text in texts) {
        if ([text containsString:@"未知部件"] || [text containsString:@"Unknown Part"] ||
            [text containsString:@"Important Battery Message"] ||
            [text containsString:@"重要电池信息"] || [text containsString:@"电池维修"] ||
            [text containsString:@"Battery Service"]) return YES;
    }
    return NO;
}

// specifier 层面的「电池 / 未知部件」判定。
static BOOL ins_specifierIsBatteryUnknownPart(id spec) {
    if (!spec) return NO;
    NSString *label = ins_stringOf(ins_msg0(spec, "name"));
    if (!label.length) return NO;
    if (![label containsString:@"电池"] && ![label containsString:@"Battery"]) return NO;
    for (NSString *key in @[ @"value", @"detail", @"footerText" ]) {
        NSString *text = ins_stringOf(ins_msg1(spec, "propertyForKey:", key));
        if (ins_textLooksLikeUnknownPart(text)) return YES;
        if (ins_textLooksLikeUnknownPart(label)) return YES;
    }
    return ins_textLooksLikeUnknownPart(label);
}

static BOOL ins_specifierIsGroup(id spec) {
    if (!spec) return NO;
    SEL cellTypeSelector = sel_registerName("cellType");
    if ([spec respondsToSelector:cellTypeSelector]) {
        NSInteger cellType = ((NSInteger (*)(id, SEL))objc_msgSend)(spec, cellTypeSelector);
        if (cellType == 0) return YES; // PSGroupCell
    }
    id cell = ins_msg1(spec, "propertyForKey:", @"cell");
    if ([cell isKindOfClass:[NSString class]])
        return [cell isEqualToString:@"PSGroupCell"];
    if ([cell isKindOfClass:[NSNumber class]] && [cell integerValue] == 0) return YES;
    return NO;
}

// PSSpecifier 是扁平数组：每个 PSGroupCell 后跟该 section 的行。暂存 group，
// 直到看见普通行才提交；若该组只剩未知部件行，则连 group 一起丢掉。
static id ins_filterAboutSpecifiers(id result) {
    if (![result isKindOfClass:[NSArray class]]) return result;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[(NSArray *)result count]];
    id pendingGroup = nil;
    BOOL pendingGroupHadVisibleRow = NO;

    for (id spec in (NSArray *)result) {
        NSString *name = ins_stringOf(ins_msg0(spec, "name"));
        if (ins_specifierIsGroup(spec)) {
            if (pendingGroup && pendingGroupHadVisibleRow) [kept addObject:pendingGroup];
            pendingGroup = spec;
            pendingGroupHadVisibleRow = NO;
            continue;
        }
        BOOL warning = ins_specifierIsBatteryUnknownPart(spec) || ins_isBatteryWarningItem(spec);
        if (warning || ins_textIsPartsSectionTitle(name)) continue;
        if (pendingGroup) {
            [kept addObject:pendingGroup];
            pendingGroup = nil;
        }
        pendingGroupHadVisibleRow = YES;
        [kept addObject:spec];
    }
    if (pendingGroup && pendingGroupHadVisibleRow) [kept addObject:pendingGroup];
    return kept;
}

// ---------------------------------------------------------------- 关于本机 UI
static UITableView *ins_containingTableView(UIView *view) {
    for (UIView *candidate = view; candidate; candidate = candidate.superview) {
        if ([candidate isKindOfClass:[UITableView class]]) return (UITableView *)candidate;
    }
    return nil;
}

// CRUAlertCell 的文案：左「电池」，右「未知部件 ⚠️」，两者同时命中才隐藏。
static BOOL ins_cellIsBatteryUnknownPart(UITableViewCell *cell) {
    if (![cell isKindOfClass:[UITableViewCell class]]) return NO;
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    @try {
        if (cell.textLabel.text.length) [texts addObject:cell.textLabel.text];
        if (cell.detailTextLabel.text.length) [texts addObject:cell.detailTextLabel.text];
        for (UIView *sub in cell.contentView.subviews) {
            if (![sub isKindOfClass:[UILabel class]]) continue;
            NSString *text = ((UILabel *)sub).text;
            if (text.length) [texts addObject:text];
        }
    } @catch (NSException *e) {
        return NO;
    }
    BOOL hasUnknown = NO, hasBattery = NO;
    for (NSString *text in texts) {
        if (ins_textLooksLikeUnknownPart(text)) hasUnknown = YES;
        if ([text containsString:@"电池"] || [text containsString:@"Battery"]) hasBattery = YES;
    }
    return hasUnknown && hasBattery;
}

static BOOL ins_cellMarked(UITableViewCell *cell) {
    return [objc_getAssociatedObject(cell, &kInsBatteryCellKey) boolValue];
}

static void ins_recordSection(UITableViewCell *cell) {
    UITableView *table = ins_containingTableView(cell);
    NSIndexPath *indexPath = [table indexPathForCell:cell];
    if (!table || !indexPath) return;
    ins_batteryUnknownPartSection = indexPath.section;
    if ([objc_getAssociatedObject(table, &kInsBatterySectionKey) boolValue]) return;
    objc_setAssociatedObject(table, &kInsBatterySectionKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_async(dispatch_get_main_queue(), ^{
        [table beginUpdates];
        [table endUpdates];
    });
}

static void ins_markCell(UITableViewCell *cell) {
    if (!cell || !ins_cellIsBatteryUnknownPart(cell)) return;
    objc_setAssociatedObject(cell, &kInsBatteryCellKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ins_hideMarkedCell(UITableViewCell *cell) {
    ins_markCell(cell);
    if (!ins_cellMarked(cell)) return;
    ins_recordSection(cell);
    cell.hidden = YES;
    cell.contentView.hidden = YES;
    cell.accessoryType = UITableViewCellAccessoryNone;
}

static void ins_hideUnknownPartRows(id controller) {
    UITableView *table = nil;
    @try {
        table = ins_msg0(controller, "table");
    } @catch (NSException *e) {
        return;
    }
    if (![table isKindOfClass:[UITableView class]]) return;
    for (NSInteger section = 0; section < (NSInteger)[table numberOfSections]; section++) {
        BOOL hit = NO;
        NSInteger rows = [table numberOfRowsInSection:section];
        for (NSInteger row = 0; row < rows; row++) {
            UITableViewCell *cell =
                [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:section]];
            if (!cell) continue;
            if (ins_cellIsBatteryUnknownPart(cell)) {
                cell.hidden = YES;
                cell.alpha = 0;
                cell.accessoryType = UITableViewCellAccessoryNone;
                hit = YES;
            }
        }
        if (!hit) continue;
        [table headerViewForSection:section].hidden = YES;
        [table footerViewForSection:section].hidden = YES;
    }
}

// 开关切换后立刻处理当前已打开的「关于本机」页面，无需退出重进。
static void ins_hideInVisibleAboutPages(void) {
    @try {
        UIWindow *window = nil;
        for (UIWindow *candidate in UIApplication.sharedApplication.windows) {
            if (candidate.isKeyWindow) { window = candidate; break; }
        }
        if (!window) window = UIApplication.sharedApplication.windows.firstObject;
        NSMutableArray<UIViewController *> *stack = [NSMutableArray array];
        if (window.rootViewController) [stack addObject:window.rootViewController];
        while (stack.count) {
            UIViewController *controller = stack.firstObject;
            [stack removeObjectAtIndex:0];
            if ([NSStringFromClass([controller class]) containsString:@"PSGAboutController"])
                ins_hideUnknownPartRows(controller);
            if (controller.presentedViewController) [stack addObject:controller.presentedViewController];
            if ([controller isKindOfClass:[UINavigationController class]])
                [stack addObjectsFromArray:((UINavigationController *)controller).viewControllers];
            if ([controller isKindOfClass:[UITabBarController class]])
                [stack addObjectsFromArray:((UITabBarController *)controller).viewControllers];
            [stack addObjectsFromArray:controller.childViewControllers];
        }
    } @catch (NSException *e) {
    }
}

static id ins_aboutSpecifierAtIndexPath(id controller, NSIndexPath *indexPath) {
    if (!controller || !indexPath) return nil;
    return ins_msg1(controller, "specifierAtIndexPath:", indexPath);
}

static BOOL ins_aboutRowIsBatteryWarning(id controller, NSIndexPath *indexPath) {
    id specifier = ins_aboutSpecifierAtIndexPath(controller, indexPath);
    return ins_specifierIsBatteryUnknownPart(specifier) || ins_isBatteryWarningItem(specifier);
}

static BOOL ins_aboutSectionIsBatteryWarning(id controller, NSInteger section) {
    id specifier = ins_aboutSpecifierAtIndexPath(controller,
                                                 [NSIndexPath indexPathForRow:0 inSection:section]);
    return ins_specifierIsBatteryUnknownPart(specifier) || ins_isBatteryWarningItem(specifier);
}

// ---------------------------------------------------------------- 钩子实现
static IMP ins_oManagementState = NULL;
static IMP ins_oGenuineStatus = NULL;
static IMP ins_oHealthServiceState = NULL;
static IMP ins_oServiceSuggestion = NULL;
static IMP ins_oHealthSpecifiers = NULL;
static IMP ins_oPageSpecifiers = NULL;
static IMP ins_oAddItem = NULL;
static IMP ins_oSystemHealthClass = NULL;
static IMP ins_oSystemHealthInstance = NULL;
static IMP ins_oNonGenuine = NULL;
static IMP ins_oUpdateFollowups = NULL;
static IMP ins_oAboutSpecifiers = NULL;
static IMP ins_oTitleForHeader = NULL;
static IMP ins_oTitleForFooter = NULL;
static IMP ins_oHeightForRow = NULL;
static IMP ins_oHeightForHeader = NULL;
static IMP ins_oHeightForFooter = NULL;
static IMP ins_oAboutViewDidAppear = NULL;
static IMP ins_oAboutViewWillAppear = NULL;
static IMP ins_oCellRefresh = NULL;
static IMP ins_oCellSetSpecifier = NULL;
static IMP ins_oCellSizeThatFits = NULL;
static IMP ins_oCellSystemLayoutSize = NULL;
static IMP ins_oCellLayoutSubviews = NULL;
static IMP ins_oAllowsBadging = NULL;
static IMP ins_oBadgeValue = NULL;
static IMP ins_oUpdateBadge = NULL;

static int ins_getManagementState(id self, SEL selector) {
    if (ins_batteryWarningOn()) return 2;
    return ins_oManagementState ? ((int (*)(id, SEL))ins_oManagementState)(self, selector) : 0;
}

static int ins_genuineBatteryStatus(id self, SEL selector) {
    if (ins_batteryWarningOn()) return 1;
    return ins_oGenuineStatus ? ((int (*)(id, SEL))ins_oGenuineStatus)(self, selector) : 0;
}

static int ins_getBatteryHealthServiceState(id self, SEL selector) {
    if (ins_batteryWarningOn()) return 0;
    return ins_oHealthServiceState ? ((int (*)(id, SEL))ins_oHealthServiceState)(self, selector) : 0;
}

static id ins_getBatteryServiceSuggestion(id self, SEL selector, uintptr_t suggestion) {
    if (ins_batteryWarningOn()) return nil;
    return ins_oServiceSuggestion
        ? ((id (*)(id, SEL, uintptr_t))ins_oServiceSuggestion)(self, selector, suggestion) : nil;
}

// 原版这里是把「最后一个 specifier」的 enabled 设为 NO（本意是按住维修那行）。
// 实测在「电池」页里，setUpBatteryHealthSpecifiers 的最后一项可能就是
// 「电池健康与充电」入口行，把它 enabled=NO 会让整行变灰、点不进去。
// 所以这里改成「按内容删掉维修行」，绝不去动 enabled。
static id ins_setUpBatteryHealthSpecifiers(id self, SEL selector) {
    id result = ins_oHealthSpecifiers
        ? ((id (*)(id, SEL))ins_oHealthSpecifiers)(self, selector) : nil;
    if (!ins_batteryWarningOn() || ![result isKindOfClass:[NSArray class]]) return result;
    INSLogSpecifiers(@"health", result);

    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[(NSArray *)result count]];
    for (id spec in (NSArray *)result) {
        NSString *name = ins_stringOf(ins_msg0(spec, "name"));
        BOOL isHealthEntry = name.length &&
            ([name containsString:@"健康"] || [name containsString:@"Health"]);
        if (isHealthEntry) {
            // 这一行是进电池健康页的唯一入口：任何情况下都保持可点。
            if ([spec respondsToSelector:sel_registerName("setProperty:forKey:")])
                ((void (*)(id, SEL, id, id))objc_msgSend)(spec, sel_registerName("setProperty:forKey:"),
                                                         @YES, @"enabled");
            [kept addObject:spec];
            continue;
        }
        if (ins_specifierIsBatteryUnknownPart(spec) || ins_isBatteryWarningItem(spec)) continue;
        [kept addObject:spec];
    }
    INSDiag(@"health: %lu -> %lu 行（保留电池健康入口）",
            (unsigned long)[(NSArray *)result count], (unsigned long)kept.count);
    return kept;
}

// 「电池」页整表的兜底：任何上游逻辑把这行置灰，都在最外层再改回可点。
// 只碰含「健康/Health」的行，别的行不动。
static void ins_forceHealthRowEnabled(id spec) {
    if (!spec) return;
    if (![spec respondsToSelector:sel_registerName("setProperty:forKey:")]) return;
    ((void (*)(id, SEL, id, id))objc_msgSend)(spec, sel_registerName("setProperty:forKey:"),
                                             @YES, @"enabled");
}

static BOOL ins_specIsHealthEntry(id spec) {
    NSString *name = ins_stringOf(ins_msg0(spec, "name"));
    if (!name.length) return NO;
    return [name containsString:@"健康"] || [name containsString:@"Health"];
}

static id ins_batteryPageSpecifiers(id self, SEL selector) {
    id result = ins_oPageSpecifiers ? ((id (*)(id, SEL))ins_oPageSpecifiers)(self, selector) : nil;
    if (!ins_batteryWarningOn() || ![result isKindOfClass:[NSArray class]]) return result;
    BOOL touched = NO;
    for (id spec in (NSArray *)result) {
        if (ins_specIsHealthEntry(spec)) { ins_forceHealthRowEnabled(spec); touched = YES; }
    }
    if (touched) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ INSDiag(@"health: 电池页入口行已确保可点"); });
    }
    return result;
}

static void ins_addItem(id self, SEL selector, id item) {
    if (ins_batteryWarningOn() && ins_isBatteryWarningItem(item)) return;
    if (ins_oAddItem) ((void (*)(id, SEL, id))ins_oAddItem)(self, selector, item);
}

static id ins_systemHealthClassSpecifiers(id self, SEL selector) {
    if (ins_batteryWarningOn()) return nil;
    return ins_oSystemHealthClass ? ((id (*)(id, SEL))ins_oSystemHealthClass)(self, selector) : nil;
}

static id ins_systemHealthInstanceSpecifiers(id self, SEL selector) {
    id result = ins_oSystemHealthInstance
        ? ((id (*)(id, SEL))ins_oSystemHealthInstance)(self, selector) : nil;
    if (!ins_batteryWarningOn() || ![result isKindOfClass:[NSArray class]]) return result;
    NSMutableArray *kept = [NSMutableArray array];
    for (id spec in (NSArray *)result) {
        if (!ins_isBatteryWarningItem(spec)) [kept addObject:spec];
    }
    return kept;
}

static id ins_nonGenuineComponentSpecifier(id self, SEL selector, id component) {
    if (ins_batteryWarningOn()) return nil;
    return ins_oNonGenuine ? ((id (*)(id, SEL, id))ins_oNonGenuine)(self, selector, component) : nil;
}

static void ins_updateFollowupSpecifiers(id self, SEL selector, id completion) {
    if (ins_batteryWarningOn()) {
        if (completion) ((void (^)(void))completion)();
        return;
    }
    if (ins_oUpdateFollowups) ((void (*)(id, SEL, id))ins_oUpdateFollowups)(self, selector, completion);
}

// 把一段 specifier/条目数组的「可见文本」写进诊断文件：这是下轮写精准过滤规则的依据。
// 只在前若干次调用时记录，避免刷爆日志。
static void INSLogSpecifiers(NSString *tag, id collection) { return; // 诊断日志已删
    static NSMutableSet<NSString *> *seen = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });
    if (![collection isKindOfClass:[NSArray class]]) return;
    NSString *key = [NSString stringWithFormat:@"%@.%lu", tag, (unsigned long)[(NSArray *)collection count]];
    @synchronized (seen) {
        if (seen.count > 24 || [seen containsObject:key]) return;
        [seen addObject:key];
    }

    NSMutableString *line = [NSMutableString stringWithFormat:@"%@: %lu 项 |", tag,
                             (unsigned long)[(NSArray *)collection count]];
    NSUInteger index = 0;
    for (id item in (NSArray *)collection) {
        if (index++ > 40) { [line appendString:@" …"]; break; }
        NSString *name = ins_stringOf(ins_msg0(item, "name"));
        NSString *identifier = ins_stringOf(ins_msg0(item, "identifier"));
        NSString *title = ins_stringOf(ins_msg0(item, "title"));
        NSString *cell = ins_stringOf(ins_msg1(item, "propertyForKey:", @"cell"));
        [line appendFormat:@" [%lu %@/%@/%@/%@]", (unsigned long)index - 1,
                           name.length ? name : @"-", identifier.length ? identifier : @"-",
                           title.length ? title : @"-", cell.length ? cell : @"-"];
    }
    INSDiag(@"%@", line);
}

static BOOL ins_followupIsBattery(id item) {
    if (!item) return NO;
    NSMutableString *haystack = [NSMutableString string];
    for (NSString *selectorName in @[ @"title", @"informativeText", @"uniqueIdentifier",
                                      @"groupIdentifier", @"extensionIdentifier" ]) {
        NSString *value = ins_stringOf(ins_msg0(item, selectorName.UTF8String));
        if (value.length) [haystack appendFormat:@" %@", value];
    }
    NSString *lower = haystack.lowercaseString;
    for (NSString *needle in @[ @"battery", @"电池", @"未知部件", @"非正品", @"genuine",
                                @"unknown part", @"服务历史" ]) {
        if ([lower containsString:needle]) return YES;
    }
    return NO;
}

// 顶部「重要电池信息」横幅在 iOS 15+ 由 CoreFollowUp 的待办条目驱动，
// 只挡 specifier 挡不住它，所以从数据源头把这些条目滤掉（仅本开关打开时）。
static id (*ins_oPendingFollowups)(id, SEL, NSError **) = NULL;
static void (*ins_oPendingFollowupsCompletion)(id, SEL, id) = NULL;

static id ins_pendingFollowups(id self, SEL selector, NSError **error) {
    id result = ins_oPendingFollowups ? ins_oPendingFollowups(self, selector, error) : nil;
    if (!ins_batteryWarningOn() || ![result isKindOfClass:[NSArray class]]) return result;
    INSLogSpecifiers(@"followups", result);
    NSMutableArray *kept = [NSMutableArray array];
    for (id item in (NSArray *)result) {
        if (!ins_followupIsBattery(item)) [kept addObject:item];
    }
    return kept;
}

static void ins_pendingFollowupsCompletion(id self, SEL selector, id completion) {
    if (!ins_batteryWarningOn() || !completion) {
        if (ins_oPendingFollowupsCompletion)
            ins_oPendingFollowupsCompletion(self, selector, completion);
        return;
    }
    void (^original)(NSArray *) = (void (^)(NSArray *))completion;
    void (^wrapped)(NSArray *) = ^(NSArray *items) {
        if (![items isKindOfClass:[NSArray class]]) { original(items); return; }
        INSLogSpecifiers(@"followups^", items);
        NSMutableArray *kept = [NSMutableArray array];
        for (id item in items) {
            if (!ins_followupIsBattery(item)) [kept addObject:item];
        }
        original(kept);
    };
    ins_oPendingFollowupsCompletion(self, selector, wrapped);
}

static id ins_aboutSpecifiersFn(id self, SEL selector) {
    id result = ins_oAboutSpecifiers ? ((id (*)(id, SEL))ins_oAboutSpecifiers)(self, selector) : nil;
    INSLogSpecifiers(@"about", result);
    if (!ins_batteryWarningOn()) return result;
    return ins_filterAboutSpecifiers(result);
}

static NSString *ins_aboutTitleForHeader(id self, SEL selector, UITableView *table, NSInteger section) {
    NSString *title = ins_oTitleForHeader
        ? ((NSString *(*)(id, SEL, UITableView *, NSInteger))ins_oTitleForHeader)(self, selector, table, section)
        : nil;
    if (ins_batteryWarningOn() && ins_textIsPartsSectionTitle(title)) return nil;
    return title;
}

static NSString *ins_aboutTitleForFooter(id self, SEL selector, UITableView *table, NSInteger section) {
    NSString *title = ins_oTitleForFooter
        ? ((NSString *(*)(id, SEL, UITableView *, NSInteger))ins_oTitleForFooter)(self, selector, table, section)
        : nil;
    if (ins_batteryWarningOn() && ins_textIsPartsSectionTitle(title)) return nil;
    return title;
}

static CGFloat ins_aboutHeightForRow(id self, SEL selector, UITableView *table, NSIndexPath *indexPath) {
    if (ins_batteryWarningOn() && ins_aboutRowIsBatteryWarning(self, indexPath)) return 0.01;
    return ins_oHeightForRow
        ? ((CGFloat (*)(id, SEL, UITableView *, NSIndexPath *))ins_oHeightForRow)(self, selector, table, indexPath)
        : UITableViewAutomaticDimension;
}

static CGFloat ins_aboutHeightForHeader(id self, SEL selector, UITableView *table, NSInteger section) {
    if (ins_batteryWarningOn() &&
        (section == ins_batteryUnknownPartSection || ins_aboutSectionIsBatteryWarning(self, section)))
        return 0.01;
    return ins_oHeightForHeader
        ? ((CGFloat (*)(id, SEL, UITableView *, NSInteger))ins_oHeightForHeader)(self, selector, table, section)
        : UITableViewAutomaticDimension;
}

static CGFloat ins_aboutHeightForFooter(id self, SEL selector, UITableView *table, NSInteger section) {
    if (ins_batteryWarningOn() &&
        (section == ins_batteryUnknownPartSection || ins_aboutSectionIsBatteryWarning(self, section)))
        return 0.01;
    return ins_oHeightForFooter
        ? ((CGFloat (*)(id, SEL, UITableView *, NSInteger))ins_oHeightForFooter)(self, selector, table, section)
        : UITableViewAutomaticDimension;
}

static void ins_aboutViewDidAppear(id self, SEL selector, BOOL animated) {
    if (ins_oAboutViewDidAppear) ((void (*)(id, SEL, BOOL))ins_oAboutViewDidAppear)(self, selector, animated);
    if (!ins_batteryWarningOn()) return;
    if ([self respondsToSelector:sel_registerName("reloadSpecifiers")])
        ((void (*)(id, SEL))objc_msgSend)(self, sel_registerName("reloadSpecifiers"));
    dispatch_async(dispatch_get_main_queue(), ^{ ins_hideUnknownPartRows(self); });
}

static void ins_aboutViewWillAppear(id self, SEL selector, BOOL animated) {
    if (ins_oAboutViewWillAppear) ((void (*)(id, SEL, BOOL))ins_oAboutViewWillAppear)(self, selector, animated);
    if (!ins_batteryWarningOn()) return;
    dispatch_async(dispatch_get_main_queue(), ^{ ins_hideUnknownPartRows(self); });
}

static void ins_cellRefresh(id self, SEL selector, id specifier) {
    if (ins_oCellRefresh) ((void (*)(id, SEL, id))ins_oCellRefresh)(self, selector, specifier);
    if (!ins_batteryWarningOn()) return;
    ins_hideMarkedCell((UITableViewCell *)self);
}

static void ins_cellSetSpecifier(id self, SEL selector, id specifier) {
    objc_setAssociatedObject(self, &kInsBatteryCellKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (ins_oCellSetSpecifier) ((void (*)(id, SEL, id))ins_oCellSetSpecifier)(self, selector, specifier);
    if (!ins_batteryWarningOn()) return;
    ins_hideMarkedCell((UITableViewCell *)self);
}

static CGSize ins_cellSizeThatFits(id self, SEL selector, CGSize size) {
    if (ins_batteryWarningOn() && ins_cellMarked((UITableViewCell *)self))
        return CGSizeMake(size.width, 0.01);
    return ins_oCellSizeThatFits
        ? ((CGSize (*)(id, SEL, CGSize))ins_oCellSizeThatFits)(self, selector, size)
        : size;
}

static CGSize ins_cellSystemLayoutSize(id self, SEL selector, CGSize targetSize,
                                       UILayoutPriority horizontalPriority,
                                       UILayoutPriority verticalPriority) {
    if (ins_batteryWarningOn() && ins_cellMarked((UITableViewCell *)self))
        return CGSizeMake(targetSize.width, 0.01);
    return ins_oCellSystemLayoutSize
        ? ((CGSize (*)(id, SEL, CGSize, UILayoutPriority, UILayoutPriority))ins_oCellSystemLayoutSize)(
              self, selector, targetSize, horizontalPriority, verticalPriority)
        : targetSize;
}

static void ins_cellLayoutSubviews(id self, SEL selector) {
    if (ins_oCellLayoutSubviews) ((void (*)(id, SEL))ins_oCellLayoutSubviews)(self, selector);
    if (!ins_batteryWarningOn()) return;
    ins_hideMarkedCell((UITableViewCell *)self);
}

// ---------------------------------------------------------------- SpringBoard
static BOOL ins_isPreferencesBundle(id object) {
    NSString *bundleID = ins_stringOf(ins_msg0(object, "bundleIdentifier"));
    if (!bundleID) bundleID = ins_stringOf(ins_msg0(object, "applicationBundleID"));
    return [bundleID isEqualToString:@"com.apple.Preferences"];
}

static BOOL ins_allowsBadgingForIcon(id self, SEL selector, id icon) {
    if (ins_batteryWarningOn() && ins_isPreferencesBundle(icon)) return NO;
    return ins_oAllowsBadging ? ((BOOL (*)(id, SEL, id))ins_oAllowsBadging)(self, selector, icon) : YES;
}

static id ins_appBadgeValue(id self, SEL selector) {
    if (ins_batteryWarningOn() && ins_isPreferencesBundle(self)) return nil;
    return ins_oBadgeValue ? ((id (*)(id, SEL))ins_oBadgeValue)(self, selector) : nil;
}

static void ins_updateBadgeValue(id self, SEL selector, id value, id bundleID) {
    if (ins_batteryWarningOn() && [bundleID isKindOfClass:[NSString class]] &&
        [bundleID isEqualToString:@"com.apple.Preferences"]) {
        if (ins_oUpdateBadge) ((void (*)(id, SEL, id, id))ins_oUpdateBadge)(self, selector, nil, bundleID);
        return;
    }
    if (ins_oUpdateBadge) ((void (*)(id, SEL, id, id))ins_oUpdateBadge)(self, selector, value, bundleID);
}

static IMP ins_oRootSpecifiers = NULL;

// 设置首页的「Important Battery Message」由 FLPreferencesController 以 follow-up 条目直接插进
// 根列表（标识 FollowUpList_com.apple.mobilerepair.BatteryRepair），不走 updateFollowupSpecifiers 那条路。
// 所以在根列表取 specifiers 时按标识过滤，开关打开才生效。
static BOOL ins_specifierIsBatteryFollowUp(id spec) {
    if (!spec) return NO;
    NSString *identifier = ins_stringOf(ins_msg0(spec, "identifier"));
    if (identifier.length && [identifier containsString:@"FollowUpList_com.apple.mobilerepair"]) return YES;
    NSString *name = ins_stringOf(ins_msg0(spec, "name"));
    if (name.length && ([name containsString:@"Important Battery Message"] ||
                         [name containsString:@"重要电池信息"])) return YES;
    return NO;
}

static id ins_rootSpecifiers(id self, SEL selector) {
    id result = ins_oRootSpecifiers ? ((id (*)(id, SEL))ins_oRootSpecifiers)(self, selector) : nil;
    if (!ins_batteryWarningOn() || ![result isKindOfClass:[NSArray class]]) return result;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[(NSArray *)result count]];
    NSUInteger removed = 0;
    for (id spec in (NSArray *)result) {
        if (ins_specifierIsBatteryFollowUp(spec)) { removed++; continue; }
        [kept addObject:spec];
    }
    if (removed) INSDiag(@"battery: 首页滤掉 %lu 行电池提示", (unsigned long)removed);
    return kept;
}

// 首页那行实际由 follow-up 设置包的 FLPreferencesController 生成（日志里的
// "Loading specifier: … FollowUpList_com.apple.mobilerepair.BatteryRepair … target <FLPreferencesController>"），
// 它的 specifiers 是行真正的来源，所以在这里按标识去掉。
static IMP ins_oFollowupSpecifiers = NULL;

static id ins_followupSpecifiers(id self, SEL selector) {
    id result = ins_oFollowupSpecifiers ? ((id (*)(id, SEL))ins_oFollowupSpecifiers)(self, selector) : nil;
    if (!ins_batteryWarningOn() || ![result isKindOfClass:[NSArray class]]) return result;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[(NSArray *)result count]];
    NSUInteger removed = 0;
    for (id spec in (NSArray *)result) {
        if (ins_specifierIsBatteryFollowUp(spec)) { removed++; continue; }
        [kept addObject:spec];
    }
    if (removed) INSDiag(@"battery: follow-up 滤掉 %lu 行电池提示", (unsigned long)removed);
    return kept;
}

// 行是在列表载入之后用 insertSpecifier 插进来的，根 specifiers 里看不到它，
// 所以在插入点按标识拦掉（PSListController 的基类实现，子类很少覆盖）。
static IMP ins_oInsertSpecifier = NULL;
static IMP ins_oInsertSpecifiers = NULL;

static void ins_insertSpecifier(id self, SEL selector, id specifier, long long index, BOOL animated) {
    if (ins_batteryWarningOn() && ins_specifierIsBatteryFollowUp(specifier)) {
        INSDiag(@"battery: 拦截插入电池提示行");
        return;
    }
    if (ins_oInsertSpecifier) {
        ((void (*)(id, SEL, id, long long, BOOL))ins_oInsertSpecifier)(self, selector, specifier, index, animated);
    }
}

static void ins_insertSpecifiers(id self, SEL selector, id specifiers, long long index, BOOL animated) {
    if (ins_batteryWarningOn() && [specifiers isKindOfClass:[NSArray class]]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (id spec in (NSArray *)specifiers) {
            if (!ins_specifierIsBatteryFollowUp(spec)) [kept addObject:spec];
        }
        if (kept.count != [(NSArray *)specifiers count]) {
            INSDiag(@"battery: 拦截插入 %lu 行电池提示",
                    (unsigned long)([(NSArray *)specifiers count] - kept.count));
            specifiers = kept;
        }
    }
    if (ins_oInsertSpecifiers) {
        ((void (*)(id, SEL, id, long long, BOOL))ins_oInsertSpecifiers)(self, selector, specifiers, index, animated);
    }
}

// ---------------------------------------------------------------- 安装表
// arguments / returns 是这道 hook 的 ABI 契约：装之前先和运行时的方法签名比对，
// 不一致就跳过。iOS 15 与 16 的 Preferences 私有方法个数不同（例如
// updateFollowupSpecifiersWithCompletion:），按旧 ABI 调用会让「设置」在启动阶段卡死。
typedef struct {
    const char *className;
    bool classMethod;
    bool springBoardOnly;
    const char *selector;
    IMP replacement;
    IMP *original;
    bool installed;
    uint8_t arguments;
    char returns;
} ins_battery_hook;

static ins_battery_hook gBatteryHooks[] = {
    {"BatteryUIResourceClass", true, false, "getManagementState", (IMP)ins_getManagementState, &ins_oManagementState, false, 2, 'i'},
    {"BatteryUIResourceClass", true, false, "genuineBatteryStatus", (IMP)ins_genuineBatteryStatus, &ins_oGenuineStatus, false, 2, 'i'},
    {"BatteryUIResourceClass", true, false, "getBatteryHealthServiceState", (IMP)ins_getBatteryHealthServiceState, &ins_oHealthServiceState, false, 2, 'i'},
    {"BatteryUIController", false, false, "getBatteryServiceSuggestion:", (IMP)ins_getBatteryServiceSuggestion, &ins_oServiceSuggestion, false, 3, '@'},
    {"BatteryUIController", false, false, "setUpBatteryHealthSpecifiers", (IMP)ins_setUpBatteryHealthSpecifiers, &ins_oHealthSpecifiers, false, 2, '@'},
    {"BatteryUIController", false, false, "specifiers", (IMP)ins_batteryPageSpecifiers, &ins_oPageSpecifiers, false, 2, '@'},
    {"FLGroupViewModelImpl", false, false, "addItem:", (IMP)ins_addItem, &ins_oAddItem, false, 3, 'v'},
    {"SystemHealthUI", true, false, "getCurrentSystemHealthInfoSpecifiers", (IMP)ins_systemHealthClassSpecifiers, &ins_oSystemHealthClass, false, 2, '@'},
    {"SystemHealthUI", false, false, "getCurrentSystemHealthInfoSpecifiers", (IMP)ins_systemHealthInstanceSpecifiers, &ins_oSystemHealthInstance, false, 2, '@'},
    {"PSGAboutDataSource", false, false, "nonGenuineComponentSpecifierForComponent:", (IMP)ins_nonGenuineComponentSpecifier, &ins_oNonGenuine, false, 3, '@'},
    {"PSUIPrefsListController", false, false, "updateFollowupSpecifiersWithCompletion:", (IMP)ins_updateFollowupSpecifiers, &ins_oUpdateFollowups, false, 3, 'v'},
    {"PSUIPrefsListController", false, false, "specifiers", (IMP)ins_rootSpecifiers, &ins_oRootSpecifiers, false, 2, '@'},
    {"PSListController", false, false, "insertSpecifier:atIndex:animated:", (IMP)ins_insertSpecifier, &ins_oInsertSpecifier, false, 5, 'v'},
    {"PSListController", false, false, "insertSpecifiers:atIndex:animated:", (IMP)ins_insertSpecifiers, &ins_oInsertSpecifiers, false, 5, 'v'},
    {"FLPreferencesController", false, false, "specifiers", (IMP)ins_followupSpecifiers, &ins_oFollowupSpecifiers, false, 2, '@'},
    {"FLFollowUpController", false, false, "pendingFollowUpItems:", (IMP)ins_pendingFollowups, &ins_oPendingFollowups, false, 3, '@'},
    {"FLFollowUpController", false, false, "pendingFollowUpItemsWithCompletion:", (IMP)ins_pendingFollowupsCompletion, &ins_oPendingFollowupsCompletion, false, 3, 'v'},
    {"PSGAboutController", false, false, "specifiers", (IMP)ins_aboutSpecifiersFn, &ins_oAboutSpecifiers, false, 2, '@'},
    {"PSGAboutController", false, false, "tableView:titleForHeaderInSection:", (IMP)ins_aboutTitleForHeader, &ins_oTitleForHeader, false, 4, '@'},
    {"PSGAboutController", false, false, "tableView:titleForFooterInSection:", (IMP)ins_aboutTitleForFooter, &ins_oTitleForFooter, false, 4, '@'},
    {"PSGAboutController", false, false, "tableView:heightForRowAtIndexPath:", (IMP)ins_aboutHeightForRow, &ins_oHeightForRow, false, 4, 'd'},
    {"PSGAboutController", false, false, "tableView:heightForHeaderInSection:", (IMP)ins_aboutHeightForHeader, &ins_oHeightForHeader, false, 4, 'd'},
    {"PSGAboutController", false, false, "tableView:heightForFooterInSection:", (IMP)ins_aboutHeightForFooter, &ins_oHeightForFooter, false, 4, 'd'},
    {"PSGAboutController", false, false, "viewDidAppear:", (IMP)ins_aboutViewDidAppear, &ins_oAboutViewDidAppear, false, 3, 'v'},
    {"PSGAboutController", false, false, "viewWillAppear:", (IMP)ins_aboutViewWillAppear, &ins_oAboutViewWillAppear, false, 3, 'v'},
    {"CRUAlertCell", false, false, "refreshCellContentsWithSpecifier:", (IMP)ins_cellRefresh, &ins_oCellRefresh, false, 3, 'v'},
    {"CRUAlertCell", false, false, "setSpecifier:", (IMP)ins_cellSetSpecifier, &ins_oCellSetSpecifier, false, 3, 'v'},
    {"CRUAlertCell", false, false, "sizeThatFits:", (IMP)ins_cellSizeThatFits, &ins_oCellSizeThatFits, false, 3, '{'},
    {"CRUAlertCell", false, false, "systemLayoutSizeFittingSize:withHorizontalFittingPriority:verticalFittingPriority:", (IMP)ins_cellSystemLayoutSize, &ins_oCellSystemLayoutSize, false, 5, '{'},
    {"CRUAlertCell", false, false, "layoutSubviews", (IMP)ins_cellLayoutSubviews, &ins_oCellLayoutSubviews, false, 2, 'v'},
    {"SBIconController", false, true, "allowsBadgingForIcon:", (IMP)ins_allowsBadgingForIcon, &ins_oAllowsBadging, false, 3, 'B'},
    {"SBApplication", false, true, "badgeValue", (IMP)ins_appBadgeValue, &ins_oBadgeValue, false, 2, '@'},
    {"BSUIBadgeController", false, true, "updateBadgeValue:forBundleID:", (IMP)ins_updateBadgeValue, &ins_oUpdateBadge, false, 4, 'v'},
};

static BOOL ins_batteryIsSpringBoard(void) {
    static BOOL springBoard = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ springBoard = INSProcessIs(@"SpringBoard"); });
    return springBoard;
}

// 运行时签名是否与本表声明的一致（参数个数 + 返回类型）。BOOL 在编码里是 'B' 或 'c'。
static BOOL ins_batterySignatureOK(Class cls, SEL selector, bool classMethod,
                                   uint8_t arguments, char returns) {
    if (!cls || !selector) return NO;
    Method method = classMethod ? class_getClassMethod(cls, selector)
                                : class_getInstanceMethod(cls, selector);
    const char *types = method ? method_getTypeEncoding(method) : NULL;
    if (!types || !types[0]) return NO;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:types];
    if (!signature || signature.numberOfArguments != arguments) return NO;
    const char *returnType = signature.methodReturnType;
    if (!returnType || !returnType[0]) return NO;
    if (returnType[0] == returns) return YES;
    if (returns == 'B' && returnType[0] == 'c') return YES;
    return NO;
}

// 签名校验通过就立即安装：设置启动阶段就会读取「重要电池信息」横幅和电池页数据，
// 装晚了横幅反而会出现。iOS 15 的差异由上面的签名校验挡掉，不需要延迟。
static BOOL ins_batteryArmed = YES;

// 启动自恢复跳过时置位：装表函数直接返回，bundle 载入之类的重试也不越过它。
static BOOL ins_batteryGuardBlocked = NO;

// 目标类有些（PSGAboutController、CRUAlertCell）由 Preferences 的插件包延迟加载，
// 所以每次 bundle 载入 / 设置变更都重试一遍，只装还缺的那些。
static void ins_installBatteryHooks(void) {
    if (ins_batteryGuardBlocked) return;

    BOOL springBoard = ins_batteryIsSpringBoard();
    size_t count = sizeof(gBatteryHooks) / sizeof(gBatteryHooks[0]);
    size_t installed = 0;
    size_t expected = 0;
    NSMutableArray<NSString *> *skipped = [NSMutableArray array];
    for (size_t i = 0; i < count; i++) {
        ins_battery_hook *entry = &gBatteryHooks[i];
        if (entry->springBoardOnly && !springBoard) continue;
        if (!entry->springBoardOnly && springBoard) continue;
        expected++;
        if (entry->installed) { installed++; continue; }
        @try {
            Class cls = objc_getClass(entry->className);
            if (!cls) { [skipped addObject:[NSString stringWithFormat:@"%s(无类)", entry->className]]; continue; }
            SEL selector = sel_registerName(entry->selector);
            if (!ins_batterySignatureOK(cls, selector, entry->classMethod, entry->arguments, entry->returns)) {
                [skipped addObject:[NSString stringWithFormat:@"%s%s%s(签名不符)", entry->className,
                                    entry->classMethod ? "+" : "-", entry->selector]];
                continue;
            }
            BOOL ok = entry->classMethod
                ? INSHookClassMethod(cls, selector, entry->replacement, entry->original)
                : INSHookInstanceMethod(cls, selector, entry->replacement, entry->original);
            if (ok) { entry->installed = true; installed++; }
            else [skipped addObject:[NSString stringWithFormat:@"%s%s%s", entry->className,
                                     entry->classMethod ? "+" : "-", entry->selector]];
        } @catch (__unused NSException *exception) {
            [skipped addObject:[NSString stringWithFormat:@"%s(异常)", entry->className]];
        }
    }
    // 每次 bundle 载入都重扫一遍，日志只在结果变化时落盘，否则 SpringBoard 里会刷屏。
    NSString *signature = [NSString stringWithFormat:@"%zu/%zu|%@", installed, expected,
                           installed == expected ? @"" : [skipped componentsJoinedByString:@","]];
    static NSString *lastSignature = nil;
    if (lastSignature && [signature isEqualToString:lastSignature]) return;
    lastSignature = signature;
    // 同一行也走统一日志：Preferences 沙盒写不进越狱根里的诊断文件，用日志核对更可靠。
    INS_LOG("battery: %zu/%zu hooks (on=%d)%s%s", installed, expected,
            (int)ins_batteryWarningOn(),
            skipped.count ? " skipped=" : "",
            skipped.count ? [[skipped componentsJoinedByString:@","] UTF8String] : "");

    if (installed != expected)
        INSDiag(@"battery: %zu/%zu 装上, 未装: %@ (开关=%d)", installed, expected,
                [skipped componentsJoinedByString:@", "], ins_batteryWarningOn());
    else
        INSDiag(@"battery: %zu/%zu 全部装上 (开关=%d)", installed, expected, ins_batteryWarningOn());
}

static void ins_batteryBundleLoaded(CFNotificationCenterRef center, void *observer,
                                    CFStringRef name, const void *object,
                                    CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    if (!ins_batteryArmed) return;
    ins_installBatteryHooks();
}

// ---------------------------------------------------------------- 防卡死自恢复
// 设置进程一旦在启动阶段卡死或崩溃，用户就完全进不去「设置」，比功能失效严重得多。
// 所以装 hook 之前先落一个 installing 标记，主线程撑过 3 秒才改成 ok；下次启动如果还是
// installing，说明上次死在这里，就改成 skip 并整段跳过——设置一定能打开。
// 用户在面板里改开关会清掉 skip 再试一次。
// 标记放设置进程自己的缓存目录：启动阶段不碰 cfprefsd / NSUserDefaults 的锁。
static NSString *ins_batteryGuardPath(void) {
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *base = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        if (!base.length) base = NSTemporaryDirectory();
        path = [base stringByAppendingPathComponent:@"com.systembox-battery.guard"];
    });
    return path;
}

static NSString *ins_batteryGuardState(void) {
    NSString *path = ins_batteryGuardPath();
    if (!path.length) return nil;
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

static void ins_batteryGuardSetState(NSString *state) {
    NSString *path = ins_batteryGuardPath();
    if (!path.length || !state.length) return;
    [state writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static BOOL ins_batteryGuardAllows(void) {
    NSString *state = ins_batteryGuardState();
    double now = CFAbsoluteTimeGetCurrent();
    if ([state hasPrefix:@"skip"]) {
        // skip 只挡一段时间：标签被误判（比如设置刚启动就被划掉）后不能永久停用。
        double stamp = [[state substringFromIndex:4] doubleValue];
        if (stamp > 0 && now - stamp < 300.0) {
            ins_batteryGuardBlocked = YES;
            INS_LOG("battery: 跳过安装（上次启动异常，%.0f 秒后自动重试）", 300.0 - (now - stamp));
            return NO;
        }
        INS_LOG("battery: 跳过已过期，重新尝试安装");
    }
    if ([state hasPrefix:@"installing"]) {
        double stamp = [[state substringFromIndex:10] doubleValue];
        // 只有「安装后很快就被系统带走」才算危险退出；正常运行过的进程会写 ok。
        if (stamp > 0 && now - stamp < 120.0) {
            ins_batteryGuardSetState([NSString stringWithFormat:@"skip %.0f", now]);
            ins_batteryGuardBlocked = YES;
            INS_LOG("battery: 上次启动异常退出，本次跳过安装以保证设置可进入");
            return NO;
        }
    }
    ins_batteryGuardSetState([NSString stringWithFormat:@"installing %.0f", now]);
    return YES;
}

static void ins_batteryGuardConfirm(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([ins_batteryGuardState() hasPrefix:@"installing"]) ins_batteryGuardSetState(@"ok");
    });
}

// 面板里改了开关：清掉 skip，重新给一次机会。
static void ins_batteryGuardRetry(void) {
    if (![ins_batteryGuardState() hasPrefix:@"skip"]) return;
    ins_batteryGuardSetState([NSString stringWithFormat:@"installing %.0f", CFAbsoluteTimeGetCurrent()]);
    ins_batteryGuardBlocked = NO;
    ins_batteryGuardConfirm();
    INS_LOG("battery: 设置变更，重新尝试安装");
}

static void ins_batteryPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                                    const void *obj, CFDictionaryRef u) {
    (void)c; (void)o; (void)n; (void)obj; (void)u;
    dispatch_async(dispatch_get_main_queue(), ^{
        ins_reloadBatteryWarning();
        ins_batteryGuardRetry();
        ins_installBatteryHooks();
        if (!INSProcessIs(@"Preferences")) return;
        if (ins_batteryWarningOn()) ins_hideInVisibleAboutPages();
    });
}

__attribute__((constructor)) static void ins_batteryInitialize(void) {
    if (SBXIsGuardedFamily()) return;
    @autoreleasepool {
        BOOL isPreferences = INSProcessIs(@"Preferences");
        if (!isPreferences && !INSProcessIs(@"SpringBoard")) return;
        // 被跳过后仍然注册通知：用户在面板里改开关就能再试一次。
        BOOL allowed = !isPreferences || ins_batteryGuardAllows();
        if (allowed && isPreferences) ins_batteryGuardConfirm();
        ins_reloadBatteryWarning();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, ins_batteryPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        });
        // 设置启动阶段就要按开关过滤「重要电池信息」横幅与电池页，所以这里同步安装；
        // 每一项都经过签名校验，iOS 15 上签名不同的方法会被跳过而不是被错误调用。
        if (allowed) ins_installBatteryHooks();
        CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), NULL,
                                        ins_batteryBundleLoaded,
                                        (__bridge CFStringRef)NSBundleDidLoadNotification,
                                        NULL, CFNotificationSuspensionBehaviorCoalesce);
        INS_LOG("battery: hooks armed in %s", NSProcessInfo.processInfo.processName.UTF8String);
    }
}

#pragma mark - 设备朝下锁屏(FaceDownLock 1.1.5)
#pragma mark - 常量

static const double FDL_GRAVITY_THRESHOLD = 0.8;   // |z| 主导，设备接近水平
static const double FDL_SIDE_TOLERANCE    = 0.15;  // |y| 容差
static const NSTimeInterval FDL_MOTION_INTERVAL = 1.0 / 5.0;  // 5Hz：原 20Hz 常驻过频
static const NSInteger FDL_DOWN_STREAK_NEEDED = 2;  // 连续 N 帧朝下才挂延迟锁，滤抖动
static const NSTimeInterval FDL_LOCK_DELAY = 3.0;  // 朝下静置多久后锁屏
static const NSTimeInterval FDL_RELOCK_COOLDOWN = 6.0;  // 锁屏后冷却窗：窗内不再挂锁，防息屏/亮屏振荡
static const NSTimeInterval FDL_LOCKED_CHECK_INTERVAL = 1.0;  // 锁屏状态复查节流
// 静止门限（取宽松值防误杀静置）：角速度模长 rad/s、用户加速度模长 g。
// 走路摆动/乘车颠簸通常远超此值；桌面静置远低于此值。
static const double FDL_STILL_ROTATION_MAX = 0.25;
static const double FDL_STILL_ACCEL_MAX    = 0.08;

typedef NS_ENUM(NSInteger, FDLMotionType) {
    FDLMotionOther = 0,
    FDLMotionFaceUp,
    FDLMotionFaceDown,
};

#pragma mark - 状态

static CMMotionManager *fdl_motion;
static NSOperationQueue *fdl_motionQueue;
static dispatch_queue_t fdl_stateQueue;   // 串行队列，守护共享状态与待执行锁块
static FDLMotionType fdl_lastType = FDLMotionOther;  // state 队列守护，触发时复核姿态
static BOOL fdl_lockedThisEpisode = NO;
static dispatch_block_t fdl_pendingLock;
static NSTimeInterval fdl_lastLockTime = 0;   // 最近一次成功锁屏时间，用于冷却窗节流
static BOOL fdl_motionRunning = NO;           // 主线程守护：采样是否在跑

#pragma mark - 私有接口（运行时解析，不依赖私有头文件）

// 固定私有类指针缓存：避免重复字符串类查找。
static Class FDLSpringBoardClass(void) {
    static Class cls;
    if (!cls) cls = objc_getClass("SpringBoard");
    return cls;
}
static Class FDLLockScreenMgrClass(void) {
    static Class cls;
    if (!cls) cls = objc_getClass("SBLockScreenManager");
    return cls;
}

// sharedApplication 在 SpringBoard 进程内是同一单例，取一次缓存复用。
static id FDLSpringBoardInstance(void) {
    static id sb;
    if (!sb) {
        Class cls = FDLSpringBoardClass();
        if (cls) {
            sb = ((id (*)(Class, SEL))objc_msgSend)(cls, @selector(sharedApplication));
        }
    }
    return sb;
}

static BOOL FDLIsDeviceLocked(void) {
    @try {
        id sb = FDLSpringBoardInstance();
        if (sb && [sb respondsToSelector:@selector(isLocked)]) {
            return ((BOOL (*)(id, SEL))objc_msgSend)(sb, @selector(isLocked));
        }
        Class mgrCls = FDLLockScreenMgrClass();
        if (mgrCls) {
            id mgr = ((id (*)(Class, SEL))objc_msgSend)(mgrCls, @selector(sharedInstance));
            if (mgr && [mgr respondsToSelector:@selector(isUILocked)]) {
                return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, @selector(isUILocked));
            }
        }
    } @catch (__unused NSException *e) {}
    return NO;
}

// 返回是否成功下发锁屏动作；两条私有路径都缺选择器时返回 NO，调用方不记冷却/回合标记。
// 只在主线程调用（私有 SpringBoard 调用离主线程是未定义行为）。
static BOOL FDLLockDevice(void) {
    @try {
        // 主路径：模拟锁屏键按下（连同背光一起熄灭）。
        id sb = FDLSpringBoardInstance();
        if (sb && [sb respondsToSelector:@selector(_simulateLockButtonPress)]) {
            ((void (*)(id, SEL))objc_msgSend)(sb, @selector(_simulateLockButtonPress));
            return YES;
        }
        // 回退：锁 UI（不保证熄灭背光）。
        Class mgrCls = FDLLockScreenMgrClass();
        if (mgrCls) {
            id mgr = ((id (*)(Class, SEL))objc_msgSend)(mgrCls, @selector(sharedInstance));
            if (mgr && [mgr respondsToSelector:@selector(lockUIFromSource:withOptions:)]) {
                ((void (*)(id, SEL, NSUInteger, id))objc_msgSend)(
                    mgr, @selector(lockUIFromSource:withOptions:), 0, nil);
                return YES;
            }
        }
    } @catch (__unused NSException *e) {}
    return NO;
}

#pragma mark - 采样启停（主线程）

static void FDLHandleMotion(CMDeviceMotion *motion);

static void FDLStartMotionLocked(void) {
    if (fdl_motionRunning || !fdl_motion) return;
    if (!fdl_motion.deviceMotionAvailable) return;
    fdl_motionRunning = YES;
    [fdl_motion startDeviceMotionUpdatesToQueue:fdl_motionQueue
                                     withHandler:^(CMDeviceMotion *motion, NSError *error) {
        FDLHandleMotion(motion);
    }];
}

static void FDLStopMotionLocked(void) {
    if (!fdl_motionRunning) return;
    fdl_motionRunning = NO;
    [fdl_motion stopDeviceMotionUpdates];
}

// 锁屏暂停后 2 秒一拍复查：已解锁就恢复采样，仍锁着就再等一拍。
// 不依赖 Darwin 通知名，通知失效也不会让功能永久停摆。
static void FDLScheduleResumeCheck(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (fdl_motionRunning) return;
        if (FDLIsDeviceLocked()) {
            FDLScheduleResumeCheck();
        } else {
            FDLStartMotionLocked();
        }
    });
}

static void FDLPauseMotionForLock(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!fdl_motionRunning) return;
        FDLStopMotionLocked();
        FDLScheduleResumeCheck();
    });
}

#pragma mark - 延迟锁调度（state 队列判定，主线程执行）

// state 队列内调用：条件满足才挂延迟锁；冷却窗内则在窗后复查一次
// （仍朝下才挂），避免「进入朝下时正冷却、之后一直朝下却永不挂锁」。
static void FDLScheduleLock(void);
static void FDLTryScheduleLock(void) {
    if (!SBXBFOn(@"faceDownLockEnabled")) return;
    if (fdl_pendingLock || fdl_lockedThisEpisode) return;
    if (fdl_lastType != FDLMotionFaceDown) return;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (fdl_lastLockTime > 0 && now - fdl_lastLockTime < FDL_RELOCK_COOLDOWN) {
        NSTimeInterval wait = FDL_RELOCK_COOLDOWN - (now - fdl_lastLockTime) + 0.1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)),
                       fdl_stateQueue, ^{ FDLTryScheduleLock(); });
        return;
    }
    if (FDLIsDeviceLocked()) return;
    FDLScheduleLock();
}

static void FDLScheduleLock(void) {
    if (fdl_pendingLock) return;

    fdl_pendingLock = dispatch_block_create(0, ^{
        // 待执行块在主线程：先在 state 队列做判定（复核仍朝下、未锁、冷却），
        // 判定通过后锁屏动作在本线程（主线程）下发，不再 dispatch_sync 进
        // state 队列执行私有调用。
        __block BOOL shouldLock = NO;
        dispatch_sync(fdl_stateQueue, ^{
            fdl_pendingLock = nil;
            if (fdl_lastType != FDLMotionFaceDown) return;  // 已翻起，竞态下不误锁
            NSTimeInterval now = CFAbsoluteTimeGetCurrent();
            if (fdl_lastLockTime > 0 && now - fdl_lastLockTime < FDL_RELOCK_COOLDOWN) return;
            if (FDLIsDeviceLocked()) return;
            shouldLock = YES;
        });
        if (!shouldLock) return;
        if (!FDLLockDevice()) return;  // 两条路径都失败：不记冷却，允许下次朝下重试
        NSTimeInterval lockedAt = CFAbsoluteTimeGetCurrent();
        dispatch_async(fdl_stateQueue, ^{
            fdl_lockedThisEpisode = YES;
            fdl_lastLockTime = lockedAt;
        });
        FDLPauseMotionForLock();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(FDL_LOCK_DELAY * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), fdl_pendingLock);
}

static void FDLCancelPendingLock(void) {
    if (fdl_pendingLock) {
        dispatch_block_cancel(fdl_pendingLock);
        fdl_pendingLock = nil;
    }
}

#pragma mark - 姿态判定

// 静止判定：只看 gravity 时走路/乘车屏幕朝下保持 3 秒也会误锁，
// 故朝下还须角速度与用户加速度都低（真静置），移动中一律按 Other 处理，
// 从而走既有「离开朝下」路径取消待执行锁、静止后重新计数。
static BOOL FDLIsStill(CMDeviceMotion *motion) {
    CMRotationRate r = motion.rotationRate;
    CMAcceleration a = motion.userAcceleration;
    double rot = sqrt(r.x * r.x + r.y * r.y + r.z * r.z);
    double acc = sqrt(a.x * a.x + a.y * a.y + a.z * a.z);
    return rot <= FDL_STILL_ROTATION_MAX && acc <= FDL_STILL_ACCEL_MAX;
}

static FDLMotionType FDLClassify(CMDeviceMotion *motion) {
    double y = motion.gravity.y;
    double z = motion.gravity.z;

    if (fabs(y) <= FDL_SIDE_TOLERANCE && z >= FDL_GRAVITY_THRESHOLD && FDLIsStill(motion))
        return FDLMotionFaceDown;
    if (fabs(y) <= FDL_SIDE_TOLERANCE && z <= -FDL_GRAVITY_THRESHOLD) return FDLMotionFaceUp;
    return FDLMotionOther;
}

// 运动队列（串行）本地计数：只在姿态类别变化时投递 state 队列，
// 静止朝下/竖握期间每帧零投递、零 block 分配。
static void FDLHandleMotion(CMDeviceMotion *motion) {
    if (!motion) return;

    static FDLMotionType localLastType = FDLMotionOther;
    static NSInteger localDownStreak = 0;
    static BOOL localDownReported = NO;
    static NSTimeInterval localLastLockedCheck = 0;

    FDLMotionType type = FDLClassify(motion);

    // 锁屏/息屏暂停采样：1 秒节流复查一次锁屏状态（原每帧查）。
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (now - localLastLockedCheck >= FDL_LOCKED_CHECK_INTERVAL) {
        localLastLockedCheck = now;
        if (FDLIsDeviceLocked()) {
            localLastType = FDLMotionOther;
            localDownStreak = 0;
            localDownReported = NO;
            dispatch_async(fdl_stateQueue, ^{
                fdl_lastType = FDLMotionOther;
                FDLCancelPendingLock();
                fdl_lockedThisEpisode = NO;
            });
            FDLPauseMotionForLock();
            return;
        }
    }

    if (type == FDLMotionFaceDown) {
        localDownStreak++;
        if (localDownStreak >= FDL_DOWN_STREAK_NEEDED && !localDownReported) {
            localDownReported = YES;
            localLastType = type;
            dispatch_async(fdl_stateQueue, ^{
                fdl_lastType = FDLMotionFaceDown;
                FDLTryScheduleLock();
            });
        }
    } else if (localLastType != type || localDownReported) {
        // 离开朝下即取消待执行的延迟锁，并复位本回合标记：
        // 只要不再处于朝下姿态（含竖立/斜握 Other），就允许下次朝下重新判定，
        // 避免只在 FaceUp 复位导致第二次朝下被永久挡住、需注销才恢复。
        localLastType = type;
        localDownStreak = 0;
        localDownReported = NO;
        dispatch_async(fdl_stateQueue, ^{
            fdl_lastType = type;
            FDLCancelPendingLock();
            fdl_lockedThisEpisode = NO;
        });
    } else {
        localDownStreak = 0;
    }
}

#pragma mark - 启动

static void FDLStartMotion(void) {
    if (!SBXBFOn(@"faceDownLockEnabled")) return;
    @try {
        fdl_motion = [[CMMotionManager alloc] init];
        if (!fdl_motion || !fdl_motion.deviceMotionAvailable) return;

        fdl_motion.deviceMotionUpdateInterval = FDL_MOTION_INTERVAL;
        fdl_motionQueue = [[NSOperationQueue alloc] init];
        fdl_motionQueue.maxConcurrentOperationCount = 1;
        fdl_motionQueue.name = @"com.facedowntolock.motion";
        if (FDLIsDeviceLocked()) {
            FDLScheduleResumeCheck();
        } else {
            FDLStartMotionLocked();
        }
    } @catch (__unused NSException *e) {}
}

static void FDLInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fdl_stateQueue = dispatch_queue_create("com.facedowntolock.state", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        FDLStartMotion();
    });
}

// 开关热切换:开则启动采样(未建则建),关则停采样并取消待执行锁。
static void FDLPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                            const void *obj, CFDictionaryRef u) {
    (void)c; (void)o; (void)n; (void)obj; (void)u;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (SBXBFOn(@"faceDownLockEnabled")) {
            if (!fdl_motion) FDLStartMotion();
            else if (!fdl_motionRunning && !FDLIsDeviceLocked()) FDLStartMotionLocked();
        } else {
            FDLStopMotionLocked();
            dispatch_async(fdl_stateQueue, ^{
                FDLCancelPendingLock();
                fdl_lastType = FDLMotionOther;
                fdl_lockedThisEpisode = NO;
            });
        }
    });
}

__attribute__((constructor)) static void FDLInit(void) {
    if (SBXIsGuardedFamily()) return;
    if (![[NSBundle mainBundle].bundleIdentifier
            isEqualToString:@"com.apple.springboard"]) return;
    FDLInstall();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
        NULL, FDLPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
