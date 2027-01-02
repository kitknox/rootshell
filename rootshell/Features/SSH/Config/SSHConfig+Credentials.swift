import Foundation

extension SSHConfig.JumpHostConfig {
    /// Validate the jump host configuration
    var isValid: Bool {
        let basicValid = !host.isEmpty && !username.isEmpty && port > 0 && port <= 65535

        switch authMethod {
        case .password(let pwd):
            return basicValid && !pwd.isEmpty
        case .savedPassword:
            // Valid if we have a saved password for this jump host
            return basicValid && SSHPasswordManager.shared.hasPassword(host: host, port: port, username: username)
        case .key(let keyID):
            // Use hint-enhanced resolution for cross-device key support
            let hint = keyResolutionHints?[keyID.uuidString]
            return basicValid && SSHKeyManager.shared.resolveKey(id: keyID, hint: hint) != nil
        case .none:
            return basicValid  // No additional auth validation needed for none
        case .keyboardInteractive:
            return basicValid  // Server drives the prompts; no stored credential required
        case .unknown:
            return false       // Auth method from a newer app version; not usable here
        }
    }
}

extension SSHConfig {
    /// Resolves the auth method by loading saved password if needed
    /// - Returns: A copy of this config with password resolved from Keychain
    /// - Throws: If saved password cannot be loaded
    @MainActor
    func resolvedConfig() async throws -> SSHConfig {
        var resolved = self

        // Resolve target auth
        if case .savedPassword = authMethod {
            let password = try await SSHPasswordManager.shared.loadPassword(
                host: host,
                port: port,
                username: username,
                batchMode: shellOptions.batch
            )
            resolved.authMethod = .password(password)
            resolved.usedSavedPassword = true
        }

        // Resolve jump host auth if needed
        var chain = resolved.jumpChain
        for index in chain.indices {
            chain[index].batchMode = shellOptions.batch
            guard case .savedPassword = chain[index].authMethod else { continue }
            let jumpPassword = try await SSHPasswordManager.shared.loadPassword(
                host: chain[index].host,
                port: chain[index].port,
                username: chain[index].username,
                batchMode: shellOptions.batch
            )
            chain[index].authMethod = .password(jumpPassword)
            chain[index].usedSavedPassword = true
        }
        resolved.jumpChain = chain

        return resolved
    }

    /// For another connection to the same host, e.g. a split. An Every Time
    /// password read from the Keychain is asked for again; a typed one is kept.
    @MainActor
    func forNewSplit() -> SSHConfig {
        func asksEveryTime(_ host: String, _ port: Int, _ username: String) -> Bool {
            SSHPasswordManager.shared.findPassword(host: host, port: port, username: username)?.authRequirement == .perUse
        }
        var config = self
        if usedSavedPassword, authMethod.isPassword, asksEveryTime(host, port, username) {
            config.authMethod = .savedPassword
        }
        config.jumpChain = jumpChain.map { hop in
            var hop = hop
            if hop.usedSavedPassword, hop.authMethod.isPassword, asksEveryTime(hop.host, hop.port, hop.username) {
                hop.authMethod = .savedPassword
            }
            return hop
        }
        return config
    }

    /// Validate the configuration
    var isValid: Bool {
        let basicValid = !host.isEmpty && !username.isEmpty && port > 0 && port <= 65535

        // Validate target auth method
        let targetAuthValid: Bool
        switch authMethod {
        case .password(let pwd):
            targetAuthValid = basicValid && !pwd.isEmpty
        case .savedPassword:
            // Valid if we have a saved password for this connection
            targetAuthValid = basicValid && SSHPasswordManager.shared.hasPassword(host: host, port: port, username: username)
        case .key(let keyID):
            // Use hint-enhanced resolution for cross-device key support
            let hint = keyResolutionHints?[keyID.uuidString]
            targetAuthValid = basicValid && SSHKeyManager.shared.resolveKey(id: keyID, hint: hint) != nil
        case .none:
            targetAuthValid = basicValid  // No additional auth validation needed for none
        case .keyboardInteractive:
            targetAuthValid = basicValid  // Server drives the prompts; no stored credential required
        case .unknown:
            targetAuthValid = false       // Auth method from a newer app version; not usable here
        }

        return targetAuthValid && jumpChain.allSatisfy(\.isValid)
    }
}
