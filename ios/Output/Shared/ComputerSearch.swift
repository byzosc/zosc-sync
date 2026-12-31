import CryptoKit
import dnssd
import Foundation
import Network

/// Finds computers and where exactly they are: iOS wants an address and a port, a name on the network is not enough
final class ComputerSearch {
    struct Found: Equatable, Codable {
        /// The same computer has the same id every time, in every process. iOS remembers it.
        var id: UUID
        var key: String, name: String, host: String, port: UInt16, laptop: Bool
        var endpoint: NWEndpoint { .hostPort(host: .init(host), port: .init(rawValue: port) ?? 8791) }
    }

    private let finder: HostSearch, q = DispatchQueue(label: "oscsync.search")
    private var found: [String: Found] = [:], asking: [String: Resolver] = [:], tell: ([Found]) -> Void = { _ in }

    init(finder: HostSearch? = nil) { self.finder = finder ?? HostFinder() }

    /// `changed` comes on the main queue with everything that is there now
    func start(_ changed: @escaping ([Found]) -> Void) {
        tell = changed
        finder.onFound = { [weak self] l in DispatchQueue.main.async { self?.look(l) } }
        finder.start()
    }
    func stop() { finder.stop(); asking = [:] }

    private func look(_ l: [HostFinder.Host]) {
        for k in found.keys where !l.contains(where: { $0.id == k }) { found[k] = nil }
        for h in l {
            if case .hostPort(let host, let port) = h.endpoint { add(h, "\(host)", port.rawValue); continue }
            guard case .service(let name, let type, let domain, _) = h.endpoint, asking[h.id] == nil else { continue }
            asking[h.id] = Resolver(name, type, domain) { [weak self] host, port in DispatchQueue.main.async { self?.asking[h.id] = nil; self?.add(h, host, port) } }
        }
        tell(sorted)
    }
    private var sorted: [Found] { found.values.sorted { $0.name < $1.name } }
    private func add(_ h: HostFinder.Host, _ host: String, _ port: UInt16) {
        let f = Found(id: Self.id(h.id), key: h.id, name: h.name, host: host, port: port, laptop: h.os == "mac"); found[h.id] = f; Self.remember(f); tell(sorted)
    }

    /// Made from the computer's own id, so that nothing has to be stored for it
    static func id(_ key: String) -> UUID { let b = Array(SHA256.hash(data: Data(("oscsync " + key).utf8)).prefix(16)); return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6] & 0x0F | 0x50, b[7], b[8] & 0x3F | 0x80, b[9], b[10], b[11], b[12], b[13], b[14], b[15])) }

    /// iOS may show a computer it knows from last time and start a new process for it, before anything was searched for
    func remembered(_ id: UUID) -> Found? { Self.memory[id.uuidString] }
    private static var memory: [String: Found] { HubLink.store.data(forKey: "computers").flatMap { try? JSONDecoder().decode([String: Found].self, from: $0) } ?? [:] }
    private static func remember(_ f: Found) { var m = memory; if m[f.id.uuidString] == f { return }; m[f.id.uuidString] = f; HubLink.store.set(try? JSONEncoder().encode(m), forKey: "computers") }

    /// Asks the network for the host name and port behind a service, without knocking on the door
    private final class Resolver {
        private var ref: DNSServiceRef?; private let done: (String, UInt16) -> Void
        init(_ name: String, _ type: String, _ domain: String, _ done: @escaping (String, UInt16) -> Void) {
            self.done = done
            let e = DNSServiceResolve(&ref, 0, 0, name, type, domain, { _, _, _, error, _, target, port, _, _, me in
                guard error == kDNSServiceErr_NoError, let target, let me else { return }
                var h = String(cString: target); if h.hasSuffix(".") { h.removeLast() }
                Unmanaged<Resolver>.fromOpaque(me).takeUnretainedValue().done(h, UInt16(bigEndian: port))
            }, Unmanaged.passUnretained(self).toOpaque())
            if e == kDNSServiceErr_NoError, let ref { DNSServiceSetDispatchQueue(ref, .main) }
        }
        deinit { if let ref { DNSServiceRefDeallocate(ref) } }
    }
}
