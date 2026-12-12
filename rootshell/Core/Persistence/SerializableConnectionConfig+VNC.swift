import Foundation

extension SerializableConnectionConfig {
    /// VNC config safe for persistence. The VNC password itself is a runtime
    /// Keychain lookup and never touches this struct; only a jump host's
    /// inline SSH config needs stripping, routed through SSHConfigSafe.
    nonisolated struct VNCConfigSafe: Codable, Equatable, Sendable {
        let host: String
        let port: Int
        let username: String?
        let quality: VNCConnectionConfig.QualityMode
        /// Optional for window state written before the setting existed.
        let highPerformanceBandwidth: VNCConnectionConfig.HighPerformanceBandwidth?
        let streamResolution: VNCConnectionConfig.StreamResolution?
        let security: VNCConnectionConfig.SecurityPreference
        let sessionPreference: VNCConnectionConfig.SessionPreference?
        let displaySizingModeRaw: String?
        let displayModeRaw: String?
        let enableRemoteAudio: Bool
        /// Optional for window state written before the setting existed.
        let syncVideoToAudio: Bool?
        /// Optional keeps window-state decoding compatible with builds that
        /// predate login detection. Missing values default on in live configs.
        let promptForLoginPasswordAtLoginWindow: Bool?
        let jump: JumpSafe
        let keyboardToolbar: VNCConnectionConfig.KeyboardToolbarPreference
        /// Optional keeps window-state decoding compatible with builds that
        /// predate the profile setting. Live configs always materialize it.
        let automaticallyEnterFullScreen: Bool?
        let automaticallyEnableCurtainMode: Bool?
        /// Optional for window state written before the setting existed.
        let remoteSystem: VNCConnectionConfig.RemoteSystemPreference?
        /// Optional for window state written before the setting existed.
        let preDisconnectAction: VNCPreDisconnectAction?

        /// Jump routing with the inline SSH config password-stripped.
        nonisolated enum JumpSafe: Codable, Equatable, Sendable {
            case none
            case sshProfile(UUID)
            case sshConfig(SSHConfigSafe)
            case tsshProfile(UUID)
        }

        init(from config: VNCConnectionConfig) {
            self.host = config.host
            self.port = config.port
            self.username = config.username
            self.quality = config.quality
            self.highPerformanceBandwidth = config.highPerformanceBandwidth
            self.streamResolution = config.streamResolution
            self.security = config.security
            self.sessionPreference = config.sessionPreference
            self.displaySizingModeRaw = config.displaySizingModeRaw
            self.displayModeRaw = config.displayModeRaw
            self.enableRemoteAudio = config.enableRemoteAudio
            self.syncVideoToAudio = config.syncVideoToAudio
            self.promptForLoginPasswordAtLoginWindow =
                config.promptForLoginPasswordAtLoginWindow
            self.keyboardToolbar = config.keyboardToolbar
            self.automaticallyEnterFullScreen = config.automaticallyEnterFullScreen
            self.automaticallyEnableCurtainMode = config.automaticallyEnableCurtainMode
            self.remoteSystem = config.remoteSystem
            self.preDisconnectAction = config.preDisconnectAction.isEnabled
                ? config.preDisconnectAction : nil
            switch config.jump {
            case .none:
                self.jump = .none
            case .sshProfile(let id):
                self.jump = .sshProfile(id)
            case .sshConfig(let ssh):
                self.jump = .sshConfig(SSHConfigSafe(from: ssh))
            case .tsshProfile(let id):
                self.jump = .tsshProfile(id)
            }
        }

        // @MainActor: builds a live VNCConnectionConfig (MainActor type) and
        // may build an SSHConfig via toSSHConfig(); Codable stays nonisolated.
        @MainActor
        func toVNCConfig() -> VNCConnectionConfig {
            let liveJump: VNCConnectionConfig.Jump
            switch jump {
            case .none:
                liveJump = .none
            case .sshProfile(let id):
                liveJump = .sshProfile(id)
            case .sshConfig(let safe):
                liveJump = .sshConfig(safe.toSSHConfig())
            case .tsshProfile(let id):
                liveJump = .tsshProfile(id)
            }
            return VNCConnectionConfig(
                host: host,
                port: port,
                username: username,
                quality: quality,
                highPerformanceBandwidth: highPerformanceBandwidth ?? .automatic,
                streamResolution: streamResolution ?? .original,
                security: security,
                sessionPreference: sessionPreference ?? .shareConsole,
                displaySizingModeRaw: displaySizingModeRaw,
                displayModeRaw: displayModeRaw,
                enableRemoteAudio: enableRemoteAudio,
                syncVideoToAudio: syncVideoToAudio ?? false,
                promptForLoginPasswordAtLoginWindow:
                    promptForLoginPasswordAtLoginWindow ?? true,
                jump: liveJump,
                keyboardToolbar: keyboardToolbar,
                remoteSystem: remoteSystem ?? .automatic,
                automaticallyEnterFullScreen: automaticallyEnterFullScreen ?? false,
                automaticallyEnableCurtainMode: automaticallyEnableCurtainMode ?? false,
                preDisconnectAction: preDisconnectAction ?? VNCPreDisconnectAction()
            )
        }

        /// Only a jump host's SSH auth can need re-entry; the VNC password
        /// is resolved from the Keychain at connect time.
        var needsPassword: Bool {
            if case .sshConfig(let safe) = jump { return safe.needsPassword }
            return false
        }
    }
}
