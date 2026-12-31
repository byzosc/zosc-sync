import Observation
import SwiftUI

/// Does nothing but bring the extension onto the phone, get the computer's permission, and say how to use it. Apple allows an app with
/// such an extension no other purpose, which is why this isn't part of the remote.
@main
struct OutputApp: App {
    @State private var setup = Setup()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup { SetupPage().environment(setup) }.onChange(of: phase, initial: true) { _, p in if p == .active { setup.start() } else if p == .background { setup.stop() } }
    }
}

/// Finds the computers and gets each one that is tapped to say yes. The extension, which has the same id, may then connect without anyone being asked.
@MainActor @Observable
final class Setup {
    enum Step: Equatable { case searching, blocked, offline, pick, asking(code: String?), refused, tooOld, trouble, ready }

    private(set) var computers: [HostFinder.Host] = []
    private(set) var chosen: HostFinder.Host?
    private(set) var step = Step.searching
    @ObservationIgnored private var keeper: HostKeeper?
    @ObservationIgnored private var settling: Task<Void, Never>?

    func start() {
        if let keeper { keeper.retryNow(byHand: false); return }
        let k = HostKeeper(name: SoundStream.phone, id: PhoneID.value, choice: .host("")); k.onChange = { [weak self] s in MainActor.assumeIsolated { self?.follow(s) } }; keeper = k; k.start()
    }
    func stop() { if case .asking = step { return }; keeper?.stop(); keeper = nil }
    func choose(_ h: HostFinder.Host) { chosen = h; step = .searching; keeper?.choose(.host(h.id, name: h.name)); keeper?.retryNow() }

    private func follow(_ s: HostKeeper.Snapshot) {
        computers = s.hosts
        if s.online { step = .ready; return }
        guard chosen != nil else {
            switch s.trouble { case .denied?: step = .blocked; case .offline?: step = .offline; default: step = s.hosts.isEmpty ? .searching : .pick }
            // A single computer needs no choosing. Wait a moment in case there is another one.
            if s.hosts.count == 1, settling == nil { settling = Task { [weak self] in try? await Task.sleep(for: .seconds(1)); guard let self, !Task.isCancelled else { return }; settling = nil; if chosen == nil, computers.count == 1 { choose(computers[0]) } } }
            return
        }
        switch s.trouble {
        case .waiting(_, let code, _)?: step = .asking(code: code)
        case .notAllowed?: step = .refused
        case .hostTooOld?, .appTooOld?: step = .tooOld
        case .denied?: step = .blocked
        case .offline?: step = .offline
        case .unreachable?, .notRunning?, .notFound?, .turnedAway?, .ended?: step = .trouble
        default: break
        }
    }
}

struct SetupPage: View {
    @Environment(Setup.self) private var setup
    @Environment(\.openURL) private var openURL
    @State private var disc = SyncDisc()

    var body: some View {
        ScrollView {
            VStack(spacing: Osc.Size.section) {
                VStack(spacing: Osc.Space.s8) {
                    SyncDiscView(disc).padding(.bottom, Osc.Space.s24)
                    ZStack { Sentence(text: words.title).style(Osc.Style.title).swaps(words.title) }.accessibilityAddTraits(.isHeader)
                    if case .asking(let code?) = setup.step { Text(verbatim: code).font(Osc.Style.code).tracking(Osc.Style.codeTracking).padding(.vertical, Osc.Space.s12).accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " "))) }
                    ZStack { Sentence(text: words.detail).style(Osc.Style.body, Osc.Paint.inkSoft).swaps(words.detail) }
                }
                .multilineTextAlignment(.center)
                if setup.step == .blocked { Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.buttonStyle(.main) }
                if setup.step == .refused || setup.step == .trouble, let c = setup.chosen { Button("Try again") { setup.choose(c) }.buttonStyle(.main) }
                if setup.computers.count > 1 {
                    Rows { ForEach(setup.computers) { c in Button { setup.choose(c) } label: { Row(icon: c.os == "mac" ? .laptop : .computer, name: c.name) { RowMark(icon: setup.step == .ready && setup.chosen?.id == c.id ? .check : nil) } }.buttonStyle(RowStyle()) } }
                }
                if setup.step == .ready { how }
            }
            .padding(.horizontal, Osc.Size.margin).padding(.vertical, Osc.Space.s48).frame(maxWidth: Osc.Size.panel).frame(maxWidth: .infinity)
        }
        .background(Osc.Paint.ground.ignoresSafeArea()).tint(Osc.Paint.ink).onChange(of: setup.step, initial: true) { _, s in show(s) }
    }

    private var how: some View {
        VStack(spacing: Osc.Space.s24) {
            Titled(title: "From now on") {
                Rows {
                    Row(name: String(localized: "Play something")) { Text(verbatim: "1").style(Osc.Style.readout, Osc.Paint.inkSoft) }
                    Row(name: String(localized: "Open Control Center and touch the list of speakers")) { Text(verbatim: "2").style(Osc.Style.readout, Osc.Paint.inkSoft) }
                    Row(name: String(localized: "Choose “\(setup.chosen?.name ?? "")”")) { Text(verbatim: "3").style(Osc.Style.readout, Osc.Paint.inkSoft) }
                }
            }
            Titled(title: "Good to know") {
                VStack(alignment: .leading, spacing: Osc.Space.s12) {
                    Text("It goes on with the screen locked, and the volume buttons work for the speakers.")
                    Text("While a video is on the screen iOS often refuses. Pause it, choose the computer, and play on.")
                    Text("Most games keep their sound to themselves.")
                    Text("You don’t need to open this app again, but don’t delete it.")
                }
                .style(Osc.Style.body, Osc.Paint.inkSoft).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Osc.Size.cardPad)
            }
        }
    }

    private var words: (title: String, detail: String) {
        switch setup.step {
        case .searching: (String(localized: "Looking for the computer"), String(localized: "Open ZoscSync on the computer, on the same Wi-Fi"))
        case .pick: (String(localized: "Which computer are the speakers connected to?"), " ")
        case .blocked: (String(localized: "The local network is blocked"), String(localized: "Turn on Local Network for ZoscSync in Settings, then come back"))
        case .offline: (String(localized: "No network"), String(localized: "The search goes on once you are online"))
        case .asking: (String(localized: "Click Allow on the computer"), String(localized: "It shows the same number. It asks only once"))
        case .refused: (String(localized: "Nobody clicked Allow"), String(localized: "Someone has to click it there. If it doesn’t ask, wait a minute"))
        case .tooOld: (String(localized: "The versions don’t match"), String(localized: "Update ZoscSync on the computer and this app"))
        case .trouble: (String(localized: "Can’t reach “\(setup.chosen?.name ?? "")”"), String(localized: "It may be asleep, without ZoscSync open, or on another network"))
        case .ready: (String(localized: "“\(setup.chosen?.name ?? "")” is in the list of speakers"), String(localized: "Every app can play on it now, without this one being open"))
        }
    }

    private func show(_ s: Setup.Step) {
        switch s { case .searching, .pick: disc.set(.seek); case .asking: disc.set(.knock); case .ready: disc.set(.lock); default: disc.set(.fault, 1) }
    }
}
