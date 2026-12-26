import Foundation
import LocalAuthentication
import os.log

/// Manages SSH passwords stored in the Keychain
@MainActor
@Observable
class SSHPasswordManager {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SSHPasswordManager")

    static let shared = SSHPasswordManager()

    private let lastUsedDates = SSHPasswordLastUsedDates(defaults: .standard)

    // MARK: - Published Properties

    /// All saved password metadata (actual passwords stored in Keychain)
    private(set) var savedPasswords: [SSHSavedPassword] = []

    /// Default storage level for new passwords
    var defaultStorageLevel: KeyStorageLevel {
        didSet {
            guard !isReloading else { return }
            SettingsStore.shared.set(Settings.Connections.passwordDefaultStorageLevel, defaultStorageLevel)
        }
    }

    /// Default auth requirement for new passwords
    var defaultAuthRequirement: KeyAuthRequirement {
        didSet {
            guard !isReloading else { return }
            SettingsStore.shared.set(Settings.Connections.passwordDefaultAuthRequirement, defaultAuthRequirement)
        }
    }

    @ObservationIgnored private var isReloading = false

    // MARK: - Session-based Auth Cache

    /// Tracks passwords that have been authenticated this session (for .perSession requirement)
    private var sessionAuthenticatedPasswords: Set<UUID> = []

    private let keychainManager: KeychainManager

    private init() {
        self.keychainManager = KeychainManager.shared
        self.defaultStorageLevel = SettingsStore.shared.get(Settings.Connections.passwordDefaultStorageLevel)
        self.defaultAuthRequirement = SettingsStore.shared.get(Settings.Connections.passwordDefaultAuthRequirement)

        // Load saved passwords from Keychain
        loadPasswords()

        SettingsRefreshHub.shared.register(keys: [
            Settings.Connections.passwordDefaultStorageLevel.name,
            Settings.Connections.passwordDefaultAuthRequirement.name,
        ]) { [weak self] keys in self?.reload(keys: keys) }
    }

    private func reload(keys: Set<String>) {
        isReloading = true
        defer { isReloading = false }
        if keys.contains(Settings.Connections.passwordDefaultStorageLevel.name) {
            defaultStorageLevel = SettingsStore.shared.get(Settings.Connections.passwordDefaultStorageLevel)
        }
        if keys.contains(Settings.Connections.passwordDefaultAuthRequirement.name) {
            defaultAuthRequirement = SettingsStore.shared.get(Settings.Connections.passwordDefaultAuthRequirement)
        }
    }

    // MARK: - Public Methods

    /// Saves a new SSH password
    /// - Parameters:
    ///   - password: The password string
    ///   - host: The hostname or IP
    ///   - port: The port (default: 22)
    ///   - username: The username
    ///   - storageLevel: Storage level (defaults to app-wide setting)
    ///   - authRequirement: Auth requirement (defaults to app-wide setting)
    /// - Returns: The saved password metadata
    /// - Throws: Error if save fails
    @discardableResult
    func savePassword(
        _ password: String,
        host: String,
        port: Int = 22,
        username: String,
        storageLevel: KeyStorageLevel? = nil,
        authRequirement: KeyAuthRequirement? = nil,
        refreshVPNProfiles: Bool = true
    ) throws -> SSHSavedPassword {
        let effectiveStorageLevel = storageLevel ?? defaultStorageLevel
        let effectiveAuthRequirement = authRequirement ?? defaultAuthRequirement
        let connectionKey = SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username)

        Self.logger.info("Saving password for \(connectionKey)")

        if let existingIndex = savedPasswords.passwordIndex(for: connectionKey, storageLevel: storageLevel) {
            // No-op when the stored password is unchanged. A routine reconnect
            // re-asserts the same password; re-writing the synchronizable
            // Keychain item would overwrite a deletion that propagated from
            // another device (iCloud Keychain is last-writer-wins). We only
            // skip when we can verify equality WITHOUT prompting — for an
            // auth-gated entry we can't read non-interactively, so we fall
            // through and honor the write (a genuine change must not be lost).
            if let stored = currentStoredPasswordWithoutPrompt(savedPasswords[existingIndex]),
               stored == password {
                Self.logger.info("Password for \(connectionKey) unchanged — skipping Keychain write")
                return savedPasswords[existingIndex]
            }

            // Update existing
            Self.logger.info("Updating existing password for \(connectionKey)")
            try keychainManager.updateSSHPassword(password, item: savedPasswords[existingIndex].keychainItem)

            // Update metadata
            savedPasswords[existingIndex].lastModifiedDate = Date()
            try savePasswordMetadata(savedPasswords[existingIndex])
            if refreshVPNProfiles {
                ConnectionProfileManager.shared.refreshVPNSharedProfiles()
            }

            return savedPasswords[existingIndex]
        }

        // Create new password entry
        let savedPassword = SSHSavedPassword(
            host: host,
            port: port,
            username: username,
            storageLevel: effectiveStorageLevel,
            authRequirement: effectiveAuthRequirement
        )

        try keychainManager.createSSHPassword(password, entry: savedPassword)

        // Add to in-memory list
        savedPasswords.append(savedPassword)
        if refreshVPNProfiles {
            // A protected local item can now hide a readable synced one.
            ConnectionProfileManager.shared.refreshVPNSharedProfiles(changedPasswords: [connectionKey])
        }

        Self.logger.info("Saved password for \(connectionKey)")

        return savedPassword
    }

    /// Loads a password from the Keychain
    /// - Parameters:
    ///   - host: The hostname or IP
    ///   - port: The port (default: 22)
    ///   - username: The username
    /// - Returns: The password string
    /// - Throws: Error if load fails or authentication is cancelled
    func loadPassword(host: String, port: Int = 22, username: String, batchMode: Bool = false) async throws -> String {
        let connectionKey = SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username)
        return try await loadPassword(connectionKey: connectionKey, batchMode: batchMode)
    }

    /// Loads a password from the Keychain using connection key
    /// - Parameter connectionKey: The connection key
    /// - Returns: The password string
    /// - Throws: Error if load fails or authentication is cancelled
    func loadPassword(connectionKey: String, batchMode: Bool = false) async throws -> String {
        Self.logger.info("Loading password for \(connectionKey)")

        guard let index = savedPasswords.passwordIndex(for: connectionKey) else {
            throw PasswordError.notFound
        }

        let entry = savedPasswords[index]
        if batchMode {
            guard let password = batchPassword(entry) else {
                throw PasswordError.authenticationFailed
            }
            return password
        }
        return try loadPassword(id: entry.id)
    }

    func loadPassword(id: UUID) throws -> String {
        guard let savedPassword = savedPasswords.first(where: { $0.id == id }) else {
            throw PasswordError.notFound
        }
        // Check if authentication is needed
        let needsAuth = needsAuthentication(for: savedPassword)
        Self.logger.info("Needs authentication: \(needsAuth) (requirement: \(savedPassword.authRequirement.rawValue))")

        let context: LAContext?
        if needsAuth {
            context = createContext(for: savedPassword)
        } else {
            context = nil
        }

        do {
            let password = try keychainManager.loadSSHPassword(
                savedPassword.keychainItem, context: context
            )

            // Record successful authentication for perSession
            if savedPassword.authRequirement == .perSession {
                sessionAuthenticatedPasswords.insert(savedPassword.id)
            }

            // Update last used date — DEVICE-LOCAL ONLY. We deliberately do
            // not call `savePasswordMetadata` here: re-writing the
            // synchronizable Keychain metadata on every connect would
            // resurrect a password the user deleted on another device (iCloud
            // Keychain is last-writer-wins, so a write after a delete wins).
            if let index = savedPasswords.firstIndex(where: { $0.id == savedPassword.id }) {
                let now = Date()
                savedPasswords[index].lastUsedDate = now
                lastUsedDates.set(now, for: savedPassword.id)
            }

            return password
        } catch let error as KeychainManager.KeychainError {
            switch error {
            case .authenticationCancelled:
                throw PasswordError.authenticationCancelled
            case .authenticationFailed:
                throw PasswordError.authenticationFailed
            case .itemNotFound:
                throw PasswordError.notFound
            default:
                throw PasswordError.keychainError(error)
            }
        }
    }

    private func batchPassword(_ entry: SSHSavedPassword) -> String? {
        guard !needsAuthentication(for: entry) else { return nil }
        return currentStoredPasswordWithoutPrompt(entry)
    }

    func canUseInBatch(_ entry: SSHSavedPassword) -> Bool {
        batchPassword(entry) != nil
    }

    /// Checks if a password exists for the given connection
    /// - Parameters:
    ///   - host: The hostname or IP
    ///   - port: The port (default: 22)
    ///   - username: The username
    /// - Returns: true if a password is saved
    func hasPassword(host: String, port: Int = 22, username: String) -> Bool {
        findPassword(host: host, port: port, username: username) != nil
    }

    /// Checks if a password exists for the given connection key
    /// - Parameter connectionKey: The connection key
    /// - Returns: true if a password is saved
    func hasPassword(connectionKey: String) -> Bool {
        savedPasswords.contains(where: { $0.connectionKey == connectionKey })
    }

    /// Finds saved password metadata for a connection
    /// - Parameters:
    ///   - host: The hostname or IP
    ///   - port: The port (default: 22)
    ///   - username: The username
    /// - Returns: The saved password metadata if found
    func findPassword(host: String, port: Int = 22, username: String) -> SSHSavedPassword? {
        let connectionKey = SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username)
        return savedPasswords.passwordIndex(for: connectionKey).map { savedPasswords[$0] }
    }

    /// Deletes a saved password
    /// - Parameter connectionKey: The connection key to delete
    /// - Throws: Error if deletion fails
    func deletePassword(connectionKey: String) throws {
        guard let index = savedPasswords.passwordIndex(for: connectionKey) else {
            throw PasswordError.notFound
        }
        try deletePassword(entry: savedPasswords[index])
    }

    private func deletePassword(entry: SSHSavedPassword) throws {
        let connectionKey = entry.connectionKey
        Self.logger.info("Deleting password for \(connectionKey)")

        // Delete from Keychain
        try keychainManager.deleteSSHPassword(entry.keychainItem)
        try keychainManager.deleteSSHPasswordMetadata(entry.keychainItem)

        // Remove from in-memory list
        savedPasswords.removeAll(where: { $0.id == entry.id })

        // Drop the device-local last-used timestamp.
        lastUsedDates.set(nil, for: entry.id)

        // Clear session auth
        sessionAuthenticatedPasswords.remove(entry.id)

        // Clear any legacy inline copies as well.
        ConnectionProfileManager.shared.stripInlinePassword(forConnectionKey: connectionKey)
        ConnectionProfileManager.shared.refreshVPNSharedProfiles(changedPasswords: [connectionKey])

        Self.logger.info("Deleted password for \(connectionKey)")
    }

    /// Deletes a saved password by ID
    /// - Parameter id: The password entry ID
    /// - Throws: Error if deletion fails
    func deletePassword(id: UUID) throws {
        guard let savedPassword = savedPasswords.first(where: { $0.id == id }) else {
            throw PasswordError.notFound
        }
        try deletePassword(entry: savedPassword)
    }

    /// Refreshes the password list from Keychain.
    /// Fire-and-forget: runs `SecItemCopyMatching` off the main actor so a
    /// slow securityd cannot block the FrontBoard scene-update transaction
    /// during foreground resume.
    func refreshPasswords() {
        Task {
            let start = CFAbsoluteTimeGetCurrent()
            LifecycleDebugLogger.shared.checkpoint("SSHPwd.refresh.start")
            await refreshPasswordsAsync()
            LifecycleDebugLogger.shared.checkpoint("SSHPwd.refresh.complete",
                ms: (CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
    }

    /// Awaitable variant of `refreshPasswords()` for callers that want to know
    /// when the refresh has applied.
    ///
    /// `shouldApply` is an optional pre-apply guard called after the
    /// detached Keychain read returns, just before the `@Published
    /// savedPasswords` mutation. Lifecycle callers pass a `LifecycleEpoch`
    /// check so a backgrounding that lands during the Keychain read aborts
    /// the apply instead of publishing onto a backgrounded scene. Returning
    /// `false` leaves `savedPasswords` unchanged; the next refresh after the
    /// real foreground resume will pick up the latest Keychain state.
    func refreshPasswordsAsync(shouldApply: (@MainActor () -> Bool)? = nil) async {
        let oldSnapshot = savedPasswords
        let oldKeys = Set(oldSnapshot.map { $0.keychainItem })

        let loaded = await Task.detached(priority: .utility) {
            Self.loadPasswordsFromKeychain()
        }.value

        // A failed scan is not evidence that the user deleted their passwords.
        guard let loaded else { return }

        // Stale-result guard: if the user (or another refresh) mutated
        // `savedPasswords` while our Keychain read was in flight, do not
        // overwrite the newer state with our background snapshot.
        guard savedPasswords == oldSnapshot else {
            Self.logger.info("Skipping refreshPasswords apply: savedPasswords mutated during background read")
            return
        }

        // Caller-provided lifecycle guard — checked AFTER the await but
        // BEFORE the @Published mutation, closing the residual race that the
        // pre-await wrapper at the call site cannot cover.
        if let shouldApply, !shouldApply() {
            LifecycleDebugLogger.shared.checkpoint("SSHPwd.refresh.applySkipped", ms: nil, [
                ("reason", "guardFalseAfterRead"),
            ])
            return
        }

        savedPasswords = loaded
        lastUsedDates.apply(to: &savedPasswords)
        let newKeys = Set(savedPasswords.map { $0.keychainItem })
        if oldKeys != newKeys {
            Self.logger.info("SSH passwords refreshed: \(self.savedPasswords.count) passwords")
            ConnectionProfileManager.shared.refreshVPNSharedProfiles(
                changedPasswords: Set(oldKeys.symmetricDifference(newKeys).map(\.connectionKey))
            )
        }
    }

    /// Clears the session authentication cache
    func clearSessionAuthentication() {
        sessionAuthenticatedPasswords.removeAll()
        Self.logger.info("Cleared session authentication cache")
    }

    // MARK: - Private Methods

    private func loadPasswords() {
        guard let loaded = Self.loadPasswordsFromKeychain() else { return }
        savedPasswords = loaded
        lastUsedDates.apply(to: &savedPasswords)
    }

    /// Pure Keychain read for password metadata. Safe to invoke from any
    /// thread; caller is responsible for applying results on the main actor.
    private nonisolated static func loadPasswordsFromKeychain() -> [SSHSavedPassword]? {
        let km = KeychainManager.shared
        var passwords: [SSHSavedPassword] = []

        do {
            for item in try km.listSSHPasswordItems() {
                do {
                    let data = try km.loadSSHPasswordMetadata(item)
                    let password = try JSONDecoder().decode(SSHSavedPassword.self, from: data)
                    guard password.keychainItem == item else { continue }
                    passwords.append(password)
                } catch KeychainManager.KeychainError.itemNotFound {
                    // Metadata disappeared between enumeration and the individual read.
                    continue
                } catch is DecodingError {
                    logger.warning("Skipping malformed SSH password metadata")
                }
            }
        } catch {
            logger.warning("Failed to discover SSH passwords: \(error.localizedDescription)")
            return nil
        }

        logger.info("Loaded \(passwords.count) SSH passwords from Keychain")
        return passwords.sorted { $0.lastModifiedDate > $1.lastModifiedDate }
    }

    private func savePasswordMetadata(_ password: SSHSavedPassword) throws {
        let data = try JSONEncoder().encode(password)

        // Skip the write when the stored metadata is byte-identical. Avoids
        // re-touching the synchronizable Keychain item on no-op saves, which
        // would resurrect a password deleted on another device.
        if let existing = try? keychainManager.loadSSHPasswordMetadata(password.keychainItem),
           existing == data {
            return
        }

        // Try update first, fall back to save if not found
        do {
            try keychainManager.updateSSHPasswordMetadata(data, item: password.keychainItem)
        } catch KeychainManager.KeychainError.itemNotFound {
            try keychainManager.saveSSHPasswordMetadata(
                data,
                connectionKey: password.connectionKey,
                storageLevel: password.storageLevel
            )
        }
    }

    /// Reads the currently-stored password WITHOUT presenting authentication
    /// UI. Returns `nil` when the value can't be read non-interactively (an
    /// auth-gated item under `.perUse`/`.perSession`) or doesn't exist. Used by
    /// `savePassword` to detect a no-op save without prompting on a reconnect.
    private func currentStoredPasswordWithoutPrompt(_ entry: SSHSavedPassword) -> String? {
        let context = LAContext()
        context.interactionNotAllowed = true
        return try? keychainManager.loadSSHPassword(
            entry.keychainItem, context: context
        )
    }

    private func needsAuthentication(for password: SSHSavedPassword) -> Bool {
        switch password.authRequirement {
        case .none:
            return false
        case .perSession:
            return !sessionAuthenticatedPasswords.contains(password.id)
        case .perUse:
            return true
        }
    }

    private func createContext(for password: SSHSavedPassword) -> LAContext {
        let context = LAContext()
        context.localizedReason = "Authenticate to use password for '\(password.displayName)'"

        // For perSession, allow reuse within this context
        if password.authRequirement == .perSession {
            context.touchIDAuthenticationAllowableReuseDuration = 300 // 5 minutes
        }

        return context
    }

    // MARK: - Error Types

    enum PasswordError: LocalizedError {
        case notFound
        case authenticationCancelled
        case authenticationFailed
        case keychainError(Error)
        case duplicateEntry

        var errorDescription: String? {
            switch self {
            case .notFound:
                return "Password not found."
            case .authenticationCancelled:
                return "Authentication was cancelled."
            case .authenticationFailed:
                return "Authentication failed. Please try again."
            case .keychainError(let error):
                return "Keychain error: \(error.localizedDescription)"
            case .duplicateEntry:
                return "A password for this connection already exists."
            }
        }
    }
}
