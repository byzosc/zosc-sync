// 同步引擎：声音来源（别的设备传来的，或 Mac 自己的）→ 一路发给 HomePod，一路晚同样的时间从音箱放出来。照 windows/sync/Engine.cs
import Foundation
import os

/// 声音从哪来
public protocol SoundSource: AnyObject {
    var ring: Ring { get }
    /// 中途会变（换了输出设备）
    var rate: Int { get }
    var level: Float { get }
    /// 网上来的一阵一阵的，要多攒一点
    var bursty: Bool { get }
    /// HomePod 接好之后才开，免得白白静音好几秒；开了才知道采样率
    func open() throws
    func close()
    /// 音箱换了
    func moved()
}
public extension SoundSource { func open() throws {}; func close() {}; func moved() {} }

/// 声音往哪放
public protocol SpeakerOut: AnyObject {
    var name: String { get }
    var rate: Double { get }
    /// 每次要一段：heard = 这一段第一个采样真正响的时刻（纳秒），frames 个，填进左右交错的浮点
    func start(_ render: @escaping (_ heard: Int64, _ frames: Int, _ out: UnsafeMutablePointer<Float>) -> Void) throws
    func stop()
    /// 输出换了、采样率变了、拔掉了：要换一个
    var changed: () -> Void { get set }
}

public final class Engine {
    static let R = Double(AirPlaySender.rate), F = AirPlaySender.frames

    public struct Settings { var extraAir = false, listeners = false; public var rear = false, offset = 250.0, mute = false, gain: Float = 1; public init() {} }
    /// error：音箱比 HomePod 晚多少毫秒；刚开始、刚跳过的那一秒还没量准，是 nil
    public struct Stats { public var error: Double?, lag = 0.0, jumps = 0, level: Float = 0 }
    private struct Life { var alive = false, filled: Int64 = 0, torn = false }
    private let settings = OSAllocatedUnfairLock(initialState: Settings()), stat = OSAllocatedUnfairLock(initialState: Stats()), life = OSAllocatedUnfairLock(initialState: Life()), loudness = OSAllocatedUnfairLock(initialState: 0.0)
    weak var group: SpeakerGroup?
    var extraAir: Bool {
        get { settings.withLock { $0.extraAir } }
        set { settings.withLock { $0.extraAir = newValue } }
    }
    var hasListeners: Bool {
        get { settings.withLock { $0.listeners } }
        set { settings.withLock { $0.listeners = newValue } }
    }
    public var rear: Bool { get { settings.withLock { $0.rear } } set { settings.withLock { $0.rear = newValue } } }
    public var offset: Double { get { settings.withLock { $0.offset } } set { settings.withLock { $0.offset = newValue } } }
    /// 音箱那一路不出声；HomePod 那边由音量管
    public var mute: Bool { get { settings.withLock { $0.mute } } set { settings.withLock { $0.mute = newValue } } }
    /// 音箱那一路再乘多少：设备自己调得了音量的一直是 1
    public var gain: Float { get { settings.withLock { $0.gain } } set { settings.withLock { $0.gain = newValue } } }
    public var stats: Stats {
        var value = stat.withLock { $0 }
        if !hasSpeaker, air == nil { value.level = source.level }
        return value
    }
    public var lostAsked: Int { air?.lostAsked ?? 0 }
    public var speakerName: String { hands.sync { speaker?.name ?? "" } }

    public let latency: Int
    public var log: (String) -> Void = { _ in }
    /// 自己停的不报，出错停的报一次
    public var stopped: (HostError) -> Void = { _ in }
    /// 就要收摊了，声音来源还没关：抓 Mac 自己声音的，一关系统就把别的程序的声音还给喇叭
    public var parting: () -> Void = {}
    /// 音箱换了，要一个新的。HomePod 那边不用断
    public var another: () throws -> SpeakerOut = { throw HostError("") }

    // 自动对齐时：两边各在什么时候响那一声（采样号）；nil 是没在对齐
    private struct Probe { var on = false, speaker = Int64.max, pod = Int64.max }
    private let probing = OSAllocatedUnfairLock(initialState: Probe())
    func probe(speaker: Int64?, pod: Int64?) { probing.withLock { $0 = Probe(on: speaker != nil, speaker: speaker ?? .max, pod: pod ?? .max) } }
    var written: Int64 { mix.written }
    /// 第 0 个采样的时刻
    var began: Int64 { hands.sync { t0 } }
    /// 还在放
    var going: Bool { life.withLock { $0.alive } }
    /// 测试用：发给 HomePod 的每一段，和它该响的时刻（不算 HomePod 自己晚的）
    public var overhear: ((Int64, [Int16]) -> Void)?

    private let source: SoundSource, air: AirPlaySender?, hasSpeaker: Bool, mix = Ring(), volume = DispatchQueue(label: "oscsync.volume", qos: .userInitiated)
    /// 开、停、换音箱都在这条队上，不会撞在一起
    private let hands = DispatchQueue(label: "oscsync.engine", qos: .userInitiated)
    private var speaker: SpeakerOut?, t0: Int64 = 0
    private let pacerDone = DispatchSemaphore(value: 0); private var pacing = false

    public init(source: SoundSource, speaker: SpeakerOut?, host: String?, port: Int, latency: Int) {
        self.source = source; self.speaker = speaker; hasSpeaker = speaker != nil
        self.latency = latency
        air = host.map { AirPlaySender(host: $0, port: port, latency: latency) }
    }

    var paired: Bool { hasSpeaker && air != nil }

    public func start(volume v: Double) throws {
        guard !life.withLock({ $0.torn }) else { throw HostError("") }
        Ring.warm(); air?.log = log; air?.dead = { [weak self] w in self?.fail(HostError(w, .podLost)) }; loudness.withLock { $0 = v }
        do {
            try air?.connect()
            guard !life.withLock({ $0.torn }) else { throw HostError("") }
            try source.open()
        } catch { air?.close(); source.close(); throw error }
        try hands.sync {
            life.withLock { $0.alive = !$0.torn; $0.filled = Clock.nanos() }
            // 接好到现在这一会儿，HomePod 可能已经断了：那时还没人听着，这里补查一次
            guard air?.alive != false, life.withLock({ $0.alive }) else { tear(); throw HostError(W("HomePod dropped out"), .podLost) }
            // 两路全关时保留输入即可。重新选择时从最新样本起步。
            guard hasSpeaker || air != nil || group != nil else { return }
            // A network source may send immediately after the host announces
            // playback. Snapshot the boundary before the pacer waits for t0.
            let firstFrame = source.bursty ? source.ring.written : nil
            t0 = Clock.nanos() + 60_000_000
            air?.begin(at: t0, volume: loudness.withLock { $0 })
            pacing = true
            spawn("pacer") { [self] in pace(firstFrame: firstFrame); pacerDone.signal() }
            do { try play() } catch { tear(); throw error }
        }
    }

    /// 在 hands 上
    private func play() throws {
        guard let s = speaker else { return }
        // 只有本机音箱时保留短缓冲，不套用 HomePod 的延迟和对齐量。
        let pair = paired, chase = Chase(mix: mix, t0: t0, latency: pair ? latency : 4410); life.withLock { $0.filled = Clock.nanos() }
        s.changed = { [weak self, weak s] in guard let self, let s else { return }; self.hands.async { if self.speaker === s { self.swap() } } }
        try s.start { [weak self] heard, n, out in
            guard let self, self.life.withLock({ $0.alive }) else {
                out.update(repeating: 0, count: 2 * n)
                return
            }
            let v = self.settings.withLock { $0 }
            let adjust = pair ? v.offset - (v.rear && !self.probing.withLock { $0.on } ? 12 : 0)
                : v.extraAir ? Double(self.latency - 4410) / 44.1 + v.offset : 0
            chase.fill(heard, n, out, rate: s.rate, offset: adjust, gain: v.mute ? 0 : v.gain) // 后环绕晚 12 毫秒，方向感留在前面
            self.life.withLock { $0.filled = Clock.nanos() }; self.stat.withLock { $0.error = pair && chase.settled ? chase.errorMs : nil; $0.jumps = chase.jumps }
        }
        log("音箱采样率 \(Int(s.rate))Hz")
    }
    /// 换个音箱接着放，HomePod 那边不停
    private func swap() {
        guard hasSpeaker, life.withLock({ $0.alive }) else { return }; speaker?.changed = {}; speaker?.stop(); stat.withLock { $0.error = nil }; let end = Clock.nanos() + 3_000_000_000
        // 刚拔掉的那一刻，系统可能还没想好用哪个；蓝牙的要一两秒才起得来。多试几次，这期间别当成声卡卡住
        while life.withLock({ l in l.filled = Clock.nanos(); return l.alive }) {
            do { speaker = try another(); try play(); source.moved(); return } catch { speaker?.changed = {}; speaker?.stop(); if Clock.nanos() > end { fail((error as? HostError) ?? HostError(error.localizedDescription, .speakerLost)); return } }; Thread.sleep(forTimeInterval: 0.25)
        }
    }
    public func swapSpeaker() { hands.async { self.swap() } }

    /// 音量一件件来，做的时候再看现在该是多少，后调的不会被先调的盖掉
    public func setVolume(_ v: Double) { guard air != nil else { return }; loudness.withLock { $0 = v }; volume.async { [weak self] in guard let self else { return }; self.air?.setVolume(self.loudness.withLock { $0 }) } }

    /// 什么时候都能调，连到一半也停得下来
    public func stop() { life.withLock { $0.alive = false; $0.torn = true }; air?.close(); hands.sync { tear() } }
    private func tear() {
        life.withLock { $0.alive = false; $0.torn = true }; parting(); speaker?.changed = {}; speaker?.stop(); air?.close(); source.close()
        if pacing { pacing = false; _ = pacerDone.wait(timeout: .now() + 1.5) }
    }

    private func fail(_ why: HostError) {
        guard life.withLock({ l in let r = l.alive; l.alive = false; return r }) else { return }
        log(why.kind.code); DispatchQueue.global(qos: .userInitiated).async { [self] in stop(); stopped(why) }
    }

    // MARK: 节拍

    private func pace(firstFrame: Int64?) {
        let far = source.bursty, cap = source.ring, F = Self.F
        // 网上来的声音一阵一阵的，多攒一点；快慢也改得更慢，免得音高飘
        let target = far ? 0.2 : 0.045, most = far ? 1.0 : 0.4, smooth = far ? 0.002 : 0.01, pull = far ? 20.0 : 4.0, limit = far ? 0.001 : 0.003
        var n: Int64 = 0, pos = Double(firstFrame ?? -1), err = 0.0, dry = true, pcm = [Int16](repeating: 0, count: F * 2), rear = Surround(), stereo = [Int16](repeating: 0, count: F * 2)
        var start = firstFrame, drainingTo: Int64?
        var lastWrite = firstFrame ?? 0, changedAt: Int64 = 0
        while life.withLock({ $0.alive }) {
            let due = t0 + Clock.nanos(frames: n + Int64(F)), now = Clock.nanos()
            if due > now { Clock.wait(until: due) } else if now - due > 400_000_000 { fail(HostError(W("This Mac was too busy for a moment"), .late)); return }
            if hasSpeaker, now - life.withLock({ $0.filled }) > 2_000_000_000 { fail(HostError(W("The speaker stopped working"), .speakerLost)); return } // 声卡不来要声音了
            let rate = Double(source.rate), have = cap.written; var lag = Double(have) - pos
            // 从来源里按 44.1k 取 352 个；两边的钟不完全一样快，慢慢修正，听不出来。断粮了就放静音，攒够再接着放
            if pos < 0 { pos = Double(have); lag = 0 }
            let needed = far ? Ring.requiredInput(frames: F, maxStep: rate / Self.R * (1 + limit)) : 40
            if far, have != lastWrite { lastWrite = have; changedAt = n }
            if drainingTo == nil {
                // A short clip may never fill the reserve. Once the producer
                // has been idle for a full reserve, finish just this snapshot.
                // An already playing stream can finish its last partial block now.
                let settled = dry && lag < rate * target && Double(n - changedAt) >= Self.R * target
                if far, lag > 0, settled || (!dry && lag < needed) {
                    drainingTo = have
                } else {
                    if !dry, lag < needed { dry = true }
                    if dry, lag >= rate * target { dry = false; err = 0 }
                    if lag > rate * most { pos = Double(have) - rate * target; lag = rate * target; err = 0; dry = false }
                    if !dry { err += (lag / rate - target - err) * smooth }
                }
            }
            let step = rate / Self.R * (1 + max(-limit, min(limit, err / pull))), vMix = settings.withLock { $0 }, back = paired && vMix.rear, test = probing.withLock { $0 }, chirp = Align.chirp
            for i in 0..<F {
                var a: Float = 0, b: Float = 0
                if let end = drainingTo {
                    if pos < Double(end) {
                        (a, b) = cap.at(pos, end, since: start, final: true)
                        pos += rate / Self.R
                    }
                } else if !dry {
                    (a, b) = cap.at(pos, have, since: start)
                    pos += step
                }
                if test.on {
                    let k = n + Int64(i) - test.speaker, q = n + Int64(i) - test.pod; a = k >= 0 && k < chirp.count ? chirp[Int(k)] : 0; mix.add(a, a)
                    let v = Self.clip(q >= 0 && q < chirp.count ? Double(chirp[Int(q)]) : 0); pcm[i * 2] = v; pcm[i * 2 + 1] = v; continue
                }
                if hasSpeaker { mix.add(a, b) }
                if vMix.listeners && !vMix.mute {
                    stereo[2 * i] = Self.clip(Double(a)); stereo[2 * i + 1] = Self.clip(Double(b))
                }
                if air == nil { continue }
                var l = Double(a), r = Double(b); if back { rear.turn(&l, &r) }
                pcm[i * 2] = Self.clip(l); pcm[i * 2 + 1] = Self.clip(r)
            }
            guard life.withLock({ $0.alive }) else { return }
            if let end = drainingTo, pos >= Double(end) {
                // The rest of this packet is silence. Never consume a future write.
                start = end; pos = Double(end); drainingTo = nil; dry = true; err = 0
            }
            if hasSpeaker { mix.commit() }
            if vMix.listeners, let group {
                if test.on || vMix.mute { group.post(nil, by: self) }
                else {
                    let start = t0 + Clock.nanos(frames: n)
                    let withPod = air != nil || vMix.extraAir
                    let delay = withPod ? Clock.nanos(frames: Int64(latency)) + Int64(vMix.offset * 1e6) : 100_000_000
                    let block = SpeakerBlock(frame: n, start: start, heard: start + delay, latency: latency, pcm: stereo)
                    group.post(block, by: self)
                }
            }
            if let air {
                overhear?(t0 + Clock.nanos(frames: n + Int64(latency)), pcm)
                air.sendFrames(pcm)
            }
            n += Int64(F)
            let v = source.level, behind = lag * 1000 / rate; stat.withLock { $0.lag = behind; $0.level = v }
        }
    }
    static func clip(_ v: Double) -> Int16 { Int16(max(-1, min(1, v)) * 32767) }

    /// 老式矩阵环绕：左右声道的差（空间感、混响、伴奏宽度）放到后面，人声留在前面，垫一点中间声免得太空
    struct Surround {
        private var hx = 0.0, hy = 0.0, lx = 0.0
        mutating func turn(_ l: inout Double, _ r: inout Double) {
            let s = (l - r) * 0.75 + (l + r) * 0.16
            hy = 0.983 * (hy + s - hx); hx = s // 120Hz 以下不要
            lx += (hy - lx) * 0.63             // 7kHz 以上压掉
            l = lx; r = lx
        }
    }

    // MARK: 音箱那一路

    /// 音箱每次来要声音，都算一遍“这一刻 HomePod 正在放第几个采样”，差一点就微调快慢，差多了直接跳过去
    final class Chase {
        private let mix: Ring, t0: Int64, latency: Double; private var pos = Double.nan, err = 0.0, drift = 0.0, fade = 0, loud: Float = 1, since = 0.0
        private(set) var jumps = 0
        private var nextHeard: Double?
        var errorMs: Double { err * 1000 / R }
        /// 开始或跳过之后满一秒，量出来的才算数
        var settled: Bool { since >= 1 }
        init(mix: Ring, t0: Int64, latency: Int) { self.mix = mix; self.t0 = t0; self.latency = Double(latency) }

        /// gain：最后乘多少，0 就是静音
        func fill(_ heard: Int64, _ n: Int, _ out: UnsafeMutablePointer<Float>, rate: Double, offset: Double, gain: Float = 1) {
            let want = Double(heard - t0) * R / 1e9 - latency - offset * R / 1000; since += Double(n) / rate
            // 设备时间戳跨过一段没有回调的时间时，旧采样已经错过。跟用户微调 offset 分开判断。
            let period = Double(n) * 1e9 / rate
            let missed = nextHeard.map { abs(Double(heard) - $0) > max(1_000_000, period / 2) } ?? false
            nextHeard = Double(heard) + period
            if pos.isNaN { pos = want }
            else if missed || abs(want - pos) > R * 0.03 {
                pos = want; err = 0; jumps += 1; fade = 0; since = 0
            } else { err += (want - pos - err) * 0.05 }
            // 追：差多少就快慢多少；drift 记住两只钟本来差多少（最多千分之一），不然会一直差着一点追不平
            drift = max(-0.001, min(0.001, drift + err / R * Double(n) / rate / (1.5 * 7)))
            let step = R / rate * (1 + max(-0.004, min(0.004, err / R / 1.5 + drift))), have = mix.written
            for i in 0..<n {
                let (a, b) = mix.at(pos, have); pos += step; if loud != gain { loud = abs(gain - loud) <= 0.0025 ? gain : loud + (gain > loud ? 0.0025 : -0.0025) } // 几毫秒内走过去，免得啪一声
                let g = loud * (fade < 400 ? Float(fade) / 400 : 1); if fade < 400 { fade += 1 }
                out[i * 2] = a * g; out[i * 2 + 1] = b * g
            }
        }
    }
}
