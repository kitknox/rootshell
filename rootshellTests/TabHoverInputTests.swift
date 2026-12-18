import UIKit
import XCTest

final class TabHoverInputTests: XCTestCase {
    func testExactModifierAndCapsLock() {
        let bindings: [(TabHoverPreviewActivation, UIKeyModifierFlags)] = [
            (.shift, .shift), (.command, .command), (.option, .alternate), (.control, .control)
        ]
        for (activation, key) in bindings {
            XCTAssertFalse(activation.isSatisfied(by: []))
            XCTAssertTrue(activation.isSatisfied(by: key.union(.alphaShift)))
            for (_, other) in bindings where key != other {
                XCTAssertFalse(activation.isSatisfied(by: key.union(other)))
                XCTAssertFalse(activation.isSatisfied(by: other))
            }
        }
        XCTAssertTrue(TabHoverPreviewActivation.always.isSatisfied(by: [.shift, .command]))
    }

    func testModifierAfterHoverUsesRemainingDelay() {
        let row = TabHoverInput(tabID: UUID(), source: .sidebar, beganAt: 10)
        XCTAssertEqual(row.showDelay(at: 10, isShowing: false), 0.380)
        XCTAssertEqual(row.showDelay(at: 10.2, isShowing: false), 0.180, accuracy: 0.001)
        XCTAssertEqual(row.showDelay(at: 11, isShowing: false), 0)
        XCTAssertEqual(row.showDelay(at: 10, isShowing: true), 0)
    }

    func testSiblingExitAndDropEligibility() {
        let tab = UUID()
        let pane = TabHoverPreviewSource.sidebarPane(UUID())
        let current = TabHoverInput(tabID: tab, source: pane, beganAt: 1)
        XCTAssertTrue(current.matches(tab, pane))
        XCTAssertFalse(current.matches(tab, .sidebarPane(UUID())))
        XCTAssertFalse(current.matches(tab, .sidebar))
        XCTAssertFalse(current.matches(UUID(), pane))
        XCTAssertFalse(pane.acceptsPaneDrops)
        XCTAssertTrue(TabHoverPreviewSource.sidebar.acceptsPaneDrops)
        XCTAssertTrue(TabHoverPreviewSource.topBar.acceptsPaneDrops)
    }
}
