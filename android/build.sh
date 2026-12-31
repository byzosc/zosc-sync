#!/bin/bash
# Builds the Android app.
#   ./build.sh         unsigned release APK
#   ./build.sh test    unit tests
#   ./build.sh live    25 seconds of silence to the real speaker HOMEPOD_HOST, at volume HOMEPOD_VOL
#   ./build.sh hub     a 6 second tone to the real host HUB=<address>:<port>
# Uses JAVA_HOME and ANDROID_HOME, or finds both in Homebrew. OSCSYNC_PROXY=<host>:<port> for downloads through a proxy.
set -eu
cd "$(dirname "$0")"

brew=$(command -v brew || ls /opt/homebrew/bin/brew /usr/local/bin/brew 2>/dev/null | head -1 || true)
if [ -n "$brew" ]; then
    : "${JAVA_HOME:=$("$brew" --prefix openjdk@17)/libexec/openjdk.jdk/Contents/Home}"
    : "${ANDROID_HOME:=$("$brew" --prefix)/share/android-commandlinetools}"
fi
export JAVA_HOME ANDROID_HOME

case "${1:-}" in
"") tasks=(:app:assembleRelease) ;;
test) tasks=(:app:testReleaseUnitTest) ;;
live) tasks=(:app:testReleaseUnitTest --tests '*LiveSilentTest') ;;
hub) tasks=(:app:testReleaseUnitTest --tests '*LiveHubTest') ;;
*) sed -n 2,7p "$0"; exit 2 ;;
esac

proxy=()
if [ -n "${OSCSYNC_PROXY:-}" ]; then
    for scheme in http https; do proxy+=("-D$scheme.proxyHost=${OSCSYNC_PROXY%:*}" "-D$scheme.proxyPort=${OSCSYNC_PROXY#*:}"); done
fi

./gradlew --no-daemon --console=plain ${proxy[@]+"${proxy[@]}"} "${tasks[@]}" < /dev/null
if [ -z "${1:-}" ]; then ls -l app/build/outputs/apk/release/*.apk; fi
