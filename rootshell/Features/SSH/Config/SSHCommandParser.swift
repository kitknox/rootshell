//
//  SSHCommandParser.swift
//  rootshell
//
//  Parses SSH command-line arguments into SSHConfig for internal SSH client integration
//

@preconcurrency import Citadel
import NIOSSH
import Foundation
import os.log

/// Parser for SSH command-line arguments
@MainActor
struct SSHCommandParser {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SSHCommandParser")

    /// Result of parsing an SSH command
    enum ParseResult {
        /// Successfully parsed with complete config (has auth method)
        case success(SSHConfig)
        /// Parsed but needs password (no key match, no stored password)
        case needsPassword(PartialSSHConfig)
        /// Parse error with message
        case error(String)
        /// User requested help (bare ssh, -h, or --help)
        case help
        case output(String, stderr: Bool)
    }

    /// Partial config when password is needed
    struct PartialSSHConfig: Sendable {
        var host: String
        var port: Int
        var username: String
        var jumpHost: SSHConfig.JumpHostConfig?
        var extraJumpHosts: [SSHConfig.JumpHostConfig]? = nil
        var agentConfig: SSHAgentConfig
        var portForwardConfig: PortForwardConfig
        var cachedIP: String?
        var tmuxAutoEnable: Bool = false
        var tmuxAutoMode: TmuxAutoMode = .regular
        var herdrAutoEnable: Bool = false
        var herdrAutoMode: HerdrAutoMode = .regular
        var zmxAutoEnable: Bool = false
        var rexAutoEnable: Bool = false
        var rexServerKind: RexServerKind?
        var rexSessionJoinMode: RexSessionJoinMode?
        var remoteCommand: String?
        var remoteCommandPolicy: SSHConfig.RemoteCommandPolicy = .verbatim
        /// Per-profile multiplexer session name, carried through the password
        /// prompt round-trip. Not settable from the command line.
        var multiplexerSessionName: String?
        var shellOptions = SSHConfig.ShellOptions()

        /// Convert to full SSHConfig with password
        func toSSHConfig(password: String) -> SSHConfig {
            var config = SSHConfig(
                host: host,
                port: port,
                username: username,
                password: password,
                cachedIP: cachedIP,
                jumpHost: jumpHost,
                agentConfig: agentConfig,
                portForwardConfig: portForwardConfig,
                tmuxAutoEnable: tmuxAutoEnable,
                tmuxAutoMode: tmuxAutoMode
            )
            config.herdrAutoEnable = herdrAutoEnable
            config.herdrAutoMode = herdrAutoMode
            config.zmxAutoEnable = zmxAutoEnable
            config.rexAutoEnable = rexAutoEnable
            config.rexServerKind = rexServerKind
            config.rexSessionJoinMode = rexSessionJoinMode
            config.multiplexerSessionName = multiplexerSessionName
            config.shellOptions = shellOptions
            config.remoteCommand = remoteCommand
            config.extraJumpHosts = extraJumpHosts
            config.remoteCommandPolicy = remoteCommandPolicy
            return config
        }
    }

    static var version: String { "\(TerminalIdentity.name) \(TerminalIdentity.version)\n" }

    static func parse(command: String, bootstrap: Bool = false) -> ParseResult {
        let input = SSHCommandLine.tokenize(command)
        guard !input.unterminatedQuote else { return .error("Unterminated quote or escape") }
        return parse(argv: input.tokens.map(\.text), bootstrap: bootstrap)
    }

    static func parse(argv: [String], headless: Bool = false, bootstrap: Bool = false) -> ParseResult {
        do {
            let options = try SSHClientOptions.parse(argv, optionsAfterDestination: !bootstrap)
            switch options.action {
            case .help: return .help
            case .version: return .output(version, stderr: true)
            case .query(let name):
                guard let result = query(name) else { return .error("Unsupported query \"\(name)\"") }
                return .output(result + "\n", stderr: false)
            case .dump:
                return .output(options.configuration(defaultUser: UserPreferences.effectiveUsername) + "\n", stderr: false)
            case .connect:
                // Bootstrap clients have their own credential prompts and host
                // verification callbacks. Never promise a policy they cannot enforce.
                if bootstrap && (options.connection.batchMode == true || options.connection.strictHostKeyChecking) {
                    return .error("BatchMode and StrictHostKeyChecking are unsupported for Mosh and TSSH")
                }
                if headless && options.command?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    return .error("A remote command is required. Use ssh user@host 'command'.")
                }
                return connection(options, headless: headless)
            }
        } catch let error as SSHCommandLine.UsageError {
            return .error(error.message)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // Only report capabilities of the embedded client. NIOSSH's built-ins
    // are internal; the extra algorithms come from Citadel's .all settings.
    private static func query(_ name: String) -> String? {
        let algorithms = SSHAlgorithms.all
        let aead = ["aes256-gcm@openssh.com", "aes128-gcm@openssh.com"]
        var values: [String]
        switch name.lowercased() {
        case "help":
            values = ["addressfamily", "cipher", "cipher-auth", "compression", "kex",
                      "key", "key-cert", "key-plain", "key-sig", "mac", "protocol-version", "sig"]
        case "key", "key-cert", "key-plain", "key-sig", "sig", "hostkeyalgorithms", "pubkeyacceptedalgorithms":
            let builtin = ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"]
            guard case .add(let extra) = algorithms.publicKeyAlgorihtms else { return nil }
            let plain = builtin + extra.map { $0.0.publicKeyPrefix }
            let certificates = builtin.map { $0 + "-cert-v01@openssh.com" } + extra.compactMap { $0.0.certifiedKeyPrefix }
            let signatures = builtin + extra.map { $0.1.signaturePrefix }
            switch name.lowercased() {
            case "key": values = plain + certificates
            case "key-cert": values = certificates
            case "key-plain": values = plain
            case "sig": values = signatures
            default: values = signatures + certificates
            }
        case "protocol-version": values = ["2"]
        case "addressfamily": values = ["inet", "inet6", "any"]
        case "compression": values = ["none"]
        case "cipher-auth": values = aead
        case "cipher", "ciphers", "mac", "macs":
            guard case .add(let schemes) = algorithms.transportProtectionSchemes else { return nil }
            values = name.lowercased().hasPrefix("mac") ? schemes.flatMap { $0.macNames } : aead + schemes.map { $0.cipherName }
        case "kex", "kexalgorithms":
            let kex = algorithms.preferredKeyExchangeAlgorithms ?? []
            values = kex.flatMap { $0.keyExchangeAlgorithmNames.map(String.init) }
            values += ["ecdh-sha2-nistp384", "ecdh-sha2-nistp256", "ecdh-sha2-nistp521",
                       "curve25519-sha256", "curve25519-sha256@libssh.org"]
            if case .add(let extra) = algorithms.keyExchangeAlgorithms {
                values += extra.flatMap { $0.keyExchangeAlgorithmNames.map(String.init) }
            }
        default: return nil
        }
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }.joined(separator: "\n")
    }

    /// Shared SSH/SCP credential resolution. Build session settings once so
    /// key, saved password and prompted password paths cannot diverge.
    static func connection(_ options: SSHClientOptions, headless: Bool) -> ParseResult {
        let settings = options.connection
        let batch = headless || settings.batchMode == true
        if headless {
            guard settings.batchMode != false else { return .error("Noninteractive SSH requires batch mode") }
            guard options.forwardAgent != true, options.forwards.isEmpty, !options.noSession,
                  options.extensions.isSubset(of: ["--path"]), options.tty != "yes", options.tty != "force" else {
                return .error("Noninteractive SSH does not support forwarding, shell wrappers or PTY allocation")
            }
        }
        if !headless && !options.noSession {
            if options.nullStdin == true && (options.command == nil || ["yes", "force"].contains(options.tty ?? "")) {
                return .error("Use -n with a remote command and no PTY")
            }
            if (options.tty == "no" || options.nullStdin == true) && options.forwardAgent == true {
                return .error("Agent forwarding requires a PTY")
            }
        }
        let host = settings.hostname ?? options.host
        let user = settings.user ?? UserPreferences.effectiveUsername
        let port = settings.port ?? 22
        var chain: [SSHConfig.JumpHostConfig] = []
        if let jump = settings.jump {
            guard let hops = jumpHostChain(jump, defaultUsername: user, batch: batch) else {
                return .error(batch ? "No noninteractive authentication available for jump host" : "Invalid jump host")
            }
            if !hops.isEmpty && (settings.addressFamily ?? "any") != "any" {
                return .error("AddressFamily is only supported on direct connections")
            }
            chain = hops
        }
        if batch && options.forwardAgent == true {
            return .error("Agent forwarding may require approval and is unavailable in batch mode")
        }
        let agent: SSHAgentConfig = options.forwardAgent == true
            ? .withAllKeys(mode: options.autoApprove ? .autoApprove : .sessionApprove) : .disabled
        let partial = PartialSSHConfig(
            host: host, port: port, username: user, jumpHost: chain.first,
            extraJumpHosts: chain.count > 1 ? Array(chain.dropFirst()) : nil,
            agentConfig: agent, portForwardConfig: options.forwards.isEmpty ? .none : PortForwardConfig(forwards: options.forwards),
            cachedIP: findHistoryEntry(username: user, host: host, port: port)?.cachedIP,
            tmuxAutoEnable: options.extensions.contains("--tmux"),
            herdrAutoEnable: !options.extensions.isDisjoint(with: ["--herdr", "--herdr-control"]),
            herdrAutoMode: options.extensions.contains("--herdr-control") ? .control : .regular,
            zmxAutoEnable: options.extensions.contains("--zmx"),
            remoteCommand: options.command,
            remoteCommandPolicy: options.extensions.contains("--path") ? .prependPATH : .verbatim,
            shellOptions: .init(addressFamily: settings.addressFamily, batch: batch, strict: settings.strictHostKeyChecking,
                                compressionRequested: settings.compression == true,
                                quiet: options.quiet, verbosity: options.verbosity, noSession: options.noSession,
                                nullStdin: options.nullStdin == true, noTTY: options.tty == "no")
        )
        var config = partial.toSSHConfig(password: "")
        if settings.preferredAuth == "none" {
            config.authMethod = .none
        } else if let identity = settings.identity {
            guard let key = findKeyByIdentityPath(identity) else { return .error("No matching rootshell identity for -i") }
            config.authMethod = .key(key)
        } else if let key = findMatchingKey(for: user, host: host, batch: batch) {
            config.authMethod = .key(key)
        } else {
            let saved = SSHPasswordManager.shared.findPassword(host: host, port: port, username: user)
            guard let auth = defaultAuthentication(saved: saved, batch: batch, keys: defaultKeys(batch: batch)) else {
                return batch ? .error("No noninteractive authentication available for batch mode") : .needsPassword(partial)
            }
            config.authMethod = auth.method
            config.fallbackKeyIDs = auth.fallbacks
        }
        return .success(config)
    }

    // MARK: - Private Helpers

    /// Destinations and batch jump hosts use the same credential priority
    /// after history lookup. A password that needs approval must not hide a key.
    static func defaultAuthentication(
        saved: SSHSavedPassword?, batch: Bool, keys: @autoclosure () -> [UUID]
    ) -> (method: SSHConfig.AuthMethod, fallbacks: [UUID]?)? {
        if let saved, !batch || SSHPasswordManager.shared.canUseInBatch(saved) {
            return (.savedPassword, nil)
        }
        let candidates = keys()
        guard let primary = candidates.first else { return nil }
        return (.key(primary), candidates.count > 1 ? Array(candidates.dropFirst()) : nil)
    }

    /// Filter implicit identities before choosing the primary. Explicit -i
    /// identities are never substituted and are checked again by the loader.
    private static func defaultKeys(batch: Bool) -> [UUID] {
        let manager = SSHKeyManager.shared
        guard batch else { return manager.defaultKeyIDs }
        return manager.defaultKeyIDs.filter { id in
            guard let key = manager.findKey(id: id) else { return false }
            return !manager.mayRequireInteraction(key)
        }
    }

    /// Builds one jump host per `-J` / `ProxyJump` hop; `none` yields an empty chain.
    /// Interactive hops without a history key retain the normal password prompt.
    static func jumpHostChain(_ raw: String, defaultUsername: String, batch: Bool = false) -> [SSHConfig.JumpHostConfig]? {
        if raw.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("none") == .orderedSame { return [] }
        guard let hops = ProxyJumpSpec.parseList(raw) else { return nil }
        var chain: [SSHConfig.JumpHostConfig] = []
        for hop in hops {
            let user = hop.username ?? defaultUsername
            let method: SSHConfig.AuthMethod
            var fallbacks: [UUID]?
            if let id = findMatchingKey(for: user, host: hop.host, batch: batch) {
                method = .key(id)
                let otherKeys = defaultKeys(batch: batch).filter { $0 != id }
                if !otherKeys.isEmpty { fallbacks = otherKeys }
            } else if batch {
                let saved = SSHPasswordManager.shared.findPassword(host: hop.host, port: hop.portOrDefault, username: user)
                guard let auth = defaultAuthentication(saved: saved, batch: true, keys: defaultKeys(batch: true)) else {
                    return nil
                }
                method = auth.method
                fallbacks = auth.fallbacks
            } else {
                method = .password("")
            }
            chain.append(.init(host: hop.host, port: hop.portOrDefault, username: user,
                               authMethod: method, fallbackKeyIDs: fallbacks))
        }
        return chain
    }

    /// Find an SSH key by identity file path
    /// Matches the filename against key names in the key manager
    static func findKeyByIdentityPath(_ path: String, exactOnly: Bool = false) -> UUID? {
        // Extract filename from path
        let filename = (path as NSString).lastPathComponent
        // Remove common extensions
        let baseName = filename
            .replacingOccurrences(of: ".pub", with: "")
            .replacingOccurrences(of: ".pem", with: "")

        let keys = SSHKeyManager.shared.savedKeys

        // Try exact match first
        if let key = keys.first(where: { $0.name.lowercased() == baseName.lowercased() }) {
            logger.info("Found exact key match for identity '\(baseName)': \(key.name)")
            return key.id
        }

        guard !exactOnly else { return nil }

        // Try prefix match
        if let key = keys.first(where: { $0.name.lowercased().hasPrefix(baseName.lowercased()) }) {
            logger.info("Found prefix key match for identity '\(baseName)': \(key.name)")
            return key.id
        }

        // Try contains match
        if let key = keys.first(where: { $0.name.lowercased().contains(baseName.lowercased()) }) {
            logger.info("Found partial key match for identity '\(baseName)': \(key.name)")
            return key.id
        }

        logger.info("No key match found for identity '\(baseName)'")
        return nil
    }

    /// Find a matching key from connection history or default key
    private static func findMatchingKey(for username: String, host: String, batch: Bool) -> UUID? {
        let historyManager = SSHConnectionHistoryManager.shared
        let keyManager = SSHKeyManager.shared

        // Check connection history for this host - only return key if history shows key auth was used
        for entry in historyManager.entries {
            if entry.host.lowercased() == host.lowercased() &&
               entry.username.lowercased() == username.lowercased() {
                if case .key(let keyID, let fingerprint) = entry.authType {
                    // Verify key still exists (use resolveKey for cross-device support)
                    if let key = keyManager.resolveKey(id: keyID, fingerprint: fingerprint),
                       !batch || !keyManager.mayRequireInteraction(key) {
                        logger.info("Found key from history for \(username)@\(host): \(keyID)")
                        return key.id
                    }
                }
            }
        }

        // Don't fall back to default key here - let the parser check saved passwords first.
        // The default key will be used only if there's no matching history entry and no saved password.
        return nil
    }

    /// Find a connection history entry for the given target
    private static func findHistoryEntry(username: String, host: String, port: Int) -> SSHConnectionHistoryEntry? {
        let historyManager = SSHConnectionHistoryManager.shared

        return historyManager.entries.first { entry in
            entry.host.lowercased() == host.lowercased() &&
            entry.username.lowercased() == username.lowercased() &&
            entry.port == port
        }
    }
}
