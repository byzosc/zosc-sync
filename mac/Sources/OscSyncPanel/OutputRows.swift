import OscSyncHost
import OscSyncShared
import SwiftUI

struct MixerOutput: Identifiable, Equatable {
    let id: String, name: String, gain: Int, enabled: Bool
    var level: Int { enabled ? max(0, min(100, gain)) : 0 }
}

/// Take one snapshot per gesture. Delayed volume reports must not change the
/// starting differences between the speakers while the pointer is moving.
struct MixerMove {
    let key: String
    private let initial: [String: Int]

    init(_ row: MixerOutput, rows: [MixerOutput], linked: Bool) {
        key = row.id
        var levels = [row.id: row.level]
        if linked && row.level > 0 {
            for other in rows where other.level > 0 { levels[other.id] = other.level }
        }
        initial = levels
    }

    static func percent(x: CGFloat, width: CGFloat) -> Int? {
        guard width.isFinite, width > 0, x.isFinite else { return nil }
        return Int((min(1, max(0, x / width)) * 100).rounded())
    }

    func levels(at value: Int) -> [String: Int] {
        let delta = min(100, max(0, value)) - (initial[key] ?? 0)
        return initial.mapValues { min(100, max(0, $0 + delta)) }
    }
}

struct RestoreRow: View {
    @ObservedObject var m: Model
    var body: some View {
        let rows = m.previousSpeakers
        if !rows.isEmpty {
            let details = rows.map { "\($0.name) \($0.level)%" }.joined(separator: " · ")
            Button { m.restoreSpeakers(rows) } label: {
                VStack(spacing: Osc.Space.s4) {
                    Text("Restore previous speakers")
                    Text(verbatim: details).style(Osc.Style.note, Osc.Paint.inkSoft)
                        .lineLimit(1).truncationMode(.tail)
                }
            }.buttonStyle(.bare).accessibilityIdentifier("restore-speakers").help(details)
        } else if let computer = m.speakerShortcut {
            Button { m.joinPlayingComputer(computer) } label: {
                VStack(spacing: Osc.Space.s4) {
                    Text("Use this Mac as an extra speaker")
                    Text(verbatim: computer.name).style(Osc.Style.note, Osc.Paint.inkSoft)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .buttonStyle(.quiet).accessibilityIdentifier("join-playing-computer")
            .accessibilityHint(Text(verbatim: m.receiverNote)).help(m.receiverNote)
        }
    }
}

struct Bars: View {
    @ObservedObject var m: Model
    let disc: SyncDisc, face: Face, more: (Panel.Page) -> Void
    @FocusState private var linkFocus: String?
    @State private var movement: MixerMove?
    @State private var preview: [String: Int] = [:]
    @State private var lastSend = 0.0

    private func finish() {
        movement = nil
        preview = [:]
        lastSend = 0
    }

    private func move(_ row: MixerOutput, to value: Int, ended: Bool) {
        let move = movement ?? MixerMove(row, rows: m.mixerOutputs, linked: m.linked)
        guard row.id == move.key else { finish(); return }
        if ended {
            m.adjustMixer(move, to: value, final: true)
            finish()
        } else {
            movement = move
            preview = move.levels(at: value)
            // Coalesce intermediate changes. A click sends just its final
            // position and crossing zero mid-drag never restarts a route.
            let now = ProcessInfo.processInfo.systemUptime
            if lastSend == 0 { lastSend = now }
            if now - lastSend >= 0.06 {
                m.adjustMixer(move, to: value, final: false)
                lastSend = now
            }
        }
    }

    var body: some View {
        let devices = m.mixerOutputs
        if let code = m.targetCode, !m.asSpeaker, !m.local {
            Sentence(text: W("Allow this Mac on the computer · \(code)")).style(Osc.Style.note, Osc.Paint.inkSoft)
        }
        if devices.count > 5 {
            ScrollView { rows(devices) }
                .frame(height: MixerBar.height * 5 + Osc.Size.barGap * 4)
        } else { rows(devices) }
    }

    private func rows(_ devices: [MixerOutput]) -> some View {
        VStack(spacing: Osc.Size.barGap) {
            ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                MixerBar(output: device, lit: disc.lit(index), muted: m.state.mute == true,
                         preview: preview[device.id],
                         set: { move(device, to: $0, ended: $1) }, toggle: { m.toggleMixer(device) })
                    .offset(x: disc.row(index))
                    .contextMenu {
                        if device.id == "podvol" { Button("HomePod") { more(.pod) } }
                        if device.id == "speaker" { Button("Computer speakers") { more(.computer) } }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if index + 1 < devices.count {
                            Clasp(closed: Binding(get: { m.linked }, set: { m.setLinked($0) }))
                                .help(Text("Link volumes"))
                                .focused($linkFocus, equals: device.id)
                                .focusEffectDisabled()
                                .overlay(alignment: .trailing) {
                                    if linkFocus == device.id {
                                        Circle().strokeBorder(Osc.Paint.ink, lineWidth: 1.25)
                                            .frame(width: Osc.Size.hit, height: Osc.Size.hit)
                                            .padding(.trailing, Osc.Size.cardPad - 6 - (Osc.Size.hit - Osc.Size.clasp) / 2)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .offset(y: (Osc.Size.hit + Osc.Size.barGap) / 2)
                        }
                    }
                    .zIndex(Double(devices.count - index))
            }
        }
        .disabled(inactive)
        .onChange(of: inactive) { if inactive { finish() } }
        .onChange(of: m.linked) { finish() }
        .onChange(of: m.place) { finish() }
        .onChange(of: devices.map(\.id)) { finish() }
        .onDisappear(perform: finish)
        .animation(Osc.Motion.quick, value: devices.map(\.id))
    }

    private var inactive: Bool { m.listening || m.targetsPending || (!m.local && m.on && !m.live) }

    static func title(_ item: HostState.Receiver, among items: [HostState.Receiver]) -> String {
        let title = item.name.isEmpty ? W("Additional speakers") : item.name
        let matches = items.filter { $0.name == item.name }
        guard matches.count > 1 else { return title }
        let suffix = item.id.suffix(4)
        if matches.contains(where: { $0.id != item.id && $0.id.suffix(4) == suffix }) {
            // Assign a stable ordinal within this group, even after sorting by volume.
            let rank = matches.filter { $0.id < item.id }.count + 1
            return title + " · #\(rank)"
        }
        return title + " · " + suffix
    }
}

struct MixerBar: View {
    static let height: CGFloat = 56
    let output: MixerOutput, lit: Double, muted: Bool, preview: Int?
    let set: (Int, Bool) -> Void, toggle: () -> Void
    @State private var hovering = false
    @FocusState private var adjusting: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isEnabled) private var interactive
    private var shown: Int { preview ?? output.level }
    private var quiet: Bool { muted || shown == 0 }
    private var ink: Color { quiet ? Osc.Paint.inkSoft : Osc.Paint.ink }
    private var action: Text {
        shown > 0 ? Text("Turn off this speaker") : Text("Restore this speaker’s volume")
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                Icon(quiet ? .mute : .sound, size: Osc.Size.iconVolume)
            }
            .buttonStyle(PanelIconStyle(active: shown > 0))
            .focusEffectDisabled()
            .accessibilityLabel(Text(verbatim: output.name))
            .accessibilityValue(Text(verbatim: "\(shown)%"))
            .accessibilityIdentifier("toggle-" + output.id)
            .accessibilityHint(action)
            .help(action)
            control.help(Text(verbatim: output.name))
        }
        .frame(height: Self.height)
        .background(Osc.Paint.card, in: .rect(cornerRadius: Osc.Radius.card, style: .continuous))
        .opacity(interactive ? 1 : Osc.Alpha.disabled)
    }

    private var control: some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: Osc.Space.s8) {
                Text(verbatim: output.name).style(Osc.Style.name, ink)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: "\(shown)").monospacedDigit()
                    .style(Osc.Style.readout, ink)
                    .lineLimit(1).fixedSize()
                    .frame(minWidth: 30, alignment: .trailing)
                    .layoutPriority(1)
            }
            track
        }
        .padding(.trailing, Osc.Size.cardPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .overlay {
            GeometryReader { g in
                Color.clear.contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { move in
                            guard interactive, let level = Self.level(move.location.x, g.size.width),
                                  level != preview else { return }
                            set(level, false)
                        }.onEnded { move in
                            guard interactive, let level = Self.level(move.location.x, g.size.width) else { return }
                            set(level, true)
                        })
            }
        }
        .onHover { hovering = $0 }
        .focusable(interactive)
        .focused($adjusting)
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow]) { key in
            guard interactive else { return .ignored }
            set(max(0, min(100, shown + ([.leftArrow, .downArrow].contains(key.key) ? -1 : 1))), true)
            return .handled
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { Double(shown) }, set: { set(Int($0.rounded()), true) }),
                   in: 0...100, step: 1) { Text(verbatim: output.name) }
                .accessibilityIdentifier("volume-" + output.id)
        }
        .focusEffectDisabled()
    }

    private var track: some View {
        let touched = (hovering && interactive) || preview != nil || adjusting
        return GeometryReader { g in
            let x = Self.thumb(level: shown, width: g.size.width)
            let tint = muted ? 0 : lit
            ZStack(alignment: .leading) {
                Capsule().fill(Osc.Paint.well).frame(height: 4)
                if shown > 0 {
                    Osc.Paint.inkSoft.overlay(Osc.Paint.sync.opacity(tint))
                        .frame(width: x, height: 4)
                        .clipShape(.capsule)
                        .opacity(muted ? 0.45 : 1)
                }
                Circle()
                    .fill(quiet ? Osc.Paint.card : Osc.Paint.ink)
                    .overlay { Circle().strokeBorder(ink, lineWidth: 1.3) }
                    .frame(width: 9, height: 9)
                    .scaleEffect(touched ? 1.18 : 1)
                    .overlay {
                        if adjusting {
                            Circle().strokeBorder(Osc.Paint.ink, lineWidth: 1.25)
                                .frame(width: 15, height: 15)
                        }
                    }
                    .offset(x: x - 4.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .animation(still || preview != nil ? nil : Osc.Motion.quick, value: shown)
            .animation(still ? nil : Osc.Motion.quick, value: touched)
        }
        .frame(height: 12)
        .environment(\.layoutDirection, .leftToRight)
    }

    static func thumb(level: Int, width: CGFloat) -> CGFloat {
        let inset = min(5, width / 2)
        return inset + max(0, width - 2 * inset) * CGFloat(min(100, max(0, level))) / 100
    }

    // Use the same endpoints for drawing, direct clicks and dragging.
    static func level(_ x: CGFloat, _ rowWidth: CGFloat) -> Int? {
        MixerMove.percent(x: x - 5, width: rowWidth - Osc.Size.cardPad - 10)
    }
}
