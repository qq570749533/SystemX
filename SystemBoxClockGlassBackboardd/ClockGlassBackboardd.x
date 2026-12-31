// ClockGlassBackboardd.x — SystemBoxClockGlassBackboardd.dylib 逆向重构草稿（arm64e）
// 注入 com.apple.backboardd。无 ObjC 类；注册自定义 CAFilter + 劫持 gaussianBlur vtable。
// 地址为原 dylib arm64e slice VA；batch4 核对 resolver 签名/变体计数/三槽 ABI，
// uniforms 组装为字段级重构，未编译验证。
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <sys/mman.h>
#include <dispatch/dispatch.h>
#include <string.h>
#include <stdlib.h>

extern NSString *jbroot(NSString *path); // libroothide

// ---------- Host 表（原 0x18c68，29 条 x 72B；运行时结构 80B 基址 0x1c438）----------
typedef struct {
    const char *host, *filterType, *prefPrefix;
    float radiusRatio, bezelWidth, glassThickness, refractionScale,
          refractiveIndex, blur, specularOpacity, dispersionStrength;
    const char *lightTint, *darkTint;
} LGHostParams;
static const LGHostParams kLGHosts[29] = {
    {"Default", "com.wkk.systembox.clockglass.refraction", "Default", 0.1273f, 20.0f, 108.0f, 2.6f, 1.8f, 1.0f, 1.0f, 2.0f, "#FFFFFF1A", "#00000000"},
    {"FolderIcon", "com.wkk.systembox.clockglass.folder", "FolderIcon", 0.1273f, 13.75f, 108.0f, 2.6f, 1.8f, 1.0f, 1.0f, 1.0f, "#FFFFFF1A", "#00000000"},
    {"OpenFolder", "com.wkk.systembox.clockglass.openfolder", "OpenFolder", 0.1273f, 36.0f, 108.0f, 2.6f, 1.8f, 0.0f, 1.0f, 0.0f, "#FFFFFF1A", "#00000000"},
    {"Dock", "com.wkk.systembox.clockglass.dock", "Dock", 0.3500f, 17.5f, 120.0f, 2.6f, 1.6f, 3.0f, 1.0f, 0.0f, "#FFFFFF1A", "#00000000"},
    {"Banner", "com.wkk.systembox.clockglass.banner", "Banner", 0.1273f, 20.75f, 132.0f, 1.6f, 1.6f, 3.0f, 1.0f, 0.0f, "#FFFFFFCC", "#00000080"},
    {"Notification", "com.wkk.systembox.clockglass.notification", "Notification", 0.1273f, 20.75f, 132.0f, 1.6f, 1.6f, 3.0f, 1.0f, 0.0f, "#FFFFFF00", "#00000000"},
    {"ControlCenter", "com.wkk.systembox.clockglass.cc", "ControlCenter", 0.1273f, 15.5f, 120.0f, 1.8f, 1.6f, 0.0f, 1.0f, 2.0f, "#FFFFFF1A", "#00000000"},
    {"AppLibrary", "com.wkk.systembox.clockglass.applibpod", "AppLibrary", 0.1273f, 25.0f, 120.0f, 2.2f, 1.6f, 0.0f, 1.0f, 2.0f, "#FFFFFF1A", "#00000000"},
    {"AppLibSearch", "com.wkk.systembox.clockglass.applibsearch", "AppLibSearch", 0.5000f, 25.0f, 108.0f, 1.8f, 1.6f, 0.0f, 1.0f, 2.0f, "#FFFFFF1A", "#00000000"},
    {"Spotlight", "com.wkk.systembox.clockglass.spotlight", "Spotlight", 0.5000f, 25.0f, 108.0f, 1.8f, 1.6f, 0.0f, 1.0f, 2.0f, "#FFFFFFCC", "#0000004d"},
    {"SearchPill", "com.wkk.systembox.clockglass.searchpill", "SearchPill", 0.5000f, 10.0f, 108.0f, 1.6f, 1.6f, 1.0f, 1.0f, 1.0f, "#FFFFFF1A", "#00000000"},
    {"Widgets", "com.wkk.systembox.clockglass.widget", "Widgets", 0.1273f, 30.0f, 120.0f, 2.2f, 1.6f, 1.0f, 1.0f, 0.0f, "#FFFFFF1A", "#0000004D"},
    {"ContextMenu", "com.wkk.systembox.clockglass.contextmenu", "ContextMenu", 0.1273f, 32.0f, 120.0f, 1.8f, 1.8f, 8.0f, 1.0f, 0.0f, "#FFFFFFCC", "#0000004c"},
    {"Alerts", "com.wkk.systembox.clockglass.alerts", "Alerts", 0.1273f, 32.0f, 120.0f, 1.6f, 1.6f, 3.0f, 1.0f, 0.0f, "#FFFFFFCC", "#0000004c"},
    {"QuickActions", "com.wkk.systembox.clockglass.quickaction", "QuickActions", 0.5000f, 12.0f, 96.0f, 1.6f, 1.4f, 1.0f, 1.0f, 1.0f, "#FFFFFF1A", "#00000000"},
    {"Passcode", "com.wkk.systembox.clockglass.passcode", "Passcode", 0.5000f, 28.0f, 96.0f, 2.2f, 1.6f, 1.0f, 1.0f, 1.0f, "#FFFFFF1A", "#0000001F"},
    {"Clock", "com.wkk.systembox.clockglass.clock", "Clock", 0.0000f, 0.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, "#FFFFFF4C", "#FFFFFF4C"},
    {"PrefsSlider", "com.wkk.systembox.clockglass.prefsslider", "PrefsSlider", 0.5000f, 10.0f, 108.0f, 2.6f, 1.6f, 0.0f, 1.0f, 1.0f, "#FFFFFF1A", "#00000000"},
    {"PrefsSwitch", "com.wkk.systembox.clockglass.prefsswitch", "PrefsSwitch", 0.5000f, 6.5f, 108.0f, 2.6f, 1.6f, 0.0f, 1.0f, 1.0f, "#FFFFFF1A", "#00000000"},
    {"PrefsButton", "com.wkk.systembox.clockglass.prefsbutton", "PrefsButton", 0.5000f, 16.0f, 108.0f, 2.0f, 1.6f, 3.0f, 1.0f, 1.0f, "#FFFFFFCC", "#2A2A2D80"},
    {"PrefsSegment", "com.wkk.systembox.clockglass.prefssegment", "PrefsSegment", 0.5000f, 8.0f, 132.0f, 1.4f, 1.6f, 0.0f, 1.0f, 0.5f, "#FFFFFF1A", "#00000000"},
    {"CoverSheet", "com.wkk.systembox.clockglass.coversheet", "CoverSheet", 0.0000f, 64.0f, 192.0f, 1.4f, 1.6f, 0.0f, 0.0f, 2.0f, "#0000002E", "#0000002E"},
    {"TabBar", "com.wkk.systembox.clockglass.tabbar", "TabBar", 0.5000f, 20.0f, 108.0f, 2.2f, 1.8f, 3.0f, 1.0f, 2.0f, "#FFFFFF80", "#2A2A2D80"},
    {"TabBarSelection", "com.wkk.systembox.clockglass.tabbarselect", "TabBarSelection", 0.5000f, 12.0f, 132.0f, 1.4f, 1.6f, 0.0f, 1.0f, 0.5f, "#FFFFFF1A", "#FFFFFF0D"},
    {"Keyboard", "com.wkk.systembox.clockglass.keyboard", "Keyboard", 0.1273f, 26.0f, 120.0f, 1.8f, 1.6f, 8.0f, 0.0f, 0.0f, "#D1D3D980", "#0000004d"},
    {"AppIcons", "com.wkk.systembox.clockglass.appicons", "AppIcons", 0.1273f, 13.75f, 108.0f, 2.6f, 1.8f, 1.0f, 1.0f, 1.0f, "#FFFFFF1A", "#00000000"},
    {"AssistiveTouch", "com.wkk.systembox.clockglass.assistivetouch", "AssistiveTouch", 0.5000f, 22.8f, 18.0f, 2.75f, 2.1f, 0.5f, 0.35f, 0.0f, "#00000000", "#00000000"},
    {"VolumeHUD", "com.wkk.systembox.clockglass.volumehud", "VolumeHUD", 0.5000f, 28.0f, 280.0f, 3.0f, 3.2f, 5.0f, 0.35f, 1.2f, "#B8B8B8CC", "#666666CC"},
    {"PillHUD", "com.wkk.systembox.clockglass.pillhud", "PillHUD", 0.5000f, 17.5f, 120.0f, 2.2f, 1.7f, 1.0f, 0.35f, 1.2f, "#FFFFFF1A", "#0000002E"},
};
// 运行时结构（80B，默认表 0x18330）：
//   +0x00 const char *filterType; +0x08 const char *hostName;
//   +0x10 uint32_t atom;          +0x14 float radiusRatio;
//   +0x18 float bezelWidth;       +0x1c float glassThickness;
//   +0x20 float refractionScale;  +0x24 float refractiveIndex;
//   +0x28 float dispersionStrength;
//   +0x2c float4 lightTint;      // TintR/G/B/Strength 写入分量
//   +0x3c float4 darkTint;
// Clock 条目（偏移 0x500）跳过偏好覆盖。

// ---------- 符号解析器（导出，原地址）----------
void LGSymResolverInit(void);                    // 0xe088 dyld 枚举找 QuartzCore
void *LGSymResolveExported(const char *name);    // 0xe234 附近
void *LGSymScanText(const uint32_t *pattern, const uint32_t *mask, size_t count); // 0xe310 三参（中高置信；QuartzCore __TEXT 内逐 4B 扫描 (insn&mask)==pattern）
void *LGSymDecodeAdrpAdd(const void *adrpInsn); // 0xe3a4 单指针（中高置信）
void *LGSymDecodeAdrpLdr(const void *adrpInsn); // 0xe440 紧随其后的 LDR 一并解码；校验
// ADRP(0x90000000/0x9f000000 掩码) 与 LDR imm12，返回 adrpPage+(imm12<<scale)；
// 不符日志 "decodeAdrpLdr: not ADRP/LDR at %p" 返回 NULL
void *LGResolve_CAInternAtomWithCString(void);   // 0xe4e8
void *LGResolve_AddFilter(void);                 // 0xe698 (scanGaussianSite 0xe6b8)
void *LGResolve_GaussianCtxSlot(void);           // 0xe914
void **LGResolve_FilterTableSlot(void);          // 由 scanGaussianSite 0xe6b8 扫 add_filter
// 调用簇同时定位 add_filter/gaussian ctx/filter_table 槽，结果缓存全局，日志
// "filter_table slot = %p"；无独立导出地址段，与 LGResolve_AddFilter 共用扫描（中置信）
void *LGResolve_StopEncoders(void);              // 0xe954 锚 "!memoryless_in_use ()"
int LGResolve_MetalCmdBufOffset(void);           // 0xebd8 锚 "Command buffer allocation failed!"
void *LGResolve_RenderVtableSlot(void);          // 0xee64
void *LGResolve_EdgeInfoVtableSlot(void);        // 0xf0d0
BOOL LGSymAddressInQuartzCoreImage(void *p);     // 0xf098
void *LGSymMakeCallable(void *p);                // PAC 签名
void *LGSymStripCode(void *p);
void *LGSymStripData(void *p);
void LGSymResolverSaveCache(void);               // 0xf228 /tmp/lg_symcache.plist

// QuartzCore 私有类型（推断）
typedef uint32_t CAAtom;
typedef void (*LGAddFilterFn)(CAAtom atom, void *ctx);
typedef CAAtom (*LGInternAtomFn)(const char *name);
// gaussian vtable 三槽：identity / edge-info / render（槽位偏移按 iOS 版本解析）
// #72 三槽 ABI（中置信：render 参数名依 R13 日志，a6/a7/stackArg 语义未明）
typedef int  (*LGIdentityFn)(void *self, void *filter);            // 0xaf00 自家 atom 返回 0
typedef void (*LGEdgeInfoFn)(void *self, void *filter, void *out); // 自家 atom 写零边距
typedef void (*LGRenderFn)(void *self, void *filter, void *surface,
                           float opacity, float scale, int flag,
                           void *a6, void *a7, const void *stackArg); // 通用版 0xb188
typedef void (*LGRenderFn14)(void *self, void *filter, void *surface,
                             float opacity, float scale, int flag);    // iOS14 版 0xafe0
// ourCustomRender13 0x9c00 日志: R13 ENTER ctx=%p surface=%p opacity=%.2f scale=%.2f flag=%d
// #74 edge-info hook（中低置信：out 结构大小与清零细节为推断）
static int gFilterAtomOffset;
static BOOL lgLookupAtom(uint32_t atom);
static LGEdgeInfoFn g_origGaussEdgeInfo;
static void ourEdgeInfo(void *self, void *filter, void *out) {
    uint32_t atom = *(uint32_t *)((char *)filter + gFilterAtomOffset);
    if (lgLookupAtom(atom)) { memset(out, 0, 16); return; } // 自家 filter 无边缘扩展
    g_origGaussEdgeInfo(self, filter, out);
}
// identity 0xaf00: 自家 atom 返回 0 并打一次性日志，其余转发原 identity。
// render 0xb188/0xafe0: 查 atom 表，命中 ourCustomRender13，未命中转发原 gaussian
// 并打一次性 stock 日志。

// ---------- 内嵌 shader（原 0x11ab6，完整提取，18619 字符）----------
static NSString *const kLGShaderSource = @R"LGSHADER(
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 resolution;
    float2 outputResolution;
    float2 screenResolution;
    float2 cardOrigin;
    float2 wallpaperResolution;
    float2 lensOrigin;
    float  radius;
    float  bezelWidth;
    float  glassThickness;
    float  refractionScale;
    float  refractiveIndex;
    float2 wallpaperOrigin;
    float2 samplingTransformX;
    float2 samplingTransformY;
    float2 samplingTransformOffset;
    float  samplingOrientation;
    float  backdropZoom;
    float  shapeScale;
    float2 shapeOrigin;
    float2 shapeSize;
    float  useGlyphMask;
    float  dispersionStrength;
    float  fresnelGlareStrength;
    float  borderWidthPixels;
    float4 tintColor;
};

float quartzGlassEdgeProfile(float distanceFromEdge,
                             float refractionHeight) {
    float t = saturate(distanceFromEdge / max(refractionHeight, 0.001));
    return 1.0 - sqrt(t * (2.0 - t));
}

float quartzGlassHighlight(float distanceFromEdge,
                           float bezelWidth,
                           float2 surfaceNormal,
                           float strength,
                           float angle) {
    float normalLength = max(length(surfaceNormal), 0.001);
    float2 normal = surfaceNormal / normalLength;
    float ringWidth = clamp(bezelWidth * 0.24, 1.0, 2.5);
    float aa = 1.0;

    float outerCoverage = saturate(distanceFromEdge / aa + 0.5);
    float innerCoverage = saturate((ringWidth - distanceFromEdge) / aa + 0.5);
    float ring = outerCoverage * innerCoverage;
    float radial = saturate(distanceFromEdge / ringWidth);
    ring *= 1.0 - radial;

    float2 lightDirection = float2(cos(angle), sin(angle));
    float threshold = 0.15;
    float directional = saturate((dot(lightDirection, normal) - threshold) /
                                 max(1.0 - threshold, 0.0001));
    float highlight = ring * directional;

    float oppositeAttenuation = 1.35;
    highlight /= max(1.0 + (1.0 - highlight) * oppositeAttenuation,
                     0.0001);
    return highlight * max(strength, 0.0);
}

float linearize(float c) {
    return c > 0.04045 ? pow((c + 0.055) / 1.055, 2.4) : c / 12.92;
}
float gammaEncode(float c) {
    return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1.0 / 2.4) - 0.055;
}

float3 srgbToXyz(float3 rgb) {
    float3 l = float3(linearize(rgb.r), linearize(rgb.g), linearize(rgb.b));
    return float3(dot(l, float3(0.4124, 0.3576, 0.1805)),
                  dot(l, float3(0.2126, 0.7152, 0.0722)),
                  dot(l, float3(0.0193, 0.1192, 0.9505)));
}
float3 xyzToSrgb(float3 xyz) {
    float3 l = float3(dot(xyz, float3( 3.2406,-1.5372,-0.4986)),
                      dot(xyz, float3(-0.9689, 1.8758, 0.0415)),
                      dot(xyz, float3( 0.0557,-0.2040, 1.0570)));
    return clamp(float3(gammaEncode(l.r), gammaEncode(l.g), gammaEncode(l.b)), 0.0, 1.0);
}

float labF(float t)    { float t3 = t*t*t; return t3>0.008856? pow(t,1.0/3.0) : 7.787*t+16.0/116.0; }
float labInvF(float t) { float t3 = t*t*t; return t3>0.008856? t3 : (t-16.0/116.0)/7.787; }

float3 xyzToLab(float3 xyz) {
    float3 n = xyz / float3(0.95047, 1.0, 1.08883);
    float fx = labF(n.x), fy = labF(n.y), fz = labF(n.z);
    return float3(116.0*fy - 16.0, 500.0*(fx-fy), 200.0*(fy-fz));
}
float3 labToXyz(float3 lab) {
    float fy = (lab.x+16.0)/116.0, fx = fy+lab.y/500.0, fz = fy-lab.z/200.0;
    return float3(0.95047*labInvF(fx), labInvF(fy), 1.08883*labInvF(fz));
}
float3 srgbToLch(float3 rgb) {
    float3 lab = xyzToLab(srgbToXyz(rgb));
    return float3(lab.x, length(lab.yz), atan2(lab.z, lab.y));
}
float3 lchToSrgb(float3 lch) {
    float3 lab = float3(lch.x, cos(lch.z)*lch.y, sin(lch.z)*lch.y);
    return xyzToSrgb(labToXyz(lab));
}

float bottomRoundedBoxDistance(float2 point, float2 size, float radius) {
    float2 halfSize = size * 0.5;
    float2 centered = point - halfSize;
    float selectedRadius = centered.y > 0.0 ? radius : 0.0;
    float2 q = abs(centered) - halfSize + selectedRadius;
    return min(max(q.x, q.y), 0.0)
         + length(max(q, float2(0.0))) - selectedRadius;
}

float2 backdropSampleUV(float2 capturePx,
                        float2 logicalPx,
                        float2 displacementPx,
                        bool isCoverSheet,
                        constant Uniforms &u,
                        float zoomMix)
{
    float2 sampleUV;
    if (isCoverSheet) {
        sampleUV = (capturePx + displacementPx) / u.resolution;
    } else {
        float2 screenPx = u.cardOrigin + logicalPx + displacementPx;
        float2 mapped   = u.samplingTransformOffset
                        + screenPx.x * u.samplingTransformX
                        + screenPx.y * u.samplingTransformY;
        float2 imgPx    = mapped - u.wallpaperOrigin;
        sampleUV = imgPx / u.wallpaperResolution;

        int ori = int(round(u.samplingOrientation));
        if      (ori == 2) sampleUV = float2(1.0 - sampleUV.x, 1.0 - sampleUV.y);
        else if (ori == 3) sampleUV = float2(1.0 - sampleUV.y,       sampleUV.x);
        else if (ori == 4) sampleUV = float2(      sampleUV.y,  1.0 - sampleUV.x);
    }

    float zoom = max(u.backdropZoom, 0.01);
    if (u.shapeSize.x > 0.5 && u.shapeSize.y > 0.5) {
        float eased = mix(1.0, zoom, clamp(zoomMix, 0.0, 1.0));
        float2 centre = (u.shapeOrigin + u.shapeSize * 0.5) / u.resolution;
        sampleUV.y = centre.y + (sampleUV.y - centre.y) / eased;
    } else if (clamp(u.shapeScale, 0.05, 1.0) < 0.999) {
        sampleUV.y = 0.5 + (sampleUV.y - 0.5) / zoom;
    } else {
        sampleUV = float2(0.5) + (sampleUV - float2(0.5)) / zoom;
    }
    return clamp(sampleUV, 0.0, 1.0);
}

float4 liquidGlassPixel(texture2d<float, access::sample> src,
                        texture2d<float, access::sample> glyphMask,
                        constant Uniforms &u, uint2 gid, uint2 dimensions)
{
    const uint W = dimensions.x, H = dimensions.y;

    constexpr sampler s(filter::linear, address::clamp_to_edge);

    float2 localUV = (float2(gid) + 0.5) / float2(W, H);
    bool isCoverSheet = u.useGlyphMask < -0.5;
    bool isKeyboard = u.useGlyphMask > 0.0 && u.useGlyphMask < 0.5;
    float2 captureUV = localUV;
    float2 capturePx = localUV * u.resolution;
    float2 px = capturePx;
    float fw = u.resolution.x, fh = u.resolution.y;
    float coverOrientation = isCoverSheet ? -u.useGlyphMask : 0.0;
    if (isCoverSheet && coverOrientation == 2.0) {

        px = float2(u.resolution.x - capturePx.x,
                    u.resolution.y - capturePx.y);
    } else if (isCoverSheet && coverOrientation == 3.0) {

        px = float2(capturePx.y, u.resolution.x - capturePx.x);
        fw = u.resolution.y;
        fh = u.resolution.x;
    } else if (isCoverSheet && coverOrientation == 4.0) {

        px = float2(u.resolution.y - capturePx.y, capturePx.x);
        fw = u.resolution.y;
        fh = u.resolution.x;
    }
    float  R        = u.radius, bezel = u.bezelWidth;
    float  eta      = 1.0 / u.refractiveIndex;
    float  shortest = min(fw, fh);

    float signedDistance;
    float distFromSide;
    float2 dir;
    float edgeOpacity;
    bool subShape = false;
    float cornerBlend = 0.0;
    if (u.useGlyphMask > 0.5) {

        float bestDistance = bezel + 1.0;
        float2 bestDirection = float2(0.0, -1.0);
        constexpr int directionCount = 12;
        for (int directionIndex = 0; directionIndex < directionCount; directionIndex++) {
            float angle = (6.28318530718 * float(directionIndex)) / float(directionCount);
            float2 candidateDirection = float2(cos(angle), sin(angle));
            float low = 0.0;
            float high = bezel + 1.0;
            float probe = 1.0;
            for (int level = 0; level < 6; level++) {
                probe = min(probe, bezel);
                float2 probeUV = localUV + candidateDirection * (probe / u.resolution);
                if (glyphMask.sample(s, probeUV).r < 0.15) {
                    high = probe;
                    break;
                }
                low = probe;
                probe *= 2.0;
            }
            if (high <= bezel) {
                for (int refinement = 0; refinement < 3; refinement++) {
                    float middle = (low + high) * 0.5;
                    float2 probeUV = localUV + candidateDirection * (middle / u.resolution);
                    if (glyphMask.sample(s, probeUV).r < 0.15) high = middle;
                    else low = middle;
                }
                if (high < bestDistance) {
                    bestDistance = high;
                    bestDirection = candidateDirection;
                }
            }
        }
        signedDistance = -bestDistance;
        distFromSide = bestDistance;
        dir = bestDirection;

        edgeOpacity = 1.0;
    } else {

        R = clamp(R, 0.0, shortest * 0.5);

        float shapeScale = clamp(u.shapeScale, 0.05, 1.0);
        float2 shapeInset = float2(0.0);
        if (u.shapeSize.x > 0.5 && u.shapeSize.y > 0.5) {
            subShape = true;
            shapeInset = u.shapeOrigin;
            fw = u.shapeSize.x;
            fh = u.shapeSize.y;
            shortest = min(fw, fh);
            R = clamp(R, 0.0, shortest * 0.5);
        } else if (shapeScale < 0.999) {
            subShape = true;
            shapeInset = float2(fw, fh) * (1.0 - shapeScale) * 0.5;
            fw *= shapeScale;
            fh *= shapeScale;
            shortest = min(fw, fh);
            R = clamp(R, 0.0, shortest * 0.5);
        }

        float2 lensPx = px - (isCoverSheet ? u.lensOrigin : shapeInset);
        if (isKeyboard) {
            fh += max(R, bezel);
            shortest = min(fw, fh);
        }
        float2 halfSize = float2(fw, fh) * 0.5;
        float2 p = lensPx - halfSize;
        float2 core;
        cornerBlend = 0.0;
        if (isCoverSheet) {

            R = min(R, shortest * 0.5);
            core = halfSize;
            signedDistance = bottomRoundedBoxDistance(
                lensPx, float2(fw, fh), R);
        } else if (R >= shortest * 0.49 || R < 0.5) {
            core = max(halfSize - float2(R), float2(0.0));
            float2 q = abs(p) - core;
            signedDistance = length(max(q, float2(0.0)))
                           + min(max(q.x, q.y), 0.0) - R;
            cornerBlend = saturate(min(q.x, q.y) / max(R, 0.001));
        } else {
            constexpr float continuousCornerExtent = 1.528;
            float2 extent = min(float2(R * continuousCornerExtent), halfSize);
            core = max(halfSize - extent, float2(0.0));
            float2 q = abs(p) - core;
            float2 corner = max(q, float2(0.0));
            float2 normalized = corner / max(extent, float2(0.001));
            float superLength = pow(pow(normalized.x, 4.0) +
                                    pow(normalized.y, 4.0), 0.25);
            if (q.x <= 0.0 && q.y <= 0.0) {

                signedDistance = -min(halfSize.x - abs(p.x),
                                      halfSize.y - abs(p.y));
            } else {
                signedDistance = (superLength - 1.0) * min(extent.x, extent.y);
            }
            cornerBlend = saturate(min(q.x, q.y) /
                                   max(min(extent.x, extent.y), 0.001));
        }
        if (signedDistance > (subShape ? 0.0 : 1.0)) {
            return subShape ? float4(0.0) : src.sample(s, captureUV);
        }

        distFromSide = max(0.0, -signedDistance);
        float2 cornerDelta = max(abs(p) - core, float2(0.0));
        float2 normalDelta;
        if (isCoverSheet) {
            float2 size = float2(fw, fh);
            float dx = bottomRoundedBoxDistance(
                           lensPx + float2(1.0, 0.0), size, R)
                     - bottomRoundedBoxDistance(
                           lensPx - float2(1.0, 0.0), size, R);
            float dy = bottomRoundedBoxDistance(
                           lensPx + float2(0.0, 1.0), size, R)
                     - bottomRoundedBoxDistance(
                           lensPx - float2(0.0, 1.0), size, R);
            normalDelta = float2(dx, dy);
        } else if (R < shortest * 0.49 && R >= 0.5 &&
            cornerDelta.x > 0.0 && cornerDelta.y > 0.0) {
            float2 t = cornerDelta / max(cornerDelta.x + cornerDelta.y, 0.0001);
            normalDelta = sign(p) * t;
        } else {
            float2 nearestCore = clamp(p, -core, core);
            normalDelta = p - nearestCore;
        }
        float normalLength = length(normalDelta);
        if (normalLength > 0.001) {
            dir = normalDelta / normalLength;
        } else {
            float dL = lensPx.x, dR = fw - lensPx.x;
            float dT = lensPx.y, dB = fh - lensPx.y;
            float dm = min(min(dL, dR), min(dT, dB));
            dir = float2((dL < dR && dL == dm) ? -1.0 : (dR <= dL && dR == dm) ?  1.0 : 0.0,
                         (dT < dB && dT == dm) ? -1.0 : (dB <= dT && dB == dm) ?  1.0 : 0.0);
        }
        edgeOpacity = subShape ? 1.0
                               : clamp(1.0 - max(0.0, signedDistance), 0.0, 1.0);
    }

    if (u.useGlyphMask < 0.5 && !isCoverSheet && !isKeyboard &&
        R >= 0.5 && bezel > R) {
        float cornerScale = R >= shortest * 0.49 ? R
                                                 : min(R * 1.528, shortest * 0.5);
        float taper = cornerBlend * cornerBlend * (3.0 - 2.0 * cornerBlend);
        bezel = mix(bezel, min(bezel, cornerScale), taper);
    }

    if ((R < shortest * 0.45 || subShape) && distFromSide >= bezel) {
        float4 flat = src.sample(s, captureUV);
        flat.rgb = mix(flat.rgb, u.tintColor.rgb, u.tintColor.a);
        return flat;
    }

    float normDisp = (distFromSide < bezel) ?
        quartzGlassEdgeProfile(distFromSide,
                               min(max(u.glassThickness, 1.0), bezel)) : 0.0;
    if ((isCoverSheet && dir.y <= -abs(dir.x)) ||
        (isKeyboard && dir.y >= abs(dir.x))) normDisp = 0.0;

    float2 textureDir = dir;
    if (isCoverSheet && coverOrientation == 2.0) {

        textureDir = -dir;
    } else if (isCoverSheet && coverOrientation == 3.0) {

        textureDir = float2(-dir.y, dir.x);
    } else if (isCoverSheet && coverOrientation == 4.0) {

        textureDir = float2(dir.y, -dir.x);
    }
    float2 dispPx = -textureDir * normDisp * bezel
                  * u.refractionScale * edgeOpacity;

    float dispersion = clamp(u.dispersionStrength, 0.0, 20.0);
    constexpr float zoomRampSpan = 0.3;
    float zoomMix = bezel > 0.001
        ? clamp((1.0 - distFromSide / bezel) / zoomRampSpan, 0.0, 1.0) : 0.0;
    zoomMix = zoomMix * zoomMix * (3.0 - 2.0 * zoomMix);
    float2 greenUV = backdropSampleUV(capturePx, px, dispPx,
                                      isCoverSheet, u, zoomMix);
    float4 greenSample = src.sample(s, greenUV);

    float4 fallback = float4(0.0);
    bool loadedFallback = false;
    if (greenSample.a < 0.01) {
        fallback = src.sample(s, captureUV);
        loadedFallback = true;
        greenSample = fallback;
    }
    if (greenSample.a < 0.01) return float4(0.0);

    float4 bg = greenSample;
    if (dispersion > 0.001 && dot(dispPx, dispPx) > 0.0001) {
        float2 aberrationPx = -textureDir * normDisp * dispersion * 8.0 * edgeOpacity;
        float3 accumulated = float3(0.0);
        float accumulatedAlpha = 0.0;

        for (int i = 0; i < 3; i++) {
            float weight = 1.0 - float(i) / 3.0;
            float2 uv = backdropSampleUV(capturePx, px,
                                          dispPx + aberrationPx * weight,
                                          isCoverSheet, u, zoomMix);
            float4 sample = src.sample(s, uv);
            if (sample.a < 0.01) {
                if (!loadedFallback) {
                    fallback = src.sample(s, captureUV);
                    loadedFallback = true;
                }
                sample = fallback;
            }
            accumulated.r += sample.r * weight;
            accumulated.g += sample.g * (1.0 - weight);
            accumulatedAlpha += sample.a;
        }

        for (int i = 0; i < 4; i++) {
            float weight = float(i) / 3.0;
            float2 uv = backdropSampleUV(capturePx, px,
                                          dispPx - aberrationPx * weight,
                                          isCoverSheet, u, zoomMix);
            float4 sample = src.sample(s, uv);
            if (sample.a < 0.01) {
                if (!loadedFallback) {
                    fallback = src.sample(s, captureUV);
                    loadedFallback = true;
                }
                sample = fallback;
            }
            accumulated.g += sample.g * (1.0 - weight);
            accumulated.b += sample.b * weight;
            accumulatedAlpha += sample.a;
        }

        bg.rgb = accumulated * float3(0.5, 1.0 / 3.0, 0.5);
        bg.a = accumulatedAlpha / 7.0;
    }

    float3 outRGB = mix(bg.rgb, u.tintColor.rgb, u.tintColor.a);
    float highlight = quartzGlassHighlight(distFromSide, bezel, dir,
                                           u.fresnelGlareStrength,
                                           -0.78539816339) *
                      edgeOpacity;
    float luminance = dot(outRGB, float3(0.2126, 0.7152, 0.0722));
    highlight *= mix(0.32, 1.0, luminance);
    highlight = min(highlight, 0.22);
    outRGB = 1.0 - (1.0 - outRGB) * (1.0 - highlight);
    if (subShape && distFromSide <= u.borderWidthPixels)
        outRGB = 1.0 - (1.0 - outRGB) * 0.82;
    return float4(outRGB, edgeOpacity);
}

struct LGVertexOut {
    float4 position [[position]];
};

vertex LGVertexOut liquidGlassVertex(uint vertexID [[vertex_id]])
{
    constexpr float2 positions[] = {
        float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0)
    };
    LGVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    return out;
}

fragment float4 liquidGlassFragment(
    LGVertexOut in [[stage_in]],
    texture2d<float, access::sample> src [[texture(0)]],
    texture2d<float, access::sample> glyphMask [[texture(1)]],
    constant Uniforms &u [[buffer(0)]])
{
    uint2 dimensions(src.get_width(), src.get_height());
    float2 sourcePosition =
        in.position.xy - (u.outputResolution - u.resolution) * 0.5;
    if (any(sourcePosition < float2(0.0)) ||
        any(sourcePosition >= u.resolution)) return float4(0.0);
    uint2 gid = min(uint2(sourcePosition), dimensions - 1);
    return liquidGlassPixel(src, glyphMask, u, gid, dimensions);
}

)LGSHADER";

// ---------- 核心流程骨架 ----------
// init 0x8090:
//   清理 Accessibility/systembox-clockglass* 临时文件；
//   快速重启 guard（guard.bin 时间戳，短时多次启动 -> safemode.log + alert +
//   Darwin 通知 com.wkk.systembox.clockglass/BackboarddSafeMode + 停用 hook）；
//   读 Debug.Logging.Enabled；按 iOS 版本设偏移
//   （filterAtom/sourceTexture/destinationTexture/contextDestination）；
//   LGSymResolverInit -> resolve stopEncoders/CAInternAtomWithCString/add_filter
//   -> MakeCallable -> MetalCmdBufOffset；参数结构 0x28B（+0x20 float=1.0）；
//   dispatch_after registerCustomFilter；注册 prefschanged（回调 0xad24）。
//
// registerCustomFilter 0x88a8:
//   resolve filter_table/gaussian ctx/vtable 槽（iOS14 render fallback）；
//   installGaussianHooks 0x9578（动态解析 MSHookFunction：dlsym -> dlopen
//   libellekit/libsubstrate/CydiaSubstrate；identity probe 状态文件
//   gaussian-identity-state.bin，之前失败跳过 identity hook）；
//   每 host x 变体 intern atom + add_filter(atom, 克隆 ctx)；克隆 vtable mmap 0xb0（identity 槽 ->
//   #73 变体总数 2018（中高置信）：每 host(28 个) base+.dark+.refresh+.dark.refresh
//   + .r0-.r16 各自 4 组合 = 4+17*4 = 72；Default(host0) 预注册 base+.dark = 2；
//   合计 add_filter 注册 = 28*72+2 = 2018（lensrect atom 仅 intern 不 add_filter）：
//     for (int h = 1; h < 29; h++)
//       for (NSString *suffix in @[@"", @".dark", @".refresh", @".dark.refresh"])
//         registerVariant(host[h], suffix);
//     for (int h = 1; h < 29; h++)
//       for (int r = 0; r < 17; r++)
//         for (NSString *suffix in @[@"", @".dark", @".refresh", @".dark.refresh"])
//           registerVariant(host[h], [NSString stringWithFormat:@".r%d%@", r, suffix]);
//   ourIdentityStub 0x9ba4，render 槽 -> ourCustomRender），克隆 ctx mmap 0x100；
//   atom 哈希表登记；发 com.wkk.systembox.clockglass/ParametersReloaded；
//   filter_table 为空 250ms 重试。
//
// identity hook 0xaf00: 自家 atom 返回 0（强制非 identity），否则转发原。
// render hook 0xb188（iOS14: 0xafe0）: 查 atom 表，命中 ourCustomRender13
//   0x9c00，未命中转发原 gaussian。edge-info 见上方 ourEdgeInfo（#74）。
//
// ourCustomRender13 0x9c00:
//   取 cmdBuf（MetalContext+cmdBufOffset）/source texture/destination；
//   校验 dims/device/usage；先调原 gaussian，再 stopEncoders，自建 encoder
//   叠加玻璃 pass（drawPrimitives triangle 3 顶点）；uniforms 常驻 buffer；
//   特殊 host：Clock 读 clock-mask-shared.bin mmap -> glyphMask 纹理（0xb6e4）；
//   Keyboard 几何路由；CoverSheet 读 coversheet-state.bin（0xbb20）；
//   PrefsSwitch/TabBarSelection/PrefsSegment/CoverSheet lensrect 路由。
//   #75 uniforms 组装（中置信：host 字段偏移与特殊 host 日志确凿，逐字段赋值顺序/
//   zoom/shape 来源未逐指令核）：
//     Uniforms u = {};
//     u.resolution = u.outputResolution = (float2){srcW, srcH};
//     u.screenResolution = screenSize; u.cardOrigin = cardOrigin;
//     u.wallpaperResolution = wallpaperSize; u.lensOrigin = lensOrigin;
//     u.radius = MIN(srcW, srcH) * entry->radiusRatio; // .rN 变体 ratio=N*0.03125 覆盖
//     // Keyboard: route/hostRatio 修正 radius/bezel（日志 keyboard-geometry）
//     // CoverSheet: 读 coversheet-state.bin 的 ratio/ppp/lens/radius（0xbb20）
//     u.bezelWidth = entry->bezelWidth * scale;
//     u.glassThickness = entry->glassThickness;
//     u.refractionScale = entry->refractionScale;
//     u.refractiveIndex = entry->refractiveIndex;
//     u.dispersionStrength = entry->dispersionStrength; // DispersionEnabled 关时 0
//     u.fresnelGlareStrength = 0.5f; u.borderWidthPixels = 1.0f;
//     u.tintColor = dark ? entry->darkTint : entry->lightTint; // 偏好 TintR/G/B/Strength 覆盖
//     u.useGlyphMask = isClock ? 1.0f : isCoverSheet ? -(float)orientation
//                    : isKeyboard ? 0.25f : 0.0f;
//     u.backdropZoom = zoom; u.shapeScale = shapeScale;
//     u.shapeOrigin = shapeOrigin; u.shapeSize = shapeSize;
//     u.samplingTransformX/Y/Offset = wallpaperMapping; u.samplingOrientation = orientation;
//     // 先 g_origGaussR13(...)，stopEncoders(cmdBuf)，校验 dest texture 后自建 encoder:
//     // setFragmentTexture src(0)/glyphMask(1)，setFragmentBytes &u，
//     // drawPrimitives triangle 0,3
//
// shader 编译 0xb45c: [device newLibraryWithSource:kLGShaderSource options:nil
//   error:]，取 liquidGlassVertex/Fragment；pipeline 缓存 0xbc60 按 pixelFormat。
//   另 intern lensrect.tabbarselect / lensrect.prefssegment atom。
//
// lgReloadHostPrefs 0xca10: 读 jbroot plist；Debug.Logging.Enabled、
//   CoverSheet.CornerRadius（默认 64）；每 host 后缀
//   .BezelWidth/.GlassThickness/.RefractionScale/.RefractiveIndex/
//   .DispersionStrength/.DispersionEnabled/.TintR/.TintG/.TintB/.TintStrength/
//   .LightTintColor/.DarkTintColor；颜色解析 0xd3d0（#hex, NSScanner scanHexInt）；
//   默认 tint 0xd328 从 72B 表 lightTint/darkTint 字符串解析；
//   回调 0xd29c 重读后发 ParametersReloaded。

// #76 ctor 0x8090（中高置信；C++ 全局构造 0xdf38、resolver 全局 0xe02c 由编译器生成）
static void lgCleanupAccessibilityTempFiles(void);
static BOOL lgRapidRestartGuardTripped(void);   // guard.bin 时间戳 0x9344/0x93d0
static void lgWriteSafeModeAlert(void);
static void lgReloadHostPrefs(void);            // 0xca10，含 Debug.Logging.Enabled
static void lgSetQuartzCoreOffsetsByIOSVersion(void);
static void registerCustomFilter(void);         // 0x88a8
static void postParametersReloaded(void);
static void lgObservePrefsChanged(void (^block)(void)); // 回调 0xad24/0xd29c
static void *g_stopEncoders, *g_internAtom, *g_addFilter, *g_params;
static int g_cmdBufOffset;
__attribute__((constructor))
static void LGBackboarddInit(void) {
    lgCleanupAccessibilityTempFiles();
    if (lgRapidRestartGuardTripped()) {
        lgWriteSafeModeAlert();
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFSTR("com.wkk.systembox.clockglass/BackboarddSafeMode"), NULL, NULL, true);
        return; // 停用 hook
    }
    lgReloadHostPrefs();
    lgSetQuartzCoreOffsetsByIOSVersion();
    LGSymResolverInit();
    g_stopEncoders = LGSymMakeCallable(LGResolve_StopEncoders());
    g_internAtom = LGSymMakeCallable(LGResolve_CAInternAtomWithCString());
    g_addFilter = LGSymMakeCallable(LGResolve_AddFilter());
    g_cmdBufOffset = LGResolve_MetalCmdBufOffset();
    g_params = calloc(1, 0x28); *(float *)((char *)g_params + 0x20) = 1.0f;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0),
                   ^{ registerCustomFilter(); });
    lgObservePrefsChanged(^{ lgReloadHostPrefs(); postParametersReloaded(); });
}

// ---------- 复核补齐：未定义函数安全实现（filter 注册展开前先止崩）----------
void LGSymResolverInit(void) {}
void *LGSymResolveExported(const char *name) { return NULL; }
void *LGSymScanText(const uint32_t *pattern, const uint32_t *mask, size_t count) { return NULL; }
void *LGSymDecodeAdrpAdd(const void *adrpInsn) { return NULL; }
void *LGSymDecodeAdrpLdr(const void *adrpInsn) { return NULL; }
void *LGResolve_CAInternAtomWithCString(void) { return NULL; }
void *LGResolve_AddFilter(void) { return NULL; }
void *LGResolve_GaussianCtxSlot(void) { return NULL; }
void **LGResolve_FilterTableSlot(void) { return NULL; }
void *LGResolve_StopEncoders(void) { return NULL; }
int LGResolve_MetalCmdBufOffset(void) { return 0; }
void *LGResolve_RenderVtableSlot(void) { return NULL; }
void *LGResolve_EdgeInfoVtableSlot(void) { return NULL; }
BOOL LGSymAddressInQuartzCoreImage(void *p) { return NO; }
void *LGSymMakeCallable(void *p) { return p; }
void *LGSymStripCode(void *p) { return p; }
void *LGSymStripData(void *p) { return p; }
void LGSymResolverSaveCache(void) {}
static BOOL lgLookupAtom(uint32_t atom) { return NO; }
static void lgCleanupAccessibilityTempFiles(void) {}
static BOOL lgRapidRestartGuardTripped(void) { return NO; }
static void lgWriteSafeModeAlert(void) {}
static void lgReloadHostPrefs(void) {}
static void lgSetQuartzCoreOffsetsByIOSVersion(void) {}
static void registerCustomFilter(void) {}
static void postParametersReloaded(void) {}
static void lgObservePrefsChanged(void (^block)(void)) {}
