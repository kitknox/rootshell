//
//  RexTransport.swift
//  rootshell
//
//  How a Rex server is reached. A transport opens one WebSocket per call:
//  the control connection, and one data connection for each block shown.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

nonisolated protocol RexTransport: Sendable {
    /// Opens a WebSocket at `path` on the server's HTTP endpoint.
    func openSocket(path: String, subprotocol: String) async throws -> any RexSocket

    /// Whether the server is across a network. A server on this machine has
    /// no latency for typing prediction to hide.
    var isRemote: Bool { get }

    /// The server socket the connection dials, when it dials one.
    var socketPath: String? { get }

    /// How long the control connection may hear nothing before it counts
    /// as lost. Nil when what carries it outlasts an outage on its own.
    var silenceLimit: TimeInterval? { get }

    /// How often the control connection is asked for a sign of life.
    var pingInterval: TimeInterval { get }

    /// How long opening one connection may take, handshakes included.
    var openTimeout: TimeInterval? { get }

    /// Tears down whatever carries the sockets. Idempotent.
    func shutdown() async
}

nonisolated extension RexTransport {
    func shutdown() async {}
    var socketPath: String? { nil }
    var silenceLimit: TimeInterval? { 60 }
    var pingInterval: TimeInterval { 25 }
    var openTimeout: TimeInterval? { 30 }
}

private nonisolated struct RexBoundedState<T> {
    var waiter: CheckedContinuation<T, Error>?
    /// Set once; what came before anyone waited is kept here.
    var result: Result<T, Error>?
}

/// Runs `work`, but waits for it no longer than `seconds`, nor once the
/// caller is cancelled: opening a channel on a dead link heeds neither. What
/// it still brings then goes to `discard`.
nonisolated func rexBounded<T: Sendable>(
    _ seconds: TimeInterval?,
    discard: @escaping @Sendable (T) -> Void,
    _ work: @escaping @Sendable () async throws -> T
) async throws -> T {
    let state = OSAllocatedUnfairLock(uncheckedState: RexBoundedState<T>())
    /// False if the wait had already ended some other way.
    @Sendable func finish(_ result: Result<T, Error>) -> Bool {
        let (isFirst, waiter) = state.withLockUnchecked { state -> (Bool, CheckedContinuation<T, Error>?) in
            guard state.result == nil else { return (false, nil) }
            state.result = result
            return (true, state.waiter)
        }
        waiter?.resume(with: result)
        return isFirst
    }
    let task = Task.detached {
        do {
            let value = try await work()
            if !finish(.success(value)) { discard(value) }
        } catch {
            _ = finish(.failure(error))
        }
    }
    let limit = seconds.map { seconds in
        Task.detached {
            try await Task.sleep(for: .seconds(seconds))
            if finish(.failure(RexError.timedOut(method: "the connection"))) { task.cancel() }
        }
    }
    defer { limit?.cancel() }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            let result = state.withLockUnchecked { state -> Result<T, Error>? in
                state.waiter = continuation
                return state.result
            }
            if let result { continuation.resume(with: result) }
        }
    } onCancel: {
        if finish(.failure(CancellationError())) { task.cancel() }
    }
}

/// A transport whose connections are plain byte streams: a unix socket, an
/// SSH stream-local channel, or a tunnel connection.
nonisolated struct RexPipeTransport: RexTransport {
    let isRemote: Bool
    /// Over a socket or tunnel the server accepts any host name.
    var host = "rex"
    var socketPath: String?
    var silenceLimit: TimeInterval? = 60
    var pingInterval: TimeInterval = 25
    var openTimeout: TimeInterval? = 30
    /// `dial` has time limits of its own, as when it tries several relays in
    /// turn; `openTimeout` then covers only the handshake after it.
    var dialLimitsItself = false
    let dial: @Sendable () async throws -> any AsyncBytePipe
    var onShutdown: (@Sendable () async -> Void)?

    func openSocket(path: String, subprotocol: String) async throws -> any RexSocket {
        let dialed = dialLimitsItself ? try await dial() : nil
        return try await rexBounded(openTimeout, discard: { $0.abort() }) { [dial, host] () -> RexWebSocket in
            let pipe: any AsyncBytePipe
            if let dialed { pipe = dialed } else { pipe = try await dial() }
            do {
                return try await RexWebSocket.connect(pipe: pipe, host: host, path: path, subprotocol: subprotocol)
            } catch {
                await pipe.close()
                throw error
            }
        }
    }

    func shutdown() async {
        await onShutdown?()
    }
}

#if targetEnvironment(macCatalyst) || targetEnvironment(simulator) || os(macOS)
nonisolated enum RexLocalSocket {
    /// Where a server on this Mac listens unless told otherwise.
    static var defaultPath: String {
        // A simulator's home is its container; the server belongs to the host.
        let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSHomeDirectory()
        return home + "/Library/Application Support/rex/server.sock"
    }

    static func transport(path: String = defaultPath) -> RexPipeTransport {
        RexPipeTransport(isRemote: false, host: "localhost", socketPath: path) {
            try connect(path: path)
        }
    }

    static func connect(path: String) throws -> FileDescriptorBytePipe {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        // sun_path holds 104 bytes with its terminator.
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw RexError.malformed("the socket path is too long")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(fd)
            throw POSIXError(code)
        }
        return FileDescriptorBytePipe(fd: fd)
    }
}
#endif
