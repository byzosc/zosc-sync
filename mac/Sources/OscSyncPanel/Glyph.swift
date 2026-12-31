import AppKit
import OscSyncHost
import SwiftUI

/// Keep the two gaps transparent on any menu bar background.
@MainActor public enum Glyph {
    private static let apart = Icon.template(.apart, size: Osc.Size.discSmall)
    private static let together: NSImage = {
        let size = Osc.Size.discSmall
        let image = NSImage(size: .init(width: size, height: size), flipped: false) { rect in
            let radius = rect.width * 9.5 / 24
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: rect.midX - radius, dy: rect.midY - radius))
            let slices = NSBezierPath()
            for (y, h) in [(0, 5), (6, 4), (11, 5)] {
                slices.append(NSBezierPath(rect: NSRect(x: 0, y: CGFloat(y) * size / 16, width: size, height: CGFloat(h) * size / 16)))
            }
            slices.addClip()
            NSColor.black.setFill()
            circle.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
    private static let arrow = Icon.template(.down, size: Osc.Size.discSmall)
    /// While the mark travels across the gap it is drawn only once.
    /// Template images let AppKit apply the right tint on both light and dark desktops.
    static func frame(inSync: Bool, progress t: Double, carried: Bool = false) -> NSImage {
        let disc = image(inSync: inSync)
        if t <= 0 && !carried { return disc }
        let chevron = arrow
        chevron.accessibilityDescription = disc.accessibilityDescription
        if t >= 1 { return chevron }
        let size = disc.size
        let frame = NSImage(size: size, flipped: false) { rect in
            if !carried {
                let inset = 3.6 * t
                disc.draw(in: rect.insetBy(dx: inset, dy: inset), from: .zero,
                          operation: .sourceOver, fraction: 1 - t)
            }
            let inset = (1 - t) * 3 - sin(t * .pi) * 0.8
            let arrowRect = rect.insetBy(dx: inset, dy: inset).offsetBy(dx: 0, dy: (1 - t) * 2.5)
            chevron.draw(in: arrowRect, from: .zero, operation: .sourceOver, fraction: t)
            return true
        }
        frame.isTemplate = true
        frame.accessibilityDescription = disc.accessibilityDescription
        return frame
    }
    public static func image(inSync: Bool) -> NSImage {
        let i = inSync ? together : apart
        i.accessibilityDescription = inSync ? W("ZoscSync, in sync") : W("ZoscSync")
        return i
    }
}
