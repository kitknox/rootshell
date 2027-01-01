//
//  SolarGraphView.swift
//  rootshell
//
//  Hands the Solar effect's settings to its Metal scene.
//

import CoreLocation
import SwiftUI

public struct SolarGraphView: View {
    @ObservedObject var effect: SolarGraphEffect
    @ObservedObject private var locationService: SolarLocationService
    private let showcase: Bool

    @Environment(\.terminalEffectBottomInset) private var bottomInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var unavailable = false
    @State private var dimFlashingLights = true

    /// `showcase` shows the scene at full strength, whatever the terminal uses.
    public init(effect: SolarGraphEffect, showcase: Bool = false) {
        self.effect = effect
        self.showcase = showcase
        locationService = effect.locationService
    }

    public var body: some View {
        let input = sceneInput
        ZStack {
            if unavailable {
                // A static dusk if Metal can't start.
                LinearGradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.28), Color(red: 0.80, green: 0.45, blue: 0.28)],
                               startPoint: .top, endPoint: .bottom)
                    .opacity(input.intensity * 0.5)
            } else {
                SolarMetalView(input: input) { unavailable = true }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .followsDimFlashingLights($dimFlashingLights)
        .task(id: FollowKey(city: effect.activeCity, following: followsWeather && scenePhase != .background)) {
            guard followsWeather, scenePhase != .background else { return }
            await EffectEnvironment.followSolarWeather(effect.activeCity)
        }
    }

    private struct FollowKey: Hashable {
        var city: WeatherCity?
        var following: Bool
    }

    /// Demo days race past, so they keep made-up skies.
    private var followsWeather: Bool { effect.matchWeather && effect.locationSource != .timeZone && effect.speed <= 1 }

    private var sceneInput: SolarSceneInput {
        let location = effect.getBestLocation()
        return SolarSceneInput(
            latitude: location.latitude, longitude: location.longitude,
            intensity: showcase ? 1 : effect.intensity,
            speed: effect.speed, demoStart: effect.demoStartTime,
            weather: followsWeather ? EffectEnvironment.solarWeather(effect.activeCity) : nil,
            showLightning: effect.lightningFlashes && !dimFlashingLights && !reduceMotion,
            showOcean: effect.showOcean, textOverWater: !effect.reserveOceanSpace, waveAmplitude: effect.oceanWaveAmplitude,
            reflectionStrength: effect.oceanReflectionStrength, waveSpeed: effect.oceanWaveSpeed,
            showWhale: effect.showWhaleAnimation, showBirds: effect.showBirdMigration,
            showArcTrack: effect.showArcTrack, showGlare: effect.showSunHotspot,
            showStars: effect.showStars, twinkle: effect.starTwinkle,
            showMoon: effect.showMoon, moonGlow: effect.moonGlowIntensity,
            showMaria: effect.showMaria, showEarthshine: effect.showEarthshine,
            isLight: effect.isLightBackground, reduceMotion: reduceMotion,
            powerScale: EffectEnvironment.intervalScale(), bottomInset: bottomInset)
    }
}

private struct SolarMetalView: UIViewRepresentable {
    let input: SolarSceneInput
    let onUnavailable: @MainActor @Sendable () -> Void

    func makeUIView(context: Context) -> SolarSurfaceView {
        let view = SolarSurfaceView(onUnavailable: onUnavailable)
        view.inKeyboard = context.environment.terminalEffectRetainsState
        view.update(input)
        return view
    }

    func updateUIView(_ view: SolarSurfaceView, context: Context) {
        view.update(input)
    }

    static func dismantleUIView(_ view: SolarSurfaceView, coordinator: ()) {
        view.tearDown()
    }
}
