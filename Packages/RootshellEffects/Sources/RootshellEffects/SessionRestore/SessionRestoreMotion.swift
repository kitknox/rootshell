import Foundation
import simd

/// The app icon bouncing off the screen toward you. Units are half an icon;
/// the screen is the plane z = 0. No view code, so tests can run it.
nonisolated final class SessionRestoreMotion {
    enum Manner {
        /// Keeps leaping until told to leave.
        case waiting
        /// Bounces in, then rests until it is poked.
        case showcase
    }

    struct Pose {
        var center: SIMD3<Float>
        var rotation: simd_quatf
        var scale: SIMD3<Float>
        /// How far the top of the hash leans, sideways and toward the viewer.
        var bend: SIMD2<Float>
        /// Light running up the roots after a landing.
        var pulse: Float
        /// Of a cursor, for icons that have one.
        var blink: Float
    }

    static let cameraDistance: Float = 5
    static let depth: Float = 0.25
    static let arrival: Float = 0.55
    static let departure: Float = 0.42

    private static let gravity: Float = 20
    private static let crouch: Float = 0.17
    private static let tick: Float = 1 / 240
    /// Yaw, pitch and roll at the top of each leap. One in four is a full turn.
    private static let leans: [SIMD3<Float>] = [
        SIMD3(0.50, -0.20, -0.10), SIMD3(-0.52, 0.10, 0.12), SIMD3(0, -0.16, 0), SIMD3(0.34, 0.24, 0.14),
    ]
    private static let turning = 2

    /// Half the view's side, measured on the screen plane.
    let field: Float
    private let manner: Manner
    private let leap: Float

    private(set) var age: Float = 0
    private var unspent: Float = 0
    private var height: Float = 0, velocity: Float = 0
    private var air: Float = 0, airtime: Float = 0
    private var ground: Float = 0
    private var leaps = 0
    private var isTurning = false
    private var squash = SIMD2<Float>.zero
    private var bendX = SIMD2<Float>.zero, bendZ = SIMD2<Float>.zero
    private var lastRoll: Float = 0
    private var sinceLanding: Float = 10

    private var isLeaving = false
    private var presence: Float = 0, presenceStart: Float = 0, presenceTime: Float = 0

    var isGone: Bool { isLeaving && presenceTime >= Self.departure }
    /// Nothing moves but the slow sway.
    var isResting: Bool { airtime == 0 && ground > 0.4 && !isLeaving }

    init(_ manner: Manner = .waiting) {
        self.manner = manner
        (field, leap) = manner == .waiting ? (2.5, 7.9) : (1.75, 5.4)
        jump()
    }

    /// Another leap, unless it is already well off the screen.
    func poke() { if !isLeaving, height < 0.2 { jump() } }

    func arrive() {
        guard isLeaving else { return }
        setLeaving(false)
        if airtime == 0 { jump() }
    }

    func leave() { if !isLeaving { setLeaving(true) } }

    private func setLeaving(_ leaving: Bool) {
        isLeaving = leaving
        presenceStart = presence
        presenceTime = 0
    }

    func step(_ elapsed: Float) -> Pose {
        unspent += min(max(elapsed, 0), 0.1)
        while unspent >= Self.tick {
            unspent -= Self.tick
            advance(Self.tick)
        }
        return pose
    }

    private func jump() {
        isTurning = leaps % Self.leans.count == Self.turning
        leaps += 1
        take(off: leap)
    }

    private func take(off speed: Float) {
        bendZ.y -= (speed - velocity) * 0.72
        velocity = speed
        air = 0
        airtime = 2 * speed / Self.gravity
    }

    private func advance(_ h: Float) {
        age += h
        sinceLanding += h
        presenceTime += h
        presence = isLeaving
            ? presenceStart * (1 - Self.easeInBack(min(1, presenceTime / Self.departure)))
            : presenceStart + (1 - presenceStart) * Self.easeOutBack(min(1, presenceTime / Self.arrival))

        var press: Float = 0
        if airtime > 0 {
            air += h
            velocity -= Self.gravity * h
            height += velocity * h
            if height <= 0, velocity < 0 { land() }
        } else {
            ground -= h
            if !isLeaving {
                press = 0.17 * simd_smoothstep(Self.crouch, 0.03, ground)
                if ground <= 0 { jump() }
            }
        }
        spring(&squash, to: press, stiffness: 620, damping: 17, h)

        let roll = lean.z
        bendX.y -= (roll - lastRoll) * 5
        lastRoll = roll
        spring(&bendX, to: 0, stiffness: 170, damping: 4.6, h)
        spring(&bendZ, to: 0, stiffness: 170, damping: 4.6, h)
        // The hash slaps the back of its box and comes off it.
        if bendZ.x < -0.10 { bendZ = SIMD2(-0.10, abs(bendZ.y) * 0.72) }
        bendZ.x = min(bendZ.x, 0.5)
    }

    private func land() {
        let impact = -velocity
        height = 0
        squash.y += impact * 0.75
        sinceLanding = impact > 4 ? 0 : sinceLanding
        if impact > 2.2 {
            isTurning = false
            take(off: impact * 0.5)
        } else {
            velocity = 0
            airtime = 0
            // A server that stays away gets a calmer icon.
            ground = manner == .showcase ? .infinity : 0.30 + min(max(0, age - 12) * 0.12, 5)
        }
    }

    private func spring(_ s: inout SIMD2<Float>, to target: Float, stiffness: Float, damping: Float, _ h: Float) {
        s.y += ((target - s.x) * stiffness - s.y * damping) * h
        s.x += s.y * h
    }

    /// Flat on the screen at both ends of a leap.
    private var lean: SIMD3<Float> {
        guard airtime > 0 else { return .zero }
        let phase = min(1, air / airtime)
        return Self.leans[(leaps - 1) % Self.leans.count] * sin(.pi * phase) * (airtime * Self.gravity / (2 * leap))
    }

    private var pose: Pose {
        var lean = lean
        if isTurning, airtime > 0 { lean.x += 2 * .pi * simd_smoothstep(0.04, 0.96, air / airtime) }
        lean += SIMD3(0.20 * sin(age * 0.9 + 0.6), -0.15 + 0.05 * cos(age * 0.7), 0.02 * sin(age * 0.6))
        // Turns out of the screen on the way in and back into it on the way out.
        lean.x -= (1 - presence) * 1.5
        let rotation = simd_quatf(angle: lean.z, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: lean.y, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: lean.x, axis: SIMD3(0, 1, 0))
        // Swells less up close, where it already fills its view.
        let size = min(max(presence, 0), 1) + max(presence - 1, 0) / (1 + 3 * height)
        let flat = min(max(squash.x, -0.16), 0.3), stretch = min(abs(velocity) * 0.006, 0.05)
        let scale = SIMD3<Float>(1 + flat * 0.42 - stretch, 1 + flat * 0.42 - stretch, 1 - flat * 1.7 + stretch * 2) * size
        let pulse = simd_smoothstep(0, 0.1, sinceLanding) * exp(-sinceLanding * 2.6)
        return Pose(
            center: SIMD3(0, 0, height * min(max(presence, 0), 1) + Self.depth * scale.z), rotation: rotation, scale: scale,
            bend: SIMD2(min(max(bendX.x, -0.25), 0.25), bendZ.x), pulse: pulse,
            blink: simd_smoothstep(-0.25, 0.25, cos(age * 2 * .pi / 1.06)))
    }

    private static func easeOutBack(_ x: Float) -> Float {
        let y = x - 1
        return 1 + 2.70158 * y * y * y + 1.70158 * y * y
    }
    private static func easeInBack(_ x: Float) -> Float { 2.70158 * x * x * x - 1.70158 * x * x }
}
