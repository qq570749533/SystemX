#!/bin/bash
set -euo pipefail
SDK="$1"
LOGOS="$2"
CFLAGS="-arch arm64e -isysroot $SDK -miphoneos-version-min=16.0 -O2 -fobjc-arc -Ivendor/include -Ivendor -include vendor/include/compat.h -Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-function -Wno-objc-root-class -ferror-limit=0 -Wno-unknown-warning-option -Wno-error=objc-method-access -Wno-error=objc-forward-class -Wno-error=arc-performSelector-leaks"
LDFLAGS="-undefined dynamic_lookup"
rm -rf build
mkdir -p build/gen build/root/Library/MobileSubstrate/DynamicLibraries \
  build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle
cp -R layout/Library/. build/root/Library/

# 拆分第三阶段:清理与断言(第二阶段 12 dylib 结构不变)。
# 按注入进程拆 dylib,同进程功能不重叠。
# 主 SystemBox 只注入 SpringBoard;Apps 只 UIKit/TextInput(通用键盘/
# 手势/电池/AppBadge,守卫家族构造第一步返回);WeChat/TikTok/Camera/
# Photos/Record 专用;第一阶段 Legacy 再拆 Preferences/Store(Swift 只
# 在此)/SystemApps(明确系统应用+mobiletimerd)/Services(chronod/
# WidgetRenderer/Siri 服务);Beam 保持独立。共 12 个 dylib。
# 公共门控/swizzle 核心 SystemBoxCommon.m 静态编入每份(隐藏符号),
# 不新增公共 dylib。混合文件按角色编译多份,安装入口按角色分流,
# 自有 ObjC 类名按角色后缀改名,防同进程重复注册。
SBX_CLASSES="B1BadgeView B1TouchRootVC B1TouchWindow B5CWeakBox B5DGradientRamp B5DSPApp B5DSPAppCell B5DSPBlockController B5DSPButtonTarget B5DWXMonitor B5DWXProxy B5DWXVolume MM2Evanesco MM2NFController MM2NFInteraction MM2NFTestRequest MM2NFWindow MM3NotesManager MM3ProgressSlider MM3SlideshowManager MM3WeakHolder MM4ExplosionParticleView MM4PowerMenuViewController MM5BKeyBarWatchdog MM5BQuickButton MM5BQuickTapHandler MM5ELiquidSiriEdgeView MM5FBundleRow MM5HCowbellView MM5HIndicatorHandler MM5IArtworkView MM5IBeamClient MM5IBeamView MM5IImmediatePan MM5INativeCoordinator MM5IOverlay MM5IPanel MM5IPassthroughWindow MM5IPillButton MM5IRootController MM5ITorchBackend MM5ITorchButton MM5IWidthIndicator MMRecorderBubbleView MMRecorderBubbleWindow RingVolumeRingerSliderView SBGracefulCloseFolderTapTarget SBTwoFingerDoubleTapClearNotificationsTarget SBXAlarmProxy SBXCraneHandler SBXCranePickerView SBXCraneSwipeGesture SBXLensTimerTarget SBXRippleDriver SBXRippleObserver SBXRipplePinch SBXSwipeVeto SSPanGestureRecognizer"
perl "$LOGOS" SystemBox/Tweak.x > build/gen/Tweak.mm
test -s build/gen/Tweak.mm
clang -arch arm64e -isysroot "$SDK" -miphoneos-version-min=16.0 -O2 -Ivendor -c vendor/fishhook/fishhook.c -o build/gen/fishhook.o
# StoreID Swift 只进 Store(AppStore),其余 dylib 不带 Swift。
SWIFT_SDK="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo "$SDK")"
test -d "$SWIFT_SDK" || SWIFT_SDK="$SDK"
xcrun swiftc -emit-object -O -target arm64e-apple-ios16.0 -sdk "$SWIFT_SDK" \
  SystemBox/StoreAdamID.swift -o build/gen/StoreAdamID.o
test -s build/gen/StoreAdamID.o

build_role() {
  local name="$1" role="$2" suffix="$3"; shift 3
  local renames=""
  for cls in $SBX_CLASSES; do renames="$renames -D$cls=$cls$suffix"; done
  # shellcheck disable=SC2086
  clang++ $CFLAGS -fvisibility=hidden -DSBX_ROLE_$role $renames -dynamiclib \
    -x objective-c SystemBox/SystemBoxCommon.m SystemBox/SystemBoxEntry.m \
    "$@" $LDFLAGS \
    -o "build/root/Library/MobileSubstrate/DynamicLibraries/$name.dylib"
  strip -x "build/root/Library/MobileSubstrate/DynamicLibraries/$name.dylib"
  codesign -f -s - --digest-algorithm sha256 -i "$name.dylib" \
    "build/root/Library/MobileSubstrate/DynamicLibraries/$name.dylib"
  cp "SystemBox/$name.plist" build/root/Library/MobileSubstrate/DynamicLibraries/
}
FW="-framework UIKit -framework Foundation -weak_framework QuartzCore -weak_framework CoreGraphics -weak_framework CoreImage -weak_framework CoreMotion -weak_framework Photos -weak_framework PhotosUI -weak_framework AudioToolbox -weak_framework AVFoundation -weak_framework AVKit -weak_framework CoreMedia"
# shellcheck disable=SC2086
build_role SystemBox MAIN SB \
  -x objective-c++ build/gen/Tweak.mm SystemBox/RingVolume.m \
    SystemBox/RingVolumeRingerSliderView.m SystemBox/AutoLockSchedule.m \
  -x objective-c SystemBox/MergedMore.m SystemBox/MergedMore2.m \
    SystemBox/MergedMore3.m SystemBox/MergedTen.m SystemBox/MergedTen2.m \
    SystemBox/MergedBatch1.m SystemBox/MergedBatch2.m \
    SystemBox/MergedBatch3.m SystemBox/MergedBatch4.m \
    SystemBox/MergedBatch5A.m SystemBox/MergedBatch5C.m \
    SystemBox/MergedBatch5D.m SystemBox/MergedBatch5E.m \
    SystemBox/MergedBatch5F.m SystemBox/MergedBatch5G.m \
    SystemBox/MergedBatch5H.m SystemBox/MergedBatch5I.m \
    SystemBox/MergedBatteryFaceDown.m \
  -x none build/gen/fishhook.o $FW
# shellcheck disable=SC2086
build_role SystemBoxApps APPS Apps \
  -x objective-c SystemBox/KBDefault.m SystemBox/OledKeyboard.m \
    SystemBox/MergedMore.m SystemBox/MergedMore3.m SystemBox/MergedTen.m \
    SystemBox/MergedBatch1.m SystemBox/MergedBatch3.m \
    SystemBox/MergedBatch5B.m SystemBox/MergedBatch5G.m $FW
# shellcheck disable=SC2086
build_role SystemBoxWeChat WECHAT WX \
  -x objective-c SystemBox/MergedMore2.m SystemBox/MergedBatch5D.m \
  -x none build/gen/fishhook.o \
  -framework UIKit -framework Foundation \
  -weak_framework QuartzCore -weak_framework CoreGraphics \
  -weak_framework AudioToolbox -weak_framework AVFoundation \
  -weak_framework CoreMedia
# shellcheck disable=SC2086
build_role SystemBoxTikTok TIKTOK TT \
  -x objective-c SystemBox/MergedBatch5G.m \
  -framework UIKit -framework Foundation \
  -weak_framework QuartzCore -weak_framework CoreGraphics
# shellcheck disable=SC2086
build_role SystemBoxCamera CAMERA Cam \
  -x objective-c SystemBox/MergedMore2.m SystemBox/MergedTen2.m \
  -x none build/gen/fishhook.o $FW
# shellcheck disable=SC2086
build_role SystemBoxPhotos PHOTOS Pho \
  -x objective-c++ build/gen/Tweak.mm \
  -x objective-c SystemBox/MergedMore.m SystemBox/MergedMore3.m $FW
# shellcheck disable=SC2086
build_role SystemBoxPreferences PREFS Pref \
  -x objective-c SystemBox/InternalStorageSettings_CN.m \
    SystemBox/MergedMore.m SystemBox/MergedTen.m \
    SystemBox/MergedBatch4.m SystemBox/MergedBatch5B.m \
    SystemBox/MergedBatch5D.m SystemBox/MergedBatch5E.m \
    SystemBox/MergedBatteryFaceDown.m \
  -x none build/gen/fishhook.o $FW
# shellcheck disable=SC2086
build_role SystemBoxStore STORE Store \
  -x objective-c SystemBox/MergedTen.m \
    SystemBox/MergedBatch5D.m SystemBox/MergedBatch5F.m \
  -x none build/gen/StoreAdamID.o \
  -L"$SWIFT_SDK/usr/lib/swift" -lswiftCore $FW
# shellcheck disable=SC2086
build_role SystemBoxSystemApps SYSAPPS Sys \
  -x objective-c++ SystemBox/SafariDownloadClear.m \
  -x objective-c SystemBox/MergedMore3.m SystemBox/MergedTen.m \
    SystemBox/MergedTen2.m SystemBox/MergedBatch3.m \
    SystemBox/MergedBatch4.m SystemBox/MergedBatch5A.m \
    SystemBox/MergedBatch5C.m SystemBox/MergedBatch5D.m $FW
# shellcheck disable=SC2086
build_role SystemBoxServices SERVICES Svc \
  -x objective-c SystemBox/MergedMore3.m SystemBox/MergedBatch5E.m $FW
# Record:replayd 专用,Foundation only,不带公共核心/入口
# shellcheck disable=SC2086
clang $CFLAGS -fvisibility=hidden -dynamiclib \
  -x objective-c SystemBox/RecordReplay.m $LDFLAGS \
  -framework Foundation \
  -o build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxRecord.dylib
strip -x build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxRecord.dylib
codesign -f -s - --digest-algorithm sha256 -i "SystemBoxRecord.dylib" \
  build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxRecord.dylib
cp SystemBox/SystemBoxRecord.plist build/root/Library/MobileSubstrate/DynamicLibraries/

# 光束瘦 dylib:Foundation only,Filter mediaserverd,不链 UIKit
# shellcheck disable=SC2086
# 原版 BeamMedia:install_name 与 libsubstrate 均 @loader_path/.jbroot
# (RootHide 下 mediaserverd 加载靠此);造同名 stub 链接,运行时解析真库。
printf 'void MSHookFunction(void *a, void *b, void **c) {}\n' > build/gen/substrate_stub.c
clang -arch arm64e -isysroot "$SDK" -miphoneos-version-min=16.0 -dynamiclib \
  -install_name "@loader_path/.jbroot/usr/lib/libsubstrate.dylib" \
  build/gen/substrate_stub.c -o build/gen/libsubstrate.dylib
clang $CFLAGS -dynamiclib SystemBox/SystemBoxBeam.m $LDFLAGS \
  -install_name "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib" \
  -framework Foundation -Lbuild/gen -lsubstrate \
  -o build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib
strip -x build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib
codesign -f -s - --digest-algorithm sha256 -i "SystemBoxBeam.dylib" \
  build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib
cp SystemBox/SystemBoxBeam.plist \
   build/root/Library/MobileSubstrate/DynamicLibraries/
# Flashlight18 .ca 随包(方案B):仓内 base64 归档(二进制无法经
# 快照推送),解包落 SystemBoxPrefs.bundle/Flashlight27.bundle/
CA_DIR="build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/Flashlight27.bundle"
mkdir -p "$CA_DIR"
base64 -d -i "$CA_DIR/Flashlight-Dynamic.ca.tar.xz.b64" | tar -xJf - -C "$CA_DIR"
rm -f "$CA_DIR/Flashlight-Dynamic.ca.tar.xz.b64"
test "$(find "$CA_DIR/Flashlight-Dynamic.ca" -type f | wc -l | tr -d ' ')" -eq 18 || { echo "Flashlight-Dynamic.ca file count != 18"; exit 1; }
test -s "$CA_DIR/Flashlight-Dynamic.ca/main.caml"
test -s "$CA_DIR/Flashlight-Dynamic.ca/index.xml"
test -s "$CA_DIR/Flashlight-Dynamic.ca/assetManifest.caml"
# LiquidSiri 原版素材:仓内 base64,解码落 SystemBox.bundle 明文
SIRI_DIR="build/root/Library/Application Support/SystemBox.bundle"
for asset in NewSiri.metallib EdgeNoise.r8; do
  base64 -d -i "$SIRI_DIR/$asset.b64" > "$SIRI_DIR/$asset"
  rm -f "$SIRI_DIR/$asset.b64"
  test -s "$SIRI_DIR/$asset"
done

# shellcheck disable=SC2086
clang $CFLAGS -bundle SystemBoxPrefs/SystemBoxPrefs.m $LDFLAGS \
  -framework UIKit -framework CoreGraphics -framework AudioToolbox \
  -o build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs
strip -x build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs
codesign -f -s - build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs
cp SystemBoxPrefs/Resources/* build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/
# 临时绕过面容 CC 模块 bundle(CCSupport 加载)
mkdir -p build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle
# shellcheck disable=SC2086
clang $CFLAGS -bundle SystemBoxPassByCC/PassByCC.m $LDFLAGS \
  -framework UIKit -framework Foundation \
  -F"$SDK/System/Library/PrivateFrameworks" -framework ControlCenterUIKit \
  -o build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC
strip -x build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC
codesign -f -s - build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC
test -s build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/Info.plist || { echo "missing PassByCC Info.plist"; exit 1; }
mkdir -p build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle
clang $CFLAGS -bundle SystemBoxCCRespring/CCRespring.m $LDFLAGS -framework UIKit -framework Foundation -F"$SDK/System/Library/PrivateFrameworks" -framework ControlCenterUIKit -o build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring
strip -x build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring
codesign -f -s - build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring
# 电源模块图标用 CCRespring 原版转圈圆点图(layout 内 Icon/SettingsIcon),不再复制 PassBy 笑脸图
test -s build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/Icon@3x.png || { echo "missing CCRespring Icon@3x.png"; exit 1; }
test -s build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SettingsIcon@2x.png || { echo "missing CCRespring SettingsIcon@2x.png"; exit 1; }
test -s build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/Info.plist || { echo "missing CCRespring Info.plist"; exit 1; }
# 两个 CC bundle 不带 _CodeSignature(codesign 生成的 CodeResources,用户要求去除;
# 二进制自身嵌入签名保留,CCSupport 加载不受影响)
rm -rf build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/_CodeSignature \
       build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/_CodeSignature
if find build/root -name '_CodeSignature' | grep -q .; then
  echo "_CodeSignature found in package root"; exit 1
fi
for f in Root Info FeaturesCC FeaturesLock FeaturesDesktop FeaturesCamera FeaturesKeyboard FeaturesApps FeaturesSystem FeaturesRecord HideSerial; do
  test -s "build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/$f.plist" || { echo "missing $f.plist"; exit 1; }
done
test -s build/root/Library/PreferenceLoader/Preferences/SystemBoxPrefs.plist
test -s build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/entry.plist || { echo "missing entry.plist"; exit 1; }
ls build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/icon*.png >/dev/null 2>&1 || { echo "missing icon png"; exit 1; }
# 安装/卸载脚本必须存在且语法正确,缺失静默漏打包会残留清理逻辑
for script in debian/postinst debian/prerm; do
  test -s "$script" || { echo "missing $script"; exit 1; }
  sh -n "$script" || { echo "syntax error in $script"; exit 1; }
  if grep -q "$(printf '\r')" "$script"; then echo "CRLF in $script"; exit 1; fi
done

find build/root -type d -exec chmod 755 {} +
find build/root -type f -exec chmod 644 {} +
chmod 755 build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib \
  build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs \
  build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC \
  build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring

# control 断言:无空行、四字段与版本确切
if grep -q '^$' control; then echo "control has blank line"; exit 1; fi
grep -qx 'Package: com.systembox' control
grep -qx 'Name: 系统增强' control
grep -qx 'Maintainer: 系统增强' control
grep -qx 'Architecture: iphoneos-arm64e' control
VER=$(awk '/^Version:/{print $2; exit}' control)
test -n "$VER" || { echo "empty Version in control"; exit 1; }
if find build/root \( -name '*.dSYM' -o -name '*.dwarf' \) | grep -q .; then
  echo "dSYM found in package root"; exit 1
fi
python3 - <<'PYEOF'
import glob, struct
expect = {
    'build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs': 8,
    'build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC': 8,
    'build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring': 8,
}
paths = sorted(glob.glob('build/root/**/*.dylib', recursive=True)) + \
        ['build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs',
         'build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC',
         'build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring']
for path in paths:
    d = open(path, 'rb').read()
    magic, cputype, subtype, filetype = struct.unpack_from('<IiiI', d, 0)
    print(path, len(d), hex(magic), hex(cputype & 0xffffffff), hex(subtype & 0xffffffff), filetype)
    assert magic == 0xfeedfacf and (cputype & 0xffffffff) == 0x100000c
    assert (subtype & 0xffffffff) == 0x80000002, 'not single arm64e'
    assert b'__DWARF' not in d, f'DWARF in {path}'
    want = expect.get(path, 6)
    assert filetype == want, f'{path} filetype {filetype} != {want}'
PYEOF

for bin in build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib \
           build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs; do
  undef=$(nm -u "$bin" 2>/dev/null | grep -E '(__Z[0-9]+(SB|LG)|_OBJC_CLASS_\$_(LG|SBX|SB[A-Z]))' || true)
  if [ -n "$undef" ]; then echo "undefined internal symbols in $bin:"; echo "$undef"; exit 1; fi
done

# 主 dylib 私有类引用断言:出现即沙盒 App/Preferences dlopen 静默失败
for bin in build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib; do
  priv=$(nm -u "$bin" 2>/dev/null | grep -E '_OBJC_CLASS_\$_(_?(CS|NC|SB|WG|CC|ST|MT|PX|PU|PH|PG|RP|BC|MRU|PL)|AVSystem|CB|DND|MC)' || true)
  if [ -n "$priv" ]; then echo "private classrefs in $bin (dlopen fails in apps):"; echo "$priv"; exit 1; fi
done
# 包内 12 个 dylib(主/Apps/WeChat/TikTok/Camera/Photos/Preferences/
# Store/SystemApps/Services/Record/Beam)+ 12 个注入 plist;主 filter
# 只有 SpringBoard,Apps 只有 UIKit/TextInput,其余不得出现 UIKit
# 全进程过滤;Legacy 已拆完,不得残留。
test "$(ls build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib | wc -l)" -eq 12
test "$(ls build/root/Library/MobileSubstrate/DynamicLibraries/*.plist | wc -l)" -eq 12
test ! -e build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxLegacy.dylib
test ! -e SystemBox/SystemBoxLegacy.plist
python3 - <<'PYEOF'
import glob, os, plistlib, re
base='build/root/Library/MobileSubstrate/DynamicLibraries'
expect={
 'SystemBox':(['com.apple.springboard'],[]),
 'SystemBoxApps':(['com.apple.UIKit','com.apple.TextInput'],[]),
 'SystemBoxWeChat':(['com.tencent.xin'],[]),
 'SystemBoxTikTok':(['com.zhiliaoapp.musically'],[]),
 'SystemBoxCamera':(['com.apple.camera'],[]),
 'SystemBoxPhotos':(['com.apple.mobileslideshow'],[]),
 'SystemBoxPreferences':(['com.apple.Preferences'],[]),
 'SystemBoxStore':(['com.apple.AppStore','com.apple.AppStore.ProductPageExtension','com.apple.AppStore.SubscribePageExtension'],['appstored']),
 'SystemBoxSystemApps':(['com.apple.mobilesafari','com.apple.DocumentsApp','com.apple.mobilephone','com.apple.MobileSMS','com.apple.mobiletimer','com.apple.mobilenotes','com.apple.MediaRemoteUI','org.coolstar.SileoStore'],['mobiletimerd']),
 'SystemBoxServices':(['com.apple.chronod','com.apple.chrono.WidgetRenderer-Default','com.apple.chrono.WidgetRenderer-CarPlay','com.apple.SiriViewService','com.apple.siri.SystemUI','com.apple.SiriUI'],[]),
 'SystemBoxRecord':([],[ 'replayd']),
 'SystemBoxBeam':(None,None),
}
for name,(bundles,exes) in expect.items():
    assert os.path.getsize(f'{base}/{name}.dylib')>0, name
    raw=open(f'SystemBox/{name}.plist').read()
    got_b=re.findall(r'"([A-Za-z0-9_.-]+)"',raw)
    if bundles is not None:
        assert got_b==bundles+exes,(name,got_b)
for name in ('SystemBoxWeChat','SystemBoxTikTok','SystemBoxCamera','SystemBoxPhotos','SystemBoxRecord','SystemBoxPreferences','SystemBoxStore','SystemBoxSystemApps','SystemBoxServices'):
    raw=open(f'SystemBox/{name}.plist').read()
    assert 'com.apple.UIKit' not in raw,name
    assert 'com.apple.springboard' not in raw,name
    if name not in ('SystemBoxWeChat','SystemBoxTikTok'):
        assert 'com.tencent.xin' not in raw and 'musically' not in raw,name
# 设置 key 全部有归属:171 个 key 必须在源码中出现
keys=[]
def walk(x):
    if isinstance(x,dict):
        if isinstance(x.get('key'),str): keys.append(x['key'])
        for v in x.values(): walk(v)
    elif isinstance(x,list):
        for v in x: walk(v)
for f in glob.glob('SystemBoxPrefs/Resources/Features*.plist')+['SystemBoxPrefs/Resources/HideSerial.plist','SystemBoxPrefs/Resources/Root.plist']:
    walk(plistlib.load(open(f,'rb')))
src=''
for f in glob.glob('SystemBox/*'):
    try: src+=open(f,errors='ignore').read()
    except Exception: pass
missing=[k for k in keys if k not in src]
assert not missing,missing
assert len(keys)==171 and len(set(keys))==171,(len(keys),len(set(keys)))
print('split manifest ok',len(keys),'keys')
PYEOF
# Swift 只在 Store:其余 dylib 不得引用 libswiftCore/SBXStoreAdamID
for bin in build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib; do
  case "$bin" in *SystemBoxStore.dylib) continue;; esac
  if nm -u "$bin" 2>/dev/null | grep -q 'swift\|SBXStoreAdamID'; then
    echo "swift symbol leaked into $bin"; nm -u "$bin" | grep 'swift\|SBXStoreAdamID'; exit 1
  fi
done
# 未定义符号断言:rebind_symbols 必须静态链入(主/Prefs/Camera/WeChat),
# 不得靠 dynamic_lookup 蒙混;MSHookFunction 只许 Beam(stub 链 libsubstrate)
for bin in build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib; do
  if nm -u "$bin" 2>/dev/null | grep -q '_rebind_symbols'; then
    echo "undefined _rebind_symbols in $bin"; exit 1
  fi
  case "$bin" in *SystemBoxBeam.dylib) continue;; esac
  if nm -u "$bin" 2>/dev/null | grep -q '_MSHookFunction'; then
    echo "undefined _MSHookFunction in $bin"; exit 1
  fi
done
# 第三阶段断言:链接库清单/fishhook 归属/探针残留/素材与图标/脚本无 killall
python3 - <<'PYEOF'
import glob, os, struct
base = 'build/root/Library/MobileSubstrate/DynamicLibraries'
def libs(path):
    d = open(path, 'rb').read()
    ncmd = struct.unpack_from('<I', d, 16)[0]
    off, out = 32, []
    for _ in range(ncmd):
        cmd, size = struct.unpack_from('<II', d, off)
        if cmd in (0xc, 0x80000018, 0x18, 0x1f, 0x8000001c):
            no = struct.unpack_from('<I', d, off + 8)[0]
            end = d.index(b'\0', off + no)
            out.append(d[off + no:end].decode())
        off += size
    return out, d
for path in sorted(glob.glob(base + '/*.dylib')):
    name = os.path.basename(path)
    linked, raw = libs(path)
    names = [os.path.basename(x) for x in linked]
    print(name, names)
    assert not any('PrivateFrameworks' in x for x in linked), (name, linked)
    if name != 'SystemBoxStore.dylib':
        assert not any('swift' in x.lower() for x in names), (name, names)
    # fishhook 只许主/Preferences/Camera/WeChat(快门微信静音/内部存储)
    if name not in ('SystemBox.dylib', 'SystemBoxPreferences.dylib',
                    'SystemBoxCamera.dylib', 'SystemBoxWeChat.dylib'):
        assert b'rebind_symbols' not in raw, f'fishhook leaked into {name}'
    assert b'SystemBoxProbe' not in raw and b'C27Probe' not in raw, name
    assert b'SystemBoxLegacy' not in raw, name
# Record/Beam 只 Foundation(+Beam libsubstrate),不带 UIKit
for name in ('SystemBoxRecord.dylib', 'SystemBoxBeam.dylib'):
    linked, _ = libs(f'{base}/{name}')
    assert not any('UIKit' in x for x in linked), (name, linked)
print('link manifest ok')
PYEOF
for script in debian/postinst debian/prerm; do
  if grep -q 'killall' "$script"; then echo "killall in $script"; exit 1; fi
done
SIRI_DIR="build/root/Library/Application Support/SystemBox.bundle"
test "$(stat -f%z "$SIRI_DIR/NewSiri.metallib")" -eq 84077 || { echo "NewSiri.metallib size changed"; exit 1; }
test "$(stat -f%z "$SIRI_DIR/EdgeNoise.r8")" -eq 256000 || { echo "EdgeNoise.r8 size changed"; exit 1; }
test "$(shasum -a 256 "$SIRI_DIR/NewSiri.metallib" | cut -d' ' -f1)" = "9d10585e3344a114324953c2858af4ddbdb38f95b8d755635c85e6acb26fd85f" || { echo "NewSiri.metallib hash changed"; exit 1; }
test "$(shasum -a 256 "$SIRI_DIR/EdgeNoise.r8" | cut -d' ' -f1)" = "1fbfd85a0bd568a438d499defdbddca678ac5137eea5433c36bcc8d696e5841e" || { echo "EdgeNoise.r8 hash changed"; exit 1; }
CCRES="build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle"
test "$(stat -f%z "$CCRES/Icon@3x.png")" -eq 1808 || { echo "CCRespring Icon@3x size changed"; exit 1; }
test "$(stat -f%z "$CCRES/SettingsIcon@2x.png")" -eq 6199 || { echo "CCRespring SettingsIcon size changed"; exit 1; }
test -s build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib
grep -q mediaserverd build/root/Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.plist

DEB="com.systembox_${VER}_iphoneos-arm64e.deb"
bash scripts/pack-deb.sh build/root control "$DEB"
python3 - "$DEB" "$VER" <<'PYEOF'
import io, lzma, sys, tarfile
deb, ver = sys.argv[1:3]
data = open(deb, 'rb').read()
assert data[:8] == b'!<arch>\n', 'not ar archive'
members = {}
offset = 8
while offset + 60 <= len(data):
    header = data[offset:offset + 60]
    name = header[:16].decode().strip().rstrip('/')
    size = int(header[48:58].decode().strip())
    members[name] = data[offset + 60:offset + 60 + size]
    offset += 60 + size + (size % 2)
assert members.get('debian-binary') == b'2.0\n', members.keys()
for tar_name in ('control.tar.xz', 'data.tar.xz'):
    assert tar_name in members, f'missing {tar_name}'
    raw = lzma.decompress(members[tar_name])
    off = 0
    while off + 512 <= len(raw):
        header = raw[off:off + 512]
        if header == b'\0' * 512:
            break
        assert header[156:157] not in (b'x', b'g'), f'PAX header in {tar_name}'
        assert header[257:262] == b'ustar', f'not USTAR in {tar_name}'
        size_field = header[124:136].split(b'\0')[0].strip()
        member_size = int(size_field, 8) if size_field else 0
        off += 512 + ((member_size + 511) // 512) * 512
with tarfile.open(fileobj=io.BytesIO(members['control.tar.xz']), mode='r:xz') as tf:
    ctrl = tf.extractfile('./control').read().decode()
    ctrl_members = {m.name: m for m in tf.getmembers()}
for script in ('./postinst', './prerm'):
    assert script in ctrl_members, f'missing {script} in control.tar'
    assert ctrl_members[script].mode & 0o777 == 0o755, f'{script} not 755'
assert '\n\n' not in ctrl, 'blank line in packaged control'
fields = dict(line.split(': ', 1) for line in ctrl.strip().splitlines() if ': ' in line)
assert fields.get('Package') == 'com.systembox', fields
assert fields.get('Name') == '系统增强', fields
assert fields.get('Maintainer') == '系统增强', fields
assert 'Author' not in fields, fields
assert fields.get('Version') == ver and ver, fields
with tarfile.open(fileobj=io.BytesIO(members['data.tar.xz']), mode='r:xz') as tf:
    names = set(tf.getnames())
for required in ('./Library/MobileSubstrate/DynamicLibraries/SystemBox.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBox.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxApps.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxApps.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxWeChat.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxWeChat.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxTikTok.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxTikTok.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxCamera.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxCamera.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxPhotos.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxPhotos.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxPreferences.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxPreferences.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxStore.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxStore.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxSystemApps.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxSystemApps.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxServices.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxServices.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxRecord.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxRecord.plist',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.plist',
                 './Library/PreferenceBundles/SystemBoxPrefs.bundle/Flashlight27.bundle/Flashlight-Dynamic.ca/main.caml',
                 './Library/PreferenceBundles/SystemBoxPrefs.bundle/Flashlight27.bundle/Flashlight-Dynamic.ca/index.xml',
                 './Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/Info.plist',
                 './Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC',
                 './Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/Info.plist',
                 './Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring',
                 './Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/Icon@3x.png',
                 './Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SettingsIcon@2x.png',
                 './Library/Application Support/SystemBox.bundle/NewSiri.metallib',
                 './Library/Application Support/SystemBox.bundle/EdgeNoise.r8',
                 './Library/PreferenceBundles/SystemBoxPrefs.bundle/Flashlight27.bundle/Flashlight-Dynamic.ca/assetManifest.caml'):
    assert required in names, f'missing {required} in deb'
for page in ('FeaturesCC', 'FeaturesLock', 'FeaturesDesktop',
             'FeaturesCamera', 'FeaturesKeyboard', 'FeaturesApps',
             'FeaturesSystem', 'FeaturesRecord', 'HideSerial'):
    required = f'./Library/PreferenceBundles/SystemBoxPrefs.bundle/{page}.plist'
    assert required in names, f'missing {required} in deb'
assert not any('SystemBoxLegacy' in n for n in names), 'Legacy still in deb'
for banned in ('KBDefault', 'OledKeyboard', 'InternalStorageSettings_CN'):
    assert not any(banned in n for n in names), f'{banned} still in deb'
for old in ('Folder', 'Photos', 'Desktop', 'General', 'Disable', 'Hide'):
    assert f'./Library/PreferenceBundles/SystemBoxPrefs.bundle/{old}.plist' not in names, f'old {old}.plist still in deb'
ca_files = [n for n in names if 'Flashlight-Dynamic.ca/' in n and n.rsplit('.',1)[-1] in ('png','caml','xml')]
assert len(ca_files) == 18, f'Flashlight-Dynamic.ca files {len(ca_files)} != 18'
assert not any(n.endswith('.b64') for n in names), 'b64 archive leaked into deb'
print('deb verify ok', deb, len(data))
PYEOF
ls -lh *.deb
