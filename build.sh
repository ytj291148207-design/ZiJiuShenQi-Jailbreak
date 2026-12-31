#!/usr/bin/env bash
# Build 自救神器 rootless + roothide debs (tweak + prefs bundle).
set -euo pipefail
umask 022
PROJ="$(cd "$(dirname "$0")" && pwd)"
ENV="$HOME/workspace/.zijiu-env"
export THEOS="$ENV/theos"
export LLVM24_ROOT="$ENV/llvmroot/usr"
export LD_LIBRARY_PATH="$LLVM24_ROOT/lib/x86_64-linux-gnu:$LLVM24_ROOT/lib/llvm-24/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LDID="$THEOS/bin/ldid"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/zijiu-shenqi.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
cp -a "$PROJ/ZiJiuShenQi.m" "$PROJ/ZiJiuShenQiPrefs.m" "$PROJ/ZJConfig.h" \
      "$PROJ/ZiJiuShenQi.plist" "$PROJ/Makefile" "$PROJ/control" \
      "$PROJ/tools" "$PROJ/PrefsResources" "$PROJ/layout" "$WORK/"
cd "$WORK"
# TARGET_CC/CXX/LD REQUIRED: Theos bundled old clang arm64e crashes
# SpringBoard on iOS 16 (no authenticated ObjC relocations).
PATH="$WORK/tools:$THEOS/toolchain/linux/iphone/bin:$PATH" \
    make stage FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless \
    TARGET_CC="$WORK/tools/clang-wrap.sh" \
    TARGET_CXX="$WORK/tools/clangxx-wrap.sh" \
    TARGET_LD="$WORK/tools/ld64-lld-wrapper.sh"

python3 - "$WORK/.theos/_" <<'PY'
import glob, struct, sys
paths = sorted(glob.glob(sys.argv[1] + '/**/ZiJiuShenQi.dylib', recursive=True) +
               glob.glob(sys.argv[1] + '/**/ZiJiuShenQiPrefs', recursive=True))
assert len(paths) == 2, f'staged binaries not found: {paths}'
for p in paths:
    d = open(p, 'rb').read()
    assert d[:4] == b'\xca\xfe\xba\xbe', f'{p} not fat'
    n, = struct.unpack_from('>I', d, 4)
    subs = [struct.unpack_from('>II', d, 8 + i * 20)[1] for i in range(n)]
    assert 0x80000002 in subs, f'{p} arm64e PAC subtype missing: {[hex(s) for s in subs]}'
    print(p.split('/')[-1], 'subtypes OK:', [hex(s) for s in subs])
PY

STAGE="$WORK/stage"
cp -a "$WORK/.theos/_" "$STAGE"
if [ -d "$STAGE/Library" ] && [ ! -d "$STAGE/var/jb/Library" ]; then
    mkdir -p "$STAGE/var/jb"
    mv "$STAGE/Library" "$STAGE/var/jb/Library"
fi
mkdir -p "$STAGE/DEBIAN" "$PROJ/dist"
cp "$PROJ/control" "$STAGE/DEBIAN/control"
find "$STAGE" -type d -exec chmod 0755 {} +; find "$STAGE" -type d -exec chmod g-s {} +
chmod 755 "$STAGE/var/jb/Library/MobileSubstrate/DynamicLibraries/ZiJiuShenQi.dylib" \
          "$STAGE/var/jb/Library/PreferenceBundles/ZiJiuShenQiPrefs.bundle/ZiJiuShenQiPrefs"
find "$STAGE" -type f ! -name ZiJiuShenQi.dylib ! -name ZiJiuShenQiPrefs -exec chmod 644 {} +

VERSION="$(awk '/^Version:/{print $2}' "$PROJ/control")"
ROOTLESS="$PROJ/dist/自救神器-$VERSION-rootless.deb"
ROOTIDE="$PROJ/dist/自救神器-$VERSION-roothide.deb"
dpkg-deb -Zgzip --root-owner-group -b "$STAGE" "$ROOTLESS"
PATH="$THEOS/toolchain/linux/iphone/bin:$PATH" bash "$PROJ/roothide-repack.sh" "$ROOTLESS" "$ROOTIDE"
ls -l "$ROOTLESS" "$ROOTIDE"
sha256sum "$ROOTLESS" "$ROOTIDE"
