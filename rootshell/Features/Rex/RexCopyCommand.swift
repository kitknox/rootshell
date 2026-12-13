//
//  RexCopyCommand.swift
//  rootshell
//
//  `rex cp` for rootshell's own shell: copies files and directories
//  between this device and a connected Rex server, with the syntax of the
//  server's command-line tool. A path on the server starts with a colon,
//  or with a server's name and a colon.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct RexCopyCommand: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        /// Local sources to a path on the server.
        case upload(sources: [LocalSource], remote: String)
        /// Server sources to a local path. The server reads its own patterns.
        case download(sources: [String], local: LocalSource)
    }

    /// A local path; with wildcards typed unquoted, also the pattern to
    /// expand, where quoted or escaped metacharacters are escaped.
    struct LocalSource: Equatable, Sendable {
        let path: String
        var pattern: String?
        /// A leading `~` typed unquoted, which means the home folder.
        var expandsTilde = false
    }

    var server: String?
    var recursive = false
    var progress = false
    var session: String?
    var direction: Direction

    enum Parsed: Equatable, Sendable {
        case copy(RexCopyCommand)
        case help
        case error(String)
    }

    static let helpText = """
    Copy files and directories between this device and a rootplex or Rex server.

    A path on the server starts with a colon, and the server is the one -S
    names, or the only one rootshell is connected to:

      rex cp report.pdf :docs/
      rex -S rootplex@build cp ':out/*.tar.gz' .

    A server's name can stand before the colon instead:

      rex cp -r ./site web:/var/www/

    Exactly one side is on the server. A path there is relative to the home
    directory unless it is absolute. Quote a pattern meant for the server.
    A directory needs -r. The destination follows cp's rules, and nothing
    appears there until the whole copy has arrived.

    Usage:
      rex [-S SERVER] cp [-r] [--progress] [-s SESSION] SOURCE... DEST

    """

    static func parse(_ command: String) -> Parsed {
        parse(words: tokenize(command))
    }

    /// Arguments a shell already split, quoted and expanded: every character
    /// is literal. The first is `rex`.
    static func parse(arguments: [String]) -> Parsed {
        parse(words: arguments.map { argument in
            var word = Word()
            argument.forEach { word.appendLiteral($0) }
            return word
        })
    }

    private static func parse(words: [Word]) -> Parsed {
        var words = words
        guard words.first?.text.lowercased() == "rex" else { return .error("not a rex command") }
        words.removeFirst()
        var server: String?
        // Options before the subcommand.
        while let word = words.first?.text, word.hasPrefix("-") {
            words.removeFirst()
            switch word {
            case "-h", "--help": return .help
            case "-S", "--server":
                guard !words.isEmpty else { return .error("\(word) needs a server") }
                server = words.removeFirst().text
            case _ where word.hasPrefix("--server="):
                server = String(word.dropFirst("--server=".count))
            default:
                return .error("unknown option \(word)")
            }
        }
        guard let subcommand = words.first?.text else { return .help }
        words.removeFirst()
        guard subcommand == "cp" else {
            return .error("rootshell's shell runs only `rex cp`; \(subcommand) is not available here")
        }

        var recursive = false
        var progress = false
        var session: String?
        var paths: [Word] = []
        var optionsEnded = false
        while !words.isEmpty {
            let entry = words.removeFirst()
            let word = entry.text
            if optionsEnded || !word.hasPrefix("-") || word == "-" {
                paths.append(entry)
                continue
            }
            switch word {
            case "--": optionsEnded = true
            case "-r", "-R", "--recursive": recursive = true
            case "--progress": progress = true
            case "-h", "--help": return .help
            case "-s", "--session":
                guard !words.isEmpty else { return .error("\(word) needs a session") }
                session = words.removeFirst().text
            case "-S", "--server":
                guard !words.isEmpty else { return .error("\(word) needs a server") }
                server = words.removeFirst().text
            case _ where word.hasPrefix("-S"):
                server = String(word.dropFirst(2))
            default:
                // Bundled short flags, such as -rR.
                guard word.dropFirst().allSatisfy({ "rR".contains($0) }) else { return .error("unknown option \(word)") }
                recursive = true
            }
        }
        guard paths.count >= 2, let destinationWord = paths.last else {
            return .error("needs a source and a destination")
        }
        let sources = Array(paths.dropLast())
        let remoteSources = sources.map { remotePart($0.text) }
        let destination = destinationWord.text
        let remoteDestination = remotePart(destination)

        var named = Set<String>()
        func noteServer(_ part: (server: String?, path: String)?) {
            if let name = part?.server, !name.isEmpty { named.insert(name) }
        }
        let direction: Direction
        if let remote = remoteDestination {
            guard remoteSources.allSatisfy({ $0 == nil }) else { return .error("exactly one side must be on the server") }
            noteServer(remote)
            direction = .upload(
                sources: sources.map(\.localSource),
                remote: remote.path
            )
        } else {
            guard remoteSources.allSatisfy({ $0 != nil }) else {
                return .error(remoteSources.contains { $0 != nil }
                    ? "every source must be on the server when one is"
                    : "one side must be on the server: start its path with a colon")
            }
            remoteSources.forEach(noteServer)
            direction = .download(sources: remoteSources.compactMap { $0?.path }, local: destinationWord.localSource)
        }
        guard named.count <= 1 else { return .error("the paths name more than one server") }
        if let name = named.first {
            if let server, server != name { return .error("-S \(server) and \(name) name different servers") }
            server = name
        }
        return .copy(RexCopyCommand(server: server, recursive: recursive, progress: progress, session: session, direction: direction))
    }

    /// `:path`, or `name:path` where the name holds no slash.
    static func remotePart(_ word: String) -> (server: String?, path: String)? {
        guard let colon = word.firstIndex(of: ":") else { return nil }
        let prefix = word[..<colon]
        guard !prefix.contains("/") else { return nil }
        return (prefix.isEmpty ? nil : String(prefix), String(word[word.index(after: colon)...]))
    }

    struct Word: Equatable, Sendable {
        var text = ""
        /// The text for glob(3): quoted or escaped metacharacters escaped.
        var pattern = ""
        /// A `*`, `?` or `[` outside quotes and not escaped.
        var hasGlob = false
        /// Starts with a `~` outside quotes and not escaped.
        var expandsTilde = false

        mutating func appendLiteral(_ char: Character) {
            text.append(char)
            if "*?[]\\~".contains(char) { pattern.append("\\") }
            pattern.append(char)
        }

        var localSource: LocalSource {
            LocalSource(path: text, pattern: hasGlob ? pattern : nil, expandsTilde: expandsTilde)
        }
    }

    /// Words with single and double quotes and backslashes, as a shell reads them.
    static func tokenize(_ command: String) -> [Word] {
        var words: [Word] = []
        var current = Word()
        var started = false
        var quote: Character?
        var escaped = false
        for char in command {
            if escaped {
                // Inside double quotes a backslash escapes only these; before
                // anything else it stays.
                if quote == "\"", !"$`\"\\\n".contains(char) { current.appendLiteral("\\") }
                current.appendLiteral(char)
                escaped = false
                started = true
                continue
            }
            if let open = quote {
                if char == open {
                    quote = nil
                } else if char == "\\" && open == "\"" {
                    escaped = true
                } else {
                    current.appendLiteral(char)
                }
                continue
            }
            switch char {
            case "\\":
                escaped = true
            case "'", "\"":
                quote = char
                started = true
            case " ", "\t", "\n":
                if started || !current.text.isEmpty { words.append(current) }
                current = Word()
                started = false
            default:
                if char == "~", current.text.isEmpty, !started { current.expandsTilde = true }
                if "*?[".contains(char) { current.hasGlob = true }
                current.text.append(char)
                current.pattern.append(char)
            }
        }
        if started || !current.text.isEmpty { words.append(current) }
        return words
    }
}
