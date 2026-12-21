#if !targetEnvironment(macCatalyst)

import Foundation

/// Option table for one subcommand, parsed the way git's parse-options does:
/// bundled short flags (`-am msg`), attached values (`-n3`, `--format=%h`),
/// unique long prefixes (`--amen`), `--` and `-<n>`.
///
/// Each entry lists its aliases separated by `|`; the last alias is the name
/// reported to the command. A trailing `=` takes a value, `=?` takes one only
/// when attached (`-S<key>`, `--color=always`).
struct GitOptions {
    private enum Kind { case flag, value, optionalValue }

    private var short: [Character: (name: String, kind: Kind)] = [:]
    private var long: [String: (name: String, kind: Kind)] = [:]
    private let numeric: String?

    /// - Parameter numeric: name that receives `-<n>` (as in `log -3`).
    init(_ spec: [String], numeric: String? = nil) {
        self.numeric = numeric
        for var entry in spec {
            var kind = Kind.flag
            if entry.hasSuffix("=?") {
                kind = .optionalValue
                entry.removeLast(2)
            } else if entry.hasSuffix("=") {
                kind = .value
                entry.removeLast()
            }
            let aliases = entry.split(separator: "|").map(String.init)
            guard let name = aliases.last else { continue }
            for alias in aliases {
                if alias.count == 1, let char = alias.first {
                    short[char] = (name, kind)
                } else {
                    long[alias] = (name, kind)
                }
            }
        }
    }

    /// Joins `--name value` into `--name=value` for options whose value is
    /// optional but, unlike most, may follow as a separate word.
    static func attachingValues(_ args: [String], to names: Set<String>) -> [String] {
        var result: [String] = []
        var index = 0
        while index < args.count {
            let argument = args[index]
            if argument == "--" {
                result.append(contentsOf: args[index...])
                break
            }
            if names.contains(argument), index + 1 < args.count, !args[index + 1].hasPrefix("-") {
                result.append("\(argument)=\(args[index + 1])")
                index += 2
            } else {
                result.append(argument)
                index += 1
            }
        }
        return result
    }

    func parse(_ args: [String]) throws -> GitParsedArgs {
        var parsed = GitParsedArgs()
        var index = 0

        func nextValue(for display: String) throws -> String {
            index += 1
            guard index < args.count else {
                throw GitError.usage("option `\(display)' requires a value")
            }
            return args[index]
        }

        while index < args.count {
            let arg = args[index]
            if arg == "--" {
                parsed.hasSeparator = true
                parsed.paths = Array(args[(index + 1)...])
                break
            }
            if arg.hasPrefix("--") {
                let body = arg.dropFirst(2)
                let key: String
                var attached: String?
                if let equals = body.firstIndex(of: "=") {
                    key = String(body[..<equals])
                    attached = String(body[body.index(after: equals)...])
                } else {
                    key = String(body)
                }
                guard let match = try lookupLong(key) else {
                    throw GitError.usage("unknown option `\(key)'")
                }
                switch match.kind {
                case .flag:
                    guard attached == nil else {
                        throw GitError.usage("option `\(key)' takes no value")
                    }
                    parsed.options.append((match.name, nil))
                case .value:
                    parsed.options.append((match.name, try attached ?? nextValue(for: key)))
                case .optionalValue:
                    parsed.options.append((match.name, attached))
                }
            } else if arg.hasPrefix("-"), arg.count > 1 {
                let body = arg.dropFirst()
                if let numeric, body.allSatisfy(\.isNumber) {
                    parsed.options.append((numeric, String(body)))
                    index += 1
                    continue
                }
                var cursor = body.startIndex
                while cursor < body.endIndex {
                    let char = body[cursor]
                    cursor = body.index(after: cursor)
                    guard let match = short[char] else {
                        throw GitError.usage("unknown switch `\(char)'")
                    }
                    let rest = String(body[cursor...])
                    switch match.kind {
                    case .flag:
                        parsed.options.append((match.name, nil))
                        continue
                    case .value:
                        parsed.options.append((match.name, try rest.isEmpty ? nextValue(for: String(char)) : rest))
                    case .optionalValue:
                        parsed.options.append((match.name, rest.isEmpty ? nil : rest))
                    }
                    break
                }
            } else {
                parsed.positional.append(arg)
            }
            index += 1
        }
        return parsed
    }

    private func lookupLong(_ key: String) throws -> (name: String, kind: Kind)? {
        if let exact = long[key] { return exact }
        let candidates = long.filter { $0.key.hasPrefix(key) }
        let names = Set(candidates.values.map(\.name))
        if names.count > 1 {
            let list = candidates.keys.sorted().map { "--\($0)" }.joined(separator: ", ")
            throw GitError.usage("ambiguous option: \(key) (could be \(list))")
        }
        return candidates.first?.value
    }
}

/// Result of `GitOptions.parse`. Options keep their command-line order so
/// commands can apply "last one wins" the way git does.
struct GitParsedArgs {
    var options: [(name: String, value: String?)] = []
    var positional: [String] = []
    /// Arguments after `--`.
    var paths: [String] = []
    var hasSeparator = false

    func has(_ name: String) -> Bool {
        options.contains { $0.name == name }
    }

    /// The last value given for `name`.
    func value(_ name: String) -> String? {
        options.last { $0.name == name }?.value
    }

    func values(_ name: String) -> [String] {
        options.filter { $0.name == name }.compactMap(\.value)
    }

    /// Resolves a `--foo` / `--no-foo` pair by command-line order.
    func toggle(_ name: String, off: String, default defaultValue: Bool) -> Bool {
        guard let last = options.last(where: { $0.name == name || $0.name == off }) else {
            return defaultValue
        }
        return last.name == name
    }

    func int(_ name: String) throws -> Int? {
        guard let raw = value(name) else { return nil }
        guard let number = Int(raw) else {
            throw GitError.usage("option `\(name)' expects a numerical value")
        }
        return number
    }
}

#endif
