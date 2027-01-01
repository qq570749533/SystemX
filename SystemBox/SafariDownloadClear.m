#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>

// 系统军刀开关门控:读 com.wkk.systembox 域 safariDownloadClearEnabled,通知更新
static BOOL SBXFeatureEnabled = YES; // 原版无开关常开:只有显式关才关
static void SDCRetryInstall(NSInteger attempt);
static void SBXFeatureReload(void) {
    // 1) jbroot 偏好文件直读为准(PhotoX/内部存储已证明沙盒可读)
    NSString *plistPath = @"/var/mobile/Library/Preferences/com.wkk.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    [paths addObject:[@"/var/jb" stringByAppendingString:plistPath]];
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [paths addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry]
            stringByAppendingString:plistPath]];
    }
    [paths addObject:plistPath];
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        id v = [d isKindOfClass:[NSDictionary class]] ? d[@"safariDownloadClearEnabled"] : nil;
        if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]]) {
            SBXFeatureEnabled = [v boolValue];
            return;
        }
        if (d) { SBXFeatureEnabled = YES; return; } // 文件可读缺键按原版常开
    }
    // 2) 文件读不到才看 notify gate:1=显式关,2/0/失败=开
    static int gateToken = -1;
    if (gateToken == -1 &&
            notify_register_check("com.wkk.systembox.gate.safariDownloadClearEnabled", &gateToken) != NOTIFY_STATUS_OK)
            gateToken = -1;
    uint64_t gateState = 0;
    if (gateToken != -1 &&
        notify_get_state(gateToken, &gateState) == NOTIFY_STATUS_OK && gateState) {
        SBXFeatureEnabled = gateState != 1;
        return;
    }
    SBXFeatureEnabled = YES;
}
static void SBXFeaturePrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    SBXFeatureReload();
    // 只读域竞态:通知到达时 cfprefsd 可能还没落盘,延迟重读一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        SBXFeatureReload();
        SDCRetryInstall(0); // 开关后开/类晚加载时补装
    });
}
static void SBXFeatureReloadIfStale(void) {
    static NSTimeInterval last = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - last < 1.0) return;
    last = now;
    SBXFeatureReload();
}
static void SBXFeatureWatch(void) {
    SBXFeatureReload();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        SBXFeaturePrefsChanged, CFSTR("com.wkk.systembox.prefschanged"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}


// Safari 下载清除 1.5
// 左滑删除:删对应下载文件。点清除:删全部下载文件 + 原生清除列表。
// (1.2-1.4 删整个下载文件夹的尝试已去除:iCloud 文件夹本身删不掉,用户定版就这样)

static id SDCCall(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSURL *SDCDownloadFileURL(id download) {
    static SEL urlSels[3], pathSels[2];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        urlSels[0] = NSSelectorFromString(@"completedFileURL");
        urlSels[1] = NSSelectorFromString(@"fileURL");
        urlSels[2] = NSSelectorFromString(@"destinationURL");
        // 不用通用 url/path:猜错对象会删错文件(审计实锤)
        pathSels[0] = NSSelectorFromString(@"fileDownloadPath");
        pathSels[1] = NSSelectorFromString(@"downloadPath");
    });
    for (int i = 0; i < 3; i++) {
        id url = SDCCall(download, urlSels[i]);
        if ([url isKindOfClass:[NSURL class]] && [(NSURL *)url isFileURL]) return url;
    }
    for (int i = 0; i < 2; i++) {
        id path = SDCCall(download, pathSels[i]);
        if ([path isKindOfClass:[NSString class]] && [(NSString *)path length])
            return [NSURL fileURLWithPath:path];
    }
    return nil;
}

static void SDCDeleteDownloadFile(id download) {
    @try {
        NSURL *url = SDCDownloadFileURL(download);
        if (url) {
            BOOL scoped = [url startAccessingSecurityScopedResource];
            [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
            if (scoped) [url stopAccessingSecurityScopedResource];
        }
        if ([download respondsToSelector:@selector(removeFromDisk)])
            ((BOOL (*)(id, SEL))objc_msgSend)(download, @selector(removeFromDisk));
        if ([download respondsToSelector:@selector(removeDataAndPlaceholderFromDisk)])
            ((void (*)(id, SEL))objc_msgSend)(download, @selector(removeDataAndPlaceholderFromDisk));
    } @catch (__unused NSException *e) {}
}

// 不猜 ivar 名:遍历所有 NSArray ivar,元素能给出文件 URL 的那个就是下载列表
static NSArray *SDCDownloads(id vc) {
    @try {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList([vc class], &count);
        NSArray *best = nil;
        for (unsigned int i = 0; i < count; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@') continue;
            id val = object_getIvar(vc, ivars[i]);
            if (![val isKindOfClass:[NSArray class]] || ![val count]) continue;
            // 只认元素能给出确证文件 URL 的数组;猜第一个非空数组
            // 会把别的列表当下载列表删错文件。
            if (SDCDownloadFileURL([val firstObject])) { best = [val copy]; break; }
        }
        if (ivars) free(ivars);
        if (best) return best;
        static SEL listSels[2];
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            listSels[0] = NSSelectorFromString(@"downloads");
            listSels[1] = NSSelectorFromString(@"downloadItems");
        });
        for (int i = 0; i < 2; i++) {
            id arr = SDCCall(vc, listSels[i]);
            if ([arr isKindOfClass:[NSArray class]] && [arr count] &&
                SDCDownloadFileURL([arr firstObject]))
                return [arr copy];
        }
    } @catch (__unused NSException *e) {}
    return @[];
}

static dispatch_queue_t SDCQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    });
    return queue;
}

// 后台删文件,不卡界面
static void SDCDeleteAllFiles(NSArray *downloads) {
    if (!SBXFeatureEnabled || !downloads.count) return;
    dispatch_async(SDCQueue(), ^{
        for (id download in downloads) SDCDeleteDownloadFile(download);
    });
}

// 清除按钮接管:保存原 target/action,先抓列表,执行原清除,再删全部文件
static const void *kOrigTarget = &kOrigTarget;
static const void *kOrigAction = &kOrigAction;
static void SDCClearTapped(id self, SEL _cmd, id sender) {
    NSArray *downloads = SDCDownloads(self);
    id target = objc_getAssociatedObject(self, kOrigTarget);
    NSString *actionName = objc_getAssociatedObject(self, kOrigAction);
    if (target && actionName) {
        SEL action = NSSelectorFromString(actionName);
        if ([target respondsToSelector:action])
            ((void (*)(id, SEL, id))objc_msgSend)(target, action, sender);
    }
    SDCDeleteAllFiles(downloads);
}

static void (*orig_viewWillAppear)(id, SEL, BOOL);
static void hook_viewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_viewWillAppear) orig_viewWillAppear(self, _cmd, animated);
    @try {
        SBXFeatureReloadIfStale();
        if (!SBXFeatureEnabled) return;
        UIBarButtonItem *btn = [(UIViewController *)self navigationItem].rightBarButtonItem;
        if (btn && btn.action != @selector(sdc_clearTapped:)) {
            if (btn.target && btn.action) {
                objc_setAssociatedObject(self, kOrigTarget, btn.target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(self, kOrigAction, NSStringFromSelector(btn.action), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            btn.target = self;
            btn.action = @selector(sdc_clearTapped:);
            btn.enabled = YES;
        }
    } @catch (__unused NSException *e) {}
}

static void (*orig_clearAll)(id, SEL);
static void hook_clearAll(id self, SEL _cmd) {
    SBXFeatureReloadIfStale();
    NSArray *downloads = SDCDownloads(self);
    if (orig_clearAll) orig_clearAll(self, _cmd);
    SDCDeleteAllFiles(downloads);
}

// 正确顺序:tableView, style, indexPath(1.0 写反闪退)
static void (*orig_commit)(id, SEL, id, long long, id);
static void hook_commit(id self, SEL _cmd, id tableView, long long style, id indexPath) {
    @try {
        SBXFeatureReloadIfStale();
        if (SBXFeatureEnabled && style == UITableViewCellEditingStyleDelete) {
            NSArray *downloads = SDCDownloads(self);
            NSInteger row = [(NSIndexPath *)indexPath row];
            if (row >= 0 && row < (NSInteger)downloads.count) {
                id download = downloads[row];
                dispatch_async(SDCQueue(), ^{ SDCDeleteDownloadFile(download); });
            }
        }
    } @catch (__unused NSException *e) {}
    if (orig_commit) orig_commit(self, _cmd, tableView, style, indexPath);
}

// 安全 swizzle:继承方法只在目标类加垫层,不污染 UIViewController 等父类
static BOOL SDCSwizzle(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    if (!cls || !sel || !newImp || !origOut) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == newImp) return YES; // 已装,不覆盖 orig
    unsigned int count = 0;
    Method *own = class_copyMethodList(cls, &count);
    BOOL isOwn = NO;
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(own[i]) == sel) { isOwn = YES; break; }
    if (own) free(own);
    *origOut = orig;
    if (isOwn) {
        method_setImplementation(m, newImp);
        return method_getImplementation(m) == newImp;
    }
    const char *types = method_getTypeEncoding(m);
    return types && class_addMethod(cls, sel, newImp, types);
}
static BOOL SDCInstallHooks(void) {
    static BOOL installed = NO;
    if (installed) return YES;
    Class cls = NSClassFromString(@"DownloadsViewController");
    if (!cls) return NO;
    if (![cls instancesRespondToSelector:@selector(sdc_clearTapped:)])
        class_addMethod(cls, @selector(sdc_clearTapped:), (IMP)SDCClearTapped, "v@:@");
    BOOL ok0 = SDCSwizzle(cls, @selector(viewWillAppear:),
                          (IMP)hook_viewWillAppear, (IMP *)&orig_viewWillAppear);
    BOOL ok1 = SDCSwizzle(cls, @selector(_clearAllDownloads),
                          (IMP)hook_clearAll, (IMP *)&orig_clearAll);
    BOOL ok2 = SDCSwizzle(cls, @selector(tableView:commitEditingStyle:forRowAtIndexPath:),
                          (IMP)hook_commit, (IMP *)&orig_commit);
    installed = ok0 && ok1 && ok2; // 三方法齐全才算装好,否则继续补装
    return installed;
}
static void SDCRetryInstall(NSInteger attempt) {
    if (SDCInstallHooks() || attempt >= 120) return; // 下载面板类可能很晚才加载,重试约60秒
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ SDCRetryInstall(attempt + 1); });
}
__attribute__((constructor)) static void SDCInit(void) {
    @autoreleasepool {
        if (![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.mobilesafari"]) return;
        SBXFeatureWatch();
        // 类晚加载时补装,旧版 ctor 取不到类直接 return 永久失效
        dispatch_async(dispatch_get_main_queue(), ^{ SDCRetryInstall(0); });
    }
}
