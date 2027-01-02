#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <notify.h>
@interface CCUIToggleModule : NSObject
- (UIImage *)iconGlyph; - (UIColor *)selectedColor;
- (BOOL)isSelected; - (void)setSelected:(BOOL)s;
@end
@interface SBXCCRespringBundleModule : CCUIToggleModule @end
@implementation SBXCCRespringBundleModule
- (UIImage *)iconGlyph { return [UIImage systemImageNamed:@"power"]; }
- (UIColor *)selectedColor { return [UIColor systemBlueColor]; }
- (BOOL)isSelected { return NO; }
- (void)setSelected:(BOOL)s { notify_post("com.systembox.ccrespring.show"); }
@end
