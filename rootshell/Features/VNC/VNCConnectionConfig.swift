//
//  VNCConnectionConfig.swift
//  rootshell
//
//  Persistent configuration for a Screen Sharing / VNC connection.
//

import Foundation

/// App-side configuration for a VNC / Apple Screen Sharing connection.
///
/// Deliberately NOT `nonisolated`: the `Jump.sshConfig` payload embeds
/// `SSHConfig`, whose Codable/Hashable conformances are MainActor-isolated
/// under the project's default isolation, so this type stays MainActor too.
/// All persistence paths (ConnectionProfile, ProfileExtensionPayload) decode
/// on the main actor; window-state restoration goes through the nonisolated
/// `SerializableConnectionConfig.VNCConfigSafe` instead.
///
/// No password field, by design: the VNC password is a runtime Keychain
/// lookup via `VNCPasswordManager` keyed by `passwordKey`, so it can never
/// leak into profile JSON, CKRecords, or window state.
struct VNCConnectionConfig: Codable, Hashable, Sendable {

    nonisolated enum SessionPreference: String, Codable, Hashable, Sendable {
        case shareConsole
        case separateSession

        func validationError(username: String?, security: SecurityPreference) -> String? {
            guard self == .separateSession else { return nil }
            guard let username, !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return String(localized: "Enter the Mac username to log in as the configured user.")
            }
            if security == .none || security == .vncPassword {
                return String(localized: "Choose Automatic or Apple authentication to log in as the configured user.")
            }
            return nil
        }
    }

    /// Connection-mode / quality profile. Raw values match the package's
    /// `VNCConfiguration.VideoQualityMode` and are persisted.
    nonisolated enum QualityMode: String, Codable, CaseIterable, Hashable, Sendable {
        /// Apple High Performance (HEVC over UDP). Requires direct reachability.
        case adaptive
        /// Apple Standard (compressed RFB over TCP).
        case standard
        /// Lossless Zlib/ZRLE over TCP.
        case fullQuality

        var displayName: String {
            switch self {
            case .adaptive:
                return String(localized: "High Performance", comment: "VNC quality mode")
            case .standard:
                return String(localized: "Standard", comment: "VNC quality mode")
            case .fullQuality:
                return String(localized: "Full Quality", comment: "VNC quality mode")
            }
        }
    }

    /// Standard mode's server-side resolution, independent of encoding quality.
    nonisolated enum StreamResolution: String, Codable, Sendable {
        case original, half, automatic
    }

    /// High Performance bitrate range. Raw values are persisted.
    nonisolated enum HighPerformanceBandwidth: String, Codable, CaseIterable, Hashable, Sendable {
        /// Low Bandwidth on cellular and mesh VPN paths, Full otherwise.
        case automatic
        /// The Mac's own 20 to 60 Mbps range.
        case full
        /// 0.3 to 6 Mbps: keeps working on slow paths, softer under heavy motion.
        case low

        var displayName: String {
            switch self {
            case .automatic:
                return String(localized: "Automatic", comment: "VNC High Performance bandwidth")
            case .full:
                return String(localized: "Full", comment: "VNC High Performance bandwidth")
            case .low:
                return String(localized: "Low Bandwidth", comment: "VNC High Performance bandwidth")
            }
        }
    }

    /// Preferred RFB security type. `.automatic` lets the client negotiate
    /// the best type the server offers.
    nonisolated enum SecurityPreference: String, Codable, CaseIterable, Hashable, Sendable {
        case automatic
        case none
        case vncPassword
        case appleDH
        case appleARD
        case appleSRP

        var displayName: String {
            switch self {
            case .automatic:
                return String(localized: "Automatic", comment: "VNC security preference")
            case .none:
                return String(localized: "None", comment: "VNC security preference")
            case .vncPassword:
                return String(localized: "VNC Password", comment: "VNC security preference")
            case .appleDH:
                return String(localized: "Apple Diffie-Hellman", comment: "VNC security preference")
            case .appleARD:
                return String(localized: "Apple Remote Desktop", comment: "VNC security preference")
            case .appleSRP:
                return String(localized: "Apple SRP", comment: "VNC security preference")
            }
        }
    }

    /// The system behind the server. Linux servers that speak Apple's
    /// protocol read Option as Alt rather than Meta.
    nonisolated enum RemoteSystemPreference: String, Codable, CaseIterable, Hashable, Sendable {
        case automatic
        case mac
        case linux

        var displayName: String {
            switch self {
            case .automatic:
                return String(localized: "Automatic", comment: "VNC remote system preference")
            case .mac:
                return String(localized: "Mac", comment: "VNC remote system preference")
            case .linux:
                return String(localized: "Linux", comment: "VNC remote system preference")
            }
        }
    }

    /// Per-connection override for the on-screen keyboard toolbar.
    nonisolated enum KeyboardToolbarPreference: String, Codable, CaseIterable, Hashable, Sendable {
        case followAppSetting
        case on
        case off
    }

    /// How the TCP transport reaches the server. Only Standard / Full Quality
    /// support jumping; High Performance requires direct UDP reachability.
    enum Jump: Codable, Hashable, Sendable {
        case none
        case sshProfile(UUID)
        case sshConfig(SSHConfig)
        case tsshProfile(UUID)

        private enum CodingKeys: String, CodingKey {
            case kind, profileID, sshConfig
        }

        /// Persisted discriminator. `direct` keeps the "none" raw value so
        /// the case name can't collide with `Optional.none` when matching.
        private enum Kind: String {
            case direct = "none"
            case sshProfile
            case sshConfig
            case tsshProfile
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kindRaw = (try? container.decodeIfPresent(String.self, forKey: .kind)) ?? nil
            // Unknown discriminators (from a newer build) and missing/bad
            // payloads degrade to a direct connection, log-free.
            switch kindRaw.flatMap(Kind.init(rawValue:)) {
            case .sshProfile:
                if let id = (try? container.decodeIfPresent(UUID.self, forKey: .profileID)) ?? nil {
                    self = .sshProfile(id)
                } else {
                    self = .none
                }
            case .sshConfig:
                if let config = (try? container.decodeIfPresent(SSHConfig.self, forKey: .sshConfig)) ?? nil {
                    self = .sshConfig(config)
                } else {
                    self = .none
                }
            case .tsshProfile:
                if let id = (try? container.decodeIfPresent(UUID.self, forKey: .profileID)) ?? nil {
                    self = .tsshProfile(id)
                } else {
                    self = .none
                }
            case .direct, nil:
                self = .none
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .none:
                try container.encode(Kind.direct.rawValue, forKey: .kind)
            case .sshProfile(let id):
                try container.encode(Kind.sshProfile.rawValue, forKey: .kind)
                try container.encode(id, forKey: .profileID)
            case .sshConfig(let config):
                try container.encode(Kind.sshConfig.rawValue, forKey: .kind)
                try container.encode(config, forKey: .sshConfig)
            case .tsshProfile(let id):
                try container.encode(Kind.tsshProfile.rawValue, forKey: .kind)
                try container.encode(id, forKey: .profileID)
            }
        }
    }

    /// Hostname or IP address of the VNC server.
    var host: String

    /// TCP port (default 5900).
    var port: Int

    /// Optional username for Apple Remote Desktop style authentication.
    var username: String?

    /// Connection quality profile.
    var quality: QualityMode

    /// Bitrate range High Performance asks the Mac for.
    var highPerformanceBandwidth: HighPerformanceBandwidth

    var streamResolution: StreamResolution

    /// Preferred RFB security type.
    var security: SecurityPreference

    /// Which desktop to request after authenticating to a Mac.
    var sessionPreference: SessionPreference

    /// How the server sizes the remote framebuffer. Stored as the raw string
    /// of the package's `DisplaySizingMode` so persisted profiles are
    /// decoupled from package enum evolution. nil = package default.
    var displaySizingModeRaw: String?

    /// Requested display topology. Raw string of the package's `DisplayMode`.
    /// nil = package default.
    var displayModeRaw: String?

    /// Whether negotiated remote system audio should play on this device.
    var enableRemoteAudio: Bool

    /// Whether video is held back to stay in sync with remote audio.
    var syncVideoToAudio: Bool

    /// Whether detecting a Mac Login Window or lock screen should offer to
    /// type the saved connection password after user confirmation.
    var promptForLoginPasswordAtLoginWindow: Bool

    /// Transport jump for the TCP quality modes.
    var jump: Jump

    /// Per-connection keyboard toolbar override.
    var keyboardToolbar: KeyboardToolbarPreference

    /// Which modifier convention the remote keyboard uses.
    var remoteSystem: RemoteSystemPreference

    /// Whether the pane should enter the in-window full-screen takeover after
    /// its initial connection becomes operational.
    var automaticallyEnterFullScreen: Bool

    /// Request Curtain Mode on every connection, including reconnects.
    var automaticallyEnableCurtainMode: Bool

    /// Runs on the remote computer before an intentional disconnect.
    var preDisconnectAction: VNCPreDisconnectAction

    init(
        host: String,
        port: Int = 5900,
        username: String? = nil,
        quality: QualityMode = .adaptive,
        highPerformanceBandwidth: HighPerformanceBandwidth = .automatic,
        streamResolution: StreamResolution = .original,
        security: SecurityPreference = .automatic,
        sessionPreference: SessionPreference = .shareConsole,
        displaySizingModeRaw: String? = nil,
        displayModeRaw: String? = nil,
        enableRemoteAudio: Bool = true,
        syncVideoToAudio: Bool = false,
        promptForLoginPasswordAtLoginWindow: Bool = true,
        jump: Jump = .none,
        keyboardToolbar: KeyboardToolbarPreference = .followAppSetting,
        remoteSystem: RemoteSystemPreference = .automatic,
        automaticallyEnterFullScreen: Bool = false,
        automaticallyEnableCurtainMode: Bool = false,
        preDisconnectAction: VNCPreDisconnectAction = VNCPreDisconnectAction()
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.quality = quality
        self.highPerformanceBandwidth = highPerformanceBandwidth
        self.streamResolution = streamResolution
        self.security = security
        self.sessionPreference = sessionPreference
        self.displaySizingModeRaw = displaySizingModeRaw
        self.displayModeRaw = displayModeRaw
        self.enableRemoteAudio = enableRemoteAudio
        self.syncVideoToAudio = syncVideoToAudio
        self.promptForLoginPasswordAtLoginWindow = promptForLoginPasswordAtLoginWindow
        self.jump = jump
        self.keyboardToolbar = keyboardToolbar
        self.remoteSystem = remoteSystem
        self.automaticallyEnterFullScreen = automaticallyEnterFullScreen
        self.automaticallyEnableCurtainMode = automaticallyEnableCurtainMode
        self.preDisconnectAction = preDisconnectAction
    }

    // MARK: - Codable (backward-compatible)

    private enum CodingKeys: String, CodingKey {
        case host, port, username, quality, highPerformanceBandwidth, security, sessionPreference
        case streamResolution
        case displaySizingModeRaw, displayModeRaw
        case enableRemoteAudio, syncVideoToAudio, promptForLoginPasswordAtLoginWindow
        case jump, keyboardToolbar, remoteSystem
        case automaticallyEnterFullScreen, automaticallyEnableCurtainMode
        case preDisconnectAction
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Profile extensions are synced as an opaque JSON envelope. Decode
        // every field independently so one field written by a newer or older
        // build cannot erase the otherwise usable connection configuration.
        host = Self.lossyString(in: container, forKey: .host) ?? ""
        port = Self.lossyInt(in: container, forKey: .port) ?? 5900
        username = Self.lossyString(in: container, forKey: .username)

        let qualityRaw = Self.lossyString(in: container, forKey: .quality)
        quality = qualityRaw.flatMap(QualityMode.init(rawValue:))
            ?? Self.legacyQuality(rawValue: qualityRaw)
            ?? .adaptive

        highPerformanceBandwidth = Self.lossyString(in: container, forKey: .highPerformanceBandwidth)
            .flatMap(HighPerformanceBandwidth.init(rawValue:))
            ?? .automatic

        streamResolution = Self.lossyString(in: container, forKey: .streamResolution)
            .flatMap(StreamResolution.init(rawValue:)) ?? .original

        let securityRaw = Self.lossyString(in: container, forKey: .security)
        security = securityRaw.flatMap(SecurityPreference.init(rawValue:))
            ?? Self.legacySecurity(rawValue: securityRaw)
            ?? .automatic
        sessionPreference = Self.lossyString(in: container, forKey: .sessionPreference)
            .flatMap(SessionPreference.init(rawValue:)) ?? .shareConsole

        displaySizingModeRaw = Self.lossyString(in: container, forKey: .displaySizingModeRaw)
        displayModeRaw = Self.lossyString(in: container, forKey: .displayModeRaw)
        enableRemoteAudio = Self.lossyBool(
            in: container,
            forKey: .enableRemoteAudio) ?? true
        syncVideoToAudio = Self.lossyBool(
            in: container,
            forKey: .syncVideoToAudio) ?? false
        promptForLoginPasswordAtLoginWindow = Self.lossyBool(
            in: container,
            forKey: .promptForLoginPasswordAtLoginWindow) ?? true
        jump = ((try? container.decodeIfPresent(Jump.self, forKey: .jump)) ?? nil) ?? .none
        let toolbarRaw = Self.lossyString(in: container, forKey: .keyboardToolbar)
        keyboardToolbar = toolbarRaw.flatMap(KeyboardToolbarPreference.init(rawValue:))
            ?? .followAppSetting
        remoteSystem = Self.lossyString(in: container, forKey: .remoteSystem)
            .flatMap(RemoteSystemPreference.init(rawValue:))
            ?? .automatic
        automaticallyEnterFullScreen = Self.lossyBool(
            in: container,
            forKey: .automaticallyEnterFullScreen) ?? false
        automaticallyEnableCurtainMode = Self.lossyBool(
            in: container,
            forKey: .automaticallyEnableCurtainMode) ?? false
        preDisconnectAction = ((try? container.decodeIfPresent(
            VNCPreDisconnectAction.self,
            forKey: .preDisconnectAction)) ?? nil) ?? VNCPreDisconnectAction()
    }

    private static func lossyString(
        in container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> String? {
        if let value = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil {
            return value
        }
        if let value = (try? container.decodeIfPresent(Int.self, forKey: key)) ?? nil {
            return String(value)
        }
        return nil
    }

    private static func lossyInt(
        in container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Int? {
        if let value = (try? container.decodeIfPresent(Int.self, forKey: key)) ?? nil {
            return value
        }
        if let value = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil {
            return Int(value)
        }
        return nil
    }

    private static func lossyBool(
        in container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Bool? {
        if let value = (try? container.decodeIfPresent(Bool.self, forKey: key)) ?? nil {
            return value
        }
        if let value = (try? container.decodeIfPresent(Int.self, forKey: key)) ?? nil {
            return value != 0
        }
        guard let value = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil else {
            return nil
        }
        switch value.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }

    private static func legacyQuality(rawValue: String?) -> QualityMode? {
        switch rawValue?.lowercased() {
        case "highperformance", "high_performance": return .adaptive
        case "lossless", "full_quality": return .fullQuality
        default: return nil
        }
    }

    private static func legacySecurity(rawValue: String?) -> SecurityPreference? {
        switch rawValue?.lowercased() {
        case "password", "vncauth", "vncauthentication": return .vncPassword
        case "apple30", "dh": return .appleDH
        case "macauthentication", "apple33", "ard": return .appleARD
        case "srp", "apple36": return .appleSRP
        case "noauth": return SecurityPreference.none
        default: return nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encodeIfPresent(username, forKey: .username)
        try container.encode(quality, forKey: .quality)
        try container.encode(highPerformanceBandwidth, forKey: .highPerformanceBandwidth)
        if streamResolution != .original {
            try container.encode(streamResolution, forKey: .streamResolution)
        }
        try container.encode(security, forKey: .security)
        if sessionPreference != .shareConsole {
            try container.encode(sessionPreference, forKey: .sessionPreference)
        }
        try container.encodeIfPresent(displaySizingModeRaw, forKey: .displaySizingModeRaw)
        try container.encodeIfPresent(displayModeRaw, forKey: .displayModeRaw)
        try container.encode(enableRemoteAudio, forKey: .enableRemoteAudio)
        try container.encode(syncVideoToAudio, forKey: .syncVideoToAudio)
        try container.encode(
            promptForLoginPasswordAtLoginWindow,
            forKey: .promptForLoginPasswordAtLoginWindow)
        try container.encode(jump, forKey: .jump)
        try container.encode(keyboardToolbar, forKey: .keyboardToolbar)
        try container.encode(remoteSystem, forKey: .remoteSystem)
        try container.encode(automaticallyEnterFullScreen, forKey: .automaticallyEnterFullScreen)
        // Omitted when unset so existing profiles encode unchanged.
        if automaticallyEnableCurtainMode {
            try container.encode(true, forKey: .automaticallyEnableCurtainMode)
        }
        if preDisconnectAction.isEnabled {
            try container.encode(preDisconnectAction, forKey: .preDisconnectAction)
        }
    }

    // MARK: - Computed Properties

    var sessionPreferenceError: String? {
        sessionPreference.validationError(username: username, security: security)
    }

    /// Automatic in rootshell-vnc 0.1.57 prefers type 33 on Macs but can
    /// fall back to password-only or anonymous access. Require its first
    /// choice for account sessions unless the user chose an Apple method.
    var effectiveSecurity: SecurityPreference {
        sessionPreference == .separateSession && security == .automatic ? .appleARD : security
    }

    /// Only the TCP quality modes can ride a tunnel; High Performance
    /// requires direct UDP reachability.
    var supportsJump: Bool {
        quality != .adaptive
    }

    /// Whether the destination is a mesh VPN name or a 100.64.0.0/10 address,
    /// the range Tailscale and NetBird assign. These paths are often relayed.
    var usesMeshVPNHostname: Bool {
        let normalizedHost = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        let octets = normalizedHost.split(separator: ".").compactMap { UInt8($0) }
        if octets.count == 4, octets[0] == 100, (64...127).contains(octets[1]) {
            return true
        }
        return ["ts.net", "netbird.cloud", "netbird.selfhosted"].contains { suffix in
            normalizedHost == suffix || normalizedHost.hasSuffix(".\(suffix)")
        }
    }

    /// The jump actually applied at connect time (High Performance forces direct).
    var effectiveJump: Jump {
        supportsJump ? jump : .none
    }

    /// Display string for tabs and suggestions ("user@host:port").
    var displayName: String {
        let hostPart = port == 5900 ? host : "\(host):\(port)"
        if let username, !username.isEmpty {
            return "\(username)@\(hostPart)"
        }
        return hostPart
    }
}
