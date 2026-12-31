#if !targetEnvironment(macCatalyst)

import Foundation

/// Styled terminal output builder for git commands.
/// Accumulates text and flushes to an output callback.
struct GitOutput: @unchecked Sendable {
    private var buffer: String = ""
    let write: @Sendable (String) -> Void

    init(write: @escaping @Sendable (String) -> Void) {
        self.write = write
    }

    /// Append a line (with \r\n terminal line ending).
    mutating func line(_ text: String = "") {
        buffer.append(text)
        buffer.append("\r\n")
    }

    /// Append styled (colored) text without a newline.
    mutating func styled(_ color: TerminalStyle.Color, _ text: String) {
        buffer.append(GitStyle.fg(color, text))
    }

    /// Append bold+colored text without a newline.
    mutating func boldStyled(_ color: TerminalStyle.Color, _ text: String) {
        buffer.append(GitStyle.boldFg(color, text))
    }

    /// Append a Nerd Font icon with color, followed by a space.
    mutating func icon(_ icon: String, color: TerminalStyle.Color) {
        buffer.append(GitStyle.fg(color, icon))
        buffer.append(" ")
    }

    /// Append raw text without formatting.
    mutating func raw(_ text: String) {
        buffer.append(text)
    }

    /// Flush accumulated buffer to the output callback and clear.
    mutating func flush() {
        guard !buffer.isEmpty else { return }
        write(buffer)
        buffer = ""
    }

    /// Flushes once enough has built up, so a long listing is not held whole.
    mutating func flushIfLarge() {
        if buffer.utf8.count >= 64 * 1024 { flush() }
    }

    /// Write text directly without buffering.
    func writeDirect(_ text: String) {
        write(text)
    }

    /// Runs `body` against a scratch output and returns what it wrote with
    /// "\n" line endings, and without colour unless `stripStyle` is false.
    static func capture(stripStyle: Bool = true, _ body: (inout GitOutput) throws -> Void) rethrows -> String {
        final class Box: @unchecked Sendable { var text = "" }
        let box = Box()
        var out = GitOutput(write: { box.text += $0 })
        try body(&out)
        out.flush()
        var text = box.text.replacingOccurrences(of: "\r\n", with: "\n")
        if stripStyle {
            text = text.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression)
        }
        return text
    }
}

/// Quotes a value as a string literal of the language that will evaluate it.
enum GitQuoting: String, CaseIterable {
    case shell, perl, python, tcl

    func quote(_ text: String) -> String {
        let delimiter: Unicode.Scalar = self == .tcl ? "\"" : "'"
        var result = String.UnicodeScalarView()
        result.append(delimiter)
        // By scalar: as a Character, a quote followed by a combining mark is not "'".
        for scalar in text.unicodeScalars {
            if let escaped = escape(scalar) {
                result.append(contentsOf: escaped.unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        result.append(delimiter)
        return String(result)
    }

    private func escape(_ scalar: Unicode.Scalar) -> String? {
        switch (self, scalar) {
        case (.shell, "'"), (.shell, "!"): return "'\\\(scalar)'"
        case (.perl, "'"), (.perl, "\\"), (.python, "'"), (.python, "\\"): return "\\\(scalar)"
        case (.python, "\n"), (.tcl, "\n"): return "\\n"
        case (.tcl, "["), (.tcl, "]"), (.tcl, "{"), (.tcl, "}"), (.tcl, "$"), (.tcl, "\\"), (.tcl, "\""):
            return "\\\(scalar)"
        case (.tcl, "\u{0C}"): return "\\f"
        case (.python, "\r"), (.tcl, "\r"): return "\\r"
        case (.tcl, "\t"): return "\\t"
        case (.tcl, "\u{0B}"): return "\\v"
        default: return nil
        }
    }
}

/// The diagnostic stream (stderr) of the git subcommand running on this
/// thread. Lets a command keep hints and errors out of piped stdout.
nonisolated enum GitDiagnostics {
    private static let key = "com.rootshell.git.diagnostics"
    private static let closedKey = "com.rootshell.git.outputClosed"
    private static let terminalKey = "com.rootshell.git.terminal"

    /// Set once a write to stdout fails (the pager quit); long walks stop then.
    static var isOutputClosed: Bool {
        get { Thread.current.threadDictionary[closedKey] as? Bool ?? false }
        set { Thread.current.threadDictionary[closedKey] = newValue }
    }

    private static let directoryKey = "com.rootshell.git.workingDirectory"

    /// The shell directory of the running command, for commands whose entry
    /// point does not receive it.
    static var workingDirectory: String? {
        get { Thread.current.threadDictionary[directoryKey] as? String }
        set { Thread.current.threadDictionary[directoryKey] = newValue }
    }

    private static let rawKey = "com.rootshell.git.rawOutput"

    /// Byte-exact stdout for file contents, when the caller provides one.
    static func installRaw(_ write: (@Sendable (UnsafeRawBufferPointer) -> Void)?) {
        Thread.current.threadDictionary[rawKey] = write.map(RawBox.init)
    }

    /// Writes object contents untouched. Without a raw stream the bytes go
    /// through `fallback` as text with terminal line endings.
    static func writeRaw(_ bytes: UnsafeRawBufferPointer, fallback: (String) -> Void) {
        if let box = Thread.current.threadDictionary[rawKey] as? RawBox {
            box.write(bytes)
        } else {
            let text = String(decoding: bytes, as: UTF8.self)
            fallback(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n"))
        }
    }

    private nonisolated final class RawBox {
        let write: @Sendable (UnsafeRawBufferPointer) -> Void
        init(_ write: @escaping @Sendable (UnsafeRawBufferPointer) -> Void) { self.write = write }
    }

    /// Whether stdout is the terminal, for defaults git ties to a tty.
    static var isTerminal: Bool {
        get { Thread.current.threadDictionary[terminalKey] as? Bool ?? true }
        set { Thread.current.threadDictionary[terminalKey] = newValue }
    }

    static func install(_ write: (@Sendable (String) -> Void)?) {
        Thread.current.threadDictionary[key] = write.map(OutputBox.init)
    }

    /// Writes `text` to stderr, or to `fallback` outside a dispatched command.
    static func write(_ text: String, fallback: (String) -> Void) {
        if let box = Thread.current.threadDictionary[key] as? OutputBox {
            box.write(text)
        } else {
            fallback(text)
        }
    }
}

#endif
