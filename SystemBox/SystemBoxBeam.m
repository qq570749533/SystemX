// SystemBoxBeam:Flashlight18 光束宽度瘦 dylib(原
// Flashlight18BeamMedia),Foundation only,Filter mediaserverd。
// 按原版 1.3.0 协议与行为对齐:
//  - 通道路径:jbroot 下 <jbroot>/var/tmp/f18b/c(带 jbroot
//    前缀;裸 /var/tmp 在 RootHide 下不可写,是此前宽度不可用
//    的根因),否则 /var/tmp/iya.banana.flashlight18/channel。
//  - 目录 0711、文件 0600,uid/类型/O_NOFOLLOW/权限位校验。
//  - 56 字节包:6 个 uint32 头逐字字节反转 + 32 字节 audit
//    token;magic 'F18B'、version 1、宽度 micro(0..1000000)、
//    op 1 查询/2 设宽度/3 恢复,回复 status 4 已确认/5 可用
//    未确认;对端 bundle 校验 com.apple.springboard /
//    com.apple.Preferences(csops_audittoken)。
//  - 请求@0x40、回复@0x80,Darwin 通知 beam-wake/beam-reply。
//  - ISP 三段 LED(原版 1.3.0 反汇编实锤):只钩
//    SetIndividualTorchLEDLevels,捕获打包电平 b;激活时不调
//    orig,按原版整数公式构造 levels/extra 数组调
//    SetSegmentTorchLEDLevels(self,a,0,0,count,levels,extra)
//    替代(Segment 只 dlsym 不钩,三 uchar 是 0,0,条目数,
//    不是左/中/右电平;旧版钩 Segment 等不到调用且把 count
//    写 0,光束必然不变)。宽度请求到达以捕获参数重申。
// 守卫:进程名 mediaserverd、机型白名单、dladdr 自身镜像校验、
// ISP 符号存在才 MSHookFunction(dlsym),析构钩子同原版 D1/D2。
#import <Foundation/Foundation.h>
#import "SBXProbe.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <errno.h>
#import <fcntl.h>
#import <unistd.h>
#import <string.h>
#import <pthread.h>
#import <math.h>

typedef struct {
    uint32_t magic, version, sequence, op, widthMicro, status;
    uint8_t auditToken[32];
} SBBeamPacket;
_Static_assert(sizeof(SBBeamPacket) == 56, "beam packet size");

static BOOL SBBeamEligible(void) {
    char buf[128] = {0};
    size_t size = sizeof(buf);
    if (sysctlbyname("hw.machine", buf, &size, NULL, 0) != 0)
        return NO;
    NSString *machine = [NSString stringWithUTF8String:buf] ?: @"";
    return [@[@"iPhone15,2", @"iPhone15,3", @"iPhone16,1",
              @"iPhone16,2"] containsObject:machine];
}
static BOOL SBBeamSelfCheck(void) {
    Dl_info info;
    if (!dladdr((void *)SBBeamSelfCheck, &info) || !info.dli_fname)
        return NO;
    return strstr(info.dli_fname, "SystemBoxBeam") != NULL;
}
static NSString *SBBeamChannelPath(void) {
    Dl_info info;
    if (dladdr((void *)SBBeamChannelPath, &info) && info.dli_fname) {
        NSString *image = @(info.dli_fname);
        NSRange marker = [image rangeOfString:@"/.jbroot-"];
        if (marker.location != NSNotFound) {
            NSRange rest = NSMakeRange(marker.location + 1,
                                       image.length - marker.location - 1);
            NSRange slash = [image rangeOfString:@"/" options:0 range:rest];
            if (slash.location != NSNotFound) {
                NSString *jbroot =
                    [image substringToIndex:slash.location];
                return [jbroot
                    stringByAppendingString:@"/var/tmp/f18b/c"];
            }
        }
    }
    return @"/var/tmp/iya.banana.flashlight18/channel";
}
static int SBBeamOpenChannel(void) {
    NSString *path = SBBeamChannelPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    mkdir(dir.fileSystemRepresentation, 0777);
    chmod(dir.fileSystemRepresentation, 0777);
    struct stat st;
    if (lstat(dir.fileSystemRepresentation, &st) != 0 ||
        !S_ISDIR(st.st_mode))
        return -1;
    // 跨 uid 通道:同客户端,0666 + audit token 校验,
    // 旧 0600 文件打不开删后重建。
    int fd = open(path.fileSystemRepresentation,
                  O_RDWR | O_CREAT | O_NOFOLLOW, 0666);
    if (fd < 0) {
        unlink(path.fileSystemRepresentation);
        fd = open(path.fileSystemRepresentation,
                  O_RDWR | O_CREAT | O_NOFOLLOW, 0666);
    }
    if (fd < 0) return -1;
    fchmod(fd, 0666);
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return -1;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}
static BOOL SBBeamOwnAuditToken(uint8_t token[32]) {
    mach_msg_type_number_t count = TASK_AUDIT_TOKEN_COUNT;
    return task_info(mach_task_self(), TASK_AUDIT_TOKEN,
                     (task_info_t)token, &count) == KERN_SUCCESS;
}
// csops_audittoken 在 libSystem:直接 extern 弱导入链接,不靠
// dlsym(RTLD_DEFAULT)(mediaserverd 内可能取不到,旧版取不到就
// 静默全拒,exchange 永远 ok=0、handle 日志永不出现)。弱导入
// 取不到时地址为 NULL,再 dlsym 兜底;仍取不到或调用失败时用
// audit token 的 pid 做进程路径/comm 校验,不静默全拒。csops
// 成功但 bundle 不符是确定性拒绝,不走 pid 兜底。
extern int csops_audittoken(pid_t, unsigned int, void *, size_t,
                            audit_token_t *)
    __attribute__((weak_import));
extern int proc_pidpath(int, void *, uint32_t)
    __attribute__((weak_import));
typedef int (*SBBeamCsopsFn)(pid_t, unsigned int, void *, size_t,
                             audit_token_t *);
typedef int (*SBBeamPidPathFn)(int, void *, uint32_t);
static SBBeamCsopsFn SBBeamCsopsFnResolved(const char **via) {
    static SBBeamCsopsFn fn;
    static const char *source = "none";
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (&csops_audittoken) {
            fn = csops_audittoken;
            source = "extern";
        } else {
            fn = (SBBeamCsopsFn)dlsym(RTLD_DEFAULT,
                                      "csops_audittoken");
            source = fn ? "dlsym" : "none";
        }
    });
    if (via) *via = source;
    return fn;
}
static BOOL SBBeamPeerPidIsClient(pid_t pid, const char **via,
                                  char *name, size_t nameSize) {
    if (name && nameSize) name[0] = '\0';
    if (pid <= 1 || pid == getpid()) {
        *via = "badpid";
        return NO;
    }
    static SBBeamPidPathFn pidPathFn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pidPathFn = &proc_pidpath ? proc_pidpath
            : (SBBeamPidPathFn)dlsym(RTLD_DEFAULT, "proc_pidpath");
    });
    if (pidPathFn) {
        char path[4096] = {0};
        if (pidPathFn((int)pid, path, sizeof(path)) > 0) {
            const char *base = strrchr(path, '/');
            base = base ? base + 1 : path;
            if (name) snprintf(name, nameSize, "%s", base);
            *via = "pidpath";
            return strcmp(base, "SpringBoard") == 0 ||
                   strcmp(base, "Preferences") == 0;
        }
    }
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid};
    struct kinfo_proc info;
    size_t size = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (sysctl(mib, 4, &info, &size, NULL, 0) == 0 && size > 0) {
        if (name) snprintf(name, nameSize, "%s", info.kp_proc.p_comm);
        *via = "comm";
        return strcmp(info.kp_proc.p_comm, "SpringBoard") == 0 ||
               strcmp(info.kp_proc.p_comm, "Preferences") == 0;
    }
    *via = "pid-unresolved";
    return NO;
}
static BOOL SBBeamPeerIsClient(const uint8_t token[32]) {
    audit_token_t peer;
    memcpy(&peer, token, sizeof(peer));
    pid_t pid = (pid_t)peer.val[5]; // audit_token_to_pid
    const char *via = "none";
    SBBeamCsopsFn fn = SBBeamCsopsFnResolved(&via);
    if (fn) {
        char bundle[256] = {0};
        errno = 0;
        // CS_OPS_BUNDLEID = 11
        int rc = fn(0, 11, bundle, sizeof(bundle), &peer);
        if (rc == 0) {
            BOOL ok = strcmp(bundle, "com.apple.springboard") == 0 ||
                      strcmp(bundle, "com.apple.Preferences") == 0;
            SBXProbeLog(@"beam", [NSString stringWithFormat:
                @"peer pid=%d via=csops-%s bundle=%s ok=%d",
                (int)pid, via, bundle[0] ? bundle : "(empty)", ok]);
            return ok;
        }
        SBXProbeLog(@"beam", [NSString stringWithFormat:
            @"peer pid=%d via=csops-%s rc=%d errno=%d, pid fallback",
            (int)pid, via, rc, errno]);
    } else {
        SBXProbeLog(@"beam", [NSString stringWithFormat:
            @"peer pid=%d csops unavailable, pid fallback", (int)pid]);
    }
    const char *pidVia = "none";
    char name[64] = {0};
    BOOL ok = SBBeamPeerPidIsClient(pid, &pidVia, name, sizeof(name));
    SBXProbeLog(@"beam", [NSString stringWithFormat:
        @"peer pid=%d via=%s name=%s ok=%d",
        (int)pid, pidVia, name[0] ? name : "(unknown)", ok]);
    return ok;
}
static void SBBeamReverseHeader(SBBeamPacket *packet) {
    uint32_t *words = (uint32_t *)packet;
    for (int i = 0; i < 6; i++) words[i] = __builtin_bswap32(words[i]);
}

typedef int (*SBSetIndividualFn)(void *, unsigned int, unsigned int);
typedef int (*SBSetSegmentFn)(void *, unsigned int, unsigned char,
                              unsigned char, unsigned char,
                              const unsigned short *,
                              const unsigned long long *);
typedef int (*SBDisableTorchFn)(void *, unsigned int);
typedef int (*SBCloseFn)(void *);
typedef void (*SBDtorFn)(void *);

// 两代分别存orig:[0]=H13 [1]=H16;segmentFn 只 dlsym 不钩。
static SBSetIndividualFn origSetIndividual[2];
static SBSetSegmentFn segmentFn[2];
static SBDisableTorchFn origDisableTorch[2];
static SBCloseFn origISPClose[2];
static SBDtorFn origDtorD1[2];
static SBDtorFn origDtorD2[2];
static volatile int sbCaptureGen = -1;
static volatile float sbBeamWidth = 0.5f;
static volatile int sbBeamActive = 0;
static volatile int sbBeamConfirmed = 0;
static pthread_mutex_t sbBeamLock = PTHREAD_MUTEX_INITIALIZER;

// 最近一次 Individual 调用捕获(原版 wake 重申用)。
static void *sbCaptureSelf;
static unsigned int sbCaptureA, sbCaptureB;
static volatile int sbCaptureValid = 0;

// 原版 apply(mode=2)整数公式,逐项照抄反汇编:
// base=(min(255,((b>>24)&FF)+((b>>8)&FF))*0x323264)>>23
// wp=trunc(clamp(width,0,1)*100);分子三段
// {(9000-84wp)*base, wp*base*108, wp*base*80}(两侧不对称),
// 分母 {90,180,180},extra {16,325,170};分子>>4<625 整段
// 省略;q=分子*0xd1b71759>>45;level=min(255,ceil(255q/分母))。
// 持锁调用。count==0 或无 segmentFn 时回退 origIndividual。
static int SBApplyBeamLocked(int gen, void *self,
                             unsigned int a, unsigned int b) {
    if (!segmentFn[gen])
        return origSetIndividual[gen] ?
            origSetIndividual[gen](self, a, b) : 0;
    double w = sbBeamWidth;
    if (!(w >= 0)) w = 0;
    if (w > 1) w = 1;
    long long wp = (long long)(w * 100.0);
    long long sum = (long long)((b >> 24) & 0xFF) +
                    (long long)((b >> 8) & 0xFF);
    if (sum > 255) sum = 255;
    long long base = (sum * 0x323264LL) >> 23;
    long long numer[3] = {(9000 - 84 * wp) * base,
                          wp * base * 108, wp * base * 80};
    static const long long denom[3] = {90, 180, 180};
    static const unsigned long long extraIDs[3] = {16, 325, 170};
    unsigned short levels[3];
    unsigned long long extra[3];
    unsigned char count = 0;
    for (int i = 0; i < 3; i++) {
        if ((numer[i] >> 4) < 625) continue;
        long long q = (numer[i] * 0xd1b71759LL) >> 45;
        long long level = (255 * q + denom[i] - 1) / denom[i];
        if (level > 255) level = 255;
        levels[count] = (unsigned short)level;
        extra[count] = extraIDs[i];
        count++;
    }
    if (count == 0)
        return origSetIndividual[gen] ?
            origSetIndividual[gen](self, a, b) : 0;
    int result = segmentFn[gen](self, a, 0, 0, count, levels, extra);
    SBXProbeLog(@"beam", [NSString stringWithFormat:@"apply gen=%d width=%.3f count=%u levels=%u/%u/%u result=%d", gen, sbBeamWidth, count, count>0?levels[0]:0, count>1?levels[1]:0, count>2?levels[2]:0, result]);
    if (result == 0) sbBeamConfirmed = 1;
    static volatile int logged;
    if (!logged) {
        logged = 1;
        NSLog(@"[Flashlight18Beam] apply gen=%d a=%u b=0x%x "
              @"width=%.3f count=%u levels=%u/%u/%u result=%d",
              gen, a, b, sbBeamWidth, count,
              count > 0 ? levels[0] : 0, count > 1 ? levels[1] : 0,
              count > 2 ? levels[2] : 0, result);
    }
    return result;
}
// wake 重申:op2 以捕获参数构造 segment;op3 调 orig 还原。
static int SBReapplyBeamLocked(void) {
    int gen = sbCaptureGen;
    if (gen < 0 || gen > 1 || !sbCaptureValid) return -1;
    if (sbBeamActive)
        return SBApplyBeamLocked(gen, sbCaptureSelf,
                                 sbCaptureA, sbCaptureB);
    return origSetIndividual[gen] ?
        origSetIndividual[gen](sbCaptureSelf, sbCaptureA, sbCaptureB)
        : -1;
}
static int SBHookSetIndividualGen(int gen, void *self,
                                  unsigned int a, unsigned int b) {
    pthread_mutex_lock(&sbBeamLock);
    sbCaptureSelf = self;
    sbCaptureA = a;
    sbCaptureB = b;
    sbCaptureGen = gen;
    sbCaptureValid = (self && b) ? 1 : 0;
    static volatile int logged;
    if (!logged) {
        logged = 1;
        NSLog(@"[Flashlight18Beam] Individual hit gen=%d a=%u "
              @"b=0x%x active=%d width=%.3f",
              gen, a, b, sbBeamActive, sbBeamWidth);
    }
    int r;
    if (!sbBeamActive || (b & 0xff00ff00u) == 0)
        r = origSetIndividual[gen] ?
            origSetIndividual[gen](self, a, b) : 0;
    else
        r = SBApplyBeamLocked(gen, self, a, b); // 替代,不先调 orig
    pthread_mutex_unlock(&sbBeamLock);
    return r;
}
#define SB_GEN_HOOKS(G) \
static int SBHookSetIndividual##G(void *s, unsigned int a, \
                                  unsigned int b) { \
    return SBHookSetIndividualGen(G, s, a, b); } \
static int SBHookDisableTorch##G(void *s, unsigned int a) { \
    sbBeamConfirmed = 0; sbCaptureValid = 0; \
    return origDisableTorch[G] ? origDisableTorch[G](s, a) : 0; } \
static int SBHookISPClose##G(void *s) { \
    sbBeamConfirmed = 0; sbCaptureValid = 0; \
    return origISPClose[G] ? origISPClose[G](s) : 0; } \
static void SBHookDtorD1##G(void *s) { \
    sbBeamConfirmed = 0; sbBeamActive = 0; sbCaptureValid = 0; \
    if (origDtorD1[G]) origDtorD1[G](s); } \
static void SBHookDtorD2##G(void *s) { \
    sbBeamConfirmed = 0; sbBeamActive = 0; sbCaptureValid = 0; \
    if (origDtorD2[G]) origDtorD2[G](s); }
SB_GEN_HOOKS(0)
SB_GEN_HOOKS(1)

static void SBBeamHandleRequest(void) {
    // handle-recv/reply 限频(前 20 次+每 50 次),拖动 op2
    // 高频不刷爆 300 行探针;peer 拒绝/坏包/打开失败不限频
    // (同内容探针自动去重)。
    static volatile int handleCount;
    int count = ++handleCount;
    BOOL logHandle = count <= 20 || count % 50 == 0;
    NSString *path = SBBeamChannelPath();
    int fd = SBBeamOpenChannel();
    if (fd < 0) {
        SBXProbeLog(@"beam", [NSString stringWithFormat:
            @"handle open-failed path=%@ errno=%d", path, errno]);
        return;
    }
    SBBeamPacket packet;
    memset(&packet, 0, sizeof(packet));
    ssize_t readBytes = pread(fd, &packet, sizeof(packet), 0x40);
    if (readBytes != (ssize_t)sizeof(packet)) {
        SBXProbeLog(@"beam", [NSString stringWithFormat:
            @"handle short-read path=%@ bytes=%zd errno=%d",
            path, readBytes, errno]);
        close(fd);
        return;
    }
    // 校验前先记收到请求:旧版 handle 日志在 peer 校验之后,
    // 校验全拒时永不出现,分不清没收到还是被拒。
    SBBeamReverseHeader(&packet);
    audit_token_t peerToken;
    memcpy(&peerToken, packet.auditToken, sizeof(peerToken));
    if (logHandle)
        SBXProbeLog(@"beam", [NSString stringWithFormat:
            @"handle-recv #%d path=%@ op=%u seq=%u width=%u "
            @"magicOk=%d version=%u peerPid=%d",
            count, path, packet.op, packet.sequence,
            packet.widthMicro, packet.magic == 0x46313842,
            packet.version, (int)peerToken.val[5]]);
    if (!SBBeamPeerIsClient(packet.auditToken)) {
        SBXProbeLog(@"beam", @"handle peer-rejected (see peer line)");
        close(fd);
        return;
    }
    {
        if (packet.magic == 0x46313842 && packet.version == 1 &&
            packet.sequence != 0 && packet.op >= 1 && packet.op <= 3 &&
            packet.widthMicro <= 1000000) {
            SBXProbeLog(@"beam", [NSString stringWithFormat:@"handle op=%u width=%u captureValid=%d gen=%d active=%d confirmed=%d", packet.op, packet.widthMicro, sbCaptureValid, sbCaptureGen, sbBeamActive, sbBeamConfirmed]);
            pthread_mutex_lock(&sbBeamLock);
            switch (packet.op) {
                case 2:
                    sbBeamWidth = packet.widthMicro / 1000000.0f;
                    sbBeamActive = 1;
                    SBReapplyBeamLocked();
                    break;
                case 3:
                    sbBeamActive = 0;
                    sbBeamWidth = 0.5f;
                    sbBeamConfirmed = 0;
                    SBReapplyBeamLocked();
                    break;
                default:
                    break;
            }
            packet.widthMicro =
                (uint32_t)lroundf(sbBeamWidth * 1000000.0f);
            packet.status = sbBeamConfirmed ? 4 : 5;
            pthread_mutex_unlock(&sbBeamLock);
            uint32_t replyOp = packet.op;
            uint32_t replyStatus = packet.status;
            SBBeamOwnAuditToken(packet.auditToken);
            SBBeamReverseHeader(&packet);
            errno = 0;
            ssize_t wrote = pwrite(fd, &packet, sizeof(packet), 0x80);
            int writeErrno = errno;
            if (wrote == (ssize_t)sizeof(packet))
                notify_post("iya.banana.flashlight18/beam-reply");
            if (logHandle || wrote != (ssize_t)sizeof(packet))
                SBXProbeLog(@"beam", [NSString stringWithFormat:
                    @"handle-reply #%d op=%u status=%u write=%zd "
                    @"errno=%d",
                    count, replyOp, replyStatus, wrote, writeErrno]);
        } else {
            SBXProbeLog(@"beam", [NSString stringWithFormat:
                @"handle bad-header path=%@ op=%u seq=%u width=%u "
                @"magicOk=%d version=%u",
                path, packet.op, packet.sequence, packet.widthMicro,
                packet.magic == 0x46313842, packet.version]);
        }
    }
    close(fd);
}

static void SBBeamInstall(void) {
    static BOOL notifyRegistered;
    if (!SBBeamEligible() || !SBBeamSelfCheck()) return;
    if (!notifyRegistered) {
        notifyRegistered = YES;
        char build[64] = {0};
        size_t buildSize = sizeof(build);
        sysctlbyname("kern.osversion", build, &buildSize, NULL, 0);
        const char *csopsVia = "none";
        SBBeamCsopsFnResolved(&csopsVia);
        SBXProbeLog(@"beam", [NSString stringWithFormat:@"candidate=loaded eligible=%d selfCheck=%d channel=%@ csops=%s", SBBeamEligible(), SBBeamSelfCheck(), SBBeamChannelPath(), csopsVia]);
        NSLog(@"[Flashlight18Beam] candidate=loaded build=%s; "
              @"awaiting active beam client",
              build[0] ? build : "unknown");
        dispatch_queue_t queue =
            dispatch_queue_create("iya.banana.flashlight18.media",
                                  DISPATCH_QUEUE_SERIAL);
        int token = 0;
        notify_register_dispatch("iya.banana.flashlight18/beam-wake",
                                 &token, queue,
                                 ^(int t) { SBBeamHandleRequest(); });
    }
    extern void MSHookFunction(void *, void *, void **);
    void (*hookFunction)(void *, void *, void **) = MSHookFunction;
    // 只钩已加载镜像的代际:dlopen磁盘上另一代会钩死代码
    // (旧first-wins钩H13,14Pro实际H16永不触发)。晚加载
    // 由_dyld_register_func_for_add_image补装。
    for (int i = 0; i < 2; i++) {
        if (origSetIndividual[i]) continue;
        int generation = (i == 0) ? 13 : 16;
        char needle[32];
        snprintf(needle, sizeof(needle), "H%dISP.mediacapture",
                 generation);
        BOOL loaded = NO;
        for (uint32_t j = 0; j < _dyld_image_count(); j++) {
            const char *name = _dyld_get_image_name(j);
            if (name && strstr(name, needle)) { loaded = YES; break; }
        }
        if (!loaded) continue;
        char path[96];
        snprintf(path, sizeof(path),
                 "/System/Library/MediaCapture/H%dISP.mediacapture",
                 generation);
        void *handle = dlopen(path, RTLD_LAZY | RTLD_NOLOAD);
        if (!handle) continue;
        NSLog(@"[Flashlight18Beam] hooking loaded H%dISP", generation);
        char symbol[160];
        void *fn;
        void *hooksInd[2] = {(void *)SBHookSetIndividual0,
                             (void *)SBHookSetIndividual1};
        void *hooksDis[2] = {(void *)SBHookDisableTorch0,
                             (void *)SBHookDisableTorch1};
        void *hooksClose[2] = {(void *)SBHookISPClose0,
                               (void *)SBHookISPClose1};
        void *hooksD1[2] = {(void *)SBHookDtorD10,
                            (void *)SBHookDtorD11};
        void *hooksD2[2] = {(void *)SBHookDtorD20,
                            (void *)SBHookDtorD21};
        struct { const char *fmt; void *hook; void **orig; } table[] = {
            {"_ZN6H%dISP12H%dISPDevice27SetIndividualTorchLEDLevelsEjj",
             hooksInd[i], (void **)&origSetIndividual[i]},
            {"_ZN6H%dISP12H%dISPDevice12DisableTorchEj",
             hooksDis[i], (void **)&origDisableTorch[i]},
            {"_ZN6H%dISP12H%dISPDevice17ISPDeviceCloseEv",
             hooksClose[i], (void **)&origISPClose[i]},
            {"_ZN6H%dISP12H%dISPDeviceD1Ev",
             hooksD1[i], (void **)&origDtorD1[i]},
            {"_ZN6H%dISP12H%dISPDeviceD2Ev",
             hooksD2[i], (void **)&origDtorD2[i]},
        };
        for (int k = 0; k < 5; k++) {
            snprintf(symbol, sizeof(symbol), table[k].fmt,
                     generation, generation);
            fn = dlsym(handle, symbol);
            if (fn && !*table[k].orig)
                hookFunction(fn, table[k].hook, table[k].orig);
        }
        // Segment 只取指针不钩(原版同);apply 时直接调用。
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDevice24SetSegmentTorchLEDLevelsEjhhhPKtPKy",
                 generation, generation);
        segmentFn[i] = (SBSetSegmentFn)dlsym(handle, symbol);
        NSLog(@"[Flashlight18Beam] H%d installed ind=%p seg=%p "
              @"dis=%p close=%p", generation,
              (void *)origSetIndividual[i], (void *)segmentFn[i],
              (void *)origDisableTorch[i], (void *)origISPClose[i]);
    }
}

static void SBBeamImageAdded(const struct mach_header *mh,
                             intptr_t slide) {
    (void)mh; (void)slide;
    SBBeamInstall();
}
__attribute__((constructor)) static void SBBeamCtor(void) {
    @autoreleasepool {
        NSString *name = [NSProcessInfo processInfo].processName ?: @"";
        if (![name isEqualToString:@"mediaserverd"]) return;
        SBBeamInstall();
        // ISP 镜像晚加载:新镜像加入时重试补装(原版同)。
        _dyld_register_func_for_add_image(SBBeamImageAdded);
    }
}
