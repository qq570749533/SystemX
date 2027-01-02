// 临时绕过面容 CC 模块(照原包 PassByCC 1.0.2:CCUIToggleModule
// 子类,FaceID 图标,selectedColor 原版 systemRed,isSelected/
// setSelected: 写状态)。原版状态存钥匙串 PassBy/NOPassBy,模块
// 与 passby.dylib 同读;合并版状态 passByCCActive 必须同时写
// jbroot 偏好文件+CFPreferences 域+notify gate 三处:只写域时
// 设置页下次写偏好会把域里 active prune 掉(CI #210 无效根因),
// 主 dylib gate 字典显式值优先也读不到。点亮时一并开设置开关
// passByCCSEnabled(原版无设置、模块单独控制),灭掉只关 active。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <notify.h>

@interface CCUIToggleModule : NSObject
- (UIImage *)iconGlyph;
- (UIImage *)selectedIconGlyph;
- (UIColor *)selectedColor;
- (BOOL)isSelected;
- (void)setSelected:(BOOL)selected;
@end

// jbroot 偏好文件路径:由本 bundle 路径推导 .jbroot- 前缀,
// 与主 dylib/设置页同一文件;推导失败退 /var/jb 与裸路径。
static NSArray<NSString *> *SBXPassByPrefsPaths(void) {
    NSMutableArray *paths = [NSMutableArray array];
    NSString *bundlePath = [NSBundle bundleForClass:
        NSClassFromString(@"SBXPassByCCModule")].bundlePath ?: @"";
    NSRange marker = [bundlePath rangeOfString:@"/.jbroot-"];
    if (marker.location != NSNotFound) {
        NSRange slash = [bundlePath rangeOfString:@"/" options:0
            range:NSMakeRange(marker.location + 1,
                              bundlePath.length - marker.location - 1)];
        if (slash.location != NSNotFound)
            [paths addObject:[[bundlePath substringToIndex:slash.location]
                stringByAppendingString:
                    @"/var/mobile/Library/Preferences/com.systembox.plist"]];
    }
    [paths addObject:@"/var/jb/var/mobile/Library/Preferences/com.systembox.plist"];
    [paths addObject:@"/var/mobile/Library/Preferences/com.systembox.plist"];
    return paths;
}
static BOOL SBXPassByBool(NSString *key) {
    for (NSString *path in SBXPassByPrefsPaths()) {
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:path];
        id v = dict[key];
        if ([v isKindOfClass:[NSNumber class]] ||
            [v isKindOfClass:[NSString class]])
            return [v boolValue];
    }
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    Boolean exists = false;
    Boolean value = CFPreferencesGetAppBooleanValue(
        (__bridge CFStringRef)key, CFSTR("com.systembox"), &exists);
    return exists && value;
}
static void SBXPassBySetActive(BOOL active) {
    // 文件:合并现有字典只改两键,原子写回每个可写路径首个成功即止
    for (NSString *path in SBXPassByPrefsPaths()) {
        NSMutableDictionary *dict = [[NSDictionary
            dictionaryWithContentsOfFile:path] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        dict[@"passByCCActive"] = @(active);
        if (active) dict[@"passByCCSEnabled"] = @YES;
        [[NSFileManager defaultManager]
            createDirectoryAtPath:[path stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:nil error:nil];
        if ([dict writeToFile:path atomically:YES]) break;
    }
    // 域
    CFPreferencesSetAppValue(CFSTR("passByCCActive"),
        active ? kCFBooleanTrue : kCFBooleanFalse, CFSTR("com.systembox"));
    if (active)
        CFPreferencesSetAppValue(CFSTR("passByCCSEnabled"),
            kCFBooleanTrue, CFSTR("com.systembox"));
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    // notify gate 单键 state(1=关/2=开),token 静态持有
    static int activeToken = -1, enabledToken = -1;
    if (activeToken == -1)
        notify_register_check("com.systembox.gate.passByCCActive", &activeToken);
    if (activeToken != -1) {
        notify_set_state(activeToken, active ? 2 : 1);
        notify_post("com.systembox.gate.passByCCActive");
    }
    if (active) {
        if (enabledToken == -1)
            notify_register_check("com.systembox.gate.passByCCSEnabled", &enabledToken);
        if (enabledToken != -1) {
            notify_set_state(enabledToken, 2);
            notify_post("com.systembox.gate.passByCCSEnabled");
        }
    }
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.systembox.prefschanged"), NULL, NULL, true);
}

@interface SBXPassByCCModule : CCUIToggleModule
@end

@implementation SBXPassByCCModule
- (UIImage *)iconGlyph {
    UIImage *image = [UIImage systemImageNamed:@"faceid"];
    if (image) return image;
    return [UIImage imageNamed:@"Icon"
                      inBundle:[NSBundle bundleForClass:[self class]]
 compatibleWithTraitCollection:nil];
}
- (UIImage *)selectedIconGlyph { return [self iconGlyph]; }
- (UIColor *)selectedColor { return [UIColor systemRedColor]; } // 原版红
- (BOOL)isSelected { return SBXPassByBool(@"passByCCActive"); }
- (void)setSelected:(BOOL)selected { SBXPassBySetActive(selected); }
@end
