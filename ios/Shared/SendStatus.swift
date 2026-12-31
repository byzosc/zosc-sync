import Foundation

/// How the sending of the phone's sound is going. The broadcast extension writes it, the app reads it.
struct SendStatus: Codable, Equatable {
    enum Phase: String, Codable { case idle, connecting, waiting, on, failed }
    enum Reason: String, Codable {
        case noComputer, notAllowed, replaced, turnedOff, hostFailed, tooOld, quiet, unreachable, denied, ended, checkOutputs
        /// Something is wrong and wants looking after. The others just happened, and nobody has to do anything.
        var bad: Bool { switch self { case .replaced, .turnedOff, .quiet, .ended: false; default: true } }
    }

    var phase = Phase.idle
    /// Name of the computer
    var computer = ""
    /// The number shown on both screens while someone has to click Allow
    var code: String?
    /// Or why nobody has been asked yet: Trouble.Hold
    var hold: String?
    var reason: Reason?
    /// Live registration IDs only. The controller looks up names in its current roster.
    var missedSpeakers: [String]?
    /// The host's own words, in the host's language
    var message = ""
    /// 0 to 1, and for how long there has been nothing to hear
    var peak: Float = 0, quietFor: Double = 0
    var updated = Date()

    /// The extension writes at least every two seconds. If it stopped doing that, iOS has ended it.
    var alive: Bool { phase != .idle && phase != .failed && age < 6 }
    private var age: TimeInterval { Date().timeIntervalSince(updated) }

    /// Why it stopped, for as long as that is news. An extension that iOS took away can't say so itself.
    var stopped: Reason? { age > 10 * 60 || phase == .idle || alive ? nil : phase == .failed ? reason : .ended }

    static let changed = "com.zosc.oscsync.sending" as CFString, stop = "com.zosc.oscsync.stop" as CFString

    static func load() -> SendStatus { SharedStore.defaults.data(forKey: "sending").flatMap { try? JSONDecoder().decode(SendStatus.self, from: $0) } ?? SendStatus() }
    func save() { SharedStore.defaults.set(try? JSONEncoder().encode(self), forKey: "sending"); Signal.post(Self.changed) }
}

/// A tap on the shoulder between processes. It carries no data.
final class Signal {
    private let name: CFString, action: () -> Void

    init(_ name: CFString, _ action: @escaping () -> Void) {
        self.name = name; self.action = action
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), { _, me, _, _, _ in
            guard let me else { return }; let s = Unmanaged<Signal>.fromOpaque(me).takeUnretainedValue(); DispatchQueue.main.async { s.action() }
        }, name, nil, .deliverImmediately)
    }
    deinit { CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), CFNotificationName(name), nil) }

    static func post(_ name: CFString) { CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name), nil, nil, true) }
}
