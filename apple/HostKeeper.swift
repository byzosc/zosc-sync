// 一直连着主机：自己找、断了自己重连、换网马上重连、命令一条条等回执。只遥控和传声音都用它。
// 不碰界面，也不要求主线程在跑：内部有自己的队，回调送到你给的那条队上。
import Foundation
import Network
import os

/// 现在走哪张网。key 变了就是换了网
public struct NetPath: Equatable { public var up: Bool, key: String; public init(up: Bool, key: String) { self.up = up; self.key = key } }

/// 网络变化从哪来，测试时换成假的
public protocol PathWatcher: AnyObject {
    func start(on q: DispatchQueue, _ changed: @escaping (NetPath) -> Void)
    func stop()
}

public final class SystemPath: PathWatcher {
    private var m: NWPathMonitor?
    public init() {}
    public func start(on q: DispatchQueue, _ changed: @escaping (NetPath) -> Void) {
        stop(); let m = NWPathMonitor(); self.m = m
        m.pathUpdateHandler = { p in changed(NetPath(up: p.status == .satisfied, key: (p.availableInterfaces.map(\.name) + p.gateways.map { "\($0)" }).joined(separator: " "))) }
        m.start(queue: q)
    }
    public func stop() { m?.cancel(); m = nil }
}

public final class HostKeeper {
    public enum Choice: Equatable {
        /// 找到哪台算哪台；连着几次连不上就换下一台
        case auto
        /// 只认这一台：编号；name 是它叫什么，编号对不上时按名字认，没找到时也显示它。没找到就等着，不会偷偷换成别的
        case host(String, name: String? = nil)
        /// 直接给地址，不用找（在外面走 Tailscale 时）
        case address(String)
    }

    /// 时间都是秒
    public struct Timing {
        /// 多久没收到主机的话就当断了（主机每半秒说一次）
        public var quiet = 6.0
        /// 换了网、回到前台时，多久没收到就不等了，直接重连
        public var probe = 1.5
        /// 找多久还没有，就说没找到（之后还接着找）
        public var search = 6.0
        /// 第几次重连前等多久，用完了一直用最后一个
        public var waits = [0.3, 1, 2, 3, 5]
        /// 一条命令等回执最多多久，再久就先发下一条
        public var ack = 4.0
        /// 旧主机不回执：发出去之后多久之内，界面按已经办成显示
        public var settle = 1.5
        /// 连上多久才算真的连好了；不到这么久又断，重连照样越等越久
        public var steady = 3.0
        public init() {}
    }

    public struct Snapshot: Equatable {
        /// 第几次 start()。停了马上又开的时候，靠它认出上一次剩下的
        public var session = 0
        public var hosts: [HostFinder.Host] = []
        /// 正连着的、或者要连的那台叫什么；还不知道是空的
        public var name = ""
        /// 连着，而且主机放行了
        public var online = false
        /// Selected host or outputs no longer match the source's last confirmed choice.
        public fileprivate(set) var sourceSelectionChanged = false
        /// Each new audio socket must be checked independently, even in the same session.
        fileprivate(set) var sourceConnection = 0
        /// 主机的状态，还没回执的命令已经算进去了。断了以后留着上一份，界面自己变灰
        public var state: HostState?
        /// nil = 好着
        public var trouble: Trouble?
        /// 连着第几次没连上了
        public var tries = 0
        public init() {}
    }

    // 开始之前设好
    public var timing = Timing()
    /// 不要列出来的主机，比如自己
    public var hides: (HostFinder.Host) -> Bool = { _ in false }
    /// 有变化就来一次
    public var onChange: (Snapshot) -> Void = { _ in }
    /// 哪条命令没办成、为什么
    public var onRefused: (_ command: String, _ why: String) -> Void = { _, _ in }

    // 这几样随时能改，下次打招呼时用
    private struct Card { var rate: Int, name: String, id: String?, sessions = 0 }
    private let card: OSAllocatedUnfairLock<Card>
    public var rate: Int { get { card.withLock { $0.rate } } set { card.withLock { $0.rate = newValue } } }
    public var name: String { get { card.withLock { $0.name } } set { card.withLock { $0.name = newValue } } }
    public var id: String? { get { card.withLock { $0.id } } set { card.withLock { $0.id = newValue } } }

    private typealias Target = (name: String, to: NWEndpoint, version: Int?)
    private let q = DispatchQueue(label: "oscsync.keeper", qos: .userInitiated), out: DispatchQueue, path: PathWatcher, finder: HostSearch
    private var choice: Choice, running = false, asleep = false, gen = 0, link: HubLink?, snap = Snapshot(), shown: Snapshot?
    private var halted = false, failure: Trouble?, silent = 0, fails = 0, retry: DispatchWorkItem?, ticker: DispatchSourceTimer?
    private var began = 0.0, heard = 0.0, ticked = 0.0, onlineAt = 0.0, probeEnds: Double?
    /// 开播前先核对已选主机和音箱。断了再连时还要确认没有其他音源接手。
    private var played = false, peeking = false
    // Tied to a single source session, including its transport retries. Never use a display name as a host ID.
    private var sourceHost: String?, sourceTargets: HostState.Targets?
    private var expectsRouting = false
    private var checkedEndpoint: Target?
    /// strayed：睡着的时候换过网
    private var net = NetPath(up: true, key: ""), sawNet = false, strayed = false, status = HostFinder.Status.searching, searchBegan = 0.0, target: Target?
    // 命令
    private var truth: HostState?, waiting: [String] = [], flying: (command: String, number: Int, at: Double)?, sent = 0, late: [Int: String] = [:], recent: [(command: String, at: Double)] = []
    // 声音：系统的声音线程直接进来，所以单独一把锁
    private struct Pipe { var link: HubLink?, dropped = 0, last = 0.0 }
    private let pipe = OSAllocatedUnfairLock(uncheckedState: Pipe())

    /// rate = 0：只遥控；不然是要传的声音的采样率。queue：回调在哪条队上来
    public init(rate: Int = 0, name: String, id: String? = nil, choice: Choice = .auto, finder: HostSearch? = nil, path: PathWatcher = SystemPath(), queue: DispatchQueue = .main) {
        card = OSAllocatedUnfairLock(initialState: Card(rate: rate, name: name, id: id)); self.choice = choice; self.path = path; out = queue; self.finder = finder ?? HostFinder(queue: q)
    }
    deinit { link?.close(); finder.stop(); path.stop(); ticker?.cancel(); retry?.cancel() }

    /// 睡着的时间也算在内的秒表
    private static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    // MARK: 外面用的，随便哪条线程

    public var snapshot: Snapshot { q.sync { snap } }

    /// 返回这是第几次，跟 Snapshot.session 对
    @discardableResult public func start(sourceHost: String? = nil, targets: HostState.Targets? = nil) -> Int {
        let n = card.withLock { $0.sessions += 1; return $0.sessions }
        q.async { [self] in
            snap.session = n; if running { show(); return }; running = true; asleep = false; played = false; if strayed { strayed = false; snap.hosts = [] }; fresh(); status = .searching
            resetSource(host: sourceHost, targets: targets)
            finder.onFound = { [weak self] l in self?.q.async { self?.found(l) } }; finder.onStatus = { [weak self] s in self?.q.async { self?.searching(s) } }
            path.start(on: q) { [weak self] p in self?.moved(p) }
            finder.start(); tick(on: true); aim(); connect()
        }
        return n
    }

    public func stop() {
        q.async { [self] in
            running = false
            unlink(finishingSource: rate > 0 && snap.online && !peeking)
            finder.stop(); path.stop(); tick(on: false); retry?.cancel(); retry = nil; failure = nil; target = nil; played = false; snap.trouble = nil; snap.tries = 0; show()
        }
    }

    /// 要睡了（合盖）：断开、别再试。resume 之后接着来；这期间要是别的设备接过去了，就不抢
    public func pause() { q.async { [self] in guard running, !asleep else { return }; asleep = true; unlink(); retry?.cancel(); retry = nil; tick(on: false); show() } }
    public func resume() { q.async { [self] in guard running, asleep else { return }; asleep = false; if strayed { strayed = false; snap.hosts = [] }; if !halted { fresh() }; tick(on: true); finder.stop(); finder.start(); connect() } }

    /// 换一台
    public func choose(_ c: Choice) {
        q.async { [self] in
            if c == choice, running, !halted, link != nil { return }
            let changed = choice != c
            choice = c; guard running else { return }; let old = target?.to; target = nil; aim()
            if let old, target?.to == old, snap.online, rate == 0 || !changed { show(); return }
            if changed { resetSource(host: nil, targets: nil) }
            unlink(); truth = nil; snap.state = nil; played = false; fresh(); connect()
        }
    }

    /// 再试一次。byHand：是人点的；系统醒来、回到前台这种不算，要是别的设备已经接过去了就不抢。正好好连着就什么都不做
    public func retryNow(byHand: Bool = true) {
        q.async { [self] in
            guard running, !asleep else { return }; if halted, !byHand { return }
            if link != nil, snap.online || waitingForAllow { probe(); return } // 看着连着，其实可能早断了（手机睡了一觉）
            if link != nil, Self.now() - began < 2 { return } // 刚开始连，别掐掉
            if byHand { played = false }; unlink(); fresh(); if status != .searching { finder.stop(); finder.start() }; connect()
        }
    }

    /// 发一条命令。同一个滑条连着来的，前一条没回执就只留最后一个值
    public func send(_ command: String) {
        q.async { [self] in
            guard running, snap.online else { return }
            if let k = Self.slider(command) { waiting.removeAll { Self.slider($0) == k } }; waiting.append(command); flush(); show()
        }
    }

    /// A replay instruction belongs only to the source connection that just confirmed this row.
    /// Do not put the next instruction behind one still awaiting a reply.
    func sendSourceChange(_ command: String, matching expected: Snapshot) -> Bool {
        q.sync {
            guard running, rate > 0, snap.online, expected.online, gen == expected.sourceConnection,
                  snap.session == expected.session, flying == nil, waiting.isEmpty,
                  let live = truth, let checked = expected.state, live.phase == .on, live.canRoute,
                  !live.bye, live.acks != nil, live.acks == checked.acks, live.calibration != "running",
                  live.hostId == checked.hostId, live.layoutEpoch != nil, live.layoutEpoch == checked.layoutEpoch,
                  live.targets == checked.targets, live.receivers == checked.receivers else { return false }
            waiting.append(command); flush(); show()
            return true
        }
    }

    /// 要传的声音换了采样率：重新打招呼
    public func retune(_ r: Int) { q.async { [self] in if r == rate { return }; rate = r; guard running, !asleep, link != nil else { return }; let again = played; unlink(); if !halted { fresh(); played = again; connect() } } }

    /// 传一段声音（16 位小端立体声）。可以在系统的声音线程上直接调：没连好就丢，堵住了也丢，都不攒
    public func pcm(_ d: Data) {
        let l = pipe.withLockUnchecked { p -> HubLink? in if p.link == nil { p.dropped += d.count } else { p.last = Self.now() }; return p.link }; l?.pcm(d)
    }
    /// 到现在丢了多少字节的声音：没连好时来的，加上堵住时来的
    public var dropped: Int { let (n, l) = pipe.withLockUnchecked { ($0.dropped, $0.link) }; return n + (l?.dropped ?? 0) }

    /// 交出去、系统还没发走的字节数
    var unsent: Int { pipe.withLockUnchecked { $0.link }?.unsent ?? 0 }
    /// 测试用：像被系统挂起那样停一会儿
    func freeze(_ seconds: Double) { q.async { Thread.sleep(forTimeInterval: seconds) } }

    // MARK: 里面的，都在 q 上

    private var waitingForAllow: Bool { if case .waiting? = snap.trouble { return true }; return false }
    /// 以前没连上的都不算了，从头来
    private func fresh() { halted = false; failure = nil; silent = 0; fails = 0; snap.tries = 0; retry?.cancel(); retry = nil; searchBegan = Self.now() }

    private func show() {
        var s = snap; s.name = target?.name ?? named
        if running, !asleep { s.trouble = trouble } else { s.online = false; s.trouble = nil }
        s.state = truth.map { t in var t = t; for c in (recent.map(\.command) + (flying.map { [$0.command] } ?? []) + waiting) { t.expect(c) }; return t } ?? snap.state
        snap = s; if s == shown { return }; shown = s; let f = onChange; out.async { f(s) }
    }
    private var named: String { switch choice { case .auto: return ""; case .host(let k, let n): return snap.hosts.first { $0.id == k }?.name ?? n ?? k; case .address(let a): return a } }

    /// 现在到底是哪一种没连好
    private var trouble: Trouble? {
        if snap.online { return nil }; if case .waiting? = failure, link != nil { return failure }
        if halted { return failure }
        guard let target else {
            if status == .denied { return .denied }; if !net.up { return .offline }
            if Self.now() - searchBegan < timing.search { return .searching }
            if case .host = choice { return .notFound(host: named) }; return .notFound(host: nil)
        }
        if !net.up, failure != nil { return .offline }
        return failure ?? .connecting(host: target.name)
    }

    private func found(_ l: [HostFinder.Host]) { guard running else { return }; snap.hosts = HostFinder.once(l.filter { !hides($0) }, before: snap.hosts, using: target?.to); status = .searching; let had = target != nil; aim(); if !had, target != nil { fails = 0; snap.tries = 0; connect() }; show() }
    private func searching(_ s: HostFinder.Status) { guard running else { return }; status = s; show() }

    private static func at(_ h: HostFinder.Host) -> Target { (h.name, h.endpoint, h.version) }
    /// 该连谁
    private func aim() {
        switch choice {
        case .address(let a): target = (a, HubLink.address(a), nil)
        case .host(let k, let n): if let h = snap.hosts.first(where: { $0.key == k }) ?? snap.hosts.first(where: { $0.name == n ?? k }) { target = Self.at(h) } else if link == nil { target = nil }
        case .auto:
            if let t = target, let h = snap.hosts.first(where: { $0.endpoint == t.to }) { target = Self.at(h) } // 认准一台就不来回跳
            else if link == nil || target == nil { target = snap.hosts.first.map(Self.at) }
        }
    }

    private func connect() {
        retry?.cancel(); retry = nil; guard running, !asleep, !halted, link == nil else { show(); return }; aim(); guard let target else { show(); return }
        if let v = target.version, v < 2 { halted = true; failure = .hostTooOld(host: target.name); show(); return }
        beginConnection(target)
    }
    private func resetSource(host: String?, targets: HostState.Targets?) {
        sourceHost = host?.isEmpty == false ? host : nil
        if sourceHost == nil, case .host(let key, let name) = choice, !key.isEmpty, key != name {
            sourceHost = key
        }
        sourceTargets = targets
        expectsRouting = false
        snap.sourceSelectionChanged = false
    }

    private func beginConnection(_ t: Target) {
        // A nonzero rate can displace a playing source as soon as the desktop reads the greeting.
        peeking = rate > 0 && (played || sourceHost != nil || sourceTargets != nil)
        checkedEndpoint = peeking ? t : nil
        open(t)
    }
    private func open(_ t: Target) {
        gen += 1; let g = gen, l = HubLink(); link = l; began = Self.now(); heard = began; ticked = began; probeEnds = nil; sent = 0; late = [:]; waiting = []; flying = nil; recent = []
        l.onLine = { [weak self] s in self?.q.async { if self?.gen == g { self?.line(s) } } }
        l.onClosed = { [weak self] e in self?.q.async { if self?.gen == g { self?.closed(e) } } }
        l.open(t.to, rate: peeking ? 0 : rate, name: name, id: id ?? HubLink.deviceID, timeout: max(1, Int(timing.quiet.rounded(.up)))); show()
    }

    /// 丢开现在这条连接，手里没传出去的声音一起丢。没回执的命令不留到下一次：隔了一阵再改音量会吓人一跳
    private func unlink(finishingSource: Bool = false) {
        gen += 1
        let l = link
        link = nil
        pipe.withLockUnchecked { p in if p.link != nil { p.dropped += l?.dropped ?? 0 }; p.link = nil }
        if finishingSource { l?.finishSource() } else { l?.close() }
        waiting = []; flying = nil; late = [:]; recent = []; snap.online = false; probeEnds = nil; peeking = false; checkedEndpoint = nil
    }

    private func endSource(_ problem: Trouble, selectionChanged: Bool = false) {
        unlink()
        retry?.cancel(); retry = nil
        halted = true; failure = problem; truth = nil; snap.state = nil
        snap.sourceSelectionChanged = selectionChanged
        show()
    }

    /// Verify both the read-only greeting and the actual stream, before publishing a PCM pipe.
    private func admitsSource(_ s: HostState) -> Bool {
        if let host = s.hostId, !host.isEmpty, sourceHost == nil { sourceHost = host }
        // A live change of the two switches is valid. Dropping the fields entirely is not.
        if (sourceHost != nil && sourceHost != s.hostId) ||
            (sourceTargets != nil && (s.targets == nil || (!snap.online && sourceTargets != s.targets))) ||
            (expectsRouting && s.receivers == nil) {
            endSource(.ended(why: .failed, say: ""), selectionChanged: true)
            return false
        }
        if s.receivers != nil { expectsRouting = true }
        if peeking {
            // Ownership on a capable host survives a rename. Different phones can have the same name.
            let ours = s.receivers == nil ? Self.same(s.source, name) : s.canRoute
            if played && s.phase != .off && !ours {
                endSource(.ended(why: .replaced, say: ""))
                return false
            }
            sourceTargets = s.targets
            let destination = checkedEndpoint
            unlink(); failure = nil
            if let destination { open(destination) }
            return false
        }
        // Some hosts send an idle snapshot before recognising the sender.
        if s.phase == .off || (s.receivers != nil && !s.canRoute) {
            if !snap.online && (s.phase == .off || s.phase == .connecting) { return false }
            endSource(.ended(why: s.phase == .off ? .turnedOff : .replaced, say: ""))
            return false
        }
        sourceTargets = s.targets
        return true
    }

    private func line(_ s: HostState) {
        heard = Self.now(); probeEnds = nil; silent = 0
        if rate > 0 && snap.online && s.phase == .waiting {
            endSource(.notAllowed(say: "", why: nil))
            return
        }
        if s.phase == .waiting { failure = .waiting(say: s.message, code: s.code, why: s.code == nil ? s.reason.flatMap(Trouble.Hold.init) : nil); fails = 0; snap.tries = 0; snap.online = false; show(); return }
        if rate > 0 && !admitsSource(s) { return }
        if rate > 0 { snap.sourceConnection = gen }
        if !snap.online { snap.online = true; onlineAt = heard; failure = nil; snap.tries = 0; if rate > 0 { played = true }; let l = link; pipe.withLockUnchecked { $0.link = l; $0.last = Self.now() } }
        truth = s
        if let n = s.acks {
            if let e = s.error, let c = flying?.number == n ? flying?.command : late[n] { let g = onRefused; out.async { g(c, e) } }
            if let f = flying, n >= f.number { flying = nil }; late = late.filter { $0.key > n }
        }
        flush(); show()
    }
    /// 主机报的来源是不是我们自己（它还没发现我们断了）。它会去掉引号、反斜杠、看不见的字，只留前 40 个
    private static func same(_ source: String, _ mine: String) -> Bool {
        func bare(_ t: String) -> String { String(t.filter { !$0.isWhitespace && $0 != "\"" && $0 != "\\" && !$0.unicodeScalars.allSatisfy { [.control, .format].contains($0.properties.generalCategory) } }.prefix(20)) }
        return !source.isEmpty && (bare(source).hasPrefix(bare(mine)) || bare(mine).hasPrefix(bare(source)))
    }

    private func flush() {
        guard let l = link, let t = truth, snap.online else { return }; let now = Self.now()
        recent.removeAll { now - $0.at > timing.settle }
        if t.acks == nil { for c in waiting { l.command(c); recent.append((c, now)) }; waiting = []; return } // 旧主机不回执，发了算数
        if let f = flying { if now - f.at < timing.ack { return }; late[f.number] = f.command; flying = nil } // 它还没办完，先发下一条；办砸了照样认得出是哪条
        if waiting.isEmpty { return }; let c = waiting.removeFirst(); sent += 1; flying = (c, sent, now); l.command(c)
    }
    private static func slider(_ c: String) -> String? { let k = c.prefix { $0 != " " }; return ["podvol", "speaker", "offset", "latency", "rear", "mute", "link", "output", "pod"].contains(k) ? String(k) : nil }

    private var interruptedRequest: Bool {
        rate > 0 && waitingForAllow && (played || sourceHost != nil || sourceTargets != nil)
    }
    private func closed(_ e: HubLink.End) {
        if interruptedRequest {
            switch e {
            case .bye: break // Keep the desktop's explicit reason.
            default: endSource(.notAllowed(say: "", why: nil)); return
            }
        }
        let who = target?.name ?? named, steady = snap.online && Self.now() - onlineAt > timing.steady; unlink(); if steady { fails = 0 }
        switch e {
        case .bye(let s):
            halted = true
            switch s.reason {
            case "not_allowed": failure = .notAllowed(say: s.message, why: s.errorCode.flatMap(Trouble.Refusal.init))
            case "too_old": failure = .appTooOld
            case "replaced": failure = .ended(why: .replaced, say: s.message)
            case "failed": failure = .ended(why: .failed, say: s.message)
            default: failure = .ended(why: .turnedOff, say: s.message)
            }
            show(); return
        case .denied: failure = .denied
        case .refused: failure = .notRunning(host: who)
        case .unreachable: failure = .unreachable(host: who)
        case .lost: failure = .lost(host: who)
        case .silent:
            // 接了就挂：偶尔一次可能是它正在重启。接连两次，知道版本对得上就是它不要我们，不知道版本多半是太旧
            silent += 1; if silent < 2 { failure = .unreachable(host: who) } else { switch target?.version { case 2?: failure = .turnedAway(host: who); case let v? where v > 2: failure = .appTooOld; default: failure = .hostTooOld(host: who) } }
        }
        later()
    }

    private func later() {
        let w = timing.waits, s = w.isEmpty ? 1 : w[min(fails, w.count - 1)]; fails += 1; snap.tries += 1
        // 自动挑的那台连着三次连不上（断电了，名单里还没消失），换下一台试试
        if choice == .auto, fails % 3 == 0, snap.hosts.count > 1, let i = snap.hosts.firstIndex(where: { $0.endpoint == target?.to }) { target = Self.at(snap.hosts[(i + 1) % snap.hosts.count]); silent = 0 }
        let job = DispatchWorkItem { [weak self] in self?.connect() }; retry?.cancel(); retry = job; q.asyncAfter(deadline: .now() + s, execute: job); show()
    }

    /// 换了网：连着的给它一点时间证明自己还活着；没连着的马上再试
    private func moved(_ p: NetPath) {
        // 头一回报的，是现在在哪张网，不是换了网。停了再开，就跟停之前那张比
        let old = net, first = !sawNet; net = p; sawNet = true; defer { show() }; if first || p == old { return }
        guard running, !asleep else { strayed = strayed || p.key != old.key; return }
        // 换到另一张网：名单是上一张网的，清掉重找（新的 browser 什么都没找到时不会吭声）。原来那台先直接试一次，多半还在
        if p.key != old.key, p.up { snap.hosts = []; finder.stop(); finder.start(); searchBegan = Self.now() }
        if halted { return }
        if link != nil { probe() } else if p.up { fails = 0; snap.tries = 0; silent = 0; retry?.cancel(); retry = nil; if let t = target, (t.version ?? 2) >= 2 { beginConnection(t) } else { connect() } }
    }
    private func probe() { if probeEnds == nil { probeEnds = Self.now() + timing.probe } }

    private func tick(on: Bool) {
        ticker?.cancel(); ticker = nil; if !on { return }; ticked = Self.now()
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50)); t.setEventHandler { [weak self] in self?.tick() }; t.resume(); ticker = t
    }
    private func tick() {
        let now = Self.now(), slept = now - ticked > 1; ticked = now
        if link != nil {
            // 这个程序刚才被系统挂起过：收到的话可能还排在后面没轮到，别急着剪
            if slept { heard = max(heard, now - timing.quiet + timing.probe); if probeEnds != nil { probeEnds = now + timing.probe } }
            if let p = probeEnds { if now > p { cut(true) } } else if now - heard > timing.quiet { cut(false) }
            if rate > 0, snap.online, let l = pipe.withLockUnchecked({ p -> HubLink? in if let l = p.link, now - p.last > 3 { p.last = now; return l }; return nil }) { l.pcm(Data()) } // 一阵没声音也要吭一声，主机十秒没收到会当断了
            if snap.online { flush() }
        }
        show()
    }
    /// 主机不吭声了
    private func cut(_ soon: Bool) {
        if interruptedRequest { endSource(.notAllowed(say: "", why: nil)); return }
        let was = snap.online || waitingForAllow, who = target?.name ?? named
        unlink(); failure = was ? .lost(host: who) : .unreachable(host: who)
        if soon { fails = 0; snap.tries = 0; connect() } else { later() }
    }
}
