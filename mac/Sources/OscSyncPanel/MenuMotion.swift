import AppKit
import QuartzCore
import SwiftUI

/// One screen clock drives the chevron, moving mark, and live disc. The
/// observation is confined to the artwork, never the playback model.
@MainActor @Observable public final class MenuMotion: NSObject {
    @ObservationIgnored private weak var button: NSStatusBarButton?
    @ObservationIgnored weak var landing: NSView?
    @ObservationIgnored weak var target: SyncDisc?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var bridge: NSPanel?
    @ObservationIgnored private var start: Double = 0
    @ObservationIgnored private var initialArrow: Double = 0
    private var open = false
    private var synced = false
    private(set) var arrow = 0.0
    private(set) var arrival = Arrival.settled
    private(set) var origin = CGSize.zero

    public override init() { super.init() }
    public func attach(_ button: NSStatusBarButton) { self.button = button }

    public func aligned(_ value: Bool) {
        synced = value
        if !open && arrow == 0 { button?.image = Glyph.image(inSync: value) }
    }

    public func present(_ visible: Bool) {
        present(visible, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func present(_ visible: Bool, reduced: Bool) {
        guard visible != open else { return }
        stop()
        open = visible
        initialArrow = arrow
        origin = .zero
        guard !reduced, let screen = button?.window?.screen ?? NSScreen.main else {
            finish()
            return
        }
        arrival = visible ? Arrival(0) : .settled
        // Begin after layout. A slow first opening must not silently skip
        // the small recoil that precedes take-off.
        start = 0
        link = screen.displayLink(target: self, selector: #selector(frame(_:)))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func frame(_ display: CADisplayLink) {
        if start == 0 {
            if open { bridgeToDisc() }
            start = max(display.targetTimestamp, CACurrentMediaTime())
        }
        let t = max(0, display.targetTimestamp - start)
        if t >= (open ? Arrival.duration : 0.23) {
            finish()
            return
        }
        if open {
            arrival = Arrival(t)
            if arrival.transfer == 1 { removeBridge() }
        }
        let fraction = open ? Arrival.smooth(t, 0.105, 0.355) : Arrival.smooth(t, 0, 0.23)
        let value = initialArrow + ((open ? 1.0 : 0.0) - initialArrow) * fraction
        if arrow != value || t == 0 {
            arrow = value
            button?.image = Glyph.frame(inSync: synced, progress: value, carried: bridge != nil)
        }
    }

    private func finish() {
        stop()
        arrival = .settled
        arrow = open ? 1 : 0
        button?.image = Glyph.frame(inSync: synced, progress: arrow)
    }

    private func stop() {
        link?.invalidate()
        link = nil
        removeBridge()
    }

    private func removeBridge() {
        bridge?.orderOut(nil)
        bridge?.contentView = nil
        bridge = nil
    }

    /// Status items clip drawing to their button. During take-off only,
    /// bridge the physical gap with a transparent, input-free drawing surface.
    /// It is never key and can neither block a second click nor take focus.
    private func bridgeToDisc() {
        guard let button, let host = button.window, let landing, let panel = landing.window,
              panel.isVisible, host.screen == panel.screen else { return }
        let a = host.convertToScreen(button.convert(button.bounds, to: nil))
        let b = panel.convertToScreen(landing.convert(landing.bounds, to: nil))
        guard b.width > 0, b.height > 0, a.midY > b.midY, a.midY - b.midY < panel.frame.height else { return }
        origin = CGSize(width: a.midX - b.midX, height: b.midY - a.midY)
        let box = NSRect(x: min(a.midX, b.midX) - 60, y: b.midY - 60,
                         width: abs(a.midX - b.midX) + 120, height: a.midY - b.midY + 76).integral
        let canvas = FlightCanvas(contentRect: box, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.hasShadow = false
        canvas.ignoresMouseEvents = true
        canvas.isReleasedWhenClosed = false
        canvas.hidesOnDeactivate = false
        canvas.animationBehavior = .none
        canvas.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        canvas.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let destination = CGPoint(x: b.midX - box.minX, y: box.maxY - b.midY)
        let ink = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? Color.white : Color.black
        let flying = FlightMark(motion: self, aligned: synced, destination: destination, startInk: ink)
            .frame(width: box.width, height: box.height)
        let view = NSHostingView(rootView: flying)
        view.sizingOptions = []
        view.setAccessibilityElement(false)
        canvas.contentView = view
        canvas.setFrame(box, display: false)
        canvas.orderFront(nil)
        bridge = canvas
    }
}

/// The top of the drawing surface intentionally includes the status item.
/// A regular panel can be pushed down to the visible frame below the menu.
private final class FlightCanvas: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The anchor is untransformed. In particular the offset of the status item
/// relative to the disc need not be zero near the left and right screen edges.
struct OrbAnchor: NSViewRepresentable {
    let motion: MenuMotion, disc: SyncDisc
    func makeNSView(context: Context) -> NSView { NSView() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    func updateNSView(_ view: NSView, context: Context) {
        motion.landing = view
        motion.target = disc
    }
}

/// Keep the highlight in the same place as the artwork changes hands.
struct OrbLight: View {
    var body: some View {
        RadialGradient(stops: [
            .init(color: .white.opacity(0.55), location: 0),
            .init(color: .white.opacity(0.12), location: 0.33),
            .init(color: .clear, location: 0.55),
            .init(color: .black.opacity(0.23), location: 0.88),
            .init(color: .white.opacity(0.10), location: 1)
        ], center: .init(x: 0.422, y: 0.30), startRadius: 0, endRadius: Osc.Size.disc * 0.80)
    }
}

/// Collapse the narrow middle slice into the dividing line while the two
/// outer slices approach the actual disc. A single mask clips both colors.
struct FlightMark: View {
    let motion: MenuMotion, aligned: Bool, destination: CGPoint, startInk: Color

    var body: some View {
        let a = motion.arrival, size = Osc.Size.disc
        let delta = a.displacement(from: motion.origin)
        let disc = motion.target
        let _ = disc?.frame
        let scale = 1 + ((disc?.inSync ?? aligned) ? 0.03 * a.merge : 0)
        startInk
            .overlay { (aligned ? Osc.Paint.sync : Osc.Paint.rest).opacity(a.tint) }
            .frame(width: size * 1.9, height: size)
            .overlay { OrbLight().frame(height: size + 2 * Osc.Space.s8).opacity(a.merge) }
            .mask {
                if let disc {
                    LandingSlices(diameter: size, aligned: aligned, progress: a.merge, disc: disc)
                } else {
                    Icon(.apart, size: size * 24 / 19)
                }
            }
            .compositingGroup()
            .opacity(1 - a.transfer)
            .scaleEffect(x: a.width * scale, y: a.height * scale)
            .position(x: destination.x + delta.width, y: destination.y + delta.height)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

}

/// Smooth bounded timing curves. There is no abrupt velocity change at the
/// handoff. The landing compresses the ball, then damps to its original size.
struct Arrival: Equatable {
    static let duration = 0.96
    static let settled = Self(duration)
    let fall, merge, reveal, transfer, fill, impact, tint, width, height, lift: Double

    static func smooth(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = min(1, max(0, (t - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }

    init(_ t: Double) {
        func s(_ a: Double, _ b: Double) -> Double { Self.smooth(t, a, b) }
        let prepare = s(0, 0.085) - s(0.085, 0.18)
        let release = s(0.075, 0.185) - s(0.185, 0.31)
        let stretch = s(0.115, 0.315) - s(0.315, 0.475)
        let press = s(0.39, 0.505) - s(0.505, 0.625)
        let rebound = s(0.505, 0.64) - s(0.64, 0.805)
        let settle = s(0.64, 0.78) - s(0.78, Self.duration)
        impact = press - 0.42 * rebound + 0.10 * settle
        let u = s(0.088, 0.50)
        fall = u * (0.62 + 0.38 * u)
        merge = s(0.19, 0.362)
        reveal = s(0.344, 0.412)
        transfer = s(0.366, 0.456)
        tint = s(0.146, 0.345)
        fill = s(0.29, 0.79)
        let first = Osc.Size.discSmall * 19 / 24 / Osc.Size.disc
        let scale = first * (1 + 0.18 * prepare - 0.12 * release) + (1 - first) * s(0.155, 0.51)
        width = scale * (1 - 0.12 * stretch + 0.095 * impact)
        height = scale * (1 + 0.15 * stretch - 0.11 * impact)
        lift = -1.8 * prepare + 4.2 * press - 3.6 * rebound + 0.5 * settle
    }

    func displacement(from origin: CGSize) -> CGSize {
        let horizontal = Self.smooth(fall, 0, 0.90)
        return CGSize(width: origin.width * (1 - horizontal),
                      height: origin.height * (1 - fall) + lift)
    }
}

/// The crest is clipped by the actual slices. An unselected or unavailable
/// speaker stays hollow even while the highlight passes it.
struct ArrivalMask: Shape {
    let arrival: Arrival
    func path(in rect: CGRect) -> Path {
        let h = rect.height
        let y = rect.maxY - h * arrival.fill
        let wave = h * (0.10 * sin(arrival.fill * .pi) + 0.15 * arrival.impact)
        return Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: y))
            p.addCurve(to: CGPoint(x: rect.maxX, y: y),
                       control1: CGPoint(x: rect.width * 0.35, y: y - wave),
                       control2: CGPoint(x: rect.width * 0.65, y: y + wave))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
