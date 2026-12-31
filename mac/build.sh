#!/bin/bash
# Build on macOS with Xcode 26 or later.
#   build.sh            编到 build/同响 OscSync.app
#   build.sh install    再装到 ~/Applications（会先退出正在跑的那个）
#   UNIVERSAL=1         同时编给 Intel 的 Mac。SCRATCH=<目录>：中间产物放哪，默认 .build
# android/host.properties 里写了 pcHost 就固定连它（自己用），没有就在局域网里找
set -e; cd "$(dirname "$0")"; HOST=$(sed -n 's/^pcHost=\([^:]*\).*/\1/p' ../android/host.properties 2>/dev/null || true)
OPT=(-c release --scratch-path "${SCRATCH:-.build}" --arch arm64); [ -n "$UNIVERSAL" ] && OPT+=(--arch x86_64)
swift build "${OPT[@]}" --product OscSync
swift build "${OPT[@]}" --product OscSyncVideo
BIN=$(swift build "${OPT[@]}" --show-bin-path)
B=build; A="$B/同响 OscSync.app"; rm -rf "$B"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"; cp "$BIN/OscSync" "$A/Contents/MacOS/OscSync"; cp -R Resources/*.lproj "$A/Contents/Resources/"
cp ../design/gen/apple/mac/OscSync.icns "$A/Contents/Resources/icon.icns"
cp "$BIN/OscSyncVideo" "$A/Contents/MacOS/OscSyncVideo"
# 网页遥控的页面跟 Windows 版同一份；样式和圆盘从 design/ 拿，运行时拼起来
if [ -f ../windows/sync/remote.html ]; then W="$A/Contents/Resources/web"; mkdir -p "$W"; cp ../windows/sync/remote.html ../design/gen/web/osc-{tokens,font}.css ../design/gen/web/osc-{tokens,icons,name}.js ../design/kit/web/osc-kit.css ../design/kit/web/{sync-disc,osc-kit}.js "$W/"; cp ../design/gen/web/icon-180.png "$W/icon.png"; else echo "没有 windows/sync/remote.html，这一版不带网页遥控"; fi
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.zosc.oscsync</string><key>CFBundleName</key><string>同响 ZoscSync</string><key>CFBundleDisplayName</key><string>同响 ZoscSync</string>
<key>CFBundleExecutable</key><string>OscSync</string><key>CFBundleIconFile</key><string>icon</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleDevelopmentRegion</key><string>en</string><key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string><string>ja</string><string>es</string><string>fr</string></array>
<key>CFBundleShortVersionString</key><string>1.1.37</string><key>CFBundleVersion</key><string>39</string><key>LSMinimumSystemVersion</key><string>14.4</string><key>LSUIElement</key><true/>
<key>NSAudioCaptureUsageDescription</key><string>ZoscSync takes the sound this Mac is playing, so that it comes out of a HomePod and your speakers together. It never leaves your network.</string>
<key>NSMicrophoneUsageDescription</key><string>ZoscSync listens for a few chirps from your speakers and the HomePod, only when you ask it to align them.</string>
<key>NSLocalNetworkUsageDescription</key><string>ZoscSync looks for the computer with the speakers and for your HomePod on your home network, and sends the sound to them.</string>
<key>NSBonjourServices</key><array><string>_oscsync._tcp</string><string>_airplay._tcp</string></array>
<key>OscSyncHost</key><string>$HOST</string>
</dict></plist>
P
# 优先用开发者证书签，授权一次以后重编也不用再点；经 ssh 用不了证书时退回临时签名
# 开着 hardened runtime 抓系统声音，苹果的示例带着 audio-input 这个权限；有人不带也行，有人不带只收到静音，带上稳妥
ID=$(security find-identity -v -p codesigning | sed -n 's/.*) \([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -1)
{ [ -n "$ID" ] && codesign --force --options runtime -s "$ID" "$A/Contents/MacOS/OscSyncVideo" 2>/dev/null && codesign --force --options runtime --entitlements OscSync.entitlements -s "$ID" "$A" 2>/dev/null && echo "签名：开发者证书"; } || { codesign --force -s - "$A/Contents/MacOS/OscSyncVideo"; codesign --force --entitlements OscSync.entitlements -s - "$A" && echo "签名：临时"; }
codesign --verify --strict "$A" && echo "编好了：$A"
[ "$1" = install ] || exit 0
mkdir -p ~/Applications; pkill -x OscSync 2>/dev/null && sleep 1; rm -rf ~/Applications/"同响 OscSync.app"; cp -R "$A" ~/Applications/ && echo "装好了：~/Applications/同响 OscSync.app"
