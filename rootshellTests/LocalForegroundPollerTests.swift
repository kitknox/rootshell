import Foundation
import XCTest

@MainActor
final class LocalForegroundPollerTests: XCTestCase {
    private final class Pane: NSObject {
        var running = true
        var checks: [Bool] = []
    }

    private func makePoller(isBackgrounded: @escaping () -> Bool = { false }) -> LocalForegroundPoller<Pane> {
        LocalForegroundPoller(isBackgrounded: isBackgrounded) { pane, revalidate in
            guard pane.running else { return false }
            pane.checks.append(revalidate)
            return true
        }
    }

    func testPanesShareOneTimerAndRevalidateOnFifthTick() throws {
        let poller = makePoller()
        let panes = (0..<30).map { _ in Pane() }
        poller.register(panes[0])
        let timer = try XCTUnwrap(poller.timer)
        for pane in panes { poller.register(pane) }
        XCTAssertTrue(timer === poller.timer)
        XCTAssertEqual(timer.timeInterval, 1)

        for _ in 0..<5 { timer.fire() }
        for pane in panes {
            XCTAssertEqual(pane.checks, [false, false, false, false, true])
            poller.remove(pane)
        }
        XCTAssertFalse(timer.isValid)
        XCTAssertNil(poller.timer)
    }

    func testBackgroundTicksDoNotAdvanceRevalidation() throws {
        var backgrounded = false
        let poller = makePoller { backgrounded }
        let pane = Pane()
        poller.register(pane)
        let timer = try XCTUnwrap(poller.timer)
        for _ in 0..<4 { timer.fire() }
        backgrounded = true
        timer.fire()
        XCTAssertEqual(pane.checks, [false, false, false, false])
        backgrounded = false
        timer.fire()
        XCTAssertEqual(pane.checks.last, true)
        poller.remove(pane)
    }

    func testRemovedAndExitedSessionsStopPolling() throws {
        let poller = makePoller()
        let removed = Pane(), exited = Pane(), live = Pane()
        for pane in [removed, exited, live] { poller.register(pane) }
        let timer = try XCTUnwrap(poller.timer)
        poller.remove(removed)
        exited.running = false
        timer.fire()
        exited.running = true
        timer.fire()
        XCTAssertTrue(removed.checks.isEmpty)
        XCTAssertTrue(exited.checks.isEmpty)
        XCTAssertEqual(live.checks, [false, false])
        live.running = false
        timer.fire()
        XCTAssertFalse(timer.isValid)
        XCTAssertNil(poller.timer)
    }

    func testTimerDoesNotKeepClosedPanesAlive() throws {
        let poller = makePoller()
        weak var released: Pane?
        autoreleasepool {
            let pane = Pane()
            released = pane
            poller.register(pane)
        }
        XCTAssertNil(released)
        try XCTUnwrap(poller.timer).fire()
        XCTAssertNil(poller.timer)
    }
}
