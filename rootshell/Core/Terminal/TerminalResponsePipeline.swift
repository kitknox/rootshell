import Darwin
import Foundation
import os

@MainActor
protocol TerminalResponsePipelineHost: AnyObject {
    var terminalResponseFd: Int32 { get }
    var terminalResponseReceiptTracker: TerminalResponseReceiptTracker? { get }
    var terminalResponseReadQueue: DispatchQueue { get }
    var terminalResponseTmuxGatewayOwnerKey: Int { get }
    var terminalResponseHasTmuxController: Bool { get }
    /// The session was given the bytes of a key typed at `sentBefore`, and of
    /// all keys before it. Not for sessions that take the stamp themselves.
    func terminalResponseDidSendTypedInput(sentBefore: UInt64)
}

extension TerminalResponsePipelineHost {
    var terminalResponseReceiptTracker: TerminalResponseReceiptTracker? { nil }
    func terminalResponseDidSendTypedInput(sentBefore: UInt64) {}
}

/// Tracks response-pipe byte offsets and prediction timestamps so a receipt
/// requested for an encoded key travels with the exact pipe read containing
/// that key (never an earlier terminal reply) and acknowledges only that key's
/// timestamp (never a newer prediction noted later on `@MainActor`).
nonisolated final class TerminalResponseReceiptTracker: @unchecked Sendable {
    private struct State {
        var readBytes: UInt64 = 0
        var claimedCount: UInt64 = 0
        var deferredSentBefore: UInt64?
        var deferredTargetQueuedCount: UInt64 = 0
    }

    let ringPointer: UnsafeMutablePointer<ghostty_prediction_receipt_ring_s>
    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {
        let ptr = UnsafeMutablePointer<ghostty_prediction_receipt_ring_s>.allocate(capacity: 1)
        memset(ptr, 0, MemoryLayout<ghostty_prediction_receipt_ring_s>.stride)
        self.ringPointer = ptr
    }

    deinit {
        ringPointer.deallocate()
    }

    /// If an earlier response-pipe key receipt is still unread from `responseFd`,
    /// hold `sentBefore` until that pipe key drains so an immediate `@MainActor`
    /// write never acknowledges `sentBefore` ahead of the older pipe key.
    func deferIfPipeReceiptsPending(sentBefore: UInt64) -> Bool {
        state.withLock { s in
            let queuedCount = rootshell_receipt_ring_queued_count(ringPointer)
            guard s.claimedCount < queuedCount else { return false }
            s.deferredSentBefore = max(s.deferredSentBefore ?? 0, sentBefore)
            s.deferredTargetQueuedCount = queuedCount
            return true
        }
    }

    /// Record `count` bytes read from `responseFd`. Returns the newest covered
    /// prediction timestamp once those bytes finish draining any armed key write.
    func noteBytesRead(_ count: Int) -> UInt64? {
        guard count > 0 else { return nil }
        return state.withLock { s in
            s.readBytes &+= UInt64(count)
            let writtenCount = rootshell_receipt_ring_written_count(ringPointer)
            let cap = UInt64(GHOSTTY_PREDICTION_RECEIPT_RING_CAP)
            var idx = max(s.claimedCount, writtenCount > cap ? writtenCount - cap : 0)
            var matchedNotedNs: UInt64?
            while idx < writtenCount {
                var targetBytes: UInt64 = 0
                var notedNs: UInt64 = 0
                guard rootshell_receipt_ring_read_entry(ringPointer, idx, &targetBytes, &notedNs) else {
                    idx &+= 1
                    continue
                }
                if s.readBytes >= targetBytes {
                    matchedNotedNs = max(matchedNotedNs ?? 0, notedNs)
                    s.claimedCount = idx + 1
                    idx &+= 1
                } else {
                    break
                }
            }
            if let deferred = s.deferredSentBefore, s.claimedCount >= s.deferredTargetQueuedCount {
                matchedNotedNs = max(matchedNotedNs ?? 0, deferred)
                s.deferredSentBefore = nil
                s.deferredTargetQueuedCount = 0
            }
            return matchedNotedNs
        }
    }
}

/// Owns Ghostty response-pipe monitoring for a terminal session.
///
/// The response pipe carries terminal replies and paste data from Ghostty back
/// to the active session. Keeping this source outside `TerminalView` makes the
/// byte path cancellable and testable as session lifecycle state, not view
/// state.
@MainActor
final class TerminalResponsePipeline {
    private weak var host: TerminalResponsePipelineHost?

    private var responseReadSource: DispatchSourceRead?
    private var gatewayReportFilterState: GatewayReportFilterState = .ground
    private let gatewayFastPath = TerminalResponseGatewayFastPath()

    /// Strictly-FIFO handoff from the read queue to the MainActor. The read
    /// handler yields events into this stream and a single MainActor task
    /// consumes them in order. Spawning one unstructured Task per chunk (the
    /// previous design) has no documented FIFO guarantee on the target actor;
    /// a reorder both mis-sequences bytes to the transport (tmux -CC pane
    /// pastes ride this path as send-keys commands) and corrupts the stateful
    /// `gatewayReportFilterState` machine.
    private enum ResponseEvent: Sendable {
        case chunk(Data, receiptSentBefore: UInt64?)
        case end(pendingPaste: Data?)
    }

    private var responseEventContinuation: AsyncStream<ResponseEvent>.Continuation?
    private var responseConsumerTask: Task<Void, Never>?

    init(host: TerminalResponsePipelineHost) {
        self.host = host
    }

    deinit {
        responseReadSource?.cancel()
    }

    func cancel() {
        // Chunks read but not yet dispatched are dropped here. cancel() runs
        // only at teardown or right before adopting a new session, where late
        // delivery to the old/new session would be wrong anyway.
        // Invalidate the fast-path generation BEFORE cancelling the source so
        // an already-executing read handler cannot deliver into a subsequent session.
        gatewayFastPath.invalidateSession()
        responseConsumerTask?.cancel()
        responseConsumerTask = nil
        responseEventContinuation?.finish()
        responseEventContinuation = nil
        responseReadSource?.cancel()
        responseReadSource = nil
        gatewayReportFilterState = .ground
    }

    func resetGatewayReportFilter() {
        gatewayReportFilterState = .ground
        gatewayFastPath.reset()
    }

    /// Call-site contract: every configure/clear transition is paired with a
    /// `resetGatewayReportFilter()` by the caller (TmuxController / TerminalView
    /// teardown), because the fast path and the MainActor dispatch path keep
    /// independent report-filter states. Chunks already in flight on the other
    /// path at the switch instant can interleave — accepted, since transitions
    /// happen only when no pane input is flowing (gateway establish / control
    /// mode end / surface teardown).
    func configureGatewayFastPath(
        fastWrite: (@Sendable (Data) -> Void)?,
        ownerKey: Int
    ) {
        gatewayFastPath.configure(fastWrite: fastWrite, ownerKey: ownerKey)
    }

    func clearGatewayFastPath() {
        gatewayFastPath.clear()
    }

    func start(for session: TerminalSession) {
        guard let host else { return }
        let responseFd = host.terminalResponseFd
        guard responseFd >= 0 else {
            Ghostty.logger.warning("Cannot start response monitoring: responseFd=\(responseFd)")
            return
        }

        cancel()

        Ghostty.logger.info("Starting terminal response monitoring on responseFd=\(responseFd)")

        let source = DispatchSource.makeReadSource(
            fileDescriptor: responseFd,
            queue: host.terminalResponseReadQueue
        )
        responseReadSource = source
        gatewayReportFilterState = .ground

        let coalescer = TerminalResponsePasteCoalescer()
        let receiptTracker = host.terminalResponseReceiptTracker
        let gatewayFastPath = self.gatewayFastPath
        var sessionFastWrite: (@Sendable (Data) -> Void)?
        #if targetEnvironment(macCatalyst)
        if let catalyst = session as? CatalystLocalShellSession {
            sessionFastWrite = catalyst.makeNonisolatedInputSink()
        }
        #endif
        let directWrite: (@Sendable (Data, UInt64?) -> Void)?
        if let citadel = session as? CitadelSSHSession, citadel.usesPTY {
            directWrite = citadel.makeNonisolatedResponseInputSink()
            if sessionFastWrite == nil {
                sessionFastWrite = citadel.makeNonisolatedInputSink()
            }
        } else if let trzsz = session as? TrzszSession {
            let sink = trzsz.makeNonisolatedInputSink()
            directWrite = { [weak self] data, receiptSentBefore in
                sink(data)
                guard let receiptSentBefore else { return }
                Task { @MainActor in self?.host?.terminalResponseDidSendTypedInput(sentBefore: receiptSentBefore) }
            }
            if sessionFastWrite == nil {
                sessionFastWrite = sink
            }
        } else {
            directWrite = nil
        }
        // Rebind gateway fastWrite too when a surviving tmux controller spans a
        // reconnect, so keystrokes never keep routing to the old stopped session.
        let sessionGeneration = gatewayFastPath.beginSession(
            directWrite: directWrite,
            gatewayFastWrite: sessionFastWrite,
            hasTmuxGateway: host.terminalResponseHasTmuxController,
            gatewayOwnerKey: host.terminalResponseTmuxGatewayOwnerKey
        )

        // Single ordered consumer: yields from the read queue are FIFO, and
        // one task dispatches them, so chunk order (and the stateful report
        // filter) can never be scrambled by task-scheduling races. The `.end`
        // event rides the same stream, so the EOF/error flush is also
        // guaranteed to run after every pending chunk.
        let (events, continuation) = AsyncStream.makeStream(of: ResponseEvent.self)
        responseEventContinuation = continuation
        responseConsumerTask = Task { @MainActor [weak self, weak session] in
            for await event in events {
                guard let self else { return }
                switch event {
                case .chunk(let data, let receiptSentBefore):
                    self.dispatch(data, receiptSentBefore: receiptSentBefore, to: session)
                case .end(let pendingPaste):
                    self.flushAndCancel(pendingPaste: pendingPaste, session: session)
                    return
                }
            }
        }

        source.setEventHandler { [coalescer, receiptTracker, gatewayFastPath, sessionGeneration, continuation] in
            let bufferSize = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { buffer.deallocate() }

            while true {
                let bytesRead = read(responseFd, buffer, bufferSize)

                if bytesRead > 0 {
                    let hitSentBefore = receiptTracker?.noteBytesRead(bytesRead)
                    let data = Data(bytes: buffer, count: bytesRead)
                    guard let (toDispatch, receiptSentBefore) = coalescer.accept(chunk: data, receiptSentBefore: hitSentBefore) else {
                        continue
                    }

                    switch gatewayFastPath.dispatch(toDispatch, receiptSentBefore: receiptSentBefore, generation: sessionGeneration) {
                    case .handled:
                        continue
                    case .stale:
                        return
                    case .fallbackToMainActor:
                        continuation.yield(.chunk(toDispatch, receiptSentBefore: receiptSentBefore))
                        continue
                    }
                }

                if bytesRead == 0 {
                    Ghostty.logger.info("Response pipe EOF, stopping response monitoring")
                    continuation.yield(.end(pendingPaste: coalescer.flushPending()))
                    continuation.finish()
                    return
                }

                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    return
                }
                if err == EINTR {
                    continue
                }

                let error = String(cString: strerror(err))
                Ghostty.logger.error("Error reading from response pipe: \(error) (errno=\(err))")
                continuation.yield(.end(pendingPaste: coalescer.flushPending()))
                continuation.finish()
                return
            }
        }

        source.setCancelHandler {
            Ghostty.logger.info("Terminal response monitoring stopped")
        }

        source.resume()
    }

    private func dispatch(_ data: Data, receiptSentBefore: UInt64?, to session: TerminalSession?) {
        guard let session else { return }
        guard let host else { return }
        let data = (session as? HerdrPaneSession)?.consumeParserGridReports(data) ?? data
        guard !data.isEmpty else { return }

        if host.terminalResponseHasTmuxController {
            let filtered = Self.stripTerminalReports(
                from: data,
                state: &gatewayReportFilterState
            )
            let ownerKey = host.terminalResponseTmuxGatewayOwnerKey
            if ownerKey != 0 {
                TmuxDebugLogger.shared.noteGatewayBytes(
                    owner: ownerKey,
                    raw: data.count,
                    filtered: filtered.count
                )
            }
            if !filtered.isEmpty { session.sendInput(filtered) }
            return
        }

        if let pane = session as? HerdrPaneSession {
            pane.sendResponse(data)
            if let receiptSentBefore { host.terminalResponseDidSendTypedInput(sentBefore: receiptSentBefore) }
        } else if let pane = session as? HerdrCorePaneSession {
            pane.sendResponse(data)
            if let receiptSentBefore { host.terminalResponseDidSendTypedInput(sentBefore: receiptSentBefore) }
        } else if let pane = session as? RexPaneSession {
            pane.sendResponse(data)
        } else if let ssh = session as? CitadelSSHSession {
            ssh.sendResponseInput(data, receiptSentBefore: receiptSentBefore)
        } else {
            #if !targetEnvironment(macCatalyst)
            if let local = session as? LocalShellSession,
               case .sshSession = local.sessionMode,
               let ssh = local.embeddedSSHSession as? CitadelSSHSession,
               ssh.isRunning {
                ssh.sendResponseInput(data, receiptSentBefore: receiptSentBefore)
                return
            }
            #endif
            session.sendInput(data)
            if let receiptSentBefore { host.terminalResponseDidSendTypedInput(sentBefore: receiptSentBefore) }
        }
    }

    private func flushAndCancel(pendingPaste: Data?, session: TerminalSession?) {
        if let pendingPaste, let session {
            session.sendInput(pendingPaste)
        }
        cancel()
    }

    enum GatewayReportFilterState {
        case ground
        case esc
        case csi
        case str
        case strEsc
    }

    nonisolated static func stripTerminalReports(
        from data: Data,
        state: inout GatewayReportFilterState
    ) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        data.withUnsafeBytes { raw in
            let bytes = raw.assumingMemoryBound(to: UInt8.self)
            var i = 0
            while i < bytes.count {
                if case .ground = state {
                    // Copy everything up to the next ESC in one append.
                    let esc = raw.firstOffset(of: 0x1B, in: i..<bytes.count) ?? bytes.count
                    out.append(UnsafeBufferPointer(rebasing: bytes[i..<esc]))
                    i = esc
                    if i < bytes.count { state = .esc; i += 1 }
                    continue
                }
                let b = bytes[i]
                i += 1
                stripStep(b, state: &state)
            }
        }
        return out
    }

    private nonisolated static func stripStep(_ b: UInt8, state: inout GatewayReportFilterState) {
        switch state {
        case .ground:
            break
        case .esc:
            if b == 0x5B {
                state = .csi
            } else if b == 0x5D || b == 0x50 || b == 0x58 || b == 0x5E || b == 0x5F {
                state = .str
            } else {
                state = .ground
            }
        case .csi:
            if b >= 0x40 && b <= 0x7E { state = .ground }
        case .str:
            if b == 0x07 { state = .ground }
            else if b == 0x1B { state = .strEsc }
        case .strEsc:
            state = .ground
        }
    }
}

private final class TerminalResponseGatewayFastPath: @unchecked Sendable {
    enum DispatchResult {
        case handled
        case fallbackToMainActor
        case stale
    }

    private let lock = NSLock()
    private var activeGeneration: UInt64 = 0
    private var gatewayActive = false
    private var fastWrite: (@Sendable (Data) -> Void)?
    private var directWrite: (@Sendable (Data, UInt64?) -> Void)?
    private var ownerKey = 0
    private var filterState: TerminalResponsePipeline.GatewayReportFilterState = .ground

    func beginSession(
        directWrite: (@Sendable (Data, UInt64?) -> Void)?,
        gatewayFastWrite: (@Sendable (Data) -> Void)?,
        hasTmuxGateway: Bool,
        gatewayOwnerKey: Int
    ) -> UInt64 {
        lock.lock()
        activeGeneration &+= 1
        let generation = activeGeneration
        self.directWrite = directWrite
        if hasTmuxGateway {
            self.gatewayActive = true
            self.fastWrite = gatewayFastWrite
            self.ownerKey = gatewayOwnerKey
            self.filterState = .ground
        } else {
            self.gatewayActive = false
            self.fastWrite = nil
            self.ownerKey = 0
            self.filterState = .ground
        }
        lock.unlock()
        return generation
    }

    func invalidateSession() {
        lock.lock()
        activeGeneration &+= 1
        self.directWrite = nil
        self.fastWrite = nil
        lock.unlock()
    }

    func configure(fastWrite: (@Sendable (Data) -> Void)?, ownerKey: Int) {
        lock.lock()
        self.gatewayActive = true
        self.fastWrite = fastWrite
        self.ownerKey = ownerKey
        self.filterState = .ground
        lock.unlock()
    }

    func clear() {
        lock.lock()
        gatewayActive = false
        fastWrite = nil
        ownerKey = 0
        filterState = .ground
        lock.unlock()
    }

    func reset() {
        lock.lock()
        filterState = .ground
        lock.unlock()
    }

    func dispatch(_ data: Data, receiptSentBefore: UInt64?, generation: UInt64) -> DispatchResult {
        lock.lock()
        guard generation == activeGeneration else {
            lock.unlock()
            return .stale
        }

        if gatewayActive {
            guard let fastWrite else {
                lock.unlock()
                return .fallbackToMainActor
            }

            let filtered = TerminalResponsePipeline.stripTerminalReports(
                from: data,
                state: &filterState
            )
            let ownerKey = self.ownerKey
            lock.unlock()

            if ownerKey != 0 {
                TmuxDebugLogger.shared.noteGatewayBytes(
                    owner: ownerKey,
                    raw: data.count,
                    filtered: filtered.count
                )
            }
            if !filtered.isEmpty {
                fastWrite(filtered)
            }
            return .handled
        }

        if let directWrite {
            lock.unlock()
            directWrite(data, receiptSentBefore)
            return .handled
        }

        lock.unlock()
        return .fallbackToMainActor
    }
}

/// Re-joins a bracketed paste (`\e[200~...\e[201~`) across pipe reads.
nonisolated final class TerminalResponsePasteCoalescer: @unchecked Sendable {
    private var buffer = Data()
    private var inProgress = false
    private var pendingReceiptSentBefore: UInt64?

    private static let maxBufferBytes = 4 * 1024 * 1024
    private static let startMarker: [UInt8] = [0x1b, 0x5b, 0x32, 0x30, 0x30, 0x7e]
    private static let endMarker: [UInt8] = [0x1b, 0x5b, 0x32, 0x30, 0x31, 0x7e]

    func accept(chunk: Data, receiptSentBefore: UInt64? = nil) -> (data: Data, receiptSentBefore: UInt64?)? {
        if let receiptSentBefore {
            pendingReceiptSentBefore = max(pendingReceiptSentBefore ?? 0, receiptSentBefore)
        }
        if inProgress {
            // Earlier bytes were already searched, so rescan only the tail a
            // marker could straddle plus the new chunk.
            let searchFrom = max(0, buffer.count - (Self.endMarker.count - 1))
            buffer.append(chunk)
            if buffer.firstOffset(of: Self.endMarker, from: searchFrom) != nil {
                let complete = buffer
                let carrySentBefore = pendingReceiptSentBefore
                buffer = Data()
                inProgress = false
                pendingReceiptSentBefore = nil
                return (complete, carrySentBefore)
            }
            if buffer.count > Self.maxBufferBytes {
                let salvage = buffer
                let carrySentBefore = pendingReceiptSentBefore
                buffer = Data()
                inProgress = false
                pendingReceiptSentBefore = nil
                return (salvage, carrySentBefore)
            }
            return nil
        }

        if chunk.firstOffset(of: Self.startMarker) != nil && chunk.firstOffset(of: Self.endMarker) == nil {
            buffer = chunk
            inProgress = true
            return nil
        }

        let carrySentBefore = pendingReceiptSentBefore
        pendingReceiptSentBefore = nil
        return (chunk, carrySentBefore)
    }

    func flushPending() -> Data? {
        guard !buffer.isEmpty else { return nil }
        let pending = buffer
        buffer = Data()
        inProgress = false
        pendingReceiptSentBefore = nil
        return pending
    }
}
