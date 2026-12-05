import Metal
import simd

/// Splinters and powder thrown off by the blow and by each plate as it lets
/// go. Spawned once; the vertex shader evaluates every flight from time.
nonisolated struct TabCloseGlassDust {
    enum Kind: Float {
        case splinter, powder
    }

    struct Particle {
        var originAndKind: SIMD4<Float>
        var velocityAndBirth: SIMD4<Float>
        var optics: SIMD4<Float> // size, lifetime, phase, energy
        var motion: SIMD4<Float> // gravity, drag
    }

    private(set) var particles: [Particle] = []
    private let extent: SIMD2<Float>
    private var state: UInt32

    init(mesh: TabCloseGlassMesh, flight: TabCloseGlassFlight, seed: Float) {
        extent = mesh.extent
        state = seed.bitPattern ^ 0x7a3bcdef
        particles.reserveCapacity(2400)
        emitStrike(at: (mesh.impact - 0.5) * mesh.extent)
        emitFractureEdges(mesh.plates, flight: flight)
    }

    private mutating func unit() -> Float {
        state = state &* 1664525 &+ 1013904223
        return Float(state >> 8) / 16777216
    }

    private mutating func between(_ low: Float, _ high: Float) -> Float {
        low + (high - low) * unit()
    }

    private mutating func direction() -> SIMD2<Float> {
        let theta = unit() * 2 * .pi
        return SIMD2(cos(theta), sin(theta))
    }

    private mutating func spawn(_ kind: Kind, at position: SIMD3<Float>, moving velocity: SIMD3<Float>,
                                birth: Float, size: Float, life: Float, energy: Float) {
        let powder = kind == .powder
        particles.append(Particle(originAndKind: SIMD4(position, kind.rawValue),
                                  velocityAndBirth: SIMD4(velocity, birth),
                                  optics: SIMD4(size, life, unit(), energy),
                                  motion: SIMD4((powder ? 0.5 : TabCloseGlassFlight.gravity) * extent.y,
                                                powder ? 3.4 : 1.1, 0, 0)))
    }

    private mutating func emitStrike(at center: SIMD2<Float>) {
        for i in 0..<220 {
            let spoke = direction()
            let speed = between(0.08, 1.25)
            let v = SIMD3(spoke.x * speed, spoke.y * speed - 0.25, between(0.15, 1.3))
            let p = SIMD3(center + spoke * between(0, 0.02), 0.01)
            let isDust = i % 9 == 0
            spawn(isDust ? .powder : .splinter, at: p, moving: v, birth: between(0.0, 0.05),
                  size: isDust ? between(0.012, 0.034) : between(0.0012, 0.0050),
                  life: isDust ? between(0.25, 0.55) : between(0.55, 1.15), energy: between(0.5, 1))
        }
    }

    private mutating func emitFractureEdges(_ plates: [TabCloseGlassMesh.Plate], flight: TabCloseGlassFlight) {
        for (plate, shard) in zip(plates, flight.shards) {
            let drift = SIMD3(shard.velocityAndArrival.x, shard.velocityAndArrival.y, shard.velocityAndArrival.z)
            for i in plate.corners.indices {
                let a = plate.corners[i], b = plate.corners[(i+1) % plate.corners.count]
                // Long fracture lips shed several flakes; short ones share one.
                let number = min(5, Int(simd_distance(a,b) * 13 + unit()))
                for _ in 0..<number {
                    let origin = plate.center + a + (b-a)*unit()
                    let scatter = direction() * between(0.04, 0.34)
                    spawn(.splinter, at: SIMD3(origin, 0.012),
                          moving: drift * between(0.5, 1.2) + SIMD3(scatter.x, scatter.y - between(0, 0.3), between(0, 0.35)),
                          birth: shard.centerAndRelease.w + between(0, 0.07),
                          size: between(0.0013, 0.0058), life: between(0.5, 1.0), energy: between(0.35, 1))
                }
            }
        }
    }

    func makeBuffer(device: MTLDevice) -> MTLBuffer? {
        particles.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
    }
}
