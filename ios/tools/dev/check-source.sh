#!/bin/bash
# macOS only. No AVAudioSession, ReplayKit, App Group or saved computer is opened.
# With no arguments test against loopback. Pass a port for the isolated SourceReplayRoom.
# --device-store tests the direct-install encoding with isolated test preferences.
set -eu
cd "$(dirname "$0")/../../.."
flags=(-D DESKTOP_HANDOFF)
if [ "${1:-}" = --device-store ]; then
    flags+=(-D OSCSYNC_DEVICE_TEST ios/Shared/DeviceTestStore.swift)
    shift
fi
out=$(mktemp -d "${TMPDIR:-/tmp}/oscsync-check.XXXXXXXX")
trap 'rm -f "$out/Dependencies.swift" "$out/check"; rmdir "$out"' EXIT
{
    echo 'import Foundation; import AVFoundation'
    sed -n '/^protocol PhoneSink:/,/^}/p' ios/OscSync/Model/PhoneAudioOut.swift
    sed -n '/^private final class MemorySpeaker:/,/^}/p' ios/Tests/PhoneRoomTests.swift | sed 's/private final class/final class/'
    echo 'typealias PhoneAudioOut = MemorySpeaker'
    sed -n '/^enum Made {/,/^}/p' ios/Tests/SoundTests.swift
    echo 'enum SharedStore {'
    sed -n '/^    struct Computer:/,/^    }/p; /^    struct OutputCheck:/,/^    }/p' ios/Shared/SharedStore.swift
    echo 'static var outputCheck: OutputCheck?
        static func turnedDown(_ c: Computer) {}
        static let testID = ProcessInfo.processInfo.environment["REPLAY_CHECK"].flatMap(UUID.init(uuidString:)) ?? UUID()
        static let domain = "oscsync-check-" + testID.uuidString
        #if OSCSYNC_DEVICE_TEST
        private struct Items: DeviceTestStorage {
            let items = UserDefaults(suiteName: SharedStore.domain)!
            func read(_ key: String) -> Data? { items.data(forKey: key) }
            func write(_ data: Data?, for key: String) { items.set(data, forKey: key) }
        }
        static let defaults: UserDefaults = DeviceTestStore(storage: Items(), localDomain: domain + "-local")
        #else
        static let defaults = UserDefaults(suiteName: domain)!
        #endif
    }'
} > "$out/Dependencies.swift"
xcrun swiftc -swift-version 5 -j 2 "${flags[@]}" -parse-as-library \
    apple/{HostFinder,HostKeeper,HostState,HubLink,Trouble}.swift ios/TestSupport/FakeHost.swift \
    ios/tools/dev/{SourceHandoff,SourceDesktop,ReplayChecks}.swift ios/Shared/{BroadcastGroup,SoundSender,SoundPump,SoundConverter,SendStatus}.swift \
    ios/OscSync/Model/{PhoneQueue,PhoneReceiver}.swift "$out/Dependencies.swift" -o "$out/check"
"$out/check" "$@"
