import Foundation
import LocalAuthentication
import os.log

extension Task where Failure == Error {
    /// Waits for the result, but stops as soon as the caller is cancelled.
    /// This task itself keeps running for anyone else waiting on it.
    nonisolated func valueUnlessCancelled() async throws -> Success {
        let (results, continuation) = AsyncThrowingStream<Success, Error>.makeStream()
        Task<Void, Never> {
            do {
                continuation.yield(try await value)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        for try await result in results { return result }
        throw _Concurrency.CancellationError()
    }
}

/// Manages session-based authentication for SSH and GPG keys
///
/// A session lasts until the app quits. Only `.perSession` keys have one.
///
/// Also queues concurrent prompts for the same key. Requests for a
/// `.perSession` key share the first one's result.
@MainActor
class SSHKeyAuthManager {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SSHKeyAuthManager")

    static let shared = SSHKeyAuthManager()

    /// Track in-flight authentication operations to deduplicate concurrent requests
    /// Key: key UUID, Value: continuation waiters for that key's auth result
    private var pendingAuthOperations: [UUID: [CheckedContinuation<Data, Error>]] = [:]

    /// Track the active auth task for each key
    private var activeAuthTasks: [UUID: Task<Data, Error>] = [:]

    /// The authenticated context of each `.perSession` key. Keychain items and
    /// enclave keys keep their own access control, so every later load must
    /// present the context that satisfied it, or iOS prompts again (#940).
    private var sessionContexts: [UUID: LAContext] = [:]

    private init() {}

    // MARK: - Authentication Status

    /// Check if a key needs authentication
    /// - Parameter key: The SSH key to check
    /// - Returns: true if authentication is needed
    func needsAuthentication(for key: SSHKey) -> Bool {
        needsAuthentication(for: key.id, requirement: key.authRequirement)
    }

    func needsAuthentication(for keyID: UUID, requirement: KeyAuthRequirement) -> Bool {
        switch requirement {
        case .none:
            return false
        case .perUse:
            return true
        case .perSession:
            return sessionContexts[keyID] == nil
        }
    }

    /// Record that a `.perSession` key was successfully authenticated
    /// - Parameters:
    ///   - keyID: The UUID of the authenticated key
    ///   - context: The context that authenticated it
    func recordAuthentication(for keyID: UUID, context: LAContext) {
        sessionContexts[keyID] = context
    }

    /// The authenticated context of a `.perSession` key, if it was used already.
    func sessionContext(for keyID: UUID) -> LAContext? {
        sessionContexts[keyID]
    }

    /// Clear authentication for a specific key
    /// - Parameter keyID: The UUID of the key to clear
    func clearAuthentication(for keyID: UUID) {
        sessionContexts.removeValue(forKey: keyID)
    }

    /// Clear all authentications (e.g., on app termination)
    func clearAll() {
        sessionContexts.removeAll()
    }

    // MARK: - LAContext Management

    /// A new context that always prompts on first use. It keeps the default
    /// reuse duration of zero, so a recent Touch ID device unlock never counts.
    /// - Parameter reason: The reason string to show to the user
    func createContext(reason: String) -> LAContext {
        let context = LAContext()
        context.localizedReason = reason
        return context
    }

    // MARK: - Secure Enclave Contexts

    /// Make a fresh, un-authenticated `LAContext` for a Secure Enclave key.
    /// The caller authenticates it (via `evaluateAccessControl`) and only then
    /// decides whether to cache + record the session — so a cancelled or
    /// failed prompt never marks the key authenticated (matches software
    /// keys, which record only after a successful authenticated load).
    func makeSecureEnclaveContext(for key: SSHKey, reason: String) -> LAContext? {
        guard key.authRequirement != .none else { return nil }
        if key.requiresBiometricsOnly { return .biometricsOnly(reason: reason) }
        return createContext(reason: reason)
    }

    // MARK: - Auth Deduplication

    /// Performs an authenticated key load, one at a time per key
    ///
    /// Concurrent requests for a `.perSession` key share the first one's result.
    /// Each request for a `.perUse` key waits its turn, then prompts itself.
    ///
    /// - Parameters:
    ///   - keyID: The key to load
    ///   - requirement: The key's authentication requirement
    ///   - cancellable: Whether cancelling the request that prompts also
    ///     cancels `loader`. Requests sharing it then start over.
    ///   - loader: A closure that performs the actual authenticated load
    /// - Returns: The loaded key data
    /// - Throws: Error if auth fails or is cancelled
    func loadWithDeduplication(
        keyID: UUID,
        requirement: KeyAuthRequirement,
        cancellable: Bool = false,
        loader: @escaping () async throws -> Data
    ) async throws -> Data {
        while let existingTask = activeAuthTasks[keyID] {
            Self.logger.info("Auth already in progress for key \(keyID.uuidString), waiting for result")
            if requirement == .perSession {
                do { return try await existingTask.valueUnlessCancelled() } catch is CancellationError {}
            } else {
                _ = try? await existingTask.valueUnlessCancelled()
            }
            // The connection may have gone away while it waited.
            try Task.checkCancellation()
        }

        // Create the dedup Task. The entry must live as long as the *shared*
        // Task body runs — NOT just as long as one awaiter is parked on it.
        // If we removed the entry on the creator's cancellation, a new caller
        // arriving while the inner Keychain/biometric work is still in flight
        // would see no entry and start a duplicate prompt for the same key.
        // Tie removal to the Task's own completion via the body itself, so
        // every awaiter (creator + later subscribers) shares one prompt.
        let task = Task<Data, Error> { @MainActor [weak self] in
            // Before the result is published, so a `.perUse` waiter never
            // finds this finished task again.
            defer { self?.activeAuthTasks.removeValue(forKey: keyID) }
            do {
                return try await loader()
            } catch {
                try Task.checkCancellation()
                throw error
            }
        }

        // The Task body runs on the main actor too, so it can't start, or
        // remove this entry, until we yield below.
        activeAuthTasks[keyID] = task
        Self.logger.info("Starting auth operation for key \(keyID.uuidString)")

        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                if cancellable { task.cancel() }
            }
            Self.logger.info("Auth operation completed successfully for key \(keyID.uuidString)")
            return result
        } catch {
            // Do NOT remove the dict entry here. The Task body's own `defer`
            // removes it exactly once, when the underlying work finishes.
            Self.logger.info("Auth operation failed for key \(keyID.uuidString): \(error.localizedDescription)")
            throw error
        }
    }

    /// Check if an auth operation is currently in progress for a key
    func isAuthInProgress(for keyID: UUID) -> Bool {
        return activeAuthTasks[keyID] != nil
    }

    // MARK: - Biometric Availability

    /// Check if biometric authentication is available
    var isBiometricAvailable: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// Get the type of biometric authentication available
    var biometricType: LABiometryType {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType
    }

    /// Human-readable name for the available biometric type
    var biometricTypeName: String {
        switch biometricType {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        case .opticID:
            return "Optic ID"
        case .none:
            return "Passcode"
        @unknown default:
            return "Biometric"
        }
    }

    /// SF Symbol name for the available biometric type
    var biometricIconName: String {
        switch biometricType {
        case .faceID:
            return "faceid"
        case .touchID:
            return "touchid"
        case .opticID:
            return "opticid"
        case .none:
            return "lock"
        @unknown default:
            return "lock"
        }
    }
}
