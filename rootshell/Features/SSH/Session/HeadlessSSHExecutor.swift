//
//  HeadlessSSHExecutor.swift
//  rootshell
//
//  Runs a single command on a remote SSH host without a remote terminal: connect,
//  execute, return output. Host keys validate strictly against known hosts
//  and trusted CAs with no prompt — an unknown or changed key rejects.
//  Shared by the MCP ssh_execute tool and the Run Command Shortcuts intent.
//

import Foundation
import Citadel
import NIOCore
import NIOSSH
import os.log

@MainActor
enum HeadlessSSHExecutor {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "HeadlessSSHExecutor")

    /// Bound on every close — a half-dead channel can park NIO's close
    /// future indefinitely (see AsyncTimeout.swift).
    private static let closeTimeoutSeconds: TimeInterval = 2.0

    struct CommandOutput: Sendable {
        /// nil when the command was forcibly terminated after exceeding the
        /// output cap, so no exit status ever arrived — do not report such a
        /// run as having succeeded.
        let exitCode: Int?
        let stdout: String
        let stderr: String
        let durationMs: Int
        /// Output exceeded the byte cap and was cut off during collection.
        let truncated: Bool
    }

    /// Marker so errors thrown by caller-supplied auth builders surface
    /// unchanged (the MCP tool throws typed MCPErrors with their own
    /// JSON-RPC codes) instead of being folded into `connectionFailed`.
    private struct AuthBuilderFailure: Error {
        let underlying: Error
    }

    enum ExecError: Error, CustomLocalizedStringResourceConvertible {
        case connectionFailed(String)
        case hostKeyUntrusted(host: String, port: Int)
        case commandFailed(String)
        case timedOut(seconds: Int)

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .connectionFailed(let message):
                return "SSH connection failed: \(message)"
            case .hostKeyUntrusted(let host, let port):
                return "The host key for \(host):\(port) is not trusted (unknown or changed key). Open a terminal session to this host once to verify and save its host key, then retry."
            case .commandFailed(let message):
                return "Command failed: \(message)"
            case .timedOut(let seconds):
                return "Command timed out after \(seconds) seconds."
            }
        }
    }

    typealias TargetAuthBuilder = @MainActor (SSHConfig) async throws -> SSHAuthAttempt
    typealias JumpAuthBuilder = @MainActor (SSHConfig.JumpHostConfig) async throws -> SSHAuthAttempt

    /// Both live clients for a session; the jump client must outlive the
    /// target client and be closed with it.
    fileprivate struct Connection {
        let client: SSHClient
        let jumpClient: SSHClient?
    }

    /// Connects to `config`'s host (directly or via its jump host), runs
    /// `command`, and returns its output. `timeout` bounds the command
    /// execution; connection setup is separately bounded by the login
    /// timeout. Custom auth builders let callers layer their own fallback
    /// policy (the MCP tool substitutes a default key for password auth);
    /// by default the config's configured auth method is used as-is.
    static func execute(
        config: SSHConfig,
        command: String,
        timeout: Int,
        logLabel: String,
        maxOutputBytes: Int = 4 * 1024 * 1024,
        buildTargetAuth: TargetAuthBuilder? = nil,
        buildJumpAuth: JumpAuthBuilder? = nil
    ) async throws -> CommandOutput {
        let timeout = max(1, timeout)
        let maxOutputBytes = max(1024, maxOutputBytes)
        let connection = try await connect(
            config: config,
            logLabel: logLabel,
            buildTargetAuth: buildTargetAuth ?? { try await SSHConnectionHelper.buildAuthMethod(for: $0) },
            buildJumpAuth: buildJumpAuth ?? { try await SSHConnectionHelper.buildAuthMethod(for: $0) }
        )

        // SSHClient is thread-safe via its event loop but not marked
        // Sendable; boxes carry the references into the @Sendable timeout
        // and cancellation closures (see SSHCancellationBoxes.swift).
        let clientBox = CancellationSSHClientBox(connection.client)
        let jumpClientBox = connection.jumpClient.map { CancellationSSHClientBox($0) }

        func closeConnection() async {
            await closeQuietly(clientBox)
            if let jumpClientBox {
                await closeQuietly(jumpClientBox)
            }
        }

        let startTime = Date()
        do {
            // withTimeout doesn't propagate surrounding-task cancellation
            // (see AsyncTimeout.swift) — the handler closes the clients so a
            // cancelled Shortcut doesn't leave the remote command running.
            let collected = try await withTaskCancellationHandler {
                try await withTimeout(seconds: TimeInterval(timeout)) {
                    try await collectOutput(clientBox: clientBox, command: command, maxOutputBytes: maxOutputBytes)
                }
            } onCancel: {
                Task { @MainActor in
                    await closeQuietly(clientBox)
                    if let jumpClientBox {
                        await closeQuietly(jumpClientBox)
                    }
                }
            }
            // Closing the channel from onCancel can end the stream normally
            // — don't let a cancelled run fall through the success path.
            try Task.checkCancellation()
            let durationMs = Int(Date().timeIntervalSince(startTime) * 1000)
            await closeConnection()
            return CommandOutput(
                exitCode: collected.exitCode,
                stdout: String(buffer: collected.stdout),
                stderr: String(buffer: collected.stderr),
                durationMs: durationMs,
                truncated: collected.truncated
            )
        } catch is TimeoutError {
            Self.logger.error("Command timed out after \(timeout)s")
            await closeConnection()
            throw ExecError.timedOut(seconds: timeout)
        } catch is CancellationError {
            // onCancel already closed the clients; close again is a no-op.
            await closeConnection()
            throw CancellationError()
        } catch {
            Self.logger.error("Command execution failed: \(error.localizedDescription)")
            await closeConnection()
            throw ExecError.commandFailed(error.localizedDescription)
        }
    }

    /// Connects directly or through the jump host, mapping failures to ExecError.
    private static func connect(
        config: SSHConfig,
        logLabel: String,
        buildTargetAuth: TargetAuthBuilder,
        buildJumpAuth: JumpAuthBuilder
    ) async throws -> Connection {
        do {
            if let jumpConfig = config.jumpHost {
                return try await connectViaJumpHost(
                    config: config,
                    jumpConfig: jumpConfig,
                    logLabel: logLabel,
                    buildTargetAuth: buildTargetAuth,
                    buildJumpAuth: buildJumpAuth
                )
            }
            return Connection(
                client: try await connectDirect(config: config, logLabel: logLabel, buildTargetAuth: buildTargetAuth),
                jumpClient: nil
            )
        } catch let error as ExecError {
            throw error
        } catch let failure as AuthBuilderFailure {
            // Auth builders throw caller-typed errors — pass them through.
            throw failure.underlying
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("SSH connection failed: \(error.localizedDescription)")
            if error is HostKeyRejectedError || error is InvalidHostKey {
                throw ExecError.hostKeyUntrusted(host: config.host, port: config.port)
            }
            throw ExecError.connectionFailed(error.localizedDescription)
        }
    }

    // MARK: - Live Connection

    /// A connection held open across several short commands (Open in Folder
    /// browsing on a mosh host, which has no exec channel of its own). One
    /// authentication for the palette's lifetime instead of one per listing.
    final class LiveConnection {
        private let clientBox: CancellationSSHClientBox
        private let jumpClientBox: CancellationSSHClientBox?
        private var closed = false

        fileprivate init(connection: Connection) {
            clientBox = CancellationSSHClientBox(connection.client)
            jumpClientBox = connection.jumpClient.map { CancellationSSHClientBox($0) }
        }

        func execute(command: String, timeout: TimeInterval, maxOutputBytes: Int) async throws -> CommandOutput {
            guard !closed else { throw ExecError.connectionFailed("closed") }
            let clientBox = clientBox
            let startTime = Date()
            do {
                let collected = try await withTimeout(seconds: timeout) {
                    try await HeadlessSSHExecutor.collectOutput(
                        clientBox: clientBox, command: command, maxOutputBytes: maxOutputBytes
                    )
                }
                return CommandOutput(
                    exitCode: collected.exitCode,
                    stdout: String(buffer: collected.stdout),
                    stderr: String(buffer: collected.stderr),
                    durationMs: Int(Date().timeIntervalSince(startTime) * 1000),
                    truncated: collected.truncated
                )
            } catch is TimeoutError {
                throw ExecError.timedOut(seconds: Int(timeout))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ExecError.commandFailed(error.localizedDescription)
            }
        }

        #if !targetEnvironment(macCatalyst) && !CHINA_BUILD
        /// A single exec channel with no PTY. The caller owns the connection
        /// and closes it (including any jump client) on every exit path.
        func stream(command: String, io: ShellCommandIO) async throws -> Int32 {
            guard !closed else { throw ExecError.connectionFailed("closed") }
            return try await Self.pump(client: clientBox, command: command, io: io)
        }

        // Keep channel setup and draining independent of UI actor load.
        @concurrent
        private static func pump(client: CancellationSSHClientBox, command: String, io: ShellCommandIO) async throws -> Int32 {
            let (channel, stream, reads) = try await SSHExecReadGate.open(client, command: command)

            // A remote command can exit without ever reading its input.
            // Stop on exit-status, then join before releasing the shell cursor.
            let writer = Task<ShellError?, Never> {
                defer { channel.close(mode: .output, promise: nil) }
                do {
                    try await io.stdin?.forward { bytes in
                        try await channel.writeAndFlush(SSHChannelData(
                            type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes))
                        ))
                    }
                } catch let inputFailure as ShellError {
                    return inputFailure
                } catch {
                    // A rejected write must not discard buffered output or
                    // the remote exit status. Close only the sending half.
                }
                return nil
            }

            var streamFailure: Error?
            var code: Int?
            do {
                for try await event in stream {
                    try Task.checkCancellation()
                    let sink: @Sendable (Data) -> Void
                    let bytes: Data
                    switch event {
                    case .stdout(let buffer):
                        sink = io.stdout
                        bytes = Data(buffer.readableBytesView)
                    case .stderr(let buffer):
                        sink = io.stderr
                        bytes = Data(buffer.readableBytesView)
                    case .exitStatus(let status):
                        writer.cancel()
                        code = status
                        continue
                    }
                    // Return read credit only after the blocking sink drains.
                    await io.deliver(bytes, to: sink)
                    if io.isCancelled() { code = 141; break }
                    reads.consumed(bytes.count, on: channel)
                }
            } catch let failure as SSHClient.CommandFailed {
                code = failure.exitCode
            } catch {
                streamFailure = error
            }
            writer.cancel()
            // Resolve any write still waiting for remote window credit.
            channel.close(promise: nil)
            let inputFailure = await writer.value
            try Task.checkCancellation()
            if let streamFailure { throw streamFailure }
            if let inputFailure { throw inputFailure }
            guard let code else { throw ExecError.commandFailed("SSH channel closed without an exit status") }
            return Int32(clamping: code)
        }
        #endif

        func close() async {
            guard !closed else { return }
            closed = true
            await HeadlessSSHExecutor.closeQuietly(clientBox)
            if let jumpClientBox { await HeadlessSSHExecutor.closeQuietly(jumpClientBox) }
        }
    }

    /// Opens a connection the caller closes. Same strict host-key policy and
    /// configured auth as `execute`.
    /// An owning terminal may supply a challenge sheet independently of command I/O.
    static func open(
        config: SSHConfig, logLabel: String,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> LiveConnection {
        let connection = try await connect(
            config: config,
            logLabel: logLabel,
            buildTargetAuth: {
                try await SSHConnectionHelper.buildAuthMethod(for: $0, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
            },
            buildJumpAuth: {
                try await SSHConnectionHelper.buildAuthMethod(for: $0, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
            }
        )
        return LiveConnection(connection: connection)
    }

    // MARK: - Output Collection

    private struct CollectedOutput: Sendable {
        /// nil when no exit status arrived before collection ended.
        let exitCode: Int?
        let stdout: ByteBuffer
        let stderr: ByteBuffer
        let truncated: Bool
    }

    /// Streams the command's output, keeping at most `maxOutputBytes` per
    /// stream. On cap breach the command channel is closed immediately —
    /// Citadel's stream has no backpressure, so a fast producer would
    /// otherwise keep queuing chunks upstream faster than a drain loop can
    /// discard them. Closing forfeits the exit status; the truncated result
    /// reports the partial output.
    private nonisolated static func collectOutput(
        clientBox: CancellationSSHClientBox,
        command: String,
        maxOutputBytes: Int
    ) async throws -> CollectedOutput {
        let (channel, stream) = try await clientBox.client.executeCommandBidirectional(command)
        var stdout = ByteBuffer()
        var stderr = ByteBuffer()
        var exitCode: Int?
        var truncated = false

        func append(_ chunk: ByteBuffer, to buffer: inout ByteBuffer) {
            let room = maxOutputBytes - buffer.readableBytes
            if chunk.readableBytes <= room {
                buffer.writeImmutableBuffer(chunk)
            } else {
                if room > 0 {
                    var partial = chunk
                    if let slice = partial.readSlice(length: room) {
                        buffer.writeImmutableBuffer(slice)
                    }
                }
                truncated = true
            }
        }

        do {
            for try await chunk in stream {
                switch chunk {
                case .stdout(let buffer):
                    append(buffer, to: &stdout)
                case .stderr(let buffer):
                    append(buffer, to: &stderr)
                case .exitStatus(let status):
                    exitCode = status
                }
                if truncated {
                    // Kill the command at the source; fire-and-forget so a
                    // parked close future can't hang collection.
                    channel.close(promise: nil)
                    break
                }
            }
        } catch let failure as SSHClient.CommandFailed {
            // Non-zero exit finishes the stream throwing; the status itself
            // was already yielded, but take it from the error to be safe.
            exitCode = failure.exitCode
        } catch {
            // A close triggered by truncation can surface as a stream error;
            // the partial output is still the result.
            if !truncated { throw error }
        }

        // A normal finish without an explicit status is success; after a
        // truncation close the status is genuinely unknown — leave it nil.
        if exitCode == nil && !truncated {
            exitCode = 0
        }
        return CollectedOutput(exitCode: exitCode, stdout: stdout, stderr: stderr, truncated: truncated)
    }

    // MARK: - Connection

    private static func connectDirect(
        config: SSHConfig,
        logLabel: String,
        buildTargetAuth: TargetAuthBuilder
    ) async throws -> SSHClient {
        let authMethod: SSHAuthAttempt
        do {
            authMethod = try await buildTargetAuth(config)
        } catch {
            throw AuthBuilderFailure(underlying: error)
        }

        // Pre-resolve CGNAT IPv4 and route through MPTCPBootstrap
        // (NWConnection) so Tailscale's NAT/DERP path is set up before the
        // first SYN — POSIX races this for NAT'd targets outside the home
        // network.
        let resolved = config.cachedIP ?? config.host
        let connectHost: String
        if let ip = try await NetworkAddressUtils.requestedAddress(hostname: config.host, family: config.shellOptions.addressFamily) {
            connectHost = ip
        } else if let cgnatIP = await NetworkAddressUtils.resolveToCGNATIPv4(hostname: resolved) {
            connectHost = cgnatIP
        } else {
            connectHost = resolved
        }
        let directChannel = try await MPTCPBootstrap.connectPlainChannel(
            host: connectHost, port: config.port
        )
        var settings = SSHClientSettings(
            host: connectHost,
            port: config.port,
            authenticationMethod: { authMethod.method },
            // Headless strict: known/CA-signed keys pass, new or changed
            // keys reject. Keyed by the configured hostname, not the
            // resolved dial host.
            hostKeyValidator: SSHConnectionHelper.buildHostKeyValidator(
                for: config.host,
                port: config.port,
                label: logLabel,
                onValidation: nil
            )
        )
        settings.algorithms = .all
        settings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
        settings.protocolOptions = SSHConnectionHelper.hostCertificateProtocolOptions(forHost: config.host)
        let directChannelBox = CancellationChannelBox(directChannel)
        if Task.isCancelled {
            await closeQuietly(directChannelBox)
            throw CancellationError()
        }
        do {
            // Cancellation during the handshake closes the channel so a
            // cancelled Shortcut doesn't wait out the login timeout.
            return try await withTaskCancellationHandler {
                try await authMethod.connect(on: directChannel, settings: settings)
            } onCancel: {
                _ = directChannelBox.channel.close()
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            await closeQuietly(directChannelBox)
            throw error
        }
    }

    private static func connectViaJumpHost(
        config: SSHConfig,
        jumpConfig: SSHConfig.JumpHostConfig,
        logLabel: String,
        buildTargetAuth: TargetAuthBuilder,
        buildJumpAuth: JumpAuthBuilder
    ) async throws -> Connection {
        let jumpAuth: SSHAuthAttempt
        do {
            jumpAuth = try await buildJumpAuth(jumpConfig)
        } catch {
            throw AuthBuilderFailure(underlying: error)
        }

        // Pre-resolve jump host to CGNAT IPv4 and route through
        // MPTCPBootstrap so the TCP setup goes via NWConnection (same
        // Tailscale-NAT rationale as the direct path).
        let jumpConnectHost: String
        if let cgnatIP = await NetworkAddressUtils.resolveToCGNATIPv4(hostname: jumpConfig.host) {
            jumpConnectHost = cgnatIP
        } else {
            jumpConnectHost = jumpConfig.host
        }
        let jumpChannel = try await MPTCPBootstrap.connectPlainChannel(
            host: jumpConnectHost, port: jumpConfig.port
        )
        var jumpSettings = SSHClientSettings(
            host: jumpConnectHost,
            port: jumpConfig.port,
            authenticationMethod: { jumpAuth.method },
            hostKeyValidator: SSHConnectionHelper.buildHostKeyValidator(
                for: jumpConfig.host,
                port: jumpConfig.port,
                label: "\(logLabel) Jump",
                onValidation: nil
            )
        )
        jumpSettings.algorithms = .all
        jumpSettings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
        jumpSettings.protocolOptions = SSHConnectionHelper.hostCertificateProtocolOptions(forHost: jumpConfig.host)
        let jumpChannelBox = CancellationChannelBox(jumpChannel)
        if Task.isCancelled {
            await closeQuietly(jumpChannelBox)
            throw CancellationError()
        }
        let jumpClient: SSHClient
        do {
            // Cancellation during the handshake closes the channel so a
            // cancelled Shortcut doesn't wait out the login timeout.
            jumpClient = try await withTaskCancellationHandler {
                try await jumpAuth.connect(on: jumpChannel, settings: jumpSettings)
            } onCancel: {
                _ = jumpChannelBox.channel.close()
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            await closeQuietly(jumpChannelBox)
            // Attribute a rejected key to the jump host, not the target the
            // outer catch would name.
            if error is HostKeyRejectedError || error is InvalidHostKey {
                throw ExecError.hostKeyUntrusted(host: jumpConfig.host, port: jumpConfig.port)
            }
            throw error
        }

        do {
            var currentHop: SSHConfig.JumpHostConfig?
            let lastHop: SSHClient
            do {
                lastHop = try await SSHConnectionHelper.jumpThrough(
                    config.extraJumpHosts ?? [], from: jumpClient,
                    auth: { hop in
                        currentHop = hop
                        do { return try await buildJumpAuth(hop) } catch { throw AuthBuilderFailure(underlying: error) }
                    },
                    hostKeyValidator: { hop, hopNumber in
                        SSHConnectionHelper.buildHostKeyValidator(
                            for: hop.host, port: hop.port, label: "\(logLabel) Jump \(hopNumber)", onValidation: nil
                        )
                    }
                ).last ?? jumpClient
            } catch let error where error is HostKeyRejectedError || error is InvalidHostKey {
                let hop = currentHop ?? jumpConfig
                throw ExecError.hostKeyUntrusted(host: hop.host, port: hop.port)
            }

            let targetAuth: SSHAuthAttempt
            do {
                targetAuth = try await buildTargetAuth(config)
            } catch {
                throw AuthBuilderFailure(underlying: error)
            }

            let targetHost = config.cachedIP ?? config.host
            var targetSettings = SSHClientSettings(
                host: targetHost,
                port: config.port,
                authenticationMethod: { targetAuth.method },
                hostKeyValidator: SSHConnectionHelper.buildHostKeyValidator(
                    for: config.host,
                    port: config.port,
                    label: logLabel,
                    onValidation: nil
                )
            )
            targetSettings.algorithms = .all
            targetSettings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
            targetSettings.protocolOptions = SSHConnectionHelper.hostCertificateProtocolOptions(forHost: config.host)

            // Closing the jump client on cancel cascades to the DirectTCPIP
            // child channel carrying the target handshake.
            let jumpClientBox = CancellationSSHClientBox(jumpClient)
            let targetClient = try await withTaskCancellationHandler {
                try await targetAuth.jump(from: lastHop, settings: targetSettings)
            } onCancel: {
                Task { try? await jumpClientBox.client.close() }
            }
            return Connection(client: targetClient, jumpClient: jumpClient)
        } catch {
            await closeQuietly(CancellationSSHClientBox(jumpClient))
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    // MARK: - Bounded Cleanup

    private static func closeQuietly(_ box: CancellationSSHClientBox) async {
        try? await withTimeout(seconds: closeTimeoutSeconds) {
            try? await box.client.close()
        }
    }

    private static func closeQuietly(_ box: CancellationChannelBox) async {
        try? await withTimeout(seconds: closeTimeoutSeconds) {
            try? await box.channel.close()
        }
    }
}

/// Citadel uses an unbounded stream and may coalesce or split a read into
/// several events. Count bytes in front of its handler, not events. With
/// autoRead off, NIOSSH stops replenishing the remote window until we read
/// again. At most one new delivery batch can queue behind a blocked sink.
nonisolated final class SSHExecReadGate: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias Stream = (Channel, AsyncThrowingStream<ExecCommandOutput, Error>, SSHExecReadGate)
    private var pending = 0 // confined to the child channel's event loop

    /// Install before hopping back to the UI actor, even when it is busy.
    @concurrent
    static func open(
        _ client: CancellationSSHClientBox, command: String,
        environment: [SSHChannelRequestEvent.EnvironmentRequest] = []
    ) async throws -> Stream {
        let (channel, stream) = try await client.client.executeCommandBidirectional(command, environment: environment)
        let reads = SSHExecReadGate()
        do {
            try await channel.pipeline.addHandler(reads, position: .first).get()
        } catch {
            // Short commands can already have closed with finite output queued.
            if channel.isActive {
                channel.close(promise: nil)
                throw error
            }
        }
        return (channel, stream, reads)
    }

    /// Send a real SSH "shell" request without a preceding "pty-req".
    /// Unlike Citadel's withTTY, expose the child channel for stdin EOF and
    /// use the same read credit as exec, including for non-POSIX login shells.
    @concurrent
    static func openShell(
        on transport: Channel, environment: [SSHChannelRequestEvent.EnvironmentRequest]
    ) async throws -> Stream {
        let reads = SSHExecReadGate()
        let (events, output) = AsyncThrowingStream<ExecCommandOutput, Error>.makeStream()
        let loop = transport.eventLoop
        try Task.checkCancellation()
        let promise = loop.makePromise(of: Channel.self)
        let channel = try await withTaskCancellationHandler {
            loop.execute {
                guard let handler = try? transport.pipeline.syncOperations.handler(type: NIOSSHHandler.self) else {
                    promise.fail(SSHError.channelCreationFailed)
                    return
                }
                // Match Citadel's channel-open deadline. Closing the pending
                // child also releases its channel ID when the peer never replies.
                let timeout = loop.scheduleTask(in: .seconds(15)) { promise.fail(SSHError.connectionTimeout) }
                promise.futureResult.whenComplete { _ in timeout.cancel() }
                handler.createChannel(promise, channelType: .session) { child, _ in
                    promise.futureResult.whenFailure { _ in child.close(promise: nil) }
                    return child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                        child.pipeline.addHandlers(reads, ShellOutput(output))
                    }
                }
            }
            return try await promise.futureResult.get()
        } onCancel: {
            promise.fail(CancellationError())
        }
        do {
            try Task.checkCancellation()
            for request in environment { try await channel.triggerUserOutboundEvent(request) }
            try await channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true))
            return (channel, events, reads)
        } catch {
            channel.close(promise: nil)
            throw error
        }
    }

    private final class ShellOutput: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = SSHChannelData
        let output: AsyncThrowingStream<ExecCommandOutput, Error>.Continuation

        init(_ output: AsyncThrowingStream<ExecCommandOutput, Error>.Continuation) {
            self.output = output
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let chunk = unwrapInboundIn(data)
            if case .byteBuffer(let bytes) = chunk.data {
                output.yield(chunk.type == .stdErr ? .stderr(bytes) : .stdout(bytes))
            }
        }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            switch event {
            case let status as SSHChannelRequestEvent.ExitStatus: output.yield(.exitStatus(status.exitStatus))
            case is ChannelFailureEvent: output.finish(throwing: CitadelError.channelFailure)
            default: context.fireUserInboundEventTriggered(event)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) { output.finish(throwing: error) }
        func handlerRemoved(context: ChannelHandlerContext) { output.finish() }
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        channel.setOption(ChannelOptions.autoRead, value: false).whenComplete { result in
            switch result {
            case .success: channel.read()
            case .failure(let error):
                channel.pipeline.fireErrorCaught(error)
                channel.close(promise: nil)
            }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        pending += unwrapInboundIn(data).data.readableBytes
        context.fireChannelRead(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        context.fireChannelReadComplete()
        if pending == 0 { context.read() }
    }

    func consumed(_ count: Int, on channel: Channel) {
        channel.eventLoop.execute {
            // Some bytes may already have been queued before handlerAdded.
            self.pending = max(0, self.pending - count)
            if self.pending == 0, channel.isActive { channel.read() }
        }
    }
}
