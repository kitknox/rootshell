import SwiftUI
import Combine

/// Theme colors passed to effects from ThemeManager
public struct EffectThemeColors: Equatable {
    public let background: String    // Hex color
    public let foreground: String    // Hex color
    public let cursor: String        // Hex color
    public let palette: [String]     // Palette colors (up to 16)

    /// Default colors for when no theme is available
    public static let defaults = EffectThemeColors(
        background: "#1e1e2e",
        foreground: "#cdd6f4",
        cursor: "#f5e0dc",
        palette: ["#45475a", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#cba6f7", "#94e2d5", "#bac2de"]
    )

    public init(background: String, foreground: String, cursor: String, palette: [String]) {
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.palette = palette
    }
}

/// Protocol defining the interface for all terminal visual effects
public protocol TerminalEffect: AnyObject, Identifiable {
    /// Unique identifier for this effect type
    var id: String { get }

    /// Human-readable display name
    var displayName: String { get }

    /// SF Symbol name for preview icon
    var previewIcon: String { get }

    /// Short description for UI
    var effectDescription: String { get }

    /// Effect intensity (0.0 = invisible, 1.0 = maximum)
    var intensity: Double { get set }

    /// Animation speed multiplier (0.5 = half speed, 2.0 = double speed)
    var speed: Double { get set }

    /// Theme colors for the effect
    var themeColors: EffectThemeColors { get set }

    /// Publisher for when effect configuration changes
    var configurationDidChange: PassthroughSubject<Void, Never> { get }

    /// Create the SwiftUI view for this effect
    func createEffectView() -> AnyView

    /// Reset to default configuration
    func resetToDefaults()

    /// Encode current configuration for persistence
    func encodeConfiguration() -> [String: Any]

    /// Restore configuration from persisted data
    func decodeConfiguration(_ data: [String: Any])
}

/// Default implementation for id based on type name
public extension TerminalEffect {
    var id: String { String(describing: type(of: self)) }
}
