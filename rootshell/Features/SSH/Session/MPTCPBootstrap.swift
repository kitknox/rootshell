//
//  MPTCPBootstrap.swift
//  rootshell
//
//  Network.framework-backed TCP bootstrap for SSH connections, with optional
//  Multipath TCP. Every SSH TCP connect goes through NIOTSConnectionBootstrap
//  (NWConnection under the hood) so we get VPN on-demand triggering and
//  VPN-scoped path evaluation — necessary for Tailscale `.ts.net` and any
//  other on-demand NetworkExtension VPN where POSIX `connect()` to the
//  CGNAT IPv4 is racy against WireGuard peer wake-up. The "MPTCP" name is
//  retained for historical continuity; the user-facing toggle only controls
//  whether `.withMultipath(.interactive)` is appended.
//

import Foundation
import Network
import NIOCore
import NIOTransportServices
import os
import os.log

/// Network.framework can park a refused connection in .waiting until the
/// connect timeout hides its cause. Hand explicit endpoint failures back to
/// InitialConnectRetry while still waiting for network and VPN availability.
private nonisolated final class InteractiveSSHDialHandler: ChannelInboundHandler, RemovableChannelHandler, Sendable {
    typealias InboundIn = Any

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let waiting = event as? NIOTSNetworkEvents.WaitingForConnectivity {
            switch waiting.transientError {
            case .posix(.ECONNREFUSED), .posix(.ECONNRESET), .dns:
                // NIOTS closes a waiting channel with the original NWError.
                _ = context.channel.setOption(NIOTSChannelOptions.waitForActivity, value: false)
                return
            default:
                break
            }
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelActive(context: ChannelHandlerContext) {
        context.fireChannelActive()
        context.pipeline.removeHandler(self, promise: nil)
    }
}

enum MPTCPBootstrap {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "MPTCPBootstrap")

    /// Dedicated high-priority event loop group for interactive SSH terminal
    /// sessions so keystrokes and echoes run on P-cores at `.userInteractive`
    /// QoS and never queue behind bulk SFTP, Git, or background SSH traffic.
    private static let interactiveEventLoopGroup: NIOTSEventLoopGroup = {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let loopCount = max(2, min(cores, 4))
        return NIOTSEventLoopGroup(loopCount: loopCount, defaultQoS: .userInteractive)
    }()

    /// Shared event loop group for non-interactive SSH connections (SFTP, Git,
    /// headless probes, Mosh spawns, headless TSSH).
    /// Must be kept alive for the lifetime of any channels created on it.
    ///
    /// `loopCount` is bumped above the default of 1: NIOSSH's
    /// `NIOSSHPrivateKeyProtocol.signature(for:)` is a synchronous API,
    /// and the YubiKey / Apple-FIDO2 bridges in
    /// `YubiKeyNIOSSHPrivateKey` and `AppleFIDO2NIOSSHPrivateKey`
    /// translate that into a `DispatchSemaphore.wait()` while the
    /// hardware-token / Face-ID prompt is on screen. With a
    /// single-loop group, that wait stalls the event loop for the
    /// duration of the prompt, freezing every other live SSH session
    /// (Citadel keep-alives, in-flight channel reads, the lot).
    /// Spreading sessions across multiple loops bounds the blast
    /// radius: only sessions that happen to land on the blocked loop
    /// stall, others continue to drive their channels normally.
    private static let tsEventLoopGroup: NIOTSEventLoopGroup = {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let loopCount = max(2, min(cores, 4))
        return NIOTSEventLoopGroup(loopCount: loopCount, defaultQoS: .userInitiated)
    }()

    /// The network every connect in this task must leave on (a browser route
    /// or its SSH first hop). Nil or `.automatic` keeps the system's choice.
    @TaskLocal static var requiredPath: BrowserNetworkPath?
    /// Fail at once when the host refuses or the network is down, rather
    /// than waiting for it to change (browser page connections).
    @TaskLocal static var failsFast = false

    static var isEnabled: Bool {
        SettingsStore.shared.value(Settings.Roam.multipathTCP)
    }

    private static var shouldForceIPv4: Bool {
        SettingsStore.shared.value(Settings.Connections.forceIPv4)
    }

    private nonisolated static func isIPv6Literal(_ host: String) -> Bool {
        host.contains(":")
    }

    /// True when `host` is a numeric IPv4 or IPv6 address literal rather than a hostname.
    nonisolated static func isIPLiteral(_ host: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return true }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 { return true }
        return false
    }

    /// Whether a failed TCP connect should be retried once with IPv4 forced.
    /// Enterprise VPNs and ZTNA proxies frequently advertise or blackhole IPv6 on
    /// dual-stack hostnames, causing the initial connect attempt to fail before
    /// IPv4 is used.
    nonisolated static func shouldAttemptIPv4Fallback(
        host: String,
        forceIPv4: Bool,
        isCancelled: Bool
    ) -> Bool {
        guard !isCancelled, !forceIPv4 else { return false }
        return !isIPLiteral(host)
    }

    private nonisolated static func makeBootstrap(
        group: NIOTSEventLoopGroup,
        timeout: TimeAmount,
        interactive: Bool,
        forceIPv4: Bool,
        multipathEnabled: Bool,
        pin: BrowserNetworkPath.Pin?,
        failsFast: Bool
    ) -> (bootstrap: NIOTSConnectionBootstrap, mode: String) {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        if interactive {
            // Prevent Darwin TCP from stretching/delaying ACKs during
            // interactive request/response exchanges (TCP_SENDMOREACKS).
            tcpOptions.disableAckStretching = true
        }
        var bootstrap = NIOTSConnectionBootstrap(group: group)
            .connectTimeout(timeout)
            .tcpOptions(tcpOptions)
            .channelOption(ChannelOptions.autoRead, value: false)
            .channelOption(NIOTSChannelOptions.minimumIncompleteReceiveLength, value: 1)
            .channelOption(NIOTSChannelOptions.maximumReceiveLength, value: 65536)
        if interactive {
            bootstrap = bootstrap.withQoS(.userInteractive)
        }
        if failsFast {
            bootstrap = bootstrap.channelOption(NIOTSChannelOptions.waitForActivity, value: false)
        } else if interactive {
            bootstrap = bootstrap.channelInitializer { channel in
                channel.pipeline.addHandler(InteractiveSSHDialHandler())
            }
        }
        let mode: String
        if multipathEnabled {
            bootstrap = bootstrap.withMultipath(.interactive)
            mode = interactive ? "niots+multipath+interactive" : "niots+multipath"
        } else {
            mode = interactive ? "niots+interactive" : "niots"
        }
        if forceIPv4 || interactive || pin != nil {
            bootstrap = bootstrap.configureNWParameters { parameters in
                pin?.apply(to: parameters)
                if interactive {
                    // Marks packets for low-latency interactive scheduling
                    // (WMM AC_VI / Darwin FQ-CoDel interactive queue / DSCP).
                    parameters.serviceClass = .interactiveVideo
                }
                if forceIPv4,
                   let ipOptions = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                    ipOptions.version = .v4
                }
            }
        }
        return (bootstrap, mode)
    }

    /// Create a pre-connected channel suitable for passing to SSHClient.connect(on:).
    /// No SSH handlers are added — Citadel adds those itself.
    /// autoRead stays off until Citadel's `connect(on:)` installs them; an earlier read
    /// would drop the server banner and hang the handshake (#535).
    ///
    /// Callers are responsible for pre-resolving CGNAT/`.local` hostnames to an
    /// IPv4 literal before invoking this function (see CitadelSSHSession and
    /// SSHConnectionHelper). Passing an IP literal disables NWConnection's
    /// Happy Eyeballs v2, which is what we want — Mosh's UDP hole-puncher binds
    /// its local socket to the same address family as the SSH session, so a
    /// silent IPv6-ULA preference here would regress Mosh-over-Tailscale.
    static func connectPlainChannel(
        host: String,
        port: Int,
        timeout: TimeAmount = .seconds(30),
        interactive: Bool = false
    ) async throws -> Channel {
        try Task.checkCancellation()
        let path = requiredPath.flatMap { $0 == .automatic ? nil : $0 }
        var pin: BrowserNetworkPath.Pin?
        if let path {
            guard let resolved = path.resolvePin() else {
                throw SOCKS5DialError(status: SOCKS5Handler.replyNetworkUnreachable,
                                      message: path.unavailableReason() ?? String(localized: "\(path.shortName) is not available.",
                                                                                   comment: "Browser: a pinned network is down"))
            }
            pin = resolved
        }
        #if !CHINA_BUILD
        // A pinned path means a physical network, never the in-app tailnet.
        if path == nil, let channel = try await TailnetDialer.channel(host: host, port: port, timeout: timeout) {
            logger.info("tailnet connect \(host):\(port)")
            return channel
        }
        try Task.checkCancellation()
        #endif
        let group = interactive ? interactiveEventLoopGroup : tsEventLoopGroup
        let forceIPv4 = shouldForceIPv4 && !isIPv6Literal(host)
        let multipathEnabled = isEnabled
        let willFallbackToIPv4 = shouldAttemptIPv4Fallback(host: host, forceIPv4: forceIPv4, isCancelled: false)
        let (bootstrap, mode) = makeBootstrap(
            group: group,
            timeout: timeout,
            interactive: interactive,
            forceIPv4: forceIPv4,
            multipathEnabled: multipathEnabled,
            pin: pin,
            failsFast: failsFast
        )
        logger.info("\(mode) connect \(host):\(port) timeout=\(timeout.nanoseconds / 1_000_000_000)s")
        let channel: Channel
        do {
            if willFallbackToIPv4 {
                channel = try await connectRacingIPv4Fallback(
                    host: host,
                    port: port,
                    group: group,
                    primaryBootstrap: bootstrap,
                    primaryMode: mode,
                    timeout: timeout,
                    interactive: interactive,
                    multipathEnabled: multipathEnabled,
                    pin: pin,
                    failsFast: failsFast
                )
            } else {
                channel = try await bootstrap.connect(host: host, port: port).get()
                let local = channel.localAddress?.description ?? "?"
                let remote = channel.remoteAddress?.description ?? "?"
                logger.info("\(mode) connected local=\(local) remote=\(remote)")
            }
        } catch {
            #if !CHINA_BUILD
            throw TailnetDialer.explain(error, host: host)
            #else
            throw error
            #endif
        }
        return channel
    }

    private nonisolated final class IPv4FallbackRaceState: @unchecked Sendable {
        var finished = false
        var primaryError: Error?
        var fallbackStarted = false
        var fallbackDone = false
        var staggerTask: Task<Void, Never>?
        var continuation: CheckedContinuation<Channel, Error>?
    }

    /// Dial `host:port` with the primary bootstrap keeping the full `timeout` window
    /// (so slow IPv6-only hosts never lose connection budget), while staggering an
    /// IPv4-only dial alongside it within the same shared deadline. If the primary
    /// dial fails early (e.g. broken enterprise IPv6 route), the IPv4 dial starts
    /// immediately without waiting for the stagger delay. Whichever connects first
    /// wins and closes any late-arriving losing channel.
    private nonisolated static func connectRacingIPv4Fallback(
        host: String,
        port: Int,
        group: NIOTSEventLoopGroup,
        primaryBootstrap: NIOTSConnectionBootstrap,
        primaryMode: String,
        timeout: TimeAmount,
        interactive: Bool,
        multipathEnabled: Bool,
        pin: BrowserNetworkPath.Pin?,
        failsFast: Bool
    ) async throws -> Channel {
        let deadline = ContinuousClock.now + .nanoseconds(timeout.nanoseconds)
        // Give the primary dial a head start (up to 3s, or 1/3 of short timeouts)
        // before launching the staggered IPv4-only dial in parallel.
        let staggerNanos = min(Int64(3_000_000_000), max(Int64(250_000_000), timeout.nanoseconds / 3))
        let lock = OSAllocatedUnfairLock(initialState: IPv4FallbackRaceState())

        @Sendable func finishSuccess(_ channel: Channel, modeLabel: String) {
            let (cont, stagger): (CheckedContinuation<Channel, Error>?, Task<Void, Never>?) = lock.withLock { state in
                guard !state.finished else { return (nil, nil) }
                state.finished = true
                let c = state.continuation
                let s = state.staggerTask
                state.continuation = nil
                state.staggerTask = nil
                return (c, s)
            }
            if let cont {
                stagger?.cancel()
                let local = channel.localAddress?.description ?? "?"
                let remote = channel.remoteAddress?.description ?? "?"
                logger.info("\(modeLabel) connected local=\(local) remote=\(remote)")
                cont.resume(returning: channel)
            } else {
                _ = channel.close()
            }
        }

        @Sendable func finishFallbackFailure(_ error: Error?) {
            if let error {
                logger.warning("\(primaryMode)+ipv4-fallback to \(host):\(port) failed (\(error.localizedDescription))")
            }
            let contAndError: (CheckedContinuation<Channel, Error>, Error)? = lock.withLock { state in
                guard !state.finished else { return nil }
                state.fallbackDone = true
                guard let primaryError = state.primaryError, let cont = state.continuation else {
                    return nil
                }
                state.finished = true
                state.continuation = nil
                state.staggerTask = nil
                return (cont, primaryError)
            }
            if let (cont, primaryError) = contAndError {
                cont.resume(throwing: primaryError)
            }
        }

        @Sendable func startFallbackIfNeeded(reason: String) {
            let (didClaim, staggerToCancel): (Bool, Task<Void, Never>?) = lock.withLock { state in
                guard !state.finished, !state.fallbackStarted else { return (false, nil) }
                state.fallbackStarted = true
                let s = state.staggerTask
                state.staggerTask = nil
                return (true, s)
            }
            staggerToCancel?.cancel()
            guard didClaim else { return }

            let remaining = deadline - ContinuousClock.now
            let remainingNanos = remaining.components.seconds * 1_000_000_000
                + remaining.components.attoseconds / 1_000_000_000
            guard remainingNanos >= 250_000_000 else {
                finishFallbackFailure(nil)
                return
            }

            let fallbackTimeout = TimeAmount.nanoseconds(remainingNanos)
            let (v4Bootstrap, v4Mode) = makeBootstrap(
                group: group,
                timeout: fallbackTimeout,
                interactive: interactive,
                forceIPv4: true,
                multipathEnabled: multipathEnabled,
                pin: pin,
                failsFast: failsFast
            )
            logger.info("\(v4Mode)+ipv4-fallback dial \(host):\(port) (\(reason), remaining=\(remainingNanos / 1_000_000)ms)")
            v4Bootstrap.connect(host: host, port: port).whenComplete { result in
                switch result {
                case .success(let channel):
                    finishSuccess(channel, modeLabel: "\(v4Mode)+ipv4-fallback")
                case .failure(let error):
                    finishFallbackFailure(error)
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Channel, Error>) in
                let alreadyCancelled = lock.withLock { state -> Bool in
                    if state.finished { return true }
                    state.continuation = continuation
                    return false
                }
                if alreadyCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let primaryFuture = primaryBootstrap.connect(host: host, port: port)
                primaryFuture.whenComplete { result in
                    switch result {
                    case .success(let channel):
                        finishSuccess(channel, modeLabel: primaryMode)
                    case .failure(let error):
                        let action: (resumeNow: CheckedContinuation<Channel, Error>?, startFallback: Bool) = lock.withLock { state in
                            guard !state.finished else { return (nil, false) }
                            state.primaryError = error
                            if state.fallbackDone {
                                state.finished = true
                                let cont = state.continuation
                                state.continuation = nil
                                state.staggerTask = nil
                                return (cont, false)
                            }
                            return (nil, !state.fallbackStarted)
                        }
                        if let cont = action.resumeNow {
                            cont.resume(throwing: error)
                        } else if action.startFallback {
                            startFallbackIfNeeded(reason: "primary failed: \(error.localizedDescription)")
                        }
                    }
                }

                let stagger = Task<Void, Never> {
                    try? await Task.sleep(nanoseconds: UInt64(staggerNanos))
                    guard !Task.isCancelled else { return }
                    startFallbackIfNeeded(reason: "staggered after \(staggerNanos / 1_000_000)ms")
                }
                let shouldCancelStagger = lock.withLock { state -> Bool in
                    if state.finished || state.fallbackStarted { return true }
                    state.staggerTask = stagger
                    return false
                }
                if shouldCancelStagger {
                    stagger.cancel()
                }
            }
        } onCancel: {
            let (cont, stagger): (CheckedContinuation<Channel, Error>?, Task<Void, Never>?) = lock.withLock { state in
                guard !state.finished else { return (nil, nil) }
                state.finished = true
                let c = state.continuation
                let s = state.staggerTask
                state.continuation = nil
                state.staggerTask = nil
                return (c, s)
            }
            stagger?.cancel()
            cont?.resume(throwing: CancellationError())
        }
    }
}
