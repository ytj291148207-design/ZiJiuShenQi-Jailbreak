#!/usr/bin/env bash
# Repack a rootless (iphoneos-arm64, /var/jb) deb as roothide
# (iphoneos-arm64e, jbroot-relative).
set -euo pipefail
src="${1:?usage: roothide-repack.sh rootless.deb roothide.deb}"
dst="${2:?usage: roothide-repack.sh rootless.deb roothide.deb}"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

dpkg-deb -R "$src" "$root"
if [[ -d "$root/var/jb" ]]; then
    cp -a "$root/var/jb/." "$root/"
    rm -rf "$root/var"
fi

LDID="${LDID:-ldid}"
for dylib in "$root/Library/MobileSubstrate/DynamicLibraries/"*.dylib \
             "$root/Library/PreferenceBundles/"*.bundle/ZiJiuShenQiPrefs; do
    [[ -f "$dylib" ]] || continue
    base="$(basename "$dylib")"
    case "$dylib" in
        *.dylib) install_name_tool -id "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/$base" "$dylib" ;;
    esac
    if command -v "$LDID" >/dev/null 2>&1; then "$LDID" -S "$dylib" || true; fi
done

sed -i.bak -e 's/^Architecture:.*/Architecture: iphoneos-arm64e/' -e 's|file:///var/jb/|file:///|' "$root/DEBIAN/control"
rm -f "$root/DEBIAN/control.bak"
find "$root" -type d -exec chmod 0755 {} +; find "$root" -type d -exec chmod g-s {} +
mkdir -p "$(dirname "$dst")"
dpkg-deb -Zgzip --root-owner-group -b "$root" "$dst"
