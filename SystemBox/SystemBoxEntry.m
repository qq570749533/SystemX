// SystemBoxEntry:拆分第一阶段各 dylib 自有入口。
// 编译时以 -DSBX_ROLE_<X> 区分角色;每个 dylib 只装自己那份功能,
// 同进程多 dylib(主+Apps、专用+Apps、Legacy+Apps)功能不重叠。
// 微信/TikTok 不走 MMGateInit 全量门控,只读单键 gate(防卡死)。
#import "MergedMore.h"
#import <UIKit/UIKit.h>

static void SBXSafe(void (*fn)(void)) {
    if (!fn) return;
    @try { fn(); } @catch (__unused NSException *e) {}
}

#if defined(SBX_ROLE_MAIN)
static void SBXInstallRole(void) {
    SBXSafe(MMInstallMergedMore);
    SBXSafe(MMInstallMore2);
    SBXSafe(MMInstallMore3);
    SBXSafe(MMInstallBatch1);
    SBXSafe(MMInstallBatch2);
    SBXSafe(MMInstallBatch3);
    SBXSafe(MMInstallBatch4);
    SBXSafe(MMInstallBatch5A);
    SBXSafe(MMInstallBatch5C);
    SBXSafe(MMInstallBatch5D);
    SBXSafe(MMInstallBatch5E);
    SBXSafe(MMInstallBatch5F);
    SBXSafe(MMInstallBatch5G);
    SBXSafe(MMInstallBatch5H);
    SBXSafe(MMInstallBatch5I);
}
#elif defined(SBX_ROLE_APPS)
static void SBXInstallRole(void) {
    if (SBXIsGuardedFamily()) return; // 微信/QQ/抖音族整批不装
    if ([[NSProcessInfo processInfo].processName
            isEqualToString:@"replayd"]) return;
    SBXSafe(MMInstallMergedMore);
    SBXSafe(MMInstallMore3);
    SBXSafe(MMInstallBatch1);
    SBXSafe(MMInstallBatch3);
    SBXSafe(MMInstallBatch5B);
    SBXSafe(MMInstallBatch5G);
}
#elif defined(SBX_ROLE_CAMERA)
static void SBXInstallRole(void) {
    SBXSafe(MMInstallMore2);
}
#elif defined(SBX_ROLE_PHOTOS)
static void SBXInstallRole(void) {
    SBXSafe(MMInstallMergedMore);
    SBXSafe(MMInstallMore3);
}
#elif defined(SBX_ROLE_LEGACY)
static void SBXInstallRole(void) {
    if (SBXIsGuardedFamily()) return;
    SBXSafe(MMInstallMergedMore);
    SBXSafe(MMInstallMore3);
    SBXSafe(MMInstallBatch3);
    SBXSafe(MMInstallBatch4);
    SBXSafe(MMInstallBatch5A);
    SBXSafe(MMInstallBatch5B);
    SBXSafe(MMInstallBatch5C);
    SBXSafe(MMInstallBatch5D);
    SBXSafe(MMInstallBatch5E);
    SBXSafe(MMInstallBatch5F);
}
#endif

#if defined(SBX_ROLE_WECHAT)
// 微信轻路径:ctor 只登记 DidFinishLaunching,启动完成后再异步装
// 静音五 C 函数 + WXNoInterrupt;开关热切换靠轻回调重读两单键 gate。
static BOOL sbxWeChatLaunched;
static void SBXInstallWeChatNow(void) {
    if (![MMBundleID() isEqualToString:@"com.tencent.xin"]) return;
    SBXSafe(MMInstallMore2);
    SBXSafe(MMInstallBatch5D);
}
static void SBXInstallWeChat(void) {
    if (![MMBundleID() isEqualToString:@"com.tencent.xin"]) return;
    if (sbxWeChatLaunched) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SBXInstallWeChatNow();
        });
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        sbxWeChatLaunched = YES;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            SBXInstallWeChatNow();
                        });
                    }];
    });
}
static void SBXWeChatPrefsChanged(CFNotificationCenterRef c, void *o,
                                  CFStringRef n, const void *obj,
                                  CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SBXInstallWeChat();
    });
}
__attribute__((constructor)) static void SBXEntryInit(void) {
    if (![MMBundleID() isEqualToString:@"com.tencent.xin"]) return;
    @autoreleasepool {
        SBXInstallWeChat();
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            SBXWeChatPrefsChanged,
            CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
#elif defined(SBX_ROLE_TIKTOK)
__attribute__((constructor)) static void SBXEntryInit(void) {
    if (![MMBundleID() isEqualToString:@"com.zhiliaoapp.musically"])
        return;
    @autoreleasepool { SBXSafe(MMInstallBatch5G); }
}
#else
__attribute__((constructor)) static void SBXEntryInit(void) {
#if defined(SBX_ROLE_APPS) || defined(SBX_ROLE_LEGACY)
    if (SBXIsGuardedFamily()) return;
    if ([[NSProcessInfo processInfo].processName
            isEqualToString:@"replayd"]) return;
#endif
    @autoreleasepool {
        SBXSetInstallCallback(SBXInstallRole);
        MMGateInit();
#if defined(SBX_ROLE_MAIN)
        // Batch2 私有类晚注册:保留原 0.5s×90 补装节奏
        SBXSafe(MMInstallBatch2Ctor);
#endif
        SBXInstallRole();
        // 私有类晚加载补装(各 install 幂等)
        for (NSNumber *delay in @[@0.5, @2.0, @5.0, @10.0]) {
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ SBXInstallRole(); });
        }
    }
}
#endif
