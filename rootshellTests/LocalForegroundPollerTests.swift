import Foundation
import XCTest

@MainActor
final class LocalForegroundPollerTests: XCTestCase {
    private final class Pane: NSObject {
        var running = true
        var checks: [Bool] = []
    }

    private func makePoller() -> LocalForegroundPoller<Pane> {
        LocalForegroundPoller { pane, revalidate in
            guard pane.running else { return false }
            pane.checks.append(revalidate)
            return true
        }
    }

    func testIdlePanesShareOneClockAndRevalidateOnFifthTick() throws {
        let poller = makePoller()
        let panes = (0..<30).map { _ in Pane() }
        poller.register(panes[0])
        let clock = try XCTUnwrap(poller.periodicTimer)
        for pane in panes { poller.register(pane) }
        XCTAssertTrue(clock === poller.periodicTimer)
        XCTAssertEqual(clock.timeInterval, 1)
        XCTAssertNil(poller.outputTimer)

        for _ in 0..<5 { clock.fire() }
        for pane in panes {
            XCTAssertEqual(pane.checks, [false, false, false, false, true])
            poller.remove(pane)
        }
        XCTAssertFalse(clock.isValid)
        XCTAssertNil(poller.periodicTimer)
    }

    func testOutputSharesDeadlineAndOnlyRechecksChangedPanes() throws {
        let poller = makePoller()
        let first = Pane(), second = Pane(), quiet = Pane()
        for pane in [first, second, quiet] { poller.register(pane) }
        poller.noteOutput(first)
        let burst = try XCTUnwrap(poller.outputTimer)
        let deadline = burst.fireDate
        poller.noteOutput(second)
        poller.noteOutput(first)
        XCTAssertTrue(burst === poller.outputTimer)
        XCTAssertEqual(burst.fireDate, deadline)
        burst.fire()
        XCTAssertEqual(first.checks, [true])
        XCTAssertEqual(second.checks, [true])
        XCTAssertTrue(quiet.checks.isEmpty)
        XCTAssertNil(poller.outputTimer)
        poller.noteOutput(second)
        XCTAssertNotNil(poller.outputTimer)
        for pane in [first, second, quiet] { poller.remove(pane) }
        XCTAssertNil(poller.outputTimer)
    }

    func testPeriodicTickAlsoServicesPendingOutput() throws {
        let poller = makePoller()
        let quiet = Pane(), busy = Pane()
        poller.register(quiet)
        poller.register(busy)
        poller.noteOutput(busy)
        let burst = try XCTUnwrap(poller.outputTimer)
        try XCTUnwrap(poller.periodicTimer).fire()
        XCTAssertEqual(busy.checks, [true])
        XCTAssertEqual(quiet.checks, [false])
        XCTAssertFalse(burst.isValid)
        XCTAssertNil(poller.outputTimer)

        poller.noteOutput(busy)
        poller.remove(busy)
        XCTAssertNil(poller.outputTimer)
        XCTAssertNotNil(poller.periodicTimer)
        poller.remove(quiet)
    }

    func testSessionReplacementAndExitDiscardPendingWork() throws {
        let poller = makePoller()
        let replaced = Pane(), stopped = Pane()
        poller.register(replaced)
        poller.register(stopped)
        poller.noteOutput(replaced)
        poller.noteOutput(stopped)
        let burst = try XCTUnwrap(poller.outputTimer)
        poller.remove(replaced)
        poller.register(replaced)
        stopped.running = false
        burst.fire()
        XCTAssertTrue(replaced.checks.isEmpty)
        XCTAssertTrue(stopped.checks.isEmpty)

        stopped.running = true
        poller.noteOutput(stopped)
        XCTAssertNil(poller.outputTimer)
        try XCTUnwrap(poller.periodicTimer).fire()
        XCTAssertEqual(replaced.checks, [false])
        XCTAssertTrue(stopped.checks.isEmpty)
        poller.remove(replaced)
    }

    func testTimersDoNotKeepClosedPanesAlive() throws {
        let poller = makePoller()
        weak var released: Pane?
        autoreleasepool {
            let pane = Pane()
            released = pane
            poller.register(pane)
            poller.noteOutput(pane)
        }
        XCTAssertNil(released)
        try XCTUnwrap(poller.periodicTimer).fire()
        XCTAssertNil(poller.periodicTimer)
        XCTAssertNil(poller.outputTimer)
    }
}
