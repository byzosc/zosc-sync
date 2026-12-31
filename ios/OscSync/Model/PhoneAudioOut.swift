import AVFoundation

protocol PhoneSink: AnyObject {
    var rate: Double { get }
    var changed: () -> Void { get set }
    func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws
    func stop()
}

/// Only opens after the user joined and the host selected this registration.
/// No microphone, route override or system-volume change.
final class PhoneAudioOut: PhoneSink {
    enum Failure: Error { case unsupportedRoute, invalidFormat }
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var active = false
    let rate = 48_000.0
    var changed: () -> Void = {}

    func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        active = true
        guard session.currentRoute.outputs.count == 1,
              session.currentRoute.outputs.first?.portType == .builtInSpeaker else {
            stop(); throw Failure.unsupportedRoute
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            stop(); throw Failure.invalidFormat
        }
        let latency = Int64(session.outputLatency * 1e9)
        let node = Self.source(format, latency: latency, render: render)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: session, queue: nil) { [weak self] _ in self?.changed() }
    }

    static func source(_ format: AVAudioFormat, latency: Int64,
                       render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) -> AVAudioSourceNode {
        // Use the mixer's native planar format. Allocate scratch space outside the realtime callback.
        let scratch = NSMutableData(length: 8192 * 2 * MemoryLayout<Float>.size)!
        return AVAudioSourceNode(format: format) { silent, stamp, count, buffers in
            let n = Int(count), out = UnsafeMutableAudioBufferListPointer(buffers)
            guard n <= 8192, out.count == 2, out[0].mNumberChannels == 1, out[1].mNumberChannels == 1,
                  Int(out[0].mDataByteSize) >= n * 4, Int(out[1].mDataByteSize) >= n * 4,
                  let left = out[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = out[1].mData?.assumingMemoryBound(to: Float.self) else {
                silent.pointee = true
                for buffer in out { buffer.mData?.initializeMemory(as: UInt8.self, repeating: 0, count: Int(buffer.mDataByteSize)) }
                return noErr
            }
            let now = stamp.pointee.mFlags.contains(.hostTimeValid)
                ? Int64(AVAudioTime.seconds(forHostTime: stamp.pointee.mHostTime) * 1e9)
                : Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
            let p = scratch.mutableBytes.assumingMemoryBound(to: Float.self)
            render(now + latency, n, p)
            for i in 0..<n { left[i] = p[2 * i]; right[i] = p[2 * i + 1] }
            silent.pointee = false
            return noErr
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        guard active else { return }
        active = false
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    deinit { stop() }
}
