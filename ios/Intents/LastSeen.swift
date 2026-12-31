import Foundation

/// What the computer said last. Widgets draw this, because they cannot stay connected.
struct LastSeen: Codable, Equatable {
    /// Which computer it was: what one of them plays says nothing about another
    var computer = ""
    var title = "", artist = "", playing = false, hasPlayer = true
    /// The session is running, and whether both primary speakers were measured in sync.
    var both = false, inSync = false
    var paired: Bool?
    var at = Date.distantPast
    /// The last try to reach it went wrong
    var missed = false

    init() {}
    init(_ s: HostState, on c: SharedStore.Computer, inSync: Bool? = nil) {
        computer = c.id; title = s.media?.title ?? ""; artist = s.media?.artist ?? ""; playing = s.media?.playing ?? false; hasPlayer = s.hasPlayer; both = s.phase != .off; at = Date()
        paired = s.targets?.both
        self.inSync = paired != false && (inSync ?? (s.phase == .on && (s.err.map { abs($0) < Osc.Slip.lockedMs } ?? false)))
    }

    /// Old news is not shown as if it were true
    static let age: TimeInterval = 20 * 60
    /// The one control that shows a state, in Control Center
    static let control = "both"
    var goodUntil: Date { at.addingTimeInterval(Self.age) }
    func fresh(for c: SharedStore.Computer?, at now: Date = Date()) -> Bool { !missed && c?.id == computer && now < goodUntil && now >= at.addingTimeInterval(-60) }
    func same(as o: LastSeen) -> Bool { var a = self; a.at = o.at; return a == o }

    static func load() -> LastSeen { SharedStore.defaults.data(forKey: "lastSeen").flatMap { try? JSONDecoder().decode(LastSeen.self, from: $0) } ?? LastSeen() }
    func save() { SharedStore.defaults.set(try? JSONEncoder().encode(self), forKey: "lastSeen") }
    /// Nobody answered: from now on nothing that was seen before counts
    static func miss(_ c: SharedStore.Computer) { var l = LastSeen(); l.computer = c.id; l.missed = true; l.at = Date(); l.save() }
    /// Somebody has just been there, with or without success. Going again would only take time
    func justLooked(at c: SharedStore.Computer?) -> Bool { c?.id == computer && (0...60).contains(Date().timeIntervalSince(at)) }
}
