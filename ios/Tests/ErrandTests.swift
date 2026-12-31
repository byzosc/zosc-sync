import XCTest
@testable import OscSync

/// What widgets, controls and Siri do: one quick trip to the computer. And what they show afterwards.
final class ErrandTests: XCTestCase {
    let host = FakeHost()
    override func setUp() { SharedStore.adopt(); SharedStore.defaults.dictionaryRepresentation().keys.forEach { SharedStore.defaults.removeObject(forKey: $0) } }
    override func tearDown() { host.stop() }

    func know(letIn: Bool? = true) throws { try host.start(name: nil); SharedStore.computer = .init(name: "Test Computer", address: "127.0.0.1:\(host.port)", letIn: letIn) }
    func problem(_ commands: [String] = [], patience: Double = 3) async -> Errand.Problem? { do { try await Errand.run(commands, patience: patience); return nil } catch { return error as? Errand.Problem } }
    var fresh: Bool { LastSeen.load().fresh(for: SharedStore.computer) }

    func testNextSong() async throws {
        try know(); let s = try await Errand.run(["next"]); XCTAssertEqual(s.media?.title, "Harbour Lights"); XCTAssertEqual(host.commands, ["next"])
        XCTAssertEqual(LastSeen.load().title, "Harbour Lights"); XCTAssertTrue(fresh); XCTAssertFalse(LastSeen.load().both)
        for _ in 0..<50 where host.connections > 0 { try await Task.sleep(for: .milliseconds(20)) }; XCTAssertEqual(host.connections, 0, "hangs up")
    }

    /// Nothing comes after the last song. The trip ends all the same, and with an answer
    func testNoNextSong() async throws { host.change { $0.title = "Harbour Lights" }; try know(); let s = try await Errand.run(["next"], patience: 5); XCTAssertEqual(s.media?.title, "Harbour Lights"); XCTAssertTrue(fresh) }

    /// The disc in the widget only closes when the computer measured it
    func testSyncIsOnlyShownWhenMeasured() async throws {
        host.warmUp = 1; try know(); try await Errand.run(["on"]); XCTAssertTrue(LastSeen.load().both); XCTAssertFalse(LastSeen.load().inSync)
        try await Task.sleep(for: .seconds(2.2)); try await Errand.run([]); XCTAssertTrue(LastSeen.load().inSync)
    }

    func testRefusedCommand() async throws {
        try know(); try await Errand.run([]); host.refuseNext = true; let p = await problem(["next"]); XCTAssertEqual(p, .refused("The player doesn’t answer")); XCTAssertTrue(fresh, "what was seen before is still true")
    }

    /// After a failed try nothing old may stand there as if it were true
    func testComputerIsOff() async throws {
        try know(); try await Errand.run(["play"]); XCTAssertTrue(LastSeen.load().playing); host.stop()
        guard case .stuck(let t)? = await problem(["pause"]) else { return XCTFail() }; XCTAssertFalse(t.passing); XCTAssertFalse(fresh); XCTAssertFalse(LastSeen.load().playing); XCTAssertTrue(LastSeen.load().missed)
    }

    func testComputerSaysNothing() async throws { try know(); host.mute = true; let p = await problem(patience: 1.5); XCTAssertEqual(p, .tooSlow, "“connecting” is no answer"); XCTAssertTrue(LastSeen.load().missed) }

    /// A widget that nobody touches must not make the computer ask "allow this device?" every twenty minutes
    func testDoesNotKnockBeforeItWasLetIn() async throws {
        try know(letIn: nil); var p = await problem(["next"]); XCTAssertEqual(p, .notLetIn); XCTAssertTrue(host.clients.isEmpty)
        SharedStore.computer?.letIn = true; host.door = .refuse("No"); p = await problem(); XCTAssertEqual(p, .stuck(.notAllowed(say: "No"))); XCTAssertEqual(SharedStore.computer?.letIn, false); XCTAssertNotNil(SharedStore.refused)
        p = await problem(); XCTAssertEqual(p, .notLetIn); XCTAssertEqual(host.clients.count, 1)
    }

    /// It forgot this device and asks its owner. The question goes away with the widget, and the app asks properly the next time it is opened
    func testComputerAsksAgain() async throws {
        host.door = .ask(code: "1234"); try know(); let p = await problem(); guard case .stuck(.waiting)? = p else { return XCTFail("\(p as Any)") }; XCTAssertEqual(SharedStore.computer?.letIn, false); XCTAssertNil(SharedStore.refused)
    }

    /// After a try that failed iOS draws the widget anew. That is no reason to try again at once
    func testDoesNotTryTwice() async throws {
        try know(); host.stop(); _ = await problem(["pause"], patience: 2); XCTAssertTrue(LastSeen.load().justLooked(at: SharedStore.computer)); XCTAssertFalse(LastSeen().justLooked(at: SharedStore.computer))
    }

    func testNobodyPicked() async { let p = await problem(); XCTAssertEqual(p, .noComputer) }

    func testNewsGetsOld() {
        let a = SharedStore.Computer(key: "a", name: "A"), b = SharedStore.Computer(key: "b", name: "A"), s = LastSeen(HostState(), on: a), now = s.at
        XCTAssertTrue(s.fresh(for: a, at: now)); XCTAssertTrue(s.fresh(for: a, at: now + 19 * 60)); XCTAssertFalse(s.fresh(for: a, at: now + 21 * 60)); XCTAssertFalse(s.fresh(for: b, at: now), "another computer"); XCTAssertFalse(s.fresh(for: nil, at: now))
        XCTAssertFalse(LastSeen().fresh(for: a)); XCTAssertEqual(s.goodUntil, now + 20 * 60)
    }
}
