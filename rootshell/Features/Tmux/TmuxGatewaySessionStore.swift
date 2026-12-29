//
//  TmuxGatewaySessionStore.swift
//  rootshell
//
//  Persists, per SSH connection, the tmux session the user was last attached
//  to through a -CC gateway. When a gateway reconnects FROM SCRATCH (the tssh
//  resume path keeps the live pty and doesn't need this), the exec command
//  embeds a session name (`tmux new-session -A -s <name>`); preferring the
//  recorded name over the global default means a user who switched sessions
//  in the dashboard lands back on the session they were actually using.
//

import Foundation

@MainActor
enum TmuxGatewaySessionStore {
    private static let defaultsKey = "tmuxLastSessionByConnection"

    /// Stable identity for a connection: "user@host:port".
    static func connectionKey(host: String, port: Int, username: String) -> String {
        "\(username)@\(host):\(port)"
    }

    static func lastSessionName(forConnection key: String) -> String? { value(for: key, in: defaultsKey) }

    /// Record the current session name for a connection. Names that can't be
    /// safely embedded in the single-quoted `sh -c '...'` exec command are
    /// dropped (the reconnect falls back to the global default instead).
    static func setLastSessionName(_ name: String, forConnection key: String) {
        set(TmuxControlModeParser.isEmbeddableSessionName(name) ? name : nil, for: key, in: defaultsKey)
    }

    static func removeLastSessionName(forConnection key: String) { set(nil, for: key, in: defaultsKey) }

    // MARK: - Server

    /// The tmux server a connection last reached, as push routes name it.
    private static let serverDefaultsKey = "tmuxLastServerByConnection"

    static func lastServer(forConnection key: String) -> String? { value(for: key, in: serverDefaultsKey) }

    static func setLastServer(_ identity: String, forConnection key: String) {
        set(identity, for: key, in: serverDefaultsKey)
    }

    // MARK: - Storage

    private static func value(for key: String, in defaultsKey: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String])?[key]
    }

    private static func set(_ value: String?, for key: String, in defaultsKey: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
        guard dict[key] != value else { return }
        dict[key] = value
        UserDefaults.standard.set(dict, forKey: defaultsKey)
    }
}
