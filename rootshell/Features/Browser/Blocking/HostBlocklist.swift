//
//  HostBlocklist.swift
//  rootshell
//
//  A set of blocked domains read from hosts files, plain domain lists or the
//  ABP `||domain^` subset. A host is blocked when it or any parent domain is
//  listed. Immutable, so proxy threads read it without locks.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct HostBlocklist: Sendable, Equatable {
    private(set) var domains: Set<String>

    init(domains: Set<String> = []) {
        self.domains = domains
    }

    var count: Int { domains.count }

    /// Every list line format rootshell understands; anything else is skipped.
    static func parse(_ text: String) -> HostBlocklist {
        var domains = Set<String>()
        text.enumerateLines { rawLine, _ in
            if let domain = domain(fromLine: rawLine) { domains.insert(domain) }
        }
        return HostBlocklist(domains: domains)
    }

    static func domain(fromLine rawLine: String) -> String? {
        var line = Substring(rawLine)
        // Cosmetic rules hide elements; read as hosts-file comments they'd
        // block the whole site.
        if line.contains("##") || line.contains("#@#") || line.contains("#?#") || line.contains("#$#") { return nil }
        if let hash = line.firstIndex(of: "#") { line = line[..<hash] }
        line = line.drop(while: \.isWhitespace)
        guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("[") else { return nil }

        // ABP: only plain `||domain^` network rules, no options or paths.
        if line.hasPrefix("||") {
            var rest = line.dropFirst(2)
            guard let caret = rest.firstIndex(of: "^") else { return nil }
            let after = rest[rest.index(after: caret)...].trimmingCharacters(in: .whitespaces)
            guard after.isEmpty || after == "$third-party" || after == "$all" else { return nil }
            rest = rest[..<caret]
            return normalized(String(rest))
        }
        if line.hasPrefix("@@") { return nil }

        let fields = line.split(whereSeparator: \.isWhitespace)
        guard let first = fields.first else { return nil }
        // hosts file: "0.0.0.0 host" or "127.0.0.1 host"; else a bare domain.
        if fields.count >= 2, IPAddressClass.parse(String(first)) != nil {
            return normalized(String(fields[1]))
        }
        return fields.count == 1 ? normalized(String(first)) : nil
    }

    private static let ignoredHosts: Set<String> = ["localhost", "localhost.localdomain", "local", "broadcasthost", "ip6-localhost", "ip6-loopback", "0.0.0.0"]

    private static let allowedScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))

    static func normalized(_ raw: String) -> String? {
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !host.isEmpty, host.contains("."), !ignoredHosts.contains(host),
              IPAddressClass.parse(host) == nil,
              host.unicodeScalars.allSatisfy({ allowedScalars.contains($0) }) else { return nil }
        return host
    }

    /// The listed domain covering `host`, if any.
    func match(_ rawHost: String) -> String? {
        guard !domains.isEmpty else { return nil }
        var host = Substring(rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        while true {
            if domains.contains(String(host)) { return String(host) }
            guard let dot = host.firstIndex(of: ".") else { return nil }
            host = host[host.index(after: dot)...]
            guard host.contains(".") else { return nil }
        }
    }

    func union(_ other: HostBlocklist) -> HostBlocklist {
        HostBlocklist(domains: domains.union(other.domains))
    }

    // MARK: - Cache file

    /// One domain per line, sorted, so a cache reads back fast.
    func write(to url: URL) throws {
        let text = domains.sorted().joined(separator: "\n")
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read(from url: URL) -> HostBlocklist? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return HostBlocklist(domains: Set(text.split(separator: "\n").map(String.init)))
    }
}
