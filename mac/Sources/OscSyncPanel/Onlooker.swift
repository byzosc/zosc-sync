// 跟这台 Mac 本身打听的几件小事：弹窗有没有人看得见、登录时要不要自己打开
import AppKit
import IOKit.pwr_mgt
import OscSyncHost
import os
import ServiceManagement

/// 弹窗现在有没有人看得见。锁着屏、屏幕睡着、切到了别的用户：看不见。
/// 占满屏幕只算放片、演示、开会、游戏：全屏写东西的人很多，那种照样弹，不然他等到天黑也看不到
@MainActor final class Onlooker {
    private struct Front { var full = false, game = false }
    private let front = OSAllocatedUnfairLock(initialState: Front()); private var tokens: [Any] = []

    init() {
        look(); guard let app = NSApp else { return }
        // 苹果的说法：眼下在用的那个程序要了什么样的屏幕，它变了、换了程序都会通知
        tokens = [app.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in Task { @MainActor in self?.look() } }]
    }
    private func look() {
        guard let app = NSApp else { return }; let full = !app.currentSystemPresentationOptions.isDisjoint(with: [.fullScreen, .hideMenuBar])
        let kind = full ? NSWorkspace.shared.frontmostApplication?.bundleURL.flatMap(Bundle.init(url:))?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String ?? "" : ""
        front.withLock { $0 = Front(full: full, game: kind.contains("game")) }
    }

    /// 随便哪条线程
    nonisolated func away() -> Gate.Away? {
        // CGSSessionScreenIsLocked 没有写在苹果的文档里，锁着的时候才有；哪天没了，就当没锁
        let s = CGSessionCopyCurrentDictionary() as? [String: Any]
        if s?["CGSSessionScreenIsLocked"] as? Bool == true || s?[kCGSessionOnConsoleKey as String] as? Bool == false || CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return .locked }
        let f = front.withLock { $0 }; return f.full && (f.game || Self.keptAwake) ? .fullScreen : nil
    }
    /// 有程序不让屏幕变暗：放片、演示、开会都会这样
    nonisolated static var keptAwake: Bool { var d: Unmanaged<CFDictionary>?; guard IOPMCopyAssertionsStatus(&d) == kIOReturnSuccess, let l = d?.takeRetainedValue() as? [String: Any] else { return false }; return (l[kIOPMAssertPreventUserIdleDisplaySleep as String] as? Int ?? 0) > 0 }
}

/// 登录时打开
public struct LoginItem {
    public var isOn: () -> Bool, set: (Bool) -> Void
    public init(isOn: @escaping () -> Bool, set: @escaping (Bool) -> Void) { self.isOn = isOn; self.set = set }
    /// 真的。人在系统设置里关过它，程序自己开不回来：带他去那一页
    public static var real: LoginItem {
        LoginItem(isOn: { SMAppService.mainApp.status == .enabled }) { on in
            if !on { try? SMAppService.mainApp.unregister(); return }; try? SMAppService.mainApp.register(); if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}
