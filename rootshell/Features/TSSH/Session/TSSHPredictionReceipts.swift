//
//  TSSHPredictionReceipts.swift
//  rootshell
//
//  Tells typing prediction when a tssh server has had typed input, from the
//  transport's own heartbeat. Over KCP the heartbeat shares one ordered
//  stream with the terminal, so an answered one means the server has all
//  that was written before it was sent. The next goes out only after that
//  answer, so its own answer means the output in between, the echo included,
//  has arrived. One a second: too slow to judge typing on a fast link, which
//  is left to timing.
//

import Foundation

@MainActor
final class TSSHPredictionReceipts {
    /// A write returns once Go has taken it, just ahead of its reaching the
    /// stream, so a heartbeat vouches for what was written this long before.
    private static let sendMargin: UInt64 = 50_000_000
    private static let pollInterval: Duration = .milliseconds(100)

    /// When the newest answered heartbeat was sent (CLOCK_UPTIME_RAW), or nil
    /// once there is no transport to ask.
    private let lastAnswered: @MainActor () async -> UInt64?
    private let onReceived: @MainActor (_ sentBefore: UInt64) -> Void
    private let onEchoed: @MainActor (_ sentBefore: UInt64) -> Void
    /// Typed input not yet proven, and when it was written.
    private var inputs: [(sentAt: UInt64, writtenAt: UInt64)] = []
    /// The newest input the last answered heartbeat vouches for.
    private var received: UInt64 = 0
    private var answered: UInt64 = 0
    private var task: Task<Void, Never>?

    init(
        lastAnswered: @escaping @MainActor () async -> UInt64?,
        onReceived: @escaping @MainActor (_ sentBefore: UInt64) -> Void,
        onEchoed: @escaping @MainActor (_ sentBefore: UInt64) -> Void
    ) {
        self.lastAnswered = lastAnswered
        self.onReceived = onReceived
        self.onEchoed = onEchoed
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Input typed at `sentAt` was written at `writtenAt`: follow the
    /// heartbeat until its echo is due.
    func noteInput(sentAt: UInt64, writtenAt: UInt64) {
        inputs.append((sentAt, writtenAt))
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled, let self {
                guard await self.advance() else { break }
                try? await Task.sleep(for: Self.pollInterval)
            }
            guard !Task.isCancelled else { return }
            self?.task = nil
        }
    }

    /// Returns whether there is still input to follow.
    private func advance() async -> Bool {
        guard let latest = await lastAnswered(), !Task.isCancelled else { return false }
        // The same heartbeat read again moves by the clocks' rounding.
        guard latest > answered + 10_000_000 else { return true }
        answered = latest
        // It went out after the last one was answered, so its own answer
        // came behind the output for all the last one vouched for.
        if received > 0 {
            onEchoed(received)
            inputs.removeAll { $0.sentAt <= received }
            received = 0
        }
        if let newest = inputs.filter({ $0.writtenAt + Self.sendMargin <= latest }).map(\.sentAt).max() {
            received = newest
            onReceived(newest)
        }
        return !inputs.isEmpty
    }
}
