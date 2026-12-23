// SolarBirdMesh.swift
// rootshell
// Builds the three seabirds as jointed meshes. Rest frame: x toward the bill,
// y up, z out along the right wing, in metres. The vertex shader bends wing
// vertices along the pose's stations.

import Foundation

nonisolated enum SeabirdSpecies: Int, CaseIterable, Sendable {
    case pelican, gull, cormorant
}

nonisolated struct SolarBirdVertex: Sendable {
    /// xyz in the rest pose, span fraction on the wings or -1. Wing heights are
    /// measured from the wing itself, which the pose places.
    var position: SIMD4<Float>
    var normal: SIMD4<Float>     // xyz, wing side (+1 right, -1 left)
    var color: SIMD4<Float>      // linear albedo, light let through
}

nonisolated struct SolarMeshRange: Sendable {
    var indexStart: Int
    var indexCount: Int
}

nonisolated struct SolarBirdMeshes: Sendable {
    /// Wing stations in a pose, evenly spaced from shoulder to tip.
    static let stations = 12

    /// Shoulder offset, wing length, and height of the wing on the body, in metres.
    static func shoulder(_ species: SeabirdSpecies) -> SIMD3<Float> {
        switch species {
        case .pelican: SIMD3(0.085, 0.99, 0.045)
        case .gull: SIMD3(0.050, 0.635, 0.028)
        case .cormorant: SIMD3(0.055, 0.545, 0.030)
        }
    }
    private(set) var vertices: [SolarBirdVertex] = []
    private(set) var indices: [UInt16] = []
    private(set) var ranges: [SolarMeshRange] = []

    init() {
        for species in SeabirdSpecies.allCases {
            let start = indices.count
            Builder(species: species, mesh: &self).build()
            ranges.append(SolarMeshRange(indexStart: start, indexCount: indices.count - start))
        }
    }

    fileprivate mutating func add(_ v: SolarBirdVertex) -> UInt16 { vertices.append(v); return UInt16(vertices.count - 1) }
    fileprivate mutating func quad(_ a: UInt16, _ b: UInt16, _ c: UInt16, _ d: UInt16) { indices += [a, b, c, a, c, d] }

    private struct Builder {
        typealias V3 = SIMD3<Float>
        let species: SeabirdSpecies
        var mesh: UnsafeMutablePointer<SolarBirdMeshes>
        let anatomy: Anatomy

        init(species: SeabirdSpecies, mesh: UnsafeMutablePointer<SolarBirdMeshes>) {
            self.species = species
            self.mesh = mesh
            anatomy = Anatomy.of(species)
        }

        func build() {
            body()
            tail()
            for side: Float in [1, -1] { wing(side) }
        }

        /// Rings along the body from tail to bill tip.
        private func body() {
            let sides = 12
            var previous: [UInt16] = []
            let rings = anatomy.rings
            for (r, ring) in rings.enumerated() {
                let before = rings[max(r - 1, 0)], after = rings[min(r + 1, rings.count - 1)]
                let slope = (after.width - before.width) / max(after.x - before.x, 1e-4)
                var row: [UInt16] = []
                for i in 0...sides {
                    let a = Float(i) / Float(sides) * 2 * .pi
                    let up = cos(a), out = sin(a)
                    let y = ring.y + (up > 0 ? ring.top : ring.bottom) * up
                    let n = V3(-slope, up / max(up > 0 ? ring.top : ring.bottom, 1e-3) * ring.width, out).normalized
                    row.append(mesh.pointee.add(SolarBirdVertex(position: SIMD4(ring.x, y, ring.width * out, -1), normal: solarV4(n, 0),
                                                                color: solarV4(anatomy.bodyColor(ring, up), 0))))
                }
                if !previous.isEmpty {
                    for i in 0..<sides { mesh.pointee.quad(previous[i], previous[i + 1], row[i + 1], row[i]) }
                }
                previous = row
            }
        }

        private func tail() {
            let t = anatomy.tail
            let feathers = 7
            for f in 0..<feathers {
                let u = Float(f) / Float(feathers - 1) * 2 - 1
                let angle = u * t.spread
                let length = t.length * (1 - t.wedge * abs(u))
                let dir = V3(-cos(angle), 0, sin(angle)), across = V3(-dir.z, 0, dir.x)
                let base = V3(t.x, t.y, 0) + across * u * t.root * 0.5
                blade(from: base, along: dir * length, across: across * t.root * 0.42, lift: 0.004 * (1 - abs(u)), span: -1, side: 0,
                      color: t.color, tip: t.tipColor, through: anatomy.translucency)
            }
        }

        /// One feather: a narrow leaf with a rounded end.
        private func blade(from base: V3, along: V3, across: V3, lift: Float, span: Float, spanEnd: Float? = nil, side: Float,
                           color: V3, tip: V3, through: Float) {
            let steps = 5
            var last: (UInt16, UInt16)?
            for i in 0...steps {
                let t = Float(i) / Float(steps)
                let width = i == steps ? 0.18 : (0.72 + 0.28 * sin(t * .pi * 0.75)) * (t > 0.7 ? 1 - (t - 0.7) * 1.3 : 1)
                let c = base + along * t + V3(0, lift, 0)
                let shade = color + (tip - color) * min(max((t - 0.35) / 0.4, 0), 1)
                let s = spanEnd.map { span + ($0 - span) * t } ?? span
                let n = V3(0, 1, 0)
                let a = mesh.pointee.add(SolarBirdVertex(position: solarV4(c - across * width, s), normal: solarV4(n, side), color: solarV4(shade * 0.92, through)))
                let b = mesh.pointee.add(SolarBirdVertex(position: solarV4(c + across * width, s), normal: solarV4(n, side), color: solarV4(shade, through)))
                if let last { mesh.pointee.quad(last.0, last.1, b, a) }
                last = (a, b)
            }
        }

        private func wing(_ side: Float) {
            let w = anatomy.wing
            let rows = 15, columns = 6
            // The arm and its secondaries, one cambered sheet out past the wrist.
            var previous: [UInt16] = []
            for r in 0...rows {
                let t = Float(r) / Float(rows) * w.sheetEnd
                var row: [UInt16] = []
                let lead = w.leading(t), trail = w.trailing(t)
                for c in 0...columns {
                    let v = Float(c) / Float(columns)
                    // Scalloped trailing edge: the ends of the secondaries.
                    let scallop = c == columns ? 0.010 * w.span * (r % 2 == 0 ? 1 : -0.4) : 0
                    let x = lead + (trail - lead) * v - scallop
                    let camber = sin(min(v * 1.25, 1) * .pi) * w.camber * (1 - t * 0.6)
                    let slope = cos(min(v * 1.25, 1) * .pi) * w.camber * .pi * 1.25 * (1 - t * 0.6) / max(lead - trail, 0.01)
                    let n = V3(slope, 1, 0).normalized
                    let color = w.color(t, v)
                    row.append(mesh.pointee.add(SolarBirdVertex(position: SIMD4(x, camber, (w.root + t * w.span) * side, t),
                                                                normal: solarV4(n, side), color: solarV4(color, v < 0.35 ? 0 : anatomy.translucency))))
                }
                if !previous.isEmpty { for c in 0..<columns { mesh.pointee.quad(previous[c], previous[c + 1], row[c + 1], row[c]) } }
                previous = row
            }
            // Primaries fan from the hand; long wings close them, broad ones finger.
            for f in 0..<w.primaries {
                let u = Float(f) / Float(w.primaries - 1)
                let startT = w.sheetEnd * (0.70 + 0.27 * u)
                let lead = w.leading(startT), trail = w.trailing(startT)
                let base = V3(lead + (trail - lead) * (0.80 - 0.62 * u), 0.002 * Float(f), (w.root + startT * w.span) * side)
                let endT = w.tipSpan(u)
                let endX = w.tipX(u)
                let along = V3(endX - base.x, 0, (w.root + endT * w.span) * side - base.z)
                let dir = along.normalized
                blade(from: base, along: along, across: V3(-dir.z, 0, dir.x) * w.featherWidth, lift: 0.0015 * Float(f), span: startT, spanEnd: endT,
                      side: side, color: w.color(startT, 0.8), tip: w.tipColor(u), through: anatomy.translucency * 0.7)
            }
        }
    }

    fileprivate struct Ring {
        var x: Float, y: Float, width: Float, top: Float, bottom: Float
        var part = Part.body
        enum Part { case body, neck, head, bill }
    }
    fileprivate struct Tail { var x: Float, y: Float, length: Float, root: Float, spread: Float, wedge: Float, color: SIMD3<Float>, tipColor: SIMD3<Float> }
    fileprivate struct Wing {
        var shoulder: SIMD3<Float>, camber: Float
        /// Leading and trailing edges as x at evenly spaced span fractions.
        var lead: [Float], trail: [Float]
        var sheetEnd: Float, primaries: Int, featherWidth: Float
        /// Tip feather ends: span and x of the innermost and outermost.
        var inner: SIMD2<Float>, outer: SIMD2<Float>
        var bulge: Float
        var cover: SIMD3<Float>, flight: SIMD3<Float>, tip: SIMD3<Float>

        var root: Float { shoulder.x }
        var span: Float { shoulder.y }

        private func along(_ a: [Float], _ t: Float) -> Float {
            let p = min(max(t, 0), 1) * Float(a.count - 1), i = min(Int(p), a.count - 2)
            let f = p - Float(i), s = f * f * (3 - 2 * f)
            return a[i] + (a[i + 1] - a[i]) * (0.5 * f + 0.5 * s)
        }
        func leading(_ t: Float) -> Float { along(lead, t) }
        func trailing(_ t: Float) -> Float { along(trail, t) }
        func tipSpan(_ u: Float) -> Float { inner.x + (outer.x - inner.x) * pow(u, 0.62) }
        func tipX(_ u: Float) -> Float { inner.y + (outer.y - inner.y) * u + bulge * sin(u * .pi) }
        func color(_ t: Float, _ v: Float) -> SIMD3<Float> {
            let f = min(max((v - 0.42) / 0.2, 0), 1)
            let base = cover + (flight - cover) * f
            let out = min(max((t - 0.62) / 0.3, 0), 1)
            return base + (tip - base) * out * f
        }
        func tipColor(_ u: Float) -> SIMD3<Float> { flight + (tip - flight) * min(max(u * 2.2, 0), 1) }
    }
    fileprivate struct Anatomy {
        var rings: [Ring], tail: Tail, wing: Wing, translucency: Float
        var back: SIMD3<Float>, belly: SIMD3<Float>, head: SIMD3<Float>, bill: SIMD3<Float>, neck: SIMD3<Float>

        func bodyColor(_ r: Ring, _ up: Float) -> SIMD3<Float> {
            let k = min(max(up * 1.6 + 0.35, 0), 1)
            switch r.part {
            case .body: return belly + (back - belly) * k
            case .neck: return neck
            case .head: return head
            case .bill: return bill * (up < -0.2 ? 0.75 : 1)
            }
        }

        static func of(_ species: SeabirdSpecies) -> Anatomy {
            switch species {
            case .pelican:
                // Brown pelican: neck folded back on the shoulders, the long bill resting on it.
                return Anatomy(
                    rings: [Ring(x: -0.44, y: 0.000, width: 0.012, top: 0.010, bottom: 0.010), Ring(x: -0.36, y: 0.004, width: 0.066, top: 0.044, bottom: 0.052),
                            Ring(x: -0.22, y: 0.000, width: 0.122, top: 0.088, bottom: 0.112), Ring(x: -0.05, y: 0.000, width: 0.146, top: 0.112, bottom: 0.138),
                            Ring(x: 0.10, y: 0.006, width: 0.136, top: 0.116, bottom: 0.130), Ring(x: 0.19, y: 0.030, width: 0.102, top: 0.108, bottom: 0.120),
                            Ring(x: 0.245, y: 0.070, width: 0.066, top: 0.082, bottom: 0.112, part: .neck), Ring(x: 0.290, y: 0.112, width: 0.052, top: 0.056, bottom: 0.088, part: .head),
                            Ring(x: 0.340, y: 0.122, width: 0.047, top: 0.043, bottom: 0.066, part: .head), Ring(x: 0.385, y: 0.112, width: 0.034, top: 0.024, bottom: 0.062, part: .bill),
                            Ring(x: 0.48, y: 0.090, width: 0.027, top: 0.012, bottom: 0.056, part: .bill), Ring(x: 0.60, y: 0.062, width: 0.022, top: 0.009, bottom: 0.032, part: .bill),
                            Ring(x: 0.71, y: 0.040, width: 0.015, top: 0.007, bottom: 0.012, part: .bill), Ring(x: 0.745, y: 0.030, width: 0.003, top: 0.004, bottom: 0.009, part: .bill)],
                    tail: Tail(x: -0.36, y: 0.012, length: 0.17, root: 0.12, spread: 0.55, wedge: 0.12, color: SIMD3(0.105, 0.088, 0.075), tipColor: SIMD3(0.070, 0.060, 0.052)),
                    wing: Wing(shoulder: SolarBirdMeshes.shoulder(.pelican), camber: 0.034,
                               lead: [0.10, 0.155, 0.205, 0.215, 0.165, 0.10, 0.03], trail: [-0.225, -0.235, -0.225, -0.205, -0.20, -0.18, -0.16],
                               sheetEnd: 0.74, primaries: 9, featherWidth: 0.026, inner: SIMD2(0.70, -0.31), outer: SIMD2(1.0, -0.015), bulge: -0.055,
                               cover: SIMD3(0.170, 0.145, 0.122), flight: SIMD3(0.080, 0.070, 0.062), tip: SIMD3(0.034, 0.030, 0.028)),
                    translucency: 0.10, back: SIMD3(0.165, 0.140, 0.118), belly: SIMD3(0.072, 0.060, 0.052), head: SIMD3(0.55, 0.50, 0.38),
                    bill: SIMD3(0.30, 0.25, 0.20), neck: SIMD3(0.20, 0.13, 0.085))
            case .gull:
                // Western gull: white body, slate mantle, black wingtips, long narrow hand.
                return Anatomy(
                    rings: [Ring(x: -0.25, y: 0.004, width: 0.008, top: 0.008, bottom: 0.008), Ring(x: -0.19, y: 0.004, width: 0.034, top: 0.026, bottom: 0.028),
                            Ring(x: -0.09, y: 0.000, width: 0.058, top: 0.044, bottom: 0.054), Ring(x: 0.02, y: 0.000, width: 0.068, top: 0.052, bottom: 0.062),
                            Ring(x: 0.11, y: 0.006, width: 0.058, top: 0.048, bottom: 0.052), Ring(x: 0.175, y: 0.016, width: 0.040, top: 0.036, bottom: 0.038, part: .head),
                            Ring(x: 0.225, y: 0.022, width: 0.035, top: 0.034, bottom: 0.033, part: .head), Ring(x: 0.262, y: 0.019, width: 0.024, top: 0.022, bottom: 0.022, part: .head),
                            Ring(x: 0.282, y: 0.014, width: 0.010, top: 0.010, bottom: 0.011, part: .bill), Ring(x: 0.325, y: 0.010, width: 0.007, top: 0.007, bottom: 0.009, part: .bill),
                            Ring(x: 0.342, y: 0.003, width: 0.002, top: 0.003, bottom: 0.004, part: .bill)],
                    tail: Tail(x: -0.19, y: 0.006, length: 0.145, root: 0.075, spread: 0.36, wedge: 0.03, color: SIMD3(0.74, 0.75, 0.76), tipColor: SIMD3(0.72, 0.73, 0.74)),
                    wing: Wing(shoulder: SolarBirdMeshes.shoulder(.gull), camber: 0.022,
                               lead: [0.075, 0.115, 0.150, 0.150, 0.105, 0.045, -0.03], trail: [-0.090, -0.090, -0.075, -0.060, -0.075, -0.095, -0.12],
                               sheetEnd: 0.76, primaries: 8, featherWidth: 0.0155, inner: SIMD2(0.68, -0.135), outer: SIMD2(1.0, -0.115), bulge: -0.018,
                               cover: SIMD3(0.215, 0.235, 0.265), flight: SIMD3(0.330, 0.350, 0.375), tip: SIMD3(0.022, 0.022, 0.026)),
                    translucency: 0.34, back: SIMD3(0.30, 0.32, 0.35), belly: SIMD3(0.76, 0.77, 0.78), head: SIMD3(0.78, 0.78, 0.78),
                    bill: SIMD3(0.62, 0.42, 0.05), neck: SIMD3(0.78, 0.78, 0.78))
            case .cormorant:
                // Brandt's cormorant: long outstretched neck, long tail, glossy black.
                return Anatomy(
                    rings: [Ring(x: -0.31, y: -0.006, width: 0.008, top: 0.008, bottom: 0.008), Ring(x: -0.24, y: -0.004, width: 0.036, top: 0.028, bottom: 0.030),
                            Ring(x: -0.13, y: -0.002, width: 0.066, top: 0.048, bottom: 0.060), Ring(x: 0.00, y: 0.000, width: 0.076, top: 0.056, bottom: 0.066),
                            Ring(x: 0.10, y: 0.004, width: 0.062, top: 0.050, bottom: 0.054), Ring(x: 0.175, y: 0.004, width: 0.036, top: 0.032, bottom: 0.036, part: .neck),
                            Ring(x: 0.25, y: 0.000, width: 0.026, top: 0.024, bottom: 0.026, part: .neck), Ring(x: 0.33, y: 0.010, width: 0.024, top: 0.022, bottom: 0.024, part: .neck),
                            Ring(x: 0.40, y: 0.026, width: 0.024, top: 0.022, bottom: 0.022, part: .neck), Ring(x: 0.445, y: 0.032, width: 0.027, top: 0.024, bottom: 0.024, part: .head),
                            Ring(x: 0.485, y: 0.030, width: 0.018, top: 0.016, bottom: 0.020, part: .head), Ring(x: 0.505, y: 0.027, width: 0.009, top: 0.008, bottom: 0.012, part: .bill),
                            Ring(x: 0.565, y: 0.022, width: 0.006, top: 0.006, bottom: 0.007, part: .bill), Ring(x: 0.578, y: 0.013, width: 0.002, top: 0.003, bottom: 0.006, part: .bill)],
                    tail: Tail(x: -0.24, y: -0.002, length: 0.20, root: 0.080, spread: 0.30, wedge: 0.22, color: SIMD3(0.018, 0.019, 0.023), tipColor: SIMD3(0.014, 0.014, 0.017)),
                    wing: Wing(shoulder: SolarBirdMeshes.shoulder(.cormorant), camber: 0.024,
                               lead: [0.085, 0.110, 0.132, 0.130, 0.095, 0.05, 0.0], trail: [-0.120, -0.122, -0.112, -0.100, -0.100, -0.10, -0.10],
                               sheetEnd: 0.72, primaries: 8, featherWidth: 0.0180, inner: SIMD2(0.68, -0.155), outer: SIMD2(1.0, -0.040), bulge: -0.030,
                               cover: SIMD3(0.030, 0.032, 0.036), flight: SIMD3(0.018, 0.018, 0.022), tip: SIMD3(0.012, 0.012, 0.015)),
                    translucency: 0.05, back: SIMD3(0.026, 0.028, 0.033), belly: SIMD3(0.018, 0.019, 0.022), head: SIMD3(0.022, 0.024, 0.030),
                    bill: SIMD3(0.10, 0.095, 0.09), neck: SIMD3(0.024, 0.026, 0.032))
            }
        }
    }
}
