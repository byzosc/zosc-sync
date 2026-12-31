// 只用两端的单调钟。Mac 这一头用和 SpeakerOut.heard 相同的时基，单位换成微秒。
import Foundation
import os

struct ReceiverClock {
    struct Sample {
        let at: Int64, rtt: Int64, offset: Double
    }
    private var sent: Int64?, best: Sample?, last: Int64?
    private(set) var offset: Double?
    private(set) var probes = 0
    static let lifetime: Int64 = 3_000_000

    mutating func probe(_ now: Int64) -> String {
        sent = now
        return "clock \(now)"
    }

    /// 只收最近一次的回声。往返时间扣掉主机处理的时间，再比较网络快慢。
    @discardableResult mutating func reply(_ t1: Int64, _ t2: Int64, _ t3: Int64, _ t4: Int64) -> Bool {
        guard sent == t1, t1 >= 0, t4 >= t1, t4 - t1 <= 200_000,
              t2 >= 0, t3 >= t2, t3 - t2 <= t4 - t1 else { return false }
        sent = nil
        let rtt = (t4 - t1) - (t3 - t2)
        guard rtt <= 100_000 else { return false }
        let s = Sample(at: t4, rtt: rtt, offset: (Double(t2 - t1) + Double(t3 - t4)) / 2)
        if let b = best, let old = offset, rtt > b.rtt + 1_000 {
            // A single delayed Wi-Fi leg can move the midpoint by half the round trip.
            // Keep a still-plausible clock and the packets already scheduled against it.
            if abs(s.offset - old) <= Double(rtt) / 2 + 1_000 {
                last = t4
                // A second independent response confirms liveness without moving the offset.
                if probes == 1 { probes = 2 }
                return false
            }
            if t4 - b.at < 1_500_000 { return false }
        }
        if let old = offset {
            // 一次跳得太远，旧队列已经不可信。等另一次独立探时确认新时基。
            if abs(old - s.offset) > 12_000 { reset(); return false }
            // 初次探时若赶上了拥堵，较短的样本直接纠正。之后逐步跟随钟差。
            let faster = best.map { rtt + 1_000 < $0.rtt } ?? true
            offset = faster ? s.offset : old + (s.offset - old) * 0.5
        } else { offset = s.offset }
        if best == nil || rtt <= best!.rtt || t4 - best!.at >= 1_500_000 { best = s }
        last = t4; probes += 1
        return true
    }

    @discardableResult mutating func expire(_ now: Int64) -> Bool {
        guard let last, now - last >= Self.lifetime else { return false }
        reset(); return true
    }

    private mutating func reset() { last = nil; sent = nil; best = nil; offset = nil; probes = 0 }
}

/// 固定容量，按每一包自己的 at 取样。锁只保护内存，网络读写、解码、设备开停都在锁外。
final class ReceiverAudio {
    static let frames = 352, bytes = frames * 4, capacity = 512
    private static let us = 1_000_000.0 / 44_100, duration = Double(frames) * us
    private struct Header {
        var stream: Int64 = 0, frame: Int64 = 0, at: Int64 = 0
    }
    private let lock = OSAllocatedUnfairLock()
    private var slots = [Header](repeating: Header(), count: capacity)
    private var samples = [Int16](repeating: 0, count: capacity * frames * 2)
    private var head = 0, count = 0, last: Header?, next: Double?
    private var offset = 0.0
    private var stats = PhoneReceiver.Statistics()
    var statistics: PhoneReceiver.Statistics { lock.withLock { stats } }
    var queued: Int { lock.withLock { count } }

    func sync(_ us: Double) { lock.withLock { offset = us } }
    func clear() { lock.withLock { discard() } }
    private func discard() {
        head = 0; count = 0; last = nil; next = nil
    }
    private func pop() { head = (head + 1) % Self.capacity; count -= 1 }

    /// 返回是否有新数据要播。stream 换了、帧号倒退或时间轴不可信时，先撤掉所有旧数据。
    @discardableResult func put(stream: Int64, frame: Int64, at: Int64, pcm: Data, now: Int64) -> Bool {
        lock.withLockUnchecked {
            guard stream > 0, frame >= 0, at >= 0, pcm.count == Self.bytes else {
                discard(); stats.invalid += 1; return false
            }
            if last?.stream != stream { discard() }
            let lead = Double(at) - (Double(now) + offset)
            guard lead <= 4_000_000 else { discard(); stats.invalid += 1; return false }
            if let prev = last {
                let frames = frame - prev.frame, elapsed = Double(at - prev.at)
                let expected = Double(frames) * Self.us
                guard frames >= Self.frames, elapsed > 0, abs(elapsed - expected) <= 2_000 + expected * 0.001 else {
                    discard(); stats.invalid += 1; return false
                }
                stats.missing += Int(frames / Int64(Self.frames)) - 1
            }
            let h = Header(stream: stream, frame: frame, at: at)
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
        let target = Double(heard) / 1000 + offset, step = 1_000_000 / rate
        // 每次回调都重新看 heard。小的偏差分摊到后续采样，声卡断续或跳时直接按新时刻取。
        let predicted = next ?? target
        let start = abs(target - predicted) < 1_000 ? predicted : target
        let adjustment = (target - start) / Double(frames) / 8
        let stride = step + max(-step * 0.01, min(step * 0.01, adjustment))
        next = start + stride * Double(frames)
        var time = start
        for i in 0..<frames {
            defer { time += stride }
            while count > 0, time >= Double(slots[head].at) + Self.duration { pop() }
            if count == 0 { break }
            let h = slots[head], x = (time - Double(h.at)) / Self.us
            if x < 0 || x >= Double(Self.frames) { continue } // 中间缺了一包，留下等长的零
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
    }
}
