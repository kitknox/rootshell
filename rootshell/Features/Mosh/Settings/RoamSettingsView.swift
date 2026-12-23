//
//  RoamSettingsView.swift
//  rootshell
//
//  Settings for Roam protocols (mosh-server, tsshd, and MPTCP)
//

import SwiftUI

struct RoamSettingsView: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Setting(Settings.Roam.predictionMode) private var defaultPredictionMode
    @Setting(Settings.Roam.trzszTransportMode) private var defaultTransportMode
    @Setting(Settings.Roam.trzszKeepPendingInput) private var keepPendingInput
    @Setting(Settings.Roam.moshUDPPorts) private var moshPorts
    @State private var moshPortsDraft: (original: String, text: String)?
    @State private var trzszPortMin: String = ""
    @State private var trzszPortMax: String = ""

    private enum Field: Hashable { case moshPorts, portMin, portMax }
    @FocusState private var focusedField: Field?

    var body: some View {
        List {
            // MARK: - About Roam
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Roam provides mobile-friendly terminal connections that survive network changes and high latency.")
                        .font(.subheadline)
                    Text("Supports mosh-server (local echo), tsshd (QUIC/KCP with NAT traversal), and Multipath TCP for seamless WiFi/cellular handover.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .themedRow()
            }

            // MARK: - Mosh Settings
            Section {
                SettingDescribedToggle(
                    Settings.Roam.holePunch,
                    title: "Enable Hole-Punch",
                    description: "Use STUN and UDP hole-punching to traverse restrictive firewalls."
                )
                .themedRow()

                Picker(selection: $defaultPredictionMode) {
                    ForEach(MoshConfig.PredictionMode.allCases, id: \.rawValue) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Prediction Mode")
                            .settingRow(Settings.Roam.predictionMode)
                        Text("Controls when local echo predictions appear in new Mosh sessions.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .themedRow()

                SettingDescribedToggle(
                    Settings.Roam.predictOverwrite,
                    title: "Overwrite Predictions",
                    description: "Replace predicted cells instead of shifting content, preserving multiplexer borders."
                )
                .themedRow()

                SettingDescribedToggle(
                    Settings.Connections.typingPredictionUnderline,
                    title: "Underline on Slow Connections",
                    description: "Underline predictions when the connection is very slow. Shared with SSH typing prediction."
                )
                .themedRow()

                SettingDescribedToggle(
                    Settings.Roam.moshAltScreen,
                    title: "Use Alternate Screen",
                    description: "Isolate Mosh rendering from the primary terminal screen."
                )
                .themedRow()

                MoshPortField(text: Binding(
                    get: { moshPortsDraft?.text ?? moshPorts },
                    set: { moshPortsDraft = (moshPortsDraft?.original ?? moshPorts, $0) }
                ), fallback: .standard, setting: Settings.Roam.moshUDPPorts)
                .focused($focusedField, equals: .moshPorts)
                .themedRow()
                .onChange(of: moshPorts) { moshPortsDraft = nil }
                .onChange(of: focusedField) { old, _ in
                    if old == .moshPorts { saveMoshPorts() }
                }
                .onDisappear { saveMoshPorts() }

                NavigationLink {
                    MoshHolePunchGuideView()
                        .settingsCloseItem()
                } label: {
                    Label("Hole-Punch Setup Guide", systemImage: "questionmark.circle")
                }
                .themedRow()
            } header: {
                SettingGroupHeader("Mosh Settings", group: .roam)
            }

            // MARK: - tssh Settings
            Section {
                Picker(selection: $defaultTransportMode) {
                    ForEach(TrzszConfig.TransportMode.allCases, id: \.rawValue) { mode in
                        VStack(alignment: .leading) {
                            Text(mode.displayName)
                        }
                        .tag(mode)
                    }
                } label: {
                    Text("Default Transport")
                        .settingRow(Settings.Roam.trzszTransportMode)
                }
                .themedRow()

                SettingToggle(Settings.Roam.trzszKeepPendingInput, title: "Discard Input While Offline", inverted: true)
                    .themedRow()

                HStack {
                    Text("Port Range Min")
                        .settingRow(Settings.Roam.trzszUDPPortMin)
                    Spacer()
                    TextField("61000", text: $trzszPortMin)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .focused($focusedField, equals: .portMin)
                        .onChange(of: trzszPortMin) { _, newValue in
                            syncPortToDefaults(key: Settings.Roam.trzszUDPPortMin, value: newValue)
                        }
                }
                .themedRow()

                HStack {
                    Text("Port Range Max")
                        .settingRow(Settings.Roam.trzszUDPPortMax)
                    Spacer()
                    TextField("61999", text: $trzszPortMax)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .focused($focusedField, equals: .portMax)
                        .onChange(of: trzszPortMax) { _, newValue in
                            syncPortToDefaults(key: Settings.Roam.trzszUDPPortMax, value: newValue)
                        }
                }
                .themedRow()

                if !isPortRangeValid {
                    Label(portRangeValidationMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .themedRow()
                }

                NavigationLink {
                    TsshdSetupGuideView()
                        .settingsCloseItem()
                } label: {
                    Label("tsshd Setup Guide", systemImage: "questionmark.circle")
                }
                .themedRow()
            } header: {
                SettingGroupHeader("tssh Settings", group: .roam)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(transportModeFooterText)
                    Text(keepPendingInputFooterText)
                }
            }

            // MARK: - SSH Settings
            Section {
                SettingToggle(Settings.Roam.multipathTCP, title: "Multipath TCP")
                    .themedRow()

                NavigationLink {
                    MPTCPSetupGuideView()
                        .settingsCloseItem()
                } label: {
                    Label("Server Setup Guide", systemImage: "questionmark.circle")
                }
                .themedRow()
            } header: {
                SettingGroupHeader("SSH Settings", group: .roam)
            } footer: {
                Text("Enables seamless handover between WiFi and cellular. Falls back to regular TCP when unavailable. The server must also support MPTCP.")
            }

            // MARK: - UDP Port Requirements
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    portRangeRow(
                        protocol: "mosh-server",
                        range: (MoshPortRange(rawValue: moshPorts) ?? .standard).rawValue,
                        note: "The server picks one port per session from this range."
                    )

                    Divider()

                    portRangeRow(
                        protocol: "tsshd",
                        range: "\(resolvedPortMin)–\(resolvedPortMax)",
                        note: "\(max(resolvedPortMax - resolvedPortMin + 1, 0)) ports. The server picks one port per session from this range."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("UDP Port Requirements")
            } footer: {
                Text("Open these UDP port ranges inbound on your server firewall. Each active session consumes one port.")
            }
        }
        .themedList()
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        #endif
        .onAppear {
            // Unset shows the placeholder, not the registry default.
            let store = SettingsStore.shared
            trzszPortMin = store.isUserSet(Settings.Roam.trzszUDPPortMin.name)
                ? String(store.get(Settings.Roam.trzszUDPPortMin)) : ""
            trzszPortMax = store.isUserSet(Settings.Roam.trzszUDPPortMax.name)
                ? String(store.get(Settings.Roam.trzszUDPPortMax)) : ""
        }
        .navigationTitle("Roam")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Helper Views

    private var transportModeFooterText: String {
        defaultTransportMode.descriptionText
    }

    private var keepPendingInputFooterText: String {
        if keepPendingInput {
            return String(localized: "Typed input is queued while tssh is offline and delivered after reconnect.", comment: "tssh keep pending input enabled footer")
        }
        return String(localized: "Typed input is discarded once tssh has heard nothing from the server for 3 seconds, which a weak connection can cause while you type.", comment: "tssh keep pending input disabled footer")
    }

    private var resolvedPortMin: Int {
        let trimmed = trzszPortMin.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 61000 }
        return Int(trimmed) ?? 61000
    }

    private var resolvedPortMax: Int {
        let trimmed = trzszPortMax.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 61999 }
        return Int(trimmed) ?? 61999
    }

    private var hasNonNumericInput: Bool {
        let minTrimmed = trzszPortMin.trimmingCharacters(in: .whitespaces)
        let maxTrimmed = trzszPortMax.trimmingCharacters(in: .whitespaces)
        return (!minTrimmed.isEmpty && Int(minTrimmed) == nil)
            || (!maxTrimmed.isEmpty && Int(maxTrimmed) == nil)
    }

    private var isPortRangeValid: Bool {
        !hasNonNumericInput
            && resolvedPortMin >= 1024 && resolvedPortMax <= 65535
            && resolvedPortMin <= resolvedPortMax
    }

    private var portRangeValidationMessage: String {
        if hasNonNumericInput {
            return String(localized: "Port values must be numbers", comment: "Roam port range validation")
        }
        if resolvedPortMin < 1024 || resolvedPortMax < 1024 {
            return String(localized: "Ports must be 1024 or higher", comment: "Roam port range validation")
        }
        if resolvedPortMin > 65535 || resolvedPortMax > 65535 {
            return String(localized: "Ports must be 65535 or lower", comment: "Roam port range validation")
        }
        if resolvedPortMin > resolvedPortMax {
            return String(localized: "Min port must be less than or equal to max port", comment: "Roam port range validation")
        }
        return ""
    }

    private func saveMoshPorts() {
        // Only commit complete edits. A partially typed range may look like a single port.
        guard let draft = moshPortsDraft else { return }
        // A sync or config reload can race the focus change, before onChange runs.
        guard draft.original == moshPorts, !SettingFileLock.isReadOnly(Settings.Roam.moshUDPPorts.name) else {
            moshPortsDraft = nil
            return
        }
        switch MoshPortRange.Input(draft.text) {
        case .inherit: _moshPorts.reset()
        case .range(let range): moshPorts = range.rawValue
        case .invalid: return
        }
        moshPortsDraft = nil
    }

    private func syncPortToDefaults(key: SettingKey<Int>, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if let intValue = Int(trimmed), intValue >= 1024, intValue <= 65535 {
            SettingsStore.shared.set(key, intValue)
        } else {
            SettingsStore.shared.reset(key)
        }
    }

    private func portRangeRow(protocol name: String, range: String, note: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "network")
                .font(.system(size: 16))
                .foregroundColor(.accentColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.subheadline)
                        .fontWeight(.medium)
                    Text("UDP \(range)")
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

}

#Preview {
    NavigationView {
        RoamSettingsView()
    }
}

struct MoshPortField: View {
    @Binding var text: String
    let fallback: MoshPortRange
    var setting: SettingKey<String>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let setting {
                    Text("UDP Port Range").settingRow(setting)
                } else {
                    Text("UDP Port Range")
                }
                Spacer()
                TextField(fallback.rawValue, text: $text)
                    .disabled(setting.map { SettingFileLock.isReadOnly($0.name) } ?? false)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
            }
            if MoshPortRange.Input(text) == .invalid {
                Text("Enter a port or an ascending range from 1024 to 65535, such as 60060:60069.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}
