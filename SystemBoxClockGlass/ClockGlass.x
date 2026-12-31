// ClockGlass.x — SystemBoxClockGlass.dylib 逆向重构草稿（arm64e）
// 注入 com.apple.UIKit；MRUArtworkView 3 个 hook 所有进程装，其余 53 个仅 SpringBoard。
// 地址均为原 dylib arm64e slice VA；batch4 已逐 imp 对照 disasm 核对 hook->helper 映射，
// 大函数（applyReason:/applyFilters/updateSpecular）为结构级重构，未编译验证。
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>
#import <CoreMotion/CoreMotion.h>
#import <substrate.h>
#include <zlib.h>
#include <notify.h>
#include <sys/mman.h>
#include <fcntl.h>
#include <unistd.h>
#include <objc/message.h>
#include <math.h>
#include <string.h>

// ---------- 偏好 / 通知 / 文件 ----------
static NSString *const kLGPrefsDomain = @"com.wkk.systembox";
static NSString *const kLGPrefsChanged = @"com.wkk.systembox.prefschanged";
static NSString *const kLGRespring = @"com.wkk.systembox.respring";
static NSString *const kLGClockInProcessReload = @"com.wkk.systembox.ClockInProcessReload";
static NSString *const kLGParametersReloaded = @"com.wkk.systembox.clockglass/ParametersReloaded";
static NSString *const kLGBackboarddSafeMode = @"com.wkk.systembox.clockglass/BackboarddSafeMode";
// jbroot() 来自 libroothide
extern NSString *jbroot(NSString *path);
static NSString *LGPrefsPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.wkk.systembox.plist");
}
// /var/mobile/Library/Accessibility/systembox-clockglass{,-backboardd-alert,
//   -backboardd-guard.bin,-clock-mask-shared.bin,-gaussian-identity-state.bin,.log}

// ---------- Host 表（原 0x50820，29 条 x 72B）----------
// f5=blur / f6=specularOpacity 为偏移对照推断（applyFilters 读 +0x2c，updateSpecular 读 +0x30）
typedef struct {
    const char *host;
    const char *filterType;   // com.wkk.systembox.clockglass.<suffix>
    const char *prefPrefix;   // == host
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

// ---------- 导出 C 函数声明（原地址见 aux.md §1.3）----------
BOOL LGBackboardSafeModeActive(void);            // 0x1613c
void LGClearBackboardSafeMode(void);             // 0x16284
NSString *LGMainBundleIdentifier(void);          // 0x162bc
BOOL LGIsSpringBoardProcess(void);               // 0x163a4
BOOL LGIsPreferencesProcess(void);               // 0x163ec
BOOL LGIsExcludedSystemProcess(void);            // 0x16434
BOOL LGIsAtLeastiOS16(void);                     // 0x16700
NSString *LGRWBDefaultWidgetBundleIDsText(void); // 0x167a4
double LGEffectiveBannerBlur(void);              // 0x16848
void LGReloadPreferences(void);                  // 0x1686c
void LGObservePreferenceChanges(void);           // 0x16938
BOOL LGHasExplicitPreferenceValue(NSString *key);// 0x16a54
BOOL LG_prefBool(NSString *key, BOOL def);       // 0x16b1c
double LG_prefFloat(NSString *key, double def);  // 0x16c48
NSInteger LG_prefInteger(NSString *key, NSInteger def); // 0x16cb4
NSString *LG_prefString(NSString *key, NSString *def);  // 0x16d18
BOOL LG_globalEnabled(void);                     // 0x16db0  Global.Enabled
BOOL LGDebugLoggingEnabled(void);                // 0x16dc0  Debug.Logging.Enabled
void LGLog(NSString *fmt, ...);                  // 0x16dd0  [LiquidAss] 前缀 + 写 log 文件
id LGGlassPreferenceValue(NSString *key);        // 0x1295c  缓存字典直读 plist
void LGInvalidateGlassPreferenceCache(void);     // 0x12aa8
NSString *LGFilterTypeForHostPrefix(NSString *prefix); // 0x12b0c 查 host 表
// 0x150b8（置信度：高签名/中内缩公式；x1 为 associated key，x2/x3 为 groupName/filterType，
// d0-d3 insets、d4 cornerRadius）。实现要点：superview 为空直接返回；以 key 查 associated
// glass，无则 [[LGLiveBackdropView alloc] initWithFrame:<material.bounds 按 insets 内缩>
// groupName:groupName filterType:filterType]，insertSubview:aboveSubview:material，
// setAssociatedObject(material,key,glass,OBJC_ASSOCIATION_RETAIN_NONATOMIC=1)；
// glass.layer.cornerRadius = cornerRadius<0 ? material.layer.cornerRadius : cornerRadius，
// cornerCurve=kCACornerCurveContinuous，masksToBounds=YES；insets/cornerRadius 分别以
// NSValue(UIEdgeInsets)/NSNumber associated 存 glass；material.hidden 时 glass.hidden=YES；
// 对 glass 的每个 subview dispatch_after 延迟 applyFilters。frame 内缩算式未完全化简。
void LGInjectGlassIntoMaterialGroupType(UIView *material, const void *key,
    NSString *groupName, NSString *filterType, UIEdgeInsets insets, double cornerRadius);
void LGResyncGlassGeometry(UIView *material);    // 0x15608
void LGRemoveGlassFromMaterial(UIView *material);// 0x15860
BOOL LGMaterialHasGlass(UIView *material);       // 0x158ec
void LGScheduleClockRecoveryRefreshForPresentationChange(void); // 0xb6f4
CGColorSpaceRef LGSharedRGBColorSpace(void);     // 0x16f94
UIImage *LGNormalizedImageForUpload(UIImage *img); // 0x16ff8
id LGTextureScaleKey(void);                      // 0x170f4
id LGBlurSettingKey(void);                       // 0x1711c
id LGImageStableCacheKey(UIImage *img);          // 0x1714c
void LGSetImageStableCacheKey(UIImage *img, id key); // 0x17188
BOOL hasAncestorOfClassName(UIView *v, NSString *name);   // 0x124d4
BOOL ancestorNameContains(UIView *v, NSString *sub);      // 0x1257c
BOOL isExactClass(id obj, NSString *name);                // 0x12654
BOOL lgHostEnabled(NSString *host);              // 0x126c8  Clock 特判 Clock.Enabled
void lgObservePreferenceReload(void (^block)(void)); // 0x12750

// batch4 实现用 helper（原内部函数，地址见各条依据）
static const LGHostParams *LGHostEntryForFilterType(NSString *filterType) {
    if (!filterType.length) return NULL;
    const char *ft = filterType.UTF8String;
    for (int i = 0; i < 29; i++)
        if (strncmp(ft, kLGHosts[i].filterType, strlen(kLGHosts[i].filterType)) == 0)
            return &kLGHosts[i];
    return NULL;
}
static NSString *LGHostPrefixForFilterType(NSString *filterType) {
    const LGHostParams *e = LGHostEntryForFilterType(filterType);
    return e ? @(e->prefPrefix) : @"Default";
}
// 0x14728-0x148cc：部分 host 默认 zoom 0.5/1.0/1.5，其余按 Global.Quality（host 归属未逐条核，中置信）
static double LGDefaultBackdropZoomForFilterType(NSString *filterType) {
    (void)filterType;
    return LG_prefFloat(@"Global.Quality", 1.0);
}
double LGVariableFontAxisPreferenceValue(NSString *axis); // 0x4828，见 clampedValueForAxis:
double LGCurrentSpecularAngle(void);                      // 0x12c44 运动驱动角度

// ---------- 新增类 ----------
@interface LGClockFontStore : NSObject
@property (nonatomic) CGFontRef graphicsFont;
@property (nonatomic, copy) NSString *postScriptName;
@property (nonatomic, strong) NSDictionary<NSString *, NSNumber *> *axisIDs; // 轴名->axisID，loadFont 解析
@property (nonatomic, strong) NSDictionary *axisRanges;
@property (nonatomic, strong) NSCache *cache;
+ (instancetype)shared;                           // 0x4000
- (void)loadFont;                                // 0x4170
- (double)clampedValueForAxis:(NSString *)axis; // 0x4730 单参（classdump [d24@0:8@16]，高置信）
- (UIFont *)fontAtPointSize:(double)size;        // 0x4900 取 Height 轴后尾调用 heightAxis: 版
- (double)minimumHeightAxis;
- (UIFont *)fontAtPointSize:(double)size heightAxis:(double)h; // 0x49f8
@end

@interface LGMotionDisplayLinkTarget : NSObject
@property (nonatomic, weak) id target;
- (void)tick:(CADisplayLink *)link;              // 0x12bc8
@end

@interface LGClockMotionTracker : NSObject
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic) CFTimeInterval deadline;
+ (instancetype)shared;
- (void)trackMotion;                             // 0x50e8
- (void)tick:(CADisplayLink *)link;              // 0x5174
@end

@class LGLiveBackdropView;
@interface LGClockState : NSObject
@property (nonatomic, weak) UIView *host;
@property (nonatomic, weak) UILabel *sourceLabel;
@property (nonatomic, weak) UIView *visibleSourceView;
@property (nonatomic, weak) UIView *renderContainer;
@property (nonatomic, weak) UIView *complicationRow;
@property (nonatomic, weak) UIView *lastNearestObstacle;
@property (nonatomic, strong) UIFont *originalFont;
@property (nonatomic, strong) LGLiveBackdropView *glassView;
@property (nonatomic, strong) UIView *pullBlurView;
@property (nonatomic, strong) UIView *glyphMaskView;
@property (nonatomic, strong) CAShapeLayer *glyphMaskLayer;
@property (nonatomic, strong) UIView *colorOverlayView;
@property (nonatomic, strong) CAGradientLayer *colorGradientLayer;
@property (nonatomic, strong) UIView *colorMaskView;
@property (nonatomic, strong) CAShapeLayer *colorMaskLayer;
@property (nonatomic) double originalLabelAlpha;
@property (nonatomic) BOOL originalLabelHidden;
@property (nonatomic) double originalVisibleSourceAlpha;
@property (nonatomic) BOOL originalVisibleSourceHidden;
@property (nonatomic) double originalVisibleSourceLayerOpacity;
@property (nonatomic) CGRect originalLabelFrame;
@property (nonatomic) CGSize renderCanvasSize;
@property (nonatomic) double renderedGlyphBottom;
@property (nonatomic) double complicationLayoutShift;
@property (nonatomic) double complicationLastTop;
@property (nonatomic) BOOL hasRenderedGlyph;
@property (nonatomic) BOOL applying;
@property (nonatomic) BOOL scheduled;
@property (nonatomic) NSUInteger layoutCalls, appliedChanges, skippedChanges;
@property (nonatomic) CFTimeInterval sampleStart, totalApplyTime, peakApplyTime;
@property (nonatomic, copy) NSString *lastSignature;
@property (nonatomic, copy) NSString *lastFontDiagnostic;
@property (nonatomic, copy) NSString *lastRetractionPhase;
@property (nonatomic) BOOL pullBlurActive, pullBlurKnown;
- (void)scheduleApply:(NSString *)reason;        // 0x5458 合并 + dispatch_async 主队列
- (void)updatePullBlur;                          // 0x5740
- (BOOL)nativeTimeNeedsHiding;                   // 0x5cdc
- (void)reassertNativeTimeHidden;                // 0x5e70
- (void)applyReason:(NSString *)reason;          // 0x5fd0 核心，见 aux.md §1.6
- (void)emitSummaryIfNeeded;                     // 0xa910
- (void)restore;                                 // 0xaa80
@end

@interface LGLiveBackdropView : UIView
@property (nonatomic, copy) NSString *lgGroupName;
@property (nonatomic, strong) CAGradientLayer *specularLayer;
@property (nonatomic, strong) CAShapeLayer *specularMask;
@property (nonatomic, strong) CAShapeLayer *edge;
@property (nonatomic, strong) UIView *nativeBlurView;
@property (nonatomic) double nativeBlurRadius;
@property (nonatomic) BOOL backdropConfigured, filterAttached;
@property (nonatomic) unsigned lgId;
@property (nonatomic) double appliedScale, appliedBackdropZoom;
@property (nonatomic) NSInteger parameterRefreshVariant, lastRadiusStep;
@property (nonatomic) double appliedSpecularOpacity;
@property (nonatomic, copy) NSString *lgFilterType;
@property (nonatomic) double lgShapeCornerRadius, lgBackdropZoom;
@property (nonatomic) CGRect lgShapeRect;
@property (nonatomic, strong) NSNumber *lgSpecularEnabledOverride; // associated object
- (NSString *)lgEffectiveFilterType;             // 0x12e84 拼 .r%ld/.dark/.refresh
- (instancetype)initWithFrame:(CGRect)f groupName:(NSString *)g;
- (instancetype)initWithFrame:(CGRect)f groupName:(NSString *)g filterType:(NSString *)t; // 0x131f0
- (void)updateNativeBlurOverlayWithRadius:(double)r; // 0x137f8
- (void)updateSpecular;                          // 0x13c60
- (void)applySpecularAngle:(double)angle;        // 0x14580
- (void)applyFilters;                            // 0x1461c
- (void)reapplyFilterForParameterReload;
- (void)lgInvalidateFilterContents;
- (BOOL)lgFilterAttached;                        // 0x14fa0
@end

@interface LGSettingsLowBlurView : UIView
@property (nonatomic) double lgBlurRadius;
- (void)lg_configure;                            // 0x15dec 原生 gaussianBlur CAFilter
@end

// ---------- 实现（batch4 #4-11 逐条补全）----------
@implementation LGClockFontStore
+ (instancetype)shared { static id s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [self new]; }); return s; }
// loadFont 0x4170: 内嵌 zlib 字体 __const 0x1b500（inflate 469668B, OTTO/CFF2
//   SFAdaptiveSoftNumeric-VF）-> CGDataProvider -> CGFontCreateWithDataProvider
//   -> CTFontManagerRegisterGraphicsFont；CTFontCopyVariationAxes 解析
//   wght/wdth/hght/soft 轴范围填 axisIDs/axisRanges。inflate helper 在 0xe224 附近。
// #3 0x4730（高置信）：helper 0x4828 axis->偏好 Weight 默认750 / Width 默认100.0 /
//   Height 默认300 / Softness 默认0，未知轴 0，均经 LG_prefFloat(key,default)。
- (double)clampedValueForAxis:(NSString *)axis {
    double v = LGVariableFontAxisPreferenceValue(axis); // 内部 helper 0x4828
    NSArray<NSNumber *> *range = self.axisRanges[axis];
    if (range.count == 2) {
        v = MAX(v, range[0].doubleValue);
        v = MIN(v, range[1].doubleValue);
    }
    return v;
}
- (double)minimumHeightAxis { // 0x4954 取 Height 下限，缺失默认100
    NSArray<NSNumber *> *range = self.axisRanges[@"Height"];
    return range.count == 2 ? range[0].doubleValue : 100;
}
- (UIFont *)fontAtPointSize:(double)size { // 0x4900
    return [self fontAtPointSize:size heightAxis:[self clampedValueForAxis:@"Height"]];
}
// #5 0x49f8（中置信：cache key 格式与轴字典组装为推断，调用链确凿）
- (UIFont *)fontAtPointSize:(double)size heightAxis:(double)height {
    if (!self.graphicsFont) [self loadFont];
    if (!self.graphicsFont) { LGLog(@"fontAtPointSize: no graphics font"); return nil; }
    double scale = LG_prefFloat(@"Clock.VariableFont.SizeScale", 1.25);
    double w = [self clampedValueForAxis:@"Weight"];
    double wd = [self clampedValueForAxis:@"Width"];
    double h = height; // 已由调用方 clamped
    double sf = [self clampedValueForAxis:@"Softness"];
    NSString *key = [NSString stringWithFormat:@"%.2f|%.1f|%.1f|%.1f|%.1f",
                     size * scale, w, wd, h, sf];
    UIFont *cached = [self.cache objectForKey:key];
    if (cached) return cached;
    NSMutableDictionary *variation = [NSMutableDictionary dictionary];
    if (self.axisIDs[@"Weight"]) variation[self.axisIDs[@"Weight"]] = @(w);
    if (self.axisIDs[@"Width"]) variation[self.axisIDs[@"Width"]] = @(wd);
    if (self.axisIDs[@"Height"]) variation[self.axisIDs[@"Height"]] = @(h);
    if (self.axisIDs[@"Softness"]) variation[self.axisIDs[@"Softness"]] = @(sf);
    NSDictionary *attrs = @{ (id)kCTFontNameAttribute: self.postScriptName ?: @"SFAdaptiveSoftNumeric-VF",
                             (id)kCTFontVariationAttribute: variation };
    CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((CFDictionaryRef)attrs);
    CTFontRef ct = CTFontCreateWithFontDescriptor(desc, size * scale, NULL);
    CFRelease(desc);
    UIFont *font = (__bridge_transfer UIFont *)ct; // 实际经 CTFont->UIFont 桥接/描述符转换
    if (font) [self.cache setObject:font forKey:key];
    return font;
}
@end

@implementation LGLiveBackdropView
+ (Class)layerClass { return NSClassFromString(@"CABackdropLayer"); } // 0x1319c
// #6 0x12e84（中高置信：.rN -> .dark -> .refresh 顺序确凿，cfstr 文本依 backboardd 注册组合推断）
- (NSString *)lgEffectiveFilterType {
    NSString *base = self.lgFilterType;
    if (!base.length) base = @"com.wkk.systembox.clockglass.refraction";
    const LGHostParams *e = LGHostEntryForFilterType(base);
    if (!e) return base;
    CGRect r = self.lgShapeRect; if (CGRectIsEmpty(r)) r = self.bounds;
    double ratio = self.lgShapeCornerRadius / MIN(CGRectGetWidth(r), CGRectGetHeight(r));
    if (!(ratio > 0)) ratio = e->radiusRatio;
    ratio = MIN(MAX(ratio, 0), 0.5);
    double stepF = ratio * 32.0;
    NSInteger step = (NSInteger)llround(stepF);
    if (self.lastRadiusStep >= 0 && fabs(stepF - self.lastRadiusStep) < 0.75)
        step = self.lastRadiusStep; // 迟滞
    self.lastRadiusStep = step;
    NSMutableString *type = [base mutableCopy];
    [type appendFormat:@".r%ld", (long)step];
    if (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark)
        [type appendString:@".dark"];
    if (self.parameterRefreshVariant)
        [type appendString:@".refresh"];
    return type;
}
// #7 0x1461c（中置信：KVC key 依报告，zoom 分支 host 归属未逐条核）
- (void)applyFilters {
    @try {
        CALayer *layer = self.layer;
        if (![layer isKindOfClass:NSClassFromString(@"CABackdropLayer")]) return;
        [layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
        [layer setValue:@NO forKey:@"windowServerAware"];
        [layer setValue:self.lgGroupName forKey:@"groupName"];
        [layer setValue:@"com.wkk.clockglass" forKey:@"groupNamespace"];
        [layer setValue:@YES forKey:@"ignoresScreenClip"];
        double zoom = self.lgBackdropZoom;
        if (!(zoom > 0)) zoom = LGDefaultBackdropZoomForFilterType(self.lgFilterType);
        zoom = MIN(MAX(zoom, 0.25), 1.0); // Global.Quality 钳制分支见 0x1487c-0x148c4
        [layer setValue:@(zoom) forKey:@"zoom"];
        [layer setValue:@(zoom) forKey:@"scale"];
        Class filterClass = NSClassFromString(@"CAFilter");
        if (!filterClass) { LGLog(@"CAFilter class not found"); return; }
        NSString *type = [self lgEffectiveFilterType];
        SEL sel = NSSelectorFromString(@"filterWithType:");
        id filter = [filterClass respondsToSelector:sel]
            ? ((id (*)(id, SEL, id))objc_msgSend)(filterClass, sel, type) : nil;
        if (!filter) {
            LGLog(@"filterWithType nil (not registered yet?)");
        } else {
            // gaussian-identity-state.bin 存在时给 filter 设 inputRadius 等 KVC（0x14c1c-0x14c58）
            layer.filters = @[filter];
            self.filterAttached = YES;
            [[NSNotificationCenter defaultCenter]
                postNotificationName:@"LGLiveBackdropViewFilterDidAttach" object:self];
        }
        NSString *hostPrefix = LGHostPrefixForFilterType(self.lgFilterType);
        id blurPref = LGGlassPreferenceValue([hostPrefix stringByAppendingString:@".Blur"]);
        const LGHostParams *e = LGHostEntryForFilterType(self.lgFilterType);
        double blur = [blurPref isKindOfClass:[NSNumber class]]
            ? [blurPref doubleValue] : (e ? e->blur : 0);
        [self updateNativeBlurOverlayWithRadius:blur];
    } @catch (NSException *e) { LGLog(@"applyFilters exception: %s", e.reason.UTF8String); }
}
// #8 0x13c60（中低置信：颜色 stops 与 path 细节未逐指令核，函数 0x924B）
- (void)updateSpecular {
    CGRect r = self.lgShapeRect; if (CGRectIsEmpty(r) || CGRectIsNull(r)) r = self.bounds;
    if (CGRectIsEmpty(r)) { self.specularLayer.hidden = YES; return; }
    const LGHostParams *e = LGHostEntryForFilterType(self.lgFilterType);
    NSString *hostPrefix = LGHostPrefixForFilterType(self.lgFilterType);
    BOOL enabled = e ? YES : NO;
    id pref = LGGlassPreferenceValue([hostPrefix stringByAppendingString:@".SpecularEnabled"]);
    if ([pref isKindOfClass:[NSNumber class]]) enabled = [pref boolValue];
    if (self.lgSpecularEnabledOverride) enabled = self.lgSpecularEnabledOverride.boolValue;
    double opacity = e ? e->specularOpacity : 1.0;
    id op = LGGlassPreferenceValue([hostPrefix stringByAppendingString:@".SpecularOpacity"]);
    if ([op isKindOfClass:[NSNumber class]]) opacity = [op doubleValue];
    if (!enabled || opacity <= 0) {
        self.specularLayer.hidden = YES; self.appliedSpecularOpacity = 0; return;
    }
    if (!self.specularLayer) { // CAGradientLayer + CAShapeLayer mask + edge
        self.specularLayer = [CAGradientLayer layer];
        self.specularMask = [CAShapeLayer layer];
        self.edge = [CAShapeLayer layer];
        [self.layer addSublayer:self.specularLayer];
    }
    self.specularLayer.frame = r;
    self.specularLayer.colors = @[(id)[UIColor colorWithWhite:1 alpha:0].CGColor,
                                  (id)[UIColor colorWithWhite:1 alpha:opacity].CGColor,
                                  (id)[UIColor colorWithWhite:1 alpha:0].CGColor];
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:r
                                                    cornerRadius:self.lgShapeCornerRadius];
    self.specularMask.path = path.CGPath;
    self.specularLayer.mask = self.specularMask;
    self.specularLayer.hidden = NO;
    self.appliedSpecularOpacity = opacity;
    [self applySpecularAngle:LGCurrentSpecularAngle()];
}
// #9 0x14580（高置信：___sincos_stret，常量/系数均为 0.5）
- (void)applySpecularAngle:(double)angle {
    double s = sin(angle), c = cos(angle); // 原 ___sincos_stret
    self.specularLayer.startPoint = CGPointMake(0.5 - c * 0.5, 0.5 - s * 0.5);
    self.specularLayer.endPoint   = CGPointMake(0.5 + c * 0.5, 0.5 + s * 0.5);
    // 另对 edge/specularMask 做同样的方向更新（0x145cc/0x14600 两个 objc stub）
}
- (void)layoutSubviews { [super layoutSubviews]; [self applyFilters]; [self updateSpecular]; } // 0x137a4
- (void)traitCollectionDidChange:(UITraitCollection *)p { // 0x13620
    [super traitCollectionDidChange:p]; [self applyFilters]; [self updateSpecular];
}
@end

@implementation LGSettingsLowBlurView
+ (Class)layerClass { return NSClassFromString(@"CABackdropLayer"); }
// #10 0x15dec（中高置信：KVC key 顺序依报告）
- (void)lg_configure {
    @try {
        CALayer *layer = self.layer;
        if (![layer isKindOfClass:NSClassFromString(@"CABackdropLayer")]) return;
        if (!(self.lgBlurRadius > 0)) { layer.filters = nil; return; }
        [layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
        [layer setValue:@YES forKey:@"windowServerAware"];
        [layer setValue:[[NSUUID UUID] UUIDString] forKey:@"groupName"];
        Class filterClass = NSClassFromString(@"CAFilter");
        SEL sel = NSSelectorFromString(@"filterWithName:");
        if (![filterClass respondsToSelector:sel]) return;
        id filter = ((id (*)(id, SEL, id))objc_msgSend)(filterClass, sel, @"gaussianBlur");
        [filter setValue:@(self.lgBlurRadius) forKey:@"inputRadius"];
        [filter setValue:@YES forKey:@"inputNormalizeEdges"];
        layer.filters = @[filter];
    } @catch (NSException *e) { /* 0x16110 catch 后吞掉 */ }
}
- (void)setLgBlurRadius:(double)r { _lgBlurRadius = r; [self lg_configure]; } // 0x15dc0
@end

@implementation LGClockState
// #11 0x5fd0 applyReason:（中低置信结构重构：0x3f2cB/4688 指令，obstacle/signature/
//   mask 发布格式未逐指令还原，非逐行等价）
- (void)applyReason:(NSString *)reason {
    if (self.applying) { [self scheduleApply:reason]; return; }
    self.applying = YES;
    CFTimeInterval t0 = CACurrentMediaTime();
    self.layoutCalls++;
    // 1) 找 sourceLabel: 遍历 host 子树，_UIAnimatingLabel/SBUILegibilityLabel 且文本含
    //    数字/冒号 (helper 0xe7b0 校验)，保存 originalFont/Alpha/Hidden/Frame 与
    //    visibleSource 原始状态
    // 2) obstacle 计算: complicationRow/nearestObstacle 的 presentationLayer 位置，
    //    complicationLayoutShift 修正，retraction phase 判定
    // 3) signature = 文本+frame+font 轴值+颜色偏好+pullBlur 状态拼接；与 lastSignature
    //    相同则 skippedChanges++ 直接收尾（emitSummaryIfNeeded）
    // 4) 字形 path: font = [[LGClockFontStore shared] fontAtPointSize:] 或 originalFont；
    //    NSAttributedString -> CTLineCreateWithAttributedString -> CTLineGetGlyphRuns ->
    //    每 run CTRunGetGlyphs/Positions -> CTFontCreatePathForGlyph -> CGPathAddPath(平移)
    // 5) glyphMaskView/CAShapeLayer.path = path；位图 alpha 写共享 mmap
    //    systembox-clockglass-clock-mask-shared.bin（helper 0xec94: open O_CREAT|O_RDWR
    //    0x202, ftruncate 0x38 起、fchmod 0x1b6、mmap PROT_READ|WRITE MAP_SHARED）
    // 6) glassView = LGLiveBackdropView(clock filter) 叠 host，frame=renderCanvas，
    //    lgShapeRect/CornerRadius 同步；pullBlurView 按 updatePullBlur 状态显隐
    // 7) colorOverlay: Clock.Rainbow.Enabled -> CAGradientLayer 5 色
    //    (Clock.Rainbow.Color.%lu，默认 #3DDEFA/#4F80FF/#AD57FF/#FF5CB3/#FFBA63)
    //    + colorMask；Clock.CustomColor.Enabled -> Clock.CustomColor.Hex 单色；
    //    都关则隐藏 overlay
    // 8) 隐藏原生时间: sourceLabel/visibleSource alpha=0/hidden/layer.opacity=0，
    //    reassertNativeTimeHidden 断言；hasRenderedGlyph=YES，renderedGlyphBottom 更新
    // 9) 统计: appliedChanges、total/peakApplyTime，[CLKPROF] 日志，emitSummaryIfNeeded
    CFTimeInterval dt = CACurrentMediaTime() - t0;
    self.totalApplyTime += dt;
    if (dt > self.peakApplyTime) self.peakApplyTime = dt;
    self.applying = NO;
}
@end

// ---------- Hook（56 个，imp 地址见 aux.md §1.1；batch4 #12-67）----------
// #12 helper 映射（逐 imp 核对，高置信）：
// 0xeda8 lgMRUArtworkUpdate(view)        0xf2a0 lgIsCoverSheetBackground(view)->BOOL
// 0xf740 lgAttachClockState(host,create) 0xf8d4 lgNotificationListEvent(view)
// 0xf9f8 lgHideNCVisualsInTree(view)     0xfbf4 lgGlyphControlEvent(view)
// 0x104f0 lgApplyHideNCVisual(view)      0x10950 lgDateViewEvent(view)
// 0x10e0c lgFontEvent(label)             0x1152c lgIsExcludedLabelClass(label)->BOOL
// 0x11630 lgTimeEvent(label)             0x11bf8 lgIsNCVisual(view)->BOOL
// 0x11d10 lgAlphaEvent(view)             0x11e40 lgRecordAlpha(view,alpha,force)
// 0x11f10 lgHostWindowEvent(host)        0x1209c lgHostLayoutEvent(host)
// 0x12158 lgHostLayoutEvent2(host)       0x121e0 lgNotificationEvent(view)
// 0x12260 lgSectionHeaderEvent(view)     0x12348 lgToggleEventAsync(view)
// 0xe6d0 lgLabelTextLooksLikeTime(label,nil)->BOOL  0x10068 lgAdjustedFrame(view,frame)->CGRect
void lgMRUArtworkUpdate(UIView *view);
BOOL lgIsCoverSheetBackground(UIView *view);
void lgNotificationListEvent(UIView *view);
void lgHideNCVisualsInTree(UIView *view);
void lgGlyphControlEvent(UIView *view);
void lgApplyHideNCVisual(UIView *view);
void lgDateViewEvent(UIView *view);
void lgDateSubtitleEvent(UIView *view);   // 0xe530 取子 label 后处理
void lgFontEvent(UILabel *label);
BOOL lgIsExcludedLabelClass(UILabel *label);
void lgTimeEvent(UILabel *label);
BOOL lgIsNCVisual(UIView *view);
void lgAlphaEvent(UIView *view);
void lgRecordAlpha(UIView *view, double alpha, BOOL force);
void lgHostWindowEvent(UIView *host);
void lgHostLayoutEvent(UIView *host);
void lgHostLayoutEvent2(UIView *host);
void lgNotificationEvent(UIView *view);
void lgSectionHeaderEvent(UIView *view);
void lgToggleEventAsync(UIView *view);
BOOL lgLabelTextLooksLikeTime(UILabel *label, id arg);
CGRect lgAdjustedFrame(UIView *view, CGRect frame);
id lgFindClockState(UIView *view);        // 0x10430
UIView *lgFindSubview(UIView *view, NSString *className); // 0x10c5c
static BOOL gComplicationShiftValid;      // 全局 0x56240
static double gComplicationShift;         // 全局 0x56248
static int lgLensRectToken;               // 全局 0x561b0 缓存
static BOOL lgLensRectTokenValid;         // 全局 0x561b4
static const void *kLGListFrameAdjustKey = &kLGListFrameAdjustKey; // 原 key 0x55f48
// 以下 cfstr 文本未解析（中高置信结构，空串永不匹配类名）：
// 0x510c90 UILabel setAlpha: 类名、PLGlyphControl 排除类名、0x510f30 list 子视图类名
static NSString *const kLGAlphaForceClassName = @"";
static NSString *const kLGGlyphExcludedClassName = @"";
static NSString *const kLGListSubviewClassName = @"";
@interface NSObject (LGLgListView)
- (UIView *)lgListView; // 0x1abbc 取 list view
@end

%group LGMru
%hook MRUArtworkView
- (void)layoutSubviews { %orig; lgMRUArtworkUpdate(self); } // #13 0xc2dc 高置信
- (void)didMoveToWindow { %orig; lgMRUArtworkUpdate(self); } // #14 0xc31c
- (void)dealloc { // #15 0xc35c 高置信（另有 dispatch_async 主队列 block 0xc404）
    if (lgIsCoverSheetBackground(self)) {
        if (!lgLensRectTokenValid) {
            notify_register_check("lensrect.npartwork", &lgLensRectToken);
            lgLensRectTokenValid = YES;
        }
        notify_set_state(lgLensRectToken, 0);
    }
    %orig;
}
%end

%end
%group LGMain
%hook CSProminentLayoutController
+ (double)complicationElementBoundingTopY { // #16 0xc418 高置信
    double y = %orig;
    return y + (gComplicationShiftValid ? gComplicationShift : 0);
}
- (double)complicationElementBoundingTopY { // #28 0xd494 高置信
    double y = %orig;
    return y + (gComplicationShiftValid ? gComplicationShift : 0);
}
%end

%hook _UIAnimatingLabel
- (void)setFont:(UIFont *)f { %orig; lgFontEvent(self); } // #17 0xca7c 中高置信
- (void)setText:(NSString *)t { // #18 0xcc1c 高置信
    %orig;
    if (!lgIsExcludedLabelClass(self)) lgTimeEvent(self);
}
- (void)setAttributedText:(NSAttributedString *)t { // #19 0xcc74 高置信
    %orig;
    if (!lgIsExcludedLabelClass(self)) lgTimeEvent(self);
}
%end

%hook UILabel
- (void)setAlpha:(double)a { // #20 0xcccc 中高置信，orig 最后
    BOOL force = [NSStringFromClass([self class]) isEqualToString:kLGAlphaForceClassName]
        ? (lgFindClockState(self.superview) != nil) : lgIsNCVisual(self);
    lgRecordAlpha(self, a, force);
    lgAlphaEvent(self);
    %orig;
}
- (void)setText:(NSString *)t { // #21 0xcde8 高置信
    %orig;
    if (!lgIsExcludedLabelClass(self) && lgLabelTextLooksLikeTime(self, nil)) {
        if (@available(iOS 16, *)) lgTimeEvent(self);
    }
}
- (void)setAttributedText:(NSAttributedString *)t { // #22 0xce68 高置信
    %orig;
    if (!lgIsExcludedLabelClass(self) && lgLabelTextLooksLikeTime(self, nil)) {
        if (@available(iOS 16, *)) lgTimeEvent(self);
    }
}
%end

%hook SBUILegibilityLabel
- (void)setAlpha:(double)a { // #23 0xcee8 中高置信，结构同 UILabel 版，orig 最后
    BOOL force = [NSStringFromClass([self class]) isEqualToString:kLGAlphaForceClassName]
        ? (lgFindClockState(self.superview) != nil) : lgIsNCVisual(self);
    lgRecordAlpha(self, a, force);
    lgAlphaEvent(self);
    %orig;
}
%end

%hook CSProminentTimeView
- (void)didMoveToWindow { %orig; lgHostWindowEvent(self); } // #24 0xd058 高置信
- (void)layoutSubviews { %orig; lgHostLayoutEvent(self); lgHostLayoutEvent2(self); } // #25 0xd098
- (void)_updateTimeString { %orig; lgHostLayoutEvent(self); lgHostLayoutEvent2(self); } // #26 0xd0e0
- (void)setDate:(NSDate *)d { %orig; lgHostLayoutEvent(self); lgHostLayoutEvent2(self); } // #27 0xd128
%end

%hook CSProminentDisplayView
- (void)layoutSubviews { %orig; /* imp 0xd170 complication 偏移 -> scheduleApply:@"complication-layout" */ }
%end

%hook SBFLockScreenDateView
- (void)didMoveToWindow { // #29 0xd4d4 高置信
    %orig;
    if (@available(iOS 16, *)) lgDateViewEvent(self);
    lgHostWindowEvent(self);
}
- (void)layoutSubviews { // #30 0xd548 高置信
    %orig;
    if (@available(iOS 16, *)) lgDateViewEvent(self);
    lgHostLayoutEvent(self);
    if (@available(iOS 16, *)) lgHostLayoutEvent2(self);
}
- (void)_updateLabelAlpha { // #31 0xd5dc 高置信
    %orig;
    if (@available(iOS 16, *)) lgHostLayoutEvent2(self);
}
- (void)_updateLabels { // #32 0xd640 高置信
    %orig;
    if (@available(iOS 16, *)) lgHostLayoutEvent2(self);
}
%end

%hook SBFLockScreenDateSubtitleDateView
- (void)didMoveToWindow { // #33 0xd6a4 中高置信
    %orig;
    if (@available(iOS 16, *)) { lgDateSubtitleEvent(self); lgDateViewEvent(self); }
}
- (void)layoutSubviews { // #34 0xd758 中高置信
    %orig;
    if (@available(iOS 16, *)) { lgDateSubtitleEvent(self); lgDateViewEvent(self); }
}
%end

%hook PLPlatterView
- (void)didMoveToWindow { %orig; lgNotificationEvent(self); } // #35 0xd80c 高置信
- (void)layoutSubviews { %orig; lgNotificationEvent(self); } // #36 0xd84c
%end

%hook NCNotificationShortLookView
- (void)didMoveToWindow { %orig; if (@available(iOS 16, *)) lgNotificationEvent(self); } // #37 0xd88c
- (void)layoutSubviews { %orig; if (@available(iOS 16, *)) lgNotificationEvent(self); } // #38 0xd8f0
%end

%hook NCNotificationLongLookView
- (void)didMoveToWindow { %orig; if (@available(iOS 16, *)) lgNotificationEvent(self); } // #39 0xd954
- (void)layoutSubviews { %orig; if (@available(iOS 16, *)) lgNotificationEvent(self); } // #40 0xd9b8
%end

%hook NCNotificationListSectionRevealHintView
- (void)didMoveToWindow { %orig; if (@available(iOS 16, *)) lgNotificationEvent(self); } // #41 0xda1c
- (void)layoutSubviews { %orig; if (@available(iOS 16, *)) lgNotificationEvent(self); } // #42 0xda80
%end

%hook NCNotificationListHeaderTitleView
- (void)didMoveToWindow { %orig; lgHideNCVisualsInTree(self); lgNotificationEvent(self); } // #43 0xdae4
- (void)layoutSubviews { %orig; lgHideNCVisualsInTree(self); lgNotificationEvent(self); } // #44 0xdb2c
%end

%hook NCNotificationListSectionHeaderView
- (void)traitCollectionDidChange:(UITraitCollection *)p { %orig; lgSectionHeaderEvent(self); lgToggleEventAsync(self); } // #45 0xdb74
- (void)didMoveToWindow { %orig; lgSectionHeaderEvent(self); } // #46 0xdbbc
- (void)layoutSubviews { %orig; lgSectionHeaderEvent(self); } // #47 0xdbfc
- (void)_configureClearButtonIfNecessary { %orig; lgSectionHeaderEvent(self); } // #48 0xdc3c
- (void)resetClearButtonStateAnimated:(BOOL)a { %orig; lgSectionHeaderEvent(self); } // #49 0xdc7c
%end

%hook PLGlyphControl
- (void)setBackgroundMaterialView:(UIView *)v { // #50 0xdcbc 中高置信，排除类名 cfstr 未解析
    %orig;
    if (![NSStringFromClass([self class]) isEqualToString:kLGGlyphExcludedClassName])
        lgGlyphControlEvent(self);
}
- (void)_configureBackgroundMaterialViewIfNecessary { // #51 0xdd48 中高置信
    %orig;
    if (![NSStringFromClass([self class]) isEqualToString:kLGGlyphExcludedClassName])
        lgGlyphControlEvent(self);
}
- (void)_configureGlyphViewIfNecessaryWithImage:(UIImage *)i { // #52 0xddd4 中高置信
    %orig;
    if (![NSStringFromClass([self class]) isEqualToString:kLGGlyphExcludedClassName])
        lgGlyphControlEvent(self);
}
%end

%hook NCToggleControl
- (void)traitCollectionDidChange:(UITraitCollection *)p { %orig; lgGlyphControlEvent(self); lgToggleEventAsync(self); } // #53 0xde60
- (void)didMoveToSuperview { %orig; lgGlyphControlEvent(self); } // #54 0xdea8
- (void)didMoveToWindow { %orig; lgGlyphControlEvent(self); } // #55 0xdee8
- (void)layoutSubviews { %orig; lgGlyphControlEvent(self); } // #56 0xdf28
- (void)setVisualStyle:(NSInteger)s { %orig; lgGlyphControlEvent(self); } // #57 0xdf68
%end

%hook UIImageView
- (void)setAlpha:(double)a { lgRecordAlpha(self, a, lgIsNCVisual(self)); %orig; } // #58 0xdfa8 高置信，orig 之前记录
%end

%hook MTMaterialView
- (void)didMoveToSuperview { // #59 0xe020 中高置信（orig 由 104f0 路径触发为推断）
    if (lgIsNCVisual(self)) lgApplyHideNCVisual(self);
    %orig;
}
- (void)didMoveToWindow { // #60 0xe078 中高置信
    if (lgIsNCVisual(self)) lgApplyHideNCVisual(self);
    %orig;
}
- (void)setAlpha:(double)a { lgRecordAlpha(self, a, lgIsNCVisual(self)); %orig; } // #61 0xe0d0 高置信
%end

%hook NCNotificationListView
- (void)setFrame:(CGRect)f { // #62 0xe148 高置信
    id flag = objc_getAssociatedObject(self, kLGListFrameAdjustKey);
    if (![flag boolValue]) f = lgAdjustedFrame(self, f);
    %orig(f);
}
- (void)setContentOffset:(CGPoint)o { // #63 0xe224 高置信，驱动 pullBlur
    %orig;
    [[LGClockMotionTracker shared] trackMotion];
}
- (void)didMoveToWindow { %orig; lgNotificationListEvent(self); } // #64 0xe27c 高置信
- (void)layoutSubviews { %orig; lgNotificationListEvent(self); } // #65 0xe2bc
%end

%hook NCNotificationStructuredListViewController
- (void)viewWillLayoutSubviews { // #66 0xe2fc 中高置信，子视图类名 cfstr 0x510f30 未解析
    %orig;
    if (@available(iOS 16, *))
        lgNotificationListEvent(lgFindSubview([self lgListView], kLGListSubviewClassName));
}
- (void)viewDidLayoutSubviews { // #67 0xe39c 中高置信
    %orig;
    if (@available(iOS 16, *))
        lgNotificationListEvent(lgFindSubview([self lgListView], kLGListSubviewClassName));
}
%end

%end


// ---------- 偏好/helper 实现（复核补齐：原只有声明，运行时未定义符号）----------
static NSDictionary *lgCachedPrefs;
static NSDictionary *LGLoadPrefsDict(void) {
    NSDictionary *cached = lgCachedPrefs;
    if (cached) return cached;
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithObjects:
        @"/var/mobile/Library/Preferences/com.wkk.systembox.plist",
        @"/var/jb/var/mobile/Library/Preferences/com.wkk.systembox.plist", nil];
    NSString *bundleDir = @"/var/containers/Bundle/Application";
    for (NSString *entry in [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:bundleDir error:nil]) {
        if ([entry hasPrefix:@".jbroot-"])
            [paths addObject:[[bundleDir stringByAppendingPathComponent:entry]
                stringByAppendingString:@"/var/mobile/Library/Preferences/com.wkk.systembox.plist"]];
    }
    for (NSString *path in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([d isKindOfClass:[NSDictionary class]]) { cached = d; break; }
    }
    if (!cached) cached = @{};
    lgCachedPrefs = cached;
    return cached;
}
void LGInvalidateGlassPreferenceCache(void) { lgCachedPrefs = nil; }
void LGReloadPreferences(void) { LGInvalidateGlassPreferenceCache(); }
id LGGlassPreferenceValue(NSString *key) { return LGLoadPrefsDict()[key]; }
BOOL LGHasExplicitPreferenceValue(NSString *key) { return LGLoadPrefsDict()[key] != nil; }
BOOL LG_prefBool(NSString *key, BOOL def) {
    id v = LGLoadPrefsDict()[key];
    return v ? [v boolValue] : def;
}
double LG_prefFloat(NSString *key, double def) {
    id v = LGLoadPrefsDict()[key];
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : def;
}
NSInteger LG_prefInteger(NSString *key, NSInteger def) {
    id v = LGLoadPrefsDict()[key];
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : def;
}
NSString *LG_prefString(NSString *key, NSString *def) {
    id v = LGLoadPrefsDict()[key];
    return [v isKindOfClass:[NSString class]] ? v : def;
}
BOOL LG_globalEnabled(void) { return LG_prefBool(@"Global.Enabled", YES); }
BOOL LGDebugLoggingEnabled(void) { return LG_prefBool(@"Debug.Logging.Enabled", NO); }
void LGLog(NSString *fmt, ...) {
    if (!LGDebugLoggingEnabled()) return;
    va_list args; va_start(args, fmt);
    NSLogv([@"[SystemXClock] " stringByAppendingString:fmt], args);
    va_end(args);
}
NSString *LGMainBundleIdentifier(void) { return [NSBundle mainBundle].bundleIdentifier ?: @""; }
BOOL LGIsSpringBoardProcess(void) { return [LGMainBundleIdentifier() isEqualToString:@"com.apple.springboard"]; }
BOOL LGIsPreferencesProcess(void) { return [LGMainBundleIdentifier() isEqualToString:@"com.apple.Preferences"]; }
BOOL LGIsExcludedSystemProcess(void) { return NO; }
BOOL LGIsAtLeastiOS16(void) { return @available(iOS 16, *); }
BOOL LGBackboardSafeModeActive(void) { return NO; }
void LGClearBackboardSafeMode(void) {}
NSString *LGRWBDefaultWidgetBundleIDsText(void) { return @""; }
double LGEffectiveBannerBlur(void) { return LG_prefFloat(@"Banner.Blur", 1.0); }
NSString *LGFilterTypeForHostPrefix(NSString *prefix) {
    for (int i = 0; i < 29; i++)
        if ([prefix isEqualToString:@(kLGHosts[i].prefPrefix)])
            return @(kLGHosts[i].filterType);
    return @"com.wkk.systembox.clockglass.refraction";
}
BOOL lgHostEnabled(NSString *host) {
    if ([host isEqualToString:@"Clock"]) return LG_prefBool(@"Clock.Enabled", NO);
    return LG_globalEnabled();
}
static NSMutableArray *lgReloadBlocks;
void lgObservePreferenceReload(void (^block)(void)) {
    if (!lgReloadBlocks) lgReloadBlocks = [NSMutableArray array];
    if (block) [lgReloadBlocks addObject:[block copy]];
}
void LGObservePreferenceChanges(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            [](CFNotificationCenterRef c, void *o, CFNotificationName n,
               const void *obj, CFDictionaryRef info) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    LGReloadPreferences();
                    for (void (^b)(void) in lgReloadBlocks) b();
                });
            },
            CFSTR("com.wkk.systembox.prefschanged"), NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}
double LGVariableFontAxisPreferenceValue(NSString *axis) {
    if ([axis isEqualToString:@"Weight"]) return LG_prefFloat(@"Clock.VariableFont.Weight", 750);
    if ([axis isEqualToString:@"Width"]) return LG_prefFloat(@"Clock.VariableFont.Width", 100);
    if ([axis isEqualToString:@"Height"]) return LG_prefFloat(@"Clock.VariableFont.Height", 300);
    if ([axis isEqualToString:@"Softness"]) return LG_prefFloat(@"Clock.VariableFont.Softness", 0);
    return 0;
}
double LGCurrentSpecularAngle(void) { return 0; }
BOOL hasAncestorOfClassName(UIView *v, NSString *name) {
    Class cls = NSClassFromString(name);
    for (UIView *p = v; p; p = p.superview)
        if (cls && [p isKindOfClass:cls]) return YES;
    return NO;
}
BOOL ancestorNameContains(UIView *v, NSString *sub) {
    for (UIView *p = v; p; p = p.superview)
        if ([NSStringFromClass([p class]) containsString:sub]) return YES;
    return NO;
}
BOOL isExactClass(id obj, NSString *name) {
    return [NSStringFromClass([obj class]) isEqualToString:name];
}
CGColorSpaceRef LGSharedRGBColorSpace(void) {
    static CGColorSpaceRef cs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cs = CGColorSpaceCreateDeviceRGB(); });
    return cs;
}
UIImage *LGNormalizedImageForUpload(UIImage *img) { return img; }
id LGTextureScaleKey(void) { return @"textureScale"; }
id LGBlurSettingKey(void) { return @"blur"; }
id LGImageStableCacheKey(UIImage *img) { return @(img.hash); }
void LGSetImageStableCacheKey(UIImage *img, id key) {}
void LGInjectGlassIntoMaterialGroupType(UIView *material, const void *key,
    NSString *groupName, NSString *filterType, UIEdgeInsets insets, double cornerRadius) {}
void LGResyncGlassGeometry(UIView *material) {}
void LGRemoveGlassFromMaterial(UIView *material) {}
BOOL LGMaterialHasGlass(UIView *material) { return NO; }
void LGScheduleClockRecoveryRefreshForPresentationChange(void) {}

@implementation LGClockMotionTracker
+ (instancetype)shared { static id s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [self new]; }); return s; }
- (void)trackMotion { self.deadline = CACurrentMediaTime() + 0.5; }
- (void)tick:(CADisplayLink *)link {}
@end
@implementation LGMotionDisplayLinkTarget
- (void)tick:(CADisplayLink *)link {}
@end

// ---------- 事件 helper（安全实现：时钟颜色生效，玻璃注入待 backboardd filter 注册展开）----------
static UIColor *LGClockTextColor(void) {
    if (LG_prefBool(@"Clock.CustomColor.Enabled", NO)) {
        NSString *hex = LG_prefString(@"Clock.CustomColor.Hex", @"#FFFFFF");
        unsigned rgb = 0;
        [[NSScanner scannerWithString:[hex stringByReplacingOccurrencesOfString:@"#" withString:@""]]
            scanHexInt:&rgb];
        return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0 alpha:1];
    }
    if (LG_prefBool(@"Clock.Rainbow.Enabled", NO)) {
        NSString *hex = LG_prefString(@"Clock.Rainbow.Color.0", @"#3DDEFA");
        unsigned rgb = 0;
        [[NSScanner scannerWithString:[hex stringByReplacingOccurrencesOfString:@"#" withString:@""]]
            scanHexInt:&rgb];
        return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0 alpha:1];
    }
    return nil;
}
static void LGApplyClockColorToLabel(UILabel *label) {
    if (!LG_prefBool(@"Clock.Enabled", NO)) return;
    if (!hasAncestorOfClassName(label, @"CSProminentTimeView") &&
        !hasAncestorOfClassName(label, @"SBFLockScreenDateView") &&
        !hasAncestorOfClassName(label, @"CSProminentDisplayView")) return;
    UIColor *color = LGClockTextColor();
    if (color) label.textColor = color;
}
void lgTimeEvent(UILabel *label) { LGApplyClockColorToLabel(label); }
void lgFontEvent(UILabel *label) { LGApplyClockColorToLabel(label); }
void lgDateViewEvent(UIView *view) {
    for (UIView *sub in view.subviews)
        if ([sub isKindOfClass:[UILabel class]]) LGApplyClockColorToLabel((UILabel *)sub);
}
void lgDateSubtitleEvent(UIView *view) { lgDateViewEvent(view); }
BOOL lgIsExcludedLabelClass(UILabel *label) { return NO; }
BOOL lgLabelTextLooksLikeTime(UILabel *label, id arg) {
    NSString *text = label.text;
    return [text containsString:@":"] && text.length <= 8;
}
BOOL lgIsNCVisual(UIView *view) {
    return ancestorNameContains(view, @"NCNotification") ||
           ancestorNameContains(view, @"PLPlatter");
}
BOOL lgIsCoverSheetBackground(UIView *view) {
    return ancestorNameContains(view, @"CoverSheet") ||
           ancestorNameContains(view, @"CSProminent");
}
void lgRecordAlpha(UIView *view, double alpha, BOOL force) {}
void lgAlphaEvent(UIView *view) {}
void lgHostWindowEvent(UIView *host) { lgDateViewEvent(host); }
void lgHostLayoutEvent(UIView *host) {}
void lgHostLayoutEvent2(UIView *host) {}
void lgNotificationEvent(UIView *view) {}
void lgSectionHeaderEvent(UIView *view) {}
void lgToggleEventAsync(UIView *view) {}
void lgGlyphControlEvent(UIView *view) {}
void lgApplyHideNCVisual(UIView *view) {}
void lgHideNCVisualsInTree(UIView *view) {}
void lgNotificationListEvent(UIView *view) {}
void lgMRUArtworkUpdate(UIView *view) {}
CGRect lgAdjustedFrame(UIView *view, CGRect frame) { return frame; }
id lgFindClockState(UIView *view) { return nil; }
UIView *lgFindSubview(UIView *view, NSString *className) {
    if (!view || !className.length) return nil;
    Class cls = NSClassFromString(className);
    for (UIView *sub in view.subviews) {
        if (cls && [sub isKindOfClass:cls]) return sub;
        UIView *found = lgFindSubview(sub, className);
        if (found) return found;
    }
    return nil;
}


@implementation LGClockState (LGFix)
- (void)scheduleApply:(NSString *)reason {
    if (self.scheduled) return;
    self.scheduled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.scheduled = NO;
        [self applyReason:reason];
    });
}
- (void)updatePullBlur {}
- (BOOL)nativeTimeNeedsHiding { return NO; }
- (void)reassertNativeTimeHidden {}
- (void)emitSummaryIfNeeded {}
- (void)restore {}
@end
@implementation LGClockFontStore (LGFix)
- (void)loadFont { /* 内嵌字体数据未随源码交付，fontAtPointSize 返回 nil 走原生字体 */ }
@end
@implementation LGLiveBackdropView (LGFix)
- (instancetype)initWithFrame:(CGRect)f groupName:(NSString *)g {
    return [self initWithFrame:f groupName:g
                    filterType:@"com.wkk.systembox.clockglass.refraction"];
}
- (instancetype)initWithFrame:(CGRect)f groupName:(NSString *)g filterType:(NSString *)t {
    self = [super initWithFrame:f];
    if (self) { self.lgGroupName = g; self.lgFilterType = t; }
    return self;
}
- (void)updateNativeBlurOverlayWithRadius:(double)r { self.nativeBlurRadius = r; }
- (void)reapplyFilterForParameterReload { [self applyFilters]; }
- (void)lgInvalidateFilterContents { self.filterAttached = NO; }
- (BOOL)lgFilterAttached { return self.filterAttached; }
@end
// ---------- ctor（原 0xb740 + 0x127f8）----------
%ctor {
    // 0x127f8: Darwin prefschanged 观察者 -> 主队列 LGInvalidateGlassPreferenceCache
    //          + LGReloadPreferences + 遍历 lgObservePreferenceReload blocks
    // 0xb740: 先装 MRUArtworkView 3 hook（所有 UIKit 进程）；
    //   非 SpringBoard 返回；SpringBoard 内读 safe-mode 状态（全局 0x55fb8）、
    //   注册 BackboarddSafeMode 通知、预热 [LGClockFontStore shared]、
    //   监听 LGLiveBackdropViewFilterDidAttach、lgObservePreferenceReload(reconcile 0xc5b4)，
    //   再装其余 53 hook。Logos %hook 全装与原行为有别，精确复刻需手动 MSHookMessageEx。
    LGObservePreferenceChanges();
    %init(LGMru);
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if ([bundleID isEqualToString:@"com.apple.springboard"] ||
        [bundleID isEqualToString:@"com.apple.Preferences"]) {
        %init(LGMain);
    }
}
