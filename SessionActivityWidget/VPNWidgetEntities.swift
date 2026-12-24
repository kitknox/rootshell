//
//  VPNWidgetEntities.swift
//  SessionActivityWidget
//
//  Widget-specific AppEntity and EntityQuery for VPN profiles.
//  Reads profile data from the shared app-group mirror so the widget
//  extension can operate without the main app.
//

import AppIntents

/// Widget-specific entity representing a VPN-capable profile or Tailscale.
/// Distinct from the main app's VPNProfileEntity to avoid pulling in main app dependencies.
struct VPNWidgetProfileEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(
            name: "VPN Profile",
            numericFormat: "\(placeholder: .int) VPN profiles"
        )
    }

    static var defaultQuery = VPNWidgetProfileEntityQuery()

    var id: UUID
    var name: String
    var host: String
    var username: String
    var subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(subtitle)",
            image: .init(systemName: "network.badge.shield.half.filled")
        )
    }
}

/// Reads VPN profiles, including Tailscale, from the shared app group.
struct VPNWidgetProfileEntityQuery: EntityQuery, EntityStringQuery {
    /// Resolves whatever a placed widget was set to, startable right now or
    /// not: a Tailscale mode change or a removed password must not unset it.
    /// Nor may a missing profile: without an entity the widget would look
    /// unconfigured and follow some other VPN.
    func entities(for identifiers: [UUID]) async -> [VPNWidgetProfileEntity] {
        identifiers.map { id in
            VPNSharedProfileStore.profile(id: id).map(VPNWidgetProfileEntity.init) ?? VPNWidgetProfileEntity(
                id: id,
                name: String(localized: "Unavailable", comment: "VPN widget picker: the chosen profile no longer exists"),
                host: "",
                username: "",
                subtitle: ""
            )
        }
    }

    func entities(matching string: String) async -> [VPNWidgetProfileEntity] {
        VPNSharedProfileStore.widgetProfiles().filter {
            $0.name.localizedCaseInsensitiveContains(string) ||
            $0.host.localizedCaseInsensitiveContains(string) ||
            $0.username.localizedCaseInsensitiveContains(string)
        }
        .map(VPNWidgetProfileEntity.init)
    }

    func suggestedEntities() async -> [VPNWidgetProfileEntity] {
        VPNSharedProfileStore.widgetProfiles().map(VPNWidgetProfileEntity.init)
    }
}

extension VPNWidgetProfileEntity {
    init(_ profile: VPNSharedProfileSnapshot) {
        let runsInApp = profile.transportType == .tailscale
            && TailnetModeSettings.load().effectiveMode == .rootshellOnly
        self.init(
            id: profile.id,
            name: profile.name,
            host: profile.host,
            username: profile.username,
            subtitle: runsInApp
                ? String(localized: "rootshell Only", comment: "Tailscale mode in the VPN widget picker: runs inside the app")
                : profile.pickerSubtitle
        )
    }
}
