import Foundation
import simd
import Testing
@testable import RootshellEffects

@MainActor
struct JellyfishTests {
    private let size = CGSize(width: 440, height: 956)

    private func visitors(_ species: JellyfishSpecies, count: Int = 1, reduceMotion: Bool = false) -> [Jellyfish] {
        JellyfishSpawn(viewSize: size, speed: 0.5, reduceMotion: reduceMotion, species: species).visit(count: count, at: 0)
    }

    /// Follows a visitor's lane the way JellyfishScene does.
    private func swim(_ jelly: Jellyfish, seconds: Double, each: (Double, JellyfishBody) -> Void) {
        var body = JellyfishBody(jelly)
        let velocity = jelly.laneVelocity(in: size), start = jelly.spawnFrameTime
        for frame in 1...Int(seconds * 30) {
            let t = start + Double(frame) / 30, p = jelly.position(at: t, in: size)
            body.step(lane: SIMD2(Float(p.x), Float(p.y)), velocity: SIMD2(Float(velocity.dx), Float(velocity.dy)), lean: .zero, dt: 1 / 30)
            each(t, body)
        }
    }

    @Test func settingsRoundTrip() {
        let effect = JellyfishEffect()
        effect.decodeConfiguration(["visitors": "crownJelly", "colorMode": "natural", "bloom": 0.3])
        let restored = JellyfishEffect()
        restored.decodeConfiguration(effect.encodeConfiguration())
        #expect(restored.visitors == .crownJelly)
        #expect(restored.colorMode == .natural)
        #expect(restored.bloom == 0.3)
    }

    @Test func settingsSavedBeforeSpeciesStillLoad() {
        let effect = JellyfishEffect()
        effect.decodeConfiguration(["renderingStyle": "original", "colorMode": "cosmic", "visitFrequency": "rare"])
        #expect(effect.visitors == .mixed)
        #expect(effect.renderingStyle == .original)
        #expect(effect.colorMode == .cosmic)
        #expect(effect.visitFrequency == .rare)
    }

    /// JellyfishCommon.h declares the same records.
    @Test func recordsMatchTheShaders() {
        #expect(MemoryLayout<JellyfishFrameRecord>.stride == 64)
        #expect(MemoryLayout<JellyfishBodyRecord>.stride == 192)
        #expect(MemoryLayout<JellyfishRing>.stride == 32)
        #expect(MemoryLayout<JellyfishStrandRecord>.stride == 32)
    }

    @Test func everySpeciesHasColoursInEveryMode() {
        let effect = JellyfishEffect()
        for background in ["#1e1e2e", "#eff1f5"] {
            effect.themeColors = EffectThemeColors(background: background, foreground: "#808080", cursor: "#808080", palette: [])
            for mode in JellyfishEffect.ColorMode.allCases {
                effect.colorMode = mode
                let look = effect.look(showcase: false, economical: false)
                #expect(look.palettes.count == JellyfishSpecies.allCases.count)
                #expect(look.ink == (background == "#eff1f5"))
                for palette in look.palettes.joined() {
                    for color in [palette.gel, palette.pigment, palette.organ, palette.spark] {
                        #expect(color.min() >= 0 && color.max() <= 1.001)
                    }
                }
            }
        }
    }

    @Test(arguments: JellyfishSpecies.allCases) func strandsStayAttachedAndSmooth(_ species: JellyfishSpecies) {
        var last: [SIMD4<Float>] = [], worst: Float = 0, attached = true, finite = true
        swim(visitors(species)[0], seconds: 30) { _, body in
            if last.count == body.nodes.count {
                worst = max(worst, zip(body.nodes, last).map { simd_length($0 - $1) }.max() ?? 0)
            }
            last = body.nodes
            finite = finite && body.nodes.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
            for strand in body.tentacles {
                let root = body.center + body.margin(strand.turn).place
                attached = attached && simd_distance(body.nodes[strand.first].xyz, root) < 0.01
            }
        }
        #expect(finite)
        #expect(attached)
        // Points per frame at 30 fps; a whip or a snag shows up as a leap.
        #expect(worst < 4)
    }

    @Test func aResizeCarriesTheAnimalAlong() {
        var body = JellyfishBody(visitors(.seaNettle)[0])
        for _ in 0..<60 { body.step(lane: SIMD2(100, 400), velocity: SIMD2(6, 0), lean: .zero, dt: 1 / 30) }
        let before = body.nodes.map { $0.xyz - body.center }
        body.carry(by: SIMD2(320, -220))
        body.step(lane: SIMD2(420, 180), velocity: SIMD2(6, 0), lean: .zero, dt: 1 / 30)
        let stretch = zip(before, body.nodes).map { simd_distance($0, $1.xyz - body.center) }.max() ?? .infinity
        #expect(stretch < 6)
    }

    @Test func visitorsArriveSoonAndLeaveCompletely() {
        for species in JellyfishSpecies.allCases {
            for jelly in visitors(species, count: 4) {
                let start = jelly.spawnFrameTime, radius = jelly.bellRadius
                let first = jelly.position(at: start, in: size).x
                #expect(first < -radius || first > size.width + radius)
                let entered = stride(from: start, to: start + jelly.crossingDuration, by: 0.5).first {
                    let x = jelly.position(at: $0, in: size).x
                    return x > 0 && x < size.width
                }
                #expect((entered ?? .infinity) - start < 45)
                #expect(jelly.isComplete(at: start + jelly.crossingDuration * 1.06, in: size))
            }
        }
    }

    @Test func lightShowsNeverOverlap() {
        for _ in 0..<200 {
            let times = visitors(.crownJelly)[0].shimmerTimes
            for (a, b) in zip(times, times.dropFirst()) { #expect(b - a > Jellyfish.flashDuration) }
        }
    }

    @Test func previewsOpenOnAnAnimalInView() {
        for species in JellyfishSpecies.allCases {
            let jelly = JellyfishSpawn(viewSize: size, speed: 0.5, preview: true, species: species).visit(count: 1, at: 0)[0]
            let share = jelly.position(at: 0, in: size).x / size.width
            #expect(share > 0.25 && share < 0.75)
            #expect(jelly.shimmerTimes.contains(4))
        }
    }

    @Test func aDelayMovesTheWholeVisit() {
        var jelly = visitors(.crownJelly)[0]
        let start = jelly.spawnFrameTime, flashes = jelly.shimmerTimes
        jelly.delay(by: 12)
        #expect(jelly.spawnFrameTime == start + 12)
        #expect(jelly.shimmerTimes == flashes.map { $0 + 12 })
    }
}
