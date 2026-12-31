#!/bin/bash
# Pictures of every state of the panel without opening a window: test/shots.sh <folder> [zh-Hans|en]
# Both languages unless given, each in a folder of its own; light and dark are drawn at the same time
set -e; cd "$(dirname "$0")/.."; S=${SCRATCH:-.build}; OUT=$(mkdir -p "$1" && cd "$1" && pwd)
swift build -c release --product oscsync-probe --scratch-path "$S" >"$S/build.log" 2>&1 || { grep error "$S/build.log"; exit 1; }
# In a bundle of its own, because that is where the system looks for translations
A="$S/Shots.app/Contents"; rm -rf "$S/Shots.app"; mkdir -p "$A/MacOS" "$A/Resources"; cp "$S/release/oscsync-probe" "$A/MacOS/"; cp -R Resources/*.lproj "$A/Resources/"
echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.zosc.oscsync.shots</string><key>CFBundleExecutable</key><string>oscsync-probe</string><key>CFBundleDevelopmentRegion</key><string>en</string><key>LSUIElement</key><true/></dict></plist>' >"$A/Info.plist"
P=(); for l in ${2:-zh-Hans en}; do for k in light dark; do "$A/MacOS/oscsync-probe" shot "$OUT/$l" "$k" -AppleLanguages "($l)" & P+=($!); done; done
for p in "${P[@]}"; do wait "$p"; done
