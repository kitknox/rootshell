//
//  TailnetStatus.swift
//  rootshell
//
//  Tailscale state reported by the VPN extension or the in-app engine.
//

#if !CHINA_BUILD

import Foundation

/// Reply to `tailscale.status` (vpntunnel's statusJSONOut plus egress state).
nonisolated struct TailnetStatus: Codable, Sendable, Equatable {
    struct Peer: Codable, Sendable, Equatable, Identifiable {
        var name: String
        var dnsName: String?
        var os: String?
        var ips: [String]?
        var online: Bool
        /// Stable node ID, used to pick an exit node.
        var nodeID: String?
        var exitNodeOption: Bool?
        /// The owner's login name; nil for a tagged device.
        var user: String?
        var tags: [String]?
        /// Set for location-based exit nodes, like Mullvad's.
        var country: String?
        var city: String?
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
            case name, dnsName, os, ips, online, exitNodeOption, user, tags, country, city
            case version, hybrid, capVersion, lastHandshake, path, relay
            case nodeID = "id"
        }

        var id: String { dnsName ?? name }
        /// One of a VPN provider's servers rather than a device of the user's.
        var isLocationExitNode: Bool { exitNodeOption == true && country?.isEmpty == false }
        var displayName: String {
            dnsName?.split(separator: ".").first.map(String.init) ?? name
        }
    }

    struct Egress: Codable, Sendable, Equatable {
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
    /// Why the VPN's current routes and DNS couldn't be applied to the system.
    var settingsError: String?
    /// Bumps on every node-state write (keys, profile).
    var stateVersion: Int?
    /// This device's Tailscale release.
    var version: String?

    enum CodingKeys: String, CodingKey {
        case state, authURL, error, registered, tailnet, magicDNSSuffix, peers, peersTotal, egress
        case exitNodeID, exitNodeOnline, settingsError, stateVersion, version
        case selfNode = "self"
    }

    /// The listed peers without a VPN provider's hundreds of servers.
    var devices: [Peer] { (peers ?? []).filter { !$0.isLocationExitNode } }
    /// How many devices the tailnet has; more than `devices` when the list was cut.
    var devicesTotal: Int {
        let listed = peers?.count ?? 0
        return max(peersTotal ?? listed, listed) - listed + devices.count
    }

    enum ExitNodeProblem: Equatable {
        /// The system refused the routes, so traffic may be going around it.
        case notApplied
        /// These stop traffic: it left the tailnet, is offline, or no longer
        /// offers to be an exit node.
        case missing, offline, notOffered
    }

    /// Why the chosen exit node isn't carrying traffic.
    func exitNodeProblem(for id: String?) -> ExitNodeProblem? {
        guard let id, isRunning else { return nil }
        if settingsError != nil { return .notApplied }
        if exitNodeID != id { return .missing }
        if exitNodeOnline != true { return .offline }
        return peers?.first { $0.nodeID == id }?.exitNodeOption == true ? nil : .notOffered
    }

    var isRunning: Bool { state == "Running" }
    var needsLogin: Bool { state == "NeedsLogin" || state == "NeedsMachineAuth" }
}

#endif
