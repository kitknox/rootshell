//
//  RexControlChannel.swift
//  rootshell
//
//  One control connection to a Rex server: the hello and welcome, requests
//  matched to their responses by id, and the server's events in order.
//  `send` is synchronous, so requests reach the wire in the order they are
//  made; that is what keeps typed keys in order.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

/// A method's result with the event sequence number it already includes.
nonisolated struct RexReply<Value: Sendable>: Sendable {
    let value: Value
    /// Events with a `seq` at or below this are already in `value`.
    let seq: Int
}

/// The answer to one request, awaited after it was sent.
nonisolated final class RexPendingResponse: @unchecked Sendable {
    private struct State {
        var result: Result<RexReply<Data>, Error>?
        var waiter: CheckedContinuation<RexReply<Data>, Error>?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let method: String

    init(method: String) {
        self.method = method
    }

    func fulfill(_ result: Result<RexReply<Data>, Error>) {
        let waiter = state.withLock { state -> CheckedContinuation<RexReply<Data>, Error>? in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }

    func value() async throws -> RexReply<Data> {
        try await withCheckedThrowingContinuation { continuation in
            let ready = state.withLock { state -> Result<RexReply<Data>, Error>? in
                if let result = state.result { return result }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func decoded<T: Decodable & Sendable>(_ type: T.Type) async throws -> RexReply<T> {
        let reply = try await value()
        do {
            return RexReply(value: try Rex.decoder.decode(type, from: reply.value), seq: reply.seq)
        } catch {
            throw RexError.malformed("\(method): \(error)")
        }
    }
}

nonisolated struct RexEmptyPayload: Codable, Sendable {}

/// Only client.key's key enum matters. Other methods may have unrelated
/// schema shapes, including enums whose members are not strings.
private nonisolated struct RexWheelCatalog: Decodable, Sendable {
    private struct Method: Decodable, Sendable {
        private enum Field: String, CodingKey { case name, inputSchema, properties, key, `enum` }
        let wheelKeys: Set<String>?

        init(from decoder: Decoder) throws {
            let method = try decoder.container(keyedBy: Field.self)
            guard try method.decode(String.self, forKey: .name) == "client.key" else {
                wheelKeys = nil
                return
            }
            var schema = try method.nestedContainer(keyedBy: Field.self, forKey: .inputSchema)
            // input_schema.properties.key.properties.key.enum
            for _ in 0..<2 {
                let properties = try schema.nestedContainer(keyedBy: Field.self, forKey: .properties)
                schema = try properties.nestedContainer(keyedBy: Field.self, forKey: .key)
            }
            wheelKeys = try RexKeymap.wheelKeys.intersection(schema.decode([String].self, forKey: .enum))
        }
    }

    private let methods: [Method]
    var wheelKeys: Set<String> { methods.first { $0.wheelKeys != nil }?.wheelKeys ?? [] }
}

nonisolated final class RexControlChannel: @unchecked Sendable {
    private struct State {
        var nextID = 1
        var pending: [String: RexPendingResponse] = [:]
        var closed = false
    }

    private let socket: any RexSocket
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let eventContinuation: AsyncStream<(seq: Int, event: RexEvent)>.Continuation
    /// The server's events in order; ends when the connection does.
    let events: AsyncStream<(seq: Int, event: RexEvent)>
    let welcome: RexWelcome
    /// Chosen anew on every connection, including a resumed client.
    var revision: Int { welcome.apiRevision ?? 0 }

    /// A keymap can contain physical names unknown to client.key. Discover
    /// support once on this connection, even when resuming the same client.
    @MainActor private(set) var supportedWheelKeys: Set<String>?

    @MainActor func discoverWheelKeys() async {
        guard supportedWheelKeys == nil else { return }
        // While discovery is pending or if it fails, keep normal scrolling.
        supportedWheelKeys = []
        if let reply = try? await request("help.all", RexEmptyPayload(), as: RexWheelCatalog.self) {
            supportedWheelKeys = reply.value.wheelKeys
        }
    }

    private var reader: Task<Void, Never>?
    private var pinger: RexPinger?
    private let onClose: @Sendable (Error) -> Void

    private init(
        socket: any RexSocket,
        welcome: RexWelcome,
        onClose: @escaping @Sendable (Error) -> Void
    ) {
        self.socket = socket
        self.welcome = welcome
        self.onClose = onClose
        (events, eventContinuation) = AsyncStream<(seq: Int, event: RexEvent)>.makeStream()
    }

    /// Sends the hello on a fresh socket and waits for the welcome. A peer
    /// that then leaves a ping unanswered for `silenceLimit` is gone; nil
    /// leaves that to whoever watches the transport.
    static func open(
        socket: any RexSocket,
        hello: RexHello,
        timeout: TimeInterval? = 30,
        pingInterval: TimeInterval = 25,
        silenceLimit: TimeInterval? = 60,
        onClose: @escaping @Sendable (Error) -> Void
    ) async throws -> RexControlChannel {
        let welcome: RexWelcome
        do {
            socket.send(text: try hello.encoded())
            guard case .text(let data) = try await socket.receiveReply(within: timeout),
                  case .welcome(let value) = try RexInbound.parse(data) else {
                throw RexError.malformed("the first message was not a welcome")
            }
            guard value.protocol == Rex.controlSubprotocol else {
                throw RexError.malformed("unexpected protocol \(value.protocol)")
            }
            guard let revision = value.apiRevision,
                  revision >= hello.apiMinRevision, revision <= hello.apiRevision else {
                throw RexError.incompatible("The server selected an unsupported API revision")
            }
            welcome = value
        } catch {
            // Nobody holds the socket yet: a failed open closes it here.
            socket.abort()
            if case RexWebSocketError.closed(let code, let reason) = error, code == 1008 {
                throw RexError.incompatible(reason.isEmpty ? "This server speaks a different API revision" : reason)
            }
            throw error
        }
        let channel = RexControlChannel(socket: socket, welcome: welcome, onClose: onClose)
        channel.start(pingInterval: pingInterval, silenceLimit: silenceLimit)
        return channel
    }

    private func start(pingInterval: TimeInterval, silenceLimit: TimeInterval?) {
        // Before the reader, which stops it as soon as the connection ends.
        pinger = RexPinger(socket: socket, every: pingInterval, limit: silenceLimit) { [weak self, socket] in
            socket.abort()
            self?.finish(RexWebSocketError.closed(code: 1006, reason: "keepalive timeout"))
        }
        reader = Task.detached { [weak self, socket] in
            var failure: Error = RexError.closed
            do {
                while true {
                    guard case .text(let data) = try await socket.receive() else { continue }
                    guard let self else { return }
                    do {
                        self.handle(try RexInbound.parse(data))
                    } catch {
                        // Nobody reads any more. A socket whose read failed
                        // closes by itself, after any close frame.
                        socket.abort()
                        throw error
                    }
                }
            } catch {
                failure = error
            }
            self?.finish(failure)
        }
    }

    // MARK: - Signs of life

    /// When the ping now waiting for its answer was sent. The server's
    /// socket answers it, so unlike a request it never waits for a person
    /// or a slow method.
    var waitingSince: ContinuousClock.Instant? { pinger?.waitingSince }
    /// When the connection last brought anything.
    var lastHeard: ContinuousClock.Instant? { socket.quietSince }
    /// What the last answered ping took, in seconds.
    var roundTrip: TimeInterval? { pinger?.roundTrip }
    /// Asks for a sign of life now.
    func probe() { pinger?.ask() }

    private func handle(_ inbound: RexInbound) {
        switch inbound {
        case .response(let id, let seq, let result):
            let pending = state.withLock { $0.pending.removeValue(forKey: id) }
            switch result {
            case .success(let data): pending?.fulfill(.success(RexReply(value: data, seq: seq)))
            case .failure(let error): pending?.fulfill(.failure(error))
            }
        case .event(let seq, let event):
            eventContinuation.yield((seq, event))
        case .welcome, .unknown:
            break
        }
    }

    private func finish(_ error: Error) {
        let pending = state.withLock { state -> [RexPendingResponse]? in
            guard !state.closed else { return nil }
            state.closed = true
            defer { state.pending.removeAll() }
            return Array(state.pending.values)
        }
        guard let pending else { return }
        pinger?.stop()
        for response in pending { response.fulfill(.failure(RexError.closed)) }
        eventContinuation.finish()
        onClose(error)
    }

    // MARK: - Requests

    /// Queues a request and returns at once; the wire order is the call order.
    func send(_ method: String, payload: Data?) -> RexPendingResponse {
        if let response = sendIfOpen(method, payload: payload) { return response }
        let response = RexPendingResponse(method: method)
        response.fulfill(.failure(RexError.closed))
        return response
    }

    /// As `send`, but nil once the connection has ended: nothing went out.
    func sendIfOpen(_ method: String, payload: Data?) -> RexPendingResponse? {
        let response = RexPendingResponse(method: method)
        let id = state.withLock { state -> String? in
            guard !state.closed else { return nil }
            let id = String(state.nextID)
            state.nextID += 1
            state.pending[id] = response
            return id
        }
        guard let id else { return nil }
        let message = RexRequest.encode(id: id, method: method, payload: payload)
        guard message.count <= welcome.limits.maxMessageBytes else {
            _ = state.withLock { $0.pending.removeValue(forKey: id) }
            response.fulfill(.failure(RexRemoteError(code: "too_large", message: "The request is too large to send", status: 413)))
            return response
        }
        socket.send(text: message)
        pinger?.askIfDue()
        return response
    }

    func send<Payload: Encodable>(_ method: String, _ payload: Payload) -> RexPendingResponse {
        do {
            return send(method, payload: try Rex.encoder.encode(payload))
        } catch {
            let response = RexPendingResponse(method: method)
            response.fulfill(.failure(error))
            return response
        }
    }

    func sendIfOpen<Payload: Encodable>(_ method: String, _ payload: Payload) -> RexPendingResponse? {
        do {
            return sendIfOpen(method, payload: try Rex.encoder.encode(payload))
        } catch {
            let response = RexPendingResponse(method: method)
            response.fulfill(.failure(error))
            return response
        }
    }

    func request<Payload: Encodable, Value: Decodable & Sendable>(
        _ method: String,
        _ payload: Payload,
        as type: Value.Type,
        timeout: Duration = .seconds(30)
    ) async throws -> RexReply<Value> {
        try await reply(to: send(method, payload), as: type, timeout: timeout)
    }

    /// Bound the wait even when the caller needs to send synchronously to
    /// preserve wire order before starting its task.
    func reply<Value: Decodable & Sendable>(
        to response: RexPendingResponse, as type: Value.Type, timeout: Duration = .seconds(30)
    ) async throws -> RexReply<Value> {
        let limit = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            // Whichever of timeout, reply or close takes the entry owns it.
            let expired = state.withLock { state -> Bool in
                guard let id = state.pending.first(where: { $0.value === response })?.key else { return false }
                state.pending.removeValue(forKey: id)
                return true
            }
            if expired { response.fulfill(.failure(RexError.timedOut(method: response.method))) }
        }
        defer { limit.cancel() }
        return try await response.decoded(type)
    }

    /// Closes with a close frame: the server ends this client at once.
    func close() {
        socket.close()
        finish(RexError.closed)
        reader?.cancel()
    }

    /// Drops the link without a close frame so the client can be resumed.
    func abort() {
        socket.abort()
        finish(RexError.closed)
        reader?.cancel()
    }
}
