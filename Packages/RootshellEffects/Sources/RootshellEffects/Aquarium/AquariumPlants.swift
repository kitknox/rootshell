// AquariumPlants.swift
// rootshell

import Foundation
import simd

nonisolated enum AquariumPlants {
    /// Lattices the plant shaders bend into blades and tentacles.
    static let bladeColumns = 7, bladeRows = 21
    static let tentacleColumns = 9, tentacleRows = 13
    static let grassColumns = 3, grassRows = 8

    /// One frond pattern in units of plant height: stipe pieces first, then blades.
    static func kelp(seed: UInt64) -> [AquariumFrond] {
        var random = AquariumRandom(seed: seed)
        var fronds: [AquariumFrond] = []
        let stipes = 2
        for stipe in 0..<stipes {
            let x = Float(stipe) * 0.16 - 0.08 + random.range(-0.03, 0.03), z = random.range(-0.1, 0.1)
            let wander = random.range(0, 9)
            let top: Float = stipe == 0 ? 1 : random.range(0.70, 0.85)
            for piece in 0..<3 {
                fronds.append(AquariumFrond(root: SIMD4(x, top * Float(piece) / 3, z, top / 3), direction: .zero, style: SIMD4(top, 0, wander, -1)))
            }
            let blades = stipe == 0 ? 25 : 19
            for i in 0..<blades {
                let t = (0.035 + 0.955 * pow(Float(i) / Float(blades), 0.92)) * top
                let angle = Float(i) * 2.55 + random.range(-0.5, 0.5)
                let young = aqSmooth(0.80, 1.0, t / top)
                let length = random.range(1.05, 1.75) * (1 - 0.55 * young) * (0.72 + 0.28 * aqSmooth(0, 0.3, t))
                fronds.append(AquariumFrond(
                    root: SIMD4(x, t, z, length),
                    direction: SIMD4(cos(angle), random.range(0.55, 1.0), sin(angle) * 0.8, random.range(0.070, 0.105) * (1 - 0.4 * young)),
                    style: SIMD4(Float(i), random.range(-0.7, 0.7), wander, random.range(0.4, 1.9))))
            }
        }
        return fronds
    }

    /// Tentacles by pattern: a carpet of fingers, the fat bulbs of a bubble-tip
    /// anemone, and the separate round heads of a torch coral.
    static let polypPatterns = 3
    static func polyp(pattern: Int) -> [AquariumFrond] {
        var random = AquariumRandom(seed: 0xA4E + UInt64(pattern))
        if pattern == 2 { return torch(&random) }
        let bulbs = pattern == 1
        let count = bulbs ? 150 : 230
        return (0..<count).map { i in
            let t = (Float(i) + 0.5) / Float(count)
            let r = sqrt(t), angle = Float(i) * 2.399963
            let out = SIMD3(cos(angle), 0, sin(angle))
            let root = out * r * 0.58 + SIMD3(0, 0.16 * (1 - r * r), 0)
            let lean = r * r * 1.25 + random.range(-0.12, 0.12)
            let direction = simd_normalize(SIMD3(0, 1, 0) + out * lean + SIMD3(random.range(-0.1, 0.1), 0, random.range(-0.1, 0.1)))
            let length = bulbs ? random.range(0.34, 0.52) : random.range(0.50, 0.70)
            return AquariumFrond(root: SIMD4(root, length * (1 - 0.12 * (1 - r))),
                                 direction: SIMD4(direction, bulbs ? random.range(0.032, 0.040) : random.range(0.027, 0.035)),
                                 style: SIMD4(t, random.range(0, 6.28), random.range(0, 6.28), Float(pattern)))
        }
    }
    private static func torch(_ random: inout AquariumRandom) -> [AquariumFrond] {
        var fronds: [AquariumFrond] = []
        for head in 0..<8 {
            let a = Float(head) * 2.399963, out = 0.165 * Float(head).squareRoot()
            let center = SIMD3(cos(a) * out, 0.24 - out * 0.30 + random.range(-0.04, 0.04), sin(a) * out)
            let facing = simd_normalize(SIMD3(cos(a) * out * 1.4, 1, sin(a) * out * 1.4))
            for i in 0..<30 {
                // Each head opens like a pom-pom, a little past its own equator.
                let up = 1 - (Float(i) + 0.5) / 30 * 1.15, turn = Float(i) * 2.399963 + Float(head), flat = max(1 - up * up, 0).squareRoot()
                let local = SIMD3(cos(turn) * flat, up, sin(turn) * flat)
                let direction = simd_normalize(simd_quatf(from: SIMD3(0, 1, 0), to: facing).act(local) + SIMD3(0, 0.15, 0))
                fronds.append(AquariumFrond(root: SIMD4(center + direction * 0.05, random.range(0.24, 0.34)),
                                            direction: SIMD4(direction, random.range(0.0155, 0.0195)),
                                            style: SIMD4(random.unit(), random.range(0, 6.28), random.range(0, 6.28), 2)))
            }
        }
        return fronds
    }

    /// Loosely scattered shoots of strap-leaved seagrass, in units of their height.
    static func grass() -> [AquariumFrond] {
        var random = AquariumRandom(seed: 0x6EA55)
        return (0..<11).flatMap { shoot -> [AquariumFrond] in
            let r = ((Float(shoot) + 0.5) / 11).squareRoot() * 0.62, angle = Float(shoot) * 2.399963 + random.range(-0.4, 0.4)
            let root = SIMD3(cos(angle) * r, 0, sin(angle) * r), tilt = random.range(0, 2 * .pi)
            // Two or three blades share a root and part ways above it.
            return (0..<(shoot % 3 == 0 ? 2 : 3)).map { blade in
                let away = tilt + Float(blade) * 2.2, lean = random.range(0.08, 0.40)
                return AquariumFrond(root: SIMD4(root + SIMD3(cos(away), 0, sin(away)) * 0.012, random.range(0.55, 1.10)),
                                     direction: SIMD4(cos(away) * lean, 0, sin(away) * lean, random.range(0.0115, 0.0175)),
                                     style: SIMD4(random.range(0, 2 * .pi), random.unit(), random.range(0, 6.28), random.range(-0.6, 0.6)))
            }
        }
    }

    /// Kelp stands at the sides and behind the reef, reaching for the surface.
    static func stand(at destination: AquariumDestination, density: Double, halfWidth: Float) -> [AquariumInstance] {
        var random = AquariumRandom(seed: destination.seed ^ 0x5EA_BEEF)
        let most = min(max(16 + halfWidth * 2.4, 18), 46) * destination.kelp
        let count = Int((most * Float(density)).rounded())
        // A forest closes in from both sides; elsewhere kelp keeps to the edges.
        let inner: Float = destination.site == .forest ? 0.62 : 0.80
        let plants = (0..<count).map { i -> AquariumInstance in
            let side: Float = i.isMultiple(of: 2) ? -1 : 1
            let row = i % 5
            let z: Float = row < 3 ? random.range(-3.6, -1.6) : (row == 4 ? random.range(-9, -7) : random.range(-6.5, -4.5))
            let spread = (AquariumTank.eye.z - z) / AquariumTank.focus
            let edge = row == 4 ? random.range(0.20, 0.95) : random.range(row < 3 ? inner : 0.55, 1.04)
            let position = SIMD3(side * edge * halfWidth * spread + side * 0.15, AquariumTank.floor - 0.05, z)
            // A few stop short of the surface; the rest nearly touch it.
            let height = i % 3 == 1 ? random.range(4.2, 6.2) : random.range(6.6, 8.2)
            let turn = random.range(0, 2 * .pi)
            return AquariumInstance(model: AquariumMatrix.transform(position: position, forward: SIMD3(cos(turn), 0, sin(turn))),
                                    parameters: SIMD4(6, random.unit(), random.range(0, 20), height), detail: .one)
        }
        return plants.sorted { $0.model.columns.3.z > $1.model.columns.3.z }
    }

    /// Seagrass gathers in drifts on the open sand, never near the rootshell hash.
    static func meadow(at destination: AquariumDestination, density: Double, halfWidth: Float, obstacles: [SIMD4<Float>]) -> [AquariumInstance] {
        guard destination.seagrass > 0, density > 0 else { return [] }
        var random = AquariumRandom(seed: destination.seed ^ 0x6EA_D03)
        let share = destination.seagrass * Float(min(density / 0.75, 1.2))
        let sparse = 0.42 - 0.44 * share.squareRoot()
        let drift = SIMD3(random.range(-50, 50), 0, random.range(-50, 50))
        return (0..<Int(min(80 + halfWidth * 64, 640))).compactMap { _ in
            // Even over the picture: the far floor covers more ground.
            let z = 2.4 - 13 * pow(random.unit(), 1.25)
            let x = random.range(-1.08, 1.08) * halfWidth * (AquariumTank.eye.z - z) / AquariumTank.focus
            let tone = random.unit(), phase = random.range(0, 6.28), turn = random.range(0, 6.28), size = random.range(0.60, 1.05)
            // Blades lean, so the clearing is wider than the mark itself.
            guard abs(x) > AquariumTank.mark.halfWidth + 1.05 || z < AquariumTank.mark.back - 1.1 else { return nil }
            let cover = AquariumSeabed.noise(SIMD3(x * 0.42, 0.5, z * 0.30) + drift) - sparse
            // Drifts thin out and shorten toward their edges.
            let thick = aqSmooth(0, 0.30, cover)
            guard cover > 0, random.unit() < 0.35 + 0.65 * thick,
                  obstacles.allSatisfy({ simd_distance($0.xyz, SIMD3(x, AquariumTank.floor, z)) > $0.w * 0.85 }) else { return nil }
            let height = size * (0.55 + 0.45 * thick) * (z > 0 ? 0.72 : 1)
            return AquariumInstance(model: AquariumMatrix.transform(position: SIMD3(x, AquariumSeabed.height(x, z) - 0.02, z), forward: SIMD3(cos(turn), 0, sin(turn))),
                                    parameters: SIMD4(10, tone, phase, height), detail: SIMD4(thick, 0, 0, 1))
        }
    }
}
