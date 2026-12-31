import Foundation
import Network

/// Where to look for computers.
///
/// Debug builds in the simulator know pretend computers (TestSupport/FakeHost.swift) and nothing else. The simulator shares the Mac's network,
/// and a test must never make a real computer in the house ask "allow this device?". Set OSCSYNC_REAL=1 to reach real ones.
enum Finder {
    static func make() -> HostSearch? {
        #if DEBUG
        if pretend || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return PretendSearch() }
        #endif
        return nil // HostKeeper's own
    }

    /// The same for an address somebody typed: a pretend computer is always on this Mac
    static func mayReach(_ address: String) -> Bool { !pretend || address.hasPrefix("127.") }

    #if DEBUG && targetEnvironment(simulator)
    private static let pretend = ProcessInfo.processInfo.environment["OSCSYNC_REAL"] == nil
    #else
    private static let pretend = false
    #endif
}

#if DEBUG
/// Reads the notes that pretend computers leave on this Mac
final class PretendSearch: HostSearch {
    var onFound: ([HostFinder.Host]) -> Void = { _ in }, onStatus: (HostFinder.Status) -> Void = { _ in }
    private let q = DispatchQueue(label: "oscsync.pretend"); private var timer: DispatchSourceTimer?, last: [HostFinder.Host]?

    func start() {
        q.async { [self] in
            timer?.cancel(); last = nil; onStatus(.searching)
            let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now(), repeating: 0.3); t.setEventHandler { [weak self] in self?.look() }; t.resume(); timer = t
        }
    }
    func stop() { q.async { [self] in timer?.cancel(); timer = nil } }

    private func look() {
        // From a program on the Mac, and from a test in this simulator
        let all = URL(fileURLWithPath: "/tmp/oscsync-fakehosts"), folders = [all] + (ProcessInfo.processInfo.environment["SIMULATOR_UDID"].map { [all.appendingPathComponent($0)] } ?? [])
        let files = folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
        // While a note is being replaced the new one lies next to it for a moment, under another name
        let l = files.filter { $0.pathExtension == "json" }.compactMap { f -> HostFinder.Host? in
            guard let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(d) < 3,
                  let j = (try? Data(contentsOf: f)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any], let name = j["name"] as? String, let id = j["id"] as? String, let n = j["port"] as? Int, let port = NWEndpoint.Port(rawValue: UInt16(clamping: n)) else { return nil }
            return .init(name: name, endpoint: .hostPort(host: "127.0.0.1", port: port), key: id, version: j["version"] as? Int ?? 2, os: "test")
        }.sorted { $0.name < $1.name }
        if l != last { last = l; onFound(l) }
    }
}
#endif
