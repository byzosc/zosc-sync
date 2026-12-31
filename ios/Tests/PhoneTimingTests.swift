import Foundation
import os
import XCTest
@testable import OscSync

final class ReceiverClockTests: XCTestCase {
    func testTwoOriginsAndHostProcessingDelay() throws {
        for origin: Int64 in [1000, 73_000_000_000_000] {
            var c = ReceiverClock()
            let t1: Int64 = 8_000_000
            XCTAssertEqual(c.probe(t1), "clock \(t1)")
            XCTAssertTrue(c.reply(t1, origin + 55, origin + 855, t1 + 910))
            XCTAssertEqual(try XCTUnwrap(c.offset), Double(origin - t1))
            XCTAssertFalse(c.reply(t1, origin + 55, origin + 855, t1 + 910))
            XCTAssertEqual(c.probes, 1)
        }
    }

    func testUnsolicitedImpossibleAndStaleReplies() {
        var c = ReceiverClock()
        XCTAssertFalse(c.reply(1, 10, 11, 3))
        _ = c.probe(100)
        XCTAssertFalse(c.reply(99, 100, 100, 110))
        XCTAssertFalse(c.reply(100, 100, 90, 110))
        XCTAssertFalse(c.reply(100, 0, .max, 110))
        XCTAssertFalse(c.reply(100, 0, 0, 500_000))
        XCTAssertNil(c.offset)
    }

    func testFastRepliesDriftJumpAndLoss() throws {
        var c = ReceiverClock()
        func sample(_ t: Int64, _ delta: Int64, _ rtt: Int64 = 200) {
            _ = c.probe(t)
            let mid = t + delta + rtt / 2
            c.reply(t, mid, mid, t + rtt)
        }
        sample(100, 10_000)
        sample(50_000, 12_000, 10_000)
        XCTAssertEqual(c.offset, 10_000, "慢回包不能拉偏钟差")
        for i: Int64 in 1...80 { sample(500_000 * i, 10_000 + i * 50) }
        XCTAssertEqual(try XCTUnwrap(c.offset), 14_000, accuracy: 60)
        sample(41_000_000, 400_000)
        XCTAssertNil(c.offset)
        sample(42_000_000, 400_000)
        XCTAssertEqual(c.offset, 400_000)
        XCTAssertFalse(c.expire(43_000_000))
        XCTAssertTrue(c.expire(46_000_000))
        XCTAssertNil(c.offset)
    }
}

final class ReceiverAudioTests: XCTestCase {
    private let audio = ReceiverAudio()
    private let time: Int64 = 1_000_000

    private func pcm(_ l: Int16 = 8192, _ r: Int16 = -16384) -> Data {
        var data = Data()
        for _ in 0..<352 {
            withUnsafeBytes(of: l.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: r.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    private func render(_ at: Int64, count: Int = 352, rate: Double = 44_100) -> [Float] {
        var buf = [Float](repeating: .nan, count: count * 2)
        audio.render(heard: at * 1000, frames: count, out: &buf, rate: rate)
        return buf
    }

    func testTimestampStartsStereoAtHeardWithoutSecondGainOrLatency() {
        let offset: Int64 = 300_000_000
        audio.sync(Double(offset))
        XCTAssertTrue(audio.put(stream: 8, frame: 678_901, at: time + offset, pcm: pcm(), now: time - 500_000))
        let samples = render(time - 1_000, count: 520, rate: 48_000)
        XCTAssertTrue(samples.prefix(94).allSatisfy { $0 == 0 })
        XCTAssertEqual(samples[100], 0.25)
        XCTAssertEqual(samples[101], -0.5)
        XCTAssertTrue(samples.suffix(120).allSatisfy { $0 == 0 })
        XCTAssertLessThan(audio.statistics.maxErrorUS, 24)
    }

    func testMissingTimeIsSilentAndNextPacketStartsOnItsOwnTime() {
        audio.put(stream: 1, frame: 0, at: time, pcm: pcm(), now: time - 100)
        audio.put(stream: 1, frame: 704, at: time + 15_964, pcm: pcm(-8192, 16384), now: time - 100)
        let s = render(time, count: 1100)
        XCTAssertEqual(s[300], 0.25)
        XCTAssertTrue(s[(353 * 2)..<(704 * 2)].allSatisfy { $0 == 0 })
        XCTAssertEqual(s[705 * 2], -0.25)
        XCTAssertEqual(s[705 * 2 + 1], 0.5)
        XCTAssertEqual(audio.statistics.missing, 1)
        XCTAssertEqual(audio.queued, 0)
    }

    func testClearStreamChangeAndBadTimelineSilencePendingSamples() {
        let p = pcm()
        audio.put(stream: 1, frame: 500, at: time, pcm: p, now: time)
        audio.clear()
        XCTAssertTrue(render(time).allSatisfy { $0 == 0 })
        audio.put(stream: 1, frame: 500, at: time, pcm: p, now: time)
        audio.put(stream: 2, frame: 0, at: time + 50_000, pcm: p, now: time)
        XCTAssertTrue(render(time).allSatisfy { $0 == 0 })
        XCTAssertFalse(audio.put(stream: 2, frame: 352, at: time + 250_000, pcm: p, now: time))
        XCTAssertTrue(render(time + 50_000).allSatisfy { $0 == 0 })
        for (stream, frame, at, pcm) in [(0, 0, time, p), (1, -1, time, p), (1, 0, .max, p), (1, 0, time, Data())] {
            audio.put(stream: 1, frame: 0, at: time, pcm: p, now: time)
            XCTAssertFalse(audio.put(stream: Int64(stream), frame: Int64(frame), at: at, pcm: pcm, now: time))
            XCTAssertEqual(audio.queued, 0)
        }
    }

    func testLateAndStalledOutputNeverCatchUpInABurst() {
        let p = pcm()
        XCTAssertFalse(audio.put(stream: 1, frame: 0, at: time - 100_000, pcm: p, now: time))
        XCTAssertEqual(audio.statistics.late, 1)
        for i in 0..<900 {
            let at = time + Int64((Double(i * 352) * 1e6 / 44100).rounded())
            audio.put(stream: 2, frame: Int64(i * 352), at: at, pcm: p, now: at - 100_000)
        }
        XCTAssertEqual(audio.queued, ReceiverAudio.capacity)
        XCTAssertGreaterThan(audio.statistics.overruns, 0)
        XCTAssertTrue(render(time + 9_000_000).allSatisfy { $0 == 0 })
        XCTAssertEqual(audio.queued, 0)
    }

    func testDifferentSampleRatesAndDriftingDeviceClock() {
        let p = pcm()
        for i in 0..<400 {
            let at = time + Int64((Double(i * 352) * 1e6 / 44100).rounded())
            audio.put(stream: 1, frame: Int64(i * 352), at: at, pcm: p, now: time - 50_000)
        }
        for i in 0..<290 {
            let at = time + Int64(Double(i * 512) * 1e6 / 48_009.6)
            let s = render(at, count: 512, rate: 48_000)
            XCTAssertEqual(s[80], 0.25)
            XCTAssertEqual(s[81], -0.5)
        }
        XCTAssertLessThan(audio.statistics.maxErrorUS, 80)
        XCTAssertGreaterThan(audio.statistics.rendered, 148_000)
    }
}
