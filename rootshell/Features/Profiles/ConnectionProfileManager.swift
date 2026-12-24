//
//  ConnectionProfileManager.swift
//  rootshell
//
//  Manages user-saved connection profiles with folder and tag organization
//

import Foundation
import Observation
import os.log

/// Lightweight observable revision clock bumped whenever saved connection
/// profiles change (create, rename, update, delete, reload, or sync).
/// Kept separate from `ConnectionProfileManager.shared` so observers like
/// `TabsModel` can track profile renames without triggering eager disk loads.
@MainActor
@Observable
final class ConnectionProfileChangeClock {
    static let shared = ConnectionProfileChangeClock()
    private(set) var revision: UInt64 = 0

    func bump() {
        revision &+= 1
    }
}

/// Manages persistent storage and organization of connection profiles
@MainActor
@Observable
final class ConnectionProfileManager {
    static let shared = ConnectionProfileManager()
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "ConnectionProfiles")

    /// File store for sync-ready per-record storage
    private var store: SyncableFileStore<ConnectionProfile>
    private var themeStore: SyncableFileStore<ProfileThemeRecord>

    /// Sorted profiles (by name), excluding deleted
    private(set) var profiles: [ConnectionProfile] = []

    #if !CHINA_BUILD
    @ObservationIgnored private var vpnMirrorTask: Task<Void, Never>?
    @ObservationIgnored private var uncheckedVPNMirror: VPNMirrorContents?
    private nonisolated static let vpnMirror = OSAllocatedUnfairLock(initialState: VPNMirror())
    #endif

    /// All records including tombstones (for CloudKit sync)
    var allRecordsForSync: [ConnectionProfile] {
        store.allRecords.map(profileWithTheme)
    }

    /// Whether the last disk load failed to list the store directory
    var lastDiskLoadFailed: Bool {
        store.lastLoadFailed
    }

    /// Reload all profiles from disk (recovery path when the initial load failed)
    func reloadFromDisk() {
        themeStore.reload()
        store.reload()
        restoreProfileThemesFromDisk()
        pruneRemoteScreenSnapshots()
        updateProfilesFromStore()
    }

    /// Callback for CloudKit sync integration
    var onLocalChange: ((ConnectionProfile, SyncOperation) -> Void)? {
        didSet {
            store.onLocalChange = onLocalChange
        }
    }

    private init() {
        self.store = SyncableFileStore<ConnectionProfile>(storeName: "connection_profiles")
        self.themeStore = SyncableFileStore<ProfileThemeRecord>(storeName: "profile_themes")
        sanitizePersistedProfiles()
        restoreProfileThemesFromDisk()
        updateProfilesFromStore()
    }

    // MARK: - Computed Organization

    /// All unique folders extracted from profile paths
    var allFolders: [ProfileFolder] {
        ProfileFolder.counted(in: profiles)
    }

    /// All unique tags with usage counts (including other platforms for editors).
    var allTags: [ProfileTag] {
        tags(showAllPlatforms: true)
    }

    /// Browse filters and counts must use the same platform scope as results.
    func tags(showAllPlatforms: Bool) -> [ProfileTag] {
        let visibleProfiles = showAllPlatforms ? profiles : availableProfiles
        var tagCounts: [String: Int] = [:]

        for profile in visibleProfiles {
            for tag in profile.tags {
                tagCounts[tag, default: 0] += 1
            }
        }

        return tagCounts.map { ProfileTag(name: $0.key, usageCount: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Profiles in the root folder (no folder path)
    var rootProfiles: [ConnectionProfile] {
        profiles.filter { $0.folderPath.isEmpty }
    }

    /// Top-level folders (no parent)
    var topLevelFolders: [ProfileFolder] {
        allFolders.filter { !$0.path.contains("/") }
    }

    // MARK: - CRUD Operations

    /// Create a new profile. `id` lets a caller key Keychain items to the
    /// profile before it exists.
    @discardableResult
    func createProfile(
        id: UUID = UUID(),
        name: String,
        sshConfig: SSHConfig,
        connectionProtocol: ConnectionProtocol = .ssh,
        trzszTransportMode: ProfileTransportMode = .default,
        trzszMTU: Int? = nil,
        trzszPortMin: Int? = nil,
        trzszPortMax: Int? = nil,
        trzszServerPath: String? = nil,
        notes: String? = nil,
        iconName: String? = nil,
        colorTag: ProfileColorTag? = nil,
        folderPath: String = "",
        tags: Set<String> = [],
        vpnEnabled: Bool = false,
        vpnDNSServers: [String] = [],
        vpnExcludedRoutes: [String] = [],
        vpnBlockQUIC: Bool = false,
        extensionPayload: ProfileExtensionPayload? = nil
    ) throws -> ConnectionProfile {
        let profile = ConnectionProfile(
            id: id,
            name: name,
            sshConfig: sshConfig,
            connectionProtocol: connectionProtocol,
            trzszTransportMode: trzszTransportMode,
            trzszMTU: trzszMTU,
            trzszPortMin: trzszPortMin,
            trzszPortMax: trzszPortMax,
            trzszServerPath: trzszServerPath,
            notes: notes,
            iconName: iconName,
            colorTag: colorTag,
            folderPath: folderPath,
            tags: tags,
            vpnEnabled: vpnEnabled,
            vpnDNSServers: vpnDNSServers,
            vpnExcludedRoutes: vpnExcludedRoutes,
            vpnBlockQUIC: vpnBlockQUIC,
            extensionPayload: extensionPayload
        )

        try persistProfile(profile)
        updateProfilesFromStore()

        Self.logger.info("Created profile '\(name)' in folder '\(folderPath)' with protocol \(connectionProtocol.rawValue)")
        return store.record(for: profile.id) ?? sanitizeProfileForPersistence(profile)
    }

    /// Create a profile from an SSH connection history entry
    @discardableResult
    func createProfile(
        from historyEntry: SSHConnectionHistoryEntry,
        name: String? = nil,
        folderPath: String = "",
        tags: Set<String> = []
    ) throws -> ConnectionProfile {
        // Build SSHConfig from history entry
        let authMethod: SSHConfig.AuthMethod
        switch historyEntry.authType {
        case .password:
            authMethod = .password("")  // Don't store password from history
        case .savedPassword:
            authMethod = .savedPassword  // Reference the saved password
        case .key(let keyID, _):
            authMethod = .key(keyID)
        case .keyboardInteractive:
            authMethod = .keyboardInteractive
        case .none:
            authMethod = .none  // Tailscale/WireGuard pre-authenticated
        case .unknown(let rawType):
            authMethod = .unknown(rawType: rawType)  // Preserve a newer app's auth type
        }

        var jumpHostConfig: SSHConfig.JumpHostConfig?
        if let jumpHost = historyEntry.jumpHost,
           let jumpUsername = historyEntry.jumpUsername,
           !jumpHost.isEmpty {
            let jumpAuthMethod: SSHConfig.AuthMethod
            switch historyEntry.jumpAuthType {
            case .some(.password):
                jumpAuthMethod = .password("")
            case .some(.savedPassword):
                jumpAuthMethod = .savedPassword  // Reference the saved password
            case .some(.key(let keyID, _)):
                jumpAuthMethod = .key(keyID)
            case .some(.none):
                jumpAuthMethod = .none  // Tailscale/WireGuard pre-authenticated
            case .some(.keyboardInteractive):
                jumpAuthMethod = .keyboardInteractive
            case .some(.unknown(let rawType)):
                jumpAuthMethod = .unknown(rawType: rawType)  // Preserve a newer app's auth type
            case nil:
                jumpAuthMethod = .password("")  // Default to password if not specified
            }

            // Build fallback keys for jump host
            let jumpFallbackIDs: [UUID]?
            if case .key(let keyID) = jumpAuthMethod {
                jumpFallbackIDs = SSHKeyManager.shared.defaultKeyIDs.filter { $0 != keyID }
            } else {
                jumpFallbackIDs = nil
            }

            jumpHostConfig = SSHConfig.JumpHostConfig(
                host: jumpHost,
                port: historyEntry.jumpPort ?? 22,
                username: jumpUsername,
                authMethod: jumpAuthMethod,
                fallbackKeyIDs: jumpFallbackIDs?.isEmpty == true ? nil : jumpFallbackIDs
            )
            jumpHostConfig?.tsshRelay = historyEntry.tsshRelay
        }

        var sshConfig = SSHConfig(
            host: historyEntry.host,
            port: historyEntry.port,
            username: historyEntry.username,
            authMethod: authMethod,
            cachedIP: historyEntry.cachedIP,
            jumpHost: jumpHostConfig,
            hssShorthand: historyEntry.hssShorthand,
            agentConfig: historyEntry.agentConfig ?? .disabled,
            portForwardConfig: historyEntry.portForwardConfig ?? .none
        )
        sshConfig.extraJumpHosts = jumpHostConfig == nil ? nil : historyEntry.extraJumpHostConfigs
        sshConfig.tmuxAutoEnable = historyEntry.tmuxAutoEnable ?? false
        sshConfig.tmuxAutoMode = historyEntry.tmuxAutoMode ?? .regular
        sshConfig.herdrAutoEnable = historyEntry.herdrAutoEnable ?? false
        sshConfig.herdrAutoMode = historyEntry.herdrAutoMode ?? .regular
        sshConfig.zmxAutoEnable = historyEntry.zmxAutoEnable ?? false
        sshConfig.rexAutoEnable = historyEntry.rexAutoEnable ?? false
        sshConfig.rexServerKind = historyEntry.rexServerKind
        sshConfig.rexSessionJoinMode = historyEntry.rexSessionJoinMode
        sshConfig.launchCommand = historyEntry.launchCommand
        sshConfig.launchCommandMode = historyEntry.launchCommandMode ?? .afterConnect
        sshConfig.terminalType = historyEntry.terminalType
        sshConfig.multiplexerSessionName = historyEntry.multiplexerSessionName
        // GPG forwarding isn't part of any SSHConfig convenience
        // initializer (kept out to avoid bloating the call sites that
        // don't use it). Apply directly so profile creation preserves
        // the history entry's GPG setup.
        sshConfig.gpgAgentConfig = historyEntry.gpgAgentConfig ?? .disabled
        sshConfig.askpassConfig = historyEntry.askpassConfig ?? .disabled

        // Use history display string as default name if not provided
        let profileName = name ?? historyEntry.displayString

        return try createProfile(
            name: profileName,
            sshConfig: sshConfig,
            connectionProtocol: historyEntry.connectionProtocol ?? .ssh,
            folderPath: folderPath,
            tags: tags
        )
    }

    /// Update an existing profile
    func updateProfile(_ profile: ConnectionProfile) throws {
        guard let previous = store.record(for: profile.id) else {
            Self.logger.warning("Attempted to update non-existent profile \(profile.id.uuidString)")
            return
        }

        try persistProfile(profile)
        if previous.connectionProtocol == .kvm, profile.connectionProtocol != .kvm {
            deleteKVMHostPassword(profileID: profile.id)
        }
        if previous.connectionProtocol == .browser, profile.connectionProtocol != .browser {
            BrowserSessions.removeData(forProfile: profile.id)
        }
        pruneRemoteScreenSnapshots()
        updateProfilesFromStore()

        Self.logger.info("Updated profile '\(profile.name)'")
    }

    /// Delete a profile (soft delete for sync)
    func deleteProfile(id: UUID) throws {
        // The profile may have changed or disappeared while confirmation was open.
        guard let profile = store.record(for: id), !profile.isDeleted else { return }
        try store.softDelete(id: id)
        KeybindManager.shared.clearProfileShortcut(profileID: id)
        if profile.connectionProtocol == .kvm {
            // Deleting here reaches every device through iCloud Keychain.
            deleteKVMHostPassword(profileID: id)
        }
        // Only browser profiles own website data. Deleting an SSH route must
        // not start WebKit, even if a browser used that route.
        if profile.connectionProtocol == .browser {
            BrowserSessions.removeData(forProfile: id)
        }
        pruneRemoteScreenSnapshots()
        updateProfilesFromStore()

        Self.logger.info("Deleted profile \(id.uuidString)")
    }

    /// Deletes saved screens whose profile was deleted or is no longer a
    /// remote screen. Run after every change to the store, synced ones
    /// included: a deletion or protocol change made on another device
    /// arrives as an ordinary record. A profile repointed at another
    /// computer keeps its file until its row finds the mismatch.
    private func pruneRemoteScreenSnapshots() {
        RemoteScreenSnapshotStore.shared.prune { id in
            // Only a record that says so removes a screen. A missing one
            // proves nothing: a file that failed to read or decode, or a
            // directory that failed to list, looks the same from here.
            guard let profile = store.record(for: id) else { return true }
            return !profile.isDeleted
                && (profile.connectionProtocol == .vnc || profile.connectionProtocol == .kvm)
        }
    }

    private func deleteKVMHostPassword(profileID: UUID) {
        do {
            try VNCPasswordManager.kvmHost.deletePassword(for: KVMConnectionConfig.hostPasswordKey(profileID: profileID))
        } catch {
            Self.logger.error("Failed to delete KVM computer password: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Move a profile to a different folder
    func moveProfile(id: UUID, toFolder newPath: String) throws {
        guard var profile = store.record(for: id) else {
            Self.logger.warning("Attempted to move non-existent profile \(id.uuidString)")
            return
        }

        profile.folderPath = newPath
        try persistProfile(profile)
        updateProfilesFromStore()

        Self.logger.info("Moved profile '\(profile.name)' to folder '\(newPath)'")
    }

    /// Record that a profile was used
    func recordUsage(id: UUID) {
        guard var profile = store.record(for: id) else { return }

        profile.lastUsedAt = Date()
        profile.useCount += 1
        try? persistProfile(profile, updateTimestamp: false, notifySync: false)
        // The VPN mirror carries no usage data.
        updateProfilesFromStore(refreshingVPNMirror: false)
    }

    // MARK: - Tag Operations

    /// Add a tag to a profile
    func addTag(_ tag: String, to profileID: UUID) throws {
        guard var profile = store.record(for: profileID) else {
            Self.logger.warning("Attempted to add tag to non-existent profile \(profileID.uuidString)")
            return
        }

        profile.tags.insert(tag)
        try persistProfile(profile)
        updateProfilesFromStore()
    }

    /// Remove a tag from a profile
    func removeTag(_ tag: String, from profileID: UUID) throws {
        guard var profile = store.record(for: profileID) else {
            Self.logger.warning("Attempted to remove tag from non-existent profile \(profileID.uuidString)")
            return
        }

        profile.tags.remove(tag)
        try persistProfile(profile)
        updateProfilesFromStore()
    }

    /// Rename a tag across all profiles
    func renameTag(from oldName: String, to newName: String) throws {
        var updatedCount = 0

        for var profile in profiles where profile.tags.contains(oldName) {
            profile.tags.remove(oldName)
            profile.tags.insert(newName)
            try persistProfile(profile)
            updatedCount += 1
        }

        if updatedCount > 0 {
            updateProfilesFromStore()
            Self.logger.info("Renamed tag '\(oldName)' to '\(newName)' in \(updatedCount) profiles")
        }
    }

    /// Delete a tag from all profiles
    func deleteTag(_ tag: String) throws {
        var updatedCount = 0

        for var profile in profiles where profile.tags.contains(tag) {
            profile.tags.remove(tag)
            try persistProfile(profile)
            updatedCount += 1
        }

        if updatedCount > 0 {
            updateProfilesFromStore()
            Self.logger.info("Removed tag '\(tag)' from \(updatedCount) profiles")
        }
    }

    // MARK: - Folder Operations

    /// Rename a folder (updates all profiles in that folder and subfolders)
    func renameFolder(from oldPath: String, to newPath: String) throws {
        var updatedCount = 0

        for var profile in profiles {
            if profile.folderPath == oldPath {
                // Direct match - rename to new path
                profile.folderPath = newPath
                try persistProfile(profile)
                updatedCount += 1
            } else if profile.folderPath.hasPrefix(oldPath + "/") {
                // Subfolder - replace prefix
                profile.folderPath = newPath + profile.folderPath.dropFirst(oldPath.count)
                try persistProfile(profile)
                updatedCount += 1
            }
        }

        if updatedCount > 0 {
            updateProfilesFromStore()
            Self.logger.info("Renamed folder '\(oldPath)' to '\(newPath)', updated \(updatedCount) profiles")
        }
    }

    /// Delete a folder (moves profiles to parent or root)
    func deleteFolder(_ path: String, moveToParent: Bool = true) throws {
        let parentPath = path.contains("/")
            ? String(path[..<path.lastIndex(of: "/")!])
            : ""

        var updatedCount = 0

        for var profile in profiles {
            if profile.folderPath == path || profile.folderPath.hasPrefix(path + "/") {
                if moveToParent {
                    // Move to parent folder
                    if profile.folderPath == path {
                        profile.folderPath = parentPath
                    } else {
                        // Subfolder - move up one level
                        let relativePath = String(profile.folderPath.dropFirst(path.count + 1))
                        profile.folderPath = parentPath.isEmpty ? relativePath : "\(parentPath)/\(relativePath)"
                    }
                } else {
                    // Move to root
                    profile.folderPath = ""
                }
                try persistProfile(profile)
                updatedCount += 1
            }
        }

        if updatedCount > 0 {
            updateProfilesFromStore()
            Self.logger.info("Deleted folder '\(path)', moved \(updatedCount) profiles")
        }
    }

    // MARK: - Query Operations

    var availableProfiles: [ConnectionProfile] {
        profiles.filter { $0.isAvailableOnCurrentPlatform }
    }

    var hasUnavailableProfiles: Bool {
        profiles.contains { !$0.isAvailableOnCurrentPlatform }
    }

    /// Get a profile by ID
    func profile(for id: UUID) -> ConnectionProfile? {
        store.record(for: id).map(profileWithTheme)
    }

    /// Get profiles in a specific folder (direct children only)
    func profiles(inFolder path: String) -> [ConnectionProfile] {
        profiles.filter { $0.folderPath == path }
    }

    /// Get profiles with a specific tag
    func profiles(withTag tag: String) -> [ConnectionProfile] {
        profiles.filter { $0.tags.contains(tag) }
    }

    /// Get profiles matching a search string
    func profiles(matching searchText: String) -> [ConnectionProfile] {
        guard !searchText.isEmpty else { return profiles }
        return profiles.filter { $0.matches(searchText) }
    }

    /// Get subfolders of a folder
    func subfolders(of parentPath: String) -> [ProfileFolder] {
        let prefix = parentPath.isEmpty ? "" : parentPath + "/"

        return allFolders.filter { folder in
            guard folder.path.hasPrefix(prefix) else { return false }
            let remainder = String(folder.path.dropFirst(prefix.count))
            return !remainder.contains("/")  // Direct children only
        }
    }

    /// Get suggestions for autocomplete (most recently used first)
    func getSuggestions(matching searchText: String, limit: Int = 10) -> [ConnectionProfile] {
        let filtered: [ConnectionProfile]

        if searchText.isEmpty {
            filtered = profiles
        } else {
            filtered = profiles.filter { $0.matches(searchText) }
        }

        return filtered
            .filter { $0.isAvailableOnCurrentPlatform }
            .sorted { p1, p2 in
                // Sort by last used (most recent first), then by use count
                if let d1 = p1.lastUsedAt, let d2 = p2.lastUsedAt {
                    return d1 > d2
                }
                if p1.lastUsedAt != nil { return true }
                if p2.lastUsedAt != nil { return false }
                return p1.useCount > p2.useCount
            }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: - Sync Support

    var pendingThemesForSync: [ProfileThemeRecord] {
        themeStore.allRecords.filter { $0.needsUpload }
    }

    /// A delayed upload must not acknowledge a newer local edit.
    func markThemeSynced(_ theme: ProfileThemeRecord) throws {
        guard var current = themeStore.record(for: theme.id),
              current.modifiedAt == theme.modifiedAt,
              current.themeName == theme.themeName,
              current.isDeleted == theme.isDeleted,
              current.needsUpload else { return }
        current.syncedRevision = theme.modifiedAt
        try themeStore.save(current, updateTimestamp: false, notifySync: false)
    }

    func applyRemoteThemes(_ themes: [ProfileThemeRecord]) throws {
        guard !themes.isEmpty else { return }
        // Also publishes the themes saved before a failure.
        defer { updateProfilesFromStore() }
        for theme in themes { try mergeRemoteTheme(theme) }
    }

    /// A theme may arrive before its profile or after an old client's edit.
    /// Persist it independently, then join it to whichever profile is present.
    /// The caller refreshes `profiles` once its whole batch is merged.
    private func mergeRemoteTheme(_ theme: ProfileThemeRecord) throws {
        let newest: ProfileThemeRecord
        if let existing = themeStore.record(for: theme.id), existing.modifiedAt >= theme.modifiedAt {
            if !theme.needsUpload {
                try markThemeSynced(theme)
            }
            newest = themeStore.record(for: theme.id) ?? existing
        } else {
            try themeStore.save(theme, updateTimestamp: false, notifySync: false)
            newest = theme
        }
        if let profile = store.record(for: theme.id) {
            try store.save(newest.applying(to: profile), updateTimestamp: false, notifySync: false)
        }
    }

    /// Apply changes from remote sync
    @discardableResult
    func applyRemoteChanges(_ remoteProfiles: [ConnectionProfile]) -> Int {
        applyRemoteChangesWithFailures(remoteProfiles).applied
    }

    /// Apply changes from remote sync, returning both successful applies and any persistence failures.
    /// Used by the backup restore path so the UI can surface real errors instead of silent loss.
    func applyRemoteChangesWithFailures(
        _ remoteProfiles: [ConnectionProfile]
    ) -> (applied: Int, failures: [(id: UUID, error: Error)]) {
        Self.logger.info("applyRemoteChanges called with \(remoteProfiles.count) profiles")
        var applied = 0
        var failures: [(id: UUID, error: Error)] = []

        for remote in remoteProfiles {
            do {
                try TSSHRelayStore.shared.seed(owner: .profile, key: remote.id.uuidString,
                    relays: remote.sshConfig.relayChain, modifiedAt: remote.modifiedAt)
            } catch {
                failures.append((id: remote.id, error: error))
                continue
            }
            if let theme = ProfileThemeRecord(profile: remote) {
                do {
                    try mergeRemoteTheme(theme)
                } catch {
                    failures.append((id: remote.id, error: error))
                    continue
                }
            }
            let needsPersist: Bool
            if let existing = store.record(for: remote.id) {
                needsPersist = remote.modifiedAt > existing.modifiedAt
            } else {
                needsPersist = true
            }
            guard needsPersist else { continue }

            do {
                try persistProfile(remote, updateTimestamp: false, notifySync: false)
                if remote.isDeleted {
                    KeybindManager.shared.clearProfileShortcut(profileID: remote.id)
                }
                applied += 1
            } catch {
                failures.append((id: remote.id, error: error))
                let idString = remote.id.uuidString
                let name = remote.name
                let desc = error.localizedDescription
                Self.logger.error("Failed to persist remote profile \(idString) '\(name)': \(desc)")
            }
        }

        let failureCount = failures.count
        Self.logger.info("Applied \(applied) remote changes to profiles (\(failureCount) failures)")
        pruneRemoteScreenSnapshots()
        updateProfilesFromStore()
        return (applied, failures)
    }

    /// Apply remote deletions from CloudKit change sets
    func applyRemoteDeletions(recordNames: Set<String>) {
        guard !recordNames.isEmpty else { return }

        var deletedCount = 0

        for profile in profiles {
            let recordName = CloudKitRecordName.make(
                recordType: ConnectionProfile.recordType,
                identity: profile.id.uuidString
            )
            if recordNames.contains(recordName) {
                var deleted = profile
                deleted.isDeleted = true
                deleted.modifiedAt = Date()
                do {
                    try persistProfile(deleted, updateTimestamp: false, notifySync: false)
                    KeybindManager.shared.clearProfileShortcut(profileID: profile.id)
                    if profile.connectionProtocol == .browser { BrowserSessions.removeData(forProfile: profile.id) }
                    deletedCount += 1
                } catch {
                    let idString = profile.id.uuidString
                    let desc = error.localizedDescription
                    Self.logger.error("Failed to persist remote profile deletion \(idString): \(desc)")
                }
            }
        }

        if deletedCount > 0 {
            Self.logger.info("Applied \(deletedCount) remote deletions to profiles")
            pruneRemoteScreenSnapshots()
            updateProfilesFromStore()
        }
    }

    /// Get profiles modified after a given date (for sync)
    func profilesModifiedAfter(_ date: Date) -> [ConnectionProfile] {
        store.recordsModifiedAfter(date)
    }

    /// Reload all records from disk
    func reload() {
        themeStore.reload()
        store.reload()
        restoreProfileThemesFromDisk()
        pruneRemoteScreenSnapshots()
        updateProfilesFromStore()
    }

    /// Publishes profiles, host trust and key gates to the VPN mirror before
    /// returning: widgets start tunnels from the mirror alone, so anything
    /// revoked must be gone at once. Credentials the mirror does not already
    /// list as usable stay unusable until a Keychain check off the main actor.
    ///
    /// `changedPasswords`: connection keys whose Keychain item was added or
    /// removed. Nothing in a profile shows that, so they are checked afresh.
    func refreshVPNSharedProfiles(changedPasswords: Set<String> = []) {
        #if !CHINA_BUILD
        var contents = makeVPNMirrorContents()
        contents.revision = Self.vpnMirror.withLock { [contents] in
            $0.publishUnchecked(contents, changedPasswords: changedPasswords)
        }
        uncheckedVPNMirror = contents
        guard vpnMirrorTask == nil else { return }
        vpnMirrorTask = Task {
            // Refreshes made meanwhile share the next check.
            while let contents = uncheckedVPNMirror {
                uncheckedVPNMirror = nil
                await Self.checkCredentials(of: contents)
            }
            vpnMirrorTask = nil
        }
        #endif
    }

    /// Refreshes the VPN mirror and waits for its Keychain check. Call before
    /// starting a tunnel, which reads its profile and host keys from there.
    func updateVPNSharedProfiles() async {
        refreshVPNSharedProfiles()
        #if !CHINA_BUILD
        await vpnMirrorTask?.value
        #endif
    }

    /// Removes any inline `.password(secret)` a profile still holds for the
    /// given connection (`host:port:username`), in both the main config and a
    /// jump host. Called by `SSHPasswordManager.deletePassword` to clear
    /// any legacy copies and propagate the change to synced profiles.
    func stripInlinePassword(forConnectionKey connectionKey: String) {
        var changed = 0

        for profile in store.allRecords {
            var updated = profile
            var didChange = false

            if Self.inlinePasswordMatches(
                updated.sshConfig.authMethod,
                host: updated.sshConfig.host,
                port: updated.sshConfig.port,
                username: updated.sshConfig.username,
                connectionKey: connectionKey
            ) {
                updated.sshConfig.authMethod = .password("")
                didChange = true
            }

            if var jumpHost = updated.sshConfig.jumpHost,
               Self.inlinePasswordMatches(
                jumpHost.authMethod,
                host: jumpHost.host,
                port: jumpHost.port,
                username: jumpHost.username,
                connectionKey: connectionKey
               ) {
                jumpHost.authMethod = .password("")
                updated.sshConfig.jumpHost = jumpHost
                didChange = true
            }

            guard didChange else { continue }

            do {
                try store.save(updated, updateTimestamp: true, notifySync: true)
                changed += 1
            } catch {
                let profileID = profile.id.uuidString
                Self.logger.error("Failed to strip inline password from profile \(profileID): \(error.localizedDescription)")
            }
        }

        if changed > 0 {
            updateProfilesFromStore()
            Self.logger.info("Stripped inline password from \(changed) profile(s) for deleted connection")
        }
    }

    private static func inlinePasswordMatches(
        _ authMethod: SSHConfig.AuthMethod,
        host: String,
        port: Int,
        username: String,
        connectionKey: String
    ) -> Bool {
        guard case .password(let secret) = authMethod, !secret.isEmpty else {
            return false
        }
        return SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username) == connectionKey
    }

    // MARK: - Private Helpers

    private func profileWithTheme(_ profile: ConnectionProfile) -> ConnectionProfile {
        let routed = TSSHRelayStore.shared.applying(to: profile)
        guard let theme = themeStore.record(for: profile.id) else { return routed }
        return theme.applying(to: routed)
    }

    /// Seed the companion cache from local JSON/backups made before companion
    /// records existed. This also repairs a partial write after a disk failure.
    private func restoreProfileThemesFromDisk() {
        for profile in store.allRecords {
            guard let theme = ProfileThemeRecord(profile: profile),
                  themeStore.record(for: profile.id).map({ $0.modifiedAt < theme.modifiedAt }) ?? true else { continue }
            do {
                try themeStore.save(theme, updateTimestamp: false, notifySync: false)
            } catch {
                Self.logger.error("Failed to restore profile theme: \(error.localizedDescription)")
            }
        }
    }

    /// Update the profiles array from the store
    func refreshRelaySettings() { updateProfilesFromStore() }

    private func updateProfilesFromStore(refreshingVPNMirror: Bool = true) {
        profiles = store.activeRecords
            .map(profileWithTheme)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        ConnectionProfileChangeClock.shared.bump()
        if refreshingVPNMirror { refreshVPNSharedProfiles() }
    }

    private func persistProfile(
        _ profile: ConnectionProfile,
        updateTimestamp: Bool = true,
        notifySync: Bool = true
    ) throws {
        var sanitized = sanitizeProfileForPersistence(profile)
        if notifySync {
            let relays = sanitized.sshConfig.relayHops.compactMap { hop -> TSSHRelaySettings? in
                guard var relay = hop.tsshRelay else { return nil }
                if relay.boundJump == nil {
                    relay.boundJump = TSSHRelayIdentity(host: hop.host, port: hop.port, username: hop.username)
                }
                return relay
            }
            try TSSHRelayStore.shared.update(owner: .profile, key: profile.id.uuidString, relays: relays)
        }
        sanitized = TSSHRelayStore.shared.applying(to: sanitized)
        if notifySync {
            let existing = store.record(for: profile.id).map(profileWithTheme)
            if sanitized.themeName != existing?.themeName {
                var payload = sanitized.extensionPayload ?? ProfileExtensionPayload()
                payload.themeModifiedAt = Date()
                sanitized.extensionPayload = payload
            } else if let previousRevision = existing?.extensionPayload?.themeModifiedAt {
                // Editing connection settings must not advance the theme revision.
                var payload = sanitized.extensionPayload ?? ProfileExtensionPayload()
                payload.themeModifiedAt = previousRevision
                sanitized.extensionPayload = payload
            }
        }
        if let incomingTheme = ProfileThemeRecord(profile: sanitized),
           themeStore.record(for: sanitized.id).map({ $0.modifiedAt < incomingTheme.modifiedAt }) ?? true {
            try themeStore.save(incomingTheme, updateTimestamp: false, notifySync: false)
        }
        if let theme = themeStore.record(for: sanitized.id) {
            sanitized = theme.applying(to: sanitized)
        }
        try store.save(sanitized, updateTimestamp: updateTimestamp, notifySync: notifySync)
    }

    private func sanitizePersistedProfiles() {
        var rewrittenProfiles = 0

        for profile in store.allRecords {
            let sanitized = sanitizeProfileForPersistence(profile)
            guard sanitized != profile else { continue }

            do {
                try store.save(sanitized, updateTimestamp: false, notifySync: false)
                rewrittenProfiles += 1
            } catch {
                let profileID = profile.id.uuidString
                Self.logger.error("Failed to sanitize persisted profile \(profileID): \(error.localizedDescription)")
            }
        }

        if rewrittenProfiles > 0 {
            Self.logger.info("Sanitized \(rewrittenProfiles) persisted profile records to remove JSON passwords")
        }
    }

    private func sanitizeProfileForPersistence(_ profile: ConnectionProfile) -> ConnectionProfile {
        var sanitized = profile
        sanitized.sshConfig = sanitizeSSHConfigForPersistence(profile.sshConfig)
        return sanitized
    }

    private func sanitizeSSHConfigForPersistence(_ config: SSHConfig) -> SSHConfig {
        var sanitized = config
        let passwords = SSHPasswordManager.shared
        sanitized.authMethod = config.authMethod.forProfile(
            hasSavedPassword: passwords.hasPassword(host: config.host, port: config.port, username: config.username)
        )
        sanitized.jumpChain = config.jumpChain.map { hop in
            var sanitizedHop = hop
            sanitizedHop.authMethod = hop.authMethod.forProfile(
                hasSavedPassword: passwords.hasPassword(host: hop.host, port: hop.port, username: hop.username)
            )
            return sanitizedHop
        }
        return sanitized
    }

    #if !CHINA_BUILD
    /// The mirror as in-memory state describes it, credentials unchecked.
    private func makeVPNMirrorContents() -> VPNMirrorContents {
        // Tailscale's SSH egress host needs no VPN toggle of its own.
        let egressID = VPNTailnetProfile.settings().sshEgressProfileID
        let egress = egressID.flatMap { id in
            profiles.first { $0.id == id && !$0.isDeleted && ($0.connectionProtocol == .ssh || $0.connectionProtocol == .trzsz) }
        }
        return VPNMirrorContents(
            profiles: profiles.filter(\.isVPNCapable).map(makeVPNSharedProfileSnapshot),
            egress: egress.map(makeVPNSharedProfileSnapshot)
        )
    }

    @concurrent
    private nonisolated static func checkCredentials(of contents: VPNMirrorContents) async {
        var probe = VPNAuthProbe()
        let checked = contents.mappingAuth { probe.resolve($0, host: $1, port: $2, username: $3) }
        vpnMirror.withLock { $0.publishChecked(checked) }
    }

    /// Downgrades credentials the background VPN extension could not read
    /// without user interaction. Lives for one rebuild, so profiles sharing a
    /// key or password cost one Keychain check.
    private nonisolated struct VPNAuthProbe {
        private var passwords: [String: Bool] = [:]
        private var keys: [UUID: Bool] = [:]

        init() {}

        mutating func resolve(
            _ auth: VPNSharedProfileAuth,
            host: String,
            port: Int,
            username: String
        ) -> VPNSharedProfileAuth {
            let usable: Bool
            switch auth.method {
            case .none, .passwordRequired:
                return auth
            case .savedPassword:
                usable = passwordIsUsable(SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username))
            case .key:
                usable = auth.keyID.map { keyIsUsable($0) } ?? false
            }
            return usable ? auth : VPNSharedProfileAuth(method: .passwordRequired, keyID: nil)
        }

        /// Mirror exactly what the background VPN extension can do: read the
        /// password Keychain item without user interaction. This is immune to
        /// the in-memory `savedPasswords` metadata list being empty or stale
        /// (e.g. the snapshot rebuilt before passwords load, or at a locked /
        /// background launch), and correctly rejects biometric-gated items the
        /// extension could never read. The secret stays in the Keychain.
        private mutating func passwordIsUsable(_ connectionKey: String) -> Bool {
            if let known = passwords[connectionKey] { return known }
            let usable = KeychainManager.shared.sshPasswordIsBackgroundReadable(connectionKey: connectionKey)
            logger.info("VPN auth probe \(connectionKey): savedPassword backgroundReadable=\(usable)")
            passwords[connectionKey] = usable
            return usable
        }

        private mutating func keyIsUsable(_ keyID: UUID) -> Bool {
            if let known = keys[keyID] { return known }
            let usable: Bool
            switch KeychainManager.shared.readSSHPrivateKeyInBackground(keyID: keyID) {
            case .requiresInteraction:
                // A locally biometric-gated key passes a naive existence check
                // but fails silently in the extension. Key metadata was checked
                // already; this catches legacy items gated by their ACL.
                usable = false
            case .notFound:
                // Not synced to this device yet, or an agent key.
                usable = true
            case .readable(let blob):
                // Legacy-encrypted blob without its local passphrase (synced
                // from another device) can't be decrypted in the extension.
                // Check the blob header, not metadata: the two sync independently.
                let isEncrypted = String(data: blob, encoding: .utf8).map(SSHKeyParser.isEncrypted(keyString:)) ?? false
                usable = !isEncrypted || KeychainManager.shared.loadPassphrase(forKey: keyID.uuidString) != nil
            }
            keys[keyID] = usable
            return usable
        }
    }

    /// Credentials are provisional until `VPNAuthProbe` checks the Keychain.
    private func makeVPNSharedProfileSnapshot(_ profile: ConnectionProfile) -> VPNSharedProfileSnapshot {
        let auth = makeVPNSharedAuth(from: profile.sshConfig.authMethod)

        // Only the unbroken run of relays from hop 1 is usable.
        let relayCount = profile.sshConfig.relayHops.count
        let jumpChain = profile.sshConfig.jumpChain.enumerated().map { index, jumpHost in
            var relay = index < relayCount ? jumpHost.tsshRelay : nil
            if var resolved = relay {
                resolved.udpPortMin = resolved.udpPortMin ?? TrzszConfig.preferredUDPPortMin
                resolved.udpPortMax = resolved.udpPortMax ?? TrzszConfig.preferredUDPPortMax
                relay = resolved
            }
            return VPNSharedJumpHostSnapshot(
                tsshRelay: relay,
                host: jumpHost.host,
                port: jumpHost.port,
                username: jumpHost.username,
                auth: makeVPNSharedAuth(from: jumpHost.authMethod),
                hostKey: pinnedHostKey(host: jumpHost.host, port: jumpHost.port),
                trustedCAKeys: trustedCAKeys(host: jumpHost.host)
            )
        }

        let jumpHost = jumpChain.first
        let extraJumpHosts = jumpChain.count > 1 ? Array(jumpChain.dropFirst()) : nil
        let jumpStartable = jumpChain.allSatisfy(\.auth.isBackgroundStartable)

        return VPNSharedProfileSnapshot(
            id: profile.id,
            modifiedAt: profile.modifiedAt,
            name: profile.name,
            host: profile.sshConfig.host,
            port: profile.sshConfig.port,
            username: profile.sshConfig.username,
            transportType: profile.connectionProtocol == .trzsz ? .tssh : .ssh,
            auth: auth,
            jumpHost: jumpHost,
            extraJumpHosts: extraJumpHosts,
            trzszMode: profile.connectionProtocol == .trzsz ? profile.trzszTransportMode.resolved.displayName : nil,
            trzszUDPPortMin: profile.connectionProtocol == .trzsz ? (profile.trzszPortMin ?? TrzszConfig.preferredUDPPortMin) : nil,
            trzszUDPPortMax: profile.connectionProtocol == .trzsz ? (profile.trzszPortMax ?? TrzszConfig.preferredUDPPortMax) : nil,
            trzszMTU: profile.connectionProtocol == .trzsz ? profile.trzszMTU : nil,
            trzszConnectTimeoutSec: profile.connectionProtocol == .trzsz ? profile.trzszConnectTimeoutSec : nil,
            trzszServerPath: profile.connectionProtocol == .trzsz ? profile.trzszServerPath : nil,
            dnsServers: profile.vpnDNSServers,
            excludedRoutes: profile.vpnExcludedRoutes,
            blockQUIC: profile.vpnBlockQUIC ? true : nil,
            isBackgroundStartable: auth.isBackgroundStartable && jumpStartable,
            hostKey: pinnedHostKey(host: profile.sshConfig.host, port: profile.sshConfig.port),
            trustedCAKeys: trustedCAKeys(host: profile.sshConfig.host)
        )
    }

    /// Host key the user already accepted in a terminal session, if any. The
    /// VPN refuses to start without one and the extension pins it on connect.
    private func pinnedHostKey(host: String, port: Int) -> VPNPinnedHostKey? {
        KnownHostsManager.shared.getHost(hostname: host, port: port)
            .map(VPNPinnedHostKey.init)
    }

    /// Trusted host-CA keys applying to `host`, so CA-signed host certificates
    /// validate in the VPN extension without a pinned plain key.
    private func trustedCAKeys(host: String) -> [String]? {
        let keys = HostCAManager.shared.trustedCAOpenSSHKeys(forHost: host)
        return keys.isEmpty ? nil : keys
    }

    private func makeVPNSharedAuth(from authMethod: SSHConfig.AuthMethod) -> VPNSharedProfileAuth {
        switch authMethod {
        case .none:
            return VPNSharedProfileAuth(method: .none, keyID: nil)
        case .savedPassword:
            return VPNSharedProfileAuth(method: .savedPassword, keyID: nil)
        case .key(let keyID):
            // The extension cannot enforce rootshell's device-local authentication
            // gate for synchronizable keys, even though their Keychain items are
            // technically readable without interaction. Metadata and secret items
            // sync independently, so missing metadata must also fail closed until
            // SSHKeyManager has discovered it.
            guard let key = SSHKeyManager.shared.savedKeys.first(where: { $0.id == keyID }),
                  key.authRequirement == .none else {
                return VPNSharedProfileAuth(method: .passwordRequired, keyID: nil)
            }
            return VPNSharedProfileAuth(method: .key, keyID: keyID)
        case .password:
            return VPNSharedProfileAuth(method: .passwordRequired, keyID: nil)
        case .keyboardInteractive, .unknown:
            // Both need user interaction at connect time, so they aren't
            // background-startable from the VPN extension.
            return VPNSharedProfileAuth(method: .passwordRequired, keyID: nil)
        }
    }
    #endif
}

#if !CHINA_BUILD
private nonisolated extension VPNSharedProfileSnapshot {
    /// Replaces the auth of the host and every hop, given its host, port and
    /// username, and updates whether the profile can start unattended.
    func mappingAuth(
        _ transform: (VPNSharedProfileAuth, String, Int, String) -> VPNSharedProfileAuth
    ) -> VPNSharedProfileSnapshot {
        var mapped = self
        mapped.auth = transform(auth, host, port, username)
        let chain = jumpChain.map { hop in
            var hop = hop
            hop.auth = transform(hop.auth, hop.host, hop.port, hop.username)
            return hop
        }
        mapped.jumpHost = chain.first
        mapped.extraJumpHosts = chain.count > 1 ? Array(chain.dropFirst()) : nil
        mapped.isBackgroundStartable = mapped.auth.isBackgroundStartable
            && chain.allSatisfy(\.auth.isBackgroundStartable)
        return mapped
    }

}

private nonisolated struct VPNMirrorContents: Sendable, Equatable {
    var profiles: [VPNSharedProfileSnapshot]
    var egress: VPNSharedProfileSnapshot?
    var revision: UInt64 = 0

    /// For telling whether anything a widget shows or needs has changed.
    var withoutDates: VPNMirrorContents {
        var copy = self
        copy.revision = 0
        for index in copy.profiles.indices { copy.profiles[index].modifiedAt = .distantPast }
        copy.egress?.modifiedAt = .distantPast
        return copy
    }

    func mappingAuth(
        _ transform: (VPNSharedProfileAuth, String, Int, String) -> VPNSharedProfileAuth
    ) -> VPNMirrorContents {
        VPNMirrorContents(
            profiles: profiles.map { $0.mappingAuth(transform) },
            egress: egress.map { $0.mappingAuth(transform) },
            revision: revision
        )
    }
}

/// What the app group files hold. Written only under its lock, and only when
/// the contents change.
private nonisolated struct VPNMirror: Sendable {
    private struct Credential: Hashable {
        let auth: VPNSharedProfileAuth
        let host: String
        let port: Int
        let username: String
    }

    private var published: VPNMirrorContents
    private var revision: UInt64 = 0
    /// Also set at launch, when the files are from an earlier run.
    private var needsWrite = true

    init() {
        published = VPNMirrorContents(
            profiles: VPNSharedProfileStore.readAll(),
            egress: VPNTailnetProfile.egressSnapshot()
        )
    }

    /// Publishes everything except newly usable credentials, and returns the
    /// revision their Keychain check must still match.
    mutating func publishUnchecked(_ contents: VPNMirrorContents, changedPasswords: Set<String>) -> UInt64 {
        revision &+= 1
        var usable: Set<Credential> = []
        for snapshot in published.profiles + [published.egress].compactMap({ $0 }) {
            _ = snapshot.mappingAuth { auth, host, port, username in
                let isChanged = auth.method == .savedPassword && changedPasswords.contains(
                    SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username))
                if !isChanged {
                    usable.insert(Credential(auth: auth, host: host, port: port, username: username))
                }
                return auth
            }
        }
        publish(contents.mappingAuth { auth, host, port, username in
            let credential = Credential(auth: auth, host: host, port: port, username: username)
            guard auth.method != .none, !usable.contains(credential) else { return auth }
            return VPNSharedProfileAuth(method: .passwordRequired, keyID: nil)
        })
        return revision
    }

    /// Ignores a check that a later refresh overtook; that refresh queued its own.
    mutating func publishChecked(_ contents: VPNMirrorContents) {
        guard contents.revision == revision else { return }
        publish(contents)
    }

    private mutating func publish(_ contents: VPNMirrorContents) {
        guard needsWrite || contents.profiles != published.profiles || contents.egress != published.egress else { return }
        let changed = contents.withoutDates != published.withoutDates
        published = contents
        let wroteProfiles = VPNSharedProfileStore.write(contents.profiles)
        let wroteEgress = VPNTailnetProfile.storeEgress(contents.egress)
        needsWrite = !(wroteProfiles && wroteEgress)
        // A password or host key saved in the app can make a widget usable.
        if changed {
            Task { @MainActor in VPNStartController.reloadWidgetTimelines() }
        }
    }
}

extension VPNPinnedHostKey {
    /// Main-app-side bridge; `KnownHost` isn't compiled into the extensions.
    init(_ known: KnownHost) {
        self.init(
            keyType: known.keyType,
            publicKeyBase64: known.publicKeyData,
            fingerprint: known.fingerprint
        )
    }
}
#endif

/// A failed atomic write can mention a temporary UUID instead of the
/// profile. Explain common storage failures without exposing that path.
enum ProfileWriteError {
    static func message(for error: Error) -> String {
        guard let error = error as? CocoaError else { return error.localizedDescription }
        switch error.code {
        case .fileWriteNoPermission, .fileWriteVolumeReadOnly:
            return String(localized: "rootshell doesn’t have permission to write to the profiles folder.")
        case .fileWriteOutOfSpace:
            return String(localized: "Free up some storage and try again.")
        default:
            return error.localizedDescription
        }
    }
}
