# ZoscSync for Mac

The menu bar app can send sound, host playback, or join another host as a speaker.

The panel shows one bar per available output. Drag each bar to set its volume. Drag to zero to leave it out, or click its speaker icon to restore the previous level. The disc has a slice for each row. Secondary-click the computer or HomePod bar for output settings.

- To play from this Mac, adjust the bars and start playback. When a nearby computer is already sharing its speakers, the panel can use it automatically.
- Open **Devices** next to Settings to see both connection options. These switches also remain in Settings. Opening the page leaves sharing and playback unchanged.
- To host playback on this Mac, enable **Other devices may play here** and wait for the Mac’s name. In Windows, open **More speakers** and choose that name. On a phone, select it in ZoscSync. Confirm new connections on the Mac. Joined speakers appear alongside local outputs and discovered HomePods. A second HomePod gets its own AirPlay session.
- To join another computer, enable **Use this Mac as an extra speaker** after its name appears. If the computer is missing, check that the two devices share a network and choose **Search again**. The host selects this Mac for playback. Stopping or replacing the source clears extra speaker selections.

macOS 14.4 or newer. No driver, no account, nothing leaves your network.

## Use the panel

Open the menu bar icon to see the available speakers. An output set to zero stays silent and can be added again during playback. A device joining the group never starts playback on its own. **Stop** ends the current session.

The external computer speaker pauses at 40 on the way up. Start another drag to go louder. Secondary-click the HomePod bar to choose **Same sound** or **Behind you**, adjust the delay, or run automatic alignment.

Settings includes the language, **Open at login**, and **Other devices may play here**. Builds with the web remote include a one-use QR code under **Use your phone as a remote**.

## Build

You need Xcode 26 or newer. Nothing else has to be installed.

```sh
./build.sh                # build/同响 OscSync.app
./build.sh install        # and put it into ~/Applications
UNIVERSAL=1 ./build.sh    # for Intel Macs too
```

It is signed with your Apple Development certificate if there is one, otherwise ad hoc. With an ad hoc signature macOS takes every build for a new app and asks for its permissions again.

For a fixed destination, set `pcHost` in the untracked `../android/host.properties` before building. Leave it unset for automatic discovery.

## What macOS asks for

| When | What | Why |
|---|---|---|
| looking for a computer or a HomePod | Local Network | to find it and send it sound |
| playing this Mac's own sound | System Audio Recording | to take the sound. Not the microphone, not the screen |
| "Other devices may play here", with the firewall on | incoming connections | so that they can connect |
| "Let this Mac listen and adjust" | Microphone | to hear a few chirps from the speakers and the HomePod, for about ten seconds |

HomePod has to allow it, too: in the Home app, Edit > Edit Home > Speakers & TV, choose "Anyone On the Same Network" or "Everyone".

## Test

```sh
test/run.sh              # everything, about two minutes
test/run.sh flow         # a whole host between a pretend phone, a pretend HomePod and a pretend speaker
test/run.sh flow 可选输出  # switch primary outputs during one session
python3 -B test/receiver_flow.py .build/release/oscsync-probe
.build/release/oscsync-probe receiver "$PORT" 15  # test host on a loopback port, fake output only
test/strings.py          # is every text translated?
test/shots.sh out/       # a picture of every state of the panel, light and dark
```

All of it is silent, opens no window and talks to this Mac only. `flow` compares what came out of the pretend HomePod with what came out of the pretend speaker and says how many milliseconds they are apart. The first run downloads two Python packages (`cryptography`, `numpy`) into the build folder.

What these tests can't show, and has to be tried by hand: taking the Mac's real sound, a real HomePod, and whether it sounds right in your room.

## How it works

| Folder | What it is |
|---|---|
| `Sources/OscSyncHost/` | the host: AirPlay 2 sender, clocks and resampling, who may connect. And taking the Mac's sound. [host-design.md](host-design.md) (Chinese) explains it |
| `Sources/OscSyncPanel/` | what you see |
| `Sources/OscSyncShared/` | The Mac host connection. The iOS version lives in [../apple](../apple). The protocol is in [../docs/protocol.md](../docs/protocol.md) |
| `Sources/OscSyncPanel/gen`, `kit` | Mac colors, type, icons and interface components |
| `Sources/Probe/` | command line tool for the tests, not part of the app |

The AirPlay sender is a port of [../windows/sync](../windows/sync), which is derived from AirBridge, Apache-2.0, see [NOTICE](../NOTICE).
