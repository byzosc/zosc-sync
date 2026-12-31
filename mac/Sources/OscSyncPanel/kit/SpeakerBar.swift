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
        // Not while they are finding each other: then every bar swings on its own. It closes in the very frame in which the slices meet
        let calm = disc.state == .off || disc.inSync
        VStack(spacing: Osc.Size.barGap) {
            ForEach(Array(speakers.enumerated()), id: \.element.id) { i, s in
                SpeakerBar(speaker: s, all: linked ? speakers : [s], disc: disc, slice: i, grip: grip, above: closed(i - 1, calm), below: closed(i, calm))
                    .overlay(alignment: .bottomTrailing) {
                        ZStack { if calm, speakers.indices.contains(i + 1), !s.lost, !speakers[i + 1].lost { Clasp(closed: $linked).transition(.opacity.animation(Osc.Motion.color)) } }
                            .alignmentGuide(.bottom) { $0[VerticalAlignment.center] - Osc.Size.barGap / 2 }
                    }
                    .zIndex(Double(speakers.count - i)) // the clasp lies on the next bar too
            }
        }
        .animation(still ? nil : Osc.Motion.shift, value: linked).animation(still ? nil : Osc.Motion.shift, value: calm)
        .onChange(of: linked) { grip.forget() }
        .sensoryFeedback(.impact(weight: .medium), trigger: grip.stuck) { _, now in now }
    }

    /// Whether the seam under bar i is closed
    private func closed(_ i: Int, _ calm: Bool) -> Bool { linked && calm && speakers.indices.contains(i) && speakers.indices.contains(i + 1) && speakers[i].joins && speakers[i + 1].joins }
}
private extension Speaker { var lost: Bool { failed != nil || !ready } }

/// Holds two bars together, or lets them go
struct Clasp: View {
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

/// What a finger is doing to the bars. They share it, because one finger may move all of them
@MainActor @Observable private final class Grip {
    /// The bar under the finger, from the moment it touches it
    var down: String?
    /// Where those are that it moves, while it does
    private(set) var at: [String: Double] = [:]
    /// It pulls, but one of them has come to its end
    private(set) var stuck = false
    /// How far they follow it all the same
    private(set) var pull: CGFloat = 0
    private(set) var led: Set<String> = []
    @ObservationIgnored private var group = Together([])
    @ObservationIgnored private var crew: [Speaker] = []
    @ObservationIgnored private var mine = 0
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var sent: [Int] = []
    /// How far below nothing the quieter ones wait, so that they come back at their old distance
    @ObservationIgnored private var waits: [String: Double] = [:]

    func take(_ s: Speaker, with all: [Speaker]) {
        guard s.ready, s.failed == nil else { return }
        crew = all.filter { $0.id == s.id || s.joins && $0.joins }; mine = crew.firstIndex { $0.id == s.id } ?? 0; led = Set(crew.map(\.id))
        // One that somebody else has turned up in the meantime no longer waits
        group = Together(crew.map { let v = $0.volume ?? 0; return v < 0.5 ? waits[$0.id] ?? v : v }, tops: crew.map(\.top)); group.grab(mine); start = group.want[mine]; sent = group.shown; tell()
    }
    /// So many out of a hundred from where it was taken, on a bar this wide
    func move(_ by: Double, _ width: CGFloat) {
        guard !at.isEmpty else { return }; let now = group.move(mine, to: start + by), over = min(100, start + by) - group.want[mine]
        stuck = over > 0.01; pull = stuck ? Osc.Feel.overPull * (1 - exp(-over / 100 * width / (Osc.Feel.overPull * 4))) : 0
        for (k, s) in crew.enumerated() where now[k] != sent[k] { s.set(now[k]) }; sent = now; tell()
    }
    func drop() { for (k, s) in crew.enumerated() { waits[s.id] = group.want[k] < 0 ? group.want[k] : nil }; at = [:]; crew = []; stuck = false; withAnimation(Osc.Motion.touch) { pull = 0 } }
    func forget() { waits = [:] }
    private func tell() { at = Dictionary(zip(crew.map(\.id), group.want.map { max(0, $0) }), uniquingKeysWith: { a, _ in a }) }
}

/// The whole bar is its volume: there is no knob, a finger anywhere on it moves it sideways. A tap on the name opens more, anywhere else it only shows what to pull.
private struct SpeakerBar: View {
    let speaker: Speaker
    /// Those that move when it is moved
    let all: [Speaker]
    /// Its color and its place follow this slice of the disc
    let disc: SyncDisc, slice: Int, grip: Grip
    /// The seams that are closed
    let above: Bool, below: Bool

    @Environment(\.isEnabled) private var enabled
    @State private var hint = false
    @State private var width: CGFloat = 1
    @State private var words = CGSize.zero

    private var held: Double? { grip.at[speaker.id] }
    private var shown: Double { held ?? speaker.volume ?? 0 }
    private var edgeAt: CGFloat { max(Osc.Size.edge, width * shown / 100) }
    private var down: Bool { grip.down == speaker.id }
    /// Into a closed seam only the background grows, all but a hair. The words stay where they are
    private var up: CGFloat { above ? (Osc.Size.barGap - Osc.Stroke.hair) / 2 : 0 }
    private var out: CGFloat { below ? (Osc.Size.barGap - Osc.Stroke.hair) / 2 : 0 }

    var body: some View {
        HStack(spacing: Osc.Space.s12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Osc.Space.s4) { Text(verbatim: speaker.name).style(Osc.Style.name).lineLimit(1); if speaker.opens { Icon(.down, size: Osc.Size.iconSmall).foregroundStyle(Osc.Paint.inkFaint) } }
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
        .overlay { SidewaysPan(down: { grip.down = $0 ? speaker.id : nil }, began: { grip.take(speaker, with: all) }, moved: { grip.move($0 / width * 100, width) }, ended: { grip.drop() }, tapped: touched) }
        .offset(x: grip.led.contains(speaker.id) ? grip.pull : 0).modifier(Pushed(disc: disc, slice: slice)).opacity(enabled ? 1 : Osc.Alpha.disabled).animation(Osc.Motion.quick, value: enabled)
        .accessibilityRepresentation {
            Slider(value: Binding { shown } set: { v in let was = shown; grip.take(speaker, with: all); grip.move(v - was, width); grip.drop() }, in: 0...100, step: 5) { Text(verbatim: speaker.name) }
                .accessibilityValue(speaker.muted ? Text("Muted") : Text(verbatim: "\(Int(shown.rounded()))")).accessibilityIdentifier(speaker.id).accessibilityAction(named: speaker.opens ? Text("More") : Text("Try again")) { speaker.tap() }
        }
    }

    private var shape: UnevenRoundedRectangle {
        let a = above ? Osc.Space.s4 : Osc.Radius.bar, b = below ? Osc.Space.s4 : Osc.Radius.bar
        return .init(cornerRadii: .init(topLeading: a, bottomLeading: b, bottomTrailing: b, topTrailing: a), style: .continuous)
    }
    /// The edge runs behind the name: leave out the part that would cross the letters
    private var behind: Bool { edgeAt > Osc.Size.cardPad - Osc.Space.s4 && edgeAt - Osc.Size.edge < Osc.Size.cardPad + words.width + Osc.Space.s4 }
    private var level: some View {
        let bad = speaker.failed != nil, wide = down || hint || held != nil || grip.down.map { id in speaker.joins && all.contains { $0.id == id && $0.joins } } ?? false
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
        if speaker.failed != nil || speaker.volume == nil || x < max(Osc.Size.hit, Osc.Size.cardPad + words.width + Osc.Space.s12) { return speaker.tap() }
        hint = true; DispatchQueue.main.asyncAfter(deadline: .now() + Osc.Motion.quickTime) { hint = false }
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
        v.addGestureRecognizer(pan); v.addGestureRecognizer(tap); v.backgroundColor = .clear; return v
    }
    func updateUIView(_ v: Pad, context: Context) { v.act = self; v.isUserInteractionEnabled = context.environment.isEnabled }

    final class Pad: UIView, UIGestureRecognizerDelegate {
        var act: SidewaysPan?
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { guard let p = g as? UIPanGestureRecognizer else { return true }; let v = p.velocity(in: self); return abs(v.x) > abs(v.y) }
        override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesBegan(t, with: e); act?.down(true) }
        override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesEnded(t, with: e); act?.down(false) }
        override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { super.touchesCancelled(t, with: e); act?.down(false) }
        @objc func touched(_ g: UITapGestureRecognizer) { act?.tapped(g.location(in: self).x) }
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
