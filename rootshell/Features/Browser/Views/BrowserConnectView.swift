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

/// A window with no tiled panes can still hold a floating browser.
enum BrowserPaneOptions {
    case tabOnly, floating, all

    init(in tab: TabModel) {
        if tab.paneMove.isMerging || tab.splitTree.isEmpty {
            self = .tabOnly
        } else {
            self = tab.splitTree.root == nil && !tab.hasFocusedLocalPane ? .floating : .all
        }
    }

    func resolve(_ placement: BrowserPlacement) -> BrowserPlacement {
        switch placement {
        case .split where self != .all, .floating where self == .tabOnly: return .tab
        default: return placement
        }
    }
}

extension EnvironmentValues {
    @Entry var browserPaneOptions: BrowserPaneOptions = .all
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
    @Environment(\.browserPaneOptions) private var paneOptions

    var body: some View {
        Form {
            // At the top, as the other connection types place it, and clear of the keyboard.
            Section {
                Picker(String(localized: "Open In", comment: "Browser connect setting"), selection: $openIn) {
                    ForEach(OpenIn.allCases.filter { paneOptions.resolve($0.placement) == $0.placement }) {
                        Text($0.title).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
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
                    BrowserSuggestions(draft: address, isPrivate: isPrivate, onSelect: openPage)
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
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: route.iconName)
                            Text(String(localized: "Route", comment: "Browser route popover title"))
                            Spacer()
                            Text(BrowserSession.label(for: route)).foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: $isPrivate) {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "eye.slash")
                            Text(String(localized: "Private", comment: "Browser setting"))
                        }
                    }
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
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "star")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "Save as Profile…", comment: "Browser connect button"))
                                    .foregroundStyle(Color.primary)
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
        onOpen(config, paneOptions.resolve(openIn.placement))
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
