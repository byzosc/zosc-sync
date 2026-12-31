import Network
import XCTest
@testable import OscSync

/// The connection as people live with it: Wi-Fi comes and goes, phones lock, computers restart.
/// A real TCP connection to FakeHost; only the search and the network changes are played by the test.
@MainActor
final class ConnectionTests: XCTestCase {
    final class Search: HostSearch {
        var onFound: ([HostFinder.Host]) -> Void = { _ in }, onStatus: (HostFinder.Status) -> Void = { _ in }
        private var hosts: [HostFinder.Host] = [], status = HostFinder.Status.searching
        func start() { onStatus(status); if !hosts.isEmpty { onFound(hosts) } }
        func stop() {}
        func see(_ h: [HostFinder.Host]) { hosts = h; onFound(h) }
        func become(_ s: HostFinder.Status) { status = s; onStatus(s) }
    }
    final class Network: PathWatcher {
        private let lock = NSLock()
        private var q: DispatchQueue?, changed: (NetPath) -> Void = { _ in }, now = NetPath(up: true, key: "home")
        func start(on q: DispatchQueue, _ changed: @escaping (NetPath) -> Void) { lock.withLock { self.q = q; self.changed = changed }; become(lock.withLock { now }) }
        func stop() {}
        func become(_ p: NetPath) { let (q, f) = lock.withLock { now = p; return (self.q, changed) }; q?.async { f(p) } }
    }

    let host = FakeHost(), search = Search(), network = Network()
    var remote: Remote!

    override func setUp() async throws {
        SharedStore.adopt(); SharedStore.defaults.dictionaryRepresentation().keys.forEach { SharedStore.defaults.removeObject(forKey: $0) }
    }
    override func tearDown() async throws { remote?.disappear(); host.stop() }

    /// Everything a little faster than in real life
    func open(away: Double = 0.5) {
        remote?.disappear(); let k = HostKeeper(name: "Test Phone", finder: search, path: network)
        k.timing.quiet = 1.5; k.timing.probe = 0.9; k.timing.waits = [0.1, 0.2, 0.3]; k.timing.ack = 1
        remote = Remote(patience: .init(lost: 1.5, search: 0.6, slow: 0.6, giveUp: 1.2, settle: 0.3, away: away, retry: 2, slip: 0.8, question: 1.5, answer: 0.2), keeper: k); remote.appear()
    }
    func seen(_ h: FakeHost, _ name: String = "Test Computer") -> HostFinder.Host { .init(name: name, endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: h.port)!), key: h.id, version: 2, os: "test") }
    func until(_ what: String, _ seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds); while !ok() { if Date() > end { XCTFail("never happened: \(what). Page: \(remote.map { "\($0.page)" } ?? "")", file: file, line: line); return }; try? await Task.sleep(for: .milliseconds(20)) }
    }
    func stay(_ what: String, for seconds: Double, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds); while Date() < end { if !ok() { XCTFail("did not last: \(what)", file: file, line: line); return }; try? await Task.sleep(for: .milliseconds(20)) }
    }
    func connected(away: Double = 0.5) async throws { try host.start(name: nil); search.see([seen(host)]); open(away: away); await until("connected") { self.remote.page == .remote && !self.remote.stale } }

    /// Everything that can happen to the app without anybody pressing a button in it
    func comeAndGo() async { remote.appear(); await stay("not from the Control Center", for: 0.4) { true }; remote.disappear(); await stay("away", for: 0.8) { true }; remote.appear(); await stay("and back", for: 0.6) { true } }

    // MARK: The way in

    func testFirstTimeFromFindingToPlaying() async throws {
        host.door = .ask(code: "0427"); try host.start(name: nil)
        open(); await until("searching") { self.remote.page == .trouble(.searching) }
        search.see([seen(host)])
        await until("asked to click Allow, with the number") { if case .trouble(.waiting(_, "0427", _)) = self.remote.page { return true }; return false }
        host.answer(true); await until("allowed") { self.remote.page == .remote }
        remote.send("next"); await until("next song") { self.remote.state?.media?.title == "Harbour Lights" }
        remote.send("podvol 41"); await until("volume") { self.host.now.pod == 41 }
        XCTAssertEqual(remote.name, "Test Computer"); XCTAssertEqual(SharedStore.computer?.key, host.id)
        XCTAssertEqual(host.clients.map(\.name), ["Test Phone"])
    }

    func testNothingFound() async {
        open(); await until("not found") { self.remote.page == .trouble(.notFound(host: nil)) }
        remote.retry(); await until("searching again") { self.remote.page == .trouble(.searching) }
    }

    /// iOS says "denied" while its own question is still on the screen. Nobody has said no yet, so the app must not say that either.
    func testLocalNetworkQuestion() async throws {
        search.become(.denied); open(); await stay("waits for the answer", for: 0.8) { self.remote.page == .trouble(.searching) }
        remote.appear(); search.become(.searching); await stay("allowed: never mentioned", for: 0.8) { self.remote.page == .trouble(.searching) || self.remote.page == .trouble(.notFound(host: nil)) }
    }
    func testLocalNetworkQuestionAnsweredWithNo() async throws {
        search.become(.denied); open(); await stay("waits for the answer", for: 0.8) { self.remote.page == .trouble(.searching) }
        remote.appear(); await until("told so", 1) { self.remote.page == .trouble(.denied) }; XCTAssertTrue(SharedStore.networkAsked)
    }

    func testLocalNetworkNotAllowed() async throws {
        SharedStore.networkAsked = true; search.become(.denied); open(); await until("told so") { self.remote.page == .trouble(.denied) }
        // Back from Settings, where it was turned on
        try host.start(name: nil); search.become(.searching); remote.retry(); search.see([seen(host)]); await until("connected") { self.remote.page == .remote }
    }

    func testNoNetwork() async throws {
        open(); network.become(NetPath(up: false, key: "")); await until("told so") { self.remote.page == .trouble(.offline) }
        try host.start(name: nil); network.become(NetPath(up: true, key: "home")); search.see([seen(host)]); await until("connected by itself") { self.remote.page == .remote }
    }

    func testTwoComputersAsksFirst() async throws {
        let other = FakeHost(); defer { other.stop() }; try host.start(name: nil); try other.start(name: nil)
        search.see([seen(host, "A"), seen(other, "B")]); open(); await until("asks which") { self.remote.page == .pick }
        await stay("nobody was bothered", for: 0.5) { self.host.clients.isEmpty && other.clients.isEmpty }
        remote.pick(seen(other, "B")); await until("connected to the picked one") { self.remote.page == .remote }
        XCTAssertEqual(remote.name, "B"); XCTAssertTrue(host.clients.isEmpty)
    }

    /// Its answer got lost on the way and came a moment later. And when one of the two goes to sleep, the other one is still not asked by itself.
    func testSecondComputerShowsUpLate() async throws {
        let other = FakeHost(); defer { other.stop() }; try host.start(name: nil); try other.start(name: nil)
        search.see([seen(host, "A")]); open(); await stay("still looking", for: 0.15) { self.remote.page == .trouble(.searching) }
        search.see([seen(host, "A"), seen(other, "B")]); await until("asks which") { self.remote.page == .pick }
        search.see([seen(host, "A")]); await stay("still up to the person", for: 0.8) { self.remote.page == .pick && self.host.clients.isEmpty && other.clients.isEmpty }
    }

    /// Cancel means cancel: the computer is not asked again until someone picks it
    func testCallingItOff() async throws {
        host.door = .ask(code: "1111"); try host.start(name: nil); search.see([seen(host)]); open()
        await until("asking") { if case .trouble(.waiting) = self.remote.page { return true }; return false }
        remote.cancel(); XCTAssertEqual(remote.page, .pick); await until("question withdrawn") { self.host.connections == 0 }
        await stay("not asked again", for: 0.8) { self.host.clients.count == 1 && self.remote.page == .pick }
        remote.pick(seen(host)); await until("asking again") { if case .trouble(.waiting) = self.remote.page { return true }; return false }
    }

    /// iOS ends apps that nobody looks at. Opening it again is no reason to ask a second time either
    func testNoIsRememberedWhenTheAppStartsAgain() async throws {
        host.door = .refuse("No", code: "refused"); try host.start(name: nil); search.see([seen(host)]); open(); await until("told so") { self.remote.page == .trouble(.notAllowed(say: "No", why: .refused)) }
        open(); await until("shows it") { self.remote.page == .pick }; await stay("and leaves it alone", for: 0.8) { self.host.clients.count == 1 && self.remote.page == .pick }
        host.door = .open; remote.pick(seen(host)); await until("in") { self.remote.page == .remote }; XCTAssertNil(SharedStore.refused)
        host.door = .refuse("No"); host.hangUp("No", "not_allowed"); await until("taken back") { self.remote.page == .trouble(.notAllowed(say: "No")) }
        open(); await until("shows it") { self.remote.page == .pick }; await stay("picked by hand or not", for: 0.8) { self.host.clients.count == 2 && self.remote.page == .pick }
    }
    func testCallingItOffIsRememberedToo() async throws {
        host.door = .ask(code: "1111"); try host.start(name: nil); search.see([seen(host)]); open(); await until("asking") { if case .trouble(.waiting) = self.remote.page { return true }; return false }
        remote.cancel(); open(); await until("shows it") { self.remote.page == .pick }; await stay("and leaves it alone", for: 0.8) { self.host.clients.count == 1 }
    }

    /// "Ask again" means the one that said no, also when another one has shown up
    func testAskAgainWithASecondComputerAround() async throws {
        host.door = .refuse("No"); try host.start(name: nil); search.see([seen(host)]); open(); await until("told so") { self.remote.page == .trouble(.notAllowed(say: "No")) }
        let other = FakeHost(); defer { other.stop() }; try other.start(name: nil); search.see([seen(host), seen(other, "B")]); await until("sees both") { self.remote.snap.hosts.count == 2 }
        host.door = .open; remote.retry(); await until("in") { self.remote.page == .remote }; XCTAssertEqual(remote.name, "Test Computer"); XCTAssertTrue(other.clients.isEmpty)
    }

    func testEveryNoHasItsReason() async throws {
        try host.start(name: nil); search.see([seen(host)]); var titles = Set<String>()
        for why in ["refused", "expired", "many", "closed"] {
            host.door = .refuse("No", code: why); if remote == nil { open() } else { remote.retry() }
            await until(why) { self.remote.page == .trouble(.notAllowed(say: "No", why: .init(rawValue: why))) }; if case .trouble(let t) = remote.page { titles.insert(t.title); XCTAssertNotEqual(t.detail, "No") }
        }
        XCTAssertEqual(titles.count, 4)
    }

    func testNotAllowedThenAskedAgain() async throws {
        host.door = .refuse("Nobody clicked Allow"); try host.start(name: nil); search.see([seen(host)]); open()
        await until("told so") { self.remote.page == .trouble(.notAllowed(say: "Nobody clicked Allow")) }
        await stay("does not nag", for: 0.8) { self.host.clients.count == 1 }
        await comeAndGo(); XCTAssertEqual(host.clients.count, 1, "nor when the app comes back"); XCTAssertEqual(remote.page, .trouble(.notAllowed(say: "Nobody clicked Allow")))
        let other = FakeHost(); defer { other.stop() }; try other.start(name: nil)
        search.see([seen(host), seen(other, "B")]); await stay("nor when another one appears", for: 0.4) { self.remote.page == .trouble(.notAllowed(say: "Nobody clicked Allow")) }
        search.see([seen(host)]); await stay("and goes", for: 0.8) { self.host.clients.count == 1 && other.clients.isEmpty }
        host.door = .open; remote.retry(); await until("in") { self.remote.page == .remote }; XCTAssertEqual(SharedStore.computer?.letIn, true)
    }

    /// Someone took the device off the computer's list while it was connected
    func testPermissionTakenBack() async throws {
        try await connected(); XCTAssertEqual(SharedStore.computer?.letIn, true); host.door = .refuse("No"); host.hangUp("No", "not_allowed")
        await until("told so") { self.remote.page == .trouble(.notAllowed(say: "No")) }; XCTAssertEqual(SharedStore.computer?.letIn, false, "widgets must not knock any more")
        await comeAndGo(); XCTAssertEqual(host.clients.count, 1)
    }

    /// Two new devices at the same time: nobody may click Allow for the wrong one
    func testComputerIsAskingAboutAnotherDevice() async throws {
        host.door = .hold("queue"); try host.start(name: nil); search.see([seen(host)]); open()
        await until("told so") { if case .trouble(.waiting(_, nil, .queue)) = self.remote.page { return true }; return false }
        guard case .trouble(let t) = remote.page else { return XCTFail() }; XCTAssertNotEqual(t.title, Trouble.waiting(say: "", code: "0427").title)
        host.door = .ask(code: "0427"); await until("its turn") { if case .trouble(.waiting(_, "0427", _)) = self.remote.page { return true }; return false }
    }

    /// Nobody can click anything there yet: it is locked, or a film fills the screen. As soon as that is over it asks
    func testComputerCannotAskYet() async throws {
        host.door = .hold("locked"); try host.start(name: nil); search.see([seen(host)]); open(); var said = Set<String>()
        for why in [Trouble.Hold.locked, .fullScreen] {
            host.door = .hold(why.rawValue); await until(why.rawValue) { if case .trouble(.waiting(_, nil, why)) = self.remote.page { return true }; return false }
            if case .trouble(let t) = remote.page { said.insert(t.title) }; XCTAssertEqual(remote.disc.state, .knock)
        }
        XCTAssertEqual(said.count, 2); host.door = .ask(code: "0427"); await until("asks") { if case .trouble(.waiting(_, "0427", _)) = self.remote.page { return true }; return false }
        host.answer(true); await until("in") { self.remote.page == .remote }; XCTAssertEqual(host.clients.count, 1, "all on one connection")
    }

    /// From an address the computer doesn't trust: it hangs up without a word, although its version is all right
    func testTurnedAway() async throws {
        host.door = .shut; try host.start(name: nil); search.see([seen(host)]); open(); await until("told so") { self.remote.page == .trouble(.turnedAway(host: "Test Computer")) }
        host.door = .open; await until("in, once it does") { self.remote.page == .remote }
    }

    func testComputerTooOld() async throws {
        try host.start(name: nil); search.see([.init(name: "Old One", endpoint: seen(host).endpoint, key: host.id, version: 1, os: "test")]); open()
        await until("told so") { self.remote.page == .trouble(.hostTooOld(host: "Old One")) }; XCTAssertTrue(host.clients.isEmpty)
    }

    /// The most common trouble of all: the computer is off. People know its name, not its id.
    func testMissingComputerIsCalledByItsName() async {
        SharedStore.computer = .init(key: "k3q7m2xw9fz4hb2c", name: "Study PC"); open(); await until("not there") { self.remote.page == .trouble(.notFound(host: "Study PC")) }
    }

    func testProgramNotRunning() async throws {
        try host.start(name: nil); let there = seen(host); host.stop(); search.see([there]); open()
        await until("told so") { self.remote.page == .trouble(.notRunning(host: "Test Computer")) }
    }

    func testTypedAddress() async throws {
        try host.start(name: nil); open(); remote.pick(address: " 127.0.0.1:\(host.port) "); await until("connected") { self.remote.page == .remote }
        XCTAssertEqual(SharedStore.computer?.address, "127.0.0.1:\(host.port)")
    }
    func testTypedAddressGetsAName() async throws {
        try host.start(name: "Office"); open(); remote.pick(address: "127.0.0.1:\(host.port)"); await until("knows the name") { self.remote.name == "Office" }
        let port = host.port; host.stop(); await until("and uses it") { self.remote.page == .trouble(.notRunning(host: "Office")) }; XCTAssertEqual(SharedStore.computer?.address, "127.0.0.1:\(port)")
    }

    // MARK: From one computer to another

    func testOtherComputer() async throws {
        try await connected(); let other = FakeHost(); defer { other.stop() }; other.mute = true; try other.start(name: nil); search.see([seen(host), seen(other, "B")])
        await until("both in the list") { self.remote.snap.hosts.count == 2 }; host.change { $0.title = "Still on its way" }; remote.pick(seen(other, "B"))
        XCTAssertEqual(remote.name, "B"); XCTAssertTrue(remote.page != .remote, "nothing of the old one is left on the screen")
        await until("hung up on the old one") { self.host.connections == 0 }; await stay("news from the old one changes nothing", for: 0.5) { self.remote.name == "B" && SharedStore.computer?.key == other.id }
        other.mute = false; await until("in") { self.remote.page == .remote && self.remote.name == "B" }
    }

    /// The phone's sound would go on in the other room
    func testOtherComputerWhileSending() async throws {
        try await connected(); var told = false; let ear = Signal(SendStatus.stop) { told = true }; _ = ear
        var s = SendStatus(); s.phase = .on; s.computer = "Test Computer"; s.save(); await until("shown") { self.remote.sendingNow }
        remote.pick(seen(host)); XCTAssertTrue(remote.sendingNow, "the same computer again changes nothing")
        host.cut(); await until("noticed") { self.remote.stale }; remote.pick(seen(host)); XCTAssertTrue(remote.sendingNow, "nor when only the remote has lost it"); await until("back") { !self.remote.stale }
        let other = FakeHost(); defer { other.stop() }; try other.start(name: nil); remote.pick(seen(other, "B")); XCTAssertFalse(remote.sendingNow); await until("the extension is told to stop") { told }
    }

    // MARK: What happens later

    func testConnectionBreaksAndComesBack() async throws {
        try await connected(); host.change { $0.title = "Before" }; await until("title") { self.remote.state?.media?.title == "Before" }
        host.cut(); await until("noticed") { self.remote.stale }
        XCTAssertEqual(remote.page, .remote, "a hiccup does not take the remote away"); XCTAssertEqual(remote.state?.media?.title, "Before")
        await until("back") { !self.remote.stale }
    }

    /// The old address goes quiet without closing the connection, the computer appears under a new one
    func testOtherWiFi() async throws {
        try await connected(); let moved = FakeHost(); defer { moved.stop() }; try moved.start(name: nil)
        host.mute = true; search.see([.init(name: "Test Computer", endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: moved.port)!), key: host.id, version: 2, os: "test")])
        network.become(NetPath(up: true, key: "other wifi")); await until("connected at the new address", 3) { moved.clients.count == 1 && !self.remote.stale }
    }

    func testWiFiGoneForAWhile() async throws {
        try await connected(); host.mute = true; network.become(NetPath(up: false, key: "")); await until("noticed") { self.remote.stale }
        await until("no network") { self.remote.page == .trouble(.offline) }
        host.mute = false; network.become(NetPath(up: true, key: "home")); await until("back by itself") { self.remote.page == .remote && !self.remote.stale }
    }

    func testAnotherAppForAMoment() async throws {
        try await connected(away: 4); remote.disappear(); try await Task.sleep(for: .milliseconds(200)); remote.appear() // far apart, or a busy Mac takes the moment for a while
        await stay("same connection", for: 1) { !self.remote.stale }; XCTAssertEqual(host.clients.count, 1)
    }

    func testPhoneLockedForLonger() async throws {
        try await connected(); remote.disappear(); await until("hung up") { self.host.connections == 0 }
        await stay("stays away", for: 0.5) { self.host.connections == 0 }
        remote.appear(); XCTAssertEqual(remote.page, .remote, "the last values are there at once"); XCTAssertTrue(remote.returning, "nothing was lost"); await until("back") { !self.remote.stale }; XCTAssertFalse(remote.returning)
    }

    func testComputerRestarts() async throws {
        try await connected(); let port = host.port; host.stop()
        await until("noticed") { self.remote.stale }; await until("says what is wrong") { self.remote.page == .trouble(.notRunning(host: "Test Computer")) }
        try host.start(name: nil, port: port); await until("back by itself") { self.remote.page == .remote && !self.remote.stale }
    }

    func testComputerFallsAsleep() async throws { try await connected(); host.mute = true; await until("noticed although nothing was closed", 4) { self.remote.stale } }

    func testComputerHangsUpOnPurpose() async throws {
        try await connected(); host.hangUp("Turned off on the computer"); await until("told so") { self.remote.page == .trouble(.ended(why: .turnedOff, say: "Turned off on the computer")) }
        await stay("does not sneak back in", for: 0.8) { self.host.clients.count == 1 }; await comeAndGo(); XCTAssertEqual(host.clients.count, 1, "nor when the app comes back")
        remote.retry(); await until("back when asked") { self.remote.page == .remote }
    }

    // MARK: In sync

    func testInSyncOnlyWhenMeasured() async throws {
        host.change { $0.phase = "on"; $0.err = nil }; try await connected(); await stay("nothing measured, nothing said", for: 0.7) { self.remote.mood == .apart }
        host.change { $0.err = 6 }; await stay("not yet", for: 0.3) { self.remote.mood == .apart }
        host.change { $0.err = -0.3 }; await until("in sync") { self.remote.mood == .inSync && self.remote.disc.state == .lock }
        host.change { $0.err = 0.9 }; await until("measured") { self.remote.state?.err == 0.9 }; XCTAssertEqual(remote.mood, .inSync, "one bad report is not enough"); await until("no longer") { self.remote.mood == .apart }
        host.change { $0.err = 0.2 }; await until("again") { self.remote.mood == .inSync }
        host.change { $0.err = nil }; await until("not measured") { self.remote.state?.err == nil }; XCTAssertEqual(remote.mood, .inSync, "nor is one that is missing"); host.change { $0.err = 0.1 }; await stay("back in time", for: 1) { self.remote.mood == .inSync }
        host.change { $0.phase = "off" }; await until("off") { self.remote.mood == .off }
    }

    /// "on" is not "in sync": between the two the speakers start and get measured
    func testPlayTogether() async throws {
        host.warmUp = 0.6; try await connected(); XCTAssertEqual(remote.mood, .off); remote.send("on"); XCTAssertNotEqual(remote.mood, .inSync)
        await until("playing, not measured yet") { self.remote.state?.phase == .on }; XCTAssertEqual(remote.mood, .apart); await until("in sync") { self.remote.mood == .inSync }
    }

    func testAlignByEar() async throws {
        host.change { $0.phase = "on"; $0.offset = 290 }; try await connected(); XCTAssertEqual(remote.state?.offsetAuto, 250)
        remote.send("calibrate"); await until("listening") { self.remote.state?.calibration == "running" }; await until("done, and says so") { self.remote.notice != nil && self.remote.state?.offset == 250 }
    }

    /// It is not on the network, so it is not in the list either. Its name is known all the same
    func testMissingHomePodIsNamed() async throws {
        try await connected(); host.change { $0.phase = "connecting"; $0.trouble = "homepod_missing" }; await until("one slice falls out") { self.remote.disc == .init(state: .fault, lost: [1]) }
        XCTAssertEqual(remote.state?.pods?.count, 1); XCTAssertTrue(remote.state!.troubleWords.title.contains("Living Room")); host.change { $0.trouble = "speaker_lost" }; await until("the other one") { self.remote.disc.lost == [0] }
        host.change { $0.phase = "on"; $0.trouble = nil }; await until("good again") { self.remote.mood == .inSync }
    }

    /// It is trying again, and may well be done in a moment. Only when that takes long it is called a trouble
    func testHiccupIsNoTroubleYet() async throws {
        host.change { $0.phase = "on" }; try await connected(); await until("in sync") { self.remote.mood == .inSync }
        host.change { $0.phase = "connecting"; $0.trouble = "homepod_lost"; $0.played = true }; await until("noticed") { self.remote.hiccup }
        XCTAssertEqual(remote.mood, .apart); XCTAssertEqual(remote.disc, .init(state: .drift)); XCTAssertEqual(remote.state!.hiccupWords.title, String(localized: "Connection lost, getting it back")); await until("now it is one") { self.remote.mood == .failed && self.remote.disc == .init(state: .fault, lost: [1]) }
        host.change { $0.phase = "on"; $0.trouble = nil }; await until("good again") { self.remote.mood == .inSync }
        host.change { $0.phase = "connecting"; $0.trouble = "late"; $0.played = true }; await until("the next one starts from the beginning") { self.remote.hiccup }
    }

    /// Nothing has been heard since it was started. Then nothing is lost: it is looking for the HomePod, or knocking there
    func testNothingIsLostBeforeItHasPlayed() async throws {
        let room = "Living Room"
        try await connected(); host.change { $0.phase = "connecting"; $0.trouble = "homepod_missing"; $0.played = false }; await until("looking") { self.remote.disc == .init(state: .seek) }
        XCTAssertEqual(remote.state!.hiccupWords.title, String(localized: "Looking for “\(room)”")); await until("not there") { self.remote.mood == .failed }; XCTAssertEqual(remote.state!.troubleWords.title, String(localized: "“\(room)” not found"))
        host.change { $0.trouble = "homepod_lost" }; await until("there, but silent") { self.remote.state?.trouble == "homepod_lost" }; XCTAssertEqual(remote.state!.troubleWords.title, String(localized: "Can’t reach “\(room)”"))
        host.change { $0.played = true }; await until("was there before") { self.remote.state?.played == true }; XCTAssertEqual(remote.state!.troubleWords.title, String(localized: "“\(room)” dropped out"))
    }

    /// Nothing that trying again could change: it is said at once
    func testHopelessFromTheStart() async throws {
        try await connected(); host.change { $0.phase = "off"; $0.trouble = "homepod_refused"; $0.played = false }; await until("told so", 1) { self.remote.mood == .failed && self.remote.disc.lost == [1] }; XCTAssertEqual(remote.state!.troubleWords.detail, String(localized: "In the Home app: Home Settings, Speakers & TV. Choose Anyone On the Same Network, no password"))
    }

    /// The computer gave up, and with it ended the sound of another device. Its own would have gone on
    func testWhoseSoundEnded() async throws {
        let source = "Studio Mac"
        try await connected(); host.change { $0.phase = "off"; $0.trouble = "homepod_lost"; $0.played = true; $0.ended = source }; await until("told so") { self.remote.state?.ended == "Studio Mac" }
        XCTAssertTrue(remote.state!.troubleWords.detail.hasPrefix(String(localized: "“\(source)” has stopped.")), remote.state!.troubleWords.detail); remote.send("on"); await until("forgotten") { self.remote.state?.ended == nil && self.remote.state?.trouble == nil }
        host.change { $0.phase = "off"; $0.trouble = "homepod_lost"; $0.ended = nil }; await until("its own") { self.remote.state?.trouble == "homepod_lost" }; XCTAssertTrue(remote.state!.troubleWords.detail.hasPrefix(String(localized: "The computer keeps playing.")))
    }

    /// The computer was too busy, or its own sound can't be picked up: neither speaker did anything wrong
    func testNoSpeakerIsBlamedForTheComputer() async throws {
        try await connected(); host.change { $0.phase = "connecting"; $0.trouble = "late" }; await until("getting there") { self.remote.mood == .failed && self.remote.disc == .init(state: .drift) }; XCTAssertNil(remote.state?.failing)
        host.change { $0.phase = "off"; $0.trouble = "no_capture" }; await until("gave up") { self.remote.disc == .init(state: .off) }
    }

    /// "on" is ignored by a computer that is trying already
    func testTryAgainStartsOver() async throws {
        try await connected(); host.change { $0.phase = "connecting"; $0.trouble = "homepod_lost" }; await until("failed") { self.remote.mood == .failed }
        remote.again(); await until("plays") { self.remote.state?.phase == .on }; XCTAssertEqual(host.commands, ["again"])
    }

    func testSlowThenTooSlow() async throws {
        host.warmUp = 60; try await connected(); remote.send("on"); await until("says that it is slow") { self.remote.slow }; XCTAssertEqual(remote.mood, .apart); await until("says that it didn't work") { self.remote.mood == .failed && self.remote.disc.lost == [1] }
    }

    /// The choice belongs to the computer, so that every device shows the same. One that doesn't know it leaves it to this device
    func testVolumesAreLinked() async throws {
        try await connected(); XCTAssertTrue(remote.linked); remote.link(false); XCTAssertNotNil(remote.aside); await until("shown at once", 0.4) { !self.remote.linked }; await until("remembered there") { !self.host.now.linked && self.remote.state?.linked == false }
        host.change { $0.linked = true }; await until("somebody else closed it") { self.remote.linked }; XCTAssertEqual(host.commands, ["link 0"])
    }
    func testVolumesAreLinkedHere() async throws {
        host.old = true; try await connected(); XCTAssertTrue(remote.linked); remote.link(false); XCTAssertFalse(remote.linked); await stay("nothing it wouldn't understand", for: 0.5) { self.host.commands.isEmpty && !self.remote.linked }
        open()
        await until("reconnected to the old computer") { !self.remote.stale && self.remote.state != nil }
        XCTAssertNil(remote.state?.linked)
        XCTAssertFalse(remote.linked, "still known the next time")
        remote.send("podvol 17")
        await until("the old computer still takes volume commands") { self.host.now.pod == 17 }
        XCTAssertEqual(host.commands, ["podvol 17"])
    }

    func testSwitchingBetweenOldAndNewVolumeControls() async throws {
        host.old = true
        try await connected()
        remote.link(false)
        let other = FakeHost()
        defer { other.stop() }
        try other.start(name: nil)
        search.see([seen(host), seen(other, "B")])
        remote.pick(seen(other, "B"))
        await until("the new computer has its own setting") { !self.remote.stale && self.remote.state?.linked == true }
        XCTAssertTrue(remote.linked)
        remote.link(false)
        await until("new computer unlocked") { !other.now.linked && !self.remote.linked }
        remote.link(true)
        await until("new computer linked") { other.now.linked && self.remote.linked }
        remote.pick(seen(host))
        await until("back to the old computer") { !self.remote.stale && self.remote.name == "Test Computer" }
        XCTAssertNil(remote.state?.linked)
        XCTAssertFalse(remote.linked)
        XCTAssertEqual(other.commands, ["link 0", "link 1"])
        XCTAssertTrue(host.commands.isEmpty)
    }

    func testMutedIsShownOnBoth() async throws { try await connected(); remote.send("mute 1"); await until("shown") { self.remote.muted }; await until("arrives") { self.host.now.muted }; remote.send("speaker 90"); await until("louder means audible") { !self.host.now.muted && !self.remote.muted } }

    // MARK: What the widgets are left with

    /// The app saw that the computer is gone. The widget must not go on playing its last song
    func testWidgetsHearThatItIsGone() async throws {
        try await connected(); host.change { $0.playing = true }; await until("known") { LastSeen.load().playing }; host.stop(); await until("no longer") { LastSeen.load().missed && !LastSeen.load().playing }
    }
    /// A widget failed to reach it while the app was away, and nothing else has changed
    func testWidgetsHearThatItIsBack() async throws {
        try await connected(); await until("known") { LastSeen.load().fresh(for: SharedStore.computer) }; remote.disappear(); await until("away") { self.host.connections == 0 }
        LastSeen.miss(SharedStore.computer!); XCTAssertFalse(LastSeen.load().fresh(for: SharedStore.computer)); remote.appear(); await until("known again") { LastSeen.load().fresh(for: SharedStore.computer) }
    }
    /// It let the device in while a widget had just written down that it didn't
    func testWidgetsHearThatItIsLetIn() async throws {
        try await connected(); remote.disappear(); await until("away") { self.host.connections == 0 }; SharedStore.mustAsk(SharedStore.computer!); XCTAssertEqual(SharedStore.computer?.letIn, false)
        remote.appear(); await until("allowed again") { SharedStore.computer?.letIn == true }
    }

    /// Trying again keeps the words of the problem where they are
    func testRetryDoesNotJump() async throws {
        try host.start(name: nil); let there = seen(host); host.stop(); search.see([there]); open(); await until("told so") { self.remote.page == .trouble(.notRunning(host: "Test Computer")) }
        remote.retry(); XCTAssertTrue(remote.busy); await stay("same words", for: 0.2) { self.remote.page == .trouble(.notRunning(host: "Test Computer")) }; await until("done trying") { !self.remote.busy }
    }

    // MARK: Commands

    func testSliderSendsOnlyWhatMatters() async throws {
        try await connected(); for v in 1...60 { remote.send("podvol \(v)") }
        await until("last value arrives") { self.host.now.pod == 60 }; XCTAssertLessThan(host.commands.count, 10); XCTAssertEqual(remote.state?.podVolume, 60)
    }

    func testRefusedCommandIsShown() async throws {
        try await connected(); remote.send("output nowhere"); await until("says why") { self.remote.notice != nil }
        XCTAssertEqual(remote.notice, String(localized: "That speaker is gone"))
    }

    func testOlderHost() async throws {
        host.old = true; try await connected(); XCTAssertEqual(remote.state?.hasPlayer, false); XCTAssertNil(remote.state?.mute); XCTAssertNil(remote.state?.pods)
        remote.send("speaker 12"); await until("arrives all the same") { self.host.now.speaker == 12 }
        remote.send("on"); await until("plays") { self.remote.state?.phase == .on }; await stay("it can't measure, so it isn't claimed", for: 0.7) { self.remote.mood == .apart && self.remote.unmeasured }
    }

    // MARK: Demo

    func testDemoNeedsNoComputer() async throws {
        open(); remote.startDemo(); XCTAssertEqual(remote.page, .remote); XCTAssertFalse(remote.stale)
        let first = remote.state?.media?.title; remote.send("next"); XCTAssertNotEqual(remote.state?.media?.title, first)
        remote.send("podvol 77"); XCTAssertEqual(remote.state?.podVolume, 77); remote.send("off"); XCTAssertEqual(remote.state?.phase, .off); remote.send("on"); XCTAssertEqual(remote.state?.phase, .connecting); await until("in sync") { self.remote.mood == .inSync }
        remote.leaveDemo(); XCTAssertEqual(remote.page, .trouble(.searching))
    }

    /// The demo does not take the Stop button away from sound that is on its way
    func testSendingGoesOnDuringTheDemo() async {
        var s = SendStatus(); s.phase = .on; s.save(); open(); await until("shown") { self.remote.sendingNow }; remote.startDemo(); XCTAssertTrue(remote.sendingNow); remote.stopSending(); XCTAssertFalse(remote.sendingNow)
    }
}
