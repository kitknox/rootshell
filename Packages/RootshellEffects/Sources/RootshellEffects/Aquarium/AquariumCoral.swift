// AquariumCoral.swift
// rootshell
// Skeletons of the branching corals. Original procedural work: no downloaded
// models, textures, or asset licenses.

import Foundation
import simd

nonisolated enum AquariumReefKind: Float {
    case sand, rock, brain, shelf, sponge, branching, fan, leather, clam, star, urchin, whip
}

/// Branch growth, from the base out. The GPU turns each piece into a rounded tube.
nonisolated enum AquariumCoral: Int, CaseIterable, Sendable {
    case staghorn, table, cauliflower, fan, elkhorn, pillar, whip, urchin

    var kind: AquariumReefKind {
        switch self {
        case .fan: return .fan
        case .whip: return .whip
        case .urchin: return .urchin
        default: return .branching
        }
    }

    var branches: [AquariumBranch] {
        switch self {
        case .staghorn: return Self.staghornBranches()
        case .table: return Self.tableBranches()
        case .cauliflower: return Self.cauliflowerBranches()
        case .fan: return Self.fanBranches()
        case .elkhorn: return Self.elkhornBranches()
        case .pillar: return Self.pillarBranches()
        case .whip: return Self.whipBranches()
        case .urchin: return Self.urchinSpines()
        }
    }

    private static func piece(_ a: SIMD3<Float>, _ ra: Float, _ b: SIMD3<Float>, _ rb: Float,
                              _ growth: ClosedRange<Float>, _ seed: Float) -> AquariumBranch {
        AquariumBranch(start: SIMD4(a, ra), end: SIMD4(b, rb), growth: SIMD4(growth.lowerBound, growth.upperBound, seed, 1))
    }
    private static func around(_ axis: SIMD3<Float>, spread: Float, turn: Float) -> SIMD3<Float> {
        let side = aqNormalize(simd_cross(axis, abs(axis.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let other = simd_cross(axis, side)
        return simd_normalize(axis * cos(spread) + (side * cos(turn) + other * sin(turn)) * sin(spread))
    }

    private static func staghornBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0xC0A1_57A6)
        var result: [AquariumBranch] = []
        func grow(_ from: SIMD3<Float>, _ direction: SIMD3<Float>, _ radius: Float, _ length: Float, _ level: Int, _ turn: Float) {
            var point = from, heading = direction, r = radius
            let pieces = 3
            for i in 0..<pieces {
                heading = simd_normalize(heading + SIMD3(random.range(-0.13, 0.13), 0.10, random.range(-0.13, 0.13)))
                let next = point + heading * (length / Float(pieces))
                let last = level == 3 && i == pieces - 1
                let low = Float(level) / 4 + Float(i) / Float(pieces) / 4
                let nextRadius = r * (last ? 0.62 : 0.90)
                result.append(piece(point, r, next, nextRadius, low...min(low + 0.09 + (last ? 0.2 : 0), 1), random.range(0, 9)))
                point = next; r = nextRadius
                if level < 3 && i > 0 {
                    grow(point, around(heading, spread: random.range(0.60, 0.95), turn: turn + Float(i) * 2.4),
                         r * 0.86, length * random.range(0.62, 0.86), level + 1, turn + 1.7)
                }
            }
            if level < 3 { grow(point, around(heading, spread: random.range(0.12, 0.35), turn: turn), r * 0.95, length * 0.74, level + 1, turn + 2.4) }
        }
        for i in 0..<7 {
            let a = Float(i) * 2.399963
            let out = 0.35 + 0.65 * Float(i) / 7
            grow(SIMD3(cos(a), 0, sin(a)) * 0.10 * out, simd_normalize(SIMD3(cos(a) * out, 0.85, sin(a) * out)),
                 0.052, random.range(0.40, 0.52), 1, a)
        }
        return result
    }

    private static func tableBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0x7AB1_E)
        var result = [piece(SIMD3(0, -0.45, 0), 0.17, SIMD3(0.02, -0.12, 0), 0.12, 0...0.1, 1),
                      piece(SIMD3(0.02, -0.12, 0), 0.12, SIMD3(0, 0, 0), 0.16, 0.1...0.2, 2)]
        let spokes = 17
        for i in 0..<spokes {
            let a = Float(i) / Float(spokes) * 2 * .pi + random.range(-0.1, 0.1)
            let reach = random.range(0.82, 1.08)
            var point = SIMD3<Float>(cos(a) * 0.04, 0, sin(a) * 0.04)
            var heading = a
            for step in 0..<6 {
                heading += random.range(-0.16, 0.16)
                let t = Float(step) / 6
                let next = point + SIMD3(cos(heading), 0.05 + 0.10 * t, sin(heading)) * (reach / 6)
                result.append(piece(point, 0.052 - 0.028 * t, next, 0.048 - 0.028 * t, (0.2 + 0.45 * t)...(0.28 + 0.45 * t), random.range(0, 9)))
                // Short upright branchlets make the table's bristling top.
                for k in 0..<(step == 0 ? 1 : 3) {
                    let along = simd_mix(point, next, SIMD3(repeating: Float(k) / 3))
                    let sideways = random.range(-0.085, 0.085) * (0.4 + t)
                    let base = along + SIMD3(-sin(heading), 0, cos(heading)) * sideways
                    let tip = base + SIMD3(random.range(-0.03, 0.03), random.range(0.07, 0.13), random.range(-0.03, 0.03))
                    result.append(piece(base, 0.024, tip, 0.012, 0.55...1, random.range(0, 9)))
                }
                if step > 1 {
                    let fork = heading + (step.isMultiple(of: 2) ? 0.62 : -0.62)
                    let end = next + SIMD3(cos(fork), 0.12, sin(fork)) * random.range(0.11, 0.18)
                    result.append(piece(next, 0.028, end, 0.014, 0.6...1, random.range(0, 9)))
                }
                point = next
            }
        }
        return result
    }

    private static func cauliflowerBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0xCA11)
        var result: [AquariumBranch] = []
        let count = 74
        for i in 0..<count {
            // A dome of stubby, twice-forked fingers.
            let t = (Float(i) + 0.5) / Float(count)
            let polar = acos(1 - t * 0.98), a = Float(i) * 2.399963
            let direction = SIMD3(cos(a) * sin(polar), cos(polar), sin(a) * sin(polar))
            let split = direction * random.range(0.46, 0.60)
            result.append(piece(direction * 0.10, 0.050, split, 0.058, 0...0.45, random.range(0, 9)))
            for k in 0..<3 {
                let finger = around(direction, spread: random.range(0.25, 0.55), turn: Float(k) * 2.1 + a)
                let end = split + finger * random.range(0.15, 0.27)
                result.append(piece(split, 0.052, end, 0.047, 0.45...1, random.range(0, 9)))
            }
        }
        return result
    }

    private static func fanBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0xFA9)
        var result: [AquariumBranch] = []
        func grow(_ from: SIMD3<Float>, _ angle: Float, _ radius: Float, _ level: Int) {
            guard level < 9 else { return }
            var point = from, a = angle, r = radius
            let steps = level == 0 ? 2 : 1
            for _ in 0..<steps {
                a += random.range(-0.10, 0.10)
                let length = random.range(0.105, 0.150) * (level < 2 ? 1.25 : 1)
                let next = point + SIMD3(sin(a) * length, cos(a) * length, random.range(-0.012, 0.012))
                result.append(piece(point, r, next, r * 0.86, (Float(level) / 9)...(Float(level + 1) / 9), random.range(0, 9)))
                point = next; r *= 0.86
            }
            let spread = random.range(0.24, 0.40)
            for side: Float in [-1, 1] where level < 4 || random.unit() < 0.86 {
                let next = min(max(a + side * spread - a * 0.05, -1.45), 1.45)
                grow(point, next, r * 0.92, level + 1)
            }
        }
        grow(SIMD3(0, 0, 0), 0, 0.036, 0)
        return result
    }

    /// Broad antlers that reach out before they turn up, ending in blunt stubs.
    private static func elkhornBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0xE1C_4042)
        var result: [AquariumBranch] = []
        func grow(_ from: SIMD3<Float>, _ heading: SIMD3<Float>, _ radius: Float, _ length: Float, _ level: Int) {
            let low = Float(level) / 3
            let middle = from + heading * length * 0.55
            let end = middle + simd_normalize(heading + SIMD3(0, 0.38, 0)) * length * 0.45
            result.append(piece(from, radius, middle, radius * 0.94, low...(low + 0.15), random.range(0, 9)))
            result.append(piece(middle, radius * 0.94, end, radius * 0.86, (low + 0.15)...min(low + 0.32, 1), random.range(0, 9)))
            guard level < 2 else {
                for k in 0..<4 {
                    let tip = around(heading, spread: random.range(0.25, 0.75), turn: Float(k) * 1.6 + radius * 40)
                    result.append(piece(end, radius * 0.72, end + tip * random.range(0.07, 0.15), radius * 0.52, 0.8...1, random.range(0, 9)))
                }
                return
            }
            let side = simd_normalize(simd_cross(heading, SIMD3(0, 1, 0)))
            for turn: Float in [-1, 0.15, 1] where turn != 0.15 || random.unit() < 0.6 {
                let next = simd_normalize(heading + side * turn * random.range(0.45, 0.75) + SIMD3(0, random.range(0.02, 0.22), 0))
                grow(end, next, radius * 0.80, length * random.range(0.68, 0.88), level + 1)
            }
        }
        for i in 0..<5 {
            let a = Float(i) * 1.2566 + random.range(-0.25, 0.25)
            grow(SIMD3(cos(a), 0, sin(a)) * 0.05, simd_normalize(SIMD3(cos(a), random.range(0.45, 1.1), sin(a))), 0.088, random.range(0.34, 0.46), 0)
        }
        return result
    }

    private static func pillarBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0x9111A4)
        var result: [AquariumBranch] = []
        for i in 0..<13 {
            let a = Float(i) * 2.399963, out = 0.115 * Float(i).squareRoot()
            let height = random.range(0.55, 1.15) * (1.1 - out * 1.1)
            var point = SIMD3(cos(a) * out, -0.05, sin(a) * out), heading = simd_normalize(SIMD3(cos(a) * out * 0.7, 1, sin(a) * out * 0.7))
            var radius = random.range(0.070, 0.098)
            for k in 0..<4 {
                heading = simd_normalize(heading + SIMD3(random.range(-0.09, 0.09), 0, random.range(-0.09, 0.09)))
                let next = point + heading * height / 4, narrower = radius * (k == 3 ? 0.80 : random.range(0.92, 1.05))
                result.append(piece(point, radius, next, narrower, (Float(k) / 4)...(Float(k + 1) / 4), random.range(0, 9)))
                point = next; radius = narrower
            }
        }
        return result
    }

    private static func whipBranches() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0x3417)
        var result: [AquariumBranch] = []
        for i in 0..<17 {
            let a = Float(i) * 2.399963, out = 0.030 * Float(i).squareRoot()
            var point = SIMD3(cos(a) * out, 0, sin(a) * out)
            var heading = simd_normalize(SIMD3(cos(a) * random.range(0.1, 0.5), 1, sin(a) * random.range(0.05, 0.3)))
            let length = random.range(0.85, 1.65) / 9, bow = SIMD3(random.range(-0.10, 0.10), random.range(-0.02, 0.03), random.range(-0.05, 0.05))
            for k in 0..<9 {
                heading = simd_normalize(heading + bow)
                let next = point + heading * length
                result.append(piece(point, 0.0145 - 0.0008 * Float(k), next, 0.0137 - 0.0008 * Float(k), (Float(k) / 9)...(Float(k + 1) / 9), random.range(0, 9)))
                point = next
            }
        }
        return result
    }

    private static func urchinSpines() -> [AquariumBranch] {
        var random = AquariumRandom(seed: 0x14C1)
        var result = [piece(SIMD3(0, 0.05, 0), 0.20, SIMD3(0, 0.09, 0), 0.19, 0...0.05, 1)]
        for i in 0..<190 {
            let y = 1 - (Float(i) + 0.5) / 190 * 1.45, a = Float(i) * 2.399963, flat = max(1 - y * y, 0).squareRoot()
            let out = simd_normalize(SIMD3(cos(a) * flat, y, sin(a) * flat) + SIMD3(random.range(-0.16, 0.16), random.range(-0.10, 0.10), random.range(-0.16, 0.16)))
            let root = SIMD3<Float>(0, 0.07, 0) + out * 0.17
            result.append(piece(root, 0.0105, root + out * random.range(0.30, 0.62), 0.0022, 0.1...1, random.range(0, 9)))
        }
        return result
    }
}
