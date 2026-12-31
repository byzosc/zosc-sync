import Foundation
#if canImport(OutputDriver)
import OutputDriver
#endif

/// Takes the sound out of the sound card and sends it to the computer that was chosen
@MainActor
final class SoundStream {
    /// How much later the sound comes out of the speakers than it goes in, in frames: what the computer keeps in store, the HomePod's delay, and the way there.
    /// Players hold back their picture by this much.
    static let latency: UInt32 = 48000 * 95 / 100

    /// The volume or mute was changed over there
    var volumeChanged: () -> Void = {}
    /// It won't come back by itself. True when the computer doesn't allow this phone.
    var ended: (_ refused: Bool) -> Void = { _ in }
    private(set) var volume = MasterVolume()
    private(set) var muted = false

    private let keeper: HostKeeper, taker: Taker
    private var touched = Date.distantPast

    init(to c: ComputerSearch.Found, name: String = SoundStream.phone, read: @escaping (UnsafeMutablePointer<Float>, UInt32) -> UInt32 = SoundStream.card) {
        let k = HostKeeper(rate: 48000, name: name, id: PhoneID.value, choice: .address("\(c.host):\(c.port)")); keeper = k; taker = Taker(read: read) { [weak k] in k?.pcm($0) }
        k.onChange = { [weak self] s in MainActor.assumeIsolated { self?.follow(s) } }
    }

    func start() { keeper.start(); taker.start() }
    func stop() { taker.stop(); keeper.stop() }
    func play() { taker.start() }
    /// The connection stays: the next song is a moment away
    func pause() { taker.stop() }

    func set(volume v: Double) { touched = Date(); for c in volume.set(v) { keeper.send(c) } }
    func toggleMute() { muted.toggle(); touched = Date(); keeper.send("mute \(muted ? 1 : 0)") }

    private func follow(_ s: HostKeeper.Snapshot) {
        if let t = s.trouble, t.final { ended({ if case .notAllowed = t { return true }; return false }()); return }
        guard s.online, let h = s.state, Date().timeIntervalSince(touched) > 1.5 else { return }
        let old = (volume, muted); volume.take(speaker: h.speakerVolume, pod: h.podVolume); muted = h.mute ?? muted
        if old.0.level != volume.level || old.1 != muted { volumeChanged() }
    }

    nonisolated static var phone: String { "iPhone" }
    nonisolated static func card(_ out: UnsafeMutablePointer<Float>, _ n: UInt32) -> UInt32 {
        #if canImport(OutputDriver)
        OutputDriverRead(out, n)
        #else
        0
        #endif
    }

    /// Every 10 milliseconds: whatever has gathered, as 16-bit sound
    private final class Taker {
        private let q = DispatchQueue(label: "oscsync.taker", qos: .userInteractive), read: (UnsafeMutablePointer<Float>, UInt32) -> UInt32, send: (Data) -> Void
        private var timer: DispatchSourceTimer?, buffer = [Float](repeating: 0, count: 4096 * 2)
        init(read: @escaping (UnsafeMutablePointer<Float>, UInt32) -> UInt32, send: @escaping (Data) -> Void) { self.read = read; self.send = send }
        func start() {
            q.async { [self] in
                if timer != nil { return }; while buffer.withUnsafeMutableBufferPointer({ read($0.baseAddress!, 4096) }) > 0 {} // What was left over from before is old news
                let t = DispatchSource.makeTimerSource(flags: .strict, queue: q); t.schedule(deadline: .now(), repeating: 0.01, leeway: .milliseconds(1)); t.setEventHandler { [weak self] in self?.take() }; t.resume(); timer = t
            }
        }
        func stop() { q.async { [self] in timer?.cancel(); timer = nil } }
        private func take() {
            while true {
                let n = buffer.withUnsafeMutableBufferPointer { read($0.baseAddress!, 4096) }; if n == 0 { return }
                send(buffer.withUnsafeBufferPointer { b in Stereo(l: b.baseAddress!, r: b.baseAddress! + 1, stride: 2, count: Int(n)).pcm16().data })
                if n < 4096 { return }
            }
        }
        deinit { timer?.cancel() }
    }
}
