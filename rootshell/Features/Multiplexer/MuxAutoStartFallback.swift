import Foundation

/// Only built-in auto-start commands can report a missing binary. Keep the
/// expected notice with the command so a custom command cannot arm the scanner.
nonisolated struct MuxAutoStart: Sendable {
    let command: String
    let fallback: MultiplexerType?

    init(custom: String) {
        command = custom
        fallback = nil
    }

    static func tmux(sessionName: String, controlMode: Bool) -> Self {
        let cc = controlMode ? "-CC " : ""
        return Self(.tmux, exec: "exec tmux \(cc)new-session -A -s \(LoginShellCommand.doubleQuoted(sessionName))")
    }

    static func herdr(sessionName: String?) -> Self {
        let arg = sessionName.map { " --session " + LoginShellCommand.doubleQuoted($0) } ?? ""
        return Self(.herdr, exec: "exec herdr\(arg)")
    }

    static func zmx(sessionName: String) -> Self {
        // Listed names already contain any configured session prefix.
        Self(.zmx, exec: "ZMX_SESSION_PREFIX= exec zmx attach \(LoginShellCommand.doubleQuoted(sessionName))")
    }

    private init(_ type: MultiplexerType, exec: String) {
        fallback = type
        // An installed program that exits with an error owns its own diagnostics.
        command = LoginShellCommand.runInPOSIXShell(
            LoginShellCommand.pathPrefix
                + "if command -v \(type.rawValue) >/dev/null 2>&1; then \(exec); "
                + "else printf \"\\r\\n\(Self.notice(for: type))\\r\\n\"; exec \"${SHELL:-/bin/sh}\"; fi"
        )
    }

    fileprivate static func notice(for type: MultiplexerType) -> String {
        "rootshell: \(type.rawValue) not found. Starting a shell."
    }
}

/// Look only at startup output. Search before trimming so a long prompt in
/// the same read cannot push the notice out of the window.
nonisolated struct MuxAutoStartFallbackScanner: Sendable {
    private let marker: Data
    private var remaining = 8192
    private var tail = Data()

    init(expected: MultiplexerType, isMosh: Bool = false) {
        let notice = MuxAutoStart.notice(for: expected)
        // Mosh redraws screen contents and need not preserve the PTY's CRLF.
        marker = Data((isMosh ? notice : "\n\(notice)\r").utf8)
    }

    mutating func consume(_ data: Data) -> Bool {
        guard remaining > 0, !data.isEmpty else { return false }
        let bytes = data.prefix(remaining)
        remaining -= bytes.count
        tail.append(bytes)
        let found = tail.range(of: marker) != nil
        if found { remaining = 0 }
        tail = remaining > 0 ? Data(tail.suffix(marker.count - 1)) : Data()
        return found
    }
}
