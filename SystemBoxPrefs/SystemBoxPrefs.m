// SystemBoxPrefs.m — reverse-engineered draft of SystemX (SystemBox) preference bundle.
// Source binary: SystemBoxPrefs.bundle/SystemBoxPrefs, arm64e slice, version 1.5-8end.
// Addresses in comments are arm64e virtual addresses (image base 0) of the original IMPs.
// This is a reconstruction, not the original source. Uncertain spots were marked
// placeholders + address; batch4 resolves most constants from the disassembly (see
// batch4.md). Avatar bytes remain unextracted.
//
// Build notes (Theos): link UIKit, Foundation, CoreGraphics, MobileCoreServices,
// private Preferences framework, and libroothide (jbroot). Compile as ObjC with ARC
// (original uses objc_storeStrong / .cxx_destruct). jbroot is a C++ symbol in
// libroothide (__Z6jbrootP8NSString), hence the asm label below; alternatively
// rename this file to .mm and declare it as a C++ function.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <spawn.h>
#include <unistd.h>
#include <dlfcn.h>
#include <math.h>
#include <sys/wait.h>

// ---- Minimal Preferences.framework declarations (Theos private headers provide these) ----
@class PSSpecifier;
@interface PSListController : UIViewController <UITableViewDataSource, UITableViewDelegate> {
    NSMutableArray *_specifiers; // _OBJC_IVAR_$_PSListController._specifiers in the original
}
@property (nonatomic, retain) NSMutableArray *specifiers;
@property (nonatomic, retain) PSSpecifier *specifier;
- (id)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (PSSpecifier *)specifierAtIndexPath:(NSIndexPath *)indexPath;
- (id)cachedCellForSpecifier:(PSSpecifier *)specifier;
- (UITableView *)table;
- (void)reloadSpecifiers;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath;
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath;
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath;
@end
@interface PSSpecifier : NSObject
@property (nonatomic, retain) NSString *name;
@property (nonatomic, assign) id target;
+ (id)preferenceSpecifierNamed:(NSString *)name target:(id)target set:(SEL)set get:(SEL)get
                        detail:(Class)detail cell:(NSInteger)cell edit:(Class)edit;
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)property forKey:(NSString *)key;
- (id)performGetter;
- (void)performSetterWithValue:(id)value;
@end
@interface PSTableCell : UITableViewCell
@property (nonatomic, retain) PSSpecifier *specifier;
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier;
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier;
@end
@interface PSControlTableCell : PSTableCell
- (UIControl *)control;
- (void)setValue:(id)value;
@end
extern NSString *const PSCellClassKey;

// libroothide jbroot 经 dlsym 守卫解析，未预加载时扫描 RootHide jbroot 目录兜底
static NSString *jbroot(NSString *path) {
    // 设置页 bundle 就在当前 jbroot 内,dladdr 推导最可靠;与 Tweak 侧同一套,
    // 避免 libroothide 未加载时扫描到残留 jbroot、写进另一份偏好文件,
    // 表现为开关开了 SpringBoard 却读不到(双阴影只能开一个)
    {
        Dl_info info;
        if (dladdr((void *)jbroot, &info) && info.dli_fname) {
            NSString *imagePath = [NSString stringWithUTF8String:info.dli_fname];
            NSRange marker = [imagePath rangeOfString:@"/.jbroot-"];
            if (marker.location != NSNotFound) {
                NSRange slash = [imagePath rangeOfString:@"/" options:0
                    range:NSMakeRange(marker.location + 1,
                                      imagePath.length - marker.location - 1)];
                if (slash.location != NSNotFound)
                    return [[imagePath substringToIndex:slash.location]
                            stringByAppendingString:path];
            }
        }
    }
    typedef NSString *(*SBJBRootFn)(NSString *);
    static SBJBRootFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (SBJBRootFn)dlsym(RTLD_DEFAULT, "__Z6jbrootP8NSString");
    });
    if (fn) { NSString *r = fn(path); if (r.length) return r; }
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    NSArray *entries = [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:bundleDir error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    NSString *firstCandidate = nil;
    for (NSString *entry in entries) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *candidate = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:path];
        if (!firstCandidate) firstCandidate = candidate;
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate])
            return candidate; // 与 Tweak 侧一致:优先已存在文件,避免写进残留 jbroot
    }
    return firstCandidate ?: path;
}

static NSString *const kSBPrefsPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
static NSString *const kSBPrefsChanged = @"com.wkk.systembox.prefschanged";

// ---------- Shared helpers (static functions in the original) ----------

// sub_86d4 / inlined everywhere: mutable copy of the prefs plist, or empty dict.
static NSMutableDictionary *SBLoadMutablePrefs(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:jbroot(kSBPrefsPath)];
    return dict ? [dict mutableCopy] : [NSMutableDictionary dictionary];
}
static NSDictionary *SBLoadPrefs(void) {
    return [NSDictionary dictionaryWithContentsOfFile:jbroot(kSBPrefsPath)] ?: @{};
}
// sub_da88 and inlined elsewhere: write atomically + Darwin notification.
static BOOL SBWritePrefsAndNotify(NSDictionary *prefs) {
    NSString *path = jbroot(kSBPrefsPath);
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    if (![prefs writeToFile:path atomically:YES]) return NO;
    // 同步写 CFPreferences 域:相册等沙盒进程读不到 jbroot 偏好文件,
    // 只能经 cfprefsd 读域;只写文件会让 cfprefsd 缓存停在旧值,
    // 表现为相册功能全失效(SpringBoard 直读文件不受影响)
    {
        CFStringRef domain = CFSTR("com.wkk.systembox");
        CFPreferencesSetMultiple((__bridge CFDictionaryRef)prefs, NULL,
                                 domain, kCFPreferencesCurrentUser,
                                 kCFPreferencesAnyHost);
        CFPreferencesAppSynchronize(domain);
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)kSBPrefsChanged, NULL, NULL, YES);
    return YES;
}
// sub_8ed8: resolve executable: jbroot(plain) via dlsym("jbroot") if executable,
// else /var/jb/... path, else plain path; NULL if none is executable (access X_OK).
static const char *SBResolveExecutable(const char *jbPath, const char *plainPath) {
    // 与偏好路径同一套 jbroot 解析(C++ 符号+目录扫描),RootHide 随机 jbroot 下也能找到
    if (plainPath) {
        NSString *resolved = jbroot([NSString stringWithUTF8String:plainPath]);
        const char *c = [resolved fileSystemRepresentation];
        if (c && access(c, X_OK) == 0) return c;
    }
    typedef const char *(*JBRootFunc)(const char *);
    JBRootFunc jbrootFunc = (JBRootFunc)dlsym(RTLD_DEFAULT, "jbroot");
    if (jbrootFunc && plainPath) {
        const char *resolved = jbrootFunc(plainPath);
        if (resolved && access(resolved, X_OK) == 0) return resolved;
    }
    if (jbPath && access(jbPath, X_OK) == 0) return jbPath;
    if (plainPath && access(plainPath, X_OK) == 0) return plainPath;
    return NULL;
}

#pragma mark - SystemBoxRootListController (0x1e030, superclass PSListController)

@interface SystemBoxRootListController : PSListController
- (NSString *)sb_specifierPlistName;
@end

@implementation SystemBoxRootListController

// 0x4000 — subclasses override with their plist name.
- (NSString *)sb_specifierPlistName { return @"Root"; }

// 0x400c — lazy-load specifiers from <sb_specifierPlistName>.plist, target=self.
// NOTE: read/write of prefs is NOT via PS defaults domain; see read/setPreferenceValue below.
- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:[self sb_specifierPlistName] target:self];
    }
    return _specifiers;
}

// 0x40a0 — every page gets a 注销 (respring) right bar button + grouped background;
// only the Root page clears its title (no big header).
- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"注销" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(respring)];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"]) {
        self.navigationItem.titleView = nil;
        self.navigationItem.title = @"";
    }
}

// 0x420c — anti-tamper / provenance check, Root page only, on every appearance.
// Reads the first readable dpkg status file, finds the com.wkk.systembox stanza,
// and enables interaction only if Status/Author/Maintainer match exactly.
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (![[self sb_specifierPlistName] isEqualToString:@"Root"]) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *jbStatus = jbroot(@"/var/lib/dpkg/status");
    if (jbStatus.length) [paths addObject:jbStatus];
    for (NSString *path in @[@"/var/jb/var/lib/dpkg/status", @"/var/lib/dpkg/status", @"/Library/dpkg/status"]) {
        if (![paths containsObject:path]) [paths addObject:path];
    }
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *p = [[@"/var/containers/Bundle/Application" stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:@"var/lib/dpkg/status"];
        if (![paths containsObject:p]) [paths addObject:p]; // 与 Tweak 一致枚举全部候选,残留 jbroot 不锁死设置页
    }
    BOOL valid = NO;
    for (NSString *statusPath in paths) {
      if (valid) break;
      NSData *data = [NSData dataWithContentsOfFile:statusPath];
      if (!data.length) continue;
      NSString *statusText = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
      if (statusText.length) { // 任一候选 status 里有匹配 stanza 即有效,不被残留旧文件锁死
        NSString *normalized = [statusText stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
        for (NSString *paragraph in [normalized componentsSeparatedByString:@"\n\n"]) {
            NSMutableDictionary *fields = [NSMutableDictionary dictionary];
            NSString *lastKey = nil;
            for (NSString *line in [paragraph componentsSeparatedByString:@"\n"]) {
                if (!line.length) continue;
                if ([line hasPrefix:@" "] || [line hasPrefix:@"\t"]) { // continuation line
                    if (lastKey) {
                        NSString *old = fields[lastKey] ?: @"";
                        fields[lastKey] = [NSString stringWithFormat:@"%@\n%@",
                                           old, [line stringByTrimmingCharactersInSet:
                                                 [NSCharacterSet whitespaceCharacterSet]]];
                    }
                    continue;
                }
                NSRange colon = [line rangeOfString:@":"];
                if (colon.location == NSNotFound) continue;
                NSString *key = [line substringToIndex:colon.location];
                NSString *value = [[line substringFromIndex:colon.location + 1]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                fields[key] = value;
                lastKey = key;
            }
            if ([fields[@"Package"] isEqualToString:@"com.wkk.systembox"] &&
                [fields[@"Status"] isEqualToString:@"install ok installed"] &&
                [fields[@"Author"] isEqualToString:@"wkk"] &&
                [fields[@"Maintainer"] isEqualToString:@"wkk"]) {
                valid = YES;
                break;
            }
        }
      }
    }
    self.table.userInteractionEnabled = valid;
    self.navigationItem.rightBarButtonItem.enabled = valid;
}

// 0x5128 — super cell, then: systemImage -> SF Symbol (18pt, template, tint rgb .45/.5/.74),
// subtitle -> detailTextLabel (0 lines, secondary).
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    NSString *systemImage = [specifier propertyForKey:@"systemImage"];
    if (systemImage.length) {
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold]; // 0x5240 原值 6=Semibold（高置信）
        UIImage *image = [[UIImage systemImageNamed:systemImage withConfiguration:config]
                          imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        cell.imageView.image = image;
        cell.imageView.tintColor = [UIColor colorWithRed:0.45 green:0.5 blue:0.74 alpha:1];
    } else {
        cell.imageView.image = nil; // 复用 cell 不能残留上一个图标
    }
    NSString *subtitle = [specifier propertyForKey:@"subtitle"];
    if (subtitle.length && cell.detailTextLabel) {
        cell.detailTextLabel.text = subtitle;
        cell.detailTextLabel.numberOfLines = 0;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    cell.textLabel.textColor = [UIColor labelColor];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    return cell;
}

// 0x6f58 / 0x70e4 — linear search of specifiers by "key" / "action" property.
- (PSSpecifier *)sb_specifierForPreferenceKey:(NSString *)key {
    if (!key.length) return nil;
    for (PSSpecifier *specifier in self.specifiers) {
        if ([[specifier propertyForKey:@"key"] isEqualToString:key]) return specifier;
    }
    return nil;
}
- (PSSpecifier *)sb_specifierForAction:(NSString *)action {
    if (!action.length) return nil;
    for (PSSpecifier *specifier in self.specifiers) {
        if ([[specifier propertyForKey:@"action"] isEqualToString:action]) return specifier;
    }
    return nil;
}

// 0x7270 — reflect a mutex change in the visible switch cell without reloading.
- (void)sb_updateVisibleSwitchForKey:(NSString *)key value:(BOOL)value {
    PSSpecifier *specifier = [self sb_specifierForPreferenceKey:key];
    if (!specifier) return;
    UITableViewCell *cell = [self cachedCellForSpecifier:specifier];
    if ([cell isKindOfClass:[PSControlTableCell class]]) {
        [(PSControlTableCell *)cell setValue:@(value)];
        UIControl *control = [(PSControlTableCell *)cell control];
        if ([control isKindOfClass:[UISwitch class]]) {
            [(UISwitch *)control setOn:value animated:YES];
        }
    }
}

// 0x74b0 — prefs are read straight from the plist file (jbroot path), not NSUserDefaults.
// Missing key -> specifier "default" property.
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return [specifier propertyForKey:@"default"];
    id value = SBLoadPrefs()[key];
    if (value && ![value isKindOfClass:[NSNumber class]] && ![value isKindOfClass:[NSString class]])
        value = nil; // 损坏偏好的数组/字典值会让开关 cell 崩
    value = value ?: [specifier propertyForKey:@"default"];
    // Dock 阴影开关统一回 NSNumber bool,字符串 "0"/"1" 混排会让开关 cell 状态错位
    if ([key isEqualToString:@"dockReflectionUltraClearEnabled"])
        return @([value boolValue]);
    // 旧版超清间距 -13 = 新版默认 0(基准已对齐原版),显示归一为 0.00
    if ([key isEqualToString:@"dockReflectionUltraClearSpacingOffset"] &&
        [value doubleValue] == -13)
        return @"0.00";
    return value;
}

// 0x75c4 — write path for all plist specifiers. Sanitizes some numeric keys, writes the whole plist atomically, posts Darwin notification,
// then syncs visible switches for every changed key (block at 0x7eb4).
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return;
    id newValue = value;
    if ([key isEqualToString:@"fakeBatteryPercent"]) {
        NSInteger v = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
        newValue = @(MIN(MAX(v, 0), 100));
    } else if ([key isEqualToString:@"lockScreenBottomCornerRadius"] ||
               [key isEqualToString:@"folderPreviewIconScale"] ||
               [key isEqualToString:@"dockReflectionUltraClearSpacingOffset"]) {
        double fallback = [key isEqualToString:@"lockScreenBottomCornerRadius"] ? 60
                        : [key isEqualToString:@"folderPreviewIconScale"] ? 0.85 : 0;
        NSString *text = [value isKindOfClass:[NSString class]]
            ? [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : nil;
        double v = fallback;
        if (text.length) {
            NSScanner *scanner = [NSScanner scannerWithString:text];
            double parsed; if ([scanner scanDouble:&parsed] && [scanner isAtEnd] && isfinite(parsed)) v = parsed;
        } else if ([value isKindOfClass:[NSNumber class]]) v = [value doubleValue];
        if ([key isEqualToString:@"lockScreenBottomCornerRadius"]) v = fmin(fmax(v, 0), 200);
        if ([key isEqualToString:@"folderPreviewIconScale"]) v = fmin(fmax(v, 0.6), 1);
        if ([key hasPrefix:@"dockReflection"]) v = fmin(fmax(v, -100), 100);
        v = round(v * 100) / 100;
        newValue = [NSString stringWithFormat:@"%.2f", v];
    }
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    NSMutableDictionary *changed = [NSMutableDictionary dictionary]; // key -> value, for UI sync
    if (newValue) prefs[key] = newValue; else [prefs removeObjectForKey:key];

    if (!SBWritePrefsAndNotify(prefs)) { [self reloadSpecifiers]; return; } // 写失败回滚 UI,不假装已保存
    if ([key isEqualToString:@"dockReflectionUltraClearEnabled"]) {
        [self sb_updateVisibleSwitchForKey:@"dockReflectionUltraClearEnabled"
                                     value:[prefs[@"dockReflectionUltraClearEnabled"] boolValue]];
    }
    [changed enumerateKeysAndObjectsUsingBlock:^(NSString *changedKey, NSNumber *changedValue, BOOL *stop) {
        [self sb_updateVisibleSwitchForKey:changedKey value:changedValue.boolValue];
    }];
}

// 0x8d08 — confirm alert; 确定 (destructive) runs sbreload, falling back to killall -9 SpringBoard
// (block at 0x8dfc; posix_spawn, no shell).
- (void)respring {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"注销"
        message:@"确定要注销 SpringBoard 吗？" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        const char *sbreload = SBResolveExecutable("/var/jb/usr/bin/sbreload", "/usr/bin/sbreload");
        if (sbreload) {
            char *const argv[] = {(char *)"sbreload", NULL};
            pid_t pid = 0;
            if (posix_spawn(&pid, sbreload, NULL, NULL, argv, NULL) == 0) {
                int status = 0;
                if (waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0) return;
            }
        }
        const char *killall = SBResolveExecutable("/var/jb/usr/bin/killall", "/usr/bin/killall");
        BOOL spawned = NO;
        if (killall) {
            char *const argv[] = {(char *)"killall", (char *)"-9", (char *)"SpringBoard", NULL};
            pid_t pid = 0;
            spawned = posix_spawn(&pid, killall, NULL, NULL, argv, NULL) == 0;
        }
        if (!spawned) {
            UIAlertController *fail = [UIAlertController alertControllerWithTitle:@"注销失败"
                message:@"找不到 sbreload/killall，请手动注销。" preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:fail animated:YES completion:nil];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

#pragma mark - Sub-page controllers (all inherit Root behavior incl. 注销 button)

@interface SystemBoxGeneralListController : SystemBoxRootListController @end
@implementation SystemBoxGeneralListController
- (NSString *)sb_specifierPlistName { return @"General"; } // 0x8f90
@end

@interface SystemBoxDesktopListController : SystemBoxRootListController @end
@implementation SystemBoxDesktopListController
- (NSString *)sb_specifierPlistName { return @"Desktop"; } // 0x920c
@end

@interface SystemBoxFolderListController : SystemBoxRootListController @end
@implementation SystemBoxFolderListController
- (NSString *)sb_specifierPlistName { return @"Folder"; } // 0x9224
@end

@interface SystemBoxPhotosListController : SystemBoxRootListController @end
@implementation SystemBoxPhotosListController
- (NSString *)sb_specifierPlistName { return @"Photos"; } // 0x9230
@end

@interface SystemBoxDisableListController : SystemBoxRootListController @end
@implementation SystemBoxDisableListController
- (NSString *)sb_specifierPlistName { return @"Disable"; } // 0x923c
// 0x9248 — Disable page = Disable.plist items + Hide.plist items appended (one long page).
- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specifiers = [[self loadSpecifiersFromPlistName:@"Disable" target:self] mutableCopy];
        NSArray *hide = [self loadSpecifiersFromPlistName:@"Hide" target:self];
        if (hide.count) [specifiers addObjectsFromArray:hide];
        _specifiers = specifiers;
    }
    return _specifiers;
}
// 0x9310
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"禁用隐藏";
    self.navigationItem.title = @"禁用隐藏";
}
@end

// Not linked from Root.plist (Hide items are merged into Disable page); class still exists.
@interface SystemBoxFeaturesListController : SystemBoxRootListController @end
@implementation SystemBoxFeaturesListController
- (NSString *)sb_specifierPlistName { return @"Features"; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"扩展功能";
    self.navigationItem.title = @"扩展功能";
}
@end

@interface SystemBoxHideListController : SystemBoxRootListController @end
@implementation SystemBoxHideListController
- (NSString *)sb_specifierPlistName { return @"Hide"; } // 0x938c
@end
