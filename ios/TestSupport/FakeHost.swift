import Foundation
import Network

/// A stand-in for the computer. It speaks docs/protocol.md, remembers what it was told, plays nothing and never talks to a real speaker.
/// The tests use it, and tools/fakehost.sh runs it on its own so the app can be tried in the simulator.
///
/// It does not announce itself with Bonjour, which would show up on every phone in the house. It leaves a note in a folder on this Mac instead,
/// and debug builds in the simulator look there and nowhere else (Shared/Finder.swift).
final class FakeHost {
    /// Inside a simulator it is a folder for that simulator only, so that tests in several of them don't find each other's computers
    static let notes = "/tmp/oscsync-fakehosts" + (ProcessInfo.processInfo.environment["SIMULATOR_UDID"].map { "/" + $0 } ?? "")

    /// What happens when a device says hello. hold: it can't ask yet, because of queue, locked or full_screen. shut: it hangs up without a word, as with an address it doesn't trust
    enum Door { case open, ask(code: String), hold(String), refuse(String, code: String? = nil), shut }

    struct Client { let rate: Int; let name: String }
    struct Receiver {
        let id: String, name: String
        var on = false, volume = 30
    }
    struct Targets: Equatable {
        var speaker = true, pod = true
    }

    /// Can be changed at any time, from any thread
    struct Switches {
        var door: Door = .open
        /// An older host: no player, no choice of speakers, no answer to commands
        var old = false
        /// Accept connections but never say a word, like a computer that fell asleep with the connection open
        var mute = false
        /// The next command fails, as when the player on the computer doesn't answer
        var refuseNext = false
        /// A source that sends nothing for this long is gone. The real thing waits 10 seconds.
        var quietLimit = 10.0
        /// The player on the computer takes a moment to say what it plays now
        var playerLag = 0.35
        /// It takes the speakers a moment to start, and another one until the difference between them is measured
        var warmUp = 0.3
    }
    private let lock = NSLock(); private var switches = Switches()
    private func at<T>(_ f: (inout Switches) -> T) -> T { lock.withLock { f(&switches) } }
    var door: Door { get { at { $0.door } } set { at { $0.door = newValue } } }
    var old: Bool { get { at { $0.old } } set { at { $0.old = newValue } } }
    var mute: Bool { get { at { $0.mute } } set { at { $0.mute = newValue } } }
    var refuseNext: Bool { get { at { $0.refuseNext } } set { at { $0.refuseNext = newValue } } }
    var quietLimit: Double { get { at { $0.quietLimit } } set { at { $0.quietLimit = newValue } } }
    var playerLag: Double { get { at { $0.playerLag } } set { at { $0.playerLag = newValue } } }
    var warmUp: Double { get { at { $0.warmUp } } set { at { $0.warmUp = newValue } } }

    struct State {
        var phase = "off", message = "", source = ""
        var pod = 30, speaker = 25, offset = 250, offsetAuto = 250, latency = 22050, rear = false, muted = false, linked = true
        /// nil: not measured
        var err: Double? = 0.3, trouble: String?, calibration: String?
        /// It has been heard on both since it was started. nil: when it is on
        var played: Bool?, ended: String?
        var title = "Night Drive", artist = "The Placeholders", playing = false, player = true
        /// What "next" and "prev" lead to. There is nothing before the first one or after the last one
        var songs = ["Night Drive", "Harbour Lights"]
        var outputs = [("a1", "Desk Speakers"), ("a2", "Headphones")], output = "a1"
        var pods = [("p1", "Living Room"), ("p2", "Bedroom")], pod1 = "p1"
        var receivers: [Receiver]?
        var layoutEpoch: String?
        var targets: Targets?
        var startedWith: Targets?
        var speakerBytes = 0, podBytes = 0
        /// UI tests run without starting a broadcast. A connected sender always takes precedence.
        var simulatedSource = false
        var nextRouteError: String?
    }

    private let q = DispatchQueue(label: "fakehost")
    private var listener: NWListener?, talks: [Talk] = [], state = State(), timer: DispatchSourceTimer?
    private var log: [String] = [], met: [Client] = [], heardBytes = 0, tail = Data(), name = "", starts = 0, measured = true

    // MARK: Looking at it from a test

    var commands: [String] { q.sync { log } }
    var clients: [Client] { q.sync { met } }
    var soundBytes: Int { q.sync { heardBytes } }
    /// The last second or so of sound that arrived
    var lastSound: Data { q.sync { tail } }
    var connections: Int { q.sync { talks.count } }
    var now: State { q.sync { state } }
    private(set) var port: UInt16 = 0
    let id = "fake-" + UUID().uuidString.prefix(8).lowercased()

    func change(_ f: (inout State) -> Void) { q.sync { f(&state); talks.forEach(tell) } }

    // Listener-only lines on the test server's loopback connections.
    func sendToListeners(_ line: [String: Any]) {
        q.sync { for t in talks where t.listener != nil { say(t, line) } }
    }

    // MARK: Things that happen to a computer

    /// Port 0 picks a free one. `name` is what the app shows; nil keeps it off the network's list.
    func start(name: String? = "Test Computer", port: UInt16 = 0) throws {
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true
        let p = NWParameters(tls: nil, tcp: tcp); p.requiredInterfaceType = .loopback; p.allowLocalEndpointReuse = true
        let l = try NWListener(using: p, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        let up = DispatchSemaphore(value: 0); var failed: Error?
        l.stateUpdateHandler = { s in
            switch s {
            case .ready: up.signal()
            case .failed(let e), .waiting(let e): failed = e; up.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.meet(c) }
        l.start(queue: q)
        if up.wait(timeout: .now() + 5) == .timedOut { throw NWError.posix(.ETIMEDOUT) }
        if let failed { throw failed }
        listener = l; self.port = l.port!.rawValue; self.name = name ?? ""; leaveNote()
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in
            guard let self else { return }; self.leaveNote(); self.talks.forEach(self.tell)
            for t in self.talks where t.rate > 0 && Date().timeIntervalSince(t.heard) > self.quietLimit { t.c.cancel() }
        }
        t.resume(); timer = t
    }

    /// Written again and again: an old note means that the program behind it has crashed
    private func leaveNote() {
        guard !name.isEmpty else { return }; try? FileManager.default.createDirectory(atPath: Self.notes, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: ["name": name, "id": id, "port": Int(port)]).write(to: URL(fileURLWithPath: Self.notes + "/\(id).json"), options: .atomic)
    }

    /// The program is gone: the port is closed and everyone is cut off
    func stop() {
        try? FileManager.default.removeItem(atPath: Self.notes + "/\(id).json")
        listener?.newConnectionHandler = nil; listener?.cancel(); listener = nil; timer?.cancel(); timer = nil
        cut()
    }

    /// The connection breaks, the program keeps running
    func cut() {
        q.sync {
            for t in talks { endSource(t); t.c.forceCancel() }
            talks = []
        }
    }

    /// Someone clicks Allow or Don't allow
    func answer(_ ok: Bool) {
        q.sync {
            if ok { door = .open }
            for t in talks where t.waiting { if ok { t.waiting = false; arrived(t); tell(t) } else { bye(t, "Not allowed on the computer", "not_allowed") } }
        }
    }

    /// The host hangs up on purpose, so nobody should come back by themselves
    func hangUp(_ why: String, _ reason: String = "turned_off") { q.sync { talks.forEach { bye($0, why, reason) } } }

    // MARK: Talking

    private final class Talk {
        let c: NWConnection; var buf = Data(), name = "", hello = false, waiting = false, playing = false, rate = 0, acks = 0, error: (code: String, words: String)?, heard = Date()
        var identity = ""
        var listener: String?
        init(_ c: NWConnection) { self.c = c }
    }

    private func meet(_ c: NWConnection) {
        if case .shut = door { c.start(queue: q); c.send(content: nil, isComplete: true, completion: .contentProcessed { _ in c.cancel() }); return }
        let t = Talk(c); talks.append(t)
        c.stateUpdateHandler = { [weak self, weak t] s in
            switch s {
            case .failed, .cancelled:
                // Keep the connection alive until its source and selections have been cleared.
                guard let self, let t else { return }
                self.talks.removeAll { $0 === t }
                if let id = t.listener { self.state.receivers?.removeAll { $0.id == id }; self.talks.forEach(self.tell) }
                if t.playing { self.endSource(t); self.talks.forEach(self.tell) }
            default: break
            }
        }
        c.start(queue: q); listen(t)
    }

    private func listen(_ t: Talk) {
        t.c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 17) { [weak self] d, _, done, e in
            guard let self else { return }
            if let d { t.buf.append(d); self.digest(t) }
            if done || e != nil { t.c.cancel() } else { self.listen(t) }
        }
    }

    private func digest(_ t: Talk) {
        if !t.hello {
            guard let i = t.buf.firstIndex(of: 10) else { return }
            let line = String(decoding: t.buf[t.buf.startIndex..<i], as: UTF8.self), a = line.split(separator: " ", maxSplits: 4).map(String.init)
            t.buf = Data(t.buf[(i + 1)...]); t.hello = true
            guard a.count == 5, a[0] == "OSCSYNC", a[1] == "2", let r = Int(a[2]), (16...64).contains(a[3].count) else { t.c.cancel(); return }
            t.rate = r; t.identity = a[3]; t.name = a[4]; met.append(Client(rate: r, name: a[4]))
            switch door {
            case .ask, .hold: t.waiting = true
            case .refuse(let why, let code): bye(t, why, "not_allowed", code); return
            default: arrived(t)
            }
            tell(t)
        }
        while t.buf.count >= 5 {
            let s = t.buf.startIndex, n = (1...4).reversed().reduce(0) { $0 << 8 | Int(t.buf[s + $1]) }
            guard n <= 65536 else { t.c.cancel(); return }
            guard t.buf.count >= 5 + n else { return }
            let type = t.buf[s], body = Data(t.buf[(s + 5)..<(s + 5 + n)]); t.buf = Data(t.buf[(s + 5 + n)...]); t.heard = Date()
            if t.waiting { continue }
            if type == 1, t.rate > 0 {
                heardBytes += n; tail.append(body); if tail.count > 200_000 { tail = tail.suffix(180_000) }
                if t.playing, state.phase == "on", !state.muted, state.calibration != "running" {
                    if state.targets?.speaker != false { state.speakerBytes += n }
                    if state.targets?.pod != false { state.podBytes += n }
                }
            }
            if type == 2 { obey(t, String(decoding: body, as: UTF8.self)) }
        }
    }

    private func arrived(_ t: Talk) {
        guard t.rate > 0 else { return }
        clearSelection()
        for o in talks where o !== t && o.rate > 0 { o.playing = false; bye(o, "\(t.name) took over", "replaced") }
        t.playing = true; state.source = t.name; play()
    }

    private func clearSelection() {
        guard let list = state.receivers else { return }
        for i in list.indices { state.receivers?[i].on = false }
    }

    private func endSource(_ t: Talk) {
        guard t.playing else { return }
        t.playing = false; state.source = ""; state.phase = "off"
        clearSelection()
    }

    private func canRoute(_ t: Talk) -> Bool {
        guard state.phase != "off", !t.identity.isEmpty, !t.waiting, t.listener == nil else { return false }
        if let source = talks.first(where: { $0.playing }) { return source.identity == t.identity }
        return state.simulatedSource
    }

    private func routeError(_ t: Talk, _ a: [String]) -> String? {
        if let error = state.nextRouteError { state.nextRouteError = nil; return error }
        guard canRoute(t) else { return "not_allowed" }
        guard a.count == 3, let v = Int(a[2]), (0...100).contains(v) else { return "bad_value" }
        guard let i = state.receivers?.firstIndex(where: { $0.id == a[1] }) else { return "not_found" }
        if a[0] == "rvol" { state.receivers?[i].volume = v }
        else if v == 0 || v == 1 { state.receivers?[i].on = v == 1 }
        else { return "bad_value" }
        return nil
    }

    private func play() {
        if state.phase != "off" { return }; state.startedWith = state.targets; state.phase = "connecting"; starts += 1; let n = starts, wait = warmUp
        q.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.starts == n, self.state.phase == "connecting" else { return }; self.state.phase = "on"; self.measured = false; self.talks.forEach(self.tell)
            self.q.asyncAfter(deadline: .now() + wait) { [weak self] in guard let self, self.starts == n else { return }; self.measured = true; self.talks.forEach(self.tell) }
        }
    }

    private func obey(_ t: Talk, _ c: String) {
        if t.listener != nil, c.hasPrefix("clock "), let stamp = Int64(c.dropFirst(6)) {
            let now = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
            say(t, ["clock": stamp, "t2": now, "t3": now])
            return
        }
        log.append(c); t.error = nil; if refuseNext { refuseNext = false; t.error = ("failed", "The player doesn’t answer"); t.acks += 1; tell(t); return }
        let a = c.split(separator: " ").map(String.init)
        // Only read a number for commands that take one here. A registration ID can be 32 digits.
        var v: Int { a.count > 1 ? Int(a[1]) ?? 0 : 0 }
        switch a.first {
        case "listen" where t.rate == 0 && !t.waiting && state.receivers != nil:
            if t.listener == nil {
                let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                t.listener = id
                state.receivers?.append(Receiver(id: id, name: t.name))
                talks.filter { $0 !== t }.forEach(tell)
            }
        case "on": state.message = ""; if state.phase == "off" { state.trouble = nil; state.ended = nil }; play()
        case "again" where !old: state.phase = "off"; state.trouble = nil; state.ended = nil; state.message = ""; play()
        case "off": state.phase = "off"; state.trouble = nil; state.ended = nil; state.message = ""; clearSelection()
        case "targets" where !old && state.targets != nil:
            if a.count != 3 || !["0", "1"].contains(a[1]) || !["0", "1"].contains(a[2]) {
                t.error = ("bad_value", "Invalid selection")
            } else if state.calibration == "running" {
                t.error = ("not_allowed", "Alignment in progress")
            } else {
                state.targets = Targets(speaker: a[1] == "1", pod: a[2] == "1")
            }
        case "receiver" where !old && state.receivers != nil, "rvol" where !old && state.receivers != nil:
            if let code = routeError(t, a) { t.error = (code, "Command refused") }
        case "podvol": state.pod = v
        case "speaker": state.speaker = v; state.muted = false
        case "mute" where !old: state.muted = v == 1
        case "link" where !old: state.linked = v == 1 // it only remembers it, the sums are done by whoever has the slider
        case "rear": state.rear = v == 1
        case "offset": state.offset = v
        case "latency": state.latency = v
        case "calibrate" where state.targets?.speaker == false || state.targets?.pod == false: t.error = ("not_allowed", "Select both speakers")
        case "calibrate": state.calibration = "running"; q.asyncAfter(deadline: .now() + warmUp * 3) { [weak self] in guard let self else { return }; self.state.calibration = "done"; self.state.offset = self.state.offsetAuto; self.talks.forEach(self.tell) }
        case "play" where !old: state.playing = true
        case "pause" where !old: state.playing = false
        case "toggle" where !old: state.playing.toggle()
        case "next" where !old: skip(1)
        case "prev" where !old: skip(-1)
        case "output" where !old: if state.outputs.contains(where: { $0.0 == a.last }) { state.output = a[1] } else { t.error = ("not_found", "没有这个音箱") }
        case "pod" where !old: if state.pods.contains(where: { $0.0 == a.last }) { state.pod1 = a[1] } else { t.error = ("not_found", "没有这个音箱") }
        case "scan" where !old: break
        default: t.error = ("unknown_command", "不认识的命令")
        }
        t.acks += 1; tell(t)
    }

    private func skip(_ by: Int) {
        q.asyncAfter(deadline: .now() + playerLag) { [weak self] in
            guard let self else { return }; let all = self.state.songs, at = (all.firstIndex(of: self.state.title) ?? 0) + by
            self.state.title = all[max(0, min(all.count - 1, at))]; self.state.playing = true; self.talks.forEach(self.tell)
        }
    }

    private func tell(_ t: Talk) {
        guard t.hello, !mute else { return }
        if t.waiting {
            switch door { case .ask(let code): say(t, ["phase": "waiting", "message": "去电脑上点「允许」，号码 \(code)", "code": code]); case .hold(let why): say(t, ["phase": "waiting", "message": "等一下", "reason": why]); default: break }
            return
        }
        let s = state
        var j: [String: Any] = ["phase": s.phase, "message": s.message, "podVolume": s.pod, "speakerVolume": s.speaker, "rear": s.rear, "offset": s.offset, "latency": s.latency, "source": s.source,
                                "speaker": s.outputs.first { $0.0 == s.output }?.1 ?? "", "level": 0, "err": (s.phase == "on" && measured ? s.err as Any? : nil) ?? NSNull()]
        if !old {
            if let pair = s.targets {
                j["targets"] = ["speaker": pair.speaker, "pod": pair.pod]
                if !pair.speaker || !pair.pod { j["err"] = NSNull() }
            }
            if let list = s.receivers {
                j["receivers"] = list.map { ["id": $0.id, "name": $0.name, "on": $0.on, "volume": $0.volume] as [String: Any] }
                j["canRoute"] = canRoute(t)
                if let id = t.listener { j["listener"] = id }
                else if let epoch = s.layoutEpoch { j["layoutEpoch"] = epoch }
            }
            j["host"] = ["id": id, "name": name]; j["offsetAuto"] = s.offsetAuto; if let c = s.calibration { j["calibration"] = c }; j["mute"] = s.muted; j["linked"] = s.linked; j["acks"] = t.acks; j["played"] = s.played ?? (s.phase == "on"); if let x = s.trouble { j["trouble"] = x }; if let x = s.ended { j["ended"] = x }; if let e = t.error { j["error"] = e.words; j["errorCode"] = e.code }
            j["media"] = s.player ? ["app": "player", "title": s.title, "artist": s.artist, "playing": s.playing] as [String: Any] : NSNull()
            j["outputs"] = s.outputs.map { ["id": $0.0, "name": $0.1, "on": $0.0 == s.output] as [String: Any] }
            // One that isn't on the network is not in the list, but its name is still known
            j["pods"] = s.pods.filter { s.trouble != "homepod_missing" || $0.0 != s.pod1 }.map { ["id": $0.0, "name": $0.1, "on": $0.0 == s.pod1] as [String: Any] }; j["pod"] = s.pods.first { $0.0 == s.pod1 }?.1 ?? ""
        } else { j["err"] = 0; if s.muted { j["speakerVolume"] = 0 } }
        say(t, j)
    }

    private func bye(_ t: Talk, _ why: String, _ reason: String, _ code: String? = nil) { var j: [String: Any] = ["phase": "off", "bye": true, "message": why]; if !old { j["reason"] = reason; if let code { j["errorCode"] = code } }; say(t, j); t.c.send(content: nil, isComplete: true, completion: .contentProcessed { _ in t.c.cancel() }) }

    private func say(_ t: Talk, _ j: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: j) else { return }
        d.append(10); t.c.send(content: d, completion: .contentProcessed { _ in })
    }
}
