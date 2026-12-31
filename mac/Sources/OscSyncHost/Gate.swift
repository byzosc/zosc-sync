// 谁能连这台 Mac。跟 windows/sync/Gate.cs 一个规矩：本机和自己 Tailscale 里的设备直接放行；
// 局域网里的，第一次要有人在这台 Mac 上点「允许」；别的一律不理。
import Darwin
import Foundation
import Network

public enum Trust: Int, Comparable {
    case refuse, ask, direct
    public static func < (a: Trust, b: Trust) -> Bool { a.rawValue < b.rawValue }

    enum Kind { case own, tail, lan, other }
    /// 光看地址是哪一类
    static func kind(_ ip: IPv4Address) -> Kind {
        let b = [UInt8](ip.rawValue); if b[0] == 127 { return .own }; if b[0] == 100, (64...127).contains(b[1]) { return .tail }
        return b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) ? .lan : .other
    }
    /// onTail：我们这头的地址是不是真在 Tailscale 的网口上
    static func of(remote: IPv4Address, local: IPv4Address, onTail: (IPv4Address) -> Bool = isTailscale) -> Trust {
        let r = kind(remote), l = kind(local); if r == .other || l == .other { return .refuse }; if r == .own || remote.rawValue == local.rawValue { return .direct } // 两头是同一个地址：就是这台 Mac 自己，用自己局域网里的地址打开的
        if l == .tail { return !onTail(local) ? .refuse : r == .tail ? .direct : .ask }
        return .ask
    }
    static func of(_ remote: NWEndpoint?, _ local: NWEndpoint?) -> Trust {
        guard case .hostPort(.ipv4(let r), _)? = remote, case .hostPort(.ipv4(let l), _)? = local else { return .refuse }; return of(remote: r, local: l)
    }
    /// 刚连上、还不知道我们这头是哪个地址时：像不像自己人。不是的才算陌生的，占陌生的名额
    static func ours(_ remote: NWEndpoint) -> Bool { if case .hostPort(.ipv4(let r), _) = remote { let k = kind(r); return k == .own || k == .tail }; return false }
    /// 对方的地址，只有数字和点：系统给的后面可能带着网口的名字（192.168.1.5%en0）
    static func text(_ e: NWEndpoint) -> String { if case .hostPort(.ipv4(let r), _) = e { return r.rawValue.map(String.init).joined(separator: ".") }; if case .hostPort(let h, _) = e { return "\(h)" }; return "?" }

    /// 100.64 开头的地址运营商、手机热点、别家的 VPN 也在用。Tailscale 的网口同时还有一个 fd7a:115c:a1e0 开头的 IPv6，认这个
    static func isTailscale(_ ip: IPv4Address) -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&head) == 0 else { return false }; defer { freeifaddrs(head) }
        var name: String?, six = Set<String>(), p = head
        while let i = p {
            p = i.pointee.ifa_next; guard let a = i.pointee.ifa_addr else { continue }; let n = String(cString: i.pointee.ifa_name)
            if a.pointee.sa_family == UInt8(AF_INET) { if a.withMemoryRebound(to: sockaddr_in.self, capacity: 1, { withUnsafeBytes(of: $0.pointee.sin_addr) { Data($0) } }) == ip.rawValue { name = n } }
            else if a.pointee.sa_family == UInt8(AF_INET6) { if a.withMemoryRebound(to: sockaddr_in6.self, capacity: 1, { withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0.prefix(6)) } }) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] { six.insert(n) } }
        }
        return name.map { $0.hasPrefix("utun") && six.contains($0) } ?? false
    }
}

public final class Gate {
    /// 等着被点「允许」的一台设备。号码两边都显示，免得点错。sound：想放声音；不然只是遥控
    public struct Visitor: Equatable { public let id: String, name: String, from: String, code: String, sound: Bool; public init(id: String, name: String, from: String, code: String, sound: Bool = true) { self.id = id; self.name = name; self.from = from; self.code = code; self.sound = sound } }
    /// why 是给程序看的。no：refused 点了不允许，expired 没人点，many 这阵子不问了，closed 不收新设备，bad_value 暗号不像样。wait 还没问到它时：queue 在问别的设备，locked、full_screen 见 away
    enum Verdict: Equatable { case enter, wait(say: String, code: String?, why: String = ""), no(say: String, why: String) }

    /// 弹窗现在有没有人看得见：locked 锁着屏，full_screen 有东西占满了屏幕（放片、游戏、投影），看得见是 nil。不是 nil 就先不弹，对方知道为什么在等
    public var away: () -> Away? = { nil }
    public enum Away: String { case locked, fullScreen = "full_screen" }

    /// 弹窗去问，不等结果；点了调 reply
    public var ask: (Visitor) -> Void = { _ in }
    /// 不用问了，把窗收掉。answered 点过了（或者不用点了），left 对方走了，late 90 秒没人点，away 这会儿没人看得见、过会儿重新问
    public var withdraw: (Visitor, End) -> Void = { _, _ in }
    public enum End { case answered, left, late, away }
    /// 收回了允许：正连着的要断开
    var forgotten: (String) -> Void = { _ in }
    /// 有一台扫码进来了：说一声名字和地址，被别人先扫了也好知道
    public var welcomed: (_ id: String, _ name: String, _ from: String) -> Void = { _, _, _ in }
    public var log: (String) -> Void = { _ in }

    /// vain：不是点了不允许，是没人点
    private struct Strike { var times = 0, until = 0.0, vain = false }
    private let lk = NSRecursiveLock(), box: UserDefaults, clock: () -> Double
    /// refused：按地址记，也按「id 暗号」记。vain：没等到「允许」的弹窗各是什么时候收的；十分钟里有三次就先不弹了，换着地址、换着名字来也刷不了屏
    private var now: (v: Visitor, born: Double, seen: Double)?, refused: [String: Strike] = [:], vain: [Double] = [], nextAsk = 0.0, key = "", keyEnds = 0.0
    /// 秒。弹窗最多留 patience；对方不来问了再替它留 quiet（手机一锁屏就问不了，而人正往这边走）；后面有人排着时只留 gone
    static let patience = 90.0, gone = 6.0, often = 600.0, keyLife = 300.0
    public var quiet = 45.0
    /// clock：秒，测试时换成假的
    public init(settings: UserDefaults = .standard, clock: @escaping () -> Double = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }) { box = settings; self.clock = clock }

    private static func random() -> String { let a = Array("abcdefghijklmnopqrstuvwxyz234567"); return String((0..<16).map { _ in a.randomElement()! }) }
    /// 这台 Mac 的编号：随机的，第一次生成后不变。对方靠它认出局域网地址和 Tailscale 地址是同一台
    public var hostId: String { lk.lock(); defer { lk.unlock() }; if let s = box.string(forKey: "host.id"), Self.good(s) { return s }; let s = Self.random(); box.set(s, forKey: "host.id"); return s }

    static func good(_ id: String) -> Bool { (16...64).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 } }
    /// 名字是对方自己报的：去掉控制符、看不见的字符、会把文字方向倒过来的字符，还有我们拿来框名字的引号，免得在弹窗里装成别的话
    static func clean(_ s: String) -> String {
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned]
        let t = String(String.UnicodeScalarView(s.unicodeScalars.filter { !bad.contains($0.properties.generalCategory) && !"\"\\“”「」『』".unicodeScalars.contains($0) })).trimmingCharacters(in: .whitespaces); return t.isEmpty ? W("Unnamed device") : short(t)
    }
    /// 最多 40 个字，一个字上最多叠两个附加符号：能叠上百个的话，会盖住下面的号码
    private static func short(_ s: String) -> String {
        var o = String.UnicodeScalarView(), marks = 0; for u in s.prefix(40).unicodeScalars { if [.nonspacingMark, .enclosingMark, .spacingMark].contains(u.properties.generalCategory) { marks += 1; if marks > 2 { continue } } else { marks = 0 }; o.append(u) }; return String(o)
    }

    // MARK: 名单

    public var allowed: [String: String] { box.dictionary(forKey: "host.trust") as? [String: String] ?? [:] }
    func known(_ id: String) -> Bool { allowed[id] != nil }
    private func remember(_ id: String, _ name: String) { var d = allowed; d[id] = name; box.set(d, forKey: "host.trust") }
    /// 它要是还开着，十分钟里先不理，别一收回马上又弹窗来问
    public func forget(_ id: String) { lk.lock(); var d = allowed; d[id] = nil; box.set(d, forKey: "host.trust"); refuse("id " + id, for: Self.often); lk.unlock(); log("不再允许一台设备"); forgotten(id) }
    /// 还问不问没来过的设备
    public var newcomers: Bool { get { box.object(forKey: "host.newcomers") as? Bool ?? true } set { box.set(newValue, forKey: "host.newcomers"); lk.lock(); if newValue { refused = [:]; vain = [] } else if let n = now { over(n.v, .answered) }; lk.unlock() } }

    /// 不让别的设备连了：正弹着的窗也收掉，不算白弹
    func shut() { lk.lock(); defer { lk.unlock() }; if let n = now { now = nil; withdraw(n.v, .away) } }

    // MARK: 二维码里的钥匙

    /// 看得到这台 Mac 屏幕的人扫了就进，不用再点。用一次就作废，不用的话五分钟作废
    public func newKey() -> String { lk.lock(); defer { lk.unlock() }; key = Self.random(); keyEnds = clock() + Self.keyLife; vain = []; return key } // 人就在 Mac 前面，弹窗又可以弹了
    public func dropKey() { lk.lock(); key = ""; lk.unlock() }

    // MARK: 第一次来的

    /// 等着的每半秒来问一次，网页一两秒一次。sound：想放声音，不然只是遥控。with：扫码带来的钥匙
    func check(_ id: String, _ name: String, _ from: String, sound: Bool = true, key with: String = "") -> Verdict {
        lk.lock(); defer { lk.unlock() }; let t = clock()
        guard Self.good(id) else { return .no(say: W("This device introduced itself in a way ZoscSync doesn’t know"), why: "bad_value") }
        let scanned = !with.isEmpty && with == key && t < keyEnds; if scanned { key = "" } // 先作废：允许过的又扫一遍，钥匙也在网上露过面了
        if known(id) { return .enter }
        if scanned { let n = Self.clean(name); remember(id, n); refused[from] = nil; refused["id " + id] = nil; if let w = now, w.v.id == id { over(w.v, .answered, yes: true) }; log("扫码允许一台设备"); welcomed(id, n, from); return .enter }
        if !newcomers { return .no(say: W("This Mac isn’t accepting new devices"), why: "closed") }
        if let w = now, w.v.id != id, t - w.seen > Self.gone { over(w.v, .left) } // 前一台没在等了，后面有人排着：让位
        sweep(); for k in [from, "id " + id] { if let r = refused[k], r.until > t { return r.vain ? .no(say: W("Nobody clicked Allow on the Mac. Try again in a while"), why: "expired") : .no(say: W("Not allowed on the Mac. Try again in a while"), why: "refused") } }
        if now == nil {
            vain.removeAll { t - $0 > Self.often }; if vain.count >= 3 { return .no(say: W("The Mac has stopped asking about new devices. The QR code in its settings lets you in"), why: "many") }
            if t < nextAsk { return .wait(say: W("The Mac has just asked about another device. One moment"), code: nil, why: "queue") } // 隔几秒再弹：刚点完「允许」又点一下，不会把下一台也放进来
            if let a = away() { return .wait(say: a == .locked ? W("The Mac is locked. It asks once somebody unlocks it") : W("Something fills the Mac’s screen. It asks once that is over"), code: nil, why: a.rawValue) }
            let v = Visitor(id: id, name: Self.clean(name), from: from, code: String(format: "%04d", Int.random(in: 0...9999)), sound: sound); now = (v, t, t); log("有新设备想连"); ask(v)
        }
        guard let n = now, n.v.id == id else { return .wait(say: W("The Mac is asking about another device. One moment"), code: nil, why: "queue") }
        now!.seen = t; return .wait(say: W("Click Allow on the Mac. The number is \(n.v.code)"), code: n.v.code)
    }

    /// 90 秒没人点，或者对方走了 45 秒：作废。弹着的时候 Mac 锁了屏：先收起来，不算白弹，解锁以后重新问
    func sweep() {
        lk.lock(); defer { lk.unlock() }; guard let n = now else { return }; if away() == .locked { now = nil; withdraw(n.v, .away); return }; let t = clock(), late = t - n.born > Self.patience; guard late || t - n.seen > quiet else { return }
        if late { refuse(n.v.from, for: 5, vain: true) }; over(n.v, late ? .late : .left) // 先告诉它没人点，它要是还想来，过几秒再问
    }
    private func over(_ v: Visitor, _ why: End, yes: Bool = false) { let t = clock(); now = nil; if !yes { vain.append(t) }; nextAsk = t + 3; withdraw(v, why) }

    /// 没说多久就是点了不允许：一次停 1 分钟，再来 10 分钟，再来一天
    private func refuse(_ k: String, for seconds: Double? = nil, vain: Bool = false) {
        if refused.count > 1000 { refused = [:] }; var r = refused[k] ?? Strike(); if seconds == nil { r.times += 1 }
        r.vain = vain; r.until = clock() + (seconds ?? (r.times == 1 ? 60 : r.times == 2 ? 600 : 86400)); refused[k] = r
    }

    /// 弹窗里点了。对方这会儿不在也算数，它下次来就放行。返回这次点的还算不算数
    @discardableResult public func reply(_ v: Visitor, _ yes: Bool) -> Bool {
        lk.lock(); defer { lk.unlock() }; guard now?.v == v else { return false }
        if yes { remember(v.id, v.name); refused[v.from] = nil; refused["id " + v.id] = nil } else { refuse(v.from) }; log(yes ? "允许新设备" : "不允许新设备"); over(v, .answered, yes: yes); return true
    }
}
