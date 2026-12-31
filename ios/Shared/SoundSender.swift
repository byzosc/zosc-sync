import CoreMedia
import Foundation
import os

/// Sends the phone's sound to the picked computer until told to stop. Runs inside the broadcast extension, which iOS gives 50 MB of memory.
final class SoundSender {
    struct Timing { var beat = 0.5, giveUpSilent = 600.0, giveUpNothing = 3600.0, giveUpLost = 60.0 }

    private let keeper: HostKeeper, pump: SoundPump, timing: Timing, q: DispatchQueue, computer: SharedStore.Computer
    private var status = SendStatus(), timer: DispatchSourceTimer?, offlineSince: Date?, wasOn = false, over = false, saved = Date.distantPast
    private let report: (SendStatus) -> Void, finished: (SendStatus) -> Void
    /// Closed at launch and on each disconnect. Audio arriving before the first checked state is discarded.
    private let ready = OSAllocatedUnfairLock(initialState: false)
    private var previousOutputs: HostState.Targets?
    private var replay: BroadcastGroup.Replay?

    /// `finished` comes once, unless stop() was called first. Nothing here needs the main thread.
    init(computer: SharedStore.Computer, name: String, timing: Timing = Timing(), waits: [Double]? = nil, report: @escaping (SendStatus) -> Void = { $0.save() }, finished: @escaping (SendStatus) -> Void) {
        let q = DispatchQueue(label: "oscsync.sender"), k = HostKeeper(rate: SoundConverter.rate, name: name, choice: computer.choice, finder: Finder.make(), queue: q); if let waits { k.timing.waits = waits }
        self.q = q; self.keeper = k; self.timing = timing; self.computer = computer; self.report = report; self.finished = finished
        pump = SoundPump { [weak k, ready] data in
            if ready.withLock({ $0 }) { k?.pcm(data) }
        }
        status.phase = .connecting; status.computer = computer.name
    }

    func start(replaying group: BroadcastGroup? = nil) {
        let saved = SharedStore.outputCheck
        if saved?.pending == true {
            q.async { [self] in if !over { fail(.checkOutputs, "") } }
            return
        }
        keeper.onChange = { [weak self] s in self?.follow(s) }
        q.async { [self] in
            guard !over else { return }
            replay = group.map(BroadcastGroup.Replay.init)
            offlineSince = Date(); tell()
            let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + timing.beat, repeating: timing.beat); t.setEventHandler { [weak self] in self?.beat() }; t.resume(); timer = t
        }
        let targets = saved.map { HostState.Targets(speaker: $0.speaker, pod: $0.pod) }
        keeper.start(sourceHost: computer.key ?? computer.verifiedHostID, targets: targets)
    }

    /// The thread iOS delivers sound on
    func take(_ sample: CMSampleBuffer) { pump.take(sample) }

    /// Ends quietly: the person stopped it
    func stop(remember: Bool = false) {
        q.sync {
            guard !over else { return }
            if remember && replay == nil && status.phase == .on { BroadcastGroup.remember(keeper.snapshot) }
            close(); status = SendStatus(); report(status)
        }
    }

    /// Keep the first audio block out of an unconfirmed group. Commands are never retried
    /// on a different socket, and a forgotten registration cannot be reselected by name.
    private func preparingGroup(_ reported: HostKeeper.Snapshot) -> Bool {
        guard var plan = replay else { return false }
        let fresh = keeper.snapshot
        guard fresh.online, reported.sourceConnection == fresh.sourceConnection,
              let state = fresh.state else { replay = nil; return false }
        if let seen = reported.state, seen.receivers != state.receivers { plan.observe(seen) }
        switch plan.next(state) {
        case .wait: replay = plan; return true
        case .send(let command):
            if keeper.sendSourceChange(command, matching: fresh) { replay = plan; return true }
        case .done: break
        }
        status.missedSpeakers = plan.missed(in: state)
        replay = nil
        return false
    }

    private func close() { over = true; ready.withLock { $0 = false }; timer?.cancel(); timer = nil; keeper.stop() }
    private func tell() { status.updated = Date(); saved = status.updated; report(status) }

    private func follow(_ s: HostKeeper.Snapshot) {
        if over { return }; let before = status
        if s.sourceSelectionChanged { return fail(.checkOutputs, "") }
        if !s.name.isEmpty, s.name != computer.address { status.computer = s.name }
        if s.online {
            if !ready.withLock({ $0 }) {
                let check = previousOutputs.map { SharedStore.OutputCheck($0) } ?? SharedStore.outputCheck
                guard SharedStore.outputCheck?.pending != true, check?.accepts(s.state?.targets) != false else {
                    return fail(.checkOutputs, "")
                }
                if preparingGroup(s) { return }
                ready.withLock { $0 = true }
            }
            if let targets = s.state?.targets { previousOutputs = targets }
            offlineSince = nil; status.code = nil; status.hold = nil; status.message = s.state?.message ?? ""; status.phase = s.state?.phase == .on ? .on : .connecting; if status.phase == .on { wasOn = true }
        } else {
            ready.withLock { $0 = false }
            if s.tries > 0 || s.sourceConnection != 0 { replay = nil }
            if offlineSince == nil { offlineSince = Date() }
            switch s.trouble {
            case .waiting(let say, let code, let why)?: replay = nil; status.phase = .waiting; status.code = code; status.hold = why?.rawValue; status.message = say; offlineSince = nil // someone is on the way to the computer: that takes as long as it takes
            case .notAllowed(let say, _)?: SharedStore.turnedDown(computer); return fail(.notAllowed, say)
            case .ended(.replaced, let say)?: return fail(.replaced, say)
            case .ended(.failed, let say)?: return fail(.hostFailed, say)
            case .ended(.turnedOff, let say)?: return fail(.turnedOff, say)
            // It said so. After hanging up on us without a word it is only a guess, and HostKeeper goes on trying
            case .hostTooOld? where s.tries == 0, .appTooOld? where s.tries == 0: return fail(.tooOld, "")
            default: status.phase = .connecting; status.code = nil; status.hold = nil; status.message = ""
            }
        }
        if status.phase != before.phase || status.code != before.code || status.hold != before.hold || status.message != before.message || status.computer != before.computer { tell() }
    }

    private func beat() {
        if over { return }; let (peak, silent, nothing) = pump.check(); status.peak = peak; status.quietFor = max(silent, nothing)
        if silent > timing.giveUpSilent || nothing > timing.giveUpNothing { return fail(.quiet, "") }
        if let t = offlineSince, Date().timeIntervalSince(t) > timing.giveUpLost {
            switch keeper.snapshot.trouble { case .denied?: return fail(.denied, ""); case .hostTooOld?, .appTooOld?: return fail(.tooOld, ""); default: return fail(.unreachable, "") }
        }
        // The level meter needs it often, but only while there is something to see
        if peak > SoundPump.silence || Date().timeIntervalSince(saved) > 2 { tell() }
    }

    private func fail(_ why: SendStatus.Reason, _ say: String) { close(); status.phase = .failed; status.reason = why; status.message = say; status.code = nil; status.hold = nil; status.peak = 0; tell(); finished(status) }
}
