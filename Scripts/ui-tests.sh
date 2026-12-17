#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    ui-check) suite=JourneyTests ;;
    accessibility-check) suite=AccessibilityTests ;;
    visual-check|visual-record) suite=VisualTests ;;
    *) echo "Usage: $0 {ui-check|accessibility-check|visual-check|visual-record}" >&2; exit 2 ;;
esac

mkdir -p .build/ui/results
run=$(mktemp -d ".build/ui/results/$1.XXXXXX")
echo "Results: $run"
# UI automation needs exclusive access to the logged-in desktop and the
# dedicated app container. Do not run test classes in parallel.
xcodebuild -project Focal.xcodeproj -scheme FocalUITests -configuration UITesting \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/ui/DerivedData \
    -resultBundlePath "$run/Focal.xcresult" -parallel-testing-enabled NO \
    -only-testing:"FocalUITests/$suite" test 2>&1 | tee "$run/build.log" | \
    grep -E 'Test Case|Test Suite|error:|warning:|Accessibility:|\*\* TEST'
grep -q "Test Case .*\.$suite .* passed" "$run/build.log" || {
    echo "No $suite tests passed. Check the desktop session and $run/build.log." >&2
    exit 1
}
if [[ "$suite" == VisualTests ]]; then
    xcrun xcresulttool export attachments --path "$run/Focal.xcresult" --output-path "$run/captures" >/dev/null
    xcrun swift Scripts/CompareVisuals.swift "$1" "$run"
fi
