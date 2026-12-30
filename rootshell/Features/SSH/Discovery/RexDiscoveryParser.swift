//
//  RexDiscoveryParser.swift
//  rootshell
//
//  Finds the sessions of a Rex server on a host, as one section of the
//  combined discovery command: the session list, which sessions have a
//  client attached, and a capture of each for the picker's preview.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// One Rex session a host reported.
nonisolated struct RexSessionInfo: Equatable, Sendable {
    let id: String
    let label: String
    let isAttached: Bool
    var capturedContent: String?
    var hostLabel: String? = nil
    var kind: RexServerKind = .rex
    var socketPath: String? = nil
    var instanceID: String? = nil

    func sameServer(as other: Self) -> Bool {
        if let instanceID, !instanceID.isEmpty, instanceID == other.instanceID { return true }
        return socketPath != nil && socketPath == other.socketPath
    }
}

nonisolated enum RexDiscoveryCommand {
    static let clientsMarker = "::REXD:CLIENTS::"
    static let capturePrefix = "::REXD:CAP:"

    static func startMarker(_ nonce: String) -> String { "::REXD_START_\(nonce)::" }
    static func endMarker(_ nonce: String) -> String { "::REXD_END_\(nonce)::" }

    /// How many sessions get a preview: each capture is one more call.
    private static let captureLimit = 4

    /// The section's script. Every call passes `--autostart=false`:
    /// looking for sessions must never start a server.
    static func section(nonce: String, skipCaptures: Bool) -> String {
        RexServerKind.allCases.map { kind in
            section(kind: kind, nonce: nonce, skipCaptures: skipCaptures)
        }.joined(separator: "; ")
    }

    static func tag(_ kind: RexServerKind, _ nonce: String) -> String {
        "\(kind.rawValue)_\(nonce)"
    }

    private static func section(kind: RexServerKind, nonce: String, skipCaptures: Bool) -> String {
        let nonce = tag(kind, nonce)
        let rex = "\(kind.invocation) --autostart=false --timeout 3s"
        return kind.executable
            + "if [ -x \"$_rex\" ]; then "
            + "echo \"::REX_CLI_\(nonce)::\"; "
            + probe(rex: rex, tag: nonce, skipCaptures: skipCaptures)
            + "; fi; :"
    }

    /// Listing can involve a separate server request even if whoami failed.
    /// Keep it out of the combined command's timeout and output budget.
    static func directory(_ kind: RexServerKind, nonce: String) -> String {
        let tag = tag(kind, nonce)
        let script = LoginShellCommand.pathPrefix + kind.executable
            + "echo \"::REX_NODE_\(nonce)::$(uname -n 2>/dev/null)\"; "
            + "echo \"::REX_HOSTS_\(tag)::\"; "
            + "\(kind.invocation) --autostart=false --timeout 3s hosts list --json 2>/dev/null; echo; "
            + "echo \"::REX_HOSTS_END_\(tag)::\""
        return LoginShellCommand.runInPOSIXShell(script, login: true)
    }

    /// Shared by default and explicitly addressed servers. A failed whoami
    /// must not leave an open section around the next server's output.
    private static func probe(rex: String, tag nonce: String, skipCaptures: Bool) -> String {
        var script = "if _who=$(\(rex) whoami --json 2>/dev/null); then "
            + "echo \"\(startMarker(nonce))\"; "
            + "echo \"::REX_START_\(nonce)::\"; echo \"::REX:INSTALLED::\"; "
            + "printf \"%s\\n\" \"$_who\"; echo \"::REX_END_\(nonce)::\"; "
            + "\(rex) ls --json 2>/dev/null; echo; "
            + "echo \"\(clientsMarker)\"; "
            + "\(rex) client ls --json 2>/dev/null; echo; "
        if !skipCaptures {
            script += "for s in $(\(rex) ls -q --short=false 2>/dev/null | head -n \(captureLimit)); do "
                + "echo \"\(capturePrefix)$s::\"; "
                + "\(rex) capture -s \"$s\" --format=vt --trim 2>/dev/null | tail -n 200; echo; "
                + "done; "
        }
        return script + "echo \"\(endMarker(nonce))\"; else false; fi"
    }

    static func savedHost(_ host: RexDiscoveryHost, nonce: String, skipCaptures: Bool) -> String {
        // Only the path is used, even for an ssh URL. Never ask the CLI
        // to resolve a label or initiate another SSH connection.
        let candidates = host.paths.compactMap { path -> String? in
            guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            return LoginShellCommand.doubleQuoted(path) + " " + LoginShellCommand.doubleQuoted("unix://" + encoded)
        }.joined(separator: " ")
        let script = LoginShellCommand.pathPrefix + host.kind.executable
            + "if [ -x \"$_rex\" ]; then set -- \(candidates); "
            + "while [ \"$#\" -ge 2 ]; do if [ -S \"$1\" ]; then "
            + probe(rex: #""$_rex" -S "$2" --autostart=false --timeout 3s"#,
                    tag: tag(host.kind, nonce), skipCaptures: skipCaptures)
            + " && break; fi; shift 2; done; fi"
        return LoginShellCommand.runInPOSIXShell(script, login: true)
    }
}

nonisolated struct RexDiscoveryHost: Equatable, Sendable {
    let kind: RexServerKind
    let label: String
    let paths: [String]
}

nonisolated enum RexDiscoveryParser {
    static func hosts(output: String, nonce: String) -> [RexDiscoveryHost] {
        var result: [RexDiscoveryHost] = []
        var localNames: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]
        if let marker = output.range(of: "::REX_NODE_\(nonce)::") {
            let node = output[marker.upperBound...].prefix { !$0.isNewline }.lowercased()
            localNames.insert(node)
            if let short = node.split(separator: ".").first { localNames.insert(String(short)) }
        }
        for kind in [RexServerKind.rootplex, .rex] {
            let tag = RexDiscoveryCommand.tag(kind, nonce)
            guard let start = output.range(of: "::REX_HOSTS_\(tag)::"),
                  let end = output.range(of: "::REX_HOSTS_END_\(tag)::", range: start.upperBound..<output.endIndex),
                  let json = try? JSONSerialization.boundedObject(with: Data(output[start.upperBound..<end.lowerBound].utf8)),
                  let entries = (json as? [String: Any])?["hosts"] as? [Any] ?? json as? [Any] else { continue }
            for case let row as [String: Any] in entries {
                // Rex adds home and origin metadata around each host.
                // Rootplex prints the hosts.list API response directly.
                let entry = row["host"] as? [String: Any] ?? row
                guard let label = entry["label"] as? String, !label.isEmpty,
                      let endpoints = entry["endpoints"] as? [Any] else { continue }
                var seen = Set<String>()
                var paths: [String] = []
                for case let endpoint as String in endpoints {
                    guard let path = localPath(endpoint, localNames: localNames), seen.insert(path).inserted else { continue }
                    paths.append(path)
                }
                if !paths.isEmpty {
                    result.append(RexDiscoveryHost(kind: kind, label: label, paths: paths))
                }
            }
        }
        return result
    }

    private static func localPath(_ endpoint: String, localNames: Set<String>) -> String? {
        let path: String?
        if endpoint.hasPrefix("ssh://"), let url = URLComponents(string: endpoint),
           let name = url.host, !name.isEmpty, localNames.contains(name.lowercased()),
           url.port == nil || url.port == 22, url.query == nil, url.fragment == nil {
            path = url.path
        } else {
            path = RexServerLocation.socketPath(from: endpoint)
        }
        guard let path, path.hasPrefix("/"), path.utf8.count <= 4096,
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return path
    }

    /// Prefer the native listener when rootplex also serves the Rex socket.
    static func parse(output: String, nonce: String) -> [RexSessionInfo] {
        let native = server(output, nonce: nonce, kind: .rootplex)
        let rex = server(output, nonce: nonce, kind: .rex)
        if let first = native.first, let other = rex.first, first.sameServer(as: other) { return native }
        return native + rex
    }

    static func server(_ output: String, nonce: String, kind: RexServerKind,
                       host: RexDiscoveryHost? = nil) -> [RexSessionInfo] {
        let tag = RexDiscoveryCommand.tag(kind, nonce)
        guard let start = output.range(of: RexDiscoveryCommand.startMarker(tag)),
              let end = output.range(of: RexDiscoveryCommand.endMarker(tag),
                                     range: start.upperBound..<output.endIndex) else { return [] }
        let section = String(output[start.upperBound..<end.lowerBound])
        guard let locationEnd = section.range(of: "::REX_END_\(tag)::"),
              case .server(let location) = RexServerLocation.parse(section, nonce: tag),
              host?.paths.contains(location.socketPath) != false else { return [] }
        var sessions = parse(output: String(section[locationEnd.upperBound...]))
        for i in sessions.indices {
            sessions[i].kind = kind
            sessions[i].hostLabel = host?.label
            sessions[i].socketPath = location.socketPath
            sessions[i].instanceID = location.instanceID
        }
        return sessions
    }

    private struct SessionList: Decodable {
        struct Session: Decodable {
            let sessionId: String
            let label: String?
        }
        let sessions: [Session]?
    }

    private struct ClientList: Decodable {
        struct Client: Decodable {
            let sessionIds: [String]?
        }
        let clients: [Client]?
    }

    /// Reads the section between its start and end markers. Anything that
    /// is not the expected output (no binary, no server, an older command)
    /// is no sessions, never an error.
    static func parse(output: String) -> [RexSessionInfo] {
        var lists = ""
        var clients = ""
        var captures: [String: String] = [:]
        var captureID: String?
        var inClients = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == RexDiscoveryCommand.clientsMarker {
                inClients = true
                continue
            }
            if line.hasPrefix(RexDiscoveryCommand.capturePrefix), line.hasSuffix("::") {
                captureID = String(line.dropFirst(RexDiscoveryCommand.capturePrefix.count).dropLast(2))
                continue
            }
            if let captureID {
                captures[captureID, default: ""] += line + "\n"
            } else if inClients {
                clients += line + "\n"
            } else {
                lists += line + "\n"
            }
        }

        guard let sessions = decode(SessionList.self, from: lists)?.sessions, !sessions.isEmpty else { return [] }
        let attached = Set((decode(ClientList.self, from: clients)?.clients ?? []).flatMap { $0.sessionIds ?? [] })
        return sessions.map { session in
            let capture = captures[session.sessionId]?.trimmingCharacters(in: .newlines)
            return RexSessionInfo(
                id: session.sessionId,
                label: session.label ?? "",
                isAttached: attached.contains(session.sessionId),
                capturedContent: capture.flatMap { $0.isEmpty ? nil : $0 }
            )
        }
    }

    /// The JSON object in `text`, with whatever a login shell printed
    /// around it left out.
    private static func decode<Value: Decodable>(_ type: Value.Type, from text: String) -> Value? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: Data(text[open...close].utf8))
    }
}
