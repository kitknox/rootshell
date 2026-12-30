//
//  RexWebSocket.swift
//  rootshell
//
//  A WebSocket client over any byte pipe (a unix socket, an SSH channel, a
//  TLS stream, a tunnel connection). No extensions are offered, so frames are
//  never compressed. Sends are queued and written in call order by one
//  writer; `receive` is for a single reader.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import CryptoKit
import Foundation
import os

nonisolated enum RexWebSocketError: Error, Equatable, LocalizedError {
    /// The answer to the upgrade is not one of a server this can talk to.
    case handshake(String)
    /// The peer closed, or the pipe ended without a close frame (1006).
    case closed(code: UInt16, reason: String)
    case protocolViolation(String)
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .closed: String(localized: "The connection to the server was interrupted.")
        case .handshake(let what), .protocolViolation(let what): "Unexpected server message: \(what)"
        case .tooLarge: "Unexpected server message: too large"
        }
    }
}

nonisolated enum RexWebSocketMessage: Equatable, Sendable {
    case text(Data)
    case binary(Data)
}

/// One WebSocket to the server, whatever carries it.
nonisolated protocol RexSocket: AnyObject, Sendable {
    func send(text: Data)
    func send(binary: Data)
    /// Waits until the message is written; false once nothing can be sent.
    func sendWritten(binary: Data) async -> Bool
    /// Sends a ping and calls back once its answer is read, which is after
    /// `receive` has returned every message the server sent before it.
    /// Never called if the connection ends first.
    func ping(answered: @escaping @Sendable () -> Void)
    /// Sends a close frame once; 1000 tells the server the client is done.
    func close(code: UInt16)
    /// Drops the connection without a close frame, as a lost link would.
    func abort()
    /// The next whole message. For a single reader.
    func receive() async throws -> RexWebSocketMessage
    /// When the last bytes came, or the reader began to wait if that is
    /// later. Nil while nobody reads: what has arrived is then not known.
    var quietSince: ContinuousClock.Instant? { get }
}

nonisolated extension RexSocket {
    func close() { close(code: 1000) }

    /// The answer to a socket's opening message. A blocked read ends only
    /// when its socket does, so that is dropped once the caller is cancelled
    /// or `limit` seconds have passed.
    func receiveReply(within limit: TimeInterval?) async throws -> RexWebSocketMessage {
        let timer = limit.map { seconds in
            Task.detached {
                try await Task.sleep(for: .seconds(seconds))
                self.abort()
            }
        }
        defer { timer?.cancel() }
        return try await withTaskCancellationHandler {
            try await receive()
        } onCancel: {
            abort()
        }
    }
}

nonisolated final class RexWebSocket: RexSocket, @unchecked Sendable {
    private enum Opcode: UInt8 {
        case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
    }

    private let pipe: AsyncBytePipe
    private let maxMessageBytes: Int
    /// Pongs that came between the parts of a message, called back once that
    /// message has been taken. Reader only.
    private var answeredWithin: [@Sendable () -> Void] = []
    /// Bytes read from the pipe; those before `consumed` are used up. Reader only.
    private var buffer: Data
    private var consumed = 0
    /// A frame, and who waits for it to reach the pipe.
    private struct Outbound: Sendable {
        let frame: Data
        var written: CheckedContinuation<Bool, Never>?
    }

    private let outbound: AsyncStream<Outbound>.Continuation
    private let writer: Task<Void, Never>
    private let closeSent = OSAllocatedUnfairLock(initialState: false)
    /// Pings waiting for their answer, by the number they carry.
    private let pings = OSAllocatedUnfairLock<(next: UInt64, waiting: [Data: @Sendable () -> Void])>(initialState: (0, [:]))
    private let quiet = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    /// How long a dead link may hold back the close frame.
    private static let closeTimeout: Duration = .seconds(5)

    private init(pipe: AsyncBytePipe, leftover: Data, maxMessageBytes: Int) {
        self.pipe = pipe
        self.buffer = leftover
        self.maxMessageBytes = maxMessageBytes
        let (stream, continuation) = AsyncStream<Outbound>.makeStream()
        outbound = continuation
        writer = Task.detached {
            // After a failed write the rest are dropped, but their waiters
            // still hear about it. The pipe closes so the reader fails too:
            // a socket that can no longer send must not look open.
            var failed = false
            for await item in stream {
                if !failed {
                    do {
                        try await pipe.write(item.frame)
                    } catch {
                        failed = true
                        await pipe.close()
                    }
                }
                item.written?.resume(returning: !failed)
            }
        }
    }

    /// Opens a WebSocket on `pipe`, which must be a fresh connection to the
    /// server's HTTP endpoint.
    static func connect(
        pipe: AsyncBytePipe,
        host: String,
        path: String,
        subprotocol: String,
        maxMessageBytes: Int = 16 * 1024 * 1024
    ) async throws -> RexWebSocket {
        // A peer that stalls mid-upgrade must not hold a cancelled caller:
        // closing the pipe ends the read it waits in.
        try await withTaskCancellationHandler {
            try await upgrade(pipe: pipe, host: host, path: path, subprotocol: subprotocol, maxMessageBytes: maxMessageBytes)
        } onCancel: {
            Task { await pipe.close() }
        }
    }

    private static func upgrade(
        pipe: AsyncBytePipe,
        host: String,
        path: String,
        subprotocol: String,
        maxMessageBytes: Int
    ) async throws -> RexWebSocket {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        for index in keyBytes.indices { keyBytes[index] = UInt8.random(in: 0...255) }
        let key = Data(keyBytes).base64EncodedString()
        let request = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: \(subprotocol)\r\n\r\n"
        try await pipe.write(Data(request.utf8))

        var received = Data()
        let terminator = Data("\r\n\r\n".utf8)
        var headEnd: Data.Index?
        while headEnd == nil {
            guard received.count <= 64 * 1024 else { throw RexWebSocketError.handshake("response headers are too long") }
            guard let chunk = try await pipe.read(maxBytes: 16 * 1024) else {
                throw RexWebSocketError.closed(code: 1006, reason: "")
            }
            received.append(chunk)
            headEnd = received.range(of: terminator)?.upperBound
        }
        guard let headEnd, let head = String(data: received[..<headEnd], encoding: .utf8) else {
            throw RexWebSocketError.handshake("unreadable response")
        }
        var leftover = Data(received[headEnd...])
        let lines = head.components(separatedBy: "\r\n")
        let statusParts = (lines.first ?? "").split(separator: " ", maxSplits: 2)
        let status = statusParts.count > 1 ? Int(statusParts[1]) ?? 0 : 0
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard status == 101 else {
            // A refusal carries `{"error": "..."}`; read what the server sent of it.
            let wanted = min(Int(headers["content-length"] ?? "") ?? 0, 16 * 1024)
            while leftover.count < wanted, let chunk = try? await pipe.read(maxBytes: wanted - leftover.count) {
                leftover.append(chunk)
            }
            let message = (try? JSONSerialization.boundedObject(with: leftover) as? [String: Any])?["error"] as? String
            await pipe.close()
            throw RexError.refused(status: status, message: message ?? "The server answered \(status)")
        }
        let expected = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        guard headers["sec-websocket-accept"] == expected else {
            throw RexWebSocketError.handshake("the server's accept key does not match")
        }
        guard headers["sec-websocket-protocol"] == subprotocol else {
            throw RexWebSocketError.handshake("the server does not speak \(subprotocol)")
        }
        return RexWebSocket(pipe: pipe, leftover: leftover, maxMessageBytes: maxMessageBytes)
    }

    // MARK: - Sending

    func send(text: Data) { enqueue(.text, text) }
    func send(binary: Data) { enqueue(.binary, binary) }

    func ping(answered: @escaping @Sendable () -> Void) {
        let payload = pings.withLock { state in
            state.next += 1
            let payload = Data(String(state.next).utf8)
            state.waiting[payload] = answered
            return payload
        }
        enqueue(.ping, payload)
    }

    /// Sends a close frame once and ends the writer after it.
    func close(code: UInt16) {
        let first = closeSent.withLock { sent in
            defer { sent = true }
            return !sent
        }
        guard first else { return }
        outbound.yield(Outbound(frame: Self.frame(.close, Data([UInt8(code >> 8), UInt8(code & 0xFF)]))))
        outbound.finish()
        Task { [pipe, writer] in
            let limit = Task {
                try await Task.sleep(for: Self.closeTimeout)
                await pipe.close()
            }
            await writer.value
            limit.cancel()
            await pipe.close()
        }
    }

    func abort() {
        closeSent.withLock { $0 = true }
        outbound.finish()
        Task { [pipe] in await pipe.close() }
    }

    var quietSince: ContinuousClock.Instant? { quiet.withLock { $0 } }

    private func enqueue(_ opcode: Opcode, _ payload: Data) {
        guard !closeSent.withLock({ $0 }) else { return }
        outbound.yield(Outbound(frame: Self.frame(opcode, payload)))
    }

    /// Sends a binary message and waits until it is written, so a large
    /// upload never queues more than one message. False once the socket
    /// can no longer send.
    func sendWritten(binary: Data) async -> Bool {
        guard !closeSent.withLock({ $0 }) else { return false }
        let frame = Self.frame(.binary, binary)
        return await withCheckedContinuation { continuation in
            if case .terminated = outbound.yield(Outbound(frame: frame, written: continuation)) {
                continuation.resume(returning: false)
            }
        }
    }

    private static func frame(_ opcode: Opcode, _ payload: Data) -> Data {
        var frame = Data(capacity: payload.count + 14)
        frame.append(0x80 | opcode.rawValue)
        let count = payload.count
        if count < 126 {
            frame.append(0x80 | UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(0x80 | 126)
            frame.append(UInt8(count >> 8))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(0x80 | 127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((UInt64(count) >> UInt64(shift)) & 0xFF)) }
        }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame.append(contentsOf: mask)
        let start = frame.count
        frame.append(payload)
        frame.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for index in 0..<count { base[start + index] ^= mask[index & 3] }
        }
        return frame
    }

    // MARK: - Receiving

    /// Pings and pongs are handled here.
    func receive() async throws -> RexWebSocketMessage {
        quiet.withLock { $0 = .now }
        defer { quiet.withLock { $0 = nil } }
        do {
            return try await receiveMessage()
        } catch {
            // A read that failed ends the socket, and nothing else would
            // close its pipe. A close frame already began an orderly close.
            switch error {
            case is CancellationError:
                break
            case RexWebSocketError.closed(let code, _) where code != 1006:
                break
            default:
                abort()
            }
            throw error
        }
    }

    private func receiveMessage() async throws -> RexWebSocketMessage {
        // Asking for the next message means the last one is dealt with.
        let answered = answeredWithin
        answeredWithin = []
        for answer in answered { answer() }

        var parts = Data()
        var kind: Opcode?
        while true {
            let (fin, opcode, payload) = try await readFrame()
            switch opcode {
            case .ping:
                enqueue(.pong, payload)
            case .pong:
                guard let answer = pings.withLock({ $0.waiting.removeValue(forKey: payload) }) else { break }
                if kind == nil { answer() } else { answeredWithin.append(answer) }
            case .close:
                let code = payload.count >= 2 ? UInt16(payload[payload.startIndex]) << 8 | UInt16(payload[payload.startIndex + 1]) : 1005
                let reason = payload.count > 2 ? String(decoding: payload.dropFirst(2), as: UTF8.self) : ""
                close(code: 1000)
                throw RexWebSocketError.closed(code: code, reason: reason)
            case .text, .binary:
                guard kind == nil else { throw RexWebSocketError.protocolViolation("a message started inside another") }
                kind = opcode
                parts = payload
            case .continuation:
                guard kind != nil else { throw RexWebSocketError.protocolViolation("a continuation with no message") }
                parts.append(payload)
            }
            guard parts.count <= maxMessageBytes else { throw RexWebSocketError.tooLarge }
            if fin, let kind, opcode == .text || opcode == .binary || opcode == .continuation {
                return kind == .text ? .text(parts) : .binary(parts)
            }
        }
    }

    private func readFrame() async throws -> (fin: Bool, opcode: Opcode, payload: Data) {
        try await fill(2)
        let first = byte(0)
        let second = byte(1)
        guard first & 0x70 == 0 else { throw RexWebSocketError.protocolViolation("reserved bits are set") }
        guard let opcode = Opcode(rawValue: first & 0x0F) else {
            throw RexWebSocketError.protocolViolation("unknown opcode \(first & 0x0F)")
        }
        guard second & 0x80 == 0 else { throw RexWebSocketError.protocolViolation("a server frame is masked") }
        guard first & 0x08 == 0 || (first & 0x80 != 0 && second <= 125) else {
            throw RexWebSocketError.protocolViolation("a control frame is split or too long")
        }
        var length = UInt64(second & 0x7F)
        var header = 2
        if length == 126 {
            try await fill(4)
            length = UInt64(byte(2)) << 8 | UInt64(byte(3))
            header = 4
        } else if length == 127 {
            try await fill(10)
            length = 0
            for offset in 2..<10 { length = length << 8 | UInt64(byte(offset)) }
            header = 10
        }
        guard length <= UInt64(maxMessageBytes) else { throw RexWebSocketError.tooLarge }
        let total = header + Int(length)
        try await fill(total)
        let start = buffer.startIndex + consumed
        let payload = Data(buffer[(start + header)..<(start + total)])
        consumed += total
        return (first & 0x80 != 0, opcode, payload)
    }

    private func byte(_ offset: Int) -> UInt8 { buffer[buffer.startIndex + consumed + offset] }

    private func fill(_ count: Int) async throws {
        while buffer.count - consumed < count {
            if consumed > 0 {
                buffer = Data(buffer.dropFirst(consumed))
                consumed = 0
            }
            let chunk: Data?
            do {
                chunk = try await pipe.read(maxBytes: 256 * 1024)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // However the pipe broke, it is a lost connection.
                throw RexWebSocketError.closed(code: 1006, reason: String(describing: error))
            }
            guard let chunk else { throw RexWebSocketError.closed(code: 1006, reason: "") }
            quiet.withLock { $0 = .now }
            buffer.append(chunk)
        }
    }
}

/// Asks the peer for a sign of life now and then, one ping at a time, and
/// tells how long an answer has been missing. Any bytes count as life: an
/// answer can be queued behind a large message on a slow link.
nonisolated final class RexPinger: @unchecked Sendable {
    private struct State {
        var sentAt: ContinuousClock.Instant?
        /// Starts with the handshake, which was an answer too.
        var answeredAt = ContinuousClock.now
        var roundTrip: TimeInterval?
        /// Silence counts from here on: the app was suspended before.
        var awakeSince = ContinuousClock.now
    }

    private let socket: any RexSocket
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var task: Task<Void, Never>?
    /// How often a pending answer is looked at.
    private static let lookInterval: TimeInterval = 5

    /// `onSilence` is called once, after `limit` seconds of nothing at all
    /// with a ping out. No limit leaves that to the caller.
    init(socket: any RexSocket, every interval: TimeInterval, limit: TimeInterval?, onSilence: @escaping @Sendable () -> Void = {}) {
        self.socket = socket
        task = Task.detached { [weak self] in
            while !Task.isCancelled {
                let nap = self?.waitingSince == nil ? interval : min(interval, Self.lookInterval)
                let start = ContinuousClock.now
                try? await Task.sleep(for: .seconds(nap))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                if start.duration(to: now) > .seconds(nap + 5) {
                    self.state.withLock { $0.awakeSince = now }
                }
                if let limit, let silence = self.silence(at: now), silence > limit {
                    onSilence()
                    return
                }
                self.ask()
            }
        }
    }

    deinit { task?.cancel() }

    func stop() { task?.cancel() }

    /// Sends a ping, unless one is still waiting for its answer.
    func ask() {
        let now = ContinuousClock.now
        guard state.withLock({ state in
            guard state.sentAt == nil else { return false }
            state.sentAt = now
            return true
        }) else { return }
        socket.ping { [weak self] in
            self?.state.withLock { state in
                let answered = ContinuousClock.now
                if state.awakeSince <= now { state.roundTrip = now.duration(to: answered) / .seconds(1) }
                state.sentAt = nil
                state.answeredAt = answered
            }
        }
    }

    /// As `ask`, for traffic that is itself a reason to wonder.
    func askIfDue() {
        if state.withLock({ $0.answeredAt.duration(to: .now) > .seconds(1) }) { ask() }
    }

    /// When the ping now waiting for its answer was sent.
    var waitingSince: ContinuousClock.Instant? { state.withLock { $0.sentAt } }
    var roundTrip: TimeInterval? { state.withLock { $0.roundTrip } }

    /// Seconds without a byte while an answer is due; nil if none is.
    func silence(at now: ContinuousClock.Instant) -> TimeInterval? {
        guard let quietSince = socket.quietSince else { return nil }
        return state.withLock { state in
            guard let sentAt = state.sentAt else { return nil }
            return max(sentAt, quietSince, state.awakeSince).duration(to: now) / .seconds(1)
        }
    }
}
