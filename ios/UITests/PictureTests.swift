import XCTest

/// Pictures with the device on its side, which tools/shots.sh cannot turn. They end up in the result bundle.
final class PictureTests: XCTestCase {
    func testLandscape() {
        let zh = ProcessInfo.processInfo.environment["OSCSYNC_LANG"] != "en", app = XCUIApplication(); XCUIDevice.shared.orientation = .landscapeLeft; defer { XCUIDevice.shared.orientation = .portrait }
        for (scene, sheet) in [("on", ""), ("missing", ""), ("searching", ""), ("waiting", ""), ("on", "pod"), ("on", "settings")] {
            app.launchEnvironment = ["OSCSYNC_FRESH": "1", "OSCSYNC_SHOW": scene, "OSCSYNC_SHEET": sheet]; app.launchArguments = ["-AppleLanguages", zh ? "(zh-Hans)" : "(en)", "-AppleLocale", zh ? "zh_CN" : "en_US"]; app.launch(); sleep(3)
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "side-\(zh ? "zh" : "en")-\(scene)\(sheet.isEmpty ? "" : "-" + sheet)"; a.lifetime = .keepAlways; add(a)
        }
    }
}
