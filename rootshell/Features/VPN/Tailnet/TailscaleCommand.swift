//
//  TailscaleCommand.swift
//  rootshell
//
//  Parses the local shell's `tailscale` command.
//

#if !CHINA_BUILD

import Foundation

nonisolated enum TailscaleCommand: Equatable, Sendable {
    /// Settings `up` and `set` change; nil leaves one as it is.
    struct Changes: Equatable, Sendable {
        /// Empty clears it.
        var exitNode: String?
        var allowLAN: Bool?
        var acceptRoutes: Bool?
        var acceptDNS: Bool?
        var shieldsUp: Bool?
        /// Empty restores the default name.
        var hostname: String?
    }

    /// How `up` and `login` sign in.
    struct SignIn: Equatable, Sendable {
        /// Nil waits until interrupted, as signing in can take a while.
        var timeout: TimeInterval?
        /// Coordination server; empty for Tailscale's.
        var server: String?
        /// A key, or `file:` and a path.
        var authKey: String?
        /// Show the sign-in link as a QR code instead of opening it.
        var showsQR = false
    }

    struct StatusOptions: Equatable, Sendable {
        var json = false
        var activeOnly = false
        var showsSelf = true
        var showsPeers = true
        var header = false
    }

    struct PingOptions: Equatable, Sendable {
        var target: String
        var kind = TailnetQuery.PingKind.disco
        /// 0 keeps going until interrupted.
        var count = 10
        var timeout: TimeInterval = 5
        var size = 0
        var untilDirect = true
    }

    enum AddressFilter: Equatable, Sendable { case all, first, ipv4, ipv6 }

    case help
    case up(Changes, SignIn)
    case down
    case login(SignIn)
    case logout
    case wait(timeout: TimeInterval?)
    case set(Changes)
    case get(String?, json: Bool)
    case status(StatusOptions)
    case ip(AddressFilter, peer: String?, assert: String?)
    case whois(String, proto: String?, json: Bool)
    case whoami(json: Bool)
    case ping(PingOptions)
    case netcat(host: String, port: UInt16)
    case netcheck(json: Bool)
    case dnsStatus(json: Bool)
    case dnsQuery(name: String, type: String?, json: Bool)
    case exitNodeList(country: String?)
    case exitNodeSuggest
    case lockStatus(json: Bool)
    case licenses
    case completion
    case version

    struct UsageError: Error, Equatable { var message: String }

    enum FlagKind: Sendable { case bool, value }

    private static let changeFlags: [String: FlagKind] = [
        "exit-node": .value, "exit-node-allow-lan-access": .bool, "accept-routes": .bool, "accept-dns": .bool,
        "shields-up": .bool, "hostname": .value,
    ]
    private static let signInFlags: [String: FlagKind] = [
        "login-server": .value, "auth-key": .value, "qr": .bool, "timeout": .value,
    ]

    /// Every command and its flags, for parsing and completion.
    static let flags: [String: [String: FlagKind]] = [
        "up": changeFlags.merging(signInFlags) { a, _ in a }, "down": [:], "login": signInFlags, "logout": [:],
        "wait": ["timeout": .value], "set": changeFlags, "get": ["json": .bool],
        "status": ["json": .bool, "active": .bool, "self": .bool, "peers": .bool, "header": .bool],
        "ip": ["1": .bool, "4": .bool, "6": .bool, "assert": .value],
        "whois": ["proto": .value, "json": .bool], "whoami": ["json": .bool],
        "ping": ["c": .value, "timeout": .value, "size": .value, "until-direct": .bool, "tsmp": .bool, "icmp": .bool, "peerapi": .bool],
        "nc": [:], "netcheck": ["format": .value, "json": .bool],
        "dns status": ["json": .bool], "dns query": ["json": .bool],
        "exit-node list": ["filter": .value], "exit-node suggest": [:],
        "lock status": ["json": .bool], "licenses": [:], "completion": [:], "version": [:], "help": [:],
    ]

    static let subcommands = Set(flags.keys.map { String($0.prefix { $0 != " " }) }).sorted()

    /// `exit-node` has `list` and `suggest`; most commands have none.
    static func nested(in command: String) -> [String] {
        flags.keys.filter { $0.hasPrefix(command + " ") }.map { String($0.dropFirst(command.count + 1)) }.sorted()
    }

    // MARK: - Parsing

    /// `arguments` excludes the command name.
    static func parse(_ arguments: [String]) throws(UsageError) -> TailscaleCommand {
        guard var name = arguments.first else { return .help }
        if ["-h", "-help", "--help", "help"].contains(name) { return .help }
        if name == "--version" { return .version }
        guard !name.hasPrefix("-") else { throw UsageError(message: "unknown flag \(name)") }
        guard subcommands.contains(name) else {
            throw UsageError(message: "'\(name)' is not available in rootshell. Run 'tailscale help' for what is.")
        }
        var rest = arguments.dropFirst()
        if rest.prefix(while: { $0 != "--" }).contains(where: ["-h", "-help", "--help"].contains) { return .help }
        let nested = nested(in: name)
        if !nested.isEmpty {
            if name == "lock", rest.first.map({ $0.hasPrefix("-") }) ?? true { rest = ["status"] + rest }
            guard let next = rest.popFirst(), nested.contains(next) else {
                throw UsageError(message: "usage: tailscale \(name) \(nested.joined(separator: "|"))")
            }
            name += " " + next
        }
        let words = try Words(command: name, Array(rest))

        switch name {
        case "up": return .up(try changes(words), try signIn(words))
        case "set":
            let changes = try changes(words)
            try words.expectOperands(0)
            guard changes != Changes() else { throw UsageError(message: "set needs a setting, like --exit-node=NAME") }
            return .set(changes)
        case "login": return .login(try signIn(words))
        case "wait":
            try words.expectOperands(0)
            return .wait(timeout: try words.duration("timeout"))
        case "get":
            try words.expectOperands(0...1)
            let setting = words.operands.first == "all" ? nil : words.operands.first
            if let setting, !settingNames.contains(setting) {
                throw UsageError(message: "unknown setting \(setting). There are \(settingNames.joined(separator: ", ")).")
            }
            return .get(setting, json: try words.bool("json") ?? false)
        case "status":
            try words.expectOperands(0)
            return .status(StatusOptions(
                json: try words.bool("json") ?? false, activeOnly: try words.bool("active") ?? false,
                showsSelf: try words.bool("self") ?? true, showsPeers: try words.bool("peers") ?? true,
                header: try words.bool("header") ?? false))
        case "ip":
            try words.expectOperands(0...1)
            var filter = AddressFilter.all
            for (flag, choice) in [("1", AddressFilter.first), ("4", .ipv4), ("6", .ipv6)] where try words.bool(flag) == true {
                guard filter == .all else { throw UsageError(message: "ip takes one of -1, -4 and -6") }
                filter = choice
            }
            return .ip(filter, peer: words.operands.first, assert: words.value("assert"))
        case "whois":
            try words.expectOperands(1, "a device or address")
            let proto = words.value("proto")
            guard proto.map(["tcp", "udp"].contains) ?? true else { throw UsageError(message: "--proto is tcp or udp") }
            return .whois(words.operands[0], proto: proto, json: try words.bool("json") ?? false)
        case "whoami":
            try words.expectOperands(0)
            return .whoami(json: try words.bool("json") ?? false)
        case "ping": return .ping(try ping(words))
        case "nc":
            try words.expectOperands(2, "a device and a port")
            guard let port = UInt16(words.operands[1]), port > 0 else {
                throw UsageError(message: "\(words.operands[1]) is not a port number")
            }
            return .netcat(host: words.operands[0], port: port)
        case "netcheck":
            try words.expectOperands(0)
            let format = words.value("format") ?? ""
            guard ["", "json"].contains(format) else { throw UsageError(message: "--format is json") }
            return .netcheck(json: try words.bool("json") ?? (format == "json"))
        case "dns status":
            try words.expectOperands(0)
            return .dnsStatus(json: try words.bool("json") ?? false)
        case "dns query":
            try words.expectOperands(1...2, "a name, then maybe a record type")
            return .dnsQuery(name: words.operands[0], type: words.operands.dropFirst().first, json: try words.bool("json") ?? false)
        case "exit-node list":
            try words.expectOperands(0)
            return .exitNodeList(country: words.value("filter"))
        case "lock status":
            try words.expectOperands(0)
            return .lockStatus(json: try words.bool("json") ?? false)
        default:
            try words.expectOperands(0)
            return switch name {
            case "down": .down
            case "logout": .logout
            case "exit-node suggest": .exitNodeSuggest
            case "licenses": .licenses
            case "completion": .completion
            case "version": .version
            default: .help
            }
        }
    }

    /// Replaces an auth key's `file:PATH` with what the file holds.
    func readingAuthKeyFile(home: String) throws(UsageError) -> TailscaleCommand {
        func read(_ signIn: SignIn) throws(UsageError) -> SignIn {
            guard let key = signIn.authKey else { return signIn }
            guard !key.isEmpty else { throw UsageError(message: "the auth key is empty") }
            guard key.hasPrefix("file:") else { return signIn }
            var path = String(key.dropFirst("file:".count))
            if path.hasPrefix("~/") { path = home + path.dropFirst() }
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                throw UsageError(message: "can't read the auth key from \(path)")
            }
            var signIn = signIn
            signIn.authKey = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard signIn.authKey?.isEmpty == false else { throw UsageError(message: "\(path) is empty") }
            return signIn
        }
        return switch self {
        case .up(let changes, let signIn): .up(changes, try read(signIn))
        case .login(let signIn): .login(try read(signIn))
        default: self
        }
    }

    /// What `get` prints, named like the flags of `set`.
    static let settingNames = changeFlags.keys.sorted()

    private static func changes(_ words: Words) throws(UsageError) -> Changes {
        Changes(exitNode: words.value("exit-node"), allowLAN: try words.bool("exit-node-allow-lan-access"),
                acceptRoutes: try words.bool("accept-routes"), acceptDNS: try words.bool("accept-dns"),
                shieldsUp: try words.bool("shields-up"), hostname: words.value("hostname"))
    }

    private static func signIn(_ words: Words) throws(UsageError) -> SignIn {
        try words.expectOperands(0)
        return SignIn(timeout: try words.duration("timeout"), server: words.value("login-server"),
                      authKey: words.value("auth-key"), showsQR: try words.bool("qr") ?? false)
    }

    private static func ping(_ words: Words) throws(UsageError) -> PingOptions {
        try words.expectOperands(1, "a device or address")
        var options = PingOptions(target: words.operands[0])
        for (flag, kind) in [("tsmp", TailnetQuery.PingKind.tsmp), ("icmp", .icmp), ("peerapi", .peerAPI)] where try words.bool(flag) == true {
            guard options.kind == .disco else { throw UsageError(message: "ping takes one of --tsmp, --icmp and --peerapi") }
            options.kind = kind
        }
        options.count = try words.int("c", in: 0...Int(Int32.max)) ?? options.count
        options.size = try words.int("size", in: 0...65_000) ?? 0
        options.timeout = try words.duration("timeout") ?? options.timeout
        // The engine stops at a minute.
        guard options.timeout <= 60 else { throw UsageError(message: "--timeout is at most 60s") }
        options.untilDirect = try words.bool("until-direct") ?? true
        return options
    }

    /// Flags as Go's flag package reads them (one or two dashes, `=` or a
    /// separate value, booleans that take a value only with `=`), but anywhere
    /// on the line.
    private struct Words {
        let command: String
        private var given: [String: String?] = [:]
        private(set) var operands: [String] = []

        init(command: String, _ words: [String]) throws(UsageError) {
            self.command = command
            let known = TailscaleCommand.flags[command] ?? [:]
            var rest = words[...]
            while let word = rest.popFirst() {
                guard word.hasPrefix("-"), word != "-" else {
                    operands.append(word)
                    continue
                }
                if word == "--" {
                    operands += rest
                    break
                }
                let body = word.drop { $0 == "-" }
                guard word.count - body.count <= 2, !body.isEmpty else { throw UsageError(message: "bad flag \(word)") }
                let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard let kind = known[parts[0]] else {
                    throw UsageError(message: "\(command) has no --\(parts[0]) flag in rootshell")
                }
                var value = parts.count == 2 ? parts[1] : nil
                if kind == .value, value == nil {
                    value = rest.popFirst()
                    guard value != nil else { throw UsageError(message: "--\(parts[0]) needs a value") }
                }
                given[parts[0]] = .some(value)
            }
        }

        func value(_ flag: String) -> String? { given[flag] ?? nil }

        func bool(_ flag: String) throws(UsageError) -> Bool? {
            guard let value = given[flag] else { return nil }
            switch value?.lowercased() {
            case nil, "1", "t", "true": return true
            case "0", "f", "false": return false
            default: throw UsageError(message: "--\(flag) is true or false")
            }
        }

        func int(_ flag: String, in range: ClosedRange<Int>) throws(UsageError) -> Int? {
            guard let text = value(flag) else { return nil }
            guard let number = Int(text), range.contains(number) else { throw UsageError(message: "\(text) is not a valid --\(flag)") }
            return number
        }

        /// Nil for 0, which waits forever.
        func duration(_ flag: String) throws(UsageError) -> TimeInterval? {
            guard let text = value(flag) else { return nil }
            let units: [(String, Double)] = [("ms", 0.001), ("s", 1), ("m", 60), ("h", 3600), ("", 1)]
            for (suffix, scale) in units where text.hasSuffix(suffix) {
                // Duration traps on values it can't hold; a billion seconds is plenty.
                guard let number = Double(text.dropLast(suffix.count)), (0...1e9).contains(number * scale) else { break }
                return number == 0 ? nil : number * scale
            }
            throw UsageError(message: "--\(flag) is a time like 30s")
        }

        func expectOperands(_ count: Int, _ what: String = "") throws(UsageError) { try expectOperands(count...count, what) }

        func expectOperands(_ range: ClosedRange<Int>, _ what: String = "") throws(UsageError) {
            if operands.count < range.lowerBound { throw UsageError(message: "\(command) needs \(what)") }
            if operands.count > range.upperBound { throw UsageError(message: "\(command): unexpected argument \(operands[range.upperBound])") }
        }
    }
}

#endif
