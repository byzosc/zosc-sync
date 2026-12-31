// 立体声环形缓冲，按绝对序号取；小数位置用加窗 sinc 插值。一条线程写，另一条读
import Foundation
import os

public final class Ring {
    private static let size = 1 << 18, mask = Int64(size - 1) // 44.1k 下约 6 秒
    private static let taps = 32, phases = 512
    private let l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>
    private var w: Int64 = 0                                      // 写的那条线程自己用
    private let shown = OSAllocatedUnfairLock(initialState: Int64(0)) // 给读的看：commit 之后才算数

    public init() { l = .allocate(capacity: Self.size); r = .allocate(capacity: Self.size); l.initialize(repeating: 0, count: Self.size); r.initialize(repeating: 0, count: Self.size) }
    deinit { l.deallocate(); r.deallocate() }

    public var written: Int64 { shown.withLock { $0 } }
    @inline(__always) public func add(_ a: Float, _ b: Float) { let i = Int(w & Self.mask); l[i] = a; r[i] = b; w += 1 }
    public func commit() { let n = w; shown.withLock { $0 = n } }

    private static let kernel: UnsafeMutablePointer<Float> = {
        let k = UnsafeMutablePointer<Float>.allocate(capacity: (phases + 1) * taps)
        for p in 0...phases {
            let f = Double(p) / Double(phases); var sum = 0.0
            for t in 0..<taps {
                let x = Double(t - (taps / 2 - 1)) - f, c = 0.91, s = abs(x) < 1e-9 ? c : sin(Double.pi * c * x) / (Double.pi * x), u = x / Double(taps / 2)
                let win = abs(u) >= 1 ? 0 : 0.42 + 0.5 * cos(Double.pi * u) + 0.08 * cos(2 * Double.pi * u); k[p * taps + t] = Float(s * win); sum += s * win
            }
            for t in 0..<taps { k[p * taps + t] /= Float(sum) }
        }
        return k
    }()
    static func warm() { _ = kernel }

    /// The last fractional position needs a center sample plus the right taps.
    static func requiredInput(frames: Int, maxStep: Double) -> Double {
        Double(frames - 1) * maxStep + Double(taps / 2 + 1)
    }

    /// 一次取一段的读法：先 let n = written，再挨个 at(pos, n)，免得每个采样都去抢一次锁
    @inline(__always) public func at(_ pos: Double, _ n: Int64) -> (Float, Float) {
        at(pos, n, since: nil)
    }

    /// Zero-pad only the history preceding a new network session. Previously
    /// committed audio on the same source must never leak into its first packet.
    @inline(__always) func at(_ pos: Double, _ n: Int64, since first: Int64?, final: Bool = false) -> (Float, Float) {
        let i = Int64(pos.rounded(.down)), fr = (pos - Double(i)) * Double(Self.phases), p = Int(fr), m = Float(fr - Double(p)), s = i - Int64(Self.taps / 2 - 1)
        // A final read may zero-pad the right taps, never the center.
        guard i < n, s > n - Int64(Self.size), final || s + Int64(Self.taps) <= n else { return (0, 0) }
        let stop = final ? min(Self.taps, Int(n - s)) : Self.taps
        let start: Int
        if let first {
            guard i >= first else { return (0, 0) }
            start = Int(max(0, first - s))
        } else {
            guard s >= 0 else { return (0, 0) }
            start = 0
        }
        let k0 = Self.kernel + p * Self.taps, k1 = k0 + Self.taps; var x: Float = 0, y: Float = 0
        for t in start..<stop { let c = k0[t] + (k1[t] - k0[t]) * m, q = Int((s + Int64(t)) & Self.mask); x += l[q] * c; y += r[q] * c }
        return (x, y)
    }
}
