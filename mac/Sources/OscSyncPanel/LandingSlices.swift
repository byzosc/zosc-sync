import SwiftUI

/// The three parts of the mark settle into the actual slots. Extra slots
/// start inside the middle band so the outer edges stay continuous.
struct LandingSlices: View {
    let diameter: Double
    let aligned: Bool
    let progress: Double
    let disc: SyncDisc

    struct Band {
        let x, top, bottom, alpha, solid: Double
    }

    static func bands(_ disc: SyncDisc, diameter d: Double, aligned: Bool, at f: Double) -> [Band] {
        let slices = disc.slices, n = slices.count
        let total = slices.reduce(0.0) { $0 + $1.share }
        guard n > 0, total > 0 else { return [] }
        let r = d / 2, cut = disc.cut(d) / 2
        let band = d * (aligned ? 3 : 2.5) / 19
        let edge = band + d * (aligned ? 1.5 : 2) / 19
        let shift = aligned ? 0 : d * 1.6 / 19
        let slots = max(3, n)
        func mix(_ a: Double, _ b: Double) -> Double { a * (1 - f) + b * f }
        var y = -r
        return (0..<slots).map { i in
            let first = i == 0, last = i == slots - 1
            let start = first ? -r : last ? edge : -band + 2 * band * Double(i - 1) / Double(slots - 2)
            let end = first ? -edge : last ? r : -band + 2 * band * Double(i) / Double(slots - 2)
            let slice = slices[last ? n - 1 : min(i, n - 1)]
            let top: Double, bottom: Double
            if n == 1 {
                // Join from both sides, closing the gap as the middle band shrinks.
                top = first ? -r : 0
                bottom = last ? r : 0
            } else if n == 2 && !first && !last {
                top = y
                bottom = y
            } else {
                top = y + (first ? 0 : cut)
                y += d * slice.share / total
                bottom = last ? r : y - cut
            }
            return Band(x: mix(first || last ? -shift : shift, (slice.x + disc.pan) * d),
                        top: mix(start, top), bottom: mix(end, bottom),
                        alpha: mix(1, slice.alpha), solid: mix(1, slice.solid))
        }
    }

    var body: some View {
        let _ = disc.frame
        let bands = Self.bands(disc, diameter: diameter, aligned: aligned, at: progress)
        let r = diameter / 2, line = max(Osc.Slip.outlineMin, diameter * Osc.Slip.outline)
        Canvas { context, area in
            let ink = GraphicsContext.Shading.color(.white)
            for s in bands where s.bottom > s.top {
                let x = area.width / 2 + s.x
                context.opacity = s.alpha * s.solid
                context.fill(SyncDiscView.shape(x, r, r, s.top, s.bottom), with: ink)
                if s.solid < 1 && s.bottom - s.top > line {
                    context.opacity = s.alpha * (1 - s.solid)
                    let rim = SyncDiscView.shape(x, r, r - line / 2, s.top + line / 2, s.bottom - line / 2)
                    context.stroke(rim, with: ink, lineWidth: line)
                }
            }
        }
    }
}
