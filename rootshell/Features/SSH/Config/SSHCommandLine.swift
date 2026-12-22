import Foundation

/// Shared by the local SSH client and Quick Connect. Reading an unfinished
/// command in a text field must not start a session or access the Keychain.
nonisolated enum SSHCommandLine {
    struct Token {
        let text: String
        let range: Range<String.Index>
    }

    /// Tokenize command string, respecting quotes and preserving source ranges.
    static func tokenize(_ command: String) -> (tokens: [Token], unterminatedQuote: Bool) {
        var tokens: [Token] = []
        var current = ""
        var inQuote: Character?
        var tokenStart: String.Index?

        var index = command.startIndex
        while index < command.endIndex {
            let char = command[index]
            if let quote = inQuote {
                if char == quote {
                    inQuote = nil
                } else {
                    current.append(char)
                }
            } else if char == "\"" || char == "'" {
                if tokenStart == nil {
                    tokenStart = index
                }
                inQuote = char
            } else if char.isWhitespace {
                if let start = tokenStart {
                    tokens.append(Token(text: current, range: start..<index))
                    current = ""
                    tokenStart = nil
                }
            } else {
                if tokenStart == nil {
                    tokenStart = index
                }
                current.append(char)
            }

            index = command.index(after: index)
        }

        if let tokenStart {
            tokens.append(Token(text: current, range: tokenStart..<command.endIndex))
        }

        return (tokens, inQuote != nil)
    }

    /// Parse an -o option in key=value form.
    static func parseOption(_ option: String) -> (String, String)? {
        if let eqIndex = option.firstIndex(of: "=") {
            let key = String(option[..<eqIndex])
            let value = String(option[option.index(after: eqIndex)...])
            return (key, value)
        }
        return nil
    }

    /// Split [user@]host[:port]. A bracketed host's port is returned as written,
    /// so check it with `validPort` before connecting.
    static func parseDestination(_ dest: String) -> (username: String?, host: String?, port: Int?) {
        var remaining = dest
        var username: String?
        var port: Int?

        // Extract user@ prefix (split on LAST @ so usernames containing @ — e.g.
        // Active-Directory-style user@domain — survive host separation)
        if let atIndex = remaining.lastIndex(of: "@") {
            username = String(remaining[..<atIndex])
            remaining = String(remaining[remaining.index(after: atIndex)...])
        }

        // Extract :port suffix (but be careful with IPv6 [host]:port)
        if remaining.hasPrefix("[") {
            // IPv6 format: [host]:port
            if let closeIndex = remaining.firstIndex(of: "]") {
                let afterClose = remaining.index(after: closeIndex)
                if afterClose < remaining.endIndex && remaining[afterClose] == ":" {
                    let portStr = String(remaining[remaining.index(after: afterClose)...])
                    port = Int(portStr)
                    remaining = String(remaining[remaining.index(after: remaining.startIndex)..<closeIndex])
                } else {
                    remaining = String(remaining[remaining.index(after: remaining.startIndex)..<closeIndex])
                }
            }
        } else if let colonIndex = remaining.lastIndex(of: ":") {
            // Regular host:port - but only if what follows looks like a port number
            let portStr = String(remaining[remaining.index(after: colonIndex)...])
            if let p = Int(portStr), p > 0, p <= 65535 {
                port = p
                remaining = String(remaining[..<colonIndex])
            }
        }

        return (username, remaining.isEmpty ? nil : remaining, port)
    }

    /// The port to connect to, 22 when none was given, or nil when out of range.
    static func validPort(_ port: Int?) -> Int? {
        let port = port ?? 22
        return (1...65535).contains(port) ? port : nil
    }

    /// OpenSSH's short flags, from its getopt string.
    static let switchFlags: Set<Character> = Set("46AaCfGgKkMNnqsTtVvXxYy")
    static let valueFlags: Set<Character> = Set("BbcDEeFIiJLlmOoPpQRSWw")

    /// Splits a getopt bundle (-At, -p2222, -Ap 2222, -oKey=value) into its
    /// switches and at most one value flag with its attached value, if any.
    /// nil when a character before the value is not an OpenSSH flag.
    static func shortOptions(_ token: String)
        -> (switches: [Character], option: (flag: Character, value: String?)?)? {
        guard token.count > 1, token.hasPrefix("-"), !token.hasPrefix("--") else { return nil }
        var switches: [Character] = []
        var rest = token.dropFirst()
        while let flag = rest.popFirst() {
            if valueFlags.contains(flag) {
                return (switches, (flag, rest.isEmpty ? nil : String(rest)))
            }
            guard switchFlags.contains(flag) else { return nil }
            switches.append(flag)
        }
        return (switches, nil)
    }

    /// Splits bundles and attached values (-nTp2222, -oBatchMode=yes) into
    /// one token per flag and value, and strips -n. Only before the
    /// destination: remote arguments stay verbatim.
    static func splitOptions(_ argv: [String]) -> (tokens: [String], nullStdin: Bool) {
        var nullStdin = false
        var tokens = Array(argv.prefix(1))
        var remaining = argv.dropFirst()
        while let option = remaining.first, option.hasPrefix("-") {
            remaining = remaining.dropFirst()
            if option == "--" {
                tokens.append(option)
                break
            }
            // Long and unknown options pass whole, for the caller to reject.
            guard let bundle = shortOptions(option) else {
                tokens.append(option)
                continue
            }
            for flag in bundle.switches {
                if flag == "n" { nullStdin = true }
                else { tokens.append("-" + String(flag)) }
            }
            if let (flag, value) = bundle.option {
                tokens.append("-" + String(flag))
                if let value = value ?? remaining.popFirst() {
                    tokens.append(value)
                }
            }
        }
        tokens.append(contentsOf: remaining)
        return (tokens, nullStdin)
    }
}

/// Only import options the connection form can display and edit. In particular,
/// a pasted remote command must never become a profile's startup command.
nonisolated struct QuickConnectSSHCommand {
    let destination: ProxyJumpSpec
    let hops: [ProxyJumpSpec]
    let identityFile: String?
    let forwardAgent: Bool
    let forwards: [PortForwardConfig.PortForward]

    struct ParseError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    /// nil leaves addresses, URLs and rootshell's "via" and "!alias" syntax
    /// with the existing Quick Connect parser.
    static func parse(_ input: String) throws -> Self? {
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard command.prefix(3).lowercased() == "ssh",
              command.dropFirst(3).first?.isWhitespace == true else { return nil }
        let (tokens, unterminatedQuote) = SSHCommandLine.tokenize(command)
        guard !unterminatedQuote, !command.contains(where: \.isNewline) else {
            throw ParseError(String(localized: "Enter a single SSH command with matching quotes."))
        }
        if tokens.count == 2, tokens[1].text.hasPrefix("!") { return nil }
        if (3...4).contains(tokens.count), !tokens[1].text.hasPrefix("-"),
           tokens[2].text.lowercased() == "via" { return nil }
        let split = SSHCommandLine.splitOptions(tokens.map(\.text))
        guard !split.nullStdin else {
            throw ParseError(String(localized: "Quick Connect doesn’t support \("-n")."))
        }
        var args = split.tokens.dropFirst()
        // Like OpenSSH, the first value given for an option wins, and options
        // override the user and port written in the destination.
        var user: String?
        var port: Int?
        var identity: String?
        var hops: [ProxyJumpSpec]?
        var agent = false
        var forwards: [PortForwardConfig.PortForward] = []
        while let flag = args.first, flag.hasPrefix("-") {
            args.removeFirst()
            if flag == "--" { break }
            if flag == "-A" {
                agent = true
                continue
            }
            guard ["-p", "-l", "-i", "-J", "-o", "-L", "-R", "-D"].contains(flag) else {
                throw ParseError(String(localized: "Quick Connect doesn’t support \(flag)."))
            }
            guard var value = args.popFirst(), !value.isEmpty, !value.hasPrefix("-") else {
                throw ParseError(String(localized: "Enter a value after \(flag)."))
            }
            var option = flag
            if flag == "-o" {
                guard let (key, setting) = SSHCommandLine.parseOption(value), !setting.isEmpty else {
                    throw ParseError(String(localized: "Use -o Name=value."))
                }
                option = key.lowercased()
                value = setting
            }
            switch option {
            case "-p", "port":
                guard let number = Int(value), (1...65535).contains(number) else {
                    throw ParseError(String(localized: "Enter a port between 1 and 65535."))
                }
                port = port ?? number
            case "-l", "user":
                user = user ?? value
            case "-i", "identityfile":
                // OpenSSH offers every identity. The form holds one key.
                guard identity == nil || identity == value else {
                    throw ParseError(String(localized: "Quick Connect imports one identity file. Remove the others."))
                }
                identity = value
            case "-J", "proxyjump":
                if hops != nil {
                    guard flag == "-o" else {
                        throw ParseError(String(localized: "Use one -J and separate jump hosts with commas."))
                    }
                } else if value.lowercased() == "none" {
                    hops = []
                } else if let chain = ProxyJumpSpec.parseList(value) {
                    hops = chain
                } else {
                    throw ParseError(String(localized: "Check the jump host address and port."))
                }
            case "-L", "-R", "-D":
                let direction: PortForwardConfig.PortForward.Direction = flag == "-L" ? .local : flag == "-R" ? .remote : .dynamic
                guard let forward = PortForwardConfig.PortForward.parse(value, direction: direction) else {
                    throw ParseError(String(localized: "Check the port forward after \(flag)."))
                }
                forwards.append(forward)
            default:
                throw ParseError(String(localized: "Quick Connect doesn’t support the SSH option \(option)."))
            }
        }
        guard let target = args.popFirst(), !target.hasPrefix("-"), var destination = ProxyJumpSpec.parseHop(target) else {
            throw ParseError(String(localized: "Enter an SSH destination such as user@host."))
        }
        guard args.isEmpty else {
            throw ParseError(String(localized: "Remove the remote command or add it under Terminal Options."))
        }
        destination.username = user ?? destination.username
        destination.port = port ?? destination.port
        return Self(destination: destination, hops: hops ?? [], identityFile: identity, forwardAgent: agent, forwards: forwards)
    }
}
