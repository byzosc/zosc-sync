import Foundation

/// A stopped broadcast or a foreground selection can offer a group for the next broadcast.
/// No display names, source device identifier or audio are copied into the App Group.
struct BroadcastGroup: Codable, Equatable {
    let token: UUID
    let host: String
    private(set) var epoch: String?
    private(set) var levels: [String: Int]

    private static let saved = "broadcast.lastGroup"
    private static let visible = "broadcast.shownGroup"
    private struct Offer: Codable {
        let group: BroadcastGroup
        let shown: Date
        var foregroundEdit: Bool?
    }
    private static var store: UserDefaults { SharedStore.defaults }
    private static var last: Self? {
        get { store.data(forKey: saved).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
        set {
            withdraw()
            if let newValue, !newValue.levels.isEmpty {
                store.set(try? JSONEncoder().encode(newValue), forKey: saved)
            } else if store.data(forKey: saved) != nil { store.removeObject(forKey: saved) }
        }
    }
    private static var offer: Offer? {
        store.data(forKey: visible).flatMap { try? JSONDecoder().decode(Offer.self, from: $0) }
    }

    static func withdraw() {
        if store.data(forKey: visible) != nil { store.removeObject(forKey: visible) }
    }
    static func forget() { last = nil }

    /// Only a clean stop may save a group. Never infer it from the phone's name or the last UI value.
    static func remember(_ live: HostKeeper.Snapshot) {
        guard live.online, let s = live.state, s.phase == .on, !s.bye, s.canRoute,
              !s.awaitingCommand, !s.targetsPending, s.targets != nil, s.acks != nil, s.errorCode == nil, s.error == nil,
              let host = s.hostId, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let epoch = s.layoutEpoch, let rows = s.receivers else { forget(); return }
        var levels: [String: Int] = [:]
        for row in rows where row.on { levels[row.id] = row.volume }
        last = Self(token: UUID(), host: host, epoch: epoch, levels: levels)
    }

    static func remove(_ id: String) {
        guard var previous = last, previous.levels.removeValue(forKey: id) != nil else { return }
        last = previous
    }

    static func canChoose(_ s: HostState) -> Bool {
        s.idleController && s.phase == .off && !s.canRoute && !s.bye && s.targets != nil &&
            s.acks != nil && s.receivers != nil && s.calibration != "running" &&
            s.hostId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Edited choices only live in the open panel. The extension sees a short-lived
    /// offer, never an edited group in the durable record of a previous stop.
    struct Draft {
        private var edited: BroadcastGroup?
        private var offered = false

        mutating func close() {
            edited = nil
            pause()
        }

        mutating func pause() {
            offered = false
            withdraw()
        }

        mutating func choose(_ s: HostState, id: String, level: Int?) {
            guard canChoose(s), !s.targetsPending, let host = s.hostId,
                  s.receivers?.contains(where: { $0.id == id && !$0.on }) == true,
                  level.map({ (0...100).contains($0) }) ?? true else { return }
            let rows = preview(s)
            var levels = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.volume) })
            levels[id] = level
            forget()
            offered = false
            edited = levels.isEmpty ? nil : BroadcastGroup(token: UUID(), host: host, epoch: s.layoutEpoch, levels: levels)
        }

        mutating func preview(_ s: HostState, now: Date = Date()) -> [HostState.Receiver] {
            guard var group = edited else { return BroadcastGroup.preview(s, now: now) }
            // A polling panel must not publish the same choice again after the
            // extension consumes it or another process withdraws permission.
            if offered && offer?.group != group { edited = nil; offered = false; return [] }
            guard canChoose(s), s.hostId == group.host, s.layoutEpoch == group.epoch else {
                close(); return []
            }
            let rows = group.prune(s.receivers ?? [])
            guard !rows.isEmpty else { close(); return [] }
            edited = group
            offered = !s.awaitingCommand && !s.targetsPending
            if offered { group.present(now, foregroundEdit: true) } else { withdraw() }
            return rows
        }
    }

    private mutating func prune(_ rows: [HostState.Receiver]) -> [HostState.Receiver] {
        let selected = rows.compactMap { row -> HostState.Receiver? in
            guard !row.on, let v = levels[row.id] else { return nil }
            return .init(id: row.id, name: row.name, on: false, volume: v)
        }
        levels = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0.volume) })
        return selected
    }

    /// Called by the foreground panel. Once a registration disappears, a namesake cannot replace it.
    static func preview(_ s: HostState, now: Date = Date()) -> [HostState.Receiver] {
        guard var group = last else { return [] }
        guard s.phase == .off, !s.bye, s.hostId == group.host, group.epoch != nil, s.layoutEpoch == group.epoch,
              let rows = s.receivers else { forget(); return [] }
        let previous = group.levels.count
        let preview = group.prune(rows)
        if preview.count != previous { last = group }
        guard !preview.isEmpty else { return [] }
        guard !s.awaitingCommand, !s.targetsPending, s.acks != nil, s.targets != nil,
              s.calibration != "running" else { withdraw(); return [] }
        group.present(now, foregroundEdit: false)
        return preview
    }

    private func present(_ now: Date, foregroundEdit: Bool) {
        // The ordinary sending-status poll refreshes this while the panel is visible.
        // Even a killed app cannot leave a permanent offer behind for Control Center.
        if let prior = Self.offer, prior.group == self, prior.foregroundEdit == foregroundEdit,
           (0..<6).contains(now.timeIntervalSince(prior.shown)) { return }
        let shown = Offer(group: self, shown: now, foregroundEdit: foregroundEdit)
        Self.store.set(try? JSONEncoder().encode(shown), forKey: Self.visible)
    }

    /// Only called on a new, system-confirmed broadcast. Retries must never consume a suggestion.
    static func takeForStart(_ computer: SharedStore.Computer, now: Date = Date()) -> Self? {
        defer { forget() }
        guard let offer, !offer.group.levels.isEmpty,
              (0..<15).contains(now.timeIntervalSince(offer.shown)),
              computer.letIn == true, (computer.key ?? computer.verifiedHostID) == offer.group.host else { return nil }
        if offer.foregroundEdit == true { return last == nil ? offer.group : nil }
        return offer.group.epoch != nil && last == offer.group ? offer.group : nil
    }

    /// Run on the new source socket. Send one instruction at a time and wait for the
    /// real level before selecting. A rejected level must not turn a loud speaker on.
    struct Replay {
        enum Step: Equatable { case wait, send(String), done }
        private var group: BroadcastGroup
        private let requested: Set<String>
        private var pending: (id: String, ack: Int, settingVolume: Bool)?
        init(_ group: BroadcastGroup) { self.group = group; requested = Set(group.levels.keys) }

        func missed(in s: HostState) -> [String]? {
            let active = (s.receivers ?? []).filter(\.on).map(\.id)
            let missing = requested.subtracting(active)
            return missing.isEmpty ? nil : missing.sorted()
        }

        /// Keep removals even if this update was superseded by a command reply.
        mutating func observe(_ s: HostState) {
            guard s.phase == .on, let rows = s.receivers else { return }
            let live = Set(rows.map(\.id))
            group.levels = group.levels.filter { live.contains($0.key) }
        }

        mutating func next(_ s: HostState) -> Step {
            guard !s.bye, s.hostId == group.host, s.canRoute, let epoch = s.layoutEpoch,
                  group.epoch == nil || epoch == group.epoch,
                  let rows = s.receivers, let ack = s.acks, !s.targetsPending, s.targets != nil,
                  s.calibration != "running" else { return .done }
            // A first explicit choice has no prior epoch. Pin the first admitted
            // source epoch and reject any rotation, even while waiting for volume.
            group.epoch = epoch
            observe(s)
            if s.phase == .connecting || s.awaitingCommand { return .wait }
            guard s.phase == .on else { return .done }
            if let p = pending {
                pending = nil
                guard ack > p.ack else { return .done }
                if !p.settingVolume || s.errorCode != nil || s.error != nil ||
                    rows.first(where: { $0.id == p.id })?.volume != group.levels[p.id] {
                    group.levels.removeValue(forKey: p.id)
                }
            }
            for row in rows {
                guard let v = group.levels[row.id], (0...100).contains(v) else { continue }
                guard !row.on else { group.levels.removeValue(forKey: row.id); continue }
                let setVolume = row.volume != v
                pending = (row.id, ack, setVolume)
                return .send(setVolume ? "rvol \(row.id) \(v)" : "receiver \(row.id) 1")
            }
            return .done
        }
    }
}
