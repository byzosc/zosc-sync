// 菜单栏面板背后的东西：把“传给别的电脑”和“这台 Mac 自己当主机”收成同一套开关、滑条和一句话
import AppKit
import Combine
import Foundation
import Network
@preconcurrency import OscSyncHost
import OscSyncShared

/// 声音放到哪
public enum Place: Hashable { case auto, here, host(String) }

@MainActor
public final class Model: ObservableObject {
    /// 编译时可以写死一个主机地址（自己用）；没写就在局域网里找
    private let fixed: String?
    @Published public private(set) var place: Place
    @Published public private(set) var hosts: [HostFinder.Host] = []
    private var announcements: [HostFinder.Host] = []
    @Published public private(set) var on = false
    /// 接收模式只在这次显式加入期间有效，退出或断线不自动恢复。
    @Published public private(set) var receiverStatus: MacReceiver.Status?
    private let makeReceiverSpeaker: () throws -> SpeakerOut
    private weak var localReceiver: MacReceiver?
    private var receiverSelected = false
    @Published private(set) var receiverLevel: MixerOutput?
    @Published private(set) var receiverBoost = false
    private weak var displayedDevice: ReceiverVolume?
    // A muted device may still report its old (possibly loud) volume after
    // a write. Only the last local gesture can authorize a single unmute.
    private struct PendingRestore {
        let target: Double
        let deadline: TimeInterval
        var earlier: Set<Double>
    }
    private var pendingRestore: PendingRestore?

    // Mirror hardware keys on the existing panel refresh. Merely receiving
    // a stream or opening the panel must never write a system setting.
    private func readReceiverControls() {
        let active = receiverStatus == .receiving ? localReceiver : nil
        let boosted = active?.quietBoost ?? false
        if receiverBoost != boosted { receiverBoost = boosted }
        let device = visiblePanels.isEmpty ? nil : active?.outputDevice
        if device !== displayedDevice || leaving { pendingRestore = nil }
        displayedDevice = device
        var row: MixerOutput?
        if let d = displayedDevice, let level = d.outputVolume, (0...100).contains(level) {
            if let request = pendingRestore {
                if clock() >= request.deadline || !d.outputMuted {
                    pendingRestore = nil
                } else if level == request.target {
                    pendingRestore = nil
                    if d === active?.outputDevice { d.outputMuted = false }
                } else if !request.earlier.contains(level) {
                    // A hardware key or another app took control.
                    pendingRestore = nil
                }
            }
            row = MixerOutput(id: "receiver-output", name: W("Mac output volume"),
                              gain: Int(level.rounded()), enabled: !d.outputMuted)
        } else { pendingRestore = nil }
        if receiverLevel != row { receiverLevel = row }
    }

    func setReceiverBoost(_ enabled: Bool) {
        guard receiverStatus == .receiving, !leaving, let localReceiver else { return }
        localReceiver.quietBoost = enabled
        readReceiverControls()
    }

    func adjustReceiverVolume(_ value: Int?) {
        guard receiverStatus == .receiving, !leaving, let d = displayedDevice,
              d === localReceiver?.outputDevice, receiverLevel != nil, let current = d.outputVolume else { return }
        let now = clock()
        let previous = pendingRestore.flatMap { now < $0.deadline ? $0 : nil }
        pendingRestore = nil
        // Another tap must not open the speaker at the old volume.
        if value == nil, previous != nil, d.outputMuted { readReceiverControls(); return }
        if let target = value ?? (current == 0 ? 10 : nil) {
            guard (0...100).contains(target) else { return }
            if target > 0, d.outputMuted {
                var earlier = previous?.earlier ?? []
                if let previous { earlier.insert(previous.target) }
                earlier.insert(current)
                pendingRestore = PendingRestore(target: Double(target), deadline: now + 1, earlier: earlier)
            }
            d.outputVolume = Double(target)
        } else {
            d.outputMuted = !d.outputMuted
        }
        readReceiverControls()
    }
    private var receiverTurn = 0, leaving = false
    @Published private(set) var speakerShortcut: HostFinder.Host?
    private var lastSpeakerHostID: String?
    /// 发声源时，本机喇叭是独立勾选的回传音箱。只保存到这一轮发送结束。
    @Published public private(set) var playOnMac = false
    @Published public private(set) var monitorStatus: MacReceiver.Status?
    private var monitorRoute: HostKeeper.ReceiverRoute?, monitorTurn = 0
    private var monitorID: String?, monitorSelected = false
    // The source roster can briefly outlive the local monitor connection.
    private var leavingMonitors = Set<String>()
    /// 圆盘、两句话、一个按钮
    @Published public private(set) var face = Face(.off, "")
    /// 控件照着它画：连着时是主机报来的，没连时是上次的
    @Published public private(set) var state = HostState()
    @Published public private(set) var targets: OutputTargets?
    @Published public private(set) var targetsPending = false
    @Published private(set) var targetCode: String?
    @Published private(set) var wrongComputer = false
    @Published private(set) var computerRecovery: OutputControl.Recovery?
    var needsComputerRetry: Bool { wrongComputer || computerRecovery != nil }
    @Published private var previewAccess: Trouble?
    private var previewBlocked: Bool { needsComputerRetry || previewAccess != nil }
    private var localForThisPanel = false
    // 面板只显示输出。空闲时优先使用已经有接收器加入的本机，否则由可用的电脑分发。
    private var automaticPanel = false
    // 临时切回本机时也要记住上一台，避免空列表之后把同名新电脑当成原机。
    private var mixerHost: (id: String, name: String)?
    private var restoredLevels: [String: Int] = [:]
    @Published private var preparedLevels: [String: Int] = [:]
    private struct SavedGroup {
        let key: MixerLayoutKey
        var levels: [String: Int]
    }
    @Published private var savedGroup: SavedGroup?
    private var confirmedGroup: SavedGroup?
    private var previewGroup: SavedGroup? {
        guard !local, !on, !was.on, !asleep, !asSpeaker, let savedGroup,
              outputControl.idleLayout == savedGroup.key else { return nil }
        return savedGroup
    }

    private func snapshotGroup() -> SavedGroup? {
        guard was.on, was.link.online, state.canRoute, let key = MixerLayoutKey(state),
              let route = was.link.receiverRoute, let latest = source.keeper.replayState(for: route),
              MixerLayoutKey(latest) == key else { return nil }
        var levels = [String: Int]()
        // Only restore an output seen on in both snapshots. A pending switch
        // never grants permission to play. Honor a last quieter gesture, but
        // do not increase the replay gain on an unconfirmed request.
        let selected = Set((state.receivers ?? []).filter { $0.on && $0.volume > 0 }.map(\.id))
        for item in latest.receivers ?? [] where item.on && selected.contains(item.id) {
            guard !leavingMonitors.contains(item.id), !latest.pendingSwitches.contains(item.id) else { continue }
            let volume = min(item.volume, latest.pendingGains[item.id] ?? item.volume)
            if volume > 0 { levels[item.id == monitorID ? "monitor" : item.id] = volume }
        }
        return levels.isEmpty ? nil : SavedGroup(key: key, levels: levels)
    }

    private func confirmAndStart() {
        // Take only the outputs the user could actually see when pressing Play.
        if var group = previewGroup {
            let available = Set(mixerOutputs.filter { $0.level > 0 }.map(\.id))
            group.levels = group.levels.filter { available.contains($0.key) }
            confirmedGroup = group
        }
        savedGroup = nil
        start()
    }

    private func restoreConfirmedGroup(_ current: HostState) {
        guard let group = confirmedGroup else { return }
        confirmedGroup = nil
        guard current.canRoute, MixerLayoutKey(current) == group.key, !asleep,
              !asSpeaker, was.link.receiverRoute != nil else { return }
        for (key, level) in group.levels {
            if key == "monitor" {
                preparedLevels[key] = level
                playOnMac = true
            } else if current.receivers?.contains(where: { $0.id == key }) == true {
                preparedLevels[key] = level
            }
        }
    }
    private var waitingForStart: OutputTargets?
    // A computer may advertise on two interfaces or keep its old name
    // briefly. Rotate only when the existing retry is due, never on a
    // roster update while a working preview or an access request is open.
    private func retryAlternateService() {
        guard fixed == nil, let failed = outputControl.retryEndpoint,
              let current = target, current.endpoint == failed,
              let key = current.key, !key.isEmpty,
              let row = hosts.firstIndex(of: current) else { return }
        let paths = announcements.filter { $0.key == key && ($0.version ?? 2) >= 2 }
        guard let index = paths.firstIndex(where: { $0.endpoint == failed }) else { return }
        let ordered = paths.dropFirst(index + 1) + paths.prefix(index)
        if let other = ordered.first(where: { $0.endpoint != failed }) { hosts[row] = other }
    }

    private func prepareMixer() {
        guard automaticPanel, !visiblePanels.isEmpty, !fresh, !was.on, !asSpeaker, !visited,
              !mac.sync.wanted, !mac.sync.napping, !targetsPending, !asleep, posed == nil else { return }
        retryAlternateService()
        let desired: Place
        if localForThisPanel || mac.sync.hasJoinedSpeakers { desired = .here }
        else if fixed != nil { desired = .auto }
        else if let host = preferredComputer {
            desired = .host(host.id)
            if let key = host.key { mixerHost = (key, host.name) }
        } else { desired = .here }
        guard desired != place else { return }
        endMonitor()
        savedGroup = nil; confirmedGroup = nil
        place = desired
        preparedLevels.removeAll(); wishes.removeAll()
        recall()
        if desired == .here { mac.look() }
    }

    private var preferredComputer: HostFinder.Host? {
        if let old = mixerHost {
            if let same = hosts.first(where: { $0.key == old.id }) { return same }
            if hosts.contains(where: { $0.name == old.name }) { return nil }
        }
        return target ?? hosts.first
    }

    var replacementComputer: HostFinder.Host? {
        guard let old = mixerHost, fixed == nil, place == .here, !on, !was.on, !visited,
              !asSpeaker, !asleep, !listening, !targetsPending, !speakerBusy,
              !mac.sync.hasJoinedSpeakers, !hosts.contains(where: { $0.key == old.id }) else { return nil }
        let namesakes = hosts.filter { $0.name == old.name }
        guard namesakes.count == 1, let host = namesakes.first, host.key != nil else { return nil }
        return host
    }

    func selectReplacement(_ host: HostFinder.Host) {
        guard host == replacementComputer else { return }
        choose(.host(host.id))
    }

    var previousSpeakers: [RecallSpeaker] {
        guard local, live, !targetsPending, !asleep, !listening, !asSpeaker else { return [] }
        return mac.sync.suggestedSpeakers
    }
    func restoreSpeakers(_ visible: [RecallSpeaker]) {
        guard local, !visible.isEmpty else { return }
        mac.sync.recall(visible) { [weak self] added in
            DispatchQueue.main.async {
                if added != visible.count { self?.say(W("Some speakers are no longer available")) }
                self?.refresh()
            }
        }
    }

    var mixerOutputs: [MixerOutput] {
        guard !asSpeaker, !previewBlocked else { return [] }
        let saved = previewGroup?.levels
        let pair = targets ?? state.targets.map { OutputTargets(speaker: $0.speaker, pod: $0.pod) }
        var rows = [MixerOutput]()
        let peer = local ? W("This Mac") : target?.name ?? placeName
        let speaker = state.speakerVolume.map { Int($0.rounded()) } ?? 30
        if state.outputs?.isEmpty != true || state.speakerVolume != nil {
            rows.append(MixerOutput(id: "speaker", name: peer, gain: speaker, enabled: pair?.speaker ?? true))
        }
        if state.pods?.isEmpty == false || (on && pair?.pod == true) || (state.pods == nil && state.pod != nil) {
            let name = speakerName(pod: true)
            let title = name == W("The other speaker") || name.isEmpty ? "HomePod" :
                name.localizedCaseInsensitiveContains("HomePod") ? name : "HomePod · " + name
            rows.append(MixerOutput(id: "podvol", name: title, gain: Int((state.podVolume ?? 30).rounded()), enabled: pair?.pod ?? true))
        }
        if showsMacOutput {
            let monitorGain = localMonitor.map { state.pendingGains[$0.id] ?? $0.volume }
            let level = preparedLevels["monitor"] ?? saved?["monitor"] ?? monitorGain ?? 30
            rows.append(MixerOutput(id: "monitor", name: W("This Mac"), gain: level,
                                    enabled: playOnMac || saved?["monitor"] != nil))
        }
        let extra = !local && !on && !live ? (outputControl.receivers ?? []) : otherSpeakers
        for item in extra {
            let staged = preparedLevels[item.id] ?? saved?[item.id]
            let gain = was.on ? (state.pendingGains[item.id] ?? item.volume) : item.volume
            rows.append(MixerOutput(id: item.id, name: Bars.title(item, among: extra), gain: staged ?? gain,
                                    enabled: staged.map { $0 > 0 } ?? (local || on ? item.on : false)))
        }
        return rows
    }

    var mixerTitle: String {
        let n = mixerOutputs.count
        if on && face.mood == .lock && state.mute != true {
            let active = mixerOutputs.filter { $0.level > 0 }.count
            if active > 1 { return W("\(active) speakers playing") }
        }
        return n == 1 ? W("1 speaker") : W("\(n) speakers")
    }

    func toggleMixer(_ output: MixerOutput) {
        let saved = restoredLevels[output.id] ?? (output.gain > 0 ? output.gain : 30)
        changeMixer(output.id, to: output.level > 0 ? 0 : saved)
    }

    /// The speaker button always acts on just that speaker. Only a volume
    /// gesture follows the chain. Never re-enable another output on a stale report.
    func adjustMixer(_ move: MixerMove, to value: Int, final: Bool) {
        guard !targetsPending, !listening, !asSpeaker, local || !on || live else { return }
        let rows = mixerOutputs
        guard rows.contains(where: { $0.id == move.key }) else { return }
        let levels = move.levels(at: value)
        var pair = targets
        for row in rows {
            guard let level = levels[row.id],
                  row.id == move.key || (linked && row.enabled && row.level > 0) else { continue }
            if level == 0 {
                guard final, row.level > 0 else { continue }
                // Submit both primary switches together, after all gain changes.
                if pair != nil && (row.id == "speaker" || row.id == "podvol") {
                    restoredLevels[row.id] = row.level
                    if row.id == "speaker" { pair?.speaker = false } else { pair?.pod = false }
                } else { changeMixer(row.id, to: 0) }
            } else if final || row.level > 0 {
                changeMixer(row.id, to: level)
            }
        }
        if let pair, pair != targets {
            if local { send(pair.command); refresh() } else { outputControl.select(pair) }
        }
    }

    func changeMixer(_ key: String, to value: Int) {
        guard (0...100).contains(value), !listening, !asSpeaker,
              let row = mixerOutputs.first(where: { $0.id == key }) else { return }
        if value == 0 && row.level > 0 { restoredLevels[key] = row.level }
        if value > 0 { restoredLevels[key] = value }
        // Manual additions belong to the same layout as a restored group.
        // Keep them in the preview until the source confirms that layout.
        if !local, !was.on, !on, !asleep, key != "speaker", key != "podvol",
           let layout = outputControl.idleLayout {
            var group = previewGroup ?? SavedGroup(key: layout, levels: [:])
            group.levels[key] = value > 0 ? value : nil
            savedGroup = group
            return
        }
        let active = value > 0
        switch key {
        case "speaker", "podvol":
            guard !targetsPending else { return }
            let pod = key == "podvol"
            if active {
                if row.gain != value {
                    send("\(key) \(value)")
                }
                if !row.enabled { setTarget(pod: pod, on: true) }
            } else if row.enabled {
                if targets != nil { setTarget(pod: pod, on: false) }
                else { send("\(key) 0") }
            }
        case "monitor":
            if !active { preparedLevels[key] = nil; setPlayOnMac(false); return }
            if let item = localMonitor, item.on { changeExtra(item.id, volume: value) }
            else { preparedLevels[key] = value; setPlayOnMac(true) }
        default:
            if !local && !on {
                preparedLevels[key] = active ? value : nil
                return
            }
            guard local || state.canRoute else { return }
            if !active { changeExtra(key, enabled: false); return }
            if row.enabled { changeExtra(key, volume: value) }
            else { enableExtra(key, volume: value) }
        }
    }
    private func enableExtra(_ key: String, volume: Int) {
        guard state.receivers?.contains(where: { $0.id == key }) == true else { return }
        let commands = ["rvol \(key) \(volume)", "receiver \(key) 1"]
        if local { commands.forEach { send($0) } }
        else if state.canRoute, let route = was.link.receiverRoute {
            commands.forEach { source.keeper.send($0, using: route) }
        }
    }
    private func applyMixerLevels() {
        guard was.on, was.link.online, state.canRoute, was.link.receiverRoute != nil else { return }
        let ready = preparedLevels.filter { $0.key != "monitor" }
        for (key, level) in ready {
            preparedLevels[key] = nil
            enableExtra(key, volume: level)
        }
    }
    func startMixer() {
        guard !wrongComputer else { return }
        let list = mixerOutputs
        guard !targetsPending, !list.isEmpty else { return }
        if let pair = targets {
            let speaker = list.contains { $0.id == "speaker" && $0.level > 0 }
            let pod = list.contains { $0.id == "podvol" && $0.level > 0 }
            let selected = OutputTargets(speaker: speaker, pod: pod)
            if selected != pair {
                waitingForStart = selected
                if local { send(selected.command) } else { outputControl.select(selected) }
                return
            }
        }
        confirmAndStart()
    }

    private let outputControl = OutputControl()
    private var chosenOutputs: [String: OutputTargets] = [:]
    private var asleep = false
    /// 正在问要不要允许的那台
    @Published public private(set) var visitor: Gate.Visitor?
    /// 让不让别的设备放到这台 Mac
    @Published public private(set) var open = false
    /// 上面那个开关下面的一句，和它是不是坏消息
    @Published public private(set) var guests = ""
    @Published public private(set) var guestsBad = false
    var sharingNote: String {
        guard open else { return W("Turn on to let phones and computers on this network find this Mac.") }
        return guests.isEmpty ? W("Announcing this Mac on your network…") : guests
    }
    /// 网页遥控的网址
    @Published public private(set) var page: String?
    @Published public private(set) var pageTrouble = ""
    public struct Allowed: Equatable, Identifiable { public let id: String, name: String }
    @Published public private(set) var allowed: [Allowed] = []
    /// 占用圆盘下面原有的第二行，不挪动「停下」
    @Published private(set) var hint = ""
    @Published private(set) var builtIn = false
    /// 还问不问没来过的设备
    @Published public private(set) var newcomers = true
    /// 屏幕上那个二维码；joined：刚扫码进来的那台
    @Published public private(set) var invitation: Invitation?
    @Published public private(set) var joined: Joined?
    /// 界面说哪种话
    @Published public private(set) var tongue: Tongue
    /// 齐了，但圆盘还没合上的那一下，接着说之前的话
    private(set) var before = Face(.drift, W("Getting in sync"), W("Takes a few seconds"))
    /// 头一次打开：先说一声自己在哪、接下来系统会问什么，点了「好」才开始找，免得系统的框凭空冒出来
    @Published public private(set) var fresh: Bool
    /// 登录 Mac 时自己打开
    @Published public private(set) var atLogin = false
    public struct Invitation: Equatable { public var url: String, dots: [[Bool]] }
    public struct Joined: Equatable { public var id: String, name: String, from: String; public init(id: String, name: String, from: String) { self.id = id; self.name = name; self.from = from } }

    public let mac: MacHost, source: MacSource; private let finder: HostSearch, box: UserDefaults, events: MacEvents
    private var wishes: [String: String] = [:], polling: Timer?, was = MacSource.Status(), denied = false, told = Told(), recalled: String?, eyes: Onlooker?; private let login: LoginItem?
    private var dismissed = false, showingLocal = false, visiblePanels = Set<UUID>()
    private var lostAt: TimeInterval?, pending: [String] = [], clearHint: Task<Void, Never>?
    private let clock: () -> TimeInterval
    /// 弹窗去问；测试和画样子时不弹
    public var ask: (Gate.Visitor) -> Void = { _ in }
    /// 不用问了，把窗收掉。第二个是为什么
    public var askDone: (Gate.Visitor, Gate.End) -> Void = { _, _ in }

    public init(settings: UserDefaults = .standard, fixed: String? = nil, mac: MacHost? = nil, source: MacSource? = nil, finder: HostSearch? = nil, events: MacEvents = MacEvents(), login: LoginItem? = nil, receiverSpeaker: @escaping () throws -> SpeakerOut = MacReceiver.localSpeaker, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        makeReceiverSpeaker = receiverSpeaker
        // 以前用过的（有编号、有选过的电脑）不算头一次
        box = settings; self.events = events; self.login = login; atLogin = login?.isOn() ?? false; fresh = !settings.bool(forKey: "greeted") && !["deviceID", "host", "host.id"].contains { settings.object(forKey: $0) != nil }
        self.fixed = fixed.flatMap { $0.isEmpty ? nil : $0 }; let m = mac ?? MacHost(settings: settings); self.mac = m
        self.source = source ?? MacSource(keeper: HostKeeper(rate: 48000, name: Host.current().localizedName ?? "Mac")); self.finder = finder ?? HostFinder()
        let old = settings.string(forKey: "host") ?? ""; place = settings.string(forKey: "place") == "here" ? .here : old.isEmpty ? .auto : .host(old)
        tongue = Tongue(rawValue: settings.string(forKey: "lang") ?? "") ?? .system; Tongue.use(tongue)
        if self.fixed != nil, place != .here { place = .auto }
        if case .host(let id) = place, let name = settings.string(forKey: "hostName") {
            mixerHost = (id, name)
        }
        recall()
        outputControl.changed = { [weak self] failed in
            if failed {
                self?.waitingForStart = nil
                if self?.outputControl.wrongHost == true {
                    self?.discardPreviewSelections()
                    self?.say(W("Computer ID changed. Search again in Devices."))
                } else { self?.say(W("The computer couldn’t change the speakers")) }
            }
            self?.refresh()
        }
        outputControl.confirmed = { [weak self] pair in
            guard let self else { return }
            self.chosenOutputs[self.remoteKey ?? ""] = pair
            if self.was.on { self.source.selectedOutputs = pair }
        }
        self.source.onChange = { [weak self] s in MainActor.assumeIsolated { self?.sourced(s) } }
        self.source.keeper.onRefused = { [weak self] command, why in
            MainActor.assumeIsolated {
                guard let self, self.was.on else { return }
                if let id = self.monitorID, command == "receiver \(id) 1" { self.endMonitor() }
                let reason = Face.readable(why, self.was.link.state?.lang)
                self.say(reason.isEmpty ? W("The computer couldn’t do that") : reason)
            }
        }
        m.sync.changed = { [weak self] _ in Task { @MainActor in self?.refresh() } }; m.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
        m.gate.ask = { [weak self] v in Task { @MainActor in
            guard let self else { return }; self.visitor = v
            if self.visiblePanels.isEmpty { self.ask(v) }
        } }
        m.gate.withdraw = { [weak self] v, why in Task { @MainActor in if self?.visitor == v { self?.visitor = nil; self?.askDone(v, why) } } }
        m.gate.welcomed = { [weak self] id, name, from in Task { @MainActor in self?.invitation = nil; self?.joined = Joined(id: id, name: name, from: from); self?.refresh() } }
        self.source.keeper.hides = { [weak m] h in h.key != nil && h.key == m?.gate.hostId }
    }

    deinit { polling?.invalidate(); clearHint?.cancel() }

    /// 开始干活：找主机、听系统的事。画样子时不调
    public func begin() {
        let mine = mac.gate.hostId
        finder.onFound = { [weak self] l in MainActor.assumeIsolated {
            guard let self, !self.asleep else { return }
            self.announcements = l.filter { $0.key != mine }
            self.hosts = HostFinder.once(self.announcements, before: self.hosts, using: self.outputControl.endpoint)
            if !self.hosts.isEmpty { self.finishComputerSearch() }
            self.denied = false
            if !l.isEmpty { self.mac.net.allowed() }
            self.refresh()
        } }
        finder.onStatus = { [weak self] s in MainActor.assumeIsolated {
            guard let self, !self.asleep else { return }
            self.denied = s == .denied
            if s == .denied { self.mac.net.denied() }
            self.refresh()
        } }
        let s = events.sleep, w = events.wake
        events.sleep = { [weak self, mac] in
            s(); mac.slept()
            Task { @MainActor in
                guard let self else { return }
                self.asleep = true
                self.finishComputerSearch()
                self.finder.stop()
                self.announcements.removeAll()
                self.hosts.removeAll()
                self.endMonitor(); self.setReceiver(false); self.refresh()
            }
        }
        events.wake = { [weak self, mac] in
            w(); mac.woke()
            Task { @MainActor in
                guard let self else { return }
                let resuming = self.asleep
                self.asleep = false
                // Only resume browsing. The source and the host handle their own wake events.
                if resuming && !self.fresh && self.fixed == nil { self.finder.start() }
                guard self.was.on, self.lostAt != nil || self.was.link.online else { return }
                self.lostAt = self.clock()
            }
        }
        events.listen()
        let e = Onlooker(); eyes = e; mac.gate.away = { [weak e] in e?.away() }; if !fresh { look() }
        polling = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }; refresh()
    }

    private func look() { if fixed == nil { finder.start() }; if mac.wantsGuests { mac.setOpen(true) }; if toMac { mac.look() } }
    /// 菜单栏和重新打开 App 的窗口可能同时可见。最后一个面板收起才弹出未答的卡片。
    func panel(_ id: UUID, visible: Bool) {
        if visible { automaticPanel = true }
        let hidden = visiblePanels.isEmpty
        if visible { visiblePanels.insert(id) } else { visiblePanels.remove(id) }
        if visiblePanels.isEmpty { localForThisPanel = false }
        if hidden != visiblePanels.isEmpty, posed == nil { refresh() }
        guard hidden != visiblePanels.isEmpty, let v = visitor else { return }
        if visible { askDone(v, .away) } else { ask(v) }
    }

    private func say(_ text: String, for seconds: TimeInterval = Osc.Wait.toast) {
        clearHint?.cancel(); hint = text
        guard !text.isEmpty else { return }
        clearHint = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.hint = ""
        }
    }
    /// 看过那张小卡片，点了「好」
    public func greet() { guard fresh else { return }; fresh = false; box.set(true, forKey: "greeted"); look() }
    /// nil：这一份程序管不了（测试、命令行）
    public var canOpenAtLogin: Bool { login != nil }
    /// 在系统设置里也能关，所以打开设置那一页时再看一眼
    public func lookAtLogin() { let v = login?.isOn() ?? false; if v != atLogin { atLogin = v } }
    public func setAtLogin(_ v: Bool) { login?.set(v); lookAtLogin() }

    // MARK: 放到哪

    /// 选的那台叫什么：它没开的时候也说得出名字
    private var hostName: String? { box.string(forKey: "hostName") }
    /// 固定目的地的版本不搜电脑。切到本机后，菜单里仍要有回去的入口。
    var fixedName: String? { fixed == nil ? nil : (was.link.state?.hostName ?? W("The computer")) }

    /// 自动挑选时，连接那头有可能已经在试第二台了。
    private func match(_ list: [HostFinder.Host], id: String?, name: String) -> HostFinder.Host? {
        if let id { return HostFinder.selected(in: list, id: id, name: name) }
        let matches = list.filter { $0.name == name }
        return matches.count == 1 ? matches.first : nil
    }
    public var target: HostFinder.Host? {
        if case .host(let k) = place { return match(hosts, id: k, name: hostName ?? k) }
        guard place == .auto, fixed == nil else { return nil }
        if was.on, !was.link.name.isEmpty { return match(hosts, id: was.link.online ? was.link.state?.hostId : nil, name: was.link.name) }
        return hosts.first
    }
    private var destination: String {
        switch place {
        case .here: return W("This Mac")
        case .host(let k): return target?.name ?? hostName ?? k
        case .auto:
            if let fixedName { return fixedName }
            if was.on, !was.link.name.isEmpty { return was.link.name }
            return target?.name ?? W("Any computer nearby")
        }
    }
    public var placeName: String { local ? W("This Mac") : destination }
    /// 远端放行了就能调音量。本机只有在引擎开起来以后才能自动对齐。
    public var live: Bool { posed ?? (local ? state.phase == .on : was.on && was.link.online) }
    private var posed: Bool?
    /// 音箱叫什么：主机说了就用它说的。选的那个 HomePod 这会儿不在，也说得出名字
    func speakerName(pod: Bool) -> String {
        if pod { return state.pods?.first { $0.on }?.name ?? podName ?? W("The other speaker") }
        return state.outputs?.first { $0.on }?.name ?? (state.speaker.isEmpty ? local ? W("This Mac") : W("Computer speakers") : state.speaker)
    }

    /// 正在用麦克风对齐
    public var listening: Bool { state.calibration == "running" }
    var canCalibrate: Bool {
        live && state.phase == .on && !listening && state.mute != true && !targetsPending && !asSpeaker &&
            targets?.both != false && state.targets?.speaker != false && state.targets?.pod != false &&
            state.offset != nil
    }
    /// 对齐完说的那句；没让用麦克风的话，另给一个去设置的按钮
    var alignWords: String {
        if local { return mac.sync.aligning.words }; let s = Face.readable(state.message, state.lang)
        switch state.calibration { case "done": return s.isEmpty ? W("Aligned") : s; case "failed": return s.isEmpty ? W("That did not work. It needs a microphone and a quiet room") : s; case "running": return s; default: return "" }
    }
    var needsMicrophone: Bool { local && mac.sync.aligning.problem == .microphone }
    /// 微调从哪儿往两边走
    var measured: Double? { state.offsetAuto }

    // MARK: 发声音的同时，接收主机排好时间的同一份混音

    var showsMacOutput: Bool {
        !local && !asSpeaker && (outputControl.supportsReceivers || was.link.receiverRoute != nil || playOnMac)
    }

    var otherSpeakers: [HostState.Receiver] {
        if local && !asSpeaker { return state.receivers ?? [] }
        guard was.on, was.link.online, was.link.receiverRoute != nil, state.canRoute else { return [] }
        return (state.receivers ?? []).filter { $0.id != monitorID && !leavingMonitors.contains($0.id) }
    }
    var localMonitor: HostState.Receiver? {
        guard playOnMac, let id = monitorID else { return nil }
        return state.receivers?.first { $0.id == id }
    }
    func changeExtra(_ id: String, enabled: Bool? = nil, volume: Int? = nil) {
        if local {
            guard !asSpeaker, !listening, let item = state.receivers?.first(where: { $0.id == id }) else { return }
            if let enabled, item.on != enabled { send("receiver \(id) \(enabled ? 1 : 0)") }
            else if let volume, item.on, (0...100).contains(volume), volume != item.volume { send("rvol \(id) \(volume)") }
            return
        }
        guard was.on, was.link.online, let route = was.link.receiverRoute, state.canRoute,
              !state.pendingSwitches.contains(id), let item = state.receivers?.first(where: { $0.id == id }) else { return }
        if let enabled, item.on != enabled, !listening {
            source.keeper.send("receiver \(id) \(enabled ? 1 : 0)", using: route)
        } else if let volume, item.on, (0...100).contains(volume) {
            // The keeper compares with the latest queued value. Two events
            // can arrive here before either is reflected in the UI snapshot.
            source.keeper.send("rvol \(id) \(volume)", using: route)
        }
    }

    /// 混音时钟的估计值，不能代替对播放器、网络和音箱的端到端测量。
    var videoLead: Int? {
        guard live, state.phase == .on, targets?.pod == true, !listening,
              let frames = state.latency, [11025, 22050, 66150].contains(frames),
              let lag = state.captureLag, let offset = state.offset, (-200...1500).contains(offset) else { return nil }
        let ms = Double(frames) / 44.1 + offset + lag
        return max(0, Int((ms / 25).rounded()) * 25)
    }
    var videoNote: String {
        if let ms = videoLead {
            return W("If the picture is early, try advancing the audio by about \(ms) ms in your video player.")
        }
        return ""
    }

    private var movie: Process?
    private var moviePipe: Pipe?
    @Published private(set) var showingMovie = false

    var movieDelay: Int? {
        // A remote visitor's soundtrack cannot be adjusted by a local player.
        guard !asSpeaker, !visited, !targetsPending, !asleep, on,
              (local ? mac.sync.ownSound != nil : was.on && was.link.online),
              let delay = videoLead, (0...5000).contains(delay) else { return nil }
        return delay
    }

    func chooseMovie() {
        guard !showingMovie, let delay = movieDelay, let app = Bundle.main.executableURL else { return }
        let task = Process(), pipe = Pipe()
        task.executableURL = app.deletingLastPathComponent().appendingPathComponent("OscSyncVideo")
        task.arguments = ["--movie", String(delay), W("Choose a local movie. Press Play in the player when ready."),
                          W("Choose a playable MOV, MP4 or M4V with audio.")]
        task.standardInput = pipe
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] done in
            DispatchQueue.main.async {
                guard let self, self.movie === done else { return }
                self.movie = nil
                self.moviePipe = nil
                self.showingMovie = false
            }
        }
        do {
            try task.run()
            movie = task; moviePipe = pipe; showingMovie = true
        } catch { say(W("Could not open the movie player")) }
    }
    private func closeMovie() {
        try? moviePipe?.fileHandleForWriting.close()
        moviePipe = nil
    }

    public func setPlayOnMac(_ enabled: Bool) {
        guard enabled else { endMonitor(); refresh(); return }
        guard showsMacOutput, !playOnMac, !asleep, !listening, !leaving, !visited else { return }
        playOnMac = true
        updateMonitor()
        refresh()
    }

    private func endMonitor(_ problem: String? = nil) {
        guard playOnMac else { return }
        if let monitorID { leavingMonitors.insert(monitorID) }
        monitorTurn += 1
        if monitorRoute != nil { mac.sync.leaveSpeaker(wait: false) }
        monitorRoute = nil; monitorID = nil; monitorSelected = false
        monitorStatus = nil; playOnMac = false
        if let problem { say(problem) }
    }

    private func updateMonitor() {
        guard playOnMac else { return }
        if let monitorRoute {
            if !was.on || !was.link.online || monitorRoute != was.link.receiverRoute { endMonitor() }
            return
        }
        guard was.on, was.link.online, was.sound == .flowing || was.sound == .nothing else { return }
        guard let route = was.link.receiverRoute else { endMonitor(receiverProblem(.unsupported)); return }
        guard source.allowsLocalPlayback else { endMonitor(W("This Mac stayed silent to prevent feedback")); return }
        monitorRoute = route; monitorStatus = .connecting
        monitorTurn += 1
        let turn = monitorTurn
        let receiver = MacReceiver(speaker: makeReceiverSpeaker, hostID: was.link.state?.hostId, canPlay: { [weak source] in
            source?.allowsLocalPlayback == true
        }, selection: { [weak self] id, selected in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.monitorTurn == turn, self.monitorRoute == route else { return }
                if selected { self.monitorID = id; self.monitorSelected = true; return }
                // 首次登记默认为关闭。以后主机主动取消勾选时，不能替用户再开。
                if self.monitorID != nil || self.monitorSelected { self.endMonitor(); return }
                self.monitorID = id
                if let level = self.preparedLevels.removeValue(forKey: "monitor") {
                    self.source.keeper.send("rvol \(id) \(level)", using: route)
                }
                self.source.keeper.send("receiver \(id) 1", using: route)
            }
        }) { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.monitorTurn == turn else { return }
                if case .ended(let failure) = status { self.endMonitor(self.receiverProblem(failure)) }
                else { self.monitorStatus = status }
            }
        }
        let keeper = source.keeper
        mac.sync.join(receiver, at: route.endpoint, name: keeper.name, id: keeper.id ?? HubLink.deviceID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.monitorTurn == turn, !self.monitorSelected else { return }
            self.endMonitor(W("The computer couldn’t change the speakers"))
        }
    }

    // MARK: 作为远端电脑的额外音箱

    public var asSpeaker: Bool {
        if case .ended? = receiverStatus { return false }
        return receiverStatus != nil
    }
    private var speakerDestination: NWEndpoint? {
        guard place != .here else { return nil }
        if let fixed { return HubLink.address(fixed) }
        return target?.endpoint
    }
    private var speakerBusy: Bool { was.on || mac.sync.wanted || mac.sync.napping }
    var canJoin: Bool { !leaving && !asleep && (asSpeaker || (!previewBlocked && !speakerBusy && speakerDestination != nil)) }
    // Offer the opposite direction to "Play together" without switching
    // sources. The regular Devices switch remains available for idle hosts.
    private var playingComputer: HostFinder.Host? {
        guard !visiblePanels.isEmpty, !fresh, !on, !asSpeaker, !local, !visited,
              !listening, !targetsPending, waitingForStart == nil, canJoin,
              let host = target, let key = host.key, key == outputControl.playingHostID else { return nil }
        if let receiverStatus {
            guard receiverStatus == .ended(.disconnected), key == lastSpeakerHostID else { return nil }
        }
        return host
    }

    func joinPlayingComputer(_ displayed: HostFinder.Host) {
        // Reject a late click after a stop, rediscovery or host change.
        guard displayed == speakerShortcut, displayed == playingComputer else { return }
        setReceiver(true)
    }
    var canSearchComputers: Bool {
        !fresh && !asleep && !on && !asSpeaker && !leaving && !speakerBusy && !targetsPending &&
            previewAccess == nil && fixed == nil && (hosts.isEmpty || needsComputerRetry || receiverStatus == .ended(.wrongHost)) && !listening
    }
    @Published private(set) var searchingComputers = false
    private var searchFeedback: Task<Void, Never>?
    private func finishComputerSearch() {
        searchFeedback?.cancel()
        searchFeedback = nil
        if searchingComputers { searchingComputers = false }
    }
    func searchComputers() {
        guard canSearchComputers, !searchingComputers else { return }
        if receiverStatus == .ended(.wrongHost) { receiverStatus = nil }
        searchingComputers = true
        outputControl.retryNow()
        // Browsing stays active after the button is available again.
        searchFeedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.finishComputerSearch()
        }
        finder.start()
        refresh()
    }

    public func setReceiver(_ enabled: Bool) {
        if !enabled { leaveSpeaker(); return }
        guard !asSpeaker, canJoin, let endpoint = speakerDestination else { return }
        let expectedID = target?.key ?? outputControl.verifiedID
        lastSpeakerHostID = expectedID
        endMonitor()
        // 自动显示的那台也固定下来。之后列表重新排序不能让正在接收的主机变成另一台。
        if place == .auto, fixed == nil, let h = target { save(.host(h.id), name: h.name) }
        receiverTurn += 1
        let turn = receiverTurn
        receiverStatus = .connecting; say(""); dismissed = false; source.forget()
        refresh()
        source.afterCaptureStops { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.receiverTurn == turn else { return }
                guard !self.speakerBusy else { self.leaveSpeaker(.busy); return }
                let r = MacReceiver(speaker: self.makeReceiverSpeaker, hostID: expectedID, selection: { [weak self] _, selected in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.receiverTurn == turn else { return }
                        self.receiverSelected = selected
                        self.refresh()
                    }
                }, change: { [weak self] status in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.receiverTurn == turn else { return }
                        if case .ended(let failure) = status { self.leaveSpeaker(failure) }
                        else { self.receiverStatus = status; self.refresh() }
                    }
                })
                let keeper = self.source.keeper
                self.localReceiver = r
                self.mac.sync.join(r, at: endpoint, name: keeper.name, id: keeper.id ?? HubLink.deviceID)
            }
        }
    }

    private func leaveSpeaker(_ failure: MacReceiver.Failure? = nil) {
        guard asSpeaker, !leaving else { return }
        receiverTurn += 1; leaving = true
        pendingRestore = nil
        receiverSelected = false
        localReceiver = nil
        // 先关掉输出，再开放「一起响」。老连接晚到的回调由 turn 挡住。
        mac.sync.leaveSpeaker(wait: false) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.leaving = false
                self.receiverStatus = failure.map(MacReceiver.Status.ended)
                if let failure { self.say(self.receiverProblem(failure)) }
                self.refresh()
            }
        }
    }

    private func receiverProblem(_ error: MacReceiver.Failure) -> String {
        switch error {
        case .unsupported: return W("This computer doesn’t support extra speakers")
        case .wrongHost: return W("Computer ID changed. Search again in Devices.")
        case .refused: return W("The computer didn’t allow this Mac to join")
        case .disconnected: return W("Disconnected. Join again to use this Mac as a speaker")
        case .noOutput: return W("Couldn’t open this Mac’s speaker")
        case .busy: return W("Stop playback on this Mac first")
        }
    }

    var receiverNote: String {
        if wrongComputer { return W("Computer ID changed. Search again in Devices.") }
        if let previewAccess { return Face.of(previewAccess, host: destination, on: false).title }
        if case .ended(let error)? = receiverStatus { return receiverProblem(error) }
        if let f = receiverFace { return f.code.map { "\(f.title) · \($0)" } ?? f.note }
        if speakerBusy { return W("Stop playback on this Mac first") }
        if speakerDestination == nil { return W("No computer found") }
        return W("Join “\(destination)”, then select this Mac on the device playing sound")
    }

    // The sender scales this route before it reaches the Mac. Its setting
    // is informational. Only the existing output row can change this Mac.
    private var inputNote: String {
        if receiverLevel?.level == 0 { return W("This Mac is muted") }
        let input = localReceiver?.input
        if input?.volume == 0 { return W("Turn up this Mac on the sender") }
        let volume = input?.volume.map { W("Send volume \(String($0) + "%")") }
        let signal: String?
        switch input?.signal {
        case .quiet: signal = W("Quiet input")
        case .silent: signal = W("Silent input")
        case nil: signal = nil
        }
        if let volume, let signal { return volume + " · " + signal }
        return volume ?? signal ?? W("Receiving audio")
    }

    private var receiverFace: Face? {
        let title = W("This Mac is an extra speaker")
        switch receiverStatus {
        case .connecting?: return Face(.seek, title, W("Joining “\(destination)”…"), whole: true)
        case .waiting(let code)?: return Face(.knock, W("Allow this Mac on the computer"), W("Check the number before allowing"), code: code, whole: true)
        case .ready?:
            let note = receiverSelected ? W("Selected · Waiting for audio") : W("Select this Mac on the device playing sound")
            return Face(.off, title, note, whole: true)
        case .syncing?: return Face(.drift, title, W("Checking the computer’s clock"), whole: true)
        case .receiving?: return Face(.drift, title, inputNote, whole: true)
        case .suspended?: return Face(.off, title, W("Paused during mute or alignment"), whole: true)
        default: return nil
        }
    }

    // MARK: 开关

    /// 别的设备正往这台 Mac 放
    private var visited: Bool { !mac.sync.status.source.isEmpty }
    /// 下次按「一起响」放到哪。没选过又只有这台 Mac，就直接用它。
    private var toMac: Bool {
        place == .here || (place == .auto && fixed == nil && hosts.isEmpty && was.ended == nil && was.note.isEmpty)
    }
    /// 现在面板管哪一路。上一台还在收尾时，不能拿这个决定下一次开谁。
    var local: Bool {
        if asSpeaker { return false }
        if posed != nil { return place == .here || (!on && toMac) }
        return !was.on && (toMac || !mac.sync.status.isEmpty)
    }
    public func toggle() { on ? stop() : start() }
    public func start() {
        guard !asSpeaker, !targetsPending, !was.on, !visited, !previewBlocked else { return }
        receiverStatus = nil
        dismissed = false; told = Told(); say("")
        if toMac { mac.look(); mac.sync.turnOn(wait: false) } else {
            source.keeper.choose(fixed.map { .address($0) } ?? { if case .host(let k) = place { return .host(k, name: hostName) }; return .auto }())
            // 换主机时旧遥控连接可能还在收尾，只带上这台电脑的选择。
            let verified = outputControl.verifiedID
            let preview = target.flatMap { host in
                host.key == verified && host.endpoint == outputControl.endpoint ? host : nil
            }
            source.start(targets: chosenOutputs[remoteKey ?? ""], hostID: verified, preview: preview)
        }
        refresh()
    }
    /// 只停面板上这一路，顺手清掉上一次往外传的结局。
    public func stop() {
        closeMovie()
        savedGroup = snapshotGroup(); confirmedGroup = nil
        waitingForStart = nil; preparedLevels.removeAll()
        endMonitor()
        if asSpeaker { leaveSpeaker(); return }
        dismissed = true; say(""); wishes["mute"] = nil
        if local { mac.sync.turnOff(wait: false) } else { source.stop() }
        source.forget(); refresh()
    }
    /// 再试一次。来源不变：手机正往这儿放的话，不把它踢掉
    public func retry() {
        guard !asSpeaker else { return }
        dismissed = false
        if was.on {
            if !was.link.online { source.keeper.retryNow() }
            else if was.sound == .denied || captureFailed { source.hearAgain() }
            else if was.link.state?.pod != nil { source.keeper.send("again") }
            else { source.stop(); start() } // 旧主机不认 again，重新打招呼
        }
        else if local { mac.look(again: true); mac.sync.restart(wait: false) } else { start() }
        refresh()
    }
    private var captureFailed: Bool { if case .failed = was.sound { return true }; return false }

    public func choose(_ p: Place) {
        if p != place { savedGroup = nil; confirmedGroup = nil; preparedLevels.removeAll() }
        if asSpeaker {
            if p != place { leaveSpeaker(); save(p); wishes = [:]; recall() }
            return
        }
        receiverStatus = nil
        if visited {
            if p != place { save(p); wishes = [:] }
            if !toMac { say(W("Stop the other device first to play on “\(destination)”")) }
            refresh(); return
        }
        // 来访设备已经停了，本机还有一句结局。选回原来的电脑也算换地方。
        guard p != place || (local && !toMac) else { return }
        endMonitor()
        let playing = was.on || mac.sync.wanted
        source.stop(); source.forget(); mac.sync.turnOff(wait: false)
        save(p); wishes = [:]; dismissed = false; say(""); recall()
        if p == .here { mac.look() }
        if playing { start() } else { refresh() }
    }

    /// 只记下选择，不打断已经连好的那一路。
    private func save(_ p: Place, name: String? = nil) {
        place = p
        box.set(p == .here ? "here" : "", forKey: "place")
        if case .host(let k) = p {
            box.set(k, forKey: "host")
            let label = name ?? hosts.first { $0.id == k }?.name ?? k
            mixerHost = (k, label)
            box.set(label, forKey: "hostName")
        } else {
            mixerHost = nil
            box.set("", forKey: "host"); box.removeObject(forKey: "hostName")
        }
    }
    private func rememberConnection(_ link: HostKeeper.Snapshot) {
        guard place == .auto, fixed == nil else { return }
        let name = link.name.isEmpty ? link.state?.hostName ?? "" : link.name
        let id = link.state?.hostId
        if let h = match(link.hosts, id: id, name: name) {
            save(.host(h.id), name: h.name)
            source.keeper.choose(.host(h.id, name: h.name))
        } else if !name.isEmpty {
            // 名单有时比连接先消失。此时让 keeper 重选会把还在用的连接掐断。
            save(.host(id ?? name), name: name)
        }
    }

    private var remoteKey: String? {
        if case .host(let k) = place { return k }
        return target?.id
    }
    /// 没连着的时候，控件照那台电脑上次的样子画：接的什么音箱、多大声。先把音量调好再开，免得一开就很响
    private func recall() {
        var s = HostState(); recalled = remoteKey
        s.podVolume = box.object(forKey: "pod") as? Double ?? 30; s.latency = box.object(forKey: "latency") as? Int ?? 22050; s.rear = box.bool(forKey: "rear")
        if let k = recalled, let d = box.dictionary(forKey: "last." + k) { s.speaker = d["speaker"] as? String ?? ""; s.speakerVolume = d["volume"] as? Double; s.pod = d["pod"] as? String }
        for key in Self.order { if let c = wishes[key] { s.expect(c) } }
        state = s
    }
    private func remember(_ s: HostState) {
        for (k, v) in [("pod", s.podVolume as Any?), ("latency", s.latency), ("rear", s.rear)] where v != nil { box.set(v, forKey: k) }
        guard let k = remoteKey else { return }; recalled = k; var d: [String: Any] = ["speaker": speakerName(pod: false)]; d["volume"] = s.speakerVolume; if let p = podName { d["pod"] = p }
        if box.dictionary(forKey: "last." + k).map({ NSDictionary(dictionary: $0).isEqual(to: d) }) != true { box.set(d, forKey: "last." + k) }
    }

    // 先选设备，再给它们设音量。调大音量会解静音，最后才补静音。
    private static let order = ["output", "pod", "latency", "rear", "offset", "podvol", "speaker", "mute", "link"]
    private var linkKey: String { "linked." + (remoteKey ?? "") }
    var linked: Bool { state.linked ?? (box.object(forKey: linkKey) as? Bool ?? true) }
    var linkActive: Bool { linked && targets?.both != false }

    private func discardPreviewSelections() {
        waitingForStart = nil
        savedGroup = nil; confirmedGroup = nil
        preparedLevels.removeAll(); restoredLevels.removeAll()
        wishes.removeAll()
        if !was.on { endMonitor() }
    }

    private func updateTargets(_ here: Bool) {
        let watch = !here && !asSpeaker && !fresh && !asleep &&
            (!visiblePanels.isEmpty || outputControl.pending || (was.on && outputControl.targets != nil))
        outputControl.watch(watch ? speakerDestination : nil, hostID: watch ? target?.key : nil,
                            name: source.keeper.name, id: source.keeper.id)
        // The preview must never override playback or a receiver's own gate.
        let access: Trouble? = watch && !was.on
            ? outputControl.access ?? (outputControl.awaitingReply ? .connecting(host: destination) : nil)
            : nil
        if previewAccess != access {
            previewAccess = access
            if access != nil { waitingForStart = nil; finishComputerSearch(); say("") }
            // Connecting can be a routine reconnect. A new gate or a refusal
            // ends the old approval, even when the next roster looks identical.
            switch access {
            case .waiting, .notAllowed, .denied: discardPreviewSelections()
            default: break
            }
        }
        if watch && !was.on, let savedGroup, let layout = outputControl.idleLayout,
           savedGroup.key != layout { discardPreviewSelections() }
        // A preview without a layout key is valid only on the original link.
        // A verified group can still be restored when that computer returns.
        if !here && !was.on && !outputControl.supportsReceivers &&
           (playOnMac || !preparedLevels.isEmpty) {
            preparedLevels.removeAll()
            endMonitor()
        }
        let recovery = watch && !was.on && fixed == nil ? outputControl.recovery : nil
        if computerRecovery != recovery {
            computerRecovery = recovery
            if recovery != .retrying { finishComputerSearch() }
        }
        if wrongComputer != outputControl.wrongHost {
            wrongComputer = outputControl.wrongHost
            if !wrongComputer { finishComputerSearch(); say("") }
        }
        let pair = here ? mac.sync.targets : outputControl.targets
        // Another controller can change the pair before Play. Keep the
        // admitted preview and the next source request in sync, including
        // both-on and both-off. Never replace an in-flight source choice.
        if !here, !was.on, watch, let pair, !outputControl.pending, !outputControl.calibrating {
            chosenOutputs[remoteKey ?? ""] = pair
        }
        let waiting = here ? pending.contains { $0.hasPrefix("targets ") } : outputControl.pending || outputControl.calibrating
        if targets != pair { targets = pair; told = Told() }
        if targetsPending != waiting { targetsPending = waiting }
        if targetCode != outputControl.code { targetCode = outputControl.code }
    }

    public func setTarget(pod: Bool, on: Bool) {
        guard var pair = targets, !listening, !targetsPending, !asSpeaker else { return }
        if pod { pair.pod = on } else { pair.speaker = on }
        guard pair != targets else { return }
        if local { send(pair.command); refresh() }
        else { outputControl.select(pair) }
    }

    private func primaryFace(_ original: Face) -> Face {
        if let previewAccess {
            var f = Face.of(previewAccess, host: destination, on: false)
            if f.first == nil { f.first = .only }
            f.second = .only
            return f
        }
        if let recovery = computerRecovery {
            let title = recovery == .retrying ? W("Connecting to “\(destination)”") : W("Can’t reach “\(destination)”")
            return Face(recovery == .retrying ? .seek : .off, title, W("Is ZoscSync open on it? Are both on the same network?"))
        }
        if speakerShortcut != nil, original == .off {
            return Face(.off, original.title, W("The other computer has started playback"))
        }
        if !on, !local, original == .off, outputControl.supportsReceivers {
            let selected = mixerOutputs.filter { $0.level > 0 }.count
            return Face(.off, original.title, selected == 0
                        ? W("Select a speaker to start") : W("\(selected) selected"))
        }
        if original == .waitingForSound { return original }
        guard let pair = targets, !pair.both else { return original }
        if otherSpeakers.contains(where: { $0.on }), on, !original.whole, state.trouble == nil {
            return Face(.off, state.mute == true ? W("Muted") : W("Playing"), W("Additional speakers"))
        }
        let title = playOnMac
            ? (pair.speaker ? W("Computer and this Mac") : pair.pod ? W("HomePod and this Mac") : W("This Mac"))
            : (pair.speaker ? W("Computer speaker only") : pair.pod ? W("HomePod only") : W("Both primary speakers are off"))
        if !on, original == .off { return Face(.off, W("Off"), title) }
        if local, on, mac.sync.status.holding {
            return Face(.fault([1]), original.title, W("This Mac stays silent. Retry or choose another speaker"), first: .tryNow, second: .stop, whole: true)
        }
        guard on, !original.whole, state.trouble == nil else { return original }
        let note = state.mute == true ? W("Muted") : state.phase == .connecting ? W("Connecting…") :
            pair.speaker || pair.pod || monitorStatus == .receiving ? W("Playing") : playOnMac ? W("Connecting…") : W("Choose a speaker to hear sound here")
        return Face(.off, title, note)
    }
    var limit: Double? { local && builtIn ? nil : Double(Osc.Feel.limit) }

    func setLinked(_ value: Bool) {
        send("link \(value ? 1 : 0)")
        say(value ? W("Drag one and they all move") : W("Each moves on its own"), for: Osc.Wait.hint)
    }

    func adjustOutput(pod: Bool, volume: Int) {
        guard (0...100).contains(volume), !targetsPending, local || !on || live else { return }
        if let targets, !(pod ? targets.pod : targets.speaker) { return }
        if pod { send("podvol \(volume)") } else { setSpeaker(volume) }
    }

    func setSpeaker(_ value: Int) {
        if let limit, Double(value) == limit, let was = state.speakerVolume, was < limit {
            say(W("Stopped at 40. Drag again to go louder"), for: Osc.Wait.hint)
        }
        send("speaker \(value)")
    }

    /// 控件动了。没连着的时候先记下，连上了再告诉主机
    public func send(_ c: String) {
        guard !asSpeaker else { return }
        let k = String(c.prefix { $0 != " " })
        if k == "targets", !local { return } // 远端只在报过支持的遥控连接上改
        if k == "calibrate", targets?.both == false { return }
        let muted = state.mute == true
        if !local, k == "link" { box.set(c == "link 1", forKey: linkKey) }
        state.expect(c)
        switch k { case "podvol": box.set(state.podVolume, forKey: "pod"); case "latency": box.set(state.latency, forKey: "latency"); case "rear": box.set(state.rear, forKey: "rear"); default: break }
        if local {
            // 声卡可能要等，刷新时把排队中的命令也算上，松手时滑条才不会弹回。
            pending.append(c)
            mac.sync.submit(c) { [weak self] failure in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pending.removeFirst()
                    if let failure, self.local { self.waitingForStart = nil; self.say(failure.text) }
                    self.refresh()
                }
            }
        } else if live {
            if k != "link" || was.link.state?.linked != nil { source.keeper.send(c) }
        } else if Self.order.contains(k) {
            wishes[k] = c
            if k == "speaker", muted, state.mute == false { wishes["mute"] = "mute 0" }
        }
    }

    // Sharing and admitting newcomers are separate choices. Keep an explicit refusal across restarts.
    public func setOpen(_ v: Bool) { mac.setOpen(v); refresh() }
    public func setNewcomers(_ v: Bool) { mac.gate.newcomers = v; refresh() }
    public func speak(_ t: Tongue) { Tongue.use(t); tongue = t; box.set(t.rawValue, forKey: "lang"); refresh() }

    /// 二维码那一页开着：换一把新钥匙（五分钟就过期，所以隔一阵换一次）；关了就作废
    public func invite() { if posed != nil { return }; guard joined == nil, let u = page else { invitation = nil; return }; invitation = Self.invitation(u + "/#k=" + mac.gate.newKey()) }
    public static func invitation(_ url: String) -> Invitation { Invitation(url: url, dots: Qr.dots(url)) }
    public func uninvite() { mac.gate.dropKey(); invitation = nil }
    /// 看过了：谁扫码进来的，不用再说
    public func acknowledge() { joined = nil }
    public func answer(_ v: Gate.Visitor, _ yes: Bool) { visitor = nil; askDone(v, .answered); mac.gate.reply(v, yes); refresh() }
    public func forget(_ id: String) { mac.gate.forget(id); refresh() }

    public func act(_ a: Face.Act) {
        if previewAccess != nil {
            switch a {
            case .askAgain: outputControl.requestAccessAgain(to: destination); refresh(); return
            case .only: localForThisPanel = true; refresh(); return
            default: break
            }
        }
        // A second click may arrive after the preview has already succeeded.
        if a == .askAgain && face.first != .askAgain { return }
        switch a {
        case .tryNow, .tryAgain, .again, .askAgain: retry()
        case .only, .stop, .later, .fine: stop()
        case .here: let playing = on; choose(.here); if !playing { start() }
        case .pick: break // 面板自己翻到那一页
        case .homeApp: NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Home.app"))
        case .localNetwork, .recording, .microphone, .download: if let l = a.link, let u = URL(string: l) { NSWorkspace.shared.open(u) }
        }
    }

    /// 画样子用：直接摆成某个状态，不连任何东西
    public func pose(on: Bool = false, place: Place = .auto, hosts: [HostFinder.Host] = [], face: Face, state: HostState = HostState(), visitor: Gate.Visitor? = nil, open: Bool = false, guests: String = "", live: Bool = false, builtIn: Bool = false, hint: String = "", page: String? = nil, invitation: Invitation? = nil, joined: Joined? = nil, fresh: Bool = false) {
        posed = live; self.builtIn = builtIn; self.hint = hint; self.fresh = fresh; self.page = page; self.invitation = invitation; self.joined = joined; self.on = on; self.place = place; self.hosts = hosts; self.face = face; self.state = state; self.visitor = visitor; self.open = open; self.guests = guests
    }

    // MARK: 状态 → 界面

    /// 选的那个 HomePod 叫什么；不知道是 nil
    private var podName: String? { let n = state.pod ?? ""; return n.isEmpty ? state.pods?.first { $0.on }?.name : n }
    /// 主界面上第 k 条音箱该是什么样。k：0 是电脑（这台 Mac）的音箱，1 是 HomePod
    func bar(_ k: Int, _ f: Face) -> Speaker.Mood {
        if f.broken == k {
            if k == Face.pod { return .failed(W("No response. Click to retry")) }
            return others ? .failed(W("Click to choose another one"), opens: true) : .failed(W("Click to try again"))
        }
        if k == Face.pod, let doing = f.joining { return .busy(doing) }
        return .fine
    }
    /// 除了正用着的，还有别的音箱可以换
    var others: Bool { state.outputs?.contains { !$0.on } ?? false }
    /// 圆盘跟着起伏：现在多响。只在齐了、没静音的时候
    var loudness: Double { posed != nil || face.mood != .lock || state.mute == true ? 0 : Double(local ? mac.sync.engine?.stats.level ?? 0 : source.level) }

    private func sourced(_ s: MacSource.Status) {
        let connected = was.on && was.link.online
        if was.on, !s.on, let pair = source.selectedOutputs {
            chosenOutputs[remoteKey ?? ""] = pair
        }
        was = s
        if !s.on { confirmedGroup = nil }
        if s.on, s.link.online, !connected, let current = s.link.state {
            restoreConfirmedGroup(current)
        }
        if !s.on { endMonitor() } else { updateMonitor() }
        if !s.on || !s.link.online { leavingMonitors.removeAll() }
        else if !leavingMonitors.isEmpty {
            leavingMonitors.formIntersection((s.link.state?.receivers ?? []).map(\.id))
        }
        if !s.on || s.link.online { lostAt = nil }
        else if connected { lostAt = clock() }
        if s.on, s.link.online, var t = s.link.state {
            if !connected {
                rememberConnection(s.link)
                for k in Self.order {
                    guard let c = wishes.removeValue(forKey: k) else { continue }
                    if k == "link" {
                        box.set(c == "link 1", forKey: linkKey)
                        if t.linked == nil { continue }
                    }
                    t.expect(c); source.keeper.send(c)
                }
            }
            if let v = t.linked, box.object(forKey: linkKey) as? Bool != v { box.set(v, forKey: linkKey) }
            state = t; remember(t)
        }
        refresh()
    }

    public func refresh() {
        if posed != nil { return }
        if receiverStatus == .receiving || receiverLevel != nil || receiverBoost { readReceiverControls() }
        defer { if showingMovie && movieDelay == nil { closeMovie() } }
        // 后来的设备接手。stop 同步回调 sourced，里面会重画。
        if was.on, visited { source.stop("", .ended(why: .replaced, say: "")); return }
        prepareMixer()
        let hereNow = local, o = asSpeaker || (hereNow ? mac.sync.wanted : was.on)
        updateTargets(hereNow)
        if o != on { on = o }
        let shortcut = playingComputer
        if speakerShortcut != shortcut { speakerShortcut = shortcut }
        if showingLocal != hereNow { told = Told() }
        if hereNow {
            var j = mac.sync.state(); j["acks"] = 0 // 自己的状态没有回执，补上，免得当成旧主机
            var t = HostState(j)
            if place == .auto, fixed == nil, t.phase == .on, t.source.isEmpty { save(.here) }
            for c in pending { t.expect(c) }
            if !o { t.mute = nil }
            if t != state { state = t }
            let inside = mac.sync.outputs.first { $0.on }?.builtIn == true
            if builtIn != inside { builtIn = inside }
        } else {
            if (showingLocal && !live) || (!was.on && remoteKey != recalled) { recall() }
            if !was.on && !asSpeaker {
                // 播放前也能看见主机的两组设备。保留本次准备使用的设备和音量，不接管正在播放的音源。
                var preview = state
                preview.outputs = outputControl.outputs
                preview.pods = outputControl.pods
                preview.receivers = outputControl.receivers
                if wishes["speaker"] == nil, let level = outputControl.level { preview.speakerVolume = level }
                if wishes["podvol"] == nil, let level = outputControl.podLevel { preview.podVolume = level }
                for key in ["output", "pod"] {
                    if let command = wishes[key] { preview.expect(command) }
                }
                if preview != state { state = preview }
            }
            if !o, state.mute != nil { state.mute = nil }
        }
        showingLocal = hereNow
        applyMixerLevels()
        if let wanted = waitingForStart, !targetsPending {
            waitingForStart = nil
            if wanted == targets, !on, !visited { confirmAndStart(); return }
        }
        told.see(live || hereNow ? now : HostState(), now: clock())
        let f: Face
        if let speaker = receiverFace { f = speaker }
        else if !o, !dismissed, denied, hosts.isEmpty, fixed == nil, !mac.net.asking,
           mac.sync.status.isEmpty, was.ended == nil, was.note.isEmpty {
            f = .of(.denied, on: false)
        } else { f = primaryFace(hereNow ? here : there) }
        if on, f.mood == .drift, !f.whole { before = f }
        if f != face { face = f }
        // 监听没开起来时开关仍能关，关掉就不会继续重试。
        if mac.wantsGuests != open { open = mac.wantsGuests }
        let g = visitors, b = !mac.trouble.isEmpty
        if g != guests { guests = g }
        if b != guestsBad { guestsBad = b }
        let u = mac.web.hasPage ? mac.page : nil
        if u != page { page = u }
        let problem = !mac.pageTrouble.isEmpty || mac.web.hasPage ? mac.pageTrouble : W("This build has no web remote")
        if pageTrouble != problem { pageTrouble = problem }
        let n = mac.gate.newcomers
        if n != newcomers { newcomers = n }
        let list = mac.gate.allowed.map { Allowed(id: $0.key, name: $0.value) }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if list != allowed { allowed = list }
    }

    /// 主机眼下的状态。往外传的时候，那头还没接手的那一下，也算正在接
    private var now: HostState { var s = state; if !local, s.phase == .off || s.phase == .waiting, s.trouble == nil { s.phase = .connecting }; return s }

    /// 传给别的电脑时，现在怎么样
    private var there: Face {
        let name = fixed == nil ? (!was.link.name.isEmpty ? was.link.name : target?.name ?? hostName ?? "") : was.link.state?.hostName ?? ""
        guard was.on else {
            // 它试了几分钟不试了：照它最后说的短码，用自己的话说
            if case .ended(.failed, _)? = was.ended, var l = was.link.state, l.trouble != nil { l.phase = .off; l.ended = nil; return .of(l, told, here: false, pod: podName ?? "") }
            if let t = was.ended { return .of(t, host: name, on: false) }; if !was.note.isEmpty { return Face(.off, W("Off"), was.note) }
            return .off
        }
        if !was.link.online, let lostAt {
            let elapsed = clock() - lostAt
            switch was.link.trouble {
            case .waiting?, .denied?: break
            case nil where elapsed >= Osc.Wait.lost: return .of(.lost(host: name), lostFor: elapsed)
            default: if elapsed < Osc.Wait.lost { return .of(.lost(host: name), lostFor: elapsed) }
            }
        }
        if let t = was.link.trouble { return t == .denied && mac.net.asking ? .asking : .of(t, lostFor: lostAt.map { clock() - $0 } ?? 0, host: name) }
        if was.asking { return .askingForSound }
        switch was.sound {
        case .failed(let e): return .fault(W("Can’t take this Mac’s sound"), e, .tryNow)
        case .denied where was.link.online && state.phase == .on && state.trouble == nil:
            if !MacEar.hasPCM16Signal(source.level) { return .waitingForSound }
        default: break
        }
        return .of(now, told, here: false, silent: was.sound == .nothing, pod: podName ?? "")
    }

    /// 这台 Mac 自己当主机时
    private var here: Face {
        let s = mac.sync.status, own = s.source.isEmpty
        if s.problem == .noNetworkAccess { return s.phase == .connecting ? .asking : .of(.denied, on: false) }
        if s.phase == .off, s.problem == nil, !s.message.isEmpty { return Face(.off, W("Off"), s.message) }
        if own, mac.sync.ownSound?.asking == true { return .askingForSound }
        if own, s.phase == .on, s.problem == nil, let sound = mac.sync.ownSound, sound.state == .denied, !MacEar.hasPCM16Signal(sound.level) { return .waitingForSound }
        // The reported host meter can round quiet PCM down to zero.
        let silent = own ? told.hush > 3 && mac.sync.ownSound?.state != .flowing : told.hush > Osc.Wait.lost / 2
        return .of(state, told, here: true, silent: silent, pod: podName ?? "")
    }

    /// “让别的设备放到这台 Mac”下面那句
    private var visitors: String {
        if mac.barred { return Face.of(.denied).note }
        if !mac.trouble.isEmpty { return mac.trouble }; guard mac.isOpen else { return "" }
        return mac.announced.map { W("Choose “\($0)” on the other device") } ?? W("Announcing this Mac on your network…")
    }
}
