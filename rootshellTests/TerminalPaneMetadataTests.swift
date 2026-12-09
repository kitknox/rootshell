import Foundation
import Observation
import os
import XCTest

final class TerminalPaneMetadataTests: XCTestCase {

    // MARK: - TerminalCommandEchoGate

    func testCommandEchoExactMatchForShortCommandIsOneShot() {
        var gate = TerminalCommandEchoGate()
        let now = Date(timeIntervalSince1970: 1000)
        gate.pendingCommandEcho = ("tmux attach", now.addingTimeInterval(2))

        XCTAssertFalse(gate.consumesCommandEcho("other", now: now))
        XCTAssertTrue(gate.consumesCommandEcho("  tmux attach  ", now: now))
        XCTAssertFalse(gate.consumesCommandEcho("tmux attach", now: now))
    }

    func testCommandEchoPrefixMatchHandlesLongDecoratedTitle() {
        var gate = TerminalCommandEchoGate()
        let now = Date(timeIntervalSince1970: 1000)
        let command = "tmux -CC attach -t my-long-session"
        gate.pendingCommandEcho = (command, now.addingTimeInterval(2))

        XCTAssertTrue(gate.consumesCommandEcho("zsh: tmux -CC attach …", now: now))
        XCTAssertNil(gate.pendingCommandEcho)
    }

    func testCommandEchoExpiresAfterDeadline() {
        var gate = TerminalCommandEchoGate()
        let deadline = Date(timeIntervalSince1970: 1000)
        gate.pendingCommandEcho = ("tmux attach", deadline)

        XCTAssertFalse(gate.consumesCommandEcho("tmux attach", now: deadline.addingTimeInterval(0.01)))
        XCTAssertNil(gate.pendingCommandEcho)
    }

    func testTitleSuppressionClearsAfterDeadline() {
        var gate = TerminalCommandEchoGate()
        let deadline = Date(timeIntervalSince1970: 1000)
        gate.titleSuppressedUntil = deadline

        XCTAssertTrue(gate.suppressesTitleUpdate(now: deadline.addingTimeInterval(-0.5)))
        XCTAssertFalse(gate.suppressesTitleUpdate(now: deadline.addingTimeInterval(0.1)))
        XCTAssertNil(gate.titleSuppressedUntil)
    }

    // MARK: - TerminalWorkingDirectoryHistory

    func testWorkingDirectoryHistoryDeduplicatesAndCapsPerTarget() {
        var history = TerminalWorkingDirectoryHistory()

        for index in 1...14 {
            history.record("/dir/\(index)", targetKey: "host-a")
        }
        history.record("/other", targetKey: "host-b")
        history.record("relative/path", targetKey: "host-a")
        // Re-reporting an older directory promotes it back to index 0.
        history.record("/dir/5", targetKey: "host-a")

        XCTAssertEqual(history.latest, "/dir/5")
        let hostA = history.recentDirectories(forTargetKey: "host-a")
        XCTAssertEqual(hostA.first, "/dir/5")
        XCTAssertFalse(hostA.contains("relative/path"))
        XCTAssertEqual(hostA.filter { $0 == "/dir/5" }.count, 1)
        // 12 cap total across targets, so host-a + host-b <= 12.
        XCTAssertEqual(hostA.count + history.recentDirectories(forTargetKey: "host-b").count, 12)
        XCTAssertEqual(history.recentDirectories(forTargetKey: "host-b"), ["/other"])
    }

    // MARK: - TerminalBackgroundedCache

    func testBackgroundedCacheDefersAndReplaysOnForeground() {
        var liveTitle: String? = "initial"
        var cache = TerminalBackgroundedCache<String?>(initial: nil)

        XCTAssertEqual(
            cache.receive("bg-title", currentLive: liveTitle, isBackgrounded: true),
            .deferred
        )
        XCTAssertEqual(liveTitle, "initial")
        XCTAssertEqual(cache.cached, "bg-title")

        XCTAssertEqual(cache.replay(currentLive: liveTitle), .updated("bg-title"))
        liveTitle = "bg-title"
        XCTAssertEqual(cache.replay(currentLive: liveTitle), .unchanged)
    }

    func testBackgroundedCacheRespectsQuietWindowAndAllowLiveMutation() {
        let liveHealth: String? = "ok"
        var cache = TerminalBackgroundedCache<String?>(initial: "ok")

        XCTAssertEqual(
            cache.receive("degraded", currentLive: liveHealth, isBackgrounded: false, inQuietWindow: true),
            .suppressedByQuietWindow
        )
        XCTAssertEqual(cache.cached, "degraded")
        XCTAssertEqual(cache.replay(currentLive: liveHealth), .updated("degraded"))

        // allowLiveMutation = false (e.g. userOverrideTitle != nil) keeps live unchanged.
        let overriddenTitle: String? = "custom"
        var titleCache = TerminalBackgroundedCache<String?>(initial: nil)
        XCTAssertEqual(
            titleCache.receive("osc", currentLive: overriddenTitle, isBackgrounded: false, allowLiveMutation: false),
            .unchanged
        )
        XCTAssertEqual(titleCache.replay(currentLive: overriddenTitle, allowReplay: false), .unchanged)
    }

    func testBackgroundedCacheDoesNotTriggerObservableOnSuppressedOrUnchangedWrites() {
        let host = ObservableHealthHost()
        let onChangeCount = OSAllocatedUnfairLock(initialState: 0)

        withObservationTracking {
            _ = host.health
        } onChange: {
            onChangeCount.withLock { $0 += 1 }
        }

        // Backgrounded update caches without entering health's _modify/setter.
        XCTAssertTrue(host.applyHealth("degraded", isBackgrounded: true, inQuietWindow: false))
        XCTAssertEqual(host.health, "ok")
        XCTAssertEqual(onChangeCount.withLock { $0 }, 0)

        // Quiet-window update also skips live mutation.
        XCTAssertFalse(host.applyHealth("unreachable", isBackgrounded: false, inQuietWindow: true))
        XCTAssertEqual(host.health, "ok")
        XCTAssertEqual(onChangeCount.withLock { $0 }, 0)

        // Re-evaluating unchanged value in foreground does not wake observers.
        XCTAssertTrue(host.applyHealth("ok", isBackgrounded: false, inQuietWindow: false))
        XCTAssertEqual(onChangeCount.withLock { $0 }, 0)

        // Unchanged foreground replay does not wake observers.
        host.replayHealth()
        XCTAssertEqual(onChangeCount.withLock { $0 }, 0)

        // Actual live change wakes observer once.
        XCTAssertTrue(host.applyHealth("degraded", isBackgrounded: false, inQuietWindow: false))
        XCTAssertEqual(host.health, "degraded")
        XCTAssertEqual(onChangeCount.withLock { $0 }, 1)
    }

    // MARK: - WeakObservationTracker

    func testWeakObservationTrackerPreventsDuplicateIdleRegistrations() {
        let paneA = ObservablePaneMock()
        let paneB = ObservablePaneMock()
        let tracker = WeakObservationTracker()
        let onChangeCount = OSAllocatedUnfairLock(initialState: 0)

        func arm(_ pane: ObservablePaneMock) {
            guard tracker.tryArm(pane) else { return }
            withObservationTracking {
                _ = pane.title
            } onChange: { [weak pane] in
                onChangeCount.withLock { $0 += 1 }
                if let pane {
                    Task { @MainActor in
                        tracker.disarm(pane)
                    }
                }
            }
        }

        // Simulate 20 rapid focus switches between two idle panes.
        for index in 0..<20 {
            arm(index.isMultiple(of: 2) ? paneA : paneB)
        }

        paneA.title = "updated-a"
        XCTAssertEqual(onChangeCount.withLock { $0 }, 1)

        // Disarm runs in the scheduled MainActor task; verify paneB also fires once.
        paneB.title = "updated-b"
        XCTAssertEqual(onChangeCount.withLock { $0 }, 2)
    }

    func testWeakObservationTrackerAllowsRearmAfterDisarm() {
        let pane = ObservablePaneMock()
        let tracker = WeakObservationTracker()
        let onChangeCount = OSAllocatedUnfairLock(initialState: 0)

        func armOnce() {
            guard tracker.tryArm(pane) else { return }
            withObservationTracking {
                _ = pane.title
            } onChange: {
                onChangeCount.withLock { $0 += 1 }
            }
        }

        armOnce()
        armOnce()
        pane.title = "first"
        XCTAssertEqual(onChangeCount.withLock { $0 }, 1)

        tracker.disarm(pane)
        armOnce()
        pane.title = "second"
        XCTAssertEqual(onChangeCount.withLock { $0 }, 2)
    }

    // MARK: - TerminalDeduplicatedProgressBox

    private struct FakeProgress: Equatable {
        let state: String
        let value: Int?
    }

    func testDeduplicatedProgressBoxSuppressesRedundantObservableMutations() {
        let box = TerminalDeduplicatedProgressBox<FakeProgress>(expirationInterval: 60)
        var assignedCount = 0
        box.onAssigned = { assignedCount += 1 }

        let onChangeCount = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = box.value
        } onChange: {
            onChangeCount.withLock { $0 += 1 }
        }

        // First non-nil assignment changes value -> triggers onChange and onAssigned.
        box.value = FakeProgress(state: "indeterminate", value: nil)
        XCTAssertEqual(onChangeCount.withLock { $0 }, 1)
        XCTAssertEqual(assignedCount, 1)

        // Re-arm tracking, then assign an identical heartbeat -> refreshes onAssigned only.
        withObservationTracking {
            _ = box.value
        } onChange: {
            onChangeCount.withLock { $0 += 1 }
        }
        box.value = FakeProgress(state: "indeterminate", value: nil)
        XCTAssertEqual(onChangeCount.withLock { $0 }, 1)
        XCTAssertEqual(assignedCount, 2)

        // Distinct value -> triggers onChange and onAssigned.
        box.value = FakeProgress(state: "set", value: 42)
        XCTAssertEqual(onChangeCount.withLock { $0 }, 2)
        XCTAssertEqual(assignedCount, 3)

        box.tearDown()
        XCTAssertNil(box.value)
        // tearDown clears value before clearing onAssigned so listeners see removal.
        XCTAssertEqual(assignedCount, 4)
    }

    // MARK: - TerminalTitlePublicationThrottle

    func testTitleThrottlePublishesLeadingEdgeAndCoalescesRapidSpinnerBurst() {
        var throttle = TerminalTitlePublicationThrottle(minimumInterval: 0.2, maxScrollDeferral: 0.4)
        var published = "zsh"

        // Leading edge publishes immediately.
        XCTAssertEqual(
            throttle.submit("⠋ Claude", currentPublished: published, now: 10.0, isScrolling: false),
            .publishNow("⠋ Claude")
        )
        published = "⠋ Claude"

        // Rapid 10 Hz updates inside the 200ms window schedule a trailing flush.
        if case .scheduleAfter(let delay1) = throttle.submit(
            "⠙ Claude",
            currentPublished: published,
            now: 10.08,
            isScrolling: false
        ) {
            XCTAssertEqual(delay1, 0.12, accuracy: 0.001)
        } else {
            XCTFail("Expected trailing deferral within minimumInterval")
        }

        if case .scheduleAfter(let delay2) = throttle.submit(
            "⠹ Claude",
            currentPublished: published,
            now: 10.16,
            isScrolling: false
        ) {
            XCTAssertEqual(delay2, 0.04, accuracy: 0.001)
        } else {
            XCTFail("Expected trailing deferral to keep latest spinner frame")
        }
        XCTAssertTrue(throttle.hasPendingValue)

        // Polling at t = 10.20 publishes the latest coalesced value.
        XCTAssertEqual(
            throttle.pollDue(currentPublished: published, now: 10.20, isScrolling: false),
            .publishNow("⠹ Claude")
        )
        XCTAssertFalse(throttle.hasPendingValue)
    }

    func testTitleThrottleDefersDuringShortScrollAndFlushesImmediatelyOnScrollEnd() {
        var throttle = TerminalTitlePublicationThrottle(minimumInterval: 0.2, maxScrollDeferral: 0.4)
        let published = "zsh"

        // Active scroll defers even on a fresh leading edge, up to maxScrollDeferral.
        if case .scheduleAfter(let delay) = throttle.submit(
            "⠋ Working",
            currentPublished: published,
            now: 20.0,
            isScrolling: true
        ) {
            XCTAssertEqual(delay, 0.4, accuracy: 0.001)
        } else {
            XCTFail("Expected scroll deferral")
        }

        // Scroll ends 120ms later: pollDue flushes immediately since rate interval allows.
        XCTAssertEqual(
            throttle.pollDue(currentPublished: published, now: 20.12, isScrolling: false),
            .publishNow("⠋ Working")
        )
    }

    func testTitleThrottleRespectsMaxScrollDeferralDuringContinuousScroll() {
        var throttle = TerminalTitlePublicationThrottle(minimumInterval: 0.2, maxScrollDeferral: 0.4)
        var published = "zsh"

        _ = throttle.submit("frame-1", currentPublished: published, now: 30.0, isScrolling: true)
        _ = throttle.submit("frame-2", currentPublished: published, now: 30.2, isScrolling: true)

        // At t = 30.4 (maxScrollDeferral reached), continuous scroll still publishes.
        XCTAssertEqual(
            throttle.pollDue(currentPublished: published, now: 30.4, isScrolling: true),
            .publishNow("frame-2")
        )
        published = "frame-2"

        // Next update during the same continuous scroll starts a fresh 0.4s window.
        if case .scheduleAfter(let delay) = throttle.submit(
            "frame-3",
            currentPublished: published,
            now: 30.5,
            isScrolling: true
        ) {
            XCTAssertEqual(delay, 0.3, accuracy: 0.001)
        } else {
            XCTFail("Expected bounded deferral on subsequent continuous-scroll frame")
        }
    }

    func testTitleThrottleCancelsPendingWhenCandidateRevertsToPublished() {
        var throttle = TerminalTitlePublicationThrottle(minimumInterval: 0.2, maxScrollDeferral: 0.4)
        let published = "zsh"

        _ = throttle.submit("transient", currentPublished: published, now: 40.0, isScrolling: true)
        XCTAssertTrue(throttle.hasPendingValue)

        XCTAssertEqual(
            throttle.submit("zsh", currentPublished: published, now: 40.05, isScrolling: true),
            .noop
        )
        XCTAssertFalse(throttle.hasPendingValue)
        XCTAssertEqual(throttle.pollDue(currentPublished: published, now: 40.5, isScrolling: false), .noop)
    }

    func testTitleThrottleHoldForBackgroundRetainsAndCancelsWithoutPublishing() {
        var throttle = TerminalTitlePublicationThrottle(minimumInterval: 0.2, maxScrollDeferral: 0.4)
        let published = "A"

        throttle.holdForBackground("B", currentPublished: published)
        XCTAssertTrue(throttle.hasPendingValue)
        XCTAssertEqual(throttle.pendingValue, "B")

        // Reverting back to the published title while backgrounded cancels the pending replay.
        throttle.holdForBackground("A", currentPublished: published)
        XCTAssertFalse(throttle.hasPendingValue)

        // A new title held while backgrounded publishes cleanly once polled in foreground.
        throttle.holdForBackground("C", currentPublished: published)
        XCTAssertEqual(
            throttle.pollDue(currentPublished: published, now: 50.0, isScrolling: false),
            .publishNow("C")
        )
    }

    func testTitleThrottleClearsScrollDeadlineWhenScrollEndsWithoutPendingValue() {
        var throttle = TerminalTitlePublicationThrottle(minimumInterval: 0.2, maxScrollDeferral: 0.4)
        var published = "zsh"

        // Publish at the 0.4s continuous-scroll cap, leaving pendingValue == nil
        // while scrollDeferralStartUptime was stamped at 30.4.
        _ = throttle.submit("frame-1", currentPublished: published, now: 30.0, isScrolling: true)
        XCTAssertEqual(
            throttle.pollDue(currentPublished: published, now: 30.4, isScrolling: true),
            .publishNow("frame-1")
        )
        published = "frame-1"
        XCTAssertFalse(throttle.hasPendingValue)

        // Ending the scroll clears scrollDeferralStartUptime even with no pending value.
        throttle.noteScrollingEnded()

        // After a quiet gap > 0.4s, a fresh scroll gesture gets a full 0.4s deferral window.
        if case .scheduleAfter(let delay) = throttle.submit(
            "frame-2",
            currentPublished: published,
            now: 32.0,
            isScrolling: true
        ) {
            XCTAssertEqual(delay, 0.4, accuracy: 0.001)
        } else {
            XCTFail("Expected fresh scroll gesture to defer for full maxScrollDeferral")
        }
    }
}

@MainActor
@Observable
private final class ObservableHealthHost {
    var health: String? = "ok"
    @ObservationIgnored var cache = TerminalBackgroundedCache<String?>(initial: "ok")

    @discardableResult
    func applyHealth(_ value: String?, isBackgrounded: Bool, inQuietWindow: Bool) -> Bool {
        switch cache.receive(
            value,
            currentLive: health,
            isBackgrounded: isBackgrounded,
            inQuietWindow: inQuietWindow
        ) {
        case .suppressedByQuietWindow:
            return false
        case .updated(let next):
            health = next
            return true
        case .deferred, .unchanged:
            return true
        }
    }

    func replayHealth() {
        if case .updated(let next) = cache.replay(currentLive: health) {
            health = next
        }
    }
}

@MainActor
@Observable
private final class ObservablePaneMock {
    var title: String = "initial"
}
