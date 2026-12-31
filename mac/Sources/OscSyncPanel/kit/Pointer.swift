#if os(macOS)
import AppKit
import SwiftUI

/// Tells when the pointer is over it, and lets every click through. For the veil of design/parts.md: 5% while the pointer is there, 10% while the button is down
struct Pointer: NSViewRepresentable {
    let over: (Bool) -> Void
    func makeNSView(context: Context) -> Sense { Sense() }
    func updateNSView(_ v: Sense, context: Context) { v.over = over }

    final class Sense: NSView {
        var over: (Bool) -> Void = { _ in }
        override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)) }
        override func mouseEntered(with e: NSEvent) { over(true) }
        override func mouseExited(with e: NSEvent) { over(false) }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
}
#endif
