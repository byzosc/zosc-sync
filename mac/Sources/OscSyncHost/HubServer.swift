// 收别的设备传来的声音和遥控命令，并在局域网里报到。协议见 docs/protocol.md，跟 windows/sync/Hub.cs 一致
import Foundation
import Network
import os
import OscSyncShared

/// 第一行：OSCSYNC 2 <采样率> <暗号> <名字>
struct Greeting: Equatable {
    var version = 2, rate = 0, id = "", name = ""

    static func parse(_ line: Data) -> Greeting? {
        guard line.count <= 200, var s = String(data: line, encoding: .utf8) else { return nil }; if s.hasSuffix("\r") { s.removeLast() }
        let two = s.hasPrefix("OSCSYNC 2 "), a = s.split(separator: " ", maxSplits: two ? 4 : 3, omittingEmptySubsequences: false).map(String.init)
        guard a.count == (two ? 5 : 4), a[0] == "OSCSYNC", two || a[1] == "1", a[2].allSatisfy({ ("0"..."9").contains($0) }), let r = Int(a[2]), r == 0 ? two : (8000...192_000).contains(r) else { return nil }
        if two, !Gate.good(a[3]) { return nil }
        return Greeting(version: two ? 2 : 1, rate: r, id: two ? a[3] : "", name: Gate.clean(a[a.count - 1]))
    }
}

/// 1 字节类型 + 4 字节小端长度 + 内容。半截的留到下次
struct Packets {
    static let most = 65536
    private var buf = Data()
    /// 长度不对就抛错，连接该断
    mutating func feed(_ d: Data, _ each: (UInt8, Data) -> Void) throws {
        buf.append(d); var at = buf.startIndex
        while buf.endIndex - at >= 5 {
            let n = (1...4).reduce(0) { $0 | Int(buf[at + $1]) << (8 * ($1 - 1)) }; if n > Self.most { throw HostError("包太大") }
            if buf.endIndex - at < 5 + n { break }; each(buf[at], buf[(at + 5)..<(at + 5 + n)]); at += 5 + n
        }
        if at > buf.startIndex { buf = Data(buf[at...]) }
    }
}

/// 一台连进来的设备。rate = 0：只遥控
public final class NetSource: SoundSource {
    public let name: String, id: String, rate: Int, bursty = true
    /// 两兆的缓冲，放行了才要：没点过允许的不给占内存
    public private(set) lazy var ring = Ring()
    private let st = OSAllocatedUnfairLock(initialState: (alive: true, level: Float(0)))
    public var level: Float { st.withLock { $0.level } }
    public var alive: Bool { st.withLock { $0.alive } }
    fileprivate var bye: (_ reason: String, _ why: String) -> Void = { _, _ in }
    init(_ g: Greeting) { name = g.name; id = g.id; rate = g.rate }

    /// 主机这边不要它了。reason 是给程序看的（见协议），why 是给人看的；对方收到就不会自己重连
    public func end(_ reason: String, _ why: String) { gone(); bye(reason, why) }
    fileprivate func gone() { st.withLock { $0.alive = false } }

    func take(_ d: Data) {
        var peak: Float = 0
        d.withUnsafeBytes { p in for i in stride(from: 0, to: p.count - 3, by: 4) {
            let l = Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: i, as: Int16.self))) / 32768, r = Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: i + 2, as: Int16.self))) / 32768
            ring.add(l, r); peak = max(peak, abs(l), abs(r))
        } }
        ring.commit(); let top = peak; st.withLock { $0.level = max(top, $0.level * 0.8) }
    }
}

public final class HubServer {
    public static let port: UInt16 = 8791, service = "_oscsync._tcp"
    /// 同时最多连多少，总数和每个地址，三样分开算：放行了的；等着点允许的；还没打招呼的。
    /// 还没打招呼的满了，是请最早来的走，不是不让新的进：不然陌生设备占着不说话，允许过的手机就连招呼都打不上。本机、Tailscale 来的不算在里面
    static let most = 64, mostEach = 16, asking = 16, askingEach = 4, silent = 24, silentEach = 8

    public let gate: Gate
    var group: SpeakerGroup?
    var reportTo: ((NetSource) -> [String: Any])?
    public var arrived: (NetSource) -> Void = { _ in }
    var departed: (NetSource) -> Void = { _ in }
    /// 做一条命令；没做成返回为什么
    public var command: (String) -> Fault? = { _ in nil }
    /// 报给对方的状态，不带回执
    public var state: () -> [String: Any] = { [:] }
    public var log: (String) -> Void = { _ in }
    /// 报到用的名字；nil 是没在报到
    public var announced: (String?) -> Void = { _ in }
    /// 开着开着坏了
    public var broken: (String) -> Void = { _ in }
    /// 系统没让用本地网络：监听着，但报不了到，别的设备找不到这台 Mac
    public var denied: () -> Void = {}
    var trust: (NWEndpoint?, NWEndpoint?) -> Trust = { Trust.of($0, $1) }, ours: (NWEndpoint) -> Bool = Trust.ours
    var greetSeconds = 5.0, idleSeconds = 10.0

    private var listener: NWListener?, guests: [ObjectIdentifier: Guest] = [:], sweeper: DispatchSourceTimer?, asleep = false, awake: NSObjectProtocol?
    private let q = DispatchQueue(label: "oscsync.hub", qos: .userInitiated)
    /// 开关、顶替要停引擎，会卡一两秒，不占收声音的那条队
    fileprivate let work = DispatchQueue(label: "oscsync.work", qos: .userInitiated)
    public private(set) var bound: UInt16 = 0

    public init(_ g: Gate) {
        gate = g
        gate.forgotten = { [weak self] id in
            guard let self else { return }
            self.q.async {
                self.group?.forget(id)
                for g in self.guests.values where g.who?.id == id {
                    g.drop("not_allowed", W("This Mac no longer allows this device"), code: "refused")
                }
            }
        }
    }
    /// 等着点允许时说的那一行
    static func waiting(_ s: String, _ code: String?, _ why: String) -> [String: Any] { var j: [String: Any] = ["phase": "waiting", "message": s]; if let code { j["code"] = code }; if !why.isEmpty { j["reason"] = why }; return j }
    /// 测试用：把本机也当局域网里的陌生设备，走一遍点允许
    public func alwaysAsk() { trust = { _, _ in .ask }; ours = { _ in false } }

    /// loopback：只给本机连，测试用（不碰防火墙，也不在局域网里报到）
    public func start(port: UInt16 = HubServer.port, name: String? = nil, loopback: Bool = false) throws {
        close()
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.enableKeepalive = true; tcp.keepaliveIdle = 20; let p = NWParameters(tls: nil, tcp: tcp); p.allowLocalEndpointReuse = true
        (p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4 // 跟 Windows 一致，公网 IPv6 地址根本连不进来
        let at = NWEndpoint.Port(rawValue: port)!
        if loopback { p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: at) }
        let l = try loopback ? NWListener(using: p) : NWListener(using: p, on: at)
        if !loopback {
            l.service = NWListener.Service(name: name, type: Self.service, txtRecord: NWTXTRecord(["v": "2", "id": gate.hostId, "os": "mac"]))
            l.serviceRegistrationUpdateHandler = { [weak self] c in if case .add(.service(let n, _, _, _)) = c { self?.announced(n) } else { self?.announced(nil) } }
        }
        let ready = DispatchSemaphore(value: 0), result = OSAllocatedUnfairLock(initialState: (settled: false, bad: NWError?.none))
        l.stateUpdateHandler = { [weak self, weak l] s in
            let first: Bool, bad: NWError?
            switch s {
            case .ready: bad = nil; self?.bound = l?.port?.rawValue ?? 0
            case .waiting(let e) where HostFinder.denied(e): bad = e; self?.denied() // 没给「本地网络」：报不了到。给了以后它自己不一定会醒，由外面隔一阵重开
            case .failed(let e): bad = e; if HostFinder.denied(e) { self?.denied() }
            default: return
            }
            first = result.withLock { r in let f = !r.settled; r.settled = true; if f { r.bad = bad }; return f }
            if first { ready.signal() } else if let bad { self?.broken(bad.localizedDescription) }
        }
        l.newConnectionHandler = { [weak self] c in self?.greet(c) }
        l.start(queue: q); let late = ready.wait(timeout: .now() + 5) == .timedOut, bad = result.withLock { $0.bad }
        if late || bad != nil { l.close(on: q); throw bad.map(HostFinder.denied) == true ? HostError(W("ZoscSync isn’t allowed to use the local network"), .noNetworkAccess) : HostError(bad == .posix(.EADDRINUSE) ? W("Another program is using port \(String(port)). Close it and ZoscSync takes over by itself") : W("Other devices can’t connect right now")) }
        q.sync {
            listener = l; asleep = false; let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200)); t.setEventHandler { [weak self] in self?.gate.sweep() }; t.resume(); sweeper = t // 等着允许的走了，卡片要自己收
        }
    }

    /// 等端口真的放开了才回来，见 NWListener.close
    private func close() { q.sync { () -> NWListener? in let l = listener; listener = nil; sweeper?.cancel(); sweeper = nil; return l }?.close(on: q) }
    /// wait：最多等这么久，让那句再见发出去（退出程序时用）
    public func stop(wait: Double = 0) {
        close(); gate.shut(); let n = q.sync { for g in guests.values { g.drop("turned_off", W("Turned off on this Mac")) }; return guests.count }
        if n > 0, wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
    /// Mac 要睡了：直接断开、不说再见，对方会当成断线，自己一直重连到 Mac 醒来。睡着之前这一会儿也不再收
    public func sleep() { q.sync { asleep = true; for g in guests.values { g.finish() } }; 
        // 没睡成的话，一分钟后照常。真睡过的（墙上的钟比醒着的钟多走了）不算，等开盖那声
        let up = Clock.nanos(), all = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); q.asyncAfter(deadline: .now() + 60) { if Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - all) - (Clock.nanos() - up) < 5_000_000_000 { self.asleep = false } }
    }
    public func wake() { q.async { self.asleep = false } }
    public var count: Int { q.sync { guests.count } }

    // Roster and playback transitions can arrive together on different queues.
    // Read current per-connection state after the burst, without waiting for a
    // heartbeat. Never call back into the group on the thread changing it.
    private var refreshPending = false
    func refreshPanels() {
        q.async { [weak self] in
            guard let self, !refreshPending else { return }
            refreshPending = true
            q.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                guard let self else { return }
                refreshPending = false
                for guest in guests.values { guest.refreshPanel() }
            }
        }
    }

    private func greet(_ c: NWConnection) {
        if asleep { c.cancel(); return }; let from = Trust.text(c.endpoint), g = Guest(c, self, q, from, ours: ours(c.endpoint))
        if !g.ours { let l = guests.values.filter { $0.silent && !$0.ours }, same = l.filter { $0.from == from }; (same.count >= Self.silentEach ? same : l.count >= Self.silent ? l : []).min { $0.born < $1.born }?.finish() }
        guests[ObjectIdentifier(g)] = g; g.start(); company()
    }
    /// 还有位子给等着点允许的吗
    fileprivate func seat(for g: Guest) -> Bool { let l = guests.values.filter { $0.asking }; return l.count < Self.asking && l.filter { $0.from == g.from }.count < Self.askingEach }
    /// 还有位子给放行了的吗
    fileprivate func room(for g: Guest) -> Bool { let l = guests.values.filter { $0.admitted }; return l.count < Self.most && l.filter { $0.from == g.from }.count < Self.mostEach }
    fileprivate func left(_ g: Guest) { guests[ObjectIdentifier(g)] = nil; company() }
    /// 有人连着时别让系统把我们调慢（状态要每半秒报一次）；Mac 该睡照样睡
    private func company() {
        if guests.isEmpty { if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil } } else if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "有设备连着") }
    }
}

/// 一条连接：打招呼 → 认人 → 收声音、听命令、每半秒报状态
private final class Guest {
    let c: NWConnection, from: String, ours: Bool, born = Clock.nanos(); private unowned let hub: HubServer; private let q: DispatchQueue
    private enum Stage { case greeting, asking, live, over }
    private var stage = Stage.greeting, head = Data(), packets = Packets(), heard = Clock.nanos(), timer: DispatchSourceTimer?, unsent = 0, acks = 0, fault: Fault?, gone = false
    /// 排着的命令：最多几十条；同一个滑条只留最后一个值，它顶掉的也算办过
    private struct Job {
        let command: String
        let slider: Substring?
        var count = 1
        var overflow = false
    }
    private var jobs: [Job] = [], working = false
    private(set) var who: NetSource?, admitted = false

    /// 还没打招呼；在等着点允许
    var silent: Bool { stage == .greeting }
    var asking: Bool { stage == .asking }

    init(_ c: NWConnection, _ hub: HubServer, _ q: DispatchQueue, _ from: String, ours: Bool) { self.c = c; self.hub = hub; self.q = q; self.from = from; self.ours = ours }
    private func since(_ t: Int64) -> Double { Double(Clock.nanos() - t) / 1e9 }

    func start() {
        c.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            // 地址要等连上才看得全；不是家里的，一个字都不听
            switch s { case .ready: if self.hub.trust(self.c.endpoint, self.c.currentPath?.localEndpoint) == .refuse { self.finish() } else { self.read() }; case .failed: self.finish(); case .cancelled: self.leave(); default: break }
        }
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(20)); t.setEventHandler { [weak self] in self?.tick() }; t.resume(); timer = t
        c.start(queue: q)
    }

    /// 说完再见还要接着收一秒：对方可能还在传声音，不收的话连接会被重置，那句再见就到不了
    private func read() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 17) { [self] d, _, end, e in
            if let d, stage != .over { heard = Clock.nanos(); do { try take(d) } catch { finish(); return } }
            if end || e != nil { if stage == .over { c.cancel() } else { leaveJobs(); finish() } } else { read() }
        }
    }

    private func take(_ d: Data) throws {
        guard stage == .greeting else { return try eat(d) }
        head.append(d); guard let i = head.firstIndex(of: 10) else { if head.count > 200 { throw HostError("招呼太长") }; return }
        guard let g = Greeting.parse(Data(head[..<i])) else { throw HostError("招呼看不懂") }
        let rest = Data(head[(i + 1)...]); head = Data(); let n = NetSource(g); who = n; n.bye = { [weak self] r, w in guard let self else { return }; self.q.async { self.drop(r, w) } }
        if hub.trust(c.endpoint, c.currentPath?.localEndpoint) == .direct { live() }
        else if g.id.isEmpty { drop("too_old", W("This version is too old. Update it, then connect again")); return }
        else {
            // 等允许的座位满了，已经允许过的仍能进。照常走 gate.check 和放行后的名额限制。
            guard hub.gate.known(g.id) || hub.seat(for: self) else { finish(); return }
            stage = .asking; tick()
        }
        if !rest.isEmpty { try eat(rest) }
    }

    /// 还没点允许时传来的声音直接扔掉，不存着
    private func eat(_ d: Data) throws {
        try packets.feed(d) { t, p in
            guard stage == .live, let who else { return }
            if t == 1 { if who.rate > 0 { who.take(p) } } else if t == 2 {
                let cmd = String(decoding: p.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if cmd.hasPrefix("clock "), let group = hub.group, group.listening(who) {
                    let read = Clock.nanos() / 1000
                    if let t1 = Int64(cmd.dropFirst(6)), t1 >= 0 {
                        say(["clock": t1, "t2": read, "t3": Clock.nanos() / 1000])
                    }
                } else { queue(cmd) }
            }
        }
    }

    private static let sliders: Set<Substring> = ["podvol", "speaker", "offset"]
    private static let settings: Set<Substring> = ["latency", "rear", "mute", "link", "output", "pod"]
    private static func sliderKey(_ command: String) -> Substring? {
        let verb = command.prefix { $0 != " " }
        if sliders.contains(verb) { return verb }
        guard verb == "rvol" else { return nil }
        // Only coalesce well-formed volume changes for the same registration.
        let parts = command.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, (8...32).contains(parts[1].utf8.count),
              parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let v = Int(parts[2]), (0...100).contains(v), String(v) == parts[2] else { return nil }
        return command[..<parts[1].endIndex]
    }
    private func queue(_ s: String) {
        var job = Job(command: s, slider: Self.sliderKey(s))
        if let key = job.slider {
            // Stop at any non-slider. The level before an enable/disable or
            // source change must be applied before that command.
            for i in jobs.indices.reversed() {
                guard !jobs[i].overflow, let other = jobs[i].slider else { break }
                if key != other { continue }
                let count = jobs.remove(at: i).count
                if i < jobs.count { jobs[i].count += count } else { job.count += count }
                break
            }
        } else if let last = jobs.last, !last.overflow {
            let verb = s.prefix { $0 != " " }
            if Self.settings.contains(verb), last.command.prefix(while: { $0 != " " }) == verb {
                job.count += jobs.removeLast().count
            }
        }
        if jobs.count >= 32 {
            // Retire a rejected tail only after the preceding work finished.
            jobs[jobs.count - 1].count += 1
            jobs[jobs.count - 1].overflow = true
            return
        }
        jobs.append(job)
        next()
    }
    private let slots = DispatchSemaphore(value: 10)
    // Confined to the connection queue. Listeners discard PCM until they have
    // seen their own selected state, even when their clocks are already synced.
    private var audioAnnounced = false
    private func deliver(_ packet: Data) {
        let flush = packet.count < 32
        if !flush, slots.wait(timeout: .now()) != .success { return }
        q.async { [weak self, slots] in
            guard let self, stage == .live else { if !flush { slots.signal() }; return }
            if !flush, !audioAnnounced {
                // Enqueue the state on this same connection before its first
                // audio block. Never wait for the half-second periodic report.
                report(beforeAudio: true)
                guard stage == .live, audioAnnounced else { slots.signal(); return }
            }
            c.send(content: packet, completion: .contentProcessed { _ in if !flush { slots.signal() } })
            if flush {
                report()
                audioAnnounced = false
            }
        }
    }
    private func perform(_ cmd: String, peer: NetSource) -> Fault? {
        if let group = hub.group, let k = cmd.split(separator: " ").first {
            if k == "listen" {
                guard cmd == "listen" else { return Fault("bad_value", "listen") }
                return group.listen(peer) { [weak self] in self?.deliver($0) }
            }
            if k == "receiver" || k == "rvol" { return group.change(cmd, from: peer) }
        }
        return hub.command(cmd)
    }
    private func next() {
        guard stage == .live, !working, !jobs.isEmpty else { return }; working = true; let j = jobs.removeFirst()
        guard let who else { return }
        hub.work.async { [self, hub] in
            let f = withExtendedLifetime(hub) { perform(j.command, peer: who) }
            q.async { [self] in
                working = false
                guard stage == .live else { return }
                acks += j.count
                fault = j.overflow ? Fault("busy", W("Still busy with earlier commands")) : f
                report(); next()
            }
        }
    }

    /// 发完几条命令就断开的（命令行、快捷指令都这样）：说过的照样办完
    private func leaveJobs() { guard stage == .live, !jobs.isEmpty else { return }; let l = jobs.map(\.command); jobs = []; hub.work.async { [hub] in l.forEach { _ = hub.command($0) } } }

    private func live() {
        guard let who else { return }; if !hub.room(for: self) { finish(); return }; stage = .live; admitted = true; heard = Clock.nanos(); hub.log("设备接进来了\(who.rate > 0 ? "，\(who.rate)Hz" : "，只遥控")")
        if who.rate > 0 { _ = who.ring; hub.work.async { [hub] in hub.arrived(who) } }; report()
    }

    private func tick() {
        switch stage {
        case .greeting: if since(born) > hub.greetSeconds { finish() }
        case .asking:
            guard let who else { return }
            switch hub.gate.check(who.id, who.name, from, sound: who.rate > 0) {
            case .enter: live()
            case .wait(let s, let code, let why): say(HubServer.waiting(s, code, why))
            case .no(let s, let w): drop("not_allowed", s, code: w)
            }
        case .live:
            if let who, who.rate > 0, since(heard) > hub.idleSeconds { finish(); return } // 遥控的平时不说话，不能算超时
            report()
        case .over: break
        }
    }

    func refreshPanel() {
        // Listener state stays ordered with its own PCM and flush messages.
        guard stage == .live, let who, who.alive, hub.group?.listening(who) != true else { return }
        report()
    }

    private static func permitsAudio(_ state: [String: Any]) -> Bool {
        guard let id = state["listener"] as? String, state["phase"] as? String == "on",
              state["mute"] as? Bool != true, state["calibration"] as? String != "running",
              let rows = state["receivers"] as? [[String: Any]] else { return false }
        return rows.contains { $0["id"] as? String == id && $0["on"] as? Bool == true }
    }
    private func report(beforeAudio: Bool = false) {
        var j = who.flatMap { hub.reportTo?($0) } ?? hub.state()
        audioAnnounced = Self.permitsAudio(j)
        // A pending packet can outlive a selection or an engine. Do not send
        // it, or an extra status for each packet, during that transition.
        if beforeAudio && !audioAnnounced { return }
        j["acks"] = acks
        if let fault { j["error"] = fault.text; j["errorCode"] = fault.code }
        say(j)
    }

    private static func line(_ j: [String: Any]) -> Data { ((try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)) + Data([10]) }
    private func say(_ j: [String: Any]) {
        if unsent > 1 << 18 { finish(); return } // 对方不收，别一直攒着
        let d = Self.line(j); unsent += d.count; c.send(content: d, completion: .contentProcessed { [weak self] _ in self?.unsent -= d.count })
    }

    /// 告诉对方为什么，关掉自己这头，再收一秒
    func drop(_ reason: String, _ why: String, code: String? = nil) {
        guard stage != .over else { return }; over(); let c = c; var j: [String: Any] = ["phase": "off", "bye": true, "reason": reason, "message": why]; if let code { j["errorCode"] = code }
        c.send(content: Self.line(j), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        q.asyncAfter(deadline: .now() + 1) { c.cancel() }
    }
    func finish() { over(); c.cancel() }
    private func over() {
        guard stage != .over else { return }
        stage = .over; timer?.cancel(); timer = nil; jobs = []
        if let who {
            who.gone()
            hub.group?.leave(who)
            if admitted, who.rate > 0 { hub.departed(who) }
        }
    }
    /// 真的断干净了才让出位子：说再见的那一秒也占着
    private func leave() { over(); if gone { return }; gone = true; hub.left(self) }
}

/// 命令没做成：给程序看的短码，给人看的话
public struct Fault: Equatable, Error { public let code: String, text: String; public init(_ c: String, _ t: String) { code = c; text = t } }

extension NWListener {
    /// 关掉，等系统真的把端口放开（多半几毫秒，最多等两秒）：cancel() 自己不等，马上在同一个端口上再开会撞上自己。别在它自己那条队上调
    func close(on q: DispatchQueue) {
        let gone = DispatchSemaphore(value: 0); q.sync { stateUpdateHandler = { if case .cancelled = $0 { gone.signal() } }; newConnectionHandler = { $0.cancel() }; if case .cancelled = state { gone.signal() } }; cancel(); _ = gone.wait(timeout: .now() + 2)
    }
}
