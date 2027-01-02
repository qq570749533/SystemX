// 临时绕过面容 CC 模块(照原包 PassByCC 1.0.2:CCUIToggleModule
// 子类,iconGlyph FaceID 图,selectedColor,isSelected/setSelected:
// 写状态)。原版状态存钥匙串 PassBy/NOPassBy;合并版写
// com.systembox 域 passByCCActive 并发 prefschanged,主 dylib
// SBLockScreenManager 钩子读 enabled&&active 才不清除认证断言。
// 设置开关 passByCCSEnabled 关时模块恒未选、点按不生效(恢复原生)。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface CCUIToggleModule : NSObject
- (UIImage *)iconGlyph;
- (UIImage *)selectedIconGlyph;
- (UIColor *)selectedColor;
- (BOOL)isSelected;
- (void)setSelected:(BOOL)selected;
@end

static BOOL SBXPassByBool(NSString *key) {
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
    Boolean exists = false;
    Boolean value = CFPreferencesGetAppBooleanValue(
        (__bridge CFStringRef)key, CFSTR("com.systembox"), &exists);
    return exists && value;
}
static void SBXPassBySetActive(BOOL active) {
    CFPreferencesSetAppValue(CFSTR("passByCCActive"),
        active ? kCFBooleanTrue : kCFBooleanFalse,
        CFSTR("com.systembox"));
    CFPreferencesAppSynchronize(CFSTR("com.systembox"));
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
- (UIColor *)selectedColor { return [UIColor systemBlueColor]; }
- (BOOL)isSelected {
    return SBXPassByBool(@"passByCCSEnabled") &&
           SBXPassByBool(@"passByCCActive");
}
- (void)setSelected:(BOOL)selected {
    if (!SBXPassByBool(@"passByCCSEnabled")) {
        SBXPassBySetActive(NO);
        return;
    }
    SBXPassBySetActive(selected);
}
@end
