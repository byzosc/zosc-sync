#if DEBUG
import SwiftUI
import WidgetKit

/// Debug builds only: shows one screen in one state, without a computer. tools/shots.sh photographs them all.
enum Scenes {
    static let wanted = ProcessInfo.processInfo.environment["OSCSYNC_SHOW"]
    /// Which page to open on top: settings, address or align
    static let sheet = ProcessInfo.processInfo.environment["OSCSYNC_SHEET"]

    private static var pc: String { String(localized: "Study PC") }

    private static func host(_ name: String, _ os: String) -> HostFinder.Host { .init(name: name, endpoint: .hostPort(host: "127.0.0.1", port: 9), key: name, version: 2, os: os) }

    static var state: HostState {
        var s = HostState(); s.phase = .on; s.err = 0.3; s.podVolume = 58; s.speakerVolume = 32; s.mute = false; s.linked = true; s.offset = 262; s.offsetAuto = 250; s.latency = 22050; s.acks = 0; s.played = true; s.hasPlayer = true
        s.media = .init(app: "", title: String(localized: "Two Waves"), artist: String(localized: "Demo Orchestra"), playing: true)
        s.outputs = [.init(id: "a", name: String(localized: "Desk speakers"), on: true), .init(id: "b", name: String(localized: "Headphones"), on: false)]
        s.pods = [.init(id: "p", name: String(localized: "Living room"), on: true), .init(id: "q", name: String(localized: "Bedroom"), on: false)]
        return s
    }

    /// The connection, how sending the phone's sound is going, and whether the speakers are in sync
    static func make(_ name: String) -> (HostKeeper.Snapshot, SendStatus, Remote.Mood) {
        var mood = Remote.Mood.inSync
        var k = HostKeeper.Snapshot(), send = SendStatus(); k.name = pc; k.hosts = [host(pc, "windows")]; send.computer = pc
        func trouble(_ t: Trouble) { k.trouble = t }
        /// One that isn't on the network is not in the list
        func gone(_ s: inout HostState) { s.pod = s.pods?.first?.name; s.pods?.removeFirst() }
        func on(_ change: (inout HostState) -> Void = { _ in }) { var s = state; change(&s); k.online = true; k.state = s }
        switch name {
        case "searching": k.name = ""; k.hosts = []; trouble(.searching)
        case "notfound": k.name = ""; k.hosts = []; trouble(.notFound(host: nil))
        case "gone": k.hosts = []; trouble(.notFound(host: pc))
        case "denied": k.hosts = []; trouble(.denied)
        case "offline": k.hosts = []; trouble(.offline)
        case "notrunning": trouble(.notRunning(host: pc))
        case "unreachable": trouble(.unreachable(host: pc))
        case "turnedaway": trouble(.turnedAway(host: pc))
        case "waiting": trouble(.waiting(say: "", code: "0427"))
        case "queue": trouble(.waiting(say: "", code: nil, why: .queue))
        case "locked": trouble(.waiting(say: "", code: nil, why: .locked))
        case "fullscreen": trouble(.waiting(say: "", code: nil, why: .fullScreen))
        case "notallowed": trouble(.notAllowed(say: "", why: .expired))
        case "refused": trouble(.notAllowed(say: "", why: .refused))
        case "many": trouble(.notAllowed(say: "", why: .many))
        case "closed": trouble(.notAllowed(say: "", why: .closed))
        case "otherthere": k.name = pc; k.hosts = [host(String(localized: "Studio Mac"), "mac")]; trouble(.searching)
        case "replaced": trouble(.ended(why: .replaced, say: ""))
        case "turnedoff": trouble(.ended(why: .turnedOff, say: ""))
        case "hosttooold": trouble(.hostTooOld(host: pc))
        case "apptooold": trouble(.appTooOld)
        case "pick": k.hosts = [host(pc, "windows"), host(String(localized: "Studio Mac"), "mac")]; k.name = ""; trouble(.searching)
        case "stale": on(); k.online = false; trouble(.lost(host: pc))
        case "lost": trouble(.lost(host: pc))
        case "aligning": mood = .apart; on { $0.err = 4 }
        case "connecting": mood = .apart; on { $0.phase = .connecting }
        case "slow": mood = .apart; on { $0.phase = .connecting }
        case "missing": mood = .failed; on { $0.phase = .connecting; $0.trouble = "homepod_lost" }
        case "listening": on { $0.calibration = "running" }
        // The same in its first seconds, when it may still be over in a moment: before anything has been heard, and after
        case "seeking": mood = .apart; on { $0.phase = .connecting; $0.trouble = "homepod_missing"; $0.played = false; gone(&$0) }
        case "noanswer": mood = .apart; on { $0.phase = .connecting; $0.trouble = "homepod_lost"; $0.played = false }
        case "hiccup": mood = .apart; on { $0.phase = .connecting; $0.trouble = "homepod_lost"; $0.played = true }
        case "gaveup": mood = .failed; on { $0.phase = .off; $0.trouble = "homepod_missing"; gone(&$0) }
        case "ended": mood = .failed; on { $0.phase = .off; $0.trouble = "homepod_lost"; $0.played = true; $0.ended = String(localized: "Studio Mac"); $0.pods?.removeLast() }
        case "nopods": mood = .failed; on { $0.phase = .off; $0.trouble = "homepod_missing"; $0.pods = []; $0.pod = "" }
        case "homepodrefused": mood = .failed; on { $0.phase = .off; $0.trouble = "homepod_refused"; $0.played = false }
        case "unlinked": on { $0.linked = false }
        case "nospeaker": mood = .failed; on { $0.phase = .connecting; $0.trouble = "speaker_lost" }
        case "nocapture": mood = .failed; on { $0.phase = .off; $0.trouble = "no_capture" }
        case "off": on { $0.phase = .off; $0.media?.playing = false }
        case "old": mood = .apart; on { $0.err = nil; $0.hasPlayer = false; $0.media = nil; $0.outputs = nil; $0.pods = nil; $0.mute = nil; $0.linked = nil; $0.speaker = "Speakers (USB Audio)"; $0.acks = nil }
        case "nothing": on { $0.media = nil }
        case "long": on { $0.media = .init(app: "", title: "A Song With Such a Long Title That It Will Never Fit on One Line of Any Phone, Not Even Two", artist: "The Extraordinarily Verbose Symphony Orchestra and Friends", playing: true); $0.outputs?[0].name = "High Definition Audio Device (Realtek USB 2.0 Audio)"; $0.phase = .connecting }; mood = .failed
        case "muted": on { $0.mute = true; $0.speakerVolume = 62 }
        case "late": mood = .failed; on { $0.phase = .connecting; $0.trouble = "late" }
        case "toast": on()
        case "both": on { $0.targets = .init() }
        case "podonly":
            mood = .apart
            on { $0.targets = .init(speaker: false, pod: true); $0.linked = false; $0.err = nil }
        case "multi":
            on {
                $0.targets = .init()
                $0.canRoute = true
                $0.source = "iPhone"
                $0.receivers = [HostState.Receiver(id: "00000001", name: "Mac · 01", on: true, volume: 30),
                                HostState.Receiver(id: "00000002", name: "Mac · 02", on: false, volume: 45)].compactMap { $0 }
            }
            send.phase = .on; send.peak = 0.42
        case "sending": on { $0.source = "iPhone" }; send.phase = .on; send.peak = 0.42
        case "sendwaiting": on(); send.phase = .waiting; send.code = "0427"
        case "sendquiet": on { $0.source = "iPhone" }; send.phase = .on; send.quietFor = 30
        case "sendstopped": on(); send.phase = .failed; send.reason = .ended
        case "sendfailed": on(); send.phase = .failed; send.reason = .unreachable
        default: on()
        }
        return (k, send, mood)
    }
}

/// All sizes of the widget next to each other, for pictures: OSCSYNC_SHOW=widgets
struct WidgetGallery: View {
    var body: some View {
        let pc = String(localized: "Study PC"), on = Entry(seen: .sample, fresh: true, computer: pc), old = Entry(computer: pc), gone = Entry(seen: Self.missed, computer: pc), none = Entry(), out = Entry(computer: pc, letIn: false)
        ScrollView {
            VStack(spacing: Osc.Space.s12) {
                HStack(spacing: Osc.Space.s12) { face(on, .systemSmall, 158, 158); face(old, .systemSmall, 158, 158) }
                HStack(spacing: Osc.Space.s12) { face(gone, .systemSmall, 158, 158); face(out, .systemSmall, 158, 158) }
                face(on, .systemMedium, 338, 158); face(gone, .systemMedium, 338, 158); face(none, .systemMedium, 338, 158)
                HStack(spacing: Osc.Space.s12) { face(on, .accessoryRectangular, 172, 76); face(on, .accessoryCircular, 76, 76); face(gone, .accessoryCircular, 76, 76) }
            }
            .padding(.vertical, Osc.Space.s24).frame(maxWidth: .infinity)
        }
        .background(Osc.Paint.well)
    }
    private static var missed: LastSeen { var s = LastSeen(); s.missed = true; return s }
    private func face(_ e: Entry, _ f: WidgetFamily, _ w: CGFloat, _ h: CGFloat) -> some View {
        WidgetFace(entry: e, family: f).padding(f == .accessoryCircular ? 0 : Osc.Space.s16).frame(width: w, height: h).background(Osc.Paint.card, in: .rect(cornerRadius: Osc.Radius.card))
    }
}
#endif
