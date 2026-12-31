import Foundation

/// The phone has one volume, the computer has two: its own speakers and the HomePod. One slider moves both and keeps the balance between them.
struct MasterVolume: Equatable {
    /// 0 to 100, as the computer counts
    private(set) var speaker = 25.0, pod = 30.0
    /// How the two stood to each other when they could last be told apart: at zero there is no balance left to see
    private var balance = (speaker: 25.0 / 30, pod: 1.0)
    /// The computer's speakers don't get louder than this from here, unless they already are. Volume buttons are pressed blindly.
    static let limit = 40.0

    /// 0 to 1, as the phone counts: the louder of the two
    var level: Double { max(speaker, pod) / 100 }

    /// The computer reports
    mutating func take(speaker s: Double?, pod p: Double?) {
        speaker = s ?? speaker; pod = p ?? pod; let top = max(speaker, pod); if top >= 1 { balance = (speaker / top, pod / top) }
    }

    /// The phone wants `v`, 0 to 1. Returns the commands for the computer.
    mutating func set(_ v: Double) -> [String] {
        let top = min(1, max(0, v)) * 100, cap = max(Self.limit, speaker), old = self
        speaker = min(cap, (balance.speaker * top).rounded()); pod = (balance.pod * top).rounded()
        return (speaker == old.speaker ? [] : ["speaker \(Int(speaker))"]) + (pod == old.pod ? [] : ["podvol \(Int(pod))"])
    }

    static func == (a: Self, b: Self) -> Bool { a.speaker == b.speaker && a.pod == b.pod }
}
