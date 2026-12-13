// Standalone macOS checks for SwiftUI theme colors, independent of Xcode and the terminal framework.
// swiftc -O rootshell/Core/Theme/ThemeContrast.swift scripts/render-bench/ThemeContrastChecks.swift -o /tmp/theme-checks && /tmp/theme-checks
import SwiftUI

@MainActor
final class PaletteManager {
    static let shared = PaletteManager()
    var improveTextContrast = true
}

@main
@MainActor
enum ThemeContrastChecks {
    // Compute the ratio from displayed colors independently of the solver's lookup table.
    static func ratio(_ color: Color, on background: Color, scheme: ColorScheme = .light) -> Double {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let fg = color.resolve(in: environment)
        let bg = background.resolve(in: environment)
        func linear(_ v: Float) -> Double {
            let x = Double(v)
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: Float, _ g: Float, _ b: Float) -> Double {
            0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let a = fg.opacity
        let text = luminance(bg.red * (1 - a) + fg.red * a,
                             bg.green * (1 - a) + fg.green * a,
                             bg.blue * (1 - a) + fg.blue * a)
        let base = luminance(bg.red, bg.green, bg.blue)
        return (max(text, base) + 0.05) / (min(text, base) + 0.05)
    }

    static func check(_ ink: Color, on background: Color, minimum: Double = 4.5, scheme: ColorScheme = .light) {
        let result = ThemeContrast.ink(ink, on: background, minimum: minimum, scheme: scheme)
        precondition(ratio(result, on: background, scheme: scheme) >= minimum - 0.00001)
        if ratio(ink, on: background, scheme: scheme) > minimum + 0.00001 {
            precondition(result == ink, "Changed an already readable color")
        }
    }

    static func main() {
        for n in 0...255 {
            let gray = Color(white: Double(n) / 255)
            for i in 0...255 { check(Color(white: Double(i) / 255), on: gray) }
            let labels = ThemeContrast.Labels(on: gray)
            precondition(ratio(labels.primary, on: gray) >= 4.5)
            precondition(ratio(labels.secondary, on: gray) >= 4.49999)
            for scheme in [ColorScheme.dark, .light] {
                for color in [Color.red, .green, .orange, .blue] {
                    check(color, on: gray, scheme: scheme)
                }
            }
            let background = Color(hue: Double(n) / 256, saturation: 0.6, brightness: 0.91)
            for i in 0..<64 {
                let ink = Color(hue: Double(i) / 64, saturation: 0.9, brightness: 0.75)
                check(ink, on: background)
                check(ink.opacity(0.6), on: background)
                check(ink, on: background, minimum: 3)
            }
        }
        // Selected capture requests contain a second tinted fill behind
        // the status code. Sidebar filters likewise have a fill of their own.
        for surface in [Color(white: 0.92), Color(white: 0.07), Color(white: 0.48)] {
            let labels = ThemeContrast.Labels(on: surface)
            precondition(labels.adding(.clear) == labels)
            let field = labels.adding(.primary.opacity(0.06))
            let selected = labels.adding(.blue.opacity(0.2))
            for row in [labels, selected, field] {
                precondition(ratio(row.detail, on: row.background) >= 4.49999)
                for color in [Color.green, .blue, .orange, .red] {
                    let badge = row.adding(color.opacity(0.18))
                    let ink = badge.adjusted(color, minimum: 5)
                    precondition(ratio(ink, on: badge.background, scheme: badge.scheme) >= 4.49999)
                }
            }
        }
        // A cached correction must never escape when the setting is disabled.
        let muted = Color.gray.opacity(0.4)
        precondition(ThemeContrast.ink(muted, on: .gray) != muted)
        PaletteManager.shared.improveTextContrast = false
        precondition(ThemeContrast.ink(muted, on: .gray) == muted)
        print("Theme contrast checks passed")
    }
}
