// 探针:去重环形日志,CFPreferences 域 com.systembox.probe 跨进程,
// 设置页一键复制。默认开(探针版),同内容只记一次,上限 300 行。
#import "SBXProbe.h"
#import <unistd.h>
static NSMutableSet<NSString *> *sbxSeen;
static dispatch_queue_t sbxQueue;
static void SBXProbeInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sbxSeen = [NSMutableSet set];
        sbxQueue = dispatch_queue_create("com.systembox.probe",
                                         DISPATCH_QUEUE_SERIAL);
    });
}
void SBXProbeLog(NSString *tag, NSString *message) {
    @try {
        SBXProbeInit();
        NSString *proc = [NSProcessInfo processInfo].processName ?: @"?";
        NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"-";
        NSString *line = [NSString stringWithFormat:
            @"[%@/%@/%d] %@: %@", proc, bid, (int)getpid(),
            tag ?: @"probe", message ?: @""];
        dispatch_async(sbxQueue, ^{
            @try {
                if ([sbxSeen containsObject:line]) return;
                [sbxSeen addObject:line];
                if (sbxSeen.count > 600) [sbxSeen removeAllObjects];
                CFStringRef domain = CFSTR("com.systembox.probe");
                CFPropertyListRef raw = CFPreferencesCopyAppValue(
                    CFSTR("lines"), domain);
                NSMutableArray *lines = [NSMutableArray array];
                if (raw) {
                    id obj = CFBridgingRelease(raw);
                    if ([obj isKindOfClass:[NSArray class]])
                        [lines addObjectsFromArray:obj];
                }
                if (![lines containsObject:line]) {
                    [lines addObject:line];
                    while (lines.count > 300)
                        [lines removeObjectAtIndex:0];
                    CFPreferencesSetAppValue(CFSTR("lines"),
                        (__bridge CFPropertyListRef)lines, domain);
                    CFPreferencesAppSynchronize(domain);
                }
            } @catch (__unused NSException *e) {}
        });
    } @catch (__unused NSException *e) {}
}
NSString *SBXProbeCopyAll(void) {
    @try {
        CFPropertyListRef raw = CFPreferencesCopyAppValue(
            CFSTR("lines"), CFSTR("com.systembox.probe"));
        if (!raw) return @"(探针日志为空)";
        id obj = CFBridgingRelease(raw);
        if ([obj isKindOfClass:[NSArray class]] &&
            [obj count] > 0)
            return [obj componentsJoinedByString:@"\n"];
    } @catch (__unused NSException *e) {}
    return @"(探针日志为空)";
}
void SBXProbeClear(void) {
    @try {
        SBXProbeInit();
        dispatch_async(sbxQueue, ^{
            [sbxSeen removeAllObjects];
            CFPreferencesSetAppValue(CFSTR("lines"), NULL,
                                     CFSTR("com.systembox.probe"));
            CFPreferencesAppSynchronize(
                CFSTR("com.systembox.probe"));
        });
    } @catch (__unused NSException *e) {}
}
