#!/bin/bash
# tools/test.sh unit|ui [names of test classes or tests]. Uses its own simulator, without opening a window. TESTLANG=zh-Hans runs them in Chinese.
# SIM=2 takes a second simulator of the same kind, and BUILT=1 uses what was built last, so that several of these can run side by side.
set -o pipefail; cd "$(dirname "$0")/.."; B="${OSCSYNC_BUILD:-$PWD/build}"; mkdir -p "$B"
R=$(xcrun simctl list runtimes | sed -n 's/^iOS .* - \(com.apple.*\)$/\1/p' | tail -1); T=${DEVICE:-iPhone 18 Pro}; N="oscsync-$(echo "$T" | tr -cd 'A-Za-z0-9')$SIM"
D=$(xcrun simctl list devices available | sed -n "s/^ *$N (\([0-9A-F-]*\)) .*/\1/p" | head -1); [ -n "$D" ] || D=$(xcrun simctl create "$N" "$T" "$R") || exit 1
K=$1; shift; case "$K" in unit) S=OscSyncTests ;; ui) S=OscSyncUITests ;; *) echo "tools/test.sh unit|ui [test...]"; exit 2 ;; esac
only=(); for t in "$@"; do only+=("-only-testing:$S/$t"); done; [ $# -gt 0 ] || only=("-only-testing:$S"); L="$B/$K$SIM"
rm -rf "$L.xcresult"; xcodebuild -project OscSync.xcodeproj -scheme OscSync -destination "id=$D" -derivedDataPath "$B/dd" -testLanguage "${TESTLANG:-en}" -testRegion US -collect-test-diagnostics never "${only[@]}" -resultBundlePath "$L.xcresult" "$([ -n "$BUILT" ] && echo test-without-building || echo test)" > "$L.log" 2>&1; r=$?
grep -E "error:|Test Case.*(passed|failed)|Executed [0-9]+ test|TEST (SUCCEEDED|FAILED)" "$L.log" | grep -v "Executed 0" | sed "s/^Test Case '-\[[A-Za-z]*\.//; s/\]'//" | awk '!x[$0]++'; [ $r = 0 ] || echo "log: $L.log"
xcrun simctl shutdown "$D" 2>/dev/null; exit $r
