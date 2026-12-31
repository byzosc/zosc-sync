import Foundation
import AVFoundation
import os
import Network

// An observer and the sender can have a final report in flight when the user
// taps Stop. Use the host side of a loopback socket to detect a reset.
func testSourceFinish() throws {
    let server = socket(AF_INET, SOCK_STREAM, 0)
    try check("loopback socket", server >= 0)
    defer { close(server) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    var size = socklen_t(addr.sin_len)
    try withUnsafeMutablePointer(to: &addr) { pointer in
        try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            try check("loopback listen", bind(server, $0, size) == 0 && listen(server, 1) == 0)
            try check("local port", getsockname(server, $0, &size) == 0)
        }
    }
    let source = Nearby(port: UInt16(bigEndian: addr.sin_port), key: nil).keeper()
    func openSource() throws -> Int32 {
        source.start()
        var pending = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
        try check("source connected", poll(&pending, 1, 2000) == 1)
        let peer = accept(server, nil, nil)
        try check("source socket", peer >= 0)
        var ready = false
        defer { if !ready { close(peer) } }
        var one: Int32 = 1
        try check("no signal", setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        try check("bounded read", setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                                             socklen_t(MemoryLayout<timeval>.size)) == 0)
        var byte: UInt8 = 0
        var greeting = Data()
        repeat {
            try check("source hello", recv(peer, &byte, 1, 0) == 1 && greeting.count <= 200)
            greeting.append(byte)
        } while byte != 10
        try check("real source", greeting.starts(with: "OSCSYNC 2 44100 ".utf8))
        ready = true
        return peer
    }
    func reply(_ peer: Int32, _ phase: String) throws {
        let data = Data("{\"phase\":\"\(phase)\"}\n".utf8)
        try check("final report failed after source stop", data.withUnsafeBytes {
            Darwin.send(peer, $0.baseAddress, $0.count, 0) == $0.count
        })
    }
    defer { source.stop() }
    let peer = try openSource()
    defer { close(peer) }
    var byte: UInt8 = 0
    try reply(peer, "on")
    try until("on before stop") { source.snapshot.online }
    source.stop()
    try check("went offline", !source.snapshot.online)
    source.pcm(Data(repeating: 1, count: 32))
    try check("stop produced EOF without late audio", recv(peer, &byte, 1, 0) == 0)
    // Restart immediately without waiting for the old host to close its read side.
    let next = try openSource()
    defer { close(next) }
    try reply(next, "on")
    try until("new source admitted") { source.snapshot.online }
    for _ in 0..<3 {
        Thread.sleep(forTimeInterval: 0.008)
        try reply(peer, "off")
    }
    Thread.sleep(forTimeInterval: 0.025)
    let live = source.snapshot
    try check("old replies ignored", live.online && live.state?.phase == .on && live.tries == 0)
    source.stop()
    try check("second EOF", recv(next, &byte, 1, 0) == 0)
}

// A single, isolated endpoint, in place of the iOS service browser.
enum Finder {
    static var port: UInt16 = 0
    static var host = "homesound-test-room"
    static func make() -> HostSearch? { Nearby(port: port, key: host) }
    static var loopback: String { "\(IPv4Address.loopback):\(port)" }
    static func mayReach(_ address: String) -> Bool { port > 1024 && address == loopback }
}

private final class Broadcast {
    let sender: SoundSender
    private let result = OSAllocatedUnfairLock(initialState: SendStatus())
    var status: SendStatus { result.withLock { $0 } }
    convenience init(key: String) { self.init(computer: .init(key: key, name: "Desktop", letIn: true)) }
    init(computer: SharedStore.Computer) {
        sender = SoundSender(computer: computer, name: "Sender",
                             report: { [result] value in result.withLock { $0 = value } },
                             finished: { _ in })
        sender.start(replaying: BroadcastGroup.takeForStart(computer))
    }
    deinit { sender.stop() }
}

private func isolatedClient() {
    HubLink.store = SharedStore.defaults
    HubLink.store.register(defaults: ["deviceID": UUID().uuidString])
}

func testBroadcastGate() throws {
    isolatedClient()
    let h = FakeHost()
    h.change { $0.targets = .init(speaker: false, pod: true); $0.receivers = [] }
    try h.start(name: nil)
    defer { h.stop() }
    Finder.port = h.port
    Finder.host = h.id
    SharedStore.outputCheck = .init(.init(), pending: true)
    let pending = Broadcast(key: h.id)
    try until("pending change") { pending.status.reason == .checkOutputs }
    try check("pending choice never connects", h.clients.isEmpty)
    SharedStore.outputCheck = .init(.init())
    let stale = Broadcast(key: h.id)
    try until("wrong primary flags") { stale.status.reason == .checkOutputs }
    try check("wrong primary never sends", h.clients.map(\.rate) == [0] && h.soundBytes == 0)
    SharedStore.outputCheck = .init(.init(speaker: false, pod: true))
    let live = Broadcast(key: h.id)
    defer { live.sender.stop() }
    try until("live broadcast") { live.status.phase == .on }
    let sample = Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 441) { _, _ in 0 }
    live.sender.take(sample)
    try until("only one output") { h.now.podBytes == 1764 && h.now.speakerBytes == 0 }
    h.change { $0.targets = nil }
    try until("output flags disappeared") { live.status.reason == .checkOutputs }
    live.sender.take(sample)
    try until("released source") { h.connections == 0 }
    try check("no stale block or command", h.soundBytes == 1764 && h.commands.isEmpty)
}

func testManualComputer() throws {
    isolatedClient()
    let h = FakeHost()
    try h.start(name: nil)
    defer { h.stop() }
    Finder.port = h.port
    SharedStore.outputCheck = nil
    var saved = SharedStore.Computer(name: "Desktop", address: Finder.loopback, letIn: true)
    let raw = try JSONEncoder().encode(saved)
    saved = try JSONDecoder().decode(SharedStore.Computer.self, from: raw)
    try check("old preference", saved.verifiedHostID == nil && saved.id == Finder.loopback)
    saved.verifiedHostID = "another-host"
    let other = Broadcast(computer: try JSONDecoder().decode(SharedStore.Computer.self,
                                                            from: JSONEncoder().encode(saved)))
    try until("manual address recycled") { other.status.reason == .checkOutputs }
    try check("manual host preflight only", h.clients.map(\.rate) == [0] && h.soundBytes == 0)
    saved.verifiedHostID = h.id
    let current = Broadcast(computer: saved)
    defer { current.sender.stop() }
    try until("manual address verified") { current.status.phase == .on }
    try check("manual choice retained", h.clients.map(\.rate) == [0, 0, 44100] && saved.id == Finder.loopback)
}

func testBroadcastReplay() throws {
    isolatedClient()
    let h = FakeHost(), key = "abcd1234"
    h.change {
        $0.receivers = [.init(id: key, name: "Room"), .init(id: "beef5678", name: "Room")]
        $0.layoutEpoch = String(repeating: "a", count: 32)
        $0.targets = .init(speaker: false, pod: false)
    }
    try h.start(name: nil)
    defer { h.stop() }
    Finder.port = h.port
    Finder.host = h.id
    SharedStore.outputCheck = .init(.init(speaker: false, pod: false))
    let near = Nearby(port: h.port, key: h.id)
    let control = near.keeper(rate: 0, id: HubLink.deviceID, name: "Observer")
    control.start()
    defer { control.stop(); _ = control.snapshot }
    let first = Broadcast(key: h.id)
    try until("first play") { first.status.phase == .on && control.snapshot.state?.canRoute == true }
    control.send("rvol \(key) 37")
    control.send("receiver \(key) 1")
    try until("first selection") {
        let s = control.snapshot.state
        return s?.receivers?.first?.on == true && s?.receivers?.first?.volume == 37 && s?.awaitingCommand == false
    }
    BroadcastGroup.remember(control.snapshot)
    first.sender.stop()
    try until("first stop") { control.snapshot.state?.phase == .off }
    h.change { $0.receivers?[0].volume = 12 }
    try until("new idle volume") { control.snapshot.state?.receivers?.first?.volume == 12 }
    let preview = BroadcastGroup.preview(control.snapshot.state!)
    try check("volume preserved in preview", preview.count == 1 && preview[0].id == key && preview[0].volume == 37)
    Thread.sleep(forTimeInterval: 0.16)
    try check("no commands during preview", h.commands.count == 2 && !h.now.receivers![0].on)
    let second = Broadcast(key: h.id)
    defer { second.sender.stop() }
    try until("second play") { second.status.phase == .on }
    Thread.sleep(forTimeInterval: 0.3)
    try check("second play volume=\(h.now.receivers![0].volume) selected=\(h.now.receivers![0].on) commands=\(h.commands.count)",
              h.now.receivers![0].on && h.now.receivers![0].volume == 37 && !h.now.receivers![1].on)
    try check("volume before selection", Array(h.commands.dropFirst(2)) == ["rvol \(key) 37", "receiver \(key) 1"])
    // The system can end the broadcast while the control app is asleep.
    second.sender.stop(remember: true)
    try until("system stop") { control.snapshot.state?.phase == .off }
    h.change { $0.receivers?[0].volume = 90 }
    try until("old loud volume") { control.snapshot.state?.receivers?.first?.volume == 90 }
    try check("system stop retained selection", BroadcastGroup.preview(control.snapshot.state!).first?.volume == 37)
    h.refuseNext = true
    let third = Broadcast(key: h.id)
    defer { third.sender.stop() }
    try until("refusal reported") { third.status.phase == .on && third.status.missedSpeakers == [key] }
    try check("never enable at rejected level", Array(h.commands.dropFirst(4)) == ["rvol \(key) 37"] &&
              h.now.receivers!.allSatisfy { !$0.on } && h.now.receivers![0].volume == 90)
    print("CHECK system stop, refused level 90 to 37 kept off and reported")
}

// The other mobile runner owns the controls. Use the real clock and receive
// queue, with a memory sink instead of opening an audio device.
private func receiveFromAndroid(_ near: Nearby) throws {
    let output = MemorySpeaker()
    let receiver = PhoneReceiver(expectedHost: Finder.host, speaker: { output })
    receiver.start(near.item.endpoint, name: "Guest", id: UUID().uuidString)
    defer { receiver.stop() }
    func now() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000) }
    for round in 1...2 {
        try until("guest started \(round)", seconds: round == 1 ? 60 : 12) { output.running }
        let sign: Float = round == 1 ? 1 : -1
        let end = now() + 10_000_000
        var matches = 0, stale = 0
        while output.running && now() < end {
            let pcm = output.block(heardUS: now())
            for i in stride(from: 0, to: pcm.count, by: 2) {
                let l = pcm[i] * sign, r = pcm[i + 1] * sign
                // Android sends +12000/-8000. This row must receive 24%, not 40%.
                if abs(l * 32768 - 2880) < 100 && abs(r * 32768 + 1920) < 100 { matches += 1 }
                if l < -0.02 && r > 0.02 { stale += 1 }
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        try check("guest \(round) frames=\(matches) stale=\(stale) running=\(output.running)",
                  !output.running && matches >= 4410 && stale == 0)
        let stopped = now()
        for i in 0..<24 {
            let late = output.block(heardUS: stopped + Int64(i * 1024) * 1_000_000 / 48000)
            try check("guest queue retained audio", late.allSatisfy { $0 == 0 })
        }
        print("PASS guest \(round) level=24 stereoFrames=\(matches) stale=\(stale) silentAfterStop=24")
    }
    // Stay registered until the source has observed the second stop.
    Thread.sleep(forTimeInterval: 1)
}

func testDesktop(_ port: UInt16) throws {
    isolatedClient()
    Finder.port = port
    let root = Finder.host, near = Nearby(port: port, key: Finder.host)
    let role = ProcessInfo.processInfo.environment["HOMESOUND_PAIR_ROLE"]
    if role == "sink" { return try receiveFromAndroid(near) }
    let three = role == "all" || role == "remove" || role == "replace"
    let mixed = role == "source" || role == "trim" || three
    try check("unknown mobile role", role == nil || mixed)
    SharedStore.outputCheck = .init(.init(speaker: false, pod: false))
    let control = near.keeper(rate: 0, id: HubLink.deviceID, name: "Observer")
    control.start()
    defer { control.stop(); _ = control.snapshot }
    func state() -> HostState? { control.snapshot.state }
    try until("observer") { control.snapshot.online && state()?.hostId == root }
    let chosen = MemorySpeaker(), extra = MemorySpeaker()
    let a = PhoneReceiver(expectedHost: root, speaker: { chosen })
    var b = PhoneReceiver(expectedHost: root, speaker: { extra })
    let extraName = three ? "Third" : "Silent"
    a.start(near.item.endpoint, name: "Chosen", id: UUID().uuidString)
    b.start(near.item.endpoint, name: extraName, id: UUID().uuidString)
    defer { a.stop(); b.stop() }
    let count = mixed ? 3 : 2
    try until("registration", seconds: mixed ? 60 : 4) { state()?.receivers?.count == count }
    guard let key = state()?.receivers?.first(where: { $0.name == "Chosen" })?.id else {
        throw CheckFailed(label: "missing row")
    }
    guard let third = state()?.receivers?.first(where: { $0.name == extraName })?.id else {
        throw CheckFailed(label: "missing extra row")
    }
    var levels = [key: 40]
    if three { levels[third] = 60 }
    if mixed {
        guard let guest = state()?.receivers?.first(where: { $0.name == "Guest" })?.id else {
            throw CheckFailed(label: "missing Android receiver")
        }
        levels[guest] = 24
    }
    let wrong = Broadcast(key: "another-desktop")
    try until("wrong host rejected") { wrong.status.reason == .checkOutputs }
    wrong.sender.stop()
    try check("idle after mismatch", state()?.phase == .off && a.statistics.packets == 0)
    print("PASS wrong identity stopped before broadcast")
    if three {
        guard let idle = state() else { throw CheckFailed(label: "missing idle controller") }
        var draft = BroadcastGroup.Draft()
        for (id, level) in levels { draft.choose(idle, id: id, level: level) }
        let preview = draft.preview(idle)
        try check("first selection held locally", Dictionary(uniqueKeysWithValues: preview.map { ($0.id, $0.volume) }) == levels &&
                  !idle.canRoute && state()?.receivers?.allSatisfy { !$0.on } == true)
        print("PASS preselected before broadcast levels=\(levels.values.sorted()) idleEpoch=\(idle.layoutEpoch != nil)")
    }
    for round in 1...2 {
        let keepChosen = levels[key] != nil
        let before = a.statistics.packets, extraBefore = b.statistics.packets
        let keepThird = levels[third] != nil
        let tx = Broadcast(key: root)
        defer { tx.sender.stop() }
        try until("source ownership") {
            state()?.canRoute == true && state()?.phase == .on && tx.status.phase == .on
        }
        if round == 1, !three {
            try check("first start needs selection", state()?.receivers?.allSatisfy { !$0.on } == true)
            for (id, volume) in levels {
                control.send("rvol \(id) \(volume)")
                try until("volume") {
                    let s = state()
                    let row = s?.receivers?.first { $0.id == id }
                    return row?.volume == volume && row?.on == false && s?.awaitingCommand == false
                }
                control.send("receiver \(id) 1")
                try until("enabled") {
                    let s = state()
                    return s?.receivers?.first { $0.id == id }?.on == true && s?.awaitingCommand == false
                }
            }
        }
        try until("selection \(round)") {
            guard let s = state(), !s.awaitingCommand, let rows = s.receivers else { return false }
            return rows.count == count &&
                Dictionary(uniqueKeysWithValues: rows.filter(\.on).map { ($0.id, $0.volume) }) == levels
        }
        if round == 2 {
            try check("unexpected missing speaker", tx.status.missedSpeakers == nil)
            print("PASS restored by new sender, no manual commands on replay")
        }
        let sign = round == 1 ? 1.0 : -1.0
        let sample = Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 441) {
            _, channel in sign * (channel == 0 ? 0.38 : -0.25)
        }
        var hits = 0, stale = 0, extraHits = 0, extraStale = 0
        let start = Date()
        for i in 1...360 {
            tx.sender.take(sample)
            Thread.sleep(until: start.addingTimeInterval(Double(i) / 100))
            if i % 2 != 0 { continue }
            let now = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
            if chosen.running {
                let block = chosen.block(heardUS: now)
                for k in stride(from: 0, to: block.count, by: 2) {
                    let left = block[k] * Float(sign), right = block[k+1] * Float(sign)
                    if abs(left - 0.152) < 0.006 && abs(right + 0.10) < 0.006 { hits += 1 }
                    if left < -0.03 && right > 0.02 { stale += 1 }
                }
            }
            if extra.running {
                let block = extra.block(heardUS: now)
                for k in stride(from: 0, to: block.count, by: 2) {
                    let left = block[k] * Float(sign), right = block[k+1] * Float(sign)
                    if abs(left - 0.228) < 0.006 && abs(right + 0.15) < 0.006 { extraHits += 1 }
                    if left < -0.03 && right > 0.02 { extraStale += 1 }
                }
            }
        }
        let packets = a.statistics.packets - before
        if keepChosen {
            try check("round \(round) packets=\(packets) stereo=\(hits) stale=\(stale)",
                      hits >= 4410 && stale == 0 && packets > 10)
        } else {
            try check("removed speaker played", packets == 0 && !chosen.running)
        }
        let extraPackets = b.statistics.packets - extraBefore
        if keepThird {
            try check("third speaker \(round) packets=\(extraPackets) stereo=\(extraHits) stale=\(extraStale)",
                      extraHits >= 4410 && extraStale == 0 && extraPackets > 10)
        } else {
            try check("unselected speaker", extraPackets == 0 && !extra.running)
        }
        guard let last = state() else { throw CheckFailed(label: "no source state") }
        if round == 1 { BroadcastGroup.remember(control.snapshot) }
        // A socket closing, an observer seeing off and a sink going quiet are
        // separate events. Don't allow a cached, offline snapshot to pass.
        let stopStart = DispatchTime.now().uptimeNanoseconds
        func elapsedMS() -> Int { Int((DispatchTime.now().uptimeNanoseconds - stopStart) / 1_000_000) }
        let wasRunning = chosen.running, flushes = a.statistics.flushes
        tx.sender.stop()
        let returned = elapsedMS()
        var offMS: Int?, quietMS: Int?
        func traceStop() {
            let s = control.snapshot
            print("STOP round=\(round) returnedMs=\(returned) offMs=\(offMS ?? -1) quietMs=\(quietMS ?? -1)" +
                  " elapsedMs=\(elapsedMS()) online=\(s.online) retries=\(s.tries)" +
                  " phase=\(s.state?.phase.rawValue ?? "missing") rows=\(s.state?.receivers?.count ?? -1)" +
                  " wasRunning=\(wasRunning) running=\(chosen.running) flushes=\(a.statistics.flushes - flushes)")
        }
        do {
            try until("clean stop", seconds: 4) {
                let s = control.snapshot
                let off = s.online && s.state?.phase == .off, quiet = !chosen.running && !extra.running
                if off && offMS == nil { offMS = elapsedMS() }
                if quiet && quietMS == nil { quietMS = elapsedMS() }
                return off && quiet
            }
        } catch {
            traceStop()
            throw error
        }
        traceStop()
        // Simulate an audio callback still in flight, across the former playout window.
        let stopTime = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
        for n in 0..<24 {
            let when = stopTime + Int64(n * 1024) * 1_000_000 / 48000
            let old = chosen.block(heardUS: when)
            try check("audio after stop", old.allSatisfy { $0 == 0 })
            if keepThird {
                try check("third retained audio", extra.block(heardUS: when).allSatisfy { $0 == 0 })
            }
        }
        try check("no row left on", state()?.receivers?.allSatisfy { !$0.on } == true)
        try check("restore only selected registrations", state()?.previewLevels(from: last) == levels)
        if !keepChosen { try check("late packet on removed speaker", a.statistics.packets == before) }
        if !keepThird { try check("late packet on extra speaker", b.statistics.packets == extraBefore) }
        if three {
            print("PASS third round=\(round) active=\(keepThird) packets=\(extraPackets) stereoFrames=\(extraHits) stale=\(extraStale)")
        }
        print("PASS play \(round) packets=\(packets) stereoFrames=\(hits) stale=\(stale) unselected=0 silentAfterStop=24 levels=\(levels.values.sorted())")
        if round == 1, let idle = state() {
            let preview = BroadcastGroup.preview(idle)
            try check("live preview", Dictionary(uniqueKeysWithValues: preview.map { ($0.id, $0.volume) }) == levels)
            if role == "replace" {
                // A new registration with the same name must never inherit the old offer.
                b.stop()
                try until("old registration gone") { state()?.receivers?.count == count - 1 }
                b = PhoneReceiver(expectedHost: root, speaker: { extra })
                b.start(near.item.endpoint, name: extraName, id: UUID().uuidString)
                try until("same name new registration") {
                    guard let rows = state()?.receivers, rows.count == count else { return false }
                    return rows.contains { $0.name == extraName && $0.id != third && !$0.on }
                }
                levels.removeValue(forKey: third)
                guard let current = state() else { throw CheckFailed(label: "replacement unavailable") }
                let edited = BroadcastGroup.preview(current)
                try check("replacement excluded", Dictionary(uniqueKeysWithValues: edited.map { ($0.id, $0.volume) }) == levels)
                print("PASS same name, new registration excluded from preview")
            } else if role == "trim" || role == "remove" {
                let removed = role == "trim" ? key : third
                BroadcastGroup.remove(removed)
                let level = levels.removeValue(forKey: removed)
                let edited = BroadcastGroup.preview(idle)
                try check("edited preview", Dictionary(uniqueKeysWithValues: edited.map { ($0.id, $0.volume) }) == levels)
                print("PASS removed level \(level ?? -1) in preview, kept levels \(levels.values.sorted())")
            }
            Thread.sleep(forTimeInterval: 0.3)
            try check("still off before explicit start", !chosen.running && !extra.running && state()?.receivers?.allSatisfy { !$0.on } == true)
        }
    }
    let leaving = DispatchTime.now().uptimeNanoseconds
    func leavingMS() -> Int { Int((DispatchTime.now().uptimeNanoseconds - leaving) / 1_000_000) }
    a.stop(); b.stop()
    do {
        try until("empty roster", seconds: 4) {
            let s = control.snapshot
            return s.online && s.state?.receivers?.isEmpty == true
        }
    } catch {
        let s = control.snapshot
        print("FAIL observer online=\(s.online) rows=\(s.state?.receivers?.count ?? -1) retries=\(s.tries) elapsedMs=\(leavingMS())")
        throw error
    }
    print("PASS all \(count) listeners left in \(leavingMS()) ms")
}
