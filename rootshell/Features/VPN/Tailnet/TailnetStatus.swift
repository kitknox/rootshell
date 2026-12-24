//
//  TailnetStatus.swift
//  rootshell
//
//  Tailscale state reported by the VPN extension, and the provider messages
//  that drive login and logout.
//

#if !CHINA_BUILD

import Foundation
import Security

/// Reply to `tailscale.status` (vpntunnel's statusJSONOut plus egress state).
nonisolated struct TailnetStatus: Decodable, Sendable, Equatable {
    struct Peer: Decodable, Sendable, Equatable, Identifiable {
        var name: String
        var dnsName: String?
        var os: String?
        var ips: [String]?
        var online: Bool
        /// Stable node ID, used to pick an exit node.
        var nodeID: String?
        var exitNodeOption: Bool?
        /// Tailscale release, like "1.106.3".
        var version: String?
        /// Handshakes with this peer are hybrid post-quantum. Nil from an
        /// engine too old to say.
        var hybrid: Bool?
        /// Tailscale capability version; always sent, unlike `version`.
        var capVersion: Int?
        /// Last completed WireGuard handshake, in Unix seconds.
        var lastHandshake: TimeInterval?
        /// "direct", "peerRelay" or "derp" (in `relay`'s region).
        var path: String?
        var relay: String?

        enum CodingKeys: String, CodingKey {
            case name, dnsName, os, ips, online, exitNodeOption
            case version, hybrid, capVersion, lastHandshake, path, relay
            case nodeID = "id"
        }

        var id: String { dnsName ?? name }
        var displayName: String {
            dnsName?.split(separator: ".").first.map(String.init) ?? name
        }
    }

    struct Egress: Decodable, Sendable, Equatable {
        var state: String
        var host: String?
        var error: String?

        /// True when SSH egress is inactive (e.g. "idle", "off", or empty).
        var isOff: Bool {
            switch state {
            case "connected", "connecting", "waitingForTailnet", "failed":
                return false
            default:
                return true
            }
        }

        var localizedStateText: String {
            switch state {
            case "connected": return String(localized: "Connected", comment: "Tailscale SSH egress state")
            case "connecting": return String(localized: "Connecting…", comment: "Tailscale SSH egress state")
            case "waitingForTailnet": return String(localized: "Waiting for Tailscale", comment: "Tailscale SSH egress state")
            case "failed": return error ?? String(localized: "Failed", comment: "Tailscale SSH egress state")
            default: return String(localized: "Off", comment: "Tailscale SSH egress state")
            }
        }
    }

    var state: String
    var authURL: String?
    var error: String?
    /// The server accepted this device, even if it can't reach peers yet.
    var registered: Bool?
    var tailnet: String?
    var magicDNSSuffix: String?
    var selfNode: Peer?
    var peers: [Peer]?
    var peersTotal: Int?
    var egress: Egress?
    var exitNodeID: String?
    var exitNodeOnline: Bool?
    /// Bumps on every node-state write (keys, profile).
    var stateVersion: Int?
    /// This device's Tailscale release.
    var version: String?

    enum CodingKeys: String, CodingKey {
        case state, authURL, error, registered, tailnet, magicDNSSuffix, peers, peersTotal, egress
        case exitNodeID, exitNodeOnline, stateVersion, version
        case selfNode = "self"
    }

    var isRunning: Bool { state == "Running" }
    var needsLogin: Bool { state == "NeedsLogin" || state == "NeedsMachineAuth" }
}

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
        VPNStartController.reloadWidgetTimelines()
    }
}

#endif
