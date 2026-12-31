// 假主机：只在本机开个端口，按测试要的样子说话。不碰局域网、不碰声卡
import Foundation
import Network
import os
import XCTest
@testable import OscSyncShared

/// 每个进程用自己的一份设置，几个测试一起跑也不串
let testSuite = "oscsync-tests-\(getpid())"

final class FakeHost {
    struct Seen { var greetings: [String] = [], commands: [String] = [], pcm = Data(), packets = 0, open = 0, beforeConfirmation = 0 }
    enum Manner {
        /// 正常主机。acks：回不回执
        case normal(acks: Bool)
        /// 先说等着点允许，allow() 之后才放行
        case asks
        /// 说一句就再也不吭声
        case freezes
        /// 接了就挂，一句话不说
        case hangsUp
        /// 接了、报状态，但从不收对方的数据
        case deaf
        /// 接了，过这么多秒才说第一句
        case deafAtFirst(Double)
    }
    var manner: Manner
    var refuse: (String) -> String? = { _ in nil }
    // Tests change fields from the main actor while the network queue takes
    // snapshots. Hold the same lock through subscript writes, including readback.
    private let fieldLock = NSLock()
    private var fieldValues: [String: Any] = ["phase": "on", "podVolume": 30, "speakerVolume": 8]
    var fields: [String: Any] {
        get { fieldLock.withLock { fieldValues } }
        set { fieldLock.withLock { fieldValues = newValue } }
        _modify {
            fieldLock.lock()
            defer { fieldLock.unlock() }
            yield &fieldValues
        }
    }
    /// 命令过多久才办完
    var slow = 0.0
    // Delay only the reply, after stamping both host times. Set before start.
    var firstClockReplyDelay = 0.0
    // Deliver listener traffic in a deterministic order, before the clock
    // reply on the same TCP connection. Set before starting the host.
    var beforeFirstClockReply: ((Guest, Int64) -> Void)?
    var ignoreTargets = false
    private var resetNextSource = false
    private var newLayout: String?
    func replaceLayoutOnNextSource() {
        q.sync { newLayout = String(repeating: "b", count: 32) }
    }
    /// 先让遥控/探路看到只选 HomePod，真正声源到达时模拟重启，恢复默认双开。
    func resetOutputsOnNextSource(delay: Double) {
        q.sync { resetNextSource = true; slow = delay }
    }
    // 状态广播先反映了新勾选，当前连接的命令还没有回执。
    func reportPodBeforeAck() {
        q.sync {
            fields["targets"] = ["speaker": false, "pod": true]
            guests.values.forEach { $0.report() }
        }
    }
    /// 还没问到它：为什么在等（见协议 waiting 的 reason）。nil 就是已经在问，带着号码
    var hold: String?

    private let q = DispatchQueue(label: "fakehost"), seen = OSAllocatedUnfairLock(initialState: Seen()); private var l: NWListener?, guests: [ObjectIdentifier: Guest] = [:], allowed = false
    /// 跟真主机一样：谁在传声音就报谁；传的走了，就报关着。fields 里写了 source 就照写的报
    private var playing: ObjectIdentifier?, played = false
    private(set) var port: UInt16 = 0
    var log: Seen { seen.withLock { $0 } }
    init(_ m: Manner = .normal(acks: true)) { manner = m }

    func start(port: UInt16 = 0) throws {
        let p = NWParameters.tcp; p.allowLocalEndpointReuse = true; p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port == 0 ? .any : .init(rawValue: port)!)
        let l = try NWListener(using: p), up = DispatchSemaphore(value: 0); l.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        l.newConnectionHandler = { [weak self] c in guard let self else { return }; let g = Guest(c, self); self.guests[ObjectIdentifier(g)] = g; g.start(self.q) }
        l.start(queue: q); guard up.wait(timeout: .now() + 3) == .success else { throw XCTSkip("开不了本机端口") }; self.l = l; self.port = l.port!.rawValue
    }
    var endpoint: NWEndpoint { .hostPort(host: .ipv4(.loopback), port: .init(rawValue: port)!) }
    func stop() { q.sync { l?.cancel(); l = nil; guests.values.forEach { $0.c.forceCancel() }; guests = [:]; playing = nil } }
    /// 掐断现有的连接，端口还开着
    func cut() { q.sync { guests.values.forEach { $0.c.forceCancel() }; guests = [:]; playing = nil } }
    func allow() { q.sync { allowed = true } }
    /// v2 接收扩展。测两只不同起点的钟，探时不走回执。
    private static func hostTime() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1000) + 9_000_000_000 }
    func selectSpeaker(_ on: Bool, volume: Any = 30, sameName: Bool = false) { q.sync {
        var rows: [[String: Any]] = [["id": "abcd1234", "on": on, "name": "Probe", "volume": volume]]
        if sameName { rows.insert(["id": "deadbeef", "on": true, "name": "Probe", "volume": 2], at: 0) }
        fields["receivers"] = rows
        guests.values.forEach { $0.report() }
    } }
    func audio(after us: Int64, stream: Int = 1, frame: Int = 0) { q.sync {
        let pcm = Data(repeating: 32, count: 1408).base64EncodedString()
        guests.values.filter { $0.listener }.forEach { $0.say(["stream": stream, "frame": frame, "at": Self.hostTime() + us, "pcm": pcm]) }
    } }
    // Two seconds on the wire, independent of how fast the test can enqueue.
    func speakerSignal(_ value: Int16, stream: Int) { q.sync {
        let start = Self.hostTime() + 900_000
        let pcm = [Int16](repeating: value.littleEndian, count: 704).withUnsafeBytes { Data($0) }.base64EncodedString()
        for packet in 0..<251 {
            let frame = Int64(packet * 352)
            let at = start + frame * 1_000_000 / 44_100
            guests.values.filter { $0.listener }.forEach { $0.say(["stream": stream, "frame": frame, "at": at, "pcm": pcm]) }
        }
    } }
    func flushAudio() { q.sync { guests.values.filter { $0.listener }.forEach { $0.say(["flush": true]) } } }
    func bye(_ reason: String?, _ say: String, code: String? = nil) { q.sync { guests.values.forEach { g in var j: [String: Any] = ["phase": "off", "bye": true, "message": say]; if let reason { j["reason"] = reason }; if let code { j["errorCode"] = code }; g.say(j); g.quiet = true } } }

    final class Guest {
        fileprivate var listener = false
        private var needsConfirmation = false
        let c: NWConnection; unowned let h: FakeHost; var buf = Data(), greeted = false, name = "", acks = 0, error: String?, quiet = false, timer: DispatchSourceTimer?
        init(_ c: NWConnection, _ h: FakeHost) { self.c = c; self.h = h }
        func start(_ q: DispatchQueue) { c.stateUpdateHandler = { [weak self] s in if case .cancelled = s { self?.timer?.cancel() } else if case .failed = s { self?.timer?.cancel() } }; c.start(queue: q); h.seen.withLock { $0.open += 1 }; read() }
        func say(_ j: [String: Any]) { if quiet { return }; c.send(content: try! JSONSerialization.data(withJSONObject: j) + Data([10]), completion: .contentProcessed { _ in }) }
        func gone() { if h.playing == ObjectIdentifier(self) { h.playing = nil } }
        var asks: Bool { if case .asks = h.manner { return !h.allowed }; return false }
        func report() {
            if asks { say(h.hold.map { ["phase": "waiting", "message": "等一下", "reason": $0] } ?? ["phase": "waiting", "message": "去电脑上点「允许」，号码 1234", "code": "1234"]); return }
            var j = h.fields; if j["source"] == nil, let p = h.playing, let g = h.guests[p] { j["source"] = g.name } else if j["source"] == nil, h.played { j["phase"] = "off" }
            if listener { j["listener"] = "abcd1234"; j["canRoute"] = false }
            else if j["receivers"] != nil, j["canRoute"] == nil { j["canRoute"] = h.playing == ObjectIdentifier(self) }
            if case .normal(acks: false) = h.manner {} else { j["acks"] = acks; if let error { j["error"] = error } }; say(j); if case .freezes = h.manner { quiet = true }
        }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] d, _, end, e in
                guard let self else { return }
                if let d { buf.append(d) }
                if !greeted, let i = buf.firstIndex(of: 10) {
                    let line = String(decoding: buf[..<i], as: UTF8.self); buf = Data(buf[(i + 1)...]); greeted = true; h.seen.withLock { $0.greetings.append(line) }
                    let w = line.split(separator: " ", maxSplits: 4).map(String.init); if w.count == 5 { name = w[4]; if w[2] != "0", !asks { h.playing = ObjectIdentifier(self); h.played = true } }
                    if h.playing == ObjectIdentifier(self), let epoch = h.newLayout {
                        h.fields["layoutEpoch"] = epoch; h.newLayout = nil
                    }
                    if h.resetNextSource, h.playing == ObjectIdentifier(self) {
                        h.resetNextSource = false; needsConfirmation = true
                        h.fields["targets"] = ["speaker": true, "pod": true]
                    }
                    if case .hangsUp = h.manner { c.cancel(); return }
                    var wait = 0.1; if case .deafAtFirst(let s) = h.manner { wait = s } else { report() }; let t = DispatchSource.makeTimerSource(queue: h.q); t.schedule(deadline: .now() + wait, repeating: 0.1); t.setEventHandler { [weak self] in self?.report() }; t.resume(); timer = t
                    if case .deaf = h.manner { return }
                }
                while greeted, buf.count >= 5 {
                    let b = buf.startIndex, n = (1...4).reduce(0) { $0 | Int(self.buf[b + $1]) << (8 * ($1 - 1)) }; if buf.count < 5 + n { break }
                    let t = buf[b], p = Data(buf[(b + 5)..<(b + 5 + n)]); buf = Data(buf[(b + 5 + n)...])
                    if t == 1 {
                        let unsafe = needsConfirmation
                        h.seen.withLock { $0.pcm.append(p); $0.packets += 1; if unsafe { $0.beforeConfirmation += 1 } }
                    } else {
                        let s = String(decoding: p, as: UTF8.self); h.seen.withLock { $0.commands.append(s) }
                        if listener, s.hasPrefix("clock "), let t = Int64(s.dropFirst(6)) {
                            let read = FakeHost.hostTime()
                            if let before = h.beforeFirstClockReply {
                                h.beforeFirstClockReply = nil
                                before(self, read)
                            }
                            let reply = ["clock": t, "t2": read, "t3": FakeHost.hostTime()]
                            let delay = h.firstClockReplyDelay
                            if delay > 0 {
                                h.firstClockReplyDelay = 0
                                h.q.asyncAfter(deadline: .now() + delay) { [weak self] in self?.say(reply) }
                            } else { say(reply) }
                            continue
                        }
                        h.q.asyncAfter(deadline: .now() + h.slow) { [weak self] in
                            guard let self else { return }
                            error = h.refuse(s); acks += 1
                            if s == "listen", h.fields["receivers"] != nil, error == nil { listener = true }
                            let a = s.split(separator: " ")
                            if error == nil, a.count == 3, a[1] == "abcd1234",
                               h.playing == ObjectIdentifier(self),
                               var rows = h.fields["receivers"] as? [[String: Any]],
                               let row = rows.firstIndex(where: { $0["id"] as? String == "abcd1234" }) {
                                if a[0] == "rvol", let level = Int(a[2]), (0...100).contains(level) {
                                    rows[row]["volume"] = level
                                } else if a[0] == "receiver" {
                                    rows[row]["on"] = a[2] == "1"
                                }
                                h.fields["receivers"] = rows
                                h.guests.values.forEach { $0.report() }
                            }
                            if !h.ignoreTargets, error == nil, a.count == 3, a[0] == "targets", h.fields["targets"] != nil {
                                h.fields["targets"] = ["speaker": a[1] == "1", "pod": a[2] == "1"]
                                if s == "targets 0 1" { needsConfirmation = false }
                                if a[1] != "1" || a[2] != "1" { h.fields["err"] = NSNull() }
                            }
                            if error == nil, a.count == 2, let v = Double(a[1]) {
                                switch a[0] {
                                case "podvol": h.fields["podVolume"] = v
                                case "speaker": h.fields["speakerVolume"] = v
                                case "link": if h.fields["linked"] != nil { h.fields["linked"] = v == 1 }
                                case "mute", "rear": h.fields[String(a[0])] = v == 1
                                case "latency", "offset": h.fields[String(a[0])] = v
                                default: break
                                }
                            }
                            report()
                        }
                    }
                }
                if end || e != nil { gone(); timer?.cancel(); c.cancel() } else { read() }
            }
        }
    }
}

/// 假的“找主机”：想让它找到什么就塞什么
final class FakeFinder: HostSearch {
    var onFound: ([HostFinder.Host]) -> Void = { _ in }, onStatus: (HostFinder.Status) -> Void = { _ in }; private(set) var starts = 0
    /// 像真的那样：什么都没找到就不吭声
    var mute = false
    var hosts: [HostFinder.Host] = [] { didSet { if !mute { onFound(hosts) } } }
    func start() { starts += 1; if !hosts.isEmpty { onFound(hosts) } }
    func stop() {}
}

/// 假的网络变化
final class FakePath: PathWatcher {
    private var q: DispatchQueue?, f: ((NetPath) -> Void)?
    /// 一开始就报的那张
    var first = NetPath(up: true, key: "wifi-a")
    func start(on q: DispatchQueue, _ changed: @escaping (NetPath) -> Void) { self.q = q; f = changed; go(first) }
    func stop() { f = nil }
    func go(_ p: NetPath) { q?.async { self.f?(p) } }
}

extension XCTestCase {
    /// 等到成立为止；等不到就算没过
    func until(_ what: String, _ seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) {
        let end = Date().addingTimeInterval(seconds); while !ok() { if Date() > end { XCTFail("没等到：\(what)", file: file, line: line); return }; Thread.sleep(forTimeInterval: 0.01) }
    }
}
