//
//  ReconnectionManager.swift
//  rootshell
//
//  State machine for managing automatic session reconnection with exponential backoff.
//  Coordinates with NetworkReachabilityMonitor for opportunistic reconnection.
//

import Foundation
import Combine
@preconcurrency import Citadel
import os

/// Manages automatic reconnection attempts for a terminal session
@MainActor
public final class ReconnectionManager: ObservableObject {

    // MARK: - Logger

    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "Reconnection")

    // MARK: - Configuration

    /// Configuration for reconnection behavior
    struct Config: Equatable, Sendable {
        /// Whether auto-reconnect is enabled
        var enabled: Bool = true

        /// Initial delay before first reconnection attempt (seconds)
        var initialDelay: TimeInterval = 1.0

        /// Maximum delay between reconnection attempts (seconds)
        var maxDelay: TimeInterval = 30.0

        /// Maximum number of reconnection attempts before giving up
        var maxAttempts: Int = 5

        /// Multiplier for exponential backoff (delay * multiplier each attempt)
        var backoffMultiplier: Double = 2.0

        /// Whether to attempt immediate reconnection when network is restored
        var reconnectOnNetworkRestored: Bool = true

        /// After maxAttempts, keep retrying forever on the longRetryDelays
        /// schedule instead of giving up. Used by background tunnels so a
        /// transient outage (VPN down, network switch) doesn't permanently
        /// kill an enabled tunnel.
        var persistentRetry: Bool = false

        /// Delays for attempts beyond maxAttempts when persistentRetry is on;
        /// the last entry repeats forever.
        var longRetryDelays: [TimeInterval] = [30, 60, 120, 180, 300]

        /// Also fast-track a pending retry when the network path changes
        /// (interface set changed, e.g. a VPN came up) — not just on
        /// offline -> online transitions.
        var reconnectOnNetworkPathChange: Bool = false

        /// Whether string-matched auth/access errors ("authentication", "permission denied",
        /// "access denied") permanently stop reconnection. Interactive sessions keep this
        /// enabled; background tunnels disable it because enterprise ZTNA/SSO proxies
        /// transiently return access/auth errors while a session is expired or re-authenticating.
        var treatAuthErrorsAsPermanent: Bool = true

        /// Symmetric jitter fraction applied to retry delays (e.g. 0.2 = +/-20%) to prevent
        /// multiple tunnels from retrying in lockstep after a network or VPN flap.
        var retryJitterFraction: Double = 0.0

        /// Nonisolated init allows creation from any context
        nonisolated init(
            enabled: Bool = true,
            initialDelay: TimeInterval = 1.0,
            maxDelay: TimeInterval = 30.0,
            maxAttempts: Int = 5,
            backoffMultiplier: Double = 2.0,
            reconnectOnNetworkRestored: Bool = true,
            persistentRetry: Bool = false,
            longRetryDelays: [TimeInterval] = [30, 60, 120, 180, 300],
            reconnectOnNetworkPathChange: Bool = false,
            treatAuthErrorsAsPermanent: Bool = true,
            retryJitterFraction: Double = 0.0
        ) {
            self.enabled = enabled
            self.initialDelay = initialDelay
            self.maxDelay = maxDelay
            self.maxAttempts = maxAttempts
            self.backoffMultiplier = backoffMultiplier
            self.reconnectOnNetworkRestored = reconnectOnNetworkRestored
            self.persistentRetry = persistentRetry
            self.longRetryDelays = longRetryDelays
            self.reconnectOnNetworkPathChange = reconnectOnNetworkPathChange
            self.treatAuthErrorsAsPermanent = treatAuthErrorsAsPermanent
            self.retryJitterFraction = retryJitterFraction
        }

        /// Default configuration matching user requirements
        nonisolated static let `default` = Config()
    }

    // MARK: - State

    /// Reason for disconnection
    public enum DisconnectReason: Equatable, CustomStringConvertible {
        case networkLost
        case serverClosed
        case timeout
        case error(String)
        case userInitiated

        public var description: String {
            switch self {
            case .networkLost: return "Network connection lost"
            case .serverClosed: return "Server closed connection"
            case .timeout: return "Connection timed out"
            case .error(let msg): return msg
            case .userInitiated: return "Disconnected by user"
            }
        }

        /// Whether this disconnect reason should trigger auto-reconnect
        public var shouldAutoReconnect: Bool {
            switch self {
            case .userInitiated:
                return false
            case .networkLost, .serverClosed, .timeout, .error:
                return true
            }
        }
    }

    /// Current state of the reconnection manager
    enum State: Equatable {
        /// Not managing any connection (initial state)
        case idle

        /// Session is connected and running
        case connected

        /// Session disconnected, evaluating whether to reconnect
        case disconnected(reason: DisconnectReason)

        /// Waiting before next reconnection attempt
        case waitingToReconnect(attempt: Int, nextAttemptIn: TimeInterval)

        /// Actively attempting to reconnect
        case reconnecting(attempt: Int)

        /// Reconnection permanently failed (e.g., auth error)
        case failed(reason: String)

        /// Max attempts reached, waiting for user to manually reconnect
        case manualReconnectRequired

        /// Human-readable description for UI
        var statusDescription: String {
            switch self {
            case .idle:
                return "Ready"
            case .connected:
                return "Connected"
            case .disconnected(let reason):
                return "Disconnected: \(reason.description)"
            case .waitingToReconnect(let attempt, let delay):
                let seconds = Int(ceil(delay))
                return "Reconnecting in \(seconds)s (attempt \(attempt)/5)"
            case .reconnecting(let attempt):
                return "Reconnecting (attempt \(attempt))..."
            case .failed(let reason):
                return "Failed: \(reason)"
            case .manualReconnectRequired:
                return "Reconnection failed"
            }
        }

        /// Whether this state represents an active reconnection process
        var isReconnecting: Bool {
            switch self {
            case .waitingToReconnect, .reconnecting:
                return true
            default:
                return false
            }
        }
    }

    // MARK: - Published Properties

    /// Current state of the manager
    @Published private(set) var state: State = .idle

    /// Current attempt number (1-based, 0 when not reconnecting)
    @Published private(set) var currentAttempt: Int = 0

    /// Time remaining until next reconnection attempt
    @Published private(set) var timeUntilNextAttempt: TimeInterval = 0

    // MARK: - Configuration

    /// Reconnection configuration
    var config: Config

    // MARK: - Callbacks

    /// Called when a reconnection attempt should be made.
    /// The callback should attempt to reconnect and throw on failure.
    var onReconnectAttempt: (() async throws -> Void)?

    /// Called whenever state changes
    var onStateChange: ((State) -> Void)?

    /// Called when max attempts reached and giving up
    var onGiveUp: (() -> Void)?

    /// Called when reconnection succeeds
    var onReconnected: (() -> Void)?

    /// Called when a single reconnection attempt fails (before backoff or giving up)
    var onAttemptFailed: ((Error) -> Void)?

    // MARK: - Private Properties

    private var reconnectTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var networkCancellable: AnyCancellable?
    private var networkPathCancellable: AnyCancellable?
    private var isPaused: Bool = false
    private var didReuseAttemptSlot: Bool = false
    /// Attempts the last successful reconnect took.
    private var attemptsBeforeConnecting = 0

    // MARK: - Initialization

    init(config: Config = .default) {
        self.config = config
        subscribeToNetworkChanges()
    }

    deinit {
        reconnectTask?.cancel()
        countdownTask?.cancel()
        networkCancellable?.cancel()
        networkPathCancellable?.cancel()
    }

    // MARK: - Public Methods

    /// Called when a session connects successfully
    func handleConnected() {
        Self.logger.info("Session connected")
        transition(to: .connected)
        currentAttempt = 0
        isPaused = false
    }

    /// Called when a session disconnects unexpectedly. `resumingAttempts`: the
    /// last connection was of no use, so it does not earn fresh attempts.
    func handleDisconnect(reason: DisconnectReason, resumingAttempts: Bool = false) {
        Self.logger.info("Session disconnected: \(reason.description)")

        // Cancel any existing reconnection
        cancelTasks()

        // Transition to disconnected state
        transition(to: .disconnected(reason: reason))

        // Check if we should auto-reconnect
        guard config.enabled && reason.shouldAutoReconnect else {
            Self.logger.info("Auto-reconnect disabled or user-initiated disconnect")
            return
        }

        // Start reconnection loop
        if resumingAttempts { currentAttempt = attemptsBeforeConnecting }
        startReconnectionLoop()
    }

    /// Called when reconnection fails due to a permanent error (e.g., auth failure)
    func handlePermanentFailure(reason: String) {
        Self.logger.error("Permanent reconnection failure: \(reason)")
        cancelTasks()
        transition(to: .failed(reason: reason))
    }

    /// Cancels any ongoing reconnection attempts
    func cancelReconnection() {
        Self.logger.info("Reconnection cancelled")
        cancelTasks()
        transition(to: .idle)
        currentAttempt = 0
        didReuseAttemptSlot = false
    }

    /// Manually trigger a reconnection attempt
    func manualReconnect(immediate: Bool = false) {
        Self.logger.info("Manual reconnection requested")
        cancelTasks()
        currentAttempt = 0
        didReuseAttemptSlot = false
        isPaused = false
        startReconnectionLoop(immediateFirstAttempt: immediate)
    }

    /// Fast-track a retry immediately (e.g. after a network path change, system wake,
    /// or foreground transition). When `abortInFlight` is true, an in-flight connect
    /// attempt that may be stuck on a stale route is cancelled and restarted immediately.
    func triggerImmediateRetry(abortInFlight: Bool = false) {
        guard !isPaused else { return }

        switch state {
        case .waitingToReconnect:
            Self.logger.info("Fast-tracking waiting reconnection attempt")
            cancelTasks()
            // Preserve the pending attempt's slot so a finite-retry session (e.g.
            // maxAttempts == 1) still dials instead of exhausting the limit.
            // Guard against double-rewinding if triggered twice before the new loop starts.
            if !didReuseAttemptSlot {
                currentAttempt = max(0, currentAttempt - 1)
                didReuseAttemptSlot = true
            }
            startReconnectionLoop(immediateFirstAttempt: true)
        case .reconnecting where abortInFlight:
            Self.logger.info("Aborting in-flight reconnection attempt to retry on fresh path")
            cancelTasks()
            // Reuse the interrupted attempt's slot so a finite-retry session (e.g.
            // maxAttempts == 1) still gets to dial on the restored network.
            if !didReuseAttemptSlot {
                currentAttempt = max(0, currentAttempt - 1)
                didReuseAttemptSlot = true
            }
            startReconnectionLoop(immediateFirstAttempt: true)
        case .disconnected:
            guard config.enabled else { return }
            Self.logger.info("Starting immediate reconnection from disconnected state")
            cancelTasks()
            startReconnectionLoop(immediateFirstAttempt: true)
        case .manualReconnectRequired where config.persistentRetry:
            Self.logger.info("Restarting persistent reconnection loop")
            cancelTasks()
            startReconnectionLoop(immediateFirstAttempt: true)
        default:
            break
        }
    }

    /// Reset the manager to idle state
    func reset() {
        Self.logger.debug("Resetting reconnection manager")
        cancelTasks()
        transition(to: .idle)
        currentAttempt = 0
        timeUntilNextAttempt = 0
        isPaused = false
    }

    /// Pause reconnection (e.g., when app goes to background)
    func pause() {
        guard !isPaused else { return }
        Self.logger.info("Pausing reconnection")
        isPaused = true
        cancelTasks()
    }

    /// Resume reconnection (e.g., when app returns to foreground)
    func resume() {
        guard isPaused else { return }
        Self.logger.info("Resuming reconnection")
        isPaused = false

        switch state {
        case .waitingToReconnect, .disconnected, .reconnecting:
            // `.reconnecting` too: pause() cancelled the loop mid-attempt, and
            // nothing else restarts it. The user is back and waiting, so dial
            // now with a fresh budget instead of sitting out the old backoff.
            manualReconnect(immediate: true)
        case .idle, .connected, .failed, .manualReconnectRequired:
            break
        }
    }

    // MARK: - Private Methods

    private func transition(to newState: State) {
        guard state != newState else { return }

        Self.logger.debug("State transition: \(String(describing: self.state)) -> \(String(describing: newState))")
        state = newState
        onStateChange?(newState)
    }

    /// - Parameter immediateFirstAttempt: Skip the backoff wait for the first
    ///   attempt of this loop. Used by the network-restored / path-changed
    ///   fast paths — without it, "retry immediately" would still sit out the
    ///   next scheduled delay (up to the long-retry cap).
    private func startReconnectionLoop(immediateFirstAttempt: Bool = false) {
        guard !isPaused else {
            Self.logger.debug("Reconnection paused, not starting loop")
            return
        }

        reconnectTask = Task { @MainActor [weak self] in
            guard let self = self else { return }

            var skipDelay = immediateFirstAttempt
            while !Task.isCancelled && (self.config.persistentRetry || self.currentAttempt < self.config.maxAttempts) {
                self.didReuseAttemptSlot = false
                self.currentAttempt += 1
                let attempt = self.currentAttempt

                // Calculate delay for this attempt
                let delay = skipDelay ? 0 : self.calculateDelay(forAttempt: attempt)
                skipDelay = false

                if attempt <= self.config.maxAttempts {
                    Self.logger.info("Reconnection attempt \(attempt)/\(self.config.maxAttempts), delay: \(delay)s")
                } else {
                    Self.logger.info("Persistent reconnection attempt \(attempt), delay: \(delay)s")
                }

                // Wait before attempting (skipped on fast-path immediate retries)
                if delay > 0 {
                    self.transition(to: .waitingToReconnect(attempt: attempt, nextAttemptIn: delay))
                    await self.waitWithCountdown(delay: delay)

                    // Check if cancelled during wait
                    guard !Task.isCancelled else { return }
                }

                // Attempt reconnection
                self.transition(to: .reconnecting(attempt: attempt))

                do {
                    if let reconnectHandler = self.onReconnectAttempt {
                        try await reconnectHandler()
                    } else {
                        Self.logger.error("No reconnect handler configured")
                        throw ReconnectionError.noHandler
                    }

                    // Cancellation is cooperative: cancelReconnection() during
                    // an in-flight attempt can't abort the handler. If the
                    // handshake completed anyway, the canceller owns the state
                    // — don't report a late success.
                    guard !Task.isCancelled else {
                        Self.logger.info("Reconnection attempt \(attempt) completed after cancellation - discarding")
                        return
                    }

                    // Success!
                    Self.logger.info("Reconnection successful on attempt \(attempt)")
                    self.transition(to: .connected)
                    // Not currentAttempt, which handleConnected() may have reset.
                    self.attemptsBeforeConnecting = attempt
                    self.currentAttempt = 0
                    self.onReconnected?()
                    return

                } catch {
                    // If this attempt was cancelled (e.g. stop() or fast-track on path change),
                    // the canceller owns the next state transition.
                    guard !Task.isCancelled else {
                        Self.logger.info("Reconnection attempt \(attempt) cancelled")
                        return
                    }

                    Self.logger.warning("Reconnection attempt \(attempt) failed: \(error.localizedDescription)")
                    self.onAttemptFailed?(error)

                    // Check if this is a permanent failure
                    if self.isPermanentFailure(error) {
                        self.handlePermanentFailure(reason: error.localizedDescription)
                        return
                    }

                    // Continue to next attempt if we have retries left
                }
            }

            // Cancellation is the only way out of a persistent-retry loop;
            // it must not be reported as giving up (the canceller owns the
            // next state transition).
            guard !Task.isCancelled else { return }

            // Max attempts reached
            Self.logger.warning("Max reconnection attempts (\(self.config.maxAttempts)) reached")
            self.transition(to: .manualReconnectRequired)
            self.onGiveUp?()
        }
    }

    private func waitWithCountdown(delay: TimeInterval) async {
        timeUntilNextAttempt = delay

        countdownTask = Task { @MainActor [weak self] in
            var remaining = delay
            while remaining > 0 && !Task.isCancelled {
                self?.timeUntilNextAttempt = remaining
                // Coarse ticks for long (persistent-tier) waits: a 10-minute
                // wait at 100ms granularity is 6,000 @Published writes for no
                // visible benefit. Smooth 100ms only near the end.
                let tick: TimeInterval = remaining > 10 ? 1.0 : 0.1
                try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                remaining -= tick
            }
            self?.timeUntilNextAttempt = 0
        }

        // Also wait for the full delay
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        countdownTask?.cancel()
    }

    func calculateDelay(forAttempt attempt: Int) -> TimeInterval {
        let baseDelay: TimeInterval
        // Beyond maxAttempts (persistent retry): walk longRetryDelays, then
        // repeat its last entry forever.
        if attempt > config.maxAttempts, !config.longRetryDelays.isEmpty {
            let index = min(attempt - config.maxAttempts - 1, config.longRetryDelays.count - 1)
            baseDelay = config.longRetryDelays[index]
        } else {
            // Exponential backoff: initialDelay * multiplier^(attempt-1)
            // Attempt 1: 1s, Attempt 2: 2s, Attempt 3: 4s, Attempt 4: 8s, Attempt 5: 16s
            let multiplier = pow(config.backoffMultiplier, Double(attempt - 1))
            baseDelay = min(config.initialDelay * multiplier, config.maxDelay)
        }

        if config.retryJitterFraction > 0, baseDelay > 0 {
            let clampedFraction = min(max(config.retryJitterFraction, 0), 0.5)
            let span = baseDelay * clampedFraction
            return max(0.5, baseDelay + Double.random(in: -span...span))
        }

        return baseDelay
    }

    func isPermanentFailure(_ error: Error) -> Bool {
        Self.isPermanentFailure(error, treatAuthErrorsAsPermanent: config.treatAuthErrorsAsPermanent)
    }

    static func isPermanentFailure(_ error: Error, treatAuthErrorsAsPermanent: Bool = true) -> Bool {
        if InitialConnectRetry.isPermanentCredentialFailure(error) { return true }

        // Untrusted / changed host key always requires explicit user review
        if error is HostKeyRejectedError || error is InvalidHostKey { return true }

        // Legacy-encrypted key with no local passphrase — needs manual unlock
        if case SSHKeyManager.LoadError.legacyKeyNeedsUnlock = error { return true }

        // Explicit local credential prompt cancellation (Face ID / Touch ID / Keychain) —
        // stop retrying so we don't immediately re-prompt the user in a loop.
        if case SSHPasswordManager.PasswordError.authenticationCancelled = error { return true }

        let errorDescription = error.localizedDescription.lowercased()

        // Host key rejection
        if errorDescription.contains("host key") ||
           errorDescription.contains("hostkey") {
            return true
        }

        // Auth/access failures — only permanent when configured (enterprise ZTNA/SSO
        // layers transiently produce these while a session is expired or re-authing)
        if treatAuthErrorsAsPermanent {
            if errorDescription.contains("authentication") ||
               errorDescription.contains("permission denied") ||
               errorDescription.contains("access denied") {
                return true
            }
        }

        return false
    }

    private func cancelTasks() {
        reconnectTask?.cancel()
        reconnectTask = nil
        countdownTask?.cancel()
        countdownTask = nil
    }

    private nonisolated func subscribeToNetworkChanges() {
        Task { @MainActor [weak self] in
            self?.networkCancellable = NetworkReachabilityMonitor.shared.connectivityRestored
                .sink { [weak self] in
                    self?.handleNetworkRestored()
                }
            guard let self, self.config.reconnectOnNetworkPathChange else { return }
            self.networkPathCancellable = NetworkReachabilityMonitor.shared.networkPathUpdated
                .sink { [weak self] in
                    self?.handleNetworkPathChanged()
                }
        }
    }

    /// A path change while connected (interface set or gateway/route changed — e.g.
    /// a VPN came up) can make a previously unreachable host reachable. Fast-track a
    /// pending retry and abort any stale in-flight connect attempt stuck on the old route.
    private func handleNetworkPathChanged() {
        guard config.reconnectOnNetworkPathChange else { return }

        triggerImmediateRetry(abortInFlight: true)
    }

    private func handleNetworkRestored() {
        guard config.reconnectOnNetworkRestored else { return }

        // If we're waiting or stuck mid-connect on an offline path, attempt immediately
        if case .waitingToReconnect = state {
            Self.logger.info("Network restored - attempting immediate reconnection")
            triggerImmediateRetry(abortInFlight: false)
        } else if case .reconnecting = state {
            Self.logger.info("Network restored during in-flight reconnect - restarting attempt")
            triggerImmediateRetry(abortInFlight: true)
        }
        // If we gave up, offer another chance
        else if case .manualReconnectRequired = state {
            if config.persistentRetry {
                triggerImmediateRetry(abortInFlight: false)
            } else {
                Self.logger.info("Network restored - resetting for manual reconnect")
            }
        }
    }

    // MARK: - Errors

    enum ReconnectionError: LocalizedError {
        case noHandler
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noHandler:
                return "No reconnection handler configured"
            case .cancelled:
                return "Reconnection cancelled"
            }
        }
    }
}

// MARK: - UserDefaults Extension for Config

extension ReconnectionManager.Config {

    /// Load configuration from the settings store
    static func fromUserDefaults() -> ReconnectionManager.Config {
        var config = ReconnectionManager.Config.default
        config.enabled = SettingsStore.shared.value(Settings.Connections.autoReconnectEnabled)

        // A stored 0 still falls back to the default attempt count
        let maxAttempts = SettingsStore.shared.value(Settings.Connections.autoReconnectMaxAttempts)
        if maxAttempts > 0 {
            config.maxAttempts = maxAttempts
        }

        return config
    }

    /// Save configuration to the settings store
    func saveToUserDefaults() {
        SettingsStore.shared.set(Settings.Connections.autoReconnectEnabled, enabled)
        SettingsStore.shared.set(Settings.Connections.autoReconnectMaxAttempts, maxAttempts)
    }
}
