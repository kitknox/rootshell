#if !targetEnvironment(macCatalyst)

import Foundation

/// Parse result for the rf command.
enum RFParseResult {
    case launch(path: String)
    case help
    case error(String)
}

/// Parses "rf [path] [flags]" command line arguments.
enum RFCommandParser {
    static func parse(command: String, workingDirectory: String) -> RFParseResult {
        let tokens = tokenize(command)

        // Skip the command name itself
        let flags = tokens.dropFirst()

        if flags.isEmpty {
            return .launch(path: workingDirectory)
        }

        for arg in flags {
            if arg.text == "--help" || arg.text == "-h" {
                return .help
            }
        }

        // First non-flag argument is the path
        if let pathToken = flags.first(where: { !$0.text.hasPrefix("-") }) {
            let pathArg = pathToken.text
            var path = pathArg

            // ~ is Documents (the shell's $HOME); ~name is a bookmarked location.
            // A quoted or escaped leading ~ is a literal name.
            let home = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
            if !pathToken.quotedStart, let expanded = ShellTilde.expand(path, home: home) {
                path = expanded
            }

            // Resolve relative paths
            if !path.hasPrefix("/") {
                path = (workingDirectory as NSString).appendingPathComponent(path)
            }

            path = (path as NSString).standardizingPath

            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
                if isDir.boolValue {
                    return .launch(path: path)
                } else {
                    // Path is a file — open its parent directory
                    let dir = (path as NSString).deletingLastPathComponent
                    return .launch(path: dir)
                }
            } else {
                return .error("no such file or directory: \(pathArg)")
            }
        }

        return .launch(path: workingDirectory)
    }

    private struct Token {
        var text = ""
        /// The first character came from quotes or a backslash escape.
        var quotedStart = false
    }

    /// Simple tokenizer that handles quoted strings and backslash escapes.
    private static func tokenize(_ command: String) -> [Token] {
        var tokens: [Token] = []
        var current = Token()
        var inQuote: Character? = nil
        var escaped = false

        func append(_ char: Character, quoted: Bool) {
            if current.text.isEmpty { current.quotedStart = quoted }
            current.text.append(char)
        }

        for char in command {
            if escaped {
                // In double quotes, backslash escapes only $ ` " and \ (POSIX).
                if inQuote == "\"", !"$`\"\\".contains(char) {
                    append("\\", quoted: true)
                }
                append(char, quoted: true)
                escaped = false
            } else if char == "\\" && inQuote != "'" {
                escaped = true
            } else if let q = inQuote {
                if char == q {
                    inQuote = nil
                } else {
                    append(char, quoted: true)
                }
            } else if char == "\"" || char == "'" {
                inQuote = char
            } else if char == " " {
                if !current.text.isEmpty {
                    tokens.append(current)
                    current = Token()
                }
            } else {
                append(char, quoted: false)
            }
        }
        if !current.text.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}

#endif
