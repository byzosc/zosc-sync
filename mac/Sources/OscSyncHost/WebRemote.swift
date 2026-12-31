// 网页遥控：同一个网里的手机、电脑，浏览器打开就能调这台 Mac 的音量、选音箱。协议见 docs/protocol.md 的 Over HTTP，规矩照 windows/sync/Web.cs
import CryptoKit
import Foundation
import Network
import os

/// 读一个 HTTP 请求。头最多 8K，正文最多 1K
struct WebAsk: Equatable {
    var method = "", path = "", head: [String: String] = [:], body = ""
    enum Got: Equatable { case more, bad, ask(WebAsk) }
    static func parse(_ d: Data) -> Got {
        guard let end = d.range(of: Data("\r\n\r\n".utf8)) else { return d.count > 8192 ? .bad : .more }; if end.lowerBound - d.startIndex > 8192 { return .bad }
        guard let t = String(data: d[d.startIndex..<end.lowerBound], encoding: .utf8) else { return .bad }; let l = t.components(separatedBy: "\r\n"), first = l[0].split(separator: " ", omittingEmptySubsequences: false).map(String.init); guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .bad }
        var q = WebAsk(method: first[0], path: first[1]); for x in l.dropFirst() { guard let c = x.firstIndex(of: ":") else { return .bad }; let k = x[..<c].lowercased(); if q.head[k] == nil { q.head[k] = x[x.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
        let n = q.head["content-length"] ?? "0"; guard n.allSatisfy(\.isNumber), let k = Int(n), k <= 1024, q.head["transfer-encoding"] == nil else { return .bad }; let have = d.endIndex - end.upperBound; if have < k { return .more }
        q.body = String(decoding: d[end.upperBound..<(end.upperBound + k)], as: UTF8.self); return .ask(q)
    }
}

public final class WebRemote {
    public static let port: UInt16 = 8788
    /// 陌生的同时最多接多少、每个地址多少。满了请最早来的走：本来一问一答就完，占着不动的多半没安好心
    static let most = 48, mostEach = 12
    struct Answer { var code = 200, type = "application/json; charset=utf-8", body = Data("{}".utf8), more = "" }

    private let gate: Gate, state: () -> [String: Any], command: (String) -> Fault?, log: (String) -> Void
    var trust: (NWEndpoint?, NWEndpoint?) -> Trust = { Trust.of($0, $1) }, ours: (NWEndpoint) -> Bool = Trust.ours
    private var listener: NWListener?, open: [ObjectIdentifier: (c: NWConnection, from: String, turn: Int)] = [:], turn = 0; public private(set) var bound: UInt16 = 0
    private let q = DispatchQueue(label: "oscsync.web", qos: .userInitiated), work = DispatchQueue(label: "oscsync.web.work", qos: .userInitiated)
    /// 页面和图标从哪拿；没有就只有接口、没有页面
    private let page: Answer?, icon: Data?
    public var hasPage: Bool { page != nil }

    public init(gate: Gate, assets: URL? = Bundle.main.resourceURL?.appendingPathComponent("web"), state: @escaping () -> [String: Any], command: @escaping (String) -> Fault?, log: @escaping (String) -> Void = { _ in }) {
        self.gate = gate; self.state = state; self.command = command; self.log = log; page = assets.flatMap(Self.compose); icon = assets.flatMap { try? Data(contentsOf: $0.appendingPathComponent("icon.png")) }
    }
    /// 测试用：本机也当陌生设备
    public func alwaysAsk() { trust = { _, _ in .ask }; ours = { _ in false } }

    /// 页面 = remote.html + design/ 里的样式和脚本，拼成一份。只有这一段脚本、这一段样式能跑，按内容的指纹认
    static func compose(_ dir: URL) -> Answer? {
        func read(_ n: String) -> String? { (try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8))?.replacingOccurrences(of: "\r\n", with: "\n") }
        func all(_ l: [String]) -> String? { let x = l.compactMap(read); return x.count == l.count ? x.joined() : nil }
        guard var h = read("remote.html"), let css = all(["osc-tokens.css", "osc-font.css", "osc-kit.css"]), let js = all(["osc-tokens.js", "osc-icons.js", "osc-name.js", "sync-disc.js", "osc-kit.js"]) else { return nil }
        h = h.replacingOccurrences(of: "/*{design css}*/", with: css).replacingOccurrences(of: "/*{design js}*/", with: js)
        func print(_ a: String, _ b: String) -> String? { guard let i = h.range(of: a), let j = h.range(of: b, range: i.upperBound..<h.endIndex) else { return nil }; return "sha256-" + Data(SHA256.hash(data: Data(h[i.upperBound..<j.lowerBound].utf8))).base64EncodedString() }
        guard let s = print("<script>", "</script>"), let c = print("<style>", "</style>") else { return nil }
        return Answer(type: "text/html; charset=utf-8", body: Data(h.utf8), more: "Content-Security-Policy: default-src 'none'; script-src '\(s)'; style-src '\(c)'; font-src data:; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n")
    }

    public func start(port: UInt16 = WebRemote.port, loopback: Bool = false) throws {
        stop(); let p = NWParameters.tcp; p.allowLocalEndpointReuse = true; (p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4; let at = NWEndpoint.Port(rawValue: port)!
        if loopback { p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: at) }; let l = try loopback ? NWListener(using: p) : NWListener(using: p, on: at), ready = DispatchSemaphore(value: 0), up = OSAllocatedUnfairLock(initialState: false)
        l.stateUpdateHandler = { [weak self, weak l] s in switch s { case .ready: self?.bound = l?.port?.rawValue ?? 0; up.withLock { $0 = true }; ready.signal(); case .failed: ready.signal(); default: break } }
        l.newConnectionHandler = { [weak self] c in self?.take(c) }; l.start(queue: q); _ = ready.wait(timeout: .now() + 3)
        if !up.withLock({ $0 }) { l.cancel(); throw HostError(W("Another program is using port \(String(port))")) }; q.sync { listener = l }
    }
    /// 等端口真的放开了才回来：马上在同一个端口上再开的话，会撞上自己
    public func stop() { let l = q.sync { () -> NWListener? in let l = listener; listener = nil; for x in open.values { x.c.cancel() }; open = [:]; bound = 0; return l }; l?.close(on: q) }

    private func take(_ c: NWConnection) {
        let from = Trust.text(c.endpoint), id = ObjectIdentifier(c)
        if !ours(c.endpoint) { let l = open.filter { !ours($0.value.c.endpoint) }, same = l.filter { $0.value.from == from }; if let old = (same.count >= Self.mostEach ? same : l.count >= Self.most ? l : [:]).min(by: { $0.value.turn < $1.value.turn }) { open[old.key] = nil; old.value.c.cancel() } }
        turn += 1; open[id] = (c, from, turn)
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c else { return }
            switch s { case .ready: self.trust(c.endpoint, c.currentPath?.localEndpoint) == .refuse ? c.cancel() : self.read(c, Data(), from); case .failed: c.cancel(); case .cancelled: self.open[id] = nil; default: break }
        }
        c.start(queue: q); q.asyncAfter(deadline: .now() + 20) { [weak c] in c?.cancel() } // 一问一答，用不了多久
    }
    private func read(_ c: NWConnection, _ had: Data, _ from: String) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [self] d, _, end, e in
            let all = had + (d ?? Data())
            switch WebAsk.parse(all) {
            case .more: if end || e != nil { c.cancel() } else { read(c, all, from) }
            case .bad: c.cancel()
            case .ask(let a): let r = c.endpoint, l = c.currentPath?.localEndpoint; work.async { [self] in let x = answer(a, r, l, from); q.async { self.say(c, x) } }
            }
        }
    }
    private func say(_ c: NWConnection, _ a: Answer) {
        let h = "HTTP/1.1 \(a.code) X\r\nContent-Type: \(a.type)\r\nContent-Length: \(a.body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\(a.more)Connection: close\r\n\r\n"
        c.send(content: Data(h.utf8) + a.body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [q] _ in q.asyncAfter(deadline: .now() + 0.5) { c.cancel() } })
    }

    private static func no(_ code: Int, _ why: String, _ word: String = "") -> Answer { Answer(code: code, body: json(word.isEmpty ? ["error": why] : ["error": why, "errorCode": word])) }
    private static func json(_ j: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8) }

    func answer(_ a: WebAsk, _ remote: NWEndpoint?, _ local: NWEndpoint?, _ from: String) -> Answer {
        guard Self.named(a.head["host"] ?? "", local) else { return Self.no(421, W("Open it with this Mac’s own address")) }
        switch a.path {
        case "/": return a.method != "GET" ? Self.no(405, "?") : page ?? Self.no(404, W("This build has no web remote"))
        case "/icon.png", "/icon-512.png", "/favicon.ico": return icon.map { Answer(type: "image/png", body: $0) } ?? Self.no(404, "?")
        case "/api/state", "/api/do": break
        default: return Self.no(404, "?")
        }
        // 一定要带 X-OscSync-Id：别的网站的网页发不出自己加的头，也就借不了你的浏览器来按
        guard let id = a.head["x-oscsync-id"], Gate.good(id) else { return Self.no(400, W("X-OscSync-Id is missing: 16 to 64 letters and digits")) }
        // 前面隔着转发程序时，看到的本机地址是转发程序的，不是真来的人的
        let passed = ["x-forwarded-for", "x-real-ip", "forwarded", "via"].contains { a.head[$0] != nil }, who = trust(remote, local)
        if who != .direct || passed {
            switch gate.check(id, a.head["x-oscsync-name"]?.removingPercentEncoding ?? "", passed ? "proxy" : from, sound: false, key: a.head["x-oscsync-key"] ?? "") {
            case .enter: break
            case .wait(let s, let code, let why): return Answer(code: 202, body: Self.json(HubServer.waiting(s, code, why)))
            case .no(let s, let w): return Self.no(403, s, w)
            }
        }
        if a.path == "/api/state" { return a.method == "GET" ? Answer(body: Self.json(state())) : Self.no(405, "?") }; if a.method != "POST" { return Self.no(405, "?") }
        let f = command(String(a.body.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)); var j = state(); if let f { j["error"] = f.text; j["errorCode"] = f.code }; return Answer(body: Self.json(j))
    }

    /// 只认用这台 Mac 的地址或名字打开的。别的网站能让自己的域名指到这台 Mac 来冒充同一个网站，靠这条挡住
    static func named(_ host: String, _ local: NWEndpoint?, me: String = ProcessInfo.processInfo.hostName) -> Bool {
        let p = host.split(separator: ":", omittingEmptySubsequences: false); guard (1...2).contains(p.count), !p[0].isEmpty, p.count == 1 || (p[1].allSatisfy(\.isNumber) && !p[1].isEmpty) else { return false }
        var h = p[0].lowercased(); if h.hasSuffix(".") { h.removeLast() }; if let ip = IPv4Address(h) { if case .hostPort(.ipv4(let l), _)? = local { return ip.rawValue == l.rawValue && "\(ip)" == h }; return false } // 不直接比：连着的那头还带着网口，直接比永远不等
        let mine = me.lowercased().split(separator: ".").first.map(String.init) ?? ""; if h == "localhost" || h == mine, !h.isEmpty { return true }; guard !mine.isEmpty, h.hasPrefix(mine + ".") else { return false }
        let rest = String(h.dropFirst(mine.count + 1)); return ["local", "lan", "home", "home.arpa", "internal"].contains(rest) || rest.range(of: #"^[a-z0-9-]+\.ts\.net$"#, options: .regularExpression) != nil
    }

    /// 手机该打开的网址：家里的网；没有就是 nil。Wi-Fi、网线优先
    public static func address(port: UInt16 = WebRemote.port) -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&head) == 0 else { return nil }; defer { freeifaddrs(head) }; var best: String?, p = head
        while let i = p { p = i.pointee.ifa_next; guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.pointee.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { Sock.text($0.pointee.sin_addr) }; if IPv4Address(ip).map(Trust.kind) == .lan, best == nil || String(cString: i.pointee.ifa_name) == "en0" { best = "http://\(ip):\(port)" } }
        return best
    }
}
