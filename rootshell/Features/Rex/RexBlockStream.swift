//
//  RexBlockStream.swift
//  rootshell
//
//  Keeps one block's data stream running into its pane: opens it with a
//  ticket, puts the snapshot it starts with into the pane's surface, passes
//  the program's output on, and after a dropped connection resumes from the
//  exact byte reached or starts over. Runs off the main actor.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

nonisolated final class RexBlockStream: @unchecked Sendable {
    enum Event: Sendable {
        /// The snapshot's screen is decoded and about to be shown, once the
        /// pane is at its grid. `hold` numbers that wait, if there is one.
        case live(cols: Int, rows: Int, hold: Int?)
        case resized(cols: Int, rows: Int, owner: String?, hold: Int?)
        case childExited(code: Int)
        /// The pane has read the output that followed typed input the server
        /// had by this time.
        case echoed(sentBefore: UInt64)
        /// The block closed, or its stream cannot be had.
        case ended(String?)
    }

    /// Tells this stream's events from those of one it replaced.
    let id: UUID
    let blockID: String
    private let sessionID: String
    private let transport: any RexTransport
    private let output: RexPaneOutput
    /// A fresh ticket from the control connection, for a start or a restart.
    private let ticket: @Sendable () async throws -> String
    private let onEvent: @Sendable (Event) -> Void
    /// Returns once the pane has read everything written to it so far.
    private let settled: @Sendable () async -> Void
    /// A restore for the snapshot a stream starts with, made for the pane's
    /// surface as it is now.
    private let makeSnapshot: @Sendable () async -> GhosttySnapshotRestore?
    /// Shows a decoded snapshot in the pane's surface, and says which one.
    private let applySnapshot: @Sendable (GhosttySnapshotRestore, _ force: Bool) async -> (GhosttySnapshotRestore.Applied, SnapshotTarget?)
    /// Feeds the snapshot's bytes after its screen into that same surface.
    /// Nil when the surface is no longer the pane's.
    private let feedSnapshot: @Sendable (GhosttySnapshotRestore, Data, SnapshotTarget) async -> GhosttySnapshotRestore.Status?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var task: Task<Void, Never>?

    private struct State {
        var stopped = false
        var stream: RexDataStream?
        /// The newest typed input the server has had, and what the ping now
        /// out will prove the echo of. See `inputReceived`.
        var received: UInt64 = 0
        var proving: UInt64?
    }

    /// The surface a snapshot's screen went into. Its scrollback goes only
    /// there: a pane whose surface was replaced since shows a fresh one.
    struct SnapshotTarget: @unchecked Sendable {
        weak var view: Ghostty.TerminalView?
        let surfaceID: Int
    }

    /// The snapshot a stream starts with, while it is still arriving.
    private struct Snapshot {
        let restore: GhosttySnapshotRestore
        var target: SnapshotTarget?
    }

    init(
        id: UUID,
        sessionID: String,
        blockID: String,
        transport: any RexTransport,
        output: RexPaneOutput,
        ticket: @escaping @Sendable () async throws -> String,
        settled: @escaping @Sendable () async -> Void,
        makeSnapshot: @escaping @Sendable () async -> GhosttySnapshotRestore?,
        applySnapshot: @escaping @Sendable (GhosttySnapshotRestore, _ force: Bool) async -> (GhosttySnapshotRestore.Applied, SnapshotTarget?),
        feedSnapshot: @escaping @Sendable (GhosttySnapshotRestore, Data, SnapshotTarget) async -> GhosttySnapshotRestore.Status?,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.id = id
        self.sessionID = sessionID
        self.blockID = blockID
        self.transport = transport
        self.output = output
        self.ticket = ticket
        self.settled = settled
        self.makeSnapshot = makeSnapshot
        self.applySnapshot = applySnapshot
        self.feedSnapshot = feedSnapshot
        self.onEvent = onEvent
    }

    /// `first` is a ticket already in hand, such as one from the bootstrap.
    func start(first: String?) {
        task = Task.detached { [self] in
            await run(first: first)
        }
    }

    /// `end` tells the server the stream is finished with; otherwise it is
    /// left for a resume.
    func stop(end: Bool) {
        let stream = state.withLock { state -> RexDataStream? in
            state.stopped = true
            defer { state.stream = nil }
            return state.stream
        }
        if end { stream?.end() } else { stream?.drop() }
        task?.cancel()
    }

    private var isStopped: Bool { state.withLock { $0.stopped } }

    // MARK: - Typed input

    /// The server has had the typed input sent at or before `sentAt`. Its
    /// answer came on another connection, so it says nothing of the echo; a
    /// ping sent on this one now is answered behind it. One is out at a time.
    func inputReceived(_ sentAt: UInt64) {
        let stream = state.withLock { state -> RexDataStream? in
            guard sentAt > state.received else { return nil }
            state.received = sentAt
            guard state.proving == nil, let stream = state.stream else { return nil }
            state.proving = sentAt
            return stream
        }
        if let stream { prove(sentAt, on: stream) }
        // Typing got through elsewhere, so this connection should answer too.
        state.withLock { $0.stream }?.probe()
    }

    private func prove(_ sentAt: UInt64, on stream: RexDataStream) {
        stream.ping { [weak self, weak stream] in
            guard let self, let stream else { return }
            let (current, next) = self.state.withLock { state -> (Bool, UInt64?) in
                guard state.stream === stream, state.proving == sentAt else { return (false, nil) }
                state.proving = state.received > sentAt ? state.received : nil
                return (true, state.proving)
            }
            guard current else { return }
            if let next { self.prove(next, on: stream) }
            Task {
                // Output written for a new size waits for the pane to get there.
                await self.output.waitUntilReleased()
                await self.settled()
                self.emit(.echoed(sentBefore: sentAt))
            }
        }
    }

    private func run(first: String?) async {
        var nextTicket = first
        // `received` counts every byte the socket delivered, including what
        // is still held (part of the snapshot, the start of a message), so a
        // resume continues with the same snapshot and the same parser.
        typealias Resume = (
            token: Data, received: UInt64, nonce: UInt64, parser: RexTerminalStreamParser,
            snapshot: Snapshot?, proven: Bool, until: Date
        )
        var resume: Resume?
        /// Failures that are likely to repeat: they end the stream.
        var failures = 0
        /// Connections in a row that did not last. The network is not the
        /// stream's fault, so these only slow the next try down.
        var drops = 0
        while !isStopped {
            var resuming: Resume?
            var openedAt: ContinuousClock.Instant?
            do {
                let stream: RexDataStream
                var parser: RexTerminalStreamParser
                var snapshot: Snapshot?
                var received: UInt64
                var proven: Bool
                let startsOver: Bool
                if let pending = resume, pending.until > Date() {
                    resume = nil
                    resuming = pending
                    stream = try await RexDataStream.resume(transport: transport, token: pending.token, received: pending.received)
                    resuming = nil
                    if stream.nonce == pending.nonce {
                        parser = pending.parser
                    } else if pending.snapshot == nil, pending.parser.isBetweenMessages {
                        parser = RexTerminalStreamParser(nonce: stream.nonce)
                    } else {
                        // What the parser held cannot be read under another
                        // nonce: the stream starts over from a snapshot.
                        stream.end()
                        throw RexDataStreamError.restartRequired
                    }
                    snapshot = pending.snapshot
                    received = pending.received
                    proven = pending.proven
                    startsOver = false
                } else {
                    resume = nil
                    let fresh: String
                    if let nextTicket { fresh = nextTicket } else { fresh = try await ticket() }
                    nextTicket = nil
                    stream = try await RexDataStream.open(transport: transport, ticket: fresh)
                    parser = RexTerminalStreamParser(nonce: stream.nonce)
                    guard let restore = await makeSnapshot() else {
                        stream.end()
                        throw RexError.malformed("out of memory for the snapshot")
                    }
                    snapshot = Snapshot(restore: restore)
                    received = 0
                    proven = false
                    startsOver = true
                }
                // Checked and cleared together: a stream that was stopped
                // while it connected must not clear what its successor holds.
                let (accepted, unproven) = state.withLock { state -> (Bool, UInt64?) in
                    guard !state.stopped else { return (false, nil) }
                    state.stream = stream
                    if startsOver { output.reset() }
                    // A ping out on the connection this replaces is lost.
                    if state.proving != nil { state.proving = state.received }
                    return (true, state.proving)
                }
                guard accepted else {
                    stream.drop()
                    return
                }
                openedAt = .now
                // A reader held up here is not silence: only a wait for bytes is.
                if transport.openTimeout != nil { stream.keepAlive(every: 30, limit: 30) }
                if let unproven { prove(unproven, on: stream) }
                // A stream has proved itself once its snapshot is in: one the
                // socket cannot carry fails the same way every time, resumed
                // or not.
                if proven { failures = 0 }
                do {
                    while let chunk = try await stream.next() {
                        received += UInt64(chunk.count)
                        var rest = chunk
                        if var arriving = snapshot {
                            let after = try await restore(&arriving, chunk)
                            snapshot = arriving
                            guard let after else { continue }
                            snapshot = nil
                            rest = after
                            proven = true
                            failures = 0
                        }
                        for part in parser.feed(rest) {
                            await deliver(part)
                        }
                    }
                    // The server ended the stream on purpose.
                    emit(.ended(nil))
                    return
                } catch RexDataStreamError.interrupted {
                    let keep = Double(stream.keepInterval.components.seconds)
                    resume = (
                        stream.resumeToken, received, stream.nonce, parser, snapshot, proven,
                        Date().addingTimeInterval(max(keep - 2, 0))
                    )
                } catch let error as RexError {
                    // A stream this client gave up on is closed, not left for
                    // the server to hold.
                    stream.end()
                    throw error
                }
            } catch RexDataStreamError.blockClosed {
                emit(.ended(nil))
                return
            } catch let error as RexDataStreamError where error.canRestart {
                // A new ticket starts the stream over, snapshot first. If the
                // link broke before the server answered, the old one still counts.
                if error == .interrupted { resume = resuming }
            } catch is CancellationError {
                return
            } catch {
                guard !isStopped else { return }
                if RexDataStreamError.isLikelyToRepeat(error) {
                    failures += 1
                    if failures >= 5 {
                        emit(.ended((error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription))
                        return
                    }
                } else {
                    // The server never answered: what it kept is still there.
                    resume = resuming
                }
            }
            guard !isStopped else { return }
            if let openedAt, openedAt.duration(to: .now) > .seconds(10) { drops = 0 }
            try? await Task.sleep(for: .milliseconds(min(8000, 100 << max(drops, failures))))
            drops = min(drops + 1, 7)
        }
    }

    /// A stream that was stopped says nothing more: what replaced it speaks
    /// for the block.
    private func emit(_ event: Event) {
        guard !isStopped else { return }
        onEvent(event)
    }

    /// Changes the pane's output only while this stream is the block's. A
    /// stream stopped during a slow step (a snapshot's conversion, a wait)
    /// would otherwise write over its successor, or leave it a wait that
    /// nothing ends. Nil when stopped.
    private func whileCurrent<Result>(_ change: () -> Result) -> Result? {
        state.withLockUnchecked { $0.stopped ? nil : change() }
    }

    /// Gives the snapshot the next bytes of the stream. Returns nil while it
    /// is still arriving, then whatever of `chunk` came after it.
    private func restore(_ snapshot: inout Snapshot, _ chunk: Data) async throws -> Data? {
        var status = await feed(&snapshot, chunk)
        if status.state == .ready {
            status = await show(&snapshot, cols: status.cols, rows: status.rows)
        }
        switch status.state {
        case .failed:
            throw RexError.malformed("the stream does not start with a snapshot")
        case .finished:
            if snapshot.target == nil {
                // Nothing of it is on screen (it could not be read, or there
                // was no surface for it). The output after it still reaches
                // the pane; only what was there before is lost.
                guard whileCurrent({ output.emit(Data("\u{1B}c".utf8)) }) != nil else { return nil }
                emit(.live(cols: 0, rows: 0, hold: nil))
            }
            return status.trailing
        case .more, .ready:
            return nil
        }
    }

    /// Feeds bytes to the snapshot, into its surface once it has one. A
    /// surface that went away since leaves the rest of it unread.
    private func feed(_ snapshot: inout Snapshot, _ bytes: Data) async -> GhosttySnapshotRestore.Status {
        if let target = snapshot.target {
            if let status = await feedSnapshot(snapshot.restore, bytes, target) { return status }
            snapshot.target = nil
            snapshot.restore.discard()
        }
        return snapshot.restore.feed(bytes, surface: nil)
    }

    /// The snapshot's screen is decoded. Its scrollback only fits a terminal
    /// of its own width, so the pane is brought to that grid first: the
    /// controller sees to it and ends the wait, in time or without.
    private func show(_ snapshot: inout Snapshot, cols: Int, rows: Int) async -> GhosttySnapshotRestore.Status {
        // What an earlier stream wrote is read by the surface before its
        // terminal is replaced, or it would land on the new one.
        await settled()
        guard let wait = whileCurrent({ hold(cols: cols, rows: rows) }) else {
            return GhosttySnapshotRestore.Status(state: .more, cols: cols, rows: rows, trailing: Data())
        }
        emit(.live(cols: cols, rows: rows, hold: wait))
        await output.waitUntilReleased()

        var shown: (applied: GhosttySnapshotRestore.Applied, target: SnapshotTarget?) = (.refused, nil)
        if !isStopped { shown = await applySnapshot(snapshot.restore, false) }
        if shown.applied == .gridDiffers, !isStopped {
            // The pane could not get to that grid. Shown anyway, fitted to
            // the grid it has; scrollback of another width is left out.
            shown = await applySnapshot(snapshot.restore, true)
        }
        if shown.applied == .applied, let target = shown.target {
            snapshot.target = target
        } else {
            snapshot.restore.discard()
        }
        // What arrived behind the screen has been waiting.
        return await feed(&snapshot, Data())
    }

    private func deliver(_ part: RexStreamPart) async {
        switch part {
        case .output(let data):
            _ = whileCurrent { output.emit(data) }
        case .message(.resize(let cols, let rows, _, _, let owner)):
            // What was written for the last size goes to the pane, and is
            // read by it, before this one is asked for: handing bytes to
            // the pane's pipe is not the pane having parsed them.
            await output.waitUntilReleased()
            await settled()
            // What follows was written for the new size.
            guard let wait = whileCurrent({ hold(cols: cols, rows: rows) }) else { return }
            emit(.resized(cols: cols, rows: rows, owner: owner, hold: wait))
        case .message(.childExited(let code)):
            emit(.childExited(code: code))
        case .message(.theme), .message(.unknown):
            break
        }
    }

    private func hold(cols: Int, rows: Int) -> Int? {
        guard cols > 0, rows > 0 else { return nil }
        return output.hold(until: RexPaneOutput.Grid(cols: cols, rows: rows))
    }
}
