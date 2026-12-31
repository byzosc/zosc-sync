import Foundation
import CoreFoundation

/// 主机将两个开关一起保存，跟设备编号、音量和静音分开。
public struct OutputTargets: Equatable, Sendable {
    public var speaker: Bool, pod: Bool
    public var both: Bool { speaker && pod }
    public var command: String { "targets \(speaker ? 1 : 0) \(pod ? 1 : 0)" }
    var fields: [String: Bool] { ["speaker": speaker, "pod": pod] }

    // Use a single string locally. UserDefaults can consider NSNumber(1) and
    // true equal and ignore a repair of malformed boolean fields.
    var preference: String { (speaker ? "1" : "0") + (pod ? "1" : "0") }
    init(preference: Any) {
        let pair = preference as? String
        self.init(speaker: pair == "10" || pair == "11", pod: pair == "01" || pair == "11")
    }

    public init(speaker: Bool = true, pod: Bool = true) {
        self.speaker = speaker; self.pod = pod
    }

    public init?(_ raw: Any?) {
        func flag(_ value: Any?) -> Bool? {
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            return n.boolValue
        }
        guard let d = raw as? [String: Any], let s = flag(d["speaker"]), let p = flag(d["pod"]) else { return nil }
        self.init(speaker: s, pod: p)
    }
}

/// 本机源跟随会话，不跟随输出连接。重建输出时保留静音采集，避免系统把原声还给未选的喇叭。
final class SessionCapture: SoundSource {
    let base: SoundSource
    var ring: Ring { base.ring }
    var level: Float { base.level }
    var rate: Int { base.rate }
    var bursty: Bool { base.bursty }
    private let lock = NSCondition()
    private var opening = false, openNow = false, ended = false
    var active: Bool { lock.withLock { openNow && !ended } }

    init(_ base: SoundSource) { self.base = base }
    func moved() { base.moved() }

    func open() throws {
        lock.lock()
        while opening && !ended { lock.wait() }
        if ended { lock.unlock(); throw HostError("") }
        if openNow { lock.unlock(); return }
        opening = true; lock.unlock()
        let result = Result { try base.open() }
        lock.lock()
        opening = false
        if case .success = result { openNow = true }
        let cancelled = ended
        lock.broadcast(); lock.unlock()
        if cancelled { base.close(); throw HostError("") }
        try result.get()
    }

    // Engine 只结束输出。HostSync 在来源结束或恢复系统放音时调用 finish。
    func close() {}
    func finish() {
        lock.lock()
        let stop = !ended && (openNow || opening)
        ended = true; lock.broadcast(); lock.unlock()
        if stop { base.close() }
    }
}
