import XCTest
@testable import OscSync

/// The part that runs inside the broadcast extension, with sound made by hand instead of a real screen broadcast
final class SenderTests: XCTestCase {
    let host = FakeHost(); var sender: SoundSender?, reports: [SendStatus] = [], ended: SendStatus?
    let lock = NSLock()

    override func setUp() { SharedStore.adopt() }
    override func tearDown() { sender?.stop(); host.stop() }

    func begin(_ timing: SoundSender.Timing = .init(), port: UInt16? = nil, to computer: SharedStore.Computer? = nil) throws {
        if port == nil, computer == nil { try host.start(name: nil) }
        let s = SoundSender(computer: computer ?? .init(name: "Test Computer", address: "127.0.0.1:\(port ?? host.port)"), name: "Test Phone", timing: timing, waits: [0.1, 0.2]) { r in self.lock.withLock { self.reports.append(r) } } finished: { r in self.lock.withLock { self.ended = r } }
        sender = s; s.start()
    }
    var last: SendStatus? { lock.withLock { reports.last } }
    var end: SendStatus? { lock.withLock { ended } }
    func until(_ what: String, _ seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) { let e = Date().addingTimeInterval(seconds); while !ok() { if Date() > e { XCTFail("never happened: \(what)", file: file, line: line); return }; usleep(20_000) } }
    /// Buffers of 1024 frames at the pace they would come
    func play(seconds: Double, from start: Int = 0, _ value: ((_ frame: Int, _ channel: Int) -> Double)? = nil) {
        let n = Int(seconds * 44100 / 1024), t0 = Date()
        for k in 0..<n { sender?.take(Made.sample(rate: 44100, channels: 2, float: false, bigEndian: true, frames: 1024) { i, c in value?(start + k * 1024 + i, c) ?? Made.tone(start + k * 1024 + i, 44100) }); Thread.sleep(until: t0.addingTimeInterval(Double(k + 1) * 1024 / 44100)) }
    }
    /// Sound that carries its own frame number: thousands on the left, the rest on the right
    static func numbered(_ frame: Int, _ channel: Int) -> Double { Double(channel == 0 ? frame / 1000 : frame % 1000) / 32767 }

    func testStaleOutputsDoNotTakeOverTheComputer() throws {
        let saved = SharedStore.outputCheck
        defer { SharedStore.outputCheck = saved }
        SharedStore.outputCheck = .init(.init(speaker: false, pod: true))
        host.change { $0.targets = .init(speaker: true, pod: false) }
        try begin()
        until("check the chosen speakers") { self.end?.reason == .checkOutputs }
        XCTAssertEqual(host.clients.map(\.rate), [0])
        XCTAssertTrue(host.commands.isEmpty)
        XCTAssertEqual(host.soundBytes, 0)
    }

    func testKnownOutputsCannotDisappearDuringBroadcast() throws {
        let saved = SharedStore.outputCheck
        defer { SharedStore.outputCheck = saved }
        SharedStore.outputCheck = nil
        host.change { $0.targets = .init(speaker: false, pod: true) }
        try begin()
        until("sending") { self.last?.phase == .on }
        host.change { $0.targets = nil }
        until("return to speaker selection") { self.end?.reason == .checkOutputs }
        play(seconds: 0.2)
        XCTAssertEqual(host.soundBytes, 0)
        XCTAssertTrue(host.commands.isEmpty)
    }

    func testSoundArrivesUnchanged() throws {
        try begin(); until("on") { self.last?.phase == .on }; play(seconds: 1)
        until("all of it") { self.host.soundBytes >= 43 * 1024 * 4 }
        let got = Made.ints(host.lastSound); let want = (0..<43 * 1024).map { Int16((Made.tone($0, 44100) * 32767).rounded()) }
        XCTAssertEqual(stride(from: 0, to: got.count, by: 2).map { got[$0] }, want); XCTAssertEqual(host.clients.first?.rate, 44100); XCTAssertEqual(host.now.source, "Test Phone")
        until("the meter moves") { self.lock.withLock { self.reports.contains { $0.peak > 0.4 } } }
    }

    /// A phone call: iOS delivers nothing for longer than the host's patience, then the music goes on
    func testPhoneCall() throws {
        try begin(); until("on") { self.last?.phase == .on }; play(seconds: 0.5); let before = host.soundBytes
        Thread.sleep(forTimeInterval: 12); XCTAssertEqual(host.connections, 1, "the host still has us"); XCTAssertEqual(host.clients.count, 1, "and it is the same connection")
        play(seconds: 0.5); until("sound goes on") { self.host.soundBytes > before }; XCTAssertNil(end)
    }

    /// What could not be sent is gone. It does not come late, and nothing after it does either.
    func testConnectionBreaksWhileSending() throws {
        try begin(); until("on") { self.last?.phase == .on }; play(seconds: 0.3, Self.numbered); host.cut(); play(seconds: 0.7, from: 12 * 1024, Self.numbered)
        until("sending again") { self.host.clients.count > 1 && self.last?.phase == .on }; let made = (12 + 30) * 1024; until("up to the last one") { self.frames.last == made - 1 }
        let gaps = zip(frames, frames.dropFirst()).filter { $1 != $0 + 1 }
        XCTAssertEqual(gaps.count, 1); XCTAssertGreaterThan(gaps.first.map { $1 - $0 } ?? 0, 2000, "what was played in the meantime is missing"); XCTAssertNil(end)
    }
    private var frames: [Int] { let s = Made.ints(host.lastSound); return stride(from: 0, to: s.count - 1, by: 2).map { Int(s[$0]) * 1000 + Int(s[$0 + 1]) } }

    func testComputerRestartsWhileSending() throws {
        try begin(); until("on") { self.last?.phase == .on }; let p = host.port; host.stop(); until("noticed") { self.last?.phase == .connecting }
        try host.start(name: nil, port: p); until("sending again") { self.last?.phase == .on }
    }

    func testClickAllowThenSend() throws {
        host.door = .ask(code: "1234"); try begin(); until("asks") { self.last?.phase == .waiting && self.last?.code == "1234" }; host.answer(true); until("on") { self.last?.phase == .on && self.last?.code == nil }
    }

    func testAnotherDeviceTakesOver() throws {
        try begin(); until("on") { self.last?.phase == .on }; host.hangUp("Other phone took over", "replaced"); until("ends") { self.end?.reason == .replaced }
        XCTAssertNotEqual(end?.explanation ?? "", ""); Thread.sleep(forTimeInterval: 0.6); XCTAssertEqual(host.clients.count, 1, "and stays away")
    }

    func testNothingToHearEndsByItself() throws {
        try begin(.init(beat: 0.1, giveUpSilent: 0.4)); until("on") { self.last?.phase == .on }; play(seconds: 0.5) { _, _ in 0 }; until("ends") { self.end?.reason == .quiet }; until("host is free again") { self.host.connections == 0 }
    }

    /// Nothing at all comes from iOS: a call, or no app that plays. It ends as well, only much later
    func testNothingComesAtAll() throws { try begin(.init(beat: 0.1, giveUpSilent: 0.1, giveUpNothing: 1)); until("on") { self.last?.phase == .on }; XCTAssertNil(end); until("ends") { self.end?.reason == .quiet } }

    /// The computer took its permission back: widgets must not knock there any more
    func testTurnedDown() throws {
        host.door = .refuse("No", code: "closed"); try host.start(name: nil); let c = SharedStore.Computer(name: "Test Computer", address: "127.0.0.1:\(host.port)", letIn: true); SharedStore.computer = c
        try begin(to: c); until("ends") { self.end?.reason == .notAllowed }; XCTAssertEqual(SharedStore.computer?.letIn, false); XCTAssertEqual(SharedStore.refused, c.id); SharedStore.computer = nil; SharedStore.refused = nil
    }

    /// iOS shows these words in an alert, over whatever the person is doing
    func testComputerNeverAnswers() throws {
        try begin(.init(beat: 0.1, giveUpLost: 1), to: .init(key: "k3q7m2xw9fz4hb2c", name: "Study PC")); until("ends") { self.end?.reason == .unreachable }; XCTAssertTrue(end!.explanation.contains("Study PC"), end!.explanation)
    }

    /// Walking over to the computer may take longer than anything else here
    func testTakesTimeToClickAllow() throws {
        host.door = .ask(code: "1234"); try begin(.init(beat: 0.1, giveUpLost: 0.5)); until("asks") { self.last?.phase == .waiting }; Thread.sleep(forTimeInterval: 1.2); XCTAssertNil(end)
        host.cut(); until("back in the queue") { self.host.clients.count == 2 && self.last?.phase == .waiting }; host.answer(true); until("on") { self.last?.phase == .on }; XCTAssertNil(end)
    }

    /// It hung up twice without a word. That is no reason to end somebody's music for good.
    func testHangsUpWithoutAWord() throws {
        try begin(); until("on") { self.last?.phase == .on }; host.door = .shut; host.cut(); Thread.sleep(forTimeInterval: 1); XCTAssertNil(end); host.door = .open; until("sending again") { self.last?.phase == .on }
    }

    func testStopIsQuiet() throws {
        try begin(); until("on") { self.last?.phase == .on }; sender?.stop(); until("host is free again") { self.host.connections == 0 }; XCTAssertNil(end); XCTAssertEqual(last?.phase, .idle)
    }
}
