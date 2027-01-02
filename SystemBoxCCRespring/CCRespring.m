#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
@interface CCUIToggleModule : NSObject
- (UIImage *)iconGlyph; - (UIColor *)selectedColor;
- (BOOL)isSelected; - (void)setSelected:(BOOL)s;
@end
// 电源菜单磁贴(照原版 CCRespring):点按发通知由主 dylib 弹
// 菜单面板,长按展开 contentViewController(主 dylib 动态
// 菜单 VC 类 SBXCCRespringMenuViewController,populateActions
// 建注销/重启/关机/安全模式/软重启/重启用户空间+休眠项)。
@interface SBXCCRespringBundleModule : CCUIToggleModule
@end
@implementation SBXCCRespringBundleModule
- (UIImage *)iconGlyph { return [UIImage systemImageNamed:@"power"]; }
- (UIImage *)selectedIconGlyph { return nil; }
- (UIColor *)selectedColor { return [UIColor systemBlueColor]; }
- (BOOL)isSelected { return NO; }
- (BOOL)expandOnTap { return NO; }
- (void)setSelected:(BOOL)s {
    (void)s;
    notify_post("com.systembox.ccrespring.show");
}
- (id)contentViewController {
    id vc = objc_getAssociatedObject(self, _cmd);
    if (vc) return vc;
    Class cls = objc_getClass("SBXCCRespringMenuViewController");
    if (!cls) return nil;
    vc = [[cls alloc] init];
    SEL setModuleSel = NSSelectorFromString(@"setModule:");
    if ([vc respondsToSelector:setModuleSel])
        ((void (*)(id, SEL, id))objc_msgSend)(vc, setModuleSel, self);
    objc_setAssociatedObject(self, _cmd, vc,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return vc;
}
@end
