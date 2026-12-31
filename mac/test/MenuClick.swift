// Exercise a private status button. Never order the panel onto the desktop.
import AppKit

@main @MainActor struct MenuClick {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: 0)
        item.isVisible = false
        defer { NSStatusBar.system.removeStatusItem(item) }
        guard let button = item.button else { fatalError("No status button") }
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 30, height: 24),
                            styleMask: .borderless, backing: .buffered, defer: true)
        // A private, hidden stand-in lets us move the status item between
        // layout passes without changing a user's menu bar.
        host.contentView?.addSubview(button)
        if let screen = NSScreen.main {
            host.setFrameOrigin(.init(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 28))
        }
        var builds = 0, opens = 0
        let launcher = PanelLauncher(present: { _ in opens += 1 }) {
            builds += 1
            let controller = NSViewController()
            controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 382))
            return controller
        }
        var events = [Bool]()
        launcher.onVisibility = { events.append($0) }
        launcher.attach(button)
        precondition(button.target === launcher && button.action != nil && builds == 0)
        for _ in 0..<3 {
            button.performClick(nil)
            precondition(launcher.shown)
            button.performClick(nil)
            precondition(!launcher.shown)
        }
        launcher.open()
        launcher.open()
        guard let p = launcher.panel else { fatalError("no panel") }
        precondition(launcher.shown && opens == 4)
        precondition(!p.styleMask.contains(.titled) && !p.styleMask.contains(.closable))
        precondition(p.styleMask.contains(.nonactivatingPanel) && !p.isOpaque && !p.isMovable)
        launcher.resize(NSSize(width: 340, height: 512))
        precondition(p.frame.height == 512)
        p.cancelOperation(nil)
        button.performClick(nil)
        precondition(launcher.shown && builds == 1 && opens == 5)
        precondition(events == [true, false, true, false, true, false, true, false, true])
        for left in [-1440.0, 0, 1440] {
            let screen = NSRect(x: left, y: 70, width: 1280, height: 700)
            for center in [screen.minX, screen.midX, screen.maxX] {
                let point = PanelLauncher.position(in: screen, size: p.frame.size, center: center, below: screen.maxY)
                let frame = NSRect(x: point.x, y: point.y - p.frame.height, width: p.frame.width, height: p.frame.height)
                precondition(screen.contains(frame))
                if center == screen.midX { precondition(frame.midX == center) }
            }
        }
        let top = p.frame.maxY, left = p.frame.minX
        let stable = host.frame.origin
        var drift: CGFloat = 0
        for step in 0..<60 {
            // Switching pages must not chase a freshly measured status icon.
            host.setFrameOrigin(NSPoint(x: stable.x + CGFloat(step % 3), y: stable.y - CGFloat(step % 5)))
            let h: CGFloat = step.isMultiple(of: 2) ? 384 : 626
            launcher.resize(.init(width: 340, height: h))
            precondition(p.frame.height == h)
            drift = max(drift, abs(p.frame.maxY - top), abs(p.frame.minX - left))
        }
        print("60 page changes, maximum origin drift: \(drift) pt")
        if drift != 0 { launcher.dismiss(); exit(7) }
        launcher.dismiss()
        launcher.measure(.init(width: 340, height: 520))
        launcher.measure(.init(width: 340, height: 404.5))
        launcher.measure(.init(width: 340, height: CGFloat.nan))
        launcher.open()
        precondition(p.frame.height == 405, "apply the final valid measurement before showing the panel")
        precondition(p.frame.maxY == top - 4, "a new menu opening must remeasure the button")
        launcher.dismiss()
        precondition(!app.isActive && !host.isVisible && !p.isVisible)
        print("PASS: 3 toggle cycles, reopen, Escape, resize and nine placements")
    }
}
