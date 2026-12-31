import AppKit
import QuartzCore

/// A borderless nonactivating panel is anchored to the status item. There is
/// just one surface from the top edge to the bottom, with no popover arrow.
@MainActor final class MenuPanel: NSPanel {
    var dismiss: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { dismiss() }
}

@MainActor final class PanelLauncher: NSObject, NSWindowDelegate {
    private let makeContent: @MainActor () -> NSViewController
    private weak var button: NSStatusBarButton?
    private let present: @MainActor (MenuPanel) -> Void
    private(set) var panel: MenuPanel?
    private(set) var shown = false
    private var outside: Any?
    private var pinnedButton: NSRect?
    private var pendingSize: NSSize?
    var onVisibility: (Bool) -> Void = { _ in }

    init(present: @escaping @MainActor (MenuPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
         makeContent: @escaping @MainActor () -> NSViewController) {
        self.present = present
        self.makeContent = makeContent
    }

    func attach(_ button: NSStatusBarButton) {
        self.button = button
        button.target = self
        button.action = #selector(toggle(_:))
        button.sendAction(on: .leftMouseUp)
    }

    @objc private func toggle(_ sender: NSStatusBarButton) {
        if shown { dismiss() } else { open() }
    }

    static func position(in screen: NSRect, size: NSSize, center: CGFloat, below top: CGFloat) -> NSPoint {
        let inset = max(0, min(8, (screen.width - size.width) / 2))
        let left = min(screen.maxX - inset - size.width, max(screen.minX + inset, center - size.width / 2))
        return NSPoint(x: left.rounded(), y: min(top, screen.maxY).rounded() - 6)
    }

    private func anchor(_ panel: MenuPanel, size: NSSize? = nil) {
        guard let button, let host = button.window, let screen = host.screen ?? NSScreen.main else { return }
        let rect = pinnedButton ?? host.convertToScreen(button.convert(button.bounds, to: nil))
        pinnedButton = rect
        let point = Self.position(in: screen.visibleFrame, size: size ?? panel.frame.size, center: rect.midX, below: rect.minY)
        let next = size ?? panel.frame.size
        let frame = NSRect(x: point.x, y: point.y - next.height, width: next.width, height: next.height)
        guard frame != panel.frame else { return }
        // Resizing and restoring the anchor in two transactions produces a
        // flash above the panel when a taller page replaces a shorter one.
        panel.setFrame(frame, display: true, animate: false)
        panel.invalidateShadow()
    }

    func open() {
        guard !shown, button?.window != nil else { return }
        if panel == nil {
            let content = makeContent()
            let p = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.isMovable = false
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.level = .statusBar
            p.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
            p.animationBehavior = .none
            p.contentViewController = content
            p.setContentSize(content.view.fittingSize)
            p.dismiss = { [weak self] in self?.dismiss() }
            p.delegate = self
            panel = p
        }
        guard let panel else { return }
        pinnedButton = nil
        shown = true
        panel.layoutIfNeeded()
        // The first fittingSize can include an extra line before SwiftUI
        // knows the final text width. Use its settled size before the fade.
        panel.contentView?.layoutSubtreeIfNeeded()
        if let size = pendingSize {
            pendingSize = nil
            resize(size)
        } else {
            anchor(panel)
        }
        onVisibility(true)
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        present(panel)
        guard panel.isVisible else { return }
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.21
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
        // Only while visible. No key monitoring, activation, or event capture.
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    // SwiftUI may measure both the outgoing and incoming page before the
    // next run-loop turn. Apply only the last valid measurement.
    func measure(_ size: NSSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let queued = pendingSize != nil
        pendingSize = size
        if queued { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let next = self.pendingSize else { return }
            self.pendingSize = nil
            self.resize(next)
        }
    }

    func resize(_ size: NSSize) {
        guard let panel, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let next = NSSize(width: ceil(size.width), height: ceil(size.height))
        if shown { anchor(panel, size: next) }
        else if next != panel.frame.size { panel.setContentSize(next) }
    }

    func windowDidResize(_ notification: Notification) {
        if shown, let panel { anchor(panel) }
    }

    @objc private func spaceChanged(_ notification: Notification) { dismiss() }

    func dismiss() {
        guard shown else { return }
        shown = false
        if let outside { NSEvent.removeMonitor(outside); self.outside = nil }
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        panel?.orderOut(nil)
        onVisibility(false)
    }
}
