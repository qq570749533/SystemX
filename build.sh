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
build_tweak SystemBox SystemBox/Tweak.x build/gen/fishhook.o -x objective-c++ SystemBox/RingVolume.m SystemBox/RingVolumeRingerSliderView.m SystemBox/SafariDownloadClear.m SystemBox/AutoLockSchedule.m \
  -framework UIKit -framework QuartzCore -framework CoreGraphics \
  -weak_framework CoreImage -weak_framework CoreMotion -weak_framework Photos \
  -weak_framework PhotosUI -weak_framework AudioToolbox
cp SystemBox/SystemBox.plist \
   build/root/Library/MobileSubstrate/DynamicLibraries/

# KBDefault/OledKeyboard 独立 dylib:与原版同注入范围(plist 只滤 UIKit)、
# 只链 UIKit。并入主 dylib 时沙盒 App 里主 dylib 依赖/ctor/多 bundle
# 过滤任一环节出问题两功能整段失效,拆开后与原版单独装完全一致。
for pair in "KBDefault SystemBox/KBDefault.m" "OledKeyboard SystemBox/OledKeyboard.m"; do
  set -- $pair
  # shellcheck disable=SC2086
  clang $CFLAGS -dynamiclib "$2" $LDFLAGS -framework UIKit \
    -o "build/root/Library/MobileSubstrate/DynamicLibraries/$1.dylib"
  codesign -f -s - --digest-algorithm sha256 -i "$1.dylib" "build/root/Library/MobileSubstrate/DynamicLibraries/$1.dylib"
  cp "SystemBox/$1.plist" build/root/Library/MobileSubstrate/DynamicLibraries/
done

# InternalStorageSettings_CN 独立 dylib:同原版只滤 Preferences,只链
# UIKit/Foundation+fishhook,不带 compat 私有类声明。主 dylib 含
# SpringBoard 私有类引用,Preferences 里 dlopen 静默失败致内部存储失效。
# shellcheck disable=SC2086
clang -arch arm64e -isysroot "$SDK" -miphoneos-version-min=16.0 -O2 -fobjc-arc \
  -Ivendor -Wno-deprecated-declarations -dynamiclib \
  SystemBox/InternalStorageSettings_CN.m build/gen/fishhook.o $LDFLAGS \
  -framework UIKit -framework Foundation \
  -o build/root/Library/MobileSubstrate/DynamicLibraries/InternalStorageSettings_CN.dylib
codesign -f -s - --digest-algorithm sha256 -i InternalStorageSettings_CN.dylib \
  build/root/Library/MobileSubstrate/DynamicLibraries/InternalStorageSettings_CN.dylib
cp SystemBox/InternalStorageSettings_CN.plist \
   build/root/Library/MobileSubstrate/DynamicLibraries/
grep -q '"com.apple.Preferences"' SystemBox/InternalStorageSettings_CN.plist
if grep -Eq 'com\.apple\.(UIKit|springboard)' SystemBox/InternalStorageSettings_CN.plist; then
  echo "InternalStorageSettings_CN.plist must filter Preferences only"; exit 1
fi

# shellcheck disable=SC2086
clang $CFLAGS -bundle SystemBoxPrefs/SystemBoxPrefs.m $LDFLAGS \
  -framework UIKit -framework CoreGraphics \
  -o build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs
codesign -f -s - build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs
cp SystemBoxPrefs/Resources/* build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/
for f in Root General Desktop Folder Photos Disable Hide Info Features; do
  test -s "build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/$f.plist" || { echo "missing $f.plist"; exit 1; }
done
test -s build/root/Library/PreferenceLoader/Preferences/SystemBoxPrefs.plist

find build/root -type d -exec chmod 755 {} +
find build/root -type f -exec chmod 644 {} +
chmod 755 build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib \
  build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs

# control 断言:无空行、四字段与版本确切
if grep -q '^$' control; then echo "control has blank line"; exit 1; fi
grep -qx 'Package: com.wkk.systembox' control
grep -qx 'Name: 系统军刀' control
grep -qx 'Author: wkk' control
grep -qx 'Maintainer: wkk' control
VER=$(awk '/^Version:/{print $2; exit}' control)
test -n "$VER" || { echo "empty Version in control"; exit 1; }
if find build/root \( -name '*.dSYM' -o -name '*.dwarf' \) | grep -q .; then
  echo "dSYM found in package root"; exit 1
fi
python3 - <<'PYEOF'
import glob, struct
expect = {
    'build/root/Library/MobileSubstrate/DynamicLibraries/SystemBox.dylib': 6,
    'build/root/Library/MobileSubstrate/DynamicLibraries/KBDefault.dylib': 6,
    'build/root/Library/MobileSubstrate/DynamicLibraries/OledKeyboard.dylib': 6,
    'build/root/Library/MobileSubstrate/DynamicLibraries/InternalStorageSettings_CN.dylib': 6,
    'build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs': 8,
}
paths = sorted(glob.glob('build/root/**/*.dylib', recursive=True)) + \
        ['build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs']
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

for bin in build/root/Library/MobileSubstrate/DynamicLibraries/KBDefault.dylib \
           build/root/Library/MobileSubstrate/DynamicLibraries/OledKeyboard.dylib \
           build/root/Library/MobileSubstrate/DynamicLibraries/InternalStorageSettings_CN.dylib; do
  priv=$(nm -u "$bin" 2>/dev/null | grep -E '_OBJC_CLASS_\$_(CS|NC|SB|WG|CC|ST|MT|PX|PU|PH)' || true)
  if [ -n "$priv" ]; then echo "private classrefs in $bin (dlopen fails in apps):"; echo "$priv"; exit 1; fi
done

DEB="com.wkk.systembox_${VER}_iphoneos-arm64e.deb"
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
assert '\n\n' not in ctrl, 'blank line in packaged control'
fields = dict(line.split(': ', 1) for line in ctrl.strip().splitlines() if ': ' in line)
assert fields.get('Package') == 'com.wkk.systembox', fields
assert fields.get('Name') == '系统军刀', fields
assert fields.get('Author') == 'wkk', fields
assert fields.get('Maintainer') == 'wkk', fields
assert fields.get('Version') == ver and ver, fields
with tarfile.open(fileobj=io.BytesIO(members['data.tar.xz']), mode='r:xz') as tf:
    names = set(tf.getnames())
for required in ('./Library/MobileSubstrate/DynamicLibraries/InternalStorageSettings_CN.dylib',
                 './Library/MobileSubstrate/DynamicLibraries/InternalStorageSettings_CN.plist'):
    assert required in names, f'missing {required} in deb'
print('deb verify ok', deb, len(data))
PYEOF
ls -lh *.deb
