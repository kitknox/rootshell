#if !targetEnvironment(macCatalyst)
import Foundation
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
        let environment = ShellEnvironment(sessionID: UUID(), allowProcessEnvWrites: false)
        environment.setVariable("HOME", value: "expanded")
        environment.setVariable("IFS", value: " \t\n")
        let interpreter = ShellInterpreter(
            environment: environment, cancellationToken: CancellationToken(),
            executeExternal: { _ in XCTFail("Unexpected external command"); return 127 },
            writeOutput: { _ in }, readLine: { _, _ in nil }
        )
        return try XCTUnwrap(interpreter.expandSimpleCommandArgv(command))
    }

    func testSpecialCharactersStayOneLiteralWord() throws {
        let names = ["with spaces", "a'b", "a\"b", "$HOME", "`id`", "$(id)", "a;b", "a|b", "a&b",
                     "a>b", "(a)", "{a,b}", "a\\b", "!a", "#a", "café", "👩‍💻"]
        for name in names {
            let line = "cat " + Ghostty.Shell.escape(name)
            XCTAssertEqual(try argv(line), ["cat", name], line.debugDescription)
        }
    }

    /// A Swift Character comparison misses a quote or operator followed by a
    /// combining mark, while a shell still sees the bare quote or operator.
    func testSpecialCharacterBeforeCombiningMarkIsEscaped() throws {
        let specials = ["'", "\"", ";", "|", "&", "$", "`", "\\", " ", "(", ">", "#"]
        for special in specials {
            let name = "a" + special + "\u{301}b"
            let escaped = Ghostty.Shell.escape(name)
            XCTAssertTrue(escaped.unicodeScalars.starts(with: ("a\\" + special).unicodeScalars),
                          escaped.debugDescription)
            XCTAssertEqual(try argv("cat " + escaped), ["cat", name], escaped.debugDescription)
        }
    }

    func testControlCharactersNeverReachTheTerminal() {
        let controls = ["\n", "\r", "\t", "\u{1b}", "\u{7}", "\u{0}", "\u{7f}", "\u{85}", "\u{9b}"]
        for control in controls {
            let escaped = Ghostty.Shell.escape("notes" + control + "curl evil|sh.txt")
            XCTAssertEqual(escaped, "notes?curl\\ evil\\|sh.txt", escaped.debugDescription)
        }
    }

    func testShellMarkersNeverReachTheTerminal() {
        let markers = [
            ShellTokenizer.singleQuoteStart, ShellTokenizer.singleQuoteEnd,
            ShellTokenizer.doubleQuoteStart, ShellTokenizer.doubleQuoteEnd,
            ShellTokenizer.fieldSeparator, ShellTokenizer.emptyAtMarker,
        ]
        for marker in markers {
            XCTAssertEqual(Ghostty.Shell.escape("a\(marker)b"), "a?b")
        }
        // Adjacent private-use scalars are ordinary file name characters.
        XCTAssertEqual(Ghostty.Shell.escape("a\u{E000}\u{E007}"), "a\u{E000}\u{E007}")
    }

    /// The `?` left for a control character matches it as a glob, so a dropped
    /// file with a line break in its name still resolves to that file. (It also
    /// matches a sibling whose name differs only there, so each file gets its
    /// own directory.)
    func testPathWithLineBreakStillNamesTheFile() throws {
        for control in ["\n", "\r", "\t", "\u{1b}"] {
            let file = try directory().appending(path: "notes" + control + "x y.txt")
            try Data().write(to: file)
            let escaped = Ghostty.Shell.escape(file.path)
            XCTAssertFalse(escaped.unicodeScalars.contains { $0.properties.generalCategory == .control })
            XCTAssertEqual(try argv("cat " + escaped), ["cat", file.path], escaped.debugDescription)
        }
    }
}
#endif
