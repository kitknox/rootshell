//
//  VPNToggleIntent.swift
//  rootshell
//
//  The toggle behind the VPN widget and Control Center. Built into the app and
//  the widget extension, but runs in the app, in the background: that is where
//  the VPN entitlement and the in-app Tailscale engine are.
//

#if !CHINA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)

import AppIntents

/// `LiveActivityIntent` is what moves it into the app's process before iOS 27.
struct ToggleVPNIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "Toggle VPN"
    static var description: IntentDescription = "Connects or disconnects the VPN."
    static var openAppWhenRun = false

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "VPN On")
    var value: Bool

    @Parameter(title: "Profile ID")
    var profileID: String

    init() {}

    init(profileID: String) {
        self.profileID = profileID
    }

    /// A widget `Toggle` doesn't fill in `value` the way a control does.
    init(profileID: String, value: Bool) {
        self.profileID = profileID
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        if value {
            await VPNWidgetActions.connect(profileID: profileID)
        } else {
            await VPNWidgetActions.disconnect(profileID: profileID)
        }
        return .result()
    }
}

#endif
