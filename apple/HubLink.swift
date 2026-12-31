// 跟主机的一条连接，断了就完了。要断线重连用 HostKeeper。协议见 docs/protocol.md
import Foundation
import Network
import os

public final class HubLink {
    public static let port: UInt16 = 8791
    /// 地址，可以带端口：192.168.1.5、192.168.1.5:8791、my-pc.local
    public static func address(_ s: String) -> NWEndpoint {
        let t = s.trimmingCharacters(in: .whitespaces), p = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if p.count == 2, let n = UInt16(p[1]), n > 0, !p[0].isEmpty { return .hostPort(host: .init(p[0]), port: .init(rawValue: n)!) }
        return .hostPort(host: .init(p.count == 2 && !p[0].isEmpty ? p[0] : t), port: .init(rawValue: port)!)
    }

    /// 暗号和设置放哪。小组件、录屏扩展是另外的进程，要跟 App 共用一份就在最开头改成 App Group 的那份
    public static var store: UserDefaults = .standard
    /// 这台设备的暗号：第一次随机生成，主机点过允许就认它
    public static var deviceID: String {
        idLock.lock(); defer { idLock.unlock() }
        if let s = store.string(forKey: "deviceID"), (16...64).contains(s.utf8.count) { return s }
        let s = (0..<4).map { _ in String(format: "%08x", UInt32.random(in: .min ... .max)) }.joined(); store.set(s, forKey: "deviceID"); return s
    }
    private static let idLock = NSLock()

    /// 怎么断的
    public enum End: Equatable {
        /// 拒绝连接：机器在，程序没在跑
        case refused
        case unreachable
        /// 系统没让用本地网络
        case denied
        /// 接了，一句话没说就挂
        case silent
        /// 说过话之后断的
        case lost
        /// 主机主动停的
        case bye(HostState)
    }

    private struct Flow { var open = false, unsent = 0, dropped = 0 }
    private let flow = OSAllocatedUnfairLock(initialState: Flow()), q = DispatchQueue(label: "oscsync.net", qos: .userInteractive)
    private var c: NWConnection?, buf = Data(), over = false, spoke = false
    /// 网络堵住时最多攒这么多字节（48k 下约一秒），再多就丢，不攒延迟
    public var most = 200_000

    /// 都在这条连接自己的队上来
    public var onReady: () -> Void = {}
    public var onLine: (HostState) -> Void = { _ in }
    public var onClosed: (End) -> Void = { _ in }
    /// 旧用法，HostKeeper 都接手之后删掉
    public var onState: ([String: Any]) -> Void = { _ in }
    public var onEnd: (_ why: String, _ retry: Bool) -> Void = { _, _ in }

    public init() {}
    deinit { c?.cancel() }

    /// 因为堵住丢掉了多少字节的声音
    public var dropped: Int { flow.withLock { $0.dropped } }
    var unsent: Int { flow.withLock { $0.unsent } }

    /// 第一行：最多 200 字节，名字太长就截，不会把一个字截成两半
    static func greeting(rate: Int, id: String, name: String) -> Data {
        let head = "OSCSYNC 2 \(rate) \(id) "; var n = ""
        for ch in name.trimmingCharacters(in: .whitespacesAndNewlines) where !ch.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) { if head.utf8.count + n.utf8.count + String(ch).utf8.count > 199 { break }; n.append(ch) }
        return Data((head + (n.isEmpty ? "iPhone / Mac" : n) + "\n").utf8)
    }

    /// rate = 0：只遥控
    public func open(_ to: NWEndpoint, rate: Int, name: String, id: String = HubLink.deviceID, timeout: Int = 6) {
        let o = NWProtocolTCP.Options(); o.noDelay = true; o.connectionTimeout = timeout
        let p = NWParameters(tls: nil, tcp: o); p.preferNoProxies = true // 都是自己家里的地址，别绕进系统代理
        let c = NWConnection(to: to, using: p), hello = Self.greeting(rate: rate, id: id, name: name)
        q.async { [self] in
            if over { return }; self.c = c
            c.stateUpdateHandler = { [weak self] s in
                guard let self, !self.over, let c = self.c else { return }
                switch s {
                case .ready: self.flow.withLock { $0.open = true }; self.raw(hello); self.read(); self.onReady()
                case .failed(let e), .waiting(let e): self.end(self.why(e, c.currentPath))
                default: break
                }
            }
            c.start(queue: q)
        }
    }

    private func why(_ e: NWError, _ p: NWPath?) -> End {
        if spoke { return .lost }; if HostFinder.denied(e) || p?.unsatisfiedReason == .localNetworkDenied { return .denied }
        return e == .posix(.ECONNREFUSED) ? .refused : .unreachable
    }

    private func raw(_ d: Data) {
        guard let c else { return }; let n = d.count; flow.withLock { $0.unsent += n }
        c.send(content: d, completion: .contentProcessed { [flow] _ in flow.withLock { $0.unsent -= n } })
    }
    private static func packet(_ type: UInt8, _ d: Data) -> Data { var h = Data(capacity: d.count + 5); h.append(type); withUnsafeBytes(of: UInt32(d.count).littleEndian) { h.append(contentsOf: $0) }; h.append(d); return h }

    /// 16 位小端立体声。可以直接在系统的声音线程上调：不等网络，堵住就丢
    public func pcm(_ d: Data) {
        let ok = flow.withLock { f in if f.open, f.unsent + d.count <= most { return true }; if f.open { f.dropped += d.count }; return false }
        if !ok { return }
        // 一包最多 65536 字节
        var rest = d[...]; repeat { let p = Self.packet(1, Data(rest.prefix(65536))); rest = rest.dropFirst(65536); queue(p) } while !rest.isEmpty
    }
    public func command(_ s: String) { queue(Self.packet(2, Data(s.utf8))) }
    private func queue(_ p: Data) {
        let n = p.count; guard flow.withLock({ f in if f.open { f.unsent += n }; return f.open }) else { return }
        q.async { [weak self] in
            guard let self, !self.over, let c = self.c else { return }
            c.send(content: p, completion: .contentProcessed { [flow = self.flow] _ in flow.withLock { $0.unsent -= n } })
        }
    }

    private func read() {
        c?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, e in
            guard let self else { return }
            if self.over {
                // A finished source can still receive a final, already queued report.
                // Never publish it or let it reach a new session.
                if self.draining {
                    if done || e != nil { self.endDrain() } else { self.read() }
                }
                return
            }
            if let d { self.buf.append(d) }
            while let i = self.buf.firstIndex(of: 10) {
                let line = Data(self.buf[self.buf.startIndex..<i]); self.buf = Data(self.buf[(i + 1)...])
                guard let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                self.spoke = true; let s = HostState(j); if s.bye { self.end(.bye(s)); return }
                self.onLine(s); self.onState(j); if self.over { return }
            }
            if self.buf.count > 1 << 20 { self.end(.lost) } else if done || e != nil { self.end(self.spoke ? .lost : .silent) } else { self.read() }
        }
    }

    private func end(_ e: End) {
        if over { return }; over = true; flow.withLock { $0.open = false }; c?.cancel(); onClosed(e)
        switch e {
        case .bye(let s): onEnd(s.message.isEmpty ? "电脑那边停了" : s.message, false)
        case .refused: onEnd("电脑上的同响没在跑", true)
        case .lost, .silent: onEnd("跟电脑断开了", true)
        case .unreachable, .denied: onEnd("找不到家里电脑：没开机，或者不在同一个网里", true)
        }
    }
    private var draining = false
    private func endDrain() {
        guard draining else { return }
        draining = false
        c?.cancel()
    }

    /// Only for an explicit stop of an admitted source. Signal EOF immediately,
    /// then discard any final reports without waiting on the caller's queue.
    func finishSource() {
        flow.withLock { $0.open = false }
        q.async { [self] in
            guard !over else { return }
            over = true
            guard let c, spoke, unsent == 0 else { self.c?.cancel(); return }
            draining = true
            c.send(content: nil, contentContext: .finalMessage, isComplete: true,
                   completion: .contentProcessed { [weak self] error in
                       if error != nil { self?.endDrain() }
                   })
            // Keep this retired link alive only for a bounded final read.
            q.asyncAfter(deadline: .now() + .milliseconds(300)) { self.endDrain() }
        }
    }

    /// 不要了，之后不会再有回调
    public func close() { flow.withLock { $0.open = false }; q.async { self.over = true; self.c?.cancel() } }
}
