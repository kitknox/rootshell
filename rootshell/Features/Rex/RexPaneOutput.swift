//
//  RexPaneOutput.swift
//  rootshell
//
//  What reaches one Rex pane's surface, and when. A block's stream is written
//  for the grid its owner chose, so output that follows a change of grid is
//  held until the surface's parser reports that grid, then released in order.
//  Fed off the main actor by the block's stream reader.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated final class RexPaneOutput: @unchecked Sendable {
    typealias Grid = TerminalGridReports.Grid

    let sink = OutputSink()
    /// Held across every write to the sink: a release on one thread and new
    /// output on another must not interleave.
    private let lock = UnfairLock()
    private var gate: Grid?
    /// Numbers the waits, so a release meant for one cannot end a later one.
    private var holdSequence = 0
    private var held: [Data] = []
    private var heldBytes = 0
    private var parser = HerdrParserGrid()
    /// A stream reader paused at its next grid until this one's output goes.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Output a slow surface never confirmed is let through past this size.
    private static let maxHeldBytes = 32 * 1024 * 1024

    /// Program output or a replay, in stream order.
    func emit(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            guard gate != nil else {
                sink.emit(data)
                return
            }
            held.append(data)
            heldBytes += data.count
            if heldBytes >= Self.maxHeldBytes { releaseLocked() }
        }
    }

    /// Everything emitted from now on waits until the parser is at `grid`.
    /// Returns the wait's number, for `release(_:)`.
    @discardableResult
    func hold(until grid: Grid) -> Int {
        lock.withLock {
            gate = grid
            parser.request(grid)
            holdSequence += 1
            return holdSequence
        }
    }

    /// Ends the wait numbered `hold` without the grid confirmed: late output
    /// beats none. A newer wait is left alone; its own release follows.
    func release(_ hold: Int) {
        lock.withLock {
            if gate != nil, holdSequence == hold { releaseLocked() }
        }
    }

    var isHolding: Bool {
        lock.withLock { gate != nil }
    }

    /// Returns once nothing is held. A stream calls this before its next
    /// change of grid, so output written for one grid never joins what
    /// waits for another and each batch meets the size it was written for.
    func waitUntilReleased() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waits = lock.withLock { () -> Bool in
                    guard gate != nil, !Task.isCancelled else { return false }
                    waiters.append(continuation)
                    return true
                }
                if !waits { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { resumeWaitersLocked() }
        }
    }

    /// Asks the surface's parser for its grid; the answer comes back on the
    /// response pipe and is taken by `consumeReplies`.
    func probe() {
        lock.withLock {
            guard gate != nil else { return }
            sink.emit(parser.probe())
        }
    }

    /// Takes grid reports out of the surface's replies and releases held
    /// output once the wanted grid is confirmed. Returns the other bytes.
    func consumeReplies(_ data: Data) -> Data {
        lock.withLock {
            let result = parser.consume(data)
            if let gate, result.grids.last == gate { releaseLocked() }
            return result.forward
        }
    }

    /// Gives up waiting for the grid: late output beats none.
    func releaseUnconfirmed() {
        lock.withLock {
            if gate != nil { releaseLocked() }
        }
    }

    /// A new stream replaces this one: nothing held belongs to it.
    func reset() {
        lock.withLock {
            gate = nil
            held.removeAll()
            heldBytes = 0
            parser.invalidate()
            resumeWaitersLocked()
        }
    }

    private func releaseLocked() {
        gate = nil
        heldBytes = 0
        let chunks = held
        held.removeAll()
        for chunk in chunks { sink.emit(chunk) }
        resumeWaitersLocked()
    }

    private func resumeWaitersLocked() {
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting { waiter.resume() }
    }
}
