//
//  MultiplexerDetailSettingsView.swift
//  rootshell
//
//  One multiplexer's settings: discovery, auto-start and its own tab. Every
//  multiplexer shares this screen and differs only in its page description.
//

import SwiftUI

/// What a multiplexer offers on its settings page. Its title and icon come
/// from the search destination.
struct MultiplexerSettingsPage: Identifiable {
    struct AutoStart {
        let sessionName: SettingKey<String>
        let customCommand: SettingKey<String>
        let defaultName: String
        /// False for a name the command would ignore.
        var acceptsName: (String) -> Bool = { _ in true }
        let command: () -> String
    }

    /// Hiding the tab that carries the connection while its sessions have tabs.
    struct AutoHide {
        let key: SettingKey<Bool>
        let title: LocalizedStringKey
        let description: LocalizedStringKey
        let header: LocalizedStringKey
        var footer: LocalizedStringKey?
    }

    let destination: SettingsSearchDestination
    let discovery: SettingKey<Bool>
    var autoStart: AutoStart?
    var autoHide: AutoHide?

    var id: SettingsSearchDestination { destination }

    static let all = [rex, tmux, zellij, herdr, herdrCore, zmx]

    static let tmux = Self(
        destination: .multiplexerTmux,
        discovery: Settings.Multiplexer.tmuxSessionDiscovery,
        autoStart: AutoStart(
            sessionName: Settings.Multiplexer.tmuxSessionName,
            customCommand: Settings.Multiplexer.tmuxCustomCommand,
            defaultName: "main",
            command: { SSHConfig.tmuxExecCommand }
        ),
        autoHide: AutoHide(
            key: Settings.Multiplexer.tmuxAutoHideGatewayOnAttach,
            title: "Auto-hide Gateway",
            description: "Hide the tab running tmux -CC until you detach.",
            header: "Control Mode",
            footer: "With tmux -CC, each tmux window is its own tab."
        )
    )

    static let zellij = Self(
        destination: .multiplexerZellij,
        discovery: Settings.Multiplexer.zellijSessionDiscovery
    )

    static let herdr = Self(
        destination: .multiplexerHerdr,
        discovery: Settings.Multiplexer.herdrSessionDiscovery,
        autoStart: AutoStart(
            sessionName: Settings.Multiplexer.herdrSessionName,
            customCommand: Settings.Multiplexer.herdrCustomCommand,
            defaultName: "default",
            acceptsName: { SSHConfig.isEmbeddableHerdrSessionName($0) },
            command: { SSHConfig.herdrExecCommand }
        ),
        autoHide: AutoHide(
            key: Settings.Multiplexer.herdrAutoHideGatewayOnAttach,
            title: "Auto-hide Gateway",
            description: "Hide the shell tab you attached from until you detach.",
            header: "Control Mode",
            footer: "Shows herdr tabs and panes as native tabs and splits. Needs a herdr build with control stream support on the host."
        )
    )

    static let herdrCore = Self(
        destination: .multiplexerHerdrCore,
        discovery: Settings.Multiplexer.herdrCoreSessionDiscovery
    )

    static let zmx = Self(
        destination: .multiplexerZmx,
        discovery: Settings.Multiplexer.zmxSessionDiscovery,
        autoStart: AutoStart(
            sessionName: Settings.Multiplexer.zmxSessionName,
            customCommand: Settings.Multiplexer.zmxCustomCommand,
            defaultName: SSHConfig.zmxDefaultSessionName,
            acceptsName: { SSHConfig.isEmbeddableZmxSessionName($0) },
            command: { SSHConfig.zmxExecCommand }
        )
    )

    static let rex = Self(
        destination: .multiplexerRex,
        discovery: Settings.Multiplexer.rexSessionDiscovery,
        autoHide: AutoHide(
            key: Settings.Multiplexer.rexAutoHideServerTab,
            title: "Auto-hide Server Tab",
            description: "Hide the server's own tab while its sessions have tabs open. Select the server in the sidebar to show it.",
            header: "Tabs & Panes"
        )
    )
}

struct MultiplexerDetailSettingsView: View {
    let page: MultiplexerSettingsPage

    var body: some View {
        List {
            Section {
                SettingDescribedToggle(
                    page.discovery,
                    title: "Discover Sessions",
                    description: "Look for sessions you can rejoin.",
                    icon: "magnifyingglass"
                )
                .themedRow()
            }

            if let autoStart = page.autoStart {
                MultiplexerAutoStartSection(autoStart: autoStart)
            }

            if let autoHide = page.autoHide {
                Section {
                    SettingDescribedToggle(autoHide.key, title: autoHide.title, description: autoHide.description, icon: "eye.slash")
                        .themedRow()
                    if page.destination == .multiplexerRex {
                        RexMinimizedCornerPicker()
                    }
                } header: {
                    Text(autoHide.header)
                } footer: {
                    if let footer = autoHide.footer {
                        Text(footer)
                    }
                }
            }

            if page.destination == .multiplexerHerdrCore {
                Section {
                    SettingDescribedToggle(
                        Settings.Multiplexer.herdrCoreShowMachines,
                        title: "Show Other Machines",
                        description: "List the terminals and spaces of machines added to the core.",
                        icon: "server.rack"
                    )
                    .themedRow()
                    SettingDescribedToggle(
                        Settings.Multiplexer.herdrCoreShowBackground,
                        title: "Show Background Terminals",
                        description: "Show terminals started by another running terminal, such as agent helpers, when they have no tab in Herdr.",
                        icon: "square.stack.3d.down.right"
                    )
                    .themedRow()
                } header: {
                    Text("Terminals")
                } footer: {
                    Text("Hidden terminals don't send notifications. Open tabs always stay listed.")
                }
            }

            if page.destination == .multiplexerRex {
                Section {
                    SettingToggle(Settings.Multiplexer.rexRemoteControl, title: "Remote Control", icon: "dot.radiowaves.left.and.right")
                        .themedRow()
                } footer: {
                    Text("Lets programs on the server open links and files, manage tabs and splits, control browser panes and their routes, and open saved Screen Sharing profiles. Only turn this on for servers you trust.")
                }
            }
        }
        .themedList()
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .navigationTitle(Text(verbatim: page.destination.title))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The command a connection runs when its auto-start is on.
private struct MultiplexerAutoStartSection: View {
    let autoStart: MultiplexerSettingsPage.AutoStart
    @Setting private var sessionName: String
    @Setting private var customCommand: String

    init(autoStart: MultiplexerSettingsPage.AutoStart) {
        self.autoStart = autoStart
        _sessionName = Setting(autoStart.sessionName)
        _customCommand = Setting(autoStart.customCommand)
    }

    private var hasCustomCommand: Bool {
        !customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isNameIgnored: Bool {
        let name = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !autoStart.acceptsName(name)
    }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "tag")
                Text("Session Name")
                    .accessibilityHidden(true)
                TextField(autoStart.defaultName, text: $sessionName)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .foregroundStyle(hasCustomCommand ? .secondary : .primary)
                    .accessibilityLabel(Text("Session Name"))
            }
            .disabled(hasCustomCommand)
            .settingRow(autoStart.sessionName)
            .themedRow()

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingsIcon(systemName: "terminal")
                VStack(alignment: .leading, spacing: 6) {
                    Text("Custom Command")
                        .accessibilityHidden(true)
                    TextField("Optional", text: $customCommand, axis: .vertical)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel(Text("Custom Command"))
                }
            }
            .settingRow(autoStart.customCommand)
            .themedRow()

            DisclosureGroup {
                CopyableValueBlock(title: String(localized: "Runs on the host", comment: "Auto-start command preview title"),
                                   value: autoStart.command())
                    .themedRow()
            } label: {
                SettingsHubLabel(icon: "play.rectangle", title: Text("Effective Command"))
            }
            .themedRow()
        } header: {
            Text("Auto-Start")
        } footer: {
            if hasCustomCommand {
                Text("The custom command replaces the session name.")
            } else if isNameIgnored {
                Text("This name can't be used, so \"\(autoStart.defaultName)\" is used instead. Use only letters, numbers, '.', '_' and '-'.")
                    .themedForeground(.orange)
            } else {
                Text("Used by connections with auto-start on.")
            }
        }
    }
}

private struct RexMinimizedCornerPicker: View {
    @Setting(Settings.Multiplexer.rexMinimizedCorner) private var corner

    var body: some View {
        Picker(selection: $corner) {
            ForEach(FloatingTaskbarCorner.allCases, id: \.rawValue) { corner in
                Text(corner.displayName).tag(corner)
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "rectangle.bottomhalf.inset.filled")
                Text("Minimized Panes")
            }
            .settingRow(Settings.Multiplexer.rexMinimizedCorner)
        }
        .themedRow()
    }
}
