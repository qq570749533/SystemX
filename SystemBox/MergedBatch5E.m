// Batch5E 并入实现:HideSerialNumber / LiquidSiri(简化版) / DynamicX。
// 接口:#import "MergedMore.h",导出 void MMInstallBatch5E(void),
// 幂等、无 ctor —— 须由宿主在 ctor/prefschanged/延迟重试时调用
// (同 Batch1-4 模式);私有类一律 objc_getClass 动态查找,禁止直接
// 引用私有类符号;非 UIKit 框架不硬链(IOKit/BluetoothManager 等
// 用 dlopen + dlsym / objc_getClass)。签名按真实类型声明(标量/
// 结构体禁止写 id)。
//
// 开关全部默认关(MMOnDefaultOff,缺键=关):
//   hideSerialEnabled / hideSerialActivation / hideSerialHideAll
//   liquidSiriEnabled
//   dynamicX{Orientation,Download,Bluetooth,Flashlight,Notification,
//            Temperature,LowPower,FPS}Enabled
// 文本偏好(hsDeviceName 等)自读 com.systembox 域/文件,不走
// MMNumber(那是数值);读法仿 MergedMore MMReloadGates:jbroot 文件
// 优先、CFPreferences 域覆盖补齐,1 秒缓存防 cellForRow 反复读盘。
//
// 宿主接入前提(本文件不改其它文件,见交付报告):
//  1. 构建文件列表加入 MergedBatch5E.m;MergedMore 的
//     MMCallOptionalInstalls / ctor 需调用 MMInstallBatch5E()。
//  2. SystemBox.plist Filter 需含 com.apple.SiriViewService
//     (approx bundle id;本文件另按可执行文件名兜底识别),
//     否则 LiquidSiri 在 Siri 进程不加载(SpringBoard 侧仍可装)。
//  3. 设置页需提供上述开关与 hs* 文本键,默认关/缺省不替换。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <spawn.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <math.h>
#import "MergedMore.h"

void MMInstallBatch5E(void);

#pragma mark - 开关 / 文本偏好键

static NSString *const kMM5EHideSerial = @"hideSerialEnabled";
static NSString *const kMM5EHideSerialActivation = @"hideSerialActivation";
static NSString *const kMM5EHideSerialHideAll = @"hideSerialHideAll";
static NSString *const kMM5ELiquidSiri = @"liquidSiriEnabled";

#pragma mark - 通用工具

// 返回类型校验:通用 getter 只认真实返回类型,标量/结构体返回值
// 绝不当 id 读(ARC 会 retain/autorelease 伪对象,pool pop 时崩)。
static char MM5EReturnType(id obj, SEL sel) {
    if (!obj || !sel) return 0;
    Method m = class_getInstanceMethod(object_getClass(obj), sel);
    const char *enc = m ? method_getTypeEncoding(m) : NULL;
    if (!enc) return 0;
    while (*enc == 'r' || *enc == 'n' || *enc == 'N' || *enc == 'o' ||
           *enc == 'O' || *enc == 'R' || *enc == 'V')
        enc++;
    return *enc;
}
static BOOL MM5EReturnsObject(id obj, SEL sel) {
    return MM5EReturnType(obj, sel) == '@';
}
static BOOL MM5EReturnsBool(id obj, SEL sel) {
    char t = MM5EReturnType(obj, sel);
    return t == 'B' || t == 'c';
}
static id MM5EMsg(id obj, SEL sel) {
    return MM5EReturnsObject(obj, sel)
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL MM5EMsgBool(id obj, SEL sel) {
    return MM5EReturnsBool(obj, sel)
        ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}
// 依次试 sharedInstance/sharedManager/defaultManager/sharedController
// 等常见单例入口(approx,私有类单例名不一)。
static id MM5EShared(Class cls) {
    if (!cls) return nil;
    for (NSString *name in @[@"sharedInstance", @"sharedManager",
                             @"defaultManager", @"sharedController",
                             @"sharedViewController", @"defaultWorkspace",
                             @"sharedWorkspace", @"sharedApplication"]) {
        SEL sel = NSSelectorFromString(name);
        if (MM5EReturnsObject(cls, sel)) {
            id obj = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
            if (obj) return obj;
        }
    }
    return nil;
}
static id MM5EIvar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return nil;
    // 类型校验:只读对象型 ivar(@ 开头),标量/结构体误读会把
    // 原始值当指针 retain 直接崩。
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') return nil;
    return object_getIvar(obj, ivar);
}
// 方法 type encoding 解析:跳过限定符/偏移,逐个取类型 token
// (结构体/联合体整段取)。返回 token 数组,首个为返回类型,
// 其后依次 self/_cmd/显式参数;解析失败返回 nil。
static NSArray<NSString *> *MM5EEncodingTokens(const char *enc) {
    if (!enc) return nil;
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    const char *p = enc;
    while (*p) {
        while (*p == 'r' || *p == 'n' || *p == 'N' || *p == 'o' ||
               *p == 'O' || *p == 'R' || *p == 'V' || *p == 'A')
            p++;
        if (!*p) break;
        const char *start = p;
        if (*p == '{' || *p == '(') {
            char open = *p, close = (*p == '{') ? '}' : ')';
            int depth = 0;
            while (*p) {
                if (*p == open) depth++;
                else if (*p == close && --depth == 0) { p++; break; }
                p++;
            }
            if (depth != 0) return nil;
        } else if (*p == '@' && p[1] == '"') {
            p += 2;
            while (*p && *p != '"') p++;
            if (*p == '"') p++;
            [tokens addObject:@"@"];
            while (*p >= '0' && *p <= '9') p++;
            continue;
        } else if (*p == '@' && p[1] == '?') {
            p += 2;
        } else if (*p == '^') {
            p++;
            if (*p == '{' || *p == '(') {
                char open = *p, close = (*p == '{') ? '}' : ')';
                int depth = 0;
                while (*p) {
                    if (*p == open) depth++;
                    else if (*p == close && --depth == 0) { p++; break; }
                    p++;
                }
                if (depth != 0) return nil;
            } else if (*p) {
                p++;
            }
        } else {
            p++;
        }
        [tokens addObject:[[NSString alloc]
            initWithBytes:start length:(NSUInteger)(p - start)
                 encoding:NSUTF8StringEncoding]];
        while (*p >= '0' && *p <= '9') p++;
    }
    return tokens.count >= 3 ? tokens : nil;
}
// 完整签名校验:expected[0]=返回类型,其后为显式参数类型
// (self/_cmd 由本函数补 @/:);BOOL 接受 B/c 两种编码。
static BOOL MM5ESignatureMatches(Class cls, SEL sel,
                                 NSArray<NSString *> *expected) {
    if (!cls || !sel || !expected.count) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    NSArray<NSString *> *tokens =
        MM5EEncodingTokens(method_getTypeEncoding(m));
    if (tokens.count != expected.count + 2) return NO;
    if (![tokens[1] isEqualToString:@"@"] ||
        ![tokens[2] isEqualToString:@":"])
        return NO;
    for (NSUInteger i = 0; i < expected.count; i++) {
        NSString *want = expected[i];
        NSString *got = tokens[i == 0 ? 0 : i + 2];
        if ([want isEqualToString:@"B"] &&
            ([got isEqualToString:@"B"] || [got isEqualToString:@"c"]))
            continue;
        if ([want isEqualToString:@"@"] &&
            [got hasPrefix:@"@"])
            continue;
        if (![got isEqualToString:want]) return NO;
    }
    return YES;
}

// 当前 jbroot 前缀(dladdr 推导,同 MergedMore/Batch4 写法),无则 nil。
static NSString *MM5EJBRoot(void) {
    Dl_info info;
    if (!dladdr((void *)MMInstallBatch5E, &info) || !info.dli_fname)
        return nil;
    NSString *imagePath = @(info.dli_fname);
    NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
    if (marker.location == NSNotFound) return nil;
    NSRange rest = NSMakeRange(marker.location + 1,
        imagePath.length - marker.location - 1);
    NSRange slash = [imagePath rangeOfString:@"/" options:0 range:rest];
    if (slash.location == NSNotFound) return nil;
    return [imagePath substringToIndex:slash.location];
}
// posix 路径候选:jbroot 前缀、/var/jb、原路径。
static NSArray<NSString *> *MM5EPathCandidates(NSString *posixPath) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *jbroot = MM5EJBRoot();
    if (jbroot) [out addObject:[jbroot stringByAppendingString:posixPath]];
    [out addObject:[@"/var/jb" stringByAppendingString:posixPath]];
    [out addObject:posixPath];
    return out;
}
static NSString *MM5EExistingPath(NSString *posixPath) {
    for (NSString *path in MM5EPathCandidates(posixPath))
        if (access(path.UTF8String, F_OK) == 0) return path;
    return nil;
}
static void MM5ESpawn(NSString *posixPath, NSArray<NSString *> *args) {
    NSString *path = MM5EExistingPath(posixPath);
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

// 文本偏好快照:文件(jbroot 优先)+ CFPreferences 域覆盖,1 秒缓存。
// 只在主线程调用(cellForRow/hook 均主线程),无需加锁;跨线程调用
// 时缓存读写竞态最坏读到旧快照,可接受(approx)。
static NSDictionary *mm5ePrefsCache;
static NSTimeInterval mm5ePrefsCacheTime;
static NSDictionary *MM5EPrefs(void) {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (mm5ePrefsCache && now - mm5ePrefsCacheTime < 1.0)
        return mm5ePrefsCache;
    NSString *plistPath =
        @"/var/mobile/Library/Preferences/com.systembox.plist";
    NSDictionary *dict = nil;
    NSMutableArray<NSString *> *paths =
        [MM5EPathCandidates(plistPath) mutableCopy];
    NSArray *entries = [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application"
                            error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in entries) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [paths addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry]
            stringByAppendingString:plistPath]];
    }
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([d isKindOfClass:[NSDictionary class]]) { dict = d; break; }
    }
    // CFPreferences 域覆盖文件(同 MergedMore CI176 结论:域是最新值)。
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    CFArrayRef domainKeys = CFPreferencesCopyKeyList(
        CFSTR("com.systembox"), kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost);
    if (domainKeys) {
        NSDictionary *domain = CFBridgingRelease(CFPreferencesCopyMultiple(
            domainKeys, CFSTR("com.systembox"), kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost));
        CFRelease(domainKeys);
        if ([domain isKindOfClass:[NSDictionary class]] && domain.count) {
            NSMutableDictionary *merged =
                dict ? [dict mutableCopy] : [NSMutableDictionary dictionary];
            [merged addEntriesFromDictionary:domain];
            dict = merged;
        }
    }
    mm5ePrefsCache = dict ?: @{};
    mm5ePrefsCacheTime = now;
    return mm5ePrefsCache;
}
// 文本键:缺键/空串/非字符串返回 nil(调用方据此"缺省不替换");
// NSNumber 转字符串容错(设置页误存数值时仍显示)。
static NSString *MM5EText(NSString *key) {
    id v = MM5EPrefs()[key];
    if ([v isKindOfClass:[NSNumber class]]) v = [v stringValue];
    if (![v isKindOfClass:[NSString class]]) return nil;
    return ((NSString *)v).length ? v : nil;
}

#pragma mark - 1. HideSerialNumber(仅 Preferences)
// PSGAboutController tableView:cellForRowAtIndexPath: 按
// specifier.identifier 精确表替换 detail(无关键词/归一化兜底,
// 表外 identifier 一律不替换,防误伤);BatteryHealthUIController
// 最大容量;PSGSWVersionDetailCell 标题/摘要只钩 getter;
// PSGResetOrEraseListController fullErase 行 tap 手势 +
// PSGResetPrefChildViewController deviceFullErase: 拦截弹菜单。

static IMP mm5eOrigAboutCell;
static IMP mm5eOrigBatteryCell;
static IMP mm5eOrigResetCell;
static IMP mm5eOrigEraseListCell;
static IMP mm5eOrigDeviceFullErase;
static IMP mm5eOrigSWTitleGetter;
static IMP mm5eOrigSWSummaryGetter;

// 精确 identifier -> hs 文本键全表(大小写/标点敏感,逐字匹配;
// 无归一化、无关键词兜底,表外不替换)。双卡机型蜂窝项带
// .1/.2 后缀分别成行,两行同键。WARRANTY_DESCRIPTION 为
// 保修行(text=hsWarrantyTxt/detail=hsWarrantyDate 双替换,
// 由调用方特判),表中映射到 hsWarrantyDate 仅作占位识别。
static NSDictionary<NSString *, NSString *> *MM5EAboutTable(void) {
    static NSDictionary *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{
            @"NAME_CELL_ID": @"hsDeviceName",
            @"SOFTWARE_VERSION": @"hsSoftware",
            @"ProductModel": @"hsModelName",
            @"MODEL_NUMBER": @"hsModelNum",
            @"PartNumber": @"hsModelNum",
            @"SerialNumber": @"hsSerialNum",
            @"WARRANTY_DESCRIPTION": @"hsWarrantyDate",
            @"NETWORK.1": @"hsNetwork", @"NETWORK.2": @"hsNetwork",
            @"SONGS": @"hsSongs",
            @"VIDEOS": @"hsVideos",
            @"PHOTOS": @"hsPhotos",
            @"APPLICATIONS": @"hsApps",
            @"CAPACITY": @"hsCapacity",
            @"AVAILABLE": @"hsAvailable",
            @"CARRIER_VERSION.1": @"hsCarrier",
            @"CARRIER_VERSION.2": @"hsCarrier",
            @"MACAddress": @"hsWifi",
            @"BluetoothAddress": @"hsBluetooth",
            @"IMEI.1": @"hsIMEI", @"IMEI.2": @"hsIMEI",
            @"ICCID.1": @"hsICCID", @"ICCID.2": @"hsICCID",
            @"MEID": @"hsMEID",
            @"ModemFirmware": @"hsModem",
            @"EID": @"hsEID",
            @"CARRIER_LOCK": @"hsCarrierLock",
        };
    });
    return table;
}
static NSString *MM5EAboutKeyForIdentifier(NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]]) return nil;
    return MM5EAboutTable()[identifier];
}
// 取 cell 对应 specifier:PSTableCell.specifier 优先,其次控制器
// specifierAtIndexPath:(PSListController 私有,动态调用)。
static id MM5ESpecifierForCell(id controller, UITableViewCell *cell,
                                NSIndexPath *indexPath) {
    id specifier = MM5EMsg(cell, NSSelectorFromString(@"specifier"));
    if (specifier) return specifier;
    SEL sel = NSSelectorFromString(@"specifierAtIndexPath:");
    if (controller && [controller respondsToSelector:sel])
        return ((id (*)(id, SEL, id))objc_msgSend)(controller, sel,
                                                   indexPath);
    return nil;
}
static NSString *MM5ESpecifierIdentifier(id specifier) {
    id identifier = MM5EMsg(specifier, @selector(identifier));
    return [identifier isKindOfClass:[NSString class]] ? identifier : nil;
}

static UITableViewCell *MM5EAboutCell(id self, SEL _cmd,
                                      UITableView *tableView,
                                      NSIndexPath *indexPath) {
    UITableViewCell *cell = mm5eOrigAboutCell
        ? ((UITableViewCell * (*)(id, SEL, id, id))mm5eOrigAboutCell)(
              self, _cmd, tableView, indexPath)
        : nil;
    if (!cell || !MMOnDefaultOff(kMM5EHideSerial)) return cell;
    id specifier = MM5ESpecifierForCell(self, cell, indexPath);
    NSString *identifier = MM5ESpecifierIdentifier(specifier);
    BOOL hideAll = MMOnDefaultOff(kMM5EHideSerialHideAll);
    if ([identifier isEqualToString:@"WARRANTY_DESCRIPTION"]) {
        // WARRANTY_DESCRIPTION:text=hsWarrantyTxt,detail=hsWarrantyDate,
        // 各自缺省不替换;hideAll 全空格。
        if (hideAll) {
            cell.textLabel.text = @" ";
            cell.detailTextLabel.text = @" ";
        } else {
            NSString *text = MM5EText(@"hsWarrantyTxt");
            NSString *detail = MM5EText(@"hsWarrantyDate");
            if (text) cell.textLabel.text = text;
            if (detail) cell.detailTextLabel.text = detail;
        }
        return cell;
    }
    NSString *key = MM5EAboutKeyForIdentifier(identifier);
    if (!key) return cell;
    if (hideAll) {
        cell.detailTextLabel.text = @" ";
    } else {
        NSString *value = MM5EText(key);
        if (value) cell.detailTextLabel.text = value; // 缺省不替换
    }
    return cell;
}

static UITableViewCell *MM5EBatteryCell(id self, SEL _cmd,
                                        UITableView *tableView,
                                        NSIndexPath *indexPath) {
    UITableViewCell *cell = mm5eOrigBatteryCell
        ? ((UITableViewCell * (*)(id, SEL, id, id))mm5eOrigBatteryCell)(
              self, _cmd, tableView, indexPath)
        : nil;
    if (!cell || !MMOnDefaultOff(kMM5EHideSerial)) return cell;
    // 最大容量行:精确 identifier 表,或标题逐字相等(无关键词)。
    id specifier = MM5ESpecifierForCell(self, cell, indexPath);
    NSString *identifier = MM5ESpecifierIdentifier(specifier);
    NSString *title = cell.textLabel.text ?: @"";
    static NSSet<NSString *> *maxIDs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        maxIDs = [NSSet setWithArray:@[
            @"MAXIMUM_CAPACITY", @"MaximumCapacity",
            @"BATTERY_HEALTH_MAXIMUM_CAPACITY",
            @"BatteryHealthMaximumCapacity",
        ]];
    });
    BOOL isMax = identifier && [maxIDs containsObject:identifier];
    if (!isMax)
        isMax = [title isEqualToString:@"最大容量"] ||
                [title isEqualToString:@"Maximum Capacity"];
    if (!isMax) return cell;
    if (MMOnDefaultOff(kMM5EHideSerialHideAll)) {
        cell.detailTextLabel.text = @" ";
        return cell;
    }
    NSString *value = MM5EText(@"hsBattery");
    if (value) {
        cell.detailTextLabel.text =
            [value hasSuffix:@"%"] ? value
                                   : [value stringByAppendingString:@"%"];
    }
    return cell;
}

// PSGSWVersionDetailCell:titleLabelString=hsVersion,
// releaseNotesSummaryString=hsSummary。只钩 getter(不钩 setter:
// setter 拦截会把替换值写回存储,关开关后仍残留假值;getter
// 替换不落盘,关开关即恢复原值)。
static NSString *MM5ESWTitleGetter(id self, SEL _cmd) {
    if (MMOnDefaultOff(kMM5EHideSerial)) {
        NSString *replacement = MM5EText(@"hsVersion");
        if (replacement) return replacement;
    }
    return mm5eOrigSWTitleGetter
        ? ((NSString * (*)(id, SEL))mm5eOrigSWTitleGetter)(self, _cmd)
        : nil;
}
static NSString *MM5ESWSummaryGetter(id self, SEL _cmd) {
    if (MMOnDefaultOff(kMM5EHideSerial)) {
        NSString *replacement = MM5EText(@"hsSummary");
        if (replacement) return replacement;
    }
    return mm5eOrigSWSummaryGetter
        ? ((NSString * (*)(id, SEL))mm5eOrigSWSummaryGetter)(self, _cmd)
        : nil;
}

// 抹掉入口:PSGResetOrEraseListController 的 fullErase 行加 tap
// 手势(cancelsTouchesInView 吞掉行选中,防与原抹掉确认双弹),
// PSGResetPrefChildViewController deviceFullErase: 拦截兜底
// (手势未装上/程序化触发时仍弹菜单不真抹)。两类入口都弹
// actionSheet 标题「隐藏序列号」带 message:activation 开时有
// 「进入激活模式」(删 purplebuddy plist + 用户空间重启),恒有
// 「用户空间重启」/「取消」。
static void MM5EUserspaceReboot(void) {
    // launchctl 候选路径:jbroot / /var/jb / /usr/bin / /bin。
    for (NSString *posix in @[@"/usr/bin/launchctl", @"/bin/launchctl"]) {
        if (MM5EExistingPath(posix)) {
            MM5ESpawn(posix, @[@"launchctl", @"reboot", @"userspace"]);
            return;
        }
    }
}
static void MM5EEnterActivation(void) {
    // 删 purplebuddy plist(候选路径 approx:mobile 偏好域为主,
    // jbroot 前缀与 /private 前缀兜底),再用户空间重启进激活。
    NSArray<NSString *> *posixPaths = @[
        @"/var/mobile/Library/Preferences/com.apple.purplebuddy.plist",
        @"/private/var/mobile/Library/Preferences/"
            @"com.apple.purplebuddy.plist",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *posix in posixPaths)
        for (NSString *path in MM5EPathCandidates(posix))
            [fm removeItemAtPath:path error:nil];
    MM5EUserspaceReboot();
}
static void MM5EShowHideSerialSheet(UIViewController *presenter,
                                    UIView *sourceView) {
    if (!presenter) return;
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:@"隐藏序列号"
                         message:@"抹掉入口已被隐藏序列号接管，"
                                  @"选择要执行的操作。"
                  preferredStyle:UIAlertControllerStyleActionSheet];
    if (MMOnDefaultOff(kMM5EHideSerialActivation)) {
        [sheet addAction:[UIAlertAction
            actionWithTitle:@"进入激活模式"
                      style:UIAlertActionStyleDestructive
                    handler:^(UIAlertAction *action) {
                        MM5EEnterActivation();
                    }]];
    }
    [sheet addAction:[UIAlertAction
        actionWithTitle:@"用户空间重启"
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) {
                    MM5EUserspaceReboot();
                }]];
    [sheet addAction:[UIAlertAction
        actionWithTitle:@"取消"
                  style:UIAlertActionStyleCancel
                handler:nil]];
    // iPad popover 锚点,防崩。
    UIPopoverPresentationController *popover =
        sheet.popoverPresentationController;
    if (popover) {
        popover.sourceView = sourceView ?: presenter.view;
        popover.sourceRect = sourceView ? sourceView.bounds
                                        : presenter.view.bounds;
    }
    [presenter presentViewController:sheet animated:YES completion:nil];
}
static char kMM5EFullEraseGestureKey;
static void MM5EFullEraseGesture(id self, SEL _cmd,
                                 UITapGestureRecognizer *gesture) {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (!MMOnDefaultOff(kMM5EHideSerial)) return;
    MM5EShowHideSerialSheet((UIViewController *)self, gesture.view);
}
static BOOL MM5EIsFullEraseRow(id controller, UITableViewCell *cell,
                               NSIndexPath *indexPath) {
    id specifier = MM5ESpecifierForCell(controller, cell, indexPath);
    // 精确 identifier(与 keepmyjb 移除项同名),无标题关键词兜底。
    return [MM5ESpecifierIdentifier(specifier)
        isEqualToString:@"fullErase"];
}
static UITableViewCell *MM5EAttachFullEraseTap(
    id controller, UITableViewCell *cell, NSIndexPath *indexPath) {
    if (!cell) return cell;
    if (!MMOnDefaultOff(kMM5EHideSerial) ||
        !MM5EIsFullEraseRow(controller, cell, indexPath)) {
        // cell 复用给其它行/关开关:摘掉旧手势防串行弹窗
        UIGestureRecognizer *old =
            objc_getAssociatedObject(cell, &kMM5EFullEraseGestureKey);
        if (old) {
            [cell removeGestureRecognizer:old];
            objc_setAssociatedObject(cell, &kMM5EFullEraseGestureKey,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return cell;
    }
    if (objc_getAssociatedObject(cell, &kMM5EFullEraseGestureKey))
        return cell; // 已加过,防 cell 复用叠加手势
    UITapGestureRecognizer *gesture = [[UITapGestureRecognizer alloc]
        initWithTarget:controller
                action:@selector(mm5e_fullEraseGesture:)];
    gesture.cancelsTouchesInView = YES; // 吞选中,防双弹抹掉确认
    [cell addGestureRecognizer:gesture];
    objc_setAssociatedObject(cell, &kMM5EFullEraseGestureKey, gesture,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return cell;
}
static UITableViewCell *MM5EResetCell(id self, SEL _cmd,
                                      UITableView *tableView,
                                      NSIndexPath *indexPath) {
    UITableViewCell *cell = mm5eOrigResetCell
        ? ((UITableViewCell * (*)(id, SEL, id, id))mm5eOrigResetCell)(
              self, _cmd, tableView, indexPath)
        : nil;
    return MM5EAttachFullEraseTap(self, cell, indexPath);
}
static UITableViewCell *MM5EEraseListCell(id self, SEL _cmd,
                                          UITableView *tableView,
                                          NSIndexPath *indexPath) {
    UITableViewCell *cell = mm5eOrigEraseListCell
        ? ((UITableViewCell * (*)(id, SEL, id, id))mm5eOrigEraseListCell)(
              self, _cmd, tableView, indexPath)
        : nil;
    return MM5EAttachFullEraseTap(self, cell, indexPath);
}
// PSGResetPrefChildViewController deviceFullErase:(签名
// v@:@,装前校验):开启时拦截弹菜单,不走原抹掉流程;关闭走原逻辑。
static void MM5EDeviceFullErase(id self, SEL _cmd, id specifier) {
    if (MMOnDefaultOff(kMM5EHideSerial)) {
        MM5EShowHideSerialSheet((UIViewController *)self, nil);
        return;
    }
    if (mm5eOrigDeviceFullErase)
        ((void (*)(id, SEL, id))mm5eOrigDeviceFullErase)(self, _cmd,
                                                         specifier);
}

static void MM5EInstallHideSerial(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.Preferences"]) return;
    // Battery 段类在 PreferenceBundle 里晚加载:监听 bundle 加载
    // 补装(只注册一次;通知到达时整段重试,各 swizzle 幂等)。
    static dispatch_once_t bundleOnce;
    dispatch_once(&bundleOnce, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MM5EInstallHideSerial();
                    }];
    });
    Class about = objc_getClass("PSGAboutController");
    if (about)
        MMSwizzle(about,
                  @selector(tableView:cellForRowAtIndexPath:),
                  (IMP)MM5EAboutCell, &mm5eOrigAboutCell);
    Class battery = objc_getClass("BatteryHealthUIController");
    if (battery)
        MMSwizzle(battery,
                  @selector(tableView:cellForRowAtIndexPath:),
                  (IMP)MM5EBatteryCell, &mm5eOrigBatteryCell);
    Class swCell = objc_getClass("PSGSWVersionDetailCell");
    if (swCell) {
        // 只钩 getter,不钩 setter(见上方说明)。
        if (MM5ESignatureMatches(swCell,
                NSSelectorFromString(@"titleLabelString"), @[@"@"]))
            MMSwizzle(swCell, NSSelectorFromString(@"titleLabelString"),
                      (IMP)MM5ESWTitleGetter, &mm5eOrigSWTitleGetter);
        if (MM5ESignatureMatches(swCell,
                NSSelectorFromString(@"releaseNotesSummaryString"),
                @[@"@"]))
            MMSwizzle(swCell,
                      NSSelectorFromString(@"releaseNotesSummaryString"),
                      (IMP)MM5ESWSummaryGetter,
                      &mm5eOrigSWSummaryGetter);
    }
    Class reset = objc_getClass("PSGResetPrefController");
    if (reset) {
        MMAddMethod(reset, @selector(mm5e_fullEraseGesture:),
                    (IMP)MM5EFullEraseGesture, "v@:@");
        MMSwizzle(reset,
                  @selector(tableView:cellForRowAtIndexPath:),
                  (IMP)MM5EResetCell, &mm5eOrigResetCell);
    }
    // iOS16 抹掉列表页:fullErase 行 tap 手势在此类 cell 上。
    Class eraseList = objc_getClass("PSGResetOrEraseListController");
    if (eraseList) {
        MMAddMethod(eraseList, @selector(mm5e_fullEraseGesture:),
                    (IMP)MM5EFullEraseGesture, "v@:@");
        MMSwizzle(eraseList,
                  @selector(tableView:cellForRowAtIndexPath:),
                  (IMP)MM5EEraseListCell, &mm5eOrigEraseListCell);
    }
    // 真正执行抹掉的 deviceFullErase: 在 Child 类上拦截。
    Class resetChild = objc_getClass("PSGResetPrefChildViewController");
    if (resetChild &&
        MM5ESignatureMatches(resetChild,
            NSSelectorFromString(@"deviceFullErase:"), @[@"v", @"@"]))
        MMSwizzle(resetChild, NSSelectorFromString(@"deviceFullErase:"),
                  (IMP)MM5EDeviceFullErase, &mm5eOrigDeviceFullErase);
    // 私有类可能晚加载:未装上的段靠 bundle 监听 + 宿主延迟重试
    // MMInstallBatch5E 补装(MMSwizzle 幂等,重复调用无副作用)。
}

#pragma mark - 2. LiquidSiri(简化版,SpringBoard + SiriViewService)
// 简化版注明:原版液态 Siri 的完整流体/折射效果未复刻;此处只在
// SiriUIBackgroundBlurViewController viewDidAppear: 时叠加全屏边缘
// 发光(边框渐变 layer + 脉冲动画),保留原生球不改;viewWillDisappear
// 移除。SUICOrbView setPowerLevel: 存电平调发光强度,装前按
// type encoding 校验参数型:f 走 float IMP、d 走 double IMP,
// 其它编码不装(防标量 ABI 错位)。进程分流:SpringBoard 侧
// Siri 界面类在 SystemUI 框架,SiriViewService 侧在 SiriUI/
// SiriUICore 框架,按进程 dlopen 对应框架后再取类;框架晚加载
// 靠 bundle 监听补装。发光视图不拦截触摸。

static IMP mm5eOrigSiriDidAppear;
static IMP mm5eOrigSiriWillDisappear;
static IMP mm5eOrigOrbSetPowerLevel;
static char kMM5EGlowViewKey;
static __weak UIView *mm5eActiveGlowView; // 当前发光视图(单 Siri 界面)
static float mm5eOrbPowerLevel;           // 最近电平 0-1

static NSArray<UIColor *> *MM5EGlowColors(void) {
    // 液态边缘常用色:青/蓝/紫/粉(approx,非原版取色)。
    return @[
        [UIColor colorWithRed:0.20 green:0.85 blue:1.00 alpha:1.0],
        [UIColor colorWithRed:0.25 green:0.45 blue:1.00 alpha:1.0],
        [UIColor colorWithRed:0.65 green:0.30 blue:1.00 alpha:1.0],
        [UIColor colorWithRed:1.00 green:0.35 blue:0.75 alpha:1.0],
        [UIColor colorWithRed:0.20 green:0.85 blue:1.00 alpha:1.0],
    ];
}
// 按电平调强度:基础 0.45 + 电平*0.55,作用于渐变层 opacity 与
// 外发光 shadowOpacity;脉冲动画在其上叠加(动画值优先于 model)。
static void MM5EApplyGlowIntensity(UIView *glow) {
    if (!glow) return;
    CGFloat level = MAX(0.0, MIN(1.0, (CGFloat)mm5eOrbPowerLevel));
    CGFloat intensity = 0.45 + level * 0.55;
    for (CALayer *layer in glow.layer.sublayers) {
        layer.opacity = (float)intensity;
        layer.shadowOpacity = (float)(0.35 + level * 0.65);
    }
}
static UIView *MM5EMakeGlowView(CGRect frame) {
    UIView *glow = [[UIView alloc] initWithFrame:frame];
    glow.userInteractionEnabled = NO;
    glow.backgroundColor = [UIColor clearColor];
    glow.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // 两层边框:内层细亮线 + 外层宽柔光,均为渐变 + 圆角矩形
    // 描边 mask;frame 变化时靠 autoresizing + 下方 layout 兜底
    // (approx:旋转后 mask 路径不重算,靠 viewDidAppear 重建)。
    struct { CGFloat lineWidth; CGFloat inset; CGFloat corner; } specs[2] = {
        { 6.0, 3.0, 48.0 },   // 内层
        { 18.0, 9.0, 54.0 },  // 外层柔光
    };
    for (int i = 0; i < 2; i++) {
        CAGradientLayer *gradient = [CAGradientLayer layer];
        gradient.frame = glow.bounds;
        NSMutableArray *cgColors = [NSMutableArray array];
        for (UIColor *color in MM5EGlowColors())
            [cgColors addObject:(id)color.CGColor];
        gradient.colors = cgColors;
        gradient.startPoint = CGPointMake(0.0, 0.0);
        gradient.endPoint = CGPointMake(1.0, 1.0);
        CAShapeLayer *mask = [CAShapeLayer layer];
        mask.frame = glow.bounds;
        CGRect rect = CGRectInset(glow.bounds, specs[i].inset,
                                  specs[i].inset);
        mask.path = [UIBezierPath bezierPathWithRoundedRect:rect
                                               cornerRadius:specs[i].corner]
                        .CGPath;
        mask.fillColor = [UIColor clearColor].CGColor;
        mask.strokeColor = [UIColor whiteColor].CGColor;
        mask.lineWidth = specs[i].lineWidth;
        gradient.mask = mask;
        gradient.shadowColor =
            [UIColor colorWithRed:0.45 green:0.40 blue:1.00 alpha:1.0]
                .CGColor;
        gradient.shadowRadius = i == 0 ? 12.0 : 24.0;
        gradient.shadowOffset = CGSizeZero;
        [glow.layer addSublayer:gradient];
        // 脉冲:opacity 呼吸 + 渐变方向缓慢流动(approx)。
        CABasicAnimation *pulse =
            [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @0.55;
        pulse.toValue = @1.0;
        pulse.duration = 1.6;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        pulse.timingFunction = [CAMediaTimingFunction
            functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [gradient addAnimation:pulse forKey:@"mm5ePulse"];
        CABasicAnimation *flow =
            [CABasicAnimation animationWithKeyPath:@"locations"];
        flow.fromValue = @[@0.0, @0.25, @0.5, @0.75, @1.0];
        flow.toValue = @[@0.2, @0.45, @0.7, @0.95, @1.0];
        flow.duration = 3.2;
        flow.autoreverses = YES;
        flow.repeatCount = HUGE_VALF;
        [gradient addAnimation:flow forKey:@"mm5eFlow"];
    }
    MM5EApplyGlowIntensity(glow);
    return glow;
}
static void MM5ERemoveGlow(UIViewController *vc) {
    UIView *glow = objc_getAssociatedObject(vc, &kMM5EGlowViewKey);
    [glow removeFromSuperview];
    objc_setAssociatedObject(vc, &kMM5EGlowViewKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (mm5eActiveGlowView == glow) mm5eActiveGlowView = nil;
}
static void MM5ESiriDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5eOrigSiriDidAppear)
        ((void (*)(id, SEL, BOOL))mm5eOrigSiriDidAppear)(self, _cmd,
                                                         animated);
    UIViewController *vc = (UIViewController *)self;
    if (!MMOnDefaultOff(kMM5ELiquidSiri)) {
        MM5ERemoveGlow(vc); // 热关:立即拆除
        return;
    }
    UIView *existing = objc_getAssociatedObject(vc, &kMM5EGlowViewKey);
    if (existing && existing.superview == vc.view) {
        MM5EApplyGlowIntensity(existing);
        mm5eActiveGlowView = existing;
        return;
    }
    UIView *glow = MM5EMakeGlowView(vc.view.bounds);
    [vc.view addSubview:glow];
    objc_setAssociatedObject(vc, &kMM5EGlowViewKey, glow,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    mm5eActiveGlowView = glow;
}
static void MM5ESiriWillDisappear(id self, SEL _cmd, BOOL animated) {
    MM5ERemoveGlow((UIViewController *)self);
    if (mm5eOrigSiriWillDisappear)
        ((void (*)(id, SEL, BOOL))mm5eOrigSiriWillDisappear)(self, _cmd,
                                                             animated);
}
static void MM5EOrbApplyLevel(double level) {
    if (!MMOnDefaultOff(kMM5ELiquidSiri)) return;
    // 电平量纲 approx:>1 时按百分比粗归一,钳制 0-1。
    double normalized = level;
    if (normalized > 1.0 && normalized <= 100.0) normalized /= 100.0;
    mm5eOrbPowerLevel = (float)MAX(0.0, MIN(1.0, normalized));
    MM5EApplyGlowIntensity(mm5eActiveGlowView);
}
static void MM5EOrbSetPowerLevelFloat(id self, SEL _cmd, float level) {
    if (mm5eOrigOrbSetPowerLevel)
        ((void (*)(id, SEL, float))mm5eOrigOrbSetPowerLevel)(self, _cmd,
                                                             level);
    MM5EOrbApplyLevel(level);
}
static void MM5EOrbSetPowerLevelDouble(id self, SEL _cmd, double level) {
    if (mm5eOrigOrbSetPowerLevel)
        ((void (*)(id, SEL, double))mm5eOrigOrbSetPowerLevel)(self, _cmd,
                                                              level);
    MM5EOrbApplyLevel(level);
}

static BOOL MM5EIsSpringBoardProcess(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}
static BOOL MM5EIsSiriViewServiceProcess(void) {
    if ([MMBundleID() isEqualToString:@"com.apple.SiriViewService"])
        return YES;
    // bundle id approx 兜底:可执行文件名含 SiriViewService。
    NSString *exe = [NSBundle mainBundle].executablePath ?: @"";
    return [exe.lastPathComponent containsString:@"SiriViewService"];
}
static BOOL MM5EIsSiriProcess(void) {
    return MM5EIsSpringBoardProcess() || MM5EIsSiriViewServiceProcess();
}
static void MM5EInstallLiquidSiri(void) {
    BOOL inSpringBoard = MM5EIsSpringBoardProcess();
    BOOL inSiriService = MM5EIsSiriViewServiceProcess();
    if (!inSpringBoard && !inSiriService) return;
    // SystemUI/SiriUI 分流:按进程加载对应私有框架再取类,
    // 不跨进程乱 dlopen(SpringBoard 无 SiriUI 界面类、
    // SiriViewService 无 SystemUI 宿主类)。
    if (inSpringBoard) {
        dlopen("/System/Library/PrivateFrameworks/SystemUI.framework/"
               "SystemUI", RTLD_LAZY);
    } else {
        dlopen("/System/Library/PrivateFrameworks/SiriUI.framework/"
               "SiriUI", RTLD_LAZY);
        dlopen("/System/Library/PrivateFrameworks/SiriUICore.framework/"
               "SiriUICore", RTLD_LAZY);
    }
    // 框架/类晚加载补装(只注册一次 bundle 监听)。
    static dispatch_once_t bundleOnce;
    dispatch_once(&bundleOnce, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MM5EInstallLiquidSiri();
                    }];
    });
    Class blur = objc_getClass("SiriUIBackgroundBlurViewController");
    if (blur) {
        if (MM5ESignatureMatches(blur, @selector(viewDidAppear:),
                                 @[@"v", @"B"]))
            MMSwizzle(blur, @selector(viewDidAppear:),
                      (IMP)MM5ESiriDidAppear, &mm5eOrigSiriDidAppear);
        if (MM5ESignatureMatches(blur, @selector(viewWillDisappear:),
                                 @[@"v", @"B"]))
            MMSwizzle(blur, @selector(viewWillDisappear:),
                      (IMP)MM5ESiriWillDisappear,
                      &mm5eOrigSiriWillDisappear);
    }
    Class orb = objc_getClass("SUICOrbView");
    if (orb) {
        SEL sel = NSSelectorFromString(@"setPowerLevel:");
        // encoding 校验决定 IMP:float/double 分开,其它不装。
        if (MM5ESignatureMatches(orb, sel, @[@"v", @"f"]))
            MMSwizzle(orb, sel, (IMP)MM5EOrbSetPowerLevelFloat,
                      &mm5eOrigOrbSetPowerLevel);
        else if (MM5ESignatureMatches(orb, sel, @[@"v", @"d"]))
            MMSwizzle(orb, sel, (IMP)MM5EOrbSetPowerLevelDouble,
                      &mm5eOrigOrbSetPowerLevel);
    }
}

#pragma mark - 3. DynamicX(SpringBoard,八开关)
// 动态创建 element 子类:父类优先系统 element 基类候选,并
// class_addProtocol 挂系统 element 协议候选;协议 required
// 方法按运行时 introspection 补齐(按返回类型选通用 IMP),
// elementIdentifier 每 kind 唯一稳定并写入存储 ivar。注册走
// SBSystemApertureController/ViewController 的 registerElement:
// client: 类入口(client 传本插件标识串),签名逐个校验,
// 全部入口不存在/抛异常则不标记已注册、下个 tick 重试。
// 岛占用仲裁简化单例:静态仲裁器按优先级只放行一个 element,
// 其余 suppressed;瞬时模块(通知/方向/蓝牙变化)带有效期,
// 持久模块(温度/FPS)仅在无更高优先级时占岛。任一开关开才注册
// 对应 element,关则 suppressed(已注册不注销,靠 suppressed 隐藏)。
// 状态源尽量原版:方向锁 SBOrientationLockManager isUserLocked、
// 手电 SBUIFlashlightController 离散 level(Q 0..4)/原生
// _flashlight flashlightLevel(f)、低电量 NSProcessInfo、温度
// IOKit IOPMPowerSource Temperature(dlopen)、蓝牙
// BluetoothManager bluetoothState/_state + connectedDevices、
// 下载 LSApplicationWorkspace defaultWorkspace 安装中应用、
// FPS CADisplayLink 计数、通知 NCNotificationDispatcher
// postNotificationWithRequest: 的 content.title。所有私有
// getter 装前/调用前校验 type encoding,取不到不占岛。
// 八开关全关:停 timer/displayLink、不装通知钩(靠宿主
// prefschanged 再次调用本 install 时按新开关重装)。

typedef NS_ENUM(NSInteger, MM5EDynamicXKind) {
    MM5EDXOrientation = 0, MM5EDXDownload, MM5EDXBluetooth,
    MM5EDXFlashlight, MM5EDXNotification, MM5EDXTemperature,
    MM5EDXLowPower, MM5EDXFPS, MM5EDXKindCount,
};
static NSArray<NSString *> *MM5EDXKeys(void) {
    return @[@"dynamicXOrientationEnabled", @"dynamicXDownloadEnabled",
             @"dynamicXBluetoothEnabled", @"dynamicXFlashlightEnabled",
             @"dynamicXNotificationEnabled", @"dynamicXTemperatureEnabled",
             @"dynamicXLowPowerEnabled", @"dynamicXFPSEnabled"];
}
static NSArray<NSString *> *MM5EDXIdentifiers(void) {
    return @[@"com.systembox.dynamicx.orientation",
             @"com.systembox.dynamicx.download",
             @"com.systembox.dynamicx.bluetooth",
             @"com.systembox.dynamicx.flashlight",
             @"com.systembox.dynamicx.notification",
             @"com.systembox.dynamicx.temperature",
             @"com.systembox.dynamicx.lowpower",
             @"com.systembox.dynamicx.fps"];
}
// 仲裁优先级(越大越优先)。
static NSInteger MM5EDXPriority(MM5EDynamicXKind kind) {
    switch (kind) {
        case MM5EDXNotification: return 100;
        case MM5EDXDownload: return 90;
        case MM5EDXFlashlight: return 80;
        case MM5EDXOrientation: return 70;
        case MM5EDXBluetooth: return 60;
        case MM5EDXLowPower: return 50;
        case MM5EDXTemperature: return 20;
        case MM5EDXFPS: return 10;
        default: return 0;
    }
}

static NSMutableDictionary<NSNumber *, id> *mm5eDXElements;
static NSMutableSet<NSNumber *> *mm5eDXRegistered;
static __weak id mm5eDXApertureVC;
static NSTimer *mm5eDXTimer;
static CADisplayLink *mm5eDXDisplayLink;
static NSUInteger mm5eDXFrameCount;
static double mm5eDXFPS;
static NSDate *mm5eDXFPSWindowStart;
static NSString *mm5eDXNotificationTitle;
static NSTimeInterval mm5eDXNotificationExpiry;
static NSMutableDictionary<NSNumber *, NSNumber *> *mm5eDXTransientExpiry;
static NSMutableDictionary<NSNumber *, id> *mm5eDXLastState;
static BOOL mm5eDXObserverAdded;
static IMP mm5eOrigPostNotification;
static IMP mm5eOrigPostNotificationOptions;

static void MM5EDXTick(void);

// 观察者对象:CADisplayLink 回调 + LSApplicationWorkspace observer
// 回调(approx 方法名,多实现几个常见名)+ 低电量通知。
@interface MM5EDynamicXObserver : NSObject
@end
@implementation MM5EDynamicXObserver
- (void)mm5e_displayLink:(CADisplayLink *)link {
    mm5eDXFrameCount++;
    NSDate *now = [NSDate date];
    if (!mm5eDXFPSWindowStart) mm5eDXFPSWindowStart = now;
    NSTimeInterval elapsed = [now timeIntervalSinceDate:mm5eDXFPSWindowStart];
    if (elapsed >= 1.0) {
        mm5eDXFPS = mm5eDXFrameCount / elapsed;
        mm5eDXFrameCount = 0;
        mm5eDXFPSWindowStart = now;
    }
}
- (void)mm5e_stateChanged:(NSNotification *)note { MM5EDXTick(); }
// LSApplicationWorkspaceObserver approx 回调(存在才会被调用)。
- (void)applicationInstallsDidChange:(id)workspace { MM5EDXTick(); }
- (void)applicationInstallDidFail:(id)workspace { MM5EDXTick(); }
- (void)applicationsDidInstall:(id)workspace { MM5EDXTick(); }
@end
static MM5EDynamicXObserver *MM5EDXObserver(void) {
    static MM5EDynamicXObserver *observer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ observer = [[MM5EDynamicXObserver alloc] init]; });
    return observer;
}

#pragma mark DynamicX element 动态子类

static Class mm5eDXElementClass;
static id MM5EDXElementInit(id self, SEL _cmd, NSInteger kind) {
    struct objc_super superInfo = { self, class_getSuperclass([self class]) };
    self = ((id (*)(struct objc_super *, SEL))objc_msgSendSuper)(
        &superInfo, @selector(init));
    if (self) {
        Ivar kindIvar = class_getInstanceVariable([self class],
                                                  "_mm5eKind");
        if (kindIvar)
            *(NSInteger *)((char *)(__bridge void *)self +
                           ivar_getOffset(kindIvar)) = kind;
        Ivar suppressedIvar = class_getInstanceVariable(
            [self class], "_mm5eSuppressed");
        if (suppressedIvar)
            *(BOOL *)((char *)(__bridge void *)self +
                      ivar_getOffset(suppressedIvar)) = YES;
    }
    return self;
}
static NSInteger MM5EDXElementKind(id self) {
    Ivar ivar = class_getInstanceVariable([self class], "_mm5eKind");
    return ivar ? *(NSInteger *)((char *)(__bridge void *)self +
                                 ivar_getOffset(ivar))
                : 0;
}
static NSString *MM5EDXElementIdentifier(id self, SEL _cmd) {
    id stored = MM5EIvar(self, "_mm5eIdentifier");
    if ([stored isKindOfClass:[NSString class]] &&
        ((NSString *)stored).length)
        return stored;
    NSInteger kind = MM5EDXElementKind(self);
    if (kind < 0 || kind >= MM5EDXKindCount) kind = 0;
    return MM5EDXIdentifiers()[(NSUInteger)kind];
}
static UIView *MM5EDXElementLeadingView(id self, SEL _cmd);
static UIView *MM5EDXElementTrailingView(id self, SEL _cmd);
static NSInteger MM5EDXElementLayoutMode(id self, SEL _cmd);
static void MM5EDXElementSetSuppressed(id self, SEL _cmd, BOOL suppressed);
// 协议 required 方法通用 IMP(按返回类型分派,见补齐逻辑)。
static id MM5EDXElementGenericObject(id self, SEL _cmd) {
    NSString *name = NSStringFromSelector(_cmd);
    if ([name containsString:@"dentifier"])
        return MM5EDXElementIdentifier(self, _cmd);
    if ([name containsString:@"eading"] ||
        [name containsString:@"inimal"])
        return MM5EDXElementLeadingView(self, _cmd);
    return MM5EDXElementTrailingView(self, _cmd);
}
static NSInteger MM5EDXElementGenericInt(id self, SEL _cmd) {
    return MM5EDXElementLayoutMode(self, _cmd);
}
static double MM5EDXElementGenericDouble(id self, SEL _cmd) {
    return 0;
}
static void MM5EDXElementGenericVoid(id self, SEL _cmd) {}
static void MM5EDXElementGenericVoid1(id self, SEL _cmd, void *arg) {
    // 参数类型未知(BOOL/整数/对象/指针都可能):用 void* 原样
    // 接收,禁止写 id——ARC 会 retain 标量伪对象直接崩。
    NSString *name = NSStringFromSelector(_cmd);
    if ([name isEqualToString:@"setSuppressed:"])
        MM5EDXElementSetSuppressed(
            self, _cmd, (BOOL)(uintptr_t)arg);
}
static CGRect MM5EDXElementGenericRect(id self, SEL _cmd) {
    return CGRectMake(0, 0, 120, 32);
}
static BOOL MM5EDXElementSuppressed(id self, SEL _cmd) {
    Ivar ivar = class_getInstanceVariable([self class], "_mm5eSuppressed");
    return ivar ? *(BOOL *)((char *)(__bridge void *)self +
                            ivar_getOffset(ivar))
                : YES;
}
static void MM5EDXElementSetSuppressed(id self, SEL _cmd, BOOL suppressed) {
    Ivar ivar = class_getInstanceVariable([self class], "_mm5eSuppressed");
    if (!ivar) return;
    BOOL *slot = (BOOL *)((char *)(__bridge void *)self +
                          ivar_getOffset(ivar));
    if (*slot == suppressed) return;
    // 手动 KVO:系统侧可能观察 suppressed 决定显隐(approx)。
    [self willChangeValueForKey:@"suppressed"];
    *slot = suppressed;
    [self didChangeValueForKey:@"suppressed"];
}
// ctor 阶段 UIApplication/UIScreen 未就绪,建 UIView 会断言崩
// (CI #195 一键全开卡注销实锤)。就绪判定:app 存在且有窗口。
static BOOL MM5EAppReady(void) {
    UIApplication *app = [UIApplication sharedApplication];
    return app && app.windows.count > 0;
}
// 左右视图改关联对象存储:ctor 时系统 element 基类可能未加载,
// 若以 NSObject 为父类建 element,系统侧按基类 ivar 偏移写入会
// 踩坏自有 ivar 槽(实锤 _mm5eLeading 被写成 0x20 后 retain 崩)。
static const void *kMM5EDXLeadingKey = &kMM5EDXLeadingKey;
static const void *kMM5EDXTrailingKey = &kMM5EDXTrailingKey;
static UIView *MM5EDXElementLeadingView(id self, SEL _cmd) {
    id stored = objc_getAssociatedObject(self, kMM5EDXLeadingKey);
    if ([stored isKindOfClass:[UIImageView class]]) return stored;
    if (!MM5EAppReady()) return nil;
    UIImageView *view = [[UIImageView alloc]
        initWithFrame:CGRectMake(0, 0, 20, 20)];
    view.contentMode = UIViewContentModeScaleAspectFit;
    view.tintColor = [UIColor whiteColor];
    objc_setAssociatedObject(self, kMM5EDXLeadingKey, view,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return view;
}
static UIView *MM5EDXElementTrailingView(id self, SEL _cmd) {
    id stored = objc_getAssociatedObject(self, kMM5EDXTrailingKey);
    if ([stored isKindOfClass:[UILabel class]]) return stored;
    if (!MM5EAppReady()) return nil;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 90, 20)];
    label.font = [UIFont systemFontOfSize:13
                                   weight:UIFontWeightSemibold];
    label.textColor = [UIColor whiteColor];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    objc_setAssociatedObject(self, kMM5EDXTrailingKey, label,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return label;
}
static NSInteger MM5EDXElementLayoutMode(id self, SEL _cmd) {
    return 1; // approx:minimal/compact 布局
}
static CGSize MM5EDXElementSize(id self, SEL _cmd) {
    return CGSizeMake(120, 32); // approx
}
static BOOL MM5EDXElementBoolNo(id self, SEL _cmd) { return NO; }
static void MM5EDXElementUpdate(id self, SEL _cmd, NSString *text,
                                NSString *symbolName) {
    UILabel *label = (UILabel *)MM5EDXElementTrailingView(self, NULL);
    if (![label.text isEqualToString:text]) label.text = text;
    [label sizeToFit];
    UIImageView *icon = (UIImageView *)MM5EDXElementLeadingView(self, NULL);
    UIImage *image = symbolName.length
        ? [UIImage systemImageNamed:symbolName] : nil;
    if (image && icon.image != image) icon.image = image;
}
static Class MM5EDXMakeElementClass(void) {
    if (mm5eDXElementClass) return mm5eDXElementClass;
    Class existing = objc_getClass("MM5EDynamicXElement");
    if (existing) { mm5eDXElementClass = existing; return existing; }
    // 父类候选:系统 element 基类(存在才用),否则 NSObject。
    Class superclass = nil;
    for (NSString *name in @[@"SAElement", @"SBSystemApertureElement",
                             @"SBUISystemApertureElement",
                             @"SystemApertureElement"]) {
        superclass = objc_getClass(name.UTF8String);
        if (superclass) break;
    }
    // 基类未加载时不建类(以 NSObject 冒充会被系统按基类布局
    // 写坏 ivar);返回 nil 由 tick 每秒重试,类加载后自然补建。
    if (!superclass) return nil;
    Class cls = objc_allocateClassPair(superclass, "MM5EDynamicXElement", 0);
    if (!cls) return nil;
    class_addIvar(cls, "_mm5eKind", sizeof(NSInteger),
                  log2(sizeof(NSInteger)), @encode(NSInteger));
    class_addIvar(cls, "_mm5eSuppressed", sizeof(BOOL),
                  log2(sizeof(BOOL)), @encode(BOOL));
    class_addIvar(cls, "_mm5eLeading", sizeof(id), log2(sizeof(id)), "@");
    class_addIvar(cls, "_mm5eTrailing", sizeof(id), log2(sizeof(id)), "@");
    class_addIvar(cls, "_mm5eIdentifier", sizeof(id),
                  log2(sizeof(id)), "@");
    // 必要方法集:elementIdentifier/左右视图/suppressed/布局。
    class_addMethod(cls, @selector(mm5e_initWithKind:),
                    (IMP)MM5EDXElementInit, "@@:q");
    class_addMethod(cls, @selector(elementIdentifier),
                    (IMP)MM5EDXElementIdentifier, "@@:");
    class_addMethod(cls, @selector(identifier),
                    (IMP)MM5EDXElementIdentifier, "@@:");
    class_addMethod(cls, @selector(leadingView),
                    (IMP)MM5EDXElementLeadingView, "@@:");
    class_addMethod(cls, @selector(trailingView),
                    (IMP)MM5EDXElementTrailingView, "@@:");
    class_addMethod(cls, @selector(contentView),
                    (IMP)MM5EDXElementTrailingView, "@@:");
    class_addMethod(cls, @selector(minimalView),
                    (IMP)MM5EDXElementLeadingView, "@@:");
    class_addMethod(cls, @selector(expandedView),
                    (IMP)MM5EDXElementTrailingView, "@@:");
    class_addMethod(cls, @selector(suppressed),
                    (IMP)MM5EDXElementSuppressed, "B@:");
    class_addMethod(cls, @selector(isSuppressed),
                    (IMP)MM5EDXElementSuppressed, "B@:");
    class_addMethod(cls, @selector(setSuppressed:),
                    (IMP)MM5EDXElementSetSuppressed, "v@:B");
    class_addMethod(cls, @selector(preferredLayoutMode),
                    (IMP)MM5EDXElementLayoutMode, "q@:");
    class_addMethod(cls, @selector(layoutMode),
                    (IMP)MM5EDXElementLayoutMode, "q@:");
    class_addMethod(cls, @selector(minimalSize),
                    (IMP)MM5EDXElementSize, "{CGSize=dd}@:");
    class_addMethod(cls, @selector(expandedSize),
                    (IMP)MM5EDXElementSize, "{CGSize=dd}@:");
    class_addMethod(cls, @selector(preferredContentSize),
                    (IMP)MM5EDXElementSize, "{CGSize=dd}@:");
    class_addMethod(cls, @selector(isExpanded),
                    (IMP)MM5EDXElementBoolNo, "B@:");
    class_addMethod(cls, @selector(mm5e_updateText:symbol:),
                    (IMP)MM5EDXElementUpdate, "v@:@@");
    // element 协议:候选协议存在则挂上,并按 required 方法表
    // introspection 补齐未实现的方法(已实现的跳过)。通用 IMP
    // 按返回 token 选:对象/整数/浮点/结构体尺寸/void。
    for (NSString *name in @[@"SAElement", @"SBSystemApertureElement",
                             @"SBUISystemApertureElement",
                             @"SystemApertureElement",
                             @"SAElementProtocol"]) {
        Protocol *protocol = objc_getProtocol(name.UTF8String);
        if (!protocol) continue;
        class_addProtocol(cls, protocol);
        unsigned int count = 0;
        struct objc_method_description *methods =
            protocol_copyMethodDescriptionList(protocol, YES, YES,
                                               &count);
        for (unsigned int i = 0; i < count; i++) {
            SEL sel = methods[i].name;
            const char *types = methods[i].types;
            if (!sel || !types) continue;
            if (class_getInstanceMethod(cls, sel)) continue;
            NSArray<NSString *> *tokens = MM5EEncodingTokens(types);
            if (!tokens.count) continue;
            NSString *ret = tokens[0];
            IMP imp = NULL;
            if ([ret hasPrefix:@"@"])
                imp = (IMP)MM5EDXElementGenericObject;
            else if ([ret isEqualToString:@"B"] ||
                     [ret isEqualToString:@"c"])
                imp = (IMP)MM5EDXElementBoolNo;
            else if ([ret isEqualToString:@"q"] ||
                     [ret isEqualToString:@"Q"] ||
                     [ret isEqualToString:@"i"] ||
                     [ret isEqualToString:@"I"] ||
                     [ret isEqualToString:@"l"] ||
                     [ret isEqualToString:@"L"] ||
                     [ret isEqualToString:@"s"] ||
                     [ret isEqualToString:@"S"])
                imp = (IMP)MM5EDXElementGenericInt;
            else if ([ret isEqualToString:@"d"] ||
                     [ret isEqualToString:@"f"])
                imp = (IMP)MM5EDXElementGenericDouble;
            else if ([ret hasPrefix:@"{CGRect"])
                imp = (IMP)MM5EDXElementGenericRect;
            else if ([ret hasPrefix:@"{CGSize"] ||
                     [ret hasPrefix:@"{CGPoint"])
                imp = (IMP)MM5EDXElementSize;
            else if ([ret isEqualToString:@"v"])
                imp = tokens.count > 3
                    ? (IMP)MM5EDXElementGenericVoid1
                    : (IMP)MM5EDXElementGenericVoid;
            if (imp) class_addMethod(cls, sel, imp, types);
        }
        free(methods);
    }
    objc_registerClassPair(cls);
    mm5eDXElementClass = cls;
    return cls;
}
static id MM5EDXElementForKind(MM5EDynamicXKind kind) {
    if (!mm5eDXElements) mm5eDXElements = [NSMutableDictionary dictionary];
    id element = mm5eDXElements[@(kind)];
    if (element) return element;
    Class cls = MM5EDXMakeElementClass();
    if (!cls) return nil;
    element = [[cls alloc] init];
    SEL initSel = @selector(mm5e_initWithKind:);
    // alloc/init 已走过一次 init;此处直接写 kind ivar 并置 suppressed,
    // 避免二次 init(approx,等价于 mm5e_initWithKind: 的后半)。
    Ivar kindIvar = class_getInstanceVariable(cls, "_mm5eKind");
    if (kindIvar)
        *(NSInteger *)((char *)(__bridge void *)element +
                       ivar_getOffset(kindIvar)) = kind;
    (void)initSel;
    // elementIdentifier 落存储:自有 ivar + 父类同名对象 ivar
    // (类型校验后写),父类 setter 存在且签名 v@:@ 时也调,
    // 保证系统侧无论读 getter 还是 ivar 都拿到同一标识。
    NSString *identifier = MM5EDXIdentifiers()[(NSUInteger)kind];
    for (NSString *ivarName in @[@"_mm5eIdentifier",
                                 @"_elementIdentifier",
                                 @"elementIdentifier", @"_identifier"]) {
        Ivar ivar = class_getInstanceVariable(cls, ivarName.UTF8String);
        if (!ivar) continue;
        const char *type = ivar_getTypeEncoding(ivar);
        if (type && type[0] == '@')
            object_setIvar(element, ivar, identifier);
    }
    SEL setID = NSSelectorFromString(@"setElementIdentifier:");
    if (MM5ESignatureMatches(cls, setID, @[@"v", @"@"]) &&
        class_getInstanceMethod(cls, setID)) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(element, setID,
                                                  identifier);
        } @catch (__unused NSException *e) {}
    }
    MM5EDXElementSetSuppressed(element, NULL, YES);
    mm5eDXElements[@(kind)] = element;
    return element;
}

#pragma mark DynamicX 状态源

static void MM5EDXMarkTransient(MM5EDynamicXKind kind,
                                 NSTimeInterval seconds) {
    if (!mm5eDXTransientExpiry)
        mm5eDXTransientExpiry = [NSMutableDictionary dictionary];
    mm5eDXTransientExpiry[@(kind)] =
        @([NSDate timeIntervalSinceReferenceDate] + seconds);
}
static BOOL MM5EDXTransientActive(MM5EDynamicXKind kind) {
    NSNumber *expiry = mm5eDXTransientExpiry[@(kind)];
    return expiry &&
           [NSDate timeIntervalSinceReferenceDate] < expiry.doubleValue;
}
// 状态变化检测:与上次记录不同则标记瞬时有效期。
static void MM5EDXNoteState(MM5EDynamicXKind kind, id state,
                            NSTimeInterval seconds) {
    if (!mm5eDXLastState) mm5eDXLastState = [NSMutableDictionary dictionary];
    id last = mm5eDXLastState[@(kind)];
    if (last && ![last isEqual:state]) MM5EDXMarkTransient(kind, seconds);
    if (state) mm5eDXLastState[@(kind)] = state;
}

static BOOL MM5EDXOrientationState(NSString **text, NSString **symbol) {
    // 原版源:SBOrientationLockManager sharedInstance isUserLocked
    // (Indicators 同源),签名 B@: 校验后才调。
    Class cls = objc_getClass("SBOrientationLockManager");
    id manager = MM5EShared(cls);
    SEL sel = NSSelectorFromString(@"isUserLocked");
    if (!manager || !MM5ESignatureMatches([manager class], sel,
                                          @[@"B"])) {
        *text = @"方向";
        *symbol = @"lock.rotation";
        return NO; // 取不到不误报、不占岛
    }
    BOOL locked = ((BOOL (*)(id, SEL))objc_msgSend)(manager, sel);
    MM5EDXNoteState(MM5EDXOrientation, @(locked), 3.0);
    *text = locked ? @"方向锁定" : @"方向解锁";
    *symbol = locked ? @"lock.rotation" : @"lock.open.rotation";
    return MM5EDXTransientActive(MM5EDXOrientation);
}
static BOOL MM5EDXFlashlightState(NSString **text, NSString **symbol) {
    // 原版源(同 Flashlight18):控制器离散 level(Q,0..4),
    // 或原生 _flashlight 对象的 flashlightLevel(f,0..1);
    // 均按 encoding 校验后读取,不再猜 float level。
    Class cls = objc_getClass("SBUIFlashlightController");
    id controller = MM5EShared(cls);
    float level = 0;
    BOOL known = NO;
    SEL levelSel = NSSelectorFromString(@"level");
    if (controller &&
        MM5ESignatureMatches([controller class], levelSel, @[@"Q"])) {
        NSUInteger discrete =
            ((NSUInteger (*)(id, SEL))objc_msgSend)(controller, levelSel);
        level = (float)MIN(discrete, (NSUInteger)4) / 4.0f;
        known = YES;
    } else if (controller) {
        id native = MM5EIvar(controller, "_flashlight");
        SEL flashSel = NSSelectorFromString(@"flashlightLevel");
        if (native &&
            MM5ESignatureMatches([native class], flashSel, @[@"f"])) {
            level = ((float (*)(id, SEL))objc_msgSend)(native, flashSel);
            known = YES;
        }
    }
    BOOL on = known && level > 0.01f;
    *text = on ? [NSString stringWithFormat:@"手电筒 %.0f%%",
                                            level * 100]
               : @"手电筒关";
    *symbol = on ? @"flashlight.on.fill" : @"flashlight.off.fill";
    return on;
}
static BOOL MM5EDXLowPowerState(NSString **text, NSString **symbol) {
    BOOL on = [NSProcessInfo processInfo].isLowPowerModeEnabled;
    *text = on ? @"低电量模式" : @"低电量关";
    *symbol = @"battery.25percent";
    return on;
}
static BOOL MM5EDXTemperatureState(NSString **text, NSString **symbol) {
    *symbol = @"thermometer.medium";
    // IOKit IOPMPowerSource Temperature:dlopen + dlsym,不硬链。
    static void *iokit;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit",
                       RTLD_LAZY);
    });
    if (iokit) {
        typedef CFTypeRef (*CopyInfoFn)(void);
        typedef CFArrayRef (*CopyListFn)(CFTypeRef);
        typedef CFDictionaryRef (*DescFn)(CFTypeRef, CFTypeRef);
        CopyInfoFn copyInfo = (CopyInfoFn)dlsym(
            iokit, "IOPSCopyPowerSourcesInfo");
        CopyListFn copyList = (CopyListFn)dlsym(
            iokit, "IOPSCopyPowerSourcesList");
        DescFn desc = (DescFn)dlsym(iokit, "IOPSGetPowerSourceDescription");
        if (copyInfo && copyList && desc) {
            CFTypeRef info = copyInfo();
            CFArrayRef list = info ? copyList(info) : NULL;
            if (list && CFArrayGetCount(list) > 0) {
                CFDictionaryRef dict = desc(info, CFArrayGetValueAtIndex(list, 0));
                id temperature = dict
                    ? ((__bridge NSDictionary *)dict)[@"Temperature"] : nil;
                if ([temperature isKindOfClass:[NSNumber class]]) {
                    double value = [temperature doubleValue];
                    if (value > 80 && value < 10000) value /= 100.0;
                    if (value < -20 || value > 80) {
                        CFRelease(list);
                        if (info) CFRelease(info);
                        *text = @"温度--";
                        return NO;
                    }
                    *text = [NSString stringWithFormat:@"%.0f°C", value];
                    CFRelease(list);
                    if (info) CFRelease(info);
                    return YES; // 持久候选
                }
            }
            if (list) CFRelease(list);
            if (info) CFRelease(info);
        }
    }
    // 取不到真实温度不占岛(热状态文案会长期误占持久位)。
    *text = @"温度--";
    return NO;
}
static BOOL MM5EDXBluetoothState(NSString **text, NSString **symbol) {
    *symbol = @"antenna.radiowaves.left.and.right";
    Class cls = objc_getClass("BluetoothManager");
    if (!cls) {
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager."
               "framework/BluetoothManager", RTLD_LAZY);
        cls = objc_getClass("BluetoothManager");
    }
    id manager = MM5EShared(cls);
    if (!manager) { *text = @"蓝牙--"; return NO; }
    // 原版源:bluetoothState(i,_state==3 为开,Indicators 同源);
    // 关时直接不占岛,开时再读 connectedDevices 显示设备/数量。
    NSInteger state = -1;
    SEL stateSel = NSSelectorFromString(@"bluetoothState");
    if (MM5ESignatureMatches([manager class], stateSel, @[@"i"]))
        state = ((int (*)(id, SEL))objc_msgSend)(manager, stateSel);
    else if (manager) { // _state 整数 ivar 按类型直读,不走裸 KVC
        Ivar ivar = class_getInstanceVariable([manager class], "_state");
        const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
        if (type && strchr("qQiIlLsScCB", type[0])) {
            const void *slot = (const char *)(__bridge void *)manager +
                               ivar_getOffset(ivar);
            if (type[0] == 'q' || type[0] == 'Q' ||
                type[0] == 'l' || type[0] == 'L') {
                NSInteger v; memcpy(&v, slot, sizeof(v)); state = v;
            } else {
                int v; memcpy(&v, slot, sizeof(v)); state = v;
            }
        }
    }
    if (state != -1 && state != 3) {
        MM5EDXNoteState(MM5EDXBluetooth, @0, 3.0);
        *text = @"蓝牙关";
        return MM5EDXTransientActive(MM5EDXBluetooth);
    }
    id devices = nil;
    SEL devicesSel = NSSelectorFromString(@"connectedDevices");
    if (MM5ESignatureMatches([manager class], devicesSel, @[@"@"]))
        devices = ((id (*)(id, SEL))objc_msgSend)(manager, devicesSel);
    NSUInteger count = [devices respondsToSelector:@selector(count)]
        ? [devices count] : 0;
    MM5EDXNoteState(MM5EDXBluetooth, @(count), 3.0);
    if (count == 1) {
        id device = [devices respondsToSelector:@selector(firstObject)]
            ? [devices firstObject] : nil;
        NSString *name = nil;
        SEL nameSel = NSSelectorFromString(@"name");
        if (device &&
            MM5ESignatureMatches([device class], nameSel, @[@"@"])) {
            id v = ((id (*)(id, SEL))objc_msgSend)(device, nameSel);
            if ([v isKindOfClass:[NSString class]]) name = v;
        }
        *text = name.length ? name : @"蓝牙已连接";
    } else {
        *text = count ? [NSString stringWithFormat:@"蓝牙 %lu 台",
                                                    (unsigned long)count]
                      : @"蓝牙未连接";
    }
    return MM5EDXTransientActive(MM5EDXBluetooth);
}
static id MM5EDXWorkspace(void) {
    Class cls = objc_getClass("LSApplicationWorkspace");
    if (!cls) {
        dlopen("/System/Library/Frameworks/MobileCoreServices.framework/"
               "MobileCoreServices", RTLD_LAZY);
        cls = objc_getClass("LSApplicationWorkspace");
    }
    // 原版入口 defaultWorkspace(签名 @ 校验),不猜其它单例名。
    SEL sel = NSSelectorFromString(@"defaultWorkspace");
    if (cls && MM5ESignatureMatches(object_getClass(cls), sel, @[@"@"]))
        return ((id (*)(id, SEL))objc_msgSend)(cls, sel);
    return nil;
}
static BOOL MM5EDXDownloadState(NSString **text, NSString **symbol) {
    *symbol = @"arrow.down.circle.fill";
    id workspace = MM5EDXWorkspace();
    if (!workspace) { *text = @"无下载"; return NO; }
    if (!mm5eDXObserverAdded) {
        SEL addSel = NSSelectorFromString(@"addObserver:");
        if (MM5ESignatureMatches([workspace class], addSel,
                                 @[@"v", @"@"])) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    workspace, addSel, MM5EDXObserver());
            } @catch (__unused NSException *e) {}
        }
        mm5eDXObserverAdded = YES; // 只试一次,失败靠轮询
    }
    // 安装中应用:优先 installingApplications,兜底
    // allInstalledApplications 里 placeholder/未安装的代理。
    NSArray *installing = nil;
    SEL installingSel = NSSelectorFromString(@"installingApplications");
    if (MM5ESignatureMatches([workspace class], installingSel,
                             @[@"@"])) {
        id apps = ((id (*)(id, SEL))objc_msgSend)(workspace,
                                                  installingSel);
        if ([apps isKindOfClass:[NSArray class]]) installing = apps;
    }
    if (!installing) {
        SEL allSel = NSSelectorFromString(@"allInstalledApplications");
        if (MM5ESignatureMatches([workspace class], allSel, @[@"@"])) {
            id apps = ((id (*)(id, SEL))objc_msgSend)(workspace, allSel);
            if ([apps isKindOfClass:[NSArray class]]) {
                NSMutableArray *pending = [NSMutableArray array];
                for (id proxy in (NSArray *)apps) {
                    BOOL placeholder = NO, installed = YES;
                    SEL phSel = NSSelectorFromString(@"isPlaceholder");
                    if (MM5ESignatureMatches([proxy class], phSel,
                                             @[@"B"]))
                        placeholder = ((BOOL (*)(id, SEL))objc_msgSend)(
                            proxy, phSel);
                    SEL inSel = NSSelectorFromString(@"isInstalled");
                    if (MM5ESignatureMatches([proxy class], inSel,
                                             @[@"B"]))
                        installed = ((BOOL (*)(id, SEL))objc_msgSend)(
                            proxy, inSel);
                    if (placeholder || !installed)
                        [pending addObject:proxy];
                }
                installing = pending;
            }
        }
    }
    NSUInteger count = installing.count;
    if (count == 1) {
        NSString *name = nil;
        SEL nameSel = NSSelectorFromString(@"localizedName");
        id proxy = installing.firstObject;
        if (MM5ESignatureMatches([proxy class], nameSel, @[@"@"])) {
            id v = ((id (*)(id, SEL))objc_msgSend)(proxy, nameSel);
            if ([v isKindOfClass:[NSString class]]) name = v;
        }
        *text = name.length
            ? [NSString stringWithFormat:@"下载 %@", name]
            : @"下载中 1";
    } else {
        *text = count ? [NSString stringWithFormat:@"下载中 %lu",
                                                    (unsigned long)count]
                      : @"无下载";
    }
    return count > 0;
}
static BOOL MM5EDXFPSState(NSString **text, NSString **symbol) {
    *symbol = @"speedometer";
    *text = mm5eDXFPS > 0
        ? [NSString stringWithFormat:@"%.0f FPS", mm5eDXFPS]
        : @"-- FPS";
    return YES; // 持久候选,优先级最低
}
static BOOL MM5EDXNotificationState(NSString **text, NSString **symbol) {
    *symbol = @"bell.fill";
    BOOL active = mm5eDXNotificationTitle.length &&
        [NSDate timeIntervalSinceReferenceDate] < mm5eDXNotificationExpiry;
    *text = active ? mm5eDXNotificationTitle : @"通知";
    return active;
}
static BOOL MM5EDXStateForKind(MM5EDynamicXKind kind, NSString **text,
                               NSString **symbol) {
    switch (kind) {
        case MM5EDXOrientation:
            return MM5EDXOrientationState(text, symbol);
        case MM5EDXDownload: return MM5EDXDownloadState(text, symbol);
        case MM5EDXBluetooth: return MM5EDXBluetoothState(text, symbol);
        case MM5EDXFlashlight: return MM5EDXFlashlightState(text, symbol);
        case MM5EDXNotification:
            return MM5EDXNotificationState(text, symbol);
        case MM5EDXTemperature:
            return MM5EDXTemperatureState(text, symbol);
        case MM5EDXLowPower: return MM5EDXLowPowerState(text, symbol);
        case MM5EDXFPS: return MM5EDXFPSState(text, symbol);
        default: *text = @""; *symbol = nil; return NO;
    }
}

// 通知拦截:NCNotificationDispatcher postNotificationWithRequest:
// (approx;另挂 options 变体)。只读标题存仲裁器,恒走原逻辑。
static NSString *MM5EDXTitleFromRequest(id request) {
    if (!request) return nil;
    // 原版路径:request.content.title(签名 @ 校验逐级读),
    // 取不到再退 content.header / request.title。
    id content = nil;
    SEL contentSel = NSSelectorFromString(@"content");
    if (MM5ESignatureMatches([request class], contentSel, @[@"@"]))
        content = ((id (*)(id, SEL))objc_msgSend)(request, contentSel);
    for (id obj in @[content ?: [NSNull null], request]) {
        if ([obj isKindOfClass:[NSNull class]]) continue;
        for (NSString *name in @[@"title", @"header"]) {
            SEL sel = NSSelectorFromString(name);
            if (!MM5ESignatureMatches([obj class], sel, @[@"@"]))
                continue;
            id value = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
            if ([value isKindOfClass:[NSString class]] &&
                ((NSString *)value).length)
                return value;
        }
    }
    return nil;
}
static void MM5EDXCaptureNotification(id request) {
    if (!MMOnDefaultOff(MM5EDXKeys()[MM5EDXNotification])) return;
    NSString *title = MM5EDXTitleFromRequest(request);
    if (!title.length) return;
    if (title.length > 24)
        title = [[title substringToIndex:24]
            stringByAppendingString:@"…"];
    mm5eDXNotificationTitle = title;
    mm5eDXNotificationExpiry =
        [NSDate timeIntervalSinceReferenceDate] + 4.0;
    dispatch_async(dispatch_get_main_queue(), ^{ MM5EDXTick(); });
}
static void MM5EDXPostNotification(id self, SEL _cmd, id request) {
    MM5EDXCaptureNotification(request);
    if (mm5eOrigPostNotification)
        ((void (*)(id, SEL, id))mm5eOrigPostNotification)(self, _cmd,
                                                          request);
}
static void MM5EDXPostNotificationOptions(id self, SEL _cmd, id request,
                                          id options) {
    MM5EDXCaptureNotification(request);
    if (mm5eOrigPostNotificationOptions)
        ((void (*)(id, SEL, id, id))mm5eOrigPostNotificationOptions)(
            self, _cmd, request, options);
}

#pragma mark DynamicX 注册 / 仲裁

static id MM5EDXFindApertureVCInViewController(UIViewController *vc,
                                               NSInteger depth) {
    if (!vc || depth > 6) return nil;
    Class cls = objc_getClass("SBSystemApertureViewController");
    if (cls && [vc isKindOfClass:cls]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        id found = MM5EDXFindApertureVCInViewController(child, depth + 1);
        if (found) return found;
    }
    if (vc.presentedViewController)
        return MM5EDXFindApertureVCInViewController(
            vc.presentedViewController, depth + 1);
    return nil;
}
static id MM5EDXFindApertureVC(void) {
    if (mm5eDXApertureVC) return mm5eDXApertureVC;
    Class cls = objc_getClass("SBSystemApertureViewController");
    if (!cls) return nil;
    id vc = MM5EShared(cls);
    if (!vc) { // SpringBoard 实例 ivar/属性 approx 扫描
        id app = [UIApplication sharedApplication];
        for (NSString *name in @[@"systemApertureViewController",
                                 @"_systemApertureViewController",
                                 @"systemApertureController"]) {
            vc = MM5EMsg(app, NSSelectorFromString(name)) ?:
                 MM5EIvar(app, name.UTF8String);
            if (vc) break;
        }
    }
    if (!vc) { // 窗口 VC 树兜底
        for (UIWindow *window in [UIApplication sharedApplication].windows) {
            vc = MM5EDXFindApertureVCInViewController(
                window.rootViewController, 0);
            if (vc) break;
        }
    }
    if (vc && [vc isKindOfClass:cls]) mm5eDXApertureVC = vc;
    return mm5eDXApertureVC;
}
// 注册宿主候选:SBSystemApertureController 单例优先,其次
// SBSystemApertureViewController 实例。
static NSArray *MM5EDXRegistrationHosts(void) {
    NSMutableArray *hosts = [NSMutableArray array];
    Class controller = objc_getClass("SBSystemApertureController");
    id host = MM5EShared(controller);
    if (host) [hosts addObject:host];
    id vc = MM5EDXFindApertureVC();
    if (vc && ![hosts containsObject:vc]) [hosts addObject:vc];
    return hosts;
}
static void MM5EDXEnsureRegistered(MM5EDynamicXKind kind) {
    if (!mm5eDXRegistered) mm5eDXRegistered = [NSMutableSet set];
    if ([mm5eDXRegistered containsObject:@(kind)]) return;
    id element = MM5EDXElementForKind(kind);
    if (!element) return;
    // 注册前 elementIdentifier 必须非空且与 kind 表一致。
    NSString *identifier = MM5EDXElementIdentifier(element, NULL);
    if (![identifier isEqualToString:MM5EDXIdentifiers()[(NSUInteger)kind]])
        return;
    // client 标识:注册入口带 client 时传本插件 client id;
    // 入口按带 client 优先、裸 registerElement: 兜底逐个试,
    // 签名 v@:@ / v@:@@ 校验后才调,抛异常换下一个入口,
    // 全部失败不标记已注册(下个 tick 重试,不假装成功)。
    NSString *clientID = @"com.systembox.dynamicx";
    NSArray<NSString *> *twoArg = @[
        @"registerElement:client:",
        @"registerElement:forClient:",
        @"registerElement:withClientIdentifier:",
        @"registerElement:clientIdentifier:",
        @"addElement:client:",
    ];
    NSArray<NSString *> *oneArg = @[@"registerElement:", @"addElement:"];
    for (id host in MM5EDXRegistrationHosts()) {
        for (NSString *name in twoArg) {
            SEL sel = NSSelectorFromString(name);
            if (!MM5ESignatureMatches([host class], sel,
                                      @[@"v", @"@", @"@"]))
                continue;
            @try {
                ((void (*)(id, SEL, id, id))objc_msgSend)(
                    host, sel, element, clientID);
                [mm5eDXRegistered addObject:@(kind)];
                return;
            } @catch (__unused NSException *e) {}
        }
        for (NSString *name in oneArg) {
            SEL sel = NSSelectorFromString(name);
            if (!MM5ESignatureMatches([host class], sel,
                                      @[@"v", @"@"]))
                continue;
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(host, sel, element);
                [mm5eDXRegistered addObject:@(kind)];
                return;
            } @catch (__unused NSException *e) {}
        }
    }
}

// 仲裁 tick(主线程,1 秒):开关开的模块确保注册、刷新文案;
// 最高优先级 active 模块 unsuppressed,其余/关的 suppressed。
static void MM5EDXTick(void) {
    if (!MM5EAppReady()) return; // ctor/启动早期不碰 UIKit,timer 重试
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ MM5EDXTick(); });
        return;
    }
    NSArray<NSString *> *keys = MM5EDXKeys();
    BOOL anyOn = NO;
    for (NSString *key in keys)
        if (MMOnDefaultOff(key)) { anyOn = YES; break; }
    // FPS displayLink 随开关启停。
    BOOL fpsOn = MMOnDefaultOff(keys[MM5EDXFPS]);
    if (fpsOn && !mm5eDXDisplayLink) {
        mm5eDXDisplayLink = [CADisplayLink
            displayLinkWithTarget:MM5EDXObserver()
                         selector:@selector(mm5e_displayLink:)];
        [mm5eDXDisplayLink addToRunLoop:[NSRunLoop mainRunLoop]
                                forMode:NSRunLoopCommonModes];
    } else if (!fpsOn && mm5eDXDisplayLink) {
        [mm5eDXDisplayLink invalidate];
        mm5eDXDisplayLink = nil;
        mm5eDXFPS = 0;
    }
    if (!anyOn) {
        for (NSNumber *kindNum in mm5eDXElements.allKeys)
            MM5EDXElementSetSuppressed(mm5eDXElements[kindNum], NULL, YES);
        // 全关停 timer(重开靠宿主 prefschanged 再调 install)。
        [mm5eDXTimer invalidate];
        mm5eDXTimer = nil;
        return;
    }
    MM5EDynamicXKind winner = MM5EDXKindCount;
    NSInteger winnerPriority = -1;
    NSMutableDictionary<NSNumber *, NSArray *> *pending =
        [NSMutableDictionary dictionary];
    for (NSInteger i = 0; i < MM5EDXKindCount; i++) {
        MM5EDynamicXKind kind = (MM5EDynamicXKind)i;
        if (!MMOnDefaultOff(keys[i])) {
            id element = mm5eDXElements[@(kind)];
            if (element) MM5EDXElementSetSuppressed(element, NULL, YES);
            continue;
        }
        MM5EDXEnsureRegistered(kind);
        NSString *text = nil, *symbol = nil;
        BOOL active = MM5EDXStateForKind(kind, &text, &symbol);
        pending[@(kind)] = @[text ?: @"", symbol ?: @""];
        if (active && MM5EDXPriority(kind) > winnerPriority) {
            winner = kind;
            winnerPriority = MM5EDXPriority(kind);
        }
    }
    for (NSNumber *kindNum in pending.allKeys) {
        MM5EDynamicXKind kind = (MM5EDynamicXKind)kindNum.integerValue;
        id element = MM5EDXElementForKind(kind);
        if (!element) continue;
        NSArray *pair = pending[kindNum];
        MM5EDXElementUpdate(element, NULL, pair[0],
                            ((NSString *)pair[1]).length ? pair[1] : nil);
        MM5EDXElementSetSuppressed(element, NULL, kind != winner);
    }
}

static BOOL MM5EDXAnyOn(void) {
    for (NSString *key in MM5EDXKeys())
        if (MMOnDefaultOff(key)) return YES;
    return NO;
}
static void MM5EInstallDynamicX(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.springboard"]) return;
    if (!MM5EDXAnyOn()) {
        // 全关:停 timer/displayLink、压住已注册 element,
        // 且不装通知钩/观察者(已装的钩子内部按开关走原逻辑;
        // 从未开过时进程里不留任何 DynamicX 钩子)。
        [mm5eDXTimer invalidate];
        mm5eDXTimer = nil;
        [mm5eDXDisplayLink invalidate];
        mm5eDXDisplayLink = nil;
        mm5eDXFPS = 0;
        for (NSNumber *kindNum in mm5eDXElements.allKeys)
            MM5EDXElementSetSuppressed(mm5eDXElements[kindNum], NULL,
                                       YES);
        return;
    }
    // 通知钩只在通知模块开时装(签名校验 v@:@ / v@:@@)。
    if (MMOnDefaultOff(MM5EDXKeys()[MM5EDXNotification])) {
        Class dispatcher = objc_getClass("NCNotificationDispatcher");
        if (dispatcher) {
            SEL sel = NSSelectorFromString(
                @"postNotificationWithRequest:");
            if (MM5ESignatureMatches(dispatcher, sel, @[@"v", @"@"]))
                MMSwizzle(dispatcher, sel,
                          (IMP)MM5EDXPostNotification,
                          &mm5eOrigPostNotification);
            SEL sel2 = NSSelectorFromString(
                @"postNotificationWithRequest:options:");
            if (MM5ESignatureMatches(dispatcher, sel2,
                                     @[@"v", @"@", @"@"]))
                MMSwizzle(dispatcher, sel2,
                          (IMP)MM5EDXPostNotificationOptions,
                          &mm5eOrigPostNotificationOptions);
        }
    }
    static dispatch_once_t observerOnce;
    dispatch_once(&observerOnce, ^{
        [[NSNotificationCenter defaultCenter]
            addObserver:MM5EDXObserver()
               selector:@selector(mm5e_stateChanged:)
                   name:NSProcessInfoPowerStateDidChangeNotification
                 object:nil];
    });
    // 1 秒轮询仲裁:兼作 aperture 晚出现重试;全关时 tick
    // 自停,重开时此处重建。
    if (!mm5eDXTimer) {
        mm5eDXTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                       repeats:YES
                                                         block:^(NSTimer *t) {
            MM5EDXTick();
        }];
    }
    MM5EDXTick();
}

#pragma mark - 入口

// 幂等、无 ctor:按 bundleID 分流,同一进程只装对应段;
// MMSwizzle/MMAddMethod/动态类/定时器均幂等,宿主可在
// ctor/prefschanged/延迟重试反复调用补装晚加载的私有类。
void MMInstallBatch5E(void) {
    NSString *bundleID = MMBundleID();
    if ([bundleID isEqualToString:@"com.apple.Preferences"]) {
        MM5EInstallHideSerial();
    } else if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        MM5EInstallLiquidSiri();
        MM5EInstallDynamicX();
    } else if (MM5EIsSiriProcess()) {
        MM5EInstallLiquidSiri();
    }
}
