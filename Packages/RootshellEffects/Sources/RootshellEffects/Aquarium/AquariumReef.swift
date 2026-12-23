// AquariumReef.swift
// rootshell
// Composes the reef for a destination: rock first, then whatever grows on each
// ledge, face and summit.

import Foundation
import simd

/// Fixed measurements the camera, reef and fish agree on.
nonisolated enum AquariumTank {
    static let floor: Float = -2.75
    static let eye = SIMD3<Float>(0, 1.9, 15.5)
    static let target = SIMD3<Float>(0, 0.55, -0.5)
    /// Distance from the eye to the plane where the tank's half extents are measured.
    static let focus: Float = 16.057
    static let halfHeight: Float = 4.5
    /// Open sand the finger-drawn rootshell hash needs: half width, back and front.
    static let mark = (halfWidth: Float(0.88), back: Float(-1.35), front: Float(2.7))
}

/// Where everything stands, for a tank of a given half width.
nonisolated struct AquariumReefLayout: Sendable {
    struct Colony: Sendable { var coral: AquariumCoral; var item: AquariumReefItem }
    /// A soft, swaying cluster: position, size, tentacle pattern and coloring.
    struct Polyp: Sendable { var position: SIMD3<Float>; var scale: Float; var pattern: Int; var tone: Int }

    let destination: AquariumDestination
    let halfWidth: Float
    /// Large forms get a dense mesh, small ones a lighter mesh.
    private(set) var large: [AquariumReefItem] = []
    private(set) var small: [AquariumReefItem] = []
    private(set) var colonies: [Colony] = []
    private(set) var foregroundRocks: [AquariumReefItem] = []
    private(set) var foreground: [Colony] = []
    /// The first is the clownfish's anemone.
    private(set) var polyps: [Polyp] = []
    /// Spheres around the reef for the fish to avoid: center and radius.
    private(set) var obstacles: [SIMD4<Float>] = []
    /// The three or four crevices that leak bubbles.
    private(set) var vents: [SIMD3<Float>] = []

    var anemone: SIMD3<Float> { polyps[0].position }

    private var random: AquariumRandom
    private let tones: Tones
    /// Ledges wait until all the rock is there, so growth can sit right on it.
    private struct Ledge { var role: Role; var position: SIMD3<Float>; var size: Float; var toward: Float }
    private var ledges: [Ledge] = []
    private var rocks: [AquariumRock] = []
    private var grown: [Growth: Int] = [:]
    private var side: Float = 1

    // MARK: Colors

    /// A pigment and the color of its growing edge, in linear light.
    typealias Pair = (base: SIMD3<Float>, tip: SIMD3<Float>)

    /// Each reef leans on two families of colors, with strays from the others.
    private struct Tones: Sendable {
        var family: Int, second: Int, crust: Int
        init(_ random: inout AquariumRandom) {
            family = Int(random.next() % 6)
            second = (family + 1 + Int(random.next() % 5)) % 6
            crust = Int(random.next() % 6)
        }
        func pick(_ list: [Pair], _ random: inout AquariumRandom) -> Pair {
            let ticket = random.unit(), any = Int(random.next() % UInt64(list.count))
            let i = ticket < 0.34 ? family : (ticket < 0.60 ? second : any)
            var pair = list[i % list.count]
            // No two colonies share an exact color.
            let shift = SIMD3(random.range(0.82, 1.20), random.range(0.84, 1.18), random.range(0.82, 1.20))
            pair.base *= shift; pair.tip *= shift
            return pair
        }
    }
    private static let branching: [Pair] = [
        (SIMD3(0.33, 0.21, 0.10), SIMD3(0.42, 0.52, 0.86)), (SIMD3(0.17, 0.26, 0.09), SIMD3(0.58, 0.82, 0.36)),
        (SIMD3(0.36, 0.20, 0.07), SIMD3(0.88, 0.68, 0.30)), (SIMD3(0.22, 0.10, 0.27), SIMD3(0.72, 0.42, 0.80)),
        (SIMD3(0.38, 0.13, 0.13), SIMD3(0.90, 0.52, 0.48)), (SIMD3(0.12, 0.17, 0.29), SIMD3(0.46, 0.68, 0.92))]
    private static let plates: [Pair] = [
        (SIMD3(0.28, 0.19, 0.09), SIMD3(0.62, 0.55, 0.30)), (SIMD3(0.19, 0.24, 0.09), SIMD3(0.56, 0.68, 0.30)),
        (SIMD3(0.44, 0.135, 0.05), SIMD3(0.80, 0.42, 0.20)), (SIMD3(0.27, 0.12, 0.25), SIMD3(0.66, 0.44, 0.70)),
        (SIMD3(0.36, 0.15, 0.13), SIMD3(0.84, 0.58, 0.50)), (SIMD3(0.10, 0.20, 0.20), SIMD3(0.40, 0.64, 0.64))]
    private static let fans: [Pair] = [
        (SIMD3(0.36, 0.035, 0.17), SIMD3(0.62, 0.12, 0.34)), (SIMD3(0.44, 0.33, 0.05), SIMD3(0.78, 0.64, 0.20)),
        (SIMD3(0.50, 0.17, 0.035), SIMD3(0.86, 0.46, 0.13)), (SIMD3(0.24, 0.06, 0.34), SIMD3(0.52, 0.26, 0.66)),
        (SIMD3(0.46, 0.040, 0.035), SIMD3(0.80, 0.20, 0.14)), (SIMD3(0.30, 0.24, 0.26), SIMD3(0.62, 0.56, 0.60))]
    private static let brains: [Pair] = [
        (SIMD3(0.36, 0.27, 0.12), SIMD3(0.050, 0.27, 0.11)), (SIMD3(0.24, 0.26, 0.10), SIMD3(0.16, 0.36, 0.08)),
        (SIMD3(0.40, 0.21, 0.13), SIMD3(0.060, 0.19, 0.155)), (SIMD3(0.30, 0.15, 0.24), SIMD3(0.10, 0.30, 0.16)),
        (SIMD3(0.42, 0.17, 0.12), SIMD3(0.38, 0.28, 0.08)), (SIMD3(0.23, 0.25, 0.27), SIMD3(0.07, 0.17, 0.26))]
    private static let tubes: [Pair] = [
        (SIMD3(0.25, 0.10, 0.34), SIMD3(0.46, 0.25, 0.56)), (SIMD3(0.52, 0.34, 0.05), SIMD3(0.78, 0.60, 0.17)),
        (SIMD3(0.56, 0.17, 0.035), SIMD3(0.82, 0.38, 0.13)), (SIMD3(0.40, 0.12, 0.25), SIMD3(0.70, 0.34, 0.48)),
        (SIMD3(0.48, 0.07, 0.05), SIMD3(0.74, 0.22, 0.15)), (SIMD3(0.16, 0.22, 0.36), SIMD3(0.38, 0.50, 0.68))]
    private static let barrels: [Pair] = [
        (SIMD3(0.27, 0.13, 0.10), SIMD3(0.44, 0.27, 0.20)), (SIMD3(0.30, 0.17, 0.09), SIMD3(0.50, 0.34, 0.19)),
        (SIMD3(0.26, 0.14, 0.17), SIMD3(0.46, 0.30, 0.33)), (SIMD3(0.22, 0.20, 0.14), SIMD3(0.42, 0.39, 0.28))]
    private static let leathers: [Pair] = [
        (SIMD3(0.40, 0.30, 0.19), SIMD3(0.70, 0.60, 0.42)), (SIMD3(0.24, 0.28, 0.13), SIMD3(0.56, 0.66, 0.32)),
        (SIMD3(0.44, 0.27, 0.13), SIMD3(0.82, 0.62, 0.34)), (SIMD3(0.31, 0.21, 0.28), SIMD3(0.64, 0.50, 0.60)),
        (SIMD3(0.45, 0.24, 0.20), SIMD3(0.82, 0.58, 0.48)), (SIMD3(0.27, 0.29, 0.26), SIMD3(0.60, 0.66, 0.60))]
    private static let clams: [Pair] = [
        (SIMD3(0.012, 0.09, 0.46), SIMD3(0.05, 0.48, 0.66)), (SIMD3(0.03, 0.24, 0.12), SIMD3(0.30, 0.62, 0.12)),
        (SIMD3(0.28, 0.13, 0.035), SIMD3(0.70, 0.46, 0.12)), (SIMD3(0.16, 0.035, 0.34), SIMD3(0.40, 0.24, 0.74)),
        (SIMD3(0.03, 0.15, 0.24), SIMD3(0.12, 0.62, 0.52)), (SIMD3(0.02, 0.05, 0.22), SIMD3(0.14, 0.30, 0.80))]
    private static let stars: [Pair] = [
        (SIMD3(0.46, 0.10, 0.030), SIMD3(0.70, 0.30, 0.10)), (SIMD3(0.030, 0.12, 0.44), SIMD3(0.10, 0.28, 0.62)),
        (SIMD3(0.42, 0.035, 0.040), SIMD3(0.62, 0.42, 0.30)), (SIMD3(0.32, 0.10, 0.28), SIMD3(0.58, 0.32, 0.46)),
        (SIMD3(0.48, 0.28, 0.06), SIMD3(0.28, 0.09, 0.04)), (SIMD3(0.28, 0.22, 0.15), SIMD3(0.50, 0.42, 0.30))]
    private static let crusts: [SIMD3<Float>] = [
        SIMD3(0.30, 0.075, 0.24), SIMD3(0.46, 0.13, 0.22), SIMD3(0.40, 0.12, 0.055), SIMD3(0.23, 0.10, 0.30),
        SIMD3(0.42, 0.075, 0.095), SIMD3(0.24, 0.20, 0.075)]

    private mutating func crust() -> SIMD3<Float> {
        Self.crusts[(random.unit() < 0.55 ? tones.crust : Int(random.next() % 6)) % Self.crusts.count]
    }

    // MARK: Sites

    init(destination: AquariumDestination, halfWidth: Float) {
        self.destination = destination
        self.halfWidth = halfWidth
        var random = AquariumRandom(seed: destination.seed)
        tones = Tones(&random)
        side = random.unit() < 0.5 ? -1 : 1
        self.random = random
        // The open floor, then the finely meshed patch that carries the rootshell hash.
        for patch: Float in [0, 1] {
            large.append(AquariumReefItem(model: matrix_identity_float4x4, shape: SIMD4(AquariumReefKind.sand.rawValue, patch, 0, 0), base: .one, accent: .zero))
        }
        let size = min(max(0.72 + halfWidth * 0.085, 0.88), 1.36) * self.random.range(0.94, 1.08)
        let reach = halfWidth * 0.68 + 0.42
        switch destination.site {
        case .garden: garden(reach, size)
        case .wall: wall(reach, size)
        case .arch: arch(reach, size)
        case .pinnacles: pinnacles(reach, size)
        case .forest: forest(reach, size)
        case .lagoon: lagoon(reach, size)
        }
        widen(from: reach + 5.4)
        growth()
        background()
        rubble()
        animals()
        glassFront()
        vents.removeAll { $0.z < -6 || abs($0.x) > halfWidth * (AquariumTank.eye.z - $0.z) / AquariumTank.focus * 0.96 }
        while vents.count < 3 { vents.append(at((vents.count.isMultiple(of: 2) ? -side : side) * reach, 0.5, -2.2 - Float(vents.count))) }
        if vents.count > 4 { vents = (0..<4).map { vents[$0 * vents.count / 4] } }
    }

    /// A point `up` above the seabed.
    private func at(_ x: Float, _ up: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, AquariumTank.floor + up, z) }

    /// A point `up` above the sand itself, for things too small to sink into a dune.
    private func resting(_ x: Float, _ up: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, AquariumSeabed.height(x, z) + up, z) }

    private mutating func garden(_ reach: Float, _ s: Float) {
        bommie(at(-side * reach, 0, random.range(-2.3, -1.8)), s, side: -side)
        shoulderReef(at(side * (reach + 0.1), 0, random.range(-3.0, -2.5)), s * 1.12, side: side)
        middle(count: 4, s, spread: 1)
    }

    /// Reef climbs one side out of sight; the other side is open blue.
    private mutating func wall(_ reach: Float, _ s: Float) {
        let edge = max(halfWidth * 0.40, 1.15)
        for row in 0..<4 {
            for column in 0..<3 {
                let x = side * (edge + Float(column) * 1.55 * s + Float(row) * 0.22 + random.range(-0.2, 0.2))
                let p = at(x, 0.15 + Float(row) * 1.34 * s, -2.1 - Float(column) * 0.25 - Float(row) * 0.42 + random.range(-0.25, 0.2))
                rock(p, SIMD3(random.range(1.15, 1.45), random.range(1.0, 1.25), random.range(1.0, 1.2)) * s)
                if column == 0 {
                    // Growth leans out from the face into the current.
                    mount(row == 0 ? .foot : .face, p + SIMD3(-side * 0.80, 0.42, 0.62) * s, s * random.range(0.8, 1.05), toward: -side)
                    if row < 3 { mount(row == 1 ? .shoulder : .top, p + SIMD3(-side * 0.10, 0.72, 0.80) * s, s * 0.82, toward: -side) }
                } else if row < 3 || column == 1 {
                    mount(row == 0 ? .shoulder : .face, p + SIMD3(-side * 0.25, 0.55, 0.85) * s, s * random.range(0.75, 1.0), toward: -side)
                }
            }
        }
        patch(at(-side * (reach + 0.4), 0, random.range(-4.4, -3.4)), s * 0.80, side: -side)
        middle(count: 2, s * 0.85, spread: 0.8)
    }

    /// A rock bridge in the middle distance, framed by low reef.
    private mutating func arch(_ reach: Float, _ s: Float) {
        let k = min(s, 0.62 + halfWidth * 0.10) * 1.06
        let center = SIMD2(side * halfWidth * random.range(0.04, 0.22), random.range(-5.6, -4.8))
        let span = 1.95 * k
        for leg: Float in [-1, 1] {
            let foot = at(center.x + leg * span, 0.35 * k, center.y)
            rock(foot, SIMD3(1.05, 1.10, 1.0) * k)
            rock(foot + SIMD3(leg * 0.12, 1.25, -0.1) * k, SIMD3(0.88, 1.0, 0.86) * k)
            mount(.face, foot + SIMD3(leg * 0.55, 0.95, 0.62) * k, k * 0.85, toward: leg)
            mount(.foot, foot + SIMD3(leg * 0.30, 0.15, 0.95) * k, k * 0.80, toward: leg)
        }
        for i in 0..<5 {
            let a = Float.pi * (0.86 - 0.18 * Float(i))
            let p = at(center.x + cos(a) * span * 1.02, (1.75 + sin(a) * 1.55) * k, center.y - 0.05)
            rock(p, SIMD3(0.86, 0.62, 0.80) * k * random.range(0.94, 1.12), hollow: true)
            if i == 1 || i == 3 { mount(.crown, p + SIMD3(0, 0.48, 0.10) * k, k * 0.95, toward: i == 1 ? -1 : 1) }
            if i == 2 { mount(.top, p + SIMD3(0.05, 0.46, 0.28) * k, k * 0.78, toward: side) }
        }
        if halfWidth > 4 {
            bommie(at(-side * (reach + 0.5), 0, random.range(-2.6, -2.1)), s * 0.80, side: -side)
            patch(at(side * (reach + 0.5), 0, random.range(-3.0, -2.2)), s * 0.95, side: side)
        } else {
            patch(at(-reach - 0.25, 0, -2.6), s * 0.72, side: -1)
            patch(at(reach + 0.35, 0, -2.9), s * 0.66, side: 1)
        }
    }

    private mutating func pinnacles(_ reach: Float, _ s: Float) {
        tower(at(-side * reach * 0.92, 0, random.range(-3.1, -2.6)), s * 0.92, levels: 4, side: -side)
        tower(at(side * (reach * 1.02 + 0.3), 0, random.range(-4.4, -3.8)), s * 1.10, levels: 5, side: side)
        if halfWidth > 4 {
            tower(at(side * halfWidth * 0.24, 0, random.range(-8.4, -7.6)), s * 1.02, levels: 4, side: side)
            patch(at(-side * halfWidth * 0.30, 0, -4.6), s * 0.66, side: -side)
            patch(at(side * (reach + 1.9), 0, -2.2), s * 0.72, side: side)
        } else {
            tower(at(side * 0.35, 0, -8.2), s * 0.90, levels: 4, side: side)
        }
        middle(count: 2, s * 0.8, spread: 1.1)
    }

    private mutating func forest(_ reach: Float, _ s: Float) {
        for i in 0..<(halfWidth > 4 ? 7 : 4) {
            let lean: Float = i.isMultiple(of: 2) ? -1 : 1
            let x = lean * (reach * random.range(0.72, 1.18) + Float(i / 2) * 0.45)
            let k = s * random.range(0.62, 1.12)
            let p = at(x, 0.18 * k, -1.9 - Float(i) * 0.72 + random.range(-0.3, 0.3))
            rock(p, SIMD3(1.30, random.range(0.72, 1.05), 1.10) * k, cover: random.range(0.35, 0.7))
            rock(p + SIMD3(lean * 0.95, -0.1, 0.35) * k, SIMD3(0.70, 0.55, 0.65) * k, cover: 0.5)
            mount(i == 0 ? .shoulder : (i % 3 == 0 ? .face : .foot), p + SIMD3(-lean * 0.42, 0.55, 0.66) * k, k * 0.82, toward: -lean)
            if i % 2 == 0 { mount(.top, p + SIMD3(lean * 0.25, 0.88, 0.05) * k, k * 0.72, toward: lean) }
        }
        middle(count: 2, s * 0.75, spread: 1)
    }

    private mutating func lagoon(_ reach: Float, _ s: Float) {
        let spots: [SIMD2<Float>] = halfWidth > 4
            ? [SIMD2(-0.80, -2.1), SIMD2(0.72, -2.9), SIMD2(-0.36, -5.2), SIMD2(0.30, -6.8), SIMD2(1.02, -5.6), SIMD2(-1.02, -6.4)]
            : [SIMD2(-0.98, -2.2), SIMD2(0.94, -3.0), SIMD2(-0.40, -5.6), SIMD2(0.62, -7.0)]
        for (i, spot) in spots.enumerated() {
            let x = side * spot.x * (halfWidth + 0.35) + random.range(-0.3, 0.3)
            patch(at(x, 0, spot.y + random.range(-0.35, 0.25)), s * random.range(0.74, 1.05) * (i == 0 ? 1.08 : 1), side: x < 0 ? -1 : 1)
        }
    }

    // MARK: Rock

    /// A broad coral head with a high back and a near shoulder.
    private mutating func bommie(_ c: SIMD3<Float>, _ s: Float, side m: Float) {
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { c + SIMD3(x * m, y, z) * s }
        rock(p(0.35, 0.35, -0.2), SIMD3(1.35, 1.25, 1.15) * s, lean: SIMD2(-0.1 * m, 0))
        rock(p(1.35, 1.0, -0.75), SIMD3(1.15, 1.45, 1.0) * s)
        rock(p(-0.78, 0.10, 0.35), SIMD3(0.80, 0.70, 0.72) * s)
        rock(p(0.75, 0.0, 0.95), SIMD3(0.75, 0.55, 0.6) * s)
        rock(p(1.7, 2.1, -1.1), SIMD3(0.85, 0.80, 0.75) * s)
        mount(.shoulder, p(-0.52, 0.80, 0.52), 0.98 * s, toward: -m)
        mount(.foot, p(0.46, 0.40, 0.92), 1.0 * s, toward: m)
        mount(.top, p(0.62, 1.45, -0.25), 0.95 * s, toward: m)
        mount(.crown, p(1.35, 2.95, -0.75), 1.02 * s, toward: m)
        mount(.back, p(-0.42, 0.55, -1.15), 1.25 * s, toward: -m)
        mount(.foot, p(-1.12, 0.52, 0.62), 0.66 * s, toward: -m)
        mount(.face, p(1.55, 0.45, 0.46), 1.0 * s, toward: m)
    }

    /// A taller head that steps down toward the open water.
    private mutating func shoulderReef(_ c: SIMD3<Float>, _ s: Float, side m: Float) {
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { c + SIMD3(x * m, y, z) * s }
        rock(p(0.25, 0.55, -0.1), SIMD3(1.40, 1.45, 1.2) * s, lean: SIMD2(-0.12 * m, 0))
        rock(p(1.25, 1.55, -0.55), SIMD3(1.20, 1.55, 1.05) * s)
        rock(p(-0.85, 0.05, 0.45), SIMD3(0.78, 0.62, 0.7) * s)
        rock(p(0.55, 0.0, 1.05), SIMD3(0.85, 0.60, 0.65) * s)
        mount(.face, p(-0.80, 0.95, 0.36), 1.0 * s, toward: -m)
        mount(.top, p(0.35, 1.85, 0.15), 1.0 * s, toward: -m)
        mount(.foot, p(0.42, 0.50, 1.02), 1.12 * s, toward: m)
        mount(.shoulder, p(-0.98, 0.45, 0.92), 0.80 * s, toward: -m)
        mount(.crown, p(1.05, 2.60, -0.10), 1.15 * s, toward: -m)
        mount(.foot, p(1.20, 0.42, 0.72), 1.15 * s, toward: m)
        mount(.back, p(-0.55, 0.95, -1.55), 1.10 * s, toward: -m)
    }

    private mutating func tower(_ c: SIMD3<Float>, _ s: Float, levels: Int, side m: Float) {
        rock(c + SIMD3(0.75 * m, 0.0, 0.55) * s, SIMD3(0.85, 0.55, 0.7) * s)
        mount(.shoulder, c + SIMD3(0.72 * m, 0.42, 0.88) * s, 0.72 * s, toward: m)
        var x: Float = 0, up: Float = 0.30
        for level in 0..<levels {
            let t = Float(level) / Float(levels)
            let wide = (1.18 - 0.52 * t) * s * random.range(0.92, 1.08)
            let p = c + SIMD3(x, up * s, -0.15 * Float(level) * s)
            rock(p, SIMD3(wide, wide * 0.98, wide * 0.92))
            let out: Float = level.isMultiple(of: 2) ? -m : m
            // Another boulder must leave water above the crown.
            if level == levels - 1 || up * s + wide * 1.9 > 5.6 {
                mount(.crown, p + SIMD3(0, wide * 0.80, 0.05), 0.92 * s, toward: out)
                break
            } else {
                mount(level == 0 ? .foot : .face, p + SIMD3(out * wide * 0.62, wide * 0.36, wide * 0.55), (0.98 - 0.25 * t) * s, toward: out)
                if level % 2 == 1 { mount(.top, p + SIMD3(-out * wide * 0.58, wide * 0.52, wide * 0.42), 0.62 * s, toward: -out) }
            }
            x += random.range(-0.24, 0.24) * s
            up += wide / s * random.range(1.02, 1.18)
        }
    }

    /// A low mound of mixed coral on open sand.
    private mutating func patch(_ c: SIMD3<Float>, _ s: Float, side m: Float) {
        rock(c + SIMD3(0, 0.12, 0) * s, SIMD3(1.32, 0.78, 1.05) * s)
        rock(c + SIMD3(0.98 * m, 0.02, 0.32) * s, SIMD3(0.78, 0.55, 0.70) * s)
        rock(c + SIMD3(-0.92 * m, -0.05, -0.28) * s, SIMD3(0.70, 0.50, 0.62) * s)
        mount(.top, c + SIMD3(0.10 * m, 0.72, -0.12) * s, 0.92 * s, toward: m)
        mount(.shoulder, c + SIMD3(-0.52 * m, 0.50, 0.62) * s, 0.86 * s, toward: -m)
        mount(.foot, c + SIMD3(0.95 * m, 0.34, 0.70) * s, 0.78 * s, toward: m)
        if random.unit() < 0.7 { mount(.back, c + SIMD3(-0.70 * m, 0.38, -0.75) * s, 0.95 * s, toward: -m) }
    }

    private mutating func middle(count: Int, _ s: Float, spread: Float) {
        for i in 0..<count {
            let lean: Float = i.isMultiple(of: 2) ? -1 : 1
            let x = lean * (halfWidth * random.range(0.30, 1.15) * spread + 0.6)
            patch(at(x, 0, random.range(-8.8, -6.2)), s * random.range(0.78, 1.12), side: lean)
        }
    }

    /// Very wide panes get more reef rather than empty sand.
    private mutating func widen(from start: Float) {
        var x = start, index = 0
        while x < halfWidth + 4 {
            for lean: Float in [-1, 1] {
                let z = random.range(-5.4, -2.8)
                if (index + (lean > 0 ? 1 : 0)).isMultiple(of: 2) {
                    bommie(at(lean * x, 0, z), 1.15, side: lean)
                } else {
                    patch(at(lean * x, 0, z), 1.3, side: lean)
                }
            }
            x += 4.6; index += 1
        }
        guard halfWidth > 5.5, destination.site != .lagoon else { return }
        // Low rock for the kelp to hold on to at the edges of the view.
        for lean: Float in [-1, 1] {
            rock(at(lean * (halfWidth * 1.02 + 0.5), -0.10, -2.5), SIMD3(1.5, 0.50, 1.15), cover: 0.5)
            rock(at(lean * halfWidth * 0.93, -0.05, -1.4), SIMD3(0.55, 0.30, 0.45), light: true)
        }
    }

    /// Reef fading into the blue gives the water its depth.
    private mutating func background() {
        let span = halfWidth * 2.0 + 4
        let count = max(5, Int(span / (destination.site == .lagoon ? 3.2 : 1.9)))
        let tall: Float = destination.site == .pinnacles ? 1.7 : (destination.site == .lagoon ? 0.6 : 1)
        let gap = random.range(-0.35, 0.35) * halfWidth
        for i in 0..<count {
            var x = (Float(i) / Float(count - 1) * 2 - 1) * span + random.range(-0.8, 0.8)
            // A gap keeps a channel of open water.
            if abs(x - gap) < 2.6 { x += x < gap ? -2.6 : 2.6 }
            // The open side of a wall drops away to nothing.
            if destination.site == .wall, x * side < 1.5, random.unit() < 0.75 { continue }
            let z = random.range(-19, -12), open = aqSmooth(0.8, 4.5, abs(x - gap))
            let k = random.range(1.2, 2.3) * (0.42 + 0.78 * open)
            rock(at(x, 0.35 * k, z), SIMD3(1.45, random.range(0.9, 1.5) * tall, 1.1) * k, light: true)
            if random.unit() < 0.5 {
                let pair = tones.pick(Self.plates, &random)
                colony(random.unit() < 0.6 ? .table : .staghorn, at(x + 0.3, (0.35 + 1.15 * tall) * k, z + 0.4), 1.2 * k, lean: SIMD2(0, 0.12), pair)
            }
        }
    }

    private mutating func rubble() {
        for _ in 0..<30 {
            var x = random.range(-1, 1) * (halfWidth + 1.2)
            let z = random.range(-6.0, 2.6)
            let size = random.range(0.05, 0.23) * (z > 0.5 ? 0.8 : 1)
            // The finger-drawn hash keeps a clearing around it.
            if z > -2.4 && z < 3.2 && abs(x) < 1.15 + size { x = (x < 0 ? -1 : 1) * (1.15 + size + random.range(0, 0.5)) }
            rock(resting(x, size * 0.12, z), SIMD3(size * random.range(1, 1.6), size * 0.75, size),
                 cover: random.range(0.3, 1), tone: random.range(0.9, 1.35), light: true)
        }
    }

    /// Slow animals: sea stars on the sand, urchins wedged at the foot of rocks.
    private mutating func animals() {
        for _ in 0..<(2 + Int(random.next() % 4)) {
            let lean: Float = random.unit() < 0.5 ? -1 : 1, size = random.range(0.20, 0.34)
            let z = random.range(-2.6, 2.0), wide = halfWidth * (AquariumTank.eye.z - z) / AquariumTank.focus
            let x = lean * random.range(1.15 + size, max(wide * 0.92, 1.3 + size))
            guard !rocks.contains(where: { $0.probe(at(x, 0.1, z)).depth < 1.4 }) else { continue }
            let pair = tones.pick(Self.stars, &random)
            small.append(AquariumReefItem(
                model: AquariumMatrix.placed(at: resting(x, 0.01, z), turn: random.range(0, 6), lean: SIMD2(random.range(-0.08, 0.08), 0.10), scale: SIMD3(repeating: size)),
                shape: SIMD4(AquariumReefKind.star.rawValue, random.range(0, 9), 0, 0), base: SIMD4(pair.base, 0.8), accent: SIMD4(pair.tip, 1)))
        }
        for rock in obstacles.prefix(9) where random.unit() < 0.34 {
            let a = random.range(0.3, 2.8), size = random.range(0.32, 0.48)
            let p = resting(rock.x + cos(a) * rock.w * 0.95, 0.03, rock.z + sin(a) * rock.w * 0.95)
            guard abs(p.x) > 1.2 || p.z < -1.8 else { continue }
            colony(.urchin, p, size, (SIMD3(0.020, 0.014, 0.026), random.unit() < 0.5 ? SIMD3(0.10, 0.045, 0.13) : SIMD3(0.16, 0.05, 0.04)))
        }
    }

    /// Dark, out-of-focus shapes hug the lower corners of the glass.
    private mutating func glassFront() {
        let edge = (AquariumTank.eye.z - 6.6) * halfWidth / AquariumTank.focus
        let arrangement = random.next() % 5
        for lean: Float in [-1, 1] {
            // Some views leave one corner clear.
            if arrangement == (lean < 0 ? 0 : 1) { continue }
            let wide = random.range(0.52, 0.78), high = random.range(0.48, 0.78)
            foregroundRocks.append(AquariumReefItem(
                model: AquariumMatrix.placed(at: SIMD3(lean * (edge + 0.24), -1.72 + random.range(-0.18, 0.12), 6.6), turn: random.range(0, 6), scale: SIMD3(wide, high, 0.5)),
                shape: SIMD4(AquariumReefKind.rock.rawValue, random.range(20, 60), 0, 0),
                base: SIMD4(0.8, 0.8, 0.8, 0.9), accent: SIMD4(crust(), 0.8)))
            // Wide, thin corals would reach the hash on a phone.
            let narrow = halfWidth < 3.2
            let kinds: [AquariumCoral] = narrow ? [.staghorn, .cauliflower, .elkhorn] : [.staghorn, .fan, .whip, .cauliflower, .elkhorn, .fan]
            let coral = kinds[Int(random.next() % UInt64(kinds.count))]
            let pair = tones.pick(coral == .fan || coral == .whip ? Self.fans : Self.branching, &random)
            let size: Float = coral == .cauliflower ? 0.40 : (coral == .whip ? 0.66 : (narrow ? 0.42 : 0.54))
            foreground.append(make(coral, SIMD3(lean * (edge + 0.14), -1.72 + high * 0.72, 6.6), size * random.range(0.9, 1.12), lean: SIMD2(-lean * 0.24, 0), pair))
        }
    }

    // MARK: Growth

    private enum Role { case crown, top, face, shoulder, foot, back }
    private enum Growth: Hashable, Sendable {
        case staghorn, table, cauliflower, fan, elkhorn, pillar, whip, shelves, sponges, barrel, brain, leather, clam, torch, anemone
    }
    private func candidates(_ role: Role) -> [(Growth, Float)] {
        switch role {
        case .crown: return [(.table, 3), (.fan, 2.4), (.elkhorn, 2.2), (.staghorn, 1.8), (.pillar, 1), (.leather, 0.9)]
        case .top: return [(.staghorn, 2.6), (.elkhorn, 2.2), (.leather, 1.9), (.pillar, 1.8), (.cauliflower, 1.4), (.table, 1.2)]
        case .face: return [(.shelves, 2.6), (.fan, 2.2), (.sponges, 2.0), (.whip, 1.8), (.leather, 0.8), (.torch, 0.8)]
        case .shoulder: return [(.clam, 2), (.torch, 2.2), (.brain, 1.8), (.cauliflower, 1.8), (.leather, 1.1)]
        case .foot: return [(.brain, 2), (.cauliflower, 1.9), (.sponges, 1.6), (.torch, 1.6), (.clam, 1.3), (.barrel, 1.2), (.staghorn, 0.8)]
        case .back: return [(.fan, 2.6), (.whip, 1.9), (.table, 1.8), (.staghorn, 1.2), (.barrel, 0.8)]
        }
    }

    private mutating func mount(_ role: Role, _ p: SIMD3<Float>, _ s: Float, toward: Float) {
        ledges.append(Ledge(role: role, position: p, size: s, toward: toward))
    }
    /// The spot on the rock nearest `point`, sunk in a little. Climbs out again
    /// when that spot is buried in the next rock along.
    private func seated(_ point: SIMD3<Float>) -> SIMD3<Float> {
        var p = point
        for _ in 0..<4 {
            var best: (depth: Float, surface: SIMD3<Float>, center: SIMD3<Float>)?
            for rock in rocks where simd_distance(rock.model.columns.3.xyz, p) < 4 {
                let found = rock.probe(p)
                if found.depth < best?.depth ?? .infinity { best = (found.depth, found.surface, rock.model.columns.3.xyz) }
            }
            guard let best, best.depth < 0.86 || best.depth > 0.97 else { break }
            p = simd_mix(best.center, best.surface, SIMD3(repeating: 0.94))
        }
        return p
    }

    /// Whether something this wide would lean over the finger-drawn hash.
    private static func crowdsHash(_ p: SIMD3<Float>, reach: Float) -> Bool {
        p.z > AquariumTank.mark.back - 0.3 && abs(p.x) < AquariumTank.mark.halfWidth + reach
    }

    /// Fills every ledge, starting with the clownfish's anemone on the first near
    /// shoulder in plain view.
    private mutating func growth() {
        for i in ledges.indices { ledges[i].position = seated(ledges[i].position) }
        ledges.removeAll { Self.crowdsHash($0.position, reach: 0.15 + 0.85 * $0.size) }
        func isHome(_ ledge: Ledge) -> Bool {
            let p = ledge.position
            return p.z > -4 && p.y < 0.4 && abs(p.x) < halfWidth * (AquariumTank.eye.z - p.z) / AquariumTank.focus - 0.2 - 0.04 * halfWidth
        }
        let home = ledges.firstIndex { $0.role == .shoulder && isHome($0) } ?? ledges.firstIndex { $0.role != .back && isHome($0) }
        if let home {
            grow(ledges.remove(at: home), .anemone)
        } else {
            // A narrow view can miss every ledge; a rock of its own always shows.
            let p = at(-side * halfWidth * 0.76, 0, -2.3)
            rock(p, SIMD3(0.70, 0.55, 0.60))
            grow(Ledge(role: .shoulder, position: seated(p + SIMD3(0, 0.8, 0.1)), size: 0.72, toward: side), .anemone)
        }
        for ledge in ledges { grow(ledge) }
    }

    /// Something grows at the ledge. Kinds already seen become less likely, so no
    /// two in view repeat until the choices run out.
    private mutating func grow(_ ledge: Ledge, _ chosen: Growth? = nil) {
        let s = ledge.size, toward = ledge.toward, p = ledge.position
        let options = candidates(ledge.role).map { ($0.0, $0.1 / (1 + 2.4 * Float(grown[$0.0] ?? 0))) }
        var ticket = random.unit() * options.reduce(0) { $0 + $1.1 }
        let kind = chosen ?? options.first { ticket -= $0.1; return ticket <= 0 }?.0 ?? options[0].0
        grown[kind, default: 0] += 1
        let turn = random.range(0, 6.28), tilt = SIMD2(toward * random.range(0.04, 0.20), random.range(0.02, 0.16))
        switch kind {
        case .staghorn: colony(.staghorn, p, 0.96 * s, turn: turn, lean: tilt, tones.pick(Self.branching, &random))
        case .elkhorn: colony(.elkhorn, p, 0.92 * s, turn: turn, lean: tilt * 0.6, tones.pick(Self.branching, &random))
        case .pillar: colony(.pillar, p, 0.86 * s, turn: turn, lean: tilt * 0.4, tones.pick(Self.leathers, &random))
        case .table: colony(.table, p + SIMD3(0, 0.22 * s, 0), 0.98 * s, turn: turn, lean: tilt, tones.pick(Self.plates, &random))
        case .cauliflower: colony(.cauliflower, p, 0.50 * s, turn: turn, tones.pick(Self.branching.reversed(), &random))
        case .fan: colony(.fan, p, 1.18 * s, turn: random.range(-0.5, 0.5), lean: tilt * 0.8, tones.pick(Self.fans, &random))
        case .whip: colony(.whip, p, 1.05 * s, turn: turn, lean: tilt, tones.pick(Self.fans, &random))
        case .shelves: shelves(p, s, toward: toward)
        case .sponges: sponges(p - SIMD3(0, 0.12 * s, 0), 1.05 * s, count: 3 + Int(random.next() % 3))
        case .barrel: barrel(p - SIMD3(0, 0.14 * s, 0), 0.80 * s)
        case .brain:
            let pair = tones.pick(Self.brains, &random)
            large.append(AquariumReefItem(model: AquariumMatrix.placed(at: p - SIMD3(0, 0.06 * s, 0), turn: turn, scale: SIMD3(0.58, random.range(0.38, 0.46), 0.52) * s),
                                          shape: SIMD4(AquariumReefKind.brain.rawValue, random.range(1, 60), 0, 0), base: SIMD4(pair.base, 0.8), accent: SIMD4(pair.tip, 1)))
        case .leather: grid(.leather, p - SIMD3(0, 0.20 * s, 0), SIMD3(repeating: random.range(0.42, 0.56) * s), turn: turn, lean: tilt, Self.leathers)
        case .clam: grid(.clam, p - SIMD3(0, 0.06 * s, 0), SIMD3(repeating: random.range(0.52, 0.68) * s), turn: random.range(-0.6, 0.6), lean: SIMD2(tilt.x, 0.34), Self.clams)
        case .torch: polyps.append(Polyp(position: p - SIMD3(0, 0.04 * s, 0), scale: 0.80 * s, pattern: 2, tone: Int(random.next() % 5)))
        case .anemone:
            polyps.append(Polyp(position: p, scale: 0.80 * s, pattern: Int(random.next() % 2), tone: Int(random.next() % 5)))
        }
        if random.unit() < 0.35 { vents.append(p + SIMD3(0.2 * toward, 0.1, 0.1)) }
    }

    private mutating func rock(_ p: SIMD3<Float>, _ scale: SIMD3<Float>, cover: Float = 0.8, tone: Float = 1,
                               lean: SIMD2<Float> = .zero, light: Bool = false, hollow: Bool = false) {
        // Slide back anything that would stand on the finger-drawn hash.
        var p = p
        let mark = AquariumTank.mark
        let across = max(abs(p.x) - mark.halfWidth, 0) / (scale.x * 1.06)
        if across < 1, p.z < mark.front + scale.z { p.z = min(p.z, mark.back - scale.z * 1.06 * (1 - across * across).squareRoot()) }
        let item = AquariumReefItem(model: AquariumMatrix.placed(at: p, turn: random.range(0, 6.28), lean: lean, scale: scale),
                                    shape: SIMD4(AquariumReefKind.rock.rawValue, random.range(1, 90), 0, 0),
                                    base: SIMD4(SIMD3(repeating: tone) * SIMD3(random.range(0.92, 1.10), 1, random.range(0.90, 1.06)), 0.9),
                                    accent: SIMD4(crust(), cover))
        if light { small.append(item) } else { large.append(item); rocks.append(AquariumRock(model: item.model, seed: item.shape.y)) }
        // Only what stands where the fish swim, with a little room for its corals.
        if p.z > -6.2, scale.y > 0.45 {
            obstacles.append(SIMD4(p + SIMD3(0, hollow ? 0 : scale.y * 0.15, 0), (scale.x + scale.y + scale.z) / 3 * (hollow ? 0.95 : 1.05)))
        }
    }
    private func make(_ coral: AquariumCoral, _ p: SIMD3<Float>, _ scale: Float, turn: Float = 0, lean: SIMD2<Float> = .zero, _ pair: Pair) -> Colony {
        Colony(coral: coral, item: AquariumReefItem(model: AquariumMatrix.placed(at: p, turn: turn, lean: lean, scale: SIMD3(repeating: scale)),
                                                    shape: SIMD4(coral.kind.rawValue, turn, 0, 0), base: SIMD4(pair.base, 0.85), accent: SIMD4(pair.tip, 0.9)))
    }
    private mutating func colony(_ coral: AquariumCoral, _ p: SIMD3<Float>, _ scale: Float, turn: Float = 0, lean: SIMD2<Float> = .zero, _ pair: Pair) {
        colonies.append(make(coral, p, scale, turn: turn, lean: lean, pair))
        // Fish go around the bigger colonies too.
        if p.z > -6.2, scale > 0.6, coral != .urchin { obstacles.append(SIMD4(p + SIMD3(0, 0.45 * scale, 0), 0.46 * scale)) }
    }
    private mutating func grid(_ kind: AquariumReefKind, _ p: SIMD3<Float>, _ scale: SIMD3<Float>, turn: Float, lean: SIMD2<Float>, _ colors: [Pair]) {
        let pair = tones.pick(colors, &random)
        large.append(AquariumReefItem(model: AquariumMatrix.placed(at: p, turn: turn, lean: lean, scale: scale),
                                      shape: SIMD4(kind.rawValue, random.range(1, 60), 0, 0), base: SIMD4(pair.base, 0.8), accent: SIMD4(pair.tip, 1)))
    }
    /// Plates step up the side that faces the open water.
    private mutating func shelves(_ p: SIMD3<Float>, _ s: Float, toward: Float) {
        let pair = tones.pick(Self.plates, &random), count = 2 + Int(random.next() % 3)
        let facing: Float = toward < 0 ? 2.5 : 0.64
        for i in 0..<count {
            let up = Float(i), at = p + SIMD3(-toward * 0.20 * up, -0.14 + 0.40 * up, 0.06 - 0.10 * up) * s
            let seed = random.range(0.5, 40), sweep = random.range(3.6, 4.6)
            large.append(AquariumReefItem(model: AquariumMatrix.placed(at: at, turn: -facing + seed, lean: SIMD2(toward * 0.20, 0.24), scale: SIMD3(repeating: (0.82 - 0.11 * up) * s)),
                                          shape: SIMD4(AquariumReefKind.shelf.rawValue, seed, sweep, 0), base: SIMD4(pair.base, 0.8), accent: SIMD4(pair.tip, 1)))
        }
    }
    private mutating func sponges(_ p: SIMD3<Float>, _ height: Float, count: Int) {
        let pair = tones.pick(Self.tubes, &random), start = random.range(0, 6)
        for i in 0..<count {
            let a = Float(i) * 2.4 + start, out = i == 0 ? 0 : random.range(0.17, 0.28) * height
            let tall = height * random.range(0.62, 1.10), root = seated(p + SIMD3(cos(a) * out, 0, sin(a) * out * 0.7))
            guard !Self.crowdsHash(root, reach: 0.3 * height) else { continue }
            small.append(AquariumReefItem(
                model: AquariumMatrix.placed(at: root - SIMD3(0, 0.05, 0), turn: a,
                                             lean: SIMD2(cos(a), sin(a)) * random.range(0.10, 0.32), scale: SIMD3(height * 0.80, tall, height * 0.80)),
                shape: SIMD4(AquariumReefKind.sponge.rawValue, random.range(1, 60), random.range(0.55, 0.68), 0), base: SIMD4(pair.base, 0.9), accent: SIMD4(pair.tip, 1)))
        }
    }
    private mutating func barrel(_ p: SIMD3<Float>, _ height: Float) {
        let pair = tones.pick(Self.barrels, &random)
        large.append(AquariumReefItem(model: AquariumMatrix.placed(at: p, turn: random.range(0, 6), lean: SIMD2(random.range(-0.1, 0.1), 0.08), scale: SIMD3(height * 2.3, height, height * 2.3)),
                                      shape: SIMD4(AquariumReefKind.sponge.rawValue, random.range(1, 60), 0.80, 1), base: SIMD4(pair.base, 0.9), accent: SIMD4(pair.tip, 1)))
    }
}
