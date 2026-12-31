# ZoscSync for iPhone and iPad

The remote for a computer running ZoscSync, and a way to send the phone's own sound to it. SwiftUI, no third-party code, iOS 17 and later.

## Shared playback

With a Windows host that advertises additional speakers, the app can also play a file or join as a speaker. These modes run in the foreground. Keep the app open.

1. Connect all participants to the same host. On a Mac joining as a speaker, choose the host and select **Receive sound from another device**.
2. To hear the mix on this iPhone too, enable **Use this device as a speaker**. The device registers silently. A different source must select it before it plays.
3. With the host idle, choose a local mono or stereo audio file. The host starts with silence. Select the computer speakers, the main HomePod and any additional speakers, then tap **Play file**. The selected phone receives the same timed mix as the other speakers.
4. Stop the file before starting a system broadcast. Broadcast audio, file playback and receiving have different restrictions. The built-in speaker is required for receiving. Backgrounding the app ends file and speaker sessions. Individual apps can restrict broadcast audio.

The foreground player reads only the file the person picks. It keeps no copy, does not send the file path, and does not open the microphone. The broadcast extension remains independent of file playback.

| Folder | What it is |
|---|---|
| `OscSync/` | the app |
| `Broadcast/` | broadcast upload extension: takes the sound of the running app and sends it to the computer |
| `Widgets/` | widgets, and controls for Control Center (iOS 18) |
| `Intents/` | what widgets, controls, Siri and Shortcuts can ask for |
| `Shared/` | used by the app and its extensions; all texts are in `Localizable.xcstrings` |
| `../apple/` | the connection to the computer. The protocol is in [../docs/protocol.md](../docs/protocol.md) |
| `Tests/`, `UITests/`, `TestSupport/` | tests, and the pretend computer they talk to |
| `docs/` | audio capture notes |
| `../design/` | colours, type, icons, timing (`gen/apple`) and the parts made of them (`kit/apple`) |
| `Output/` | a second, separate app for iOS 27, see below |

## Build

You need a Mac with Xcode 27.1 or later. Nothing else has to be installed.

Open `OscSync.xcodeproj` and run the `OscSync` scheme in a simulator, or in Terminal:

```sh
cd ios
xcodebuild -project OscSync.xcodeproj -scheme OscSync -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
```

To check that it compiles for real devices, without a developer account:

```sh
xcodebuild -project OscSync.xcodeproj -scheme OscSync -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

To run it on your own iPhone, choose your team for all three targets under Signing & Capabilities. The app and its extensions share settings through the App Group `group.com.zosc.oscsync`. If your team can't use that name, change it in `Config/Shared.entitlements` and `Shared/SharedStore.swift`, together with the bundle identifiers.

### Development devices awaiting an App Group

For a direct development install, all three targets can share small settings through a dedicated, device-only Keychain access group. This variant requires a valid Apple Development identity and profiles covering the device and that group. Use both build settings together, only on this build.

```sh
xcodebuild -project OscSync.xcodeproj -scheme OscSync -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$DEVICE_BUILD_PATH" \
  CODE_SIGN_ENTITLEMENTS=Config/DeviceTest.entitlements \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) OSCSYNC_DEVICE_TEST' build
```

Set `DEVICE_BUILD_PATH` to a separate build directory first. Before installation, verify that the app, broadcast and widget signatures all have the same single access group ending in `.com.zosc.oscsync.devshared`. Keep the development package private. The store shares the selected computer, device identity, output checks, playback status and replay preview. Local network prompt state, the last typed address and link preference stay in the app. The store never receives audio. Development settings may survive reinstallation. They do not migrate into the standard App Group build. Keep the original App Group for distribution.

From `ios/`, run `bash tools/dev/check-source.sh --device-store` to test the encoding and cross-process replay using isolated preferences. Run it again without the flag to check the regular test path. For the three-client storage test, compile `Shared/DeviceTestStore.swift` and `tools/dev/CheckDeviceStore.swift` on macOS with `xcrun swiftc -D OSCSYNC_DEVICE_TEST -parse-as-library`. Both tests use stand-ins for the Keychain. Check actual cross-process sharing on a development device.

## Try it without a computer

The app has a demo: tap "Look around without a computer" on the first screen or in Settings.

**In the simulator, debug builds only find pretend computers, never real ones.** The simulator shares the Mac's network, and nobody wants a test to pop up "allow this device?" on a computer in the next room. Start a pretend one with

```sh
tools/fakehost.sh            # a computer called "Test Computer"
tools/fakehost.sh --ask      # one that asks before it lets a device in; press Return to allow
```

To reach a real computer from the simulator, set the environment variable `OSCSYNC_REAL=1` in the scheme.

## Test

```sh
tools/test.sh unit           # about a minute: sound conversion, and the connection when Wi-Fi changes, the phone locks, the computer restarts…
tools/test.sh ui             # several minutes: the app itself, tapped by a robot
tools/shots.sh out/          # a picture of every screen, light and dark, small and large text, iPhone and iPad
```

All three run in the background and never open a window.

What a simulator can't show, and has to be tried on a real device: the local network permission (the simulator doesn't have it), and the screen broadcast.

## Sending the phone's sound

iOS lets an app hear other apps only while the person shares the screen. Why it is done with a broadcast extension, and what else was looked at, is in [docs/sending-sound.md](docs/sending-sound.md) (in Chinese).

## ZoscSync Output

`OscSyncOutput.xcodeproj` is a small app of its own for iOS 27. It puts the computer into the system's list of speakers, next to AirPlay, so that every app can play on it, also with the screen locked. Apple wants such an extension to come in an app that does nothing else.

| Folder | What it is |
|---|---|
| `Output/App/` | one screen: finds the computer, gets its permission, says how to use it |
| `Output/Extension/` | the media device extension |
| `Output/Driver/` | the sound card it shows to iOS, in C |
| `Output/Shared/`, `Output/Tests/` | used by both, and the tests |

It runs on real devices only, because the simulator has no such list, and it needs the capability "Media Device Sharing Extension", which a paid developer account can add to the two app identifiers in the developer portal. What can be tested without a device is tested in the simulator:

```sh
xcodebuild -project OscSyncOutput.xcodeproj -scheme OscSyncOutputTests -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xcodebuild -project OscSyncOutput.xcodeproj -scheme OscSyncOutput -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

The two project files are written by `tools/dev/genproj.py` and `tools/dev/genoutput.py`, the string catalogs by `tools/dev/strings.py`. You only need those when targets or texts change.
