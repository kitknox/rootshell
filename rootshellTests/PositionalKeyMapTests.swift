import XCTest

final class PositionalKeyMapTests: XCTestCase {
    /// What UCKeyTranslate reports for Apple's Ukrainian – PC and Russian – PC
    /// layouts against US, row by row.
    private static let layouts: [[(letters: String, keys: String)]] = [
        [("йцукенгшщзхї", "qwertyuiop[]"), ("фівапролджє", "asdfghjkl;'"), ("ячсмитьбю", "zxcvbnm,."), ("ґ", "`")],
        [("йцукенгшщзхъ", "qwertyuiop[]"), ("фывапролджэ", "asdfghjkl;'"), ("ячсмитьбю", "zxcvbnm,."), ("ё", "`")]
    ]

    func testListShortcutsUseTheSameKeysAcrossLayouts() {
        for (input, key) in [("j", "j"), ("K", "k"), ("о", "j"), ("Л", "k"), ("к", "r"), ("", "")] {
            XCTAssertEqual(PositionalKeyMap.shortcutKey(for: input), key)
        }
    }

    func testCyrillicLettersMapToTheirQWERTYKeys() {
        for layout in Self.layouts {
            var seen = Set<Character>()
            for (letters, keys) in layout {
                XCTAssertEqual(letters.count, keys.count)
                for (letter, key) in zip(letters, keys) {
                    XCTAssertEqual(PositionalKeyMap.latinKey(for: letter), key, "\(letter)")
                    XCTAssertTrue(seen.insert(key).inserted, "\(letter) shares \(key)")
                }
            }
        }
    }

    func testCapitalsKeepTheirKey() {
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "С" as Character), "C")
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "Ф" as Character), "A")
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "І" as Character), "S")
        // Punctuation has no capital: Shift comes from the chord's modifiers.
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "Х" as Character), "[")
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "Ї" as Character), "]")
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "Ґ" as Character), "`")
    }

    func testEverythingElseStaysText() {
        for text in ["c", "C", "1", "[", " ", "é", "ß", "ı", "'", "’", "ʼ", "\r", "\u{1b}"] {
            XCTAssertNil(PositionalKeyMap.latinKey(for: text), text)
        }
        XCTAssertNil(PositionalKeyMap.latinKey(for: ""))
        XCTAssertNil(PositionalKeyMap.latinKey(for: "сс"))
        XCTAssertEqual(PositionalKeyMap.latinKey(for: "с"), "c")
    }

    func testOnlyAChordNamesAKey() {
        XCTAssertEqual(PositionalKeyMap.chordKey(for: "с", modifiers: .control), "c")
        XCTAssertEqual(PositionalKeyMap.chordKey(for: "ф", modifiers: .alternate), "a")
        XCTAssertEqual(PositionalKeyMap.chordKey(for: "с", modifiers: .command), "c")
        XCTAssertEqual(PositionalKeyMap.chordKey(for: "С", modifiers: [.control, .shift]), "C")
        XCTAssertEqual(PositionalKeyMap.chordKey(for: "х", modifiers: [.command, .alternate]), "[")
        // Typed text stays text, with Shift or Caps Lock too.
        XCTAssertNil(PositionalKeyMap.chordKey(for: "с", modifiers: []))
        XCTAssertNil(PositionalKeyMap.chordKey(for: "С", modifiers: .shift))
        XCTAssertNil(PositionalKeyMap.chordKey(for: "С", modifiers: [.shift, .alphaShift]))
        // A Latin letter is its own key, and text is not one key.
        XCTAssertNil(PositionalKeyMap.chordKey(for: "c", modifiers: .control))
        XCTAssertNil(PositionalKeyMap.chordKey(for: "сс", modifiers: .control))
        XCTAssertFalse(PositionalKeyMap.isChord(control: false, alt: false, command: false))
        for (control, alt, command) in [(true, false, false), (false, true, false), (false, false, true)] {
            XCTAssertTrue(PositionalKeyMap.isChord(control: control, alt: alt, command: command))
        }
    }

    func testChordsResolveLikeTheirQWERTYKeys() {
        func key(_ letter: String) -> KeyCode? {
            PositionalKeyMap.latinKey(for: letter).flatMap(KeyCode.init(uiKeyInput:))
        }
        // Control-с interrupts, Control-х is Escape.
        XCTAssertEqual(key("с")?.controlCharacterByte, 3)
        XCTAssertEqual(key("С")?.controlCharacterByte, 3)
        XCTAssertEqual(key("х")?.controlCharacterByte, 27)
        // Command-с is the shortcut on C, and Option-ф sends the a of ESC a.
        XCTAssertEqual(key("с"), .c)
        XCTAssertEqual(key("ф"), .a)
        XCTAssertEqual(key("ж"), .semicolon)
        XCTAssertEqual(key("ґ"), .grave)
    }
}
