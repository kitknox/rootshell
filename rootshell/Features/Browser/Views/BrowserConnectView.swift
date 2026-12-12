//
//  BrowserConnectView.swift
//  rootshell
//
//  The connection panel's Browser chip: an address, a route, private or
//  not, and where the page opens. Can save the choice as a profile.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

extension Notification.Name {
    /// The connect panel opened a page; userInfo: `BrowserPlacementRequest.userInfoKey`.
    static let openBrowserFromConnections = Notification.Name("com.rootshell.openBrowserFromConnections")
}

private struct BrowserPanePlacementKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether the current tab takes split and floating pages; a tab a
    /// multiplexer lays out doesn't.
    var browserPanePlacementAvailable: Bool {
        get { self[BrowserPanePlacementKey.self] }
        set { self[BrowserPanePlacementKey.self] = newValue }
    }
}

struct BrowserConnectView: View {
    /// Changes when the panel's top-bar Open is pressed.
    var openRequest = 0
    var onOpen: (BrowserSessionConfig, BrowserPlacement) -> Void

    private enum OpenIn: String, CaseIterable, Identifiable {
        case tab, splitRight, splitDown, floating
        var id: String { rawValue }

        /// Short, so four segments fit a phone's outer display.
        var title: String {
            switch self {
            case .tab: return String(localized: "New Tab", comment: "Browser open-in choice")
            case .splitRight: return String(localized: "Right", comment: "Browser open-in choice: split to the right")
            case .splitDown: return String(localized: "Down", comment: "Browser open-in choice: split below")
            case .floating: return String(localized: "Floating", comment: "Browser open-in choice: floating pane")
            }
        }

        var placement: BrowserPlacement {
            switch self {
            case .tab: return .tab
            case .splitRight: return .split(.right)
            case .splitDown: return .split(.down)
            case .floating: return .floating
            }
        }
    }

    @State private var address = ""
    @State private var route = BrowserSettingsView.savedDefaultRoute()
    @State private var isPrivate = false
    @State private var openIn: OpenIn = .tab
    @State private var profileName = ""
    @State private var showsSave = false
    @FocusState private var addressFocused: Bool
    @Environment(\.sheetThemeColors) private var sheetColors
    @Environment(\.browserPanePlacementAvailable) private var panePlacementAvailable

    var body: some View {
        Form {
            // At the top, as the other connection types place it, and clear of the keyboard.
            Section {
                Picker(String(localized: "Open In", comment: "Browser connect setting"), selection: $openIn) {
                    ForEach(panePlacementAvailable ? OpenIn.allCases : [.tab]) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                if !panePlacementAvailable {
                    Text(String(localized: "This tab's panes come from its multiplexer, so the page opens in a new tab.",
                                comment: "Browser connect footer"))
                }
            }
            Section {
                Group {
                    TextField(String(localized: "Search or enter address", comment: "Browser connect address placeholder"),
                              text: $address)
                        .keyboardType(.webSearch)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($addressFocused)
                        .submitLabel(.go)
                        .onSubmit(open)
                }
                .themedRow()
                if addressFocused, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    BrowserSuggestions(draft: address, inline: true, onSelect: openPage)
                }
            } header: {
                Text(String(localized: "Page", comment: "Browser connect section"))
            } footer: {
                if address.isEmpty {
                    Text(String(localized: "Leave empty to start on a blank page.", comment: "Browser connect footer"))
                }
            }
            Section {
                Group {
                    NavigationLink {
                        Form { BrowserRoutePicker(route: $route) }
                            .themedList()
                            .navigationTitle(String(localized: "Route", comment: "Browser route popover title"))
                    } label: {
                        HStack {
                            Text(String(localized: "Route", comment: "Browser route popover title"))
                            Spacer()
                            Image(systemName: route.iconName).foregroundStyle(.secondary)
                            Text(BrowserSession.label(for: route)).foregroundStyle(.secondary)
                        }
                    }
                    Toggle(String(localized: "Private", comment: "Browser setting"), isOn: $isPrivate)
                }
                .themedRow()
            } footer: {
                if isPrivate {
                    Text(String(localized: "Private pages keep no cookies, history or open pages.", comment: "Browser profile footer"))
                }
            }
            Section {
                Group {
                    Button {
                        profileName = BrowserAddressInput.url(from: address)?.host() ?? ""
                        showsSave = true
                    } label: {
                        HStack {
                            Image(systemName: "star").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "Save as Profile…", comment: "Browser connect button"))
                                    .foregroundStyle(sheetColors?.accentColor ?? .accentColor)
                                Text(String(localized: "Reuse this page and route on every device.", comment: "Browser connect button detail"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    // A route through one open terminal means nothing once it closes or syncs.
                    .disabled(!route.isPersistable)
                }
                .themedRow()
            } footer: {
                if !route.isPersistable {
                    Text(String(localized: "A route through an open terminal can't be saved in a profile.", comment: "Browser connect footer"))
                }
            }
        }
        .alert(String(localized: "Save Browser Profile", comment: "Browser alert title"), isPresented: $showsSave) {
            TextField(String(localized: "Name", comment: "Profile name field"), text: $profileName)
            Button(String(localized: "Cancel", comment: "Button"), role: .cancel) {}
            Button(String(localized: "Save", comment: "Button"), action: saveProfile)
        }
        .themedList()
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .onAppear { addressFocused = true }
        .onChange(of: openRequest) { _, _ in open() }
    }

    private func open() {
        let template = SettingsStore.shared.value(Settings.Browser.searchTemplate)
        openPage(BrowserAddressInput.url(from: address, searchTemplate: template))
    }

    private func openPage(_ url: URL?) {
        addressFocused = false
        let config = BrowserSessionConfig(sessionKey: isPrivate ? .ephemeral(UUID()) : .standard,
                                          route: route, url: url)
        onOpen(config, panePlacementAvailable ? openIn.placement : .tab)
    }

    private func saveProfile() {
        guard route.isPersistable else { return }
        let name = profileName.trimmingCharacters(in: .whitespaces)
        let settings = BrowserProfileConfig(homepage: address, route: route, isPrivate: isPrivate)
        _ = try? ConnectionProfileManager.shared.createProfile(
            name: name.isEmpty ? String(localized: "Browser", comment: "Connection protocol: web browser") : name,
            sshConfig: ConnectionProfile.browserPlaceholderSSHConfig(for: settings),
            connectionProtocol: .browser,
            iconName: "safari",
            extensionPayload: ProfileExtensionPayload(browserConfig: settings))
    }
}
