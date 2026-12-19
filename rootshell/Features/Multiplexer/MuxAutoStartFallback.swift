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

/// A saved fallback belongs to the surviving PTY. Keep it through autosaves
/// during reconnect, until the transport reports whether it reused that PTY.
nonisolated enum MuxAutoStartFallbackState {
    case none, pendingResume, shell

    var persistedValue: Bool? { self == .none ? nil : true }

    init(saved: Bool? = nil) {
        self = saved == true ? .pendingResume : .none
    }

    mutating func sessionReady(resumed: Bool) {
        if self == .pendingResume { self = resumed ? .shell : .none }
    }
}

/// Look only at startup output. Search before trimming so a long prompt in
/// the same read cannot push the notice out of the window.
nonisolated struct MuxAutoStartFallbackScanner: Sendable {
    private let marker: Data
    private let isMosh: Bool
    private var remaining = 8192
    private var tail = Data()

    init(expected: MultiplexerType, isMosh: Bool = false) {
        self.isMosh = isMosh
        let notice = MuxAutoStart.notice(for: expected)
        // Mosh redraws screen contents and need not preserve the PTY's CRLF.
        marker = Data((isMosh ? notice : "\n\(notice)\r").utf8)
    }

    mutating func consume(_ data: Data) -> Bool {
        guard remaining > 0, !data.isEmpty else { return false }
        let bytes = data.prefix(remaining)
        remaining -= bytes.count
        tail.append(bytes)
        // VTDisplayRenderer positions the cursor before the final cell of
        // a wrapped row. Strip only its CSI row;column H sequences. Retain
        // enough extra bytes for an incomplete cursor move across reads.
        if isMosh, tail.contains(0x1B) {
            let text = String(decoding: tail, as: UTF8.self)
            tail = Data(text.replacingOccurrences(
                of: #"\x1B\[[0-9]{1,5};[0-9]{1,5}H"#, with: "", options: .regularExpression
            ).utf8)
        }
        let found = tail.range(of: marker) != nil
        if found { remaining = 0 }
        let overlap = marker.count - 1 + (isMosh ? 13 : 0)
        tail = remaining > 0 ? Data(tail.suffix(overlap)) : Data()
        return found
    }
}
