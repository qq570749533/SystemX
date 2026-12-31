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
  codesign -f -s - "build/root/Library/MobileSubstrate/DynamicLibraries/$name.dylib"
}

clang -arch arm64e -isysroot "$SDK" -miphoneos-version-min=16.0 -O2 -Ivendor -c vendor/fishhook/fishhook.c -o build/gen/fishhook.o
build_tweak SystemBox SystemBox/Tweak.x build/gen/fishhook.o -x objective-c++ SystemBox/RingVolume.m SystemBox/RingVolumeRingerSliderView.m SystemBox/OledKeyboard.m SystemBox/SafariDownloadClear.m SystemBox/AutoLockSchedule.m \
  -framework UIKit -framework QuartzCore -framework CoreGraphics \
  -framework CoreImage -framework CoreMotion -framework Photos \
  -framework PhotosUI -framework AudioToolbox
cp SystemBox/SystemBox.plist \
   build/root/Library/MobileSubstrate/DynamicLibraries/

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

! grep -q '^$' control
python3 - <<'PY'
import glob, struct
for path in sorted(glob.glob('build/root/**/*.dylib', recursive=True)) + \
        ['build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs']:
    d = open(path, 'rb').read()
    magic, cputype, subtype, filetype = struct.unpack_from('<IiiI', d, 0)
    print(path, len(d), hex(magic), hex(cputype & 0xffffffff), hex(subtype & 0xffffffff), filetype)
    assert magic == 0xfeedfacf and (cputype & 0xffffffff) == 0x100000c
    assert (subtype & 0xffffffff) == 0x80000002, 'not single arm64e'
    assert filetype in (6, 8) and b'__DWARF' not in d
PY

# 内部未定义符号自检：骨架函数只有声明时在此拦下，不再出加载即崩的包
for bin in build/root/Library/MobileSubstrate/DynamicLibraries/*.dylib \
           build/root/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs; do
  undef=$(nm -u "$bin" 2>/dev/null | grep -E '(__Z[0-9]+(SB|LG)|_OBJC_CLASS_\$_(LG|SBX|SB[A-Z]))' || true)
  if [ -n "$undef" ]; then echo "undefined internal symbols in $bin:"; echo "$undef"; exit 1; fi
done

VER=$(awk '/^Version:/{print $2; exit}' control)
bash scripts/pack-deb.sh build/root control "com.wkk.systembox_${VER}_iphoneos-arm64e.deb"
ls -lh *.deb
