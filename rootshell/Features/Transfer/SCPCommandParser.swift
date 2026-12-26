//
//  SCPCommandParser.swift
//  rootshell
//
//  Parses SCP command-line arguments for internal SCP client integration
//

import Foundation

/// Parsed SCP command with all options and file specifications
struct SCPParsedCommand: Sendable {
    /// Transfer direction
    enum Direction: Sendable {
        case upload    // local -> remote
        case download  // remote -> local
    }

    /// A file specification (local or remote)
    enum FileSpec: Sendable, Equatable {
        case local(path: String)
        case remote(user: String?, host: String, path: String)

        var path: String {
            switch self {
            case .local(let path): return path
            case .remote(_, _, let path): return path
            }
        }
    }

    var direction: Direction
    var sources: [FileSpec]
    var destination: FileSpec

    // Connection parameters (extracted from remote spec)
    var host: String
    var port: Int
    var username: String

    // Options
    var recursive: Bool = false           // -r
    var preserveTimestamps: Bool = false  // -p
    var quiet: Bool = false               // -q
    var transferOptions = PipelinedTransfer.Options() // -l and -X
    var identityFile: String?             // -i
    var jumpHost: String?                 // -J
}

@MainActor
struct SCPCommandParser {
    enum ParseResult {
        case success(SCPParsedCommand, SSHConfig)
        case needsPassword(SCPParsedCommand, SSHCommandParser.PartialSSHConfig)
        case error(String)
        case help
        case version
    }

    static func parse(command: String) -> ParseResult {
        let input = SSHCommandLine.tokenize(command)
        guard !input.unterminatedQuote else { return .error("Unterminated quote or escape") }
        return parse(argv: input.tokens.map(\.text))
    }

    static func parse(argv: [String], headless: Bool = false) -> ParseResult {
        do {
            return try parseArguments(argv, headless: headless)
        } catch let error as SSHCommandLine.UsageError {
            return .error(error.message)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private static func parseArguments(_ argv: [String], headless: Bool) throws -> ParseResult {
        guard argv.first?.lowercased() == "scp" else { return .error("Not an scp command") }
        if argv.count == 1 { return .help }
        var options = SSHClientOptions()
        var recursive = false
        var preserve = false
        var transferOptions = PipelinedTransfer.Options()
        var args = argv.dropFirst()
        // As in scp.c, getopt stops at the first operand. In particular,
        // a source or target named "-V" after it is a filename.
        while let token = args.first, token.hasPrefix("-"), token != "-" {
            args.removeFirst()
            if token == "--" { break }
            if ["-h", "-?", "--help"].contains(token) { return .help }
            if token == "--version" { return .version }
            var flags = token.dropFirst()
            while let flag = flags.popFirst() {
                switch flag {
                case "V": return .version
                case "1": return .error("SSH protocol v.1 is no longer supported")
                case "2", "s": break // Already using SSH-2 and SFTP
                case "4", "6", "C", "q", "v": options.applySwitch(flag)
                case "B": try options.connection.set("BatchMode", "yes")
                case "r": recursive = true
                case "p": preserve = true
                case "P", "i", "J", "l", "o", "F", "X":
                    guard let value = flags.isEmpty ? args.popFirst() : String(flags), !value.isEmpty else {
                        return .error("Missing argument after -\(flag)")
                    }
                    flags = ""
                    if flag == "l" {
                        guard let n = Int(value), (1...100 * 1024 * 1024).contains(n) else { return .error("Invalid bandwidth limit") }
                        transferOptions.bytesPerSecond = n * 128 // Kbit/s
                    } else if flag == "X" {
                        guard let (key, setting) = SSHCommandLine.parseOption(value) else { return .error("Invalid -X option") }
                        switch key {
                        case "buffer":
                            let kb = setting.lowercased().hasSuffix("k")
                            guard let n = UInt32(kb ? String(setting.dropLast()) : setting),
                                  n > 0, n <= (kb ? 256 : 262144) else { return .error("Invalid buffer size") }
                            transferOptions.bufferSize = kb ? n * 1024 : n
                        case "nrequests":
                            guard let n = Int(setting), (1...64).contains(n) else { return .error("Expected 1 to 64 requests") }
                            transferOptions.requests = n
                        default: return .error("Unsupported -X option: \(key)")
                        }
                    } else {
                        try options.apply(flag == "P" ? "p" : flag, value, forCopy: true)
                    }
                default: return .error("Unsupported scp option: -\(flag)")
                }
            }
        }
        guard args.count >= 2 else { return .error("scp requires source and destination") }
        let operands = try args.map(SSHCommandLine.scpOperand)
        let uploading = operands.last?.target != nil
        let sources = operands.dropLast()
        if uploading && sources.contains(where: { $0.target != nil }) {
            return .error("Remote-to-remote copy not supported")
        }
        if !uploading && sources.contains(where: { $0.target == nil }) {
            return .error("Expected a remote source ([user@]host:path)")
        }

        // All sources share one SFTP connection. Validate every URI's port
        // and login before opening it, including in the interactive shell.
        var remote: ProxyJumpSpec?
        var files: [SCPParsedCommand.FileSpec] = []
        for (target, path) in operands {
            guard var target else {
                guard !path.isEmpty else { return .error("Missing local path") }
                files.append(.local(path: path))
                continue
            }
            let alias = target.host
            target.port = target.port ?? options.connection.port ?? 22
            target.username = options.connection.user ?? target.username ?? UserPreferences.effectiveUsername
            if let remote, remote != target { return .error("Use one remote host, port and user per scp command") }
            remote = target
            options.host = alias
            files.append(.remote(user: target.username, host: options.connection.hostname ?? alias, path: path))
        }
        guard let remote, let user = remote.username, let destination = files.popLast() else {
            return .error("Missing remote host")
        }
        options.connection.user = user
        options.connection.port = remote.port
        let command = SCPParsedCommand(
            direction: uploading ? .upload : .download, sources: files, destination: destination,
            host: options.connection.hostname ?? remote.host, port: remote.portOrDefault, username: user,
            recursive: recursive, preserveTimestamps: preserve, quiet: options.quiet,
            transferOptions: transferOptions, identityFile: options.connection.identity, jumpHost: options.connection.jump
        )
        switch SSHCommandParser.connection(options, headless: headless) {
        case .success(let config): return .success(command, config)
        case .needsPassword(let partial): return .needsPassword(command, partial)
        case .error(let message): return .error(message)
        case .help, .output: return .error("Invalid scp invocation")
        }
    }
}
