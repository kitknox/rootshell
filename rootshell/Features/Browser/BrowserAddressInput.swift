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
    /// local names, https otherwise. With `allowsSearch`, anything that is
    /// not an address becomes a search.
    static func url(from text: String, allowsSearch: Bool, searchTemplate: String = defaultSearchTemplate) -> URL? {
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
        guard allowsSearch,
              let query = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: searchTemplate.replacingOccurrences(of: "%s", with: query))
    }

    static let defaultSearchTemplate = "https://duckduckgo.com/?q=%s"

    /// No spaces, and a dot, a port, an IP literal or a known local name.
    static func looksLikeAddress(_ text: String) -> Bool {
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
