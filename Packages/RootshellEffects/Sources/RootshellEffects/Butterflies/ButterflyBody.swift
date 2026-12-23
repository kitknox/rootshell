// ButterflyBody.swift
// rootshell
// The body's fixed mesh and fur, and the strands posed anew each frame.
// Model space: x to the right wing, y to the head, z out of the back.

import Foundation
import simd

nonisolated enum ButterflyBody {
    /// Distance along the body, half width, half height, centre height.
    private static let profile: [SIMD4<Float>] = [
        [0.222, 0.006, 0.006, 0.004], [0.216, 0.022, 0.020, 0.004], [0.200, 0.036, 0.033, 0.005], [0.180, 0.041, 0.038, 0.006],
        [0.158, 0.036, 0.034, 0.005], [0.140, 0.028, 0.030, 0.003], [0.124, 0.034, 0.038, 0.004], [0.100, 0.050, 0.054, 0.006],
        [0.065, 0.059, 0.063, 0.007], [0.025, 0.060, 0.062, 0.006], [-0.015, 0.053, 0.055, 0.003], [-0.050, 0.040, 0.042, 0.000],
        [-0.075, 0.029, 0.031, -0.003], [-0.100, 0.034, 0.035, -0.004], [-0.140, 0.040, 0.041, -0.005], [-0.190, 0.042, 0.043, -0.006],
        [-0.240, 0.040, 0.041, -0.007], [-0.290, 0.036, 0.037, -0.008], [-0.340, 0.030, 0.031, -0.009], [-0.385, 0.021, 0.022, -0.010],
        [-0.415, 0.012, 0.012, -0.011], [-0.428, 0.004, 0.004, -0.011],
    ]
    private static let sides = 16

    static func mesh() -> (vertices: [ButterflyBodyVertex], indices: [UInt16]) {
        var vertices: [ButterflyBodyVertex] = [], indices: [UInt16] = []
        func loft(_ rings: [SIMD4<Float>], offsetX: Float, eye: Float) {
            let base = vertices.count
            for (i, ring) in rings.enumerated() {
                let before = rings[max(i - 1, 0)], after = rings[min(i + 1, rings.count - 1)]
                let run = max(before.x - after.x, 1e-4)
                for s in 0...sides {
                    let a = Float(s) / Float(sides) * 2 * .pi
                    let slope = SIMD2(before.y - after.y, before.z - after.z) / run
                    // Seen from the middle outward, the surface leans toward where it narrows.
                    let normal = simd_normalize(SIMD3(sin(a) * ring.z, -(sin(a) * sin(a) * slope.x + cos(a) * cos(a) * slope.y) * ring.y, cos(a) * ring.y) / max(ring.y, 1e-4))
                    let p = SIMD3(offsetX + sin(a) * ring.y, ring.x, ring.w + cos(a) * ring.z)
                    vertices.append(ButterflyBodyVertex(position: SIMD4(p, eye), normal: SIMD4(normal, Float(i) / Float(rings.count - 1))))
                }
            }
            let stride = sides + 1
            for i in 0..<(rings.count - 1) {
                for s in 0..<sides {
                    let a = UInt16(base + i * stride + s), b = a + 1, c = a + UInt16(stride), d = c + 1
                    indices += [a, c, b, b, c, d]
                }
            }
        }
        loft(profile, offsetX: 0, eye: 0)
        for side in [Float(-1), 1] {
            let ball = (0...8).map { i -> SIMD4<Float> in
                let a = Float(i) / 8 * .pi
                let r = max(sin(a), 0.02)
                return SIMD4(0.186 + cos(a) * 0.026, r * 0.020, r * 0.026, 0.010)
            }
            loft(ball, offsetX: side * 0.030, eye: 1)
        }
        return (vertices, indices)
    }

    /// Fur, thickest behind the head and between the wings.
    static func fur() -> [ButterflyHair] {
        var random = SplitMix(seed: 41)
        return (0..<620).map { i in
            let zone = random.unit()
            let y = zone < 0.62 ? 0.125 - 0.185 * random.unit() : (zone < 0.80 ? 0.135 + 0.080 * random.unit() : -0.09 - 0.28 * random.unit())
            let ring = profile.enumerated().last { $0.element.x >= y }?.offset ?? 0
            let a = profile[ring], b = profile[min(ring + 1, profile.count - 1)]
            let t = (a.x - y) / max(a.x - b.x, 1e-4)
            let size = simd_mix(a, b, SIMD4(repeating: t))
            let around = random.unit() * 2 * .pi
            let out = SIMD3(sin(around), 0, cos(around))
            let root = SIMD3(out.x * size.y * 0.94, y, size.w + out.z * size.z * 0.94)
            let back = Float(zone < 0.80 ? 0.55 : 1.5) + 0.5 * random.unit()
            let stray = SIMD3(random.unit() - 0.5, random.unit() - 0.5, random.unit() - 0.5) * 0.6
            let direction = simd_normalize(out + SIMD3(0, -back, 0) + stray)
            let length = (zone < 0.62 ? 0.055 : (zone < 0.80 ? 0.026 : 0.024)) * (0.6 + 0.8 * random.unit())
            return ButterflyHair(rootAndLength: SIMD4(root, length), directionAndTone: SIMD4(direction, 0.7 + 0.8 * random.unit()))
        }
    }

    /// Antennae always; legs and tongue as far as they are out.
    static func strands(legs: Float, tongue: Float, sway: SIMD2<Float>, time: Float) -> [ButterflyStrand] {
        var strands: [ButterflyStrand] = []
        for side in [Float(-1), 1] {
            let feel = 0.018 * sin(time * 1.3 + side) + 0.010 * sin(time * 2.9 + side * 2)
            let tip = SIMD3(side * (0.140 + feel) + sway.x, 0.475, 0.115 + feel + sway.y)
            strands.append(ButterflyStrand(a: SIMD4(side * 0.012, 0.205, 0.022, 0.0052), b: SIMD4(side * 0.030, 0.290, 0.070, 0.0040),
                                           c: SIMD4(side * 0.085, 0.390, 0.120, 0.0075), d: SIMD4(tip, 1)))
        }
        if legs > 0.01 {
            let hips: [Float] = [0.075, 0.030, -0.015], feet: [SIMD2<Float>] = [[0.105, 0.185], [0.155, 0.030], [0.125, -0.125]]
            for side in [Float(-1), 1] {
                for i in 0..<3 {
                    let hip = SIMD3(side * 0.024, hips[i], -0.034)
                    let stand = SIMD3(side * feet[i].x, feet[i].y, -0.150), tuck = SIMD3(side * 0.030, hips[i] - 0.10, -0.060)
                    let foot = simd_mix(tuck, stand, SIMD3(repeating: legs))
                    let knee = simd_mix(hip, foot, SIMD3(repeating: 0.45)) + SIMD3(side * 0.045, 0, 0.055) * legs
                    let shin = simd_mix(hip, foot, SIMD3(repeating: 0.86)) + SIMD3(side * 0.030, 0, 0.060) * legs
                    strands.append(ButterflyStrand(a: SIMD4(hip, 0.0075), b: SIMD4(knee, 0.0036), c: SIMD4(shin, 0), d: SIMD4(foot, 0)))
                }
            }
        }
        if tongue > 0.01 {
            let probe = 0.012 * sin(time * 2.2) * tongue
            strands.append(ButterflyStrand(
                a: SIMD4(0, 0.212, -0.010, 0.0050), b: SIMD4(0, 0.212 + 0.075 * tongue, 0.004, 0.0032),
                c: SIMD4(0, 0.212 + 0.105 * tongue, -0.010 - 0.055 * tongue, 0),
                d: SIMD4(probe, 0.212 + 0.080 * tongue + probe, -0.010 - 0.150 * tongue, 0)))
        }
        return strands
    }
}

/// A small repeatable random source.
nonisolated struct SplitMix: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
}
