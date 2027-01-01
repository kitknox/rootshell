//
//  ThemeGradientEffect.swift
//  rootshell
//
//  Soft drifting gradient built from the terminal theme palette: settings.
//  ThemeGradientPalette picks the colors, ThemeGradientMotion moves the glows
//  and ThemeGradientSurfaceView draws them.
//

import SwiftUI
import Combine

/// Theme-colored gradient background effect
public final class ThemeGradientEffect: TerminalEffect, ObservableObject {
    // MARK: - TerminalEffect Protocol

    public let id: String
    public let displayName = String(localized: "Theme Gradient", bundle: .module, comment: "Background effect name: gradient from theme colors")
    public let previewIcon = "paintpalette"
    public let effectDescription = String(localized: "Soft drifting glow in the terminal theme's colors", bundle: .module, comment: "Background effect description for theme gradient")

    /// Opaque window backdrop instead of a tint blended over the terminal.
    public let isBackdrop: Bool

    public init(isBackdrop: Bool = false) {
        self.isBackdrop = isBackdrop
        id = isBackdrop ? "themeGradientBackdrop" : "themeGradient"
    }

    public var intensity: Double = 0.35 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var speed: Double = 1.0 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var themeColors: EffectThemeColors = .defaults {
        didSet {
            guard themeColors != oldValue else { return }
            palette = ThemeGradientPalette(themeColors: themeColors, look: look)
            objectWillChange.send()
            configurationDidChange.send()
        }
    }

    /// Style, custom colors and adjustments.
    public var look = ThemeGradientLook() {
        didSet {
            guard look != oldValue else { return }
            palette = ThemeGradientPalette(themeColors: themeColors, look: look)
            objectWillChange.send()
            configurationDidChange.send()
        }
    }

    /// Wandering glows. Off eases back to a single still frame.
    public var drift: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public private(set) var palette = ThemeGradientPalette(themeColors: .defaults)

    public let configurationDidChange = PassthroughSubject<Void, Never>()

    // MARK: - TerminalEffect Implementation

    public func createEffectView() -> AnyView {
        AnyView(ThemeGradientView(effect: self))
    }

    public func resetToDefaults() {
        intensity = 0.35
        speed = 1.0
        drift = true
        look = ThemeGradientLook()
    }

    public func encodeConfiguration() -> [String: Any] {
        var data: [String: Any] = [
            "intensity": intensity,
            "speed": speed,
            "drift": drift
        ]
        look.encode(into: &data)
        return data
    }

    public func decodeConfiguration(_ data: [String: Any]) {
        if let intensity = data["intensity"] as? Double {
            self.intensity = intensity
        }
        if let speed = data["speed"] as? Double {
            self.speed = speed
        }
        if let drift = data["drift"] as? Bool {
            self.drift = drift
        }
        look = ThemeGradientLook(configuration: data)
    }
}
