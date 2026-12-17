//
//  SettingsSections.swift
//  rootshell
//
//  Top-level Settings section views.
//

import RootshellEffects
import SwiftUI

struct SettingsAppearanceSection: View {
    var themeManager = ThemeManager.shared
    @Setting(Settings.Theme.dayNightEnabled) private var dayNightEnabled
    @ObservedObject var fontManager = FontManager.shared
    @ObservedObject var appearanceManager = AppearanceManager.shared
    var transparencyManager = TransparencyManager.shared
    var effectManager = EffectManager.shared
    @ObservedObject var iconManager = AppIconManager.shared
    @Setting(Settings.Shaders.tabCloseEffect) private var tabCloseEffect
    @Setting(Settings.Tabs.barHidden) private var tabBarHidden

    @ViewBuilder
    private var windowSettingsSecondaryLabel: some View {
        Text(tabBarHidden ? String(localized: "Tab Bar Hidden", comment: "Window settings: tab bar status") : String(localized: "Tab Bar Visible", comment: "Window settings: tab bar status"))
            .themedForeground(.secondary)
            .font(.subheadline)
    }

    var body: some View {
        List {
            Section {
                if AppIconManager.isSupported {
                    NavigationLink(value: SettingsSearchDestination.appIcon) {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "app.badge")
                            Text(String(localized: "App Icon", comment: "Settings row: app icon picker"))
                            SettingPinTag(Settings.Theme.appIconVariant.erased)
                            Spacer()
                            Text(iconManager.selectedVariant.displayName)
                                .themedForeground(.secondary)
                                .font(.subheadline)
                            Image(iconManager.selectedVariant.previewAssetName)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)
                        }
                    }
                    .themedRow()
                    .settingContextMenu(Settings.Theme.appIconVariant)
                }

                NavigationLink(value: SettingsSearchDestination.theme) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "paintpalette")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Theme")
                                SettingPinTag(group: .theme)
                            }
                            Group {
                                if dayNightEnabled {
                                    Text("Day & Night · \(themeManager.currentTheme)")
                                } else {
                                    Text("Static · \(themeManager.currentTheme)")
                                }
                            }
                            .themedForeground(.secondary)
                            .font(.subheadline)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        }
                        .layoutPriority(1)
                        Spacer()
                        if let themeInfo = themeManager.currentThemeInfo {
                            TerminalSnippetView(colors: themeInfo.colors, compact: true)
                                .frame(width: 100, height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.theme)

                NavigationLink(value: SettingsSearchDestination.palette) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "swatchpalette")
                        Text("Colors")
                        SettingPinTag(group: .palette)
                        Spacer()
                        Text(PaletteManager.shared.improveTextContrast
                            ? String(localized: "Contrast On", comment: "Colors summary when Improve Text Contrast is enabled")
                            : String(localized: "Contrast Off", comment: "Colors summary when Improve Text Contrast is disabled"))
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.palette)

                NavigationLink(value: SettingsSearchDestination.font) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "textformat")
                        Text("Font")
                        SettingPinTag(group: .font)
                        Spacer()
                        Text("\(fontManager.currentFontFamilyDisplayName) - \(Int(fontManager.currentFontSize))pt")
                            .themedForeground(.secondary)
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.font)

                NavigationLink(value: SettingsSearchDestination.cursor) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "character.cursor.ibeam")
                        Text("Cursor")
                        SettingPinTag(group: .cursor)
                        Spacer()
                        Text(CursorManager.shared.cursorStyle.displayName)
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.cursor)

                NavigationLink(value: SettingsSearchDestination.appearanceMode) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "circle.lefthalf.filled")
                        Text("Appearance Mode")
                        SettingPinTag(group: .theme)
                        Spacer()
                        Text(appearanceManager.currentAppearanceMode.displayName)
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.theme)

                NavigationLink(value: SettingsSearchDestination.backgroundEffect) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "sparkles")
                        Text("Background Effect")
                        SettingPinTag(group: .shaders)
                        Spacer()
                        Text(effectManager.activeEffect?.displayName ?? String(localized: "None", comment: "Background effect: no effect active"))
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.shaders)

                NavigationLink(value: SettingsSearchDestination.tabCloseEffects) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "sparkles.rectangle.stack")
                        Text("Tab Close Effects")
                        SettingPinTag(Settings.Shaders.tabCloseEffect.erased)
                        Spacer()
                        Text(tabCloseEffect.title)
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingContextMenu(Settings.Shaders.tabCloseEffect)

                NavigationLink(value: SettingsSearchDestination.customShaders) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "cpu")
                        Text("Custom Shaders")
                        SettingPinTag(group: .shaders)
                        Spacer()
                        if ShaderManager.shared.enabledShaderCount == 0 {
                            Text("None")
                                .themedForeground(.secondary)
                                .font(.subheadline)
                        } else {
                            Text("\(ShaderManager.shared.enabledShaderCount) active")
                                .themedForeground(.secondary)
                                .font(.subheadline)
                        }
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.shaders)

                NavigationLink(value: SettingsSearchDestination.transparency) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "slider.horizontal.below.rectangle")
                        Text("Transparency")
                        SettingPinTag(group: .transparency)
                        Spacer()
                        Text(transparencyManager.backgroundOpacity, format: .wholePercent)
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.transparency)

                NavigationLink(value: SettingsSearchDestination.window) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "macwindow")
                        Text("Window")
                        SettingPinTag(group: .window)
                        Spacer()
                        windowSettingsSecondaryLabel
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.window)

                NavigationLink(value: SettingsSearchDestination.battery) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "battery.25percent")
                        Text("Battery")
                        SettingPinTag(group: .power)
                        Spacer()
                        Text(PowerManager.shared.tier.displayName)
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.power)

                #if STANDALONE && targetEnvironment(macCatalyst)
                NavigationLink(value: SettingsSearchDestination.visor) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "rectangle.topthird.inset.filled")
                        Text("Visor")
                        SettingPinTag(group: .visor)
                        Spacer()
                        Text(VisorSettings.shared.enabled ? "On" : "Off")
                            .themedForeground(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.visor)
                #elseif os(iOS)
                if UIDevice.current.userInterfaceIdiom == .pad {
                    NavigationLink(value: SettingsSearchDestination.visor) {
                        Label("Visor", systemImage: "rectangle.topthird.inset.filled")
                    }
                    .themedRow()
                    .settingGroupContextMenu(.visor)
                }
                #endif
            }
        }
        .themedList()
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings → Connections: hub rows grouped into keys, sessions, sharing,
/// accounts, and history.
struct SettingsConnectionsSection: View {
    @ObservedObject var sshKeyManager = SSHKeyManager.shared
    @ObservedObject var sshHistoryManager = SSHConnectionHistoryManager.shared
    @ObservedObject var hssConfigManager = HSSConfigManager.shared
    @ObservedObject var kubernetesManager = KubernetesClusterManager.shared
    @ObservedObject var cloudAccountManager = CloudAccountManager.shared
    @ObservedObject var wifiAPAccountManager = WiFiAPAccountManager.shared
    @Setting(Settings.Multiplexer.tmuxSessionName) private var tmuxSessionName
    @Setting(Settings.Multiplexer.tmuxCustomCommand) private var tmuxCustomCommand
    @Setting(Settings.Transfer.attachmentUploadConfirm) private var attachmentUploadConfirm
    @Setting(Settings.Transfer.attachmentUploadFormat) private var attachmentUploadFormat
    @Setting(Settings.Roam.holePunch) private var roamHolePunch
    @State private var showClearHistoryAlert = false

    private var uploadSettingsSummary: String {
        attachmentUploadConfirm ? String(localized: "Ask", comment: "Uploads setting summary: prompt each time") : attachmentUploadFormat.displayName
    }

    private var multiplexerSettingsSummary: String {
        if !tmuxCustomCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Custom"
        }
        let name = tmuxSessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "main" : name
    }

    var body: some View {
        List {
            keysSection
            sessionsSection
            sharingSection
            accountsSection
            historySection
        }
        .themedList()
        .navigationTitle("Connections")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Clear Connection History", isPresented: $showClearHistoryAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                sshHistoryManager.clearHistory()
            }
        } message: {
            Text("This will remove all saved SSH connection history used for auto-completion. This action cannot be undone.")
        }
    }

    // MARK: Sections

    private var keysSection: some View {
        Section {
            NavigationLink(value: SettingsSearchDestination.sshKeys) {
                hubRow("key", Text("SSH Keys"), value: count(sshKeyManager.savedKeys.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.gpgKeys) {
                hubRow("lock.shield", Text("GPG Keys"), value: count(GPGKeyManager.shared.savedKeys.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.savedPasswords) {
                hubRow("lock", Text("Saved Passwords"), value: count(SSHPasswordManager.shared.savedPasswords.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.knownHosts) {
                hubRow("checkmark.shield", Text("Known Hosts"), value: count(KnownHostsManager.shared.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.hostCertificateAuthorities) {
                hubRow("checkmark.seal", Text("Certificate Authorities"), value: count(HostCAManager.shared.count))
            }
            .themedRow()

            #if targetEnvironment(macCatalyst) && STANDALONE
            NavigationLink(value: SettingsSearchDestination.localSSHAgent) {
                hubRow("point.3.connected.trianglepath.dotted",
                       Text(String(localized: "Local SSH Agent", comment: "Settings row: local SSH agent")),
                       value: LocalAgentPolicyStore.shared.config.enabled
                        ? String(localized: "On", comment: "Settings status: enabled")
                        : String(localized: "Off", comment: "Settings status: disabled"))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.externalSSHAgents) {
                hubRow("key.radiowaves.forward",
                       Text(String(localized: "SSH Agents", comment: "Settings row: external SSH agents")),
                       value: count(ExternalSSHAgentRegistry.shared.agents.count))
            }
            .themedRow()
            #endif
        } header: {
            Text("Keys & Trust")
        } footer: {
            Text("How you sign in to servers, and how rootshell checks that a server is the one you expect.")
        }
    }

    private var sessionsSection: some View {
        Section {
            NavigationLink(value: SettingsSearchDestination.sshShortcuts) {
                hubRow("bolt.horizontal", Text("SSH Shortcuts")) {
                    HSSConfigStatusBadge(status: hssConfigManager.status)
                }
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.sshTransport) {
                hubRow("shield.lefthalf.filled", Text("SSH Transport"), pin: .connections)
            }
            .themedRow()
            .settingGroupContextMenu(.connections)

            NavigationLink(value: SettingsSearchDestination.multiplexers) {
                hubRow("rectangle.split.2x1", Text("Multiplexers"), pin: .multiplexer, value: multiplexerSettingsSummary)
            }
            .themedRow()
            .settingGroupContextMenu(.multiplexer)

            NavigationLink(value: SettingsSearchDestination.roam) {
                hubRow("antenna.radiowaves.left.and.right", Text("Roam"), pin: .roam,
                       value: roamHolePunch
                        ? String(localized: "On", comment: "Toggle state: enabled")
                        : String(localized: "Off", comment: "Toggle state: disabled"))
            }
            .themedRow()
            .settingGroupContextMenu(.roam)

            NavigationLink(value: SettingsSearchDestination.backgroundTunnels) {
                hubRow("arrow.triangle.swap", Text("Background Tunnels")) {
                    let running = BackgroundTunnelManager.shared.runningCount
                    if running > 0 {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(.green)
                                .frame(width: 8, height: 8)
                            summary(String(localized: "\(running) Active"))
                        }
                    } else {
                        summary(String(localized: "None", comment: "Settings status: none configured"))
                    }
                }
            }
            .themedRow()
        } header: {
            Text("Sessions")
        } footer: {
            Text("How connections are made, kept alive across networks, and resumed.")
        }
    }

    private var sharingSection: some View {
        Section {
            NavigationLink(value: SettingsSearchDestination.screenSharing) {
                hubRow("display.2", Text("Screen Sharing"), pin: .screenSharing)
            }
            .themedRow()
            .settingGroupContextMenu(.screenSharing)

            NavigationLink(value: SettingsSearchDestination.browser) {
                hubRow("safari", Text("Browser"), pin: .connections)
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.uploads) {
                hubRow("arrow.up.doc", Text("Uploads"), pin: .transfer, value: uploadSettingsSummary)
            }
            .themedRow()
            .settingGroupContextMenu(.transfer)
        } header: {
            Text("Screens & Files")
        }
    }

    private var accountsSection: some View {
        Section {
            NavigationLink(value: SettingsSearchDestination.cloudProviders) {
                hubRow("cloud", Text("Cloud Providers"), value: count(cloudAccountManager.accounts.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.storageProviders) {
                hubRow("externaldrive.connected.to.line.below",
                       Text(String(localized: "Storage Providers", comment: "Settings row: S3-compatible storage accounts")),
                       value: count(StorageProviderStore.shared.providers.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.kubernetesClusters) {
                hubRow("helm", Text("Kubernetes Clusters"), value: count(kubernetesManager.clusters.count))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.wifiAPProviders) {
                hubRow("wifi.router", Text("WiFi AP Providers"), value: count(wifiAPAccountManager.accounts.count))
            }
            .themedRow()
        } header: {
            Text("Accounts")
        } footer: {
            Text("Providers whose servers, buckets, clusters, and access points you can browse and connect to.")
        }
    }

    private var historySection: some View {
        Section {
            Button(role: .destructive) {
                showClearHistoryAlert = true
            } label: {
                hubRow("trash", Text("Clear Connection History"),
                       value: sshHistoryManager.entries.isEmpty ? String(localized: "Empty") : "\(sshHistoryManager.entries.count)")
            }
            .disabled(sshHistoryManager.entries.isEmpty)
            .themedRow()
        } footer: {
            Text("Recent hosts suggested as you type a new connection.")
        }
    }

    // MARK: Rows

    private func count(_ value: Int) -> String {
        value == 0 ? String(localized: "None", comment: "Settings status: none configured") : "\(value)"
    }

    private func summary(_ text: String) -> some View {
        SettingsSummaryText(value: text)
    }

    private func hubRow(_ icon: String, _ title: Text, pin: SettingGroup? = nil, value: String) -> some View {
        SettingsHubLabel(icon: icon, title: title, pin: pin.map { SettingPinTag(group: $0) }, value: value)
    }

    private func hubRow<Trailing: View>(_ icon: String, _ title: Text, pin: SettingGroup? = nil,
                                        @ViewBuilder trailing: () -> Trailing = { EmptyView() }) -> some View {
        let content = trailing()
        return SettingsHubLabel(icon: icon, title: title, pin: pin.map { SettingPinTag(group: $0) }) { content }
    }
}

/// AI Assistant section detail
struct SettingsAISection: View {
    var body: some View {
        List {
            Section {
                #if !CHINA_BUILD
                NavigationLink(value: SettingsSearchDestination.aiConfiguration) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "gearshape")
                        Text("Configuration")
                        SettingPinTag(group: .ai)
                        Spacer()
                        if AICredentialsManager.shared.hasOpenAIProviderConfigured {
                            Text("Configured")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                        } else {
                            Text("Not Set")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                        }
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.ai)

                NavigationLink(value: SettingsSearchDestination.aiTextSize) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "textformat.size")
                        Text("Text Size")
                        SettingPinTag(Settings.AI.textSize.erased)
                        Spacer()
                        Text("\(Int(AIAgentFontManager.shared.textSize))pt")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingContextMenu(Settings.AI.textSize)

                NavigationLink(value: SettingsSearchDestination.voiceAgent) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "waveform")
                        Text("Voice Agent")
                    }
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.mcpServer) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "server.rack")
                        Text("MCP Server")
                        SettingPinTag(Settings.AI.mcpServerConfig.erased)
                        Spacer()
                        if MCPServer.shared.isRunning {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(.green)
                                    .frame(width: 8, height: 8)
                                Text("Running")
                                    .foregroundColor(.secondary)
                                    .font(.subheadline)
                            }
                        } else {
                            Text("Stopped")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                        }
                    }
                }
                .themedRow()
                .settingContextMenu(Settings.AI.mcpServerConfig)
                #endif
            } footer: {
                Text("AI providers and tool integration for external AI assistants")
                    .font(.caption)
            }
        }
        .themedList()
        .navigationTitle("AI Assistant")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// General section detail: privacy & data, notifications, sounds and updates.
struct SettingsGeneralSection: View {
    var body: some View {
        List {
            SettingsPrivacyContent()
            SettingsNotificationsContent()
        }
        .themedList()
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Privacy & Data sections of General.
struct SettingsPrivacyContent: View {
    @ObservedObject var notificationManager = NotificationManager.shared
    var clipboardManager = ClipboardHistoryManager.shared
    var redactionManager = RedactionManager.shared
    @State private var configOverlay = ConfigOverlayManager.shared

    private var configFileSummary: String {
        switch configOverlay.status {
        case .notFound: String(localized: "Not set up", comment: "Config file row summary")
        case .active(let count): String(localized: "\(count) settings", comment: "Config file row summary")
        case .error: String(localized: "Error", comment: "Config file row summary")
        }
    }
#if !targetEnvironment(macCatalyst)
    @ObservedObject var locationManager = LocationDiaryManager.shared
    #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
    var liveActivityManager = LiveActivityManager.shared
    #endif
#endif

    var body: some View {
        Group {
            Section {
                NavigationLink(value: SettingsSearchDestination.iCloudSync) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "arrow.triangle.2.circlepath.icloud")
                        Text("iCloud Sync")
                        Spacer()
                        if CloudKitSyncManager.shared.isSyncEnabled {
                            Text("On")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                        } else {
                            Text("Off")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                        }
                    }
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.backupRestore) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "archivebox")
                        Text("Backup & Restore")
                    }
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.configFile) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "doc.text")
                        Text("Config File")
                        Spacer()
                        Text(configFileSummary)
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.ghosttyConfigImport) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "square.and.arrow.down.on.square")
                        Text("Import from Ghostty Config")
                    }
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.openSSHImport) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "key.horizontal")
                        Text("Import from OpenSSH")
                    }
                }
                .themedRow()

#if !targetEnvironment(macCatalyst)
                SettingToggle(
                    Settings.Privacy.locationDiaryAutoMode,
                    isOn: Binding(
                        get: { locationManager.mode != .off },
                        set: { newValue in
                            if newValue {
                                locationManager.mode = .autoForRemote
                            } else {
                                locationManager.mode = .off
                            }
                        }
                    ),
                    title: "Location Diary Mode",
                    icon: "mappin.and.ellipse"
                )
                .themedRow()

                if locationManager.mode != .off {
                    Picker(selection: Binding(
                        get: { locationManager.mode },
                        set: { locationManager.mode = $0 }
                    )) {
                        Text("Session Only").tag(LocationDiaryMode.sessionOnly)
                        Text("Auto During Active Sessions").tag(LocationDiaryMode.autoForRemote)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "list.bullet")
                            Text("Mode")
                        }
                    }
                    .themedRow()

                    if locationManager.mode == .sessionOnly {
                        Text("Stays on until you turn it off or close the app")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .themedRow()
                    } else if locationManager.isTrackingActive {
                        Text("Currently tracking • Will pause when all active sessions end")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .themedRow()
                    } else {
                        Text("Waiting for SSH, Kubernetes, Cloud Console, Screen Sharing, KVM, or long-running local tasks (Roam doesn't need this)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .themedRow()
                    }

                    NavigationLink(value: SettingsSearchDestination.locationDiary) {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "book")
                            Text("View Diary")
                            Spacer()
                            if locationManager.isEnabled {
                                Text("\(locationManager.entries.count) entries")
                                    .foregroundColor(.secondary)
                                    .font(.caption)
                            }
                        }
                    }
                    .themedRow()
                }

    #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
                NavigationLink(value: SettingsSearchDestination.liveActivity) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "record.circle")
                        Text("Live Activity")
                        SettingPinTag(group: .liveActivity)
                        Spacer()
                        Text(liveActivityManager.isEnabled ? "On" : "Off")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.liveActivity)
    #endif
#endif

                NavigationLink(value: SettingsSearchDestination.clipboardManager) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "list.clipboard")
                        Text("Clipboard Manager")
                        SettingPinTag(group: .clipboard)
                        Spacer()
                        Text(clipboardManager.isEnabled ? "On" : "Off")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.clipboard)

                NavigationLink(value: SettingsSearchDestination.autoRedact) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "eye.slash")
                        Text("Auto-Redact")
                        SettingPinTag(group: .privacy)
                        Spacer()
                        Text(redactionManager.isEnabled ? "On" : "Off")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.privacy)
            } header: {
                Text("Privacy & Data")
            } footer: {
#if targetEnvironment(macCatalyst)
                Text("Data synchronization settings")
                    .font(.caption)
#else
                Text("Data synchronization and location tracking")
                    .font(.caption)
#endif
            }
        }
    }
}

/// Notifications, Sounds and Updates sections of General.
struct SettingsNotificationsContent: View {
    @ObservedObject var notificationManager = NotificationManager.shared
    @ObservedObject var soundManager = SoundManager.shared
    private let pushManager = PushRegistrationManager.shared
    @Setting(Settings.CodingAgents.detectionEnabled) private var agentDetectionEnabled
    @Setting(Settings.Notifications.agentPolicy) private var agentNotificationPolicy
    @Setting(Settings.Notifications.taskDetection) private var taskDetectionEnabled
    @Setting(Settings.Notifications.taskPolicy) private var taskNotificationPolicy
#if STANDALONE && targetEnvironment(macCatalyst)
    @ObservedObject var updateManager = UpdateManager.shared
#endif

    var body: some View {
        Group {
            Section {
                SettingToggle(
                    Settings.Notifications.terminalNotifications,
                    isOn: Binding(
                        get: { notificationManager.terminalNotificationsEnabled },
                        set: { newValue in
                            Task {
                                if newValue {
                                    let granted = await notificationManager.requestPermissions()
                                    notificationManager.terminalNotificationsEnabled = granted
                                } else {
                                    notificationManager.terminalNotificationsEnabled = false
                                }
                            }
                        }
                    ),
                    title: "Terminal Notifications",
                    icon: "bell"
                )
                .themedRow()

                Text("Show notifications for terminal events (OSC 9/777) when the terminal is not focused")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .themedRow()

#if !targetEnvironment(macCatalyst)
                SettingToggle(
                    Settings.Notifications.sshReminders,
                    isOn: Binding(
                        get: { notificationManager.isEnabled },
                        set: { newValue in
                            Task {
                                if newValue {
                                    let granted = await notificationManager.requestPermissions()
                                    if granted {
                                        notificationManager.isEnabled = true
                                    } else {
                                        notificationManager.isEnabled = false
                                    }
                                } else {
                                    notificationManager.isEnabled = false
                                }
                            }
                        }
                    ),
                    title: "SSH Session Reminders",
                    icon: "bell.badge"
                )
                .themedRow()

                Text("Reminds you to return to the app or enable Location Diary after 60 seconds in the background with active SSH sessions")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .themedRow()
#endif

                NavigationLink(value: SettingsSearchDestination.pushNotifications) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "lock.shield")
                        Text("Push Notifications")
                        SettingPinTag(group: .notifications)
                        Spacer()
                        Text(pushManager.isEnabled ? "On" : "Off")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .themedRow()
                .settingGroupContextMenu(.notifications)

                // Same @AppStorage key as the Coding Agents screen, so both
                // entry points always show the same policy.
                NavigationLink {
                    AgentNotificationPolicyPickerView()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "bell.and.waves.left.and.right")
                        Text("Agent Notifications")
                        SettingPinTag(Settings.Notifications.agentPolicy.erased)
                        Spacer()
                        Text(agentNotificationPolicy.displayName)
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .disabled(!agentDetectionEnabled)
                .themedRow()
                .settingContextMenu(Settings.Notifications.agentPolicy)

                if !agentDetectionEnabled {
                    Text("Turn on Detect Coding Agents in Terminal settings to enable agent notifications.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .themedRow()
                }

                // Same @AppStorage key as the Command Detection screen, so
                // both entry points always show the same policy.
                NavigationLink {
                    TaskNotificationPolicyPickerView()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "clock.badge.checkmark")
                        Text("Command Notifications")
                        SettingPinTag(Settings.Notifications.taskPolicy.erased)
                        Spacer()
                        Text(taskNotificationPolicy.displayName)
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    }
                }
                .disabled(!taskDetectionEnabled)
                .themedRow()
                .settingContextMenu(Settings.Notifications.taskPolicy)

                if !taskDetectionEnabled {
                    Text("Turn on Detect Long-Running Commands in Terminal settings to enable command notifications.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .themedRow()
                }
            } header: {
                SettingGroupHeader("Notifications", group: .notifications)
            }

            Section {
                Picker(selection: $soundManager.bellPreset) {
                    ForEach(BellSoundPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "speaker.wave.2")
                        Text("Bell Sound")
                    }
                    .settingRow(Settings.Sounds.bellPreset)
                }
                .onChange(of: soundManager.bellPreset) { _, newValue in
                    soundManager.previewBellSound(newValue)
                }
                .themedRow()

                if soundManager.bellPreset.filename != nil {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "speaker.wave.3")
                        Text("Volume")
                            .settingRow(Settings.Sounds.bellVolume)
                        Slider(value: $soundManager.bellVolume, in: 0...1)
                    }
                    .themedRow()
                }

                Text("Sound played when a terminal bell (\\a) is triggered. \"Haptic Only\" preserves the default vibration-only behavior.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .themedRow()

                if notificationManager.terminalNotificationsEnabled {
                    Picker(selection: $soundManager.notificationPreset) {
                        ForEach(NotificationSoundPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "music.note")
                            Text("Notification Sound")
                        }
                        .settingRow(Settings.Sounds.notificationPreset)
                    }
                    .onChange(of: soundManager.notificationPreset) { _, newValue in
                        soundManager.previewNotificationSound(newValue)
                    }
                    .themedRow()

                    Text("Sound used for OS notifications such as terminal events and SSH session reminders.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .themedRow()
                }
            } header: {
                SettingGroupHeader("Sounds", group: .sounds)
            }

            // Updates section (Standalone Mac Catalyst only)
            #if STANDALONE && targetEnvironment(macCatalyst)
            Section {
                Toggle(isOn: Binding(
                    get: { UpdateManager.shared.automaticallyChecksForUpdates },
                    set: { UpdateManager.shared.setAutomaticallyChecksForUpdates($0) }
                )) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "arrow.down.circle")
                        Text("Automatically Check for Updates")
                    }
                }
                .themedRow()

                if UpdateManager.shared.automaticallyChecksForUpdates {
                    Picker(selection: Binding(
                        get: { UpdateManager.shared.updateCheckInterval },
                        set: { UpdateManager.shared.setUpdateCheckInterval($0) }
                    )) {
                        ForEach(UpdateManager.UpdateCheckInterval.allCases) { interval in
                            Text(interval.displayName).tag(interval)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "calendar.badge.clock")
                            Text("Check Interval")
                        }
                    }
                    .themedRow()
                }

                Button {
                    UpdateManager.shared.checkForUpdates()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "arrow.clockwise.circle")
                        Text("Check for Updates Now")
                    }
                }
                .disabled(!UpdateManager.shared.canCheckForUpdates)
                .themedRow()
            } header: {
                Text("Updates")
            }
            #endif
        }
    }
}

/// Open source notice shown as the About section footer.
struct SettingsOpenSourceFooter: View {
    private static let repositoryURL = URL(string: "https://github.com/kitknox/rootshell")!

    var body: some View {
        VStack(spacing: 6) {
            Link(destination: Self.repositoryURL) {
                HStack(spacing: 6) {
                    Image("GitHubMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                    Text(verbatim: "kitknox/rootshell")
                        .fontWeight(.medium)
                }
                .font(.footnote)
            }

            Text("Open source under the MIT License")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .padding(.top, 12)
    }
}

/// About section detail
struct SettingsAboutSection: View {
    @Setting(Settings.System.screenshotMode) private var screenshotMode
    var externalShowDebugSettings: Binding<Bool>? = nil
    @State private var _showDebugSettings = false

    private var showDebugSettings: Binding<Bool> {
        externalShowDebugSettings ?? $_showDebugSettings
    }

    var body: some View {
        List {
            Section {
                SettingsBrandBlock(onLongPress: { showDebugSettings.wrappedValue = true })
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, SettingsPlatform.isCatalyst ? 24 : 8)
                    .themedRow()

                if !screenshotMode {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "info.circle")
                        Text("Version")
                        Spacer()
                        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
                        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(version) (\(build))")
                            Text(BuildInfo.date)
                        }
                        .foregroundColor(.secondary)
                        .font(.subheadline)
                        .textSelection(.enabled)
                    }
                    .themedRow()
                }

                SettingsReviewLink()

                NavigationLink(value: SettingsSearchDestination.acknowledgements) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "doc.text")
                        Text("Acknowledgements")
                    }
                }
                .themedRow()
            } footer: {
                SettingsOpenSourceFooter()
            }
        }
        .themedList()
        // On the List, not in it: destinations registered inside lazy list
        // content aren't reliably picked up, and the debug screen is pushed by
        // the tap-count gesture above rather than by a visible row.
        .navigationDestination(isPresented: showDebugSettings) {
            DebugSettingsView()
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
