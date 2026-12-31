import XCTest
@testable import OscSync

@MainActor
final class ReceiverTests: XCTestCase {
    private let row: [String: Any] = ["id": "a0001234", "name": "A", "volume": 30, "on": false]

    func testLayoutPreviewStaysWithTheAuthorizedSource() {
        let token = String(repeating: "1234abcd", count: 4)
        var selected = row
        selected["on"] = true
        var other = row
        other["id"] = "b0001234"
        var data: [String: Any] = ["phase": "on", "host": ["id": "host-a"], "layoutEpoch": token,
                                   "receivers": [selected, other], "canRoute": true]
        let live = HostState(data)
        data["phase"] = "off"
        data["receivers"] = [row, other]
        let idle = HostState(data)
        XCTAssertFalse(idle.canRoute)
        XCTAssertEqual(idle.previewLevels(from: live), ["a0001234": 30])
        for changed: [String: Any] in [
            ["host": ["id": "host-b"]], ["host": NSNull()], ["layoutEpoch": token.uppercased()],
            ["layoutEpoch": String(repeating: "a", count: 32)], ["layoutEpoch": NSNull()],
            ["receivers": [other]], ["phase": "waiting"], ["phase": "unknown"],
            ["listener": "a0001234"], ["bye": true]
        ] {
            let next = HostState(data.merging(changed) { _, new in new })
            XCTAssertTrue(next.previewLevels(from: live).isEmpty)
        }
        var denied = live
        denied.canRoute = false
        XCTAssertTrue(idle.previewLevels(from: denied).isEmpty)
        data["phase"] = "on"
        data["listener"] = "a0001234"
        XCTAssertFalse(HostState(data).canRoute)
    }

    func testCapabilityRequiresAListAndExplicitPermission() throws {
        XCTAssertNil(HostState([:]).receivers)
        XCTAssertFalse(HostState(["canRoute": true]).canRoute)
        XCTAssertFalse(HostState(["receivers": [row]]).canRoute)
        XCTAssertFalse(HostState(["receivers": [row], "canRoute": 1]).canRoute)
        XCTAssertFalse(HostState(["receivers": NSNull(), "canRoute": true]).canRoute)
        let empty = HostState(["receivers": [], "canRoute": true])
        XCTAssertTrue(empty.canRoute)
        XCTAssertEqual(empty.receivers, [])
        let data = try JSONSerialization.data(withJSONObject: ["receivers": [row], "canRoute": true])
        var s = try XCTUnwrap(HostState(line: data))
        XCTAssertTrue(s.canRoute)
        XCTAssertEqual(s.receivers?.count, 1)
        s.expect("receiver a0001234 1")
        s.expect("rvol a0001234 64")
        XCTAssertEqual(s.receivers?.first?.volume, 30)
        XCTAssertEqual(s.receivers?.first?.on, false)
        XCTAssertEqual(s.pendingReceiver, "a0001234")
    }

    func testMalformedAndDuplicateRegistrations() {
        var list = [row, row]
        let longest = String(repeating: "f", count: 32)
        for id in ["", "1000000", "ABCDEF01", "x0000000", "d0000001 1", "e0000001\n", longest + "a", longest] {
            var item = row; item["id"] = id; list.append(item)
        }
        for volume: Any in [-1, 101, true, "30", 4.5] as [Any] {
            var item = row; item["id"] = "ab001234"; item["volume"] = volume; list.append(item)
        }
        let s = HostState(["receivers": list, "canRoute": true])
        XCTAssertEqual(s.receivers?.map(\.id), ["a0001234", longest])
    }

    func testNamesDoNotIdentifyRegistrations() throws {
        let a = try XCTUnwrap(HostState.Receiver(id: "a0001234", name: "A", on: true, volume: 0))
        let b = try XCTUnwrap(HostState.Receiver(id: "b0001234", name: "A", on: false, volume: 100))
        let c = try XCTUnwrap(HostState.Receiver(id: "c0001234", name: "A" + ":" + "B", on: false, volume: 30))
        let labels = ReceiverPage.labels(for: [a, b, c])
        XCTAssertEqual(labels, ReceiverPage.labels(for: [b, a, c]))
        XCTAssertNotEqual(labels[a.id], labels[b.id])
        XCTAssertNotEqual(labels[c.id], c.name)
    }
}

extension ConnectionTests {
    private func withSpeakers() async throws {
        host.change {
            $0.phase = "on"; $0.simulatedSource = true
            $0.receivers = [.init(id: "aaaa1234", name: "A"), .init(id: "bbbb1234", name: "A")]
        }
        try await connected()
    }

    /// The two production connection paths negotiate independently, with different display names.
    func testReceiverSourceIdentity() async throws {
        host.change { $0.receivers = [.init(id: "aaaa1234", name: "A")] }
        try host.start()
        search.see([seen(host)])
        open()
        await until("remote only") { !self.remote.stale && self.remote.state?.receivers?.count == 1 }
        XCTAssertNil(remote.receivers)
        let computer = try XCTUnwrap(SharedStore.computer)
        SharedStore.adopt()
        let sender = SoundSender(computer: computer, name: "Sender", report: { _ in }, finished: { _ in })
        sender.start()
        defer { sender.stop() }
        await until("same identity can route from another connection") { self.remote.receivers?.count == 1 }
        XCTAssertTrue(host.clients.contains { $0.rate == 0 })
        XCTAssertTrue(host.clients.contains { $0.rate == SoundConverter.rate })
        remote.selectReceiver("aaaa1234", on: true)
        await until("selected") { self.remote.receivers?.first?.on == true }
        XCTAssertEqual(host.soundBytes, 0)

        // A new source with the same name as the controller but a different identity.
        let otherSearch = Search()
        otherSearch.see([seen(host)])
        let other = HostKeeper(rate: SoundConverter.rate, name: "Test Phone", id: UUID().uuidString, finder: otherSearch, path: Network())
        other.start()
        defer { other.stop() }
        await until("source replaced") { self.remote.state?.source == "Test Phone" && self.remote.receivers == nil }
        XCTAssertEqual(remote.state?.receivers?.first?.on, false)
        remote.setReceiverVolume("aaaa1234", to: 88)
        await stay("the old controller stays out", for: 0.3) { self.host.commands == ["receiver aaaa1234 1"] }
    }

    func testReceiverCommandsNeedPermission() async throws {
        try await connected()
        func attempt() {
            remote.selectReceiver("aaaa1234", on: true)
            remote.setReceiverVolume("aaaa1234", to: 0)
            remote.send("receiver aaaa1234 1")
            remote.send("rvol aaaa1234 0")
        }
        XCTAssertNil(remote.receivers)
        attempt()
        host.change { $0.phase = "on"; $0.receivers = [.init(id: "aaaa1234", name: "A")] }
        await until("listed but not authorized") { self.remote.state?.receivers?.count == 1 }
        XCTAssertNil(remote.receivers)
        attempt()
        host.change { $0.simulatedSource = true; $0.receivers = [] }
        await until("available but empty") { self.remote.receivers == [] }
        attempt()
        host.old = true; host.change { _ in }
        await until("old host") { self.remote.state?.acks == nil }
        attempt()
        await stay("nothing sent", for: 0.3) { self.host.commands.isEmpty }
    }

    func testReceiverSourceStopsAndStartsAgain() async throws {
        host.change { $0.receivers = [.init(id: "aaaa1234", name: "A")] }
        try host.start()
        search.see([seen(host)])
        open()
        await until("admitted") { !self.remote.stale }
        let computer = try XCTUnwrap(SharedStore.computer)
        let sender = SoundSender(computer: computer, name: "Sender", report: { _ in }, finished: { _ in })
        sender.start()
        defer { sender.stop() }
        await until("may select") { self.remote.receivers != nil }
        remote.selectReceiver("aaaa1234", on: true)
        await until("confirmed") { self.remote.receivers?.first?.on == true }
        sender.stop()
        await until("source disconnected and selection cleared") {
            self.remote.receivers == nil && self.remote.state?.phase == .off && self.remote.state?.receivers?.first?.on == false
        }
        let another = SoundSender(computer: computer, name: "Sender", report: { _ in }, finished: { _ in })
        another.start()
        defer { another.stop() }
        await until("next run requires a new choice") { self.remote.receivers?.first?.on == false }
        XCTAssertEqual(host.commands, ["receiver aaaa1234 1"])
        XCTAssertEqual(host.soundBytes, 0)
    }

    func testMainMixerNeedsLiveSelectionEvenWhenTwoSpeakersHaveTheSameName() async throws {
        try await withSpeakers()
        remote.selectReceiver("aaaa1234", on: true)
        await until("first selected") { self.remote.receivers?.first?.on == true }
        remote.setReceiverVolume("bbbb1234", to: 60, selectedOnly: true)
        remote.setReceiverVolume("aaaa1234", to: 42, selectedOnly: true)
        await until("only first adjusted") { self.remote.receivers?.first?.volume == 42 && !self.remote.receiverPending("aaaa1234") }
        remote.selectReceiver("aaaa1234", on: false)
        await until("removed") { self.remote.receivers?.first?.on == false }
        remote.setReceiverVolume("aaaa1234", to: 66, selectedOnly: true)
        remote.setReceiverVolume("bbbb1234", to: 20)
        await until("details can still preset a level") { self.remote.receivers?.last?.volume == 20 }
        XCTAssertEqual(host.commands.filter { $0.hasPrefix("rvol ") }, ["rvol aaaa1234 42", "rvol bbbb1234 20"])
    }

    func testReceiverLostWhileAnotherSpeakerChanges() async throws {
        try await withSpeakers()
        host.mute = true
        remote.setReceiverVolume("aaaa1234", to: 40)
        remote.setReceiverVolume("bbbb1234", to: 85)
        await until("first volume arrived") { self.host.now.receivers?.first?.volume == 40 }
        host.mute = false
        let replacement = String(repeating: "9", count: 32)
        host.change { $0.receivers?[1] = .init(id: replacement, name: "A") }
        await until("new registration") { self.remote.receivers?.last?.id == replacement }
        remote.setReceiverVolume("aaaa1234", to: 0)
        remote.setReceiverVolume(replacement, to: 100)
        await until("new edits accepted") { self.remote.receivers?.map(\.volume) == [0, 100] }
        XCTAssertEqual(host.commands, ["rvol aaaa1234 40", "rvol aaaa1234 0", "rvol \(replacement) 100"])
    }

    func testReceiverChangesWaitForConfirmation() async throws {
        try await withSpeakers()
        host.mute = true
        remote.selectReceiver("aaaa1234", on: true)
        remote.selectReceiver("bbbb1234", on: true)
        await until("awaiting the first answer") { self.host.now.receivers?.first?.on == true && self.remote.receiverPending("aaaa1234") && self.remote.receiverPending("bbbb1234") }
        XCTAssertEqual(remote.receivers?.map(\.on), [false, false])
        host.mute = false; host.change { _ in }
        await until("both confirmed") { self.remote.receivers?.map(\.on) == [true, true] }
        remote.selectReceiver("aaaa1234", on: false)
        await until("the other one stays on") { self.remote.receivers?.map(\.on) == [false, true] }
        XCTAssertEqual(host.commands, ["receiver aaaa1234 1", "receiver bbbb1234 1", "receiver aaaa1234 0"])
        XCTAssertEqual(host.now.phase, "on")
    }

    func testReceiverVolumesStaySeparateDuringDrag() async throws {
        try await withSpeakers()
        host.mute = true
        for i in 1...80 {
            remote.setReceiverVolume("aaaa1234", to: i)
            remote.setReceiverVolume("bbbb1234", to: 100 - i)
        }
        await until("both waiting") { self.remote.receiverPending("aaaa1234") && self.remote.receiverPending("bbbb1234") }
        XCTAssertEqual(remote.receivers?.map(\.volume), [30, 30])
        host.mute = false; host.change { _ in }
        await until("each has its final volume") { self.remote.receivers?.map(\.volume) == [80, 20] }
        XCTAssertEqual(host.commands, ["rvol aaaa1234 1", "rvol bbbb1234 20", "rvol aaaa1234 80"])
        XCTAssertEqual(host.now.receivers?.map(\.volume), [80, 20])
        XCTAssertEqual([host.now.speaker, host.now.pod], [25, 30])
        remote.setReceiverVolume("aaaa1234", to: -1)
        remote.setReceiverVolume("bbbb1234", to: 101)
        remote.setReceiverVolume("cccc1234", to: 80)
        await stay("invalid edits ignored", for: 0.2) { self.host.commands.count == 3 }
    }

    func testReceiverErrorsKeepConfirmedValues() async throws {
        try await withSpeakers()
        for (code, message) in [("not_found", String(localized: "That speaker is gone")), ("bad_value", String(localized: "The computer rejected that setting")), ("not_allowed", String(localized: "Only the device sending sound can change these speakers"))] {
            host.change { $0.nextRouteError = code }
            if code == "bad_value" { remote.setReceiverVolume("aaaa1234", to: 75) }
            else { remote.selectReceiver("aaaa1234", on: true) }
            await until(code) { self.remote.notice == message && !self.remote.receiverPending("aaaa1234") }
            XCTAssertEqual(remote.receivers?.first?.on, false)
            XCTAssertEqual(remote.receivers?.first?.volume, 30)
        }
        remote.selectReceiver("aaaa1234", on: true)
        await until("works again after refusal") { self.remote.receivers?.first?.on == true }
    }

    func testReceiverReconnectDoesNotReplay() async throws {
        try await withSpeakers()
        remote.selectReceiver("aaaa1234", on: true)
        await until("selected") { self.remote.receivers?.first?.on == true }
        host.mute = true
        remote.setReceiverVolume("aaaa1234", to: 42)
        remote.setReceiverVolume("aaaa1234", to: 95)
        await until("first volume arrived") { self.host.now.receivers?.first?.volume == 42 }
        host.cut()
        await until("disconnected") { self.remote.stale }
        XCTAssertNil(remote.receivers)
        remote.selectReceiver("aaaa1234", on: false)
        host.change { $0.receivers = [.init(id: "cccc1234", name: "A")] }
        host.mute = false
        await until("same name, new registration") { self.remote.receivers?.first?.id == "cccc1234" }
        remote.selectReceiver("aaaa1234", on: true)
        remote.setReceiverVolume("aaaa1234", to: 70)
        await stay("no selection or volume restored", for: 0.6) {
            self.remote.receivers?.first?.on == false && self.remote.receivers?.first?.volume == 30 &&
            self.host.commands == ["receiver aaaa1234 1", "rvol aaaa1234 42"]
        }
    }

    func testReceiverPermissionLostWhileWaiting() async throws {
        try await withSpeakers()
        host.mute = true
        remote.setReceiverVolume("aaaa1234", to: 33)
        remote.selectReceiver("bbbb1234", on: true)
        remote.setReceiverVolume("aaaa1234", to: 90)
        await until("first change sent") { self.host.commands == ["rvol aaaa1234 33"] }
        host.mute = false
        host.change { $0.simulatedSource = false }
        await until("no longer the source") { self.remote.receivers == nil }
        host.change { $0.simulatedSource = true }
        await until("allowed again") { self.remote.receivers != nil }
        await stay("the previous source left nothing queued", for: 0.6) {
            self.host.commands == ["rvol aaaa1234 33"] && self.remote.receivers?.last?.on == false
        }
    }
}
