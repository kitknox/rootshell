//
//  BrowserModel.swift
//  rootshell
//
//  The browser's routing and session model: which network a session's
//  traffic leaves on, which cookie jar it uses, and what a saved browser
//  profile holds.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import Network

/// The physical network a dial must leave on. Anything but `.automatic`
/// fails closed when that network is missing.
nonisolated enum BrowserNetworkPath: Codable, Hashable, Sendable {
    case automatic
    case wifi
    case cellular
    case wired
    case neverCellular
    /// A named interface, such as en7 on a Mac.
    case interface(String)

    var displayName: String {
        switch self {
        case .automatic: return String(localized: "Automatic", comment: "Browser network path: system choice")
        case .wifi: return String(localized: "Wi-Fi Only", comment: "Browser network path")
        case .cellular: return String(localized: "Cellular Only", comment: "Browser network path")
        case .wired: return String(localized: "Ethernet Only", comment: "Browser network path")
        case .neverCellular: return String(localized: "Never Cellular", comment: "Browser network path")
        case .interface(let name): return name
        }
    }

    var shortName: String {
        switch self {
        case .automatic: return String(localized: "Automatic", comment: "Browser network path: system choice")
        case .wifi: return String(localized: "Wi-Fi", comment: "Browser network path, short")
        case .cellular: return String(localized: "Cellular", comment: "Browser network path, short")
        case .wired: return String(localized: "Ethernet", comment: "Browser network path, short")
        case .neverCellular: return String(localized: "No Cellular", comment: "Browser network path, short")
        case .interface(let name): return name
        }
    }

    var iconName: String {
        switch self {
        case .automatic: return "network"
        case .wifi: return "wifi"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .wired: return "cable.connector"
        case .neverCellular: return "antenna.radiowaves.left.and.right.slash"
        case .interface: return "point.3.connected.trianglepath.dotted"
        }
    }

    var requiredInterfaceType: NWInterface.InterfaceType? {
        switch self {
        case .wifi: return .wifi
        case .cellular: return .cellular
        case .wired: return .wiredEthernet
        case .automatic, .neverCellular, .interface: return nil
        }
    }

    /// Why a dial cannot start now, or nil when the network is up.
    func unavailableReason() -> String? {
        switch self {
        case .automatic, .neverCellular:
            return nil
        case .interface(let name):
            return NetworkReachabilityMonitor.interface(named: name) == nil
                ? String(localized: "\(name) is not available.", comment: "Browser: a pinned network interface is down")
                : nil
        case .wifi, .cellular, .wired:
            guard let type = requiredInterfaceType, !NetworkReachabilityMonitor.hasInterface(of: type) else { return nil }
            return String(localized: "\(shortName) is not available.", comment: "Browser: a pinned network is down")
        }
    }

    /// What a dial is held to.
    enum Pin: Sendable {
        case unpinned
        case avoidingCellular
        case interfaceType(NWInterface.InterfaceType)
        case interface(NWInterface)

        func apply(to parameters: NWParameters) {
            switch self {
            case .unpinned: break
            case .avoidingCellular: parameters.prohibitedInterfaceTypes = [.cellular]
            case .interfaceType(let type): parameters.requiredInterfaceType = type
            case .interface(let interface): parameters.requiredInterface = interface
            }
        }
    }

    /// The pin for one dial, resolved once so the availability check and the
    /// dial agree. Nil when the pinned network is down.
    func resolvePin() -> Pin? {
        switch self {
        case .automatic: return .unpinned
        case .neverCellular: return .avoidingCellular
        case .interface(let name): return NetworkReachabilityMonitor.interface(named: name).map(Pin.interface)
        case .wifi, .cellular, .wired:
            guard let type = requiredInterfaceType, NetworkReachabilityMonitor.hasInterface(of: type) else { return nil }
            return .interfaceType(type)
        }
    }
}

/// Where a browser session's connections go.
nonisolated enum BrowserRoute: Codable, Hashable, Sendable {
    /// The system's routing, with in-app Tailscale for tailnet hosts, as SSH does.
    case automatic
    /// Out a specific physical network.
    case network(BrowserNetworkPath)
    /// Only through in-app Tailscale.
    case tailnet
    /// A stable peer ID, independent of the in-app engine's default exit node.
    case exitNode(String)
    /// Through an SSH profile's server; its own connection may be pinned.
    case sshProfile(UUID, firstHop: BrowserNetworkPath)
    /// Through a tssh profile's server.
    case tsshProfile(UUID)
    /// Through an open terminal's connection. Never saved.
    case liveSession(UUID)
    /// One a newer build saved. Nothing loads until another is chosen: no
    /// stand-in route may carry the page.
    case unavailable

    var isAutomatic: Bool { self == .automatic }

    var isPersistable: Bool {
        if case .liveSession = self { return false }
        return true
    }

    var profileID: UUID? {
        switch self {
        case .sshProfile(let id, _), .tsshProfile(let id): return id
        default: return nil
        }
    }

    var iconName: String {
        switch self {
        case .automatic: return "globe"
        case .network(let path): return path.iconName
        case .exitNode: return "arrow.up.forward.app"
        case .tailnet: return "point.3.filled.connected.trianglepath.dotted"
        case .sshProfile, .tsshProfile, .liveSession: return "lock.shield"
        case .unavailable: return "exclamationmark.triangle"
        }
    }

    /// Why an `.unavailable` route loads nothing.
    static var unavailableReason: String {
        String(localized: "This route was saved by a newer version of rootshell. Choose a route to load the page.",
               comment: "Browser: a saved route this version can't use")
    }

    /// A saved route: one this build can't read becomes `.unavailable`, and
    /// its JSON is kept so saving again doesn't lose it.
    static func decodeSaved<Key: CodingKey>(from container: KeyedDecodingContainer<Key>, forKey key: Key)
        -> (route: BrowserRoute?, unrecognized: Data?) {
        guard container.contains(key) else { return (nil, nil) }
        if let route = try? container.decode(BrowserRoute.self, forKey: key) { return (route, nil) }
        let raw = (try? container.decode(AnyCodableValue.self, forKey: key)).flatMap { try? JSONEncoder().encode($0) }
        return (.unavailable, raw)
    }

    /// Writes a saved route back, the unread JSON in place of `.unavailable`.
    static func encodeSaved<Key: CodingKey>(_ route: BrowserRoute?, unrecognized: Data?,
                                            to container: inout KeyedEncodingContainer<Key>, forKey key: Key) throws {
        if route == .unavailable, let unrecognized,
           let raw = try? JSONDecoder().decode(AnyCodableValue.self, from: unrecognized) {
            try container.encode(raw, forKey: key)
        } else {
            try container.encodeIfPresent(route, forKey: key)
        }
    }
}

/// Which cookie jar a session uses.
nonisolated enum BrowserSessionKey: Codable, Hashable, Sendable {
    /// The browser used without a profile.
    case standard
    /// A saved profile's own website data.
    case profile(UUID)
    /// Nothing kept: no cookies, history or restore.
    case ephemeral(UUID)

    var isEphemeral: Bool {
        if case .ephemeral = self { return true }
        return false
    }

    /// The persistent data store, nil for ephemeral sessions.
    var dataStoreIdentifier: UUID? {
        switch self {
        case .standard: return BrowserSessionKey.standardStoreIdentifier
        case .profile(let id): return id
        case .ephemeral: return nil
        }
    }

    static let standardStoreIdentifier = UUID(uuidString: "6B1E2F0C-7A3D-4C35-9B57-3F8A0D2C51E4")!
}

/// What a saved browser profile holds (in `ProfileExtensionPayload`).
nonisolated struct BrowserProfileConfig: Codable, Hashable, Sendable {
    var homepage: String
    var route: BrowserRoute
    /// Keeps no cookies, history or open pages.
    var isPrivate: Bool
    var blocksContent: Bool
    var blocksWebRTC: Bool
    var requestsDesktopSite: Bool
    var javaScriptEnabled: Bool
    var userAgent: BrowserUserAgent
    /// "host:port" to the SHA-256 of a certificate the user chose to trust.
    var certificateExceptions: [String: String]
    /// A newer build's route, kept verbatim while `route` is `.unavailable`.
    private var unrecognizedRoute: Data?

    init(homepage: String = "", route: BrowserRoute = .automatic, isPrivate: Bool = false,
         blocksContent: Bool = true, blocksWebRTC: Bool = true, requestsDesktopSite: Bool = false,
         javaScriptEnabled: Bool = true, userAgent: BrowserUserAgent = .standard, certificateExceptions: [String: String] = [:]) {
        self.homepage = homepage
        self.route = route
        self.isPrivate = isPrivate
        self.blocksContent = blocksContent
        self.blocksWebRTC = blocksWebRTC
        self.requestsDesktopSite = requestsDesktopSite
        self.javaScriptEnabled = javaScriptEnabled
        self.userAgent = userAgent
        self.certificateExceptions = certificateExceptions
    }

    private enum CodingKeys: String, CodingKey {
        case homepage, route, isPrivate, blocksContent, blocksWebRTC, requestsDesktopSite, javaScriptEnabled, userAgent, certificateExceptions
    }

    /// Field-tolerant, so a route a newer build added never sinks the profile.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        homepage = (try? c.decodeIfPresent(String.self, forKey: .homepage)) ?? nil ?? ""
        let saved = BrowserRoute.decodeSaved(from: c, forKey: .route)
        route = saved.route ?? .automatic
        unrecognizedRoute = saved.unrecognized
        isPrivate = (try? c.decodeIfPresent(Bool.self, forKey: .isPrivate)) ?? nil ?? false
        blocksContent = (try? c.decodeIfPresent(Bool.self, forKey: .blocksContent)) ?? nil ?? true
        blocksWebRTC = (try? c.decodeIfPresent(Bool.self, forKey: .blocksWebRTC)) ?? nil ?? true
        requestsDesktopSite = (try? c.decodeIfPresent(Bool.self, forKey: .requestsDesktopSite)) ?? nil ?? false
        javaScriptEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .javaScriptEnabled)) ?? nil ?? true
        userAgent = (try? c.decodeIfPresent(BrowserUserAgent.self, forKey: .userAgent)) ?? nil ?? .standard
        certificateExceptions = (try? c.decodeIfPresent([String: String].self, forKey: .certificateExceptions)) ?? nil ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(homepage, forKey: .homepage)
        try BrowserRoute.encodeSaved(route, unrecognized: unrecognizedRoute, to: &c, forKey: .route)
        try c.encode(isPrivate, forKey: .isPrivate)
        try c.encode(blocksContent, forKey: .blocksContent)
        try c.encode(blocksWebRTC, forKey: .blocksWebRTC)
        try c.encode(requestsDesktopSite, forKey: .requestsDesktopSite)
        try c.encode(javaScriptEnabled, forKey: .javaScriptEnabled)
        try c.encode(userAgent, forKey: .userAgent)
        try c.encode(certificateExceptions, forKey: .certificateExceptions)
    }

    var homepageURL: URL? { BrowserAddressInput.url(from: homepage) }
}

/// One browser pane's connection: the live counterpart of a saved profile.
nonisolated struct BrowserSessionConfig: Equatable, Sendable {
    var sessionKey: BrowserSessionKey
    var profileID: UUID?
    var route: BrowserRoute
    var url: URL?
    var title: String?
    var pageZoom: Double?
    /// A ports-pill page: the loopback forward's port, whose self-signed
    /// certificate the SSH tunnel already vouches for.
    var trustedLoopbackPort: Int?
    /// A newer build's route, kept verbatim while `route` is `.unavailable`.
    var unrecognizedRoute: Data?

    init(sessionKey: BrowserSessionKey = .standard, profileID: UUID? = nil, route: BrowserRoute = .automatic,
         url: URL? = nil, title: String? = nil, pageZoom: Double? = nil, trustedLoopbackPort: Int? = nil) {
        self.sessionKey = sessionKey
        self.profileID = profileID
        self.route = route
        self.url = url
        self.title = title
        self.pageZoom = pageZoom
        self.trustedLoopbackPort = trustedLoopbackPort
    }

    /// Saved with the window: never private pages, port previews or a
    /// route through one terminal's connection.
    var isPersistable: Bool { !sessionKey.isEphemeral && route.isPersistable }

    var displayName: String {
        if let title, !title.isEmpty { return title }
        return url?.host() ?? String(localized: "Browser", comment: "Browser pane fallback title")
    }
}

/// Where a new browser page goes.
enum BrowserPlacement: Equatable {
    case tab
    case backgroundTab
    case split(SplitTree<SplitPaneView>.NewDirection)
    case floating
}

/// The User-Agent a session sends. Presets mirror current browsers; `.custom`
/// sends any string.
nonisolated enum BrowserUserAgent: Codable, Hashable, Sendable, Identifiable {
    case standard
    case safariMac
    case safariIPhone
    case safariIPad
    case chromeMac
    case chromeWindows
    case chromeAndroid
    case firefoxMac
    case firefoxWindows
    case edgeWindows
    case custom(String)

    static let presets: [BrowserUserAgent] = [
        .standard, .safariMac, .safariIPhone, .safariIPad, .chromeMac, .chromeWindows, .chromeAndroid,
        .firefoxMac, .firefoxWindows, .edgeWindows,
    ]

    var id: String { storageValue }

    var displayName: String {
        switch self {
        case .standard: return String(localized: "Default", comment: "Browser user agent preset")
        case .safariMac: return "Safari (Mac)"
        case .safariIPhone: return "Safari (iPhone)"
        case .safariIPad: return "Safari (iPad)"
        case .chromeMac: return "Chrome (Mac)"
        case .chromeWindows: return "Chrome (Windows)"
        case .chromeAndroid: return "Chrome (Android)"
        case .firefoxMac: return "Firefox (Mac)"
        case .firefoxWindows: return "Firefox (Windows)"
        case .edgeWindows: return "Edge (Windows)"
        case .custom: return String(localized: "Custom", comment: "Browser user agent preset")
        }
    }

    /// The header value, nil for WebKit's own (with a Safari suffix).
    var string: String? {
        let chrome = "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0"
        switch self {
        case .standard: return nil
        case .safariMac:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Safari/605.1.15"
        case .safariIPhone:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Mobile/15E148 Safari/604.1"
        case .safariIPad:
            return "Mozilla/5.0 (iPad; CPU OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Mobile/15E148 Safari/604.1"
        case .chromeMac:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) \(chrome) Safari/537.36"
        case .chromeWindows:
            return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) \(chrome) Safari/537.36"
        case .chromeAndroid:
            return "Mozilla/5.0 (Linux; Android 10; K) \(chrome) Mobile Safari/537.36"
        case .firefoxMac:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:146.0) Gecko/20100101 Firefox/146.0"
        case .firefoxWindows:
            return "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:146.0) Gecko/20100101 Firefox/146.0"
        case .edgeWindows:
            return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) \(chrome) Safari/537.36 Edg/143.0.0.0"
        case .custom(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Desktop presets also ask WebKit for desktop layout.
    var isDesktop: Bool {
        switch self {
        case .safariMac, .chromeMac, .chromeWindows, .firefoxMac, .firefoxWindows, .edgeWindows: return true
        default: return false
        }
    }

    /// For a settings string: a preset's name, or "custom:<string>".
    var storageValue: String {
        switch self {
        case .standard: return "standard"
        case .safariMac: return "safariMac"
        case .safariIPhone: return "safariIPhone"
        case .safariIPad: return "safariIPad"
        case .chromeMac: return "chromeMac"
        case .chromeWindows: return "chromeWindows"
        case .chromeAndroid: return "chromeAndroid"
        case .firefoxMac: return "firefoxMac"
        case .firefoxWindows: return "firefoxWindows"
        case .edgeWindows: return "edgeWindows"
        case .custom(let value): return "custom:\(value)"
        }
    }

    init(storageValue: String) {
        if storageValue.hasPrefix("custom:") {
            self = .custom(String(storageValue.dropFirst("custom:".count)))
        } else {
            self = Self.presets.first { $0.storageValue == storageValue } ?? .standard
        }
    }

    init(from decoder: Decoder) throws {
        self.init(storageValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageValue)
    }

    /// Appended to WebKit's own string so sites see a Safari-like agent.
    static let safariSuffix = "Version/26.2 Mobile/15E148 Safari/604.1"
}
