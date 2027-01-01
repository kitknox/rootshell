//
//  ThemeGradientPalette.swift
//  rootshell
//
//  Theme Gradient colors: a style picks the shader's three colors from the
//  terminal theme, then the look's vibrance and brightness apply.
//

import SwiftUI
import Foundation

/// How the gradient draws its colors from the theme. Custom uses the look's own colors.
public enum ThemeGradientStyle: String, CaseIterable, Identifiable {
    case theme, glow, contrast, spectrum, tonal, warm, cool, mist, custom

    public var id: String { rawValue }

    public static var presets: [ThemeGradientStyle] { allCases.filter { $0 != .custom } }
}

/// Everything besides the theme that shapes the gradient colors.
public struct ThemeGradientLook: Equatable {
    public var style: ThemeGradientStyle = .theme
    /// Primary, accent and mid in sRGB; set once the user customizes.
    public var customColors: [SIMD3<Double>]?
    public var vibrance: Double = 1
    public var brightness: Double = 1

    public static let vibranceRange = 0.0...1.6
    public static let brightnessRange = 0.5...1.5

    public var hasAdjustments: Bool { vibrance != 1 || brightness != 1 }

    public init() {}

    public init(configuration data: [String: Any]) {
        if let raw = data["style"] as? String, let style = ThemeGradientStyle(rawValue: raw) {
            self.style = style
        }
        if let hexes = data["customColors"] as? [String] {
            let colors = hexes.compactMap { ThemeGradientPalette.rgb(hex: $0) }
            if colors.count == 3 { customColors = colors }
        }
        if let vibrance = data["vibrance"] as? Double {
            self.vibrance = min(max(vibrance, Self.vibranceRange.lowerBound), Self.vibranceRange.upperBound)
        }
        if let brightness = data["brightness"] as? Double {
            self.brightness = min(max(brightness, Self.brightnessRange.lowerBound), Self.brightnessRange.upperBound)
        }
    }

    public func encode(into data: inout [String: Any]) {
        data["style"] = style.rawValue
        if let customColors { data["customColors"] = customColors.map { ThemeGradientPalette.hex($0) } }
        data["vibrance"] = vibrance
        data["brightness"] = brightness
    }
}

/// Shader colors derived once per theme and look: the primary base, an
/// accent glow, and a mid tone that bridges them.
public struct ThemeGradientPalette: Equatable {
    public var primary: SIMD3<Double>
    public var accent: SIMD3<Double>
    public var mid: SIMD3<Double>
    public var isLight: Bool

    public var colors: [SIMD3<Double>] { [primary, accent, mid] }

    private struct HSB {
        var h: Double
        var s: Double
        var b: Double
    }

    public init(themeColors: EffectThemeColors, look: ThemeGradientLook = ThemeGradientLook()) {
        let background = Self.rgb(hex: themeColors.background) ?? SIMD3(0.1, 0.1, 0.15)
        isLight = Self.isLight(background)
        var colors: [SIMD3<Double>]
        if look.style == .custom, let custom = look.customColors, custom.count == 3 {
            colors = custom
        } else {
            colors = Self.styleColors(themeColors: themeColors, style: look.style)
        }
        if look.hasAdjustments {
            colors = colors.map {
                var hsb = Self.hsb($0)
                hsb.s = min(1, hsb.s * look.vibrance)
                hsb.b = min(1, hsb.b * look.brightness)
                return Self.rgb(hsb)
            }
        }
        primary = colors[0]
        accent = colors[1]
        mid = colors[2]
    }

    // ANSI yellow and blue of equal HSB brightness have very different visual
    // weights across a window. Choose the stops in OKLCH, then render in sRGB.
    private struct Tone {
        let lightness: Double
        let chroma: Double
        let hue: Double  // degrees

        init(_ rgb: SIMD3<Double>) {
            let lab = OklabColorSpace.sRGBToOklab(rgb.x, rgb.y, rgb.z)
            lightness = lab.L
            chroma = hypot(lab.a, lab.b)
            hue = atan2(lab.b, lab.a) * 180 / .pi
        }

        func distance(to angle: Double) -> Double {
            abs((hue - angle).remainder(dividingBy: 360))
        }

        static func rgb(hue: Double, lightness: Double, chroma: Double) -> SIMD3<Double> {
            let angle = hue * .pi / 180
            let rgb = OklabColorSpace.oklabToSRGB(lightness, chroma * cos(angle), chroma * sin(angle))
            return SIMD3(rgb.r, rgb.g, rgb.b)
        }
    }

    /// A style's colors before the look's adjustments; custom starts from the theme style.
    public static func styleColors(themeColors: EffectThemeColors, style: ThemeGradientStyle) -> [SIMD3<Double>] {
        let background = rgb(hex: themeColors.background) ?? SIMD3(0.1, 0.1, 0.15)
        let foreground = rgb(hex: themeColors.foreground) ?? SIMD3(0.8, 0.8, 0.85)
        let paper = Tone(background), ink = Tone(foreground)
        let light = isLight(background)

        // Skip ANSI grays. On neutral backgrounds favor a colored cursor or
        // foreground, then the theme's blue, before falling back to other hues.
        let cursor = rgb(hex: themeColors.cursor).map(Tone.init)
        let ansi = [4, 5, 6, 2, 1, 3, 12, 13, 14, 10, 9, 11].compactMap { index -> Tone? in
            guard themeColors.palette.indices.contains(index) else { return nil }
            return rgb(hex: themeColors.palette[index]).map(Tone.init)
        }
        let colors = ([cursor, ink].compactMap { $0 } + ansi).filter { $0.chroma > 0.035 }
        let anchor = paper.chroma > 0.008 ? paper : colors.first ?? paper

        // Snap to an actual theme hue when it fits the requested harmony.
        func nearest(_ hue: Double, within radius: Double) -> Double {
            guard let match = colors.min(by: { $0.distance(to: hue) < $1.distance(to: hue) }),
                  match.distance(to: hue) <= radius else { return hue }
            return match.hue
        }

        let strength = colors.map(\.chroma).max() ?? max(anchor.chroma, ink.chroma)
        var chroma = strength < 0.008 ? 0 : min(0.082, strength * 0.53)
        var base = anchor.chroma > 0.008 ? anchor.hue : 265
        // Prefer an analogous accent about 50° away. Only Contrast and
        // Spectrum deliberately cross to the opposite side of the wheel.
        var glow = colors.filter { $0.distance(to: base) <= 75 }.min {
            abs($0.distance(to: base) - 50) < abs($1.distance(to: base) - 50)
        }?.hue ?? base
        var depth = light ? 0.80 : min(0.39, max(0.27, paper.lightness + 0.085))
        var peak = light ? 0.54 : depth + 0.24

        switch style {
        case .theme, .custom:
            // Favor amber over lime next to a dark gold surface.
            if !light && (55...110).contains(base) {
                glow = nearest(base - 45, within: 30)
                chroma *= 0.8
            }
        case .glow:
            depth = light ? 0.92 : depth - 0.10
            peak = light ? 0.38 : peak + 0.12
            chroma *= 1.25
        case .contrast:
            glow = nearest(base + 180, within: 50)
            chroma = max(chroma, 0.09)
        case .spectrum:
            glow = nearest(base + 120, within: 30)
            chroma = max(chroma, 0.11)
        case .tonal:
            glow = base
            chroma *= 0.75
        case .warm, .cool:
            let center = style == .warm ? 35.0 : 250.0
            base = nearest(center + 25, within: 24)
            glow = nearest(center - 25, within: 24)
            chroma = max(chroma, 0.07)
        case .mist:
            depth = light ? 0.91 : min(0.37, max(0.2, paper.lightness + 0.04))
            peak = light ? 0.78 : depth + 0.12
            chroma *= 0.42
        }

        let primary = Tone.rgb(hue: base, lightness: depth, chroma: chroma * 0.72)
        let accent = Tone.rgb(hue: glow, lightness: peak, chroma: chroma * 1.65)
        let mid = style == .spectrum
            ? Tone.rgb(hue: nearest(base - 120, within: 30), lightness: (depth + peak) / 2, chroma: chroma * 1.45)
            : (primary + accent) / 2
        return readableStops([primary, accent, mid], background: background, foreground: foreground, light: light)
    }

    /// How strongly a light theme prints a glow at its peak; the shader has the same number.
    private static let lightGlowInk = 0.75

    /// Protect text under the glow before applying explicit user adjustments.
    /// This runs on palette changes, never per pixel or frame.
    private static func readableStops(_ stops: [SIMD3<Double>], background: SIMD3<Double>,
                                      foreground: SIMD3<Double>, light: Bool) -> [SIMD3<Double>] {
        func luminance(_ rgb: SIMD3<Double>) -> Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(rgb.x) + 0.7152 * linear(rgb.y) + 0.0722 * linear(rgb.z)
        }
        let ink = luminance(foreground) + 0.05
        let paper = luminance(background) + 0.05
        // Aim for 4.5 with a small rounding margin, or retain the original
        // contrast when the theme itself is lower.
        let target = min(4.56, light ? paper / ink : ink / paper)
        func adjusted(_ c: SIMD3<Double>, _ amount: Double) -> SIMD3<Double> {
            // Lift light stops together to keep the tint in the darker channels.
            light ? (c + amount).clamped(lowerBound: .zero, upperBound: .one) : c * (1 - amount)
        }
        func readable(_ amount: Double) -> Bool {
            // The shader caps overlapping glows at this much accent.
            let peak = adjusted(stops[0], amount) * 0.35 + adjusted(stops[1], amount) * 0.65
            let surface = luminance(light ? 1 - (1 - peak) * lightGlowInk : peak) + 0.05
            return (light ? surface / ink : ink / surface) >= target
        }
        if readable(0) { return stops }
        var low = 0.0, high = 1.0
        for _ in 0..<10 {
            let step = (low + high) / 2
            if readable(step) { high = step } else { low = step }
        }
        return stops.map { adjusted($0, high) }
    }

    // MARK: Backdrop sample

    /// Area-averaged backdrop shading, in sRGB like the backdrop drawable.
    public struct Sample: Equatable {
        public var average: SIMD3<Double>
        /// The strip under the status bar and top tabs.
        public var topBand: SIMD3<Double>
        /// Each row's average, top to bottom, for chrome elsewhere in the window.
        public var rows: [SIMD3<Double>]
    }

    private static var cachedSample: (palette: ThemeGradientPalette, sample: Sample)?

    /// Undrifted backdrop averaged over a nominal 16:10 window.
    public var backdropSample: Sample {
        if let cached = Self.cachedSample, cached.palette == self { return cached.sample }
        let size = SIMD2<Double>(1280, 800)
        let columns = 32, rows = 20, topRows = 2
        var total = SIMD3<Double>.zero, top = SIMD3<Double>.zero
        var rowTotals = [SIMD3<Double>](repeating: .zero, count: rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let x: Double = (Double(column) + 0.5) / Double(columns) * size.x
                let y: Double = (Double(row) + 0.5) / Double(rows) * size.y
                let position = SIMD2<Double>(x, y)
                let rgb = backdropShade(at: position, size: size)
                total += rgb
                rowTotals[row] += rgb
                if row < topRows { top += rgb }
            }
        }
        let sample = Sample(average: total / Double(columns * rows), topBand: top / Double(columns * topRows),
                            rows: rowTotals.map { $0 / Double(columns) })
        Self.cachedSample = (self, sample)
        return sample
    }

    /// CPU copy of themeGradientShade's still backdrop in ThemeGradient.metal; keep in sync.
    private func backdropShade(at position: SIMD2<Double>, size: SIMD2<Double>) -> SIMD3<Double> {
        typealias Shares = SIMD3<Double>  // accent, mid, primary
        func ramp(_ t: Double, _ w0: Shares, _ l1: Double, _ w1: Shares, _ l2: Double, _ w2: Shares) -> Shares {
            let u = min(max(t, 0), 1)
            let t = u * u * (3 - 2 * u)
            if t < l1 { return w0 + (w1 - w0) * (t / l1) }
            if t < l2 { return w1 + (w2 - w1) * ((t - l1) / (l2 - l1)) }
            return w2 * (1 - (t - l2) / (1 - l2))
        }
        func over(_ dst: SIMD2<Double>, _ glow: Shares) -> SIMD2<Double> {
            SIMD2(glow.x, glow.y) + dst * (1 - glow.x - glow.y - glow.z)
        }
        func distance(to anchor: SIMD2<Double>) -> Double {
            let d = position - anchor * size
            return (d.x * d.x + d.y * d.y).squareRoot()
        }

        let s = min(size.x, size.y), h = size.y
        var w = over(.zero, ramp(distance(to: SIMD2(0.10, 0.10)) / (1.05 * s),
                                 Shares(0.6, 0, 0), 0.3, Shares(0.3, 0, 0), 0.7, Shares(0, 0.15, 0)))
        w = over(w, ramp((distance(to: SIMD2(0.70, 1.10)) - 0.2 * h) / (0.6 * h),
                         Shares(0, 0, 0.4), 0.3, Shares(0, 0, 0.2), 0.6, Shares(0, 0.1, 0)))
        w = over(w, ramp(distance(to: SIMD2(1.00, 0.50)) / (0.65 * s),
                         Shares(0, 0.4, 0), 0.5, Shares(0.1, 0, 0), 0.75, Shares(0.05, 0, 0)))
        w = over(w, ramp(distance(to: SIMD2(0.35, 0.45)) / (0.35 * s),
                         Shares(0.25, 0, 0), 0.4, Shares(0, 0.15, 0), 0.7, Shares(0, 0.075, 0)))
        var glow = w.x + 0.5 * w.y
        if glow > 0.58 {
            let capped = 0.58 + 0.07 * (1 - exp((0.58 - glow) / 0.07))
            w *= capped / glow
            glow = capped
        }

        let y = position.y / size.y
        let shade = 0.42 * y * y * (3 - 2 * y)
        let rgb = primary + (accent - primary) * w.x + (mid - primary) * w.y
        let ink = 0.45 + (Self.lightGlowInk - 0.45) * (glow / 0.65)
        return isLight ? 1 - (1 - rgb) * (ink * (1 - shade)) : rgb * (1 - shade)
    }

    // MARK: Color math

    private static func isLight(_ rgb: SIMD3<Double>) -> Bool {
        0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z > 0.5
    }

    public static func rgb(hex: String) -> SIMD3<Double>? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return SIMD3(Double((v >> 16) & 0xff), Double((v >> 8) & 0xff), Double(v & 0xff)) / 255
    }

    public static func hex(_ rgb: SIMD3<Double>) -> String {
        let bytes = [rgb.x, rgb.y, rgb.z].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", bytes[0], bytes[1], bytes[2])
    }

    private static func hsb(_ c: SIMD3<Double>) -> HSB {
        let maxC = c.max(), minC = c.min()
        let delta = maxC - minC
        var h = 0.0
        if delta > 0 {
            if maxC == c.x {
                h = ((c.y - c.z) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == c.y {
                h = (c.z - c.x) / delta + 2
            } else {
                h = (c.x - c.y) / delta + 4
            }
            h /= 6
            if h < 0 { h += 1 }
        }
        return HSB(h: h, s: maxC > 0 ? delta / maxC : 0, b: maxC)
    }

    private static func rgb(_ hsb: HSB) -> SIMD3<Double> {
        let h = (hsb.h - floor(hsb.h)) * 6
        let c = hsb.b * hsb.s
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = hsb.b - c
        let base: SIMD3<Double>
        switch Int(h) {
        case 0: base = SIMD3(c, x, 0)
        case 1: base = SIMD3(x, c, 0)
        case 2: base = SIMD3(0, c, x)
        case 3: base = SIMD3(0, x, c)
        case 4: base = SIMD3(x, 0, c)
        default: base = SIMD3(c, 0, x)
        }
        return base + m
    }
}

extension Color {
    init?(hex: String) {
        // Match the app's Color(hex:) parsing for existing user themes.
        let value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var rgb: UInt64 = 0
        guard Scanner(string: value).scanHexInt64(&rgb) else { return nil }
        self.init(red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}
