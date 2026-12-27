import Foundation

/// Separate the connection's in-memory credentials from the record sent to sync.
struct SSHProfileSubmission {
    struct Hop {
        let originalIndex: Int?
        let savePassword: Bool
        fileprivate var passwordEdited = false
    }

    private(set) var config: SSHConfig
    private var passwords: [(value: String, host: String, port: Int, username: String)] = []
    fileprivate var hops: [Hop]
    fileprivate let targetPasswordEdited: Bool

    init(config: SSHConfig, passwordDraft: SSHPasswordDraft, savePassword: Bool, hops: [Hop]) {
        self.config = config
        self.hops = hops
        targetPasswordEdited = config.authMethod.isPassword && (!passwordDraft.isPrefilled || !savePassword)
        if case .password = config.authMethod {
            if let value = passwordDraft.valueToSave(requested: savePassword) {
                passwords.append((value, config.host, config.port, config.username))
            }
            self.config.authMethod = savePassword ? .savedPassword : .password("")
        }
        var chain = config.jumpChain
        precondition(chain.count == hops.count)
        for index in chain.indices {
            let hop = chain[index]
            guard case .password(let value) = hop.authMethod else { continue }
            self.hops[index].passwordEdited = true
            if hops[index].savePassword && !value.isEmpty {
                passwords.append((value, hop.host, hop.port, hop.username))
            }
            chain[index].authMethod = hops[index].savePassword ? .savedPassword : .password("")
        }
        self.config.jumpChain = chain
    }

    func save(to retry: SSHRetryProfileUpdate?, saveToRetryProfile: inout Bool, creatingProfile: Bool,
              storePassword: (String, String, Int, String) throws -> Void) throws {
        let required = creatingProfile || saveToRetryProfile
        func savePasswords() throws {
            for item in passwords {
                do {
                    try storePassword(item.value, item.host, item.port, item.username)
                } catch {
                    if required { throw error }
                }
            }
        }
        guard saveToRetryProfile else { return try savePasswords() }
        do {
            guard let retry else { throw SSHRetryProfileUpdate.Unavailable() }
            try retry.save(self, savePasswords: savePasswords)
        } catch let error as SSHRetryProfileUpdate.Unavailable {
            // Whether the form lost the profile or the final lookup failed,
            // allow a second explicit Retry without trying to save again.
            saveToRetryProfile = false
            throw error
        }
    }
}

/// Optional destination for Edit & Retry. Look up the latest record again on submit.
struct SSHRetryProfileUpdate {
    let name: String
    private let original: SSHConfig
    private let didEditAutoStart: Bool
    private let lookup: () -> ConnectionProfile?
    private let update: (ConnectionProfile) throws -> Void
    private let didSave: (SSHConfig, KeyEdits) -> Void

    struct Unavailable: LocalizedError {
        var errorDescription: String? { String(localized: "This profile is unavailable.") }
    }

    init?(profileID: UUID, original: SSHConfig, didEditAutoStart: Bool = false,
          lookup: @escaping (UUID) -> ConnectionProfile?,
          update: @escaping (ConnectionProfile) throws -> Void,
          didSave: @escaping (SSHConfig, KeyEdits) -> Void) {
        func currentProfile() -> ConnectionProfile? {
            guard let profile = lookup(profileID), !profile.isDeleted, profile.connectionProtocol == .ssh,
                  profile.sshConfig.host == original.host,
                  profile.sshConfig.reachesSameAccount(as: original) else { return nil }
            return profile
        }
        guard let profile = currentProfile() else { return nil }
        name = profile.displayStringWithFolder
        self.original = original
        self.didEditAutoStart = didEditAutoStart
        self.lookup = currentProfile
        self.update = update
        self.didSave = didSave
    }

    fileprivate func save(_ submission: SSHProfileSubmission, savePasswords: () throws -> Void) throws {
        guard var profile = lookup() else { throw Unavailable() }
        try savePasswords()
        let edits = KeyEdits(original: original, submission: submission)
        let saved = profile.sshConfig.applyingRetryEdits(from: original, submission: submission,
                                                         edits: edits, didEditAutoStart: didEditAutoStart)
        if saved != profile.sshConfig {
            profile.sshConfig = saved
            try update(profile)
        }
        // Selecting the profile's existing key or auto-start can still change
        // the device override or live session without requiring a disk write.
        didSave(saved, edits)
    }

    /// The form sees resolved keys and inline passwords. Neither is an edit.
    struct KeyEdits {
        let targetChanged: Bool
        /// Source index for each retained, unedited hop credential.
        let retainedHops: [Int?]

        fileprivate init(original: SSHConfig, submission: SSHProfileSubmission) {
            func changed(_ before: SSHConfig.AuthMethod, _ after: SSHConfig.AuthMethod,
                         passwordEdited: Bool) -> Bool {
                if before.usesPassword && after.usesPassword { return passwordEdited }
                return before != after
            }
            targetChanged = changed(original.authMethod, submission.config.authMethod,
                                    passwordEdited: submission.targetPasswordEdited)
            let before = original.jumpChain
            retainedHops = zip(submission.hops, submission.config.jumpChain).map { draft, hop in
                guard let index = draft.originalIndex, before.indices.contains(index),
                      !changed(before[index].authMethod, hop.authMethod,
                               passwordEdited: draft.passwordEdited) else { return nil }
                return index
            }
        }

        func apply(to override: inout DeviceKeyOverride) {
            if targetChanged {
                override.targetKeyID = nil
                override.targetFallbackKeyIDs = nil
            }
            let previous = override
            func key(at index: Int) -> UUID? {
                index == 0 ? previous.jumpHostKeyID : previous.extraJumpHostKeyIDs?[String(index)]
            }
            let first = retainedHops.first ?? nil
            override.jumpHostKeyID = first.flatMap(key)
            if first != 0 { override.jumpHostFallbackKeyIDs = nil }
            var extra = [String: UUID]()
            for (index, source) in retainedHops.enumerated().dropFirst() {
                extra[String(index)] = source.flatMap(key)
            }
            override.extraJumpHostKeyIDs = extra.isEmpty ? nil : extra
        }
    }
}

private extension SSHConfig {
    func applyingRetryEdits(from original: SSHConfig, submission: SSHProfileSubmission,
                            edits: SSHRetryProfileUpdate.KeyEdits, didEditAutoStart: Bool) -> SSHConfig {
        let edited = submission.config
        // The failed session can contain a one-shot launch command, a mux
        // resume target and locally resolved keys. Start with the stored
        // config and copy only the edits made in the retry form.
        var saved = self
        let accountChanged = edited.host != original.host || edited.port != original.port ||
            edited.username != original.username
        let routeChanged = !original.hasSameJumpRoute(as: edited)
        if accountChanged {
            saved.host = edited.host
            saved.port = edited.port
            saved.username = edited.username
            saved.fallbackKeyIDs = nil
        }
        if accountChanged || routeChanged { saved.hssShorthand = nil }
        if original.host != edited.host || routeChanged { saved.cachedIP = nil }
        if original.host != edited.host { saved.cloudInstanceLabel = nil }

        if edits.targetChanged {
            saved.authMethod = edited.authMethod
            saved.fallbackKeyIDs = nil
        }

        let storedHops = jumpChain
        saved.jumpChain = edited.jumpChain.enumerated().map { index, hop in
            guard let source = edits.retainedHops[index] else {
                var changed = hop
                changed.fallbackKeyIDs = nil
                return changed
            }
            let stored = storedHops[source]
            // A hop's location, list position and key can all change independently.
            // Keep the synced credential (including its hints) on a route-only edit.
            var result = stored
            if hop.host != stored.host || hop.port != stored.port || hop.username != stored.username {
                result.host = hop.host
                result.port = hop.port
                result.username = hop.username
                result.fallbackKeyIDs = nil
                result.tsshRelay = nil
            }
            return result
        }

        func copyEdit<Value: Equatable>(_ field: WritableKeyPath<SSHConfig, Value>) {
            if edited[keyPath: field] != original[keyPath: field] {
                saved[keyPath: field] = edited[keyPath: field]
            }
        }
        // The form collapses disabled agents to defaults and trims commands.
        // These normalizations alone aren't edits to the profile.
        if original.agentConfig.enabled || edited.agentConfig.enabled { copyEdit(\.agentConfig) }
        if original.gpgAgentConfig.enabled || edited.gpgAgentConfig.enabled { copyEdit(\.gpgAgentConfig) }
        copyEdit(\.askpassConfig)
        copyEdit(\.portForwardConfig)
        if edited.trimmedRetryCommand != original.trimmedRetryCommand ||
            edited.launchCommandMode != original.launchCommandMode {
            saved.copyLaunchCommand(from: edited)
        }
        if didEditAutoStart || edited.retryMultiplexer != original.retryMultiplexer {
            saved.copyAutoStart(from: edited)
        } else if edited.rexAutoEnable,
                  (edited.rexSessionJoinMode ?? .server) != (original.rexSessionJoinMode ?? .server) {
            saved.rexSessionJoinMode = edited.rexSessionJoinMode
        }

        // Keep hints for synced keys that only exist on a different device.
        let keys = saved.profileKeyIDs
        if keys != profileKeyIDs {
            var hints = saved.keyResolutionHints?.filter { keys.contains($0.key) } ?? [:]
            hints.merge(edited.keyResolutionHints?.filter { keys.contains($0.key) } ?? [:]) { _, new in new }
            saved.keyResolutionHints = hints.isEmpty ? nil : hints
        }
        return saved
    }

    var profileKeyIDs: Set<String> {
        Set(([authMethod] + jumpChain.map(\.authMethod)).compactMap { $0.keyID?.uuidString })
    }

    var trimmedRetryCommand: String {
        (launchCommand ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var retryMultiplexer: TmuxLaunchSelection {
        TmuxLaunchSelection(tmuxEnabled: tmuxAutoEnable, mode: tmuxAutoMode,
                            herdrEnabled: herdrAutoEnable, zmxEnabled: zmxAutoEnable,
                            herdrMode: herdrAutoMode, herdrCoreEnabled: herdrCoreAutoEnable,
                            rexEnabled: rexAutoEnable, rexServerKind: rexServerKind ?? .rex)
    }
}
