import Foundation

/// Optional destination for Edit & Retry. The connection form supplies the
/// same password-free configuration it would use to create a new profile.
struct SSHRetryProfileUpdate {
    let name: String
    private let profileID: UUID
    private let original: SSHConfig
    private let update: (ConnectionProfile) throws -> Void

    struct Unavailable: LocalizedError {
        var errorDescription: String? { String(localized: "This profile is unavailable.") }
    }

    init?(profileID: UUID, original: SSHConfig, update: @escaping (ConnectionProfile) throws -> Void) {
        guard let profile = Self.profile(for: profileID, matching: original) else { return nil }
        self.name = profile.displayStringWithFolder
        self.profileID = profileID
        self.original = original
        self.update = update
    }

    private static func profile(for id: UUID, matching original: SSHConfig) -> ConnectionProfile? {
        guard let profile = ConnectionProfileManager.shared.profile(for: id),
              !profile.isDeleted, profile.connectionProtocol == .ssh,
              profile.sshConfig.host == original.host,
              profile.sshConfig.reachesSameAccount(as: original) else { return nil }
        return profile
    }

    func save(_ edited: SSHConfig, savePasswords: () throws -> Void) throws {
        // The original profile may have moved, changed or been deleted while
        // the form was open. Keep the latest metadata and unrelated edits.
        guard var profile = Self.profile(for: profileID, matching: original) else { throw Unavailable() }
        try savePasswords()
        let saved = profile.sshConfig.applyingRetryEdits(from: original, to: edited)
        guard saved != profile.sshConfig else { return }
        profile.sshConfig = saved
        try update(profile)
    }
}

private extension SSHConfig {
    func applyingRetryEdits(from original: SSHConfig, to edited: SSHConfig) -> SSHConfig {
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

        if edited.authMethod.usesPassword || edited.authMethod != original.authMethod {
            saved.authMethod = edited.authMethod
            saved.fallbackKeyIDs = nil
        }

        let originalHops = original.jumpChain
        let storedHops = saved.jumpChain
        saved.jumpChain = edited.jumpChain.enumerated().map { index, hop in
            if originalHops.indices.contains(index), storedHops.indices.contains(index),
               hop.matchesRetryHop(originalHops[index], stored: storedHops[index]) {
                return storedHops[index]
            }
            var changed = hop
            changed.fallbackKeyIDs = nil
            return changed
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
        if edited.trimmedRetryCommand != original.trimmedRetryCommand {
            saved.launchCommand = edited.launchCommand
        }
        copyEdit(\.launchCommandMode)
        if edited.retryMultiplexer != original.retryMultiplexer {
            // The picker controls these mutually exclusive fields as a unit.
            saved.tmuxAutoEnable = edited.tmuxAutoEnable
            saved.tmuxAutoMode = edited.tmuxAutoMode
            saved.herdrAutoEnable = edited.herdrAutoEnable
            saved.herdrAutoMode = edited.herdrAutoMode
            saved.zmxAutoEnable = edited.zmxAutoEnable
            saved.herdrCoreAutoEnable = edited.herdrCoreAutoEnable
            saved.rexAutoEnable = edited.rexAutoEnable
            saved.rexServerKind = edited.rexServerKind
            saved.rexSessionJoinMode = edited.rexSessionJoinMode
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

private extension SSHConfig.JumpHostConfig {
    func matchesRetryHop(_ original: Self, stored: Self) -> Bool {
        guard host == original.host, port == original.port, username == original.username else { return false }
        // A resolved password may have been inline on the failed session.
        // Compare the form's save choice to the stored reference instead.
        if authMethod.usesPassword { return authMethod == stored.authMethod }
        return authMethod == original.authMethod
    }
}
