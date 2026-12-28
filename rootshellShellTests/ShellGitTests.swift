#if !targetEnvironment(macCatalyst)

import Foundation
import XCTest
@testable import rootshell

final class ShellGitTests: XCTestCase {
    private nonisolated final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        func now() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func advance(milliseconds: UInt64) {
            lock.lock()
            value += milliseconds * 1_000_000
            lock.unlock()
        }
    }

    private nonisolated final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []

        func append(_ value: String) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return values.count
        }

        var last: String? {
            lock.lock()
            defer { lock.unlock() }
            return values.last
        }
    }

    func testProgressAndThrottling() {
        let clock = TestClock()
        let capture = Capture()
        let reporter = GitProgressReporter(
            enabled: true,
            cols: 80,
            now: { clock.now() },
            output: { capture.append($0) }
        )

        reporter.report(phase: "Receiving", current: 1, total: 100)
        XCTAssertTrue(capture.count == 1, "first update was not emitted")

        clock.advance(milliseconds: 200)
        reporter.report(phase: "Receiving", current: 1, total: 100)
        XCTAssertTrue(capture.count == 1, "exact duplicate was emitted")

        reporter.report(phase: "Receiving", current: 2, total: 100)
        XCTAssertTrue(capture.count == 2, "elapsed update was not emitted")

        clock.advance(milliseconds: 50)
        reporter.report(phase: "Receiving", current: 3, total: 100)
        XCTAssertTrue(capture.count == 2, "sub-100ms update was not throttled")

        reporter.report(phase: "Indexing", current: 1, total: 100)
        XCTAssertTrue(capture.count == 3, "phase change was not emitted immediately")

        reporter.report(phase: "Indexing", current: 100, total: 100)
        XCTAssertTrue(capture.count == 4, "completion was not emitted immediately")
        reporter.report(phase: "Indexing", current: 100, total: 100, suffix: " done")
        XCTAssertTrue(capture.count == 4, "repeated completion bypassed throttling")

        reporter.report(phase: "Checkout", current: 1, total: 10)
        reporter.report(phase: "Checkout", current: 2, total: 10)
        let beforeFinish = capture.count
        reporter.finish()
        XCTAssertTrue(capture.count == beforeFinish + 2, "finish did not flush pending progress and newline")
        XCTAssertTrue(capture.last == "\r\n", "finish did not terminate the progress line")
        let afterFinish = capture.count
        reporter.finish()
        XCTAssertTrue(capture.count == afterFinish, "finish was not idempotent")

        let disabledCapture = Capture()
        let disabled = GitProgressReporter(
            enabled: false,
            cols: 80,
            now: { clock.now() },
            output: { disabledCapture.append($0) }
        )
        disabled.report(phase: "Receiving", current: 1, total: 2)
        disabled.finish()
        XCTAssertTrue(disabledCapture.count == 0, "disabled progress produced output")

        var quiet = GitProgressControl()
        _ = quiet.consume("--progress")
        _ = quiet.consume("--quiet")
        XCTAssertTrue(!quiet.isEnabled(default: true), "quiet did not override --progress")

        var forced = GitProgressControl()
        _ = forced.consume("--progress")
        XCTAssertTrue(forced.isEnabled(default: false), "--progress did not override the default")

        var suppressed = GitProgressControl()
        _ = suppressed.consume("--no-progress")
        XCTAssertTrue(!suppressed.isEnabled(default: true), "--no-progress did not override the default")
    }

    @MainActor
    func testGitRouting() {
        let session = LocalShellSession(pty: TerminalPTY())
        XCTAssertTrue(session.canStreamExternalPipelineCommand("git status"))
        XCTAssertTrue(session.canStreamExternalPipelineCommand("git commit -m 'update files'"))
        XCTAssertFalse(session.canStreamExternalPipelineCommand("git commit"))
        XCTAssertFalse(session.canStreamExternalPipelineCommand("git --profile work fetch"))
    }

    func testGitTerminalOptionsPreserveQuoting() {
        let command = "git --no-color clone '/tmp/source  repo' '/tmp/dest  repo'"
        XCTAssertEqual(LocalShellSession.injectGitOptions(["--progress"], into: command),
                       "git --progress --no-color clone '/tmp/source  repo' '/tmp/dest  repo'")
        XCTAssertEqual(GitCommandParser.tokenize("git -C '/tmp/repo with space' fetch"),
                       ["git", "-C", "/tmp/repo with space", "fetch"])
        for destination in ["destination>archive", "destination|archive"] {
            XCTAssertEqual(LocalShellSession.preparedGitCommandForIOSSystem("git clone source '\(destination)'"),
                           "git --color=always --progress clone source '\(destination)'")
        }
        for op in [">", "|"] {
            XCTAssertTrue(LocalShellSession.commandContainsUnquotedOutputOperator("git clone source \(op) archive"))
        }
        for suffix in ["< /dev/null", "; echo later", "&", "|| echo failed"] {
            XCTAssertEqual(LocalShellSession.preparedGitCommandForIOSSystem("git fetch \(suffix)"),
                           "git --color=always --progress fetch \(suffix)")
        }
    }

    func testGitPagerSelection() {
        for subcommand in ["log", "diff", "blame", "reflog"] {
            let argv = ["git", subcommand]
            XCTAssertTrue(LocalShellSession.preparedGitCommandForIOSSystem(argv.joined(separator: " ")).hasSuffix(" | git-pager"))
            XCTAssertTrue(LocalShellSession.prepareGitArgvForIOSSystem(argv).hasSuffix(" | git-pager"))
        }
        for command in ["git --no-pager log", "git log | cat", "git log > history"] {
            XCTAssertFalse(LocalShellSession.preparedGitCommandForIOSSystem(command).contains("git-pager"))
        }
    }
}

#endif
