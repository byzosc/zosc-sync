#!/bin/bash
# Starts an Android emulator without a window and without sound, and waits until it has booted.
#   emulator.sh start [system image]   emulator.sh stop
# Needs ANDROID_HOME with the packages "emulator", "platform-tools" and the system image.
# The virtual device is kept in e2e/.avd, not in your home folder.
set -eu
cd "$(dirname "$0")"
IMAGE=${2:-system-images;android-37.0;default;arm64-v8a}
export ANDROID_AVD_HOME=$PWD/.avd PORT=${EMULATOR_PORT:-5580}
ADB="$ANDROID_HOME/platform-tools/adb -s emulator-$PORT"

case "${1:-}" in
start)
    mkdir -p "$ANDROID_AVD_HOME/oscsync.avd"
    abi=${IMAGE##*;}
    cat > "$ANDROID_AVD_HOME/oscsync.ini" <<INI
avd.ini.encoding=UTF-8
path=$ANDROID_AVD_HOME/oscsync.avd
INI
    cat > "$ANDROID_AVD_HOME/oscsync.avd/config.ini" <<INI
avd.ini.encoding=UTF-8
AvdId=oscsync
abi.type=$abi
hw.cpu.arch=$([ "$abi" = arm64-v8a ] && echo arm64 || echo x86_64)
hw.cpu.ncore=4
hw.ramSize=3072
hw.lcd.width=1080
hw.lcd.height=2280
hw.lcd.density=440
hw.keyboard=yes
hw.gpu.enabled=yes
hw.gpu.mode=swiftshader_indirect
hw.audioInput=no
hw.gsmModem=yes
disk.dataPartition.size=4G
image.sysdir.1=$(echo "$IMAGE" | tr ';' '/')/
tag.id=$(echo "$IMAGE" | cut -d';' -f3)
INI
    ANDROID_SDK_ROOT=$ANDROID_HOME nohup "$ANDROID_HOME/emulator/emulator" -avd oscsync -port "$PORT" -no-window -no-audio -no-snapshot -no-boot-anim \
        -gpu swiftshader_indirect -netdelay none -netspeed full > "$ANDROID_AVD_HOME/emulator.log" 2>&1 < /dev/null &
    echo $! > "$ANDROID_AVD_HOME/pid"
    for _ in $(seq 120); do
        [ "$($ADB shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && { echo "booted: Android $($ADB shell getprop ro.build.version.release)"; exit 0; }
        kill -0 "$(cat "$ANDROID_AVD_HOME/pid")" 2>/dev/null || { tail -20 "$ANDROID_AVD_HOME/emulator.log"; exit 1; }
        sleep 2
    done
    echo "did not boot in 4 minutes"; exit 1 ;;
stop)
    $ADB emu kill || true
    pid=$(cat "$ANDROID_AVD_HOME/pid" 2>/dev/null || echo) # only the emulator started above
    for _ in $(seq 20); do [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true ;;
*) sed -n 2,5p "$0"; exit 2 ;;
esac
