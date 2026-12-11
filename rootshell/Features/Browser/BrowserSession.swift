//
//  BrowserSession.swift
//  rootshell
//
//  One cookie jar and one way out, shared by every pane opened from it.
//  Every page connection goes through the session's loopback SOCKS proxy,
//  which blocks listed hosts and dials the session's route; WebKit is told
//  to use only that proxy, so nothing leaves another way.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import CryptoKit
import Foundation
import ImageIO
import Network
import UIKit
import WebKit
import os

/// One proxied connection, for the connection log.
struct BrowserConnectionEvent: Identifiable, Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case opened
        case blocked(rule: String)
        case refused(String)
        case failed(String)
        case closed(bytesIn: Int, bytesOut: Int, duration: TimeInterval)
    }

    let id = UUID()
    let date: Date
    let host: String
    let port: Int
    let route: String
    let outcome: Outcome
}

/// What the proxy threads read without hopping to the main actor.
nonisolated final class BrowserRouteHolder: @unchecked Sendable {
    struct State {
        var upstream: (any BrowserUpstream)?
        var blocksContent = true
        var blockingPaused = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    var state: State { lock.withLock { $0 } }

    func update(_ body: (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    /// Swaps the route; the old one's connections close with it.
    func swap(_ upstream: (any BrowserUpstream)?) -> (any BrowserUpstream)? {
        lock.withLock { state in
            defer { state.upstream = upstream }
            return state.upstream
        }
    }
}

@MainActor
@Observable
final class BrowserSession {
    enum Status: Equatable {
        case idle
        case connecting
        case ready
        case unavailable(String)
    }

    let key: BrowserSessionKey
    private(set) var profileID: UUID?
    /// Fixed for the session: a tab that changes route moves to another session.
    let route: BrowserRoute
    private(set) var status: Status = .idle
    private(set) var events: [BrowserConnectionEvent] = []
    private(set) var blockedCount = 0
    var blockingPaused = false {
        didSet { holder.update { $0.blockingPaused = blockingPaused } }
    }
    var blocksContent: Bool {
        didSet { holder.update { $0.blocksContent = blocksContent } }
    }
    var blocksWebRTC: Bool
    var javaScriptEnabled: Bool
    var requestsDesktopSite: Bool
    var userAgent: BrowserUserAgent
    /// "host:port" to SHA-256 of a certificate trusted despite failing checks.
    private(set) var certificateExceptions: [String: String]
    var homepage: URL?

    @ObservationIgnored let dataStore: WKWebsiteDataStore
    @ObservationIgnored let holder = BrowserRouteHolder()
    @ObservationIgnored private var server: SOCKS5ProxyServer?
    @ObservationIgnored private var starting: Task<Bool, Never>?
    /// Set once the last pane lets go; a start still in flight then undoes itself.
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private let credentials = SOCKS5Handler.Credentials(
        username: UUID().uuidString, password: UUID().uuidString)
    /// The pane prompts (host keys) are shown over.
    @ObservationIgnored weak var presenter: (any ConnectionPane)?
    @ObservationIgnored fileprivate var paneCount = 0

    private static let logger = Logger(subsystem: "com.rootshell", category: "BrowserSession")
    private static let maxEvents = 500

    fileprivate init(key: BrowserSessionKey, route: BrowserRoute, profile: ConnectionProfile?, storeIdentifier: UUID?) {
        self.key = key
        self.profileID = profile?.id
        let config = profile?.browserConfig
        let store = SettingsStore.shared
        self.route = route
        self.blocksContent = config?.blocksContent ?? store.value(Settings.Browser.blocksContent)
        self.blocksWebRTC = config?.blocksWebRTC ?? store.value(Settings.Browser.blocksWebRTC)
        self.javaScriptEnabled = config?.javaScriptEnabled ?? true
        self.requestsDesktopSite = config?.requestsDesktopSite ?? false
        self.userAgent = config?.userAgent ?? BrowserUserAgent(storageValue: store.value(Settings.Browser.userAgent))
        self.homepage = config?.homepageURL ?? BrowserAddressInput.url(from: store.value(Settings.Browser.homepage), allowsSearch: false)
        if let config {
            self.certificateExceptions = config.certificateExceptions
        } else {
            self.certificateExceptions = Self.parseExceptions(store.value(Settings.Browser.certificateExceptions))
        }
        if let identifier = storeIdentifier {
            self.dataStore = WKWebsiteDataStore(forIdentifier: identifier)
        } else {
            self.dataStore = .nonPersistent()
        }
        holder.update { $0.blocksContent = blocksContent }
        if route == .unavailable { status = .unavailable(BrowserRoute.unavailableReason) }
    }

    // MARK: - Proxy

    /// Starts the proxy and points the data store at it. Until this returns
    /// true the session refuses to load anything.
    @discardableResult
    func ensureStarted() async -> Bool {
        guard !isShutDown else { return false }
        if let server, server.isListening { return true }
        if let starting { return await starting.value }
        let task = Task { await self.startProxy() }
        starting = task
        defer { starting = nil }
        return await task.value
    }

    private func startProxy() async -> Bool {
        await BlocklistCatalog.shared.ready()
        guard !isShutDown else { return false }
        if holder.state.upstream == nil {
            _ = holder.swap(makeUpstream(for: route))
        }
        let previousPort = server?.port ?? 0
        await server?.stop()
        let holder = holder
        let server = SOCKS5ProxyServer(
            dial: { host, port, bridge in
                guard let upstream = holder.state.upstream else {
                    throw BrowserUpstreamError.unreachable("No route")
                }
                return try await upstream.dial(host: host, port: port, bridge: bridge)
            },
            credentials: credentials,
            gate: { host, _ in
                let state = holder.state
                guard state.blocksContent, !state.blockingPaused else { return nil }
                return BrowserBlockingRules.current.blockingRule(for: host) == nil ? nil : SOCKS5Handler.replyNotAllowed
            },
            maxConnections: 256,
            onEvent: { [weak self] event in
                Task { @MainActor in self?.record(event) }
            })
        do {
            let port: Int
            if previousPort > 0, let reused = try? await server.start(port: previousPort) {
                port = reused
            } else {
                port = try await server.start(port: 0)
            }
            // The last pane went away while this bound: nobody may use it.
            guard !isShutDown else {
                await server.stop()
                return false
            }
            self.server = server
            applyProxy(port: port)
            return true
        } catch {
            Self.logger.error("Browser proxy failed: \(error.localizedDescription, privacy: .public)")
            status = .unavailable(error.localizedDescription)
            return false
        }
    }

    private func applyProxy(port: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: nwPort))
        proxy.applyCredential(username: credentials.username, password: credentials.password)
        proxy.allowFailover = false
        currentProxyConfiguration = proxy
        dataStore.proxyConfigurations = [proxy]
    }

    /// iOS may reclaim the listener while the app is suspended.
    func resumeAfterForeground() {
        guard paneCount > 0, server?.isListening != true else { return }
        Task { await ensureStarted() }
    }

    private func record(_ event: SOCKS5ProxyServer.Event) {
        let label = holder.state.upstream?.label ?? routeLabel
        let entry: BrowserConnectionEvent
        switch event {
        case .opened(let host, let port):
            entry = BrowserConnectionEvent(date: Date(), host: host, port: port, route: label, outcome: .opened)
            status = .ready
        case .refused(let host, let port, let code):
            if code == SOCKS5Handler.replyNotAllowed, let rule = BrowserBlockingRules.current.blockingRule(for: host) {
                blockedCount += 1
                BlocklistCatalog.shared.noteBlocked()
                entry = BrowserConnectionEvent(date: Date(), host: host, port: port, route: label, outcome: .blocked(rule: rule))
            } else {
                entry = BrowserConnectionEvent(date: Date(), host: host, port: port, route: label,
                                               outcome: .refused(String(localized: "Refused", comment: "Browser connection log")))
            }
        case .failed(let host, let port, let code, let message):
            entry = BrowserConnectionEvent(date: Date(), host: host, port: port, route: label, outcome: .failed(message))
            if case .network(let path) = route, let reason = path.unavailableReason() {
                status = .unavailable(reason)
            } else if code != SOCKS5Handler.replyConnectionRefused, status != .ready {
                // A closed port says nothing about the route itself.
                status = .unavailable(message)
            }
        case .closed(let host, let port, let bytesIn, let bytesOut, let duration):
            entry = BrowserConnectionEvent(date: Date(), host: host, port: port, route: label,
                                           outcome: .closed(bytesIn: bytesIn, bytesOut: bytesOut, duration: duration))
        }
        events.append(entry)
        if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
    }

    /// Why the proxy last failed to reach `host`, if it did so moments ago.
    func recentFailure(host: String) -> String? {
        let cutoff = Date().addingTimeInterval(-15)
        for event in events.reversed() {
            guard event.date >= cutoff else { return nil }
            guard event.host.caseInsensitiveCompare(host) == .orderedSame else { continue }
            if case .failed(let message) = event.outcome { return message }
            return nil
        }
        return nil
    }

    /// A new load clears a failure the last one left on the chip.
    func noteLoadStarted() {
        if case .unavailable = status { status = .connecting }
    }

    func clearLog() {
        events.removeAll()
    }

    // MARK: - Route

    private func makeUpstream(for route: BrowserRoute) -> any BrowserUpstream {
        let label = Self.label(for: route)
        let prompt: @Sendable (HostKeyValidationRequest) async -> HostKeyValidationResult = { [weak self] request in
            let presenter = await MainActor.run { self?.presenter }
            return await MainAlertController.routeHostKeyValidation(request, sessionLabel: label, from: presenter)
        }
        switch route {
        case .automatic:
            return DirectUpstream(path: .automatic)
        case .network(let path):
            return DirectUpstream(path: path)
        case .tailnet:
            return TailnetUpstream()
        case .sshProfile(let id, let firstHop):
            return SSHProfileUpstream(profileID: id, label: label, firstHop: firstHop, onHostKeyValidation: prompt)
        case .tsshProfile(let id):
            return TSSHProfileUpstream(profileID: id, label: label, onHostKeyValidation: prompt)
        case .liveSession(let uuid):
            return LiveSessionUpstream(terminalUUID: uuid, label: label)
        case .unavailable:
            return RefusingUpstream(label: label, reason: BrowserRoute.unavailableReason)
        }
    }

    var routeLabel: String { Self.label(for: route) }

    static func label(for route: BrowserRoute) -> String {
        switch route {
        case .automatic:
            return String(localized: "Automatic", comment: "Browser route: system routing")
        case .network(let path):
            return path.shortName
        case .tailnet:
            return "Tailscale"
        case .sshProfile(let id, _), .tsshProfile(let id):
            let name = ConnectionProfileManager.shared.profile(for: id)?.name ?? String(localized: "missing profile", comment: "Browser route to a deleted profile")
            return String(localized: "via \(name)", comment: "Browser route through a server, e.g. via bastion")
        case .liveSession(let uuid):
            let name = LiveSessionUpstream.terminal(withUUID: uuid)?.connectionConfig.hostDisplayName
                ?? String(localized: "terminal", comment: "Browser route through an open terminal")
            return String(localized: "via \(name)", comment: "Browser route through a server, e.g. via bastion")
        case .unavailable:
            return String(localized: "Choose Route", comment: "Browser route chip when the saved route can't be used")
        }
    }

    // MARK: - Pages

    /// A configuration for a new page in this session.
    func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = javaScriptEnabled
        configuration.defaultWebpagePreferences.preferredContentMode = (requestsDesktopSite || userAgent.isDesktop) ? .desktop : .mobile
        configuration.applicationNameForUserAgent = BrowserUserAgent.safariSuffix
        if blocksWebRTC && !route.isAutomatic {
            configuration.userContentController.addUserScript(WKUserScript(
                source: Self.disableWebRTCScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        return configuration
    }

    /// WebRTC's UDP would leave outside the proxy and give away the real path.
    private static let disableWebRTCScript = """
    (function () {
      ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel'].forEach(function (name) {
        try { Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false }); } catch (e) {}
      });
    })();
    """

    /// The build's destination policy, applied to every navigation.
    func allowsNavigation(to url: URL) async -> Bool {
        guard BrowserDestinationPolicy.current == .privateNetworks else { return true }
        guard let scheme = url.scheme?.lowercased() else { return false }
        if ["about", "blob", "data"].contains(scheme) { return true }
        guard ["http", "https"].contains(scheme), let host = url.host(), !host.isEmpty else { return false }
        if let verdict = BrowserDestinationPolicy.staticVerdict(forHost: host) { return verdict }
        #if !CHINA_BUILD
        if TailnetRouting.shared.looksLikeTailnet(host) { return true }
        #endif
        if Self.savedHosts().contains(host.lowercased()) { return true }
        switch route {
        case .liveSession:
            return true
        case .unavailable:
            // Its dial refuses everything and says why.
            return true
        case .sshProfile, .tsshProfile:
            // The server resolves these names, so ask it: the local resolver
            // would leak them, and its answer says nothing about the server's.
            guard await ensureStarted(),
                  let addresses = await holder.state.upstream?.resolveRemotely(host), !addresses.isEmpty else { return false }
            return addresses.allSatisfy { IPAddressClass.parse($0).map(IPAddressClass.isPrivate) ?? false }
        case .automatic, .network, .tailnet:
            return await BrowserDestinationPolicy.resolvesOnlyToPrivate(host)
        }
    }

    /// Hosts of saved profiles: the user's own servers.
    private static func savedHosts() -> Set<String> {
        Set(ConnectionProfileManager.shared.profiles.flatMap { profile -> [String] in
            var hosts = [profile.sshConfig.host.lowercased()]
            if let vnc = profile.vncConfig { hosts.append(vnc.host.lowercased()) }
            if let kvm = profile.kvmConfig { hosts.append(kvm.host.lowercased()) }
            return hosts.filter { !$0.isEmpty }
        })
    }

    // MARK: - Certificates

    func isTrusted(_ trust: SecTrust, host: String, port: Int) -> Bool {
        guard let fingerprint = Self.fingerprint(of: trust) else { return false }
        return certificateExceptions["\(host):\(port)"] == fingerprint
    }

    func trustCertificate(_ trust: SecTrust, host: String, port: Int) {
        guard let fingerprint = Self.fingerprint(of: trust) else { return }
        certificateExceptions["\(host):\(port)"] = fingerprint
        persistExceptions()
    }

    func removeCertificateException(_ hostPort: String) {
        certificateExceptions[hostPort] = nil
        persistExceptions()
    }

    private func persistExceptions() {
        if let profileID, var profile = ConnectionProfileManager.shared.profile(for: profileID), var config = profile.browserConfig {
            config.certificateExceptions = certificateExceptions
            profile.browserConfig = config
            try? ConnectionProfileManager.shared.updateProfile(profile)
        } else if key == .standard {
            SettingsStore.shared.set(Settings.Browser.certificateExceptions,
                                     certificateExceptions.map { "\($0.key)=\($0.value)" }.sorted())
        }
    }

    private static func parseExceptions(_ entries: [String]) -> [String: String] {
        var result: [String: String] = [:]
        for entry in entries {
            let parts = entry.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { result[String(parts[0])] = String(parts[1]) }
        }
        return result
    }

    nonisolated static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let data = SecCertificateCopyData(leaf) as Data
        return SHA256Digest.hex(of: data)
    }

    // MARK: - Profile

    /// Writes this session's live settings back to its profile.
    func saveToProfile() {
        guard let profileID, var profile = ConnectionProfileManager.shared.profile(for: profileID) else { return }
        var config = profile.browserConfig ?? BrowserProfileConfig()
        if route.isPersistable { config.route = route }
        config.blocksContent = blocksContent
        config.blocksWebRTC = blocksWebRTC
        config.javaScriptEnabled = javaScriptEnabled
        config.requestsDesktopSite = requestsDesktopSite
        config.userAgent = userAgent
        config.certificateExceptions = certificateExceptions
        profile.browserConfig = config
        try? ConnectionProfileManager.shared.updateProfile(profile)
    }

    /// Clears this jar on every route, not just the one this tab rides.
    func clearWebsiteData() async {
        clearFaviconCache()
        guard let base = key.dataStoreIdentifier else {
            await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            return
        }
        await BrowserSessions.clearData(forJar: base)
    }

    // MARK: - Favicons (origin-scoped, routed strictly through this session's proxy)

    private var currentProxyConfiguration: ProxyConfiguration?
    private var faviconCache: [String: Data] = [:]
    private var faviconInFlight: [String: Task<Data?, Never>] = [:]
    private var faviconCacheGeneration: UInt64 = 0
    private static let maxCachedFavicons = 128
    private static let maxFaviconBytes = 512 * 1024
    /// Base64-encoded 512 KiB is ~699 KiB plus header overhead.
    static let maxDataURILength = 700 * 1024
    static let maxHTTPURLLength = 8 * 1024

    func clearFaviconCache() {
        faviconCacheGeneration &+= 1
        for task in faviconInFlight.values { task.cancel() }
        faviconInFlight.removeAll()
        faviconCache.removeAll()
    }

    /// Canonical `scheme://host[:port]` origin key for HTTP(S) pages.
    nonisolated static func originKey(for url: URL?) -> String? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host(), !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased()
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    func cachedFavicon(forOrigin originKey: String) -> Data? {
        faviconCache[originKey]
    }

    /// Fetches the first usable favicon candidate strictly over this session's
    /// SOCKS5 proxy (respecting route, destination policy, and TLS exceptions).
    /// Returns nil without contacting the network if the proxy is not listening.
    func fetchFavicon(candidates: [URL], originKey: String, trustedLoopbackPort: Int?) async -> Data? {
        if let cached = faviconCache[originKey] { return cached }
        if let existing = faviconInFlight[originKey] { return await existing.value }
        guard !isShutDown, server?.isListening == true, let proxy = currentProxyConfiguration else {
            return nil
        }

        let generation = faviconCacheGeneration
        let exceptions = certificateExceptions
        // Register the shared in-flight task before the first suspension so
        // concurrent tabs for the same origin coalesce into a single fetch,
        // and publish to `faviconCache` before the task completes so every
        // waiter immediately sees the cached entry.
        let task = Task<Data?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await self.downloadFavicon(
                candidates: candidates,
                proxy: proxy,
                exceptions: exceptions,
                trustedLoopbackPort: trustedLoopbackPort
            )
            if !self.isShutDown, generation == self.faviconCacheGeneration {
                if let result {
                    if self.faviconCache.count >= Self.maxCachedFavicons, let oldest = self.faviconCache.keys.first {
                        self.faviconCache.removeValue(forKey: oldest)
                    }
                    self.faviconCache[originKey] = result
                }
                self.faviconInFlight[originKey] = nil
            }
            return result
        }

        faviconInFlight[originKey] = task
        return await task.value
    }

    private func downloadFavicon(
        candidates: [URL],
        proxy: ProxyConfiguration,
        exceptions: [String: String],
        trustedLoopbackPort: Int?
    ) async -> Data? {
        var allowedCandidates: [URL] = []
        for url in candidates {
            if Task.isCancelled { return nil }
            let scheme = url.scheme?.lowercased()
            if scheme == "data" {
                if url.absoluteString.utf8.count <= Self.maxDataURILength {
                    allowedCandidates.append(url)
                }
            } else if (scheme == "http" || scheme == "https"),
                      url.absoluteString.utf8.count <= Self.maxHTTPURLLength,
                      await allowsNavigation(to: url) {
                allowedCandidates.append(url)
            }
        }
        guard !allowedCandidates.isEmpty, !Task.isCancelled else { return nil }

        let config = URLSessionConfiguration.ephemeral
        config.proxyConfigurations = [proxy]
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false

        let delegate = BrowserFaviconSessionDelegate(
            certificateExceptions: exceptions,
            trustedLoopbackPort: trustedLoopbackPort,
            allowRedirect: { [weak self] url in
                guard let self else { return false }
                return await self.allowsNavigation(to: url)
            }
        )
        let urlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { urlSession.finishTasksAndInvalidate() }

        for url in allowedCandidates {
            if Task.isCancelled { return nil }
            let rawData: Data?
            if url.scheme?.lowercased() == "data" {
                if url.absoluteString.utf8.count <= Self.maxDataURILength,
                   let raw = try? Data(contentsOf: url),
                   raw.count <= Self.maxFaviconBytes {
                    rawData = raw
                } else {
                    rawData = nil
                }
            } else {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                rawData = await Self.streamBoundedBody(request: request, using: urlSession, maxBytes: Self.maxFaviconBytes)
            }
            guard let rawData, !Task.isCancelled else { continue }
            if let png = await Task.detached(priority: .utility, operation: {
                Self.normalizedFaviconPNG(from: rawData)
            }).value {
                return png
            }
        }
        return nil
    }

    @concurrent
    private nonisolated static func streamBoundedBody(
        request: URLRequest,
        using urlSession: URLSession,
        maxBytes: Int
    ) async -> Data? {
        do {
            let (bytes, response) = try await urlSession.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else { return nil }
            if http.expectedContentLength > Int64(maxBytes) { return nil }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(Int(http.expectedContentLength))
            }
            for try await byte in bytes {
                if Task.isCancelled { return nil }
                if data.count >= maxBytes { return nil }
                data.append(byte)
            }
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    private nonisolated static func normalizedFaviconPNG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 48,
              ] as CFDictionary),
              thumbnail.width > 0, thumbnail.height > 0 else { return nil }
        return UIImage(cgImage: thumbnail).pngData()
    }

    fileprivate func shutDown() async {
        isShutDown = true
        currentProxyConfiguration = nil
        clearFaviconCache()
        // A start in flight sees the flag and stops its own listener; wait
        // for it so the upstream it may have installed is closed below.
        _ = await starting?.value
        let old = holder.swap(nil)
        await old?.close()
        await server?.stop()
        server = nil
    }
}

private nonisolated final class BrowserFaviconSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, Sendable {
    let certificateExceptions: [String: String]
    let trustedLoopbackPort: Int?
    let allowRedirect: @Sendable (URL) async -> Bool

    init(
        certificateExceptions: [String: String],
        trustedLoopbackPort: Int?,
        allowRedirect: @escaping @Sendable (URL) async -> Bool
    ) {
        self.certificateExceptions = certificateExceptions
        self.trustedLoopbackPort = trustedLoopbackPort
        self.allowRedirect = allowRedirect
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let host = space.host
        let port = space.port
        if let trustedLoopbackPort, port == trustedLoopbackPort, BrowserAddressInput.isIPv4Loopback(host) {
            return (.useCredential, URLCredential(trust: trust))
        }
        if let fingerprint = BrowserSession.fingerprint(of: trust),
           certificateExceptions["\(host):\(port)"] == fingerprint {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            completionHandler(nil)
            return
        }
        let allowRedirect = self.allowRedirect
        Task {
            completionHandler(await allowRedirect(url) ? request : nil)
        }
    }
}

nonisolated enum SHA256Digest {
    static func hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Registry

/// One session per cookie jar and route: tabs of a profile on the same route
/// share cookies; a tab on another route has its own store, because WebKit
/// sets the proxy per store. A session lives while a pane holds it.
@MainActor
enum BrowserSessions {
    struct Identity: Hashable {
        let key: BrowserSessionKey
        let route: BrowserRoute
    }

    private static var sessions: [Identity: BrowserSession] = [:]
    private static var observingForeground = false

    static var all: [BrowserSession] { Array(sessions.values) }

    /// The session for `config`'s jar and route.
    static func session(for config: BrowserSessionConfig) -> BrowserSession {
        let identity = Identity(key: config.sessionKey, route: config.route)
        if let existing = sessions[identity] { return existing }
        observeForegroundIfNeeded()
        // Settings follow the profile even when its cookies don't (private).
        var profileID = config.profileID
        if case .profile(let id) = config.sessionKey { profileID = id }
        let profile = profileID.flatMap { ConnectionProfileManager.shared.profile(for: $0) }
        let store = storeIdentifier(for: config.sessionKey, route: config.route)
        let session = BrowserSession(key: config.sessionKey, route: config.route, profile: profile, storeIdentifier: store)
        sessions[identity] = session
        return session
    }

    /// Automatic uses the jar's own store; another route gets a stable store
    /// derived from the jar and the route, so its cookies survive relaunch.
    static func storeIdentifier(for key: BrowserSessionKey, route: BrowserRoute) -> UUID? {
        guard let base = key.dataStoreIdentifier else { return nil }
        // Sorted keys: the same route must hash the same on every launch.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard route != .automatic, let encoded = try? encoder.encode(route) else { return base }
        // A name-based (version 5 style) UUID from the jar and the route.
        var bytes = Array(SHA256.hash(data: Data(base.uuidString.utf8) + encoded).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let derived = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                  bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        noteDerivedStore(derived, owner: base)
        return derived
    }

    /// Derived store to the jar that owns it, so cleanup follows profiles.
    private static let ownersKey = "browser.derivedStoreOwners"

    private static func noteDerivedStore(_ id: UUID, owner: UUID) {
        var owners = UserDefaults.standard.dictionary(forKey: ownersKey) as? [String: String] ?? [:]
        guard owners[id.uuidString] != owner.uuidString else { return }
        owners[id.uuidString] = owner.uuidString
        UserDefaults.standard.set(owners, forKey: ownersKey)
    }

    static func retain(_ session: BrowserSession) {
        session.paneCount += 1
    }

    static func release(_ session: BrowserSession) {
        session.paneCount -= 1
        guard session.paneCount <= 0 else { return }
        sessions[Identity(key: session.key, route: session.route)] = nil
        let shutDown = Task { await session.shutDown() }
        if case .profile(let id) = session.key, pendingRemovals.contains(id) {
            Task {
                await shutDown.value
                removeData(forProfile: id)
            }
        }
    }

    /// Profiles deleted while a pane still held their data.
    private static var pendingRemovals: Set<UUID> = []

    /// Removes a deleted profile's website data, every route's. While a pane
    /// still uses it, this waits for the last one to let go.
    static func removeData(forProfile id: UUID) {
        guard !sessions.keys.contains(where: { $0.key == .profile(id) }) else {
            pendingRemovals.insert(id)
            return
        }
        pendingRemovals.remove(id)
        let owners = UserDefaults.standard.dictionary(forKey: ownersKey) as? [String: String] ?? [:]
        let derived = owners.filter { $0.value == id.uuidString }.compactMap { UUID(uuidString: $0.key) }
        Task {
            for store in [id] + derived { try? await WKWebsiteDataStore.remove(forIdentifier: store) }
            var remaining = UserDefaults.standard.dictionary(forKey: ownersKey) as? [String: String] ?? [:]
            for store in derived { remaining[store.uuidString] = nil }
            UserDefaults.standard.set(remaining, forKey: ownersKey)
        }
    }

    /// Clears a jar's base store and every store derived from it for a route.
    static func clearData(forJar base: UUID) async {
        for session in sessions.values where session.key.dataStoreIdentifier == base {
            session.clearFaviconCache()
        }
        let owners = UserDefaults.standard.dictionary(forKey: ownersKey) as? [String: String] ?? [:]
        let derived = owners.filter { $0.value == base.uuidString }.compactMap { UUID(uuidString: $0.key) }
        for id in [base] + derived {
            await WKWebsiteDataStore(forIdentifier: id)
                .removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
    }

    private static func observeForegroundIfNeeded() {
        guard !observingForeground else { return }
        observingForeground = true
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                for session in sessions.values { session.resumeAfterForeground() }
            }
        }
    }
}
