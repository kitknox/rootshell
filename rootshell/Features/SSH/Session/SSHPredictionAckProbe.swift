//
//  SSHPredictionAckProbe.swift
//  rootshell
//
//  Reports when the SSH server has received typed input, for typing
//  prediction. Once a write that carries typed input has left the channel, a
//  keepalive global request follows it; one SSH connection is ordered, so the
//  reply means sshd has every byte written before it. At most one request is
//  in flight; writes made meanwhile are covered by the next one.
//

import Foundation
@preconcurrency import Citadel
import NIOCore
import os

nonisolated final class SSHPredictionAckProbe: Sendable {
    /// `sentBeforeNs`: CLOCK_UPTIME_RAW time of the newest covered write;
    /// `rttNs`: the keepalive's round trip, or 0 for locally consumed input.
    typealias AckHandler = @Sendable (_ sentBeforeNs: UInt64, _ rttNs: UInt64) -> Void
    typealias FailureHandler = @Sendable () -> Void
    typealias KeepaliveSender = @Sendable () -> EventLoopFuture<Void>

    private struct Pending {
        let sentAt: UInt64
        /// Nil when only locally consumed input (e.g. `~` or `~?`) is pending.
        let written: EventLoopFuture<Void>?
    }

    private struct State {
        var latest: Pending?
        var inFlight = false
        var stopped = false
        /// Once the server has answered, a slow reply is a stall, not a
        /// server that ignores keepalives.
        var everReplied = false
    }

    /// How long the first reply may take before the server is assumed to drop
    /// keepalives and the view falls back to timing.
    private static let firstReplyTimeout: TimeAmount = .seconds(5)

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
        let start: Pending? = state.withLock { s in
            guard !s.stopped else { return nil }
            guard !s.inFlight else {
                let mergedSentAt = max(s.latest?.sentAt ?? 0, sentAt)
                s.latest = Pending(sentAt: mergedSentAt, written: written)
                return nil
            }
            s.inFlight = true
            return Pending(sentAt: sentAt, written: written)
        }
        if let start { probe(start) }
    }

    /// Input stamped `sentAt` was held or consumed locally (e.g. SSH `~` / `~?`
    /// escape) and produced no wire write. Retires immediately if no earlier
    /// wire write is still unacknowledged, or right after the in-flight probe
    /// completes so earlier wire writes are never acknowledged prematurely.
    func noteLocalConsume(sentAt: UInt64) {
        let reportNow: Bool = state.withLock { s in
            guard !s.stopped else { return false }
            guard !s.inFlight else {
                let mergedSentAt = max(s.latest?.sentAt ?? 0, sentAt)
                s.latest = Pending(sentAt: mergedSentAt, written: s.latest?.written)
                return false
            }
            return true
        }
        if reportNow {
            onAck(sentAt, 0)
        }
    }

    private func probe(_ pending: Pending) {
        guard let writtenFuture = pending.written else {
            finish(sentAt: pending.sentAt, rtt: 0, replied: true, markEverReplied: false)
            return
        }
        writtenFuture.whenComplete { [self] written in
            guard case .success = written else {
                // The channel is going away; nothing left to report.
                state.withLock { $0.inFlight = false; $0.latest = nil }
                return
            }

            let needsDeadline = state.withLock { !$0.everReplied }
            let timeout = needsDeadline
                ? writtenFuture.eventLoop.scheduleTask(in: Self.firstReplyTimeout) { [self] in
                    let failed = state.withLock { s -> Bool in
                        guard !s.everReplied, !s.stopped else { return false }
                        s.stopped = true
                        return true
                    }
                    if failed { onFailure() }
                }
                : nil

            let start = Self.now()
            sendKeepalive().whenComplete { [self] reply in
                timeout?.cancel()
                finish(sentAt: pending.sentAt, rtt: Self.now() - start, replied: (try? reply.get()) != nil, markEverReplied: true)
            }
        }
    }

    private func finish(sentAt: UInt64, rtt: UInt64, replied: Bool, markEverReplied: Bool) {
        let (report, next): (Bool, Pending?) = state.withLock { s in
            let report = replied && !s.stopped
            if replied, markEverReplied { s.everReplied = true }
            guard replied, !s.stopped, let latest = s.latest else {
                s.inFlight = false
                s.latest = nil
                return (report, nil)
            }
            s.latest = nil
            return (report, latest)
        }
        if report { onAck(sentAt, rtt) }
        if let next { probe(next) }
    }
}
