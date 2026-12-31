import AVFoundation
import Network
import os
import XCTest
@testable import OscSync

final class PhoneRoomTests: XCTestCase {
    func testInitialIdleSnapshotIsNotPermissionToSend() {
        let expected = HostState.Targets(speaker: false, pod: false)
        var first = HostState(["phase": "off", "targets": ["speaker": false, "pod": false],
                               "receivers": [], "canRoute": false])
        XCTAssertTrue(FileSource.awaitingStart(first, expected: expected, ready: false))
        XCTAssertFalse(FileSource.accepts(first, expected: expected, first: true))
        XCTAssertFalse(FileSource.awaitingStart(first, expected: expected, ready: true))
        XCTAssertFalse(FileSource.awaitingStart(first, expected: .init(), ready: false))
        first.phase = .connecting
        XCTAssertTrue(FileSource.awaitingStart(first, expected: expected, ready: false))
        first.phase = .waiting
        XCTAssertFalse(FileSource.awaitingStart(first, expected: expected, ready: false))
        first.phase = .on
        XCTAssertFalse(FileSource.awaitingStart(first, expected: expected, ready: false))
        XCTAssertFalse(FileSource.accepts(first, expected: expected, first: true))
    }

    func testSlowerSecondProbeCanConfirmButNotMoveTheFirstEstimate() {
        var clock = ReceiverClock()
        _ = clock.probe(1_000_000)
        XCTAssertTrue(clock.reply(1_000_000, 1_001_000, 1_001_000, 1_002_000))
        XCTAssertFalse(clock.reply(1_000_000, 1_001_000, 1_001_000, 1_040_000))
        XCTAssertEqual(clock.probes, 1)
        _ = clock.probe(1_250_000)
        XCTAssertFalse(clock.reply(1_250_000, 1_251_000, 1_251_000, 1_290_000))
        XCTAssertEqual(clock.probes, 2)
        XCTAssertEqual(clock.offset, 0)
    }

    func testOneSlowClockReplyDoesNotInterruptPlayback() throws {
        var clock = ReceiverClock()
        for origin: Int64 in [1_000_000, 1_250_000] {
            _ = clock.probe(origin)
            XCTAssertTrue(clock.reply(origin, origin + 1_000, origin + 1_000, origin + 2_000))
        }
        _ = clock.probe(3_000_000)
        XCTAssertFalse(clock.reply(3_000_000, 3_001_000, 3_001_000, 3_058_000))
        XCTAssertEqual(try XCTUnwrap(clock.offset), 0, accuracy: 100)
        XCTAssertTrue(clock.expire(6_100_000))
        XCTAssertNil(clock.offset)
        XCTAssertEqual(clock.probes, 0)
    }

    func testDesktopPacketIsDueOnceAtItsScheduledTime() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "homesound-desktop", withExtension: "json"))
        let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(packet["pcm"] as? String)))
        let stream = try XCTUnwrap(packet["stream"] as? Int64), frame = try XCTUnwrap(packet["frame"] as? Int64)
        let at = try XCTUnwrap(packet["at"] as? Int64)
        let audio = ReceiverAudio()
        audio.sync(2_000)
        XCTAssertTrue(audio.put(stream: stream, frame: frame, at: at, pcm: bytes, now: 4_000))
        var out = [Float](repeating: .nan, count: 96)
        audio.render(heard: 49_000_000, frames: 48, out: &out, rate: 48_000)
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
        audio.render(heard: 50_000_000, frames: 48, out: &out, rate: 48_000)
        XCTAssertEqual(out[0], 6000.0 / 32768)
        XCTAssertEqual(out[1], -5000.0 / 32768)
        audio.clear()
        audio.render(heard: 51_000_000, frames: 48, out: &out, rate: 48_000)
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
    }

    func testClockJumpAndDuplicateReplyNeedFreshSamples() {
        var c = ReceiverClock()
        for t: Int64 in [10_000, 110_000] {
            _ = c.probe(t)
            XCTAssertTrue(c.reply(t, t + 50, t + 50, t + 100))
            XCTAssertFalse(c.reply(t, t + 50, t + 50, t + 100))
        }
        XCTAssertEqual(c.probes, 2)
        _ = c.probe(210_000)
        XCTAssertFalse(c.reply(210_000, 250_050, 250_050, 210_100))
        XCTAssertNil(c.offset)
        XCTAssertEqual(c.probes, 0)
        _ = c.probe(310_000)
        XCTAssertTrue(c.reply(310_000, 350_050, 350_050, 310_100))
        XCTAssertEqual(c.probes, 1)
    }

    func testSpeakerNodeOfflineWithoutPlayingOrRecording() throws {
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let e = AVAudioEngine()
        try e.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 512)
        let node = PhoneAudioOut.source(fmt, latency: 0) { _, n, out in
            for i in 0..<n { out[2 * i] = 0.125; out[2 * i + 1] = -0.25 }
        }
        e.attach(node); e.connect(node, to: e.mainMixerNode, format: fmt)
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512))
        try e.start()
        defer { e.stop() }
        XCTAssertEqual(try e.renderOffline(512, to: b), .success)
        XCTAssertEqual(b.floatChannelData?[0][400], 0.125)
        XCTAssertEqual(b.floatChannelData?[1][400], -0.25)
    }

    func testFileInputAndTargetChecks() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3))
        b.frameLength = 3
        let s = try XCTUnwrap(b.floatChannelData?[0])
        s[0] = 0.5; s[1] = -1; s[2] = .nan
        XCTAssertEqual(FileSource.stereo(b), Data([0, 64, 0, 64, 0, 128, 0, 128, 0, 0, 0, 0]))
        let both = HostState.Targets()
        var state = HostState(["phase": "on", "targets": ["speaker": true, "pod": true], "receivers": [], "canRoute": true])
        XCTAssertTrue(FileSource.accepts(state, expected: both, first: true))
        state.targets?.speaker = false
        XCTAssertFalse(FileSource.accepts(state, expected: both, first: true))
        XCTAssertTrue(FileSource.accepts(state, expected: both, first: false))
        state.canRoute = false
        XCTAssertFalse(FileSource.accepts(state, expected: both, first: false))
    }
}

private final class MemorySpeaker: PhoneSink {
    let rate = 48_000.0
    var changed: () -> Void = {}
    private let lock = NSLock()
    private var callback: ((Int64, Int, UnsafeMutablePointer<Float>) -> Void)?
    private var started = false
    var running: Bool { lock.withLock { started } }
    func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {
        lock.withLock { callback = render; started = true }
    }
    func stop() { lock.withLock { started = false } }

    // Keep one in-flight render callback to check that queued sound was really discarded.
    func block(heardUS: Int64) -> [Float] {
        let cb = lock.withLock { callback }
        var out = [Float](repeating: .nan, count: 2048)
        cb?(heardUS * 1000, 1024, &out)
        return out
    }
}

/// Companion to SpeakerGroupTests.testMobileRoom and MobileRoomTest on the same Mac.
final class MobileRoomTests: XCTestCase {
    func testDesktopBroadcast() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HOMESOUND_GROUP_PORT"],
              let port = NWEndpoint.Port(raw), port.rawValue > 1024 else {
            throw XCTSkip("Requires the isolated Windows broadcast")
        }
        let memory = MemorySpeaker()
        let listener = PhoneReceiver(expectedHost: "homesound-test-room", speaker: { memory })
        defer { listener.stop() }
        listener.start(.hostPort(host: .ipv4(.loopback), port: port), name: "SinkA", id: UUID().uuidString)
        var matched = [0, 0, 0]
        func sample(_ index: Int) -> Bool {
            guard memory.running else { return false }
            let block = memory.block(heardUS: Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000))
            let l = block[0], r = block[1]
            if abs(l) > 0.04 && abs(r) > 0.04 {
                XCTAssertFalse(l < 0 && r > 0, "unselected channel reached the receiver")
                if (l > 0) == (index < 2) && (r > 0) == (index == 1) { matched[index] += 1 }
            }
            return matched[index] >= 20
        }
        try await waitFor("first Windows segment", seconds: 150) { sample(0) }
        XCTAssertGreaterThanOrEqual(listener.statistics.probes, 2)
        try await waitFor("individual deselection") { !memory.running }
        let off = listener.statistics.packets
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(memory.running)
        XCTAssertEqual(listener.statistics.packets, off)
        try await waitFor("individual reselection") { sample(1) }
        try await waitFor("stop before another source") { !memory.running }
        try await waitFor("Android through Windows", seconds: 18) { sample(2) }
        try await waitFor("final queue cleared") { !memory.running }
        let stats = listener.statistics
        XCTAssertEqual(stats.invalid, 0)
        print("HS08 ios matched \(matched) packets \(stats.packets) late \(stats.late) missing \(stats.missing) flush \(stats.flushes)")
    }

    // Reuse the Windows encoder trace verbatim. Its monotonic clock is replayed in memory.
    func testWindowsGroupTrace() throws {
        guard let path = ProcessInfo.processInfo.environment["HOMESOUND_TRACE"] else {
            throw XCTSkip("Requires the isolated desktop trace")
        }
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.count, 75)
        let tracks = (0..<3).map { _ in ReceiverAudio() }
        tracks.forEach { $0.sync(0) }
        var stream: Int64 = 0, lastDue: Int64 = 0, packets = 0
        for (n, line) in lines.enumerated() {
            let part = n / 25, index = n % 25
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [Any])
            XCTAssertEqual(row.count, 3)
            for (lane, value) in row.enumerated() {
                let track = tracks[lane]
                if lane == 1 && part == 1 {
                    XCTAssertTrue(value is NSNull)
                    XCTAssertEqual(track.queued, 0)
                    continue
                }
                let j = try XCTUnwrap(value as? [String: Any])
                var out = [Float](repeating: .nan, count: 96)
                if index == 24 {
                    XCTAssertEqual(j["flush"] as? Bool, true)
                    track.clear()
                    track.render(heard: (lastDue + 3000) * 1000, frames: 48, out: &out, rate: 48_000)
                    XCTAssertTrue(out.allSatisfy { $0 == 0 })
                    continue
                }
                let id = try XCTUnwrap(j["stream"] as? Int64)
                let at = try XCTUnwrap(j["at"] as? Int64)
                let frame = try XCTUnwrap(j["frame"] as? Int64)
                if lane == 0 {
                    if index == 0 { XCTAssertNotEqual(id, stream); stream = id }
                    lastDue = at
                }
                XCTAssertEqual(id, stream)
                XCTAssertEqual(at, lastDue)
                XCTAssertEqual(frame, Int64(index * 352))
                let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(j["pcm"] as? String)))
                XCTAssertTrue(track.put(stream: id, frame: frame, at: at, pcm: data, now: at - 50_000))
                track.render(heard: (at + 1000) * 1000, frames: 48, out: &out, rate: 48_000)
                let gain = Float((part == 1 ? -1 : 1) * (lane + 1)) / (4 * 32768)
                XCTAssertEqual(out[0], Float(12000 + index * 100) * gain)
                XCTAssertEqual(out[1], Float(-8000 - part * 1000) * gain)
                packets += 1
            }
        }
        XCTAssertEqual(packets, 192)
    }

    private struct Timeout: Error {}
    private func waitFor(_ label: String, seconds: Int = 12, _ condition: () -> Bool) async throws {
        let limit = ProcessInfo.processInfo.systemUptime + Double(seconds)
        while !condition() {
            if ProcessInfo.processInfo.systemUptime >= limit { XCTFail(label); throw Timeout() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testReceiveThenSend() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HOMESOUND_ROOM_PORT"],
              let port = NWEndpoint.Port(raw), port.rawValue > 1024 else {
            throw XCTSkip("Requires the desktop and Android test runners")
        }
        let dst = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        let root = "homesound-test-room"
        let id = UUID().uuidString
        let view = OSAllocatedUnfairLock<HostState?>(initialState: nil)
        let control = HubLink()
        control.onLine = { s in view.withLock { $0 = s } }
        control.open(dst, rate: 0, name: "ControlA", id: id)
        defer { control.close() }
        let disabled = HostState.Targets(speaker: false, pod: false)
        try await waitFor("isolated test host") {
            view.withLock { $0?.hostId == root && $0?.targets == disabled }
        }
        let memory = MemorySpeaker()
        let listener = PhoneReceiver(expectedHost: root, speaker: { memory })
        defer { listener.stop() }
        listener.start(dst, name: "SinkA", id: id)
        try await waitFor("receive from Android", seconds: 65) { memory.running }
        var matched = 0
        try await waitFor("stereo PCM, after another speaker disconnects") {
            let block = memory.block(heardUS: Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000))
            if stride(from: 0, to: block.count, by: 2).contains(where: {
                block[$0] > 0.04 && block[$0 + 1] < -0.02
            }) { matched += 1 }
            return matched >= 20
        }
        XCTAssertEqual(listener.statistics.invalid, 0)
        try await waitFor("first source stopped") {
            !memory.running && view.withLock { $0?.phase == .off && $0?.receivers?.filter(\.on).isEmpty == true }
        }
        let firstCount = listener.statistics.packets
        var replayed = 0
        try await waitFor("same source resumes the group") {
            guard memory.running && listener.statistics.packets >= firstCount + 20 else { return false }
            let block = memory.block(heardUS: Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000))
            if stride(from: 0, to: block.count, by: 2).contains(where: {
                block[$0] > 0.04 && block[$0 + 1] < -0.02
            }) { replayed += 1 }
            return replayed >= 20
        }
        try await waitFor("second stop clears the restored route") {
            !memory.running && view.withLock { $0?.phase == .off && $0?.receivers?.filter(\.on).isEmpty == true }
        }
        // Keep the idle interval visible to both other clients before taking over.
        try await Task.sleep(for: .milliseconds(600))
        let file = try sampleFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let ready = OSAllocatedUnfairLock(initialState: false)
        let source = FileSource(expectedHost: root) { event in
            if case .ready = event { ready.withLock { $0 = true } }
        }
        defer { source.stop() }
        source.start(file, to: dst, name: "SourceA", id: id, targets: disabled)
        try await waitFor("authorized file source") {
            ready.withLock { $0 } && view.withLock { $0?.phase == .on && $0?.canRoute == true }
        }
        let fresh = try XCTUnwrap(view.withLock { $0?.receivers })
        XCTAssertTrue(fresh.allSatisfy { !$0.on })
        for name in ["SinkB", "Desk"] {
            let key = try XCTUnwrap(fresh.first(where: { $0.name == name })?.id)
            control.command("receiver \(key) 1")
        }
        try await waitFor("only the two new outputs") {
            view.withLock { Set($0?.receivers?.filter(\.on).map(\.name) ?? []) == ["SinkB", "Desk"] }
        }
        let received = listener.statistics.packets
        source.play(true)
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(listener.statistics.packets, received)
        source.stop()
        try await waitFor("stopped file source") { view.withLock { $0?.phase == .off } }
        var fromDesktop = 0
        try await waitFor("both channels from Mac") {
            if !memory.running { return false }
            let block = memory.block(heardUS: Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000))
            if stride(from: 0, to: block.count, by: 2).contains(where: {
                block[$0] > 0.03 && block[$0 + 1] > 0.03
            }) { fromDesktop += 1 }
            return fromDesktop >= 20
        }
        XCTAssertNil(view.withLock { $0?.layoutEpoch })
        try await waitFor("Mac stopped and listener is silent") {
            !memory.running && view.withLock { $0?.phase == .off && $0?.receivers?.filter(\.on).isEmpty == true }
        }
    }

    private func sampleFile() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100))
        buf.frameLength = 44100
        buf.floatChannelData?[0].update(repeating: -0.375, count: 44100)
        buf.floatChannelData?[1].update(repeating: 0.25, count: 44100)
        let f = try AVAudioFile(forWriting: file, settings: fmt.settings)
        for _ in 0..<4 { try f.write(from: buf) }
        return file
    }

    func testDesktopInput() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HOMESOUND_INPUT_PORT"],
              let port = NWEndpoint.Port(raw), port.rawValue > 1024 else {
            throw XCTSkip("Requires the isolated Windows room")
        }
        let file = try sampleFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let ready = OSAllocatedUnfairLock(initialState: false)
        let source = FileSource(expectedHost: "homesound-test-room") { event in
            if case .ready(let s) = event { ready.withLock { $0 = s.receivers?.first?.on == true } }
        }
        defer { source.stop() }
        source.start(file, to: .hostPort(host: .ipv4(.loopback), port: port), name: "FileA",
                     id: UUID().uuidString, targets: .init(speaker: false, pod: false))
        try await waitFor("isolated desktop input") { ready.withLock { $0 } }
        source.play(true)
        try await Task.sleep(for: .seconds(2))
    }
}

extension ConnectionTests {
    func testReceiverLoopbackTimingFlushAndRenewedPermission() async throws {
        host.change { $0.receivers = []; $0.phase = "on" }
        try await connected()
        let sink = MemorySpeaker()
        let revoked = expectation(description: "discard the old registration")
        let listener = PhoneReceiver(expectedHost: host.id, speaker: { sink }, change: { status in
            if status == .ended(.refused) { revoked.fulfill() }
        })
        defer { listener.stop() }
        listener.start(seen(host).endpoint, name: "Test listener")
        await until("two independent probes") { listener.statistics.probes >= 2 }
        let registeredID = try XCTUnwrap(host.now.receivers?.first?.id)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "homesound-desktop", withExtension: "json"))
        var frame = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func send() -> Int64 {
            let at = Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000) + 250_000
            frame["at"] = at
            host.sendToListeners(frame)
            return at
        }
        _ = send()
        host.change { state in
            if let i = state.receivers?.firstIndex(where: { $0.id == registeredID }) { state.receivers?[i].on = true }
        }
        let due = send()
        // The desktop probe is a one-sample impulse. The TCP clock need not land on a
        // sample boundary. Follow it with a plateau to check gain at any fractional phase.
        let probe = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(frame["pcm"] as? String)))
        var steady = Data()
        for _ in 0..<ReceiverAudio.frames { steady.append(probe.prefix(4)) }
        var following = frame
        following["pcm"] = steady.base64EncodedString()
        following["frame"] = 704
        following["at"] = due + 7_982
        host.sendToListeners(following)
        await until("two selected packets") { sink.running && listener.statistics.packets == 2 }
        XCTAssertEqual(listener.statistics.packets, 2)
        XCTAssertTrue(sink.block(heardUS: due - 50_000).allSatisfy { $0 == 0 })
        let actual = sink.block(heardUS: due - 5_000)
        XCTAssertTrue(actual.contains(6000.0 / 32768))
        XCTAssertTrue(actual.contains(-5000.0 / 32768))
        XCTAssertGreaterThan(listener.statistics.rendered, 640)
        host.sendToListeners(["flush": true])
        await until("flush stopped output") { !sink.running && listener.statistics.flushes == 1 }
        let next = send()
        await until("queued after flush") { sink.running && listener.statistics.packets == 3 }
        host.sendToListeners(["phase": "waiting"])
        await fulfillment(of: [revoked], timeout: 3)
        XCTAssertFalse(sink.running)
        XCTAssertEqual(listener.statistics.probes, 0)
        XCTAssertTrue(sink.block(heardUS: next - 5_000).allSatisfy { $0 == 0 })
        XCTAssertFalse(host.commands.contains("off"))
    }

    func testReceiverWrongHostCannotListen() async throws {
        host.change { $0.receivers = [] }
        try await connected()
        let refused = expectation(description: "Second connection must reach the selected host")
        let listener = PhoneReceiver(expectedHost: "a-different-host", change: { status in
            if status == .ended(.refused) { refused.fulfill() }
        })
        defer { listener.stop() }
        listener.start(seen(host).endpoint, name: "Test listener")
        await fulfillment(of: [refused], timeout: 3)
        XCTAssertFalse(host.commands.contains("listen"))
        XCTAssertEqual(host.now.receivers?.count, 0)
    }

    func testReceiverFilePreviewNeedsPlayAndLiveIdentity() async throws {
        host.change {
            $0.targets = .init()
            $0.layoutEpoch = String(repeating: "a", count: 32)
            $0.receivers = [.init(id: "aa11bb22", name: "Desk", volume: 37),
                            .init(id: "cc33dd44", name: "Desk", volume: 46),
                            .init(id: "ee55ff66", name: "Desk", volume: 55)]
        }
        try await connected()
        await until("file source allowed") { self.remote.canUsePhone }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { remote.stopFile(); try? FileManager.default.removeItem(at: url) }
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4800))
        b.frameLength = 4800
        for i in 0..<2 { b.floatChannelData?[i].update(repeating: 0, count: 4800) }
        do { let f = try AVAudioFile(forWriting: url, settings: fmt.settings); try f.write(from: b) }
        remote.loadFile(url)
        await until("first file ready") { self.remote.fileMode == .paused && self.remote.receivers?.count == 3 }
        for id in ["aa11bb22", "cc33dd44", "ee55ff66"] {
            remote.selectReceiver(id, on: true)
            await until("host confirms speaker") {
                self.remote.receivers?.first(where: { $0.id == id })?.on == true && !self.remote.receiverPending(id)
            }
        }
        remote.stopFile(remember: true)
        await until("idle preview") { self.remote.filePreview.count == 3 }
        XCTAssertFalse(host.now.receivers!.contains(where: \.on))
        remote.removePreview("cc33dd44")
        host.change {
            $0.receivers?[0].volume = 12
            $0.receivers?[2] = .init(id: "ee00ff66", name: "Desk", volume: 55)
        }
        await until("only same live speaker") { self.remote.filePreview.map(\.id) == ["aa11bb22"] }
        XCTAssertEqual(remote.filePreview.first?.volume, 37)
        let prior = host.commands.count
        remote.loadFile(url)
        await until("next file ready") { self.remote.fileMode == .paused && self.remote.receivers?.count == 3 }
        XCTAssertFalse(host.now.receivers!.contains(where: \.on))
        XCTAssertFalse(host.commands.dropFirst(prior).contains { $0.hasPrefix("receiver ") })
        remote.playFile(true)
        await until("selected before playback") { self.remote.fileMode == .playing && self.host.now.receivers?.first?.on == true }
        XCTAssertEqual(host.now.receivers?.map(\.on), [true, false, false])
        XCTAssertEqual(host.now.receivers?.first?.volume, 37)
        XCTAssertEqual(host.commands.dropFirst(prior).filter { $0.hasPrefix("rvol ") || $0.hasPrefix("receiver ") },
                       ["rvol aa11bb22 37", "receiver aa11bb22 1"])
        remote.stopFile(remember: true)
        await until("second preview") { self.remote.filePreview.count == 1 }
        host.change { $0.layoutEpoch = String(repeating: "b", count: 32) }
        await until("host restart clears preview") { self.remote.filePreview.isEmpty }
        XCTAssertFalse(host.now.receivers!.contains(where: \.on))
    }

    func testPhoneFileAndThreeRemoteOutputs() async throws {
        host.change {
            $0.targets = .init()
            $0.receivers = [.init(id: "aa11bb22", name: "Laptop"), .init(id: "cc33dd44", name: "Extra")]
        }
        try await connected()
        await until("ready to add a phone") { self.remote.canUsePhone }
        remote.joinPhone()
        defer { remote.stopFile(); remote.leavePhone() }
        await until("registered without permission to send") {
            self.remote.phoneStatus == .ready && self.host.now.receivers?.count == 3
        }
        XCTAssertFalse(host.now.receivers?.contains { $0.on } == true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4800))
        b.frameLength = 4800
        for i in 0..<2 { b.floatChannelData?[i].update(repeating: 0, count: 4800) }
        b.floatChannelData?[0][100] = 0.25
        do { let f = try AVAudioFile(forWriting: url, settings: fmt.settings); try f.write(from: b) }
        remote.loadFile(url)
        await until("same device, file source and timed speaker") {
            self.remote.fileMode == .paused && self.host.now.receivers?.last?.on == true
        }
        XCTAssertTrue(host.lastSound.allSatisfy { $0 == 0 })
        remote.selectReceiver("aa11bb22", on: true)
        await until("laptop added") { self.host.now.receivers?.first?.on == true }
        remote.playFile(true)
        await until("file data on both main paths") {
            self.host.now.speakerBytes > 0 && self.host.now.podBytes > 0 && self.host.lastSound.contains(32)
        }
        XCTAssertFalse(host.now.receivers?[1].on == true)
        remote.leavePhone()
        await until("phone off, host and laptop remain on") {
            self.host.now.receivers?.count == 2 && self.host.now.receivers?.first?.on == true && self.host.now.phase == "on"
        }
        XCTAssertFalse(host.commands.contains("off"))
    }
}
