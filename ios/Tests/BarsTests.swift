import XCTest
@testable import OscSync

/// What a finger, or two of them, do to the volumes. How they are drawn is for the eye, but none of them may ever jump
@MainActor
final class BarsTests: XCTestCase {
    private var pod = 30.0, computer = 20.0, muted = false
    private let grip = Grip()
    private var speakers: [Speaker] {
        [Speaker(id: "speaker", name: "", volume: computer, muted: muted, limit: 40) { [unowned self] in computer = Double($0) } tap: {}, Speaker(id: "podvol", name: "", volume: pod, muted: muted) { [unowned self] in pod = Double($0) } tap: {}]
    }
    private func take(_ id: String, linked: Bool = true) { let all = speakers, s = all.first { $0.id == id }!; grip.take(s, with: linked ? all : [s]) }
    private func now(_ c: Double, _ p: Double, _ why: String = "", line: UInt = #line) { XCTAssertEqual([computer, pod], [c, p], why, line: line) }

    func testBothMoveAndStopTogether() {
        take("podvol"); now(20, 30, "touching it changes nothing"); grip.move("podvol", 10, 300); now(30, 40); XCTAssertFalse(grip.stuck)
        grip.move("podvol", 60, 300); now(40, 50, "the computer's limit stops both"); XCTAssertTrue(grip.stuck); XCTAssertGreaterThan(grip.over["speaker"] ?? 0, 0); grip.drop("podvol"); XCTAssertFalse(grip.stuck); XCTAssertNil(grip.at("podvol"))
        take("podvol"); grip.move("podvol", 5, 300); now(45, 55, "the next pull goes past it"); grip.drop("podvol")
    }
    func testTapMovesThreeSpeakersByTheSameAmountAndSkipsInactiveRows() {
        var third = 50
        let extra = Speaker(id: "third", name: "", volume: 50) { third = $0 } tap: {}
        let off = Speaker(id: "off", name: "", volume: nil) { _ in XCTFail("unselected route") } tap: {}
        let all = speakers + [off, extra]
        grip.jump(extra, with: all, x: 180, width: 300)
        now(30, 40)
        XCTAssertEqual(third, 60)
        XCTAssertNil(grip.at(extra.id))
        let next = speakers + [off, Speaker(id: "third", name: "", volume: Double(third)) { third = $0 } tap: {}]
        grip.jump(next[1], with: next, x: 300, width: 300)
        now(40, 50, "the computer's safety limit applies to a tap")
        XCTAssertEqual(third, 70)
    }

    func testTapIndependentZeroAndInvalidPosition() {
        let pod = speakers[1]
        grip.jump(pod, with: [pod], x: 0, width: 0)
        grip.jump(pod, with: [pod], x: .nan, width: 300)
        now(20, 30)
        grip.jump(pod, with: [pod], x: 75, width: 300)
        now(20, 25)
        let updated = speakers[1]
        grip.jump(updated, with: [updated], x: 0, width: 300)
        now(20, 0)
    }
    func testTheQuieterOneWaitsBelowNothing() {
        take("podvol"); grip.move("podvol", -25, 300); now(0, 5); grip.drop("podvol"); take("podvol"); grip.move("podvol", 25, 300); now(20, 30, "at its old distance"); grip.drop("podvol")
        take("podvol"); grip.move("podvol", -25, 300); grip.drop("podvol"); grip.forget(); take("podvol"); grip.move("podvol", 25, 300); now(25, 30, "opened in between: it starts where it is"); grip.drop("podvol")
    }
    /// Two thumbs, one on each bar
    func testTwoFingers() {
        take("podvol"); grip.move("podvol", 8, 300); now(28, 38); take("speaker"); now(28, 38, "a second finger changes nothing by itself"); grip.move("podvol", 30, 300); now(28, 38, "they follow the last one now")
        grip.move("speaker", -8, 300); now(20, 30); grip.drop("podvol"); grip.move("speaker", -10, 300); now(18, 28, "and go on when the first is lifted"); grip.drop("speaker"); XCTAssertNil(grip.at("speaker"))
    }
    func testTwoFingersEachOnItsOwn() {
        take("podvol", linked: false); take("speaker", linked: false); grip.move("podvol", 20, 300); grip.move("speaker", 5, 300); now(25, 50); grip.drop("podvol"); grip.move("speaker", 10, 300); now(30, 50); grip.drop("speaker")
    }

    func testChangingFingersDoesNotUnlockTheLimit() {
        take("podvol")
        grip.move("podvol", 60, 300)
        now(40, 50)
        take("speaker")
        grip.move("speaker", 6, 300)
        now(40, 50, "the first finger is still down")
        XCTAssertTrue(grip.stuck)
        grip.drop("podvol")
        grip.move("speaker", 12, 300)
        now(40, 50, "still the same pull")
        grip.drop("speaker")
        take("speaker")
        grip.move("speaker", 6, 300)
        now(46, 56, "a fresh pull can go past the limit")
        grip.drop("speaker")
    }

    func testOlderFingerCannotResumeAfterHandoff() {
        take("speaker")
        grip.move("speaker", 5, 300)
        take("podvol")
        grip.move("podvol", -10, 300)
        grip.drop("podvol")
        grip.move("speaker", 20, 300)
        grip.drop("speaker")
        now(15, 25)
        XCTAssertNil(grip.at("speaker"))
        XCTAssertNil(grip.at("podvol"))
        XCTAssertTrue(grip.over.isEmpty)
    }

    func testOtherSpeakerAtFullVolumeStopsBoth() {
        pod = 95
        take("speaker")
        grip.move("speaker", 20, 300)
        now(25, 100)
        XCTAssertTrue(grip.stuck)
        grip.move("speaker", -5, 300)
        now(15, 90)
        XCTAssertFalse(grip.stuck)
        grip.drop("speaker")
    }

    func testMutedOnesStayWhereTheyAre() { muted = true; take("podvol"); grip.move("podvol", 10, 300); now(20, 40); grip.drop("podvol") }
}
