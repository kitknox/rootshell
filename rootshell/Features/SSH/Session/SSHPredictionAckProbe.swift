//
//  SSHPredictionAckProbe.swift
//  rootshell
//
//  Reports when the SSH server has received typed input, for typing
//  prediction. Once a write that carries typed input has left the channel, a
//  keepalive global request follows it; one SSH connection is ordered, so the
//  reply means sshd has every byte written before it. Each write gets its own
//  request: waiting for the one in flight would double the time on a slow link.
//
//  A reply to a request sent after that means more: whatever the server sent
//  in between, the echo included, has arrived. When typing pauses, one more
//  request goes out to learn it.
//

import Foundation
@preconcurrency import Citadel
import NIOCore
import os

nonisolated final class SSHPredictionAckProbe: Sendable {
    /// Times are CLOCK_UPTIME_RAW.
    struct Receipt: Sendable, Equatable {
        /// The server has all input sent at or before this.
        var receivedBefore: UInt64
        /// The output that followed all input sent at or before this has
        /// arrived; nil when this reply proves nothing new.
        var echoedBefore: UInt64?
        /// The keepalive's round trip, or 0 for locally consumed input.
        var rtt: UInt64
    }

    typealias AckHandler = @Sendable (Receipt) -> Void
    typealias FailureHandler = @Sendable () -> Void
    typealias KeepaliveSender = @Sendable () -> EventLoopFuture<Void>

    private struct Pending {
        let sentAt: UInt64
        /// Nil when there is no write to wait for.
        let written: EventLoopFuture<Void>?
        /// Sent only to learn that the last receipt's output has arrived.
        var isFollowUp = false
    }

    private struct State {
        /// Requests waiting for their write or their reply.
        var outstanding = 0
        /// The newest write past `maxOutstanding`.
        var queued: Pending?
        /// The newest input consumed locally while requests were outstanding.
        var consumed: UInt64?
        /// Receipts whose output isn't known to have arrived, oldest first.
        var receipts: [(sentAt: UInt64, repliedAt: UInt64)] = []
        var stopped = false
        /// Once the server has answered, a slow reply is a stall, not a
        /// server that ignores keepalives.
        var everReplied = false
    }

    /// Several seconds of typing; a stalled link shouldn't pile up more.
    private static let maxOutstanding = 32

    /// How long the first reply may take before the server is assumed to drop
    /// keepalives and the view falls back to timing. Long enough for a few
    /// lost packets on a slow link.
    private static let firstReplyTimeout: TimeAmount = .seconds(10)

    private let sendKeepalive: KeepaliveSender
    private let onAck: AckHandler
    private let onFailure: FailureHandler
    private let state = OSAllocatedUnfairLock(initialState: State())

    convenience init(client: SSHClient, onAck: @escaping AckHandler, onFailure: @escaping FailureHandler) {
        self.init(sendKeepalive: { client.keepaliveReply() }, onAck: onAck, onFailure: onFailure)
    }

    init(
        sendKeepalive: @escaping KeepaliveSender,
        onAck: @escaping AckHandler,
        onFailure: @escaping FailureHandler
    ) {
        self.sendKeepalive = sendKeepalive
        self.onAck = onAck
        self.onFailure = onFailure
    }

    static func now() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    func stop() {
        state.withLock { $0.stopped = true }
    }

    /// A write stamped `sentAt` before it was issued; `written` completes once
    /// it has left the channel.
    func noteWrite(sentAt: UInt64, written: EventLoopFuture<Void>) {
        note(Pending(sentAt: sentAt, written: written))
    }

    /// Input stamped `sentAt` has left the app in a write this probe can't
    /// see: a multiplexer pane's, on its gateway's connection.
    func noteSent(sentAt: UInt64) {
        note(Pending(sentAt: sentAt, written: nil))
    }

    private func note(_ pending: Pending) {
        let start = state.withLock { s in
            guard !s.stopped else { return false }
            guard s.outstanding < Self.maxOutstanding else {
                s.queued = pending
                return false
            }
            s.outstanding += 1
            return true
        }
        if start { probe(pending) }
    }

    /// Input stamped `sentAt` was held or consumed locally (e.g. SSH `~` / `~?`
    /// escape) and produced no wire write. Retires immediately if no earlier
    /// wire write is still unacknowledged, or with the last reply outstanding
    /// so earlier wire writes are never acknowledged prematurely.
    func noteLocalConsume(sentAt: UInt64) {
        let reportNow = state.withLock { s in
            guard !s.stopped else { return false }
            guard s.outstanding == 0 else {
                s.consumed = max(s.consumed ?? 0, sentAt)
                return false
            }
            return true
        }
        if reportNow {
            onAck(Receipt(receivedBefore: sentAt, echoedBefore: sentAt, rtt: 0))
        }
    }

    private func probe(_ pending: Pending) {
        guard let written = pending.written else {
            request(pending)
            return
        }
        written.whenComplete { [self] result in
            guard case .success = result else {
                // The channel is going away; nothing left to report.
                state.withLock {
                    $0.outstanding -= 1
                    $0.queued = nil
                }
                return
            }
            request(pending)
        }
    }

    private func request(_ pending: Pending) {
        let start = Self.now()
        let reply = sendKeepalive()
        let needsDeadline = state.withLock { !$0.everReplied }
        let timeout = needsDeadline
            ? reply.eventLoop.scheduleTask(in: Self.firstReplyTimeout) { [self] in
                let failed = state.withLock { s -> Bool in
                    guard !s.everReplied, !s.stopped else { return false }
                    s.stopped = true
                    return true
                }
                if failed { onFailure() }
            }
            : nil
        reply.whenComplete { [self] reply in
            timeout?.cancel()
            finish(pending, requestedAt: start, replied: (try? reply.get()) != nil)
        }
    }

    private func finish(_ pending: Pending, requestedAt: UInt64, replied: Bool) {
        let now = Self.now()
        guard replied else {
            // No word is coming for what is still waiting: time it instead.
            let failed = state.withLock { s in
                defer { s.stopped = true }
                return !s.stopped
            }
            if failed { onFailure() }
            return
        }
        let (receipt, next): (Receipt?, Pending?) = state.withLock { s in
            s.outstanding -= 1
            guard !s.stopped else {
                s.queued = nil
                return (nil, nil)
            }
            s.everReplied = true

            // The server answered this after everything it had received before
            // the request went out, and its output comes in order.
            let settled = s.receipts.prefix { $0.repliedAt <= requestedAt }
            var receipt = Receipt(
                receivedBefore: pending.sentAt, echoedBefore: settled.last?.sentAt, rtt: now - requestedAt)
            s.receipts.removeFirst(settled.count)

            if s.outstanding == 0, s.queued == nil, let consumed = s.consumed {
                s.consumed = nil
                receipt.receivedBefore = max(receipt.receivedBefore, consumed)
            }
            if !pending.isFollowUp || receipt.receivedBefore > pending.sentAt {
                s.receipts.append((receipt.receivedBefore, now))
            }

            var next: Pending?
            if let queued = s.queued {
                s.queued = nil
                next = queued
            } else if s.outstanding == 0, let last = s.receipts.last {
                next = Pending(sentAt: last.sentAt, written: nil, isFollowUp: true)
            }
            if next != nil { s.outstanding += 1 }
            return (receipt, next)
        }
        if let receipt { onAck(receipt) }
        if let next { probe(next) }
    }
}
