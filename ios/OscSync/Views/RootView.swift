import SwiftUI

struct RootView: View {
    @Environment(Remote.self) private var remote
    @Environment(\.dynamicTypeSize) private var type
    @State private var settings = false
    @State private var typing = false
    /// One disc for the whole app. It moves from page to page and never starts over.
    @State private var disc = SyncDisc()
    @State private var locks = 0
    @Namespace private var space

    var body: some View {
        NavigationStack {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Osc.Paint.ground.ignoresSafeArea())
                .navigationTitle(remote.page == .remote ? remote.name : "").navigationBarTitleDisplayMode(.inline).toolbarBackground(.hidden, for: .navigationBar)
                .toolbar { bar }
        }
        .environment(disc).animation(Osc.Motion.page, value: remote.page)
        .onAppear { disc.onLock = { locks += 1 } }
        .onChange(of: remote.disc, initial: true) { _, d in disc.set(d.state, d.lost) }
        .onChange(of: remote.level) { _, l in disc.level = l }
        .onChange(of: discRows, initial: true) { _, quiet in
            disc.resize(quiet.count)
            for (i, muted) in quiet.enumerated() { disc.mute(i, muted) }
        }
        .sensoryFeedback(.impact(flexibility: .rigid), trigger: locks)
        .sheet(isPresented: $settings) { SettingsPage() }
        .sheet(isPresented: $typing) { AddressPage() }
        .tint(Osc.Paint.ink).id(type) // The type styles are worked out once per size
        #if DEBUG
        .onAppear { settings = Scenes.sheet == "settings"; typing = Scenes.sheet == "address" }
        #endif
    }

    private var discRows: [Bool] {
        guard remote.page == .remote, let s = remote.state else { return [false, false] }
        return [remote.muted || s.targets?.speaker == false, remote.muted || s.targets?.pod == false]
            + (remote.mixerReceivers ?? []).map { remote.muted || !$0.on }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if remote.page != .remote { NameMark(height: Measure.nameMark) } else if remote.demo != nil { Text(verbatim: remote.name).style(Osc.Style.name) } else {
                Menu { ComputerMenu(typing: $typing) } label: {
                    HStack(spacing: Osc.Space.s4) { Text(verbatim: remote.name).style(Osc.Style.name).lineLimit(1); Icon(.down, size: Osc.Size.iconSmall).foregroundStyle(Osc.Paint.inkFaint) }
                }
                .accessibilityLabel(Text(verbatim: remote.name)).accessibilityHint(Text("Switches to another computer")).accessibilityIdentifier("computer")
            }
        }
        if remote.demo != nil { ToolbarItem(placement: .topBarLeading) { Button { withAnimation(Osc.Motion.page) { remote.leaveDemo() } } label: { Label { Text("End demo") } icon: { Icon.picture(.close) } }.accessibilityIdentifier("end-demo") }.flat() }
        // On every page: the name the computer shows with its question can be changed before it asks
        ToolbarItem(placement: .topBarTrailing) { Button { settings = true } label: { Label { Text("Settings") } icon: { Icon.picture(.settings) } }.accessibilityIdentifier("settings") }.flat()
    }

    @ViewBuilder private var page: some View {
        switch remote.page {
        case .pick: PickPage(typing: $typing).transition(.opacity)
        case .trouble(let t): TroublePage(trouble: t, space: space, typing: $typing).transition(.opacity)
        case .remote: RemotePage(space: space).transition(.opacity)
        }
    }
}

extension ToolbarContent {
    /// Without the glass that iOS 26 puts behind every button in a bar: icons have no background here until a finger is on them
    @ToolbarContentBuilder func flat() -> some ToolbarContent { if #available(iOS 26, *) { sharedBackgroundVisibility(.hidden) } else { self } }
}

/// The computers that can be seen now, and typing in one that can't
struct ComputerMenu: View {
    @Environment(Remote.self) private var remote
    @Binding var typing: Bool
    var body: some View {
        ForEach(remote.snap.hosts) { h in Button { remote.pick(h) } label: { if h.name == remote.name { Label { Text(verbatim: h.name) } icon: { Icon.picture(.check) } } else { Text(verbatim: h.name) } } }
        Button { typing = true } label: { Label { Text("Type an address") } icon: { Icon.picture(.keyboard) } }
    }
}

struct PickPage: View {
    @Environment(Remote.self) private var remote
    @Binding var typing: Bool
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Osc.Space.s24) {
                Text("Which computer are the speakers connected to?").style(Osc.Style.title).accessibilityAddTraits(.isHeader)
                if !remote.snap.hosts.isEmpty {
                    Rows { ForEach(remote.snap.hosts) { h in Button { remote.pick(h) } label: { Row(icon: h.os == "mac" ? .laptop : .computer, name: h.name) { RowMark(icon: .forward) } }.buttonStyle(RowStyle()) } }
                }
                Button("Type an address") { typing = true }.buttonStyle(.quiet)
            }
            .padding(.horizontal, Osc.Size.margin).padding(.vertical, Osc.Space.s24).frame(maxWidth: Osc.Size.panel).frame(maxWidth: .infinity)
        }
    }
}

/// How a page of this size is laid out. It is the same for every page, so nothing jumps when one becomes another
struct Stage {
    /// Two columns: an iPhone on its side, an iPad in landscape, an open iPhone Duo
    let wide: Bool
    /// The disc where there is little else on the page, and above the bars, where it gives way on a small phone
    let full: CGFloat, disc: CGFloat
    /// From the top to the disc, and from the words under it to the bars
    let top: CGFloat, gap: CGFloat
    /// Everything together is this high at least. On an iPad that is less than the page, and it stands in the middle
    let box: CGFloat
    var small: Bool { disc < Osc.Size.disc }

    init(_ size: CGSize, _ width: UserInterfaceSizeClass?, _ type: DynamicTypeSize) {
        let h = size.height, d = Osc.Size.disc, pad = width == .regular && h > d * 4.5
        wide = size.width > h && !type.isAccessibilitySize; full = pad ? d * 1.5 : d; disc = pad ? full : h < d * 4 ? d / 2 : d
        box = pad ? min(h, d * 4.75) : h; top = pad ? 0 : min(Osc.Space.s48 + Osc.Space.s32, max(Osc.Space.s16, (h - d * 4) * 0.6))
        gap = pad ? Osc.Space.s32 : h < d * 4.25 ? Osc.Space.s16 : min(Osc.Space.s48, max(Osc.Space.s24, h - d * 4.5))
    }
}

extension View {
    /// The one disc of the app travels from page to page, unless the person wants less motion
    @ViewBuilder func travels(in space: Namespace.ID, _ still: Bool) -> some View { if still { self } else { matchedGeometryEffect(id: "disc", in: space) } }
}

/// Nothing to control yet, or something is in the way: the disc, what happened, what to do, and the button that does it
struct TroublePage: View {
    let trouble: Trouble, space: Namespace.ID
    @Binding var typing: Bool
    @Environment(Remote.self) private var remote
    @Environment(SyncDisc.self) private var disc
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { g in
            let stage = Stage(g.size, width, type)
            ScrollView {
                Group {
                    if stage.wide, height == .compact {
                        HStack(spacing: Osc.Space.s48) { picture(stage).frame(maxWidth: .infinity); VStack(spacing: Osc.Space.s24) { words; sound; actions }.frame(maxWidth: .infinity) }.padding(.bottom, Osc.Space.s20).frame(maxWidth: Osc.Size.panel * 2)
                    } else {
                        VStack(spacing: 0) {
                            picture(stage).padding(.top, stage.top)
                            words.padding(.top, Osc.Space.s32)
                            Spacer(minLength: Osc.Space.s32)
                            sound.padding(.bottom, Osc.Space.s24)
                            actions
                        }
                        .padding(.bottom, Osc.Space.s20).frame(maxWidth: Osc.Size.panel, minHeight: stage.box)
                    }
                }
                .multilineTextAlignment(.center).padding(.horizontal, Osc.Size.margin).frame(maxWidth: .infinity, minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func picture(_ stage: Stage) -> some View { SyncDiscView(disc, size: stage.full).travels(in: space, still) }
    /// The sound has a connection of its own: it may still be playing there, and must be easy to stop
    @ViewBuilder private var sound: some View { if remote.sendingNow { SendRow().multilineTextAlignment(.leading) } }
    private var actions: some View { VStack(spacing: Osc.Size.barGap) { buttons }.disabled(remote.busy) }

    @ViewBuilder private var words: some View {
        let title = trouble == .searching ? remote.computer.map { String(localized: "Looking for “\($0.name)”") } ?? trouble.title : trouble.title, detail = trouble.detail
        VStack(spacing: Osc.Space.s8) {
            ZStack { Sentence(text: title).style(Osc.Style.title).swaps(title) }.accessibilityAddTraits(.isHeader).accessibilityIdentifier("trouble")
            if case .waiting(_, let code?, _) = trouble {
                Text(verbatim: code).font(Osc.Style.code).tracking(Osc.Style.codeTracking).padding(.leading, Osc.Style.codeTracking).padding(.vertical, Osc.Space.s12)
                    .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " "))).accessibilityIdentifier("code")
            }
            ZStack { Sentence(text: detail).style(Osc.Style.body, Osc.Paint.inkSoft).swaps(detail) }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch trouble {
        case .searching:
            // The one it looks for may be off for the night while another one is there
            if remote.snap.hosts.isEmpty { Button("Type an address") { typing = true }.buttonStyle(.quiet) } else { others.background(Osc.Paint.well, in: .rect(cornerRadius: Osc.Radius.bar)) }
            demo
        case .connecting: EmptyView()
        case .waiting: Button("Cancel") { remote.cancel() }.buttonStyle(.quiet)
        case .denied:
            Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.buttonStyle(.main)
            Button("Try again") { remote.retry() }.buttonStyle(.bare).accessibilityIdentifier("retry")
        case .notFound(nil):
            main("Search again")
            Button("Type an address") { typing = true }.buttonStyle(.bare)
            demo
        case .notAllowed: main("Ask again"); others
        case .ended: main("Connect again"); others
        case .offline: main("Try again")
        case .lost, .unreachable: main("Try now"); others
        case .appTooOld:
            Button("Open the App Store") { openURL(Self.store) }.buttonStyle(.main)
            Button("Try again") { remote.retry() }.buttonStyle(.bare).accessibilityIdentifier("retry")
        default: main("Try again"); others
        }
    }

    /// The number is known once the app is in the store, see store/checklist.md
    private static let store = URL(string: "itms-apps://apps.apple.com" + ((Bundle.main.object(forInfoDictionaryKey: "OSCStoreID") as? String).flatMap { $0.isEmpty ? nil : "/app/id" + $0 } ?? ""))!

    private func main(_ t: LocalizedStringKey) -> some View { Button { remote.retry() } label: { if remote.busy { BusyLabel(text: "Connecting…") } else { Text(t) } }.buttonStyle(.main).accessibilityIdentifier("retry") }
    private var others: some View { Menu { ComputerMenu(typing: $typing) } label: { Text("Use another computer").style(Osc.Style.name).frame(maxWidth: .infinity, minHeight: Osc.Size.button).contentShape(.rect) }.accessibilityIdentifier("others") }
    private var demo: some View { Button("Look around without a computer") { withAnimation(Osc.Motion.page) { remote.startDemo() } }.buttonStyle(.bare).accessibilityIdentifier("demo") }
}
