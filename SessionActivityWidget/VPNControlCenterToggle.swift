//
//  VPNControlCenterToggle.swift
//  SessionActivityWidget
//
//  Control Center toggle for connecting/disconnecting VPN.
//  Appears in Control Center, Lock Screen, and Action Button.
//

import SwiftUI
import WidgetKit

struct VPNControlCenterToggle: ControlWidget {
    static let kind = "VPNControlCenterToggle"

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(
            kind: Self.kind,
            provider: VPNControlCenterValueProvider()
        ) { status in
            ControlWidgetToggle(
                status.name,
                isOn: status.controlIsOn,
                action: ToggleVPNIntent(profileID: status.profileID?.uuidString ?? "")
            ) { isOn in
                VPNControlCenterLabel(status: status, isOn: isOn)
            }
            // A toggle can't open the app, which these states need.
            .disabled(status.control == .openApp)
            .tint(.green)
        }
        .displayName("VPN Toggle")
        .description("Connect or disconnect your VPN or Tailscale.")
        .promptsForUserConfiguration()
    }
}

private struct VPNControlCenterLabel: View {
    let status: VPNWidgetStatus
    /// Ahead of `status` between a tap and the outcome.
    let isOn: Bool

    var body: some View {
        if isOn == status.controlIsOn {
            Label { Text(status.title) } icon: { Image(systemName: status.symbol) }
                .controlWidgetActionHint(hint)
        } else {
            Label(
                isOn ? "Connecting…" : "Disconnecting…",
                systemImage: isOn ? "lock.shield.fill" : "shield.slash"
            )
            .controlWidgetActionHint(hint)
        }
    }

    private var hint: LocalizedStringKey { isOn ? "Disconnect VPN" : "Connect VPN" }
}

extension VPNWidgetStatus {
    var controlIsOn: Bool { control == .toggle(isOn: true) }

    var symbol: String {
        switch phase {
        case .connected, .connecting, .reconnecting, .inAppOn: "lock.shield.fill"
        case .signIn, .approval: "person.crop.circle.badge.exclamationmark"
        case .failed, .needsApp: "exclamationmark.shield.fill"
        case .off, .disconnecting, .notSetUp, .unavailable, .inAppOff: "shield.slash"
        }
    }
}
