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
        let rex = "\"$_rex\" --autostart=false --timeout 3s"
        // A Mac that runs the server from its app has no `rex` on PATH.
        var script = "echo \"\(startMarker(nonce))\"; "
            + "_rex=$(command -v rex 2>/dev/null) || "
            + "_rex=\"$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/"
            + "Rex Server.app/Contents/MacOS/rex\"; "
            + "if [ -x \"$_rex\" ]; then "
            + "\(rex) ls --json 2>/dev/null; echo; "
            + "echo \"\(clientsMarker)\"; "
            + "\(rex) client ls --json 2>/dev/null; echo; "
        if !skipCaptures {
            script += "for s in $(\(rex) ls -q --short=false 2>/dev/null | head -n \(captureLimit)); do "
                + "echo \"\(capturePrefix)$s::\"; "
                + "\(rex) capture -s \"$s\" --format=vt --trim 2>/dev/null | tail -n 200; echo; "
                + "done; "
        }
        script += "fi; echo \"\(endMarker(nonce))\""
        return script
    }
}

nonisolated enum RexDiscoveryParser {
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
