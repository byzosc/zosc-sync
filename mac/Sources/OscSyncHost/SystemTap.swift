// 抓 Mac 自己的声音：macOS 14.4 起的 Core Audio 进程抽头，只要声音权限，不录屏
import AudioToolbox
import CoreAudio
import Foundation
import os
import OscSyncShared

/// 抓声音的零件，测试时换成假的
public protocol SoundTap: AnyObject {
    /// 当前抽头静音并排除了同响进程，才能把主机的混音放回这台 Mac。
    var allowsLocalPlayback: Bool { get }
    /// 数出来的采样率跟开始时说的不一样（中途变了也算），在抓声音的线程上来
    var onRate: (Int) -> Void { get set }
    /// 上一次给声音是什么时候（纳秒，Clock.nanos）
    var beat: Int64 { get }
    /// 开始抓，返回采样率。mute：别的程序在 Mac 喇叭上的声音同时静音。第一次会弹授权，没人点之前不返回
    func begin(mute: Bool, _ got: @escaping (Stereo) -> Void) throws -> Int
    func stop()
}

public extension SoundTap {
    var allowsLocalPlayback: Bool { false }
}

/// 自己数采样率：系统报的不一定对，中途也会变（蓝牙耳机开麦会从 48k 掉到 24k）。只在一条线程上用
struct RateMeter {
    static let known = [8000, 11025, 16000, 22050, 24000, 32000, 44100, 48000, 88200, 96000, 176_400, 192_000, 352_800, 384_000]
    private(set) var rate: Int; private var from: Int64 = 0, frames = 0, doubt = 0
    init(_ r: Int) { rate = r }
    /// 每来一段数一次；连着两秒都对不上，返回真正的
    mutating func count(_ n: Int, at t: Int64) -> Int? {
        if from == 0 || t < from { from = t; frames = n; return nil }
        let d = Double(t - from) / 1e9; if d < 1 { frames += n; return nil }
        let r = Double(frames) / d, near = Self.known.min { abs(Double($0) - r) < abs(Double($1) - r) }!; from = t; frames = n
        if d > 1.5 || near == rate || abs(r / Double(near) - 1) > 0.02 { doubt = 0; return nil }
        doubt += 1; if doubt < 2 { return nil }; doubt = 0; rate = near; return near
    }
}

public final class SystemTap: SoundTap {
    private let isolated = OSAllocatedUnfairLock(initialState: false)
    public var allowsLocalPlayback: Bool { isolated.withLock { $0 } }
    private var tap = AudioObjectID(kAudioObjectUnknown), agg = AudioObjectID(kAudioObjectUnknown), proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "oscsync.tap", qos: .userInteractive), last = OSAllocatedUnfairLock(initialState: Int64(0)), skipSelf: Skip
    /// 我们自己也可能在放（当主机时），别把它也抓进去。may：排除得了就排除；must：排除不了就不开，不然自己抓自己，越放越响
    public enum Skip { case no, may, must }
    public var onRate: (Int) -> Void = { _ in }
    public var beat: Int64 { last.withLock { $0 } }

    public init(skipSelf: Skip = .no) { self.skipSelf = skipSelf }

    static func me() -> AudioObjectID? {
        var a = Device.address(kAudioHardwarePropertyTranslatePIDToProcessObject), pid = getpid(), id = AudioObjectID(kAudioObjectUnknown), n = UInt32(4)
        return AudioObjectGetPropertyData(Device.system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &n, &id) == noErr && id != kAudioObjectUnknown ? id : nil
    }

    /// 除了我们自己，还有没有程序正开着声音输出。开着不等于真有声音
    public static func othersPlaying() -> Bool {
        let mine = me(); return Device.ids(Device.system, kAudioHardwarePropertyProcessObjectList).contains { $0 != mine && Device.get($0, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, UInt32(0)) == 1 }
    }

    public func begin(mute: Bool, _ got: @escaping (Stereo) -> Void) throws -> Int {
        stop(); var skip: [AudioObjectID] = []
        func no() -> HostError { HostError(W("macOS didn’t let ZoscSync record this Mac’s sound"), .capture) }
        if skipSelf != .no { if let m = Self.me() { skip = [m] } else if skipSelf == .must { throw no() } }
        let d = CATapDescription(stereoGlobalTapButExcludeProcesses: skip); d.name = "ZoscSync"; d.isPrivate = true; d.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        do {
            try ok(AudioHardwareCreateProcessTap(d, &tap), "抽头", else: no())
            guard let f = Device.get(tap, kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, AudioStreamBasicDescription()), f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32 else { throw HostError(W("This Mac’s sound comes in a format ZoscSync doesn’t know"), .capture) }
            // 跟着真的音箱走；系统输出就是隔空播放时，别去占着那只 HomePod
            guard let out = Device.speaker(), let uid = out.uid else { throw HostError(W("This Mac has no speaker"), .noSpeaker) }
            let desc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "ZoscSync", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]],
            ]
            try ok(AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg), "聚合设备", else: no())
            // 声音是按聚合设备的速率来的。抽头自己报的格式总说 48000，不能信
            let rate = Int(Device(id: agg).rate > 0 ? Device(id: agg).rate : out.rate > 0 ? out.rate : f.mSampleRate)
            let split = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0; var meter = RateMeter(rate); last.withLock { $0 = Clock.nanos() }
            try ok(AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] now, input, when, _, _ in
                let at = Clock.nanos(host: (when.pointee.mFlags.contains(.hostTimeValid) ? when : now).pointee.mHostTime); self?.last.withLock { $0 = Clock.nanos() }
                // 输出设备自己带麦克风时，它的声音排在前面，抽头的在最后
                guard let s = Stereo(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), split: split, tail: true) else { return }
                if let r = meter.count(s.count, at: at) { self?.onRate(r) }; got(s)
            }, "聚合设备的回调", else: no())
            try ok(AudioDeviceStart(agg, proc), "开始抓", else: no())
            let safeToReturn = mute && !skip.isEmpty
            isolated.withLock { $0 = safeToReturn }
            return rate
        } catch { stop(); throw error }
    }

    public func stop() {
        isolated.withLock { $0 = false }
        if agg != kAudioObjectUnknown { if let proc { AudioDeviceStop(agg, proc); AudioDeviceDestroyIOProcID(agg, proc) }; AudioHardwareDestroyAggregateDevice(agg) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil; agg = AudioObjectID(kAudioObjectUnknown); tap = AudioObjectID(kAudioObjectUnknown)
    }
    deinit { stop() }
}

/// 看着抽头：没给权限就换成不静音地探着（不然 Mac 也没声、那头也没声）；卡住了、换了输出就重开；老开不起来就越等越久。
/// 传给别的电脑、自己当主机，都用它
public final class MacEar {
    public enum State: Equatable {
        case off, opening
        case flowing
        /// 抓着，但眼下没有程序在放声音
        case nothing
        /// 别的程序占着输出，采集却一直是静音。授权和暂停都可能如此。
        case denied
        case failed(String)
    }
    /// 真的在抓时的声音，在抓声音的线程上来
    public var onSound: (Stereo) -> Void = { _ in }
    /// 采样率（开起来时报一次，变了再报）、状态，都在自己的队上来
    public var onRate: (Int) -> Void = { _ in }, onState: (State) -> Void = { _ in }
    /// 抓到的一直是静音，多久之后去想是不是没给权限；多久没给声音算卡住（秒）
    public var suspect = 3.0, stuck = 2.0
    /// 本机未选中或通过主机同步返听时，等待声音也不能让原声绕过混音。
    var keepSilent = false {
        didSet {
            if keepSilent, on, ear.withLock({ $0.probing }) { letGo(); reach(probing: false) }
        }
    }
    func afterRelease(_ done: @escaping () -> Void) { hands.async { done() } }
    public private(set) var state = State.off { didSet { if state != oldValue { onState(state) } } }
    /// 多少秒没听到声音了
    public var quiet: Double { Double(Clock.nanos() - ear.withLock { $0.heard }) / 1e9 }
    /// 最近有多响
    public var level: Float { ear.withLock { $0.level } }

    private let tap: SoundTap, playing: () -> Bool, q: DispatchQueue, hands = DispatchQueue(label: "oscsync.tap.hands", qos: .userInitiated)
    struct CaptureCounts {
        var frames = 0, zeroFrames = 0, longestZero = 0
        var maxWaitNS: Int64 = 0
        private var last: Int64?, zeroRun = 0
        mutating func observe(_ n: Int, silent: Bool, at now: Int64) {
            if let last { maxWaitNS = max(maxWaitNS, now - last) }
            last = now
            frames += n
            if silent {
                zeroFrames += n
                zeroRun += n
                longestZero = max(longestZero, zeroRun)
            } else { zeroRun = 0 }
        }
        mutating func take() -> Self {
            let result = self
            self = Self()
            last = result.last
            return result
        }
    }
    private struct Ear {
        var level: Float = 0, heard: Int64 = 0, probing = false
        var lastSignal: Int64?
        var ever: Bool { lastSignal != nil }
        var counts = CaptureCounts()
    }
    // Match Stereo.pcm16's truncation. A quiet, nonzero sample proves that
    // capture works even below the inactivity threshold used for auto-stop.
    public static func hasPCM16Signal(_ peak: Float) -> Bool {
        peak * Float(Int16.max) >= 1
    }
    func takeCounts() -> CaptureCounts { ear.withLock { $0.counts.take() } }
    private let ear = OSAllocatedUnfairLock(initialState: Ear())
    private var on = false, turn = 0, busy = false, open = false, fails = 0, next: Int64 = 0, timer: DispatchSourceTimer?, opened: Int64 = 0
    /// 系统报的速率 → 数出来的真速率。同一个设备重开时别又信了它；换了设备从头来
    private var said = 0, truth: [Int: Int] = [:], playingSince: Int64 = 0

    public init(tap: SoundTap, playing: @escaping () -> Bool = SystemTap.othersPlaying, queue: DispatchQueue) {
        self.tap = tap; self.playing = playing; q = queue; tap.onRate = { [weak self] r in self?.q.async { guard let self, self.open else { return }; self.truth[self.said] = r; self.onRate(r) } }
    }
    deinit { timer?.cancel(); let t = tap; hands.async { t.stop() } }

    // 都在 q 上调
    public func start() {
        if on { return }; on = true; fails = 0; next = 0; playingSince = 0; ear.withLock { $0 = Ear(heard: Clock.nanos()) }; state = .opening
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50)); t.setEventHandler { [weak self] in self?.tick() }; t.resume(); timer = t; reach(probing: false)
    }
    public func stop() { if !on { return }; on = false; timer?.cancel(); timer = nil; letGo(); state = .off }
    /// 换了输出：抽头跟的设备变了，重接一次。听到过声音这件事记着
    public func again() { truth = [:]; if on, open { letGo(); reach(probing: false) } }
    /// 人按了再试：不等那几秒，马上重开。正等着人点系统的框，就接着等
    public func retry() { if on, !busy { truth = [:]; fails = 0; if open { letGo() }; reach(probing: false) } }

    /// 开和关都在 hands 上排队：第一次开会等人点授权，不能卡住界面
    private func reach(probing: Bool) {
        turn += 1; let t = turn; busy = true; open = false; ear.withLock { $0.probing = probing }
        hands.async { [weak self, tap, ear] in
            let r = Result { try tap.begin(mute: !probing) { s in
                var peak: Float = 0; for i in 0..<s.count { let (a, b) = s[i]; peak = max(peak, abs(a), abs(b)) }; let top = peak
                let now = Clock.nanos()
                ear.withLock {
                    $0.level = max(top, $0.level * 0.8)
                    if top > 0.0005 { $0.heard = now }
                    if Self.hasPCM16Signal(top) { $0.lastSignal = now }
                    if !probing { $0.counts.observe(s.count, silent: top == 0, at: now) }
                }
                if !probing { self?.onSound(s) }
            } }
            self?.q.async { self?.reached(t, probing, r) }
        }
    }
    private func letGo() { turn += 1; busy = false; open = false; ear.withLock { $0.level = 0 }; hands.async { [tap] in tap.stop() } }
    private func reached(_ t: Int, _ probing: Bool, _ r: Result<Int, Error>) {
        guard t == turn, on else { return }; busy = false
        switch r {
        case .success(let rate): open = true; fails = 0; opened = Clock.nanos(); ear.withLock { $0.heard = opened }; said = rate; if !probing { onRate(truth[rate] ?? rate); state = .flowing }
        case .failure(let e): fails += 1; next = Clock.nanos() + Int64(min(10, 0.5 * pow(2, Double(fails - 1))) * 1e9); state = .failed(e.localizedDescription)
        }
    }

    private func tick() {
        guard on, !busy else { return }; let now = Clock.nanos(); guard open else { if now >= next { reach(probing: false) }; return }
        if Double(now - max(tap.beat, opened)) / 1e9 > stuck { letGo(); reach(probing: false); return }
        let e = ear.withLock { $0 }, still = Double(now - max(opened, e.lastSignal ?? opened)) / 1e9
        // 别的程序开着声音、我们却一直听不见，连着几秒才起疑：歌开头那点静音不算
        if e.ever || !playing() { playingSince = 0 } else if playingSince == 0 { playingSince = now }; let odd = playingSince > 0 && Double(now - playingSince) / 1e9 >= suspect
        if e.probing { if e.ever { letGo(); reach(probing: false) } else { state = playingSince > 0 ? .denied : .nothing; if Double(now - opened) / 1e9 > 5 { letGo(); reach(probing: true) } }; return } // 授权是后来才给的话，旧抽头不一定会醒，隔几秒重开一次
        if still < suspect { state = .flowing }
        else if odd {
            if !keepSilent { letGo(); reach(probing: true) }
            state = .denied
        } else { state = .nothing }
    }
}

/// Mac 自己的声音当来源（这台 Mac 当主机时）
public final class OwnSound: SoundSource {
    public let ring = Ring(), bursty = false
    private let ear: MacEar, q = DispatchQueue(label: "oscsync.own", qos: .userInitiated), now = OSAllocatedUnfairLock(initialState: (rate: 48000, state: MacEar.State.off, failing: Int64(0), opening: Int64(0)))
    /// 空音频流和暂停的播放器也会占着输出。只有抽头实际打开失败才向其他设备报告采集错误。
    public var deaf: Bool { let (_, s, t, _) = now.withLock { $0 }; if case .failed = s { return Clock.nanos() - t > 3_000_000_000 }; return false }
    /// 开了一秒多还没开起来：多半是系统在问能不能录声音，等着人点
    public var asking: Bool { let (_, s, _, t) = now.withLock { $0 }; return s == .opening && Clock.nanos() - t > 1_200_000_000 }
    public var rate: Int { now.withLock { $0.rate } }
    public var level: Float { ear.level }
    public var quiet: Double { ear.quiet }
    public var state: MacEar.State { now.withLock { $0.state } }
    func keepSilent(_ value: Bool) { q.sync { ear.keepSilent = value } }

    public init(tap: SoundTap = SystemTap(skipSelf: .must), playing: @escaping () -> Bool = SystemTap.othersPlaying) {
        ear = MacEar(tap: tap, playing: playing, queue: q)
        ear.onSound = { [ring] s in for i in 0..<s.count { let (a, b) = s[i]; ring.add(a, b) }; ring.commit() }
        ear.onRate = { [now] r in now.withLock { $0.rate = r } }; ear.onState = { [now] s in now.withLock { n in n.state = s; if s == .opening { n.opening = Clock.nanos() }; if case .failed = s { if n.failing == 0 { n.failing = Clock.nanos() } } else if s != .opening { n.failing = 0 } } }
    }
    /// 等它开起来，或者开不起来。第一次要等人点授权，最多等一分钟
    public func open() throws {
        q.sync { ear.start() }; let end = Clock.nanos() + 60_000_000_000
        while true { switch state { case .failed(let e): close(); throw HostError(e, .capture); case .off: throw HostError(""); case .opening: if Clock.nanos() > end { close(); throw HostError(W("Nobody answered when macOS asked to let ZoscSync record system audio"), .capture) }; Thread.sleep(forTimeInterval: 0.05); default: return } }
    }
    public func close() { q.sync { ear.stop() } }
    /// 换了输出
    public func moved() { q.async { [ear] in ear.again() } }
}
