//
//  RexServerLocation.swift
//  rootshell
//
//  What a host answers when asked where its Rex server listens: the command
//  that asks, and how its output reads.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// What a host says about its Rex server.
nonisolated struct RexServerLocation: Equatable, Sendable {
    /// The server's socket on that host.
    let socketPath: String
    let hostID: String?
    let version: String?

    private struct Answer: Decodable {
        let endpoint: String?
        let hostId: String?
        let rexVersion: String?
    }

    /// Use the same selection for session discovery and attachment. A stopped
    /// installation must never hide a running server on the same host.
    static let selectExecutable = """
        _rp=$(command -v rootplex 2>/dev/null) || _rp=""; \
        _rex=$(command -v rex 2>/dev/null) || \
        _rex="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"; \
        _server_running() { "$1" --autostart=false --timeout 1s whoami --json >/dev/null 2>&1; }; \
        if [ -x "$_rp" ] && { [ ! -x "$_rex" ] || _server_running "$_rp" || \
        ! _server_running "$_rex"; }; then _rex="$_rp"; fi;
        """ + " "

    /// The command that asks. With `autostart` off it never starts a server,
    /// which is what looking around must not do; connecting may.
    static func command(autostart: Bool, pathPrefix: String) -> (command: String, nonce: String) {
        let nonce = String(UUID().uuidString.prefix(8))
        let script = selectExecutable
            + "echo \"::REX_START_\(nonce)::\"; "
            + "if [ -x \"$_rex\" ]; then echo \"::REX:INSTALLED::\"; "
            + "\"$_rex\" --autostart=\(autostart) --timeout 5s whoami --json 2>/dev/null; fi; "
            + "echo \"::REX_END_\(nonce)::\"; exit 0"
        return ("sh -lc '\(pathPrefix)\(script)'", nonce)
    }

    enum Answered: Equatable {
        case notInstalled
        /// Installed, with no server running (and none started).
        case notRunning
        case server(RexServerLocation)
    }

    static func parse(_ output: String, nonce: String) -> Answered? {
        guard let start = output.range(of: "::REX_START_\(nonce)::"),
              let end = output.range(of: "::REX_END_\(nonce)::", range: start.upperBound..<output.endIndex) else {
            return nil
        }
        let body = output[start.upperBound..<end.lowerBound]
        guard body.contains("::REX:INSTALLED::") else { return .notInstalled }
        guard let open = body.firstIndex(of: "{"), let close = body.lastIndex(of: "}"), open < close,
              let answer = try? Rex.decoder.decode(Answer.self, from: Data(body[open...close].utf8)),
              let endpoint = answer.endpoint, endpoint.hasPrefix("unix://") else { return .notRunning }
        // The endpoint is a URL: a space in the path arrives as %20.
        let encoded = String(endpoint.dropFirst("unix://".count))
        guard let path = encoded.removingPercentEncoding, path.hasPrefix("/") else { return .notRunning }
        return .server(RexServerLocation(socketPath: path, hostID: answer.hostId, version: answer.rexVersion))
    }
}
