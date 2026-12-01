//
//  HerdrCoreChannel.swift
//  rootshell
//
//  One `hc connect` connection over a byte pipe: the plain-mode `hello`,
//  then framed JSON-RPC on channel 0 and credited byte streams on the
//  channels the core hands out (attach streams, the event subscription).
//  Stream bytes go straight to their handlers from the reader, off the main
//  actor.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

nonisolated enum HerdrCoreError: Error, LocalizedError {
    case closed
    case timedOut(method: String)
    case remote(kind: String?, message: String, hint: String?)
    case malformed(String)
    /// No herdr-core binary on the host.
    case missing
    /// The host answered with something other than hc's protocol.
    case notHerdrCore(String)
    /// A file over herdr-core's `terminal.put` limit.
    case tooLarge(limit: Int)

    var errorDescription: String? {
        switch self {
        case .closed: return "The herdr-core connection is closed"
        case .timedOut(let method): return "herdr-core did not answer \(method) in time"
        case .remote(_, let message, let hint):
            if let hint, !hint.isEmpty { return "\(message) (\(hint))" }
            return message
        case .malformed(let what): return "Unexpected herdr-core message: \(what)"
        case .missing: return "herdr-core is not installed on this host"
        case .notHerdrCore(let output): return "herdr-core did not start: \(output)"
        case .tooLarge(let limit):
            let size = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)
            return "herdr-core accepts files up to \(size)"
        }
    }

    var kind: String? {
        if case .remote(let kind, _, _) = self { return kind }
        return nil
    }

    /// Retrying cannot help: an update or install is needed.
    var needsUpdate: Bool {
        switch kind {
        case HerdrCore.ErrorKind.unsupportedGeneration.rawValue,
             HerdrCore.ErrorKind.needsUpdate.rawValue,
             HerdrCore.ErrorKind.incompatible.rawValue:
            return true
        default:
            return false
        }
    }
}

/// Receives one channel's frames on the reader's executor.
nonisolated final class HerdrCoreStreamHandler: @unchecked Sendable {
    let onData: @Sendable (Data) -> Void
    let onClose: @Sendable (Data) -> Void
    let onResize: @Sendable (Int, Int) -> Void

    init(
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable (Data) -> Void,
        onResize: @escaping @Sendable (Int, Int) -> Void = { _, _ in }
    ) {
        self.onData = onData
        self.onClose = onClose
        self.onResize = onResize
    }
}

actor HerdrCoreChannel {

    private nonisolated static let logger = Logger(subsystem: "com.kk2.rootshell", category: "HerdrCoreChannel")

    private static let helloID = 1
    private static let helloTimeout: Duration = .seconds(20)
    static let defaultTimeout: Duration = .seconds(15)
    /// Frames for a channel nobody has claimed yet: the attach reply arrives
    /// before the caller can register, and the core may already be painting.
    private static let maxUnclaimedBytes = 4 * 1024 * 1024
    private static let creditBatch = 64 * 1024

    private let pipe: AsyncBytePipe
    private let onClosed: @Sendable (Error?) -> Void

    private var nextRequestID = 2
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var handlers: [UInt32: HerdrCoreStreamHandler] = [:]
    private var unclaimed: [UInt32: [HerdrCoreWire.Frame]] = [:]
    private var unclaimedBytes: [UInt32: Int] = [:]
    /// Channels this side closed; their late frames are dropped.
    private var retired: Set<UInt32> = []
    private var owedCredit: [UInt32: Int] = [:]
    /// Attaches that timed out: a late success still opened a viewer, which
    /// must be closed.
    private var abandonedAttaches: Set<Int> = []
    private var readerTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?

    private let writes: OSAllocatedUnfairLock<AsyncStream<Data>.Continuation?>
    private var writeStream: AsyncStream<Data>?
    private var isOpen: Bool { writes.withLock { $0 != nil } }

    private(set) var hello: HerdrCore.HelloResult?

    init(pipe: AsyncBytePipe, onClosed: @escaping @Sendable (Error?) -> Void) {
        self.pipe = pipe
        self.onClosed = onClosed
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        writeStream = stream
        writes = OSAllocatedUnfairLock(initialState: continuation)
    }

    // MARK: - Lifecycle

    /// Plain-mode `hello` asking for framed mode, skipping any login banner
    /// printed ahead of the reply.
    func open() async throws -> HerdrCore.HelloResult {
        let request = HerdrCore.Request(
            id: Self.helloID, method: "hello",
            params: HerdrCore.HelloParams(generation: HerdrCore.generation, framed: true)
        )
        var line = try HerdrCore.encoder.encode(request)
        line.append(0x0A)
        try await pipe.write(line)

        let deadline = ContinuousClock.now.advanced(by: Self.helloTimeout)
        // Transport reads need not honor cancellation; closing the pipe
        // always ends a read that would otherwise wait forever.
        let watchdog = Task { [pipe] in
            try await Task.sleep(until: deadline)
            await pipe.close()
        }
        defer { watchdog.cancel() }
        var reader = HerdrCoreWire.LineReader()
        var banner: String?
        while true {
            while let candidate = try reader.nextLine() {
                switch HerdrCoreWire.classifyHandshakeLine(candidate, helloID: Self.helloID) {
                case .missing:
                    throw HerdrCoreError.missing
                case .banner(let text):
                    if !text.isEmpty { banner = text }
                case .reply:
                    let hello = try Self.decodeHello(candidate)
                    guard hello.framed else {
                        throw HerdrCoreError.remote(kind: HerdrCore.ErrorKind.needsFramed.rawValue,
                                                   message: "herdr-core refused framed mode", hint: nil)
                    }
                    self.hello = hello
                    guard isOpen else { throw HerdrCoreError.closed }
                    var decoder = HerdrCoreWire.FrameDecoder()
                    decoder.append(reader.remainder())
                    startWriter()
                    startReader(decoder: decoder)
                    return hello
                }
            }
            let chunk: Data?
            do {
                chunk = try await pipe.read(maxBytes: 64 * 1024)
            } catch {
                if ContinuousClock.now >= deadline { throw HerdrCoreError.timedOut(method: "hello") }
                throw error
            }
            guard let chunk else {
                if ContinuousClock.now >= deadline { throw HerdrCoreError.timedOut(method: "hello") }
                throw banner.map(HerdrCoreError.notHerdrCore) ?? HerdrCoreError.closed
            }
            reader.append(chunk)
        }
    }

    private static func decodeHello(_ line: Data) throws -> HerdrCore.HelloResult {
        let head = try? HerdrCore.decoder.decode(HerdrCore.MessageHead.self, from: line)
        if let error = head?.error {
            throw HerdrCoreError.remote(kind: error.data?.kind, message: error.message, hint: error.data?.hint)
        }
        do {
            return try HerdrCore.decoder.decode(HerdrCore.Response<HerdrCore.HelloResult>.self, from: line).result
        } catch {
            throw HerdrCoreError.malformed("hello: \(error)")
        }
    }

    /// Ends the connection. The core sees EOF and drops every attach and
    /// subscription on it; its terminals keep running.
    func close() async {
        await shutdown(error: nil, notifyOwner: false)
    }

    private func shutdown(error: Error?, notifyOwner: Bool) async {
        let wasOpen = isOpen
        writes.withLock { continuation in
            continuation?.finish()
            continuation = nil
        }
        writeStream = nil
        failPending(error ?? HerdrCoreError.closed)
        let streams = handlers
        handlers.removeAll()
        unclaimed.removeAll()
        readerTask?.cancel()
        writerTask?.cancel()
        if wasOpen {
            // Streams still open locally learn the connection is gone.
            for (_, handler) in streams { handler.onClose(Data()) }
            if notifyOwner { onClosed(error) }
        }
        await pipe.close()
    }

    private func failPending(_ error: Error) {
        let waiting = pending
        pending.removeAll()
        for (_, continuation) in waiting { continuation.resume(throwing: error) }
    }

    // MARK: - Requests

    /// Sends a request on channel 0 and returns the raw reply.
    @discardableResult
    func request<P: Encodable>(
        _ method: String,
        _ params: P,
        timeout: Duration = HerdrCoreChannel.defaultTimeout
    ) async throws -> Data {
        guard isOpen else { throw HerdrCoreError.closed }
        let id = nextRequestID
        nextRequestID += 1
        let json = try HerdrCore.encoder.encode(HerdrCore.Request(id: id, method: method, params: params))
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            send(HerdrCoreWire.rpc(json))
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.timeOut(id: id, method: method)
            }
        }
        let head = try? HerdrCore.decoder.decode(HerdrCore.MessageHead.self, from: reply)
        if let error = head?.error {
            throw HerdrCoreError.remote(kind: error.data?.kind, message: error.message, hint: error.data?.hint)
        }
        return reply
    }

    func request<P: Encodable, R: Decodable>(
        _ method: String,
        _ params: P,
        as: R.Type,
        timeout: Duration = HerdrCoreChannel.defaultTimeout
    ) async throws -> R {
        let reply = try await request(method, params, timeout: timeout)
        do {
            return try HerdrCore.decoder.decode(HerdrCore.Response<R>.self, from: reply).result
        } catch {
            throw HerdrCoreError.malformed("\(method) result: \(error)")
        }
    }

    private func timeOut(id: Int, method: String) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        if method == "terminal.attach" { abandonedAttaches.insert(id) }
        continuation.resume(throwing: HerdrCoreError.timedOut(method: method))
    }

    // MARK: - Streams

    /// Claims `channel`, replaying anything that arrived before the claim.
    func register(channel: UInt32, handler: HerdrCoreStreamHandler) {
        guard isOpen else {
            handler.onClose(Data())
            return
        }
        retired.remove(channel)
        handlers[channel] = handler
        let early = unclaimed.removeValue(forKey: channel) ?? []
        unclaimedBytes.removeValue(forKey: channel)
        for frame in early { deliver(frame, to: handler) }
        flushCredit()
    }

    /// Stops delivering `channel` and tells the core the viewer left.
    /// Also for an attach abandoned before its first frame arrived.
    func detach(channel: UInt32) {
        guard isOpen, !retired.contains(channel) else { return }
        handlers.removeValue(forKey: channel)
        unclaimed.removeValue(forKey: channel)
        unclaimedBytes.removeValue(forKey: channel)
        owedCredit.removeValue(forKey: channel)
        retired.insert(channel)
        send(HerdrCoreWire.close(channel: channel))
    }

    /// FIFO with every other write; callable from any executor.
    nonisolated func send(_ frame: Data) {
        writes.withLock { $0 }?.yield(frame)
    }

    private func startWriter() {
        guard let stream = writeStream else { return }
        writeStream = nil
        writerTask = Task.detached(priority: .userInitiated) { [weak self, pipe] in
            do {
                for await frame in stream {
                    try await pipe.write(frame)
                }
            } catch {
                await self?.shutdown(error: error, notifyOwner: true)
            }
        }
    }

    // MARK: - Reader

    private func startReader(decoder: HerdrCoreWire.FrameDecoder) {
        readerTask = Task { [weak self, pipe] in
            var decoder = decoder
            var failure: Error?
            do {
                while !Task.isCancelled {
                    while let frame = try decoder.next() {
                        await self?.dispatch(frame)
                    }
                    await self?.flushCredit()
                    guard let chunk = try await pipe.read(maxBytes: 256 * 1024) else { break }
                    decoder.append(chunk)
                }
            } catch {
                failure = error
            }
            await self?.shutdown(error: failure, notifyOwner: true)
        }
    }

    private func dispatch(_ frame: HerdrCoreWire.Frame) {
        if frame.channel == HerdrCoreWire.rpcChannel {
            guard frame.knownKind == .data else { return }
            dispatchRPC(frame.payload)
            return
        }
        if let handler = handlers[frame.channel] {
            deliver(frame, to: handler)
            if frame.knownKind == .close { handlers.removeValue(forKey: frame.channel) }
            return
        }
        guard !retired.contains(frame.channel) else {
            if frame.knownKind == .close { retired.remove(frame.channel) }
            return
        }
        let total = (unclaimedBytes[frame.channel] ?? 0) + frame.payload.count
        guard total <= Self.maxUnclaimedBytes else {
            Self.logger.warning("herdr-core channel \(frame.channel) unclaimed past \(Self.maxUnclaimedBytes) bytes; dropping")
            return
        }
        unclaimedBytes[frame.channel] = total
        unclaimed[frame.channel, default: []].append(frame)
    }

    private func deliver(_ frame: HerdrCoreWire.Frame, to handler: HerdrCoreStreamHandler) {
        switch frame.knownKind {
        case .data:
            handler.onData(frame.payload)
            owedCredit[frame.channel, default: 0] += frame.payload.count
            if owedCredit[frame.channel, default: 0] >= Self.creditBatch { flushCredit() }
        case .close:
            owedCredit.removeValue(forKey: frame.channel)
            handler.onClose(frame.payload)
        case .resize:
            if let grid = HerdrCoreWire.resizeGrid(frame.payload) { handler.onResize(grid.cols, grid.rows) }
        default:
            break
        }
    }

    /// Credit is returned once bytes reach their sink, batched per read.
    private func flushCredit() {
        guard !owedCredit.isEmpty else { return }
        for (channel, bytes) in owedCredit where bytes > 0 {
            send(HerdrCoreWire.credit(channel: channel, bytes: bytes))
        }
        owedCredit.removeAll()
    }

    private struct LateAttach: Decodable {
        let channel: UInt32
    }

    private func dispatchRPC(_ json: Data) {
        guard let head = try? HerdrCore.decoder.decode(HerdrCore.MessageHead.self, from: json) else {
            Self.logger.warning("herdr-core: undecodable channel-0 message")
            return
        }
        guard let id = head.id else { return }
        if let continuation = pending.removeValue(forKey: id) {
            continuation.resume(returning: json)
        } else if abandonedAttaches.remove(id) != nil,
                  let late = try? HerdrCore.decoder.decode(HerdrCore.Response<LateAttach>.self, from: json) {
            detach(channel: late.result.channel)
        }
    }
}
