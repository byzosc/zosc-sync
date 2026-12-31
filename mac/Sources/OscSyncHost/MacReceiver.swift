// 远端主机的一只音箱。返回的 PCM 只在本地渲染，不转交声源或本机的 Engine。
import Foundation
import Network
import OSLog
import os
import OscSyncShared

/// Volume on the output actually opened by this receiver. Test speakers may
/// implement this without opening or changing any Core Audio device.
public protocol ReceiverVolume: SpeakerOut {
    var outputVolume: Double? { get set }
    var outputMuted: Bool { get set }
}

extension DeviceSpeaker: ReceiverVolume {
    public var outputVolume: Double? {
        get { device.volume }
        set { device.volume = newValue }
    }
    public var outputMuted: Bool {
        get { device.muted }
        set { device.muted = newValue }
    }
}

public final class MacReceiver {
    public enum Failure: Equatable { case unsupported, refused, disconnected, noOutput, busy, wrongHost }
    public enum Status: Equatable {
        case connecting, waiting(String?), ready, syncing, receiving, suspended, ended(Failure)
    }
    public enum InputSignal { case quiet, silent }
    public struct Input {
        public fileprivate(set) var volume: Int?
        public fileprivate(set) var signal: InputSignal?
    }
    // Only the receiver queue examines incoming PCM. Report a sustained low
    // level before local processing, never a diagnosis of the source app.
    struct Meter {
        private var stream: Int64 = 0, frame: Int64 = 0
        private var quiet = 0, silent = 0
        private static let window = 2 * 44_100

        mutating func observe(_ pcm: Data, stream: Int64, frame: Int64) -> InputSignal? {
            if stream != self.stream || frame - self.frame != ReceiverAudio.frames {
                quiet = 0; silent = 0
            }
            self.stream = stream; self.frame = frame
            // Both channels, about -30 dBFS. Scan outside the render lock.
            let peak = pcm.withUnsafeBytes { bytes -> Int in
                var peak = 0
                for i in stride(from: 0, to: bytes.count, by: 2) {
                    let value = bytes.loadUnaligned(fromByteOffset: i, as: Int16.self)
                    peak = max(peak, abs(Int(Int16(littleEndian: value))))
                    if peak >= 1024 { break }
                }
                return peak
            }
            if silent == Self.window && peak != 0 { quiet = 0 }
            quiet = peak < 1024 ? min(Self.window, quiet + ReceiverAudio.frames) : 0
            silent = peak == 0 ? min(Self.window, silent + ReceiverAudio.frames) : 0
            if silent == Self.window { return .silent }
            return quiet == Self.window ? .quiet : nil
        }
    }
    private var meter = Meter()
    private let incoming = OSAllocatedUnfairLock(initialState: Input())
    public var input: Input { incoming.withLock { $0 } }
    public struct Statistics {
        public fileprivate(set) var probes = 0, flushes = 0, staleClockReplies = 0
        public fileprivate(set) var beforeSync = 0, beforeSyncOverruns = 0
        public fileprivate(set) var outputStalls = 0, outputChanges = 0
        public internal(set) var expiredOnStall = 0, expiredOnChange = 0
        public internal(set) var packets = 0, late = 0, missing = 0, overruns = 0, invalid = 0
        public internal(set) var rendered = 0, firstDueUS: Double?, maxErrorUS = 0.0
        public internal(set) var uncovered = 0, deviceGaps = 0
    }

    public static func localSpeaker() throws -> SpeakerOut {
        // 不跟随系统的 AirPlay 或聚合输出。机器没有内置扬声器时才用系统选中的本地音箱。
        guard let d = Device.builtIn() ?? Device.speakers().first(where: { $0 == Device.defaultOutput() }) else {
            throw HostError(W("This Mac has no speaker"), .noSpeaker)
        }
        return try DeviceSpeaker(d, follows: false)
    }

    private let q = DispatchQueue(label: "oscsync.receiver", qos: .userInitiated)
    private let audio = ReceiverAudio(), makeSpeaker: () throws -> SpeakerOut
    // A selected listener may get PCM before the host's first clock reply.
    // Hold at most one probe's worth on q. Never open an output without sync.
    private struct Packet {
        let stream, frame, at: Int64
        let data: Data
    }
    private static let pendingLimit = (Int(ReceiverClock.probeTimeout) * 44_100 / 1_000_000
                                       + ReceiverAudio.frames - 1) / ReceiverAudio.frames
    private var pending = [Packet]()
    private var beforeSync = 0, beforeSyncOverruns = 0, staleClockReplies = 0
    private var outputStalls = 0, outputChanges = 0, renderedAtRetry: Int?
    private var link: HubLink?, speaker: SpeakerOut?, timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private var clock = ReceiverClock(), registration: String?, requested: Int64?, permitted = false
    private var lastState: Int64 = 0, lastProbe: Int64 = 0, lastPCM: Int64 = 0, flushes = 0
    private var status: Status?, used = false
    private static let health = Logger(subsystem: "com.zosc.oscsync", category: "audio-flow")
    private var sampledAt: Int64 = 0, previous = Statistics()
    private let change: (Status) -> Void
    private let selection: (String, Bool) -> Void, canPlay: () -> Bool
    private var lastSelected: Bool?
    private var peer: HostIdentity

    /// 每次加入新建一个。回调在接收队列上，界面异步接过去。
    public init(speaker: @escaping () throws -> SpeakerOut = MacReceiver.localSpeaker,
                hostID: String? = nil,
                canPlay: @escaping () -> Bool = { true },
                selection: @escaping (String, Bool) -> Void = { _, _ in },
                change: @escaping (Status) -> Void = { _ in }) {
        peer = HostIdentity(hostID)
        makeSpeaker = speaker; self.canPlay = canPlay; self.selection = selection; self.change = change
    }

    deinit { timer?.cancel(); link?.close(); silence() }

    /// Only the local receiving panel accesses these controls. A remote
    /// volume command must never change the Mac's own output settings.
    public var quietBoost: Bool {
        get { audio.quietBoost }
        set { audio.quietBoost = newValue }
    }

    private let device = OSAllocatedUnfairLock<ReceiverVolume?>(uncheckedState: nil)
    public var outputDevice: ReceiverVolume? { device.withLockUnchecked { $0 } }

    public var statistics: Statistics { q.sync { snapshot() } }
    private func snapshot() -> Statistics {
        var s = audio.statistics
        s.probes = clock.probes; s.flushes = flushes; s.staleClockReplies = staleClockReplies
        s.beforeSync = beforeSync; s.beforeSyncOverruns = beforeSyncOverruns
        s.outputStalls = outputStalls
        s.outputChanges = outputChanges
        return s
    }

    private static func now() -> Int64 { Clock.nanos() / 1000 }

    public func start(_ endpoint: NWEndpoint, name: String, id: String = HubLink.deviceID) {
        q.async { [self] in
            guard !used else { return }
            used = true
            let l = HubLink()
            link = l; lastState = Self.now()
            sampledAt = lastState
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
    public func stop() { q.sync { used = true; finish(nil) } }
    func busy() { q.async { [self] in used = true; show(.ended(.busy)) } }

    private func show(_ s: Status) {
        if s != status { status = s; change(s) }
    }

    private func silence() {
        pending.removeAll(keepingCapacity: true)
        meter = Meter()
        incoming.withLock { $0 = Input() }
        audio.clear(); lastPCM = 0; renderedAtRetry = nil
        closeOutput()
    }

    private func closeOutput() {
        device.withLockUnchecked { $0 = nil }
        speaker?.stop(); speaker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
    }

    enum OutputInterruption { case stall, change }

    // A sample-rate or device notification does not end the stream. The
    // replacement renders the unexpired tail using its own rate and clock.
    private func recoverOutput(_ reason: OutputInterruption) {
        switch reason {
        case .stall: outputStalls += 1
        case .change: outputChanges += 1
        }
        closeOutput()
        let now = Self.now()
        guard permitted, canPlay() else { silence(); show(.ready); return }
        if clock.expire(now) { silence(); show(.syncing); return }
        guard audio.prepareReplacement(at: now, reason: reason) else {
            silence(); show(.ready); return
        }
        // Never cycle a broken device indefinitely. A successful render
        // (including digital silence) allows a later independent recovery.
        let rendered = audio.statistics.rendered
        guard renderedAtRetry != rendered else { finish(.noOutput); return }
        renderedAtRetry = rendered
        startOutput()
    }

    private func finish(_ error: Failure?) {
        guard let link else { return }
        self.link = nil; timer?.cancel(); timer = nil; link.close()
        silence()
        if let error { show(.ended(error)) }
    }

    private func tick(_ now: Int64) {
        guard let link else { return }
        if now - sampledAt >= 10_000_000 {
            let s = snapshot()
            let p = previous
            if s.staleClockReplies != p.staleClockReplies {
                Self.health.notice("return staleClockReplies=\(s.staleClockReplies - p.staleClockReplies)")
            }
            if s.outputStalls != p.outputStalls {
                Self.health.notice("return outputStalls=\(s.outputStalls - p.outputStalls) expiredOnStall=\(s.expiredOnStall - p.expiredOnStall)")
            }
            if s.outputChanges != p.outputChanges {
                Self.health.notice("return outputChanges=\(s.outputChanges - p.outputChanges) expiredOnChange=\(s.expiredOnChange - p.expiredOnChange)")
            }
            if speaker != nil || s.packets != p.packets || s.flushes != p.flushes || s.beforeSync != p.beforeSync {
                Self.health.notice("return packets=\(s.packets - p.packets) late=\(s.late - p.late) missing=\(s.missing - p.missing) invalid=\(s.invalid - p.invalid) overruns=\(s.overruns - p.overruns) flush=\(s.flushes - p.flushes) deviceGaps=\(s.deviceGaps - p.deviceGaps) uncovered=\(s.uncovered - p.uncovered) played=\(s.rendered - p.rendered) beforeSync=\(s.beforeSync - p.beforeSync) beforeSyncOverruns=\(s.beforeSyncOverruns - p.beforeSyncOverruns)")
            }
            sampledAt = now; previous = s
        }
        if now - lastState > 6_000_000 { finish(.disconnected); return }
        guard registration != nil else {
            if let requested, now - requested > 5_000_000 { finish(.unsupported) }
            return
        }
        if clock.expire(now) { silence(); if permitted { show(.syncing) } }
        if lastPCM != 0, now - lastPCM > 500_000, audio.queued == 0 {
            silence(); show(.ready)
        } else if speaker != nil, permitted, audio.stalled(at: now), canPlay() {
            recoverOutput(.stall)
            return
        }
        if now - lastProbe >= (clock.probes < 4 || clock.offset == nil ? ReceiverClock.probeTimeout : 500_000) {
            pending.removeAll(keepingCapacity: true)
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
            // An older reply can arrive between the new probe's PCM and
            // its reply. It cannot validate or invalidate that pending audio.
            guard clock.expectsReply(to: a) else { staleClockReplies += 1; return }
            clock.reply(a, b, c, now)
            guard let offset = clock.offset else { silence(); if permitted { show(.syncing) }; return }
            audio.sync(offset)
            if !pending.isEmpty {
                // Recheck every original deadline against the time of sync.
                // Validate the entire timeline before starting the device.
                if permitted {
                    for packet in pending { enqueue(packet, now: now) }
                    if audio.queued > 0 { startOutput() }
                }
                pending.removeAll(keepingCapacity: true)
            }
            return
        }
        if j["stream"] != nil || j["pcm"] != nil || j["frame"] != nil || j["at"] != nil {
            receive(j, now: now); return
        }
        guard let phase = j["phase"] as? String else { return }
        lastState = now
        if phase == "waiting" {
            if registration != nil { finish(.refused); return }
            show(.waiting(j["code"] as? String)); return
        }
        let reported = (j["host"] as? [String: Any])?["id"] as? String
        guard peer.accepts(reported) else { finish(.wrongHost); return }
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
        let row = list.first { $0["id"] as? String == id }
        let selected = row?["on"] as? Bool == true
        if lastSelected != selected { lastSelected = selected; selection(id, selected) }
        permitted = selected && phase == "on" && j["mute"] as? Bool != true && j["calibration"] as? String != "running"
        if !permitted {
            silence(); show(selected && phase == "on" ? .suspended : .ready)
        } else {
            let level = Self.integer(row?["volume"]).flatMap { $0 <= 100 ? Int($0) : nil }
            incoming.withLock { $0.volume = level }
            if speaker == nil { show(clock.offset == nil ? .syncing : .ready) }
        }
    }

    private func receive(_ j: [String: Any], now: Int64) {
        guard permitted else { return }
        guard let stream = Self.integer(j["stream"]), let frame = Self.integer(j["frame"]), let at = Self.integer(j["at"]),
              let text = j["pcm"] as? String, text.utf8.count == (ReceiverAudio.bytes + 2) / 3 * 4,
              let data = Data(base64Encoded: text), data.count == ReceiverAudio.bytes else {
            silence(); show(.ready); return
        }
        let packet = Packet(stream: stream, frame: frame, at: at, data: data)
        if clock.offset == nil {
            guard clock.awaitingInitialReply(at: now) else { return }
            if pending.last?.stream != stream { pending.removeAll(keepingCapacity: true) }
            beforeSync += 1
            if pending.count == Self.pendingLimit {
                pending.removeFirst()
                beforeSyncOverruns += 1
            }
            pending.append(packet)
            return
        }
        if enqueue(packet, now: now) { startOutput() }
    }

    @discardableResult private func enqueue(_ packet: Packet, now: Int64) -> Bool {
        guard audio.put(stream: packet.stream, frame: packet.frame, at: packet.at, pcm: packet.data, now: now) else {
            meter = Meter()
            incoming.withLock { $0.signal = nil }
            return false
        }
        let signal = meter.observe(packet.data, stream: packet.stream, frame: packet.frame)
        incoming.withLock { $0.signal = signal }
        lastPCM = now
        return true
    }

    private func startOutput() {
        if speaker == nil {
            do {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                 reason: "接收同步音频")
                let output = try makeSpeaker(), rate = output.rate
                speaker = output
                guard rate.isFinite, rate > 0 else { finish(.noOutput); return }
                output.changed = { [weak self, weak output] in
                    self?.q.async { [weak self, weak output] in
                        guard let self, let output, self.speaker === output else { return }
                        self.recoverOutput(.change)
                    }
                }
                try output.start { [audio, canPlay] heard, n, out in
                    // 抽头重开或探测录音许可时，界面收到状态前就要挡住回授。
                    guard canPlay() else { out.update(repeating: 0, count: n * 2); return }
                    audio.render(heard: heard, frames: n, out: out, rate: rate)
                }
                device.withLockUnchecked { $0 = output as? ReceiverVolume }
            } catch { finish(.noOutput); return }
        }
        show(.receiving)
    }
}
