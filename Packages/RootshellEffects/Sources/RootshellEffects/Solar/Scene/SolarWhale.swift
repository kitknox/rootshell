// SolarWhale.swift
// rootshell
// A humpback's visit: a few breaths at the surface and a dive with the flukes
// up, or, now and then, a full breach.

import Foundation

/// Spray thrown up at one moment; the vertex shader flies every droplet from it.
nonisolated struct SolarSprayBurst: Sendable {
    enum Kind: Int, Sendable { case blow, splash, drip, exit }
    var kind: Kind
    var origin: SIMD3<Double>
    var direction: SIMD3<Double>
    var born: Double
    var strength: Double
    var seed: Double

    var life: Double {
        switch kind {
        case .blow: 5.2
        case .splash: 4.2
        case .drip: 2.0
        case .exit: 2.6
        }
    }
    var count: Int {
        switch kind {
        case .blow: 170
        case .splash: 1_500
        case .drip: 190
        case .exit: 560
        }
    }
}

nonisolated struct SolarWhale: Sendable {
    /// Along the heading, height over the water, pitch, roll at each spine station.
    typealias Pose = [SIMD4<Float>]

    enum Visit: Sendable { case breathing, breach }

    let visit: Visit
    let began: Double
    /// Where the visit is centred on the water, x and z in metres.
    let place: SIMD2<Double>
    /// Unit heading on the water.
    let heading: SIMD2<Double>
    private let seed: Double
    private let breaths: [Breath]
    /// Spray thrown during the visit, in order.
    private(set) var bursts: [SolarSprayBurst] = []

    private struct Breath {
        /// Arc length of the snout when its back clears the water, and how high and long the arc is.
        var at: Double, height: Double, reach: Double
    }

    private static let pace = 2.5
    private static let length = Double(SolarWhaleMesh.length)
    private static let depth = -2.5

    init(visit: Visit? = nil, stage: SolarStage, now: Double, using random: inout some RandomNumberGenerator) {
        let visit = visit ?? (Double.random(in: 0...1, using: &random) < 0.28 ? .breach : .breathing)
        self.visit = visit
        began = now
        seed = .random(in: 0...1000, using: &random)
        let points = stage.width / stage.pointScale, focal = stage.focal / stage.pointScale
        let size = min(max(58 + points * 0.115, 90), 250)
        let z = Self.length * focal / size
        let side: Double = Bool.random(using: &random) ? 1 : -1
        // Breathing whales swim away, so the dive shows the whole tail.
        let turn = visit == .breathing ? Double.random(in: 0.55...0.95, using: &random) : .random(in: -0.35...0.35, using: &random)
        heading = SIMD2(cos(turn) * side, sin(turn))
        // Room for the whole swim on screen.
        let half = points / 2 / focal * z
        let swim = visit == .breathing ? 18.0 : 6.0
        let room = max(half * 0.86 - swim * 0.5, 0)
        place = SIMD2(.random(in: -room...room, using: &random), z)
        breaths = [Breath(at: 5, height: 1.95, reach: 15), Breath(at: 24, height: 1.85, reach: 15), Breath(at: 45, height: 2.95, reach: 15)]
        bursts = makeBursts()
    }

    var duration: Double { visit == .breathing ? 31 : 9 }
    var ends: Double { began + duration + 6 }

    // MARK: Swimming

    /// Height of the spine where the snout has swum `u` metres, for spine fraction `s`.
    private func height(_ u: Double, _ s: Double) -> Double {
        var y = Self.depth
        for (i, b) in breaths.enumerated() {
            let last = i == breaths.count - 1
            let x = (u - b.at) / b.reach
            guard x > -0.5, last || x < 0.75 else { continue }
            if last {
                // The dive: over the top and straight down, the tail stock lifted by the weight in front.
                let rise = SolarMath.smoothstep(-0.5, 0, x)
                let fall = max(0, x - 0.04)
                let arc = Self.depth + (b.height + 2.3 * SolarMath.smoothstep(0.42, 1, s)) * rise - 15 * fall * fall * (0.45 + 0.2 * fall)
                y = max(y, arc)
                if x > 0.04 { y = arc }
            } else {
                let up = SolarMath.smoothstep(-0.5, 0, x) * (1 - SolarMath.smoothstep(0.02, 0.75, x))
                y = max(y, Self.depth + b.height * up)
            }
        }
        return y
    }

    private func swimPose(_ t: Double) -> Pose {
        let count = SolarWhaleMesh.stations
        let lead = t * Self.pace
        // Walk back from the snout along its own path, keeping the spine's length.
        var points: [SIMD2<Double>] = []
        let step = Self.length / Double(count - 1)
        var u = lead
        points.append(SIMD2(u, height(u, 0)))
        for i in 1..<count {
            let s = Double(i) / Double(count - 1)
            var lo = 0.0, hi = step * 1.2
            let from = points[i - 1]
            for _ in 0..<12 {
                let mid = (lo + hi) / 2
                let p = SIMD2(u - mid, height(u - mid, s))
                let d = p - from
                if (d * d).sum().squareRoot() < step { lo = mid } else { hi = mid }
            }
            u -= hi
            points.append(SIMD2(u, height(u, s)))
        }
        return (0..<count).map { i in
            let a = points[max(i - 1, 0)], b = points[min(i + 1, count - 1)]
            let pitch = atan2(a.y - b.y, a.x - b.x)
            // The flukes sweep: a slow beat that travels back along the stock.
            let s = Double(i) / Double(count - 1)
            let beat = 0.16 * sin(t * 1.5 - s * 2.6) * SolarMath.smoothstep(0.55, 1, s)
            return SIMD4(Float(points[i].x - 34), Float(points[i].y + beat), Float(pitch), 0)
        }
    }

    // MARK: Breaching

    private static let launch = 1.1, airtime = 3.1

    private func breachPose(_ t: Double) -> Pose {
        let count = SolarWhaleMesh.stations
        let k = (t - Self.launch) / Self.airtime
        // Bursts out steeply, hangs, and topples onto its side.
        let rise = -8.8 + 13.2 * SolarMath.smoothstep(-0.30, 0.46, k) - 13.5 * pow(max(0, k - 0.42), 2) * 2.1
        let pitch = SolarMath.mix(1.18, -0.10, SolarMath.smoothstep(0.30, 1.05, k))
        let roll = SolarMath.mix(0.15, 2.5, SolarMath.smoothstep(0.08, 0.98, k))
        let ahead = SolarMath.mix(-2.5, 3.8, min(max(k, -0.4), 1.4))
        let arch = 0.30 * SolarMath.smoothstep(0, 0.4, k) * (1 - SolarMath.smoothstep(0.8, 1.2, k))
        var angle = pitch + arch
        let step = Self.length / Double(count - 1)
        // Snout first; the centre of mass sits a third of the way back.
        var p = SIMD2(ahead + cos(pitch) * Self.length * 0.36, rise + sin(pitch) * Self.length * 0.36)
        var pose: Pose = []
        for i in 0..<count {
            pose.append(SIMD4(Float(p.x), Float(p.y), Float(angle), Float(roll * (1 - 0.18 * Double(i) / Double(count - 1)))))
            angle -= arch * 2 / Double(count - 1)
            p -= SIMD2(cos(angle), sin(angle)) * step
        }
        return pose
    }

    func pose(now: Double) -> Pose {
        let t = min(max(now - began, 0), duration)
        return visit == .breathing ? swimPose(t) : breachPose(t)
    }

    /// How far the flippers are raised from the body, in radians.
    func flipperAngle(now: Double) -> Double {
        let t = now - began
        guard visit == .breach else { return -0.55 + 0.12 * sin(t * 0.8) }
        let k = (t - Self.launch) / Self.airtime
        return SolarMath.mix(-0.7, 0.55, SolarMath.smoothstep(0.05, 0.5, k)) + 0.1 * sin(t * 2.2)
    }

    /// Extra pitch at the flukes: they lag the stock, and stand up in the dive.
    func flukeAngle(now: Double) -> Double {
        let t = now - began
        guard visit == .breathing else { return 0.25 * sin(t * 2.4) }
        let dive = SolarMath.smoothstep(20.5, 22.5, t) * (1 - SolarMath.smoothstep(24.5, 26, t))
        return -0.22 * cos(t * 1.5 - 2.6) - 0.34 * dive
    }

    func world(along: Double, height: Double, across: Double = 0) -> SIMD3<Double> {
        SIMD3(place.x + heading.x * along - heading.y * across, height - SolarStage.eyeHeight, place.y + heading.y * along + heading.x * across)
    }

    // MARK: Spray and foam

    private func makeBursts() -> [SolarSprayBurst] {
        /// A point on the body as it will be at `time`, offset along its own up.
        func point(_ station: Int, at time: Double, raised: Double, ahead: Double = 0) -> SIMD3<Double> {
            let p = pose(now: began + time)[station]
            let pitch = Double(p.z)
            return world(along: Double(p.x) - sin(pitch) * raised + cos(pitch) * ahead, height: Double(p.y) + cos(pitch) * raised + sin(pitch) * ahead)
        }
        switch visit {
        case .breathing:
            var list = breaths.enumerated().map { i, b in
                // The blowhole sits a sixth of the way back and opens as it clears the water.
                let time = (b.at + Self.length * 0.15 - 1.2) / Self.pace
                return SolarSprayBurst(kind: .blow, origin: point(4, at: time + 0.3, raised: 0.75), direction: SIMD3(heading.x * 0.12, 1, heading.y * 0.12),
                                       born: began + time, strength: i == 0 ? 1.1 : 0.95, seed: seed + Double(i) * 7)
            }
            // Water runs off the flukes from when they lift until they slide under.
            let rising = (breaths[2].at + Self.length * 0.90) / Self.pace
            for i in 0..<5 {
                let time = rising + Double(i) * 0.48
                let origin = point(SolarWhaleMesh.stations - 1, at: time + 0.35, raised: 0, ahead: -0.7)
                guard origin.y > 0.3 - SolarStage.eyeHeight else { continue }
                list.append(SolarSprayBurst(kind: .drip, origin: origin, direction: SIMD3(heading.x, 0, heading.y),
                                            born: began + time, strength: 1, seed: seed + 40 + Double(i)))
            }
            return list
        case .breach:
            let out = began + Self.launch - 0.30, fall = began + Self.launch + Self.airtime * 0.74
            return [
                SolarSprayBurst(kind: .exit, origin: world(along: -1.0, height: 0), direction: SIMD3(heading.x * 0.3, 1, heading.y * 0.3), born: out, strength: 1, seed: seed),
                SolarSprayBurst(kind: .splash, origin: world(along: 2.6, height: 0), direction: SIMD3(heading.x, 1, heading.y), born: fall, strength: 1.15, seed: seed + 5),
                SolarSprayBurst(kind: .splash, origin: world(along: -1.4, height: 0), direction: SIMD3(heading.x, 1, heading.y), born: fall + 0.30, strength: 0.85, seed: seed + 9),
            ]
        }
    }

    /// Foam on the water: centre xz, half length along the heading, strength.
    func wake(now: Double) -> SIMD4<Float> {
        let t = now - began
        switch visit {
        case .breathing:
            let pose = swimPose(min(max(t, 0), duration))
            // Foam gathers where the back is through the surface.
            var sum = 0.0, weight = 0.0
            for (i, p) in pose.enumerated() where i > 1 {
                let out = max(0, Double(p.y) + 1.05)
                sum += Double(p.x) * out; weight += out
            }
            let centre = weight > 0 ? sum / weight : -20
            let at = world(along: centre, height: 0)
            return SIMD4(Float(at.x), Float(at.z), 5.2, Float(min(weight * 0.10, 0.85)))
        case .breach:
            let k = t - Self.launch
            let at = world(along: -1, height: 0)
            return SIMD4(Float(at.x), Float(at.z), 3.0, Float(0.8 * SolarMath.smoothstep(-0.5, 0.2, k) * (1 - SolarMath.smoothstep(1.5, 3, k))))
        }
    }

    /// Where a breach came down: centre xz, seconds since, strength.
    func impact(now: Double) -> SIMD4<Float> {
        guard visit == .breach else { return .zero }
        let age = now - began - Self.launch - Self.airtime * 0.76
        guard age > 0 else { return .zero }
        let at = world(along: 2.0, height: 0)
        return SIMD4(Float(at.x), Float(at.z), Float(age), Float(1 - SolarMath.smoothstep(3, 11, age)))
    }
}
