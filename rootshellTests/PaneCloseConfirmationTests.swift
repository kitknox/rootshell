import XCTest

final class PaneCloseConfirmationTests: XCTestCase {
    func testLastPaneOnlyClosesItsOwnWindowWhenAnotherInteractiveWindowExists() {
        func target(_ owner: String?, _ windows: [String]) -> String? {
            PaneCloseConfirmationPolicy.windowToClose(ownerID: owner, windows: windows) {
                $0 == "mirror" ? nil : $0
            }
        }
        XCTAssertNil(target("main", ["main"]))
        XCTAssertNil(target("main", ["main", "mirror"]))
        XCTAssertEqual(target("second", ["main", "second"]), "second")
        XCTAssertEqual(target("main", ["second", "mirror", "main"]), "main")
        XCTAssertNil(target("mirror", ["second", "mirror", "main"]))
        XCTAssertNil(target("gone", ["main", "second"]))
        XCTAssertNil(target(nil, ["main", "second"]))
    }

    func testPendingTargetSurvivesFocusOrderChangesButNotRemoval() {
        let target = UUID()
        let other = UUID()
        XCTAssertTrue(PaneCloseConfirmationPolicy.targetExists(
            pendingID: target, livePaneIDs: [target, other]))
        XCTAssertTrue(PaneCloseConfirmationPolicy.targetExists(
            pendingID: target, livePaneIDs: [other, target]))
        XCTAssertFalse(PaneCloseConfirmationPolicy.targetExists(
            pendingID: target, livePaneIDs: [other]))
        XCTAssertFalse(PaneCloseConfirmationPolicy.targetExists(
            pendingID: target, livePaneIDs: []))
        XCTAssertFalse(PaneCloseConfirmationPolicy.targetExists(
            pendingID: nil, livePaneIDs: [other]))
    }

    func testConfirmationRequiresEnabledSettingAndMultiplePanes() {
        XCTAssertFalse(PaneCloseConfirmationPolicy.shouldConfirm(isEnabled: false, paneCount: 2))
        XCTAssertFalse(PaneCloseConfirmationPolicy.shouldConfirm(isEnabled: true, paneCount: 0))
        XCTAssertFalse(PaneCloseConfirmationPolicy.shouldConfirm(isEnabled: true, paneCount: 1))
        XCTAssertTrue(PaneCloseConfirmationPolicy.shouldConfirm(isEnabled: true, paneCount: 2))
        XCTAssertTrue(PaneCloseConfirmationPolicy.shouldConfirm(isEnabled: true, paneCount: 4))
    }

    func testTabConfirmationSkipsMultiplexerTabs() {
        XCTAssertFalse(PaneCloseConfirmationPolicy.closeTabNeedsConfirm(isEnabled: false, closesViaMultiplexer: false))
        XCTAssertFalse(PaneCloseConfirmationPolicy.closeTabNeedsConfirm(isEnabled: false, closesViaMultiplexer: true))
        XCTAssertFalse(PaneCloseConfirmationPolicy.closeTabNeedsConfirm(isEnabled: true, closesViaMultiplexer: true))
        XCTAssertTrue(PaneCloseConfirmationPolicy.closeTabNeedsConfirm(isEnabled: true, closesViaMultiplexer: false))
    }
}
