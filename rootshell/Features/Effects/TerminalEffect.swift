//
//  TerminalEffect.swift
//  rootshell
//
//  Protocol defining the interface for terminal visual effects
//

import RootshellEffects
import SwiftUI
import Combine

nonisolated enum BackgroundEffectSelection {
    static let followTerminalID = "follow-terminal"
}

extension EffectThemeColors {
    init(from colors: ThemeManager.ThemeInfo.ThemeColors) {
        self.init(background: colors.background, foreground: colors.foreground,
                  cursor: colors.cursor, palette: colors.palette)
    }
}

/// Type-erased wrapper for TerminalEffect to use in collections
final class AnyTerminalEffect: Identifiable, ObservableObject {
    let id: String
    let displayName: String
    let previewIcon: String
    let effectDescription: String

    /// The underlying effect instance (type-erased)
    private let underlyingEffect: Any

    private let _getIntensity: () -> Double
    private let _setIntensity: (Double) -> Void
    private let _getSpeed: () -> Double
    private let _setSpeed: (Double) -> Void
    private let _getThemeColors: () -> EffectThemeColors
    private let _setThemeColors: (EffectThemeColors) -> Void
    private let _createEffectView: () -> AnyView
    private let _resetToDefaults: () -> Void
    private let _encodeConfiguration: () -> [String: Any]
    private let _decodeConfiguration: ([String: Any]) -> Void
    private let _configurationDidChange: PassthroughSubject<Void, Never>

    private var cancellable: AnyCancellable?

    var intensity: Double {
        get { _getIntensity() }
        set { _setIntensity(newValue) }
    }

    var speed: Double {
        get { _getSpeed() }
        set { _setSpeed(newValue) }
    }

    var themeColors: EffectThemeColors {
        get { _getThemeColors() }
        set { _setThemeColors(newValue) }
    }

    var configurationDidChange: PassthroughSubject<Void, Never> {
        _configurationDidChange
    }

    init<E: TerminalEffect>(_ effect: E) {
        self.id = effect.id
        self.displayName = effect.displayName
        self.previewIcon = effect.previewIcon
        self.effectDescription = effect.effectDescription
        self.underlyingEffect = effect

        self._getIntensity = { effect.intensity }
        self._setIntensity = { effect.intensity = $0 }
        self._getSpeed = { effect.speed }
        self._setSpeed = { effect.speed = $0 }
        self._getThemeColors = { effect.themeColors }
        self._setThemeColors = { effect.themeColors = $0 }
        self._createEffectView = { effect.createEffectView() }
        self._resetToDefaults = { effect.resetToDefaults() }
        self._encodeConfiguration = { effect.encodeConfiguration() }
        self._decodeConfiguration = { effect.decodeConfiguration($0) }
        self._configurationDidChange = effect.configurationDidChange

        // Forward configuration changes to objectWillChange
        cancellable = effect.configurationDidChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
    }

    /// Access the underlying effect instance, cast to the specified type
    func asEffect<E: TerminalEffect>(_ type: E.Type) -> E? {
        underlyingEffect as? E
    }

    func createEffectView() -> AnyView {
        _createEffectView()
    }

    func resetToDefaults() {
        _resetToDefaults()
    }

    func encodeConfiguration() -> [String: Any] {
        _encodeConfiguration()
    }

    func decodeConfiguration(_ data: [String: Any]) {
        _decodeConfiguration(data)
    }
}
