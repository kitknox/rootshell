//
//  SSHTransportSettingsView.swift
//  rootshell
//
//  Settings for SSH transport-layer behavior: connection health monitoring
//  (keepalive probes + RTT/loss tracking) and security warnings such as the
//  post-quantum key-exchange banner.
//

import SwiftUI

struct SSHTransportSettingsView: View {
    @Setting(Settings.Connections.healthMonitoring) private var sshHealthMonitoringEnabled
    @Setting(Settings.Connections.healthProbeInterval) private var sshHealthProbeInterval
    @Setting(Settings.Connections.typingPrediction) private var typingPredictionEnabled
    @Setting(Settings.Connections.typingPredictionCutoff) private var typingPredictionCutoff

    /// Echo round trips, in milliseconds, offered as the prediction cutoff.
    /// A value set another way (config file) is listed too, so it stays selected.
    static func typingPredictionCutoffChoices(including current: Int) -> [Int] {
        // 1 ms shows predictions on practically any connection.
        let choices = [1, 20, 40, 60, 80, 100, 150, 200]
        return choices.contains(current) ? choices : (choices + [current]).sorted()
    }

    private var networkFooterText: String {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        return String(localized: "Force IPv4 makes SSH TCP connections prefer IPv4 for hostnames and IPv4 addresses; IPv6 addresses are still allowed. Background keepalive requests a short grace period for active SSH and tssh connections, background tunnels, and interactive local commands, during which terminals keep processing output. It does not apply to mosh.", comment: "SSH transport settings explanation")
        #else
        return String(localized: "Force IPv4 makes SSH TCP connections prefer IPv4 for hostnames and IPv4 addresses. IPv6 addresses are still allowed.", comment: "SSH transport settings explanation")
        #endif
    }

    var body: some View {
        List {
            Section {
                SettingToggle(Settings.Connections.forceIPv4, title: "Force IPv4", icon: "network")
                    .themedRow()

                #if !targetEnvironment(macCatalyst) && !os(visionOS)
                SettingToggle(Settings.Connections.backgroundKeepalive, title: "Keep TCP SSH Alive in Background", icon: "bolt.horizontal")
                    .themedRow()
                #endif
            } header: {
                SettingGroupHeader("Network", group: .connections)
            } footer: {
                Text(networkFooterText)
            }

            Section {
                SettingToggle(Settings.Connections.typingPrediction, title: "Typing Prediction", icon: "text.cursor")
                    .themedRow()

                if typingPredictionEnabled {
                    Picker(selection: $typingPredictionCutoff) {
                        ForEach(Self.typingPredictionCutoffChoices(including: typingPredictionCutoff), id: \.self) { ms in
                            Text("\(ms) ms").tag(ms)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "stopwatch")
                            Text("Latency Cutoff")
                        }
                        .settingRow(Settings.Connections.typingPredictionCutoff)
                    }
                    .themedRow()

                    SettingToggle(Settings.Connections.typingPredictionUnderline, title: "Underline on Slow Connections", icon: "underline")
                        .themedRow()
                }
            } header: {
                SettingGroupHeader("Typing", group: .connections)
            } footer: {
                Text("On slow connections, shows what you type right away instead of waiting for the server to echo it. Predictions appear once echoes take longer than the latency cutoff, are underlined when the connection is very slow (unless turned off), and are removed if the server shows something else. Applies to SSH and tssh sessions, including herdr control mode, herdr-core, and tmux control mode panes. Mosh sessions follow the underline choice too.")
            }

            Section {
                SettingToggle(Settings.Connections.healthMonitoring, title: "Connection Health Monitoring", icon: "heart.text.square") { newValue in
                    NotificationCenter.default.post(
                        name: .sshHealthMonitoringToggled,
                        object: nil,
                        userInfo: ["enabled": newValue]
                    )
                }
                .themedRow()

                if sshHealthMonitoringEnabled {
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
                        Text("1 second").tag(1)
                        Text("5 seconds").tag(5)
                        Text("10 seconds").tag(10)
                        Text("15 seconds").tag(15)
                        Text("30 seconds").tag(30)
                        Text("60 seconds").tag(60)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "timer")
                            Text("Probe Interval")
                        }
                        .settingRow(Settings.Connections.healthProbeInterval)
                    }
                    .themedRow()
                }
            } header: {
                SettingGroupHeader("Health Monitoring", group: .connections)
            } footer: {
                Text("Periodically pings the SSH server to track round-trip time and packet loss. Shorter intervals react faster to network changes but use more data.")
            }

            Section {
                SettingToggle(Settings.Connections.publicKeyAuthProbe, title: "OpenSSH Public Key Compatibility", icon: "key")
                    .themedRow()
            } header: {
                SettingGroupHeader("Authentication", group: .connections)
            } footer: {
                Text("When enabled, SSH connections use the OpenSSH/libssh2 public-key flow: offer the public key first, then sign after the server accepts it. This can improve compatibility with some routers and embedded SSH servers, but adds one authentication round trip.")
            }

            Section {
                SettingToggle(Settings.Connections.hideNonPQKexWarning, title: "Post-Quantum Warning", icon: "shield.lefthalf.filled", inverted: true)
                    .themedRow()
            } header: {
                SettingGroupHeader("Security Warnings", group: .connections)
            } footer: {
                Text("Shows a banner after connecting when the SSH session negotiated a classical (non post-quantum) key exchange, which is vulnerable to harvest-now-decrypt-later attacks. See openssh.com/pq.html.")
            }
        }
        .themedList()
        .navigationTitle("SSH Transport")
        .navigationBarTitleDisplayMode(.inline)
    }
}
