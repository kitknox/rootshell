import Foundation

/// A key press decoded from terminal input for the built-in line editors.
nonisolated enum LineEditorKey: Equatable {
    /// A printable or C0 control character, left to the editor to interpret.
    case character(Character)
    case up, down, left, right, home, end, delete
    case wordLeft, wordRight, deleteWordBackward
}

/// Decodes terminal input into line-editor keys, one character at a time.
/// The response pipe can split a sequence across reads, so a CSI or string
/// sequence that has read past its introducer carries into the next chunk.
nonisolated struct LineEditorKeyDecoder {
    private enum State { case ground, escape, csi, ss3, string, stringEscape }

    private var state = State.ground
    /// CSI parameter and intermediate bytes; nil once too long to be a known key.
    private var params: String? = ""
    /// Whether a CSI or string sequence has read past its introducer.
    private var hasBody = false

    mutating func keys(in text: String) -> [LineEditorKey] {
        var keys: [LineEditorKey] = []
        for char in text {
            step(char, into: &keys)
        }
        // A chunk ending on a bare introducer is a key press (Esc, Alt+[, Alt+],
        // Alt+O), not the start of a reply, so it must not eat the next keys.
        switch state {
        case .escape, .ss3: state = .ground
        case .csi, .string: if !hasBody { state = .ground }
        case .ground, .stringEscape: break
        }
        return keys
    }

    private mutating func step(_ char: Character, into keys: inout [LineEditorKey]) {
        let scalar = char.unicodeScalars.first?.value ?? 0
        switch state {
        case .ground:
            if scalar == 0x1B { state = .escape } else { keys.append(.character(char)) }

        case .escape:
            switch char {
            case "\u{1b}": break  // Esc then Esc: the first is a lone key
            case "[": state = .csi; params = ""; hasBody = false
            case "O": state = .ss3
            case "]", "P", "X", "^", "_": state = .string; hasBody = false  // OSC, DCS, SOS, PM, APC
            case "b": state = .ground; keys.append(.wordLeft)
            case "f": state = .ground; keys.append(.wordRight)
            case "\u{7f}": state = .ground; keys.append(.deleteWordBackward)
            default:
                state = .ground
                // A control key after Esc is still that key; other Meta keys are unbound.
                if scalar < 0x20 { keys.append(.character(char)) }
            }

        case .csi, .ss3:
            if scalar == 0x1B {
                state = .escape
            } else if scalar < 0x20 || scalar > 0x7E {
                // Return, Tab and other controls end a sequence and still act.
                state = .ground
                keys.append(.character(char))
            } else if state == .ss3 {
                state = .ground
                if let key = Self.cursorKey(char) { keys.append(key) }
            } else if scalar >= 0x40 {
                state = .ground
                if let key = params.flatMap({ Self.csiKey(params: $0, final: char) }) { keys.append(key) }
            } else {
                hasBody = true
                if let current = params { params = current.count < 4 ? current + String(char) : nil }
            }

        case .string:
            if scalar == 0x07 {
                state = .ground
            } else if scalar == 0x1B {
                state = .stringEscape
            } else if scalar < 0x20 {
                state = .ground
                keys.append(.character(char))
            } else {
                hasBody = true
            }

        case .stringEscape:
            if char == "\\" {
                state = .ground  // ST
            } else {
                state = .escape
                step(char, into: &keys)
            }
        }
    }

    private static func csiKey(params: String, final: Character) -> LineEditorKey? {
        switch (params, final) {
        case ("", _): cursorKey(final)
        case ("1", "~"): .home
        case ("3", "~"): .delete
        case ("4", "~"): .end
        default: nil
        }
    }

    private static func cursorKey(_ final: Character) -> LineEditorKey? {
        switch final {
        case "A": .up
        case "B": .down
        case "C": .right
        case "D": .left
        case "H": .home
        case "F": .end
        default: nil
        }
    }
}

extension Array where Element == LineEditorKey {
    /// Flush printable text before each editing key so it sees all preceding input.
    func forEachInputRun(insert: ([Character]) -> Void, handleKey: (LineEditorKey) -> Void) {
        // A discarded escape sequence may have separated characters that
        // would coalesce if we built a String before the editor sees them.
        var run: [Character] = []
        for key in self {
            if case .character(let char) = key,
               let scalar = char.unicodeScalars.first?.value,
               scalar >= 0x20, scalar != 0x7F, char == " " || !char.isWhitespace {
                run.append(char)
                continue
            }
            if !run.isEmpty {
                insert(run)
                run.removeAll(keepingCapacity: true)
            }
            handleKey(key)
        }
        if !run.isEmpty { insert(run) }
    }
}
