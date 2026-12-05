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
    /// `rttNs`: the keepalive's round trip.
    typealias AckHandler = @Sendable (_ sentBeforeNs: UInt64, _ rttNs: UInt64) -> Void
    typealias FailureHandler = @Sendable () -> Void

    private struct Pending {
        let sentAt: UInt64
        let written: EventLoopFuture<Void>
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

    private let client: SSHClient
    private let onAck: AckHandler
    private let onFailure: FailureHandler
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(client: SSHClient, onAck: @escaping AckHandler, onFailure: @escaping FailureHandler) {
        self.client = client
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
                s.latest = Pending(sentAt: sentAt, written: written)
                return nil
            }
            s.inFlight = true
            return Pending(sentAt: sentAt, written: written)
        }
        if let start { probe(start) }
    }

    private func probe(_ pending: Pending) {
        pending.written.whenComplete { [self] written in
            guard case .success = written else {
                // The channel is going away; nothing left to report.
                state.withLock { $0.inFlight = false; $0.latest = nil }
                return
            }

            let needsDeadline = state.withLock { !$0.everReplied }
            let timeout = needsDeadline
                ? pending.written.eventLoop.scheduleTask(in: Self.firstReplyTimeout) { [self] in
                    let failed = state.withLock { s -> Bool in
                        guard !s.everReplied, !s.stopped else { return false }
                        s.stopped = true
                        return true
                    }
                    if failed { onFailure() }
                }
                : nil

            let start = Self.now()
            client.keepaliveReply().whenComplete { [self] reply in
                timeout?.cancel()
                finish(sentAt: pending.sentAt, rtt: Self.now() - start, replied: (try? reply.get()) != nil)
            }
        }
    }

    private func finish(sentAt: UInt64, rtt: UInt64, replied: Bool) {
        let (report, next): (Bool, Pending?) = state.withLock { s in
            let report = replied && !s.stopped
            if replied { s.everReplied = true }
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
