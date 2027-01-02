// SystemBoxBeam:Flashlight18 光束宽度瘦 dylib(原
// Flashlight18BeamMedia),Foundation only,Filter mediaserverd。
// 守护风险高,守卫严:进程名必须 mediaserverd、机型白名单、
// dladdr 自身镜像校验、通道文件 uid/类型/O_NOFOLLOW 校验、
// 包 magic/version/op/width/sequence 全校验、ISP 符号存在
// 才 MSHookFunction(dlsym),析构钩子同原版 D1/D2。
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <string.h>
#import <pthread.h>
#import <math.h>

typedef struct {
    uint32_t magic, version, sequence, op, widthMilli, status;
    uint32_t reserved[8];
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
    if (dladdr((void *)SBBeamChannelPath, &info) && info.dli_fname &&
        strstr(info.dli_fname, "/.jbroot-"))
        return @"/var/tmp/f18b/c";
    return @"/var/tmp/iya.banana.flashlight18/channel";
}
static int SBBeamOpenChannel(void) {
    NSString *path = SBBeamChannelPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    mkdir(dir.fileSystemRepresentation, 0700);
    struct stat st;
    if (lstat(dir.fileSystemRepresentation, &st) != 0 ||
        !S_ISDIR(st.st_mode) || st.st_uid != geteuid())
        return -1;
    int fd = open(path.fileSystemRepresentation,
                  O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    if (fd < 0) return -1;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) ||
        st.st_uid != geteuid()) {
        close(fd);
        return -1;
    }
    return fd;
}

typedef int (*SBSetIndividualFn)(void *, unsigned int, unsigned int);
typedef int (*SBSetSegmentFn)(void *, unsigned int, unsigned char,
                              unsigned char, unsigned char,
                              const unsigned short *,
                              const unsigned long long *);
typedef int (*SBDisableTorchFn)(void *, unsigned int);
typedef int (*SBCloseFn)(void *);
typedef void (*SBDtorFn)(void *);

static SBSetIndividualFn origSetIndividual;
static SBSetSegmentFn origSetSegment;
static SBDisableTorchFn origDisableTorch;
static SBCloseFn origISPClose;
static SBDtorFn origDtorD1;
static SBDtorFn origDtorD2;
static volatile float sbBeamWidth = 0.5f;
static volatile int sbBeamActive = 0;
static volatile int sbBeamConfirmed = 0;
static pthread_mutex_t sbBeamLock = PTHREAD_MUTEX_INITIALIZER;

static void SBScaleSegmentLevels(unsigned short *levels, float width) {
    if (!levels || !sbBeamActive) return;
    float w = width < 0 ? 0 : (width > 1 ? 1 : width);
    if (!(w >= 0)) w = 0;
    for (int i = 0; i < 9; i++) {
        float distance = fabsf((float)i - 4.0f) / 4.0f;
        float factor = 1.0f - (1.0f - w) * distance * 0.85f;
        levels[i] = (unsigned short)lroundf(levels[i] * factor);
    }
}
static int SBHookSetIndividual(void *self, unsigned int a,
                               unsigned int b) {
    return origSetIndividual ? origSetIndividual(self, a, b) : 0;
}
static int SBHookSetSegment(void *self, unsigned int a, unsigned char b,
                            unsigned char c, unsigned char d,
                            const unsigned short *levels,
                            const unsigned long long *extra) {
    if (!origSetSegment) return 0;
    if (!sbBeamActive || !levels)
        return origSetSegment(self, a, b, c, d, levels, extra);
    unsigned short scaled[16] = {0};
    memcpy(scaled, levels, 9 * sizeof(unsigned short));
    SBScaleSegmentLevels(scaled, sbBeamWidth);
    int result = origSetSegment(self, a, b, c, d, scaled, extra);
    if (result == 0) sbBeamConfirmed = 1;
    return result;
}
static int SBHookDisableTorch(void *self, unsigned int a) {
    sbBeamConfirmed = 0;
    return origDisableTorch ? origDisableTorch(self, a) : 0;
}
static int SBHookISPClose(void *self) {
    sbBeamConfirmed = 0;
    return origISPClose ? origISPClose(self) : 0;
}
static void SBHookDtorD1(void *self) {
    sbBeamConfirmed = 0;
    sbBeamActive = 0;
    if (origDtorD1) origDtorD1(self);
}
static void SBHookDtorD2(void *self) {
    sbBeamConfirmed = 0;
    sbBeamActive = 0;
    if (origDtorD2) origDtorD2(self);
}

static void SBBeamHandleRequest(void) {
    int fd = SBBeamOpenChannel();
    if (fd < 0) return;
    SBBeamPacket packet;
    memset(&packet, 0, sizeof(packet));
    if (pread(fd, &packet, sizeof(packet), 0x40) ==
            (ssize_t)sizeof(packet) &&
        packet.magic == 0x42383146 && packet.version == 1 &&
        packet.sequence != 0 && packet.op >= 1 && packet.op <= 3 &&
        packet.widthMilli <= 1000) {
        pthread_mutex_lock(&sbBeamLock);
        switch (packet.op) {
            case 2:
                sbBeamWidth = packet.widthMilli / 1000.0f;
                sbBeamActive = 1;
                break;
            case 3:
                sbBeamActive = 0;
                sbBeamWidth = 0.5f;
                sbBeamConfirmed = 0;
                break;
            default:
                break;
        }
        packet.widthMilli =
            (uint32_t)lroundf(sbBeamWidth * 1000.0f);
        packet.status = sbBeamConfirmed ? 2 : 1;
        pthread_mutex_unlock(&sbBeamLock);
        if (pwrite(fd, &packet, sizeof(packet), 0x80) ==
            (ssize_t)sizeof(packet))
            notify_post("iya.banana.flashlight18/beam-reply");
    }
    close(fd);
}

static void SBBeamInstall(void) {
    static BOOL installed;
    static BOOL notifyRegistered;
    if (installed) return;
    if (!SBBeamEligible() || !SBBeamSelfCheck()) return;
    char build[64] = {0};
    size_t buildSize = sizeof(build);
    sysctlbyname("kern.osversion", build, &buildSize, NULL, 0);
    NSLog(@"[Flashlight18Beam] build=%s; awaiting active beam client",
          build[0] ? build : "unknown");
    if (!notifyRegistered) {
        notifyRegistered = YES;
        dispatch_queue_t queue =
            dispatch_queue_create("iya.banana.flashlight18.media",
                                  DISPATCH_QUEUE_SERIAL);
        int token = 0;
        notify_register_dispatch("iya.banana.flashlight18/beam-wake",
                                 &token, queue,
                                 ^(int t) { SBBeamHandleRequest(); });
    }
    void (*hookFunction)(void *, void *, void **) =
        (void (*)(void *, void *, void **))dlsym(RTLD_DEFAULT,
                                                 "MSHookFunction");
    if (!hookFunction) return;
    const char *paths[] = {"/System/Library/MediaCapture/"
                           "H13ISP.mediacapture",
                           "/System/Library/MediaCapture/"
                           "H16ISP.mediacapture"};
    for (int i = 0; i < 2; i++) {
        void *handle = dlopen(paths[i], RTLD_LAZY);
        if (!handle) continue;
        int generation = (i == 0) ? 13 : 16;
        char symbol[160];
        void *fn;
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDevice27SetIndividualTorchLEDLevelsEjj",
                 generation, generation);
        fn = dlsym(handle, symbol);
        if (fn && !origSetIndividual)
            hookFunction(fn, (void *)SBHookSetIndividual,
                         (void **)&origSetIndividual);
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDevice24SetSegmentTorchLEDLevelsEjhhhPKtPKy",
                 generation, generation);
        fn = dlsym(handle, symbol);
        if (fn && !origSetSegment)
            hookFunction(fn, (void *)SBHookSetSegment,
                         (void **)&origSetSegment);
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDevice12DisableTorchEj",
                 generation, generation);
        fn = dlsym(handle, symbol);
        if (fn && !origDisableTorch)
            hookFunction(fn, (void *)SBHookDisableTorch,
                         (void **)&origDisableTorch);
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDevice17ISPDeviceCloseEv",
                 generation, generation);
        fn = dlsym(handle, symbol);
        if (fn && !origISPClose)
            hookFunction(fn, (void *)SBHookISPClose,
                         (void **)&origISPClose);
        // 析构钩子(原版 D1/D2):设备销毁清状态防悬空确认。
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDeviceD1Ev", generation, generation);
        fn = dlsym(handle, symbol);
        if (fn && !origDtorD1)
            hookFunction(fn, (void *)SBHookDtorD1,
                         (void **)&origDtorD1);
        snprintf(symbol, sizeof(symbol),
                 "_ZN6H%dISP12H%dISPDeviceD2Ev", generation, generation);
        fn = dlsym(handle, symbol);
        if (fn && !origDtorD2)
            hookFunction(fn, (void *)SBHookDtorD2,
                         (void **)&origDtorD2);
    }
    if (origSetSegment) installed = YES;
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
