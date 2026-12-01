//
//  TSSHAgentBridge.swift
//  rootshell
//
//  Bridges Go agent callbacks to SSHAgentManager on MainActor.
//  Go goroutines call this synchronously via gomobile; the bridge
//  dispatches to MainActor and blocks the goroutine until complete.
//

import Citadel
import Foundation
import NIOCore
import NIOFoundationCompat
import os
import OSLog
#if CHINA_BUILD || targetEnvironment(macCatalyst)
@preconcurrency import TrzszSSH
#else
@preconcurrency import TsshKit
#endif

/// Bridges Go's `AgentCallback` interface to Swift's `SSHAgentManager`.
///
/// Go's `agent.ServeAgent` calls `ListIdentities()` and `SignData()` from
/// per-channel goroutines. These methods block the goroutine using a
/// `DispatchSemaphore` while async MainActor work completes. This is safe
/// because gomobile calls always originate from background goroutine threads,
/// never the main thread.
///
/// Background-suspension safety: while the app is backgrounded the goroutine
/// MUST NOT park on the semaphore — a wedged goroutine holding Go-side mutexes
/// can make later Swift calls into Go stall. Both entry points refuse fast on
/// background, and `cancelInFlightTasks()` denies and wakes any goroutine
/// already parked, even while its Task still awaits an approval sheet.
nonisolated final class TrzszAgentBridge: NSObject, IosbridgeAgentCallbackProtocol, @unchecked Sendable {

    private struct InFlight: Sendable {
        let task: Task<Void, Never>
        let deny: @Sendable () -> Void
    }

    private struct State: Sendable {
        var requests: [UUID: InFlight] = [:]
        /// Set by `close()`; later requests are denied without parking.
        var closed = false
    }

    private let agentManager: SSHAgentManager

    /// In-flight requests spawned by `listIdentities`/`sign`. Tracked so
    /// `cancelInFlightTasks()` (called on app background) can cancel each Task
    /// and wake its goroutine before the Go side accumulates back-pressure.
    private nonisolated let state = OSAllocatedUnfairLock(initialState: State())

    private nonisolated static let logger = Logger(
        subsystem: "com.kk2.rootshell",
        category: "TrzszAgentBridge"
    )

    /// Upper bound on goroutine parking time. It covers the approval sheet and
    /// Face ID, so it must leave room for a person to respond (#802).
    private static let waitTimeoutSeconds: Double = 120

    private nonisolated static var shouldDenyForLifecycle: Bool {
        Ghostty.isAppBackgroundedAtomic
    }

    private nonisolated static var lifecycleDenyMessage: String {
        "app backgrounded"
    }

    init(agentManager: SSHAgentManager) {
        self.agentManager = agentManager
        super.init()
    }

    /// Cancel all in-flight requests. Called on app background.
    /// Each parked goroutine is denied and woken at once; the cancelled Task's
    /// later result is dropped.
    nonisolated func cancelInFlightTasks() {
        drain(closing: false)
    }

    /// Cancel all in-flight requests and deny any that arrive later. Called on
    /// session end, before the transport stops delivering callbacks.
    nonisolated func close() {
        drain(closing: true)
    }

    private nonisolated func drain(closing: Bool) {
        let requests = state.withLock { state -> [InFlight] in
            if closing { state.closed = true }
            let values = Array(state.requests.values)
            state.requests.removeAll()
            return values
        }
        for request in requests {
            request.task.cancel()
            request.deny()
        }
    }

    // MARK: - IosbridgeAgentCallbackProtocol
    //
    // ObjC: - (NSString* _Nonnull)listIdentities:(NSError**)error
    // Returns _Nonnull so Swift imports with NSErrorPointer (can't use throws).
    //
    // ObjC: - (NSData* _Nullable)signData:(NSData*)pub data:(NSData*)data flags:(int32_t)f error:(NSError**)error
    // Returns _Nullable so Swift imports as throws.

    func listIdentities(_ error: NSErrorPointer) -> String {
        // Refuse fast while backgrounded — never let the goroutine park while
        // the user cannot answer an approval sheet.
        if Self.shouldDenyForLifecycle {
            let message = Self.lifecycleDenyMessage
            Self.logger.info("listIdentities denied: \(message)")
            error?.pointee = Self.deniedError(message: message)
            return "[]"
        }

        let manager = self.agentManager
        let outcome = parkUntilDone(label: "listIdentities") { () async throws -> String in
            let identities = try await manager.listIdentities()
            var jsonArray: [[String: String]] = []
            for identity in identities {
                var blob = identity.publicKeyBlob
                let blobData = blob.readData(length: blob.readableBytes) ?? Data()
                jsonArray.append([
                    "blob": blobData.base64EncodedString(),
                    "comment": identity.comment,
                ])
            }
            let jsonData = try JSONSerialization.data(withJSONObject: jsonArray)
            return String(data: jsonData, encoding: .utf8) ?? "[]"
        }

        switch outcome {
        case .success(let result):
            Self.logger.info("Listed \(result.count) bytes of identity JSON")
            return result
        case .failure(let err):
            error?.pointee = err
            return "[]"
        }
    }

    func sign(_ publicKeyBlob: Data?, data: Data?, flags: Int32) throws -> Data {
        guard let publicKeyBlob, let data else {
            throw Self.deniedError(message: "nil parameters in signData")
        }

        // Refuse fast while backgrounded — never let the goroutine park, and
        // never trigger an approval sheet the user cannot answer.
        if Self.shouldDenyForLifecycle {
            let message = Self.lifecycleDenyMessage
            Self.logger.info("sign denied: \(message)")
            throw Self.deniedError(message: message)
        }

        let manager = self.agentManager
        let outcome = parkUntilDone(label: "sign") { () async throws -> Data in
            let sigBuffer = try await manager.sign(
                publicKeyBlob: ByteBuffer(data: publicKeyBlob),
                data: ByteBuffer(data: data),
                flags: UInt32(bitPattern: flags)
            )
            guard var sigBuffer, let sig = sigBuffer.readData(length: sigBuffer.readableBytes) else {
                throw Self.deniedError(message: "signing denied or no matching key")
            }
            return sig
        }

        let sig = try outcome.get()
        Self.logger.info("Signed data successfully (\(sig.count) bytes)")
        return sig
    }

    // MARK: - Helpers

    /// Runs `operation` on the main actor and parks the calling goroutine
    /// until it finishes, the wait times out, or `cancelInFlightTasks()`
    /// denies it. The first of those to land decides the outcome.
    private func parkUntilDone<Value: Sendable>(
        label: String,
        _ operation: @escaping @MainActor @Sendable () async throws -> Value
    ) -> Result<Value, NSError> {
        let outcome = OSAllocatedUnfairLock<Result<Value, NSError>?>(initialState: nil)
        let semaphore = DispatchSemaphore(value: 0)
        @discardableResult
        @Sendable func finish(_ result: Result<Value, NSError>) -> Bool {
            let first = outcome.withLock { current -> Bool in
                guard current == nil else { return false }
                current = result
                return true
            }
            if first { semaphore.signal() }
            return first
        }

        // Start and register under the lock `drain` takes, so a background
        // cancel or session close either finds this request or is seen here.
        let requestID = UUID()
        let task = state.withLock { state -> Task<Void, Never>? in
            if state.closed || Self.shouldDenyForLifecycle { return nil }
            let task = Task { @MainActor in
                // The app may have backgrounded before this Task ran.
                // Auto-deny rather than fire UI prompts.
                if Ghostty.isAppBackgrounded || Task.isCancelled {
                    finish(.failure(Self.deniedError(message: "cancelled or backgrounded")))
                    return
                }
                do {
                    finish(.success(try await operation()))
                } catch {
                    finish(.failure(error as NSError))
                }
            }
            state.requests[requestID] = InFlight(task: task, deny: {
                finish(.failure(Self.deniedError(message: "cancelled or backgrounded")))
            })
            return task
        }
        guard let task else {
            return .failure(Self.deniedError(message: "session closed or app backgrounded"))
        }
        defer { state.withLock { _ = $0.requests.removeValue(forKey: requestID) } }

        if semaphore.wait(timeout: .now() + Self.waitTimeoutSeconds) == .timedOut {
            task.cancel()
            if finish(.failure(Self.deniedError(message: "timed out"))) {
                Self.logger.warning("\(label, privacy: .public) timed out after \(Self.waitTimeoutSeconds)s — denying")
            }
        }
        return outcome.withLock { $0! }
    }

    private static func deniedError(message: String) -> NSError {
        NSError(
            domain: "TrzszAgentBridge",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
