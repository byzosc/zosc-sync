# Homesound Protocol · v2

**One home, One sound.**

See the [Homesound interoperability profile](homesound.md) for roles, capability checks and playback timing. Existing clients keep the same discovery service and wire greeting.

## Optional live diagnostics and local preferences

A host with network input may add `inputGaps` and `inputPadFrames` to
ordinary state. Count input starvation episodes and the resulting silent
44100 Hz stereo frames after initial buffering. A new engine resets both
counters. Do not treat missing fields as zero, count a quiet recording as
a gap, or infer the sound at a speaker from the input alone.

Windows can also include `inputLastGap` for the most recent starvation
episode in this engine. Its `index` matches `inputGaps`. At the first missing
block, `sinceAudioMs` measures time since the last complete PCM write at the
host, `lateMs` measures lateness relative to the mixer deadline, `readyMs`
is the remaining queued audio and `targetMs` is the raised refill target.
If no arrival time is available, `sinceAudioMs` is null. After recovery,
`paddedFrames` gives this episode's silent stereo frames and `resumeMs`
the queued duration when playback resumed. These fields carry no audio or
device identity. They do not measure the network or the sender separately.

A desktop may offer a separate, local recall action for previously selected
outputs. Save only a volume preference scoped to the permitted source and
permitted speaker. Never store a listener handle or reuse a layout epoch.
Require a fresh user action against the current live registrations. Reject
missing, ambiguous or revoked identities and stale previews. Stopping, changing
source or registering never activates such a preference by itself.

## Primary outputs across a host restart

A host may remember the last explicit `targets <speaker> <pod>` selection
in its local settings. A fresh profile starts with both primary outputs
selected. Restore the pair atomically, including the all-off pair. Treat
an invalid stored pair as both off. A rejected change must not replace a
saved pair. Loading a preference cannot start a session or select a network
receiver. Do not persist a listener ID or reuse an epoch on restart.

Older hosts can forget both flags on restart. Use the current state, never
a name or a cached status, to establish available outputs. A sender with
an expected pair must check it through admission up to the first audio
packet. An idle report cannot authorize a different pair at start. A client
without an expectation should show the current selection before casting.
The flags are preferences of the host, not permissions for a source.

## Optional playback group preview

A host may include `layoutEpoch` in the admitted TCP state of the current
v2 audio source and its own non-listening control connection. This opaque
32-digit lowercase hexadecimal value identifies one source's current group
on this host. It is a freshness hint only. It cannot grant access, register
a speaker or turn an output on. Omit it for unrelated controllers, listeners,
the web remote and clients awaiting permission.

The value survives an ordinary stop with the same host process. Invalidate
it on a change of source identity, a local takeover, a host restart or loss
of authorization. All additional selections clear on stop. While idle the
same client may preview its own last selected levels if the host ID and
epoch match. Only include still registered output IDs. Never use display
names to recover a registration. When a user presses play, recheck both
identifiers, routing permission and the current list on the new connection
before applying levels and enabling any output. A source monitoring its own
audio must register its own output again and still prevent feedback. Without
this capability the existing explicit selection behavior remains available.

## Connection and transport

A *source* (phone, Mac, PC) streams sound to a *host* (a computer with speakers). The host plays it on selected outputs. By default its own speakers and a HomePod play in sync. A *remote* only sends commands.

TCP, port 8791. Hosts announce themselves with DNS-SD as `_oscsync._tcp`, TXT `v=2` and † `id=<host id>`.

1. The client sends one line, at most 200 bytes of UTF-8: `OSCSYNC 2 <sample rate> <device id> <name>\n`
   - sample rate `0` means remote only, otherwise 8000 to 192000
   - device id: 16 to 64 characters from `A-Z a-z 0-9 . _ -`, random, created once and kept secret by the client. The host remembers the ids it was told to allow.
   - v1 (`OSCSYNC 1 <sample rate> <name>\n`) still works for loopback and Tailscale peers.
2. The client sends packets: 1-byte type, 4-byte little-endian length, payload.
   - type 1: 16-bit little-endian stereo PCM, at most 65536 bytes. A source has to send something at least every 10 seconds, otherwise the host takes it for gone and disconnects. With no sound to send, an empty type 1 packet (length 0) is enough. Remotes may stay silent as long as they like
   - type 2: one command, ASCII, see below
3. The host sends one JSON object per line, every 500 ms and again right after it has carried out a command.
4. Closing a source's connection stops playback. One source at a time, the newest wins. Any number of remotes.
5. When the host ends the session on purpose, its last line has `bye`. It then closes its sending side and reads on for a second, so that the line arrives even while the client is still sending. The client should close, and not reconnect by itself.

## Commands

| Command | |
|---|---|
| `on`, `off` | start / stop playing the host's own sound on the selected outputs. `off` also ends a source |
| `again` | † start over at once with the same source, for a "Try again" button: a phone that is streaming stays connected. While off it is the same as `on` |
| `podvol 0-100` | HomePod volume |
| `speaker 0-100` | volume of the host's speakers. † Raising it also unmutes, lowering it does not |
| `rear 0\|1` | HomePod as rear surround |
| `offset <ms>` | -200 to 1500, how much later the HomePod sounds |
| `latency 11025\|22050\|66150` | samples at 44.1 kHz |
| `calibrate` | align with the host's microphone. Makes noise |
| `mute 0\|1` | † mute everything the host plays |
| `link 0\|1` | † whether the volumes move together, see [below](#volumes-that-move-together) |
| `play`, `pause`, `toggle`, `next`, `prev` | † the music player running on the host |
| `output <id>` | † use another speaker of the host, id from `outputs` |
| `pod <id>` | † use another HomePod, id from `pods` |
| `scan` | † look for HomePods again |

† Added on 2026-12-24.

## State

| Field | |
|---|---|
| `phase` | `waiting` (someone has to click Allow on the host), `off`, `connecting`, `on` |
| `message` | text to show to the user in the host's language, may be empty |
| `code` | † while `waiting`: four digits, shown on the host too. Show them, so that people allow the right device |
| `podVolume`, `speakerVolume` | 0 to 100, `speakerVolume` is -1 when the host has no speaker |
| `speaker` | name of the host's speaker in use, may be empty |
| `rear`, `offset`, `latency` | as set by the commands |
| `offsetAuto` | † the `offset` the last calibration came to, or the default when there was none. Show fine tuning as the difference from this, and offer to go back to it |
| `source` | name of the device that is streaming, empty for the host's own sound |
| `level` | how loud the sound coming in is right now, before any volume: peak, 0 to 1, falls off quickly |
| `err` | how many milliseconds the host's speakers are late against the HomePod, negative when early. † `null` whenever there is no measurement: not playing, or in the first second after starting or after a jump. Say "in sync" only when `phase` is `on` and `err` is a number between -0.5 and 0.5. It is measured by the clocks, not in the room: a wrong `offset` does not show here |
| `trouble` | † why it isn't playing although it should: with `connecting` the host is trying again by itself, with `off` it gave up. `homepod_missing` (not on the network), `homepod_lost` (did not answer or dropped out), `speaker_missing` (the host has no speaker), `speaker_lost` (the speaker stopped working or was unplugged), `no_capture` (the host's own sound can't be captured, on Windows: no virtual sound device), `homepod_refused` (it only plays for people of its home, or wants a password: in the Home app, *Home Settings, Speakers & TV* has to be *Anyone On the Same Network*), `signed_out` (nobody is signed in on the host), `late` (the host was too busy for a moment), `other`. Treat anything you don't know like `other`. Missing when all is well. While it is trying again, the host's own sound goes on from its own speakers; a source's sound does not |
| `played` | † true once playback has started on the selected outputs. Say "connection lost" only then. Before that the host is still looking for the HomePod, or connecting to it |
| `ended` | † goes with `trouble` while `off`: name of the device whose sound stopped because the host gave up. Missing when it was the host's own sound, which goes on from its own speakers |
| `calibration` | † `running`, `done` or `failed`, missing before the first one. Details are in `message` |
| `bye` | `true`: the host ended the session on purpose, do not reconnect |
| `reason` | † while `waiting` without a `code`, why nobody has been asked yet: `queue` (the host is asking about another device), `locked` (its screen is locked), `full_screen` (something fills its screen, a film or a game). It asks as soon as that is over. With `bye`: `replaced` (another source took over, its name is in `message`), `turned_off`, `not_allowed`, `failed` (the host could not play), `too_old`. Treat anything else like `turned_off` |
| `host` | † `{"id","name"}`. The id is random, stays the same, and is the one in the TXT record: it tells whether two addresses are one computer |
| `lang` | † the language of `message` and `error`, `zh` or `en`: the one of the host's windows. If it isn't the one you show, use your own words for `trouble`, `calibration`, `errorCode` and `reason` |
| `mute` | † true or false |
| `linked` | † whether the volumes move together, see [below](#volumes-that-move-together) |
| `media` | † `{"app","title","artist","playing"}`, or `null` when the host can't tell |
| `outputs`, `pods` | † `[{"id","name","on"}]`, `on` marks the one in use |
| `pod` | † name of the HomePod to use, also while it can't be found: then it is not in `pods` and nothing there is `on`. Empty when any will do |
| `acks` | † how many commands of this connection the host has dealt with |
| `error` | † why the last command was not carried out, in the host's language. Missing when it was carried out |
| `errorCode` | † goes with `error`: `unknown_command`, `bad_value` (missing, misspelt or out of range), `not_found` (no such speaker or HomePod), `failed` (the host tried and could not), `busy` (web remote only: still working on earlier commands). In a `bye` line with `not_allowed` it says why: `refused` (someone clicked Don't allow), `expired` (nobody clicked), `many` (the host has asked in vain too often and is quiet for a while, the QR code on its screen still lets a device in), `closed` (it takes no new devices) |

Once in sync, don't take it back for a blink: only when `err` has been out of range or `null` for three seconds in a row. While the host is trying again it goes on for about five minutes, except when that is hopeless from the start (`no_capture`, `speaker_missing`, `homepod_refused` before anything has played): then it is `off` at once.

## Volumes that move together

† While `linked` is true, whoever turns one volume turns the others by the same amount, so that the difference between them stays. The host only remembers the choice, so that every device shows the same; it is on until somebody turns it off. The device with the slider does the sums and sends `speaker` and `podvol`. An old client that sends just one of them changes just that one.

- All stop where the first of them has to: at 100, or at the limit a client sets for the host's speakers. One that is quieter goes down to 0 and waits there. When the others come back up, it follows at its old distance.
- Leave out a speaker that is lost or not in use. While everything is muted, only the one that is turned moves.
- `design/kit` has the sums in four languages (`Together`), `design/kit/test/together.txt` the examples they are checked against.

The two commands can take turns as fast as the slider moves: of several `speaker`, `podvol` and `offset` that are waiting, the host carries out only the last of each.

## Waiting

While `waiting`, and in the `bye` line, only `phase`, `message`, `code`, `bye`, `reason` and `errorCode` are sent. Hosts may send more fields than these.

## Over HTTP

† For browsers and scripts, port 8788. `GET /` is the web remote. `GET /api/state` returns the state, `POST /api/do` carries out the command in its body and returns the state afterwards, with `error` and `errorCode` if it was not done.

If port 8788 is already in use, a Windows host that has opened its app
listener may also serve the web remote on that listener (8791). Open the
address displayed by the host or scan its current code. Do not probe either
port for a different service or forward a device ID or key to a guessed URL.
The shared listener accepts HTTP GET and POST for the page, its icons and
the v2 API, with the same network and admission checks. App connections
continue to start with the OSCSYNC greeting. Legacy HTTP paths stay on 8788.

The host retries 8788 in the background. Once it owns that port, new codes
use 8788. Existing pages using the shared listener can stay connected until
the host exits. A browser treats the two ports as separate origins and may
ask to pair again. There is no automatic redirect or permission transfer.

Both need the header `X-OscSync-Id` with a device id as above, also from the host itself; it is what keeps other websites from using your browser as a remote. `X-OscSync-Name` is the name to show, percent-encoded. Answers: 200 with the state, 202 with `phase` `waiting` until someone clicks Allow (ask again every second or two), 403 not allowed, with `error` and `errorCode` as in a `bye` line, 421 when the host was addressed by a name that isn't its own.

`GET /state`, `POST /volume?v=` and the like, with a header `X-OscSync`, are for version 1.5 of the Android app and will go away.

## Old and new together

The version in the first line stays 2. Everything marked † is an addition:

- An old client ignores the fields it doesn't know.
- An old host ignores the commands it doesn't know. A client should only offer them when the matching field is there: `mute` for `mute`, `linked` for `link`, `media` for the player, `outputs` and `pods` for choosing, `acks` for waiting until a command is done.
- Out-of-range or misspelt values used to be clamped or read as 0. A new host leaves things as they are and reports `error` and `errorCode`.
- `speakerVolume` used to be 0 while muted. A new host sends the real volume, plus `mute`.
- `err` used to be 0 when there was nothing to measure. Don't read 0 from a host without `acks` as "in sync".

## Who may connect

Loopback and Tailscale peers always; private LAN addresses after someone clicks Allow on the host once; anything else is refused. Traffic is not encrypted, so use it on a network you trust. See [security.md](security.md).

The window with Allow stays for 90 seconds, also when the device stops asking for a while: a phone goes to sleep in the pocket of the person who walks to the computer. It closes early after 45 seconds of silence, or after 6 if another device is waiting. The click counts either way: next time the device comes it is let in.

## Network audio buffering

Send audio at the source's own pace. The host resamples to correct small clock differences. If it runs out of audio, it plays silence while the buffer refills.

Windows can resume early if a late batch catches up within the first 50 ms
of missing audio and the previous target was at most 90 ms. The queue must
cover both the previous target and the measured interval between PCM writes
plus a 50 ms reserve. The mixer measures those intervals in output blocks.
After early recovery the clock correction retains a temporary floor that
decreases by at most 3 ms per second of played audio. Longer shortages and
already elevated buffering wait for the full raised target. Neither path
advances the source read position during a silent block.

The Windows host aims for about 40–60 ms of buffered audio on a steady connection. It raises the target when arrivals become uneven or the buffer runs dry, up to 200 ms, then gradually lowers it as delivery stabilizes. It skips stale audio if the backlog exceeds 250 ms during playback or overshoots the target by more than 20 ms on startup or recovery.

Earlier Windows hosts used a fixed 200 ms target for both startup and recovery and skipped backlogs over one second.

These times describe the network input buffer only. The `latency` setting, commands and state fields are unchanged.

## Additional speakers over TCP

This optional v2 extension lets the host or current network source add one
or more computers to the host's existing speaker and HomePod. All outputs
share a sample timeline. The ordinary source and remote handshakes still work.

### Finding and selecting a speaker

After admission, a supporting host includes `receivers` in TCP state. An empty
array means no additional speakers are available. An absent field means this
feature is unavailable. Never send these commands to a host without the field.

```json
{"receivers":[{"id":"32be87af","name":"Studio","on":false,"volume":30}],"canRoute":true}
```

* A computer joins only at its user's request. It opens a separate remote
  connection (rate 0), waits for a non-waiting state with `receivers`, then
  sends the type 2 command `listen`. This registers a silent candidate. Its own
  state includes `listener` with the assigned ID. Repeating `listen` on this
  connection is idempotent. Disconnecting removes the candidate.
* IDs are opaque, 8 to 32 lowercase hexadecimal characters, unique per live
  registration. They are independent of the secret device ID. Names may repeat.
  Never expose credentials or network addresses in the list. Do not transfer
  a selection to a reconnect by name.
* `canRoute` is true only on the active network source connection or an admitted
  v2 connection with that same nonempty device ID (for a separate controller
  on the source device). It is false for a listening connection. Missing means
  false. No routing through unaffiliated remotes or HTTP. A local host may
  select receivers directly in its own window for either local or network
  audio. When the host plays its own sound, no TCP peer has `canRoute`.
  The host checks authorization at execution time.
* `receiver <id> 1` adds a live candidate. `receiver <id> 0` removes it from
  playback without ending registration. `rvol <id> <0-100>` sets its integer
  software volume, initially 30. The host applies this gain once. Send distinct
  commands for distinct IDs, even during a drag. All use the normal `acks`
  and `errorCode` fields. Invalid values, missing IDs and unauthorized changes
  return `bad_value`, `not_found` and `not_allowed` respectively.
* Selecting a receiver never starts playback or takes over the source.
  Stop, source disconnect and source replacement clear selections. A new
  source must choose again. Muting and calibration suspend receiver audio.
  A stalled or lost receiver must not interrupt or delay other outputs.

### Additional AirPlay speakers

The host may expose other discovered HomePods in `receivers` alongside
registered computers. They use the same short-lived IDs, selection, gain,
authorization and acknowledgement rules. Clients can mix both kinds, including
when both primary targets are off. The primary AirPlay device is never listed
twice. Discovery alone does not connect to any speaker. A change of endpoint,
promotion to the primary output, or loss of a candidate invalidates its ID.
An unselected speaker is never substituted for an unavailable one.

Only the host opens AirPlay connections. Each extra speaker has its own session
and bounded queue. All sessions share the mixer's frame clock. Network setup,
timeouts, and teardown of one extra speaker must not block another output.
An extra speaker that fails to connect or falls behind is deselected.

### Clock and audio on a listening connection

Ordinary JSON state lines continue. Only a registered listener can also get
the following newline-delimited JSON objects. They are not state updates.
All times are integer microseconds on monotonic clocks, never wall time.

* Send type 2 `clock <t1>` with a nonnegative integer send time. The host
  replies promptly with `{"clock":t1,"t2":hostRead,"t3":hostSend}`. This probe
  does not count toward `acks`. On receipt at t4, estimate host minus listener
  time as `((t2 - t1) + (t3 - t4)) / 2`. Recheck periodically, prefer samples
  with short round trips and discard stale or implausible replies.
* Audio lines have `{"stream":1,"frame":0,"at":12345678,"pcm":"…"}`. Each
  carries exactly 352 frames at 44100 Hz as standard Base64 of 1408 bytes
  (signed 16-bit little-endian stereo, left first). `stream` is a positive
  integer identifying a run, `frame` its nonnegative first sample frame index.
  A late join may start at any index. `at` is the host time the **first frame
  should be heard** at the local speakers, including latency and current speaker
  alignment. Do not add the HomePod delay a second time. Use the main stereo
  mix before rear processing. Never send calibration sounds.
* `{"flush":true}` discards all pending audio immediately. Send it on deselection,
  suspension and stream end. A new stream, disconnect, loss of clock sync or
  an invalid timeline must also silence stale audio. Start again only with
  current data. Never play queued packets in a burst to catch up.
* Bound every output queue. A late packet may be dropped. Fill missing time
  with silence and align the next packet using its own timestamp. Neither
  network I/O nor a receiver's clock may block the host's audio thread.

## Optional primary outputs (2026-12-28)

* A supporting host reports `"targets":{"speaker":true,"pod":true}` in
  ordinary state, including while off and connecting. Both values must be
  booleans. Missing or malformed means the feature is unavailable. Keep the
  legacy controls and do not guess, send a command or simulate a choice with
  volume zero. The two flags are independent of the device IDs selected by
  `output` and `pod`, and of `receivers`.
* The type 2 command `targets <speaker> <pod>` sets both flags atomically.
  Each argument is exactly `0` or `1`. Use the ordinary host controls and
  acknowledgement rules as for `mute`. A registered listener cannot send this
  command. Reject bad arguments with `bad_value`. Reject changes during
  calibration with `not_allowed`. A duplicate selection is a no-op.
  This command does not start playback, switch sources or change volume,
  mute, link, device IDs or the set of selected TCP receivers.
* Keep the host's primary selection through stop, reconnect and source
  changes. See the restart rules above for hosts with local persistence.
  Let a user select before starting and while playing.
  Apply the new selection before acknowledging. When reconnecting audio is
  needed, keep the source connected, show `connecting` and do not replay old
  buffers. Do not open, retry or wait for a deselected output. Never substitute
  an unchecked speaker if a selected one is missing.
* `targets 0 1` means HomePod only among the primary outputs. `targets 1 0`
  uses just the host speaker. `targets 0 0` allows TCP receivers alone. With
  nothing selected, keep the session silent and let the user choose an output.
  A host may keep ingesting fresh samples. It must not route them to an
  unselected device. `phase` describes the session, not a count of speakers.
* An HTTP remote may also receive `activeReceivers`, the number of selected
  TCP speakers. This is a display hint only. Do not expose registration IDs
  or grant the browser permission to add listeners.
* Show the selection independently from availability and mute. When fewer
  than two primary outputs are selected, `err` is null. Never claim pair
  synchronization in that case. Leave deselected outputs out of linked volume
  changes. Calibration requires both primary outputs.
