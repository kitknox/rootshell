import SwiftUI

struct MultiplexerSettingsView: View {
    @Setting(Settings.Multiplexer.sessionDiscoverySortOrder) private var sortOrder

    var body: some View {
        List {
            Section {
                ForEach(MultiplexerSettingsPage.all) { page in
                    MultiplexerPageRow(page: page)
                }
            }

            Section {
                SettingDescribedToggle(
                    Settings.Multiplexer.remoteSessionDiscovery,
                    title: "SSH Connections",
                    description: "Look for sessions after connecting.",
                    icon: "network"
                )
                .themedRow()

                #if targetEnvironment(macCatalyst)
                SettingDescribedToggle(
                    Settings.Multiplexer.localSessionDiscovery,
                    title: "Local Shells",
                    description: "Look for sessions when a local shell tab opens.",
                    icon: "desktopcomputer"
                )
                .themedRow()
                #endif

                Picker(selection: $sortOrder) {
                    ForEach(SessionDiscoverySortOrder.allCases, id: \.rawValue) { order in
                        Text(order.displayName).tag(order)
                    }
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "arrow.up.arrow.down")
                        Text("Sort Order")
                    }
                    .settingRow(Settings.Multiplexer.sessionDiscoverySortOrder)
                }
                .themedRow()
            } header: {
                Text("Automatic Discovery")
            } footer: {
                Text("Skipped when a connection starts a multiplexer or runs a command.")
            }

            Section {
                NewTabActionSettingsRow(title: "New Tab")
                MultiplexerTabCloseActionSettingsRow(title: "Close Tab")

                SettingDescribedToggle(
                    Settings.Multiplexer.tabExposeMultiplexer,
                    title: "Show in Tab Exposé",
                    description: "Open Tab Exposé on the attached session's own tabs.",
                    icon: "rectangle.grid.2x2"
                )
                .themedRow()

                SettingDescribedToggle(
                    Settings.Multiplexer.detachBanner,
                    title: "Detach Banner",
                    description: "Offer to reconnect after you detach.",
                    icon: "eject.circle"
                )
                .themedRow()
            } header: {
                Text("Tabs")
            }

            Section {
                NavigationLink {
                    TmuxGuideView()
                        .settingsCloseItem()
                } label: {
                    SettingsHubLabel(icon: "questionmark.circle", title: Text("Multiplexer Tips"))
                }
                .themedRow()
            }
        }
        .themedList()
        .navigationTitle("Multiplexers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.multiplexer]) }
    }
}

/// Opens a multiplexer's page; says so only when its discovery is off.
private struct MultiplexerPageRow: View {
    let page: MultiplexerSettingsPage
    @Setting private var isDiscovered: Bool

    init(page: MultiplexerSettingsPage) {
        self.page = page
        _isDiscovered = Setting(page.discovery)
    }

    var body: some View {
        NavigationLink(value: page.destination) {
            SettingsHubLabel(
                icon: page.destination.systemImage,
                title: Text(verbatim: page.destination.title),
                value: isDiscovered ? "" : String(localized: "Discovery Off", comment: "Multiplexer row: its sessions are not discovered")
            )
        }
        .themedRow()
    }
}

/// Pushed list for choosing the tmux -CC / herdr tab-close action.
/// (id=tmux-tab-close-action)
struct MultiplexerTabCloseActionPickerView: View {
    @Setting(Settings.Multiplexer.tabCloseAction) private var tabCloseAction

    var body: some View {
        List {
            Section {
                ForEach(MultiplexerTabCloseAction.allCases, id: \.rawValue) { action in
                    SettingsOptionRow(icon: action.iconName, title: action.displayName, detail: action.detail,
                                      isSelected: tabCloseAction == action) {
                        tabCloseAction = action
                    }
                }
            } footer: {
                Text("Controls what ⌘W on a tab's last pane, the tab's ✕, or Close Tab does on a tmux -CC or herdr control-mode tab.")
            }
        }
        .themedList()
        .navigationTitle("Close Tab Action")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.multiplexer]) }
    }
}

/// Global New Tab behavior, shared by Terminal and Multiplexer settings.
struct NewTabActionPickerView: View {
    @Setting(Settings.Tabs.newTabAction) private var newTabAction

    var body: some View {
        List {
            Section {
                ForEach(NewTabAction.allCases, id: \.rawValue) { action in
                    SettingsOptionRow(icon: action.iconName, title: action.displayName, detail: action.detail,
                                      isSelected: newTabAction == action) {
                        newTabAction = action
                    }
                }
            } footer: {
                Text("Controls the New Tab command (⌘T by default, or your custom shortcut) in every session. The tab-bar + always opens Connections.")
            }
        }
        .themedList()
        .navigationTitle("New Tab Action")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.tabs]) }
    }
}

/// Both settings locations edit the same registered preference.
struct NewTabActionSettingsRow: View {
    var title: LocalizedStringKey = "New Tab Action"
    @Setting(Settings.Tabs.newTabAction) private var action

    var body: some View {
        NavigationLink(value: SettingsSearchDestination.newTabAction) {
            SettingsHubLabel(icon: "plus.rectangle.on.rectangle", title: Text(title),
                             pin: SettingPinTag(Settings.Tabs.newTabAction.erased), value: action.displayName)
        }
        .themedRow()
        .settingContextMenu(Settings.Tabs.newTabAction)
    }
}

/// Shared by the Terminal › Tabs and Multiplexers settings screens.
struct MultiplexerTabCloseActionSettingsRow: View {
    var title: LocalizedStringKey = "Multiplexer Close Tab Action"
    @Setting(Settings.Multiplexer.tabCloseAction) private var action

    var body: some View {
        NavigationLink(value: SettingsSearchDestination.multiplexerTabCloseAction) {
            SettingsHubLabel(icon: "xmark.rectangle", title: Text(title),
                             pin: SettingPinTag(Settings.Multiplexer.tabCloseAction.erased), value: action.displayName)
        }
        .themedRow()
        .settingContextMenu(Settings.Multiplexer.tabCloseAction)
    }
}
