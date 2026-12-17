#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 1 || ! $1 =~ ^(address|thread|analyze)$ ]]; then
    echo "Usage: $0 {address|thread|analyze}" >&2
    exit 2
fi

mode=$1
build=".build/diagnostics/$mode"
mkdir -p "$build"

if [[ $mode == analyze ]]; then
    run=$(mktemp -d "$build/run.XXXXXX")
    echo "Analyzer results in $run"
    xcodebuild -quiet -project Focal.xcodeproj -scheme Focal -configuration Debug \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build/DerivedData" \
        -resultBundlePath "$run/Focal.xcresult" CODE_SIGNING_ALLOWED=NO \
        SWIFT_TREAT_WARNINGS_AS_ERRORS=YES GCC_TREAT_WARNINGS_AS_ERRORS=YES \
        analyze 2>&1 | tee "$run/build.log"

    # An analyze action can succeed even when Xcode records findings.
    xcrun xcresulttool get build-results --path "$run/Focal.xcresult" > "$run/results.json"
    python3 - "$run/results.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as stream:
    result = json.load(stream)
findings = result["analyzerWarnings"] + result["warnings"] + result["errors"]
for issue in findings:
    print(issue.get("sourceURL", issue["issueType"]), issue["message"], file=sys.stderr)
if findings:
    sys.exit(1)
print("Focal analysis passed.")
PY
    exit 0
fi

# Reuse the explicit Makefile source lists. Keep both instrumented binaries
# and Swift module caches separate from regular checks and benchmarking.
checks="$build/checks"
compiler="xcrun swiftc -g -Onone -sanitize=$mode -swift-version 5 -target $(uname -m)-apple-macosx14.0"
compiler+=" -module-cache-path $checks/modules"
make -B -j1 BUILD="$build" SWIFTC="$compiler" \
    "$checks/images" "$checks/playback" "$checks/library" 2>&1 | tee "$build/build.log"

export ASAN_OPTIONS=halt_on_error=1:exitcode=1
export TSAN_OPTIONS=halt_on_error=1:exitcode=1
# None of these fixture suites opens a window or needs UI automation.
{
    "$checks/images"
    "$checks/playback"
    "$checks/library" --events
} 2>&1 | tee "$build/checks.log"
