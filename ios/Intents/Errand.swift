import Foundation

/// One quick trip to the computer: connect, do something, hang up. Widgets, controls, Siri and Shortcuts use it, usually while the app isn't running.
enum Errand {
    enum Problem: Error, Equatable, CustomLocalizedStringResourceConvertible {
        case noComputer, notLetIn, stuck(Trouble), refused(String), tooSlow
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .noComputer: "Open ZoscSync first and pick a computer"
            case .notLetIn: "Open ZoscSync, then click Allow on the computer"
            case .stuck(let t): "\(t.title)"
            case .refused(let why): "\(readable(why) ?? String(localized: "The computer couldn’t do that"))"
            case .tooSlow: "The computer didn’t answer"
            }
        }
    }

    /// Runs the commands in order and returns what the computer says afterwards
    @discardableResult static func run(_ commands: [String], patience: Double = 6) async throws -> HostState {
        SharedStore.adopt()
        guard let computer = SharedStore.computer else { throw Problem.noComputer }
        // The computer would ask "allow this device?", and the question would be gone before anyone gets there
        guard computer.letIn == true else { throw Problem.notLetIn }
        do { let s = try await trip(to: computer, commands, patience); LastSeen(s, on: computer).save(); return s } catch {
            switch error as? Problem {
            case .refused?: break // it is there, it just didn't do it
            case .stuck(.waiting)?: SharedStore.mustAsk(computer); LastSeen.miss(computer)
            case .stuck(.notAllowed)?: SharedStore.turnedDown(computer); LastSeen.miss(computer)
            default: LastSeen.miss(computer)
            }
            throw error
        }
    }

    private static func trip(to computer: SharedStore.Computer, _ commands: [String], _ patience: Double) async throws -> HostState {
        let k = HostKeeper(name: SharedStore.ownName, choice: computer.choice, finder: Finder.make()); k.timing.search = patience * 0.7
        let state = AsyncThrowingStream<HostState, Error> { out in
            var before: HostState?, received = false, done = false, refused: String?
            k.onRefused = { _, why in refused = why }
            // Weakly: only the end of this trip, below, keeps the connection alive
            let finish = { [weak k] in
                if done { return }; done = true
                if let refused { out.finish(throwing: Problem.refused(refused)) } else if let s = k?.snapshot.state { out.yield(s); out.finish() } else { out.finish(throwing: Problem.tooSlow) }
            }
            k.onChange = { [weak k] s in
                guard let k else { return }
                if s.online, let t = s.state {
                    guard let was = before else {
                        before = t
                        if commands.contains("on"), SharedStore.outputCheck?.accepts(t.targets) == false {
                            refused = String(localized: "Check the selected speakers in ZoscSync before starting")
                            finish()
                        } else if commands.isEmpty { finish() }
                        else { commands.forEach(k.send) }
                        return
                    }
                    // An older host sends no receipts: then the first word after the command has to do
                    if let n = t.acks, n < commands.count { return }
                    if refused != nil || t.acks != nil && commands.allSatisfy({ happened($0, was, t) }) { return finish() }
                    // It has the command, but the player on the computer takes a moment, or there is no next song
                    if !received { received = true; DispatchQueue.main.asyncAfter(deadline: .now() + (t.acks == nil ? 0.6 : 2.5)) { finish() } }
                } else if !received, let t = s.trouble, !t.passing, t.final || s.tries >= 2 || s.tries == 0 && t != .offline { out.finish(throwing: Problem.stuck(t)) } // once is not enough: Wi-Fi may just be waking up
            }
            // "Looking for it" or "connecting" would sound as if something was still going on
            let late = DispatchWorkItem { [weak k] in if received { finish() } else { out.finish(throwing: k?.snapshot.trouble.flatMap { $0.passing ? nil : Problem.stuck($0) } ?? Problem.tooSlow) } }; DispatchQueue.main.asyncAfter(deadline: .now() + patience, execute: late)
            out.onTermination = { _ in late.cancel(); k.stop() }
        }
        k.start()
        for try await s in state { return s }
        throw Problem.tooSlow
    }

    /// The computer's news show that the command has worked. What it says before that is still about the last song
    private static func happened(_ command: String, _ was: HostState, _ now: HostState) -> Bool {
        switch command {
        case "next", "prev": now.media != nil && (now.media?.title != was.media?.title || now.media?.artist != was.media?.artist)
        case "play": now.media?.playing == true
        case "pause": now.media?.playing == false
        case "toggle": now.media != nil && now.media?.playing != was.media?.playing
        case "on": now.phase != .off
        case "off": now.phase == .off
        default: true
        }
    }
}
