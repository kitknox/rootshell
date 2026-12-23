// SolarWildlife.swift
// rootshell
// Decides when the birds and the whale turn up. Their visits stay rare, so
// they stay a surprise; the demo brings them round sooner.

import Foundation

nonisolated struct SolarWildlife {
    private struct Schedule {
        let first: Double
        let between: ClosedRange<Double>
        static func birds(demo: Bool) -> Schedule { demo ? Schedule(first: 5, between: 30...90) : Schedule(first: 120, between: 240...360) }
        static func whale(demo: Bool) -> Schedule { demo ? Schedule(first: 3, between: 60...300) : Schedule(first: 900, between: 900...3600) }
    }

    private(set) var flocks: [SolarFlock] = []
    private(set) var whale: SolarWhale?
    private var nextBirds = Double.nan
    private var nextWhale = Double.nan
    private var wasDemo: Bool?
    private(set) var now = 0.0
    private var random = SystemRandomNumberGenerator()

    /// Anything moving through the scene that needs the full frame rate.
    var isActive: Bool { !flocks.isEmpty || whale != nil }

    mutating func advance(input: SolarSceneInput, now: Double, sunAltitude: Double, flyable: Bool = true, stage: SolarStage) {
        self.now = now
        let demo = input.isDemo
        if wasDemo != demo {
            wasDemo = demo
            nextBirds = now + Schedule.birds(demo: demo).first
            nextWhale = now + Schedule.whale(demo: demo).first
        }
        flocks.removeAll { now >= $0.ends }
        if let whale, now >= whale.ends { self.whale = nil }
        guard !input.reduceMotion else { flocks = []; whale = nil; return }

        if !input.showBirds { flocks = [] }
        if now >= nextBirds {
            nextBirds = now + .random(in: Schedule.birds(demo: demo).between)
            // Seabirds head home as civil twilight ends.
            if input.showBirds, flyable, sunAltitude > -6, flocks.count < 3 { summonBirds(stage: stage, waves: input.waveAmplitude) }
        }
        if !input.showWhale || !input.showOcean { whale = nil }
        if now >= nextWhale {
            nextWhale = now + .random(in: Schedule.whale(demo: demo).between)
            if input.showWhale, input.showOcean, whale == nil { summonWhale(stage: stage) }
        }
    }

    mutating func summonBirds(_ species: SeabirdSpecies? = nil, course: SolarFlock.Course? = nil, stage: SolarStage, waves: Double = 0.4) {
        let species = species ?? SeabirdSpecies.allCases.randomElement(using: &random)!
        flocks.append(SolarFlock(species: species, course: course, stage: stage, waves: waves, now: now, using: &random))
        // Sometimes a second party follows the first.
        if course == nil, Double.random(in: 0...1, using: &random) < 0.35 {
            flocks.append(SolarFlock(species: species, stage: stage, waves: waves, now: now + .random(in: 5...12, using: &random), using: &random))
        }
    }

    mutating func summonWhale(_ visit: SolarWhale.Visit? = nil, stage: SolarStage) {
        whale = SolarWhale(visit: visit, stage: stage, now: now, using: &random)
    }

    /// Every bird in the air, grouped by species.
    func birds() -> [(species: SeabirdSpecies, instances: [SolarBirdInstance])] {
        SeabirdSpecies.allCases.compactMap { species in
            var instances: [SolarBirdInstance] = []
            for flock in flocks where flock.species == species { flock.append(to: &instances, now: now) }
            return instances.isEmpty ? nil : (species, instances)
        }
    }

    func apply(to u: inout SolarUniforms) {
        guard let whale else { return }
        u.whale = whale.wake(now: now)
        u.whaleSplash = whale.impact(now: now)
        u.whaleHeading = SIMD4(Float(whale.heading.x), Float(whale.heading.y), Float(whale.flipperAngle(now: now)), Float(whale.flukeAngle(now: now)))
    }
}
