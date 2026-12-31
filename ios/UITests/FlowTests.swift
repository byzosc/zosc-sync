import XCTest

/// The app itself, in the simulator, against a pretend computer in the test process. Everything a person would tap is tapped.
final class FlowTests: XCTestCase {
    let host = FakeHost(), app = XCUIApplication()

    override func setUp() { continueAfterFailure = false }
    override func tearDown() { host.stop(); app.terminate() }

    func launch(fresh: Bool = true) {
        app.launchEnvironment = fresh ? ["OSCSYNC_FRESH": "1"] : [:]; app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]; app.launch()
    }
    func until(_ what: @autoclosure () -> String, _ seconds: Double = 8, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) { let e = Date().addingTimeInterval(seconds); while !ok() { if Date() > e { XCTFail("never happened: \(what())", file: file, line: line); return }; usleep(100_000) } }
    var song: XCUIElement { app.descendants(matching: .any)["title"].firstMatch }
    var status: XCUIElement { app.staticTexts["status"].firstMatch }
    var trouble: XCUIElement { app.staticTexts["trouble"].firstMatch }
    /// The bars are not sliders of the system: they follow a finger, as here
    func pull(_ bar: XCUIElement, from: Double, to: Double) { bar.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5)).press(forDuration: 0.05, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))) }
    func remote() throws { try host.start(); launch(); XCTAssertTrue(song.waitForExistence(timeout: 12)) }

    /// Open → found by itself → Allow → play together, skip, volume, another speaker
    func testFromFirstLaunchToMusic() throws {
        host.door = .ask(code: "0427"); try host.start(); launch()
        let code = app.staticTexts["code"]; XCTAssertTrue(code.waitForExistence(timeout: 12)); XCTAssertEqual(code.label, "0 4 2 7")
        host.answer(true); XCTAssertTrue(song.waitForExistence(timeout: 5)); XCTAssertEqual(app.buttons["computer"].label, "Test Computer"); XCTAssertEqual(status.label, "Off")
        app.buttons["on"].tap(); until("in sync") { self.host.now.phase == "on" && self.status.label == "Two speakers, in sync" }
        app.buttons["next"].tap(); until("next song") { self.host.now.title == "Harbour Lights" && self.song.label.contains("Harbour Lights") }
        app.buttons["play"].tap(); until("paused") { !self.host.now.playing }
        app.descendants(matching: .any)["link"].firstMatch.tap(); until("each on its own") { !self.host.now.linked }
        let bar = app.sliders["podvol"], quiet = host.now.speaker; pull(bar, from: 0.3, to: 0.6); until("volume") { abs(self.host.now.pod - 60) < 12 }; XCTAssertEqual(host.now.speaker, quiet)
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
        until("a tap sets the absolute volume") { abs(self.host.now.pod - 25) < 3 }
        XCTAssertFalse(app.buttons["Bedroom"].exists)
        app.buttons["more-podvol"].tap(); XCTAssertTrue(app.buttons["Bedroom"].waitForExistence(timeout: 3)); app.buttons["Bedroom"].tap(); until("other HomePod") { self.host.now.pod1 == "p2" }; app.buttons["close"].tap()
        app.buttons["off"].tap(); until("off") { self.host.now.phase == "off" }; XCTAssertEqual(host.clients.count, 1)
    }

    /// While they are linked, pulling one moves the other by as much, and the computer's own limit stops both
    func testVolumesMoveTogether() throws {
        host.change { $0.phase = "on"; $0.pod = 30; $0.speaker = 20 }; try remote(); let link = app.descendants(matching: .any)["link"].firstMatch; XCTAssertTrue(link.waitForExistence(timeout: 8)); XCTAssertTrue(host.now.linked)
        let pod = app.sliders["podvol"]; XCTAssertTrue(pod.waitForExistence(timeout: 3)); pull(pod, from: 0.3, to: 0.5); until("both went up, they are at \(self.host.now.speaker) and \(self.host.now.pod)") { self.host.now.pod > 32 && self.host.now.speaker == self.host.now.pod - 10 }
        pull(pod, from: 0.3, to: 0.95); until("both stop where the computer has to") { self.host.now.speaker == 40 && self.host.now.pod == 50 }; sleep(1); XCTAssertEqual(host.now.pod, 50)
        link.tap(); until("each on its own") { !self.host.now.linked }; pull(pod, from: 0.5, to: 0.3); until("only this one") { self.host.now.pod < 40 }; XCTAssertEqual(host.now.speaker, 40); XCTAssertEqual(host.commands.filter { $0.hasPrefix("link") }, ["link 0"])
    }

    /// A computer without a player or a link setting still understands the two volume commands.
    func testVolumeLinkOnOlderComputer() throws {
        host.old = true
        host.change { $0.speaker = 20; $0.pod = 30 }
        try host.start()
        launch()
        let link = app.descendants(matching: .any)["link"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 12))
        let pod = app.sliders["podvol"]
        pull(pod, from: 0.3, to: 0.8)
        until("both stop at the limit") { self.host.now.speaker == 40 && self.host.now.pod == 50 }
        link.tap()
        pull(pod, from: 0.6, to: 0.3)
        until("only the second bar moved") { self.host.now.pod < 40 }
        XCTAssertEqual(host.now.speaker, 40)
        XCTAssertTrue(host.commands.allSatisfy { $0.hasPrefix("speaker ") || $0.hasPrefix("podvol ") })
    }

    /// The HomePod is gone for good: its bar says so, and a tap on it leads to the other ones
    func testAnotherSpeakerWhenOneIsGone() throws {
        host.change { $0.phase = "on" }; try remote(); until("in sync") { self.status.label == "Two speakers, in sync" }; host.change { $0.phase = "connecting"; $0.trouble = "homepod_lost"; $0.played = true }
        until("only a hiccup at first", 3) { self.status.label == "Connection lost, getting it back" }; until("says who", 16) { self.status.label.contains("Living Room") }
        app.sliders["podvol"].coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).tap(); XCTAssertTrue(app.buttons["Bedroom"].waitForExistence(timeout: 3)); app.buttons["Bedroom"].tap(); until("the other one") { self.host.now.pod1 == "p2" }
    }

    /// The computer's bar stops at 40 the first time, and goes on when it is pulled again
    func testLoudnessLimit() throws {
        host.change { $0.speaker = 25; $0.pod = 30 }
        try remote(); let bar = app.sliders["speaker"]; XCTAssertTrue(bar.waitForExistence(timeout: 3))
        pull(bar, from: 0.2, to: 0.8)
        until("stops at 40") { let s = self.host.now; return s.speaker == 40 && s.pod == 45 }
        sleep(1)
        let settled = host.now
        XCTAssertEqual([settled.speaker, settled.pod], [40, 45])
        let firstPull = host.commands
        func peak(_ prefix: String) -> Int? {
            firstPull.compactMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil }.max()
        }
        XCTAssertEqual(peak("speaker "), 40)
        XCTAssertEqual(peak("podvol "), 45)
        pull(bar, from: 0.2, to: 0.8)
        until("goes on") { let s = self.host.now; return s.speaker > 60 && s.pod == s.speaker + 5 }
    }

    /// Nothing on the network: words, and buttons that lead somewhere
    func testNothingFoundThenTypedAddress() throws {
        try host.start(name: nil); launch(); XCTAssertTrue(trouble.waitForExistence(timeout: 5)); XCTAssertEqual(trouble.label, "Looking for the computer")
        app.buttons["Type an address"].tap(); let f = app.textFields["address"]; XCTAssertTrue(f.waitForExistence(timeout: 5))
        f.typeText("300.1.2.3"); app.buttons["connect"].tap(); XCTAssertTrue(app.staticTexts["That isn’t an address. It looks like 192.168.1.20 or my-pc.local"].waitForExistence(timeout: 3))
        f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9) + "127.0.0.1:\(host.port)"); app.buttons["connect"].tap(); XCTAssertTrue(song.waitForExistence(timeout: 8))
    }

    func testRefusedOnTheComputerThenAskedAgain() throws {
        host.door = .refuse("No"); try host.start(); launch(); until("told so", 12) { self.trouble.exists && self.trouble.label == "Nobody clicked Allow" }
        host.door = .open; app.buttons["retry"].tap(); XCTAssertTrue(song.waitForExistence(timeout: 8))
    }

    func testCancelGoesToTheList() throws {
        host.door = .ask(code: "0427"); try host.start(); launch(); XCTAssertTrue(app.staticTexts["code"].waitForExistence(timeout: 12)); app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Test Computer"].waitForExistence(timeout: 3)); until("question withdrawn") { self.host.connections == 0 }; host.door = .open; app.buttons["Test Computer"].tap(); XCTAssertTrue(song.waitForExistence(timeout: 8))
    }

    func testConnectionBreaks() throws {
        try remote(); host.cut(); until("connected again by itself") { self.host.clients.count == 2 }; XCTAssertTrue(song.exists)
        until("in use again") { self.app.buttons["next"].isEnabled }; app.buttons["next"].tap(); until("works again") { self.host.now.title == "Harbour Lights" }
    }

    /// Its program is closed: it disappears from the list as well, so the app goes on looking for it
    func testComputerRestarts() throws {
        try remote(); host.stop(); XCTAssertTrue(trouble.waitForExistence(timeout: 20), "says what is wrong"); XCTAssertTrue(trouble.label.contains("Test Computer"), trouble.label); XCTAssertTrue(app.buttons["retry"].exists || app.buttons["Type an address"].exists, "and there is something to press")
        try host.start(); XCTAssertTrue(song.waitForExistence(timeout: 12), "comes back by itself")
    }

    func testAnotherAppAndBack() throws {
        try remote(); XCUIDevice.shared.press(.home); until("hangs up after a while", 25) { self.host.connections == 0 }
        host.change { $0.title = "While You Were Away" }; app.activate(); until("up to date again") { self.song.exists && self.song.label.contains("While You Were Away") }
    }

    func testLockedAndUnlocked() throws {
        try remote(); lock(); until("hangs up after a while", 25) { self.host.connections == 0 }
        XCUIDevice.shared.press(.home); sleep(1); app.activate(); until("connected again", 12) { self.host.connections == 1 }; XCTAssertTrue(song.waitForExistence(timeout: 5))
    }

    /// A call puts a banner on top or something over the app: the app is still there and stays connected.
    /// The simulator has no phone, so the Control Center plays the part.
    func testCovered() throws {
        try remote(); let w = app.windows.firstMatch; w.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.003)).press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.7)))
        sleep(12); XCTAssertEqual(host.connections, 1); XCTAssertEqual(host.clients.count, 1); XCUIDevice.shared.press(.home); app.activate(); app.buttons["next"].tap(); until("works") { self.host.now.title == "Harbour Lights" }
    }

    func testComputerTurnedOffOnPurpose() throws {
        try remote(); host.hangUp("Turned off on the computer"); until("told so") { self.trouble.exists && self.trouble.label == "The computer hung up" }; sleep(3); XCTAssertEqual(host.clients.count, 1, "does not come back uninvited")
        app.buttons["retry"].tap(); XCTAssertTrue(song.waitForExistence(timeout: 8))
    }

    func testRefusedCommandSaysSo() throws { try remote(); host.old = false; host.refuseNext = true; app.buttons["next"].tap(); XCTAssertTrue(app.staticTexts["toast"].waitForExistence(timeout: 3)); until("goes away") { !self.app.staticTexts["toast"].exists } }

    func testDemo() {
        launch(); app.buttons["demo"].tap(); XCTAssertTrue(song.waitForExistence(timeout: 5)); let first = song.label; app.buttons["next"].tap(); until("next") { self.song.label != first }
        app.buttons["off"].tap(); until("off") { self.status.label == "Off" }; app.buttons["on"].tap(); until("in sync") { self.status.label == "Two speakers, in sync" }
        app.buttons["end-demo"].tap(); XCTAssertTrue(trouble.waitForExistence(timeout: 5))
    }

    func testAccessibilityAudit() throws {
        try remote(); var found: [String] = []
        // The bars have an edge and two marks running through them, which it takes for writing. Their colors are checked one by one in ContrastTests
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription, .textClipped, .dynamicType]) { i in if i.auditType == .contrast, ["speaker", "podvol"].contains(i.element?.identifier) { return true }; found.append("\(i.compactDescription): \(i.element.map { "\($0.elementType.rawValue) “\($0.label)” \($0.identifier) \($0.frame)" } ?? "?") \(i.detailedDescription)"); return true }
        // It doesn't always say which element it means. Then only the picture helps
        if !found.isEmpty { let p = XCTAttachment(screenshot: app.screenshot()); p.name = "audit"; p.lifetime = .keepAlways; add(p) }
        XCTAssertEqual(found, [])
    }

    /// Not public, but only this test uses it and it never ships
    private func lock() { let s = NSSelectorFromString("pressLockButton"); if XCUIDevice.shared.responds(to: s) { XCUIDevice.shared.perform(s) } else { XCTFail("no lock button") } }
}
