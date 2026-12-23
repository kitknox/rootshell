// ButterflyFlower.swift
// rootshell

import Foundation
import simd

/// A wildflower that comes up when a butterfly means to rest, bends under it,
/// and goes back down once the visit is over.
struct ButterflyFlower {
    nonisolated enum Kind: Int32, CaseIterable, Sendable {
        case coneflower, cosmos, rudbeckia, aster
    }

    let kind: Kind
    let seed: Double
    /// Where it stands, as a fraction of the view's width.
    let x: Double
    /// Stem height and bloom radius in points.
    let height: Double
    let radius: Double
    /// Which way the stem leans, in points at the bloom.
    let lean: Double
    let petal: SIMD3<Float>
    let petalTip: SIMD3<Float>

    private(set) var growth = 0.0
    private(set) var isLeaving = false
    private var rising = 0.0
    /// The bloom's sideways and downward give, in points, and its speed.
    private(set) var give = SIMD2<Double>.zero
    private var giveSpeed = SIMD2<Double>.zero
    private var load = 0.0
    private var age = 0.0

    static let growTime = 6.5
    static let leaveTime = 3.6

    init(kind: Kind, seed: Double, x: Double, height: Double, radius: Double, lean: Double, petal: SIMD3<Float>, petalTip: SIMD3<Float>) {
        self.kind = kind; self.seed = seed; self.x = x; self.height = height
        self.radius = radius; self.lean = lean; self.petal = petal; self.petalTip = petalTip
    }

    /// The stem comes up first; the petals open over its last third.
    var rise: Double { Self.ease(min(growth / 0.72, 1)) }
    var open: Double { Self.ease(min(max((growth - 0.48) / 0.52, 0), 1)) }
    var isGone: Bool { isLeaving && growth <= 0 }
    var isStill: Bool { !isLeaving && growth >= 1 && simd_length(giveSpeed) < 0.6 }

    mutating func leave() { isLeaving = true }
    mutating func bear(_ weight: Double) { load = weight }
    /// A push from a landing or a takeoff, in points a second.
    mutating func push(_ impulse: SIMD2<Double>) { giveSpeed += impulse }

    mutating func advance(_ dt: Double, breeze: Double) {
        age += dt
        growth = min(max(growth + dt / (isLeaving ? -Self.leaveTime : Self.growTime), 0), 1)
        let wind = breeze * (sin(age * 0.9 + seed) + 0.5 * sin(age * 2.1 + seed * 2)) * height * 0.010
        let rest = SIMD2(wind + load * lean.sign * height * 0.020, load * height * 0.030)
        // Split long frames so a hitch can't fling the stem.
        let steps = max(Int((dt / 0.02).rounded(.up)), 1), h = dt / Double(steps)
        for _ in 0..<steps {
            giveSpeed += ((rest - give) * SIMD2(26, 46) - giveSpeed * SIMD2(2.6, 4.4)) * h
            give += giveSpeed * h
        }
    }

    private static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// Foot of the stem, its bend, and the middle of the bloom, in points.
    func stem(width: Double, floor: Double) -> (foot: SIMD2<Double>, bend: SIMD2<Double>, bloom: SIMD2<Double>) {
        // A keyboard coming up shortens the stem before it pushes the bloom off the top.
        let foot = SIMD2(x * width, floor + 8), up = (min(height, floor * 0.72) + 8) * rise
        let bloom = foot + SIMD2(lean * rise, -up) + give * rise
        let bend = foot + SIMD2((lean * -0.35 + give.x * 0.25) * rise, -up * 0.58)
        return (foot, bend, bloom)
    }

    /// The bloom's axes in view space: across, up its face, and out of it.
    var face: simd_quatf {
        let sway = give / max(height, 1)
        let out = simd_normalize(SIMD3(Float(lean / max(height, 1) * 0.9 + sway.x * 2.6), Float(0.60 - sway.y * 1.6), Float(0.80 + sway.y)))
        let across = simd_normalize(simd_cross(SIMD3(0, 1, 0), out)), ahead = simd_cross(out, across)
        return simd_quatf(simd_float3x3(across, ahead, out))
    }

    /// Height of the centre's dome, in bloom radii.
    var dome: Double {
        switch kind {
        case .coneflower: 0.30
        case .cosmos: 0.07
        case .rudbeckia: 0.20
        case .aster: 0.07
        }
    }

    /// Where feet stand, in points.
    func seat(width: Double, floor: Double) -> SIMD2<Double> {
        let out = face.act(SIMD3(0, 0, 1))
        return stem(width: width, floor: floor).bloom + SIMD2(Double(out.x), -Double(out.y)) * dome * radius
    }
}

private extension Double {
    var sign: Double { self < 0 ? -1 : 1 }
}
