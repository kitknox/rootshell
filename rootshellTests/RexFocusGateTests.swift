import XCTest

final class RexFocusGateTests: XCTestCase {
    private let window = RexFocusGate.Window(sessionID: "s", windowID: "w")

    func testServerFocusIsFollowedUntilThisClientMoves() {
        var gate = RexFocusGate()
        XCTAssertTrue(gate.follows(window, revision: 3))
        _ = gate.noteSent(window, blockID: "b")
        XCTAssertFalse(gate.follows(window, revision: 3))
        XCTAssertFalse(gate.follows(window, revision: 9))
    }

    func testAViewFromBeforeTheMoveStaysIgnoredAfterItsAnswer() {
        var gate = RexFocusGate()
        let move = gate.noteSent(window, blockID: "b")
        gate.noteAnswered(move, revision: 6)
        XCTAssertFalse(gate.follows(window, revision: 5))
        XCTAssertTrue(gate.follows(window, revision: 6))
        XCTAssertTrue(gate.follows(window, revision: 7))
    }

    func testQuickMovesWaitForTheLastAnswer() {
        var gate = RexFocusGate()
        let first = gate.noteSent(window, blockID: "b")
        let second = gate.noteSent(window, blockID: "c")
        gate.noteAnswered(first, revision: 6)
        XCTAssertFalse(gate.follows(window, revision: 6))
        gate.noteAnswered(second, revision: 7)
        XCTAssertFalse(gate.follows(window, revision: 6))
        XCTAssertTrue(gate.follows(window, revision: 7))
    }

    func testARefusedMoveLeavesTheServersFocus() {
        var gate = RexFocusGate()
        gate.noteAnswered(gate.noteSent(window, blockID: "b"), revision: nil)
        XCTAssertTrue(gate.follows(window, revision: 1))
    }

    func testSessionsAndWindowsAreIndependent() {
        var gate = RexFocusGate()
        gate.noteAnswered(gate.noteSent(window, blockID: "b"), revision: 40)
        // The same window moved to a session with fewer changes behind it.
        XCTAssertTrue(gate.follows(.init(sessionID: "other", windowID: "w"), revision: 2))
        XCTAssertTrue(gate.follows(.init(sessionID: "s", windowID: "other"), revision: 2))
    }

    func testMovesWithoutAnAnswerAreReportedOnTheNextConnection() {
        var gate = RexFocusGate()
        let other = RexFocusGate.Window(sessionID: "s", windowID: "other")
        gate.noteAnswered(gate.noteSent(other, blockID: "x"), revision: 4)
        let lost = gate.noteSent(window, blockID: "b")
        gate.connectionClosed()
        XCTAssertFalse(gate.follows(window, revision: 9))
        XCTAssertTrue(gate.follows(other, revision: 1))
        XCTAssertEqual(gate.takeHeld().map(\.blockID), ["b"])

        let again = gate.noteSent(window, blockID: "b")
        gate.noteAnswered(lost, revision: 5)
        XCTAssertFalse(gate.follows(window, revision: 9))
        gate.noteAnswered(again, revision: 10)
        XCTAssertTrue(gate.follows(window, revision: 10))
    }

    func testAPaneChosenOfflineOutlastsTheReconnectView() {
        var gate = RexFocusGate()
        gate.hold(window, blockID: "b")
        gate.hold(window, blockID: "c")
        XCTAssertFalse(gate.follows(window, revision: 9))
        XCTAssertEqual(gate.takeHeld().map(\.blockID), ["c"])
        XCTAssertTrue(gate.takeHeld().isEmpty)
    }

    func testAnAnsweredLatestMoveIsNotReportedAgain() {
        var gate = RexFocusGate()
        let older = gate.noteSent(window, blockID: "b")
        let latest = gate.noteSent(window, blockID: "c")
        gate.noteAnswered(latest, revision: 7)
        XCTAssertFalse(gate.follows(window, revision: 6))
        XCTAssertTrue(gate.follows(window, revision: 7))
        gate.connectionClosed()
        XCTAssertTrue(gate.takeHeld().isEmpty)
        gate.noteAnswered(older, revision: 6)
        XCTAssertTrue(gate.follows(window, revision: 1))
    }

    func testAFailedLatestMoveKeepsTheEarlierRevision() {
        var gate = RexFocusGate()
        let older = gate.noteSent(window, blockID: "b")
        let latest = gate.noteSent(window, blockID: "c")
        gate.noteAnswered(older, revision: 6)
        gate.noteAnswered(latest, revision: nil)
        XCTAssertFalse(gate.follows(window, revision: 5))
        XCTAssertTrue(gate.follows(window, revision: 6))
    }

    func testHeldMovesKeepTheirWindowsAndOrder() {
        let windows = (0..<8).map { RexFocusGate.Window(sessionID: "s", windowID: "w\($0)") }
        var gate = RexFocusGate()
        // Sent and lost, then chosen offline, the first window last of all.
        for window in windows.prefix(4) { _ = gate.noteSent(window, blockID: window.windowID) }
        gate.connectionClosed()
        for window in windows.dropFirst(4) { gate.hold(window, blockID: window.windowID) }
        gate.hold(windows[0], blockID: "again")
        let held = gate.takeHeld()
        XCTAssertEqual(held.map(\.window), Array(windows.dropFirst()) + [windows[0]])
        XCTAssertEqual(held.last?.blockID, "again")
    }

    func testDiscardedMovesLeaveTheServersFocus() {
        var gate = RexFocusGate()
        gate.hold(window, blockID: "b")
        gate.discardHeld()
        XCTAssertTrue(gate.takeHeld().isEmpty)
        XCTAssertTrue(gate.follows(window, revision: 1))
    }

    func testAClosedWindowIsForgotten() {
        var gate = RexFocusGate()
        gate.hold(window, blockID: "b")
        gate.remove(window)
        XCTAssertTrue(gate.follows(window, revision: 1))
        XCTAssertTrue(gate.takeHeld().isEmpty)
    }
}
