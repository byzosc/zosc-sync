#!/bin/bash
# tools/shots.sh <output folder> [set]: a picture of every screen, without a computer and without opening a window.
# Sets: all (default), key (the ones that matter most, light and dark), look (every screen once, light), big (large text), store (what goes to the App Store)
# LANGS="en zh-Hans" and DEVICES="iPhone 18 Pro;iPad Pro 13-inch (M5)" narrow it down, THEMES="light dark" goes with look, SCENES="on widgets" with key.
# SIM=2 takes a second simulator of the same kind, so that several of these can run side by side.
cd "$(dirname "$0")/.."; O=${1:?output folder}; mkdir -p "$O"; O=$(cd "$O" && pwd); SET=${2:-all}; B="${OSCSYNC_BUILD:-$PWD/build}"; ID=com.zosc.oscsync
APP="$B/dd/Build/Products/Debug-iphonesimulator/OscSync.app"
R=$(xcrun simctl list runtimes | sed -n 's/^iOS .* - \(com.apple.*\)$/\1/p' | tail -1); IFS=';' read -ra DEV <<< "${DEVICES:-iPhone 18 Pro;iPad Pro 13-inch (M5)}"
sim() { local n="oscsync-$(echo "$1" | tr -cd 'A-Za-z0-9')$SIM" d; d=$(xcrun simctl list devices available | sed -n "s/^ *$n (\([0-9A-F-]*\)) .*/\1/p" | head -1); [ -n "$d" ] || d=$(xcrun simctl create "$n" "$1" "$R"); echo "$d"; }
[ -n "$SKIP_BUILD" ] && [ -d "$APP" ] || xcodebuild -project OscSync.xcodeproj -scheme OscSync -destination "id=$(sim "${DEV[0]}")" -derivedDataPath "$B/dd" build > "$B/shots-build.log" 2>&1 || { grep error: "$B/shots-build.log" | sort -u; exit 1; }
TROUBLE="searching notfound gone denied offline notrunning unreachable lost connecting turnedaway waiting queue locked fullscreen notallowed refused many closed otherthere replaced turnedoff hosttooold apptooold pick"
REMOTE="on unlinked off aligning slow seeking noanswer hiccup listening missing gaveup ended nopods homepodrefused nospeaker nocapture late toast old nothing long muted stale sending sendwaiting sendquiet sendstopped sendfailed"
BIG="notfound waiting on long sending on:pod on:settings"
SHEETS="on:computer on:pod on:settings searching:address"
shoot() { # device id, folder, language, appearance, text size, scene[:sheet]
  local d=$1 f=$2 l=$3 s=${6%%:*} sheet=; [ "$s" = "$6" ] || sheet=${6#*:}
  SIMCTL_CHILD_OSCSYNC_SHOW=$s SIMCTL_CHILD_OSCSYNC_SHEET=$sheet SIMCTL_CHILD_OSCSYNC_FRESH=1 xcrun simctl launch --terminate-running-process "$d" $ID -AppleLanguages "($l)" -AppleLocale "$([ "$l" = en ] && echo en_US || echo zh_CN)" > /dev/null
  sleep "${WAIT:-2.8}" # the speakers take a second to fall in step
  xcrun simctl io "$d" screenshot --type=png "$f/$s${sheet:+-$sheet}-$4${5:+-$5}-$l.png" > /dev/null 2>&1
}
one() { # everything for one device
  local n=$1 d f; d=$(sim "$n"); f="$O/$(echo "$n" | tr -cd 'A-Za-z0-9')"; mkdir -p "$f"; xcrun simctl boot "$d" 2>/dev/null; xcrun simctl bootstatus "$d" > /dev/null; xcrun simctl install "$d" "$APP"
  xcrun simctl status_bar "$d" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 2>/dev/null
  look() { xcrun simctl ui "$d" appearance "$1"; xcrun simctl ui "$d" content_size "${2:-large}"; }
  for l in ${LANGS:-en zh-Hans}; do
    case $SET in
      store) for a in light dark; do look $a; for s in both podonly multi:receivers on sending waiting on:pod; do shoot "$d" "$f" "$l" $a "" $s; done; done ;;
      look) for a in ${THEMES:-light}; do look $a; for s in $TROUBLE $REMOTE $SHEETS; do shoot "$d" "$f" "$l" $a "" $s; done; done ;;
      key) for a in light dark; do look $a; for s in ${SCENES:-on off searching unreachable waiting missing sending on:pod}; do shoot "$d" "$f" "$l" $a "" $s; done; done ;;
      big) look light accessibility-extra-large; for s in $BIG; do shoot "$d" "$f" "$l" light big $s; done ;;
      *) for a in light dark; do look $a; for s in $TROUBLE $REMOTE $SHEETS; do shoot "$d" "$f" "$l" $a "" $s; done; done
         look light accessibility-extra-large; for s in $BIG; do shoot "$d" "$f" "$l" light big $s; done ;;
    esac
  done
  look light; xcrun simctl shutdown "$d"
}
for n in "${DEV[@]}"; do one "$n" & done; wait
find "$O" -name '*.png' | wc -l | xargs echo pictures:
