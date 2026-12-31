//
//  TailnetVPNMessages.swift
//  rootshell
//
//  Provider messages that query and control Tailscale in the VPN extension.
//

#if !CHINA_BUILD

import Foundation
import Security

extension VPNManager {
    /// Current Tailscale state, or nil when the tunnel isn't up.
    func tailnetStatus() async -> TailnetStatus? {
        guard let data = await sendProviderMessage(Data("tailscale.status".utf8), timeout: 3) else { return nil }
        return try? JSONDecoder().decode(TailnetStatus.self, from: data)
    }

    /// Asks for a fresh login URL; returns an error message on failure.
    func tailnetLogin() async -> String? {
        await tailnetCommand("tailscale.login")
    }

    /// Logs this device out of the tailnet; returns an error message on failure.
    func tailnetLogout() async -> String? {
        await tailnetCommand("tailscale.logout", timeout: 20)
    }

    /// Changes the running tunnel's exit node; returns an error message on failure.
    func setTailnetExitNode(_ choice: TailnetExitNodeChoice) async -> String? {
        guard isTunnelUp else {
            return String(localized: "Tailscale is still connecting. Try again once it's connected.", comment: "Tailscale exit node change error")
        }
        guard let body = try? JSONEncoder().encode(choice) else { return nil }
        // The reply waits until the system has the new routes.
        let error = await tailnetCommand("tailscale.setExitNode:" + String(decoding: body, as: UTF8.self), timeout: 20)
        return error == "unknown message"
            ? String(localized: "Update the rootshell VPN system extension to use exit nodes.", comment: "Tailscale exit node error: the Mac system extension is too old")
            : error
    }

    /// The reply's JSON, or nil when the tunnel isn't up or doesn't answer.
    func tailnetQuery(_ query: TailnetQuery) async -> Data? {
        await sendProviderMessage(Data(("tailscale.query:" + query.json).utf8), timeout: TimeInterval(query.timeoutMs) / 1000 + 3)
    }

    private func tailnetCommand(_ message: String, timeout: TimeInterval = 8) async -> String? {
        guard let data = await sendProviderMessage(Data(message.utf8), timeout: timeout) else {
            return String(localized: "The VPN isn't running.", comment: "Tailscale command error when the tunnel is down")
        }
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return reply?["error"] as? String
    }
}

/// The node's Tailscale keys, shared by the VPN extension and the in-app engine.
enum TailnetKeychain {
    /// Forgets this device's tailnet identity while the VPN is off.
    static func deleteAll() {
        TailnetKeychainState.deleteAll()
        VPNTailnetProfile.storeLoginState(VPNTailnetLoginState())
        TailnetController.forgetExitNodes()
        VPNStartController.reloadWidgetTimelines()
    }
}

#endif
