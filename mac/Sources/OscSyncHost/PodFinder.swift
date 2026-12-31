// 在局域网里找 AirPlay 音箱，HomePod 排前面
import Foundation
import Network
import os
import OscSyncShared

public struct Pod: Equatable {
    public let name: String, model: String; var endpoint: NWEndpoint?, host = "", port = 7000
    public var isHomePod: Bool { model.hasPrefix("AudioAccessory") }
    /// 直接给地址：测试用
    public init(name: String, host: String, port: Int) { self.name = name; model = "AudioAccessory"; self.host = host; self.port = port }
    init(name: String, model: String, endpoint: NWEndpoint) { self.name = name; self.model = model; self.endpoint = endpoint }

    static func order(_ l: [Pod]) -> [Pod] { l.sorted { $0.isHomePod != $1.isHomePod ? $0.isHomePod : $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    /// 名字 → 现在的地址。连一下就断，只为问出 IPv4
    func resolved(seconds: Double = 4) throws -> Pod {
        guard host.isEmpty, let endpoint else { return self }
        let p = NWParameters.tcp; (p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let c = NWConnection(to: endpoint, using: p), done = DispatchSemaphore(value: 0), got = OSAllocatedUnfairLock(initialState: (String, Int)?.none)
        c.stateUpdateHandler = { s in if case .ready = s, case .hostPort(.ipv4(let a), let port)? = c.currentPath?.remoteEndpoint { got.withLock { $0 = (a.rawValue.map(String.init).joined(separator: "."), Int(port.rawValue)) }; done.signal() } else if case .failed = s { done.signal() } }
        c.start(queue: .global(qos: .userInitiated)); _ = done.wait(timeout: .now() + seconds); c.stateUpdateHandler = nil; c.cancel()
        guard let (h, n) = got.withLock({ $0 }) else { throw HostError(W("HomePod didn’t answer"), .podLost) }; var o = self; o.host = h; o.port = n; return o
    }
}

/// 本地网络的授权。头一回用，系统会弹框问，人还没点它就先报“不让”（苹果 TN3179），跟点了不允许分不出来。
/// 所以头半分钟当它还在问；给过一次，或者过了这半分钟，以后说不让就是不让
public final class LocalNetwork {
    static let patience = 30.0
    private let lk = NSLock(), box: UserDefaults, clock: () -> Double; private var since: Double?
    public init(settings: UserDefaults = .standard, clock: @escaping () -> Double = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }) { box = settings; self.clock = clock }
    private var settled: Bool { get { box.bool(forKey: "networkAsked") } set { box.set(newValue, forKey: "networkAsked") } }

    public func denied() { lk.withLock { if since == nil { since = clock() } } }
    public func allowed() { lk.withLock { since = nil; if !settled { settled = true } } }
    /// 系统不让，可能是还没点
    public var asking: Bool { lk.withLock { guard let t = since, !settled else { return false }; if clock() - t < Self.patience { return true }; settled = true; return false } }
    /// 系统不让，不管点没点
    public var barred: Bool { lk.withLock { since != nil } }
}

public final class PodFinder {
    private var browser: NWBrowser?; private let q = DispatchQueue(label: "oscsync.pods", qos: .userInitiated)
    private struct Seen { var pods: [Pod] = [], since: Date? }
    private let seen = OSAllocatedUnfairLock(initialState: Seen())
    public var changed: ([Pod]) -> Void = { _ in }
    /// 系统不让找：没给本地网络权限。asking：可能是还没点那个框
    public let net: LocalNetwork
    public var barred: Bool { net.barred }
    public var asking: Bool { net.asking }
    public var pods: [Pod] { seen.withLock { $0.pods } }
    public init(_ net: LocalNetwork = LocalNetwork()) { self.net = net }

    public func start() { q.async { self.open() } }
    public func stop() { q.async { self.shut() } }
    /// 重新找一遍
    public func again() { q.async { self.shut(); self.seen.withLock { $0.pods = []; $0.since = nil }; self.open() } }
    private func shut() { browser?.cancel(); browser = nil }

    private func open() {
        if browser != nil { return }
        let me = Host.current().localizedName ?? ""
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: HostFinder.browseDomain), using: NWParameters())
        browser = b
        b.stateUpdateHandler = { [weak self, weak b] s in
            guard let self, let b, b === self.browser else { return } // 换掉的那个晚到的话不听
            switch s {
            case .ready: self.q.asyncAfter(deadline: .now() + 2) { if b === self.browser, case .ready = b.state { self.net.allowed() } } // 没权限时它也先说 ready，过会儿才说不让
            case .waiting(.dns(-65570)): self.net.denied(); self.q.asyncAfter(deadline: .now() + 5) { if b === self.browser { self.shut(); self.open() } } // 用户去设置里打开之后，旧的这个不会醒，得重开
            case .failed(let e): if case .dns(-65570) = e { self.net.denied() }; self.shut(); self.q.asyncAfter(deadline: .now() + 5) { self.open() } // 作废了，过会儿重开
            default: break
            }
        }
        b.browseResultsChangedHandler = { [weak self, weak b] r, _ in
            guard let self, let b, b === self.browser else { return }
            let l = Pod.order(r.compactMap { x in
                guard case .service(let n, _, _, _) = x.endpoint, n != me else { return nil }; var model = ""; if case .bonjour(let t) = x.metadata { model = t["model"] ?? "" }
                return model.hasPrefix("Mac") || model.hasPrefix("iMac") ? nil : Pod(name: n, model: model, endpoint: x.endpoint) // 别的 Mac 也会冒充隔空播放音箱，配对方式不一样
            })
            self.seen.withLock { $0.pods = l; if l.isEmpty { $0.since = nil } else if $0.since == nil { $0.since = Date() } }; if !l.isEmpty { self.net.allowed() }; self.changed(l)
        }
        b.start(queue: q)
    }

    /// 等 want 出现；没指定的话，出现第一只之后再多等一秒：结果是一批一批来的，第一只不一定是 HomePod
    public func wait(for want: String?, seconds: Double) -> [Pod] {
        start(); let end = Date().addingTimeInterval(seconds)
        while Date() < end { let s = seen.withLock { $0 }; if let want { if s.pods.contains(where: { $0.name == want }) { break } } else if let t = s.since, Date().timeIntervalSince(t) > 1 { break }; Thread.sleep(forTimeInterval: 0.1) }
        return pods
    }
}
