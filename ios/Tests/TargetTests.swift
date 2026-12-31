import XCTest
@testable import OscSync

final class TargetTests: XCTestCase {
    func testOnlyTwoBooleansAdvertiseTargets() throws {
        XCTAssertNil(HostState().targets)
        XCTAssertEqual(HostState.Targets(), .init(speaker: true, pod: true))
        let invalid: [Any] = [NSNull(), [], ["speaker": true], ["pod": false],
                              ["speaker": 0, "pod": 1], ["speaker": "0", "pod": true], ["speaker": false, "pod": NSNull()]]
        for pair in invalid {
            let data = try JSONSerialization.data(withJSONObject: ["targets": pair])
            let s = try XCTUnwrap(HostState(line: data))
            XCTAssertNil(s.targets)
        }
        for phase in ["off", "connecting", "on"] {
            let data = try JSONSerialization.data(withJSONObject: ["phase": phase, "err": 0.1, "targets": ["speaker": false, "pod": true]])
            var s = try XCTUnwrap(HostState(line: data))
            XCTAssertEqual(s.targets, .init(speaker: false, pod: true))
            XCTAssertNil(s.err)
            s.expect("targets 1 1")
            XCTAssertTrue(s.targetsPending)
            XCTAssertEqual(s.targets?.speaker, false)
            XCTAssertFalse(LastSeen(s, on: .init(name: "A"), inSync: true).inSync)
        }
    }
}

extension ConnectionTests {
    func testTargetsConfirmedBeforeStarting() async throws {
        host.change { $0.targets = .init() }
        try await connected()
        let podOnly = HostState.Targets(speaker: false, pod: true)
        host.mute = true
        remote.selectTargets(podOnly)
        XCTAssertTrue(remote.startBlocked)
        remote.send("on")
        remote.again()
        await until("applied but not acknowledged") { self.host.now.targets?.speaker == false && self.remote.state?.targetsPending == true }
        XCTAssertEqual(remote.state?.targets, .init())
        XCTAssertEqual(SharedStore.outputCheck?.pending, true)
        XCTAssertEqual(host.commands, ["targets 0 1"])
        XCTAssertEqual(host.now.phase, "off")
        host.mute = false; host.change { _ in }
        await until("pod only confirmed") { !self.remote.startBlocked && self.remote.state?.targets == podOnly }
        XCTAssertEqual(SharedStore.outputCheck?.accepts(podOnly), true)
        remote.selectTargets(podOnly)
        remote.send("on")
        await until("started with just the pod") { self.remote.state?.phase == .on }
        XCTAssertEqual(host.now.startedWith, .init(speaker: false, pod: true))
        XCTAssertEqual(host.commands, ["targets 0 1", "on"])
        XCTAssertFalse(remote.inSync)
        XCTAssertEqual(remote.state?.outputTitle, String(localized: "HomePod only"))
        await stay("no wait for the unused speaker", for: 1.4) { !self.remote.slow && self.remote.mood == .apart }
        remote.send("off")
        await until("off") { self.remote.state?.phase == .off && self.host.now.phase == "off" }
        host.cut()
        await until("reconnected") { self.host.clients.count >= 2 && !self.remote.stale }
        XCTAssertEqual(remote.state?.targets, podOnly)
        XCTAssertEqual(host.commands, ["targets 0 1", "on", "off"])
    }

    func testTargetsSwitchWhileLiveAndKeepOtherSettings() async throws {
        host.change {
            $0.phase = "on"; $0.targets = .init(); $0.simulatedSource = true
            $0.receivers = [.init(id: "bbbb1234", name: "B", on: true, volume: 37)]
            $0.muted = true
        }
        try await connected()
        await until("in sync") { self.remote.inSync }
        remote.selectTargets(.init(speaker: true, pod: false))
        await until("computer and the selected receiver") { self.remote.state?.outputTitle == String(localized: "Computer and other speakers") }
        XCTAssertFalse(remote.inSync)
        XCTAssertEqual(remote.disc.state, .off)
        XCTAssertFalse(LastSeen.load().inSync)
        remote.send("podvol 51")
        remote.selectTargets(.init(speaker: false, pod: false))
        await until("additional speakers only") { self.remote.state?.outputTitle == String(localized: "Additional speakers") }
        remote.send("speaker 63")
        XCTAssertEqual(remote.receivers?.first?.on, true)
        XCTAssertEqual(remote.receivers?.first?.volume, 37)
        host.change { $0.receivers?[0].on = false }
        await until("session stays open without speakers") { self.remote.state?.outputTitle == String(localized: "No speakers selected") }
        XCTAssertEqual(remote.state?.phase, .on)
        XCTAssertTrue(remote.muted)
        XCTAssertTrue(remote.linked)
        XCTAssertEqual(host.now.output, "a1")
        XCTAssertEqual(host.now.pod1, "p1")
        XCTAssertEqual([host.now.speaker, host.now.pod], [25, 30])
        remote.selectTargets(.init())
        await until("back in sync") { self.remote.inSync }
        XCTAssertEqual(host.commands, ["targets 1 0", "targets 0 0", "targets 1 1"])
        XCTAssertEqual(host.clients.count, 1)
    }

    func testTargetsRefusalCannotStartTheOldPair() async throws {
        host.change { $0.targets = .init() }
        try await connected()
        host.refuseNext = true
        remote.selectTargets(.init(speaker: false, pod: true))
        await until("refused") { self.remote.checkTargets && self.remote.notice != nil }
        XCTAssertEqual(remote.state?.targets, .init())
        remote.send("on")
        await stay("no fallback", for: 0.3) { self.host.commands == ["targets 0 1"] && self.host.now.phase == "off" }
        remote.selectTargets(.init(speaker: false, pod: true))
        await until("retry confirmed") { !self.remote.startBlocked && self.remote.state?.targets?.speaker == false }
        XCTAssertEqual(host.commands, ["targets 0 1", "targets 0 1"])
    }

    func testTargetsHostRestartCannotEnableAnExcludedSpeakerSilently() async throws {
        host.change { $0.targets = .init(speaker: false, pod: true) }
        try await connected()
        host.cut()
        host.change { $0.targets = .init() }
        await until("the host came back with both checked") {
            self.host.clients.count >= 2 && !self.remote.stale && self.remote.state?.targets?.both == true
        }
        XCTAssertTrue(remote.checkTargets)
        remote.send("on")
        await stay("neither restore nor start automatically", for: 0.3) { self.host.commands.isEmpty }
        remote.selectTargets(.init(speaker: false, pod: true))
        await until("only the pod is confirmed again") { !self.remote.startBlocked && self.remote.state?.targets?.speaker == false }
        remote.send("on")
        await until("started on the requested output") { self.host.now.startedWith == .init(speaker: false, pod: true) }
        XCTAssertEqual(host.commands, ["targets 0 1", "on"])
    }

    func testTargetsCannotChangeDuringAlignmentOrOnLegacyHosts() async throws {
        try await connected()
        XCTAssertNil(remote.state?.targets)
        remote.selectTargets(.init(speaker: false, pod: true))
        remote.send("targets 0 1")
        host.change { $0.targets = .init(); $0.calibration = "running" }
        await until("alignment running") { self.remote.state?.calibration == "running" }
        XCTAssertFalse(remote.canChangeTargets)
        remote.selectTargets(.init(speaker: true, pod: false))
        host.change { $0.calibration = nil; $0.targets?.speaker = false }
        await until("only the pod") { self.remote.state?.targets?.speaker == false }
        remote.send("calibrate")
        host.old = true; host.change { _ in }
        await until("legacy state") { self.remote.state?.targets == nil }
        XCTAssertNil(SharedStore.outputCheck)
        remote.selectTargets(.init())
        await stay("no unsupported commands", for: 0.3) { self.host.commands.isEmpty }
    }

    func testTargetsFirstAudioAndLiveChanges() async throws {
        host.change { $0.targets = .init() }
        try host.start()
        search.see([seen(host)]); open()
        await until("control connected") { !self.remote.stale && self.remote.state?.targets != nil }
        remote.selectTargets(.init(speaker: false, pod: true))
        await until("selection settled before broadcast") { self.remote.state?.targets?.speaker == false && !self.remote.startBlocked }
        let sender = SoundSender(computer: try XCTUnwrap(SharedStore.computer), name: "Sender", report: { _ in }, finished: { _ in })
        sender.start()
        defer { sender.stop() }
        await until("sender online") { self.host.now.phase == "on" && self.remote.state?.source == "Sender" }
        let silent = Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 1024) { _, _ in 0 }
        sender.take(silent)
        await until("pod gets the first block") { self.host.now.podBytes == 4096 }
        XCTAssertEqual(host.now.startedWith, .init(speaker: false, pod: true))
        XCTAssertEqual(host.now.speakerBytes, 0)
        remote.selectTargets(.init(speaker: false, pod: false))
        await until("no primary outputs") { self.remote.state?.noPrimary == true }
        sender.take(silent)
        await until("host still receives samples") { self.host.soundBytes == 8192 }
        XCTAssertEqual([host.now.speakerBytes, host.now.podBytes], [0, 4096])
        remote.selectTargets(.init(speaker: true, pod: false))
        await until("changed on the same connection") { self.remote.state?.outputTitle == String(localized: "Computer only") }
        sender.take(silent)
        await until("computer gets the next block") { self.host.now.speakerBytes == 4096 }
        XCTAssertEqual(host.now.podBytes, 4096)
        XCTAssertEqual(host.clients.filter { $0.rate > 0 }.count, 1)
        XCTAssertEqual(host.commands, ["targets 0 1", "targets 0 0", "targets 1 0"])
    }
}

extension SenderTests {
    func testTargetsRecheckedAfterNetworkLoss() throws {
        defer { SharedStore.outputCheck = nil }
        host.change { $0.targets = .init(speaker: false, pod: true) }
        SharedStore.outputCheck = .init(.init(speaker: false, pod: true))
        try begin()
        until("on") { self.last?.phase == .on }
        let block = Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 1024) { _, _ in 0 }
        sender?.take(block)
        until("first block arrived") { self.host.now.podBytes == 4096 }
        host.cut()
        host.change { $0.targets = .init() }
        for _ in 0..<20 { sender?.take(block); usleep(20_000) }
        until("a restarted host must confirm the same selection") { self.end?.reason == .checkOutputs }
        XCTAssertEqual(host.soundBytes, 4096)
        XCTAssertEqual(host.now.speakerBytes, 0)
    }

    func testTargetsNoSamplesWhenUnconfirmedOrReset() throws {
        let wanted = HostState.Targets(speaker: false, pod: true)
        defer { SharedStore.outputCheck = nil }
        host.change { $0.targets = .init() }
        SharedStore.outputCheck = .init(wanted, pending: true)
        try begin()
        until("no broadcast before confirmation") { self.end?.reason == .checkOutputs }
        XCTAssertTrue(host.clients.isEmpty)
        let port = host.port
        lock.withLock { ended = nil }
        SharedStore.outputCheck = .init(wanted)
        try begin(port: port)
        for _ in 0..<10 { sender?.take(Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 64) { _, _ in 0 }) }
        until("host came back with both speakers on") { self.end?.reason == .checkOutputs }
        XCTAssertEqual(host.soundBytes, 0)
        XCTAssertEqual(host.now.speakerBytes, 0)
    }
}

extension ErrandTests {
    func testTargetsAlsoGuardExternalStart() async throws {
        host.change { $0.targets = .init() }
        try know()
        let wanted = HostState.Targets(speaker: false, pod: true)
        defer { SharedStore.outputCheck = nil }
        SharedStore.outputCheck = .init(wanted, pending: true)
        guard case .refused = await problem(["on"]) else { return XCTFail("start while waiting") }
        SharedStore.outputCheck = .init(wanted)
        guard case .refused = await problem(["on"]) else { return XCTFail("the host changed") }
        XCTAssertTrue(host.commands.isEmpty)
        host.change { $0.targets?.speaker = false }
        try await Errand.run(["on"])
        XCTAssertEqual(host.now.startedWith, .init(speaker: false, pod: true))
        XCTAssertEqual(host.commands, ["on"])
    }
}
