import AppKit
import XCTest
@testable import OscSyncPanel

final class MenuMotionTests: XCTestCase {
    func testDropAndFill() {
        let start = Arrival(0)
        XCTAssertEqual(start.fill, 0)
        XCTAssertEqual(start.width * Osc.Size.disc, Osc.Size.discSmall * 19 / 24, accuracy: 0.001)
        XCTAssertGreaterThan(Arrival(0.085).width, start.width)
        XCTAssertLessThan(Arrival(0.18).width, Arrival(0.085).width)
        XCTAssertGreaterThan(Arrival(0.30).height, Arrival(0.30).width)
        XCTAssertGreaterThan(Arrival(0.36).width, Arrival(0.27).width)
        XCTAssertEqual(Arrival(0.29).transfer, 0)
        XCTAssertEqual(Arrival(0.46).transfer, 1)
        XCTAssertGreaterThan(Arrival(0.505).width, 1)
        XCTAssertLessThan(Arrival(0.505).height, 1)
        XCTAssertGreaterThan(Arrival(0.64).height, 1)
        XCTAssertEqual(Arrival(0.84).fill, 1)
        XCTAssertEqual(Arrival(1), .settled)
        XCTAssertEqual(Arrival.settled.width, 1, accuracy: 0.0001)
        XCTAssertEqual(Arrival.settled.height, 1, accuracy: 0.0001)
    }

    func testFlightContinuityAtBothRefreshRates() {
        let origin = CGSize(width: 80, height: -140)
        XCTAssertEqual(Arrival(0).displacement(from: origin), origin)
        XCTAssertEqual(Arrival.settled.displacement(from: origin), .zero)
        for hz in [60, 120] {
            var previous = Arrival(0)
            for tick in 1...hz {
                let frame = Arrival(Double(tick) / Double(hz))
                XCTAssertGreaterThanOrEqual(frame.fill, previous.fill)
                XCTAssertGreaterThanOrEqual(frame.fall, previous.fall)
                XCTAssertGreaterThanOrEqual(frame.transfer, previous.transfer)
                XCTAssertTrue((0...1).contains(frame.transfer))
                XCTAssertGreaterThanOrEqual(frame.merge, previous.merge)
                XCTAssertGreaterThanOrEqual(frame.reveal, frame.transfer)
                if frame.transfer > 0 { XCTAssertEqual(frame.merge, 1) }
                XCTAssertGreaterThan(frame.width, 0)
                XCTAssertGreaterThan(frame.height, 0)
                let a = previous.displacement(from: origin), b = frame.displacement(from: origin)
                XCTAssertLessThan(hypot(b.width - a.width, b.height - a.height), 1200 / Double(hz))
                XCTAssertLessThan(abs(frame.width - previous.width), 6 / Double(hz))
                XCTAssertLessThan(abs(frame.height - previous.height), 6 / Double(hz))
                previous = frame
            }
        }
    }

    @MainActor func testMenuTemplateAlwaysHasInk() async throws {
        for synced in [false, true] {
            for frame in 0...16 {
                let image = Glyph.frame(inSync: synced, progress: Double(frame) / 16)
                XCTAssertTrue(image.isTemplate)
                XCTAssertEqual(image.size, Glyph.image(inSync: synced).size)
                let pixels = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                let peak = (0..<pixels.pixelsHigh).map { y in
                    (0..<pixels.pixelsWide).map { x in pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0 }.max() ?? 0
                }.max() ?? 0
                XCTAssertGreaterThan(peak, 0.30, "frame \(frame)")
            }
        }
    }

    @MainActor func testReducedAndInterrupted() async throws {
        let motion = MenuMotion()
        motion.present(true, reduced: true)
        XCTAssertEqual(motion.arrow, 1)
        XCTAssertEqual(motion.arrival, .settled)
        motion.present(false, reduced: true)
        XCTAssertEqual(motion.arrow, 0)
        motion.present(true, reduced: false)
        motion.aligned(true)
        try await Task.sleep(for: .milliseconds(95))
        motion.present(false, reduced: false)
        motion.present(true, reduced: true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(motion.arrow, 1)
        XCTAssertEqual(motion.arrival, .settled)
        motion.present(false, reduced: true)
        XCTAssertEqual(motion.arrow, 0)
    }
}
