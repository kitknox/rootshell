//
//  RexSavedHostDiscovery.swift
//  rootshell
//

import Foundation

nonisolated struct DiscoveryOutputTooLarge: Error {}

@MainActor
enum RexSavedHostDiscovery {
    typealias CommandRunner = @MainActor @Sendable (String, TimeInterval) async throws -> String

    private enum Probe {
        case directory(RexServerKind)
        case host(Int, RexDiscoveryHost)

        func command(nonce: String, skipCaptures: Bool) -> String {
            switch self {
            case .directory(let kind):
                RexDiscoveryCommand.directory(kind, nonce: nonce)
            case .host(_, let host):
                RexDiscoveryCommand.savedHost(host, nonce: nonce, skipCaptures: skipCaptures)
            }
        }
    }

    /// Directories, socket probes and overflow retries share one deadline.
    /// Finish the stream independently of the workers because a local helper
    /// or SSH read may ignore cancellation. A task group would wait for it.
    static func discover(
        output: String, nonce: String, defaults: [RexSessionInfo], skipCaptures: Bool,
        limit: Int, timeout: Duration = .seconds(3), run: @escaping CommandRunner
    ) async -> [RexSessionInfo] {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var pending = RexServerKind.allCases.compactMap { kind -> Probe? in
            let tag = RexDiscoveryCommand.tag(kind, nonce)
            return output.contains("::REX_CLI_\(tag)::") ? .directory(kind) : nil
        }
        guard !pending.isEmpty else { return [] }

        let sockets = Set(defaults.compactMap(\.socketPath))
        let (replies, sink) = AsyncStream<(Int, String?)>.makeStream()
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            sink.finish()
        }
        var workers: [Int: Task<Void, Never>] = [:]
        defer {
            sink.finish()
            timer.cancel()
            for worker in workers.values { worker.cancel() }
        }

        var results = RexSavedSessions(defaults: defaults, limit: limit)
        var iterator = replies.makeAsyncIterator()
        var next = 0
        while !Task.isCancelled {
            while next < pending.count, workers.count < 4, ContinuousClock.now < deadline {
                let id = next
                let job = pending[id]
                next += 1
                workers[id] = Task {
                    @MainActor func execute(skipCaptures: Bool) async throws -> String {
                        try Task.checkCancellation()
                        let command = job.command(nonce: nonce, skipCaptures: skipCaptures)
                        let remaining = ContinuousClock.now.duration(to: deadline) / .seconds(1)
                        // A nonpositive helper timeout disables its timer.
                        guard remaining > 0 else { throw CancellationError() }
                        return try await run(command, remaining)
                    }
                    let reply: String?
                    do {
                        reply = try await execute(skipCaptures: skipCaptures)
                    } catch is DiscoveryOutputTooLarge where !skipCaptures {
                        if case .host = job {
                            reply = try? await execute(skipCaptures: true)
                        } else {
                            reply = nil
                        }
                    } catch {
                        reply = nil
                    }
                    if ContinuousClock.now < deadline { sink.yield((id, reply)) }
                }
            }
            guard !workers.isEmpty, let (id, reply) = await iterator.next() else { break }
            workers[id] = nil
            guard let reply else { continue }
            switch pending[id] {
            case .directory(let kind):
                let hosts = RexDiscoveryParser.hosts(output: reply, nonce: nonce)
                for (index, host) in hosts.enumerated() where host.kind == kind {
                    guard let first = host.paths.first, !sockets.contains(first) else { continue }
                    pending.append(.host(index, host))
                }
            case .host(let index, let host):
                results.insert(host, index: index, reply: reply, nonce: nonce)
            }
        }
        return results.sessions
    }
}

/// Charge unique servers in directory order. Keep session lists ahead of
/// previews, which can be discarded locally without a second round trip.
nonisolated struct RexSavedSessions {
    private struct Batch {
        let index: Int
        let metadataBytes: Int
        let sessions: [RexSessionInfo]
    }

    private let defaults: [RexSessionInfo]
    private let limit: Int
    private var batches: [Batch] = []

    init(defaults: [RexSessionInfo], limit: Int) {
        self.defaults = defaults
        self.limit = limit
    }

    /// Only budget after all alias choices are final. An earlier directory
    /// entry can replace a large reply with a much smaller one.
    var sessions: [RexSessionInfo] {
        var remaining = limit
        var rows: [RexSessionInfo] = []
        for batch in batches where batch.metadataBytes <= remaining {
            remaining -= batch.metadataBytes
            rows.append(contentsOf: batch.sessions)
        }
        for i in rows.indices {
            guard let preview = rows[i].capturedContent else { continue }
            if preview.utf8.count <= remaining {
                remaining -= preview.utf8.count
            } else {
                rows[i].capturedContent = nil
            }
        }
        return rows
    }

    mutating func insert(_ host: RexDiscoveryHost, index: Int, reply: String, nonce: String) {
        let rows = RexDiscoveryParser.server(reply, nonce: nonce, kind: host.kind, host: host)
        guard let first = rows.first else { return }
        guard !defaults.contains(where: first.sameServer) else { return }
        func precedes(_ batch: Batch) -> Bool {
            let kind = batch.sessions[0].kind
            return kind == host.kind ? batch.index < index : kind == .rootplex
        }
        if let alias = batches.firstIndex(where: { first.sameServer(as: $0.sessions[0]) }) {
            guard !precedes(batches[alias]) else { return }
            batches.remove(at: alias)
        }
        let previews = rows.reduce(0) { $0 + ($1.capturedContent?.utf8.count ?? 0) }
        let batch = Batch(index: index, metadataBytes: max(0, reply.utf8.count - previews), sessions: rows)
        let position = batches.firstIndex { !precedes($0) } ?? batches.endIndex
        batches.insert(batch, at: position)
    }
}
