import SwiftUI
import XCTest
@testable import OscSync

/// The screens at sizes the simulators at hand don't have: the smallest iPhones, both displays of iPhone Duo, iPad split view.
/// Nothing may stick out sideways. With OSCSYNC_PICTURES=<folder> (TEST_RUNNER_OSCSYNC_PICTURES for xcodebuild) the pictures are saved there.
@MainActor
final class LayoutTests: XCTestCase {
    struct Size { let name: String, w: CGFloat, h: CGFloat, wide: UIUserInterfaceSizeClass, tall: UIUserInterfaceSizeClass }
    static let sizes = [
        Size(name: "se", w: 320, h: 568, wide: .compact, tall: .regular), Size(name: "mini", w: 375, h: 812, wide: .compact, tall: .regular), Size(name: "phone-landscape", w: 874, h: 402, wide: .compact, tall: .compact),
        Size(name: "duo-outer", w: 466, h: 678, wide: .compact, tall: .regular), Size(name: "duo-outer-landscape", w: 678, h: 466, wide: .compact, tall: .compact), Size(name: "duo-inner", w: 669, h: 951, wide: .regular, tall: .regular), Size(name: "duo-inner-landscape", w: 951, h: 669, wide: .regular, tall: .regular),
        Size(name: "ipad-third", w: 375, h: 1032, wide: .compact, tall: .regular), Size(name: "ipad-half", w: 688, h: 1032, wide: .regular, tall: .regular), Size(name: "ipad-13", w: 1376, h: 1032, wide: .regular, tall: .regular),
    ]

    func testNothingSticksOut() async throws {
        let out = ProcessInfo.processInfo.environment["OSCSYNC_PICTURES"]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for size in Self.sizes { for (what, text) in [("on", UIContentSizeCategory.large), ("long", .large), ("on", .accessibilityExtraLarge), ("waiting", .accessibilityExtraLarge), ("notfound", .large), ("sending", .large), ("missing", .large), ("many", .large)] {
            let remote = Remote(keeper: HostKeeper(name: "", finder: ConnectionTests.Search(), path: ConnectionTests.Network())), (k, send, mood) = Scenes.make(what); remote.pose(k, send, mood: mood)
            let page = UIHostingController(rootView: RootView().environment(remote)), box = UIViewController(), window = UIWindow(windowScene: scene); window.frame = CGRect(x: 0, y: 0, width: size.w, height: size.h)
            box.addChild(page); box.view.addSubview(page.view); page.view.frame = window.bounds; page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]; page.didMove(toParent: box)
            page.traitOverrides.horizontalSizeClass = size.wide; page.traitOverrides.verticalSizeClass = size.tall; page.traitOverrides.preferredContentSizeCategory = text
            window.rootViewController = box; window.isHidden = false; window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(120))
            let name = "\(size.name)-\(what)\(text == .large ? "" : "-big")"
            if let s = scroll(in: page.view) { 
                XCTAssertLessThanOrEqual(s.contentSize.width, s.bounds.width + 0.5, "\(name): wider than the screen")
                // On an ordinary phone everything is there at once, nobody has to scroll to stop the music
                if text == .large, size.wide == .compact, size.tall == .regular, size.h > 700 { XCTAssertLessThanOrEqual(s.contentSize.height, s.bounds.height - s.adjustedContentInset.top - s.adjustedContentInset.bottom + 0.5, "\(name): has to be scrolled") }
            } else { XCTFail("\(name): no scroll view") }
            if let out {
                let f = UIGraphicsImageRendererFormat(); f.scale = 1; let png = UIGraphicsImageRenderer(bounds: window.bounds, format: f).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true); try png.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
            }
            window.isHidden = true; window.rootViewController = nil
        } }
    }

    private func scroll(in v: UIView) -> UIScrollView? { if let s = v as? UIScrollView { return s }; for c in v.subviews { if let s = scroll(in: c) { return s } }; return nil }
}
