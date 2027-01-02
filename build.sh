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

build_tweak() {
  local name="$1" src="$2"; shift 2
  perl "$LOGOS" "$src" > "build/gen/$name.mm"
  test -s "build/gen/$name.mm"
  # shellcheck disable=SC2086
  clang++ $CFLAGS -dynamiclib "build/gen/$name.mm" $LDFLAGS "$@" \
    -o "build/root/Library/MobileSubstrate/DynamicLibraries/$name.dylib"
  codesign -f -s - --digest-algorithm sha256 -i "$name.dylib" "build/root/Library/MobileSubstrate/DynamicLibraries/$name.dylib"
}

clang -arch arm64e -isysroot "$SDK" -miphoneos-version-min=16.0 -O2 -Ivendor -c vendor/fishhook/fishhook.c -o build/gen/fishhook.o
# StoreID 原版 Swift Mirror 提取器(StoreAdamID.swift):只依赖标准库。
# 优先用 Xcode 真 SDK 编 Swift(theos SDK 可能缺 swiftinterface),
# 链接时只加 libswiftCore(系统 /usr/lib/swift,dyld cache 内)。
SWIFT_SDK="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo "$SDK")"
test -d "$SWIFT_SDK" || SWIFT_SDK="$SDK"
xcrun swiftc -emit-object -O -target arm64e-apple-ios16.0 -sdk "$SWIFT_SDK" \
  SystemBox/StoreAdamID.swift -o build/gen/StoreAdamID.o
test -s build/gen/StoreAdamID.o
# 输入法/OLED/内部存储/锁屏录屏 replayd 侧并入主 dylib,包内只剩 1 个 dylib。主 dylib 注入
# SpringBoard/Preferences/UIKit 等进程,必须能在沙盒 App/Preferences 里
# dlopen:私有类一律 objc_getClass/NSClassFromString 动态查找(无私有类
# 直接引用,下方 CI 断言),非 UIKit 框架全弱链。
build_tweak SystemBox SystemBox/Tweak.x build/gen/fishhook.o build/gen/StoreAdamID.o -L"$SWIFT_SDK/usr/lib/swift" -lswiftCore -x objective-c++ SystemBox/RingVolume.m SystemBox/RingVolumeRingerSliderView.m SystemBox/SafariDownloadClear.m SystemBox/AutoLockSchedule.m -x objective-c SystemBox/KBDefault.m SystemBox/OledKeyboard.m SystemBox/InternalStorageSettings_CN.m SystemBox/MergedTen.m SystemBox/MergedTen2.m SystemBox/MergedMore.m SystemBox/MergedMore2.m SystemBox/MergedMore3.m SystemBox/MergedBatch1.m SystemBox/MergedBatch2.m SystemBox/MergedBatch3.m SystemBox/MergedBatch4.m SystemBox/MergedBatch5A.m SystemBox/MergedBatch5B.m SystemBox/MergedBatch5C.m SystemBox/MergedBatch5D.m SystemBox/MergedBatch5E.m SystemBox/MergedBatch5F.m SystemBox/MergedBatch5G.m SystemBox/MergedBatch5H.m SystemBox/MergedBatch5I.m SystemBox/RecordReplay.m SystemBox/MergedBatteryFaceDown.m \
  -framework UIKit -framework Foundation \
  -weak_framework QuartzCore -weak_framework CoreGraphics \
  -weak_framework CoreImage -weak_framework CoreMotion -weak_framework Photos \
  -weak_framework PhotosUI -weak_framework AudioToolbox \
  -weak_framework AVFoundation -weak_framework AVKit -weak_framework CoreMedia
cp SystemBox/SystemBox.plist \
   build/root/Library/MobileSubstrate/DynamicLibraries/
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
codesign -f -s - build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs
cp SystemBoxPrefs/Resources/* build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/
# 临时绕过面容 CC 模块 bundle(CCSupport 加载)
mkdir -p build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle
# shellcheck disable=SC2086
clang $CFLAGS -bundle SystemBoxPassByCC/PassByCC.m $LDFLAGS \
  -framework UIKit -framework Foundation \
  -F"$SDK/System/Library/PrivateFrameworks" -framework ControlCenterUIKit \
  -o build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC
codesign -f -s - build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC
test -s build/root/Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/Info.plist || { echo "missing PassByCC Info.plist"; exit 1; }
mkdir -p build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle
clang $CFLAGS -bundle SystemBoxCCRespring/CCRespring.m $LDFLAGS -framework UIKit -framework Foundation -F"$SDK/System/Library/PrivateFrameworks" -framework ControlCenterUIKit -o build/root/Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring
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
    'build/root/Library/MobileSubstrate/DynamicLibraries/SystemBox.dylib': 6,
    'build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs': 8,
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
    if path in expect:
        assert filetype == expect[path], f'{path} filetype {filetype} != {expect[path]}'
    else:
        assert filetype in (6, 8), f'{path} bad filetype {filetype}'
PYEOF

for bin in build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib \
           build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs; do
  undef=$(nm -u "$bin" 2>/dev/null | grep -E '(__Z[0-9]+(SB|LG)|_OBJC_CLASS_\$_(LG|SBX|SB[A-Z]))' || true)
  if [ -n "$undef" ]; then echo "undefined internal symbols in $bin:"; echo "$undef"; exit 1; fi
done

# 主 dylib 私有类引用断言:出现即沙盒 App/Preferences dlopen 静默失败
priv=$(nm -u build/root/Library/MobileSubstrate/DynamicLibraries/SystemBox.dylib 2>/dev/null | grep -E '_OBJC_CLASS_\$_(_?(CS|NC|SB|WG|CC|ST|MT|PX|PU|PH|PG|RP|BC|MRU|PL)|AVSystem|CB|DND|MC)' || true)
if [ -n "$priv" ]; then echo "private classrefs in SystemBox.dylib (dlopen fails in apps):"; echo "$priv"; exit 1; fi
# 包内 2 个 dylib(主 + 光束瘦)+ 2 个注入 plist
test "$(ls build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib | wc -l)" -eq 2
test "$(ls build/root/Library/MobileSubstrate/DynamicLibraries/*.plist | wc -l)" -eq 2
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
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/SystemBoxBeam.plist',
                 './Library/PreferenceBundles/SystemBoxPrefs.bundle/Flashlight27.bundle/Flashlight-Dynamic.ca/main.caml',
                 './Library/PreferenceBundles/SystemBoxPrefs.bundle/Flashlight27.bundle/Flashlight-Dynamic.ca/index.xml',
                 './Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/Info.plist',
                 './Library/ControlCenter/Bundles/SystemBoxPassByCC.bundle/SystemBoxPassByCC',
                 './Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/Info.plist',
                 './Library/ControlCenter/Bundles/SystemBoxCCRespring.bundle/SystemBoxCCRespring'):
    assert required in names, f'missing {required} in deb'
for page in ('FeaturesCC', 'FeaturesLock', 'FeaturesDesktop',
             'FeaturesCamera', 'FeaturesKeyboard', 'FeaturesApps',
             'FeaturesSystem', 'FeaturesRecord', 'HideSerial'):
    required = f'./Library/PreferenceBundles/SystemBoxPrefs.bundle/{page}.plist'
    assert required in names, f'missing {required} in deb'
for banned in ('KBDefault', 'OledKeyboard', 'InternalStorageSettings_CN', 'SystemBoxRecord'):
    assert not any(banned in n for n in names), f'{banned} still in deb'
for old in ('Folder', 'Photos', 'Desktop', 'General', 'Disable', 'Hide'):
    assert f'./Library/PreferenceBundles/SystemBoxPrefs.bundle/{old}.plist' not in names, f'old {old}.plist still in deb'
ca_files = [n for n in names if 'Flashlight-Dynamic.ca/' in n and n.rsplit('.',1)[-1] in ('png','caml','xml')]
assert len(ca_files) == 18, f'Flashlight-Dynamic.ca files {len(ca_files)} != 18'
assert not any(n.endswith('.b64') for n in names), 'b64 archive leaked into deb'
print('deb verify ok', deb, len(data))
PYEOF
ls -lh *.deb
