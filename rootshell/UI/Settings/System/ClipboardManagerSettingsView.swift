//
//  ClipboardManagerSettingsView.swift
//  rootshell
//
//  Settings for the in-app clipboard manager: enable/disable (disabling
//  wipes the encrypted store), biometric gate, retention, and manual clear.
//

import SwiftUI

struct ClipboardManagerSettingsView: View {
    var manager = ClipboardHistoryManager.shared

    @State private var showClearConfirmation = false
    @State private var showResetReadApprovals = false
    @State private var readApprovalSummary = ClipboardReadApprovalSummary.current()

    private var biometricTypeName: String { SSHKeyAuthManager.shared.biometricTypeName }

    var body: some View {
        List {
            Section {
                SettingToggle(
                    Settings.Clipboard.managerEnabled,
                    isOn: Binding(
                        get: { manager.isEnabled },
                        set: { manager.isEnabled = $0 }
                    ),
                    title: "Clipboard Manager",
                    icon: "list.clipboard"
                )
                .themedRow()
            } footer: {
                Text("Keeps an encrypted history of copies, pastes, and remote clipboard writes made inside the app. Turning this off deletes all history.")
                    .font(.caption)
                    .themedDetail()
            }

            Section {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "doc.on.clipboard")
                    Text("Programs Reading the Clipboard")
                    Spacer()
                    Text(readApprovalSummary.text)
                        .themedDetail()
                }
                .themedRow()

                if readApprovalSummary.hasApprovals {
                    Button(role: .destructive) {
                        showResetReadApprovals = true
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "arrow.counterclockwise")
                            Text("Reset Clipboard Read Approvals")
                        }
                    }
                    .themedRow()
                }
            } footer: {
                Text("Programs in a session, including on remote hosts, can ask to read the clipboard (OSC 52). You are asked first unless you chose to always allow the host. Copying to the clipboard is not affected.")
                    .font(.caption)
                    .themedDetail()
            }

            if manager.isEnabled {
                Section {
                    if SSHKeyAuthManager.shared.isBiometricAvailable {
                        SettingToggle(
                            Settings.Clipboard.requireBiometric,
                            isOn: Binding(
                                get: { manager.requireBiometric },
                                set: { manager.requireBiometric = $0 }
                            ),
                            title: "Require \(biometricTypeName) to Open",
                            icon: SSHKeyAuthManager.shared.biometricIconName
                        )
                        .themedRow()
                    }

                    Picker(selection: Binding(
                        get: { manager.retention },
                        set: { manager.retention = $0 }
                    )) {
                        ForEach(ClipboardHistoryManager.Retention.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "clock.arrow.circlepath")
                            Text("Keep History")
                        }
                        .settingRow(Settings.Clipboard.retention)
                    }
                    .themedRow()
                } footer: {
                    Text("Pinned entries are kept regardless of the retention period.")
                        .font(.caption)
                        .themedDetail()
                }

                Section {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "number")
                        Text("Entries")
                        Spacer()
                        Text("\(manager.entries.count)")
                            .themedDetail()
                    }
                    .themedRow()

                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "trash")
                            Text("Clear History Now")
                        }
                    }
                    .themedRow()
                } footer: {
                    Text("History is encrypted on this device and never synced.")
                        .font(.caption)
                        .themedDetail()
                }
            }
        }
        .themedList()
        .navigationTitle("Clipboard Manager")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Clear all clipboard history?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All History", role: .destructive) {
                manager.clearAll()
            }
        } message: {
            Text("This deletes every entry, including pinned ones.")
        }
        .confirmationDialog(
            "Reset clipboard read approvals?",
            isPresented: $showResetReadApprovals,
            titleVisibility: .visible
        ) {
            Button("Reset Approvals", role: .destructive) {
                ClipboardReadConsent.resetApprovals()
                readApprovalSummary = .current()
            }
        } message: {
            Text("Programs will ask again before reading the clipboard.")
        }
        .onAppear { readApprovalSummary = .current() }
    }
}

/// What the clipboard read approvals currently allow, for the settings row.
private struct ClipboardReadApprovalSummary {
    let allowAllHosts: Bool
    let hostCount: Int

    var hasApprovals: Bool { allowAllHosts || hostCount > 0 }

    var text: String {
        if allowAllHosts { return String(localized: "All Hosts Allowed") }
        if hostCount == 0 { return String(localized: "Ask") }
        if hostCount == 1 { return String(localized: "1 Host Allowed") }
        return String(localized: "\(hostCount) Hosts Allowed")
    }

    @MainActor
    static func current() -> ClipboardReadApprovalSummary {
        let policy = ClipboardReadConsent.loadPolicy()
        return ClipboardReadApprovalSummary(allowAllHosts: policy.allowAllHosts, hostCount: policy.approvedHosts.count)
    }
}
