import AVFoundation
import Network

/// Sends a user-picked, decodable file directly. Never loops system audio back into the stream.
/// The host is primed with silence so extra speakers can be selected before the first sample.
final class FileSource {
    enum Event { case ready(HostState), ended, failed }
    private let q = DispatchQueue(label: "oscsync.file", qos: .userInitiated)
    private let event: (Event) -> Void
    private var link: HubLink?, timer: DispatchSourceTimer?
    private var file: AVAudioFile?, buffer: AVAudioPCMBuffer?, scoped: URL?
    private var playing = false, ready = false, connected = false, closed = false, drainUntil: TimeInterval?
    private var last = 0.0, opened = 0.0, tail = 4.5
    private let expectedHost: String
    init(expectedHost: String, event: @escaping (Event) -> Void) {
        self.expectedHost = expectedHost
        self.event = event
    }

    func start(_ url: URL, to endpoint: NWEndpoint, name: String, id: String, targets: HostState.Targets) {
        q.async { [self] in
            guard !closed, link == nil, url.isFileURL else { finish(.failed); return }
            if url.startAccessingSecurityScopedResource() { scoped = url }
            do {
                let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                let format = f.processingFormat
                guard (1...2).contains(format.channelCount), f.length > 0,
                      let rate = Int(exactly: format.sampleRate), (8000...192000).contains(rate),
                      let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 100))
                else { finish(.failed); return }
                file = f; buffer = b
                let l = HubLink()
                link = l
                l.onLine = { [weak self] state in self?.q.async { [weak self] in self?.receive(state, targets) } }
                l.onClosed = { [weak self] _ in self?.q.async { [weak self] in self?.finish(.failed) } }
                opened = ProcessInfo.processInfo.systemUptime; last = opened
                l.open(endpoint, rate: rate, name: name, id: id)
                let t = DispatchSource.makeTimerSource(queue: q)
                t.schedule(deadline: .now(), repeating: Double(b.frameCapacity) / Double(rate), leeway: .milliseconds(1))
                t.setEventHandler { [weak self] in self?.tick() }
                timer = t; t.resume()
            } catch { finish(.failed) }
        }
    }

    static func accepts(_ s: HostState, expected: HostState.Targets, first: Bool) -> Bool {
        !s.bye && s.phase != .waiting && s.canRoute && s.receivers != nil &&
            s.targets != nil && (!first || s.targets == expected)
    }

    /// The desktop can send its idle snapshot before the new source owns the session.
    /// Waiting here must neither authorize routing nor enqueue a single audio packet.
    static func awaitingStart(_ s: HostState, expected: HostState.Targets, ready: Bool) -> Bool {
        !ready && !s.bye && s.error == nil && s.errorCode == nil &&
            (s.phase == .off || s.phase == .connecting) && s.targets == expected && s.receivers != nil
    }

    private func receive(_ s: HostState, _ expected: HostState.Targets) {
        guard !closed else { return }
        last = ProcessInfo.processInfo.systemUptime
        guard !expectedHost.isEmpty, s.hostId == expectedHost else { finish(.failed); return }
        if Self.awaitingStart(s, expected: expected, ready: ready) { return }
        guard Self.accepts(s, expected: expected, first: !ready) else { finish(.failed); return }
        if s.phase == .off { finish(.failed); return }
        connected = s.phase == .on
        guard connected else { return }
        if !ready { ready = true; event(.ready(s)) }
    }
    func play(_ on: Bool) { q.async { [self] in if ready { playing = on } } }
    func stop() { q.async { [self] in finish(.ended) } }

    static func stereo(_ input: AVAudioPCMBuffer) -> Data? {
        guard let channels = input.floatChannelData, !input.format.isInterleaved,
              (1...2).contains(input.format.channelCount) else { return nil }
        func sample(_ x: Float) -> Int16 {
            x.isFinite ? Int16(clamping: Int((max(-1, min(1, x)) * 32768).rounded())).littleEndian : 0
        }
        let right = channels[Int(input.format.channelCount) - 1]
        var result = Data(count: Int(input.frameLength) * 4)
        result.withUnsafeMutableBytes { bytes in
            let out = bytes.bindMemory(to: Int16.self)
            for i in 0..<Int(input.frameLength) {
                out[i * 2] = sample(channels[0][i]); out[i * 2 + 1] = sample(right[i])
            }
        }
        return result
    }
    private func tick() {
        guard let link, let file, let buffer, !closed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - last > 6 || (!ready && now - opened > 30) { finish(.failed); return }
        guard ready else { return }
        if let drainUntil, now > drainUntil { finish(.ended); return }
        if playing && connected && drainUntil == nil {
            do {
                try file.read(into: buffer, frameCount: buffer.frameCapacity)
                if buffer.frameLength > 0, let d = Self.stereo(buffer) { link.pcm(d); return }
                drainUntil = now + tail
            } catch { finish(.failed); return }
        }
        link.pcm(Data(count: Int(buffer.frameCapacity) * 4))
    }
    private func finish(_ reason: Event) {
        guard !closed else { return }
        closed = true; timer?.cancel(); timer = nil; link?.close(); link = nil
        file = nil; buffer = nil
        scoped?.stopAccessingSecurityScopedResource(); scoped = nil
        event(reason)
    }
    deinit { timer?.cancel(); link?.close(); scoped?.stopAccessingSecurityScopedResource() }
}
