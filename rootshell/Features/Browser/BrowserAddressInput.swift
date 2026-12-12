//
//  BrowserAddressInput.swift
//  rootshell
//
//  Turns what was typed in the address field into a URL. Pure, so the
//  test target compiles it on its own.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum BrowserAddressInput {
    /// A typed address; a missing scheme means http for bare hosts and
    /// local names, https otherwise. Pass a search template for interactive
    /// input and omit it for saved addresses.
    static func url(from text: String, searchTemplate: String? = nil) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), url.host()?.isEmpty == false {
            return url
        }
        // Another scheme was typed on purpose; it isn't a host to guess at.
        if trimmed.contains("://") { return nil }
        if looksLikeAddress(trimmed) {
            let scheme = prefersPlainHTTP(trimmed) ? "http" : "https"
            if let url = URL(string: "\(scheme)://\(trimmed)"), url.host()?.isEmpty == false { return url }
        }
        guard let searchTemplate,
              let query = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: searchTemplate.replacingOccurrences(of: "%s", with: query))
    }

    static let defaultSearchTemplate = "https://duckduckgo.com/?q=%s"

    /// No spaces, and a dot, a port, an IP literal or a known local name.
    private static func looksLikeAddress(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace) else { return false }
        let host = hostPart(of: text)
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasPrefix("[") { return true }
        let afterHost = text.dropFirst(host.count)
        if afterHost.hasPrefix(":") {
            // host:port, the port all digits.
            let port = afterHost.dropFirst().prefix { $0 != "/" }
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
        let beforePath = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        if beforePath.hasPrefix("[") {
            return beforePath.split(separator: "]", maxSplits: 1).first.map { $0 + "]" } ?? beforePath
        }
        return beforePath.split(separator: ":", maxSplits: 1).first.map(String.init) ?? beforePath
    }

    /// Only the literal address a loopback forward binds, never a name.
    static func isIPv4Loopback(_ host: String) -> Bool {
        var address = in_addr()
        guard inet_pton(AF_INET, host, &address) == 1 else { return false }
        return address.s_addr == INADDR_LOOPBACK.bigEndian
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
