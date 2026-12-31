// 没连好的时候，到底是哪一种。判断只看枚举；中文在 text 里，要别的语言就按枚举自己翻
import Foundation

public enum Trouble: Equatable {
    /// 没网
    case offline
    /// 系统没让用本地网络（或者弹窗还没点）
    case denied
    /// 正在找
    case searching
    /// 找了一阵没找到。host：指定了要找的那台时，它叫什么
    case notFound(host: String?)
    case connecting(host: String)
    /// 电脑在，但上面的同响没在跑
    case notRunning(host: String)
    /// 连不上：关机了，或者不在一个网里
    case unreachable(host: String)
    /// 等电脑那边点允许。say 是主机的原话，code 是两边都显示的号码；没有号码就是还没问到你，why 是它在等什么（旧主机不说）
    case waiting(say: String, code: String?, why: Hold? = nil)
    /// 没点允许，或者允许被收回了。why：主机说了是哪一种才有
    case notAllowed(say: String, why: Refusal? = nil)
    /// 主机主动停的，不会自己重连
    case ended(why: Ending, say: String)
    /// 版本对得上，却接了就挂：从它不认的网来的，或者连的人太多
    case turnedAway(host: String)
    /// 主机上的同响太旧
    case hostTooOld(host: String)
    /// 这个 App 太旧
    case appTooOld
    /// 用着用着断了，正在重连
    case lost(host: String)

    public enum Ending: Equatable { case replaced, turnedOff, failed }

    /// 正在问别的设备；它锁着屏；有东西占满了它的屏幕（放片、游戏）。过去了它自己就会问
    public enum Hold: String { case queue, locked, fullScreen = "full_screen" }

    /// 点了不允许；没人点；问了好几次都没人理，先不问了（扫它屏幕上的二维码还进得去）；不收新设备
    public enum Refusal: String { case refused, expired, many, closed }

    /// 该给什么按钮
    public enum Remedy: Equatable { case openSettings, retry, pickHost, updateHost, updateApp }

    /// 会自己好，不用人管
    public var passing: Bool { switch self { case .searching, .connecting, .lost: return true; default: return false } }

    /// 不会自己再试了，要人来决定
    public var final: Bool { switch self { case .notAllowed, .ended, .hostTooOld, .appTooOld: return true; default: return false } }

    public var remedy: Remedy? {
        switch self {
        case .searching, .connecting, .waiting: return nil
        case .denied: return .openSettings
        case .notFound(let h): return h == nil ? .retry : .pickHost
        case .offline, .notRunning, .unreachable, .turnedAway, .notAllowed, .ended, .lost: return .retry
        case .hostTooOld: return .updateHost
        case .appTooOld: return .updateApp
        }
    }

    public var text: String {
        switch self {
        case .offline: return "现在没有网络，连上就会自己接着来"
        case .denied: return "同响要用本地网络才找得到电脑。在弹窗里点允许，或者去设置里打开"
        case .searching: return "正在找家里的电脑…"
        case .notFound(let h): return h.map { "没找到「\($0)」。看看它开着没有，或者换一台" } ?? "没找到电脑。看看电脑开着没有、同响在不在跑、是不是连着同一个网"
        case .connecting(let h): return "正在连「\(h)」…"
        case .notRunning(let h): return "「\(h)」开着，但上面的同响没在跑，去打开它"
        case .unreachable(let h): return "连不上「\(h)」：可能关机了、同响没在跑，或者不在同一个网里"
        case .turnedAway(let h): return "「\(h)」不接受这边的连接：要在同一个家里的网上，或者都连着 Tailscale"
        case .waiting(let s, let c, let w):
            if !s.isEmpty { return s }
            switch w { case .queue?: return "电脑正在问另一台设备，等一下"; case .locked?: return "电脑锁着，解锁以后就会问"; case .fullScreen?: return "电脑正在全屏，退出全屏以后就会问"; case nil: return "去电脑上点一下「允许」" + (c.map { "，号码 \($0)" } ?? "") }
        case .notAllowed(let s, let w):
            if !s.isEmpty { return s }
            switch w { case .refused?: return "电脑上点了不允许"; case .expired?: return "电脑上没人点允许"; case .many?: return "电脑上先不问新设备了，扫它屏幕上的二维码可以直接连"; case .closed?: return "那台电脑现在不收新设备"; case nil: return "电脑上没点允许" }
        case .ended(let w, let s): return !s.isEmpty ? s : w == .replaced ? "别的设备接过去放了" : w == .failed ? "电脑那边放不了" : "电脑那边停了"
        case .hostTooOld(let h): return "「\(h)」上的同响太旧了，先在那台电脑上更新"
        case .appTooOld: return "这边的同响太旧了，更新一下再连"
        case .lost(let h): return "跟「\(h)」断开了，正在重连…"
        }
    }
}

public extension Trouble.Remedy {
    var label: String {
        switch self {
        case .openSettings: return "去设置里打开"
        case .retry: return "再试一次"
        case .pickHost: return "换一台"
        case .updateHost: return "怎么更新"
        case .updateApp: return "去更新"
        }
    }
}
