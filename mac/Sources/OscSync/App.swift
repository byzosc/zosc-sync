// 同响 ZoscSync Mac 版：菜单栏小程序。把 Mac 的声音传给家里接着音箱的电脑，或者让这台 Mac 自己当主机，跟 HomePod 一起响。
import Accessibility
import AppKit
import Combine
import OSLog
import OscSyncPanel
import OscSyncHost
import OscSyncShared
import SwiftUI

// The status panel owns its settings page. Registering a SwiftUI Settings
// scene also gives macOS an independent window to open and restore.
@main @MainActor enum OscSyncApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = Delegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor enum Live {
    static let events = MacEvents()
    static let model = Model(fixed: Bundle.main.object(forInfoDictionaryKey: "OscSyncHost") as? String, source: MacSource(keeper: .init(rate: 48000, name: Host.current().localizedName ?? "Mac"), events: events), events: events, login: .real)
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    private var card: NSPanel?, status: NSStatusItem?, icon: AnyCancellable?
    private var discovery: AnyCancellable?
    private var started = false
    private let motion = MenuMotion()
    private lazy var launcher: PanelLauncher = PanelLauncher { [unowned self] in
        self.start()
        return PanelLauncher.controller(Live.model, motion: self.motion, quit: { NSApp.terminate(nil) }) { [weak self] size in
            self?.launcher.measure(size)
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status = item
        if let button = item.button {
            button.image = Glyph.image(inSync: false)
            button.toolTip = W("ZoscSync")
            motion.attach(button)
            launcher.onVisibility = { [weak self] in self?.motion.present($0) }
            launcher.attach(button)
        }
        // A silent development relaunch must not start discovery, the host or
        // audio listeners until the user actually opens the menu.
        if CommandLine.arguments.contains("--defer-discovery") { return }
        start()
        if Live.model.fresh && !CommandLine.arguments.contains("--background") { launcher.open() }
    }

    private func start() {
        guard !started else { return }
        started = true
        let m = Live.model; m.ask = { [weak self] v in self?.show(v) }; m.askDone = { [weak self] v, why in self?.done(v, why) }; m.begin()
        // 只记面板是否拿到了设备，不记录名称、地址或标识。
        discovery = m.$hosts.map { !$0.isEmpty }.combineLatest(m.$state.map { !($0.pods ?? []).isEmpty })
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .sink { computer, pod in
                Logger(subsystem: "com.zosc.oscsync", category: "discovery")
                    .notice("Panel devices computer=\(computer, privacy: .public) airplay=\(pod, privacy: .public)")
            }
        icon = m.$face.map { $0.mood == .lock }.removeDuplicates().sink { [weak self] synced in
            self?.motion.aligned(synced)
        }
    }
    func applicationWillTerminate(_ n: Notification) {
        guard started else { return }
        Live.model.source.stop()
        Live.model.mac.quit()
    }
    /// 已经开着又点了一次 App：图标可能被刘海挡住、被别的图标挤没了，直接把面板打开
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { launcher.open(); return false }

    // MARK: 右上角问要不要允许的小卡片，浮在最上面，但不抢正在打字的窗口

    @MainActor private func show(_ v: Gate.Visitor, gone: Gate.End? = nil) {
        if gone == nil { close() } // 上一张的延时收起不能关掉新来的
        let p = card ?? NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        if card == nil {
            p.level = .statusBar; p.isFloatingPanel = true; p.hidesOnDeactivate = false; p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true; p.isReleasedWhenClosed = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
        }
        let m = Live.model
        let content = NSHostingView(rootView: AskCard(v, gone: gone) { yes in if gone != nil { self.close() } else { m.answer(v, yes) } }.frame(width: Osc.Size.panel).background(Osc.Paint.card).environment(\.locale, Tongue.locale))
        content.safeAreaRegions = []; p.contentView = content
        p.setContentSize(content.fittingSize); if let s = NSScreen.main?.visibleFrame { p.setFrameTopLeftPoint(NSPoint(x: s.maxX - p.frame.width - Osc.Space.s12, y: s.maxY - Osc.Space.s12)) }; p.orderFrontRegardless(); card = p
        if gone == nil { AccessibilityNotification.Announcement(AskCard.announcement(v)).post() }
    }
    @MainActor private func close() { card?.close(); card = nil }
    /// 点过了、过会儿重新问的就收；对方自己不等了，先说一声再收
    @MainActor private func done(_ v: Gate.Visitor, _ why: Gate.End) {
        guard card != nil else { return }; if why == .answered || why == .away { close(); return }; show(v, gone: why); let p = card; DispatchQueue.main.asyncAfter(deadline: .now() + (why == .late ? Osc.Wait.toast * 5 : Osc.Wait.hint)) { if self.card === p { self.close() } }
    }
}
