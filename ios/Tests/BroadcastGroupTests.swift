import XCTest
@testable import OscSync

extension ConnectionTests {
    func testChooseExtraBeforeFirstBroadcast() async throws {
        host.change {
            $0.targets = .init(speaker: false, pod: false)
            $0.phase = "off"
            $0.receivers = [.init(id: "aaaa1234", name: "Room", volume: 22),
                            .init(id: "bbbb1234", name: "Room", volume: 41)]
        }
        try await connected()
        remote.showBroadcastRow(true)
        XCTAssertNil(remote.state?.layoutEpoch)
        XCTAssertNil(remote.receivers)
        XCTAssertEqual(remote.mixerReceivers?.count, 2)
        remote.selectReceiver("aaaa1234", on: true)
        remote.setReceiverVolume("aaaa1234", to: 17, selectedOnly: true)
        XCTAssertEqual(remote.broadcastPreview.map(\.id), ["aaaa1234"])
        XCTAssertEqual(remote.broadcastPreview.map(\.volume), [17])
        XCTAssertEqual(remote.mixerReceivers?.map(\.on), [true, false])
        XCTAssertEqual(remote.mixerReceivers?.map(\.volume), [17, 41])
        XCTAssertTrue(host.commands.isEmpty)
        XCTAssertEqual(BroadcastGroup.takeForStart(try XCTUnwrap(remote.computer))?.levels, ["aaaa1234": 17])
        remote.showBroadcastRow(true)
        XCTAssertTrue(remote.broadcastPreview.isEmpty)
        XCTAssertNil(BroadcastGroup.takeForStart(try XCTUnwrap(remote.computer)))
    }

    func testIdleDraftSurvivesPrimaryConfirmationButNotLeavingPanel() async throws {
        host.change {
            $0.targets = .init()
            $0.receivers = [.init(id: "aaaa1234", name: "Room", volume: 22),
                            .init(id: "bbbb1234", name: "Room", volume: 41)]
        }
        try await connected()
        remote.showBroadcastRow(true)
        remote.selectReceiver("aaaa1234", on: true)
        remote.selectReceiver("bbbb1234", on: true)
        remote.selectTargets(.init(speaker: false, pod: true))
        XCTAssertEqual(remote.mixerReceivers?.count, 2)
        await until("primary confirmed") { !self.remote.startBlocked && self.remote.state?.targets?.speaker == false }
        XCTAssertEqual(remote.broadcastPreview.map(\.volume), [22, 41])
        remote.removeBroadcastPreview("aaaa1234")
        XCTAssertEqual(remote.broadcastPreview.map(\.id), ["bbbb1234"])
        remote.showBroadcastRow(false)
        XCTAssertNil(remote.mixerReceivers)
        remote.showBroadcastRow(true)
        XCTAssertTrue(remote.broadcastPreview.isEmpty)
        XCTAssertNil(BroadcastGroup.takeForStart(try XCTUnwrap(remote.computer)))
        XCTAssertEqual(host.commands, ["targets 0 1"])
    }

    func testIdleDraftCancelledWhenOtherSourceStarts() async throws {
        host.change {
            $0.targets = .init()
            $0.receivers = [.init(id: "aaaa1234", name: "Room")]
        }
        try await connected()
        remote.showBroadcastRow(true)
        remote.selectReceiver("aaaa1234", on: true)
        XCTAssertEqual(remote.broadcastPreview.count, 1)
        host.change { $0.phase = "on"; $0.source = "Other" }
        await until("draft cancelled") { self.remote.state?.phase == .on && self.remote.broadcastPreview.isEmpty }
        XCTAssertNil(remote.mixerReceivers)
        XCTAssertNil(BroadcastGroup.takeForStart(try XCTUnwrap(remote.computer)))
        XCTAssertTrue(host.commands.isEmpty)
    }

    private func stopTestBroadcast() async throws {
        host.change {
            $0.targets = .init(speaker: false, pod: true)
            $0.phase = "on"
            $0.simulatedSource = true
            $0.layoutEpoch = String(repeating: "a", count: 32)
            $0.receivers = [.init(id: "aaaaaaaa", name: "Room", on: true, volume: 24),
                            .init(id: "bbbbbbbb", name: "Room", on: true, volume: 38),
                            .init(id: "cccccccc", name: "Room", on: false, volume: 50)]
        }
        try await connected()
        remote.showBroadcastRow(true)
        SendStatus(phase: .on).save()
        await until("sending") { self.remote.sendingNow && self.remote.receivers?.count == 3 }
        remote.stopSending()
        XCTAssertTrue(remote.broadcastPreview.isEmpty)
        host.change {
            $0.phase = "off"
            $0.simulatedSource = false
            $0.receivers = [.init(id: "aaaaaaaa", name: "Room"), .init(id: "bbbbbbbb", name: "Room"),
                            .init(id: "cccccccc", name: "Room")]
        }
        await until("preview after confirmed stop") { self.remote.broadcastPreview.count == 2 }
    }

    func testBroadcastPreviewRemovalAndRegistrationChange() async throws {
        try await stopTestBroadcast()
        XCTAssertEqual(remote.broadcastPreview.map(\.volume), [24, 38])
        XCTAssertTrue(remote.filePreview.isEmpty)
        remote.removeBroadcastPreview("bbbbbbbb")
        XCTAssertEqual(remote.broadcastPreview.map(\.id), ["aaaaaaaa"])
        host.change { $0.receivers?[0] = .init(id: "dddddddd", name: "Room") }
        await until("same name different registration") { self.remote.broadcastPreview.isEmpty }
        XCTAssertTrue(host.commands.isEmpty)
        XCTAssertNil(BroadcastGroup.takeForStart(try XCTUnwrap(remote.computer)))
    }

    func testBroadcastPreviewWithdrawalAndRestart() async throws {
        try await stopTestBroadcast()
        remote.showBroadcastRow(false)
        XCTAssertTrue(remote.broadcastPreview.isEmpty)
        remote.showBroadcastRow(true)
        XCTAssertEqual(remote.broadcastPreview.count, 2)
        host.change { $0.layoutEpoch = String(repeating: "b", count: 32) }
        await until("new host epoch") { self.remote.broadcastPreview.isEmpty }
        XCTAssertTrue(host.commands.isEmpty)
    }
}
