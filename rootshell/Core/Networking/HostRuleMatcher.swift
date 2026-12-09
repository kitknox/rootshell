//
//  HostRuleMatcher.swift
//  rootshell
//
//  Host rule syntax shared by HTTP Capture, VPN routing and the browser's
//  block and allow lists: a name matches itself and its subdomains, `*` and
//  `?` glob, and an IPv4 CIDR matches addresses inside it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct HostRuleMatcher: Sendable {
    let rules: [String]

    /// HTTP Capture's decrypt rules (Swift mirror of vpntunnel/hostmatch.go):
    /// a leading `-` excludes, a `:port` suffix limits the rule to that port.
    func match(host: String, port: Int = 443) -> (decrypt: Bool, rule: String?) {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        for raw in rules {
            var s = raw.lowercased().trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, !s.hasPrefix("#") else { continue }
            let exclude = s.hasPrefix("-")
            if exclude { s.removeFirst() }
            var rulePort = -1
            if s.filter({ $0 == ":" }).count == 1, let i = s.lastIndex(of: ":"), let p = Int(s[s.index(after: i)...]) {
                rulePort = p
                s = String(s[..<i])
            }
            let portOK = rulePort == -1 ? port == 443 : (rulePort == 0 || rulePort == port)
            if portOK && Self.glob(s, host) { return (!exclude, raw) }
        }
        return (false, nil)
    }

    /// Whether `pattern` covers `input` (mirror of vpntunnel/routing.go).
    static func matches(pattern rawPattern: String, host input: String) -> Bool {
        let host = input.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let pattern = rawPattern.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !pattern.isEmpty, !pattern.hasPrefix("#") else { return false }
        let ip = ipv4(host)
        if let (network, length) = cidr(pattern) {
            guard let ip else { return false }
            return length == 0 || (ip ^ network) >> (32 - length) == 0
        }
        guard ip == nil else { return false }
        if pattern.contains("*") || pattern.contains("?") { return glob(pattern, host) }
        return host == pattern || host.hasSuffix("." + pattern)
    }

    static func glob(_ pattern: String, _ s: String) -> Bool {
        let p = Array(pattern), t = Array(s)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "?" || p[pi] == t[ti] {
                pi += 1; ti += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    private static func ipv4(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, s.split(separator: ".").count == 4 else { return nil }
        return parts.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func cidr(_ s: String) -> (UInt32, Int)? {
        let parts = s.split(separator: "/")
        guard parts.count <= 2, let first = parts.first, let ip = ipv4(String(first)) else { return nil }
        let length = parts.count == 2 ? Int(parts[1]) ?? -1 : 32
        return (0...32).contains(length) ? (ip, length) : nil
    }
}
