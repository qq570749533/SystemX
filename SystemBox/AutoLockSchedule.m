#import <Foundation/Foundation.h>
#import <dlfcn.h>

// 1.0.8：改在 SpringBoard 进程内直接调用 ManagedConfiguration（与原版
// CCLightTime 相同路径）。1.0.7 是 posix_spawn 外部 autolocktool：
// 路径推导/spawn 权限/profiled 对 ad-hoc 工具的 entitlement 校验任一失败
// 都静默无声，且 gLastApplied 在 spawn 前就置位，失败后永不重试，
// 表现为「到点仍是永不」。进程内调用用 SpringBoard 自身权限，无此问题；
// 同时改为回读校验成功才记已应用，失败自动重试。

static NSString *const kDomain = @"com.wkk.systembox";
static const long long kNever = 2147483647LL;
static long long gLastApplied = -2;
static BOOL gApplying = NO;
static long long gGeneration = 0;
static int gFailCount = 0;
static long long gAttemptTarget = -2;
static NSTimeInterval gNextRetryAt = 0;
static id gConn = nil;
static BOOL gForceCheck = YES; // 偏好变化/启动时强制查,平时关时降频
static NSString *gSetting = nil;

static void Check(void);
static long long CurrentTarget(void);

static id Pref(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kDomain);
    return CFBridgingRelease(v);
}
static BOOL PrefBool(NSString *key, BOOL def) {
    id v = Pref(key);
    return ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])
        ? [v boolValue] : def; // 损坏偏好的数组/字典值 boolValue 会崩 SpringBoard
}
static long long PrefInt(NSString *key, long long def) {
    id v = Pref(key);
    return ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])
        ? [v longLongValue] : def;
}

// 只清不写：旧版写 YES 兜底会持久化残留，禁用/卸载/安全模式/非越狱
// 都阻止锁屏（电源键/辅助触控/自动全失效）。「永不」只走 MC。
static void ClearDontLockEver(void) {
    // 本版不再写该键，每进程清一次足够。1.0.24 在每 5 秒 Check/Apply/
    // FinishApply 都删键并 Synchronize com.apple.springboard 域，反复触发
    // SpringBoard 偏好变更与通知中心列表刷新，顶部多出空白补充卡。
    static BOOL cleared = NO;
    if (cleared) return;
    cleared = YES;
    CFPropertyListRef cur = CFPreferencesCopyValue(CFSTR("SBDontLockEver"),
        CFSTR("com.apple.springboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!cur) return;
    CFRelease(cur);
    CFPreferencesSetValue(CFSTR("SBDontLockEver"), NULL,
        CFSTR("com.apple.springboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSynchronize(CFSTR("com.apple.springboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}

static id MCConnection(NSString **settingOut) {
    static id conn = nil;
    static NSString *setting = nil;
    if (!conn) { // 失败不钉死,下次 Check 重试解析
        void *h = dlopen("/System/Library/PrivateFrameworks/ManagedConfiguration.framework/ManagedConfiguration", RTLD_NOW);
        if (h) {
            Class cls = NSClassFromString(@"MCProfileConnection");
            if (cls) {
                conn = [cls performSelector:@selector(sharedConnection)];
                setting = @"maxInactivity";
                NSString * __unsafe_unretained *sym =
                    (NSString * __unsafe_unretained *)dlsym(h, "MCFeatureAutoLockTime");
                if (sym && *sym) setting = *sym;
            }
        }
    }
    if (settingOut) *settingOut = setting;
    return conn;
}

static long long EffectiveSeconds(id conn, NSString *setting) {
    if (!conn || !setting) return -1;
    id cur = nil;
    @try {
        cur = [conn performSelector:@selector(effectiveValueForSetting:) withObject:setting];
    } @catch (NSException *e) {
        return -1;
    }
    if ([cur isKindOfClass:[NSNumber class]]) return [cur longLongValue];
    if ([cur isKindOfClass:[NSDictionary class]]) {
        id v = cur[@"value"];
        if ([v isKindOfClass:[NSNumber class]]) return [v longLongValue];
    }
    return -1;
}

static void FinishApply(long long seconds, long long generation, BOOL timedOut) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation != gGeneration || !gApplying) return;
        gApplying = NO;
        long long eff = EffectiveSeconds(gConn, gSetting);
        BOOL ok = (eff == seconds);
        gConn = nil; gSetting = nil;
        if (ok) {
            gLastApplied = seconds;
            gFailCount = 0;
            gNextRetryAt = 0;
        } else {
            gLastApplied = -2;
            gFailCount++;
            // 1.0.24 删 SBDontLockEver 兜底后，MC「永不」回读不等时
            // gLastApplied 恒 -2，5 秒 Check 无限重写 MC，profile 变更
            // 通知反复刷新通知中心（空白卡）。同目标失败 3 次后退避
            // 5 分钟；目标变化或改设置时立即重试，不回退清残留修复。
            if (gFailCount >= 3)
                gNextRetryAt = [NSDate timeIntervalSinceReferenceDate] + 300;
            NSLog(@"[AutoLockSchedule] apply %lld failed (eff=%lld timeout=%d) retry %d backoff=%@",
                  seconds, eff, timedOut, gFailCount,
                  gFailCount >= 3 ? @"300s" : @"10s");
            if (gFailCount <= 3) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC),
                               dispatch_get_main_queue(), ^{ Check(); });
            }
        }
        // 应用期间时段目标已变化（短时段连续切换）时立即补查，
        // 否则要等下一次定时检查，1 分钟的时段会被整个错过。
        long long nowTarget = CurrentTarget();
        if (nowTarget >= 0 && nowTarget != seconds) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{ Check(); });
        }
    });
}

static void Apply(long long seconds) {
    if (seconds == gLastApplied || gApplying) return;
    if (seconds != gAttemptTarget) {
        gAttemptTarget = seconds;
        gFailCount = 0;
        gNextRetryAt = 0;
    } else if (gFailCount >= 3) {
        if ([NSDate timeIntervalSinceReferenceDate] < gNextRetryAt) return;
        gFailCount = 0;
        gNextRetryAt = 0;
    }
    NSString *setting = nil;
    id conn = MCConnection(&setting);
    SEL sel = @selector(setValue:forSetting:passcode:completion:);
    if (!conn || !setting || ![conn respondsToSelector:sel]) {
        gFailCount++;
        if (gFailCount >= 3)
            gNextRetryAt = [NSDate timeIntervalSinceReferenceDate] + 300;
        NSLog(@"[AutoLockSchedule] MC API unavailable conn=%@ setting=%@ fail=%d backoff=%@",
              conn, setting, gFailCount, gFailCount >= 3 ? @"300s" : @"none");
        gLastApplied = -2;
        return;
    }

    gApplying = YES;
    long long generation = ++gGeneration;
    gConn = conn;
    gSetting = setting;
    NSNumber *val = @(seconds);
    void (^completion)(void) = [^{ FinishApply(seconds, generation, NO); } copy];
    NSMethodSignature *sig = [conn methodSignatureForSelector:sel];
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = conn;
    inv.selector = sel;
    [inv setArgument:&val atIndex:2];
    [inv setArgument:&setting atIndex:3];
    id passcode = nil;
    [inv setArgument:&passcode atIndex:4];
    [inv setArgument:&completion atIndex:5];
    [inv retainArguments];
    @try {
        [inv invoke];
    } @catch (NSException *e) {
        NSLog(@"[AutoLockSchedule] setValue exception %@", e);
        FinishApply(seconds, generation, YES);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        FinishApply(seconds, generation, YES);
    });
}

static long long Clamp(long long v, long long lo, long long hi) { return v < lo ? lo : (v > hi ? hi : v); }
static long long ValidTimeout(long long v) {
    switch (v) { case 30: case 60: case 120: case 180: case 240: case 300: return v; default: return kNever; }
}

static long long CurrentTarget(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    if (!PrefBool(@"autoLockEnabled", NO)) return -1;
    long long dayStart = Clamp(PrefInt(@"autoLockDayHour", 7), 0, 23) * 60 + Clamp(PrefInt(@"autoLockDayMinute", 0), 0, 59);
    long long nightStart = Clamp(PrefInt(@"autoLockNightHour", 23), 0, 23) * 60 + Clamp(PrefInt(@"autoLockNightMinute", 0), 0, 59);
    static NSCalendar *cal = nil;
    if (!cal) cal = [NSCalendar currentCalendar];
    NSInteger hour = 0, minute = 0;
    [cal getHour:&hour minute:&minute second:NULL nanosecond:NULL fromDate:[NSDate date]];
    long long now = hour * 60 + minute;
    BOOL isDay;
    if (dayStart <= nightStart) isDay = (now >= dayStart && now < nightStart);
    else isDay = (now >= dayStart || now < nightStart);
    return ValidTimeout(isDay ? PrefInt(@"autoLockDayTimeout", kNever) : PrefInt(@"autoLockNightTimeout", 300));
}

static void Check(void) {
    // 关时降频:偏好变化会强制 Check,平时 30 秒才同步一次偏好,
    // 不再每 5 秒唤醒读域(定时器本身保留,到点切换精度不变)。
    static NSTimeInterval lastDisabledCheck = 0;
    if (!gForceCheck && !PrefBool(@"autoLockEnabled", NO)) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - lastDisabledCheck < 30) return;
        lastDisabledCheck = now;
    }
    gForceCheck = NO;
    long long target = CurrentTarget();
    if (target < 0) {
        // 关开关恢复启用前的系统自动锁定值,不残留永不/短时段
        // (等效 SBDontLockEver 残留,审计实锤)。恢复成功后清记录。
        long long prev = PrefInt(@"autoLockPrevMaxInactivity", -1);
        if (prev >= 0) {
            NSString *setting = nil;
            id conn = MCConnection(&setting);
            if (EffectiveSeconds(conn, setting) == prev) {
                CFPreferencesSetAppValue(
                    CFSTR("autoLockPrevMaxInactivity"), NULL,
                    (__bridge CFStringRef)kDomain);
                CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
                gLastApplied = -2;
            } else {
                Apply(prev);
            }
        } else {
            gLastApplied = -2;
        }
        return;
    }
    // 首次应用前记录系统原值,关开关时恢复。
    if (PrefInt(@"autoLockPrevMaxInactivity", -1) < 0) {
        NSString *setting = nil;
        id conn = MCConnection(&setting);
        long long eff = EffectiveSeconds(conn, setting);
        if (eff >= 0 && eff != target) {
            CFPreferencesSetAppValue(CFSTR("autoLockPrevMaxInactivity"),
                (__bridge CFNumberRef)@(eff),
                (__bridge CFStringRef)kDomain);
            CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
        }
    }
    Apply(target);
}

static void PrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    // 滚轮滑动每 tick 都发通知，合并防抖：只应用最终值，避免重复写 MC。
    static long long seq = 0;
    long long my = ++seq;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (my != seq) return;
        gForceCheck = YES;
        gLastApplied = -2;
        gFailCount = 0;
        gAttemptTarget = -2;
        gNextRetryAt = 0;
        Check();
    });
}

__attribute__((constructor)) static void Init(void) {
    @autoreleasepool {
        if (![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
        ClearDontLockEver();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, PrefsChanged,
            CFSTR("com.wkk.systembox.prefschanged"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_async(dispatch_get_main_queue(), ^{
            // 5 秒检查一次且不设 tolerance：30 秒+tolerance 5 秒时到点
            // 最迟 35 秒才切换，1 分钟的短时段会被错过（1.0.13 失效反馈）。
            // Check 只读偏好算目标，目标没变时 Apply 直接跳过，开销可忽略。
            NSTimer *t = [NSTimer timerWithTimeInterval:5.0 repeats:YES
                                                  block:^(NSTimer *timer) { Check(); }];
            [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{ Check(); });
        });
    }
}
