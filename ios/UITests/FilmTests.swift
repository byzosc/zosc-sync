import XCTest

/// One walk through the app at the pace of a person, while tools/film.sh records the screen. It checks nothing, and does nothing unless it is asked to.
final class FilmTests: XCTestCase {
    func testFilm() throws {
        let env = ProcessInfo.processInfo.environment; try XCTSkipUnless(env["OSCSYNC_FILM"] != nil, "only for tools/film.sh")
        let zh = env["OSCSYNC_FILM"] == "zh-Hans", host = FakeHost(), app = XCUIApplication(); defer { host.stop() }
        func rest(_ s: Double) { usleep(UInt32(s * 1_000_000)) }
        host.warmUp = 1.1; host.door = .ask(code: "0427")
        host.change {
            $0.songs = zh ? ["两道波", "合拍", "慢潮"] : ["Two Waves", "In Step", "Slow Tide"]; $0.title = $0.songs[0]; $0.artist = zh ? "演示乐团" : "Demo Orchestra"; $0.pod = 42; $0.speaker = 28
            $0.outputs = [("a1", zh ? "电脑音箱" : "Computer speakers"), ("a2", zh ? "耳机" : "Headphones")]; $0.pods = [("p1", zh ? "客厅" : "Living room"), ("p2", zh ? "卧室" : "Bedroom")]
        }
        app.launchEnvironment = ["OSCSYNC_FRESH": "1"]; app.launchArguments = ["-AppleLanguages", zh ? "(zh-Hans)" : "(en)", "-AppleLocale", zh ? "zh_CN" : "en_US"]; app.launch(); rest(3)
        try host.start(name: zh ? "书房" : "Study"); _ = app.staticTexts["code"].waitForExistence(timeout: 12); rest(3); host.answer(true)
        _ = app.buttons["on"].waitForExistence(timeout: 5); rest(1.5); app.buttons["on"].tap(); rest(5)
        app.buttons["next"].tap(); rest(2); app.buttons["next"].tap(); rest(2); app.buttons["prev"].tap(); rest(2)
        let bar = app.sliders["podvol"], link = app.descendants(matching: .any)["link"].firstMatch
        func pull(_ a: Double, _ b: Double) { bar.coordinate(withNormalizedOffset: CGVector(dx: a, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: b, dy: 0.5)), withVelocity: 120, thenHoldForDuration: 0.4); rest(1) }
        pull(0.42, 0.52); pull(0.52, 0.34); link.tap(); rest(2.5); pull(0.34, 0.58); link.tap(); rest(2.5) // both, both, apart, only one, together again
        host.change { $0.phase = "connecting"; $0.trouble = "homepod_lost" }; rest(3.5); host.change { $0.phase = "on"; $0.trouble = nil }; rest(3)
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap(); rest(2.5); app.buttons["close"].tap(); rest(1.5); app.buttons["off"].tap(); rest(2.5)
    }
}
