#!/bin/bash
set -euo pipefail
binary=$1
work=$(mktemp -d "$PWD/.build/sandbox.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/FocalMediaSmoke.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/FocalMediaSmoke"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>dev.focaltesting.MediaSmoke.local</string>
    <key>CFBundleExecutable</key><string>FocalMediaSmoke</string>
    <key>CFBundleName</key><string>FocalMediaSmoke</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSBackgroundOnly</key><true/>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign -s - --options runtime --entitlements Config/Focal.entitlements --force "$app"
codesign --verify --deep --strict "$app"
open -n -W --stdout "$work/stdout" --stderr "$work/stderr" "$app"
cat "$work/stdout"
if ! grep -qx DONE "$work/stdout"; then
    cat "$work/stderr" >&2
    exit 1
fi
