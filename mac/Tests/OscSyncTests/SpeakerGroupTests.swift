import Foundation
import Network
import os
import XCTest
import OscSyncShared
@testable import OscSyncHost

final class SpeakerGroupTests: XCTestCase {
    /// Local-only Android control and reconnect test. The host has no audio devices.
    func testRemoteControlRoom() throws {
        guard let path = ProcessInfo.processInfo.environment["HOMESOUND_CONTROL_FILE"] else {
            throw XCTSkip("Needs the desktop control test client")
        }
        try withSilentRoom(path) { host in
            for target in [OutputTargets(speaker: false, pod: true), OutputTargets(speaker: true, pod: false),
                           OutputTargets(speaker: false, pod: false)] {
                until("desktop control " + target.command, 80) { host.sync.targets == target }
                guard host.sync.targets == target else { return }
                XCTAssertFalse(host.sync.wanted)
                XCTAssertTrue(host.sync.status.isEmpty || host.sync.status.phase == .off)
            }
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertFalse(host.sync.wanted)
        }
    }

    /// The same three-speaker burst as windows/test/test_group_drag.py.
    /// The companion verifies gains, acknowledgements, the stop and flush.
    func testGroupDragRoom() throws {
        guard let path = ProcessInfo.processInfo.environment["HOMESOUND_DRAG_FILE"] else {
            throw XCTSkip("Needs the isolated linked volume test client")
        }
        try withSilentRoom(path) { host in
            until("first registration", 12) { host.hub.count > 0 }
            until("all exit", 23) { host.hub.count == 0 }
            until("host stopped", 3) { self.rows(host.sync.group).isEmpty && !host.sync.wanted }
        }
    }

    /// A phone can stop while discovery is blocked or between retries. Neither
    /// path may hold the room until a timeout, or end a later stream with the same ID.
    func testSourceDepartureDuringDiscoveryAndRetry() throws {
        for block in [true, false] {
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            let returned = DispatchSemaphore(value: 0)
            let suite = "oscsync-departure-" + UUID().uuidString
            let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { settings.removePersistentDomain(forName: suite) }
            let host = MacHost(settings: settings, world: .init(
                outputs: { [] }, speaker: { _ in throw HostError("No device") },
                volume: { _ in nil }, setVolume: { _, _ in }, pods: { wait, _ in
                    if wait {
                        entered.signal()
                        if block { _ = release.wait(timeout: .now() + 6) }
                        returned.signal()
                    }
                    return []
                }, scan: {}, own: { throw HostError("No input") }), log: { _ in })
            host.sync.retryStep = 4
            let a = HubLink(), b = HubLink(), c = HubLink(), id = UUID().uuidString
            defer { release.signal(); a.close(); b.close(); c.close(); host.quit() }
            XCTAssertNil(host.sync.command("targets 0 1"))
            try host.hub.start(port: 0, loopback: true)
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(.init(rawValue: host.hub.bound)))
            a.open(endpoint, rate: 44100, name: "Phone", id: id)
            XCTAssertEqual(entered.wait(timeout: .now() + 3), .success)
            if !block { until("retry", 2) { host.sync.status.problem == .noPod } }
            XCTAssertEqual(host.sync.status.phase, .connecting)
            a.close()
            until("stopped before discovery or retry finished", 0.8) {
                !host.sync.wanted && host.sync.status.phase == .off && host.hub.count == 0
            }
            XCTAssertNil(host.sync.status.problem)
            XCTAssertNil(host.sync.command("targets 0 0"))
            b.open(endpoint, rate: 44100, name: "Phone", id: id)
            until("replay", 2) { host.sync.status.phase == .on }
            let firstEngine = try XCTUnwrap(host.sync.engine)
            release.signal()
            XCTAssertEqual(returned.wait(timeout: .now() + 2), .success)
            c.open(endpoint, rate: 44100, name: "Phone", id: id)
            until("same ID took over", 3) {
                host.sync.status.phase == .on && host.sync.engine !== firstEngine && host.hub.count == 1
            }
            XCTAssertTrue(host.sync.wanted)
            XCTAssertNil(host.sync.status.problem)
            c.close()
            until("last source left", 0.8) { !host.sync.wanted && host.hub.count == 0 }
        }
    }

    func testSourceReplayRoom() throws {
        guard let path = ProcessInfo.processInfo.environment["HOMESOUND_SOURCE_FILE"] else {
            throw XCTSkip("Needs the source and in-memory listeners")
        }
        let mode = ProcessInfo.processInfo.environment["HOMESOUND_MIXED_REPLAY"]
        let three = mode == "all" || mode == "remove" || mode == "replace"
        let mixed = mode == "both" || mode == "trim" || three
        XCTAssertTrue(mode == nil || mixed)
        try withSilentRoom(path) { host in
            for attempt in 1...2 {
                func selected() -> Bool {
                    let current = rows(host.sync.group)
                    let keepChosen = !(mode == "trim" && attempt == 2)
                    let keepThird = three && (attempt == 1 || mode == "all")
                    if mixed && !current.contains(where: {
                        $0["name"] as? String == "Guest" && $0["on"] as? Bool == true && $0["volume"] as? Int == 24
                    }) { return false }
                    return current.count == (mixed ? 3 : 2) && current.contains {
                        $0["name"] as? String == "Chosen" && $0["on"] as? Bool == keepChosen &&
                            (!keepChosen || $0["volume"] as? Int == 40)
                    } && current.contains {
                        $0["name"] as? String == (three ? "Third" : "Silent") && $0["on"] as? Bool == keepThird &&
                            (!keepThird || $0["volume"] as? Int == 60)
                    }
                }
                until("chosen registration \(attempt)", attempt == 1 ? 75 : 18) { selected() }
                guard selected() else { return }
                XCTAssertEqual(host.sync.targets, OutputTargets(speaker: false, pod: false))
                until("source stopped \(attempt)", 18) { host.sync.status.phase == .off }
                XCTAssertTrue(rows(host.sync.group).allSatisfy { $0["on"] as? Bool == false })
            }
            until("all listeners left", 8) { self.rows(host.sync.group).isEmpty }
            // The observer checks the final empty roster before closing its connection.
            until("observer received the empty roster", 8) { host.hub.count == 0 }
            XCTAssertFalse(host.sync.wanted)
        }
    }

    private func withSilentRoom(_ path: String, _ test: (MacHost) throws -> Void) throws {
        let suite = "osc-control-" + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set("homesound-test-room", forKey: "host.id")
        let host = MacHost(settings: settings, world: .init(outputs: { [] },
            speaker: { _ in throw HostError("No speaker") }, volume: { _ in nil },
            setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {},
            own: { throw HostError("No input") }), log: { _ in })
        defer { host.quit() }
        XCTAssertNil(host.sync.command("targets 0 0"))
        try host.hub.start(port: 0, loopback: true)
        try Data(String(host.hub.bound).utf8).write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        try test(host)
    }

    func testDesktopBroadcast() throws {
        guard let raw = ProcessInfo.processInfo.environment["HOMESOUND_GROUP_PORT"],
              let port = NWEndpoint.Port(raw), port.rawValue > 1024 else {
            throw XCTSkip("Requires the isolated Windows broadcast")
        }
        let matched = OSAllocatedUnfairLock(initialState: [0, 0, 0, 0])
        let receiver = MacReceiver(speaker: {
            FakeSpeaker { _, stereo in
                let l = stereo[0], r = stereo[1]
                guard abs(l) > 0.04, abs(r) > 0.04 else { return }
                let segment = l > 0 ? (r < 0 ? 0 : 2) : (r < 0 ? 3 : 1)
                matched.withLock { $0[segment] += 1 }
            }
        })
        defer { receiver.stop() }
        receiver.start(.hostPort(host: .ipv4(.loopback), port: port), name: "Desk", id: UUID().uuidString)
        until("desktop broadcast", 150) { matched.withLock { $0[0] >= 20 } }
        guard matched.withLock({ $0[0] >= 20 }) else { return }
        XCTAssertGreaterThanOrEqual(receiver.statistics.probes, 2)
        until("both remaining outputs", 10) { matched.withLock { $0[1] >= 20 } }
        until("three outputs again", 10) { matched.withLock { $0[2] >= 20 } }
        until("Android through Windows", 18) { matched.withLock { $0[3] >= 20 } }
        let prior = receiver.statistics.flushes
        until("last source has left", 12) { receiver.statistics.flushes > prior }
        let stats = receiver.statistics
        XCTAssertEqual(stats.invalid, 0)
        print("HS08 mac matched \(matched.withLock { $0 }) packets \(stats.packets) late \(stats.late) missing \(stats.missing) flush \(stats.flushes)")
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

    func testDesktopInput() throws {
        guard let raw = ProcessInfo.processInfo.environment["HOMESOUND_INPUT_PORT"],
              let port = NWEndpoint.Port(raw), port.rawValue > 1024 else {
            throw XCTSkip("Requires the isolated Windows room")
        }
        let connected = OSAllocatedUnfairLock(initialState: false)
        let source = HubLink()
        source.onLine = { state in
            connected.withLock {
                $0 = state.canRoute && state.hostId == "homesound-test-room" &&
                    state.targets == .init(speaker: false, pod: false) && state.receivers?.first?.on == true
            }
        }
        defer { source.close() }
        source.open(.hostPort(host: .ipv4(.loopback), port: port), rate: 44100,
                    name: "DeskC", id: UUID().uuidString)
        until("isolated desktop input", 10) { connected.withLock { $0 } }
        guard connected.withLock({ $0 }) else { return }
        let pcm = (0..<882).map { Int16($0 % 2 == 0 ? 8000 : -6000).littleEndian }
        let chunk = pcm.withUnsafeBytes { Data($0) }
        for _ in 0..<180 { source.pcm(chunk); Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(connected.withLock { $0 })
    }

    /// Opt-in interop with the iOS simulator and the Android JVM test. All three
    /// processes run on the same Mac, with no discovery, capture or physical output.
    func testMobileRoom() throws {
        guard let path = ProcessInfo.processInfo.environment["HOMESOUND_ROOM_FILE"] else {
            throw XCTSkip("Requires both phone test runners")
        }
        let suite = "homesound-test-" + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set("homesound-test-room", forKey: "host.id")
        let host = MacHost(settings: settings, world: .init(
            outputs: { [] }, speaker: { _ in throw HostError("No speaker") },
            volume: { _ in 30 }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {},
            own: { throw HostError("No input") }), log: { _ in })
        defer { host.quit() }
        XCTAssertNil(host.sync.command("targets 0 0"))
        try host.hub.start(port: 0, loopback: true)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(.init(rawValue: host.hub.bound)))
        func listener() -> MacReceiver {
            let r = MacReceiver(speaker: { FakeSpeaker { _, _ in } })
            r.start(endpoint, name: "Desk", id: UUID().uuidString)
            return r
        }
        func desk() -> [String: Any]? {
            rows(host.sync.group).first { $0["name"] as? String == "Desk" }
        }
        let first = listener()
        defer { first.stop() }
        until("first registration") { desk() != nil }
        let key = try XCTUnwrap(desk()?["id"] as? String)
        try Data(String(host.hub.bound).utf8).write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        until("Android source and two selected outputs", 180) { first.statistics.firstDueUS != nil }
        guard first.statistics.firstDueUS != nil else { return }
        XCTAssertEqual(first.statistics.invalid, 0)
        XCTAssertEqual(rows(host.sync.group).filter { $0["on"] as? Bool == true }.count, 2)
        first.stop()
        until("remove one registration") { desk() == nil }
        let replacement = listener()
        defer { replacement.stop() }
        until("same name, different registration") { desk() != nil }
        XCTAssertNotEqual(try XCTUnwrap(desk()?["id"] as? String), key)
        XCTAssertEqual(desk()?["on"] as? Bool, false)
        until("Android disconnects and clears the selection", 20) { host.sync.status.phase == .off }
        XCTAssertEqual(replacement.statistics.packets, 0)
        XCTAssertTrue(rows(host.sync.group).allSatisfy { $0["on"] as? Bool == false })
        let sink = try XCTUnwrap(rows(host.sync.group).first { $0["name"] as? String == "SinkA" }?["id"] as? String)
        // Both controllers need to observe idle before the user starts again.
        // Their half-second status timers do not run in lockstep.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertNil(host.sync.group.change("rvol \(sink) 12", from: nil))
        until("confirmed Android resume restores the old level", 12) {
            self.rows(host.sync.group).contains {
                $0["id"] as? String == sink && $0["volume"] as? Int == 40 && $0["on"] as? Bool == true
            }
        }
        XCTAssertEqual(desk()?["on"] as? Bool, false)
        until("end of confirmed replay", 12) { host.sync.status.phase == .off }
        XCTAssertEqual(replacement.statistics.packets, 0)
        until("iOS source selects fresh outputs", 25) { replacement.statistics.firstDueUS != nil }
        XCTAssertEqual(replacement.statistics.invalid, 0)
        until("iOS disconnects and clears the selection", 15) { host.sync.status.phase == .off }
        XCTAssertTrue(rows(host.sync.group).allSatisfy { $0["on"] as? Bool == false })
        Thread.sleep(forTimeInterval: 1)

        let mac = HubLink()
        defer { mac.close() }
        let owner = OSAllocatedUnfairLock(initialState: false)
        mac.onLine = { state in owner.withLock { $0 = state.phase == .on && state.canRoute } }
        mac.open(endpoint, rate: 44100, name: "DeskC", id: UUID().uuidString)
        until("Mac takes over") { owner.withLock { $0 } }
        let devices = rows(host.sync.group)
        XCTAssertTrue(devices.allSatisfy { $0["on"] as? Bool == false })
        for name in ["SinkA", "SinkB"] {
            let id = try XCTUnwrap(devices.first { $0["name"] as? String == name }?["id"] as? String)
            mac.command("receiver \(id) 1")
        }
        until("two mobile listeners") {
            self.rows(host.sync.group).filter { $0["on"] as? Bool == true }.count == 2
        }
        let desktopBefore = replacement.statistics.packets
        let samples = [Int16](repeating: 9000, count: 882)
        let bytes = samples.withUnsafeBytes { Data($0) }
        for _ in 0..<300 { mac.pcm(bytes); Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(replacement.statistics.packets, desktopBefore)
        mac.close()
        until("Mac disconnects") { host.sync.status.phase == .off }
        XCTAssertTrue(rows(host.sync.group).allSatisfy { $0["on"] as? Bool == false })
        // An idle host still has to report the last state to its controllers.
        // Each peer leaves only after its own connection has seen that state.
        until("both clients acknowledged the stop", 15) {
            self.rows(host.sync.group).allSatisfy { $0["name"] as? String == "Desk" }
        }
    }

    private func peer(_ id: String = UUID().uuidString, rate: Int = 0) -> NetSource {
        NetSource(Greeting(rate: rate, id: id, name: "Device"))
    }

    private func rows(_ group: SpeakerGroup) -> [[String: Any]] {
        group.fields(for: nil)["receivers"] as! [[String: Any]]
    }

    func testRecallAfterRestartNeedsBothPermissionsAndExplicitConfirmation() throws {
        let suite = "test-room-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let owner = peer(rate: 44100), sink = peer(), second = peer()
        prefs.set([owner.id: "a", sink.id: "b", second.id: "c"], forKey: "host.trust")
        let mixer = Engine(source: owner, speaker: nil, host: nil, port: 0, latency: 11025)
        let first = SpeakerGroup(settings: prefs)
        first.begin(owner)
        first.attach(mixer)
        for device in [sink, second] {
            XCTAssertNil(first.listen(device) { _ in })
            let id = try XCTUnwrap(first.fields(for: device)["listener"] as? String)
            XCTAssertNil(first.change("rvol \(id) 37", from: owner))
            XCTAssertNil(first.change("receiver \(id) 1", from: owner))
        }
        first.end(clear: true)
        let restarted = SpeakerGroup(settings: prefs)
        restarted.begin(nil)
        restarted.attach(mixer)
        let again = peer(sink.id), replacement = peer()
        XCTAssertNil(restarted.listen(replacement) { _ in })
        XCTAssertNil(restarted.listen(again) { _ in })
        XCTAssertTrue(restarted.available.isEmpty)
        restarted.begin(owner)
        XCTAssertNil(restarted.listen(second) { _ in })
        let offered = restarted.available
        XCTAssertEqual(offered.map(\.level), [37, 37])
        XCTAssertFalse(rows(restarted).contains { $0["on"] as? Bool == true })
        let duplicate = peer(sink.id)
        XCTAssertNil(restarted.listen(duplicate) { _ in })
        XCTAssertEqual(restarted.available.count, 1)
        restarted.leave(duplicate)
        restarted.leave(again)
        XCTAssertNil(restarted.listen(sink) { _ in })
        XCTAssertEqual(restarted.confirm(offered), 1)
        let key = try XCTUnwrap(restarted.fields(for: second)["listener"] as? String)
        XCTAssertEqual(rows(restarted).first { $0["id"] as? String == key }?["volume"] as? Int, 37)
        XCTAssertNil(restarted.change("receiver \(key) 0", from: owner))
        XCTAssertEqual(restarted.available.count, 1)
        let stale = restarted.available
        restarted.attach(mixer)
        XCTAssertEqual(restarted.confirm(stale), 0)
        prefs.set([owner.id: "a"], forKey: "host.trust")
        XCTAssertTrue(restarted.available.isEmpty)
        restarted.forget(owner.id)
        XCTAssertEqual(prefs.dictionary(forKey: "host.roomLevels")?.count, 0)
    }

    func testGroupPreviewBoundToOneSourceAndHostLifetime() throws {
        let group = SpeakerGroup(), source = peer(rate: 48000)
        let control = peer(source.id), listener = peer(source.id)
        group.begin(source)
        XCTAssertNil(group.listen(listener) { _ in })
        let first = try XCTUnwrap(group.fields(for: source)["layoutEpoch"] as? String)
        XCTAssertEqual(first.count, 32)
        XCTAssertNil(group.fields(for: listener)["layoutEpoch"])
        XCTAssertNil(group.fields(for: peer())["layoutEpoch"])
        XCTAssertNil(group.fields(for: nil)["layoutEpoch"])
        group.end(clear: true)
        XCTAssertEqual(group.fields(for: control)["layoutEpoch"] as? String, first)
        XCTAssertEqual(group.fields(for: control)["canRoute"] as? Bool, false)
        group.begin(peer(source.id, rate: 48000))
        XCTAssertEqual(group.fields(for: control)["layoutEpoch"] as? String, first)
        group.forget(source.id)
        XCTAssertNil(group.fields(for: control)["layoutEpoch"])
        group.begin(source)
        XCTAssertNotEqual(group.fields(for: control)["layoutEpoch"] as? String, first)
        group.begin(peer(rate: 48000))
        XCTAssertNil(group.fields(for: control)["layoutEpoch"])
        group.begin(source)
        group.begin(nil)
        XCTAssertNil(group.fields(for: control)["layoutEpoch"])
    }

    func testAccessReconnectAndStop() throws {
        let group = SpeakerGroup(), source = peer(rate: 48000), stranger = peer()
        let control = peer(source.id), listener = peer(source.id)
        XCTAssertNil(group.listen(listener) { _ in })
        XCTAssertNil(group.listen(listener) { _ in })
        XCTAssertEqual(rows(group).count, 1)
        let id = try XCTUnwrap(group.fields(for: listener)["listener"] as? String)
        let choose = "receiver \(id) 1"
        XCTAssertEqual(group.change(choose, from: control)?.code, "not_allowed")
        group.begin(source)
        for guest in [listener, stranger] {
            XCTAssertEqual(group.fields(for: guest)["canRoute"] as? Bool, false)
            XCTAssertEqual(group.change(choose, from: guest)?.code, "not_allowed")
        }
        XCTAssertEqual(group.listen(source) { _ in }?.code, "not_allowed")
        XCTAssertNil(group.change(choose, from: source))
        XCTAssertNil(group.change("rvol \(id) 37", from: control))
        XCTAssertEqual(group.change("rvol \(id) 101", from: control)?.code, "bad_value")
        XCTAssertEqual(group.change("receiver \(id) 2", from: control)?.code, "bad_value")
        XCTAssertEqual(rows(group).first?["volume"] as? Int, 37)
        group.end(clear: false)
        XCTAssertEqual(rows(group).first?["on"] as? Bool, true)
        group.end(clear: true)
        XCTAssertEqual(rows(group).first?["on"] as? Bool, false)
        XCTAssertEqual(group.change(choose, from: control)?.code, "not_allowed")
        group.leave(listener)
        XCTAssertNil(group.listen(listener) { _ in })
        XCTAssertEqual(group.change(choose, from: nil)?.code, "not_found")
        XCTAssertNotEqual(rows(group).first?["id"] as? String, id)
    }

    func testAdditionalPodsDeduplicateAndPromoteWithoutDialing() throws {
        let group = SpeakerGroup(), a = Pod(name: "A", host: "example.invalid", port: 1)
        let b = Pod(name: "B", host: "example.invalid", port: 2)
        let c = Pod(name: "C", host: "example.invalid", port: 3)
        var changes = 0
        group.refreshPanels = { changes += 1 }
        group.discover([a, b, b, c], primary: a)
        // Reading state also calls discover. An unchanged list must not
        // schedule another report on every read.
        group.discover([a, b, c], primary: a)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(rows(group).compactMap { $0["name"] as? String }, ["B", "C"])
        let id = try XCTUnwrap(rows(group).first?["id"] as? String)
        XCTAssertNil(group.change("receiver \(id) 1", from: nil))
        group.discover([c, b, a], primary: a)
        XCTAssertEqual(rows(group).last?["on"] as? Bool, true)
        group.discover([c, b, a], primary: b)
        XCTAssertEqual(changes, 3)
        XCTAssertEqual(rows(group).compactMap { $0["name"] as? String }, ["C", "A"])
        XCTAssertTrue(rows(group).allSatisfy { $0["on"] as? Bool == false })
        XCTAssertEqual(group.change("receiver \(id) 1", from: nil)?.code, "not_found")
    }

    func testShortClipReadStopsAtSnapshot() {
        let ring = Ring(), reference = Ring()
        for _ in 0..<64 { ring.add(-1, 1) }
        ring.commit()
        let start = ring.written
        for _ in 0..<882 { ring.add(0.5, -0.25); reference.add(0.5, -0.25) }
        ring.commit()
        reference.commit()
        let end = ring.written
        for _ in 0..<64 { ring.add(-1, 1) }
        ring.commit()
        for i in 0..<(64 * 4) {
            let p = Double(end - 32) + Double(i) / 4
            let x = ring.at(p, end, since: start, final: true)
            let y = reference.at(p - Double(start), reference.written, since: 0, final: true)
            XCTAssertEqual(x.0, y.0)
            XCTAssertEqual(x.1, y.1)
            if p >= Double(end) {
                XCTAssertEqual(x.0, 0)
                XCTAssertEqual(x.1, 0)
            }
        }
        XCTAssertTrue(ring.at(Double(end - 1), end, since: start, final: true).0 > 0.4)
        XCTAssertEqual(ring.at(Double(end - 1), end, since: start).0, 0)
        XCTAssertTrue(ring.at(Double(end), ring.written, since: end).0 < -0.8)
    }

    func testNetworkInputStartsWithoutPriorHistory() {
        let reused = Ring(), clean = Ring()
        for _ in 0..<64 { reused.add(-1, 1) }
        reused.commit()
        let start = reused.written
        for _ in 0..<400 {
            reused.add(0.5, -0.25)
            clean.add(0.5, -0.25)
        }
        reused.commit()
        clean.commit()
        let n = reused.written, m = clean.written
        XCTAssertEqual(reused.at(Double(start - 1), n, since: start).0, 0)
        XCTAssertTrue(reused.at(Double(start - 1), n).0 < -0.5)
        XCTAssertEqual(clean.at(0, m).0, 0)
        XCTAssertTrue(clean.at(0, m, since: 0).0 > 0.4)
        for i in 0..<(352 * 4) {
            let p = Double(i) / 4
            let x = reused.at(Double(start) + p, n, since: start)
            let y = clean.at(p, m, since: 0)
            XCTAssertEqual(x.0, y.0)
            XCTAssertEqual(x.1, y.1)
        }

        // A block must include enough input for the last interpolation window.
        for rate in [8000, 44100, 48000, 96000, 192000] {
            let step = Double(rate) / 44100 * 1.001
            let limit = Int64(Ring.requiredInput(frames: 352, maxStep: step).rounded(.up))
            let ring = Ring()
            for _ in 0..<limit { ring.add(0.5, -0.25) }
            ring.commit()
            for i in 0..<352 {
                let pair = ring.at(Double(i) * step, limit, since: 0)
                XCTAssertTrue(pair.0 > 0.4 && pair.1 < -0.2)
            }
            XCTAssertEqual(ring.at(351 * step, limit - 2, since: 0).0, 0)
        }
    }

    func testPerSpeakerGainAndClock() throws {
        var pcm = [Int16](repeating: 0, count: 704)
        pcm[0] = 24000; pcm[1] = -20000
        let packet = SpeakerBlock(frame: 352, start: 0, heard: 12345678990, latency: 22050, pcm: pcm)
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: packet.line(stream: 9, volume: 25)) as? [String: Any])
        XCTAssertEqual(j["at"] as? Int, 12345678)
        XCTAssertEqual(j["frame"] as? Int, 352)
        let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(j["pcm"] as? String)))
        XCTAssertEqual(data.count, 1408)
        XCTAssertEqual(data.withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }, 6000)
        XCTAssertEqual(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: Int16.self) }, -5000)
    }

    // 可在两台电脑上交换真实编码器写出的测试帧。只喂内存渲染器，不启动音箱。
    func testHomesoundDesktopPacket() throws {
        let env = ProcessInfo.processInfo.environment
        var pcm = [Int16](repeating: 0, count: 704)
        pcm[0] = 24000
        pcm[1] = -20000
        let local = SpeakerBlock(frame: 352, start: 0, heard: 52_000_000, latency: 22050, pcm: pcm)
            .line(stream: 9, volume: 25)
        if let path = env["HOMESOUND_MAC_PACKET"] {
            try local.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        let data = try env["HOMESOUND_WINDOWS_PACKET"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) } ?? local
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let stream = try XCTUnwrap(j["stream"] as? Int64), frame = try XCTUnwrap(j["frame"] as? Int64)
        let at = try XCTUnwrap(j["at"] as? Int64), bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(j["pcm"] as? String)))
        XCTAssertEqual(stream, 9)
        XCTAssertEqual(frame, 352)
        XCTAssertEqual(at, 52_000)
        let audio = ReceiverAudio()
        audio.sync(2_000)
        XCTAssertTrue(audio.put(stream: stream, frame: frame, at: at, pcm: bytes, now: 4_000))
        var out = [Float](repeating: .nan, count: 96)
        audio.render(heard: 49_000_000, frames: 48, out: &out, rate: 48_000)
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
        audio.render(heard: 50_000_000, frames: 4, out: &out, rate: 48_000)
        XCTAssertEqual(out[0], 6000.0 / 32768)
        XCTAssertEqual(out[1], -5000.0 / 32768)
    }

    func testTwoListenersFromPhoneWhenMainOutputsAreOff() throws {
        let suite = "oscsync-route-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = MacHost(settings: defaults, world: .init(
            outputs: { [] }, speaker: { _ in throw HostError("No device") },
            volume: { _ in 30 }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {},
            own: { throw HostError("No input") }), log: { _ in })
        XCTAssertNil(host.sync.command("targets 0 0"))
        try host.hub.start(port: 0, loopback: true)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: host.hub.bound)!)
        let src = HubLink(), id = UUID().uuidString
        let route = OSAllocatedUnfairLock(initialState: false)
        src.onLine = { s in route.withLock { $0 = s.canRoute } }
        let a = MacReceiver(speaker: { FakeSpeaker { _, _ in } })
        let b = MacReceiver(speaker: { FakeSpeaker { _, _ in } })
        defer { src.close(); a.stop(); b.stop(); host.quit() }
        a.start(endpoint, name: "A", id: id)
        b.start(endpoint, name: "B", id: UUID().uuidString)
        until("two silent listeners") { self.rows(host.sync.group).count == 2 }
        src.open(endpoint, rate: 44100, name: "Source", id: id)
        until("authorized") { route.withLock { $0 } }
        let keys = rows(host.sync.group).compactMap { $0["id"] as? String }
        XCTAssertEqual(keys.count, 2)
        for key in keys { src.command("receiver \(key) 1") }
        let audio = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        let silent = Data(repeating: 0, count: 352 * 4)
        audio.schedule(deadline: .now(), repeating: .milliseconds(8))
        audio.setEventHandler { src.pcm(silent) }; audio.resume()
        defer { audio.cancel() }
        until("both rendering", 6) { a.statistics.rendered > 0 && b.statistics.rendered > 0 }
        XCTAssertEqual(a.statistics.invalid + b.statistics.invalid, 0)
        let first = try XCTUnwrap(self.rows(host.sync.group).first { $0["name"] as? String == "A" }?["id"] as? String)
        src.command("receiver \(first) 0")
        until("one flush") { a.statistics.flushes > 0 }
        let count = b.statistics.packets
        until("remaining output") { b.statistics.packets > count + 10 }
        host.sync.mute = true
        until("mute flushes all") { b.statistics.flushes > 0 }
        host.sync.mute = false
        let before = b.statistics.packets
        until("resume") { b.statistics.packets > before + 5 }
        src.close()
        until("end clears choices") {
            host.sync.status.phase == .off && self.rows(host.sync.group).allSatisfy { $0["on"] as? Bool == false }
        }
    }
}
