#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/Focal.app
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ $version =~ ^[0-9]+(\.[0-9]+)*$ ]]
# GitHub's latest release download link requires the same asset name on every release.
name="Focal-macOS.dmg"
work=$(mktemp -d "$PWD/.build/installer.XXXXXX")
volume="$work/volume"
mounted=false
modern=false
if diskutil image create blank --help >/dev/null 2>&1; then modern=true; fi
detach() {
    if $modern; then
        diskutil eject "$volume" || return 1
    else
        hdiutil detach "$volume" || return 1
    fi
    mounted=false
}
cleanup() {
    if $mounted; then detach || return 1; fi
    # Never descend into a mounted image on error.
    if ! mount | grep -F " on $volume (" >/dev/null; then rm -rf "$work"; fi
}
trap cleanup EXIT
mount_image() {
    mkdir -p "$volume"
    if $modern; then
        diskutil image attach --mountPoint "$volume" "$@"
    else
        hdiutil attach -mountpoint "$volume" "$@"
    fi
    mounted=true
}
verify() {
    codesign --verify --deep --strict --all-architectures "$1"
    [[ $(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist") == app.focal.viewer ]]
    [[ $(plutil -extract LSMinimumSystemVersion raw "$1/Contents/Info.plist") == 14.0 ]]
    [[ ! -d "$1/Contents/PlugIns" ]]
    local archs
    archs=" $(lipo -archs "$1/Contents/MacOS/Focal") "
    [[ $archs == *" arm64 "* && $archs == *" x86_64 "* ]]
    local arch
    for arch in arm64 x86_64; do
        codesign --display --architecture "$arch" --xml --entitlements - "$1" > "$work/entitlements.plist"
        python3 - "$work/entitlements.plist" <<'VERIFY'
import plistlib, sys
with open(sys.argv[1], "rb") as signed, open("Config/Focal.entitlements", "rb") as source:
    actual = plistlib.load(signed)
    if actual.get("com.apple.security.app-sandbox") is not True or actual != plistlib.load(source):
        sys.exit("Unexpected app entitlements")
VERIFY
    done
    plutil -extract CFBundleDocumentTypes xml1 -o - "$1/Contents/Info.plist" > "$work/types.plist"
    plutil -extract CFBundleDocumentTypes xml1 -o - Config/Info.plist > "$work/original.plist"
    cmp "$work/original.plist" "$work/types.plist"
    for type in public.jpeg public.heic public.png org.webmproject.webp public.mpeg-4 com.apple.quicktime-movie; do
        grep -q "<string>$type</string>" "$work/types.plist"
    done
}
verify "$app"
# Hosted runners cannot approve Apple Events to style a Finder window.
style=${FOCAL_DMG_STYLE:-finder}
[[ $style == finder || $style == plain ]]
if [[ $style == finder ]]; then xcrun swift Scripts/InstallerArtwork.swift "$work/install.png"; fi
if $modern; then
    diskutil image create blank --size 128m --volumeName Focal "$work/source.dmg"
else
    hdiutil create -size 128m -fs APFS -volname Focal "$work/source.dmg"
fi
mount_image "$work/source.dmg"
ditto "$app" "$volume/Focal.app"
ln -s /Applications "$volume/Applications"
if [[ $style == finder ]]; then
    mkdir "$volume/.background"
    cp "$work/install.png" "$volume/.background/install.png"
    osascript Scripts/InstallerLayout.applescript "$volume"
    for i in {1..15}; do
        [[ -s "$volume/.DS_Store" ]] && break
        sleep 1
    done
    [[ -s "$volume/.DS_Store" ]] || { echo "Finder did not save the installer layout." >&2; exit 1; }
fi
sync
detach
if $modern; then
    diskutil image create from --format UDZO "$work/source.dmg" "$work/$name"
    mount_image "$work/$name" --readOnly --nobrowse
else
    hdiutil convert "$work/source.dmg" -format UDZO -o "$work/$name"
    mount_image "$work/$name" -readonly -nobrowse
fi
verify "$volume/Focal.app"
[[ $(readlink "$volume/Applications") == /Applications ]]
if [[ $style == finder ]]; then
    [[ -s "$volume/.DS_Store" && -s "$volume/.background/install.png" ]]
fi
cmp "$app/Contents/MacOS/Focal" "$volume/Focal.app/Contents/MacOS/Focal"
cmp "$app/Contents/Info.plist" "$volume/Focal.app/Contents/Info.plist"
detach
(cd "$work" && shasum -a 256 "$name" > "$name.sha256")
mv "$work/$name" "$work/$name.sha256" dist/
(cd dist && shasum -a 256 -c "$name.sha256")
