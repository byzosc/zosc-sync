// 主机每半秒报来的一行状态。字段见 docs/protocol.md；旧主机没有的字段是 nil，界面照着决定给不给那个按钮
import Foundation
import CoreFoundation

public struct HostState: Equatable {
    public enum Phase: String { case waiting, off, connecting, on }
    public struct Targets: Hashable, Sendable {
        public var speaker: Bool, pod: Bool
        public init(speaker: Bool = true, pod: Bool = true) { self.speaker = speaker; self.pod = pod }
        public var both: Bool { speaker && pod }
    }
    public struct Item: Equatable, Identifiable { public var id: String, name: String, on: Bool; public init(id: String, name: String, on: Bool) { self.id = id; self.name = name; self.on = on } }
    /// 一次在线登记的编号。名字可以相同，重连后不能按名字恢复选择。
    public struct Receiver: Equatable, Identifiable {
        public let id: String, name: String, on: Bool, volume: Int
        public init?(id: String, name: String, on: Bool, volume: Int) {
            guard (8...32).contains(id.utf8.count),
                  id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  (0...100).contains(volume) else { return nil }
            self.id = id; self.name = name; self.on = on; self.volume = volume
        }
    }
    public struct Media: Equatable { public var app: String, title: String, artist: String, playing: Bool; public init(app: String, title: String, artist: String, playing: Bool) { self.app = app; self.title = title; self.artist = artist; self.playing = playing } }

    public var phase = Phase.off
    /// 主机的原话，可能是空的
    public var message = ""
    /// 等着点允许时，两边屏幕上都有的四位号码
    public var code: String?
    /// 0–100。speakerVolume：主机没有能调的音箱时是 nil
    public var podVolume: Double?, speakerVolume: Double?
    public var mute: Bool?
    /// 几个音箱的音量是不是一起调。主机只记着这个选择，好让每台设备看到的一样，怎么算是拖的那头的事。旧主机没有，也不认得 link
    public var linked: Bool?
    public var rear = false
    /// HomePod 晚多少毫秒
    public var offset: Double?
    /// 自动量出来的那个数（没量过是默认值）；微调显示跟它差多少，「回到自动」就是回到它。旧主机没有
    public var offsetAuto: Double?
    /// 11025 / 22050 / 66150
    public var latency: Int?
    /// 谁在传声音；空 = 主机自己的
    public var source = "", speaker = ""
    public var level = 0.0
    /// 音箱和 HomePod 现在差多少毫秒，正负都有。没在放、还没量到都是 nil；旧主机没量到时报 0，也当没量到
    public var err: Double?
    /// 该放却放不下去的原因，固定短码：homepod_missing、homepod_lost、homepod_refused（家庭 App 里没开放）、speaker_missing、speaker_lost、no_capture、signed_out、late、other。
    /// phase 是 connecting：主机自己还在试；是 off：它不试了
    public var trouble: String?
    /// 这次打开以后，两边一起响过没有。没响过的别说「断了」：它还在找、在连。旧主机没有
    public var played: Bool?
    /// 主机不试了的时候，跟着停掉的是哪台设备的声音；主机自己的声音不会停，是 nil
    public var ended: String?
    /// 用麦克风对齐：running、done、failed；没对过是 nil
    public var calibration: String?
    /// 主机管得了播放器（有 media 这个字段）；正在放什么它不一定说得出，那时 media 是 nil
    public var hasPlayer = false, media: Media?
    public var outputs: [Item]?, pods: [Item]?
    /// 主机已确认的选择。尚未收到完整的两个布尔值时为 nil，保留旧版操作。
    public var targets: Targets?
    public private(set) var targetsPending = false
    /// nil 表示主机没有这个功能，空数组表示暂时没有电脑接收声音。
    public var receivers: [Receiver]?
    public var canRoute = false
    /// An idle controller may prepare a local selection. This does not grant routing.
    public private(set) var idleController = false
    /// A freshness hint for this source on this host. It does not grant speaker control.
    public private(set) var layoutEpoch: String?

    /// Missing or re-registered speakers must stay off, even if their display names match.
    public func previewLevels(from previous: HostState) -> [String: Int] {
        guard phase == .off, !bye, let hostId, !hostId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              previous.hostId == hostId, let layoutEpoch, previous.layoutEpoch == layoutEpoch,
              previous.phase == .on, previous.canRoute, !previous.bye else { return [:] }
        let live = Set((receivers ?? []).map(\.id))
        var result = [String: Int]()
        for row in previous.receivers ?? [] where row.on && live.contains(row.id) { result[row.id] = row.volume }
        return result
    }
    /// 仅标记本连接还在等回执的操作。勾选和音量始终由主机确认。
    private(set) var awaitingCommand = false
    private(set) var pendingReceiver: String?
    /// 选的那个 HomePod 叫什么，不在网上也写着；空的 = 哪个都行。旧主机没有，也不认得 again
    public var pod: String?
    /// message、error 是哪种话：zh 或 en。跟界面不是一种，就照短码自己说
    public var lang: String?
    /// 主机的编号和名字：同一台电脑换了地址还是这个编号
    public var hostId: String?, hostName: String?
    /// 这条连接上主机办完了几条命令；nil = 旧主机，不回执
    public var acks: Int?
    /// 最近一条命令为什么没办成：给人看的话，和给程序看的短码（bad_value、unknown_command、not_found、failed）
    public var error: String?, errorCode: String?
    /// reason：再见时是为什么停的；等着点允许、又没有号码时，是为什么还没问到（见 Trouble.Hold）
    public var bye = false, reason: String?

    public init() {}

    public init?(line: Data) { guard let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }; self.init(j) }

    public init(_ j: [String: Any]) {
        func text(_ k: String) -> String? { j[k] as? String }
        // 对方报什么都不能把这边弄崩：不像话的数当没报，音量收进 0–100
        func number(_ k: String) -> Double? { (j[k] as? NSNumber).map(\.doubleValue).flatMap { abs($0) <= 1e6 ? $0 : nil } }
        func percent(_ k: String) -> Double? { number(k).map { max(0, min(100, $0)) } }
        func items(_ k: String) -> [Item]? { (j[k] as? [Any])?.compactMap { x in guard let d = x as? [String: Any], let id = d["id"] as? String else { return nil }; return Item(id: id, name: d["name"] as? String ?? id, on: d["on"] as? Bool ?? false) } }
        phase = text("phase").flatMap(Phase.init) ?? .off; message = text("message") ?? ""; code = text("code")
        podVolume = percent("podVolume"); speakerVolume = (number("speakerVolume") ?? -1) < 0 ? nil : percent("speakerVolume"); mute = j["mute"] as? Bool; linked = j["linked"] as? Bool
        rear = j["rear"] as? Bool ?? false; offset = number("offset"); offsetAuto = number("offsetAuto"); latency = number("latency").map { Int($0) }
        source = text("source") ?? ""; speaker = text("speaker") ?? ""; level = number("level") ?? 0; trouble = text("trouble"); played = j["played"] as? Bool; ended = text("ended").flatMap { $0.isEmpty ? nil : $0 }; calibration = text("calibration")
        hasPlayer = j["media"] != nil
        if let m = j["media"] as? [String: Any] { media = Media(app: m["app"] as? String ?? "", title: m["title"] as? String ?? "", artist: m["artist"] as? String ?? "", playing: m["playing"] as? Bool ?? false) }
        outputs = items("outputs"); pods = items("pods"); pod = text("pod"); lang = text("lang")
        func flag(_ value: Any?) -> Bool? {
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            return n.boolValue
        }
        if let pair = j["targets"] as? [String: Any],
           let speaker = flag(pair["speaker"]), let pod = flag(pair["pod"]) {
            targets = Targets(speaker: speaker, pod: pod)
        }
        if let list = j["receivers"] as? [Any] {
            var seen = Set<String>()
            receivers = list.compactMap { raw in
                guard let d = raw as? [String: Any], let id = d["id"] as? String, let name = d["name"] as? String,
                      let on = flag(d["on"]), let n = d["volume"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let v = Int(exactly: n.doubleValue), let receiver = Receiver(id: id, name: name, on: on, volume: v),
                      seen.insert(id).inserted else { return nil }
                return receiver
            }
            let controller = j["listener"] == nil && (j["bye"] == nil || flag(j["bye"]) == false)
            idleController = controller && text("phase") == "off" && flag(j["canRoute"]) == false
            // Older hosts can report capability separately, without a playback phase.
            canRoute = controller && flag(j["canRoute"]) == true && (j["phase"] == nil || phase == .on || phase == .connecting)
            if controller, let rawPhase = text("phase"), Phase(rawValue: rawPhase) != nil, phase != .waiting,
               let epoch = text("layoutEpoch"), epoch.utf8.count == 32,
               epoch.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
                layoutEpoch = epoch
            }
        }
        if let h = j["host"] as? [String: Any] { hostId = h["id"] as? String; hostName = h["name"] as? String }
        acks = number("acks").map { Int($0) }; err = phase == .on ? number("err") : nil; if acks == nil, err == 0 { err = nil }
        if targets?.both == false { err = nil }
        error = text("error"); errorCode = text("errorCode"); bye = j["bye"] as? Bool ?? false; reason = text("reason")
    }

    /// 命令发出去了、主机还没回执时，先按“会办成”显示，滑条就不会被旧状态拽回去
    public mutating func expect(_ command: String) {
        let a = command.split(separator: " "), v = a.count > 1 ? Double(a[1]) : nil, id = a.count > 1 ? String(a[1]) : ""
        if canRoute || targets != nil { awaitingCommand = true }
        switch a.first {
        case "on": trouble = nil; ended = nil; if phase == .off { phase = .connecting; if played != nil { played = false } }
        case "again": trouble = nil; ended = nil; err = nil; if phase == .off, played != nil { played = false }; phase = .connecting
        case "off": phase = .off; err = nil; trouble = nil; ended = nil
        case "podvol": if let v { podVolume = max(0, min(100, v)) }
        case "speaker": if let v { let n = max(0, min(100, v)); if mute != nil, n > speakerVolume ?? 0 { mute = false }; speakerVolume = n } // 调大才取消静音
        case "mute": if let v, mute != nil { mute = v > 0 }
        case "link": if let v, linked != nil { linked = v > 0 }
        case "receiver", "rvol": if canRoute { pendingReceiver = id }
        case "targets": targetsPending = targets != nil
        case "rear": if let v { rear = v > 0 }
        case "offset": if let v { offset = v }
        case "latency": if let v, let n = Int(exactly: v) { latency = n }
        case "play": media?.playing = true
        case "pause": media?.playing = false
        case "toggle": media?.playing.toggle()
        case "output": pick(&outputs, id)
        case "pod": if played != nil, pods?.first(where: { $0.id == id })?.on == false { played = false }; pick(&pods, id); if pod != nil, let i = pods?.first(where: { $0.id == id }) { pod = i.name }
        default: break
        }
    }
    private func pick(_ l: inout [Item]?, _ id: String) { guard let k = l?.firstIndex(where: { $0.id == id }) else { return }; for i in l!.indices { l![i].on = i == k } }
}
