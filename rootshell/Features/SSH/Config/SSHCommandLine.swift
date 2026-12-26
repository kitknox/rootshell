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
            if char == "\\", inQuote != "'" {
                let next = command.index(after: index)
                guard next < command.endIndex else { return (tokens, true) }
                let escaped = command[next]
                if escaped != "\n" {
                    if tokenStart == nil { tokenStart = index }
                    if inQuote == "\"", !"\\\"$`".contains(escaped) { current.append("\\") }
                    current.append(escaped)
                }
                index = next
            } else if let quote = inQuote {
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

    /// ssh_config permits both "Name value" and "Name = value". Only
    /// consume the first separator, as the value itself can contain '='.
    static func parseOption(_ option: String) -> (String, String)? {
        let input = option.trimmingCharacters(in: .whitespaces)
        guard let end = input.firstIndex(where: { $0 == "=" || $0.isWhitespace }),
              end != input.startIndex, !input.contains(where: \.isNewline) else { return nil }
        var value = input[end...].drop(while: \.isWhitespace)
        if value.first == "=" { value = value.dropFirst().drop(while: \.isWhitespace) }
        guard !value.isEmpty else { return nil }
        return (String(input[..<end]), String(value))
    }

    /// Shared URI authority parsing. OpenSSH removes exactly one slash from
    /// an scp URI path, so //tmp/file means /tmp/file and /file is relative.
    static func parseURI(_ uri: String, scheme: String) -> (target: ProxyJumpSpec, path: String)? {
        let prefix = scheme + "://"
        guard uri.lowercased().hasPrefix(prefix) else { return nil }
        let parts = uri.dropFirst(prefix.count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard var authority = parts.first, !authority.isEmpty,
              !authority.contains(where: { $0.isWhitespace || "?#".contains($0) }) else { return nil }
        var username: String?
        if let at = authority.lastIndex(of: "@") {
            let encoded = authority[..<at].prefix(while: { $0 != ";" })
            guard !encoded.isEmpty, !encoded.contains(":"),
                  let decoded = encoded.removingPercentEncoding,
                  !decoded.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\0" }) else { return nil }
            username = decoded
            authority = authority[authority.index(after: at)...]
        }
        guard var target = parseTarget(String(authority)), target.username == nil,
              !target.host.contains(":") || authority.first == "[",
              let path = (parts.count == 2 ? String(parts[1]) : "").removingPercentEncoding,
              !path.contains("\0") else { return nil }
        target.username = username
        return (target, path)
    }

    static func parseTarget(_ input: String) -> ProxyJumpSpec? {
        if input.lowercased().hasPrefix("ssh://") {
            guard let uri = parseURI(input, scheme: "ssh"), uri.path.isEmpty else { return nil }
            return uri.target
        }
        guard !input.hasPrefix("@"), !input.contains("/"), !input.contains(where: \.isWhitespace),
              let target = ProxyJumpSpec.parseHop(input),
              !target.host.contains(where: { "[]\0".contains($0) }) else { return nil }
        if target.host.contains(":") {
            let address = String(target.host.prefix(while: { $0 != "%" }))
            var ip = in6_addr()
            guard inet_pton(AF_INET6, address, &ip) == 1 else { return nil }
        }
        return target
    }

    static func parseDestination(_ dest: String) -> (username: String?, host: String?, port: Int?) {
        if let target = parseTarget(dest) { return (target.username, target.host, target.port) }
        // Retain an out-of-range numeric port for callers using validPort.
        if let colon = dest.lastIndex(of: ":"), let port = Int(dest[dest.index(after: colon)...]),
           validPort(port) == nil,
           let target = parseTarget(String(dest[..<colon])), target.port == nil {
            return (target.username, target.host, port)
        }
        return (nil, nil, nil)
    }

    /// A slash before the first colon disambiguates local names like ./a:b.
    /// Brackets around an IPv6 address may follow a user@ prefix.
    static func scpOperand(_ input: String) throws -> (target: ProxyJumpSpec?, path: String) {
        if input.lowercased().hasPrefix("scp://") {
            guard let uri = parseURI(input, scheme: "scp") else { throw UsageError("Invalid scp URI") }
            return (uri.target, uri.path.isEmpty ? "." : uri.path)
        }
        var bracketed = false
        for index in input.indices {
            switch input[index] {
            case "/": return (nil, input)
            case "[" where index == input.startIndex || input[input.index(before: index)] == "@":
                bracketed = true
            case "]": bracketed = false
            case ":" where !bracketed && index != input.startIndex:
                let address = String(input[..<index])
                guard let target = parseTarget(address), target.port == nil else {
                    throw UsageError("Invalid remote operand: \(input)")
                }
                let path = String(input[input.index(after: index)...])
                return (target, path.isEmpty ? "." : path)
            default: break
            }
        }
        if bracketed && input.contains(":") { throw UsageError("Invalid bracketed host") }
        return (nil, input)
    }

    struct UsageError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// The port to connect to, 22 when none was given, or nil when out of range.
    static func validPort(_ port: Int?) -> Int? {
        let port = port ?? 22
        return (1...65535).contains(port) ? port : nil
    }

    /// OpenSSH's short flags, from its getopt string.
    static let switchFlags: Set<Character> = Set("1246AaCfGgKkMNnqsTtVvXxYyZ")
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
        guard let target = args.popFirst(), !target.hasPrefix("-"), var destination = SSHCommandLine.parseTarget(target) else {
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

/// First-value-wins connection settings used by both ssh and scp.
nonisolated struct SSHConnectionOptions {
    typealias UsageError = SSHCommandLine.UsageError
    var port: Int?
    var user: String?
    var hostname: String?
    var addressFamily: String?
    var identity: String?
    var jump: String?
    var preferredAuth: String?
    var batchMode: Bool?
    var strictHostKeyChecking = false
    var compression: Bool?

    static func boolean(_ value: String, for key: String) throws -> Bool {
        switch value.lowercased() {
        case "yes", "true": return true
        case "no", "false": return false
        default: throw UsageError("Expected yes or no for \(key)")
        }
    }

    mutating func set(_ name: String, _ value: String, directJump: Bool = false) throws {
        guard !value.isEmpty else { throw UsageError("Missing argument for \(name)") }
        switch name.lowercased() {
        case "port":
            guard let n = Int(value), (1...65535).contains(n) else { throw UsageError("Invalid port number") }
            port = port ?? n
        case "user":
            guard !value.contains(where: \.isWhitespace) else { throw UsageError("Invalid user") }
            user = user ?? value
        case "hostname":
            guard let parsed = SSHCommandLine.parseTarget(value), parsed.username == nil, parsed.port == nil else {
                throw UsageError("Invalid HostName")
            }
            hostname = hostname ?? parsed.host
        case "identityfile":
            guard identity == nil || identity == value else { throw UsageError("Only one identity file is supported") }
            identity = value
        case "proxyjump":
            if directJump && jump != nil { throw UsageError("Use one -J and separate jump hosts with commas") }
            guard value.lowercased() == "none" || ProxyJumpSpec.parseList(value) != nil else {
                throw UsageError("Invalid jump host")
            }
            jump = jump ?? value
        case "preferredauthentications" where value.lowercased() == "none":
            preferredAuth = "none"
        case "batchmode":
            let enabled = try Self.boolean(value, for: name)
            batchMode = batchMode ?? enabled
        case "stricthostkeychecking":
            guard value.lowercased() == "yes" else { throw UsageError("Cannot disable strict host key checking") }
            strictHostKeyChecking = true
        case "addressfamily":
            let family = value.lowercased()
            guard ["inet", "inet6", "any"].contains(family) else { throw UsageError("Invalid AddressFamily") }
            addressFamily = addressFamily ?? family
        case "compression":
            let enabled = try Self.boolean(value, for: name)
            compression = compression ?? enabled
        case "forwardx11" where value.lowercased() == "no",
             "controlmaster" where value.lowercased() == "no",
             "controlpath" where value.lowercased() == "none",
             "permitlocalcommand" where value.lowercased() == "no",
             "proxycommand" where value.lowercased() == "none":
            break
        default: throw UsageError("Unsupported SSH option: \(name)")
        }
    }
}

/// Parse without looking up credentials. Informational commands can run
/// before a destination exists and must never start an SSH connection.
nonisolated struct SSHClientOptions {
    typealias UsageError = SSHCommandLine.UsageError
    enum Action: Equatable { case connect, help, version, query(String), dump }
    var action = Action.connect
    var connection = SSHConnectionOptions()
    var host = ""
    var command: String?
    var forwards: [PortForwardConfig.PortForward] = []
    var forwardAgent: Bool?
    var autoApprove = false
    var nullStdin: Bool?
    var tty: String?
    private var logLevel: String?
    var quiet: Bool { ["QUIET", "FATAL", "ERROR"].contains(logLevel ?? "") }
    var verbosity: Int {
        switch logLevel {
        case "VERBOSE", "DEBUG", "DEBUG1": return 1
        case "DEBUG2": return 2
        case "DEBUG3": return 3
        default: return 0
        }
    }
    var noSession = false
    var extensions: Set<String> = []

    static func parse(_ argv: [String], optionsAfterDestination: Bool = true) throws -> Self {
        guard argv.first?.lowercased() == "ssh" else { throw UsageError("Not an ssh command") }
        var result = Self()
        var args = argv.dropFirst()
        if args.isEmpty { result.action = .help }
        var endOptions = false
        while let token = args.popFirst() {
            if !endOptions && token == "--" {
                endOptions = true
            } else if !endOptions && token.hasPrefix("-") && token != "-" {
                switch token {
                case "-h", "-?", "--help": result.action = .help; return result
                case "--version": result.action = .version; return result
                case "--tmux", "--herdr", "--herdr-control", "--zmx", "--path":
                    result.extensions.insert(token)
                case "-AA":
                    result.forwardAgent = true
                    result.autoApprove = true
                default:
                    guard let bundle = SSHCommandLine.shortOptions(token) else {
                        throw UsageError("Unknown option: \(token)")
                    }
                    for flag in bundle.switches {
                        switch flag {
                        case "V": result.action = .version; return result
                        case "G": result.action = .dump
                        case "1": throw UsageError("SSH protocol v.1 is no longer supported")
                        case "2", "x", "k": break
                        case "4", "6", "C", "q", "v": result.applySwitch(flag)
                        case "A", "a":
                            result.forwardAgent = flag == "A"
                            result.autoApprove = false
                        case "N": result.noSession = true
                        case "n": result.nullStdin = true
                        case "T": result.tty = "no"
                        case "t": result.tty = result.tty == "yes" ? "force" : "yes"
                        default: throw UsageError("Unsupported SSH option: -\(flag)")
                        }
                    }
                    if let (flag, attached) = bundle.option {
                        guard let value = attached ?? args.popFirst(), !value.isEmpty else {
                            throw UsageError("Missing argument after -\(flag)")
                        }
                        if flag == "Q" { result.action = .query(value); return result }
                        try result.apply(flag, value)
                    }
                }
            } else if result.host.isEmpty {
                guard let destination = SSHCommandLine.parseTarget(token) else { throw UsageError("Invalid destination") }
                result.host = destination.host
                if result.connection.user == nil { result.connection.user = destination.username }
                if result.connection.port == nil { result.connection.port = destination.port }
                // ssh.c restarts getopt after the destination unless -- was seen.
                // Mosh delegates only its SSH prefix, never its remote arguments.
                if !optionsAfterDestination { endOptions = true }
            } else {
                guard result.command == nil else { throw UsageError("Cannot execute command-line and remote command") }
                result.command = argv[(args.startIndex - 1)...].joined(separator: " ")
                break
            }
        }
        guard result.action == .help || !result.host.isEmpty else { throw UsageError("Missing hostname") }
        if result.noSession && (result.command != nil || !result.extensions.isEmpty) {
            throw UsageError("Cannot combine -N with a remote command or shell wrapper")
        }
        return result
    }

    mutating func applySwitch(_ flag: Character) {
        switch flag {
        case "4", "6": connection.addressFamily = flag == "4" ? "inet" : "inet6"
        case "C": connection.compression = true
        case "q": logLevel = "QUIET"
        case "v": logLevel = "DEBUG\(min(3, verbosity + 1))"
        default: break
        }
    }

    mutating func apply(_ flag: Character, _ value: String, forCopy: Bool = false) throws {
        switch flag {
        case "p": try connection.set("Port", value)
        case "l": try connection.set("User", value)
        case "i": try connection.set("IdentityFile", value)
        case "J": try connection.set("ProxyJump", value, directJump: true)
        case "L", "R", "D":
            let direction: PortForwardConfig.PortForward.Direction = flag == "L" ? .local : flag == "R" ? .remote : .dynamic
            guard let forward = PortForwardConfig.PortForward.parse(value, direction: direction) else {
                throw UsageError("Invalid forward specification: \(value)")
            }
            // The manager indexes listener tasks by port, separately for
            // local and remote listeners. Never replace a live task.
            if forwards.contains(where: { $0.bindPort == forward.bindPort && ($0.direction == .remote) == (direction == .remote) }) {
                throw UsageError("Duplicate forwarding port: \(forward.bindPort)")
            }
            forwards.append(forward)
        case "F" where value == "none" || value == "/dev/null": break
        case "o":
            guard let (key, setting) = SSHCommandLine.parseOption(value) else { throw UsageError("Use -o Name=value") }
            let name = key.lowercased()
            if name == "loglevel" {
                let level = setting.uppercased()
                guard ["QUIET", "FATAL", "ERROR", "INFO", "VERBOSE", "DEBUG", "DEBUG1", "DEBUG2", "DEBUG3"].contains(level)
                else { throw UsageError("Invalid LogLevel") }
                logLevel = logLevel ?? level
                return
            }
            if forCopy {
                if (name == "forwardagent" || name == "requesttty") && setting.lowercased() == "no" { return }
                return try connection.set(key, setting)
            }
            switch name {
            case "forwardagent":
                let enabled = try SSHConnectionOptions.boolean(setting, for: key)
                forwardAgent = forwardAgent ?? enabled
            case "stdinnull":
                let enabled = try SSHConnectionOptions.boolean(setting, for: key)
                nullStdin = nullStdin ?? enabled
            case "requesttty":
                guard ["yes", "no", "auto", "force"].contains(setting.lowercased()) else { throw UsageError("Invalid RequestTTY") }
                tty = tty ?? setting.lowercased()
            case "remotecommand":
                if setting.lowercased() != "none" { command = command ?? setting }
            case "sessiontype" where setting.lowercased() == "none": noSession = true
            case "localforward", "remoteforward", "dynamicforward":
                let direction: Character = name == "localforward" ? "L" : name == "remoteforward" ? "R" : "D"
                let spec = setting.split(whereSeparator: \.isWhitespace).joined(separator: ":")
                try apply(direction, spec)
            default: try connection.set(key, setting)
            }
        default: throw UsageError("Unsupported SSH option: -\(flag)")
        }
    }

    func configuration(defaultUser: String) -> String {
        var lines = [
            "host \(host)", "user \(connection.user ?? defaultUser)", "hostname \(connection.hostname ?? host)",
            "port \(connection.port ?? 22)", "addressfamily \(connection.addressFamily ?? "any")",
            "batchmode \(connection.batchMode == true ? "yes" : "no")",
            "forwardagent \(forwardAgent == true ? "yes" : "no")",
            "requesttty \(noSession ? "no" : tty ?? "auto")", "stdinnull \(nullStdin == true ? "yes" : "no")",
            "sessiontype \(noSession ? "none" : "default")"
        ]
        lines.append("loglevel \(logLevel ?? "INFO")")
        lines.append("compression no")
        if let identity = connection.identity { lines.append("identityfile \(identity)") }
        if let jump = connection.jump { lines.append("proxyjump \(jump)") }
        if let auth = connection.preferredAuth { lines.append("preferredauthentications \(auth)") }
        if connection.strictHostKeyChecking { lines.append("stricthostkeychecking yes") }
        for forward in forwards { lines.append("\(forward.direction.rawValue)forward \(forward.specString)") }
        return lines.joined(separator: "\n")
    }
}
