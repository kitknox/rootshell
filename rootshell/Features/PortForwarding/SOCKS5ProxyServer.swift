//
//  SOCKS5ProxyServer.swift
//  rootshell
//
//  SOCKS5 proxy server for SSH session dynamic port forwarding (-D).
//  Binds to localhost, routes connections through Citadel DirectTCPIP channels.
//

import Foundation
import Network
@preconcurrency import Citadel
import NIOCore
import NIOPosix
import NIOSSH
import os.log

/// Thread-safe limiter for active SOCKS5 forwarding connections.
nonisolated final class SOCKS5ConnectionLimiter: @unchecked Sendable {
    private let maxConnections: Int
    private let lock = NSLock()
    private var activeConnections = 0

    init(maxConnections: Int = 128) {
        self.maxConnections = maxConnections
    }

    func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeConnections < maxConnections else { return false }
        activeConnections += 1
        return true
    }

    func release() {
        lock.lock()
        if activeConnections > 0 {
            activeConnections -= 1
        }
        lock.unlock()
    }
}

/// Thread-safe one-shot action — ensures a closure runs exactly once.
private nonisolated final class OneShotRelease: @unchecked Sendable {
    private var action: (@Sendable () -> Void)?
    private let lock = NSLock()

    init(_ action: @escaping @Sendable () -> Void) {
        self.action = action
    }

    func run() {
        lock.lock()
        let a = action
        action = nil
        lock.unlock()
        a?()
    }
}

/// Thread-safe one-shot flag for racing channel creation against a timeout.
private nonisolated final class ChannelCreationRace: @unchecked Sendable {
    private var completed = false
    private let lock = NSLock()

    func tryComplete() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if completed { return false }
        completed = true
        return true
    }
}

/// SOCKS5 proxy server on loopback. Each CONNECT is dialed by `dial`, which
/// installs the bridge handler on the channel it returns: SSH `-D` dials
/// Citadel DirectTCPIP channels, the browser dials its session's route.
nonisolated final class SOCKS5ProxyServer: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.rootshell", category: "SOCKS5ProxyServer")
    private static let channelCreationTimeoutSeconds = 10.0

    /// Opens host:port and installs `bridge` on the new channel's pipeline.
    typealias Dial = @Sendable (_ host: String, _ port: Int, _ bridge: ChannelBridge) async throws -> Channel
    /// Refuses a CONNECT with a SOCKS5 REP code, or nil to let it through.
    typealias Gate = @Sendable (_ host: String, _ port: Int) async -> UInt8?

    enum Event: Sendable {
        case opened(host: String, port: Int)
        case refused(host: String, port: Int, status: UInt8)
        case failed(host: String, port: Int, status: UInt8, error: String)
        case closed(host: String, port: Int, bytesIn: Int, bytesOut: Int, duration: TimeInterval)
    }

    private let dial: Dial
    private let gate: Gate?
    private let credentials: SOCKS5Handler.Credentials?
    private let onEvent: (@Sendable (Event) -> Void)?
    private let connectionLimiter: SOCKS5ConnectionLimiter
    private var serverChannel: Channel?
    private var boundHost: String = "127.0.0.1"
    private var boundPort: Int = 0

    init(dial: @escaping Dial, credentials: SOCKS5Handler.Credentials? = nil, gate: Gate? = nil,
         maxConnections: Int = 128, onEvent: (@Sendable (Event) -> Void)? = nil) {
        self.dial = dial
        self.gate = gate
        self.credentials = credentials
        self.onEvent = onEvent
        self.connectionLimiter = SOCKS5ConnectionLimiter(maxConnections: maxConnections)
    }

    /// SSH dynamic forwarding (-D): CONNECTs become DirectTCPIP channels.
    convenience init(sshClient: SSHClient) {
        self.init(dial: Self.directTCPIPDial(client: sshClient))
    }

    static func directTCPIPDial(client: SSHClient) -> Dial {
        { host, port, bridge in
            let originatorAddress = try SocketAddress(ipAddress: "127.0.0.1", port: 0)
            return try await client.createDirectTCPIPChannel(
                using: .init(targetHost: host, targetPort: port, originatorAddress: originatorAddress)
            ) { channel in
                channel.pipeline.addHandler(bridge)
            }
        }
    }

    /// Installs `bridge` on a connected channel whose autoRead is off, then
    /// starts reading. For dials that hand back a ready channel.
    static func attach(_ bridge: ChannelBridge, to channel: Channel) async throws -> Channel {
        do {
            try await channel.pipeline.addHandler(bridge).get()
            try await channel.setOption(ChannelOptions.autoRead, value: true).get()
            return channel
        } catch {
            try? await channel.close()
            throw error
        }
    }

    /// Start SOCKS5 proxy on the specified host and port. Returns the actual bound port.
    func start(host bindHost: String = "127.0.0.1", port: Int) async throws -> Int {
        let dial = dial
        let gate = gate
        let onEvent = onEvent
        let credentials = credentials
        let limiter = connectionLimiter
        let effectiveHost = bindHost.isEmpty ? "127.0.0.1" : bindHost

        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { childChannel in
                let handler = SOCKS5Handler(
                    onConnect: { host, port, ctx, handler in
                        Self.handleConnect(
                            host: host, port: port,
                            context: ctx, handler: handler,
                            dial: dial, gate: gate, onEvent: onEvent, limiter: limiter
                        )
                    },
                    credentials: credentials
                )
                return childChannel.pipeline.addHandler(handler)
            }
            .bind(host: effectiveHost, port: port)
            .get()

        if Task.isCancelled {
            try? await channel.close()
            throw CancellationError()
        }

        self.serverChannel = channel

        guard let localAddress = channel.localAddress, let actualPort = localAddress.port else {
            throw PortForwardError.bindFailed(
                port: port,
                underlying: PortForwardError.invalidConfiguration("Could not determine bound port")
            )
        }

        self.boundHost = effectiveHost
        self.boundPort = actualPort
        Self.logger.info("SOCKS5 proxy started on \(effectiveHost):\(actualPort)")
        return actualPort
    }

    /// Stop the proxy and close all connections.
    func stop() async {
        if let channel = serverChannel {
            try? await channel.close()
            serverChannel = nil
        }
        Self.logger.info("SOCKS5 proxy stopped")
    }

    var address: String { "\(boundHost):\(boundPort)" }
    var port: Int { boundPort }
    var isListening: Bool { serverChannel?.isActive == true }

    // MARK: - Connection Handling

    /// Handle a SOCKS5 CONNECT request: gate it, dial it, then bridge the two channels.
    private static func handleConnect(
        host: String,
        port: Int,
        context: ChannelHandlerContext,
        handler: SOCKS5Handler,
        dial: @escaping Dial,
        gate: Gate?,
        onEvent: (@Sendable (Event) -> Void)?,
        limiter: SOCKS5ConnectionLimiter
    ) {
        // context is only accessed on its event loop; safe across Task boundaries.
        nonisolated(unsafe) let ctx = context
        let socks5Handler = handler

        guard limiter.tryAcquire() else {
            logger.warning("SOCKS5 connection limit reached, refusing \(host):\(port)")
            onEvent?(.refused(host: host, port: port, status: SOCKS5Handler.replyConnectionRefused))
            handler.sendReply(context: context, status: SOCKS5Handler.replyConnectionRefused)
            return
        }

        let timeout = channelCreationTimeoutSeconds

        Task {
            let releaseOnce = OneShotRelease { limiter.release() }
            if let gate, let status = await gate(host, port) {
                releaseOnce.run()
                onEvent?(.refused(host: host, port: port, status: status))
                _ = try? await ctx.eventLoop.submit {
                    socks5Handler.sendReply(context: ctx, status: status)
                }.get()
                return
            }
            let opened = Date()
            let counter = ByteCounter()
            do {
                // Use ChannelBridge (not GlueHandler) because the SOCKS client channel
                // (SelectableEventLoop) and the remote channel may be on
                // different event loops. ChannelBridge handles cross-EL bridging safely.
                let (localGlue, remoteGlue) = ChannelBridge.matchedPair(onClose: {
                    releaseOnce.run()
                    if counter.markClosed() {
                        onEvent?(.closed(host: host, port: port, bytesIn: counter.bytesIn, bytesOut: counter.bytesOut,
                                         duration: Date().timeIntervalSince(opened)))
                    }
                })

                // Race channel creation against a timeout
                let remoteChannel: Channel = try await withCheckedThrowingContinuation { continuation in
                    let race = ChannelCreationRace()

                    Task {
                        do {
                            let ch = try await dial(host, port, remoteGlue)
                            if race.tryComplete() {
                                continuation.resume(returning: ch)
                            } else {
                                ch.close(promise: nil)
                            }
                        } catch {
                            if race.tryComplete() {
                                continuation.resume(throwing: error)
                            }
                        }
                    }

                    Task {
                        try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                        if race.tryComplete() {
                            continuation.resume(throwing: PortForwardError.connectionFailed(
                                target: "\(host):\(port)",
                                underlying: NSError(
                                    domain: "SOCKS5",
                                    code: -1,
                                    userInfo: [NSLocalizedDescriptionKey: "Channel creation timed out"]
                                )
                            ))
                        }
                    }
                }
                onEvent?(.opened(host: host, port: port))

                // Install bridge handler, send success reply, remove SOCKS5 handler.
                // ChannelBridge.onClose will release the limiter when the connection ends.
                _ = try await ctx.eventLoop.submit {
                    let ready = ctx.eventLoop.makePromise(of: Void.self)
                    let countIn = ByteCountingTap(counter: counter, inbound: false)
                    ctx.pipeline.addHandler(countIn).flatMap {
                        ctx.pipeline.addHandler(localGlue)
                    }.flatMap {
                        socks5Handler.sendReply(context: ctx, status: SOCKS5Handler.replySucceeded)
                        socks5Handler.transitionToForwarding(context: ctx)
                        return ctx.pipeline.removeHandler(socks5Handler)
                    }.whenComplete { result in
                        switch result {
                        case .success:
                            ready.succeed(())
                        case .failure(let error):
                            logger.error("Failed to activate SOCKS5 forwarding: \(error)")
                            // Release limiter via one-shot — safe even if ChannelBridge
                            // onClose also fires (won't double-release).
                            releaseOnce.run()
                            if remoteChannel.isActive {
                                remoteChannel.close(promise: nil)
                            }
                            ctx.close(promise: nil)
                            ready.fail(error)
                        }
                    }
                    return ready.futureResult
                }.get()
                remoteChannel.eventLoop.execute {
                    _ = remoteChannel.pipeline.addHandler(ByteCountingTap(counter: counter, inbound: true), position: .before(remoteGlue))
                }

            } catch {
                logger.error("SOCKS5 dial to \(host):\(port) failed: \(error)")
                releaseOnce.run()
                let (status, message) = Self.classify(error)
                onEvent?(.failed(host: host, port: port, status: status, error: message))
                _ = try? await ctx.eventLoop.submit {
                    socks5Handler.sendReply(context: ctx, status: status)
                }.get()
            }
        }
    }

    /// A readable message and the SOCKS reply that best matches a dial failure.
    private static func classify(_ error: Error) -> (status: UInt8, message: String) {
        if let dial = error as? SOCKS5DialError { return (dial.status, dial.message) }
        switch posixCode(of: error) {
        case .ECONNREFUSED?:
            return (SOCKS5Handler.replyConnectionRefused,
                    String(localized: "Nothing is accepting connections on that port.", comment: "Proxy dial failure"))
        case .ENETDOWN?, .ENETUNREACH?:
            return (SOCKS5Handler.replyNetworkUnreachable,
                    String(localized: "The network is not reachable.", comment: "Proxy dial failure"))
        case .EHOSTUNREACH?, .EHOSTDOWN?:
            return (SOCKS5Handler.replyHostUnreachable,
                    String(localized: "The host is not reachable.", comment: "Proxy dial failure"))
        case .ETIMEDOUT?:
            return (SOCKS5Handler.replyHostUnreachable,
                    String(localized: "The host did not answer in time.", comment: "Proxy dial failure"))
        default:
            return (SOCKS5Handler.replyHostUnreachable, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private static func posixCode(of error: Error) -> POSIXErrorCode? {
        if let nw = error as? NWError, case .posix(let code) = nw { return code }
        if let posix = error as? POSIXError { return posix.code }
        if let io = error as? IOError { return POSIXErrorCode(rawValue: io.errnoCode) }
        return nil
    }
}

/// A dial failure that maps to a specific SOCKS5 reply.
nonisolated struct SOCKS5DialError: LocalizedError, Sendable {
    let status: UInt8
    let message: String
    var errorDescription: String? { message }
}

/// Byte totals for one proxied connection.
private nonisolated final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var inbound = 0
    private var outbound = 0
    private var closed = false

    var bytesIn: Int { lock.withLock { inbound } }
    var bytesOut: Int { lock.withLock { outbound } }

    func add(_ count: Int, inbound isInbound: Bool) {
        lock.withLock {
            if isInbound { inbound += count } else { outbound += count }
        }
    }

    /// True the first time only.
    func markClosed() -> Bool {
        lock.withLock {
            defer { closed = true }
            return !closed
        }
    }
}

/// Counts bytes read from one side; `inbound` is the remote (download) side.
private nonisolated final class ByteCountingTap: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    private let counter: ByteCounter
    private let inbound: Bool

    init(counter: ByteCounter, inbound: Bool) {
        self.counter = counter
        self.inbound = inbound
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        counter.add(unwrapInboundIn(data).readableBytes, inbound: inbound)
        context.fireChannelRead(data)
    }
}
