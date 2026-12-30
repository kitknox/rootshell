//
//  SequenceStep.swift
//  rootshell
//
//  The steps of a custom key or swipe: key combinations, text, and what makes
//  a macro of them. KeyMacro spells them out; KeyMacroRunner sends them.
//

import Foundation

// MARK: - SequenceStep

/// One step in a custom key's sequence.
nonisolated indirect enum SequenceStep: Codable, Hashable, Sendable {
    case keyCombo(KeyCombo)
    /// Typed as is; a line break is a Return.
    case text(String)
    /// Sent as one paste, so a program that knows pastes does not run each line.
    case paste(String)
    case insert(Variable)
    case ask(Question)
    case wait(milliseconds: Int)
    /// Another custom key's steps.
    case run(UUID)
    case repeated(SequenceStep, times: Int)

    /// A value read when the macro starts.
    enum Variable: String, Codable, CaseIterable, Hashable, Sendable {
        case clipboard, date, time, timestamp, unixTime, uuid
    }

    /// Asked for when the macro starts. Questions with the same prompt share one answer.
    struct Question: Codable, Hashable, Sendable {
        var prompt: String
        var initial = ""
        /// Hides the answer while it is typed. It is never stored either way.
        var isSecret = false
    }

    static let repeatRange = 1...100
    static let waitRange = 50...60_000

    struct KeyCombo: Codable, Hashable, Sendable {
        var modifiers: Set<KeyModifier>
        var key: ComboKey
    }

    enum KeyModifier: String, Codable, CaseIterable, Hashable, Sendable {
        case ctrl
        case alt
        case shift
        case cmd

        var displayGlyph: String {
            switch self {
            case .ctrl: return "\u{2303}"   // ⌃
            case .alt: return "\u{2325}"    // ⌥
            case .shift: return "\u{21E7}"  // ⇧
            case .cmd: return "\u{2318}"    // ⌘
            }
        }

        var displayName: String {
            switch self {
            case .ctrl: return "Ctrl"
            case .alt: return "Alt"
            case .shift: return "Shift"
            case .cmd: return "Cmd"
            }
        }
    }

    enum ComboKey: Codable, Hashable, Sendable {
        case letter(Character)
        case digit(Character)
        case symbol(Character)
        case special(SpecialKey)

        var displayText: String {
            switch self {
            case .letter(let c): return String(c).uppercased()
            case .digit(let c): return String(c)
            case .symbol(let c): return String(c)
            case .special(let key): return key.displayName
            }
        }

        /// The key as the toolbar's own keys name it.
        var input: String {
            switch self {
            case .letter(let c), .digit(let c), .symbol(let c): return String(c)
            case .special(let key):
                return key.functionNumber.map { "F\($0)" } ?? String(decoding: key.baseData, as: UTF8.self)
            }
        }

        // Custom Codable for Character
        private enum CodingKeys: String, CodingKey {
            case type, value
        }

        private enum CodableType: String, Codable {
            case letter, digit, symbol, special
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .letter(let c):
                try container.encode(CodableType.letter, forKey: .type)
                try container.encode(String(c), forKey: .value)
            case .digit(let c):
                try container.encode(CodableType.digit, forKey: .type)
                try container.encode(String(c), forKey: .value)
            case .symbol(let c):
                try container.encode(CodableType.symbol, forKey: .type)
                try container.encode(String(c), forKey: .value)
            case .special(let key):
                try container.encode(CodableType.special, forKey: .type)
                try container.encode(key, forKey: .value)
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(CodableType.self, forKey: .type)
            switch type {
            case .letter:
                let s = try container.decode(String.self, forKey: .value)
                self = .letter(s.first ?? "a")
            case .digit:
                let s = try container.decode(String.self, forKey: .value)
                self = .digit(s.first ?? "0")
            case .symbol:
                let s = try container.decode(String.self, forKey: .value)
                self = .symbol(s.first ?? "-")
            case .special:
                let key = try container.decode(SpecialKey.self, forKey: .value)
                self = .special(key)
            }
        }
    }

    enum SpecialKey: String, Codable, CaseIterable, Hashable, Sendable {
        case returnKey
        case tab
        case escape
        case space
        case backspace
        case delete
        case arrowUp
        case arrowDown
        case arrowLeft
        case arrowRight
        case home
        case end
        case pageUp
        case pageDown
        case insert
        case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

        /// 1 through 12 for a function key.
        var functionNumber: Int? {
            guard rawValue.first == "f" else { return nil }
            return Int(rawValue.dropFirst())
        }

        /// Keys whose bytes depend on what the terminal is running, even unmodified.
        var isCursorOrFunctionKey: Bool {
            switch self {
            case .returnKey, .tab, .escape, .space, .backspace: false
            default: true
            }
        }

        /// Builds before macros know the keys above only.
        fileprivate var isNew: Bool { self == .insert || functionNumber != nil }

        private static let functionTildeCodes = ["15", "17", "18", "19", "20", "21", "23", "24"]

        var displayName: String {
            switch self {
            case .returnKey: return "Return"
            case .tab: return "Tab"
            case .escape: return "Escape"
            case .space: return "Space"
            case .backspace: return "Backspace"
            case .delete: return "Delete"
            case .arrowUp: return "Arrow Up"
            case .arrowDown: return "Arrow Down"
            case .arrowLeft: return "Arrow Left"
            case .arrowRight: return "Arrow Right"
            case .home: return "Home"
            case .end: return "End"
            case .pageUp: return "Page Up"
            case .pageDown: return "Page Down"
            case .insert: return "Insert"
            default: return rawValue.uppercased()
            }
        }

        var displayGlyph: String {
            switch self {
            case .returnKey: return "\u{23CE}"  // ⏎
            case .tab: return "\u{21E5}"        // ⇥
            case .escape: return "\u{238B}"     // ⎋
            case .space: return "\u{2423}"      // ␣
            case .backspace: return "\u{232B}"  // ⌫
            case .delete: return "\u{2326}"     // ⌦
            case .arrowUp: return "\u{2191}"    // ↑
            case .arrowDown: return "\u{2193}"  // ↓
            case .arrowLeft: return "\u{2190}"  // ←
            case .arrowRight: return "\u{2192}" // →
            case .home: return "Home"
            case .end: return "End"
            case .pageUp: return "PgUp"
            case .pageDown: return "PgDn"
            case .insert: return "Ins"
            default: return rawValue.uppercased()
            }
        }

        /// Base escape sequence for this special key (without modifiers)
        var baseData: Data {
            switch self {
            case .returnKey: return Data([0x0D])
            case .tab: return Data([0x09])
            case .escape: return Data([0x1B])
            case .space: return Data([0x20])
            case .backspace: return Data([0x7F])
            case .delete: return Data([0x1B, 0x5B, 0x33, 0x7E])     // ESC[3~
            case .arrowUp: return Data([0x1B, 0x5B, 0x41])          // ESC[A
            case .arrowDown: return Data([0x1B, 0x5B, 0x42])        // ESC[B
            case .arrowLeft: return Data([0x1B, 0x5B, 0x44])        // ESC[D
            case .arrowRight: return Data([0x1B, 0x5B, 0x43])       // ESC[C
            case .home: return Data([0x1B, 0x5B, 0x48])             // ESC[H
            case .end: return Data([0x1B, 0x5B, 0x46])              // ESC[F
            case .pageUp: return Data([0x1B, 0x5B, 0x35, 0x7E])     // ESC[5~
            case .pageDown: return Data([0x1B, 0x5B, 0x36, 0x7E])   // ESC[6~
            case .f1, .f2, .f3, .f4: return Data("\u{1B}O\(csiCode ?? "")".utf8)
            default: return Data("\u{1B}[\(csiTildeCode ?? "")~".utf8)
            }
        }

        /// CSI parameter code for modified special keys (e.g. ESC[1;2A for Shift+Up)
        /// Returns nil for keys that don't use CSI parameter encoding.
        var csiCode: String? {
            switch self {
            case .arrowUp: return "A"
            case .arrowDown: return "B"
            case .arrowRight: return "C"
            case .arrowLeft: return "D"
            case .home: return "H"
            case .end: return "F"
            case .f1: return "P"
            case .f2: return "Q"
            case .f3: return "R"
            case .f4: return "S"
            default: return nil
            }
        }

        /// CSI tilde code for modified special keys (e.g. ESC[3;2~ for Shift+Delete)
        var csiTildeCode: String? {
            switch self {
            case .delete: return "3"
            case .pageUp: return "5"
            case .pageDown: return "6"
            case .insert: return "2"
            default:
                guard let number = functionNumber, number >= 5 else { return nil }
                return Self.functionTildeCodes[number - 5]
            }
        }
    }

    // MARK: - Terminal Data Generation

    /// What a combo or text step sends; a macro's other steps have no fixed bytes.
    func terminalData() -> Data {
        switch self {
        case .text(let string): return Self.typed(string)
        case .keyCombo(let combo): return combo.terminalData()
        default: return Data()
        }
    }

    /// The custom key this step runs, under any repeat.
    var ranKey: UUID? {
        switch self {
        case .run(let id): return id
        case .repeated(let step, _): return step.ranKey
        default: return nil
        }
    }

    /// Return is what a terminal's Return key sends.
    static func typed(_ text: String) -> Data {
        Data(text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r").utf8)
    }

    /// A step builds before macros can decode.
    private var isBasic: Bool {
        switch self {
        case .text: return true
        case .keyCombo(let combo):
            if case .special(let key) = combo.key { return !key.isNew }
            return true
        default: return false
        }
    }

    /// The steps for the field older builds read. One unknown step there would
    /// lose them every custom key, and half a macro is worse than none.
    static func forOlderBuilds(_ steps: [SequenceStep]) -> [SequenceStep] {
        steps.allSatisfy(\.isBasic) ? steps : []
    }
}

nonisolated extension SequenceStep.KeyCombo {

    var displayText: String {
        let modGlyphs = SequenceStep.KeyModifier.allCases
            .filter { modifiers.contains($0) }
            .map(\.displayGlyph)
        return (modGlyphs + [key.displayText]).joined(separator: "")
    }

    func terminalData() -> Data {
        let hasCtrl = modifiers.contains(.ctrl)
        let hasAlt = modifiers.contains(.alt)
        let hasShift = modifiers.contains(.shift)

        switch key {
        case .letter(let c):
            return letterData(c, ctrl: hasCtrl, alt: hasAlt, shift: hasShift)

        case .digit(let c):
            return characterData(c, ctrl: hasCtrl, alt: hasAlt, shift: hasShift)

        case .symbol(let c):
            return characterData(c, ctrl: hasCtrl, alt: hasAlt, shift: hasShift)

        case .special(let specialKey):
            return specialKeyData(specialKey, ctrl: hasCtrl, alt: hasAlt, shift: hasShift)
        }
    }

    private func letterData(_ char: Character, ctrl: Bool, alt: Bool, shift: Bool) -> Data {
        let lower = char.lowercased().first ?? char
        // Host-parsed or synced keys can carry non-ASCII letters (C-é): no legacy byte, so
        // Ctrl goes out as CSI u like characterData, otherwise as UTF-8. NFC so decomposed é
        // matches precomposed é; a letter with no single code point drops Ctrl.
        guard var byte = lower.asciiValue, (0x61...0x7A).contains(byte) else {
            let text = (shift ? char.uppercased() : String(char)).precomposedStringWithCanonicalMapping
            if ctrl, text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first {
                let modParam = 1 + (alt ? 2 : 0) + 4
                return Data("\u{1B}[\(scalar.value);\(modParam)u".utf8)
            }
            return (alt ? Data([0x1B]) : Data()) + Data(text.utf8)
        }

        if ctrl {
            // Ctrl+letter = letter - 0x60 (e.g. Ctrl+A = 0x01)
            byte = byte - 0x60
        } else if shift {
            // Shift+letter = uppercase
            byte = (char.uppercased().first ?? char).asciiValue ?? byte
        }

        if alt {
            // Alt wraps in ESC prefix
            return Data([0x1B, byte])
        }

        return Data([byte])
    }

    private func characterData(_ char: Character, ctrl: Bool, alt: Bool, shift: Bool) -> Data {
        guard let byte = char.asciiValue else {
            return Data(String(char).utf8)
        }

        var result = byte

        if ctrl {
            // Like Ghostty's legacy encoder: Shift is consumed into the US-shifted character
            // (Ctrl+Shift+- = Ctrl+_ = 0x1F); no control byte means CSI u
            // (Ctrl+Shift+[ = Ctrl+{ = ESC[123;5u).
            let effective = shift ? Self.usShiftedCharacters[char] ?? char : char
            // Fixterms exception: shifted @ is CSI u, not NUL.
            guard !(shift && effective == "@"), let control = Self.legacyControlByte(effective) else {
                let modParam = 1 + (alt ? 2 : 0) + 4
                return Data("\u{1B}[\(effective.asciiValue ?? byte);\(modParam)u".utf8)
            }
            result = control
        } else if shift, let shifted = Self.usShiftedCharacters[char] {
            result = shifted.asciiValue ?? byte
        }

        if alt {
            return Data([0x1B, result])
        }

        return Data([result])
    }

    /// Ctrl byte for a non-letter, matching Ghostty's `ctrlSeq` table plus Ctrl+[ = ESC.
    private static func legacyControlByte(_ char: Character) -> UInt8? {
        switch char {
        case "0", "1", "9": return char.asciiValue
        case "2", "@": return 0x00
        case "3", "[": return 0x1B
        case "4", "\\": return 0x1C
        case "5", "]": return 0x1D
        case "6", "^", "~": return 0x1E
        case "7", "/", "_": return 0x1F
        case "8", "?": return 0x7F
        default: return nil
        }
    }

    /// US-layout Shift mapping for digits and unshifted punctuation.
    private static let usShiftedCharacters: [Character: Character] = [
        "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^",
        "7": "&", "8": "*", "9": "(", "0": ")", "-": "_", "=": "+",
        "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
    ]

    private func specialKeyData(_ key: SequenceStep.SpecialKey, ctrl: Bool, alt: Bool, shift: Bool) -> Data {
        let hasModifiers = ctrl || alt || shift

        guard hasModifiers else {
            return key.baseData
        }

        // Calculate xterm modifier parameter: 1 + (shift?1:0) + (alt?2:0) + (ctrl?4:0)
        var modParam = 1
        if shift { modParam += 1 }
        if alt { modParam += 2 }
        if ctrl { modParam += 4 }

        // CSI letter keys (arrows, home, end): ESC[1;{mod}{letter}
        if let code = key.csiCode {
            return Data("\u{1B}[1;\(modParam)\(code)".utf8)
        }

        // CSI tilde keys (delete, page up/down): ESC[{code};{mod}~
        if let tildeCode = key.csiTildeCode {
            return Data("\u{1B}[\(tildeCode);\(modParam)~".utf8)
        }

        // For return, tab, escape, space, backspace: apply ctrl/alt directly
        switch key {
        case .returnKey:
            if alt { return Data([0x1B, 0x0D]) }
            return Data([0x0D])
        case .tab:
            if shift { return Data([0x1B, 0x5B, 0x5A]) }  // ESC[Z (backtab)
            if alt { return Data([0x1B, 0x09]) }
            return Data([0x09])
        case .escape:
            if alt { return Data([0x1B, 0x1B]) }
            return Data([0x1B])
        case .space:
            if ctrl { return Data(alt ? [0x1B, 0x00] : [0x00]) }
            if alt { return Data([0x1B, 0x20]) }
            return Data([0x20])
        case .backspace:
            if alt { return Data([0x1B, 0x7F]) }
            if ctrl { return Data([0x08]) }
            return Data([0x7F])
        default:
            return key.baseData
        }
    }
}
