//
//  VPNControlCenterIntents.swift
//  SessionActivityWidget
//
//  The Control Center toggle's configuration.
//

import AppIntents

/// Lets the user pick which VPN profile or Tailscale the Control Center toggle controls.
struct VPNControlCenterConfigurationIntent: ControlConfigurationIntent {
    static var title: LocalizedStringResource = "Select VPN Profile"
    static var description: IntentDescription = "Choose which VPN profile or Tailscale to toggle from Control Center."

    @Parameter(title: "VPN Profile")
    var profile: VPNWidgetProfileEntity?
}
