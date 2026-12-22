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

/// A profile can override this device's per-server session preference.
nonisolated enum RexSessionJoinMode: String, Codable, Sendable {
    case server
    case preferred
    case all

    /// An older history record can carry Rex auto-start without a join mode.
    static func merged(local: Self?, remote: Self?, remoteAutoEnable: Bool?) -> Self? {
        guard let remoteAutoEnable else { return local }
        return remoteAutoEnable ? (remote ?? local) : nil
    }

    func joinsAll(serverPreference: @autoclosure () -> Bool) -> Bool {
        switch self {
        case .server: serverPreference()
        case .preferred: false
        case .all: true
        }
    }
}

nonisolated enum RexServerKind: String, Codable, Hashable, Sendable, CaseIterable {
    case rex, rootplex

    var name: String { self == .rootplex ? "rootplex" : "Rex" }

    // Rootplex's saved preference and ROOTPLEX_SERVER can point at Rex or
    // even another host. Always address its own local daemon explicitly.
    var executable: String {
        switch self {
        case .rootplex: return #"_rex=$(command -v rootplex 2>/dev/null) || _rex=""; "#
        case .rex:
            return #"_rex=$(command -v rex 2>/dev/null) || _rex=""; if [ -z "$_rex" ] && [ "$(uname -s)" = Darwin ]; then _rex="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"; [ -x "$_rex" ] || _rex="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"; fi; "#
        }
    }

    var invocation: String {
        self == .rootplex ? "\"$_rex\" -S rootplex" : "\"$_rex\""
    }
}

/// What a host says about its Rex server.
nonisolated struct RexServerLocation: Equatable, Sendable {
    /// The server's socket on that host.
    let socketPath: String
    let hostID: String?
    let version: String?

    var instanceID: String? = nil

    private struct Answer: Decodable {
        let endpoint: String?
        let hostId: String?
        let instanceId: String?
        let rexVersion: String?
    }

    /// The command that asks. With `autostart` off it never starts a server,
    /// which is what looking around must not do; connecting may.
    static func command(autostart: Bool, pathPrefix: String, kind: RexServerKind = .rex) -> (command: String, nonce: String) {
        let nonce = String(UUID().uuidString.prefix(8))
        let script = kind.executable
            + "echo \"::REX_START_\(nonce)::\"; "
            + "if [ -x \"$_rex\" ]; then echo \"::REX:INSTALLED::\"; "
            + "\(kind.invocation) --autostart=\(autostart) --timeout 5s whoami --json 2>/dev/null; fi; "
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
              let endpoint = answer.endpoint else { return .notRunning }
        guard let path = socketPath(from: endpoint) else { return .notRunning }
        return .server(RexServerLocation(socketPath: path, hostID: answer.hostId, version: answer.rexVersion, instanceID: answer.instanceId))
    }

    static func socketPath(from endpoint: String) -> String? {
        // The remote CLI owns resolution of HOME and XDG_STATE_HOME. Decode
        // URLs exactly once, preserving literal percent signs in raw paths.
        let path: String
        if endpoint.hasPrefix("unix://") {
            guard let decoded = endpoint.dropFirst("unix://".count).removingPercentEncoding else { return nil }
            path = decoded
        } else {
            path = endpoint
        }
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        return path
    }
}
