import Foundation
import simd
import Testing
@testable import RootshellEffects

@MainActor
struct EffectsTests {
    @Test func aquariumSettingsRoundTrip() {
        let effect = AquariumEffect()
        effect.decodeConfiguration(["fishCount": 14, "lighting": "moonlight", "speed": 0.75])
        let restored = AquariumEffect()
        restored.decodeConfiguration(effect.encodeConfiguration())
        #expect(restored.configuration == effect.configuration)
        #expect(restored.configuration.fishCount == 14)
        #expect(restored.configuration.lighting == .moonlight)
        #expect(restored.speed == 0.75)
    }

    /// Two minutes of swimming at every site: fish keep to the water, and never
    /// shudder against the reef or each other with quick turns back and forth.
    @Test(arguments: AquariumDestination.Site.allCases, [(3, Float(2.1)), (15, 7.2)])
    func aquariumFishSwimSmoothly(site: AquariumDestination.Site, tank: (count: Int, halfWidth: Float)) {
        let (count, halfWidth) = tank
        let layout = AquariumReefLayout(destination: .init(site: site, seed: 5), halfWidth: halfWidth)
        var simulation = AquariumSimulation(seed: 5)
        simulation.configure(count: count, tank: .init(halfWidth: halfWidth, ceiling: 3.8, anemone: layout.anemone, obstacles: layout.obstacles))
        var reversals = 0, jerk: Float = 0
        var lastTurn = [(sign: Float, frame: Int)](repeating: (0, -100), count: count)
        for frame in 0..<(120 * 30) {
            let before = simulation.fish.map(\.yawRate)
            simulation.advance(delta: 1.0 / 30, current: 0.45)
            for (i, fish) in simulation.fish.enumerated() {
                jerk = max(jerk, abs(fish.yawRate - before[i]))
                guard abs(fish.yawRate) > 0.5 else { continue }
                let sign: Float = fish.yawRate > 0 ? 1 : -1
                if lastTurn[i].sign == -sign, frame - lastTurn[i].frame < 15 { reversals += 1 }
                lastTurn[i] = (sign, frame)
            }
        }
        #expect(jerk < 1)
        #expect(reversals <= count)
        for fish in simulation.fish {
            let reach = halfWidth * (AquariumTank.eye.z - fish.position.z) / AquariumTank.focus + 0.3
            #expect(abs(fish.position.x) <= reach)
            #expect((AquariumTank.floor...4.2).contains(fish.position.y))
            #expect(abs(simd_length(fish.heading) - 1) < 0.01)
            #expect(layout.obstacles.allSatisfy { simd_distance($0.xyz, fish.position) > $0.w * 0.8 })
            if fish.species == .clownfish { #expect(simd_distance(fish.position, layout.anemone) < 3) }
        }
    }

    /// Whatever grows, the finger-drawn hash stays clear and the clownfish's
    /// anemone stays in view. The hash spans about 0.85 either side of the middle.
    @Test(arguments: AquariumDestination.Site.allCases, [Float(1.7), 2.1, 3.8, 7.2, 13])
    func aquariumReefLeavesTheHashClear(site: AquariumDestination.Site, halfWidth: Float) {
        for seed in UInt64(0)..<12 {
            let destination = AquariumDestination(site: site, seed: seed &* 0x9E37_79B9_7F4A_7C15)
            let layout = AquariumReefLayout(destination: destination, halfWidth: halfWidth)
            func isClear(_ at: SIMD3<Float>, _ reach: Float) -> Bool { at.z < -1.4 || at.z > 3 || abs(at.x) - reach > 0.85 }
            for item in (layout.large + layout.small).dropFirst(2) {
                // A sponge is a third as wide as its unit shape.
                let reach = simd_length(item.model.columns.0.xyz) * (item.shape.x == AquariumReefKind.sponge.rawValue ? 0.3 : 1)
                #expect(isClear(item.model.columns.3.xyz, reach), "\(item.shape) at \(item.model.columns.3), seed \(seed)")
            }
            for colony in layout.colonies {
                #expect(isClear(colony.item.model.columns.3.xyz, simd_length(colony.item.model.columns.0.xyz) * 0.6), "\(colony.coral), seed \(seed)")
            }
            for plant in AquariumPlants.meadow(at: destination, density: 1, halfWidth: halfWidth, obstacles: layout.obstacles) {
                #expect(isClear(plant.model.columns.3.xyz, 0.6), "seagrass, seed \(seed)")
            }
            let home = layout.anemone, edge = halfWidth * (AquariumTank.eye.z - home.z) / AquariumTank.focus
            #expect(layout.polyps[0].pattern < 2 && abs(home.x) < edge, "anemone at \(home), seed \(seed)")
        }
    }

    @Test func aquariumOpensSomewhereNew() {
        for seed in UInt64(0)..<40 {
            for last in AquariumDestination.Site.allCases {
                #expect(AquariumDestination.random(seed: seed, avoiding: last.rawValue).site != last)
            }
        }
        #expect(Set((UInt64(0)..<200).map { AquariumDestination.random(seed: $0, avoiding: nil).site }).count == AquariumDestination.Site.allCases.count)
    }

    @Test func aquariumFishAreClosedUpAndFinned() {
        for species in AquariumSpecies.allCases {
            let mesh = AquariumFishGeometry.build(species)
            #expect(mesh.solidCount > 0 && mesh.indices.count > mesh.solidCount)
            #expect(mesh.indices.allSatisfy { Int($0) < mesh.vertices.count })
            #expect(mesh.vertices.allSatisfy { abs(simd_length($0.normal.xyz) - 1) < 0.01 && $0.position.x.isFinite })
        }
    }

    @Test func keyboardRetargetingIsContinuous() {
        var fraction = EffectSceneFraction()
        fraction.retarget(1, at: 0, animated: false)
        fraction.retarget(0.5, at: 1, animated: true)
        let midpoint = fraction.value(at: 1.125)
        #expect(midpoint > 0.5 && midpoint < 1)
        fraction.retarget(0.8, at: 1.125, animated: true)
        #expect(fraction.value(at: 1.125) == midpoint)
        #expect(fraction.value(at: 2) == 0.8)
    }

    @Test func cursorAvoidanceWorksWithoutAScan() {
        var field = TextAvoidanceField()
        field.hasCursor = true
        field.cursorCenter = CGPoint(x: 100, y: 50)
        field.cursorRadius = 20
        field.bands = [CGRect(x: 100, y: 30, width: 30, height: 30)]
        let force = TextAvoidanceForce.evaluate(
            at: CGPoint(x: 110, y: 50), field: field, bandRadius: 15,
            cursorInfluenceScale: 2, seed: 0
        )
        #expect(force.cursorFx > 0)
        #expect(force.bandFx == 0 && force.bandFy == 0)
    }

    @Test func butterflySettingsRoundTrip() {
        let effect = ButterfliesEffect()
        effect.decodeConfiguration(["colorMode": "fieldGuide", "visitFrequency": "rare", "perchingEnabled": false, "speed": 1.2])
        let restored = ButterfliesEffect()
        restored.decodeConfiguration(effect.encodeConfiguration())
        #expect(restored.colorMode == .fieldGuide)
        #expect(restored.visitFrequency == .rare)
        #expect(restored.perchingEnabled == false)
        #expect(restored.speed == 1.2)
        // A mode from a newer version leaves the current one alone.
        restored.decodeConfiguration(["colorMode": "unheard-of"])
        #expect(restored.colorMode == .fieldGuide)
    }

    /// The shaders read these structs by offset.
    @Test func butterflyUniformsMatchTheShaders() {
        #expect(MemoryLayout<ButterflyPlanUniforms>.stride == 80)
        #expect(MemoryLayout<ButterflyPigmentUniforms>.stride == 112)
        #expect(MemoryLayout<ButterflyTileUniforms>.stride == 144)
        #expect(MemoryLayout<ButterflyUniforms>.stride == 256)
        #expect(MemoryLayout<ButterflyFlowerUniforms>.stride == 240)
        #expect(MemoryLayout<ButterflyStrand>.stride == 64)
        #expect(MemoryLayout<ButterflyMote>.stride == 32)
        #expect(MemoryLayout<ButterflyHair>.stride == 32)
    }

    @Test(arguments: [CGSize(width: 393, height: 740), CGSize(width: 340, height: 180), CGSize(width: 1400, height: 900)], [true, false])
    func butterflyVisitsStaySmoothAndEnd(view: CGSize, calm: Bool) {
        for seed in UInt64(0)..<8 {
            let flock = ButterflyFlock(seed: seed)
            let conditions = ButterflyFlock.Conditions(size: view, floor: view.height, calm: calm)
            let guests = [ButterflySpecies.monarch, .blue].map { ButterflyFlock.Guest(species: $0, pigments: .natural($0)) }
            flock.invite(.init(guests: guests, flower: (.cosmos, .one, .one)), conditions)
            var time = 0.0, landed = false, farthest = 0.0, widest: Float = 0
            var last: [Int: (place: SIMD2<Double>, turn: simd_quatf)] = [:]
            while !flock.isEmpty, time < 300 {
                flock.advance(1 / 60, conditions)
                time += 1 / 60
                for visitor in flock.visitors where visitor.isAbroad {
                    landed = landed || visitor.touchdown
                    if let before = last[visitor.id] {
                        farthest = max(farthest, simd_distance(before.place, visitor.position))
                        let angle = (visitor.pose.turn * before.turn.inverse).angle
                        widest = max(widest, min(angle, 2 * .pi - angle))
                    }
                    last[visitor.id] = (visitor.position, visitor.pose.turn)
                }
            }
            // Points and radians in one frame: no jumps, no snapping round.
            #expect(farthest < 9)
            #expect(widest < 0.15)
            #expect(flock.isEmpty)
            #expect(landed)
        }
    }

    @Test func butterfliesKeepTheirFlowerClearOfText() {
        for seed in UInt64(0)..<40 {
            let flock = ButterflyFlock(seed: seed)
            var field = TextAvoidanceField()
            field.isValid = true
            // Text fills the left two thirds, all the way down.
            field.bands = [CGRect(x: 0, y: 0, width: 660, height: 700)]
            let conditions = ButterflyFlock.Conditions(size: CGSize(width: 1000, height: 700), floor: 700, field: field)
            flock.invite(.init(guests: [.init(species: .monarch, pigments: .natural(.monarch))], flower: (.aster, .one, .one)), conditions)
            if let flower = flock.flower { #expect(flower.stem(width: 1000, floor: 700).foot.x > 660) }
        }
    }

    @Test func persistedCloseEffectNames() {
        #expect(TabCloseEffect(rawValue: "shattered-glass") == .glass)
        #expect(TabCloseEffect(rawValue: "crt-power-off") == .crt)
    }
}
