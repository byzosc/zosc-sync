import XCTest

extension FlowTests {
    func testPreselectOnIdlePanelDoesNotStartAudio() throws {
        host.change {
            $0.targets = .init(speaker: false, pod: false)
            $0.player = false
            $0.receivers = [.init(id: "aaaa1234", name: "Room", volume: 20),
                            .init(id: "bbbb1234", name: "Room", volume: 35)]
        }
        try host.start()
        app.launchEnvironment = ["OSCSYNC_FRESH": "1"]
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let a = app.buttons["target-aaaa1234"], b = app.buttons["target-bbbb1234"]
        XCTAssertTrue(a.waitForExistence(timeout: 12))
        XCTAssertTrue(b.exists && !a.isSelected && !b.isSelected)
        a.tap()
        until("first chosen locally") { a.isSelected && !b.isSelected }
        let bar = app.sliders["mixer-aaaa1234"]
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        until("tap changes only the preview level, got \(bar.value ?? "-")") {
            guard let level = Int(bar.value as? String ?? "") else { return false }
            return abs(level - 40) < 2
        }
        b.tap()
        until("both chosen locally") { a.isSelected && b.isSelected }
        XCTAssertTrue(app.descendants(matching: .any)["link"].firstMatch.exists)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "BeforeBroadcast"
        picture.lifetime = .keepAlways
        add(picture)
        a.tap()
        until("only second chosen") { !a.isSelected && b.isSelected }
        XCTAssertTrue(host.commands.isEmpty)
        XCTAssertEqual(host.now.phase, "off")
        XCTAssertTrue(host.now.receivers?.allSatisfy { !$0.on } == true)
        host.change { $0.receivers?[1] = .init(id: "cccc1234", name: "Room") }
        let next = app.buttons["target-cccc1234"]
        until("same name starts off") { next.exists && !next.isSelected && !b.exists }
        XCTAssertTrue(host.commands.isEmpty)
    }

    private func openReceivers() throws {
        host.change {
            $0.phase = "on"; $0.source = "Sender"; $0.simulatedSource = true
            $0.receivers = [.init(id: "aaaa1234", name: "A"), .init(id: "bbbb1234", name: "A")]
        }
        try host.start()
        launch()
        let button = app.buttons["receivers"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
        XCTAssertTrue(app.buttons["receiver-aaaa1234"].waitForExistence(timeout: 4))
    }

    func testMixerLinksThreeTracksAndDropsAnUnselectedSpeaker() throws {
        host.change {
            $0.phase = "on"; $0.source = "Sender"; $0.simulatedSource = true
            $0.targets = .init(); $0.speaker = 20; $0.pod = 30
            $0.receivers = [.init(id: "aaaa1234", name: "A", on: true, volume: 50),
                            .init(id: "bbbb1234", name: "A", on: false, volume: 15)]
        }
        try host.start()
        launch()
        let bar = app.sliders["mixer-aaaa1234"], other = app.buttons["target-bbbb1234"]
        XCTAssertTrue(bar.waitForExistence(timeout: 12))
        XCTAssertTrue(other.exists && !other.isSelected)
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap()
        until("active rows advance by ten, levels \(self.host.now.speaker), \(self.host.now.pod), \(self.host.now.receivers?.first?.volume ?? -1), linked \(self.host.now.linked)") {
            let n = self.host.now
            return abs(n.speaker - 30) < 2 && abs(n.pod - 40) < 2 && abs((n.receivers?.first?.volume ?? 0) - 60) < 2
        }
        XCTAssertEqual(host.now.receivers?.last?.volume, 15)
        app.buttons["target-pod"].tap()
        until("the pod is excluded") { self.host.now.targets?.pod == false }
        XCTAssertTrue(app.descendants(matching: .any)["link"].firstMatch.exists)
        let before = host.now.pod
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        until("the other two remain linked") { abs(self.host.now.speaker - 20) < 2 }
        XCTAssertEqual(host.now.pod, before)
        XCTAssertEqual(host.now.receivers?.last?.volume, 15)
    }

    func testAdditionalSpeakers() throws {
        try openReceivers()
        let a = app.buttons["receiver-aaaa1234"], b = app.buttons["receiver-bbbb1234"]
        XCTAssertNotEqual(a.label, b.label)
        a.tap()
        until("checked") { a.isSelected }
        b.tap()
        until("both checked") { a.isSelected && b.isSelected && self.host.now.receivers?.map(\.on) == [true, true] }
        app.sliders["rvol-aaaa1234"].adjust(toNormalizedSliderPosition: 0.65)
        until("only the first volume increased") {
            guard let list = self.host.now.receivers else { return false }
            return list[0].volume > 50 && list[1].volume == 30 && self.app.staticTexts["confirmed-volume-aaaa1234"].label == String(list[0].volume)
        }
        let first = host.now.receivers?.first?.volume
        app.sliders["rvol-bbbb1234"].adjust(toNormalizedSliderPosition: 0.12)
        until("only the second volume decreased") {
            guard let list = self.host.now.receivers else { return false }
            return list[1].volume < 25 && list[0].volume == first
        }
        a.tap()
        until("only the second speaker remains") { !a.isSelected && b.isSelected }
        XCTAssertEqual(host.now.source, "Sender")
        XCTAssertTrue(host.commands.allSatisfy { $0.hasPrefix("receiver ") || $0.hasPrefix("rvol ") })
    }

    func testReceiverDisappearsAndPermissionEnds() throws {
        try openReceivers()
        let a = app.buttons["receiver-aaaa1234"]
        host.change { $0.nextRouteError = "not_found" }
        a.tap()
        XCTAssertTrue(app.staticTexts["toast"].waitForExistence(timeout: 3))
        XCTAssertFalse(a.isSelected)
        host.change { $0.receivers = [.init(id: "cccc1234", name: "A")] }
        let replacement = app.buttons["receiver-cccc1234"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 3))
        XCTAssertFalse(replacement.isSelected)
        XCTAssertFalse(a.exists)
        host.change { $0.receivers = [] }
        XCTAssertTrue(app.staticTexts["No other speakers available"].waitForExistence(timeout: 3))
        host.change { $0.simulatedSource = false }
        until("sheet closes and the entry disappears") { !self.app.buttons["close"].exists && !self.app.buttons["receivers"].exists }
        XCTAssertEqual(host.commands, ["receiver aaaa1234 1"])
    }

    func testOnlyAuthorizedSourcesSeeReceivers() throws {
        try remote()
        XCTAssertFalse(app.buttons["receivers"].exists)
        host.change {
            $0.phase = "on"; $0.source = "Sender"
            $0.receivers = [.init(id: "aaaa1234", name: "A")]
        }
        XCTAssertTrue(app.staticTexts["source"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["receivers"].exists)
        host.change { $0.simulatedSource = true }
        XCTAssertTrue(app.buttons["receivers"].waitForExistence(timeout: 3))
        host.old = true; host.change { _ in }
        until("old host has no control") { !self.app.buttons["receivers"].exists }
        XCTAssertTrue(host.commands.isEmpty)
    }

    func testReceiverStateAndRefusalInChinese() throws {
        host.change {
            $0.phase = "on"; $0.source = "Sender"; $0.simulatedSource = true
            $0.receivers = [.init(id: "aaaa1234", name: "甲")]
        }
        try host.start()
        app.launchEnvironment = ["OSCSYNC_FRESH": "1"]
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let button = app.buttons["receivers"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        XCTAssertTrue(button.label.contains("更多音箱"))
        button.tap()
        let row = app.buttons["receiver-aaaa1234"], volume = app.staticTexts["confirmed-volume-aaaa1234"]
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        host.change { $0.receivers?[0].on = true; $0.receivers?[0].volume = 52 }
        until("the host changed it") { row.isSelected && volume.label == "52" }
        XCTAssertTrue(host.commands.isEmpty)
        host.change { $0.nextRouteError = "not_allowed" }
        row.tap()
        let toast = app.staticTexts["toast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 4))
        XCTAssertEqual(toast.label, "只有正在传声音的设备能调这些音箱")
        XCTAssertTrue(row.isSelected)
        XCTAssertEqual(volume.label, "52")
    }
}
