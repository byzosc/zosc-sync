// 手机作为接收端。与桌面端使用相同的钟差、队列和清空规则。
import Foundation
import Network
import AVFoundation

final class PhoneReceiver {
    enum Failure: Equatable { case unsupported, refused, disconnected, noOutput, busy }
    enum Status: Equatable {
        case connecting, waiting(String?), ready, syncing, receiving, suspended, ended(Failure)
    }
    struct Statistics {
        fileprivate(set) var probes = 0, flushes = 0
        var packets = 0, late = 0, missing = 0, overruns = 0, invalid = 0
        var rendered = 0, firstDueUS: Double?, maxErrorUS = 0.0
    }

    private let q = DispatchQueue(label: "oscsync.receiver", qos: .userInitiated)
    private let expectedHost: String
    private let audio = ReceiverAudio(), makeSpeaker: () throws -> any PhoneSink
    private var link: HubLink?, speaker: (any PhoneSink)?, timer: DispatchSourceTimer?
    private var clock = ReceiverClock(), registration: String?, requested: Int64?, permitted = false
    private var lastState: Int64 = 0, lastProbe: Int64 = 0, lastPCM: Int64 = 0, flushes = 0
    private var status: Status?, used = false
    private let change: (Status) -> Void
    private let selection: (String, Bool) -> Void, canPlay: () -> Bool
    private var lastSelected: Bool?

    /// 每次加入新建一个。回调在接收队列上，界面异步接过去。
    init(expectedHost: String, speaker: @escaping () throws -> any PhoneSink = { PhoneAudioOut() },
                canPlay: @escaping () -> Bool = { true },
                selection: @escaping (String, Bool) -> Void = { _, _ in },
                change: @escaping (Status) -> Void = { _ in }) {
        self.expectedHost = expectedHost
        makeSpeaker = speaker; self.canPlay = canPlay; self.selection = selection; self.change = change
    }

    deinit { timer?.cancel(); link?.close(); silence() }

    var statistics: Statistics {
        q.sync {
            var s = audio.statistics
            s.probes = clock.probes; s.flushes = flushes
            return s
        }
    }

    private static func now() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000) }

    func start(_ endpoint: NWEndpoint, name: String, id: String = HubLink.deviceID) {
        q.async { [self] in
            guard !used else { return }
            used = true
            let l = HubLink()
            link = l; lastState = Self.now()
            l.onState = { [weak self] j in
                let now = Self.now()
                // 不把成串 PCM 放进无界的异步队列。回调来自 HubLink 独有的网络队列。
                self?.q.sync { self?.line(j, now: now) }
            }
            l.onClosed = { [weak self] end in
                self?.q.async { [weak self] in
                    if case .bye(let s) = end, s.reason == "not_allowed" { self?.finish(.refused) }
                    else { self?.finish(.disconnected) }
                }
            }
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(10))
            t.setEventHandler { [weak self] in self?.tick(Self.now()) }
            t.resume(); timer = t
            show(.connecting)
            l.open(endpoint, rate: 0, name: name, id: id)
        }
    }

    /// 退出只断开自己的注册连接，绝不发 off，也不按同名设备恢复选择。
    func stop() { q.async { [self] in used = true; finish(nil) } }
    func busy() { q.async { [self] in used = true; show(.ended(.busy)) } }

    private func show(_ s: Status) {
        if s != status { status = s; change(s) }
    }

    private func silence() {
        audio.clear(); lastPCM = 0
        speaker?.stop(); speaker = nil
    }

    private func finish(_ error: Failure?) {
        guard let link else { return }
        self.link = nil; timer?.cancel(); timer = nil; link.close()
        permitted = false; registration = nil; clock = ReceiverClock()
        silence()
        if let error { show(.ended(error)) }
    }

    private func tick(_ now: Int64) {
        guard let link else { return }
        if now - lastState > 6_000_000 { finish(.disconnected); return }
        guard registration != nil else {
            if let requested, now - requested > 5_000_000 { finish(.unsupported) }
            return
        }
        if clock.expire(now) { silence(); if permitted { show(.syncing) } }
        if lastPCM != 0, now - lastPCM > 500_000, audio.queued == 0 {
            silence(); show(.ready)
        }
        if now - lastProbe >= (clock.probes < 4 || clock.offset == nil ? 200_000 : 500_000) {
            lastProbe = now; link.command(clock.probe(now))
        }
    }

    /// JSON 的布尔和小数都不是协议里的整数，尤其不能把 true 当作 stream 1。
    private static func integer(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              !["f", "d"].contains(String(cString: n.objCType)), let v = value as? Int64, v >= 0 else { return nil }
        return v
    }

    private func line(_ j: [String: Any], now: Int64) {
        guard link != nil else { return }
        if clock.expire(now) { silence(); if permitted { show(.syncing) } }
        if j["flush"] as? Bool == true {
            flushes += 1; silence()
            if registration != nil { show(.ready) }
            return
        }
        if j["clock"] != nil {
            guard registration != nil, let a = Self.integer(j["clock"]),
                  let b = Self.integer(j["t2"]), let c = Self.integer(j["t3"]) else { return }
            clock.reply(a, b, c, now)
            if clock.probes >= 2, let offset = clock.offset { audio.sync(offset) }
            else { silence(); if permitted { show(.syncing) } }
            return
        }
        if j["stream"] != nil || j["pcm"] != nil || j["frame"] != nil || j["at"] != nil {
            receive(j, now: now); return
        }
        guard let phase = j["phase"] as? String else { return }
        lastState = now
        if phase == "waiting" {
            if requested != nil { finish(.refused); return }
            show(.waiting(j["code"] as? String)); return
        }
        guard !expectedHost.isEmpty, let host = j["host"] as? [String: Any],
              host["id"] as? String == expectedHost else { finish(.refused); return }
        guard let list = j["receivers"] as? [[String: Any]] else { finish(.unsupported); return }
        if requested == nil {
            requested = now; link?.command("listen"); show(.connecting); return
        }
        if j["errorCode"] as? String != nil || j["error"] as? String != nil { finish(.refused); return }
        guard let id = j["listener"] as? String else {
            if registration != nil { finish(.disconnected) }
            return
        }
        guard (8...32).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              registration == nil || registration == id else { finish(.refused); return }
        if registration == nil { registration = id; tick(now) }
        let own = list.filter { $0["id"] as? String == id }
        guard own.count == 1, let flag = own[0]["on"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID() else { finish(.refused); return }
        let selected = flag.boolValue
        if lastSelected != selected { lastSelected = selected; selection(id, selected) }
        permitted = selected && phase == "on" && j["mute"] as? Bool != true && j["calibration"] as? String != "running"
        if !permitted {
            silence(); show(selected && phase == "on" ? .suspended : .ready)
        } else if speaker == nil {
            show(clock.probes < 2 ? .syncing : .ready)
        }
    }

    private func receive(_ j: [String: Any], now: Int64) {
        guard permitted, clock.probes >= 2, clock.offset != nil else { return }
        guard let stream = Self.integer(j["stream"]), let frame = Self.integer(j["frame"]), let at = Self.integer(j["at"]),
              let text = j["pcm"] as? String, text.utf8.count == (ReceiverAudio.bytes + 2) / 3 * 4,
              let data = Data(base64Encoded: text), data.count == ReceiverAudio.bytes else {
            // Drop only the corrupt frame. Do not tear down the output and restart the audio session.
            return
        }
        guard audio.put(stream: stream, frame: frame, at: at, pcm: data, now: now) else { return }
        lastPCM = now
        if speaker == nil {
            do {
                let output = try makeSpeaker(), rate = output.rate
                speaker = output
                guard rate.isFinite, rate > 0 else { finish(.noOutput); return }
                output.changed = { [weak self, weak output] in
                    self?.q.async { [weak self, weak output] in
                        guard let self, let output, self.speaker === output else { return }
                        self.silence(); self.show(.ready)
                    }
                }
                try output.start { [audio, canPlay] heard, n, out in
                    // 停止或开始系统广播后，立即阻止回授。
                    guard canPlay() else { out.update(repeating: 0, count: n * 2); return }
                    audio.render(heard: heard, frames: n, out: out, rate: rate)
                }
            } catch { finish(.noOutput); return }
        }
        show(.receiving)
    }
}
