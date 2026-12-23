// SolarBirds.swift
// rootshell
// How the seabirds fly. Every position and wing pose is a pure function of
// time, so a dropped frame never bends a path.

import Foundation

nonisolated struct SolarBirdInstance: Sendable {
    var origin: SIMD4<Float>    // xyz (m), height over the water
    var forward: SIMD4<Float>   // xyz, wing length
    var up: SIMD4<Float>        // xyz, shoulder offset
    /// Wing stations: height, outward distance, angle, sweep.
    var wing: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
               SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
}

nonisolated extension SeabirdSpecies {
    var flockSize: ClosedRange<Int> {
        switch self {
        case .pelican: 3...9
        case .gull: 3...11
        case .cormorant: 6...13
        }
    }
    /// Metres a second. Slower than life, which reads as size and calm.
    var speed: Double {
        switch self {
        case .pelican: 5.6
        case .gull: 5.6
        case .cormorant: 8.2
        }
    }
    var wingspan: Double {
        let s = SolarBirdMeshes.shoulder(self)
        return Double(s.x + s.y) * 2
    }
    var beatsPerSecond: Double {
        switch self {
        case .pelican: 1.55
        case .gull: 2.0
        case .cormorant: 2.9
        }
    }
}

/// The shape of a wing at one moment.
nonisolated struct SolarWingPose: Sendable {
    var arm: Double
    var hand: Double
    var bend: Double
    var fold: Double

    /// `beat` is the phase in radians, `power` 0 gliding to 1 flapping.
    init(species: SeabirdSpecies, beat: Double, power: Double, restless: Double = 0) {
        let (reach, mean, handReach, flex, rest, droop): (Double, Double, Double, Double, Double, Double)
        switch species {
        case .pelican: (reach, mean, handReach, flex, rest, droop) = (0.50, 0.13, 0.30, 0.42, 0.10, -0.15)
        case .gull: (reach, mean, handReach, flex, rest, droop) = (0.60, 0.20, 0.42, 0.36, 0.27, -0.44)
        case .cormorant: (reach, mean, handReach, flex, rest, droop) = (0.56, 0.10, 0.36, 0.30, 0.10, -0.18)
        }
        // The down stroke is quicker than the lift that follows it.
        let phase = beat + 0.28 * sin(beat)
        let flapArm = mean + reach * sin(phase)
        let flapHand = -0.10 + handReach * sin(phase - 0.95)
        arm = SolarMath.mix(rest + 0.03 * restless, flapArm, power)
        hand = SolarMath.mix(droop - 0.04 * restless, flapHand, power)
        // Air loads bend the tips up on the way down.
        bend = SolarMath.mix(0.16, -flex * cos(phase) + 0.05, power)
        let lifting = max(0, cos(phase - 0.35))
        fold = SolarMath.mix(species == .gull ? 0.16 : 0.05, 0.42 * lifting * lifting.squareRoot(), power)
    }

    func stations(_ species: SeabirdSpecies) -> [SIMD4<Float>] {
        let shoulder = SolarBirdMeshes.shoulder(species)
        let count = SolarBirdMeshes.stations
        let step = Double(shoulder.y) / Double(count - 1)
        var y = Double(shoulder.z), z = Double(shoulder.x), x = 0.0
        var result: [SIMD4<Float>] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / Double(count - 1)
            let pastWrist = SolarMath.smoothstep(0.26, 0.54, t)
            let angle = arm * SolarMath.smoothstep(-0.15, 0.12, t) + hand * pastWrist + bend * t * t * t
            result.append(SIMD4(Float(y), Float(z), Float(angle), Float(x)))
            // Folding draws the wrist forward and the hand back.
            let sweep = fold * (pastWrist * 1.35 - 0.38)
            y += sin(angle) * step
            z += cos(angle) * cos(sweep) * step
            x -= sin(sweep) * step
        }
        return result
    }
}

nonisolated struct SolarFlock: Sendable {
    enum Course: CaseIterable, Sendable { case passing, approaching, departing, skimming, wheeling }

    struct Member: Sendable {
        /// Metres behind the leader, to its right, and above it.
        var place: SIMD3<Double>
        var beat: Double
        var seed: Double
    }

    let species: SeabirdSpecies
    let course: Course
    let members: [Member]
    private let from: SIMD3<Double>
    private let to: SIMD3<Double>
    private let bow: Double
    private let began: Double
    let duration: Double
    private let circle: Double

    var ends: Double { began + duration }

    init(species: SeabirdSpecies, course: Course? = nil, count: Int? = nil, stage: SolarStage, waves: Double = 0.4, now: Double, using random: inout some RandomNumberGenerator) {
        self.species = species
        let options: [Course]
        switch species {
        case .pelican: options = [.skimming, .skimming, .skimming, .approaching, .approaching, .passing, .departing]
        case .gull: options = [.wheeling, .wheeling, .approaching, .passing, .passing, .departing]
        case .cormorant: options = [.skimming, .approaching, .approaching, .departing, .passing]
        }
        let course = course ?? options.randomElement(using: &random)!
        self.course = course
        let points = stage.pointScale
        let focal = stage.focal / points, half = stage.width / 2 / points
        let compact = min(max(min(stage.width, stage.height) / points / 700, 0.66), 1.15)
        func depth(forSize size: Double) -> Double { species.wingspan * focal / (size * compact) }
        func edge(_ z: Double) -> Double { half / focal * z + species.wingspan * 1.5 }
        let side: Double = Bool.random(using: &random) ? 1 : -1
        let eye = SolarStage.eyeHeight
        let sky = stage.horizon / points / focal
        var circle = 0.0
        switch course {
        case .passing, .wheeling:
            let z = depth(forSize: .random(in: species == .pelican ? 34...56 : 24...38, using: &random))
            let climb = Double.random(in: 0.16...0.60, using: &random) * sky
            let z2 = z * .random(in: 0.8...1.35, using: &random)
            from = SIMD3(-side * edge(z), climb * z, z)
            to = SIMD3(side * edge(z2), climb * z + .random(in: -1...2.5, using: &random), z2)
            if course == .wheeling { circle = .random(in: 6...11, using: &random) }
        case .skimming:
            let z = depth(forSize: .random(in: species == .pelican ? 38...60 : 24...34, using: &random))
            let z2 = z * .random(in: 0.85...1.25, using: &random)
            // Just clear of the crests.
            let height = (species == .pelican ? 1.15 : 1.5) + 1.7 * waves
            from = SIMD3(-side * edge(z), height - eye, z)
            to = SIMD3(side * edge(z2), height - eye, z2)
        case .approaching, .departing:
            let near = depth(forSize: .random(in: species == .pelican ? 54...84 : 34...54, using: &random))
            let far = Double.random(in: 120...190, using: &random)
            let close = SIMD3(side * edge(near), .random(in: 0.14...0.42, using: &random) * sky * near, near)
            let away = SIMD3(.random(in: -0.62...0.35, using: &random) * side * half / focal * far, .random(in: 1.5...7, using: &random), far)
            from = course == .approaching ? away : close
            to = course == .approaching ? close : away
        }
        self.circle = circle
        let run = to - from
        let length = (run * run).sum().squareRoot()
        bow = .random(in: -0.05...0.05, using: &random) * length
        let count = count ?? .random(in: species.flockSize, using: &random)
        let hand: Double = Bool.random(using: &random) ? 1 : -1
        var members: [Member] = []
        for i in 0..<count {
            let n = Double(i)
            func jitter(_ r: Double) -> Double { .random(in: -r...r, using: &random) }
            var place: SIMD3<Double>
            var beat = 0.0
            switch species {
            case .pelican:
                // A slanting line, each bird riding the wash of the one ahead.
                let across = course == .skimming ? 0.35 : 1.15
                place = SIMD3(n * 2.7 + jitter(0.25), hand * n * across + jitter(0.15), jitter(0.12))
                beat = -n * 0.62
            case .gull:
                let angle = Double.random(in: 0...(2 * .pi), using: &random), r = 1.6 + 5.5 * Double.random(in: 0...1, using: &random).squareRoot()
                place = i == 0 ? .zero : SIMD3(cos(angle) * r + 3, sin(angle) * r, jitter(1.8))
                beat = .random(in: 0...6, using: &random)
            case .cormorant:
                let rank = Double((i + 1) / 2), arm: Double = i % 2 == 0 ? 1 : -1
                // Real skeins are lopsided: one arm trails longer than the other.
                place = SIMD3(rank * 1.55 + jitter(0.18), arm * hand * rank * 0.95 + jitter(0.12), jitter(0.14))
                beat = .random(in: 0...6, using: &random)
            }
            members.append(Member(place: place, beat: beat, seed: .random(in: 0...1000, using: &random)))
        }
        self.members = members
        began = now
        let straggle = (members.map(\.place.x).max() ?? 0) + circle * 2
        duration = (length + straggle) / species.speed + (circle > 0 ? 18 : 0)
    }

    /// The leader's path, `travelled` metres along.
    private func path(_ travelled: Double) -> SIMD3<Double> {
        let run = to - from
        let length = max((run * run).sum().squareRoot(), 0.001)
        let t = travelled / length
        let across = SIMD3(run.z, 0, -run.x) / length
        var p = from + run * t + across * bow * sin(min(max(t, 0), 1) * .pi)
        if circle > 0 {
            // Riding a thermal: circles that drift along the path.
            let a = travelled / circle
            p += SIMD3(sin(a) * circle, 0.8 * sin(a * 0.31), (1 - cos(a)) * circle * 0.8)
        }
        return p
    }

    func append(to instances: inout [SolarBirdInstance], now: Double) {
        let time = now - began
        guard time >= 0 else { return }
        let shoulder = SolarBirdMeshes.shoulder(species)
        let pace = circle > 0 ? species.speed * 1.35 : species.speed
        for member in members {
            let seed = member.seed
            func wander(_ t: Double) -> SIMD3<Double> {
                let k = species == .gull ? 1.0 : 0.22
                return SIMD3(sin(t * 0.23 + seed) * 0.8, sin(t * 0.31 + seed * 1.7) * 0.9, sin(t * 0.43 + seed * 2.3) * 0.45) * k
            }
            func position(_ t: Double) -> SIMD3<Double> {
                let along = t * pace - member.place.x
                let p = path(along), q = path(along + 0.5)
                let d = q - p
                let flat = max((d.x * d.x + d.z * d.z).squareRoot(), 1e-6)
                let right = SIMD3(d.z / flat, 0, -d.x / flat)
                let w = wander(t)
                var result = p + right * (member.place.y + w.y)
                result.y += member.place.z + (course == .skimming ? w.z * 0.35 : w.z)
                return result
            }
            let h = 0.22
            let p = position(time), before = position(time - h), after = position(time + h)
            guard p.z > 6 else { continue }
            let velocity = (after - before) / (2 * h)
            let speed = max((velocity * velocity).sum().squareRoot(), 0.01)
            let acceleration = (after - 2 * p + before) / (h * h)
            let forward = velocity / speed
            var right = SIMD3(forward.z, 0, -forward.x)
            right /= max((right * right).sum().squareRoot(), 1e-6)
            // Bank into the turn, a little more than physics at this pace asks.
            let bank = atan((acceleration * right).sum() / 9.8 * 2.6) + 0.05 * sin(time * 0.7 + seed)

            // Bursts of flapping passed down the line, then a long glide.
            let t = time - member.beat * -0.72
            var power: Double, beat: Double
            switch species {
            case .pelican:
                let cycle = 10.5, u = ((time + member.beat) / cycle)
                let f = (u - u.rounded(.down)) * cycle
                power = SolarMath.smoothstep(0, 0.7, f) * (1 - SolarMath.smoothstep(4.2, 5.2, f))
                if forward.y > 0.03 { power = max(power, 0.8) }
                beat = (time + member.beat) * species.beatsPerSecond * 2 * .pi
            case .gull:
                let n = SolarMath.noise(time * 0.33 + seed, seed: 5)
                power = SolarMath.smoothstep(0.50, 0.66, n + (circle > 0 ? -0.12 : 0.06))
                beat = t * species.beatsPerSecond * 2 * .pi + seed
            case .cormorant:
                power = 1 - 0.85 * SolarMath.smoothstep(0.80, 0.9, SolarMath.noise(time * 0.4 + seed, seed: 9))
                beat = t * species.beatsPerSecond * (1 + 0.05 * sin(seed)) * 2 * .pi
            }
            let pose = SolarWingPose(species: species, beat: beat, power: power, restless: sin(time * 0.9 + seed)).stations(species)
            // The body sinks as the wings lift it, and lifts as they press down.
            let bob = -0.035 * species.wingspan * sin(beat + 0.35) * power
            let nose = SIMD3<Float>(forward).normalized
            let flatRight = SIMD3<Float>(right)
            let lift = nose.cross(flatRight)
            let up = (lift * Float(cos(bank)) + flatRight * Float(sin(bank))).normalized
            let pitched = (nose + up * Float(0.05 + 0.03 * power)).normalized
            let origin = SIMD3<Float>(p) + SIMD3(0, Float(bob), 0)
            instances.append(SolarBirdInstance(
                origin: solarV4(origin, origin.y + Float(SolarStage.eyeHeight)), forward: solarV4(pitched, shoulder.y), up: solarV4(up, shoulder.x),
                wing: (pose[0], pose[1], pose[2], pose[3], pose[4], pose[5], pose[6], pose[7], pose[8], pose[9], pose[10], pose[11])))
        }
    }
}
