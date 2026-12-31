// 现在怎么样：圆盘站成什么样、两句话、最多两个按钮。只看状态算出来，不碰界面，好测。样子见 design/parts.md 第 2、6 节，跟 windows/sync/Face.cs 一个意思
import Foundation
import OscSyncHost
import OscSyncShared

/// 光看这一刻的状态不知道、要一路记着的事
public struct Told {
    /// 齐着：误差小于 0.5 毫秒就算。齐了以后偏一下、量不到一下不算散，连着三秒都这样才算
    private(set) var inStep = false
    /// 多少秒了：放不下去；该放却没齐；没有声音进来
    private(set) var bad = 0.0, loose = 0.0, hush = 0.0
    private var badAt: Double?, looseAt: Double?, hushAt: Double?
    /// 每次拿到状态都看一眼。now：秒，只管差多久
    mutating func see(_ s: HostState, now: Double) {
        func go(_ t: inout Double?, _ on: Bool) -> Double { if !on { t = nil; return 0 }; if t == nil { t = now }; return now - t! }
        let ok = s.phase == .on && s.err.map { abs($0) < Osc.Slip.lockedMs } ?? false
        bad = go(&badAt, s.trouble != nil); loose = go(&looseAt, s.phase != .off && s.trouble == nil && !ok); hush = go(&hushAt, s.phase == .on && s.level < 0.0005)
        inStep = ok || inStep && s.phase == .on && loose < Osc.Slip.looseFor
    }
    public init() {}
    /// 画样子、测试时直接摆好
    public init(inStep: Bool, bad: Double = 0, loose: Double = 0) { self.inStep = inStep; self.bad = bad; self.loose = loose }
}

public struct Face: Equatable {
    /// fault：坏的是哪几片
    public enum Mood: Equatable { case off, seek, knock, drift, lock, fault([Int]) }
    /// 按钮按下去做什么。pick：去换一个音箱，pod 说的是哪一头的
    public enum Act: Equatable { case tryNow, tryAgain, again, askAgain, localNetwork, recording, microphone, homeApp, download, pick(pod: Bool), only, here, stop, later, fine }

    public var mood: Mood, title: String, note: String
    /// 一个主要的，最多再加一个只有字的
    public var first: Act?, second: Act?
    /// 两边屏幕上都有的四位号码
    public var code: String?
    /// 差多少毫秒，自己占一行，数字用自己的字
    public var apart: Double?
    /// 占满整个面板（在找、出错）；不然圆盘在左、话在右，下面照常是音箱条
    public var whole: Bool
    /// HomePod 那条第二行写什么：还在找、在连的时候
    public var joining: String?
    public init(_ mood: Mood, _ title: String, _ note: String = "", first: Act? = nil, second: Act? = nil, code: String? = nil, apart: Double? = nil, whole: Bool = false, joining: String? = nil) { self.mood = mood; self.title = title; self.note = note; self.first = first; self.second = second; self.code = code; self.apart = apart; self.whole = whole; self.joining = joining }

    /// 圆盘上第一片是电脑（或这台 Mac）的音箱，第二片是 HomePod
    static let computer = 0, pod = 1
    /// 占满一屏的报错：上面那片是自己，下面是对方，坏的总是下面那片
    static func fault(_ title: String, _ note: String, _ first: Act?, _ second: Act? = nil) -> Face { Face(.fault([1]), title, note, first: first, second: second, whole: true) }
    /// 主界面上坏的是第几条
    var broken: Int? { if case .fault(let k) = mood, !whole { return k.first }; return nil }

    /// 主机报来的话：跟界面是同一种语言才照着说，不然返回空的，照短码自己说。lang：再见那行、旧主机没有，看有没有汉字
    static func readable(_ s: String, _ lang: String? = nil) -> String { (lang ?? (s.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } ? "zh" : "en")) == Tongue.code ? s : "" }
    /// 两句接成一段：英文中间空一格
    private static func join(_ a: String, _ b: String) -> String { a.isEmpty || b.isEmpty ? a + b : a + (Tongue.code == "zh" ? "" : " ") + b }
    /// 名字加引号。at：放在句子开头还是中间
    private static func who(_ n: String, start: Bool = true) -> String { n.isEmpty ? start ? W("The other speaker") : W("the other speaker") : W("“\(n)”") }
    /// 那台电脑：这台 Mac 自己也是电脑，叫得出名字就叫名字
    private static func pc(_ n: String, start: Bool = false) -> String { n.isEmpty ? start ? W("The computer") : W("the computer") : W("“\(n)”") }

    // MARK: 没连上那台电脑

    /// lostFor：断了多少秒。host：那台电脑叫什么。on：还在自己试；false 就是已经不试了
    public static func of(_ t: Trouble, lostFor: Double = 0, host: String = "", on: Bool = true) -> Face {
        let a = pc(host, start: true), b = pc(host)
        switch t {
        case .searching: return Face(.seek, W("Looking for your computer"), W("Open ZoscSync on the computer, on the same network as this Mac"), whole: true)
        case .connecting(let h): return Face(.drift, W("Connecting to “\(h)”"), whole: true)
        case .waiting(_, let code?, _): return Face(.knock, W("Click Allow on \(b)"), W("It shows the same number. You only do this once"), code: code, whole: true)
        case .waiting(_, nil, .locked?): return Face(.knock, W("\(a) is locked"), W("Unlock it, and it asks about this Mac"), whole: true)
        case .waiting(_, nil, .fullScreen?): return Face(.knock, W("Something fills the screen of \(b)"), W("It asks about this Mac as soon as that is over"), whole: true)
        case .waiting: return Face(.knock, W("\(a) is asking about another device"), W("This Mac is next"), whole: true)
        case .lost(let h) where lostFor < Osc.Wait.lost: return Face(.drift, W("Reconnecting…"), W("\(who(h)) isn’t responding"))
        case .lost(let h): return fault(W("Lost “\(h)”"), W("It may be asleep or on another network. It’ll reconnect on its own"), .tryNow)
        case .offline: return fault(W("You’re offline"), W("The search continues once you’re back online"), .tryNow)
        case .denied: return fault(W("ZoscSync can’t see your network"), W("Turn on ZoscSync in System Settings > Privacy & Security > Local Network"), .localNetwork, on ? .stop : .later)
        // 它一直在找，所以不给「再找一次」：能做的是放到这台 Mac，或者不找了
        case .notFound(nil): return Face(.off, W("No computer found"), W("Is ZoscSync open on it? Are both on the same network?"), first: .here, second: on ? .stop : .later, whole: true)
        case .notFound(let h?): return Face(.off, W("“\(h)” isn’t there"), W("It may be asleep, or on another network"), first: .here, second: on ? .stop : .later, whole: true)
        case .notRunning(let h): return fault(W("ZoscSync isn’t running on “\(h)”"), W("Open it there and this connects by itself"), .tryNow)
        case .unreachable(let h): return fault(W("Can’t reach “\(h)”"), W("It may be off or asleep, ZoscSync may not be open, or it is on another network"), .tryNow)
        case .turnedAway(let h): return fault(W("“\(h)” turned this Mac away"), W("Both have to be on your home network, or both on Tailscale"), .tryNow)
        case .notAllowed(_, .refused?): return fault(W("\(a) didn’t allow this Mac"), W("Someone clicked “Don’t allow”. Wait a while, then ask again"), .askAgain)
        case .notAllowed(_, .expired?): return fault(W("Nobody clicked Allow"), W("Go to \(b), then ask again"), .askAgain)
        case .notAllowed(_, .many?): return fault(W("\(a) has stopped asking"), W("It asked a few times and nobody answered. Try again in ten minutes"), .askAgain)
        case .notAllowed(_, .closed?): return fault(W("\(a) isn’t accepting new devices"), W("Turn on “Ask about new devices” in its settings"), .askAgain)
        case .notAllowed(let s, nil): let r = readable(s); return fault(W("\(a) didn’t allow this Mac"), r.isEmpty ? W("Someone has to click Allow there") : r, .askAgain)
        case .ended(.replaced, let s): let r = readable(s); return Face(.off, W("Another device took over"), r.isEmpty ? W("One device plays at a time") : r, first: .again, whole: true)
        case .ended(.turnedOff, _): return Face(.off, W("Turned off on \(b)"), W("The sound is back on this Mac"), first: .again, whole: true)
        case .ended(.failed, let s): return fault(W("\(a) couldn’t play it"), readable(s), .tryAgain)
        case .hostTooOld(let h): return fault(W("ZoscSync on “\(h)” is out of date"), W("Update it there, then try again"), .download, .tryAgain)
        case .appTooOld: return fault(W("This Mac’s ZoscSync is out of date"), W("Update it, then try again"), .download)
        }
    }

    // MARK: 主机说的，别的电脑也好，这台 Mac 自己也好

    /// 没抓到 Mac 自己的声音
    public static var deaf: Face { fault(W("No sound from this Mac"), W("If something is playing, turn on ZoscSync in System Settings > Privacy & Security > Screen & System Audio Recording"), .recording, .tryAgain) }
    public static var waitingForSound: Face {
        Face(.off, W("Connected"), W("Waiting for audio. If sound is already playing, check System Audio Recording permissions."))
    }
    /// 头一回找东西，系统在问能不能用本地网络，人还没点
    public static var asking: Face { Face(.knock, W("Click Allow on this Mac"), W("macOS is asking about your local network. ZoscSync needs it to find your speakers"), whole: true) }
    /// 头一回抓声音，系统在问能不能录系统的声音，人还没点
    public static var askingForSound: Face { Face(.knock, W("Click Allow on this Mac"), W("macOS is asking to let ZoscSync record this Mac’s sound, so that it can play elsewhere"), whole: true) }
    /// 关着
    public static var off: Face { Face(.off, W("Off"), W("Only this Mac’s speakers play")) }

    /// 主机现在怎么样。here：主机就是这台 Mac；silent：眼下没有声音进来；pod：选的那个叫什么
    public static func of(_ s: HostState, _ t: Told, here: Bool, silent: Bool = false, pod: String = "") -> Face {
        if let c = s.trouble, s.phase != .on { return trouble(c, s, t, here: here, pod: pod) }
        let from = here && !s.source.isEmpty ? W("Playing from “\(s.source)”") : "", soon = t.loose > Osc.Wait.slow ? W("Taking longer than usual") : W("Takes a few seconds")
        switch s.phase {
        case .off, .waiting: return off
        case .connecting: return Face(.drift, W("Getting in sync"), join(from.isEmpty ? "" : from + (Tongue.code == "zh" ? "，" : "."), soon), joining: W("Getting in sync…"))
        case .on:
            if !here, s.acks == nil, s.err == nil { return Face(.off, W("Playing"), W("Update ZoscSync on that computer to see if both are in sync")) } // 旧主机没量到时也报 0，说不准就不说齐
            guard t.inStep else { return Face(.drift, W("Getting in sync"), from.isEmpty ? soon : from, joining: W("Getting in sync…")) }
            if s.mute == true { return Face(.lock, W("Both are muted"), here ? W("Turn this Mac up to hear them") : W("Turn the computer up to hear them")) }
            return Face(.lock, W("Two speakers, in sync"), silent ? W("Play something to hear it") : from, apart: silent ? nil : s.err.map(abs))
        }
    }

    /// 该放却放不下去：第一句说出了什么事，后面说接下来会怎样、该做什么。code 见 docs/protocol.md 的 trouble。
    /// 自己还在试、不到十秒：主界面留着，只有坏的那片滑出去、那一条变样；久了，或者不试了，整屏说清楚
    static func trouble(_ code: String, _ s: HostState, _ t: Told, here: Bool, pod: String) -> Face {
        let trying = s.phase == .connecting, played = s.played ?? true, own = here && s.source.isEmpty && s.ended == nil, a = who(pod), b = who(pod, start: false), say = readable(s.message, s.lang)
        if code == "no_capture", here { return deaf } // 抓声音的那头已经等过几秒才说的
        let speaker = code.hasPrefix("speaker"), podded = code.hasPrefix("homepod"), waits = trying && code != "signed_out" && code != "homepod_refused", gone = here ? W("This Mac’s speaker is gone") : W("The computer’s speaker is gone")
        if waits, t.bad <= Osc.Wait.lost {
            if code == "late" { return Face(.drift, here ? W("This Mac was too busy for a moment") : W("The computer was too busy for a moment"), W("Getting in sync again")) }
            if played { return podded ? Face(.fault([1]), W("Reconnecting…"), W("\(a) isn’t responding")) : speaker ? Face(.fault([0]), gone, W("Plug it in again, or choose another one")) : Face(.drift, W("Reconnecting…"), say) }
            // 打开以后还没响过：不能说「断了」
            if code == "homepod_missing" { return Face(.seek, pod.isEmpty ? W("Looking for speakers") : W("Looking for “\(pod)”"), here ? W("Plug it in, on the same network as this Mac") : W("Plug it in, on the same network as the computer"), joining: W("Looking for it…")) }
            if code == "homepod_lost" { return Face(.drift, W("\(a) isn’t responding"), W("Taking longer than usual"), joining: W("No answer yet")) }
            if speaker { return Face(.fault([0]), code == "speaker_missing" ? here ? W("This Mac has no speaker") : W("The computer has no speaker") : gone, W("Connect speakers or headphones to it")) }
            if !podded { return Face(.drift, W("It didn’t play, trying again"), say, joining: W("Getting in sync…")) }
        }

        // 换一个：另有别的 HomePod、别的音箱可选。跟着停掉的是别的设备的声音时，这边再试放的是 Mac 自己的，不是它的：只能知道了
        let others = podded ? s.pods?.contains { !$0.on } ?? false : speaker && s.outputs?.contains { !$0.on } ?? false, ended = s.ended, retry = trying ? Act.tryNow : .tryAgain
        let first: Act = others ? .pick(pod: podded) : ended != nil ? .fine : retry, second: Act? = ended != nil ? others ? .fine : nil : speaker && others ? retry : !trying ? .later : own || !here ? .only : .stop
        let still = (ended.map { W("“\($0)” has stopped") } ?? (own ? W("This Mac keeps playing") : trying || here ? W("The sound is on hold") : W("The sound is back on this Mac"))) + (Tongue.code == "zh" ? "。" : ".")
        let power = ended != nil ? W("Check its power, then start again on that device") : W("Check that it has power, then try again")
        switch code {
        case "homepod_missing" where pod.isEmpty: return fault(W("No other speaker found"), here ? W("Plug it in, on the same network as this Mac") : W("Plug it in, on the same network as the computer"), first, second)
        case "homepod_missing": return fault(W("\(a) not found"), join(still, trying ? W("It joins in once it is on the same network") : ended != nil ? power : W("Check its power and network, then try again")), first, second)
        case "homepod_lost":
            return trying ? played ? fault(W("\(a) dropped out"), join(still, W("It’ll join in again when it’s back")), first, second) : fault(W("Can’t reach \(b)"), join(still, W("It joins in as soon as it answers")), first, second)
                : fault(played ? W("\(a) didn’t come back") : W("Can’t reach \(b)"), join(still, power), first, second)
        case "homepod_refused": return fault(here ? W("\(a) won’t let this Mac play") : W("\(a) won’t let the computer play"), W("In the Home app, open Home Settings, then Speakers & TV. Choose Anyone On the Same Network, without a password"), .homeApp, trying ? .tryNow : ended != nil ? .fine : .tryAgain)
        case "speaker_missing": return fault(here ? W("This Mac has no speaker") : W("The computer has no speaker"), W("Connect speakers or headphones to it"), first, second)
        case "speaker_lost": return fault(gone, W("Plug it in again, or choose another one"), first, second)
        case "signed_out": return fault(W("Nobody is signed in on the computer"), W("Sign in there first"), first, second)
        case "no_capture": return fault(W("The computer can’t get at its own sound"), W("This Mac’s sound still works there"), first, second)
        default: return fault(W("It didn’t play"), say, first, second)
        }
    }
}

public extension Face.Act {
    var label: String {
        switch self {
        case .tryNow: return W("Try now")
        case .tryAgain: return W("Try again")
        case .again: return W("Play this Mac’s sound again")
        case .askAgain: return W("Ask again")
        case .localNetwork, .recording, .microphone: return W("Open System Settings")
        case .homeApp: return W("Open the Home app")
        case .download: return W("Get the new version")
        case .pick: return W("Use another speaker")
        case .only: return W("Just this Mac for now")
        case .here: return W("Play on this Mac instead")
        case .stop: return W("Stop")
        case .later: return W("Not now")
        case .fine: return W("OK")
        }
    }
    /// 系统设置里对应的那一页，或者网页
    var link: String? {
        switch self {
        case .localNetwork: return "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork"
        case .recording: return "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture"
        case .microphone: return "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"
        case .download: return "https://zosc.com"
        default: return nil
        }
    }
}
