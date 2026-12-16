//
//  SSHCancellationBoxes.swift
//  rootshell
//
//  Sendable wrappers used by withTaskCancellationHandler's @Sendable onCancel
//  closure to reach into Citadel/NIO types that aren't Sendable-by-design.
//  Both `Channel.close()` and `SSHClient.close()` dispatch the actual work
//  onto an event loop, so passing the reference across actor isolation just
//  to fire the close is safe in practice.
//
//  Used by CitadelSSHSession and SSHConnectionHelper to interrupt SSH
//  handshake/auth awaits on Swift Task cancellation. Citadel's NIO→async
//  bridge (`EventLoopFuture.get()`) does not observe Swift cancellation, so
//  the only Swift-level interrupt lever is to close the underlying channel
//  or client.
//

import Foundation
@preconcurrency import Citadel
import os
import NIOCore

/// Sendable wrapper around a NIO `Channel`. Used to close a raw TCP channel
/// from `onCancel` when the SSH handshake (`SSHClient.connect(on:settings:)`)
/// hasn't completed yet.
final class CancellationChannelBox: @unchecked Sendable {
    let channel: Channel
    init(_ channel: Channel) { self.channel = channel }
}

/// Sendable wrapper around an `SSHClient`. Closing the client cascades into
/// its session channel and any child DirectTCPIP channels, which is the only
/// way to interrupt `SSHClient.jump(to:)` mid-handshake.
final class CancellationSSHClientBox: @unchecked Sendable {
    let client: SSHClient
    init(_ client: SSHClient) { self.client = client }
}

/// Citadel retains its authentication delegate even after the handshake. Tie
/// pending unlocks to the handshake itself, not to the delegate's deinit.
nonisolated struct SSHAuthAttempt: @unchecked Sendable {
    let method: SSHAuthenticationMethod
    let lifetime: FallbackAuthLifetime?

    init(_ method: SSHAuthenticationMethod, lifetime: FallbackAuthLifetime? = nil) {
        self.method = method
        self.lifetime = lifetime
    }

    func connect(on channel: Channel, settings: SSHClientSettings) async throws -> SSHClient {
        lifetime?.observe(channel)
        return try await duringHandshake {
            try await SSHClient.connect(on: channel, settings: settings)
        }
    }

    func jump(from client: SSHClient, settings: SSHClientSettings) async throws -> SSHClient {
        // Citadel owns the child channel. Its handshake fails on teardown.
        try await duringHandshake {
            try await client.jump(to: settings)
        }
    }

    func duringHandshake<T>(_ operation: () async throws -> T) async throws -> T {
        guard let lifetime else { return try await operation() }
        defer { lifetime.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await operation()
        } onCancel: {
            lifetime.cancel()
        }
    }
}

/// NIOSSH requests one offer at a time. Cancellation and completion compete
/// for ownership of the pending promise; only the winner may resolve it.
nonisolated final class FallbackAuthLifetime: Sendable {
    private struct State {
        var cancelled = false
        var cancelPending: (@Sendable () -> Void)?
        weak var channel: Channel?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func observe(_ channel: Channel) {
        state.withLock { $0.channel = channel }
        channel.closeFuture.whenComplete { [weak self] _ in self?.cancel() }
    }

    var isActive: Bool {
        state.withLock { !$0.cancelled && ($0.channel?.isActive ?? true) }
    }

    func cancel() {
        let cancel = state.withLock { state in
            state.cancelled = true
            defer { state.cancelPending = nil }
            return state.cancelPending
        }
        cancel?()
    }

    func load(
        on loop: EventLoop, _ loader: @escaping MultiKeyAuthDelegate.FallbackLoader
    ) -> EventLoopFuture<SSHAuthKeyCandidate?> {
        let promise = loop.makePromise(of: SSHAuthKeyCandidate?.self)
        let started = state.withLock { state in
            guard !state.cancelled, state.cancelPending == nil else { return false }
            let task = Task { @MainActor [self] in
                let result: Result<SSHAuthKeyCandidate?, Error>
                do {
                    try Task.checkCancellation()
                    guard isActive else { throw CancellationError() }
                    result = .success(try await loader())
                } catch {
                    result = .failure(error)
                }
                loop.execute { [self] in
                    let claimed = self.state.withLock { state in
                        guard !state.cancelled else { return false }
                        state.cancelPending = nil
                        return true
                    }
                    if claimed { promise.completeWith(result) }
                }
            }
            state.cancelPending = {
                task.cancel()
                promise.fail(CancellationError())
            }
            return true
        }
        if !started { promise.fail(CancellationError()) }
        return promise.futureResult
    }
}
