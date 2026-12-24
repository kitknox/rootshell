//
//  VPNWidgetState.swift
//  rootshell
//
//  Lightweight Codable struct written to the app group by the main app,
//  read by the widget extension to display VPN status and available profiles.
//

import Foundation
import os.log

nonisolated struct VPNWidgetState: Codable, Sendable {
    private static let logger = Logger(subsystem: "com.rootshell", category: "VPNWidgetState")
    private static let activeStatuses: Set<String> = ["connecting", "reconnecting", "connected", "disconnecting"]
    private static let downgradeProtectionWindow: TimeInterval = 30

    var status: String              // "disconnected", "connecting", "connected", "disconnecting", "reconnecting"
    var profileID: UUID?
    var profileName: String?
    var host: String?
    var connectedSince: Date?
    var lastUpdated: Date
    /// The tunnel run this describes; its heartbeats carry the same id.
    var sessionID: UUID? = nil
    /// What the tunnel started with, which later edits don't change: SSH hosts
    /// in connection order, or the name of Tailscale's SSH egress profile.
    var route: [String]? = nil

    static let fileName = "vpn_widget_state.json"
    /// "Connected" with no write or heartbeat for this long is over.
    static let staleAfter: TimeInterval = 600

    private static let appGroupID = AppIdentifiers.defaultAppGroupID

    private static var containerURL: URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        )
    }

    static func write(_ state: VPNWidgetState) {
        guard let containerURL else {
            logger.error("App group container unavailable for VPNWidgetState write")
            return
        }

        let resolvedState = mergeIncomingState(state)
        let fileURL = containerURL.appendingPathComponent(fileName)
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(resolvedState)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            let msg = error.localizedDescription
            logger.error("Failed to write VPNWidgetState: \(msg)")
        }
    }

    static func read() -> VPNWidgetState? {
        guard let containerURL else { return nil }

        let fileURL = containerURL.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(VPNWidgetState.self, from: data)
    }

    private static func mergeIncomingState(_ incomingState: VPNWidgetState) -> VPNWidgetState {
        guard let existingState = read() else {
            return incomingState
        }

        var mergedState = incomingState
        if mergedState.profileID == nil {
            mergedState.profileID = existingState.profileID
        }
        if mergedState.profileName == nil {
            mergedState.profileName = existingState.profileName
        }
        if mergedState.host == nil {
            mergedState.host = existingState.host
        }
        if mergedState.connectedSince == nil, mergedState.status == "connected" {
            mergedState.connectedSince = existingState.connectedSince
        }

        guard mergedState.profileID == existingState.profileID else {
            return mergedState
        }
        // The app and the intents don't know these; the tunnel's copy stands.
        if activeStatuses.contains(mergedState.status), activeStatuses.contains(existingState.status) {
            mergedState.sessionID = mergedState.sessionID ?? existingState.sessionID
            mergedState.route = mergedState.route ?? existingState.route
        }

        let writeAge = incomingState.lastUpdated.timeIntervalSince(existingState.lastUpdated)
        let recentlyUpdated = writeAge >= 0 && writeAge <= downgradeProtectionWindow
        if recentlyUpdated,
           existingState.status == "connected",
           mergedState.status == "connecting" || mergedState.status == "reconnecting" {
            mergedState.status = "connected"
            mergedState.connectedSince = existingState.connectedSince ?? mergedState.connectedSince
            mergedState.lastUpdated = existingState.lastUpdated
        } else if recentlyUpdated,
                  existingState.status == "disconnected",
                  mergedState.status == "disconnecting" {
            mergedState.status = "disconnected"
            mergedState.connectedSince = nil
            mergedState.lastUpdated = existingState.lastUpdated
        } else if activeStatuses.contains(existingState.status),
                  !activeStatuses.contains(mergedState.status),
                  recentlyUpdated,
                  mergedState.status == "disconnected" {
            mergedState.profileID = existingState.profileID
            mergedState.profileName = existingState.profileName
            mergedState.host = existingState.host
        }

        return mergedState
    }
}

/// The running tunnel's sign of life and session totals. Its own file, tied to
/// one session, so a late beat can't bring back a VPN that has disconnected.
nonisolated struct VPNWidgetHeartbeat: Codable, Sendable, Equatable {
    var sessionID: UUID
    var date: Date
    var bytesIn: Int64
    var bytesOut: Int64

    static let fileName = "vpn_widget_heartbeat.json"

    private static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppIdentifiers.defaultAppGroupID)?
            .appendingPathComponent(fileName)
    }

    static func read() -> VPNWidgetHeartbeat? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(VPNWidgetHeartbeat.self, from: data)
    }

    static func write(_ heartbeat: VPNWidgetHeartbeat) {
        guard let fileURL else { return }
        try? JSONEncoder().encode(heartbeat).write(to: fileURL, options: .atomic)
    }
}

/// Why a VPN last failed to start or dropped, for surfaces that can't show an
/// alert. One file per profile, apart from the state: in-app Tailscale can be
/// down while another VPN starts, and neither may hide the other's news.
nonisolated struct VPNWidgetFailure: Codable, Sendable, Equatable {
    var profileID: UUID
    var message: String
    /// The VPN was up and went down, rather than never connecting.
    var dropped = false
    var date = Date()

    private static func fileURL(_ profileID: UUID) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppIdentifiers.defaultAppGroupID)?
            .appendingPathComponent("vpn_widget_failure_\(profileID.uuidString).json")
    }

    static func read(_ profileID: UUID) -> VPNWidgetFailure? {
        guard let fileURL = fileURL(profileID), let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(VPNWidgetFailure.self, from: data)
    }

    static func record(_ failure: VPNWidgetFailure) {
        guard let fileURL = fileURL(failure.profileID) else { return }
        try? JSONEncoder().encode(failure).write(to: fileURL, options: .atomic)
    }

    static func clear(_ profileID: UUID) {
        guard let fileURL = fileURL(profileID) else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
