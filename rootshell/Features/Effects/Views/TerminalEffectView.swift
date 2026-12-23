//
//  TerminalEffectView.swift
//  rootshell
//
//  Container view that displays the active terminal background effect
//

import RootshellEffects
import SwiftUI
import QuartzCore

private struct BackgroundEffectSelectionPicker: View {
    let title: LocalizedStringKey
    @Binding var effectID: String
    private var effectManager = EffectManager.shared

    init(title: LocalizedStringKey, effectID: Binding<String>) {
        self.title = title
        self._effectID = effectID
    }

    var body: some View {
        Group {
            Picker(title, selection: $effectID) {
                Text("Same as Terminal").tag(BackgroundEffectSelection.followTerminalID)
                Text("None").tag("")
                ForEach(effectManager.availableEffects) { effect in
                    Text(effect.displayName).tag(effect.id)
                }
                if !effectID.isEmpty, effectID != BackgroundEffectSelection.followTerminalID,
                   effectManager.effect(withId: effectID) == nil {
                    Text("Unavailable Effect").tag(effectID)
                }
            }
            if let effect = effectManager.selectedEffect(id: effectID) {
                NavigationLink {
                    EffectDetailView(effect: effect)
                        .settingsCloseItem()
                } label: {
                    Text("Configure Effect")
                }
            }
        }
        .onChange(of: effectID) { _, _ in
            if let solar = effectManager.selectedEffect(id: effectID)?.asEffect(SolarGraphEffect.self) {
                Task { await solar.onActivated() }
            }
            #if !CHINA_BUILD
            effectManager.selectedEffect(id: effectID)?.asEffect(LiveWeatherEffect.self)?.onActivated()
            #endif
        }
    }
}

#if !os(visionOS) && !targetEnvironment(macCatalyst)
struct KeyboardBackgroundEffectPicker: View {
    @Setting(Settings.Shaders.keyboardBackgroundEffect) private var placement
    @Setting(Settings.Shaders.keyboardEffectId) private var effectID

    var body: some View {
        Group {
            Picker("Keyboard Effect Area", selection: $placement) {
                ForEach(TerminalTouchKeyboardModel.BackgroundEffectPlacement.allCases, id: \.self) { placement in
                    Text(placement.displayName).tag(placement)
                }
            }
            .settingContextMenu(Settings.Shaders.keyboardBackgroundEffect)
            if placement != .off {
                BackgroundEffectSelectionPicker(title: "Keyboard Effect", effectID: $effectID)
                    .settingContextMenu(Settings.Shaders.keyboardEffectId)
            }
        }
    }
}
#endif

/// Container view that renders the currently active terminal effect
struct TerminalEffectView: View {
    var effectManager = EffectManager.shared

    var body: some View {
        Group {
            if let effect = effectManager.activeEffect {
                effect.createEffectView()
                    .allowsHitTesting(false)
                    // Force view recreation when effect changes
                    .id(effect.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    ZStack {
        // Simulated terminal background
        Color.black

        // Effect layer
        TerminalEffectView()

        // Simulated terminal text
        VStack(alignment: .leading, spacing: 4) {
            Text("user@host ~ $")
            Text("ls -la")
            Text("total 42")
        }
        .font(.system(.body, design: .monospaced))
        .foregroundColor(.green)
        .padding()
    }
}
