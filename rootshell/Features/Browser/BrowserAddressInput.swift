//
//  BrowserAddressInput.swift
//  rootshell
//
//  Turns what was typed in the address field into a URL. Pure, so the
//  test target compiles it on its own.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import CoreGraphics
import Foundation

/// The template itself is the stored value, including for custom config files.
nonisolated enum BrowserSearchProvider: String, CaseIterable {
    case google = "https://www.google.com/search?q=%s"
    case duckDuckGo = "https://duckduckgo.com/?q=%s"
    case chatGPT = "https://chatgpt.com/?q=%s&hints=search"
    case claude = "https://claude.ai/new?q=%s"
    case bing = "https://www.bing.com/search?q=%s"
    case kagi = "https://kagi.com/search?q=%s"
    case startpage = "https://www.startpage.com/do/search?q=%s"

    var name: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .chatGPT: "ChatGPT"
        case .claude: "Claude"
        case .bing: "Bing"
        case .kagi: "Kagi"
        case .startpage: "Startpage"
        }
    }

    var suggestionTemplate: String? {
        switch self {
        case .google: "https://suggestqueries.google.com/complete/search?client=chrome&ie=utf-8&oe=utf-8&q=%s"
        case .duckDuckGo: "https://duckduckgo.com/ac/?is_nav=1&q=%s"
        case .bing: "https://www.bing.com/qsonhs.aspx?q=%s"
        case .kagi: "https://kagi.com/api/autosuggest?q=%s"
        case .startpage: "https://www.startpage.com/osuggestions?q=%s"
        case .chatGPT, .claude: nil
        }
    }
}

nonisolated struct BrowserSearch: Equatable {
    let query: String
    let template: String
    var provider: BrowserSearchProvider? { BrowserSearchProvider(rawValue: template) }

    init(_ text: String, defaultTemplate: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = trimmed.prefix { !$0.isWhitespace }
        if token.first == "@", let choice = BrowserSearchProvider.allCases.first(where: {
            $0.name.lowercased() == token.dropFirst().lowercased()
        }) {
            template = choice.rawValue
            query = String(trimmed.dropFirst(token.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            template = defaultTemplate
            query = trimmed
        }
    }

    /// Encode a single value. URLQueryAllowed would let +, & and = change the query.
    static func url(for query: String, template: String) -> URL? {
        guard !query.isEmpty, template.contains("%s"),
              let encoded = query.addingPercentEncoding(withAllowedCharacters: unreserved),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: encoded)),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host()?.isEmpty == false else { return nil }
        return url
    }

    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    var url: URL? { Self.url(for: query, template: template) }

    /// Recover a prior search from a result page on the same provider.
    /// Do not interpret arbitrary sites' q parameters as previous searches.
    func previousQuery(in page: URL) -> String? {
        guard provider != nil, let endpoint = url, page.host()?.lowercased() == endpoint.host()?.lowercased(),
              page.path == endpoint.path,
              let parts = URLComponents(string: page.absoluteString.replacingOccurrences(of: "+", with: "%20")),
              let value = parts.queryItems?.first(where: { $0.name == "q" })?.value,
              value.lowercased().hasPrefix(query.lowercased()) else { return nil }
        return value
    }

    /// Keep addresses, paths and credentials local. A partial public site
    /// name like "www.gith" or "github." is eligible, but not a full address.
    var suggestionURL: URL? {
        guard let endpoint = provider?.suggestionTemplate, query.count <= 120 else { return nil }
        let name = query.lowercased().hasPrefix("www.") ? query.dropFirst(4) : query[...]
        let stem = name.last == "." ? name.dropLast() : name
        guard stem.count >= 3, stem.contains(where: \.isLetter),
              stem.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
              BrowserAddressInput.url(from: String(stem)) == nil else { return nil }
        return Self.url(for: query, template: endpoint)
    }

    func canRequestSuggestions(enabled: Bool, isPrivate: Bool, hasLocalMatch: Bool) -> Bool {
        enabled && !isPrivate && !hasLocalMatch && suggestionURL != nil
    }

    /// Whitespace around the draft must not restart a lookup or hide its results.
    struct Request: Equatable {
        let session: ObjectIdentifier
        let search: BrowserSearch
    }

    struct Suggestions {
        var site: URL?
        var phrases: [String] = []
        var domainLookup: BrowserSearch?
    }

    /// Providers use different wire formats. Keep navigation hints separate
    /// from phrases, including search phrases that happen to contain a URL.
    private func matches(from data: Data) -> [(text: String, navigation: Bool?)] {
        guard let json = try? JSONSerialization.boundedObject(with: data) else { return [] }
        if provider == .duckDuckGo, let entries = json as? [[String: Any]] {
            return entries.compactMap { entry in
                guard let phrase = entry["phrase"] as? String else { return nil }
                return (phrase, entry["isNav"] as? Bool)
            }
        }
        if provider == .bing, let root = json as? [String: Any], let response = root["AS"] as? [String: Any],
           let groups = response["Results"] as? [[String: Any]] {
            let entries = groups.compactMap { $0["Suggests"] as? [[String: Any]] }.joined()
            return entries.compactMap { entry in
                guard let text = entry["Txt"] as? String else { return nil }
                return (text, nil)
            }
        }
        // OpenSearch, optionally with Google navigation metadata.
        guard let array = json as? [Any], array.count >= 2, let values = array[1] as? [String] else { return [] }
        let types = (array.last as? [String: Any])?["google:suggesttype"] as? [String] ?? []
        return values.enumerated().map { index, text in
            (text, types.indices.contains(index) ? types[index] == "NAVIGATION" : nil)
        }
    }

    func suggestions(from data: Data) -> Suggestions {
        let matches = matches(from: data)
        var result = Suggestions()
        var seen = Set([query.lowercased()])
        for match in matches {
            let text = match.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 200, text.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
            if match.navigation == true || (match.navigation == nil && query.contains(".")) {
                if let url = website(text, explicit: match.navigation == true) {
                    if result.site == nil { result.site = url }
                    continue
                }
                if match.navigation == true { continue }
            }
            if result.phrases.count < 5, seen.insert(text.lowercased()).inserted {
                result.phrases.append(text)
            }
        }
        // Some engines give only words for "gith" but return domains for
        // "github.". Ask the same engine using its top matching word. Never
        // guess a TLD, issue a DNS probe, or send an AI prompt to another engine.
        if result.site == nil, provider != .google, provider?.suggestionTemplate != nil,
           !query.contains("."), let first = matches.first?.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            // Startpage can echo the prefix before the first actual match.
            let words = first == query.lowercased() ? [result.phrases.first?.lowercased(), first] : [first]
            if let word = words.compactMap({ $0 }).first(where: { word in
                word.hasPrefix(query.lowercased()) && (4...40).contains(word.count) &&
                word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            }) {
                result.domainLookup = BrowserSearch(word + ".", defaultTemplate: template)
            }
        }
        return result
    }

    /// Only accept an entire, prefix-matching public hostname. In particular,
    /// never inline a suggested path, port, userinfo, IP literal or local name.
    private func website(_ text: String, explicit: Bool) -> URL? {
        var host = text.lowercased()
        if let scheme = ["https://", "http://"].first(where: { host.hasPrefix($0) }) {
            host.removeFirst(scheme.count)
        }
        if host.last == "/" { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard let tld = labels.last, labels.count >= 2, tld.count >= 2, tld.allSatisfy(\.isLetter),
              !BrowserAddressInput.prefersPlainHTTP(host), !["invalid", "test", "example", "onion", "arpa"].contains(String(tld)),
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                  !label.hasPrefix("xn--") && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        let prefix = query.lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard host.hasPrefix(prefix) || bare.hasPrefix(prefix) else { return nil }
        // Untyped responses can include filenames and other dotted words.
        if !explicit {
            guard ["com", "net", "org", "edu", "gov", "io", "ai", "dev", "app", "co"].contains(String(tld)),
                  !prefix.hasSuffix(".") || host == prefix + tld || bare == prefix + tld else { return nil }
        }
        return URL(string: "https://\(host)")
    }
}

nonisolated enum BrowserAddressInput {
    /// A typed address; a missing scheme means http for bare hosts and
    /// local names, https otherwise. Pass a search template for interactive
    /// input and omit it for saved addresses.
    static func url(from text: String, searchTemplate: String? = nil) -> URL? {
        resolve(text, searchTemplate: searchTemplate)?.url
    }

    /// The row, Return and Paste and Go must agree on the destination.
    static func resolve(_ text: String, searchTemplate: String?) -> (url: URL, search: BrowserSearch?)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), url.host()?.isEmpty == false {
            return (url, nil)
        }
        if looksLikeAddress(trimmed) {
            let scheme = prefersPlainHTTP(trimmed) ? "http" : "https"
            if let url = URL(string: "\(scheme)://\(trimmed)"), url.host()?.isEmpty == false { return (url, nil) }
        }
        // Reject unsupported schemes, but allow URLs embedded in a prompt.
        guard !trimmed.prefix(while: { !$0.isWhitespace }).contains("://"), let searchTemplate else { return nil }
        let search = BrowserSearch(trimmed, defaultTemplate: searchTemplate)
        guard let url = search.url else { return nil }
        return (url, search)
    }

    static let defaultSearchTemplate = BrowserSearchProvider.google.rawValue

    /// No spaces, and a dot, a port, an IP literal or a known local name.
    private static func looksLikeAddress(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace) else { return false }
        let host = hostPart(of: text)
        guard !host.isEmpty else { return false }
        if host.lowercased() == "localhost" || host.hasPrefix("[") { return true }
        let afterHost = text.dropFirst(host.count)
        if afterHost.hasPrefix(":") {
            // host:port, the port all digits.
            let port = afterHost.dropFirst().prefix { !"/?#".contains($0) }
            return !port.isEmpty && port.allSatisfy { $0.isASCII && $0.isNumber }
        }
        return host.contains(".") && !host.hasSuffix(".") && !host.hasPrefix(".")
    }

    /// Plain http for loopback, IP literals, single labels and local suffixes,
    /// where dev servers and appliances rarely have certificates.
    static func prefersPlainHTTP(_ text: String) -> Bool {
        let host = hostPart(of: text).lowercased()
        if host == "localhost" || host.hasPrefix("[") || !host.contains(".") { return true }
        if host.split(separator: ".").allSatisfy({ Int($0) != nil }) { return true }
        return [".local", ".lan", ".internal", ".home.arpa", ".localhost"].contains { host.hasSuffix($0) }
    }

    private static func hostPart(of text: String) -> String {
        let beforePath = String(text.prefix { !"/?#".contains($0) })
        if beforePath.hasPrefix("[") {
            return beforePath.split(separator: "]", maxSplits: 1).first.map { $0 + "]" } ?? beforePath
        }
        return beforePath.split(separator: ":", maxSplits: 1).first.map(String.init) ?? beforePath
    }

    /// Canonical `scheme://host[:port]` origin key for HTTP(S) pages.
    static func originKey(for url: URL?) -> String? {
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

    /// Only the literal address a loopback forward binds, never a name.
    static func isIPv4Loopback(_ host: String) -> Bool {
        var address = in_addr()
        guard inet_pton(AF_INET, host, &address) == 1 else { return false }
        return address.s_addr == INADDR_LOOPBACK.bigEndian
    }
}

nonisolated struct BrowserSuggestion: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let url: URL
}

/// Keep the highlighted destination stable as online suggestions arrive.
nonisolated struct BrowserSuggestionSelection {
    private var rows: [BrowserSuggestion] = []
    private(set) var selected: BrowserSuggestion?

    mutating func update(_ rows: [BrowserSuggestion]) {
        self.rows = rows
        if let selected, !rows.contains(selected) { self.selected = nil }
    }

    mutating func clearSelection() { selected = nil }

    mutating func move(down: Bool) {
        guard !rows.isEmpty else { return }
        if let selected, let i = rows.firstIndex(of: selected) {
            let next = i + (down ? 1 : -1)
            self.selected = rows.indices.contains(next) ? rows[next] : nil
        } else if down {
            // Return already submits the typed text.
            selected = rows.first { $0.id != "typed" } ?? rows.first
        } else {
            selected = rows.last
        }
    }
}

/// Track the typed prefix separately from the selected suffix in UITextField.
/// A delayed response cannot replace a subsequent edit or restore a deletion.
nonisolated struct BrowserInlineCompletion {
    private var pending: String?
    private var completedSite: (text: String, url: URL)?

    mutating func edited(from previous: String, to text: String) {
        completedSite = nil
        pending = text.count == previous.count + 1 && text.hasPrefix(previous) ? text : nil
    }

    mutating func offer(_ text: String, for prefix: String, site: URL?) -> Bool {
        guard pending == prefix, text.hasPrefix(prefix), text != prefix else { return false }
        pending = nil
        completedSite = site.map { (text, $0) }
        return true
    }

    func destination(for text: String?) -> URL? {
        guard let completedSite, text == completedSite.text else { return nil }
        return completedSite.url
    }
}

/// A draft belongs to the editor, even when empty. Navigation can change the
/// page underneath it, but only ending the edit reveals the new address.
nonisolated struct BrowserAddressBar {
    private(set) var draft: String?
    private(set) var needsFocus = false

    var isEditing: Bool { draft != nil }

    func text(for url: URL?) -> String {
        if let draft { return draft }
        guard let url, let host = url.host(), !host.isEmpty else { return url?.absoluteString ?? "" }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The reading view needs only the host. Keep subdomains intact.
    static func compactHost(_ url: URL?) -> String {
        guard let host = url?.host() else { return "" }
        return host.lowercased().hasPrefix("www.") && host.count > 4 ? String(host.dropFirst(4)) : host
    }

    /// A root page can be recorded with or without a trailing slash.
    /// Preserve distinct pages, including searches served at the root path.
    static func isRootPage(_ page: URL, of site: URL) -> Bool {
        guard page.path.isEmpty || page.path == "/", page.query() == nil, page.fragment() == nil,
              page.user() == nil, let origin = BrowserAddressInput.originKey(for: site) else { return false }
        return BrowserAddressInput.originKey(for: page) == origin
    }

    /// Match a www host even when typing just the site name. Keep the true
    /// origin alongside the shorter display text for submission.
    static func siteCompletion(for prefix: String, site: URL) -> String? {
        guard let host = site.host(), prefix.count >= 2 else { return nil }
        let lower = prefix.lowercased()
        let name = host.lowercased().hasPrefix(lower) ? host : compactHost(site)
        guard name.lowercased().hasPrefix(lower), name.count > prefix.count else { return nil }
        return prefix + name.dropFirst(prefix.count)
    }

    /// Complete only the host and port, never a path, token or credentials.
    static func completion(for prefix: String, candidates: [URL]) -> (text: String, site: URL)? {
        let label = prefix.lowercased().hasPrefix("www.") ? prefix.dropFirst(4) : prefix[...]
        guard !label.isEmpty, label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        for url in candidates {
            guard url.user() == nil, let name = siteCompletion(for: prefix, site: url),
                  let origin = BrowserAddressInput.originKey(for: url), let site = URL(string: origin) else { continue }
            let address = name + (url.port.map { ":\($0)" } ?? "")
            guard let resolved = BrowserAddressInput.url(from: address), resolved.scheme == site.scheme else { continue }
            return (address, site)
        }
        return nil
    }

    mutating func requestFocus() {
        needsFocus = true
    }

    mutating func beginEditing(_ url: URL?) {
        needsFocus = false
        if draft == nil { draft = url?.absoluteString ?? "" }
    }

    mutating func update(_ text: String) {
        guard isEditing else { return }
        draft = text
    }

    mutating func endEditing(interrupted: Bool = false) {
        needsFocus = interrupted && isEditing
        if !needsFocus { draft = nil }
    }
}

nonisolated enum BrowserAppearanceMode: String, CaseIterable, Sendable {
    case theme, system, light, dark

    var displayName: String {
        switch self {
        case .theme: String(localized: "Theme", comment: "Browser appearance")
        case .system: String(localized: "System", comment: "Browser appearance")
        case .light: String(localized: "Light", comment: "Browser appearance")
        case .dark: String(localized: "Dark", comment: "Browser appearance")
        }
    }

    func isDark(themeIsDark: Bool?, systemIsDark: Bool) -> Bool {
        switch self {
        case .theme: themeIsDark ?? systemIsDark
        case .system: systemIsDark
        case .light: false
        case .dark: true
        }
    }
}

/// Keep a readable address as a split shrinks. A floating pane can be
/// just 220 points wide. The phone keeps its existing bottom controls.
nonisolated enum BrowserBarLayout {
    case minimal, compact, regular, wide

    init(width: CGFloat, atBottom: Bool) {
        if atBottom {
            self = width < 560 ? .compact : .regular
        } else {
            switch width {
            case ..<360: self = .minimal
            case ..<560: self = .compact
            case ..<680: self = .regular
            default: self = .wide
            }
        }
    }

    var showsForwardAndShield: Bool { self == .regular || self == .wide }
    var showsRouteAndReload: Bool { self != .minimal }
    var showsRouteLabel: Bool { self == .wide }
}

/// Measure from the last direction change in page coordinates. Including
/// the moving top inset in the distance would count collapse as a reversal.
nonisolated struct BrowserBarScroll {
    private var anchor: CGFloat = 0
    private var lastWheelEvent: TimeInterval?
    private var ignoringCurrentGesture = false

    mutating func reset(at y: CGFloat) {
        anchor = y
        lastWheelEvent = nil
        ignoringCurrentGesture = false
    }

    mutating func ignoreCurrentGesture() {
        // Keep the wheel timestamp so momentum ticks belong to the same gesture.
        ignoringCurrentGesture = true
    }

    // Wheel ticks don't always produce drag callbacks. Accumulate small
    // deltas within a gesture, without counting a later scripted scroll.
    mutating func noteWheel(at y: CGFloat, time: TimeInterval) {
        if !hasRecentWheelInput(at: time) { reset(at: y) }
        lastWheelEvent = time
    }

    func hasRecentWheelInput(at time: TimeInterval) -> Bool {
        guard let lastWheelEvent else { return false }
        return time - lastWheelEvent < 0.5
    }

    mutating func collapsed(afterScrollingTo y: CGFloat, top: CGFloat, wasCollapsed: Bool) -> Bool {
        guard !ignoringCurrentGesture else { return wasCollapsed }
        if wasCollapsed {
            anchor = max(anchor, y)
            guard anchor - y >= 14 else { return true }
        } else {
            anchor = max(top, min(anchor, y))
            guard y - anchor >= 36 else { return false }
        }
        anchor = y
        return !wasCollapsed
    }
}
