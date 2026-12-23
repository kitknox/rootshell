//
//  SettingsNavigation.swift
//  rootshell
//
//  Section rows, screens and routing shared by every Settings presentation:
//  the iPhone sheet, the iPad side panel and the Mac window.
//

import SwiftUI

/// A section's row: icon, title and, for VPN, its live state.
struct SettingsSectionRow: View {
    let section: SettingsSection

    #if !CHINA_BUILD
    /// "Active" while a VPN or in-app Tailscale runs; "On" while in-app
    /// Tailscale waits to start on demand.
    private var vpnRowState: String {
        if VPNManager.shared.status.isActive || TailnetInAppEngine.shared.isStarted {
            return String(localized: "Active", comment: "Settings VPN row: a VPN or Tailscale is running")
        }
        let mode = TailnetModeSettings.load()
        if mode.effectiveMode == .rootshellOnly, mode.inAppEnabled {
            return String(localized: "On", comment: "Settings VPN row: in-app Tailscale waits to start")
        }
        return String(localized: "Off", comment: "Settings VPN row: nothing running")
    }
    #endif

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: section.icon)
            Text(section.title)
            #if !CHINA_BUILD
            if section == .vpn {
                Spacer()
                Text(vpnRowState)
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }
            #endif
        }
    }
}

/// The animated app icon over the app's name. A tap opens the website
/// unless the caller has somewhere better to go; a long press asks for the
/// debug screen.
struct SettingsBrandBlock: View {
    var onTap: (() -> Void)? = nil
    let onLongPress: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            AnimatedAboutIcon(
                onTap: {
                    if let onTap {
                        onTap()
                    } else if let url = URL(string: "https://www.rootshell.com") {
                        UIApplication.shared.open(url)
                    }
                },
                onLongPress: onLongPress
            )

            Text("Rootshell")
                .font(.headline)

            Text("Written by Kit Knox")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }
}

/// A section's root screen.
struct SettingsSectionDetail: View {
    let section: SettingsSection
    /// Shared with the home list where both can push the debug screen.
    var showDebugSettings: Binding<Bool>? = nil

    var body: some View {
        switch section {
        case .appearance:
            SettingsAppearanceSection()
        case .terminal:
            SettingsTerminalSection()
        case .connections:
            SettingsConnectionsSection()
        case .aiAssistant:
            SettingsAISection()
        case .general:
            SettingsGeneralSection()
        case .vpn:
            #if !CHINA_BUILD
            VPNSettingsView()
            #else
            EmptyView()
            #endif
        case .about:
            SettingsAboutSection(externalShowDebugSettings: showDebugSettings)
        }
    }
}

extension View {
    /// Registers every value-pushed Settings screen on the enclosing stack.
    func settingsNavigationDestinations(showDebugSettings: Binding<Bool>? = nil) -> some View {
        navigationDestination(for: SettingsSection.self) { section in
            SettingsSectionDetail(section: section, showDebugSettings: showDebugSettings)
                .settingsCloseItem()
        }
        .navigationDestination(for: SettingsDestination.self) { destination in
            let route = destination.route
            Group {
                if let leaf = route.leaf {
                    settingsSearchDestinationView(for: leaf)
                } else {
                    SettingsSectionDetail(section: route.section)
                }
            }
            .settingsCloseItem()
        }
        .navigationDestination(for: SettingsSearchDestination.self) { destination in
            settingsSearchDestinationView(for: destination)
                .settingsCloseItem()
        }
    }
}

/// Where a Settings link lands: a section, and optionally a screen inside it.
struct SettingsRoute: Equatable {
    var section: SettingsSection
    var leaf: SettingsSearchDestination?
}

extension SettingsDestination {
    var route: SettingsRoute {
        switch self {
        case .vpn: SettingsRoute(section: .vpn)
        case .touchKeyboard: SettingsRoute(section: .terminal, leaf: .touchKeyboard)
        #if STANDALONE && targetEnvironment(macCatalyst)
        case .softwareUpdates: SettingsRoute(section: .general, leaf: .softwareUpdates)
        #endif
        }
    }
}

extension SettingsSearchEntry {
    var route: SettingsRoute {
        switch action {
        case .section(let section): SettingsRoute(section: section)
        case .destination(let destination): SettingsRoute(section: destination.section, leaf: destination)
        }
    }
}

extension NavigationPath {
    /// Pushes a programmatic destination onto a stack rooted at the home list.
    mutating func push(_ destination: SettingsDestination) {
        let route = destination.route
        append(route.section)
        if let leaf = route.leaf { append(leaf) }
    }

    /// Pushes a search result onto a stack rooted at the home list.
    mutating func push(_ entry: SettingsSearchEntry) {
        switch entry.action {
        case .section(let section): append(section)
        case .destination(let destination): append(destination)
        }
    }
}
