import Foundation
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

    @Test func persistedCloseEffectNames() {
        #expect(TabCloseEffect(rawValue: "shattered-glass") == .glass)
        #expect(TabCloseEffect(rawValue: "crt-power-off") == .crt)
    }
}
