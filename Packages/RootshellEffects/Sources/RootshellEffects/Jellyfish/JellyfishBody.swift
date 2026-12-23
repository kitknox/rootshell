// JellyfishBody.swift
// rootshell

import Foundation
import simd

/// The living half of one visitor: how it holds itself, how its bell squeezes,
/// and how its arms and tentacles trail through the water. View space is in
/// points with y down and z toward the viewer.
nonisolated struct JellyfishBody: Sendable {
    static let ringCount = 31
    private static let fixedStep: Float = 1 / 30
    /// Points per second the surrounding water carries everything along the lane.
    private static let current: Float = 0.45

    struct Strand: Sendable {
        var first: Int
        var count: Int
        var turn: Float      // position round the bell, 0-1
        var length: Float    // points, slack included
        var phase: Float
    }

    let species: JellyfishSpecies
    let anatomy: JellyfishAnatomy
    let radius: Float
    let seed: Float
    private let period: Float
    private let direction: Float
    private let calm: Bool

    private(set) var center = SIMD3<Float>.zero
    private(set) var side = SIMD3<Float>(1, 0, 0)
    private(set) var front = SIMD3<Float>(0, 0, 1)
    private(set) var down = SIMD3<Float>(0, 1, 0)
    private(set) var rings = [JellyfishRing](repeating: JellyfishRing(outer: .zero, inner: .zero), count: ringCount)
    private(set) var arms: [Strand] = []
    private(set) var tentacles: [Strand] = []
    /// Strand nodes, z relative to the bell's own plane.
    private(set) var nodes: [SIMD4<Float>] = []
    private(set) var contraction: Float = 0
    private(set) var age: Float = 0
    /// How far the margin trails sideways, and how hard it is moving in or out.
    private(set) var bend = SIMD2<Float>.zero
    private(set) var flare: Float = 0
    private(set) var isPlaced = false

    private var beat: Float
    private var bendVelocity = SIMD2<Float>.zero
    private var surge: Float = 0
    private var surgeVelocity: Float = 0
    private var facing = SIMD3<Float>(0, -1, 0)
    private var roll: Float
    private var jetAge: Float = 100
    private var jetStrength: Float = 0
    private var lastMargin: Float = 1
    private let scale: Float
    private let middle: Float

    init(_ drift: Jellyfish) {
        species = drift.species
        anatomy = drift.species.anatomy
        radius = Float(drift.bellRadius)
        period = Float(drift.pulsePeriod)
        seed = Float(drift.pulsePhase0)
        direction = drift.entryEdge == .left ? 1 : -1
        calm = drift.calmDrift
        beat = seed
        roll = seed * 2.7
        let rest = Self.outline(anatomy) { _ in 0 }
        scale = 1 / max(rest.map(\.x).max() ?? 1, 0.1)
        middle = (rest.last?.y ?? 0) * 0.45

        var random = JellyfishRandom(seed: UInt64(max(seed, 0) * 1_000_003) &+ 11)
        func strand(_ turn: Float, _ count: Int, _ length: Float) -> Strand {
            defer { nodes.append(contentsOf: repeatElement(.zero, count: count)) }
            return Strand(first: nodes.count, count: count, turn: turn, length: length * radius, phase: random.next() * 2 * .pi)
        }
        for i in 0..<anatomy.arms {
            let turn = (Float(i) + 0.5) / Float(anatomy.arms) + (random.next() - 0.5) * 0.03
            arms.append(strand(turn, anatomy.armNodes, anatomy.armLength * (0.86 + 0.26 * random.next())))
        }
        for i in 0..<anatomy.tentacles {
            let turn = (Float(i) + 0.5 + (random.next() - 0.5) * 0.35) / Float(anatomy.tentacles)
            tentacles.append(strand(turn, anatomy.tentacleNodes, anatomy.tentacleLength * (0.62 + 0.55 * random.next())))
        }
    }

    // MARK: Swimming

    /// A squeeze that closes fast, opens slowly, flares a little wide, and rests.
    static func squeeze(_ beat: Float, seed: Float) -> Float {
        let index = beat.rounded(.down), u = beat - index
        let strength = 0.72 + 0.28 * hash(index + seed * 13)
        if u < 0.27 { return strength * ease(u / 0.27) }
        if u < 0.74 { return strength * (1 - ease((u - 0.27) / 0.47)) }
        let s = sin(.pi * (u - 0.74) / 0.26)
        return -0.13 * strength * s * s
    }

    private static func ease(_ x: Float) -> Float {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }
    private static func hash(_ n: Float) -> Float {
        let s = sin(n * 127.1 + 311.7) * 43758.5453
        return s - s.rounded(.down)
    }

    /// Integrates the wall from the apex: x is the radius, y the depth, zw its direction.
    private static func outline(_ a: JellyfishAnatomy, fold: (Float) -> Float) -> [SIMD4<Float>] {
        let ds = 1 / Float(ringCount - 1)
        var r: Float = 0, y: Float = 0
        return (0..<ringCount).map { i in
            let s = Float(i) * ds
            func angle(_ s: Float) -> Float {
                let t = min(max((s - 0.12) / 0.88, 0), 1)
                return a.sweep * pow(s, a.curve) + fold(s) * a.squeeze * t * t * (3 - 2 * t)
            }
            if i > 0 {
                let middle = angle(s - ds / 2)
                r += cos(middle) * ds
                y += sin(middle) * ds
            }
            let here = angle(s), g = (s - 0.63) / 0.045
            return SIMD4(max(r, 0) - a.groove * exp(-g * g), y, cos(here), sin(here))
        }
    }

    private mutating func shapeBell() {
        let amount: Float = calm ? 0.15 : 1, beat = beat, seed = seed, lag = anatomy.lag
        let wall = Self.outline(anatomy) { s in amount * Self.squeeze(beat - lag * s, seed: seed) }
        for i in 0..<Self.ringCount {
            let w = wall[i], s = Float(i) / Float(Self.ringCount - 1)
            let r = w.x * scale, y = (w.y - middle) * scale
            // The gel is thick over the stomach and thins to a film at the margin.
            let gel = anatomy.thickness * pow(max(1 - s * s, 0), 0.8) + 0.012
            rings[i].outer = SIMD4(r, y, w.w, -w.z)
            rings[i].inner = SIMD4(max(r - w.w * gel, 0), y + w.z * gel, w.w, -w.z)
        }
        contraction = amount * Self.squeeze(beat, seed: seed)
    }

    func view(_ v: SIMD3<Float>) -> SIMD3<Float> { side * v.x + down * v.y + front * v.z }

    /// The margin at a position round the bell, relative to the centre in points,
    /// and the way the wall leaves it. Mirrors jfWall in Jellyfish.metal.
    func margin(_ turn: Float) -> (place: SIMD3<Float>, along: SIMD3<Float>) {
        let phi = turn * 2 * .pi, c = cos(phi), s = sin(phi)
        let ring = rings[Self.ringCount - 1].inner
        let lappet = anatomy.lappetDepth * (cos(phi * anatomy.lappets) - 0.4)
        var x = ring.x - ring.w * lappet
        let y = ring.y + ring.z * lappet + (bend.x * c + bend.y * s) * 0.45
        x *= 1 + wobble.x * cos(phi * 2 + wobble.y)
        let local = SIMD3(c * x + bend.x, y, s * x + bend.y)
        return (view(local) * radius, view(SIMD3(c * -ring.w, ring.z, s * -ring.w)))
    }

    /// The bell is never quite round.
    var wobble: SIMD2<Float> { SIMD2(calm ? 0.012 : 0.035, age * 0.31 + seed) }

    // MARK: Step

    /// Moves the whole animal, trailing strands included, as when the keyboard
    /// or a rotation changes the water it swims in.
    mutating func carry(by offset: SIMD2<Float>) {
        guard isPlaced else { return }
        center += SIMD3(offset, 0)
        for i in nodes.indices { nodes[i] += SIMD4(lowHalf: offset, highHalf: .zero) }
    }

    /// `lane` is where the drift wants the bell, `velocity` the lane's own speed,
    /// and `lean` a steering velocity.
    mutating func step(lane: SIMD2<Float>, velocity: SIMD2<Float>, lean: SIMD2<Float>, dt: Float) {
        guard dt > 0 else { return }
        let steps = max(1, min(Int((dt / Self.fixedStep).rounded(.up)), 4))
        for _ in 0..<steps { advance(lane: lane, velocity: velocity, lean: lean, dt: dt / Float(steps)) }
    }

    private mutating func advance(lane: SIMD2<Float>, velocity: SIMD2<Float>, lean: SIMD2<Float>, dt: Float) {
        age += dt
        let before = contraction
        beat += dt / period
        shapeBell()
        let closing = max((contraction - before) / dt, 0) * period

        // Swims bell first, tipped into its course, swaying as it goes.
        let sway: Float = calm ? 0.2 : 1
        let course = direction * 0.62 + min(max(lean.x / 60, -0.4), 0.4) + sway * (0.17 * sin(age * 0.21 + seed) + 0.09 * sin(age * 0.37 + seed * 3))
        let pitch = anatomy.pitch + sway * (0.20 * sin(age * 0.17 + seed * 1.7) + 0.08 * sin(age * 0.29 + seed))
        let climb = 1 - min(max((velocity.y + lean.y) / 60, -0.4), 0.6)
        let wanted = simd_normalize(SIMD3(sin(course), -cos(course) * climb, sin(pitch)))
        facing = isPlaced ? simd_normalize(facing + (wanted - facing) * (1 - exp(-dt * 0.8))) : wanted
        roll += dt * 0.05 * sway
        down = -facing
        let level = simd_normalize(simd_cross(facing, SIMD3(0, 0, 1)))
        let depth = simd_cross(level, facing)
        side = level * cos(roll) + depth * sin(roll)
        front = simd_cross(side, down)

        // Each squeeze lunges along the axis; the water takes the speed back.
        let lunge = calm ? 0 : anatomy.thrust * radius
        surgeVelocity += (closing * lunge * 0.40 / period - surgeVelocity * 1.5 - surge * 0.55) * dt
        surge += surgeVelocity * dt
        let previous = center
        center = SIMD3(lane.x + facing.x * surge, lane.y + facing.y * surge, 0)
        let moved = isPlaced ? (center - previous) / dt : .zero

        // The soft margin lags behind the bell.
        let through = moved - SIMD3(velocity.x, velocity.y, 0) * Self.current
        let push = SIMD2(simd_dot(through, side), simd_dot(through, front)) * (-0.0042 * 45 / max(radius, 20))
        bendVelocity += ((push - bend) * 9 - bendVelocity * 3.4) * dt
        bend += bendVelocity * dt
        let edge = rings[Self.ringCount - 1].outer.x
        let opening = (edge - lastMargin) / dt
        lastMargin = edge
        flare += (min(max(-opening * 0.9, -0.9), 1.1) - flare) * (1 - exp(-dt * 5))

        // A closing bell sheds a ring of moving water that rolls down the tentacles.
        jetAge += dt
        if closing > 1.2, jetAge > 0.6 * period { jetAge = 0; jetStrength = calm ? 0 : 1 }

        if !isPlaced {
            lastMargin = edge; flare = 0
            isPlaced = true
            seedStrands(velocity)
        }
        for strand in arms { flow(strand, isArm: true, velocity: velocity, dt: dt) }
        for strand in tentacles { flow(strand, isArm: false, velocity: velocity, dt: dt) }
    }

    // MARK: Strands

    private func root(_ strand: Strand, isArm: Bool) -> (place: SIMD3<Float>, along: SIMD3<Float>) {
        guard isArm else { return margin(strand.turn) }
        let phi = strand.turn * 2 * .pi
        let mouth = rings[Self.ringCount / 5].inner.y + 0.06
        let local = SIMD3(cos(phi) * anatomy.armRoot, mouth, sin(phi) * anatomy.armRoot)
        return (view(local) * radius, simd_normalize(down + view(SIMD3(cos(phi), 0, sin(phi))) * 0.30))
    }

    /// Strands begin already trailing, so an arriving animal never unfurls.
    private mutating func seedStrands(_ velocity: SIMD2<Float>) {
        let trail = simd_normalize(down * 1.2 + SIMD3(-velocity.x, -velocity.y, 0) * 0.05 + SIMD3(0, 0.4, 0))
        for (group, isArm) in [(arms, true), (tentacles, false)] {
            for strand in group {
                let start = root(strand, isArm: isArm), segment = strand.length / Float(strand.count - 1)
                var p = center + start.place
                for i in 0..<strand.count {
                    let v = Float(i) / Float(strand.count)
                    nodes[strand.first + i] = SIMD4(p, 0)
                    p += simd_normalize(start.along * (1 - v) * 0.7 + trail) * segment
                }
            }
        }
    }

    /// Water moves the nodes; then each keeps its distance from the one above.
    private mutating func flow(_ strand: Strand, isArm: Bool, velocity: SIMD2<Float>, dt: Float) {
        let start = root(strand, isArm: isArm)
        let calmness: Float = calm ? 0.25 : 1, unit = radius / 45
        // Tentacles slowly reel in and pay out.
        let slack = 0.84 + 0.16 * sin(age * 0.16 * calmness + strand.phase)
        let segment = strand.length * slack / Float(strand.count - 1)
        let drift = SIMD3(velocity.x, velocity.y, 0) * Self.current
        let sink: Float = (isArm ? 6 : 4) * unit, swirl = 5 * unit * calmness
        let marginDepth = rings[Self.ringCount - 1].inner.y * radius
        let jetPlace = marginDepth + jetAge * radius * 1.15, jet = jetStrength * exp(-jetAge * 0.55) * radius * 0.45
        let stiffness = isArm ? 4 : anatomy.stiffness

        nodes[strand.first] = SIMD4(center + start.place, 0)
        var parent = center + start.place, heading = start.along
        for i in 1..<strand.count {
            let v = Float(i) / Float(strand.count - 1)
            var p = nodes[strand.first + i].xyz
            // The bell's own wake draws everything out behind it.
            var water = drift + SIMD3(0, sink * (0.5 + v), 0) + down * (5.5 * unit)
            let q = p / (radius * 2.3), t = age * 0.35
            water += SIMD3(sin(q.y * 1.7 + t + q.z) + 0.5 * sin(q.y * 3.1 - t * 1.6 + strand.phase),
                           0.4 * cos(q.x * 1.9 - t * 0.8),
                           cos(q.y * 1.4 - t * 0.9 + q.x) + 0.5 * sin(q.y * 2.7 + t * 1.3 + strand.phase * 2)) * swirl * (0.35 + v)
            if jet > 0.5 {
                let relative = p - center, depth = simd_dot(relative, down)
                let outward = relative - down * depth, reach = simd_length(outward)
                let d = (depth - jetPlace) / (radius * 0.6)
                let near = exp(-d * d) * exp(-reach * reach / (radius * radius * 2.4))
                water += (down * 1.0 + outward / max(reach, 1) * 0.42) * jet * near
            }
            p += water * dt
            var direction = p - parent
            let length = simd_length(direction)
            direction = length > 0.001 ? direction / length : heading
            // Flesh resists folding, most of all where it leaves the bell.
            let hold = 1 - exp(-dt * stiffness * (i == 1 ? 4 : 0.5 + 1.6 * exp(-v * 14)))
            direction = simd_normalize(direction + (heading - direction) * hold)
            p = parent + direction * segment
            nodes[strand.first + i] = SIMD4(p, 0)
            parent = p
            heading = direction
        }
    }

    // MARK: Bounds

    /// Everything the animal lights, in points: minimum then maximum corner.
    func bounds(perspective: Float) -> (SIMD2<Float>, SIMD2<Float>) {
        // The haze reaches as far whatever the animal's size, so small ones need the same room.
        let spill = max(radius * 0.7, 46), pad = radius * 1.05 + spill
        let c = SIMD2(center.x, center.y)
        var low = c - pad, high = c + pad
        for node in nodes {
            let p = c + (SIMD2(node.x, node.y) - c) * (perspective / max(perspective - node.z, radius))
            low = simd_min(low, p - spill)
            high = simd_max(high, p + spill)
        }
        return (low, high)
    }
}

nonisolated struct JellyfishRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed | 1 }
    mutating func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float((state >> 40) & 0xFFFFFF) / Float(0x1000000)
    }
}
