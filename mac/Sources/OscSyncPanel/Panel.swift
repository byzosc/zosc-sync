// 菜单栏点开的面板。画法照 design/：居中的圆盘和状态，下面一条条音箱；在找、出错时整块换成圆盘居中的一屏
import OscSyncHost
import OscSyncShared
import SwiftUI

public struct Panel: View {
    @ObservedObject var m: Model
    let quit: () -> Void
    @State private var disc: SyncDisc
    public enum Page { case main, devices, settings, computer, pod, scan }
    /// Keep navigation separate from the audio model. The same speaker page
    /// can be opened from either the mixer or the settings list.
    @MainActor @Observable public final class Navigation {
        public private(set) var page: Page
        private var parent: Page = .main
        public init(_ page: Page = .main) { self.page = page }
        public func open(_ destination: Page) {
            parent = page == .settings ? .settings : .main
            page = destination
        }
        public func back() {
            switch page {
            case .computer, .pod: page = parent
            case .scan: page = .settings
            case .settings, .devices, .main: page = .main
            }
        }
    }
    @State private var navigation: Navigation
    private var page: Page { navigation.page }
    @State private var hidden: Date?
    @State private var seen = false
    @State private var panelID = UUID()
    @Environment(\.accessibilityReduceMotion) private var still
    /// disc：画样子时自己给一个，好让它一步走到站稳
    @MainActor public init(_ m: Model, page: Page = .main, disc: SyncDisc? = nil,
                           navigation: Navigation? = nil, quit: @escaping () -> Void) {
        self.m = m
        self.quit = quit
        _navigation = State(initialValue: navigation ?? Navigation(page))
        _disc = State(initialValue: disc ?? SyncDisc(max(1, m.mixerOutputs.count)))
    }

    public var body: some View {
        let transition = still ? nil : Osc.Motion.page
        VStack(spacing: Osc.Size.section) {
            if m.fresh { HelloPage(go: m.greet) } else {
                if let v = m.visitor { AskCard(v) { m.answer(v, $0) }.id(v.code).background(Osc.Paint.card, in: .rect(cornerRadius: Osc.Radius.card)) }
                if page != .main, !m.hint.isEmpty { Sentence(text: m.hint).style(Osc.Style.note, Osc.Paint.inkSoft) }
                switch page {
                case .devices: DevicesPage(m: m, back: navigation.back)
                case .settings: SettingsPage(m: m, back: navigation.back, scan: { navigation.open(.scan) },
                                             quit: quit, speaker: navigation.open)
                case .scan: ScanPage(m: m, back: navigation.back)
                case .computer, .pod: SpeakerPage(m: m, pod: page == .pod, back: navigation.back)
                case .main:
                    if m.face.whole { WholePage(m: m, disc: disc, open: navigation.open) }
                    else { MainPage(m: m, disc: disc, open: navigation.open) }
                }
            }
        }
        .padding(Osc.Size.margin).frame(width: Osc.Size.panel).background(Osc.Paint.ground)
        .coordinateSpace(name: "panel")
        .animation(transition, value: m.face.whole).animation(nil, value: page).animation(transition, value: m.visitor).animation(transition, value: m.fresh)
        .onChange(of: m.face.mood, initial: true) { _, v in disc.follow(v, atOnce: !seen) }
        .onChange(of: m.mixerOutputs.map { $0.level > 0 && m.state.mute != true }, initial: true) { _, active in
            disc.resize(max(1, active.count))
            disc.follow(m.face.mood)
            for (i, enabled) in active.enumerated() { disc.mute(i, !enabled) }
        }
        // 齐了以后圆盘跟着声音轻轻起伏：看得见的时候才去问
        .task(id: seen && m.face.mood == .lock) { while seen, m.face.mood == .lock, !Task.isCancelled { disc.level = min(1, max(0, m.loudness)); try? await Task.sleep(for: .milliseconds(80)) }; disc.level = 0 }
        // 收起来超过一分钟，再打开就从主界面开始；二维码那一页收起来就作废。打开时早就齐了的，圆盘直接站好，不再演一遍
        .background { Watching { on in
            m.panel(panelID, visible: on)
            seen = on
            if on {
                if let h = hidden, Date().timeIntervalSince(h) > 60 { navigation.open(.main) }
                hidden = nil
                disc.follow(m.face.mood, atOnce: true)
            } else {
                hidden = Date()
                if page == .scan { navigation.back() }
            }
        } }
        .onDisappear { m.panel(panelID, visible: false) }
        .environment(\.locale, m.tongue == .system ? Tongue.locale : Locale(identifier: m.tongue.rawValue)).modifier(GrowsDown())
    }
}

/// 面板变高变矮时，上边钉住不动，跟着里面一起动（macOS 26 起才有）
private struct GrowsDown: ViewModifier { func body(content: Content) -> some View { if #available(macOS 26, *) { content.windowResizeAnchor(.topLeading) } else { content } } }

extension SyncDisc {
    func follow(_ m: Face.Mood, atOnce: Bool = false) {
        var lost: [Int] = []; let s: State; switch m { case .off: s = .off; case .seek: s = .seek; case .knock: s = .knock; case .drift: s = .drift; case .lock: s = .lock; case .fault(let k): s = .fault; lost = k }; atOnce ? place(s, lost) : set(s, lost)
    }
}

/// 头一次打开：在哪、接下来系统会问什么
struct HelloPage: View {
    let go: () -> Void
    @State private var disc = SyncDisc(2)
    var body: some View {
        VStack(spacing: 0) {
            StatusOrb(disc: disc).padding(.vertical, Osc.Space.s24)
            Text("ZoscSync is in the menu bar").style(Osc.Style.title).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Osc.Space.s16) {
                point(.apart, W("This is its icon, at the top of the screen. Click it to open ZoscSync"))
                point(.speaker, W("Next, macOS asks about your local network. Click Allow: that is how it finds your speakers"))
            }
            .padding(Osc.Size.cardPad).background(Osc.Paint.card, in: .rect(cornerRadius: Osc.Radius.bar)).padding(.top, Osc.Space.s24)
            Button("OK", action: go).buttonStyle(.main).keyboardShortcut(.defaultAction).padding(.top, Osc.Space.s24)
        }
        .frame(maxWidth: .infinity)
    }
    private func point(_ i: Icon.Name, _ s: String) -> some View {
        HStack(alignment: .top, spacing: Osc.Space.s12) { Icon(i).foregroundStyle(Osc.Paint.ink); Text(verbatim: s).style(Osc.Style.body).frame(maxWidth: .infinity, alignment: .leading) }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }
}

/// 音频设置和通用设置一直可见，音量条不用承担导航。
struct TopRow: View {
    @ObservedObject var m: Model
    let open: (Panel.Page) -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(showName: true)
            controls(showName: false)
        }
    }
    private func controls(showName: Bool) -> some View {
        HStack(spacing: Osc.Space.s8) {
            if !m.asSpeaker {
                Button { open(.pod) } label: {
                    HStack(spacing: Osc.Space.s8) {
                        Icon(.speaker, size: Osc.Size.iconSmall)
                        Text("Surround & calibration").style(Osc.Style.name).lineLimit(1).minimumScaleFactor(0.8)
                        Icon(.forward, size: Osc.Size.iconSmall)
                    }
                    .padding(.horizontal, Osc.Space.s12).frame(minHeight: Osc.Size.hit)
                    .background(Osc.Paint.well, in: .capsule)
                }.buttonStyle(.plain).accessibilityIdentifier("sound-settings")
            }
            Spacer(minLength: 0)
            if showName {
                Button { open(.devices) } label: {
                    HStack(spacing: Osc.Space.s4) {
                        Icon(.computer, size: Osc.Size.iconSmall)
                        Text("Devices").style(Osc.Style.name)
                    }
                    .padding(.horizontal, Osc.Space.s12).frame(minHeight: Osc.Size.hit)
                    .background(Osc.Paint.well, in: .capsule)
                }.buttonStyle(.plain).fixedSize()
                    .accessibilityIdentifier("open-devices")
            } else {
                Button { open(.devices) } label: { Icon(.computer) }
                    .buttonStyle(PanelIconStyle()).focusEffectDisabled().fixedSize().layoutPriority(1)
                    .help(Text("Devices")).accessibilityLabel(Text("Devices")).accessibilityIdentifier("open-devices")
            }
            Button { open(.settings) } label: { Icon(.settings) }
                .keyboardShortcut(",", modifiers: .command)
                .buttonStyle(PanelIconStyle()).focusEffectDisabled().fixedSize().layoutPriority(1)
                .help(Text("Settings")).accessibilityLabel(Text("Settings")).accessibilityIdentifier("open-settings")
        }
    }
}

private struct StopButton: View {
    let stop: () -> Void
    var body: some View { Button(action: stop) { SignLabel(icon: .stop, text: "Stop") }.buttonStyle(.main) }
}

/// The lighting is clipped to the moving slices. SyncDisc still owns the
/// spring, alignment and loudness, including its reduced-motion path.
private struct StatusOrb: View {
    let disc: SyncDisc
    @Environment(MenuMotion.self) private var entrance: MenuMotion?
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let size = Osc.Size.disc
        let arrival = still ? Arrival.settled : entrance?.arrival ?? .settled
        let delta = arrival.displacement(from: entrance?.origin ?? .zero)
        SyncDiscView(disc, size: size)
            .padding(.horizontal, size * 0.45)
            .padding(.vertical, Osc.Space.s8)
            .overlay { OrbLight().blendMode(.sourceAtop) }
            .compositingGroup()
            .mask {
                if arrival.fill == 1 { Color.white }
                else {
                    ZStack {
                        Color.white.opacity(0.76 - 0.36 * arrival.fill)
                        ArrivalMask(arrival: arrival).fill(.white)
                    }
                }
            }
            .shadow(color: (disc.inSync ? Osc.Paint.sync : Osc.Paint.rest).opacity(0.16), radius: 9, y: 6)
            .scaleEffect(!still && disc.inSync ? 1.03 : 1)
            .animation(still ? nil : .spring(response: 0.4, dampingFraction: 0.78), value: disc.inSync)
            .scaleEffect(x: arrival.width, y: arrival.height)
            .offset(delta)
            .opacity(arrival.reveal)
            .background {
                if let entrance { OrbAnchor(motion: entrance, disc: disc).allowsHitTesting(false) }
            }
            .accessibilityHidden(true)
    }
}

private struct StatusHeader: View {
    let face: Face, hint: String, disc: SyncDisc, muted: Bool, title: String
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        // Once aligned, leave a single line. Keep instructions and warnings
        // for mute, error and other states, including temporary volume hints.
        let aligned = face.mood == .lock && !muted
        let timing = face.apart.map { a in
            a < 0.05 ? W("Less than 0.1 ms apart") : W("\(String(format: "%.1f", a)) ms apart")
        } ?? ""
        let detail = !hint.isEmpty ? hint : aligned ? "" : face.note
        VStack(spacing: Osc.Space.s8) {
            StatusOrb(disc: disc)
            VStack(spacing: Osc.Space.s4) {
                Text(verbatim: title)
                    .accessibilityValue(Text(verbatim: timing))
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .foregroundStyle(Osc.Paint.ink)
                    .accessibilityAddTraits(.isHeader)
                    .id(title)
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 6)),
                        removal: .opacity.combined(with: .offset(y: -6))))
                if !detail.isEmpty {
                    Sentence(text: detail).style(Osc.Style.note, Osc.Paint.inkSoft)
                        .transition(.opacity)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .animation(still ? nil : Osc.Motion.move, value: title)
            .animation(still ? nil : Osc.Motion.quick, value: detail)
        }
    }
}

struct MainPage: View {
    @ObservedObject var m: Model
    let disc: SyncDisc, open: (Panel.Page) -> Void

    var body: some View {
        // 圆盘合上的那一帧，字和音箱条才跟着换成“齐了”
        let f = m.face.mood == .lock && !disc.inSync ? m.before : m.face
        VStack(spacing: Osc.Size.section) {
            TopRow(m: m, open: open)
            StatusHeader(face: f, hint: m.hint, disc: disc, muted: m.state.mute == true,
                         title: !m.asSpeaker && m.state.mute != true && !m.mixerOutputs.isEmpty &&
                            ((!m.on && f.mood == .off) || f.mood == .lock) ? m.mixerTitle : f.title)
            Bars(m: m, disc: disc, face: f, more: open)
            if let computer = m.replacementComputer {
                Button { m.selectReplacement(computer) } label: {
                    VStack(spacing: Osc.Space.s4) {
                        Text("Use the new computer")
                        Text("“\(computer.name)” has a different device ID.").style(Osc.Style.note, Osc.Paint.inkSoft)
                            .multilineTextAlignment(.center).lineLimit(2).truncationMode(.middle)
                    }
                }.buttonStyle(.bare).accessibilityIdentifier("choose-replacement")
            }
            RestoreRow(m: m)
            if m.on { StopButton(stop: m.stop) }
            else if m.needsComputerRetry {
                Button(action: m.searchComputers) {
                    Text(verbatim: m.searchingComputers ? W("Looking for your computer") : W("Search again"))
                }.buttonStyle(.quiet).disabled(!m.canSearchComputers || m.searchingComputers)
                    .accessibilityIdentifier("retry-computer")
            }
            else {
                Button(action: m.startMixer) {
                    if m.speakerShortcut != nil { Text("Send this Mac’s audio instead") }
                    else if m.targets?.both == false { Text("Start") }
                    else { Text("Play together") }
                }.buttonStyle(.main).disabled(m.targetsPending || !m.mixerOutputs.contains { $0.level > 0 })
            }
        }
    }
}

struct WholePage: View {
    @ObservedObject var m: Model
    let disc: SyncDisc, open: (Panel.Page) -> Void
    var body: some View {
        let f = m.face, second = f.first == nil || f.first == .fine ? nil : f.second ?? (m.on ? .stop : .later)
        VStack(spacing: 0) {
            TopRow(m: m, open: open).padding(.bottom, Osc.Space.s8)
            StatusOrb(disc: disc).padding(.bottom, Osc.Space.s24)
            Text(verbatim: f.title).style(Osc.Style.title).multilineTextAlignment(.center).swaps(f.title).accessibilityAddTraits(.isHeader)
            if let c = f.code { Text(verbatim: c).style(Osc.Style.code).tracking(Osc.Style.codeTracking).padding(.top, Osc.Space.s12).accessibilityLabel(Text(verbatim: c.map(String.init).joined(separator: " "))) }
            if !f.note.isEmpty || !m.hint.isEmpty { Sentence(text: m.hint.isEmpty ? f.note : m.hint).style(Osc.Style.body, Osc.Paint.inkSoft).fixedSize(horizontal: false, vertical: true).padding(.top, Osc.Space.s8) }
            if m.receiverStatus == .receiving {
                VStack(spacing: Osc.Space.s8) {
                    if let row = m.receiverLevel {
                        MixerBar(output: row, lit: 1, muted: !row.enabled, preview: nil,
                                 set: { value, _ in m.adjustReceiverVolume(value) },
                                 toggle: { m.adjustReceiverVolume(nil) })
                    }
                    Rows {
                        Toggle(isOn: Binding(get: { m.receiverBoost }, set: m.setReceiverBoost)) {
                            Row(name: W("Boost quiet audio"), note: W("Only on this Mac until playback stops"))
                        }.toggleStyle(PanelSwitchStyle()).accessibilityIdentifier("receiver-quiet-boost")
                    }
                }.padding(.top, Osc.Space.s16)
            }
            if m.targets != nil, !m.asSpeaker {
                Bars(m: m, disc: disc, face: f, more: open).padding(.top, Osc.Space.s16)
                RestoreRow(m: m)
            }
            VStack(spacing: Osc.Space.s4) {
                // 一个主要的，最多再加一个只有字的
                if m.asSpeaker { Button("Leave as speaker", action: m.stop).buttonStyle(.main) }
                else if let a = f.first { Button(a.label) { act(a) }.buttonStyle(.main) } else { StopButton(stop: m.stop) }
                if let a = second, a != f.first { Button(a.label) { act(a) }.buttonStyle(.bare) }
            }.padding(.top, Osc.Space.s32)
        }
        .frame(maxWidth: .infinity)
    }
    private func act(_ a: Face.Act) { if case .pick(let pod) = a { open(pod ? .pod : .computer) } else { m.act(a) } }
}
