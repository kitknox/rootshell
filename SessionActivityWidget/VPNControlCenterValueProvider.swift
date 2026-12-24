//
//  VPNControlCenterValueProvider.swift
//  SessionActivityWidget
//
//  Value provider for the Control Center VPN toggle.
//

import WidgetKit

struct VPNControlCenterValueProvider: AppIntentControlValueProvider {
    func previewValue(configuration: VPNControlCenterConfigurationIntent) -> VPNWidgetStatus {
        VPNWidgetStatus(
            profileID: configuration.profile?.id,
            name: configuration.profile?.name ?? String(localized: "VPN", comment: "VPN widget title when there is no profile"),
            phase: .off
        )
    }

    func currentValue(configuration: VPNControlCenterConfigurationIntent) async throws -> VPNWidgetStatus {
        VPNWidgetStatus.load(profileID: configuration.profile?.id)
    }
}
