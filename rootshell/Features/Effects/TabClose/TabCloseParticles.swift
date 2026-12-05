import Metal
import simd

/// Emitters share one instanced draw. Spawn data is immutable except for the
/// short bursts appended by the contact solver. Their trajectories and shutter
/// trails are evaluated from absolute time on the GPU.
nonisolated final class TabCloseParticles {
    enum Kind: Float {
        case splinter, powder, caustic, chip, stream, ember, glyph
    }

    struct Particle {
        var originAndKind: SIMD4<Float>
        var velocityAndBirth: SIMD4<Float>
        var optics: SIMD4<Float> // size, lifetime, rotation seed, energy
        var orbit: SIMD4<Float>  // orbital elements, or impact, rebound and slide times for glass
    }

    private(set) var buffer: MTLBuffer?
    private(set) var count = 0
    private let device: MTLDevice
    private let extent: SIMD2<Float>
    private var state: UInt32
    private var particles: [Particle] = []
    private var dirty = true
    private var impactBudget = 720
    private var latestDebrisEnd: Float = 0
    private var longestChipTail: Float = 0

    func clearTime(pileFormedAt: Float) -> Float {
        max(latestDebrisEnd, pileFormedAt + longestChipTail)
    }

    init(device: MTLDevice, extent: SIMD2<Float>, mesh: TabCloseGlassMesh?, seed: Float) {
        self.device = device
        self.extent = extent
        self.state = seed.bitPattern ^ 0x7a3bcdef
        particles.reserveCapacity(1800)
        if let mesh {
            emitStrike()
            emitFractureEdges(mesh.plates)
        } else {
            emitAccretionStreams()
            emitIncandescentGrains()
            emitTerminalTracers()
        }
    }

    private func unit() -> Float {
        state = state &* 1664525 &+ 1013904223
        return Float(state >> 8) / 16777216
    }

    private func between(_ low: Float, _ high: Float) -> Float {
        low + (high - low) * unit()
    }

    private func direction() -> SIMD2<Float> {
        let theta = unit() * 2 * .pi
        return SIMD2(cos(theta), sin(theta))
    }

    private func spawn(_ kind: Kind, at position: SIMD3<Float>, moving velocity: SIMD3<Float>,
                       birth: Float, size: Float, life: Float, energy: Float, orbit: SIMD4<Float> = .zero) {
        let phase = unit()
        var opticsTime = life
        var motion = orbit
        if kind == .splinter || kind == .chip {
            // Solve the ballistic intersection with the sloped floor once.
            // The shader uses the same impact time for the bounce and slide.
            let g = 5.1 * extent.y
            let clearance = max(0, TabCloseGlassDynamics.floorHeight(z: position.z, extentY: extent.y) - position.y)
            let down = velocity.y + TabCloseGlassDynamics.floorSlope(extent.y) * velocity.z
            let impactSpeed = sqrt(down*down + 2*g*clearance)
            let hit = (impactSpeed-down) / g
            let bounce = 2*impactSpeed*(0.15 + 0.08*energy) / g
            let slide = 0.09 + 0.09*energy
            motion = SIMD4(hit, bounce, slide, clearance)
            // For solid glass the optics time is the whole floor-entry beat.
            // Its first half is a rest, and its second half crosses the floor.
            opticsTime = 0.32 + 0.24*phase
            longestChipTail = max(longestChipTail, opticsTime)
            latestDebrisEnd = max(latestDebrisEnd, birth + hit + bounce + slide + opticsTime)
        } else if kind == .powder || kind == .caustic {
            latestDebrisEnd = max(latestDebrisEnd, birth + life)
        }
        particles.append(Particle(originAndKind: SIMD4(position, kind.rawValue),
                                  velocityAndBirth: SIMD4(velocity, birth),
                                  optics: SIMD4(size, opticsTime, phase, energy),
                                  orbit: motion))
        dirty = true
    }

    private func emitStrike() {
        let center = (SIMD2<Float>(0.41, 0.38) - 0.5) * extent
        for i in 0..<96 {
            let spoke = direction()
            let speed = between(0.05, 0.83)
            let v = SIMD3(spoke.x * speed, spoke.y * speed - 0.23, between(0.12, 0.74))
            let p = SIMD3(center + spoke * between(0, 0.016), 0.009)
            let isDust = i % 5 == 0
            spawn(isDust ? .powder : .splinter, at: p, moving: v, birth: between(0.023, 0.083),
                  size: isDust ? between(0.009, 0.029) : between(0.0011, 0.0042),
                  life: between(0.18, 0.49), energy: between(0.44, 1))
        }
    }

    private func emitFractureEdges(_ plates: [TabCloseGlassMesh.Plate]) {
        let impact = (SIMD2<Float>(0.41, 0.38) - 0.5) * extent
        for plate in plates {
            let radial = plate.center - impact
            for i in plate.corners.indices {
                let a = plate.corners[i], b = plate.corners[(i+1) % plate.corners.count]
                let length = simd_distance(a,b)
                // Long fracture lips shed several flakes. Tiny center cells
                // share a single spray rather than duplicating every seam.
                let number = min(6, Int(length * 11 + unit()))
                for _ in 0..<number {
                    let origin = plate.center + a + (b-a)*unit()
                    let flight = radial*between(0.18,0.46) + direction()*between(0.06,0.23)
                    spawn(.splinter, at: SIMD3(origin,0.01),
                          moving: SIMD3(flight.x,flight.y-between(0.12,0.52),between(0.08,0.62)),
                          birth: 0.17 + simd_length(radial)*0.11 + between(0,0.09),
                          size: between(0.0014,0.0065), life: between(0.25,0.54), energy: between(0.3,1))
                }
            }
        }
    }

    func emitContacts(_ contacts: [TabCloseGlassDynamics.Contact]) {
        for contact in contacts where impactBudget > 0 {
            let n = min(impactBudget, 2 + Int(contact.speed*9))
            let p = contact.point
            // A shaft of refracted light travels across the floor immediately
            // before the chips fan out from this particular point of contact.
            spawn(.caustic, at: p, moving: .zero, birth: contact.time,
                  size: 0.015 + 0.08*contact.speed, life: between(0.054,0.14), energy: contact.speed)
            for i in 0..<n {
                let spread = direction() * between(0.10,0.66) * sqrt(contact.speed)
                let v = SIMD3(spread.x,-between(0.13,0.71)*contact.speed,spread.y*0.5)
                let powder = i == 0 && contact.speed > 0.42
                spawn(powder ? .powder : .chip, at: p, moving: v, birth: contact.time + between(0,0.008),
                      size: powder ? between(0.014,0.035) : between(0.0011,0.0038),
                      life: between(0.075,0.20), energy: contact.speed)
            }
            impactBudget -= n
        }
    }

    private func emitAccretionStreams() {
        // Coherent streams have neighbors following the same orbit. Subtle
        // variations in inclination and angular velocity shear them over time.
        for _ in 0..<26 {
            let radius = between(0.29,0.88)
            let angle = between(-.pi,.pi)
            let slope = between(0.14,0.31)
            let phase = between(-0.27,0.32)
            let speed = between(0.9,1.6)
            let temperature = between(0.34,1)
            for j in 0..<Int(between(9,24)) {
                let orbital = SIMD4(radius + between(-0.014,0.014),
                                    angle + Float(j)*0.023 + between(-0.013,0.013),
                                    slope + between(-0.012,0.012), speed + between(-0.045,0.045))
                spawn(.stream, at: .zero, moving: .zero, birth: phase + Float(j)*0.001,
                      size: between(0.0006,0.0020), life: between(0.65,0.94),
                      energy: temperature, orbit: orbital)
            }
        }
    }

    private func emitIncandescentGrains() {
        for _ in 0..<215 {
            let orbital = SIMD4(between(0.23,0.85),between(-.pi,.pi),between(0.13,0.36),between(0.76,1.48))
            spawn(.ember, at: .zero, moving: .zero, birth: between(-0.18,0.49),
                  size: between(0.0008,0.0027), life: between(0.32,0.74),
                  energy: between(0.28,0.95), orbit: orbital)
        }
    }

    private func emitTerminalTracers() {
        // Material peeled off the outgoing screen carries its original color.
        // Choose locations uniformly on the capture, including long terminals.
        for _ in 0..<310 {
            let uv = SIMD2(unit(),unit())
            let source = (uv - 0.5) * extent
            let radius = max(0.05,simd_length(source))
            let angle = atan2(source.y,source.x)
            let orbital = SIMD4(radius,angle,between(0.17,0.25),between(0.9,1.4))
            spawn(.glyph, at: SIMD3(uv,0), moving: .zero, birth: between(0.07,0.28),
                  size: between(0.0011,0.0032), life: between(0.23,0.53),
                  energy: between(0.31,0.86), orbit: orbital)
        }
    }

    func uploadIfNeeded() {
        guard dirty else { return }
        // A new buffer keeps the previous command buffer's instance data
        // immutable. No CPU/GPU synchronization on the presentation thread.
        buffer = particles.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
        count = buffer == nil ? 0 : particles.count
        dirty = false
    }
}
