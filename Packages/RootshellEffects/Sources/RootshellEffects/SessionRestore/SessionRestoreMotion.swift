import Foundation
import simd

/// Where one pane belongs on the stage, all as fractions of it.
nonisolated struct SessionRestoreSlot: Equatable {
    var center: SIMD2<Float>
    var size: SIMD2<Float>
    /// The pane's cursor cell inside it: center and size.
    var cursor: SIMD4<Float>?

    var area: Float { size.x * size.y }
}

/// A long lens looking slightly down. At `target`'s distance the view is
/// exactly one stage wide, which is where panes land.
nonisolated struct SessionRestoreCamera {
    static let distance: Float = 8.6
    private static let pitch: Float = 13, yaw: Float = -7
    /// The angles that turn a slab to face the lens.
    static let facing = SIMD3<Float>(-pitch, yaw, 0)

    let isPortrait: Bool
    let tangent: SIMD2<Float>
    let target: SIMD3<Float>
    let position: SIMD3<Float>
    let right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>

    init(aspect: Float) {
        isPortrait = aspect < 1
        let x: Float = isPortrait ? 0.226 : 0.205 * max(1, aspect * 1.18)
        tangent = SIMD2(x, x / aspect)
        target = SIMD3(-0.13, isPortrait ? 0.42 : 0.50, 0.1)
        let turn = Self.rotation(Self.facing)
        right = turn.act(SIMD3(1, 0, 0))
        up = turn.act(SIMD3(0, 1, 0))
        forward = turn.act(SIMD3(0, 0, -1))
        position = target - forward * Self.distance
    }

    /// Pitch, yaw and roll in degrees.
    static func rotation(_ angles: SIMD3<Float>) -> simd_quatf {
        let a = angles * (.pi / 180)
        return simd_quatf(angle: a.y, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: a.x, axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: a.z, axis: SIMD3(0, 0, 1))
    }

    var halfField: SIMD2<Float> { tangent * Self.distance }

    func point(_ fraction: SIMD2<Float>) -> SIMD3<Float> {
        target + right * ((fraction.x * 2 - 1) * halfField.x) + up * ((1 - fraction.y * 2) * halfField.y)
    }
}

/// The cast and its timing, with no drawing in it. Every move starts from
/// wherever a slab is, so an answer can come at any moment.
nonisolated final class SessionRestoreMotion {
    struct Body {
        var place = SIMD3<Float>.zero        // x, height above rest, z
        var placeVelocity = SIMD3<Float>.zero
        var angles = SIMD3<Float>.zero
        var angleVelocity = SIMD3<Float>.zero
        var half = SIMD3<Float>(0.3, 0.3, SessionRestoreMotion.thickness)
        var halfVelocity = SIMD3<Float>.zero
        var squash: Float = 0, squashVelocity: Float = 0
        var open: Float = 1, openVelocity: Float = 0
        var lamp: Float = 0.9
        var look = SIMD2<Float>.zero
        var slot = 0
        /// Has no pane of its own and slips into another one.
        var isSpare = false
    }

    /// What the renderer draws.
    struct Slab {
        var center = SIMD3<Float>.zero
        var rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var half = SIMD3<Float>.zero
        var radius: Float = 0, margin: Float = 0
        var eye = SIMD4<Float>.zero
        var lamp: Float = 0, glow: Float = 0, live: Float = 0, eyeFade: Float = 0
        var slot = 0
        var color = 0
    }

    static let thickness: Float = 0.12
    static let landing: Float = 0.64
    static let maximumSlabs = 8
    private static let radius: Float = 0.15, margin: Float = 0.075
    private static let gravity: Float = 17

    private static let tallCast: [SIMD3<Float>] = [
        SIMD3(0.62, 0.50, thickness), SIMD3(0.56, 0.36, thickness), SIMD3(0.34, 0.42, thickness), SIMD3(0.27, 0.27, thickness),
    ]
    private static let wideCast: [SIMD3<Float>] = [
        SIMD3(0.66, 0.60, thickness), SIMD3(0.58, 0.36, thickness), SIMD3(0.33, 0.40, thickness), SIMD3(0.27, 0.27, thickness),
    ]
    private static let tallSleepers = slumped(tallCast)
    private static let wideSleepers = slumped(wideCast)

    private enum Act { case resting, awake(Float), gathering(Float), landing }

    private(set) var bodies: [Body] = []
    private(set) var camera = SessionRestoreCamera(aspect: 1)
    /// Strength of the floor and of the shadow slabs in the air throw on the page.
    private(set) var ground: Float = 1
    private(set) var airShadow: Float = 0

    private var act = Act.resting
    private var clock: Float = 0
    private var slots: [SessionRestoreSlot] = []
    private var cast: [SIMD3<Float>] = []
    private var sleepers: [(x: Float, z: Float, angles: SIMD3<Float>)] = []
    private var captured: [(slab: Slab, angles: SIMD3<Float>)] = []
    private var capturedGround: Float = 1

    init(aspect: Float) { setAspect(aspect) }

    /// Calm enough to draw at half the frame rate.
    var isDozing: Bool {
        if case .resting = act { return clock > 5 }
        return false
    }

    func setAspect(_ aspect: Float) {
        let wasPortrait = camera.isPortrait
        camera = SessionRestoreCamera(aspect: max(aspect, 0.1))
        guard cast.isEmpty || camera.isPortrait != wasPortrait else { return }
        cast = camera.isPortrait ? Self.tallCast : Self.wideCast
        sleepers = camera.isPortrait ? Self.tallSleepers : Self.wideSleepers
        guard bodies.isEmpty else { return }
        // They drop in one after another.
        let order: [Float] = [0, 2, 1, 3], lean: [Float] = [5, -9, 8, -14]
        bodies = cast.indices.map { i in
            var body = Body()
            body.half = cast[i]
            body.place = SIMD3(standing(i).x, 2.1 + order[i] * 0.75, standing(i).z)
            body.placeVelocity.y = -2
            body.angles = SIMD3(0, standing(i).yaw, lean[i])
            return body
        }
    }

    // MARK: - Cues

    /// The server answered: on your feet.
    func wake() {
        guard case .resting = act else { return }
        act = .awake(clock)
    }

    /// The layout is known but its panes have not drawn yet.
    func gather(into slots: [SessionRestoreSlot]) {
        if case .landing = act { return }
        guard !slots.isEmpty else { return }
        let isNew: Bool = if case .gathering = act { slots.count != self.slots.count } else { true }
        self.slots = Array(slots.prefix(Self.maximumSlabs))
        guard isNew else { return }
        assign()
        act = .gathering(clock)
    }

    func land(on slots: [SessionRestoreSlot]) {
        guard !slots.isEmpty else { return }
        let slots = Array(slots.prefix(Self.maximumSlabs))
        if case .landing = act {
            // A keyboard or a toolbar can resize panes on the way down.
            if slots.count == self.slots.count { self.slots = slots }
            return
        }
        let changed = slots.count != self.slots.count
        self.slots = slots
        if changed { assign() }
        captured = bodies.indices.map { (slab($0), bodies[$0].angles) }
        capturedGround = ground
        act = .landing
    }

    /// The largest slab takes the largest pane. Panes beyond the cast split
    /// off a slab already there; slabs beyond the panes slip into one.
    private func assign() {
        let order = slots.indices.sorted { slots[$0].area > slots[$1].area }
        let count = bodies.count
        for k in order.indices {
            if k < count {
                bodies[k].slot = order[k]
                bodies[k].isSpare = false
            } else {
                var twin = bodies[k % count]
                twin.slot = order[k]
                twin.half *= SIMD3(0.62, 0.62, 1)
                twin.place.x += 0.18
                twin.place.z += 0.16
                bodies.append(twin)
            }
        }
        for k in bodies.indices where k >= order.count {
            bodies[k].slot = order[k % order.count]
            bodies[k].isSpare = true
        }
    }

    // MARK: - Frames

    /// `landed` is the time since the landing began, kept by the caller so
    /// dropped frames never make it late.
    func step(_ elapsed: Float, landed: Float) -> [Slab] {
        if case .landing = act { return landingFrame(landed) }
        let count = max(1, Int((elapsed * 240).rounded()))
        for _ in 0..<count { advance(elapsed / Float(count)) }
        return bodies.indices.map(slab)
    }

    private func advance(_ dt: Float) {
        let before = clock
        clock += dt
        var airborne = false
        if case .gathering = act { airborne = true }
        let fade = 1 - exp(-dt * 9)
        ground += ((airborne ? 0 : 1) - ground) * fade
        airShadow += ((airborne ? 1 : 0) - airShadow) * fade

        // One sleeper keeps nodding off onto its neighbor.
        let nod = nodTime(clock), nodBefore = nodTime(before)
        if case .resting = act, clock > 4, bodies.count > 2 {
            if nodBefore < 0.30, nod >= 0.30 {
                bodies[0].angleVelocity.z -= 26
                bodies[0].placeVelocity.x += 0.16
                bodies[2].angleVelocity.z += 48
                bodies[2].squashVelocity += 1.1
            }
        }
        for i in bodies.indices { advance(i, dt, nod: nod, from: before) }
    }

    private func nodTime(_ t: Float) -> Float { t < 4 ? -1 : (t - 4).truncatingRemainder(dividingBy: 6.4) }

    private func advance(_ i: Int, _ dt: Float, nod: Float, from before: Float) {
        var b = bodies[i]
        let n = Float(i)
        var x: Float, z: Float, angles: SIMD3<Float>, half = i < cast.count ? cast[i] : b.half
        var open: Float = 1, lamp: Float = 0.95, look = SIMD2<Float>(0, 0), lift: Float?
        let blink = Self.blink(clock + n * 1.7)
        let stand = standing(i)

        func rest() {
            // Awake on arrival, then the eyelids win.
            let sleepy = Self.smooth(1.3 + 0.25 * n, 2.9 + 0.3 * n, clock), sleeper = sleepers[i % sleepers.count]
            x = stand.x + (sleeper.x - stand.x) * sleepy
            z = stand.z + (sleeper.z - stand.z) * sleepy
            let up = SIMD3<Float>(0, stand.yaw, 0)
            angles = up + (sleeper.angles - up) * sleepy
            angles.z += sin(clock * 1.25 + n * 1.9) * 0.45 * sleepy
            let heavy: Float = [0.14, 0.12, 0.34, 0.12][i % 4] + 0.05 * sin(clock * 1.25 + n * 1.9)
            open = (1 + (heavy - 1) * sleepy) * (sleepy < 0.9 ? blink : 1)
            lamp = 0.95 - 0.42 * sleepy + 0.06 * sin(clock * 1.25 + n * 1.9) * sleepy
            look = SIMD2(0.26 * sin(clock * 1.9 + n * 2.1), 0.10) * (1 - sleepy) + SIMD2(0, -0.12) * sleepy
            if i == 2, nod > 0.30, nod < 1.7, sleepy > 0.9 {
                open = nod < 1.3 ? 1.05 : 0.5
                lamp = 1
                look = SIMD2(nod < 0.85 ? 0.30 : -0.22, 0.05)
            } else if i == 0, nod > 0.34, nod < 0.95 {
                open = 0.45
            }
        }

        x = stand.x; z = stand.z; angles = SIMD3(0, stand.yaw, 0)
        switch act {
        case .resting, .landing:
            rest()
        case .awake(let start):
            let t = clock - start, cue = 0.04 + 0.10 * n
            guard t >= cue else { rest(); break }
            open = 1.12 * blink
            lamp = 1.12
            look = SIMD2(0.08 * sin(clock * 2.3 + n), 0.26)
            angles.z = 2.5 * sin(clock * 5 + n * 2)
            // A hop on waking, then an impatient bounce now and then.
            let beat = (t - cue).truncatingRemainder(dividingBy: 1.25), last = beat - dt
            if b.place.y < 0.02, last < 0 { b.placeVelocity.y = t - cue < 0.2 ? 3.4 : 2.1 }
        case .gathering(let start):
            let isLate = bodies.count > 1 && i == min(bodies.count, slots.count) - 1
            guard clock - start >= (isLate ? 0.24 : 0.035 * n) else { rest(); open = 1; lamp = 1.1; break }
            let slot = slots[min(b.slot, slots.count - 1)], scale: Float = 0.60
            let middle = SIMD2<Float>(0.5, 0.5)
            let center = camera.point(middle + (slot.center - middle) * scale) + camera.up * 0.08
                + camera.forward * (b.isSpare ? 0.25 : 0)
            half = SIMD3(slot.size * camera.halfField * scale - 0.022, Self.thickness)
            half = b.isSpare ? SIMD3(0.06, 0.06, 0.04) : simd_max(half, SIMD3(repeating: 0.05))
            angles = SessionRestoreCamera.facing + SIMD3(1.6 * sin(clock * 1.7 + n), 2 * sin(clock * 1.3 + n * 2), sin(clock * 2 + n * 1.6))
            x = center.x
            z = center.z
            lift = center.y + 0.02 * sin(clock * 2.4 + n) - restHeight(b.angles, b.half)
            open = 1.1 * blink
            lamp = b.isSpare ? 0 : 1.1
            look = simd_clamp((SIMD2(0.5, 0.5) - slot.center) * SIMD2(0.8, -0.8), SIMD2(repeating: -0.3), SIMD2(repeating: 0.3))
        }

        func spring(_ value: inout SIMD3<Float>, _ velocity: inout SIMD3<Float>, to goal: SIMD3<Float>, _ w: Float, _ damping: Float) {
            velocity += ((goal - value) * w * w - velocity * 2 * damping * w) * dt
            value += velocity * dt
        }
        if let lift {
            spring(&b.place, &b.placeVelocity, to: SIMD3(x, lift, z), 13, 0.66)
        } else {
            let y = b.place.y, vy = b.placeVelocity.y
            spring(&b.place, &b.placeVelocity, to: SIMD3(x, y, z), 8, 0.8)
            b.placeVelocity.y = vy - Self.gravity * dt
            b.place.y = y + b.placeVelocity.y * dt
            if b.place.y <= 0 {
                b.place.y = 0
                let impact = -b.placeVelocity.y
                if impact > 0.7 {
                    b.squashVelocity -= min(impact, 5) * 0.62
                    b.angleVelocity.z += (i % 2 == 0 ? 1 : -1) * impact * 5
                    b.placeVelocity.y = impact * 0.30
                } else {
                    b.placeVelocity.y = 0
                }
            }
        }
        spring(&b.angles, &b.angleVelocity, to: angles, 10.5, 0.52)
        spring(&b.half, &b.halfVelocity, to: half, 13, 0.72)
        b.squashVelocity += (-b.squash * 19 * 19 - b.squashVelocity * 2 * 0.30 * 19) * dt
        b.squash += b.squashVelocity * dt
        b.openVelocity += ((open - b.open) * 26 * 26 - b.openVelocity * 2 * 0.78 * 26) * dt
        b.open += b.openVelocity * dt
        b.lamp += (lamp - b.lamp) * (1 - exp(-dt * 9))
        b.look += (look - b.look) * (1 - exp(-dt * 11))
        bodies[i] = b
    }

    private func slab(_ i: Int) -> Slab {
        let b = bodies[i]
        let breath = 0.010 * sin(clock * 1.25 + Float(i) * 1.9)
        let stretch = min(max(b.squash + breath + min(max(b.placeVelocity.y, -3), 3) * 0.012, -0.24), 0.2)
        var slab = Slab()
        slab.half = simd_max(b.half * SIMD3(1 - stretch * 0.5, 1 + stretch, 1), SIMD3(0.02, 0.02, 0.01))
        slab.center = SIMD3(b.place.x, restHeight(b.angles, slab.half) + b.place.y, b.place.z)
        slab.rotation = SessionRestoreCamera.rotation(b.angles)
        let small = min(slab.half.x, slab.half.y)
        slab.radius = min(Self.radius, small * 0.6)
        slab.margin = min(Self.margin, small * 0.3)
        let open = max(b.open, 0)
        slab.eye = Self.eye(in: slab.half, open: open, look: b.look)
        slab.lamp = b.lamp
        slab.glow = min(1.2, 0.3 + open * 0.8)
        slab.slot = b.slot
        slab.color = i
        return slab
    }

    private func landingFrame(_ time: Float) -> [Slab] {
        let all = min(max(time / Self.landing, 0), 1)
        ground = capturedGround * (1 - Self.smooth(0, 0.35, all))
        airShadow = Self.smooth(0, 0.3, all) * (1 - Self.smooth(0.55, 1, all))
        let last = Float(max(bodies.count - 1, 1))
        return captured.indices.map { i in
            let delay = 0.12 * Float(i) / last
            let u = min(max((time - delay) / (Self.landing - 0.12), 0), 1)
            let from = captured[i].slab, body = bodies[i]
            let slot = slots[min(body.slot, slots.count - 1)]
            let arc = sin(u * .pi), ease = Self.smoother(u) + 0.05 * arc * u
            let full = slot.size * camera.halfField
            let goal = body.isSpare ? SIMD3<Float>(0.03, 0.03, 0.02) : SIMD3(full, 0.006)
            var slab = from
            slab.center = from.center + (camera.point(slot.center) - from.center) * ease
            slab.center -= camera.forward * (0.55 * arc)
            slab.center += camera.up * (0.16 * arc * (1 - u))
            if body.isSpare {
                // Clear of the slab it joins: the one in front stays in front.
                slab.center += camera.forward * ((i == 3 ? -0.5 : 1.1) * Self.smooth(0, 0.22, u))
            }
            slab.half = simd_max(from.half + (goal - from.half) * ease, SIMD3(0.01, 0.01, 0.004))
            let wobble = simd_quatf(angle: (i % 2 == 0 ? 0.10 : -0.13) * arc * (1 - u), axis: SIMD3(0, 0, 1))
            slab.rotation = simd_slerp(from.rotation, SessionRestoreCamera.rotation(SessionRestoreCamera.facing), min(ease, 1)) * wobble
            slab.radius = from.radius * (1 - u) + 0.002
            slab.margin = from.margin * (1 - Self.smooth(0.2, 1, u))
            slab.live = body.isSpare ? 0 : Self.smooth(0.30, 0.80, u)
            slab.lamp = (from.lamp + (1.15 - from.lamp) * Self.smooth(0, 0.2, u)) * (1 - Self.smooth(body.isSpare ? 0.3 : 0.55, body.isSpare ? 0.7 : 1, u))
            // Eyes wide, then off to where the pane's own cursor waits.
            let screen = SIMD2(slab.half.x, slab.half.y) - slab.margin
            var eye = from.eye + (Self.eye(in: slab.half, open: 1.1, look: .zero) - from.eye) * Self.smooth(0, 0.14, u)
            if let cursor = slot.cursor, !body.isSpare {
                let home = SIMD4((cursor.x * 2 - 1) * screen.x, (1 - cursor.y * 2) * screen.y, cursor.z * screen.x, cursor.w * screen.y)
                let flight = Self.smooth(0.16, 0.92, u)
                eye += (home - eye) * flight
                eye.y += 0.10 * sin(flight * .pi) * screen.y
                slab.eyeFade = Self.smooth(0.90, 1, u)
            } else {
                slab.eyeFade = Self.smooth(0.45, 0.8, u)
            }
            slab.eye = eye
            return slab
        }.filter { !bodies[$0.color].isSpare || all < 0.75 }
    }

    // MARK: - Poses

    /// The eye lives in the square at the heart of the hash etched into the
    /// glass, with the same gap all round, and glances about in it. Its lid
    /// comes down, so shut it is an underline cursor on the square's floor.
    /// The square's size comes from `hashMark` in the shader.
    private static func eye(in half: SIMD3<Float>, open: Float, look: SIMD2<Float>) -> SIMD4<Float> {
        let unit = 1.45 * min(half.x, half.y)
        let full = SIMD2<Float>(0.070, 0.084), height = min(max(full.y * open, 0.015), 0.092)
        let glance = simd_clamp(look / 0.26, SIMD2(repeating: -1), SIMD2(repeating: 1)) * SIMD2(0.013, 0.009)
        let y = height - full.y + max(glance.y, 0)
        // The square leans with the hash.
        return SIMD4(glance.x + y * 0.13, y, full.x, height) * unit
    }

    private func standing(_ i: Int) -> (x: Float, z: Float, yaw: Float) {
        [(-0.30, 0, 4), (1.02, 0.02, -5), (-1.36, 0.06, 12), (0.24, 1.0, -8)][i % 4]
    }

    /// Height of the center when the lowest point touches the floor.
    private func restHeight(_ angles: SIMD3<Float>, _ half: SIMD3<Float>) -> Float {
        let down = SessionRestoreCamera.rotation(angles).inverse.act(SIMD3(0, 1, 0)), r = min(Self.radius, min(half.x, half.y) * 0.6)
        return abs(down.x) * (half.x - r) + abs(down.y) * (half.y - r)
            + r * (down.x * down.x + down.y * down.y).squareRoot() + abs(down.z) * half.z
    }

    /// Asleep against each other, one flat on its back. Leaners slide until they touch.
    private static func slumped(_ cast: [SIMD3<Float>]) -> [(x: Float, z: Float, angles: SIMD3<Float>)] {
        var poses: [(x: Float, z: Float, angles: SIMD3<Float>)] = [
            (-0.30, 0, SIMD3(0, 6, 2)), (1.30, 0.02, SIMD3(0, 3, 21)),
            (-1.60, 0.04, SIMD3(0, 9, -13)), (0.16, 0.98, SIMD3(-82, -24, 0)),
        ]
        func height(_ i: Int) -> Float {
            let a = poses[i].angles.z * .pi / 180, r = radius
            return abs(sin(a)) * (cast[i].x - r) + cos(a) * (cast[i].y - r) + r
        }
        for (i, direction) in [(1, Float(1)), (2, Float(-1))] {
            let wall = simd_inverse(SessionRestoreCamera.rotation(poses[0].angles)), turn = SessionRestoreCamera.rotation(poses[i].angles)
            func gap() -> Float {
                let offset = SIMD3(poses[i].x - poses[0].x, height(i) - height(0), poses[i].z - poses[0].z)
                var nearest = Float.infinity
                for a in 0...24 {
                    for b in 0...24 where a == 0 || b == 0 || a == 24 || b == 24 {
                        for side in [Float(-1), 1] {
                            // Corners are rounded off, so sample the outline inset there.
                            var p = SIMD2(Float(a) / 12 - 1, Float(b) / 12 - 1) * SIMD2(cast[i].x, cast[i].y)
                            let core = SIMD2(cast[i].x, cast[i].y) - radius, excess = simd_abs(p) - core
                            if excess.x > 0, excess.y > 0 {
                                let round = simd_normalize(excess) * radius
                                p = (core + round) * SIMD2(p.x < 0 ? -1 : 1, p.y < 0 ? -1 : 1)
                            }
                            let q = wall.act(offset + turn.act(SIMD3(p, side * cast[i].z)))
                            let w = SIMD2(abs(q.x), abs(q.y)) - SIMD2(cast[0].x, cast[0].y) + radius
                            let flat = simd_length(simd_max(w, .zero)) + min(max(w.x, w.y), 0) - radius
                            nearest = min(nearest, max(flat, abs(q.z) - cast[0].z))
                        }
                    }
                }
                return nearest
            }
            for _ in 0..<300 where gap() > 0.012 { poses[i].x -= direction * 0.006 }
        }
        return poses
    }

    private static func blink(_ t: Float) -> Float {
        let phase = t.truncatingRemainder(dividingBy: 2.9)
        return phase < 0.14 ? 1 - 0.92 * sin(phase / 0.14 * .pi) : 1
    }
    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
    private static func smoother(_ t: Float) -> Float { t * t * t * (t * (t * 6 - 15) + 10) }
}
