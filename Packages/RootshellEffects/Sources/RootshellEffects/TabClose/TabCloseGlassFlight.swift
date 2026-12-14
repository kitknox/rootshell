import simd

/// Closed-form flight of every shard. Nothing is simulated per frame: the
/// vertex shader evaluates the same ballistic pose from these constants.
nonisolated struct TabCloseGlassFlight {
    struct Shard {
        var centerAndRelease: SIMD4<Float>
        var velocityAndArrival: SIMD4<Float>
        var axisAndSpin: SIMD4<Float>
        var motion: SIMD4<Float> // gravity, stress tilt, unused, phase
    }

    /// Seconds for the fracture to start, and to cross one short edge.
    /// Both match TabCloseGlass.metal.
    static let crackDelay: Float = 0.012
    static let crackPace: Float = 0.11
    /// The camera sits 1/0.45 short edges in front of the pane.
    static let perspective: Float = 0.45
    /// Pane heights per second squared.
    static let gravity: Float = 4.4

    private(set) var shards: [Shard] = []
    /// When the last shard has left the frame.
    private(set) var duration: Float = 0

    init(mesh: TabCloseGlassMesh, seed: Float) {
        let gravity = Self.gravity * mesh.extent.y
        // One throw per close: the pane can lean to a side, take a harder or
        // softer blow, tumble faster, and let go over a longer or shorter front.
        var roll = seed.bitPattern ^ 0x2c1b3c6d
        func next() -> Float {
            roll = roll &* 1664525 &+ 1013904223
            return Float(roll >> 8) / 16777216
        }
        _ = next()
        let lean = (next() - 0.5) * 0.36
        let blow = 0.75 + 0.55*next()
        let tumble = 0.70 + 0.65*next()
        let front = 0.80 + 0.45*next()
        let impact = (mesh.impact - 0.5) * mesh.extent
        let half = mesh.extent / 2
        // The release front reaches the farthest corner in the same time on
        // a phone, a wide window and the settings preview.
        let farthest = simd_length(simd_max(mesh.impact, 1 - mesh.impact) * mesh.extent)
        shards.reserveCapacity(mesh.plates.count)
        for plate in mesh.plates {
            let p = plate.phase
            let a = Self.random(p, 0.314), b = Self.random(p, 0.732), c = Self.random(p, 0.127)
            let radial = plate.center - impact
            let distance = simd_length(radial)
            let outward = distance > 0.0001 ? radial / distance : SIMD2(0, -1)
            // The blow throws the middle at the viewer. The rest lets go as
            // the release front passes, with a small pop before it drops.
            let kick = exp(-2.4 * distance)
            let sideways: Float = (a - 0.5)*0.20 + lean
            let lateral = outward * (0.07 + 0.40*kick*blow) + SIMD2(sideways, 0)
            let velocity = SIMD3(lateral.x,
                                 lateral.y - (0.03 + 0.22*b) * mesh.extent.y,
                                 0.07 + 0.26*c + 0.62*kick*blow*(0.35 + 0.65*b))
            let turn = 2 * Float.pi * Self.random(p, 0.551)
            let axis = simd_normalize(SIMD3(cos(turn), sin(turn), 0.7*(c - 0.5)))
            let spin = (2.4 + 6.2*a) * tumble * (b < 0.5 ? -1 : 1)
            let arrival = Self.crackDelay + Self.crackPace*distance
            let release = 0.13 + 0.46*front*distance/farthest + 0.09*a
            shards.append(Shard(centerAndRelease: SIMD4(plate.center.x, plate.center.y, 0, release),
                                velocityAndArrival: SIMD4(velocity, arrival),
                                axisAndSpin: SIMD4(axis, spin),
                                motion: SIMD4(gravity, 0.045*(c - 0.5), 0, p)))

            let radius = plate.corners.map { simd_length($0) }.max() ?? 0
            var age: Float = 0
            while age < 3 {
                let x = plate.center.x + velocity.x*age
                let y = plate.center.y + velocity.y*age + 0.5*gravity*age*age
                let w = max(0.3, 1 - Self.perspective*velocity.z*age)
                // A shard tossed over the top edge comes back down.
                if (abs(x) - radius)/w > half.x || (y - radius)/w > half.y { break }
                age += 1.0/60
            }
            duration = max(duration, release + age)
        }
    }

    private static func random(_ x: Float, _ salt: Float) -> Float {
        let n = sin((x + salt) * 157.7) * 4375.328
        return n - floorf(n)
    }
}
