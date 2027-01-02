// Batch5E 并入实现(完整逆向对齐版):
//   HideSerialNumber com.wkk.hideserialnumber 1.0-4
//   LiquidSiri iya.iapple.siri 1.1.11-2(默认 effect=newSiri 边缘光)
//   DynamicX com.dynamicx.tweak 1.5.1(八模块)
// 接口:#import "MergedMore.h",导出 void MMInstallBatch5E(void),
// 幂等、无 ctor —— 宿主在 ctor/prefschanged/延迟重试时调用。
// 私有类一律 objc_getClass 动态查找;非 UIKit 框架不硬链
// (Metal/IOKit/BluetoothManager 用 dlopen+dlsym/objc_getClass)。
// 签名按真实类型声明,标量/结构体禁止写 id。
//
// 开关全部默认关(MMOnDefaultOff,缺键=关;原包默认开/缺键关的
// 差异为合并适配,见交付报告):
//   hideSerialEnabled / hideSerialActivation / hideSerialHideAll
//   liquidSiriEnabled
//   dynamicX{Orientation,Download,Bluetooth,Flashlight,Notification,
//            Temperature,LowPower,FPS}Enabled
// hs* 文本键自读 com.systembox 域/文件(缺键不替换,serial 例外
// 缺键=空格,同原版)。关闭任一开关:hook 走原逻辑、已上岛元素
// invalidate 释放、Siri 边缘层拆除,恢复原状。
#import <Foundation/Foundation.h>
#import "SBXProbe.h"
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
#import <sys/stat.h>
#import <sys/wait.h>
#import <fcntl.h>
#import "MergedMore.h"

void MMInstallBatch5E(void);

#pragma mark - 通用工具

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
    if (!obj || !sel || !MM5EReturnsObject(obj, sel)) return nil;
    @try { return ((id (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (NSException *e) { return nil; }
}
static BOOL MM5EMsgBool(id obj, SEL sel) {
    if (!obj || !sel || !MM5EReturnsBool(obj, sel)) return NO;
    @try { return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel); }
    @catch (NSException *e) { return NO; }
}
static id MM5EMsgObj(id obj, SEL sel, id arg) {
    if (!obj || !sel || !MM5EReturnsObject(obj, sel)) return nil;
    @try { return ((id (*)(id, SEL, id))objc_msgSend)(obj, sel, arg); }
    @catch (NSException *e) { return nil; }
}
// 对象 ivar 安全读(CI #205 DynamicX 野指针崩):类型须 @、偏移
// 须落在实例尺寸内;先 __unsafe_unretained 裸读指针值校验,
// 小整数/标量误读(<64K,如 layoutMode=2)绝不交 ARC retain。
// 真对象的所有权由 setter 强引用/dealloc 释放保证(见 element)。
static BOOL MM5EPlausibleObjectPtr(const void *ptr) {
    return ptr && (uintptr_t)ptr >= 0x10000;
}
static id MM5EIvar(id obj, const char *name) {
    if (!obj || !name) return nil;
    Class cls = object_getClass(obj);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') return nil;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 ||
        (size_t)offset + sizeof(void *) > class_getInstanceSize(cls))
        return nil;
    void *raw = *(void **)((char *)(__bridge void *)obj + offset);
    __unsafe_unretained id value = (__bridge id)raw;
    if (!MM5EPlausibleObjectPtr((__bridge const void *)value))
        return nil;
    return value;
}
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
        if ([want isEqualToString:@"@"] && [got hasPrefix:@"@"])
            continue;
        if ([want isEqualToString:@"q"] &&
            ([got isEqualToString:@"q"] || [got isEqualToString:@"l"] ||
             [got isEqualToString:@"i"]))
            continue;
        if (![got isEqualToString:want]) return NO;
    }
    return YES;
}
static BOOL MM5EHook(Class cls, SEL sel, IMP imp, IMP *origOut,
                     NSArray<NSString *> *expected) {
    if (!cls) return NO;
    if (expected && !MM5ESignatureMatches(cls, sel, expected))
        return NO;
    return MMSwizzle(cls, sel, imp, origOut);
}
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
static NSArray<NSString *> *MM5EPathCandidates(NSString *posixPath) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *jbroot = MM5EJBRoot();
    if (jbroot) [out addObject:[jbroot stringByAppendingString:posixPath]];
    [out addObject:[@"/var/jb" stringByAppendingString:posixPath]];
    // 扫描 .jbroot-* 目录:dladdr 推导失败时素材仍能找到,
    // 否则 metallib 素材加载失败、Siri 边缘层为空。
    for (NSString *entry in [[[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:
                @"/var/containers/Bundle/Application" error:nil]
            sortedArrayUsingSelector:@selector(compare:)])
        if ([entry hasPrefix:@".jbroot-"])
            [out addObject:[[@"/var/containers/Bundle/Application"
                stringByAppendingPathComponent:entry]
                stringByAppendingString:posixPath]];
    [out addObject:posixPath];
    return out;
}
static NSString *MM5EExistingPath(NSString *posixPath) {
    for (NSString *path in MM5EPathCandidates(posixPath))
        if (access(path.UTF8String, F_OK) == 0) return path;
    return nil;
}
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
static NSString *MM5EText(NSString *key) {
    id v = MM5EPrefs()[key];
    if ([v isKindOfClass:[NSNumber class]]) v = [v stringValue];
    if (![v isKindOfClass:[NSString class]]) return nil;
    return ((NSString *)v).length ? v : nil;
}
static BOOL MM5EInSpringBoard(void) {
    return [MMBundleID() isEqualToString:@"com.apple.springboard"];
}

#pragma mark - 1. HideSerialNumber(仅 Preferences)
// 原版 ctor 无条件装 hook,运行时 enabled 门控;合并版同(开关
// 默认关,关时全走原逻辑)。identifier 精确表(逆向实测):
//   NAME_CELL_ID / SW_VERSION_SPECIFIER(CF<1932.101) /
//   ProductVersion(CF>=1932.101) / ProductModelName /
//   ProductModel / SerialNumber / WARRANTY_DESCRIPTION /
//   NETWORK.1|.2 / SONGS / VIDEOS / PHOTOS / APPLICATIONS /
//   User Data Capacity / User Data Available /
//   CARRIER_VERSION.1|.2 / MACAddress / MACAddress_WLAN /
//   BTMACAddress / ModemIMEI.1|.2 / ICCID.1|.2 / MEID.1|.2 /
//   ModemVersion / EID / Carrier Lock
// hideAll 只空白 About 各项,不碰 version/summary/battery。
// serialNum 缺键默认空格;其余文本缺键/空串不替换。
// (原版 modelNum 空串误查 modelName 的 bug 不复刻 —— 有意修正。)

static IMP mm5eOrigAboutCell;
static IMP mm5eOrigBatteryCell;
static IMP mm5eOrigResetCell;
static IMP mm5eOrigChildFullErase;
static IMP mm5eOrigEraseListFullErase;
static IMP mm5eOrigSWTitle;
static IMP mm5eOrigSWSummary;

static BOOL MM5EHSOn(void) { return MMOnDefaultOff(@"hideSerialEnabled"); }
static BOOL MM5EHSHideAll(void) {
    return MMOnDefaultOff(@"hideSerialHideAll");
}
static NSString *MM5EHSValue(NSString *hsKey) {
    if (MM5EHSHideAll()) return @" ";
    NSString *v = MM5EText(hsKey);
    if (!v && [hsKey isEqualToString:@"hsSerialNum"]) return @" ";
    return v;
}
static NSString *MM5EHSAboutKey(NSString *identifier) {
    static NSDictionary *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{
            @"NAME_CELL_ID": @"hsDeviceName",
            @"ProductModelName": @"hsModelName",
            @"ProductModel": @"hsModelNum",
            @"SerialNumber": @"hsSerialNum",
            @"NETWORK.1": @"hsNetwork", @"NETWORK.2": @"hsNetwork",
            @"SONGS": @"hsSongs",
            @"VIDEOS": @"hsVideos",
            @"PHOTOS": @"hsPhotos",
            @"APPLICATIONS": @"hsApps",
            @"User Data Capacity": @"hsCapacity",
            @"User Data Available": @"hsAvailable",
            @"CARRIER_VERSION.1": @"hsCarrier",
            @"CARRIER_VERSION.2": @"hsCarrier",
            @"MACAddress": @"hsWifi",
            @"MACAddress_WLAN": @"hsWifi",
            @"BTMACAddress": @"hsBluetooth",
            @"ModemIMEI.1": @"hsIMEI", @"ModemIMEI.2": @"hsIMEI",
            @"ICCID.1": @"hsICCID", @"ICCID.2": @"hsICCID",
            @"MEID.1": @"hsMEID", @"MEID.2": @"hsMEID",
            @"ModemVersion": @"hsModem",
            @"EID": @"hsEID",
            @"Carrier Lock": @"hsCarrierLock",
        };
    });
    // iOS 16.5 的 CF 版本已高于 1932.101,但 About 仍用
    // SW_VERSION_SPECIFIER;两标识都认,不按 CF 二选一。
    if ([identifier isEqualToString:@"ProductVersion"] ||
        [identifier isEqualToString:@"SW_VERSION_SPECIFIER"])
        return @"hsSoftware";
    return table[identifier];
}
static NSString *MM5ECellIdentifier(id cell) {
    id specifier = MM5EMsg(cell, @selector(specifier));
    id identifier = MM5EMsg(specifier, @selector(identifier));
    return [identifier isKindOfClass:[NSString class]] ? identifier : nil;
}
static void MM5EHSSetDetail(id cell, NSString *value) {
    if (!value) return;
    id label = MM5EMsg(cell, @selector(detailTextLabel));
    if ([label isKindOfClass:[UILabel class]])
        ((UILabel *)label).text = value;
}
static id MM5EHSAboutCell(id self, SEL _cmd, UITableView *tv,
                          NSIndexPath *ip) {
    id cell = mm5eOrigAboutCell
        ? ((id (*)(id, SEL, id, id))mm5eOrigAboutCell)(self, _cmd, tv, ip)
        : nil;
    if (!cell || !MM5EHSOn()) return cell;
    @try {
        NSString *identifier = MM5ECellIdentifier(cell);
        if ([identifier isEqualToString:@"WARRANTY_DESCRIPTION"]) {
            NSString *txt = MM5EHSValue(@"hsWarrantyTxt");
            if (txt) {
                id label = MM5EMsg(cell, @selector(textLabel));
                if ([label isKindOfClass:[UILabel class]])
                    ((UILabel *)label).text = txt;
            }
            MM5EHSSetDetail(cell, MM5EHSValue(@"hsWarrantyDate"));
            return cell;
        }
        NSString *key = MM5EHSAboutKey(identifier);
        if (key) MM5EHSSetDetail(cell, MM5EHSValue(key));
    } @catch (NSException *e) {}
    return cell;
}
static id MM5EHSBatteryCell(id self, SEL _cmd, UITableView *tv,
                            NSIndexPath *ip) {
    id cell = mm5eOrigBatteryCell
        ? ((id (*)(id, SEL, id, id))mm5eOrigBatteryCell)(self, _cmd, tv, ip)
        : nil;
    if (!cell || !MM5EHSOn()) return cell;
    NSString *battery = MM5EText(@"hsBattery");
    if (!battery) return cell;
    @try {
        NSString *identifier = MM5ECellIdentifier(cell);
        if (!identifier) return cell;
        Class resCls = objc_getClass("BatteryUIResourceClass");
        NSString *compare = nil;
        if (resCls && MM5EMsgBool(resCls, @selector(inDemoMode))) {
            typedef CFTypeRef (*CopyFn)(CFStringRef, CFStringRef,
                                        CFStringRef, CFStringRef,
                                        CFStringRef);
            static CopyFn copyFn;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                copyFn = (CopyFn)dlsym(RTLD_DEFAULT,
                    "_CFPreferencesCopyValueWithContainer");
            });
            id container = MM5EMsg(resCls,
                NSSelectorFromString(@"containerPath"));
            if (copyFn && [container isKindOfClass:[NSString class]]) {
                CFTypeRef v = copyFn(CFSTR("BATTERY_HEALTH"),
                    CFSTR("com.apple.powerlogd"),
                    kCFPreferencesCurrentUser, kCFPreferencesAnyHost,
                    (__bridge CFStringRef)container);
                if (v) { CFRelease(v); return cell; }
            }
        } else if (resCls) {
            NSBundle *bundle = [NSBundle bundleForClass:resCls];
            compare = [bundle localizedStringForKey:
                @"MAXIMUM_CAPACITY_NAME" value:@"" table:@"BatteryUI"];
        }
        if (compare && [identifier isEqualToString:compare])
            MM5EHSSetDetail(cell, [battery stringByAppendingString:@"%"]);
    } @catch (NSException *e) {}
    return cell;
}
static id MM5EHSSWTitle(id self, SEL _cmd) {
    if (MM5EHSOn()) {
        NSString *v = MM5EText(@"hsVersion");
        if (v) return v;
    }
    return mm5eOrigSWTitle
        ? ((id (*)(id, SEL))mm5eOrigSWTitle)(self, _cmd) : nil;
}
static id MM5EHSSWSummary(id self, SEL _cmd) {
    if (MM5EHSOn()) {
        NSString *v = MM5EText(@"hsSummary");
        if (v) {
            return [NSString stringWithFormat:
                @"<html><head><meta name=\"supported-color-schemes\" "
                @"content=\"light dark\"><style>p.plain{font-family:"
                @"-apple-system;font-size:12px;color:secondaryLabel;}"
                @"</style></head><body><p class=\"plain\">%@</p>"
                @"</body></html>", v];
        }
    }
    return mm5eOrigSWSummary
        ? ((id (*)(id, SEL))mm5eOrigSWSummary)(self, _cmd) : nil;
}
static void MM5EHSRebootUserSpace(void) {
    NSString *path = MM5EExistingPath(@"/bin/launchctl");
    if (!path) return;
    const char *argv[] = { path.UTF8String, "reboot", "userspace", NULL };
    pid_t pid = 0;
    if (posix_spawn(&pid, path.UTF8String, NULL, NULL,
                    (char *const *)argv, NULL) == 0 && pid > 0)
        waitpid(pid, NULL, 4);
}
static void MM5EHSShowAlert(id presenter) {
    if (![presenter isKindOfClass:[UIViewController class]]) return;
    UIViewController *vc = presenter;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"隐藏序列号"
                         message:@"用户空间重启不会删除设备数据。"
                  preferredStyle:UIAlertControllerStyleActionSheet];
    [alert addAction:[UIAlertAction
        actionWithTitle:@"用户空间重启"
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *a) {
                    MM5EHSRebootUserSpace();
                }]];
    if (UIDevice.currentDevice.userInterfaceIdiom !=
        UIUserInterfaceIdiomPad) {
        [alert addAction:[UIAlertAction
            actionWithTitle:@"取消"
                      style:UIAlertActionStyleCancel
                    handler:nil]];
    }
    if (alert.popoverPresentationController) {
        UIView *view = vc.view;
        alert.popoverPresentationController.sourceView = view;
        alert.popoverPresentationController.sourceRect = CGRectMake(
            CGRectGetMidX(view.frame) - 60,
            view.frame.size.height - 50, 120, 50);
        alert.popoverPresentationController.permittedArrowDirections = 0;
    }
    alert.overrideUserInterfaceStyle =
        vc.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
            ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    [vc presentViewController:alert animated:YES completion:nil];
}
static void MM5EHSCustomAction(id self, SEL _cmd, id sender) {
    if (MM5EHSOn()) MM5EHSShowAlert(self);
}
static const void *kMM5EHSTapKey = &kMM5EHSTapKey;
static id MM5EHSResetCell(id self, SEL _cmd, UITableView *tv,
                          NSIndexPath *ip) {
    id cell = mm5eOrigResetCell
        ? ((id (*)(id, SEL, id, id))mm5eOrigResetCell)(self, _cmd, tv, ip)
        : nil;
    if (![cell isKindOfClass:[UIView class]]) return cell;
    @try {
        BOOL isFullErase = [MM5ECellIdentifier(cell)
            isEqualToString:@"fullErase"];
        UITapGestureRecognizer *tap =
            objc_getAssociatedObject(cell, kMM5EHSTapKey);
        if (isFullErase && MM5EHSOn()) {
            if (!tap) {
                tap = [[UITapGestureRecognizer alloc]
                    initWithTarget:self
                            action:@selector(customAction:)];
                [(UIView *)cell addGestureRecognizer:tap];
                objc_setAssociatedObject(cell, kMM5EHSTapKey, tap,
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        } else if (tap) {
            [(UIView *)cell removeGestureRecognizer:tap];
            objc_setAssociatedObject(cell, kMM5EHSTapKey, nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } @catch (NSException *e) {}
    return cell;
}
static void MM5EHSChildFullErase(id self, SEL _cmd, id sender) {
    if (MM5EHSOn()) { MM5EHSShowAlert(self); return; }
    if (mm5eOrigChildFullErase)
        ((void (*)(id, SEL, id))mm5eOrigChildFullErase)(self, _cmd, sender);
}
static void MM5EHSEraseListFullErase(id self, SEL _cmd, id sender) {
    if (MM5EHSOn()) { MM5EHSShowAlert(self); return; }
    if (mm5eOrigEraseListFullErase)
        ((void (*)(id, SEL, id))mm5eOrigEraseListFullErase)
            (self, _cmd, sender);
}
static BOOL mm5eHSBundleObserverInstalled;
static void MM5EHSInstallBattery(void) {
    Class cls = objc_getClass("BatteryHealthUIController");
    if (!cls) return;
    MM5EHook(cls, @selector(tableView:cellForRowAtIndexPath:),
             (IMP)MM5EHSBatteryCell, &mm5eOrigBatteryCell,
             @[@"@", @"@", @"@"]);
}
static void MM5EInstallHideSerial(void) {
    if (![MMBundleID() isEqualToString:@"com.apple.Preferences"])
        return;
    NSArray *cellSig = @[@"@", @"@", @"@"];
    MM5EHook(objc_getClass("PSGAboutController"),
             @selector(tableView:cellForRowAtIndexPath:),
             (IMP)MM5EHSAboutCell, &mm5eOrigAboutCell, cellSig);
    Class resetCls = objc_getClass("PSGResetPrefController");
    if (resetCls) {
        MMAddMethod(resetCls, @selector(customAction:),
                    (IMP)MM5EHSCustomAction, "v@:@");
        MM5EHook(resetCls, @selector(tableView:cellForRowAtIndexPath:),
                 (IMP)MM5EHSResetCell, &mm5eOrigResetCell, cellSig);
    }
    MM5EHook(objc_getClass("PSGResetPrefChildViewController"),
             @selector(deviceFullErase:),
             (IMP)MM5EHSChildFullErase, &mm5eOrigChildFullErase,
             @[@"v", @"@"]);
    MM5EHook(objc_getClass("PSGResetOrEraseListController"),
             @selector(deviceFullErase:),
             (IMP)MM5EHSEraseListFullErase, &mm5eOrigEraseListFullErase,
             @[@"v", @"@"]);
    Class swCls = objc_getClass("PSGSWVersionDetailCell");
    if (swCls) {
        MM5EHook(swCls, @selector(titleLabelString),
                 (IMP)MM5EHSSWTitle, &mm5eOrigSWTitle, @[@"@"]);
        MM5EHook(swCls, @selector(releaseNotesSummaryString),
                 (IMP)MM5EHSSWSummary, &mm5eOrigSWSummary, @[@"@"]);
    }
    MM5EHSInstallBattery();
    if (!mm5eHSBundleObserverInstalled) {
        mm5eHSBundleObserverInstalled = YES;
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
                        MM5EHSInstallBattery();
                    }];
    }
}

#pragma mark - 2. LiquidSiri(newSiri 边缘光)
// 原版双 effect:effect==siriAI 走玻璃球/编辑器/响应卡片,
// 否则(默认)newSiri 边缘光;包描述「Siri边缘运行发光,保留
// 原生球体」即 newSiri,合并版单开关实现 newSiri 全链:
//   SUICOrbView layoutSubviews:非 SAE 时以空白 CALayer 换掉
//     orb layer.mask(保留球体本体,去掉原生火焰遮罩),保存原
//     mask;SAE 原生边缘光活跃时恢复原 mask 并 dismiss 边缘层。
//   SUICOrbView setPowerLevel::记录电平喂边缘物理(原版同)。
//   SUICFlamesView/SiriUIFlamesView didMoveToWindow:弱跟踪
//     flames,轮询 delegate audioLevelForFlamesView:。
//   SiriUIBackgroundBlurViewController viewDidAppear:建边缘层
//     全屏 addSubview + startAnimating;will/didDisappear dismiss。
//   AFUISiriSAEEffectsViewController _beginAnimatingEdgeLight/
//     viewDidAppear:原生 SAE 边缘光接管,dismiss 自绘层;
//     viewDidDisappear 清 SAE 标记。
// 边缘层照原版 LSNewSiriView(iOS>=16 native 路径)完整对齐,
// 只用原素材 NewSiri.metallib + EdgeNoise.r8,无自绘 shader、
// 无描边 fallback、素材失败即空层:
//   _colorLayer(CAMetalLayer fmt90 BGR10_XR,opaque,drawable
//     为 bounds/8 低分辨率):LSColorVertex+LSColorFragment,
//     uniform=lights[11]+power+lightness,约 30fps 重绘;
//   _maskLayer(fmt115 RGBA16Float,非 opaque,compositingFilter
//     multiply,drawable=bounds pt 尺寸):LSEdgeVertex+
//     LSNewSiriMaskDisplayFragment,noise 3D 纹理 + contour
//     R32Float 距离场纹理,60fps;
//   本层 layer:setGain:2 / allowsLimitedHeadroom /
//     allowsHitTesting:NO + CAFilter colorMatrix diag(2,2,2,1)
//     inputAllowsGroup=NO(HDR 增益,原版同)。
//   两条管线均不开 alpha blending(原版同)。
// 物理照原版 LSSiriPhysicsInit/Tick/Advance:light(rate30,
// slowAudio=YES,isPad=zoning)与 edge(rate60)双状态,弹簧
// {value,velocity,acceleration,amount}、seeds 为
// ldexpf(arc4random&0x7fffffff,-31)*600-300、lights 由
// LSSiriNoise2(Perlin 置换表照原包)生成。
// contour 照原版 LSNewSiriContourDistances:系统
// _boundingPathUtilities 图像 -> Felzenszwalb EDT 有符号距离
// 场(内正外负,/width);_exclusionArea 严格内嵌时原版返回
// nil(contourEnabled=0,绑 1x1 fallback 纹理值 1)。
// 素材随包 layout/Library/Application Support/
// SystemBox.bundle/*.b64(base64,运行时解码;亦认同目录
// 明文与原版 LiquidSiri.bundle 路径),与原包逐字节一致。
// 近似项:iOS<16 原版走 MTKView compatible 管线
// (LSNewSiriVertex+LSNewSiriCompatibleFragment),合并版
// 统一 native 双层;iOS18 原生 shockwave 未移植,故
// flameScale 恒走无 shockwave 分支(0.5,reduceMotion 时 0);
// siriAI 玻璃球/LIVE_EDITOR/响应卡片未移植(单开关无 effect
// 选择)。

static BOOL MM5ELSOn(void) {
    if (MMOnDefaultOff(@"liquidSiriEnabled")) return YES;
    id v = MM5EPrefs()[@"liquidSiriEnabled"];
    if ([v isKindOfClass:[NSNumber class]] ||
        [v isKindOfClass:[NSString class]])
        return [v boolValue];
    return NO;
}
static float mm5eLSPower;
// 原版全局 flag(0x56388):LSNativeNewSiriAvailable 恒 YES
// 置位,SAE 真活跃 dismiss 置位,SAE didDisappear 清零;
// orb layout flag=YES 恢复原生 mask,=NO 才换空白 mask。
static BOOL mm5eLSRestoreOrbMask = YES;
static __weak UIViewController *mm5eLSSAEViewController;
static __weak UIView *mm5eLSFlamesView;
static NSHashTable *mm5eLSEdgeViews;
static NSHashTable *mm5eLSOrbs;
static const void *kMM5ELSOrigMaskKey = &kMM5ELSOrigMaskKey;
static const void *kMM5ELSEdgeKey = &kMM5ELSEdgeKey;

// float -> IEEE half 位模式(uniform 中 half 字段填充)
static uint16_t MM5EHalfBits(float v) {
    uint32_t x;
    memcpy(&x, &v, 4);
    uint32_t sign = (x >> 16) & 0x8000;
    int exp = (int)((x >> 23) & 0xff) - 112;
    uint32_t frac = x & 0x7fffff;
    if (exp >= 31) return (uint16_t)(sign | 0x7c00);
    if (exp <= 0) {
        if (exp < -10) return (uint16_t)sign;
        frac |= 0x800000;
        uint32_t shift = (uint32_t)(14 - exp);
        uint32_t halfFrac = frac >> shift;
        if ((frac >> (shift - 1)) & 1) halfFrac++;
        return (uint16_t)(sign | halfFrac);
    }
    if (frac & 0x1000) {
        frac += 0x2000;
        if (frac & 0x800000) { frac = 0; exp++; }
    }
    return (uint16_t)(sign | ((uint32_t)exp << 10) | (frac >> 13));
}
static float MM5EHalfFloat(uint16_t h) {
    uint32_t sign = (uint32_t)(h & 0x8000) << 16;
    int exp = (h >> 10) & 0x1f;
    uint32_t frac = h & 0x3ff;
    uint32_t x;
    if (exp == 0) {
        if (!frac) { x = sign; }
        else {
            exp = 1;
            while (!(frac & 0x400)) { frac <<= 1; exp--; }
            frac &= 0x3ff;
            x = sign | ((uint32_t)(exp + 112) << 23) | (frac << 13);
        }
    } else if (exp == 31) {
        x = sign | 0x7f800000 | (frac << 13);
    } else {
        x = sign | ((uint32_t)(exp + 112) << 23) | (frac << 13);
    }
    float v;
    memcpy(&v, &x, 4);
    return v;
}
// 素材读取:SystemBox.bundle 明文/.b64 优先,原版
// LiquidSiri.bundle 明文兜底;路径经 jbroot 候选解析。
static NSData *MM5ELSAssetData(NSString *name) {
    NSArray<NSString *> *dirs = @[
        @"/Library/Application Support/SystemBox.bundle/",
        @"/Library/Application Support/LiquidSiri.bundle/"];
    for (NSString *dir in dirs) {
        for (NSString *suffix in @[@"", @".b64"]) {
            NSString *posix = [dir stringByAppendingString:
                [name stringByAppendingString:suffix]];
            NSString *path = MM5EExistingPath(posix);
            if (!path) continue;
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (!data.length) continue;
            if (!suffix.length) return data;
            NSString *b64 = [[NSString alloc]
                initWithData:data encoding:NSUTF8StringEncoding];
            NSData *decoded = [[NSData alloc]
                initWithBase64EncodedString:b64
                options:NSDataBase64DecodingIgnoreUnknownCharacters];
            if (decoded.length) return decoded;
        }
    }
    return nil;
}

#pragma mark LiquidSiri 物理(原版 LSSiriPhysics*)
typedef struct {
    float value, velocity, acceleration, amount;
} MM5ELSSpring;
typedef struct {
    uint64_t rate;
    int32_t maxIterations;
    float tickDelta, energyModifier, micPower;
    float seeds[33];
    float rotation;
    BOOL drawingLastFrame, reduceMotion;
    uint8_t commonPadding[6];
    MM5ELSSpring flame, on, volume, glow;
    uint64_t zoning;
    BOOL buddy, slowAudio;
    uint8_t pad2[2];
    MM5ELSSpring energy, lightness;
    float flameSize, baseRotationModifier, extraRotationModifier;
    float lights[11][2];
} MM5ELSPhysics;
_Static_assert(sizeof(MM5ELSPhysics) == 376, "physics size");
_Static_assert(offsetof(MM5ELSPhysics, volume) == 0xc8, "volume");
_Static_assert(offsetof(MM5ELSPhysics, energy) == 0xf4, "energy");
_Static_assert(offsetof(MM5ELSPhysics, lightness) == 0x104,
               "lightness");
_Static_assert(offsetof(MM5ELSPhysics, lights) == 0x120, "lights");

// 原版 LSSiriNoise2 置换表(原包 __const 逐字节)
static const uint8_t mm5eLSNoisePerm[256] = {
    151,160,137,91,90,15,131,13,201,95,96,53,194,233,7,225,
    140,36,103,30,69,142,8,99,37,240,21,10,23,190,6,148,
    247,120,234,75,0,26,197,62,94,252,219,203,117,35,11,32,
    57,177,33,88,237,149,56,87,174,20,125,136,171,168,68,175,
    74,165,71,134,139,48,27,166,77,146,158,231,83,111,229,122,
    60,211,133,230,220,105,92,41,55,46,245,40,244,102,143,54,
    65,25,63,161,1,216,80,73,209,76,132,187,208,89,18,169,
    200,196,135,130,116,188,159,86,164,100,109,198,173,186,3,64,
    52,217,226,250,124,123,5,202,38,147,118,126,255,82,85,212,
    207,206,59,227,47,16,58,17,182,189,28,42,223,183,170,213,
    119,248,152,2,44,154,163,70,221,153,101,155,167,43,172,9,
    129,22,39,253,19,98,108,110,79,113,224,232,178,185,112,104,
    218,246,97,228,251,34,242,193,238,210,144,12,191,179,162,241,
    81,51,145,235,249,14,239,107,49,192,214,31,181,199,106,157,
    184,84,204,176,115,121,50,45,127,4,150,254,138,236,205,93,
    222,114,67,29,24,72,243,141,128,195,78,66,215,61,156,180};
static float MM5ELSNoiseGrad(uint8_t hash, float dx, float dy) {
    float a = (hash & 4) ? dy : dx;
    float b = (hash & 4) ? dx : dy;
    return ((hash & 1) ? -a : a) + ((hash & 2) ? 2.0f : -2.0f) * b;
}
static float MM5ELSNoise2(float x, float y) {
    int X = (int)floorf(x), Y = (int)floorf(y);
    float xf = x - (float)X, yf = y - (float)Y;
    uint8_t pY = mm5eLSNoisePerm[Y & 0xff];
    uint8_t pY1 = mm5eLSNoisePerm[(Y + 1) & 0xff];
    float g00 = MM5ELSNoiseGrad(
        mm5eLSNoisePerm[(X + pY) & 0xff], xf, yf);
    float g10 = MM5ELSNoiseGrad(
        mm5eLSNoisePerm[(X + 1 + pY) & 0xff], xf - 1, yf);
    float g01 = MM5ELSNoiseGrad(
        mm5eLSNoisePerm[(X + pY1) & 0xff], xf, yf - 1);
    float g11 = MM5ELSNoiseGrad(
        mm5eLSNoisePerm[(X + 1 + pY1) & 0xff], xf - 1, yf - 1);
    float u = xf * xf * xf * (xf * (xf * 6 - 15) + 10);
    float v = yf * yf * yf * (yf * (yf * 6 - 15) + 10);
    float bottom = g00 + u * (g10 - g00);
    float top = g01 + u * (g11 - g01);
    return (bottom + v * (top - bottom)) * 0.507f;
}
static void MM5ELSSpringStep(MM5ELSSpring *s, float target) {
    double delta = (double)target * s->amount +
                   (double)s->value * (1.0 - s->amount) - s->value;
    float d = (float)delta;
    if (d == 0) return;
    float dv = fminf(s->acceleration,
                     fmaxf(-s->acceleration, d - s->velocity));
    s->velocity += dv;
    if ((d > 0 && s->velocity > d) || (d < 0 && s->velocity < d))
        s->velocity = d;
    s->value += s->velocity;
}
static void MM5ELSPhysicsTick(MM5ELSPhysics *p) {
    float mic = p->micPower;
    float flameTarget = p->reduceMotion
        ? 0.7f : (float)(0.7 + 0.7 * (double)(mic * mic));
    MM5ELSSpringStep(&p->flame, flameTarget);
    MM5ELSSpringStep(&p->on, 1);
    p->flameSize = (float)((double)p->flame.value * 0.07);
    if (!p->drawingLastFrame)
        MM5ELSSpringStep(&p->volume, mic);
    if (p->buddy == 1) {
        MM5ELSSpringStep(&p->energy, 0);
        MM5ELSSpringStep(&p->lightness, p->energy.value);
    }
    float glowStep = fminf(p->tickDelta * p->volume.value *
                               (p->reduceMotion ? 0.3f : 2.5f),
                           p->tickDelta * 25);
    float glowTarget = fminf(
        p->volume.value + p->energyModifier *
            fmaxf(p->on.velocity * 20, 0),
        1.3f);
    MM5ELSSpringStep(&p->glow, glowTarget);
    double rot = (double)p->tickDelta * 0.7 *
                     p->baseRotationModifier +
                 (double)glowStep * 0.5 *
                     p->extraRotationModifier;
    if (p->reduceMotion)
        rot = fmin((float)rot * 0.4f, p->tickDelta * 0.6f);
    p->rotation += (float)rot;
}
static void MM5ELSPhysicsAdvance(MM5ELSPhysics *p, float dt) {
    int iterations = (int)(dt / p->tickDelta + 0.5f);
    if (iterations > p->maxIterations) iterations = p->maxIterations;
    if (iterations < 1) iterations = 1;
    for (int i = 0; i < iterations; i++) {
        MM5ELSPhysicsTick(p);
        if (p->drawingLastFrame) break;
    }
    float rot05 = p->rotation * 0.05f;
    for (int i = 0; i < 11; i++) {
        float angles[3];
        for (int j = 0; j < 3; j++)
            angles[j] = MM5ELSNoise2(
                            (float)(i * 3 + j) - 8.5f,
                            p->seeds[i * 3 + j] + rot05) *
                        12.566370964050293f;
        float s0, c0, s1, c1, s2, c2;
        __sincosf(angles[0], &s0, &c0);
        __sincosf(angles[1], &s1, &c1);
        __sincosf(angles[2], &s2, &c2);
        float lx = c2 * c1 - s0 * s1 * s2;
        float ly = -c0 * s2;
        if (p->zoning == 1) {
            ly *= 0.5f;
            if (i <= 2) lx = lx * 0.5f - 0.375f;
            else if (i <= 6) lx = lx * 0.5f + 0.375f;
            else lx = 150.0f;
        }
        p->lights[i][0] = lx * 1.1f;
        p->lights[i][1] = ly * 1.1f;
    }
}
static void MM5ELSPhysicsInit(MM5ELSPhysics *p, int rate, BOOL slow,
                              BOOL reduce, BOOL isPad,
                              const float *seeds) {
    memset(p, 0, sizeof(*p));
    p->rate = (uint64_t)rate;
    p->tickDelta = 1.0f / (float)rate;
    p->energyModifier = rate == 30 ? 0.3f : 0.2f;
    p->maxIterations = rate == 30 ? 2 : 1;
    p->reduceMotion = reduce;
    p->slowAudio = slow;
    p->zoning = isPad ? 1 : 0;
    p->baseRotationModifier = slow ? 0.5f : 1;
    p->extraRotationModifier = slow ? 0.8f : 1;
    memcpy(p->seeds, seeds, sizeof(p->seeds));
    float mult = rate == 30 ? 9 : 3;
    p->energy.acceleration = mult * (reduce ? 0.001f : 0.004f);
    p->energy.amount = 1 - (rate == 30
        ? (reduce ? 0.90368795f : 0.81450623f)
        : (reduce ? 0.95062506f : 0.9025f));
    p->lightness.acceleration = mult * (reduce ? 0.00075f : 0.003f);
    p->lightness.amount = 1 - (rate == 30
        ? (reduce ? 0.94133663f : 0.88529289f)
        : (reduce ? 0.97022504f : 0.9409f));
    p->glow.acceleration = mult * 0.009f;
    p->glow.amount = rate == 30 ? 0.31937504f : 0.5367496f;
    float onBase = rate == 30
        ? powf(slow ? 0.95f : 0.9f, 4)
        : (reduce ? 0.9025f : 0.81f);
    p->on.acceleration = (reduce ? 0.0015f : 0.006f) * mult;
    p->on.amount = 1 - onBase;
    p->flame.acceleration = p->on.acceleration;
    p->flame.amount = p->on.amount;
    // volume 弹簧:原版 helper,表按 slow 索引 4/0
    static const float volA[5] = {0.175f, 0.1f, 0.05f, 0.03f, 0.025f};
    static const float volB[5] = {0.009f, 0.006f, 0.004f, 0.003f,
                                  0.0025f};
    int idx = slow ? 4 : 0;
    float a = volA[idx];
    if (idx && reduce) a *= 0.5f;
    float rest = 1 - a;
    p->volume.amount = 1 - (rate == 30 ? powf(rest, 4) : rest * rest);
    p->volume.acceleration =
        volB[idx] * ((idx && reduce) ? 0.25f : 1) * mult;
}
// 原版 LSNewSiriAudioLevel:flames delegate 优先,否则 orb 电平
static float MM5ELSAudioLevel(void) {
    UIView *flames = mm5eLSFlamesView;
    if (flames) {
        id delegate = nil;
        SEL fdSel = NSSelectorFromString(@"flamesDelegate");
        SEL dSel = @selector(delegate);
        if ([flames respondsToSelector:fdSel])
            delegate = MM5EMsg(flames, fdSel);
        else if ([flames respondsToSelector:dSel])
            delegate = MM5EMsg(flames, dSel);
        SEL sel = NSSelectorFromString(@"audioLevelForFlamesView:");
        if (delegate && [delegate respondsToSelector:sel]) {
            char t = MM5EReturnType(delegate, sel);
            @try {
                if (t == 'f')
                    return ((float (*)(id, SEL, id))objc_msgSend)(
                        delegate, sel, flames);
                if (t == 'd')
                    return (float)((double (*)(id, SEL, id))
                                       objc_msgSend)(delegate, sel,
                                                     flames);
            } @catch (NSException *e) {}
        }
    }
    return mm5eLSPower;
}

#pragma mark LiquidSiri contour(原版 LSNewSiriContourDistances)
// Felzenszwalb 1D EDT(原版 0x115bc 同算法)
static void MM5ELSDT1D(const float *f, float *d, int n, int *v,
                       double *z) {
    if (n <= 0) return;
    v[0] = 0;
    z[0] = -1.0 / 0.0;
    z[1] = 1.0 / 0.0;
    int k = 0;
    for (int q = 1; q < n; q++) {
        double s;
        for (;;) {
            int vk = v[k];
            s = ((double)f[q] + (double)q * q -
                 ((double)f[vk] + (double)vk * vk)) /
                (2.0 * (q - vk));
            if (s > z[k] || k == 0) break;
            k--;
        }
        if (s <= z[k]) { // k==0 且 s<=z[0] 不可能(z=-inf),防御
            v[0] = q;
            z[0] = -1.0 / 0.0;
            z[1] = 1.0 / 0.0;
            k = 0;
            continue;
        }
        k++;
        v[k] = q;
        z[k] = s;
        z[k + 1] = 1.0 / 0.0;
    }
    k = 0;
    for (int q = 0; q < n; q++) {
        while (z[k + 1] < q) k++;
        int vk = v[k];
        d[q] = (float)((q - vk) * (q - vk) + f[vk]);
    }
}
// mask 字节:1=屏内(R<128),0=屏外;输出原版有符号距离/width
// (屏内负、屏外正,第一遍屏外恒 1/width)
static BOOL MM5ELSDistanceField(const uint8_t *mask, NSUInteger w,
                                NSUInteger h, float *out) {
    if (!mask || !w || !h || !out) return NO;
    NSUInteger gw = w + 2, gh = h + 2;
    NSUInteger maxDim = MAX(gw, gh);
    float *grid = malloc(gw * gh * sizeof(float));
    float *col = malloc(maxDim * sizeof(float));
    float *tmp = malloc(maxDim * sizeof(float));
    int *v = malloc(maxDim * sizeof(int));
    double *z = malloc((maxDim + 1) * sizeof(double));
    if (!grid || !col || !tmp || !v || !z) {
        free(grid); free(col); free(tmp); free(v); free(z);
        return NO;
    }
    const float INF = 1e12f;
    for (int pass = 0; pass < 2; pass++) {
        BOOL first = pass == 0;
        BOOL any = NO;
        for (NSUInteger y = 0; y < gh; y++) {
            for (NSUInteger x = 0; x < gw; x++) {
                BOOL inside = x >= 1 && x <= w && y >= 1 && y <= h;
                uint8_t byte = inside
                    ? mask[(y - 1) * w + (x - 1)] : 0;
                if (byte) any = YES;
                grid[y * gw + x] = first
                    ? (byte ? INF : 0)
                    : (byte ? 0 : INF);
                if (!inside) grid[y * gw + x] = INF;
            }
        }
        for (NSUInteger y = 0; y < gh; y++) {
            MM5ELSDT1D(grid + y * gw, tmp, (int)gw, v, z);
            memcpy(grid + y * gw, tmp, gw * sizeof(float));
        }
        for (NSUInteger x = 0; x < gw; x++) {
            for (NSUInteger y = 0; y < gh; y++)
                col[y] = grid[y * gw + x];
            MM5ELSDT1D(col, tmp, (int)gh, v, z);
            if (x >= 1 && x <= w) {
                for (NSUInteger y = 1; y <= h; y++) {
                    uint8_t byte = mask[(y - 1) * w + (x - 1)];
                    float dist = sqrtf(tmp[y]) - 0.5f;
                    if (first) {
                        out[(y - 1) * w + (x - 1)] = byte
                            ? -2.0f * dist / (float)w
                            : 1.0f / (float)w;
                    } else if (!byte) {
                        out[(y - 1) * w + (x - 1)] =
                            2.0f * dist / (float)w;
                    }
                }
            }
        }
        if (first && !any) break;
    }
    free(grid); free(col); free(tmp); free(v); free(z);
    return YES;
}
static NSData *MM5ELSContourDistances(UIWindow *window, double width,
                                      double height) {
    @try {
        if (!window || width < 1 || height < 1) return nil;
        UIScreen *screen = window.screen;
        if (screen == [UIScreen mainScreen]) {
            SEL exclSel = NSSelectorFromString(@"_exclusionArea");
            id excl = [screen respondsToSelector:exclSel]
                ? MM5EMsg(screen, exclSel) : nil;
            SEL rectSel = NSSelectorFromString(@"rect");
            if (excl && [excl respondsToSelector:rectSel]) {
                NSMethodSignature *sig =
                    [excl methodSignatureForSelector:rectSel];
                const char *ret = sig ? sig.methodReturnType : NULL;
                if (ret && strcmp(ret, "{CGRect={CGPoint=dd}"
                                       "{CGSize=dd}}") == 0) {
                    CGRect rect = ((CGRect (*)(id, SEL))objc_msgSend)(
                        excl, rectSel);
                    CGRect bounds = screen.bounds;
                    if (rect.size.width > 0 && rect.size.height > 0 &&
                        isfinite(CGRectGetMinX(rect)) &&
                        isfinite(CGRectGetMinY(rect)) &&
                        isfinite(CGRectGetMaxX(rect)) &&
                        isfinite(CGRectGetMaxY(rect)) &&
                        CGRectContainsRect(bounds, rect)) {
                        double inset =
                            0.5 / fmax(screen.scale, 1);
                        if (CGRectGetMinX(rect) >
                                CGRectGetMinX(bounds) + inset &&
                            CGRectGetMinY(rect) >
                                CGRectGetMinY(bounds) + inset &&
                            CGRectGetMaxX(rect) <
                                CGRectGetMaxX(bounds) - inset &&
                            CGRectGetMaxY(rect) <
                                CGRectGetMaxY(bounds) - inset)
                            return nil; // 原版:严格内嵌排除区无 contour
                    }
                }
            }
        }
        SEL utilSel = NSSelectorFromString(@"_boundingPathUtilities");
        if (![screen respondsToSelector:utilSel]) return nil;
        id utils = MM5EMsg(screen, utilSel);
        SEL pathSel = NSSelectorFromString(@"boundingPathForWindow:");
        if (!utils || ![utils respondsToSelector:pathSel]) return nil;
        id path = MM5EMsgObj(utils, pathSel, window);
        SEL imgSel = NSSelectorFromString(@"_imageRepresentation");
        if (!path || ![path respondsToSelector:imgSel]) return nil;
        id image = MM5EMsg(path, imgSel);
        if (![image isKindOfClass:[UIImage class]]) return nil;
        CGImageRef cgImage = ((UIImage *)image).CGImage;
        if (!cgImage) return nil;
        NSUInteger w = (NSUInteger)width, h = (NSUInteger)height;
        NSMutableData *pixels = [NSMutableData dataWithLength:w * h * 4];
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(
            pixels.mutableBytes, w, h, 8, w * 4, cs, 0x4001);
        CGColorSpaceRelease(cs);
        if (!ctx) return nil;
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cgImage);
        CGContextRelease(ctx);
        NSMutableData *mask = [NSMutableData dataWithLength:w * h];
        const uint8_t *px = pixels.bytes;
        uint8_t *mb = mask.mutableBytes;
        for (NSUInteger i = 0; i < w * h; i++)
            mb[i] = (uint8_t)((~px[i * 4] >> 7) & 1);
        NSMutableData *out = [NSMutableData dataWithLength:w * h * 4];
        if (!MM5ELSDistanceField(mb, w, h, out.mutableBytes))
            return nil;
        return out;
    } @catch (NSException *e) {
        SBXProbeLog(@"siri", [NSString stringWithFormat:
            @"assetOnly=1 contour unavailable: %@", e.reason]);
        return nil;
    }
}

#pragma mark LiquidSiri 素材管线(全局共享,原版同)
static id mm5eLSDevice, mm5eLSQueue;
static id mm5eLSColorPipeline, mm5eLSMaskPipeline;
static id mm5eLSNoiseTexture, mm5eLSFallbackContour;
static BOOL mm5eLSAssetReady;
static id MM5ELSMakePipeline(id library, NSString *vertexName,
                             NSString *fragmentName,
                             NSUInteger pixelFormat) {
    id vfn = MM5EMsgObj(library,
        NSSelectorFromString(@"newFunctionWithName:"), vertexName);
    id ffn = MM5EMsgObj(library,
        NSSelectorFromString(@"newFunctionWithName:"), fragmentName);
    Class descCls = objc_getClass("MTLRenderPipelineDescriptor");
    if (!vfn || !ffn || !descCls) return nil;
    id desc = [[descCls alloc] init];
    ((void (*)(id, SEL, id))objc_msgSend)(desc,
        NSSelectorFromString(@"setVertexFunction:"), vfn);
    ((void (*)(id, SEL, id))objc_msgSend)(desc,
        NSSelectorFromString(@"setFragmentFunction:"), ffn);
    id attachments = MM5EMsg(desc,
        NSSelectorFromString(@"colorAttachments"));
    id att0 = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(
        attachments, @selector(objectAtIndexedSubscript:), 0);
    if (!att0) return nil;
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(att0,
        NSSelectorFromString(@"setPixelFormat:"), pixelFormat);
    // 原版不开 blending
    NSError *err = nil;
    return ((id (*)(id, SEL, id, NSError **))objc_msgSend)(
        mm5eLSDevice,
        NSSelectorFromString(
            @"newRenderPipelineStateWithDescriptor:error:"),
        desc, &err);
}
static BOOL MM5ELSSetupAssetPipeline(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            dlopen("/System/Library/Frameworks/Metal.framework/Metal",
                   RTLD_LAZY);
            typedef id (*CreateDeviceFn)(void);
            CreateDeviceFn create = (CreateDeviceFn)dlsym(
                RTLD_DEFAULT, "MTLCreateSystemDefaultDevice");
            if (!create) return;
            mm5eLSDevice = create();
            if (!mm5eLSDevice) return;
            // 原版预热:临时 CAMetalLayer 设 device/格式 90,115
            Class layerCls = objc_getClass("CAMetalLayer");
            if (layerCls) {
                for (NSNumber *fmt in @[@90, @115]) {
                    id warm = [layerCls layer];
                    ((void (*)(id, SEL, id))objc_msgSend)(warm,
                        NSSelectorFromString(@"setDevice:"),
                        mm5eLSDevice);
                    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(warm,
                        NSSelectorFromString(@"setPixelFormat:"),
                        fmt.unsignedIntegerValue);
                }
            }
            NSData *libData = MM5ELSAssetData(@"NewSiri.metallib");
            NSData *noiseData = MM5ELSAssetData(@"EdgeNoise.r8");
            if (!libData.length || noiseData.length != 256000)
                return;
            typedef void *(*DispatchDataCreateFn)(const void *,
                                                  size_t, void *,
                                                  void *);
            DispatchDataCreateFn dataCreate =
                (DispatchDataCreateFn)dlsym(RTLD_DEFAULT,
                                            "dispatch_data_create");
            if (!dataCreate) return;
            void *dispatchData = dataCreate(libData.bytes,
                                            libData.length, NULL, NULL);
            if (!dispatchData) return;
            NSError *err = nil;
            id library = ((id (*)(id, SEL, void *, NSError **))
                objc_msgSend)(mm5eLSDevice,
                NSSelectorFromString(@"newLibraryWithData:error:"),
                dispatchData, &err);
            if (!library) return;
            mm5eLSColorPipeline = MM5ELSMakePipeline(
                library, @"LSColorVertex", @"LSColorFragment", 90);
            mm5eLSMaskPipeline = MM5ELSMakePipeline(
                library, @"LSEdgeVertex",
                @"LSNewSiriMaskDisplayFragment", 115);
            if (!mm5eLSColorPipeline || !mm5eLSMaskPipeline) return;
            Class texDescCls = objc_getClass("MTLTextureDescriptor");
            if (!texDescCls) return;
            id noiseDesc = [[texDescCls alloc] init];
            struct { const char *sel; NSUInteger value; } props[] = {
                {"setTextureType:", 7}, {"setWidth:", 80},
                {"setHeight:", 80}, {"setDepth:", 40},
                {"setPixelFormat:", 10}, {"setStorageMode:", 0},
                {"setUsage:", 1},
            };
            for (NSUInteger i = 0; i < sizeof(props) / sizeof(props[0]);
                 i++)
                ((void (*)(id, SEL, NSUInteger))objc_msgSend)(
                    noiseDesc,
                    NSSelectorFromString(@(props[i].sel)),
                    props[i].value);
            mm5eLSNoiseTexture = MM5EMsgObj(mm5eLSDevice,
                NSSelectorFromString(@"newTextureWithDescriptor:"),
                noiseDesc);
            if (!mm5eLSNoiseTexture) return;
            struct { NSUInteger ox, oy, oz, sx, sy, sz; } region =
                {0, 0, 0, 80, 80, 40};
            ((void (*)(id, SEL, typeof(region), NSUInteger, NSUInteger,
                       const void *, NSUInteger, NSUInteger))
                objc_msgSend)(mm5eLSNoiseTexture,
                NSSelectorFromString(
                    @"replaceRegion:mipmapLevel:slice:withBytes:"
                     "bytesPerRow:bytesPerImage:"),
                region, 0, 0, noiseData.bytes, 80, 6400);
            // fallback contour:1x1 R32Float 值 1(原版同)
            SEL texSel = NSSelectorFromString(
                @"texture2DDescriptorWithPixelFormat:width:height:"
                 "mipmapped:");
            id fbDesc = ((id (*)(id, SEL, NSUInteger, NSUInteger,
                                 NSUInteger, BOOL))objc_msgSend)(
                texDescCls, texSel, 55, 1, 1, NO);
            if (!fbDesc) return;
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(fbDesc,
                NSSelectorFromString(@"setStorageMode:"), 0);
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(fbDesc,
                NSSelectorFromString(@"setUsage:"), 1);
            mm5eLSFallbackContour = MM5EMsgObj(mm5eLSDevice,
                NSSelectorFromString(@"newTextureWithDescriptor:"),
                fbDesc);
            if (!mm5eLSFallbackContour) return;
            float one = 1.0f;
            struct { NSUInteger ox, oy, oz, sx, sy, sz; } r =
                {0, 0, 0, 1, 1, 1};
            ((void (*)(id, SEL, typeof(r), NSUInteger, const void *,
                       NSUInteger))objc_msgSend)(
                mm5eLSFallbackContour,
                NSSelectorFromString(
                    @"replaceRegion:mipmapLevel:withBytes:"
                     "bytesPerRow:"),
                r, 0, &one, 4);
            mm5eLSQueue = MM5EMsg(mm5eLSDevice,
                NSSelectorFromString(@"newCommandQueue"));
            mm5eLSAssetReady = mm5eLSQueue != nil;
        } @catch (NSException *e) { mm5eLSAssetReady = NO; }
    });
    return mm5eLSAssetReady;
}

@interface MM5ELiquidSiriEdgeView : UIView
@property (nonatomic, readonly) BOOL animating;
- (void)startAnimating;
- (void)dismissAnimated:(BOOL)animated;
@end

@implementation MM5ELiquidSiriEdgeView {
    MM5ELSPhysics _light, _edge;
    float _seeds[33];
    float _colorElapsed;
    float _noiseOffset[4];
    uint16_t _noiseRotation;
    double _burstStart;
    CALayer *_colorLayer, *_maskLayer;
    id _contourTexture;
    NSInteger _contourOrientation;
    BOOL _colorNeedsRender;
    CADisplayLink *_link;
    BOOL _animating;
    NSUInteger _transition;
    double _screenCornerRadius;
    int _probeStage;
}
- (BOOL)animating { return _animating; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                UIViewAutoresizingFlexibleHeight;
        self.clipsToBounds = NO;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        BOOL ready = MM5ELSSetupAssetPipeline();
        SBXProbeLog(@"siri", [NSString stringWithFormat:
            @"assetOnly=1 setup assetReady=%d colorPipeline=%d "
             "maskPipeline=%d noise=%d fallbackContour=%d",
            ready, mm5eLSColorPipeline != nil,
            mm5eLSMaskPipeline != nil, mm5eLSNoiseTexture != nil,
            mm5eLSFallbackContour != nil]);
        if (!ready) return self; // 素材失败:空层,无自绘 fallback
        @try {
            CALayer *layer = self.layer;
            SEL gainSel = NSSelectorFromString(@"setGain:");
            if ([layer respondsToSelector:gainSel])
                ((void (*)(id, SEL, float))objc_msgSend)(
                    layer, gainSel, 2.0f);
            SEL headroomSel =
                NSSelectorFromString(@"setAllowsLimitedHeadroom:");
            if ([layer respondsToSelector:headroomSel])
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    layer, headroomSel, YES);
            SEL hitSel = NSSelectorFromString(@"setAllowsHitTesting:");
            if ([layer respondsToSelector:hitSel])
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    layer, hitSel, NO);
            Class filterCls = NSClassFromString(@"CAFilter");
            SEL filterSel = NSSelectorFromString(@"filterWithType:");
            SEL matrixSel =
                NSSelectorFromString(@"valueWithCAColorMatrix:");
            if (filterCls &&
                [filterCls respondsToSelector:filterSel] &&
                [NSValue respondsToSelector:matrixSel]) {
                id filter = ((id (*)(id, SEL, id))objc_msgSend)(
                    filterCls, filterSel, @"colorMatrix");
                struct { float m[20]; } matrix;
                memset(&matrix, 0, sizeof(matrix));
                matrix.m[0] = 2; matrix.m[6] = 2;
                matrix.m[12] = 2; matrix.m[18] = 1;
                id value = ((id (*)(id, SEL, typeof(matrix)))
                    objc_msgSend)([NSValue class], matrixSel, matrix);
                if (filter && value) {
                    [filter setValue:value forKey:@"inputColorMatrix"];
                    [filter setValue:@NO forKey:@"inputAllowsGroup"];
                    [layer setValue:@[filter] forKey:@"filters"];
                }
            }
        } @catch (NSException *e) {
            SBXProbeLog(@"siri", [NSString stringWithFormat:
                @"assetOnly=1 native light filter unavailable: %@",
                e.reason]);
        }
        Class layerCls = objc_getClass("CAMetalLayer");
        _colorLayer = [layerCls layer];
        _maskLayer = [layerCls layer];
        for (CALayer *metalLayer in @[_colorLayer, _maskLayer])
            ((void (*)(id, SEL, id))objc_msgSend)(metalLayer,
                NSSelectorFromString(@"setDevice:"), mm5eLSDevice);
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(_colorLayer,
            NSSelectorFromString(@"setPixelFormat:"), 90);
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(_maskLayer,
            NSSelectorFromString(@"setPixelFormat:"), 115);
        _colorLayer.opaque = YES;
        _maskLayer.opaque = NO;
        SEL ditherSel = NSSelectorFromString(@"setContentsDither:");
        if ([_colorLayer respondsToSelector:ditherSel])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                _colorLayer, ditherSel, NO);
        SEL compositeSel =
            NSSelectorFromString(@"setAllowsDisplayCompositing:");
        for (CALayer *metalLayer in @[_colorLayer, _maskLayer])
            if ([metalLayer respondsToSelector:compositeSel])
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    metalLayer, compositeSel, NO);
        @try {
            [_maskLayer setValue:@"multiply"
                          forKey:@"compositingFilter"];
        } @catch (NSException *e) {}
        [self.layer addSublayer:_colorLayer];
        [self.layer addSublayer:_maskLayer];
        CGColorSpaceRef srgb =
            CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (srgb) {
            for (CALayer *metalLayer in @[_colorLayer, _maskLayer])
                ((void (*)(id, SEL, CGColorSpaceRef))objc_msgSend)(
                    metalLayer,
                    NSSelectorFromString(@"setColorspace:"), srgb);
            CGColorSpaceRelease(srgb);
        }
        for (int i = 0; i < 33; i++)
            _seeds[i] = ldexpf((float)(arc4random() & 0x7fffffff),
                               -31) * 600 - 300;
        NSNotificationCenter *center =
            [NSNotificationCenter defaultCenter];
        [center addObserver:self
                   selector:@selector(reduceMotionChanged:)
                       name:UIAccessibilityReduceMotionStatusDidChangeNotification
                     object:nil];
        [center addObserver:self
                   selector:@selector(windowDidHide:)
                       name:UIWindowDidBecomeHiddenNotification
                     object:nil];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (!mm5eLSAssetReady) return;
    double w = ceil(self.bounds.size.width);
    double h = ceil(self.bounds.size.height);
    if (w < 1 || h < 1) return;
    CGSize maskSize = CGSizeZero;
    if (_maskLayer)
        maskSize = ((CGSize (*)(id, SEL))objc_msgSend)(_maskLayer,
            NSSelectorFromString(@"drawableSize"));
    BOOL sizeChanged = !(maskSize.width == w && maskSize.height == h);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _colorLayer.frame = self.bounds;
    _maskLayer.frame = self.bounds;
    CGSize colorSize = CGSizeMake(MAX((NSUInteger)w >> 3, 4),
                                  MAX((NSUInteger)h >> 3, 4));
    if (_colorLayer)
        ((void (*)(id, SEL, CGSize))objc_msgSend)(_colorLayer,
            NSSelectorFromString(@"setDrawableSize:"), colorSize);
    if (_maskLayer)
        ((void (*)(id, SEL, CGSize))objc_msgSend)(_maskLayer,
            NSSelectorFromString(@"setDrawableSize:"),
            CGSizeMake(w, h));
    [CATransaction commit];
    double radius = 0;
    UITraitCollection *trait = self.window.screen.traitCollection;
    SEL radiusSel = NSSelectorFromString(@"displayCornerRadius");
    if (trait && [trait respondsToSelector:radiusSel] &&
        MM5EReturnType(trait, radiusSel) == 'd')
        radius = ((double (*)(id, SEL))objc_msgSend)(trait, radiusSel);
    if (radius <= 0) {
        SEL privateSel = NSSelectorFromString(@"_displayCornerRadius");
        UIScreen *screen = self.window.screen;
        if (screen && [screen respondsToSelector:privateSel] &&
            MM5EReturnType(screen, privateSel) == 'd')
            radius = ((double (*)(id, SEL))objc_msgSend)(
                screen, privateSel);
    }
    if (radius <= 0 && self.window.safeAreaInsets.bottom > 0)
        radius = 41;
    _screenCornerRadius = fmin(radius, fmin(w, h) * 0.5);
    self.layer.cornerRadius = 0;
    self.layer.mask = nil;
    self.clipsToBounds = NO;
    if (!self.window) return;
    NSInteger orientation = 0;
    UIWindowScene *scene = self.window.windowScene;
    if (scene) orientation = scene.interfaceOrientation;
    if (!sizeChanged && _contourTexture &&
        orientation == _contourOrientation) {
        // 原版:size 未变且 contour 已有同方向则不重建;
        // contour 为 nil 时每次 layout 重试(原版同)
    } else {
        NSData *data = MM5ELSContourDistances(self.window, w, h);
        _contourTexture = nil;
        if (data.length == (NSUInteger)(w * h * 4)) {
            Class texDescCls = objc_getClass("MTLTextureDescriptor");
            SEL texSel = NSSelectorFromString(
                @"texture2DDescriptorWithPixelFormat:width:height:"
                 "mipmapped:");
            id desc = ((id (*)(id, SEL, NSUInteger, NSUInteger,
                             NSUInteger, BOOL))objc_msgSend)(
                texDescCls, texSel, 55, (NSUInteger)w,
                (NSUInteger)h, NO);
            if (desc) {
                ((void (*)(id, SEL, NSUInteger))objc_msgSend)(desc,
                    NSSelectorFromString(@"setStorageMode:"), 0);
                ((void (*)(id, SEL, NSUInteger))objc_msgSend)(desc,
                    NSSelectorFromString(@"setUsage:"), 1);
                id tex = MM5EMsgObj(mm5eLSDevice,
                    NSSelectorFromString(@"newTextureWithDescriptor:"),
                    desc);
                if (tex) {
                    struct { NSUInteger ox, oy, oz, sx, sy, sz; } r =
                        {0, 0, 0, (NSUInteger)w, (NSUInteger)h, 1};
                    ((void (*)(id, SEL, typeof(r), NSUInteger,
                               const void *, NSUInteger))objc_msgSend)(
                        tex,
                        NSSelectorFromString(
                            @"replaceRegion:mipmapLevel:withBytes:"
                             "bytesPerRow:"),
                        r, 0, data.bytes, (NSUInteger)w * 4);
                    _contourTexture = tex;
                }
            }
        }
        _contourOrientation = orientation;
    }
    if (sizeChanged) _colorNeedsRender = YES;
}
- (void)resetPhysics {
    BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
    BOOL isPad = [UIDevice currentDevice].userInterfaceIdiom ==
                 UIUserInterfaceIdiomPad;
    MM5ELSPhysicsInit(&_light, 30, YES, reduce, isPad, _seeds);
    MM5ELSPhysicsInit(&_edge, 60, NO, reduce, NO, _seeds);
    _colorElapsed = 0;
    _colorNeedsRender = YES;
}
- (void)startAnimating {
    if (_animating) return;
    _transition++;
    [self.layer removeAllAnimations];
    [_maskLayer removeAllAnimations];
    self.transform = CGAffineTransformIdentity;
    self.alpha = 1;
    _maskLayer.opacity = 1;
    _maskLayer.transform = CATransform3DIdentity;
    _animating = YES;
    [self resetPhysics];
    memset(_noiseOffset, 0, sizeof(_noiseOffset));
    _noiseRotation = 0;
    _probeStage = 0;
    _burstStart = CACurrentMediaTime() +
                  (_edge.reduceMotion ? -10 : 0.133328006);
    [self setNeedsLayout];
    [self layoutIfNeeded];
    if (!mm5eLSAssetReady) return;
    _link = [CADisplayLink displayLinkWithTarget:self
                                        selector:@selector(displayFrame:)];
    _link.preferredFramesPerSecond = 60;
    [_link addToRunLoop:[NSRunLoop mainRunLoop]
                forMode:NSRunLoopCommonModes];
}
- (void)stopAnimating {
    _animating = NO;
    [_link invalidate];
    _link = nil;
}
- (void)dismissAnimated:(BOOL)animated {
    NSUInteger transition = ++_transition;
    [self stopAnimating];
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        [self.layer removeAllAnimations];
        [_maskLayer removeAllAnimations];
        [self removeFromSuperview];
        return;
    }
    [CATransaction begin];
    __weak MM5ELiquidSiriEdgeView *weakSelf = self;
    [CATransaction setCompletionBlock:^{
        MM5ELiquidSiriEdgeView *strongSelf = weakSelf;
        if (strongSelf && strongSelf->_transition == transition)
            [strongSelf removeFromSuperview];
    }];
    CAKeyframeAnimation *opacity =
        [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    opacity.values = @[@1, @0.98, @0];
    opacity.keyTimes = @[@0, @0.55, @1];
    opacity.duration = 0.35;
    CABasicAnimation *scale =
        [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @1;
    scale.toValue = @1.8;
    scale.duration = 0.35;
    _maskLayer.opacity = 0;
    _maskLayer.transform = CATransform3DMakeScale(1.8, 1.8, 1);
    [_maskLayer addAnimation:opacity forKey:@"NewSiriOffOpacity"];
    [_maskLayer addAnimation:scale forKey:@"NewSiriOffScale"];
    [CATransaction commit];
}
- (void)displayFrame:(CADisplayLink *)link {
    if (!_animating || !self.window) return;
    if (CACurrentMediaTime() < _burstStart) return;
    float dt = (float)(link.targetTimestamp - link.timestamp);
    if (dt <= 0) dt = 1.0f / 60;
    [self advanceFrame:dt];
}
- (void)advanceFrame:(float)dt {
    float level = MM5ELSAudioLevel();
    if (level < 0) level = __exp10f(level / 20) / 0.0316f;
    if (!isfinite(level)) level = 0;
    level = fminf(fmaxf(level, 0), 1);
    _edge.micPower = level;
    _light.micPower = level;
    MM5ELSPhysicsAdvance(&_edge, dt);
    _colorElapsed += dt;
    if (_colorNeedsRender || _colorElapsed >= 1.0f / 30) {
        MM5ELSPhysicsAdvance(&_light, dt);
        _colorElapsed = 0;
        _colorNeedsRender = YES;
    }
    float factor = _edge.reduceMotion ? 0.33f : 1;
    float inc[3] = {0.007f * factor * dt, -0.011f * factor * dt, 0};
    for (int i = 0; i < 3; i++) {
        _noiseOffset[i] += inc[i];
        if (_noiseOffset[i] > 1) _noiseOffset[i] -= 1;
        else if (_noiseOffset[i] < 0) _noiseOffset[i] += 1;
    }
    double rot = MM5EHalfFloat(_noiseRotation) -
                 0.1 * dt * _edge.volume.value * _edge.volume.value;
    uint16_t rotHalf = MM5EHalfBits((float)rot);
    if (rot < 0)
        rotHalf = MM5EHalfBits(
            (float)(MM5EHalfFloat(rotHalf) + 6.283185307179586));
    _noiseRotation = rotHalf;
    [self drawFrame];
}
- (void)logSiriProbe:(NSString *)stage maskDrawable:(id)maskDrawable
       colorDrawable:(id)colorDrawable {
    CGSize maskSize = CGSizeZero, colorSize = CGSizeZero;
    if (_maskLayer)
        maskSize = ((CGSize (*)(id, SEL))objc_msgSend)(_maskLayer,
            NSSelectorFromString(@"drawableSize"));
    if (_colorLayer)
        colorSize = ((CGSize (*)(id, SEL))objc_msgSend)(_colorLayer,
            NSSelectorFromString(@"drawableSize"));
    double now = CACurrentMediaTime();
    SBXProbeLog(@"siri", [NSString stringWithFormat:
        @"assetOnly=1 %@ bounds=%.0fx%.0f maskDrawable=%.0fx%.0f "
         "colorDrawable=%.0fx%.0f drawable=%d colorDraw=%d "
         "contour=%d colorNeedsRender=%d alpha=%.2f hidden=%d "
         "volume=%.3f on=%.3f glow=%.3f falloff=%.3f time=%.3f "
         "noiseOffset=%.3f,%.3f,%.3f noiseRotation=%.3f",
        stage, self.bounds.size.width, self.bounds.size.height,
        maskSize.width, maskSize.height, colorSize.width,
        colorSize.height, maskDrawable != nil,
        colorDrawable != nil, _contourTexture != nil,
        _colorNeedsRender, self.alpha, self.hidden,
        _edge.volume.value, _edge.on.value, _edge.glow.value,
        powf(_edge.volume.value, 0.3f) * 0.9f,
        _edge.reduceMotion ? 10.0 : fmin(now - _burstStart, 10),
        _noiseOffset[0], _noiseOffset[1], _noiseOffset[2],
        MM5EHalfFloat(_noiseRotation)]);
}
- (id)renderEncoderForTexture:(id)texture commandBuffer:(id)buffer {
    Class passCls = objc_getClass("MTLRenderPassDescriptor");
    if (!texture || !passCls) return nil;
    id pass = MM5EMsg(passCls,
        NSSelectorFromString(@"renderPassDescriptor"));
    id attachments = MM5EMsg(pass,
        NSSelectorFromString(@"colorAttachments"));
    id att0 = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(
        attachments, @selector(objectAtIndexedSubscript:), 0);
    if (!att0) return nil;
    ((void (*)(id, SEL, id))objc_msgSend)(att0,
        NSSelectorFromString(@"setTexture:"), texture);
    // 原版 loadAction=DontCare(0) storeAction=Store(1),不设 clear
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(att0,
        NSSelectorFromString(@"setLoadAction:"), 0);
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(att0,
        NSSelectorFromString(@"setStoreAction:"), 1);
    return MM5EMsgObj(buffer,
        NSSelectorFromString(@"renderCommandEncoderWithDescriptor:"),
        pass);
}
- (void)drawFrame {
    @try {
        id maskDrawable = _maskLayer ? MM5EMsg(_maskLayer,
            NSSelectorFromString(@"nextDrawable")) : nil;
        id colorDrawable = nil;
        if (_colorNeedsRender && _colorLayer)
            colorDrawable = MM5EMsg(_colorLayer,
                NSSelectorFromString(@"nextDrawable"));
        if (_probeStage == 0) {
            [self logSiriProbe:@"frame0" maskDrawable:maskDrawable
                 colorDrawable:colorDrawable];
            _probeStage = 1;
        } else if (_probeStage == 1 &&
                   CACurrentMediaTime() - _burstStart >= 0.5) {
            [self logSiriProbe:@"frame05" maskDrawable:maskDrawable
                 colorDrawable:colorDrawable];
            _probeStage = 2;
        }
        if (!maskDrawable) return;
        if (_colorNeedsRender && !colorDrawable) return;
        id buffer = MM5EMsg(mm5eLSQueue,
            NSSelectorFromString(@"commandBuffer"));
        if (!buffer) return;
        float w = (float)self.bounds.size.width;
        float h = (float)self.bounds.size.height;
        if (w <= 0 || h <= 0) return;
        float maxDim = fmaxf(w, h);
        SEL vBytes = NSSelectorFromString(
            @"setVertexBytes:length:atIndex:");
        SEL fBytes = NSSelectorFromString(
            @"setFragmentBytes:length:atIndex:");
        SEL fTex = NSSelectorFromString(
            @"setFragmentTexture:atIndex:");
        SEL drawSel = NSSelectorFromString(
            @"drawPrimitives:vertexStart:vertexCount:");
        if (_colorNeedsRender) {
            id texture = MM5EMsg(colorDrawable,
                NSSelectorFromString(@"texture"));
            id encoder = [self renderEncoderForTexture:texture
                                         commandBuffer:buffer];
            if (!encoder) return;
            struct { float scaleX, scaleY, offsetX, offsetY; }
                vertex = {w / maxDim * 1.5f, h / maxDim * 1.5f, 0, 0};
            struct {
                float lights[11][2];
                uint16_t power, lightness;
                uint32_t pad;
            } fragment;
            memset(&fragment, 0, sizeof(fragment));
            memcpy(fragment.lights, _light.lights,
                   sizeof(fragment.lights));
            fragment.power = MM5EHalfBits(_light.volume.value);
            fragment.lightness =
                MM5EHalfBits(_light.lightness.value);
            ((void (*)(id, SEL, id))objc_msgSend)(encoder,
                NSSelectorFromString(@"setRenderPipelineState:"),
                mm5eLSColorPipeline);
            ((void (*)(id, SEL, const void *, NSUInteger, NSUInteger))
                objc_msgSend)(encoder, vBytes, &vertex,
                              sizeof(vertex), 0);
            ((void (*)(id, SEL, const void *, NSUInteger, NSUInteger))
                objc_msgSend)(encoder, fBytes, &fragment,
                              sizeof(fragment), 0);
            ((void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger))
                objc_msgSend)(encoder, drawSel, 3, 0, 3);
            ((void (*)(id, SEL))objc_msgSend)(encoder,
                NSSelectorFromString(@"endEncoding"));
            ((void (*)(id, SEL, id))objc_msgSend)(buffer,
                NSSelectorFromString(@"presentDrawable:"),
                colorDrawable);
            _colorNeedsRender = NO;
        }
        id maskTexture = MM5EMsg(maskDrawable,
            NSSelectorFromString(@"texture"));
        id encoder = [self renderEncoderForTexture:maskTexture
                                     commandBuffer:buffer];
        if (!encoder) return;
        struct {
            float noiseScaleX, noiseScaleY, offsetX, offsetY;
            float noiseOffsetX, noiseOffsetY, noiseOffsetZ, pad;
        } geometry;
        memset(&geometry, 0, sizeof(geometry));
        geometry.noiseScaleX = w / maxDim * 0.5f;
        geometry.noiseScaleY = h / maxDim * 0.5f;
        geometry.noiseOffsetX = _noiseOffset[0];
        geometry.noiseOffsetY = _noiseOffset[1];
        geometry.noiseOffsetZ = _noiseOffset[2];
        struct {
            float burstX, burstY;
            uint16_t directionX, directionY;
            uint16_t directionRadius, falloffScale;
            uint16_t time, noiseRotation, defaultFlameOpacity, pad;
        } edge;
        memset(&edge, 0, sizeof(edge));
        edge.burstX = 0.75f;
        edge.burstY = -0.35f;
        // direction 原版恒 (0,0)
        edge.directionRadius = MM5EHalfBits(100);
        edge.falloffScale = MM5EHalfBits(
            powf(_edge.volume.value, 0.3f) * 0.9f);
        edge.time = MM5EHalfBits(_edge.reduceMotion
            ? 10
            : (float)fmin(CACurrentMediaTime() - _burstStart, 10));
        edge.noiseRotation = _noiseRotation;
        edge.defaultFlameOpacity = MM5EHalfBits(
            _edge.reduceMotion ? _edge.on.value : 1);
        CGSize maskSize = ((CGSize (*)(id, SEL))objc_msgSend)(
            _maskLayer, NSSelectorFromString(@"drawableSize"));
        struct {
            float resX, resY, yxRatio, screenRadiusRatio;
            uint16_t pad0, pad1, falloffCoefficient, flameScale;
            uint16_t burstOpacity, contrast, pad2, pad3;
        } layout;
        memset(&layout, 0, sizeof(layout));
        layout.resX = (float)maskSize.width;
        layout.resY = (float)maskSize.height;
        layout.yxRatio = h / w;
        layout.screenRadiusRatio =
            fmaxf((float)_screenCornerRadius, 5) * 2 / w;
        layout.falloffCoefficient = MM5EHalfBits(1);
        layout.flameScale = MM5EHalfBits(
            _edge.reduceMotion ? 0 : 0.5f);
        layout.burstOpacity = MM5EHalfBits(
            UIAccessibilityDarkerSystemColorsEnabled() ? 1.3f : 1);
        uint32_t contourEnabled = _contourTexture ? 1 : 0;
        ((void (*)(id, SEL, id))objc_msgSend)(encoder,
            NSSelectorFromString(@"setRenderPipelineState:"),
            mm5eLSMaskPipeline);
        ((void (*)(id, SEL, const void *, NSUInteger, NSUInteger))
            objc_msgSend)(encoder, vBytes, &geometry,
                          sizeof(geometry), 0);
        ((void (*)(id, SEL, const void *, NSUInteger, NSUInteger))
            objc_msgSend)(encoder, fBytes, &edge, sizeof(edge), 0);
        ((void (*)(id, SEL, const void *, NSUInteger, NSUInteger))
            objc_msgSend)(encoder, fBytes, &layout, sizeof(layout), 1);
        ((void (*)(id, SEL, const void *, NSUInteger, NSUInteger))
            objc_msgSend)(encoder, fBytes, &contourEnabled, 4, 2);
        ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(
            encoder, fTex, mm5eLSNoiseTexture, 0);
        ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(
            encoder, fTex,
            _contourTexture ?: mm5eLSFallbackContour, 1);
        ((void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger))
            objc_msgSend)(encoder, drawSel, 3, 0, 3);
        ((void (*)(id, SEL))objc_msgSend)(encoder,
            NSSelectorFromString(@"endEncoding"));
        ((void (*)(id, SEL, id))objc_msgSend)(buffer,
            NSSelectorFromString(@"presentDrawable:"), maskDrawable);
        ((void (*)(id, SEL))objc_msgSend)(buffer,
            NSSelectorFromString(@"commit"));
    } @catch (NSException *e) {}
}
- (void)reduceMotionChanged:(NSNotification *)note {
    if (!_animating) return;
    _transition++;
    [self resetPhysics];
    _burstStart = CACurrentMediaTime() - 10;
}
- (void)windowDidHide:(NSNotification *)note {
    if (note.object == self.window)
        [self dismissAnimated:NO];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self stopAnimating];
}
- (void)dealloc {
    [_link invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
@end

static IMP mm5eOrigOrbLayout;
static IMP mm5eOrigOrbPower;
static IMP mm5eOrigFlamesWindow;
static IMP mm5eOrigFlamesWindow2;
static IMP mm5eOrigBlurDidAppear;
static IMP mm5eOrigBlurWillDisappear;
static IMP mm5eOrigBlurDidDisappear;
static IMP mm5eOrigSAEBegin;
static IMP mm5eOrigSAEDidAppear;
static IMP mm5eOrigSAEDidDisappear;

static void MM5ELSRestoreOrbMask(UIView *orb) {
    CALayer *saved = objc_getAssociatedObject(orb, kMM5ELSOrigMaskKey);
    if (saved) {
        orb.layer.mask = saved == (id)[NSNull null] ? nil : saved;
        objc_setAssociatedObject(orb, kMM5ELSOrigMaskKey, nil,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static void MM5ELSDismissAllEdges(void) {
    for (MM5ELiquidSiriEdgeView *edge in
         [mm5eLSEdgeViews allObjects])
        [edge dismissAnimated:YES];
    for (UIView *orb in [mm5eLSOrbs allObjects])
        MM5ELSRestoreOrbMask(orb);
}
// 原版 c5dc SAE 真活跃判定:iOS>=18、isViewLoaded、
// _supportsSAE(有则须真)、systemLightView 在窗/未隐藏/
// alpha>0、SAE view 在窗/未隐藏/alpha>0,全满足才算
// 原生边缘光接管;iOS16.5 恒 NO(原版同)。
static BOOL MM5ELSSAEActuallyActive(id vc) {
    if (![vc isKindOfClass:[UIViewController class]]) return NO;
    NSOperatingSystemVersion version =
        [NSProcessInfo processInfo].operatingSystemVersion;
    if (version.majorVersion < 18) return NO;
    UIViewController *sae = vc;
    if (!sae.isViewLoaded) return NO;
    SEL supportsSel = NSSelectorFromString(@"_supportsSAE");
    if ([sae respondsToSelector:supportsSel] &&
        MM5EReturnsBool(sae, supportsSel) &&
        !MM5EMsgBool(sae, supportsSel))
        return NO;
    SEL lightSel = NSSelectorFromString(@"systemLightView");
    if (![sae respondsToSelector:lightSel]) return NO;
    id light = MM5EMsg(sae, lightSel);
    if (![light isKindOfClass:[UIView class]]) return NO;
    UIView *lightView = light;
    if (!lightView.window || lightView.hidden ||
        lightView.alpha <= 0)
        return NO;
    if (!sae.view.window || sae.view.hidden || sae.view.alpha <= 0)
        return NO;
    return YES;
}
static void MM5ELSOrbLayout(id self, SEL _cmd) {
    if (mm5eOrigOrbLayout)
        ((void (*)(id, SEL))mm5eOrigOrbLayout)(self, _cmd);
    if (![self isKindOfClass:[UIView class]]) return;
    UIView *orb = self;
    if (!MM5ELSOn() || mm5eLSRestoreOrbMask) {
        MM5ELSRestoreOrbMask(orb);
        return;
    }
    @try {
        if (!mm5eLSOrbs) mm5eLSOrbs = [NSHashTable weakObjectsHashTable];
        [mm5eLSOrbs addObject:orb];
        CALayer *saved = objc_getAssociatedObject(orb, kMM5ELSOrigMaskKey);
        if (!saved) {
            objc_setAssociatedObject(orb, kMM5ELSOrigMaskKey,
                orb.layer.mask ?: (id)[NSNull null],
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CALayer *mask = [CALayer layer];
            mask.frame = orb.bounds;
            orb.layer.mask = mask;
        } else if (orb.layer.mask) {
            orb.layer.mask.frame = orb.bounds;
        }
    } @catch (NSException *e) {}
}
static void MM5ELSOrbPower(id self, SEL _cmd, float level) {
    if (mm5eOrigOrbPower)
        ((void (*)(id, SEL, float))mm5eOrigOrbPower)(self, _cmd, level);
    if (isfinite(level))
        mm5eLSPower = fminf(fmaxf(level, 0), 1);
}
static void MM5ELSFlamesWindow(id self, SEL _cmd) {
    if (mm5eOrigFlamesWindow)
        ((void (*)(id, SEL))mm5eOrigFlamesWindow)(self, _cmd);
    if ([self isKindOfClass:[UIView class]] &&
        ((UIView *)self).window)
        mm5eLSFlamesView = self;
    else if (mm5eLSFlamesView == self)
        mm5eLSFlamesView = nil;
}
static void MM5ELSFlamesWindow2(id self, SEL _cmd) {
    if (mm5eOrigFlamesWindow2)
        ((void (*)(id, SEL))mm5eOrigFlamesWindow2)(self, _cmd);
    if ([self isKindOfClass:[UIView class]] &&
        ((UIView *)self).window)
        mm5eLSFlamesView = self;
    else if (mm5eLSFlamesView == self)
        mm5eLSFlamesView = nil;
}
static void MM5ELSBlurDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5eOrigBlurDidAppear)
        ((void (*)(id, SEL, BOOL))mm5eOrigBlurDidAppear)
            (self, _cmd, animated);
    if (!MM5ELSOn()) return;
    NSString *bid = MMBundleID();
    if (![bid isEqualToString:@"com.apple.SiriViewService"] &&
        ![bid isEqualToString:@"com.apple.springboard"] &&
        ![bid isEqualToString:@"com.apple.siri.SystemUI"] &&
        ![bid isEqualToString:@"com.apple.SiriUI"])
        return;
    if (![self isKindOfClass:[UIViewController class]]) return;
    UIViewController *vc = self;
    UIWindow *window = vc.view.window;
    if (!window) return;
    if (window.screen != [UIScreen mainScreen]) return;
    // 原版:每次 blur appear 重置 mask flag;SAE 真活跃才
    // dismiss 自绘层,否则照常建层(iOS16.5 恒建层)。
    mm5eLSRestoreOrbMask = YES;
    if (MM5ELSSAEActuallyActive(mm5eLSSAEViewController)) {
        MM5ELSDismissAllEdges();
        return;
    }
    @try {
        // 原版复用 lsEdgeView、frame=window.bounds、挂 window
        // 顶层(挂 blur VC view 会被其层级/alpha/裁剪吞掉)。
        MM5ELiquidSiriEdgeView *edge =
            objc_getAssociatedObject(vc, kMM5ELSEdgeKey);
        if (!edge) {
            edge = [[MM5ELiquidSiriEdgeView alloc]
                initWithFrame:window.bounds];
            objc_setAssociatedObject(vc, kMM5ELSEdgeKey, edge,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!mm5eLSEdgeViews)
            mm5eLSEdgeViews = [NSHashTable weakObjectsHashTable];
        for (MM5ELiquidSiriEdgeView *other in
             [mm5eLSEdgeViews allObjects])
            if (other != edge) [other dismissAnimated:NO];
        [mm5eLSEdgeViews addObject:edge];
        edge.frame = window.bounds;
        [window addSubview:edge];
        [edge startAnimating];
    } @catch (NSException *e) {}
}
static void MM5ELSBlurWillDisappear(id self, SEL _cmd, BOOL animated) {
    MM5ELiquidSiriEdgeView *edge =
        objc_getAssociatedObject(self, kMM5ELSEdgeKey);
    [edge dismissAnimated:animated];
    if (mm5eOrigBlurWillDisappear)
        ((void (*)(id, SEL, BOOL))mm5eOrigBlurWillDisappear)
            (self, _cmd, animated);
}
static void MM5ELSBlurDidDisappear(id self, SEL _cmd, BOOL animated) {
    MM5ELiquidSiriEdgeView *edge =
        objc_getAssociatedObject(self, kMM5ELSEdgeKey);
    [edge dismissAnimated:NO];
    objc_setAssociatedObject(self, kMM5ELSEdgeKey, nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (mm5eOrigBlurDidDisappear)
        ((void (*)(id, SEL, BOOL))mm5eOrigBlurDidDisappear)
            (self, _cmd, animated);
}
static void MM5ELSSAEActivate(id self) {
    if (!MM5ELSOn()) return;
    // 原版:SAE 真活跃(c5dc)才弱跟踪并 dismiss 自绘层;
    // SAE VC 单纯出现(iOS16.5 恒)不抑制边缘发光。
    if (!MM5ELSSAEActuallyActive(self)) return;
    mm5eLSSAEViewController = self;
    mm5eLSRestoreOrbMask = YES;
    MM5ELSDismissAllEdges();
}
static void MM5ELSSAEBegin(id self, SEL _cmd) {
    if (mm5eOrigSAEBegin)
        ((void (*)(id, SEL))mm5eOrigSAEBegin)(self, _cmd);
    MM5ELSSAEActivate(self);
}
static void MM5ELSSAEDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5eOrigSAEDidAppear)
        ((void (*)(id, SEL, BOOL))mm5eOrigSAEDidAppear)
            (self, _cmd, animated);
    MM5ELSSAEActivate(self);
}
static void MM5ELSSAEDidDisappear(id self, SEL _cmd, BOOL animated) {
    // 原版:被跟踪 SAE 消失才清弱引用并清 mask flag。
    if (mm5eLSSAEViewController == self) {
        mm5eLSSAEViewController = nil;
        mm5eLSRestoreOrbMask = NO;
    }
    if (mm5eOrigSAEDidDisappear)
        ((void (*)(id, SEL, BOOL))mm5eOrigSAEDidDisappear)
            (self, _cmd, animated);
}
static void MM5EInstallLiquidSiri(void) {
    NSString *bid = MMBundleID();
    NSString *exe = [NSProcessInfo processInfo].processName ?: @"";
    BOOL inSiri = [bid isEqualToString:@"com.apple.springboard"] ||
        [bid isEqualToString:@"com.apple.SiriViewService"] ||
        [bid isEqualToString:@"com.apple.siri.SystemUI"] ||
        [bid isEqualToString:@"com.apple.SiriUI"] ||
        [exe rangeOfString:@"Siri"].location != NSNotFound;
    if (!inSiri) return;
    if (!MM5ELSOn()) {
        // 热关:拆除已显示边缘层、恢复 orb mask(关恢复)。
        if ([NSThread isMainThread]) MM5ELSDismissAllEdges();
        else dispatch_async(dispatch_get_main_queue(), ^{
            MM5ELSDismissAllEdges();
        });
        return;
    }
    // 类晚加载:尝试 dlopen Siri 相关框架后补装(宿主重试兜底)。
    for (NSString *path in @[
        @"/System/Library/PrivateFrameworks/SiriUI.framework/SiriUI",
        @"/System/Library/PrivateFrameworks/SiriUICore.framework/SiriUICore",
        @"/System/Library/PrivateFrameworks/SystemUI.framework/SystemUI",
        @"/System/Library/PrivateFrameworks/AssistantUI.framework/AssistantUI",
    ]) dlopen(path.UTF8String, RTLD_LAZY);
    MM5EHook(objc_getClass("SUICOrbView"), @selector(layoutSubviews),
             (IMP)MM5ELSOrbLayout, &mm5eOrigOrbLayout, @[@"v"]);
    MM5EHook(objc_getClass("SUICOrbView"), @selector(setPowerLevel:),
             (IMP)MM5ELSOrbPower, &mm5eOrigOrbPower, @[@"v", @"f"]);
    MM5EHook(objc_getClass("SUICFlamesView"),
             @selector(didMoveToWindow),
             (IMP)MM5ELSFlamesWindow, &mm5eOrigFlamesWindow, @[@"v"]);
    MM5EHook(objc_getClass("SiriUIFlamesView"),
             @selector(didMoveToWindow),
             (IMP)MM5ELSFlamesWindow2, &mm5eOrigFlamesWindow2, @[@"v"]);
    Class blurCls = objc_getClass("SiriUIBackgroundBlurViewController");
    MM5EHook(blurCls, @selector(viewDidAppear:),
             (IMP)MM5ELSBlurDidAppear, &mm5eOrigBlurDidAppear,
             @[@"v", @"B"]);
    MM5EHook(blurCls, @selector(viewWillDisappear:),
             (IMP)MM5ELSBlurWillDisappear, &mm5eOrigBlurWillDisappear,
             @[@"v", @"B"]);
    MM5EHook(blurCls, @selector(viewDidDisappear:),
             (IMP)MM5ELSBlurDidDisappear, &mm5eOrigBlurDidDisappear,
             @[@"v", @"B"]);
    Class saeCls = objc_getClass("AFUISiriSAEEffectsViewController");
    MM5EHook(saeCls, NSSelectorFromString(@"_beginAnimatingEdgeLight"),
             (IMP)MM5ELSSAEBegin, &mm5eOrigSAEBegin, @[@"v"]);
    MM5EHook(saeCls, @selector(viewDidAppear:),
             (IMP)MM5ELSSAEDidAppear, &mm5eOrigSAEDidAppear,
             @[@"v", @"B"]);
    MM5EHook(saeCls, @selector(viewDidDisappear:),
             (IMP)MM5ELSSAEDidDisappear, &mm5eOrigSAEDidDisappear,
             @[@"v", @"B"]);
}

#pragma mark - 3. DynamicX(仅 SpringBoard)
// 原版架构(逆向实测):八模块各动态建 NSObject 子类 element
// (DynamicX<Name>Element,挂 SAElement 等协议),SBSystemAperture-
// ViewController viewDidAppear: 捕获 controller,registerElement:
// 返回 clientStorage 保存;clientIdentifier=com.apple.springboard,
// elementIdentifier=UUID(flashlight/lowpower 为固定串),
// layoutMode/preferredLayoutMode=2。岛占用仲裁 TryAcquire(name,
// priority, preempt):notification100 flashlight90 orientation80
// bluetooth70 download50 temperature10 lowpower5 fps1,高优先级
// 抢占并回调旧模块隐藏。隐藏=invalidateWithReason:11 +
// setClientStorage:nil + 删 fuse + Release。fuse 文件防重入
// (orientation/download/bluetooth/notification/temperature/
// fps 有,flashlight/lowpower 无)。
// 合并适配:开关默认关且热开关(原版 ctor 时查 feature,关则
// 不装);关开关立即 invalidate 释放。首次 install 清残留 fuse
// (防崩溃残留致永不显示,原版靠隐藏删;有意修正见报告)。
// 状态触发:原版各模块轮询线程/observer/hook;合并版统一
// 0.25s 主线程 tick 读各状态源(orientation 原版即 250ms 轮询),
// notification 另 hook 派发。视图按原版图标/颜色/尺寸构建。

typedef NS_ENUM(NSInteger, MM5EDXModule) {
    MM5EDXOrientation = 0, MM5EDXDownload, MM5EDXBluetooth,
    MM5EDXFlashlight, MM5EDXNotification, MM5EDXTemperature,
    MM5EDXLowPower, MM5EDXFPS, MM5EDXCount
};
static NSString *const kMM5EDXNames[] = {
    @"orientation", @"download", @"bluetooth", @"flashlight",
    @"notification", @"temperature", @"lowpower", @"fps"
};
static NSString *const kMM5EDXSwitchKeys[] = {
    @"dynamicXOrientationEnabled", @"dynamicXDownloadEnabled",
    @"dynamicXBluetoothEnabled", @"dynamicXFlashlightEnabled",
    @"dynamicXNotificationRemoved", @"dynamicXTemperatureEnabled",
    @"dynamicXLowPowerEnabled", @"dynamicXFPSRemoved"
};
static const int kMM5EDXPriorities[] = {80, 50, 70, 90, 100, 10, 5, 1};
static NSString *const kMM5EDXFuseNames[] = {
    @"com.dynamicx.orientation.fuse", @"com.dynamicx.download.fuse",
    @"com.dynamicx.bluetooth.fuse", nil,
    @"com.dynamicx.notification.fuse",
    @"com.dynamicx.temperature.fuse", nil,
    @"com.dynamicx.fps.fresh.fuse"
};
static BOOL MM5EDXEnabled(MM5EDXModule m) {
    // 重构只留 5 功能:方向锁/下载/蓝牙/手电筒/低电量;
    // 通知/温度/帧率上岛全删恒关。
    if (m == MM5EDXNotification || m == MM5EDXTemperature ||
        m == MM5EDXFPS) return NO;
    if (MMOnDefaultOff(kMM5EDXSwitchKeys[m])) return YES;
    // 门控快照在 SpringBoard 可能恒关(开关后开、prefschanged
    // 未刷新到本批次):直读偏好文件/域兜底,显式值优先。
    id v = MM5EPrefs()[kMM5EDXSwitchKeys[m]];
    if ([v isKindOfClass:[NSNumber class]] ||
        [v isKindOfClass:[NSString class]])
        return [v boolValue];
    return NO;
}
static NSString *MM5EDXFusePath(MM5EDXModule m) {
    if (!kMM5EDXFuseNames[m]) return nil;
    return [@"/var/mobile/Library/Preferences/"
        stringByAppendingString:kMM5EDXFuseNames[m]];
}

// ---- 岛占用仲裁(原版 TryAcquire/Release/OwnedBy 语义) ----
static char mm5eDXOwner[32];
static int mm5eDXOwnerPriority = -1;
static void (*mm5eDXPreempt)(void);
static BOOL MM5EDXOwnedBy(MM5EDXModule m) {
    return mm5eDXOwner[0] &&
        strcmp(mm5eDXOwner, kMM5EDXNames[m].UTF8String) == 0;
}
static void MM5EDXRelease(MM5EDXModule m) {
    if (MM5EDXOwnedBy(m)) {
        mm5eDXOwner[0] = 0;
        mm5eDXOwnerPriority = -1;
        mm5eDXPreempt = NULL;
    }
}
static BOOL MM5EDXTryAcquire(MM5EDXModule m, void (*preempt)(void)) {
    if (!MM5EDXEnabled(m)) return NO;
    const char *name = kMM5EDXNames[m].UTF8String;
    int priority = kMM5EDXPriorities[m];
    if (!mm5eDXOwner[0]) {
        strlcpy(mm5eDXOwner, name, sizeof(mm5eDXOwner));
        mm5eDXOwnerPriority = priority;
        mm5eDXPreempt = preempt;
        return YES;
    }
    if (strcmp(mm5eDXOwner, name) == 0) {
        mm5eDXOwnerPriority = priority;
        if (preempt) mm5eDXPreempt = preempt;
        return YES;
    }
    if (mm5eDXOwnerPriority >= priority) return NO;
    char old[32];
    strlcpy(old, mm5eDXOwner, sizeof(old));
    void (*oldPreempt)(void) = mm5eDXPreempt;
    if (oldPreempt) oldPreempt();
    if (strcmp(mm5eDXOwner, old) == 0) {
        mm5eDXOwner[0] = 0;
        mm5eDXOwnerPriority = -1;
        mm5eDXPreempt = NULL;
    }
    strlcpy(mm5eDXOwner, name, sizeof(mm5eDXOwner));
    mm5eDXOwnerPriority = priority;
    mm5eDXPreempt = preempt;
    return YES;
}

// ---- 模块状态(视图内容) ----
static id mm5eDXElements[MM5EDXCount];
static NSTimeInterval mm5eDXExpireAt[MM5EDXCount];
static NSString *mm5eDXLeadingText[MM5EDXCount];
static NSString *mm5eDXTrailingText[MM5EDXCount];
static UIImage *mm5eDXLeadingImage[MM5EDXCount];
static double mm5eDXProgress[MM5EDXCount];
static id mm5eDXController; // 强引用:weak 时 controller 被系统回收后捕获失效,模块永不上岛
static IMP mm5eOrigApertureAppear;
static IMP mm5eOrigRegisterElement;
static IMP mm5eOrigApertureLayout;
static IMP mm5eOrigReevaluatePromoted;
static IMP mm5eOrigHostWillLayout;

static void MM5EDXHide(MM5EDXModule m);
static void MM5EDXInstallCaptureHooks(void);
static UIView *MM5EDXBuildView(MM5EDXModule m, NSInteger kind);
static void MM5EDXRefreshViews(MM5EDXModule m);

// ---- element 动态类 ----
static MM5EDXModule MM5EDXModuleForElement(id element) {
    NSNumber *n = objc_getAssociatedObject(element,
        @selector(mm5eModuleIndex));
    return n ? (MM5EDXModule)n.integerValue : MM5EDXOrientation;
}
// CI #205 根因:element 对象 ivar 原用 object_setIvar 裸写指针
// 不 retain、且动态类无 dealloc 释放,clientStorage/视图/标识
// 被系统释放后 Hide/Tick 读回野指针,ARC retain 崩 SpringBoard。
// 修:setter 强引用(object_setIvarWithStrongDefault,动态 ivar
// 无 ownership 元数据时按 strong),layoutHost/elementHost 用
// objc_storeWeak 防与宿主成环且宿主死后自动置 nil;dealloc
// 逐个释放。getter 先裸读校验再返回,标量误读不 retain。
static BOOL MM5EDXElemIvarSlot(id self, const char *name,
                               char type, Ivar *ivarOut,
                               void **slotOut) {
    if (!self || !name) return NO;
    Class cls = object_getClass(self);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return NO;
    const char *enc = ivar_getTypeEncoding(ivar);
    if (!enc || !enc[0]) return NO;
    BOOL typeOK = (type == '@')
        ? (enc[0] == '@')
        : (type == 'q' ? (enc[0] == 'q' || enc[0] == 'Q' ||
                          enc[0] == 'l' || enc[0] == 'L')
        : (type == 'B' ? (enc[0] == 'B' || enc[0] == 'c')
        : (enc[0] == type)));
    if (!typeOK) return NO;
    ptrdiff_t offset = ivar_getOffset(ivar);
    size_t size = (type == 'B') ? 1 : (type == 'f' ? 4 : 8);
    if (offset < 0 ||
        (size_t)offset + size > class_getInstanceSize(cls))
        return NO;
    if (ivarOut) *ivarOut = ivar;
    if (slotOut)
        *slotOut = (char *)(__bridge void *)self + offset;
    return YES;
}
static BOOL MM5EDXElemIsWeakIvar(NSString *name) {
    return [name isEqualToString:@"_layoutHost"] ||
           [name isEqualToString:@"_elementHost"];
}
// CI #208 卡注销:SAUISystemApertureManager
// _reevaluatePromotedElements insertObject:nil 异常。Hide 新增
// 清 layoutHost/elementHost/clientStorage 后,系统布局重算仍
// 把已 invalidate 的 element 当 promoted 候选,插入其 host/
// storage/标识(nil)崩。修:Hide 不清这三槽、element 退役强
// 引用延迟释放、标识 getter 永不 nil、promoted 重算异常兜底。
static NSMutableArray *mm5eDXRetired;
static void MM5EDXRetire(id element) {
    if (!element) return;
    if (!mm5eDXRetired) mm5eDXRetired = [NSMutableArray array];
    if (![mm5eDXRetired containsObject:element])
        [mm5eDXRetired addObject:element];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(10 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            [mm5eDXRetired removeObject:element];
        });
}
static id MM5EDXElemIvarGet(id self, SEL _cmd) {
    NSString *name = [@"_" stringByAppendingString:
        NSStringFromSelector(_cmd)];
    Ivar ivar = NULL; void *slot = NULL;
    if (!MM5EDXElemIvarSlot(self, name.UTF8String, '@',
                            &ivar, &slot))
        return nil;
    if (MM5EDXElemIsWeakIvar(name))
        return ((id (*)(void *))objc_loadWeak)(slot);
    __unsafe_unretained id value = *(__unsafe_unretained id *)slot;
    if (!MM5EPlausibleObjectPtr((__bridge const void *)value))
        value = nil;
    if (!value) {
        // 标识类 getter 永不 nil:系统 promoted 重算会把标识
        // insertObject 进数组,nil 即 NSInvalidArgument 崩注销。
        NSString *selName = NSStringFromSelector(_cmd);
        if ([selName isEqualToString:@"elementIdentifier"])
            return @"com.dynamicx.element";
        if ([selName isEqualToString:@"clientIdentifier"])
            return @"com.apple.springboard";
    }
    return value;
}
static void MM5EDXElemIvarSet(id self, SEL _cmd, id value) {
    NSString *sel = NSStringFromSelector(_cmd); // setXxx:
    if (sel.length < 5) return;
    NSString *base = [sel substringWithRange:
        NSMakeRange(3, sel.length - 4)];
    NSString *name = [base hasPrefix:@"UCS"]
        ? [@"_" stringByAppendingString:base]
        : [NSString stringWithFormat:@"_%@%@",
            [[base substringToIndex:1] lowercaseString],
            [base substringFromIndex:1]];
    Ivar ivar = NULL; void *slot = NULL;
    if (!MM5EDXElemIvarSlot(self, name.UTF8String, '@',
                            &ivar, &slot))
        return;
    if (value && !MM5EPlausibleObjectPtr(
            (__bridge const void *)value))
        return;
    if (MM5EDXElemIsWeakIvar(name))
        ((id (*)(void *, id))objc_storeWeak)(slot, value);
    else
        object_setIvarWithStrongDefault(self, ivar, value);
}
static NSString *MM5EDXElemSetterIvarName(SEL _cmd) {
    NSString *sel = NSStringFromSelector(_cmd);
    if (sel.length < 5) return nil;
    NSString *base = [sel substringWithRange:
        NSMakeRange(3, sel.length - 4)];
    return [NSString stringWithFormat:@"_%@%@",
        [[base substringToIndex:1] lowercaseString],
        [base substringFromIndex:1]];
}
static NSInteger MM5EDXElemIntGet(id self, SEL _cmd) {
    NSString *name = [@"_" stringByAppendingString:
        NSStringFromSelector(_cmd)];
    void *slot = NULL;
    if (!MM5EDXElemIvarSlot(self, name.UTF8String, 'q',
                            NULL, &slot))
        return 0;
    return *(NSInteger *)slot;
}
static void MM5EDXElemIntSet(id self, SEL _cmd, NSInteger value) {
    NSString *name = MM5EDXElemSetterIvarName(_cmd);
    void *slot = NULL;
    if (!name || !MM5EDXElemIvarSlot(self, name.UTF8String, 'q',
                                     NULL, &slot))
        return;
    *(NSInteger *)slot = value;
}
static BOOL MM5EDXElemBoolGet(id self, SEL _cmd) {
    NSString *name = [@"_" stringByAppendingString:
        NSStringFromSelector(_cmd)];
    void *slot = NULL;
    if (!MM5EDXElemIvarSlot(self, name.UTF8String, 'B',
                            NULL, &slot))
        return NO;
    return *(unsigned char *)slot != 0;
}
static void MM5EDXElemBoolSet(id self, SEL _cmd, BOOL value) {
    NSString *name = MM5EDXElemSetterIvarName(_cmd);
    void *slot = NULL;
    if (!name || !MM5EDXElemIvarSlot(self, name.UTF8String, 'B',
                                     NULL, &slot))
        return;
    *(unsigned char *)slot = value ? 1 : 0;
}
static float MM5EDXElemFloatGet(id self, SEL _cmd) {
    NSString *name = [@"_" stringByAppendingString:
        NSStringFromSelector(_cmd)];
    void *slot = NULL;
    if (!MM5EDXElemIvarSlot(self, name.UTF8String, 'f',
                            NULL, &slot))
        return 0;
    return *(float *)slot;
}
static void MM5EDXElemFloatSet(id self, SEL _cmd, float value) {
    NSString *name = MM5EDXElemSetterIvarName(_cmd);
    void *slot = NULL;
    if (!name || !MM5EDXElemIvarSlot(self, name.UTF8String, 'f',
                                     NULL, &slot))
        return;
    *(float *)slot = value;
}
static BOOL MM5EDXElemMarker(id self, SEL _cmd) { return YES; }
// dealloc:self 必须 __unsafe_unretained 防 ARC 复活已释放对象;
// 强 ivar 逐个置 nil 释放,weak 槽注销,再调 NSObject dealloc。
static void MM5EDXElemDealloc(__unsafe_unretained id self,
                              SEL _cmd) {
    static NSString *const kStrong[] = {
        @"_clientStorage", @"_scene", @"_clientIdentifier",
        @"_elementIdentifier", @"_leadingView", @"_trailingView",
        @"_minimalView", @"_detachedMinimalView",
        @"_UCS14IEnaSVdnmFCQzkkVMkRDOO", @"_appicon",
        @"_notifiymvc", @"_imgview", @"_imgview2", @"_imgview3",
        @"_imgview4"};
    for (NSUInteger i = 0;
         i < sizeof(kStrong) / sizeof(kStrong[0]); i++) {
        Ivar ivar = NULL; void *slot = NULL;
        if (MM5EDXElemIvarSlot(self, kStrong[i].UTF8String, '@',
                               &ivar, &slot) &&
            MM5EPlausibleObjectPtr(*(void **)slot))
            object_setIvarWithStrongDefault(self, ivar, nil);
        else if (slot)
            *(void **)slot = NULL;
    }
    for (NSString *name in @[@"_layoutHost", @"_elementHost"]) {
        void *slot = NULL;
        if (MM5EDXElemIvarSlot(self, name.UTF8String, '@',
                               NULL, &slot))
            ((id (*)(void *, id))objc_storeWeak)(slot, nil);
    }
    struct objc_super sup = { self, [NSObject class] };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)
        (&sup, sel_registerName("dealloc"));
}
static id MM5EDXElemInit(id self, SEL _cmd) {
    struct objc_super sup = { self, [NSObject class] };
    self = ((id (*)(struct objc_super *, SEL))objc_msgSendSuper)
        (&sup, @selector(init));
    if (self) {
        MM5EDXElemIntSet(self, @selector(setLayoutMode:), 2);
        MM5EDXElemIntSet(self, @selector(setPreferredLayoutMode:), 2);
    }
    return self;
}
static id MM5EDXElemInitOverrides(id self, SEL _cmd, NSUInteger v) {
    self = MM5EDXElemInit(self, @selector(init));
    if (self)
        MM5EDXElemIntSet(self,
            @selector(setStatusBarStyleOverrides:), (NSInteger)v);
    return self;
}
static id MM5EDXElemView(id self, SEL _cmd) {
    NSString *sel = NSStringFromSelector(_cmd);
    NSInteger kind = [sel isEqualToString:@"leadingView"] ? 0 :
        [sel isEqualToString:@"trailingView"] ? 1 :
        [sel isEqualToString:@"minimalView"] ? 2 : 3;
    id cached = MM5EDXElemIvarGet(self, _cmd);
    if ([cached isKindOfClass:[UIView class]]) return cached;
    UIView *view = MM5EDXBuildView(MM5EDXModuleForElement(self), kind);
    if (view) {
        NSString *setter = [NSString stringWithFormat:@"set%@%@:",
            [[sel substringToIndex:1] uppercaseString],
            [sel substringFromIndex:1]];
        MM5EDXElemIvarSet(self, NSSelectorFromString(setter), view);
    }
    return view;
}
static id MM5EDXElemSelf(id self, SEL _cmd) { return self; }
static BOOL MM5EDXElemYes(id self, SEL _cmd) { return YES; }
static BOOL MM5EDXElemNo(id self, SEL _cmd) { return NO; }
static BOOL MM5EDXElemNoObj(id self, SEL _cmd, id arg) { return NO; }
static BOOL MM5EDXElemNo2Obj(id self, SEL _cmd, id a, id b) {
    return NO;
}
static NSInteger MM5EDXElemMinusOne(id self, SEL _cmd) { return -1; }
static NSInteger MM5EDXElemZero(id self, SEL _cmd) { return 0; }
static NSInteger MM5EDXElemThree(id self, SEL _cmd) { return 3; }
static void MM5EDXElemNoop(id self, SEL _cmd) {}
static void MM5EDXElemNoopObj(id self, SEL _cmd, id arg) {}
static void MM5EDXElemNoopBool(id self, SEL _cmd, BOOL arg) {}
static void MM5EDXElemNoopInt(id self, SEL _cmd, int arg) {}
static void MM5EDXElemSetLayoutModeReason(id self, SEL _cmd,
                                          NSInteger mode,
                                          NSInteger reason) {
    MM5EDXElemIntSet(self, @selector(setLayoutMode:), mode);
}
static BOOL MM5EDXElemHandleEvent(id self, SEL _cmd, NSInteger event) {
    return NO;
}
static UIEdgeInsets MM5EDXElemOutsets(id self, SEL _cmd,
                                     NSInteger mode,
                                     UIEdgeInsets suggested,
                                     UIEdgeInsets maximum) {
    // 原版:mode!=3 时左右各加宽度收缩(12 或 2),mode3 底边兜底。
    UIEdgeInsets out = suggested;
    if (mode != 3) {
        CGFloat contraction = 2;
        out.left += contraction;
        out.right += contraction;
    } else if (out.bottom == 0) {
        out.bottom = 8;
    }
    return out;
}
static id MM5EDXElemScene(id self, SEL _cmd) {
    Class sceneCls = objc_getClass("FBScene");
    id scene = MM5EIvar(self, "_scene");
    if (scene)
        return (!sceneCls || [scene isKindOfClass:sceneCls])
            ? scene : nil;
    Class settingsCls = objc_getClass("FBSSceneSettings");
    if (!sceneCls || !settingsCls) return nil;
    @try {
        id settings = [[settingsCls alloc] init];
        [settings setValue:@NO forKey:@"_active"];
        [settings setValue:@YES forKey:@"_invalidated"];
        scene = [[sceneCls alloc] init];
        [scene setValue:settings forKey:@"_settings"];
        @try {
            [scene setValue:@NO forKey:@"_active"];
            [scene setValue:@YES forKey:@"_invalidated"];
        } @catch (NSException *e) {}
        MM5EDXElemIvarSet(self, @selector(setScene:), scene);
    } @catch (NSException *e) { return nil; }
    return scene;
}
static Class MM5EDXElementClass(MM5EDXModule m) {
    static NSString *const kClassNames[] = {
        @"DynamicXOrientationElement", @"DynamicXDownloadElement",
        @"DynamicXBluetoothElement", @"DynamicXFlashlightElement",
        @"DynamicXNotificationElement", @"DynamicXTemperatureElement",
        @"DynamicXLowPowerElement", @"DynamicXFPSElement"
    };
    NSString *name = kClassNames[m];
    Class cls = objc_getClass(name.UTF8String);
    if (cls) {
        // 同名类已存在:只认本模块建的(带 marker 且父类 NSObject);
        // 原版 DynamicX 等外来同名类布局未知,冒充写入会写坏
        // ivar(CI #195/#205 同类),宁可本模块不显示。
        Method marker = class_getInstanceMethod(cls,
            NSSelectorFromString(@"mm5eDynamicXElementMarker"));
        return (marker &&
                method_getImplementation(marker) ==
                    (IMP)MM5EDXElemMarker &&
                class_getSuperclass(cls) == [NSObject class])
            ? cls : nil;
    }
    // 父类恒 NSObject(原版即 NSObject 子类挂 SAElement 协议,
    // 不冒充任何未加载私有基类)。
    cls = objc_allocateClassPair([NSObject class], name.UTF8String, 0);
    if (!cls) return nil;
    struct { const char *name; const char *type; NSUInteger size;
             uint8_t align; } ivars[] = {
        {"_clientStorage", "@", 8, 3}, {"_scene", "@", 8, 3},
        {"_layoutHost", "@", 8, 3}, {"_elementHost", "@", 8, 3},
        {"_clientIdentifier", "@", 8, 3},
        {"_elementIdentifier", "@", 8, 3},
        {"_leadingView", "@", 8, 3}, {"_trailingView", "@", 8, 3},
        {"_minimalView", "@", 8, 3},
        {"_detachedMinimalView", "@", 8, 3},
        {"_UCS14IEnaSVdnmFCQzkkVMkRDOO", "@", 8, 3},
        {"_appicon", "@", 8, 3}, {"_notifiymvc", "@", 8, 3},
        {"_imgview", "@", 8, 3}, {"_imgview2", "@", 8, 3},
        {"_imgview3", "@", 8, 3}, {"_imgview4", "@", 8, 3},
        {"_layoutMode", "q", 8, 3},
        {"_preferredLayoutMode", "q", 8, 3},
        {"_statusBarStyleOverrides", "Q", 8, 3},
        {"_suppressed", "B", 1, 0}, {"_delaystarted", "B", 1, 0},
        {"_miniwidth", "f", 4, 2}, {"_miniheight", "f", 4, 2},
        {"_expwidth", "f", 4, 2},
        {"_dxLastLayoutWidth10", "d", 8, 3},
        {"_notificationCount", "q", 8, 3},
        {"_standardCompact", "B", 1, 0},
        {"_notificationSecondary", "B", 1, 0},
    };
    for (NSUInteger i = 0; i < sizeof(ivars) / sizeof(ivars[0]); i++) {
        if (!class_addIvar(cls, ivars[i].name, ivars[i].size,
                           ivars[i].align, ivars[i].type)) {
            objc_disposeClassPair(cls);
            return nil;
        }
    }
    struct { const char *sel; IMP imp; const char *types; } methods[] = {
        {"init", (IMP)MM5EDXElemInit, "@16@0:8"},
        {"ojbkflc", (IMP)MM5EDXElemNoop, "v16@0:8"},
        {"ojbkflc2", (IMP)MM5EDXElemNoop, "v16@0:8"},
        {"preferredEdgeOutsetsForLayoutMode:suggestedOutsets:"
         "maximumOutsets:", (IMP)MM5EDXElemOutsets,
         "{UIEdgeInsets=dddd}88@0:8q16{UIEdgeInsets=dddd}24"
         "{UIEdgeInsets=dddd}56"},
        {"layoutAxis", (IMP)MM5EDXElemMinusOne, "Q16@0:8"},
        {"element", (IMP)MM5EDXElemSelf, "@16@0:8"},
        {"viewProvider", (IMP)MM5EDXElemSelf, "@16@0:8"},
        {"isMinimalPresentationPossible", (IMP)MM5EDXElemYes, "B16@0:8"},
        {"leadingView", (IMP)MM5EDXElemView, "@16@0:8"},
        {"trailingView", (IMP)MM5EDXElemView, "@16@0:8"},
        {"minimalView", (IMP)MM5EDXElemView, "@16@0:8"},
        {"detachedMinimalView", (IMP)MM5EDXElemView, "@16@0:8"},
        {"updateLayout", (IMP)MM5EDXElemNoop, "v16@0:8"},
        {"layoutHostContainerViewDidLayoutSubviews:",
         (IMP)MM5EDXElemNoopObj, "v24@0:8@16"},
        {"preferredLayoutMode", (IMP)MM5EDXElemIntGet, "q16@0:8"},
        {"setBbflc:", (IMP)MM5EDXElemNoopInt, "v20@0:8i16"},
        {"acceptsFullScreenTransitionFromSceneWithIdentifier:"
         "ofBundleId:", (IMP)MM5EDXElemNo2Obj, "B32@0:8@16@24"},
        {"delaycanclenodjsmini", (IMP)MM5EDXElemNoop, "v16@0:8"},
        {"dismissWithBNcontent:", (IMP)MM5EDXElemNoopBool, "v20@0:8B16"},
        {"defaultAction", (IMP)MM5EDXElemNoop, "v16@0:8"},
        {"shouldSuppressElementWhilePresentingAppWithBundleId:",
         (IMP)MM5EDXElemNoObj, "B24@0:8@16"},
        {"shouldSuppressElementWhileOnCoversheet",
         (IMP)MM5EDXElemNo, "B16@0:8"},
        {"shouldIgnoreSystemChromeSuppression",
         (IMP)MM5EDXElemYes, "B16@0:8"},
        {"hasActivityBehavior", (IMP)MM5EDXElemNo, "B16@0:8"},
        {"handleElementViewEvent:", (IMP)MM5EDXElemHandleEvent,
         "B24@0:8q16"},
        {"setLayoutMode:reason:", (IMP)MM5EDXElemSetLayoutModeReason,
         "v32@0:8q16q24"},
        {"minimumSupportedLayoutMode", (IMP)MM5EDXElemZero, "q16@0:8"},
        {"maximumSupportedLayoutMode", (IMP)MM5EDXElemThree, "q16@0:8"},
        {"scene", (IMP)MM5EDXElemScene, "@16@0:8"},
        {"setScene:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"initWithStatusBarStyleOverrides:",
         (IMP)MM5EDXElemInitOverrides, "@24@0:8Q16"},
        {"statusBarStyleOverrides", (IMP)MM5EDXElemIntGet, "Q16@0:8"},
        {"setStatusBarStyleOverrides:", (IMP)MM5EDXElemIntSet,
         "v24@0:8Q16"},
        {"_isAssociatedWithApplicationWithBundleIdentifier:",
         (IMP)MM5EDXElemNoObj, "B24@0:8@16"},
        {"UCS14IEnaSVdnmFCQzkkVMkRDOO", (IMP)MM5EDXElemIvarGet,
         "@16@0:8"},
        {"setUCS14IEnaSVdnmFCQzkkVMkRDOO:", (IMP)MM5EDXElemIvarSet,
         "v24@0:8@16"},
        {"appicon", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setAppicon:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"notifiymvc", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setNotifiymvc:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"delaystarted", (IMP)MM5EDXElemBoolGet, "B16@0:8"},
        {"setDelaystarted:", (IMP)MM5EDXElemBoolSet, "v20@0:8B16"},
        {"miniwidth", (IMP)MM5EDXElemFloatGet, "f16@0:8"},
        {"setMiniwidth:", (IMP)MM5EDXElemFloatSet, "v20@0:8f16"},
        {"miniheight", (IMP)MM5EDXElemFloatGet, "f16@0:8"},
        {"setMiniheight:", (IMP)MM5EDXElemFloatSet, "v20@0:8f16"},
        {"expwidth", (IMP)MM5EDXElemFloatGet, "f16@0:8"},
        {"setExpwidth:", (IMP)MM5EDXElemFloatSet, "v20@0:8f16"},
        {"clientStorage", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setClientStorage:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"layoutMode", (IMP)MM5EDXElemIntGet, "q16@0:8"},
        {"setLayoutMode:", (IMP)MM5EDXElemIntSet, "v24@0:8q16"},
        {"setPreferredLayoutMode:", (IMP)MM5EDXElemIntSet, "v24@0:8q16"},
        {"layoutHost", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setLayoutHost:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"elementHost", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setElementHost:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"clientIdentifier", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setClientIdentifier:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"elementIdentifier", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setElementIdentifier:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"suppressed", (IMP)MM5EDXElemBoolGet, "B16@0:8"},
        {"setSuppressed:", (IMP)MM5EDXElemBoolSet, "v20@0:8B16"},
        {"setLeadingView:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"setTrailingView:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"setMinimalView:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"setDetachedMinimalView:", (IMP)MM5EDXElemIvarSet,
         "v24@0:8@16"},
        {"imgview", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setImgview:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"imgview2", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setImgview2:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"imgview3", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setImgview3:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"imgview4", (IMP)MM5EDXElemIvarGet, "@16@0:8"},
        {"setImgview4:", (IMP)MM5EDXElemIvarSet, "v24@0:8@16"},
        {"dealloc", (IMP)MM5EDXElemDealloc, "v16@0:8"},
        {"mm5eDynamicXElementMarker", (IMP)MM5EDXElemMarker,
         "B16@0:8"},
    };
    for (NSUInteger i = 0; i < sizeof(methods) / sizeof(methods[0]); i++) {
        if (!class_addMethod(cls, sel_registerName(methods[i].sel),
                             methods[i].imp, methods[i].types)) {
            objc_disposeClassPair(cls);
            return nil;
        }
    }
    for (NSString *protoName in @[@"SAElement",
        @"SAElementIdentifying", @"SAElementViewProviding",
        @"SAUIElementViewProviding", @"SAUILayoutSpecifying",
        @"SBSystemApertureStatusBarStyleOverridesRepresenting",
        @"SBSystemApertureLayoutCustomizing",
        @"SBSystemApertureSuppressible"]) {
        Protocol *proto = objc_getProtocol(protoName.UTF8String);
        if (proto) class_addProtocol(cls, proto);
    }
    objc_registerClassPair(cls);
    return cls;
}

// ---- 图标校准(原版 ScalePercent/HorizontalAdjustment 键) ----
static double MM5EDXIconScale(MM5EDXModule m) {
    static NSString *const kKeys[] = {
        @"OrientationIconScalePercent", @"DownloadIconScalePercent",
        @"BluetoothIconScalePercent", @"FlashlightIconScalePercent",
        @"NotificationIconScalePercent",
        @"TemperatureIconScalePercent",
        @"LowPowerIconScalePercent", @"FPSIconScalePercent"
    };
    double v = MMNumberOr(kKeys[m], 100);
    if (v <= 0) v = 100;
    return fmin(fmax(v, 10), 300) / 100.0;
}
static double MM5EDXIconAdjust(MM5EDXModule m) {
    static NSString *const kKeys[] = {
        @"OrientationIconHorizontalAdjustment",
        @"DownloadIconHorizontalAdjustment",
        @"BluetoothIconHorizontalAdjustment",
        @"FlashlightIconHorizontalAdjustment",
        @"NotificationStandaloneIconHorizontalAdjustment",
        @"TemperatureIconHorizontalAdjustment",
        @"LowPowerIconHorizontalAdjustment",
        @"FPSIconHorizontalAdjustment"
    };
    return fmin(fmax(MMNumberOr(kKeys[m], 0), -40), 40);
}

// ---- 视图构建(原版图标/颜色/尺寸) ----
// kind:0 leading 1 trailing 2 minimal 3 detachedMinimal
static UILabel *MM5EDXLabel(NSString *text, UIColor *color,
                            CGFloat size, BOOL mono) {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.text = text;
    label.textColor = color;
    label.font = mono
        ? [UIFont monospacedDigitSystemFontOfSize:size
                                           weight:UIFontWeightSemibold]
        : [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.5;
    label.numberOfLines = 1;
    label.tag = 501;
    return label;
}
static UIImageView *MM5EDXIconView(NSString *symbol, UIColor *tint,
                                   CGFloat size) {
    UIImageView *iv = [[UIImageView alloc]
        initWithFrame:CGRectMake(0, 0, size, size)];
    UIImage *img = [UIImage systemImageNamed:symbol];
    iv.image = [img imageWithRenderingMode:
        UIImageRenderingModeAlwaysTemplate];
    iv.tintColor = tint;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.tag = 500;
    return iv;
}
static UIView *MM5EDXBuildView(MM5EDXModule m, NSInteger kind) {
    UIView *view = [[UIView alloc]
        initWithFrame:CGRectMake(0, 0, 44, 44)];
    view.backgroundColor = [UIColor clearColor];
    view.userInteractionEnabled = NO;
    double scale = MM5EDXIconScale(m);
    double adjust = MM5EDXIconAdjust(m);
    @try {
        switch (m) {
        case MM5EDXOrientation: {
            if (kind == 1) break;
            BOOL landscape = [mm5eDXTrailingText[m]
                isEqualToString:@"landscape"];
            NSString *symbol = landscape
                ? @"iphone.gen3.landscape" : @"iphone.gen3";
            if (![UIImage systemImageNamed:symbol])
                symbol = landscape ? @"iphone.landscape" : @"iphone";
            UIImageView *iv = MM5EDXIconView(symbol,
                [UIColor whiteColor], (CGFloat)(24 * scale));
            iv.center = CGPointMake(22 + adjust, 22);
            [view addSubview:iv];
            break;
        }
        case MM5EDXDownload: {
            if (kind == 0) {
                UIImageView *iv = [[UIImageView alloc]
                    initWithFrame:CGRectMake(6, 6, 32, 32)];
                iv.image = mm5eDXLeadingImage[m];
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.layer.cornerRadius = 8;
                iv.layer.masksToBounds = YES;
                iv.tag = 500;
                [view addSubview:iv];
                // 环形进度(CAShapeLayer strokeEnd,原版同)。
                CAShapeLayer *ring = [CAShapeLayer layer];
                ring.frame = CGRectMake(2, 2, 40, 40);
                ring.path = [UIBezierPath
                    bezierPathWithArcCenter:CGPointMake(20, 20)
                                     radius:18
                                 startAngle:-M_PI_2
                                   endAngle:M_PI * 1.5
                                  clockwise:YES].CGPath;
                ring.fillColor = [UIColor clearColor].CGColor;
                ring.strokeColor = [UIColor systemBlueColor].CGColor;
                ring.lineWidth = 3;
                ring.lineCap = kCALineCapRound;
                ring.strokeEnd = (CGFloat)mm5eDXProgress[m];
                ring.name = @"ti.install.strokeEnd";
                [view.layer addSublayer:ring];
            } else if (kind == 1) {
                UILabel *label = MM5EDXLabel(
                    mm5eDXTrailingText[m] ?: @"",
                    [UIColor whiteColor], 15, YES);
                label.frame = CGRectMake(0, 8, 64, 28);
                [view addSubview:label];
                view.frame = CGRectMake(0, 0, 64, 44);
            }
            break;
        }
        case MM5EDXBluetooth: {
            if (kind == 0 || kind >= 2) {
                UIImageView *iv = MM5EDXIconView(@"airpodspro",
                    [UIColor whiteColor], (CGFloat)(28 * scale));
                iv.center = CGPointMake(22 + adjust, 22);
                [view addSubview:iv];
            } else {
                UILabel *label = MM5EDXLabel(
                    mm5eDXTrailingText[m] ?: @"",
                    [UIColor whiteColor], 15, YES);
                label.frame = CGRectMake(0, 8, 56, 28);
                [view addSubview:label];
                view.frame = CGRectMake(0, 0, 56, 44);
            }
            break;
        }
        case MM5EDXFlashlight: {
            if (kind == 0 || kind >= 2) {
                UIImageView *iv = MM5EDXIconView(
                    @"flashlight.on.fill",
                    [UIColor systemBlueColor], (CGFloat)(24 * scale));
                iv.center = CGPointMake(22 + adjust, 22);
                [view addSubview:iv];
            } else {
                UILabel *label = MM5EDXLabel(
                    mm5eDXTrailingText[m] ?: @"",
                    [UIColor whiteColor], 15, YES);
                label.frame = CGRectMake(0, 8, 56, 28);
                [view addSubview:label];
                view.frame = CGRectMake(0, 0, 56, 44);
            }
            break;
        }
        case MM5EDXNotification: {
            if (kind == 0) {
                UIImageView *iv = [[UIImageView alloc]
                    initWithFrame:CGRectMake(6, 6, 32, 32)];
                iv.image = mm5eDXLeadingImage[m];
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.layer.cornerRadius = 8;
                iv.layer.masksToBounds = YES;
                iv.tag = 500;
                [view addSubview:iv];
            } else if (kind == 1) {
                UILabel *label = MM5EDXLabel(
                    mm5eDXTrailingText[m] ?: @"",
                    [UIColor whiteColor], 14, NO);
                label.textAlignment = NSTextAlignmentLeft;
                label.frame = CGRectMake(4, 8, 170, 28);
                [view addSubview:label];
                view.frame = CGRectMake(0, 0, 178, 44);
            } else {
                UIImageView *iv = [[UIImageView alloc]
                    initWithFrame:CGRectMake(8, 8, 28, 28)];
                iv.image = mm5eDXLeadingImage[m];
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.layer.cornerRadius = 7;
                iv.layer.masksToBounds = YES;
                iv.tag = 500;
                [view addSubview:iv];
            }
            break;
        }
        case MM5EDXTemperature: {
            if (kind == 0 || kind >= 2) {
                double temp = mm5eDXProgress[m];
                UIColor *tint = temp >= 40
                    ? [UIColor systemRedColor]
                    : temp >= 35 ? [UIColor systemOrangeColor]
                    : temp <= 15 ? [UIColor systemBlueColor]
                                 : [UIColor systemGrayColor];
                UIImageView *iv = MM5EDXIconView(@"thermometer.high",
                    tint, (CGFloat)(24 * scale));
                iv.center = CGPointMake(22 + adjust, 22);
                [view addSubview:iv];
            } else {
                UILabel *label = MM5EDXLabel(
                    mm5eDXTrailingText[m] ?: @"",
                    [UIColor whiteColor], 15, YES);
                label.frame = CGRectMake(0, 8, 64, 28);
                [view addSubview:label];
                view.frame = CGRectMake(0, 0, 64, 44);
            }
            break;
        }
        case MM5EDXLowPower: {
            // 原版手绘电池:黄填充+白边+黑缺口。
            if (kind == 1) break;
            UIView *body = [[UIView alloc]
                initWithFrame:CGRectMake(8 + adjust, 14, 26, 16)];
            body.backgroundColor = [UIColor systemYellowColor];
            body.layer.cornerRadius = 5;
            body.layer.cornerCurve = kCACornerCurveContinuous;
            body.layer.borderWidth = 1.5;
            body.layer.borderColor = [UIColor whiteColor].CGColor;
            body.tag = 500;
            [view addSubview:body];
            UIView *tip = [[UIView alloc]
                initWithFrame:CGRectMake(35 + adjust, 18, 3, 8)];
            tip.backgroundColor = [UIColor whiteColor];
            tip.layer.cornerRadius = 1.5;
            [view addSubview:tip];
            break;
        }
        case MM5EDXFPS: {
            if (kind == 1) break;
            UILabel *label = MM5EDXLabel(
                mm5eDXTrailingText[m] ?: @"0",
                [UIColor systemGreenColor], 17, YES);
            label.frame = CGRectMake(0, 8, 52, 28);
            [view addSubview:label];
            view.frame = CGRectMake(0, 0, 52, 44);
            break;
        }
        default: break;
        }
    } @catch (NSException *e) {}
    return view;
}
static void MM5EDXRefreshViews(MM5EDXModule m) {
    id element = mm5eDXElements[m];
    if (!element) return;
    // 已建视图就地刷新文字/图标/进度,未建的下次构建取新值。
    for (NSString *selName in @[@"leadingView", @"trailingView",
                                @"minimalView",
                                @"detachedMinimalView"]) {
        UIView *view = MM5EIvar(element,
            [@"_" stringByAppendingString:selName].UTF8String);
        if (![view isKindOfClass:[UIView class]]) continue;
        // 值没变绝不重设:0.25s tick 反复 setText/setImage
        // 触发灵动岛布局 churn,通知横幅自动消失定时被
        // 反复重置、横幅常驻(关 5 模块即正常实锤根源)。
        UILabel *label = [view viewWithTag:501];
        if ([label isKindOfClass:[UILabel class]] &&
            mm5eDXTrailingText[m] &&
            ![mm5eDXTrailingText[m] isEqualToString:@"landscape"] &&
            ![label.text isEqualToString:mm5eDXTrailingText[m]])
            label.text = mm5eDXTrailingText[m];
        UIImageView *iv = [view viewWithTag:500];
        if ([iv isKindOfClass:[UIImageView class]] &&
            mm5eDXLeadingImage[m] &&
            iv.image != mm5eDXLeadingImage[m] &&
            (m == MM5EDXDownload || m == MM5EDXNotification))
            iv.image = mm5eDXLeadingImage[m];
        for (CALayer *layer in view.layer.sublayers) {
            if ([layer isKindOfClass:[CAShapeLayer class]] &&
                [layer.name isEqualToString:@"ti.install.strokeEnd"] &&
                fabs(((CAShapeLayer *)layer).strokeEnd -
                     (CGFloat)mm5eDXProgress[m]) > 0.001)
                ((CAShapeLayer *)layer).strokeEnd =
                    (CGFloat)mm5eDXProgress[m];
        }
    }
}

// ---- 显示/隐藏(原版 register/invalidate 流程) ----
static void MM5EDXHide(MM5EDXModule m) {
    // 重入守卫:invalidate 可能同步回调 tick/preempt 再进 Hide。
    static BOOL hiding[MM5EDXCount];
    if (m < 0 || m >= MM5EDXCount || hiding[m]) return;
    hiding[m] = YES;
    // 先摘槽再 invalidate,防回调读到半隐藏 element 重复处理;
    // 本地强引用保活到清理完。
    id element = mm5eDXElements[m];
    mm5eDXElements[m] = nil;
    mm5eDXExpireAt[m] = 0;
    if (element) {
        @try {
            id storage = MM5EMsg(element,
                @selector(clientStorage));
            // 残留通知不消失:isValid 已假时此前跳过 invalidate,
            // 系统仍留着 element 呈现。无论 isValid 都发
            // invalidate,并藏已建视图兜底。
            for (NSString *selName in @[@"leadingView",
                    @"trailingView", @"minimalView",
                    @"detachedMinimalView"]) {
                UIView *v = MM5EIvar(element,
                    [@"_" stringByAppendingString:selName].UTF8String);
                if ([v isKindOfClass:[UIView class]]) {
                    v.hidden = YES;
                    v.alpha = 0;
                }
            }
            if (storage) {
                SEL sel = NSSelectorFromString(
                    @"invalidateWithReason:layoutModeChangeReason:");
                // 原版实参 (@"11", 1),签名 v,@,q;兼容旧 v,q,q
                // 编码,两种都守卫匹配才调用,防标量/对象误传。
                if (MM5ESignatureMatches(object_getClass(storage),
                        sel, @[@"v", @"@", @"q"]))
                    ((void (*)(id, SEL, id, NSInteger))
                        objc_msgSend)(storage, sel, @"11", 1);
                else if (MM5ESignatureMatches(
                             object_getClass(storage), sel,
                             @[@"v", @"q", @"q"]))
                    ((void (*)(id, SEL, NSInteger, NSInteger))
                        objc_msgSend)(storage, sel, 11, 1);
            }
            // 不清 clientStorage/layoutHost/elementHost:
            // invalidate 后系统布局重算仍可能读这三槽并
            // insertObject,nil 即崩(CI #208)。由系统摘除,
            // element 退役强引用 10 秒防 dealloc 清标识。
        } @catch (NSException *e) {}
        MM5EDXRetire(element);
    }
    NSString *fuse = MM5EDXFusePath(m);
    if (fuse) unlink(fuse.UTF8String);
    MM5EDXRelease(m);
    hiding[m] = NO;
}
static void MM5EDXPreemptOrientation(void) { MM5EDXHide(MM5EDXOrientation); }
static void MM5EDXPreemptDownload(void) { MM5EDXHide(MM5EDXDownload); }
static void MM5EDXPreemptBluetooth(void) { MM5EDXHide(MM5EDXBluetooth); }
static void MM5EDXPreemptFlashlight(void) { MM5EDXHide(MM5EDXFlashlight); }
static void MM5EDXPreemptNotification(void) {
    MM5EDXHide(MM5EDXNotification);
}
static void MM5EDXPreemptTemperature(void) {
    MM5EDXHide(MM5EDXTemperature);
}
static void MM5EDXPreemptLowPower(void) { MM5EDXHide(MM5EDXLowPower); }
static void MM5EDXPreemptFPS(void) { MM5EDXHide(MM5EDXFPS); }
static void (*const kMM5EDXPreempts[])(void) = {
    MM5EDXPreemptOrientation, MM5EDXPreemptDownload,
    MM5EDXPreemptBluetooth, MM5EDXPreemptFlashlight,
    MM5EDXPreemptNotification, MM5EDXPreemptTemperature,
    MM5EDXPreemptLowPower, MM5EDXPreemptFPS
};
static BOOL MM5EDXShow(MM5EDXModule m, NSTimeInterval duration) {
    if (!MM5EDXEnabled(m)) return NO;
    if (mm5eDXElements[m]) {
        // 系统已 invalidate 的 element(storage 失效)不得
        // 占槽假装显示:持久模块(duration=0)会永不上岛且
        // owner/fuse 一并卡死。失效先 Hide 清槽再重注册。
        id storage = MM5EMsg(mm5eDXElements[m],
            @selector(clientStorage));
        BOOL valid = storage && MM5EMsgBool(storage,
            NSSelectorFromString(@"isValid"));
        if (valid) {
            // 已显示不重置过期、不刷新视图:0.25s tick 反复
            // Show 是横幅不自动消失/岛常驻根源。状态变化由
            // 各 Tick 显式 Refresh。
            return YES;
        }
        MM5EDXHide(m);
    }
    id controller = mm5eDXController;
    if (!controller) {
        // controller 未捕获(viewDidAppear 已过/捕获 hook 签名
        // 不匹配):先补装捕获 hook,再遍历窗口 VC 树找
        // SBSystemApertureViewController 实例直接捕获,
        // 否则五模块永不上岛。
        MM5EDXInstallCaptureHooks();
        Class apertureCls =
            objc_getClass("SBSystemApertureViewController");
        if (apertureCls) {
            for (NSString *selName in @[@"sharedInstance",
                                        @"sharedController"]) {
                id shared = MM5EMsg(apertureCls,
                    NSSelectorFromString(selName));
                if ([shared isKindOfClass:apertureCls]) {
                    controller = shared;
                    break;
                }
            }
            if (!controller) {
                NSMutableArray *stack = [NSMutableArray array];
                for (UIScene *scene in [UIApplication
                        sharedApplication].connectedScenes) {
                    if (![scene isKindOfClass:
                            [UIWindowScene class]]) continue;
                    for (UIWindow *win in
                            ((UIWindowScene *)scene).windows)
                        if (win.rootViewController)
                            [stack addObject:win.rootViewController];
                }
                while (stack.count && !controller) {
                    UIViewController *vc = stack.lastObject;
                    [stack removeLastObject];
                    if ([vc isKindOfClass:apertureCls]) {
                        controller = vc;
                        break;
                    }
                    [stack addObjectsFromArray:
                        vc.childViewControllers];
                    if (vc.presentedViewController)
                        [stack addObject:vc.presentedViewController];
                }
            }
            if (controller) mm5eDXController = controller;
        }
        if (!controller) return NO;
    }
    SEL regSel = @selector(registerElement:);
    if (!MM5ESignatureMatches(object_getClass(controller),
            regSel, @[@"@", @"@"]))
        return NO;
    NSString *fuse = MM5EDXFusePath(m);
    // 残留 fuse(element 槽已空:系统 dismiss/上次崩溃/
    // 原版残留)不得永久挡上岛,清掉再走正常流程。
    if (fuse && access(fuse.UTF8String, F_OK) == 0)
        unlink(fuse.UTF8String);
    // owner 残留(占用模块 element 已空)先释放防全岛卡死。
    for (NSInteger i = 0; i < MM5EDXCount; i++)
        if (i != m && MM5EDXOwnedBy((MM5EDXModule)i) &&
            !mm5eDXElements[i])
            MM5EDXRelease((MM5EDXModule)i);
    if (!MM5EDXTryAcquire(m, kMM5EDXPreempts[m])) return NO;
    @try {
        if (fuse) {
            int fd = open(fuse.UTF8String, O_CREAT | O_WRONLY, 0601);
            if (fd >= 0) {
                NSString *content = [NSString stringWithFormat:
                    @"%@island-standalone1\n", kMM5EDXNames[m]];
                write(fd, content.UTF8String, content.length);
                close(fd);
            }
        }
        Class cls = MM5EDXElementClass(m);
        if (!cls) { MM5EDXHide(m); return NO; }
        id element = [[cls alloc] init];
        objc_setAssociatedObject(element, @selector(mm5eModuleIndex),
            @(m), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(element,
            @selector(setLayoutMode:), 2);
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(element,
            @selector(setPreferredLayoutMode:), 2);
        ((void (*)(id, SEL, id))objc_msgSend)(element,
            @selector(setClientIdentifier:), @"com.apple.springboard");
        NSString *elementID = nil;
        if (m == MM5EDXFlashlight)
            elementID = @"com.local.flashlightisland.element";
        else if (m == MM5EDXLowPower)
            elementID = @"com.dynamicx.lowpower.element";
        else if (m == MM5EDXFPS)
            elementID = @"dynamicx-fps-fresh1";
        else
            elementID = [[NSUUID UUID] UUIDString];
        ((void (*)(id, SEL, id))objc_msgSend)(element,
            @selector(setElementIdentifier:), elementID);
        // 注册前先占槽:register 同步触发布局/回调读 element,
        // 失败走 Hide 时也能摘到并退役,不留已注册裸 element。
        mm5eDXElements[m] = element;
        id storage = ((id (*)(id, SEL, id))objc_msgSend)
            (controller, regSel, element);
        if (!storage ||
            !MM5EPlausibleObjectPtr((__bridge const void *)storage) ||
            ![storage isKindOfClass:[NSObject class]]) {
            MM5EDXHide(m);
            return NO;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(element,
            @selector(setClientStorage:), storage);
        mm5eDXExpireAt[m] = duration > 0
            ? [NSDate timeIntervalSinceReferenceDate] + duration : 0;
        return YES;
    } @catch (NSException *e) {
        MM5EDXHide(m);
        return NO;
    }
}

// ---- 八模块状态源 ----
static NSInteger mm5eDXLastOrientationState = -1;
static void MM5EDXTickOrientation(void) {
    if (!MM5EDXEnabled(MM5EDXOrientation)) {
        MM5EDXHide(MM5EDXOrientation);
        mm5eDXLastOrientationState = -1;
        return;
    }
    Class cls = objc_getClass("SBOrientationLockManager");
    id manager = MM5EMsg(cls, @selector(sharedInstance));
    if (!manager) return;
    BOOL userLocked = MM5EMsgBool(manager,
        @selector(isUserLocked));
    BOOL locked = MM5EMsgBool(manager, @selector(isLocked));
    NSInteger orientation = 0;
    SEL sel = @selector(userLockOrientation);
    if ([manager respondsToSelector:sel]) {
        char t = MM5EReturnType(manager, sel);
        if (t == 'q' || t == 'l' || t == 'i' || t == 'Q')
            orientation = ((NSInteger (*)(id, SEL))objc_msgSend)
                (manager, sel);
    }
    NSInteger state = (userLocked ? 100 : 0) + (locked ? 10 : 0) +
        orientation;
    if (state == mm5eDXLastOrientationState) return;
    BOOL first = mm5eDXLastOrientationState == -1;
    mm5eDXLastOrientationState = state;
    // 首次且未锁定不弹;已锁定时开开关/注销后应立即上岛。
    if (first && !userLocked && !locked) return;
    // userLockOrientation:1 portrait,3/4 landscape(UIInterfaceOrientation)。
    mm5eDXTrailingText[MM5EDXOrientation] =
        (orientation == 3 || orientation == 4)
            ? @"landscape" : @"portrait";
    // 图标随方向变:清已建 leading/minimal 视图重建。
    id element = mm5eDXElements[MM5EDXOrientation];
    if (element) {
        for (NSString *setter in @[@"setLeadingView:",
                                   @"setMinimalView:",
                                   @"setDetachedMinimalView:"])
            MM5EDXElemIvarSet(element,
                NSSelectorFromString(setter), nil);
    }
    MM5EDXShow(MM5EDXOrientation, 10);
}
static UIImage *MM5EDXAppIcon(NSString *bundleID) {
    if (!bundleID.length) return nil;
    SEL sel = NSSelectorFromString(
        @"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:sel]) {
        @try {
            return ((id (*)(id, SEL, id, NSInteger, CGFloat))
                objc_msgSend)([UIImage class], sel, bundleID, 2,
                              UIScreen.mainScreen.scale);
        } @catch (NSException *e) {}
    }
    return [UIImage systemImageNamed:@"app.fill"];
}
static void MM5EDXTickDownload(void) {
    if (!MM5EDXEnabled(MM5EDXDownload)) {
        MM5EDXHide(MM5EDXDownload);
        return;
    }
    // allApplications 全量枚举 LS 代理极重,0.25s tick 连打会崩
    // (CI #210 ips:legacyApplicationProxiesList 内 objc_storeWeak);
    // 节流到 2 秒一次,进度展示足够。
    static NSTimeInterval lastScan = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastScan < 2.0) return;
    lastScan = now;
    Class wsCls = objc_getClass("LSApplicationWorkspace");
    id workspace = MM5EMsg(wsCls, @selector(defaultWorkspace));
    NSArray *apps = MM5EMsg(workspace, @selector(allApplications));
    if (![apps isKindOfClass:[NSArray class]]) return;
    id installing = nil;
    double fraction = -1;
    for (id app in apps) {
        @try {
            BOOL placeholder = MM5EMsgBool(app,
                @selector(isPlaceholder));
            BOOL installed = MM5EMsgBool(app, @selector(isInstalled));
            if (!placeholder && installed) continue;
            if (!placeholder && !installed) continue;
            installing = app;
            for (NSString *key in @[@"installProgress", @"progress"]) {
                id progress = nil;
                @try { progress = [app valueForKey:key]; }
                @catch (NSException *e) {}
                if ([progress respondsToSelector:
                        @selector(fractionCompleted)]) {
                    char t = MM5EReturnType(progress,
                        @selector(fractionCompleted));
                    if (t == 'd')
                        fraction = ((double (*)(id, SEL))objc_msgSend)
                            (progress, @selector(fractionCompleted));
                    else if (t == 'f')
                        fraction = ((float (*)(id, SEL))objc_msgSend)
                            (progress, @selector(fractionCompleted));
                    break;
                }
                if ([progress isKindOfClass:[NSNumber class]]) {
                    fraction = [progress doubleValue];
                    break;
                }
            }
            break;
        } @catch (NSException *e) {}
    }
    if (!installing) {
        if (mm5eDXElements[MM5EDXDownload] &&
            mm5eDXProgress[MM5EDXDownload] < 1) {
            // 安装结束:进度满格短暂展示后隐藏(完成态)。
            mm5eDXProgress[MM5EDXDownload] = 1;
            mm5eDXTrailingText[MM5EDXDownload] = @"100%";
            MM5EDXRefreshViews(MM5EDXDownload);
            mm5eDXExpireAt[MM5EDXDownload] =
                [NSDate timeIntervalSinceReferenceDate] + 2;
        }
        return;
    }
    NSString *bundleID = MM5EMsg(installing,
        @selector(applicationIdentifier))
        ?: MM5EMsg(installing, @selector(bundleIdentifier));
    if ([bundleID isKindOfClass:[NSString class]])
        mm5eDXLeadingImage[MM5EDXDownload] = MM5EDXAppIcon(bundleID);
    if (fraction >= 0 && fraction <= 1) {
        mm5eDXProgress[MM5EDXDownload] = fraction;
        mm5eDXTrailingText[MM5EDXDownload] = [NSString
            stringWithFormat:@"%.0f%%", fraction * 100];
    } else {
        mm5eDXTrailingText[MM5EDXDownload] = @"…";
    }
    MM5EDXShow(MM5EDXDownload, 0);
    MM5EDXRefreshViews(MM5EDXDownload);
}
static NSInteger mm5eDXLastBluetoothCount = -1;
static void MM5EDXTickBluetooth(void) {
    if (!MM5EDXEnabled(MM5EDXBluetooth)) {
        MM5EDXHide(MM5EDXBluetooth);
        mm5eDXLastBluetoothCount = -1;
        return;
    }
    dlopen("/System/Library/PrivateFrameworks/"
           "BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
    Class cls = objc_getClass("BluetoothManager");
    id manager = MM5EMsg(cls, @selector(sharedInstance));
    NSArray *devices = MM5EMsg(manager, @selector(connectedDevices));
    NSInteger count = [devices isKindOfClass:[NSArray class]]
        ? (NSInteger)devices.count : 0;
    if (count == 0) {
        MM5EDXHide(MM5EDXBluetooth);
        mm5eDXLastBluetoothCount = 0;
        return;
    }
    NSString *trailing = nil;
    for (id device in devices) {
        @try {
            id level = nil;
            @try { level = [device valueForKey:@"level"]; }
            @catch (NSException *e) {}
            if ([level isKindOfClass:[NSNumber class]]) {
                double v = [level doubleValue];
                if (v > 0 && v <= 1) v *= 100;
                if (v > 0 && v <= 100)
                    trailing = [NSString stringWithFormat:@"%.0f%%", v];
            }
            if (trailing) break;
        } @catch (NSException *e) {}
    }
    mm5eDXTrailingText[MM5EDXBluetooth] = trailing ?: @"";
    if (count != mm5eDXLastBluetoothCount) {
        mm5eDXLastBluetoothCount = count;
        MM5EDXShow(MM5EDXBluetooth, 8);
        MM5EDXRefreshViews(MM5EDXBluetooth);
    }
}
static void MM5EDXTickFlashlight(void) {
    if (!MM5EDXEnabled(MM5EDXFlashlight)) {
        MM5EDXHide(MM5EDXFlashlight);
        return;
    }
    Class cls = objc_getClass("SBUIFlashlightController");
    id controller = MM5EMsg(cls, @selector(sharedInstance));
    if (!controller) return;
    // 状态源同仓 Flashlight18 已验证读法:controller
    // level(Q,0..4)或 _flashlight ivar flashlightLevel(f);
    // 不用 isEnabled/isOn 猜测(isEnabled 可表可用性常真,
    // 会让手电筒模块常占岛抢占其余五模块)。
    double level = -1;
    SEL levelSel = NSSelectorFromString(@"level");
    if (MM5ESignatureMatches(object_getClass(controller),
            levelSel, @[@"Q"])) {
        @try {
            NSUInteger discrete = ((NSUInteger (*)(id, SEL))
                objc_msgSend)(controller, levelSel);
            if (discrete > 4) discrete = 4;
            level = (double)discrete / 4.0;
        } @catch (NSException *e) {}
    }
    if (level <= 0) {
        Ivar ivar = class_getInstanceVariable(
            object_getClass(controller), "_flashlight");
        id native = nil;
        if (ivar) {
            @try {
                native = object_getIvar(controller, ivar);
            } @catch (NSException *e) {}
        }
        SEL flashSel = NSSelectorFromString(@"flashlightLevel");
        if (native && MM5ESignatureMatches(
                object_getClass(native), flashSel, @[@"f"])) {
            @try {
                level = ((float (*)(id, SEL))objc_msgSend)
                    (native, flashSel);
            } @catch (NSException *e) {}
        }
    }
    static double lastLevel = -1;
    if (level <= 0) {
        lastLevel = -1;
        MM5EDXHide(MM5EDXFlashlight);
        return;
    }
    // 只在亮度变化时上岛 8 秒,不常驻占岛挡横幅消失
    if (fabs(level - lastLevel) < 0.001 &&
        mm5eDXElements[MM5EDXFlashlight]) return;
    lastLevel = level;
    mm5eDXTrailingText[MM5EDXFlashlight] =
        [NSString stringWithFormat:@"%.0f%%",
            fmin(level, 1) * 100];
    MM5EDXShow(MM5EDXFlashlight, 8);
    MM5EDXRefreshViews(MM5EDXFlashlight);
}
static double MM5EDXBatteryTemperature(void) {
    // IOKit AppleSmartBattery Temperature(原版状态源),dlopen。
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/Frameworks/"
                        "IOKit.framework/IOKit", RTLD_LAZY);
    });
    if (!handle) return -1;
    typedef CFMutableDictionaryRef (*MatchingFn)(const char *);
    typedef uint32_t (*GetServiceFn)(uint32_t, CFDictionaryRef);
    typedef CFTypeRef (*CopyPropFn)(uint32_t, CFStringRef,
                                    CFAllocatorRef, uint32_t);
    typedef int (*ReleaseFn)(uint32_t);
    MatchingFn matching = (MatchingFn)dlsym(handle, "IOServiceMatching");
    GetServiceFn getService = (GetServiceFn)dlsym(handle,
        "IOServiceGetMatchingService");
    CopyPropFn copyProp = (CopyPropFn)dlsym(handle,
        "IORegistryEntryCreateCFProperty");
    ReleaseFn release = (ReleaseFn)dlsym(handle, "IOObjectRelease");
    if (!matching || !getService || !copyProp) return -1;
    CFMutableDictionaryRef dict = matching("AppleSmartBattery");
    if (!dict) return -1;
    uint32_t service = getService(0, dict);
    if (!service) return -1;
    CFTypeRef value = copyProp(service, CFSTR("Temperature"),
                               kCFAllocatorDefault, 0);
    if (release) release(service);
    if (!value) return -1;
    double temp = -1;
    if (CFGetTypeID(value) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &temp);
    CFRelease(value);
    if (temp > 200) temp /= 100.0; // centi-°C
    return temp;
}
static void MM5EDXTickTemperature(void) {
    if (!MM5EDXEnabled(MM5EDXTemperature)) {
        MM5EDXHide(MM5EDXTemperature);
        return;
    }
    double temp = MM5EDXBatteryTemperature();
    if (temp < 0) return;
    mm5eDXProgress[MM5EDXTemperature] = temp;
    mm5eDXTrailingText[MM5EDXTemperature] =
        [NSString stringWithFormat:@"%.0f°", temp];
    // TemperaturePersistentEnabled 无设置键:温度开关开即常显,
    // 不再只 >=38 才上岛(原判定致常温永不显示)。
    MM5EDXShow(MM5EDXTemperature, 0);
    MM5EDXRefreshViews(MM5EDXTemperature);
}
static void MM5EDXTickLowPower(void) {
    if (!MM5EDXEnabled(MM5EDXLowPower)) {
        MM5EDXHide(MM5EDXLowPower);
        return;
    }
    static NSInteger lastLP = -1;
    NSInteger lp = [NSProcessInfo processInfo]
        .isLowPowerModeEnabled ? 1 : 0;
    if (lp == lastLP) return; // 无变化不 churn
    lastLP = lp;
    if (lp) MM5EDXShow(MM5EDXLowPower, 8); // 变化时上岛 8 秒
    else MM5EDXHide(MM5EDXLowPower);
}
static uint64_t mm5eDXLastFrameCount;
static NSTimeInterval mm5eDXLastFrameTime;
static void MM5EDXTickFPS(void) {
    if (!MM5EDXEnabled(MM5EDXFPS)) {
        MM5EDXHide(MM5EDXFPS);
        mm5eDXLastFrameCount = 0;
        return;
    }
    dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
           RTLD_LAZY);
    typedef uint64_t (*FrameCountFn)(void);
    static FrameCountFn frameCountFn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        frameCountFn = (FrameCountFn)dlsym(RTLD_DEFAULT,
            "CARenderServerGetDirtyFrameCount");
    });
    if (!frameCountFn) return;
    uint64_t count = frameCountFn();
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (mm5eDXLastFrameCount && now > mm5eDXLastFrameTime) {
        double fps = (double)(count - mm5eDXLastFrameCount) /
                     (now - mm5eDXLastFrameTime);
        if (isfinite(fps) && fps >= 0 && fps <= 240)
            mm5eDXTrailingText[MM5EDXFPS] =
                [NSString stringWithFormat:@"%ld", (long)lround(fps)];
    }
    mm5eDXLastFrameCount = count;
    mm5eDXLastFrameTime = now;
    MM5EDXShow(MM5EDXFPS, 0);
    MM5EDXRefreshViews(MM5EDXFPS);
}

// ---- tick / controller 捕获 / install ----
static NSTimer *mm5eDXTimer;
static void MM5EDXTick(void) {
    // 重入守卫:Show/Hide 同步触发的回调不得嵌套跑完整 tick。
    static BOOL ticking;
    if (ticking) return;
    ticking = YES;
    @try {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        for (NSInteger i = 0; i < MM5EDXCount; i++) {
            if (!MM5EDXEnabled((MM5EDXModule)i) && mm5eDXElements[i])
                MM5EDXHide((MM5EDXModule)i);
            else if (mm5eDXElements[i] && mm5eDXExpireAt[i] > 0 &&
                     now >= mm5eDXExpireAt[i])
                MM5EDXHide((MM5EDXModule)i);
        }
        // 单模块异常不拖垮其余模块/定时器。
        @try { MM5EDXTickOrientation(); } @catch (NSException *e) {}
        @try { MM5EDXTickDownload(); } @catch (NSException *e) {}
        @try { MM5EDXTickBluetooth(); } @catch (NSException *e) {}
        @try { MM5EDXTickFlashlight(); } @catch (NSException *e) {}
        @try { MM5EDXTickLowPower(); } @catch (NSException *e) {}
    } @catch (NSException *e) {}
    ticking = NO;
}
static IMP mm5eOrigApertureWillAppear, mm5eOrigApertureLoad;
static void MM5EDXApertureAppear(id self, SEL _cmd, BOOL animated) {
    if (mm5eOrigApertureAppear)
        ((void (*)(id, SEL, BOOL))mm5eOrigApertureAppear)
            (self, _cmd, animated);
    mm5eDXController = self;
}
static void MM5EDXApertureWillAppear(id self, SEL _cmd,
                                     BOOL animated) {
    if (mm5eOrigApertureWillAppear)
        ((void (*)(id, SEL, BOOL))mm5eOrigApertureWillAppear)
            (self, _cmd, animated);
    mm5eDXController = self;
}
static void MM5EDXApertureLoad(id self, SEL _cmd) {
    if (mm5eOrigApertureLoad)
        ((void (*)(id, SEL))mm5eOrigApertureLoad)(self, _cmd);
    mm5eDXController = self;
}
static void MM5EDXApertureLayout(id self, SEL _cmd) {
    if (mm5eOrigApertureLayout)
        ((void (*)(id, SEL))mm5eOrigApertureLayout)(self, _cmd);
    mm5eDXController = self;
}
// registerElement: 捕获:强引用 controller,orig 返回原样透传;
// 不 swizzle 外国 element 仲裁,只借注册时机拿到 controller。
static id MM5EDXRegisterElement(id self, SEL _cmd, id element) {
    mm5eDXController = self;
    if (!mm5eOrigRegisterElement) return nil;
    return ((id (*)(id, SEL, id))mm5eOrigRegisterElement)
        (self, _cmd, element);
}
static void MM5EDXReevaluatePromoted(id, SEL);
static void MM5EDXHostWillLayout(id, SEL);
static void MM5EDXInstallCaptureHooks(void) {
    Class cls = objc_getClass("SBSystemApertureViewController");
    if (!cls) return;
    MM5EHook(cls, @selector(viewDidLoad),
             (IMP)MM5EDXApertureLoad, &mm5eOrigApertureLoad,
             @[@"v"]);
    MM5EHook(cls, @selector(viewWillAppear:),
             (IMP)MM5EDXApertureWillAppear,
             &mm5eOrigApertureWillAppear, @[@"v", @"B"]);
    MM5EHook(cls, @selector(viewDidAppear:),
             (IMP)MM5EDXApertureAppear, &mm5eOrigApertureAppear,
             @[@"v", @"B"]);
    MM5EHook(cls, @selector(viewDidLayoutSubviews),
             (IMP)MM5EDXApertureLayout, &mm5eOrigApertureLayout,
             @[@"v"]);
    MM5EHook(cls, @selector(registerElement:),
             (IMP)MM5EDXRegisterElement, &mm5eOrigRegisterElement,
             @[@"@", @"@"]);
    MM5EHook(objc_getClass("SAUISystemApertureManager"),
             NSSelectorFromString(@"_reevaluatePromotedElements"),
             (IMP)MM5EDXReevaluatePromoted,
             &mm5eOrigReevaluatePromoted, @[@"v"]);
    MM5EHook(objc_getClass("SAUISystemApertureManager"),
             NSSelectorFromString(@"hostWillPerformLayout"),
             (IMP)MM5EDXHostWillLayout,
             &mm5eOrigHostWillLayout, @[@"v"]);
}
static void MM5EDXReevaluatePromoted(id self, SEL _cmd) {
    if (!mm5eOrigReevaluatePromoted) return;
    @try {
        ((void (*)(id, SEL))mm5eOrigReevaluatePromoted)(self, _cmd);
    } @catch (NSException *e) {
        // promoted 候选含已失效 element 时系统 insertObject:nil
        // 崩注销循环(CI #208 实锤);吞异常保注销,下轮布局重算。
    }
}
static void MM5EDXHostWillLayout(id self, SEL _cmd) {
    if (!mm5eOrigHostWillLayout) return;
    @try {
        ((void (*)(id, SEL))mm5eOrigHostWillLayout)(self, _cmd);
    } @catch (NSException *e) {}
}
static BOOL mm5eDXFuseCleared;
static void MM5EInstallDynamicX(void) {
    if (!MM5EInSpringBoard()) return;
    // 捕获 hook 无条件装:开关全关时也要先捕获 controller,
    // 否则之后开开关时 viewDidAppear 已过、永不上岛。
    MM5EDXInstallCaptureHooks();
    BOOL anyEnabled = NO;
    for (NSInteger i = 0; i < MM5EDXCount; i++)
        if (MM5EDXEnabled((MM5EDXModule)i)) anyEnabled = YES;
    if (!anyEnabled) {
        for (NSInteger i = 0; i < MM5EDXCount; i++)
            MM5EDXHide((MM5EDXModule)i);
        [mm5eDXTimer invalidate];
        mm5eDXTimer = nil;
        return;
    }
    if (!mm5eDXFuseCleared) {
        mm5eDXFuseCleared = YES;
        for (NSInteger i = 0; i < MM5EDXCount; i++) {
            NSString *fuse = MM5EDXFusePath((MM5EDXModule)i);
            if (fuse) unlink(fuse.UTF8String);
        }
    }
    if (!mm5eDXTimer) {
        mm5eDXTimer = [NSTimer
            scheduledTimerWithTimeInterval:1.0
                                   repeats:YES
                                     block:^(NSTimer *timer) {
                                         MM5EDXTick();
                                     }];
        // 首次 install 可能在 ctor 同步路径:tick 会读私有
        // manager/建视图,SB 未启动完同步跑有断言风险
        // (CI #195/#204 同类),首 tick 异步到主队列。
        dispatch_async(dispatch_get_main_queue(), ^{
            MM5EDXTick();
        });
        return;
    }
    MM5EDXTick();
}

#pragma mark - 总入口
void MMInstallBatch5E(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MMInstallBatch5E();
        });
        return;
    }
    @try { MM5EInstallHideSerial(); } @catch (NSException *e) {}
    @try { MM5EInstallLiquidSiri(); } @catch (NSException *e) {}
    @try { MM5EInstallDynamicX(); } @catch (NSException *e) {}
}
