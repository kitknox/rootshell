import SwiftUI

/// Applies only to resolved theme colors. Keep raw theme swatches, persisted
/// overrides and the brightness heuristic used for layout independent of this.
@MainActor
enum ThemeContrast {
    private struct Key: Hashable {
        let ink: Color
        let background: Color
        let minimum: Double
        let scheme: ColorScheme?
    }

    // Include the scheme for system colors used in themed lists.
    private static var cache: [Key: Color] = [:]
    private static let transfer: [Double] = (0...255).map {
        let x = Double($0) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    @MainActor private struct RGB {
        let r, g, b: Int

        init(_ r: Int, _ g: Int, _ b: Int) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(_ value: Color.Resolved) {
            func byte(_ x: Float) -> Int { Int((min(1, max(0, x)) * 255).rounded()) }
            self.init(byte(value.red), byte(value.green), byte(value.blue))
        }

        var luminance: Double {
            0.2126 * transfer[r] + 0.7152 * transfer[g] + 0.0722 * transfer[b]
        }

        var color: Color {
            Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        }

        func distance(to other: RGB) -> Int {
            let dr = r - other.r, dg = g - other.g, db = b - other.b
            return dr * dr + dg * dg + db * db
        }

        /// Keep channel differences until reaching the gamut boundary, then
        /// scale the remaining range. Each channel moves monotonically.
        func candidate(lighten: Bool, against y: Double, minimum: Double) -> RGB? {
            func flip(_ x: Int) -> Int { lighten ? 255 - x : x }
            let floor = min(flip(r), flip(g), flip(b))
            let peak = max(flip(r), flip(g), flip(b))
            let span = peak - floor
            let endpoint = flip(0)
            var best = RGB(endpoint, endpoint, endpoint)
            guard ratio(best.luminance, y) >= minimum else { return nil }
            var lo = 0, hi = peak
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                func channel(_ x: Int) -> Int {
                    let v = flip(x)
                    return flip(mid >= span ? v - (peak - mid) : ((v - floor) * mid + span / 2) / span)
                }
                let trial = RGB(channel(r), channel(g), channel(b))
                if ratio(trial.luminance, y) >= minimum {
                    best = trial
                    lo = mid
                } else {
                    hi = mid
                }
            }
            return best
        }
    }

    private static func ratio(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // Derived backgrounds (e.g. a hovered tab) have fractional channels. Keep
    // their full precision, quantizing only the search for a replacement ink.
    private static func luminance(_ value: Color.Resolved) -> Double {
        0.2126 * Double(value.linearRed) + 0.7152 * Double(value.linearGreen) + 0.0722 * Double(value.linearBlue)
    }

    static func prefersDarkInk(on background: Color) -> Bool {
        let y = luminance(background.resolve(in: EnvironmentValues()))
        return ratio(0, y) >= ratio(1, y)
    }

    /// Label ink on a filled button: the system's white while it reaches 3:1,
    /// so standard blue and red buttons keep their look, else black. Nil is the system accent.
    static func buttonInk(on fill: Color?, in environment: EnvironmentValues) -> Color {
        guard let fill else { return .white }
        return ratio(1, luminance(fill.resolve(in: environment))) >= 3 ? .white : .black
    }

    static func ink(_ color: Color, on background: Color, minimum: Double = 4.5, scheme: ColorScheme? = nil) -> Color {
        guard PaletteManager.shared.improveTextContrast else { return color }
        let key = Key(ink: color, background: background, minimum: minimum, scheme: scheme)
        if let cached = cache[key] { return cached }
        var environment = EnvironmentValues()
        if let scheme { environment.colorScheme = scheme }
        let bg = background.resolve(in: environment)
        var fg = color.resolve(in: environment)
        if fg.opacity < 1 {
            let a = fg.opacity
            fg = Color.Resolved(red: bg.red + (fg.red - bg.red) * a,
                                green: bg.green + (fg.green - bg.green) * a,
                                blue: bg.blue + (fg.blue - bg.blue) * a)
        }
        let y = luminance(bg)
        var result = color
        if ratio(luminance(fg), y) < minimum {
            let original = RGB(fg)
            let dark = original.candidate(lighten: false, against: y, minimum: minimum)
            let light = original.candidate(lighten: true, against: y, minimum: minimum)
            switch (dark, light) {
            case let (d?, l?): result = (d.distance(to: original) <= l.distance(to: original) ? d : l).color
            case let (d?, nil): result = d.color
            case let (nil, l?): result = l.color
            case (nil, nil): result = ratio(0, y) >= ratio(1, y) ? .black : .white
            }
        }
        if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
        cache[key] = result
        return result
    }

    @MainActor struct Labels: Equatable {
        let background: Color
        let primary: Color
        let secondary: Color
        let detail: Color
        let scheme: ColorScheme

        /// Account for nested fills such as a status badge inside a selected row.
        /// Resolve dynamic colors in the parent's scheme before blending.
        func adding(_ fill: Color) -> Self {
            if fill == .clear { return self }
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let layer = fill.resolve(in: environment)
            let a = layer.opacity
            guard a > 0 else { return self }
            let base = background.resolve(in: environment)
            return Self(on: Color(.sRGB,
                                  red: Double(base.red + (layer.red - base.red) * a),
                                  green: Double(base.green + (layer.green - base.green) * a),
                                  blue: Double(base.blue + (layer.blue - base.blue) * a)))
        }

        func adjusted(_ color: Color, minimum: Double = 4.5) -> Color {
            ThemeContrast.ink(color, on: background, minimum: minimum, scheme: scheme)
        }

        init(on background: Color) {
            self.background = background
            let dark = prefersDarkInk(on: background)
            scheme = dark ? .light : .dark
            primary = dark ? .black : .white
            secondary = ink(primary.opacity(0.60), on: background)
            detail = ink(secondary, on: background, minimum: 6)
        }
    }
}
