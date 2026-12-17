import CoreGraphics
import XCTest

final class TerminalKeyboardGeometryTests: XCTestCase {
    func testDockingUsesWindowBottomIncludingNonzeroOrigin() {
        let window = CGRect(x: 80, y: 120, width: 600, height: 700)
        let keyboard = CGRect(x: 80, y: 520, width: 600, height: 300)
        XCTAssertTrue(TerminalKeyboardGeometry.isDocked(keyboard: keyboard, container: window))
        XCTAssertEqual(TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: window), 300)
    }

    func testAnotherWindowsKeyboardDoesNotCountAsCoverage() {
        let window = CGRect(x: 700, y: 100, width: 600, height: 700)
        let keyboard = CGRect(x: 0, y: 500, width: 600, height: 300)
        XCTAssertFalse(TerminalKeyboardGeometry.isDocked(keyboard: keyboard, container: window))
        XCTAssertEqual(TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: window), 0)
    }

    func testFloatingKeyboardDoesNotReserveFullWidth() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 900)
        let keyboard = CGRect(x: 460, y: 640, width: 320, height: 260)
        XCTAssertFalse(TerminalKeyboardGeometry.isDocked(keyboard: keyboard, container: window))
        XCTAssertEqual(TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: window), 0)
        XCTAssertEqual(TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: window, requireFullWidth: false), 260)
    }

    func testLowerTabletopInputDoesNotShrinkUpperTerminal() {
        let terminal = CGRect(x: 0, y: 0, width: 800, height: 420)
        let keyboard = CGRect(x: 0, y: 550, width: 800, height: 350)
        XCTAssertEqual(TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: terminal), 0)
    }

    func testOverlapClampsToTerminalBoundsAfterResize() {
        let terminal = CGRect(x: 20, y: 80, width: 760, height: 640)
        let keyboard = CGRect(x: 0, y: 550, width: 800, height: 350)
        XCTAssertEqual(TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: terminal), 170)
    }

    func testDuoBarMustBeAboveKeysAndSpanCurrentDisplay() {
        let bar = CGRect(x: 0, y: 403, width: 951, height: 44)
        XCTAssertTrue(TerminalKeyboardGeometry.barIsPlaced(bar.offsetBy(dx: 0, dy: 1), expected: bar))
        XCTAssertFalse(TerminalKeyboardGeometry.barIsPlaced(nil, expected: bar))
        XCTAssertFalse(TerminalKeyboardGeometry.barIsPlaced(bar.offsetBy(dx: 0, dy: 44), expected: bar))
        XCTAssertFalse(TerminalKeyboardGeometry.barIsPlaced(bar.insetBy(dx: 80, dy: 0), expected: bar))
        let expanded = CGRect(x: 0, y: 359, width: 951, height: 88)
        XCTAssertFalse(TerminalKeyboardGeometry.barIsPlaced(bar, expected: expanded))
        XCTAssertTrue(TerminalKeyboardGeometry.barIsPlaced(expanded, expected: expanded))
    }

    func testAccessoryHeightIncludedExactlyOnce() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 900)
        let keyboard = CGRect(x: 0, y: 600, width: 800, height: 300)
        let accessory = CGRect(x: 0, y: 556, width: 800, height: 44)
        let combined = TerminalKeyboardGeometry.includingAccessory(keyboard: keyboard, accessory: accessory, container: window)
        XCTAssertEqual(combined.height, 344)
        XCTAssertEqual(TerminalKeyboardGeometry.includingAccessory(keyboard: combined, accessory: accessory, container: window), combined)
    }

    func testInputRegionClipsAgainstAsymmetricSafeArea() {
        let safeBounds = CGRect(x: 24, y: 18, width: 776, height: 848)
        let lowerRegion = CGRect(x: 0, y: 470, width: 800, height: 430)
        XCTAssertEqual(TerminalKeyboardGeometry.inputRegion(lowerRegion, in: safeBounds),
                       CGRect(x: 24, y: 470, width: 776, height: 396))
        XCTAssertEqual(TerminalKeyboardGeometry.inputRegion(nil, in: safeBounds), safeBounds)
        XCTAssertEqual(TerminalKeyboardGeometry.inputRegion(CGRect(x: 0, y: 1000, width: 800, height: 100), in: safeBounds), .zero)
    }
}

final class TerminalKeyboardRecoveryTests: XCTestCase {
    private let frame = CGRect(x: 0, y: 600, width: 800, height: 300)

    func testReturningShowSurvivesOverlayUntilRelease() {
        var recovery = TerminalKeyboardRecovery()
        recovery.observe(frame: frame, isShow: true)
        XCTAssertFalse(recovery.canSchedule(preservingOverlay: true))
        recovery.considerVisibleFrame(frame.offsetBy(dx: 0, dy: 20))
        XCTAssertTrue(recovery.canSchedule(preservingOverlay: false))
        XCTAssertTrue(recovery.confirm(frame: frame, layoutShowsKeys: false))
    }

    func testOverlayHideBeforeReleaseCancelsReturningShow() {
        var recovery = TerminalKeyboardRecovery()
        recovery.observe(frame: frame, isShow: true)
        recovery.cancelPending()
        recovery.considerVisibleFrame(nil)
        XCTAssertFalse(recovery.canSchedule(preservingOverlay: false))
    }

    func testAlreadyVisibleKeysRequireIndependentConfirmationAfterFocusChange() {
        var recovery = TerminalKeyboardRecovery()
        recovery.considerVisibleFrame(frame)
        XCTAssertFalse(recovery.confirm(frame: frame, layoutShowsKeys: false))
        recovery.considerVisibleFrame(frame)
        XCTAssertTrue(recovery.confirm(frame: frame, layoutShowsKeys: true))
        recovery.considerVisibleFrame(frame)
        XCTAssertFalse(recovery.canSchedule(preservingOverlay: false))
    }

    func testCachedFrameAndAnimationCompletionCannotStartRecovery() {
        var recovery = TerminalKeyboardRecovery()
        XCTAssertFalse(recovery.confirm(frame: frame, layoutShowsKeys: true))
        XCTAssertFalse(recovery.isActive)
    }

    func testFocusHandoffCannotPassEvidenceToAnotherPane() {
        var outgoing = TerminalKeyboardRecovery()
        outgoing.observe(frame: frame, isShow: true)
        var incoming = TerminalKeyboardRecovery()
        incoming.observe(frame: frame, isShow: false)
        XCTAssertFalse(incoming.confirm(frame: frame, layoutShowsKeys: false))
        XCTAssertFalse(incoming.isActive)
    }

    func testTransientPresentationCancelledBeforeConfirmation() {
        var recovery = TerminalKeyboardRecovery()
        recovery.observe(frame: frame, isShow: true)
        recovery.cancelPending()
        XCTAssertFalse(recovery.confirm(frame: frame, layoutShowsKeys: true))
        XCTAssertFalse(recovery.isActive)
    }

    func testChangedDestinationCannotReuseShowEvidence() {
        var recovery = TerminalKeyboardRecovery()
        recovery.observe(frame: frame, isShow: true)
        let resized = frame.insetBy(dx: 0, dy: 10)
        recovery.observe(frame: resized, isShow: false)
        XCTAssertFalse(recovery.confirm(frame: resized, layoutShowsKeys: false))
        recovery.observe(frame: frame, isShow: true)
        XCTAssertFalse(recovery.confirm(frame: resized, layoutShowsKeys: true))
        XCTAssertNil(recovery.pendingFrame)
    }

    func testFrameChangeCanRecoverWithIndependentLayoutEvidence() {
        var recovery = TerminalKeyboardRecovery()
        recovery.observe(frame: frame, isShow: false)
        XCTAssertTrue(recovery.confirm(frame: frame, layoutShowsKeys: true))
        XCTAssertTrue(recovery.isActive)
    }

    func testMatchingPresentationRecoversOnceEvenWithDuplicateCallbacks() {
        var recovery = TerminalKeyboardRecovery()
        recovery.observe(frame: frame, isShow: true)
        recovery.observe(frame: frame, isShow: false)
        XCTAssertTrue(recovery.confirm(frame: frame, layoutShowsKeys: false))
        recovery.observe(frame: frame, isShow: true)
        XCTAssertFalse(recovery.confirm(frame: frame, layoutShowsKeys: true))
        XCTAssertTrue(recovery.isActive)
    }
}
