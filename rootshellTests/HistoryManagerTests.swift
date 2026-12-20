import Foundation
import XCTest

@MainActor
final class HistoryManagerTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func reload() async -> [String] {
        let store = ShellHistoryStore(file: file)
        await store.flush()
        return HistoryManager(store: store).allCommands
    }

    func testInterleavedTabsAndMultilineRoundTrip() async {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ShellHistoryStore(file: file)
        let a = HistoryManager(store: store)
        let b = HistoryManager(store: store)
        await store.flush()

        let loop = "for i in 1 2; do\n\n  echo \"$i\"\r\ndone"
        a.addCommand("pwd")
        b.addCommand(loop)
        a.addCommand("ls")
        b.addCommand("pwd")
        XCTAssertEqual(a.allCommands, ["pwd", "ls", loop])
        XCTAssertEqual(b.allCommands, a.allCommands)
        await store.flush()
        let saved = await reload()
        XCTAssertEqual(saved, a.allCommands)
    }

    func testLegacyLoadMergesEarlyCommandsBeforeSaving() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("pwd\n  ls  \n\ncat file".utf8).write(to: file)
        let store = ShellHistoryStore(file: file)
        let tab = HistoryManager(store: store)
        tab.addCommand("ls")
        tab.addCommand("echo a\necho b")
        await store.flush()
        XCTAssertEqual(tab.allCommands, ["echo a\necho b", "ls", "cat file", "pwd"])
        let saved = await reload()
        XCTAssertEqual(saved, tab.allCommands)
    }

    func testStartupMergeKeepsNewest5000Commands() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let legacy = (0..<5000).map(String.init).joined(separator: "\n")
        try Data(legacy.utf8).write(to: file)
        let store = ShellHistoryStore(file: file)
        let tab = HistoryManager(store: store)
        tab.addCommand("new")
        await store.flush()
        XCTAssertEqual(tab.count, 5000)
        XCTAssertEqual(tab.allCommands.last, "1")
        let saved = await reload()
        XCTAssertEqual(saved, tab.allCommands)
    }

    func testNextCommandRetriesFailedReadAndMergesPendingHistory() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        // A directory at the file URL reliably fails reads even under privileged tests.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let store = ShellHistoryStore(file: file)
        let tab = HistoryManager(store: store)
        await store.flush()
        tab.addCommand("pending")
        await store.flush()
        XCTAssertEqual(tab.allCommands, ["pending"])

        try FileManager.default.removeItem(at: file)
        try Data("pending\nold".utf8).write(to: file)
        tab.addCommand("after")
        await store.flush()
        XCTAssertEqual(tab.allCommands, ["after", "pending", "old"])
        let saved = await reload()
        XCTAssertEqual(saved, tab.allCommands)
    }

    func testOpeningTabRetriesFailedReadWithoutAnotherCommand() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let store = ShellHistoryStore(file: file)
        let first = HistoryManager(store: store)
        first.addCommand("pending")
        await store.flush()

        try FileManager.default.removeItem(at: file)
        try Data("old".utf8).write(to: file)
        let second = HistoryManager(store: store)
        await store.flush()
        XCTAssertEqual(second.allCommands, ["pending", "old"])
        let saved = await reload()
        XCTAssertEqual(saved, second.allCommands)
    }

    func testIdleTabRetriesPendingHistory() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let store = ShellHistoryStore(file: file)
        let tab = HistoryManager(store: store)
        tab.addCommand("pending")
        await store.flush()
        try FileManager.default.removeItem(at: file)
        try Data("old".utf8).write(to: file)

        let deadline = ContinuousClock.now + .seconds(6)
        while tab.count == 1 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        await store.flush()
        let saved = await reload()
        XCTAssertEqual(saved, ["pending", "old"])
    }

    func testUnreadableHistoryIsPreservedUntilExplicitClear() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let invalid = Data([0xff])
        try invalid.write(to: file)
        let store = ShellHistoryStore(file: file)
        let tab = HistoryManager(store: store)
        tab.addCommand("pending")
        await store.flush()
        tab.addCommand("later")
        await store.flush()
        XCTAssertEqual(try Data(contentsOf: file), invalid)
        tab.clearHistory()
        tab.addCommand("fresh")
        await store.flush()
        let saved = await reload()
        XCTAssertEqual(saved, ["fresh"])
    }

    func testClearDuringLoadCannotResurrectHistory() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("old".utf8).write(to: file)
        let store = ShellHistoryStore(file: file)
        let a = HistoryManager(store: store)
        let b = HistoryManager(store: store)
        a.addCommand("before")
        b.clearHistory()
        a.addCommand("after")
        await store.flush()
        let saved = await reload()
        XCTAssertEqual(saved, ["after"])
        XCTAssertEqual(b.allCommands, saved)
    }

    func testTabNavigationSurvivesReorderingAndStopsOnClear() async {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ShellHistoryStore(file: file)
        let a = HistoryManager(store: store)
        let b = HistoryManager(store: store)
        a.addCommand("one")
        a.addCommand("two")
        a.startNavigation(currentBuffer: "draft")
        XCTAssertEqual(a.navigatePrevious(), "two")
        b.addCommand("one")
        XCTAssertEqual(a.navigatePrevious(), "one")
        XCTAssertEqual(a.navigateNext(), "two")
        XCTAssertEqual(a.navigateNext(), "draft")
        XCTAssertEqual(a.navigatePrevious(), "one")
        b.clearHistory()
        XCTAssertFalse(a.isNavigating)
        XCTAssertNil(a.navigateNext())
        XCTAssertNil(a.navigatePrevious())
        await store.flush()
        let saved = await reload()
        XCTAssertTrue(saved.isEmpty)
    }
}
