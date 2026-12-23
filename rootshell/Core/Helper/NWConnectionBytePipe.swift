//
//  NWConnectionBytePipe.swift
//  rootshell
//
//  A TCP or TLS connection the system routes, as a byte pipe.
//

import Foundation
import Network
import os

nonisolated final class NWConnectionBytePipe: AsyncBytePipe, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.rootshell.nwpipe", qos: .userInitiated)

    init(host: String, port: UInt16, using parameters: NWParameters) {
        connection = NWConnection(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .https, using: parameters)
    }

    /// Connects, TLS handshake included. Fails at once with no route instead
    /// of waiting for one.
    func open() async throws {
        let opening = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
        @Sendable func finish(_ result: Result<Void, Error>) {
            opening.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }?.resume(with: result)
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: finish(.success(()))
            case .waiting(let error), .failed(let error): finish(.failure(error))
            case .cancelled: finish(.failure(CancellationError()))
            default: break
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    opening.withLock { $0 = continuation }
                    connection.start(queue: queue)
                }
            } onCancel: {
                connection.cancel()
            }
        } catch {
            connection.cancel()
            throw error
        }
    }

    /// A connection that broke reads as one that ended.
    func read(maxBytes: Int) async throws -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxBytes) { data, _, _, _ in
                continuation.resume(returning: data?.isEmpty == false ? data : nil)
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func close() async {
        connection.cancel()
    }
}
