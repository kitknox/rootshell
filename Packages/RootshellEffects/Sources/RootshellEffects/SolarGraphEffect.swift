//
//  SolarGraphEffect.swift
//  rootshell
//
//  Settings for the Solar effect: a live sky and sea where the sun and moon
//  follow the solar graph's arc through the real day.
//

import SwiftUI
import Combine
import CoreLocation
import os

/// Solar graph visual effect using real-time sun position
public final class SolarGraphEffect: TerminalEffect, ObservableObject {

    // MARK: - TerminalEffect Protocol

    public let id = "solarGraph"
    public let displayName = String(localized: "Solar", bundle: .module, comment: "Background effect name: solar graph")
    public let previewIcon = "sun.horizon"
    public let effectDescription = String(localized: "Sun arc tracks time of day", bundle: .module, comment: "Background effect description for solar graph")

    public var intensity: Double = 0.35 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var speed: Double = 1.0 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public var themeColors: EffectThemeColors = .defaults {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public let configurationDidChange = PassthroughSubject<Void, Never>()

    // MARK: - Solar-Specific Configuration

    /// Whether to show the subtle arc track
    public var showArcTrack: Bool = false {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    public nonisolated enum LocationSource: String, Sendable {
        case device, city, timeZone
    }

    /// Whose sky to show
    /// Defaults to the device so we prompt for permission on first activation
    public var locationSource: LocationSource = .device {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// The city last chosen, kept while another source is in use
    public var city: WeatherCity? {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// The city in use, or nil when there is none
    public var activeCity: WeatherCity? { locationSource == .city ? city : nil }

    /// Whether the sky follows the real weather. A time zone is too vague a place for it.
    public var matchWeather: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether a real storm brings lightning
    public var lightningFlashes: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// The time zone to estimate a place from
    public var manualTimezone: TimeZone = .current {
        didSet {
            objectWillChange.send()
            configurationDidChange.send()
        }
    }

    /// Whether to show stars at night
    public var showStars: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether stars should twinkle (animation)
    public var starTwinkle: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether the sun glares: a bright bloom around the disc
    public var showSunHotspot: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    // MARK: - Ocean Configuration

    /// Whether to show the animated ocean surface below the horizon
    public var showOcean: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether the terminal ends above the nearest waves rather than running over them
    public var reserveOceanSpace: Bool = false {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Wind over the water (0.1 = calm, 1.0 = stormy)
    public var oceanWaveAmplitude: Double = 0.4 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Sun reflection strength on water (0.0 = none, 1.0 = bright)
    public var oceanReflectionStrength: Double = 0.6 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Ocean wave animation speed multiplier (0.1 = very slow, 1.0 = normal, 3.0 = fast)
    public var oceanWaveSpeed: Double = 1.0 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether a humpback visits now and then
    public var showWhaleAnimation: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether seabirds pass by during daylight hours
    public var showBirdMigration: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    // MARK: - Moon Configuration

    /// Whether to show the moon
    public var showMoon: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Moon glow intensity multiplier (0.5 = subtle, 1.0 = normal, 1.5 = bright)
    public var moonGlowIntensity: Double = 1.0 {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether to show lunar maria (dark patches on moon surface)
    public var showMaria: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    /// Whether to show earthshine effect (subtle illumination of dark limb near new moon)
    public var showEarthshine: Bool = true {
        didSet { objectWillChange.send(); configurationDidChange.send() }
    }

    // MARK: - Demo Mode State

    /// Reference time for demo mode (shared across all views using this effect)
    public var demoStartTime: Date = Date.now

    // MARK: - Location Service

    public let locationService = SolarLocationService()

    // MARK: - Initialization

    public init() {
        // Don't auto-request location - wait until the effect is chosen
    }

    // MARK: - TerminalEffect Implementation

    public func createEffectView() -> AnyView {
        AnyView(SolarGraphView(effect: self))
    }

    public func resetToDefaults() {
        intensity = 0.35
        speed = 1.0
        showArcTrack = false
        locationSource = .device
        city = nil
        matchWeather = true
        lightningFlashes = true
        manualTimezone = .current
        showStars = true
        starTwinkle = true
        showSunHotspot = true
        showOcean = true
        reserveOceanSpace = false
        oceanWaveAmplitude = 0.4
        oceanReflectionStrength = 0.6
        oceanWaveSpeed = 1.0
        showWhaleAnimation = true
        showBirdMigration = true
        showMoon = true
        moonGlowIntensity = 1.0
        showMaria = true
        showEarthshine = true
    }

    public func encodeConfiguration() -> [String: Any] {
        var configuration: [String: Any] = [
            "intensity": intensity,
            "speed": speed,
            "showArcTrack": showArcTrack,
            "locationSource": locationSource.rawValue,
            // Older versions know only this.
            "useLocation": locationSource == .device,
            "matchWeather": matchWeather,
            "lightningFlashes": lightningFlashes,
            "manualTimezoneId": manualTimezone.identifier,
            "showStars": showStars,
            "starTwinkle": starTwinkle,
            "showSunHotspot": showSunHotspot,
            "showOcean": showOcean,
            "reserveOceanSpace": reserveOceanSpace,
            "oceanWaveAmplitude": oceanWaveAmplitude,
            "oceanReflectionStrength": oceanReflectionStrength,
            "oceanWaveSpeed": oceanWaveSpeed,
            "showWhaleAnimation": showWhaleAnimation,
            "showBirdMigration": showBirdMigration,
            "showMoon": showMoon,
            "moonGlowIntensity": moonGlowIntensity,
            "showMaria": showMaria,
            "showEarthshine": showEarthshine
        ]
        if let city { configuration.merge(city.configuration) { $1 } }
        return configuration
    }

    public func decodeConfiguration(_ data: [String: Any]) {
        if let intensity = data["intensity"] as? Double {
            self.intensity = intensity
        }
        if let speed = data["speed"] as? Double {
            self.speed = speed
        }
        if let showArcTrack = data["showArcTrack"] as? Bool {
            self.showArcTrack = showArcTrack
        }
        if let source = (data["locationSource"] as? String).flatMap(LocationSource.init) {
            locationSource = source
        } else if let useLocation = data["useLocation"] as? Bool {
            locationSource = useLocation ? .device : .timeZone
        }
        if let city = WeatherCity(configuration: data) {
            self.city = city
        }
        if let matchWeather = data["matchWeather"] as? Bool {
            self.matchWeather = matchWeather
        }
        if let lightningFlashes = data["lightningFlashes"] as? Bool {
            self.lightningFlashes = lightningFlashes
        }
        if let timezoneId = data["manualTimezoneId"] as? String,
           let timezone = TimeZone(identifier: timezoneId) {
            self.manualTimezone = timezone
        }
        if let showStars = data["showStars"] as? Bool {
            self.showStars = showStars
        }
        if let starTwinkle = data["starTwinkle"] as? Bool {
            self.starTwinkle = starTwinkle
        }
        if let showSunHotspot = data["showSunHotspot"] as? Bool {
            self.showSunHotspot = showSunHotspot
        }
        if let showOcean = data["showOcean"] as? Bool {
            self.showOcean = showOcean
        }
        if let reserveOceanSpace = data["reserveOceanSpace"] as? Bool {
            self.reserveOceanSpace = reserveOceanSpace
        }
        if let oceanWaveAmplitude = data["oceanWaveAmplitude"] as? Double {
            self.oceanWaveAmplitude = oceanWaveAmplitude
        }
        if let oceanReflectionStrength = data["oceanReflectionStrength"] as? Double {
            self.oceanReflectionStrength = oceanReflectionStrength
        }
        if let oceanWaveSpeed = data["oceanWaveSpeed"] as? Double {
            self.oceanWaveSpeed = oceanWaveSpeed
        }
        if let showWhaleAnimation = data["showWhaleAnimation"] as? Bool {
            self.showWhaleAnimation = showWhaleAnimation
        }
        if let showBirdMigration = data["showBirdMigration"] as? Bool {
            self.showBirdMigration = showBirdMigration
        }
        if let showMoon = data["showMoon"] as? Bool {
            self.showMoon = showMoon
        }
        if let moonGlowIntensity = data["moonGlowIntensity"] as? Double {
            self.moonGlowIntensity = moonGlowIntensity
        }
        if let showMaria = data["showMaria"] as? Bool {
            self.showMaria = showMaria
        }
        if let showEarthshine = data["showEarthshine"] as? Bool {
            self.showEarthshine = showEarthshine
        }
    }

    // MARK: - Location Handling

    @MainActor
    public func refreshLocation() async {
        guard locationSource == .device else { return }

        // Request permission if not determined
        if locationService.authorizationStatus == .notDetermined {
            locationService.requestPermission()
            // Wait for user response
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }

        // Check if permission was denied
        let authStatus = locationService.authorizationStatus
        if authStatus == .denied || authStatus == .restricted {
            // Permission denied - use timezone fallback, unless a city was chosen meanwhile
            if locationSource == .device { locationSource = .timeZone }
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "rootshell", category: "Solar").info("SolarGraph location denied, using timezone fallback")
            return
        }

        do {
            _ = try await locationService.requestLocation(maxAge: CachedSolarLocation.maxAge)
            objectWillChange.send()
            configurationDidChange.send()
        } catch {
            // Location failed, will use timezone fallback
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "rootshell", category: "Solar").info("SolarGraph using fallback location: \(error.localizedDescription)")
        }
    }

    /// Called when the effect becomes active - triggers initial location request
    @MainActor
    public func onActivated() async {
        await refreshLocation()
    }

    /// Whether the theme calls for the light, multiplied look.
    public var isLightBackground: Bool {
        (AquariumRGB(hex: themeColors.background)?.luminance ?? 0) > 0.5
    }

    /// Get the best available location for solar calculations
    /// Uses the chosen city or the timezone estimate if selected, otherwise the device's location
    func getBestLocation() -> CLLocationCoordinate2D {
        if let city = activeCity {
            return CLLocationCoordinate2D(latitude: city.latitude, longitude: city.longitude)
        } else if locationSource != .timeZone {
            return locationService.getBestLocation()
        } else {
            let lat = SolarCalculator.estimatedLatitude(from: manualTimezone)
            let lon = SolarCalculator.estimatedLongitude(from: manualTimezone)
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }
}
