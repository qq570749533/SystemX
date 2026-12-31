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

// libroothide: NSString *jbroot(NSString *path) — C++ mangled symbol.
NSString *jbroot(NSString *path) __asm__("__Z6jbrootP8NSString");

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
// sub_5a0c / sub_5c84 / sub_5efc: RGBA component keys -> UIColor (default 0,0,0,1).
static UIColor *SBColorFromComponentKeys(NSString *prefix) {
    NSDictionary *prefs = SBLoadPrefs();
    return [UIColor colorWithRed:SBDoublePref(prefs, [prefix stringByAppendingString:@"Red"], 0)
                           green:SBDoublePref(prefs, [prefix stringByAppendingString:@"Green"], 0)
                            blue:SBDoublePref(prefs, [prefix stringByAppendingString:@"Blue"], 0)
                           alpha:SBDoublePref(prefs, [prefix stringByAppendingString:@"Alpha"], 1)];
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

@interface SystemBoxRootListController : PSListController <UIColorPickerViewControllerDelegate>
@property (nonatomic, assign) NSInteger colorPickerTarget; // 0=VPN, 1=run indicator, 2=desktop text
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
// only the Root page clears its title and installs the big header.
- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"注销" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(respring)];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if ([[self sb_specifierPlistName] isEqualToString:@"Root"]) {
        self.navigationItem.titleView = nil;
        self.navigationItem.title = @"";
        [self sb_installRootHeader];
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

// 0x49e4 — Root header: icon (64x64, r=14) + "SystemX" (44pt heavy, rgb .45/.5/.74)
// + "Version: 1.5-8end    by wkk（wkkyy0）" (17pt regular, secondary), height 170.
- (void)sb_installRootHeader {
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, [UIScreen mainScreen].bounds.size.width, 170)];
    header.backgroundColor = [UIColor clearColor];
    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"icon"]];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.contentMode = UIViewContentModeScaleAspectFit; // 0x4ae8 原值 1（高置信）
    iconView.clipsToBounds = YES;
    iconView.layer.cornerRadius = 14;
    [header addSubview:iconView];
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = @"SystemX";
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.font = [UIFont systemFontOfSize:44 weight:UIFontWeightHeavy];
    titleLabel.textColor = [UIColor colorWithRed:0.45 green:0.5 blue:0.74 alpha:1];
    titleLabel.adjustsFontSizeToFitWidth = YES;
    titleLabel.minimumScaleFactor = 0.75;
    [header addSubview:titleLabel];
    UILabel *versionLabel = [[UILabel alloc] init];
    versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
    versionLabel.text = @"Version: 1.5-8end    by wkk（wkkyy0）";
    versionLabel.textAlignment = NSTextAlignmentCenter;
    versionLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    versionLabel.textColor = [UIColor secondaryLabelColor];
    versionLabel.adjustsFontSizeToFitWidth = YES;
    versionLabel.minimumScaleFactor = 0.75;
    [header addSubview:versionLabel];
    [NSLayoutConstraint activateConstraints:@[
        [iconView.topAnchor constraintEqualToAnchor:header.topAnchor constant:16], // 0x4d00 常量为 __const 0x11cd8 double，disasm 无数值，16 为占位（低置信，需原二进制字节定值）
        [iconView.centerXAnchor constraintEqualToAnchor:header.centerXAnchor],
        [iconView.widthAnchor constraintEqualToConstant:64],
        [iconView.heightAnchor constraintEqualToConstant:64],
        [titleLabel.topAnchor constraintEqualToAnchor:iconView.bottomAnchor constant:18],
        [titleLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:28],
        [titleLabel.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-28],
        [versionLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:4],
        [versionLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:28],
        [versionLabel.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-28],
    ]];
    self.table.tableHeaderView = header;
}

// 0x5128 — super cell, then: systemImage -> SF Symbol (18pt, template, tint rgb .45/.5/.74),
// subtitle -> detailTextLabel (0 lines, secondary), action==choose*Color -> 24x24 circular
// color accessory (tags 0x67df VPN / 0x67e1 run / 0x67e6 desktop, inner inset 3, r=9),
// developerProfile -> custom cell. Stale color accessories are removed on reuse (0x5904-0x5a08).
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"developerProfile"] boolValue]) {
        return [self sb_developerProfileCellForTableView:tableView];
    }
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
    NSString *action = [specifier propertyForKey:@"action"];
    struct { NSString *action; NSInteger tag; NSString *prefix; } colorRows[] = {
        {@"chooseVPNStatusBarColor", 0x67df, @"vpnStatusBarColor"},
        {@"chooseRunIndicatorColor", 0x67e1, @"runIndicatorColor"},
        {@"chooseDesktopTextColor", 0x67e6, @"desktopTextColor"},
    };
    BOOL isColorRow = NO;
    for (int i = 0; i < 3; i++) {
        if (![action isEqual:colorRows[i].action]) continue;
        isColorRow = YES;
        UIView *accessory = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 24, 24)];
        accessory.tag = colorRows[i].tag;
        accessory.userInteractionEnabled = NO;
        accessory.layer.cornerRadius = 12;
        accessory.layer.borderWidth = 1;
        accessory.layer.borderColor = [UIColor separatorColor].CGColor;
        UIView *inner = [[UIView alloc] initWithFrame:CGRectInset(accessory.bounds, 3, 3)];
        inner.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        inner.layer.cornerRadius = 9;
        inner.backgroundColor = SBColorFromComponentKeys(colorRows[i].prefix);
        [accessory addSubview:inner];
        cell.accessoryView = accessory;
    }
    if (!isColorRow && (cell.accessoryView.tag == 0x67df || cell.accessoryView.tag == 0x67e1 ||
                        cell.accessoryView.tag == 0x67e6)) {
        cell.accessoryView = nil;
    }
    cell.textLabel.textColor = [UIColor labelColor];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    return cell;
}

// 0x615c — developer profile row is 60pt, everything else defers to super.
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"developerProfile"] boolValue]) return 60;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

// 0x624c — "wkk" + "https://Wkkyy00.github.io/" + embedded avatar image
// (0x78d bytes at 0x11d28 in __TEXT,__const; batch4 #93 字节内容无材料无法提取，
// 低置信，占位保留 imageNamed:@"icon"，真机替换需原二进制),
// disclosure accessory, tags 0x167e3..0x167e5 for reuse color refresh.
- (UITableViewCell *)sb_developerProfileCellForTableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"SystemBoxDeveloperProfileCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"SystemBoxDeveloperProfileCell"];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault; // 0x62d4 原值 3（高置信）
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        // 0x62f8（中高置信结构）：NSData *data = [NSData dataWithBytes:(const void *)0x11d28
        // length:0x78d]; UIImage *avatarImage = [UIImage imageWithData:data];
        // 字节缺失（见 #93），占位图代替：
        UIImageView *avatar = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"icon"]];
        avatar.translatesAutoresizingMaskIntoConstraints = NO;
        avatar.tag = 0x167e3; // 基准 w23=0x167e4，avatar.tag=w23-1（高置信）
        avatar.contentMode = UIViewContentModeScaleAspectFill; // 0x6374 原值 2（高置信）
        avatar.clipsToBounds = YES;
        avatar.layer.cornerRadius = 20;
        avatar.layer.masksToBounds = YES;
        [cell.contentView addSubview:avatar];
        UILabel *nameLabel = [[UILabel alloc] init];
        nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        nameLabel.tag = 0x167e4; // 0x640c mov w2,#0x67e4; movk w2,#1,lsl#16（高置信）
        nameLabel.text = @"wkk";
        nameLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
        nameLabel.textColor = [UIColor labelColor];
        [cell.contentView addSubview:nameLabel];
        UILabel *urlLabel = [[UILabel alloc] init];
        urlLabel.translatesAutoresizingMaskIntoConstraints = NO;
        urlLabel.tag = 0x167e5; // 0x64cc w23+1（高置信）
        urlLabel.text = @"https://Wkkyy00.github.io/";
        urlLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        urlLabel.textColor = [UIColor secondaryLabelColor];
        urlLabel.adjustsFontSizeToFitWidth = YES;
        urlLabel.minimumScaleFactor = 0.75;
        [cell.contentView addSubview:urlLabel];
        [NSLayoutConstraint activateConstraints:@[
            [avatar.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [avatar.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [avatar.widthAnchor constraintEqualToConstant:40],
            [avatar.heightAnchor constraintEqualToConstant:40],
            [nameLabel.leadingAnchor constraintEqualToAnchor:avatar.trailingAnchor constant:14],
            [nameLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [nameLabel.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
            [urlLabel.leadingAnchor constraintEqualToAnchor:nameLabel.leadingAnchor],
            [urlLabel.trailingAnchor constraintEqualToAnchor:nameLabel.trailingAnchor],
            [urlLabel.topAnchor constraintEqualToAnchor:nameLabel.bottomAnchor constant:3],
        ]];
    }
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    return cell;
}

// 0x6b10 — developer row opens the Sileo source; other rows defer to super (PSLinkCell etc.).
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"developerProfile"] boolValue]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        [self sb_openDeveloperSileoSource];
        return;
    }
    [super tableView:tableView didSelectRowAtIndexPath:indexPath];
}

// 0x6c10 — open sileo://source/...; on failure fall back to the https URL (block at 0x6d3c).
- (void)sb_openDeveloperSileoSource {
    NSURL *sileoURL = [NSURL URLWithString:@"sileo://source/https://Wkkyy00.github.io/"];
    NSURL *webURL = [NSURL URLWithString:@"https://Wkkyy00.github.io/"];
    [[UIApplication sharedApplication] openURL:sileoURL options:@{}
                             completionHandler:^(BOOL success) {
        if (!success) {
            [[UIApplication sharedApplication] openURL:webURL options:@{} completionHandler:nil];
        }
    }];
}

// 0x6dc4 — footer text（batch4 #99 高置信）：先无条件 Natural/0 行/secondary，
// 含版权串分支改 Center/1 行。
- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if (![view isKindOfClass:[UITableViewHeaderFooterView class]]) return;
    UILabel *label = ((UITableViewHeaderFooterView *)view).textLabel;
    label.textAlignment = NSTextAlignmentNatural; // 0x6e20 原值 4
    label.numberOfLines = 0;
    label.textColor = [UIColor secondaryLabelColor];
    if ([label.text containsString:@"wkk (wkkyy0)"]) {
        label.textAlignment = NSTextAlignmentCenter; // 0x6ef4 原值 1
        label.numberOfLines = 1;
    }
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

// 0x73b0 — recolor the inner circle of a visible color accessory.
- (void)sb_updateVisibleColorAccessoryForAction:(NSString *)action tag:(NSInteger)tag color:(UIColor *)color {
    PSSpecifier *specifier = [self sb_specifierForAction:action];
    UITableViewCell *cell = [self cachedCellForSpecifier:specifier];
    if (cell.accessoryView.tag == tag) {
        cell.accessoryView.subviews.firstObject.backgroundColor = color;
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
               [key isEqualToString:@"homeIconScale"] ||
               [key isEqualToString:@"folderPreviewIconScale"] ||
               [key isEqualToString:@"desktopIconShadowScale"]) {
        double fallback = [key isEqualToString:@"lockScreenBottomCornerRadius"] ? 60 :
                          [key isEqualToString:@"homeIconScale"] ? 1 :
                          [key isEqualToString:@"folderPreviewIconScale"] ? 0.85 : 0;
        double v = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
        if ([key isEqualToString:@"lockScreenBottomCornerRadius"]) v = fmax(v, 0);
        if ([key isEqualToString:@"homeIconScale"]) v = fmin(fmax(v, 0.5), 2);
        if ([key isEqualToString:@"folderPreviewIconScale"]) v = fmin(fmax(v, 0.6), 1);
        if ([key isEqualToString:@"desktopIconShadowScale"]) v = fmin(fmax(v, -20), 20);
        v = round(v * 100) / 100;
        newValue = [NSString stringWithFormat:@"%.2f", v];
    } else if ([key isEqualToString:@"switcherClearButtonFontSize"] ||
               [key isEqualToString:@"switcherClearButtonSize"]) {
        double fallback = [key isEqualToString:@"switcherClearButtonFontSize"] ? 16 : 80;
        double v = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
        v = [key isEqualToString:@"switcherClearButtonFontSize"] ? fmin(fmax(v, 8), 40)
                                                                 : fmin(fmax(v, 50), 160);
        newValue = [NSString stringWithFormat:@"%.0f", v];
    }
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    NSMutableDictionary *changed = [NSMutableDictionary dictionary]; // key -> value, for UI sync
    if (newValue) prefs[key] = newValue; else [prefs removeObjectForKey:key];

    BOOL boolValue = [newValue respondsToSelector:@selector(boolValue)] && [newValue boolValue];
    // Icon-replacement trio is mutually exclusive; enabling batch/irregular creates its folder.
    NSArray<NSString *> *iconTrio = @[@"changeDesktopIcons", @"batchChangeDesktopIcons", @"irregularChangeDesktopIcons"];
    if (boolValue && [iconTrio containsObject:key]) {
        for (NSString *other in iconTrio) {
            if (![other isEqualToString:key]) { prefs[other] = @NO; changed[other] = @NO; }
        }
        if ([key isEqualToString:@"batchChangeDesktopIcons"]) {
            [[NSFileManager defaultManager] createDirectoryAtPath:@"/var/mobile/Documents/SystemBox/BatchIcons"
                                      withIntermediateDirectories:YES attributes:nil error:nil];
        } else if ([key isEqualToString:@"irregularChangeDesktopIcons"]) {
            [[NSFileManager defaultManager] createDirectoryAtPath:@"/var/mobile/Documents/SystemBox/IrregularIcons"
                                      withIntermediateDirectories:YES attributes:nil error:nil];
        }
    }
    // Simple mutex pairs (only when turning ON): set the other to NO.
    NSDictionary<NSString *, NSString *> *mutex = @{
        @"homePullDownControlCenter": @"homePullDownNotificationCenter",
        @"homePullDownNotificationCenter": @"homePullDownControlCenter",
        @"homePullUpNotificationCenter": @"homePullUpControlCenter",
        @"homePullUpControlCenter": @"homePullUpNotificationCenter",
        @"desktopIconShadowStyle1": @"desktopIconShadowStyle2",
        @"desktopIconShadowStyle2": @"desktopIconShadowStyle1",
        @"desktopBadgeCustom": @"desktopBadgeTint",
        @"desktopBadgeTint": @"desktopBadgeCustom",
    };
    if (boolValue && mutex[key]) { prefs[mutex[key]] = @NO; changed[mutex[key]] = @NO; }
    // Shadow styles: turning one OFF while the other is also OFF forces the other ON (0x7a24-0x7b8c),
    // and enabling desktopIconShadow with both styles OFF forces style1 ON.
    if ([key isEqualToString:@"desktopIconShadowStyle1"] && !boolValue &&
        ![prefs[@"desktopIconShadowStyle2"] boolValue]) {
        prefs[@"desktopIconShadowStyle2"] = @YES; changed[@"desktopIconShadowStyle2"] = @YES;
    } else if ([key isEqualToString:@"desktopIconShadowStyle2"] && !boolValue &&
               ![prefs[@"desktopIconShadowStyle1"] boolValue]) {
        prefs[@"desktopIconShadowStyle1"] = @YES; changed[@"desktopIconShadowStyle1"] = @YES;
    } else if ([key isEqualToString:@"desktopIconShadow"] && boolValue &&
               ![prefs[@"desktopIconShadowStyle1"] boolValue] &&
               ![prefs[@"desktopIconShadowStyle2"] boolValue]) {
        prefs[@"desktopIconShadowStyle1"] = @YES; changed[@"desktopIconShadowStyle1"] = @YES;
    }
    SBWritePrefsAndNotify(prefs);
    [changed enumerateKeysAndObjectsUsingBlock:^(NSString *changedKey, NSNumber *changedValue, BOOL *stop) {
        [self sb_updateVisibleSwitchForKey:changedKey value:changedValue.boolValue];
    }];
}

// 0x7f28 — create folder, try Filza (filza://view<percent-escaped path>);
// on failure copy path to pasteboard and show an alert. Creation failure shows its own alert.
- (void)sb_openIconDirectory:(NSString *)path {
    NSError *error = nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES
                                               attributes:nil error:&error];
    if (error) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"无法创建目录"
                             message:error.localizedDescription ?: @"请检查目录权限。"
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    NSString *escaped = [path stringByAddingPercentEncodingWithAllowedCharacters:
                         [NSCharacterSet URLPathAllowedCharacterSet]];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"filza://view%@", escaped]];
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL success) {
        if (success) return;
        [UIPasteboard generalPasteboard].string = path;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"目录路径已复制"
                             message:[NSString stringWithFormat:
                                      @"没有检测到可直接打开目录的 Filza。请在文件管理器中打开：\n\n%@", path]
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }];
}
- (void)openBatchIconDirectory { // 0x82bc
    [self sb_openIconDirectory:@"/var/mobile/Documents/SystemBox/BatchIcons"];
}
- (void)openIrregularIconDirectory { // 0x82c8
    [self sb_openIconDirectory:@"/var/mobile/Documents/SystemBox/IrregularIcons"];
}

// Color pickers (Root-level): UIColorPickerViewController, supportsAlpha=YES,
// delegate=self; target enum distinguishes the three. Saved on every change + on finish.
- (void)sb_presentColorPickerWithTarget:(NSInteger)target title:(NSString *)title prefix:(NSString *)prefix {
    self.colorPickerTarget = target;
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.delegate = self;
    picker.selectedColor = SBColorFromComponentKeys(prefix);
    picker.supportsAlpha = YES;
    picker.title = title;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)chooseVPNStatusBarColor { // 0x82d4, target 0
    [self sb_presentColorPickerWithTarget:0 title:@"VPN 颜色选择" prefix:@"vpnStatusBarColor"];
}
- (void)chooseRunIndicatorColor { // 0x8778, target 1
    [self sb_presentColorPickerWithTarget:1 title:@"指示点颜色选择" prefix:@"runIndicatorColor"];
}
- (void)chooseDesktopTextColor { // 0x8a40, target 2
    [self sb_presentColorPickerWithTarget:2 title:@"文字颜色选择" prefix:@"desktopTextColor"];
}
- (void)sb_saveColorFromActivePicker:(UIColor *)color { // 0x8384
    if (self.colorPickerTarget == 1) [self sb_saveRunIndicatorColor:color];
    else if (self.colorPickerTarget == 2) [self sb_saveDesktopTextColor:color];
    else [self sb_saveVPNStatusBarColor:color];
}
- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController { // 0x8408
    [self sb_saveColorFromActivePicker:viewController.selectedColor];
}
- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController { // 0x845c
    [self sb_saveColorFromActivePicker:viewController.selectedColor];
    self.colorPickerTarget = 0; // 0x84b8 x2=0 尾调用 setColorPickerTarget:（高置信）
}
// 0x84bc / 0x8828 / 0x8af0 — getRed:green:blue:alpha: -> 4 double keys, write+notify,
// refresh the visible accessory circle.
- (void)sb_saveColor:(UIColor *)color prefix:(NSString *)prefix action:(NSString *)action tag:(NSInteger)tag {
    CGFloat r = 0, g = 0, b = 0, a = 1;
    [color getRed:&r green:&g blue:&b alpha:&a];
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    prefs[[prefix stringByAppendingString:@"Red"]] = @(r);
    prefs[[prefix stringByAppendingString:@"Green"]] = @(g);
    prefs[[prefix stringByAppendingString:@"Blue"]] = @(b);
    prefs[[prefix stringByAppendingString:@"Alpha"]] = @(a);
    SBWritePrefsAndNotify(prefs);
    [self sb_updateVisibleColorAccessoryForAction:action tag:tag color:color];
}
- (void)sb_saveVPNStatusBarColor:(UIColor *)color {
    [self sb_saveColor:color prefix:@"vpnStatusBarColor" action:@"chooseVPNStatusBarColor" tag:0x67df];
}
- (void)sb_saveRunIndicatorColor:(UIColor *)color {
    [self sb_saveColor:color prefix:@"runIndicatorColor" action:@"chooseRunIndicatorColor" tag:0x67e1];
}
- (void)sb_saveDesktopTextColor:(UIColor *)color {
    [self sb_saveColor:color prefix:@"desktopTextColor" action:@"chooseDesktopTextColor" tag:0x67e6];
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

@interface SystemBoxDateTimeListController : SystemBoxRootListController @end
@implementation SystemBoxDateTimeListController
- (NSString *)sb_specifierPlistName { return @"DateTime"; } // 0x9218 (links to Clock page)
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

#pragma mark - SBWhitelistCell (0x1e2b0, superclass PSTableCell)

@interface SBWhitelistCell : PSTableCell
@property (nonatomic, strong) UISwitch *whitelistSwitch;
@property (nonatomic, copy) NSString *appBundleID;
@property (nonatomic, copy) NSString *iconLoadToken;
@end
@implementation SBWhitelistCell
// 0x9398
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
          specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        _whitelistSwitch = [[UISwitch alloc] init];
        self.accessoryView = _whitelistSwitch;
        [_whitelistSwitch addTarget:self action:@selector(switchToggled:)
                   forControlEvents:UIControlEventValueChanged];
    }
    return self;
}
// 0x9464
- (void)prepareForReuse {
    [super prepareForReuse];
    self.imageView.image = nil;
    self.iconLoadToken = nil;
}
// 0x94d8 — name / bundleID from specifier, switch from performGetter, app icon loaded
// async on a global queue via private UIImage _applicationIconImageForBundleIdentifier:format:scale:
// (format 0，batch4 #101/#102 高置信), applied on main queue only if iconLoadToken matches.
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    NSString *bundleID = [specifier propertyForKey:@"bundleID"];
    self.appBundleID = bundleID;
    self.textLabel.text = specifier.name;
    self.detailTextLabel.text = bundleID;
    self.whitelistSwitch.on = [[specifier performGetter] boolValue];
    self.imageView.image = nil;
    self.iconLoadToken = bundleID;
    NSString *token = bundleID;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *icon = [UIImage _applicationIconImageForBundleIdentifier:bundleID
                                                                    format:0 // 0x9744 mov w3,#0，scale=mainScreen.scale（高置信）
                                                                     scale:[UIScreen mainScreen].scale];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self.iconLoadToken isEqualToString:token]) {
                self.imageView.image = icon;
                [self setNeedsLayout];
            }
        });
    });
}
// 0x9920
- (void)switchToggled:(UISwitch *)sender {
    [self.specifier performSetterWithValue:@(sender.isOn)];
}
@end

#pragma mark - SystemBoxWhitelistController (0x1e300, superclass PSListController)

@interface SystemBoxWhitelistController : PSListController <UISearchResultsUpdating>
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedBundleIDs;
@property (nonatomic, strong) NSSet<NSString *> *pinnedBundleIDs; // selection at entry, sorted first
@property (nonatomic, strong) NSArray<NSDictionary *> *allApps;    // @{bundleID, name}
@property (nonatomic, strong) NSArray<NSDictionary *> *filteredApps;
@property (nonatomic, strong) UISearchController *searchController;
@end
// batch4 #105 动态选择器 helper（sub_c158 串行试探）
static BOOL SBBoolBySelector(id obj, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    return [obj respondsToSelector:sel] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}
static NSString *SBStringBySelectors(id obj, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        SEL sel = NSSelectorFromString(name);
        if ([obj respondsToSelector:sel]) {
            id value = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
            if ([value isKindOfClass:[NSString class]] && [value length]) return value;
        }
    }
    return nil;
}
@implementation SystemBoxWhitelistController

// 0x9a88 — enumerate installed apps（batch4 #103 中置信：结构依报告 §1.3，
// 精确分支顺序未逐指令还原，函数 0x16a8B；以下三段 #104-106 分段补全）。
//  1. dlopen CoreServices + MobileCoreServices, LSApplicationWorkspace defaultWorkspace;
//     merge allApplications / allInstalledApplications / unrestrictedApplications,
//     else enumerateApplicationsOfType:block: / applicationsOfType: for User+System.
//  2. Filter proxies: isPlaceholder/isLaunchProhibited/isWatchKitApp, applicationType,
//     appTags containing "hidden", bundleURL pathExtension == "app".
//     Name from localizedName/localizedShortName/itemName, ID from
//     applicationIdentifier/bundleIdentifier (sub_c158 tries selector names in order).
//  3. Filesystem fallback: scan /Applications, /var/containers/Bundle/Application,
//     /private/var/containers/Bundle/Application, TrollStore dirs,
//     /var/mobile/Containers/Bundle/Application (+/private variant) for .app bundles;
//     require CFBundlePackageType == APPL (or bundleIdentifier), executable exists,
//     SBAppTags without "hidden"; name from localizedInfoDictionary/infoDictionary
//     CFBundleDisplayName/CFBundleName.
//  4. Dedupe by bundleID, sort by name (localizedCaseInsensitiveCompare:, then bundleID).
- (NSArray<NSDictionary *> *)allApps {
    if (_allApps) return _allApps;
    NSMutableDictionary<NSString *, NSDictionary *> *byBundleID = [NSMutableDictionary dictionary];
    dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY);
    dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    id workspace = nil;
    SEL defaultWorkspace = NSSelectorFromString(@"defaultWorkspace");
    if ([workspaceClass respondsToSelector:defaultWorkspace]) {
        workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, defaultWorkspace);
    }
    NSMutableArray *proxies = [NSMutableArray array];
    for (NSString *selectorName in @[@"allApplications", @"allInstalledApplications", @"unrestrictedApplications"]) {
        SEL selector = NSSelectorFromString(selectorName);
        if ([workspace respondsToSelector:selector]) {
            id result = ((id (*)(id, SEL))objc_msgSend)(workspace, selector);
            if ([result isKindOfClass:[NSArray class]]) [proxies addObjectsFromArray:result];
            else if ([result isKindOfClass:[NSSet class]]) [proxies addObjectsFromArray:[result allObjects]];
        }
    }
    if (!proxies.count && workspace) {
        // #104 0x9c8c-0x9e98（中置信，type 字符串为 cfstr 推断）
        for (NSString *type in @[@"User", @"System"]) {
            SEL sel = NSSelectorFromString(@"enumerateApplicationsOfType:block:");
            if ([workspace respondsToSelector:sel])
                ((void (*)(id, SEL, id, id))objc_msgSend)(workspace, sel, type,
                    ^(id proxy, BOOL *stop) { [proxies addObject:proxy]; });
        }
        if (!proxies.count)
            for (NSString *type in @[@"User", @"System"]) {
                SEL sel = NSSelectorFromString(@"applicationsOfType:");
                if ([workspace respondsToSelector:sel]) {
                    id r = ((id (*)(id, SEL, id))objc_msgSend)(workspace, sel, type);
                    if ([r isKindOfClass:[NSArray class]]) [proxies addObjectsFromArray:r];
                    else if ([r isKindOfClass:[NSSet class]])
                        [proxies addObjectsFromArray:[r allObjects]];
                }
            }
    }
    for (id proxy in proxies) {
        // #105 0x9e98-0xa450（中置信：过滤项清单依报告，确切顺序/组合未逐分支核）
        if (SBBoolBySelector(proxy, @"isPlaceholder")) continue;
        if (SBBoolBySelector(proxy, @"isLaunchProhibited")) continue;
        if (SBBoolBySelector(proxy, @"isWatchKitApp")) continue;
        // isInstalled/applicationType/appTags(含 hidden)/bundleURL.pathExtension==app
        // 逐项动态检查：
        SEL installedSel = NSSelectorFromString(@"isInstalled");
        if ([proxy respondsToSelector:installedSel] &&
            !((BOOL (*)(id, SEL))objc_msgSend)(proxy, installedSel)) continue;
        SEL tagsSel = NSSelectorFromString(@"appTags");
        if ([proxy respondsToSelector:tagsSel]) {
            id tags = ((id (*)(id, SEL))objc_msgSend)(proxy, tagsSel);
            if ([tags respondsToSelector:@selector(containsObject:)] &&
                [tags containsObject:@"hidden"]) continue;
        }
        SEL urlSel = NSSelectorFromString(@"bundleURL");
        if ([proxy respondsToSelector:urlSel]) {
            NSURL *url = ((id (*)(id, SEL))objc_msgSend)(proxy, urlSel);
            if (url && ![url.pathExtension isEqualToString:@"app"]) continue;
        }
        NSString *bundleID = SBStringBySelectors(proxy,
            @[@"applicationIdentifier", @"bundleIdentifier"]);
        NSString *name = SBStringBySelectors(proxy,
            @[@"localizedName", @"localizedShortName", @"itemName"]);
        if (bundleID.length && !byBundleID[bundleID])
            byBundleID[bundleID] = @{@"bundleID": bundleID, @"name": name ?: bundleID};
    }
    if (!byBundleID.count) {
        // #106 0xa450-0xb02c 文件系统兜底（中置信：确切嵌套顺序未逐指令核）
        for (NSString *dir in @[@"/Applications",
                @"/var/containers/Bundle/Application",
                @"/private/var/containers/Bundle/Application",
                @"/var/containers/Bundle/TrollStore",
                @"/private/var/containers/Bundle/TrollStore",
                @"/var/mobile/Containers/Bundle/Application",
                @"/private/var/mobile/Containers/Bundle/Application"]) {
            for (NSString *item in [[NSFileManager defaultManager]
                     contentsOfDirectoryAtPath:dir error:nil]) {
                if (![item.pathExtension isEqualToString:@"app"]) continue;
                NSString *path = [dir stringByAppendingPathComponent:item];
                NSBundle *b = [NSBundle bundleWithPath:path];
                NSDictionary *info = b.infoDictionary;
                if (![info[@"CFBundlePackageType"] isEqualToString:@"APPL"]) continue;
                NSString *bid = info[@"CFBundleIdentifier"];
                NSString *exe = info[@"CFBundleExecutable"];
                if (!bid.length || !exe.length) continue;
                if (![[NSFileManager defaultManager] fileExistsAtPath:
                        [path stringByAppendingPathComponent:exe]]) continue;
                if ([info[@"SBAppTags"] containsObject:@"hidden"]) continue;
                NSString *name = b.localizedInfoDictionary[@"CFBundleDisplayName"]
                    ?: info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: bid;
                if (!byBundleID[bid]) byBundleID[bid] = @{@"bundleID": bid, @"name": name};
            }
        }
    }
    _allApps = [[byBundleID allValues] sortedArrayUsingComparator:
        ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSComparisonResult result = [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
            return result != NSOrderedSame ? result : [a[@"bundleID"] compare:b[@"bundleID"]];
        }];
    return _allApps;
}

// 0xb130 — specifier property "whitelistPreferenceKey", default killBackgroundWhitelist
// (Desktop.plist: first whitelist entry omits the property, second sets it explicitly).
- (NSString *)whitelistPreferenceKey {
    NSString *key = [self.specifier propertyForKey:@"whitelistPreferenceKey"];
    if ([key isKindOfClass:[NSString class]] && key.length) return key;
    return @"killBackgroundWhitelist";
}
// 0xb1c8 — custom getter: filtered list defaults to all apps.
- (NSArray<NSDictionary *> *)filteredApps {
    return _filteredApps ?: self.allApps;
}
// 0xb22c — pinned (initially selected) apps first, then name, then bundleID.
- (NSArray<NSDictionary *> *)appsWithSelectedFirst:(NSArray<NSDictionary *> *)apps {
    return [apps sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL aPinned = [self.pinnedBundleIDs containsObject:a[@"bundleID"]];
        BOOL bPinned = [self.pinnedBundleIDs containsObject:b[@"bundleID"]];
        if (aPinned != bPinned) return aPinned ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult result = [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
        return result != NSOrderedSame ? result : [a[@"bundleID"] compare:b[@"bundleID"]];
    }];
}
// sub_b680: load saved array for whitelistPreferenceKey (non-array -> empty).
static NSArray<NSString *> *SBLoadWhitelist(NSString *key) {
    id value = SBLoadPrefs()[key];
    return [value isKindOfClass:[NSArray class]] ? value : @[];
}
// 0xb48c
- (void)viewDidLoad {
    [super viewDidLoad];
    NSArray<NSString *> *saved = SBLoadWhitelist([self whitelistPreferenceKey]);
    self.selectedBundleIDs = [NSMutableSet setWithArray:saved];
    self.pinnedBundleIDs = [NSSet setWithArray:saved];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.title = @"自定义白名单";
    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.navigationItem.searchController = self.searchController;
    self.definesPresentationContext = YES;
}
// 0xb764 — re-read selection from disk on every appearance (pinned re-snapshotted too).
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSArray<NSString *> *saved = SBLoadWhitelist([self whitelistPreferenceKey]);
    self.selectedBundleIDs = [NSMutableSet setWithArray:saved];
    self.pinnedBundleIDs = [NSSet setWithArray:saved];
    [self reloadSpecifiers];
}
// 0xb84c — filter by name or bundleID, localized case-insensitive contains.
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = searchController.searchBar.text;
    if (query.length) {
        NSPredicate *predicate = [NSPredicate predicateWithBlock:
            ^BOOL(NSDictionary *app, NSDictionary *bindings) {
                return [app[@"name"] localizedCaseInsensitiveContainsString:query] ||
                       [app[@"bundleID"] localizedCaseInsensitiveContainsString:query];
            }];
        self.filteredApps = [self.allApps filteredArrayUsingPredicate:predicate];
    } else {
        self.filteredApps = self.allApps;
    }
    [self reloadSpecifiers];
}
// 0xba64 — one specifier per app, built in code (no plist). Cell class SBWhitelistCell
// via PSCellClassKey, getter/setter are whitelistValue:/setWhitelistValue:specifier:.
- (NSMutableArray *)specifiers {
    NSMutableArray *specifiers = [NSMutableArray array];
    for (NSDictionary *app in [self appsWithSelectedFirst:self.filteredApps]) {
        PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:app[@"name"]
                                                               target:self
                                                                  set:@selector(setWhitelistValue:specifier:)
                                                                  get:@selector(whitelistValue:)
                                                               detail:nil
                                                                 cell:6 /* PSSwitchCell，0xbbc0 mov w7,#6（高置信） */
                                                                 edit:nil];
        [specifier setProperty:app[@"bundleID"] forKey:@"bundleID"];
        [specifier setProperty:@NO forKey:@"default"];
        [specifier setProperty:[SBWhitelistCell class] forKey:PSCellClassKey];
        [specifiers addObject:specifier];
    }
    _specifiers = specifiers;
    return _specifiers;
}
// 0xbce0
- (NSNumber *)whitelistValue:(PSSpecifier *)specifier {
    return @([self.selectedBundleIDs containsObject:[specifier propertyForKey:@"bundleID"]]);
}
// 0xbd88 — toggle in set, persist whole set as array under whitelistPreferenceKey, notify.
- (void)setWhitelistValue:(NSNumber *)value specifier:(PSSpecifier *)specifier {
    NSString *bundleID = [specifier propertyForKey:@"bundleID"];
    if (value.boolValue) [self.selectedBundleIDs addObject:bundleID];
    else [self.selectedBundleIDs removeObject:bundleID];
    NSMutableDictionary *prefs = SBLoadMutablePrefs();
    prefs[[self whitelistPreferenceKey]] = [self.selectedBundleIDs allObjects];
    SBWritePrefsAndNotify(prefs);
}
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
