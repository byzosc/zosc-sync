import SwiftUI
import XCTest
@testable import OscSync

/// Every pair of colors that lies on top of each other somewhere, in light and in dark: 4.5 to 1 for writing, 3 to 1 for marks
final class ContrastTests: XCTestCase {
    private func light(_ c: Color, _ s: UIUserInterfaceStyle) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(c).resolvedColor(with: UITraitCollection(userInterfaceStyle: s)).getRed(&r, green: &g, blue: &b, alpha: &a)
        func part(_ x: CGFloat) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }; return 0.2126 * part(r) + 0.7152 * part(g) + 0.0722 * part(b)
    }
    private func check(_ least: Double, _ on: [(String, Color)], _ under: [(String, Color)]) {
        for s in [UIUserInterfaceStyle.light, .dark] { for (n, c) in on { for (m, d) in under { let x = light(c, s), y = light(d, s), r = (max(x, y) + 0.05) / (min(x, y) + 0.05); XCTAssertGreaterThanOrEqual(r, least, "\(n) on \(m), \(s == .dark ? "dark" : "light")") } } }
    }
    func testWritingCanBeRead() {
        let p = Osc.Paint.self
        check(4.5, [("ink", p.ink)], [("ground", p.ground), ("card", p.card), ("well", p.well), ("fill", p.fill), ("syncFill", p.syncFill), ("alertFill", p.alertFill), ("chosen", p.chosen)])
        check(4.5, [("inkSoft", p.inkSoft)], [("ground", p.ground), ("card", p.card), ("well", p.well), ("fill", p.fill), ("syncFill", p.syncFill)])
        check(4.5, [("onInk", p.onInk)], [("ink", p.ink)]); check(4.5, [("alert", p.alert)], [("ground", p.ground), ("card", p.card), ("alertFill", p.alertFill)])
        check(3, [("inkFaint", p.inkFaint)], [("ground", p.ground), ("card", p.card), ("fill", p.fill), ("syncFill", p.syncFill)]); check(3, [("sync", p.sync), ("rest", p.rest)], [("ground", p.ground)]); check(3, [("sync", p.sync)], [("card", p.card), ("syncFill", p.syncFill)])
    }
}
