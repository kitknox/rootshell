// EffectShowcaseView.swift
// rootshell

import RootshellEffects
import SwiftUI

/// Presented by the settings page, independently of the lifetime of its rows.
struct EffectShowcaseView: View {
    @ObservedObject var effect: AnyTerminalEffect
    @Environment(\.dismiss) private var dismiss

    /// Live Weather has its own showcase below; other effects show as in the terminal.
    private var isLiveWeather: Bool {
        #if CHINA_BUILD
        return false
        #else
        return effect.asEffect(LiveWeatherEffect.self) != nil
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                scene.ignoresSafeArea()
                if effect.asEffect(AquariumEffect.self) != nil {
                    // Up top, clear of the mark drawn in the sand.
                    Text("Showcase preview · terminal intensity is unchanged")
                        .font(.caption)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding()
                }
            }
            .navigationTitle(effect.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Done") { dismiss() }
                }
            }
        }
    }

    /// Fills the sheet, bar included.
    private var scene: some View {
        ZStack {
            (Color(hex: effect.themeColors.background) ?? .black)
            if let aquarium = effect.asEffect(AquariumEffect.self) {
                AquariumView(effect: aquarium, showcase: true)
                    .blendMode(aquarium.isLightBackground ? .multiply : .plusLighter)
            } else if let jellyfish = effect.asEffect(JellyfishEffect.self) {
                JellyfishView(effect: jellyfish, previewMode: true, showcase: true)
                    .blendMode(jellyfish.isLightBackground ? .multiply : .plusLighter)
            } else if let butterflies = effect.asEffect(ButterfliesEffect.self) {
                ButterfliesView(effect: butterflies, previewMode: true, showcase: true)
                    .blendMode(butterflies.isLightBackground ? .multiply : .plusLighter)
            } else if let solar = effect.asEffect(SolarGraphEffect.self) {
                SolarGraphView(effect: solar, showcase: true)
                    .blendMode(solar.isLightBackground ? .multiply : .plusLighter)
            } else if !isLiveWeather {
                EffectPreviewSurface(effect: effect)
            }
            #if !CHINA_BUILD
            if let weather = effect.asEffect(LiveWeatherEffect.self) {
                LiveWeatherView(effect: weather, showcase: true)
                    .blendMode(weather.isLightBackground ? .multiply : .plusLighter)
            }
            #endif
        }
    }
}
