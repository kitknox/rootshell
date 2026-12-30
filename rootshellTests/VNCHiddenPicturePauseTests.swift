import XCTest

@MainActor
final class VNCHiddenPicturePauseTests: XCTestCase {
    @MainActor
    private final class Session {
        var canPause = true
        var acceptsPause = true
        var pauseGate: CheckedContinuation<Void, Never>?
        var holdsPause = false
        var resumeGate: CheckedContinuation<Void, Never>?
        var holdsResume = false
        /// Checks that found pictures to pause.
        var checks = 0
        var log: [String] = []

        func makePause(interval: Duration = .milliseconds(1)) -> VNCHiddenPicturePause {
            VNCHiddenPicturePause(
                interval: interval,
                canPause: {
                    if self.canPause { self.checks += 1 }
                    return self.canPause
                },
                pause: {
                    self.log.append("pause")
                    if self.holdsPause { await withCheckedContinuation { self.pauseGate = $0 } }
                    return self.acceptsPause
                },
                resume: {
                    if self.holdsResume { await withCheckedContinuation { self.resumeGate = $0 } }
                    self.log.append(Task.isCancelled ? "cut" : "resume")
                })
        }

        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<2_000 where !condition() {
                try? await Task.sleep(for: .milliseconds(1))
            }
            return condition()
        }
    }

    func testQuickLookAtAnotherTabDoesNotPause() async {
        let session = Session()
        let pause = session.makePause(interval: .seconds(60))
        pause.setHidden(true)
        pause.setHidden(false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log, [])
    }

    func testPausesWhileHiddenAndResumesOnce() async {
        let session = Session()
        let pause = session.makePause()
        pause.setHidden(true)
        pause.setHidden(true)
        let paused = await session.wait { session.log.contains("pause") }
        XCTAssertTrue(paused)
        pause.setHidden(false)
        pause.setHidden(false)
        let resumed = await session.wait { session.log.last == "resume" }
        XCTAssertTrue(resumed)
        let count = session.log.count
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log.count, count)
        XCTAssertEqual(session.log.filter { $0 == "resume" }.count, 1)
    }

    func testReturnWaitsForThePauseBeingSent() async {
        let session = Session()
        session.holdsPause = true
        let pause = session.makePause()
        pause.setHidden(true)
        let sending = await session.wait { session.pauseGate != nil }
        XCTAssertTrue(sending)
        pause.setHidden(false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log, ["pause"])
        session.pauseGate?.resume()
        let resumed = await session.wait { session.log == ["pause", "resume"] }
        XCTAssertTrue(resumed)
    }

    func testHidingAgainDoesNotCutTheResumeShort() async {
        let session = Session()
        session.holdsResume = true
        let pause = session.makePause()
        pause.setHidden(true)
        _ = await session.wait { session.log.contains("pause") }
        pause.setHidden(false)
        let resuming = await session.wait { session.resumeGate != nil }
        XCTAssertTrue(resuming)
        pause.setHidden(true)
        pause.setHidden(false)
        session.holdsResume = false
        session.resumeGate?.resume()
        let resumed = await session.wait { session.log.last != "pause" }
        XCTAssertTrue(resumed)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log.filter { $0 != "pause" }, ["resume"])
    }

    func testShowingBrieflyStillResumes() async {
        let session = Session()
        let pause = session.makePause()
        pause.setHidden(true)
        _ = await session.wait { session.log.contains("pause") }
        // All before the first resume can start.
        pause.setHidden(false)
        pause.setHidden(true)
        pause.setHidden(false)
        let resumed = await session.wait { session.log.last != "pause" }
        XCTAssertTrue(resumed)
        XCTAssertEqual(session.log.last, "resume")
    }

    func testPaneThatConnectsWhileHiddenDrawsFirst() async {
        let session = Session()
        session.canPause = false
        let pause = session.makePause()
        pause.setHidden(true)
        try? await Task.sleep(for: .milliseconds(20))
        session.canPause = true
        session.holdsPause = true
        let sending = await session.wait { session.pauseGate != nil }
        XCTAssertTrue(sending)
        XCTAssertEqual(session.checks, 2)
        pause.stop()
        session.pauseGate?.resume()
    }

    func testReconnectWhileHiddenDrawsFirst() async {
        let session = Session()
        session.holdsPause = true
        let pause = session.makePause()
        pause.setHidden(true)
        pause.connectionLost()
        let sending = await session.wait { session.pauseGate != nil }
        XCTAssertTrue(sending)
        // One on hiding, which the lost connection voids, and two after it.
        XCTAssertEqual(session.checks, 3)
        pause.stop()
        session.pauseGate?.resume()
    }

    func testNextConnectionIsNotResumed() async {
        let session = Session()
        let pause = session.makePause()
        pause.setHidden(true)
        _ = await session.wait { session.log.contains("pause") }
        session.canPause = false
        pause.connectionLost()
        pause.setHidden(false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(session.log.contains("resume"))
    }

    func testPauseSentOnALostConnectionIsNotResumed() async {
        let session = Session()
        session.holdsPause = true
        let pause = session.makePause()
        pause.setHidden(true)
        let sending = await session.wait { session.pauseGate != nil }
        XCTAssertTrue(sending)
        pause.connectionLost()
        pause.setHidden(false)
        session.pauseGate?.resume()
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log, ["pause"])
    }

    func testPictureInPictureResumesAndPausesAgainAfterIt() async {
        let session = Session()
        let pause = session.makePause()
        pause.setHidden(true)
        _ = await session.wait { session.log.contains("pause") }
        session.canPause = false
        let resumed = await session.wait { session.log.last == "resume" }
        XCTAssertTrue(resumed)
        session.canPause = true
        let paused = await session.wait { session.log.last == "pause" }
        XCTAssertTrue(paused)
        pause.stop()
    }

    func testServerThatCannotPauseIsNeverResumed() async {
        let session = Session()
        session.acceptsPause = false
        let pause = session.makePause()
        pause.setHidden(true)
        let asked = await session.wait { session.log.count > 1 }
        XCTAssertTrue(asked)
        pause.setHidden(false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(session.log.contains("resume"))
    }

    func testStopEndsTheChecks() async {
        let session = Session()
        let pause = session.makePause()
        pause.setHidden(true)
        _ = await session.wait { session.log.contains("pause") }
        pause.stop()
        try? await Task.sleep(for: .milliseconds(20))
        let count = session.log.count
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log.count, count)
        // A closed pane can still be told that it shows or hides.
        pause.setHidden(false)
        pause.setHidden(true)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(session.log.count, count)
    }
}
