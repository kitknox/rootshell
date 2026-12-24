//
//  VPNWidgetIntents.swift
//  SessionActivityWidget
//
//  AppIntents for the VPN widget. Connect and Disconnect are also Shortcuts
//  actions people may have saved, so they stay alongside the toggle.
//

import AppIntents

/// Starts VPN without opening the app.
struct ConnectVPNWidgetIntent: AppIntent {
    static var title: LocalizedStringResource = "Connect VPN"
    static var description: IntentDescription = "Connects VPN using the selected profile or Tailscale."
    static var openAppWhenRun = false

    @Parameter(title: "Profile ID")
    var profileID: String

    init() {}

    init(profileID: String) {
        self.profileID = profileID
    }

    func perform() async throws -> some IntentResult {
        // This one runs in the extension, which has no Tailscale engine.
        if VPNWidgetActions.isInAppTailscale(profileID) {
            throw VPNStartController.StartError.tailnetRunsInApp
        }
        await VPNWidgetActions.connect(profileID: profileID)
        return .result()
    }
}

/// Stops VPN without opening the app.
struct DisconnectVPNWidgetIntent: AppIntent {
    static var title: LocalizedStringResource = "Disconnect VPN"
    static var description: IntentDescription = "Disconnects the active VPN."
    static var openAppWhenRun = false

    init() {}

    func perform() async throws -> some IntentResult {
        await VPNWidgetActions.disconnect()
        return .result()
    }
}

/// Lets the user pick which VPN profile the widget controls. Left empty, the
/// widget follows the last VPN used.
struct VPNProfileSelectionIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Select VPN Profile"
    static var description: IntentDescription = "Choose which VPN profile or Tailscale to control from the widget."

    @Parameter(title: "VPN Profile")
    var profile: VPNWidgetProfileEntity?
}
