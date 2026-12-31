import SwiftUI

/// The computer writes in its own language. Words in another one than this app's are worse than our own general ones, so those come out as nil.
func readable(_ s: String) -> String? {
    if s.isEmpty { return nil }
    let chinese = s.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }, reads = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    return chinese == reads ? s : nil
}

/// First what happened, then what will happen by itself or what to do. HostKeeper only says which case it is. The same words as on the other systems: design/words.md.
extension Trouble {
    var title: String {
        switch self {
        case .offline: String(localized: "No network")
        case .denied: String(localized: "The local network is blocked")
        case .searching: String(localized: "Looking for the computer")
        case .notFound(let h): h.map { String(localized: "“\($0)” isn’t there") } ?? String(localized: "No computer found")
        case .connecting(let h): String(localized: "Connecting to “\(h)”")
        case .notRunning(let h): String(localized: "ZoscSync isn’t open on “\(h)”")
        case .unreachable(let h): String(localized: "Can’t reach “\(h)”")
        case .turnedAway(let h): String(localized: "“\(h)” turned this device away")
        // A computer that asks about us always says the number
        case .waiting(_, nil, .queue): String(localized: "The computer is asking about another device")
        case .waiting(_, nil, .locked): String(localized: "The computer is locked")
        case .waiting(_, nil, .fullScreen): String(localized: "Something fills the computer’s screen")
        case .waiting(_, nil, nil): String(localized: "The computer will ask in a moment")
        case .waiting: String(localized: "Click Allow on the computer")
        case .notAllowed(_, .refused): String(localized: "Someone clicked Don’t allow")
        case .notAllowed(_, .many): String(localized: "The computer has stopped asking")
        case .notAllowed(_, .closed): String(localized: "The computer takes no new devices")
        case .notAllowed: String(localized: "Nobody clicked Allow")
        case .ended(.replaced, _): String(localized: "Another device took over")
        case .ended(.failed, _): String(localized: "The computer couldn’t play")
        case .ended(.turnedOff, _): String(localized: "The computer hung up")
        case .hostTooOld(let h): String(localized: "ZoscSync on “\(h)” is too old")
        case .appTooOld: String(localized: "This app is too old")
        case .lost(let h): String(localized: "Lost “\(h)”")
        }
    }

    var detail: String {
        switch self {
        case .offline: String(localized: "The search goes on once you are online")
        case .denied: String(localized: "Turn on Local Network for ZoscSync in Settings, then come back")
        case .searching: String(localized: "Open ZoscSync on the computer, on the same Wi-Fi")
        case .notFound(nil): String(localized: "Is ZoscSync open on it? Are both on the same Wi-Fi?")
        case .notFound, .lost: String(localized: "It may be asleep, or on another network. It reconnects by itself when it’s back")
        case .unreachable: String(localized: "It may be asleep, without ZoscSync open, or on another network")
        case .turnedAway: String(localized: "Both have to be on your home network, or both on Tailscale")
        case .connecting: " "
        case .notRunning: String(localized: "Open it there and this connects by itself")
        case .waiting(_, nil, .queue): String(localized: "One moment, this one is next")
        case .waiting(_, nil, .locked): String(localized: "Unlock it, and it asks about this device")
        case .waiting(_, nil, .fullScreen): String(localized: "It asks about this device as soon as that is over")
        case .waiting(_, nil, nil): String(localized: "When it does, click Allow there")
        case .waiting: String(localized: "It shows the same number. It asks only once")
        case .notAllowed(_, .refused): String(localized: "Wait a minute, ask again, and click Allow there")
        case .notAllowed(_, .expired): String(localized: "Go to the computer, then ask again")
        case .notAllowed(_, .many): String(localized: "It asked too often without an answer. Wait ten minutes, then ask again")
        case .notAllowed(_, .closed): String(localized: "Turn on “Ask me about new devices” in ZoscSync on the computer")
        case .notAllowed(let say, nil): readable(say) ?? String(localized: "Someone has to click it there. If it doesn’t ask, wait a minute")
        case .ended(let why, let say): readable(say) ?? (why == .replaced ? String(localized: "One device plays at a time") : String(localized: "Connect again whenever you like"))
        case .hostTooOld: String(localized: "Update it there, then try again")
        case .appTooOld: String(localized: "Get the new version from the App Store")
        }
    }
}

extension Trouble {
    /// The same, with a nicer name for the computer
    func calling(_ old: String, _ new: String) -> Trouble {
        func n(_ h: String) -> String { h == old ? new : h }
        switch self {
        case .notFound(let h): return .notFound(host: h.map(n))
        case .connecting(let h): return .connecting(host: n(h))
        case .notRunning(let h): return .notRunning(host: n(h))
        case .unreachable(let h): return .unreachable(host: n(h))
        case .turnedAway(let h): return .turnedAway(host: n(h))
        case .hostTooOld(let h): return .hostTooOld(host: n(h))
        case .lost(let h): return .lost(host: n(h))
        default: return self
        }
    }
}

extension SendStatus.Reason {
    /// Shown in the app, and by iOS in an alert when the extension ends by itself
    func words(on computer: String, saying message: String) -> String {
        switch self {
        case .noComputer: String(localized: "Open ZoscSync first and pick a computer")
        case .checkOutputs: String(localized: "Check the selected speakers in ZoscSync before starting")
        case .notAllowed: String(localized: "The computer didn’t let this device in")
        case .replaced: String(localized: "Another device took over")
        case .turnedOff: readable(message) ?? String(localized: "The computer stopped playing")
        case .hostFailed: readable(message) ?? String(localized: "The computer couldn’t play the sound")
        case .tooOld: String(localized: "The computer and this device have different versions of ZoscSync. Update both")
        case .quiet: String(localized: "There was nothing to hear for a long time, so it stopped")
        case .unreachable: String(localized: "Can’t reach “\(computer)” any more")
        case .denied: String(localized: "Turn on Local Network for ZoscSync in Settings")
        case .ended: String(localized: "Stopped. iOS also stops it when the screen locks")
        }
    }
}
extension SendStatus { var explanation: String { reason?.words(on: computer, saying: message) ?? "" } }
