//
//  BackgroundTunnelManager.swift
//  rootshell
//
//  Singleton manager for all background port forward tunnels
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import Combine
import UIKit
import os.log

/// Manages all background port forward tunnels
@MainActor
@Observable
final class BackgroundTunnelManager {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "BackgroundTunnelManager")

    /// Shared singleton instance
    static let shared = BackgroundTunnelManager()

    // MARK: - State

    /// Active tunnels by profile ID
    private(set) var activeTunnels: [UUID: BackgroundTunnel] = [:]

    /// Profile IDs that are enabled for auto-start
    private(set) var enabledProfileIDs: Set<UUID> = []

    /// Event history (in-memory, capped)
    private(set) var eventHistory: [TunnelEvent] = []

    /// Maximum events to keep in memory
    private let maxEventHistory = 500

    /// Subscriptions for network and app lifecycle recovery triggers
    private var lifecycleCancellables: Set<AnyCancellable> = []

    /// Tracks whether initial startup of enabled tunnels has run
    private var hasStartedEnabledTunnels = false

    /// Profile IDs explicitly stopped during the current app session (e.g. via
    /// Stop All Tunnels or Stop Tunnel) while preserving their launch auto-start
    /// preference in `enabledProfileIDs`. Cleared when the user starts or enables
    /// the tunnel again.
    private var stoppedForSessionProfileIDs: Set<UUID> = []

    /// Monotonic per-profile action generation bumped on every explicit user start,
    /// stop, disable, or restart so an async `restartTunnel` never overrides a
    /// subsequent stop/disable that arrived while awaiting teardown.
    private var profileActionGeneration: [UUID: UInt64] = [:]

    @discardableResult
    private func bumpActionGeneration(for profileID: UUID) -> UInt64 {
        let next = (profileActionGeneration[profileID] ?? 0) &+ 1
        profileActionGeneration[profileID] = next
        return next
    }

    // MARK: - Computed Properties

    /// Number of running tunnels
    var runningCount: Int {
        activeTunnels.values.filter { $0.state.isConnected }.count
    }

    /// Whether any tunnel is running
    var isAnyTunnelRunning: Bool {
        activeTunnels.values.contains { $0.state.isConnected }
    }

    /// Whether any tunnel is active (including connecting/reconnecting)
    var isAnyTunnelActive: Bool {
        activeTunnels.values.contains { $0.state.isActive }
    }

    /// Total statistics across all tunnels
    var totalStatistics: TunnelStatistics {
        var total = TunnelStatistics(tunnelID: UUID())
        for tunnel in activeTunnels.values {
            total.bytesIn += tunnel.statistics.bytesIn
            total.bytesOut += tunnel.statistics.bytesOut
            total.connectionCount += tunnel.statistics.connectionCount
        }
        return total
    }

    // MARK: - Initialization

    private init() {
        loadEnabledProfiles()
        SettingsRefreshHub.shared.register(keys: [Settings.Connections.backgroundTunnelEnabledProfiles.name]) { [weak self] _ in
            self?.loadEnabledProfiles()
        }
        subscribeToLifecycleAndNetwork()
    }

    // MARK: - Public Methods

    /// Start a tunnel for the given profile.
    /// - Parameters:
    ///   - profile: The profile to start a tunnel for.
    ///   - onHostKeyValidation: host-key prompt for the INITIAL connect
    ///     only (interactive Settings starts). nil = strict: accept known keys,
    ///     reject new or changed. Background reconnects are always strict.
    ///   - isAutomatic: true for launch / network / foreground reconciliation starts;
    ///     automatic starts recheck enabled & session-stopped state and never clear
    ///     an explicit user stop for the current session.
    func startTunnel(
        for profile: ConnectionProfile,
        onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)? = nil,
        isAutomatic: Bool = false,
        initialRecoveringRemoteForwards: Set<UUID> = []
    ) async throws {
        guard profile.hasPortForwards else {
            Self.logger.warning("Cannot start tunnel for profile without port forwards: \(profile.name)")
            throw TunnelError.noPortForwardsConfigured
        }

        if isAutomatic {
            guard enabledProfileIDs.contains(profile.id),
                  !stoppedForSessionProfileIDs.contains(profile.id) else {
                Self.logger.debug("Skipping automatic tunnel start for \(profile.name) (disabled or stopped for session)")
                return
            }
        } else {
            bumpActionGeneration(for: profile.id)
            stoppedForSessionProfileIDs.remove(profile.id)
        }

        // Check if already running
        if let existing = activeTunnels[profile.id], existing.state.isActive {
            Self.logger.info("Tunnel already active for \(profile.name)")
            return
        }

        Self.logger.info("Starting tunnel for profile: \(profile.name)")

        let tunnel = BackgroundTunnel(
            profileID: profile.id,
            sshConfig: profile.sshConfig,
            profileName: profile.name,
            connectionProtocol: profile.connectionProtocol,
            trzszTransportMode: profile.trzszTransportMode,
            trzszMTU: profile.trzszMTU,
            trzszConnectTimeoutSec: profile.trzszConnectTimeoutSec,
            trzszPortMin: profile.trzszPortMin,
            trzszPortMax: profile.trzszPortMax,
            initialRecoveringRemoteForwards: initialRecoveringRemoteForwards
        )

        // Set up callbacks
        tunnel.onEvent = { [weak self] event in
            self?.handleEvent(event)
        }

        tunnel.onStateChange = { [weak self] (state: TunnelState) in
            Self.logger.debug("Tunnel state changed to \(state.displayName)")
            self?.notifyTunnelCountChanged()
        }

        // Prompt (if any) applies to the initial connect only; cleared after
        // start so background reconnects never prompt into a dead view and
        // stay strict (known keys pass silently, new/changed reject).
        tunnel.onHostKeyValidation = onHostKeyValidation

        activeTunnels[profile.id] = tunnel

        defer { tunnel.onHostKeyValidation = nil }
        do {
            try await tunnel.start()
        } catch is CancellationError {
            if activeTunnels[profile.id] === tunnel, !tunnel.state.isActive {
                activeTunnels.removeValue(forKey: profile.id)
                notifyTunnelCountChanged()
            }
            throw CancellationError()
        }
    }

    /// Stop a tunnel by profile ID
    func stopTunnel(for profileID: UUID) async {
        bumpActionGeneration(for: profileID)
        stoppedForSessionProfileIDs.insert(profileID)
        guard let tunnel = activeTunnels[profileID] else {
            Self.logger.warning("No tunnel found for profile ID: \(profileID)")
            return
        }

        Self.logger.info("Stopping tunnel for profile ID: \(profileID)")
        await tunnel.stop()
        if activeTunnels[profileID] === tunnel {
            activeTunnels.removeValue(forKey: profileID)
            notifyTunnelCountChanged()
        }
    }

    /// Stop all tunnels
    func stopAllTunnels() async {
        Self.logger.info("Stopping all tunnels (\(self.activeTunnels.count) active)")
        let allIDs = Set(activeTunnels.keys).union(enabledProfileIDs)
        for id in allIDs {
            bumpActionGeneration(for: id)
        }
        stoppedForSessionProfileIDs.formUnion(allIDs)

        let snapshot = Array(activeTunnels)
        for (profileID, tunnel) in snapshot {
            await tunnel.stop()
            if activeTunnels[profileID] === tunnel {
                activeTunnels.removeValue(forKey: profileID)
            }
        }
        notifyTunnelCountChanged()
    }

    /// Set enabled state for a profile
    func setEnabled(_ enabled: Bool, for profileID: UUID) {
        if enabled {
            enabledProfileIDs.insert(profileID)
            stoppedForSessionProfileIDs.remove(profileID)
        } else {
            bumpActionGeneration(for: profileID)
            enabledProfileIDs.remove(profileID)
        }
        saveEnabledProfiles()

        Self.logger.info("Tunnel enabled state for \(profileID): \(enabled)")
    }

    /// Check if a profile is enabled
    func isEnabled(_ profileID: UUID) -> Bool {
        enabledProfileIDs.contains(profileID)
    }

    /// Toggle enabled state for a profile
    func toggleEnabled(for profileID: UUID) {
        if enabledProfileIDs.contains(profileID) {
            enabledProfileIDs.remove(profileID)
        } else {
            enabledProfileIDs.insert(profileID)
        }
        saveEnabledProfiles()
    }

    /// Start all enabled tunnels concurrently (called on app launch)
    func startEnabledTunnels() async {
        hasStartedEnabledTunnels = true
        Self.logger.info("Starting enabled tunnels (\(self.enabledProfileIDs.count) enabled)")

        let profileManager = ConnectionProfileManager.shared
        let profilesToStart: [ConnectionProfile] = enabledProfileIDs.compactMap { profileID in
            guard let profile = profileManager.profile(for: profileID) else {
                Self.logger.warning("Enabled profile not found: \(profileID)")
                return nil
            }
            guard profile.hasPortForwards else {
                Self.logger.warning("Enabled profile has no port forwards: \(profile.name)")
                return nil
            }
            return profile
        }

        await withTaskGroup(of: Void.self) { group in
            for profile in profilesToStart {
                group.addTask { @MainActor in
                    do {
                        try await self.startTunnel(for: profile, isAutomatic: true)
                    } catch {
                        Self.logger.error("Failed to start tunnel for \(profile.name): \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    /// Get statistics for a specific tunnel
    func statistics(for profileID: UUID) -> TunnelStatistics? {
        activeTunnels[profileID]?.statistics
    }

    /// Get tunnel state for a profile
    func tunnelState(for profileID: UUID) -> TunnelState? {
        activeTunnels[profileID]?.state
    }

    /// Get tunnel by profile ID
    func tunnel(for profileID: UUID) -> BackgroundTunnel? {
        activeTunnels[profileID]
    }

    /// Reconnect a specific tunnel
    func reconnectTunnel(for profileID: UUID) async {
        guard let tunnel = activeTunnels[profileID] else { return }
        await tunnel.reconnect()
    }

    /// Stop any existing tunnel for `profile` and start a fresh instance using the
    /// current saved profile configuration (e.g. after the user edits a hostname or
    /// credentials and taps "Retry Now").
    func restartTunnel(
        for profile: ConnectionProfile,
        onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)? = nil
    ) async throws {
        let actionGen = bumpActionGeneration(for: profile.id)
        var carriedRemoteForwards: Set<UUID> = []
        if let existing = activeTunnels[profile.id] {
            let existingRoute = existing.sshConfig.jumpChain.map { ($0.host, $0.port) }
            let newRoute = profile.sshConfig.jumpChain.map { ($0.host, $0.port) }
            let sameTarget = existing.sshConfig.host == profile.sshConfig.host
                && existing.sshConfig.port == profile.sshConfig.port
                && existing.connectionProtocol == profile.connectionProtocol
                && existingRoute.count == newRoute.count
                && zip(existingRoute, newRoute).allSatisfy { $0 == $1 }
            await existing.stop(preservingRemoteForwardRecovery: sameTarget)
            if sameTarget, !existing.recoveringRemoteForwards.isEmpty {
                let oldRemoteByID = Dictionary(
                    grouping: existing.sshConfig.portForwardConfig.remoteForwards,
                    by: \.id
                )
                let newRemoteByID = Dictionary(
                    grouping: profile.sshConfig.portForwardConfig.remoteForwards,
                    by: \.id
                )
                let matchingRemoteIDs = Set(existing.recoveringRemoteForwards.filter { id in
                    guard let oldMatches = oldRemoteByID[id], oldMatches.count == 1,
                          let newMatches = newRemoteByID[id], newMatches.count == 1 else {
                        return false
                    }
                    return oldMatches[0].bindAddress == newMatches[0].bindAddress
                        && oldMatches[0].bindPort == newMatches[0].bindPort
                })
                carriedRemoteForwards = matchingRemoteIDs
            }
            if activeTunnels[profile.id] === existing {
                activeTunnels.removeValue(forKey: profile.id)
                notifyTunnelCountChanged()
            }
        }
        // If the user stopped, disabled, or started another action for this profile
        // while `existing.stop()` was awaiting, honor the newer user action.
        guard profileActionGeneration[profile.id] == actionGen else { return }
        try await startTunnel(
            for: profile,
            onHostKeyValidation: onHostKeyValidation,
            isAutomatic: false,
            initialRecoveringRemoteForwards: carriedRemoteForwards
        )
    }

    // MARK: - Event History

    /// Get events for a specific profile
    func events(for profileID: UUID, limit: Int = 100) -> [TunnelEvent] {
        Array(eventHistory
            .filter { $0.tunnelID == profileID }
            .suffix(limit))
    }

    /// Clear events for a specific profile
    func clearEvents(for profileID: UUID) {
        eventHistory.removeAll { $0.tunnelID == profileID }
    }

    /// Clear all event history
    func clearAllEvents() {
        eventHistory.removeAll()
    }

    // MARK: - Private Methods

    private func subscribeToLifecycleAndNetwork() {
        NetworkReachabilityMonitor.shared.connectivityRestored
            .sink { [weak self] in
                self?.handleEnvironmentChange(reason: "connectivityRestored", abortInFlight: true)
            }
            .store(in: &lifecycleCancellables)

        NetworkReachabilityMonitor.shared.networkPathUpdated
            .sink { [weak self] in
                self?.handleEnvironmentChange(reason: "networkPathUpdated", abortInFlight: true)
            }
            .store(in: &lifecycleCancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                self?.handleEnvironmentChange(reason: "willEnterForeground", abortInFlight: false)
            }
            .store(in: &lifecycleCancellables)
    }

    /// Reconcile enabled tunnels and probe/fast-track active tunnels after network
    /// changes or foreground/wake transitions.
    private func handleEnvironmentChange(reason: String, abortInFlight: Bool) {
        for tunnel in activeTunnels.values {
            tunnel.handleEnvironmentChange(reason: reason, abortInFlight: abortInFlight)
        }

        guard hasStartedEnabledTunnels else { return }
        let profileManager = ConnectionProfileManager.shared
        for profileID in enabledProfileIDs where activeTunnels[profileID] == nil && !stoppedForSessionProfileIDs.contains(profileID) {
            guard let profile = profileManager.profile(for: profileID),
                  profile.hasPortForwards else { continue }
            Task { @MainActor [weak self] in
                try? await self?.startTunnel(for: profile, isAutomatic: true)
            }
        }
    }

    /// Notify SessionTracker that the background tunnel count changed.
    /// Uses active count (connecting + connected + reconnecting) rather than
    /// just connected count, so Location Diary stays on during reconnection.
    private func notifyTunnelCountChanged() {
        var profileCounts: [UUID: Int] = [:]
        var totalActive = 0
        for (profileID, tunnel) in activeTunnels where tunnel.state.isActive {
            profileCounts[profileID] = 1
            totalActive += 1
        }
        Self.logger.info("Background tunnel count changed: \(totalActive)")
        NotificationCenter.default.post(
            name: .backgroundTunnelCountChanged,
            object: nil,
            userInfo: [
                "runningCount": totalActive,
                "profileCounts": profileCounts,
            ]
        )
    }

    private func handleEvent(_ event: TunnelEvent) {
        // Add to history
        eventHistory.append(event)

        // Cap history size
        if eventHistory.count > maxEventHistory {
            eventHistory = Array(eventHistory.suffix(maxEventHistory))
        }

        Self.logger.debug("Tunnel event: \(event.type.displayName) - \(event.message ?? "")")
    }

    private func loadEnabledProfiles() {
        if let data = SettingsStore.shared.get(Settings.Connections.backgroundTunnelEnabledProfiles),
           let ids = try? JSONDecoder().decode(Set<UUID>.self, from: data) {
            enabledProfileIDs = ids
            Self.logger.info("Loaded \(ids.count) enabled tunnel profiles")
        }
    }

    private func saveEnabledProfiles() {
        if let data = try? JSONEncoder().encode(enabledProfileIDs) {
            SettingsStore.shared.set(Settings.Connections.backgroundTunnelEnabledProfiles, data)
        }
    }
}

// MARK: - Tunnel Errors

enum TunnelError: LocalizedError {
    case noPortForwardsConfigured
    case connectionFailed(String)
    case alreadyRunning

    var errorDescription: String? {
        switch self {
        case .noPortForwardsConfigured:
            return "No port forwards configured for this profile"
        case .connectionFailed(let reason):
            return "Connection failed: \(reason)"
        case .alreadyRunning:
            return "Tunnel is already running"
        }
    }
}

// MARK: - ConnectionProfileManager Extension

extension ConnectionProfileManager {
    /// Get all profiles that can be used as tunnels (have port forwards)
    var tunnelCapableProfiles: [ConnectionProfile] {
        profiles.filter { $0.hasPortForwards && !$0.isDeleted }
    }
}
