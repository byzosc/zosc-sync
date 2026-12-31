import Foundation
import os
import XCTest
@testable import OscSyncHost

final class ReceiverClockTests: XCTestCase {
    private static func block(_ index: Int, at start: Int64, stream: Int = 1) -> [String: Any] {
        let frame = Int64(index * 352)
        let pcm = Data(repeating: 32, count: 1408).base64EncodedString()
        return ["stream": stream, "frame": frame, "at": start + frame * 1_000_000 / 44_100, "pcm": pcm]
    }

    func testSelectedAudioPrecedingFirstClockReplyKeepsItsStart() throws {
        let host = FakeHost()
        host.selectSpeaker(true)
        host.firstClockReplyDelay = 0.058
        host.beforeFirstClockReply = { guest, now in
            for i in 0..<6 { guest.say(Self.block(i, at: now + 390_000)) }
        }
        try host.start()
        defer { host.stop() }
        let hits = OSAllocatedUnfairLock(initialState: 0)
        let receiver = MacReceiver(speaker: {
            FakeSpeaker { _, pcm in
                let n = pcm.filter { $0 != 0 }.count
                hits.withLock { $0 += n }
            }
        })
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        defer { receiver.stop() }
        until("clock reply", 2) { receiver.statistics.probes >= 1 }
        XCTAssertEqual(receiver.statistics.packets, 6)
        XCTAssertEqual(receiver.statistics.beforeSync, 6)
        XCTAssertEqual(hits.withLock { $0 }, 0, "Early packets must wait for their deadlines")
        until("scheduled samples", 1) { hits.withLock { $0 } > 0 }
        XCTAssertEqual(receiver.statistics.late, 0)
        XCTAssertEqual(receiver.statistics.missing, 0)
        XCTAssertEqual(receiver.statistics.invalid, 0)
    }

    func testFlushBeforeFirstClockReplyKeepsOnlyFreshAudio() throws {
        let host = FakeHost()
        host.selectSpeaker(true)
        host.beforeFirstClockReply = { guest, now in
            guest.say(Self.block(0, at: now + 320_000))
            guest.say(["flush": true])
            guest.say(Self.block(1, at: now + 320_000))
            guest.say(Self.block(2, at: now + 320_000))
        }
        try host.start()
        defer { host.stop() }
        let receiver = MacReceiver(speaker: { FakeSpeaker { _, _ in } })
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        defer { receiver.stop() }
        until("clock reply", 2) { receiver.statistics.probes >= 1 }
        XCTAssertEqual(receiver.statistics.flushes, 1)
        XCTAssertEqual(receiver.statistics.packets, 2)
        XCTAssertEqual(receiver.statistics.invalid, 0)
    }

    private func initialAudio(selected: Bool = true, delay: Double = 0,
                              send: @escaping (FakeHost.Guest, Int64) -> Void) throws
        -> (stats: MacReceiver.Statistics, opens: Int) {
        let host = FakeHost()
        host.selectSpeaker(selected)
        host.firstClockReplyDelay = delay
        host.beforeFirstClockReply = send
        try host.start()
        defer { host.stop() }
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let receiver = MacReceiver(speaker: {
            opens.withLock { $0 += 1 }
            return FakeSpeaker { _, _ in }
        })
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        defer { receiver.stop() }
        until("valid clock", 2) { receiver.statistics.probes >= 1 }
        return (receiver.statistics, opens.withLock { $0 })
    }

    // Hold the first reply past the retry. Insert its original timestamps
    // between PCM lines on the same connection, before the valid reply.
    private func retryTraffic(_ send: @escaping (FakeHost.Guest, Int64, [String: Int64]) -> Void)
        -> (FakeHost.Guest, Int64) -> Void {
        return { guest, read in
            guard let command = guest.h.log.commands.last, command.hasPrefix("clock "),
                  let t1 = Int64(command.dropFirst(6)) else { XCTFail("missing first probe"); return }
            let stale = ["clock": t1, "t2": read, "t3": read]
            guest.say(Self.block(0, at: read + 800_000, stream: 1))
            guest.h.beforeFirstClockReply = { next, now in send(next, now, stale) }
        }
    }

    func testStaleEchoPreservesWholeShortSoundOnRetry() throws {
        let result = try initialAudio(delay: 2, send: retryTraffic { guest, now, stale in
            for i in 0..<6 { guest.say(Self.block(i, at: now + 350_000, stream: 2)) }
            guest.say(stale)
        })
        XCTAssertEqual(result.stats.beforeSync, 7)
        XCTAssertEqual(result.stats.packets, 6)
        XCTAssertEqual(result.opens, 1)
    }

    func testStaleEchoKeepsBothMarkersAtSpeaker() throws {
        let host = FakeHost()
        host.selectSpeaker(true)
        host.firstClockReplyDelay = 2
        host.beforeFirstClockReply = retryTraffic { guest, now, stale in
            let end = Data(repeating: 224, count: 1408).base64EncodedString()
            for i in 0..<12 {
                if i == 9 { guest.say(stale) }
                var block = Self.block(i, at: now + 350_000, stream: 2)
                if i >= 9 { block["pcm"] = end }
                guest.say(block)
            }
        }
        try host.start()
        defer { host.stop() }
        let hits = OSAllocatedUnfairLock(initialState: (start: 0, end: 0))
        let receiver = MacReceiver(speaker: {
            FakeSpeaker(rate: 44_100) { _, samples in
                let start = samples.filter { $0 > 0 }.count
                let end = samples.filter { $0 < 0 }.count
                hits.withLock { $0.start += start; $0.end += end }
            }
        })
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        defer { receiver.stop() }
        until("end marker", 2) { hits.withLock { $0.end > 0 } }
        let counts = hits.withLock { $0 }
        print("RETRY firstMarkerSamples=\(counts.start) finalMarkerSeen=\(counts.end > 0)")
        XCTAssertGreaterThan(counts.start, 0)
        XCTAssertEqual(receiver.statistics.packets, 12)
        XCTAssertEqual(receiver.statistics.missing, 0)
    }

    func testStaleEchoBetweenPacketsKeepsStartAtEveryDelay() throws {
        for lead: Int64 in [250_000, 500_000, 1_500_000] {
            let result = try initialAudio(delay: 2, send: retryTraffic { guest, now, stale in
                for i in 0..<12 {
                    if i == 9 { guest.say(stale) }
                    guest.say(Self.block(i, at: now + lead, stream: 2))
                }
            })
            let s = result.stats
            print("RETRY leadUs=\(lead) beforeSync=\(s.beforeSync) accepted=\(s.packets) missing=\(s.missing) late=\(s.late) invalid=\(s.invalid)")
            XCTAssertEqual(s.beforeSync, 13)
            XCTAssertEqual(s.packets, 12)
            XCTAssertEqual(s.missing + s.late + s.invalid, 0)
            XCTAssertEqual(result.opens, 1)
        }
    }

    func testStaleEchoCannotUndoFlushOrMute() throws {
        for mute in [false, true] {
            let result = try initialAudio(delay: 2, send: retryTraffic { guest, now, stale in
                guest.say(Self.block(0, at: now + 350_000, stream: 2))
                guest.say(stale)
                if mute {
                    let id = "abcd1234"
                    guest.say(["phase": "on", "listener": id, "mute": true,
                               "receivers": [["id": id, "on": true]]])
                } else { guest.say(["flush": true]) }
                guest.say(Self.block(1, at: now + 350_000, stream: 2))
                guest.say(stale)
                guest.report()
            })
            XCTAssertEqual(result.stats.flushes, mute ? 0 : 1)
            XCTAssertEqual(result.stats.beforeSync, mute ? 2 : 3)
            XCTAssertEqual(result.stats.packets, mute ? 0 : 1)
            XCTAssertEqual(result.opens, mute ? 0 : 1)
        }
    }

    func testStaleEchoDoesNotValidateLateOrRewoundPackets() throws {
        for late in [true, false] {
            let result = try initialAudio(delay: 2, send: retryTraffic { guest, now, stale in
                guest.say(Self.block(1, at: now + (late ? -150_000 : 350_000), stream: 2))
                guest.say(stale)
                if !late { guest.say(Self.block(0, at: now + 350_000, stream: 2)) }
            })
            XCTAssertEqual(result.opens, 0)
            XCTAssertEqual(result.stats.late, late ? 1 : 0)
            XCTAssertEqual(result.stats.invalid, late ? 0 : 1)
        }
    }

    func testStaleEchoCannotSubstituteForRejectedCurrentReply() throws {
        let result = try initialAudio(delay: 2, send: retryTraffic { guest, now, stale in
            guest.h.firstClockReplyDelay = 0.145
            guest.say(Self.block(0, at: now + 900_000, stream: 2))
            guest.say(stale)
            guest.say(stale)
        })
        print("RETRY ignored=\(result.stats.staleClockReplies) accepted=\(result.stats.packets) opens=\(result.opens)")
        XCTAssertEqual(result.stats.staleClockReplies, 2)
        XCTAssertEqual(result.stats.beforeSync, 2)
        XCTAssertEqual(result.stats.packets, 0)
        XCTAssertEqual(result.opens, 0)
    }

    func testPendingAudioNeverOpensAfterDeselectionMuteOrCalibration() throws {
        let unselected = try initialAudio(selected: false) { guest, now in
            guest.say(Self.block(0, at: now + 350_000))
        }
        XCTAssertEqual(unselected.opens, 0)
        XCTAssertEqual(unselected.stats.packets, 0)
        XCTAssertEqual(unselected.stats.beforeSync, 0)
        for action in ["deselect", "mute", "calibrate", "stop"] {
            let result = try initialAudio { guest, now in
                guest.say(Self.block(0, at: now + 350_000))
                let id = "abcd1234"
                let row: [String: Any] = ["id": id, "on": action != "deselect"]
                guest.say(["phase": action == "stop" ? "off" : "on", "listener": id,
                           "receivers": [row], "mute": action == "mute",
                           "calibration": action == "calibrate" ? "running" : ""])
                guest.say(Self.block(1, at: now + 350_000))
                guest.report() // Reselecting cannot recover the discarded samples.
            }
            XCTAssertEqual(result.opens, 0, action)
            XCTAssertEqual(result.stats.packets, 0, action)
            XCTAssertEqual(result.stats.beforeSync, 1, action)
        }
    }

    func testPendingAudioChecksExpiryAndTimelineBeforeOpening() throws {
        let expired = try initialAudio { guest, now in
            guest.say(Self.block(0, at: now - 180_000))
        }
        XCTAssertEqual(expired.opens, 0)
        XCTAssertEqual(expired.stats.late, 1)
        let rewind = try initialAudio { guest, now in
            guest.say(Self.block(1, at: now + 350_000))
            guest.say(Self.block(0, at: now + 350_000))
        }
        XCTAssertEqual(rewind.opens, 0)
        XCTAssertEqual(rewind.stats.invalid, 1)
        let rejected = try initialAudio(delay: 0.145) { guest, now in
            guest.say(Self.block(0, at: now + 700_000))
        }
        XCTAssertEqual(rejected.opens, 0)
        XCTAssertEqual(rejected.stats.packets, 0, "A new probe cannot revive the old packet")
    }

    func testPendingAudioBoundAndStreamChange() throws {
        let replaced = try initialAudio { guest, now in
            guest.say(Self.block(0, at: now + 350_000))
            guest.say(Self.block(0, at: now + 350_000, stream: 2))
        }
        XCTAssertEqual(replaced.opens, 1)
        XCTAssertEqual(replaced.stats.packets, 1)
        let burst = try initialAudio { guest, now in
            for i in 0..<42 { guest.say(Self.block(i, at: now + 350_000)) }
        }
        XCTAssertEqual(burst.opens, 1)
        XCTAssertEqual(burst.stats.packets, 26)
        XCTAssertEqual(burst.stats.beforeSync, 42)
        XCTAssertEqual(burst.stats.beforeSyncOverruns, 16)
        XCTAssertEqual(burst.stats.missing, 0)
        XCTAssertEqual(burst.stats.invalid, 0)
    }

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

    func testSlowClockReplyDoesNotFlushPlayableAudio() throws {
        var c = ReceiverClock()
        let origin: Int64 = 1_000_000
        _ = c.probe(origin)
        XCTAssertTrue(c.reply(origin, origin + 1_000, origin + 1_000, origin + 2_000))
        // A delayed reply arrives just as the previous minimum RTT ages out.
        // The two clocks still agree; only the return leg was delayed.
        let probe = origin + 2_000_000
        _ = c.probe(probe)
        _ = c.reply(probe, probe + 1_000, probe + 1_000, probe + 58_000)
        XCTAssertEqual(try XCTUnwrap(c.offset), 0, accuracy: 100)
        let next = probe + 500_000
        _ = c.probe(next)
        XCTAssertTrue(c.reply(next, next + 1_000, next + 1_000, next + 2_000))
        XCTAssertEqual(try XCTUnwrap(c.offset), 0, accuracy: 100)
    }

    func testSlowFirstProbeCanBeRefinedOncePerClockEpoch() {
        var c = ReceiverClock()
        for origin: Int64 in [1_000_000, 6_000_000] {
            // Either the outbound or the inbound leg can be the slow one.
            let leg: Int64 = origin == 1_000_000 ? 57_000 : 1_000
            _ = c.probe(origin)
            XCTAssertTrue(c.reply(origin, origin + leg, origin + leg + 500, origin + 58_500))
            let next = origin + 200_000
            _ = c.probe(next)
            XCTAssertTrue(c.reply(next, next + 1_000, next + 1_000, next + 2_000))
            XCTAssertEqual(c.offset, 0)
            XCTAssertTrue(c.expire(next + ReceiverClock.lifetime + 2_000))
        }
    }

    func testConflictingOrConfirmedClocksStillRequireFreshSync() {
        for confirmed in [false, true] {
            var c = ReceiverClock()
            for t: Int64 in (confirmed ? [0, 200_000] : [0]) {
                _ = c.probe(t)
                XCTAssertTrue(c.reply(t, t + 1_000, t + 1_000, t + 58_000))
            }
            // The intervals don't overlap, or two readings already agreed.
            _ = c.probe(400_000)
            let host: Int64 = confirmed ? 401_000 : 405_000
            XCTAssertFalse(c.reply(400_000, host, host, 402_000))
            XCTAssertNil(c.offset)
        }
    }

    func testOldOrSimilarlySlowProbeCannotRebaseClock() {
        for (t, rtt): (Int64, Int64) in [(2_000_000, 2_000), (200_000, 52_000)] {
            var c = ReceiverClock()
            _ = c.probe(0)
            XCTAssertTrue(c.reply(0, 1_000, 1_000, 58_000))
            _ = c.probe(t)
            let mid = t + rtt / 2
            XCTAssertFalse(c.reply(t, mid, mid, t + rtt))
            XCTAssertNil(c.offset)
        }
    }

    func testDelayedFirstReplyKeepsQueuedStereoAndLocalBoostOnLoopback() throws {
        let host = FakeHost()
        host.firstClockReplyDelay = 0.058
        host.selectSpeaker(true)
        try host.start()
        defer { host.stop() }
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let receiver = MacReceiver(speaker: {
            FakeSpeaker { _, pcm in
                let n = pcm.filter { $0 != 0 }.count
                heard.withLock { $0 += n }
            }
        })
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        defer { receiver.stop() }
        until("first clock", 2) { receiver.statistics.probes == 1 }
        host.audio(after: 410_000)
        until("queued", 1) { receiver.statistics.packets == 1 }
        receiver.quietBoost = true
        XCTAssertTrue(receiver.quietBoost)
        until("confirmation", 1) { receiver.statistics.probes >= 2 }
        XCTAssertTrue(receiver.quietBoost)
        until("first packet reached the fake speaker", 1) { heard.withLock { $0 } > 0 }
        XCTAssertEqual(receiver.statistics.missing, 0)
        host.flushAudio()
        until("explicit flush", 1) { !receiver.quietBoost && receiver.statistics.flushes == 1 }
    }

    func testSlowOutboundClockProbeDoesNotShiftRendering() throws {
        var c = ReceiverClock()
        _ = c.probe(0)
        XCTAssertTrue(c.reply(0, 200, 200, 400))
        for i in 1...5 {
            let t = Int64(i) * 500_000
            _ = c.probe(t)
            _ = c.reply(t, t + 16_000, t + 16_000, t + 16_200)
            XCTAssertEqual(try XCTUnwrap(c.offset), 0, accuracy: 150)
        }
        XCTAssertTrue(c.expire(6_000_000))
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

    func testInputMeterRequiresContinuousStereoAndResetsOnGaps() {
        var meter = MacReceiver.Meter()
        let low = pcm(-1023, 500), zero = pcm(0, 0)
        var frame: Int64 = 0
        func feed(_ data: Data, stream: Int64 = 1) -> MacReceiver.InputSignal? {
            defer { frame += 352 }
            return meter.observe(data, stream: stream, frame: frame)
        }
        for _ in 0..<250 { XCTAssertNil(feed(low)) }
        XCTAssertEqual(feed(low), .quiet)
        XCTAssertNil(feed(pcm(0, .min)), "A loud right channel must clear the hint immediately")
        for _ in 0..<250 { XCTAssertNil(feed(zero)) }
        frame += 352
        XCTAssertNil(feed(zero), "A lost packet is not digital silence")
        for _ in 0..<249 { XCTAssertNil(feed(zero)) }
        XCTAssertEqual(feed(zero), .silent)
        XCTAssertNil(feed(low), "A silent pause does not count as sustained quiet playback")
        for _ in 0..<249 { XCTAssertNil(feed(low)) }
        XCTAssertEqual(feed(low), .quiet)
        XCTAssertNil(feed(low, stream: 2))
        for _ in 0..<249 { XCTAssertNil(feed(low, stream: 2)) }
        XCTAssertNil(feed(pcm(1024, 0), stream: 2))
    }

    func testReceiverBoostIsLocalRampedAndBoundedOnBothChannels() {
        audio.sync(0)
        let weak = pcm(535, -267)
        // Test the same order of magnitude as a low-level desktop mix.
        for i in 0..<70 {
            let frame = Int64(i * 352)
            let data = i == 52 ? pcm(Int16.max, Int16.min) : i == 53 ? pcm(0, 0) : weak
            XCTAssertTrue(audio.put(stream: 1, frame: frame, at: time + frame * 1_000_000 / 44_100,
                                    pcm: data, now: time - 100))
        }
        XCTAssertFalse(audio.quietBoost)
        XCTAssertEqual(render(time)[0], 535.0 / 32768)
        audio.quietBoost = true
        let lifted = render(time + 7_982, count: 51 * 352)
        XCTAssertEqual(lifted[0], 535.0 / 32768, accuracy: 0.0001)
        XCTAssertEqual(lifted[16000 * 2], 535.0 * 8 / 32768, accuracy: 0.0001)
        XCTAssertEqual(lifted[16000 * 2 + 1], -267.0 * 8 / 32768, accuracy: 0.0001)
        let loud = render(time + 52 * 352 * 1_000_000 / 44100)
        XCTAssertTrue(loud.allSatisfy { $0.isFinite && abs($0) <= 1 })
        XCTAssertEqual(loud[64], 32767.0 / 32768)
        XCTAssertEqual(loud[65], -1)
        let quiet = render(time + 53 * 352 * 1_000_000 / 44100)
        XCTAssertTrue(quiet[2..<698].allSatisfy { $0 == 0 })
        XCTAssertEqual(audio.statistics.missing, 0)
        XCTAssertEqual(audio.statistics.deviceGaps, 0)
        audio.clear()
        XCTAssertFalse(audio.quietBoost)
        audio.quietBoost = true
        XCTAssertFalse(audio.quietBoost)
    }

    func testBoostOffAndStreamReplacementRestoreOriginalLevel() {
        audio.sync(0)
        for i in 0..<72 {
            let frame = Int64(i * 352)
            XCTAssertTrue(audio.put(stream: 1, frame: frame, at: time + frame * 1_000_000 / 44100,
                                    pcm: pcm(2000, -4000), now: time - 10))
        }
        audio.quietBoost = true
        let first = render(time, count: 18081, rate: 48000)
        XCTAssertEqual(first.last!, -0.25, accuracy: 0.00001)
        XCTAssertEqual(first[first.count - 2], 0.125, accuracy: 0.00001)
        audio.quietBoost = false
        let off = render(time + 376688, count: 3000, rate: 48000)
        XCTAssertEqual(off.last!, -4000.0 / 32768)
        audio.quietBoost = true
        XCTAssertTrue(audio.put(stream: 2, frame: 0, at: time + 600000,
                                pcm: pcm(2000, -4000), now: time + 500000))
        XCTAssertFalse(audio.quietBoost)
        XCTAssertEqual(render(time + 600000)[0], 2000.0 / 32768)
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

    func testContiguousPacketsDoNotInsertSilentSamplesAtRoundedBoundaries() {
        let p = pcm()
        for i in 0..<360 {
            let frame = Int64(i * 352)
            let at = time + frame * 1_000_000 / 44_100
            XCTAssertTrue(audio.put(stream: 1, frame: frame, at: at, pcm: p, now: time - 50_000))
        }
        for i in 0..<260 {
            let at = time + Int64(i * 512) * 1_000_000 / 48_000
            _ = render(at, count: 512, rate: 48_000)
        }
        XCTAssertEqual(audio.statistics.rendered, 260 * 512)
        XCTAssertEqual(audio.statistics.uncovered, 0)
        XCTAssertEqual(audio.statistics.deviceGaps, 0)
    }

    func testSilentPacketsAndPreRollDoNotReportUncoveredAudio() {
        XCTAssertTrue(audio.put(stream: 1, frame: 0, at: time, pcm: pcm(0, 0), now: time - 1000))
        _ = render(time - 1000, count: 384, rate: 48_000)
        XCTAssertEqual(audio.statistics.uncovered, 0)
        _ = render(time + 7000, count: 480, rate: 48_000)
        XCTAssertGreaterThan(audio.statistics.uncovered, 420)
        let prior = audio.statistics.uncovered
        audio.clear()
        _ = render(time + 100_000, count: 480, rate: 48_000)
        XCTAssertEqual(audio.statistics.uncovered, prior)
        XCTAssertEqual(audio.statistics.deviceGaps, 0)
    }

    func testClockCorrectionDoesNotSkipOrRepeatAudioButDeviceStallStillSkips() {
        var p = Data()
        for i in 0..<352 {
            var v = Int16(i + 1).littleEndian
            withUnsafeBytes(of: &v) { p.append(contentsOf: $0); p.append(contentsOf: $0) }
        }
        XCTAssertTrue(audio.put(stream: 1, frame: 0, at: time, pcm: p, now: time - 10_000))
        _ = render(time, count: 64)
        audio.sync(1_600)
        let forward = render(time + 1_451, count: 64)
        XCTAssertEqual(forward[0] * 32768, 65, accuracy: 1)
        audio.sync(-1_200)
        let back = render(time + 2_902, count: 64)
        XCTAssertEqual(back[0] * 32768, 129, accuracy: 2)
        XCTAssertTrue(render(time + 50_000, count: 64).allSatisfy { $0 == 0 })
        XCTAssertEqual(audio.statistics.deviceGaps, 1)
    }

    func testFirstClockRefinementKeepsSampleOrderInBothDirections() {
        for shift in [-28_000.0, 28_000.0] {
            let q = ReceiverAudio()
            for i in 0..<10 {
                let frame = Int64(i * 352)
                XCTAssertTrue(q.put(stream: 1, frame: frame, at: time + frame * 1_000_000 / 44_100,
                                    pcm: pcm(Int16(i + 1), -100), now: time - 50_000))
            }
            var out = [Float](repeating: 0, count: 704)
            for i in 0..<9 {
                if i == 2 { q.sync(shift) }
                let at = time * 1_000 + Int64(i * 352) * 1_000_000_000 / 44_100
                q.render(heard: at, frames: 352, out: &out, rate: 44_100)
                XCTAssertEqual(out[352] * 32768, Float(i + 1))
                XCTAssertEqual(out[353] * 32768, -100)
            }
            XCTAssertEqual(q.statistics.uncovered, 0)
        }
    }

    func testClockRefinementBeforeFirstSampleRetimesTheWaitingPacketImmediately() {
        audio.sync(-8_000)
        XCTAssertTrue(audio.put(stream: 1, frame: 0, at: time, pcm: pcm(), now: time - 80_000))
        XCTAssertTrue(render(time - 8_000, count: 384, rate: 48_000).allSatisfy { $0 == 0 })
        audio.sync(0)
        let first = render(time, count: 64, rate: 48_000)
        XCTAssertEqual(first[0], 0.25)
        XCTAssertEqual(first[1], -0.5)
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

    func testReceiverChangeKeepsOnlyFutureStereoAtEveryLatency() {
        let offset: Int64 = 9_000_000_000
        let old = pcm(-8192, 8192), fresh = pcm()
        for latency in [11_025, 22_050, 66_150] {
            let queue = ReceiverAudio()
            queue.sync(Double(offset))
            let first = time + Int64(latency) * 1_000_000 / 44_100
            for i in 0..<100 {
                let frame = Int64(i * 352)
                XCTAssertTrue(queue.put(stream: 7, frame: frame,
                                        at: first + offset + frame * 1_000_000 / 44_100,
                                        pcm: i < 70 ? old : fresh, now: time))
            }
            queue.quietBoost = true
            let changed = first + 560_000
            XCTAssertTrue(queue.prepareReplacement(at: changed, reason: .change))
            XCTAssertFalse(queue.quietBoost)
            XCTAssertEqual(queue.queued, 30)
            let s = queue.statistics
            XCTAssertEqual(s.expiredOnChange, 70)
            XCTAssertEqual(s.expiredOnStall, 0)
            XCTAssertEqual(s.missing, 0)
            var output = [Float](repeating: .nan, count: 256)
            queue.render(heard: changed * 1000, frames: 128, out: &output, rate: 48_000)
            for i in stride(from: 0, to: output.count, by: 2) {
                XCTAssertEqual(output[i], 0.25)
                XCTAssertEqual(output[i + 1], -0.5)
            }
            print("BOUND latency=\(latency) discarded=\(s.expiredOnChange) retained=\(queue.queued) stereoFrames=\(queue.statistics.rendered)")
            XCTAssertFalse(queue.prepareReplacement(at: first + 900_000, reason: .change))
            XCTAssertEqual(queue.statistics.expiredOnChange, 100)
            XCTAssertEqual(queue.queued, 0)
        }
    }

    func testStallDeadlineUsesHostClockAndKeepsOnlyPlayableStereo() {
        let offset: Int64 = 9_000_000_000
        audio.sync(Double(offset))
        let old = pcm(4096, 4096), fresh = pcm()
        for i in 0..<100 {
            let frame = Int64(i * 352)
            let at = time + offset + frame * 1_000_000 / 44_100
            XCTAssertTrue(audio.put(stream: 3, frame: frame, at: at, pcm: i < 70 ? old : fresh,
                                    now: time - 1_500_000))
        }
        audio.quietBoost = true
        XCTAssertFalse(audio.stalled(at: time - 50_000))
        XCTAssertFalse(audio.stalled(at: time + 507_000))
        XCTAssertTrue(audio.stalled(at: time + 509_000))
        XCTAssertTrue(audio.prepareReplacement(at: time + 560_000))
        XCTAssertEqual(audio.queued, 30)
        XCTAssertEqual(audio.statistics.expiredOnStall, 70)
        XCTAssertEqual(audio.statistics.missing, 0)
        XCTAssertFalse(audio.quietBoost)
        XCTAssertEqual(render(time + 560_000, count: 1), [0.25, -0.5])
        XCTAssertFalse(audio.stalled(at: time + 560_000))
        audio.clear()
        XCTAssertFalse(audio.stalled(at: time + 8_000_000))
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

    func testFakeSpeakerSkipsMissedCallbacksInsteadOfDeliveringOldAudio() throws {
        let skipped = OSAllocatedUnfairLock(initialState: 0)
        let rendered = OSAllocatedUnfairLock(initialState: [Int64]())
        let done = DispatchSemaphore(value: 0)
        let speaker = FakeSpeaker { _, _ in
            if rendered.withLock({ $0.count == 1 }) { Thread.sleep(forTimeInterval: 0.08) }
            else { done.signal() }
        }
        speaker.timing = { n, _, _, _ in skipped.withLock { $0 += n } }
        try speaker.start { at, n, buf in
            buf.update(repeating: 0, count: n * 2)
            rendered.withLock { $0.append(at) }
        }
        defer { speaker.stop() }
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
        let times = rendered.withLock { $0 }
        XCTAssertGreaterThanOrEqual(skipped.withLock { $0 }, 5 * 512)
        if times.count >= 2 { XCTAssertGreaterThan(times[1] - times[0], 60_000_000) }
    }
}
