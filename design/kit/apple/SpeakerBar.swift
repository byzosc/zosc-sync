import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// One speaker, as its bar shows it
struct Speaker: Identifiable {
    enum Mood: Equatable {
        case fine
        /// Still being connected. Under its name stands that it is getting in step, unless something else is said
        case busy(String? = nil)
        /// What to say about it. A tap tries again, or opens more about it, where another one can be chosen
        case failed(String, opens: Bool = false)
    }
    let id: String, name: String
    /// Nil when it plays but can't be made louder or quieter from here
    var volume: Double?, muted = false, mood = Mood.fine
    /// Something to know about it, in small letters under its name
    var note: String?
    /// Stops here until the finger is lifted and pulls again, so that a slip doesn't make it very loud
    var limit: Double?
    struct Route {
        let id: String, selected: Bool, enabled: Bool
        let toggle: () -> Void
    }
    var route: Route? = nil
    let set: (Int) -> Void
    /// More about this speaker, or another try when it failed
    let tap: () -> Void

    var failed: String? { if case .failed(let why, _) = mood { return why }; return nil }
    /// A tap on its name leads somewhere, and an arrow says so
    var opens: Bool { if case .failed(_, let opens) = mood { return opens }; return true }
    var ready: Bool { if case .busy = mood { return false }; return volume != nil }
    /// Goes along when another one is moved
    var joins: Bool { volume != nil && !muted && mood == .fine }
    /// How far a finger may take it right now
    var top: Double { if let limit, (volume ?? 0) < limit - 0.5 { return limit }; return 100 }
}

/// All the speakers, the computer's own on top, each in the place of its slice of the disc. On the seam between two of them, under their numbers, sits a clasp:
/// when it is closed they lie against each other and move together, always by the same amount.
struct SpeakerBars: View {
    let speakers: [Speaker], disc: SyncDisc
    @Binding var linked: Bool
    @State private var grip = Grip()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        // Linking is a volume preference, independent of a timing measurement.
        let calm = disc.state == .off || disc.inSync
        let last = speakers.lastIndex(where: \.joins) ?? -1
        VStack(spacing: Osc.Size.barGap) {
            ForEach(Array(speakers.enumerated()), id: \.element.id) { i, s in
                HStack(spacing: Osc.Space.s4) {
                    if let route = s.route {
                        Button(action: route.toggle) {
                            Icon(route.selected ? .sound : .plus)
                                .foregroundStyle(route.selected ? Osc.Paint.ink : Osc.Paint.inkSoft)
                                .frame(width: Osc.Size.hit, height: Osc.Size.hit).contentShape(Rectangle())
                        }
                        .buttonStyle(RowStyle()).disabled(!route.enabled)
                        .accessibilityLabel(Text(verbatim: s.name)).accessibilityIdentifier(route.id)
                        .accessibilityAddTraits(route.selected ? .isSelected : [])
                    }
                    SpeakerBar(speaker: s, all: linked ? speakers : [s], disc: disc, slice: i, grip: grip, above: closed(i - 1, calm), below: closed(i, calm))
                        .overlay(alignment: .bottomTrailing) {
                            ZStack { if s.joins, i < last { Clasp(closed: $linked).transition(.opacity.animation(Osc.Motion.color)) } }
                                .alignmentGuide(.bottom) { $0[VerticalAlignment.center] - Osc.Size.barGap / 2 }
                        }
                    if s.opens {
                        Button(action: s.tap) {
                            Icon(.down, size: Osc.Size.iconSmall).frame(width: Osc.Size.hit, height: Osc.Size.hit).contentShape(Rectangle())
                        }
                        .buttonStyle(RowStyle()).accessibilityLabel(Text("More")).accessibilityHint(Text(verbatim: s.name))
                        .accessibilityIdentifier("more-\(s.id)")
                    }
                }
                .zIndex(Double(speakers.count - i))
            }
        }
        .animation(still ? nil : Osc.Motion.shift, value: linked).animation(still ? nil : Osc.Motion.shift, value: calm)
        .onChange(of: linked) { grip.forget() }
        .sensoryFeedback(.impact(weight: .medium), trigger: grip.stuck) { _, now in now }
    }

    /// Whether the seam under bar i is closed
    private func closed(_ i: Int, _ calm: Bool) -> Bool { linked && calm && speakers.indices.contains(i) && speakers.indices.contains(i + 1) && speakers[i].joins && speakers[i + 1].joins }
}

/// Holds two bars together, or lets them go
private struct Clasp: View {
    @Binding var closed: Bool
    var body: some View {
        Button { closed.toggle() } label: { Mark(closed: closed) }.buttonStyle(Look(closed: closed))
            .padding(.trailing, Osc.Size.cardPad - 6 - (Osc.Size.hit - Osc.Size.clasp) / 2) // its middle is under the middle of the number
            .accessibilityRepresentation { Toggle(isOn: $closed) { Text("Link volumes") }.accessibilityIdentifier("link") }
    }

    private struct Look: ButtonStyle {
        let closed: Bool
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration c: Configuration) -> some View {
            let ink = closed ? Osc.Paint.onInk : Osc.Paint.ink
            c.label.foregroundStyle(ink).frame(width: Osc.Size.clasp, height: Osc.Size.clasp).background(closed ? Osc.Paint.ink : Osc.Paint.well).overlay { Pressed(on: c.isPressed, color: ink) }.clipShape(.circle)
                .background { Circle().fill(Osc.Paint.card).padding(-Osc.Stroke.icon) }.animation(Osc.Motion.color, value: closed)
                .frame(width: Osc.Size.hit, height: Osc.Size.hit).contentShape(.circle).opacity(enabled ? 1 : Osc.Alpha.disabled)
        }
    }

    /// The icon `unlink` becomes `link`: its halves come closer, and the bar between them grows
    private struct Mark: View {
        let closed: Bool
        @Environment(\.accessibilityReduceMotion) private var still
        private let unit = Osc.Size.icon / 24
        var body: some View {
            ZStack { half(.top); half(.bottom); Rectangle().frame(width: Osc.Stroke.icon * unit, height: closed ? 8.4 * unit : 0) }.frame(width: Osc.Size.icon, height: Osc.Size.icon).animation(still ? nil : Osc.Motion.shift, value: closed)
        }
        private func half(_ e: VerticalAlignment) -> some View {
            Icon(.unlink).mask(alignment: .init(horizontal: .center, vertical: e)) { Rectangle().frame(height: Osc.Size.icon / 2) }.offset(y: (closed ? 1.2 : 0) * (e == .top ? unit : -unit))
        }
    }
}

/// What fingers are doing to the bars. They share it, because one finger may move all of them. Two fingers can each have a bar of their own; where both would move the same one, it follows the last to come
@MainActor @Observable final class Grip {
    private struct Pull {
        var group: Together, sent: [Int]
        let crew: [Speaker], mine: Int, start: Double
        /// It pulls on, but one of them has come to its end
        var stuck = false
    }
    /// By the bar that is pulled
    private var pulls: [String: Pull] = [:]
    /// The bars under a finger, from the moment it touches them
    private(set) var down: Set<String> = []
    /// How far each bar follows a finger that wants to go past the end
    private(set) var over: [String: CGFloat] = [:]
    /// How far below nothing the quieter ones wait, so that they come back at their old distance
    @ObservationIgnored private var waits: [String: Double] = [:]

    var stuck: Bool { pulls.values.contains { $0.stuck } }
    /// Where this one is while something moves it
    func at(_ id: String) -> Double? { want(id).map { max(0, $0) } }
    private func want(_ id: String) -> Double? { for p in pulls.values { if let k = p.crew.firstIndex(where: { $0.id == id }) { return p.group.want[k] } }; return nil }

    func touch(_ id: String, _ on: Bool) { if on { down.insert(id) } else { down.remove(id) } }
    func take(_ s: Speaker, with all: [Speaker]) {
        guard s.ready, s.failed == nil else { return }
        let crew = all.filter { $0.id == s.id || s.joins && $0.joins }, mine = crew.firstIndex { $0.id == s.id } ?? 0
        var group: Together
        if let active = pulls.values.first(where: { $0.crew.map(\.id) == crew.map(\.id) }) {
            // A handoff is still the same pull. Recomputing the stops at 40 would let the next finger go straight past it.
            group = active.group
        } else {
            // One that somebody else has turned up in the meantime no longer waits
            let from = crew.map { c -> Double in if let w = want(c.id) { return w }; let v = c.volume ?? 0; return v < 0.5 ? waits[c.id] ?? v : v }
            group = Together(from, tops: crew.map(\.top))
        }
        for (id, p) in pulls where p.crew.contains(where: { c in crew.contains { $0.id == c.id } }) { drop(id) }
        group.grab(mine)
        pulls[s.id] = Pull(group: group, sent: group.shown, crew: crew, mine: mine, start: group.want[mine])
    }
    /// So many out of a hundred from where it was taken, on a bar this wide
    func move(_ id: String, _ by: Double, _ width: CGFloat) {
        guard var p = pulls[id] else { return }; let now = p.group.move(p.mine, to: p.start + by), past = min(100, p.start + by) - p.group.want[p.mine]; p.stuck = past > 0.01
        let far = p.stuck ? Osc.Feel.overPull * (1 - exp(-past / 100 * width / (Osc.Feel.overPull * 4))) : 0
        for (k, c) in p.crew.enumerated() { if now[k] != p.sent[k] { c.set(now[k]) }; if over[c.id, default: 0] != far { over[c.id] = far } }
        p.sent = now; pulls[id] = p
    }
    func drop(_ id: String) {
        guard let p = pulls.removeValue(forKey: id) else { return }; for (k, c) in p.crew.enumerated() { waits[c.id] = p.group.want[k] < 0 ? p.group.want[k] : nil }
        withAnimation(Osc.Motion.touch) { for c in p.crew { over[c.id] = nil } }
    }
    func forget() { waits = [:] }
    /// Tap the track at an absolute volume. Use the same limits and offsets as a drag.
    func jump(_ speaker: Speaker, with all: [Speaker], x: CGFloat, width: CGFloat) {
        guard width > 1, x.isFinite, width.isFinite, speaker.ready, speaker.failed == nil,
              let level = speaker.volume, all.contains(where: { $0.id == speaker.id }) else { return }
        take(speaker, with: all)
        move(speaker.id, Double(min(1, max(0, x / width))) * 100 - level, width)
        drop(speaker.id)
    }
}

/// The whole track sets volume. The separate arrow opens the speaker details.
private struct SpeakerBar: View {
    let speaker: Speaker
    /// Those that move when it is moved
    let all: [Speaker]
    /// Its color and its place follow this slice of the disc
    let disc: SyncDisc, slice: Int, grip: Grip
    /// The seams that are closed
    let above: Bool, below: Bool

    @Environment(\.isEnabled) private var enabled
    @State private var width: CGFloat = 1
    @State private var words = CGSize.zero

    private var held: Double? { grip.at(speaker.id) }
    private var shown: Double { held ?? speaker.volume ?? 0 }
    private var edgeAt: CGFloat { max(Osc.Size.edge, width * shown / 100) }
    private var down: Bool { grip.down.contains(speaker.id) }
    /// Into a closed seam only the background grows, all but a hair. The words stay where they are
    private var up: CGFloat { above ? (Osc.Size.barGap - Osc.Stroke.hair) / 2 : 0 }
    private var out: CGFloat { below ? (Osc.Size.barGap - Osc.Stroke.hair) / 2 : 0 }

    var body: some View {
        HStack(spacing: Osc.Space.s12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: speaker.name).style(Osc.Style.name).lineLimit(1).truncationMode(.middle)
                if let why = speaker.failed { Text(verbatim: why).style(Osc.Style.note, Osc.Paint.alert).lineLimit(2) } else if case .busy(let doing) = speaker.mood { (doing.map { Text(verbatim: $0) } ?? Text("Getting in step…")).style(Osc.Style.note, Osc.Paint.inkSoft).lineLimit(1) } else if let note = speaker.note { Text(verbatim: note).style(Osc.Style.note, Osc.Paint.inkSoft).lineLimit(2) }
            }
            .background { GeometryReader { g in Color.clear.onAppear { words = g.size }.onChange(of: g.size) { _, n in words = n } } }
            Spacer(minLength: 0)
            if !speaker.opens { Icon(.retry) } else if speaker.ready, speaker.failed == nil {
                HStack(spacing: Osc.Space.s8) {
                    Icon(speaker.muted ? .mute : .sound, size: Osc.Size.iconVolume).foregroundStyle(speaker.muted ? Osc.Paint.ink : Osc.Paint.inkSoft)
                    // Room for two digits, so that the icon stays where it is
                    Text(verbatim: "\(Int(shown.rounded()))").background(alignment: .trailing) { Text(verbatim: "00").fixedSize().hidden() }.frame(minWidth: Osc.Size.icon, alignment: .trailing).style(Osc.Style.readout, speaker.muted ? Osc.Paint.inkSoft : Osc.Paint.ink)
                }
            }
        }
        .padding(.horizontal, Osc.Size.cardPad).padding(.vertical, Osc.Space.s8).frame(maxWidth: .infinity, minHeight: Osc.Size.bar)
        .background { ZStack(alignment: .leading) { Osc.Paint.card; if speaker.ready { level }; Pressed(on: down && speaker.failed != nil) }.clipShape(shape).padding(.top, -up).padding(.bottom, -out) }
        .background { GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } } }
        .overlay { SidewaysPan(down: { grip.touch(speaker.id, $0) }, began: { grip.take(speaker, with: all) }, moved: { grip.move(speaker.id, $0 / width * 100, width) }, ended: { grip.drop(speaker.id) }, tapped: touched) }
        .accessibilityRepresentation {
            Slider(value: Binding { shown } set: { v in let was = shown; grip.take(speaker, with: all); grip.move(speaker.id, v - was, width); grip.drop(speaker.id) }, in: 0...100, step: 5) { Text(verbatim: speaker.name) }
                .accessibilityValue(speaker.muted ? Text("Muted") : Text(verbatim: "\(Int(shown.rounded()))")).accessibilityIdentifier(speaker.id).accessibilityAction(named: speaker.opens ? Text("More") : Text("Try again")) { speaker.tap() }
        }
        // Keep the accessibility frame and the track together while the disc moves.
        .offset(x: grip.over[speaker.id] ?? 0).modifier(Pushed(disc: disc, slice: slice)).opacity(enabled ? 1 : Osc.Alpha.disabled).animation(Osc.Motion.quick, value: enabled)
    }

    private var shape: UnevenRoundedRectangle {
        let a = above ? Osc.Space.s4 : Osc.Radius.bar, b = below ? Osc.Space.s4 : Osc.Radius.bar
        return .init(cornerRadii: .init(topLeading: a, bottomLeading: b, bottomTrailing: b, topTrailing: a), style: .continuous)
    }
    /// The edge runs behind the name: leave out the part that would cross the letters
    private var behind: Bool { edgeAt > Osc.Size.cardPad - Osc.Space.s4 && edgeAt - Osc.Size.edge < Osc.Size.cardPad + words.width + Osc.Space.s4 }
    private var level: some View {
        let bad = speaker.failed != nil, wide = down || held != nil || speaker.joins && grip.down.contains { id in all.contains { $0.id == id && $0.joins } }
        let edge = !enabled ? AnyView(Color.clear) : bad ? AnyView(Osc.Paint.alert) : speaker.muted ? AnyView(Osc.Paint.inkFaint) : AnyView(Lit(disc: disc, slice: slice, apart: Osc.Paint.ink, sync: Osc.Paint.sync))
        return ZStack(alignment: .leading) {
            Group { if bad { Osc.Paint.alertFill } else { Lit(disc: disc, slice: slice, apart: Osc.Paint.fill, sync: Osc.Paint.syncFill) } }
                .overlay(alignment: .trailing) { VStack(spacing: 0) { edge.frame(height: up); edge; if behind { Color.clear.frame(height: words.height + 2) }; edge; edge.frame(height: out) }.frame(width: wide ? Osc.Size.edge * 2 : Osc.Size.edge).animation(wide ? Osc.Motion.press : Osc.Motion.quick, value: wide) }
                .frame(width: edgeAt).animation(held == nil ? Osc.Motion.quick : nil, value: shown)
            // Next to the edge the marks would look like a mistake
            if let limit = speaker.limit { VStack { mark; Spacer(minLength: 0); mark }.offset(x: width * limit / 100).opacity(abs(width * limit / 100 - edgeAt) < Osc.Space.s4 ? 0 : 1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).animation(Osc.Motion.quick, value: speaker.mood).environment(\.layoutDirection, .leftToRight)
    }
    private var mark: some View { Osc.Paint.inkFaint.frame(width: Osc.Stroke.hair, height: Osc.Size.tick) }

    private func touched(_ x: CGFloat) {
        guard enabled else { return }
        if speaker.failed != nil || speaker.volume == nil { return speaker.tap() }
        grip.jump(speaker, with: all, x: x, width: width)
    }
}

/// Moves sideways with a slice of the disc. A view of its own, so that nothing else is worked out again for every frame
private struct Pushed: ViewModifier {
    let disc: SyncDisc, slice: Int
    func body(content: Content) -> some View { content.offset(x: disc.row(slice)) }
}
/// One color while the speakers are apart, another once they are in sync, in the same frame as the disc
private struct Lit: View {
    let disc: SyncDisc, slice: Int, apart: Color, sync: Color
    var body: some View { apart.overlay(sync.opacity(disc.lit(slice))) }
}

/// Milliseconds rather than loudness: fills from where the automatic alignment put it to either side, and says how far away that is
struct FineBar: View {
    let value: Double, base: Double
    let set: (Int) -> Void
    /// This far to each side
    private let reach = 100.0
    @Environment(\.isEnabled) private var enabled
    @State private var held: Double?
    @State private var start = 0.0
    @State private var down = false
    @State private var width: CGFloat = 1

    var body: some View {
        let now = held ?? value, off = now - base, sign = off.rounded() > 0 ? "+" : "", half = width / 2, x = half * max(-reach, min(reach, off)) / reach
        HStack(spacing: Osc.Space.s12) {
            Text("Delay").style(Osc.Style.name); Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: Osc.Space.s4) { Text(verbatim: sign + "\(Int(off.rounded()))").style(Osc.Style.readout); Text("ms").style(Osc.Style.note, Osc.Paint.inkSoft) }
        }
        .padding(.horizontal, Osc.Size.cardPad).frame(maxWidth: .infinity, minHeight: Osc.Size.bar)
        .background(alignment: .leading) {
            ZStack(alignment: .leading) {
                Osc.Paint.fill.frame(width: abs(x)).offset(x: min(half, half + x))
                Osc.Paint.ink.frame(width: down ? Osc.Size.edge * 2 : Osc.Size.edge).offset(x: half + x - Osc.Size.edge / 2).animation(down ? Osc.Motion.press : Osc.Motion.quick, value: down)
            }
            .animation(held == nil ? Osc.Motion.quick : nil, value: value).environment(\.layoutDirection, .leftToRight)
        }
        .overlay { VStack { mark; Spacer(minLength: 0); mark } } // automatic
        .background(Osc.Paint.card)
        .background { GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } } }
        .clipShape(.rect(cornerRadius: Osc.Radius.bar))
        .overlay { SidewaysPan(down: { down = $0 }, began: { start = value; held = value }, moved: { move($0) }, ended: { held = nil }, tapped: { _ in }) }
        .opacity(enabled ? 1 : Osc.Alpha.disabled)
        .accessibilityRepresentation { Slider(value: Binding { now } set: { set(Int($0.rounded())) }, in: max(-200, base - reach)...min(1500, base + reach), step: 2) { Text("Delay") }.accessibilityValue(Text(verbatim: sign + "\(Int(off.rounded())) ") + Text("ms")).accessibilityIdentifier("offset") }
    }

    private var mark: some View { Osc.Paint.inkFaint.frame(width: Osc.Stroke.hair, height: Osc.Size.tick) }

    private func move(_ dx: CGFloat) {
        // It may have been set further away than this bar reaches: then it stays there until it is pulled back
        let far = max(reach, abs(start - base)), v = max(-200, min(1500, max(base - far, min(base + far, start + dx / width * 2 * reach)))), old = Int((held ?? v).rounded()); held = v
        if Int(v.rounded()) != old { set(Int(v.rounded())) }
    }
}

#if os(iOS)
/// Follows a finger that moves sideways and leaves up and down to the page that scrolls
private struct SidewaysPan: UIViewRepresentable {
    let down: (Bool) -> Void, began: () -> Void, moved: (CGFloat) -> Void, ended: () -> Void, tapped: (CGFloat) -> Void

    func makeUIView(context: Context) -> Pad {
        let v = Pad(), pan = UIPanGestureRecognizer(target: v, action: #selector(Pad.panned)), tap = UITapGestureRecognizer(target: v, action: #selector(Pad.touched(_:))); pan.maximumNumberOfTouches = 1; pan.delegate = v; pan.cancelsTouchesInView = false; tap.cancelsTouchesInView = false
        tap.delegate = v
        v.addGestureRecognizer(pan); v.addGestureRecognizer(tap); v.backgroundColor = .clear; return v
    }
    func updateUIView(_ v: Pad, context: Context) { v.act = self; v.isUserInteractionEnabled = context.environment.isEnabled }

    final class Pad: UIView, UIGestureRecognizerDelegate {
        var act: SidewaysPan?
        // A bar can move several points between touch-down and recognition.
        // Keep the position that was under the finger when the tap began.
        private var tapX: CGFloat?
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if g is UITapGestureRecognizer { tapX = touch.location(in: self).x }
            return true
        }
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { guard let p = g as? UIPanGestureRecognizer else { return true }; let v = p.velocity(in: self); return abs(v.x) > abs(v.y) }
        override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesBegan(t, with: e); act?.down(true) }
        override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesEnded(t, with: e); act?.down(false) }
        override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesCancelled(t, with: e); act?.down(false) }
        @objc func touched(_ g: UITapGestureRecognizer) {
            act?.tapped(tapX ?? g.location(in: self).x)
            tapX = nil
        }
        @objc func panned(_ p: UIPanGestureRecognizer) {
            switch p.state {
            case .began: p.setTranslation(.zero, in: self); act?.began()
            case .changed: act?.moved(p.translation(in: self).x)
            case .ended, .cancelled, .failed: act?.ended()
            default: break
            }
        }
    }
}
#else
/// The same with a mouse or trackpad: drag sideways, scroll, the arrow keys, two at a time, or page up and down, ten at a time. A click changes nothing
private struct SidewaysPan: NSViewRepresentable {
    let down: (Bool) -> Void, began: () -> Void, moved: (CGFloat) -> Void, ended: () -> Void, tapped: (CGFloat) -> Void

    func makeNSView(context: Context) -> Pad { Pad() }
    func updateNSView(_ v: Pad, context: Context) { v.act = self; v.on = context.environment.isEnabled; v.window?.invalidateCursorRects(for: v) }

    final class Pad: NSView {
        var act: SidewaysPan?, on = true
        private var from: CGFloat?, dragging = false, scrolled: CGFloat = 0, scrolling = false
        /// Notches and keys that follow each other quickly count as one pull, so that they stop at the limit like a finger does. After a short rest the next one goes past it
        private var gone: CGFloat = 0, last = 0, rest: DispatchWorkItem?

        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = Osc.Radius.bar; focusRingType = .none }
        required init?(coder: NSCoder) { nil }

        override func hitTest(_ p: NSPoint) -> NSView? { on ? super.hitTest(p) : nil }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { if on { addCursorRect(bounds, cursor: .resizeLeftRight) } }

        override func mouseDown(with e: NSEvent) { settle(); from = e.locationInWindow.x; dragging = false; act?.down(true) }
        override func mouseDragged(with e: NSEvent) {
            guard let from else { return }; let dx = e.locationInWindow.x - from
            if !dragging { if abs(dx) < Osc.Feel.dragSlop / 2 { return }; dragging = true; act?.began() }; act?.moved(dx)
        }
        override func mouseUp(with e: NSEvent) { guard from != nil else { return }; from = nil; act?.down(false); if dragging { dragging = false; act?.ended() } else { act?.tapped(convert(e.locationInWindow, from: nil).x) } }

        /// By so many out of a hundred. The other way starts anew, or it would first have to undo what went past the end
        private func step(_ by: Int) {
            if by * last < 0 { settle() }; last = by
            if rest == nil { gone = 0; act?.began() } else { rest?.cancel() }
            gone += CGFloat(by) / 100 * bounds.width; act?.moved(gone)
            let w = DispatchWorkItem { [weak self] in self?.settle() }; rest = w; DispatchQueue.main.asyncAfter(deadline: .now() + Osc.Wait.rest, execute: w)
        }
        private func settle() { if rest != nil { rest?.cancel(); rest = nil; act?.ended() } }

        /// Right and up are louder, whichever way the system is told to scroll
        override func scrollWheel(with e: NSEvent) {
            let turned = e.isDirectionInvertedFromDevice, x = turned ? e.scrollingDeltaX : -e.scrollingDeltaX, y = turned ? -e.scrollingDeltaY : e.scrollingDeltaY, d = abs(x) > abs(y) ? x : y
            guard e.hasPreciseScrollingDeltas else { if d != 0 { step(d > 0 ? Osc.Feel.step : -Osc.Feel.step) }; return }
            if e.phase == .began { settle(); scrolled = 0; scrolling = true; act?.began() }; guard scrolling, e.momentumPhase == [] else { return } // fingers off means stop, it doesn't roll on
            scrolled += d; act?.moved(scrolled); if e.phase == .ended || e.phase == .cancelled { scrolling = false; act?.ended() }
        }

        override var acceptsFirstResponder: Bool { on && NSApp.isFullKeyboardAccessEnabled }
        override func becomeFirstResponder() -> Bool { ring(true); return true }
        override func resignFirstResponder() -> Bool { ring(false); return true }
        private func ring(_ on: Bool) { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor(Osc.Paint.ink).cgColor }; layer?.borderWidth = on ? Osc.Stroke.focus : 0 }
        override func keyDown(with e: NSEvent) {
            switch e.specialKey { case .rightArrow?, .upArrow?: step(Osc.Feel.step); case .leftArrow?, .downArrow?: step(-Osc.Feel.step); case .pageUp?: step(Osc.Feel.leap); case .pageDown?: step(-Osc.Feel.leap); default: super.keyDown(with: e) }
        }
    }
}
#endif
