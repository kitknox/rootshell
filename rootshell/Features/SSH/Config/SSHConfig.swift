import Foundation

/// Which flavor of tmux to launch when auto-start is enabled.
/// Only meaningful when `SSHConfig.tmuxAutoEnable` is true.
nonisolated enum TmuxAutoMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// Plain interactive session: `tmux new-session -A`.
    case regular

    /// Control mode gateway: `tmux -CC new-session -A`. Requires a raw byte
    /// transport (SSH / trzsz-tssh); not usable over Mosh.
    case control
}

/// Which flavor of herdr to launch when auto-start is enabled.
/// Only meaningful when `SSHConfig.herdrAutoEnable` is true.
nonisolated enum HerdrAutoMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// Plain interactive session: `herdr --session NAME` in the pty.
    case regular

    /// Control mode: the pty keeps the user's shell and rootshell drives
    /// herdr over a `herdr control` exec channel, projecting every pane onto
    /// its own surface. Needs a raw byte transport (SSH / trzsz-tssh / local
    /// Catalyst shell); not usable over Mosh.
    case control
}

/// UI-facing selection for the mutually exclusive auto-start options.
enum TmuxLaunchSelection: Hashable, CaseIterable {
    case off
    case regular
    case control
    case herdr
    case herdrControl
    case herdrCore
    case rex
    case rootplex
    case zmx

    init(tmuxEnabled: Bool, mode: TmuxAutoMode, herdrEnabled: Bool, zmxEnabled: Bool,
         herdrMode: HerdrAutoMode = .regular, herdrCoreEnabled: Bool = false, rexEnabled: Bool = false,
         rexServerKind: RexServerKind = .rex) {
        if tmuxEnabled {
            self = (mode == .control) ? .control : .regular
        } else if rexEnabled {
            self = rexServerKind == .rootplex ? .rootplex : .rex
        } else if herdrCoreEnabled {
            self = .herdrCore
        } else if herdrEnabled {
            self = (herdrMode == .control) ? .herdrControl : .herdr
        } else if zmxEnabled {
            self = .zmx
        } else {
            self = .off
        }
    }

    /// Whether tmux auto-start is on.
    var tmuxEnabled: Bool { self == .regular || self == .control }

    /// Whether herdr auto-start is on.
    var herdrEnabled: Bool { self == .herdr || self == .herdrControl }

    /// Whether the gateway lists a herdr-core session.
    var herdrCoreEnabled: Bool { self == .herdrCore }

    /// Whether the connection opens the host's Rex server.
    var rexEnabled: Bool { self == .rex || self == .rootplex }

    /// Whether zmx auto-start is on.
    var zmxEnabled: Bool { self == .zmx }

    /// The persisted tmux launch mode (regular when tmux is off, which is
    /// irrelevant then).
    var mode: TmuxAutoMode { self == .control ? .control : .regular }

    /// The persisted herdr launch mode (regular when herdr is off).
    var herdrMode: HerdrAutoMode { self == .herdrControl ? .control : .regular }
}

/// Configuration for an SSH connection
struct SSHConfig: Codable, Hashable {
    enum RemoteCommandPolicy: String, Sendable {
        case verbatim
        case prependPATH
    }

    nonisolated enum LaunchCommandMode: String, Codable, CaseIterable, Hashable, Sendable {
        /// Send the launch command as terminal input after the session is ready.
        case afterConnect

        /// Run the launch command as the initial remote command while still
        /// requesting a PTY, matching `ssh -t host command`.
        case initialCommandWithPTY

        var displayName: String {
            switch self {
            case .afterConnect:
                return String(localized: "Send after connect", comment: "Launch command mode")
            case .initialCommandWithPTY:
                return String(localized: "Run as initial command", comment: "Launch command mode")
            }
        }
    }

    nonisolated static let remoteExecPathPrefix = LoginShellCommand.pathPrefix

    /// The hostname or IP address to connect to
    var host: String

    /// The port to connect to (default: 22)
    var port: Int = 22

    /// The username for authentication
    var username: String

    /// The authentication method to use
    var authMethod: AuthMethod = .password("")

    /// Cached resolved IP for .local hostnames (VPN fallback)
    var cachedIP: String? = nil

    /// First ProxyJump hop. Kept as its own field so older builds still read a single-hop chain.
    var jumpHost: JumpHostConfig? = nil

    /// Hops after `jumpHost`, in connection order. Ignored when `jumpHost` is nil.
    var extraJumpHosts: [JumpHostConfig]? = nil

    /// HSS shorthand that was used to create this config (for history tracking)
    var hssShorthand: String? = nil

    /// Cloud instance label (for display in tab name when connected via cloud autocomplete)
    var cloudInstanceLabel: String? = nil

    /// SSH agent forwarding configuration
    var agentConfig: SSHAgentConfig = .disabled

    /// GPG agent forwarding configuration. Defaults to disabled so
    /// existing profiles decode unchanged.
    var gpgAgentConfig: GPGAgentConfig = .disabled

    /// Remote credential requests (`rootshell-askpass`). Off by default.
    var askpassConfig: RemoteAskpassConfig = .disabled

    /// SSH port forwarding configuration
    var portForwardConfig: PortForwardConfig = .none

    /// Whether to automatically start/attach to a tmux session on connect
    var tmuxAutoEnable: Bool = false

    /// Which tmux flavor to launch when `tmuxAutoEnable` is true. Kept separate
    /// from the bool so older app versions that only know `tmuxAutoEnable` still
    /// auto-start a regular session (the unknown mode key is ignored).
    var tmuxAutoMode: TmuxAutoMode = .regular

    /// Whether to automatically attach to (or create) a herdr session on
    /// connect. Mutually exclusive with `tmuxAutoEnable` in the UI; when both
    /// are somehow set, tmux wins.
    var herdrAutoEnable: Bool = false
    /// Regular attach in the pty, or control mode over an exec channel.
    /// Only meaningful when `herdrAutoEnable` is true.
    var herdrAutoMode: HerdrAutoMode = .regular
    var zmxAutoEnable: Bool = false
    /// herdr-core: the pty keeps the user's shell and the gateway lists the
    /// core's terminals over an `hc connect` exec channel. A separate flag so
    /// older versions, which decode `HerdrAutoMode` strictly, ignore it.
    var herdrCoreAutoEnable: Bool = false

    /// Open the host's Rex server on connect and show its sessions as tabs.
    /// The connection carries it, so it needs a real SSH connection (not
    /// Mosh). A separate flag for the same reason as herdr-core's.
    var rexAutoEnable: Bool = false
    var rexServerKind: RexServerKind?
    var rexSessionJoinMode: RexSessionJoinMode?

    /// The Rex session this connection opens, by its label; nil opens the
    /// one last shown, or the server's first.
    var rexSessionLabelForConnection: String? {
        let name = multiplexerSessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    /// herdr control mode wanted and possible: the pty must be a raw byte
    /// transport (Mosh cannot carry the exec channel).
    var herdrControlModeEnabled: Bool {
        herdrAutoEnable && herdrAutoMode == .control
    }

    /// `hc connect --session` for this connection; nil is the default session.
    var herdrCoreSessionNameForConnection: String? {
        let name = multiplexerSessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HerdrCoreLaunchCommand.isValidSessionName(name) ? name : nil
    }

    /// Session name for whichever multiplexer the auto-start picker selects.
    /// nil or empty falls back to the global default, which is how every
    /// existing profile decodes.
    var multiplexerSessionName: String? = nil

    /// Captured at detach and saved with tab state, never with a profile.
    var muxResumeTarget: MuxSessionTarget? = nil

    /// Command to run when the session starts. The mode controls whether this is
    /// sent as terminal input or used as the initial PTY exec command.
    var launchCommand: String? = nil

    /// How the launch command should be applied.
    var launchCommandMode: LaunchCommandMode = .afterConnect

    /// Per-connection `TERM` override. nil inherits the global remote default
    /// from Settings, so existing profiles are unaffected.
    var terminalType: String? = nil

    /// Additional keys to try if primary key fails (from default keys list)
    /// These are tried in order after the primary authMethod key
    var fallbackKeyIDs: [UUID]? = nil

    /// Resolution hints for cross-device key matching (keyed by UUID string)
    /// Populated when saving profiles or recording successful connections.
    /// nil for backward compat — old profiles decode fine without it.
    var keyResolutionHints: [String: KeyResolutionHint]? = nil

    /// Runtime-only options of a local shell invocation, excluded from CodingKeys.
    struct ShellOptions: Hashable, Sendable {
        var addressFamily: String?
        var batch = false
        var strict = false
        var compressionRequested = false
        var quiet = false
        var verbosity = 0
        var noSession = false
        var nullStdin = false
        var noTTY = false
    }
    var shellOptions = ShellOptions()

    var connectionDiagnostic: String? {
        guard !shellOptions.quiet else { return nil }
        var text = shellOptions.compressionRequested ? "Warning: SSH compression is unavailable. Continuing uncompressed.\n" : ""
        guard shellOptions.verbosity > 0 else { return text.isEmpty ? nil : text }
        text += "debug1: Connecting to \(host) port \(port) as \(username).\n"
        if shellOptions.verbosity >= 2 { text += "debug2: \(jumpChain.count) jump host(s).\n" }
        if shellOptions.verbosity >= 3 { text += "debug3: \(portForwardConfig.forwards.count) forward(s).\n" }
        return text
    }

    /// Remote command to execute via SSH exec request instead of interactive shell.
    /// Not persisted — remote commands are one-off from CLI parsing.
    /// Takes precedence over tmuxAutoEnable.
    var remoteCommand: String? = nil

    /// Controls how `remoteCommand` is emitted over SSH exec.
    /// Not persisted — this is chosen by the call site at runtime.
    var remoteCommandPolicy: RemoteCommandPolicy = .verbatim

    /// Absolute directory the remote shell (or exec command) starts in.
    /// Not in CodingKeys: profiles never store it, but tab restore carries it
    /// through SerializableConnectionConfig. nil = the account's login directory.
    var initialDirectory: String? = nil

    /// Tracks if the password was loaded from Keychain (for history recording)
    /// Not persisted - only used at runtime to determine auth type for connection history
    var usedSavedPassword: Bool = false

    /// Tracks if the first jump hop's password was loaded from Keychain (for history recording)
    /// Not persisted - only used at runtime to determine auth type for connection history
    var usedSavedJumpPassword: Bool = false

    /// Configuration for an SSH jump host (bastion/proxy)
    struct JumpHostConfig: Codable, Hashable {
        /// The hostname or IP address of the jump host
        var host: String

        /// The port to connect to (default: 22)
        var port: Int = 22

        /// The username for authentication on the jump host
        var username: String

        /// The authentication method for the jump host
        var authMethod: AuthMethod

        /// Runtime only. Inherited from the invoking client during credential resolution.
        var batchMode = false

        /// Additional keys to try if primary key fails (from default keys list)
        var fallbackKeyIDs: [UUID]? = nil

        /// Resolution hints for cross-device key matching (keyed by UUID string)
        var keyResolutionHints: [String: KeyResolutionHint]? = nil

        // MARK: - Codable (backward-compatible)

        var tsshRelay: TSSHRelaySettings? = nil

        private enum CodingKeys: String, CodingKey {
            case host, port, username, authMethod, fallbackKeyIDs, keyResolutionHints, tsshRelay
        }

        init(host: String, port: Int = 22, username: String, authMethod: AuthMethod, fallbackKeyIDs: [UUID]? = nil, keyResolutionHints: [String: KeyResolutionHint]? = nil) {
            self.host = host
            self.port = port
            self.username = username
            self.authMethod = authMethod
            self.fallbackKeyIDs = fallbackKeyIDs
            self.keyResolutionHints = keyResolutionHints
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            host = try container.decode(String.self, forKey: .host)
            port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 22
            username = try container.decode(String.self, forKey: .username)
            authMethod = try container.decode(AuthMethod.self, forKey: .authMethod)
            fallbackKeyIDs = try container.decodeIfPresent([UUID].self, forKey: .fallbackKeyIDs)
            keyResolutionHints = try container.decodeIfPresent([String: KeyResolutionHint].self, forKey: .keyResolutionHints)
            tsshRelay = try container.decodeIfPresent(TSSHRelaySettings.self, forKey: .tsshRelay)
        }

        /// Display name for the jump host
        var displayName: String {
            port == 22 ? "\(username)@\(host)" : "\(username)@\(host):\(port)"
        }
    }

    /// Whether this connection uses a jump host
    var usesJumpHost: Bool {
        jumpHost != nil
    }

    /// Every ProxyJump hop in connection order.
    var jumpChain: [JumpHostConfig] {
        get { jumpHost.map { [$0] + (extraJumpHosts ?? []) } ?? [] }
        set {
            jumpHost = newValue.first
            let rest = Array(newValue.dropFirst())
            extraJumpHosts = rest.isEmpty ? nil : rest
        }
    }

    /// Leading hops that relay tssh UDP; the target's transport rides the last one.
    var relayHops: [JumpHostConfig] {
        Array(jumpChain.prefix { $0.tsshRelay != nil })
    }

    /// Relays must run unbroken from the first hop: each relay is reached through the previous one.
    func validateRelayChain() throws {
        let chain = jumpChain
        if chain.dropFirst(relayHops.count).contains(where: { $0.tsshRelay != nil }) {
            throw TSSHRelayConfigurationError("A jump host can relay tssh only when every jump host before it also relays.")
        }
    }

    /// Chain summary such as "a@gw → b@bastion:2222".
    var jumpChainDisplayName: String? {
        let chain = jumpChain
        return chain.isEmpty ? nil : chain.map(\.displayName).joined(separator: " → ")
    }

    /// Whether this config uses a saved password (looks up from Keychain)
    var usesSavedPassword: Bool {
        authMethod.isSavedPassword
    }

    /// Connection key for password lookup (format: "host:port:username")
    var connectionKey: String {
        SSHSavedPassword.makeConnectionKey(host: host, port: port, username: username)
    }

    /// Legacy password property for backward compatibility
    @available(*, deprecated, message: "Use authMethod instead")
    var password: String {
        get {
            if case .password(let pwd) = authMethod {
                return pwd
            }
            return ""
        }
        set {
            authMethod = .password(newValue)
        }
    }

    /// Display name for the connection (derived from host and username)
    var displayName: String {
        // If we have a cloud instance label, show it prominently
        if let label = cloudInstanceLabel {
            if let jump = jumpChainDisplayName {
                return "\(label) (\(username)@\(host)) via \(jump)"
            }
            return "\(label) (\(username)@\(host))"
        }

        if let jump = jumpChainDisplayName {
            return "\(username)@\(host) via \(jump)"
        }
        return "\(username)@\(host)"
    }

    // MARK: - Codable (backward-compatible)

    private enum CodingKeys: String, CodingKey {
        case host, port, username, authMethod, cachedIP, jumpHost, extraJumpHosts
        case hssShorthand, cloudInstanceLabel, agentConfig, gpgAgentConfig, askpassConfig, portForwardConfig
        case tmuxAutoEnable, tmuxAutoMode, herdrAutoEnable, herdrAutoMode, zmxAutoEnable, launchCommand, launchCommandMode, fallbackKeyIDs, keyResolutionHints
        case terminalType, multiplexerSessionName, herdrCoreAutoEnable, rexAutoEnable, rexServerKind, rexSessionJoinMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        host = try container.decode(String.self, forKey: .host)
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 22
        username = try container.decode(String.self, forKey: .username)
        authMethod = try container.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .password("")
        cachedIP = try container.decodeIfPresent(String.self, forKey: .cachedIP)
        jumpHost = try container.decodeIfPresent(JumpHostConfig.self, forKey: .jumpHost)
        extraJumpHosts = try container.decodeIfPresent([JumpHostConfig].self, forKey: .extraJumpHosts)
        hssShorthand = try container.decodeIfPresent(String.self, forKey: .hssShorthand)
        cloudInstanceLabel = try container.decodeIfPresent(String.self, forKey: .cloudInstanceLabel)
        agentConfig = try container.decodeIfPresent(SSHAgentConfig.self, forKey: .agentConfig) ?? .disabled
        gpgAgentConfig = try container.decodeIfPresent(GPGAgentConfig.self, forKey: .gpgAgentConfig) ?? .disabled
        askpassConfig = try container.decodeIfPresent(RemoteAskpassConfig.self, forKey: .askpassConfig) ?? .disabled
        portForwardConfig = try container.decodeIfPresent(PortForwardConfig.self, forKey: .portForwardConfig) ?? .none
        tmuxAutoEnable = try container.decodeIfPresent(Bool.self, forKey: .tmuxAutoEnable) ?? false
        tmuxAutoMode = try container.decodeIfPresent(TmuxAutoMode.self, forKey: .tmuxAutoMode) ?? .regular
        herdrAutoEnable = try container.decodeIfPresent(Bool.self, forKey: .herdrAutoEnable) ?? false
        herdrAutoMode = try container.decodeIfPresent(HerdrAutoMode.self, forKey: .herdrAutoMode) ?? .regular
        zmxAutoEnable = try container.decodeIfPresent(Bool.self, forKey: .zmxAutoEnable) ?? false
        herdrCoreAutoEnable = try container.decodeIfPresent(Bool.self, forKey: .herdrCoreAutoEnable) ?? false
        rexServerKind = try container.decodeIfPresent(RexServerKind.self, forKey: .rexServerKind)
        rexSessionJoinMode = try container.decodeIfPresent(RexSessionJoinMode.self, forKey: .rexSessionJoinMode)
        rexAutoEnable = try container.decodeIfPresent(Bool.self, forKey: .rexAutoEnable) ?? false
        launchCommand = try container.decodeIfPresent(String.self, forKey: .launchCommand)
        launchCommandMode = try container.decodeIfPresent(LaunchCommandMode.self, forKey: .launchCommandMode) ?? .afterConnect
        fallbackKeyIDs = try container.decodeIfPresent([UUID].self, forKey: .fallbackKeyIDs)
        keyResolutionHints = try container.decodeIfPresent([String: KeyResolutionHint].self, forKey: .keyResolutionHints)
        terminalType = try container.decodeIfPresent(String.self, forKey: .terminalType)
        multiplexerSessionName = try container.decodeIfPresent(String.self, forKey: .multiplexerSessionName)
    }

    /// Creates a new SSH configuration with password authentication
    init(host: String, port: Int = 22, username: String, password: String = "", cachedIP: String? = nil, jumpHost: JumpHostConfig? = nil, hssShorthand: String? = nil, cloudInstanceLabel: String? = nil, agentConfig: SSHAgentConfig = .disabled, portForwardConfig: PortForwardConfig = .none, tmuxAutoEnable: Bool = false, tmuxAutoMode: TmuxAutoMode = .regular, launchCommand: String? = nil, launchCommandMode: LaunchCommandMode = .afterConnect) {
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = .password(password)
        self.cachedIP = cachedIP
        self.jumpHost = jumpHost
        self.hssShorthand = hssShorthand
        self.cloudInstanceLabel = cloudInstanceLabel
        self.agentConfig = agentConfig
        self.portForwardConfig = portForwardConfig
        self.tmuxAutoEnable = tmuxAutoEnable
        self.tmuxAutoMode = tmuxAutoMode
        self.launchCommand = launchCommand
        self.launchCommandMode = launchCommandMode
    }

    /// Creates a new SSH configuration with key authentication
    /// - Parameters:
    ///   - fallbackKeyIDs: Additional keys to try if primary key fails (from default keys list)
    init(host: String, port: Int = 22, username: String, keyID: UUID, fallbackKeyIDs: [UUID]? = nil, cachedIP: String? = nil, jumpHost: JumpHostConfig? = nil, hssShorthand: String? = nil, cloudInstanceLabel: String? = nil, agentConfig: SSHAgentConfig = .disabled, portForwardConfig: PortForwardConfig = .none, tmuxAutoEnable: Bool = false, tmuxAutoMode: TmuxAutoMode = .regular, launchCommand: String? = nil, launchCommandMode: LaunchCommandMode = .afterConnect) {
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = .key(keyID)
        self.fallbackKeyIDs = fallbackKeyIDs
        self.cachedIP = cachedIP
        self.jumpHost = jumpHost
        self.hssShorthand = hssShorthand
        self.cloudInstanceLabel = cloudInstanceLabel
        self.agentConfig = agentConfig
        self.portForwardConfig = portForwardConfig
        self.tmuxAutoEnable = tmuxAutoEnable
        self.tmuxAutoMode = tmuxAutoMode
        self.launchCommand = launchCommand
        self.launchCommandMode = launchCommandMode
    }

    /// Creates a new SSH configuration with no authentication (Tailscale/WireGuard pre-authenticated)
    init(host: String, port: Int = 22, username: String, authMethod: AuthMethod = .none, cachedIP: String? = nil, jumpHost: JumpHostConfig? = nil, hssShorthand: String? = nil, cloudInstanceLabel: String? = nil, agentConfig: SSHAgentConfig = .disabled, portForwardConfig: PortForwardConfig = .none, tmuxAutoEnable: Bool = false, tmuxAutoMode: TmuxAutoMode = .regular, launchCommand: String? = nil, launchCommandMode: LaunchCommandMode = .afterConnect) {
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.cachedIP = cachedIP
        self.jumpHost = jumpHost
        self.hssShorthand = hssShorthand
        self.cloudInstanceLabel = cloudInstanceLabel
        self.agentConfig = agentConfig
        self.portForwardConfig = portForwardConfig
        self.tmuxAutoEnable = tmuxAutoEnable
        self.tmuxAutoMode = tmuxAutoMode
        self.launchCommand = launchCommand
        self.launchCommandMode = launchCommandMode
    }

    /// Keep connection/authentication settings while replacing startup behavior
    /// with the attachment the user actually detached from.
    func resumingMultiplexer(_ target: MuxSessionTarget) -> SSHConfig {
        var config = self
        config.muxResumeTarget = target
        config.tmuxAutoEnable = target.type == .tmux
        config.tmuxAutoMode = target.controlMode ? .control : .regular
        config.herdrAutoEnable = target.type == .herdr
        config.herdrAutoMode = target.controlMode ? .control : .regular
        config.zmxAutoEnable = target.type == .zmx
        config.herdrCoreAutoEnable = false
        config.rexAutoEnable = false
        config.rexServerKind = nil
        config.rexSessionJoinMode = nil
        config.multiplexerSessionName = target.sessionName
        config.remoteCommand = nil
        config.launchCommand = nil
        config.launchCommandMode = .afterConnect
        return config
    }
}
