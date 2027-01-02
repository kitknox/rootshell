import Foundation
import XCTest

final class ReturnWindowPolicyTests: XCTestCase {
    private func matches(
        inactiveFor: TimeInterval = 5,
        commandIsDown: Bool = false,
        mouseButtonAge: TimeInterval = 2,
        keyDownAge: TimeInterval = 0.15,
        modifierAge: TimeInterval = 0.05
    ) -> Bool {
        ReturnWindowPolicy.matchesAppSwitch(
            inactiveFor: inactiveFor, commandIsDown: commandIsDown,
            mouseButtonAge: mouseButtonAge, keyDownAge: keyDownAge, modifierAge: modifierAge
        )
    }

    func testCommandTabAfterUsingAnotherApp() {
        XCTAssertTrue(matches())
        // The user can linger in the switcher before releasing Command.
        XCTAssertTrue(matches(mouseButtonAge: 8, keyDownAge: 4))
    }

    func testReturnInAppExposeWinsEvenImmediatelyAfterReleasingCommand() {
        XCTAssertFalse(matches(keyDownAge: 0.01, modifierAge: 0.05))
        XCTAssertFalse(matches(keyDownAge: 0.05, modifierAge: 0.05))
    }

    func testClickWinsEvenIfModifierReleasedDuringActivation() {
        XCTAssertFalse(matches(mouseButtonAge: 0.01))
        XCTAssertFalse(matches(mouseButtonAge: 0.10))
    }

    func testStaleInputCannotRestoreWindow() {
        XCTAssertFalse(matches(keyDownAge: 1, modifierAge: 0.6))
        // The key press that switched away cannot also switch us back.
        XCTAssertFalse(matches(inactiveFor: 0.10, keyDownAge: 0.15))
    }

    func testCommandStillHeldIsNotASwitcherDismissal() {
        XCTAssertFalse(matches(commandIsDown: true))
    }
}
