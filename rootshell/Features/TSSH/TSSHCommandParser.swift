//
//  TSSHCommandParser.swift
//  rootshell
//
//  Parses trzsz command-line arguments into TrzszConfig for internal Trzsz client integration
//

import Foundation
import os.log

/// Parser for trzsz command-line arguments
/// Accepts same flags as SSH plus Trzsz-specific options: --quic, --kcp, --server
@MainActor
struct TrzszCommandParser {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "TrzszCommandParser")

    /// Result of parsing a trzsz command
    enum ParseResult {
        /// Successfully parsed with complete config (has auth method)
        case success(TrzszConfig)
        /// Parsed but needs password (no key match, no stored password)
        case needsPassword(PartialTrzszConfig)
        /// Parse error with message
        case error(String)
        /// User requested help (bare trzsz, -h, or --help)
        case help
    }

    /// Partial config when password is needed
    struct PartialTrzszConfig: Sendable {
        var sshPartialConfig: SSHCommandParser.PartialSSHConfig
        var transportMode: TrzszConfig.TransportMode
        var serverPath: String?
        var connectTimeoutSec: Int? = nil

        /// Convert to full TrzszConfig with password
        func toTrzszConfig(password: String) -> TrzszConfig {
            let sshConfig = sshPartialConfig.toSSHConfig(password: password)
            return TrzszConfig(
                sshConfig: sshConfig,
                transportMode: transportMode,
                serverPath: serverPath,
                connectTimeoutSec: connectTimeoutSec
            )
        }
    }

    /// Parse a trzsz command string into configuration
    /// - Parameter command: Full command string (e.g., "trzsz --quic user@host")
    /// - Returns: ParseResult with success, needsPassword, help, or error
    static func parse(command: String) -> ParseResult {
        let input = SSHCommandLine.tokenize(command)
        guard !input.unterminatedQuote else { return .error("Unterminated quote or escape") }
        let tokens = input.tokens.map(\.text)

        guard !tokens.isEmpty else {
            return .error("Empty command")
        }

        // First token should be "trzsz" or "tssh"
        let commandName = tokens[0].lowercased()
        guard commandName == "trzsz" || commandName == "tssh" else {
            return .error("Not a trzsz command")
        }

        // Check for help request: bare command, -h, or --help
        if tokens.count == 1 {
            return .help
        }
        if tokens.count == 2 && (tokens[1] == "-h" || tokens[1] == "--help") {
            return .help
        }

        // Extract Trzsz-specific flags before delegating to SSH parser
        var transportMode: TrzszConfig.TransportMode = .auto
        var serverPath: String?
        var relay: TSSHRelaySettings?
        var relayEnabled = false
        var filteredTokens: [String] = [tokens[0]]

        var i = 1
        while i < tokens.count {
            let token = tokens[i]

            if token == "--jump-relay" {
                relayEnabled = true
                if relay == nil { relay = TSSHRelaySettings() }
            } else if token == "--jump-server" || token == "--jump-udp-port" {
                i += 1
                guard i < tokens.count else { return .error("Missing argument after \(token)") }
                if relay == nil { relay = TSSHRelaySettings() }
                if token == "--jump-server" { relay?.serverPath = tokens[i] }
                else {
                    let parts = tokens[i].split(separator: "-", omittingEmptySubsequences: false)
                    guard (1...2).contains(parts.count), let low = Int(parts[0]),
                          let high = Int(parts.last!), (1...65535).contains(low),
                          (1...65535).contains(high), low <= high else {
                        return .error("Invalid jump UDP range; use PORT or MIN-MAX within 1–65535")
                    }
                    relay?.udpPortMin = low; relay?.udpPortMax = high
                }
            } else if token == "--quic" {
                transportMode = .quic
            } else if token == "--kcp" {
                transportMode = .kcp
            } else if token.hasPrefix("--server=") {
                // --server=path
                serverPath = String(token.dropFirst("--server=".count))
            } else if token == "--server" {
                // --server path
                i += 1
                guard i < tokens.count else {
                    return .error("Missing argument after --server")
                }
                serverPath = tokens[i]
            } else {
                // Pass through to SSH parser
                filteredTokens.append(token)
            }

            i += 1
        }

        if relay != nil && !relayEnabled { return .error("Jump tsshd options require --jump-relay") }

        // Normalize command name to "ssh" for SSHCommandParser
        filteredTokens[0] = "ssh"

        // Delegate to SSH parser
        let sshResult = SSHCommandParser.parse(argv: filteredTokens, bootstrap: true)

        switch sshResult {
        case .success(var sshConfig):
            if relayEnabled {
                guard sshConfig.jumpHost != nil else { return .error("--jump-relay requires -J / a jump host") }
                // Relay through every hop of the -J chain.
                sshConfig.jumpChain = sshConfig.jumpChain.map { var hop = $0; hop.tsshRelay = relay; return hop }
            }
            // Wrap SSH config in Trzsz config
            let trzszConfig = TrzszConfig(
                sshConfig: sshConfig,
                transportMode: transportMode,
                serverPath: serverPath
            )
            return .success(trzszConfig)

        case .needsPassword(var partialSSHConfig):
            if relayEnabled {
                guard partialSSHConfig.jumpHost != nil else { return .error("--jump-relay requires -J / a jump host") }
                partialSSHConfig.jumpHost?.tsshRelay = relay
                partialSSHConfig.extraJumpHosts = partialSSHConfig.extraJumpHosts?.map { var hop = $0; hop.tsshRelay = relay; return hop }
            }
            // Need password - return partial Trzsz config
            let partialTrzsz = PartialTrzszConfig(
                sshPartialConfig: partialSSHConfig,
                transportMode: transportMode,
                serverPath: serverPath
            )
            return .needsPassword(partialTrzsz)

        case .help, .output:
            // SSH parser returned help - we handle trzsz help ourselves
            return .help

        case .error(let message):
            return .error(message)
        }
    }
}
