// 系统给的声音缓冲 → 左右两路浮点 → 协议要的 16 位。Mac 的抽头、iPhone 的录屏都从这里过
import AudioToolbox
import CoreAudio
import Foundation

/// 一段立体声的看法：不拷贝，只记住左右各从哪读、隔几个读一个
public struct Stereo {
    public let l: UnsafePointer<Float>, r: UnsafePointer<Float>, stride: Int, count: Int

    public init(l: UnsafePointer<Float>, r: UnsafePointer<Float>, stride: Int, count: Int) { self.l = l; self.r = r; self.stride = stride; self.count = count }

    /// split：左右各一个缓冲；不然是交错放在一个里。tail：取最后面的（抽头的声音排在设备自己的输入后面）
    public init?(_ list: UnsafeMutableAudioBufferListPointer, split: Bool, tail: Bool = false) {
        func at(_ k: Int) -> AudioBuffer? { k >= 0 && k < list.count ? list[k] : nil }
        if split, list.count >= 2, let a = at(tail ? list.count - 2 : 0), let b = at(tail ? list.count - 1 : 1), let x = a.mData, let y = b.mData {
            self.init(l: UnsafePointer(x.assumingMemoryBound(to: Float.self)), r: UnsafePointer(y.assumingMemoryBound(to: Float.self)), stride: 1, count: Int(min(a.mDataByteSize, b.mDataByteSize)) / 4)
        } else if let a = at(tail ? list.count - 1 : 0), let x = a.mData, a.mNumberChannels >= 1 {
            let ch = Int(a.mNumberChannels), p = UnsafePointer(x.assumingMemoryBound(to: Float.self)); self.init(l: p, r: ch > 1 ? p + 1 : p, stride: ch, count: Int(a.mDataByteSize) / 4 / ch)
        } else { return nil }
        if count == 0 { return nil }
    }

    /// 第 i 个，坏数当 0
    @inline(__always) public subscript(i: Int) -> (Float, Float) { let a = l[i * stride], b = r[i * stride]; return (a.isFinite ? a : 0, b.isFinite ? b : 0) }

    /// 16 位小端交错，和这一段最响有多响。halved：两个并成一个（采样率超过协议上限时）
    public func pcm16(halved: Bool = false) -> (data: Data, peak: Float) {
        var peak: Float = 0; let n = halved ? count / 2 : count; var d = Data(count: n * 4)
        d.withUnsafeMutableBytes { let p = $0.bindMemory(to: Int16.self).baseAddress; for i in 0..<n {
            var (a, b) = self[halved ? i * 2 : i]; if halved { let (c, e) = self[i * 2 + 1]; a = (a + c) / 2; b = (b + e) / 2 }
            peak = max(peak, abs(a), abs(b)); p![i * 2] = Int16(max(-1, min(1, a)) * 32767).littleEndian; p![i * 2 + 1] = Int16(max(-1, min(1, b)) * 32767).littleEndian
        } }
        return (d, peak)
    }
}
