//
//  CitadelSSHSession.swift
//  rootshell
//
//  SSH session using Citadel's high-level API with jump host support
//

import Foundation
@preconcurrency import Citadel
import Combine
import NIOCore
import NIOSSH
import NIOPosix
import NIOTransportServices
import Crypto
import os.log

/// SSH session that uses Citadel's high-level API for connections
/// Supports jump host (ProxyJump) functionality via Citadel's jump() method
@MainActor
final class CitadelSSHSession: SSHTerminalSession, MainChannelReplacing {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "CitadelSSHSession")

    /// Overall connection timeout for Citadel connections
    /// This is generous (5 minutes) to allow time for host key approval
    /// since Citadel doesn't expose granular timeout control
    private static let connectionTimeout: TimeInterval = 300  // 5 minutes

    let pty: TerminalPTY
    let config: SSHConfig

    private(set) var isRunning: Bool = false {
        didSet { directInput.setRunning(isRunning) }
    }
    private(set) var client: SSHClient?
    private var jumpClient: SSHClient? // Keep reference to jump client for cleanup
    private var sessionTask: Task<Void, Never>?
    private var silenceCheckTask: Task<Void, Never>?
    /// When the connection last delivered anything, on any channel.
    private let receiveClock = ReceiveClock()
    /// Last measured round trip in seconds, if health monitoring is on.
    private(set) var roundTrip: TimeInterval?
    /// Drops a connection attempt whose server goes silent. Set for
    /// reconnects of a multiplexer's gateway, whose panes wait for it; the
    /// login budget alone would let one hang for minutes.
    var limitsHandshakeSilence = false
    private static let handshakeSilence: Duration = .seconds(15)
    /// Once a login is under way the silence may be a security key waiting
    /// for a touch.
    private static let loginSilence: Duration = .seconds(60)
    private var handshake: SSHHandshakeProgress?
    /// Questions now waiting for the user.
    private var openPrompts = 0
    // Citadel exposes bidirectional exec, but its shell writer can only
    // close the entire session. Retain the transport for a plain shell request.
    private var shellTransport: Channel?
    private var needsShellChannel: Bool { config.shellOptions.noTTY && config.effectiveExecCommand == nil }
    private var execInput: Channel?
    private var stdinWriter: TTYStdinWriter? {
        didSet { directInput.setWriter(stdinWriter) }
    }

    /// Lock-protected outbound stdin + escape-filter state shared between
    /// `MainActor` (`sendInput`) and off-main fast paths (`TerminalResponsePipeline`
    /// on `readQueue`). Calls `TTYStdinWriter.writeImmediate(_:)` directly onto the
    /// channel's `.userInteractive` NIO event loop, eliminating `AsyncStream`,
    /// `Task.detached`, `EventLoopPromise`, and `.contentProcessed` blocking.
    private let directInput = CitadelSSHDirectInputState()

    /// Tracks the live channel's inbound output state so `adoptReplacement` and
    /// `cleanup` can suppress late closing bytes synchronously.
    private var activeOutputState: DirectChannelOutputState?

    /// Window changes had the same race as stdin: a Task per `setSize` could
    /// deliver the keyboard-up grid after the dismissed-keyboard grid, leaving
    /// a TUI drawn at the stale row count. One send in flight; the newest
    /// size waits behind it and intermediate sizes are dropped.
    private var pendingResize: TerminalPTY.TerminalSize?
    private var resizeTask: Task<Void, Never>?

    // Store resolved IP address for .local hostname caching
    private(set) var resolvedIPAddress: String?

    // Agent forwarding
    private var agentManager: SSHAgentManager?
    /// Pump for `agentManager.approvalRequests`; the stream never finishes, so cancel in cleanup().
    private var agentApprovalTask: Task<Void, Never>?

    // GPG agent forwarding (Unix-socket forward via Citadel streamlocal)
    private var gpgAgentManager: GPGAgentManager?
    private var gpgForwardTask: Task<Void, Never>?
    /// Pump task consuming `gpgAgentManager.approvalRequestPublisher`.
    /// The publisher never completes (it's a Combine PassthroughSubject),
    /// so this Task only exits via cancel — done in cleanup().
    private var gpgApprovalTask: Task<Void, Never>?

    /// Callback fired when a forwarded GPG `PKSIGN` needs user approval.
    /// Set by the view layer alongside ``onAgentApprovalRequest``.
    var onGPGAgentApprovalRequest: ((GPGAgentApprovalRequest) -> Void)?

    /// Companion callback fired when a previously-surfaced GPG
    /// approval request is no longer wanted (the session is tearing
    /// down). MainView removes matching entries from its approval
    /// queue so a disconnected session can't leave a stale prompt up.
    var onGPGAgentApprovalWithdrawn: ((UUID) -> Void)?

    /// Remote credential requests (`rootshell-askpass`).
    private var askpassServer: RemoteAskpassServer?
    private var askpassForwardTask: Task<Void, Never>?
    var onAskpassRequest: ((RemoteAskpassRequest) -> Void)?
    var onAskpassRequestWithdrawn: ((UUID) -> Void)?

    // Port forwarding
    private var portForwardManager: PortForwardManager?

    /// Created on demand when the remote-port status bar starts a forward and
    /// the connection has no configured forwards to reuse.
    private var adHocPortForwardManager: PortForwardManager?

    /// Status-bar forwards reuse the configured manager when there is one, so
    /// both kinds share the same SSH client and teardown. An on-demand manager
    /// that already exists wins, so its forwards stay findable.
    func adHocForwarding(create: Bool) -> AdHocForwarding? {
        if let adHocPortForwardManager { return adHocPortForwardManager }
        if let portForwardManager { return portForwardManager }
        guard create, let client else { return nil }
        let manager = PortForwardManager(client: client, config: .none)
        adHocPortForwardManager = manager
        return manager
    }

    // Connection health monitoring
    private var healthMonitor: ConnectionHealthMonitor?

    /// Tracks the in-flight cleanup Task spawned by `cleanup()`. Held so
    /// `forceCleanupForBackground()` can cancel it on suspension instead of
    /// leaking NIO event-loop threads parked on a dead socket.
    private var cleanupTask: Task<Void, Never>?

    /// In-flight bootstrap retry task created by `start()`. Held so `stop()`
    /// can cancel it mid-retry — without this, closing the tab during the
    /// (up to ~5min) interactive retry budget would let the retry continue
    /// and silently start a PTY on a session the user already abandoned.
    private var bootstrapTask: Task<SSHClient, Error>?

    /// Cleanup budget per close call. NIO will not gracefully shut down a
    /// channel whose socket is dead (typical post-suspension), so we cap the
    /// wait and let the close future leak — the kernel reclaims the socket.
    private static let cleanupTimeoutSeconds: TimeInterval = 2.0

    /// Hard cap on the NIO TCP-connect wait. The per-attempt InitialConnectRetry
    /// budget covers TCP + KEX + auth (where auth can include slow human-factor
    /// prompts on the server side, hence 30/90/180s for interactive retries).
    /// The cap exists because `bootstrap.connect(...).get()` is not
    /// cancellation-aware: during the TCP-connect window there is no Channel
    /// yet, so the `withTaskCancellationHandler` + channel-close pattern used
    /// for the SSH handshake can't unwind a Ctrl-C until this timeout fires.
    /// 30s matches NIO `ClientBootstrap`'s own default and accommodates
    /// userspace VPN path setup (Tailscale peer wake-up via WireGuard,
    /// DERP-relay fallback when UDP hole punch fails on cellular/CGNAT NAT,
    /// corporate-VPN handshake delays). Shorter caps (e.g. 10s) silently
    /// break `.ts.net` connects from cellular when the peer is asleep or
    /// the path falls back through DERP.
    private static let tcpConnectTimeoutCap: TimeAmount = .seconds(30)

    // Connection metadata for Connection Info sheet
    private(set) var connectionStartTime: Date?
    private(set) var negotiatedKeyExchange: String?
    private(set) var negotiatedHostKey: String?
    private(set) var negotiatedCipher: String?
    private(set) var negotiatedMac: String?

    // TerminalSession callbacks
    // NOTE: These callbacks may be called from a background thread (async for loop).
    // Callers must ensure thread-safe handling.
    //
    // The output loop runs off MainActor for latency, so reads go through `outputSink`
    // — a lock-protected sink that preserves dynamic rebinding. `didSet` observers
    // forward setter changes into the sink.
    private let outputSink = OutputSink()

    /// Server auth banners captured during authentication. Written from the
    /// NIO event loop via `SSHClientSettings.onUserAuthBanner`, drained on the
    /// main actor at the `.running` emit site.
    private let authBannerBuffer = AuthBannerBuffer()

    /// Mirrors auth banners into the nonmodal per-pane card as they arrive,
    /// so the user can act on them (e.g. Tailscale check-mode re-auth URLs)
    /// while authentication is still pending.
    let authBannerCardModel = SSHAuthBannerCardModel()

    func consumeAuthBanners() -> [String] { authBannerBuffer.drain() }

    var onOutput: (@Sendable (String) -> Void)? {
        didSet { outputSink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }
    var onOutputData: (@Sendable (Data) -> Void)? {
        didSet { outputSink.update(onOutput: onOutput, onOutputData: onOutputData) }
    }
    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    var onBell: (() -> Void)?
    var onSessionEnd: (() -> Void)?
    var onReady: (() -> Void)?
    var onClientDiagnostic: ((String) -> Void)?

    /// A target can reject authentication after every jump succeeded.
    /// Track the hop being dialed until we start the target handshake.
    private var connectingJumpHost: String?

    // Error callback for connection issues
    var onError: ((Error) -> Void)?

    // Host key validation callback
    var onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?

    // Keyboard-interactive (RFC 4256) challenge callback. Returns one response per
    // prompt, or nil if the user cancelled (which fails the method).
    var onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)?

    // State change callback for progress indicators
    var onStateChange: ((SSHSessionState) -> Void)?

    // Agent approval callback
    var onAgentApprovalRequest: ((SSHAgentApprovalRequest) -> Void)?

    // Connection health callback
    var onHealthUpdate: ((ConnectionHealth) -> Void)?

    // Reconnection support
    var onDisconnect: ((ReconnectionManager.DisconnectReason) -> Void)?

    /// Whether this session type supports automatic reconnection
    var supportsAutoReconnect: Bool { true }

    var connectionInfo: ConnectionInfo? {
        guard let startTime = connectionStartTime else { return nil }
        return .ssh(SSHConnectionInfo(
            host: config.host,
            port: config.port,
            username: config.username,
            resolvedIP: resolvedIPAddress,
            connectedAt: startTime,
            jumpHost: config.jumpHost?.host,
            jumpPort: config.jumpHost?.port,
            keyExchangeAlgorithm: negotiatedKeyExchange,
            hostKeyAlgorithm: negotiatedHostKey,
            cipherAlgorithm: negotiatedCipher,
            macAlgorithm: negotiatedMac,
            agentForwardingEnabled: config.agentConfig.enabled,
            extraJumpHops: (config.extraJumpHosts ?? []).map { "\($0.host):\($0.port)" }
        ))
    }

    /// Flag to track if stop() was called by user action (vs unexpected disconnect)
    private var userInitiatedStop: Bool = false

    /// A missing status distinguishes transport failure from a remote command exit.
    private(set) var remoteExitStatus: Int32?

    /// The PTY channel that owns stdin and output. An adopted replacement
    /// takes over its own generation, so an older channel cannot end the session.
    private var mainChannelGeneration = 0
    /// Last generation handed out; every swap attempt gets a fresh one, so an
    /// abandoned attempt that finishes late never matches the live channel.
    private var lastMainChannelGeneration = 0
    private var pendingChannelSwap: MainChannelSwap?

    /// Ensures onSessionEnd fires at most once. Set by `fireSessionEnd()`.
    private var didFireSessionEnd: Bool = false

    /// Idempotent helper for firing `onSessionEnd`. Safe to call from stop(),
    /// the PTY-session exit path, or the escape-filter disconnect handler.
    private func fireSessionEnd() {
        guard !didFireSessionEnd else { return }
        didFireSessionEnd = true
        onSessionEnd?()
    }

    /// Transitions to a new state and notifies the callback
    private func transition(to state: SSHSessionState) {
        // Deliberately NO immediate card clear on .failed/.disconnected:
        // Tailscale SSH sends its rejection reason ("tailnet policy does not
        // permit you to SSH as user …", "tailscale: access denied") as an auth
        // banner immediately before disconnecting, so on auth failure the card
        // is the only surface holding the explanation and must outlive the
        // failure. It outlives it on a countdown, not forever — a pane left
        // open on a failed connect would otherwise keep the card indefinitely.
        // Teardown still clears it sooner: stop() clears the buffer (firing
        // .reset), and a replacement session's observer replays nil.
        switch state {
        case .failed, .disconnected:
            authBannerCardModel.scheduleAutoDismiss()
        default:
            break
        }
        onStateChange?(state)
    }

    /// Stable per-pane token forwarded as `LC_ROOTSHELL_PANE`, so an
    /// out-of-band probe on this same connection can tell WHICH remote process
    /// belongs to this pane. Set before `start()`; nil forwards nothing.
    /// (id=agent-project)
    var paneToken: String?

    init(pty: TerminalPTY, config: SSHConfig) {
        self.pty = pty
        self.config = config
        authBannerBuffer.setObserver(
            authBannerCardModel.makeBufferObserver(hostLabel: config.host)
        )
        wireEscapeFilter()
    }

    private func wireEscapeFilter() {
        let sink = outputSink
        directInput.configureHandlers(
            // As text: the data callback means bytes from the host.
            onEcho: { text in
                sink.emitString(text)
            },
            onDisconnect: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            },
            onShowConnectionInfo: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.onOutput?(self.formatConnectionInfoForEcho())
                }
            },
            onListForwards: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.onOutput?(self.formatForwardsForEcho())
                }
            }
        )
    }

    private func formatConnectionInfoForEcho() -> String {
        var lines: [String] = []
        lines.append("\(config.username)@\(config.host):\(config.port)")
        for jump in config.jumpChain {
            lines.append("via: \(jump.username)@\(jump.host):\(jump.port)")
        }
        if let kex = negotiatedKeyExchange { lines.append("kex:    \(kex)") }
        if let cipher = negotiatedCipher { lines.append("cipher: \(cipher)") }
        if let mac = negotiatedMac { lines.append("mac:    \(mac)") }
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    private func formatForwardsForEcho() -> String {
        let forwards = config.portForwardConfig.forwards.filter { $0.enabled }
        guard !forwards.isEmpty else {
            return SSHEscapeFilter.noForwardsMessage()
        }
        var lines: [String] = []
        for f in forwards {
            // Report the live runtime status from the manager so a failed bind
            // or stopped forward is surfaced rather than the configured intent.
            let status = portForwardManager?.status(for: f) ?? .pending
            lines.append("  \(f.displayString)  [\(SSHEscapeFilter.describe(forwardStatus: status))]")
        }
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    func start() async throws {
        guard !isRunning else { return }

        // Reset flags for new session
        remoteExitStatus = nil
        userInitiatedStop = false
        didFireSessionEnd = false
        directInput.resetEscapeFilter()

        Self.logger.info("Starting Citadel SSH connection to \(self.config.displayName)")
        SSHDebugLogger.shared.logMarker(
            "SSH START host=\(config.host) port=\(config.port) user=\(config.username) (Citadel path)"
        )
        for jump in config.jumpChain {
            SSHDebugLogger.shared.event(
                "CONN",
                "jump host configured: \(jump.username)@\(jump.host):\(jump.port)"
            )
        }

        // Wrap the bootstrap retry in a cancellable Task we own. Two reasons:
        //  1. `stop()` (called when the user closes the tab) can call
        //     `bootstrapTask?.cancel()` to interrupt the retry mid-attempt
        //     or mid-backoff, instead of letting it run to completion and
        //     silently set up a PTY on a session that was already torn down.
        //  2. If our enclosing Task is cancelled by any other path
        //     (TerminalViewSession deinit, parent task chain), the `defer`
        //     cancellation guarantees the retry task is cancelled too.
        let task = Task<SSHClient, Error> {
            try await InitialConnectRetry.run(
                config: .interactive,
                label: "ssh:\(self.config.displayName)",
                isPermanent: InitialConnectRetry.isPermanentConnectErrorApp
            ) { attempt, timeout in
                if attempt > 1 {
                    let timeoutSec = Double(timeout.nanoseconds) / 1_000_000_000
                    Self.logger.info("SSH connect retry attempt \(attempt) (timeout=\(timeoutSec)s)")
                }
                return try await self.performInitialConnect(timeout: timeout)
            }
        }
        self.bootstrapTask = task
        defer {
            task.cancel()
            self.bootstrapTask = nil
        }

        do {
            // Forward outer-Task cancellation into the inner bootstrap Task.
            // Without this, when the enclosing Task is cancelled (e.g.
            // LocalShellSession cancels embeddedConnectionStartTask on Ctrl-C),
            // `try await task.value` throws CancellationError but the inner
            // bootstrap keeps running until NIO's connect/login timeouts fire
            // — leaving an orphan SSHClient that hogs the network path and
            // makes the user's next `ssh` feel serialized behind the old one.
            let finalClient = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }

            // Race window: stop() may have flipped userInitiatedStop, or the
            // outer Task may have been cancelled, after bootstrap succeeded
            // but before we reach this point. If so, the session was
            // abandoned — close the freshly-connected client and exit cleanly
            // without setting up a PTY.
            guard !userInitiatedStop, !Task.isCancelled else {
                Self.logger.info("Connection completed but session was stopped/cancelled during retry; closing")
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await finalClient.close()
                }
                if Task.isCancelled { throw CancellationError() }
                return
            }

            self.client = finalClient
            self.connectionStartTime = Date()

            // Read negotiated algorithms synchronously from the cached snapshot
            // captured at auth completion (avoids an extra event-loop round-trip
            // before opening the PTY). Fall back to the async query only if nil.
            var negotiatedAlgos = finalClient.negotiatedAlgorithms
            if negotiatedAlgos == nil {
                do {
                    negotiatedAlgos = try await finalClient.getNegotiatedAlgorithms()
                } catch {
                    Self.logger.warning("Could not query negotiated algorithms: \(error.localizedDescription)")
                    SSHDebugLogger.shared.event("KEX", "query failed: \(error.localizedDescription)")
                }
            }
            if let algos = negotiatedAlgos {
                self.negotiatedKeyExchange = algos.keyExchange
                self.negotiatedHostKey = algos.hostKey
                self.negotiatedCipher = algos.cipher
                self.negotiatedMac = algos.mac
                Self.logger.info("Negotiated algorithms - KEX: \(algos.keyExchange), HostKey: \(algos.hostKey), Cipher: \(algos.cipher), MAC: \(algos.mac ?? "none")")
                SSHDebugLogger.shared.event(
                    "KEX",
                    "negotiated kex=\(algos.keyExchange) hostKey=\(algos.hostKey) cipher=\(algos.cipher) mac=\(algos.mac ?? "none")"
                )
            }

            // Second race-window check: getNegotiatedAlgorithms() above is an
            // additional `await` point. If stop() ran (or the outer Task was
            // cancelled) while parked there, the inner do/catch swallowed the
            // error and we must NOT continue to isRunning=true / startPTYSession.
            // stop() may have already nilled self.client and fired
            // fireSessionEnd(); we'd be racing a teardown.
            guard !userInitiatedStop, !Task.isCancelled else {
                Self.logger.info("Session stopped/cancelled during algorithm query; closing")
                let toClose = self.client
                self.client = nil
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await toClose?.close()
                }
                if Task.isCancelled { throw CancellationError() }
                return
            }

            isRunning = true

            if config.shellOptions.noSession {
                // -N keeps just the transport and forwards alive, without
                // requesting a session channel or starting a remote shell.
                finalClient.onDisconnect { [weak self] in
                    Task { @MainActor [weak self] in self?.stop() }
                }
                if let manager = startConnectionServices() {
                    try await manager.waitForActiveForward()
                }
                try Task.checkCancellation()
                guard isRunning, finalClient.isConnected else { stop(); return }
                transition(to: .running)
                onReady?()
            } else {
                startPTYSession()
            }

        } catch is CancellationError {
            // Bootstrap was cancelled. Three paths reach here:
            //  - stop() called bootstrapTask.cancel() (user closed the tab).
            //    cleanup() is also invoked by stop() so this call is a no-op
            //    (cleanup is idempotent — captures refs, nils props).
            //  - The enclosing Task was cancelled WITHOUT going through stop()
            //    — typically when LocalShellSession.startEmbeddedConnectionTask
            //    cancels the previous start task to launch a new one. In that
            //    case stop() never runs and `self.jumpClient` would be leaked
            //    if performInitialConnect set it before observing cancel.
            //  - performInitialConnect threw CancellationError after assigning
            //    self.jumpClient (between the jump-host connect and the target
            //    jump). Same leak risk.
            // Calling cleanup() here covers all three.
            Self.logger.info("SSH bootstrap cancelled")
            SSHDebugLogger.shared.logMarker("SSH END host=\(config.host) reason=cancelled")
            cleanup()
            throw CancellationError()
        } catch {
            let errorDetail = String(describing: error)
            Self.logger.error("SSH connection failed: \(errorDetail)")
            SSHDebugLogger.shared.event("CONN", "connection failed: \(errorDetail)")
            SSHDebugLogger.shared.logMarker("SSH END host=\(config.host) reason=connectionFailed")
            isRunning = false
            cleanup()

            // Signal failed state for progress indicator
            transition(to: .failed)

            // Convert to appropriate error type
            let finalError = categorizeError(error)
            onError?(finalError)
            throw finalError
        }
    }

    /// One attempt of the SSH connection-establishment phase. Called by
    /// `start()` through `InitialConnectRetry.run`, which loops on transient
    /// failures with exponential backoff. The retry helper passes in the
    /// per-attempt `timeout`, which we hand ONLY to the TCP connect cap
    /// (`min(timeout, tcpConnectTimeoutCap)`). It must NOT become Citadel's
    /// `loginTimeout`: that deadline is absolute and non-pausable and spans the
    /// whole post-TCP auth phase, including time the user spends typing an OTP
    /// for a keyboard-interactive challenge. A tight per-attempt value (30s on
    /// attempt 1) drops the connection mid-prompt. The login phase instead uses
    /// the generous fixed `SSHTimeoutConfig.citadelLoginTimeout` (5 min) — the
    /// same budget every other Citadel call site in the app uses.
    private func performInitialConnect(timeout: TimeAmount) async throws -> SSHClient {
        SSHCustomAlgorithms.ensureRegistered()

        // Fresh per attempt: drop any auth banners a prior failed attempt
        // buffered so the `.running` flush and the auth-banner card reflect
        // only this connection (mirrors TrzszSpawnHelper.createSSHClient).
        // The clear fires `.reset`, resetting the card between attempts.
        authBannerBuffer.clear()

        // Per-attempt cleanup: a previous attempt may have partially populated
        // self.jumpClient before the target connect failed. Close it before
        // retrying so we don't leak event-loop threads parked on a dead socket.
        // Bounded — Citadel's close future can park on a dead socket waiting
        // for a TCP ack that never arrives.
        if let stale = self.jumpClient {
            self.jumpClient = nil
            try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                try? await stale.close()
            }
        }

        try Task.checkCancellation()

        // Emit start/end CONN events with elapsed time so a "next ssh hung
        // behind the previous one" report can be diagnosed from logs: the
        // window between started/ended should not overlap with the next
        // session's window.
        let connectStart = Date()
        SSHDebugLogger.shared.event("CONN", "NIO connect started host=\(config.host) timeout=\(Double(timeout.nanoseconds) / 1_000_000_000)s")
        defer {
            let elapsed = String(format: "%.2f", Date().timeIntervalSince(connectStart))
            SSHDebugLogger.shared.event("CONN", "NIO connect ended host=\(config.host) elapsed=\(elapsed)s cancelled=\(Task.isCancelled)")
        }

        let finalClient: SSHClient

        if let jumpConfig = config.jumpHost {
            // Connect via jump host
            Self.logger.info("Connecting via jump host: \(jumpConfig.displayName)")
            SSHDebugLogger.shared.event(
                "CONN",
                "dialing jump host \(jumpConfig.username)@\(jumpConfig.host):\(jumpConfig.port)"
            )

            // Signal connecting to jump host
            connectingJumpHost = jumpConfig.host
            transition(to: .connecting(host: jumpConfig.host, isJumpHost: true))

            // Step 1: Connect to jump host
            let jumpAuth = try await buildAuthMethod(for: jumpConfig)
            let jumpHostKeyValidator = buildHostKeyValidator(
                for: jumpConfig.host,
                port: jumpConfig.port,
                label: "[Jump Host]"
            )

            // Check for CGNAT address on jump host - force IPv4 if detected
            let jumpConnectHost: String
            if let cgnatIP = await NetworkAddressUtils.resolveToCGNATIPv4(hostname: jumpConfig.host) {
                Self.logger.info("Detected CGNAT for jump host \(jumpConfig.host), forcing IPv4: \(cgnatIP)")
                jumpConnectHost = cgnatIP
                SSHDebugLogger.shared.event("CONN", "jump resolve mode=cgnat ip=\(cgnatIP)")
            } else {
                jumpConnectHost = jumpConfig.host
                SSHDebugLogger.shared.event("CONN", "jump resolve mode=fallback host=\(jumpConfig.host)")
            }

            Self.logger.info("Connecting to jump host \(jumpConfig.host):\(jumpConfig.port)")
            // Always route through MPTCPBootstrap.connectPlainChannel so we hold
            // a raw Channel handle for both MPTCP and non-MPTCP. Citadel's
            // `SSHClient.connect(to:)` hides the channel internally and its
            // NIO→async bridge ignores Swift Task cancellation — leaving Ctrl-C
            // unable to interrupt SSH handshake/auth for up to loginTimeout.
            // With a channel in hand, the cancellation handler below can close
            // it directly and the connect future fails within an event-loop hop.
            let jumpChannel = try await MPTCPBootstrap.connectPlainChannel(
                host: jumpConnectHost,
                port: jumpConfig.port,
                timeout: min(timeout, Self.tcpConnectTimeoutCap),
                interactive: true
            )
            if Task.isCancelled {
                try? await jumpChannel.close()
                throw CancellationError()
            }
            try? await jumpChannel.pipeline.addHandler(receiveClock.makeHandler(), position: .first)
            let jumpSettings = loginSettings(
                for: jumpConfig.host, dialing: jumpConnectHost, port: jumpConfig.port,
                auth: jumpAuth, hostKeyValidator: jumpHostKeyValidator, bannerSource: jumpConfig.host)
            let jumpChannelBox = CancellationChannelBox(jumpChannel)
            let jumpClientConnection: SSHClient
            do {
                jumpClientConnection = try await logIn {
                    try await jumpAuth.connect(on: jumpChannel, settings: jumpSettings)
                } abandon: {
                    _ = jumpChannelBox.channel.close()
                }
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                // Non-cancellation failure (auth, host-key reject, KEX, etc.).
                // Citadel's connect(on:settings:) does NOT close the channel
                // on failure — ownership only transfers on success — so we
                // still own this caller-created channel. Bounded close: a
                // half-dead channel can park NIO indefinitely.
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await jumpChannel.close()
                }
                throw error
            }
            // If the bootstrap Task was cancelled mid-await, close the freshly
            // built client instead of leaking it through self.jumpClient.
            if Task.isCancelled {
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await jumpClientConnection.close()
                }
                throw CancellationError()
            }
            self.jumpClient = jumpClientConnection

            // Signal jump host connected, now connecting to target
            transition(to: .authenticating(host: jumpConfig.host, isJumpHost: true))

            // Later hops ride child channels of the first; closing it tears them all down.
            let lastHop = try await SSHConnectionHelper.jumpThrough(
                config.extraJumpHosts ?? [], from: jumpClientConnection,
                auth: { hop in
                    self.connectingJumpHost = hop.host
                    self.transition(to: .connecting(host: hop.host, isJumpHost: true))
                    SSHDebugLogger.shared.event("CONN", "dialing jump host \(hop.username)@\(hop.host):\(hop.port)")
                    return try await self.buildAuthMethod(for: hop)
                },
                hostKeyValidator: { hop, hopNumber in
                    self.buildHostKeyValidator(for: hop.host, port: hop.port, label: "[Jump Host \(hopNumber)]")
                }
            ).last ?? jumpClientConnection

            Self.logger.info("Jump host connected, creating tunnel to target")
            SSHDebugLogger.shared.event(
                "CONN",
                "jump host authenticated, opening tunnel to \(config.username)@\(config.host):\(config.port)"
            )

            // Step 2: Jump to target host through the tunnel
            // Signal connecting to target
            connectingJumpHost = nil
            transition(to: .connectingToTarget(host: config.host))

            let targetAuth = try await buildAuthMethod(for: config)
            let targetHostKeyValidator = buildHostKeyValidator(
                for: config.host,
                port: config.port,
                label: "[Target]"
            )

            let targetSettings = loginSettings(
                for: config.host, dialing: config.host, port: config.port,
                auth: targetAuth, hostKeyValidator: targetHostKeyValidator)

            try Task.checkCancellation()
            // Citadel's `jump(to:)` creates a DirectTCPIP child channel on the
            // jump client's session and awaits `handshakeHandler.authenticated.get()`
            // on it. EventLoopFuture.get() does not observe Swift cancellation,
            // so without a handler here Ctrl-C during the target handshake/auth
            // would park for up to loginTimeout. Closing the jump client on
            // cancel tears down its session channel, which cascades into the
            // in-flight DirectTCPIP child — failing the inner await fast.
            let jumpClientBox = CancellationSSHClientBox(jumpClientConnection)
            do {
                finalClient = try await logIn {
                    guard self.needsShellChannel else {
                        return try await targetAuth.jump(from: lastHop, settings: targetSettings)
                    }
                    // Keep the final hop's channel for the shell request. Pause
                    // reads until connect(on:) has installed its SSH handlers.
                    guard (1...65535).contains(targetSettings.port) else { throw CitadelError.invalidPort }
                    let channel = try await lastHop.createDirectTCPIPChannel(using: .init(
                        targetHost: targetSettings.host, targetPort: targetSettings.port,
                        originatorAddress: try SocketAddress(ipAddress: "::1", port: 0)
                    )) { channel in
                        channel.setOption(ChannelOptions.autoRead, value: false).flatMap {
                            channel.pipeline.addHandler(JumpHandshakeRead())
                        }
                    }
                    do {
                        let target = try await targetAuth.connect(on: channel, settings: targetSettings)
                        self.shellTransport = channel
                        return target
                    } catch {
                        channel.close(promise: nil)
                        throw error
                    }
                } abandon: {
                    Task { try? await jumpClientBox.client.close() }
                }
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                throw error
            }
            if Task.isCancelled {
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await finalClient.close()
                }
                throw CancellationError()
            }

            // Signal authenticating with target
            transition(to: .authenticatingTarget(host: config.host))

            Self.logger.info("Target connection established through jump host")
            SSHDebugLogger.shared.event("CONN", "target authenticated through jump host")

        } else {
            // Direct connection (no jump host)
            Self.logger.info("Direct connection to \(self.config.host):\(self.config.port)")
            SSHDebugLogger.shared.event(
                "CONN",
                "direct connect \(config.username)@\(config.host):\(config.port)"
            )

            // Signal connecting state
            transition(to: .connecting(host: config.host, isJumpHost: false))

            let hostKeyValidator = buildHostKeyValidator(
                for: config.host,
                port: config.port,
                label: nil
            )

            // See jump-host branch above — always route through
            // MPTCPBootstrap.connectPlainChannel so we hold a Channel handle
            // for both MPTCP and non-MPTCP. Citadel's `connect(to:)` hides the
            // channel and its NIO→async bridge ignores Swift cancellation, so
            // Ctrl-C during handshake/auth would otherwise leak for loginTimeout.
            let (connection, auth) = try await SSHConnectionHelper.dial(
                buildingAuth: { try await self.buildAuthMethod(for: self.config) },
                prepareAuthFirst: SSHConnectionHelper.shouldPrepareAuthBeforeDialing(for: config),
                dial: {
                    let connectHost = try await SSHConnectionHelper.resolveDirectConnectHost(for: self.config)
                    if connectHost != self.config.host { self.resolvedIPAddress = connectHost }
                    try Task.checkCancellation()
                    let channel = try await MPTCPBootstrap.connectPlainChannel(
                        host: connectHost,
                        port: self.config.port,
                        timeout: min(timeout, Self.tcpConnectTimeoutCap),
                        interactive: true
                    )
                    return (channel: channel, host: connectHost)
                },
                discard: { try? await $0.channel.close() }
            )
            let directChannel = connection.channel
            let connectHost = connection.host
            if Task.isCancelled {
                try? await directChannel.close()
                throw CancellationError()
            }
            try? await directChannel.pipeline.addHandler(receiveClock.makeHandler(), position: .first)
            let settings = loginSettings(
                for: config.host, dialing: connectHost, port: config.port,
                auth: auth, hostKeyValidator: hostKeyValidator)
            let directChannelBox = CancellationChannelBox(directChannel)
            do {
                finalClient = try await logIn {
                    try await auth.connect(on: directChannel, settings: settings)
                } abandon: {
                    _ = directChannelBox.channel.close()
                }
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                // Citadel does not close the channel on failure — see jump
                // branch above for rationale.
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await directChannel.close()
                }
                throw error
            }
            if Task.isCancelled {
                try? await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await finalClient.close()
                }
                throw CancellationError()
            }

            if needsShellChannel { shellTransport = directChannel }
            // Signal authenticating state
            transition(to: .authenticating(host: config.host, isJumpHost: false))
        }

        return finalClient
    }

    func stop() {
        Self.logger.info("Stopping Citadel SSH session")
        SSHDebugLogger.shared.logMarker("SSH END host=\(config.host) reason=stop (Citadel)")
        authBannerBuffer.clear()

        // Mark this as user-initiated so we don't trigger reconnection
        userInitiatedStop = true

        // Cancel any in-flight bootstrap retry. If start() is mid-retry the
        // CancellationError will propagate out of `try await task.value` and
        // the session will tear down cleanly without ever setting up a PTY.
        let bootstrapWasInFlight = bootstrapTask != nil
        bootstrapTask?.cancel()
        if bootstrapWasInFlight {
            SSHDebugLogger.shared.event("CONN", "bootstrap cancel signalled host=\(config.host)")
        }

        // Signal disconnected state for progress indicator (only if was running)
        if isRunning {
            transition(to: .disconnected)
        }

        isRunning = false

        // Always call cleanup - it's safe to call multiple times
        // This ensures port forwards are stopped even if PTY session ended first
        cleanup()

        // Fire onSessionEnd now so outer owners (e.g., LocalShellSession routing
        // input to an embedded SSH session) drop back to their own mode without
        // waiting for the async PTY stream to end. The PTY-exit path will hit
        // the flag and not double-fire.
        fireSessionEnd()
    }

    /// Without a remote line discipline, Enter must send LF and Ctrl-D
    /// must deliver EOF. Preserve pasted CRLF as a single line break.
    nonisolated static func nonPTYInput(_ data: Data) -> (bytes: Data, eof: Bool) {
        var bytes = Data()
        var previous: UInt8?
        for byte in data {
            if byte == 4 { return (bytes, true) }
            if byte != 10 || previous != 13 { bytes.append(byte == 13 ? 10 : byte) }
            previous = byte
        }
        return (bytes, false)
    }

    var usesPTY: Bool {
        let options = config.shellOptions
        return !options.noSession && !options.noTTY && !options.nullStdin
    }

    func sendInput(_ data: Data) {
        if !usesPTY {
            let options = config.shellOptions
            if data.contains(0x03) {
                remoteExitStatus = 130
                stop()
                return
            }
            guard !options.noSession, !options.nullStdin, let execInput else { return }
            let input = Self.nonPTYInput(data)
            if !input.bytes.isEmpty {
                execInput.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: input.bytes))), promise: nil)
            }
            if input.eof {
                execInput.close(mode: .output, promise: nil)
                self.execInput = nil
            }
            return
        }
        directInput.send(data, fromMainActor: true, receiptSentBefore: nil)
    }

    func sendResponseInput(_ data: Data, receiptSentBefore: UInt64?) {
        // Ghostty encodes Enter and other special keys through the response
        // pipe. They must follow the same non-PTY rules as text input.
        guard usesPTY else { sendInput(data); return }
        directInput.send(data, fromMainActor: false, receiptSentBefore: receiptSentBefore)
    }

    /// Whether `startPredictionAck` can report receipts: the session is connected.
    var canReportPredictionReceipt: Bool { client != nil && isRunning }

    /// Report server receipt of typed input for typing prediction, until
    /// `stopPredictionAck`. Requires `canReportPredictionReceipt`.
    func startPredictionAck(
        onAck: @escaping SSHPredictionAckProbe.AckHandler,
        onFailure: @escaping SSHPredictionAckProbe.FailureHandler
    ) {
        guard let client else { return }
        directInput.setPredictionProbe(SSHPredictionAckProbe(client: client, onAck: onAck, onFailure: onFailure))
    }

    /// Calls back once all input this session was given so far has been
    /// written to the connection.
    func whenInputIsWritten(_ done: @escaping @Sendable () -> Void) {
        directInput.whenWritten(done)
    }

    /// A probe for input that reaches this connection some other way than
    /// this session's own writes. The caller reports it with `noteSent`.
    func makePredictionProbe(
        onAck: @escaping SSHPredictionAckProbe.AckHandler,
        onFailure: @escaping SSHPredictionAckProbe.FailureHandler
    ) -> SSHPredictionAckProbe? {
        guard let client else { return nil }
        // The caller may outlive this connection and must not keep it.
        let loop = client.eventLoop
        return SSHPredictionAckProbe(
            sendKeepalive: { [weak client] in
                client?.keepaliveReply() ?? loop.makeFailedFuture(ChannelError.ioOnClosedChannel)
            },
            onAck: onAck, onFailure: onFailure)
    }

    func stopPredictionAck() {
        directInput.setPredictionProbe(nil)
    }

    /// The next `@MainActor` direct write carries typed input noted at or before
    /// `sentBefore`: request a receipt covering up to `sentBefore`. Response-pipe
    /// writes carry their own `receiptSentBefore` timestamp from the pipe ring.
    func requestPredictionReceipt(sentBefore: UInt64) {
        directInput.requestPredictionReceipt(sentBefore: sentBefore)
    }

    /// Returns a `@Sendable` sink that runs `SSHEscapeFilter` and writes directly
    /// onto the SSH channel's `.userInteractive` NIO event loop without hopping
    /// through `@MainActor` or `AsyncStream`. Used by `TerminalResponsePipeline`
    /// for Ghostty-encoded keys, terminal query replies, and tmux -CC gateways.
    nonisolated func makeNonisolatedInputSink() -> @Sendable (Data) -> Void {
        let input = directInput
        return { data in
            input.send(data, fromMainActor: false, receiptSentBefore: nil)
        }
    }

    nonisolated func makeNonisolatedResponseInputSink() -> @Sendable (Data, UInt64?) -> Void {
        let input = directInput
        return { data, receiptSentBefore in
            input.send(data, fromMainActor: false, receiptSentBefore: receiptSentBefore)
        }
    }

    func setSize(_ size: TerminalPTY.TerminalSize) throws {
        pty.windowSize = size

        guard usesPTY, stdinWriter != nil else { return }

        // Window-change goes out of band relative to the stdin stream
        // (matches SSHSession); resize/input relative order was never
        // guaranteed on an SSH channel anyway. Resize/resize order is.
        pendingResize = size
        guard resizeTask == nil else { return }
        resizeTask = Task { [weak self] in
            while let self, let writer = self.stdinWriter, let size = self.pendingResize {
                self.pendingResize = nil
                do {
                    try await writer.changeSize(
                        cols: Int(size.cols),
                        rows: Int(size.rows),
                        pixelWidth: Int(size.pixelWidth),
                        pixelHeight: Int(size.pixelHeight)
                    )
                } catch {
                    Self.logger.error("Failed to resize PTY: \(error.localizedDescription)")
                }
            }
            self?.resizeTask = nil
        }
    }

    /// Stop heartbeat probes and force-cancel any in-flight cleanup Task that
    /// may be parked on a NIO close future for a now-dead socket. The probes
    /// would otherwise keep waking the main actor, and the cleanup Task would
    /// hold an event-loop thread until iOS reaped us.
    func pauseForBackground() {
        Self.logger.info("Citadel pauseForBackground")
        // Nil the monitor reference (not just .stop()) so resumeForForeground
        // re-creates it; startHealthMonitoringIfEnabled bails when non-nil.
        healthMonitor?.stop()
        healthMonitor = nil
        cleanupTask?.cancel()
        cleanupTask = nil
        // Its deadline would pass while suspended.
        silenceCheckTask?.cancel()
        silenceCheckTask = nil
    }

    var hasReceivedOutput: Bool { activeOutputState?.didReceiveAnyByte == true }

    /// Asks the server for a sign of life and treats silence as a lost
    /// connection. After a suspension the server may be backing off its
    /// retransmits, so even a live connection can stay silent for a minute; a
    /// dead one looks open for longer. Reconnecting ends whatever the channel
    /// runs, so this is only for a channel that loses nothing by it, such as a
    /// tmux client; `isStillSafe` says whether it still is one afterwards.
    ///
    /// The answer queues behind data already on its way, so the silence starts
    /// over with the last of it. Data alone is no answer: it may have been
    /// waiting in the socket since before the suspension.
    func reconnectIfSilent(isStillSafe: @escaping @MainActor () -> Bool) {
        guard isRunning, silenceCheckTask == nil, onDisconnect != nil, let client else { return }
        // A slow link needs time to repeat what it lost, and pays the most for
        // connecting again.
        let seconds = min(max(3, 10 * (roundTrip ?? 0)), 15)
        let generation = mainChannelGeneration
        silenceCheckTask = Task { [weak self, receiveClock] in
            // A refusal is an answer too, and a closed channel reports itself.
            let answer = Task { _ = try? await client.sendKeepalive() }
            var isSilent = false
            var lastSign = ContinuousClock.now
            while !isSilent, !Task.isCancelled {
                let remaining = ContinuousClock.now.duration(to: lastSign.advanced(by: .seconds(seconds)))
                do {
                    try await withTimeout(seconds: max(0, remaining / .seconds(1))) { await answer.value }
                    break
                } catch {
                    if let received = receiveClock.last, received > lastSign {
                        lastSign = received
                    } else {
                        isSilent = true
                    }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.silenceCheckTask = nil
            guard isSilent, self.client === client, self.mainChannelGeneration == generation,
                  isStillSafe() else { return }
            Self.logger.warning("No answer for \(seconds)s after returning")
            self.reconnect()
        }
    }

    // MARK: - Signs of life

    /// When the connection last delivered anything, on any channel.
    var lastReceived: ContinuousClock.Instant? { receiveClock.last }
    /// Logged in, and not known to be lost.
    var isEstablished: Bool { client != nil && isRunning }

    /// Asks the server for any answer at all. Never called back if the
    /// connection ends first.
    func askForSignOfLife(answered: @escaping @MainActor () -> Void) {
        client?.keepaliveReply().whenSuccess { Task { @MainActor in answered() } }
    }

    /// Whether an attempt to connect may be waiting for the user rather than
    /// for the network, so that nothing should cut it short.
    var mayAwaitUser: Bool {
        openPrompts > 0 || handshake.map { $0.stage != .greeting } == true
    }

    /// The settings for the login to one hop, whose progress `handshake`
    /// follows from here on. `dialing` is `host` or an address it resolved to.
    private func loginSettings(
        for host: String, dialing address: String, port: Int, auth: SSHAuthAttempt,
        hostKeyValidator: SSHHostKeyValidator, bannerSource: String? = nil
    ) -> SSHClientSettings {
        let progress = SSHHandshakeProgress()
        handshake = progress
        var settings = SSHClientSettings(
            host: address,
            port: port,
            authenticationMethod: { progress.observing(auth.method) },
            hostKeyValidator: hostKeyValidator
        )
        settings.algorithms = .all
        // Generous fixed budget — must cover human OTP / host-key entry.
        // The per-attempt `timeout` bounds only TCP connect.
        settings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
        settings.protocolOptions = SSHConnectionHelper.hostCertificateProtocolOptions(forHost: host)
        settings.onUserAuthBanner = { [authBannerBuffer] message, _ in
            progress.noteBanner(message)
            authBannerBuffer.append(message, source: bannerSource)
        }
        return settings
    }

    /// Runs the login `loginSettings` prepared. `abandon` closes what it
    /// waits on, once the attempt is cancelled or its server goes silent.
    private func logIn(
        _ connect: () async throws -> SSHClient, abandon: @escaping @Sendable () -> Void
    ) async throws -> SSHClient {
        let watch = watchHandshake(abandon: abandon)
        defer { watch?.cancel() }
        return try await withTaskCancellationHandler(operation: connect, onCancel: abandon)
    }

    private func watchHandshake(abandon: @escaping @Sendable () -> Void) -> Task<Void, Never>? {
        guard limitsHandshakeSilence, let progress = handshake else { return nil }
        return Task { [weak self, receiveClock] in
            var quietSince = ContinuousClock.now
            while !Task.isCancelled {
                let slept = ContinuousClock.now
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                let stage = progress.stage
                // The user is deciding, or the app was suspended.
                if self.openPrompts > 0 || stage == .choosingCredential || progress.asksForApproval
                    || slept.duration(to: now) > .seconds(5) { quietSince = now }
                quietSince = max(quietSince, receiveClock.last ?? quietSince)
                if quietSince.duration(to: now) > (stage == .greeting ? Self.handshakeSilence : Self.loginSilence) {
                    Self.logger.warning("Server went silent during the handshake")
                    abandon()
                    return
                }
            }
        }
    }

    private func whilePrompting<T>(_ ask: () async throws -> T) async rethrows -> T {
        openPrompts += 1
        defer { openPrompts -= 1 }
        return try await ask()
    }

    /// Gives up on a connection that looks open but delivers nothing. False if
    /// nothing would dial again (auto-reconnect off).
    @discardableResult
    func reconnect() -> Bool {
        guard isRunning, !userInitiatedStop, let onDisconnect else { return false }
        Self.logger.warning("Treating the silent connection as lost")
        isRunning = false
        stdinWriter = nil
        onDisconnect(.networkLost)
        return true
    }

    /// Re-arm health monitoring if the session is still running.
    func resumeForForeground() {
        guard isRunning else { return }
        Self.logger.info("Citadel resumeForForeground")
        startHealthMonitoringIfEnabled()
    }

    // MARK: - Private Methods

    /// One-shot MainActor activation for the initial PTY channel.
    /// Installs `stdinWriter`, transitions to `.running` (clearing progress spinner
    /// and flushing auth banners), starts port forwards & health monitoring, and
    /// then opens `outputState` so all subsequent packets stream synchronously on
    /// the NIO event loop with zero hops.
    private func activateInitialPTYChannel(
        _ outbound: TTYStdinWriter,
        generation: Int,
        outputState: DirectChannelOutputState
    ) {
        guard isRunning, !userInitiatedStop, mainChannelGeneration == generation else {
            outputState.markCancelled()
            outbound.close()
            return
        }
        stdinWriter = outbound
        activeOutputState = outputState

        Self.logger.info("SSH session ready, firing onReady callback")
        transition(to: .running)
        onReady?()

        // Open the output gate AFTER transition(to: .running) so progress clear
        // and auth banners render before the remote shell prompt. Serialized on
        // the channel's NIO event loop so live chunks cannot overtake buffered bytes.
        outputState.openInitialReady(writer: outbound, sink: outputSink)

        startConnectionServices()
    }

    @discardableResult
    private func startConnectionServices() -> PortForwardManager? {
        startHealthMonitoring()
        guard config.portForwardConfig.hasActiveForwards, let client else { return nil }
        let manager = PortForwardManager(client: client, config: config.portForwardConfig)
        manager.onForwardError = { [weak self, weak manager] forward, error in
            guard let self, let manager, self.portForwardManager === manager else { return }
            let message = "Port forward \(forward.displayString) failed: \(error.localizedDescription)"
            Self.logger.error("\(message)")
            self.onClientDiagnostic?(message)
        }
        portForwardManager = manager
        let allowSharedSOCKS = !config.shellOptions.noSession && onClientDiagnostic == nil
        Task { [weak self] in
            guard self?.portForwardManager === manager else { return }
            await manager.startAllForwards(allowSharedSOCKS: allowSharedSOCKS)
        }
        return manager
    }

    /// Moves the pane onto a replacement channel that has shown its ready
    /// marker. Returns the retired channel's output state when adopted so the
    /// caller can serialize retiring the old channel, emitting `MainChannelReset`,
    /// and draining the new channel's buffered bytes on the shared NIO event loop;
    /// returns `nil` when the swap was abandoned or the session ended.
    private func adoptReplacement(
        _ outbound: TTYStdinWriter,
        generation: Int,
        swap: MainChannelSwap,
        outputState: DirectChannelOutputState
    ) -> (adopted: Bool, retiring: DirectChannelOutputState?) {
        guard swap.isWaiting, isRunning, !userInitiatedStop, !Task.isCancelled else {
            swap.finish(.failure(MainChannelSwapError.unavailable))
            return (false, nil)
        }
        let previousOutputState = activeOutputState
        stdinWriter = outbound
        activeOutputState = outputState
        mainChannelGeneration = generation
        remoteExitStatus = outputState.exitStatus
        sessionTask = swap.task
        swap.previous?.cancel()
        try? setSize(pty.windowSize)
        Self.logger.info("Main PTY channel replaced (generation \(generation))")
        swap.finish(.success(()))
        return (true, previousOutputState)
    }

    private func startPTYSession() {
        guard let client = client else { return }

        // Set up agent manager if agent forwarding is enabled
        let agentDelegate: SSHAgentDelegate?
        if config.agentConfig.enabled {
            let manager = SSHAgentManager(
                config: config.agentConfig,
                remoteHost: config.host,
                sessionName: config.displayName
            )
            self.agentManager = manager

            // Forward approval requests to the UI
            agentApprovalTask?.cancel()
            agentApprovalTask = Task { @MainActor [weak self] in
                for await request in manager.approvalRequests {
                    self?.onAgentApprovalRequest?(request)
                }
            }

            agentDelegate = manager.createDelegate()
            Self.logger.info("Agent forwarding enabled for \(self.config.host)")
        } else {
            agentDelegate = nil
        }

        // GPG agent forwarding (parallel to SSH agent forwarding).
        // Uses Citadel's `forwardRemoteUnixSocket` API to bind a Unix
        // socket on the remote and pipe every accepted connection to
        // a per-connection Assuan server via ``GPGAgentManager``. The
        // forward is held open by a long-running Task for the
        // lifetime of the PTY session.
        let unwrappedClient = client
        if config.gpgAgentConfig.enabled {
            let gpgManager = GPGAgentManager(
                config: config.gpgAgentConfig,
                remoteHost: config.host,
                sessionName: config.displayName,
                onWithdrawal: { [weak self] requestID in
                    // Hop to MainActor for the callback dispatch —
                    // onWithdrawal can be invoked from a nonisolated
                    // cancellation handler as well as MainActor
                    // cleanup paths.
                    Task { @MainActor [weak self] in
                        self?.onGPGAgentApprovalWithdrawn?(requestID)
                    }
                }
            )
            self.gpgAgentManager = gpgManager

            // Weak self — without this the strong upgrade below kept
            // GPGAgentManager and the whole session alive after
            // disconnect, because the publisher's AsyncSequence never
            // completes. Cancel via `cleanup()` is the only exit.
            // Single-publisher pump for incoming requests. Withdrawals
            // ride the GPGAgentManager.onWithdrawal closure that was
            // passed at init — that path is synchronous and survives
            // pump cancellation.
            gpgApprovalTask = Task { @MainActor [weak self] in
                for await request in gpgManager.approvalRequestPublisher.values {
                    self?.onGPGAgentApprovalRequest?(request)
                }
            }

            // Resolve `{HOME}` / `{UID}` placeholders by probing the
            // remote (`id -u` / `$HOME`) before the streamlocal
            // forward request. sshd's bind(2) does no expansion, so
            // the path we send must be the literal absolute path the
            // remote user owns. See GPGRemotePathResolver for the
            // probe command and parsing rules.
            let configuredPath = config.gpgAgentConfig.remoteSocketPath
            let host = config.host

            gpgForwardTask = Task { [weak self] in
                // Liveness check only: the body runs off the captured client.
                guard self != nil else { return }
                let resolvedPath: String
                do {
                    let resolution = try await GPGRemotePathResolver.resolve(
                        path: configuredPath,
                        usingCitadel: unwrappedClient
                    )
                    resolvedPath = resolution.path
                    if resolution.substituted {
                        Self.logger.info("GPG forward path probed: '\(configuredPath)' → '\(resolvedPath)' (remote UID \(resolution.remoteUID ?? "?"))")
                    }
                } catch {
                    Self.logger.warning("GPG forward path probe failed for \(host): \(error.localizedDescription)")
                    return
                }
                do {
                    try await unwrappedClient.forwardRemoteUnixSocket(
                        remotePath: resolvedPath,
                        handleChannel: { channel in
                            // Adapt the NIO channel to AsyncBytePipe on
                            // its event loop, then hand the pipe to
                            // GPGAgentManager from a fresh Task. We
                            // return success from the channel-init
                            // callback synchronously — the long-lived
                            // serve loop runs independently.
                            do {
                                let pipe = try CitadelStreamLocalPipe.install(on: channel)
                                Task { @MainActor in
                                    await gpgManager.serve(stream: pipe)
                                }
                                return channel.eventLoop.makeSucceededVoidFuture()
                            } catch {
                                return channel.eventLoop.makeFailedFuture(error)
                            }
                        },
                        body: { @Sendable in
                            // Keep the forward alive for as long as the
                            // PTY session lives. Sleeping in a loop is
                            // the simplest cancellable wait — when the
                            // Task is cancelled, Task.sleep throws and
                            // Citadel tears down the forward.
                            while !Task.isCancelled {
                                try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                            }
                        }
                    )
                } catch is CancellationError {
                    // Expected on session teardown.
                } catch {
                    // The most common failure mode here is the server
                    // returning REQUEST_FAILURE for our
                    // `streamlocal-forward@openssh.com` global request,
                    // which NIOSSH surfaces as `globalRequestRefused`
                    // (NIOSSHError code 1). With UID/HOME already
                    // probed and substituted, the most likely root
                    // causes are sshd config (AllowStreamLocalForwarding)
                    // or a missing parent directory on the remote.
                    let detail = error.localizedDescription
                    Self.logger.warning("""
                    GPG agent forwarding failed for \(resolvedPath): \(detail)
                    Common causes: (1) sshd has `AllowStreamLocalForwarding no` (or `local`) \
                    in sshd_config; (2) the parent directory doesn't exist — run \
                    `mkdir -p $(dirname '\(resolvedPath)')` once on the server. \
                    If you specifically see "address already in use" from a stale socket, \
                    `StreamLocalBindUnlink yes` will unlink before bind — but it's \
                    server-wide and lets new connections stomp existing ones, so use it \
                    sparingly.
                    """)
                }
            }

            Self.logger.info("GPG agent forwarding requested for \(self.config.host) (path template: \(configuredPath))")
        }

        if config.askpassConfig.enabled {
            startAskpassForwarding(client: client)
        }

        sessionTask = makeMainChannelTask(
            client: client,
            command: config.effectiveExecCommand,
            agentDelegate: agentDelegate,
            generation: mainChannelGeneration,
            swap: nil
        )
    }

    /// Swaps the pane's PTY channel for one running `execCommand` on this
    /// connection. The old channel keeps the pane until the new one shows
    /// `readyMarker`, so `fallbackCommand` is never needed here.
    func replaceMainChannel(execCommand: String, fallbackCommand: String, readyMarker: Data) async throws {
        guard isRunning, !userInitiatedStop, let client, pendingChannelSwap == nil else {
            throw MainChannelSwapError.unavailable
        }
        let swap = MainChannelSwap(previous: sessionTask, readyMarker: readyMarker)
        pendingChannelSwap = swap
        defer { pendingChannelSwap = nil }
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: mainChannelReadyTimeout)
            guard !Task.isCancelled else { return }
            swap.abandon()
        }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            swap.ready = ready
            swap.task = makeMainChannelTask(
                client: client,
                command: execCommand,
                agentDelegate: agentManager?.createDelegate(),
                generation: nextMainChannelGeneration(),
                swap: swap
            )
        }
    }

    private func nextMainChannelGeneration() -> Int {
        lastMainChannelGeneration &+= 1
        return lastMainChannelGeneration
    }

    /// Runs one PTY channel on `client` until it ends. Only the channel of the
    /// current `mainChannelGeneration` may end the session.
    private func makeMainChannelTask(
        client: SSHClient,
        command: String?,
        agentDelegate: SSHAgentDelegate?,
        generation: Int,
        swap: MainChannelSwap?
    ) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            guard let self = self else {
                swap?.finish(.failure(MainChannelSwapError.unavailable))
                return
            }

            let outputState = DirectChannelOutputState(swapMarker: swap?.readyMarker)
            var channelError: Error?
            do {
                let terminalSize = self.pty.windowSize

                let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: self.config.effectiveTerminalType,
                    terminalCharacterWidth: Int(terminalSize.cols),
                    terminalRowHeight: Int(terminalSize.rows),
                    terminalPixelWidth: Int(terminalSize.pixelWidth),
                    terminalPixelHeight: Int(terminalSize.pixelHeight),
                    terminalModes: SSHConnectionHelper.defaultPTYTerminalModes
                )

                Self.logger.info("Opening PTY session with size \(terminalSize.rows)x\(terminalSize.cols)")

                // Build environment variable requests for locale
                // Uses LocaleHelper to produce clean POSIX locales (e.g., "en_US.UTF-8")
                // that work on Linux servers without iOS regional modifiers
                // Only set LANG (not LC_ALL) to allow users to customize individual LC_* categories
                var envVars: [SSHChannelRequestEvent.EnvironmentRequest] = []
                if let userLocale = LocaleHelper.effectiveLocale {
                    envVars.append(SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: "LANG", value: userLocale))
                }

                // Identify the client to the remote host. LC_* is the only namespace
                // stock ssh_config/sshd_config forward; servers without AcceptEnv LC_*
                // drop these silently (wantReply: false, so nothing fails).
                for envVar in TerminalIdentity.forwardedVariables(paneToken: self.paneToken) {
                    envVars.append(SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: envVar.name, value: envVar.value))
                }

                Self.logger.info("PTY session: pty-req sent, awaiting first inbound byte")

                let sink = self.outputSink

                let triggerSwapAdoption: @Sendable (Data, TTYStdinWriter) -> Void = { [weak self] held, writer in
                    guard let swap else { return }
                    let adoptionTask = Task<Void, Never> { @MainActor [weak self] in
                        let result: (adopted: Bool, retiring: DirectChannelOutputState?)
                        if let self {
                            result = self.adoptReplacement(
                                writer,
                                generation: generation,
                                swap: swap,
                                outputState: outputState
                            )
                        } else {
                            swap.finish(.failure(MainChannelSwapError.unavailable))
                            result = (false, nil)
                        }
                        outputState.finishSwapAdoption(
                            adopted: result.adopted,
                            held: held,
                            writer: writer,
                            retiring: result.retiring,
                            sink: sink
                        )
                    }
                    outputState.setSwapAdoptionTask(adoptionTask)
                }

                let onReadyHandler: @Sendable (TTYStdinWriter) -> Void = { [weak self] outbound in
                    if let deferredHeld = outputState.setWriter(outbound) {
                        triggerSwapAdoption(deferredHeld, outbound)
                    }
                    guard swap == nil else { return }
                    let activationTask = Task<Void, Never> { @MainActor [weak self] in
                        self?.activateInitialPTYChannel(outbound, generation: generation, outputState: outputState)
                    }
                    outputState.setInitialActivationTask(activationTask)
                }

                let onOutputHandler: @Sendable (ExecCommandOutput) -> Void = { output in
                    switch output {
                    case .stdout(let buffer), .stderr(let buffer):
                        outputState.handleBytes(
                            buffer,
                            sink: sink,
                            onFirstByte: { count in
                                Self.logger.info("PTY session: first inbound byte received (n=\(count) bytes)")
                            },
                            onSwapReady: triggerSwapAdoption,
                            onSwapAbandoned: { byteCount, writer in
                                Self.logger.error("Replacement channel sent \(byteCount) bytes without its ready marker; abandoning")
                                writer?.close()
                                guard let swap else { return }
                                Task { @MainActor in
                                    swap.abandon()
                                }
                            }
                        )

                    case .exitStatus(let code):
                        // Shell exited normally - deterministic signal (user typed exit or Ctrl+D).
                        // Recorded synchronously on the NIO event loop inside per-channel state so
                        // channel completion on MainActor cannot race ahead of an async actor hop
                        // and misclassify a normal exit as an unexpected disconnect.
                        Self.logger.info("Received exit status: \(code)")
                        outputState.recordExitStatus(code)
                    }
                }

                // Use direct event-loop PTY callbacks to eliminate per-packet
                // AsyncThrowingStream + Swift Concurrency executor hops.
                if swap == nil && !self.usesPTY {
                    let stream: SSHExecReadGate.Stream
                    if let command {
                        stream = try await SSHExecReadGate.open(
                            CancellationSSHClientBox(client), command: command, environment: envVars
                        )
                    } else {
                        guard let transport = self.shellTransport else { throw SSHError.notConnected }
                        stream = try await SSHExecReadGate.openShell(on: transport, environment: envVars)
                    }
                    let (channel, events, reads) = stream
                    defer { self.execInput = nil; channel.close(promise: nil) }
                    try Task.checkCancellation()
                    self.execInput = channel
                    if self.config.shellOptions.nullStdin { channel.close(mode: .output, promise: nil) }
                    self.transition(to: .running)
                    self.onReady?()
                    self.startConnectionServices()
                    let normalizer = LFNormalizer()
                    for try await event in events {
                        try Task.checkCancellation()
                        switch event {
                        case .stdout(let bytes), .stderr(let bytes):
                            sink.emit(normalizer.normalize(Data(bytes.readableBytesView)))
                            reads.consumed(bytes.readableBytes, on: channel)
                        case .exitStatus(let code):
                            outputState.recordExitStatus(code)
                        }
                    }
                } else if let execCommand = command {
                    try await client.withPTYExecDirect(
                        ptyRequest,
                        command: execCommand,
                        environment: envVars,
                        agentDelegate: agentDelegate,
                        onReady: onReadyHandler,
                        onOutput: onOutputHandler
                    )
                } else {
                    try await client.withPTYDirect(
                        ptyRequest,
                        environment: envVars,
                        agentDelegate: agentDelegate,
                        onReady: onReadyHandler,
                        onOutput: onOutputHandler
                    )
                }

                if self.usesPTY && !outputState.didReceiveAnyByte {
                    Self.logger.error("PTY session ended before any inbound bytes — pty-req or shell-req likely rejected by server")
                }

            } catch let failure as SSHClient.CommandFailed {
                // Citadel can finish the stream by throwing the remote exit code.
                outputState.recordExitStatus(failure.exitCode)
            } catch {
                channelError = error
            }

            // Deliver short-lived channels' buffered bytes before tearing down.
            await outputState.waitForPendingDrainIfNeeded()
            guard self.mainChannelGeneration == generation else {
                swap?.finish(.failure(channelError ?? MainChannelSwapError.unavailable))
                return
            }
            guard self.isRunning else { return }
            self.isRunning = false
            self.stdinWriter = nil
            self.activeOutputState = nil
            self.remoteExitStatus = outputState.exitStatus ?? self.remoteExitStatus

            // A remote exit, including a nonzero command result, is definitive.
            // Only a transport failure without a status can trigger reconnect.
            if self.userInitiatedStop || self.remoteExitStatus != nil {
                self.fireSessionEnd()
                return
            }
            if let error = channelError {
                Self.logger.error("SSH channel error: \(error.localizedDescription)")
                if !Self.isChannelEOF(error) { self.transition(to: .failed) }
            }
            if let onDisconnect = self.onDisconnect {
                let lost = channelError.map { Self.isTCPShutdown($0) } ?? false
                onDisconnect(lost ? .networkLost : .serverClosed)
            } else {
                if let channelError {
                    if let report = self.onClientDiagnostic { report(channelError.localizedDescription) }
                    else { self.onOutput?("\r\n[Connection lost]\r\n") }
                }
                self.fireSessionEnd()
            }
        }
    }

    // MARK: - Remote credential requests

    /// Prepares `~/.rootshell` and holds a streamlocal forward to
    /// ``RemoteAskpassServer`` until cancelled. Failures are logged and
    /// leave the session untouched.
    private func startAskpassForwarding(client: SSHClient) {
        stopAskpassForwarding()
        let server = RemoteAskpassServer(
            config: config,
            sessionName: config.displayName,
            onRequest: { [weak self] request in
                guard let handler = self?.onAskpassRequest else { return request.completion(nil) }
                handler(request)
            },
            onWithdrawal: { [weak self] id in self?.onAskpassRequestWithdrawn?(id) }
        )
        askpassServer = server

        let socketID = RemoteAskpassSetup.socketID(paneToken: paneToken)
        let host = config.host
        askpassForwardTask = Task {
            do {
                let path = try await RemoteAskpassSetup.prepare(socketID: socketID, usingCitadel: client)
                try await client.forwardRemoteUnixSocket(
                    remotePath: path,
                    handleChannel: { channel in
                        do {
                            let pipe = try CitadelStreamLocalPipe.install(on: channel)
                            Task { @MainActor in await server.serve(stream: pipe) }
                            return channel.eventLoop.makeSucceededVoidFuture()
                        } catch {
                            return channel.eventLoop.makeFailedFuture(error)
                        }
                    },
                    body: { @Sendable in
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(60))
                        }
                    }
                )
            } catch is CancellationError {
                // Session teardown.
            } catch {
                Self.logger.warning("""
                Credential request forwarding failed for \(host): \(error.localizedDescription). \
                Check that sshd allows `AllowStreamLocalForwarding`.
                """)
            }
        }
    }

    private func stopAskpassForwarding() {
        askpassForwardTask?.cancel()
        askpassForwardTask = nil
        askpassServer?.shutdown()
        askpassServer = nil
    }

    private func cleanup() {
        directInput.setPredictionProbe(nil)
        sessionTask?.cancel()
        sessionTask = nil
        activeOutputState?.markCancelled()
        activeOutputState = nil
        pendingChannelSwap?.abandon()
        shellTransport = nil
        execInput = nil
        stdinWriter = nil
        pendingResize = nil
        agentApprovalTask?.cancel()
        agentApprovalTask = nil
        agentManager = nil
        gpgForwardTask?.cancel()
        gpgForwardTask = nil
        // Order matters: drain pending approvals (resumes their
        // continuations + fires `onWithdrawal` per id, synchronously)
        // BEFORE cancelling the pump. If we cancelled the pump first
        // it wouldn't change correctness now (withdrawals don't ride
        // the pump anymore), but keeping the order intentional makes
        // it obvious the synchronous path doesn't need the pump.
        gpgAgentManager?.cancelPendingApprovals()
        gpgApprovalTask?.cancel()
        gpgApprovalTask = nil
        gpgAgentManager = nil
        stopAskpassForwarding()

        // Stop health monitoring
        healthMonitor?.stop()
        healthMonitor = nil
        silenceCheckTask?.cancel()
        silenceCheckTask = nil

        // Capture references before nil'ing so the Task can use them
        let managerToStop = portForwardManager
        let adHocManagerToStop = adHocPortForwardManager
        let clientToClose = client
        let jumpClientToClose = jumpClient

        portForwardManager = nil
        adHocPortForwardManager = nil
        client = nil
        jumpClient = nil

        // Single coordinated cleanup Task - order matters:
        // 1. Stop port forwards first (closes listeners and cancels tasks)
        // 2. Then close SSH clients (closes all channels including DirectTCPIP tunnels)
        //
        // Each close gets a hard timeout: NIO will park indefinitely waiting for
        // a TCP teardown ACK that never arrives if the socket died during iOS
        // suspension. We'd rather leak a closed-but-unconfirmed NIO channel
        // (kernel reclaims the FD) than hold an event-loop thread forever.
        cleanupTask?.cancel()
        cleanupTask = Task {
            do {
                try await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    await managerToStop?.stopAllForwards()
                }
            } catch {
                Self.logger.warning("Port forward cleanup timed out — abandoning")
            }
            do {
                try await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    await adHocManagerToStop?.stopAllForwards()
                }
            } catch {
                Self.logger.warning("Ad hoc forward cleanup timed out — abandoning")
            }
            do {
                try await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await clientToClose?.close()
                }
            } catch {
                Self.logger.warning("Citadel client close timed out — abandoning")
            }
            do {
                try await withTimeout(seconds: Self.cleanupTimeoutSeconds) {
                    try? await jumpClientToClose?.close()
                }
            } catch {
                Self.logger.warning("Jump client close timed out — abandoning")
            }
        }
    }


    // MARK: - Health Monitoring

    /// Start connection health monitoring
    private func startHealthMonitoring() {
        // Check if health monitoring is enabled in settings (defaults to true)
        let healthMonitoringEnabled = SettingsStore.shared.value(Settings.Connections.healthMonitoring)
        guard healthMonitoringEnabled else { return }
        guard let client = client else { return }

        // Get configured probe interval (defaults to 15 seconds)
        let probeInterval = TimeInterval(SettingsStore.shared.value(Settings.Connections.healthProbeInterval))

        let monitor = ConnectionHealthMonitor(client: client, pingInterval: probeInterval)
        monitor.onHealthUpdate = { [weak self] health in
            if let milliseconds = health.rttMilliseconds { self?.roundTrip = milliseconds / 1000 }
            self?.onHealthUpdate?(health)
        }
        monitor.start()
        self.healthMonitor = monitor
    }

    /// Update the health monitoring probe interval
    func updateHealthProbeInterval(_ newInterval: TimeInterval) {
        healthMonitor?.updateInterval(newInterval)
    }

    /// Stop health monitoring (called when setting is disabled)
    func stopHealthMonitoring() {
        guard healthMonitor != nil else { return }
        healthMonitor?.stop()
        healthMonitor = nil
        onHealthUpdate?(ConnectionHealth.initial)
    }

    /// Start health monitoring if enabled in settings and connected
    func startHealthMonitoringIfEnabled() {
        guard healthMonitor == nil else { return }
        guard client != nil else { return }
        startHealthMonitoring()
    }

    // MARK: - Authentication Helpers (delegated to SSHConnectionHelper)

    private func buildAuthMethod(for config: SSHConfig) async throws -> SSHAuthAttempt {
        // Unlocking a key can ask for Face ID.
        try await whilePrompting {
            try await SSHConnectionHelper.buildAuthMethod(
                for: config,
                sessionName: config.displayName,
                onKeyboardInteractiveChallenge: promptingForChallenge
            )
        }
    }

    private var promptingForChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? {
        onKeyboardInteractiveChallenge.map { answer in
            { [weak self] challenge in
                guard let self else { return nil }
                return await self.whilePrompting { await answer(challenge) }
            }
        }
    }

    private func buildAuthMethod(for jumpConfig: SSHConfig.JumpHostConfig) async throws -> SSHAuthAttempt {
        try await whilePrompting {
            try await SSHConnectionHelper.buildAuthMethod(
                for: jumpConfig,
                sessionName: "[Jump Host] \(jumpConfig.displayName)",
                onKeyboardInteractiveChallenge: promptingForChallenge
            )
        }
    }

    private func buildHostKeyValidator(for host: String, port: Int, label: String?) -> SSHHostKeyValidator {
        let ask = onHostKeyValidation.map { validate in
            { [weak self] (request: HostKeyValidationRequest) async -> HostKeyValidationResult in
                guard let self else { return .reject }
                return await self.whilePrompting { await validate(request) }
            }
        }
        return SSHConnectionHelper.buildHostKeyValidator(for: host, port: port, label: label, onValidation: ask)
    }

    /// Categorize an error into a disconnect reason for the reconnection manager
    private static func categorizeDisconnectReason(_ error: Error) -> ReconnectionManager.DisconnectReason {
        let description = error.localizedDescription.lowercased()

        // Check for network-related errors
        if description.contains("network") ||
           description.contains("internet") ||
           description.contains("connection reset") ||
           description.contains("connection refused") ||
           description.contains("no route to host") ||
           description.contains("unreachable") {
            return .networkLost
        }

        // Check for timeout errors
        if description.contains("timeout") ||
           description.contains("timed out") {
            return .timeout
        }

        // Check for server-initiated close
        if description.contains("closed") ||
           description.contains("disconnected") ||
           description.contains("terminated") {
            return .serverClosed
        }

        // Default to generic error
        return .error(error.localizedDescription)
    }

    /// Check if the error represents a TCP shutdown (network failure)
    /// This is the definitive signal that the TCP connection was lost unexpectedly
    private static func isTCPShutdown(_ error: Error) -> Bool {
        // Check for NIOSSHError.tcpShutdown
        if let sshError = error as? NIOSSHError {
            return sshError.type == .tcpShutdown
        }

        // Also check string representation as fallback
        let description = String(describing: error)
        return description.contains("tcpShutdown") || description.contains("NIOSSHError.tcpShutdown")
    }

    /// Check if the error represents a normal channel close (EOF)
    private static func isChannelEOF(_ error: Error) -> Bool {
        // Check for NIO ChannelError.eof
        if let channelError = error as? ChannelError {
            switch channelError {
            case .eof, .alreadyClosed, .inputClosed, .outputClosed:
                return true
            default:
                return false
            }
        }

        // Also check string representation as fallback
        let description = String(describing: error)
        return description.contains("eof") || description.contains("ChannelError error 6")
    }

    private func categorizeError(_ error: Error) -> Error {
        // Check for Citadel SSHClientError - conforms to Error but not LocalizedError,
        // so NSError bridging produces opaque "error N" messages
        if let sshClientError = error as? SSHClientError {
            switch sshClientError {
            case .allAuthenticationOptionsFailed,
                 .unsupportedPasswordAuthentication,
                 .unsupportedPrivateKeyAuthentication,
                 .unsupportedKeyboardInteractiveAuthentication,
                 .unsupportedHostBasedAuthentication:
                return SSHJumpError.authenticationFailed(
                    host: connectingJumpHost ?? config.host,
                    isJumpHost: connectingJumpHost != nil
                )
            case .channelCreationFailed:
                return SSHConnectionError.sshError(host: config.host, detail: "Failed to open SSH channel")
            @unknown default:
                return SSHConnectionError.sshError(host: config.host, detail: String(describing: sshClientError))
            }
        }

        // Check for host key rejection
        if error is HostKeyRejectedError || error is InvalidHostKey {
            return SSHJumpError.hostKeyRejected(
                host: connectingJumpHost ?? config.host,
                isJumpHost: connectingJumpHost != nil
            )
        }

        // Check for NIOSSHError - these produce useless "error 1" when bridged to NSError
        if let sshError = error as? NIOSSHError {
            return SSHConnectionError(nioSSHError: sshError, host: config.host)
        }

        // Check for NIOConnectionError - Happy Eyeballs / TCP connection failures
        if let connError = error as? NIOConnectionError {
            return SSHConnectionError(nioConnectionError: connError, host: config.host)
        }

        // Check for Citadel login timeout (distinct from TCP connect timeout).
        // CitadelError.loginTimeout fires when the SSH handshake + auth exceeds
        // the configured loginTimeout. This timer covers host-key approval too,
        // so it's not specifically an auth failure — map to connectionTimeout
        // to show a clear "timed out" message without triggering re-auth flow.
        // NIO's ChannelError.connectTimeout (TCP-level) is left unmapped and
        // falls through to the default, preserving its connection-failure semantics.
        if let citadelError = error as? CitadelError, citadelError == .loginTimeout {
            return SSHError.connectionTimeout
        }

        // Return original error
        return error
    }

    /// Execute an async operation with a timeout
    /// Used for Citadel connections which don't expose granular timeout control
    private func withConnectionTimeout<T>(
        _ operation: @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            // Add the actual operation
            group.addTask {
                try await operation()
            }

            // Add a timeout task
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(Self.connectionTimeout * 1_000_000_000))
                throw SSHError.connectionTimeout
            }

            // Wait for the first task to complete
            guard let result = try await group.next() else {
                throw SSHError.connectionTimeout
            }

            // Cancel the remaining task
            group.cancelAll()

            return result
        }
    }

    nonisolated deinit {
        sessionTask?.cancel()
    }
}

/// Thread-safe outbound stdin + escape-filter pipeline for `CitadelSSHSession`.
/// Runs `SSHEscapeFilter` and enqueues `TTYStdinWriter.writeImmediate(_:)` under
/// one unfair lock so MainActor printable keystrokes and off-main Ghostty
/// response-pipe keystrokes stay strictly FIFO with zero async hops.
nonisolated final class CitadelSSHDirectInputState: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.rootshell", category: "CitadelSSHSession")

    struct StdinSink {
        let write: (ByteBuffer, _ trackCompletion: Bool) -> EventLoopFuture<Void>?
    }

    private enum EscapeEffect {
        case notReady
        case echo(String)
        case disconnect
        case showConnectionInfo
        case listForwards
    }

    private enum ProbeAction {
        case write(probe: SSHPredictionAckProbe, sentAt: UInt64, written: EventLoopFuture<Void>)
        case localConsume(probe: SSHPredictionAckProbe, sentAt: UInt64)
    }

    private final class EffectCollector {
        var effects: [EscapeEffect] = []
    }

    private struct State {
        var isRunning = false
        var sink: StdinSink?
        /// Set while typing prediction wants server receipts for writes.
        var predictionProbe: SSHPredictionAckProbe?
        /// The newest write; done once it and all before it left the channel.
        var lastWritten: EventLoopFuture<Void>?
        /// Timestamp of the latest `@MainActor` typed input awaiting a direct write receipt.
        var mainActorReceiptSentBefore: UInt64?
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

    private struct Handlers {
        var onEcho: (@Sendable (String) -> Void)?
        var onDisconnect: (@Sendable () -> Void)?
        var onShowConnectionInfo: (@Sendable () -> Void)?
        var onListForwards: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let handlers = OSAllocatedUnfairLock(initialState: Handlers())

    func configureHandlers(
        onEcho: @escaping @Sendable (String) -> Void,
        onDisconnect: @escaping @Sendable () -> Void,
        onShowConnectionInfo: @escaping @Sendable () -> Void,
        onListForwards: @escaping @Sendable () -> Void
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

    func setWriter(_ writer: TTYStdinWriter?) {
        guard let writer else {
            setSink(nil)
            return
        }
        setSink(StdinSink { buffer, trackCompletion in
            if trackCompletion {
                let promise = writer.eventLoop.makePromise(of: Void.self)
                writer.writeImmediate(buffer, promise: promise)
                return promise.futureResult
            } else {
                writer.writeImmediate(buffer)
                return nil
            }
        })
    }

    func setSink(_ sink: StdinSink?) {
        state.withLock {
            $0.sink = sink
            $0.lastWritten = nil
        }
    }

    /// Calls back once all input given to `send` so far has left the channel.
    func whenWritten(_ done: @escaping @Sendable () -> Void) {
        guard let written = state.withLock({ $0.lastWritten }) else { return done() }
        written.whenComplete { _ in done() }
    }

    func resetEscapeFilter() {
        state.withLock { $0.escapeFilter.reset() }
    }

    func setPredictionProbe(_ probe: SSHPredictionAckProbe?) {
        let old = state.withLock { s in
            let old = s.predictionProbe
            s.predictionProbe = probe
            s.mainActorReceiptSentBefore = nil
            return old
        }
        old?.stop()
    }

    func requestPredictionReceipt(sentBefore: UInt64) {
        state.withLock { s in
            if s.predictionProbe != nil {
                s.mainActorReceiptSentBefore = max(s.mainActorReceiptSentBefore ?? 0, sentBefore)
            }
        }
    }

    func send(_ data: Data, fromMainActor: Bool = true, receiptSentBefore: UInt64? = nil) {
        let (effects, probeAction): ([EscapeEffect], ProbeAction?) = state.withLock { s in
            let tookMainActorSentBefore: UInt64?
            if fromMainActor, let requested = s.mainActorReceiptSentBefore {
                s.mainActorReceiptSentBefore = nil
                tookMainActorSentBefore = requested
            } else {
                tookMainActorSentBefore = nil
            }
            let carrySentBefore: UInt64? = switch (receiptSentBefore, tookMainActorSentBefore) {
            case (let a?, let b?): max(a, b)
            case (let a?, nil): a
            case (nil, let b?): b
            case (nil, nil): nil
            }

            guard s.isRunning, let sink = s.sink else {
                let fallback: ProbeAction? = if let sentAt = carrySentBefore, let probe = s.predictionProbe {
                    .localConsume(probe: probe, sentAt: sentAt)
                } else {
                    nil
                }
                return ([.notReady], fallback)
            }
            s.collector.effects.removeAll(keepingCapacity: true)
            let filtered = s.escapeFilter.filter(data)
            var probeAction: ProbeAction?
            if !filtered.isEmpty {
                var buffer = ByteBufferAllocator().buffer(capacity: filtered.count)
                buffer.writeBytes(filtered)
                s.lastWritten = sink.write(buffer, true)
                if let sentAt = carrySentBefore, let probe = s.predictionProbe, let written = s.lastWritten {
                    probeAction = .write(probe: probe, sentAt: sentAt, written: written)
                }
            } else if let sentAt = carrySentBefore, let probe = s.predictionProbe {
                probeAction = .localConsume(probe: probe, sentAt: sentAt)
            }
            guard !s.collector.effects.isEmpty else { return ([], probeAction) }
            let collected = s.collector.effects
            s.collector.effects.removeAll(keepingCapacity: true)
            return (collected, probeAction)
        }

        switch probeAction {
        case .write(let probe, let sentAt, let written):
            probe.noteWrite(sentAt: sentAt, written: written)
        case .localConsume(let probe, let sentAt):
            probe.noteLocalConsume(sentAt: sentAt)
        case nil:
            break
        }
        guard !effects.isEmpty else { return }
        let currentHandlers = handlers.withLock { $0 }
        for effect in effects {
            switch effect {
            case .notReady:
                Self.logger.warning("Cannot send input: session not ready")
            case .echo(let text):
                currentHandlers.onEcho?(text)
            case .disconnect:
                currentHandlers.onDisconnect?()
            case .showConnectionInfo:
                currentHandlers.onShowConnectionInfo?()
            case .listForwards:
                currentHandlers.onListForwards?()
            }
        }
    }
}

/// How far a connection attempt has come. From the login on, a wait can be
/// the user's rather than the network's.
private nonisolated final class SSHHandshakeProgress: Sendable {
    enum Stage { case greeting, choosingCredential, loggingIn }
    private let current = OSAllocatedUnfairLock(initialState: Stage.greeting)

    private let hasLink = OSAllocatedUnfairLock(initialState: false)

    var stage: Stage { current.withLock { $0 } }
    /// The server sent a login notice with a link: it may be waiting for the
    /// user to approve the login in a browser. Any other notice is just text.
    var asksForApproval: Bool { hasLink.withLock { $0 } }

    func noteBanner(_ message: String) {
        if message.contains("://") { hasLink.withLock { $0 = true } }
    }

    func observing(_ method: SSHAuthenticationMethod) -> SSHAuthenticationMethod {
        .custom(Observer(method: method, progress: self))
    }

    private final class Observer: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
        private let method: SSHAuthenticationMethod
        private let progress: SSHHandshakeProgress

        init(method: SSHAuthenticationMethod, progress: SSHHandshakeProgress) {
            self.method = method
            self.progress = progress
        }

        func nextAuthenticationType(
            availableMethods: NIOSSHAvailableUserAuthenticationMethods,
            nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
        ) {
            progress.current.withLock { $0 = .choosingCredential }
            nextChallengePromise.futureResult.whenComplete { [progress] _ in
                progress.current.withLock { $0 = .loggingIn }
            }
            method.nextAuthenticationType(availableMethods: availableMethods, nextChallengePromise: nextChallengePromise)
        }

        func serverSignatureAlgorithmsReceived(_ algorithms: [String]) {
            method.serverSignatureAlgorithmsReceived(algorithms)
        }

        func respondToKeyboardInteractiveChallenge(
            name: String, instruction: String, prompts: [NIOSSHKeyboardInteractivePrompt],
            responsePromise: EventLoopPromise<[String]>
        ) {
            method.respondToKeyboardInteractiveChallenge(
                name: name, instruction: instruction, prompts: prompts, responsePromise: responsePromise)
        }

        func authenticationSucceededPartially() { method.authenticationSucceededPartially() }
    }
}

/// Notes when a connection last delivered data.
private nonisolated final class ReceiveClock: Sendable {
    private let instant = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    var last: ContinuousClock.Instant? { instant.withLock { $0 } }

    func makeHandler() -> some ChannelInboundHandler & Sendable { Handler(clock: self) }

    private final class Handler: ChannelInboundHandler, Sendable {
        typealias InboundIn = ByteBuffer
        private let clock: ReceiveClock

        init(clock: ReceiveClock) { self.clock = clock }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            clock.instant.withLock { $0 = .now }
            context.fireChannelRead(data)
        }
    }
}

/// Lock-protected per-channel inbound delivery state for `withPTYDirect` / `withPTYExecDirect`.
/// Buffers only during the brief initial `.running` transition or a `replaceMainChannel` swap;
/// in steady state (`.streaming`), passes chunks directly to `OutputSink` on the NIO event loop.
///
/// Buffered drains and the transition to `.streaming` are serialized on the channel's own NIO
/// `EventLoop` so live packets delivered by `handleBytes` on that loop can never overtake
/// buffered startup or replacement bytes.
private nonisolated final class DirectChannelOutputState: @unchecked Sendable {
    private enum Phase {
        case awaitingInitialReady([Data])
        case awaitingSwapMarker(held: Data, scanner: MainChannelMarkerScanner)
        /// Ready marker arrived before `setWriter` completed; hold subsequent bytes until `setWriter` runs.
        case awaitingSwapWriter(held: Data, pendingAfterMarker: [Data])
        case adoptingSwap(pendingAfterMarker: [Data])
        case streaming
        case abandoned
    }

    private struct State {
        var phase: Phase
        var firstByteLogged = false
        var exitStatus: Int32?
        var writer: TTYStdinWriter?
        var initialActivationTask: Task<Void, Never>?
        var startupDrainFuture: EventLoopFuture<Void>?
        var swapAdoptionTask: Task<Void, Never>?
        var swapDrainFuture: EventLoopFuture<Void>?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(swapMarker: Data?) {
        let initialPhase: Phase
        if let swapMarker {
            initialPhase = .awaitingSwapMarker(
                held: Data(),
                scanner: MainChannelMarkerScanner(marker: swapMarker)
            )
        } else {
            initialPhase = .awaitingInitialReady([])
        }
        self.state = OSAllocatedUnfairLock(initialState: State(phase: initialPhase))
    }

    var didReceiveAnyByte: Bool {
        state.withLock { $0.firstByteLogged }
    }

    var exitStatus: Int32? {
        state.withLock { $0.exitStatus }
    }

    func recordExitStatus(_ code: Int) {
        state.withLock { $0.exitStatus = Int32(clamping: code) }
    }

    func setInitialActivationTask(_ task: Task<Void, Never>) {
        state.withLock { $0.initialActivationTask = task }
    }

    func setSwapAdoptionTask(_ task: Task<Void, Never>) {
        state.withLock { $0.swapAdoptionTask = task }
    }

    /// Awaits completion of any pending initial activation or replacement adoption
    /// and its serialized event-loop drain so a short-lived channel's buffered
    /// output reaches the terminal before completion/teardown runs.
    func waitForPendingDrainIfNeeded() async {
        let activationTask = state.withLock { $0.initialActivationTask }
        await activationTask?.value
        if let drainFuture = state.withLock({ $0.startupDrainFuture }) {
            _ = try? await drainFuture.get()
        }

        let adoptionTask = state.withLock { $0.swapAdoptionTask }
        await adoptionTask?.value
        if let swapFuture = state.withLock({ $0.swapDrainFuture }) {
            _ = try? await swapFuture.get()
        }
    }

    /// Stores the channel's writer. If a replacement channel's ready marker already
    /// arrived before `onReady`, transitions to `.adoptingSwap` and returns the held
    /// bytes so the caller can launch adoption immediately. If the channel was already
    /// abandoned before `onReady`, closes the writer immediately.
    func setWriter(_ writer: TTYStdinWriter) -> Data? {
        enum Action {
            case none
            case adopt(Data)
            case closeAbandoned
        }
        let action: Action = state.withLock { s in
            s.writer = writer
            switch s.phase {
            case .awaitingSwapWriter(let held, let pending):
                s.phase = .adoptingSwap(pendingAfterMarker: pending)
                return .adopt(held)
            case .abandoned:
                return .closeAbandoned
            default:
                return .none
            }
        }
        switch action {
        case .none:
            return nil
        case .adopt(let held):
            return held
        case .closeAbandoned:
            writer.close()
            return nil
        }
    }

    func markCancelled() {
        state.withLock { $0.phase = .abandoned }
    }

    /// Drains initial buffered bytes and flips to `.streaming` on the channel's serial
    /// NIO event loop so no later `handleBytes` delivery can overtake them.
    func openInitialReady(writer: TTYStdinWriter, sink: OutputSink) {
        let future = writer.eventLoop.submit { [state] in
            let buffered: [Data]? = state.withLock { s in
                guard case .awaitingInitialReady(let queued) = s.phase else { return nil }
                s.phase = .streaming
                return queued
            }
            guard let buffered else { return }
            for chunk in buffered {
                sink.emit(chunk)
            }
        }
        state.withLock { $0.startupDrainFuture = future }
    }

    /// Finishes replacement adoption on the shared serial NIO event loop:
    /// retires `retiring` (preventing any in-flight old-channel chunk from racing
    /// past the reset), emits `MainChannelReset.bytes`, then emits `held` and
    /// `pendingAfterMarker` before flipping to `.streaming`.
    func finishSwapAdoption(
        adopted: Bool,
        held: Data,
        writer: TTYStdinWriter,
        retiring: DirectChannelOutputState?,
        sink: OutputSink
    ) {
        if !adopted {
            state.withLock { $0.phase = .abandoned }
            writer.close()
            return
        }
        let future = writer.eventLoop.submit { [state] in
            retiring?.markCancelled()
            let pending: [Data]? = state.withLock { s in
                guard case .adoptingSwap(let pendingAfterMarker) = s.phase else { return nil }
                s.phase = .streaming
                return pendingAfterMarker
            }
            guard let pending else { return }
            sink.emit(MainChannelReset.bytes)
            sink.emit(held)
            for chunk in pending {
                sink.emit(chunk)
            }
        }
        state.withLock { $0.swapDrainFuture = future }
    }

    func handleBytes(
        _ buffer: ByteBuffer,
        sink: OutputSink,
        onFirstByte: (Int) -> Void,
        onSwapReady: (Data, TTYStdinWriter) -> Void,
        onSwapAbandoned: (Int, TTYStdinWriter?) -> Void
    ) {
        let count = buffer.readableBytes
        guard count > 0 else { return }
        // Single copy directly from ByteBuffer readable storage into Data.
        let data = buffer.withUnsafeReadableBytes { Data($0) }

        enum Action {
            case emitDirect
            case none
            case swapReady(Data, TTYStdinWriter)
            case swapAbandoned(Int, TTYStdinWriter?)
        }

        let (logFirst, action): (Bool, Action) = state.withLock { s in
            let isFirst = !s.firstByteLogged
            if isFirst { s.firstByteLogged = true }

            switch s.phase {
            case .streaming:
                return (isFirst, .emitDirect)
            case .abandoned:
                return (isFirst, .none)
            case .awaitingInitialReady(var queued):
                queued.append(data)
                s.phase = .awaitingInitialReady(queued)
                return (isFirst, .none)
            case .awaitingSwapWriter(let held, var pending):
                pending.append(data)
                s.phase = .awaitingSwapWriter(held: held, pendingAfterMarker: pending)
                return (isFirst, .none)
            case .adoptingSwap(var pending):
                pending.append(data)
                s.phase = .adoptingSwap(pendingAfterMarker: pending)
                return (isFirst, .none)
            case .awaitingSwapMarker(var held, var scanner):
                held.append(data)
                if scanner.scan(data) {
                    if let writer = s.writer {
                        s.phase = .adoptingSwap(pendingAfterMarker: [])
                        return (isFirst, .swapReady(held, writer))
                    } else {
                        // Writer hasn't been delivered by onReady yet; wait for both.
                        s.phase = .awaitingSwapWriter(held: held, pendingAfterMarker: [])
                        return (isFirst, .none)
                    }
                }
                if held.count > MainChannelSwap.heldOutputLimit {
                    s.phase = .abandoned
                    return (isFirst, .swapAbandoned(held.count, s.writer))
                }
                s.phase = .awaitingSwapMarker(held: held, scanner: scanner)
                return (isFirst, .none)
            }
        }

        if logFirst {
            onFirstByte(count)
        }
        switch action {
        case .emitDirect:
            sink.emit(data)
        case .none:
            break
        case .swapReady(let held, let writer):
            onSwapReady(held, writer)
        case .swapAbandoned(let totalBytes, let writer):
            onSwapAbandoned(totalBytes, writer)
        }
    }
}

/// One `replaceMainChannel` call: the channel it supersedes and the caller
/// waiting for the new one to show its ready marker or fail.
private final class MainChannelSwap {
    /// Most output held before the ready marker; more abandons the swap.
    nonisolated static let heldOutputLimit = 64 * 1024

    let previous: Task<Void, Never>?
    nonisolated let readyMarker: Data
    var task: Task<Void, Never>?
    var ready: CheckedContinuation<Void, Error>?

    init(previous: Task<Void, Never>?, readyMarker: Data) {
        self.previous = previous
        self.readyMarker = readyMarker
    }

    var isWaiting: Bool { ready != nil }

    func finish(_ result: Result<Void, Error>) {
        ready?.resume(with: result)
        ready = nil
    }

    /// Gives up on a replacement that never showed its marker; the old channel stays.
    func abandon() {
        guard isWaiting else { return }
        task?.cancel()
        finish(.failure(MainChannelSwapError.notReady))
    }
}

// MARK: - Multi-Key Auth Delegate

/// One key to try during authentication, with an optional OpenSSH user certificate.
/// When a certificate is present, it is offered before the plain key (matching
/// OpenSSH's order: a certificate rejection falls back to the bare public key).
/// The key variant and NIO certificate are immutable once loaded and can
/// be handed from the main actor to the SSH event loop.
struct SSHAuthKeyCandidate: @unchecked Sendable {
    let variant: SSHPrivateKeyVariant
    let certifiedKey: NIOSSHCertifiedPublicKey?
    /// Set when signing the certificate offer uses up the key: supplies the key
    /// for the plain offer, with a new check if the first was spent.
    let reloadPlainKey: MultiKeyAuthDelegate.FallbackLoader?

    init(
        variant: SSHPrivateKeyVariant,
        certifiedKey: NIOSSHCertifiedPublicKey? = nil,
        reloadPlainKey: MultiKeyAuthDelegate.FallbackLoader? = nil
    ) {
        self.variant = variant
        self.certifiedKey = certifiedKey
        self.reloadPlainKey = reloadPlainKey
    }

    /// A biometrics-only key signs once per check, so its plain offer needs
    /// `reload` if the certificate offer was signed. A rejected probe leaves
    /// the check unspent.
    init(
        loaded variant: SSHPrivateKeyVariant,
        certifiedKey: NIOSSHCertifiedPublicKey?,
        reload: @escaping @MainActor @Sendable () async throws -> SSHPrivateKeyVariant
    ) {
        guard certifiedKey != nil, case .secureEnclave(_, let check?) = variant else {
            self.init(variant: variant, certifiedKey: certifiedKey)
            return
        }
        self.init(variant: variant, certifiedKey: certifiedKey) {
            if check.isUnspent { return SSHAuthKeyCandidate(variant: variant) }
            return SSHAuthKeyCandidate(variant: try await reload())
        }
    }

    /// Wrap the variant in the NIOSSHPrivateKey used for offers/signing.
    var nioPrivateKey: NIOSSHPrivateKey {
        switch variant {
        case .nioSSH(let key):
            return key
        case .rsa(let rsaKey):
            return NIOSSHPrivateKey(custom: rsaKey)
        case .yubiKey(let reference):
            return NIOSSHPrivateKey(custom: createYubiKeyPrivateKey(reference: reference))
        case .appleFIDO2(let reference):
            return NIOSSHPrivateKey(custom: createAppleFIDO2PrivateKey(reference: reference))
        case .secureEnclave(let key, _):
            return key
        #if targetEnvironment(macCatalyst) && STANDALONE
        case .externalAgent(let reference):
            if let agentKey = try? createExternalAgentPrivateKey(reference: reference) {
                return NIOSSHPrivateKey(custom: agentKey)
            }
            // Unreachable by construction (import validates the algorithm);
            // offer an Ed25519-shaped wrapper so auth fails cleanly instead
            // of crashing on corrupted metadata.
            return NIOSSHPrivateKey(custom: ExternalAgentPrivateKey<AgentEd25519Spec>(
                publicKeyBlob: reference.publicKeyBlob,
                signer: ExternalSSHAgentClient(socketPath: reference.socketPath)
            ))
        #endif
        }
    }

    var legacyRSAAuthenticationKey: NIOSSHPrivateKey? {
        switch variant {
        case .rsa(let rsaKey):
            return rsaKey.legacySHA1Key
        default:
            return nil
        }
    }

    /// Plain-key attempts in preference order. The caller decides whether the
    /// server's RFC 8308 advertisement (or its absence for a legacy peer)
    /// permits the SHA-1 form.
    func plainAuthenticationKeys(allowLegacyRSA: Bool) -> [NIOSSHPrivateKey] {
        var keys = [nioPrivateKey]
        if allowLegacyRSA, let legacyRSAAuthenticationKey {
            keys.append(legacyRSAAuthenticationKey)
        }
        return keys
    }

    var debugLabel: String {
        switch variant {
        case .nioSSH: return "NIO SSH key"
        case .rsa: return "RSA key"
        case .yubiKey(let reference): return "YubiKey (\(reference.algorithm.rawValue))"
        case .appleFIDO2: return "Apple FIDO2"
        case .secureEnclave: return "Secure Enclave"
        #if targetEnvironment(macCatalyst) && STANDALONE
        case .externalAgent(let reference): return "SSH agent (\(reference.algorithm))"
        #endif
        }
    }
}

/// Auth delegate that supports trying multiple SSH keys in order
/// Used by Citadel for multi-key fallback authentication
final class MultiKeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    typealias FallbackLoader = @MainActor @Sendable () async throws -> SSHAuthKeyCandidate?
    let lifetime: FallbackAuthLifetime

    private static let logger = Logger(subsystem: "com.rootshell", category: "MultiKeyAuth")

    private let username: String
    private var candidates: [SSHAuthKeyCandidate]
    private var fallbacks: ArraySlice<FallbackLoader>
    private let publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode
    private var keyIndex = 0
    private var triedCertForCurrentKey = false
    private var plainKeyAttempt = 0
    private var legacyRSAFallbackKeyIndex: Int?
    private var serverSignatureAlgorithms: Set<String>?

    init(
        username: String,
        candidates: [SSHAuthKeyCandidate],
        fallbacks: [FallbackLoader] = [],
        publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode = .signedRequest,
        lifetime: FallbackAuthLifetime = FallbackAuthLifetime()
    ) {
        self.lifetime = lifetime
        self.username = username
        self.candidates = candidates
        self.fallbacks = fallbacks[...]
        self.publicKeyAuthMode = publicKeyAuthMode
        let certCount = candidates.filter { $0.certifiedKey != nil }.count
        Self.logger.info("MultiKeyAuthDelegate initialized with \(candidates.count) keys (\(certCount) certified), \(fallbacks.count) fallbacks")
    }

    convenience init(
        username: String,
        privateKeys: [SSHPrivateKeyVariant],
        publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode = .signedRequest
    ) {
        self.init(
            username: username,
            candidates: privateKeys.map { SSHAuthKeyCandidate(variant: $0) },
            publicKeyAuthMode: publicKeyAuthMode
        )
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard lifetime.isActive else {
            nextChallengePromise.fail(CancellationError())
            return
        }
        while keyIndex < candidates.count && availableMethods.contains(.publicKey) {
            let candidate = candidates[keyIndex]
            let position = "\(keyIndex + 1)/\(candidates.count + fallbacks.count)"

            // Certificate first, plain key on the next call (after USERAUTH_FAILURE).
            if let certifiedKey = candidate.certifiedKey, !triedCertForCurrentKey {
                if let reload = candidate.reloadPlainKey {
                    // Ahead of the other fallbacks, which are different keys.
                    fallbacks.insert(reload, at: fallbacks.startIndex)
                    keyIndex += 1
                } else {
                    triedCertForCurrentKey = true
                }
                Self.logger.info("Trying key \(position): \(candidate.debugLabel) with certificate")
                nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                    username: username,
                    serviceName: "",
                    offer: .privateKey(.init(privateKey: candidate.nioPrivateKey, certifiedKey: certifiedKey, authenticationMode: publicKeyAuthMode))
                ))
                return
            }

            let policyAllowsLegacyRSA = SSHRSASignaturePolicy.shouldAttemptLegacySHA1(
                serverSignatureAlgorithms: serverSignatureAlgorithms
            )
            if legacyRSAFallbackKeyIndex == nil,
               candidate.legacyRSAAuthenticationKey != nil,
               policyAllowsLegacyRSA {
                // Bound the compatibility tax to one RSA candidate so legacy
                // peers cannot consume two MaxAuthTries slots for every key.
                legacyRSAFallbackKeyIndex = keyIndex
            }
            let plainKeys = candidate.plainAuthenticationKeys(
                allowLegacyRSA: legacyRSAFallbackKeyIndex == keyIndex
                    && policyAllowsLegacyRSA
            )
            guard plainKeyAttempt < plainKeys.count else {
                // A second RFC 8308 EXT_INFO may refine the algorithm list
                // after the modern attempt. Skip a now-disallowed fallback
                // without indexing the recomputed array out of bounds.
                keyIndex += 1
                triedCertForCurrentKey = false
                plainKeyAttempt = 0
                continue
            }
            let privateKey = plainKeys[plainKeyAttempt]
            let usesLegacyRSA = plainKeys.count > 1 && plainKeyAttempt == 1
            plainKeyAttempt += 1
            if plainKeyAttempt == plainKeys.count {
                keyIndex += 1
                triedCertForCurrentKey = false
                plainKeyAttempt = 0
            }
            let suffix = usesLegacyRSA ? " using ssh-rsa/SHA-1 fallback" : ""
            Self.logger.info("Trying key \(position): \(candidate.debugLabel)\(suffix)")
            nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .privateKey(.init(privateKey: privateKey, authenticationMode: publicKeyAuthMode))
            ))
            return
        }

        if availableMethods.contains(.publicKey), let load = fallbacks.popFirst() {
            // Keep the challenge pending during the unlock. Resume on the
            // SSH event loop so only that loop advances the offer state.
            let loop = nextChallengePromise.futureResult.eventLoop
            lifetime.load(on: loop, load).whenComplete { [self] result in
                switch result {
                case .success(let candidate):
                    if let candidate { candidates.append(candidate) }
                    nextAuthenticationType(availableMethods: availableMethods, nextChallengePromise: nextChallengePromise)
                case .failure(let error):
                    nextChallengePromise.fail(error)
                }
            }
            return
        }

        Self.logger.info("No more SSH keys to offer")
        nextChallengePromise.succeed(nil)
    }

    func serverSignatureAlgorithmsReceived(_ algorithms: [String]) {
        serverSignatureAlgorithms = Set(algorithms)
    }
}

// MARK: - NIO Key Auth Delegate (single key)

/// Auth delegate that wraps NIOSSHPrivateKey for Citadel (single key).
/// With a certificate, offers cert-then-plain (OpenSSH behavior); without one,
/// behavior is identical to the original single-attempt delegate.
final class NIOKeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let privateKey: NIOSSHPrivateKey
    private let legacyRSAKey: NIOSSHPrivateKey?
    private let certifiedKey: NIOSSHCertifiedPublicKey?
    private let publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode
    private var triedCertificate = false
    private var plainKeyAttempt = 0
    private var serverSignatureAlgorithms: Set<String>?

    init(
        username: String,
        privateKey: NIOSSHPrivateKey,
        legacyRSAKey: NIOSSHPrivateKey? = nil,
        certifiedKey: NIOSSHCertifiedPublicKey? = nil,
        publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode = .signedRequest
    ) {
        self.username = username
        self.privateKey = privateKey
        self.legacyRSAKey = legacyRSAKey
        self.certifiedKey = certifiedKey
        self.publicKeyAuthMode = publicKeyAuthMode
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey) else {
            nextChallengePromise.succeed(nil)
            return
        }

        if !triedCertificate, let certifiedKey {
            triedCertificate = true
            nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .privateKey(.init(privateKey: privateKey, certifiedKey: certifiedKey, authenticationMode: publicKeyAuthMode))
            ))
            return
        }

        var plainKeys = [privateKey]
        if SSHRSASignaturePolicy.shouldAttemptLegacySHA1(
            serverSignatureAlgorithms: serverSignatureAlgorithms
        ),
           let legacyRSAKey {
            plainKeys.append(legacyRSAKey)
        }
        guard plainKeyAttempt < plainKeys.count else {
            nextChallengePromise.succeed(nil)
            return
        }

        let key = plainKeys[plainKeyAttempt]
        plainKeyAttempt += 1
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
            username: username,
            serviceName: "",
            offer: .privateKey(.init(privateKey: key, authenticationMode: publicKeyAuthMode))
        ))
    }

    func serverSignatureAlgorithmsReceived(_ algorithms: [String]) {
        serverSignatureAlgorithms = Set(algorithms)
    }
}

// MARK: - None Auth Delegate (Tailscale/WireGuard)

/// Auth delegate for "none" authentication (Tailscale, WireGuard pre-authenticated connections)
/// Used when the network layer (e.g., WireGuard VPN) has already authenticated the connection
final class NoneAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private var tried = false

    init(username: String) {
        self.username = username
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard !tried else {
            nextChallengePromise.succeed(nil)
            return
        }

        tried = true
        // Offer "none" authentication - server already knows our identity via WireGuard
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
            username: username,
            serviceName: "",
            offer: .none
        ))
    }
}

// MARK: - Citadel Host Key Validator

/// Host key validator that performs validation inline without nested Tasks
/// This fixes a bug where the nested Task structure could cause lifecycle issues
/// leading to false "key changed" messages when using jump hosts
final class CitadelHostKeyValidatorDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let hostname: String
    private let port: Int
    private let label: String?
    private let onValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    /// CA public keys trusted for this host. When a server presents a host
    /// certificate signed by one of these, validation succeeds silently.
    private let trustedCAKeys: [NIOSSHPublicKey]
    private let dnsVerification: HostKeyDNSVerification
    /// SSHFP lookup started when the validator was built; nil when DNS checks are off.
    private let sshfpLookup: Task<SSHFPLookupResult?, Never>?
    private let logger = Logger(subsystem: "com.rootshell", category: "CitadelHostKey")

    init(
        hostname: String,
        port: Int,
        label: String?,
        trustedCAKeys: [NIOSSHPublicKey] = [],
        dnsVerification: HostKeyDNSVerification = .off,
        sshfpLookup: Task<SSHFPLookupResult?, Never>? = nil,
        onValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) {
        self.hostname = hostname
        self.port = port
        self.label = label
        self.trustedCAKeys = trustedCAKeys
        self.dnsVerification = dnsVerification
        self.sshfpLookup = sshfpLookup
        self.onValidation = onValidation
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        // Capture all values BEFORE the Task to avoid any lifecycle issues
        let hostnameCopy = hostname
        let portCopy = port
        let labelCopy = label
        let validationCallback = onValidation

        Task { @MainActor in
            do {
                let result = try await performValidation(
                    hostKey: hostKey,
                    hostname: hostnameCopy,
                    port: portCopy,
                    label: labelCopy,
                    validationCallback: validationCallback
                )
                if result {
                    // Certificates tint by their base key so reissued certs keep the host's color.
                    let identityKey = NIOSSHCertifiedPublicKey(hostKey)?.key ?? hostKey
                    HostFingerprintRegistry.shared.record(
                        hostname: hostnameCopy, port: portCopy,
                        fingerprint: SSHHostKeyFormatter.fingerprint(for: identityKey))
                    validationCompletePromise.succeed(())
                } else {
                    validationCompletePromise.fail(HostKeyRejectedError())
                }
            } catch {
                logger.error("Host key validation failed: \(error.localizedDescription)")
                validationCompletePromise.fail(error)
            }
        }
    }

    @MainActor
    private func performValidation(
        hostKey: NIOSSHPublicKey,
        hostname: String,
        port: Int,
        label: String?,
        validationCallback: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) async throws -> Bool {
        let labelTag = label ?? "Direct"

        // If the server presented an OpenSSH host certificate, try to validate
        // it against the configured certificate authorities first.
        let plainKey: NIOSSHPublicKey
        if let cert = NIOSSHCertifiedPublicKey(hostKey) {
            if validateCertificate(cert, hostname: hostname, port: port, labelTag: labelTag) {
                logger.info("[\(labelTag)] Host certificate validated via trusted CA for \(hostname):\(port) — no prompt")
                return true
            }
            // Certificate present but not validated by any configured CA
            // (untrusted/unknown CA, expired, or hostname not in principals).
            // Fall back to the normal host-key flow on the certificate's
            // underlying base key, so reissued certs that share the same base
            // key won't re-prompt and the user sees the real host key.
            logger.info("[\(labelTag)] Host certificate not validated via CA; falling back to base key for \(hostname):\(port)")
            plainKey = cert.key
        } else {
            plainKey = hostKey
        }

        let dnsVerdict = await sshfpVerdict(for: plainKey)
        if dnsVerdict != .unavailable {
            logger.info("[\(labelTag)] SSHFP for \(hostname): \(String(describing: dnsVerdict))")
        }
        // OpenSSH VerifyHostKeyDNS=yes: a validated match wins over known hosts and isn't persisted.
        if dnsVerification == .trust, dnsVerdict == .match(validated: true) {
            logger.info("[\(labelTag)] Host key matches DNSSEC-validated SSHFP for \(hostname):\(port), no prompt")
            return true
        }

        return try await validatePlainKey(
            plainKey,
            hostname: hostname,
            port: port,
            label: label,
            dnsVerdict: dnsVerdict,
            validationCallback: validationCallback
        )
    }

    @MainActor
    private func sshfpVerdict(for key: NIOSSHPublicKey) async -> SSHFPVerdict {
        guard let sshfpLookup,
              let blob = try? SSHHostKeyFormatter.base64Blob(for: key),
              let blobData = Data(base64Encoded: blob)
        else { return .unavailable }
        return SSHFPRecord.evaluate(
            keyType: SSHHostKeyFormatter.keyType(for: key), keyBlob: blobData, result: await sshfpLookup.value)
    }

    /// Attempt to validate a presented host certificate against the trusted CAs.
    /// Returns true only when a configured CA signs the cert, the cert is a host
    /// cert, is within its validity window, and the hostname matches its
    /// principals (with wildcard support).
    @MainActor
    private func validateCertificate(
        _ cert: NIOSSHCertifiedPublicKey,
        hostname: String,
        port: Int,
        labelTag: String
    ) -> Bool {
        guard !trustedCAKeys.isEmpty else { return false }

        // NIOSSH's `validate(principal:)` does exact-membership matching only.
        // Host certificates may list wildcard principals (e.g. *.dc1.example.com),
        // so we pre-match the hostname ourselves and hand `validate` a concrete
        // principal that is in the list, preserving its cryptographic checks.
        let principal: String
        if cert.validPrincipals.isEmpty {
            // OpenSSH refuses these ("Certificate lacks principal list"); falls back to the base key.
            logger.info("[\(labelTag)] Host cert has no principals; not trusting it via CA")
            return false
        } else if cert.validPrincipals.contains(hostname) {
            principal = hostname
        } else if let matched = cert.validPrincipals.first(where: {
            SSHHostPatternMatcher.matchGlob(hostname.lowercased(), pattern: $0.lowercased())
        }) {
            principal = matched
        } else {
            let principals = cert.validPrincipals.joined(separator: ", ")
            logger.info("[\(labelTag)] Host cert principals [\(principals)] do not match \(hostname)")
            return false
        }

        do {
            _ = try cert.validate(
                principal: principal,
                type: .host,
                allowedAuthoritySigningKeys: trustedCAKeys,
                acceptableCriticalOptions: []
            )
            return true
        } catch {
            logger.info("[\(labelTag)] Host certificate validation failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Validate a plain (non-certificate) host key against known hosts, prompting
    /// the user when it is new or changed.
    @MainActor
    private func validatePlainKey(
        _ hostKey: NIOSSHPublicKey,
        hostname: String,
        port: Int,
        label: String?,
        dnsVerdict: SSHFPVerdict,
        validationCallback: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) async throws -> Bool {
        let manager = KnownHostsManager.shared

        // Generate fingerprint and key info
        let fingerprint = generateFingerprint(for: hostKey)
        let keyType = getKeyType(from: hostKey)
        let publicKeyData = try serializePublicKey(hostKey)
        let makeRequest = { (previouslyTrusted: String?) in
            HostKeyValidationRequest(
                hostname: hostname,
                port: port,
                keyType: keyType,
                fingerprint: fingerprint,
                publicKeyData: publicKeyData,
                previouslyTrusted: previouslyTrusted,
                label: label,
                note: dnsVerdict.promptLine)
        }

        let labelTag = label ?? "Direct"
        logger.info("[\(labelTag)] Validating host key for \(hostname):\(port) - Type: \(keyType)")

        // Check if we have a known host entry
        if let knownHost = manager.getHost(hostname: hostname, port: port) {
            let fingerprintsMatch = knownHost.fingerprint == fingerprint
            let publicKeyDataMatches = knownHost.publicKeyData == publicKeyData

            if fingerprintsMatch || publicKeyDataMatches {
                // Key matches - update last seen and accept
                logger.info("[\(labelTag)] Host key matches known host, accepting")
                switch dnsVerdict {
                case .mismatch, .noUsableRecord:
                    logger.warning("[\(labelTag)] Known host key for \(hostname):\(port) does not match its SSHFP records")
                default:
                    break
                }

                if fingerprintsMatch && !publicKeyDataMatches {
                    // Update the stored key format
                    logger.info("[\(labelTag)] Updating stored publicKeyData format")
                    let updatedHost = KnownHost(
                        hostname: hostname,
                        port: port,
                        publicKeyData: publicKeyData,
                        keyType: keyType,
                        fingerprint: fingerprint,
                        firstSeen: knownHost.firstSeen,
                        lastSeen: Date()
                    )
                    manager.addHost(updatedHost)
                } else {
                    manager.updateLastSeen(hostname: hostname, port: port)
                }
                return true
            } else {
                // Key changed - potential MITM attack!
                logger.warning("[\(labelTag)] Host key CHANGED for \(hostname):\(port)! Old: \(knownHost.fingerprint), New: \(fingerprint)")

                // The exact key the user already approved with "Connect Once"
                // this run passes without re-prompting (still not persisted).
                if SessionApprovedHostKeys.shared.matches(hostname: hostname, port: port, publicKeyData: publicKeyData) {
                    logger.info("[\(labelTag)] Key matches session-approved (Connect Once) key, accepting")
                    return true
                }

                return await handleUserResponse(
                    makeRequest(knownHost.fingerprint),
                    label: label,
                    validationCallback: validationCallback
                )
            }
        } else {
            // New host - prompt user
            logger.info("[\(labelTag)] New host \(hostname):\(port), requesting user validation")

            if SessionApprovedHostKeys.shared.matches(hostname: hostname, port: port, publicKeyData: publicKeyData) {
                logger.info("[\(labelTag)] Key matches session-approved (Connect Once) key, accepting")
                return true
            }

            return await handleUserResponse(
                makeRequest(nil),
                label: label,
                validationCallback: validationCallback
            )
        }
    }

    @MainActor
    private func handleUserResponse(
        _ request: HostKeyValidationRequest,
        label: String?,
        validationCallback: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) async -> Bool {
        let labelTag = label ?? "Direct"

        guard let callback = validationCallback else {
            logger.warning("[\(labelTag)] No validation callback set, rejecting")
            return false
        }

        let result = await callback(request)
        // Connect Once keys are remembered so ancillary connections in the
        // same flow (discovery, hole punch) don't strict-reject them.
        request.record(result)

        switch result {
        case .accept:
            logger.info("[\(labelTag)] User accepted host, added to known hosts")
            return true

        case .acceptOnce:
            logger.info("[\(labelTag)] User accepted host for this session only")
            return true

        case .accepted:
            logger.info("[\(labelTag)] Host accepted, decision already recorded")
            return true

        case .reject:
            logger.info("[\(labelTag)] User rejected host")
            return false
        }
    }

    // MARK: - Key Fingerprint Helpers

    /// SHA256 fingerprint in colon-separated hex (delegates to the shared
    /// formatter so CA imports and host-key storage compute it identically).
    private func generateFingerprint(for hostKey: NIOSSHPublicKey) -> String {
        SSHHostKeyFormatter.fingerprint(for: hostKey)
    }

    /// Get the key type as a string.
    private func getKeyType(from hostKey: NIOSSHPublicKey) -> String {
        SSHHostKeyFormatter.keyType(for: hostKey)
    }

    /// Serialize public key to base64 string for storage.
    private func serializePublicKey(_ hostKey: NIOSSHPublicKey) throws -> String {
        try SSHHostKeyFormatter.base64Blob(for: hostKey)
    }
}

// CancellationChannelBox and CancellationSSHClientBox live in
// SSHCancellationBoxes.swift — shared with SSHConnectionHelper.

// MARK: - Auth banner card

extension CitadelSSHSession: SSHAuthBannerCardProviding {}

// MARK: - AdHocForwardingProviding

extension CitadelSSHSession: AdHocForwardingProviding {
    func tunnelDial() -> SOCKS5ProxyServer.Dial? {
        client.map { SOCKS5ProxyServer.directTCPIPDial(client: $0) }
    }
}

/// Citadel sets autoRead after adding its handlers. On an SSH child channel
/// this only changes the flag. The client's first write is the SSH banner,
/// emitted from handlerAdded. Start reading on the next event-loop turn,
/// after both SSH handlers and the automatic read policy are in place.
private nonisolated final class JumpHandshakeRead: ChannelOutboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias OutboundIn = ByteBuffer

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let channel = context.channel
        context.write(data, promise: promise)
        channel.pipeline.removeHandler(self, promise: nil)
        channel.eventLoop.execute { channel.read() }
    }
}
