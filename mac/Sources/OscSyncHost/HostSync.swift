// 主机的总开关：放谁的声音、断了重连、被顶替、记设置、听命令、报状态。跟 windows/sync 的 Sync + Box + Remote 一个意思
import CryptoKit
import Foundation
import Network
import os

public final class HostSync {
    public enum Phase: String { case off, connecting, on }
    public struct Status: Equatable {
        public var phase = Phase.off, message = "", source = "", speaker = "", problem: HostError.Kind?
        /// 打开以后两边一起响过没有：没响过的，不能说「断了」
        public var played = false
        /// 放不下去、不再试了的时候，跟着停掉的是哪台设备的声音。Mac 自己的不会停，空着
        public var ended = ""
        /// 本机原声仍由静音抽头接管，等待人选输出或结束会话。
        public var holding = false
        public var isEmpty: Bool { self == Self() }
    }
    /// 能选的一个音箱。id 是短号：设备自己的编号太长，同一个设备每次都一样
    public struct Item: Equatable, Identifiable {
        public let id: String, raw: String, name: String, builtIn: Bool; public var on: Bool
        public init(raw: String, name: String, on: Bool, builtIn: Bool = false) { self.raw = raw; self.name = name; self.on = on; self.builtIn = builtIn; id = SHA256.hash(data: Data(raw.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined() }
    }

    /// 跟外面打交道的几样，测试时换成假的
    public struct World {
        /// 能放的音箱，on 是系统正在用的那个
        public var outputs: () -> [Item]
        /// 打开一个音箱，raw 是上面列出来的；空的 = 系统正在用的
        public var speaker: (_ raw: String) throws -> SpeakerOut
        /// 设备自己的音量；调不了的（接显示器那种）是 nil，那就在我们自己这一路上调
        public var volume: (_ raw: String) -> Double?, setVolume: (_ raw: String, Double) -> Void
        /// 找到的 HomePod。wait：等一等；want：指定要哪只，等的就是它
        public var pods: (_ wait: Bool, _ want: String?) -> [Pod], scan: () -> Void
        public var own: () throws -> SoundSource
        /// 系统没给本地网络权限；asking：可能是还没点那个授权框，先等着
        public var barred: () -> Bool = { false }, asking: () -> Bool = { false }
        /// 自动对齐用的麦克风
        public var mic: () -> Mic = { DeviceMic() }
        /// 设备自己的静音
        public var muted: (_ raw: String) -> Bool = { _ in false }, setMuted: (_ raw: String, Bool) -> Void = { _, _ in }
        public init(outputs: @escaping () -> [Item], speaker: @escaping (String) throws -> SpeakerOut, volume: @escaping (String) -> Double?, setVolume: @escaping (String, Double) -> Void, pods: @escaping (Bool, String?) -> [Pod], scan: @escaping () -> Void, own: @escaping () throws -> SoundSource) {
            self.outputs = outputs; self.speaker = speaker; self.volume = volume; self.setVolume = setVolume; self.pods = pods; self.scan = scan; self.own = own
        }
        public static func mac(_ finder: PodFinder) -> World {
            func pick(_ raw: String) -> Device? { raw.isEmpty ? Device.speaker() : Device.speakers().first { $0.uid == raw } ?? Device.speaker() }
            var w = World(outputs: { let d = Device.speaker(); return Device.speakers().compactMap { x in x.uid.map { Item(raw: $0, name: x.name, on: x == d, builtIn: x.isBuiltIn) } } },
                          speaker: { raw in guard let d = pick(raw) else { throw HostError(W("This Mac has no speaker"), .noSpeaker) }; return try DeviceSpeaker(d, follows: d.uid != raw) }, volume: { pick($0)?.volume }, setVolume: { pick($0)?.volume = $1 },
                          pods: { $0 ? finder.wait(for: $1, seconds: 4) : finder.pods }, scan: { finder.again() }, own: { OwnSound() })
            w.barred = { finder.barred }; w.asking = { finder.asking }; w.muted = { pick($0)?.muted ?? false }; w.setMuted = { pick($0)?.muted = $1 }; return w
        }
    }

    /// covered：为了不漏声，我们替人把设备静着，见 cover()
    private struct Core { var want = false, gen = 0, status = Status(), engine: Engine?, net: NetSource?, own: SessionCapture?, stick: String?, mute = false, covered = false, fresh = false, nap: Before?, activity: NSObjectProtocol?, receiver: MacReceiver?, targets = OutputTargets() }
    private let core = OSAllocatedUnfairLock(uncheckedState: Core()), world: World, box: UserDefaults, host: () -> (id: String, name: String)
    /// 开、停、换、顶替，都在这条队上一件件来：两头同时按也不会撞在一起，留下没人管的来源
    private let hands = DispatchQueue(label: "oscsync.switch", qos: .userInitiated); private static let key = DispatchSpecificKey<Bool>()
    let group: SpeakerGroup
    public var suggestedSpeakers: [RecallSpeaker] {
        guard status.phase == .on, !mute, aligning.state != .running else { return [] }
        return group.available
    }
    public func recall(_ preview: [RecallSpeaker], completion: @escaping (Int) -> Void) {
        inLine(wait: false) { [self] in
            guard status.phase == .on, !mute, aligning.state != .running else { completion(0); return }
            let count = group.confirm(preview)
            if count > 0 { changed(status) }
            completion(count)
        }
    }
    public var log: (String) -> Void = { _ in }
    /// 状态变了，在任意线程上
    public var changed: (Status) -> Void = { _ in }
    /// 第 n 次重连前等 n 个这么久（秒），最多十秒
    public var retryStep = 1.0
    /// 接不上时自己试多久（秒），见协议。掉线多半会自己回来：重启、更新、网断一下
    public var patience = 300.0
    /// 测试用：引擎开之前动点手脚
    public var prepare: (Engine) -> Void = { _ in }
    /// 放 Mac 自己的声音时，安静多久（秒）就自己停：不然 Mac 整夜不睡
    public var giveUp = 600.0

    /// host：报给对方的编号和名字
    private static let targetsKey = "host.primaryTargets"
    public init(_ w: World, settings: UserDefaults = .standard, host: @escaping () -> (id: String, name: String) = { ("", "Mac") }) {
        world = w; box = settings; self.host = host
        group = SpeakerGroup(settings: settings)
        hands.setSpecific(key: Self.key, value: true)
        if let saved = settings.object(forKey: Self.targetsKey) {
            let pair = OutputTargets(preference: saved)
            core.withLock { $0.targets = pair }
        }
    }
    /// 排队做；wait 就等它做完
    private func inLine(wait: Bool, _ f: @escaping () -> Void) { if DispatchQueue.getSpecific(key: Self.key) == true { f() } else if wait { hands.sync(execute: f) } else { hands.async(execute: f) } }

    public var status: Status { core.withLock { $0.status } }
    public var wanted: Bool { core.withLock { $0.want } }
    public var engine: Engine? { core.withLockUnchecked { $0.engine } }
    /// 正在放、正要放 Mac 自己的声音时才有
    public var ownSound: OwnSound? { core.withLockUnchecked { $0.own?.base as? OwnSound } }
    public var targets: OutputTargets { core.withLock { $0.targets } }

    /// 先收掉旧输出再确认两个新开关。保持当前来源、设备选择和静音。
    private func select(_ pair: OutputTargets) -> Fault? {
        var fault: Fault?
        inLine(wait: true) { [self] in
            guard targets != pair else { return }
            guard aligning.state != .running else {
                fault = Fault("not_allowed", W("Wait for alignment to finish")); return
            }
            // One preference, separate from listener identities and playback state.
            box.set(pair.preference, forKey: Self.targetsKey)
            let current = core.withLockUnchecked { ($0.want, $0.net, $0.status.played) }
            if current.0 {
                let next = Status(phase: .connecting, source: current.1?.name ?? "", played: current.2)
                let h = halt(back: true, then: next, keepCapture: true)
                core.withLock { $0.targets = pair }
                if h.was, current.1?.alive != false { begin(current.1, after: h) }
                else { h.capture?.finish(); halt() }
            } else {
                core.withLock { $0.targets = pair }
                if !pair.speaker { forgive([.speakerLost, .noSpeaker]) }
                if !pair.pod { forgive([.noPod, .podLost, .podClosed, .noNetworkAccess]) }
                changed(status)
            }
        }
        return fault
    }

    // MARK: 设置，马上生效

    private func number(_ k: String, _ d: Double) -> Double { box.object(forKey: "host." + k) as? Double ?? d }
    public var rear: Bool { get { box.bool(forKey: "host.rear") } set { box.set(newValue, forKey: "host.rear"); engine?.rear = newValue } }
    /// 几个音箱的音量是不是一起调：只替大家记着，怎么算是拖的那头的事。没关过就是开的
    public var linked: Bool { get { box.object(forKey: "host.linked") as? Bool ?? true } set { box.set(newValue, forKey: "host.linked") } }
    public var offset: Double { get { number("offset", 250) } set { let v = max(-200, min(1500, newValue)); box.set(v, forKey: "host.offset"); engine?.offset = v } }
    public var podVolume: Double { get { number("podvol", 30) } set { let v = max(0, min(100, newValue)).rounded(); box.set(v, forKey: "host.podvol"); loud() } }
    public static let latencies = [11025, 22050, 66150]
    public var latency: Int { get { Int(number("latency", 22050)) } set { guard newValue != latency, Self.latencies.contains(newValue) else { return }; box.set(Double(newValue), forKey: "host.latency"); again() } }
    /// 用哪个 HomePod：名字；空的 = 找到的第一个
    public var podName: String {
        get { box.string(forKey: "host.pod") ?? "" }
        set { if newValue == podName { return }; let now = podWanted; box.set(newValue, forKey: "host.pod"); forgive(); if wanted, !newValue.isEmpty, newValue == now { return }; core.withLock { $0.stick = nil }; if targets.pod { again(new: true) } }
    }
    /// 现在认准的是哪个：选过的；没选过、又放上过的，就是这一轮放的那个；空的 = 哪个都行
    public var podWanted: String { let n = podName; return n.isEmpty ? core.withLock { $0.want ? $0.stick ?? "" : "" } : n }
    /// 用哪个音箱：设备编号；空的 = 跟着系统走
    public var output: String { get { box.string(forKey: "host.output") ?? "" } set { if newValue == output { return }; box.set(newValue, forKey: "host.output"); slow.async { self.ask() }; forgive(); swap() } }
    /// 换音箱：放着的话只换音箱那一头，HomePod 不停；还没接上就重新接
    private func swap() { guard targets.speaker else { return }; if status.phase == .on, let e = engine { e.swapSpeaker() } else { again() } }
    /// 两边都不出声，但照样走着，放开时马上就有。没在放的时候，静的就是这台 Mac 自己的音箱
    public var mute: Bool {
        get { core.withLock { $0.mute } || sound.withLock { $0.muted } }
        set {
            look(); let (on, leaks) = core.withLockUnchecked { c in c.mute = c.want && newValue; return (c.want, c.want && c.net == nil && c.status.phase != .on) }
            if newValue, leaks { cover() } else if !(on && newValue), sound.withLock({ $0.muted }) != newValue { core.withLock { $0.covered = false }; world.setMuted(output, newValue); look(force: true) }; loud()
        }
    }
    /// 键盘上的静音键静的是设备：放着的时候 HomePod 也跟着静，不然按了静音屋里还在响
    private func loud() { let m = mute, g = gain; engine?.setVolume(m ? 0 : podVolume); engine?.mute = m; engine?.gain = g }
    /// 静着音放 Mac 自己的声音时，抓声音的一停（掉线了、重接、合盖），系统马上把别的程序的声音还给喇叭。所以停之前先把设备静掉，又抓上了再放开
    private func cover() { guard core.withLock({ c in if c.covered { return false }; c.covered = true; return true }) else { return }; world.setMuted(output, true); look(force: true) }
    private func uncover() { guard core.withLock({ c in let r = c.covered; c.covered = false; return r }) else { return }; world.setMuted(output, false); look(force: true) }

    // 问声卡可能会卡：放在另一条队上问，存下来，报状态时只看存的
    private struct Sound { var outputs: [Item] = [], volume: Double?, muted = false, at: Int64 = 0, asking = false; var now: Item? { outputs.first { $0.on } } }
    private let sound = OSAllocatedUnfairLock(initialState: Sound()), slow = DispatchQueue(label: "oscsync.ask", qos: .utility)
    private func ask() {
        let o = output, l = marked(world.outputs()), v = world.volume(o), m = world.muted(o), was = sound.withLock { s in let w = s; s = Sound(outputs: l, volume: v, muted: m, at: Clock.nanos()); return w }
        if was.muted, !m, core.withLock({ c in let r = c.covered; if r { c.covered = false; c.mute = false }; return r }) { log("键盘上放开了静音") } // 我们替人静着的时候，人自己按了静音键：就是要声音
        if m != was.muted || v != was.volume || l.first(where: \.on)?.id != was.now?.id { loud() }
    }
    /// 选过的那个在的话，正用着的就是它，不是系统现在用的
    private func marked(_ l: [Item]) -> [Item] { var l = l; let o = output; if let k = l.firstIndex(where: { $0.raw == o }) { for i in l.indices { l[i].on = i == k } }; return l }
    /// 设备自己调不了音量的，记在这儿，每个音箱各记各的；没调过就是原样放
    private var softKey: String? { sound.withLock { $0.volume == nil ? $0.now?.id : nil } }
    private var gain: Float { softKey.map { let v = number("soft." + $0, 100) / 100; return Float(v * v) } ?? 1 } // 平方：听着才像匀着变
    private func look(force: Bool = false) {
        if force || sound.withLock({ $0.at == 0 }) { ask(); return }
        guard sound.withLock({ s in if s.asking || Clock.nanos() - s.at < 400_000_000 { return false }; s.asking = true; return true }) else { return }; slow.async { self.ask() }
    }
    public var outputs: [Item] { look(); return marked(sound.withLock { $0.outputs }) }
    private func discover(_ list: [Pod]) {
        let name = podWanted
        group.discover(list, primary: name.isEmpty ? list.first : list.first { $0.name == name })
    }
    public var pods: [Item] { let l = world.pods(false, nil), want = podWanted, use = want.isEmpty ? l.first : l.first { $0.name == want }; return l.map { Item(raw: $0.name, name: $0.name, on: $0 == use) } }
    /// 一个音箱都没有才是 nil。调大才取消静音，调小不取消
    public var speakerVolume: Double? {
        get { look(); return sound.withLock { $0.volume } ?? softKey.map { number("soft." + $0, 100) } }
        set {
            guard let v = newValue, let was = speakerVolume else { return }; let n = max(0, min(100, v)).rounded(), up = n > (world.volume(output) ?? was).rounded()
            if let k = softKey { box.set(n, forKey: "host.soft." + k); loud() } else { world.setVolume(output, n) }; if up { mute = false }; look(force: true)
        }
    }

    // MARK: 开关

    /// 和本机播放、来访声源、遥控命令共用开关队列。接收期间不能启动另一条播放或采集链路。
    public var hasJoinedSpeakers: Bool { group.hasGuests }
    public var receiving: Bool { core.withLock { $0.receiver != nil } }
    public func join(_ receiver: MacReceiver, at endpoint: NWEndpoint, name: String, id: String) {
        inLine(wait: false) {
            guard !self.wanted, !self.napping, !self.receiving else { receiver.busy(); return }
            self.core.withLockUnchecked { $0.receiver = receiver }
            receiver.start(endpoint, name: name, id: id)
        }
    }

    public func leaveSpeaker(wait: Bool = true, then: @escaping () -> Void = {}) {
        inLine(wait: wait) {
            self.core.withLockUnchecked { $0.receiver }?.stop()
            self.core.withLockUnchecked { $0.receiver = nil }
            then()
        }
    }

    /// 放 Mac 自己的声音。别的设备正在放就不动它，返回 false
    @discardableResult public func turnOn(wait: Bool = true) -> Bool { if core.withLock({ $0.receiver != nil || $0.want && $0.net != nil }) { return false }; inLine(wait: wait) { self.begin(nil) }; return !wait || !receiving }
    /// 别的设备接进来了：顶掉现在的，放它的
    public func play(_ n: NetSource) {
        inLine(wait: true) {
            guard n.alive else { return }
            guard !self.receiving else { n.end("failed", W("This Mac is an extra speaker")); return }
            let old = self.halt(then: Status(phase: .connecting, source: n.name)).net
            if let old, old !== n { old.end("replaced", W("“\(n.name)” took over")) }
            self.begin(n)
        }
    }
    // A network source can leave while findPod() is waiting or between retries.
    // Serialize with play() and only retire this connection, never its successor.
    func departed(_ source: NetSource) {
        inLine(wait: false) { [self] in
            guard let generation = core.withLockUnchecked({ $0.want && $0.net === source ? $0.gen : nil }) else { return }
            halt(only: generation)
        }
    }

    public func turnOff(wait: Bool = true) { inLine(wait: wait) { self.core.withLockUnchecked { $0.nap = nil; $0.stick = nil }; self.halt().net?.end("turned_off", W("Turned off on this Mac")) } }
    /// 合盖：好好收尾，免得 HomePod 那头挂着。醒来接着放自己的；别的设备传来的，它们自己会再连
    public func slept() { inLine(wait: true) { let h = self.halt(back: true); self.group.end(clear: true); if h.was { self.core.withLockUnchecked { $0.nap = h.net == nil ? Before(was: true, mute: h.mute) : nil } } } }
    /// 真的又放上了才忘掉这件事：开盖几秒又合上，下次开盖照样接着放
    public func woke() { inLine(wait: false) { if let h = self.core.withLockUnchecked({ $0.nap }) { self.begin(nil, after: h) } } }
    public var napping: Bool { core.withLockUnchecked { $0.nap != nil } }
    /// 再试一次：来源不变，马上重来，不等那几秒。关着就当是开；手机已经走了就算了
    public func restart(wait: Bool = true) { inLine(wait: wait) { if self.wanted { self.redo() } else { self.begin(nil) } } }
    /// 停下、马上重来，来源不变。中间报出去的一直是「正在接」，不闪一下「关着」。手机已经走了的，就只是停下
    private func redo(new: Bool = false) {
        let (net, played, want) = core.withLockUnchecked { ($0.net, $0.status.played && !new, $0.want) }; guard want else { return }; guard net?.alive ?? true else { halt(); return }
        var h = halt(back: true, then: Status(phase: .connecting, source: net?.name ?? "", played: played), keepCapture: !targets.speaker); h.played = played; begin(net, after: h)
    }
    /// 停着的时候，缺的东西回来了、换过了：上次为什么没放成，就不用再提了
    private func forgive(_ k: [HostError.Kind]? = nil) { let hit = core.withLockUnchecked { c in guard !c.want, let p = c.status.problem, k?.contains(p) ?? true else { return false }; c.status = Status(); return true }; if hit { changed(status) } }
    /// 找到的 HomePod 变了
    public func podsChanged() { let l = world.pods(false, nil); discover(l); if podName.isEmpty ? !l.isEmpty : l.contains(where: { $0.name == podName }) { forgive([.noPod, .noNetworkAccess]) } }
    /// 换了延迟、HomePod、音箱：重新接一遍，来源不变。new：换了一只 HomePod，跟它还没一起响过
    private func again(new: Bool = false) { inLine(wait: false) { self.redo(new: new) } }
    /// 插上、拔掉了什么：指定的那个音箱回来了，就换回去
    public func devicesChanged() { inLine(wait: false) { self.ask(); if !self.sound.withLock({ $0.outputs.isEmpty }) { self.forgive([.noSpeaker, .speakerLost]) }; let o = self.output; if !o.isEmpty, let e = self.engine, let i = self.sound.withLock({ $0.outputs.first { $0.raw == o } }), e.speakerName != i.name { self.swap() } } }

    /// 停之前是什么样
    private struct Before { var was = false, net: NetSource?, played = false, mute = false, capture: SessionCapture? }
    /// after：重接的，静音、响过没有照停之前的；新开的从不静音开始，免得按了没声音以为坏了
    private func begin(_ n: NetSource?, after h: Before = Before()) {
        let g: Int? = core.withLockUnchecked { c in
            if c.want || c.receiver != nil { return nil }; c.want = true; c.gen += 1; c.net = n; c.own = h.capture; c.mute = h.mute; c.fresh = !h.was; c.status = Status(phase: .connecting, source: n?.name ?? "", played: h.played)
            // 放着的时候 Mac 不能自己睡着；停了就放开。合盖照样会睡
            if c.activity == nil { c.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled, .latencyCritical], reason: "正在放声音") }
            return c.gen
        }
        guard let g else { return }
        group.begin(n); group.refreshPanels(); changed(status)
        spawn("sync", .userInitiated) { [self] in run(g, n) }
    }

    /// 停下，返回停之前是什么样。only：还是这一次才停，免得把刚开好的下一次停掉。forget：放弃了，认准的那只、开盖接着放都不算数了。
    /// back：马上、或者开盖以后还要接着放。then：马上就要接的下一次，先报它
    @discardableResult private func halt(_ why: String = "", _ problem: HostError.Kind? = nil, only g: Int? = nil, forget: Bool = false, back: Bool = false, then next: Status? = nil, keepCapture: Bool = false) -> Before {
        let (hit, was, e): (Bool, Before, Engine?) = core.withLockUnchecked { c in
            if let g, !c.want || c.gen != g { return (false, Before(), nil) }; let r = (true, Before(was: c.want, net: c.net, played: c.status.played, mute: c.mute, capture: c.own), c.engine)
            c.want = false; c.gen += 1; c.engine = nil; c.net = nil; c.own = nil; c.mute = false; c.status = next ?? Status(message: why, problem: problem, played: problem != nil && r.1.played, ended: problem != nil ? r.1.net?.name ?? "" : ""); if forget { c.stick = nil; c.nap = nil }; if let a = c.activity { ProcessInfo.processInfo.endActivity(a); c.activity = nil }; return r
        }
        guard hit else { return was }; group.end(clear: !back); ear.withLock { $0 = Ear(turn: $0.turn + 1) }; if back, !keepCapture, was.mute, was.net == nil { cover() }
        if next == nil { group.refreshPanels() }
        if !keepCapture { was.capture?.finish() }
        e?.stop(); if !back { if problem == nil { uncover() } else { core.withLock { $0.covered = false } } } // 人按了停，声音照原样还给 Mac；自己放弃的，人又按着静音，就还静着，别过了几分钟突然响起来
        if next == nil { changed(status) }; return was
    }

    private func mine(_ g: Int) -> Bool { core.withLock { $0.want && $0.gen == g } }
    private func show(_ g: Int, _ f: (inout Status) -> Void) {
        if core.withLockUnchecked({ c in guard c.want, c.gen == g else { return false }; f(&c.status); return true }) {
            group.refreshPanels()
            changed(status)
        }
    }

    private func source(_ g: Int, _ net: NetSource?) throws -> SoundSource {
        if let net { return net }
        if let held = core.withLockUnchecked({ $0.gen == g ? $0.own : nil }) {
            (held.base as? OwnSound)?.keepSilent(!targets.speaker)
            return held
        }
        let held = SessionCapture(try world.own())
        guard core.withLockUnchecked({ c in
            guard c.want, c.gen == g else { return false }
            c.own = held; return true
        }) else { throw HostError("") }
        (held.base as? OwnSound)?.keepSilent(!targets.speaker)
        return held
    }

    private func findPod() throws -> Pod? {
        let want = podName.isEmpty ? core.withLock { $0.stick } : podName, list = world.pods(true, want)
        let hit = want == nil ? list.first : list.first { $0.name == want }
        if hit == nil, world.barred(), world.asking() { return nil }
        guard let hit else { throw world.barred() ? HostError(W("ZoscSync isn’t allowed to use the local network"), .noNetworkAccess) : HostError(want.map { W("“\($0)” isn’t there") } ?? W("No HomePod found"), .noPod) }
        return try hit.resolved()
    }

    private func run(_ g: Int, _ net: NetSource?) {
        // 掉线了多半会自己回来，所以多试几分钟；从没放上过、又明摆着试也没用的，当场说
        var fails = 0, since: Int64 = 0
        while mine(g) {
            if let net, !net.alive { departed(net); return }
            var why = HostError(""); let done = DispatchSemaphore(value: 0), over = OSAllocatedUnfairLock(initialState: HostError?.none)
            do {
                let pair = targets
                // 仅 HomePod 或全不选时先截住本机原声，找不到 HomePod 也不回退到喇叭。
                if !pair.speaker, net == nil { try source(g, nil).open() }
                guard mine(g) else { return }
                let pod = pair.pod ? try findPod() : nil
                if pair.pod, pod == nil {
                    show(g) { $0.phase = .connecting; $0.message = W("Click Allow on this Mac"); $0.problem = .noNetworkAccess }
                    Thread.sleep(forTimeInterval: 0.3); continue
                }
                guard mine(g) else { return }
                let src = try source(g, net), speaker = pair.speaker ? try world.speaker(output) : nil
                let eng = Engine(source: src, speaker: speaker, host: pod?.host, port: pod?.port ?? 0, latency: latency)
                eng.log = log; eng.stopped = { w in over.withLock { $0 = w }; done.signal() }; eng.parting = { [weak self] in if let self, self.core.withLock({ $0.want && $0.gen == g && $0.mute && $0.net == nil }) { self.cover() } }; eng.another = { [weak self] in guard let self else { throw HostError("") }; return try self.world.speaker(self.output) }
                // 先登记再连：连到一半按了停，也停得到它
                guard core.withLockUnchecked({ c in guard c.want, c.gen == g else { return false }; c.engine = eng; eng.group = group; group.attach(eng); return true }) else { return }
                look(force: true); if core.withLock({ c in let f = c.fresh; c.fresh = false; return f }), pair.speaker, sound.withLock({ $0.muted }) { world.setMuted(output, false); look(force: true) }
                eng.rear = rear; eng.offset = offset; eng.mute = mute; eng.gain = gain; prepare(eng)
                do { try eng.start(volume: mute ? 0 : podVolume) } catch { eng.stop(); throw error }
                guard core.withLockUnchecked({ c in guard c.want, c.gen == g else { return false }; if let pod { c.stick = pod.name }; c.nap = nil; return true }) else { eng.stop(); return }
                eng.rear = rear; eng.offset = offset; loud(); uncover() // 接的这几秒里改过的，补上
                let activeSpeaker = eng.speakerName
                show(g) {
                    $0.phase = .on; $0.message = ""; $0.problem = nil; $0.speaker = activeSpeaker
                    $0.played = $0.played || pair.both
                }
                log("开始播放"); let began = Clock.nanos()
                while done.wait(timeout: .now() + 0.12) == .timedOut {
                    look(); if let net, !net.alive { departed(net); return }; if !mine(g) { return }; if fails > 0, Clock.nanos() - began > 30_000_000_000 { fails = 0 }
                    let s = eng.speakerName; if s != status.speaker { show(g) { $0.speaker = s } }
                    if let o = ownSound, o.quiet > giveUp { halt(W("Nothing played for ten minutes, so it stopped"), only: g); return }
                }
                why = over.withLock { $0 } ?? why
            } catch { why = (error as? HostError) ?? HostError(error.localizedDescription) }
            let failed = core.withLockUnchecked { c -> (Bool, SessionCapture?)? in
                guard c.want, c.gen == g else { return nil }
                c.engine = nil; group.end(clear: false)
                let drop = c.targets.speaker || why.kind == .capture
                let capture = drop ? c.own : nil
                if drop { c.own = nil }
                return (c.status.played, capture)
            }
            guard let (played, capture) = failed else { return }
            capture?.finish()
            log("停了：\(why.kind.code)"); if fails == 0 { since = Clock.nanos() }; fails += 1; let long = Double(Clock.nanos() - since) / 1e9 > patience
            if why.kind == .noNetworkAccess || !played && why.kind.hopeless || long {
                // 仅选 HomePod 时，自动结束本机采集会把正在放的原声送回系统喇叭。
                // 停止重试，保留静音抽头，直到人明确停下、重试或重新选择输出。
                if net == nil, !targets.speaker, core.withLockUnchecked({ $0.own })?.active == true {
                    show(g) {
                        $0.phase = .connecting; $0.problem = why.kind; $0.holding = true
                        $0.message = W("This Mac stays silent. Retry or choose another speaker")
                    }
                    return
                }
                let h = halt(why.text, why.kind, only: g, forget: true)
                h.net?.end("failed", why.text); return
            }
            show(g) { $0.phase = .connecting; $0.message = why.text; $0.problem = why.kind }
            let end = Clock.nanos() + Int64(min(10, retryStep * Double(fails)) * 1e9); while mine(g), Clock.nanos() < end { Thread.sleep(forTimeInterval: 0.05) }
        }
    }

    // MARK: 自动对齐

    public enum Aligning: String { case running, done, failed }
    /// turn：停过、重接过就换一个数，晚到的结果不算
    private struct Ear { var state: Aligning?, words = "", kind: HostError.Kind?, turn = 0, previous: Double? }
    private let ear = OSAllocatedUnfairLock(initialState: Ear())
    /// 对过没有、结果怎样
    public var aligning: (state: Aligning?, words: String, problem: HostError.Kind?) { ear.withLock { ($0.state, $0.words, $0.kind) } }
    /// 上次量出来的，微调从它往两边走
    public var measured: Double? { box.object(forKey: "host.measured") as? Double }
    public var previousAlignment: Double? { ear.withLock { $0.previous } }
    public func undoAlignment() {
        inLine(wait: true) { [self] in
            guard let previous = previousAlignment, aligning.state == .done, engine != nil else { return }
            offset = previous
            ear.withLock { $0 = Ear(turn: $0.turn + 1) }
            changed(status)
        }
    }
    /// 用麦克风量一次，要响六声、十来秒。没在放、正在量，返回为什么不行
    @discardableResult public func align() -> Fault? {
        var result: Fault?
        inLine(wait: true) { result = self.startAlignment() }
        return result
    }
    private func startAlignment() -> Fault? {
        guard targets.both else { return Fault("not_allowed", W("Select both speakers to align them")) }
        guard let e = engine, status.phase == .on else { return Fault("failed", W("Start playing first")) }; look(force: true); if mute { return Fault("failed", W("Unmute first")) }
        guard let turn = ear.withLock({ s -> Int? in if s.state == .running { return nil }; s = Ear(state: .running, words: W("Listening. It chirps six times"), turn: s.turn + 1); return s.turn }) else { return Fault("failed", W("It’s listening already")) }
        let before = offset
        changed(status); spawn("align", .userInitiated) { [self] in
            let result = Result {
                try e.align(world.mic()) { pass in
                    guard ear.withLock({ s in
                        guard s.turn == turn else { return false }
                        s.words = W("Listening. It chirps six times") + " · \(pass)/3"
                        return true
                    }) else { return }
                    changed(status)
                }
            }
            // Commit on the same queue as stop and device changes. A late
            // measurement may never replace a new engine's adjustment.
            inLine(wait: false) { [self] in
                guard ear.withLock({ $0.turn == turn }) else { return }
                let r: Ear
                switch result {
                case .success(let d) where engine === e && offset == before && targets.both && status.phase == .on:
                    let v = max(-200, min(1500, before + d))
                    offset = v
                    box.set(v, forKey: "host.measured")
                    log(String(format: "对齐好了：差 %.1f 毫秒，改成 %.0f", d, v))
                    r = Ear(state: .done, words: abs(d) < 1 ? W("Already aligned") :
                        W("Aligned. It was \(Int(abs(d).rounded())) ms off"), turn: turn, previous: before)
                case .success:
                    r = Ear(state: .failed, words: W("The sound stopped in the middle"), turn: turn)
                case .failure(let error):
                    r = Ear(state: .failed, words: error.localizedDescription, kind: (error as? HostError)?.kind, turn: turn)
                }
                ear.withLock { $0 = r }
                changed(status)
            }
        }
        return nil
    }

    // MARK: 遥控

    /// 报给对方的状态，字段见 docs/protocol.md。Mac 管不了别的播放器，所以没有 media
    public func state() -> [String: Any] { state(for: nil) }
    func state(for peer: NetSource?) -> [String: Any] {
        var s = status; if s.phase == .on, s.source.isEmpty, ownSound?.deaf == true { s.phase = .connecting; s.problem = .capture; s.message = "" } // 接是接上了，可 Mac 自己的声音抓不到：别跟人说「齐了」
        let e = s.phase == .on ? engine : nil, st = e?.stats ?? Engine.Stats(), h = host(), l = outputs, m = mute; func r(_ v: Double) -> Double { v.isFinite ? (v * 100).rounded() / 100 : 0 }
        func list(_ l: [Item]) -> [[String: Any]] { l.map { ["id": $0.id, "name": $0.name, "on": $0.on] } }
        var j: [String: Any] = ["phase": s.phase.rawValue, "message": s.message, "podVolume": podVolume, "offset": r(offset), "offsetAuto": r(measured ?? 250), "rear": rear, "linked": linked, "latency": latency, "source": s.source, "speakerVolume": Int(speakerVolume ?? -1), "mute": m,
                                "speaker": s.speaker.isEmpty ? l.first { $0.on }?.name ?? "" : s.speaker, "level": r(Double(st.level)), "lag": r(st.lag), "jumps": st.jumps, "lost": e?.lostAsked ?? 0, "outputs": list(l), "pods": list(pods), "pod": podWanted, "lang": Tongue.code, "host": ["id": h.id, "name": h.name]]
        discover(world.pods(false, nil))
        j.merge(group.fields(for: peer)) { _, value in value }
        j["played"] = s.played; if !s.ended.isEmpty { j["ended"] = s.ended }
        let pair = targets
        j["targets"] = pair.fields
        j["err"] = (pair.both ? st.error : nil).map(r) ?? NSNull(); if let p = s.problem { j["trouble"] = p.code }; let c = aligning; if let x = c.state { j["calibration"] = x.rawValue; if s.message.isEmpty { j["message"] = c.words } }; return j
    }

    /// 面板的命令跟开关排同一条队，免得人按停以后，上一轮的静音才落到系统喇叭上。
    public func submit(_ command: String, completion: @escaping (Fault?) -> Void) {
        inLine(wait: false) {
            if let k = command.split(separator: " ").first, k == "receiver" || k == "rvol" {
                completion(self.group.change(command, from: nil))
            } else { completion(self.command(command)) }
        }
    }

    /// 做一条命令。做了返回 nil；看不懂的、超范围的，什么都不改，返回为什么
    @discardableResult public func command(_ c: String) -> Fault? {
        if c.split(whereSeparator: \.isWhitespace).first == "targets" {
            let words = c.components(separatedBy: " ")
            guard words.count == 3, words[0] == "targets", ["0", "1"].contains(words[1]), ["0", "1"].contains(words[2]) else {
                return Fault("bad_value", W("Choose 0 or 1 for each speaker"))
            }
            return select(OutputTargets(speaker: words[1] == "1", pod: words[2] == "1"))
        }
        let a = c.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: " "), k = a[0], what = Fault("unknown_command", W("ZoscSync doesn’t know this command")); if a.count > 2 { return what }
        func bad(_ s: String) -> Fault { Fault("bad_value", s) }
        guard a.count == 2 else {
            if (k == "on" || k == "again") && receiving { return Fault("failed", W("This Mac is an extra speaker")) }
            switch k {
            case "on": return turnOn() ? nil : Fault("failed", W("“\(status.source)” is playing here right now"))
            case "again": restart(); return nil
            case "off": turnOff(); return nil
            case "scan": world.scan(); return nil
            case "calibrate": return align()
            case "play", "pause", "toggle", "next", "prev": return Fault("failed", W("This Mac can’t control its music player"))
            default: return ["podvol", "speaker", "rear", "offset", "latency", "mute", "link", "output", "pod"].contains(k) ? bad(W("\(k) needs a value")) : what
            }
        }
        if k == "output" || k == "pod" {
            guard let i = (k == "pod" ? pods : outputs).first(where: { $0.id == a[1] }) else { return Fault("not_found", W("There is no such speaker")) }; if k == "pod" { podName = i.raw } else { output = i.raw }; return nil
        }
        guard ["podvol", "speaker", "rear", "offset", "latency", "mute", "link"].contains(k) else { return what }
        guard a[1].allSatisfy({ "0123456789.-+".contains($0) }), let v = Double(a[1]), v.isFinite else { return bad(W("\(k) needs a number")) }
        switch k {
        case "podvol": guard (0...100).contains(v) else { return bad(W("Volume goes from 0 to 100")) }; podVolume = v
        case "speaker": guard (0...100).contains(v) else { return bad(W("Volume goes from 0 to 100")) }; guard speakerVolume != nil else { return Fault("failed", W("This Mac has no speaker")) }; speakerVolume = v.rounded()
        case "link": guard v == 0 || v == 1 else { return bad(W("\(k) is 0 or 1")) }; linked = v == 1
        case "rear": guard v == 0 || v == 1 else { return bad(W("\(k) is 0 or 1")) }; rear = v == 1
        case "mute": guard v == 0 || v == 1 else { return bad(W("\(k) is 0 or 1")) }; mute = v == 1
        case "offset": guard (-200...1500).contains(v) else { return bad(W("The delay goes from -200 to 1500 milliseconds")) }; offset = v
        default: guard let n = Int(exactly: v), Self.latencies.contains(n) else { return bad(W("latency is 11025, 22050 or 66150")) }; latency = n
        }
        return nil
    }
}
