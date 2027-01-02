// 锁屏录屏 replayd 侧(com.lclrc.recordanywhere 机制,干净自写)。
// 已并入主 dylib(filter 加 Executables replayd);主 dylib 其余 ctor
// 在 replayd 全部早退(无 bundleID 门控的 5 个已加 processName 守卫),
// 守护进程里只跑本文件钩子。
// 开关 recordAnywhereEnabled 默认开:notify gate 1=显式关,其余=开;
// 关时全部走原实现。
#import <Foundation/Foundation.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>

static BOOL RROn(void) {
    static int token = -1;
    if (token == -1 &&
        notify_register_check("com.systembox.gate.recordAnywhereEnabled",
                              &token) != NOTIFY_STATUS_OK)
        token = -1;
    uint64_t state = 0;
    return !(token != -1 &&
             notify_get_state(token, &state) == NOTIFY_STATUS_OK && state == 1);
}
static BOOL RRInstall(Class cls, SEL sel, IMP imp, IMP *origOut) {
    if (!cls || !sel || !imp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == imp) return YES;
    if (origOut && !*origOut) *origOut = orig;
    if (class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) return YES;
    method_setImplementation(m, imp);
    return YES;
}
static IMP rrOrigSessionLockedWarning, rrOrigSetupLockNotifications;
static IMP rrOrigManagerLockedWarning, rrOrigCheckLocked;
static IMP rrOrigSetDeviceLocked, rrOrigDeviceLocked;
static void RRSessionLockedWarning(id self, SEL _cmd) {
    if (!RROn() && rrOrigSessionLockedWarning)
        ((void (*)(id, SEL))rrOrigSessionLockedWarning)(self, _cmd);
}
static __weak id rrManager;
static void RRSetupLockNotifications(id self, SEL _cmd) {
    rrManager = self;
    if (!RROn() && rrOrigSetupLockNotifications)
        ((void (*)(id, SEL))rrOrigSetupLockNotifications)(self, _cmd);
}
// 关开关时补跑锁屏通知注册:开启期间 setUp 被吞,关后同一 manager
// 否则永不收到锁屏通知、关了仍不拦录屏(审计实锤)。
static void RRPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                           const void *obj, CFDictionaryRef u) {
    static BOOL wasOn = YES;
    BOOL on = RROn();
    if (wasOn && !on && rrManager && rrOrigSetupLockNotifications)
        ((void (*)(id, SEL))rrOrigSetupLockNotifications)(
            rrManager, NSSelectorFromString(@"setUpDeviceLockNotifications"));
    wasOn = on;
}
static void RRManagerLockedWarning(id self, SEL _cmd) {
    if (!RROn() && rrOrigManagerLockedWarning)
        ((void (*)(id, SEL))rrOrigManagerLockedWarning)(self, _cmd);
}
static BOOL RRCheckLocked(id self, SEL _cmd) {
    if (RROn()) return NO;
    return rrOrigCheckLocked ? ((BOOL (*)(id, SEL))rrOrigCheckLocked)(self, _cmd) : NO;
}
static void RRSetDeviceLocked(id self, SEL _cmd, BOOL locked) {
    if (rrOrigSetDeviceLocked)
        ((void (*)(id, SEL, BOOL))rrOrigSetDeviceLocked)
            (self, _cmd, RROn() ? NO : locked);
}
static BOOL RRDeviceLocked(id self, SEL _cmd) {
    if (RROn()) return NO;
    return rrOrigDeviceLocked ? ((BOOL (*)(id, SEL))rrOrigDeviceLocked)(self, _cmd) : NO;
}
__attribute__((constructor)) static void RRInit(void) {
    if (![[NSProcessInfo processInfo].processName isEqualToString:@"replayd"]) return;
    @autoreleasepool {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            RRPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        Class session = objc_getClass("RPSystemRecordSession");
        if (session)
            RRInstall(session, NSSelectorFromString(@"handleDeviceLockedWarning"),
                      (IMP)RRSessionLockedWarning, &rrOrigSessionLockedWarning);
        Class manager = objc_getClass("RPRecordingManager");
        if (manager) {
            RRInstall(manager, NSSelectorFromString(@"setUpDeviceLockNotifications"),
                      (IMP)RRSetupLockNotifications, &rrOrigSetupLockNotifications);
            RRInstall(manager, NSSelectorFromString(@"handleDeviceLockedWarning"),
                      (IMP)RRManagerLockedWarning, &rrOrigManagerLockedWarning);
            RRInstall(manager, NSSelectorFromString(@"checkDeviceLockedRequirement"),
                      (IMP)RRCheckLocked, &rrOrigCheckLocked);
            RRInstall(manager, NSSelectorFromString(@"setDeviceLocked:"),
                      (IMP)RRSetDeviceLocked, &rrOrigSetDeviceLocked);
            RRInstall(manager, NSSelectorFromString(@"deviceLocked"),
                      (IMP)RRDeviceLocked, &rrOrigDeviceLocked);
        }
    }
}
