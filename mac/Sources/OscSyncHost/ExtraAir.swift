import Foundation
import os

/// 每只附加 HomePod 独立连接。连接建立前的帧一律跳过，从最新的帧起算。
final class ExtraAir {
    private let queue = DispatchQueue(label: "oscsync.extra-air", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 8)
    private let status = OSAllocatedUnfairLock(initialState: (ready: false, cancelled: false))
    private var air: AirPlaySender?, expected: Int64?, level = -1
    private var failed: () -> Void = {}
    func open(_ pod: Pod, latency: Int, failed: @escaping () -> Void) {
        queue.async { [self] in
            self.failed = failed
            do {
                guard !status.withLock({ $0.cancelled }) else { return }
                let p = try pod.resolved()
                guard !status.withLock({ $0.cancelled }) else { return }
                let session = AirPlaySender(host: p.host, port: p.port, latency: latency)
                air = session
                session.dead = { [weak self] _ in self?.stop(error: true) }
                try session.connect()
                status.withLock { $0.ready = !$0.cancelled }
            } catch { stop(error: true) }
        }
    }
    func offer(_ block: SpeakerBlock, volume: Int) {
        guard status.withLock({ $0.ready }) else { return }
        guard slots.wait(timeout: .now()) == .success else { stop(error: true); return }
        queue.async { [self] in
            defer { slots.signal() }
            guard status.withLock({ $0.ready }), let air else { return }
            guard expected == nil || expected == block.frame,
                  Clock.nanos() - block.start < 100_000_000 else { stop(error: true); return }
            if expected == nil { air.begin(at: block.start, volume: Double(volume)) }
            else if level != volume { air.setVolume(Double(volume)) }
            level = volume
            guard status.withLock({ $0.ready }) else { return }
            air.sendFrames(block.pcm); expected = block.frame + Int64(AirPlaySender.frames)
        }
    }
    func cancel() { stop(error: false) }
    private func stop(error: Bool) {
        guard status.withLock({ s in
            guard !s.cancelled else { return false }
            s.cancelled = true; s.ready = false; return true
        }) else { return }
        queue.async { [self] in
            if error { failed() }
            air?.close(); air = nil
        }
    }
}
