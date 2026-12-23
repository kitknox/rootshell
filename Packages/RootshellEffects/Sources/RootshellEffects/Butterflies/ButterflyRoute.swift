// ButterflyRoute.swift
// rootshell

import Foundation
import simd

/// A wandering way across the view, planned when a butterfly is invited so it
/// never has to double back in mid-air. Places are fractions of the view, so
/// the route follows a resize or the keyboard.
struct ButterflyRoute {
    private var points: [SIMD2<Double>] = []
    private var lengths: [Double] = []
    /// Distance along the route where the butterfly lands, if it does.
    private(set) var landing: Double?
    var length: Double { lengths.last ?? 0 }

    struct Plan {
        var size: CGSize
        var fromLeft: Bool
        var entryY: Double
        /// Where it lands, as fractions of the view.
        var seat: SIMD2<Double>?
        /// Clear space it needs around itself, in points.
        var reach: Double
        var field: TextAvoidanceField?
    }

    init(_ plan: Plan, using random: inout some RandomNumberGenerator) {
        let size = SIMD2(Double(plan.size.width), Double(plan.size.height))
        let margin = plan.reach * 1.7 / size
        var stops = [SIMD2(plan.fromLeft ? -margin.x : 1 + margin.x, plan.entryY)]
        var landingStop: Int?
        let hop = min(max(size.x, size.y) * 0.42, 420)

        func wander(_ count: Int, toward goal: SIMD2<Double>?) {
            for step in 0..<max(count, 0) {
                let last = stops[stops.count - 1], before = stops.count > 1 ? stops[stops.count - 2] : last - SIMD2(plan.fromLeft ? 0.3 : -0.3, 0)
                let heading = simd_normalize((last - before) * size + SIMD2(1e-6, 0))
                var best = last, bestScore = Double.infinity
                for _ in 0..<14 {
                    let c = SIMD2(Double.random(in: 0.12...0.88, using: &random), Double.random(in: 0.12...0.70, using: &random))
                    let d = (c - last) * size, distance = simd_length(d)
                    guard distance > hop * 0.35 else { continue }
                    var score = abs(distance - hop) / hop
                    score += max(0, 0.35 - simd_dot(d / distance, heading)) * 1.6
                    score += 2.2 * Self.clutter(from: last * size, to: c * size, field: plan.field)
                    if let goal { score += simd_length((goal - c) * size) / hop * (Double(step + 1) / Double(count)) * 0.5 }
                    score += Double.random(in: 0...0.35, using: &random)
                    if score < bestScore { best = c; bestScore = score }
                }
                stops.append(best)
            }
        }

        let hops = min(max(Int((size.x / hop).rounded()), 1), 3)
        if let seat = plan.seat {
            wander(hops - 1, toward: seat)
            // Come in over the flower rather than up through the stem.
            let side = stops[stops.count - 1].x < seat.x ? -1.0 : 1.0
            stops.append(seat + SIMD2(side * plan.reach * 1.5, -plan.reach * 1.1) / size)
            stops.append(seat)
            landingStop = stops.count - 1
            stops.append(seat + SIMD2(-side * plan.reach * 1.1, -plan.reach * 1.5) / size)
            wander(1, toward: nil)
        } else {
            wander(hops + 1, toward: nil)
        }
        stops.append(Self.wayOut(after: stops, plan: plan, size: size, margin: margin, using: &random))
        lay(stops, size: size, landingStop: landingStop)
    }

    /// The clearest way off screen, mostly by the far side.
    private static func wayOut(after stops: [SIMD2<Double>], plan: Plan, size: SIMD2<Double>, margin: SIMD2<Double>,
                               using random: inout some RandomNumberGenerator) -> SIMD2<Double> {
        let last = stops[stops.count - 1], before = stops[stops.count - 2]
        let heading = simd_normalize((last - before) * size + SIMD2(1e-6, 0))
        var best = last, bestScore = Double.infinity
        for i in 0..<18 {
            let side = i % 6
            let goal: SIMD2<Double>
            var score = Double.random(in: 0...0.35, using: &random)
            if side == 0 {
                goal = SIMD2(min(max(last.x + Double.random(in: -0.25...0.25, using: &random), 0.05), 0.95), -margin.y)
                score += 0.15
            } else {
                let right = side < 5 ? plan.fromLeft : !plan.fromLeft
                goal = SIMD2(right ? 1 + margin.x : -margin.x, min(max(last.y + Double.random(in: -0.35...0.30, using: &random), 0.06), 0.86))
                score += side < 5 ? 0 : 0.2
            }
            let way = (goal - last) * size
            score += max(0, 0.2 - simd_dot(way / max(simd_length(way), 1), heading)) * 0.9
            score += 2.6 * clutter(from: last * size, to: goal * size, field: plan.field)
            if score < bestScore { best = goal; bestScore = score }
        }
        return best
    }

    /// Strings a smooth curve through the stops and measures it.
    private mutating func lay(_ stops: [SIMD2<Double>], size: SIMD2<Double>, landingStop: Int?) {
        let n = stops.count
        points = [stops[0]]
        lengths = [0]
        for i in 0..<(n - 1) {
            let b = stops[i], c = stops[i + 1]
            let a = i > 0 ? stops[i - 1] : 2 * b - c, d = i + 2 < n ? stops[i + 2] : 2 * c - b
            func knot(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> Double { max(simd_length((q - p) * size).squareRoot(), 0.5) }
            let t01 = knot(a, b), t12 = knot(b, c), t23 = knot(c, d)
            let m1 = (c - b) + t12 * ((b - a) / t01 - (c - a) / (t01 + t12))
            let m2 = (c - b) + t12 * ((d - c) / t23 - (d - b) / (t12 + t23))
            for s in 1...24 {
                let t = Double(s) / 24, t2 = t * t, t3 = t2 * t
                let rise = b * (2 * t3 - 3 * t2 + 1) + m1 * (t3 - 2 * t2 + t)
                let p = rise + c * (3 * t2 - 2 * t3) + m2 * (t3 - t2)
                lengths.append(lengths[lengths.count - 1] + simd_length((p - points[points.count - 1]) * size))
                points.append(p)
            }
            if i + 1 == landingStop { landing = lengths[lengths.count - 1] }
        }
    }

    /// The place a distance along the route, as fractions of the view.
    func place(at distance: Double) -> SIMD2<Double> {
        guard distance > 0 else { return points[0] }
        guard distance < length else { return points[points.count - 1] }
        var low = 0, high = lengths.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if lengths[middle] <= distance { low = middle } else { high = middle }
        }
        let t = (distance - lengths[low]) / max(lengths[high] - lengths[low], 1e-6)
        return points[low] + (points[high] - points[low]) * t
    }

    /// How much text lies along a straight line, 0 for none.
    static func clutter(from a: SIMD2<Double>, to b: SIMD2<Double>, field: TextAvoidanceField?) -> Double {
        guard let field, field.isActive else { return 0 }
        var total = 0.0
        for i in 0..<9 { total += clutter(at: a + (b - a) * (Double(i) / 8), radius: 46, field: field) }
        return total / 9
    }

    static func clutter(at p: SIMD2<Double>, radius: Double, field: TextAvoidanceField) -> Double {
        var total = 0.0
        if field.isValid {
            for band in field.bands {
                let near = SIMD2(min(max(p.x, band.minX), band.maxX), min(max(p.y, band.minY), band.maxY))
                let d = simd_length(p - near)
                if d < radius { total += (1 - d / radius) * (1 - d / radius) }
            }
        }
        if field.hasCursor, field.cursorRadius > 0 {
            let reach = Double(field.cursorRadius) * 2
            let d = simd_length(p - SIMD2(field.cursorCenter.x, field.cursorCenter.y))
            if d < reach { total += 3 * (1 - d / reach) * (1 - d / reach) }
        }
        return total
    }
}
