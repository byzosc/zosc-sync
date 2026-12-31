import CoreMedia
import Foundation

/// Sits between iOS and the connection while the phone's sound is being sent: converts it, and notices when there is nothing to hear.
final class SoundPump {
    /// Below this it counts as silence. About -66 dB.
    static let silence: Float = 0.0005

    private let converter = SoundConverter(), now: () -> TimeInterval, send: (Data) -> Void
    private let lock = NSLock()
    private var loudest: Float = 0, silent: TimeInterval = 0, cameAt: TimeInterval

    /// `send` gets 16-bit stereo sound at SoundConverter.rate
    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, send: @escaping (Data) -> Void) { self.now = now; self.send = send; cameAt = now() }

    /// Called on the thread iOS delivers sound on
    func take(_ sample: CMSampleBuffer) {
        guard let d = converter.convert(sample) else { return }
        lock.withLock { loudest = max(loudest, converter.peak); silent = converter.peak > Self.silence ? 0 : silent + Double(d.count / 4) / Double(SoundConverter.rate); cameAt = now() }
        send(d)
    }

    /// The loudest sample since the last call, how many seconds of silence have come in since there was something to hear, and for how long nothing has come in at all.
    /// The two are not the same: during a phone call iOS delivers nothing, and the music goes on afterwards
    func check() -> (peak: Float, silent: TimeInterval, nothing: TimeInterval) { lock.withLock { defer { loudest = 0 }; return (loudest, silent, now() - cameAt) } }
}
