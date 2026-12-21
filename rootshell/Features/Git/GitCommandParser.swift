#if !targetEnvironment(macCatalyst)

import Foundation

/// Parses `git <subcommand> [args...]` command strings.
enum GitCommandParser {
    enum ColorMode: Sendable {
        case auto    // Resolved by caller based on context
        case always  // Force color output
        case never   // Strip all ANSI codes
    }

    struct GitCommandConfig: Sendable {
        var subcommand: String
        var args: [String]
        var workingDirectory: String
        var noPager: Bool = false
        var colorMode: ColorMode = .auto
        var sshKeyName: String? = nil
        var forcePassword: Bool = false
        var profileName: String? = nil
        /// `--git-dir`, relative to the working directory.
        var gitDir: String? = nil
        /// `-c name=value` settings, applied above every config file.
        var configOverrides: [String] = []
    }

    enum ParseResult {
        case success(GitCommandConfig)
        case help
        case error(String)
    }

    /// Parse a git command string into a config.
    static func parse(command: String, workingDirectory: String) -> ParseResult {
        let tokens = tokenize(command)

        guard tokens.count >= 1 else {
            return .error("usage: git <command> [<args>]")
        }

        // First token should be "git"
        guard tokens[0].lowercased() == "git" else {
            return .error("not a git command")
        }

        return parseTokens(Array(tokens.dropFirst()), workingDirectory: workingDirectory)
    }

    /// Parse from pre-split argv tokens (skipping argv[0] which is "git").
    /// Used by the ios_system bridge to avoid lossy string round-trips.
    static func parseArgs(_ args: [String], workingDirectory: String) -> ParseResult {
        return parseTokens(args, workingDirectory: workingDirectory)
    }

    /// Core parsing logic operating on already-split tokens (after "git").
    private static func parseTokens(_ tokens: [String], workingDirectory: String) -> ParseResult {
        var index = 0
        var config = GitCommandConfig(subcommand: "", args: [], workingDirectory: workingDirectory)
        var forwardedSubcommandOptions: [String] = []

        func value(after option: String) -> String? {
            index + 1 < tokens.count ? tokens[index + 1] : nil
        }

        while index < tokens.count {
            let token = tokens[index]
            guard token.hasPrefix("-"), token != "-" else { break }
            switch token {
            case "--no-pager", "-P":
                config.noPager = true
            case "-p", "--paginate", "--bare", "--no-optional-locks", "--literal-pathspecs",
                 "--no-replace-objects", "--glob-pathspecs", "--noglob-pathspecs", "--icase-pathspecs":
                break
            case "--color", "--color=always":
                config.colorMode = .always
            case "--color=never", "--no-color":
                config.colorMode = .never
            case "--progress", "--no-progress", "-q", "--quiet":
                // The local-shell router may inject progress control directly
                // after `git` so it can preserve the original quoted command.
                // Forward it to the selected subcommand, where semantics live.
                forwardedSubcommandOptions.append(token)
            case "--help", "-h":
                return .help
            case "--version", "-v":
                config.subcommand = "version"
                return .success(config)
            case "-C", "--git-dir", "--work-tree", "--ssh-key", "--profile", "-c", "--namespace", "--exec-path",
                 "--config-env":
                guard let argument = value(after: token) else {
                    return .error("option '\(token)' requires a value")
                }
                index += 1
                switch token {
                case "-C": config.workingDirectory = resolveWorkingDirectory(base: config.workingDirectory, change: argument)
                case "--git-dir": config.gitDir = argument
                case "--work-tree": config.workingDirectory = resolveWorkingDirectory(base: config.workingDirectory, change: argument)
                case "--ssh-key": config.sshKeyName = argument
                case "--profile": config.profileName = argument
                case "-c": config.configOverrides.append(argument)
                default: break
                }
            case "--password":
                config.forcePassword = true
            default:
                if token.hasPrefix("--color=") {
                    config.colorMode = .auto
                } else if token.hasPrefix("--git-dir=") {
                    config.gitDir = String(token.dropFirst("--git-dir=".count))
                } else if token.hasPrefix("--work-tree=") {
                    config.workingDirectory = resolveWorkingDirectory(
                        base: config.workingDirectory, change: String(token.dropFirst("--work-tree=".count)))
                } else if token.hasPrefix("--ssh-key=") {
                    config.sshKeyName = String(token.dropFirst("--ssh-key=".count))
                } else if token.hasPrefix("--profile=") {
                    config.profileName = String(token.dropFirst("--profile=".count))
                } else if token.hasPrefix("--exec-path") || token.hasPrefix("--namespace=") || token.hasPrefix("--config-env=") {
                    break
                } else {
                    return .error("unknown option: \(token)")
                }
            }
            index += 1
        }

        guard index < tokens.count else {
            return .help
        }

        config.subcommand = tokens[index]
        var args = forwardedSubcommandOptions + Array(tokens[(index + 1)...])

        // `git log --color=always` is as good as `git --color=always log`.
        let end = args.firstIndex(of: "--") ?? args.count
        var kept: [String] = []
        for (position, argument) in args.enumerated() {
            guard position < end else {
                kept.append(argument)
                continue
            }
            switch argument {
            case "--color", "--color=always": config.colorMode = .always
            case "--color=never", "--no-color": config.colorMode = .never
            case "--color=auto": config.colorMode = .auto
            default: kept.append(argument)
            }
        }
        args = kept
        config.args = args
        return .success(config)
    }

    /// Global options that consume the following word.
    nonisolated static let valueOptions: Set<String> = [
        "-C", "-c", "--git-dir", "--work-tree", "--ssh-key", "--profile", "--namespace", "--exec-path", "--config-env",
    ]

    /// Position of the subcommand in `tokens` (a full argv starting with
    /// `git`), skipping global options and their values.
    nonisolated static func subcommandIndex(in tokens: [String]) -> Int? {
        var index = 1
        while index < tokens.count {
            let token = tokens[index]
            if valueOptions.contains(token) {
                index += 2
            } else if token.hasPrefix("-"), token.count > 1 {
                index += 1
            } else {
                return index
            }
        }
        return nil
    }

    private static func resolveWorkingDirectory(base: String, change: String) -> String {
        let path = NSString(string: change)
        if path.isAbsolutePath {
            return path.standardizingPath
        }

        let combinedPath = NSString(string: base).appendingPathComponent(change)
        return NSString(string: combinedPath).standardizingPath
    }

    /// Tokenize a command string, respecting quotes.
    /// Quote-aware tokenization shared with local-shell Git classification.
    /// Returned values have shell quotes/escapes removed, matching argv.
    nonisolated static func tokenize(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        for char in command {
            if escaped {
                current.append(char)
                escaped = false
                continue
            }

            if char == "\\" && !inSingleQuote {
                escaped = true
                continue
            }

            if char == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
                continue
            }

            if char == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
                continue
            }

            if char.isWhitespace && !inSingleQuote && !inDoubleQuote {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }

            current.append(char)
        }

        if !current.isEmpty {
            tokens.append(current)
        }

        return tokens
    }
}

#endif
