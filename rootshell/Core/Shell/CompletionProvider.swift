import Foundation
#if !targetEnvironment(macCatalyst)
import ios_system
#endif

/// Result of a tab completion attempt
enum CompletionResult {
    /// Exactly one match — insert it and stay idle
    case singleMatch(text: String, range: Range<Int>)
    /// Multiple matches with a longer common prefix — extend to that prefix
    case extendedToCommonPrefix(text: String, range: Range<Int>, allMatches: [String], displayNames: [String])
    /// Multiple matches with no further common prefix — show them all
    case showAllMatches(allMatches: [String], displayNames: [String], range: Range<Int>)
    /// No matches at all
    case noMatch
}

/// Provides tab completion for commands and file paths
@MainActor
class CompletionProvider {
    // MARK: - Properties

    /// Cached list of available commands
    private lazy var availableCommands: [String] = {
        var commands: [String] = []

        // Get commands from ios_system (iOS/visionOS only)
        #if !targetEnvironment(macCatalyst)
        if let commandList = commandsAsArray() as? [String] {
            commands = commandList.sorted()
        }
        #endif

        // Add any built-in shell commands
        commands.append(contentsOf: [
            "cd", "exit", "clear", "reset", "history", "help", "source", "editrc", "editprompt", "reloadconfig",
            "git", "hx", "imgcat", "imgtext", "mosh", "roam", "tssh",
            "trzsz", "ssh-copy-id", "bssid", "whatismyip", "whatismyip4", "whatismyip6",
            // Shell interpreter builtins
            "sleep", "printf", "test", "read", "true", "false",
            "export", "unset", "local", "return", "break", "continue",
            "shift", "set", "trap", "eval", "type", "let", "pwd"
        ])
        #if !CHINA_BUILD
        commands.append("vpn")
        #endif
        #if canImport(Merry) && !CHINA_BUILD && !targetEnvironment(macCatalyst)
        commands.append("merry")
        #endif

        #if os(iOS) && !targetEnvironment(macCatalyst)
        if NeovimCommand.available && !commands.contains("nvim") {
            commands.append("nvim")
        }
        #endif
        return commands.sorted()
    }()

    // MARK: - Types

    private struct CompletionContext {
        let matchPrefix: String     // Unescaped text for filesystem matching
        let range: Range<Int>       // Buffer range to replace (includes quotes/escapes)
        let replacementPrefix: String // Separator sharing a Character with the first path scalar
        let quoteChar: Character?   // nil, '"', or '\'' if inside a quote
        let type: CompletionType    // .command or .path
        let choices: [String]?
        let unquotedTilde: Bool     // Argument starts with a `~` the shell expands
    }

    private struct CompletionMatch {
        let relativePath: String    // Display path (e.g., "sub/file.txt", "~/Documents")
        let isDirectory: Bool
    }

    private enum CompletionType {
        case command
        case path
    }

    // MARK: - Completion

    /// Attempt completion for the given line and cursor position.
    /// Stateless — all cycling/display logic is managed by the caller.
    func complete(line: String, cursorPosition: Int, workingDirectory: String? = nil) -> CompletionResult {
        let context = parseCompletionContext(line: line, cursorPosition: cursorPosition)

        guard !context.matchPrefix.isEmpty || context.type == .path else { return .noMatch }

        let encoded: [String]
        let displayNames: [String]

        switch context.type {
        case .command:
            let matches = completeCommand(prefix: context.matchPrefix)
            encoded = matches.map { $0 + " " }
            displayNames = matches
        case .path:
            let matches = completePath(context, workingDirectory: workingDirectory)
            encoded = matches.map { context.replacementPrefix + encode($0, context) }
            // Display names: short filenames (last path component), dirs get trailing /
            displayNames = matches.map { match in
                let name = (match.relativePath as NSString).lastPathComponent
                return match.isDirectory ? name + "/" : name
            }
        }

        guard !encoded.isEmpty else { return .noMatch }

        if encoded.count == 1 {
            return .singleMatch(text: encoded[0], range: context.range)
        }

        // Multiple matches — check for a common prefix longer than what's typed
        if let commonPrefix = findCommonPrefix(encoded), commonPrefix.count > context.range.count {
            return .extendedToCommonPrefix(
                text: commonPrefix,
                range: context.range,
                allMatches: encoded,
                displayNames: displayNames
            )
        }

        return .showAllMatches(
            allMatches: encoded,
            displayNames: displayNames,
            range: context.range
        )
    }

    /// Get all possible completions for display (e.g., showing available options)
    /// Returns raw (unescaped) paths for compatibility with SCP completion
    func getMatches(line: String, cursorPosition: Int, workingDirectory: String? = nil) -> [String] {
        let context = parseCompletionContext(line: line, cursorPosition: cursorPosition)

        switch context.type {
        case .command:
            return completeCommand(prefix: context.matchPrefix)
        case .path:
            return completePath(context, workingDirectory: workingDirectory).map(\.relativePath)
        }
    }

    /// Get path completions with shell-escape / quote handling applied, ready to splice into the buffer.
    /// `insertText` is the encoded form (escapes spaces, re-closes open quotes, adds trailing space/slash);
    /// `displayName` is the short filename for UI / ghost text matching; `rawPath` is the unescaped path.
    /// Returns an empty array for command-position contexts.
    func getEncodedPathMatches(
        line: String,
        cursorPosition: Int,
        workingDirectory: String? = nil
    ) -> [(insertText: String, displayName: String, rawPath: String)] {
        let context = parseCompletionContext(line: line, cursorPosition: cursorPosition)
        guard context.type == .path else { return [] }

        let matches = completePath(context, workingDirectory: workingDirectory)
        return matches.map { match in
            let insertText = encode(match, context)
            let shortName = (match.relativePath as NSString).lastPathComponent
            let displayName = match.isDirectory ? shortName + "/" : shortName
            return (insertText: insertText, displayName: displayName, rawPath: match.relativePath)
        }
    }

    // MARK: - Context Parsing

    /// Forward-scan from line start to cursor, tracking quotes and escapes
    private func parseCompletionContext(line: String, cursorPosition: Int) -> CompletionContext {
        let prefix = line.prefix(cursorPosition)
        let scalars = prefix.unicodeScalars
        var rawStart = scalars.startIndex
        var inQuote: Unicode.Scalar?
        var escaped = false
        var matchPrefix = ""
        var isCommand = true

        // Scan and unquote together so the next Tab reads exactly what the
        // encoder inserted, even when a delimiter shares a grapheme with a mark.
        for index in scalars.indices {
            let scalar = scalars[index]
            if escaped {
                escaped = false
                if scalar == "\n" { continue }
                if inQuote == "\"", !CompletionQuoting.doubleQuotedSpecials.contains(scalar) {
                    matchPrefix.append("\\")
                }
            } else if scalar == "\\", inQuote != "'" {
                escaped = true
                continue
            } else if let quote = inQuote {
                if scalar == quote {
                    inQuote = nil
                    continue
                }
            } else if scalar == "'" || scalar == "\"" {
                inQuote = scalar
                continue
            } else if scalar == " " || scalar == "\t" || scalar == "\n" {
                rawStart = scalars.index(after: index)
                matchPrefix.removeAll(keepingCapacity: true)
                isCommand = false
                continue
            }
            matchPrefix.unicodeScalars.append(scalar)
        }

        // The editor replaces whole Characters. If a combining mark follows
        // the separator, include that Character and put its separator back.
        let start = String.Index(rawStart, within: line) ?? prefix.indices.last { $0 < rawStart } ?? prefix.startIndex
        let argStart = prefix.distance(from: prefix.startIndex, to: start)
        let replacementPrefix = String(scalars[start..<rawStart])
        let rawArg = String(scalars[rawStart...])

        // Position 0 is normally command completion, but if the prefix looks like
        // a path (starts with ./, /, or ~), use path completion instead.
        // This enables tab-completing script files like ./test.sh
        let type: CompletionType
        if isCommand && (matchPrefix.hasPrefix("./") || matchPrefix.hasPrefix("/") || matchPrefix.hasPrefix("~")) {
            type = .path
        } else {
            type = isCommand ? .command : .path
        }

        var choices: [String]?
        #if !targetEnvironment(macCatalyst)
        let words = prefix[..<start].split(whereSeparator: \.isWhitespace).map(String.init)
        #endif
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if words.first == "nvim", rawArg.hasPrefix("--"), !words.contains("--"),
           !words.contains("-l"), NeovimCommand.available {
            choices = ["--api-info", "--clean", "--cmd", "--embed", "--headless", "--help",
                       "--listen", "--noplugin", "--remote", "--server", "--startuptime", "--version"]
        }
        #endif
        #if !CHINA_BUILD && !targetEnvironment(macCatalyst)
        if words.first == "tailscale" { choices = tailscaleChoices(after: words.dropFirst()) }
        #endif
        #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
        if words == ["toolchain"] {
            choices = ["available", "doctor", "help", "info", "install", "list", "remove", "search", "servers", "update"]
        } else if words.first == "toolchain", words.count > 1 {
            let verb = words[1]
            let all = WasmTool.allCases
            let tools = ["install", "search"].contains(verb) ? all : all.filter(\.installed)
            let selected = words.dropFirst(2)
            if verb == "install" && selected.isEmpty {
                choices = ["--all", "all"] + tools.map(\.rawValue).sorted()
            } else if selected.contains("--all") || selected.contains("all") {
                choices = []
            } else {
                choices = tools.map(\.rawValue).filter { !selected.contains($0) }.sorted()
            }
        } else if words == ["go"], WasmTool.go.installed {
            choices = ["build", "check", "version"]
        }
        #endif
        return CompletionContext(
            matchPrefix: matchPrefix,
            range: argStart..<cursorPosition,
            replacementPrefix: replacementPrefix,
            quoteChar: inQuote.map { Character($0) },
            type: type,
            choices: choices,
            unquotedTilde: rawArg.hasPrefix("~")
        )
    }

    #if !CHINA_BUILD && !targetEnvironment(macCatalyst)
    private func tailscaleChoices(after words: ArraySlice<String>) -> [String] {
        guard var command = words.first else { return TailscaleCommand.subcommands }
        var rest = words.dropFirst()
        let nested = TailscaleCommand.nested(in: command)
        if !nested.isEmpty {
            guard let next = rest.popFirst() else { return nested }
            command += " " + next
        }
        if rest.last == "--exit-node" { return TailnetController.exitNodeNames }
        let flags = (TailscaleCommand.flags[command] ?? [:]).keys.map { ($0.count == 1 ? "-" : "--") + $0 }.sorted()
        switch command {
        case "ping", "whois", "ip", "nc": return TailnetController.deviceNames + flags
        case "get": return TailscaleCommand.settingNames + flags
        default: return flags
        }
    }
    #endif

    // MARK: - Command Completion

    private func completeCommand(prefix: String) -> [String] {
        #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
        // Packages can be installed and removed after this pane caches ios_system.
        let commands = Set(availableCommands).subtracting(["rs-lsp"]).union(WasmToolRunner.commands).sorted()
        #else
        let commands = availableCommands
        #endif
        return commands.filter { $0.hasPrefix(prefix) }
    }

    // MARK: - Path Completion

    private func completePath(_ context: CompletionContext, workingDirectory: String? = nil) -> [CompletionMatch] {
        let prefix = context.matchPrefix
        guard CompletionQuoting.isInsertable(prefix) else { return [] }
        if let choices = context.choices {
            return choices.filter { $0.hasPrefix(prefix) }.map { CompletionMatch(relativePath: $0, isDirectory: false) }
        }
        let homeDir = ShellTilde.defaultHome
        var expandedPrefix = prefix

        // Expand a leading ~ (home) or ~name (bookmarked location). A quoted or
        // escaped ~ is a literal name relative to the working directory.
        if context.unquotedTilde {
            if !prefix.contains("/") {
                return completeTildeNames(String(prefix.dropFirst()))
            }
            guard let expanded = ShellTilde.expand(prefix, home: homeDir) else { return [] }
            expandedPrefix = expanded
        }

        // Separate directory from filename prefix using last "/"
        let directory: String
        let filePrefix: String
        let userDirPrefix: String  // The directory part as the user typed it

        if let lastSlash = expandedPrefix.lastIndex(of: "/") {
            let dirPart = String(expandedPrefix[...lastSlash])  // includes trailing "/"
            filePrefix = String(expandedPrefix[expandedPrefix.index(after: lastSlash)...])

            // Resolve to absolute path
            if dirPart.hasPrefix("/") {
                directory = dirPart
            } else {
                // Relative path: prepend CWD
                let cwd = workingDirectory ?? FileManager.default.currentDirectoryPath
                directory = (cwd as NSString).appendingPathComponent(dirPart)
            }

            // Reconstruct user's original directory prefix for output
            if let userSlash = prefix.lastIndex(of: "/") {
                userDirPrefix = String(prefix[...userSlash])
            } else {
                userDirPrefix = ""
            }
        } else {
            // No path separator, search current directory
            directory = workingDirectory ?? FileManager.default.currentDirectoryPath
            filePrefix = expandedPrefix
            userDirPrefix = ""
        }

        // List directory contents
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: directory) else {
            return []
        }

        // Filter hidden files: only show entries starting with "." if filePrefix starts with "."
        let showHidden = filePrefix.hasPrefix(".")

        let fm = FileManager.default
        let matches: [CompletionMatch] = contents
            .filter { entry in
                // Hidden file filter
                if entry.hasPrefix(".") && !showHidden { return false }
                // Prefix filter
                if !filePrefix.isEmpty && !entry.hasPrefix(filePrefix) { return false }
                return CompletionQuoting.isInsertable(entry)
            }
            .sorted()
            .map { entry in
                let fullPath = (directory as NSString).appendingPathComponent(entry)
                var isDir: ObjCBool = false
                fm.fileExists(atPath: fullPath, isDirectory: &isDir)
                let relativePath = userDirPrefix + entry
                return CompletionMatch(relativePath: relativePath, isDirectory: isDir.boolValue)
            }

        return matches
    }

    /// `~` and `~partial`: home plus the bookmark names, like bash's user names.
    private func completeTildeNames(_ partial: String) -> [CompletionMatch] {
        var matches = partial.isEmpty ? [CompletionMatch(relativePath: "~", isDirectory: true)] : []
        for name in ShellTilde.bookmarks().keys.sorted() where name.hasPrefix(partial) && CompletionQuoting.isInsertable(name) {
            matches.append(CompletionMatch(relativePath: "~" + name, isDirectory: true))
        }
        return matches
    }

    // MARK: - Encoding Helpers

    /// A leading unquoted `~` stays outside any quote so the shell expands it;
    /// a literal one stays escaped so it doesn't start expanding.
    private func encode(_ match: CompletionMatch, _ context: CompletionContext) -> String {
        if match.relativePath.hasPrefix("~"), context.unquotedTilde || context.quoteChar == nil {
            return (context.unquotedTilde ? "~" : "\\~") + encodeForInsertion(
                rawPath: String(match.relativePath.dropFirst()),
                isDirectory: match.isDirectory,
                quoteChar: context.quoteChar
            )
        }
        return encodeForInsertion(rawPath: match.relativePath, isDirectory: match.isDirectory, quoteChar: context.quoteChar)
    }

    /// Encode a raw path for insertion into the line buffer
    private func encodeForInsertion(rawPath: String, isDirectory: Bool, quoteChar: Character?) -> String {
        if let q = quoteChar {
            let escapedPath: String
            if q == "\"" {
                // Double quotes: $, `, \, " still have special meaning
                escapedPath = CompletionQuoting.escapeInDoubleQuotes(rawPath)
            } else {
                // Single quotes: only ' itself needs handling — end the quote,
                // insert escaped quote, reopen: it's → it'\''s
                escapedPath = CompletionQuoting.escapeInSingleQuotes(rawPath)
            }
            if isDirectory {
                return String(q) + escapedPath + "/"
            } else {
                return String(q) + escapedPath + String(q) + " "
            }
        } else {
            // No quote context — shell-escape the path
            if isDirectory {
                return CompletionQuoting.escapeUnquoted(rawPath) + "/"
            } else {
                return CompletionQuoting.escapeUnquoted(rawPath) + " "
            }
        }
    }

    // MARK: - Utilities

    private func findCommonPrefix(_ strings: [String]) -> String? {
        guard !strings.isEmpty else { return nil }
        guard strings.count > 1 else { return strings[0] }

        var commonPrefix = strings[0]
        for string in strings.dropFirst() {
            while !string.hasPrefix(commonPrefix) {
                commonPrefix = String(commonPrefix.dropLast())
                if commonPrefix.isEmpty {
                    return nil
                }
            }
        }

        return commonPrefix.isEmpty ? nil : commonPrefix
    }

    /// Check if a path is a directory
    func isDirectory(path: String) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return exists && isDir.boolValue
    }

    /// Get available commands for display
    var commands: [String] {
        availableCommands
    }
}
