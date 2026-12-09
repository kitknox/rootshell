//
//  BackgroundTunnel.swift
//  rootshell
//
//  Individual background tunnel instance - headless SSH connection for port forwarding
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import Combine
@preconcurrency import Citadel
import NIOCore
import NIOSSH
import os.log

/// State of a background tunnel
enum TunnelState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case failed(String)

    var displayName: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting"
        case .connected: return "Connected"
        case .reconnecting(let attempt): return "Reconnecting (\(attempt))"
        case .failed(let reason): return "Failed: \(reason)"
        }
    }

    var isActive: Bool {
        switch self {
        case .connected, .connecting, .reconnecting:
            return true
        case .disconnected, .failed:
            return false
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isReconnecting: Bool {
        if case .reconnecting = self { return true }
        return false
    }
}

/// A background SSH tunnel that maintains port forwards without a terminal
@MainActor
@Observable
final class BackgroundTunnel {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "BackgroundTunnel")

    /// Profile ID this tunnel belongs to
    let profileID: UUID

    /// SSH configuration
    let sshConfig: SSHConfig

    /// Profile name for display
    let profileName: String

    /// Connection protocol (SSH vs TSSH)
    let connectionProtocol: ConnectionProtocol

    /// Transport mode for TSSH connections
    let trzszTransportMode: ProfileTransportMode

    /// TSSH packet MTU override (nil = default)
    let trzszMTU: Int?
    let trzszConnectTimeoutSec: Int?

    /// TSSH UDP port range overrides (nil = global setting)
    let trzszPortMin: Int?
    let trzszPortMax: Int?

    /// Current state
    private(set) var state: TunnelState = .disconnected

    /// When waiting between automatic reconnection attempts, the time of the
    /// next attempt (drives the "Next Attempt" countdown in the detail view)
    private(set) var nextRetryAt: Date?

    /// Most recent transient or permanent error message (shown while retrying or failed)
    private(set) var lastErrorMessage: String?

    /// Statistics for this tunnel
    private(set) var statistics: TunnelStatistics

    // MARK: - Private State

    /// Active SSH client (Citadel path)
    private var client: SSHClient?

    /// Jump host client (if using jump host)
    private var jumpClient: SSHClient?

    /// Port forward manager (Citadel path)
    private var portForwardManager: PortForwardManager?

    /// Go transport (TSSH path)
    private var goTransport: TrzszGoTransport?

    /// TSSH port forward manager (TSSH path)
    private var trzszPortForwardManager: TrzszPortForwardManager?

    /// TSSH health monitoring task
    private var tsshHealthTask: Task<Void, Never>?

    /// Reconnection manager
    private var reconnectionManager: ReconnectionManager?

    /// Health monitor for detecting connection death
    private var healthMonitor: ConnectionHealthMonitor?

    /// Coalesced on-demand health probe task triggered by network/wake events
    private var probeTask: Task<Void, Never>?

    /// Tracks in-flight local port-forward listener setup or teardown so a fast
    /// replacement or `stop()` always waits for ports to be released before returning.
    private var pendingPortForwardTeardownTask: Task<Void, Never>?
    private var pendingPortForwardTeardownID: UInt64 = 0

    /// Remote TSSH forward IDs whose server-side listeners may still be bound
    /// across a reconnect and need recovery confirmation on the next manager.
    private(set) var recoveringRemoteForwards: Set<UUID> = []

    /// Count of consecutive SSH errors for connection death detection
    private var consecutiveSSHErrors: Int = 0

    /// Threshold for declaring connection dead based on SSH errors
    private static let sshErrorThreshold = 3

    /// Whether stop was user-initiated
    private var userInitiatedStop: Bool = false

    /// Monotonically increasing token incremented on every connect/reconnect attempt
    /// and stop. Prevents a cancelled/superseded attempt from installing resources,
    /// firing stale disconnect callbacks, or tearing down its replacement's resources.
    private var connectionGeneration: UInt64 = 0

    /// Connection timeout
    private static let connectionTimeout: TimeInterval = 120

    private func beginNewGeneration() -> UInt64 {
        connectionGeneration &+= 1
        return connectionGeneration
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        connectionGeneration == generation && !userInitiatedStop && !Task.isCancelled
    }

    // MARK: - Callbacks

    /// Called when tunnel emits an event
    var onEvent: ((TunnelEvent) -> Void)?

    /// Called when state changes
    var onStateChange: ((TunnelState) -> Void)?

    /// Called when statistics update
    var onStatisticsUpdate: ((TunnelStatistics) -> Void)?

    /// Called for host key validation
    var onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?

    // MARK: - Initialization

    init(profileID: UUID, sshConfig: SSHConfig, profileName: String, connectionProtocol: ConnectionProtocol = .ssh, trzszTransportMode: ProfileTransportMode = .default, trzszMTU: Int? = nil, trzszConnectTimeoutSec: Int? = nil, trzszPortMin: Int? = nil, trzszPortMax: Int? = nil, initialRecoveringRemoteForwards: Set<UUID> = []) {
        self.profileID = profileID
        self.sshConfig = sshConfig
        self.profileName = profileName
        self.connectionProtocol = connectionProtocol
        self.trzszTransportMode = trzszTransportMode
        self.trzszMTU = trzszMTU
        self.trzszConnectTimeoutSec = trzszConnectTimeoutSec
        self.trzszPortMin = trzszPortMin
        self.trzszPortMax = trzszPortMax
        self.recoveringRemoteForwards = initialRecoveringRemoteForwards
        self.statistics = TunnelStatistics(tunnelID: profileID)
    }

    // MARK: - Public Methods

    /// Start the tunnel connection
    func start() async throws {
        // Allow starting from reconnecting state (called by reconnect())
        guard !state.isActive || state.isReconnecting else {
            Self.logger.warning("Tunnel already active, ignoring start request")
            return
        }

        Self.logger.info("Starting background tunnel for \(self.profileName)")

        userInitiatedStop = false
        lastErrorMessage = nil
        statistics.reset()
        statistics.markStarted()

        let generation = beginNewGeneration()

        transition(to: .connecting)
        emitEvent(.info(tunnelID: profileID, message: "Connecting to \(sshConfig.host)"))

        do {
            // Initialize reconnection manager if needed
            if reconnectionManager == nil {
                initializeReconnectionManager()
            }

            switch connectionProtocol {
            case .trzsz:
                try await connectTSSH(generation: generation)
                try await startTSSHPortForwards(generation: generation)
                startTSSHHealthMonitoring(generation: generation)
            case .ssh, .mosh:
                let resolvedConfig = try await sshConfig.resolvedConfig()
                guard isCurrentGeneration(generation) else { throw CancellationError() }
                try await connect(using: resolvedConfig, generation: generation)
                try await startPortForwards(generation: generation)
                startHealthMonitoring(generation: generation)
            case .vnc, .kvm, .local, .browser:
                // VNC profiles are never VPN-capable (isVPNCapable excludes them)
                throw TunnelError.unsupportedProfile("This profile type cannot run tunnels")
            }
            guard isCurrentGeneration(generation) else { throw CancellationError() }
            lastErrorMessage = nil
            transition(to: .connected)
            reconnectionManager?.handleConnected()
            emitEvent(.connected(tunnelID: profileID, message: "Connected to \(sshConfig.host)"))
        } catch {
            if userInitiatedStop || error is CancellationError || generation != connectionGeneration {
                if generation == connectionGeneration {
                    await cleanup()
                    if !userInitiatedStop {
                        transition(to: .disconnected)
                    }
                }
                throw error
            }

            await cleanup()

            let errorMessage: String
            if error is HostKeyRejectedError || error is InvalidHostKey {
                errorMessage = "Host key for \(sshConfig.host) is not trusted (unknown or changed). Start the tunnel from Settings to review it."
            } else {
                errorMessage = error.localizedDescription
            }
            lastErrorMessage = errorMessage
            Self.logger.error("Failed to connect: \(errorMessage)")
            emitEvent(.error(tunnelID: profileID, message: errorMessage))

            let isUnsupported: Bool
            if case TunnelError.unsupportedProfile = error {
                isUnsupported = true
            } else {
                isUnsupported = false
            }

            if isUnsupported || ReconnectionManager.isPermanentFailure(error, treatAuthErrorsAsPermanent: false) {
                transition(to: .failed(errorMessage))
            } else if let reconnectionManager {
                // Desired-state reconciliation: an enabled tunnel whose initial connect
                // fails due to a transient error (VPN not up yet, DNS, timeout, ZTNA
                // re-auth) enters persistent retry instead of wedging in `.failed`.
                reconnectionManager.handleDisconnect(reason: .error(errorMessage))
            } else {
                transition(to: .failed(errorMessage))
            }
            throw error
        }
    }

    /// Stop the tunnel
    /// - Parameter preservingRemoteForwardRecovery: when true (used by manual restart),
    ///   keeps `recoveringRemoteForwards` intact so the replacement tunnel can confirm
    ///   remote listeners on the same server.
    func stop(preservingRemoteForwardRecovery: Bool = false) async {
        Self.logger.info("Stopping background tunnel for \(self.profileName)")
        userInitiatedStop = true
        _ = beginNewGeneration()

        // Stop the reconnection loop first — with persistent retry it never
        // exhausts on its own and would keep resurrecting the connection.
        reconnectionManager?.cancelReconnection()
        nextRetryAt = nil
        lastErrorMessage = nil

        await cleanup()
        if !preservingRemoteForwardRecovery {
            recoveringRemoteForwards.removeAll()
        }
        transition(to: .disconnected)
        emitEvent(.disconnected(tunnelID: profileID, reason: "Stopped by user"))
    }

    /// Reconnect the tunnel immediately, staying in the persistent retry loop
    /// if the immediate attempt fails transiently.
    func reconnect() async {
        Self.logger.info("Reconnecting tunnel for \(self.profileName)")
        userInitiatedStop = false

        let generation = beginNewGeneration()

        if reconnectionManager == nil {
            initializeReconnectionManager()
        }

        await cleanup()

        // stop() or another reconnect may have raced cleanup above; never
        // resurrect the retry loop if this reconnect was superseded or stopped.
        guard isCurrentGeneration(generation) else { return }

        reconnectionManager?.manualReconnect(immediate: true)
    }

    /// React to a network path change, connectivity restoration, or app foreground/wake.
    /// - Connected tunnels are probed immediately so blackholed VPN sockets recycle in
    ///   seconds rather than waiting for the 3-minute periodic health window.
    /// - Reconnecting tunnels fast-track their next attempt (aborting stale in-flight
    ///   connects when `abortInFlight` is true).
    func handleEnvironmentChange(reason: String, abortInFlight: Bool) {
        guard !userInitiatedStop else { return }

        switch state {
        case .connected:
            triggerImmediateHealthProbe(reason: reason)
        case .reconnecting:
            Self.logger.info("Fast-tracking retry for \(self.profileName) (\(reason), abortInFlight=\(abortInFlight))")
            reconnectionManager?.triggerImmediateRetry(abortInFlight: abortInFlight)
        case .connecting, .disconnected, .failed:
            break
        }
    }

    private func triggerImmediateHealthProbe(reason: String) {
        guard probeTask == nil else { return }

        switch connectionProtocol {
        case .trzsz:
            guard let transport = goTransport else { return }
            probeTask = Task { @MainActor [weak self] in
                defer { self?.probeTask = nil }
                guard let self, !Task.isCancelled, self.state.isConnected, self.goTransport === transport else { return }
                // Refresh heartbeat data from Go and evaluate immediately on completion.
                // Skip disconnecting if no fresh sample could be obtained (nil).
                guard let timedOut = await transport.refreshActivityAndCheckTimeout() else { return }
                guard !Task.isCancelled, !self.userInitiatedStop, self.state.isConnected, self.goTransport === transport else { return }
                if timedOut {
                    Self.logger.warning("TSSH tunnel timed out after refresh on \(reason); reconnecting")
                    self.handleTSSHDisconnect()
                }
            }
        case .ssh, .mosh:
            guard let monitor = healthMonitor else { return }
            probeTask = Task { @MainActor [weak self] in
                defer { self?.probeTask = nil }
                guard let self, !Task.isCancelled, self.state.isConnected else { return }
                Self.logger.debug("Probing tunnel \(self.profileName) health after \(reason)")
                let alive = await monitor.probeNow()
                guard !Task.isCancelled, !self.userInitiatedStop, self.state.isConnected else { return }
                if !alive {
                    Self.logger.warning("Immediate health probe failed for \(self.profileName) after \(reason); reconnecting")
                    self.handleSSHDisconnect(isJumpHost: false)
                }
            }
        case .vnc, .kvm, .local, .browser:
            break
        }
    }

    // MARK: - Private Connection Methods

    private func connect(using config: SSHConfig, generation: UInt64) async throws {
        let result = try await SSHConnectionHelper.connect(
            config: config,
            onHostKeyValidation: onHostKeyValidation
        )

        guard isCurrentGeneration(generation) else {
            try? await result.client.close()
            try? await result.jumpClient?.close()
            throw CancellationError()
        }

        self.client = result.client
        self.jumpClient = result.jumpClient

        // Register for disconnect callback
        result.client.onDisconnect { [weak self] in
            Task { @MainActor [weak self] in
                guard self?.connectionGeneration == generation else { return }
                self?.handleSSHDisconnect(isJumpHost: false)
            }
        }

        // Register jump host disconnect callback if applicable
        if let jumpClient = self.jumpClient {
            jumpClient.onDisconnect { [weak self] in
                Task { @MainActor [weak self] in
                    guard self?.connectionGeneration == generation else { return }
                    self?.handleSSHDisconnect(isJumpHost: true)
                }
            }
        }

        Self.logger.info("SSH connection established")
    }

    private func waitForPendingPortForwardTeardown() async {
        if let teardownTask = pendingPortForwardTeardownTask {
            await teardownTask.value
        }
    }

    private func startPortForwards(generation: UInt64) async throws {
        await waitForPendingPortForwardTeardown()
        guard isCurrentGeneration(generation) else { throw CancellationError() }
        guard let client = client else { return }

        let config = sshConfig.portForwardConfig
        guard config.hasActiveForwards else {
            Self.logger.info("No port forwards configured")
            return
        }

        let manager = PortForwardManager(client: client, config: config)

        manager.onForwardError = { [weak self] forward, error in
            guard let self = self else { return }
            Self.logger.error("Port forward \(forward.displayString) failed: \(error.localizedDescription)")
            Task { @MainActor in
                guard self.connectionGeneration == generation else { return }
                self.emitEvent(.forwardFailed(
                    tunnelID: self.profileID,
                    forwardID: forward.id,
                    error: error.localizedDescription
                ))
            }
        }

        manager.onForwardStatusChange = { [weak self] forward, status in
            guard let self = self else { return }
            Task { @MainActor in
                guard self.connectionGeneration == generation else { return }
                switch status {
                case .active:
                    self.emitEvent(.forwardStarted(
                        tunnelID: self.profileID,
                        forwardID: forward.id,
                        description: forward.displayString
                    ))
                case .stopped:
                    self.emitEvent(.forwardStopped(
                        tunnelID: self.profileID,
                        forwardID: forward.id,
                        description: forward.displayString
                    ))
                case .failed(let error):
                    self.emitEvent(.forwardFailed(
                        tunnelID: self.profileID,
                        forwardID: forward.id,
                        error: error
                    ))
                case .pending:
                    break
                }
            }
        }

        // Wire up byte counting callbacks
        manager.onBytesReceived = { [weak self] forwardID, bytes in
            Task { @MainActor [weak self] in
                self?.recordBytesIn(bytes, forwardID: forwardID)
            }
        }

        manager.onBytesSent = { [weak self] forwardID, bytes in
            Task { @MainActor [weak self] in
                self?.recordBytesOut(bytes, forwardID: forwardID)
            }
        }

        // Wire up connection tracking callbacks
        manager.onConnectionOpened = { [weak self] forwardID in
            Task { @MainActor [weak self] in
                self?.statistics.recordConnectionOpened(forwardID: forwardID)
            }
        }

        manager.onConnectionClosed = { [weak self] forwardID in
            Task { @MainActor [weak self] in
                self?.statistics.recordConnectionClosed(forwardID: forwardID)
            }
        }

        // Wire up connection death detection
        manager.onConnectionDead = { [weak self] in
            Task { @MainActor [weak self] in
                guard self?.connectionGeneration == generation else { return }
                Self.logger.warning("Port forward manager detected connection death")
                self?.handleSSHDisconnect(isJumpHost: false)
            }
        }

        let setupTask = Task { @MainActor [weak self] in
            await manager.startAllForwards()
            guard let self, self.isCurrentGeneration(generation) else {
                await manager.stopAllForwards()
                return
            }
            self.portForwardManager = manager
        }
        pendingPortForwardTeardownID &+= 1
        let setupID = pendingPortForwardTeardownID
        pendingPortForwardTeardownTask = setupTask
        await setupTask.value
        if pendingPortForwardTeardownID == setupID {
            pendingPortForwardTeardownTask = nil
        }

        guard isCurrentGeneration(generation) else {
            throw CancellationError()
        }

        Self.logger.info("Port forwards started")
    }

    // MARK: - TSSH Connection Methods

    private func connectTSSH(generation: UInt64) async throws {
        let transport = try await TrzszHeadlessConnector.connect(
            sshConfig: sshConfig,
            transportMode: trzszTransportMode.resolved,
            udpPortMin: trzszPortMin ?? TrzszConfig.preferredUDPPortMin,
            udpPortMax: trzszPortMax ?? TrzszConfig.preferredUDPPortMax,
            mtu: trzszMTU ?? 0,
            connectTimeoutSec: trzszConnectTimeoutSec,
            displayName: "tunnel \(sshConfig.displayName)",
            onHostKeyValidation: onHostKeyValidation
        )

        guard isCurrentGeneration(generation) else {
            transport.disconnect()
            throw CancellationError()
        }

        self.goTransport = transport
        Self.logger.info("TSSH: Go transport connected for tunnel")
    }

    private func startTSSHPortForwards(generation: UInt64) async throws {
        await waitForPendingPortForwardTeardown()
        guard isCurrentGeneration(generation) else { throw CancellationError() }
        let config = sshConfig.portForwardConfig
        guard config.hasActiveForwards else {
            Self.logger.info("TSSH: No port forwards configured")
            return
        }

        guard let manager = goTransport?.makePortForwardManager(
            config: config,
            recoveringRemoteForwards: recoveringRemoteForwards
        ) else {
            Self.logger.error("TSSH: No underlying transport for port forwards")
            return
        }

        manager.onForwardError = { [weak self] forward, error in
            guard let self, self.connectionGeneration == generation else { return }
            Self.logger.error("Port forward \(forward.displayString) failed: \(error.localizedDescription)")
            self.emitEvent(.forwardFailed(
                tunnelID: self.profileID,
                forwardID: forward.id,
                error: error.localizedDescription
            ))
        }

        manager.onForwardStatusChange = { [weak self] forward, status in
            guard let self, self.connectionGeneration == generation else { return }
            switch status {
            case .active:
                self.recoveringRemoteForwards.remove(forward.id)
                self.emitEvent(.forwardStarted(
                    tunnelID: self.profileID,
                    forwardID: forward.id,
                    description: forward.displayString
                ))
            case .stopped:
                self.emitEvent(.forwardStopped(
                    tunnelID: self.profileID,
                    forwardID: forward.id,
                    description: forward.displayString
                ))
            case .failed(let error):
                self.emitEvent(.forwardFailed(
                    tunnelID: self.profileID,
                    forwardID: forward.id,
                    error: error
                ))
            case .pending:
                break
            }
        }

        manager.onBytesReceived = { [weak self] forwardID, bytes in
            Task { @MainActor [weak self] in
                self?.recordBytesIn(bytes, forwardID: forwardID)
            }
        }

        manager.onBytesSent = { [weak self] forwardID, bytes in
            Task { @MainActor [weak self] in
                self?.recordBytesOut(bytes, forwardID: forwardID)
            }
        }

        manager.onConnectionOpened = { [weak self] forwardID in
            self?.statistics.recordConnectionOpened(forwardID: forwardID)
        }

        manager.onConnectionClosed = { [weak self] forwardID in
            self?.statistics.recordConnectionClosed(forwardID: forwardID)
        }

        manager.onConnectionDead = { [weak self] in
            guard self?.connectionGeneration == generation else { return }
            Self.logger.warning("TSSH port forward manager detected connection death")
            self?.handleTSSHDisconnect()
        }

        let setupTask = Task { @MainActor [weak self] in
            await manager.startAllForwards()
            guard let self, self.isCurrentGeneration(generation) else {
                let remoteIDs = await manager.stopAllForwardsAndWait()
                self?.recoveringRemoteForwards.formUnion(remoteIDs)
                return
            }
            self.trzszPortForwardManager = manager
        }
        pendingPortForwardTeardownID &+= 1
        let setupID = pendingPortForwardTeardownID
        pendingPortForwardTeardownTask = setupTask
        await setupTask.value
        if pendingPortForwardTeardownID == setupID {
            pendingPortForwardTeardownTask = nil
        }

        guard isCurrentGeneration(generation) else {
            throw CancellationError()
        }

        Self.logger.info("TSSH port forwards started")
    }

    private func startTSSHHealthMonitoring(generation: UInt64) {
        tsshHealthTask?.cancel()
        var consecutiveTimeouts = 0

        tsshHealthTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, self.connectionGeneration == generation else { break }

                guard let timedOut = await self.goTransport?.refreshActivityAndCheckTimeout(allowWhileBackgrounded: true) else {
                    continue
                }
                guard !Task.isCancelled, self.connectionGeneration == generation else { break }

                if timedOut {
                    consecutiveTimeouts += 1
                    if consecutiveTimeouts >= 3 {
                        Self.logger.warning("TSSH health: 3 consecutive timeouts (15s), connection dead")
                        self.handleTSSHDisconnect()
                        break
                    }
                } else {
                    consecutiveTimeouts = 0
                }
            }
        }
    }

    private func handleTSSHDisconnect() {
        guard !userInitiatedStop else { return }
        guard state.isActive else { return }

        Self.logger.warning("TSSH connection lost")

        tsshHealthTask?.cancel()
        tsshHealthTask = nil

        let oldTsshPFManager = trzszPortForwardManager
        trzszPortForwardManager = nil

        let oldTransport = goTransport
        goTransport = nil

        if let oldTsshPFManager {
            let previousTeardown = pendingPortForwardTeardownTask
            pendingPortForwardTeardownID &+= 1
            let teardownID = pendingPortForwardTeardownID
            let teardown = Task { @MainActor [weak self] in
                await previousTeardown?.value
                let remoteIDs = await oldTsshPFManager.stopAllForwardsAndWait()
                self?.recoveringRemoteForwards.formUnion(remoteIDs)
                if self?.pendingPortForwardTeardownID == teardownID {
                    self?.pendingPortForwardTeardownTask = nil
                }
            }
            pendingPortForwardTeardownTask = teardown
        }

        oldTransport?.disconnect()

        emitEvent(.error(tunnelID: profileID, message: "TSSH connection lost"))

        if let reconnectionManager, reconnectionManager.config.enabled {
            reconnectionManager.handleDisconnect(reason: .serverClosed)
        } else {
            transition(to: .failed("TSSH connection lost"))
        }
    }

    private func cleanup() async {
        // Synchronously detach every resource reference before the first await so a
        // concurrent newer generation can never have its newly installed resources
        // torn down by an older cleanup resuming after suspension.
        let probe = probeTask
        probeTask = nil
        probe?.cancel()

        let monitor = healthMonitor
        healthMonitor = nil
        monitor?.stop()

        let tsshHealth = tsshHealthTask
        tsshHealthTask = nil
        tsshHealth?.cancel()

        consecutiveSSHErrors = 0

        let pfManager = portForwardManager
        portForwardManager = nil

        let tsshPFManager = trzszPortForwardManager
        trzszPortForwardManager = nil

        let transport = goTransport
        goTransport = nil

        let oldJumpClient = jumpClient
        jumpClient = nil

        let oldClient = client
        client = nil

        // Wait for any in-flight listener teardown from a prior disconnect so
        // stop() never returns while old local ports are still bound.
        await waitForPendingPortForwardTeardown()

        // Tear down only the detached resources (bounded so a blackholed socket
        // never parks cleanup indefinitely).
        if let pfManager {
            await pfManager.stopAllForwards()
        }

        if let tsshPFManager {
            let remoteIDs = await tsshPFManager.stopAllForwardsAndWait()
            recoveringRemoteForwards.formUnion(remoteIDs)
        }
        transport?.disconnect()

        if let oldJumpClient {
            _ = try? await withTimeout(seconds: 2.0) {
                try? await oldJumpClient.close()
            }
        }

        if let oldClient {
            _ = try? await withTimeout(seconds: 2.0) {
                try? await oldClient.close()
            }
        }

        Self.logger.info("Tunnel cleanup completed")
    }

    // MARK: - State Management

    private func transition(to newState: TunnelState) {
        let oldState = state
        state = newState

        if oldState != newState {
            Self.logger.debug("Tunnel state: \(oldState.displayName) -> \(newState.displayName)")
            onStateChange?(newState)
        }
    }

    private func emitEvent(_ event: TunnelEvent) {
        onEvent?(event)
    }

    // MARK: - Statistics

    /// Record bytes received
    func recordBytesIn(_ bytes: Int, forwardID: UUID) {
        statistics.recordBytesIn(bytes, forwardID: forwardID)
        onStatisticsUpdate?(statistics)
    }

    /// Record bytes sent
    func recordBytesOut(_ bytes: Int, forwardID: UUID) {
        statistics.recordBytesOut(bytes, forwardID: forwardID)
        onStatisticsUpdate?(statistics)
    }


    // MARK: - Health Monitoring

    /// Start health monitoring for the SSH connection
    private func startHealthMonitoring(generation: UInt64) {
        guard isCurrentGeneration(generation), let client = client else { return }

        // Use 60 second ping interval for background tunnels (less aggressive than interactive sessions)
        let monitor = ConnectionHealthMonitor(client: client, pingInterval: 60.0)

        monitor.onHealthUpdate = { [weak self] health in
            Task { @MainActor [weak self] in
                guard self?.connectionGeneration == generation else { return }
                self?.evaluateHealth(health)
            }
        }

        monitor.start()
        self.healthMonitor = monitor
        Self.logger.info("Started health monitoring with 60s interval")
    }

    /// Evaluate connection health and trigger disconnect if connection appears dead
    private func evaluateHealth(_ health: ConnectionHealth) {
        // If we have 100% packet loss for 3+ consecutive pings, consider connection dead
        // With 60s interval and 5 min window, this means ~5 samples
        // We trigger on 3 consecutive failures (3 minutes of no response)
        if health.totalPings >= 3 && health.packetLossPercent >= 100.0 {
            Self.logger.warning("Health monitor detected 100% packet loss over \(health.totalPings) pings")
            handleSSHDisconnect(isJumpHost: false)
        }
    }

    // MARK: - Disconnect Handling

    /// Handle SSH disconnect (from onDisconnect callback, health monitor, or port forward failures)
    private func handleSSHDisconnect(isJumpHost: Bool) {
        // Guard against user-initiated stop
        guard !userInitiatedStop else {
            Self.logger.debug("Ignoring disconnect during user-initiated stop")
            return
        }

        // Guard against already-inactive state
        guard state.isActive else {
            Self.logger.debug("Ignoring disconnect for already inactive tunnel")
            return
        }

        let source = isJumpHost ? "jump host" : "target"
        Self.logger.warning("SSH connection lost (\(source))")

        // Synchronously detach all resources so teardown operates only on the dead
        // connection and never races a subsequent reconnect attempt.
        let probe = probeTask
        probeTask = nil
        probe?.cancel()

        let monitor = healthMonitor
        healthMonitor = nil
        monitor?.stop()

        let oldPFManager = portForwardManager
        portForwardManager = nil

        let oldClient = client
        client = nil

        let oldJumpClient = jumpClient
        jumpClient = nil

        // Tear down detached port forwards in a tracked task so any fast
        // replacement waits for bound local ports to be released before rebinding.
        if let oldPFManager {
            let previousTeardown = pendingPortForwardTeardownTask
            pendingPortForwardTeardownID &+= 1
            let teardownID = pendingPortForwardTeardownID
            let teardown = Task { @MainActor [weak self] in
                await previousTeardown?.value
                await oldPFManager.stopAllForwards()
                if self?.pendingPortForwardTeardownID == teardownID {
                    self?.pendingPortForwardTeardownTask = nil
                }
            }
            pendingPortForwardTeardownTask = teardown
        }

        // Explicitly close the dead SSH channels in a separate bounded task so
        // listener teardown isn't delayed by the 2-second SSH close timeout.
        Task {
            if let oldClient {
                _ = try? await withTimeout(seconds: 2.0) {
                    try? await oldClient.close()
                }
            }
            if let oldJumpClient {
                _ = try? await withTimeout(seconds: 2.0) {
                    try? await oldJumpClient.close()
                }
            }
        }

        // Emit error event
        emitEvent(.error(tunnelID: profileID, message: "SSH connection lost (\(source))"))

        // Trigger reconnection instead of immediately failing
        if let reconnectionManager = reconnectionManager, reconnectionManager.config.enabled {
            reconnectionManager.handleDisconnect(reason: .serverClosed)
        } else {
            transition(to: .failed("SSH connection lost"))
        }
    }

    // MARK: - Reconnection Manager

    /// Initialize the reconnection manager with callbacks
    private func initializeReconnectionManager() {
        var config = ReconnectionManager.Config.fromUserDefaults()
        // Background tunnels always auto-reconnect and never give up on transient
        // outages — independent of the interactive terminal auto-reconnect toggle.
        // Enterprise ZTNA/SSO proxies can also return transient access/auth errors
        // while a session is expired, so keep retrying those on backoff too.
        // BackgroundTunnelManager is the single owner for network/foreground triggers
        // (via handleEnvironmentChange), so disable duplicate subscriptions here.
        config.enabled = true
        config.persistentRetry = true
        config.reconnectOnNetworkRestored = false
        config.reconnectOnNetworkPathChange = false
        config.treatAuthErrorsAsPermanent = false
        config.longRetryDelays = [30, 60, 120, 180, 300]
        config.retryJitterFraction = 0.2
        let manager = ReconnectionManager(config: config)
        let tunnelProfileID = self.profileID

        manager.onReconnectAttempt = { [weak self] in
            guard let self = self else {
                throw TunnelError.connectionFailed("Tunnel deallocated")
            }

            let generation = self.beginNewGeneration()

            // Clean up existing state from any previous generation
            await self.cleanup()

            // stop() or a newer path-change retry may have raced cleanup above
            guard self.isCurrentGeneration(generation) else { throw CancellationError() }

            // Attempt reconnection based on protocol
            switch self.connectionProtocol {
            case .trzsz:
                try await self.connectTSSH(generation: generation)
                try await self.startTSSHPortForwards(generation: generation)
                self.startTSSHHealthMonitoring(generation: generation)
            case .ssh, .mosh:
                let resolvedConfig = try await self.sshConfig.resolvedConfig()
                guard self.isCurrentGeneration(generation) else { throw CancellationError() }
                try await self.connect(using: resolvedConfig, generation: generation)
                try await self.startPortForwards(generation: generation)
                self.startHealthMonitoring(generation: generation)
            case .vnc, .kvm, .local, .browser:
                // VNC profiles are never VPN-capable (isVPNCapable excludes them)
                throw TunnelError.unsupportedProfile("This profile type cannot run tunnels")
            }

            // stop() or a newer attempt may have run while awaiting. Only clean up
            // shared resources if we are STILL the active generation (otherwise the
            // newer generation owns `self` and our per-step guards tore down our own
            // local resources).
            if !self.isCurrentGeneration(generation) {
                if self.connectionGeneration == generation {
                    await self.cleanup()
                }
                throw CancellationError()
            }
        }

        manager.onReconnected = { [weak self] in
            guard let self = self else { return }
            self.lastErrorMessage = nil
            self.emitEvent(.reconnected(tunnelID: tunnelProfileID))
            self.transition(to: .connected)
        }

        manager.onAttemptFailed = { [weak self] error in
            guard let self = self else { return }
            let message = error.localizedDescription
            self.lastErrorMessage = message
            self.emitEvent(.error(tunnelID: tunnelProfileID, message: message))
        }

        manager.onStateChange = { [weak self] state in
            guard let self = self else { return }

            if case .waitingToReconnect(_, let delay) = state {
                self.nextRetryAt = Date().addingTimeInterval(delay)
            } else {
                self.nextRetryAt = nil
            }

            switch state {
            case .waitingToReconnect(let attempt, _), .reconnecting(let attempt):
                self.transition(to: .reconnecting(attempt: attempt))
                self.emitEvent(.reconnecting(tunnelID: tunnelProfileID, attempt: attempt))
            case .manualReconnectRequired:
                self.transition(to: .failed("Max reconnection attempts reached"))
            case .failed(let reason):
                self.lastErrorMessage = reason
                self.transition(to: .failed(reason))
            default:
                break
            }
        }

        manager.onGiveUp = { [weak self] in
            guard let self = self else { return }
            self.emitEvent(.error(tunnelID: tunnelProfileID, message: "Max reconnection attempts reached"))
        }

        self.reconnectionManager = manager
        Self.logger.info("Initialized reconnection manager")
    }

    // MARK: - Errors

    enum TunnelError: LocalizedError {
        case connectionFailed(String)
        case unsupportedProfile(String)

        var errorDescription: String? {
            switch self {
            case .connectionFailed(let reason):
                return "Connection failed: \(reason)"
            case .unsupportedProfile(let reason):
                return reason
            }
        }
    }
}
