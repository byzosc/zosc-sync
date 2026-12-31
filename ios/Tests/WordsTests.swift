import XCTest
@testable import OscSync

final class WordsTests: XCTestCase {
    static let all: [Trouble] = [.offline, .denied, .searching, .notFound(host: nil), .notFound(host: "PC"), .connecting(host: "PC"), .notRunning(host: "PC"), .unreachable(host: "PC"), .turnedAway(host: "PC"), .waiting(say: "", code: "0427"), .waiting(say: "", code: nil), .waiting(say: "", code: nil, why: .queue), .waiting(say: "", code: nil, why: .locked), .waiting(say: "", code: nil, why: .fullScreen), .notAllowed(say: ""), .notAllowed(say: "", why: .refused), .notAllowed(say: "", why: .many), .notAllowed(say: "", why: .closed),
                                 .ended(why: .replaced, say: ""), .ended(why: .turnedOff, say: ""), .ended(why: .failed, say: ""), .hostTooOld(host: "PC"), .appTooOld, .lost(host: "PC")]

    func testEveryTroubleHasItsOwnWords() {
        XCTAssertEqual(Set(Self.all.map(\.title)).count, Self.all.count)
        for t in Self.all { XCTAssertFalse(t.title.isEmpty); if t != .connecting(host: "PC") { XCTAssertGreaterThan(t.detail.count, 5, "\(t)") } }
    }

    /// Computers write in their own language. These tests run in English.
    func testChineseIsNotShownToSomeoneWhoReadsEnglish() throws {
        try XCTSkipUnless(Bundle.main.preferredLocalizations.first == "en"); XCTAssertNil(readable("电脑上没点允许，过一会儿再试")); XCTAssertEqual(readable("Try later"), "Try later")
        for t in [Trouble.notAllowed(say: "电脑上没点允许"), .ended(why: .turnedOff, say: "电脑关掉了"), .waiting(say: "去电脑上点「允许」", code: nil)] { XCTAssertNil((t.title + t.detail).unicodeScalars.first { (0x3400...0x9FFF).contains($0.value) }, "\(t)") }
    }

    func testNicerNames() { XCTAssertEqual(Trouble.lost(host: "100.64.0.5").calling("100.64.0.5", "Study"), .lost(host: "Study")); XCTAssertEqual(Trouble.lost(host: "Other").calling("100.64.0.5", "Study"), .lost(host: "Other")) }

    /// Why the sending stopped is news for some minutes, not a greeting for the rest of the week
    func testOldFailuresAreForgotten() {
        var s = SendStatus(); XCTAssertNil(s.stopped); s.phase = .failed; s.reason = .unreachable; XCTAssertEqual(s.stopped, .unreachable); XCTAssertTrue(s.stopped!.bad); s.updated = Date() - 11 * 60; XCTAssertNil(s.stopped)
        s.phase = .on; s.reason = nil; s.updated = Date(); XCTAssertTrue(s.alive); XCTAssertNil(s.stopped)
        s.updated = Date() - 10; XCTAssertFalse(s.alive); XCTAssertEqual(s.stopped, .ended, "iOS took the extension away without a word"); XCTAssertFalse(s.stopped!.bad)
    }

    /// The way each is set first, second and third, if there is no room for the one before
    func testSentencesBreakWhereOnePauses() {
        func way(_ s: String, _ n: Int = 0) -> [String] { let w = Lines.ways(s); return n < w.count ? w[n] : [] }
        XCTAssertEqual(way("No network"), ["No network"]); XCTAssertEqual(way(" "), [" "]); XCTAssertEqual(way(""), [""])
        XCTAssertEqual(way("It may be asleep, or on another network. It reconnects by itself when it’s back"), ["It may be asleep, or on another network.", "It reconnects by itself when it’s back"])
        XCTAssertEqual(way("Turn on Local Network for ZoscSync in Settings, then come back"), ["Turn on Local Network for ZoscSync", "in Settings, then come back"])
        XCTAssertEqual(way("It shows the same number. It asks only once"), ["It shows the same number.", "It asks only once"], "two sentences are two lines, even if they fit on one")
        XCTAssertEqual(way("ZoscSync on “Study PC” is too old", 1), ["ZoscSync on “Study PC”", "is too old"], "a name stays in one piece")
        XCTAssertEqual(way("电脑音箱还在响。它回来就会自己跟上"), ["电脑音箱还在响。", "它回来就会自己跟上"]); XCTAssertEqual(way("在电脑上打开同响，和它连同一个 Wi-Fi"), ["在电脑上打开同响，", "和它连同一个 Wi-Fi"]); XCTAssertEqual(way("「书房」不接受这台设备的连接"), ["「书房」不接受这台设备的连接"], "nothing says where a Chinese word ends")
        XCTAssertEqual(way("停了。一锁屏，系统也会停掉它"), ["停了。", "一锁屏，系统也会停掉它"]); XCTAssertEqual(way("Less than 0.1 ms apart"), ["Less than 0.1 ms apart"]); XCTAssertEqual(way("That isn’t an address. It looks like 192.168.1.20 or my-pc.local").first, "That isn’t an address.")
    }
}
