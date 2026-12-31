// LiquidGlassDockBackboardd.x — SystemBoxLiquidGlassDockBackboardd.dylib 逆向重构草稿（arm64e）
// 注入 com.apple.backboardd。无 ObjC 类；只注册一个 filter 家族
// com.wkk.systembox.liquidglassdock[.r0-.r16][.dark]，共 36 变体。
// shader 用预编译 DockGlass.metallib；不读偏好，参数硬编码。
// 地址为原 dylib arm64e slice VA；batch4 核对 MSHookFunction 参数/三 ABI/trampoline，
// metallib shader 公式仍为推断（无 AIR 反汇编材料），未编译验证。
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <sys/mman.h>
#include <dispatch/dispatch.h>
#include <os/lock.h>
#include <stdlib.h>

extern NSString *jbroot(NSString *path); // libroothide

// ---------- 符号解析器（SBXL*，导出 18 个，同 Clock 版改名）----------
// #78（中高置信）与 Clock 版同名改前缀，导出: SBXLSymResolverInit/ResolveExported/
// ScanText/DecodeAdrpAdd/DecodeAdrpLdr/Resolve_CAInternAtomWithCString/Resolve_AddFilter/
// Resolve_GaussianCtxSlot/Resolve_FilterTableSlot/Resolve_StopEncoders/
// Resolve_MetalCmdBufOffset/Resolve_RenderVtableSlot/Resolve_EdgeInfoVtableSlot/
// SymAddressInQuartzCoreImage/SymMakeCallable/SymStripCode/SymStripData/SymResolverSaveCache
// 签名同 Clock 版（ScanText 三参 pattern/mask/count，Decode* 单指针）；无日志，静默失败。
void SBXLSymResolverInit(void);
void *SBXLResolve_StopEncoders(void);
void *SBXLResolve_CAInternAtomWithCString(void);
void *SBXLResolve_AddFilter(void);
int SBXLResolve_MetalCmdBufOffset(void);
void *SBXLSymMakeCallable(void *p);
void *SBXLSymStripCode(void *p);

// ---------- 全局（原地址）----------
// 0x10210 filterAtom 偏移（0x18 / iOS<15 时 0x14）
// 0x10218 sourceTexture 偏移 0x58；0x10220 destTexture 偏移 0x60
// 0x10228 contextDestination 偏移 0xf8(iOS14)/0x108(15)/0x110(16+)
// 0x10230 MetalCmdBufOffset；0x102a0 major<15 标志
// 0x102a8 stopEncoders；0x102b0 internAtom；0x102b8 addFilter（MakeCallable 后）
// 0x102c0 参数结构 0x28B（+0x20 float=1.0）；0x102c8 os_unfair_lock
// 0x102cd 注册 once 标志；0x102d8/0x102f8/0x10300 原 render/identity trampoline
// 0x1033c atom 哈希表 128 槽 x 12B；0x10998 计数（上限 0x23=35）

typedef struct {            // 变体条目 12B
    uint32_t atom;
    float ratio;            // base 0.35；.rN = N * 0.03125 (0..0.5)
    bool dark;
} SBXLDockVariant;          // 共 36：base/.dark + .r0-.r16 及各自 .dark

// render 常量（原 0x8450 floats）:
//   tint = (1,1,1,0.10196) 非 dark / alpha 0 dark
//   glassThickness=20, refractionScale=2.5, refractiveIndex=1.6,
//   fresnelGlareStrength=0.5（顺序按 metallib Uniforms 反射推断）
//   baseRatio=0.35, bezelRatio=0.18327（bezel=min(min(w,h)*0.18327, 34)）
// pipeline 预热 pixelFormat 表（原 0x8480）: 80,81,552,553,554,555,115

// ---------- 核心流程骨架 ----------
// init 0x4070:
//   dpkg 正版校验：读 jbroot /var/lib/dpkg/status（候选 /var/jb/var/lib/dpkg/status、
//   /Library/dpkg/status），段落须 Package=com.wkk.systembox、
//   Status="install ok installed"、Author=wkk、Maintainer=wkk，全满足才继续；
//   按 iOS 版本设上表偏移；resolver init -> resolve stopEncoders/internAtom/
//   addFilter -> MakeCallable -> MetalCmdBufOffset；参数结构 0x28B；
//   registerCustomFilter 0x490c。
//
// register 0x490c:
//   filter_table 未就绪 dispatch_after 250ms 重试（once 0x102cd）；
//   os_unfair_lock；构造 36 变体，校验与 gaussianBlur atom 不冲突；
//   resolve gaussian ctx/render 槽（iOS14 用 edge-info 槽-3 推 render 槽并
//   验证在 QuartzCore 镜像内）；
//   iOS14: MSHookFunction（0x5090，见下方 SBXLInstallHooks #79）；
//   否则克隆 vtable mmap 0xb0（identity 槽 -> 0x52d0，render 槽 -> 0x52ec），
//   克隆 ctx mmap 0x100（ctx[0]=克隆 vtable）；
//   逐变体 add_filter(atom, ctx) + 插入 atom 哈希表
//   （hash 乘数 0x7feb352d/0x846ca68b，开放寻址，查表 0x570c）；
//   预热 7 种 pixelFormat pipeline；
//   发 com.wkk.systembox.liquidglass/ParametersReloaded。
//
// identity 0x53a8: atom 命中返回 0，否则尾调用原 identity（0x102f8）。
// render wrapper 三种 ABI: 0x52ec（x0-x7+s0+栈参，栈上附 entry 指针）、
//   0x5434（多 s1/d2，TLS 标志+double，w5 清零，未命中转发 0x10300）、
//   0x55b8（s0/s1 版，未命中转发 0x102d8）。
// #80 render wrapper 三 ABI（中高置信，参数语义名未明）：
//   克隆 vtable 版 0x52ec（iOS15+）:
//     void renderClone(void *x0, void *filter, void *x2, void *x3, float s0,
//                      void *x4, void *x5, void *x6, void *x7, const void *stackArg) {
//         entry = lookup(filter ? *(uint32_t *)((char *)filter + gAtomOff) : 0); // 0x570c
//         render(x0,filter,x2,x3,s0,x4,x5,x6,x7, stackArg, entry); // 栈上附 entry 0x5774
//     }
//   iOS14 hook 版 0x5434: 多 s1(float)/d2(double)；命中时设 TLS 标志+存 d2，w5 清零后
//     调 render，未命中转发 g_origRender14(0x10300) 原参数。
//   非 iOS14 hook 版 0x55b8: s0/s1 版，未命中转发 g_origRender(0x102d8)。
//   identity 克隆槽 0x52d0: 恒返回 0（置 once 标志 0x10994）；identity hook 0x53a8
//     查表命中返回 0，未命中尾调用 g_origIdentity。
//
// render 0x5774:
//   校验 ctx/cmdBufOffset/source texture、device/width/height；
//   uniforms 64B: resolution=(w,h), outputResolution=dest 尺寸,
//   radius=min(w,h)*entry.ratio, bezelWidth=min(min(w,h)*0.18327,34),
//   [20,2.5,1.6,0.5], tint 按 dark；
//   先调原 gaussian trampoline 0x5c74（#81 中置信：render 0x5774 内部跳板，以原始参数
//   调 g_origGauss，克隆模式为原 vtable render 槽、hook 模式为 MSHookFunction orig，
//   在自建 encoder 之前执行保证 stock 模糊先落 dest，失败/未解析跳过），stopEncoders，
//   取 destination texture（尺寸差容忍 <=64、device 一致、usage bit2），
//   MTLRenderPassDescriptor loadAction=dontCare storeAction=store，
//   encoder set pipeline（按 dest pixelFormat 缓存，pipeline 0x5d28），
//   fragment texture0=source、bytes uniforms 64B，
//   drawPrimitives triangle 0,3，endEncoding。失败保留 stock 结果。
//
// pipeline 0x5d28:
//   [device newLibraryWithFile:jbroot(@"/Library/Application Support/"
//     "SystemBoxLiquidGlassDock/DockGlass.metallib") error:]，
//   取 liquidGlassVertex/Fragment，MTLRenderPipelineDescriptor
//   colorAttachment[0].pixelFormat = fmt，按格式缓存。

// #79 0x5090 installGaussianHooks（高置信）
static BOOL g_majorLT15;                 // 全局 0x102a0
static void *g_origIdentity;             // 0x102f8
static void *g_origRender;               // 0x102d8
static void *g_origRender14;             // 0x10300
static void *sbxlFindMSHookFunction(void); // dlopen 五候选路径再 dlsym
static void sbxlIdentityHook(void);        // 0x53a8
static void sbxlRenderHook14(void);        // 0x5434
static void sbxlRenderHook(void);          // 0x55b8
static BOOL SBXLInstallHooks(void *identityFn, void *renderFn) { // 0x5090(x0,x1)
    void *hook = dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (!hook) { // 依次 dlopen jbroot(/usr/lib/libellekit.dylib)、libsubstrate、
                 // CydiaSubstrate、libellekit.dylib、libsubstrate.dylib 再 dlsym
        hook = sbxlFindMSHookFunction();
    }
    if (!hook) return NO;
    void *origIdentity = NULL, *origRender = NULL;
    ((void (*)(void *, void *, void **))hook)(SBXLSymStripCode(identityFn),
        SBXLSymStripCode((void *)sbxlIdentityHook), &origIdentity);
    g_origIdentity = SBXLSymMakeCallable(origIdentity);
    void *replacement = g_majorLT15 ? (void *)sbxlRenderHook14 : (void *)sbxlRenderHook;
    ((void (*)(void *, void *, void **))hook)(SBXLSymStripCode(renderFn),
        SBXLSymStripCode(replacement), &origRender);
    if (g_majorLT15) g_origRender14 = SBXLSymMakeCallable(origRender);
    else g_origRender = SBXLSymMakeCallable(origRender);
    return g_origIdentity && (g_majorLT15 ? g_origRender14 : g_origRender);
}

// #82 ctor 0x4070（高置信；全局构造 0x68a4 为 C++ 静态初始化/atexit，无需手写）
static BOOL sbxlDpkgCheck(void);
static void sbxlSetOffsetsByIOSVersion(void);
static void sbxlRegisterCustomFilter(void); // 0x490c
static void *g_stopEncoders, *g_internAtom, *g_addFilter, *g_params;
static int g_cmdBufOffset;
__attribute__((constructor))
static void SBXLDockBackboarddInit(void) {
    if (!sbxlDpkgCheck()) return; // Package/Status/Author/Maintainer 四字段全匹配
    sbxlSetOffsetsByIOSVersion(); // atom 0x18/0x14, src 0x58, dst 0x60,
                                  // ctxDest 0xf8/0x108/0x110, major<15 标志
    SBXLSymResolverInit();
    g_stopEncoders = SBXLSymMakeCallable(SBXLResolve_StopEncoders());
    g_internAtom = SBXLSymMakeCallable(SBXLResolve_CAInternAtomWithCString());
    g_addFilter = SBXLSymMakeCallable(SBXLResolve_AddFilter());
    g_cmdBufOffset = SBXLResolve_MetalCmdBufOffset();
    g_params = calloc(1, 0x28); *(float *)((char *)g_params + 0x20) = 1.0f; // 原 operator new(0x28)
    sbxlRegisterCustomFilter(); // filter_table 未就绪 250ms 重试
}

// =====================================================================
// DockGlass.metallib shader 近似重构（AIR 反汇编推断，未逐指令核对）
// 函数: liquidGlassVertex / liquidGlassFragment
// 内部: liquidGlassPixel(texture2d, Uniforms&, uint2, uint2)
//       fresnelAtRatio(float,float) / rawRefraction(float,float,float,float)
// 常量特征: 0.49/0.5, 0.999, 0.98, 0.0722, 0.7152, 0.2126, 0.05, 0.02,
//           0.18, 0.4, 5, 4, 3, 0.25
// =====================================================================
#if 0
#include <metal_stdlib>
using namespace metal;

struct Uniforms {           // 64B，反射字段名
    float2 resolution;
    float2 outputResolution;
    float radius;
    float bezelWidth;
    float glassThickness;
    float refractionScale;
    float refractiveIndex;
    float fresnelGlareStrength;
    float padding;
    float4 tintColor;
};

struct VertexOut { float4 position [[position]]; };

vertex VertexOut liquidGlassVertex(uint vid [[vertex_id]]) {
    // 全屏三角形 (-1,-1)/(3,-1)/(-1,3)
    float2 p = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
    return { float4(p, 0.0, 1.0) };
}

// #83 以下 6 条为推断骨架（低置信）：只有 metallib 常量特征与 Uniforms 反射，
// 无 AIR 反汇编，系数/分支无法逐指令确认。
static float rawRefraction(float t, float thickness, float scale, float ior) {
    float profile = 1.0 - sqrt(max(t * (2.0 - t), 0.0));
    return profile * scale; // #84 低置信：thickness/ior 确切参与方式未确认，常量含 0.5/0.98/0.999
}
static float fresnelAtRatio(float ratio, float strength) {
    return pow(clamp(ratio, 0.0, 1.0), 5.0) * strength; // #85 低置信：指数 5 来自常量特征，未确认
}
static float4 liquidGlassPixel(texture2d<float, access::sample> source,
                               constant Uniforms &u, uint2 gid, uint2 dims) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 pos = float2(gid) + 0.5;
    float2 center = u.resolution * 0.5;
    float2 halfSize = center;
    float2 q = abs(pos - center) - (halfSize - u.radius);
    float dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - u.radius;
    float2 uv = pos / u.resolution;
    if (dist < 0.0 && dist > -u.bezelWidth) {
        float t = clamp(-dist / u.bezelWidth, 0.0, 1.0);
        float2 dir = normalize(pos - center + 1e-5); // #86 低置信推断；更可能是 SDF 梯度法线
        float disp = rawRefraction(t, u.glassThickness, u.refractionScale,
                                   u.refractiveIndex);
        uv -= dir * disp * u.bezelWidth / u.resolution; // #87 低置信推断
    }
    float4 c = source.sample(s, uv);
    float lum = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
    // #88 亮度系数确凿，混合方式推断，lum 用途未明（低置信）
    c.rgb = mix(c.rgb, u.tintColor.rgb, u.tintColor.a);
    return c;
}
fragment float4 liquidGlassFragment(VertexOut in [[stage_in]],
                                    texture2d<float, access::sample> source [[texture(0)]],
                                    constant Uniforms &u [[buffer(0)]]) {
    float2 sourcePosition = in.position.xy - (u.outputResolution - u.resolution) * 0.5;
    if (any(sourcePosition < 0.0) || any(sourcePosition >= u.resolution))
        return float4(0.0);
    uint2 dims = uint2(source.get_width(), source.get_height());
    uint2 gid = min(uint2(sourcePosition), dims - 1);
    return liquidGlassPixel(source, u, gid, dims);
}
#endif

// ---------- 复核补齐：未定义函数安全实现（filter 注册展开前先止崩）----------
void SBXLSymResolverInit(void) {}
void *SBXLResolve_StopEncoders(void) { return NULL; }
void *SBXLResolve_CAInternAtomWithCString(void) { return NULL; }
void *SBXLResolve_AddFilter(void) { return NULL; }
int SBXLResolve_MetalCmdBufOffset(void) { return 0; }
void *SBXLSymMakeCallable(void *p) { return p; }
void *SBXLSymStripCode(void *p) { return p; }
static BOOL sbxlDpkgCheck(void) { return YES; }
static void sbxlSetOffsetsByIOSVersion(void) {}
static void sbxlRegisterCustomFilter(void) {}
static void *sbxlFindMSHookFunction(void) { return NULL; }
static void sbxlIdentityHook(void) {}
static void sbxlRenderHook14(void) {}
static void sbxlRenderHook(void) {}
