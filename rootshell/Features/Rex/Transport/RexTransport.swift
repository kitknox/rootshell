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

    /// Tears down whatever carries the sockets. Idempotent.
    func shutdown() async
}

nonisolated extension RexTransport {
    func shutdown() async {}
    var socketPath: String? { nil }
    var silenceLimit: TimeInterval? { 110 }
}

/// A transport whose connections are plain byte streams: a unix socket, an
/// SSH stream-local channel, or a tunnel connection.
nonisolated struct RexPipeTransport: RexTransport {
    let isRemote: Bool
    /// Over a socket or tunnel the server accepts any host name.
    var host = "rex"
    var socketPath: String?
    var silenceLimit: TimeInterval? = 110
    let dial: @Sendable () async throws -> any AsyncBytePipe
    var onShutdown: (@Sendable () async -> Void)?

    func openSocket(path: String, subprotocol: String) async throws -> any RexSocket {
        let pipe = try await dial()
        do {
            return try await RexWebSocket.connect(pipe: pipe, host: host, path: path, subprotocol: subprotocol)
        } catch {
            await pipe.close()
            throw error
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
