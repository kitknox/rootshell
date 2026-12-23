// ButterfliesEffect.swift
// rootshell

import Combine
import simd
import SwiftUI

// MARK: - Butterflies Effect

/// Butterflies that visit now and then, wander through, and sometimes rest on
/// a wildflower that comes up to meet them.
public final class ButterfliesEffect: TerminalEffect, ObservableObject {
    public init() {}

    // MARK: - TerminalEffect Protocol

    public let id = "butterflies"
    public let displayName = String(localized: "Butterflies", bundle: .module, comment: "Background effect name: butterflies")
    public let previewIcon = "camera.macro"
    public let effectDescription = String(localized: "Lifelike butterflies wander through and rest on wildflowers", bundle: .module, comment: "Background effect description for butterflies")

    public var intensity: Double = 0.17 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var speed: Double = 0.6 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var themeColors: EffectThemeColors = .defaults {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public let configurationDidChange = PassthroughSubject<Void, Never>()

    // MARK: - Butterfly-Specific Configuration

    /// How often visits occur
    public var visitFrequency: ButterflyVisitState.VisitFrequency = .occasional {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Larger groups per visit
    public var moreButterflies: Bool = false {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// A flower sometimes comes up for a butterfly to rest on
    public var perchingEnabled: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Rapid wing beats in flight. Off, wings beat slowly between long glides.
    public var flutterEnabled: Bool = false {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Steer around on-screen terminal text and the cursor
    public var textAvoidanceEnabled: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Color mode for theming
    public enum ColorMode: String, Codable, CaseIterable {
        case garden          // Many species, painted from the theme palette
        case fieldGuide      // Many species in their own colors
        case monarch         // Warm orange/amber
        case morpho          // Luminous blue
        case themeAdaptive   // Morpho on dark themes, Monarch on light
        case glasswing       // Transparent wings with dark amber borders (Greta oto)

        public var displayName: String {
            switch self {
            case .garden: return String(localized: "Garden", bundle: .module, comment: "Butterfly color mode: multi-color from theme palette")
            case .fieldGuide: return String(localized: "Field Guide", bundle: .module, comment: "Butterfly color mode: a mix of real species in their natural colors")
            case .monarch: return String(localized: "Monarch", bundle: .module, comment: "Butterfly color mode: warm orange")
            case .morpho: return String(localized: "Morpho", bundle: .module, comment: "Butterfly color mode: luminous blue")
            case .themeAdaptive: return String(localized: "Theme Adaptive", bundle: .module, comment: "Butterfly color mode: adapts to light/dark theme")
            case .glasswing: return String(localized: "Glasswing", bundle: .module, comment: "Butterfly color mode: translucent clearwing with amber borders")
            }
        }
    }

    public var colorMode: ColorMode = .garden {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Fired by the settings "Visit Now" button; every live view (settings
    /// preview and terminal overlay) responds by spawning a visit.
    let visitRequested = PassthroughSubject<Void, Never>()

    public func requestVisit() {
        visitRequested.send()
    }

    // MARK: - TerminalEffect Implementation

    public func createEffectView() -> AnyView {
        AnyView(ButterfliesView(effect: self))
    }

    public func resetToDefaults() {
        intensity = 0.17
        speed = 0.6
        visitFrequency = .occasional
        moreButterflies = false
        perchingEnabled = true
        flutterEnabled = false
        textAvoidanceEnabled = true
        colorMode = .garden
    }

    public func encodeConfiguration() -> [String: Any] {
        return [
            "intensity": intensity,
            "speed": speed,
            "visitFrequency": visitFrequency.rawValue,
            "moreButterflies": moreButterflies,
            "perchingEnabled": perchingEnabled,
            "flutterEnabled": flutterEnabled,
            "textAvoidanceEnabled": textAvoidanceEnabled,
            "colorMode": colorMode.rawValue
        ]
    }

    public func decodeConfiguration(_ data: [String: Any]) {
        if let intensity = data["intensity"] as? Double {
            self.intensity = intensity
        }
        if let speed = data["speed"] as? Double {
            self.speed = speed
        }
        if let frequencyRaw = data["visitFrequency"] as? String,
           let frequency = ButterflyVisitState.VisitFrequency(rawValue: frequencyRaw) {
            self.visitFrequency = frequency
        }
        if let moreButterflies = data["moreButterflies"] as? Bool {
            self.moreButterflies = moreButterflies
        }
        if let perchingEnabled = data["perchingEnabled"] as? Bool {
            self.perchingEnabled = perchingEnabled
        }
        if let flutterEnabled = data["flutterEnabled"] as? Bool {
            self.flutterEnabled = flutterEnabled
        }
        if let textAvoidanceEnabled = data["textAvoidanceEnabled"] as? Bool {
            self.textAvoidanceEnabled = textAvoidanceEnabled
        }
        if let colorModeRaw = data["colorMode"] as? String,
           let colorMode = ColorMode(rawValue: colorModeRaw) {
            self.colorMode = colorMode
        }
    }

    // MARK: - Casting

    /// Whether the current theme background is light (chooses blend tuning)
    public var isLightBackground: Bool {
        guard let c = Self.rgb(themeColors.background) else { return false }
        return simd_dot(c, SIMD3(0.299, 0.587, 0.114)) > 0.5
    }

    var light: ButterflyLight {
        var light = ButterflyLight(onLight: isLightBackground)
        light.ground = Self.rgb(themeColors.background) ?? light.ground
        if themeColors.palette.count > 4, let blue = Self.rgb(themeColors.palette[4]) {
            light.rim = simd_mix(SIMD3(0.85, 0.92, 1), ButterflyPigments.linear(blue), SIMD3(repeating: 0.4))
        }
        return light
    }

    /// Opacity for an intensity. Light added to a dark theme needs more of a
    /// start than ink on a light one.
    static func strength(intensity: Double, onLight: Bool) -> Double {
        let share = min(max(intensity.isFinite ? intensity / 0.6 : 0, 0), 1)
        return onLight ? share : pow(share, 0.72)
    }

    /// Who comes on the next visit.
    func cast(_ count: Int) -> [ButterflyFlock.Guest] {
        func all(_ species: ButterflySpecies) -> [ButterflyFlock.Guest] {
            Array(repeating: ButterflyFlock.Guest(species: species, pigments: .natural(species)), count: count)
        }
        func some(_ species: [ButterflySpecies], _ paint: (Int, ButterflySpecies) -> ButterflyPigments) -> [ButterflyFlock.Guest] {
            // A red admiral is mostly black, so on a dark theme it isn't there.
            let order = species.filter { isLightBackground || $0 != .admiral }.shuffled()
            return (0..<count).map { i in
                let species = order[i % order.count]
                return ButterflyFlock.Guest(species: species, pigments: paint(i, species))
            }
        }
        switch colorMode {
        case .monarch: return all(.monarch)
        case .morpho: return all(.morpho)
        case .glasswing: return all(.glasswing)
        case .themeAdaptive: return all(isLightBackground ? .monarch : .morpho)
        case .fieldGuide: return some(ButterflySpecies.allCases) { _, species in .natural(species) }
        case .garden:
            let hues = themeHues.shuffled()
            guard hues.count > 1 else { return some(ButterflySpecies.allCases) { _, species in .natural(species) } }
            return some([.swallowtail, .peacock, .admiral, .monarch, .morpho, .blue]) { i, species in
                .themed(species, ground: hues[i % hues.count], partner: hues[(i + 1) % hues.count])
            }
        }
    }

    /// A flower that sets off the butterfly it is for.
    func flower(for guest: ButterflyFlock.Guest) -> (kind: ButterflyFlower.Kind, petal: SIMD3<Float>, tip: SIMD3<Float>) {
        let kinds: [ButterflyFlower.Kind] = switch guest.species {
        case .monarch, .glasswing: [.coneflower, .aster]
        case .morpho: [.cosmos, .coneflower]
        case .swallowtail: [.cosmos, .coneflower, .aster]
        case .peacock: [.rudbeckia, .aster]
        case .admiral: [.rudbeckia, .cosmos, .aster]
        case .blue: [.rudbeckia, .cosmos]
        }
        let kind = kinds.randomElement() ?? .cosmos
        if colorMode == .garden, let hue = themeHues.max(by: { Self.contrast($0, guest.pigments.ground) < Self.contrast($1, guest.pigments.ground) }) {
            let petals = ButterflyPigments.themed(.monarch, ground: hue, partner: hue)
            return (kind, petals.ground, petals.second)
        }
        let colors: (SIMD3<Float>, SIMD3<Float>) = switch kind {
        case .coneflower: ([0.80, 0.30, 0.56], [0.93, 0.50, 0.72])
        case .cosmos: Bool.random() ? ([0.90, 0.32, 0.60], [0.98, 0.66, 0.82]) : ([0.92, 0.62, 0.78], [0.99, 0.95, 0.96])
        case .rudbeckia: ([0.96, 0.60, 0.06], [1.0, 0.80, 0.16])
        case .aster: ([0.50, 0.36, 0.82], [0.70, 0.60, 0.95])
        }
        return (kind, ButterflyPigments.linear(colors.0), ButterflyPigments.linear(colors.1))
    }

    /// The palette's real colors, as OkLab; grays make dull butterflies.
    private var themeHues: [SIMD3<Float>] {
        themeColors.palette.prefix(8).compactMap(Self.rgb).map(ButterflyPigments.oklab(srgb:)).filter { simd_length(SIMD2($0.y, $0.z)) > 0.045 }
    }

    private static func contrast(_ lab: SIMD3<Float>, _ linear: SIMD3<Float>) -> Float {
        let c = simd_max(linear, .zero), other = ButterflyPigments.oklab(srgb: SIMD3(pow(c.x, 1 / 2.2), pow(c.y, 1 / 2.2), pow(c.z, 1 / 2.2)))
        return simd_distance(SIMD2(lab.y, lab.z), SIMD2(other.y, other.z))
    }

    private static func rgb(_ hex: String) -> SIMD3<Float>? {
        let digits = hex.trimmingCharacters(in: .whitespaces).drop { $0 == "#" }
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return nil }
        let red = Float((v >> 16) & 0xff), green = Float((v >> 8) & 0xff), blue = Float(v & 0xff)
        return SIMD3(red, green, blue) / 255
    }
}

// MARK: - Butterflies View

public struct ButterfliesView: View {
    /// `showcase` ignores the terminal's intensity and shows them in full.
    public init(effect: ButterfliesEffect, previewMode: Bool = false, showcase: Bool = false) {
        self.effect = effect
        self.previewMode = previewMode
        self.showcase = showcase
    }

    @ObservedObject var effect: ButterfliesEffect
    var previewMode = false
    var showcase = false

    @Environment(\.terminalEffectRetainsState) private var retainsState
    @Environment(\.terminalEffectBottomInset) private var bottomInset
    @StateObject private var state = ButterflyVisitState()

    public var body: some View {
        GeometryReader { geometry in
            ButterflySurface(state: state,
                             strength: showcase ? 1 : ButterfliesEffect.strength(intensity: effect.intensity, onLight: effect.isLightBackground),
                             intervalScale: EffectEnvironment.intervalScale())
                .onAppear {
                    state.viewSize = geometry.size
                    state.bottomInset = bottomInset
                    state.canvasFrameInGlobal = geometry.frame(in: .global)
                    state.start(effect: effect, previewMode: previewMode)
                }
                .onChange(of: geometry.size) { _, size in state.viewSize = size }
                .onChange(of: bottomInset) { _, inset in state.bottomInset = inset }
                .onChange(of: geometry.frame(in: .global)) { _, frame in state.canvasFrameInGlobal = frame }
                .onDisappear { state.stop(preservingVisit: retainsState) }
                .onReceive(effect.visitRequested) { state.requestVisit() }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
