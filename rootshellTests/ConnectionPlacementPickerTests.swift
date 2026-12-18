import UIKit
import XCTest

@MainActor
final class ConnectionPlacementPickerTests: XCTestCase {
    private typealias Picker = ConnectionPlacementPicker

    func testAvailablePlacements() {
        XCTAssertEqual(ConnectionPaneOptions.tabOnly.choices, [.newTab])
        XCTAssertEqual(ConnectionPaneOptions.floating.choices, [.newTab, .floating])
        XCTAssertEqual(ConnectionPaneOptions.all.choices, [.newTab, .splitRight, .splitDown, .floating])
    }

    func testWindowAvailabilityIsIndependentOfSplitSupport() {
        XCTAssertEqual(ConnectionPaneOptions.tabOnly.choices(includingWindow: true), [.newTab, .newWindow])
        XCTAssertEqual(ConnectionPaneOptions.floating.choices(includingWindow: true), [.newTab, .newWindow, .floating])
        XCTAssertEqual(ConnectionPaneOptions.all.choices(includingWindow: false), ConnectionPaneOptions.all.choices)
    }

    func testCompactIconsAreAvailable() {
        for placement in ConnectionPlacement.allCases {
            XCTAssertNotNil(UIImage(systemName: placement.symbol), placement.symbol)
        }
    }

    func testEnglishFitsDuoOuterDisplayAndSmallPhone() {
        let width = Picker.minimumWidth(for: ["New Tab", "Right", "Down", "Float"])
        XCTAssertLessThanOrEqual(width, 340)
        XCTAssertLessThanOrEqual(width, 375 - 32)
    }

    func testFivePlacementsFitCompactWindow() {
        let choices = ConnectionPaneOptions.all.choices(includingWindow: true)
        XCTAssertEqual(choices, [.newTab, .newWindow, .splitRight, .splitDown, .floating])
        XCTAssertLessThanOrEqual(Picker.minimumWidth(for: ["Tab", "Window", "Right", "Down", "Float"]), 340)
    }

    func testWideTranslationsAndLongLabelsExceedTextWidth() {
        let spanish = ["Nueva pestaña", "Derecha", "Abajo", "Flotante"]
        XCTAssertGreaterThan(Picker.minimumWidth(for: spanish), 375 - 32)
        let profiles = ["New Tab", "New Window", "Right", "Down", "Float"]
        XCTAssertGreaterThan(Picker.minimumWidth(for: profiles), 460 - 32)
    }
}
