import CoreGraphics
import Testing
@testable import RootshellEffects

@MainActor
struct ThemeGradientTests {
    @Test func themeFollowsTheBackgroundEvenWithOpposingANSIColors() {
        let colors = EffectThemeColors(background: "#24243c", foreground: "#eeeeff", cursor: "#ff0000",
                                       palette: ["#000000", "#ff0000", "#00ff00", "#ffff00", "#8888ff"])
        let palette = ThemeGradientPalette(themeColors: colors)
        #expect(palette.primary.z > palette.primary.x)
        #expect(palette.accent.z > palette.accent.y)
        let sample = palette.backdropSample
        #expect(sample.topBand.z > sample.topBand.x)
        #expect(sample.topBand.z > sample.average.z)
    }

    @Test func monochromeThemeStaysNeutral() {
        let theme = EffectThemeColors(background: "#111111", foreground: "#cccccc", cursor: "#ffffff",
                                      palette: ["#000000", "invalid", "#888888"])
        let palette = ThemeGradientPalette(themeColors: theme)
        for color in palette.colors {
            #expect(color.max() - color.min() < 0.00001)
        }
        #expect(palette.primary.x < palette.accent.x)
    }

    @Test func lightBackdropFadesTowardWhite() {
        let theme = EffectThemeColors(background: "#fff8ef", foreground: "#111111", cursor: "#dd6655", palette: [])
        let rows = ThemeGradientPalette(themeColors: theme).backdropSample.rows
        #expect(rows.last!.min() > rows.first!.min())
    }

    /// A glow as pale as its base would drift without anyone noticing.
    @Test func lightGlowsStandOutFromTheBase() {
        let theme = EffectThemeColors(background: "#eaeaea", foreground: "#232322", cursor: "#16afca",
                                      palette: ["#212121", "#b7141f", "#457b24", "#f6981e", "#134eb2", "#560088", "#0e717c"])
        let sample = ThemeGradientPalette(themeColors: theme).backdropSample
        #expect(sample.rows.last!.x - sample.topBand.x > 0.14)
        #expect(sample.topBand.min() > 0.5)
    }

    @Test func presetSeedingAndCustomAdjustments() {
        var look = ThemeGradientLook()
        look.style = .custom
        let original = ThemeGradientPalette(themeColors: .defaults)
        #expect(ThemeGradientPalette(themeColors: .defaults, look: look) == original)

        let stops = [SIMD3<Double>(1, 0, 0), SIMD3<Double>(0, 1, 0), SIMD3<Double>(0, 0, 1)]
        look.customColors = stops
        #expect(ThemeGradientPalette(themeColors: .defaults, look: look).colors == stops)
        look.brightness = 0.5
        look.vibrance = 0
        let adjusted = ThemeGradientPalette(themeColors: .defaults, look: look)
        #expect(adjusted.colors.allSatisfy { $0 == SIMD3(repeating: 0.5) })
    }

    private func drifting(from phase: Double = 0) -> ThemeGradientMotion {
        var motion = ThemeGradientMotion(phase: phase)
        motion.advance(to: 0, speed: 1, drift: true, running: true, eases: true)
        return motion
    }

    @Test func driftCarriesEveryGlowAcrossTheWindow() {
        var low = [SIMD2<Double>](repeating: SIMD2(repeating: .infinity), count: 4)
        var high = [SIMD2<Double>](repeating: SIMD2(repeating: -.infinity), count: 4)
        for second in 0..<120 {
            for (index, offset) in drifting(from: Double(second)).pose.offsets.enumerated() {
                low[index] = pointwiseMin(low[index], offset)
                high[index] = pointwiseMax(high[index], offset)
            }
        }
        for index in 0..<4 { #expect((high[index] - low[index]).min() > 0.4) }
    }

    @Test func driftOffIsTheStillGradient() {
        var motion = ThemeGradientMotion(phase: 500)
        motion.advance(to: 0, speed: 1, drift: false, running: false, eases: false)
        #expect(motion.pose == ThemeGradientPose())
        #expect(!motion.isSettling)
    }

    @Test func driftResumesWhereItPaused() {
        var motion = drifting(from: 40)
        motion.advance(to: 0.1, speed: 1, drift: true, running: true, eases: true)
        let paused = motion.pose
        motion.hold()
        motion.advance(to: 900, speed: 1, drift: true, running: true, eases: true)
        #expect(motion.pose == paused)
    }

    @Test func switchingDriftOffGlidesHome() {
        var motion = drifting(from: 40)
        var last = motion.pose, frames = 0
        repeat {
            frames += 1
            motion.advance(to: Double(frames) / 30, speed: 1, drift: false, running: true, eases: true)
            for index in 0..<4 {
                let step = motion.pose.offsets[index] - last.offsets[index]
                #expect(max(abs(step.x), abs(step.y)) < 0.03)
            }
            last = motion.pose
        } while motion.isSettling && frames < 200
        #expect(frames < 200)
        #expect(motion.pose == ThemeGradientPose())
    }

    @Test func drawsFewPixelsAtAnySize() {
        for size in [CGSize(width: 402, height: 874), CGSize(width: 1032, height: 1376), CGSize(width: 3000, height: 1700)] {
            let pixels = ThemeGradientScene.pixels(for: size)
            #expect(pixels.width * pixels.height < 405_000)
            #expect(abs(pixels.width / pixels.height - size.width / size.height) < 0.02)
        }
    }
}
