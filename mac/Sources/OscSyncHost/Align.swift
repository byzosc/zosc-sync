// 用麦克风自动对齐：先后让音箱、HomePod 各响一声扫频，听谁早谁晚，把 HomePod 固定晚的那一点量出来。照 windows/sync/Engine.cs 的 Calibrate
import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import os

/// 录一段。测试时换成假的
public protocol Mic: AnyObject {
    /// 返回声音、采样率、第一个采样到麦克风的时刻（纳秒）
    func record(seconds: Double) throws -> (sound: [Float], rate: Double, at: Int64)
}

enum Align {
    static let R = Double(AirPlaySender.rate)
    /// 五分之一秒，500 到 5000Hz，头尾各收 10 毫秒。扫频在屋里的回声和说话声里最好认
    static let chirp: [Float] = {
        let n = Int(R / 5), T = Double(n) / R
        return (0..<n).map { i in let t = Double(i) / R, edge = min(1, Double(min(i, n - i)) / (R * 0.01)); return Float(0.35 * edge * sin(2 * .pi * (500 * t + 4500 * t * t / (2 * T)))) }
    }()

    /// 在预计的时刻（秒，从录音开头算）前后 0.45 秒里找扫频声：偏了多少秒，和峰值比平均高多少倍（不到 6 就是没听清）
    static func find(_ sound: [Float], rate: Double, expect: Double) -> (late: Double, clear: Double) {
        let m = Int(Double(chirp.count) * rate / R); let c: [Float] = (0..<m).map { i in let x = Double(i) * R / rate, k = Int(x); return k + 1 < chirp.count ? chirp[k] + (chirp[k + 1] - chirp[k]) * Float(x - Double(k)) : 0 }
        let lo = max(0, Int((expect - 0.45) * rate)), hi = min(sound.count - m, Int((expect + 0.45) * rate)); guard hi > lo, m > 0 else { return (0, 0) }
        var v = [Float](repeating: 0, count: hi - lo); sound.withUnsafeBufferPointer { s in vDSP_conv(s.baseAddress! + lo, 1, c, 1, &v, 1, vDSP_Length(hi - lo), vDSP_Length(m)) }; v = v.map(abs)
        guard let best = v.max(), best > 0, var at = v.firstIndex(of: best) else { return (0, 0) }; let mean = v.reduce(0, +) / Float(v.count)
        // 取第一个够高的峰，别被墙面反射带偏
        if let first = v[..<at].firstIndex(where: { $0 > best * 0.6 }) { var j = first; while j + 1 < v.count, j < first + Int(rate / 1000), v[j + 1] > v[j] { j += 1 }; at = j }
        // 短促杂音也会有很高的峰均比。再校验实际选中的直达声，按能量归一，避免把响度当成相似度。
        var templateEnergy = 0.0, recordedEnergy = 0.0
        for i in c.indices {
            let t = Double(c[i]), s = Double(sound[lo + at + i])
            templateEnergy += t * t
            recordedEnergy += s * s
        }
        let scale = sqrt(templateEnergy * recordedEnergy)
        guard scale.isFinite, scale > 0, Double(v[at]) / scale >= 0.09 else { return (0, 0) }
        return (Double(lo + at) / rate - expect, Double(best / (mean + 1e-12)))
    }

    static func consistentDelay(_ trials: [Double]) throws -> Double {
        let got = trials.filter { $0.isFinite }.sorted()
        guard got.count >= 2 else { throw HostError(W("The microphone couldn’t hear it. Turn both up a little, and keep the room quiet")) }
        guard got.last! - got.first! <= 8 else { throw HostError(W("Every try came out different. Try once more")) }
        return (got[(got.count - 1) / 2] + got[got.count / 2]) / 2
    }
}

public extension Engine {
    /// 响六声，返回 HomePod 比原来以为的多晚多少毫秒。放着的声音会停几秒
    func align(_ mic: Mic, progress: (Int) -> Void = { _ in }) throws -> Double {
        guard paired else { throw HostError(W("Select both speakers to align them")) }
        var got: [Double] = []; probe(speaker: .max, pod: .max); defer { probe(speaker: nil, pod: nil) }; Thread.sleep(forTimeInterval: rear ? 5 : 1.5) // 先安静下来，等两边对稳
        for pass in 1...3 {
            progress(pass)
            let end = Clock.nanos() + 3_000_000_000; while going, stats.error == nil, Clock.nanos() < end { Thread.sleep(forTimeInterval: 0.05) } // 刚跳过一下的话，等它又量得准
            guard going else { throw HostError(W("The sound stopped in the middle")) }
            let far = (Double(latency) + offset * Self.R / 1000) / Self.R, s = written + Int64(Self.R * 0.3), p = s + Int64(Self.R * 0.8); probe(speaker: s, pod: p); let r = try mic.record(seconds: far + 2.4)
            guard going else { throw HostError(W("The sound stopped in the middle")) }
            // 约定时刻：第 n 个采样，音箱在 start + n/R + far 响；HomePod 要是正好晚 offset，也是同一刻
            let base = Double(began - r.at) / 1e9 + far, a = Align.find(r.sound, rate: r.rate, expect: base + Double(s) / Self.R), b = Align.find(r.sound, rate: r.rate, expect: base + Double(p) / Self.R)
            log(String(format: "对齐：音箱 %.1f 毫秒（清楚 %.0f），HomePod %.1f 毫秒（%.0f）", a.late * 1000, a.clear, b.late * 1000, b.clear)); if a.clear > 6, b.clear > 6 { got.append((b.late - a.late) * 1000) }
        }
        return try Align.consistentDelay(got)
    }
}

/// 真的麦克风：系统现在用的那个。只在按了自动对齐的那几秒里开
public final class DeviceMic: Mic {
    public init() {}
    /// 问一声能不能用麦克风；没问过会弹系统的窗，等人点
    static func permitted() -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { return true }
        let done = DispatchSemaphore(value: 0), yes = OSAllocatedUnfairLock(initialState: false); AVCaptureDevice.requestAccess(for: .audio) { y in yes.withLock { $0 = y }; done.signal() }; return done.wait(timeout: .now() + 60) == .success && yes.withLock { $0 }
    }

    public func record(seconds: Double) throws -> (sound: [Float], rate: Double, at: Int64) {
        guard Self.permitted() else { throw HostError(W("ZoscSync isn’t allowed to use the microphone"), .microphone) }
        guard let id = Device.get(Device.system, kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(0)), id != 0 else { throw HostError(W("This Mac has no microphone")) }
        let d = Device(id: id), rate = d.rate; guard rate > 0 else { throw HostError(W("This Mac has no microphone")) }
        let late = Int64(Double((Device.get(id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput, UInt32(0)) ?? 0) + (Device.ids(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).first.flatMap { Device.get($0, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) } ?? 0)) * 1e9 / rate)
        let q = DispatchQueue(label: "oscsync.mic", qos: .userInteractive), need = Int(seconds * rate), full = DispatchSemaphore(value: 0); var sound: [Float] = [], at: Int64 = 0, proc: AudioDeviceIOProcID?; sound.reserveCapacity(need)
        try ok(AudioDeviceCreateIOProcIDWithBlock(&proc, id, q) { now, input, when, _, _ in
            guard sound.count < need, let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).first, let p = b.mData?.assumingMemoryBound(to: Float.self) else { return }; let ch = max(1, Int(b.mNumberChannels))
            if sound.isEmpty { at = Clock.nanos(host: (when.pointee.mFlags.contains(.hostTimeValid) ? when : now).pointee.mHostTime) - late }
            for i in 0..<(Int(b.mDataByteSize) / 4 / ch) { let v = p[i * ch]; sound.append(v.isFinite ? v : 0) }; if sound.count >= need { full.signal() }
        }, "打开麦克风", else: HostError(W("The microphone couldn’t be opened")))
        defer { if let proc { AudioDeviceStop(id, proc); AudioDeviceDestroyIOProcID(id, proc) } }
        try ok(AudioDeviceStart(id, proc), "开始录", else: HostError(W("The microphone couldn’t be opened"))); guard full.wait(timeout: .now() + seconds + 3) == .success else { throw HostError(W("The microphone gave no sound")) }
        return q.sync { (sound, rate, at) }
    }
}
