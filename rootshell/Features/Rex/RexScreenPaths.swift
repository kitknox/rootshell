//
//  RexScreenPaths.swift
//  rootshell
//
//  Finds what may be file paths in a terminal's visible text, for Quick
//  Look in a Rex pane. Most are checked against the server, so guessing
//  wide costs only a failed request.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexScreenPaths {
    /// In the order they appear: `file:` links, absolute and home paths,
    /// relative paths, and names with an extension. Line and column
    /// suffixes are dropped.
    static func candidates(in text: String, limit: Int = 24) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`()[]{}<>|,;"))
        for raw in text.components(separatedBy: separators) where !raw.isEmpty {
            // Only trailing punctuation goes: a leading dot is part of ./run.sh.
            var token = raw
            while let last = token.last, ".:!?".contains(last) { token.removeLast() }
            while token.hasPrefix(":") { token.removeFirst() }
            if token.lowercased().hasPrefix("file://") {
                guard let path = URL(string: token)?.path, !path.isEmpty else { continue }
                token = path
            } else if token.contains("://") || token.hasPrefix("-") {
                continue
            }
            // file.swift:12:4 names file.swift.
            while let colon = token.lastIndex(of: ":"), colon != token.startIndex,
                  token[token.index(after: colon)...].allSatisfy(\.isNumber) {
                token = String(token[..<colon])
            }
            guard token.count > 1, token.count < 1024, !token.hasSuffix("/") else { continue }
            let name = (token as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension
            let hasExtension = !ext.isEmpty && ext.count <= 8 && ext.contains(where: \.isLetter)
                && ext.allSatisfy { $0.isLetter || $0.isNumber } && name.count > ext.count + 1
            let isPathLike = token.hasPrefix("/") || token.hasPrefix("~/") || token.hasPrefix("./") || token.hasPrefix("../")
            guard isPathLike || hasExtension, seen.insert(token).inserted else { continue }
            result.append(token)
            if result.count == limit { break }
        }
        return result
    }
}
