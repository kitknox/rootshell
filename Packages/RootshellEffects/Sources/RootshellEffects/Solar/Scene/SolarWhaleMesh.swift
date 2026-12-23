// SolarWhaleMesh.swift
// rootshell
// A humpback, 13.5 m long. Every vertex hangs off the spine at a fraction
// from snout (0) to flukes (1); the vertex shader lays the spine along a pose.

import Foundation

nonisolated struct SolarWhaleVertex: Sendable {
    var place: SIMD4<Float>    // spine fraction, then forward, up, right offsets (m)
    var normal: SIMD4<Float>   // forward, up, right; part: 0 body, 1 flipper, 2 flukes, 3 dorsal fin
    var detail: SIMD4<Float>   // surface coordinates (m around, m along), white pigment, angle from the belly or reach along a fin
}

nonisolated struct SolarWhaleMesh: Sendable {
    static let length: Float = 13.5
    /// Spine stations in a pose.
    static let stations = 24
    private(set) var vertices: [SolarWhaleVertex] = []
    private(set) var indices: [UInt16] = []

    private struct Profile { var s: Float, width: Float, top: Float, bottom: Float }
    private static let profile = [
        Profile(s: 0.000, width: 0.10, top: 0.05, bottom: 0.12), Profile(s: 0.012, width: 0.36, top: 0.12, bottom: 0.34),
        Profile(s: 0.040, width: 0.62, top: 0.20, bottom: 0.58), Profile(s: 0.090, width: 0.86, top: 0.32, bottom: 0.88),
        Profile(s: 0.150, width: 1.04, top: 0.50, bottom: 1.14), Profile(s: 0.180, width: 1.12, top: 0.68, bottom: 1.25),
        Profile(s: 0.240, width: 1.28, top: 0.90, bottom: 1.42), Profile(s: 0.330, width: 1.44, top: 1.10, bottom: 1.52),
        Profile(s: 0.430, width: 1.42, top: 1.16, bottom: 1.42), Profile(s: 0.540, width: 1.22, top: 1.08, bottom: 1.14),
        Profile(s: 0.640, width: 0.94, top: 0.94, bottom: 0.86), Profile(s: 0.740, width: 0.62, top: 0.74, bottom: 0.62),
        Profile(s: 0.830, width: 0.38, top: 0.56, bottom: 0.46), Profile(s: 0.910, width: 0.22, top: 0.42, bottom: 0.36),
        Profile(s: 0.965, width: 0.16, top: 0.26, bottom: 0.24), Profile(s: 1.000, width: 0.13, top: 0.10, bottom: 0.10),
    ]

    private static func section(_ s: Float) -> Profile {
        let i = min(max(profile.firstIndex { $0.s >= s } ?? profile.count - 1, 1), profile.count - 1)
        func at(_ k: Int) -> Profile { profile[min(max(k, 0), profile.count - 1)] }
        let a = at(i - 1), b = at(i), t = (s - a.s) / max(b.s - a.s, 1e-5)
        // Monotone-ish cubic, so the outline has no corners.
        func curve(_ v: (Profile) -> Float) -> Float {
            let p0 = v(at(i - 2)), p1 = v(a), p2 = v(b), p3 = v(at(i + 1))
            let span = b.s - a.s
            let m1 = i >= 2 ? (p2 - p0) / (b.s - at(i - 2).s) * span : (p2 - p1)
            let m2 = i + 1 < profile.count ? (p3 - p1) / (at(i + 1).s - a.s) * span : (p2 - p1)
            let t2 = t * t, t3 = t2 * t
            return (2 * t3 - 3 * t2 + 1) * p1 + (t3 - 2 * t2 + t) * m1 + (-2 * t3 + 3 * t2) * p2 + (t3 - t2) * m2
        }
        return Profile(s: s, width: max(curve(\.width), 0.02), top: max(curve(\.top), 0.02), bottom: max(curve(\.bottom), 0.02))
    }

    init() {
        body()
        dorsal()
        for side: Float in [1, -1] { flipper(side); fluke(side) }
    }

    private mutating func add(_ v: SolarWhaleVertex) -> UInt16 { vertices.append(v); return UInt16(vertices.count - 1) }
    private mutating func quad(_ a: UInt16, _ b: UInt16, _ c: UInt16, _ d: UInt16) { indices += [a, b, c, a, c, d] }

    private mutating func body() {
        let rings = 84, sides = 40
        var previous: [UInt16] = []
        for r in 0...rings {
            let u = Float(r) / Float(rings), s = u < 0.12 ? u * u / 0.12 * 0.75 + u * 0.25 : u
            let p = Self.section(s), q = Self.section(min(s + 0.004, 1)), o = Self.section(max(s - 0.004, 0))
            var row: [UInt16] = []
            func point(_ p: Profile, _ a: Float) -> SIMD2<Float> {
                let c = cos(a), n = sin(a)
                // Slightly square shoulders, a keel along the tail stock.
                let sharp: Float = p.s > 0.7 ? 1.15 : 0.92
                let y = (c > 0 ? p.top : p.bottom) * (c < 0 ? -1 : 1) * pow(abs(c), sharp)
                var x = p.width * (n < 0 ? -1 : 1) * pow(abs(n), 0.92)
                // The jaw is wider than the rostrum that sits on it.
                if p.s < 0.2, c > 0 { x *= 1 - 0.30 * c * (1 - p.s / 0.2) }
                return SIMD2(x, y)
            }
            for i in 0...sides {
                let a = Float(i) / Float(sides) * 2 * .pi
                let here = point(p, a), next = point(p, a + 0.02), back = point(p, a - 0.02)
                let along = (point(q, a) - point(o, a)) / max((q.s - o.s) * Self.length, 1e-4)
                let around = next - back
                var n = SIMD3<Float>(0, around.x, -around.y)
                if n.y * here.y + n.z * here.x < 0 { n = -n }
                n = n.normalized
                // Toward the tail is backward along the spine.
                let slope = along.y * n.y + along.x * n.z
                n = SIMD3(slope, n.y, n.z).normalized
                let belly = min(max((-cos(a) - 0.42) / 0.35, 0), 1) * (1 - SolarWhaleMesh.step(0.42, 0.66, s))
                row.append(add(SolarWhaleVertex(place: SIMD4(s, 0, here.y, here.x), normal: solarV4(n, 0),
                                                detail: SIMD4((a - .pi) * max(p.width, 0.3), s * Self.length, belly, a - .pi))))
            }
            if !previous.isEmpty { for i in 0..<sides { quad(previous[i], previous[i + 1], row[i + 1], row[i]) } }
            previous = row
        }
    }

    private static func step(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// A lens-section fin: `outline` gives leading and trailing edges along it.
    private mutating func fin(rows: Int, columns: Int, part: Float, thickness: Float, place: (Float, Float, Float) -> (SIMD4<Float>, SIMD3<Float>), white: (Float, Float) -> Float) {
        for face: Float in [1, -1] {
            var previous: [UInt16] = []
            for r in 0...rows {
                let t = Float(r) / Float(rows)
                var row: [UInt16] = []
                for c in 0...columns {
                    let v = Float(c) / Float(columns)
                    let profile = (v * (1 - v) * 4).squareRoot() * (1 - v * 0.35) * thickness * (1 - t * 0.75)
                    let (p, n) = place(t, v, profile * face)
                    let edge = 1 - 2 * v
                    var normal = n * face
                    normal.x += edge * 0.55
                    row.append(add(SolarWhaleVertex(place: p, normal: solarV4(normal.normalized, part), detail: SIMD4(v, t, white(t, face), t))))
                }
                if !previous.isEmpty { for c in 0..<columns { quad(previous[c], previous[c + 1], row[c + 1], row[c]) } }
                previous = row
            }
        }
    }

    private mutating func dorsal() {
        fin(rows: 8, columns: 8, part: 3, thickness: 0.07, place: { t, v, depth in
            let chord = 0.95 * (1 - t) * (1 - 0.3 * t) + 0.06
            let lead = 0.30 - t * 0.72 - t * t * 0.25
            return (SIMD4(0.655, lead - chord * v, 0.86 + t * 0.44, depth), SIMD3(0, 0.1, 1))
        }, white: { _, _ in 0 })
    }

    private mutating func flipper(_ side: Float) {
        // A third of the body long, knobbed along the leading edge.
        fin(rows: 22, columns: 8, part: 1, thickness: 0.13, place: { t, v, depth in
            let knob = 0.075 * max(0, sin(t * 31)) * Self.step(0.15, 0.35, t) * (1 - v) * (1 - v)
            let chord = (0.62 + 0.46 * sin(min(t * 1.7, 1) * .pi * 0.5) - 0.86 * t * t) * (t > 0.92 ? 1 - (t - 0.92) * 7 : 1)
            let lead = 0.32 - 0.55 * t * t + knob
            return (SIMD4(0.265, lead - chord * v, -0.62 + depth, (0.98 + t * 4.1) * side), SIMD3(0, 1, 0))
        }, white: { t, face in face < 0 ? 0.95 : 0.35 + 0.35 * t })
    }

    private mutating func fluke(_ side: Float) {
        fin(rows: 20, columns: 9, part: 2, thickness: 0.10, place: { t, v, depth in
            let reach = t * 2.25
            // Swept leading edge, S-curved trailing edge, a notch in the middle.
            let lead = 0.30 - 0.95 * pow(t, 1.25) - 0.22 * t * t
            let ragged = 0.022 * sin(t * 47) + 0.014 * sin(t * 83 + 1)
            let trail = -0.86 + 0.24 * exp(-t * 14) - 0.36 * sin(t * .pi * 0.92) * 0.55 - 0.34 * t * t + ragged
            let tip = min(trail, lead - 0.02)
            let curl = 0.10 * t * t
            return (SIMD4(1, lead + (tip - lead) * v, curl + depth, reach * side), SIMD3(0, 1, 0))
        }, white: { t, face in face < 0 ? 0.75 : 0 })
    }
}
