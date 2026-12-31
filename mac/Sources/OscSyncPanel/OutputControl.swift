import Foundation
import Network
import OscSyncHost
import OscSyncShared

/// Host continuity is scoped to the source currently admitted on this host.
/// Never infer identity from the advertised display name or network address.
struct MixerLayoutKey: Equatable {
    let host: String, epoch: String
    init?(_ state: HostState) {
        guard let id = state.hostId, !id.isEmpty, let marker = state.layoutEpoch,
              state.receivers != nil, !state.bye, state.phase != .waiting else { return nil }
        host = id; epoch = marker
    }
}

/// 面板打开时用独立遥控连接查看和选择输出。不必先以声源身份接管电脑。
@MainActor final class OutputControl {
    private var link: HubLink?, generation = 0
    private(set) var endpoint: NWEndpoint?
    var retryEndpoint: NWEndpoint? {
        guard recovery == .retrying, link == nil, let retryAt,
              ProcessInfo.processInfo.systemUptime >= retryAt else { return nil }
        return endpoint
    }
    private var last = 0.0, ack = 0, expected: Int?
    private var retryAt: TimeInterval?
    private var retryDelay: TimeInterval = 1
    private var greeted = false
    enum Recovery { case retrying, manual }
    private(set) var recovery: Recovery?
    private var admitted = false
    private var advertisedID: String?
    private var peer = HostIdentity()
    private(set) var wrongHost = false
    var verifiedID: String? { admitted ? peer.id : nil }
    private var requested: OutputTargets?
    private(set) var targets: OutputTargets?, calibrating = false
    private(set) var access: Trouble?
    var awaitingReply: Bool {
        link != nil && greeted && !admitted && access == nil && recovery == nil && !wrongHost
    }
    var code: String? {
        if case .waiting(_, let number, _) = access { return number }
        return nil
    }
    private(set) var receivers: [HostState.Receiver]?
    private(set) var level: Double?, podLevel: Double?
    private(set) var supportsReceivers = false
    // A controller may see the same speaker rows before and during playback.
    // Advertise the shortcut only for a live, admitted, identified host.
    private(set) var playingHostID: String?
    private(set) var idleLayout: MixerLayoutKey?
    private(set) var outputs: [HostState.Item]?, pods: [HostState.Item]?
    var pending: Bool { expected != nil }
    var changed: (_ failed: Bool) -> Void = { _ in }
    var confirmed: (OutputTargets) -> Void = { _ in }
    deinit { link?.close() }

    func watch(_ to: NWEndpoint?, hostID: String?, name: String, id: String?) {
        let now = ProcessInfo.processInfo.systemUptime
        if endpoint == to, advertisedID == hostID {
            if link != nil {
                if now - last > 6 { disconnected(.lost) }
                return
            }
            guard let retryAt, now >= retryAt else { return }
        } else {
            let sameHost = to != nil && hostID?.isEmpty == false && advertisedID == hostID
            let retrying = sameHost && recovery == .retrying
            // Losing an interface while waiting must not ask for access
            // twice, or turn a refusal into a new automatic connection.
            let hold = sameHost && !retrying && !admitted &&
                (greeted || access != nil || wrongHost || recovery == .manual)
            let previousAccess = access, mismatch = wrongHost
            end()
            endpoint = to
            advertisedID = hostID
            peer = HostIdentity(hostID)
            wrongHost = false
            admitted = false
            if hold {
                switch previousAccess {
                case .notAllowed, .denied: access = previousAccess
                default:
                    if mismatch { wrongHost = true }
                    else { recovery = .manual }
                }
                return
            }
            if retrying { recovery = .retrying } else { retryDelay = 1 }
        }
        retryAt = nil
        guard let to else { return }
        let l = HubLink(), turn = generation
        link = l; last = now; greeted = false
        l.onReady = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == turn else { return }
                self.greeted = true
                self.admitted = false
                if self.awaitingReply { self.changed(false) }
            }
        }
        l.onState = { [weak self] j in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == turn else { return }
                self.update(j)
            }
        }
        l.onClosed = { [weak self] reason in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == turn else { return }
                self.disconnected(reason)
            }
        }
        l.open(to, rate: 0, name: name, id: id ?? HubLink.deviceID)
    }

    func retryNow() {
        guard link == nil, wrongHost || recovery != nil else { return }
        if recovery != nil { recovery = .retrying }
        retryAt = 0
    }

    func requestAccessAgain(to name: String) {
        guard link == nil, case .notAllowed = access else { return }
        access = .connecting(host: name)
        retryAt = 0
    }

    // The panel's regular refresh drives retries. No detached task can
    // reopen a hidden panel or replay a command from the old connection.
    private func disconnected(_ reason: HubLink.End) {
        let failed = pending
        // Bonjour may arrive before the listener is ready. Only retry an
        // identified computer before the greeting, or an admitted session.
        // A greeting without a reply may already have asked for access.
        let beforeGreeting = !greeted && advertisedID?.isEmpty == false && !wrongHost
        end()
        switch reason {
        case .bye(let state):
            if state.reason == "not_allowed" {
                access = .notAllowed(say: "", why: state.errorCode.flatMap(Trouble.Refusal.init))
            } else {
                recovery = .manual
            }
            admitted = false
        case .denied:
            admitted = false
            access = .denied
        case .refused, .unreachable, .silent, .lost:
            if admitted || beforeGreeting {
                recovery = .retrying
                retryAt = ProcessInfo.processInfo.systemUptime + retryDelay
                retryDelay = min(16, retryDelay * 2)
            } else if !wrongHost, greeted || advertisedID?.isEmpty == false {
                recovery = .manual
            }
        }
        changed(failed)
    }

    private func end() {
        generation += 1
        retryAt = nil; recovery = nil
        link?.close(); link = nil
        outputs = nil; pods = nil; receivers = nil; level = nil; podLevel = nil
        supportsReceivers = false; idleLayout = nil; playingHostID = nil
        targets = nil; expected = nil; requested = nil; calibrating = false; access = nil; ack = 0
    }

    private func update(_ j: [String: Any]) {
        let s = HostState(j)
        last = ProcessInfo.processInfo.systemUptime
        let wasRetrying = recovery != nil || awaitingReply
        recovery = nil
        let allowed = s.phase != .waiting && !s.bye
        let wasWrong = wrongHost
        if allowed {
            guard peer.accepts(s.hostId) else {
                // A stale service may now resolve to another computer. Invalidate
                // the old rows and any pending start, and wait for an explicit retry.
                end(); admitted = false; wrongHost = true
                changed(true)
                return
            }
            wrongHost = false
        }
        let was = targets, busy = calibrating, flight = pending, previousAccess = access
        // A locked, full-screen or busy host waits without a code.
        access = s.phase == .waiting ? .waiting(say: "", code: s.code, why: s.reason.flatMap(Trouble.Hold.init)) : nil
        calibrating = s.calibration == "running"
        // 等待许可或断开后不能沿用旧名单。
        admitted = allowed
        if allowed { retryDelay = 1 }
        let newOutputs = allowed ? s.outputs : nil, newPods = allowed ? s.pods : nil
        let supports = allowed && j["receivers"] is [[String: Any]]
        let playing = supports && s.phase == .on && !calibrating ? s.hostId : nil
        let next = allowed ? s.receivers : nil
        let layout = allowed && s.phase == .off ? MixerLayoutKey(s) : nil
        let devicesChanged = outputs != newOutputs || pods != newPods || supportsReceivers != supports || playingHostID != playing
            || next != receivers || level != s.speakerVolume || podLevel != s.podVolume || idleLayout != layout
        idleLayout = layout
        receivers = next; level = allowed ? s.speakerVolume : nil; podLevel = allowed ? s.podVolume : nil
        supportsReceivers = supports
        playingHostID = playing
        outputs = newOutputs; pods = newPods
        // 两个字段都必须为布尔值，不能把 0、1 或单独一个开关当成支持。
        targets = allowed ? OutputTargets(j["targets"]) : nil
        if let n = s.acks { ack = n }
        var failed = false
        if let expected, ack >= expected || targets == nil || (s.acks == nil && targets == requested) {
            failed = s.errorCode != nil || s.error != nil || targets != requested
            self.expected = nil; requested = nil
            if !failed, let targets { confirmed(targets) }
        }
        if wasRetrying || wasWrong != wrongHost || devicesChanged || was != targets || busy != calibrating || flight != pending || previousAccess != access || failed { changed(failed) }
    }

    func select(_ pair: OutputTargets) {
        guard let link, let targets, pair != targets, !pending, !calibrating else { return }
        expected = ack + 1; requested = pair
        link.command(pair.command)
        changed(false)
        let turn = generation, n = expected
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.generation == turn, self.expected == n else { return }
            self.disconnected(.lost)
        }
    }
}
