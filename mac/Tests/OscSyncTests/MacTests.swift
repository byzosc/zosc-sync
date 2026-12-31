// Mac 版自己的事：断线、换网、合盖再开、换输出设备、没给权限。全用假的抽头、假的主机，不碰系统声音、不弹授权
import AppKit
import CoreImage
import Foundation
import Network
import os
import XCTest
@testable import OscSyncHost
@testable import OscSyncPanel
@testable import OscSyncShared

/// 假抽头：每 10 毫秒给一小段。loud 关掉就是全静音（没给权限时系统就是这样给的）
final class FakeTap: SoundTap {
    var amplitude: Float = 0.25
    // A fixed number of 10 ms callbacks, even if the capture is probing.
    let burst = OSAllocatedUnfairLock(initialState: 0)
    let excludesSelf = OSAllocatedUnfairLock(initialState: true)
    var allowsLocalPlayback: Bool { excludesSelf.withLock { $0 } && log.open && log.muted == true }
    struct Seen { var begins = 0, stops = 0, open = false, muted: Bool? }
    private let st = OSAllocatedUnfairLock(initialState: Seen()); private var timer: DispatchSourceTimer?; private let q = DispatchQueue(label: "faketap")
    let loud = OSAllocatedUnfairLock(initialState: true), freeze = OSAllocatedUnfairLock(initialState: false), last = OSAllocatedUnfairLock(initialState: Int64(0)); var rate = 48000, error: Error?
    var log: Seen { st.withLock { $0 } }
    var onRate: (Int) -> Void = { _ in }; var beat: Int64 { last.withLock { $0 } }
    func begin(mute: Bool, _ got: @escaping (Stereo) -> Void) throws -> Int {
        if let error { throw error }; freeze.withLock { $0 = false }; st.withLock { $0.begins += 1; $0.open = true; $0.muted = mute }; let n = rate / 100, t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now(), repeating: 0.01)
        t.setEventHandler { [loud, freeze, last, amplitude, burst] in
            if freeze.withLock({ $0 }) { return }
            last.withLock { $0 = Clock.nanos() }
            let marked = burst.withLock { count -> Bool in
                guard count > 0 else { return false }
                count -= 1
                return true
            }
            let v: Float = marked || loud.withLock({ $0 }) ? amplitude : 0
            [Float](repeating: v, count: n * 2).withUnsafeBufferPointer {
                got(Stereo(l: $0.baseAddress!, r: $0.baseAddress! + 1, stride: 2, count: n))
            }
        }
        t.resume(); timer = t; return rate
    }
    func stop() { timer?.cancel(); timer = nil; st.withLock { if $0.open { $0.stops += 1; $0.open = false } } }
}

/// 假的“Mac 自己的声音”：什么都不出
private final class NoSound: SoundSource { let ring = Ring(), rate = 48000, level: Float = 0, bursty = false }

final class SourceTests: XCTestCase {
    func testCaptureCountsSeparateSilenceFromMissingCallbacks() {
        var counts = MacEar.CaptureCounts()
        counts.observe(480, silent: true, at: 0)
        counts.observe(480, silent: true, at: 10_000_000)
        counts.observe(480, silent: false, at: 20_000_000)
        counts.observe(480, silent: true, at: 30_000_000)
        let first = counts.take()
        XCTAssertEqual(first.frames, 1920)
        XCTAssertEqual(first.zeroFrames, 1440)
        XCTAssertEqual(first.longestZero, 960)
        XCTAssertEqual(first.maxWaitNS, 10_000_000)
        counts.observe(480, silent: false, at: 90_000_000)
        let second = counts.take()
        XCTAssertEqual(second.frames, 480)
        XCTAssertEqual(second.zeroFrames, 0)
        XCTAssertEqual(second.maxWaitNS, 60_000_000)
    }
    private var host: FakeHost!, finder: FakeFinder!, path: FakePath!, tap: FakeTap!, events: MacEvents!, center: NotificationCenter!, s: MacSource!, store: UserDefaults!
    private let q = DispatchQueue(label: "source"), last = OSAllocatedUnfairLock(initialState: MacSource.Status()), playing = OSAllocatedUnfairLock(initialState: false), rate = OSAllocatedUnfairLock(initialState: 48000)
    private var now: MacSource.Status { last.withLock { $0 } }

    override func setUpWithError() throws {
        store = UserDefaults(suiteName: testSuite); HubLink.store = store; host = FakeHost(); host.fields["host"] = ["id": "a"]; try host.start(); finder = FakeFinder(); finder.hosts = [.init(name: "书房电脑", endpoint: host.endpoint, key: "a", version: 2, os: "windows")]; path = FakePath(); tap = FakeTap(); events = MacEvents(watchAudioDevices: false); center = NotificationCenter()
        let k = HostKeeper(rate: 48000, name: "Mac", finder: finder, path: path, queue: q); k.timing.quiet = 0.6; k.timing.probe = 0.25; k.timing.waits = [0.1]; k.timing.search = 0.3
        s = MacSource(keeper: k, tap: tap, playing: { [playing] in playing.withLock { $0 } }, rateNow: { [rate] in rate.withLock { $0 } }, events: events, queue: q, suspect: 0.3); s.hold = 1; s.onChange = { [last] v in last.withLock { $0 = v } }
        events.listen(center)
    }
    override func tearDown() { q.sync { s.stop() }; events.unlisten(); host.stop(); store.removePersistentDomain(forName: testSuite) }
    private func go() { q.sync { s.start() }; until("在传") { self.now.sound == .flowing && self.host.log.pcm.count > 10_000 } }

    func testSendsMacSound() { go(); XCTAssertEqual(host.log.greetings.first?.hasPrefix("OSCSYNC 2 48000 "), true); let v = host.log.pcm.prefix(4).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }; XCTAssertEqual(v, [8191, 8191]); q.sync { s.stop() }; XCTAssertFalse(now.on); until("停了要把声音还给 Mac") { !self.tap.log.open } }
    func testDoesNotMuteMacUntilAllowed() { host.manner = .asks; q.sync { s.start() }; until("等允许") { if case .waiting? = self.now.link.trouble { return true }; return false }; XCTAssertEqual(tap.log.begins, 0, "没放行就先别让 Mac 没声音"); host.allow(); until("放行后开始抓") { self.tap.log.open } }

    // 断线重连
    func testSourceChecksFirstStateAndKeepsAckNumbersInStep() {
        host.resetOutputsOnNextSource(delay: 0.32)
        q.sync { s.start(targets: OutputTargets(speaker: false)) }
        until("要求恢复只选 HomePod") { self.host.log.commands == ["targets 0 1"] }
        Thread.sleep(forTimeInterval: 0.16)
        XCTAssertFalse(now.link.online); XCTAssertFalse(tap.log.open)
        XCTAssertEqual(host.log.packets, 0)
        until("回执和输出都对了再传") { self.host.log.pcm.count > 5000 }
        XCTAssertEqual(host.log.beforeConfirmation, 0)
        s.keeper.send("podvol 17")
        until("后续命令使用下一个回执") { self.now.link.state?.acks == 2 }
        XCTAssertEqual(host.log.commands, ["targets 0 1", "podvol 17"])
    }

    func testSourceRestartBetweenPeekAndResumeWhileTapIsStillLive() {
        host.fields["targets"] = ["speaker": false, "pod": true]
        go()
        host.resetOutputsOnNextSource(delay: 0.36)
        host.cut()
        until("新声源再次确认") { self.host.log.commands == ["targets 0 1"] }
        XCTAssertTrue(tap.log.open)
        let packets = host.log.packets
        host.reportPodBeforeAck()
        Thread.sleep(forTimeInterval: 0.17)
        XCTAssertFalse(now.link.online)
        XCTAssertEqual(host.log.packets, packets, "采集没停也不发旧包或空包")
        until("新连接确认后才恢复") { self.now.link.online && self.host.log.packets > packets }
        XCTAssertEqual(host.log.beforeConfirmation, 0)
        XCTAssertEqual(tap.log.begins, 1)
    }

    func testSourceStopsIfTargetsWereAcknowledgedButNotApplied() {
        host.ignoreTargets = true
        host.resetOutputsOnNextSource(delay: 0)
        q.sync { s.start(targets: OutputTargets(speaker: false)) }
        until("不按回执数字猜输出") { !self.now.on && self.now.ended != nil }
        XCTAssertEqual(host.log.commands, ["targets 0 1"])
        XCTAssertEqual(host.log.packets, 0)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testSourceAcceptsMatchingSelectionWithoutReissuingCommand() {
        host.manner = .normal(acks: false)
        host.fields["targets"] = ["speaker": false, "pod": true]
        q.sync { s.start(targets: OutputTargets(speaker: false)) }
        until("首状态已确认，无需修改") { self.host.log.pcm.count > 5000 }
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testSourceDoesNotDowngradeAnExplicitRestrictionOnLegacyHost() {
        q.sync { s.start(targets: OutputTargets(speaker: false)) }
        until("不支持的主机不能兑现排除条件") { !self.now.on && self.now.ended != nil }
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(host.log.packets, 0)
        q.sync { s.start() }
        until("从没排除过的旧主机仍能用") { self.host.log.pcm.count > 5000 }
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testSourceRejectsRefusedSelectionBeforeSending() {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.refuse = { _ in "refused" }
        q.sync { s.start(targets: OutputTargets(speaker: false, pod: false)) }
        until("被拒绝不继续传声") { !self.now.on && self.now.ended != nil }
        XCTAssertEqual(host.log.commands, ["targets 0 0"])
        XCTAssertEqual(host.log.packets, 0)
    }

    func testShortDropKeepsMacQuietAndResumes() { go(); let n = host.log.pcm.count; host.cut(); until("断了") { !self.now.link.online }; XCTAssertTrue(tap.log.open, "闪断一下，Mac 喇叭不能突然响"); until("接着传") { self.now.link.online && self.host.log.pcm.count > n + 10_000 }; XCTAssertEqual(tap.log.begins, 1) }
    func testLongOutageGivesSoundBackThenResumes() throws { go(); let port = host.port; host.stop(); until("主机没了，声音还给 Mac") { !self.tap.log.open }; XCTAssertTrue(now.on); try host.start(port: port); until("回来又接上") { self.tap.log.open && self.now.link.online } }

    func testHoldsForAWhileThenLetsGo() { s.hold = 0.8; s.keeper.timing.waits = [30]; go(); host.cut(); until("断了") { !self.now.link.online }; Thread.sleep(forTimeInterval: 0.4); XCTAssertTrue(tap.log.open, "没到时候先攥着"); until("到时候放手") { !self.tap.log.open }; XCTAssertTrue(now.on) }
    func testStopsLookingAfterAWhile() { s.giveUpLooking = 0.6; finder.hosts = []; q.sync { s.start() }; until("找不到就自己停") { !self.now.on }; XCTAssertEqual(now.ended, .notFound(host: nil)); XCTAssertEqual(tap.log.begins, 0) }
    func testStopsTryingAfterAWhile() { s.giveUpLink = 0.6; go(); host.stop(); until("连不上就自己停") { !self.now.on }; XCTAssertNotNil(now.ended) }

    // 换网
    func testNetworkChange() { host.manner = .freezes; q.sync { s.keeper.timing.quiet = 30; s.start() }; until("连上") { self.now.link.online }; host.manner = .normal(acks: true); let t = Date(); path.go(.init(up: true, key: "wifi-b")); until("换网后接着传") { self.host.log.open > 1 && self.now.link.online && self.tap.log.open }; XCTAssertLessThan(Date().timeIntervalSince(t), 2) }

    // 合盖再开
    func testLidCloseAndOpen() {
        go(); center.post(name: NSWorkspace.willSleepNotification, object: nil); until("合盖就放手") { !self.tap.log.open }; let k = host.log.open; Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(host.log.open, k, "睡着时一次都别连"); XCTAssertFalse(tap.log.open)
        let n = host.log.pcm.count; center.post(name: NSWorkspace.didWakeNotification, object: nil); until("开盖接着传") { self.tap.log.open && self.now.link.online && self.host.log.pcm.count > n + 10_000 }
    }
    func testWakeWithDeadConnection() { host.manner = .freezes; q.sync { s.keeper.timing.quiet = 30; s.start() }; until("连上") { self.now.link.online }; center.post(name: NSWorkspace.willSleepNotification, object: nil); host.manner = .normal(acks: true); center.post(name: NSWorkspace.didWakeNotification, object: nil); until("醒来发现早断了，重连") { self.host.log.open > 1 && self.now.link.online && self.tap.log.open } }

    // 换输出设备
    func testOutputDeviceChange() { go(); events.output(); until("重接一次抽头") { self.tap.log.begins == 2 && self.tap.log.open }; XCTAssertEqual(host.log.open, 1, "采样率没变，连接不用动") }
    func testOutputDeviceWithAnotherRate() { go(); tap.rate = 44100; rate.withLock { $0 = 44100 }; events.output(); until("按新的采样率重新打招呼") { self.host.log.greetings.last?.hasPrefix("OSCSYNC 2 44100 ") == true }; until("接着传") { self.now.link.online && self.tap.log.open } }

    // 权限、没声音、主机不要了
    private func startRoutedSilence() {
        tap.loud.withLock { $0 = false }
        playing.withLock { $0 = true }
        host.selectSpeaker(false)
        host.fields["targets"] = ["speaker": false, "pod": true]
        q.sync { s.start(targets: OutputTargets(speaker: false)) }
        until("selected outputs, waiting for audio") {
            self.now.link.receiverRoute != nil && self.now.sound == .denied
        }
    }

    private func checkBurst(_ blocks: Int, line: UInt = #line) {
        let start = host.log.pcm.count
        tap.burst.withLock { $0 = blocks }
        until("test burst ended") { self.tap.burst.withLock { $0 == 0 } }
        until("audio reaches the host", 1) {
            self.host.log.pcm.count >= start + (blocks + 2) * 480 * 4
        }
        let marked = host.log.pcm.dropFirst(start).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).filter { $0 == 8191 }.count
        }
        print("ONSET expected=\(blocks * 480) stereoFrames=\(marked / 2) tapStarts=\(tap.log.begins) muted=\(tap.log.muted == true)")
        XCTAssertEqual(marked, blocks * 480 * 2, line: line)
    }

    func testRoutedOnsetAfterSilentStart() {
        startRoutedSilence()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(tap.log.muted, true)
        checkBurst(5)
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertTrue(now.link.online)
        XCTAssertFalse(host.log.commands.contains("listen"))
        XCTAssertFalse(host.log.commands.contains { $0.hasPrefix("targets ") })
    }

    func testRoutedOnsetDoesNotRestoreLocalAudioWithNoTargets() {
        startRoutedSilence()
        host.fields["targets"] = ["speaker": false, "pod": false]
        until("both primary outputs off") { self.s.selectedOutputs == OutputTargets(speaker: false, pod: false) }
        XCTAssertEqual(tap.log.muted, true)
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertFalse(host.log.commands.contains { $0.hasPrefix("receiver ") })
        q.sync { s.stop() }
        until("stop releases capture") { !self.tap.log.open }
    }

    func testRoutedOnsetAfterSleep() {
        startRoutedSilence()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        until("sleep") { !self.tap.log.open }
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        until("wake") { self.tap.log.open && self.now.sound == .denied && self.now.link.receiverRoute != nil }
        checkBurst(1)
        XCTAssertEqual(tap.log.begins, 2)
    }

    func testRoutedOnsetAfterLateMixerAdmission() {
        tap.loud.withLock { $0 = false }
        playing.withLock { $0 = true }
        host.fields["canRoute"] = false
        host.selectSpeaker(false)
        q.sync { s.start() }
        until("no route granted, legacy probe") { self.tap.log.muted == false }
        XCTAssertNil(now.link.receiverRoute)
        host.fields["canRoute"] = true
        until("admission closes the probe") {
            self.now.link.receiverRoute != nil && self.tap.log.muted == true && self.now.sound == .flowing
        }
        until("waiting on the admitted tap") { self.now.sound == .denied }
        checkBurst(2)
        XCTAssertEqual(tap.log.begins, 3)
        XCTAssertFalse(host.log.commands.contains("listen"))
    }

    func testRoutedOnsetRemainsIsolatedWhenControlDrops() {
        startRoutedSilence()
        host.fields["canRoute"] = false
        until("mixer unavailable") { self.now.link.online && self.now.link.receiverRoute == nil }
        host.cut()
        until("reconnected without mixer") { self.host.log.open > 1 && self.now.link.online }
        until("still waiting") { self.now.sound == .denied }
        XCTAssertEqual(tap.log.muted, true)
        checkBurst(2)
        XCTAssertFalse(host.log.commands.contains { $0.hasPrefix("receiver ") || $0 == "listen" })
    }

    func testRoutedOnsetNextSessionUsesItsOwnPermissions() {
        startRoutedSilence()
        q.sync { s.stop() }
        until("old tap released") { !self.tap.log.open }
        host.fields.removeValue(forKey: "receivers")
        q.sync { s.start() }
        until("plain source keeps its fallback") {
            self.now.link.online && self.now.link.receiverRoute == nil && self.tap.log.muted == false
        }
        tap.loud.withLock { $0 = true }
        until("plain capture resumes") { self.now.sound == .flowing && self.tap.log.muted == true }
    }

    func testRoutedOnsetNoSoundStillStops() {
        s.giveUp = 1.3
        startRoutedSilence()
        until("sustained silence releases the tap", 3) { !self.now.on && !self.tap.log.open }
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertFalse(now.note.isEmpty)
    }

    func testQuietCaptureKeepsSendingAfterPermissionCheck() {
        tap.amplitude = 0.00025
        playing.withLock { $0 = true }
        go()
        let first = host.log.pcm.prefix(4).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(first, [8, 8])
        Thread.sleep(forTimeInterval: 1)
        let before = host.log.pcm.count
        Thread.sleep(forTimeInterval: 0.25)
        let after = host.log.pcm.count
        print("QUIET sentBefore=\(before) sentAfter=\(after) tapStarts=\(tap.log.begins) state=\(now.sound)")
        XCTAssertGreaterThan(after, before)
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertEqual(tap.log.muted, true)
        XCTAssertEqual(now.sound, .flowing)
        XCTAssertTrue(now.link.online)
    }

    func testQuietCaptureRestartsFromSilentProbe() {
        tap.amplitude = -0.00025
        tap.loud.withLock { $0 = false }
        playing.withLock { $0 = true }
        q.sync { s.start() }
        until("silent probe") { self.now.sound == .denied && self.tap.log.muted == false }
        tap.loud.withLock { $0 = true }
        until("quiet audio resumes", 2) {
            self.now.sound == .flowing && self.tap.log.muted == true &&
                self.host.log.pcm.suffix(4) == Data([248, 255, 248, 255])
        }
        XCTAssertEqual(tap.log.begins, 3)
        tap.loud.withLock { $0 = false }
        until("pause after a quiet passage", 2) { self.now.sound == .nothing }
        XCTAssertEqual(tap.log.muted, true)
    }

    func testQuietCaptureBoundaryMatchesBothPCMChannels() {
        let step: Float = 1 / 32767
        for value in [0, step.nextDown, -step.nextDown, step, -step, 0.0005, -0.25] {
            for pair in [[value, 0], [0, value]] {
                let pcm = pair.withUnsafeBufferPointer {
                    Stereo(l: $0.baseAddress!, r: $0.baseAddress! + 1, stride: 2, count: 1).pcm16()
                }
                XCTAssertEqual(MacEar.hasPCM16Signal(pcm.peak), pcm.data.contains { $0 != 0 })
            }
        }
    }

    func testQuietCaptureAfterWakeAndOutputChange() {
        tap.amplitude = 1 / 32767
        playing.withLock { $0 = true }
        go()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        until("sleep releases capture") { !self.tap.log.open }
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        until("wake resumes capture") { self.tap.log.open && self.now.link.online }
        events.output()
        until("new output") { self.tap.log.begins == 3 }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(tap.log.begins, 3)
        XCTAssertEqual(now.sound, .flowing)
        XCTAssertEqual(host.log.pcm.suffix(4), Data([1, 0, 1, 0]))
    }

    func testQuietCaptureBelowOneStepStillProbes() {
        tap.amplitude = 0.5 / 32767
        playing.withLock { $0 = true }
        go()
        until("zero on the wire") { self.now.sound == .denied && self.tap.log.muted == false }
        XCTAssertFalse(host.log.pcm.contains { $0 != 0 })
    }

    func testQuietCaptureKeepsInactivityTimeout() {
        tap.amplitude = 0.00025
        playing.withLock { $0 = true }
        s.giveUp = 1.1
        go()
        until("inactivity releases capture", 3) { !self.now.on && !self.tap.log.open }
        XCTAssertEqual(tap.log.begins, 1)
    }

    func testQuietCaptureOnLocalHostKeepsFillingRing() throws {
        tap.amplitude = -0.00025
        let own = OwnSound(tap: tap, playing: { true })
        try own.open()
        defer { own.close() }
        Thread.sleep(forTimeInterval: 3.9)
        let before = own.ring.written
        Thread.sleep(forTimeInterval: 0.25)
        let after = own.ring.written
        print("QUIET localBefore=\(before) localAfter=\(after) tapStarts=\(tap.log.begins) state=\(own.state)")
        XCTAssertGreaterThan(after, before)
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertEqual(own.state, .flowing)
    }

    func testSilenceMeansNoPermissionOnlyWhenSomethingPlays() {
        tap.loud.withLock { $0 = false }; q.sync { s.start() }; until("没人放歌") { self.now.sound == .nothing }; playing.withLock { $0 = true }; until("有人放歌却抓不到") { self.now.sound == .denied }; tap.loud.withLock { $0 = true }; until("给了权限") { self.now.sound == .flowing }
        tap.loud.withLock { $0 = false }; until("歌停了") { self.now.sound == .nothing } // 抓到过声音，就不是权限的事
    }
    func testWithoutPermissionMacKeepsItsSound() { tap.loud.withLock { $0 = false }; playing.withLock { $0 = true }; q.sync { s.start() }; until("判成没权限") { self.now.sound == .denied }; until("换成不静音的探着") { self.tap.log.muted == false }; tap.loud.withLock { $0 = true }; until("听到了就转回去") { self.now.sound == .flowing && self.tap.log.muted == true && self.host.log.pcm.count > 5000 } }
    /// 先点开始、过一会儿才放歌：歌开头那点静音不能误报没权限
    func testStartingFirstAndPlayingLaterIsFine() {
        let bad = OSAllocatedUnfairLock(initialState: false); s.onChange = { [last] v in last.withLock { $0 = v }; if v.sound == .denied { bad.withLock { $0 = true } } }
        tap.loud.withLock { $0 = false }; q.sync { s.start() }; until("开着没声") { self.now.sound == .nothing }; Thread.sleep(forTimeInterval: 0.8); playing.withLock { $0 = true }; Thread.sleep(forTimeInterval: 0.2); tap.loud.withLock { $0 = true }; until("听到了") { self.now.sound == .flowing }; XCTAssertFalse(bad.withLock { $0 }); XCTAssertEqual(tap.log.begins, 1)
    }
    func testCountedRateWins() { go(); tap.onRate(44100); until("数出来是 44100") { self.host.log.greetings.last?.hasPrefix("OSCSYNC 2 44100 ") == true }; until("接着传") { self.now.link.online }; XCTAssertEqual(tap.log.begins, 1, "改采样率时 Mac 喇叭不能响一下"); s.keeper.timing.waits = [2]; s.hold = 0; host.cut(); until("放了手") { !self.tap.log.open }; until("重开以后还记得是 44100") { self.now.link.online && self.now.sound == .flowing }; XCTAssertEqual(host.log.greetings.last?.contains(" 44100 "), true) }
    func testStuckTapIsReopened() { go(); let n = tap.log.begins; tap.freeze.withLock { $0 = true }; until("两秒没声音就重开", 6) { self.tap.log.begins > n }; until("接着传") { self.now.sound == .flowing } }
    func testRateMeter() {
        var m = RateMeter(48000), t: Int64 = 1_000_000_000, said: [Int] = []; func run(_ rate: Double, _ seconds: Double) { var k = 0.0; while k < seconds { if let r = m.count(441, at: t) { said.append(r) }; t += Int64(441 / rate * 1e9); k += 441 / rate } }
        run(48000 * 1.0002, 5); XCTAssertEqual(said, [], "差一点点是钟的事"); run(44100, 5); XCTAssertEqual(said, [44100]); run(24000, 5); XCTAssertEqual(said, [44100, 24000]); t += 9_000_000_000; run(24000, 3); XCTAssertEqual(said.count, 2, "停了一阵不算变")
    }
    func testTapFailureIsReportedAndRetried() { tap.error = HostError("抓系统声音失败（-1）"); q.sync { s.start() }; until("说出来") { self.now.sound == .failed("抓系统声音失败（-1）") }; tap.error = nil; until("自己又试成了") { self.now.sound == .flowing } }
    func testReplacedStopsForGood() { go(); host.bye("replaced", "被「手机」顶掉了"); until("停") { !self.now.on && !self.tap.log.open }; XCTAssertEqual(now.ended, .ended(why: .replaced, say: "被「手机」顶掉了")); Thread.sleep(forTimeInterval: 0.4); XCTAssertEqual(host.log.open, 1) }
    func testStopsItselfAfterLongSilence() { s.giveUp = 0.6; tap.loud.withLock { $0 = false }; q.sync { s.start() }; until("自己停") { !self.now.on && !self.now.note.isEmpty } }
}

@MainActor final class ModelTests: XCTestCase {
    private var host: FakeHost!, finder: FakeFinder!, finder2: FakeFinder!, box: UserDefaults!, m: Model!, tap: FakeTap!, path: FakePath!
    private var events: MacEvents!
    private let suite = "oscsync-model-tests-\(getpid())"

    private func make(world: HostSync.World? = nil, login: LoginItem? = nil, fixed: String? = nil, receiverSpeaker: @escaping () throws -> SpeakerOut = { FakeSpeaker { _, _ in } }, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        events = MacEvents(watchAudioDevices: false)
        let k = HostKeeper(rate: 48000, name: "Mac", finder: finder, path: path); k.timing.quiet = 0.6; k.timing.waits = [0.1]; k.timing.search = 0.2
        let w = world ?? .init(outputs: { [.init(raw: "x", name: "扬声器", on: true)] }, speaker: { _ in FakeSpeaker { _, _ in } }, volume: { _ in 20 }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("x") })
        let mac = MacHost(settings: box, world: w, log: { _ in }); mac.sync.retryStep = 0.01; finder2 = FakeFinder(); m = Model(settings: box, fixed: fixed, mac: mac, source: MacSource(keeper: k, tap: tap, playing: { false }, rateNow: { 48000 }, events: events), finder: finder2, events: events, login: login, receiverSpeaker: receiverSpeaker, clock: clock)
    }
    override func setUp() async throws { box = UserDefaults(suiteName: suite)!; box.removePersistentDomain(forName: suite); HubLink.store = box; host = FakeHost(); host.fields["host"] = ["id": "a"]; try host.start(); finder = FakeFinder(); finder.hosts = [.init(name: "书房电脑", endpoint: host.endpoint, key: "a", version: 2)]; tap = FakeTap(); path = FakePath(); make(); m.begin(); finder2.onFound(finder.hosts) }
    override func tearDown() async throws { m.stop(); m.mac.quit(); host.stop(); box.removePersistentDomain(forName: suite) }
    private func wait(_ what: String, line: UInt = #line, _ ok: () -> Bool) async { let end = Date().addingTimeInterval(5); while !ok() { if Date() > end { XCTFail("没等到：\(what)，现在是 \(m.face)", line: line); return }; m.refresh(); try? await Task.sleep(for: .milliseconds(20)) } }

    func testComputerDiscoveryRestartsOnlyAfterWake() async {
        m.greet()
        let before = finder2.starts
        XCTAssertNotNil(m.target)
        events.sleep()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(m.hosts.isEmpty, "合盖后不再展示旧网络上的电脑")
        finder2.onFound(finder.hosts)
        XCTAssertTrue(m.hosts.isEmpty, "合盖时不接收迟到的发现结果")
        XCTAssertEqual(finder2.starts, before)
        finder2.mute = true
        finder2.hosts = [.init(name: "Studio", endpoint: host.endpoint, key: "b", version: 2)]
        events.wake()
        events.wake()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(finder2.starts, before + 1, "只重新浏览一次")
        XCTAssertEqual(m.hosts.map(\.id), ["b"])
        XCTAssertFalse(m.mac.wantsGuests)
        XCTAssertFalse(m.mac.isOpen)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertFalse(m.on)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testSearchDoesNotStartSharingJoinOrPlayback() async {
        m.greet()
        finder2.onFound([])
        let before = finder2.starts
        finder2.mute = true
        finder2.hosts = finder.hosts
        XCTAssertTrue(m.canSearchComputers)
        m.searchComputers()
        XCTAssertEqual(finder2.starts, before + 1)
        XCTAssertEqual(m.hosts.map(\.id), ["a"])
        XCTAssertFalse(m.canSearchComputers)
        XCTAssertFalse(m.searchingComputers)
        m.searchComputers()
        XCTAssertEqual(finder2.starts, before + 1)
        XCTAssertFalse(m.mac.wantsGuests)
        XCTAssertFalse(m.mac.isOpen)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertFalse(m.on)
        XCTAssertEqual(tap.log.begins, 0)
        XCTAssertFalse(host.log.commands.contains("listen"))
    }

    func testRepeatedSearchDoesNotRestartAnActiveScanOrCancelLateResults() async {
        m.greet()
        finder2.onFound([])
        let before = finder2.starts
        m.searchComputers()
        m.searchComputers()
        XCTAssertTrue(m.searchingComputers)
        XCTAssertEqual(finder2.starts, before + 1)
        await wait("retry available") { !self.m.searchingComputers }
        finder2.onFound(finder.hosts)
        XCTAssertNotNil(m.target)
        XCTAssertFalse(m.mac.wantsGuests)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertFalse(m.on)
    }

    func testDevicesPreserveWelcomeAndFixedHostOnWake() async {
        func check() async {
            let before = finder2.starts
            events.sleep()
            try? await Task.sleep(for: .milliseconds(60))
            m.searchComputers()
            events.wake()
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(m.canSearchComputers)
            XCTAssertEqual(finder2.starts, before)
            XCTAssertFalse(m.mac.wantsGuests)
            XCTAssertFalse(m.on)
        }
        XCTAssertTrue(m.fresh)
        await check()
        m.mac.quit()
        make(fixed: "test")
        m.begin()
        m.greet()
        await check()
    }

    func testSharingHintFollowsConfirmedNameAndDoesNotEnableSharing() async {
        let off = W("Turn on to let phones and computers on this network find this Mac.")
        let pending = W("Announcing this Mac on your network…")
        XCTAssertEqual(m.sharingNote, off)
        XCTAssertFalse(m.mac.wantsGuests)
        m.mac.setOpen(true, port: 0, loopback: true)
        await wait("listening") { self.m.mac.isOpen && self.m.open }
        XCTAssertEqual(m.sharingNote, pending)
        m.mac.hub.announced("Studio")
        m.refresh()
        XCTAssertTrue(m.sharingNote.contains("Studio"))
        m.mac.slept()
        m.refresh()
        XCTAssertEqual(m.sharingNote, pending)
        m.mac.setOpen(false, loopback: true)
        m.refresh()
        XCTAssertEqual(m.sharingNote, off)
        XCTAssertFalse(m.mac.wantsGuests)
    }

    func testMacOutputRequiresAuthorityForAdditionalSpeakers() async {
        host.fields["canRoute"] = false
        host.selectSpeaker(false)
        m.start()
        await wait("声源已打开") { self.m.live && self.tap.log.open }
        m.changeExtra("abcd1234", enabled: true); m.setPlayOnMac(true)
        XCTAssertFalse(m.playOnMac); XCTAssertTrue(m.otherSpeakers.isEmpty)
        XCTAssertFalse(host.log.commands.contains { $0 == "listen" || $0.hasPrefix("receiver ") })
    }

    private func slowMixer(linked: Bool = false) async throws -> MixerMove {
        host.fields["linked"] = linked
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.slow = 0.25
        host.selectSpeaker(true)
        m.start()
        await wait("extra output ready") { self.m.live && self.m.otherSpeakers.first?.volume == 30 }
        let rows = m.mixerOutputs
        let row = try XCTUnwrap(rows.first { $0.id == "abcd1234" })
        let move = MixerMove(row, rows: rows, linked: linked)
        m.adjustMixer(move, to: 45, final: false)
        await wait("volume in flight") {
            self.m.state.pendingReceiver == "abcd1234" && self.host.log.commands.contains("rvol abcd1234 45")
        }
        return move
    }

    func testQueuedMixerReleaseOverridesSlowGain() async throws {
        let move = try await slowMixer()
        m.adjustMixer(move, to: 55, final: false)
        m.adjustMixer(move, to: 77, final: true)
        try await Task.sleep(for: .milliseconds(85))
        m.refresh()
        XCTAssertEqual(m.mixerOutputs.last?.level, 77)
        XCTAssertEqual(m.otherSpeakers.first?.volume, 30)
        await wait("gain confirmed") { self.m.state.pendingReceiver == nil }
        XCTAssertEqual(m.otherSpeakers.first?.volume, 77)
        XCTAssertEqual(host.log.commands.filter { $0.hasPrefix("rvol ") }, ["rvol abcd1234 45", "rvol abcd1234 77"])
    }

    func testQueuedMixerButtonClosesOnlyOneOutput() async throws {
        _ = try await slowMixer(linked: true)
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.first { $0.id == "abcd1234" }))
        try await Task.sleep(for: .milliseconds(65))
        await wait("switch confirmed") { self.m.state.pendingReceiver == nil }
        XCTAssertEqual(m.otherSpeakers.first?.on, false)
        XCTAssertEqual(host.log.commands.filter { $0.hasPrefix("receiver ") }, ["receiver abcd1234 0"])
        XCTAssertTrue(m.live && m.state.targets?.speaker == true && m.state.targets?.pod == true)
    }

    func testQueuedMixerLinkedReleasePreservesDifferences() async throws {
        let move = try await slowMixer(linked: true)
        m.adjustMixer(move, to: 77, final: true)
        await wait("primary volumes confirmed") {
            self.host.log.commands.contains("podvol 77") && !self.m.state.awaitingCommand
        }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [55, 77, 0, 77])
        XCTAssertEqual(m.otherSpeakers.first?.volume, 77)
    }

    func testQueuedMixerReturnsToStartingGainInOneTurn() async throws {
        host.slow = 0.18
        host.selectSpeaker(true)
        m.start()
        await wait("extra speaker ready") { self.m.otherSpeakers.first?.on == true }
        m.changeMixer("abcd1234", to: 58)
        m.changeMixer("abcd1234", to: 30)
        m.changeMixer("abcd1234", to: 30)
        await wait("returned to starting gain") {
            self.host.log.commands.contains("rvol abcd1234 30") && self.m.state.pendingReceiver == nil
        }
        XCTAssertEqual(m.otherSpeakers.first?.volume, 30)
        XCTAssertEqual(host.log.commands.filter { $0.hasPrefix("rvol ") }, ["rvol abcd1234 58", "rvol abcd1234 30"])
    }

    func testQueuedMixerRefusalRestoresConfirmedGain() async throws {
        host.refuse = { $0 == "rvol abcd1234 83" ? "refused" : nil }
        let move = try await slowMixer()
        m.adjustMixer(move, to: 83, final: true)
        await wait("refusal received") {
            self.host.log.commands.contains("rvol abcd1234 83") && self.m.state.pendingReceiver == nil
        }
        XCTAssertEqual(m.mixerOutputs.last?.level, 45)
        XCTAssertEqual(m.otherSpeakers.first?.volume, 45)
    }

    func testQueuedMixerMacMonitorKeepsFinalGain() async throws {
        host.slow = 0.2
        host.selectSpeaker(false)
        m.start()
        await wait("monitor available") { self.m.live && self.m.showsMacOutput }
        m.setPlayOnMac(true)
        await wait("monitor selected") { self.m.localMonitor?.on == true && self.m.state.pendingReceiver == nil }
        m.changeMixer("monitor", to: 48)
        await wait("monitor volume pending") { self.m.state.pendingReceiver == "abcd1234" }
        m.changeMixer("monitor", to: 26)
        await wait("monitor settled") { self.m.localMonitor?.volume == 26 && self.m.state.pendingReceiver == nil }
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "monitor" }?.level, 26)
        XCTAssertTrue(m.live && m.playOnMac)
    }

    func testMacOutputChoosesAdditionalSpeakerAndVideoEstimate() async {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["latency"] = 11025; host.fields["offset"] = 250; host.fields["lag"] = 53
        host.selectSpeaker(false)
        m.greet(); m.panel(UUID(), visible: true); m.start()
        await wait("已取得额外音箱") { !self.m.otherSpeakers.isEmpty && self.m.targets?.both == true }
        XCTAssertEqual(m.videoLead, 550)
        XCTAssertEqual(m.movieDelay, 550)
        m.changeExtra("unknown", enabled: true)
        m.changeExtra("abcd1234", volume: 71)
        m.changeExtra("abcd1234", enabled: true)
        await wait("勾选额外音箱") { self.m.otherSpeakers.first?.on == true && self.m.state.pendingReceiver == nil }
        m.changeExtra("abcd1234", volume: 104)
        m.changeExtra("abcd1234", volume: 44)
        await wait("独立音量") { self.host.log.commands.contains("rvol abcd1234 44") }
        XCTAssertFalse(host.log.commands.contains("rvol abcd1234 71"))
        XCTAssertFalse(host.log.commands.contains { $0.contains("unknown") || $0.contains("104") || $0.hasPrefix("targets ") })
        m.stop(); XCTAssertNil(m.videoLead); XCTAssertTrue(m.otherSpeakers.isEmpty)
        XCTAssertNil(m.movieDelay)
    }

    func testQuietCaptureDoesNotShowPermissionAdviceWhenAlreadySending() async {
        tap.amplitude = 0.00025
        let keeper = HostKeeper(rate: 48000, name: "Mac", finder: finder, path: path)
        let src = MacSource(keeper: keeper, tap: tap, playing: { true }, rateNow: { 48000 }, suspect: 0.25)
        let model = Model(settings: box, mac: m.mac, source: src, finder: finder2, events: MacEvents(watchAudioDevices: false))
        model.begin(); finder2.onFound(finder.hosts); model.start()
        defer { model.stop() }
        await wait("connected and sending") { model.live && self.host.log.pcm.count > 10000 }
        try? await Task.sleep(for: .seconds(1))
        model.refresh()
        XCTAssertTrue(model.live)
        XCTAssertNotEqual(model.face, .waitingForSound)
        XCTAssertNotEqual(model.face, .deaf)
        XCTAssertEqual(tap.log.muted, true)
    }

    func testRoutedOnsetKeepsSelectedMonitorInSync() async {
        host.selectSpeaker(false)
        host.fields["targets"] = ["speaker": true, "pod": true]
        tap.loud.withLock { $0 = false }
        let keeper = HostKeeper(rate: 48000, name: "Mac", finder: finder, path: path)
        let src = MacSource(keeper: keeper, tap: tap, playing: { true }, rateNow: { 48000 }, suspect: 0.25)
        let received = OSAllocatedUnfairLock(initialState: 0)
        let model = Model(settings: box, mac: m.mac, source: src, finder: finder2,
                          events: MacEvents(watchAudioDevices: false), receiverSpeaker: {
            FakeSpeaker { _, samples in
                if samples.contains(where: { $0 != 0 }) { received.withLock { $0 += 1 } }
            }
        })
        model.begin(); finder2.onFound(finder.hosts); model.panel(UUID(), visible: true)
        defer { model.stop() }
        await wait("preview") { model.showsMacOutput && model.targets?.both == true }
        model.setPlayOnMac(true)
        model.start()
        await wait("waiting with monitor") {
            model.face == .waitingForSound && self.host.log.commands.contains("receiver abcd1234 1")
        }
        XCTAssertTrue(model.playOnMac)
        XCTAssertTrue(src.allowsLocalPlayback)
        tap.burst.withLock { $0 = 5 }
        await wait("first nonzero PCM") { self.host.log.pcm.contains(255) }
        host.audio(after: 150_000)
        await wait("synchronized return reaches the monitor") { received.withLock { $0 > 0 } }
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertTrue(model.playOnMac && model.live && model.targets?.both == true)
    }

    func testMonitorSilentOutputProcessIsNotARecordingError() async {
        tap.loud.withLock { $0 = false }
        let keeper = HostKeeper(rate: 48000, name: "Mac", finder: finder, path: path)
        let src = MacSource(keeper: keeper, tap: tap, playing: { true }, rateNow: { 48000 }, suspect: 0.25)
        let model = Model(settings: box, mac: m.mac, source: src, finder: finder2, events: MacEvents(watchAudioDevices: false))
        model.begin(); finder2.onFound(finder.hosts); model.start()
        defer { model.stop() }
        await wait("已连上但播的是静音") { model.live && model.face == .waitingForSound }
        XCTAssertFalse(model.face.whole)
        tap.loud.withLock { $0 = true }
        await wait("不重连也能恢复") { model.live && model.face != .waitingForSound && self.tap.log.muted == true }
        XCTAssertNotEqual(model.face, .deaf)
    }

    func testMacSourceCanAlsoPlayThroughTheHost() async {
        let samples = OSAllocatedUnfairLock(initialState: 0)
        make(receiverSpeaker: { FakeSpeaker { _, buf in
            if buf.contains(where: { $0 != 0 }) { samples.withLock { $0 += 1 } }
        } })
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.selectSpeaker(false)
        m.begin(); finder2.onFound(finder.hosts); m.panel(UUID(), visible: true)
        await wait("电脑和两路输出") { self.m.showsMacOutput && self.m.targets?.both == true }
        m.setPlayOnMac(true)
        XCTAssertFalse(m.on); XCTAssertFalse(host.log.commands.contains("listen"))
        m.start()
        await wait("通过声源连接明确选中本次回传音箱") {
            host.log.commands.contains("receiver abcd1234 1") && host.log.commands.filter { $0.hasPrefix("clock ") }.count >= 3
        }
        XCTAssertTrue(m.on && !m.asSpeaker && m.playOnMac && m.targets?.both == true)
        XCTAssertEqual(tap.log.begins, 1); XCTAssertEqual(tap.log.muted, true)
        host.audio(after: 150_000)
        await wait("带播放时间的音频已到笔记本") { samples.withLock { $0 > 0 } }
        let sent = host.log.packets
        m.setPlayOnMac(false)
        await wait("只停笔记本，源继续传声") { !self.m.mac.sync.receiving && self.host.log.packets > sent }
        XCTAssertTrue(m.on && m.targets?.both == true && !m.playOnMac)
        XCTAssertFalse(host.log.commands.contains("off"))
        XCTAssertFalse(host.log.commands.contains { $0.hasPrefix("targets ") })
    }

    func testAddingMacDuringPlaybackHonorsDeselectionAndDisconnect() async {
        host.selectSpeaker(false); m.start()
        await wait("播放中可以加音箱") { self.m.showsMacOutput && self.tap.log.open }
        XCTAssertFalse(m.playOnMac)
        m.setPlayOnMac(true)
        await wait("已选中") { self.host.log.commands.contains("receiver abcd1234 1") }
        host.selectSpeaker(false)
        await wait("主机取消勾选") { !self.m.playOnMac && !self.m.mac.sync.receiving }
        XCTAssertTrue(m.on && tap.log.open)
        m.setPlayOnMac(true)
        await wait("再次明确加入") { self.host.log.commands.filter { $0 == "receiver abcd1234 1" }.count == 2 }
        host.cut()
        await wait("重连不恢复本机喇叭") { !self.m.playOnMac && self.m.live && !self.m.mac.sync.receiving }
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 2)
    }

    func testUnsafeTapOrNoRoutingRightsKeepsMacSilent() async {
        host.selectSpeaker(false)
        tap.excludesSelf.withLock { $0 = false }
        m.start()
        await wait("只往外传") { self.m.showsMacOutput && self.tap.log.open && self.host.log.packets > 0 }
        m.setPlayOnMac(true)
        await wait("回授保护") { !self.m.playOnMac }
        XCTAssertTrue(m.on && !m.mac.sync.receiving)
        XCTAssertFalse(host.log.commands.contains("listen"))
        m.stop(); m.choose(.here)
        m.setPlayOnMac(true)
        XCTAssertFalse(m.playOnMac)
    }

    // A loopback bridge may supply an isolated desktop fixture. Normal runs
    // exercise the same panel against FakeHost and never contact a LAN device.
    func testPanelChecksDesktopBeforeChangingEitherOutput() async throws {
        let env = ProcessInfo.processInfo.environment
        let mismatch = env["HOMESOUND_PANEL_MISMATCH"] == "1"
        let pc = env["HOMESOUND_PANEL_TEST_PORT"]
        host.fields["phase"] = "off"
        host.fields["targets"] = ["speaker": false, "pod": false]
        let port = try XCTUnwrap(pc.flatMap(UInt16.init) ?? (pc == nil ? host.port : nil))
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(.init(rawValue: port)))
        let key = mismatch ? "obsolete" : (pc == nil ? "a" : nil)
        let panel = UUID()
        m.greet()
        finder2.onFound([.init(name: "Desk", endpoint: endpoint, key: key, version: 2)])
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        if mismatch {
            await wait("outdated service refused") { m.wrongComputer }
            m.setTarget(pod: false, on: true)
            m.setReceiver(true)
            XCTAssertNil(m.targets)
            XCTAssertFalse(m.asSpeaker)
            XCTAssertTrue(m.canSearchComputers)
        } else {
            let off = OutputTargets(speaker: false, pod: false)
            await wait("both off") { m.targets == off }
            m.setTarget(pod: false, on: true)
            await wait("computer only") { m.targets == OutputTargets(pod: false) && !m.targetsPending }
            m.setTarget(pod: false, on: false)
            await wait("both off again") { m.targets == off && !m.targetsPending }
        }
        XCTAssertFalse(m.on)
        XCTAssertFalse(m.mac.wantsGuests)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testStaleServiceDoesNotExposeAnotherComputersSpeakers() async throws {
        host.fields["host"] = ["id": "b", "name": finder.hosts[0].name]
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.selectSpeaker(false)
        let panel = UUID()
        m.greet()
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("panel greeting") { host.log.greetings.count == 1 }
        await wait("the panel refuses the stale service") { m.wrongComputer }
        XCTAssertNil(m.targets)
        XCTAssertFalse(m.mixerOutputs.contains { $0.id == "abcd1234" })
        XCTAssertFalse(m.canJoin)
        XCTAssertTrue(m.canSearchComputers)
        m.setTarget(pod: true, on: false)
        m.startMixer()
        m.setReceiver(true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
        host.fields["host"] = ["id": "a", "name": "Renamed"]
        m.searchComputers()
        await wait("fresh manual lookup after the original returns") { !m.wrongComputer && m.targets?.both == true }
        XCTAssertTrue(m.canJoin)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(host.log.greetings.count, 2)
        m.setTarget(pod: true, on: false)
        await wait("explicit change on the verified host") { m.targets?.pod == false && !m.targetsPending }
        XCTAssertEqual(host.log.commands, ["targets 1 0"])
    }

    func testReceiverChecksTheAdmittedHostBeforeListening() async throws {
        host.manner = .asks
        host.fields["host"] = ["id": "b", "name": finder.hosts[0].name]
        host.selectSpeaker(false)
        m.setReceiver(true)
        await wait("waiting for admission") { m.face.code != nil }
        XCTAssertTrue(host.log.commands.isEmpty)
        host.allow()
        await wait("admitted response") { !m.asSpeaker || host.log.commands.contains("listen") }
        XCTAssertFalse(m.asSpeaker)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.mac.sync.receiving)
    }

    func testSourceChecksIdentityBeforeOpeningCapture() async throws {
        host.fields["host"] = ["id": "b", "name": finder.hosts[0].name]
        m.start()
        await wait("source greeting") { !host.log.greetings.isEmpty }
        await wait("source response") { !m.on || tap.log.open }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(m.on)
        XCTAssertEqual(tap.log.begins, 0)
        XCTAssertTrue(host.log.pcm.isEmpty)
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testReceiverStopsIfTheAdmittedIdentityChanges() async throws {
        host.fields["host"] = ["id": "a", "name": "Desk"]
        host.selectSpeaker(false)
        m.setReceiver(true)
        await wait("registered") { m.receiverStatus == .ready }
        host.fields["host"] = ["id": "b", "name": "Desk"]
        host.selectSpeaker(false)
        await wait("receiver left changed host") { m.receiverStatus == .ended(.wrongHost) }
        XCTAssertFalse(m.asSpeaker)
        XCTAssertFalse(m.mac.sync.receiving)
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
    }

    func testReconnectingSourceChecksTheControlProbe() async throws {
        host.fields["host"] = ["id": "a", "name": "Desk"]
        m.start()
        await wait("sending to original host") { host.log.packets > 0 }
        host.cut()
        host.fields["host"] = ["id": "b", "name": "Desk"]
        await wait("retry probe") { host.log.greetings.count >= 2 }
        await wait("retry result") { !m.on || host.log.greetings.count >= 3 }
        XCTAssertFalse(m.on)
        XCTAssertEqual(host.log.greetings.count, 2)
        XCTAssertTrue(host.log.greetings.last?.hasPrefix("OSCSYNC 2 0 ") == true)
    }

    func testMissingHostIDCannotStartAListenerForAKeyedService() async {
        host.fields.removeValue(forKey: "host")
        host.selectSpeaker(false)
        m.setReceiver(true)
        await wait("missing ID after admission") { m.receiverStatus == .ended(.wrongHost) }
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.mac.sync.receiving)
    }

    func testSourceStopsWhenTheLiveIDDisappears() async {
        m.start()
        await wait("trusted source") { host.log.packets > 0 }
        host.fields.removeValue(forKey: "host")
        await wait("stop current source and release capture") { !m.on && !tap.log.open }
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertFalse(m.live)
    }

    func testUnkeyedSpeakerCanJoinButCannotChangeItsReportedID() async {
        let legacy = HostFinder.Host(name: "Room", endpoint: host.endpoint, key: nil, version: 2)
        finder2.onFound([legacy])
        host.fields.removeValue(forKey: "host")
        host.selectSpeaker(false)
        m.setReceiver(true)
        await wait("legacy endpoint") { m.receiverStatus == .ready }
        let count = host.log.commands.count
        host.fields["host"] = ["id": "first"]
        host.selectSpeaker(true)
        await wait("first identity") { host.log.commands.count > count }
        host.fields["host"] = ["id": "next"]
        host.selectSpeaker(false)
        await wait("legacy ID changed") { m.receiverStatus == .ended(.wrongHost) }
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
    }

    func testRemotePlaybackAloneRefreshesSpeakerActions() async throws {
        host.fields["phase"] = "off"
        host.selectSpeaker(false)
        let control = OutputControl()
        var changes = 0
        control.changed = { _ in changes += 1 }
        control.watch(host.endpoint, hostID: "a", name: "Observer", id: UUID().uuidString)
        defer { control.watch(nil, hostID: nil, name: "", id: nil) }
        await wait("admitted preview") { control.supportsReceivers }
        let idle = changes
        host.fields["phase"] = "on"
        try await Task.sleep(for: .milliseconds(340))
        XCTAssertEqual(changes, idle + 1, "The rows stayed the same but the computer started playing")
        let playing = changes
        host.fields["phase"] = "off"
        try await Task.sleep(for: .milliseconds(340))
        XCTAssertEqual(changes, playing + 1, "Stop must remove the join action")
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testSpeakerShortcutRegistersOnlyAfterClickAndRecoversAfterDisconnect() async throws {
        host.selectSpeaker(false)
        host.fields["targets"] = ["speaker": true, "pod": true]
        m.greet()
        finder2.onFound(finder.hosts)
        let id = UUID()
        m.panel(id, visible: true)
        defer { m.panel(id, visible: false) }
        await wait("playing host in mixer") { m.speakerShortcut != nil }
        let entry = try XCTUnwrap(m.speakerShortcut)
        XCTAssertEqual(entry.key, "a")
        XCTAssertEqual(m.face.note, W("The other computer has started playback"))
        XCTAssertFalse(m.face.whole)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertTrue(host.log.commands.isEmpty)
        m.joinPlayingComputer(entry)
        m.joinPlayingComputer(entry)
        await wait("one silent registration") { m.receiverStatus == .ready }
        XCTAssertNil(m.speakerShortcut)
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
        XCTAssertEqual(tap.log.begins, 0)
        host.cut()
        await wait("explicit rejoin offered") {
            m.receiverStatus == .ended(.disconnected) && m.speakerShortcut == entry
        }
        XCTAssertFalse(m.asSpeaker)
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
        m.joinPlayingComputer(entry)
        await wait("registered again") { m.receiverStatus == .ready }
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen", "listen"])
        XCTAssertTrue(host.log.pcm.isEmpty)
        XCTAssertFalse(m.mac.sync.wanted)
        m.stop()
        await wait("leave without restarting source") { !m.asSpeaker && !m.on }
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testSpeakerShortcutRejectsStaleClicksAndUnavailableOutputs() async throws {
        host.selectSpeaker(false)
        host.fields["targets"] = ["speaker": true, "pod": true]
        m.greet()
        finder2.onFound(finder.hosts)
        let id = UUID()
        m.panel(id, visible: true)
        defer { m.panel(id, visible: false) }
        await wait("playing host") { m.speakerShortcut != nil }
        let entry = try XCTUnwrap(m.speakerShortcut)
        for (field, value) in [("phase", "off"), ("calibration", "running")] {
            host.fields[field] = value
            await wait("not available") { m.speakerShortcut == nil }
            m.joinPlayingComputer(entry)
            XCTAssertFalse(m.asSpeaker)
            host.fields[field] = field == "phase" ? "on" : nil
            await wait("playing again") { m.speakerShortcut != nil }
        }
        m.panel(id, visible: false)
        m.joinPlayingComputer(entry)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertNil(m.speakerShortcut)
        m.panel(id, visible: true)
        await wait("reopened after admission") { m.speakerShortcut != nil }
        finder2.onFound([.init(name: entry.name, endpoint: host.endpoint, key: "other", version: 2)])
        m.joinPlayingComputer(entry)
        XCTAssertNil(m.speakerShortcut)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertFalse(host.log.commands.contains("listen"))
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testSpeakerShortcutRequiresAdmissionAndReportedIdentity() async throws {
        host.manner = .asks
        host.selectSpeaker(false)
        m.greet()
        finder2.onFound(finder.hosts)
        let id = UUID()
        m.panel(id, visible: true)
        defer { m.panel(id, visible: false) }
        await wait("preview needs admission") { m.targetCode != nil }
        XCTAssertNil(m.speakerShortcut)
        host.fields["host"] = ["id": "other"]
        host.allow()
        await wait("wrong identity blocked") { m.wrongComputer }
        XCTAssertNil(m.speakerShortcut)
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testReceiverWaitsForAdmissionAndUsesAnIndependentRemote() async {
        host.manner = .asks; host.selectSpeaker(false)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertEqual(host.log.open, 0)
        m.setReceiver(true)
        await wait("等待允许") { m.face.code == "1234" }
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertTrue(host.log.greetings.first?.hasPrefix("OSCSYNC 2 0 ") == true)
        host.allow()
        await wait("静默候选开始探时") { m.receiverStatus == .ready && host.log.commands.contains { $0.hasPrefix("clock ") } }
        XCTAssertEqual(m.place, .host("a"))
        XCTAssertTrue(m.on && m.asSpeaker && !m.local && !m.live)
        m.start(); m.retry(); m.send("speaker 90")
        XCTAssertFalse(m.mac.sync.turnOn())
        XCTAssertEqual(m.mac.sync.command("again")?.code, "failed")
        XCTAssertEqual(m.mac.sync.command("on")?.code, "failed")
        let guest = NetSource(Greeting(rate: 48000, id: "", name: "Probe"))
        m.mac.sync.play(guest)
        XCTAssertFalse(guest.alive); XCTAssertFalse(m.mac.sync.wanted)
        XCTAssertEqual(tap.log.begins, 0)
        m.stop()
        await wait("只退出音箱") { !m.asSpeaker && !m.on && !m.mac.sync.receiving }
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
        XCTAssertTrue(host.log.pcm.isEmpty)
        make()
        XCTAssertFalse(m.asSpeaker, "重开应用不自动加入")
    }

    func testReceiverDistinguishesSendVolumeFromQuietAndSilentInput() async {
        host.selectSpeaker(false)
        m.panel(UUID(), visible: true)
        m.setReceiver(true)
        await wait("clock") { host.log.commands.count >= 3 }
        host.selectSpeaker(true, volume: 93, sameName: true)
        host.speakerSignal(609, stream: 1)
        await wait("quiet signal") { self.m.face.note == "Send volume 93% · Quiet input" }
        XCTAssertEqual(m.receiverStatus, .receiving)
        m.setReceiverBoost(true)
        m.refresh()
        XCTAssertEqual(m.face.note, "Send volume 93% · Quiet input")
        host.selectSpeaker(true, volume: 0)
        await wait("remote zero") { self.m.face.note == "Turn up this Mac on the sender" }
        host.selectSpeaker(true, volume: true)
        await wait("invalid level") { self.m.face.note == "Quiet input" }
        host.flushAudio()
        await wait("flush") { self.m.receiverStatus == .ready }
        XCTAssertFalse(m.receiverBoost)
        host.selectSpeaker(true, volume: 93)
        host.speakerSignal(0, stream: 2)
        await wait("silence") { self.m.face.note == "Send volume 93% · Silent input" }
        host.selectSpeaker(true, volume: 101)
        await wait("out of range") { self.m.face.note == "Silent input" }
        host.audio(after: 300_000, stream: 3)
        await wait("new stream") { self.m.face.note == "Receiving audio" }
        host.selectSpeaker(false)
        await wait("deselected") { self.m.receiverStatus == .ready }
        XCTAssertFalse(m.face.note.contains("93%"))
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    private final class StalledOutput: ReceiverVolume {
        let name = "Probe", rate = 48000.0
        var changed: () -> Void = {}
        var outputVolume: Double? = 48
        var outputMuted = false
        let stops = OSAllocatedUnfairLock(initialState: 0)
        func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {}
        func stop() { stops.withLock { $0 += 1 } }
    }

    func testReceiverSelectedWhileWaitingAndAfterFlush() async {
        host.selectSpeaker(false, sameName: true)
        m.setReceiver(true)
        await wait("clock") { host.log.commands.count >= 3 }
        let choose = "Select this Mac on the device playing sound"
        let waiting = "Selected · Waiting for audio"
        XCTAssertEqual(m.face.note, choose)
        host.selectSpeaker(true, sameName: true)
        await wait("selected") { self.m.face.note == waiting }
        XCTAssertEqual(m.receiverNote, waiting)
        host.audio(after: 300_000)
        await wait("first stream") { self.m.receiverStatus == .receiving }
        host.flushAudio()
        await wait("flush") { self.m.receiverStatus == .ready }
        XCTAssertEqual(m.face.note, waiting)
        host.fields["mute"] = true
        await wait("muted") { self.m.receiverStatus == .suspended }
        host.fields["mute"] = false
        await wait("unmuted") { self.m.receiverStatus == .ready }
        XCTAssertEqual(m.face.note, waiting)
        host.selectSpeaker(false, sameName: true)
        await wait("deselected") { self.m.face.note == choose }
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    private func changeReceiverRate(to rate: Double) async {
        let first = StalledOutput()
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let receiver = MacReceiver(speaker: {
            if opens.withLock({ $0 += 1; return $0 }) == 1 { return first }
            return FakeSpeaker(rate: rate) { _, pcm in
                let n = pcm.filter { $0 == 0.125 }.count
                heard.withLock { $0 += n }
            }
        })
        defer { receiver.stop() }
        host.selectSpeaker(true)
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        await wait("clock") { receiver.statistics.probes > 0 }
        host.speakerSignal(4096, stream: 1)
        await wait("all audio is scheduled") { receiver.statistics.packets == 251 }
        receiver.quietBoost = true
        first.changed()
        await wait("old output closed") { first.stops.withLock { $0 } == 1 }
        first.changed() // A delayed notification from the old device must be ignored.
        try? await Task.sleep(for: .milliseconds(1350))
        let stats = receiver.statistics
        let samples = heard.withLock { $0 }
        print("OUTPUT rate=\(rate) opens=\(opens.withLock { $0 }) packets=\(stats.packets) missing=\(stats.missing) late=\(stats.late) rendered=\(stats.rendered) matchingSamples=\(samples)")
        XCTAssertEqual(opens.withLock { $0 }, 2)
        XCTAssertGreaterThan(samples, Int(rate * 0.4))
        XCTAssertEqual(stats.missing, 0)
        XCTAssertEqual(stats.late, 0)
        XCTAssertEqual(stats.outputStalls, 0)
        XCTAssertFalse(receiver.quietBoost)
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    func testReceiverChangeKeepsScheduledAudioAt44100() async {
        await changeReceiverRate(to: 44_100)
    }

    func testReceiverChangeKeepsScheduledAudioAt48000() async {
        await changeReceiverRate(to: 48_000)
    }

    func testReceiverChangeDuringPlaybackResumesAtNewRate() async {
        let heard = OSAllocatedUnfairLock(initialState: [0, 0, 0])
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let outputs = [48_000.0, 44_100.0, 48_000.0].enumerated().map { i, rate in
            FakeSpeaker(rate: rate) { _, pcm in
                let matches = pcm.filter { $0 == 0.125 }.count
                heard.withLock { $0[i] += matches }
            }
        }
        let receiver = MacReceiver(speaker: {
            let i = opens.withLock { $0 += 1; return $0 - 1 }
            guard i < outputs.count else { throw HostError("Unexpected restart") }
            return outputs[i]
        })
        defer { receiver.stop() }
        host.selectSpeaker(true)
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        await wait("clock") { receiver.statistics.probes > 0 }
        host.speakerSignal(4096, stream: 2)
        for i in 0..<3 {
            await wait("render on output \(i)") { heard.withLock { $0[i] >= 8192 } }
            if i < 2 { outputs[i].changed() }
        }
        let s = receiver.statistics
        print("SWAP rates=48000,44100,48000 changes=\(s.outputChanges) packets=\(s.packets) missing=\(s.missing) late=\(s.late) matchingSamples=\(heard.withLock { $0 })")
        XCTAssertEqual(s.packets, 251)
        XCTAssertEqual(s.outputChanges, 2)
        XCTAssertEqual(s.outputStalls, 0)
        XCTAssertEqual(s.missing, 0)
        XCTAssertEqual(s.late, 0)
        XCTAssertEqual(opens.withLock { $0 }, 3)
        host.flushAudio()
        await wait("stop after switch") { receiver.statistics.flushes == 1 }
        let samples = heard.withLock { $0 }
        outputs[2].changed()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(heard.withLock { $0 }, samples)
        XCTAssertEqual(opens.withLock { $0 }, 3)
    }

    func testReceiverChangeCannotReopenAfterDeselection() async {
        let first = StalledOutput()
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let receiver = MacReceiver(speaker: { opens.withLock { $0 += 1 }; return first })
        defer { receiver.stop() }
        host.selectSpeaker(true)
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        await wait("clock") { receiver.statistics.probes > 0 }
        host.audio(after: 1_500_000)
        await wait("selected") { receiver.outputDevice === first }
        host.selectSpeaker(false)
        await wait("deselected") { first.stops.withLock { $0 } == 1 }
        first.changed()
        XCTAssertEqual(receiver.statistics.outputChanges, 0)
        XCTAssertNil(receiver.outputDevice)
        XCTAssertEqual(opens.withLock { $0 }, 1)
    }

    func testReceiverChangeChecksLocalPlaybackGate() async {
        let first = StalledOutput(), allowed = OSAllocatedUnfairLock(initialState: true)
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let receiver = MacReceiver(speaker: { opens.withLock { $0 += 1 }; return first },
                                   canPlay: { allowed.withLock { $0 } })
        defer { receiver.stop() }
        host.selectSpeaker(true)
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        await wait("clock") { receiver.statistics.probes > 0 }
        host.audio(after: 1_500_000)
        await wait("queued") { receiver.outputDevice === first }
        receiver.quietBoost = true
        allowed.withLock { $0 = false }
        first.changed()
        XCTAssertEqual(receiver.statistics.outputChanges, 1)
        XCTAssertNil(receiver.outputDevice)
        XCTAssertFalse(receiver.quietBoost)
        XCTAssertEqual(opens.withLock { $0 }, 1)
    }

    func testReceiverChangeDoesNotLoopBeforeFirstRender() async {
        let first = StalledOutput(), second = StalledOutput()
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let last = OSAllocatedUnfairLock<MacReceiver.Status?>(initialState: nil)
        let receiver = MacReceiver(speaker: {
            opens.withLock { $0 += 1; return $0 == 1 ? first : second }
        }, change: { state in last.withLock { $0 = state } })
        defer { receiver.stop() }
        host.selectSpeaker(true)
        receiver.start(host.endpoint, name: "Receiver", id: UUID().uuidString)
        await wait("clock") { receiver.statistics.probes > 0 }
        host.audio(after: 1_500_000)
        await wait("first") { receiver.outputDevice === first }
        first.changed()
        await wait("second") { receiver.outputDevice === second }
        second.changed()
        XCTAssertEqual(receiver.statistics.outputChanges, 2)
        XCTAssertEqual(last.withLock { $0 }, .ended(.noOutput))
        XCTAssertEqual(opens.withLock { $0 }, 2)
        XCTAssertNil(receiver.outputDevice)
        XCTAssertEqual(second.stops.withLock { $0 }, 1)
    }

    func testReceiverReleasesStalledOutputAndResumesAfterSilence() async {
        let stuck = StalledOutput(), heard = OSAllocatedUnfairLock(initialState: 0)
        make(receiverSpeaker: {
            if stuck.stops.withLock({ $0 }) == 0 { return stuck }
            return FakeSpeaker { _, pcm in
                let count = pcm.filter { $0 != 0 }.count
                heard.withLock { $0 += count }
            }
        })
        host.selectSpeaker(true)
        m.begin(); finder2.onFound(finder.hosts); m.setReceiver(true)
        m.panel(UUID(), visible: true)
        await wait("clock") { host.log.commands.count >= 3 }
        host.audio(after: 1_500_000)
        await wait("first output") { self.m.receiverLevel?.level == 48 }
        m.setReceiverBoost(true)
        try? await Task.sleep(for: .milliseconds(850))
        XCTAssertEqual(stuck.stops.withLock { $0 }, 0, "retain long-delay audio")
        XCTAssertTrue(m.receiverBoost)
        try? await Task.sleep(for: .milliseconds(1500))
        m.refresh()
        XCTAssertEqual(stuck.stops.withLock { $0 }, 1)
        XCTAssertEqual(m.face.note, "Selected · Waiting for audio")
        XCTAssertNil(m.receiverLevel)
        XCTAssertFalse(m.receiverBoost)
        m.adjustReceiverVolume(90)
        XCTAssertEqual(stuck.outputVolume, 48)
        host.audio(after: 200_000, stream: 2)
        await wait("new stream reaches replacement") { heard.withLock { $0 } > 0 }
        await wait("drained normally") { self.m.receiverStatus == .ready }
        XCTAssertEqual(m.face.note, "Selected · Waiting for audio")
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    func testReceiverStallKeepsScheduledTailOnReplacement() async {
        let stuck = StalledOutput(), heard = OSAllocatedUnfairLock(initialState: 0)
        make(receiverSpeaker: {
            if stuck.stops.withLock({ $0 }) == 0 { return stuck }
            return FakeSpeaker { _, pcm in
                if pcm.contains(where: { $0 != 0 }) { heard.withLock { $0 += 1 } }
            }
        })
        host.selectSpeaker(true)
        m.begin(); finder2.onFound(finder.hosts); m.setReceiver(true)
        await wait("clock") { host.log.commands.count >= 3 }
        host.speakerSignal(4096, stream: 7)
        await wait("first output") { self.m.receiverStatus == .receiving }
        await wait("recovered without a second stream") { heard.withLock { $0 } > 0 }
        XCTAssertEqual(stuck.stops.withLock { $0 }, 1)
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    func testReceiverStallDoesNotKeepOpeningBrokenOutputs() async {
        let opens = OSAllocatedUnfairLock(initialState: 0)
        make(receiverSpeaker: {
            opens.withLock { $0 += 1 }
            return StalledOutput()
        })
        host.selectSpeaker(true)
        m.begin(); finder2.onFound(finder.hosts); m.setReceiver(true)
        await wait("clock") { host.log.commands.count >= 3 }
        host.speakerSignal(0, stream: 3)
        await wait("output failed") { self.m.receiverStatus == .ended(.noOutput) }
        XCTAssertEqual(opens.withLock { $0 }, 2)
        XCTAssertNil(m.receiverLevel)
        XCTAssertFalse(m.mac.sync.receiving)
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    // Mimic a device that accepts a write before its volume getter catches up.
    private final class DeferredOutput: ReceiverVolume {
        let name = "Speaker", rate = 48000.0
        var changed: () -> Void = {}
        var reported: Double? = 93
        var requests = [Double]()
        var outputVolume: Double? {
            get { reported }
            set { if let newValue { requests.append(newValue) } }
        }
        var muteWrites = [Bool]()
        var outputMuted = true { didSet { muteWrites.append(outputMuted) } }
        var now = 10.0
        func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {}
        func stop() {}
    }

    private func receivingMuted(_ id: UUID = UUID()) async -> DeferredOutput {
        let out = DeferredOutput()
        make(receiverSpeaker: { out }, clock: { out.now })
        host.selectSpeaker(false)
        m.begin(); finder2.onFound(finder.hosts); m.setReceiver(true)
        await wait("clock") { host.log.commands.count >= 3 }
        m.panel(id, visible: true)
        host.selectSpeaker(true); host.audio(after: 2_000_000)
        await wait("muted receiver") { m.receiverLevel?.level == 0 }
        XCTAssertEqual(m.face.note, "This Mac is muted")
        XCTAssertEqual(out.muteWrites, [])
        return out
    }

    func testDeferredReceiverVolumeWaitsForLatestDrag() async {
        let out = await receivingMuted()
        m.adjustReceiverVolume(72)
        m.adjustReceiverVolume(38)
        out.reported = 72; m.refresh()
        XCTAssertEqual(m.receiverLevel?.level, 0)
        XCTAssertEqual(out.muteWrites, [], "do not open at the older, louder level")
        out.now += 0.5; out.reported = 38; m.refresh(); m.refresh()
        XCTAssertEqual(out.requests, [72, 38])
        XCTAssertEqual(out.muteWrites, [false])
        XCTAssertEqual(m.receiverLevel?.level, 38)
        XCTAssertEqual(m.face.note, "Send volume 30%")
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    func testDeferredReceiverRestoreFromZero() async {
        let out = await receivingMuted()
        out.reported = 0; m.refresh()
        m.adjustReceiverVolume(nil)
        XCTAssertEqual(out.muteWrites, [])
        out.reported = 10; m.refresh()
        XCTAssertEqual(out.requests, [10])
        XCTAssertEqual(out.muteWrites, [false])
        XCTAssertEqual(m.receiverLevel?.level, 10)
    }

    func testDeferredReceiverDropsClosedExpiredAndZeroRequests() async {
        let id = UUID(), out = await receivingMuted(id)
        m.adjustReceiverVolume(57)
        m.panel(id, visible: false)
        out.reported = 57; m.panel(id, visible: true)
        m.adjustReceiverVolume(52)
        out.now += 2; out.reported = 52; m.refresh()
        m.adjustReceiverVolume(48); m.adjustReceiverVolume(0)
        out.reported = 48; m.refresh()
        m.adjustReceiverVolume(35)
        out.reported = nil; m.refresh()
        out.reported = 35; m.refresh()
        m.adjustReceiverVolume(25)
        m.setReceiver(false)
        out.reported = 25; m.refresh()
        XCTAssertEqual(out.requests, [57, 52, 48, 0, 35, 25])
        XCTAssertEqual(out.muteWrites, [])
    }

    func testDeferredReceiverSecondTapNeverOpensAtOldLevel() async {
        let out = await receivingMuted()
        m.adjustReceiverVolume(17)
        m.adjustReceiverVolume(nil)
        out.reported = 17; m.refresh()
        XCTAssertEqual(out.requests, [17])
        XCTAssertEqual(out.muteWrites, [])
        XCTAssertEqual(m.receiverLevel?.level, 0)
    }

    func testDeferredReceiverExternalChangesCancelRestore() async {
        let out = await receivingMuted()
        m.adjustReceiverVolume(33)
        out.reported = 50; m.refresh()
        out.reported = 33; m.refresh()
        XCTAssertEqual(out.muteWrites, [])
        m.adjustReceiverVolume(75)
        out.outputMuted = false; m.refresh()
        out.outputMuted = true; out.reported = 75; m.refresh()
        XCTAssertEqual(out.muteWrites, [false, true])
        XCTAssertEqual(m.receiverLevel?.level, 0)
    }

    func testDeferredReceiverDropsRequestOnDeselect() async {
        let out = await receivingMuted()
        m.adjustReceiverVolume(44)
        host.selectSpeaker(false)
        await wait("deselected") { m.receiverStatus == .ready }
        out.reported = 44
        host.selectSpeaker(true); host.audio(after: 2_000_000, stream: 2)
        await wait("same speaker rejoined") { m.receiverLevel?.level == 0 }
        XCTAssertEqual(out.requests, [44])
        XCTAssertEqual(out.muteWrites, [])
    }

    func testReceiverSystemLevelOnlyChangesOnLocalGesture() async {
        final class Output: ReceiverVolume {
            let name = "Speaker", rate = 48000.0
            var changed: () -> Void = {}
            var writes = 0
            var outputVolume: Double? = 93 { didSet { writes += 1 } }
            var outputMuted = false { didSet { writes += 1 } }
            func start(_ render: @escaping (Int64, Int, UnsafeMutablePointer<Float>) -> Void) throws {}
            func stop() {}
        }
        let out = Output(), id = UUID()
        make(receiverSpeaker: { out })
        host.selectSpeaker(false)
        m.begin(); finder2.onFound(finder.hosts); m.setReceiver(true)
        await wait("clock") { host.log.commands.count >= 3 }
        m.panel(id, visible: true)
        host.selectSpeaker(true); host.audio(after: 2_000_000)
        await wait("receiver level") { m.receiverLevel?.level == 93 }
        XCTAssertEqual(m.face.note, "Send volume 30%")
        XCTAssertEqual(out.writes, 0)
        m.setReceiverBoost(true)
        XCTAssertTrue(m.receiverBoost)
        XCTAssertEqual(out.writes, 0)
        out.outputVolume = 55
        m.refresh()
        XCTAssertEqual(m.receiverLevel?.level, 55)
        m.adjustReceiverVolume(38)
        XCTAssertEqual(out.outputVolume, 38)
        m.adjustReceiverVolume(nil)
        XCTAssertTrue(out.outputMuted)
        XCTAssertEqual(m.receiverLevel?.level, 0)
        m.refresh()
        XCTAssertEqual(m.face.note, "This Mac is muted")
        m.adjustReceiverVolume(nil)
        XCTAssertEqual(m.receiverLevel?.level, 38)
        XCTAssertEqual(out.writes, 4)
        m.panel(id, visible: false)
        m.adjustReceiverVolume(100)
        XCTAssertEqual(out.writes, 4)
        host.selectSpeaker(false)
        await wait("left") { m.receiverStatus == .ready }
        m.panel(id, visible: true)
        m.adjustReceiverVolume(100)
        XCTAssertNil(m.receiverLevel)
        XCTAssertFalse(m.receiverBoost)
        XCTAssertEqual(out.writes, 4)
        XCTAssertEqual(host.log.commands.filter { !$0.hasPrefix("clock ") }, ["listen"])
    }

    func testReceiverRealLinkAndFakeOutputFlushAndResume() async {
        let opened = OSAllocatedUnfairLock(initialState: 0), nonzero = OSAllocatedUnfairLock(initialState: 0)
        make(receiverSpeaker: {
            opened.withLock { $0 += 1 }
            return FakeSpeaker { _, samples in
                let n = samples.filter { $0 != 0 }.count
                nonzero.withLock { $0 += n }
            }
        })
        host.selectSpeaker(false)
        m.begin(); finder2.onFound(finder.hosts); m.setReceiver(true)
        await wait("探时") { host.log.commands.count >= 3 }
        host.audio(after: 80_000)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(opened.withLock { $0 }, 0, "还没被选中不打开音箱")
        host.selectSpeaker(true); host.audio(after: 400_000)
        await wait("收到待播数据") { m.receiverStatus == .receiving }
        XCTAssertNil(m.receiverLevel, "A test output must not control the system speaker")
        m.adjustReceiverVolume(70)
        m.setReceiverBoost(true)
        XCTAssertTrue(m.receiverBoost)
        host.flushAudio()
        await wait("清空") { m.receiverStatus == .ready }
        XCTAssertFalse(m.receiverBoost)
        m.setReceiverBoost(true)
        XCTAssertFalse(m.receiverBoost)
        try? await Task.sleep(for: .milliseconds(430))
        XCTAssertEqual(nonzero.withLock { $0 }, 0)
        host.audio(after: 120_000, stream: 2, frame: 1408)
        await wait("新的数据确实到了假音箱") { nonzero.withLock { $0 } > 0 }
        XCTAssertFalse(m.receiverBoost)
        m.setReceiverBoost(true)
        XCTAssertTrue(m.receiverBoost)
        host.selectSpeaker(false)
        await wait("取消选中但不注销") { m.receiverStatus == .ready }
        XCTAssertFalse(m.receiverBoost)
        XCTAssertTrue(m.asSpeaker)
        XCTAssertEqual(host.log.open, 1)
        host.cut()
        await wait("断开注销") { m.receiverStatus == .ended(.disconnected) && !m.mac.sync.receiving }
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(host.log.open, 1, "不能自动连回来")
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testReceiverRefusesOldHostAndClosedGate() async {
        m.setReceiver(true)
        await wait("不支持") { m.receiverStatus == .ended(.unsupported) }
        XCTAssertTrue(host.log.commands.isEmpty)
        host.manner = .asks
        m.setReceiver(true)
        await wait("还没允许") { m.face.code != nil }
        host.bye("not_allowed", "", code: "refused")
        await wait("主机不允许") { m.receiverStatus == .ended(.refused) }
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.mac.sync.receiving)
    }

    func testReceiverCannotStartWithLocalPlaybackOrSource() async {
        m.choose(.here)
        XCTAssertFalse(m.canJoin)
        m.start()
        await wait("本机在开") { m.on && m.mac.sync.wanted }
        m.setReceiver(true); XCTAssertFalse(m.asSpeaker)
        m.stop(); await wait("本机停好") { !m.mac.sync.wanted }
        m.choose(.host("a")); m.start()
        await wait("本机是声源") { tap.log.open }
        m.setReceiver(true); XCTAssertFalse(m.asSpeaker)
        XCTAssertFalse(host.log.commands.contains("listen"))
        m.stop(); host.selectSpeaker(false); m.setReceiver(true)
        await wait("采集关闭才做音箱") { m.receiverStatus == .ready && !tap.log.open }
        m.choose(.here)
        await wait("换目的地只退出，不自动播放") { !m.on && !m.asSpeaker && m.local }
        XCTAssertFalse(m.mac.sync.wanted)
    }

    func testReceiverSleepAndRapidCancellation() async {
        host.selectSpeaker(false)
        m.setReceiver(true); m.setReceiver(false)
        await wait("取消未完成的加入") { !m.asSpeaker }
        XCTAssertEqual(host.log.open, 0)
        m.setReceiver(true)
        await wait("已加入") { m.receiverStatus == .ready }
        events.sleep()
        await wait("合盖退出") { !m.asSpeaker && !m.mac.sync.receiving }
        events.wake()
        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(host.log.open, 1)
    }

    func testVolumeRowsDoNotRestoreAnExcludedOutput() async {
        m.choose(.here)
        m.setTarget(pod: false, on: false)
        await wait("only HomePod") { self.m.targets == OutputTargets(speaker: false) && !self.m.targetsPending }
        XCTAssertFalse(m.linkActive)
        m.adjustOutput(pod: false, volume: 80)
        m.adjustOutput(pod: true, volume: 0)
        await wait("zero is still selected") { self.m.state.podVolume == 0 }
        XCTAssertEqual(m.targets, OutputTargets(speaker: false))
        XCTAssertEqual(m.state.speakerVolume, 20)
        m.setTarget(pod: true, on: false)
        await wait("no outputs") { self.m.targets == OutputTargets(speaker: false, pod: false) && !self.m.targetsPending }
        m.adjustOutput(pod: true, volume: 90)
        m.adjustOutput(pod: false, volume: 90)
        XCTAssertEqual(m.state.podVolume, 0)
        XCTAssertEqual(m.state.speakerVolume, 20)
        m.setTarget(pod: false, on: true)
        await wait("computer only") { self.m.targets == OutputTargets(pod: false) && !self.m.targetsPending }
        XCTAssertEqual(m.state.speakerVolume, 20)
        XCTAssertFalse(m.linkActive)
        m.setTarget(pod: true, on: true)
        await wait("restored") { self.m.linkActive }
        XCTAssertFalse(m.on)
        XCTAssertEqual(m.state.podVolume, 0)
    }

    func testTwoOutputsWithOneNameHaveDistinctRows() throws {
        let a = try XCTUnwrap(HostState.Receiver(id: "aaaa0001", name: "Studio", on: true, volume: 15))
        let b = try XCTUnwrap(HostState.Receiver(id: "bbbb0002", name: "Studio", on: false, volume: 42))
        XCTAssertEqual(Bars.title(a, among: [a, b]), "Studio · 0001")
        XCTAssertEqual(Bars.title(b, among: [a, b]), "Studio · 0002")
        XCTAssertEqual(Bars.title(a, among: [a]), "Studio")
        let c = try XCTUnwrap(HostState.Receiver(id: "cccc0001", name: "Studio", on: false, volume: 20))
        XCTAssertNotEqual(Bars.title(a, among: [a, c]), Bars.title(c, among: [a, c]))
        XCTAssertEqual(Bars.title(c, among: [a, c]), Bars.title(c, among: [c, a]))
    }

    func testCalibrationRemainsDiscoverableButNeedsBothPrimaryOutputs() {
        var state: [String: Any] = ["phase": "on", "offset": 250, "rear": true,
                                    "targets": ["speaker": true, "pod": true]]
        m.pose(on: true, place: .here, face: .off, state: HostState(state), live: true)
        XCTAssertTrue(m.canCalibrate)
        XCTAssertTrue(m.state.rear)
        state["targets"] = ["speaker": false, "pod": true]
        m.pose(on: true, place: .here, face: .off, state: HostState(state), live: true)
        XCTAssertFalse(m.canCalibrate)
        state["targets"] = ["speaker": true, "pod": true]
        state["calibration"] = "running"
        m.pose(on: true, place: .here, face: .off, state: HostState(state), live: true)
        XCTAssertFalse(m.canCalibrate)
        XCTAssertFalse(host.log.commands.contains("calibrate"))
    }

    private func stageIdleOutputs(epoch: Bool = true) async -> UUID {
        host.fields["phase"] = "off"
        if epoch { host.fields["layoutEpoch"] = String(repeating: "a", count: 32) }
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.selectSpeaker(false)
        let panel = UUID()
        m.greet(); m.choose(.host("a")); m.panel(panel, visible: true)
        await wait("idle roster") { m.targets?.both == true && m.mixerOutputs.count == 4 }
        m.changeMixer("abcd1234", to: 47)
        m.changeMixer("monitor", to: 23)
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 23, 47])
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
        return panel
    }

    func testStagedOutputsRecheckLayoutWhenSourceStarts() async throws {
        let panel = await stageIdleOutputs()
        defer { m.panel(panel, visible: false) }
        host.replaceLayoutOnNextSource()
        m.startMixer()
        await wait("changed layout at source greeting") {
            m.live && tap.log.open && m.state.layoutEpoch == String(repeating: "b", count: 32)
        }
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(m.playOnMac)
        XCTAssertFalse(host.log.commands.contains("listen"))
        XCTAssertFalse(host.log.commands.contains { $0.hasPrefix("receiver ") || $0.hasPrefix("rvol ") })
        XCTAssertEqual(m.targets, OutputTargets())
    }

    func testStagedOutputsForgetSelectionsWhenPermissionEnds() async {
        let panel = await stageIdleOutputs(epoch: false)
        defer { m.panel(panel, visible: false) }
        host.bye("not_allowed", "", code: "closed")
        await wait("permission withdrawn") { m.face.first == .askAgain }
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        m.act(.askAgain)
        await wait("read fresh list") { m.mixerOutputs.count == 4 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 0, 0])
        XCTAssertFalse(m.playOnMac)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testStagedOutputsFollowTheCurrentIdleLayout() async {
        let panel = await stageIdleOutputs()
        defer { m.panel(panel, visible: false) }
        host.fields["layoutEpoch"] = String(repeating: "b", count: 32)
        host.selectSpeaker(false, volume: 35)
        await wait("fresh roster") { m.state.receivers?.first?.volume == 35 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 0, 0])
        XCTAssertFalse(m.playOnMac)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testStagedOutputsSameLayoutSurvivesReconnectAndExplicitRemoval() async {
        let panel = await stageIdleOutputs()
        defer { m.panel(panel, visible: false) }
        host.cut()
        await wait("offline") { m.computerRecovery == .retrying }
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        await wait("same roster") { m.mixerOutputs.count == 4 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 23, 47])
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
        m.changeMixer("monitor", to: 0)
        m.changeMixer("abcd1234", to: 31)
        m.startMixer()
        await wait("only selected extra") { m.otherSpeakers.first?.on == true }
        XCTAssertEqual(m.otherSpeakers.first?.volume, 31)
        XCTAssertFalse(m.playOnMac)
        XCTAssertFalse(host.log.commands.contains("listen"))
        XCTAssertEqual(host.log.commands.filter { $0.hasPrefix("rvol ") || $0.hasPrefix("receiver ") },
                       ["rvol abcd1234 31", "receiver abcd1234 1"])
        m.stop()
        await wait("stopped") { !m.on && !tap.log.open }
    }

    func testStagedOutputsSameEpochDoesNotOverrideRevocation() async throws {
        let panel = await stageIdleOutputs()
        defer { m.panel(panel, visible: false) }
        host.bye("not_allowed", "", code: "expired")
        await wait("permission expired") { m.face.first == .askAgain }
        m.act(.askAgain)
        await wait("new permission") { m.mixerOutputs.count == 4 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 0, 0])
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.last))
        XCTAssertEqual(m.mixerOutputs.last?.level, 30, "Use the current gain instead of the old 47")
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testStagedOutputsLegacyReconnectRequiresNewSelection() async {
        let panel = await stageIdleOutputs(epoch: false)
        defer { m.panel(panel, visible: false) }
        host.cut()
        await wait("offline") { m.computerRecovery == .retrying }
        await wait("legacy reconnect") { m.mixerOutputs.count == 4 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 0, 0])
        XCTAssertFalse(m.playOnMac)
        XCTAssertTrue(host.log.commands.isEmpty)
        m.changeMixer("abcd1234", to: 36)
        m.startMixer()
        await wait("legacy explicit selection") { m.otherSpeakers.first?.on == true }
        XCTAssertEqual(m.otherSpeakers.first?.volume, 36)
        XCTAssertFalse(host.log.commands.contains("listen"))
    }

    func testStagedOutputsReopenKeepsOnlyVerifiedChoices() async {
        let panel = await stageIdleOutputs()
        m.panel(panel, visible: false)
        XCTAssertEqual(host.log.greetings.count, 1)
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("same layout after reopen") { m.mixerOutputs.count == 4 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 23, 47])
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.mac.sync.receiving)
        m.changeMixer("abcd1234", to: 0)
        m.startMixer()
        await wait("only this Mac rejoins") { m.localMonitor?.on == true }
        XCTAssertEqual(m.localMonitor?.volume, 23)
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
        XCTAssertFalse(host.log.commands.contains("rvol abcd1234 47"))
        m.stop()
        await wait("monitor stopped") { !m.on && !m.mac.sync.receiving && !tap.log.open }
    }

    func testStagedOutputsLegacyCloseDoesNotCarryOldSwitches() async {
        let panel = await stageIdleOutputs(epoch: false)
        let other = UUID()
        m.panel(other, visible: true)
        m.panel(panel, visible: false)
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 23, 47])
        m.panel(other, visible: false)
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("unverified roster after reopen") { m.mixerOutputs.count == 4 }
        XCTAssertEqual(m.mixerOutputs.map(\.level), [8, 30, 0, 0])
        XCTAssertEqual(host.log.greetings.count, 2)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testStagedOutputsSummaryCountsOnlySelectedRows() async {
        let panel = await stageIdleOutputs()
        defer { m.panel(panel, visible: false) }
        m.refresh()
        XCTAssertEqual(m.face.note, "4 selected")
        host.fields["layoutEpoch"] = String(repeating: "b", count: 32)
        host.selectSpeaker(false, volume: 35)
        await wait("reset preview") { m.state.receivers?.first?.volume == 35 }
        XCTAssertEqual(m.face.note, "2 selected")
        host.fields["targets"] = ["speaker": false, "pod": false]
        await wait("nothing selected") { m.targets == OutputTargets(speaker: false, pod: false) }
        XCTAssertEqual(m.face.note, "Select a speaker to start")
        m.changeMixer("monitor", to: 18)
        m.refresh()
        XCTAssertEqual(m.face.note, "1 selected")
        XCTAssertFalse(m.on)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    private func beginReplayMix() async {
        host.fields["layoutEpoch"] = String(repeating: "a", count: 32)
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.fields["phase"] = "off"
        host.slow = 0.35
        host.selectSpeaker(false, volume: 61, sameName: true)
        m.greet(); m.choose(.host("a")); m.panel(UUID(), visible: true)
        await wait("idle mix") { self.m.targets?.both == true && self.m.mixerOutputs.count == 5 }
        host.fields["phase"] = "on"
        m.startMixer()
        await wait("source is streaming") { self.m.live && self.tap.log.open }
        host.selectSpeaker(true, volume: 61, sameName: true)
        await wait("two confirmed outputs with the same name") {
            self.m.otherSpeakers.count == 2 && self.m.otherSpeakers.allSatisfy(\.on)
        }
    }

    private func stoppedReplayMix() async {
        m.stop()
        host.fields["receivers"] = [["id": "deadbeef", "name": "Probe", "on": false, "volume": 2],
                                    ["id": "abcd1234", "name": "Probe", "on": false, "volume": 61]]
        await wait("unchanged speaker still selected for replay") {
            !self.m.on && !self.tap.log.open && self.m.mixerOutputs.contains { $0.id == "deadbeef" && $0.level == 2 }
        }
        XCTAssertFalse(m.playOnMac)
    }

    func testQuickReplayClosingAndStoppingInOneTurn() async throws {
        await beginReplayMix()
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.first { $0.id == "abcd1234" }))
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 0)
        XCTAssertFalse(host.log.commands.contains("receiver abcd1234 1"))
        let count = host.log.commands.count
        m.startMixer()
        await wait("retained route alone") {
            self.host.log.commands.contains("receiver deadbeef 1") && self.m.live && self.m.state.pendingReceiver == nil
        }
        let replay = host.log.commands.dropFirst(count)
        XCTAssertFalse(replay.contains("receiver abcd1234 1"))
        XCTAssertFalse(replay.contains { $0.hasPrefix("rvol abcd1234 ") })
    }

    func testQuickReplayClosingBehindPendingGain() async {
        await beginReplayMix()
        m.changeMixer("abcd1234", to: 32)
        await wait("gain in flight") { self.host.log.commands.contains("rvol abcd1234 32") }
        m.changeMixer("abcd1234", to: 0)
        await wait("close queued") { self.m.state.pendingSwitches.contains("abcd1234") }
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 0)
        XCTAssertFalse(host.log.commands.contains("receiver abcd1234 1"))
    }

    func testQuickReplayQuieterReleaseBeforeStop() async {
        await beginReplayMix()
        m.changeMixer("abcd1234", to: 41)
        await wait("gain in flight") { self.host.log.commands.contains("rvol abcd1234 41") }
        m.changeMixer("abcd1234", to: 17)
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 17)
        m.startMixer()
        await wait("selected gain applied") { self.m.otherSpeakers.last?.on == true && self.m.state.pendingReceiver == nil }
        XCTAssertEqual(m.otherSpeakers.first { $0.id == "abcd1234" }?.volume, 17)
    }

    func testQuickReplayDoesNotRaiseUnconfirmedGain() async {
        await beginReplayMix()
        m.changeMixer("abcd1234", to: 93)
        await wait("louder request still pending") { self.m.state.pendingGains["abcd1234"] == 93 }
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 61)
    }

    func testQuickReplayRemembersConfirmedIncrease() async {
        await beginReplayMix()
        m.changeMixer("abcd1234", to: 76)
        await wait("confirmed gain") {
            self.m.otherSpeakers.first { $0.id == "abcd1234" }?.volume == 76 && self.m.state.pendingReceiver == nil
        }
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 76)
    }

    func testQuickReplayDoesNotEnableUnconfirmedSelection() async {
        await beginReplayMix()
        host.selectSpeaker(false, volume: 61, sameName: true)
        await wait("one speaker already off") { self.m.otherSpeakers.last?.on == false }
        m.changeMixer("abcd1234", to: 18)
        await wait("enable queued") { self.m.state.pendingSwitches.contains("abcd1234") }
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 0)
    }

    func testQuickReplayClosingSurvivesAckTimeout() async {
        m.source.keeper.timing.ack = 0.04
        await beginReplayMix()
        m.changeMixer("abcd1234", to: 0)
        await wait("close has timed out") {
            self.host.log.commands.contains("receiver abcd1234 0") && self.m.source.keeper.snapshot.state?.pendingReceiver == nil
        }
        XCTAssertEqual(m.otherSpeakers.last?.on, true)
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 0)
    }

    private func beginReplayMonitor() async {
        await beginReplayMix()
        host.selectSpeaker(false, volume: 61, sameName: true)
        await wait("monitor slot") { self.m.otherSpeakers.last?.on == false }
        m.setPlayOnMac(true)
        await wait("monitor playing") {
            self.m.localMonitor?.on == true && self.m.state.pendingReceiver == nil
        }
    }

    func testQuickReplayMonitorDoesNotBecomeAnExtraRow() async {
        await beginReplayMonitor()
        m.changeMixer("monitor", to: 0)
        XCTAssertFalse(m.otherSpeakers.contains { $0.id == "abcd1234" })
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "monitor" }?.level, 0)
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 0)
    }

    func testQuickReplayMonitorKeepsQuieterRelease() async {
        await beginReplayMonitor()
        m.changeMixer("monitor", to: 12)
        await stoppedReplayMix()
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "monitor" }?.level, 12)
        XCTAssertEqual(m.mixerOutputs.first { $0.id == "abcd1234" }?.level, 0)
    }

    func testQuickReplayStillRechecksLayout() async {
        await beginReplayMix()
        m.changeMixer("abcd1234", to: 17)
        await stoppedReplayMix()
        host.replaceLayoutOnNextSource()
        let count = host.log.commands.count
        m.startMixer()
        await wait("new layout") {
            self.m.live && self.tap.log.open && self.m.state.layoutEpoch == String(repeating: "b", count: 32)
        }
        XCTAssertFalse(host.log.commands.dropFirst(count).contains { $0.hasPrefix("rvol ") || $0.hasPrefix("receiver ") })
        XCTAssertFalse(m.playOnMac)
    }

    private func prepareStoppedGroup() async {
        host.fields["host"] = ["id": "a", "name": "Desk"]
        host.fields["layoutEpoch"] = String(repeating: "a", count: 32)
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "abcdefab", "name": "Room", "on": true]]
        host.selectSpeaker(false)
        m.greet(); m.panel(UUID(), visible: true)
        await wait("routing supported") { self.m.showsMacOutput && self.m.targets?.both == true }
        m.setPlayOnMac(true); m.startMixer()
        await wait("monitor playing") { self.m.localMonitor?.on == true }
        m.stop()
        await wait("stop before preview") { !self.m.on && !self.m.mac.sync.receiving && !self.tap.log.open }
        host.selectSpeaker(false)
        await wait("preview only") { self.m.mixerOutputs.contains { $0.id == "monitor" && $0.level == 30 } }
        XCTAssertFalse(m.playOnMac)
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
    }

    func testMixerRestoresGroupOnlyAfterPlayWithFreshRegistration() async {
        await prepareStoppedGroup()
        m.changeMixer("monitor", to: 19)
        XCTAssertFalse(m.playOnMac)
        XCTAssertFalse(m.mac.sync.receiving)
        m.startMixer()
        await wait("rejoined after play") {
            self.host.log.commands.filter { $0 == "receiver abcd1234 1" }.count == 2
        }
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 2)
        XCTAssertTrue(host.log.commands.contains("rvol abcd1234 19"))
    }

    func testMixerCanRemovePreviewBeforePlaying() async {
        await prepareStoppedGroup()
        m.changeMixer("monitor", to: 0)
        m.startMixer()
        await wait("source only") { self.m.live && self.tap.log.open }
        XCTAssertFalse(m.playOnMac)
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
    }

    func testMixerRejectsPreviousLayoutIfHostChangedAfterPreview() async {
        await prepareStoppedGroup()
        host.replaceLayoutOnNextSource()
        m.startMixer()
        await wait("changed host epoch") {
            self.m.live && self.tap.log.open && self.m.state.layoutEpoch == String(repeating: "b", count: 32)
        }
        XCTAssertFalse(m.playOnMac)
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
    }

    func testMixerPositionUsesTheVisibleTrackAndNoDragThreshold() {
        XCTAssertEqual(MixerMove.percent(x: -10, width: 280), 0)
        XCTAssertEqual(MixerMove.percent(x: 7, width: 280), 3)
        XCTAssertEqual(MixerMove.percent(x: 140, width: 280), 50)
        XCTAssertEqual(MixerMove.percent(x: 224, width: 280), 80)
        XCTAssertEqual(MixerMove.percent(x: 281, width: 280), 100)
        XCTAssertNil(MixerMove.percent(x: 0, width: 0))
    }

    func testMixerLinkKeepsDifferencesAndExcludesOffRows() {
        let rows = [MixerOutput(id: "speaker", name: "A", gain: 15, enabled: true),
                    MixerOutput(id: "podvol", name: "B", gain: 40, enabled: true),
                    MixerOutput(id: "monitor", name: "C", gain: 60, enabled: true),
                    MixerOutput(id: "aabb0001", name: "D", gain: 28, enabled: false)]
        let move = MixerMove(rows[1], rows: rows, linked: true)
        XCTAssertEqual(move.levels(at: 75), ["speaker": 50, "podvol": 75, "monitor": 95])
        XCTAssertEqual(move.levels(at: 95), ["speaker": 70, "podvol": 95, "monitor": 100])
        XCTAssertEqual(move.levels(at: 10), ["speaker": 0, "podvol": 10, "monitor": 30])
        XCTAssertEqual(move.levels(at: 40), ["speaker": 15, "podvol": 40, "monitor": 60])
        XCTAssertEqual(MixerMove(rows[0], rows: rows, linked: false).levels(at: 74), ["speaker": 74])
        XCTAssertEqual(MixerMove(rows[3], rows: rows, linked: true).levels(at: 12), ["aabb0001": 12])
    }

    func testMixerLinkAdjustsThreeLiveOutputsWithoutRestartingPlayback() async throws {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "abcdefab", "name": "Room", "on": true]]
        host.fields["linked"] = false
        host.selectSpeaker(false)
        m.greet(); m.panel(UUID(), visible: true)
        await wait("available") { self.m.showsMacOutput && self.m.targets?.both == true }
        m.setPlayOnMac(true); m.start()
        await wait("three ready") {
            self.m.localMonitor?.on == true && self.m.mixerOutputs.count == 3 && !self.m.linked
        }
        m.setLinked(true)
        await wait("linked") { self.host.log.commands.contains("link 1") && self.m.linked }
        let rows = m.mixerOutputs
        XCTAssertEqual(rows.map(\.level), [8, 30, 30])
        m.adjustMixer(MixerMove(rows[0], rows: rows, linked: m.linked), to: 58, final: true)
        await wait("three linked commands") {
            ["speaker 58", "podvol 80", "rvol abcd1234 80"].allSatisfy(self.host.log.commands.contains)
        }
        m.setLinked(false)
        await wait("unlinked") { self.host.log.commands.contains("link 0") && !self.m.linked }
        let single = m.mixerOutputs
        m.adjustMixer(MixerMove(single[1], rows: single, linked: m.linked), to: 13, final: true)
        await wait("one command") { self.host.log.commands.contains("podvol 13") }
        let log = host.log.commands
        XCTAssertEqual(log.filter { $0.hasPrefix("rvol ") }, ["rvol abcd1234 80"])
        XCTAssertEqual(log.filter { $0.hasPrefix("speaker ") }, ["speaker 58"])
        XCTAssertFalse(log.contains("off") || log.contains { $0.hasPrefix("targets ") })
        XCTAssertTrue(m.playOnMac && m.on)
    }

    func testMixerPresentsOnlyOneStripPerRouteAndNoCheckNeeded() async throws {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "abcdefab", "name": "Room", "on": true]]
        host.fields["receivers"] = [[String: Any]]()
        m.greet()
        m.choose(.here)
        m.panel(UUID(), visible: true)
        await wait("three outputs") { self.m.mixerOutputs.count == 3 && self.m.targets?.both == true }
        XCTAssertEqual(m.mixerOutputs.map(\.id), ["speaker", "podvol", "monitor"])
        XCTAssertFalse(m.on); XCTAssertFalse(m.playOnMac)
        m.changeMixer("monitor", to: 27)
        XCTAssertTrue(m.playOnMac)
        XCTAssertEqual(m.mixerOutputs.last?.level, 27)
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.last))
        XCTAssertEqual(m.mixerOutputs.last?.level, 0)
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.last))
        XCTAssertEqual(m.mixerOutputs.last?.level, 27)
        m.changeMixer("speaker", to: 0)
        await wait("PC off") { self.m.targets?.speaker == false && !self.m.targetsPending }
        XCTAssertEqual(m.mixerOutputs.first?.level, 0)
        XCTAssertTrue(m.targets?.pod == true)
        XCTAssertTrue(m.playOnMac)
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.first))
        await wait("PC on") { self.m.targets?.speaker == true && !self.m.targetsPending }
        XCTAssertEqual(m.mixerOutputs.first?.level, 8)
        XCTAssertFalse(host.log.commands.contains("speaker 0"))
        XCTAssertFalse(host.log.commands.contains("listen"))
        XCTAssertFalse(tap.log.open)
    }

    func testMixerFollowsDiscoveryIncludingIdenticallyNamedReceivers() {
        let a: [String: Any] = ["id": "aabb0011", "name": "Room", "on": true, "volume": 24]
        let b: [String: Any] = ["id": "aabb0012", "name": "Room", "on": false, "volume": 40]
        let host = HostState(["phase": "on", "speakerVolume": 43, "podVolume": 50, "pod": "Kitchen",
            "pods": [["id": "11223344", "name": "Kitchen", "on": true]], "receivers": [a, b],
            "targets": ["pod": true, "speaker": true], "canRoute": true])
        m.pose(on: true, place: .here, face: .off, state: host, live: true)
        XCTAssertEqual(m.mixerOutputs.map(\.level), [43, 50, 24, 0])
        XCTAssertEqual(Set(m.mixerOutputs.map(\.name)).count, 4)
        m.pose(place: .here, face: .off, state: HostState(["speakerVolume": 37, "pods": []]))
        XCTAssertEqual(m.mixerOutputs.map(\.id), ["speaker"])
    }

    func testTargetsOnThisMacDoNotStartOrChangeMuteAndLink() async {
        m.choose(.here)
        XCTAssertEqual(m.targets, OutputTargets())
        m.setTarget(pod: false, on: false)
        await wait("只选 HomePod") { m.targets == OutputTargets(speaker: false) && !m.targetsPending }
        XCTAssertTrue(m.linked); XCTAssertFalse(m.linkActive)
        XCTAssertFalse(m.on); XCTAssertFalse(m.mac.sync.wanted)
        XCTAssertEqual(m.state.speakerVolume, 20); XCTAssertEqual(m.state.podVolume, 30)
        m.setTarget(pod: true, on: false)
        await wait("全不选") { m.targets == OutputTargets(speaker: false, pod: false) }
        m.setTarget(pod: false, on: true)
        await wait("电脑") { m.targets == OutputTargets(pod: false) }
        m.setTarget(pod: true, on: true)
        await wait("原有联动仍在") { m.linkActive }
    }

    func testRemoteDevicesAppearBeforePlaybackAndStayScopedToTheHost() async {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["outputs"] = [["id": "out", "name": "USB", "on": true]]
        host.fields["pods"] = [["id": "a", "name": "A", "on": true],
                               ["id": "b", "name": "B", "on": false]]
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        await wait("不启动声音即可看到电脑音箱和 HomePod") {
            m.state.outputs?.first?.id == "out" && m.state.pods?.count == 2
        }
        XCTAssertEqual(m.speakerName(pod: true), "A")
        m.send("pod b"); m.refresh()
        XCTAssertEqual(m.speakerName(pod: true), "B")
        XCTAssertFalse(m.on); XCTAssertFalse(tap.log.open)
        XCTAssertTrue(host.log.commands.isEmpty); XCTAssertEqual(host.log.packets, 0)
        m.panel(panel, visible: false)
        XCTAssertNil(m.state.outputs); XCTAssertNil(m.state.pods)
        m.choose(.here)
        XCTAssertFalse(m.state.outputs?.contains { $0.id == "out" } == true)
        XCTAssertEqual(m.state.pods, [])
    }

    func testRemoteDevicesWaitForAccessEvenWhenTargetsAreAbsent() async {
        host.manner = .asks
        host.fields["pods"] = [["id": "p", "name": "P", "on": true]]
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        await wait("等待电脑允许") { m.targetCode != nil }
        XCTAssertNil(m.state.pods)
        host.allow()
        await wait("旧主机未报告开关也能列出音箱") { m.state.pods?.first?.id == "p" }
        XCTAssertNil(m.targets); XCTAssertFalse(tap.log.open)
        m.panel(panel, visible: false)
    }

    func testMixerContinuesFromDiscoveryToLinkedPlaybackAndResume() async throws {
        host.fields["host"] = ["id": "a", "name": "Desk"]
        host.fields["layoutEpoch"] = String(repeating: "a", count: 32)
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.fields["linked"] = false
        host.selectSpeaker(false)
        let panel = UUID()
        m.greet()
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("discovered") { m.targets?.both == true && m.showsMacOutput }
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.first { $0.id == "speaker" }))
        await wait("only the primary wireless speaker") { m.targets == OutputTargets(speaker: false) && !m.targetsPending }
        XCTAssertFalse(tap.log.open)
        host.cut()
        await wait("stale targets cleared") { m.targets == nil }
        await wait("current selection restored") { m.targets == OutputTargets(speaker: false) && m.showsMacOutput }
        XCTAssertEqual(host.log.commands, ["targets 0 1"])
        m.toggleMixer(try XCTUnwrap(m.mixerOutputs.first { $0.id == "speaker" }))
        await wait("both primary speakers") { m.targets?.both == true && !m.targetsPending }
        m.changeMixer("monitor", to: 25)
        XCTAssertFalse(tap.log.open)
        m.startMixer()
        await wait("three outputs confirmed") { m.localMonitor?.on == true && m.mixerOutputs.map(\.level) == [8, 30, 25] }
        m.setLinked(true)
        await wait("linked") { host.log.commands.contains("link 1") && m.linked }
        let group = m.mixerOutputs
        m.adjustMixer(MixerMove(try XCTUnwrap(group.first), rows: group, linked: m.linked), to: 11, final: true)
        await wait("relative levels") { m.mixerOutputs.map(\.level) == [11, 33, 28] }
        m.setLinked(false)
        await wait("unlinked") { host.log.commands.contains("link 0") && !m.linked }
        let rows = m.mixerOutputs
        m.adjustMixer(MixerMove(try XCTUnwrap(rows.first), rows: rows, linked: m.linked), to: 10, final: true)
        await wait("single level confirmed") { host.log.commands.contains("speaker 10") && m.mixerOutputs.map(\.level) == [10, 33, 28] }
        m.stop()
        await wait("stop") { !m.on && !m.mac.sync.receiving && !tap.log.open }
        host.selectSpeaker(false)
        await wait("idle preview") { m.mixerOutputs.contains { $0.id == "monitor" && $0.level == 28 } }
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 1)
        XCTAssertFalse(m.playOnMac)
        let packets = host.log.packets
        m.startMixer()
        await wait("confirmed restart") {
            m.localMonitor?.on == true && m.mixerOutputs.map(\.level) == [10, 33, 28] && host.log.packets > packets
        }
        XCTAssertEqual(host.log.commands.filter { $0 == "listen" }.count, 2)
        m.stop()
        await wait("final stop") { !m.on && !m.mac.sync.receiving && !tap.log.open }
    }

    func testPanelDoesNotSendControlsOrJoinAReplacementWithTheSameName() async throws {
        let other = FakeHost()
        try other.start()
        defer { other.stop() }
        host.fields["targets"] = ["speaker": true, "pod": false]
        other.fields["targets"] = ["speaker": false, "pod": true]
        let panel = UUID()
        let known = finder.hosts[0]
        let replacement = HostFinder.Host(name: known.name, endpoint: other.endpoint, key: "b", version: 2)
        m.greet()
        m.choose(.host(known.id))
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("original ready") { m.targets == OutputTargets(pod: false) }
        finder2.onFound([])
        finder2.onFound([replacement])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(m.canJoin)
        XCTAssertNotEqual(m.target?.key, "b")
        XCTAssertEqual(other.log.open, 0)
        m.setReceiver(true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(m.asSpeaker)
        XCTAssertEqual(other.log.open, 0)
        guard !m.asSpeaker else { return }
        let renamed = HostFinder.Host(name: "Desk", endpoint: host.endpoint, key: known.id, version: 2)
        finder2.onFound([replacement, renamed])
        await wait("original host returns after rename") { m.target?.name == "Desk" && m.targets == OutputTargets(pod: false) }
        XCTAssertTrue(m.canJoin)
        XCTAssertEqual(other.log.open, 0)
    }

    func testNewComputerRequiresCurrentUnambiguousSelection() async throws {
        let known = finder.hosts[0]
        m.greet()
        m.choose(.host(known.id))
        m.mac.quit()
        make()
        m.begin()
        let panel = UUID()
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        func candidate(_ key: String?) -> HostFinder.Host {
            HostFinder.Host(name: known.name, endpoint: host.endpoint, key: key, version: 2)
        }
        finder2.onFound([candidate(nil)])
        XCTAssertNil(m.replacementComputer)
        XCTAssertFalse(m.canJoin)
        finder2.onFound([candidate("b")])
        let stale = try XCTUnwrap(m.replacementComputer)
        finder2.onFound([stale, candidate("c")])
        XCTAssertNil(m.replacementComputer)
        m.selectReplacement(stale)
        finder2.onFound([candidate("c")])
        m.selectReplacement(stale)
        XCTAssertEqual(box.string(forKey: "host"), known.id)
        XCTAssertEqual(host.log.open, 0)
        host.fields["targets"] = ["speaker": true, "pod": false]
        host.fields["host"] = ["id": "c", "name": known.name]
        m.selectReplacement(try XCTUnwrap(m.replacementComputer))
        await wait("new control connection") { m.targets == OutputTargets(pod: false) }
        XCTAssertEqual(m.place, .host("c"))
        XCTAssertEqual(box.string(forKey: "host"), "c")
        XCTAssertFalse(m.on)
        XCTAssertEqual(tap.log.begins, 0)
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.greetings.first?.hasPrefix("OSCSYNC 2 0 ") == true)
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    // The service record can outlive the listener during a computer restart.
    // Do not send a second discovery event when the listener comes back.
    private func showBeforeListener(_ panel: UUID) async throws -> UInt16 {
        let port = host.port
        host.stop()
        try await Task.sleep(for: .milliseconds(100))
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.selectSpeaker(false)
        m.greet(); m.choose(.host("a"))
        m.panel(panel, visible: true)
        try await Task.sleep(for: .milliseconds(500))
        m.refresh()
        XCTAssertEqual(m.target?.key, "a")
        XCTAssertEqual(host.log.open, 0)
        XCTAssertNil(m.targets)
        return port
    }

    private func openDuplicatePanel() async -> HostFinder.Host {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.selectSpeaker(false)
        m.greet()
        m.choose(.host("a"))
        m.panel(UUID(), visible: true)
        await wait("verified panel") { m.targets?.both == true && m.showsMacOutput }
        return finder.hosts[0]
    }

    func testPanelDuplicateKeepsTheVerifiedComputer() async throws {
        let stale = FakeHost()
        try stale.start()
        defer { stale.stop() }
        stale.fields["host"] = ["id": "b"]
        let current = await openDuplicatePanel()
        let duplicate = HostFinder.Host(name: "Other", endpoint: stale.endpoint, key: "a", version: 2)
        let rows = m.mixerOutputs
        for _ in 0..<3 {
            finder2.onFound([current, duplicate])
            try await Task.sleep(for: .milliseconds(120))
        }
        XCTAssertTrue(m.hosts == [current])
        XCTAssertEqual(m.mixerOutputs.map(\.id), rows.map(\.id))
        XCTAssertFalse(m.wrongComputer)
        XCTAssertEqual(host.log.open, 1)
        XCTAssertEqual(stale.log.open, 0)
        XCTAssertTrue(stale.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelDuplicateStartsOnThePreviewedComputer() async throws {
        let stale = FakeHost()
        try stale.start()
        defer { stale.stop() }
        stale.fields["host"] = ["id": "b"]
        let current = await openDuplicatePanel()
        let duplicate = HostFinder.Host(name: "Other", endpoint: stale.endpoint, key: "a", version: 2)
        finder.hosts = [duplicate, current]
        m.startMixer()
        await wait("source contacted one service") { self.host.log.packets > 0 || stale.log.open > 0 }
        XCTAssertEqual(stale.log.open, 0)
        XCTAssertEqual(stale.log.packets, 0)
        XCTAssertGreaterThan(host.log.packets, 0)
        XCTAssertTrue(m.live)
        m.stop()
    }

    func testPanelDuplicateTriesAnotherPathAfterRefusal() async throws {
        let dead = FakeHost()
        try dead.start()
        let stale = HostFinder.Host(name: "Earlier", endpoint: dead.endpoint, key: "a", version: 2)
        dead.stop()
        let current = finder.hosts[0]
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.selectSpeaker(false)
        finder2.onFound([])
        finder2.onFound([stale, current])
        m.greet()
        m.choose(.host("a"))
        m.panel(UUID(), visible: true)
        await wait("first path refused before greeting") { self.m.computerRecovery == .retrying }
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        await wait("use the other path without a new discovery event") {
            self.m.targets?.both == true && self.m.target == current
        }
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelDuplicatePreservesPendingSelection() async throws {
        let other = FakeHost()
        try other.start()
        defer { other.stop() }
        other.fields["host"] = ["id": "a"]
        host.slow = 0.32
        let current = await openDuplicatePanel()
        m.setTarget(pod: false, on: false)
        await wait("waiting for selection") { m.targetsPending && host.log.commands.count == 1 }
        let duplicate = HostFinder.Host(name: "Other", endpoint: other.endpoint, key: "a", version: 2)
        for _ in 0..<5 {
            finder2.onFound([duplicate, current])
            finder2.onFound([current, duplicate])
        }
        await wait("only wireless confirmed") { !m.targetsPending && m.targets == OutputTargets(speaker: false) }
        XCTAssertEqual(host.log.commands, ["targets 0 1"])
        XCTAssertEqual(host.log.open, 1)
        XCTAssertEqual(other.log.open, 0)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelDuplicateDoesNotRepeatAccessRequest() async throws {
        let other = FakeHost(.asks)
        try other.start()
        defer { other.stop() }
        let panel = openAskingHost()
        defer { m.panel(panel, visible: false) }
        await wait("approval requested once") { m.targetCode != nil }
        let duplicate = HostFinder.Host(name: "Other", endpoint: other.endpoint, key: "a", version: 2)
        finder2.onFound([finder.hosts[0], duplicate])
        XCTAssertNotNil(m.targetCode)
        finder2.onFound([duplicate])
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertNil(m.targetCode)
        XCTAssertEqual(m.computerRecovery, .manual)
        XCTAssertFalse(m.canJoin)
        XCTAssertEqual(other.log.open, 0)
        m.searchComputers()
        await wait("explicit retry") { other.log.greetings.count == 1 && m.targetCode != nil }
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(other.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelDuplicateDoesNotBypassRefusal() async throws {
        let other = FakeHost(.asks)
        try other.start()
        defer { other.stop() }
        let panel = openAskingHost()
        defer { m.panel(panel, visible: false) }
        await wait("admission pending") { m.targetCode != nil }
        host.bye("not_allowed", "", code: "expired")
        await wait("refused") { self.m.face.first == .askAgain }
        finder2.onFound([.init(name: "Other", endpoint: other.endpoint, key: "a", version: 2)])
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertEqual(m.face.first, .askAgain)
        XCTAssertFalse(m.canJoin)
        XCTAssertEqual(other.log.open, 0)
        m.act(.askAgain)
        await wait("one manual request") { other.log.greetings.count == 1 && m.targetCode != nil }
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelDuplicateAfterDisconnectChecksIdentity() async throws {
        let other = FakeHost()
        try other.start()
        defer { other.stop() }
        other.fields["host"] = ["id": "b"]
        other.fields["targets"] = ["speaker": true, "pod": true]
        let current = await openDuplicatePanel()
        finder2.onFound([current, .init(name: current.name, endpoint: other.endpoint, key: "a", version: 2)])
        host.cut()
        await wait("changed computer rejected") { m.wrongComputer }
        m.startMixer()
        m.setReceiver(true)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertFalse(m.canJoin)
        XCTAssertEqual(other.log.open, 1)
        XCTAssertTrue(other.log.commands.isEmpty)
        XCTAssertEqual(other.log.packets, 0)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelDuplicateFallsBackWithoutReplayingCommands() async throws {
        let other = FakeHost()
        try other.start()
        defer { other.stop() }
        other.fields["host"] = ["id": "a"]
        other.fields["targets"] = ["speaker": true, "pod": false]
        other.selectSpeaker(false)
        let current = await openDuplicatePanel()
        m.setTarget(pod: false, on: false)
        await wait("wireless only") { m.targets == OutputTargets(speaker: false) }
        let backup = HostFinder.Host(name: "Other", endpoint: other.endpoint, key: "a", version: 2)
        finder2.onFound([current, backup])
        host.cut()
        await wait("switched path") { m.target == backup && m.targets == OutputTargets(pod: false) }
        finder2.onFound([backup, current])
        XCTAssertTrue(m.target == backup)
        XCTAssertEqual(host.log.commands, ["targets 0 1"])
        XCTAssertTrue(other.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
        finder.hosts = [current, backup]
        m.startMixer()
        await wait("source follows the checked route") { other.log.packets > 0 && m.live }
        XCTAssertEqual(host.log.packets, 0)
        XCTAssertTrue(other.log.commands.isEmpty)
        m.stop()
        await wait("capture stopped") { !tap.log.open }
    }

    func testPanelFindsSpeakersWhenAdvertisedComputerStartsLate() async throws {
        let panel = UUID()
        defer { m.panel(panel, visible: false) }
        let port = try await showBeforeListener(panel)
        XCTAssertTrue(m.canSearchComputers)
        XCTAssertFalse(m.canJoin)
        XCTAssertTrue(m.mixerOutputs.isEmpty, "No playable placeholder while the computer is unreachable")
        XCTAssertEqual(m.face.mood, .seek)
        try host.start(port: port)
        await wait("discover without closing the panel") {
            self.m.targets == OutputTargets() && self.m.speakerShortcut?.key == "a"
        }
        XCTAssertEqual(Set(m.mixerOutputs.map(\.id)), ["speaker", "podvol", "monitor", "abcd1234"])
        XCTAssertFalse(m.canSearchComputers)
        XCTAssertTrue(m.canJoin)
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.greetings.first?.hasPrefix("OSCSYNC 2 0 ") == true)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertTrue(host.log.pcm.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
        XCTAssertFalse(m.on)
    }

    func testPanelLateComputerMustMatchBeforeExposingAnyRows() async throws {
        let panel = UUID()
        defer { m.panel(panel, visible: false) }
        let port = try await showBeforeListener(panel)
        host.fields["host"] = ["id": "b", "name": finder.hosts[0].name]
        try host.start(port: port)
        await wait("mismatched identity") { self.m.wrongComputer }
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertNil(m.targets)
        XCTAssertNil(m.speakerShortcut)
        XCTAssertNil(m.state.pods)
        XCTAssertFalse(m.canJoin)
        try await Task.sleep(for: .milliseconds(1600))
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelLateComputerManualRefreshDoesNotStartOrDuplicate() async throws {
        let panel = UUID()
        defer { m.panel(panel, visible: false) }
        let port = try await showBeforeListener(panel)
        XCTAssertEqual(m.computerRecovery, .retrying)
        m.startMixer(); m.start(); m.setReceiver(true)
        XCTAssertFalse(m.on)
        XCTAssertFalse(m.asSpeaker)
        try host.start(port: port)
        let scans = finder2.starts
        m.searchComputers(); m.searchComputers()
        XCTAssertEqual(finder2.starts, scans + 1)
        await wait("manual refresh") { self.m.targets?.both == true }
        XCTAssertNil(m.computerRecovery)
        XCTAssertFalse(m.searchingComputers)
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelLateComputerStopsWhenLastPanelCloses() async throws {
        let panel = UUID(), second = UUID()
        let port = try await showBeforeListener(panel)
        m.panel(second, visible: true)
        m.panel(panel, visible: false)
        XCTAssertEqual(m.computerRecovery, .retrying)
        m.panel(second, visible: false)
        XCTAssertNil(m.computerRecovery)
        try host.start(port: port)
        try await Task.sleep(for: .milliseconds(1600))
        m.refresh()
        XCTAssertEqual(host.log.open, 0)
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("reopen") { self.m.targets?.both == true }
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testPanelLateComputerStopsAtUnansweredGreeting() async throws {
        let panel = UUID()
        defer { m.panel(panel, visible: false) }
        let port = try await showBeforeListener(panel)
        host.manner = .hangsUp
        try host.start(port: port)
        await wait("no response to greeting") { self.host.log.greetings.count == 1 && self.m.computerRecovery == .manual }
        try await Task.sleep(for: .milliseconds(2600))
        m.refresh()
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertNil(m.speakerShortcut)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertTrue(m.canSearchComputers)
        XCTAssertTrue(host.log.commands.isEmpty)
    }

    func testPanelRecoversAfterTransportLossWithoutReplayingSelection() async {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.selectSpeaker(false)
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("remote devices") { m.targets == OutputTargets() && m.showsMacOutput }
        host.cut()
        await wait("forget stale speaker list") { m.targets == nil && !m.showsMacOutput }
        host.reportPodBeforeAck()
        await wait("recover without closing panel") { m.targets == OutputTargets(speaker: false) && m.showsMacOutput }
        XCTAssertEqual(host.log.open, 2)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertTrue(host.log.greetings.allSatisfy { $0.hasPrefix("OSCSYNC 2 0 ") })
        XCTAssertFalse(tap.log.open)
        XCTAssertFalse(m.on)
    }

    private func openAskingHost(hold: String? = nil) -> UUID {
        host.manner = .asks
        host.hold = hold
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.selectSpeaker(false)
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        return panel
    }

    func testPanelAccessDelayedFirstReplyCannotStartAnotherConnection() async {
        host.manner = .deafAtFirst(0.9)
        host.fields["targets"] = ["speaker": true, "pod": false]
        let panel = UUID()
        m.greet(); m.choose(.host("a")); m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("hello sent, no reply") { host.log.greetings.count == 1 && m.face.mood == .drift }
        XCTAssertFalse(m.canJoin)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        m.startMixer(); m.start(); m.setReceiver(true)
        await wait("delayed reply") { m.targets?.speaker == true && m.canJoin }
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.on)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelAccessDoesNotStartOrJoinWhileWaiting() async throws {
        let panel = openAskingHost()
        defer { m.panel(panel, visible: false) }
        await wait("waiting for access") { m.targetCode != nil }
        XCTAssertEqual(m.face.mood, .knock)
        XCTAssertEqual(m.face.code, m.targetCode)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertFalse(m.canJoin)
        XCTAssertFalse(m.canSearchComputers)
        m.startMixer(); m.start(); m.setReceiver(true)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(m.on)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelAccessLockedUntilRosterArrives() async throws {
        let panel = openAskingHost(hold: "locked")
        defer { m.panel(panel, visible: false) }
        await wait("preview greeting") { host.log.greetings.count == 1 }
        try await Task.sleep(for: .milliseconds(250))
        m.refresh()
        let expected = Face.of(.waiting(say: "", code: nil, why: .locked), host: finder.hosts[0].name, on: false)
        XCTAssertEqual(m.face.title, expected.title)
        XCTAssertNil(m.targetCode)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertFalse(m.canJoin)
        host.allow()
        await wait("roster on the original connection") { m.targets?.both == true && m.canJoin }
        XCTAssertEqual(Set(m.mixerOutputs.map(\.id)), ["speaker", "podvol", "monitor", "abcd1234"])
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertTrue(host.log.greetings.allSatisfy { $0.hasPrefix("OSCSYNC 2 0 ") })
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.on)
        XCTAssertFalse(m.asSpeaker)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelAccessExpiredRequiresExplicitPreviewOnlyRetry() async throws {
        let panel = openAskingHost()
        defer { m.panel(panel, visible: false) }
        await wait("waiting for access") { m.targetCode != nil }
        host.bye("not_allowed", "", code: "expired")
        await wait("clear code") { m.targetCode == nil }
        try await Task.sleep(for: .milliseconds(1550))
        m.refresh()
        XCTAssertEqual(host.log.greetings.count, 1)
        XCTAssertEqual(m.face.first, .askAgain)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertFalse(m.canJoin)
        m.act(.askAgain); m.act(.askAgain)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(host.log.greetings.count, 2)
        XCTAssertTrue(host.log.greetings.allSatisfy { $0.hasPrefix("OSCSYNC 2 0 ") })
        XCTAssertNotNil(m.targetCode)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
        XCTAssertFalse(m.on)
    }

    func testPanelAccessLocalFallbackLastsUntilBothPanelsClose() async throws {
        let panel = openAskingHost(hold: "full_screen"), second = UUID()
        m.panel(second, visible: true)
        await wait("full screen without a code") { m.face.mood == .knock }
        XCTAssertEqual(m.face.first, .only)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        m.act(.only)
        m.panel(panel, visible: false)
        host.allow()
        try await Task.sleep(for: .milliseconds(650))
        m.refresh()
        XCTAssertTrue(m.local)
        XCTAssertFalse(m.on)
        XCTAssertNil(m.speakerShortcut)
        XCTAssertFalse(m.mixerOutputs.contains { $0.id == "abcd1234" })
        XCTAssertEqual(host.log.greetings.count, 1)
        m.panel(second, visible: false)
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("reopen preview") { !m.local && m.speakerShortcut != nil }
        XCTAssertEqual(host.log.greetings.count, 2)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelAccessRevokedClearsRosterAndIgnoresStaleActions() async throws {
        let panel = openAskingHost(hold: "queue")
        defer { m.panel(panel, visible: false) }
        await wait("busy without code") { m.face.mood == .knock }
        host.allow()
        await wait("admitted") { m.speakerShortcut != nil }
        let shortcut = try XCTUnwrap(m.speakerShortcut)
        host.bye("not_allowed", "", code: "closed")
        await wait("access withdrawn") { m.face.first == .askAgain }
        XCTAssertNil(m.targets)
        XCTAssertNil(m.speakerShortcut)
        XCTAssertTrue(m.mixerOutputs.isEmpty)
        XCTAssertFalse(m.canJoin)
        m.joinPlayingComputer(shortcut); m.startMixer(); m.setReceiver(true)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(host.log.greetings.count, 1)
        m.act(.askAgain)
        await wait("refresh only") { m.speakerShortcut != nil }
        m.act(.askAgain)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.log.greetings.count, 2)
        XCTAssertTrue(host.log.greetings.allSatisfy { $0.hasPrefix("OSCSYNC 2 0 ") })
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(m.on)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testPanelNeverRetriesAnUnansweredAccessRequest() async {
        host.manner = .asks
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        defer { m.panel(panel, visible: false) }
        await wait("access request") { m.targetCode != nil }
        host.cut()
        await wait("clear access code") { m.targetCode == nil }
        try? await Task.sleep(for: .milliseconds(1600))
        m.refresh()
        XCTAssertEqual(host.log.open, 1)
        XCTAssertNil(m.targets)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(tap.log.open)
    }

    func testPanelRespectsHostGoodbyeAndClosingDuringRetry() async {
        host.fields["targets"] = ["speaker": true, "pod": false]
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        await wait("remote connected") { m.targets != nil }
        host.bye("signed_out", "")
        await wait("signed out") { m.targets == nil }
        try? await Task.sleep(for: .milliseconds(1600))
        m.refresh()
        XCTAssertEqual(host.log.open, 1)
        m.panel(panel, visible: false)
        m.panel(panel, visible: true)
        await wait("manual reopen") { m.targets != nil }
        host.cut()
        await wait("network lost") { m.targets == nil }
        m.panel(panel, visible: false)
        try? await Task.sleep(for: .milliseconds(1600))
        m.refresh()
        XCTAssertEqual(host.log.open, 2)
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(tap.log.open)
    }

    private func openSharedPreview(_ first: OutputTargets) async -> HostKeeper {
        host.fields["phase"] = "off"
        host.fields["targets"] = first.fields
        host.fields["pods"] = [["id": "p", "name": "Room", "on": true]]
        host.fields["layoutEpoch"] = String(repeating: "a", count: 32)
        host.selectSpeaker(false)
        m.greet(); m.choose(.host("a")); m.panel(UUID(), visible: true)
        let second = FakeFinder()
        second.hosts = finder.hosts
        let remote = HostKeeper(rate: 0, name: "Remote", id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                                finder: second, path: FakePath())
        remote.start()
        await wait("both controls ready") {
            remote.snapshot.online && self.m.targets == first && self.m.mixerOutputs.count == 4
        }
        return remote
    }

    private func pickOnSecondControl(_ remote: HostKeeper, _ pair: OutputTargets) async {
        remote.send(pair.command)
        await wait("both controls show the new selection") {
            let echoed = remote.snapshot.state?.targets
            return self.m.targets == pair && !self.m.targetsPending &&
                echoed?.speaker == pair.speaker && echoed?.pod == pair.pod
        }
    }

    private func playSharedPreview(_ first: OutputTargets, _ current: OutputTargets) async {
        let remote = await openSharedPreview(first)
        defer { remote.stop() }
        await pickOnSecondControl(remote, current)
        XCTAssertEqual(Array(m.mixerOutputs.prefix(2).map(\.level)), [current.speaker ? 8 : 0, current.pod ? 30 : 0])
        XCTAssertEqual(tap.log.begins, 0)
        host.fields["phase"] = "on"
        m.startMixer()
        await wait("source actually sent data") { self.m.live && self.host.log.packets > 0 }
        XCTAssertEqual(m.state.targets?.speaker, current.speaker)
        XCTAssertEqual(m.state.targets?.pod, current.pod)
        XCTAssertEqual(host.log.commands.filter { $0.hasPrefix("targets ") }, [current.command])
    }

    func testSharedPreviewComputerOnlyStaysComputerOnly() async {
        await playSharedPreview(OutputTargets(speaker: false), OutputTargets(pod: false))
    }

    func testSharedPreviewPodOnlyStaysPodOnly() async {
        await playSharedPreview(OutputTargets(pod: false), OutputTargets(speaker: false))
    }

    func testSharedPreviewBothStaySelected() async {
        await playSharedPreview(OutputTargets(speaker: false), OutputTargets())
    }

    func testSharedPreviewExtraOnlyDoesNotTurnPrimaryBackOn() async {
        let remote = await openSharedPreview(OutputTargets(pod: false))
        defer { remote.stop() }
        m.changeMixer("abcd1234", to: 23)
        await pickOnSecondControl(remote, OutputTargets(speaker: false, pod: false))
        XCTAssertEqual(m.mixerOutputs.map(\.level), [0, 0, 0, 23])
        host.fields["phase"] = "on"
        m.startMixer()
        await wait("only extra confirmed") {
            self.m.live && self.m.otherSpeakers.first?.on == true && self.m.state.pendingReceiver == nil
        }
        XCTAssertEqual(host.log.commands, ["targets 0 0", "rvol abcd1234 23", "receiver abcd1234 1"])
        XCTAssertEqual(m.state.targets?.speaker, false)
        XCTAssertEqual(m.state.targets?.pod, false)
    }

    func testSharedPreviewOverlappingControlsUseLastHostReport() async {
        host.slow = 0.18
        let remote = await openSharedPreview(OutputTargets())
        defer { remote.stop() }
        m.setTarget(pod: false, on: false)
        await wait("first command pending") {
            self.m.targetsPending && self.host.log.commands == ["targets 0 1"]
        }
        m.startMixer()
        XCTAssertFalse(m.on)
        await pickOnSecondControl(remote, OutputTargets(pod: false))
        XCTAssertEqual(tap.log.begins, 0)
        host.fields["phase"] = "on"
        m.startMixer()
        await wait("sender started") { self.m.live && self.host.log.packets > 0 }
        XCTAssertEqual(m.state.targets?.speaker, true)
        XCTAssertEqual(m.state.targets?.pod, false)
        XCTAssertEqual(host.log.commands, ["targets 0 1", "targets 1 0"])
    }

    func testSharedPreviewRechecksGreetingBeforeSending() async {
        let remote = await openSharedPreview(OutputTargets(pod: false))
        defer { remote.stop() }
        await pickOnSecondControl(remote, OutputTargets(speaker: false))
        host.fields["phase"] = "on"
        host.resetOutputsOnNextSource(delay: 0.32)
        m.startMixer()
        await wait("restore current exclusion after host reset") { self.host.log.commands.count == 2 }
        XCTAssertEqual(host.log.commands, ["targets 0 1", "targets 0 1"])
        XCTAssertFalse(tap.log.open)
        XCTAssertEqual(host.log.packets, 0)
        await wait("source confirmed") { self.m.live && self.host.log.packets > 0 }
        XCTAssertEqual(host.log.beforeConfirmation, 0)
        XCTAssertEqual(m.state.targets?.speaker, false)
    }

    func testSharedPreviewUnappliedSelectionBlocksAudio() async {
        let remote = await openSharedPreview(OutputTargets(pod: false))
        defer { remote.stop() }
        await pickOnSecondControl(remote, OutputTargets(speaker: false))
        host.ignoreTargets = true
        host.resetOutputsOnNextSource(delay: 0)
        m.startMixer()
        await wait("failed to restore after host reset") { self.host.log.commands.count == 2 && !self.m.on }
        XCTAssertEqual(host.log.commands, ["targets 0 1", "targets 0 1"])
        XCTAssertEqual(host.log.packets, 0)
        XCTAssertEqual(tap.log.begins, 0)
    }

    func testSharedPreviewLiveBothSurviveReconnect() async {
        let remote = await openSharedPreview(OutputTargets(speaker: false))
        defer { remote.stop() }
        host.fields["phase"] = "on"
        m.startMixer()
        await wait("first stream") { self.m.live && self.host.log.packets > 0 }
        await pickOnSecondControl(remote, OutputTargets())
        await wait("sender sees both routes") {
            self.m.state.targets?.speaker == true && self.m.state.targets?.pod == true
        }
        let previous = host.log.packets
        host.cut()
        await wait("second source connection sends audio") {
            self.host.log.greetings.filter { $0.hasPrefix("OSCSYNC 2 48000 ") }.count == 2 &&
                self.m.live && self.host.log.packets > previous + 5
        }
        XCTAssertEqual(m.source.selectedOutputs, OutputTargets())
        XCTAssertEqual(host.log.commands, ["targets 1 1"])
        XCTAssertEqual(tap.log.begins, 1)
    }

    func testSharedPreviewAnotherControlChangesStoppedMix() async {
        let remote = await openSharedPreview(OutputTargets(speaker: false))
        defer { remote.stop() }
        host.fields["phase"] = "on"
        m.startMixer()
        await wait("first stream") { self.m.live && self.host.log.packets > 0 }
        m.stop()
        await wait("stopped") { !self.m.on && !self.tap.log.open }
        await pickOnSecondControl(remote, OutputTargets(pod: false))
        m.startMixer()
        await wait("replay") { self.m.live && self.tap.log.begins == 2 }
        XCTAssertEqual(m.state.targets?.speaker, true)
        XCTAssertEqual(m.state.targets?.pod, false)
        XCTAssertEqual(host.log.commands, ["targets 1 0"])
    }

    func testTargetsRemoteBeforeStartAndDuringPlaybackWaitForAcknowledgement() async {
        host.fields["targets"] = ["speaker": true, "pod": true]
        host.fields["err"] = 0.1
        host.slow = 0.12
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        m.panel(panel, visible: true)
        await wait("只遥控也能选择") { m.targets == OutputTargets() }
        XCTAssertTrue(host.log.greetings.first?.hasPrefix("OSCSYNC 2 0 ") == true)
        m.setTarget(pod: false, on: false)
        XCTAssertTrue(m.targetsPending)
        XCTAssertEqual(m.targets, OutputTargets(), "回执前不提前打勾")
        m.start(); XCTAssertFalse(m.on)
        await wait("已选 HomePod") { !m.targetsPending && m.targets == OutputTargets(speaker: false) }
        XCTAssertFalse(tap.log.open)
        m.start()
        await wait("带选择开始") { m.live && m.face.title == "HomePod only" }
        XCTAssertFalse(m.linkActive); XCTAssertNotEqual(m.face.mood, .lock)
        m.setTarget(pod: true, on: false)
        await wait("全不选仍连接") { m.live && m.face.title == "Both primary speakers are off" }
        m.setTarget(pod: false, on: true)
        await wait("切到电脑") { m.live && m.face.title == "Computer speaker only" }
        XCTAssertEqual(host.log.commands, ["targets 0 1", "targets 0 0", "targets 1 0"])
        XCTAssertEqual(tap.log.begins, 1)
        XCTAssertEqual(host.log.open, 2)
        m.stop(); m.panel(panel, visible: false)
    }

    func testTargetsPanelSelectionSurvivesHostRestartAtSourceGreeting() async {
        host.fields["targets"] = ["speaker": true, "pod": true]
        m.greet(); m.choose(.host("a")); let panel = UUID()
        m.panel(panel, visible: true)
        await wait("远端支持勾选") { m.targets?.both == true }
        m.setTarget(pod: false, on: false)
        await wait("遥控已确认只选 HomePod") { m.targets == OutputTargets(speaker: false) && !m.targetsPending }
        host.resetOutputsOnNextSource(delay: 0.35)
        m.start()
        await wait("声源连接独立确认") { host.log.commands == ["targets 0 1", "targets 0 1"] }
        XCTAssertEqual(host.log.packets, 0); XCTAssertFalse(tap.log.open)
        await wait("确认后放行") { host.log.pcm.count > 5000 }
        XCTAssertEqual(host.log.beforeConfirmation, 0)
        m.stop(); m.panel(panel, visible: false)
    }

    func testTargetsMalformedOrAbsentNeverSendsToOldHost() async {
        m.greet(); m.choose(.host("a"))
        let panel = UUID()
        for i in 1...2 {
            if i == 2 { host.fields["targets"] = ["speaker": 0, "pod": 1] }
            m.panel(panel, visible: true)
            await wait("遥控连接已到") { host.log.open == i }
            try? await Task.sleep(for: .milliseconds(180))
            XCTAssertNil(m.targets)
            m.setTarget(pod: true, on: false)
            m.panel(panel, visible: false)
        }
        XCTAssertTrue(host.log.commands.isEmpty)
        XCTAssertFalse(tap.log.open)
    }

    func testVolumeSetBeforeConnectingIsSentOnceConnected() async {
        m.send("podvol 12"); XCTAssertEqual(m.state.podVolume, 12); m.start(); await wait("告诉主机") { host.log.commands == ["podvol 12"] }; m.stop(); XCTAssertFalse(m.on); m.start(); await wait("又连上") { host.log.open == 2 && m.on && m.live }; try? await Task.sleep(for: .milliseconds(300)); XCTAssertEqual(host.log.commands, ["podvol 12"], "没动过就不去改主机的")
    }
    func testAdoptsHostVolume() async { host.fields["podVolume"] = 55; m.start(); await wait("跟主机一致") { m.state.podVolume == 55 }; m.stop(); make(); XCTAssertEqual(m.state.podVolume, 55, "下次打开还是上次的") }
    func testMissingHostAndOldHost() async {
        finder.hosts = []; m.start(); await wait("在找") { m.face.mood == .seek }; await wait("说没找到") { m.face == .of(.notFound(host: nil)) }; XCTAssertEqual(m.face.first, .here); XCTAssertEqual(m.face.second, .stop); m.stop(); XCTAssertEqual(m.face.mood, .off); XCTAssertFalse(m.face.whole, "停下就回到平常的样子")
        host.manner = .hangsUp; finder.hosts = [.init(name: "旧电脑", endpoint: host.endpoint, version: 1)]; m.start(); await wait("说主机太旧") { m.face == .of(.hostTooOld(host: "旧电脑")) }; XCTAssertFalse(m.on); m.stop(); XCTAssertFalse(m.face.whole, "点了“先不管”就收起来")
    }
    func testInSyncOnlyWhenHostSaysSo() async {
        host.fields["err"] = NSNull(); m.start(); await wait("在放，还没量到") { m.live && m.face.mood == .drift }; host.fields["err"] = 0.3; await wait("齐了") { m.face.mood == .lock }; XCTAssertEqual(m.face.apart, 0.3); host.fields["err"] = 1.5; try? await Task.sleep(for: .milliseconds(300)); XCTAssertEqual(m.face.mood, .lock, "抖一下不算散"); await wait("连着三秒才算散") { m.face.mood == .drift }
    }
    func testThisMacAsHostSaysWhatIsMissing() async {
        m.mac.sync.patience = 0.3; m.choose(.here); m.start(); await wait("先说在找，不说断了") { m.on && m.face.mood == .seek && !m.face.whole }; await wait("没有 HomePod") { !m.on && m.face.title == "No other speaker found" }; XCTAssertEqual(m.face.first, .tryAgain); XCTAssertEqual(m.face.second, .later); m.stop(); await wait("收起错误") { !m.face.whole }; make(); XCTAssertEqual(m.place, .here, "记住选的是这台 Mac")
        var w = HostSync.World(outputs: { [] }, speaker: { _ in throw HostError("没有音箱", .noSpeaker) }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("x") }); w.barred = { true }; make(world: w); m.start(); await wait("没给本地网络，马上说") { m.face.first == .localNetwork }
    }
    /// 试也没用的，当场说，不试上五分钟
    func testHopelessIsSaidAtOnce() async {
        let pod = [Pod(name: "客厅", host: "127.0.0.1", port: 1)]; make(world: .init(outputs: { [] }, speaker: { _ in throw HostError("没有音箱", .noSpeaker) }, volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in pod }, scan: {}, own: { NoSound() })); m.choose(.here); m.start(); await wait("没有音箱") { !m.on && m.face.title == "This Mac has no speaker" }
    }
    /// 没选“这台 Mac”，手机却正往这儿放：面板要说得出、停得掉；往外传的时候手机接手，不能把它的声音再传出去
    func testGuestIsShownAndCanBeStopped() async {
        let g = NetSource(Greeting(rate: 48000, id: "", name: "客厅手机")); m.mac.sync.play(g); await wait("说这台 Mac 在放") { m.on && m.local && m.placeName == "This Mac" }; m.stop(); await wait("停得掉") { !g.alive && !m.on }
        let h = NetSource(Greeting(rate: 48000, id: "", name: "手机")); m.mac.sync.retryStep = 30; m.start(); await wait("往外传") { host.log.pcm.count > 1000 }; m.mac.sync.play(h); await wait("后来的设备接手") { m.on && m.local && !tap.log.open }; XCTAssertTrue(h.alive)
        m.stop(); await wait("旧结局不吃掉停下") { !h.alive && !m.on && m.face == .off }; XCTAssertNil(m.state.mute)
    }
    /// HomePod 找不到、自己在试：没响过就说在找，不说断了；按再试一次，手机不用断
    func testMissingPodStaysOnTheMainPage() async {
        m.mac.sync.retryStep = 30; m.choose(.here); m.start(); await wait("在找") { m.on && m.face.mood == .seek }; XCTAssertFalse(m.face.whole); XCTAssertNil(m.face.broken); XCTAssertEqual(m.bar(Face.pod, m.face), .busy(m.face.joining)); XCTAssertEqual(m.bar(Face.computer, m.face), .fine); m.stop(); await wait("停止找") { m.face.joining == nil }
        let g = NetSource(Greeting(rate: 48000, id: "", name: "客厅手机")); m.mac.sync.play(g); await wait("手机的也一样") { m.face.mood == .seek }; m.retry(); try? await Task.sleep(for: .milliseconds(300)); XCTAssertTrue(g.alive); XCTAssertTrue(m.on); m.stop()
    }
    /// 往电脑传，电脑说它的 HomePod 掉了：照短码自己说，不拿对方的语言；它不试了，也说得出为什么
    func testHostTroubleInOurWords() async {
        host.fields = ["host": ["id": "a"], "phase": "connecting", "trouble": "homepod_lost", "message": "掉线了", "lang": "zh", "pod": "Living room", "played": true]; m.start(); await wait("说哪个掉了") { m.face.broken == Face.pod }; XCTAssertEqual(m.face.title, "Reconnecting…"); XCTAssertEqual(m.face.note, "“Living room” isn’t responding"); XCTAssertEqual(m.speakerName(pod: true), "Living room")
        host.fields["played"] = false; await wait("没响过，不说断了") { m.face.broken == nil && m.face.title == "“Living room” isn’t responding" }; host.fields["trouble"] = "other"; host.fields["played"] = true; await wait("说不清的，对方的话看不懂就不写") { m.face.title == "Reconnecting…" && m.face.note.isEmpty }; host.fields["lang"] = "en"; host.fields["message"] = "Something else"; await wait("看得懂就写") { m.face.note == "Something else" }; m.retry(); await wait("让电脑再试") { host.log.commands.last == "again" }
        host.fields["trouble"] = "homepod_refused"; try? await Task.sleep(for: .milliseconds(300)); host.bye("failed", "放不下去了"); await wait("它不试了，说得出为什么") { !m.on && m.face.first == .homeApp }; XCTAssertEqual(m.face.title, "“Living room” won’t let the computer play"); m.stop(); XCTAssertEqual(m.face, .off)
    }
    /// 关着的时候两条音箱都在，照那台电脑上次的样子；先把音量调好，连上就告诉它。换一台就是那一台的
    func testRemembersTheOtherComputersSpeakers() async {
        host.fields["speaker"] = "桌面音箱"; host.fields["speakerVolume"] = 33; host.fields["pod"] = "客厅"; m.start(); await wait("连上") { m.live && m.state.speakerVolume == 33 }; m.stop(); make(); m.begin(); finder2.onFound(finder.hosts); await wait("还记得") { m.state.speakerVolume == 33 }; XCTAssertEqual(m.speakerName(pod: false), "桌面音箱"); XCTAssertEqual(m.speakerName(pod: true), "客厅")
        m.send("speaker 12"); XCTAssertEqual(m.state.speakerVolume, 12); m.start(); await wait("连上就告诉它") { host.log.commands == ["speaker 12"] }; m.stop(); m.choose(.host("别的电脑")); XCTAssertNil(m.state.speakerVolume, "没连过的那台，不拿这台的充数"); XCTAssertEqual(m.speakerName(pod: false), "Computer speakers")
    }
    /// 头一次打开：点「好」之前什么都不找，系统的框就不会凭空冒出来。用过的不再说
    func testNothingHappensBeforeHello() {
        box.removePersistentDomain(forName: suite); make(); XCTAssertTrue(m.fresh); m.begin(); XCTAssertEqual(finder2.starts, 0); m.greet(); XCTAssertFalse(m.fresh); XCTAssertEqual(finder2.starts, 1); m.greet(); XCTAssertEqual(finder2.starts, 1); make(); XCTAssertFalse(m.fresh, "看过一次就行"); box.removePersistentDomain(forName: suite); box.set("书房电脑", forKey: "host"); make(); XCTAssertFalse(m.fresh, "以前用过的，更新以后不再从头介绍")
    }
    func testOpenAtLogin() { let on = OSAllocatedUnfairLock(initialState: false); make(login: .init(isOn: { on.withLock { $0 } }, set: { v in on.withLock { $0 = v } })); XCTAssertTrue(m.canOpenAtLogin); XCTAssertFalse(m.atLogin); m.setAtLogin(true); XCTAssertTrue(m.atLogin); on.withLock { $0 = false }; m.lookAtLogin(); XCTAssertFalse(m.atLogin, "在系统设置里关掉的也看得出来"); make(); XCTAssertFalse(m.canOpenAtLogin) }
    func testLanguageSwitchesAtOnceAndIsRemembered() { m.speak(.chinese); XCTAssertEqual(Tongue.code, "zh"); make(); XCTAssertEqual(m.tongue, .chinese); m.speak(.system); XCTAssertEqual(Tongue.code, "en") }
    func testOldSettingStillPicksThatHost() { box.set("书房电脑", forKey: "host"); make(); XCTAssertEqual(m.place, .host("书房电脑")) }
    func testSwitchingPlaceWhilePlaying() async { m.start(); await wait("在传") { host.log.pcm.count > 5000 }; m.choose(.here); await wait("不再传给电脑") { !tap.log.open }; XCTAssertEqual(m.place, .here) }

    func testFirstRunWithoutAComputerUsesThisMac() async {
        finder2.onFound([]); XCTAssertTrue(m.local); XCTAssertEqual(m.placeName, "This Mac")
        m.start(); await wait("本机在找音箱") { m.mac.sync.wanted && m.face.mood == .seek }
        XCTAssertEqual(host.log.open, 0); XCTAssertEqual(m.place, .auto, "还没有放成，别记住")
        finder2.onFound(finder.hosts); XCTAssertTrue(m.local)
        m.choose(.host("a")); await wait("切到远端") { !m.local && m.live && !m.mac.sync.wanted }
        m.stop(); m.choose(.here); m.choose(.host("a"))
        XCTAssertFalse(m.on, "没在放，换地方也不开")
    }

    func testLocalControlsKeepTheirValueWhileTheDeviceIsBusy() async {
        let volume = OSAllocatedUnfairLock(initialState: 20.0)
        let waitForDevice = DispatchSemaphore(value: 0)
        let w = HostSync.World(outputs: {
            [.init(raw: "inside", name: "内置", on: true, builtIn: true),
             .init(raw: "outside", name: "外接", on: false)]
        }, speaker: { _ in throw HostError("") }, volume: { _ in volume.withLock { $0 } }, setVolume: { _, v in
            _ = waitForDevice.wait(timeout: .now() + 2)
            volume.withLock { $0 = v }
        }, pods: { _, _ in [] }, scan: {}, own: { throw HostError("") })
        make(world: w); m.refresh(); XCTAssertNil(m.limit)
        m.start(); await wait("本机正在连") { m.on && m.local && !m.live }
        m.setSpeaker(40); m.setLinked(false); m.refresh()
        XCTAssertEqual(volume.withLock { $0 }, 20)
        XCTAssertEqual(m.state.speakerVolume, 40); XCTAssertFalse(m.linked)
        waitForDevice.signal(); await wait("本机命令落地") { !m.mac.sync.linked && volume.withLock { $0 } == 40 }
        let external = HostSync.Item(raw: "outside", name: "", on: false)
        m.send("output " + external.id)
        await wait("外接有 40 那道线") { m.limit == 40 && m.speakerName(pod: false) == "外接" }
        m.send("pod missing"); await wait("本机命令失败") { m.hint == "There is no such speaker" }
    }

    func testLinkedVolumesKeepTheirDifferenceAndStopTogether() {
        let top = Double(Osc.Feel.limit)
        var group = Together([35, 14], tops: [top, 100])
        group.grab(1); XCTAssertEqual(group.move(1, to: 60), [40, 19])
        group = Together(group.want); group.grab(0)
        XCTAssertEqual(group.move(0, to: 55), [55, 34])
        XCTAssertEqual(group.move(0, to: 10), [10, 0])
        XCTAssertEqual(group.move(0, to: 35), [35, 14])
        m.setSpeaker(35); m.setSpeaker(40); XCTAssertEqual(m.hint, "Stopped at 40. Drag again to go louder")
    }

    func testWhenNoWebPageIsBundledThereIsNoBrokenInvite() {
        XCTAssertFalse(m.mac.web.hasPage)
        m.refresh(); m.invite()
        XCTAssertNil(m.invitation); XCTAssertNil(m.page)
        XCTAssertEqual(m.pageTrouble, "This build has no web remote")
    }

    func testAutoKeepsAConnectionWhenTheHostLeavesDiscovery() async {
        host.manner = .asks
        host.fields["host"] = ["name": "书房电脑", "id": "a"]
        m.start(); await wait("等待同意") { m.face.code != nil }
        finder.hosts = []; finder2.onFound([])
        await wait("发现名单已空") { m.source.keeper.snapshot.hosts.isEmpty }
        host.allow(); await wait("连接仍在") { m.live && m.place == .host("a") }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(m.live); XCTAssertEqual(host.log.open, 1); XCTAssertEqual(m.placeName, "书房电脑")
    }

    func testNoComputerActionPlaysHereWhileSearchingAndAfterGivingUp() async {
        finder.hosts = []
        m.start(); await wait("没找到") { m.face.first == .here }
        m.act(.here); await wait("改放本机") { m.local && m.on && m.mac.sync.wanted }
        m.stop(); await wait("关着") { !m.on }
        m.choose(.host("a")); m.source.giveUpLooking = 0.1
        m.start(); await wait("放弃了") { !m.on && m.face.first == .here }
        XCTAssertEqual(m.face.second, .later)
        m.act(.here); await wait("放弃后还能放本机") { m.local && m.on && m.mac.sync.wanted }
    }

    func testAutoFollowsTheConnectionAndRemembersIt() async throws {
        let dead = FakeHost(); try dead.start()
        let first = HostFinder.Host(name: "甲", endpoint: dead.endpoint, key: "first", version: 2)
        dead.stop(); finder.hosts.insert(first, at: 0); finder2.onFound(finder.hosts)
        host.manner = .asks; m.start()
        await wait("等第二台允许") { m.face.code != nil }
        XCTAssertEqual(m.target?.id, "a"); XCTAssertEqual(m.placeName, "书房电脑")
        XCTAssertTrue(m.face.title.contains(m.placeName)); XCTAssertEqual(m.place, .auto)
        host.allow(); await wait("记住放行的那一台") { m.live && m.place == .host("a") }
        XCTAssertEqual(host.log.open, 1)
        m.stop(); make(); XCTAssertEqual(m.place, .host("a")); XCTAssertEqual(m.placeName, "书房电脑")
    }

    func testChoosingWhileGuestPlaysOnlySetsTheNextPlace() async {
        let g = NetSource(Greeting(rate: 48000, id: "", name: "来访设备"))
        m.mac.sync.play(g); await wait("来访设备在放") { m.local && m.on }
        m.choose(.host("a")); XCTAssertEqual(m.place, .host("a")); XCTAssertTrue(g.alive)
        XCTAssertTrue(m.hint.contains("书房电脑")); XCTAssertTrue(m.hint.contains("Stop"))
        m.mac.sync.turnOff(); await wait("来访设备停了") { !m.on && !m.local }
        XCTAssertEqual(host.log.open, 0); XCTAssertFalse(tap.log.open)
        m.start(); await wait("手动开始才传") { m.live && tap.log.open }
    }

    func testFixedDestinationRemainsAvailableAfterSelectingThisMac() {
        make(fixed: "fixture")
        XCTAssertFalse(m.local); XCTAssertEqual(m.placeName, "The computer")
        m.choose(.here); XCTAssertTrue(m.local); XCTAssertEqual(m.fixedName, "The computer")
        m.choose(.auto); XCTAssertFalse(m.local); XCTAssertFalse(m.on)
        XCTAssertEqual(host.log.open, 0)
    }

    func testSelectingRememberedComputerDismissesGuestFailure() async {
        m.choose(.host("a")); m.mac.sync.patience = 0.1
        let guest = NetSource(Greeting(rate: 48000, id: "", name: "测试"))
        m.mac.sync.play(guest)
        await wait("本机留着来访设备的结局") { !guest.alive && m.local && !m.on && m.face.whole }
        m.choose(.host("a"))
        await wait("回到原来的电脑") { !m.local && m.face == .off }
        XCTAssertEqual(m.placeName, "书房电脑"); XCTAssertEqual(host.log.open, 0)
    }

    func testDeniedCanBeDismissed() {
        finder2.onFound([]); finder2.onStatus(.denied)
        XCTAssertEqual(m.face.first, .localNetwork); XCTAssertEqual(m.face.second, .later)
        m.act(.later); m.refresh(); XCTAssertEqual(m.face, .off)
    }

    func testOldHostKeepsLinkChoiceHereWithoutSendingUnknownCommands() async {
        host.manner = .normal(acks: false); m.setLinked(false); m.start()
        await wait("旧主机") { m.live && m.state.acks == nil }
        XCTAssertFalse(m.linked); XCTAssertNil(m.state.linked)
        m.setLinked(true); XCTAssertTrue(m.linked)
        m.setLinked(false); XCTAssertEqual(m.hint, "Each moves on its own")
        m.send("speaker 15"); await wait("旧主机照样能调") { host.log.commands.last == "speaker 15" }
        m.retry(); await wait("重新连") { host.log.open > 1 && m.live }
        XCTAssertEqual(host.log.commands, ["speaker 15"])
        m.stop(); make(); XCTAssertFalse(m.linked); m.choose(.host("b")); XCTAssertTrue(m.linked)
    }

    func testOfflineChangesAreSentOnceAndStopClearsMute() async {
        host.fields["linked"] = true; host.fields["mute"] = false; host.fields["offset"] = 250
        m.source.keeper.timing.waits = [1]; m.start()
        await wait("连上") { m.live && m.state.linked == true }
        host.cut(); await wait("刚断开") { !m.live && m.face.title == "Reconnecting…" }
        let expected = ["output s", "pod p", "latency 11025", "rear 1", "offset 210", "podvol 31", "speaker 12", "mute 1", "link 0"]
        m.send("podvol 22"); expected.forEach { m.send($0) }
        XCTAssertFalse(m.linked); XCTAssertEqual(m.state.mute, true)
        await wait("按顺序补发") { host.log.commands == expected && m.live && m.state.acks == expected.count }
        XCTAssertFalse(m.linked); XCTAssertEqual(m.state.offset, 210)
        m.stop(); XCTAssertNil(m.state.mute); XCTAssertFalse(m.live)
        m.start(); await wait("再开") { m.live }; XCTAssertEqual(host.log.commands, expected)
    }

    func testBriefFailureAndWakeRestartTheGracePeriod() async {
        var time = 0.0
        make(clock: { time }); m.begin(); finder2.onFound(finder.hosts)
        m.start(); await wait("在传") { m.live }
        host.stop(); await wait("连不上") { if case .notRunning? = m.source.keeper.snapshot.trouble { return true }; return false }
        time = 9; m.refresh(); XCTAssertEqual(m.face.title, "Reconnecting…"); XCTAssertFalse(m.face.whole)
        time = 11; await wait("说出原因") { m.face.whole && m.face.title.contains("isn’t running") }
        events.sleep(); await wait("合盖") { !tap.log.open }; time = 200; events.wake()
        await wait("开盖重新等") { m.face.title == "Reconnecting…" }; time = 209; m.refresh(); XCTAssertFalse(m.face.whole)
        time = 211; await wait("又过了十秒") { m.face.whole }
    }

    func testRetryOpensTheTapInsteadOfRestartingTheHost() async {
        host.fields["pod"] = ""; tap.error = HostError("test")
        m.start(); await wait("抓声音失败") { m.face.first == .tryNow && m.live }
        tap.error = nil; m.retry(); await wait("重抓") { tap.log.open }
        XCTAssertTrue(host.log.commands.isEmpty); XCTAssertEqual(host.log.open, 1)
    }

    func testRefusalAndLinkHintsExpire() async {
        host.fields["linked"] = true; host.refuse = { $0 == "link 0" ? "Unsupported" : nil }
        m.start(); await wait("能调") { m.live }; m.setLinked(false)
        await wait("说出原因") { m.hint == "Unsupported" && m.linked }
        try? await Task.sleep(for: .milliseconds(2150)); XCTAssertEqual(m.hint, "Unsupported")
        await wait("四秒后收起") { m.hint.isEmpty }
        m.setLinked(true); XCTAssertEqual(m.hint, "Drag one and they all move")
        await wait("两秒后收起") { m.hint.isEmpty }
    }

    func testVisitorOnlyGetsOneCardAndForgetIsImmediate() async throws {
        var shown = 0
        m.ask = { _ in shown += 1 }; m.mac.gate.away = { nil }
        let one = UUID(), two = UUID()
        m.panel(one, visible: true); m.panel(two, visible: true)
        _ = m.mac.gate.check(String(repeating: "v", count: 20), "来访设备", "test")
        await wait("面板内的卡片") { m.visitor != nil }
        let v = try XCTUnwrap(m.visitor)
        XCTAssertEqual(shown, 0); m.panel(one, visible: false); XCTAssertEqual(shown, 0)
        m.panel(two, visible: false); XCTAssertEqual(shown, 1)
        m.answer(v, true); XCTAssertEqual(m.allowed.map(\.id), [v.id])
        m.forget(v.id); XCTAssertTrue(m.allowed.isEmpty)
    }
}

final class FaceTests: XCTestCase {
    /// 每一种没连好：有一句话；不会自己好的一定有按钮
    func testEveryTroubleHasWordsAndAWayOut() {
        let all: [Trouble] = [.offline, .denied, .searching, .notFound(host: nil), .notFound(host: "甲"), .connecting(host: "甲"), .notRunning(host: "甲"), .unreachable(host: "甲"), .waiting(say: "", code: "1234"), .waiting(say: "", code: nil), .waiting(say: "", code: nil, why: .queue), .waiting(say: "", code: nil, why: .locked), .waiting(say: "", code: nil, why: .fullScreen), .notAllowed(say: ""), .notAllowed(say: "", why: .refused), .notAllowed(say: "", why: .expired), .notAllowed(say: "", why: .many), .notAllowed(say: "", why: .closed), .ended(why: .replaced, say: ""), .ended(why: .failed, say: "x"), .ended(why: .turnedOff, say: ""), .hostTooOld(host: "甲"), .appTooOld, .lost(host: "甲")]
        for t in all { let f = Face.of(t); XCTAssertFalse(f.title.isEmpty); XCTAssertTrue(f.first != nil || t.passing || f.mood == .knock, "\(t)"); if let x = f.first { XCTAssertFalse(x.label.isEmpty) } }
        XCTAssertEqual(Face.of(.waiting(say: "", code: "0042")).code, "0042"); XCTAssertEqual(Set([Trouble.Hold.queue, .locked, .fullScreen].map { Face.of(.waiting(say: "", code: nil, why: $0)).title }).count, 3); XCTAssertFalse(Face.of(.lost(host: "甲"), lostFor: 3).whole); XCTAssertTrue(Face.of(.lost(host: "甲"), lostFor: 11).whole); XCTAssertEqual(Face.of(.hostTooOld(host: "甲")).first, .download); XCTAssertEqual(Face.of(.denied).first, .localNetwork); XCTAssertEqual(Face.deaf.first, .recording)
        XCTAssertEqual(Face.readable("掉线了"), "", "英文界面不冒出中文"); XCTAssertEqual(Face.readable("gone", "zh"), ""); XCTAssertEqual(Face.readable("gone", "en"), "gone"); XCTAssertEqual(Face.readable("gone"), "gone"); Tongue.use(.chinese); XCTAssertEqual(Face.readable("掉线了"), "掉线了"); XCTAssertEqual(Face.readable("gone"), ""); Tongue.use(.system)
        for x in [Face.Act.localNetwork, .recording, .microphone, .download] { XCTAssertNotNil(x.link.flatMap(URL.init(string:))) }
    }
    private func state(_ phase: String, _ code: String?, _ more: [String: Any] = [:]) -> HostState { var j = more.merging(["phase": phase, "acks": 0]) { a, _ in a }; j["trouble"] = code; return HostState(j) }
    private let codes = ["homepod_missing", "homepod_lost", "homepod_refused", "speaker_missing", "speaker_lost", "no_capture", "signed_out", "late", "other", "以后才有的"]
    /// 放不下去的每一种，在试、不试了，响过、没响过，自己的、手机的、停掉了的：都有话说、有路走，话里不留空格子
    func testEveryReasonHasWordsAndAWayOut() {
        for tongue in [Tongue.english, .chinese] { Tongue.use(tongue); for c in codes { for pod in ["", "客厅"] { for here in [true, false] { for played in [true, false] { for source in ["", "小林的手机"] { for ended in ["", "小林的手机"] { for (phase, bad) in [("connecting", 1.0), ("connecting", 11), ("off", 0)] {
            if phase != "off", !ended.isEmpty { continue }; let f = Face.of(state(phase, c, ["played": played, "source": source, "ended": ended, "message": "x", "lang": Tongue.code, "pods": [["id": "1", "name": "客厅", "on": true]]]), Told(inStep: false, bad: bad), here: here, pod: pod), what = "\(c) \(phase) \(bad) \(f)"
            XCTAssertFalse(f.title.isEmpty, what); XCTAssertFalse((f.title + f.note).contains("%"), what); XCTAssertFalse(f.title.contains("“”") || f.title.contains("「」"), what); XCTAssertEqual(f.note, f.note.trimmingCharacters(in: .whitespaces), what)
            if phase == "off" { XCTAssertTrue(f.whole, what); XCTAssertNotNil(f.first, what) } else if bad < 10, c != "signed_out", c != "homepod_refused", !(here && c == "no_capture") { XCTAssertFalse(f.whole, "自己还在试，不占整屏：" + what); XCTAssertNil(f.first, what) } else { XCTAssertTrue(f.whole, what); XCTAssertNotNil(f.first, what) }
            if !played, phase != "off" { XCTAssertFalse(f.title.contains("dropped") || f.title.contains("lost") || f.title.contains("掉线") || f.title.contains("断了"), "没响过就不能说断了：" + what) }
            if !ended.isEmpty { XCTAssertFalse([f.first, f.second].contains(.tryAgain) && c != "no_capture", "手机的声音已经停了，这边再试放的不是它：" + what) }
        } } } } } } } }; Tongue.use(.system)
    }
    /// 坏的是哪一条、能不能换一个、按钮按下去对不对
    func testWhatIsBrokenAndWhatToDo() {
        func of(_ phase: String, _ c: String, bad: Double, _ more: [String: Any] = [:], here: Bool = true) -> Face { Face.of(state(phase, c, more), Told(inStep: false, bad: bad), here: here, pod: "客厅") }
        XCTAssertEqual(of("connecting", "homepod_lost", bad: 1).broken, Face.pod); XCTAssertEqual(of("connecting", "speaker_lost", bad: 1).broken, Face.computer); XCTAssertNil(of("connecting", "homepod_lost", bad: 11).broken, "整屏的，坏的总画在下面")
        let spare: [String: Any] = ["pods": [["id": "2", "name": "卧室", "on": false]]]; var f = of("connecting", "homepod_lost", bad: 11, spare); XCTAssertEqual(f.first, .pick(pod: true)); XCTAssertEqual(f.second, .only); f = of("connecting", "homepod_lost", bad: 11); XCTAssertEqual(f.first, .tryNow); XCTAssertEqual(f.second, .only); f = of("connecting", "homepod_lost", bad: 11, ["source": "手机"]); XCTAssertEqual(f.second, .stop); f = of("off", "homepod_lost", bad: 0); XCTAssertEqual(f.first, .tryAgain); XCTAssertEqual(f.second, .later)
        f = of("off", "homepod_lost", bad: 0, ["ended": "手机"]); XCTAssertEqual(f.first, .fine); XCTAssertNil(f.second); XCTAssertTrue(f.note.contains("手机")); f = of("connecting", "speaker_lost", bad: 11, ["outputs": [["id": "1", "name": "a", "on": true], ["id": "2", "name": "b", "on": false]]]); XCTAssertEqual(f.first, .pick(pod: false)); XCTAssertEqual(f.second, .tryNow)
        XCTAssertEqual(of("off", "homepod_refused", bad: 0).first, .homeApp); XCTAssertEqual(of("off", "no_capture", bad: 0).first, .recording); XCTAssertTrue(of("connecting", "homepod_lost", bad: 11).note.contains("keeps playing"), "自己的声音，Mac 的喇叭还在响"); XCTAssertTrue(of("connecting", "homepod_lost", bad: 11, here: false).note.contains("on hold"), "传给别人的，这时候哪儿都不响")
        XCTAssertEqual(Face.of(state("on", nil, ["err": 0.2]), Told(inStep: true), here: true).apart, 0.2); XCTAssertNil(Face.of(state("on", nil, ["err": 0.2]), Told(inStep: true), here: true, silent: true).apart); XCTAssertEqual(Face.of(state("on", nil, ["err": 0.2, "mute": true]), Told(inStep: true), here: true).title, "Both are muted"); XCTAssertEqual(Face.of(state("on", "homepod_lost", ["err": 0.2]), Told(inStep: true), here: true).mood, .lock, "在放就是好着")
        XCTAssertEqual(Face.of(state("on", nil), Told(inStep: false, loose: 3), here: true).note, "Takes a few seconds"); XCTAssertEqual(Face.of(state("on", nil), Told(inStep: false, loose: 16), here: true).note, "Taking longer than usual"); XCTAssertEqual(Face.of(HostState(["phase": "on"]), Told(), here: false).mood, .off, "旧主机说不准，就不说齐")
    }
    /// 二维码：扫得出原来那串，而且没画反
    func testQrCanBeRead() throws {
        let s = "http://192.168.1.20:8788/#k=abcdefghijklmnop", d = Qr.dots(s), n = d.count; XCTAssertGreaterThan(n, 20); XCTAssertEqual(d.map(\.count), Array(repeating: n, count: n)); func eye(_ y: Int, _ x: Int) -> Bool { (0..<7).allSatisfy { d[y][x + $0] && d[y + 6][x + $0] && d[y + $0][x] && d[y + $0][x + 6] } }
        XCTAssertTrue(eye(0, 0) && eye(0, n - 7) && eye(n - 7, 0)); XCTAssertFalse(eye(n - 7, n - 7), "右下角没有")
        let k = 8, side = (n + 8) * k; var p = [UInt8](repeating: 255, count: side * side); for y in 0..<n { for x in 0..<n where d[y][x] { for a in 0..<k { for b in 0..<k { p[((y + 4) * k + a) * side + (x + 4) * k + b] = 0 } } } }
        let g = try XCTUnwrap(CGContext(data: &p, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage()), f = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: CIImage(cgImage: g)) as? [CIQRCodeFeature]; XCTAssertEqual(f?.first?.messageString, s)
    }
    /// 齐没齐：小于半毫秒算齐，连着三秒都偏着才算散，见 docs/protocol.md
    func testInStep() {
        var s = Told(); func at(_ t: Double, _ e: Double?, _ phase: String = "on") -> Bool { var j: [String: Any] = ["phase": phase, "acks": 0, "level": 0.2]; if let e { j["err"] = e }; s.see(HostState(j), now: t); return s.inStep }
        XCTAssertFalse(at(0, nil)); XCTAssertFalse(at(1, 0.6)); XCTAssertTrue(at(2, -0.4)); XCTAssertTrue(at(3, 0.6)); XCTAssertTrue(at(5.9, 9), "没到三秒"); XCTAssertFalse(at(6, 0.6), "小一点也是偏着，连着三秒就算散"); XCTAssertTrue(at(9, 0.1)); XCTAssertTrue(at(10, nil), "跳了一下，量不到"); XCTAssertTrue(at(12, 0.2)); XCTAssertTrue(at(14, 9), "中间好过，重新算"); XCTAssertFalse(at(15, nil, "connecting"), "没在放就不说齐")
        s = Told(); s.see(HostState(["phase": "connecting", "trouble": "homepod_lost"]), now: 5); s.see(HostState(["phase": "connecting", "trouble": "homepod_lost"]), now: 16); XCTAssertEqual(s.bad, 11); s.see(HostState(["phase": "connecting"]), now: 17); XCTAssertEqual(s.bad, 0); s.see(HostState(["phase": "on", "level": 0]), now: 18); s.see(HostState(["phase": "on", "level": 0]), now: 22); XCTAssertEqual(s.hush, 4); XCTAssertEqual(s.loose, 5)
    }
}
