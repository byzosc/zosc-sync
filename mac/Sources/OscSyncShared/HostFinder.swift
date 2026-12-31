// 在局域网里找主机（_oscsync._tcp）
import Foundation
import Network

/// 找主机的零件，测试时换成假的
public protocol HostSearch: AnyObject {
    var onFound: ([HostFinder.Host]) -> Void { get set }
    var onStatus: (HostFinder.Status) -> Void { get set }
    func start()
    func stop()
}

public final class HostFinder: HostSearch {
    public struct Host: Identifiable, Hashable {
        public let name: String, endpoint: NWEndpoint
        /// 主机编号（TXT 里的 id），旧主机没有
        public let key: String?
        /// 协议版本和系统，没报就是 nil
        public let version: Int?, os: String?
        public var id: String { key ?? name }
        public init(name: String, endpoint: NWEndpoint, key: String? = nil, version: Int? = nil, os: String? = nil) { self.name = name; self.endpoint = endpoint; self.key = key; self.version = version; self.os = os }
    }
    public enum Status: Equatable {
        case searching
        /// 系统没让用本地网络
        case denied
        /// 出了别的毛病，会自己再试
        case broken(String)
    }

    public var onFound: ([Host]) -> Void = { _ in }, onStatus: (Status) -> Void = { _ in }
    public static let service = "_oscsync._tcp"
    // 在部分 Mac 上默认搜索域就绪后仍收不到本地广播。主机和音箱都明确搜索局域网。
    #if os(macOS)
    public static let browseDomain: String? = "local."
    #else
    public static let browseDomain: String? = nil
    #endif
    private var browser: NWBrowser?, retry: DispatchWorkItem?, barred = false; private let queue: DispatchQueue, type: String
    /// queue：回调在哪条队上来。type：测试时换个名字，免得碰到家里真的主机
    public init(queue: DispatchQueue = .main, type: String = HostFinder.service) { self.queue = queue; self.type = type }

    public func start(_ found: @escaping ([Host]) -> Void) { onFound = found; start() }

    public func start() {
        stop()
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: Self.browseDomain), using: NWParameters()); browser = b
        b.stateUpdateHandler = { [weak self, weak b] s in
            guard let self, let b, b === self.browser else { return }
            switch s {
            case .ready:
                // 没权限时它也先说准备好了，过一会儿才说不让。刚被拒过的，站稳两秒才算，不然每重开一次，界面就跳一下
                if !self.barred { self.onStatus(.searching); return }
                self.queue.asyncAfter(deadline: .now() + 2) { [weak self, weak b] in guard let self, let b, b === self.browser, self.barred, case .ready = b.state else { return }; self.barred = false; self.onStatus(.searching) }
            case .waiting(let e): self.barred = Self.denied(e); self.onStatus(self.barred ? .denied : .broken(e.localizedDescription)); if self.barred { self.again(5) } // 用户去设置里打开之后，它自己不一定会醒
            case .failed(let e): self.barred = Self.denied(e); self.onStatus(Self.denied(e) ? .denied : .broken(e.localizedDescription)); self.again() // 切到后台再回来，系统会把它作废，得重开一个
            default: break
            }
        }
        b.browseResultsChangedHandler = { [weak self, weak b] list, _ in guard let self, let b, b === self.browser else { return }; if !list.isEmpty { self.barred = false }; self.onFound(Self.hosts(list)) }
        b.start(queue: queue)
    }
    public func stop() { retry?.cancel(); retry = nil; browser?.cancel(); browser = nil }
    private func again(_ seconds: Double = 2) { retry?.cancel(); let w = DispatchWorkItem { [weak self] in self?.start() }; retry = w; queue.asyncAfter(deadline: .now() + seconds, execute: w) }

    /// 同一台电脑只留一条：它改名、重启时，旧名字的广播还没消失，同一个编号会有两条。正用着的那条优先，不然留新冒出来的
    public static func once(_ l: [Host], before: [Host], using: NWEndpoint?) -> [Host] {
        var keep: [String: Int] = [:]
        for (i, h) in l.enumerated() {
            guard let k = h.key else { continue }; guard let j = keep[k] else { keep[k] = i; continue }
            if l[j].endpoint != using, h.endpoint == using || before.contains(l[j]) && !before.contains(h) { keep[k] = i }
        }
        return l.enumerated().filter { i, h in h.key.map { keep[$0] == i } ?? true }.map(\.element)
    }

    /// 已选的主机按编号找。只有旧记录和旧公告都没有编号时才用唯一的原名。
    public static func selected(in hosts: [Host], id: String, name: String?) -> Host? {
        if let host = hosts.first(where: { $0.key == id }) { return host }
        guard name == nil || name == id else { return nil }
        let legacy = hosts.filter { $0.name == id }
        return legacy.count == 1 && legacy[0].key == nil ? legacy[0] : nil
    }

    /// 系统没给「本地网络」
    public static func denied(_ e: NWError) -> Bool { if case .dns(let c) = e { return c == -65570 }; return false } // kDNSServiceErr_PolicyDenied

    private static func hosts(_ list: Set<NWBrowser.Result>) -> [Host] {
        list.compactMap { r -> Host? in
            guard case .service(let n, _, _, _) = r.endpoint else { return nil }
            var t: NWTXTRecord?; if case .bonjour(let x) = r.metadata { t = x }
            return Host(name: n, endpoint: r.endpoint, key: t?["id"].flatMap { $0.isEmpty ? nil : $0 }, version: t?["v"].flatMap { Int($0) }, os: t?["os"])
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
