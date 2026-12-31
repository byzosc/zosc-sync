# ZoscSync for Android

Sends the sound of your phone to a computer that runs ZoscSync, which plays it on its own speakers and a HomePod in step. Or straight to a HomePod or another AirPlay 2 speaker. It also controls the computer: volume, next song, which speakers.

Android 12 or newer. No root, no account, nothing leaves your network.

## Build

You need JDK 17 and the Android SDK with `platforms;android-36` and `build-tools;36.0.0`.

```sh
export JAVA_HOME=/path/to/jdk-17
export ANDROID_HOME=/path/to/android-sdk
./build.sh            # app/build/outputs/apk/release/oscsync-v<version>-release-unsigned.apk
./build.sh test       # unit tests
```

`build.sh` only calls Gradle, so `./gradlew :app:assembleRelease` and Android Studio work too. On a Mac with Homebrew it finds `openjdk@17` and `android-commandlinetools` by itself. Behind a proxy, set `OSCSYNC_PROXY=host:port`.

For local testing, use `./gradlew :app:assembleDebug`. Release builds are unsigned. Sign an aligned APK with the Android SDK's `apksigner`, then run `apksigner verify --verbose` before distribution. Keep signing keys outside the checkout. Updates require a compatible signing certificate.

Colors, sizes, icons and motion come from [`../design`](../design/README.md), which all ZoscSync apps share. Do not write a color or a duration into this folder.

### A fixed address

Computers are discovered automatically. For one that discovery cannot see, tap its name and choose *Type an address*. Debug builds alone can use a local `host.properties` next to this file:

```
pcHost=<host>
```

## Test

`./build.sh test` runs on your computer without a phone. Among other things it talks to a fake host and a fake AirPlay speaker over real sockets, checks every state of the main screen, and on a Mac lets Apple's own decoder read our audio frames.

`e2e/` runs the real app in an emulator, with a second app that plays a tone and a fake host that listens for it: the first start, a locked phone, a phone call, a host that restarts or loses power, Wi-Fi that goes away, refused permissions, volume keys. It makes no sound.

```sh
sdkmanager emulator platform-tools "system-images;android-37.0;default;arm64-v8a"   # x86_64 on Intel and AMD
./gradlew :app:assembleDebug :tone:assembleDebug
cd e2e
./emulator.sh start
./run.py              # the scenarios
./shots.py            # screenshots of every screen, to e2e/shots/
./emulator.sh stop
```

Two more tests need real devices and are skipped unless you name one:

```sh
HOMEPOD_HOST="$SPEAKER" HOMEPOD_VOL=25 ./build.sh live   # 25 seconds of silence to a HomePod, at its current volume
HUB="$COMPUTER:8791" ./build.sh hub                       # a 6 second tone to a host. You will hear it
```

## How it works

| | |
|---|---|
| `CastService` | Foreground service: captures the sound and runs a session |
| `session/` | When to connect, retry and give up. No Android classes |
| `hub/` | Client for [the protocol](../docs/protocol.md) between phone and host |
| `airplay/` | AirPlay 2 sender: pairing, encryption, timing, packets |
| `discovery/` | Finds hosts and speakers with multicast DNS |
| `audio/` | Android's playback capture |
| `ui/Scene.kt` | What the main screen shows in which state, worked out without a screen |
| `ui/` | The rest of the interface, in Jetpack Compose |

**Permissions.** Android treats listening to other apps as recording. That is why it asks for the microphone, which is never opened, and to share the screen, which is never looked at: no virtual display is created. This also keeps the sound going when the phone locks. Since Android 15 a locked phone ends every screen share that has a display.

**What it cannot capture.** Apps can forbid it, and calls are always left out. The app then says that it is connected but hears nothing.

**When the connection breaks.** Android takes back the permission to capture when a session ends, so the app holds on to it. It reconnects by itself for ten minutes, sooner when the phone joins a network or the host shows up at a new address. If a computer plays for another device by then, the app leaves that one alone. A speaker does not say whether someone else is using it: when it hangs up, the app takes that for a yes and stops, but after a connection that was lost it may interrupt what was started there in the meantime. If the host ended the session on purpose, the app stops.

**Even packets.** Captured sound comes in uneven chunks and AirPlay wants packets at an even pace. `airplay/Pacer.kt` holds back 60 ms, more if the phone turns out to be less regular, and follows the speed of the capture by watching how much is in stock. When the phone holds the whole app up and sound gets lost, silence takes its place, if possible between two songs. Otherwise the speaker's own buffer would stay that much shorter.

**The phone's own speaker** is muted while it plays elsewhere, and gets its volume back afterwards. Capturing happens before the volume is applied. The volume keys change the speakers instead, also while another app is open. Android gives them to a media session (`VolumeKeys`), unless the app in front is the one that plays. Then they change the phone's own volume, and `PhoneVolume` notices, undoes it and passes it on. If the app is closed or the phone restarts in the middle of a song, the volume is put right as soon as Android allows it, at the latest when the app is opened again.

**Who may listen in.** Hosts recognize this phone by a random secret. It is only told to computers that someone picked in the app. The traffic itself is not encrypted between phone and host, so use it on a network you trust.

## License

Apache-2.0. The AirPlay sender is derived from other projects, see [NOTICE](../NOTICE). The app shows all texts under *Settings › Licenses*.
