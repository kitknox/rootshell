// ButterflyWingPlan.swift
// rootshell
// A wing's outline and veins as line segments, which the bake turns into
// distance fields. Butterflies share one vein layout, so every wing's veins
// are strung between the same places on its own outline.

import Foundation
import simd

nonisolated struct ButterflyWingPlan: Sendable {
    private(set) var outline: [SIMD2<Float>] = []
    /// xy to zw, one vein piece each.
    private(set) var veins: [SIMD4<Float>] = []
    /// Half width at each end of the matching vein piece.
    private(set) var veinWidths: [SIMD2<Float>] = []
    /// Where veins meet the outer edge, as distance along it.
    private(set) var ends: [Float] = []
    private(set) var marginRange = 0..<0
    private(set) var marginLength: Float = 1
    /// The picture's lower corner and size, padded for blurred copies.
    private(set) var origin = SIMD2<Float>.zero
    private(set) var extent = SIMD2<Float>.one

    private static let steps = 8
    static let padding: Float = 0.07

    init(_ shape: ButterflyWingShape, hind: Bool) {
        let p = shape.points, n = p.count
        for i in 0..<n {
            let a = p[(i + n - 1) % n], b = p[i], c = p[(i + 1) % n], d = p[(i + 2) % n]
            for s in 0..<Self.steps {
                let t = Float(s) / Float(Self.steps)
                let linear = (c - a) * t
                let square = (2 * a - 5 * b + 4 * c - d) * (t * t)
                let cube = (3 * b - a - 3 * c + d) * (t * t * t)
                outline.append(0.5 * (2 * b + linear + square + cube))
            }
        }
        marginRange = (shape.margin.lowerBound * Self.steps)..<(shape.margin.upperBound * Self.steps)

        var arc: [Float] = [0]
        for i in marginRange { arc.append(arc.last! + simd_distance(outline[i], outline[i + 1])) }
        marginLength = arc.last!
        let fractions: [Float] = hind ? [0.02, 0.16, 0.30, 0.44, 0.57, 0.70, 0.83, 0.97] : [0, 0.10, 0.22, 0.37, 0.53, 0.69, 0.85, 1]
        ends = fractions.map { $0 * marginLength }

        // Draw the edge in between veins before the veins are strung to it.
        if shape.scallop > 0 {
            let straight = outline
            for (k, i) in marginRange.enumerated() {
                let s = arc[k]
                guard let e = ends.lastIndex(where: { $0 <= s }), e + 1 < ends.count else { continue }
                let w = (s - ends[e]) / (ends[e + 1] - ends[e])
                let along = simd_normalize(straight[i + 1] - straight[max(i - 1, 0)])
                outline[i] -= SIMD2(-along.y, along.x) * (shape.scallop * sin(.pi * w))
            }
        }

        let edge = Array(outline[marginRange.lowerBound...marginRange.upperBound])
        func margin(_ f: Float) -> SIMD2<Float> {
            let s = min(max(f, 0), 1) * marginLength
            let k = min(max((arc.firstIndex { $0 >= s } ?? arc.count - 1), 1), arc.count - 1)
            return simd_mix(edge[k - 1], edge[k], SIMD2(repeating: (s - arc[k - 1]) / max(arc[k] - arc[k - 1], 1e-5)))
        }
        func costa(_ f: Float) -> SIMD2<Float> {
            let x = f * Float(marginRange.lowerBound)
            let k = min(Int(x), marginRange.lowerBound - 1)
            return simd_mix(outline[k], outline[k + 1], SIMD2(repeating: x - Float(k)))
        }
        func quad(_ a: SIMD2<Float>, _ c: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> SIMD2<Float> {
            let u = 1 - t
            return a * (u * u) + c * (2 * u * t) + b * (t * t)
        }
        let root = SIMD2<Float>(0.01, hind ? -0.005 : -0.015)
        /// A vein from a to b, bowed to one side by `bow` of its length.
        func bend(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ bow: Float) -> SIMD2<Float> {
            let d = b - a
            return (a + b) / 2 + SIMD2(-d.y, d.x) * bow
        }
        func vein(_ a: SIMD2<Float>, _ b: SIMD2<Float>, bow: Float, _ wa: Float, _ wb: Float) {
            let c = bend(a, b, bow), pieces = 8
            for i in 0..<pieces {
                let t0 = Float(i) / Float(pieces), t1 = Float(i + 1) / Float(pieces)
                let q0 = quad(a, c, b, t0), q1 = quad(a, c, b, t1)
                veins.append(SIMD4(q0.x, q0.y, q1.x, q1.y))
                veinWidths.append(SIMD2(wa + (wb - wa) * t0, wa + (wb - wa) * t1))
            }
        }
        if hind {
            let top = root + (margin(0.20) - root) * 0.50, bottom = root + (margin(0.60) - root) * 0.50
            vein(root, margin(0.02), bow: 0.14, 0.006, 0.003)
            vein(root, top, bow: 0.10, 0.007, 0.005)
            vein(root, bottom, bow: -0.08, 0.007, 0.005)
            vein(top, bottom, bow: -0.18, 0.003, 0.003)
            vein(root + (top - root) * 0.72, margin(0.16), bow: 0.08, 0.005, 0.003)
            vein(top, margin(0.30), bow: 0.05, 0.005, 0.003)
            vein(simd_mix(top, bottom, SIMD2(repeating: 0.5)), margin(0.44), bow: 0.02, 0.005, 0.003)
            vein(bottom, margin(0.57), bow: -0.03, 0.005, 0.003)
            vein(quad(root, bend(root, bottom, -0.08), bottom, 0.84), margin(0.70), bow: -0.05, 0.005, 0.003)
            vein(quad(root, bend(root, bottom, -0.08), bottom, 0.55), margin(0.83), bow: -0.05, 0.005, 0.003)
            vein(root, margin(0.97), bow: -0.05, 0.005, 0.003)
        } else {
            let top = root + (costa(0.94) - root) * 0.56 + SIMD2(0.02, -0.035)
            let bottom = root + (margin(0.60) - root) * 0.55
            let upper = bend(root, top, 0.05), lower = bend(root, bottom, -0.05)
            vein(root + SIMD2(0, 0.01), costa(0.62), bow: 0.05, 0.007, 0.004)
            vein(root, top, bow: 0.05, 0.008, 0.005)
            vein(root, bottom, bow: -0.05, 0.007, 0.005)
            vein(top, bottom, bow: -0.16, 0.003, 0.003)
            vein(quad(root, upper, top, 0.74), costa(0.78), bow: 0.03, 0.005, 0.003)
            vein(quad(root, upper, top, 0.92), costa(0.90), bow: 0.03, 0.005, 0.003)
            vein(top, margin(0), bow: 0.03, 0.005, 0.003)
            vein(top, margin(0.10), bow: 0, 0.005, 0.003)
            vein(top, margin(0.22), bow: -0.05, 0.005, 0.003)
            vein(simd_mix(top, bottom, SIMD2(repeating: 0.5)), margin(0.37), bow: -0.03, 0.005, 0.003)
            vein(bottom, margin(0.53), bow: 0.02, 0.005, 0.003)
            vein(quad(root, lower, bottom, 0.84), margin(0.69), bow: 0.03, 0.005, 0.003)
            vein(quad(root, lower, bottom, 0.56), margin(0.85), bow: 0.04, 0.005, 0.003)
            vein(root, margin(1), bow: -0.03, 0.006, 0.003)
        }

        var low = outline[0], high = outline[0]
        for q in outline { low = simd_min(low, q); high = simd_max(high, q) }
        origin = low - Self.padding
        extent = high - low + 2 * Self.padding
    }
}
