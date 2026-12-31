import Observation
import Network
import SwiftUI
import WidgetKit

/// Everything the screens show. It follows one computer at a time; HostKeeper, shared with the Mac app, finds it and stays connected.
@MainActor @Observable
final class Remote {
    enum Page: Equatable {
        /// Several computers and none picked yet, or the person wants another one
        case pick
        case trouble(Trouble)
        case remote
    }

    /// How the speakers stand to each other
    enum Mood { case off, apart, inSync, failed }

    struct Patience {
        /// How long the remote stays on screen, out of use, after the connection is lost
        var lost = Osc.Wait.lost
        /// How long to look before saying that nothing was found
        var search = Osc.Wait.giveUp
        /// How long getting in step may take before it says that this is slow, and before it says that it didn't work
        var slow = Osc.Wait.slow, giveUp = Osc.Wait.giveUp
        /// How long to wait for a second computer before settling for the only one found. An answer that got lost on the Wi-Fi is asked for again after a second
        var settle = 1.5
        /// How long the connection is kept after the person leaves the app
        var away = 8.0
        /// How long the words of a problem stay while another try is under way
        var retry = 8.0
        /// How long the speakers have to be measured apart before it says so
        var slip = Osc.Slip.looseFor
        /// How long somebody may think about iOS's question about the local network, and how long iOS takes to act on the answer
        var question = 15.0, answer = 0.7
    }

    // MARK: What the screens read

    private(set) var snap = HostKeeper.Snapshot()
    private(set) var computer: SharedStore.Computer?
    private(set) var demo: DemoHost?
    private(set) var sending = SendStatus.load()
    private(set) var sendingNow = false
    enum FileMode { case idle, preparing, paused, playing }
    private(set) var fileMode: FileMode = .idle
    private(set) var phoneStatus: PhoneReceiver.Status?
    @ObservationIgnored private var file: FileSource?
    @ObservationIgnored private var phone: PhoneReceiver?
    @ObservationIgnored private var fileTurn = 0
    @ObservationIgnored private var phoneTurn = 0
    @ObservationIgnored private var phoneRegistration: String?
    @ObservationIgnored private var addPhone = false
    private var fileGroup: HostState?
    private var previewLevels: [String: Int] = [:]
    private(set) var broadcastPreview: [HostState.Receiver] = []
    @ObservationIgnored private var broadcastDraft = BroadcastGroup.Draft()
    private var showingBroadcast = false
    private var foreground = false
    private(set) var restoringGroup = false
    @ObservationIgnored private var preparedSource: HostState?
    /// One sentence about something that just happened, or was not carried out. Goes away by itself.
    private(set) var notice: String?
    /// The speakers are in sync at this moment, as measured by the computer
    private(set) var inSync = false
    /// The person pressed "try again" and it is being tried
    private(set) var busy = false
    /// The connection has been gone for too long to keep showing old values
    private var expired = true
    /// It takes the speakers longer than usual to get in step
    private(set) var slow = false
    /// The computer has been trying to reach the HomePod for too long
    private var struggling = false
    /// The trouble it reports has lasted for longer than a hiccup
    private var lasting = false
    /// A few words about what was just changed. For a moment they stand where otherwise the measured difference does
    private(set) var aside: String?
    /// Back in the app after a while: it hung up itself, so nothing was lost
    private(set) var returning = false
    /// The person is choosing from the list: from now on nothing is chosen for them
    private var picking = false
    private var held: Trouble?
    /// iOS has its answer about the local network
    private var asked = SharedStore.networkAsked

    var state: HostState? { demo?.state ?? snap.state }
    /// Showing values from before the connection was lost
    var stale: Bool { demo == nil && !snap.online }
    var name: String {
        if let demo { return demo.name }
        if let c = computer, c.address != nil { return c.name }
        return snap.name.isEmpty ? computer?.name ?? "" : snap.name
    }

    var page: Page {
        if demo != nil || snap.online { return .remote }
        let t = trouble
        if case .waiting = t { return .trouble(t) }
        if computer == nil, snap.hosts.count > 1 || picking && !snap.hosts.isEmpty, !t.final { return .pick }
        if snap.state != nil, !expired, !t.final, t != .denied { return .remote }
        return .trouble(held ?? t)
    }

    /// What is wrong. Without a picked computer it is simply "not found", whatever name was asked for.
    var trouble: Trouble {
        let t = snap.trouble ?? .searching
        if t == .denied, !asked { return .searching } // nobody has said no yet
        if computer == nil, case .notFound = t { return .notFound(host: nil) }
        if let c = computer, let a = c.address { return t.calling(a, c.name) }
        return t
    }

    var mood: Mood {
        guard let s = state, !stale else { return .apart }
        switch s.phase {
        case .on: return s.targets?.both != false && (demo != nil || inSync) ? .inSync : .apart
        case .connecting: return struggling || s.trouble != nil && !hiccup ? .failed : .apart
        default: return s.trouble != nil ? .failed : .off
        }
    }

    /// The computer has only just run into this and is trying again. It may well be over in a moment
    var hiccup: Bool { !stale && !lasting && state?.phase == .connecting && state?.mayPass == true }

    /// An older version on the computer plays, but can't say how far apart the speakers are
    var unmeasured: Bool { demo == nil && !stale && state?.targets == nil && state?.phase == .on && state?.acks == nil && state?.err == nil }

    /// What the disc shows, and which slices fall out. The k-th slice is the k-th speaker
    struct Picture: Equatable { var state: SyncDisc.State, lost: [Int] = [] }
    var disc: Picture {
        switch page {
        case .pick: return Picture(state: .seek)
        case .trouble(let t):
            if busy { return Picture(state: .drift) }
            // Two slices: this device above, the computer below. It is always the computer that is missing
            switch t { case .searching: return Picture(state: .seek); case .notFound, .ended(.turnedOff, _), .ended(.replaced, _): return Picture(state: .off); case .waiting: return Picture(state: .knock); case .connecting: return Picture(state: .drift); default: return Picture(state: .fault, lost: [1]) }
        case .remote:
            switch mood {
            case .off: return Picture(state: .off)
            case .apart: return Picture(state: unmeasured || state?.targets?.both == false ? .off : hiccup && state?.trouble == "homepod_missing" && state?.played == false ? .seek : .drift)
            case .inSync: return Picture(state: .lock)
            // When neither speaker is to blame none falls out
            case .failed: if let k = state?.failing { return Picture(state: .fault, lost: [k]) }; return Picture(state: state?.phase == .off ? .off : .drift)
            }
        }
    }
    /// Both speakers are silent, on purpose
    var muted: Bool { !stale && state?.mute == true }
    /// The volumes move together. The computer remembers it, so that every device shows the same; for an older one this device does
    var linked: Bool { state?.linked ?? linkedHere }
    private var linkedHere = SharedStore.defaults.object(forKey: "linked") as? Bool ?? true
    func link(_ on: Bool) {
        if state?.linked != nil { send("link \(on ? 1 : 0)") } else { linkedHere = on; SharedStore.defaults.set(on, forKey: "linked") }
        remark(on ? String(localized: "Drag one, all of them move") : String(localized: "Each on its own"))
    }
    /// How loud it is, for the disc's breath
    var level: Double { mood == .inSync && demo == nil ? min(1, max(0, snap.state?.level ?? 0)) : 0 }

    // MARK: Life of the app

    private let keeper: HostKeeper, patience: Patience
    @ObservationIgnored private var choice: HostKeeper.Choice
    /// Counts up with every start and every other computer. Whatever the keeper said before that no longer matters.
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var started = false
    /// Hung up, because nobody is looking or the demo is on
    @ObservationIgnored private var away = false
    @ObservationIgnored private var wasOnline = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var expiring: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var clearing: Task<Void, Never>?
    @ObservationIgnored private var trying: Task<Void, Never>?
    @ObservationIgnored private var straining: Task<Void, Never>?
    @ObservationIgnored private var slowing: Task<Void, Never>?
    @ObservationIgnored private var slipping: Task<Void, Never>?
    @ObservationIgnored private var suffering: Task<Void, Never>?
    @ObservationIgnored private var remarking: Task<Void, Never>?
    @ObservationIgnored private var questioning: Task<Void, Never>?
    @ObservationIgnored private var sendCheck: Task<Void, Never>?
    @ObservationIgnored private var sendSignal: Signal?
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var lastSeen = LastSeen.load()
    private enum ReceiverChange { case select(Bool), volume(Int, selectedOnly: Bool = false) }
    private var receiverQueue: [(id: String, change: ReceiverChange)] = []
    private var requestedTargets: HostState.Targets?
    private(set) var checkTargets = false

    init(patience: Patience = Patience(), keeper: HostKeeper? = nil) {
        self.patience = patience
        // It said no the last time: whether to ask again is up to the person
        if let c = SharedStore.computer, c.id == SharedStore.refused { SharedStore.computer = nil }
        // Nothing picked yet: look around without connecting, so that no computer is asked by mistake
        computer = SharedStore.computer; choice = SharedStore.computer?.choice ?? Self.nobody
        self.keeper = keeper ?? HostKeeper(name: SharedStore.ownName, finder: Finder.make())
        self.keeper.choose(choice); self.keeper.timing.search = patience.search
        self.keeper.onChange = { [weak self] s in MainActor.assumeIsolated { self?.follow(s) } }
        self.keeper.onRefused = { [weak self] command, why in
            // Receiver errors are read with their own acknowledgement in updateReceivers.
            guard !command.hasPrefix("receiver "), !command.hasPrefix("rvol "), !command.hasPrefix("targets ") else { return }
            MainActor.assumeIsolated { self?.refused(why) }
        }
        sendSignal = Signal(SendStatus.changed) { [weak self] in MainActor.assumeIsolated { self?.readSending() } }
    }

    static let nobody = HostKeeper.Choice.host("")

    #if DEBUG
    /// Stand still in one state, for pictures
    func pose(_ s: HostKeeper.Snapshot, _ send: SendStatus, mood: Mood?) {
        posing = true; snap = s; sending = send; sendingNow = send.alive; expired = s.trouble?.passing != true
        asked = true; computer = s.hosts.count > 1 || s.name.isEmpty ? nil : .init(key: s.name, name: s.name); inSync = mood == .inSync; struggling = mood == .failed; lasting = mood != .apart; slow = Scenes.wanted == "slow"; notice = Scenes.wanted == "toast" ? String(localized: "The computer couldn’t do that") : nil
    }
    @ObservationIgnored private var posing = false
    #else
    private let posing = false
    #endif

    /// The app is in front again. A computer that said no, or hung up on purpose, is not bothered again by that: only the person can decide it.
    func appear() {
        if posing { return }
        foreground = true
        leaving?.cancel(); leaving = nil; endBackground(); watchSending(); lastSeen = LastSeen.load() // widgets may have been there in the meantime
        guard demo == nil else { return }
        if started, snap.trouble == .denied { answered(in: patience.answer) } // iOS's question covered the app, now it is gone
        if !started { started = true; away = false; session = keeper.start() }
        else if away { away = false; if wasOnline { returning = true; expire() }; keeper.resume() }
        else { keeper.retryNow(byHand: false) }
    }

    /// Keeps the connection for a moment, so that a quick look at another app costs nothing.
    /// While someone walks over to the computer to click Allow, it is kept for as long as iOS permits: hanging up would take the question off the computer's screen.
    func disappear() {
        foreground = false
        hideBroadcastPreview()
        forgetGroup()
        stopFile(); leavePhone()
        sendCheck?.cancel(); guard started, !away, leaving == nil else { return }
        if snap.online, let t = snap.state { keep(t) } // the widgets start from here
        var wait = patience.away; if case .waiting? = snap.trouble { wait = 60 }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.hangUp(); self?.endBackground() } }
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait)); if Task.isCancelled { return }; self?.hangUp()
            // iOS stops the app the moment the background task ends: first let the goodbye get out
            try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { self?.endBackground() }
        }
    }

    private func hangUp() { if away { return }; away = true; wasOnline = snap.online; snap.online = false; receiverQueue.removeAll(); inSync = false; strain(false); suffer(false); keeper.pause() }
    private func endBackground() { if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid } }

    /// The screen must not lock while the person is on the way to the computer, nor while sound is being sent: iOS ends a broadcast when it locks
    private func keepAwake() { UIApplication.shared.isIdleTimerDisabled = asking || sendingNow }

    // MARK: Following the connection

    private func follow(_ s: HostKeeper.Snapshot) {
        guard s.session == session, !away else { return }
        defer { refreshBroadcastPreview() }
        let was = snap; snap = s; asking = false
        if !s.online || s.state?.receivers == nil || s.state?.phase == .waiting || s.state?.bye == true ||
            was.state?.hostId != s.state?.hostId {
            forgetGroup(); stopFile(); leavePhone()
        }
        refreshGroup()
        updateReceivers(from: was)
        finishGroupIfReady()
        selectPhoneIfReady()
        if s.trouble == .denied { if questioning == nil { answered(in: patience.question) } } else if !s.hosts.isEmpty || s.online { answered(in: 0) }
        if s.online {
            expiring?.cancel(); expiring = nil; expired = false; returning = false; release(); picking = false; remember(online: s)
            if let t = s.state {
                updateTargets(t, previous: was.online ? was.state : nil)
                judge(t); suffer(t.phase == .connecting && t.trouble != nil)
                strain(t.phase == .connecting && !t.noPrimary || t.phase == .on && t.targets?.both != false && !inSync && t.acks != nil)
                keep(t)
                if was.online, was.state?.calibration == "running" {
                    if t.calibration == "done" { tell(String(localized: "Aligned")) }
                    if t.calibration == "failed" { tell(readable(t.message) ?? String(localized: "That didn’t work. Try again when the room is quieter")) }
                }
            }
        } else {
            if was.online { expire() }
            judge(nil); strain(false); suffer(false)
            switch s.trouble {
            case .waiting?: BroadcastGroup.forget(); asking = true; if var c = computer, c.letIn == true { c.letIn = false; remember(c) }
            case .notAllowed?: if let c = aimed { SharedStore.turnedDown(c); if computer != nil, computer?.letIn != false { computer?.letIn = false; reloadWidgets() } }
            default: break
            }
            if let t = s.trouble, !t.passing { release(); if case .trouble = page { gone() } }
            if computer == nil { settle() }
        }
        keepAwake()
    }

    private func answered(in seconds: Double) {
        if asked { return }; questioning?.cancel()
        questioning = Task { [weak self] in try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { self?.asked = true; SharedStore.networkAsked = true } }
    }

    /// Now it is certain which computer it is. It is known by the id it reports itself, whatever it is called at the moment.
    private func remember(online s: HostKeeper.Snapshot) {
        var c = computer ?? .init(name: s.name); c.letIn = true; SharedStore.refused = nil
        if c.address != nil {
            if let n = s.state?.hostName, !n.isEmpty { c.name = n }
            if let id = s.state?.hostId, !id.isEmpty { c.verifiedHostID = id }
        }
        else if let h = s.hosts.first(where: { $0.key != nil && $0.key == s.state?.hostId }) ?? s.hosts.first(where: { $0.name == s.name }) { c.key = h.key; c.name = h.name }
        if c != computer || c != SharedStore.computer { remember(c) }
    }
    private func remember(_ c: SharedStore.Computer?) {
        let other = c?.id != SharedStore.computer?.id || c?.letIn != SharedStore.computer?.letIn; computer = c; SharedStore.computer = c; if other { reloadWidgets() }
    }
    /// The one that is being asked, or was asked last
    private var aimed: SharedStore.Computer? {
        if let computer { return computer }; guard choice != Self.nobody, case .host(let k, let n) = choice else { return nil }
        return .init(key: k == n ? nil : k, name: n ?? k)
    }

    private func reloadWidgets() { WidgetCenter.shared.reloadAllTimelines(); if #available(iOS 18, *) { ControlCenter.shared.reloadControls(ofKind: LastSeen.control) } }
    /// The app knows that the computer can't be reached. Then no widget may go on showing its last song either
    private func gone() { if let c = computer, lastSeen.computer == c.id, !lastSeen.missed { LastSeen.miss(c); lastSeen = LastSeen.load(); reloadWidgets() } }

    /// What widgets and controls show when the app is not running
    private func keep(_ s: HostState) {
        guard let c = computer else { return }
        let now = LastSeen(s, on: c, inSync: inSync); if now.same(as: lastSeen), now.at.timeIntervalSince(lastSeen.at) < 60 { return }
        let news = !now.same(as: lastSeen), both = now.both != lastSeen.both || now.paired != lastSeen.paired || lastSeen.missed || lastSeen.computer != now.computer; lastSeen = now; now.save()
        if news { WidgetCenter.shared.reloadAllTimelines() }
        if both, #available(iOS 18, *) { ControlCenter.shared.reloadControls(ofKind: LastSeen.control) }
    }

    /// In sync once the measured difference is below what anyone can hear. After that it takes a while of being apart, or of not being measured, to say otherwise: a blink is none
    private func judge(_ s: HostState?) {
        guard let s, s.phase == .on, s.targets?.both != false else { slipping?.cancel(); slipping = nil; inSync = false; return }
        if let e = s.err, abs(e) < Osc.Slip.lockedMs { slipping?.cancel(); slipping = nil; inSync = true }
        else if inSync, slipping == nil { slipping = Task { [weak self, wait = patience.slip] in try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self?.slipping = nil; self?.inSync = false } } }
    }

    /// Getting in step takes a few seconds. After some more it says so, and in the end that it didn't work
    private func strain(_ on: Bool) {
        if !on { straining?.cancel(); straining = nil; slowing?.cancel(); slowing = nil; struggling = false; slow = false; return }
        if slowing == nil { slowing = Task { [weak self, wait = patience.slow] in try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self?.slow = true } } }
        if straining == nil { straining = Task { [weak self, wait = patience.giveUp] in try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self?.struggling = true } } }
    }

    /// For a while a trouble is only something that takes a little longer
    private func suffer(_ on: Bool) {
        if !on { suffering?.cancel(); suffering = nil; lasting = false; return }
        if suffering == nil { suffering = Task { [weak self, wait = patience.lost] in try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self?.lasting = true } } }
    }

    private func expire() {
        expiring?.cancel(); expired = false
        expiring = Task { [weak self, wait = patience.lost] in try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self?.expired = true; self?.returning = false; self?.gone() } }
    }

    /// First time: with exactly one computer around there is nothing to ask. With two there is, and from then on it is up to the person, also when one of them goes away again.
    private func settle() {
        if page == .pick { picking = true; settling?.cancel(); settling = nil; if choice != Self.nobody { aim(Self.nobody) }; return }
        guard !picking, choice == Self.nobody, snap.hosts.count == 1 else { settling?.cancel(); settling = nil; return }
        if snap.hosts[0].id == SharedStore.refused { picking = true; return } // it said no, or the person called it off: show it, and leave the rest to them
        if settling != nil { return }
        settling = Task { [weak self, wait = patience.settle] in
            try? await Task.sleep(for: .seconds(wait)); guard let self, !Task.isCancelled else { return }; self.settling = nil
            if !self.picking, !self.away, self.computer == nil, self.choice == Self.nobody, self.snap.hosts.count == 1 { let h = self.snap.hosts[0]; self.aim(.host(h.id, name: h.name)) }
        }
    }
    /// What was on its way from the computer before this one is no longer listened to
    private func aim(_ c: HostKeeper.Choice) { hideBroadcastPreview(); forgetGroup(); stopFile(); leavePhone(); receiverQueue.removeAll(); choice = c; keeper.choose(c); if started { session = keeper.start() } }

    // MARK: Things the person does

    func pick(_ h: HostFinder.Host) { go(to: .init(key: h.key, name: h.name)) }
    func pick(address: String) { let a = address.trimmingCharacters(in: .whitespaces); if !a.isEmpty { SharedStore.typed = a; go(to: .init(name: a, address: a)) } }
    private func go(to c: SharedStore.Computer) {
        leaveDemo(); picking = false; release(); SharedStore.refused = nil
        if c.id != computer?.id || !snap.online {
            // Sound that is being sent would go on in another room, while this shows something else
            if sendingNow, c.id != computer?.id { stopSending() }
            snap.online = false; snap.state = nil; snap.trouble = nil; snap.name = c.name; expired = true; judge(nil); strain(false); suffer(false); remember(c)
        }
        aim(c.choice); if started, !away { keeper.retryNow() } else { appear() }
    }

    /// Stop asking this computer and go back to the list
    func cancel() { if sendingNow { stopSending() }; SharedStore.refused = aimed?.id; picking = true; remember(nil); snap.trouble = nil; snap.state = nil; expired = true; release(); aim(Self.nobody) }

    func retry() {
        SharedStore.refused = nil; if computer == nil, let c = aimed { remember(c) } // from now on it is this one, whoever else shows up
        if case .trouble(let t) = page, choice != Self.nobody, !t.passing { hold(t) }
        if started, !away { keeper.retryNow() } else { appear() }
    }
    /// The words of the problem stay until there is something new to say
    private func hold(_ t: Trouble) {
        switch t { case .notFound, .offline, .denied: return; default: held = t; busy = true }
        trying?.cancel(); trying = Task { [weak self, wait = patience.retry] in try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self?.release() } }
    }
    private func release() { if busy { busy = false; held = nil; trying?.cancel(); trying = nil } }

    /// Used from the next connection on
    func rename(_ n: String) { SharedStore.deviceName = n; keeper.name = SharedStore.ownName }

    func send(_ command: String) {
        // Only the checked operations below can address an additional speaker.
        guard let verb = command.split(maxSplits: 1, whereSeparator: \.isWhitespace).first,
              !["receiver", "rvol", "listen", "clock", "targets"].contains(String(verb)) else { return }
        if verb == "on" || verb == "again" {
            guard !startBlocked else { return }
            if demo == nil, let targets = state?.targets {
                let live = keeper.snapshot
                guard live.online, live.session == session, live.state?.targets == targets, live.state?.targetsPending == false else { return }
            }
            if demo == nil { BroadcastGroup.forget(); hideBroadcastPreview() }
        }
        if verb == "calibrate", state?.targets?.both == false || startBlocked { return }
        if verb == "speaker", state?.targets?.speaker == false || targetsPending { return }
        if verb == "podvol", state?.targets?.pod == false || targetsPending { return }
        if verb == "off" { receiverQueue.removeAll() }
        guard let demo else { return keeper.send(command) }
        demo.obey(command); if command == "calibrate" { tell(String(localized: "Aligned")) }
    }

    // MARK: Primary outputs

    var targetsPending: Bool { requestedTargets != nil || state?.targetsPending == true }
    var startBlocked: Bool { targetsPending || checkTargets }
    var canChangeTargets: Bool {
        !stale && demo == nil && state?.targets != nil && !targetsPending && state?.calibration != "running"
    }

    func selectTargets(_ choice: HostState.Targets) {
        guard canChangeTargets, choice != state?.targets else { return }
        let live = keeper.snapshot
        guard live.online, live.session == session, let s = live.state, s.targets == state?.targets,
              !s.targetsPending, s.calibration != "running" else { return }
        requestedTargets = choice
        checkTargets = false
        broadcastDraft.pause()
        SharedStore.outputCheck = .init(choice, pending: true)
        keeper.send("targets \(choice.speaker ? 1 : 0) \(choice.pod ? 1 : 0)")
    }

    /// A refused change never implicitly accepts the previous pair for a new broadcast.
    func acceptCurrentTargets() {
        guard checkTargets, !stale, !targetsPending, let t = state?.targets, keeper.snapshot.state?.targets == t else { return }
        checkTargets = false
        SharedStore.outputCheck = .init(t)
        refreshBroadcastPreview()
    }

    private func updateTargets(_ s: HostState, previous: HostState?) {
        guard let confirmed = s.targets else {
            requestedTargets = nil; checkTargets = false
            if previous?.targets != nil || previous == nil { SharedStore.outputCheck = nil }
            return
        }
        if previous == nil {
            requestedTargets = nil
            checkTargets = false
            if let check = SharedStore.outputCheck {
                // A restarted host defaults to both. Do not start on a previously excluded speaker.
                let added = (!check.speaker && confirmed.speaker) || (!check.pod && confirmed.pod)
                checkTargets = added || (check.pending && check != .init(confirmed, pending: true))
            }
        }
        if let requestedTargets {
            guard previous?.targetsPending == true, !s.targetsPending else { return }
            self.requestedTargets = nil
            checkTargets = confirmed != requestedTargets || previous?.acks == s.acks || s.errorCode?.isEmpty == false || s.error?.isEmpty == false
            if checkTargets {
                tell(s.errorCode == "not_allowed" ? String(localized: "Wait for alignment to finish before changing speakers") :
                     s.acks == previous?.acks ? String(localized: "The computer didn’t answer") : String(localized: "The computer rejected that setting"))
            } else {
                remark(String(localized: "Speaker selection confirmed"))
            }
        }
        if !checkTargets, !s.targetsPending, previous?.targets != confirmed || previous?.targetsPending == true {
            SharedStore.outputCheck = .init(confirmed)
        }
    }

    // MARK: Foreground phone playback

    private var roomEndpoint: NWEndpoint? {
        guard demo == nil, !posing, !sendingNow, snap.online, let c = computer, c.letIn == true,
              let s = snap.state, s.phase != .waiting, !s.bye, s.receivers != nil,
              s.hostId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
        if let address = c.address { return HubLink.address(address) }
        if let key = c.key { return snap.hosts.first { $0.key == key }?.endpoint }
        let known = snap.hosts.filter { $0.name == c.name }
        return known.count == 1 ? known.first?.endpoint : nil
    }
    var canUsePhone: Bool { roomEndpoint != nil }

    func joinPhone() {
        guard let endpoint = roomEndpoint, let hostID = snap.state?.hostId,
              phone == nil, !SendStatus.load().alive else { return }
        hideBroadcastPreview()
        phoneTurn += 1
        let turn = phoneTurn
        phoneStatus = .connecting
        addPhone = file != nil
        let r = PhoneReceiver(expectedHost: hostID, selection: { [weak self] id, selected in
            DispatchQueue.main.async {
                guard let self, self.phoneTurn == turn else { return }
                self.phoneRegistration = id
                if selected { self.addPhone = false }
                self.selectPhoneIfReady()
            }
        }) { [weak self] value in
            DispatchQueue.main.async {
                guard let self, self.phoneTurn == turn else { return }
                if case .ended = value {
                    self.leavePhone(); self.tell(String(localized: "Could not join. Check the built-in speaker and the computer."))
                } else { self.phoneStatus = value }
            }
        }
        phone = r
        r.start(endpoint, name: SharedStore.ownName)
    }
    private func selectPhoneIfReady() {
        guard addPhone, file != nil, let id = phoneRegistration,
              let item = receivers?.first(where: { $0.id == id }) else { return }
        addPhone = false
        if !item.on { selectReceiver(id, on: true) }
    }
    func leavePhone() {
        guard let receiver = phone else { return }
        phoneTurn += 1; phone = nil; phoneStatus = nil; phoneRegistration = nil; addPhone = false
        receiver.stop()
    }
    func loadFile(_ url: URL) {
        let live = keeper.snapshot
        guard let endpoint = roomEndpoint, !startBlocked, !SendStatus.load().alive,
              let hostID = snap.state?.hostId, live.state?.hostId == hostID,
              file == nil, let targets = state?.targets, live.online, live.session == session,
              live.state?.phase == .off, live.state?.targets == targets, live.state?.targetsPending == false
        else { tell(String(localized: "Stop playback before opening an audio file.")); return }
        BroadcastGroup.forget()
        hideBroadcastPreview()
        fileTurn += 1
        let turn = fileTurn
        fileMode = .preparing; addPhone = phone != nil
        let sender = FileSource(expectedHost: hostID) { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.fileTurn == turn else { return }
                switch event {
                case .ready(let source):
                    self.preparedSource = source
                    if !self.matchesGroup(source) { self.forgetGroup() }
                    self.fileMode = .paused
                    self.selectPhoneIfReady()
                case .ended: self.stopFile(remember: true)
                case .failed: self.stopFile(); self.tell(String(localized: "Could not play this file. Check the file and selected speakers."))
                }
            }
        }
        file = sender
        sender.start(url, to: endpoint, name: SharedStore.ownName, id: HubLink.deviceID, targets: targets)
    }
    func playFile(_ enabled: Bool) {
        guard !restoringGroup, fileMode == .paused || fileMode == .playing else { return }
        if enabled && !filePreview.isEmpty {
            let live = keeper.snapshot
            guard live.online, live.session == session, let current = live.state,
                  let source = preparedSource, matchesGroup(source), matchesGroup(current),
                  source.canRoute, current.canRoute, current.phase == .on, !current.awaitingCommand,
                  receiverQueue.isEmpty, !startBlocked else {
                tell(String(localized: "Choose speakers before playing. Keep ZoscSync open."))
                return
            }
            for row in filePreview {
                guard source.receivers?.contains(where: { $0.id == row.id }) == true,
                      let fresh = current.receivers?.first(where: { $0.id == row.id }), !fresh.on else { continue }
                if fresh.volume != row.volume { receiverQueue.append((row.id, .volume(row.volume))) }
                receiverQueue.append((row.id, .select(true)))
            }
            restoringGroup = true
            sendNextReceiverChange()
            finishGroupIfReady()
            return
        }
        if enabled { forgetGroup() }
        file?.play(enabled); fileMode = enabled ? .playing : .paused
    }
    func stopFile(remember: Bool = false) {
        guard let current = file else { return }
        let live = keeper.snapshot
        let canSave = remember && !restoringGroup && receiverQueue.isEmpty && live.online && live.session == session
        forgetGroup()
        if canSave, var state = live.state, state.phase == .on, state.canRoute,
           !state.awaitingCommand, !state.bye, state.layoutEpoch != nil, state.hostId?.isEmpty == false,
           state.hostId == preparedSource?.hostId, state.layoutEpoch == preparedSource?.layoutEpoch {
            state.receivers = state.receivers?.filter { $0.on && $0.id != phoneRegistration }
            if state.receivers?.isEmpty == false { fileGroup = state }
        }
        preparedSource = nil
        receiverQueue.removeAll()
        fileTurn += 1; file = nil; fileMode = .idle; addPhone = false; current.stop()
        // A monitoring connection belongs to the old stream. A future monitor must join afresh.
        leavePhone()
    }

    private func matchesGroup(_ state: HostState) -> Bool {
        guard let saved = fileGroup, let epoch = saved.layoutEpoch else { return false }
        return !state.bye && state.phase != .waiting && saved.hostId == state.hostId && epoch == state.layoutEpoch
    }

    private func forgetGroup() {
        if restoringGroup { receiverQueue.removeAll() }
        restoringGroup = false; fileGroup = nil; previewLevels.removeAll()
    }

    private func refreshGroup() {
        guard let saved = fileGroup else { return }
        guard snap.online, let now = snap.state, matchesGroup(now), let live = now.receivers else {
            forgetGroup(); return
        }
        if now.phase == .off && (file == nil || fileMode == .preparing) {
            previewLevels = now.previewLevels(from: saved)
        } else if !previewLevels.isEmpty {
            guard file != nil, now.canRoute else { forgetGroup(); return }
            let ids = Set(live.map(\.id))
            previewLevels = previewLevels.filter { ids.contains($0.key) }
        }
        // Forget vanished IDs permanently, including when the name remains visible.
        let ids = Set(live.map(\.id))
        fileGroup?.receivers = saved.receivers?.filter { ids.contains($0.id) }
    }

    var filePreview: [HostState.Receiver] {
        guard !restoringGroup, let now = snap.state, matchesGroup(now),
              now.phase == .off || (fileMode == .paused && now.canRoute) else { return [] }
        return (now.receivers ?? []).compactMap { row in
            guard !row.on, let volume = previewLevels[row.id] else { return nil }
            return HostState.Receiver(id: row.id, name: row.name, on: false, volume: volume)
        }
    }

    func removePreview(_ id: String) {
        guard !restoringGroup else { return }
        previewLevels.removeValue(forKey: id)
        fileGroup?.receivers?.removeAll { $0.id == id }
    }

    private func finishGroupIfReady() {
        guard restoringGroup, receiverQueue.isEmpty, fileMode == .paused else { return }
        let live = keeper.snapshot
        guard live.online, live.session == session, let now = live.state, matchesGroup(now),
              now.canRoute, now.phase == .on else { forgetGroup(); return }
        guard !now.awaitingCommand else { return }
        forgetGroup()
        file?.play(true)
        fileMode = .playing
    }

    // MARK: Additional speakers

    /// The host recognizes the broadcast and its controller by the same device ID.
    /// The displayed source name and the extension's last local status are not proof of ownership.
    var receivers: [HostState.Receiver]? {
        guard demo == nil, snap.online, let s = snap.state, s.canRoute, !s.bye, s.phase != .waiting else { return nil }
        return s.receivers
    }

    /// The mixer can show local choices while the actual routing API stays unavailable.
    private var broadcastController: HostState? {
        guard foreground, showingBroadcast, !away, demo == nil, !posing, file == nil, phone == nil,
              !sendingNow, !stale, snap.online, let s = snap.state,
              let c = computer, c.letIn == true, (c.key ?? c.verifiedHostID) == s.hostId else { return nil }
        return s
    }

    var preparingBroadcast: Bool {
        guard let s = broadcastController else { return false }
        return BroadcastGroup.canChoose(s)
    }

    var mixerReceivers: [HostState.Receiver]? {
        guard preparingBroadcast, let rows = state?.receivers else { return receivers }
        return rows.map { row in
            guard let item = broadcastPreview.first(where: { $0.id == row.id }) else { return row }
            return .init(id: row.id, name: row.name, on: true, volume: item.volume) ?? row
        }
    }

    private func editBroadcast(_ id: String, level: Int?) {
        guard !startBlocked, let shown = broadcastController, BroadcastGroup.canChoose(shown) else { return }
        let live = keeper.snapshot
        guard live.online, live.session == session, let s = live.state, s.hostId == shown.hostId,
              s.layoutEpoch == shown.layoutEpoch, s.targets == shown.targets else { return }
        broadcastDraft.choose(s, id: id, level: level)
        refreshBroadcastPreview()
    }

    func receiverPending(_ id: String) -> Bool {
        state?.pendingReceiver == id || receiverQueue.contains { $0.id == id }
    }

    func selectReceiver(_ id: String, on: Bool) {
        if preparingBroadcast {
            guard let item = mixerReceivers?.first(where: { $0.id == id && $0.on != on }) else { return }
            editBroadcast(id, level: on ? item.volume : nil)
            return
        }
        guard !restoringGroup, !receiverPending(id), receivers?.contains(where: { $0.id == id && $0.on != on }) == true else { return }
        removePreview(id)
        receiverQueue.append((id, .select(on)))
        sendNextReceiverChange()
    }

    /// Keep a separate last value and place in line for each finger's speaker.
    func setReceiverVolume(_ id: String, to volume: Int, selectedOnly: Bool = false) {
        if preparingBroadcast {
            guard mixerReceivers?.contains(where: { $0.id == id && $0.on }) == true else { return }
            editBroadcast(id, level: volume)
            return
        }
        guard !restoringGroup, (0...100).contains(volume),
              receivers?.contains(where: { $0.id == id && (!selectedOnly || $0.on) }) == true else { return }
        if selectedOnly, targetsPending || state?.mute == true || state?.calibration == "running" { return }
        removePreview(id)
        if let i = receiverQueue.firstIndex(where: { item in
            if case .volume = item.change { return item.id == id }
            return false
        }) {
            receiverQueue[i].change = .volume(volume, selectedOnly: selectedOnly)
        } else {
            receiverQueue.append((id, .volume(volume, selectedOnly: selectedOnly)))
        }
        sendNextReceiverChange()
    }

    /// HostKeeper sends the next queued command before reporting an acknowledgement to the app.
    /// Hold these changes here so a change of source or registration can cancel them first.
    private func sendNextReceiverChange() {
        guard !receiverQueue.isEmpty else { return }
        let live = keeper.snapshot
        guard live.online, live.session == session, let s = live.state, s.canRoute, !s.bye,
              let list = s.receivers else { receiverQueue.removeAll(); return }
        if restoringGroup && (!matchesGroup(s) || s.phase != .on) { forgetGroup(); return }
        guard !s.awaitingCommand else { return }
        while !receiverQueue.isEmpty {
            let (id, change) = receiverQueue.removeFirst()
            guard let r = list.first(where: { $0.id == id }) else { continue }
            switch change {
            case .select(let on) where on != r.on: keeper.send("receiver \(id) \(on ? 1 : 0)")
            case .volume(let v, let selectedOnly) where v != r.volume:
                if selectedOnly && (!r.on || s.targetsPending || s.mute == true || s.calibration == "running") { continue }
                keeper.send("rvol \(id) \(v)")
            default: continue
            }
            return
        }
    }

    private func updateReceivers(from previous: HostKeeper.Snapshot) {
        guard previous.online, previous.session == session, let before = previous.state,
              snap.online, let s = snap.state else { receiverQueue.removeAll(); return }
        if let id = before.pendingReceiver, s.pendingReceiver != id {
            if s.acks != before.acks, s.errorCode?.isEmpty == false || s.error?.isEmpty == false {
                receiverQueue.removeAll { $0.id == id }
                switch s.errorCode {
                case "not_allowed":
                    receiverQueue.removeAll()
                    tell(String(localized: "Only the device sending sound can change these speakers"))
                case "not_found": tell(String(localized: "That speaker is gone"))
                case "bad_value": tell(String(localized: "The computer rejected that setting"))
                default: tell(String(localized: "The computer couldn’t do that"))
                }
            } else if s.acks == before.acks, s.canRoute {
                receiverQueue.removeAll { $0.id == id }
                tell(String(localized: "The computer didn’t answer"))
            }
        }
        guard !receiverQueue.isEmpty else { return }
        guard let receivers else { receiverQueue.removeAll(); return }
        receiverQueue.removeAll { edit in !receivers.contains { $0.id == edit.id } }
        sendNextReceiverChange()
    }

    /// Once more, with what was playing. An older computer knows only "on", which ends the sound of a phone that is playing there
    func again() { send(state?.pod != nil ? "again" : "on") }

    /// The computer's own words are in its own language, so the cases that have a code are said in ours
    private func refused(_ why: String) {
        switch keeper.snapshot.state?.errorCode {
        case "not_found": tell(String(localized: "That speaker is gone"))
        case "unknown_command": tell(String(localized: "ZoscSync on the computer is too old for that"))
        default: tell(readable(why) ?? String(localized: "The computer couldn’t do that"))
        }
    }

    private func tell(_ what: String) {
        notice = what; clearing?.cancel()
        clearing = Task { [weak self] in try? await Task.sleep(for: .seconds(Osc.Wait.toast)); if !Task.isCancelled { self?.notice = nil } }
    }

    private func remark(_ what: String) {
        aside = what; remarking?.cancel()
        remarking = Task { [weak self] in try? await Task.sleep(for: .seconds(Osc.Wait.hint)); if !Task.isCancelled { self?.aside = nil } }
    }

    func startDemo() { hangUp(); demo = DemoHost() }
    func leaveDemo() { if demo != nil { demo = nil; appear() } }

    // MARK: The phone's own sound

    func showBroadcastRow(_ visible: Bool) {
        showingBroadcast = visible
        refreshBroadcastPreview()
    }

    private func hideBroadcastPreview() {
        broadcastDraft.close()
        if !broadcastPreview.isEmpty { broadcastPreview = [] }
    }

    private func refreshBroadcastPreview() {
        guard let state = broadcastController else {
            hideBroadcastPreview(); return
        }
        guard state.phase == .off else {
            // The desktop can still be closing a just-stopped broadcast.
            if !state.canRoute || state.bye { BroadcastGroup.forget() }
            hideBroadcastPreview(); return
        }
        if startBlocked { broadcastDraft.pause(); return }
        let rows = broadcastDraft.preview(state)
        if rows != broadcastPreview { broadcastPreview = rows }
    }

    func removeBroadcastPreview(_ id: String) {
        guard broadcastPreview.contains(where: { $0.id == id }) else { return }
        if preparingBroadcast { editBroadcast(id, level: nil); return }
        BroadcastGroup.remove(id)
        refreshBroadcastPreview()
    }

    private func readSending() {
        let s = SendStatus.load()
        if s.alive { stopFile(); leavePhone() }
        if s.alive, s.phase == .on, let missed = s.missedSpeakers, !missed.isEmpty,
           sending.missedSpeakers != missed || sending.phase != .on {
            let names = (state?.receivers ?? []).filter { missed.contains($0.id) }.map(\.name)
            if names.isEmpty { tell(String(localized: "That speaker is gone")) }
            else {
                let list = names.formatted(.list(type: .and))
                tell(String(localized: "“\(list)” didn’t come back"))
            }
        }
        if s != sending { sending = s }
        if s.alive != sendingNow { sendingNow = s.alive; keepAwake() }
        refreshBroadcastPreview()
    }
    /// The extension may have been ended by iOS without a word, so look again now and then
    private func watchSending() {
        readSending(); sendCheck?.cancel()
        sendCheck = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for: .seconds(2)); guard let self, !Task.isCancelled else { return }; self.readSending() } }
    }
    func stopSending() {
        guard sendingNow else { return }
        let live = keeper.snapshot
        if demo == nil, live.session == session, receiverQueue.isEmpty, !startBlocked, sending.phase == .on {
            BroadcastGroup.remember(live)
        } else { BroadcastGroup.forget() }
        receiverQueue.removeAll()
        Signal.post(SendStatus.stop); SendStatus().save(); sending = SendStatus(); sendingNow = false
        refreshBroadcastPreview()
        keepAwake()
    }
}
