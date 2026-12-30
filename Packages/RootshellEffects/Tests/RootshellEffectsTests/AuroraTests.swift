import Foundation
import Testing
@testable import RootshellEffects

@MainActor
struct AuroraTests {
    @Test func recordsMatchTheShader() {
        #expect(MemoryLayout<AuroraFrameRecord>.stride == 112)
        #expect(MemoryLayout<AuroraCurtainRecord>.stride == 80)
    }

    @Test func settingsReachTheLook() {
        let effect = AuroraEffect()
        effect.decodeConfiguration(["intensity": 0.45, "speed": 1.5, "colorMode": "mysticPurple", "rayShimmer": true])
        let look = effect.look(calm: false)
        #expect(look.intensity == 0.45 && look.speed == 1.5 && look.shimmer && !look.isLight)
        #expect(!effect.look(calm: true).shimmer)
        effect.themeColors = EffectThemeColors(background: "#eff1f5", foreground: "#4c4f69", cursor: "#dc8a78", palette: [])
        #expect(effect.look(calm: false).isLight)
    }

    /// Wrapped clocks still have to describe one continuous motion, however long a terminal stays open.
    @Test(arguments: [0.0, 900_000.0])
    func curtainsMoveContinuously(start: Double) {
        func gap(_ a: Float, _ b: Float, period: Float) -> Float {
            let d = abs(a - b).truncatingRemainder(dividingBy: period)
            return min(d, period - d)
        }
        let dt = 1.0 / 30
        for curtain in AuroraCurtain.all {
            var last = curtain.record(at: start, rayTime: start * 0.42, reach: 2).record
            for frame in 1...20_000 {
                let time = start + Double(frame) * dt
                let next = curtain.record(at: time, rayTime: time * 0.42, reach: 2).record
                for i in 0..<4 {
                    #expect(gap(last.folds[i], next.folds[i], period: 2 * .pi) < 0.02)
                    #expect(gap(last.drift[i], next.drift[i], period: 256) < 0.02)
                    #expect((0...256).contains(next.drift[i]))
                }
                #expect(abs(next.place.w - last.place.w) < 0.005)
                #expect(abs(next.surge.z - last.surge.z) < 0.01)
                // A surge only moves to its next starting point while it is dark.
                if abs(next.surge.x - last.surge.x) > 0.05 { #expect(max(next.surge.z, last.surge.z) < 0.01) }
                last = next
            }
        }
    }

    @Test func workIsBoundedOnLargeScreens() {
        let huge = AuroraScene.pixels(for: CGSize(width: 5120, height: 2000))
        #expect(huge.width * huge.height < 710_000)
        #expect(abs(huge.width / huge.height - 2.56) < 0.01)
        let phone = AuroraScene.pixels(for: CGSize(width: 402, height: 630))
        #expect(phone == CGSize(width: 302, height: 473))
    }
}
