// Compile on a Mac with the app's Apple networking sources and TestSupport/FakeHost.
// No Bonjour, production defaults, audio hardware or system broadcast.
import Foundation
import Network

struct CheckFailed: Error { let label: String }

func check(_ label: String, _ ok: Bool) throws {
    guard ok else { throw CheckFailed(label: label) }
}

func until(_ label: String, seconds: Double = 4, _ ok: () -> Bool) throws {
    let end = Date().addingTimeInterval(seconds)
    while !ok() {
        if Date() >= end { throw CheckFailed(label: label) }
        Thread.sleep(forTimeInterval: 0.012)
    }
}

final class Nearby: HostSearch, PathWatcher {
    var onFound: ([HostFinder.Host]) -> Void = { _ in }
    var onStatus: (HostFinder.Status) -> Void = { _ in }
    let item: HostFinder.Host
    init(port: UInt16, key: String?) {
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .init(rawValue: port)!)
        item = .init(name: "Desktop", endpoint: endpoint, key: key, version: 2)
    }
    func start(on q: DispatchQueue, _ changed: @escaping (NetPath) -> Void) {}
    func start() { onFound([item]) }
    func stop() {}
    func keeper(rate: Int = 44100, id: String = UUID().uuidString, name: String = "Sender") -> HostKeeper {
        let k = HostKeeper(rate: rate, name: name, id: id, choice: .host(item.id, name: item.name),
                           finder: self, path: self, queue: DispatchQueue(label: "test.results"))
        k.timing.waits = [0.12]
        return k
    }
}

@main
private enum SourceHandoff {
    static let block = Data(repeating: 7, count: 1024)

    static func room(wrong: Bool = false, legacy: Bool = false,
                     _ run: (FakeHost, HostKeeper) throws -> Void) throws {
        let h = FakeHost()
        h.old = legacy
        h.change { $0.receivers = []; $0.targets = .init(speaker: false, pod: true) }
        try h.start(name: nil)
        defer { h.stop() }
        let nearby = Nearby(port: h.port, key: legacy ? nil : (wrong ? "different" : h.id))
        let k = nearby.keeper()
        defer { k.stop(); _ = k.snapshot }
        try run(h, k)
    }

    static func start(_ k: HostKeeper) throws {
        k.start()
        try until("source on") { k.snapshot.online && k.snapshot.state?.phase == .on }
    }

    static func wrongHost() throws {
        try room(wrong: true) { h, k in
            k.start()
            try until("identity decision") { k.snapshot.online || k.snapshot.trouble?.final == true }
            k.pcm(block)
            Thread.sleep(forTimeInterval: 0.2)
            try check("foreign host, rates \(h.clients.map(\.rate)), bytes \(h.soundBytes)",
                      h.clients.map(\.rate) == [0] && !k.snapshot.online && h.soundBytes == 0)
        }
    }

    static func ownership(_ ours: Bool) throws {
        try room { h, k in
            try start(k)
            k.pause()
            try until("disconnected") { !k.snapshot.online && h.connections == 0 }
            let count = h.clients.count
            h.change { $0.phase = "on"; $0.source = ours ? "Renamed" : "Sender"; $0.simulatedSource = ours }
            k.resume()
            try until("resume decision") { k.snapshot.online || k.snapshot.trouble?.final == true }
            let rates = h.clients.dropFirst(count).map(\.rate)
            try check("resume owner=\(ours) rates \(rates)", rates == (ours ? [0, 44100] : [0]))
            try check("owner and admission disagree", k.snapshot.online == ours)
        }
    }

    static func revoked() throws {
        try room { h, k in
            try start(k)
            k.pcm(block)
            try until("first audio") { h.soundBytes == block.count }
            h.change { $0.phase = "waiting" }
            try until("no longer admitted") { !k.snapshot.online }
            k.pcm(block)
            Thread.sleep(forTimeInterval: 0.22)
            try check("extra bytes after wait \(h.soundBytes - block.count)",
                      h.soundBytes == block.count && k.snapshot.trouble?.final == true)
        }
    }

    static func legacy() throws {
        try room(legacy: true) { h, k in
            try start(k)
            k.pcm(block)
            try until("legacy audio") { h.soundBytes == block.count }
            try check("legacy handshake", h.clients.map(\.rate) == [44100])
        }
    }

    static func changedOutputs() throws {
        try room { h, k in
            k.start(targets: .init())
            try until("output refusal") { k.snapshot.sourceSelectionChanged }
            try check("no takeover when primary switches differ", h.clients.map(\.rate) == [0])
            try check("no commands or audio", h.commands.isEmpty && h.soundBytes == 0)
        }
    }

    static func interrupted() throws {
        try room { h, k in
            h.door = .ask(code: "1234")
            k.start()
            try until("one permission request") {
                if case .waiting? = k.snapshot.trouble { return true }
                return false
            }
            h.cut()
            try until("permission not silently renewed") { k.snapshot.trouble?.final == true }
            k.retryNow(byHand: false)
            Thread.sleep(forTimeInterval: 0.4)
            try check("only one read-only greeting", h.clients.map(\.rate) == [0])
        }
    }

    static func lostCapability(_ outputs: Bool) throws {
        try room { h, k in
            try start(k)
            h.change { if outputs { $0.targets = nil } else { $0.receivers = nil } }
            try until("host changed its capabilities") {
                let s = k.snapshot
                return !s.online || (outputs ? s.state?.targets == nil : s.state?.receivers == nil)
            }
            k.pcm(block)
            Thread.sleep(forTimeInterval: 0.2)
            try check("lost metadata, extra bytes \(h.soundBytes)", k.snapshot.sourceSelectionChanged && h.soundBytes == 0)
        }
    }

    static func liveOutputs() throws {
        try room { h, k in
            k.start(targets: .init(speaker: false, pod: true))
            try until("pod selected") { k.snapshot.state?.phase == .on }
            k.pcm(block)
            try until("pod before edit") { h.now.podBytes == block.count && h.now.speakerBytes == 0 }
            h.change { $0.targets = .init(speaker: true, pod: false) }
            try until("change acknowledged") { k.snapshot.state?.targets?.pod == false }
            k.pcm(block)
            try until("speaker after edit") { h.now.speakerBytes == block.count && h.now.podBytes == block.count }
            k.pause()
            try until("paused after edit") { !k.snapshot.online && h.connections == 0 }
            h.change { $0.targets = .init(speaker: false, pod: true) }
            k.resume()
            try until("old selection blocked") { k.snapshot.sourceSelectionChanged }
            try check("no restoration command", h.clients.map(\.rate) == [0, 44100, 0] && h.commands.isEmpty)
        }
    }

    static func restart() throws {
        try room { h, k in
            try start(k)
            k.pcm(block)
            try until("first stream") { h.soundBytes == block.count }
            h.cut()
            try until("away") { !k.snapshot.online }
            k.pcm(block)
            try until("same host after loss") { k.snapshot.online && k.snapshot.state?.phase == .on }
            k.pcm(block)
            try until("second stream") { h.soundBytes == block.count * 2 }
            try check("rechecked host on resume", h.clients.map(\.rate) == [0, 44100, 0, 44100])
            k.stop()
            try until("no remaining session") { h.connections == 0 }
            k.retryNow(byHand: false)
            Thread.sleep(forTimeInterval: 0.25)
            try check("stop is final", h.clients.count == 4 && h.soundBytes == block.count * 2)
        }
    }

    static func main() {
        #if DESKTOP_HANDOFF
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--peer" {
            do { try ReplayChecks.peer(CommandLine.arguments[2]); return }
            catch { print("FAIL shared state \(error)"); exit(1) }
        }
        if CommandLine.arguments.count > 1 {
            guard CommandLine.arguments.count == 2, let port = UInt16(CommandLine.arguments[1]), port > 1024 else {
                print("FAIL expected an isolated test port")
                exit(2)
            }
            do { try testDesktop(port); return }
            catch { print("FAIL desktop \(error)"); exit(1) }
        }
        #endif
        var checks: [(String, () throws -> Void)] = [
            ("host identity", wrongHost), ("unrelated same name", { try ownership(false) }),
            ("renamed owner", { try ownership(true) }), ("revoked", revoked), ("legacy", legacy),
            ("different outputs", changedOutputs), ("interrupted request", interrupted),
            ("disconnect, resume and stop", restart),
            ("live primary changes and stale resume", liveOutputs),
            ("missing receiver capability", { try lostCapability(false) }),
            ("missing primary flags", { try lostCapability(true) })
        ]
        #if DESKTOP_HANDOFF
        checks.append(("stop drains trailing source reports without replay", testSourceFinish))
        checks.append(("broadcast pending, stale, active and revoked outputs", testBroadcastGate))
        checks.append(("manual address reused or verified", testManualComputer))
        checks.append(("confirmed broadcast reuses only the live speaker", testBroadcastReplay))
        checks.append(("preselect before first broadcast and pin epoch", ReplayChecks.beforeFirstStart))
        checks.append(("remove, prune and consume preview once", ReplayChecks.preview))
        checks.append(("lost authority, epoch, control and registration", ReplayChecks.invalidated))
        checks.append(("unseen, expired or switched panel", ReplayChecks.consent))
        checks.append(("volume acknowledgement before reselecting", ReplayChecks.commands))
        checks.append(("partial failure and changing roster during ack", ReplayChecks.changingGroup))
        checks.append(("two-process preview removal and single use", ReplayChecks.processes))
        #endif
        var failures = 0
        for (name, run) in checks {
            do { try run(); print("PASS \(name)") }
            catch { failures += 1; print("FAIL \(name) \(error)") }
        }
        if failures > 0 { exit(1) }
    }
}
