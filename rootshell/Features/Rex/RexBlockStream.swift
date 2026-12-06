//
//  RexBlockStream.swift
//  rootshell
//
//  Keeps one block's data stream running into its pane: opens it with a
//  ticket, turns the snapshot into a replay, passes the program's output
//  on, and after a dropped connection resumes from the exact byte reached
//  or starts over. Runs off the main actor.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

nonisolated final class RexBlockStream: @unchecked Sendable {
    enum Event: Sendable {
        /// The replay is on its way to the surface: the pane shows the block.
        /// `hold` numbers the wait its output is under, if any.
        case live(cols: Int, rows: Int, hold: Int?)
        case resized(cols: Int, rows: Int, owner: String?, hold: Int?)
        case childExited(code: Int)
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
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var task: Task<Void, Never>?

    private struct State {
        var stopped = false
        var stream: RexDataStream?
    }

    init(
        id: UUID,
        sessionID: String,
        blockID: String,
        transport: any RexTransport,
        output: RexPaneOutput,
        ticket: @escaping @Sendable () async throws -> String,
        settled: @escaping @Sendable () async -> Void,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.id = id
        self.sessionID = sessionID
        self.blockID = blockID
        self.transport = transport
        self.output = output
        self.ticket = ticket
        self.settled = settled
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

    private func run(first: String?) async {
        var nextTicket = first
        // `received` counts every byte the socket delivered, including what
        // the parser is still holding (part of the snapshot, the start of a
        // message), so a resume continues with that same parser.
        var resume: (token: Data, received: UInt64, nonce: UInt64, parser: RexTerminalStreamParser, until: Date)?
        var failures = 0
        while !isStopped {
            do {
                let stream: RexDataStream
                var parser: RexTerminalStreamParser
                var received: UInt64
                let startsOver: Bool
                if let pending = resume, pending.until > Date() {
                    resume = nil
                    stream = try await RexDataStream.resume(transport: transport, token: pending.token, received: pending.received)
                    if stream.nonce == pending.nonce {
                        parser = pending.parser
                    } else if pending.parser.isBetweenMessages {
                        parser = RexTerminalStreamParser(nonce: stream.nonce, resuming: true)
                    } else {
                        // What the parser held cannot be read under another
                        // nonce: the stream starts over from a snapshot.
                        stream.end()
                        throw RexDataStreamError.restartRequired
                    }
                    received = pending.received
                    startsOver = false
                } else {
                    resume = nil
                    let fresh: String
                    if let nextTicket { fresh = nextTicket } else { fresh = try await ticket() }
                    nextTicket = nil
                    stream = try await RexDataStream.open(transport: transport, ticket: fresh)
                    parser = RexTerminalStreamParser(nonce: stream.nonce)
                    received = 0
                    startsOver = true
                }
                // Checked and cleared together: a stream that was stopped
                // while it connected must not clear what its successor holds.
                let accepted = state.withLock { state -> Bool in
                    guard !state.stopped else { return false }
                    state.stream = stream
                    if startsOver { output.reset() }
                    return true
                }
                guard accepted else {
                    stream.drop()
                    return
                }
                // A resumed stream has proved itself. One that starts over
                // has not until its snapshot is in: a snapshot the socket
                // cannot carry fails the same way every time.
                var proven = !startsOver
                if proven { failures = 0 }
                do {
                    while let chunk = try await stream.next() {
                        received += UInt64(chunk.count)
                        for part in try parser.feed(chunk) {
                            await deliver(part)
                            if !proven {
                                proven = true
                                failures = 0
                            }
                        }
                    }
                    // The server ended the stream on purpose.
                    emit(.ended(nil))
                    return
                } catch RexDataStreamError.interrupted {
                    let keep = Double(stream.keepInterval.components.seconds)
                    resume = (
                        stream.resumeToken, received, stream.nonce, parser,
                        Date().addingTimeInterval(max(keep - 2, 0))
                    )
                }
            } catch RexDataStreamError.blockClosed {
                emit(.ended(nil))
                return
            } catch let error as RexDataStreamError where error.canRestart {
                // A new ticket starts the stream over, snapshot first.
            } catch is CancellationError {
                return
            } catch {
                guard !isStopped else { return }
                failures += 1
                if failures >= 5 {
                    emit(.ended((error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription))
                    return
                }
            }
            guard !isStopped else { return }
            try? await Task.sleep(for: .milliseconds(failures == 0 ? 100 : min(4000, 250 << failures)))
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

    private func deliver(_ part: RexStreamPart) async {
        switch part {
        case .snapshot(let snapshot):
            guard let replay = GhosttySnapshotReplay(snapshot: snapshot) else {
                // The live output after an unreadable snapshot still reaches
                // the surface; only what was on screen before is lost.
                guard whileCurrent({ output.emit(Data("\u{1B}c".utf8)) }) != nil else { return }
                emit(.live(cols: 0, rows: 0, hold: nil))
                return
            }
            // The replay reads right only on a terminal of its own grid, so
            // it waits here until the pane's parser is at that grid. The
            // controller sees to the pane and lets it go.
            guard let wait = whileCurrent({ () -> Int? in
                let wait = hold(cols: replay.cols, rows: replay.rows)
                output.emit(replay.bytes)
                return wait
            }) else { return }
            emit(.live(cols: replay.cols, rows: replay.rows, hold: wait))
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
