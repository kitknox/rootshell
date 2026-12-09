import Darwin
import Foundation
import XCTest

final class TmuxGatewayJobGuardTests: XCTestCase {
    /// A fake terminal: which group holds the foreground, and which groups
    /// still have processes.
    private final class FakeTerminal: @unchecked Sendable {
        private let lock = NSLock()
        private var _foreground: pid_t?
        private var _liveGroups: Set<pid_t>
        private var _goneCalls = 0
        private var _flushes = 0

        init(foreground: pid_t?, liveGroups: Set<pid_t>) {
            _foreground = foreground
            _liveGroups = liveGroups
        }

        var foreground: pid_t? {
            get { lock.withLock { _foreground } }
            set { lock.withLock { _foreground = newValue } }
        }

        func kill(group: pid_t) { lock.withLock { _ = _liveGroups.remove(group) } }
        func exists(_ group: pid_t) -> Bool { lock.withLock { _liveGroups.contains(group) } }
        func noteGone() { lock.withLock { _goneCalls += 1 } }
        var goneCalls: Int { lock.withLock { _goneCalls } }
        func noteFlush() { lock.withLock { _flushes += 1 } }
        var flushes: Int { lock.withLock { _flushes } }

        func makeGuard() -> TmuxGatewayJobGuard? {
            TmuxGatewayJobGuard(
                foregroundGroup: { [self] in foreground },
                groupExists: { [self] in exists($0) },
                flushInput: { [self] in noteFlush() },
                onGone: { [self] in noteGone() })
        }
    }

    private let shell: pid_t = 100
    private let sshJob: pid_t = 200

    func testAllowsWritesWhileTheGatewayJobHoldsTheTerminal() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [shell, sshJob])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        XCTAssertEqual(jobGuard.gatewayGroup, sshJob)
        for _ in 0..<3 { XCTAssertTrue(jobGuard.allowsWrite()) }
        XCTAssertEqual(terminal.goneCalls, 0)
    }

    /// ssh exited and the shell took the terminal back: the probe or a
    /// `select-window` written now would run as a shell command.
    func testBlocksOnceTheShellHasTheTerminalAgain() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [shell, sshJob])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        terminal.kill(group: sshJob)
        terminal.foreground = shell
        XCTAssertFalse(jobGuard.allowsWrite())
        XCTAssertEqual(terminal.goneCalls, 1)
        XCTAssertEqual(terminal.flushes, 1)
    }

    /// ssh's last words made the core send the probe while ssh still held the
    /// terminal but had stopped reading. Its exit flushes the probe from the
    /// input queue before the shell can read it, and blocks what follows.
    func testJobExitFlushesUnreadInputAndBlocksLaterWrites() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [shell, sshJob])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        XCTAssertTrue(jobGuard.allowsWrite())  // the probe, while ssh is dying
        XCTAssertEqual(terminal.flushes, 0)
        jobGuard.jobExited()
        XCTAssertEqual(terminal.flushes, 1)
        XCTAssertEqual(terminal.goneCalls, 1)
        // The foreground still names the exited job's group.
        XCTAssertFalse(jobGuard.allowsWrite())
        jobGuard.jobExited()
        XCTAssertEqual(terminal.flushes, 1)
        XCTAssertEqual(terminal.goneCalls, 1)
    }

    /// The moment between ssh exiting and the shell reclaiming the terminal:
    /// the foreground still names the dead job's group.
    func testBlocksWhenTheJobIsDeadButStillNamedForeground() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [shell, sshJob])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        terminal.kill(group: sshJob)
        XCTAssertFalse(jobGuard.allowsWrite())
        XCTAssertEqual(terminal.goneCalls, 1)
    }

    func testBlocksWhenTheTerminalHasNoForegroundGroup() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [sshJob])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        terminal.foreground = nil
        XCTAssertFalse(jobGuard.allowsWrite())
    }

    /// A reconnect loop's next ssh is a new job: writes for the old gateway
    /// must not reach it either.
    func testBlocksWhenAnotherJobHoldsTheTerminal() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [shell, sshJob, 300])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        terminal.kill(group: sshJob)
        terminal.foreground = 300
        XCTAssertFalse(jobGuard.allowsWrite())
    }

    func testStaysBlockedAndReportsOnlyOnce() throws {
        let terminal = FakeTerminal(foreground: sshJob, liveGroups: [shell, sshJob])
        let jobGuard = try XCTUnwrap(terminal.makeGuard())
        terminal.foreground = shell
        XCTAssertFalse(jobGuard.allowsWrite())
        // Even if the original group came back to the foreground.
        terminal.foreground = sshJob
        XCTAssertFalse(jobGuard.allowsWrite())
        XCTAssertFalse(jobGuard.allowsWrite())
        XCTAssertEqual(terminal.goneCalls, 1)
        XCTAssertEqual(terminal.flushes, 1)
    }

    func testNoGuardWithoutAForegroundGroupToWatch() {
        let terminal = FakeTerminal(foreground: nil, liveGroups: [])
        XCTAssertNil(terminal.makeGuard())
    }

    func testProcessGroupExistsForThisProcessGroup() {
        XCTAssertTrue(TmuxGatewayJobGuard.processGroupExists(getpgrp()))
    }

    /// An exited process its parent hasn't collected yet no longer counts,
    /// though `kill(-group, 0)` still answers EPERM for it.
    func testProcessGroupOfAnExitedUncollectedProcessDoesNotExist() throws {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { argv.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&pid, "/usr/bin/true", nil, &attr, argv, nil), 0)
        // Wait for the exit but leave the process uncollected.
        var info = siginfo_t()
        XCTAssertEqual(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT), 0)
        XCTAssertFalse(TmuxGatewayJobGuard.processGroupExists(pid))
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        XCTAssertFalse(TmuxGatewayJobGuard.processGroupExists(pid))
    }
}
