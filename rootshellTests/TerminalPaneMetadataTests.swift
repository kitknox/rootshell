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
