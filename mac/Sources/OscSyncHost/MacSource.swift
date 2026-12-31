// Mac 当声源：抓系统声音，传给局域网里的主机。连上、断开、换网归 HostKeeper，抓声音归 MacEar；这里管什么时候抓、什么时候放手。
import AppKit
import CoreAudio
import CoreFoundation
import Foundation
import os
import OscSyncShared

/// Mac 上会打断放声音的几件事：睡、醒、换输出设备。测试时自己喊
public final class MacEvents {
    public var sleep: () -> Void = {}, wake: () -> Void = {}, output: () -> Void = {}
    private var tokens: [NSObjectProtocol] = [], center: NotificationCenter?, listener: AudioObjectPropertyListenerBlock?
    private static let watched = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyServiceRestarted]
    private let watchAudioDevices: Bool
    public init(watchAudioDevices: Bool = true) { self.watchAudioDevices = watchAudioDevices }
    /// 接到系统上
    public func listen(_ c: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        unlisten(); center = c
        tokens = [c.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in self?.sleep() }, c.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in self?.wake() }]
        guard watchAudioDevices else { return }
        let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.output() }; listener = b; for s in Self.watched { var a = Device.address(s); AudioObjectAddPropertyListenerBlock(Device.system, &a, .main, b) }
    }
    public func unlisten() { tokens.forEach { center?.removeObserver($0) }; tokens = []; if let b = listener { for s in Self.watched { var a = Device.address(s); AudioObjectRemovePropertyListenerBlock(Device.system, &a, .main, b) }; listener = nil } }
    deinit { unlisten() }
}

/// A service address or a name can be reused. Legacy peers may have no ID
/// on either side, but once an ID is known it must be present on each state.
public struct HostIdentity {
    public private(set) var id: String?
    public init(_ id: String? = nil) { self.id = id }

    public mutating func accepts(_ reported: String?) -> Bool {
        if let reported, reported.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if let id { return reported == id }
        id = reported
        return true
    }
}

/// 记住用户排除的输出。每条声源连接都要自己证明选项正确，遥控连接和重连探路的状态不能代替。
private final class SourceOutputs {
    private var peer: HostIdentity

    func checkHost(_ advertised: String?, _ reported: String?) -> String? {
        guard advertised == nil || advertised == reported, peer.accepts(reported) else {
            return W("Computer ID changed. Search again in Devices.")
        }
        return nil
    }
    private let choice: OSAllocatedUnfairLock<OutputTargets?>
    private var requestedAt: Int64? // 只在 keeper 队列读写
    init(_ pair: OutputTargets?, hostID: String? = nil) {
        choice = OSAllocatedUnfairLock(initialState: pair)
        peer = HostIdentity(hostID)
    }
    var wanted: OutputTargets? {
        get { choice.withLock { $0 } }
        set { choice.withLock { $0 = newValue } }
    }

    func check(_ fields: [String: Any], online: Bool, sent: Int) -> HostKeeper.SourceDecision {
        let actual = OutputTargets(fields["targets"])
        if online {
            // A second controller may have explicitly restored both outputs.
            // Only an admitted source report can update the reconnect choice.
            if let actual { wanted = actual }
            return .allow
        }
        let blocked = HostKeeper.SourceDecision.reject(W("Check the selected speakers before sending sound"))
        guard let desired = wanted, !desired.both else {
            // 没排除过输出，旧主机继续按原协议工作。
            if let actual { wanted = actual }
            return .allow
        }
        guard let actual else { return blocked }
        if sent == 0, actual == desired { return .allow }
        // JSON 的 true 也能桥接成 1，不能把它当作命令回执。
        guard let number = fields["acks"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let ack = number as? Int, ack >= 0 else { return blocked }
        if sent == 0 {
            guard ack == 0, fields["calibration"] as? String != "running" else { return blocked }
            requestedAt = Clock.nanos()
            return .send(desired.command)
        }
        guard let requestedAt, Clock.nanos() - requestedAt < 4_000_000_000,
              fields["errorCode"] as? String == nil, fields["error"] as? String == nil else { return blocked }
        if ack < sent { return .wait }
        return ack == sent && actual == desired ? .allow : blocked
    }
}

public final class MacSource {
    public struct Status: Equatable {
        public var on = false, link = HostKeeper.Snapshot(), sound = MacEar.State.off
        /// 开了一秒多还没开起来：多半是系统在问能不能录声音，等着人点
        public var asking = false
        /// 自己停下来的原因：主机不要了、找不到，或者很久没声音
        public var ended: Trouble?, note = ""
        public init() {}
    }

    public let keeper: HostKeeper
    private let tap: SoundTap
    private static let health = Logger(subsystem: "com.zosc.oscsync", category: "audio-flow")
    private var sampledAt = 0.0, previousDrops = 0
    public var allowsLocalPlayback: Bool { tap.allowsLocalPlayback }
    private var outputs = SourceOutputs(nil)
    public var selectedOutputs: OutputTargets? {
        get { outputs.wanted }
        set { outputs.wanted = newValue }
    }
    /// 变了就来一次，在 q 上
    public var onChange: (Status) -> Void = { _ in }
    /// 断线多久之内还接着抓（Mac 不出声），免得闪断一下 Mac 喇叭突然响
    public var hold = 5.0
    /// 多久没声音就自己停
    public var giveUp = 600.0
    /// 找不到、连不上，多久就不试了：过了几个小时电脑一开，Mac 的声音突然跑过去会吓人一跳
    public var giveUpLooking = 60.0, giveUpLink = 600.0

    private let ear: MacEar, rateNow: () -> Int, q: DispatchQueue, earQ = DispatchQueue(label: "oscsync.ear", qos: .userInitiated)
    private var status = Status(), session = 0, lostAt: Double?, offAt: Double?, openAt: Double?, timer: DispatchSourceTimer?, asleep = false, hearing = false
    private static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    /// playing：别的程序在不在放声音。rateNow：系统现在的采样率，先按它打招呼，抓起来不对再改。q 要跟 keeper 的回调是同一条
    public init(keeper: HostKeeper, tap: SoundTap = SystemTap(skipSelf: .may), playing: @escaping () -> Bool = SystemTap.othersPlaying, rateNow: @escaping () -> Int = { Int(Device.speaker()?.rate ?? 48000) }, events: MacEvents? = nil, queue: DispatchQueue = .main, suspect: Double = 3) {
        self.tap = tap; self.keeper = keeper; self.rateNow = rateNow; q = queue; ear = MacEar(tap: tap, playing: playing, queue: earQ); ear.suspect = suspect
        keeper.onChange = { [weak self] s in self?.linked(s) }
        let halve = OSAllocatedUnfairLock(initialState: false)
        ear.onSound = { [weak keeper] s in keeper?.pcm(s.pcm16(halved: halve.withLock { $0 }).data) }
        ear.onRate = { [weak self] r in halve.withLock { $0 = r > 192_000 }; let k = Self.told(r); self?.q.async { if let self, k != self.keeper.rate { self.keeper.retune(k) } } }
        ear.onState = { [weak self] s in self?.q.async { guard let self, self.hearing || s == .off else { return }; self.openAt = s == .opening ? Self.now() : nil; self.status.sound = s; self.status.asking = false; self.tell() } }
        events?.sleep = { [weak self] in self?.q.async { self?.slept() } }; events?.wake = { [weak self] in self?.q.async { self?.woke() } }; events?.output = { [weak self] in guard let self else { return }; self.earQ.async { self.ear.again() } }
    }
    /// 协议最多 192k；有的解码器是 352.8k、384k，那就两个并成一个
    private static func told(_ r: Int) -> Int { r > 192_000 ? r / 2 : max(8000, r) }

    /// 抓到的声音眼下多响，随便哪条线程
    public var level: Float { ear.level }

    // 下面都在 q 上调

    public func start(targets: OutputTargets? = nil, hostID: String? = nil, preview: HostFinder.Host? = nil) {
        guard !status.on else { return }
        earQ.async { [ear] in ear.keepSilent = false }
        outputs = SourceOutputs(targets, hostID: hostID)
        status = Status(); status.on = true; lostAt = nil; offAt = Self.now(); asleep = false; keeper.rate = Self.told(rateNow() > 0 ? rateNow() : 48000)
        session = keeper.start(checkSource: outputs.check, checkHost: outputs.checkHost, preview: preview)
        sampledAt = Self.now(); previousDrops = keeper.dropped
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100)); t.setEventHandler { [weak self] in self?.tick() }; t.resume(); timer = t; tell()
    }
    public func stop(_ note: String = "", _ why: Trouble? = nil) { guard status.on else { return }; status.on = false; status.link.online = false; status.note = note; status.ended = why; timer?.cancel(); timer = nil; hush(); keeper.stop(); tell() }
    /// 抓声音那一头马上重开，连接不动
    public func hearAgain() { if hearing { earQ.async { self.ear.retry() } } }
    /// 看过了：上次为什么停的，不用再提
    public func forget() { if !status.on, status.ended != nil || !status.note.isEmpty { status.ended = nil; status.note = ""; tell() } }
    /// stop 先更新界面，实际归还抽头在 earQ 上。做音箱要等最后一次 stop 真正完成。
    public func afterCaptureStops(_ done: @escaping () -> Void) {
        earQ.async { [ear, q] in ear.afterRelease { q.async { done() } } }
    }

    private func tell() { onChange(status) }
    private func hush() { lostAt = nil; if hearing { hearing = false; openAt = nil; status.sound = .off; status.asking = false; earQ.async { self.ear.stop() } } }
    private func listen() { if !hearing { hearing = true; earQ.async { self.ear.start() } } }

    private func linked(_ s: HostKeeper.Snapshot) {
        guard s.session == session, status.on else { return } // 停止后的回调不能清掉最后那台电脑的名字和原因
        // Once the host admits this source to the mixer, even this Mac is
        // an optional, synchronized receiver. Switching to a pass-through
        // probe would bypass that choice and discard the start of the song.
        // Keep the original tap through reconnects until this session ends.
        if s.online, s.receiverRoute != nil, status.link.receiverRoute == nil {
            earQ.async { [ear] in ear.keepSilent = true }
        }
        status.link = s
        if let t = s.trouble, t.final { stop("", t); return }
        if s.online { lostAt = nil; offAt = nil; if !asleep { listen() } } else {
            if offAt == nil { offAt = Self.now() }
            if hearing { if s.trouble?.passing ?? true { if lostAt == nil { lostAt = Self.now() } } else { hush() } } // 正在重连就先攥着；主机不要了、没放行、没在跑：马上把声音还给 Mac
        }
        tell()
    }

    private func tick() {
        let now = Self.now(); if let l = lostAt, now - l > hold { hush(); tell() }
        // Keep all logging off Core Audio. Only local interval counters,
        // no device identities, media metadata or sample values.
        if now - sampledAt >= 10 {
            let c = ear.takeCounts(), dropped = keeper.dropped
            let skipped = max(0, dropped - previousDrops)
            let elapsed = Int((now - sampledAt) * 1000)
            sampledAt = now; previousDrops = dropped
            if hearing && status.link.online {
                Self.health.notice("source ms=\(elapsed) frames=\(c.frames) zeroFrames=\(c.zeroFrames) longestZero=\(c.longestZero) gapUs=\(c.maxWaitNS / 1000) droppedBytes=\(skipped)")
            }
        }
        if let t = openAt, now - t > 1.2, !status.asking { status.asking = true; tell() }
        if !asleep, let o = offAt, let t = status.link.trouble {
            if case .notFound = t { if now - o > giveUpLooking { stop("", t); return } } else if case .waiting = t { offAt = now } else if now - o > giveUpLink { stop("", t); return }
        }
        if status.link.online, hearing, ear.quiet > giveUp { stop(W("Nothing played for ten minutes, so it stopped")) }
    }

    /// 合盖：别占着喇叭，也别再连，睡着时醒一下就连上去会占着主机放静音。醒来再说
    private func slept() { guard !asleep else { return }; asleep = true; if status.on { hush(); keeper.pause(); tell() } }
    private func woke() { guard asleep else { return }; asleep = false; if status.on { offAt = Self.now(); keeper.resume(); tell() } }
}
