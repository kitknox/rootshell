#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation

/// The names Swift files declare for each other: globals, and members by type.
/// Comments, strings and anything inside a function body are ignored.
nonisolated struct SwiftDeclarations {
    private(set) var globals = Set<String>()
    private(set) var members: [String: Set<String>] = [:]
    /// Superclasses and protocols by type.
    private(set) var parents: [String: Set<String>] = [:]
    private(set) var extended = Set<String>()
    private(set) var types = Set<String>()

    private static let typeKeywords: Set<String> = ["struct", "class", "enum", "actor", "protocol", "extension"]
    private static let valueKeywords: Set<String> = ["func", "var", "let", "typealias", "associatedtype", "macro", "case"]

    mutating func add(_ source: String) {
        let tokens = Self.tokens(source)
        // One entry per open brace. Nil is a body whose contents other files cannot see.
        var scopes = [String?]()
        var i = 0
        func isName(_ index: Int) -> Bool {
            guard tokens.indices.contains(index), let first = tokens[index].unicodeScalars.first else { return false }
            return first == "_" || first.properties.isAlphabetic
        }
        while i < tokens.count {
            let token = tokens[i]
            i += 1
            if token == "}" { _ = scopes.popLast(); continue }
            if token == "{" { scopes.append(nil); continue }
            guard i < 2 || tokens[i - 2] != ".", isName(i), !scopes.contains(where: { $0 == nil }) else { continue }
            if Self.typeKeywords.contains(token), !Self.valueKeywords.contains(tokens[i]) {
                var name = tokens[i]
                i += 1
                while i + 1 < tokens.count, tokens[i] == ".", isName(i + 1) { name = tokens[i + 1]; i += 2 }
                if token == "extension" { extended.insert(name) } else { declare(name, in: scopes.last ?? nil); types.insert(name) }
                var angle = 0
                var inherits = false
                var constrained = false
                while i < tokens.count, tokens[i] != "{", tokens[i] != "}" {
                    switch tokens[i] {
                    case "<": angle += 1
                    case ">": angle -= 1
                    case ":" where angle == 0: inherits = true
                    case "where": constrained = true
                    default: if inherits, !constrained, angle == 0, isName(i) { parents[name, default: []].insert(tokens[i]) }
                    }
                    i += 1
                }
                if i < tokens.count, tokens[i] == "{" { scopes.append(name); i += 1 }
            } else if Self.valueKeywords.contains(token) {
                declare(tokens[i], in: scopes.last ?? nil)
                i += 1
                // case a, b(Int), c = 1
                while token == "case", i < tokens.count {
                    if tokens[i] == "(" {
                        var depth = 0
                        repeat {
                            if tokens[i] == "(" { depth += 1 } else if tokens[i] == ")" { depth -= 1 }
                            i += 1
                        } while depth > 0 && i < tokens.count
                    }
                    if i + 1 < tokens.count, tokens[i] == "=" { i += 2 }
                    guard i < tokens.count, tokens[i] == ",", isName(i + 1) else { break }
                    declare(tokens[i + 1], in: scopes.last ?? nil)
                    i += 2
                }
            }
        }
    }

    private mutating func declare(_ name: String, in type: String?) {
        if let type { members[type, default: []].insert(name) } else { globals.insert(name) }
    }

    /// Whether these files could supply what the diagnostic says is missing from `source`.
    /// `module` holds every file, to follow inheritance.
    func explains(_ diagnostic: Substring, in source: SwiftDeclarations, module: SwiftDeclarations) -> Bool {
        if let match = diagnostic.firstMatch(of: #/cannot find (?:\w+ )*'([^']+)' in scope/#) {
            let name = Self.base(match.1)
            // An unqualified name can also be a member of a type this file extends or declares.
            return globals.contains(name) || source.types.union(source.extended).contains { provides(name, for: $0, module) }
        }
        if let match = diagnostic.firstMatch(of: #/type '([^']+)' has no member '([^']+)'/#) {
            return provides(Self.base(match.2), for: Self.typeName(match.1), module)
        }
        if let match = diagnostic.firstMatch(of: #/type '([^']+)' does not conform to protocol/#) {
            return extended.contains(Self.typeName(match.1))
        }
        return false
    }

    private func provides(_ name: String, for type: String, _ module: SwiftDeclarations) -> Bool {
        var seen = Set<String>()
        var pending = [type]
        // Library types do not list their protocols here, so assume the common ones.
        if !module.types.contains(type) { pending += Self.commonProtocols }
        while let next = pending.popLast() {
            guard seen.insert(next).inserted else { continue }
            if members[next]?.contains(name) == true { return true }
            pending += module.parents[next] ?? []
        }
        return false
    }

    private static let commonProtocols = ["Sequence", "Collection", "BidirectionalCollection", "RandomAccessCollection",
                                          "StringProtocol", "Numeric", "BinaryInteger", "FloatingPoint", "BinaryFloatingPoint",
                                          "Equatable", "Comparable", "Hashable", "Encodable", "Decodable"]

    private static func base(_ name: Substring) -> String { String(name.prefix { $0 != "(" }) }

    /// Item? and Module.Item<Int>.Type are both Item.
    private static func typeName(_ text: Substring) -> String {
        var name = text
        for suffix in [".Type", ".Protocol"] where name.hasSuffix(suffix) { name = name.dropLast(suffix.count) }
        while name.hasSuffix("?") || name.hasSuffix("!") { name = name.dropLast() }
        if name.hasPrefix("[") { return name.contains(" : ") ? "Dictionary" : "Array" }
        for prefix in ["any ", "some "] where name.hasPrefix(prefix) { name = name.dropFirst(prefix.count) }
        return String(name.prefix { $0 != "<" }.split(separator: ".").last ?? name)
    }

    /// Identifiers and punctuation, without comments and string contents.
    private static func tokens(_ source: String) -> [String] {
        let text = Array(source.utf8)
        var result = [String]()
        var i = 0
        func at(_ index: Int) -> UInt8 { index < text.count ? text[index] : 0 }
        func isWord(_ byte: UInt8) -> Bool {
            byte >= 0x80 || byte == 0x5F || (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
        }
        func matches(_ start: Int, _ count: Int, _ byte: UInt8) -> Bool { (0..<count).allSatisfy { at(start + $0) == byte } }
        func startsString() -> Bool {
            at(i) == 0x22 || (at(i) == 0x23 && (at(i + 1) == 0x22 || (at(i + 1) == 0x23 && at(i + 2) == 0x22)))
        }
        func skipComment() -> Bool {
            guard at(i) == 0x2F, at(i + 1) == 0x2F || at(i + 1) == 0x2A else { return false }
            if at(i + 1) == 0x2F {
                while i < text.count, text[i] != 0x0A { i += 1 }
                return true
            }
            var depth = 0
            repeat {
                if at(i) == 0x2F, at(i + 1) == 0x2A { depth += 1; i += 2 }
                else if at(i) == 0x2A, at(i + 1) == 0x2F { depth -= 1; i += 2 }
                else { i += 1 }
            } while depth > 0 && i < text.count
            return true
        }
        /// Skips a string and anything interpolated into it. Strings nest through interpolation, so
        /// the open ones are listed here: recursing would let a source file overflow the stack.
        func skipString() {
            // Parens counts those open in the string's interpolation, and is 0 in its text.
            var strings = [(quotes: Int, hashes: Int, parens: Int)]()
            func open() {
                var hashes = 0
                while at(i) == 0x23 { hashes += 1; i += 1 }
                let quotes = at(i + 1) == 0x22 && at(i + 2) == 0x22 ? 3 : 1
                i += quotes
                strings.append((quotes, hashes, 0))
            }
            open()
            while i < text.count, let (quotes, hashes, parens) = strings.last {
                if parens > 0 {
                    if skipComment() { continue }
                    if startsString() { open(); continue }
                    if text[i] == 0x28 { strings[strings.count - 1].parens += 1 }
                    if text[i] == 0x29 { strings[strings.count - 1].parens -= 1 }
                    i += 1
                } else if text[i] == 0x5C, matches(i + 1, hashes, 0x23) {
                    i += 1 + hashes
                    if at(i) == 0x28 { strings[strings.count - 1].parens = 1 }
                    i += 1
                } else if matches(i, quotes, 0x22), matches(i + quotes, hashes, 0x23) {
                    i += quotes + hashes
                    strings.removeLast()
                } else if quotes == 1, text[i] == 0x0A {
                    strings.removeLast() // Unterminated while typing.
                } else { i += 1 }
            }
        }
        while i < text.count {
            let byte = text[i]
            if skipComment() {
                continue
            } else if startsString() {
                skipString()
                result.append("\"")
            } else if isWord(byte) {
                let start = i
                while i < text.count, isWord(text[i]) { i += 1 }
                result.append(String(decoding: text[start..<i], as: UTF8.self))
            } else {
                // Backticks only quote a name.
                if byte > 0x20, byte != 0x60 { result.append(String(UnicodeScalar(byte))) }
                i += 1
            }
        }
        return result
    }
}
#endif
