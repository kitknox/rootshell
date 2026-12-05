import simd

/// Fixed-step rigid bodies in camera space. The camera looks down -Z and
/// gravity points down +Y. Simulation time spans one close, independent of
/// whether a particular device presents at 30, 60 or 120 Hz.
nonisolated final class TabCloseGlassDynamics {
    struct Pose {
        var rotation: SIMD4<Float>
        var centerAndRelease: SIMD4<Float>
        var velocityAndImpact: SIMD4<Float>
        var spinAndFloorTravel: SIMD4<Float>
    }

    struct Contact {
        var point: SIMD3<Float>
        var speed: Float
        var phase: Float
        var time: Float
    }

    /// Once a returning edge catches, the last motion is a rock about that edge.
    /// Keep the contact in world space as the broad face tips onto the pile.
    private struct Landing {
        let start: Float
        let duration: Float
        let orientation: simd_quatf
        let restingOrientation: simd_quatf
        let corner: SIMD3<Float>
        let pivot: SIMD3<Float>
        let slide: SIMD3<Float>
    }

    private struct Body {
        var center: SIMD3<Float>
        var rotation = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        var velocity: SIMD3<Float>
        var spin: SIMD3<Float>
        let inverseInertia: SIMD3<Float>
        let corners: [SIMD3<Float>]
        let phase: Float
        let releaseTime: Float
        var lastImpact: Float = -1
        var strongestContact: Float = 0
        var firstTouch: Float?
        var landing: Landing?
        var restTime: Float?
        var burialDepth: Float = 0
        var asleep: Bool { restTime != nil }

        // Inverse inertia in world space. Mass is factored out of both sides
        // of the impulse equation, so only the shape tensor is needed.
        func angularResponse(to torque: SIMD3<Float>) -> SIMD3<Float> {
            rotation.act(inverseInertia * rotation.inverse.act(torque))
        }

        func inverseEffectiveMass(at arm: SIMD3<Float>, along axis: SIMD3<Float>) -> Float {
            let torque = simd_cross(arm, axis)
            return 1 + simd_dot(torque, angularResponse(to: torque))
        }

        mutating func apply(_ impulse: SIMD3<Float>, at arm: SIMD3<Float>) {
            velocity += impulse
            spin += angularResponse(to: simd_cross(arm, impulse))
        }
    }

    /// Sleeping fragments leave a height field on the floor. Later arrivals
    /// can land on their pile without a quadratic shard-pair collision pass.
    private struct Floor {
        let extent: SIMD2<Float>
        let columns: Int
        let rows = 48
        private var heights: [Float]

        init(extent: SIMD2<Float>) {
            self.extent = extent
            columns = max(48, min(224, Int(extent.x * 82)))
            heights = Array(repeating: 0, count: columns * rows)
        }

        var slope: Float { TabCloseGlassDynamics.floorSlope(extent.y) }
        var normal: SIMD3<Float> { simd_normalize(SIMD3(0, -1, -slope)) }

        func baseHeight(z: Float) -> Float {
            TabCloseGlassDynamics.floorHeight(z: z, extentY: extent.y)
        }

        private func index(_ coordinate: Float, count: Int) -> Int {
            max(0, min(count - 1, Int(coordinate * Float(count))))
        }

        private func cell(_ p: SIMD3<Float>) -> SIMD2<Int> {
            SIMD2(index(p.x / extent.x + 0.5, count: columns), index((p.z + 0.45) / 1.25, count: rows))
        }

        func penetration(_ p: SIMD3<Float>) -> Float {
            let c = cell(p)
            return (p.y - baseHeight(z: p.z) + heights[c.y * columns + c.x]) / sqrt(1 + slope * slope)
        }

        mutating func deposit(_ body: Body) {
            let points = body.corners.map { body.center + body.rotation.act($0) }
            var low = SIMD2(columns - 1, rows - 1)
            var high = SIMD2(0, 0)
            var top: Float = 0
            for p in points {
                let c = cell(p)
                low = SIMD2(min(low.x, c.x), min(low.y, c.y))
                high = SIMD2(max(high.x, c.x), max(high.y, c.y))
                top = max(top, baseHeight(z: p.z) - p.y)
            }
            // Leave a shallow support mound, keeping narrow spikes and the
            // corners of its AABB from becoming an invisible solid platform.
            top = min(0.047, top)
            for j in low.y...high.y {
                for i in low.x...high.x {
                    let dx = Float(2*i-low.x-high.x) / Float(high.x-low.x+1)
                    let dz = Float(2*j-low.y-high.y) / Float(high.y-low.y+1)
                    let support = top * max(0, 1 - dx*dx - dz*dz)
                    let k = j * columns + i
                    heights[k] = max(heights[k], support)
                }
            }
        }
    }

    static func floorSlope(_ extentY: Float) -> Float { 0.082 * extentY }

    static func floorHeight(z: Float, extentY: Float) -> Float {
        0.418 * extentY - floorSlope(extentY) * z
    }

    private(set) var settledAt: Float?
    // Once most plates have formed a pile, lower each along its own contact
    // timeline. A late arrival can still finish bouncing while an early one sinks.
    private(set) var pileFormedAt: Float?
    private(set) var floorClearAt: Float?
    private var sleepingCount = 0
    private let step: Float = 1.0 / 200
    private(set) var poses: [Pose] = []
    private(set) var contacts: [Contact] = []
    private var bodies: [Body] = []
    private var floor: Floor
    private var time: Float = 0
    private let gravity: Float

    init(mesh: TabCloseGlassMesh) {
        floor = Floor(extent: mesh.extent)
        gravity = 6.5 * mesh.extent.y
        for plate in mesh.plates {
            let p = plate.phase
            let j = Self.random(p, 0.314)
            let k = Self.random(p, 0.732)
            let radial = plate.center - (SIMD2<Float>(0.41, 0.38) - 0.5) * mesh.extent
            let distance = simd_length(radial)
            let kick = exp(-distance * 2.6)
            let velocity = SIMD3(radial.x * 0.51 + (j - 0.5) * 0.22,
                                 -(0.12 + 0.34*k + 0.22*kick) * mesh.extent.y,
                                 0.09 + k * 0.42 + kick * 0.42)
            var corners: [SIMD3<Float>] = []
            var variance = SIMD3<Float>.zero
            for vertex in plate.corners {
                for depth in [Float(0), -plate.thickness] {
                    let r = SIMD3(vertex, depth)
                    corners.append(r)
                    variance += r*r
                }
            }
            variance /= Float(corners.count)
            let inertia = SIMD3(variance.y + variance.z, variance.x + variance.z, variance.x + variance.y)
            let inverse = 1 / simd_max(inertia, SIMD3(repeating: 0.00005))
            let spin = SIMD3((p - 0.48) * 10, (k - 0.48) * 8, (j - 0.50) * 7)
            bodies.append(Body(center: SIMD3(plate.center, 0), velocity: velocity, spin: spin,
                               inverseInertia: inverse, corners: corners, phase: p,
                               releaseTime: 0.16 + 0.11*min(1.6, distance) + 0.068*j))
        }
        poses.reserveCapacity(bodies.count)
    }

    private static func random(_ x: Float, _ salt: Float) -> Float {
        let n = sin((x + salt) * 157.7) * 4375.328
        return n - floorf(n)
    }

    func advance(to presentationTime: Float) {
        contacts.removeAll(keepingCapacity: true)
        while settledAt == nil, time + step <= presentationTime {
            time += step
            for i in bodies.indices where !bodies[i].asleep && time >= bodies[i].releaseTime {
                // Mutate a local value so the contact solver can also update
                // the floor and queue impact emitters without overlapping access.
                var body = bodies[i]
                integrate(&body)
                bodies[i] = body
                if body.asleep {
                    sleepingCount += 1
                    if pileFormedAt == nil, sleepingCount*5 >= bodies.count*4 { pileFormedAt = time }
                    if sleepingCount == bodies.count { settledAt = time }
                }
            }
        }
        let remainder = max(0, presentationTime - time)
        poses.removeAll(keepingCapacity: true)
        var lastBurial: Float = 0
        for body in bodies {
            let age = max(0, presentationTime - body.releaseTime)
            let x = min(1, age / 0.14)
            let release = x*x*(3-2*x)
            let dt = body.asleep || body.landing != nil || age == 0 ? 0 : remainder
            let q = Self.rotated(body.rotation, by: body.spin, dt: dt)
            let flash = body.strongestContact * exp(-34 * (presentationTime - body.lastImpact))
            var floorTravel: Float = 0
            if let pileFormedAt, let rest = body.restTime {
                let start = max(rest + 0.14, pileFormedAt + 0.17) + 0.14 * body.phase
                // Narrow splinters slip beneath the surface first. A tall lip
                // stays visible until the full thickness of the shard passes.
                let duration = 0.30 + min(0.36, sqrt(body.burialDepth))
                let u = min(1, max(0, (presentationTime - start) / duration))
                floorTravel = body.burialDepth * u*u*(3-2*u)
                lastBurial = max(lastBurial, start + duration)
            }
            poses.append(Pose(rotation: q.vector,
                              centerAndRelease: SIMD4(body.center + body.velocity*dt, release),
                              velocityAndImpact: SIMD4(body.velocity, flash),
                              spinAndFloorTravel: SIMD4(body.spin, floorTravel)))
        }
        if settledAt != nil { floorClearAt = lastBurial }
    }

    private static func rotated(_ q: simd_quatf, by spin: SIMD3<Float>, dt: Float) -> simd_quatf {
        let speed = simd_length(spin)
        guard speed > 0.0001, dt > 0 else { return q }
        return simd_normalize(simd_quatf(angle: speed*dt, axis: spin/speed) * q)
    }

    private func integrate(_ body: inout Body) {
        if let landing = body.landing {
            settle(&body, landing: landing)
            return
        }
        body.velocity.y += gravity * step
        body.velocity.z -= 0.44 * step
        body.velocity *= 1 - 0.42 * step
        body.spin *= 1 - 0.28 * step
        body.center += body.velocity * step
        body.rotation = Self.rotated(body.rotation, by: body.spin, dt: step)

        var maximum: Float = 0
        var contactPoint = SIMD3<Float>.zero
        let normal = floor.normal
        var supported = false
        // Resolve the deepest corner, then the next point in the manifold.
        // The second contact keeps an edge or flat face from rocking forever.
        for _ in 0..<3 {
            var deepest: Float = 0
            var arm = SIMD3<Float>.zero
            for corner in body.corners {
                let r = body.rotation.act(corner)
                let penetration = floor.penetration(body.center + r)
                if penetration > deepest {
                    deepest = penetration
                    arm = r
                }
            }
            guard deepest > 0 else { break }
            supported = true
            body.center += normal * (deepest * 0.68)
            let v = body.velocity + simd_cross(body.spin, arm)
            let incoming = -simd_dot(v, normal)
            guard incoming > 0 else { continue }
            let restitution: Float = incoming > 0.38 ? 0.25 : 0.015
            let impulse = (1 + restitution) * incoming / body.inverseEffectiveMass(at: arm, along: normal)
            body.apply(normal * impulse, at: arm)
            let lateral = v + normal * incoming
            let speed = simd_length(lateral)
            if speed > 0.0001 {
                let tangent = lateral / speed
                let friction = min(0.49 * impulse, speed / body.inverseEffectiveMass(at: arm, along: tangent))
                body.apply(-tangent * friction, at: arm)
            }
            if incoming > maximum {
                maximum = incoming
                contactPoint = body.center + arm
            }
        }
        if maximum > 0.35, time - body.lastImpact > 0.052 {
            body.lastImpact = time
            body.strongestContact = min(1, maximum / 2.8)
            contacts.append(Contact(point: contactPoint, speed: body.strongestContact, phase: body.phase, time: time))
        }
        if supported {
            body.spin *= exp(-9*step)
            body.velocity *= exp(-4*step)
            let firstTouch = body.firstTouch ?? time
            body.firstTouch = firstTouch
            if time - firstTouch >= 0.15 + 0.10 * body.phase {
                beginLanding(&body)
            }
        }
    }

    private func beginLanding(_ body: inout Body) {
        let corner = body.corners.max { a, b in
            floor.penetration(body.center + body.rotation.act(a)) <
            floor.penetration(body.center + body.rotation.act(b))
        }!
        let arm = body.rotation.act(corner)
        var face = body.rotation.act(SIMD3(0,0,1))
        if simd_dot(face, floor.normal) < 0 { face = -face }
        // Irregular lips and previously landed neighbors prop up a plate.
        // Keep its yaw and choose the nearer face so it never does a last flip.
        let azimuth = body.phase * 37
        let lean = 0.055 + 0.20 * Self.random(body.phase, 0.82)
        let restNormal = simd_normalize(floor.normal + lean * SIMD3(cos(azimuth), 0, sin(azimuth)))
        let target = simd_quatf(from: face, to: restNormal) * body.rotation
        let drift = body.velocity + simd_cross(body.spin, arm)
        body.landing = Landing(start: time, duration: 0.24 + 0.13 * body.phase,
                               orientation: body.rotation, restingOrientation: target,
                               corner: corner, pivot: body.center + arm,
                               slide: SIMD3(drift.x, 0, drift.z))
    }

    private func settle(_ body: inout Body, landing: Landing) {
        let u = min(1, (time - landing.start) / landing.duration)
        // A small overshoot is the opposite lip tapping the floor. The cubic
        // envelope removes both displacement and angular speed at the end.
        let remaining = (1-u)*(1-u)*(1-u)
        let tip = 1 - remaining * cos(5.6*u)
        let q = simd_slerp(landing.orientation, landing.restingOrientation, tip)
        let slideTime = landing.duration * (1-remaining) / 3
        var center = landing.pivot + landing.slide * slideTime - q.act(landing.corner)
        var depth = -Float.infinity
        for corner in body.corners {
            depth = max(depth, floor.penetration(center + q.act(corner)))
        }
        center.y -= depth * sqrt(1 + floor.slope * floor.slope)
        body.velocity = (center - body.center) / step
        let dq = q * body.rotation.inverse
        body.spin = dq.imag * (dq.real >= 0 ? 2/step : -2/step)
        body.center = center
        body.rotation = q
        if u >= 1 {
            body.restTime = time
            // Include the full height above the bare plane, even for a piece
            // supported by other glass. Use the highest corner of either face.
            for corner in body.corners {
                let p = center + q.act(corner)
                body.burialDepth = max(body.burialDepth, floor.baseHeight(z: p.z) - p.y)
            }
            body.burialDepth += 0.002
            body.velocity = .zero
            body.spin = .zero
            floor.deposit(body)
        }
    }
}
