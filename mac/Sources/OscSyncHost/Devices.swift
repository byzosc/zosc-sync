// Core Audio 设备：找输出、调音量、往真音箱放。FakeSpeaker 是测试用的假音箱
import AudioToolbox
import CoreAudio
import Foundation
import os

/// 系统不肯：给人看的是 say，编号记到日志里，见 MacHost.record
func ok(_ e: OSStatus, _ what: String, else say: @autoclosure () -> HostError) throws { if e != noErr { Logger(subsystem: "com.zosc.oscsync", category: "audio").error("\(what, privacy: .public)：\(e)"); throw say() } }

public struct Device: Equatable {
    public let id: AudioObjectID
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }
    static func get<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ start: T) -> T? {
        var a = address(s, scope), v = start, n = UInt32(MemoryLayout<T>.size); return withUnsafeMutablePointer(to: &v, { AudioObjectGetPropertyData(o, &a, 0, nil, &n, $0) }) == noErr ? v : nil
    }
    static func ids(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(s, scope), n: UInt32 = 0; guard AudioObjectGetPropertyDataSize(o, &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var l = [AudioObjectID](repeating: 0, count: Int(n) / 4); return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &l) == noErr ? Array(l.prefix(Int(n) / 4)) : []
    }
    static func text(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? { get(o, s, kAudioObjectPropertyScopeGlobal, nil as Unmanaged<CFString>?)??.takeRetainedValue() as String? }

    public static func defaultOutput() -> Device? { get(system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(0)).flatMap { $0 == 0 ? nil : Device(id: $0) } }
    /// 能当音箱的：能放声音，不是隔空播放，也不是我们自己临时搭的那个
    public static func speakers() -> [Device] { all().filter { $0.canPlay && $0.transport != kAudioDeviceTransportTypeAirPlay && $0.transport != kAudioDeviceTransportTypeAggregate } }
    static func all() -> [Device] { ids(system, kAudioHardwarePropertyDevices).map { Device(id: $0) } }
    public static func builtIn() -> Device? { all().first { $0.transport == kAudioDeviceTransportTypeBuiltIn && $0.canPlay } }
    /// 该用哪个音箱：就是系统现在用的那个；要是它本身就是隔空播放（HomePod），两路会撞在一起，改用内置扬声器
    public static func speaker() -> Device? { let d = defaultOutput(); return d.map { $0.transport == kAudioDeviceTransportTypeAirPlay } ?? true ? builtIn() : d }

    public var name: String { Self.text(id, kAudioObjectPropertyName) ?? W("Speaker") }
    public var uid: String? { Self.text(id, kAudioDevicePropertyDeviceUID) }
    var transport: UInt32 { Self.get(id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0 }
    public var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var streams: [AudioObjectID] { Self.ids(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput) }
    var canPlay: Bool { !streams.isEmpty }
    public var rate: Double { Self.get(id, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)) ?? 0 }
    /// 时间戳之后还要多少个采样才真的响：设备自己的 + 这一路的
    var tail: Double {
        let d = Self.get(id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, UInt32(0)) ?? 0
        return Double(d + (streams.first.flatMap { Self.get($0, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) } ?? 0))
    }

    /// 0–100；有的设备（HDMI 之类）调不了，返回 nil。静音时也报真的音量
    public var volume: Double? {
        get { Self.get(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, Float32(0)).map { Double(($0 * 100).rounded()) } }
        nonmutating set {
            guard let newValue else { return }; var a = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput), v = Float32(max(0, min(100, newValue)) / 100)
            AudioObjectSetPropertyData(id, &a, 0, nil, 4, &v)
        }
    }
    /// 设备自己的静音（键盘上那个键）
    public var muted: Bool {
        get { Self.get(id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, UInt32(0)) ?? 0 != 0 }
        nonmutating set { var a = Self.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput), v = UInt32(newValue ? 1 : 0); AudioObjectSetPropertyData(id, &a, 0, nil, 4, &v) }
    }
}

public final class DeviceSpeaker: SpeakerOut {
    public let device: Device, name: String, rate: Double
    public var changed: () -> Void = {}
    /// 测试用：走全套，但写进去的全是零
    public var hush = false
    /// 跟着系统走的，系统换了它才换；指定了的不理会系统换没换
    private let follows: Device?
    private var proc: AudioDeviceIOProcID?, watched: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    /// 交给声卡那条线程的草稿纸；跟着回调一起活，回调没了才释放
    private final class Scratch { static let room = 16384; let p = UnsafeMutablePointer<Float>.allocate(capacity: room * 2); deinit { p.deallocate() } }

    public init(_ d: Device, follows: Bool = true) throws { device = d; self.follows = follows ? d : nil; name = d.name; rate = d.rate; guard rate > 0, d.canPlay else { throw HostError(W("“\(d.name)” can’t play sound"), .noSpeaker) } }

    public func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {
        // 先听着变化再核对：接 HomePod 的那几秒里，设备或采样率可能已经变了
        watch(Device.system, kAudioHardwarePropertyDefaultOutputDevice); watch(device.id, kAudioDevicePropertyNominalSampleRate); watch(device.id, kAudioDevicePropertyDeviceIsAlive)
        guard device.rate == rate, follows == nil || follows == Device.speaker() else { stop(); throw HostError(W("The speaker changed"), .speakerLost) }
        let paper = Scratch(), tail = Int64(device.tail * 1e9 / rate), quiet = hush; func shut() -> HostError { HostError(W("“\(name)” couldn’t be opened. Try another one"), .speakerLost) }
        try ok(AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, _, _, out, when in
            let list = UnsafeMutableAudioBufferListPointer(out); guard let first = list.first, first.mNumberChannels > 0 else { return }
            let buf = paper.p, n = min(Scratch.room, Int(first.mDataByteSize) / 4 / Int(first.mNumberChannels)); guard n > 0, when.pointee.mFlags.contains(.hostTimeValid) else { return }
            render(Clock.nanos(host: when.pointee.mHostTime) + tail, n, buf)
            // 前两个声道放左右，多出来的不出声；左右分开放的设备，第二个缓冲就是右
            var base = 0
            for b in list {
                let ch = Int(b.mNumberChannels); guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { base += ch; continue }; let m = min(n, Int(b.mDataByteSize) / 4 / max(1, ch))
                for c in 0..<ch { let k = base + c; if k < 2, !quiet { for i in 0..<m { p[i * ch + c] = buf[i * 2 + k] } } else { for i in 0..<m { p[i * ch + c] = 0 } } }
                base += ch
            }
        }, "打开音箱", else: shut())
        try ok(AudioDeviceStart(device.id, proc), "开始放", else: shut())
    }

    private func watch(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) {
        var a = Device.address(s); let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in guard let self else { return }; if o == Device.system, self.follows == nil || self.follows == Device.speaker() { return }; self.changed() }
        if AudioObjectAddPropertyListenerBlock(o, &a, .global(qos: .userInitiated), b) == noErr { watched.append((o, a, b)) }
    }

    public func stop() {
        for (o, a, b) in watched { var a = a; AudioObjectRemovePropertyListenerBlock(o, &a, .global(qos: .userInitiated), b) }; watched = []
        if let p = proc { AudioDeviceStop(device.id, p); AudioDeviceDestroyIOProcID(device.id, p); proc = nil }
    }
    deinit { stop() }
}

/// 假音箱：自己的钟，可以故意走快走慢；放出来的声音连同时刻交给 heard
public final class FakeSpeaker: SpeakerOut {
    public var name = "假音箱"; public let rate: Double
    public var changed: () -> Void = {}
    /// 错过的帧、渲染中超期的非零样本、唤醒延迟和渲染耗时（纳秒）。
    public var timing: (_ skippedFrames: Int, _ expiredSamples: Int, _ wakeDelay: Int64, _ renderTime: Int64) -> Void = { _, _, _, _ in }
    private let q = DispatchQueue(label: "oscsync.fakespeaker", qos: .userInteractive)
    private let ppm: Double, block: Int, sink: (Int64, UnsafeBufferPointer<Float>) -> Void
    private var timer: DispatchSourceTimer?
    public init(rate: Double = 48000, ppm: Double = 0, block: Int = 512,
                _ sink: @escaping (_ at: Int64, _ stereo: UnsafeBufferPointer<Float>) -> Void) {
        self.rate = rate; self.ppm = ppm; self.block = block; self.sink = sink
    }

    public func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {
        let n = block, hz = rate * (1 + ppm / 1e6)
        guard (1...16384).contains(n), hz.isFinite, (1...1_000_000).contains(hz) else { throw HostError("Invalid fake speaker format") }
        q.sync {
            timer?.cancel()
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: q)
            let period = 1e9 * Double(n) / hz
            var buf = [Float](repeating: 0, count: n * 2)
            var k = 0
            let t0 = Clock.nanos()
            t.setEventHandler { [weak self] in
                guard let self, let timer = self.timer else { return }
                // 按绝对时间单次调度，不允许系统攒一串回调。早醒也要等到原来的时刻。
                defer {
                    let deadline = t0 + Int64(Double(k) * period)
                    timer.schedule(deadline: DispatchTime(uptimeNanoseconds: UInt64(deadline)), leeway: .nanoseconds(0))
                }
                let alarm = t0 + Int64(Double(k) * period)
                let wake = Clock.nanos()
                guard wake >= alarm else { return }
                // 假声卡一直按自己的钟走。线程晚醒几个周期，就直接索取当前这一段。
                let current = max(k, Int(Double(wake - t0) / period))
                let heard = t0 + Int64(Double(current) * period) + 20_000_000
                let skipped = (current - k) * n
                k = current + 1
                render(heard, n, &buf)
                let filled = Clock.nanos()
                if filled > heard {
                    let expired = buf.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }
                    self.timing(skipped + n, expired, wake - alarm, filled - wake)
                    return
                }
                self.timing(skipped, 0, wake - alarm, filled - wake)
                buf.withUnsafeBufferPointer { self.sink(heard, $0) }
            }
            timer = t
            t.schedule(deadline: .now(), leeway: .nanoseconds(0))
            t.resume()
        }
    }
    public func stop() { q.sync { timer?.cancel(); timer = nil } }
    deinit { timer?.cancel() }
}
