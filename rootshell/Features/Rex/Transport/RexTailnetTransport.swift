//
//  RexTailnetTransport.swift
//  rootshell
//
//  Reaching a Rex server at its HTTPS address on a tailnet, which is what
//  the server's pairing QR code holds. The server knows the device by its
//  tailnet identity, so there is nothing to exchange: being on the tailnet
//  is the pairing. The system opens each WebSocket (TLS and all), through
//  the in-app tailnet engine when that is what carries the host.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if !CHINA_BUILD

import Foundation
import Network
import os

nonisolated struct RexTailnetTransport: RexTransport {
    /// `https://host[:port]`, nothing more.
    let base: URL
    let isRemote = true

    func openSocket(path: String, subprotocol: String) async throws -> any RexSocket {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else {
            throw RexError.malformed("tailnet address")
        }
        components.scheme = "wss"
        components.path = path
        guard let url = components.url else { throw RexError.malformed("tailnet address") }

        // The in-app engine has no network interface: what it carries goes
        // through its local proxy. Anything else is the system's to route.
        var proxy: ProxyConfiguration?
        if await TailnetDialer.route(host) != nil {
            let info = try await TailnetGo.startProxy()
            guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: info.port)) else {
                throw RexError.malformed("tailnet proxy")
            }
            let configuration = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: port))
            configuration.applyCredential(username: info.user, password: info.pass)
            proxy = configuration
        }
        return try await RexURLSessionSocket.connect(url: url, subprotocol: subprotocol, proxy: proxy)
    }
}

/// A WebSocket the system carries.
nonisolated final class RexURLSessionSocket: RexSocket, @unchecked Sendable {
    private enum Outbound {
        /// `written` hears whether the message left.
        case message(URLSessionWebSocketTask.Message, written: CheckedContinuation<Bool, Never>? = nil)
        case ping
    }

    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let outbound: AsyncStream<Outbound>.Continuation
    private let lastInbound = OSAllocatedUnfairLock(initialState: ProcessInfo.processInfo.systemUptime)

    /// A block's first message is its whole screen and scrollback.
    private static let maxMessageBytes = 64 << 20

    static func connect(url: URL, subprotocol: String, proxy: ProxyConfiguration?) async throws -> RexURLSessionSocket {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        if let proxy { configuration.proxyConfigurations = [proxy] }
        let opening = Opening()
        let session = URLSession(configuration: configuration, delegate: opening, delegateQueue: nil)
        let task = session.webSocketTask(with: url, protocols: [subprotocol])
        task.maximumMessageSize = maxMessageBytes
        do {
            try await withTaskCancellationHandler {
                try await opening.wait(starting: task)
            } onCancel: {
                task.cancel()
            }
        } catch {
            session.invalidateAndCancel()
            throw error
        }
        return RexURLSessionSocket(session: session, task: task)
    }

    private init(session: URLSession, task: URLSessionWebSocketTask) {
        self.session = session
        self.task = task
        let (stream, continuation) = AsyncStream<Outbound>.makeStream()
        outbound = continuation
        let lastInbound = self.lastInbound
        let socket = task
        // One writer, so messages leave in the order they were given. After
        // a failed send the rest are dropped, but their waiters still hear.
        Task {
            var failed = false
            for await item in stream {
                switch item {
                case .message(let message, let written):
                    if !failed {
                        do { try await socket.send(message) } catch { failed = true }
                    }
                    written?.resume(returning: !failed)
                case .ping:
                    guard !failed else { continue }
                    socket.sendPing { error in
                        if error == nil { lastInbound.withLock { $0 = ProcessInfo.processInfo.systemUptime } }
                    }
                }
            }
        }
    }

    func send(text: Data) {
        outbound.yield(.message(.string(String(decoding: text, as: UTF8.self))))
    }

    func send(binary: Data) {
        outbound.yield(.message(.data(binary)))
    }

    func sendWritten(binary: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            if case .terminated = outbound.yield(.message(.data(binary), written: continuation)) {
                continuation.resume(returning: false)
            }
        }
    }

    func sendPing() {
        outbound.yield(.ping)
    }

    func close(code: UInt16) {
        outbound.finish()
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: Int(code)) ?? .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }

    func abort() {
        outbound.finish()
        task.cancel()
        session.invalidateAndCancel()
    }

    func receive() async throws -> RexWebSocketMessage {
        do {
            let message = try await task.receive()
            lastInbound.withLock { $0 = ProcessInfo.processInfo.systemUptime }
            switch message {
            case .string(let text): return .text(Data(text.utf8))
            case .data(let data): return .binary(data)
            @unknown default: return .binary(Data())
            }
        } catch {
            // The server's reason for closing, when it gave one; otherwise
            // the connection was lost.
            let code = task.closeCode.rawValue
            let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            throw RexWebSocketError.closed(code: code > 0 ? UInt16(clamping: code) : 1006, reason: reason)
        }
    }

    var secondsSinceInbound: TimeInterval {
        ProcessInfo.processInfo.systemUptime - lastInbound.withLock { $0 }
    }

    /// Waits for the handshake: the task opening, or failing with what the
    /// server answered.
    private final class Opening: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        private let continuation = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)

        func wait(starting task: URLSessionWebSocketTask) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.continuation.withLock { $0 = continuation }
                task.resume()
            }
        }

        private func finish(_ result: Result<Void, Error>) {
            continuation.withLock { continuation in
                let waiting = continuation
                continuation = nil
                return waiting
            }?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            webSocketTask: URLSessionWebSocketTask,
            didOpenWithProtocol protocol: String?
        ) {
            finish(.success(()))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
                finish(.failure(RexError.refused(status: status, message: String(
                    localized: "The server refused this device (\(status)). Its owner decides which tailnet devices may connect.",
                    comment: "Rex tailnet connection refused"))))
            } else {
                finish(.failure(error ?? RexError.closed))
            }
        }
    }
}

#endif
