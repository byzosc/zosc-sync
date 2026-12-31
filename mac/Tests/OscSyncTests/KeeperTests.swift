import Foundation
import Network
import os
import XCTest
@testable import OscSyncShared

final class KeeperTests: XCTestCase {
    private var host: FakeHost!, finder: FakeFinder!, path: FakePath!, k: HostKeeper!
    private let refused = OSAllocatedUnfairLock(initialState: [String]()), history = OSAllocatedUnfairLock(initialState: [HostKeeper.Snapshot]())
    private let store = UserDefaults(suiteName: testSuite)!

    override func setUp() { HubLink.store = store; finder = FakeFinder(); path = FakePath() }
    override func tearDown() { k?.stop(); host?.stop(); store.removePersistentDomain(forName: testSuite) }

    private func keep(_ m: FakeHost.Manner = .normal(acks: true), rate: Int = 0, choice: HostKeeper.Choice = .auto, found: Bool = true, tune: (inout HostKeeper.Timing) -> Void = { _ in }) throws {
        host = FakeHost(m); try host.start(); if found { finder.hosts = [at(host)] }
        k = HostKeeper(rate: rate, name: "测试机", choice: choice, finder: finder, path: path, queue: DispatchQueue(label: "test.out"))
        var t = HostKeeper.Timing(); t.quiet = 0.6; t.probe = 0.25; t.search = 0.4; t.waits = [0.05, 0.1]; t.ack = 0.8; t.settle = 0.3; tune(&t); k.timing = t
        k.onRefused = { [refused] c, e in refused.withLock { $0.append("\(c)：\(e)") } }; k.onChange = { [history] s in history.withLock { $0.append(s) } }
    }
    private func at(_ h: FakeHost, _ name: String = "书房电脑", key: String? = "host-a", version: Int? = 2) -> HostFinder.Host { .init(name: name, endpoint: h.endpoint, key: key, version: version, os: "windows") }

    // MARK: 连上、断了、再连上

    private func slowRoute() throws -> HostKeeper.ReceiverRoute {
        try keep(rate: 48000)
        host.slow = 0.2
        host.selectSpeaker(true, sameName: true)
        k.start(checkSource: { _, _, _ in .allow })
        until("source admitted") { k.snapshot.receiverRoute != nil }
        let route = try XCTUnwrap(k.snapshot.receiverRoute)
        k.send("speaker 43")
        until("first command in flight") { host.log.commands.contains("speaker 43") }
        return route
    }

    func testQueuedMixerSeparatesSameNameAndPreservesSwitchOrder() throws {
        let route = try slowRoute()
        for level in 31...70 {
            k.send("rvol abcd1234 \(level)", using: route)
            k.send("rvol deadbeef \(level - 5)", using: route)
        }
        XCTAssertEqual(k.snapshot.state?.pendingGains, ["abcd1234": 70, "deadbeef": 65])
        k.send("receiver abcd1234 0", using: route)
        k.send("rvol abcd1234 21", using: route)
        k.send("receiver abcd1234 1", using: route)
        k.send("rvol abcd1234 42", using: route)
        until("all acknowledged") { k.snapshot.state?.awaitingCommand == false }
        XCTAssertEqual(host.log.commands, ["speaker 43", "rvol deadbeef 65", "receiver abcd1234 0",
                                           "rvol abcd1234 21", "receiver abcd1234 1", "rvol abcd1234 42"])
        XCTAssertEqual(k.snapshot.state?.receivers?.last?.volume, 42)
    }

    func testQueuedMixerDropsOldRouteAfterRevocation() throws {
        let route = try slowRoute()
        k.send("rvol abcd1234 80", using: route)
        k.send("receiver deadbeef 0", using: route)
        XCTAssertEqual(k.snapshot.state?.pendingReceiver, "deadbeef")
        host.fields["canRoute"] = false
        host.selectSpeaker(true, sameName: true)
        until("route revoked") { k.snapshot.receiverRoute == nil }
        host.fields["canRoute"] = true
        host.selectSpeaker(true, sameName: true)
        until("control restored") { k.snapshot.receiverRoute != nil && k.snapshot.state?.awaitingCommand == false }
        XCTAssertEqual(host.log.commands, ["speaker 43"])
    }

    func testQueuedMixerRemovalOnlyCancelsMissingID() throws {
        let route = try slowRoute()
        k.send("rvol deadbeef 80", using: route)
        k.send("rvol abcd1234 27", using: route)
        XCTAssertEqual(k.snapshot.state?.pendingGains.count, 2)
        host.selectSpeaker(true)
        until("surviving receiver settled") { k.snapshot.state?.awaitingCommand == false }
        XCTAssertEqual(host.log.commands, ["speaker 43", "rvol abcd1234 27"])
    }

    func testQueuedMixerNewLayoutCancelsOldGain() throws {
        let route = try slowRoute()
        k.send("rvol abcd1234 80", using: route)
        XCTAssertEqual(k.snapshot.state?.pendingReceiver, "abcd1234")
        host.fields["layoutEpoch"] = String(repeating: "a", count: 32)
        host.selectSpeaker(true)
        until("layout changed") { k.snapshot.state?.layoutEpoch != nil && k.snapshot.state?.awaitingCommand == false }
        XCTAssertEqual(host.log.commands, ["speaker 43"])
    }

    func testQueuedMixerReconnectCannotReplayOldGain() throws {
        let route = try slowRoute()
        k.send("rvol abcd1234 80", using: route)
        XCTAssertEqual(k.snapshot.state?.pendingReceiver, "abcd1234")
        host.cut()
        until("new source session") { self.k.snapshot.receiverRoute != nil && self.k.snapshot.receiverRoute != route }
        k.send("rvol abcd1234 79", using: route)
        let current = try XCTUnwrap(k.snapshot.receiverRoute)
        k.send("rvol abcd1234 36", using: current)
        until("fresh gesture confirmed") { k.snapshot.state?.receivers?.last?.volume == 36 }
        XCTAssertEqual(host.log.commands, ["speaker 43", "rvol abcd1234 36"])
    }

    func testFindsHostAndGoesOnline() throws {
        try keep(); k.start(); until("连上") { k.snapshot.online }
        let s = k.snapshot; XCTAssertNil(s.trouble); XCTAssertEqual(s.name, "书房电脑"); XCTAssertEqual(s.state?.podVolume, 30)
        XCTAssertEqual(host.log.greetings, ["OSCSYNC 2 0 \(HubLink.deviceID) 测试机"])
    }

    func testReconnectsAfterDropAndKeepsLastState() throws {
        try keep { $0.waits = [0.3] }; k.start(); until("连上") { k.snapshot.online }
        host.cut(); until("发现断了") { !k.snapshot.online }
        XCTAssertEqual(k.snapshot.trouble, .lost(host: "书房电脑")); XCTAssertEqual(k.snapshot.state?.podVolume, 30, "断了要留着上一份状态")
        until("自己连回来") { k.snapshot.online }; XCTAssertEqual(host.log.open, 2); XCTAssertNil(k.snapshot.trouble); XCTAssertEqual(k.snapshot.tries, 0)
    }

    func testHostRestartOnSamePort() throws {
        try keep(); k.start(); until("连上") { k.snapshot.online }; let port = host.port
        host.stop(); until("说没在跑") { k.snapshot.trouble == .notRunning(host: "书房电脑") }
        try host.start(port: port); until("主机重启后连回来") { k.snapshot.online }
    }

    func testSilentHostCountsAsGone() throws {
        try keep(.freezes); k.start(); until("连上") { k.snapshot.online }
        let t = Date(); until("不吭声算断") { !k.snapshot.online }; XCTAssertGreaterThan(Date().timeIntervalSince(t), 0.3); XCTAssertEqual(k.snapshot.trouble, .lost(host: "书房电脑"))
        until("又去连了") { host.log.open >= 2 }
    }

    // MARK: 换网

    func testNetworkChangeOnDeadLinkReconnectsFast() throws {
        try keep(.freezes) { $0.quiet = 30 }; k.start(); until("连上") { k.snapshot.online }
        host.manner = .normal(acks: true); path.go(NetPath(up: true, key: "wifi-b")); let t = Date()
        until("换网后重连") { host.log.open == 2 && k.snapshot.online }; XCTAssertLessThan(Date().timeIntervalSince(t), 2, "不能等满 30 秒")
    }

    func testNetworkChangeOnLiveLinkKeepsIt() throws {
        try keep(); k.start(); until("连上") { k.snapshot.online }
        path.go(NetPath(up: true, key: "wifi-a vpn")); Thread.sleep(forTimeInterval: 0.8); XCTAssertEqual(host.log.open, 1, "好好的连接不该断"); XCTAssertTrue(k.snapshot.online)
    }

    func testAnotherNetworkForgetsOldComputers() throws { try keep(); k.start(); until("连上") { k.snapshot.online && k.snapshot.hosts.count == 1 }; finder.hosts = []; finder.mute = true; host.stop(); path.go(NetPath(up: true, key: "咖啡馆")); until("名单清掉，说没找到") { k.snapshot.hosts.isEmpty && k.snapshot.trouble == .notFound(host: nil) } }
    /// 系统头一回报网络，说的是现在在哪张网，不是换了网：不清名单，也不把找主机的重开一次
    func testFirstReportIsNotAChange() throws { try keep(found: false); k.start(); until("在找") { k.snapshot.trouble == .searching }; Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(finder.starts, 1) }
    func testAnotherNetworkWhileAsleepOrStopped() throws {
        try keep(); k.start(); until("连上") { k.snapshot.online }; finder.hosts = []; finder.mute = true; host.stop(); k.pause(); path.go(NetPath(up: true, key: "咖啡馆")); Thread.sleep(forTimeInterval: 0.1); k.resume(); until("睡着时换了网，醒来不再列旧的") { k.snapshot.hosts.isEmpty && k.snapshot.trouble == .notFound(host: nil) }
        finder.mute = false; finder.hosts = [at(host)]; until("又找到") { k.snapshot.hosts.count == 1 }; k.stop(); finder.hosts = []; finder.mute = true; path.first = NetPath(up: true, key: "公司"); k.start(); until("停着时换了网，也一样") { k.snapshot.hosts.isEmpty && k.snapshot.trouble == .notFound(host: nil) }
    }
    func testOfflineThenBack() throws {
        try keep { $0.waits = [30] }; k.start(); until("连上") { k.snapshot.online }; let port = host.port
        path.go(NetPath(up: false, key: "")); host.stop(); until("说没网") { k.snapshot.trouble == .offline }
        try host.start(port: port); path.go(NetPath(up: true, key: "wifi-b")); until("有网马上连，不等 30 秒", 3) { k.snapshot.online }
    }

    // MARK: 主机不要我们

    func testReplacedDoesNotReconnect() throws {
        try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }
        host.bye("replaced", "被「客厅手机」顶掉了"); until("停下") { !k.snapshot.online }
        XCTAssertEqual(k.snapshot.trouble, .ended(why: .replaced, say: "被「客厅手机」顶掉了")); XCTAssertEqual(k.snapshot.trouble?.remedy, .retry)
        Thread.sleep(forTimeInterval: 0.5); XCTAssertEqual(host.log.open, 1, "被顶掉不能抢回来")
        path.go(NetPath(up: true, key: "wifi-b")); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(host.log.open, 1, "换网也不能")
        k.retryNow(); until("人点了才重连") { k.snapshot.online }
    }

    func testWaitsForAllow() throws {
        try keep(.asks, rate: 48000); k.start(); until("等允许") { k.snapshot.trouble == .waiting(say: "去电脑上点「允许」，号码 1234", code: "1234") }
        XCTAssertFalse(k.snapshot.online); k.pcm(Data(count: 400)); Thread.sleep(forTimeInterval: 0.9); XCTAssertEqual(host.log.open, 1, "等着的时候不能当断线")
        XCTAssertEqual(host.log.packets, 0, "没放行不传声音"); host.allow(); until("放行") { k.snapshot.online }; Thread.sleep(forTimeInterval: 0.2); XCTAssertEqual(host.log.pcm.count, 0, "等的时候的声音不能补发")
    }

    /// 还没问到我们：说得出它在等什么；轮到了就有号码
    func testSaysWhyNobodyHasBeenAskedYet() throws {
        try keep(.asks); for (r, w) in [("queue", Trouble.Hold.queue), ("locked", .locked), ("full_screen", .fullScreen), ("以后才有的", nil)] as [(String, Trouble.Hold?)] { host.hold = r; k.start(); until(r) { k.snapshot.trouble == .waiting(say: "等一下", code: nil, why: w) } }
        host.hold = nil; until("轮到了") { k.snapshot.trouble == .waiting(say: "去电脑上点「允许」，号码 1234", code: "1234") }; host.allow(); until("放行") { k.snapshot.online }; XCTAssertEqual(host.log.open, 1)
    }

    func testByeReasons() throws {
        for (r, t) in [("not_allowed", Trouble.notAllowed(say: "x")), ("too_old", .appTooOld), ("failed", .ended(why: .failed, say: "x")), ("turned_off", .ended(why: .turnedOff, say: "x")), ("以后才有的", .ended(why: .turnedOff, say: "x"))] {
            try keep(); k.start(); until("连上") { k.snapshot.online }; host.bye(r, "x"); until(r) { k.snapshot.trouble == t }; k.stop(); host.stop()
        }
    }

    func testWhyNotAllowed() throws {
        for (code, why) in [("refused", Trouble.Refusal.refused), ("expired", .expired), ("many", .many), ("closed", .closed), ("以后才有的", nil), (nil, nil)] as [(String?, Trouble.Refusal?)] {
            try keep(); k.start(); until("连上") { k.snapshot.online }; host.bye("not_allowed", "x", code: code); until(code ?? "没写") { k.snapshot.trouble == .notAllowed(say: "x", why: why) }; k.stop(); host.stop()
        }
    }

    // MARK: 版本

    func testOldHostByRecord() throws { try keep(found: false); finder.hosts = [at(host, key: nil, version: 1)]; k.start(); until("说太旧") { k.snapshot.trouble == .hostTooOld(host: "书房电脑") }; XCTAssertEqual(host.log.open, 0) }
    func testHangingUpTwice() throws {
        try keep(.hangsUp); k.start(); until("版本对得上，就是不要我们") { k.snapshot.trouble == .turnedAway(host: "书房电脑") }; XCTAssertGreaterThanOrEqual(host.log.open, 2); k.stop(); host.stop()
        try keep(.hangsUp, choice: .address("x"), found: false); k.choose(.address("127.0.0.1:\(host.port)")); k.start(); until("不知道版本，多半太旧") { if case .hostTooOld? = k.snapshot.trouble { return true }; return false }
    }
    func testNewerHostHangingUpMeansUpdateMe() throws { try keep(.hangsUp, found: false); finder.hosts = [at(host, version: 3)]; k.start(); until("说这边太旧") { k.snapshot.trouble == .appTooOld } }

    // MARK: 找

    func testSearchingThenNotFoundThenFound() throws {
        try keep(found: false); k.start(); until("在找") { k.snapshot.trouble == .searching }; until("没找到") { k.snapshot.trouble == .notFound(host: nil) }
        finder.hosts = [at(host)]; until("后来找到了照样连") { k.snapshot.online }
    }
    func testDenied() throws { try keep(found: false); k.start(); until("在找") { k.snapshot.trouble == .searching }; finder.onStatus(.denied); until("没权限") { k.snapshot.trouble == .denied }; XCTAssertEqual(k.snapshot.trouble?.remedy, .openSettings); k.retryNow(); until("重新找") { finder.starts == 2 } }

    func testChosenHostIsNotSwapped() throws {
        try keep(choice: .host("host-b", name: "客厅电脑"), found: false); finder.hosts = [at(host)]; k.start(); until("只认那台，说得出名字") { k.snapshot.trouble == .notFound(host: "客厅电脑") && k.snapshot.name == "客厅电脑" }; XCTAssertEqual(host.log.open, 0, "没找到也不能偷偷连别的")
        finder.hosts = [at(host, "客厅电脑", key: "重装过换了编号")]
        until("收到同名电脑") { k.snapshot.hosts.first?.key == "重装过换了编号" }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertFalse(k.snapshot.online)
        XCTAssertEqual(host.log.open, 0)
        finder.hosts = [at(host, "新名字", key: "host-b")]
        until("原编号改名后仍能连接") { k.snapshot.online }
        finder.hosts = [at(host)]; k.choose(.host("host-a")); until("换到这台") { k.snapshot.online }; XCTAssertEqual(k.snapshot.name, "书房电脑")
    }
    func testSourceDoesNotReconnectToAnotherHostWithSameName() throws {
        try keep(rate: 48000, choice: .host("host-a", name: "书房电脑"))
        let other = FakeHost()
        try other.start()
        defer { other.stop() }
        k.start()
        until("first session") { k.snapshot.online }
        finder.hosts = [at(other, key: "host-b")]
        until("replacement advertised") { k.snapshot.hosts.first?.key == "host-b" }
        host.cut()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(k.snapshot.online)
        XCTAssertEqual(other.log.open, 0)
        finder.hosts = [at(other, key: "host-b"), at(host, "Desk")]
        until("original returns") { k.snapshot.online && k.snapshot.name == "Desk" }
        XCTAssertEqual(other.log.open, 0)
    }

    /// 电脑改了名：旧名字的广播还没消失，同一个编号有两条。正连着的不断，名单里也只有一条
    func testRenamedComputerIsListedOnce() throws { try keep(); k.start(); until("连上") { k.snapshot.online }; let new = HostFinder.Host(name: "新名字", endpoint: HubLink.address("127.0.0.1:1"), key: "host-a", version: 2); finder.hosts = [at(host), new]; Thread.sleep(forTimeInterval: 0.2); XCTAssertEqual(k.snapshot.hosts.map(\.name), ["书房电脑"]); finder.hosts = [new]; until("旧的没了就用新的") { k.snapshot.hosts.map(\.name) == ["新名字"] }; XCTAssertTrue(k.snapshot.online); XCTAssertEqual(host.log.open, 1) }
    func testChoosingTheSameHostKeepsTheLink() throws { try keep(); k.start(); until("连上") { k.snapshot.online }; k.choose(.host("host-a")); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(host.log.open, 1) }
    func testAddress() throws { try keep(found: false); k.choose(.address("127.0.0.1:\(host.port)")); k.start(); until("按地址连") { k.snapshot.online } }

    // MARK: 断着的时候被别人接过去

    /// 掐断、把状态改成别人在放，再放开
    private func away(_ change: () -> Void) throws { let port = host.port; host.stop(); until("断了") { !k.snapshot.online }; change(); try host.start(port: port) }
    func testDoesNotTakeBackFromSomeoneElse() throws {
        try keep(rate: 48000); host.fields["source"] = "测试机"; k.start(); until("连上") { k.snapshot.online }; try away { host.fields["source"] = "客厅手机" }
        until("知道被接过去了") { k.snapshot.trouble == .ended(why: .replaced, say: "") }; XCTAssertEqual(host.log.greetings.last?.hasPrefix("OSCSYNC 2 0 "), true, "只看了一眼，没有抢"); XCTAssertEqual(host.log.greetings.filter { $0.contains(" 48000 ") }.count, 1)
        k.retryNow(byHand: false); path.go(NetPath(up: true, key: "wifi-b")); Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(host.log.greetings.filter { $0.contains(" 48000 ") }.count, 1, "系统醒来、换网都不抢"); k.retryNow(); until("人点了才抢") { k.snapshot.online }; XCTAssertEqual(host.log.greetings.last?.contains(" 48000 "), true)
    }
    func testComesBackWhenHostStillThinksItIsUs() throws { try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }; try away { host.fields["source"] = "测试机" }; until("还是自己，接着放") { k.snapshot.online }; XCTAssertEqual(host.log.greetings.last?.contains(" 48000 "), true) }
    func testComesBackWhenNobodyPlays() throws { try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }; try away { host.fields["phase"] = "off" }; until("没人在放，接着放") { k.snapshot.online } }
    func testRemoteNeverPeeks() throws { try keep(); host.fields["source"] = "别人"; k.start(); until("连上") { k.snapshot.online }; host.cut(); until("遥控照样连回来") { host.log.open == 2 && k.snapshot.online } }
    func testPauseAndResume() throws {
        try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }; k.pause(); until("断开") { !k.snapshot.online }; XCTAssertNil(k.snapshot.trouble); path.go(NetPath(up: true, key: "wifi-b")); finder.hosts = [at(host)]; Thread.sleep(forTimeInterval: 0.4); XCTAssertEqual(host.log.open, 1, "睡着时一次都不连"); host.fields["source"] = "测试机"; k.resume(); until("醒来接着放") { k.snapshot.online }
    }

    // MARK: 被系统挂起、连不上时换一台、一次只算一次

    func testBeingSuspendedDoesNotCutAGoodLink() throws { try keep { $0.quiet = 1.2 }; k.start(); until("连上") { k.snapshot.online }; k.freeze(2); Thread.sleep(forTimeInterval: 2.6); XCTAssertEqual(host.log.open, 1, "好好的连接不能剪"); XCTAssertTrue(k.snapshot.online) }
    func testRetryDoesNotKillAConnectionInTheMaking() throws { try keep(.deafAtFirst(0.4)); k.start(); for _ in 0..<8 { k.retryNow(byHand: false); Thread.sleep(forTimeInterval: 0.05) }; until("连上") { k.snapshot.online }; XCTAssertEqual(host.log.open, 1) }
    func testAutoMovesOnToAnotherComputer() throws { let dead = FakeHost(); try dead.start(); let gone = at(dead, "断电的", key: "dead"); dead.stop(); try keep(found: false); finder.hosts = [gone, at(host)]; k.start(); until("第一台连不上，换第二台") { k.snapshot.online && k.snapshot.name == "书房电脑" } }
    func testSnapshotsSayWhichSessionTheyBelongTo() throws { try keep(); let a = k.start(); until("连上") { k.snapshot.online }; k.stop(); let b = k.start(); XCTAssertNotEqual(a, b); until("第二次") { k.snapshot.session == b && k.snapshot.online } }

    // MARK: 命令

    func testSliderSendsOnlyLastValueWhileWaitingForAck() throws {
        try keep(); host.slow = 0.15; k.start(); until("连上") { k.snapshot.online }
        for v in 40...60 { k.send("podvol \(v)") }; k.send("rear 1"); until("最后一个值到了") { host.log.commands.contains("podvol 60") && host.log.commands.contains("rear 1") }
        XCTAssertEqual(host.log.commands, ["podvol 40", "podvol 60", "rear 1"])
    }
    func testStateDoesNotJumpBack() throws {
        try keep(); host.slow = 0.3; k.start(); until("连上") { k.snapshot.online }; history.withLock { $0 = [] }
        k.send("podvol 77"); until("主机办完") { host.log.commands == ["podvol 77"] }; Thread.sleep(forTimeInterval: 0.7)
        let seen = history.withLock { $0.compactMap { $0.state?.podVolume } }; XCTAssertFalse(seen.isEmpty); XCTAssertEqual(Set(seen), [77], "滑条不能被旧状态拽回去：\(seen)")
    }
    func testRefusedCommandIsNamed() throws {
        try keep(); host.refuse = { $0 == "latency 5" ? "延迟只能是 11025、22050、66150" : nil }; k.start(); until("连上") { k.snapshot.online }
        k.send("latency 5"); k.send("podvol 50"); until("报出是哪条") { !refused.withLock { $0 }.isEmpty }; until("后面的照发") { host.log.commands.count == 2 }; Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(refused.withLock { $0 }, ["latency 5：延迟只能是 11025、22050、66150"]); XCTAssertNil(k.snapshot.state?.latency)
    }
    func testLateRefusalIsStillNamed() throws {
        try keep { $0.ack = 0.2 }; host.slow = 0.6; host.refuse = { $0 == "calibrate" ? "麦克风没听清" : nil }; k.start(); until("连上") { k.snapshot.online }; k.send("calibrate"); k.send("next")
        until("晚了也认得出是哪条") { refused.withLock { $0 } == ["calibrate：麦克风没听清"] }; Thread.sleep(forTimeInterval: 0.8); XCTAssertEqual(refused.withLock { $0 }.count, 1)
    }
    func testVolumeAfterMuteStaysLast() throws { try keep(); host.slow = 0.15; k.start(); until("连上") { k.snapshot.online }; for c in ["rear 1", "speaker 30", "mute 1", "speaker 45"] { k.send(c) }; until("都到了") { host.log.commands.count >= 3 }; Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(host.log.commands, ["rear 1", "mute 1", "speaker 45"], "后调的音量要排在静音后面") }
    func testOldHostGetsCommandsAtOnce() throws {
        try keep(.normal(acks: false)); k.start(); until("连上") { k.snapshot.online }; k.send("podvol 40"); k.send("podvol 41"); k.send("next")
        until("都发了") { host.log.commands.count >= 2 }; Thread.sleep(forTimeInterval: 0.2); XCTAssertEqual(host.log.commands.last, "next"); XCTAssertTrue(host.log.commands.contains("podvol 41"))
    }
    func testCommandsAreNotReplayedAfterReconnect() throws {
        try keep(); host.slow = 5; k.start(); until("连上") { k.snapshot.online }; k.send("podvol 90"); k.send("speaker 90"); until("发了一条") { host.log.commands.count == 1 }
        host.slow = 0; host.cut(); until("重连") { host.log.open == 2 && k.snapshot.online }; Thread.sleep(forTimeInterval: 0.3); XCTAssertEqual(host.log.commands, ["podvol 90"], "断线前没发的不能事后补发")
    }

    // MARK: 声音

    func testSoundOnlyFlowsWhenOnlineAndIsNotReplayed() throws {
        try keep(rate: 48000) { $0.waits = [0.3] }; k.pcm(Data(repeating: 1, count: 1000)); k.start(); until("连上") { k.snapshot.online }
        k.pcm(Data(repeating: 2, count: 1000)); until("收到") { host.log.pcm.count == 1000 }; XCTAssertEqual(host.log.pcm, Data(repeating: 2, count: 1000))
        host.cut(); until("断了") { !k.snapshot.online }; k.pcm(Data(repeating: 3, count: 1000)); until("连回来") { k.snapshot.online }
        k.pcm(Data(repeating: 4, count: 1000)); until("收到新的") { host.log.pcm.count == 2000 }; XCTAssertEqual(host.log.pcm.suffix(1000), Data(repeating: 4, count: 1000), "断线期间的不能补放"); XCTAssertEqual(k.dropped, 2000)
    }
    func testEmptyPacketIsSent() throws { try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }; k.pcm(Data()); until("空包也到") { host.log.packets == 1 }; XCTAssertEqual(host.log.pcm.count, 0) }
    func testKeepsHostAwakeWithoutSound() throws { try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }; until("三秒没声音，自己吭一声", 5) { host.log.packets >= 1 }; XCTAssertEqual(host.log.pcm.count, 0) }
    func testBigChunkIsSplit() throws { try keep(rate: 48000); k.start(); until("连上") { k.snapshot.online }; let d = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0 / 7) }); k.pcm(d); until("都到") { host.log.pcm.count == d.count }; XCTAssertEqual(host.log.pcm, d); XCTAssertEqual(host.log.packets, 3) }
    func testStuckNetworkDropsInsteadOfPilingUp() throws {
        try keep(.deaf, rate: 48000); k.start(); until("连上") { k.snapshot.online }
        var top = 0; for _ in 0..<800 { k.pcm(Data(count: 19200)); top = max(top, k.unsent); Thread.sleep(forTimeInterval: 0.0005) } // 80 秒的声音，对方一点不收
        XCTAssertLessThan(top, 250_000, "手里最多攒一秒多"); XCTAssertGreaterThan(k.dropped, 5_000_000); XCTAssertTrue(k.snapshot.online)
    }
}
