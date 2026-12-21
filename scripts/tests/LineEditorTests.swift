// Run with swiftc -parse-as-library rootshell/Core/Shell/{CursorTracker,LineEditor,LineEditorKey}.swift scripts/tests/LineEditorTests.swift -o /tmp/line-editor-tests && /tmp/line-editor-tests
import Foundation

// Editing tests don't need GhosttyKit's display width tables.
nonisolated enum DisplayWidth {
    static func width(of char: Character) -> Int { 1 }
}

@main
struct LineEditorTests {
    @MainActor
    static func main() {
        var decoder = LineEditorKeyDecoder()
        let editor = LineEditor()
        var runs = 0
        func input(_ text: String) {
            decoder.keys(in: text).forEachInputRun { run in
                runs += 1
                editor.insertInputRun(run)
            } handleKey: { key in
                switch key {
                case .left: editor.moveCursorLeft()
                case .character("\u{7f}"): editor.deleteBackward()
                case .character("\r"): precondition(editor.consume() == "a界b")
                default: preconditionFailure("Unexpected key \(key)")
                }
            }
        }

        let paste = String(repeating: "x", count: 32_000)
        editor.setBuffer("echo ")
        input(paste)
        precondition(runs == 1 && editor.isCursorAtEnd)
        precondition(editor.consume() == "echo " + paste)

        input("ab\u{1b}[D🙂\u{7f}界\rnext line")
        precondition(runs == 5 && editor.consume() == "next line")

        input("e")
        input("\u{301}")
        precondition(editor.cursorPosition == 1 && editor.isCursorAtEnd)
        editor.deleteBackward()
        precondition(editor.buffer.isEmpty)

        // Ignoring SGR must not join the two decoded characters before editing.
        editor.setBuffer("💻!")
        editor.moveCursorToStart()
        input("👩\u{200D}\u{1B}[0m🔧")
        precondition(editor.lineWithCursor == "👩‍💻🔧│!")

        for chunks in [["\u{200D}x"], ["\u{200D}", "x"]] {
            editor.setBuffer("👩💻!")
            editor.moveCursorLeft(count: 2)
            for chunk in chunks { input(chunk) }
            precondition(editor.lineWithCursor == "👩‍💻x│!")
        }

        editor.setBuffer("👩💻!")
        precondition(!editor.moveCursorRight())
        editor.moveCursorLeft(count: 2)
        editor.insertText("\u{200d}")
        precondition(editor.lineWithCursor == "👩‍💻│!")
        editor.deleteBackward()
        precondition(editor.lineWithCursor == "│!")

        editor.setBuffer("🇺x🇸!")
        editor.moveCursorLeft(count: 2)
        editor.deleteBackward()
        precondition(editor.lineWithCursor == "🇺🇸│!")
        editor.replaceText(in: 0..<1, with: "hello 世界")
        editor.deleteWordBackward()
        precondition(editor.lineWithCursor == "hello │!")
        editor.deleteForward(count: 100)
        precondition(editor.consume() == "hello ")
    }
}
