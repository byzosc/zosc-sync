import Foundation
import os
import XCTest
@testable import OscSyncHost

final class OutputTests: XCTestCase {
    private var box: UserDefaults!
    private let suite = "oscsync-output-tests-\(getpid())"
    private let speakers = OSAllocatedUnfairLock(initialState: 0)
    private let searches = OSAllocatedUnfairLock(initialState: 0)
    private let level = OSAllocatedUnfairLock(initialState: 42.0)
    private let tap = FakeTap()

    override func setUp() {
        box = UserDefaults(suiteName: suite)
        box.removePersistentDomain(forName: suite)
    }
    override func tearDown() { box.removePersistentDomain(forName: suite) }

    private func make() -> HostSync {
        let w = HostSync.World(outputs: { [.init(raw: "one", name: "Speaker", on: true)] },
            speaker: { [speakers] _ in
                speakers.withLock { $0 += 1 }
                return FakeSpeaker { _, _ in }
            }, volume: { [level] _ in level.withLock { $0 } },
            setVolume: { [level] _, value in level.withLock { $0 = value } },
            pods: { [searches] wait, _ in
                if wait { searches.withLock { $0 += 1 } }
                return []
            }, scan: {}, own: { [tap] in OwnSound(tap: tap, playing: { false }) })
        let s = HostSync(w, settings: box)
        s.retryStep = 0.06
        return s
    }

    func testStrictBooleansAndStrictCommands() {
        let s = make()
        XCTAssertEqual(OutputTargets(s.state()["targets"]), OutputTargets())
        for raw: Any in [NSNull(), ["speaker": true], ["speaker": 1, "pod": 0],
                         ["speaker": true, "pod": "false"] as [String: Any]] {
            XCTAssertNil(OutputTargets(raw))
        }
        for command in ["targets", "targets 0", "targets 1 0 1", "targets 2 1", "targets 1.0 0",
                        "targets 1  0", "targets 0 yes", "targets +1 1", "targets 00 0"] {
            XCTAssertEqual(s.command(command)?.code, "bad_value", command)
        }
        XCTAssertEqual(s.targets, OutputTargets())
        XCTAssertFalse(s.wanted)
    }

    func testSelectionPersistsThroughStopWithoutEditingOtherControls() {
        let s = make()
        s.podVolume = 14; s.linked = false; s.podName = "Pod"; s.output = "one"
        XCTAssertNil(s.command("targets 0 0"))
        XCTAssertEqual(s.status.phase, .off)
        let first = NetSource(Greeting(rate: 48000, id: "", name: "First"))
        s.play(first)
        until("全不选时保留会话") { s.status.phase == .on }
        XCTAssertTrue(first.alive)
        s.mute = true
        let engine = s.engine
        XCTAssertNil(s.command("targets 0 0"))
        XCTAssertTrue(engine === s.engine)
        XCTAssertNil(s.command("targets 1 0"))
        until("只听电脑") { s.status.phase == .on }
        XCTAssertTrue(first.alive); XCTAssertTrue(s.mute)
        XCTAssertEqual(s.speakerVolume, 42); XCTAssertEqual(s.podVolume, 14)
        XCTAssertFalse(s.linked); XCTAssertEqual(s.output, "one"); XCTAssertEqual(s.podName, "Pod")
        XCTAssertEqual(s.command("calibrate")?.code, "not_allowed")
        XCTAssertTrue(s.state()["err"] is NSNull)
        s.turnOff()
        let second = NetSource(Greeting(rate: 44100, id: "", name: "Second"))
        s.play(second)
        until("下一来源继承选择") { s.status.phase == .on }
        XCTAssertEqual(s.targets, OutputTargets(speaker: true, pod: false))
        XCTAssertEqual(searches.withLock { $0 }, 0)
        s.turnOff()
        XCTAssertEqual(make().targets, OutputTargets(speaker: true, pod: false))
    }

    func testReopeningHostPreservesThePairWithoutStartingAudio() {
        XCTAssertEqual(make().targets, OutputTargets())
        for pair in [OutputTargets(speaker: false), OutputTargets(speaker: false, pod: false),
                     OutputTargets(pod: false), OutputTargets()] {
            let current = make()
            XCTAssertNil(current.command(pair.command))
            XCTAssertEqual(current.command("targets 1 yes")?.code, "bad_value")
            let reopened = make()
            XCTAssertEqual(reopened.targets, pair)
            XCTAssertEqual(OutputTargets(reopened.state()["targets"]), pair)
            XCTAssertEqual(reopened.status.phase, .off)
            XCTAssertFalse(reopened.wanted)
            XCTAssertNil(reopened.engine)
            XCTAssertNil(reopened.state()["layoutEpoch"])
        }
        XCTAssertEqual(speakers.withLock { $0 }, 0)
        XCTAssertEqual(searches.withLock { $0 }, 0)
    }

    func testBrokenSavedPairCannotEnableEitherSpeaker() {
        for value: Any in ["bad", "1", 11, "01x", ["speaker": true], ["speaker": 0, "pod": 1]] {
            box.set(value, forKey: "host.primaryTargets")
            let s = make()
            XCTAssertEqual(s.targets, OutputTargets(speaker: false, pod: false))
            XCTAssertFalse(s.wanted)
            XCTAssertNil(s.command("targets 0 1"))
            XCTAssertEqual(make().targets, OutputTargets(speaker: false))
        }
    }

    func testMissingPodNeverOpensSpeakerAndChangeCancelsRetries() {
        let s = make(), sender = NetSource(Greeting(rate: 48000, id: "", name: "Source"))
        defer { s.turnOff() }
        XCTAssertNil(s.command("targets 0 1"))
        s.play(sender)
        until("只找 HomePod") { s.status.problem == .noPod && self.searches.withLock { $0 } >= 2 }
        XCTAssertEqual(s.status.phase, .connecting)
        XCTAssertEqual(OutputTargets(s.state()["targets"]), OutputTargets(speaker: false))
        XCTAssertEqual(speakers.withLock { $0 }, 0)
        XCTAssertTrue(sender.alive)
        XCTAssertNil(s.command("targets 0 0"))
        until("不再等待") { s.status.phase == .on }
        let old = searches.withLock { $0 }
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(searches.withLock { $0 }, old)
        XCTAssertEqual(speakers.withLock { $0 }, 0)
        XCTAssertTrue(sender.alive)
    }

    func testLocalCaptureStaysMutedAcrossMissingPodAndSilentSelection() {
        let s = make()
        s.command("targets 0 1")
        s.turnOn()
        until("抓住原声再找音箱") { self.tap.log.open && self.searches.withLock { $0 } >= 2 }
        XCTAssertEqual(tap.log.muted, true)
        s.command("targets 0 0")
        until("都不选也不透传") { s.status.phase == .on }
        s.command("targets 1 0")
        until("只放本机") { s.status.phase == .on }
        let opened = speakers.withLock { $0 }
        XCTAssertEqual(opened, 1)
        s.command("targets 0 1")
        until("又在找") { s.status.problem == .noPod }
        XCTAssertEqual(speakers.withLock { $0 }, opened)
        XCTAssertEqual(tap.log.begins, 1); XCTAssertEqual(tap.log.stops, 0)
        XCTAssertTrue(tap.log.open); XCTAssertEqual(tap.log.muted, true)
        s.turnOff()
        until("停下才放开") { !self.tap.log.open }
    }

    func testVariableRenderSizesAndClockBase() {
        let t = Clock.nanos(), host = Clock.nanos(host: mach_absolute_time())
        XCTAssertLessThan(abs(host - t), 2_000_000)
        XCTAssertLessThan(abs(Int64(DispatchTime.now().uptimeNanoseconds) - Clock.nanos()), 2_000_000)
        let q = ReceiverAudio(), p = Data(repeating: 16, count: 1408)
        for i in 0..<12 {
            q.put(stream: 1, frame: Int64(i * 352), at: 5_000_000 + Int64(i * 352) * 1_000_000 / 44100, pcm: p, now: 4_900_000)
        }
        var total = 0
        for n in [128, 256, 512, 1024, 128, 512] {
            var buf = [Float](repeating: .nan, count: n * 2)
            q.render(heard: 5_000_000_000 + Int64(total) * 1_000_000_000 / 48000, frames: n, out: &buf, rate: 48000)
            total += n
            XCTAssertTrue(buf.allSatisfy { $0 > 0 })
        }
        XCTAssertEqual(q.statistics.rendered, total)
    }

    func testHostDoesNotReplayAMissedDeviceBlock() {
        let mix = Ring()
        for i in 0..<8_000 {
            let value: Float = (441..<882).contains(i) ? 1 : 0
            mix.add(value, value)
        }
        mix.commit()
        let chase = Engine.Chase(mix: mix, t0: 0, latency: 0)
        var out = [Float](repeating: 0, count: 960)
        chase.fill(0, 480, &out, rate: 48_000, offset: 0)
        // 跳过有声的第二块，第三次回调不能再补播第二块。
        chase.fill(20_000_000, 480, &out, rate: 48_000, offset: 0)
        XCTAssertEqual(chase.jumps, 1)
        XCTAssertTrue(out.suffix(600).allSatisfy { abs($0) < 0.001 })
        XCTAssertFalse(chase.settled)
    }

    func testPodOnlyDoesNotRestoreSystemSoundWhenRetriesRunOut() {
        let s = make()
        defer { s.turnOff() }
        s.patience = 0.04
        s.command("targets 0 1")
        s.turnOn()
        until("重试耗尽") { s.status.message == "This Mac stays silent. Retry or choose another speaker" }
        let tries = searches.withLock { $0 }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(searches.withLock { $0 }, tries)
        XCTAssertEqual(speakers.withLock { $0 }, 0)
        XCTAssertTrue(s.wanted && tap.log.open)
        XCTAssertEqual(tap.log.stops, 0)
        s.command("targets 1 0")
        until("明确改选电脑才打开") { s.status.phase == .on }
        XCTAssertEqual(speakers.withLock { $0 }, 1)
        XCTAssertEqual(tap.log.begins, 1)
    }
}
