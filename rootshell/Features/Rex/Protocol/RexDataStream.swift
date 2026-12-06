//
//  RexDataStream.swift
//  rootshell
//
//  One data connection: the bytes a single block produces. Opened with a
//  one-time ticket, or resumed after a drop with the last welcome's token and
//  the exact number of stream bytes already taken.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexDataStreamError: Error, Equatable {
    /// The server refused the handshake; `reason` is its one-byte code.
    case rejected(reason: UInt8)
    /// The block closed; there is nothing to reconnect to.
    case blockClosed
    /// The stream cannot be resumed; start over with a new ticket.
    case restartRequired
    /// The connection dropped; the stream waits to be resumed.
    case interrupted

    /// A refused handshake that a new ticket may fix.
    var canRestart: Bool {
        switch self {
        case .rejected(let reason): return reason != 0x06 && reason != 0x07
        case .restartRequired, .interrupted: return true
        case .blockClosed: return false
        }
    }
}

nonisolated final class RexDataStream: @unchecked Sendable {
    private let socket: any RexSocket
    /// Marks the server's own messages inside the stream.
    let nonce: UInt64
    /// Sent in a RESUME to continue this stream on a new connection.
    let resumeToken: Data
    /// How long the server keeps a dropped stream for a resume.
    let keepInterval: Duration

    private init(socket: any RexSocket, welcome: Data) throws {
        guard welcome.count == 32, welcome[welcome.startIndex] == 0x81 else {
            throw RexError.malformed("data welcome")
        }
        let bytes = [UInt8](welcome)
        self.socket = socket
        resumeToken = Data(bytes[1..<17])
        let keep = bytes[20..<24].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
        keepInterval = .milliseconds(Int(keep))
        nonce = bytes[24..<32].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
    }

    /// Starts a block's stream with a ticket from `data.connect`.
    static func open(transport: any RexTransport, ticket: String, subprotocol: String = Rex.terminalSubprotocol) async throws -> RexDataStream {
        guard let raw = Self.decodeTicket(ticket) else { throw RexError.malformed("data ticket") }
        return try await handshake(transport: transport, subprotocol: subprotocol, hello: Data([0x01]) + raw)
    }

    /// Continues a dropped stream from the first byte not yet received.
    static func resume(
        transport: any RexTransport,
        token: Data,
        received: UInt64,
        subprotocol: String = Rex.terminalSubprotocol
    ) async throws -> RexDataStream {
        var hello = Data([0x02]) + token
        for shift in stride(from: 0, to: 64, by: 8) { hello.append(UInt8((received >> UInt64(shift)) & 0xFF)) }
        return try await handshake(transport: transport, subprotocol: subprotocol, hello: hello)
    }

    private static func handshake(transport: any RexTransport, subprotocol: String, hello: Data) async throws -> RexDataStream {
        let socket = try await transport.openSocket(path: "/api/data", subprotocol: subprotocol)
        socket.send(binary: hello)
        do {
            guard case .binary(let answer) = try await socket.receive(), let first = answer.first else {
                throw RexError.malformed("data handshake answer")
            }
            if first == 0x82 {
                socket.close()
                throw RexDataStreamError.rejected(reason: answer.count > 1 ? answer[answer.startIndex + 1] : 0)
            }
            return try RexDataStream(socket: socket, welcome: answer)
        } catch let error as RexWebSocketError {
            throw Self.translate(error)
        }
    }

    /// The next piece of the stream, or nil when the stream ended.
    func next() async throws -> Data? {
        do {
            while true {
                if case .binary(let data) = try await socket.receive() { return data }
            }
        } catch RexWebSocketError.closed(let code, _) where code == 1000 {
            return nil
        } catch let error as RexWebSocketError {
            throw Self.translate(error)
        }
    }

    /// Ends the stream on the server.
    func end() {
        socket.close(code: 1000)
    }

    /// Leaves the stream waiting for a resume.
    func drop() {
        socket.abort()
    }

    private static func translate(_ error: RexWebSocketError) -> Error {
        guard case .closed(let code, _) = error else { return error }
        switch code {
        case 4000: return RexDataStreamError.blockClosed
        case 1008, 1011, 1013: return RexDataStreamError.restartRequired
        default: return RexDataStreamError.interrupted
        }
    }

    /// A ticket is 16 bytes as base64url without padding.
    static func decodeTicket(_ ticket: String) -> Data? {
        var text = ticket.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text.append("=") }
        guard let data = Data(base64Encoded: text), data.count == 16 else { return nil }
        return data
    }
}
