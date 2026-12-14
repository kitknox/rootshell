import GameController
import UIKit
import XCTest

@MainActor
final class TerminalKeyRepeatManagerTests: XCTestCase {
    private final class Key: UIKey {
        let usage: UIKeyboardHIDUsage

        init(_ usage: UIKeyboardHIDUsage) {
            self.usage = usage
            super.init()
        }

        required init?(coder: NSCoder) { fatalError("Not used by tests") }
        override var keyCode: UIKeyboardHIDUsage { usage }
    }

    private final class Press: UIPress {
        var hardwareKey: UIKey?
        var currentPhase: UIPress.Phase = .began
        var eventTime = ProcessInfo.processInfo.systemUptime

        @MainActor
        init(_ usage: UIKeyboardHIDUsage) {
            hardwareKey = Key(usage)
            super.init()
        }

        override var key: UIKey? { hardwareKey }
        override var phase: UIPress.Phase { currentPhase }
        override var timestamp: TimeInterval { eventTime }
    }

    func testReleaseDuringTextDidChangeCannotRearmRepeat() {
        let manager = TerminalKeyRepeatManager { _ in nil }
        let b = Press(.keyboardB)
        manager.begin(b)
        // UIKit reenters pressesEnded before the printable handler returns.
        manager.stopIfMatches(b)
        manager.start(for: b) { XCTFail("Released B repeated") }
        XCTAssertNil(manager.timer)
    }

    func testNestedPressOwnsRepeatEvenWhenBothKeysAreT() throws {
        let manager = TerminalKeyRepeatManager { _ in true }
        let first = Press(.keyboardT), second = Press(.keyboardT)
        var repeats = 0
        manager.begin(first)
        manager.stopIfMatches(first)
        manager.begin(second)
        manager.start(for: second) { repeats += 1 }
        manager.start(for: first) { XCTFail("First T stole repeat from the second") }
        try XCTUnwrap(manager.timer).fire()
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        manager.stop()
    }

    func testPhysicalReleaseDuringUIKitGapPreventsAllElevenExtraBs() throws {
        var down = true
        let manager = TerminalKeyRepeatManager { usage in
            XCTAssertEqual(usage, .keyboardB)
            return down
        }
        let b = Press(.keyboardB)
        manager.begin(b)
        var output = "b"
        manager.start(for: b) { output += "b" }
        // #797: B up at 70 ms, no UIKit callbacks until 570 ms.
        down = false
        try XCTUnwrap(manager.timer).fire() // 225 ms delay
        for _ in stride(from: 255, through: 555, by: 30) { manager.timer?.fire() }
        XCTAssertEqual(output, "b")
        XCTAssertNil(manager.timer)
    }

    func testHeldKeyRepeatsUntilPhysicalReleaseOrDisconnect() throws {
        for released in [false, nil] as [Bool?] {
            var down: Bool? = true
            let manager = TerminalKeyRepeatManager { _ in down }
            let b = Press(.keyboardB)
            manager.begin(b)
            var output = "b"
            manager.start(for: b) { output += "b" }
            try XCTUnwrap(manager.timer).fire()
            let tick = try XCTUnwrap(manager.timer)
            manager.stopIfMatches(Press(.keyboardE))
            for _ in 0..<11 { tick.fire() }
            XCTAssertEqual(output, String(repeating: "b", count: 12))
            down = released
            tick.fire()
            XCTAssertEqual(output.count, 12)
            XCTAssertFalse(tick.isValid)
            XCTAssertNil(manager.timer)
        }
    }

    func testUnsupportedButtonUsesUIKitAndAcceptsKeylessRelease() throws {
        let manager = TerminalKeyRepeatManager { _ in nil }
        let b = Press(.keyboardB)
        manager.begin(b)
        var repeats = 0
        manager.start(for: b) { repeats += 1 }
        try XCTUnwrap(manager.timer).fire()
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        b.hardwareKey = nil
        manager.stopIfMatches(b)
        XCTAssertNil(manager.timer)
    }

    func testUIKitPressEndedWithoutResponderCallback() throws {
        let manager = TerminalKeyRepeatManager { _ in nil }
        let b = Press(.keyboardB)
        manager.begin(b)
        manager.start(for: b) { XCTFail("Ended press repeated") }
        b.currentPhase = .ended
        try XCTUnwrap(manager.timer).fire()
        XCTAssertNil(manager.timer)
    }

    func testDeallocatedPressStopsRepeatWithoutKeyUp() throws {
        let manager = TerminalKeyRepeatManager { _ in nil }
        var b: Press? = Press(.keyboardB)
        manager.begin(try XCTUnwrap(b))
        manager.start(for: try XCTUnwrap(b)) { XCTFail("Orphaned press repeated") }
        try XCTUnwrap(manager.timer).fire()
        let tick = try XCTUnwrap(manager.timer)
        b = nil
        tick.fire()
        XCTAssertFalse(tick.isValid)
        XCTAssertNil(manager.timer)
    }

    func testRemoteKeyCanRepeatWithAnIdlePhysicalKeyboard() throws {
        let manager = TerminalKeyRepeatManager { _ in false }
        let b = Press(.keyboardB)
        manager.begin(b)
        var repeats = 0
        manager.start(for: b) { repeats += 1 }
        TerminalKeyRepeatManager.notePhysicalRelease(.keyE)
        try XCTUnwrap(manager.timer).fire()
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        manager.stopIfMatches(b)
        XCTAssertNil(manager.timer)
    }

    func testPhysicalTapEntirelyBetweenPollsStopsRepeat() throws {
        let manager = TerminalKeyRepeatManager { _ in false }
        let b = Press(.keyboardB)
        manager.begin(b)
        manager.start(for: b) { XCTFail("Short physical tap repeated") }
        // GC saw down and up before the 225 ms poll. Both polls see up.
        TerminalKeyRepeatManager.notePhysicalRelease(.keyB)
        try XCTUnwrap(manager.timer).fire()
        XCTAssertNil(manager.timer)
    }

    func testPhysicalReleaseBeforeUIKitDeliversDownStopsRepeat() throws {
        let manager = TerminalKeyRepeatManager { _ in false }
        let b = Press(.keyboardB)
        b.eventTime -= 0.040
        TerminalKeyRepeatManager.notePhysicalRelease(.keyB)
        manager.begin(b)
        manager.start(for: b) { XCTFail("Already released B repeated") }
        // Changes to UIPress after began must not move the start of the tap.
        b.eventTime += 0.060
        try XCTUnwrap(manager.timer).fire()
        XCTAssertNil(manager.timer)
    }

    func testQueuedReleaseOfPreviousTapDoesNotCancelHeldBackspace() throws {
        var down = false
        let manager = TerminalKeyRepeatManager { _ in down }
        let tap = Press(.keyboardDeleteOrBackspace)
        manager.begin(tap)
        manager.stopIfMatches(tap)
        let hold = Press(.keyboardDeleteOrBackspace)
        manager.begin(hold)
        var repeats = 0
        manager.start(for: hold) { repeats += 1 }
        // The GC queue drains the previous up followed by the new down.
        TerminalKeyRepeatManager.notePhysicalRelease(.deleteOrBackspace)
        down = true
        try XCTUnwrap(manager.timer).fire()
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        down = false
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        XCTAssertNil(manager.timer)
    }

    func testOlderPhysicalReleaseDoesNotCancelNewRemoteHold() throws {
        TerminalKeyRepeatManager.notePhysicalRelease(.keyB)
        let manager = TerminalKeyRepeatManager { _ in false }
        let b = Press(.keyboardB)
        manager.begin(b)
        var repeats = 0
        manager.start(for: b) { repeats += 1 }
        try XCTUnwrap(manager.timer).fire()
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        manager.stopIfMatches(b)
    }

    func testGameControllerDownMayArriveAfterUIKit() throws {
        var down = false
        let manager = TerminalKeyRepeatManager { _ in down }
        let b = Press(.keyboardB)
        manager.begin(b)
        var repeats = 0
        manager.start(for: b) { repeats += 1 }
        down = true
        try XCTUnwrap(manager.timer).fire()
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(repeats, 1)
        manager.stop()
    }

    func testFocusResetOrNewKeyCancelsEvenBeforeRepeatIsArmed() {
        let manager = TerminalKeyRepeatManager { _ in true }
        let b = Press(.keyboardB)
        manager.begin(b)
        manager.stop()
        manager.start(for: b) { XCTFail("B repeated after focus reset") }
        XCTAssertNil(manager.timer)

        manager.begin(b)
        manager.begin(Press(.keyboardE))
        manager.start(for: b) { XCTFail("B repeated after E") }
        XCTAssertNil(manager.timer)
    }

    func testRepeatUsesTheTimingInEffectWhenItIsArmed() throws {
        var timing = KeyRepeatTiming(delay: 0.5, interval: 0.08)
        let manager = TerminalKeyRepeatManager(isPressed: { _ in true }, timing: { timing })
        let b = Press(.keyboardB)
        manager.begin(b)
        manager.start(for: b) {}
        XCTAssertEqual(try XCTUnwrap(manager.timer).fireDate.timeIntervalSinceNow, 0.5, accuracy: 0.05)
        try XCTUnwrap(manager.timer).fire()
        XCTAssertEqual(try XCTUnwrap(manager.timer).timeInterval, 0.08, accuracy: 0.0001)
        manager.stop()

        // A setting changed between presses applies to the next one.
        timing = KeyRepeatTiming(delay: 0.2, interval: 0.02)
        let e = Press(.keyboardE)
        manager.begin(e)
        manager.start(for: e) {}
        XCTAssertEqual(try XCTUnwrap(manager.timer).fireDate.timeIntervalSinceNow, 0.2, accuracy: 0.05)
        manager.stop()
    }

    func testRepeatTurnedOffNeverArms() {
        let manager = TerminalKeyRepeatManager(isPressed: { _ in true },
                                               timing: { KeyRepeatTiming(isEnabled: false, delay: 0.225, interval: 0.03) })
        let b = Press(.keyboardB)
        manager.begin(b)
        manager.start(for: b) { XCTFail("B repeated with key repeat off") }
        XCTAssertNil(manager.timer)
    }
}
