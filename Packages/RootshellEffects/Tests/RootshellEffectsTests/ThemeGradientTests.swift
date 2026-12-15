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
}
