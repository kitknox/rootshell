//
//  TailnetController.swift
//  rootshell
//
//  Runs Tailscale for Settings and the `tailscale` command, whichever one is in
//  use: the VPN extension (Whole Device) or the in-app engine (rootshell Only).
//

#if !CHINA_BUILD

import Foundation

@MainActor
enum TailnetController {
    static var mode: TailnetMode { TailnetModeSettings.load().effectiveMode }

    /// The engine for the current mode is up and can answer.
    static var isActive: Bool {
        switch mode {
        case .wholeDevice:
            let vpn = VPNManager.shared
            return vpn.isVPNActive(for: VPNTailnetProfile.id) && vpn.isTunnelUp
        case .rootshellOnly:
            return TailnetInAppEngine.shared.isStarted
        }
    }

    /// Settings were changed from outside the settings screen.
    static let settingsDidChange = Notification.Name("TailnetSettingsDidChange")

    /// Turned on. In-app with Connect Automatically, that may be before the
    /// engine starts.
    static var isOn: Bool {
        switch mode {
        case .wholeDevice:
            return VPNManager.shared.isVPNActive(for: VPNTailnetProfile.id)
        case .rootshellOnly:
            let engine = TailnetInAppEngine.shared
            return engine.routingEnabled || engine.isStarted
        }
    }

    /// Fully down; a VPN still disconnecting is neither on nor stopped.
    static var isStopped: Bool {
        mode == .wholeDevice ? VPNManager.shared.isTailnetVPNStopped : !isOn
    }

    /// Names from the last status, for shell completion.
    private(set) static var exitNodeNames: [String] = []
    private(set) static var deviceNames: [String] = []

    /// `restart` reconnects a running tunnel so changed settings apply.
    static func connect(restart: Bool = false, showsLogin: Bool = true) async throws {
        switch mode {
        case .wholeDevice:
            try await VPNManager.shared.startTailnetVPN(restart: restart)
            if showsLogin { TailnetLoginCoordinator.shared.watch() }
        case .rootshellOnly:
            if restart { await TailnetInAppEngine.shared.stop() }
            try await TailnetInAppEngine.shared.turnOn(showsLogin: showsLogin)
        }
    }

    /// Turns Tailscale off, leaving any other VPN alone.
    static func disconnect() async {
        switch mode {
        case .wholeDevice: await VPNManager.shared.stopTailnetVPNAndWait()
        case .rootshellOnly: await TailnetInAppEngine.shared.turnOff()
        }
    }

    // MARK: - Exit node

    static var exitNode: TailnetExitNodeChoice {
        let settings = TailnetModeSettings.load()
        return settings.exitNode(for: settings.effectiveMode)
    }

    /// Applies an exit node to the running engine and saves it. Returns an
    /// error message, with nothing saved, on failure. `mode` is the one it was
    /// chosen for: after a switch, it must not start carrying the whole device.
    static func setExitNode(_ choice: TailnetExitNodeChoice, for mode: TailnetMode) async -> String? {
        guard mode == self.mode else { return modeChangedMessage }
        switch mode {
        case .wholeDevice:
            // One already on wins over SSH, so it can always be changed.
            let turnsOn = choice.isOn && !exitNode.isOn
            if turnsOn, VPNTailnetProfile.settings().sendsAllViaSSH {
                return String(localized: "Send Other Traffic Through SSH is on. Turn it off in Tailscale settings to use an exit node.", comment: "Tailscale exit node error")
            }
            if isOn, let error = await VPNManager.shared.setTailnetExitNode(choice) { return error }
            storeExitNode(choice, for: mode)
            // Left on with no SSH host: Settings shows it off now, so it must
            // not come back once a host is chosen and the exit node is None.
            var settings = VPNTailnetProfile.settings()
            if turnsOn, settings.sendAllViaSSH {
                settings.sendAllViaSSH = false
                VPNTailnetProfile.store(settings)
            }
        case .rootshellOnly:
            let previous = TailnetModeSettings.load().exitNode(for: mode)
            storeExitNode(choice, for: mode)
            if let error = await TailnetInAppEngine.shared.applyPrefs() {
                storeExitNode(previous, for: mode)
                TailnetInAppEngine.shared.syncRouting()
                return error
            }
        }
        NotificationCenter.default.post(name: settingsDidChange, object: nil)
        return nil
    }

    static var modeChangedMessage: String {
        String(localized: "How Tailscale connects was changed in Settings. Try again.", comment: "Tailscale exit node error: the mode was switched meanwhile")
    }

    /// Another account's tailnet won't have these nodes, and a missing exit
    /// node stops all traffic.
    static func forgetExitNodes() {
        for mode in [TailnetMode.wholeDevice, .rootshellOnly] {
            storeExitNode(TailnetExitNodeChoice(), for: mode)
        }
        TailnetInAppEngine.shared.syncRouting()
        NotificationCenter.default.post(name: settingsDidChange, object: nil)
    }

    private static func storeExitNode(_ choice: TailnetExitNodeChoice, for mode: TailnetMode) {
        var settings = TailnetModeSettings.load()
        settings.setExitNode(choice, for: mode)
        TailnetModeSettings.store(settings)
        VPNStartController.reloadWidgetTimelines()
    }

    // MARK: - Engine

    static func status() async -> TailnetStatus? {
        let status = await currentStatus()
        if status?.isRunning == true {
            exitNodeNames = TailnetExitNodes.candidates(in: status?.peers ?? []).map(\.displayName)
            deviceNames = status?.devices.map(\.displayName) ?? []
        }
        return status
    }

    /// The running engine's answer as JSON, or nil when there is none.
    static func query(_ query: TailnetQuery) async -> Data? {
        switch mode {
        case .wholeDevice: await VPNManager.shared.tailnetQuery(query)
        case .rootshellOnly: await TailnetGo.query(query)
        }
    }

    private static func currentStatus() async -> TailnetStatus? {
        switch mode {
        case .wholeDevice:
            return await VPNManager.shared.tailnetStatus()
        case .rootshellOnly:
            let engine = TailnetInAppEngine.shared
            await engine.refreshStatus()
            return engine.status
        }
    }

    /// Asks for a fresh login URL; returns an error message on failure.
    static func login() async -> String? {
        switch mode {
        case .wholeDevice: return await VPNManager.shared.tailnetLogin()
        case .rootshellOnly: return await TailnetInAppEngine.shared.login()
        }
    }

    /// Logs this device out of the tailnet; returns an error message on failure.
    static func logout() async -> String? {
        let error = switch mode {
        case .wholeDevice: await VPNManager.shared.tailnetLogout()
        case .rootshellOnly: await TailnetInAppEngine.shared.logout()
        }
        if error == nil { forgetExitNodes() }
        return error
    }
}

#endif
