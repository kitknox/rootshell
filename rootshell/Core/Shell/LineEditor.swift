import Foundation

/// A line editor that provides readline-like functionality for command-line input
@MainActor
class LineEditor {
    // MARK: - Properties

    /// Current input buffer
    private(set) var buffer: String = ""

    private var cursor = "".startIndex

    /// Character offset for drawing and completion APIs.
    var cursorPosition: Int { buffer.distance(from: buffer.startIndex, to: cursor) }
    var isCursorAtEnd: Bool { cursor == buffer.endIndex }

    /// Search mode state
    private var searchMode: Bool = false
    private var searchBuffer: String = ""

    // MARK: - Computed Properties

    /// Text before cursor
    var textBeforeCursor: String {
        String(buffer[..<cursor])
    }

    /// Text after cursor
    var textAfterCursor: String {
        String(buffer[cursor...])
    }

    /// Current line with cursor indicator
    var lineWithCursor: String {
        let before = textBeforeCursor
        let after = textAfterCursor
        return before + "│" + after  // Using │ to show cursor position
    }

    // MARK: - Terminal Drawing

    // The cursor model above is character-based (correct for editing — moving one
    // grapheme at a time). The terminal positions the cursor in display cells:
    // CJK and most emoji occupy 2 cells but count as 1 Character. Every prompt
    // that owns a LineEditor draws through here, and the editor remembers what it
    // drew so the next redraw can rewind to the input's first row at any width.

    /// What the last draw left on screen.
    private(set) var drawn = CursorTracker.DrawnInput()

    private static func measure(_ text: String, prefixWidth: Int, cursorIndex: Int) -> CursorTracker.DrawnInput {
        CursorTracker.DrawnInput(
            prefixWidth: prefixWidth,
            cells: text.map { $0.isNewline ? CursorTracker.lineBreak : DisplayWidth.width(of: $0) },
            cursorIndex: cursorIndex
        )
    }

    /// A bare prompt was printed; the cursor sits right after it.
    func promptDrawn(prefixWidth: Int) {
        drawn = CursorTracker.DrawnInput(prefixWidth: prefixWidth)
    }

    /// Whether the screen shows the current buffer, cursor, and `ghostText`.
    func isDrawn(ghostText: String = "") -> Bool {
        Self.measure(buffer + ghostText, prefixWidth: drawn.prefixWidth, cursorIndex: cursorPosition) == drawn
    }

    /// Buffer, dimmed ghost text, and cursor placement, for a cursor sitting
    /// right after a prompt of `prefixWidth` cells.
    func drawTail(prefixWidth: Int, ghostText: String = "", terminalWidth: Int) -> String {
        drawn = Self.measure(buffer + ghostText, prefixWidth: prefixWidth, cursorIndex: cursorPosition)

        // A recalled multi-line command starts each of its lines at column 0.
        var out = buffer.replacingOccurrences(of: "\n", with: "\r\n")
        if !ghostText.isEmpty {
            out += "\u{1b}[2;90m" + ghostText + "\u{1b}[0m"  // Dim gray, then reset
        }
        return out + drawn.layout(terminalWidth: terminalWidth).cursorMove
    }

    /// Rewinds to the input's first row, clears to the end of the display, and
    /// draws `prefix` and the input again.
    func redraw(prefix: String, prefixWidth: Int, ghostText: String = "", terminalWidth: Int) -> String {
        let rewind = drawn.layout(terminalWidth: terminalWidth).rewind
        return rewind + "\u{1b}[J" + prefix
            + drawTail(prefixWidth: prefixWidth, ghostText: ghostText, terminalWidth: terminalWidth)
    }

    /// Moves the cursor to the last drawn row, so a following newline lands
    /// below the whole input, and forgets the draw. `drawn` is what was left
    /// behind on screen.
    func stepPastDrawn(terminalWidth: Int) -> (sequence: String, drawn: CursorTracker.DrawnInput) {
        let left = drawn
        drawn = CursorTracker.DrawnInput()
        return (left.layout(terminalWidth: terminalWidth).stepPast, left)
    }

    // MARK: - Initialization

    init() {}

    // MARK: - Buffer Management

    /// Set the buffer content (used for history navigation)
    func setBuffer(_ text: String) {
        buffer = text
        cursor = buffer.endIndex
    }

    /// Clear the buffer
    func clear() {
        buffer = ""
        cursor = buffer.startIndex
    }

    /// Get current buffer and clear
    func consume() -> String {
        let result = buffer
        clear()
        return result
    }

    // MARK: - Cursor Movement

    /// Move cursor left by count characters
    @discardableResult
    func moveCursorLeft(count: Int = 1) -> Bool {
        guard count > 0 else { return false }
        return moveCursor(to: buffer.index(cursor, offsetBy: -count, limitedBy: buffer.startIndex) ?? buffer.startIndex)
    }

    /// Move cursor right by count characters
    @discardableResult
    func moveCursorRight(count: Int = 1) -> Bool {
        guard count > 0 else { return false }
        return moveCursor(to: buffer.index(cursor, offsetBy: count, limitedBy: buffer.endIndex) ?? buffer.endIndex)
    }

    /// Move cursor to beginning of line
    @discardableResult
    func moveCursorToStart() -> Bool {
        moveCursor(to: buffer.startIndex)
    }

    /// Move cursor to end of line
    @discardableResult
    func moveCursorToEnd() -> Bool {
        moveCursor(to: buffer.endIndex)
    }

    /// Move cursor to previous word
    @discardableResult
    func moveCursorToPreviousWord() -> Bool {
        guard cursor != buffer.startIndex else { return false }

        // Skip whitespace before the cursor, then the word itself
        var i = cursor
        while i > buffer.startIndex, buffer[buffer.index(before: i)].isWhitespace {
            i = buffer.index(before: i)
        }
        while i > buffer.startIndex, !buffer[buffer.index(before: i)].isWhitespace {
            i = buffer.index(before: i)
        }
        return moveCursor(to: i)
    }

    /// Move cursor to next word
    @discardableResult
    func moveCursorToNextWord() -> Bool {
        guard !isCursorAtEnd else { return false }

        // Skip the current word, then the whitespace after it
        var i = cursor
        while i < buffer.endIndex, !buffer[i].isWhitespace {
            i = buffer.index(after: i)
        }
        while i < buffer.endIndex, buffer[i].isWhitespace {
            i = buffer.index(after: i)
        }
        return moveCursor(to: i)
    }

    private func moveCursor(to i: String.Index) -> Bool {
        guard i != cursor else { return false }
        cursor = i
        return true
    }

    // MARK: - Index Helpers

    /// Mutating a String invalidates its indices. Recover the insertion point by
    /// byte offset, advancing past a grapheme if the edit joined its two sides.
    private func replace(_ range: Range<String.Index>, with text: String) {
        let endUTF8 = buffer.utf8.distance(from: buffer.startIndex, to: range.lowerBound) + text.utf8.count
        buffer.replaceSubrange(range, with: text)
        if endUTF8 == buffer.utf8.count {
            cursor = buffer.endIndex
        } else {
            let end = buffer.utf8.index(buffer.startIndex, offsetBy: endUTF8)
            cursor = String.Index(end, within: buffer)
                ?? buffer.index(buffer.startIndex, offsetBy: buffer[..<end].count)
        }
    }

    // MARK: - Text Insertion

    /// A typed character can join the grapheme to its right, moving the cursor
    /// past it before the next character arrives. Preserve that order for Unicode
    /// edits while batching appends and printable ASCII before ASCII.
    func insertInputRun(_ run: [Character]) {
        if isCursorAtEnd || (buffer.utf8[cursor] < 0x80 && run.allSatisfy(\.isASCII)) {
            insertText(String(run))
        } else {
            for character in run {
                insertText(String(character))
            }
        }
    }

    /// Insert text at cursor position
    @discardableResult
    func insertText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }

        replace(cursor..<cursor, with: text)
        return true
    }

    // MARK: - Text Deletion

    /// Delete character before cursor (backspace)
    @discardableResult
    func deleteBackward(count: Int = 1) -> Bool {
        guard count > 0, cursor != buffer.startIndex else { return false }

        let start = buffer.index(cursor, offsetBy: -count, limitedBy: buffer.startIndex) ?? buffer.startIndex
        replace(start..<cursor, with: "")
        return true
    }

    /// Delete character at cursor (delete key)
    @discardableResult
    func deleteForward(count: Int = 1) -> Bool {
        guard count > 0, !isCursorAtEnd else { return false }

        let end = buffer.index(cursor, offsetBy: count, limitedBy: buffer.endIndex) ?? buffer.endIndex
        replace(cursor..<end, with: "")
        return true
    }

    /// Delete from cursor to end of line (Ctrl-K)
    @discardableResult
    func deleteToEnd() -> Bool {
        guard !isCursorAtEnd else { return false }

        replace(cursor..<buffer.endIndex, with: "")
        return true
    }

    /// Delete from start to cursor (Ctrl-U)
    @discardableResult
    func deleteToStart() -> Bool {
        guard cursor != buffer.startIndex else { return false }

        replace(buffer.startIndex..<cursor, with: "")
        return true
    }

    /// Delete entire line
    @discardableResult
    func deleteLine() -> Bool {
        guard !buffer.isEmpty else { return false }

        clear()
        return true
    }

    /// Delete word before cursor (Ctrl-W)
    @discardableResult
    func deleteWordBackward() -> Bool {
        guard cursor != buffer.startIndex else { return false }

        let end = cursor
        moveCursorToPreviousWord()
        replace(cursor..<end, with: "")
        return true
    }

    // MARK: - Completion Support

    /// Replace text in range (used for completion)
    func replaceText(in range: Range<Int>, with text: String) {
        guard range.lowerBound >= 0,
              let start = buffer.index(buffer.startIndex, offsetBy: range.lowerBound, limitedBy: buffer.endIndex),
              let end = buffer.index(start, offsetBy: range.count, limitedBy: buffer.endIndex) else {
            return
        }
        replace(start..<end, with: text)
    }
}
