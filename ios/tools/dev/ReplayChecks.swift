import Foundation

/// The CLI supplies an isolated defaults suite and no audio devices.
enum ReplayChecks {
    private static let first = "aaaaaaaa", second = "bbbbbbbb", other = "cccccccc"
    private static let host = "test-room", epoch = String(repeating: "1", count: 32)
    private static let computer = SharedStore.Computer(key: host, name: "Room", letIn: true)
    private static func state(_ on: Bool, _ ids: [String] = [first, second], level: Int = 22,
                              marker: String = epoch, owner: Bool = true) -> HostState {
        let rows = ids.map { ["id": $0, "name": "Room", "on": on && $0 != other, "volume": level] as [String: Any] }
        return HostState(["phase": on ? "on" : "off", "host": ["id": host], "acks": 0, "receivers": rows,
                          "layoutEpoch": marker, "canRoute": owner && on, "targets": ["speaker": false, "pod": true]])
    }
    private static func save(_ state: HostState, online: Bool = true) {
        var snapshot = HostKeeper.Snapshot()
        snapshot.online = online; snapshot.state = state
        BroadcastGroup.remember(snapshot)
    }

    /// Read the panel decision in a separate process with the same test-only preferences.
    static func peer(_ mode: String) throws {
        if mode == "panel" {
            try check("separate panel saw both rows", BroadcastGroup.preview(state(false)).count == 2)
            BroadcastGroup.remove(second)
            try check("separate panel removed one", BroadcastGroup.preview(state(false)).map(\.id) == [first])
        } else if mode == "extension" {
            try check("only reviewed rows in extension", BroadcastGroup.takeForStart(computer)?.levels == [first: 22])
        } else if mode == "first-panel" {
            let idle = state(false, marker: "")
            var draft = BroadcastGroup.Draft()
            draft.choose(idle, id: second, level: 18)
            try check("first panel saw one", draft.preview(idle).map(\.id) == [second])
        } else if mode == "first-broadcast" {
            guard let group = BroadcastGroup.takeForStart(computer) else { throw CheckFailed(label: "first offer") }
            try check("first broadcast receives local choice", group.epoch == nil && group.levels == [second: 18])
            try check("cannot be consumed twice", BroadcastGroup.takeForStart(computer) == nil)
        } else { throw CheckFailed(label: "unexpected test role") }
    }

    static func processes() throws {
        defer { BroadcastGroup.forget() }
        save(state(true))
        for role in ["panel", "extension", "first-panel", "first-broadcast"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            p.environment = ProcessInfo.processInfo.environment.merging(["REPLAY_CHECK": SharedStore.testID.uuidString]) { _, b in b }
            p.arguments = ["--peer", role]
            try p.run()
            p.waitUntilExit()
            try check("child process \(role)", p.terminationStatus == 0)
        }
        try check("not available on another start", BroadcastGroup.takeForStart(computer) == nil)
        print("PASS two-process first broadcast preselection, 18 percent, single use")
    }
    static func preview() throws {
        defer { BroadcastGroup.forget() }
        let idle = state(false, [first, second, other])
        save(state(true, [first, second, other]))
        let rows = BroadcastGroup.preview(idle)
        try check("same names, disabled route omitted", rows.map(\.id) == [first, second] && rows.allSatisfy { !$0.on })
        BroadcastGroup.remove(second)
        try check("removed one", BroadcastGroup.preview(idle).map(\.id) == [first])
        let replacement = state(false, [other, second])
        try check("no namesake", BroadcastGroup.preview(replacement).isEmpty)
        try check("no resurrection", BroadcastGroup.preview(idle).isEmpty && BroadcastGroup.takeForStart(computer) == nil)
        save(state(true))
        try check("one of two left", BroadcastGroup.preview(replacement).map(\.id) == [second])
        try check("missing route pruned", BroadcastGroup.takeForStart(computer)?.levels == [second: 22])
        try check("consumed once", BroadcastGroup.takeForStart(computer) == nil)
    }

    static func invalidated() throws {
        defer { BroadcastGroup.forget() }
        let idle = state(false)
        var revoked = state(true), pending = state(true)
        revoked.bye = true
        pending.expect("receiver \(first) 0")
        for invalid in [revoked, pending, state(true, owner: false), idle, state(true, marker: "")] {
            save(invalid)
            try check("unsuitable stop", BroadcastGroup.preview(idle).isEmpty)
        }
        save(state(true), online: false)
        try check("offline stop", BroadcastGroup.preview(idle).isEmpty)
        var another = idle, waiting = idle
        another.hostId = "other-room"; waiting.phase = .waiting
        for invalid in [waiting, another, state(false, marker: String(repeating: "2", count: 32))] {
            save(state(true))
            try check("preview ready", BroadcastGroup.preview(idle).count == 2)
            try check("invalidated", BroadcastGroup.preview(invalid).isEmpty)
            try check("stays empty", BroadcastGroup.preview(idle).isEmpty && BroadcastGroup.takeForStart(computer) == nil)
        }
    }

    static func consent() throws {
        defer { BroadcastGroup.forget() }
        let idle = state(false), now = Date()
        save(state(true))
        try check("never shown", BroadcastGroup.takeForStart(computer) == nil)
        save(state(true))
        _ = BroadcastGroup.preview(idle)
        BroadcastGroup.withdraw()
        try check("background", BroadcastGroup.takeForStart(computer) == nil)
        save(state(true))
        _ = BroadcastGroup.preview(idle, now: now)
        try check("expired", BroadcastGroup.takeForStart(computer, now: now.addingTimeInterval(16)) == nil)
        save(state(true))
        _ = BroadcastGroup.preview(idle)
        try check("same name wrong host", BroadcastGroup.takeForStart(.init(key: "other", name: "Room", letIn: true)) == nil)
        save(state(true))
        _ = BroadcastGroup.preview(idle)
        var denied = computer
        denied.letIn = false
        try check("requires fresh permission", BroadcastGroup.takeForStart(denied) == nil)
    }

    static func beforeFirstStart() throws {
        BroadcastGroup.forget()
        defer { BroadcastGroup.forget() }
        let idle = state(false, marker: "")
        let time = Date()
        var draft = BroadcastGroup.Draft()
        draft.choose(idle, id: first, level: 14)
        draft.choose(idle, id: second, level: 63)
        try check("two local levels", draft.preview(idle).map(\.volume) == [14, 63])
        draft.choose(idle, id: first, level: 0)
        draft.choose(idle, id: second, level: nil)
        try check("remove and mute", draft.preview(idle).map(\.volume) == [0])
        draft.close()
        try check("hidden panel", BroadcastGroup.takeForStart(computer) == nil && draft.preview(idle).isEmpty)
        draft.choose(idle, id: first, level: 14)
        _ = draft.preview(idle, now: time)
        try check("timeout", BroadcastGroup.takeForStart(computer, now: time.addingTimeInterval(16)) == nil)
        try check("no offer after expiry", draft.preview(idle).isEmpty)
        draft.choose(idle, id: first, level: 14)
        _ = draft.preview(idle)
        try check("same name new registration", draft.preview(state(false, [other], marker: "")).isEmpty)
        try check("no stale group", BroadcastGroup.takeForStart(computer) == nil)
        draft.choose(idle, id: first, level: 14)
        _ = draft.preview(idle)
        guard let group = BroadcastGroup.takeForStart(computer) else { throw CheckFailed(label: "no initial offer") }
        try check("consumed once", draft.preview(idle).isEmpty && BroadcastGroup.takeForStart(computer) == nil)
        var active = state(true)
        active.receivers = idle.receivers
        var noEpoch = state(true, marker: "")
        noEpoch.receivers = idle.receivers
        var invalid = BroadcastGroup.Replay(group)
        try check("requires a fresh epoch", invalid.next(noEpoch) == .done)
        var plan = BroadcastGroup.Replay(group)
        try check("volume first", plan.next(active) == .send("rvol \(first) 14"))
        var changed = state(true, marker: String(repeating: "c", count: 32))
        changed.receivers = state(false, level: 14).receivers
        changed.acks = 1
        try check("rotation blocks enable", plan.next(changed) == .done)
    }

    static func commands() throws {
        defer { BroadcastGroup.forget() }
        save(state(true, [first]))
        _ = BroadcastGroup.preview(state(false))
        guard let group = BroadcastGroup.takeForStart(computer) else { throw CheckFailed(label: "missing group") }
        var active = state(true)
        active.receivers = state(false, level: 90).receivers
        var bad = active, replaced = active, foreign = active
        bad.hostId = "other-room"; replaced.receivers = state(false, [other]).receivers; foreign.canRoute = false
        var wrongEpoch = state(true, marker: String(repeating: "2", count: 32))
        wrongEpoch.receivers = active.receivers
        for invalid in [bad, replaced, foreign, wrongEpoch, state(false)] {
            var plan = BroadcastGroup.Replay(group)
            try check("reject different live source", plan.next(invalid) == .done)
        }
        var proposed = active, ok = active
        proposed.expect("rvol \(first) 22")
        ok.acks = 1; ok.receivers = state(false).receivers
        var denied = ok, wrongVolume = active
        denied.errorCode = "not_allowed"; wrongVolume.acks = 1
        for failed in [bad, replaced, foreign, wrongEpoch, denied, wrongVolume, active] {
            var plan = BroadcastGroup.Replay(group)
            try check("quieter level first", plan.next(active) == .send("rvol \(first) 22"))
            try check("proposal not a reply", plan.next(proposed) == .wait)
            try check("failed volume cannot enable", plan.next(failed) == .done)
        }
        var plan = BroadcastGroup.Replay(group)
        _ = plan.next(active)
        try check("acknowledged level", plan.next(ok) == .send("receiver \(first) 1"))
        ok.acks = 2
        try check("no repeated enable", plan.next(ok) == .done)
    }

    static func changingGroup() throws {
        defer { BroadcastGroup.forget() }
        save(state(true))
        _ = BroadcastGroup.preview(state(false))
        guard let group = BroadcastGroup.takeForStart(computer) else { throw CheckFailed(label: "missing group") }
        var initial = state(true)
        initial.receivers = state(false, level: 60).receivers
        var refused = initial
        refused.acks = 1
        refused.errorCode = "bad_value"
        var partial = BroadcastGroup.Replay(group)
        try check("first speaker requested", partial.next(initial) == .send("rvol \(first) 22"))
        try check("continue to available speaker", partial.next(refused) == .send("rvol \(second) 22"))
        var reply = initial
        reply.acks = 2; reply.receivers = state(false).receivers
        try check("second speaker confirmed", partial.next(reply) == .send("receiver \(second) 1"))
        reply.acks = 3
        reply.receivers = state(true, [second]).receivers
        try check("report only missing speaker", partial.next(reply) == .done && partial.missed(in: reply) == [first])

        // A row can disappear while a different speaker's command is being acknowledged.
        var disappearing = BroadcastGroup.Replay(group)
        _ = disappearing.next(initial)
        var pending = initial
        pending.receivers = state(false, [first], level: 60).receivers
        pending.expect("rvol \(first) 22")
        try check("pending while roster changes", disappearing.next(pending) == .wait)
        try check("vanished registration must stay removed", disappearing.next(refused) == .done)
    }
}
