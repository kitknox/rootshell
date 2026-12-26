//
//  TSSHSession.swift
//  rootshell
//
//  trzsz-ssh terminal session implementation
//

import Citadel
import Combine
import Foundation
import NIOCore
import NIOSSH
import os
import OSLog
import UIKit

/// trzsz-ssh terminal session
///
/// Implements the TerminalSession protocol for trzsz-ssh connections.
/// Provides:
/// - SSH-based server spawn (tsshd)
/// - QUIC transport with TLS 1.3
/// - Session persistence and resume
/// - Network roaming support
@MainActor
private struct WeakTrzszSession {
    weak var session: TrzszSession?
}

/// Completion count for the termination sweep, readable while the main run
/// loop turns.
@MainActor
private final class TerminationProgress {
    var finished = 0
}

@MainActor
final class TrzszSession: TerminalSession, MainChannelReplacing {

    // MARK: - TerminalSession Protocol

    /// The PTY for terminal I/O
    let pty: TerminalPTY

    /// Whether the session is currently running
    private(set) var isRunning: Bool = false {
        didSet { directInput.setRunning(isRunning) }
    }

    /// Prevent double-cleanup / duplicate onSessionEnd callbacks
    private var didEndSession: Bool = false

    /// Terminal output callback. Bytes are delivered off-main via
    /// `goTransport?.outputSink`; this property is kept in sync with the
    /// sink so re-binding works dynamically (matches CitadelSSHSession).
    var onOutput: (@Sendable (String) -> Void)? {
        didSet { goTransport?.outputSink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }

    /// Raw output callback (preferred)
    var onOutputData: (@Sendable (Data) -> Void)? {
        didSet { goTransport?.outputSink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }

    /// Title change callback
    var onTitleChange: ((String) -> Void)?

    /// Working directory change callback
    var onWorkingDirectoryChange: ((String) -> Void)?

    /// Bell callback
    var onBell: (() -> Void)?

    /// Session end callback
    var onSessionEnd: (() -> Void)?

    /// Session ready callback
    var onReady: (() -> Void)?

    /// Error callback
    var onError: ((Error) -> Void)?

    /// Disconnect callback for reconnection
    var onDisconnect: ((ReconnectionManager.DisconnectReason) -> Void)?

    /// tssh owns retry/resume internally. Swift must not run the generic
    /// reconnect manager because it writes status text into the terminal and
    /// can replace a Go transport that is still retrying.
    var supportsAutoReconnect: Bool { false }

    // Connection metadata
    private(set) var connectionStartTime: Date?

    var connectionInfo: ConnectionInfo? {
        guard let startTime = connectionStartTime else { return nil }
        let sshConfig = config.sshConfig
        let mode = serverInfo?.mode ?? savedCredentials?.mode
        return .trzsz(SSHConnectionInfo(
            host: sshConfig.host,
            port: sshConfig.port,
            username: sshConfig.username,
            resolvedIP: nil,
            connectedAt: startTime,
            jumpHost: sshConfig.jumpHost?.host,
            jumpPort: sshConfig.jumpHost?.port,
            keyExchangeAlgorithm: bootstrapKeyExchange,
            hostKeyAlgorithm: bootstrapHostKey,
            cipherAlgorithm: bootstrapCipher,
            macAlgorithm: bootstrapMac,
            agentForwardingEnabled: config.sshConfig.agentConfig.enabled,
            extraJumpHops: (sshConfig.extraJumpHosts ?? []).map { "\($0.host):\($0.port)" }
        ), transportMode: mode?.rawValue, transportRef: goTransport?.activeTransportRef)
    }

    // MARK: - Bootstrap SSH Crypto

    /// SSH algorithms negotiated during the bootstrap SSH session (before it closes)
    private(set) var bootstrapKeyExchange: String?
    private(set) var bootstrapHostKey: String?
    private(set) var bootstrapCipher: String?
    private(set) var bootstrapMac: String?

    /// Server auth banners (`SSH_MSG_USERAUTH_BANNER`) captured during the
    /// bootstrap SSH authentication. Drained by `consumeAuthBanners()` at the
    /// `.running` emit site for inline display, like real `ssh`.
    private var authBanners: [String] = []

    /// Returns (and clears) the server auth banners captured during the bootstrap
    /// SSH authentication, in arrival order.
    func consumeAuthBanners() -> [String] {
        let banners = authBanners
        authBanners = []
        return banners
    }

    // MARK: - Trzsz-Specific

    /// Host key validation callback — MUST be set before start() for security
    var onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?

    /// Keyboard-interactive (RFC 4256) challenge callback for the tsshd bootstrap
    /// SSH connection. Returns one response per prompt, or nil to cancel.
    var onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)?

    /// State change callback
    var onStateChange: ((TrzszSessionState) -> Void)?

    /// Set by a tmux -CC gateway's `TerminalView` when its `TmuxController` goes
    /// live. Invoked on the main actor when the server discarded buffered
    /// terminal OUTPUT on a lossy reconnect, so the gateway can perform a full
    /// surface reset + recapture. Arguments are the discarded (lines, bytes).
    var onOutputDiscarded: ((Int, Int) -> Void)?

    /// Agent approval callback — forwarded to UI
    var onAgentApprovalRequest: ((SSHAgentApprovalRequest) -> Void)?

    /// The trzsz configuration
    let config: TrzszConfig

    /// Terminal UUID for credential persistence
    var terminalId: UUID?

    /// Current session state
    private(set) var state: TrzszSessionState = .initial {
        didSet {
            // Clear the auth-banner card on user-initiated or clean teardown
            // (.disconnected / .serverShutdown) — but NOT on .failed:
            // Tailscale SSH sends its rejection reason as an auth banner
            // immediately before disconnecting, so on bootstrap-auth failure
            // the card is the only surface holding the explanation and must
            // outlive the failure. It outlives it on a countdown, not forever,
            // which is what a standalone (non-embedded) session relies on.
            switch state {
            case .disconnected, .serverShutdown:
                authBannerCardModel.clear()
            case .failed:
                authBannerCardModel.scheduleAutoDismiss()
            default:
                break
            }
            onStateChange?(state)
        }
    }

    /// Mirrors bootstrap SSH auth banners into the nonmodal per-pane card
    /// while tsshd spawn authentication is pending.
    let authBannerCardModel = SSHAuthBannerCardModel()

    /// Current latency in milliseconds
    var latencyMs: Int? {
        goTransport?.estimatedRTTMs
    }

    /// Published banner state for SwiftUI overlay (like Mosh)
    @Published private(set) var roamBannerState: TrzszRoamBannerState?

    /// Whether the transport is currently in a timeout state
    var isTimeout: Bool {
        goTransport?.isTimeout ?? false
    }

    /// Whether the Go transport currently believes it has live network
    /// contact. `state` is NOT this signal: it intentionally stays `.running`
    /// across transport drops because Go reconnects internally (see the
    /// `.disconnected` case in `transport(_:didChangeState:)`). This combines
    /// the real health views instead: the live Go-side timeout flag, the
    /// health-monitor loss timestamp (set on a long contact timeout or a
    /// `.reconnecting` transition, cleared on positive health or real inbound
    /// data), and the roam banner. Used by the tmux blackout escalation to
    /// distinguish "transport healthy yet silent" (unrecoverable stall) from
    /// "known network loss" (Go will reconnect and redeliver — keep waiting).
    /// ROOTSHELL-TMUX (id=tmux-blackout-escalation)
    var transportBelievesHealthy: Bool {
        isRunning && !isTimeout && lastNetworkLossAt == nil && roamBannerState == nil
    }

    // MARK: - Private State

    /// Go-backed transport layer (native KCP/QUIC implementation)
    private var goTransport: TrzszGoTransport? {
        didSet { directInput.setTransport(goTransport) }
    }

    /// Lock-protected input state shared between `@MainActor` (`sendInput`) and
    /// off-main fast paths (`TerminalResponsePipeline`).
    private let directInput = TrzszDirectInputState()

    /// A `tmux -CC` or herdr control gateway is LIVE on this session, so the tsshd server must KEEP
    /// pending input across a roam rather than discard it. Sticky across transport
    /// rebuilds while control mode lasts. ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
    private var controlModeKeepPendingInput = false

    /// A `tmux -CC` gateway on this session has ENDED. Suppresses the STATIC
    /// auto-start inference (`tmuxAutoEnable && .control`) on later transport
    /// rebuilds: that config says "launch tmux on connect", but a resumed session
    /// does NOT relaunch it, so without this a rebuilt transport would re-enable
    /// keep-pending for a plain shell the user configured to discard.
    /// ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
    private var controlModeEnded = false

    /// The single in-flight keep-pending-input applier, or nil when none is
    /// running. At most ONE exists: it re-reads `effectiveKeepPendingInput` on
    /// every pass, so a push arriving while it runs is absorbed rather than
    /// appended. Chaining a task per push instead would build an unbounded queue
    /// of waiters whenever a Go call stalls — and reconciles are frequent.
    /// Serialisation matters because an enable and a disable can be issued close
    /// together and the Go worker queue gives no FIFO guarantee, so without it the
    /// LAST value to land on the server is nondeterministic.
    /// ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
    private var keepPendingInputApply: Task<Void, Never>?
    /// Bounded retries for a FAILED push. Teardown issues exactly one disable and
    /// then drops the controller, so without an internal retry a transient failure
    /// would leave the server enabled for the rest of the session.
    private static let keepPendingInputMaxAttempts = 4

    /// Keep-pending-input this session should be running with right now.
    ///
    /// The auto-start term is an INFERENCE — "this connect will launch `tmux -CC`
    /// itself, so arm the server before it does" — and it holds only while that is
    /// actually true. `wasResumed` sessions skip the launch command entirely (see
    /// its use in the resume path), and `controlModeEnded` marks a gateway that has
    /// already exited to a plain shell; in both cases the config still says
    /// "auto -CC" while no control stream exists, and honouring it would override
    /// a user who asked for pending input to be discarded. A LIVE gateway is
    /// covered by `controlModeKeepPendingInput` instead, which is set from the
    /// reconcile and so does not depend on any inference.
    private var effectiveKeepPendingInput: Bool {
        if config.keepPendingInput || controlModeKeepPendingInput { return true }
        guard !controlModeEnded, !wasResumed else { return false }
        return config.sshConfig.tmuxAutoEnable && config.sshConfig.tmuxAutoMode == .control
    }

    /// Port forward manager for TSSH transport
    private var trzszPortForwardManager: TrzszPortForwardManager?

    /// Forwarder for ports started from the remote-port pill, created on
    /// demand when the connection has no configured forwards to reuse.
    private var adHocTrzszPortForwardManager: TrzszPortForwardManager?

    /// A byte stream to a Unix socket on the remote host: a stream-local
    /// channel on this session's transport.
    func dialUnixSocket(_ path: String) async throws -> any AsyncBytePipe {
        guard let transportRef = goTransport?.activeTransportRef else {
            throw TrzszError.connectionFailed("No transport for a stream-local channel")
        }
        let channel = try await TSSHCallGate.shared.dialUnix(on: transportRef, remotePath: path)
        return TrzszStreamLocalPipe(channelRef: channel, transportRef: transportRef)
    }

    /// An on-demand manager that already exists wins over the configured one,
    /// so its forwards stay findable when the configured one is rebuilt.
    func adHocForwarding(create: Bool) -> AdHocForwarding? {
        if let adHocTrzszPortForwardManager { return adHocTrzszPortForwardManager }
        if let trzszPortForwardManager { return trzszPortForwardManager }
        guard create, let transportRef = goTransport?.activeTransportRef else { return nil }
        let manager = TrzszPortForwardManager(transportRef: transportRef, config: .none)
        adHocTrzszPortForwardManager = manager
        return manager
    }

    /// SSH agent manager for agent forwarding
    private var agentManager: SSHAgentManager?
    /// Pump for `agentManager.approvalRequests`; the stream never finishes, so cancel on teardown.
    private var agentApprovalTask: Task<Void, Never>?

    /// Agent bridge (strong ref to prevent dealloc while Go holds it)
    private var agentBridge: TrzszAgentBridge?

    /// GPG agent manager for Unix-socket forwarding.
    private var gpgAgentManager: GPGAgentManager?

    /// Pump task consuming GPG approval requests. PassthroughSubject
    /// never completes, so the task only exits via cancel — done on
    /// disconnect / endSession.
    private var gpgApprovalTask: Task<Void, Never>?

    /// GPG bridge (strong ref to prevent dealloc while Go holds it).
    private var gpgStreamLocalBridge: TrzszStreamLocalBridge?

    /// Remote socket path the GPG forward is bound to, kept so we can
    /// call `DisableStreamLocalForwarding` on teardown.
    private var gpgRemoteSocketPath: String?

    /// Approval-request callback for forwarded GPG `PKSIGN` operations.
    /// Set by the view layer the same way ``onAgentApprovalRequest`` is.
    var onGPGAgentApprovalRequest: ((GPGAgentApprovalRequest) -> Void)?

    /// Companion callback fired when a previously-surfaced GPG
    /// approval request is no longer wanted (the session is tearing
    /// down). MainView removes matching entries from its approval
    /// queue so a disconnected session can't leave a stale prompt up.
    var onGPGAgentApprovalWithdrawn: ((UUID) -> Void)?

    /// Remote credential requests (`rootshell-askpass`).
    private var askpassServer: RemoteAskpassServer?
    private var askpassForwardTask: Task<Void, Never>?
    private var askpassStreamLocalBridge: TrzszStreamLocalBridge?
    private var askpassRemoteSocketPath: String?
    var onAskpassRequest: ((RemoteAskpassRequest) -> Void)?
    var onAskpassRequestWithdrawn: ((UUID) -> Void)?

    /// Disconnects the transport (sends "close" to server)
    private func disconnectTransport() {
        pendingRelay?.disconnect()
        pendingRelay = nil
        goTransport?.disconnect()
        goTransport = nil
    }

    /// Abandons the transport without sending "close" to server.
    /// Used when preserving the server session for future Attach().
    private func abandonTransport() {
        pendingRelay?.abandon()
        pendingRelay = nil
        goTransport?.abandon()
        goTransport = nil
    }

    /// Sends data through the Go transport
    private func transportSend(_ data: Data) {
        goTransport?.send(data)
    }

    /// Server info from spawn
    private var serverInfo: TrzszServerInfo?

    /// Runs one short command over THIS session's existing tsshd connection.
    ///
    /// The command is a child of the same tsshd that owns this pane's shell,
    /// which is what lets an out-of-band probe identify the pane from the
    /// process tree. Opening a separate SSH connection instead would cost an
    /// extra authentication AND land outside that tree, where nothing can
    /// identify the pane. (id=agent-project)
    func runProbeCommand(_ command: String) async throws -> Data {
        guard let goTransport else {
            throw TrzszError.connectionFailed("No transport for probe command")
        }
        return try await goTransport.runRemoteCommand(command)
    }

    /// Opens a long-lived auxiliary exec channel on this session's transport.
    /// Not subject to the one-probe slot: the channel streams for as long as
    /// the caller keeps it, and dies with the transport.
    func openExecChannel(_ command: String) async throws -> AsyncBytePipe {
        guard let goTransport else {
            throw TrzszError.connectionFailed("No transport for exec channel")
        }
        let pipe = try await goTransport.openExecChannel(command)
        if let exec = pipe as? TrzszExecPipe, let id = exec.remoteSessionID {
            noteAuxiliarySession(id: id)
            exec.onRemoteSessionEnded = { [weak self] ended in
                Task { @MainActor [weak self] in self?.forgetAuxiliarySession(id: ended) }
            }
        }
        return pipe
    }

    func openPTYChannel(_ command: String, cols: Int, rows: Int) async throws -> HerdrPTYChannel {
        guard let goTransport else {
            throw TrzszError.connectionFailed("No transport for auxiliary PTY")
        }
        let channel = try await goTransport.openPTYChannel(command, cols: cols, rows: rows)
        if let pty = channel as? HerdrTSSHPTYChannel, let id = pty.remoteSessionID {
            noteAuxiliarySession(id: id)
            await pty.setRemoteSessionEndedHandler { [weak self] ended in
                Task { @MainActor [weak self] in self?.forgetAuxiliarySession(id: ended) }
            }
        }
        return channel
    }

    /// SSH client kept alive during QUIC establishment
    /// Must be closed after QUIC connection is established
    private var spawnSSHClient: SSHClient?

    /// Jump SSH client kept alive during QUIC establishment
    private var spawnJumpClient: SSHClient?

    /// Resize requested before session became running
    private var pendingResize: TerminalPTY.TerminalSize?

    /// Whether this session was resumed from saved credentials
    private(set) var wasResumed: Bool = false

    /// Most recent moment the transport was confirmed connected to the
    /// server. Set on successful connect/attach and refreshed by
    /// `stateUpdateTask` while running. Held in memory only — persistence
    /// piggybacks on `WindowStateManager`'s autosave (via
    /// `LeafData.trzszLastConnectedAt`) to avoid keychain churn.
    private(set) var lastConnectedAt: Date?

    /// Optional deadline reference passed in via `start(...)` when this
    /// session is being restored from a saved window state. Used as the
    /// "since last alive" anchor until a newer live heartbeat is available.
    /// When neither exists, the retry loop starts its bounded window at now.
    private var restoredLastConnectedAt: Date?

    /// Session credentials for resume
    private var savedCredentials: TrzszSessionCredentials?
    private var mainChannelSwapInFlight = false
    private var relayRebuildRequested = false
    private var resumeLoopActive = false
    private var relayRecoveryTask: Task<Void, Never>?
    /// Retained across failed recovery attempts until each remote bind is acknowledged.
    private var recoveringRemoteForwards: Set<UUID> = []

    var canRebuildJumpConnection: Bool {
        !config.sshConfig.relayHops.isEmpty && savedCredentials?.relay != nil
    }

    /// Explicit action: authenticate only to the jump and keep the target PTY.
    func rebuildJumpConnection() { recoverJumpConnection(rebuild: true) }

    /// A receiver can replace the relay's active client before sending its ACK.
    /// Reclaim our saved target session when the transfer fails or is cancelled.
    func recoverAfterFailedRelayTransfer() { recoverJumpConnection(rebuild: false) }

    private func recoverJumpConnection(rebuild: Bool) {
        guard canRebuildJumpConnection, !didEndSession, !userInitiatedDisconnect else { return }
        relayRebuildRequested = relayRebuildRequested || rebuild
        guard !resumeLoopActive, relayRecoveryTask == nil, let terminalId else { return }
        goTransport?.delegate = nil
        isRunning = false
        stopPeriodicStateUpdates()
        let previousForwards = trzszPortForwardManager
        trzszPortForwardManager = nil
        adHocTrzszPortForwardManager?.stopAllForwards()
        adHocTrzszPortForwardManager = nil
        relayRecoveryTask = Task { [weak self] in
            guard let self else { return }
            defer { self.relayRecoveryTask = nil }
            if let remoteIDs = await previousForwards?.stopAllForwardsAndWait() {
                self.recoveringRemoteForwards.formUnion(remoteIDs)
            }
            guard !Task.isCancelled, !self.didEndSession, !self.userInitiatedDisconnect else { return }
            self.abandonTransport()
            switch await self.attemptResume(terminalId: terminalId, preserveCredentialsOnFailure: true) {
            case .resumed, .aborted:
                break
            case .fallback(let reason):
                guard !Task.isCancelled, !self.didEndSession, !self.userInitiatedDisconnect else { return }
                self.goTransport?.delegate = nil
                self.abandonTransport()
                self.isRunning = false
                self.state = .failed
                self.publishRoamBannerState(.connectionLost(
                    reason: "Jump recovery failed: \(reason). Saved credentials were kept; you can retry Rebuild Jump Connection."
                ))
            }
        }
    }

    private var pendingRelay: TrzszGoTransport?
    /// Saved relay hops in order; the target connects through the last.
    private var relayCredentials: [TrzszRelayCredentials] = []
    private var effectiveTransportMTU: Int?

    /// Task for periodic credential state updates
    private var stateUpdateTask: Task<Void, Never>?

    /// Task for async, off-main transport health refreshes.
    private var healthMonitorTask: Task<Void, Never>?

    /// 1 Hz ticker that re-renders the visible roam banner's "seconds since
    /// contact" counter and re-checks health. Runs ONLY while a banner is showing.
    private var bannerRefreshTask: Task<Void, Never>?

    /// Defers tssh UI-affecting state after foreground resume so SwiftUI's
    /// scene restoration can settle before disrupted transports publish.
    private var foregroundStateHoldTask: Task<Void, Never>?
    private var foregroundStateHoldUntil: Date?
    private var pendingRoamBannerStateDuringHold: TrzszRoamBannerState??
    private var isResumingFromForeground: Bool = false
    private var lastPositiveHeartbeatAt: Date?
    private var currentHeartbeatProbeStartedAt: Date?

    /// Interval for periodic state updates (30 seconds)
    private static let stateUpdateInterval: TimeInterval = 30.0

    /// Interval for the health reconciliation poll. Health transitions are
    /// pushed from Go (see `transport(_:didChangeHealthTimeout:)`); this slow
    /// poll is only a safety net for a wedged Go runtime or a transition
    /// dropped while backgrounded, so it can be far coarser than the old
    /// 1-second cadence without affecting detection latency.
    private static let healthReconcileInterval: TimeInterval = 10.0

    /// Outlasts one of Go's 1 s heartbeats, so a live link has been heard from
    /// again. Ends before the TerminalScrollView foreground banner grace.
    private static let foregroundStateHoldDuration: TimeInterval = 1.3

    /// Time to wait for an async Go heartbeat result before showing stale contact.
    private static let heartbeatResponseTimeout: TimeInterval = 5.0

    /// Silence before the banner tells the user.
    private static let bannerAfterSeconds = 3

    /// Silence before the session counts as cut off, which has the program
    /// redraw once contact is back. Apart from the banner: a slow link that
    /// lost a packet is quiet for seconds, and redrawing each time makes it
    /// slower still and disturbs what is being typed.
    private static let contactLostAfterSeconds = 7

    /// A banner that comes back this soon marks an unsteady link. It then
    /// stays until contact has been steady, rather than blinking.
    private static let unsteadyWithin: TimeInterval = 20
    /// Longer than `bannerAfterSeconds`, so the next silence finds it still up.
    private static let steadyAfter: Duration = .seconds(4)

    /// Go flagged silence. Keeps the health refresh ticker running until
    /// contact is back.
    private var contactInDoubt = false
    private var bannerClearedAt: Date?
    private var bannerClearTask: Task<Void, Never>?

    /// Initial backoff between attach retries (seconds).
    private static let resumeInitialBackoff: TimeInterval = 2.0

    /// Maximum backoff between attach retries (seconds).
    private static let resumeMaxBackoff: TimeInterval = 30.0


    /// Timestamp of most recent network loss
    private var lastNetworkLossAt: Date?

    /// Avoid repeated disconnect signals
    private var didSignalDisconnect: Bool = false

    /// Track user-initiated disconnects to avoid auto-reconnect
    private var userInitiatedDisconnect: Bool = false

    /// Suppress onSessionEnd when we're handing off to reconnection manager
    private var suppressSessionEnd: Bool = false

    /// Cancellables for network reachability observers
    private var networkChangeCancellables: Set<AnyCancellable> = []

    /// Debug label from the transport (e.g., "S1 user@host") for log tagging
    private var sessionDebugLabel: String = ""

    /// Prefix for debug log messages — uses transport label when available, falls back to display name
    private var debugPrefix: String {
        sessionDebugLabel.isEmpty ? config.displayName : sessionDebugLabel
    }

    /// Logger
    private nonisolated static let logger = Logger(
        subsystem: "com.kk2.rootshell",
        category: "TrzszSession"
    )

    // MARK: - Initialization

    /// Creates a new trzsz session
    /// - Parameters:
    ///   - config: trzsz connection configuration
    ///   - pty: Terminal PTY
    ///   - terminalId: Optional terminal UUID for credential persistence
    init(config: TrzszConfig, pty: TerminalPTY, terminalId: UUID? = nil) {
        self.config = config
        self.pty = pty
        self.terminalId = terminalId
        wireEscapeFilter()
        Self.track(self)
    }

    private func wireEscapeFilter() {
        directInput.configureHandlers(
            onEcho: { [weak self] text in
                self?.onOutput?(text)
            },
            onDisconnect: { [weak self] in
                self?.stop()
            },
            onShowConnectionInfo: { [weak self] in
                guard let self else { return }
                self.onOutput?(self.formatConnectionInfoForEcho())
            },
            onListForwards: { [weak self] in
                guard let self else { return }
                self.onOutput?(self.formatForwardsForEcho())
            }
        )
    }

    private func formatConnectionInfoForEcho() -> String {
        let ssh = config.sshConfig
        var lines: [String] = []
        lines.append("\(ssh.username)@\(ssh.host):\(ssh.port)")
        if let jump = ssh.jumpHost {
            lines.append("via: \(jump.username)@\(jump.host):\(jump.port)")
        }
        if let kex = bootstrapKeyExchange { lines.append("kex:    \(kex)") }
        if let cipher = bootstrapCipher { lines.append("cipher: \(cipher)") }
        if let mac = bootstrapMac { lines.append("mac:    \(mac)") }
        if let mode = serverInfo?.mode ?? savedCredentials?.mode {
            lines.append("transport: \(mode.rawValue)")
        }
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    private func formatForwardsForEcho() -> String {
        let forwards = config.sshConfig.portForwardConfig.forwards.filter { $0.enabled }
        guard !forwards.isEmpty else {
            return SSHEscapeFilter.noForwardsMessage()
        }
        var lines: [String] = []
        for f in forwards {
            // Report the live runtime status from the manager so a failed bind
            // or stopped forward is surfaced rather than the configured intent.
            let status = trzszPortForwardManager?.status(for: f) ?? .pending
            lines.append("  \(f.displayString)  [\(SSHEscapeFilter.describe(forwardStatus: status))]")
        }
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    // MARK: - TerminalSession Protocol Implementation

    /// Starts the trzsz session
    /// - Parameters:
    ///   - restoringFromTerminalId: If provided, attempts to resume from saved credentials first.
    ///   - restoredLastConnectedAt: For restored sessions, the autosaved
    ///     `lastConnectedAt` heartbeat from the previous run. Drives the
    ///     resume retry loop's 24h `AliveTimeout` deadline; defaults to
    ///     `nil`, in which case the loop uses live activity or starts at now.
    func start(restoringFromTerminalId: UUID? = nil, restoredLastConnectedAt: Date? = nil) async throws {
        guard !isRunning else {
            throw TrzszError.sessionAlreadyStarted
        }

        // Reset state for a fresh start
        userInitiatedDisconnect = false
        didSignalDisconnect = false
        suppressSessionEnd = false
        lastNetworkLossAt = nil
        directInput.resetEscapeFilter()
        self.restoredLastConnectedAt = restoredLastConnectedAt
        self.lastConnectedAt = nil

        let host = config.host
        Self.logger.info("Starting trzsz session to \(host)")
        ResumeDebugLogger.shared.log("[\(debugPrefix)] start(): restoringFromTerminalId=\(restoringFromTerminalId?.uuidString.prefix(8) ?? "nil"), terminalId=\(terminalId?.uuidString.prefix(8) ?? "nil")")
        state = .initial
        didEndSession = false

        // If we have a terminal ID to restore from, try resuming first
        if let restoreId = restoringFromTerminalId ?? terminalId {
            ResumeDebugLogger.shared.log("[\(debugPrefix)] Attempting resume with restoreId=\(restoreId.uuidString.prefix(8))")
            switch await attemptResume(terminalId: restoreId) {
            case .resumed:
                return  // Successfully resumed
            case .aborted:
                // User closed the tab (or the task was cancelled) during the
                // retry loop. Throw so callers don't run success-side
                // effects (history recording, response monitoring, etc.) —
                // this isn't a started session. CancellationError is the
                // canonical Swift signal for "no error happened, just stop."
                ResumeDebugLogger.shared.log("[\(debugPrefix)] Resume aborted (tab closing), throwing CancellationError")
                throw CancellationError()
            case .fallback:
                ResumeDebugLogger.shared.log("[\(debugPrefix)] Resume failed, falling through to SSH spawn")
                // Fall through to normal SSH spawn
            }
        }

        // Normal SSH spawn path
        wasResumed = false
        try await spawnAndConnect()
    }

    /// Outcome of `attemptResume`: restoration may spawn a fresh session;
    /// explicit jump recovery keeps credentials and surfaces an unavailable
    /// session as a retryable error instead.
    private enum ResumeOutcome {
        /// Successfully reattached to the server-side session.
        case resumed
        /// The retry loop was interrupted by the user closing the tab or
        /// the enclosing task being cancelled. Caller must NOT fall back.
        case aborted
        /// Resume isn't possible (no creds, expired creds, missing session
        /// id, server gone for >24h). Caller decides whether to spawn or retry.
        case fallback(reason: String)
    }

    /// Standard start() without restoration
    func start() async throws {
        try await start(restoringFromTerminalId: nil, restoredLastConnectedAt: nil)
    }

    // MARK: - Resume Logic

    /// Attempts to resume a session from saved credentials.
    ///
    /// Retries the attach indefinitely until one of:
    /// - the attach succeeds (`.resumed`);
    /// - the user closes the tab (`terminate()` flips `userInitiatedDisconnect`)
    ///   or the enclosing Task is cancelled (`.aborted`);
    /// - resume isn't possible — no creds, expired creds, missing session
    ///   id, or the gap since the last successful connection exceeds the
    ///   server's AliveTimeout (24h) (`.fallback`).
    private func attemptResume(terminalId: UUID, preserveCredentialsOnFailure: Bool = false) async -> ResumeOutcome {
        resumeLoopActive = true
        defer { resumeLoopActive = false }
        Self.logger.info("Attempting to resume trzsz session for terminal \(terminalId.uuidString)")
        ResumeDebugLogger.shared.log("[\(debugPrefix)] attemptResume: keychain lookup uuid=\(terminalId.uuidString)")

        // Load credentials from keychain (one-shot — no retry on missing creds)
        var credentials: TrzszSessionCredentials
        do {
            credentials = try KeychainManager.shared.loadTrzszSessionCredentials(terminalId: terminalId)
            Self.logger.info("Found saved credentials for terminal \(terminalId.uuidString): \(credentials.displayName), age=\(credentials.age)")
        } catch {
            Self.logger.info("No saved credentials for terminal \(terminalId.uuidString): \(error.localizedDescription)")
            ResumeDebugLogger.shared.log("[\(debugPrefix)] NO CREDENTIALS FOUND: \(error.localizedDescription)")
            return .fallback(reason: "Saved session credentials could not be loaded")
        }

        relayCredentials = credentials.relayChain
        effectiveTransportMTU = credentials.transportMTU ?? credentials.relayChain.last?.targetMTU
        let credHost = credentials.host
        let credPort = credentials.udpPort
        let credMode = credentials.mode.rawValue
        let credAge = credentials.age
        let credHasProxyKey = credentials.proxyKey != nil
        let credClientId = credentials.clientId
        let credServerId = credentials.serverId
        ResumeDebugLogger.shared.log("[\(debugPrefix)] Credentials loaded: host=\(credHost), port=\(credPort), mode=\(credMode), age=\(credAge), hasProxyKey=\(credHasProxyKey), clientId=\(credClientId), serverId=\(credServerId)")

        // Reference time for the 24h server-side AliveTimeout window.
        // Prefer the latest confirmed heartbeat, including activity since
        // restoration. When absent (first launch after upgrade, or app was
        // killed before the first window-state autosave), treat it as
        // "unknown" and anchor on `now` so the retry loop gets a fair
        // shot at confirming the server's liveness instead of evicting a
        // long-lived session purely on `credentials.createdAt`. Falsely
        // assuming alive for at most 24h is bounded; falsely declaring
        // dead is irreversible (credentials get deleted).
        var lastAlive = TrzszResumeActivity.latestConfirmedActivity(
            restored: restoredLastConnectedAt,
            connected: lastConnectedAt,
            heartbeat: lastPositiveHeartbeatAt,
            fallback: Date()
        )

        // Up-front expiry check: if the server's AliveTimeout window is
        // already blown, the attachable server has exited — don't bother.
        if Date().timeIntervalSince(lastAlive) > TrzszSessionCredentials.maxAge {
            Self.logger.info("Resume failed: server AliveTimeout window elapsed before retry")
            ResumeDebugLogger.shared.log("[\(debugPrefix)] EXPIRED up-front: age=\(credAge), lastAlive=\(lastAlive)")
            state = .resumeFallback(reason: "Session credentials expired")
            if !preserveCredentialsOnFailure {
                try? KeychainManager.shared.deleteTrzszSessionCredentials(terminalId: terminalId)
            }
            return .fallback(reason: "Session credentials expired")
        }

        // Require saved sessionID for attach (no point retrying — it'll never appear)
        guard let savedSessionID = credentials.sessionID else {
            Self.logger.warning("Resume failed: no saved sessionID")
            ResumeDebugLogger.shared.log("[\(debugPrefix)] NO SESSION ID in credentials")
            state = .resumeFallback(reason: "No saved session ID")
            if !preserveCredentialsOnFailure {
                try? KeychainManager.shared.deleteTrzszSessionCredentials(terminalId: terminalId)
            }
            return .fallback(reason: "No saved session ID")
        }

        // Restore bootstrap SSH algorithms from credentials (once — they don't change between retries)
        self.bootstrapKeyExchange = credentials.bootstrapKeyExchange
        self.bootstrapHostKey = credentials.bootstrapHostKey
        self.bootstrapCipher = credentials.bootstrapCipher
        self.bootstrapMac = credentials.bootstrapMac

        state = .resumingSession(host: credentials.host, port: credentials.udpPort)

        var currentClientId = credentials.clientId
        var backoff = Self.resumeInitialBackoff
        #if !CHINA_BUILD
        let wakeOnTailnet: Bool = {
            let routing = TailnetRouting.shared
            guard routing.state.enabled else { return false }
            if let firstRelayHost = credentials.relayChain.first?.host {
                if routing.requiresEngine(for: firstRelayHost) { return true }
                if let jumpHost = config.sshConfig.jumpHost?.host,
                   routing.requiresEngine(for: jumpHost) {
                    return true
                }
                return false
            }
            return routing.requiresEngine(for: credentials.host)
                || routing.requiresEngine(for: config.sshConfig.host)
        }()
        #else
        let wakeOnTailnet = false
        #endif

        while true {
            if userInitiatedDisconnect {
                ResumeDebugLogger.shared.log("[\(debugPrefix)] retry loop exited: userInitiatedDisconnect")
                return .aborted
            }
            if Task.isCancelled {
                ResumeDebugLogger.shared.log("[\(debugPrefix)] retry loop exited: task cancelled")
                return .aborted
            }

            lastAlive = TrzszResumeActivity.latestConfirmedActivity(
                restored: restoredLastConnectedAt,
                connected: lastConnectedAt,
                heartbeat: lastPositiveHeartbeatAt,
                fallback: lastAlive
            )
            if Date().timeIntervalSince(lastAlive) > TrzszSessionCredentials.maxAge {
                Self.logger.info("Resume retry loop: server AliveTimeout window elapsed, giving up")
                ResumeDebugLogger.shared.log("[\(debugPrefix)] EXPIRED during retry loop (>24h since last connection)")
                if !preserveCredentialsOnFailure {
                    try? KeychainManager.shared.deleteTrzszSessionCredentials(terminalId: terminalId)
                }
                state = .resumeFallback(reason: "Saved session expired")
                return .fallback(reason: "Saved session expired")
            }

            if relayRebuildRequested {
                relayRebuildRequested = false
                let wakeGenBeforeRebuild = TSSHTransportWaker.shared.generation
                #if !CHINA_BUILD
                let tailnetGenBeforeRebuild = TailnetInAppEngine.shared.runningGeneration
                let tailnetWasDownBeforeRebuild = wakeOnTailnet && !TailnetGo.isRunning
                #else
                let tailnetGenBeforeRebuild: UInt64 = 0
                let tailnetWasDownBeforeRebuild = false
                #endif
                do {
                    let rebuilt = try await TrzszSpawnHelper.rebuildRelay(
                        config: config, onHostKeyValidation: onHostKeyValidation,
                        onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
                    let requiredMTU = credentials.transportMTU ?? credentials.relayChain.last?.targetMTU ?? config.mtu
                    guard let tail = rebuilt.credentials.last, tail.targetMTU >= requiredMTU else {
                        rebuilt.transport.disconnect()
                        throw TrzszError.connectionFailed("The new jump connection cannot carry this session's saved packet size.")
                    }
                    if userInitiatedDisconnect || Task.isCancelled {
                        rebuilt.transport.disconnect()
                        return .aborted
                    }
                    // The target keeps its saved packet size.
                    var chain = rebuilt.credentials
                    chain[chain.count - 1] = TrzszRelayCredentials(host: tail.host, serverInfo: tail.serverInfo,
                                                                   mtu: tail.mtu, targetMTU: requiredMTU, connectTimeoutSec: tail.connectTimeoutSec)
                    pendingRelay = rebuilt.transport
                    relayCredentials = chain
                    credentials.relayChain = chain
                    credentials.transportMTU = requiredMTU
                    effectiveTransportMTU = requiredMTU
                } catch {
                    publishRoamBannerState(.connectionLost(reason: error.localizedDescription))
                    let wokeEarly = await sleepCancellable(
                        seconds: backoff,
                        wakeGenBeforeAttempt: wakeGenBeforeRebuild,
                        wakeOnTailnetReady: wakeOnTailnet,
                        tailnetRunningGenBeforeAttempt: tailnetGenBeforeRebuild,
                        tailnetWasDownBeforeAttempt: tailnetWasDownBeforeRebuild
                    )
                    if wokeEarly { backoff = Self.resumeInitialBackoff }
                    continue
                }
            }

            // Each new connection must use a different ClientID (per upstream guidance).
            // Skip 0 since that's the "attachable mode, generate one" sentinel.
            let nextClientId = currentClientId &+ 1
            let effectiveClientId = nextClientId == 0 ? 1 : nextClientId

            // Persist BEFORE the Go transport sees this ID. The server records it
            // on receipt and rejects any future Attach with a smaller-or-equal
            // serial. We must not let the transport see this ID unless it is
            // already durable — otherwise a process kill after send-but-before-
            // save reproduces the same "old_serial=X, new_serial=Y" rejection
            // this code is here to prevent.
            var pendingCredentials = credentials
            pendingCredentials.clientId = effectiveClientId

            var persisted = false
            var lastPersistError: Error?
            for attempt in 1...3 {
                do {
                    try KeychainManager.shared.saveTrzszSessionCredentials(
                        pendingCredentials,
                        terminalId: terminalId
                    )
                    persisted = true
                    ResumeDebugLogger.shared.log("[\(debugPrefix)] persisted clientId=\(effectiveClientId) before Attach (attempt \(attempt))")
                    break
                } catch {
                    lastPersistError = error
                    let errDesc = error.localizedDescription
                    Self.logger.warning("Keychain save attempt \(attempt)/3 failed for clientId=\(effectiveClientId): \(errDesc)")
                    ResumeDebugLogger.shared.log("[\(debugPrefix)] CLIENTID PERSIST attempt \(attempt)/3 FAILED: \(errDesc)")
                    if attempt < 3 {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
            }

            // The retry sleep above is a cancellation/user-close window — if the
            // tab was closed or the task was cancelled during that 100ms,
            // honor it before proceeding (whether to connect or to fall back).
            // Cancellation wins over fallback so we don't spawn a fresh session
            // for a tab the user has already left.
            if userInitiatedDisconnect {
                ResumeDebugLogger.shared.log("[\(debugPrefix)] retry loop exited after persist sleep: userInitiatedDisconnect")
                return .aborted
            }
            if Task.isCancelled {
                ResumeDebugLogger.shared.log("[\(debugPrefix)] retry loop exited after persist sleep: task cancelled")
                return .aborted
            }

            if !persisted {
                let errDesc = lastPersistError?.localizedDescription ?? "unknown error"
                Self.logger.error("Refusing to send clientId=\(effectiveClientId) to server — Keychain persist failed 3x: \(errDesc)")
                ResumeDebugLogger.shared.log("[\(debugPrefix)] FALLBACK: cannot persist clientId, refusing to advance server serial")
                if !preserveCredentialsOnFailure {
                    try? KeychainManager.shared.deleteTrzszSessionCredentials(terminalId: terminalId)
                }
                state = .resumeFallback(reason: "Cannot persist session state")
                return .fallback(reason: "Cannot persist session state")
            }

            // Save committed — safe to advance the in-memory tracker and let
            // the Go transport see this ID.
            currentClientId = effectiveClientId
            savedCredentials = pendingCredentials

            var serverInfo = pendingCredentials.toServerInfo()
            serverInfo.clientId = effectiveClientId

            ResumeDebugLogger.shared.log("[\(debugPrefix)] connectGoTransport: host=\(credHost), port=\(credPort), clientId=\(effectiveClientId), sessionID=\(savedSessionID)")

            // Set wasResumed BEFORE connectGoTransport so that onReady
            // (fired inside connectGoTransport) sees it and skips the launch command.
            wasResumed = true

            let wakeGenBeforeAttempt = TSSHTransportWaker.shared.generation
            #if !CHINA_BUILD
            let tailnetRunningGenBeforeAttempt = TailnetInAppEngine.shared.runningGeneration
            let tailnetWasDownBeforeAttempt = wakeOnTailnet && !TailnetGo.isRunning
            #else
            let tailnetRunningGenBeforeAttempt: UInt64 = 0
            let tailnetWasDownBeforeAttempt = false
            #endif

            do {
                try await connectGoTransport(
                    host: credentials.host,
                    serverInfo: serverInfo,
                    connectOnly: true
                )

                guard let transport = goTransport else {
                    throw TrzszError.connectionFailed("No transport after connect")
                }
                let initialSize = pendingResize ?? pty.windowSize
                let cols = Int(initialSize.cols > 0 ? initialSize.cols : 80)
                let rows = Int(initialSize.rows > 0 ? initialSize.rows : 24)
                // Both the jiggle below and tsshd's own attach-time redraw
                // make the remote repaint; a BEL in that repaint is our
                // own echo, not news, and neither is the agent state the
                // rebuilt screen classifies to. Panes inherit via
                // `parentUUID`.
                TerminalBellSuppressor.suppress(
                    terminalId, for: TerminalBellSuppressor.forcedRedraw)
                TerminalBellSuppressor.suppressRebuild(terminalId)
                try await transport.attachToSession(
                    sessionID: savedSessionID,
                    cols: cols,
                    rows: rows
                )
                try Task.checkCancellation()
                guard !userInitiatedDisconnect, !didEndSession else { return .aborted }
                pendingResize = nil

                // Await/serialize the redraw steps in the transport. Two
                // independent tasks could deliver the temporary size last.
                transport.resize(cols: cols, rows: rows, forceRedraw: true)

                // Post-connection setup (mirrors connectGoTransport's non-connectOnly path)
                isRunning = true
                connectionStartTime = Date()
                markHeartbeatPositive()
                state = .running(latencyMs: nil)

                var updatedCredentials = credentials
                updatedCredentials.clientId = effectiveClientId
                updatedCredentials.sessionID = transport.sessionID
                try? KeychainManager.shared.saveTrzszSessionCredentials(
                    updatedCredentials,
                    terminalId: terminalId
                )
                savedCredentials = updatedCredentials

                // Whatever this session's previous run left running: the
                // shell came back through Attach above, but an auxiliary
                // channel has no such path and would linger for the life of
                // the server.
                await reapAbandonedAuxiliarySessions()

                await startConfiguredPortForwards(on: transport)
                try Task.checkCancellation()
                guard !userInitiatedDisconnect, !didEndSession else { return .aborted }
                startPeriodicStateUpdates()
                onReady?()

                ResumeDebugLogger.shared.log("[\(debugPrefix)] RESUME SUCCESS via Attach: mode=\(credMode), sessionID=\(savedSessionID)")
                Self.logger.info("trzsz session resumed via Attach to session \(savedSessionID)")
                return .resumed

            } catch {
                wasResumed = false
                Self.logger.warning("Resume attempt failed (will retry): \(error.localizedDescription)")
                ResumeDebugLogger.shared.log("[\(debugPrefix)] RETRY after failure: \(error.localizedDescription), backoff=\(backoff)s")
                abandonTransport()
                if credentials.relay != nil {
                    publishRoamBannerState(.connectionLost(reason: "Jump relay unavailable. Retry or rebuild the jump connection."))
                }
                // Keep credentials and stay in .resumingSession — server may still be alive.

                let wokeEarly = await sleepCancellable(
                    seconds: backoff,
                    wakeGenBeforeAttempt: wakeGenBeforeAttempt,
                    wakeOnTailnetReady: wakeOnTailnet,
                    tailnetRunningGenBeforeAttempt: tailnetRunningGenBeforeAttempt,
                    tailnetWasDownBeforeAttempt: tailnetWasDownBeforeAttempt
                )
                if wokeEarly {
                    ResumeDebugLogger.shared.log("[\(debugPrefix)] RETRY woken early")
                    backoff = Self.resumeInitialBackoff
                } else {
                    backoff = min(backoff * 2, Self.resumeMaxBackoff)
                }
            }
        }
    }

    /// Sleeps for the given duration in 500ms slices, returning early when
    /// the user closes the tab, the enclosing task is cancelled, the app comes
    /// back, the network changes, or (when `wakeOnTailnetReady` is set) in-app
    /// Tailscale transitions to `Running`. Returns `true` when one of the last
    /// three ended it, or happened during the attempt before it.
    @discardableResult
    private func sleepCancellable(
        seconds: TimeInterval,
        wakeGenBeforeAttempt: UInt64,
        wakeOnTailnetReady: Bool = false,
        tailnetRunningGenBeforeAttempt: UInt64 = 0,
        tailnetWasDownBeforeAttempt: Bool = false
    ) async -> Bool {
        if TSSHTransportWaker.shared.generation != wakeGenBeforeAttempt { return true }
        #if !CHINA_BUILD
        if wakeOnTailnetReady,
           TailnetInAppEngine.shared.runningGeneration != tailnetRunningGenBeforeAttempt
            || (tailnetWasDownBeforeAttempt && TailnetGo.isRunning) {
            return true
        }
        #endif
        @MainActor final class WakeFlag { var woken = false }
        let wakeFlag = WakeFlag()
        let sleepTask = Task { @MainActor in
            let sliceNs: UInt64 = 500_000_000
            var remainingNs = UInt64(max(0, seconds) * 1_000_000_000)
            while remainingNs > 0 {
                if userInitiatedDisconnect || Task.isCancelled { return }
                let chunk = min(remainingNs, sliceNs)
                try? await Task.sleep(nanoseconds: chunk)
                remainingNs -= chunk
            }
        }
        var wakeNames = [TSSHTransportWaker.didWakeNotification]
        #if !CHINA_BUILD
        if wakeOnTailnetReady { wakeNames.append(TailnetInAppEngine.didBecomeRunningNotification) }
        #endif
        let observers = wakeNames.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    wakeFlag.woken = true
                    sleepTask.cancel()
                }
            }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        await withTaskCancellationHandler {
            await sleepTask.value
        } onCancel: {
            sleepTask.cancel()
        }
        return wakeFlag.woken
    }

    // MARK: - SSH Spawn Path

    /// Spawns tsshd via SSH and connects using QUIC
    private func spawnAndConnect() async throws {
        do {
            // Phase 1: Resolve hostname
            let connectionHost = try await TrzszSpawnHelper.connectionHost(for: config)

            Self.logger.info("Resolved address: \(connectionHost)")

            // Phase 2: Spawn tsshd via SSH (keeping connection open)
            state = .spawningServer
            let (serverInfo, sshClient, jumpClient) = try await spawnTsshd(resolvedHost: connectionHost)

            // Store SSH clients - will be closed after QUIC connects
            self.spawnSSHClient = sshClient
            self.spawnJumpClient = jumpClient
            self.serverInfo = serverInfo

            Self.logger.info("tsshd spawned on port \(serverInfo.port), mode=\(serverInfo.mode.rawValue), connecting...")

            // Phase 3: Connect via native Go transport
            let execCommand = config.sshConfig.effectiveExecCommand
            try await connectGoTransport(host: connectionHost, serverInfo: serverInfo, execCommand: execCommand)

        } catch let error as TrzszError {
            state = .failed
            await closeSpawnSSHClients()
            Self.logger.error("trzsz session failed: \(error.localizedDescription)")
            onError?(error)
            throw error
        } catch let error as ManagedCertificateError {
            // A cancelled/failed inline certificate sign-in during the tsshd SSH
            // bootstrap. Preserve the typed error (don't flatten it into an opaque
            // sshConnectionFailed) so the retry layer classifies it as permanent.
            state = .failed
            await closeSpawnSSHClients()
            onError?(error)
            throw error
        } catch {
            state = .failed
            await closeSpawnSSHClients()
            let trzszError = TrzszError.sshConnectionFailed(reason: error.localizedDescription)
            Self.logger.error("trzsz session failed: \(error.localizedDescription)")
            onError?(trzszError)
            throw trzszError
        }
    }

    /// Spawns tsshd directly via SSH and returns server info
    /// SSH connection is kept open - caller must close after QUIC connects
    private func spawnTsshd(resolvedHost: String) async throws -> (TrzszServerInfo, SSHClient, SSHClient?) {
        let result = try await TrzszSpawnHelper.spawnTsshd(
            config: config,
            resolvedHost: resolvedHost,
            interactive: true,
            onHostKeyValidation: onHostKeyValidation,
            onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge,
            authBannerObserver: authBannerCardModel.makeBufferObserver(
                hostLabel: config.sshConfig.host
            )
        )

        // Capture bootstrap SSH algorithms from spawn
        self.bootstrapKeyExchange = result.sshKeyExchange
        self.bootstrapHostKey = result.sshHostKey
        self.bootstrapCipher = result.sshCipher
        self.bootstrapMac = result.sshMac

        // Capture server auth banners for inline display at `.running`.
        self.authBanners = result.authBanners

        pendingRelay = result.relayTransport
        relayCredentials = result.relayCredentials
        effectiveTransportMTU = result.targetMTU
        return (result.serverInfo, result.sshClient, result.jumpClient)
    }

    /// Closes the SSH clients used for spawning
    private func closeSpawnSSHClients() async {
        pendingRelay?.disconnect()
        pendingRelay = nil
        if let client = spawnSSHClient {
            Self.logger.debug("Closing spawn SSH client")
            try? await client.close()
            spawnSSHClient = nil
        }
        if let jump = spawnJumpClient {
            Self.logger.debug("Closing spawn jump SSH client")
            try? await jump.close()
            spawnJumpClient = nil
        }
    }

    /// Tell the Go transport to KEEP pending input across a roam (not discard it).
    /// Called when this session is (or becomes) a tmux -CC or herdr control gateway — the control
    /// stream needs input preserved. Covers manually-typed `tmux -CC` (auto-start
    /// already forces it at connect via `isControlMode`). OUTPUT stays in discard
    /// mode (no back pressure); a lossy output discard is recovered by a full
    /// surface reset instead. Idempotent; safe before the transport connects.
    func enableControlModeKeepPendingInput() {
        // Sticky for the SESSION, not just the current transport. Without this a
        // rebuilt transport (resume / re-attach) is constructed with
        // `keepPendingInput` false for a MANUALLY-typed `tmux -CC` — only
        // auto-start sets `isControlMode` — and the gateway silently reverts to
        // discard-input-on-reconnect. tsshd then swallows every client write
        // after a roam until its 8-byte marker appears, and since the marker only
        // rides on real input while a resyncing viewer sends nothing, the resync
        // probe is buffered forever and control mode never recovers.
        // ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
        controlModeKeepPendingInput = true
        controlModeEnded = false
        pushKeepPendingInput()
    }

    /// The `tmux -CC` or herdr control gateway on this session has ended: drop the override and put
    /// the transport back on the CONFIGURED behaviour. Without this the plain
    /// shell that replaces the gateway keeps replaying input typed during an
    /// outage even when the user asked for it to be discarded, and every later
    /// transport rebuild inherits the override. Idempotent.
    /// ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
    func disableControlModeKeepPendingInput() {
        controlModeKeepPendingInput = false
        controlModeEnded = true
        pushKeepPendingInput()
    }

    /// Drive the live transport to `effectiveKeepPendingInput`, retrying a failed
    /// push and coalescing concurrent requests into the one running worker.
    /// ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
    private func pushKeepPendingInput() {
        // Coalesce: the running worker re-reads the intent, so it will pick this
        // change up itself. This is what keeps per-reconcile enables from piling
        // up behind a stalled Go call.
        guard keepPendingInputApply == nil else { return }
        keepPendingInputApply = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self, let transport = self.goTransport else { break }
                // Re-read every pass: a newer intent supersedes the one we were
                // started for, and `connect()` applies it to a transport built later.
                let desired = self.effectiveKeepPendingInput
                if await transport.applyKeepPendingInput(desired) {
                    failures = 0
                    // Settled, unless the intent moved while we were awaiting.
                    if self.effectiveKeepPendingInput == desired { break }
                    continue
                }
                failures += 1
                guard failures < Self.keepPendingInputMaxAttempts else {
                    ResumeDebugLogger.shared.log(
                        "[\(self.sessionDebugLabel)] keep-pending-input=\(desired) GAVE UP after \(failures) attempts")
                    break
                }
                try? await Task.sleep(for: .seconds(Double(failures)))
            }
            self?.keepPendingInputApply = nil
        }
    }

    /// Connects to tsshd via native Go transport (preferred)
    /// Uses the Go implementation for both KCP and QUIC protocols
    private func connectGoTransport(
        host: String,
        serverInfo: TrzszServerInfo,
        execCommand: String? = nil,
        connectOnly: Bool = false
    ) async throws {
        let modeStr = serverInfo.mode.rawValue
        state = serverInfo.mode == .kcp
            ? .establishingKCP(host: host, port: serverInfo.port)
            : .establishingQUIC(host: host, port: serverInfo.port)

        Self.logger.info("Connecting via Go \(modeStr) transport to \(host):\(serverInfo.port)")

        // tmux -CC over tssh: KEEP pending INPUT across a roam (input is
        // low-volume and not a back-pressure source), but let the server DISCARD
        // pending OUTPUT on reconnect. Keeping output made the server's forwarder
        // block in waitUntilReconnected() and stall the PTY (back pressure). A
        // lossy output discard is detected (DiscardNotifier) and recovered with a
        // full tmux -CC surface reset (ghostty_surface_tmux_reset) instead.
        // `effectiveKeepPendingInput` folds in all three sources: the user setting,
        // a LIVE gateway (covers a manually-typed `tmux -CC`, which the static
        // config cannot see), and the auto-start config — the last suppressed once
        // control mode has ended, since a rebuilt transport does not relaunch tmux.
        // ROOTSHELL-TMUX (id=tmux-keep-pending-rebind)
        if pendingRelay == nil, !relayCredentials.isEmpty {
            pendingRelay = try await TrzszSpawnHelper.resumeRelay(relayCredentials)
        }
        if !config.sshConfig.relayHops.isEmpty && pendingRelay == nil {
            throw TrzszError.connectionFailed("Jump relay credentials are missing; direct fallback is disabled.")
        }
        let transport = try TrzszGoTransport(
            host: host,
            port: serverInfo.port,
            serverInfo: serverInfo,
            mtu: effectiveTransportMTU ?? config.mtu,
            connectTimeoutSec: config.connectTimeoutSec,
            keepPendingInput: effectiveKeepPendingInput,
            displayName: config.sshConfig.displayName,
            terminalUUID: terminalId,
            terminalType: config.sshConfig.effectiveTerminalType,
            relayTransport: pendingRelay
        )
        transport.delegate = self
        // Wire the byte path before connect() so any output from a fast
        // session start lands in the session's existing callbacks.
        transport.outputSink.update(onOutput: onOutput, onOutputData: onOutputData)
        // Terminal output, tmux -CC gateways included, keeps parsing while
        // the app processes in the background.
        transport.setBackgroundWriteThrough(true)
        self.goTransport = transport
        self.sessionDebugLabel = transport.debugLabel

        do {
            try await transport.connect()
            try Task.checkCancellation()
            pendingRelay = nil // gate now owns the target → relay lifetime
        } catch {
            transport.abandon()
            pendingRelay?.abandon()
            pendingRelay = nil
            throw error
        }

        // Transport connected - safe to close SSH
        Self.logger.info("Go \(modeStr) connected, closing SSH session")
        await closeSpawnSSHClients()

        // Set up agent forwarding if enabled
        let agentEnabled = config.sshConfig.agentConfig.enabled
        if agentEnabled {
            let manager = SSHAgentManager(
                config: config.sshConfig.agentConfig,
                remoteHost: config.sshConfig.host,
                sessionName: config.displayName
            )
            self.agentManager = manager

            // Forward approval requests to UI
            agentApprovalTask?.cancel()
            agentApprovalTask = Task { @MainActor [weak self] in
                for await request in manager.approvalRequests {
                    self?.onAgentApprovalRequest?(request)
                }
            }

            let bridge = TrzszAgentBridge(agentManager: manager)
            self.agentBridge = bridge
            try await transport.enableAgentForwardingAsync(callback: bridge)
            Self.logger.info("Agent forwarding enabled for trzsz session")
        }

        // GPG agent forwarding (Unix-socket forward via TSSHD's generic
        // Listen() API — see TrzszStreamLocalBridge for the full
        // explanation). Independent of SSH agent forwarding; both can
        // be enabled simultaneously. A GPG-forwarding failure must
        // never prevent the terminal from opening — every early-exit
        // path below falls through to the shell/exec setup that
        // follows this block.
        if config.sshConfig.gpgAgentConfig.enabled {
            if let transportRef = transport.activeTransportRef {
                let gpgManager = GPGAgentManager(
                    config: config.sshConfig.gpgAgentConfig,
                    remoteHost: config.sshConfig.host,
                    sessionName: config.displayName,
                    onWithdrawal: { [weak self] requestID in
                        Task { @MainActor [weak self] in
                            self?.onGPGAgentApprovalWithdrawn?(requestID)
                        }
                    }
                )
                self.gpgAgentManager = gpgManager

                // Single-publisher pump for incoming requests.
                // Withdrawals ride the GPGAgentManager.onWithdrawal
                // closure passed at init — synchronous, survives pump
                // cancellation.
                gpgApprovalTask = Task { @MainActor [weak self] in
                    for await request in gpgManager.approvalRequestPublisher.values {
                        self?.onGPGAgentApprovalRequest?(request)
                    }
                }

                // Probe the remote for UID/HOME so `{UID}` and
                // `{HOME}` in the configured path resolve to the
                // actual remote values, not a hardcoded guess. The
                // probe goes over a fresh TSSHD session — cheap, and
                // happens once per session. Probe failure is non-
                // fatal: terminal startup continues without GPG
                // forwarding (the user can re-enable it via the
                // connection editor after fixing the cause).
                let configuredPath = config.sshConfig.gpgAgentConfig.remoteSocketPath
                let resolvedPathOpt: String?
                do {
                    let resolution = try await GPGRemotePathResolver.resolve(
                        path: configuredPath,
                        usingTrzsz: transport
                    )
                    resolvedPathOpt = resolution.path
                    if resolution.substituted {
                        Self.logger.info("GPG forward path probed: '\(configuredPath)' → '\(resolution.path)' (remote UID \(resolution.remoteUID ?? "?"))")
                    }
                } catch {
                    let host = self.config.sshConfig.host
                    Self.logger.warning("GPG forward path probe failed for \(host): \(error.localizedDescription). Continuing without GPG forwarding.")
                    self.gpgAgentManager = nil
                    resolvedPathOpt = nil
                }

                // Only proceed with the forward request if the probe
                // succeeded. `if let` here (rather than `guard ...
                // return`) so a probe failure leaves the outer
                // session-bringup flow intact — `start()` continues
                // to the shell/exec setup that follows this block.
                if let resolvedPath = resolvedPathOpt {
                let gpgBridge = TrzszStreamLocalBridge(transportRef: transportRef) { pipe in
                    await gpgManager.serve(stream: pipe)
                }
                self.gpgStreamLocalBridge = gpgBridge
                self.gpgRemoteSocketPath = resolvedPath

                do {
                    try await transport.enableStreamLocalForwardingAsync(
                        remotePath: resolvedPath,
                        callback: gpgBridge
                    )
                    Self.logger.info("GPG agent forwarding enabled for trzsz session at \(resolvedPath)")
                } catch {
                    // Typical failure modes — same diagnostic shape
                    // as the Citadel path so users see one consistent
                    // message regardless of transport:
                    //   * `bind: no such file or directory` — the
                    //     directory containing the socket path
                    //     doesn't exist on the remote. macOS users
                    //     should use ~/.gnupg/S.gpg-agent.extra;
                    //     Linux users on a non-1000 UID should swap
                    //     the literal 1000 for their UID.
                    //   * `AllowStreamLocalForwarding` set to `no`/
                    //     `local` in sshd_config rejects the request
                    //     before bind is even attempted.
                    let detail = error.localizedDescription
                    let path = resolvedPath
                    Self.logger.warning("""
                    GPG agent forwarding failed to enable for \(path): \(detail)
                    Common causes: (1) `\(path)` parent directory doesn't exist on the \
                    remote — run `mkdir -p $(dirname '\(path)')` once; (2) sshd has \
                    `AllowStreamLocalForwarding no` (or `local`) in sshd_config.
                    """)
                    self.gpgAgentManager = nil
                    self.gpgStreamLocalBridge = nil
                    self.gpgRemoteSocketPath = nil
                }
                }  // end if-let resolvedPath
            } else {
                Self.logger.warning("GPG agent forwarding requested but no transport ref available; continuing without it")
            }
        }

        if config.sshConfig.askpassConfig.enabled, let transportRef = transport.activeTransportRef {
            startAskpassForwarding(transport: transport, transportRef: transportRef)
        }

        // When connectOnly, the caller will handle session setup (e.g. Attach)
        guard !connectOnly else { return }

        // Open session with PTY
        Self.logger.info("Opening Go transport session stream")
        let initialSize = pendingResize ?? pty.windowSize
        let cols = Int(initialSize.cols > 0 ? initialSize.cols : 80)
        let rows = Int(initialSize.rows > 0 ? initialSize.rows : 24)

        try await transport.openSessionStream(cols: cols, rows: rows, execCommand: execCommand, agentEnabled: agentEnabled)
        pendingResize = nil

        // When using exec (e.g. tmux), the process may read the PTY size before
        // dimensions fully propagate. Send a WindowChange after a brief delay to
        // trigger SIGWINCH, forcing the process to re-read the correct size.
        if execCommand != nil {
            Task { @MainActor [weak self, weak transport] in
                try? await Task.sleep(for: .milliseconds(10))
                guard let self, let transport, self.goTransport === transport else { return }
                self.synchronizeTerminalSize(forceRedraw: true)
            }
        }

        isRunning = true
        connectionStartTime = Date()
        markHeartbeatPositive()
        state = .running(latencyMs: nil)

        // Save credentials for future resume
        if let terminalId = terminalId {
            Self.logger.info("Saving credentials for terminal \(terminalId.uuidString)")
            saveCredentials(serverInfo: serverInfo, host: host, terminalId: terminalId)
        } else {
            Self.logger.warning("Cannot save credentials: terminalId is nil")
        }

        Self.logger.info("trzsz session started via Go \(modeStr)")
        startPeriodicStateUpdates()
        onReady?()

        await startConfiguredPortForwards(on: transport)
    }

    /// Swaps the main PTY for one running `execCommand`. The old session has to
    /// close first, so a failed open or one that never shows `readyMarker`
    /// reopens the pane on `fallbackCommand`.
    func replaceMainChannel(execCommand: String, fallbackCommand: String, readyMarker: Data) async throws {
        guard isRunning, !userInitiatedDisconnect, !didEndSession, !mainChannelSwapInFlight,
              let transport = goTransport else {
            throw MainChannelSwapError.unavailable
        }
        mainChannelSwapInFlight = true
        defer { mainChannelSwapInFlight = false }
        let size = pty.windowSize
        let cols = Int(size.cols > 0 ? size.cols : 80)
        let rows = Int(size.rows > 0 ? size.rows : 24)
        let agentEnabled = config.sshConfig.agentConfig.enabled
        do {
            try await transport.replaceSessionStream(
                cols: cols, rows: rows, execCommand: execCommand, readyMarker: readyMarker, agentEnabled: agentEnabled
            )
        } catch {
            Self.logger.warning("Main session swap failed: \(error.localizedDescription)")
            if goTransport === transport {
                do {
                    try await transport.openSessionStream(cols: cols, rows: rows, execCommand: fallbackCommand, agentEnabled: agentEnabled)
                    recordMainSessionID(transport.sessionID)
                } catch {
                    // No main session is left, so end the pane rather than leave it dead.
                    Self.logger.error("Reopening the replaced session failed: \(error.localizedDescription)")
                    endSession(shouldDeleteCredentials: true, shouldCloseTransport: true, emitSessionEnd: true)
                }
            }
            throw error
        }
        guard goTransport === transport else { throw MainChannelSwapError.unavailable }
        pendingResize = nil
        recordMainSessionID(transport.sessionID)
        // Same SIGWINCH nudge as the first open: the exec'd program may read the size early.
        Task { @MainActor [weak self, weak transport] in
            try? await Task.sleep(for: .milliseconds(10))
            guard let self, let transport, self.goTransport === transport else { return }
            self.synchronizeTerminalSize(forceRedraw: true)
        }
    }

    /// Points resume at the main session that replaced the saved one.
    private func recordMainSessionID(_ id: UInt64?) {
        guard var credentials = savedCredentials, credentials.sessionID != id else { return }
        credentials.sessionID = id
        persist(credentials, reason: "main session swap")
    }

    /// Run after either opening a new PTY or attaching an existing one.
    private func startConfiguredPortForwards(on transport: TrzszGoTransport) async {
        guard !Task.isCancelled, !userInitiatedDisconnect, !didEndSession,
              goTransport === transport else { return }
        if config.sshConfig.portForwardConfig.hasActiveForwards,
           let pfManager = transport.makePortForwardManager(
               config: config.sshConfig.portForwardConfig,
               recoveringRemoteForwards: recoveringRemoteForwards
           ) {
            pfManager.onForwardError = { forward, error in
                Self.logger.error("Port forward \(forward.displayString) failed: \(error.localizedDescription)")
            }
            pfManager.onForwardStatusChange = { [weak self, weak pfManager] forward, status in
                guard let self, let pfManager, self.trzszPortForwardManager === pfManager else { return }
                if status == .active { self.recoveringRemoteForwards.remove(forward.id) }
            }
            self.trzszPortForwardManager = pfManager
            await pfManager.startAllForwards()
            if Task.isCancelled || userInitiatedDisconnect || didEndSession || goTransport !== transport {
                pfManager.stopAllForwards()
                if trzszPortForwardManager === pfManager { trzszPortForwardManager = nil }
            }
        }
    }

    // MARK: - Credential Persistence

    /// Saves session credentials to Keychain
    private func saveCredentials(serverInfo: TrzszServerInfo, host: String, terminalId: UUID) {
        var credentials = TrzszSessionCredentials(
            serverInfo: serverInfo,
            host: host,
            terminalId: terminalId,
            displayName: config.displayName,
            bootstrapKeyExchange: bootstrapKeyExchange,
            bootstrapHostKey: bootstrapHostKey,
            bootstrapCipher: bootstrapCipher,
            bootstrapMac: bootstrapMac
        )
        // Save the session ID for future Attach() after app restart
        credentials.sessionID = goTransport?.sessionID
        credentials.relayChain = relayCredentials
        credentials.transportMTU = effectiveTransportMTU ?? config.mtu
        self.savedCredentials = credentials

        ResumeDebugLogger.shared.log("[\(debugPrefix)] saveCredentials: uuid=\(terminalId.uuidString.prefix(8)), host=\(host), port=\(serverInfo.port)")
        do {
            try KeychainManager.shared.saveTrzszSessionCredentials(credentials, terminalId: terminalId)
            ResumeDebugLogger.shared.log("[\(debugPrefix)] saveCredentials SUCCESS")
            Self.logger.info("Saved trzsz credentials for terminal \(terminalId.uuidString)")
        } catch {
            ResumeDebugLogger.shared.log("[\(debugPrefix)] saveCredentials FAILED: \(error.localizedDescription)")
            Self.logger.warning("Failed to save trzsz credentials: \(error.localizedDescription)")
        }
    }

    /// Deletes session credentials from Keychain
    private func deleteCredentials() {
        guard let terminalId = terminalId else { return }

        do {
            try KeychainManager.shared.deleteTrzszSessionCredentials(terminalId: terminalId)
            Self.logger.info("Deleted trzsz credentials for terminal \(terminalId.uuidString)")
        } catch {
            Self.logger.warning("Failed to delete trzsz credentials: \(error.localizedDescription)")
        }
    }

    /// Starts periodic state updates
    private func startPeriodicStateUpdates() {
        guard terminalId != nil else { return }

        setupNetworkChangeObserver()

        // Cancel existing tasks
        stateUpdateTask?.cancel()
        healthMonitorTask?.cancel()

        // Credential state updates (less frequent). This intentionally does
        // not use idle time as proof of failure: health polling is async and
        // may be delayed or absent if Go is stalled, so lack of a fresh sample
        // is not a reliable disconnect signal for an idle but usable session.
        stateUpdateTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.stateUpdateInterval * 1_000_000_000))
                guard let strongSelf = self, strongSelf.isRunning else { break }
                guard let transport = strongSelf.goTransport,
                      transport.state.isConnected,
                      let lastPositive = strongSelf.lastPositiveHeartbeatAt,
                      Date().timeIntervalSince(lastPositive) < 60 else {
                    continue
                }
                strongSelf.lastConnectedAt = lastPositive
            }
        }

        // Reconciliation only: timeout/recovery edges are pushed from Go's
        // heartbeat checker, so this loop no longer needs to tick every
        // second — it just periodically re-syncs the cached activity stamp
        // in case a push was missed (Go wedged, or a transition landed
        // while backgrounded).
        healthMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.healthReconcileInterval * 1_000_000_000))
                guard let strongSelf = self, strongSelf.isRunning else { break }
                guard !Ghostty.isAppBackgroundedAtomic else { continue }
                strongSelf.requestHealthRefresh()
                strongSelf.updateHeartbeatTimeoutBanner()
            }
        }
    }

    /// Stops all periodic update tasks
    private func stopPeriodicStateUpdates() {
        stateUpdateTask?.cancel()
        stateUpdateTask = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        bannerRefreshTask?.cancel()
        bannerRefreshTask = nil
        foregroundStateHoldTask?.cancel()
        foregroundStateHoldTask = nil
        foregroundStateHoldUntil = nil
        pendingRoamBannerStateDuringHold = nil
        currentHeartbeatProbeStartedAt = nil
        contactInDoubt = false
        clearRoamBanner()
    }

    /// The server was heard from: the banner goes, at once unless the link
    /// has been coming and going.
    private func contactDidReturn() {
        guard roamBannerState != nil else {
            // One still held back by the foreground hold must not appear later.
            publishRoamBannerState(nil)
            return
        }
        guard let bannerClearedAt, Date().timeIntervalSince(bannerClearedAt) < Self.unsteadyWithin else {
            clearRoamBanner()
            return
        }
        guard bannerClearTask == nil else { return }
        bannerClearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.steadyAfter)
            guard let self, !Task.isCancelled else { return }
            self.clearRoamBanner()
        }
    }

    /// There is something to show again: a clear on its way is off.
    private func keepRoamBanner() {
        bannerClearTask?.cancel()
        bannerClearTask = nil
    }

    private func clearRoamBanner() {
        keepRoamBanner()
        if roamBannerState != nil { bannerClearedAt = Date() }
        publishRoamBannerState(nil)
    }

    private var isForegroundStateHeld: Bool {
        guard let until = foregroundStateHoldUntil else { return false }
        return Date() < until
    }

    private func publishRoamBannerState(_ state: TrzszRoamBannerState?) {
        guard !Ghostty.isAppBackgroundedAtomic, !isForegroundStateHeld else {
            pendingRoamBannerStateDuringHold = .some(state)
            return
        }
        // BISECT GATE 1: suppress roam-banner publishes during the post-
        // foreground quiet window. Toggle via BisectFlags.gate1_publishRoamBannerState.
        // If the SwiftUI wedge stops reproducing when this is in place, the
        // @Published roamBannerState fan-out (Combine sink in
        // TerminalScrollView → MoshRoamBannerHostView) is the cause. Buffer
        // the state so the existing pendingRoamBannerStateDuringHold /
        // foregroundStateHold flush path can replay it after the window
        // closes.
        if BisectFlags.gate1_publishRoamBannerState && Ghostty.isInResumeQuietWindowAtomic {
            pendingRoamBannerStateDuringHold = .some(state)
            LifecycleDebugLogger.shared.bumpSuppression("gate1_roamBanner")
            return
        }
        // Skip republishing an unchanged value — the healthy path used to
        // write nil over nil once a second, firing objectWillChange into the
        // TerminalScrollView Combine sink each time for no visible change.
        if roamBannerState != state {
            roamBannerState = state
        }
        syncBannerRefreshTicker()
    }

    /// Keeps a 1 Hz counter-refresh task alive exactly while a roam banner is
    /// visible. The ticker re-renders "seconds since contact" locally from the
    /// wall clock, with zero work while the session is healthy. It also asks
    /// Go for fresh health: Go pushes a recovery only for a timeout it flagged
    /// itself, so a banner raised from an old stamp would otherwise linger.
    /// While contact is in doubt with no banner up it runs for that alone.
    private func syncBannerRefreshTicker() {
        guard roamBannerState != nil || contactInDoubt else {
            bannerRefreshTask?.cancel()
            bannerRefreshTask = nil
            return
        }
        guard bannerRefreshTask == nil else { return }
        bannerRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.isRunning, !Task.isCancelled else { return }
                guard !Ghostty.isAppBackgroundedAtomic else { continue }
                self.requestHealthRefresh()
                guard let banner = self.roamBannerState else { continue }
                let lastContact = self.lastPositiveHeartbeatAt
                    ?? self.lastConnectedAt
                    ?? self.connectionStartTime
                    ?? Date()
                let seconds = max(1, Int(Date().timeIntervalSince(lastContact)))
                if banner.reconnecting {
                    self.publishRoamBannerState(
                        .reconnecting(attempt: banner.reconnectAttempt, secondsSinceContact: seconds))
                } else if banner.secondsSinceContact > 0 {
                    self.publishRoamBannerState(.timeout(secondsSinceContact: seconds))
                }
            }
        }
    }

    private func startForegroundStateHold() {
        foregroundStateHoldTask?.cancel()
        foregroundStateHoldUntil = Date().addingTimeInterval(Self.foregroundStateHoldDuration)
        goTransport?.holdCallbackEvents()

        foregroundStateHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.foregroundStateHoldDuration))
            // The gate opens only once every session's backlog has drained.
            // Giving up here would leave health updates ignored for good.
            while !Task.isCancelled, Ghostty.isAppBackgroundedAtomic {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, !Task.isCancelled else { return }
            self.foregroundStateHoldUntil = nil
            self.isResumingFromForeground = false
            guard self.isRunning else { return }
            if let pending = self.pendingRoamBannerStateDuringHold {
                self.pendingRoamBannerStateDuringHold = nil
                if self.roamBannerState != pending {
                    self.roamBannerState = pending
                }
                self.syncBannerRefreshTicker()
            }
            self.goTransport?.flushBackgroundedCallbacks()
            self.synchronizeTerminalSize(forceRedraw: true)
            self.requestHealthRefresh()
            self.updateHeartbeatTimeoutBanner()
            self.startPeriodicStateUpdates()
        }
    }

    private func markHeartbeatPositive() {
        // Roaming keeps the same PTY, but the phone's layout may have changed
        // while disconnected. Retry pending sizes even when the dimensions
        // equal the last attempted (but failed) WindowChange.
        synchronizeTerminalSize(forceRedraw: lastNetworkLossAt != nil)
        let now = Date()
        lastPositiveHeartbeatAt = now
        lastConnectedAt = now
        currentHeartbeatProbeStartedAt = nil
        if contactInDoubt {
            contactInDoubt = false
            syncBannerRefreshTicker()
        }
    }

    /// Nothing heard for `seconds`: tell the user, count a long one as an
    /// outage, and keep checking.
    private func noteSilence(seconds: Int) {
        contactInDoubt = true
        if seconds >= Self.contactLostAfterSeconds, lastNetworkLossAt == nil {
            lastNetworkLossAt = Date()
            didSignalDisconnect = false
        }
        if seconds >= Self.bannerAfterSeconds {
            currentHeartbeatProbeStartedAt = nil
            keepRoamBanner()
            publishRoamBannerState(.timeout(secondsSinceContact: seconds))
        } else {
            syncBannerRefreshTicker()
        }
    }

    private func requestHealthRefresh() {
        guard goTransport != nil, !Ghostty.isAppBackgroundedAtomic else { return }
        if goTransport?.requestActivityRefresh() == true || currentHeartbeatProbeStartedAt == nil {
            currentHeartbeatProbeStartedAt = Date()
        }
    }

    private func updateHeartbeatTimeoutBanner() {
        guard isRunning,
              !Ghostty.isAppBackgroundedAtomic,
              !isResumingFromForeground,
              currentHeartbeatProbeStartedAt != nil else {
            return
        }

        let now = Date()
        guard let started = currentHeartbeatProbeStartedAt,
              now.timeIntervalSince(started) >= Self.heartbeatResponseTimeout else {
            return
        }

        let lastContact = lastPositiveHeartbeatAt ?? lastConnectedAt ?? connectionStartTime ?? started
        let seconds = max(1, Int(now.timeIntervalSince(lastContact)))
        if lastNetworkLossAt == nil {
            lastNetworkLossAt = started
            didSignalDisconnect = false
        }
        publishRoamBannerState(.timeout(secondsSinceContact: seconds))
    }

    // MARK: - Network Change Handling

    private func setupNetworkChangeObserver() {
        removeNetworkChangeObserver()

        NetworkReachabilityMonitor.shared.connectivityLost
            .sink { [weak self] in
                guard let self = self, self.isRunning else { return }
                guard !Ghostty.isAppBackgroundedAtomic, !self.isResumingFromForeground else { return }
                Self.logger.info("Network connectivity lost for Trzsz session")
                self.lastNetworkLossAt = Date()
                self.didSignalDisconnect = false
                if self.state.isConnected, !Ghostty.isAppBackgroundedAtomic, !self.isForegroundStateHeld {
                    self.state = .roaming(previousNetwork: "network lost")
                }
            }
            .store(in: &networkChangeCancellables)

        NetworkReachabilityMonitor.shared.connectivityRestored
            .sink { [weak self] in
                guard let self = self, self.isRunning else { return }
                guard !Ghostty.isAppBackgroundedAtomic, !self.isResumingFromForeground else { return }
                Self.logger.info("Network connectivity restored for Trzsz session")
                // A path is not contact: the banner stays until the server
                // answers, which this refresh or Go's recovery reports.
                // `TSSHTransportWaker` has the transport check its path.
                self.requestHealthRefresh()
            }
            .store(in: &networkChangeCancellables)

        NetworkReachabilityMonitor.shared.connectionTypeChanged
            .sink { [weak self] newType in
                guard let self = self, self.isRunning else { return }
                guard !Ghostty.isAppBackgroundedAtomic, !self.isResumingFromForeground else { return }
                Self.logger.info("Network type changed for Trzsz session: \(newType.description)")
                self.lastNetworkLossAt = Date()
                self.didSignalDisconnect = false
                if self.state.isConnected, !Ghostty.isAppBackgroundedAtomic, !self.isForegroundStateHeld {
                    self.state = .roaming(previousNetwork: "network change")
                }
            }
            .store(in: &networkChangeCancellables)
    }

    private func removeNetworkChangeObserver() {
        networkChangeCancellables.forEach { $0.cancel() }
        networkChangeCancellables.removeAll()
    }

    private func handleTransportDisconnect(reason: ReconnectionManager.DisconnectReason, error: Error) {
        guard !didSignalDisconnect, !userInitiatedDisconnect else { return }
        didSignalDisconnect = true
        suppressSessionEnd = onDisconnect != nil

        state = .disconnected
        // The banner is purely SwiftUI overlay state; skip the @Published
        // write while the resume gate is up so we don't pile on scene updates.
        // The periodic tick (after the gate drops) will recompute banner state
        // from the current transport health.
        if !Ghostty.isAppBackgroundedAtomic {
            keepRoamBanner()
            publishRoamBannerState(.connectionLost(reason: reason.description))
        }

        if let onDisconnect = onDisconnect {
            onDisconnect(reason)
        } else {
            onError?(error)
        }
    }

    // MARK: - Input/Output

    /// Sends input data to the session
    func sendInput(_ data: Data) {
        directInput.send(data)
    }

    // MARK: - Typing prediction

    /// The link is slow enough that typing prediction should judge typed
    /// input by the heartbeat (`TSSHPredictionReceipts`) rather than by
    /// timing. KCP only: over QUIC the heartbeat has a stream of its own.
    private(set) var predictsByHeartbeat = false
    private var predictionLinkReadAt: ContinuousClock.Instant?
    private static let heartbeatAboveMs: Int64 = 400
    private static let timingBelowMs: Int64 = 250

    /// Typing goes on over this session: keep `predictsByHeartbeat` current.
    func refreshPredictionLink() {
        guard let goTransport, goTransport.mode == .kcp, let ref = goTransport.activeTransportRef else {
            predictsByHeartbeat = false
            return
        }
        guard predictionLinkReadAt.map({ $0.duration(to: .now) >= .seconds(1) }) ?? true else { return }
        predictionLinkReadAt = .now
        Task { [weak self] in
            guard let stats = await TSSHCallGate.shared.transportStats(ref) else { return }
            guard let self, self.goTransport?.activeTransportRef == ref else { return }
            if stats.srttMs >= Self.heartbeatAboveMs {
                self.predictsByHeartbeat = true
            } else if stats.srttMs <= Self.timingBelowMs {
                self.predictsByHeartbeat = false
            }
        }
    }

    /// Calls back once all input this session was given so far has been
    /// written to the transport.
    func whenInputIsWritten(_ done: @escaping @Sendable () -> Void) {
        goTransport?.whenSent(done)
    }

    /// When the newest answered heartbeat was sent (CLOCK_UPTIME_RAW).
    func lastAnsweredHeartbeat() async -> UInt64? {
        guard let ref = goTransport?.activeTransportRef else { return nil }
        let sentMs = await TSSHCallGate.shared.lastActiveTimeMs(ref)
        guard sentMs > 0 else { return nil }
        let age = max(0, Int64(Date().timeIntervalSince1970 * 1000) - sentMs)
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return now - min(UInt64(age) * 1_000_000, now)
    }

    /// Returns a `@Sendable` sink that runs `SSHEscapeFilter` and hands bytes
    /// straight to `TrzszGoTransport`'s FIFO send pipeline without hopping
    /// through `@MainActor`. Used by `TerminalResponsePipeline` for
    /// Ghostty-encoded keys, terminal query replies, and tmux -CC gateways.
    nonisolated func makeNonisolatedInputSink() -> @Sendable (Data) -> Void {
        let input = directInput
        return { data in
            input.send(data)
        }
    }

    /// Sets the terminal size
    func setSize(_ size: TerminalPTY.TerminalSize) throws {
        pty.windowSize = size

        guard isRunning, goTransport != nil else {
            pendingResize = size
            return
        }

        sendResize(width: size.cols, height: size.rows)
    }

    private func synchronizeTerminalSize(forceRedraw: Bool) {
        guard isRunning, !isResumingFromForeground, !Ghostty.isAppBackgroundedAtomic,
              let transport = goTransport else { return }
        let size = pty.windowSize
        if forceRedraw, let terminalId {
            TerminalBellSuppressor.suppress(terminalId, for: TerminalBellSuppressor.forcedRedraw)
            TerminalBellSuppressor.suppressRebuild(terminalId)
        }
        transport.resize(cols: Int(size.cols), rows: Int(size.rows), forceRedraw: forceRedraw)
    }

    /// Sends a resize command to the server
    private func sendResize(width: UInt16, height: UInt16) {
        // Use native resize for Go transport
        if let go = goTransport {
            go.resize(cols: Int(width), rows: Int(height))
            return
        }

        // tsshd uses a control message format for resize (Swift fallback)
        // Format: [0x02][width:2][height:2]
        var data = Data()
        data.append(0x02)  // Resize command
        data.append(UInt8(width >> 8))
        data.append(UInt8(width & 0xFF))
        data.append(UInt8(height >> 8))
        data.append(UInt8(height & 0xFF))

        transportSend(data)
    }

    // MARK: - Session Control

    /// Stops the trzsz session
    func stop() {
        Self.logger.info("Stopping trzsz session")
        ResumeDebugLogger.shared.log("[\(debugPrefix)] stop() called — will delete credentials")

        userInitiatedDisconnect = true
        suppressSessionEnd = false
        state = .disconnected
        authBanners = []
        endSession(shouldDeleteCredentials: true, shouldCloseTransport: true, emitSessionEnd: true)
    }

    /// Terminates the session for user-initiated tab close.
    /// Sends "close" to server and deletes credentials.
    /// Does NOT emit onSessionEnd (caller handles tab removal).
    func terminate() {
        Self.logger.info("Terminating trzsz session (user-initiated close)")
        ResumeDebugLogger.shared.log("[\(debugPrefix)] terminate() called — will delete credentials and close transport")

        userInitiatedDisconnect = true
        suppressSessionEnd = true
        state = .disconnected
        endSession(shouldDeleteCredentials: true, shouldCloseTransport: true, emitSessionEnd: false)
    }

    /// Stops the session without deleting credentials or emitting onSessionEnd.
    /// Used by scene teardown when preserving the remote session for later resume.
    func stopForReconnect() {
        Self.logger.info("Stopping trzsz session while preserving credentials")

        userInitiatedDisconnect = false
        suppressSessionEnd = true
        state = .disconnected
        endSession(shouldDeleteCredentials: false, shouldCloseTransport: false, emitSessionEnd: false)
    }

    /// Detaches the session because the user transferred it to another device
    /// via Continuity Handoff. The peer has already called Attach() and ack'd,
    /// so we must release local state without telling tsshd to close — the
    /// server-side PTY has to keep running for the peer.
    ///
    /// - Abandons the UDP transport silently (no "close" frame to tsshd).
    /// - Deletes our keychain credentials so a future launch on this device
    ///   doesn't race the peer for the same sessionID.
    /// - Suppresses onSessionEnd; the transfer coordinator drives leaf removal
    ///   directly so we don't recursively re-enter closeTab.
    func detachForTransfer() {
        Self.logger.info("Detaching trzsz session for nearby-device transfer")
        ResumeDebugLogger.shared.log("[\(debugPrefix)] detachForTransfer() — peer attached, releasing local state")

        userInitiatedDisconnect = true
        suppressSessionEnd = true
        state = .disconnected
        endSession(shouldDeleteCredentials: true, shouldCloseTransport: false, emitSessionEnd: false)
    }

    /// Cancels a receiver-side transfer attach before it becomes the owner
    /// of the server-side session. This must not send a close frame to
    /// tsshd, because the originator may still be running the session.
    func cancelTransferAttach() {
        Self.logger.info("Cancelling trzsz transfer attach")
        ResumeDebugLogger.shared.log("[\(debugPrefix)] cancelTransferAttach() - abandoning receiver attach")

        userInitiatedDisconnect = true
        suppressSessionEnd = true
        state = .disconnected
        endSession(shouldDeleteCredentials: true, shouldCloseTransport: false, emitSessionEnd: false)
    }

    /// Common session teardown.
    ///
    /// `shouldCloseTransport` controls whether we send tsshd a "close" channel
    /// message (true → server tears the PTY down; false → server keeps it
    /// alive subject to AliveTimeout, which is what resume and transfer-out
    /// both rely on). It used to be tied to `shouldDeleteCredentials`, but
    /// transfer-out needs the (delete creds, abandon transport) combination.
    private func endSession(
        shouldDeleteCredentials: Bool,
        shouldCloseTransport: Bool,
        emitSessionEnd: Bool
    ) {
        guard !didEndSession else { return }
        didEndSession = true
        relayRecoveryTask?.cancel()
        relayRecoveryTask = nil

        stopPeriodicStateUpdates()
        removeNetworkChangeObserver()

        trzszPortForwardManager?.stopAllForwards()
        trzszPortForwardManager = nil
        adHocTrzszPortForwardManager?.stopAllForwards()
        adHocTrzszPortForwardManager = nil

        agentApprovalTask?.cancel()
        agentApprovalTask = nil
        agentManager = nil
        agentBridge?.close()
        agentBridge = nil

        // Tear down GPG stream-local forward before the transport
        // closes. If the transport is already gone, the Go-side
        // forwarder gets cleaned up by closeAllStreamLocal in
        // Transport.Close — this just disables it cleanly when the
        // transport is still alive.
        if let path = gpgRemoteSocketPath, let transport = goTransport {
            let pathCopy = path
            Task { await transport.disableStreamLocalForwardingAsync(remotePath: pathCopy) }
        }
        // Drain pending approvals FIRST so onWithdrawal fires for
        // each in-flight request before we stop the pump. Withdrawals
        // are delivered via the synchronous callback path now, so
        // ordering is documentation-only — but match the Citadel
        // teardown shape so future changes can't reintroduce the
        // dropped-withdrawal bug if either side switches back to a
        // pump-only flow.
        gpgAgentManager?.cancelPendingApprovals()
        gpgApprovalTask?.cancel()
        gpgApprovalTask = nil
        gpgAgentManager = nil
        gpgStreamLocalBridge = nil
        gpgRemoteSocketPath = nil

        stopAskpassForwarding()

        if shouldCloseTransport {
            disconnectTransport()
        } else {
            abandonTransport()
        }
        isRunning = false

        if shouldDeleteCredentials {
            deleteCredentials()
        }

        if emitSessionEnd && !suppressSessionEnd {
            onSessionEnd?()
        }
    }

    /// Notifies the session that its tab visibility changed
    func setTabVisible(_ visible: Bool) {
        // Could throttle updates when not visible
    }

    /// Cancel periodic tasks on background. Cancel the agent bridge in-flight
    /// Tasks too — a goroutine parked on a denied agent request is the most
    /// reliable way to wedge the Go runtime, and a wedged Go runtime must not
    /// be touched by Swift foreground-resume work.
    func pauseForBackground() {
        Self.logger.info("Trzsz pauseForBackground: cancelling periodic tasks")
        stateUpdateTask?.cancel()
        stateUpdateTask = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        foregroundStateHoldTask?.cancel()
        foregroundStateHoldTask = nil
        foregroundStateHoldUntil = nil
        pendingRoamBannerStateDuringHold = nil
        isResumingFromForeground = false
        currentHeartbeatProbeStartedAt = nil
        agentBridge?.cancelInFlightTasks()
    }

    /// Re-arm periodic tasks on foreground.
    func resumeForForeground() {
        guard isRunning else { return }
        Self.logger.info("Trzsz resumeForForeground: deferring tssh foreground work")
        isResumingFromForeground = true
        startForegroundStateHold()
    }

    /// Drain this session's buffered Go-thread output to the terminal NOW
    /// (controlled, called from main while the global background atomic is
    /// still true). Used by MainViewLifecycle's chunked resume to spread the
    /// per-session flushes across runloop ticks before opening the gate, so
    /// 10 sessions don't all fire `outputSink.emit` simultaneously when the
    /// atomic flips. Safe to call multiple times — drain returns nil when
    /// the buffer is empty.
    @discardableResult
    func flushBackgroundedOutputEarly() -> Bool {
        // Deliver a backgrounded output discard (server-side tsshd discard or
        // local background-buffer overflow) BEFORE the first drained chunk. The
        // core's read thread consumes the reset ahead of any bytes written
        // after the reset call returns (id=termio-tmux-reset-barrier), so the
        // gapped bytes are dropped as resync pre-marker noise, never parsed.
        goTransport?.deliverPendingDiscardIfAny()
        return goTransport?.flushBackgroundedOutputForForegroundReplay() ?? false
    }

    func flushBackgroundedOutputFully() {
        // Catches discards accumulated between this session's early-drain tick
        // and the foreground gate flip. Take-and-clear makes repeats free.
        goTransport?.deliverPendingDiscardIfAny()
        goTransport?.flushBackgroundedOutput()
    }

    // MARK: - Remote credential requests

    /// Runs in the background so the remote setup round-trip never delays
    /// the shell. Failures are logged and leave the session untouched.
    private func startAskpassForwarding(transport: TrzszGoTransport, transportRef: TSSHTransportRef) {
        stopAskpassForwarding()
        let server = RemoteAskpassServer(
            remoteHost: config.sshConfig.host,
            remotePort: config.sshConfig.port,
            remoteUser: config.sshConfig.username,
            sessionName: config.displayName,
            onRequest: { [weak self] request in
                guard let handler = self?.onAskpassRequest else { return request.completion(nil) }
                handler(request)
            },
            onWithdrawal: { [weak self] id in self?.onAskpassRequestWithdrawn?(id) }
        )
        askpassServer = server

        let socketID = RemoteAskpassSetup.socketID(paneToken: terminalId?.uuidString)
        let host = config.sshConfig.host
        askpassForwardTask = Task { @MainActor [weak self] in
            do {
                let path = try await RemoteAskpassSetup.prepare(socketID: socketID, usingTrzsz: transport)
                guard !Task.isCancelled, let self else { return }
                let bridge = TrzszStreamLocalBridge(transportRef: transportRef) { pipe in
                    await server.serve(stream: pipe)
                }
                self.askpassStreamLocalBridge = bridge
                self.askpassRemoteSocketPath = path
                try await transport.enableStreamLocalForwardingAsync(remotePath: path, callback: bridge)
                Self.logger.info("Credential request socket enabled for \(host) at \(path)")
            } catch {
                Self.logger.warning("""
                Credential request forwarding failed for \(host): \(error.localizedDescription). \
                Check that sshd allows `AllowStreamLocalForwarding`.
                """)
                self?.askpassStreamLocalBridge = nil
                self?.askpassRemoteSocketPath = nil
            }
        }
    }

    private func stopAskpassForwarding() {
        askpassForwardTask?.cancel()
        askpassForwardTask = nil
        if let path = askpassRemoteSocketPath, let transport = goTransport {
            Task { await transport.disableStreamLocalForwardingAsync(remotePath: path) }
        }
        askpassServer?.shutdown()
        askpassServer = nil
        askpassStreamLocalBridge = nil
        askpassRemoteSocketPath = nil
    }
}

// MARK: - TrzszGoTransport.Delegate

extension TrzszSession: TrzszGoTransportDelegate {
    func transport(_ transport: TrzszGoTransport, didChangeHealthTimeout isTimeout: Bool) {
        guard let currentTransport = goTransport,
              transport === currentTransport,
              isRunning,
              !isResumingFromForeground,
              !Ghostty.isAppBackgroundedAtomic else {
            return
        }

        if isTimeout {
            noteSilence(seconds: transport.secondsSinceLastActivity)
        } else {
            if lastNetworkLossAt != nil || roamBannerState != nil {
                Self.logger.info("tssh heartbeat recovered, clearing roam banner")
            }
            markHeartbeatPositive()
            lastNetworkLossAt = nil
            didSignalDisconnect = false
            contactDidReturn()
        }
    }

    func transportDidRefreshHealth(_ transport: TrzszGoTransport) {
        guard let currentTransport = goTransport,
              transport === currentTransport,
              isRunning,
              !isResumingFromForeground,
              !Ghostty.isAppBackgroundedAtomic,
              let snapshot = transport.activitySnapshot else {
            return
        }

        if snapshot.isTimeout {
            noteSilence(seconds: snapshot.secondsSinceActivity)
        } else {
            if lastNetworkLossAt != nil || roamBannerState != nil {
                Self.logger.info("tssh health refreshed, clearing roam banner")
            }
            markHeartbeatPositive()
            lastNetworkLossAt = nil
            didSignalDisconnect = false
            contactDidReturn()
        }
    }

    func transport(_ transport: TrzszGoTransport, didChangeState transportState: TrzszGoTransport.State) {
        guard transport === goTransport,
              !Ghostty.isAppBackgroundedAtomic, !isResumingFromForeground else { return }

        switch transportState {
        case .connected:
            // Transport authentication finishes before the PTY is opened or
            // attached. Publishing .running here releases the restore gate too
            // early and can apply the alternate-screen trailer twice. The
            // open/attach path publishes .running once the session is ready.
            guard isRunning else { return }
            synchronizeTerminalSize(forceRedraw: true)

        case .disconnected:
            // Don't end session on disconnect - Go transport handles reconnection internally
            // The banner will show timeout status via health monitoring
            if isRunning && !userInitiatedDisconnect {
                Self.logger.info("Transport disconnected, waiting for reconnection...")
                // Don't change state or end session - let Go transport reconnect
            }

        case .failed(let reason):
            // Go has given up. Surface the terminal error instead of replacing
            // the transport from Swift.
            if isRunning && !userInitiatedDisconnect {
                Self.logger.error("Transport failed: \(reason)")
                handleTransportDisconnect(reason: .error(reason), error: TrzszError.transportDisconnected(reason: reason))
            }

        case .connecting:
            break

        case .reconnecting:
            // Go transport is reconnecting - update banner
            Self.logger.info("Transport reconnecting...")
            if lastNetworkLossAt == nil {
                lastNetworkLossAt = Date()
                didSignalDisconnect = false
            }
            if !Ghostty.isAppBackgroundedAtomic {
                let seconds = goTransport?.secondsSinceLastActivity ?? 0
                keepRoamBanner()
                publishRoamBannerState(.reconnecting(attempt: 1, secondsSinceContact: seconds))
            }
        }
    }

    /// Coalesced "data has arrived" notification. Bytes are delivered off-main
    /// via `transport.outputSink` (see `GoOutputCallbackBridge.onOutput`); this
    /// hook fires at most once per main-actor turn no matter how many chunks
    /// landed, so the per-chunk cost stays out of the resume hot path.
    func transportDidReceiveData(_ transport: TrzszGoTransport) {
        guard !Ghostty.isAppBackgroundedAtomic, !isResumingFromForeground else { return }

        // Real output is the only Swift-side proof that the session is alive.
        // Clear any stale loss/reconnect/last-contact banner immediately.
        markHeartbeatPositive()
        if lastNetworkLossAt != nil || roamBannerState != nil {
            lastNetworkLossAt = nil
            didSignalDisconnect = false
            contactDidReturn()
        }
    }

    func transport(_ transport: TrzszGoTransport, didEncounterError error: Error) {
        guard !Ghostty.isAppBackgroundedAtomic, !isResumingFromForeground else { return }

        Self.logger.error("Go transport error (output loop likely stopped): \(error.localizedDescription)")
        // When we get a transport error, it typically means the Go output forwarding
        // loop has exited. Even if UDP reconnects, we won't receive output anymore.
        // Treat as disconnect so reconnection manager can recover
        handleTransportDisconnect(reason: .error(error.localizedDescription), error: error)
    }

    func transport(_ transport: TrzszGoTransport, didExitWithCode exitCode: Int) {
        guard !Ghostty.isAppBackgroundedAtomic, !isResumingFromForeground else { return }

        // OnExit fires only when the server successfully sends the exit code over a
        // live connection (io.EOF on stdout stream). Connection loss fires OnError
        // (non-EOF read error), not OnExit. Safe to close transport and delete
        // credentials — the session is definitively over.
        ResumeDebugLogger.shared.log("[\(debugPrefix)] didExitWithCode(\(exitCode)): shell exited, closing transport")
        if exitCode == 0 {
            Self.logger.info("Session exited gracefully")
            state = .disconnected
        } else {
            Self.logger.warning("Session exited with code \(exitCode)")
            state = .failed
        }
        endSession(shouldDeleteCredentials: true, shouldCloseTransport: true, emitSessionEnd: true)
    }

    func transport(_ transport: TrzszGoTransport, didDiscardOutputLines lines: Int, bytes: Int) {
        // A lossy server-side OUTPUT discard: forward to whoever owns this session
        // (a tmux -CC gateway TerminalView), which triggers a full surface reset +
        // recapture. Pure signal — the controller owns debounce + recovery.
        if let onOutputDiscarded {
            onOutputDiscarded(lines, bytes)
        } else {
            // The screen is missing output: have the program draw it again.
            synchronizeTerminalSize(forceRedraw: true)
        }
    }
}

// MARK: - Convenience Factory

extension TrzszSession {
    /// Creates a trzsz session from an SSH configuration
    static func create(
        sshConfig: SSHConfig,
        pty: TerminalPTY,
        terminalId: UUID? = nil
    ) -> TrzszSession {
        let trzszConfig = TrzszConfig(sshConfig: sshConfig, transportMode: .preferred)
        return TrzszSession(config: trzszConfig, pty: pty, terminalId: terminalId)
    }
}

// MARK: - Continuity Transfer

extension TrzszSession {
    static func transferAttachClientId(after clientId: UInt64) -> UInt64 {
        let nextClientId = clientId &+ 1
        return nextClientId == 0 ? 1 : nextClientId
    }

    /// Snapshots whatever credentials the live session currently has so the
    /// originator can ship them to a nearby device. Returns nil when the
    /// session hasn't yet received a sessionID from the server (Attach is
    /// impossible without one).
    func exportCredentialsForTransfer() -> TrzszSessionCredentials? {
        guard let creds = savedCredentials, creds.sessionID != nil else {
            return nil
        }
        return creds
    }

    /// Reserves a fresh client-id base for a transfer payload. The receiver
    /// will attach with `transferAttachClientId(after: reserved.clientId)`.
    /// Persisting this before advertising prevents a failed receiver attach
    /// from poisoning future transfers from this sender tab when no failure
    /// ack is delivered.
    func reserveCredentialsForTransferPayload() -> TrzszSessionCredentials? {
        guard let originalCredentials = savedCredentials,
              originalCredentials.sessionID != nil else {
            return nil
        }

        var credentials = originalCredentials
        credentials.clientId = Self.transferAttachClientId(after: credentials.clientId)
        do {
            try KeychainManager.shared.saveTrzszSessionCredentials(
                credentials,
                terminalId: credentials.terminalId
            )
            savedCredentials = credentials
            ResumeDebugLogger.shared.log("[\(debugPrefix)] reserved transfer payload clientId=\(credentials.clientId)")
            return credentials
        } catch {
            let errDesc = error.localizedDescription
            Self.logger.warning("Failed to persist reserved transfer clientId=\(credentials.clientId): \(errDesc)")
            ResumeDebugLogger.shared.log("[\(debugPrefix)] failed to persist reserved transfer clientId=\(credentials.clientId): \(errDesc)")
            savedCredentials = originalCredentials
            return nil
        }
    }

    /// A receiver can fail after the server has already observed its bumped
    /// client id. Keep this sender tab's exported credentials moving forward
    /// so a later transfer does not reuse the same serial and get rejected.
    func advanceTransferClientIdAfterFailedAttempt(_ attemptedClientId: UInt64) {
        guard var credentials = savedCredentials else { return }
        guard attemptedClientId > credentials.clientId else { return }

        credentials.clientId = attemptedClientId
        savedCredentials = credentials
        do {
            try KeychainManager.shared.saveTrzszSessionCredentials(
                credentials,
                terminalId: credentials.terminalId
            )
            ResumeDebugLogger.shared.log("[\(debugPrefix)] advanced transfer clientId after failed attach: \(attemptedClientId)")
        } catch {
            let errDesc = error.localizedDescription
            Self.logger.warning("Failed to persist advanced transfer clientId=\(attemptedClientId): \(errDesc)")
            ResumeDebugLogger.shared.log("[\(debugPrefix)] failed to persist advanced transfer clientId=\(attemptedClientId): \(errDesc)")
        }
    }

    /// The current sessionID, exposed so callers (menu predicates, UI)
    /// can decide whether transfer is even possible.
    var transferableSessionID: UInt64? {
        savedCredentials?.sessionID
    }

    /// Backstop against a record growing forever because closes stopped
    /// arriving. Ids are pruned as their channels close, so reaching this
    /// means something is already wrong.
    private static let maxAuxiliarySessionIDs = 256

    /// Remembers an auxiliary session so a later run can end it. Persisted at
    /// once: a force quit gives no chance to write anything.
    private func noteAuxiliarySession(id: UInt64) {
        guard var credentials = savedCredentials else { return }
        var ids = credentials.auxiliarySessionIDs ?? []
        guard !ids.contains(id) else { return }
        ids.append(id)
        if ids.count > Self.maxAuxiliarySessionIDs {
            ids.removeFirst(ids.count - Self.maxAuxiliarySessionIDs)
        }
        credentials.auxiliarySessionIDs = ids
        persist(credentials, reason: "aux session \(id)")
    }

    /// The channel closed, so its process went with it.
    private func forgetAuxiliarySession(id: UInt64) {
        guard var credentials = savedCredentials,
              let ids = credentials.auxiliarySessionIDs, ids.contains(id) else { return }
        credentials.auxiliarySessionIDs = ids.filter { $0 != id }
        persist(credentials, reason: "aux session \(id) closed")
    }

    /// Asks the server to end the auxiliary sessions recorded here. An exit is
    /// never acknowledged, so this forgets nothing: ids leave the record when
    /// a channel reports a real exit, or when a new server replaces them.
    private func endAuxiliarySessions(reason: String) async {
        guard let ids = savedCredentials?.auxiliarySessionIDs, !ids.isEmpty,
              let goTransport else { return }
        for id in ids {
            do {
                try await goTransport.exitSession(sessionID: id)
                ResumeDebugLogger.shared.log("[\(debugPrefix)] asked to end aux session \(id) (\(reason))")
            } catch {
                ResumeDebugLogger.shared.log(
                    "[\(debugPrefix)] could not end aux session \(id): \(error.localizedDescription)"
                )
            }
        }
    }

    /// Called once the transport is up, before anything new is opened.
    private func reapAbandonedAuxiliarySessions() async {
        await endAuxiliarySessions(reason: "abandoned by an earlier run")
    }

    // MARK: - Auxiliary channels at termination

    /// Live sessions, so a quit can end their auxiliary channels.
    private static var liveSessions: [WeakTrzszSession] = []
    private static var terminateObserver: NSObjectProtocol?

    private static func track(_ session: TrzszSession) {
        liveSessions.removeAll { $0.session == nil }
        liveSessions.append(WeakTrzszSession(session: session))
        guard terminateObserver == nil else { return }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { endAuxiliaryChannelsForTermination() }
        }
    }

    /// An attachable server keeps a departed client's sessions running, so
    /// end ours on the way out. Ids stay recorded, leaving the reap on the
    /// next resume as the backstop for whatever this misses.
    static func endAuxiliaryChannelsForTermination() {
        let sessions = liveSessions.compactMap(\.session).filter {
            $0.savedCredentials?.auxiliarySessionIDs?.isEmpty == false
        }
        guard !sessions.isEmpty else { return }
        let progress = TerminationProgress()
        for session in sessions {
            Task { @MainActor in
                await session.endAuxiliarySessions(reason: "app terminating")
                progress.finished += 1
            }
        }
        // Run the loop rather than block it: the work ahead of these calls is
        // main-actor bound. Quitting never waits longer than this.
        let deadline = Date().addingTimeInterval(1.5)
        while progress.finished < sessions.count, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    private func persist(_ credentials: TrzszSessionCredentials, reason: String) {
        savedCredentials = credentials
        // The session's own terminal id is the persistence key: after a
        // Continuity transfer the credentials still carry the sender's.
        guard let key = terminalId else { return }
        do {
            try KeychainManager.shared.saveTrzszSessionCredentials(credentials, terminalId: key)
        } catch {
            Self.logger.warning("Failed to persist credentials (\(reason)): \(error.localizedDescription)")
        }
    }

    /// Constructs a TrzszSession by attaching directly to a server-side PTY
    /// using credentials handed off from another device via Continuity. No
    /// SSH spawn happens — the previous device already did that work, and
    /// this device just rejoins the existing tsshd conversation.
    ///
    /// On success returns a fully running session ready to be wired into a
    /// TerminalView. On failure throws and the caller is responsible for
    /// surfacing the error and disposing of the half-built session.
    static func startFromTransfer(
        payload: TrzszTransferPayload,
        pty: TerminalPTY,
        terminalId: UUID
    ) async throws -> TrzszSession {
        guard payload.credentials.sessionID != nil else {
            throw TrzszTransferError.noSessionID
        }

        let trzszConfig = TrzszConfig(
            sshConfig: payload.sshConfig,
            transportMode: payload.transportMode,
            connectTimeoutSec: payload.connectTimeoutSec
        )
        let session = TrzszSession(config: trzszConfig, pty: pty, terminalId: terminalId)
        try await session.attachFromTransferPayload(payload)
        return session
    }

    /// Wires up a Go transport using the transferred credentials and calls
    /// `attachToSession`. Mirrors the resume retry-loop body but runs
    /// exactly once — this is a user-driven "transfer accept" and any retry
    /// is the user's job (re-tap the Handoff tile).
    ///
    /// Used by `TrzszSession.startFromTransfer` and by setupPTYAndShell
    /// when a `.trzszTransfer` connection config attaches an existing
    /// session instance.
    func attachFromTransferPayload(_ payload: TrzszTransferPayload) async throws {
        guard !isRunning else {
            throw TrzszError.sessionAlreadyStarted
        }
        try Task.checkCancellation()

        var credentials = payload.credentials
        relayCredentials = credentials.relayChain
        effectiveTransportMTU = credentials.transportMTU ?? credentials.relayChain.last?.targetMTU
        guard let savedSessionID = credentials.sessionID else {
            throw TrzszTransferError.noSessionID
        }

        userInitiatedDisconnect = false
        didSignalDisconnect = false
        suppressSessionEnd = false
        didEndSession = false
        wasResumed = true  // skip the "starting…" launch command in onReady

        bootstrapKeyExchange = credentials.bootstrapKeyExchange
        bootstrapHostKey = credentials.bootstrapHostKey
        bootstrapCipher = credentials.bootstrapCipher
        bootstrapMac = credentials.bootstrapMac

        state = .resumingSession(host: credentials.host, port: credentials.udpPort)

        // Persist creds in our keychain immediately so a crash between attach
        // and the first heartbeat doesn't strand the session.
        if let terminalId = terminalId {
            try? KeychainManager.shared.saveTrzszSessionCredentials(
                credentials,
                terminalId: terminalId
            )
        }

        // Bump clientId for our own attach — the originator is about to
        // detach, but bumping is safe regardless and matches the
        // "every new connection takes a different ClientID" rule that
        // tsshd's bus auth enforces.
        let effectiveClientId = Self.transferAttachClientId(after: credentials.clientId)
        credentials.clientId = effectiveClientId

        var serverInfo = credentials.toServerInfo()
        serverInfo.clientId = effectiveClientId

        try Task.checkCancellation()
        guard !userInitiatedDisconnect else { throw CancellationError() }

        try await connectGoTransport(
            host: credentials.host,
            serverInfo: serverInfo,
            connectOnly: true
        )

        try Task.checkCancellation()
        guard !userInitiatedDisconnect else { throw CancellationError() }

        guard let transport = goTransport else {
            throw TrzszError.connectionFailed("No transport after connect")
        }

        let cols = Int(payload.cols > 0 ? payload.cols : 80)
        let rows = Int(payload.rows > 0 ? payload.rows : 24)
        // tsshd redraws the screen on every attach; that repaint is ours.
        if let terminalId {
            TerminalBellSuppressor.suppress(
                terminalId, for: TerminalBellSuppressor.forcedRedraw)
            TerminalBellSuppressor.suppressRebuild(terminalId)
        }
        try await transport.attachToSession(
            sessionID: savedSessionID,
            cols: cols,
            rows: rows
        )

        try Task.checkCancellation()
        guard !userInitiatedDisconnect, !didEndSession else { throw CancellationError() }

        isRunning = true
        connectionStartTime = payload.sessionStartedAt
        markHeartbeatPositive()
        state = .running(latencyMs: nil)

        credentials.sessionID = transport.sessionID ?? savedSessionID
        savedCredentials = credentials
        if let terminalId = terminalId {
            try? KeychainManager.shared.saveTrzszSessionCredentials(
                credentials,
                terminalId: terminalId
            )
        }

        await startConfiguredPortForwards(on: transport)
        try Task.checkCancellation()
        guard !userInitiatedDisconnect, !didEndSession else { throw CancellationError() }
        startPeriodicStateUpdates()
        onReady?()
    }
}

// MARK: - Auth banner card

extension TrzszSession: SSHAuthBannerCardProviding {}

// MARK: - AdHocForwardingProviding

extension TrzszSession: AdHocForwardingProviding {
    func tunnelDial() -> SOCKS5ProxyServer.Dial? {
        goTransport?.activeTransportRef.map { TSSHStreamChannel.dial(on: $0) }
    }
}

/// Lock-protected input path for `TrzszSession`, mirroring `CitadelSSHSession`'s
/// `DirectInputState`. Serializes `SSHEscapeFilter` and hands filtered bytes
/// straight to `TrzszGoTransport`'s FIFO send pipeline without hopping through
/// `@MainActor`.
private nonisolated final class TrzszDirectInputState: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: "com.kk2.rootshell",
        category: "TrzszSession"
    )

    private enum EscapeEffect: Sendable {
        case notRunning
        case noTransport
        case echo(String)
        case disconnect
        case showConnectionInfo
        case listForwards
    }

    private final class EffectCollector {
        var effects: [EscapeEffect] = []
    }

    private struct State {
        var isRunning = false
        var transport: TrzszGoTransport?
        let escapeFilter = SSHEscapeFilter()
        let collector = EffectCollector()

        init() {
            let collector = self.collector
            escapeFilter.onEcho = { text in collector.effects.append(.echo(text)) }
            escapeFilter.onDisconnect = { collector.effects.append(.disconnect) }
            escapeFilter.onShowConnectionInfo = { collector.effects.append(.showConnectionInfo) }
            escapeFilter.onListForwards = { collector.effects.append(.listForwards) }
        }
    }

    private struct Handlers: Sendable {
        var onEcho: (@MainActor @Sendable (String) -> Void)?
        var onDisconnect: (@MainActor @Sendable () -> Void)?
        var onShowConnectionInfo: (@MainActor @Sendable () -> Void)?
        var onListForwards: (@MainActor @Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let handlers = OSAllocatedUnfairLock(initialState: Handlers())

    func configureHandlers(
        onEcho: @escaping @MainActor @Sendable (String) -> Void,
        onDisconnect: @escaping @MainActor @Sendable () -> Void,
        onShowConnectionInfo: @escaping @MainActor @Sendable () -> Void,
        onListForwards: @escaping @MainActor @Sendable () -> Void
    ) {
        handlers.withLock {
            $0.onEcho = onEcho
            $0.onDisconnect = onDisconnect
            $0.onShowConnectionInfo = onShowConnectionInfo
            $0.onListForwards = onListForwards
        }
    }

    func setRunning(_ running: Bool) {
        state.withLock { $0.isRunning = running }
    }

    func setTransport(_ transport: TrzszGoTransport?) {
        state.withLock { $0.transport = transport }
    }

    func resetEscapeFilter() {
        state.withLock { $0.escapeFilter.reset() }
    }

    func send(_ data: Data) {
        let effects: [EscapeEffect] = state.withLock { s in
            guard s.isRunning else {
                return [.notRunning]
            }
            s.collector.effects.removeAll(keepingCapacity: true)
            let filtered = s.escapeFilter.filter(data)
            let collected = s.collector.effects
            s.collector.effects.removeAll(keepingCapacity: true)
            if !filtered.isEmpty {
                guard let transport = s.transport else {
                    return collected + [.noTransport]
                }
                transport.send(filtered)
            }
            return collected
        }

        guard !effects.isEmpty else { return }
        var uiEffects: [EscapeEffect] = []
        for effect in effects {
            switch effect {
            case .notRunning:
                Self.logger.warning("sendInput ignored: isRunning=false")
            case .noTransport:
                Self.logger.warning("sendInput ignored: goTransport is nil")
            case .echo, .disconnect, .showConnectionInfo, .listForwards:
                uiEffects.append(effect)
            }
        }
        guard !uiEffects.isEmpty else { return }
        let currentHandlers = handlers.withLock { $0 }
        let orderedEffects = uiEffects
        // Deliver all effects from one escape command in order on a single
        // MainActor turn so echoes precede disconnect/info/forward output.
        Task { @MainActor in
            for effect in orderedEffects {
                switch effect {
                case .echo(let text):
                    currentHandlers.onEcho?(text)
                case .disconnect:
                    currentHandlers.onDisconnect?()
                case .showConnectionInfo:
                    currentHandlers.onShowConnectionInfo?()
                case .listForwards:
                    currentHandlers.onListForwards?()
                case .notRunning, .noTransport:
                    break
                }
            }
        }
    }
}
