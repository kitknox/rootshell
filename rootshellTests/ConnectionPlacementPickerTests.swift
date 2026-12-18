import XCTest

@MainActor
final class ConnectionPlacementPickerTests: XCTestCase {
    private typealias Picker = ConnectionPlacementPicker<ConnectionPlacement>

    func testAvailablePlacements() {
        XCTAssertEqual(ConnectionPaneOptions.tabOnly.choices, [.newTab])
        XCTAssertEqual(ConnectionPaneOptions.floating.choices, [.newTab, .floating])
        XCTAssertEqual(ConnectionPaneOptions.all.choices, [.newTab, .splitRight, .splitDown, .floating])
    }

    func testEnglishFitsDuoOuterDisplayAndSmallPhone() {
        let width = Picker.minimumWidth(for: ["New Tab", "Right", "Down", "Float"])
        XCTAssertLessThanOrEqual(width, 466 - 32)
        XCTAssertLessThanOrEqual(width, 375 - 32)
    }

    func testWideTranslationsAndNewWindowRequireMenuWhenConstrained() {
        let spanish = ["Nueva pestaña", "Derecha", "Abajo", "Flotante"]
        XCTAssertGreaterThan(Picker.minimumWidth(for: spanish), 375 - 32)
        let profiles = ["New Tab", "New Window", "Right", "Down", "Float"]
        XCTAssertGreaterThan(Picker.minimumWidth(for: profiles), 460 - 32)
    }
}
