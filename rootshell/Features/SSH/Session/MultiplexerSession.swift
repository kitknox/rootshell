//
//  MultiplexerSession.swift
//  rootshell
//
//  Unified model for terminal multiplexer sessions (tmux, zellij, herdr, zmx).
//

import Foundation

// MARK: - Unified Session Model

struct MultiplexerSession: Identifiable, Equatable, Sendable {
    let type: MultiplexerType
    let name: String
    let isAttached: Bool
    /// Summary detail: "3w" for tmux window count, "Created 2h ago" for zellij
    let detail: String
    /// Secondary info: active command+path for tmux, nil for zellij
    let subtitle: String?
    /// Absolute working directory reported by the session.
    let workingDirectory: String?
    /// ANSI-captured terminal content for preview rendering
    var capturedContent: String?
    /// Whether this is an exited zellij session that can be resurrected
    let isExited: Bool
    /// herdr only: whether the host's herdr offers control streams. nil
    /// when unknown; false means control mode runs degraded.
    var supportsControlStream: Bool? = nil
    /// Rex only: the session's id on its server. Labels can repeat.
    var rexSessionID: String? = nil
    var rexKind: RexServerKind = .rex
    var rexSocketPath: String? = nil
    var rexInstanceID: String? = nil
    var rexHostLabel: String? = nil

    var displayType: String { type == .rex ? rexKind.name : type.rawValue }

    var pickerName: String { rexHostLabel.map { "\($0) / \(name)" } ?? name }

    var id: String {
        guard let rexSessionID else { return "\(type.rawValue):\(name)" }
        let server = rexInstanceID.flatMap { $0.isEmpty ? nil : $0 } ?? rexSocketPath ?? ""
        return "\(rexKind.rawValue):\(server.utf8.count):\(server):\(rexSessionID)"
    }
}

// MARK: - Factory: from TmuxSessionInfo

extension MultiplexerSession {
    static func from(tmux session: TmuxSessionInfo) -> MultiplexerSession {
        let detail = "\(session.windowCount)w"
        let command = session.activeCommand
        let path = session.activePath.map { shortenPath($0) }
        let subtitle = [command, path].compactMap { $0 }.joined(separator: " ")

        return MultiplexerSession(
            type: .tmux,
            name: session.name,
            isAttached: session.isAttached,
            detail: detail,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            // tmux panes are bound as a raw multiplexer, and `noteProject`
            // refuses outright inside one, so a directory here would be
            // carried and never used.
            workingDirectory: nil,
            capturedContent: session.capturedContent,
            isExited: false
        )
    }

    /// Collapses `/home/<user>` and `/Users/<user>` to `~`.
    private static func shortenPath(_ path: String) -> String {
        for root in ["/home/", "/Users/"] where path.hasPrefix(root) {
            let afterRoot = path.dropFirst(root.count)
            let username = afterRoot.prefix(while: { $0 != "/" })
            return "~" + afterRoot.dropFirst(username.count)
        }
        return path
    }
}

// MARK: - Factory: from ZellijSessionInfo

extension MultiplexerSession {
    static func from(zellij session: ZellijSessionInfo) -> MultiplexerSession {
        MultiplexerSession(
            type: .zellij,
            name: session.name,
            isAttached: session.isAttached,
            detail: session.createdAgo,
            subtitle: nil,
            workingDirectory: nil,
            capturedContent: session.capturedContent,
            isExited: session.isExited
        )
    }
}

// MARK: - Factory: from ZmxSessionInfo

extension MultiplexerSession {
    static func from(zmx session: ZmxSessionInfo) -> MultiplexerSession {
        // zmx has no windows to count; show age when nobody is attached.
        let clientCount = session.clientCount ?? 0
        let detail = clientCount > 0
            ? String(localized: "\(clientCount) clients", comment: "zmx attached client count")
            : session.createdAgo

        let subtitle = [session.labels["project"], session.cwd.map { shortenPath($0) }]
            .compactMap { $0 }
            .joined(separator: " · ")

        return MultiplexerSession(
            type: .zmx,
            name: session.name,
            isAttached: session.isAttached,
            detail: detail,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            workingDirectory: session.cwd,
            capturedContent: session.capturedContent,
            isExited: false
        )
    }
}

// MARK: - Factory: from RexSessionInfo

extension MultiplexerSession {
    static func from(rex session: RexSessionInfo) -> MultiplexerSession {
        MultiplexerSession(
            type: .rex,
            name: session.label.isEmpty ? session.id : session.label,
            isAttached: session.isAttached,
            detail: "",
            subtitle: nil,
            // Each block has its own directory, known once it is showing.
            workingDirectory: nil,
            capturedContent: session.capturedContent,
            isExited: false,
            rexSessionID: session.id,
            rexKind: session.kind,
            rexSocketPath: session.socketPath,
            rexInstanceID: session.instanceID,
            rexHostLabel: session.hostLabel
        )
    }
}

// MARK: - Factory: herdr-core

extension MultiplexerSession {
    /// herdr-core is installed on the host. Its terminals are listed once
    /// the gateway connects, since listing would start a stopped core.
    static func herdrCore() -> MultiplexerSession {
        MultiplexerSession(
            type: .herdrCore,
            name: "herdr-core",
            isAttached: false,
            detail: String(localized: "Terminals", comment: "herdr-core discovery row detail"),
            subtitle: String(localized: "Persistent terminals and agents", comment: "herdr-core discovery row subtitle"),
            workingDirectory: nil,
            capturedContent: nil,
            isExited: false
        )
    }
}

// MARK: - Factory: from HerdrSessionInfo

extension MultiplexerSession {
    static func from(herdr session: HerdrSessionInfo) -> MultiplexerSession {
        MultiplexerSession(
            type: .herdr,
            name: session.name,
            // herdr's session list has no attached-client notion; stopped
            // sessions surface through isExited instead.
            isAttached: false,
            detail: session.detailText,
            subtitle: session.agentSubtitle,
            // Raw-multiplexer bound like tmux; see the note there.
            workingDirectory: nil,
            capturedContent: session.capturedContent,
            isExited: !session.isRunning,
            supportsControlStream: session.supportsControlStream
        )
    }
}
