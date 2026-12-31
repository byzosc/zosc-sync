import AppKit
import OscSyncHost
import OscSyncPanel
import OscSyncShared
import SwiftUI

private final class NoTap: SoundTap {
    var onRate: (Int) -> Void = { _ in }
    var beat: Int64 { Clock.nanos() }
    func begin(mute: Bool, _ got: @escaping (Stereo) -> Void) throws -> Int { exit(12) }
    func stop() {}
}

private final class NoFinder: HostSearch {
    var onFound: ([HostFinder.Host]) -> Void = { _ in }
    var onStatus: (HostFinder.Status) -> Void = { _ in }
    func start() {}
    func stop() {}
}

// Invoke the buttons' navigation callbacks inside a hidden native panel.
// No foreground clicks, discovery, microphone or playback.
@main @MainActor struct PanelNavigation {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let suite = "oscsync-nav-\(UUID().uuidString)"
        let box = UserDefaults(suiteName: suite)!
        defer { box.removePersistentDomain(forName: suite) }
        let mac = MacHost(settings: box, world: .init(
            outputs: { [] }, speaker: { _ in throw HostError("") },
            volume: { _ in nil }, setVolume: { _, _ in }, pods: { _, _ in [] },
            scan: {}, own: { throw HostError("") }))
        let source = MacSource(keeper: HostKeeper(rate: 48000, name: "", finder: NoFinder()), tap: NoTap())
        let m = Model(settings: box, mac: mac, source: source, finder: NoFinder(),
                      login: .init(isOn: { true }, set: { _ in }))
        let outputs = [["id":"1", "name":"Speaker", "on":true] as [String:Any]]
        let state = HostState(["phase":"on", "latency":22050, "speakerVolume":45, "podVolume":36,
            "linked":true, "outputs":outputs, "pods":outputs, "pod":"Room",
            "targets":["speaker":true, "pod":true], "mute":false, "offset":230, "offsetAuto":250,
            "receivers":[["id":"ac000001", "name":"Receiver", "on":true, "volume":25]], "canRoute":true])
        func pose(_ open: Bool) {
            m.pose(on: true, place: .here, face: Face(.lock, "Test"), state: state,
                   open: open, guests: "Test", live: true, builtIn: true)
        }
        pose(true)
        let item = NSStatusBar.system.statusItem(withLength: 0)
        item.isVisible = false
        defer { NSStatusBar.system.removeStatusItem(item) }
        guard let b = item.button, let screen = NSScreen.main else { exit(2) }
        let host = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 2,
                            width: 30, height: 22), styleMask: .borderless, backing: .buffered, defer: true)
        host.contentView?.addSubview(b)
        let motion = MenuMotion()
        let route = Panel.Navigation()
        var launcher: PanelLauncher!
        var sizes = [CGFloat]()
        launcher = PanelLauncher(present: { _ in }) {
            PanelLauncher.controller(m, motion: motion, navigation: route, quit: { exit(11) }) { size in
                sizes.append(size.height)
                launcher.measure(size)
            }
        }
        launcher.attach(b)
        launcher.open()
        guard let panel = launcher.panel, let view = panel.contentView else { exit(3) }
        let initialWindows = Set(app.windows.map(ObjectIdentifier.init))
        let initialHeight = panel.frame.height
        let top = panel.frame.maxY, left = panel.frame.minX
        var drift: CGFloat = 0
        var heights = [CGFloat]()
        func settle(_ sec: Double) {
            let end = Date(timeIntervalSinceNow: sec)
            repeat {
                panel.layoutIfNeeded()
                view.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.008))
                drift = max(drift, abs(panel.frame.maxY - top), abs(panel.frame.minX - left))
                if heights.last != panel.frame.height { heights.append(panel.frame.height) }
            } while Date() < end
        }
        settle(0.2)
        print("initial height \(initialHeight) settled \(panel.frame.height) width \(panel.frame.width)")
        guard initialHeight > 0, initialHeight == panel.frame.height, panel.frame.width == 340 else { exit(4) }
        let mixerHeight = panel.frame.height
        var actions = 0, repeated = 0
        for i in 0..<8 {
            panel.appearance = NSAppearance(named: i.isMultiple(of: 2) ? .aqua : .darkAqua)
            settle(0.045)
            var settingsHeight: CGFloat = 0
            let detail: Panel.Page = (i / 2).isMultiple(of: 2) ? .pod : .computer
            let steps: [(Panel.Page, () -> Void)] = [
                (.settings, { route.open(.settings) }), (detail, { route.open(detail) }),
                (.settings, route.back), (.main, route.back), (detail, { route.open(detail) }), (.main, route.back),
                (.devices, { route.open(.devices) }), (.main, route.back)
            ]
            for (step, (target, action)) in steps.enumerated() {
                sizes.removeAll()
                let start = panel.frame.height
                heights = [start]
                action()
                settle(0.14)
                guard route.page == target else { print("wrong destination", target); exit(5) }
                let height = panel.frame.height
                if step == 0 { settingsHeight = height }
                if target == .settings && (height == mixerHeight || height != settingsHeight) {
                    print("settings did not resize or failed to return", heights); exit(6)
                }
                if target == .main && height != mixerHeight { print("mixer drift", heights); exit(6) }
                let samples = sizes.count
                settle(0.065)
                if panel.frame.height != height || sizes.count > samples || heights.count > 2 {
                    repeated += 1
                    print("unstable", target, heights, sizes)
                }
                if i == 0 || i == 2 { print(target, heights, "measurements", sizes.count) }
                guard height > 100, height < screen.visibleFrame.height, !panel.isVisible, !app.isActive else {
                    print("invalid panel bounds or visibility"); exit(7)
                }
                actions += 1
            }
        }
        // Only change the mock snapshot. Do not invoke the actual sharing
        // switch, which would touch permissions and start a listener.
        route.open(.settings)
        settle(0.2)
        let expanded = panel.frame.height
        var collapsed: CGFloat?
        for step in 0..<12 {
            let open = !step.isMultiple(of: 2)
            heights = [panel.frame.height]
            pose(open)
            settle(0.18)
            let h = panel.frame.height
            if !open && collapsed == nil { collapsed = h }
            settle(0.08)
            guard !app.isActive, !panel.isVisible, route.page == .settings,
                  h == panel.frame.height, heights.count <= 2, h == (open ? expanded : collapsed) else {
                print("unstable settings content", step, heights); exit(9)
            }
        }
        print("12 simulated settings changes, heights", collapsed ?? 0, expanded)
        route.back()
        route.open(.devices)
        settle(0.2)
        guard route.page == .devices, panel.frame.height < expanded else { exit(10) }
        var deviceHeights = [Bool: CGFloat]()
        for step in 0..<12 {
            let shared = !step.isMultiple(of: 2)
            heights = [panel.frame.height]
            pose(shared)
            settle(0.18)
            let h = panel.frame.height
            settle(0.08)
            guard !app.isActive, !panel.isVisible, route.page == .devices,
                  !mac.isOpen, !mac.wantsGuests, !mac.sync.receiving, !mac.sync.wanted,
                  h == panel.frame.height, heights.count <= 2, (deviceHeights[shared] ?? h) == h else {
                print("unstable devices content", step, heights); exit(11)
            }
            deviceHeights[shared] = h
        }
        route.back()
        settle(0.2)
        guard route.page == .main, panel.frame.height == mixerHeight else { exit(13) }
        for _ in 0..<5 {
            route.open(.settings)
            settle(0.08)
            launcher.dismiss()
            launcher.open()
            settle(0.08)
            guard launcher.panel === panel, route.page == .settings,
                  !panel.isVisible, !app.isActive,
                  !app.windows.contains(where: { !initialWindows.contains(ObjectIdentifier($0)) && $0.styleMask.contains(.titled) })
            else { exit(14) }
            route.back()
            settle(0.08)
        }
        print("PASS 5 settings reopen cycles in one panel, no extra titled window")
        print("12 simulated devices changes, no listener, no join, no playback")
        launcher.dismiss()
        print("native navigation actions \(actions), max drift \(drift) pt, unstable landings \(repeated)")
        if drift != 0 || repeated > 0 { exit(8) }
    }
}
