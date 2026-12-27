import Foundation

extension TmuxAutoMode {
    static let discoveryAttachStorageKey = "tmuxDiscoveryAttachMode"

    static var persistedDiscoveryAttachMode: TmuxAutoMode {
        get {
            SettingsStore.shared.value(Settings.Multiplexer.tmuxDiscoveryAttachMode)
        }
        set {
            // Nonisolated setter; the store's local-change observer picks the write up.
            UserDefaults.standard.set(newValue.rawValue, forKey: discoveryAttachStorageKey)
        }
    }
}

extension HerdrAutoMode {
    static var persistedDiscoveryAttachMode: HerdrAutoMode {
        get {
            SettingsStore.shared.value(Settings.Multiplexer.herdrDiscoveryAttachMode)
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "herdrDiscoveryAttachMode")
        }
    }
}

extension SSHConfig {
    /// Shared tmux exec command used by all session types (SSH, Citadel, Trzsz, Mosh).
    /// Extends PATH for common install locations, attaches to the configured session or creates it,
    /// falls back to $SHELL if tmux is not installed.
    /// Reads "tmuxCustomCommand" and "tmuxSessionName" from UserDefaults.
    static var tmuxExecCommand: String {
        if let custom = tmuxGlobalCustomCommand {
            return custom
        }
        return MuxAutoStart.tmux(sessionName: tmuxGlobalSessionName, controlMode: false).command
    }

    /// Non-empty "tmuxCustomCommand" setting, else nil.
    static var tmuxGlobalCustomCommand: String? {
        let custom = SettingsStore.shared.value(Settings.Multiplexer.tmuxCustomCommand)
        return custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : custom
    }

    /// Non-empty "herdrCustomCommand" setting, else nil.
    static var herdrGlobalCustomCommand: String? {
        let custom = SettingsStore.shared.value(Settings.Multiplexer.herdrCustomCommand)
        return custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : custom
    }

    /// Globally-configured default tmux session name ("main" when unset).
    static var tmuxGlobalSessionName: String {
        let name = SettingsStore.shared.value(Settings.Multiplexer.tmuxSessionName)
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "main"
    }

    /// Session name to attach to for this connection. The profile's explicit
    /// override wins, since declared intent outranks the inferred last-attached
    /// memory; then the session the user was last attached to ON THIS
    /// CONNECTION (recorded by the tmux session dashboard on
    /// attach/switch/rename, and only ever an embeddable name — see
    /// TmuxGatewaySessionStore); then the global default.
    var tmuxSessionNameForConnection: String {
        if let override = multiplexerSessionNameOverride,
           TmuxControlModeParser.isEmbeddableSessionName(override) {
            return override
        }
        let key = TmuxGatewaySessionStore.connectionKey(host: host, port: port, username: username)
        if let name = TmuxGatewaySessionStore.lastSessionName(forConnection: key),
           TmuxControlModeParser.isEmbeddableSessionName(name) {
            return name
        }
        return Self.tmuxGlobalSessionName
    }

    /// `TERM` to advertise for this connection: the profile's override when set,
    /// otherwise the global remote default from Settings.
    var effectiveTerminalType: String {
        TerminalTypeSettings.resolveRemote(terminalType)
    }

    /// Globally-configured herdr session name. Empty means the default
    /// (unnamed) session — bare `herdr` with no `--session` flag.
    static var herdrGlobalSessionName: String {
        SettingsStore.shared.value(Settings.Multiplexer.herdrSessionName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isEmbeddableHerdrSessionName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 64 && name.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-")
        }
    }

    /// The profile's session-name override, trimmed, or nil when unset. Which
    /// multiplexer it applies to is decided by the auto-start picker, never by
    /// the value.
    var multiplexerSessionNameOverride: String? {
        guard let name = multiplexerSessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    static func isEmbeddableMultiplexerSessionName(_ name: String) -> Bool {
        isEmbeddableHerdrSessionName(name)
    }

    static func isEmbeddableZmxSessionName(_ name: String) -> Bool {
        isEmbeddableMultiplexerSessionName(name) && !name.hasPrefix("-")
    }

    /// Builds the `sh -c '...'` line a control-mode exec channel runs: the
    /// `herdr control` stdio bridge for a session. A missing herdr answers
    /// with a control error line instead of a bare non-zero exit so the
    /// client can tell "not installed" from "connection dropped".
    static func herdrControlCommandLine(sessionName: String?, localAttachment: LocalMultiplexerAttachment? = nil) -> String {
        let executable = localAttachment.map { LoginShellCommand.singleQuoted($0.launchExecutable) } ?? "herdr"
        let bridge = localAttachment?.command(arguments: ["control"]) ?? "herdr\(herdrSessionArgument(sessionName)) control"
        // Identity rides in the environment: a flag would make an older
        // binary exit 2, which reads as "no control stream".
        let command = "\(herdrControlClientEnvironment) \(bridge)"
        let notFound = "printf '%s\\n' '{\"type\":\"control.error\",\"code\":\"not_found\",\"message\":\"herdr not found on host\"}'; exit 127"
        // A herdr without the subcommand exits 2 ("unknown command"); say
        // so on stdout so the client falls back instead of retrying.
        let unsupported = "printf '%s\\n' '{\"type\":\"control.error\",\"code\":\"unsupported\",\"message\":\"herdr on the host has no control stream\"}'"
        return LoginShellCommand.runInPOSIXShell("\(remoteExecPathPrefix)command -v \(executable) >/dev/null || { \(notFound); }; \(command); _rc=$?; [ \"$_rc\" = 2 ] && { \(unsupported); }; exit $_rc")
    }

    /// `HERDR_CONTROL_CLIENT=name/version HERDR_CONTROL_PROTOCOL=n`, read by
    /// the fork's `herdr control` and echoed in `control.list`.
    static var herdrControlClientEnvironment: String {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
            .filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        return "HERDR_CONTROL_CLIENT=rootshell/\(version) HERDR_CONTROL_PROTOCOL=\(HerdrControl.preferredStreamProtocol)"
    }

    /// One-shot herdr CLI invocation for the degraded control mode
    /// (`api snapshot`, `pane split`, ...). `args` are shell words.
    static func herdrCommandLine(sessionName: String?, args: String, localAttachment: LocalMultiplexerAttachment? = nil) -> String {
        let command = herdrCommandPrefix(sessionName: sessionName, localAttachment: localAttachment)
        return LoginShellCommand.runInPOSIXShell(
            "\(remoteExecPathPrefix)exec \(command) \(args)"
        )
    }

    /// Shared by endpoint commands and read-only preview batches. An explicit
    /// session argument takes precedence over an inherited HERDR_SOCKET_PATH.
    static func herdrCommandPrefix(sessionName: String?, localAttachment: LocalMultiplexerAttachment? = nil) -> String {
        localAttachment?.command(arguments: []) ?? "herdr\(herdrSessionArgument(sessionName))"
    }

    private static func herdrSessionArgument(_ sessionName: String?) -> String {
        sessionName.flatMap { isEmbeddableHerdrSessionName($0) ? " --session \($0)" : nil } ?? ""
    }

    /// Shared herdr exec command used by all session types.
    /// Reads "herdrCustomCommand" and "herdrSessionName" from UserDefaults.
    static var herdrExecCommand: String {
        if let custom = herdrGlobalCustomCommand {
            return LoginShellCommand.runInLoginShell(custom, prependPATH: true)
        }
        let name = herdrGlobalSessionName
        return MuxAutoStart.herdr(sessionName: isEmbeddableHerdrSessionName(name) ? name : nil).command
    }

    /// Session name herdr auto-attach targets, for display and for the
    /// raw-multiplexer binding. "default" is herdr's literal name for the
    /// unnamed default session.
    static var herdrEffectiveSessionName: String {
        let name = herdrGlobalSessionName
        return isEmbeddableHerdrSessionName(name) ? name : "default"
    }

    /// Raw name handed to the exec builder: profile override, else global. An
    /// empty string stays empty on purpose - that is what makes the command a
    /// bare `herdr` attaching to herdr's own unnamed session. Never substitute
    /// "default" here; that is a display label, not a session name.
    var herdrRawSessionNameForConnection: String {
        multiplexerSessionNameOverride ?? Self.herdrGlobalSessionName
    }

    var herdrSessionNameForConnection: String {
        let raw = herdrRawSessionNameForConnection
        return Self.isEmbeddableHerdrSessionName(raw) ? raw : "default"
    }

    // MARK: - zmx auto-start

    /// zmx has no default-session concept: `zmx attach` with no name is an
    /// error, so unlike herdr the fallback has to be a real name.
    static let zmxDefaultSessionName = "main"

    /// Globally-configured zmx session name, falling back to `main`.
    static var zmxGlobalSessionName: String {
        let raw = SettingsStore.shared.value(Settings.Multiplexer.zmxSessionName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? zmxDefaultSessionName : raw
    }

    /// Globally-configured zmx custom command, nil when empty.
    static var zmxGlobalCustomCommand: String? {
        let custom = SettingsStore.shared.value(Settings.Multiplexer.zmxCustomCommand)
        return custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : custom
    }

    /// Shared zmx exec command used by all session types.
    static var zmxExecCommand: String {
        if let custom = zmxGlobalCustomCommand {
            return custom
        }
        let name = zmxGlobalSessionName
        return MuxAutoStart.zmx(sessionName: isEmbeddableZmxSessionName(name) ? name : zmxDefaultSessionName).command
    }

    /// The auto-start session, or nil when a custom command makes it unknowable.
    var zmxSessionNameForConnection: String? {
        if Self.zmxGlobalCustomCommand != nil {
            return nil
        }
        let raw = multiplexerSessionNameOverride ?? Self.zmxGlobalSessionName
        return Self.isEmbeddableZmxSessionName(raw) ? raw : Self.zmxDefaultSessionName
    }

    /// Session name the given picker selection would attach to, for the editor
    /// captions. Deliberately ignores TmuxGatewaySessionStore: the editor may
    /// describe a profile with no live connection, and the captions already
    /// showed the global before this override existed.
    static func multiplexerSessionDisplayName(for selection: TmuxLaunchSelection,
                                              override: String?) -> String {
        let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pinned = trimmed.isEmpty ? nil : trimmed
        switch selection {
        case .off:
            return ""
        case .regular, .control:
            if tmuxGlobalCustomCommand != nil {
                return "custom"
            }
            if let pinned, TmuxControlModeParser.isEmbeddableSessionName(pinned) {
                return pinned
            }
            return tmuxGlobalSessionName
        case .herdr, .herdrControl:
            if herdrGlobalCustomCommand != nil, selection == .herdr {
                return "custom"
            }
            let raw = pinned ?? herdrGlobalSessionName
            return isEmbeddableHerdrSessionName(raw) ? raw : "default"
        case .herdrCore:
            return pinned.flatMap { HerdrCoreLaunchCommand.isValidSessionName($0) ? $0 : nil } ?? "default"
        case .rex, .rootplex:
            // No name means the session last shown, which has no name to give.
            return pinned ?? ""
        case .zmx:
            if zmxGlobalCustomCommand != nil {
                return "custom"
            }
            let raw = pinned ?? zmxGlobalSessionName
            return isEmbeddableZmxSessionName(raw) ? raw : zmxDefaultSessionName
        }
    }

    static func command(_ command: String, applying policy: RemoteCommandPolicy) -> String {
        switch policy {
        case .verbatim:
            return command
        case .prependPATH:
            return LoginShellCommand.runInPOSIXShell(remoteExecPathPrefix + command)
        }
    }

    static func shellSingleQuote(_ string: String) -> String { LoginShellCommand.singleQuoted(string) }

    var initialLaunchCommand: String? {
        guard launchCommandMode == .initialCommandWithPTY,
              let launchCommand,
              !launchCommand.isEmpty else {
            return nil
        }
        return launchCommand
    }

    /// Returns the exec command to use, if any. An initial directory wraps the
    /// base command (or the login shell) in a `cd`.
    var effectiveExecCommand: String? {
        guard let initialDirectory, InitialDirectoryCommand.isSupportedDirectory(initialDirectory) else {
            return baseExecCommand
        }
        return InitialDirectoryCommand.execCommand(directory: initialDirectory, wrapping: baseExecCommand)
    }

    /// Returns the command mosh-server should run inside the mosh session.
    var effectiveMoshSessionCommand: String {
        guard let initialDirectory, InitialDirectoryCommand.isSupportedDirectory(initialDirectory) else {
            return baseMoshSessionCommand
        }
        return InitialDirectoryCommand.moshSessionCommand(directory: initialDirectory, wrapping: baseMoshSessionCommand)
    }

    /// Whether connecting runs something that may be `tmux -CC`, rather than
    /// leaving the user at a shell.
    var runsCommandOnConnect: Bool {
        tmuxAutoEnable || muxResumeTarget != nil
            || remoteCommand?.isEmpty == false || launchCommand?.isEmpty == false
    }

    /// Whether connecting is known to start `tmux -CC`. A script that does it
    /// for the user cannot be recognized.
    var startsTmuxControlMode: Bool {
        if let muxResumeTarget { return muxResumeTarget.type == .tmux && muxResumeTarget.controlMode }
        // A remote command leaves no shell to type a launch command into.
        if let remoteCommand, !remoteCommand.isEmpty { return Self.startsTmuxControlMode(remoteCommand) }
        if Self.startsTmuxControlMode(launchCommand) { return true }
        guard tmuxAutoEnable, muxAutoStart(isMosh: false) != nil else { return false }
        if let custom = Self.tmuxGlobalCustomCommand { return Self.startsTmuxControlMode(custom) }
        return tmuxAutoMode == .control
    }

    private static func startsTmuxControlMode(_ command: String?) -> Bool {
        let words = (command ?? "").split { !$0.isLetter && !$0.isNumber && !"-_./".contains($0) }
        return words.contains("-CC") && words.contains { $0 == "tmux" || $0.hasSuffix("/tmux") }
    }

    /// Resolve the command and its fallback together. An explicit attachment,
    /// remote command or initial PTY command replaces auto-start altogether.
    func muxAutoStart(isMosh: Bool) -> MuxAutoStart? {
        guard muxResumeTarget == nil, remoteCommand?.isEmpty != false, initialLaunchCommand == nil else { return nil }
        if tmuxAutoEnable {
            if let custom = Self.tmuxGlobalCustomCommand { return MuxAutoStart(custom: custom) }
            // Mosh cannot carry a tmux control stream.
            return .tmux(sessionName: tmuxSessionNameForConnection, controlMode: !isMosh && tmuxAutoMode == .control)
        }
        if herdrAutoEnable {
            // SSH control mode runs beside the shell on a separate exec channel.
            guard isMosh || !herdrControlModeEnabled else { return nil }
            if let custom = Self.herdrGlobalCustomCommand {
                return MuxAutoStart(custom: LoginShellCommand.runInLoginShell(custom, prependPATH: true))
            }
            let name = herdrRawSessionNameForConnection
            return .herdr(sessionName: Self.isEmbeddableHerdrSessionName(name) ? name : nil)
        }
        if zmxAutoEnable {
            if let custom = Self.zmxGlobalCustomCommand { return MuxAutoStart(custom: custom) }
            let name = multiplexerSessionNameOverride ?? Self.zmxGlobalSessionName
            return .zmx(sessionName: Self.isEmbeddableZmxSessionName(name) ? name : Self.zmxDefaultSessionName)
        }
        return nil
    }

    private var baseExecCommand: String? {
        if let muxResumeTarget { return muxResumeTarget.execCommand }
        if let remoteCommand, !remoteCommand.isEmpty {
            return Self.command(remoteCommand, applying: remoteCommandPolicy)
        }
        return initialLaunchCommand ?? muxAutoStart(isMosh: false)?.command
    }

    private var baseMoshSessionCommand: String {
        if let muxResumeTarget { return muxResumeTarget.execCommand ?? "$SHELL -l" }
        if let remoteCommand, !remoteCommand.isEmpty {
            let script = remoteCommandPolicy == .prependPATH ? Self.remoteExecPathPrefix + remoteCommand : remoteCommand
            return LoginShellCommand.runInPOSIXShell(script, login: true)
        }
        if let initialLaunchCommand {
            return "sh -lc \(Self.shellSingleQuote(initialLaunchCommand))"
        }
        return muxAutoStart(isMosh: true)?.command ?? "$SHELL -l"
    }
}

extension SSHConfig {
    var tmuxSocketForResume: TmuxSocketIdentity? {
        if let target = muxResumeTarget { return target.tmuxSocket }
        if let remoteCommand, !remoteCommand.isEmpty {
            return TmuxSocketIdentity.fromStartupCommand(remoteCommand)
        }
        if let initialLaunchCommand {
            return TmuxSocketIdentity.fromStartupCommand(initialLaunchCommand)
        }
        if tmuxAutoEnable {
            if let custom = Self.tmuxGlobalCustomCommand {
                return TmuxSocketIdentity.fromStartupCommand(custom)
            }
            return .defaultServer
        }
        return launchCommand.flatMap(TmuxSocketIdentity.fromStartupCommand)
    }
}
