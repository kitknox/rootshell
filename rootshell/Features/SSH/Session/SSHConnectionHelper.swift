//
//  SSHConnectionHelper.swift
//  rootshell
//
//  Shared SSH connection utilities: auth method building, host key validation,
//  and SSH connection with jump host / .local / CGNAT support.
//

import Foundation
@preconcurrency import Citadel
import NIOSSH
import NIOCore
import NIOTransportServices
import os.log

/// Shared helpers for building SSH auth methods, host key validators, and connections.
/// Used by SSHCopyID, SCPTransfer, SFTPSession, and other SSH-based features.
@MainActor
enum SSHConnectionHelper {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SSHConnectionHelper")

    /// Hard cap on the NIO TCP-connect wait. Matches CitadelSSHSession's
    /// identical constant (see `45382c5a` for the rationale: 30s accommodates
    /// userspace VPN path setup like Tailscale WireGuard peer wake-up and
    /// DERP-relay fallback). With NIOTSConnectionBootstrap, NWConnection
    /// handles its own connect-timeout internally; this cap is defense in
    /// depth and an upper bound on the cancellation-blackout window for the
    /// pre-Channel phase of `bootstrap.connect(...).get()`.
    private static let tcpConnectTimeoutCap: TimeAmount = .seconds(30)

    /// Bound on Channel.close() / SSHClient.close() awaits. NIO's close future
    /// can park indefinitely waiting on a TCP teardown ACK that never arrives
    /// after the peer/network drops. Matches CitadelSSHSession.cleanupTimeoutSeconds.
    private static let closeTimeoutSeconds: TimeInterval = 2.0

    private static var publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode {
        SettingsStore.shared.value(Settings.Connections.publicKeyAuthProbe) ? .probeThenSign : .signedRequest
    }

    // MARK: - PTY Defaults

    /// OpenSSH-compatible default terminal modes for `pty-req`.
    ///
    /// Mirrors `ssh_tty_make_modes()` in OpenSSH's `ttymodes.c` with the canonical cooked-mode
    /// values used when there is no local termios to read from. Strict servers (notably MikroTik
    /// RouterOS / ROSSSH) gate their CLI banner on seeing explicit `ECHO`, `ICANON`, and `OPOST`
    /// here; sending an empty modes blob causes them to start the shell but never emit the prompt.
    /// RFC 4254 §8 also tells the client to "put any modes it knows about in the stream."
    nonisolated static let defaultPTYTerminalModes: SSHTerminalModes = SSHTerminalModes([
        .VINTR: 3,
        .VQUIT: 28,
        .VERASE: 127,
        .VKILL: 21,
        .VEOF: 4,
        .VEOL: 0,
        .VEOL2: 0,
        .VSTART: 17,
        .VSTOP: 19,
        .VSUSP: 26,
        .VREPRINT: 18,
        .VWERASE: 23,
        .VLNEXT: 22,
        .ISIG: 1,
        .ICANON: 1,
        .ECHO: 1,
        .ECHOE: 1,
        .ECHOK: 1,
        .ECHONL: 0,
        .NOFLSH: 0,
        .IEXTEN: 1,
        .ECHOCTL: 1,
        .ECHOKE: 1,
        .ICRNL: 1,
        .IXON: 1,
        .IXANY: 0,
        .IXOFF: 0,
        .IMAXBEL: 1,
        .OPOST: 1,
        .ONLCR: 1,
        .CS8: 1,
        .TTY_OP_ISPEED: 38400,
        .TTY_OP_OSPEED: 38400,
    ])

    // MARK: - Auth Method Building

    /// Build a Citadel SSHAuthenticationMethod from SSHConfig.AuthMethod.
    ///
    /// `async` so encrypted-key parsing hops off the MainActor via the
    /// async ``SSHKeyManager/loadPrivateKey(id:)`` overload — without
    /// this the bcrypt KDF for password-protected keys runs on the UI
    /// thread for every new SSH connection.
    static func buildAuthMethod(
        username: String,
        authMethod: SSHConfig.AuthMethod,
        sessionName: String = "",
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil,
        batchMode: Bool = false
    ) async throws -> SSHAuthAttempt {
        let lifetime = FallbackAuthLifetime()
        let configured = try await makeConfiguredAuthMethod(
            batchMode: batchMode, lifetime: lifetime,
            username: username,
            authMethod: authMethod,
            sessionName: sessionName,
            onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
        )

        // `.none` already opens with the none method; wrapping would offer it twice.
        if case .none = authMethod {
            return SSHAuthAttempt(configured, lifetime: lifetime)
        }
        return SSHAuthAttempt(.custom(NoneProbeAuthDelegate(username: username, inner: configured)), lifetime: lifetime)
    }

    /// A loaded key with its certificate.
    static func keyCandidate(
        _ variant: SSHPrivateKeyVariant, keyID: UUID, username: String, batchMode: Bool = false
    ) -> SSHAuthKeyCandidate {
        SSHAuthKeyCandidate(
            loaded: variant,
            certifiedKey: SSHKeyManager.shared.usableCertifiedKey(forKeyID: keyID, username: username)
        ) {
            try await loadIdentity(keyID, batchMode: batchMode)
        }
    }

    /// The delegate for a single key. `lifetime` must belong to the attempt, so
    /// a disconnect also dismisses a prompt for the second load.
    static func keyDelegate(
        for candidate: SSHAuthKeyCandidate, username: String, lifetime: FallbackAuthLifetime,
        publicKeyAuthMode: NIOSSHUserAuthenticationOffer.Offer.PrivateKey.AuthenticationMode = .signedRequest
    ) -> NIOSSHClientUserAuthenticationDelegate {
        if candidate.reloadPlainKey != nil {
            return MultiKeyAuthDelegate(
                username: username, candidates: [candidate], publicKeyAuthMode: publicKeyAuthMode, lifetime: lifetime
            )
        }
        return NIOKeyAuthDelegate(
            username: username,
            privateKey: candidate.nioPrivateKey,
            legacyRSAKey: candidate.legacyRSAAuthenticationKey,
            certifiedKey: candidate.certifiedKey,
            publicKeyAuthMode: publicKeyAuthMode
        )
    }

    private static func loadIdentity(_ keyID: UUID, batchMode: Bool) async throws -> SSHPrivateKeyVariant {
        // Renewing managed certificates can launch an interactive browser.
        if !batchMode { try await ManagedCertificateIdentities.ensureFreshCertificate(forKeyID: keyID) }
        try Task.checkCancellation()
        return try await SSHKeyManager.shared.loadPrivateKey(id: keyID, batchMode: batchMode)
    }

    private static func makeConfiguredAuthMethod(
        batchMode: Bool,
        lifetime: FallbackAuthLifetime,
        username: String,
        authMethod: SSHConfig.AuthMethod,
        sessionName: String,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)?
    ) async throws -> SSHAuthenticationMethod {
        func interactive(
            _ inner: NIOSSHClientUserAuthenticationDelegate?, password: String? = nil
        ) -> SSHAuthenticationMethod {
            .custom(KeyboardInteractiveAuthDelegate(
                username: username, sessionName: sessionName, inner: inner,
                autoAnswerPassword: password, lifetime: lifetime,
                onChallenge: onKeyboardInteractiveChallenge ?? { _ in nil }
            ))
        }

        switch authMethod {
        case .password(let password):
            // PAM-only hosts can use a saved password even without a prompt UI.
            return interactive(PasswordAuthDelegate(username: username, password: password), password: password)

        case .key(let keyID):
            let keyVariant = try await loadIdentity(keyID, batchMode: batchMode)
            let candidate = keyCandidate(keyVariant, keyID: keyID, username: username, batchMode: batchMode)

            // Citadel's .rsa shortcut cannot carry a certificate; keep it only for
            // the plain non-probe RSA path so existing behavior is unchanged.
            if onKeyboardInteractiveChallenge == nil, candidate.certifiedKey == nil,
               case .rsa(let rsaKey) = keyVariant, publicKeyAuthMode != .probeThenSign {
                return .rsa(username: username, privateKey: rsaKey)
            }

            let key = keyDelegate(
                for: candidate, username: username, lifetime: lifetime, publicKeyAuthMode: publicKeyAuthMode
            )
            return onKeyboardInteractiveChallenge == nil ? .custom(key) : interactive(key)

        case .savedPassword:
            throw SSHError.invalidConfiguration("Saved password must be resolved before connection")

        case .none:
            let none = NoneAuthDelegate(username: username)
            return onKeyboardInteractiveChallenge == nil ? .custom(none) : interactive(none)

        case .keyboardInteractive:
            return interactive(nil)

        case .unknown(let rawType):
            throw SSHError.invalidConfiguration("Unsupported authentication method '\(rawType)'. Update the app to use this connection.")
        }
    }

    /// True when the auth method for `config` should be built before dialing: building it
    /// may wait on the user (Face ID for a protected or Secure Enclave key or a saved
    /// password, an external agent's unlock, browser sign-in to renew a managed
    /// certificate), or may fail at once on local state (a missing or locked key, an agent
    /// key synced to a device without that agent), which should not wait out a connect timeout.
    static func shouldPrepareAuthBeforeDialing(for config: SSHConfig) -> Bool {
        switch config.authMethod {
        case .password, .none, .keyboardInteractive:
            return false
        case .savedPassword, .unknown:
            return true
        case .key(let keyID):
            // Fallback keys are only loaded during the SSH handshake.
            guard let key = SSHKeyManager.shared.findKey(id: keyID) else { return true }
            return SSHKeyManager.shared.mayRequireInteraction(key)
        }
    }

    /// Builds the auth method while `dial` runs (DNS and the TCP connect), and returns once
    /// both are done; Citadel takes the method when the SSH handshake starts. With
    /// `prepareAuthFirst` it is built before dialing instead: a prompt on an open connection
    /// would count against the server's LoginGraceTime.
    static func dial<Dialed: Sendable, Auth>(
        buildingAuth buildAuth: @escaping () async throws -> Auth,
        prepareAuthFirst: Bool,
        dial: () async throws -> Dialed,
        discard: @escaping @Sendable (Dialed) async -> Void
    ) async throws -> (dialed: Dialed, auth: Auth) {
        if prepareAuthFirst {
            let auth = try await buildAuth()
            return (try await dial(), auth)
        }
        async let pendingAuth = buildAuth()
        let dialed: Dialed
        do {
            dialed = try await dial()
        } catch {
            // Credential errors are permanent; report one over the dial error so the
            // retry classifier stops instead of redialing.
            if !Task.isCancelled {
                _ = try await pendingAuth
            }
            throw error
        }
        do {
            return (dialed, try await pendingAuth)
        } catch {
            // Bounded, like other failure cleanup: a half-dead socket can park close.
            _ = try? await withTimeout(seconds: Self.closeTimeoutSeconds) {
                await discard(dialed)
            }
            throw error
        }
    }

    /// Pre-resolves `.local` to a routable IPv4 (or the cached IP) and CGNAT hosts to IPv4,
    /// keeping NWConnection on one deterministic family.
    static func resolveDirectConnectHost(for config: SSHConfig) async throws -> String {
        if let ip = try await NetworkAddressUtils.requestedAddress(hostname: config.host, family: config.shellOptions.addressFamily) {
            return ip
        }
        if config.host.hasSuffix(".local") {
            if let ipv4 = await NetworkAddressUtils.resolveToRoutableIPv4(hostname: config.host) {
                logger.info("Resolved \(config.host) to IPv4: \(ipv4)")
                SSHDebugLogger.shared.event("CONN", "resolve mode=local ip=\(ipv4)")
                return ipv4
            }
            if let cachedIP = config.cachedIP {
                logger.info("Using cached IP for \(config.host): \(cachedIP)")
                SSHDebugLogger.shared.event("CONN", "resolve mode=cached ip=\(cachedIP)")
                return cachedIP
            }
        } else if let cgnatIP = await NetworkAddressUtils.resolveToCGNATIPv4(hostname: config.host) {
            logger.info("Detected CGNAT, forcing IPv4: \(cgnatIP)")
            SSHDebugLogger.shared.event("CONN", "resolve mode=cgnat ip=\(cgnatIP)")
            return cgnatIP
        }
        SSHDebugLogger.shared.event("CONN", "resolve mode=fallback host=\(config.host)")
        return config.host
    }

    /// Build auth method from SSHConfig, with multi-key fallback support
    static func buildAuthMethod(
        for config: SSHConfig,
        sessionName: String? = nil,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> SSHAuthAttempt {
        try await buildAuthAttempt(
            batchMode: config.shellOptions.batch, username: config.username, authMethod: config.authMethod, fallbackKeyIDs: config.fallbackKeyIDs,
            sessionName: sessionName ?? config.displayName, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
        )
    }

    /// Build auth method from JumpHostConfig, with multi-key fallback support
    static func buildAuthMethod(
        for jumpConfig: SSHConfig.JumpHostConfig,
        sessionName: String? = nil,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> SSHAuthAttempt {
        try await buildAuthAttempt(
            batchMode: jumpConfig.batchMode, username: jumpConfig.username, authMethod: jumpConfig.authMethod, fallbackKeyIDs: jumpConfig.fallbackKeyIDs,
            sessionName: sessionName ?? "[Jump Host] \(jumpConfig.displayName)", onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
        )
    }

    private static func buildAuthAttempt(
        batchMode: Bool, username: String, authMethod: SSHConfig.AuthMethod, fallbackKeyIDs: [UUID]?,
        sessionName: String, onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)?
    ) async throws -> SSHAuthAttempt {
        if case .key(let keyID) = authMethod, let fallbackKeyIDs, !fallbackKeyIDs.isEmpty {
            return try await buildMultiKeyAuth(
                batchMode: batchMode, username: username, primaryKeyID: keyID, fallbackKeyIDs: fallbackKeyIDs,
                sessionName: sessionName, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
            )
        }
        return try await buildAuthMethod(
            username: username, authMethod: authMethod, sessionName: sessionName,
            onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge, batchMode: batchMode
        )
    }

    /// Build a multi-key auth method that tries primary key then fallbacks in order
    private static func buildMultiKeyAuth(
        batchMode: Bool,
        username: String,
        primaryKeyID: UUID,
        fallbackKeyIDs: [UUID],
        sessionName: String = "",
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> SSHAuthAttempt {
        let primaryKey = try await loadIdentity(primaryKeyID, batchMode: batchMode)
        let primary = keyCandidate(primaryKey, keyID: primaryKeyID, username: username, batchMode: batchMode)

        // Loading can prompt for Touch ID or certificate sign-in. Wait until
        // the server asks for another public key before doing either.
        let fallbacks = fallbackKeyIDs.map { fallbackID -> MultiKeyAuthDelegate.FallbackLoader in
            {
                try await loadFallback(keyID: fallbackID) {
                    let key = try await loadIdentity(fallbackID, batchMode: batchMode)
                    try Task.checkCancellation()
                    return keyCandidate(key, keyID: fallbackID, username: username, batchMode: batchMode)
                }
            }
        }
        let multiKey = MultiKeyAuthDelegate(
            username: username, candidates: [primary], fallbacks: fallbacks, publicKeyAuthMode: publicKeyAuthMode
        )
        guard let onChallenge = onKeyboardInteractiveChallenge else {
            return SSHAuthAttempt(.custom(multiKey), lifetime: multiKey.lifetime)
        }
        // Wrap so the server can demand keyboard-interactive after the key (2FA).
        let method = SSHAuthenticationMethod.custom(KeyboardInteractiveAuthDelegate(
            username: username,
            sessionName: sessionName,
            inner: multiKey,
            lifetime: multiKey.lifetime,
            onChallenge: onChallenge
        ))
        return SSHAuthAttempt(method, lifetime: multiKey.lifetime)
    }

    /// Missing, locked legacy or unusable keys can be skipped. A cancelled
    /// prompt or failed interactive sign-in ends this authentication attempt.
    static func loadFallback(
        keyID: UUID, load: () async throws -> SSHAuthKeyCandidate
    ) async throws -> SSHAuthKeyCandidate? {
        try Task.checkCancellation()
        do {
            return try await load()
        } catch {
            try Task.checkCancellation()
            // A reference synced to an unsupported device cannot prompt here.
            if case SSHKeyManager.LoadError.nativeSecurityKeyUnavailable = error { return nil }
            if InitialConnectRetry.isPermanentCredentialFailure(error) { throw error }
            logger.warning("Failed to load fallback key \(keyID.uuidString): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Host Key Validation

    /// Build a host key validator using CitadelHostKeyValidatorDelegate + KnownHostsManager.
    ///
    /// Resolves the trusted host CAs that apply to `host` (from `HostCAManager`)
    /// and hands them to the delegate, so a server presenting a CA-signed host
    /// certificate validates without prompting. CA validation is wired for every
    /// caller here; the matching connection must also advertise host-certificate
    /// algorithms (see `hostCertificateProtocolOptions(forHost:)`) for the server
    /// to actually send a certificate.
    static func buildHostKeyValidator(
        for host: String,
        port: Int,
        label: String? = nil,
        onValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    ) -> SSHHostKeyValidator {
        let trustedCAKeys = HostCAManager.shared.trustedCAKeys(forHost: host)
        let dnsVerification = SettingsStore.shared.value(Settings.HostTrust.verifyHostKeyDNS)
        let dnsProvider = SettingsStore.shared.value(Settings.HostTrust.verifyHostKeyDNSResolver)
        // Started now so the SSHFP lookup overlaps TCP connect and key exchange.
        let sshfpLookup: Task<SSHFPLookupResult?, Never>? = dnsVerification == .off ? nil : Task.detached {
            await SSHFPResolver.lookup(hostname: host, mode: dnsVerification, provider: dnsProvider)
        }
        let delegate = CitadelHostKeyValidatorDelegate(
            hostname: host,
            port: port,
            label: label,
            trustedCAKeys: trustedCAKeys,
            dnsVerification: dnsVerification,
            sshfpLookup: sshfpLookup,
            onValidation: onValidation
        )
        return .custom(delegate)
    }

    /// Protocol options that advertise OpenSSH host-certificate algorithms when a
    /// configured CA applies to `host`, so a certificate-capable server presents a
    /// host certificate. Empty when no CA matches, leaving negotiation unchanged.
    static func hostCertificateProtocolOptions(forHost host: String) -> Set<SSHProtocolOption> {
        HostCAManager.shared.hasCA(forHost: host) ? [.advertiseHostCertificateAlgorithms] : []
    }

    // MARK: - Jump Chain

    /// Jumps from a connected first hop through `hops` (the chain after hop 1) and
    /// returns each hop's client in order. Every hop rides a DirectTCPIP child of
    /// `first`, so closing `first` tears down the whole chain; the caller keeps owning it.
    static func jumpThrough(
        _ hops: [SSHConfig.JumpHostConfig],
        from first: SSHClient,
        auth: (SSHConfig.JumpHostConfig) async throws -> SSHAuthAttempt,
        hostKeyValidator: (SSHConfig.JumpHostConfig, _ hopNumber: Int) async -> SSHHostKeyValidator
    ) async throws -> [SSHClient] {
        var clients: [SSHClient] = []
        let firstBox = CancellationSSHClientBox(first)
        for (offset, hop) in hops.enumerated() {
            let hopNumber = offset + 2
            logger.info("Jumping to hop \(hopNumber): \(hop.host):\(hop.port)")
            let hopAuth = try await auth(hop)
            var settings = SSHClientSettings(
                host: hop.host,
                port: hop.port,
                authenticationMethod: { hopAuth.method },
                hostKeyValidator: await hostKeyValidator(hop, hopNumber)
            )
            settings.algorithms = .all
            settings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
            settings.protocolOptions = hostCertificateProtocolOptions(forHost: hop.host)
            let current = clients.last ?? first
            let next = try await withTaskCancellationHandler {
                try await hopAuth.jump(from: current, settings: settings)
            } onCancel: {
                Task { try? await firstBox.client.close() }
            }
            if Task.isCancelled { throw CancellationError() }
            clients.append(next)
        }
        // NIO owns each hop's channel, so dropping an intermediate client doesn't close it.
        return clients
    }

    /// `jumpThrough` with the shared auth and host-key builders.
    static func jumpThrough(
        _ hops: [SSHConfig.JumpHostConfig],
        from first: SSHClient,
        onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> [SSHClient] {
        try await jumpThrough(hops, from: first, auth: { hop in
            try await buildAuthMethod(for: hop, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
        }, hostKeyValidator: { hop, hopNumber in
            buildHostKeyValidator(for: hop.host, port: hop.port, label: "[Jump Host \(hopNumber)]", onValidation: onHostKeyValidation)
        })
    }

    // MARK: - SSH Connection

    /// Connect to an SSH host with full support for jump hosts, .local resolution, and CGNAT detection.
    /// - Parameters:
    ///   - config: The SSH configuration
    ///   - onHostKeyValidation: Callback for host key validation prompts
    ///   - onKeyboardInteractiveChallenge: Callback for keyboard-interactive (RFC 4256)
    ///     prompts (2FA/OTP/PAM). Pass nil for non-interactive callers — keyboard-interactive
    ///     auth will then fail rather than prompt.
    ///   - channelWindowSize: Receive window for the target's channels; nil keeps the default.
    /// - Returns: A tuple of (target SSH client, optional jump client for cleanup)
    static func connect(
        config: SSHConfig,
        onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil,
        channelWindowSize: Int? = nil
    ) async throws -> (client: SSHClient, jumpClient: SSHClient?) {
        logger.info("Connecting to \(config.host):\(config.port)")

        if let jumpConfig = config.jumpHost {
            // Connect via jump host
            logger.info("Connecting via jump host: \(jumpConfig.host)")

            let jumpAuth = try await buildAuthMethod(for: jumpConfig, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
            let jumpHostKeyValidator = buildHostKeyValidator(
                for: jumpConfig.host, port: jumpConfig.port, label: "[Jump Host]", onValidation: onHostKeyValidation
            )

            // Check for CGNAT on jump host
            let jumpConnectHost: String
            if let cgnatIP = await NetworkAddressUtils.resolveToCGNATIPv4(hostname: jumpConfig.host) {
                logger.info("Detected CGNAT for jump host, forcing IPv4: \(cgnatIP)")
                jumpConnectHost = cgnatIP
                SSHDebugLogger.shared.event("CONN", "jump resolve mode=cgnat ip=\(cgnatIP)")
            } else {
                jumpConnectHost = jumpConfig.host
                SSHDebugLogger.shared.event("CONN", "jump resolve mode=fallback host=\(jumpConfig.host)")
            }

            // Always route through MPTCPBootstrap.connectPlainChannel so we
            // hold a raw Channel handle in both MPTCP and non-MPTCP modes.
            // Citadel's `SSHClient.connect(to:)` hides the channel internally
            // and `EventLoopFuture.get()` ignores Swift Task cancellation, so
            // Ctrl-C during SSH handshake/auth would otherwise leak the
            // connection for the full loginTimeout. With a channel in hand,
            // the cancellation handler below can close it and fail the
            // connect future within an event-loop hop.
            let jumpChannel = try await MPTCPBootstrap.connectPlainChannel(
                host: jumpConnectHost,
                port: jumpConfig.port,
                timeout: tcpConnectTimeoutCap
            )
            if Task.isCancelled {
                try? await jumpChannel.close()
                throw CancellationError()
            }
            var jumpSettings = SSHClientSettings(
                host: jumpConnectHost,
                port: jumpConfig.port,
                authenticationMethod: { jumpAuth.method },
                hostKeyValidator: jumpHostKeyValidator
            )
            jumpSettings.algorithms = .all
            jumpSettings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
            jumpSettings.protocolOptions = hostCertificateProtocolOptions(forHost: jumpConfig.host)
            let jumpChannelBox = CancellationChannelBox(jumpChannel)
            let jumpClient: SSHClient
            do {
                jumpClient = try await withTaskCancellationHandler {
                    try await jumpAuth.connect(on: jumpChannel, settings: jumpSettings)
                } onCancel: {
                    _ = jumpChannelBox.channel.close()
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // Non-cancellation failure (auth, host-key reject, KEX, etc.).
                // Citadel's connect(on:settings:) does NOT close the channel on
                // failure — ownership only transfers on success — so we still
                // own this caller-created channel and must close it. Bounded:
                // a half-dead channel can park NIO's close future indefinitely.
                try? await withTimeout(seconds: Self.closeTimeoutSeconds) {
                    try? await jumpChannel.close()
                }
                throw error
            }
            // Ownership tracking: anything between here and the final tuple
            // return that throws (or sees Task.isCancelled) must close the
            // jump client. `buildAuthMethod(for: config)` below can throw
            // (keychain/biometric/key-load failure) outside the jump(to:)
            // do/catch, leaving jumpClient leaked without this safety net.
            var jumpClientOwned: SSHClient? = jumpClient
            defer {
                if let owned = jumpClientOwned {
                    // Fire-and-forget bounded close — don't block the throw.
                    Task {
                        try? await withTimeout(seconds: Self.closeTimeoutSeconds) {
                            try? await owned.close()
                        }
                    }
                }
            }

            if Task.isCancelled {
                throw CancellationError()
            }

            let lastHop = try await jumpThrough(
                config.extraJumpHosts ?? [], from: jumpClient,
                onHostKeyValidation: onHostKeyValidation,
                onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
            ).last ?? jumpClient

            // Jump to target — can throw before reaching the do/catch below.
            let targetAuth = try await buildAuthMethod(for: config, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
            let targetHostKeyValidator = buildHostKeyValidator(
                for: config.host, port: config.port, label: "[Target]", onValidation: onHostKeyValidation
            )

            var targetSettings = SSHClientSettings(
                host: config.host,
                port: config.port,
                authenticationMethod: { targetAuth.method },
                hostKeyValidator: targetHostKeyValidator
            )
            targetSettings.algorithms = .all
            targetSettings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
            targetSettings.protocolOptions = hostCertificateProtocolOptions(forHost: config.host)
            if let channelWindowSize {
                targetSettings.protocolOptions.insert(.initialChannelWindowSize(channelWindowSize))
            }

            // jump(to:) awaits a DirectTCPIP child channel's handshake — same
            // cancellation gap. Closing the jump client cascades to the child.
            let jumpClientBox = CancellationSSHClientBox(jumpClient)
            let finalClient: SSHClient
            do {
                finalClient = try await withTaskCancellationHandler {
                    try await targetAuth.jump(from: lastHop, settings: targetSettings)
                } onCancel: {
                    Task { try? await jumpClientBox.client.close() }
                }
            } catch {
                // If we got here because of cancellation, the jump client has
                // already been closed by onCancel — clear ownership so the
                // defer doesn't try to close it again.
                if Task.isCancelled {
                    jumpClientOwned = nil
                    throw CancellationError()
                }
                // Non-cancellation failure — defer will close jumpClient.
                throw error
            }

            // Post-success cancellation race: matches the direct branch (and
            // CitadelSSHSession's post-jump check). If cancellation won
            // between jump(to:) returning and us reaching here, close the
            // freshly-connected target and let defer close the jump client.
            if Task.isCancelled {
                try? await withTimeout(seconds: Self.closeTimeoutSeconds) {
                    try? await finalClient.close()
                }
                throw CancellationError()
            }

            // Success: ownership of jumpClient transfers to the caller via
            // the tuple return. Clear the defer's close.
            jumpClientOwned = nil
            return (client: finalClient, jumpClient: jumpClient)
        } else {
            // Direct connection
            let hostKeyValidator = buildHostKeyValidator(
                for: config.host, port: config.port, onValidation: onHostKeyValidation
            )

            // See jump branch above for the cancellation rationale — always
            // route through MPTCPBootstrap.connectPlainChannel so we have a
            // Channel handle for both MPTCP and non-MPTCP.
            let (connection, auth) = try await dial(
                buildingAuth: {
                    try await Self.buildAuthMethod(for: config, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge)
                },
                prepareAuthFirst: shouldPrepareAuthBeforeDialing(for: config),
                dial: {
                    let connectHost = try await Self.resolveDirectConnectHost(for: config)
                    let channel = try await MPTCPBootstrap.connectPlainChannel(
                        host: connectHost,
                        port: config.port,
                        timeout: tcpConnectTimeoutCap
                    )
                    return (channel: channel, host: connectHost)
                },
                discard: { try? await $0.channel.close() }
            )
            let directChannel = connection.channel
            let connectHost = connection.host
            if Task.isCancelled {
                try? await directChannel.close()
                throw CancellationError()
            }
            var settings = SSHClientSettings(
                host: connectHost,
                port: config.port,
                authenticationMethod: { auth.method },
                hostKeyValidator: hostKeyValidator
            )
            settings.algorithms = .all
            settings.loginTimeout = SSHTimeoutConfig.citadelLoginTimeout
            settings.protocolOptions = hostCertificateProtocolOptions(forHost: config.host)
            if let channelWindowSize {
                settings.protocolOptions.insert(.initialChannelWindowSize(channelWindowSize))
            }
            let directChannelBox = CancellationChannelBox(directChannel)
            let client: SSHClient
            do {
                client = try await withTaskCancellationHandler {
                    try await auth.connect(on: directChannel, settings: settings)
                } onCancel: {
                    _ = directChannelBox.channel.close()
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // Citadel does not close the channel on failure paths — see
                // jump branch above for the rationale.
                try? await withTimeout(seconds: Self.closeTimeoutSeconds) {
                    try? await directChannel.close()
                }
                throw error
            }
            if Task.isCancelled {
                try? await withTimeout(seconds: Self.closeTimeoutSeconds) {
                    try? await client.close()
                }
                throw CancellationError()
            }

            return (client: client, jumpClient: nil)
        }
    }
}
