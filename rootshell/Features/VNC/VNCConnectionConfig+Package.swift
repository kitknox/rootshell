import Foundation
import rootshellVNC
import RFBProtocol
import RFBTransport

/// Resolve runtime settings when building the configuration for each connection.
extension VNCConnectionConfig {
    /// Whether High Performance asks the Mac for its low-bandwidth range.
    var usesLowBandwidthHighPerformance: Bool {
        switch highPerformanceBandwidth {
        case .full: return false
        case .low: return true
        case .automatic: return usesUnreliableHighPerformancePath
        }
    }

    /// Off Wi-Fi and wired, or a mesh VPN path. The in-app tailnet also
    /// carries bare peer names the hostname check cannot see.
    var usesUnreliableHighPerformancePath: Bool {
        let network = NetworkReachabilityMonitor.shared
        let localBearer = network.isConnected
            && (network.connectionType == .wifi || network.connectionType == .wired)
        #if !CHINA_BUILD
        let routing = TailnetRouting.shared
        let meshPath = usesMeshVPNHostname
            || (routing.state.enabled && routing.looksLikeTailnet(host))
        #else
        let meshPath = usesMeshVPNHostname
        #endif
        return !localBearer || meshPath
    }

    /// Map to the package configuration. A tunnel `transportProvider` is
    /// installed separately by the session launcher when a jump resolves;
    /// the package clamps `.adaptive` to `.standard` when one is set.
    func toPackageConfiguration() -> VNCConfiguration {
        var configuration = VNCConfiguration(
            videoQualityMode: VNCConfiguration.VideoQualityMode(rawValue: quality.rawValue) ?? .adaptive,
            securityPolicy: packageSecurityPolicy
        )
        configuration.sessionPreference = switch sessionPreference {
        case .shareConsole: .shareConsole
        case .separateSession: .separateSession
        }
        if let raw = displaySizingModeRaw,
           let mode = VNCConfiguration.DisplaySizingMode(rawValue: raw) {
            configuration.displaySizingMode = mode
        }
        if let raw = displayModeRaw,
           let mode = VNCConfiguration.DisplayMode(rawValue: raw) {
            configuration.displayMode = mode
        }
        configuration.highPerformanceBandwidth =
            usesLowBandwidthHighPerformance ? .constrained : .full
        configuration.pausesHighPerformanceMedia = true
        if quality != .adaptive, configuration.displaySizingMode == .remoteDisplay,
           remoteSystem != .linux {
            configuration.streamResolution = switch streamResolution {
            case .original: .original
            case .half: .half
            case .automatic: .automatic
            }
        }
        configuration.enableRemoteAudio = enableRemoteAudio
        #if os(iOS) && !targetEnvironment(macCatalyst)
        configuration.acquireAudioSession = { try AppAudioSession.acquirePlayback() }
        #endif
        configuration.syncVideoToRemoteAudio = syncVideoToAudio
        configuration.promptForLoginPasswordAtLoginWindow =
            promptForLoginPasswordAtLoginWindow
        configuration.cursorRendering = Self.resolvedCursorRendering()
        configuration.remoteSystem = switch remoteSystem {
        case .automatic: .automatic
        case .mac: .mac
        case .linux: .other
        }
        return configuration
    }

    /// A device preference rather than a per-connection one, resolved here
    /// because this is the single place every package configuration is built.
    /// The session launcher rebuilds one from scratch at connect time and
    /// assigns it over the session's, so anything applied only at pane
    /// construction is silently discarded before the handshake.
    private static func resolvedCursorRendering() -> VNCCursorRendering {
        switch ScreenSharingCursorRenderingDefault.current {
        case .local:
            return .client
        case .remote:
            return .server
        }
    }

    private var packageSecurityPolicy: VNCConfiguration.SecurityPolicy {
        switch effectiveSecurity {
        case .automatic: .automatic
        case .none: .none
        case .vncPassword: .vncAuthentication
        case .appleDH: .apple30
        case .appleARD: .macAuthentication
        case .appleSRP: .appleSRP
        }
    }

    /// Package credentials. The password comes from the Keychain at connect
    /// time; it is never stored on this struct.
    func toCredentials(password: String) -> VNCCredentials {
        VNCCredentials(
            host: host,
            port: UInt16(clamping: port),
            password: password,
            username: (username?.isEmpty == false) ? username : nil
        )
    }
}
