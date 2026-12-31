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
    typedef NSString *(*SBJBRootFn)(NSString *);
    static SBJBRootFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (SBJBRootFn)dlsym(RTLD_DEFAULT, "__Z6jbrootP8NSString");
    });
    if (fn) return fn(path);
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:bundleDir error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        NSString *candidate = [[bundleDir stringByAppendingPathComponent:entry]
            stringByAppendingString:path];
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate] ||
            [path hasSuffix:@".plist"])
            return candidate;
    }
    return path;
}

@protocol SBClockColorTarget <NSObject>
- (void)chooseGradientColor:(UIButton *)sender;
- (void)chooseCustomClockColor;
@end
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
// sub_da88 (Clock) and inlined elsewhere: write atomically + Darwin notification.
static void SBWritePrefsAndNotify(NSDictionary *prefs) {
    NSString *path = jbroot(kSBPrefsPath);
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    [prefs writeToFile:path atomically:YES];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)kSBPrefsChanged, NULL, NULL, YES);
}
static double SBDoublePref(NSDictionary *prefs, NSString *key, double fallback) {
    id v = prefs[key];
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : fallback;
}
// sub_cff0: parse "p3:r,g,b,a" / "srgb:r,g,b,a" / "#RRGGBB" / "#RRGGBBAA"; nil/invalid -> fallback.
// Components are clamped to 0..1 (NaN handling in original at 0xd270-0xd2bc; simplified here).
static UIColor *SBColorFromString(NSString *string, UIColor *fallback) {
    if (![string isKindOfClass:[NSString class]]) return fallback;
    NSString *s = [string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL isP3 = [s hasPrefix:@"p3:"];
    if (isP3 || [s hasPrefix:@"srgb:"]) {
        NSArray<NSString *> *parts = [[s substringFromIndex:(isP3 ? 3 : 5)] componentsSeparatedByString:@","];
        if (parts.count != 4) return fallback;
        double c[4];
        for (int i = 0; i < 4; i++) {
            NSScanner *scanner = [NSScanner scannerWithString:parts[i]];
            if (![scanner scanDouble:&c[i]] || !scanner.isAtEnd) return fallback;
            c[i] = fmin(fmax(c[i], 0), 1);
        }
        return isP3 ? [UIColor colorWithDisplayP3Red:c[0] green:c[1] blue:c[2] alpha:c[3]]
                    : [UIColor colorWithRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
    }
    NSString *hex = [s stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length != 6 && hex.length != 8) return fallback;
    unsigned int value = 0;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexInt:&value] || !scanner.isAtEnd) return fallback;
    unsigned int a = (hex.length == 8) ? (value & 0xFF) : 0xFF;
    unsigned int rgb = (hex.length == 8) ? (value >> 8) : value;
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:a / 255.0];
}
// sub_c908: 44x44 button containing a 28x28 rounded (r=14) swatch view tagged 100,
// white 1.5pt border. Used by gradient cell (5x) and solid-color cell (1x).
static UIButton *SBMakeColorButton(NSInteger tag, NSString *accessibilityLabel) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tag = tag;
    button.accessibilityLabel = accessibilityLabel;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *swatch = [[UIView alloc] init];
    swatch.tag = 100;
    swatch.userInteractionEnabled = NO;
    swatch.translatesAutoresizingMaskIntoConstraints = NO;
    swatch.layer.cornerRadius = 14;
    swatch.layer.borderWidth = 1.5;
    swatch.layer.borderColor = [UIColor whiteColor].CGColor;
    [button addSubview:swatch];
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:44],
        [button.heightAnchor constraintEqualToConstant:44],
        [swatch.widthAnchor constraintEqualToConstant:28],
        [swatch.heightAnchor constraintEqualToConstant:28],
        [swatch.centerXAnchor constraintEqualToAnchor:button.centerXAnchor],
        [swatch.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
    ]];
    return button;
}
// sub_8ed8: resolve executable: jbroot(plain) via dlsym("jbroot") if executable,
// else /var/jb/... path, else plain path; NULL if none is executable (access X_OK).
static const char *SBResolveExecutable(const char *jbPath, const char *plainPath) {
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
    NSString *statusText = nil;
    for (NSString *path in paths) {
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data.length) continue;
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (text.length) { statusText = text; break; }
    }
    BOOL valid = NO;
    if (statusText.length) {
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
            if ([fields[@"Package"] isEqualToString:@"com.wkk.systembox"]) {
                valid = [fields[@"Status"] isEqualToString:@"install ok installed"] &&
                        [fields[@"Author"] isEqualToString:@"wkk"] &&
                        [fields[@"Maintainer"] isEqualToString:@"wkk"];
                break;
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
    id value = SBLoadPrefs()[key];
    return value ?: [specifier propertyForKey:@"default"];
}

// 0x75c4 — write path for all plist specifiers. Sanitizes some numeric keys, applies
// mutual-exclusion rules, writes the whole plist atomically, posts Darwin notification,
// then syncs visible switches for every changed key (block at 0x7eb4).
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return;
    id newValue = value;
    if ([key isEqualToString:@"fakeBatteryPercent"]) {
        NSInteger v = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
        newValue = @(MIN(MAX(v, 0), 100));
    } else if ([key isEqualToString:@"lockScreenBottomCornerRadius"] ||
               [key isEqualToString:@"folderPreviewIconScale"]) {
        double fallback = [key isEqualToString:@"lockScreenBottomCornerRadius"] ? 60 : 0.85;
        double v = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
        if ([key isEqualToString:@"lockScreenBottomCornerRadius"]) v = fmax(v, 0);
        if ([key isEqualToString:@"folderPreviewIconScale"]) v = fmin(fmax(v, 0.6), 1);
        v = round(v * 100) / 100;
        newValue = [NSString stringWithFormat:@"%.2f", v];
    }
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    NSMutableDictionary *changed = [NSMutableDictionary dictionary]; // key -> value, for UI sync
    if (newValue) prefs[key] = newValue; else [prefs removeObjectForKey:key];

    BOOL boolValue = [newValue respondsToSelector:@selector(boolValue)] && [newValue boolValue];
    SBWritePrefsAndNotify(prefs);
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
            if (posix_spawn(&pid, sbreload, NULL, NULL, argv, NULL) == 0) return;
        }
        const char *killall = SBResolveExecutable("/var/jb/usr/bin/killall", "/usr/bin/killall");
        if (killall) {
            char *const argv[] = {(char *)"killall", (char *)"-9", (char *)"SpringBoard", NULL};
            pid_t pid = 0;
            posix_spawn(&pid, killall, NULL, NULL, argv, NULL);
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

#pragma mark - Sub-page controllers (all inherit Root behavior incl. 注销 button)

@interface SystemBoxGeneralListController : SystemBoxRootListController @end
@implementation SystemBoxGeneralListController
- (NSString *)sb_specifierPlistName { return @"General"; } // 0x8f90
// 0x8f9c — like super, but on iOS < 17 the 5GA group+switch are filtered out
// (sub_ef48 is the compiler's isPlatformVersionAtLeast(ios, 17, 0, 0) helper).
- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specifiers = [[self loadSpecifiersFromPlistName:[self sb_specifierPlistName]
                                                                 target:self] mutableCopy];
        if (@available(iOS 17, *)) {
            _specifiers = specifiers;
        } else {
            NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:specifiers.count];
            for (PSSpecifier *specifier in specifiers) {
                if ([[specifier propertyForKey:@"key"] isEqualToString:@"force5GAStatusBar"]) continue;
                if ([[specifier propertyForKey:@"id"] isEqualToString:@"force5GAStatusBarGroup"]) continue;
                [filtered addObject:specifier];
            }
            _specifiers = filtered;
        }
    }
    return _specifiers;
}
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
@interface SystemBoxHideListController : SystemBoxRootListController @end
@implementation SystemBoxHideListController
- (NSString *)sb_specifierPlistName { return @"Hide"; } // 0x938c
@end

#pragma mark - Clock cells

static NSArray<NSString *> *SBGradientDefaultColors(void) {
    return @[@"#3DDEFA", @"#4F80FF", @"#AD57FF", @"#FF5CB3", @"#FFBA63"];
}

@interface SystemBoxClockGradientCell : PSTableCell {
    UIStackView *_colors;
}
@end
@implementation SystemBoxClockGradientCell
// 0xc43c — horizontal stack (spacing 12, centered) of 5 color buttons, tags 0..4,
// accessibility "渐变颜色 %lu" (1-based). Height from plist: 52.
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
          specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        _colors = [[UIStackView alloc] init];
        _colors.translatesAutoresizingMaskIntoConstraints = NO;
        _colors.axis = UILayoutConstraintAxisHorizontal;
        _colors.distribution = UIStackViewDistributionFill; // 0xc530 原值 0（axis 0/spacing 12/alignment 3=Center，高置信）
        _colors.spacing = 12;
        _colors.alignment = UIStackViewAlignmentCenter;
        [self.contentView addSubview:_colors];
        [NSLayoutConstraint activateConstraints:@[
            [_colors.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_colors.leadingAnchor constraintGreaterThanOrEqualToAnchor:
                self.contentView.layoutMarginsGuide.leadingAnchor],
            [_colors.trailingAnchor constraintLessThanOrEqualToAnchor:
                self.contentView.layoutMarginsGuide.trailingAnchor],
            [_colors.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        ]];
        for (NSInteger i = 0; i < 5; i++) {
            UIButton *button = SBMakeColorButton(i,
                [NSString stringWithFormat:@"渐变颜色 %lu", (unsigned long)(i + 1)]);
            [button addTarget:self action:@selector(colorTapped:)
             forControlEvents:UIControlEventTouchUpInside];
            [_colors addArrangedSubview:button];
        }
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}
// 0xccb8 — forward to specifier target (SystemBoxClockListController) if it responds.
- (void)colorTapped:(UIButton *)sender {
    id<SBClockColorTarget> target = self.specifier.target;
    if ([target respondsToSelector:@selector(chooseGradientColor:)]) {
        [target chooseGradientColor:sender];
    }
}
// 0xcd54 — swatch i = prefs[Clock.Rainbow.Color.i] parsed, else default hex color.
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    NSDictionary *prefs = SBLoadPrefs();
    for (UIButton *button in _colors.arrangedSubviews) {
        NSString *key = [NSString stringWithFormat:@"Clock.Rainbow.Color.%lu", (unsigned long)button.tag];
        id stored = prefs[key];
        UIColor *color = SBColorFromString([stored isKindOfClass:[NSString class]] ? stored : nil,
                                           SBColorFromString(SBGradientDefaultColors()[button.tag],
                                                             [UIColor whiteColor]));
        [button viewWithTag:100].backgroundColor = color;
    }
}
@end

@interface SystemBoxClockSolidColorCell : PSTableCell {
    UIButton *_button;
}
@end
@implementation SystemBoxClockSolidColorCell
// 0xd3a8 — single color button at trailing edge; whole contentView tap also opens picker.
// Cell label ("选择自定义颜色") comes from the plist specifier via super.
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
          specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _button = SBMakeColorButton(0, @"选择自定义时钟颜色"); // 0xd43c sub_c908(tag=0)（中置信）
        [_button addTarget:self action:@selector(openColorPicker)
          forControlEvents:UIControlEventTouchUpInside];
        // 约束 trailing=layoutMarginsGuide.trailing/centerY/height>=52；tap 手势与按钮
        // target-action 在 0xd5e4 起接线转发 openColorPicker（细节未逐指令核，草稿接法保留）
        [self.contentView addSubview:_button];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(openColorPicker)];
        [self.contentView addGestureRecognizer:tap];
        [NSLayoutConstraint activateConstraints:@[
            [_button.trailingAnchor constraintEqualToAnchor:
                self.contentView.layoutMarginsGuide.trailingAnchor],
            [_button.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        ]];
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}
// 0xd6dc
- (void)openColorPicker {
    id<SBClockColorTarget> target = self.specifier.target;
    if ([target respondsToSelector:@selector(chooseCustomClockColor)]) {
        [target chooseCustomClockColor];
    }
}
// 0xd750 — swatch = prefs[Clock.CustomColor.Hex] parsed, else white.
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    id stored = SBLoadPrefs()[@"Clock.CustomColor.Hex"];
    UIColor *color = SBColorFromString([stored isKindOfClass:[NSString class]] ? stored : nil,
                                       [UIColor whiteColor]);
    [_button viewWithTag:100].backgroundColor = color;
}
@end

@interface SystemBoxClockListController : SystemBoxRootListController {
    NSInteger _pickerGradientIndex; // 0..4 gradient slot, -1 custom color
}
@end
@implementation SystemBoxClockListController
- (NSString *)sb_specifierPlistName { return @"Clock"; } // 0xd8cc

// 0xd8d8 — Clock overrides the write path: plain write (no numeric sanitizing),
// Rainbow/CustomColor switches are mutually exclusive, then reloadSpecifiers
// so the other switch visibly turns off.
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) return;
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    if (value) prefs[key] = value; else [prefs removeObjectForKey:key];
    BOOL changedMutex = NO;
    if ([value boolValue] && [key isEqualToString:@"Clock.Rainbow.Enabled"]) {
        prefs[@"Clock.CustomColor.Enabled"] = @NO; changedMutex = YES;
    } else if ([value boolValue] && [key isEqualToString:@"Clock.CustomColor.Enabled"]) {
        prefs[@"Clock.Rainbow.Enabled"] = @NO; changedMutex = YES;
    }
    SBWritePrefsAndNotify(prefs);
    if (changedMutex) [self reloadSpecifiers];
}

// 0xdb0c — supportsAlpha=NO for clock colors (alpha still stored, always from picker color).
- (void)presentClockColorPicker:(UIColor *)color title:(NSString *)title alpha:(BOOL)alpha {
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.delegate = self;
    picker.selectedColor = color;
    picker.supportsAlpha = alpha;
    picker.title = title;
    [self presentViewController:picker animated:YES completion:nil];
}
// 0xdbd4
- (void)chooseGradientColor:(UIButton *)sender {
    _pickerGradientIndex = sender.tag;
    NSDictionary *prefs = SBLoadPrefs();
    NSString *key = [NSString stringWithFormat:@"Clock.Rainbow.Color.%lu", (unsigned long)sender.tag];
    id stored = prefs[key];
    UIColor *fallback = SBColorFromString(SBGradientDefaultColors()[sender.tag], [UIColor whiteColor]);
    UIColor *color = SBColorFromString([stored isKindOfClass:[NSString class]] ? stored : nil, fallback);
    [self presentClockColorPicker:color
                            title:[NSString stringWithFormat:@"渐变颜色 %ld", (long)(sender.tag + 1)]
                            alpha:NO];
}
// 0xddb8
- (void)chooseCustomClockColor {
    _pickerGradientIndex = -1;
    id stored = SBLoadPrefs()[@"Clock.CustomColor.Hex"];
    UIColor *color = SBColorFromString([stored isKindOfClass:[NSString class]] ? stored : nil,
                                       [UIColor whiteColor]);
    [self presentClockColorPicker:color title:@"自定义时钟颜色" alpha:NO];
}
// 0xdf00 — serialize color as "p3:r,g,b,a" if CGColorSpace is Display P3 (model RGB,
// 4 components, name == kCGColorSpaceDisplayP3), else "srgb:r,g,b,a" via getRed:...;
// %.17g per component. Gradient slot: also Rainbow.Enabled=YES, CustomColor.Enabled=NO.
// Custom: Clock.CustomColor.Hex + CustomColor.Enabled=YES, Rainbow.Enabled=NO.
- (void)savePickerColor:(UIColor *)color {
    NSString *serialized = nil;
    CGColorRef cgColor = color.CGColor;
    CGColorSpaceRef space = CGColorGetColorSpace(cgColor);
    if (CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB &&
        CGColorGetNumberOfComponents(cgColor) == 4 &&
        CFEqual(CGColorSpaceGetName(space), kCGColorSpaceDisplayP3)) {
        const CGFloat *c = CGColorGetComponents(cgColor);
        serialized = [NSString stringWithFormat:@"p3:%.17g,%.17g,%.17g,%.17g", c[0], c[1], c[2], c[3]];
    } else {
        CGFloat r = 0, g = 0, b = 0, a = 1;
        [color getRed:&r green:&g blue:&b alpha:&a];
        serialized = [NSString stringWithFormat:@"srgb:%.17g,%.17g,%.17g,%.17g", r, g, b, a];
    }
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    if (_pickerGradientIndex >= 0 && _pickerGradientIndex <= 4) {
        prefs[[NSString stringWithFormat:@"Clock.Rainbow.Color.%lu",
               (unsigned long)_pickerGradientIndex]] = serialized;
        prefs[@"Clock.Rainbow.Enabled"] = @YES;
        prefs[@"Clock.CustomColor.Enabled"] = @NO;
    } else {
        prefs[@"Clock.CustomColor.Hex"] = serialized;
        prefs[@"Clock.CustomColor.Enabled"] = @YES;
        prefs[@"Clock.Rainbow.Enabled"] = @NO;
    }
    SBWritePrefsAndNotify(prefs);
}
// 0xe2dc / 0xe330 — save live on select; on finish save again + reload (refresh swatches/switches).
- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    [self savePickerColor:viewController.selectedColor];
}
- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    [self savePickerColor:viewController.selectedColor];
    [self reloadSpecifiers];
}
@end

@interface SystemBoxClockSliderCell : PSTableCell {
    UISlider *_slider;
    UILabel *_valueLabel;
}
@end
@implementation SystemBoxClockSliderCell
// 0xe38c — slider (continuous) + 84pt-wide value label (14pt medium monospaced digits,
// secondary, right-aligned 0xe4bc 原值 2=NSTextAlignmentRight，高置信); content height >= 48.
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
          specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        _slider = [[UISlider alloc] init];
        _slider.translatesAutoresizingMaskIntoConstraints = NO;
        _slider.continuous = YES;
        [_slider addTarget:self action:@selector(sliderChanged:)
          forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:_slider];
        _valueLabel = [[UILabel alloc] init];
        _valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _valueLabel.textAlignment = NSTextAlignmentRight;
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightMedium];
        _valueLabel.textColor = [UIColor secondaryLabelColor];
        [self.contentView addSubview:_valueLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_slider.leadingAnchor constraintEqualToAnchor:
                self.contentView.layoutMarginsGuide.leadingAnchor constant:40], // 0xe5a8 0x4044000000000000=40.0（高置信）
            [_slider.trailingAnchor constraintEqualToAnchor:_valueLabel.leadingAnchor constant:-12],
            [_slider.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_valueLabel.trailingAnchor constraintEqualToAnchor:
                self.contentView.layoutMarginsGuide.trailingAnchor],
            [_valueLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_valueLabel.widthAnchor constraintEqualToConstant:84],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:48],
        ]];
        [self syncWithSpecifier:specifier];
    }
    return self;
}
// 0xe908
- (void)setSpecifier:(PSSpecifier *)specifier {
    [super setSpecifier:specifier];
    [self syncWithSpecifier:specifier];
}
// 0xe97c — title hidden (group header carries it), min/max/default from specifier
// properties, current value via performGetter (falls back to "default").
- (void)syncWithSpecifier:(PSSpecifier *)specifier {
    if (!specifier) return;
    self.textLabel.text = nil; // 0xe9bc x2=0 setText:，下行 w2=1 setHidden:（高置信）
    self.textLabel.hidden = YES;
    _slider.minimumValue = [[specifier propertyForKey:@"min"] floatValue];
    _slider.maximumValue = [[specifier propertyForKey:@"max"] floatValue];
    id value = [specifier performGetter];
    if (![value isKindOfClass:[NSNumber class]]) value = [specifier propertyForKey:@"default"];
    _slider.value = [value floatValue];
    _slider.accessibilityLabel = [specifier propertyForKey:@"sliderTitle"];
    [self updateValueLabel];
}
// 0xeb30 — round to valueDecimals (exp10f), write via performSetterWithValue: (NSNumber float),
// which routes to Clock controller setPreferenceValue:specifier: on every move.
- (void)sliderChanged:(UISlider *)sender {
    NSInteger decimals = [[self.specifier propertyForKey:@"valueDecimals"] integerValue];
    float scale = 1.0f; // exp10f/__exp10f not in iOS libSystem (dlopen flat namespace fail); decimals is small
    for (NSInteger i = 0; i < decimals; i++) scale *= 10.0f;
    float rounded = roundf(sender.value * scale) / scale;
    [self.specifier performSetterWithValue:@(rounded)];
    [self updateValueLabel];
}
// 0xec44 — "%.*f%@" with valueDecimals + valueSuffix.
- (void)updateValueLabel {
    NSInteger decimals = [[self.specifier propertyForKey:@"valueDecimals"] integerValue];
    NSString *suffix = [self.specifier propertyForKey:@"valueSuffix"] ?: @"";
    _valueLabel.text = [NSString stringWithFormat:@"%.*f%@", (int)decimals, _slider.value, suffix];
}
// 0xed84
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self syncWithSpecifier:specifier];
}
@end
