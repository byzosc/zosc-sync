import SwiftUI
import UniformTypeIdentifiers

/// The remote itself: are the speakers in sync, how loud is each, and what is playing
struct RemotePage: View {
    enum Open: String, Identifiable { case computer, pod, receivers; var id: String { rawValue } }

    let space: Namespace.ID
    @Environment(Remote.self) private var remote
    @Environment(SyncDisc.self) private var disc
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var type
    @State private var open: Open?
    @State private var choosingFile = false

    var body: some View {
        let s = remote.state ?? HostState()
        GeometryReader { g in
            let stage = Stage(g.size, width, type)
            ScrollView {
                all(s, stage).padding(.horizontal, Osc.Size.margin).padding(.bottom, Osc.Space.s20)
                    .frame(maxWidth: stage.wide ? Osc.Size.panel * 2 : Osc.Size.panel, minHeight: stage.box).frame(maxWidth: .infinity, minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .animation(Osc.Motion.move, value: remote.notice).animation(Osc.Motion.shift, value: s.source.isEmpty)
        .sheet(item: $open) { page in
            if page == .receivers { ReceiverPage() } else { SpeakerPage(which: page) }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { remote.loadFile(url) }
        }
        .onChange(of: remote.mixerReceivers == nil) { _, unavailable in
            if unavailable, open == .receivers { open = nil }
        }
        #if DEBUG
        .onAppear { if let o = Scenes.sheet.flatMap(Open.init) { open = o } }
        #endif
    }

    @ViewBuilder private func all(_ s: HostState, _ stage: Stage) -> some View {
        if stage.wide {
            HStack(spacing: Osc.Space.s48) {
                VStack(spacing: Osc.Space.s24) { Status(state: s, space: space, stage: stage).overlay(alignment: .bottom) { toast }; power(s) }.frame(maxWidth: .infinity)
                VStack(spacing: Osc.Space.s24) { bars(s); lines(s) }.frame(maxWidth: .infinity)
            }
        } else {
            // What there is to spare lies between the lines and the button. So the bars stay where they are, whatever comes and goes below them
            VStack(spacing: 0) {
                Status(state: s, space: space, stage: stage).padding(.top, stage.top)
                bars(s).overlay(alignment: .top) { toast.alignmentGuide(.top) { $0[.bottom] + Osc.Size.barGap } }.padding(.top, stage.gap)
                lines(s).padding(.top, Osc.Space.s24)
                Spacer(minLength: Osc.Space.s24)
                power(s)
            }
        }
    }
    /// In the one place where there is nothing to press
    @ViewBuilder private var toast: some View { if open != .receivers, let n = remote.notice { Toast(text: n) } }

    // MARK: Speakers

    private func bars(_ s: HostState) -> some View {
        let rows = [speaker(s, .computer), speaker(s, .pod)] + extraSpeakers(s)
        return VStack(spacing: Osc.Space.s8) {
            SpeakerBars(speakers: rows, disc: disc,
                        linked: Binding { remote.linked } set: { remote.link($0) })
                .id(rows.map { $0.id + ($0.joins ? "+" : "-") })
                .id(remote.preparingBroadcast)
                .disabled(remote.stale || remote.targetsPending || remote.restoringGroup || s.calibration == "running")
                .fixedSize(horizontal: false, vertical: true)
            if remote.checkTargets, s.targets != nil {
                Button("Use the checked speakers") { remote.acceptCurrentTargets() }
                    .buttonStyle(.quiet).disabled(remote.stale).accessibilityIdentifier("accept-targets")
            }
        }
    }
    private func extraSpeakers(_ s: HostState) -> [Speaker] {
        guard let items = remote.mixerReceivers else { return [] }
        let preparing = remote.preparingBroadcast
        let names = ReceiverPage.labels(for: items)
        return items.map { item in
            let id = item.id
            return Speaker(id: "mixer-\(id)", name: names[id] ?? String(localized: "Speaker"),
                           volume: item.on ? Double(item.volume) : nil, muted: s.mute == true,
                           note: item.on ? nil : String(localized: "Not selected"),
                           route: .init(id: "target-\(id)", selected: item.on, enabled: !remote.receiverPending(id)) {
                               guard preparing == remote.preparingBroadcast else { return }
                               remote.selectReceiver(id, on: !item.on)
                           }) { v in
                guard preparing == remote.preparingBroadcast else { return }
                remote.setReceiverVolume(id, to: v, selectedOnly: true)
            } tap: { open = .receivers }
        }
    }
    private func speaker(_ s: HostState, _ which: Open) -> Speaker {
        let pod = which == .pod, command = pod ? "podvol" : "speaker", others = (pod ? s.pods : s.outputs)?.contains { !$0.on } ?? false, bad = remote.mood == .failed && s.failing == (pod ? 1 : 0)
        let selected = (pod ? s.targets?.pod : s.targets?.speaker) != false
        let mood: Speaker.Mood = !selected ? .fine : bad ? .failed(others ? String(localized: "No answer. Tap to choose another one") : String(localized: "No answer. Tap to try again"), opens: others)
            : pod && s.phase == .connecting && remote.mood == .apart && !remote.stale ? .busy(s.trouble == nil ? nil : s.trouble == "homepod_missing" && s.played == false ? String(localized: "Looking for it…") : String(localized: "No answer yet")) : .fine
        let route = s.targets.map { pair in
            Speaker.Route(id: pod ? "target-pod" : "target-speaker", selected: selected, enabled: remote.canChangeTargets) {
                guard remote.state?.targets == pair else { return }
                remote.selectTargets(.init(speaker: pod ? pair.speaker : !pair.speaker, pod: pod ? !pair.pod : pair.pod))
            }
        }
        return Speaker(id: command, name: pod ? s.podName : String(localized: "Computer"),
                       volume: selected ? (pod ? s.podVolume : s.speakerVolume) : nil, muted: s.mute == true, mood: mood,
                       note: selected ? nil : String(localized: "Not selected"), limit: pod ? nil : Double(Osc.Feel.limit), route: route) {
            remote.send("\(command) \($0)")
        } tap: { if selected, bad, !others { remote.again() } else { open = which } }
    }

    // MARK: Where the sound comes from. These lines have no background: only speakers and buttons do.

    /// The sound of this device is what they play
    private func ours(_ s: HostState) -> Bool { remote.sendingNow && !s.source.isEmpty }
    private func lines(_ s: HostState) -> some View {
        VStack(spacing: Osc.Space.s16) {
            if !s.source.isEmpty, !remote.sendingNow, remote.fileMode == .idle {
                Text("Playing from “\(s.source)”").style(Osc.Style.name).frame(maxWidth: .infinity, minHeight: Osc.Size.hit, alignment: .leading).accessibilityIdentifier("source")
            } else if s.source.isEmpty, s.hasPlayer { Player(media: s.media).disabled(remote.stale) }
            if remote.fileMode == .idle && remote.phoneStatus == nil {
                if remote.preparingBroadcast, remote.mixerReceivers?.isEmpty == false {
                    Text("Choose extra speakers above, then tap Play on this device.")
                        .style(Osc.Style.note, Osc.Paint.inkSoft)
                } else if !remote.broadcastPreview.isEmpty {
                    groupPreview(remote.broadcastPreview, state: s, remove: remote.removeBroadcastPreview)
                }
                SendRow(bare: ours(s)).disabled((remote.stale || remote.startBlocked) && !remote.sendingNow)
                    .onAppear { remote.showBroadcastRow(true) }
                    .onDisappear { remote.showBroadcastRow(false) }
            }
            if remote.canUsePhone || remote.phoneStatus != nil || remote.fileMode != .idle {
                phoneControls(s)
            }
            if let list = remote.mixerReceivers, !list.isEmpty || !remote.preparingBroadcast {
                Button { open = .receivers } label: {
                    Rows {
                        Row(icon: .laptop, name: String(localized: "Additional speakers")) {
                            Text(verbatim: "\(list.filter(\.on).count) / \(list.count)").style(Osc.Style.readout)
                            RowMark(icon: .forward)
                        }
                    }
                }
                .buttonStyle(RowStyle()).accessibilityIdentifier("receivers")
            }
        }
    }

    private func groupPreview(_ rows: [HostState.Receiver], state s: HostState,
                              remove: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: Osc.Space.s8) {
            let labels = ReceiverPage.labels(for: s.receivers ?? [])
            Text("Also play on these speakers when you press Play").style(Osc.Style.note, Osc.Paint.inkSoft)
            ForEach(rows) { row in
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    HStack {
                        Text(verbatim: labels[row.id] ?? "").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(verbatim: "\(row.volume)%").monospacedDigit()
                    }
                    Button("Remove from group") { remove(row.id) }
                        .accessibilityIdentifier("remove-preview-\(row.id)")
                        .frame(minHeight: Osc.Size.hit)
                }.style(Osc.Style.note)
            }
        }
    }

    @ViewBuilder private func phoneControls(_ s: HostState) -> some View {
        VStack(alignment: .leading, spacing: Osc.Space.s8) {
            let preview = remote.filePreview
            if !preview.isEmpty { groupPreview(preview, state: s, remove: remote.removePreview) }
            Toggle("Use this device as a speaker", isOn: Binding(get: { remote.phoneStatus != nil }, set: { enabled in
                if enabled { remote.joinPhone() } else { remote.leavePhone() }
            })).accessibilityIdentifier("join-phone-speaker")
            if let status = remote.phoneStatus, remote.fileMode == .idle {
                Text(status == .receiving ? "Playing on this device" : "Select this device on the source. Keep ZoscSync open.")
                    .style(Osc.Style.note, Osc.Paint.inkSoft)
            }
            if remote.fileMode == .idle, s.phase == .off, s.targets != nil {
                Button("Choose an audio file") { choosingFile = true }.buttonStyle(.quiet)
                    .disabled(remote.startBlocked).accessibilityIdentifier("open-file")
            } else if remote.fileMode != .idle {
                Text("Choose speakers before playing. Keep ZoscSync open.").style(Osc.Style.note, Osc.Paint.inkSoft)
                Button(remote.fileMode == .playing ? "Pause file" : "Play file") {
                    remote.playFile(remote.fileMode != .playing)
                }.buttonStyle(.quiet).disabled(remote.fileMode == .preparing || remote.startBlocked || remote.restoringGroup)
            }
        }
    }

    /// Always the same button in the same place: it starts, and it stops whatever is playing
    @ViewBuilder private func power(_ s: HostState) -> some View {
        if remote.fileMode != .idle { Button { remote.stopFile(remember: true) } label: { SignLabel(icon: .stop, text: "Stop") }.buttonStyle(.main).accessibilityIdentifier("stop-file") }
        else if ours(s) { Button { remote.stopSending() } label: { SignLabel(icon: .stop, text: "Stop") }.buttonStyle(.main).accessibilityIdentifier("send-stop") }
        else if remote.preparingBroadcast, !remote.broadcastPreview.isEmpty {
            Button("Play computer audio without extra speakers") { remote.send("on") }
                .buttonStyle(.quiet).disabled(remote.startBlocked).accessibilityIdentifier("on")
        }
        else if s.phase == .off, remote.mood == .failed, s.ended == nil { Button("Try again") { remote.again() }.buttonStyle(.main).disabled(remote.stale || remote.startBlocked).accessibilityIdentifier("on") }
        else if s.phase == .off { Button(s.targets?.both == false ? "Start" : "Play together") { remote.send("on") }.buttonStyle(.main).disabled(remote.stale || remote.startBlocked).accessibilityIdentifier("on") }
        else if remote.mood == .failed, s.failing == 1, s.source.isEmpty, s.targets == nil { Button("Only the computer for now") { remote.send("off") }.buttonStyle(.quiet).disabled(remote.stale).accessibilityIdentifier("off") }
        else { Button { remote.send("off") } label: { SignLabel(icon: .stop, text: "Stop") }.buttonStyle(.main).disabled(remote.stale).accessibilityIdentifier("off") }
    }
}

extension HostState {
    var noPrimary: Bool { targets?.speaker == false && targets?.pod == false }
    var outputTitle: String? {
        guard let pair = targets, !pair.both else { return nil }
        let extra = receivers?.contains(where: \.on) == true
        if pair.pod { return extra ? String(localized: "HomePod and other speakers") : String(localized: "HomePod only") }
        if pair.speaker { return extra ? String(localized: "Computer and other speakers") : String(localized: "Computer only") }
        return extra ? String(localized: "Additional speakers") : String(localized: "No speakers selected")
    }
    /// It may be over in a moment, and there is nothing to be done about it
    var mayPass: Bool { trouble.map { !["speaker_missing", "speaker_lost", "no_capture", "signed_out", "homepod_refused"].contains($0) } ?? false }

    /// What to say in the first seconds of a trouble that may pass
    var hiccupWords: (title: String, detail: String) {
        switch trouble {
        case "late": (String(localized: "The computer was too busy for a moment"), String(localized: "Getting in step again"))
        case "homepod_missing" where played == false: (podIs.map { String(localized: "Looking for “\($0)”") } ?? String(localized: "Looking for speakers"), String(localized: "Plug it in, on the same network as the computer"))
        case "homepod_lost" where played == false: (String(localized: "“\(podName)” isn’t answering"), String(localized: "Slower than usual, hold on"))
        case "homepod_missing", "homepod_lost": (String(localized: "Connection lost, getting it back"), String(localized: "“\(podName)” isn’t answering"))
        default: (String(localized: "It did not play, trying again"), readable(message) ?? String(localized: "Takes a few seconds"))
        }
    }

    /// Why it isn't playing although it should: what happened, and what will happen by itself or what to do. The same words as in the computer's own window
    var troubleWords: (title: String, detail: String) {
        let trying = phase != .off, who = ended ?? ""
        let still = !source.isEmpty || (targets?.speaker == false && who.isEmpty) ? String(localized: "The sound is on hold.") : who.isEmpty ? String(localized: "The computer keeps playing.") : String(localized: "“\(who)” has stopped.")
        // Sound that came from a device ended with it: trying again here would play the computer's own
        let power = who.isEmpty ? String(localized: "Check that it has power, then try again") : String(localized: "Check its power, then start again on that device")
        func both(_ next: String) -> String { still + (still.last?.isASCII == true ? " " : "") + next }
        switch trouble {
        case "speaker_missing": return (String(localized: "The computer has no speaker"), String(localized: "Connect speakers or headphones to it"))
        case "speaker_lost": return (String(localized: "The computer’s speaker is gone"), String(localized: "Plug it in again, or choose another one"))
        case "no_capture": return (String(localized: "Can’t get at the computer’s own sound"), String(localized: "This device can still play. The computer says what is missing"))
        case "signed_out": return (String(localized: "Nobody is signed in on the computer"), String(localized: "Sign in there first"))
        case "late": return (String(localized: "The computer was too busy for a moment"), String(localized: "Getting in step again"))
        case "homepod_missing" where podIs == nil: return (String(localized: "No other speaker found"), String(localized: "Plug it in, on the same network as the computer"))
        case "homepod_missing": return (String(localized: "“\(podName)” not found"), both(trying ? String(localized: "It joins in once it is on the same network") : who.isEmpty ? String(localized: "Check its power and network, then try again") : power))
        case "homepod_refused": return (String(localized: "“\(podName)” doesn’t let the computer play"), String(localized: "In the Home app: Home Settings, Speakers & TV. Choose Anyone On the Same Network, no password"))
        case "homepod_lost", nil:
            if trouble == nil, targets?.pod == false {
                return (String(localized: "The computer’s speaker is gone"), String(localized: "Plug it in again, or choose another one"))
            }
            if played == false { return (String(localized: "Can’t reach “\(podName)”"), both(trying ? String(localized: "It joins in as soon as it answers") : power)) }
            return trying ? (String(localized: "“\(podName)” dropped out"), both(String(localized: "It joins in again when it’s back"))) : (String(localized: "“\(podName)” didn’t come back"), both(power))
        default: return (String(localized: "It did not play"), readable(message) ?? (trying ? String(localized: "Trying again") : String(localized: "Try again, or look at the computer")))
        }
    }
    /// Which speaker is to blame: 0 is the computer's own, 1 the HomePod, nil neither of them
    var failing: Int? {
        switch trouble {
        case "speaker_missing", "speaker_lost": return targets?.speaker == false ? nil : 0
        case "homepod_missing", "homepod_lost", "homepod_refused": return targets?.pod == false ? nil : 1
        case nil: return noPrimary ? nil : targets?.pod == false ? 0 : 1
        default: return nil
        }
    }

    /// One that is missing from the network is not in the list either, but the computer still knows its name. Nil when any will do and there is none
    var podIs: String? { pods?.first { $0.on }?.name ?? pod.flatMap { $0.isEmpty ? nil : $0 } }
    var podName: String { podIs ?? "HomePod" }
    /// Nothing is playing that anyone could hear
    var silent: Bool { source.isEmpty && hasPlayer && media?.playing != true && level < 0.001 }
}

/// The disc and the two lines under it
struct Status: View {
    let state: HostState, space: Namespace.ID, stage: Stage
    @Environment(Remote.self) private var remote
    @Environment(SyncDisc.self) private var disc
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 0) {
            SyncDiscView(disc, size: stage.disc).travels(in: space, still)
            ZStack { Sentence(text: title).style(Osc.Style.title).swaps(title) }.padding(.top, stage.small ? Osc.Space.s16 : Osc.Space.s32).accessibilityAddTraits(.isHeader).accessibilityIdentifier("status")
            ZStack(alignment: .top) {
                Text(verbatim: " \n ").style(Osc.Style.note).hidden() // room for two lines, or everything below would move with every other sentence
                VStack(spacing: 0) {
                    ZStack { Sentence(text: note, digits: remote.mood == .inSync).style(Osc.Style.note, Osc.Paint.inkSoft).swaps(note.filter { !$0.isNumber }) }
                    if remote.demo != nil { Text("A demo, nothing here makes a sound").style(Osc.Style.note, Osc.Paint.inkSoft) }
                }
            }
            .padding(.top, Osc.Space.s4).accessibilityElement(children: .combine).accessibilityIdentifier("status-note")
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }

    private var title: String {
        if remote.stale { return remote.returning ? String(localized: "Connecting to “\(remote.name)”") : String(localized: "Connection lost, getting it back") }
        if remote.mood == .apart, !remote.hiccup, let title = state.outputTitle {
            return state.phase == .connecting && !state.noPrimary ? String(localized: "Connecting…") : title
        }
        switch remote.mood {
        case .off: return String(localized: "Off")
        case .apart: return remote.hiccup ? state.hiccupWords.title : remote.unmeasured ? String(localized: "Playing") : String(localized: "Getting in step")
        case .inSync:
            if state.receivers?.contains(where: \.on) == true {
                return remote.muted ? String(localized: "Muted") : String(localized: "Playing")
            }
            return !disc.inSync ? String(localized: "Getting in step") : remote.muted ? String(localized: "Both are muted") : String(localized: "Two speakers, in sync")
        case .failed: return state.troubleWords.title
        }
    }
    private var note: String {
        if remote.stale { return " " }
        if remote.targetsPending { return String(localized: "Waiting for the computer to confirm") }
        if remote.checkTargets { return String(localized: "Check the selected speakers before starting") }
        if remote.preparingBroadcast, !remote.broadcastPreview.isEmpty { return String(localized: "Speakers ready for this device") }
        if let a = remote.aside, remote.mood != .failed { return a }
        if remote.mood == .off, state.targets != nil { return state.outputTitle ?? String(localized: "Choose where to play") }
        if remote.mood == .apart, state.targets?.both == false, !remote.hiccup {
            if state.noPrimary && state.receivers?.contains(where: \.on) != true { return String(localized: "Choose where to play") }
            return remote.muted ? String(localized: "Muted") : state.phase == .connecting ? String(localized: "Takes a few seconds") : " "
        }
        switch remote.mood {
        case .off: return String(localized: "Only the computer’s speakers play")
        case .inSync:
            if state.calibration == "running" { return readable(state.message) ?? String(localized: "The computer is listening, keep the room quiet") }
            if remote.muted { return String(localized: "Turn the computer up to hear it") }
            if state.silent { return String(localized: "Play something to hear it") }
            if state.receivers?.contains(where: \.on) == true { return " " }
            let e = abs(state.err ?? 0); return !disc.inSync ? " " : e < 0.05 ? String(localized: "Less than 0.1 ms apart") : String(localized: "\(String(format: "%.1f", e)) ms apart")
        case .apart: return remote.hiccup ? state.hiccupWords.detail : remote.unmeasured ? String(localized: "Update ZoscSync on that computer to see if both are in sync") : remote.slow ? String(localized: "Slower than usual, hold on") : String(localized: "Takes a few seconds")
        case .failed: return state.troubleWords.detail
        }
    }
}

/// The music player on the computer, on one line
struct Player: View {
    let media: HostState.Media?
    @Environment(Remote.self) private var remote
    @Environment(SyncDisc.self) private var disc
    @Environment(\.dynamicTypeSize) private var type
    @State private var way = 1
    private var playing: Bool { media?.playing ?? false }
    private var size: CGFloat { type.isAccessibilitySize ? Osc.Size.hit * 0.75 : Osc.Size.iconSong }

    var body: some View {
        let big = type.isAccessibilitySize, line = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: Osc.Space.s8)) : AnyLayout(HStackLayout(spacing: Osc.Space.s8))
        line {
            let title = media.map { $0.title.isEmpty ? $0.playing ? String(localized: "Playing") : String(localized: "Nothing is playing") : $0.title } ?? String(localized: "Nothing is playing"), artist = media?.artist ?? ""
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 0) { Text(verbatim: title).style(Osc.Style.name).lineLimit(type.isAccessibilitySize ? 3 : 1); if !artist.isEmpty { Text(verbatim: artist).style(Osc.Style.note, Osc.Paint.inkSoft).lineLimit(1) } }.swaps(title + artist, song: way)
            }
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine).accessibilityIdentifier("title")
            HStack(spacing: 0) {
                key(.previous, "Previous song", "prev")
                Button { remote.send(playing ? "pause" : "play") } label: { ZStack { Icon(.pause, size: size).opacity(playing ? 1 : 0); Icon(.play, size: size).opacity(playing ? 0 : 1) } }
                    .buttonStyle(KeyStyle()).animation(Osc.Motion.quick, value: playing).accessibilityLabel(playing ? Text("Pause") : Text("Play")).accessibilityIdentifier("play").keyboardShortcut(.space, modifiers: [])
                key(.next, "Next song", "next")
            }
            .padding(big ? .leading : .trailing, (size - Osc.Size.hit) / 2) // The drawing ends where the bars end, not the space around it
        }
    }

    private func key(_ i: Icon.Name, _ label: LocalizedStringKey, _ command: String) -> some View {
        Button { way = i == .next ? 1 : -1; disc.nudge(way); remote.send(command) } label: { Icon(i, size: size) }
            .buttonStyle(KeyStyle()).accessibilityLabel(label).accessibilityIdentifier(command).keyboardShortcut(i == .next ? .rightArrow : .leftArrow, modifiers: .command)
    }
}

/// Something was not done, or just got done: one sentence, for a few seconds
struct Toast: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Text(verbatim: text).style(Osc.Style.body).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading).padding(.horizontal, Osc.Size.cardPad).padding(.vertical, Osc.Space.s16).frame(maxWidth: .infinity, alignment: .leading).background(Osc.Paint.card).clipShape(.rect(cornerRadius: Osc.Radius.bar))
            .shadow(color: Osc.Shadow.color, radius: Osc.Shadow.radius, y: Osc.Shadow.y).allowsHitTesting(false).transition(.offset(y: still ? 0 : Osc.Space.s24).combined(with: .opacity)).accessibilityIdentifier("toast").onAppear { UIAccessibility.post(notification: .announcement, argument: text) }
    }
}
