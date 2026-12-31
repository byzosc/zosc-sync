// 只用两端的单调钟。Mac 这一头用和 SpeakerOut.heard 相同的时基，单位换成微秒。
import Foundation
import os

struct ReceiverClock {
    struct Sample {
        let at: Int64, rtt: Int64, offset: Double
    }
    private var sent: Int64?, best: Sample?, last: Int64?
    private var provisional = false
    private(set) var offset: Double?
    private(set) var probes = 0
    static let lifetime: Int64 = 3_000_000
    static let maxRTT: Int64 = 100_000
    static let probeTimeout: Int64 = 200_000

    func awaitingInitialReply(at now: Int64) -> Bool {
        guard offset == nil, let sent, now >= sent else { return false }
        return now - sent <= Self.probeTimeout
    }

    mutating func probe(_ now: Int64) -> String {
        sent = now
        return "clock \(now)"
    }

    func expectsReply(to probe: Int64) -> Bool { sent == probe }

    /// 只收最近一次的回声。往返时间扣掉主机处理的时间，再比较网络快慢。
    @discardableResult mutating func reply(_ t1: Int64, _ t2: Int64, _ t3: Int64, _ t4: Int64) -> Bool {
        guard expectsReply(to: t1), t1 >= 0, t4 >= t1, t4 - t1 <= Self.probeTimeout,
              t2 >= 0, t3 >= t2, t3 - t2 <= t4 - t1 else { return false }
        sent = nil
        let rtt = (t4 - t1) - (t3 - t2)
        guard rtt <= Self.maxRTT else { return false }
        let s = Sample(at: t4, rtt: rtt, offset: (Double(t2 - t1) + Double(t3 - t4)) / 2)
        if let b = best, let old = offset, rtt > b.rtt + 1_000 {
            // A delayed Wi-Fi reply can arrive just as the old minimum RTT
            // ages out. Half the round trip is uncertainty, not clock drift.
            // If the old estimate is still inside that interval, keep the
            // playing queue and its timeline. A missing reply still expires.
            if abs(s.offset - old) <= Double(rtt) / 2 + 1_000 {
                last = t4
                return false
            }
            if t4 - b.at < 1_500_000 { return false }
        }
        if let old = offset {
            let faster = best.map { rtt + 1_000 < $0.rtt } ?? false
            let change = abs(old - s.offset)
            if change > 12_000 {
                // A slow first reply can put the midpoint far from the true
                // offset. Refine it once, only if a much faster measurement
                // still fits both probes' uncertainty intervals.
                guard provisional, let first = best, faster, rtt * 2 <= first.rtt,
                      t4 - first.at < 1_500_000,
                      change <= Double(first.rtt + rtt) / 2 else {
                    reset(); return false
                }
            }
            provisional = false
            offset = faster ? s.offset : old + (s.offset - old) * 0.5
        } else { offset = s.offset; provisional = true }
        if best == nil || rtt <= best!.rtt || t4 - best!.at >= 1_500_000 { best = s }
        last = t4; probes += 1
        return true
    }

    @discardableResult mutating func expire(_ now: Int64) -> Bool {
        guard let last, now - last >= Self.lifetime else { return false }
        reset(); return true
    }

    private mutating func reset() { last = nil; sent = nil; best = nil; offset = nil; provisional = false }
}

/// 固定容量，按每一包自己的 at 取样。锁只保护内存，网络读写、解码、设备开停都在锁外。
final class ReceiverAudio {
    static let frames = 352, bytes = frames * 4, capacity = 512
    private static let us = 1_000_000.0 / 44_100, duration = Double(frames) * us
    private struct Header {
        var stream: Int64 = 0, frame: Int64 = 0, at: Int64 = 0
        var start = 0.0
    }
    private let lock = OSAllocatedUnfairLock()
    private var slots = [Header](repeating: Header(), count: capacity)
    private var samples = [Int16](repeating: 0, count: capacity * frames * 2)
    private var head = 0, count = 0, last: Header?, next: Double?
    private var offset = 0.0, expectedDeviceTime: Double?
    private var started = false
    private var boostRequested = false
    private var gain: Float = 1
    var quietBoost: Bool {
        get { lock.withLock { boostRequested } }
        set { lock.withLock { boostRequested = newValue && last != nil } }
    }
    private var stats = MacReceiver.Statistics()
    var statistics: MacReceiver.Statistics { lock.withLock { stats } }
    var queued: Int { lock.withLock { count } }

    func sync(_ us: Double) { lock.withLock { offset = us } }
    func clear() { lock.withLock { discard() } }
    private func discard() {
        head = 0; count = 0; last = nil; next = nil; expectedDeviceTime = nil; started = false
        boostRequested = false
        gain = 1
    }
    private func pop() { head = (head + 1) % Self.capacity; count -= 1 }

    // A healthy render callback consumes expired packets even when their
    // samples are silent. Compare in host time, never by time of arrival.
    func stalled(at now: Int64) -> Bool {
        lock.withLock {
            count > 0 && Double(now) + offset > slots[head].start + Self.duration + 500_000
        }
    }

    // Called after the old device has stopped. A replacement has its own
    // clock and volume. Keep only audio it can still play on schedule.
    func prepareReplacement(at now: Int64, reason: MacReceiver.OutputInterruption = .stall) -> Bool {
        lock.withLock {
            let target = Double(now) + offset
            while count > 0, slots[head].start + Self.duration <= target {
                pop()
                switch reason {
                case .stall: stats.expiredOnStall += 1
                case .change: stats.expiredOnChange += 1
                }
            }
            next = nil; expectedDeviceTime = nil; started = false
            boostRequested = false; gain = 1
            return count > 0
        }
    }

    /// 返回是否有新数据要播。stream 换了、帧号倒退或时间轴不可信时，先撤掉所有旧数据。
    @discardableResult func put(stream: Int64, frame: Int64, at: Int64, pcm: Data, now: Int64) -> Bool {
        lock.withLockUnchecked {
            guard stream > 0, frame >= 0, at >= 0, pcm.count == Self.bytes else {
                discard(); stats.invalid += 1; return false
            }
            if last?.stream != stream { discard() }
            let lead = Double(at) - (Double(now) + offset)
            guard lead <= 4_000_000 else { discard(); stats.invalid += 1; return false }
            var start = Double(at)
            if let prev = last {
                let frames = frame - prev.frame, elapsed = Double(at - prev.at)
                let expected = Double(frames) * Self.us
                guard frames >= Self.frames, elapsed > 0, abs(elapsed - expected) <= 2_000 + expected * 0.001 else {
                    discard(); stats.invalid += 1; return false
                }
                stats.missing += Int(frames / Int64(Self.frames)) - 1
                // The wire uses whole microseconds. Join adjacent packets on
                // the sample grid only within the timestamp rounding error.
                let end = prev.start + Self.duration
                if frames == Self.frames, abs(start - end) <= 1 { start = end }
            }
            let h = Header(stream: stream, frame: frame, at: at, start: start)
            last = h
            guard lead + Self.duration > 0 else { stats.late += 1; return false }
            if count == Self.capacity { pop(); stats.overruns += 1 }
            let slot = (head + count) % Self.capacity
            slots[slot] = h
            // Intel 和 Apple Silicon 的 Int16 都是小端。复制原样，不再乘音量。
            _ = samples.withUnsafeMutableBytes { dst in
                pcm.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: dst[(slot * Self.bytes)..<((slot + 1) * Self.bytes)]))
            }
            count += 1; stats.packets += 1
            return true
        }
    }

    /// heard 已计入设备延迟。at 已计入主机同步补偿，两者之间只差钟差和单位。
    func render(heard: Int64, frames: Int, out: UnsafeMutablePointer<Float>, rate: Double) {
        out.update(repeating: 0, count: frames * 2)
        guard frames > 0, rate > 0 else { return }
        // 写端至多复制一包 1408 字节。不能因碰巧正在提交就丢整次回调。
        lock.lock()
        defer { lock.unlock() }
        let deviceTime = Double(heard) / 1000, step = 1_000_000 / rate
        let target = deviceTime + offset
        // A clock reply can shift the host estimate while the local device
        // is playing continuously. Only a real device gap needs an immediate
        // seek. Slew the host correction without repeating or skipping PCM.
        let continuous = abs(deviceTime - (expectedDeviceTime ?? deviceTime)) < 1_000
        if !continuous && started { stats.deviceGaps += 1 }
        expectedDeviceTime = deviceTime + step * Double(frames)
        let predicted = next ?? target
        // Before the first sample we can retime the queue immediately. Once
        // playing, slew even the first clock refinement. The clock rejects
        // incompatible jumps and the receiver clears the queue on sync loss.
        let follow = started && continuous && abs(target - predicted) <= Double(ReceiverClock.maxRTT)
        let start = follow ? predicted : target
        let adjustment = (target - start) / Double(frames) / 8
        let stride = step + max(-step * 0.01, min(step * 0.01, adjustment))
        next = start + stride * Double(frames)
        var time = start
        for i in 0..<frames {
            defer { time += stride }
            while count > 0, time >= slots[head].start + Self.duration { pop() }
            if count == 0 {
                if started { stats.uncovered += frames - i }
                break
            }
            let h = slots[head], x = (time - h.start) / Self.us
            if x < 0 || x >= Double(Self.frames) {
                if started { stats.uncovered += 1 }
                continue
            }
            started = true
            let k = Int(x), fraction = Float(x - Double(k))
            let a = (head * Self.frames + k) * 2
            var b = a + 2
            if k == Self.frames - 1 {
                let n = (head + 1) % Self.capacity
                b = count > 1 && slots[n].frame - h.frame == Self.frames ? n * Self.frames * 2 : a
            }
            let l = Float(samples[a]), r = Float(samples[a + 1])
            out[2 * i] = (l + (Float(samples[b]) - l) * fraction) / 32768
            out[2 * i + 1] = (r + (Float(samples[b + 1]) - r) * fraction) / 32768
            stats.rendered += 1
            if out[2 * i] != 0 || out[2 * i + 1] != 0 {
                let due = Double(h.at) + Double(k) * Self.us - offset
                let actual = Double(heard) / 1000 + Double(i) * step
                stats.maxErrorUS = max(stats.maxErrorUS, abs(actual - due))
                if stats.firstDueUS == nil { stats.firstDueUS = due }
            }
        }
        if boostRequested || gain > 1 {
            liftQuietAudio(out, frames: frames, rate: rate)
        }
    }

    // Local opt-in only. Look at both channels of the already rendered buffer
    // together. No look-ahead latency, allocations or changes to timestamps.
    private func liftQuietAudio(_ out: UnsafeMutablePointer<Float>, frames: Int, rate: Double) {
        var peak: Float = 0
        for i in 0..<(frames * 2) { peak = max(peak, abs(out[i])) }
        // Never push a quiet peak above a quarter of full scale. A sudden
        // loud buffer passes through unchanged, even during the fade-in.
        let limit = max(1, min(8, 0.25 / max(peak, 0.0001)))
        gain = min(gain, limit)
        let target: Float = boostRequested && peak > 0 ? limit : 1
        let rise = Float(7 / (rate * 0.35)), fall = Float(7 / (rate * 0.05))
        for frame in 0..<frames {
            gain = gain < target ? min(target, gain + rise) : max(target, gain - fall)
            out[frame * 2] *= gain
            out[frame * 2 + 1] *= gain
        }
    }
}
