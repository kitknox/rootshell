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
    /// Frames for a channel nobody has claimed yet: the core paints right
    /// after the attach reply, before the caller can register, and events can
    /// beat the subscribe reply. The budget is per stream this side asked
    /// for, pooled: a reconnect reattaching every tab fits, and memory stays
    /// bounded by what we requested. A frame costs its header too, so empty
    /// frames count. A core's 256 KiB credit window keeps it inside; passing
    /// either limit closes the connection.
    private static let unclaimedBytesPerStream = 512 * 1024
    static let unclaimedFramesPerStream = 4096
    private static let creditBatch = 64 * 1024

    private let pipe: AsyncBytePipe
    private let onClosed: @Sendable (Error?) -> Void

    private var nextRequestID = 2
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    /// Pending ids whose reply names a new stream channel.
    private var streamRequests: Set<Int> = []
    private static let streamMethods: Set<String> = ["terminal.attach", "events.subscribe"]
    /// The channel each answered stream request claimed, until its caller
    /// picks it up.
    private var claims: [Int: UInt32] = [:]
    private var handlers: [UInt32: HerdrCoreStreamHandler] = [:]
    /// Channels claimed by a stream reply and not yet registered or detached.
    /// Frames for other unhandled channels are kept only while a stream
    /// request is in flight.
    private var awaiting: Set<UInt32> = []
    private var unclaimed: [UInt32: [HerdrCoreWire.Frame]] = [:]
    private var unclaimedBytes = 0
    private var unclaimedFrames = 0
    /// Channels this side closed; their late frames are dropped.
    private var retired: Set<UInt32> = []
    private var owedCredit: [UInt32: Int] = [:]
    /// Attaches that timed out: a late success still opened a viewer, which
    /// must be closed.
    private var abandonedAttaches: Set<Int> = []
    private var readerTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?

    private enum Write: Sendable {
        case frame(Data)
        /// Not a write: told once all before it are written.
        case barrier(@Sendable () -> Void)
    }

    private let writes: OSAllocatedUnfairLock<AsyncStream<Write>.Continuation?>
    private var writeStream: AsyncStream<Write>?
    private var isOpen: Bool { writes.withLock { $0 != nil } }

    private(set) var hello: HerdrCore.HelloResult?

    init(pipe: AsyncBytePipe, onClosed: @escaping @Sendable (Error?) -> Void) {
        self.pipe = pipe
        self.onClosed = onClosed
        let (stream, continuation) = AsyncStream.makeStream(of: Write.self)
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
        awaiting.removeAll()
        claims.removeAll()
        unclaimed.removeAll()
        unclaimedBytes = 0
        unclaimedFrames = 0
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
        streamRequests.removeAll()
        for (_, continuation) in waiting { continuation.resume(throwing: error) }
    }

    // MARK: - Requests

    /// Resolve the permanent id, then check that the alias still belongs to
    /// it after the round trip. A run reply may carry a pre-rename address.
    func verifiedTerminal(_ target: HerdrCore.TerminalIdentity) async throws -> HerdrCore.Terminal? {
        guard hello?.core.id == target.coreID else { return nil }
        let current = try await request("terminal.get", HerdrCore.TerminalTarget(terminal: target.routedAddress),
                                        as: HerdrCore.Terminal.self)
        guard target.matches(coreID: hello?.core.id, terminal: current, machineID: target.route?.id) else { return nil }
        if let route = target.route {
            guard try await verifyMachine(route) else { return nil }
        }
        return current
    }

    func verifyMachine(_ route: HerdrCore.MachineRoute) async throws -> Bool {
        let list = try await request("machine.list", HerdrCore.EmptyParams(), as: HerdrCore.MachinesResult.self)
        return route.matches(list)
    }

    /// Sends a request on channel 0 and returns the raw reply.
    @discardableResult
    func request<P: Encodable>(
        _ method: String,
        _ params: P,
        timeout: Duration = HerdrCoreChannel.defaultTimeout
    ) async throws -> Data {
        try await perform(method, params, timeout: timeout).reply
    }

    func request<P: Encodable, R: Decodable>(
        _ method: String,
        _ params: P,
        as: R.Type,
        timeout: Duration = HerdrCoreChannel.defaultTimeout
    ) async throws -> R {
        let (reply, claimed) = try await perform(method, params, timeout: timeout)
        do {
            return try HerdrCore.decoder.decode(HerdrCore.Response<R>.self, from: reply).result
        } catch {
            // The caller never learns this channel, so would neither claim nor close it.
            if let claimed { detach(channel: claimed) }
            throw HerdrCoreError.malformed("\(method) result: \(error)")
        }
    }

    /// The raw reply and the stream channel it claimed, if any.
    private func perform<P: Encodable>(
        _ method: String,
        _ params: P,
        timeout: Duration
    ) async throws -> (reply: Data, claimed: UInt32?) {
        guard isOpen else { throw HerdrCoreError.closed }
        let id = nextRequestID
        nextRequestID += 1
        let json = try HerdrCore.encoder.encode(HerdrCore.Request(id: id, method: method, params: params))
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            if Self.streamMethods.contains(method) { streamRequests.insert(id) }
            send(HerdrCoreWire.rpc(json))
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.timeOut(id: id, method: method)
            }
        }
        let claimed = claims.removeValue(forKey: id)
        let head = try? HerdrCore.decoder.decode(HerdrCore.MessageHead.self, from: reply)
        if let error = head?.error {
            throw HerdrCoreError.remote(kind: error.data?.kind, message: error.message, hint: error.data?.hint)
        }
        return (reply, claimed)
    }

    private func timeOut(id: Int, method: String) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        streamRequests.remove(id)
        dropUnnamed()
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
        let early = releaseUnclaimed(channel)
        for frame in early { deliver(frame, to: handler) }
        // As in `dispatch`: a stream closes once.
        if early.contains(where: { $0.knownKind == .close }) { handlers.removeValue(forKey: channel) }
        flushCredit()
    }

    /// Stops delivering `channel` and tells the core the viewer left.
    /// Also for an attach abandoned before its first frame arrived.
    func detach(channel: UInt32) {
        guard isOpen, !retired.contains(channel) else { return }
        handlers.removeValue(forKey: channel)
        releaseUnclaimed(channel)
        owedCredit.removeValue(forKey: channel)
        retired.insert(channel)
        send(HerdrCoreWire.close(channel: channel))
    }

    /// FIFO with every other write; callable from any executor.
    nonisolated func send(_ frame: Data) {
        writes.withLock { $0 }?.yield(.frame(frame))
    }

    /// Calls back once everything sent so far is written to the transport.
    nonisolated func whenWritten(_ done: @escaping @Sendable () -> Void) {
        writes.withLock { $0 }?.yield(.barrier(done))
    }

    private func startWriter() {
        guard let stream = writeStream else { return }
        writeStream = nil
        writerTask = Task.detached(priority: .userInitiated) { [weak self, pipe] in
            do {
                for await write in stream {
                    switch write {
                    case .frame(let frame): try await pipe.write(frame)
                    case .barrier(let reached): reached()
                    }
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
                        try await self?.dispatch(frame)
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

    private func dispatch(_ frame: HerdrCoreWire.Frame) throws {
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
        // Event streams open unpaused, so events can beat the subscribe reply.
        guard awaiting.contains(frame.channel) || !streamRequests.isEmpty else { return }
        // Adjacent DATA merges: output a byte at a time is many small frames
        // within one credit window.
        let last = unclaimed[frame.channel]?.indices.last
        let merges = frame.knownKind == .data && last.map { unclaimed[frame.channel]![$0].knownKind == .data } == true
        let cost = (merges ? 0 : HerdrCoreWire.headerSize) + frame.payload.count
        let streams = awaiting.count + streamRequests.count
        guard unclaimedBytes + cost <= streams * Self.unclaimedBytesPerStream,
              merges || unclaimedFrames < streams * Self.unclaimedFramesPerStream else {
            throw HerdrCoreError.malformed("frames on unclaimed channels past the buffer limit")
        }
        unclaimedBytes += cost
        if merges, let last {
            unclaimed[frame.channel]![last].payload.append(frame.payload)
        } else {
            unclaimedFrames += 1
            unclaimed[frame.channel, default: []].append(frame)
        }
    }

    /// Drops frames kept ahead of replies once no reply is left to name them.
    private func dropUnnamed() {
        guard streamRequests.isEmpty else { return }
        for channel in Array(unclaimed.keys) where !awaiting.contains(channel) {
            releaseUnclaimed(channel)
        }
    }

    @discardableResult
    private func releaseUnclaimed(_ channel: UInt32) -> [HerdrCoreWire.Frame] {
        awaiting.remove(channel)
        let frames = unclaimed.removeValue(forKey: channel) ?? []
        unclaimedFrames -= frames.count
        unclaimedBytes -= frames.reduce(0) { $0 + HerdrCoreWire.headerSize + $1.payload.count }
        return frames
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

    /// A stream reply's `result.channel`.
    private struct ChannelReply: Decodable {
        struct Result: Decodable { let channel: UInt32? }
        let result: Result?
    }

    private func dispatchRPC(_ json: Data) {
        guard let head = try? HerdrCore.decoder.decode(HerdrCore.MessageHead.self, from: json) else {
            Self.logger.warning("herdr-core: undecodable channel-0 message")
            return
        }
        guard let id = head.id else { return }
        if let continuation = pending.removeValue(forKey: id) {
            var refused: UInt32?
            if streamRequests.remove(id) != nil, head.error == nil,
               let channel = (try? HerdrCore.decoder.decode(ChannelReply.self, from: json))?.result?.channel {
                if isUnowned(channel) {
                    awaiting.insert(channel)
                    claims[id] = channel
                } else {
                    refused = channel
                }
            }
            dropUnnamed()
            if let refused {
                // Registering it would take the stream from its owner.
                continuation.resume(throwing: HerdrCoreError.malformed("a reply named channel \(refused), already in use"))
            } else {
                continuation.resume(returning: json)
            }
        } else if abandonedAttaches.remove(id) != nil,
                  let late = try? HerdrCore.decoder.decode(HerdrCore.Response<LateAttach>.self, from: json),
                  isUnowned(late.result.channel) {
            detach(channel: late.result.channel)
        }
    }

    /// Whether a reply may take `channel`: one claimed, handled or retired
    /// stays with its owner. The core numbers channels upward, never reusing one.
    private func isUnowned(_ channel: UInt32) -> Bool {
        channel != HerdrCoreWire.rpcChannel && handlers[channel] == nil
            && !awaiting.contains(channel) && !retired.contains(channel)
    }
}
