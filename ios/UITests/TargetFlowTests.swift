import XCTest

extension FlowTests {
    func testPrimaryOutputsBeforeAndDuringPlayback() throws {
        host.change { $0.targets = .init(); $0.speaker = 20; $0.pod = 30 }
        try remote()
        let computer = app.buttons["target-speaker"], pod = app.buttons["target-pod"]
        XCTAssertTrue(computer.waitForExistence(timeout: 4))
        XCTAssertTrue(computer.isSelected && pod.isSelected)
        for (box, id) in [(computer, "speaker"), (pod, "podvol")] {
            let bar = app.sliders[id]
            XCTAssertTrue(bar.waitForExistence(timeout: 4))
            XCTAssertEqual(box.frame.midY, bar.frame.midY, accuracy: 3, "Output button for \(id) must follow its own row")
        }
        computer.tap()
        until("only the pod is checked") { !computer.isSelected && pod.isSelected && self.host.now.targets?.speaker == false }
        XCTAssertEqual(host.now.phase, "off")
        XCTAssertFalse(app.descendants(matching: .any)["link"].firstMatch.exists)
        pull(app.sliders["podvol"], from: 0.3, to: 0.7)
        until("the inactive bar does not impose its limit") { self.host.now.pod > 52 }
        XCTAssertEqual(host.now.speaker, 20)
        XCTAssertFalse(host.commands.contains { $0.hasPrefix("speaker ") })
        app.buttons["on"].tap()
        until("only the pod plays") { self.status.label == "HomePod only" }
        XCTAssertEqual(host.now.startedWith, .init(speaker: false, pod: true))
        pod.tap()
        until("nothing selected, session stays open") { self.status.label == "No speakers selected" }
        XCTAssertEqual(host.now.phase, "on")
        computer.tap()
        until("speaker alone") { self.status.label == "Computer only" }
        let saved = host.now.pod
        pull(app.sliders["speaker"], from: 0.2, to: 0.65)
        until("computer stops at 40") { self.host.now.speaker == 40 }
        XCTAssertEqual(host.now.pod, saved)
        pod.tap()
        until("the pair is measured again") { self.status.label == "Two speakers, in sync" }
        XCTAssertEqual(host.commands.filter { $0.hasPrefix("targets ") }, ["targets 0 1", "targets 0 0", "targets 1 0", "targets 1 1"])
        XCTAssertTrue(host.now.linked)
        XCTAssertEqual(host.clients.count, 1)
    }

    func testPrimaryRefusalAndLegacyFallback() throws {
        try remote()
        let computer = app.buttons["target-speaker"]
        XCTAssertFalse(computer.exists)
        host.change { $0.targets = .init() }
        XCTAssertTrue(computer.waitForExistence(timeout: 4))
        host.refuseNext = true
        computer.tap()
        let confirm = app.buttons["accept-targets"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertTrue(computer.isSelected)
        XCTAssertFalse(app.buttons["on"].isEnabled)
        XCTAssertFalse(app.buttons["send-start"].exists)
        confirm.tap()
        until("the confirmed pair can start again") { self.app.buttons["on"].isEnabled }
        host.old = true; host.change { _ in }
        until("legacy host, no choices") { !computer.exists && !self.app.buttons["target-pod"].exists }
        XCTAssertEqual(host.commands, ["targets 0 1"])
    }
}
