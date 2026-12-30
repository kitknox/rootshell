//
//  SSHTransportSettingsView.swift
//  rootshell
//
//  Settings for SSH transport-layer behavior: a live preview, how typing
//  feels on a slow connection, how connections are kept and watched, and the
//  options for servers that need something special.
//

import SwiftUI

struct SSHTransportSettingsView: View {
    @Setting(Settings.Connections.healthMonitoring) private var sshHealthMonitoringEnabled
    @Setting(Settings.Connections.healthProbeInterval) private var sshHealthProbeInterval
    @Setting(Settings.Connections.typingPrediction) private var typingPredictionEnabled
    @Setting(Settings.Connections.typingPredictionCutoff) private var typingPredictionCutoff

    var body: some View {
        List {
            Section {
                SSHTransportPreview()
                    // Stands on the page, like the Coding Agents preview.
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            typingSection
            connectionSection
            compatibilitySection
            securitySection
        }
        .themedList()
        .navigationTitle("SSH Transport")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.connections]) }
    }

    // MARK: Sections

    private var typingSection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Connections.typingPrediction,
                title: "Typing Prediction",
                description: "Shows what you type right away instead of waiting for the server.",
                icon: "text.cursor"
            )
            .themedRow()

            Picker(selection: $typingPredictionCutoff) {
                ForEach(Self.typingPredictionCutoffChoices(including: typingPredictionCutoff), id: \.self) { ms in
                    Text(Self.typingPredictionCutoffLabel(ms)).tag(ms)
                }
            } label: {
                pickerLabel("Show Predictions", icon: "stopwatch", key: Settings.Connections.typingPredictionCutoff)
            }
            .disabled(!typingPredictionEnabled)
            .themedRow()

            // Mosh follows this too, so it stays on offer.
            SettingDescribedToggle(
                Settings.Connections.typingPredictionUnderline,
                title: "Underline on Slow Connections",
                description: "Marks letters the server hasn't confirmed yet. Also applies to Mosh.",
                icon: "underline"
            )
            .themedRow()
        } header: {
            Text("Typing")
        } footer: {
            Text("Works in SSH, tssh and local sessions, and in tmux, herdr, rootplex and Rex panes. Mosh has its own prediction modes under Roam.")
        }
    }

    private var connectionSection: some View {
        Section {
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            SettingDescribedToggle(
                Settings.Connections.backgroundKeepalive,
                title: "Keep SSH Alive in Background",
                description: "Asks for a little more time when you leave the app. Also covers tssh, tunnels and local commands, but not Mosh.",
                icon: "bolt.horizontal"
            )
            .themedRow()
            #endif

            SettingDescribedToggle(
                Settings.Connections.healthMonitoring,
                title: "Connection Health Monitoring",
                description: "Pings the server to measure delay and lost packets, and marks slow connections in the tab bar.",
                icon: "heart.text.square"
            ) { newValue in
                NotificationCenter.default.post(
                    name: .sshHealthMonitoringToggled,
                    object: nil,
                    userInfo: ["enabled": newValue]
                )
            }
            .themedRow()

            Picker(selection: Binding(
                get: { sshHealthProbeInterval },
                set: { newValue in
                    sshHealthProbeInterval = newValue
                    NotificationCenter.default.post(
                        name: .sshHealthProbeIntervalChanged,
                        object: nil,
                        userInfo: ["interval": newValue]
                    )
                }
            )) {
                ForEach(Self.probeIntervalChoices(including: sshHealthProbeInterval), id: \.self) { seconds in
                    Text(Self.probeIntervalLabel(seconds)).tag(seconds)
                }
            } label: {
                pickerLabel("Probe Interval", icon: "timer", key: Settings.Connections.healthProbeInterval)
            }
            .disabled(!sshHealthMonitoringEnabled)
            .themedRow()
        } header: {
            Text("Staying Connected")
        } footer: {
            Text("A shorter interval notices trouble sooner but uses more data.")
        }
    }

    private var compatibilitySection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Connections.forceIPv4,
                title: "Force IPv4",
                description: "Skips IPv6 when connecting to a hostname. IPv6 addresses still work.",
                icon: "network"
            )
            .themedRow()

            SettingDescribedToggle(
                Settings.Connections.publicKeyAuthProbe,
                title: "OpenSSH Public Key Compatibility",
                description: "Offers your key before signing, for some routers and embedded servers. Adds one round trip.",
                icon: "key"
            )
            .themedRow()
        } header: {
            Text("Compatibility")
        } footer: {
            Text("Try these when a server won't connect or rejects a key it should accept.")
        }
    }

    private var securitySection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Connections.hideNonPQKexWarning,
                title: "Post-Quantum Warning",
                description: "Shows a banner when traffic recorded today could be decrypted by a future quantum computer.",
                icon: "shield.lefthalf.filled",
                inverted: true
            )
            .themedRow()
        } header: {
            Text("Security")
        } footer: {
            Text("The fix is on the server: a newer SSH version. [Learn more](https://www.openssh.com/pq.html)")
        }
    }

    private func pickerLabel<V: SettingValue>(_ title: LocalizedStringKey, icon: String, key: SettingKey<V>) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: icon)
            Text(title)
        }
        .settingRow(key)
    }
}

// MARK: - Choices

/// Shared with Quick Settings. A value set another way (config file) is
/// listed too, so it stays selected.
extension SSHTransportSettingsView {
    /// Echo round trips, in milliseconds, offered as the prediction cutoff.
    static func typingPredictionCutoffChoices(including current: Int) -> [Int] {
        choices([1, 20, 40, 60, 80, 100, 150, 200], including: current)
    }

    /// 1 ms shows predictions on practically any connection.
    static func typingPredictionCutoffLabel(_ ms: Int) -> String {
        ms <= 1
            ? String(localized: "Always", comment: "Typing prediction: shown on every connection")
            : String(localized: "Over \(ms) ms", comment: "Typing prediction: shown when the server takes longer than this to answer")
    }

    static func probeIntervalChoices(including current: Int) -> [Int] {
        choices([1, 5, 10, 15, 30, 60], including: current)
    }

    static func probeIntervalLabel(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    private static func choices(_ presets: [Int], including current: Int) -> [Int] {
        presets.contains(current) ? presets : (presets + [current]).sorted()
    }
}
