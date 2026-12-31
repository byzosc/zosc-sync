#!/bin/bash
# Every test of the Mac app. Silent, opens no window, talks to this Mac only.
#   test/run.sh          all of it, about two minutes
#   test/run.sh unit     unit tests
#   test/run.sh panel    hidden AppKit panel in a logged-in Mac session
#   test/run.sh pod      our AirPlay sender against ../windows/test/fake_homepod.py
#   test/run.sh flow     a whole host between a pretend phone, a pretend HomePod and a pretend speaker; add scenario names to run only those
# SCRATCH=<folder>: where build products go, .build unless given
set -u; cd "$(dirname "$0")/.."; S=${SCRATCH:-.build}; what=${1:-all}; bad=0
py() { [ -x "$S/venv/bin/python" ] || { python3 -m venv "$S/venv" && "$S/venv/bin/pip" -q --disable-pip-version-check install cryptography numpy; } || exit 1; }
probe() { swift build -c release --product oscsync-probe --scratch-path "$S" >"$S/build.log" 2>&1 || { grep -E "error" "$S/build.log"; exit 1; }; P=$S/release/oscsync-probe; }
mkdir -p "$S"
if [ "$what" = panel ]; then
    set -e
    swift build -c release --jobs 2 --scratch-path "$S" --product OscSync
    lib=$(swift build -c release --scratch-path "$S" --show-bin-path)
    flags=(-parse-as-library -target "$(uname -m)-apple-macosx14.4" Sources/OscSync/PanelLauncher.swift)
    swiftc "${flags[@]}" test/MenuClick.swift -o "$S/MenuClick"
    "$S/MenuClick"
    swiftc "${flags[@]}" -I "$lib" "$lib"/OscSync{Shared,Host,Panel}.o \
        Sources/OscSync/PanelContent.swift test/PanelNavigation.swift -o "$S/PanelNavigation"
    "$S/PanelNavigation"
    exit 0
fi
if [ $what = all ] || [ $what = unit ]; then swift test --parallel --num-workers 4 --scratch-path "$S" >"$S/unit.log" 2>&1 && grep -oE "Executed [0-9]+ tests.*|\[[0-9]+/[0-9]+\]" "$S/unit.log" | tail -1 && echo "OK unit" || { bad=1; grep -E "error|crash|unexpected signal" "$S/unit.log" | sort -u; echo "FAIL unit, see $S/unit.log"; }; fi
if [ $what = all ] || [ $what = pod ] || [ $what = flow ]; then py; probe; fi
if [ $what = all ] || [ $what = pod ]; then "$S/venv/bin/python" ../windows/test/fake_homepod.py "$P" && echo "OK pod" || { bad=1; echo "FAIL pod"; }; fi
if [ $what = all ] || [ $what = flow ]; then [ $# -gt 1 ] && shift || set --; "$S/venv/bin/python" test/host_flow.py "$P" "$@" && echo "OK flow" || { bad=1; echo "FAIL flow"; }; fi
exit $bad
