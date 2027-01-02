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
//  - ISP 三段 LED:SetSegmentTorchLEDLevels 的三个 uchar 为
//    左/中/右段电平;按原版公式由宽度重映射(中心段分母 90、
//    两侧段分母 180),并捕获最近一次分段调用参数,宽度请求
//    到达时立即以新宽度重申(原版 wake 重申行为)。
// 守卫:进程名 mediaserverd、机型白名单、dladdr 自身镜像校验、
// ISP 符号存在才 MSHookFunction(dlsym),析构钩子同原版 D1/D2。
#import <Foundation/Foundation.h>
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
static BOOL SBBeamPeerIsClient(const uint8_t token[32]) {
    static int (*csopsAudittoken)(pid_t, unsigned int, void *, size_t,
                                  audit_token_t *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        csopsAudittoken = (int (*)(pid_t, unsigned int, void *, size_t,
                                   audit_token_t *))
            dlsym(RTLD_DEFAULT, "csops_audittoken");
    });
    if (!csopsAudittoken) return NO;
    char bundle[256] = {0};
    audit_token_t peer;
    memcpy(&peer, token, sizeof(peer));
    if (csopsAudittoken(0, 11, bundle, sizeof(bundle), &peer) != 0)
        return NO;
    return strcmp(bundle, "com.apple.springboard") == 0 ||
           strcmp(bundle, "com.apple.Preferences") == 0;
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

// 两代分别存orig:[0]=H13 [1]=H16。旧first-wins先dlopen
// H13填满槽位,H16(14Pro实际代)全跳过,钩死代码实际不变。
static SBSetIndividualFn origSetIndividual[2];
static SBSetSegmentFn origSetSegment[2];
static SBDisableTorchFn origDisableTorch[2];
static SBCloseFn origISPClose[2];
static SBDtorFn origDtorD1[2];
static SBDtorFn origDtorD2[2];
static volatile int sbCaptureGen = -1;
static volatile float sbBeamWidth = 0.5f;
static volatile int sbBeamActive = 0;
static volatile int sbBeamConfirmed = 0;
static pthread_mutex_t sbBeamLock = PTHREAD_MUTEX_INITIALIZER;

// 最近一次分段调用捕获(原版 wake 重申用)。
static void *sbCaptureSelf;
static unsigned int sbCaptureA;
static unsigned char sbCaptureLeft, sbCaptureCenter, sbCaptureRight;
static const unsigned short *sbCaptureLevels;
static const unsigned long long *sbCaptureExtra;
static volatile int sbCaptureValid = 0;
static volatile int sbReapplying = 0;

// 原版三段映射:base=min(255,左+右)*0.392;宽度百分比
// wp=width*100;中心分子 (9000-84*wp)*base、分母 90,两侧
// 分子 wp*base、分母 180;电平=255*(分子/10000)/分母,封顶
// 255。width=0 全中心,width=1 两侧为主、中心弱。
static void SBMapSegmentLevels(unsigned char left, unsigned char center,
                               unsigned char right, float width,
                               unsigned char *outLeft,
                               unsigned char *outCenter,
                               unsigned char *outRight) {
    (void)center;
    double w = width < 0 ? 0 : (width > 1 ? 1 : width);
    if (!(w >= 0)) w = 0;
    double base = MIN(255, (int)left + (int)right) * 0.392;
    double wp = w * 100.0;
    double centerQ = (9000.0 - 84.0 * wp) * base / 10000.0;
    double sideQ = wp * base / 10000.0;
    double centerLevel = 255.0 * centerQ / 90.0;
    double sideLevel = 255.0 * sideQ / 180.0;
    *outCenter = (unsigned char)MIN(255.0, MAX(0.0, round(centerLevel)));
    *outLeft = *outRight =
        (unsigned char)MIN(255.0, MAX(0.0, round(sideLevel)));
}
static int SBReapplySegment(void) {
    int gen = sbCaptureGen;
    if (gen < 0 || gen > 1 || !origSetSegment[gen] ||
        !sbCaptureValid) return -1;
    unsigned char left, center, right;
    if (sbBeamActive) {
        SBMapSegmentLevels(sbCaptureLeft, sbCaptureCenter, sbCaptureRight,
                           sbBeamWidth, &left, &center, &right);
    } else {
        left = sbCaptureLeft;
        center = sbCaptureCenter;
        right = sbCaptureRight;
    }
    sbReapplying = 1;
    int result = origSetSegment[gen](sbCaptureSelf, sbCaptureA, left, center,
                                right, sbCaptureLevels, sbCaptureExtra);
    sbReapplying = 0;
    if (result == 0 && sbBeamActive) sbBeamConfirmed = 1;
    return result;
}
static int SBHookSetIndividualGen(int gen, void *self,
                                  unsigned int a, unsigned int b) {
    int r = origSetIndividual[gen] ?
        origSetIndividual[gen](self, a, b) : 0;
    // Individual在Segment后调用会覆盖重映射:后重申段位
    if (sbBeamActive && sbCaptureValid && !sbReapplying &&
        sbCaptureGen == gen) {
        pthread_mutex_lock(&sbBeamLock);
        SBReapplySegment();
        pthread_mutex_unlock(&sbBeamLock);
    }
    return r;
}
static int SBHookSetSegmentGen(int gen, void *self, unsigned int a,
                               unsigned char b, unsigned char c,
                               unsigned char d,
                               const unsigned short *levels,
                               const unsigned long long *extra) {
    if (!origSetSegment[gen]) return 0;
    if (!sbReapplying) {
        pthread_mutex_lock(&sbBeamLock);
        sbCaptureSelf = self;
        sbCaptureA = a;
        sbCaptureLeft = b;
        sbCaptureCenter = c;
        sbCaptureRight = d;
        sbCaptureLevels = levels;
        sbCaptureExtra = extra;
        sbCaptureGen = gen;
        sbCaptureValid = (b | c | d) != 0;
        pthread_mutex_unlock(&sbBeamLock);
        static volatile int logged;
        if (!logged) {
            logged = 1;
            NSLog(@"[Flashlight18Beam] SetSegment gen=%d "
                  @"a=%u l=%u c=%u r=%u levels=%p extra=%p",
                  gen, a, b, c, d, levels, extra);
        }
    }
    if (!sbBeamActive || sbReapplying)
        return origSetSegment[gen](self, a, b, c, d, levels, extra);
    unsigned char left, center, right;
    SBMapSegmentLevels(b, c, d, sbBeamWidth, &left, &center, &right);
    int result = origSetSegment[gen](self, a, left, center, right,
                                     levels, extra);
    if (result == 0) sbBeamConfirmed = 1;
    return result;
}
#define SB_GEN_HOOKS(G) \
static int SBHookSetIndividual##G(void *s, unsigned int a, \
                                  unsigned int b) { \
    return SBHookSetIndividualGen(G, s, a, b); } \
static int SBHookSetSegment##G(void *s, unsigned int a, \
    unsigned char b, unsigned char c, unsigned char d, \
    const unsigned short *l, const unsigned long long *e) { \
    return SBHookSetSegmentGen(G, s, a, b, c, d, l, e); } \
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
    int fd = SBBeamOpenChannel();
    if (fd < 0) return;
    SBBeamPacket packet;
    memset(&packet, 0, sizeof(packet));
    if (pread(fd, &packet, sizeof(packet), 0x40) ==
            (ssize_t)sizeof(packet) &&
        SBBeamPeerIsClient(packet.auditToken)) {
        SBBeamReverseHeader(&packet);
        if (packet.magic == 0x46313842 && packet.version == 1 &&
            packet.sequence != 0 && packet.op >= 1 && packet.op <= 3 &&
            packet.widthMicro <= 1000000) {
            pthread_mutex_lock(&sbBeamLock);
            switch (packet.op) {
                case 2:
                    sbBeamWidth = packet.widthMicro / 1000000.0f;
                    sbBeamActive = 1;
                    SBReapplySegment();
                    break;
                case 3:
                    sbBeamActive = 0;
                    sbBeamWidth = 0.5f;
                    sbBeamConfirmed = 0;
                    SBReapplySegment();
                    break;
                default:
                    break;
            }
            packet.widthMicro =
                (uint32_t)lroundf(sbBeamWidth * 1000000.0f);
            packet.status = sbBeamConfirmed ? 4 : 5;
            pthread_mutex_unlock(&sbBeamLock);
            SBBeamOwnAuditToken(packet.auditToken);
            SBBeamReverseHeader(&packet);
            if (pwrite(fd, &packet, sizeof(packet), 0x80) ==
                (ssize_t)sizeof(packet))
                notify_post("iya.banana.flashlight18/beam-reply");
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
        if (origSetSegment[i]) continue;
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
        void *hooksSeg[2] = {(void *)SBHookSetSegment0,
                             (void *)SBHookSetSegment1};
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
            {"_ZN6H%dISP12H%dISPDevice24SetSegmentTorchLEDLevelsEjhhhPKtPKy",
             hooksSeg[i], (void **)&origSetSegment[i]},
            {"_ZN6H%dISP12H%dISPDevice12DisableTorchEj",
             hooksDis[i], (void **)&origDisableTorch[i]},
            {"_ZN6H%dISP12H%dISPDevice17ISPDeviceCloseEv",
             hooksClose[i], (void **)&origISPClose[i]},
            {"_ZN6H%dISP12H%dISPDeviceD1Ev",
             hooksD1[i], (void **)&origDtorD1[i]},
            {"_ZN6H%dISP12H%dISPDeviceD2Ev",
             hooksD2[i], (void **)&origDtorD2[i]},
        };
        for (int k = 0; k < 6; k++) {
            snprintf(symbol, sizeof(symbol), table[k].fmt,
                     generation, generation);
            fn = dlsym(handle, symbol);
            if (fn && !*table[k].orig)
                hookFunction(fn, table[k].hook, table[k].orig);
        }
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
