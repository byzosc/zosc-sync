import XCTest
@testable import OscSyncPanel

@MainActor final class MixerLayoutTests: XCTestCase {
    func testThumbStaysInsideTrack() async {
        for width in [0.0, 8, 214, 244] {
            var previous: CGFloat = 0
            for gain in 0...100 {
                let x = MixerBar.thumb(level: gain, width: width)
                XCTAssertGreaterThanOrEqual(x, previous)
                XCTAssertGreaterThanOrEqual(x, min(5, width / 2))
                XCTAssertLessThanOrEqual(x, width - min(5, width / 2))
                previous = x
            }
        }
    }

    func testClicksMatchRenderedKnobAtEveryLevel() async {
        for width in [145.0, 214.0, 244.0] {
            for gain in 0...100 {
                let x = MixerBar.thumb(level: gain, width: width)
                XCTAssertEqual(MixerBar.level(x, width + Osc.Size.cardPad), gain)
            }
        }
        XCTAssertEqual(MixerBar.level(-1, 244), 0)
        XCTAssertEqual(MixerBar.level(245, 244), 100)
        XCTAssertNil(MixerBar.level(.nan, 244))
        XCTAssertNil(MixerBar.level(0, 0))
    }

    func testMovingMarkKeepsThreeSlicesForThreeOutputs() async {
        let disc = SyncDisc(3)
        for state in [SyncDisc.State.off, .lock] {
            disc.place(state)
            for i in 0...120 {
                let parts = LandingSlices.bands(disc, diameter: 88, aligned: disc.inSync, at: Double(i) / 120)
                XCTAssertEqual(parts.count, 3)
                XCTAssertGreaterThan(parts[1].bottom - parts[1].top, 20)
                XCTAssertLessThan(parts[0].bottom, parts[1].top)
                XCTAssertLessThan(parts[1].bottom, parts[2].top)
            }
        }
    }

    func testHandoffMeetsDiscAtEveryCut() async {
        for count in 1...6 {
            let disc = SyncDisc(count)
            for state in [SyncDisc.State.off, .lock] {
                disc.place(state)
                let parts = LandingSlices.bands(disc, diameter: 88, aligned: disc.inSync, at: 1)
                let visible = parts.filter { $0.bottom > $0.top }
                if count == 1 {
                    XCTAssertEqual(visible.first?.top, -44)
                    XCTAssertEqual(visible.last?.bottom, 44)
                    XCTAssertEqual(visible.first?.bottom, visible.last?.top)
                    continue
                }
                XCTAssertEqual(visible.count, count)
                for i in visible.indices {
                    let part = visible[i], slice = disc.slices[i]
                    XCTAssertEqual(part.x, slice.x * 88, accuracy: 0.0001)
                    XCTAssertEqual(part.solid, slice.solid, accuracy: 0.0001)
                    if i > 0 {
                        XCTAssertEqual(part.top - visible[i - 1].bottom, disc.cut(88), accuracy: 0.0001)
                    }
                }
            }
        }
    }
}
