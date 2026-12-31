// 往 HomePod 发声音（AirPlay 2 实时流）。照 windows/sync/AirPlay.cs 移植，那份在真 HomePod 上跑通过（来自 AirBridge，Apache-2.0，见 NOTICE）。
// 约定：第 n 个采样在 t0 + (n + latency) / 44100 这个时刻响（再加 HomePod 自己固定的一点延迟）。
import CryptoKit
import Darwin
import Foundation
import os

public final class AirPlaySender {
    public static let rate = 44100, frames = Alac.frames
    private static let backlog = 2048

    public let latency: Int
    public var log: (String) -> Void = { _ in }
    /// 断了，只报一次，在别的线程上
    public var dead: (String) -> Void = { _ in }

    private struct Live { var running = false, closed = false, begun = false, sent: Int64 = 0, lost = 0, heard: Int64 = 0 }
    private let live = OSAllocatedUnfairLock(initialState: Live())
    public var sent: Int64 { live.withLock { $0.sent } }
    public var lostAsked: Int { live.withLock { $0.lost } }
    private var running: Bool { live.withLock { $0.running } }
    /// 还连着
    public var alive: Bool { running }

    private let host: String, port: Int
    private var tcp: Sock!, event: Sock?, audio: Sock!, control: Sock!, timing: Sock!
    private var podAudio = sockaddr_in(), podControl = sockaddr_in(), localIp = ""
    private let sessionId = Int(UInt32.random(in: 1...UInt32.max)), remote = UInt32.random(in: 0...UInt32.max), uuid = UUID().uuidString
    private let dacp = (0..<8).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined()
    private let mac = (0..<6).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined(separator: ":")
    private var wall0: Int64 = 0, nano0: Int64 = 0, t0: Int64 = 0

    // 控制通道：写要排队（音量、心跳、收尾来自不同线程），读只有一条线程
    private let wlock = NSLock(); private var cseq = 0, sealer: Sealer?
    private var rx = RtspReader(), eventKeys: (SymmetricKey, SymmetricKey)?
    // 声音
    private var voice: Aead!, seq = UInt16.random(in: 0...UInt16.max), sendFails = 0
    private let blk = NSLock(); private var back = [[UInt8]](repeating: [], count: backlog), backSeq = [Int](repeating: -1, count: backlog)

    public init(host: String, port: Int, latency: Int) { self.host = host; self.port = port; self.latency = latency }
    deinit { shutAll() }

    // MARK: 连接

    public func connect() throws {
        do { try reach() } catch let e as HostError where e.kind != .other { throw e } catch { log("没连上：\(error.localizedDescription)"); throw HostError(W("HomePod didn’t answer"), .podLost) }
    }
    private func reach() throws {
        let to = try Sock.address(host, port)
        do { let s = try Sock.tcp(to, seconds: 6); try gate.withLock { tcp = s; if live.withLock({ $0.closed }) { throw HostError("") } } } catch { throw HostError(W("HomePod didn’t answer"), .podLost) }
        let me = tcp.local.sin_addr; localIp = Sock.text(me)
        audio = try Sock.udp(on: me); control = try Sock.udp(on: me); timing = try Sock.udp(on: me)
        wall0 = Clock.wallMicros(); nano0 = Clock.nanos(); if !live.withLock({ l in if !l.closed { l.running = true }; return l.running }) { throw HostError(W("HomePod didn’t answer"), .podLost) }
        spawn("timing") { [weak self, timing] in while let s = self, s.running { s.answerTime(timing!) } } // HomePod 在 SETUP 过程中就会来对时，必须先开着
        spawn("control") { [weak self, control] in var last = [Int64](repeating: 0, count: Self.backlog); while let s = self, s.running { s.resend(control!, &last) } }

        try pair()
        _ = try need(rtsp("GET", "/info"), "GET /info")
        let session: [String: Any] = [
            "deviceID": mac, "sessionUUID": uuid, "timingPort": timing.port, "timingProtocol": "NTP", "isMultiSelectAirPlay": true, "groupContainsGroupLeader": false, "macAddress": mac,
            "model": "iPhone14,3", "name": "ZoscSync", "osBuildVersion": "20F66", "osName": "iPhone OS", "osVersion": "16.5", "senderSupportsRelay": false, "sourceVersion": "690.7.1", "statsCollectionEnabled": false,
        ]
        var d = try plist(need(rtsp("SETUP", uri, session, seconds: 8), "SETUP session"))
        if let p = d["eventPort"] as? Int, p > 0 {
            var a = to; a.sin_port = in_port_t(truncatingIfNeeded: p).bigEndian
            do { let s = try Sock.tcp(a, seconds: 5); gate.withLock { event = s } } catch { throw HostError(W("HomePod didn’t answer"), .podLost) }
            spawn("event", .utility) { [weak self, event] in self?.eventLoop(event!) }
        }
        _ = try rtsp("RECORD", uri)
        let stream: [String: Any] = [
            "audioFormat": 0x40000, "audioMode": "default", "controlPort": control.port, "ct": 2, "isMedia": true, "latencyMax": max(88200, latency), "latencyMin": min(11025, latency),
            "shk": voice.key.withUnsafeBytes { Data($0) }, "spf": Self.frames, "sr": Self.rate, "type": 0x60, "supportsDynamicStreamID": false, "streamConnectionID": sessionId,
        ]
        d = try plist(need(rtsp("SETUP", uri, ["streams": [stream]], stream: true), "SETUP stream"))
        let s = (d["streams"] as? [[String: Any]])?.first; guard let dp = s?["dataPort"] as? Int, dp > 0 else { throw HostError(W("HomePod didn’t answer"), .podLost) }
        let cp = s?["controlPort"] as? Int ?? 0
        podAudio = to; podAudio.sin_port = in_port_t(truncatingIfNeeded: dp).bigEndian; podControl = to; podControl.sin_port = in_port_t(truncatingIfNeeded: cp > 0 ? cp : dp).bigEndian
        log("HomePod 连上了 data=\(dp) control=\(cp)")
    }

    /// 从现在起第 0 个采样对应 t0（纳秒）
    public func begin(at nanos: Int64, volume: Double) {
        t0 = nanos; live.withLock { $0.heard = Clock.nanos(); $0.begun = true }; sync(first: true); setVolume(volume)
        spawn("sync") { [weak self] in while let s = self, s.running { Thread.sleep(forTimeInterval: 0.5); s.sync(first: false) } }
        spawn("rtsp", .utility) { [weak self] in while let s = self, s.running { s.listen() } }
        spawn("feedback", .utility) { [weak self] in
            while true {
                Thread.sleep(forTimeInterval: 2); guard let s = self, s.running else { return }
                // 心跳它都会回；十五秒一声不吭就是没了（断电、换了网），TCP 自己要好几分钟才发现
                if Clock.nanos() - s.live.withLock({ $0.heard }) > 15_000_000_000 { s.fail(W("HomePod stopped answering")); return }
                do { try s.send("POST", "/feedback") } catch { s.lost(error) }
            }
        }
    }

    /// 什么时候都能调，连到一半也停得下来
    public func close() {
        let was = live.withLock { l in let r = l.running; l.running = false; l.closed = true; return r }
        if was, podAudio.sin_port != 0 { _ = try? send("TEARDOWN", uri) }
        shutAll()
    }
    private let gate = NSLock()
    private func shutAll() { gate.withLock { tcp?.shut(); event?.shut() } } // UDP 那几条最多 0.3 秒自己醒

    private func fail(_ why: String) {
        guard live.withLock({ l in let r = l.running; l.running = false; return r }) else { return }
        shutAll(); let f = dead; DispatchQueue.global(qos: .userInitiated).async { f(why) }
    }

    private func lost(_ e: Error) { if running { log("断了：\(e.localizedDescription)") }; fail(W("HomePod dropped out")) }

    private var uri: String { "rtsp://\(localIp)/\(sessionId)" }
    private func need(_ m: RtspReader.Message, _ what: String) throws -> RtspReader.Message {
        if (200...299).contains(m.code) { return m }
        // 470 = 要配对码，403 = 没开放：都是家庭 App 里那个开关管的
        if m.code == 470 || m.code == 403 { throw HostError(W("HomePod doesn’t let this Mac play"), .podClosed) }
        log("\(what) 被拒：\(m.code)"); throw HostError(W("HomePod refused"), .podLost)
    }
    private func plist(_ m: RtspReader.Message) throws -> [String: Any] { (try? PropertyListSerialization.propertyList(from: m.body, format: nil)) as? [String: Any] ?? [:] }

    private func pair() throws {
        var m = Tlv.decode(try need(post("/pair-setup", Tlv.encode([(0, Data([0])), (6, Data([1])), (0x13, Data([0x10]))])), "配对").body)
        // 3 刚试太多次、4 连它的太多、5 试的次数到顶、7 正忙：过一会儿就好，照掉线那样再试。别的多半是家庭 App 里没放行
        if let e = m[7] { let why = e.first ?? 0; log("配对被拒：\(why)"); if [3, 4, 5, 7].contains(why) { throw HostError(W("HomePod refused"), .podLost) }; throw HostError(W("HomePod doesn’t let this Mac play"), .podClosed) }
        guard let salt = m[2], let b = m[3] else { throw HostError(W("HomePod refused"), .podLost) }
        var p = Srp(); try p.process(salt: salt, serverKey: b)
        m = Tlv.decode(try need(post("/pair-setup", Tlv.encode([(6, Data([3])), (3, p.publicKey), (4, p.proof)])), "配对").body)
        guard m[7] == nil, p.check(m[4]) else { throw HostError(W("HomePod refused"), .podLost) }
        sealer = Sealer(Kdf.hkdf("Control-Salt", "Control-Write-Encryption-Key", p.key)); rx.opener = Aead(Kdf.hkdf("Control-Salt", "Control-Read-Encryption-Key", p.key))
        eventKeys = (Kdf.hkdf("Events-Salt", "Events-Write-Encryption-Key", p.key), Kdf.hkdf("Events-Salt", "Events-Read-Encryption-Key", p.key))
        voice = Aead(SymmetricKey(data: p.key.prefix(32)))
    }

    // MARK: 控制通道

    private var common: String { "User-Agent: AirPlay/550.10\r\nDACP-ID: \(dacp)\r\nActive-Remote: \(remote)\r\nClient-Instance: \(dacp)\r\nX-Apple-Client-Name: ZoscSync\r\n" }

    @discardableResult private func send(_ method: String, _ to: String, type: String? = nil, body: Data? = nil, stream: Bool = false) throws -> Int {
        wlock.lock(); defer { wlock.unlock() }; cseq += 1
        var h = "\(method) \(to) RTSP/1.0\r\nCSeq: \(cseq)\r\n" + common + (stream ? "X-Apple-StreamID: 1\r\n" : "")
        if let type { h += "Content-Type: \(type)\r\n" }; if let n = body?.count ?? (method == "POST" ? 0 : nil) { h += "Content-Length: \(n)\r\n" }
        let d = Data((h + "\r\n").utf8) + (body ?? Data()); try tcp.write(sealer == nil ? d : sealer!.pack(d)); return cseq
    }

    private func rtsp(_ method: String, _ to: String, _ body: [String: Any]? = nil, stream: Bool = false, seconds: Double = 10) throws -> RtspReader.Message {
        let d = try body.map { try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
        return try answer(try send(method, to, type: d == nil ? nil : "application/x-apple-binary-plist", body: d, stream: stream || d != nil), seconds)
    }

    private func post(_ to: String, _ body: Data) throws -> RtspReader.Message {
        cseq += 1
        try tcp.write(Data("POST \(to) HTTP/1.1\r\nCSeq: \(cseq)\r\nConnection: keep-alive\r\nX-Apple-HKP: 4\r\n\(common)Content-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body)
        return try answer(cseq, 10)
    }

    private func answer(_ want: Int, _ seconds: Double) throws -> RtspReader.Message {
        let end = Clock.nanos() + Int64(seconds * 1e9)
        while true {
            while let m = rx.next() { if m.seq < 0 || m.seq == want { return m } }
            let left = Double(end - Clock.nanos()) / 1e9; if left <= 0 { throw HostError(W("HomePod didn’t answer"), .podLost) }
            if let d = try tcp.read(seconds: left) { try rx.feed(d) }
        }
    }

    private func listen() {
        do { if let d = try tcp.read(seconds: 0.3) { live.withLock { $0.heard = Clock.nanos() }; try rx.feed(d); while rx.next() != nil {} } } catch { lost(error) }
    }

    private func eventLoop(_ s: Sock) {
        guard let (inKey, outKey) = eventKeys else { return }; var r = RtspReader(), out = Sealer(outKey); r.opener = Aead(inKey)
        while running {
            do {
                guard let d = try s.read(seconds: 0.5) else { continue }
                do { try r.feed(d) } catch { log("事件通道解密失败，不管它"); return }
                while let m = r.next() { try s.write(out.pack(Data(("RTSP/1.0 200 OK\r\nServer: AirTunes/550.10\r\n" + (m.seq >= 0 ? "CSeq: \(m.seq)\r\n" : "") + "\r\n").utf8))) }
            } catch { lost(error); return }
        }
    }

    /// 0–100 → HomePod 要的分贝
    static func decibels(_ pct: Double) -> Double { pct < 0.5 ? -144 : -30 + 0.3 * min(100, pct) }
    public func setVolume(_ pct: Double) {
        guard live.withLock({ $0.running && $0.begun }) else { return } // 还在配对的时候别插话，开始时会按最新的音量来
        do { try send("SET_PARAMETER", uri, type: "text/parameters", body: Data(String(format: "volume: %.6f", Self.decibels(pct)).utf8)) } catch { lost(error) }
    }

    // MARK: 时间

    private func ntp(_ nanos: Int64) -> (UInt32, UInt32) { let us = wall0 + (nanos - nano0) / 1000; return (UInt32(truncatingIfNeeded: us / 1_000_000), UInt32((UInt64(us % 1_000_000) << 32) / 1_000_000)) }
    private static func be(_ b: inout [UInt8], _ o: Int, _ v: UInt32) { b[o] = UInt8(v >> 24); b[o + 1] = UInt8(v >> 16 & 255); b[o + 2] = UInt8(v >> 8 & 255); b[o + 3] = UInt8(v & 255) }

    private func answerTime(_ s: Sock) {
        guard let (q, from) = s.receive() else { return }; let got = ntp(Clock.nanos()); guard q.count >= 32 else { return }
        var r = [UInt8](repeating: 0, count: 32); r[0] = q[0]; r[1] = 0xD3; r[3] = 7; r.replaceSubrange(8..<16, with: q[24..<32]); Self.be(&r, 16, got.0); Self.be(&r, 20, got.1)
        let now = ntp(Clock.nanos()); Self.be(&r, 24, now.0); Self.be(&r, 28, now.1); s.send(r, to: from)
    }

    private func resend(_ s: Sock, _ last: inout [Int64]) {
        guard let (q, from) = s.receive(), q.count >= 8, q[1] & 0x7F == 0x55, from.sin_addr.s_addr == podAudio.sin_addr.s_addr else { return } // 只理那只 HomePod
        let first = Int(q[4]) << 8 | Int(q[5]), n = Int(q[6]) << 8 | Int(q[7]), now = Clock.nanos(); live.withLock { $0.lost += n }
        for i in 0..<min(n, 64) {
            let sq = (first + i) & 0xFFFF, k = sq % Self.backlog; blk.lock(); let d = backSeq[k] == sq ? back[k] : []; blk.unlock()
            if d.isEmpty || now - last[k] < 100_000_000 { continue }; last[k] = now; s.send([0x80, 0xD6, UInt8(sq >> 8), UInt8(sq & 255)] + d, to: from)
        }
    }

    private func sync(first: Bool) {
        let n = sent, t = ntp(t0 + Clock.nanos(frames: n)); var p = [UInt8](repeating: 0, count: 20); p[0] = first ? 0x90 : 0x80; p[1] = 0xD4; p[3] = 7
        Self.be(&p, 4, UInt32(truncatingIfNeeded: n)); Self.be(&p, 8, t.0); Self.be(&p, 12, t.1); Self.be(&p, 16, UInt32(truncatingIfNeeded: n + Int64(latency))); control.send(p, to: podControl)
    }

    // MARK: 声音

    /// 正好 352 个立体声采样，左右交错
    public func sendFrames(_ pcm: UnsafePointer<Int16>) {
        let n = sent; var p = [UInt8](repeating: 0, count: 12); p[0] = 0x80; p[1] = n == 0 ? 0xE0 : 0x60; p[2] = UInt8(seq >> 8); p[3] = UInt8(seq & 255)
        Self.be(&p, 4, UInt32(truncatingIfNeeded: n + Int64(latency))); Self.be(&p, 8, UInt32(truncatingIfNeeded: sessionId))
        guard let (c, count) = try? voice.seal(Alac.raw(pcm), Array(p[4..<12])) else { return }
        p.append(contentsOf: c); for i in 0..<8 { p.append(UInt8(truncatingIfNeeded: count >> (UInt64(i) * 8))) }
        blk.lock(); let k = Int(seq) % Self.backlog; back[k] = p; backSeq[k] = Int(seq); blk.unlock()
        seq = seq &+ 1; live.withLock { $0.sent += Int64(Self.frames) }
        // 无线网一堵，系统会说缓冲满了；这一包留在重发队列里，HomePod 会来要。连着一秒都发不出去才算断
        if audio.send(p, to: podAudio) { sendFails = 0 } else { sendFails += 1; if sendFails > 125 { log("发不过去：\(Sock.why())"); fail(W("HomePod stopped answering")) } }
    }
}
