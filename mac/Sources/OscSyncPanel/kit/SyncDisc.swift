// The disc: one slice per speaker. Out of time the slices slip sideways, in sync they are one disc.
// Same sums as kit/web/sync-disc.js, checked against kit/vectors.txt. Needs OscTokens.swift. iOS 17, macOS 14.
// For 120 pictures a second an iPhone app has to say so itself: CADisableMinimumFrameDurationOnPhone = YES in its Info.plist.
import QuartzCore
import SwiftUI

/// Make one per screen, `@State private var disc = SyncDisc(2)`, show it with SyncDiscView(disc) and tell it what happens with set, place, add, remove, mute, nudge and level
@MainActor @Observable
public final class SyncDisc {
    /// x: sideways, share: of the height, alpha: 0 while it is not there yet, solid: 0 = only an outline, alarm: 1 = the color of failure, tone: 1 = the color of sync, bar: how far its bar is pushed, in points
    public struct Slice {
        var x: Double, share: Double, alpha: Double, v = 0.0, shareV = 0.0, solid = 1.0, alarm = 0.0, tone = 0.0, bar = 0.0, off = 0.0, offV = 0.0, gone = false, bad = false, quiet = false, held = false, met = false; let id: Int
        init(_ x: Double, _ share: Double, _ id: Int) { self.x = x; self.share = share; alpha = share; self.id = id }
        var good: Bool { !gone && !bad }
    }
    /// off: only the first one plays. seek: looking for the other side. knock: waiting for Allow. drift: connecting. lock: in sync. fault: some are lost
    public enum State: String, Sendable { case off, seek, knock, drift, lock, fault }

    /// Counts frames. Whatever reads it, or calls row(_:) or lit(_:), is drawn again when the disc has moved
    public private(set) var frame = 0
    public private(set) var state = State.off
    /// In sync: at least two are together, from the frame they met
    public private(set) var inSync = false
    /// Called once, on the very frame the last slice meets the first one
    @ObservationIgnored public var onLock: (() -> Void)?
    /// Called with i when a single slice has caught up with a disc that was in sync already
    @ObservationIgnored public var onJoin: ((Int) -> Void)?
    /// How loud it is right now, 0 to 1. Leave it at 0 when unknown
    @ObservationIgnored public var level = 0.0 { didSet { if level != oldValue { wake() } } }
    /// The reader asked for less motion. SyncDiscView keeps it up to date
    @ObservationIgnored public var still = false { didSet { if still, !oldValue { settle() }; if still != oldValue { wake() } } }

    @ObservationIgnored public private(set) var slices: [Slice]
    @ObservationIgnored private var m = Moving()
    @ObservationIgnored private var clock: Clock?
    @ObservationIgnored private var seen = 0

    /// Everything that changes from frame to frame besides the slices. lead: the id of the slice the others follow
    private struct Moving { var time = 0.0, scale = 1.0, gap = Osc.Slip.gapApart, pan = 0.0, lead: Int?, made = 0, side = -1.0, since = 0.0, pull = -1.0, gapV = 0.0, rows = 0.0, rowsV = 0.0, panV = 0.0, hit = 0.0, hitFrom = 0.0, hitTo = 0.0, hitAt = -1e9, breath = 0.0 }
    public var scale: Double { m.scale }
    public var gap: Double { m.gap }
    public var pan: Double { m.pan }
    /// The color of the brightest slice, for a place that has room for one color only
    public var tone: Double { slices.map(\.tone).max() ?? 0 }

    public init(_ n: Int = 2) { slices = (0..<n).map { i in var s = Slice(Self.rest(i, n), 1, i); if i > 0 { s.solid = 0 }; return s }; m.made = n }

    private static func rest(_ i: Int, _ n: Int) -> Double { let r = Osc.Slip.rest[max(0, min(n, Osc.Slip.rest.count) - 1)]; return r[i % r.count] }
    private var live: [Int] { slices.indices.filter { !slices[$0].gone } }
    private var good: Int { slices.count { $0.good } }
    /// How many speakers there are
    public var count: Int { slices.count { !$0.gone } }

    /// lost: only for .fault, which ones, by their place in the list (none given: all of them). The others stay as they are: in sync if they were.
    /// Say what is, as often as you like. After .fault 1 2, .fault 2 means that 1 is back, and .lock that both are
    public func set(_ to: State, _ lost: Int...) { set(to, lost) }
    public func set(_ to: State, _ lost: [Int]) {
        let l = live, old = state
        if to == .fault {
            let all = lost.isEmpty || lost.contains(-1); var news = to != old
            for (i, k) in l.enumerated() { let bad = all || lost.contains(i); if bad != slices[k].bad { slices[k].bad = bad; slices[k].held = false; slices[k].met = false; news = true } }
            if !news { return }
            if old == .lock, m.pull < 0 { m.pull = m.time } // it was about to happen: the ones that are there do it now
            if to != old { apart(); m.since = m.time; state = to }
            if inSync, good < 2 { inSync = false }
        } else if to == old { return }
        else if to == .lock, old == .fault, m.pull >= 0 { state = to; if !inSync { m.pull = m.time }; for k in l where slices[k].bad { slices[k].bad = false; slices[k].held = false; slices[k].met = false } }
        else {
            if to != .drift, to != .lock { apart() }
            if let k = l.first { m.side = slices[k].x + slices[k].v * 0.12 > 0 ? 1 : -1 } // the way it is going anyhow
            state = to; m.since = m.time; m.pull = -1; if inSync { inSync = false }; m.lead = nil; for k in l { slices[k].bad = false; slices[k].held = false; slices[k].met = false }
        }
        if still { settle() }; wake()
    }
    /// The same, but it stands there at once: for a screen that opens while everything has been in sync for long. Nothing moves, nobody is told
    public func place(_ to: State, _ lost: Int...) { place(to, lost) }
    public func place(_ to: State, _ lost: [Int]) { let a = onLock, b = onJoin; onLock = nil; onJoin = nil; set(to, lost); settle(); for k in slices.indices { slices[k].tone = color(slices[k]) }; onLock = a; onJoin = b; wake() }
    /// A speaker joins at place i among those that are there, or at the end: it comes in from the right, late, and falls into step.
    /// In sync, call it when the host says that the new one is in step; until then only its bar is there, and says so
    public func add(_ i: Int? = nil) { let l = live, i = i ?? l.count; slices.insert(Slice(Osc.Slip.enterFrom, 0, m.made), at: i < l.count ? l[max(0, i)] : slices.count); m.made += 1; if still { settle() }; wake() }
    /// Speaker i leaves: its slice slides out to the right, the others close up. With nobody left to be in sync with, the disc is off
    public func remove(_ i: Int) {
        let l = live; guard l.indices.contains(i) else { return }; slices[l[i]].gone = true; let good = good, bad = count > good
        if good < 2, inSync { inSync = false }
        if !bad, good < 2, state == .fault || state == .lock || state == .drift { set(.off) } else if !bad, state == .fault { set(m.pull >= 0 ? .lock : .drift) }
        if still { settle() }; wake()
    }
    /// As many speakers as this: more come in at the end, the last ones leave
    public func resize(_ n: Int) { while count < n { add() }; while count > n { remove(count - 1) } }
    /// Speaker i is muted: its slice stays in its place, but without color, like its bar
    public func mute(_ i: Int, _ on: Bool = true) { let l = live; if l.indices.contains(i), slices[l[i]].quiet != on { slices[l[i]].quiet = on; wake() } }
    /// Next song (1) gives way to the left, previous (-1) to the right, with the words. In sync everything moves at once
    public func nudge(_ dir: Int) { if still { return }; m.panV -= Double(dir) * Osc.Slip.nudge; wake() }

    // Milliseconds, like the other languages; the tokens are in seconds here
    private static let ms = 1000.0
    /// Leaving the swing: every bar goes on from where it is, as fast as it was
    private func apart() { for k in slices.indices { slices[k].offV += (slices[k].v * m.rows + slices[k].x * m.rowsV) * Osc.Slip.row; slices[k].off = slices[k].bar }; m.rows = 0; m.rowsV = 0 }
    private func target(_ s: Slice, _ i: Int, _ n: Int) -> Double {
        let t = m.time - m.since, rest = Self.rest(i, n), last = n > 1 && i == n - 1
        switch state {
        case .seek: return last ? Osc.Slip.seekSwing * cos(2 * .pi * t / (Osc.Slip.seekPeriod * Self.ms)) : rest
        case .knock: let p = t.truncatingRemainder(dividingBy: Osc.Slip.knockPeriod * Self.ms); return last && Osc.Slip.knockAt.contains { p >= $0 * Self.ms && p < ($0 + Osc.Slip.knockFor) * Self.ms } ? Osc.Slip.knockTo : rest
        case .drift: return Osc.Slip.driftSwing * (rest < 0 ? -1 : rest > 0 ? 1 : 0) * cos(2 * .pi * t / (Osc.Slip.period[i % Osc.Slip.period.count] * Self.ms))
        case .lock: return n < 2 ? 0 : Osc.Slip.driftSwing * m.side * (i > 0 ? -Osc.Slip.wind[(i - 1) % Osc.Slip.wind.count] : 1) // before they fall into step: the first on one side, the others on the other
        case .fault: return Osc.Slip.fault * ((s.bad ? 1 : 0) - Double(n - good) / Double(n)) // the picture as a whole stays in the middle
        case .off: return rest
        }
    }
    /// Not playing along, not found yet, or lost: only its outline
    private func solid(_ s: Slice, _ i: Int, _ n: Int) -> Double { s.bad || state == .off && i > 0 || state == .seek && n > 1 && i == n - 1 ? 0 : 1 }
    private func color(_ s: Slice) -> Double { inSync && s.good && !s.quiet && (s.met || s.id == m.lead) ? 1 : 0 }
    private var loud: Double { slices.contains { color($0) > 0 } ? level : 0 }
    private func swell(_ to: Double) { m.hitFrom = m.hit; m.hitTo = to; m.hitAt = m.time }

    /// No swinging, no springs: everything goes where it would come to rest
    private func settle() {
        slices.removeAll { $0.gone }; let n = slices.count, was = inSync, lock = state == .lock; if lock, m.pull < 0 { m.pull = m.time }
        let pulled = m.pull >= 0; if !pulled || !slices.contains(where: { $0.id == m.lead && !$0.bad }) { m.lead = pulled ? slices.first { !$0.bad }?.id : nil }
        let now = pulled && good > 1; var came: [Int] = []
        for i in 0..<n {
            var s = slices[i]; if was, now, !s.bad, !s.met, s.id != m.lead { came.append(i) }
            s.met = pulled && !s.bad; s.held = s.met; s.x = lock ? 0 : state == .fault ? target(s, i, n) : Self.rest(i, n)
            s.v = 0; s.shareV = 0; s.off = 0; s.offV = 0; s.bar = 0; s.share = 1; s.alpha = 1; s.solid = solid(s, i, n); s.alarm = s.bad ? 1 : 0; slices[i] = s
        }
        if inSync != now { inSync = now }; m.gap = now ? Osc.Slip.gapLocked : Osc.Slip.gapApart; m.gapV = 0; m.rows = 0; m.rowsV = 0; m.pan = 0; m.panV = 0; m.hit = 0; m.breath = 0; m.hitAt = -1e9; m.scale = 1
        if now, !was { onLock?() } else { came.forEach { onJoin?($0) } }
    }

    private typealias Spring = (response: Double, damping: Double)
    /// One step of a damped spring, exact for any dt (seconds), so a slow screen ends up in the same place as a fast one
    private func spring(_ x: Double, _ v: Double, to: Double, _ dt: Double, _ s: Spring) -> (Double, Double) {
        let w = 2 * .pi / s.response, z = s.damping, d = x - to
        if z < 1 {
            let q = w * (1 - z * z).squareRoot(), e = exp(-z * w * dt), c = cos(q * dt), n = sin(q * dt), b = (v + z * w * d) / q
            return (to + e * (d * c + b * n), e * ((b * q - z * w * d) * c - (d * q + z * w * b) * n))
        }
        let b = v + w * d, e = exp(-w * dt); return (to + (d + b * dt) * e, (b - w * (d + b * dt)) * e)
    }
    private func go(_ a: Double, _ b: Double, _ ms: Double, _ over: Double) -> Double { a + max(-ms / (over * Self.ms), min(ms / (over * Self.ms), b - a)) }
    private func light(_ ms: Double) { for k in slices.indices { let c = color(slices[k]); slices[k].tone = go(slices[k].tone, c, ms, c > 0 && !still ? Osc.Slip.lightUp : Osc.Motion.quickTime) } }

    /// Move on by ms. SyncDiscView does this; call it yourself only in tests
    public func step(_ passed: Double) {
        let ms = min(passed, 64), dt = ms / 1000, quick = Osc.Motion.quickTime; m.time += ms; frame += 1; if still { return light(ms) }
        let l = live, n = l.count, t = m.time - m.since, soft: Spring = state == .knock ? Osc.Slip.touch : Osc.Slip.follow, lock = state == .lock; var waiting = 0

        // The first slice leads. It swings out to one side, the others to the other, then they fall into step with it one by one
        if let id = m.lead, !slices.contains(where: { $0.id == id && $0.good }) { m.lead = nil }
        if lock, m.pull < 0, n < 2 || t >= Osc.Slip.windUp * Self.ms { m.pull = m.time }
        let pulled = m.pull >= 0; if pulled, m.lead == nil { m.lead = (slices.first { $0.met && $0.good } ?? slices.first { $0.good })?.id }
        let first = pulled ? slices.firstIndex { $0.id == m.lead } : nil, x0 = first.map { slices[$0].x } ?? 0, v0 = first.map { slices[$0].v } ?? 0
        if let f = first { (slices[f].x, slices[f].v) = spring(slices[f].x, slices[f].v, to: lock ? 0 : target(slices[f], l.firstIndex(of: f) ?? 0, n), dt, lock ? Osc.Slip.settle : Osc.Slip.follow) }
        for k in slices.indices {
            let i = l.firstIndex(of: k) ?? -1; var s = slices[k]
            if s.gone { (s.x, s.v) = spring(s.x, s.v, to: Osc.Slip.enterFrom, dt, Osc.Slip.follow); s.alpha = go(s.alpha, 0, ms, quick) }
            else {
                if k != first {
                    if first != nil, !s.held, !s.bad, m.time - m.pull >= Double(inSync ? 0 : i - 1) * Osc.Slip.stagger * Self.ms { s.held = true }
                    if s.held, let f = first {
                        let r0 = s.x - x0, (r, rv) = spring(r0, s.v - v0, to: 0, dt, Osc.Slip.lock); s.x = slices[f].x + r; s.v = slices[f].v + rv
                        if !s.met { if r0 * r > 0, abs(r) > Osc.Slip.met { waiting += 1 } else { s.met = true; if inSync { swell(Osc.Slip.hitJoin); onJoin?(i) } } }
                    } else {
                        if !s.bad { waiting += 1 }
                        (s.x, s.v) = spring(s.x, s.v, to: state == .off && t < Double(i) * Osc.Slip.stagger * Self.ms ? s.x : target(s, i, n), dt, soft)
                    }
                }
                s.alpha = go(s.alpha, 1, ms, quick); s.solid = go(s.solid, solid(s, i, n), ms, quick)
            }
            (s.share, s.shareV) = spring(s.share, s.shareV, to: s.gone ? 0 : 1, dt, Osc.Slip.follow); s.alarm = go(s.alarm, s.bad ? 1 : 0, ms, quick); slices[k] = s
        }
        if pulled, !inSync, waiting == 0, good > 1 { inSync = true; swell(1); onLock?() }
        slices.removeAll { $0.gone && $0.share < 0.01 }; light(ms)
        (m.gap, m.gapV) = spring(m.gap, m.gapV, to: inSync ? Osc.Slip.gapLocked : Osc.Slip.gapApart, dt, Osc.Slip.lock)
        // Bars and slices move as one while they swing
        if lock || state == .drift { (m.rows, m.rowsV) = spring(m.rows, m.rowsV, to: 1, dt, Osc.Slip.follow) }
        for k in slices.indices { (slices[k].off, slices[k].offV) = spring(slices[k].off, slices[k].offV, to: 0, dt, Osc.Slip.follow); slices[k].bar = slices[k].x * m.rows * Osc.Slip.row + slices[k].off }
        (m.pan, m.panV) = spring(m.pan, m.panV, to: 0, dt, Osc.Slip.touch)
        let loud = loud; m.breath = go(m.breath, loud, ms, loud > m.breath ? Osc.Slip.breathUp : Osc.Slip.breathDown)
        let h = m.time - m.hitAt, up = Osc.Slip.hitUp * Self.ms, down = Osc.Slip.hitDown * Self.ms; func out(_ u: Double) -> Double { 1 - pow(1 - u, 3) }
        m.hit = h < up ? m.hitFrom + (m.hitTo - m.hitFrom) * out(h / up) : h < up + down ? m.hitTo * (1 - out((h - up) / down)) : 0
        m.scale = 1 + (Osc.Slip.hitScale - 1) * m.hit + Osc.Slip.breath * m.breath
    }

    /// How far bar i in the list is pushed sideways, in points: `.offset(x: disc.row(i))`
    public func row(_ i: Int) -> Double { _ = frame; let l = live; return l.indices.contains(i) ? slices[l[i]].bar : 0 }
    /// How far bar i has taken on the color of sync, 0 to 1. Mix the bar's colors with it and it lights up in the same frame as its slice
    public func lit(_ i: Int) -> Double { _ = frame; let l = live; return l.indices.contains(i) ? slices[l[i]].tone : 0 }

    /// The cut between two slices. Never thinner than a visible line while they are apart; in sync it is a hair, and in a tiny disc gone
    public func cut(_ d: Double) -> Double { let apart = max(0, min(1, (m.gap - Osc.Slip.gapLocked) / (Osc.Slip.gapApart - Osc.Slip.gapLocked))); return max(Osc.Slip.gapMin * apart, m.gap * d, 0) }

    /// Nothing moves and nothing will until someone calls set, add, remove, mute, nudge or changes level
    public var asleep: Bool {
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 5e-4 }
        if !slices.allSatisfy({ near($0.tone, color($0)) }) { return false }; if still { return true }
        let n = count, lock = state == .lock
        if n > 1 && (state == .seek || state == .knock || state == .drift) || (lock || m.pull >= 0) && !inSync && good > 1 { return false }
        guard slices.count == n, near(m.breath, loud), m.hit == 0, m.time - m.hitAt > (Osc.Slip.hitUp + Osc.Slip.hitDown) * Self.ms, near(m.pan, 0), near(m.panV, 0), near(m.gap, inSync ? Osc.Slip.gapLocked : Osc.Slip.gapApart), near(m.gapV, 0), near(m.rowsV, 0) else { return false }
        for (i, s) in slices.enumerated() {
            guard near(s.v, 0), near(s.x, lock ? 0 : target(s, i, n)), near(s.share, 1), near(s.shareV, 0), near(s.alpha, 1), near(s.solid, solid(s, i, n)), near(s.alarm, s.bad ? 1 : 0), near(s.off, 0), near(s.offV, 0) else { return false }
        }
        return true
    }

    // MARK: Its clock runs with the screen, only while someone looks and something moves

    func appear() { seen += 1; wake() }
    func disappear() { seen -= 1; if seen <= 0 { clock?.stop(); clock = nil } }
    /// Something was said: draw the new state even if nothing is going to move
    private func wake() { frame += 1; if clock == nil, seen > 0 { clock = Clock { [weak self] ms in guard let self else { return false }; step(ms); if asleep { clock = nil; return false }; return true } } }

    /// Calls back once per frame with the milliseconds since the last one, until told false
    @MainActor private final class Clock: NSObject {
        private var link: CADisplayLink?, last = 0.0; private let tick: (Double) -> Bool
        init(_ tick: @escaping (Double) -> Bool) {
            self.tick = tick; super.init()
            #if os(macOS)
            link = NSScreen.main?.displayLink(target: self, selector: #selector(fire))
            #else
            link = CADisplayLink(target: self, selector: #selector(fire)); link?.preferredFrameRateRange = .init(minimum: 30, maximum: 120, preferred: 120)
            #endif
            link?.add(to: .main, forMode: .common)
        }
        @objc private func fire(_ l: CADisplayLink) { let ms = last == 0 ? 1000.0 / 60 : (l.timestamp - last) * 1000; last = l.timestamp; if !tick(ms) { stop() } }
        func stop() { link?.invalidate(); link = nil }
    }
}

/// Draws a disc, runs its clock and follows the Reduce Motion setting. Slices may slide out over the edge of `size`: leave room around it and do not clip
public struct SyncDiscView: View {
    private let disc: SyncDisc, size: CGFloat, rest: Color, sync: Color, alert: Color
    @Environment(\.accessibilityReduceMotion) private var still
    /// rest and sync are normally left alone; where there is only one color, as in the menu bar, pass it for both
    public init(_ disc: SyncDisc, size: CGFloat = Osc.Size.disc, rest: Color = Osc.Paint.rest, sync: Color = Osc.Paint.sync, alert: Color = Osc.Paint.alert) { self.disc = disc; self.size = size; self.rest = rest; self.sync = sync; self.alert = alert }

    public var body: some View {
        // The canvas is wider than the disc, so a slice that slides out is not cut off
        Canvas { c, area in _ = disc.frame; draw(&c, CGPoint(x: area.width / 2, y: area.height / 2)) }
            .frame(width: size * 2.4, height: size * 1.2).padding(.horizontal, -size * 0.7).padding(.vertical, -size * 0.1)
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { disc.still = still; disc.appear() }.onDisappear { disc.disappear() }.onChange(of: still) { disc.still = still }
    }

    private func draw(_ c: inout GraphicsContext, _ mid: CGPoint) {
        let d = Double(size), k = disc.scale, r = d * k / 2, all = disc.slices.reduce(0) { $0 + $1.share }, gap = disc.cut(d) * k / 2, line = max(Osc.Slip.outlineMin, Osc.Slip.outline * d) * k; var y = -r
        let gray = rest.resolve(in: c.environment), lit = sync.resolve(in: c.environment), red = alert.resolve(in: c.environment)
        /// One mixed color, not two on top of each other: those would let the background through
        func mix(_ a: Color.Resolved, _ b: Color.Resolved, _ t: Double) -> Color.Resolved { let t = Float(max(0, min(1, t))); return .init(colorSpace: .sRGB, red: a.red + (b.red - a.red) * t, green: a.green + (b.green - a.green) * t, blue: a.blue + (b.blue - a.blue) * t, opacity: a.opacity + (b.opacity - a.opacity) * t) }
        for (i, s) in disc.slices.enumerated() {
            let y0 = i > 0 ? y + gap : y; y += 2 * r * s.share / (all == 0 ? 1 : all); let y1 = i < disc.slices.count - 1 ? y - gap : y; if y1 <= y0 { continue }
            let x = mid.x + (s.x + disc.pan) * d * k, color = Color(mix(mix(gray, lit, s.tone), red, s.alarm)); var g = c
            if s.solid > 0 { g.opacity = s.alpha * s.solid; g.fill(Self.shape(x, mid.y, r, y0, y1), with: .color(color)) }
            if s.solid < 1, y1 - y0 > line { g.opacity = s.alpha; g.stroke(Self.shape(x, mid.y, r - line / 2, y0 + line / 2, y1 - line / 2), with: .color(color), style: .init(lineWidth: line, lineJoin: .miter)) }
        }
    }

    /// The part of a circle between two heights
    static func shape(_ x: Double, _ y: Double, _ r: Double, _ y0: Double, _ y1: Double) -> Path {
        let a = Angle(radians: asin(max(-1, min(1, y0 / r)))), b = Angle(radians: asin(max(-1, min(1, y1 / r)))), half = Angle(radians: .pi)
        return Path { p in p.addArc(center: .init(x: x, y: y), radius: r, startAngle: a, endAngle: b, clockwise: false); p.addArc(center: .init(x: x, y: y), radius: r, startAngle: half - b, endAngle: half - a, clockwise: false); p.closeSubpath() }
    }
}
