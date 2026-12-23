// AquariumSimulation.swift
// rootshell
// Deterministic species-specific swimming; no timers or per-fish objects.
//
// Every fish swims toward a spot it has picked in open water. Rock, glass and
// neighbors bend that course rather than pushing on the fish, and the heading
// has angular momentum, so nothing can make a slow fish snap back and forth.

import Foundation
import simd

nonisolated extension AquariumSpecies {
    /// Radians per second in a hard turn.
    var turnRate: Float {
        switch self {
        case .clownfish: return 2.4
        case .blueTang: return 1.4
        case .butterflyfish: return 1.9
        case .angelfish: return 1.1
        case .chromis: return 2.8
        }
    }
    /// Seconds a fish lingers where it arrives before moving on.
    var linger: ClosedRange<Float> {
        switch self {
        case .clownfish: return 1.5...5
        case .blueTang: return 0...0.6
        case .butterflyfish: return 1.5...6
        case .angelfish: return 0.5...3
        case .chromis: return 0...1.5
        }
    }

    func activity(at time: Float, seed: Float) -> Float {
        // Smooth bouts instead of an identical enforced minimum speed. All
        // frequencies divide 256 so the simulation clock wraps continuously.
        switch self {
        case .clownfish: return 0.65 + 0.45 * pow(0.5 + 0.5 * sin(time * 0.75 + seed), 2)
        case .blueTang: return 0.90 + 0.15 * sin(time * 0.25 + seed)
        case .butterflyfish: return 0.70 + 0.35 * pow(0.5 + 0.5 * sin(time * 0.4375 + seed), 2)
        case .angelfish: return 0.75 + 0.30 * pow(0.5 + 0.5 * sin(time * 0.3125 + seed), 2)
        case .chromis: return 0.70 + 0.55 * pow(0.5 + 0.5 * sin(time * 1.5 + seed), 4)
        }
    }

    /// Tail beats in radians per second; small fish beat faster.
    func tailRate(speed: Float, scale: Float) -> Float {
        let bodyLengths = speed / max(2.2 * scale, 0.1)
        switch self {
        case .clownfish: return 5.0 + bodyLengths * 11
        case .blueTang: return 2.4 + bodyLengths * 9
        case .butterflyfish: return 2.6 + bodyLengths * 9
        case .angelfish: return 2.0 + bodyLengths * 9
        case .chromis: return 5.5 + bodyLengths * 11
        }
    }
    /// Strokes of the paired fins, which keep sculling even at a standstill.
    var rowingRate: Float {
        switch self {
        case .clownfish: return 9.5
        case .blueTang: return 6.8
        case .butterflyfish: return 6.2
        case .angelfish: return 4.6
        case .chromis: return 8.5
        }
    }
}

nonisolated struct AquariumFish: Sendable {
    var position: SIMD3<Float>
    var heading: SIMD3<Float>
    var speed: Float
    var species: AquariumSpecies
    var phase: Float
    var rowing: Float
    var seed: Float
    var scale: Float

    /// Where it is going, how long it may take, and how long it then stays.
    var goal: SIMD3<Float>
    var patience: Float = 0
    var rest: Float = 0
    /// Turning speed, and the side a half-turn has committed to.
    var yawRate: Float = 0
    var side: Float = 0
    /// Sideways nudge that keeps fish out of rock and each other.
    var drift = SIMD3<Float>.zero
    /// Curl of the body into a turn, and lean into it; both trail the steering.
    var curl: Float = 0
    var bank: Float = 0
    /// Smoothed tail effort, so a burst builds and fades.
    var effort: Float = 0.3

    var velocity: SIMD3<Float> { heading * speed + drift }
}

nonisolated struct AquariumSimulation: Sendable {
    /// The water the fish may use.
    struct Tank: Sendable, Equatable {
        var halfWidth: Float = 8
        /// Highest visible water, lower while the keyboard covers the tank.
        var ceiling: Float = 3.9
        var anemone = SIMD3<Float>(-3, -1.4, -1.2)
        /// Reef to steer around: center and radius.
        var obstacles: [SIMD4<Float>] = []
    }

    var fish: [AquariumFish] = []
    private(set) var tank = Tank()
    private var random: AquariumRandom
    private var simulationTime: Double = 0

    init(seed: UInt64 = 0) { random = AquariumRandom(seed: seed ^ 0xA91A_2026) }

    private static let near: Float = 3.0, far: Float = -4.4, bottom: Float = -1.7
    /// Steepest climb or dive, as a slope. Tall fish stay upright.
    private static let climb: Float = 0.30

    /// Half the visible width at a depth, less room for the fish itself.
    private func reach(at z: Float, scale: Float) -> Float {
        max(tank.halfWidth * (AquariumTank.eye.z - z) / AquariumTank.focus - scale * 0.9, 0.45)
    }
    private var top: Float { max(tank.ceiling, Self.bottom + 0.9) }
    /// Phones show smaller fish, so three of them still have room.
    private var growth: Float { 0.80 + 0.20 * aqSmooth(2.2, 6, tank.halfWidth) }

    mutating func configure(count: Int, tank next: Tank) {
        guard next != tank || fish.count != min(max(count, 0), 64) else { return }
        if abs(next.halfWidth - tank.halfWidth) > 0.001 {
            let ratio = next.halfWidth / tank.halfWidth
            for i in fish.indices { fish[i].position.x *= ratio; fish[i].goal.x *= ratio }
        }
        tank = next
        let target = min(max(count, 0), 64)
        if fish.count > target { fish.removeLast(fish.count - target) }
        while fish.count < target { fish.append(spawn(index: fish.count)) }
    }

    private mutating func spawn(index: Int) -> AquariumFish {
        // Stable species order keeps population changes from replacing existing animals.
        let species = AquariumSpecies.allCases[index % AquariumSpecies.allCases.count]
        let scale = species.scale * random.range(0.88, 1.12)
        var f = AquariumFish(position: .zero, heading: SIMD3(random.unit() < 0.5 ? -1 : 1, 0, 0), speed: species.cruisingSpeed * 0.7,
                             species: species, phase: random.range(0, 2 * .pi), rowing: random.range(0, 2 * .pi),
                             seed: random.range(1, 1000), scale: scale, goal: .zero)
        f.position = spot(for: f, near: nil)
        if species == .chromis, let leader = fish.first(where: { $0.species == .chromis }) {
            // New chromis join their own shoal, with individual spacing.
            f.position = leader.position + shoalOffset(f)
            f.heading = leader.heading
        }
        f.goal = spot(for: f, near: f.position)
        f.patience = random.range(4, 12)
        return f
    }

    // MARK: Choosing where to go

    /// How far outside a rock's sphere a fish keeps.
    private func clearance(_ f: AquariumFish) -> Float { f.scale * 0.75 }

    private func isOpen(_ p: SIMD3<Float>, _ f: AquariumFish) -> Bool {
        tank.obstacles.allSatisfy { simd_distance($0.xyz, p) > $0.w + clearance(f) }
    }

    /// A clear spot in the species' kind of water. `near` asks for a worthwhile
    /// swim from there, mostly along the glass so the fish is seen side-on.
    private mutating func spot(for f: AquariumFish, near: SIMD3<Float>?) -> SIMD3<Float> {
        var best = near ?? SIMD3(0, 0.5, 1), bestScore = -Float.infinity
        for _ in 0..<14 {
            var p: SIMD3<Float>
            if f.species == .clownfish {
                // Clownfish never stray far from their anemone.
                p = tank.anemone + SIMD3(random.range(-0.95, 1.15), random.range(0.45, 1.25), random.range(0.0, 1.1))
            } else {
                let z = random.range(Self.far, Self.near)
                p = SIMD3(random.range(-0.92, 0.92) * reach(at: z, scale: f.scale), random.range(Self.bottom + 0.2, top - 0.2), z)
            }
            p.y = min(max(p.y, Self.bottom), top)
            // Clownfish may settle against their own rock when nothing else is free.
            let open = isOpen(p, f)
            guard open || f.species == .clownfish else { continue }
            var score = random.range(0, 0.6) - (open ? 0 : 3)
            // Prefer water nobody else is in front of, as seen through the glass.
            for other in fish where other.seed != f.seed {
                let gap = SIMD2(p.x - other.position.x, p.y - other.position.y)
                score -= max(0, 1 - simd_length(gap) / (1.6 * (f.scale + other.scale))) * 1.5
            }
            if let near {
                let d = p - near, along = abs(d.x), other = abs(d.y) * 1.6 + abs(d.z) * 0.7
                score += min(along, 5) * 0.5 - other * 0.35
                if along < f.scale { score -= 1.2 }
            }
            if score > bestScore { best = p; bestScore = score }
        }
        return best
    }
    private func shoalOffset(_ f: AquariumFish) -> SIMD3<Float> {
        SIMD3(sin(f.seed * 1.7) * 0.95, sin(f.seed * 2.9) * 0.50, cos(f.seed * 2.3) * 0.75)
    }

    // MARK: Moving

    mutating func advance(delta: Double, current: Float) {
        guard delta.isFinite, delta > 0 else { return }
        // Bounded semi-fixed substeps: consistent behavior at 15, 30, and 60 Hz.
        let duration = Float(min(delta, 0.5))
        let steps = max(1, Int(ceil(duration / (1.0 / 60.0))))
        let dt = duration / Float(steps)
        for _ in 0..<steps { step(dt: dt, current: current.isFinite ? min(max(current, 0), 1) : 0.45) }
    }

    private mutating func step(dt: Float, current: Float) {
        simulationTime = (simulationTime + Double(dt)).truncatingRemainder(dividingBy: 512 * Double.pi)
        let t = Float(simulationTime)
        let previous = fish // COW snapshot makes updates independent of iteration order.
        let leader = previous.firstIndex { $0.species == .chromis }
        for i in previous.indices {
            var f = previous[i]
            if f.species == .chromis, let leader, leader != i {
                // The shoal keeps station on its first fish.
                let ahead = previous[leader].position + previous[leader].heading * 0.9 + shoalOffset(f)
                f.goal = ahead
                f.rest = 0
            } else {
                plan(&f, dt: dt)
            }
            steer(&f, index: i, among: previous, time: t, dt: dt)
            move(&f, time: t, dt: dt, current: current)
            fish[i] = f
        }
    }

    /// Arrive, linger, then pick the next spot. A course that takes too long is dropped.
    private mutating func plan(_ f: inout AquariumFish, dt: Float) {
        if f.rest > 0 {
            f.rest -= dt
            if f.rest <= 0 { depart(&f) }
            return
        }
        f.patience -= dt
        let toGoal = f.goal - f.position, distance = simd_length(toGoal)
        // Close by but off to the side, it would only circle: that is near enough.
        let abeam = distance < 1.5 && simd_dot(toGoal, f.heading) < distance * 0.45
        if distance < 0.30 + f.scale * 0.55 || abeam {
            f.rest = random.range(f.species.linger.lowerBound, f.species.linger.upperBound)
            if f.rest < 0.3 { f.rest = 0; depart(&f) }
        } else if f.patience <= 0 {
            depart(&f)
        }
    }
    private mutating func depart(_ f: inout AquariumFish) {
        f.goal = spot(for: f, near: f.position)
        // Enough time for the swim at an easy pace, with a margin for detours.
        f.patience = 3 + 1.8 * simd_distance(f.goal, f.position) / f.species.cruisingSpeed
    }

    private func steer(_ f: inout AquariumFish, index: Int, among all: [AquariumFish], time t: Float, dt: Float) {
        let toGoal = f.goal - f.position, distance = simd_length(toGoal)
        var course = f.rest > 0 ? f.heading : aqNormalize(toGoal, fallback: f.heading)
        var nudge = SIMD3<Float>.zero

        // Slide past rock: drop the part of the course that leads into it.
        for rock in tank.obstacles {
            let out = f.position - rock.xyz, range = simd_length(out)
            let keep = rock.w + clearance(f), margin = 0.55 + f.scale * 0.8
            guard range < keep + margin else { continue }
            let normal = aqNormalize(out + SIMD3(0, 0.12, 0.10), fallback: SIMD3(0, 1, 0))
            let near = 1 - aqSmooth(0, margin, range - keep)
            let inward = -simd_dot(course, normal)
            if f.rest <= 0, inward > 0 { course += normal * inward * near }
            // Inside the clearance, drift out gently; the heading is left alone.
            if range < keep { nudge += normal * min((keep - range) * 1.6, 0.55) }
        }
        for (j, other) in all.enumerated() where j != index {
            let apart = f.position - other.position, range = simd_length(apart)
            let room = (f.scale + other.scale) * (f.species == .chromis && other.species == .chromis ? 0.85 : 1.10)
            guard range < room else { continue }
            let aside = range > 0.01 ? apart / range : SIMD3(index < j ? -1 : 1, 0, 0)
            nudge += aside * (1 - range / room) * 0.34
        }
        f.drift += (aqLimit(nudge, 0.55) - f.drift) * (1 - exp(-dt * 2.2))

        // Heading: yaw and pitch chase the course through a smoothed turn rate.
        let flat = simd_length(SIMD2(course.x, course.z))
        let yaw = atan2(f.heading.x, f.heading.z)
        var error = flat > 0.08 ? remainder(atan2(course.x, course.z) - yaw, 2 * .pi) : 0
        if abs(error) > 2.2 {
            // Turning about: pick a side once and stay with it, by way of the
            // glass when there is a choice.
            if f.side == 0 { f.side = f.yawRate * error < 0 && abs(f.yawRate) > 0.2 ? (f.yawRate > 0 ? 1 : -1) : (error > 0 ? 1 : -1) }
            if error * f.side < 0 { error += f.side * 2 * .pi }
        } else if abs(error) < 1.6 {
            f.side = 0
        }
        // A small error close to a slow fish is not worth a correction.
        let urgency = max(abs(error) - 0.05, 0) * (error < 0 ? -1 : 1)
        let limit = f.species.turnRate * (0.45 + 0.55 * min(f.speed / f.species.cruisingSpeed, 1))
        let wantedRate = f.rest > 0 ? 0.10 * sin(t * 0.4375 + f.seed) : min(max(urgency * 1.7, -limit), limit)
        f.yawRate += (wantedRate - f.yawRate) * (1 - exp(-dt * 3.6))
        let newYaw = yaw + f.yawRate * dt
        let slope = f.rest > 0 ? 0 : min(max(course.y / max(flat, 0.25), -Self.climb), Self.climb)
        let oldSlope = f.heading.y / max(simd_length(SIMD2(f.heading.x, f.heading.z)), 0.2)
        let newSlope = oldSlope + (slope - oldSlope) * (1 - exp(-dt * 1.6))
        f.heading = simd_normalize(SIMD3(sin(newYaw), newSlope, cos(newYaw)))

        // Ease off for tight turns and arrivals; a resting fish barely glides.
        let cruise = f.species.cruisingSpeed
        var wanted = cruise * f.species.activity(at: t, seed: f.seed)
        wanted *= 1 - 0.55 * aqSmooth(0.5, 2.4, abs(error))
        if f.species == .chromis, index != all.firstIndex(where: { $0.species == .chromis }) {
            // Followers catch up or hang back to hold their place.
            wanted *= min(max(0.35 + distance * 0.85, 0.35), 1.7)
        } else {
            wanted *= 0.30 + 0.70 * aqSmooth(0.1, 0.9, distance)
        }
        if f.rest > 0 { wanted = cruise * 0.05 }
        f.speed += (wanted - f.speed) * (1 - exp(-dt * (wanted > f.speed ? 1.6 : 1.1)))
    }

    private func move(_ f: inout AquariumFish, time t: Float, dt: Float, current: Float) {
        let cruise = f.species.cruisingSpeed, idle = 1 - min(f.speed / cruise, 1)
        var velocity = f.velocity
        // Hovering fish are never quite still, and the swell carries everything.
        velocity.y += sin(t * 1.25 + f.seed * 3) * 0.045 * idle
        velocity.x += sin(t * 0.875 + f.position.z) * current * 0.05
        var position = f.position + velocity * dt
        // The glass: ease back inside rather than stopping dead at a limit.
        let bound = reach(at: position.z, scale: f.scale)
        let inside = SIMD3(min(max(position.x, -bound), bound), min(max(position.y, Self.bottom), top), min(max(position.z, Self.far), Self.near))
        position += (inside - position) * (1 - exp(-dt * 1.8))
        f.position = position

        let ease = 1 - exp(-dt * 5)
        f.curl += (min(max(-f.yawRate * 0.55, -1), 1) - f.curl) * ease
        f.bank += (min(max(f.yawRate * 0.16, -0.30), 0.30) - f.bank) * ease
        let push = min(f.speed / cruise, 1.5) * 0.62 + min(abs(f.yawRate) * 0.22, 0.45)
        f.effort += (push - f.effort) * (1 - exp(-dt * 3))
        // Small phases keep the vertex animation stable through multi-day sessions.
        f.phase = (f.phase + dt * f.species.tailRate(speed: f.speed, scale: f.scale)).truncatingRemainder(dividingBy: 20 * .pi)
        f.rowing = (f.rowing + dt * f.species.rowingRate * (0.75 + 0.35 * idle)).truncatingRemainder(dividingBy: 20 * .pi)
    }

    var instances: [AquariumInstance] {
        let t = Float(simulationTime)
        return fish.map { f in
            let hover = 1 - aqSmooth(0.15, 0.75, f.speed / f.species.cruisingSpeed)
            let breath = 0.5 + 0.5 * sin(t * 2.75 + f.seed * 5)
            return AquariumInstance(
                model: AquariumMatrix.transform(position: f.position, forward: f.heading, roll: f.bank, scale: SIMD3(repeating: f.scale * growth)),
                parameters: SIMD4(Float(f.species.rawValue), f.seed, f.phase, f.effort),
                detail: SIMD4(f.curl, f.rowing, breath, hover))
        }
    }
}
