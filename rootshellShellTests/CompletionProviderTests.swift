#if !targetEnvironment(macCatalyst)
import Foundation
import XCTest
@testable import rootshell

final class CompletionProviderTests: XCTestCase {
    private func directory() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    @MainActor
    private func complete(_ line: String, in root: URL) throws -> String {
        let editor = LineEditor()
        editor.setBuffer(line)
        let result = CompletionProvider().complete(line: editor.buffer, cursorPosition: editor.cursorPosition,
                                                   workingDirectory: root.path)
        guard case .singleMatch(let text, let range) = result else {
            XCTFail("Expected one completion for \(line.debugDescription)")
            return line
        }
        editor.replaceText(in: range, with: text)
        return editor.buffer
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

    @MainActor
    func testCompletedNamesSurviveParsingAndExpansion() throws {
        let root = try directory()
        let suffixes = ["with spaces", "a'b", "café", "👩‍💻", "'\u{301}b", "\"\u{301}b",
                        ";\u{301}b", " \u{301}b", "\\\u{301}b", "$\u{301}b", "`\u{301}b",
                        "$HOME.txt", "`notes`", "\\\"$HOME"]
        for (i, suffix) in suffixes.enumerated() {
            let prefix = "file\(i)-"
            let name = prefix + suffix
            try Data().write(to: root.appending(path: name))
            for quote in ["", "'", "\""] {
                let line = try complete("cat \(quote)\(prefix)", in: root)
                XCTAssertEqual(try argv(line), ["cat", name], line.debugDescription)
            }
        }
    }

    @MainActor
    func testSecondTabCompletesChildOfQuotedDirectory() throws {
        let root = try directory()
        let folder = "dir'\u{301} space\"\u{301}$HOME"
        let child = "child's file"
        let directory = root.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data().write(to: directory.appending(path: child))
        for quote in ["", "'", "\""] {
            let partial = try complete("cat 👩‍💻 \(quote)di", in: root)
            XCTAssertTrue(partial.hasSuffix("/"))
            let line = try complete(partial + "ch", in: root)
            XCTAssertEqual(try argv(line), ["cat", "👩‍💻", folder + "/" + child])
        }
    }

    @MainActor
    func testLeadingMarkSharesTheArgumentSeparator() throws {
        let root = try directory()
        let name = "\u{301}filename"
        try Data().write(to: root.appending(path: name))
        let line = try complete("cat \u{301}fi", in: root)
        XCTAssertEqual(try argv(line), ["cat", name])
    }

    @MainActor
    func testControlCharactersExcludedFromDisplayAndInsertion() throws {
        let root = try directory()
        let controls = ["\n", "\r", "\t", "\u{1b}", "\u{7}", "\u{7f}", "\u{85}"]
        for scalar in controls {
            let name = "file" + scalar + "x"
            XCTAssertFalse(CompletionQuoting.isInsertable(name))
            try Data().write(to: root.appending(path: name))
        }
        let valid = ["file-a", "file-b"]
        for name in valid { try Data().write(to: root.appending(path: name)) }
        let provider = CompletionProvider()
        let line = "cat file"
        let result = provider.complete(line: line, cursorPosition: line.count, workingDirectory: root.path)
        guard case .extendedToCommonPrefix(let text, _, let matches, let display) = result else {
            return XCTFail("Expected a common prefix")
        }
        XCTAssertEqual(text, "file-")
        XCTAssertEqual(display, valid)
        XCTAssertEqual(matches, valid.map { $0 + " " })
        let paths = provider.getEncodedPathMatches(line: line, cursorPosition: line.count,
                                                   workingDirectory: root.path)
        XCTAssertEqual(paths.map(\.rawPath), valid)
    }

    @MainActor
    func testShellMarkersExcludedInEveryQuoteContext() throws {
        let root = try directory()
        let markers = [
            ShellTokenizer.singleQuoteStart, ShellTokenizer.singleQuoteEnd,
            ShellTokenizer.doubleQuoteStart, ShellTokenizer.doubleQuoteEnd,
            ShellTokenizer.fieldSeparator, ShellTokenizer.emptyAtMarker,
        ]
        for marker in markers {
            let name = "item\(marker)\u{301}x"
            XCTAssertFalse(CompletionQuoting.isInsertable(name))
            try Data().write(to: root.appending(path: name))
        }

        // Adjacent private-use scalars are ordinary filename characters.
        let valid = "item\u{E000}\u{E007}"
        try Data().write(to: root.appending(path: valid))
        for quote in ["", "'", "\""] {
            let line = "cat \(quote)item"
            let paths = CompletionProvider().getEncodedPathMatches(
                line: line, cursorPosition: line.count, workingDirectory: root.path
            )
            XCTAssertEqual(paths.map(\.displayName), [valid])
            XCTAssertEqual(try argv(complete(line, in: root)), ["cat", valid])
        }
    }

    func testEscapedAndActiveExpansionsInSameWord() throws {
        XCTAssertEqual(try argv(#"cat "\$HOME-$HOME-\`notes\`""#), ["cat", "$HOME-expanded-`notes`"])
        XCTAssertEqual(try argv(#"cat "\\$HOME""#), ["cat", "\\expanded"])
    }
}
#endif
