// 系统军刀并入十项(机制逆向自用户提供的十个原包,干净自写):
// App Store 去广告 / 分享菜单去投送联系人 / 电池详细统计 / 文件仅浏览页 /
// 光标丝滑 / 隐藏更新与抹掉入口 / 锁屏录屏(SpringBoard 鉴权侧)。
// 双指展开清角标 / 相机镜头锁定 / 闹钟搜索在 MergedTen2.m,
// replayd 侧在独立小 dylib RecordReplay.m。
// 十项原版均无开关常开:此处各加开关默认开,缺键/读不到=开,显式关才关。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <string.h>
#import <mach-o/dyld.h>
#import <stdint.h>

#pragma mark - 门控(文件直读为准,notify gate 兜底)
static NSArray<NSString *> *MTKeys(void) {
    return @[@"appStoreAdEnabled", @"noCShareEnabled", @"batmanEnabled",
             @"filesBrowsingOnlyEnabled", @"silkCursorEnabled",
             @"lensLockEnabled", @"alarmSearchEnabled", @"hideUpdateEraseEnabled",
             @"recordAnywhereEnabled"];
}
static NSDictionary<NSString *, NSNumber *> *mtGateCache;
static void MTReloadGates(void) {
    // 不可变快照整体替换:URLSession 等任意队列读 MTOn 不与写竞态
    NSMutableDictionary<NSString *, NSNumber *> *cache =
        [NSMutableDictionary dictionary];
    NSString *plistPath = @"/var/mobile/Library/Preferences/com.systembox.plist";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    [paths addObject:[@"/var/jb" stringByAppendingString:plistPath]];
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:@"/var/containers/Bundle/Application" error:nil]) {
        if (![entry hasPrefix:@".jbroot-"]) continue;
        [paths addObject:[[@"/var/containers/Bundle/Application"
            stringByAppendingPathComponent:entry] stringByAppendingString:plistPath]];
    }
    [paths addObject:plistPath];
    NSDictionary *dict = nil;
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([d isKindOfClass:[NSDictionary class]]) { dict = d; break; }
    }
    for (NSString *key in MTKeys()) {
        id v = dict ? dict[key] : nil;
        if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]]) {
            cache[key] = @([v boolValue]);
            continue;
        }
        // 文件可读但缺键时也不能直接默认开:残留旧 plist 缺键会吞
        // 设置页显式关,须先查单键 notify gate(同 MergedMore 修法)。
        static NSMutableDictionary<NSString *, NSNumber *> *tokens;
        if (!tokens) tokens = [NSMutableDictionary dictionary];
        int token = tokens[key] ? tokens[key].intValue : -1;
        if (token == -1) {
            NSString *name = [@"com.systembox.gate." stringByAppendingString:key];
            if (notify_register_check(name.UTF8String, &token) != NOTIFY_STATUS_OK)
                token = -1;
            if (token != -1) tokens[key] = @(token); // 注册失败不缓存,下次重试
        }
        uint64_t state = 0;
        BOOL explicitOff = token != -1 &&
            notify_get_state(token, &state) == NOTIFY_STATUS_OK && state == 1;
        cache[key] = @(!explicitOff);
    }
    mtGateCache = [cache copy];
}
static BOOL MTOn(NSString *key) {
    NSNumber *v = mtGateCache[key];
    return v ? v.boolValue : YES;
}
static void MTInstallAll(void);
static void MTPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n,
                           const void *obj, CFDictionaryRef u) {
    MTReloadGates();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ MTReloadGates(); MTInstallAll(); });
}

#pragma mark - swizzle 小工具(own 换、继承 addMethod,不碰父类)
static BOOL MTInstall(Class cls, SEL sel, IMP imp, IMP *origOut) {
    if (!cls || !sel || !imp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == imp) return YES; // 已装:orig 不能写成 replacement 自身,会自递归
    if (origOut && !*origOut) *origOut = orig;
    if (class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) return YES;
    method_setImplementation(m, imp);
    return YES;
}
static BOOL MTInstallClassMethod(Class cls, SEL sel, IMP imp, IMP *origOut) {
    return MTInstall(object_getClass(cls), sel, imp, origOut);
}
static id MTCall(id obj, SEL sel) {
    return (obj && [obj respondsToSelector:sel])
        ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}

#pragma mark - App Store 去广告(com.zero.appstoread 机制)
static char mtKeyTaskBuffer, mtKeyTaskTarget, mtKeyXPCBlocked;
static NSMutableDictionary<NSString *, NSValue *> *mtDelegateOrigs;
static NSMutableSet<NSString *> *mtDelegateProbed;
static NSLock *mtDelegateLock;

static NSData *MTStripAdsResult(NSData *data) {
    if (data.length < 64) return data;
    NSData *needle = [@"\"ads-result\"" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *out = [data mutableCopy];
    NSUInteger searchFrom = 0;
    while (searchFrom < out.length) {
        NSRange found = [out rangeOfData:needle options:0
                                   range:NSMakeRange(searchFrom, out.length - searchFrom)];
        if (found.location == NSNotFound) break;
        const uint8_t *bytes = out.bytes;
        NSUInteger i = found.location + found.length;
        while (i < out.length && (bytes[i] == ' ' || bytes[i] == '\t' ||
               bytes[i] == '\n' || bytes[i] == '\r')) i++;
        if (i >= out.length || bytes[i] != ':') { searchFrom = found.location + 1; continue; }
        i++;
        while (i < out.length && (bytes[i] == ' ' || bytes[i] == '\t' ||
               bytes[i] == '\n' || bytes[i] == '\r')) i++;
        if (i >= out.length || bytes[i] != '{') { searchFrom = found.location + 1; continue; }
        NSInteger depth = 0; BOOL inString = NO, escaped = NO; NSUInteger end = NSNotFound;
        for (NSUInteger j = i; j < out.length; j++) {
            uint8_t ch = bytes[j];
            if (inString) {
                if (escaped) escaped = NO;
                else if (ch == '\\') escaped = YES;
                else if (ch == '"') inString = NO;
                continue;
            }
            if (ch == '"') inString = YES;
            else if (ch == '{') depth++;
            else if (ch == '}' && --depth == 0) { end = j; break; }
        }
        if (end == NSNotFound) break;
        NSData *empty = [@"{\"data\":[]}" dataUsingEncoding:NSUTF8StringEncoding];
        [out replaceBytesInRange:NSMakeRange(i, end - i + 1) withBytes:empty.bytes length:empty.length];
        searchFrom = i + empty.length;
    }
    return out;
}
static NSURLRequest *MTRewriteRequest(NSURLRequest *request) {
    NSString *urlString = request.URL.absoluteString;
    if (![urlString containsString:@"amp-api"]) return request;
    NSURLComponents *components = [NSURLComponents componentsWithURL:request.URL
                                             resolvingAgainstBaseURL:NO];
    if (!components.queryItems.count) return request;
    NSMutableArray<NSURLQueryItem *> *kept = [NSMutableArray array];
    BOOL removed = NO;
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"limit[ads-result]"]) { removed = YES; continue; }
        [kept addObject:item];
    }
    if (!removed) return request;
    components.queryItems = kept.count ? kept : nil;
    NSURL *newURL = components.URL;
    if (!newURL) return request;
    NSMutableURLRequest *copy = [request mutableCopy];
    copy.URL = newURL;
    return copy;
}
static IMP MTDelegateOrig(id object, SEL sel) {
    // orig 按实现类(owner)存,子类实例须沿父类链找,否则吞数据致商店空白
    [mtDelegateLock lock];
    IMP imp = NULL;
    for (Class cls = [object class];
         cls && cls != [NSObject class] && !imp;
         cls = class_getSuperclass(cls)) {
        NSString *key = [NSString stringWithFormat:@"%@|%@",
                         NSStringFromClass(cls), NSStringFromSelector(sel)];
        imp = mtDelegateOrigs[key].pointerValue;
    }
    [mtDelegateLock unlock];
    return imp;
}
static void MTDelegateDidReceiveResponse(id self, SEL _cmd, NSURLSession *session,
        NSURLSessionDataTask *task, NSURLResponse *response,
        void (^handler)(NSURLSessionResponseDisposition)) {
    IMP orig = MTDelegateOrig(self, _cmd);
    BOOL target = MTOn(@"appStoreAdEnabled") &&
        [response.URL.absoluteString containsString:@"amp-api"];
    objc_setAssociatedObject(task, &mtKeyTaskTarget, @(target),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &mtKeyTaskBuffer, [NSMutableData data],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (orig) ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *,
                          NSURLResponse *, void (^)(NSURLSessionResponseDisposition)))orig)
        (self, _cmd, session, task, response, handler);
    else if (handler) handler(NSURLSessionResponseAllow);
}
static void MTDelegateDidReceiveData(id self, SEL _cmd, NSURLSession *session,
        NSURLSessionDataTask *task, NSData *data) {
    IMP orig = MTDelegateOrig(self, _cmd);
    BOOL target = [objc_getAssociatedObject(task, &mtKeyTaskTarget) boolValue] &&
                  MTOn(@"appStoreAdEnabled");
    NSMutableData *buffer = objc_getAssociatedObject(task, &mtKeyTaskBuffer);
    if (target && [buffer isKindOfClass:[NSMutableData class]]) {
        if (buffer.length + data.length >= 4000000) {
            // 超上限不截断:已缓冲+当前一并回放,之后转直通
            [buffer appendData:data];
            if (orig) ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))orig)
                (self, @selector(URLSession:dataTask:didReceiveData:), session, task, buffer);
            objc_setAssociatedObject(task, &mtKeyTaskTarget, @NO,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(task, &mtKeyTaskBuffer, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        [buffer appendData:data];
        return;
    }
    // 请求中途关开关:先回放已缓冲数据再直通,防 JSON 乱序/截断
    if ([buffer isKindOfClass:[NSMutableData class]] && buffer.length && orig)
        ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))orig)
            (self, @selector(URLSession:dataTask:didReceiveData:), session, task, buffer);
    objc_setAssociatedObject(task, &mtKeyTaskTarget, @NO,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &mtKeyTaskBuffer, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (orig) ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))orig)
        (self, _cmd, session, task, data);
}
static void MTDelegateDidComplete(id self, SEL _cmd, NSURLSession *session,
        NSURLSessionTask *task, NSError *error) {
    IMP orig = MTDelegateOrig(self, _cmd);
    BOOL target = [objc_getAssociatedObject(task, &mtKeyTaskTarget) boolValue];
    NSMutableData *buffer = objc_getAssociatedObject(task, &mtKeyTaskBuffer);
    if (target && buffer.length) {
        NSData *payload = error ? (NSData *)buffer : MTStripAdsResult(buffer);
        IMP dataOrig = MTDelegateOrig(self,
            @selector(URLSession:dataTask:didReceiveData:));
        if (dataOrig) ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))dataOrig)
            (self, @selector(URLSession:dataTask:didReceiveData:),
             session, (NSURLSessionDataTask *)task, payload);
    }
    objc_setAssociatedObject(task, &mtKeyTaskTarget, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &mtKeyTaskBuffer, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (orig) ((void (*)(id, SEL, NSURLSession *, NSURLSessionTask *, NSError *))orig)
        (self, _cmd, session, task, error);
}
static BOOL MTHookDelegateClass(Class cls) {
    if (!cls || cls == [NSObject class]) return NO;
    struct { SEL sel; IMP imp; } hooks[] = {
        {@selector(URLSession:dataTask:didReceiveResponse:completionHandler:),
         (IMP)MTDelegateDidReceiveResponse},
        {@selector(URLSession:dataTask:didReceiveData:), (IMP)MTDelegateDidReceiveData},
        {@selector(URLSession:task:didCompleteWithError:), (IMP)MTDelegateDidComplete},
    };
    BOOL any = NO;
    for (int i = 0; i < 3; i++) {
        // 找真正实现该方法的类(沿父类链,排除 NSObject)
        Class owner = cls;
        while (owner && owner != [NSObject class]) {
            unsigned int count = 0;
            Method *list = class_copyMethodList(owner, &count);
            BOOL own = NO;
            for (unsigned int j = 0; j < count; j++)
                if (method_getName(list[j]) == hooks[i].sel) { own = YES; break; }
            free(list);
            if (own) break;
            owner = class_getSuperclass(owner);
        }
        if (!owner || owner == [NSObject class]) continue;
        NSString *key = [NSString stringWithFormat:@"%@|%@",
                         NSStringFromClass(owner), NSStringFromSelector(hooks[i].sel)];
        [mtDelegateLock lock];
        BOOL already = mtDelegateOrigs[key] != nil;
        // 父子类同装同 selector 会 orig 链递归爆栈:已装类的祖先/
        // 子类不再装,子类实例沿链找 orig 已覆盖。
        if (!already) {
            for (NSString *existingKey in mtDelegateOrigs) {
                NSArray<NSString *> *parts =
                    [existingKey componentsSeparatedByString:@"|"];
                if (parts.count != 2 ||
                    ![parts[1] isEqualToString:
                        NSStringFromSelector(hooks[i].sel)]) continue;
                Class existing = NSClassFromString(parts[0]);
                if (existing &&
                    ([existing isSubclassOfClass:owner] ||
                     [owner isSubclassOfClass:existing])) {
                    already = YES;
                    break;
                }
            }
        }
        [mtDelegateLock unlock];
        if (already) { any = YES; continue; }
        IMP orig = NULL;
        if (MTInstall(owner, hooks[i].sel, hooks[i].imp, &orig) && orig) {
            [mtDelegateLock lock];
            mtDelegateOrigs[key] = [NSValue valueWithPointer:orig];
            [mtDelegateLock unlock];
            any = YES;
        }
    }
    return any;
}
static void MTProbeDelegate(id delegate) {
    if (!delegate || !MTOn(@"appStoreAdEnabled")) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mtDelegateOrigs = [NSMutableDictionary dictionary];
        mtDelegateProbed = [NSMutableSet set];
        mtDelegateLock = [[NSLock alloc] init];
    });
    NSString *name = NSStringFromClass([delegate class]);
    [mtDelegateLock lock];
    BOOL probed = [mtDelegateProbed containsObject:name];
    if (!probed && mtDelegateProbed.count < 24) [mtDelegateProbed addObject:name];
    [mtDelegateLock unlock];
    if (probed) return;
    if (MTHookDelegateClass([delegate class])) return;
    // ivar 启发式:第一个响应 delegate selector 的对象 ivar
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([delegate class], &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *type = ivar_getTypeEncoding(ivars[i]);
        if (!type || type[0] != '@') continue;
        id value = object_getIvar(delegate, ivars[i]);
        if (!value || value == delegate) continue;
        if ([value respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)] ||
            [value respondsToSelector:@selector(URLSession:task:didCompleteWithError:)]) {
            if (MTHookDelegateClass([value class])) break;
        }
    }
    free(ivars);
}
static IMP mtOrigSessionWithConfig, mtOrigSessionDelegate;
static IMP mtOrigDataTask, mtOrigDataTaskHandler;
static id MTSessionWithConfig(id self, SEL _cmd, id config, id delegate, id queue) {
    id session = ((id (*)(id, SEL, id, id, id))mtOrigSessionWithConfig)
        (self, _cmd, config, delegate, queue);
    MTProbeDelegate(delegate);
    return session;
}
static id MTSessionDelegate(id self, SEL _cmd) {
    id delegate = ((id (*)(id, SEL))mtOrigSessionDelegate)(self, _cmd);
    MTProbeDelegate(delegate);
    return delegate;
}
static id MTDataTask(id self, SEL _cmd, NSURLRequest *request) {
    MTProbeDelegate(MTCall(self, @selector(delegate)));
    NSURLRequest *r = MTOn(@"appStoreAdEnabled") ? MTRewriteRequest(request) : request;
    return ((id (*)(id, SEL, NSURLRequest *))mtOrigDataTask)(self, _cmd, r);
}
static id MTDataTaskHandler(id self, SEL _cmd, NSURLRequest *request, id handler) {
    MTProbeDelegate(MTCall(self, @selector(delegate)));
    NSURLRequest *r = MTOn(@"appStoreAdEnabled") ? MTRewriteRequest(request) : request;
    return ((id (*)(id, SEL, NSURLRequest *, id))mtOrigDataTaskHandler)(self, _cmd, r, handler);
}
static IMP mtOrigXPCInitMach, mtOrigXPCInitService, mtOrigXPCResume;
static void MTNoteXPC(id connection, NSString *name) {
    if (connection && name &&
        ([name containsString:@"promotedcontent.pcinterface"] ||
         [name containsString:@"adprivacyd"]))
        objc_setAssociatedObject(connection, &mtKeyXPCBlocked, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static id MTXPCInitMach(id self, SEL _cmd, NSString *name, NSUInteger options) {
    id c = ((id (*)(id, SEL, NSString *, NSUInteger))mtOrigXPCInitMach)
        (self, _cmd, name, options);
    MTNoteXPC(c, name);
    return c;
}
static id MTXPCInitService(id self, SEL _cmd, NSString *name) {
    id c = ((id (*)(id, SEL, NSString *))mtOrigXPCInitService)(self, _cmd, name);
    MTNoteXPC(c, name);
    return c;
}
static void MTXPCResume(id self, SEL _cmd) {
    if (MTOn(@"appStoreAdEnabled") &&
        [objc_getAssociatedObject(self, &mtKeyXPCBlocked) boolValue]) return;
    ((void (*)(id, SEL))mtOrigXPCResume)(self, _cmd);
}
static BOOL mtAppStoreInstalled;
static void MTInstallAppStore(void) {
    if (mtAppStoreInstalled) return;
    mtAppStoreInstalled = YES;
    MTInstallClassMethod([NSURLSession class],
        @selector(sessionWithConfiguration:delegate:delegateQueue:),
        (IMP)MTSessionWithConfig, &mtOrigSessionWithConfig);
    MTInstall([NSURLSession class], @selector(delegate),
              (IMP)MTSessionDelegate, &mtOrigSessionDelegate);
    MTInstall([NSURLSession class], @selector(dataTaskWithRequest:),
              (IMP)MTDataTask, &mtOrigDataTask);
    MTInstall([NSURLSession class], @selector(dataTaskWithRequest:completionHandler:),
              (IMP)MTDataTaskHandler, &mtOrigDataTaskHandler);
    MTInstall([NSXPCConnection class], @selector(initWithMachServiceName:options:),
              (IMP)MTXPCInitMach, &mtOrigXPCInitMach);
    MTInstall([NSXPCConnection class], @selector(initWithServiceName:),
              (IMP)MTXPCInitService, &mtOrigXPCInitService);
    MTInstall([NSXPCConnection class], @selector(resume),
              (IMP)MTXPCResume, &mtOrigXPCResume);
}

#pragma mark - 分享菜单去投送联系人(com.daodao.nocshare 机制)
static IMP mtOrigShare1, mtOrigShare2, mtOrigShare3;
static IMP mtOrigSetFavorites, mtOrigSetSuggestions;
static void MTMakeEditable(id proxies) {
    for (id proxy in proxies) {
        if ([proxy respondsToSelector:@selector(setCanEdit:)])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(proxy, @selector(setCanEdit:), YES);
        if ([proxy respondsToSelector:@selector(setCanMove:)])
            ((void (*)(id, SEL, BOOL))objc_msgSend)(proxy, @selector(setCanMove:), YES);
    }
}
static void MTShare1(id self, SEL _cmd, id people, id share, id action,
                     id byUUID, id slot, BOOL animated) {
    ((void (*)(id, SEL, id, id, id, id, id, BOOL))mtOrigShare1)
        (self, _cmd, MTOn(@"noCShareEnabled") ? [NSMutableArray array] : people,
         share, action, byUUID, slot, animated);
}
static void MTShare2(id self, SEL _cmd, id people, id share, id action,
                     id byUUID, id slot, BOOL animated, BOOL reload) {
    ((void (*)(id, SEL, id, id, id, id, id, BOOL, BOOL))mtOrigShare2)
        (self, _cmd, MTOn(@"noCShareEnabled") ? [NSMutableArray array] : people,
         share, action, byUUID, slot, animated, reload);
}
static void MTShare3(id self, SEL _cmd, id people, id share, id action,
                     id byUUID, id slot, BOOL animated, BOOL reload) {
    ((void (*)(id, SEL, id, id, id, id, id, BOOL, BOOL))mtOrigShare3)
        (self, _cmd, MTOn(@"noCShareEnabled") ? [NSMutableArray array] : people,
         share, action, byUUID, slot, animated, reload);
}
static void MTSetFavorites(id self, SEL _cmd, id proxies) {
    ((void (*)(id, SEL, id))mtOrigSetFavorites)(self, _cmd, proxies);
    if (MTOn(@"noCShareEnabled"))
        MTMakeEditable(MTCall(self, NSSelectorFromString(@"favoritesProxies")));
}
static void MTSetSuggestions(id self, SEL _cmd, id proxies) {
    ((void (*)(id, SEL, id))mtOrigSetSuggestions)(self, _cmd, proxies);
    if (MTOn(@"noCShareEnabled"))
        MTMakeEditable(MTCall(self, NSSelectorFromString(@"suggestionProxies")));
}
static BOOL mtShareInstalled, mtShareEditInstalled;
static void MTInstallShare(void) {
    if (!mtShareInstalled) {
        Class cls = objc_getClass("UIActivityContentViewController");
        if (cls) {
            BOOL any = MTInstall(cls, NSSelectorFromString(
                @"updateContentWithPeopleProxies:shareProxies:actionProxies:activitiesByUUID:nearbyCountSlotID:animated:"),
                (IMP)MTShare1, &mtOrigShare1);
            any |= MTInstall(cls, NSSelectorFromString(
                @"updateContentWithPeopleProxies:shareProxies:actionProxies:activitiesByUUID:nearbyCountSlotID:animated:reloadData:"),
                (IMP)MTShare2, &mtOrigShare2);
            any |= MTInstall(cls, NSSelectorFromString(
                @"_updateContentWithPeopleProxies:shareProxies:actionProxies:activitiesByUUID:nearbyCountSlotID:animated:reloadData:"),
                (IMP)MTShare3, &mtOrigShare3);
            if (any) mtShareInstalled = YES;
        }
    }
    if (!mtShareEditInstalled) {
        Class editCls = objc_getClass("_UIActivityUserDefaultsViewController");
        if (editCls) {
            BOOL any = MTInstall(editCls, NSSelectorFromString(@"setFavoritesProxies:"),
                                 (IMP)MTSetFavorites, &mtOrigSetFavorites);
            any |= MTInstall(editCls, NSSelectorFromString(@"setSuggestionProxies:"),
                             (IMP)MTSetSuggestions, &mtOrigSetSuggestions);
            if (any) mtShareEditInstalled = YES;
        }
    }
}

#pragma mark - 光标丝滑(com.hx.shihua 机制)
static Ivar mtCaretIvar;
static IMP mtOrigDynamicCaret;
static BOOL mtDynamicCaretIsBool;
static uintptr_t MTDynamicCaret(id self, SEL _cmd) {
    if (MTOn(@"silkCursorEnabled") && mtCaretIvar) {
        id caret = object_getIvar(self, mtCaretIvar);
        if ([caret isKindOfClass:[UIView class]])
            // BOOL 型必须回真 YES(对齐指针 bit0 恒 0,会被读成 NO);id 型回 caret
            return mtDynamicCaretIsBool ? (uintptr_t)YES
                                         : (uintptr_t)(__bridge void *)caret;
    }
    return ((uintptr_t (*)(id, SEL))mtOrigDynamicCaret)(self, _cmd);
}
static BOOL mtSilkInstalled;
static void MTInstallSilk(void) {
    if (mtSilkInstalled) return;
    Class cls = objc_getClass("UITextSelectionView");
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, NSSelectorFromString(@"dynamicCaret"));
    if (!m) return;
    mtSilkInstalled = YES;
    mtCaretIvar = class_getInstanceVariable(cls, "m_caretView");
    const char *types = method_getTypeEncoding(m);
    mtDynamicCaretIsBool = types && (types[0] == 'B' || types[0] == 'c');
    MTInstall(cls, NSSelectorFromString(@"dynamicCaret"),
              (IMP)MTDynamicCaret, &mtOrigDynamicCaret);
}

#pragma mark - 电池详细统计(daniel.batman 机制,仅 Preferences)
static IMP mtOrigBUIMode, mtOrigShowRoot, mtOrigBUIType, mtOrigBUIQuery;
static int MTBUIMode(id self, SEL _cmd) {
    if (MTOn(@"batmanEnabled")) return 3;
    return mtOrigBUIMode ? ((int (*)(id, SEL))mtOrigBUIMode)(self, _cmd) : 0;
}
static BOOL MTShowRoot(id self, SEL _cmd) {
    if (MTOn(@"batmanEnabled")) return YES;
    return mtOrigShowRoot ? ((BOOL (*)(id, SEL))mtOrigShowRoot)(self, _cmd) : NO;
}
static int MTBUIType(id self, SEL _cmd) {
    if (MTOn(@"batmanEnabled")) return 2;
    return mtOrigBUIType ? ((int (*)(id, SEL))mtOrigBUIType)(self, _cmd) : 0;
}
static int MTBUIQuery(id self, SEL _cmd) {
    if (MTOn(@"batmanEnabled")) return 3;
    return mtOrigBUIQuery ? ((int (*)(id, SEL))mtOrigBUIQuery)(self, _cmd) : 0;
}
static BOOL mtBatmanUnlockInstalled;
static void MTInstallBatmanUnlock(void) {
    if (mtBatmanUnlockInstalled) return;
    Class cls = objc_getClass("BatteryUIController");
    if (!cls) return;
    mtBatmanUnlockInstalled = YES;
    struct { const char *name; IMP imp; IMP *orig; const char *types; } hooks[] = {
        {"BUI_MODE", (IMP)MTBUIMode, &mtOrigBUIMode, "i@:"},
        {"showRootNodesInInternal", (IMP)MTShowRoot, &mtOrigShowRoot, "B@:"},
        {"batteryUIType", (IMP)MTBUIType, &mtOrigBUIType, "i@:"},
        {"batteryUIQueryType", (IMP)MTBUIQuery, &mtOrigBUIQuery, "i@:"},
    };
    for (int i = 0; i < 4; i++) {
        SEL sel = NSSelectorFromString(@(hooks[i].name));
        Method m = class_getInstanceMethod(cls, sel);
        if (m && !*hooks[i].orig) *hooks[i].orig = method_getImplementation(m);
        if (!class_addMethod(cls, sel, hooks[i].imp, hooks[i].types) && m)
            method_setImplementation(m, hooks[i].imp);
    }
}
static NSString *MTTranslateBattery(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || !text.length) return text;
    static NSDictionary<NSString *, NSString *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{@"Active Usage": @"前台使用", @"Background Usage": @"后台使用",
                  @"BATTERY LEVEL": @"电池电量", @"Hide Daemons": @"隐藏守护进程",
                  @"Total Drain": @"电池用量"};
    });
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *hit = table[trimmed];
    if (hit) return hit;
    if ([text containsString:@"of Battery"])
        return [text stringByReplacingOccurrencesOfString:@"of Battery"
                                                withString:@"的电量"];
    return text;
}
static BOOL MTTextMayNeedBatteryL10n(NSString *text) {
    // 设置列表 cell 复用热路径:无英文字母的文本不可能命中翻译表,
    // 直接跳过 responder 链/窗口树扫描(扩展页滑动卡顿一因)
    if (!text.length) return NO;
    static NSCharacterSet *letters;
    if (!letters) letters = [NSCharacterSet
        characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"];
    return [text rangeOfCharacterFromSet:letters].location != NSNotFound;
}
static BOOL MTInBatteryPage(id owner) {
    if (![NSThread isMainThread]) return NO; // 非主线程不遍历 UIKit
    if (!MTOn(@"batmanEnabled")) return NO;
    static NSTimeInterval cachedAt;
    static BOOL cached;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    // owner 链判定优先(准确),全局扫描兜底结果缓存 0.15s
    for (id responder = owner; responder;
         responder = [responder respondsToSelector:@selector(nextResponder)]
             ? [responder nextResponder] : nil) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            for (UIViewController *vc = responder; vc; vc = vc.parentViewController)
                if ([NSStringFromClass([vc class]) isEqualToString:@"BatteryUIController"])
                    return YES;
            break;
        }
    }
    if (now - cachedAt < 0.15) return cached;
    cachedAt = now; cached = NO;
    NSMutableArray *stack = [NSMutableArray array];
    for (UIWindow *window in [UIApplication sharedApplication].windows)
        if (window.rootViewController) [stack addObject:window.rootViewController];
    NSMutableSet *seen = [NSMutableSet set];
    while (stack.count) {
        UIViewController *vc = stack.lastObject;
        [stack removeLastObject];
        if (!vc || [seen containsObject:vc]) continue;
        [seen addObject:vc];
        if ([NSStringFromClass([vc class]) isEqualToString:@"BatteryUIController"]) {
            cached = YES; break;
        }
        if (vc.presentedViewController) [stack addObject:vc.presentedViewController];
        [stack addObjectsFromArray:vc.childViewControllers];
        if ([vc isKindOfClass:[UINavigationController class]] &&
            [(UINavigationController *)vc topViewController])
            [stack addObject:[(UINavigationController *)vc topViewController]];
        if ([vc isKindOfClass:[UITabBarController class]] &&
            [(UITabBarController *)vc selectedViewController])
            [stack addObject:[(UITabBarController *)vc selectedViewController]];
    }
    return cached;
}
static void MTRescanBatteryView(UIView *view, int depth) {
    if (!view || depth > 12 || !MTOn(@"batmanEnabled")) return;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        NSString *translated = MTTranslateBattery(label.text);
        if (translated && ![translated isEqualToString:label.text])
            label.text = translated;
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        NSString *title = [button titleForState:UIControlStateNormal];
        NSString *translated = MTTranslateBattery(title);
        if (translated && ![translated isEqualToString:title])
            [button setTitle:translated forState:UIControlStateNormal];
    }
    for (UIView *sub in view.subviews) MTRescanBatteryView(sub, depth + 1);
}
static IMP mtOrigLabelSetText, mtOrigLabelSetAttr, mtOrigButtonSetTitle;
static IMP mtOrigBarSetTitle, mtOrigPresent, mtOrigViewDidAppear;
static void MTLabelSetText(id self, SEL _cmd, NSString *text) {
    if (MTTextMayNeedBatteryL10n(text) && MTInBatteryPage(self))
        text = MTTranslateBattery(text);
    ((void (*)(id, SEL, NSString *))mtOrigLabelSetText)(self, _cmd, text);
}
static void MTLabelSetAttr(id self, SEL _cmd, NSAttributedString *text) {
    if (text && MTTextMayNeedBatteryL10n(text.string) && MTInBatteryPage(self)) {
        __block BOOL hasAttachment = NO;
        [text enumerateAttribute:NSAttachmentAttributeName
                         inRange:NSMakeRange(0, text.length) options:0
                      usingBlock:^(id value, NSRange range, BOOL *stop) {
                          if (value) { hasAttachment = YES; *stop = YES; }
                      }];
        if (!hasAttachment) {
            NSString *translated = MTTranslateBattery(text.string);
            if (translated && ![translated isEqualToString:text.string]) {
                NSMutableAttributedString *copy = [text mutableCopy];
                [copy replaceCharactersInRange:NSMakeRange(0, copy.length)
                                    withString:translated];
                text = copy;
            }
        }
    }
    ((void (*)(id, SEL, NSAttributedString *))mtOrigLabelSetAttr)(self, _cmd, text);
}
static void MTButtonSetTitle(id self, SEL _cmd, NSString *title, NSUInteger state) {
    if (MTTextMayNeedBatteryL10n(title) && MTInBatteryPage(self))
        title = MTTranslateBattery(title);
    ((void (*)(id, SEL, NSString *, NSUInteger))mtOrigButtonSetTitle)
        (self, _cmd, title, state);
}
static void MTBarSetTitle(id self, SEL _cmd, NSString *title) {
    if (MTTextMayNeedBatteryL10n(title) && MTInBatteryPage(nil))
        title = MTTranslateBattery(title);
    ((void (*)(id, SEL, NSString *))mtOrigBarSetTitle)(self, _cmd, title);
}
static void MTPresent(id self, SEL _cmd, UIViewController *vc, BOOL animated, id completion) {
    if ([vc isKindOfClass:[UIAlertController class]] && MTInBatteryPage(self)) {
        UIAlertController *alert = (UIAlertController *)vc;
        @try {
            alert.title = MTTranslateBattery(alert.title);
            alert.message = MTTranslateBattery(alert.message);
        } @catch (__unused NSException *e) {}
    }
    ((void (*)(id, SEL, UIViewController *, BOOL, id))mtOrigPresent)
        (self, _cmd, vc, animated, completion);
}
static void MTViewDidAppear(id self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))mtOrigViewDidAppear)(self, _cmd, animated);
    if (![NSStringFromClass([self class]) isEqualToString:@"BatteryUIController"]) return;
    MTInstallBatmanUnlock();
    __weak UIViewController *weakSelf = self;
    for (NSNumber *delay in @[@0.05, @0.15, @0.4, @1.0, @2.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (weakSelf) MTRescanBatteryView(weakSelf.view, 0);
            });
    }
}
static BOOL mtBatmanL10nInstalled;
static void MTInstallBatman(void) {
    MTInstallBatmanUnlock();
    if (mtBatmanL10nInstalled) return;
    BOOL ok = MTInstall([UILabel class], @selector(setText:),
              (IMP)MTLabelSetText, &mtOrigLabelSetText);
    if (ok) mtBatmanL10nInstalled = YES;
    MTInstall([UILabel class], @selector(setAttributedText:),
              (IMP)MTLabelSetAttr, &mtOrigLabelSetAttr);
    MTInstall([UIButton class], @selector(setTitle:forState:),
              (IMP)MTButtonSetTitle, &mtOrigButtonSetTitle);
    MTInstall([UIBarButtonItem class], @selector(setTitle:),
              (IMP)MTBarSetTitle, &mtOrigBarSetTitle);
    MTInstall([UIViewController class],
              @selector(presentViewController:animated:completion:),
              (IMP)MTPresent, &mtOrigPresent);
    MTInstall([UIViewController class], @selector(viewDidAppear:),
              (IMP)MTViewDidAppear, &mtOrigViewDidAppear);
    if (!mtBatmanUnlockInstalled) {
        NSBundle *bundle = [NSBundle bundleWithPath:
            @"/System/Library/PreferenceBundles/BatteryUsageUI.bundle"];
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSBundleDidLoadNotification object:bundle
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        MTInstallBatmanUnlock();
                    }];
    }
}

#pragma mark - 隐藏更新与抹掉入口(com.icraze.keepmyjb 机制,仅 Preferences)
static IMP mtOrigGeneralWillAppear, mtOrigResetWillAppear, mtOrigResetChildWillAppear;
static IMP mtOrigEraseListWillAppear, mtOrigPSUIGeneralWillAppear, mtOrigPSUIResetWillAppear;
static IMP mtOrigGeneralDidAppear, mtOrigResetDidAppear, mtOrigEraseListDidAppear;
static void MTRemoveSpecifier(id controller, NSString *specifierID) {
    SEL sel = NSSelectorFromString(@"removeSpecifierID:animated:");
    if ([controller respondsToSelector:sel])
        ((void (*)(id, SEL, NSString *, BOOL))objc_msgSend)
            (controller, sel, specifierID, NO);
}
// 未隐藏根因:只钩 Reset/ResetChild 的 willAppear,iOS16 抹掉页是
// PSGResetOrEraseListController,且 specifier 可能晚于 willAppear 填充。
// 补该类+PSUI 类,will/didAppear 双扫,并按 id/名称过滤抹掉项。
static void MTHideEraseSpecifiers(id controller) {
    if (!MTOn(@"hideUpdateEraseEnabled")) return;
    MTRemoveSpecifier(controller, @"fullErase");
    @try {
        id specs = nil;
        SEL specSel = NSSelectorFromString(@"specifiers");
        if ([controller respondsToSelector:specSel])
            specs = ((id (*)(id, SEL))objc_msgSend)(controller, specSel);
        if (![specs isKindOfClass:[NSArray class]]) return;
        NSMutableArray *ids = [NSMutableArray array];
        for (id spec in [specs copy]) {
            NSString *sid = nil, *name = nil;
            SEL idSel = NSSelectorFromString(@"identifier");
            SEL nameSel = NSSelectorFromString(@"name");
            if ([spec respondsToSelector:idSel])
                sid = ((id (*)(id, SEL))objc_msgSend)(spec, idSel);
            if ([spec respondsToSelector:nameSel])
                name = ((id (*)(id, SEL))objc_msgSend)(spec, nameSel);
            if ([sid isEqualToString:@"fullErase"] ||
                [name containsString:@"抹掉所有内容"] ||
                [name containsString:@"Erase All Content"])
                if (sid.length) [ids addObject:sid];
        }
        for (NSString *sid in ids) MTRemoveSpecifier(controller, sid);
    } @catch (__unused NSException *e) {}
}
static void MTGeneralWillAppear(id self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))mtOrigGeneralWillAppear)(self, _cmd, animated);
    if (MTOn(@"hideUpdateEraseEnabled"))
        MTRemoveSpecifier(self, @"SOFTWARE_UPDATE_LINK");
}
static void MTResetWillAppear(id self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))mtOrigResetWillAppear)(self, _cmd, animated);
    MTHideEraseSpecifiers(self);
}
static void MTResetChildWillAppear(id self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))mtOrigResetChildWillAppear)(self, _cmd, animated);
    MTHideEraseSpecifiers(self);
}
static void MTEraseListWillAppear(id self, SEL _cmd, BOOL animated) {
    if (mtOrigEraseListWillAppear)
        ((void (*)(id, SEL, BOOL))mtOrigEraseListWillAppear)(self, _cmd, animated);
    MTHideEraseSpecifiers(self);
}
static void MTPSUIGeneralWillAppear(id self, SEL _cmd, BOOL animated) {
    if (mtOrigPSUIGeneralWillAppear)
        ((void (*)(id, SEL, BOOL))mtOrigPSUIGeneralWillAppear)(self, _cmd, animated);
    if (MTOn(@"hideUpdateEraseEnabled"))
        MTRemoveSpecifier(self, @"SOFTWARE_UPDATE_LINK");
}
static void MTPSUIResetWillAppear(id self, SEL _cmd, BOOL animated) {
    if (mtOrigPSUIResetWillAppear)
        ((void (*)(id, SEL, BOOL))mtOrigPSUIResetWillAppear)(self, _cmd, animated);
    MTHideEraseSpecifiers(self);
}
static void MTGeneralDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mtOrigGeneralDidAppear)
        ((void (*)(id, SEL, BOOL))mtOrigGeneralDidAppear)(self, _cmd, animated);
    if (MTOn(@"hideUpdateEraseEnabled"))
        MTRemoveSpecifier(self, @"SOFTWARE_UPDATE_LINK");
}
static void MTResetDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mtOrigResetDidAppear)
        ((void (*)(id, SEL, BOOL))mtOrigResetDidAppear)(self, _cmd, animated);
    MTHideEraseSpecifiers(self);
}
static void MTEraseListDidAppear(id self, SEL _cmd, BOOL animated) {
    if (mtOrigEraseListDidAppear)
        ((void (*)(id, SEL, BOOL))mtOrigEraseListDidAppear)(self, _cmd, animated);
    MTHideEraseSpecifiers(self);
}
static BOOL mtKeepGeneralInstalled, mtKeepResetInstalled, mtKeepResetChildInstalled;
static BOOL mtKeepEraseListInstalled, mtKeepPSUIGeneralInstalled, mtKeepPSUIResetInstalled;
static void MTInstallKeepMyJB(void) {
    // 每类独立标志:晚加载的类靠重试补装,不被先到类挡住
    Class general = objc_getClass("PSGGeneralController");
    Class reset = objc_getClass("PSGResetPrefController");
    Class resetChild = objc_getClass("PSGResetPrefChildViewController");
    Class eraseList = objc_getClass("PSGResetOrEraseListController");
    Class psuiGeneral = objc_getClass("PSUIGeneralController");
    Class psuiReset = objc_getClass("PSUIResetPrefController");
    if (general && !mtKeepGeneralInstalled &&
        MTInstall(general, @selector(viewWillAppear:),
                  (IMP)MTGeneralWillAppear, &mtOrigGeneralWillAppear)) {
        MTInstall(general, @selector(viewDidAppear:),
                  (IMP)MTGeneralDidAppear, &mtOrigGeneralDidAppear);
        mtKeepGeneralInstalled = YES;
    }
    if (reset && !mtKeepResetInstalled &&
        MTInstall(reset, @selector(viewWillAppear:),
                  (IMP)MTResetWillAppear, &mtOrigResetWillAppear)) {
        MTInstall(reset, @selector(viewDidAppear:),
                  (IMP)MTResetDidAppear, &mtOrigResetDidAppear);
        mtKeepResetInstalled = YES;
    }
    if (resetChild && !mtKeepResetChildInstalled &&
        MTInstall(resetChild, @selector(viewWillAppear:),
                  (IMP)MTResetChildWillAppear, &mtOrigResetChildWillAppear))
        mtKeepResetChildInstalled = YES;
    if (eraseList && !mtKeepEraseListInstalled &&
        MTInstall(eraseList, @selector(viewWillAppear:),
                  (IMP)MTEraseListWillAppear, &mtOrigEraseListWillAppear)) {
        MTInstall(eraseList, @selector(viewDidAppear:),
                  (IMP)MTEraseListDidAppear, &mtOrigEraseListDidAppear);
        mtKeepEraseListInstalled = YES;
    }
    if (psuiGeneral && !mtKeepPSUIGeneralInstalled &&
        MTInstall(psuiGeneral, @selector(viewWillAppear:),
                  (IMP)MTPSUIGeneralWillAppear, &mtOrigPSUIGeneralWillAppear))
        mtKeepPSUIGeneralInstalled = YES;
    if (psuiReset && !mtKeepPSUIResetInstalled &&
        MTInstall(psuiReset, @selector(viewWillAppear:),
                  (IMP)MTPSUIResetWillAppear, &mtOrigPSUIResetWillAppear))
        mtKeepPSUIResetInstalled = YES;
}

#pragma mark - 文件 App 仅浏览页(com.dvntm.fbos 机制)
static IMP mtOrigLoadViewControllers;
static void MTLoadViewControllers(id self, SEL _cmd, NSArray *viewControllers,
                                  NSInteger initialIndex) {
    BOOL on = MTOn(@"filesBrowsingOnlyEnabled");
    if (on && viewControllers.count) {
        NSUInteger idx = [viewControllers indexOfObject:viewControllers.lastObject];
        initialIndex = idx == NSNotFound
            ? (NSInteger)viewControllers.count - 1 : (NSInteger)idx;
    }
    ((void (*)(id, SEL, NSArray *, NSInteger))mtOrigLoadViewControllers)
        (self, _cmd, viewControllers, initialIndex);
    if (on) {
        SEL sel = NSSelectorFromString(@"hideBarWithTransition:");
        if ([self respondsToSelector:sel])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(self, sel, 0);
    }
}
static BOOL mtFBOSInstalled;
static void MTInstallFBOS(void) {
    if (mtFBOSInstalled) return;
    Class cls = objc_getClass("DOCAutoBarHidingTabBarController");
    if (!cls) return;
    mtFBOSInstalled = YES;
    MTInstall(cls, NSSelectorFromString(@"loadViewControllers:initialIndex:"),
              (IMP)MTLoadViewControllers, &mtOrigLoadViewControllers);
}

#pragma mark - 锁屏录屏 SpringBoard 鉴权侧(com.lclrc.recordanywhere 机制)
static IMP mtOrigModuleAuth, mtOrigAuth;
static void MTModuleAuth(id self, SEL _cmd, void (^handler)(BOOL)) {
    if (MTOn(@"recordAnywhereEnabled")) { if (handler) handler(YES); return; }
    if (mtOrigModuleAuth)
        ((void (*)(id, SEL, void (^)(BOOL)))mtOrigModuleAuth)(self, _cmd, handler);
    else if (handler) handler(NO);
}
static void MTAuth(id self, SEL _cmd, void (^handler)(BOOL)) {
    if (MTOn(@"recordAnywhereEnabled")) { if (handler) handler(YES); return; }
    if (mtOrigAuth)
        ((void (*)(id, SEL, void (^)(BOOL)))mtOrigAuth)(self, _cmd, handler);
    else if (handler) handler(NO);
}
static BOOL mtRecordSBInstalled;
static void MTInstallRecordSB(void) {
    if (mtRecordSBInstalled) return;
    // ctor 期不 load ReplayKitModule bundle(跑其初始化);
    // app 未就绪延迟,0.5/2s 重试与 prefschanged 会再调。
    UIApplication *app = [UIApplication sharedApplication];
    if (!app || app.windows.count == 0) return;
    NSBundle *bundle = [NSBundle bundleWithPath:
        @"/System/Library/ControlCenter/Bundles/ReplayKitModule.bundle"];
    [bundle load];
    Class cls = objc_getClass("RPControlCenterModuleViewController");
    if (!cls) return;
    mtRecordSBInstalled = YES;
    MTInstall(cls, NSSelectorFromString(@"moduleAuthenticateWithCompletionHandler:"),
              (IMP)MTModuleAuth, &mtOrigModuleAuth);
    MTInstall(cls, NSSelectorFromString(@"authenticateWithCompletionHandler:"),
              (IMP)MTAuth, &mtOrigAuth);
}

#pragma mark - 分流安装
static void MTInstallAll(void) {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    // chronod/WidgetRenderer 无分享菜单与文本光标,不装本文件模块
    if ([bundleID containsString:@"chronod"] ||
        [bundleID containsString:@"WidgetRenderer"]) return;
    // 分享去投送/光标丝滑原版 UIKit 全进程注入,不分进程(相册/文件/设置等也要)
    MTInstallShare();
    MTInstallSilk();
    if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        MTInstallRecordSB();
        return;
    }
    if ([bundleID isEqualToString:@"com.apple.Preferences"]) {
        MTInstallBatman();
        MTInstallKeepMyJB();
        MTInstallSilk();
        return;
    }
    if ([bundleID isEqualToString:@"com.apple.DocumentsApp"]) {
        MTInstallFBOS();
        return;
    }
    if ([bundleID isEqualToString:@"com.apple.AppStore"] ||
        [bundleID isEqualToString:@"com.apple.AppStore.ProductPageExtension"] ||
        [bundleID isEqualToString:@"com.apple.AppStore.SubscribePageExtension"]) {
        MTInstallAppStore();
        return;
    }
    if ([bundleID isEqualToString:@"com.apple.camera"] ||
        [bundleID isEqualToString:@"com.apple.mobiletimer"] ||
        [bundleID isEqualToString:@"com.apple.mobileslideshow"]) {
        return; // 相机/时钟在 MergedTen2.m,相册不装本文件模块
    }
    NSString *bundlePath = [NSBundle mainBundle].bundlePath;
    if (!bundleID.length || (![bundlePath hasSuffix:@".app"] &&
        ![bundlePath hasSuffix:@".appex"])) return;
}
static void MTImageAdded(const struct mach_header *header, intptr_t slide) {
    (void)header; (void)slide;
    if (mtShareInstalled && mtShareEditInstalled && mtSilkInstalled) return;
    // 先查目标类是否已出现再 dispatch,避免每个镜像加载都排主队列任务
    BOOL needShare = !mtShareInstalled &&
        objc_getClass("UIActivityContentViewController");
    BOOL needEdit = !mtShareEditInstalled &&
        objc_getClass("_UIActivityUserDefaultsViewController");
    BOOL needSilk = !mtSilkInstalled && objc_getClass("UITextSelectionView");
    if (!needShare && !needEdit && !needSilk) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        MTInstallShare();
        MTInstallSilk();
    });
}
__attribute__((constructor)) static void MTInit(void) {
    if ([[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.tencent.xin"] ||
        ([[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.tencent.mqq"] || [[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.ss.iphone.ugc.Aweme"])) return; // 微信/QQ保打开
    // 合并后主 dylib 也注入 replayd:本模块在守护进程不装,只跑 RecordReplay
    if ([[NSProcessInfo processInfo].processName isEqualToString:@"replayd"]) return;
    @autoreleasepool {
        MTReloadGates();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, MTPrefsChanged, CFSTR("com.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        MTInstallAll();
        _dyld_register_func_for_add_image(MTImageAdded);
        // 私有类晚加载补装(分享菜单/设置页类)
        for (NSNumber *delay in @[@0.5, @2.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ MTInstallAll(); });
        }
    }
}
