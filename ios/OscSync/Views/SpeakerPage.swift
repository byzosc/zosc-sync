import SwiftUI

/// More about one speaker: which one it is, and for the HomePod when it sounds and what it plays
struct SpeakerPage: View {
    let which: RemotePage.Open
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false
    /// Where the delay stood when this page was opened: the middle, for computers that don't say what they measured
    @State private var base: Double?

    var body: some View {
        let s = remote.state ?? HostState()
        SheetPage(title: which == .computer ? String(localized: "Computer") : s.podName) {
            // Only what is in it: closing always works
            Group { if which == .computer { computer(s) } else { pod(s) } }.disabled(remote.stale)
        }
        .presentationDetents([.medium, .large])
        .alert("Align now?", isPresented: $asking) { Button("Start") { remote.send("calibrate"); dismiss() }; Button("Cancel", role: .cancel) {} } message: { Text("The computer’s speakers and the HomePod play a few short tones while the computer’s microphone listens. A quiet room helps") }
    }

    @ViewBuilder private func computer(_ s: HostState) -> some View {
        mute(s)
        if let l = s.outputs, !l.isEmpty { Titled(title: "Which speaker") { list(l, "output") } }
    }

    /// The computer can only silence everything it plays
    @ViewBuilder private func mute(_ s: HostState) -> some View {
        if let m = s.mute { Rows { Toggle(isOn: Binding { m } set: { remote.send("mute \($0 ? 1 : 0)") }) { Row(icon: .mute, name: String(localized: "Mute"), note: s.targets == nil ? String(localized: "Both speakers at once") : String(localized: "All selected speakers")) }.toggleStyle(SwitchStyle()).accessibilityIdentifier("mute") } }
    }

    @ViewBuilder private func pod(_ s: HostState) -> some View {
        mute(s)
        if let l = s.pods { Titled(title: "Which speaker") { VStack(spacing: Osc.Size.barGap) { if !l.isEmpty { list(l, "pod") }; Button("Search again") { remote.send("scan") }.buttonStyle(.bare) } } }
        if let o = s.offset {
            let auto = s.offsetAuto ?? base ?? o
            Titled(title: "Echo", note: s.phase == .on ? String(localized: "Hear an echo? Drag until it is one sound") : String(localized: "Play something first, then you hear what you are doing")) {
                VStack(spacing: Osc.Size.barGap) {
                    FineBar(value: o, base: auto) { remote.send("offset \($0)") }
                    if s.offsetAuto != nil, abs(o - auto) >= 1 { Button("Back to automatic") { remote.send("offset \(Int(auto.rounded()))") }.buttonStyle(.bare) }
                    if s.targets?.both != false {
                        Button("Let the computer listen and align") { asking = true }.buttonStyle(.bare).disabled(remote.startBlocked)
                    }
                }
                .disabled(s.phase != .on)
            }
            .onAppear { if base == nil { base = o } }
        }
        Titled(title: "It plays", note: s.rear ? String(localized: "For a speaker behind you: voices stay in front, it plays the music around them") : String(localized: "The same sound as the computer")) {
            Choice(options: [(false, "The same"), (true, "Behind you")], value: s.rear) { remote.send("rear \($0 ? 1 : 0)") }
        }
        if let l = s.latency {
            Titled(title: "Overall delay") {
                Choice(options: [(11025, "Short"), (22050, "Normal"), (66150, "Long")], value: l) { remote.send("latency \($0)") }
            }
        }
    }

    private func list(_ l: [HostState.Item], _ command: String) -> some View {
        Rows { ForEach(l) { i in Button { if !i.on { remote.send("\(command) \(i.id)") } } label: { Row(name: i.name) { RowMark(icon: i.on ? .check : nil) } }.buttonStyle(RowStyle()).accessibilityAddTraits(i.on ? .isSelected : []) } }
    }
}

/// How every sheet starts: a title, a way out, and room to scroll
struct SheetPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Osc.Space.s8) {
                Text(verbatim: title).style(Osc.Style.title).lineLimit(2).accessibilityAddTraits(.isHeader); Spacer(minLength: 0)
                Button { dismiss() } label: { Icon(.close) }.buttonStyle(KeyStyle()).accessibilityLabel(Text("Close")).accessibilityIdentifier("close")
            }
            .padding(.leading, Osc.Size.margin).padding(.trailing, Osc.Space.s8).padding(.top, Osc.Space.s16).padding(.bottom, Osc.Space.s8)
            ScrollView { VStack(spacing: Osc.Space.s24) { content }.padding(.horizontal, Osc.Size.margin).padding(.top, Osc.Space.s8).padding(.bottom, Osc.Space.s32) }.scrollBounceBehavior(.basedOnSize)
        }
        .background(Osc.Paint.ground.ignoresSafeArea()).tint(Osc.Paint.ink).presentationCornerRadius(Osc.Radius.card)
    }
}
