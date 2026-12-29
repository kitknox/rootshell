#if !targetEnvironment(macCatalyst)
import Foundation
import UIKit
import XCTest
@testable import rootshell

/// `Ghostty.Shell.escape` quotes paths that are dropped, pasted or inserted
/// into a terminal. These parse the escaped text with the local shell.
final class ShellEscapeTests: XCTestCase {
    private func directory() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func argv(_ line: String) throws -> [String] {
        let parser = ShellParser(tokenizer: ShellTokenizer(source: line))
        guard case .simple(let command) = try parser.parse() else {
            XCTFail("Expected a single simple command for \(line.debugDescription)")
            return []
        }
        return try XCTUnwrap(interpreter().expandSimpleCommandArgv(command))
    }

    private func interpreter() -> ShellInterpreter {
        let environment = ShellEnvironment(sessionID: UUID(), allowProcessEnvWrites: false)
        environment.setVariable("HOME", value: "expanded")
        environment.setVariable("IFS", value: " \t\n")
        return ShellInterpreter(
            environment: environment, cancellationToken: CancellationToken(),
            executeExternal: { _ in XCTFail("Unexpected external command"); return 127 },
            writeOutput: { _ in }, readLine: { _, _ in nil }
        )
    }

    func testSpecialCharactersStayOneLiteralWord() throws {
        let names = ["with spaces", "a'b", "a\"b", "$HOME", "`id`", "$(id)", "a;b", "a|b", "a&b",
                     "a>b", "(a)", "{a,b}", "a\\b", "!a", "#a", "café", "👩‍💻"]
        for name in names {
            let line = try "cat " + Ghostty.Shell.escape(name)
            XCTAssertEqual(try argv(line), ["cat", name], line.debugDescription)
        }
    }

    /// A Swift Character comparison misses a quote or operator followed by a
    /// combining mark, while a shell still sees the bare quote or operator.
    func testSpecialCharacterBeforeCombiningMarkIsEscaped() throws {
        let specials = ["'", "\"", ";", "|", "&", "$", "`", "\\", " ", "(", ">", "#"]
        for special in specials {
            let name = "a" + special + "\u{301}b"
            let escaped = try Ghostty.Shell.escape(name)
            XCTAssertTrue(escaped.unicodeScalars.starts(with: ("a\\" + special).unicodeScalars),
                          escaped.debugDescription)
            XCTAssertEqual(try argv("cat " + escaped), ["cat", name], escaped.debugDescription)
        }
    }

    func testRejectsEveryControlScalar() {
        for value in Array(0...31) + Array(127...159) {
            let control = String(Unicode.Scalar(value)!)
            XCTAssertThrowsError(try Ghostty.Shell.escape("a" + control + "\u{301}b")) {
                XCTAssertTrue($0 is Ghostty.Shell.InsertionError)
            }
        }
    }

    func testShellMarkersNeverReachTheTerminal() throws {
        let markers = [
            ShellTokenizer.singleQuoteStart, ShellTokenizer.singleQuoteEnd,
            ShellTokenizer.doubleQuoteStart, ShellTokenizer.doubleQuoteEnd,
            ShellTokenizer.fieldSeparator, ShellTokenizer.emptyAtMarker,
        ]
        for marker in markers {
            XCTAssertThrowsError(try Ghostty.Shell.escape("a\(marker)b"))
        }
        // Adjacent private-use scalars are ordinary file name characters.
        XCTAssertEqual(try Ghostty.Shell.escape("a\u{E000}\u{E007}"), "a\u{E000}\u{E007}")
    }

    func testRejectsWholeSelectionInsteadOfMatchingSiblings() throws {
        let root = try directory()
        let files = ["report 1.txt", "report\t1.txt", "report-1.txt", "report?1.txt"].map {
            root.appending(path: $0)
        }
        for file in files { try Data().write(to: file) }
        XCTAssertThrowsError(try Ghostty.Shell.pasteText(for: files))
        XCTAssertThrowsError(try Ghostty.Shell.pasteText(for: [files[1]]))

        // An actual question mark must still name only that file.
        let safe = [files[0], files[3]]
        let text = try Ghostty.Shell.pasteText(for: safe)
        XCTAssertEqual(try argv("cat " + text), ["cat"] + safe.map(\.path))
    }

    func testRedirectionNeverUsesASubstitutedPath() throws {
        let root = try directory()
        let sibling = root.appending(path: "notes?1.txt")
        let original = Data("keep".utf8)
        try original.write(to: sibling)
        func redirect(to file: URL) throws -> Int32 {
            let line = try "echo hello > " + Ghostty.Shell.escape(file.path)
            let command = try ShellParser(tokenizer: ShellTokenizer(source: line)).parse()
            return try interpreter().execute(command)
        }
        XCTAssertThrowsError(try redirect(to: root.appending(path: "notes\n1.txt"))) {
            XCTAssertTrue($0 is Ghostty.Shell.InsertionError)
        }
        XCTAssertEqual(try Data(contentsOf: sibling), original)
        XCTAssertEqual(try redirect(to: sibling), 0)
        XCTAssertEqual(try Data(contentsOf: sibling), Data("hello\n".utf8))
    }

    func testClipboardTransformReportsUnsupportedText() throws {
        let transform = try XCTUnwrap(ClipboardTransformCatalog.all.first { $0.id == "shell.escape" })
        XCTAssertEqual(try transform.apply("a? b", nil), "a\\?\\ b")
        for text in ["a\tb", "one\ntwo", "path\n", "path\r\n", "a\u{E001}b"] {
            XCTAssertThrowsError(try transform.apply(text, nil)) {
                XCTAssertTrue($0 is Ghostty.Shell.InsertionError)
            }
        }
    }

    @MainActor
    func testRejectedFileURLDoesNotFallBackToPlainText() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let file = URL(fileURLWithPath: "/tmp/notes\t1.txt")
        board.items = [["public.file-url": file, "public.utf8-plain-text": "fallback"]]
        XCTAssertThrowsError(try board.getOpinionatedStringContents())
        XCTAssertThrowsError(try board.ghosttyData(forMime: "text/plain"))
        XCTAssertEqual(try board.ghosttyData(forMime: "text/uri-list"), Data((file.absoluteString + "\r\n").utf8))

        board.string = "plain\ntext"
        XCTAssertEqual(try board.getOpinionatedStringContents(), "plain\ntext")
    }

    @MainActor
    func testGhosttyDistinguishesRejectionFromUnavailableData() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let empty = Ghostty.App.readPasteboard(board, mimes: ["text/plain"], list: false)
        guard case .unavailable = empty else {
            return XCTFail("An empty pasteboard should allow the binding to pass through")
        }
        let reply = try XCTUnwrap(empty.approvedReply)
        XCTAssertTrue(reply.contents.isEmpty)
        XCTAssertTrue(reply.types.isEmpty)
        board.url = URL(fileURLWithPath: "/tmp/notes\t1.txt")
        let rejected = Ghostty.App.readPasteboard(board, mimes: ["text/plain"], list: false)
        guard case .rejectedPath = rejected else {
            return XCTFail("A rejected paste must consume the binding")
        }
        XCTAssertNil(rejected.approvedReply)
        let formats = ["text/plain", "text/uri-list"]
        guard case .available(let contents, _) = Ghostty.App.readPasteboard(board, mimes: formats, list: false) else {
            return XCTFail("The URI list should still be available")
        }
        XCTAssertEqual(contents.map(\.mime), ["text/uri-list"])
    }

    @MainActor
    func testCombinedReadAndListOmitsRejectedRepresentation() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.url = URL(fileURLWithPath: "/tmp/notes\t1.txt")
        let listing = try XCTUnwrap(Ghostty.App.readPasteboard(board, mimes: [], list: true).approvedReply)
        XCTAssertTrue(listing.types.contains("text/plain"), "A listing alone must not read clipboard contents")
        let read = try XCTUnwrap(Ghostty.App.readPasteboard(board, mimes: ["text/plain"], list: true).approvedReply)
        XCTAssertTrue(read.contents.isEmpty)
        XCTAssertFalse(read.types.contains("text/plain"))
        XCTAssertTrue(read.types.contains("text/uri-list"))
    }

    @MainActor
    func testRejectedPasteStopsCustomKeyBeforeReturn() throws {
        // Drive the sequence runner with a private pasteboard and no surface.
        // A missing alert presenter must not prevent synchronous cancellation.
        final class Keyboard: KeyboardButtonDelegate {
            let terminal: Ghostty.TerminalView
            let board: UIPasteboard
            var pasteIsLate: Bool { terminal.pasteIsLate }
            var sent: [SequenceStep.KeyCombo] = []

            init(terminal: Ghostty.TerminalView, board: UIPasteboard) {
                self.terminal = terminal
                self.board = board
            }

            func keyPressed(_ key: String, modifiers: KeyModifiers) {}
            func sendKeyCombo(_ combo: SequenceStep.KeyCombo) -> Bool {
                sent.append(combo)
                if combo.key == .letter("v") { terminal.pasteContents(of: board) }
                return true
            }
        }

        let app = try XCTUnwrap(Ghostty.App.shared)
        let terminal = Ghostty.TerminalView(try XCTUnwrap(app.app), ghosttyApp: app, windowId: UUID().uuidString)
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let paste = SequenceStep.KeyCombo(modifiers: [.cmd], key: .letter("v"))
        let enter = SequenceStep.KeyCombo(modifiers: [], key: .special(.returnKey))
        func checkStopsBeforeReturn() {
            terminal.pasteIsLate = false
            let keyboard = Keyboard(terminal: terminal, board: board)
            keyboard.sendSequenceSteps([.keyCombo(paste), .keyCombo(enter)]) {
                XCTFail("A cancelled sequence must not report completion")
            }
            XCTAssertEqual(keyboard.sent, [paste])
        }
        checkStopsBeforeReturn() // Empty pasteboard.
        board.items = [["com.example.unsupported": Data([1])]]
        XCTAssertFalse(terminal.canPaste(board.itemProviders))
        checkStopsBeforeReturn()
        board.url = URL(fileURLWithPath: "/tmp/notes\t1.txt")
        checkStopsBeforeReturn()
        board.string = "ordinary text"
        checkStopsBeforeReturn() // No surface to accept the text.
    }

    func testWebLinksAreEscapedOnlyForDrops() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/?a=1&b=2"))
        XCTAssertEqual(try Ghostty.Shell.pasteText(for: [url]), url.absoluteString)
        XCTAssertEqual(try Ghostty.Shell.pasteText(for: [url], escapingURLs: true),
                       "https://example.com/\\?a=1\\&b=2")
    }
}
#endif
