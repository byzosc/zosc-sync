import Foundation
import CryptoKit
import os

/// Only handed to the local panel. A stale value can never select a new registration.
public struct RecallSpeaker: Equatable, Identifiable {
    public let id: String, name: String, level: Int
    fileprivate let session: UUID
}

/// 一条会话混音。start 是这一帧在 AirPlay 时间线上的起点，heard 是本地扬声器出声时刻。
struct SpeakerBlock {
    let frame: Int64, start: Int64, heard: Int64, latency: Int
    let pcm: [Int16]
    func line(stream: Int, volume: Int) -> Data {
        let samples = volume == 100 ? pcm : pcm.map { Int16(Int($0) * volume / 100) }
        let payload = samples.withUnsafeBytes { Data($0).base64EncodedString() }
        return Data("{\"stream\":\(stream),\"frame\":\(frame),\"at\":\(heard / 1000),\"pcm\":\"\(payload)\"}\n".utf8)
    }
}

/// 主机自己的窗口和获准的音源使用同一份选择。混音线程只投递，绝不等待网络。
final class SpeakerGroup {
    typealias Deliver = (Data) -> Void
    private final class Entry {
        weak var identity: NetSource?
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let name: String, pod: Pod?, guest: ObjectIdentifier?, deliver: Deliver?
        var selected = false, volume = 30, air: ExtraAir?, sent = false
        init(_ name: String, pod: Pod? = nil, guest: ObjectIdentifier? = nil, deliver: Deliver? = nil) {
            self.name = name; self.pod = pod; self.guest = guest; self.deliver = deliver
        }
        func flush() {
            if sent { deliver?(Data("{\"flush\":true}\n".utf8)); sent = false }
            air?.cancel(); air = nil
        }
    }
    private let queue = DispatchQueue(label: "oscsync.speakers", qos: .userInitiated)
    private let room = DispatchSemaphore(value: 6)
    private var rows = [Entry]()
    // Only schedule a refresh here. Building a report re-enters this queue.
    var refreshPanels: () -> Void = {}
    private let preferences: UserDefaults?
    private var session = UUID()
    private static let key = "host.roomLevels"
    init(settings: UserDefaults? = nil) { preferences = settings }
    private static func tag(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func rememberKey(_ row: Entry) -> String? {
        guard let preferences, let identity = row.identity, identity.alive,
              let trust = preferences.dictionary(forKey: "host.trust") as? [String: String],
              trust[identity.id] != nil, !identity.id.isEmpty,
              !rows.contains(where: { $0 !== row && $0.identity?.id == identity.id && $0.identity?.alive == true })
        else { return nil }
        if let source, !source.alive || trust[source.id] == nil || source.id == identity.id { return nil }
        return (source.map { Self.tag($0.id) } ?? "local") + "." + Self.tag(identity.id)
    }
    private var levels: [String: Int] {
        preferences?.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
    }
    private func remember(_ row: Entry) {
        guard let key = rememberKey(row) else { return }
        var saved = levels
        let value = row.selected && row.volume > 0 ? row.volume : nil
        guard saved[key] != value else { return }
        saved[key] = value
        preferences?.set(saved, forKey: Self.key)
    }
    private func suggestions() -> [RecallSpeaker] {
        guard engine != nil else { return [] }
        let saved = levels
        guard !saved.isEmpty else { return [] }
        return rows.compactMap { row in
            guard !row.selected, let key = rememberKey(row),
                  let level = saved[key], (1...100).contains(level) else { return nil }
            return RecallSpeaker(id: row.id, name: row.name, level: level, session: session)
        }
    }
    var available: [RecallSpeaker] { queue.sync { suggestions() } }
    func confirm(_ preview: [RecallSpeaker]) -> Int {
        queue.sync {
            let matches = suggestions().filter { preview.contains($0) }
            for item in matches {
                guard let row = rows.first(where: { $0.id == item.id }) else { continue }
                row.volume = item.level
                row.selected = true
            }
            update()
            return matches.count
        }
    }
    private var source: NetSource?
    private var layoutOwner: String?, layoutEpoch: String?
    private var stream = 0, suspended = true
    private weak var engine: Engine?
    private func update() {
        engine?.extraAir = rows.contains { $0.selected && $0.pod != nil }
        engine?.hasListeners = rows.contains { $0.selected }
    }
    func discover(_ devices: [Pod], primary: Pod?) {
        queue.sync {
            func same(_ a: Pod, _ b: Pod) -> Bool {
                if let endpoint = a.endpoint { return endpoint == b.endpoint || a.name == b.name }
                return !a.host.isEmpty && a.host == b.host && a.port == b.port
            }
            var next = rows.filter { $0.pod == nil }
            for d in devices where d.isHomePod && !d.name.isEmpty {
                if let primary, same(d, primary) { continue }
                guard !next.contains(where: { $0.pod.map { same(d, $0) } == true }) else { continue }
                next.append(rows.first { $0.pod == d } ?? Entry(d.name, pod: d))
            }
            for row in rows where !next.contains(where: { $0 === row }) { row.flush() }
            let changed = !rows.elementsEqual(next, by: { $0 === $1 })
            rows = next; update()
            if changed { refreshPanels() }
        }
    }
    func listen(_ guest: NetSource, deliver: @escaping Deliver) -> Fault? {
        queue.sync {
            guard guest.rate == 0, !guest.id.isEmpty, guest.alive else { return Fault("not_allowed", "listen") }
            let key = ObjectIdentifier(guest)
            if !rows.contains(where: { $0.guest == key }) {
                let entry = Entry(guest.name, guest: key, deliver: deliver)
                entry.identity = guest
                rows.append(entry)
                refreshPanels()
            }
            return nil
        }
    }
    func leave(_ guest: NetSource) {
        queue.sync {
            let count = rows.count
            rows.removeAll { $0.guest == ObjectIdentifier(guest) }
            if rows.count != count { refreshPanels() }
            if source === guest { reset() }
            update()
        }
    }
    var hasGuests: Bool { queue.sync { rows.contains { $0.guest != nil } } }
    func listening(_ guest: NetSource) -> Bool {
        queue.sync { rows.contains { $0.guest == ObjectIdentifier(guest) } }
    }
    private func allowed(_ peer: NetSource?) -> Bool {
        guard let peer else { return true }
        guard peer.alive, let source, source.alive, !source.id.isEmpty,
              !rows.contains(where: { $0.guest == ObjectIdentifier(peer) }) else { return false }
        return peer === source || (peer.rate == 0 && peer.id == source.id)
    }
    func fields(for peer: NetSource?) -> [String: Any] {
        queue.sync {
            let list: [[String: Any]] = rows.map { ["id": $0.id, "name": $0.name, "on": $0.selected, "volume": $0.volume] }
            var result: [String: Any] = ["receivers": list, "canRoute": allowed(peer)]
            if let peer, let row = rows.first(where: { $0.guest == ObjectIdentifier(peer) }) { result["listener"] = row.id }
            else if let peer, peer.alive, peer.id == layoutOwner,
                    peer.rate == 0 || peer === source, let layoutEpoch {
                result["layoutEpoch"] = layoutEpoch
            }
            return result
        }
    }
    func change(_ command: String, from peer: NetSource?) -> Fault? {
        queue.sync {
            guard allowed(peer) else { return Fault("not_allowed", "receiver") }
            let a = command.components(separatedBy: " ")
            guard a.count == 3, (8...32).contains(a[1].utf8.count),
                  a[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let v = Int(a[2]), String(v) == a[2], a[0] == "receiver" ? (0...1).contains(v) :
                    a[0] == "rvol" && (0...100).contains(v) else { return Fault("bad_value", "receiver") }
            guard let row = rows.first(where: { $0.id == a[1] }) else { return Fault("not_found", "receiver") }
            if a[0] == "rvol" { row.volume = v }
            else { row.selected = v == 1; if !row.selected { row.flush() }; update() }
            if row.selected || a[0] == "receiver" { remember(row) }
            return nil
        }
    }
    func begin(_ peer: NetSource?) {
        queue.sync {
            session = UUID()
            source = peer
            guard let peer, peer.alive, !peer.id.isEmpty else {
                layoutOwner = nil; layoutEpoch = nil
                return
            }
            if layoutOwner != peer.id {
                layoutOwner = peer.id
                layoutEpoch = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            }
        }
    }
    func forget(_ id: String) {
        queue.sync {
            if layoutOwner == id { layoutOwner = nil; layoutEpoch = nil }
            let tag = Self.tag(id), saved = levels
            let keep = saved.filter { !$0.key.hasPrefix(tag + ".") && !$0.key.hasSuffix("." + tag) }
            if keep.count != saved.count { preferences?.set(keep, forKey: Self.key) }
        }
    }
    func attach(_ mixer: Engine) {
        queue.sync {
            session = UUID()
            rows.forEach { $0.flush() }
            engine = mixer; stream += 1; suspended = true; update()
        }
    }
    private func reset() {
        source = nil; engine = nil; suspended = true
        for row in rows { row.flush(); row.selected = false }
    }
    func end(clear: Bool) {
        queue.sync {
            if clear { reset() }
            else { engine = nil; rows.forEach { $0.flush() }; suspended = true }
        }
    }
    func post(_ block: SpeakerBlock?, by mixer: Engine) {
        guard room.wait(timeout: .now()) == .success else { return }
        queue.async { [weak self, weak mixer, room] in
            defer { room.signal() }
            guard let self, let mixer, self.engine === mixer else { return }
            guard let block else {
                if !self.suspended { self.suspended = true; self.rows.forEach { $0.flush() } }
                return
            }
            guard block.heard > Clock.nanos() else { return }
            if self.suspended { self.suspended = false; self.stream += 1 }
            for row in self.rows where row.selected {
                if let pod = row.pod {
                    if row.air == nil {
                        let air = ExtraAir()
                        row.air = air
                        air.open(pod, latency: block.latency) { [weak self, weak row, weak air] in
                            self?.queue.async { [weak self, weak row, weak air] in
                                guard let row, let air, row.air === air else { return }
                                row.selected = false; row.flush(); self?.update()
                            }
                        }
                    }
                    row.air?.offer(block, volume: row.volume)
                } else {
                    row.sent = true; row.deliver?(block.line(stream: self.stream, volume: row.volume))
                }
            }
        }
    }
}
