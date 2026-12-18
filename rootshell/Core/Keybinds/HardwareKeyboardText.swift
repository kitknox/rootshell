import UIKit

enum HardwareKeyboardModifiers {
    /// nil keeps the OS state; a mod-tap Caps Lock rule supplies the user's
    /// intended toggle state instead of the Caps Lock bit latched by the OS.
    static func applyingCapsLock(_ capsLock: Bool?, to modifiers: UIKeyModifierFlags) -> UIKeyModifierFlags {
        guard let capsLock else { return modifiers }
        var result = modifiers
        if capsLock { result.insert(.alphaShift) } else { result.remove(.alphaShift) }
        return result
    }
}

/// Reconstructs text when a hardware chord's modifiers have been substituted.
/// Use UIKit's layout-resolved base text rather than the physical US key code.
enum HardwareKeyboardText {
    private static let textModifiers: UIKeyModifierFlags = [.command, .control, .alternate, .shift, .alphaShift]

    /// Text supplied to Ghostty for a printable physical key. Control and Alt
    /// belong to the encoder, while Shift, Caps Lock and Command select text
    /// from the keyboard layout. Used for both GCKeyboard presses and repeats.
    static func printableText(
        modifiers: UIKeyModifierFlags,
        fallbackCharacter: Character?,
        translate: (UIKeyModifierFlags) -> String?
    ) -> String? {
        let layoutModifiers = modifiers.intersection([.shift, .alphaShift, .command])
        if let text = translate(layoutModifiers), !text.isEmpty {
            return text.precomposedStringWithCanonicalMapping
        }
        guard let character = fallbackCharacter else { return nil }
        let shift = modifiers.contains(.shift)
        if character.isLetter {
            return shift != modifiers.contains(.alphaShift)
                ? String(character).uppercased() : String(character).lowercased()
        }
        return String(shift ? shiftedCharacter(character) : character)
    }

    static func text(for key: UIKey, modifiers: UIKeyModifierFlags, layoutText: String? = nil) -> String {
        guard key.modifierFlags.intersection(textModifiers) != modifiers.intersection(textModifiers) else {
            return key.characters
        }
        if let layoutText, !layoutText.isEmpty { return layoutText }

        let base = key.charactersIgnoringModifiers
        // Special keys retain their sentinels/control bytes. The key encoder
        // handles those using the effective modifiers, not a text translation.
        guard !base.isEmpty, !base.hasPrefix("UIKeyInput"),
              base.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return key.characters
        }

        let changed = modifiers.symmetricDifference(key.modifierFlags).intersection(textModifiers)
        if changed == .alphaShift {
            // Caps-only compensation changes letter case, not the layout's
            // symbol selection. Keep UIKit's translated symbols (e.g. German
            // Shift+3 is §), including Option compositions and dead keys.
            guard !key.characters.hasPrefix("UIKeyInput") else { return key.characters }
            let uppercase = modifiers.contains(.shift) != modifiers.contains(.alphaShift)
            return key.characters.map { character in
                guard character.isLetter else { return String(character) }
                return uppercase ? String(character).uppercased() : String(character).lowercased()
            }.joined()
        }

        var text = base
        // If Option still belongs to the chord, preserve its layout-specific
        // character when available. Consumed Option must start from the base
        // (e.g. å -> a -> A), never from the original composed character.
        if modifiers.contains(.alternate), key.modifierFlags.contains(.alternate),
           !key.modifierFlags.contains(.control) {
            let caseModifiers: UIKeyModifierFlags = [.shift, .alphaShift]
            if !key.characters.isEmpty,
               modifiers.intersection(caseModifiers) == key.modifierFlags.intersection(caseModifiers) {
                return key.characters
            }
            if !key.characters.isEmpty, key.characters.allSatisfy(\.isLetter) { text = key.characters.lowercased() }
        }

        let shift = modifiers.contains(.shift)
        let uppercase = shift != modifiers.contains(.alphaShift)
        return text.map { character in
            if character.isLetter {
                return uppercase ? String(character).uppercased() : String(character).lowercased()
            }
            return String(shift ? shiftedCharacter(character) : character)
        }.joined()
    }

    /// Fallback when UIKit cannot translate a key with synthetic modifiers.
    /// Catalyst supplies the active layout's translation instead.
    static func shiftedCharacter(_ character: Character) -> Character {
        if character.isLetter { return character.uppercased().first ?? character }
        return usShiftMap[character] ?? character
    }

    /// The US-layout key a shifted symbol sits on (`{` → `[`), or nil.
    static func unshiftedCharacter(_ character: Character) -> Character? {
        usUnshiftMap[character]
    }

    private static let usUnshiftMap = Dictionary(uniqueKeysWithValues: usShiftMap.map { ($1, $0) })

    private static let usShiftMap: [Character: Character] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%",
        "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|",
        ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~"
    ]
}

/// The QWERTY key under a letter that arrived without a key code. A chord
/// from a software keyboard names a key, not text: ⌃с on a Cyrillic layout is
/// ⌃C, as it already is on a hardware keyboard, whose key code says so.
/// Typed text, with or without Shift, stays text. Plain letters are mapped
/// only in shortcut contexts such as a focused list or a key sequence.
nonisolated enum PositionalKeyMap {
    /// Single-key actions in a non-editing view. Never apply to text input.
    static func shortcutKey(for text: String) -> String {
        (latinKey(for: text) ?? text).lowercased()
    }

    /// Whether a key pressed with these modifiers is a chord. Shift alone
    /// types a capital.
    static func isChord(control: Bool, alt: Bool, command: Bool) -> Bool {
        control || alt || command
    }

    /// The key a chord names: `latinKey(for:)` when `modifiers` make the
    /// press a chord, nil when they leave it text.
    static func chordKey(for text: String, modifiers: UIKeyModifierFlags) -> String? {
        isChord(control: modifiers.contains(.control), alt: modifiers.contains(.alternate),
                command: modifiers.contains(.command)) ? latinKey(for: text) : nil
    }

    /// The US key in a Cyrillic letter's position; nil for anything else. A
    /// capital is its key's capital, as a Latin capital would arrive, and the
    /// key itself where that is punctuation: a chord's Shift comes from its
    /// modifiers.
    static func latinKey(for character: Character) -> Character? {
        if let key = keys[character] { return key }
        let lowercased = String(character).lowercased()
        guard lowercased.count == 1, let letter = lowercased.first, letter != character,
              let key = keys[letter] else { return nil }
        return key.isLetter ? String(key).uppercased().first : key
    }

    /// `latinKey(for:)` for text that is exactly one character.
    static func latinKey(for text: String) -> String? {
        guard text.count == 1, let character = text.first else { return nil }
        return latinKey(for: character).map(String.init)
    }

    /// Apple's Ukrainian – PC and Russian – PC layouts against US, key for
    /// key. The two share every key they both use: і, ї and є sit where
    /// Russian has ы, ъ and э, and ґ where it has ё. Their apostrophe is not
    /// a letter and stays text.
    private static let keys: [Character: Character] = {
        let rows = [
            ("йцукенгшщзхъ", "qwertyuiop[]"),
            ("фывапролджэ", "asdfghjkl;'"),
            ("ячсмитьбю", "zxcvbnm,."),
            ("іїєёґ", "s]'``")
        ]
        var keys: [Character: Character] = [:]
        for (letters, row) in rows {
            for (letter, key) in zip(letters, row) { keys[letter] = key }
        }
        return keys
    }()
}
