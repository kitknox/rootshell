//
//  AuroraEffect.swift
//  rootshell
//
//  Aurora borealis background effect: settings and colors. Aurora/ and
//  Aurora.metal draw it.
//

import SwiftUI
import Combine

/// Aurora borealis visual effect of folded curtains hanging in the upper sky
public final class AuroraEffect: TerminalEffect, ObservableObject {
    public init() {}

    // MARK: - TerminalEffect Protocol

    public let id = "aurora"
    public let displayName = String(localized: "Aurora", bundle: .module, comment: "Background effect name: aurora borealis")
    public let previewIcon = "sparkles"
    public let effectDescription = String(localized: "Northern lights with drifting curtains and shimmering rays", bundle: .module, comment: "Background effect description for aurora")

    /// Color palette style for the aurora
    public enum ColorMode: String, CaseIterable {
        case theme
        case polarGreen
        case mysticPurple

        public var displayName: String {
            switch self {
            case .theme:
                return String(localized: "Theme", bundle: .module, comment: "Aurora color mode: derived from terminal theme")
            case .polarGreen:
                return String(localized: "Polar Green", bundle: .module, comment: "Aurora color mode: classic green aurora")
            case .mysticPurple:
                return String(localized: "Mystic Purple", bundle: .module, comment: "Aurora color mode: violet and pink aurora")
            }
        }
    }

    public var intensity: Double = 0.3 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var speed: Double = 1.0 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var themeColors: EffectThemeColors = .defaults {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Palette style for the curtain colors
    public var colorMode: ColorMode = .theme {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Fast per-ray flicker on top of the slow curtain drift
    public var rayShimmer: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public let configurationDidChange = PassthroughSubject<Void, Never>()

    // MARK: - TerminalEffect Implementation

    public func createEffectView() -> AnyView {
        AnyView(AuroraView(effect: self))
    }

    public func resetToDefaults() {
        intensity = 0.3
        speed = 1.0
        colorMode = .theme
        rayShimmer = true
    }

    public func encodeConfiguration() -> [String: Any] {
        return [
            "intensity": intensity,
            "speed": speed,
            "colorMode": colorMode.rawValue,
            "rayShimmer": rayShimmer
        ]
    }

    public func decodeConfiguration(_ data: [String: Any]) {
        if let intensity = data["intensity"] as? Double {
            self.intensity = intensity
        }
        if let speed = data["speed"] as? Double {
            self.speed = speed
        }
        if let colorModeRaw = data["colorMode"] as? String,
           let colorMode = ColorMode(rawValue: colorModeRaw) {
            self.colorMode = colorMode
        }
        if let rayShimmer = data["rayShimmer"] as? Bool {
            self.rayShimmer = rayShimmer
        }
    }

    // MARK: - Color Derivation

    /// Tiny RGB working space so all color math stays in plain doubles
    private struct RGB {
        var r: Double
        var g: Double
        var b: Double

        var vector: SIMD3<Float> { SIMD3(Float(r), Float(g), Float(b)) }

        /// Relative luminance (perceptual weights)
        var luminance: Double { 0.299 * r + 0.587 * g + 0.114 * b }

        func mixed(toward other: RGB, _ amount: Double) -> RGB {
            RGB(r: r + (other.r - r) * amount,
                g: g + (other.g - g) * amount,
                b: b + (other.b - b) * amount)
        }

        static let white = RGB(r: 1, g: 1, b: 1)

        static func fromHex(_ hex: String) -> RGB? {
            var s = hex.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("#") { s.removeFirst() }
            guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
            return RGB(r: Double((v >> 16) & 0xff) / 255,
                       g: Double((v >> 8) & 0xff) / 255,
                       b: Double(v & 0xff) / 255)
        }
    }

    // Physically anchored aurora hues: oxygen green (557nm) at the lower
    // edge, teal mid-altitude, red/magenta up high, purple lower fringe
    private static let anchorGreen = RGB(r: 0.10, g: 0.95, b: 0.45)
    private static let anchorTeal = RGB(r: 0.15, g: 0.80, b: 0.75)
    private static let anchorMagenta = RGB(r: 0.85, g: 0.25, b: 0.55)
    private static let anchorPurple = RGB(r: 0.55, g: 0.30, b: 0.90)

    /// Whether the current theme background is light (chooses blend tuning)
    var isLightBackground: Bool {
        guard let bg = RGB.fromHex(themeColors.background) else { return false }
        return bg.luminance > 0.5
    }

    private func paletteRGB(_ index: Int) -> RGB? {
        guard themeColors.palette.count > index else { return nil }
        return RGB.fromHex(themeColors.palette[index])
    }

    private func rawColors() -> (base: RGB, mid: RGB, high: RGB, fringe: RGB) {
        switch colorMode {
        case .theme:
            // Pull theme identity from the ANSI palette, then bias strongly
            // toward plausible aurora hues so any theme still reads as a sky
            let base = (paletteRGB(2) ?? Self.anchorGreen).mixed(toward: Self.anchorGreen, 0.55)
            let mid = (paletteRGB(6) ?? Self.anchorTeal).mixed(toward: Self.anchorTeal, 0.55)
            let high = (paletteRGB(5) ?? Self.anchorMagenta).mixed(toward: Self.anchorMagenta, 0.55)
            return (base, mid, high, Self.anchorPurple)
        case .polarGreen:
            return (Self.anchorGreen, Self.anchorTeal, Self.anchorMagenta, Self.anchorPurple)
        case .mysticPurple:
            return (RGB(r: 0.45, g: 0.30, b: 0.95),
                    RGB(r: 0.25, g: 0.45, b: 0.95),
                    RGB(r: 0.95, g: 0.35, b: 0.75),
                    RGB(r: 0.55, g: 0.85, b: 0.95))
        }
    }

    /// Added to a dark theme, a dark color would vanish. Light themes print the
    /// hue alone, so its brightness doesn't matter there.
    private func tuned(_ c: RGB) -> SIMD3<Float> {
        (!isLightBackground && c.luminance < 0.3 ? c.mixed(toward: .white, 0.35) : c).vector
    }

    /// The settings as the renderer takes them.
    func look(calm: Bool) -> AuroraLook {
        let raw = rawColors()
        return AuroraLook(fringe: tuned(raw.fringe), base: tuned(raw.base), mid: tuned(raw.mid), high: tuned(raw.high),
                          intensity: intensity, speed: speed, shimmer: rayShimmer && !calm, isLight: isLightBackground)
    }
}

// MARK: - Aurora SwiftUI View

struct AuroraView: View {
    @ObservedObject var effect: AuroraEffect

    @Environment(\.terminalEffectBottomInset) private var bottomInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = effect.look(calm: reduceMotion)
        // Without the shimmer nothing moves a pixel between frames, even at 20.
        AuroraSurface(look: look, frameRate: (look.shimmer ? 30 : 20) / max(EffectEnvironment.intervalScale(), 1),
                      bottomInset: bottomInset)
            .allowsHitTesting(false)
    }
}
