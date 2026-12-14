// AquariumEffect.swift
// rootshell

import SwiftUI
import Combine
import UIKit

public final class AquariumEffect: TerminalEffect, ObservableObject {
    public init() {}

    public let id = "aquarium"
    public let displayName = String(localized: "Aquarium", bundle: .module, comment: "Background effect name")
    public let previewIcon = "fish.fill"
    public let effectDescription = String(localized: "A living reef with schooling fish, swaying kelp, and underwater light", bundle: .module, comment: "Aquarium effect description")
    public let configurationDidChange = PassthroughSubject<Void, Never>()
    public let objectWillChange = ObservableObjectPublisher()

    private static var defaultConfiguration: AquariumConfiguration {
        AquariumConfiguration(fishCount: UIDevice.current.userInterfaceIdiom == .phone ? 3 : 8)
    }

    private var storedConfiguration = AquariumEffect.defaultConfiguration
    public var configuration: AquariumConfiguration {
        get { storedConfiguration }
        set {
            let value = newValue.sanitized()
            guard value != storedConfiguration else { return }
            objectWillChange.send()
            storedConfiguration = value
            configurationDidChange.send()
        }
    }
    public var intensity: Double {
        get { configuration.intensity }
        set { configuration.intensity = newValue }
    }
    public var speed: Double {
        get { configuration.speed }
        set { configuration.speed = newValue }
    }
    public var themeColors: EffectThemeColors = .defaults {
        willSet { if newValue != themeColors { objectWillChange.send() } }
        // Theme updates redraw the view, but are not user configuration writes.
    }
    public var isLightBackground: Bool { aquariumPalette.isLight }

    var aquariumPalette: AquariumPalette {
        .make(configuration: configuration, background: themeColors.background, palette: themeColors.palette)
    }
    public func createEffectView() -> AnyView { AnyView(AquariumView(effect: self)) }
    public func resetToDefaults() { configuration = Self.defaultConfiguration }
    public func encodeConfiguration() -> [String: Any] { configuration.dictionary }
    public func decodeConfiguration(_ data: [String: Any]) {
        configuration = .decode(data, defaults: Self.defaultConfiguration)
    }
}
