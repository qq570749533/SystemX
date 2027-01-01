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

static id MM5EMsg(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}
static BOOL MM5EMsgBool(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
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
        if ([cls respondsToSelector:sel]) {
            id obj = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
            if (obj) return obj;
        }
    }
    return nil;
}
static id MM5EIvar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    return ivar ? object_getIvar(obj, ivar) : nil;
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
// specifier.identifier 替换 detail;BatteryHealthUIController 最大
// 容量;PSGSWVersionDetailCell 标题/摘要;PSGResetPrefController
// fullErase 行手势 + deviceFullErase: 拦截弹菜单。
// identifier 别名表 approx:关于页 specifier 多为程序化创建,
// identifier 命名各 iOS 版本不一,故精确别名 + 归一化关键词兜底;
// 匹配不到就不替换(不误伤)。WARRANTY 为任务给定 identifier。

static IMP mm5eOrigAboutCell;
static IMP mm5eOrigBatteryCell;
static IMP mm5eOrigResetCell;
static IMP mm5eOrigDeviceFullErase;
static IMP mm5eOrigSWTitleSetter, mm5eOrigSWTitleGetter;
static IMP mm5eOrigSWSummarySetter, mm5eOrigSWSummaryGetter;

// identifier(小写去非字母数字) -> hs 文本键。
static NSDictionary<NSString *, NSString *> *MM5EAboutAliases(void) {
    static NSDictionary *aliases;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        aliases = @{
            @"name": @"hsDeviceName", @"devicename": @"hsDeviceName",
            @"device": @"hsDeviceName",
            @"softwareversion": @"hsSoftware", @"version": @"hsSoftware",
            @"iosversion": @"hsSoftware", @"software": @"hsSoftware",
            @"modelname": @"hsModelName", @"model": @"hsModelName",
            @"modelnumber": @"hsModelNum", @"modelnum": @"hsModelNum",
            @"serialnumber": @"hsSerialNum", @"serial": @"hsSerialNum",
            @"serialnum": @"hsSerialNum",
            @"network": @"hsNetwork",
            @"songs": @"hsSongs", @"song": @"hsSongs",
            @"videos": @"hsVideos", @"video": @"hsVideos",
            @"photos": @"hsPhotos", @"photo": @"hsPhotos",
            @"applications": @"hsApps", @"apps": @"hsApps",
            @"application": @"hsApps",
            @"capacity": @"hsCapacity", @"totalcapacity": @"hsCapacity",
            @"available": @"hsAvailable",
            @"availablecapacity": @"hsAvailable",
            @"carrier": @"hsCarrier", @"carrierversion": @"hsCarrier",
            @"wifiaddress": @"hsWifi", @"wifi": @"hsWifi",
            @"wifimac": @"hsWifi",
            @"bluetoothaddress": @"hsBluetooth",
            @"bluetooth": @"hsBluetooth", @"bluetoothmac": @"hsBluetooth",
            @"imei": @"hsIMEI", @"imei2": @"hsIMEI",
            @"iccid": @"hsICCID", @"meid": @"hsMEID",
            @"modemfirmware": @"hsModem", @"modem": @"hsModem",
            @"baseband": @"hsModem",
            @"eid": @"hsEID",
            @"carrierlock": @"hsCarrierLock", @"simlock": @"hsCarrierLock",
            @"lockstatus": @"hsCarrierLock",
            @"warranty": @"hsWarrantyDate",
        };
    });
    return aliases;
}
static NSString *MM5ENormalizeID(NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]]) return @"";
    NSMutableString *out = [NSMutableString string];
    NSString *lower = identifier.lowercaseString;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
            [out appendFormat:@"%C", c];
    }
    return out;
}
// identifier -> hs 键;WARRANTY 单独由调用方处理 text/detail 双替换。
static NSString *MM5EAboutKeyForIdentifier(NSString *identifier) {
    NSString *norm = MM5ENormalizeID(identifier);
    if (!norm.length) return nil;
    NSString *key = MM5EAboutAliases()[norm];
    if (key) return key;
    // 关键词兜底(顺序敏感:先具体后宽泛,防 model 吞 modelnumber)。
    static NSArray<NSArray<NSString *> *> *rules;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rules = @[
            @[@"serial", @"hsSerialNum"], @[@"imei", @"hsIMEI"],
            @[@"iccid", @"hsICCID"], @[@"meid", @"hsMEID"],
            @[@"carrierlock", @"hsCarrierLock"],
            @[@"modelnumber", @"hsModelNum"],
            @[@"modelname", @"hsModelName"],
            @[@"software", @"hsSoftware"], @[@"version", @"hsSoftware"],
            @[@"devicename", @"hsDeviceName"],
            @[@"wifi", @"hsWifi"], @[@"bluetooth", @"hsBluetooth"],
            @[@"modem", @"hsModem"], @[@"baseband", @"hsModem"],
            @[@"capacity", @"hsCapacity"], @[@"available", @"hsAvailable"],
            @[@"carrier", @"hsCarrier"], @[@"network", @"hsNetwork"],
            @[@"song", @"hsSongs"], @[@"video", @"hsVideos"],
            @[@"photo", @"hsPhotos"], @[@"application", @"hsApps"],
            @[@"eid", @"hsEID"], @[@"model", @"hsModelName"],
        ];
    });
    for (NSArray<NSString *> *rule in rules)
        if ([norm containsString:rule[0]]) return rule[1];
    return nil;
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
    if ([MM5ENormalizeID(identifier) isEqualToString:@"warranty"]) {
        // WARRANTY:text=hsWarrantyTxt,detail=hsWarrantyDate,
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
    // 最大容量行:identifier 含 maximumcapacity/maxcapacity,或标题
    // 含「最大容量」/Maximum Capacity(approx 双判)。
    id specifier = MM5ESpecifierForCell(self, cell, indexPath);
    NSString *norm = MM5ENormalizeID(MM5ESpecifierIdentifier(specifier));
    NSString *title = cell.textLabel.text ?: @"";
    BOOL isMax = [norm containsString:@"maximumcapacity"] ||
                 [norm containsString:@"maxcapacity"] ||
                 [title containsString:@"最大容量"] ||
                 [title.lowercaseString containsString:@"maximum capacity"];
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
// releaseNotesSummaryString=hsSummary。setter 拦截替换 + getter
// 兜底(值在 hook 安装前已设时 getter 仍返回替换值)。
static void MM5ESWTitleSetter(id self, SEL _cmd, NSString *value) {
    if (MMOnDefaultOff(kMM5EHideSerial)) {
        NSString *replacement = MM5EText(@"hsVersion");
        if (replacement) value = replacement;
    }
    if (mm5eOrigSWTitleSetter)
        ((void (*)(id, SEL, id))mm5eOrigSWTitleSetter)(self, _cmd, value);
}
static NSString *MM5ESWTitleGetter(id self, SEL _cmd) {
    if (MMOnDefaultOff(kMM5EHideSerial)) {
        NSString *replacement = MM5EText(@"hsVersion");
        if (replacement) return replacement;
    }
    return mm5eOrigSWTitleGetter
        ? ((NSString * (*)(id, SEL))mm5eOrigSWTitleGetter)(self, _cmd)
        : nil;
}
static void MM5ESWSummarySetter(id self, SEL _cmd, NSString *value) {
    if (MMOnDefaultOff(kMM5EHideSerial)) {
        NSString *replacement = MM5EText(@"hsSummary");
        if (replacement) value = replacement;
    }
    if (mm5eOrigSWSummarySetter)
        ((void (*)(id, SEL, id))mm5eOrigSWSummarySetter)(self, _cmd, value);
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

// PSGResetPrefController:fullErase 行加手势 + deviceFullErase: 拦截,
// 两类入口都弹 actionSheet 标题「隐藏序列号」:activation 开时有
// 「进入激活模式」(删 purplebuddy plist + 用户空间重启),恒有
// 「用户空间重启」/「取消」。手势用长按(approx,原版触发方式未
// 给定;长按不干扰原行点击进入抹掉确认)。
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
                         message:nil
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
                                 UILongPressGestureRecognizer *gesture) {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    if (!MMOnDefaultOff(kMM5EHideSerial)) return;
    MM5EShowHideSerialSheet((UIViewController *)self, gesture.view);
}
static BOOL MM5EIsFullEraseRow(id controller, UITableViewCell *cell,
                               NSIndexPath *indexPath) {
    id specifier = MM5ESpecifierForCell(controller, cell, indexPath);
    NSString *norm = MM5ENormalizeID(MM5ESpecifierIdentifier(specifier));
    if ([norm containsString:@"fullerase"] ||
        [norm containsString:@"eraseall"] ||
        [norm isEqualToString:@"erase"])
        return YES;
    NSString *title = cell.textLabel.text ?: @"";
    return [title containsString:@"抹掉所有内容"] ||
           [title.lowercaseString
               containsString:@"erase all content"];
}
static UITableViewCell *MM5EResetCell(id self, SEL _cmd,
                                      UITableView *tableView,
                                      NSIndexPath *indexPath) {
    UITableViewCell *cell = mm5eOrigResetCell
        ? ((UITableViewCell * (*)(id, SEL, id, id))mm5eOrigResetCell)(
              self, _cmd, tableView, indexPath)
        : nil;
    if (!cell || !MMOnDefaultOff(kMM5EHideSerial)) return cell;
    if (!MM5EIsFullEraseRow(self, cell, indexPath)) return cell;
    if (objc_getAssociatedObject(cell, &kMM5EFullEraseGestureKey))
        return cell; // 已加过,防 cell 复用叠加手势
    UILongPressGestureRecognizer *gesture =
        [[UILongPressGestureRecognizer alloc]
            initWithTarget:self
                    action:@selector(mm5e_fullEraseGesture:)];
    gesture.minimumPressDuration = 0.5;
    [cell addGestureRecognizer:gesture];
    objc_setAssociatedObject(cell, &kMM5EFullEraseGestureKey, gesture,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return cell;
}
// deviceFullErase:(approx 签名 id specifier):开启时拦截弹菜单,
// 不走原抹掉流程;关闭走原逻辑。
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
        MMSwizzle(swCell, NSSelectorFromString(@"setTitleLabelString:"),
                  (IMP)MM5ESWTitleSetter, &mm5eOrigSWTitleSetter);
        MMSwizzle(swCell, NSSelectorFromString(@"titleLabelString"),
                  (IMP)MM5ESWTitleGetter, &mm5eOrigSWTitleGetter);
        MMSwizzle(swCell,
                  NSSelectorFromString(@"setReleaseNotesSummaryString:"),
                  (IMP)MM5ESWSummarySetter, &mm5eOrigSWSummarySetter);
        MMSwizzle(swCell,
                  NSSelectorFromString(@"releaseNotesSummaryString"),
                  (IMP)MM5ESWSummaryGetter, &mm5eOrigSWSummaryGetter);
    }
    Class reset = objc_getClass("PSGResetPrefController");
    if (reset) {
        MMAddMethod(reset, @selector(mm5e_fullEraseGesture:),
                    (IMP)MM5EFullEraseGesture, "v@:@");
        MMSwizzle(reset,
                  @selector(tableView:cellForRowAtIndexPath:),
                  (IMP)MM5EResetCell, &mm5eOrigResetCell);
        MMSwizzle(reset, NSSelectorFromString(@"deviceFullErase:"),
                  (IMP)MM5EDeviceFullErase, &mm5eOrigDeviceFullErase);
    }
    // 私有类可能晚加载:未装上的段靠宿主延迟重试 MMInstallBatch5E
    // 补装(MMSwizzle 幂等,重复调用无副作用)。
}

#pragma mark - 2. LiquidSiri(简化版,SpringBoard + SiriViewService)
// 简化版注明:原版液态 Siri 的完整流体/折射效果未复刻;此处只在
// SiriUIBackgroundBlurViewController viewDidAppear: 时叠加全屏边缘
// 发光(边框渐变 layer + 脉冲动画),保留原生球不改;viewWillDisappear
// 移除。SUICOrbView setPowerLevel: 存电平调发光强度(approx 签名
// float,电平归一化钳制 0-1;若真机签名为 double 需改一处)。
// 发光视图不拦截触摸(userInteractionEnabled=NO)。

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
static void MM5EOrbSetPowerLevel(id self, SEL _cmd, float level) {
    if (mm5eOrigOrbSetPowerLevel)
        ((void (*)(id, SEL, float))mm5eOrigOrbSetPowerLevel)(self, _cmd,
                                                             level);
    if (!MMOnDefaultOff(kMM5ELiquidSiri)) return;
    // 电平量纲 approx:>1 时按百分比/分贝粗归一,钳制 0-1。
    float normalized = level;
    if (normalized > 1.0f && normalized <= 100.0f) normalized /= 100.0f;
    mm5eOrbPowerLevel = MAX(0.0f, MIN(1.0f, normalized));
    MM5EApplyGlowIntensity(mm5eActiveGlowView);
}

static BOOL MM5EIsSiriProcess(void) {
    NSString *bundleID = MMBundleID();
    if ([bundleID isEqualToString:@"com.apple.springboard"] ||
        [bundleID isEqualToString:@"com.apple.SiriViewService"])
        return YES;
    // bundle id approx 兜底:可执行文件名含 SiriViewService。
    NSString *exe = [NSBundle mainBundle].executablePath ?: @"";
    return [exe.lastPathComponent containsString:@"SiriViewService"];
}
static void MM5EInstallLiquidSiri(void) {
    if (!MM5EIsSiriProcess()) return;
    Class blur = objc_getClass("SiriUIBackgroundBlurViewController");
    if (blur) {
        MMSwizzle(blur, @selector(viewDidAppear:),
                  (IMP)MM5ESiriDidAppear, &mm5eOrigSiriDidAppear);
        MMSwizzle(blur, @selector(viewWillDisappear:),
                  (IMP)MM5ESiriWillDisappear, &mm5eOrigSiriWillDisappear);
    }
    Class orb = objc_getClass("SUICOrbView");
    if (orb)
        MMSwizzle(orb, NSSelectorFromString(@"setPowerLevel:"),
                  (IMP)MM5EOrbSetPowerLevel, &mm5eOrigOrbSetPowerLevel);
}

#pragma mark - 3. DynamicX(SpringBoard,八开关)
// 动态创建 SAElement 子类(objc_allocateClassPair + class_addMethod
// 必要方法)注册到 SBSystemApertureViewController registerElement:。
// SAElement / element 协议方法集 approx(elementIdentifier /
// leadingView / trailingView / suppressed 等为常见形态,真机若
// 协议不同需按头文件调整方法集);SAElement 类不存在时退化为
// NSObject 子类(approx,registerElement: 可能拒绝)。
// 岛占用仲裁简化单例:静态仲裁器按优先级只放行一个 element,
// 其余 suppressed;瞬时模块(通知/方向/蓝牙变化)带有效期,
// 持久模块(温度/FPS)仅在无更高优先级时占岛。任一开关开才注册
// 对应 element,关则 suppressed(已注册不注销,靠 suppressed 隐藏)。
// 状态源:方向锁 SBOrientationLockManager、手电
// SBUIFlashlightController、低电量 NSProcessInfo、温度 IOKit
// IOPMPowerSource Temperature(dlopen)、蓝牙 BluetoothManager
// connectedDevices、下载 LSApplicationWorkspace observer+轮询、
// FPS CADisplayLink 计数、通知 NCNotificationDispatcher
// postNotificationWithRequest: 拦截显示标题。全部 approx 兜底:
// 状态源取不到时显示占位文案,不崩、不误占岛(持久模块除外)。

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
    NSInteger kind = MM5EDXElementKind(self);
    if (kind < 0 || kind >= MM5EDXKindCount) kind = 0;
    return MM5EDXIdentifiers()[(NSUInteger)kind];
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
static UIView *MM5EDXElementLeadingView(id self, SEL _cmd) {
    Ivar ivar = class_getInstanceVariable([self class], "_mm5eLeading");
    UIImageView *view = ivar ? object_getIvar(self, ivar) : nil;
    if (!view) {
        view = [[UIImageView alloc]
            initWithFrame:CGRectMake(0, 0, 20, 20)];
        view.contentMode = UIViewContentModeScaleAspectFit;
        view.tintColor = [UIColor whiteColor];
        if (ivar) { object_setIvar(self, ivar, view); objc_setAssociatedObject(self, "_mm5eLeading", view, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    }
    return view;
}
static UIView *MM5EDXElementTrailingView(id self, SEL _cmd) {
    Ivar ivar = class_getInstanceVariable([self class], "_mm5eTrailing");
    UILabel *label = ivar ? object_getIvar(self, ivar) : nil;
    if (!label) {
        label = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 90, 20)];
        label.font = [UIFont systemFontOfSize:13
                                       weight:UIFontWeightSemibold];
        label.textColor = [UIColor whiteColor];
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        if (ivar) { object_setIvar(self, ivar, label); objc_setAssociatedObject(self, "_mm5eTrailing", label, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    }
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
    Class superclass = objc_getClass("SAElement") ?: [NSObject class];
    Class cls = objc_allocateClassPair(superclass, "MM5EDynamicXElement", 0);
    if (!cls) return nil;
    class_addIvar(cls, "_mm5eKind", sizeof(NSInteger),
                  log2(sizeof(NSInteger)), @encode(NSInteger));
    class_addIvar(cls, "_mm5eSuppressed", sizeof(BOOL),
                  log2(sizeof(BOOL)), @encode(BOOL));
    class_addIvar(cls, "_mm5eLeading", sizeof(id), log2(sizeof(id)), "@");
    class_addIvar(cls, "_mm5eTrailing", sizeof(id), log2(sizeof(id)), "@");
    // 必要方法集(approx):标识/左右视图/suppressed/布局。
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
                    (IMP)MM5EDXElementSuppressed, "c@:");
    class_addMethod(cls, @selector(isSuppressed),
                    (IMP)MM5EDXElementSuppressed, "c@:");
    class_addMethod(cls, @selector(setSuppressed:),
                    (IMP)MM5EDXElementSetSuppressed, "v@:c");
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
                    (IMP)MM5EDXElementBoolNo, "c@:");
    class_addMethod(cls, @selector(mm5e_updateText:symbol:),
                    (IMP)MM5EDXElementUpdate, "v@:@@");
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
    Class cls = objc_getClass("SBOrientationLockManager");
    id manager = MM5EShared(cls);
    BOOL locked = NO, known = NO;
    for (NSString *name in @[@"isLocked", @"locked",
                             @"orientationLockEnabled", @"isLockEnabled"]) {
        SEL sel = NSSelectorFromString(name);
        if (manager && [manager respondsToSelector:sel]) {
            locked = ((BOOL (*)(id, SEL))objc_msgSend)(manager, sel);
            known = YES;
            break;
        }
    }
    if (!known) { // approx 兜底:设备方向文案,不误报锁定
        *text = @"方向";
        *symbol = @"lock.rotation";
        return NO;
    }
    MM5EDXNoteState(MM5EDXOrientation, @(locked), 3.0);
    *text = locked ? @"方向锁定" : @"方向解锁";
    *symbol = locked ? @"lock.rotation" : @"lock.open.rotation";
    return MM5EDXTransientActive(MM5EDXOrientation);
}
static BOOL MM5EDXFlashlightState(NSString **text, NSString **symbol) {
    Class cls = objc_getClass("SBUIFlashlightController");
    id controller = MM5EShared(cls);
    float level = 0;
    BOOL known = NO;
    for (NSString *name in @[@"level", @"flashlightLevel",
                             @"currentLevel"]) {
        SEL sel = NSSelectorFromString(name);
        if (controller && [controller respondsToSelector:sel]) {
            // approx 签名 float;若为 double/NSInteger 需真机校正。
            level = ((float (*)(id, SEL))objc_msgSend)(controller, sel);
            known = YES;
            break;
        }
    }
    if (!known && controller &&
        [controller respondsToSelector:NSSelectorFromString(@"isOn")]) {
        level = MM5EMsgBool(controller,
                            NSSelectorFromString(@"isOn")) ? 1 : 0;
        known = YES;
    }
    BOOL on = known && level > 0.01f;
    *text = on ? (level <= 1.0f
                      ? [NSString stringWithFormat:@"手电筒 %.0f%%",
                                                   level * 100]
                      : @"手电筒开")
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
    // approx 兜底:热状态文案(取不到真实温度时)。
    switch ([NSProcessInfo processInfo].thermalState) {
        case NSProcessInfoThermalStateFair: *text = @"温度偏高"; break;
        case NSProcessInfoThermalStateSerious: *text = @"温度高"; break;
        case NSProcessInfoThermalStateCritical: *text = @"温度过高"; break;
        default: *text = @"温度正常"; break;
    }
    return YES; // 持久候选,优先级低
}
static BOOL MM5EDXBluetoothState(NSString **text, NSString **symbol) {
    *symbol = @"antenna.radiowaves.left.and.right";
    Class cls = objc_getClass("BluetoothManager");
    if (!cls) { // approx 框架路径,dlopen 后再找类
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager."
               "framework/BluetoothManager", RTLD_LAZY);
        cls = objc_getClass("BluetoothManager");
    }
    id manager = MM5EShared(cls);
    id devices = MM5EMsg(manager,
                         NSSelectorFromString(@"connectedDevices"));
    NSUInteger count = [devices respondsToSelector:@selector(count)]
        ? [devices count] : 0;
    MM5EDXNoteState(MM5EDXBluetooth, @(count), 3.0);
    *text = count ? [NSString stringWithFormat:@"蓝牙 %lu 台",
                                                (unsigned long)count]
                  : @"蓝牙未连接";
    return MM5EDXTransientActive(MM5EDXBluetooth);
}
static id MM5EDXWorkspace(void) {
    Class cls = objc_getClass("LSApplicationWorkspace");
    if (!cls) {
        dlopen("/System/Library/Frameworks/MobileCoreServices.framework/"
               "MobileCoreServices", RTLD_LAZY);
        cls = objc_getClass("LSApplicationWorkspace");
    }
    return MM5EShared(cls);
}
static BOOL MM5EDXDownloadState(NSString **text, NSString **symbol) {
    *symbol = @"arrow.down.circle.fill";
    id workspace = MM5EDXWorkspace();
    if (workspace && !mm5eDXObserverAdded) {
        // LSApplicationWorkspace observer 注册(approx,失败靠轮询)。
        SEL addSel = NSSelectorFromString(@"addObserver:");
        if ([workspace respondsToSelector:addSel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    workspace, addSel, MM5EDXObserver());
                mm5eDXObserverAdded = YES;
            } @catch (NSException *e) { mm5eDXObserverAdded = YES; }
        }
    }
    NSUInteger count = 0;
    for (NSString *name in @[@"installingApplications",
                             @"downloadingApplications",
                             @"applicationsBeingInstalled"]) {
        id apps = MM5EMsg(workspace, NSSelectorFromString(name));
        if ([apps respondsToSelector:@selector(count)]) {
            count = [apps count];
            break;
        }
    }
    *text = count ? [NSString stringWithFormat:@"下载中 %lu",
                                                (unsigned long)count]
                  : @"无下载";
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
    NSMutableArray<id> *candidates = [NSMutableArray arrayWithObject:request];
    for (NSString *name in @[@"content", @"bulletin", @"notification"]) {
        id sub = MM5EMsg(request, NSSelectorFromString(name));
        if (sub) [candidates addObject:sub];
    }
    for (id obj in candidates) {
        for (NSString *name in @[@"title", @"header", @"subtitle",
                                 @"message", @"body"]) {
            id value = MM5EMsg(obj, NSSelectorFromString(name));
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
static void MM5EDXEnsureRegistered(MM5EDynamicXKind kind) {
    if (!mm5eDXRegistered) mm5eDXRegistered = [NSMutableSet set];
    if ([mm5eDXRegistered containsObject:@(kind)]) return;
    id aperture = MM5EDXFindApertureVC();
    id element = MM5EDXElementForKind(kind);
    if (!aperture || !element) return; // 下个 tick 重试
    SEL sel = NSSelectorFromString(@"registerElement:");
    if (![aperture respondsToSelector:sel]) return;
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(aperture, sel, element);
        [mm5eDXRegistered addObject:@(kind)];
    } @catch (NSException *e) {
        // approx 协议不符时不反复抛:标记已试,靠 suppressed 兜底。
        [mm5eDXRegistered addObject:@(kind)];
    }
}

// 仲裁 tick(主线程,1 秒):开关开的模块确保注册、刷新文案;
// 最高优先级 active 模块 unsuppressed,其余/关的 suppressed。
static void MM5EDXTick(void) {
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

static void MM5EInstallDynamicX(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.springboard"]) return;
    Class dispatcher = objc_getClass("NCNotificationDispatcher");
    if (dispatcher) {
        MMSwizzle(dispatcher,
                  NSSelectorFromString(@"postNotificationWithRequest:"),
                  (IMP)MM5EDXPostNotification, &mm5eOrigPostNotification);
        MMSwizzle(dispatcher,
                  NSSelectorFromString(
                      @"postNotificationWithRequest:options:"),
                  (IMP)MM5EDXPostNotificationOptions,
                  &mm5eOrigPostNotificationOptions);
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserver:MM5EDXObserver()
               selector:@selector(mm5e_stateChanged:)
                   name:NSProcessInfoPowerStateDidChangeNotification
                 object:nil];
        // 1 秒轮询仲裁:兼作 aperture VC 晚出现/开关热开的重试。
        // 全关时 tick 仅查 8 个缓存开关即返回,开销可忽略。
        mm5eDXTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                       repeats:YES
                                                         block:^(NSTimer *t) {
            MM5EDXTick();
        }];
    });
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
