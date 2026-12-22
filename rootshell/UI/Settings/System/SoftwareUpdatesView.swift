//
//  SoftwareUpdatesView.swift
//  rootshell
//

#if STANDALONE && targetEnvironment(macCatalyst)
import SwiftUI

/// Both General and About open the same screen as Settings search.
struct SoftwareUpdatesLink: View {
    @ObservedObject private var updates = UpdateManager.shared

    private var summary: String {
        switch updates.status {
        case .checking: String(localized: "Checking for Updates…")
        case .available: String(localized: "Update Available")
        case .needsApproval: String(localized: "Approval Required")
        case .preparing: String(localized: "Preparing Update…")
        case .readyOnQuit: String(localized: "Ready to Install on Quit")
        case .failed: String(localized: "Update Failed")
        case .idle, .upToDate, .noAutomaticUpdate: updates.automaticUpdates.displayName
        }
    }

    var body: some View {
        let destination = SettingsSearchDestination.softwareUpdates
        NavigationLink(value: destination) {
            SettingsHubLabel(icon: destination.systemImage, title: Text(destination.title), value: summary)
        }
        .themedRow()
    }
}

struct SoftwareUpdatesView: View {
    @ObservedObject private var updates = UpdateManager.shared
    @Setting(Settings.System.screenshotMode) private var screenshotMode

    var body: some View {
        List {
            Section {
                if !screenshotMode,
                   let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    LabeledContent("Installed Version", value: "\(version) (\(build))")
                        .textSelection(.enabled)
                        .themedRow()
                }

                updateStatus
                LabeledContent {
                    if let date = updates.lastUpdateCheckDate {
                        Text(date, format: .dateTime.month().day().year().hour().minute())
                    } else {
                        Text("Never")
                    }
                } label: {
                    if case .failed = updates.status {
                        Text("Last Attempt")
                    } else {
                        Text("Last Checked")
                    }
                }
                .themedRow()

                if updates.automaticUpdates != .off, let date = updates.nextUpdateCheckDate,
                   date > Date.now, updates.status.canPrepare {
                    LabeledContent("Next Check") {
                        Text(date, format: .dateTime.month().day().hour().minute())
                    }
                    .themedRow()
                }

                if !updates.status.isWorking || updates.canCheckForUpdates {
                    updateAction
                }
                if updates.status == .noAutomaticUpdate {
                    Button("Reset Skipped Updates and Check…") {
                        updates.checkForUpdates(includingSkipped: true)
                    }
                    .disabled(!updates.canCheckForUpdates)
                    .themedRow()
                }
            } footer: {
                if case .readyOnQuit = updates.status {
                    Text("Quit rootshell (⌘Q) to install. Closing a window can leave the app running. Changing Automatic Updates only affects future updates.")
                } else if case .needsApproval = updates.status {
                    Text("The update has downloaded. Review it to approve installation.")
                }
            }

            Section {
                Picker("Automatic Updates", selection: Binding(
                    get: { updates.automaticUpdates },
                    set: { updates.setAutomaticUpdates($0) }
                )) {
                    ForEach(UpdateManager.AutomaticUpdates.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .themedRow()

                if updates.automaticUpdates != .off {
                    Picker("Check Interval", selection: Binding(
                        get: { updates.updateCheckInterval },
                        set: { updates.setUpdateCheckInterval($0) }
                    )) {
                        ForEach(UpdateManager.UpdateCheckInterval.allCases) { interval in
                            Text(interval.displayName).tag(interval)
                        }
                    }
                    .pickerStyle(.menu)
                    .themedRow()
                }
            } footer: {
                switch updates.automaticUpdates {
                case .off:
                    Text("rootshell only checks for updates when you ask.")
                case .notify:
                    Text("rootshell checks for updates while it’s open and asks before downloading them.")
                case .installOnQuit:
                    Text("Turn this on to check now and download updates in the background. Some updates need approval.")
                }
            }
        }
        .themedList()
        .navigationTitle("Software Updates")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var updateAction: some View {
        Button {
            updates.checkForUpdates()
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "arrow.clockwise.circle")
                if case .failed = updates.status {
                    Text("Try Again…")
                } else {
                    Text(updates.actionTitle)
                }
            }
        }
        .disabled(!updates.canCheckForUpdates)
        .themedRow()
    }

    @ViewBuilder
    private var updateStatus: some View {
        switch updates.status {
        case .idle:
            EmptyView()
        case .checking:
            progressRow("Checking for Updates…")
        case .noAutomaticUpdate:
            Text("No automatic updates available")
                .themedRow()
        case .upToDate:
            Label("rootshell is up to date", systemImage: "checkmark.circle")
                .themedRow()
        case .available(let version, _):
            versionRow("Update Available", version: version)
        case .preparing(let version):
            progressRow("Preparing Update…", version: version)
        case .needsApproval(let version):
            versionRow("Approval Required", version: version)
        case .readyOnQuit(let version):
            versionRow("Ready to Install on Quit", version: version)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Update Failed", systemImage: "exclamationmark.triangle")
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .themedRow()
        }
    }

    private func progressRow(_ title: LocalizedStringKey, version: String? = nil) -> some View {
        LabeledContent {
            if let version, !screenshotMode { Text(version) }
        } label: {
            HStack {
                ProgressView().controlSize(.small)
                Text(title)
            }
        }
        .themedRow()
    }

    private func versionRow(_ title: LocalizedStringKey, version: String) -> some View {
        LabeledContent(title, value: screenshotMode ? "" : version)
            .themedRow()
    }
}
#endif
