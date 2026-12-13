import Foundation
import XCTest

nonisolated final class ExternalPreviewLayoutTests: XCTestCase {
    func testPortraitPreviewUsesHeightWithoutResizingStage() {
        let stage = CGSize(width: 1440, height: 810)
        let available = CGSize(width: 368, height: 486)
        let layout = ExternalPreviewLayout(stage: stage, available: available, zoom: nil,
                                          center: CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(layout.scale * stage.height, available.height, accuracy: 0.001)
        XCTAssertEqual(layout.origin.x, -248, accuracy: 0.001)
        XCTAssertEqual(layout.visible.midX, 0.5, accuracy: 0.001)
        XCTAssertEqual(layout.visible.height, 1, accuracy: 0.001)
        XCTAssertEqual(layout.visible.width * layout.scale * stage.width, available.width, accuracy: 0.001)
    }

    func testOverviewPanningClampsToBothPageEdges() {
        let stage = CGSize(width: 1440, height: 810)
        let available = CGSize(width: 360, height: 405)
        let start = ExternalPreviewLayout(stage: stage, available: available, zoom: 5,
                                         center: CGPoint(x: -1, y: 0))
        XCTAssertEqual(start.zoom, 4)
        XCTAssertEqual(start.origin, .zero)
        XCTAssertEqual(start.visible, CGRect(x: 0, y: 0, width: 0.25, height: 0.5))
        let end = ExternalPreviewLayout(stage: stage, available: available, zoom: 4,
                                       center: CGPoint(x: 1, y: 2))
        XCTAssertEqual(end.origin, CGPoint(x: -1080, y: -405))
        XCTAssertEqual(end.visible.maxX, 1)
        XCTAssertEqual(end.visible.maxY, 1)
    }

    func testBrowserDragPreviewAndReleaseAgreeAtBottomEdge() {
        let stage = CGSize(width: 1440, height: 810)
        let space = CGSize(width: 382, height: 350)
        let initial = ExternalPreviewLayout(stage: stage, available: space, zoom: 4, center: .zero)
        for y: CGFloat in [0, 0.5, 0.85, 1, 1.2] {
            let location = CGPoint(x: 0.4, y: y)
            let outline = initial.visibleRect(centeredAt: location)
            let released = ExternalPreviewLayout(stage: stage, available: space, zoom: 4, center: location)
            XCTAssertEqual(outline, released.visible)
            XCTAssertLessThanOrEqual(outline.maxY, 1)
            XCTAssertEqual(released.origin.y, -outline.minY * stage.height * released.scale, accuracy: 0.001)
        }
    }

    func testFitAndLandscapeShowTheWholePageEvenAfterPanning() {
        for size in [CGSize(width: 360, height: 405), CGSize(width: 800, height: 225)] {
            let layout = ExternalPreviewLayout(stage: CGSize(width: 1440, height: 810), available: size,
                                              zoom: size.width > size.height ? nil : 1, center: .zero)
            XCTAssertEqual(layout.zoom, 1)
            XCTAssertEqual(layout.visible, CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertGreaterThanOrEqual(layout.origin.x, 0)
            XCTAssertGreaterThanOrEqual(layout.origin.y, 0)
        }
    }

    func testViewportClearsControlsAfterKeyboardAndToolbarReservation() {
        let stage = CGSize(width: 1440, height: 810)
        // Phone, folded device, landscape above a keyboard, tablet and split window.
        for (w, h) in [(320, 196), (382, 578), (760, 110), (720, 212), (1024, 690), (360, 268)] {
            let space = CGSize(width: w, height: h)
            let r = ExternalPreviewRegions(space: space, stage: stage, deviceBar: nil)
            let visible = CGRect(origin: .zero, size: r.viewport)
            XCTAssertFalse(visible.intersects(r.controls))
            XCTAssertEqual(visible.union(r.controls), CGRect(origin: .zero, size: space))
            XCTAssertGreaterThanOrEqual(r.controls.height, 44)
            if w > 500 && h < 220 {
                XCTAssertEqual(r.viewport.height, space.height)
                XCTAssertEqual(r.controls.minX, visible.maxX)
            }
        }
    }

    func testTerminalPromptStaysVisibleAcrossKeyboardSizes() {
        let stage = CGSize(width: 1440, height: 810)
        for height: CGFloat in [720, 298, 186, 112] {
            let r = ExternalPreviewRegions(space: CGSize(width: 390, height: height),
                                           stage: stage, deviceBar: nil)
            let layout = ExternalPreviewLayout(stage: stage, available: r.viewport, zoom: 3,
                                               center: CGPoint(x: 0, y: 1))
            XCTAssertEqual(layout.visible.minX, 0)
            XCTAssertEqual(layout.visible.maxY, 1, accuracy: 0.001)
            XCTAssertEqual(layout.zoom, 3)
        }
    }

    func testBrowserAddressRemainsBelowZoomAndAboveKeyboard() {
        let r = ExternalPreviewRegions(space: CGSize(width: 350, height: 248),
                                       stage: CGSize(width: 1920, height: 1080),
                                       deviceBar: .browser(height: 60, inRail: false))
        XCTAssertEqual(r.viewport.height, 140)
        XCTAssertEqual(r.controls.minY, 140)
        XCTAssertEqual(r.controls.maxY, 188)
    }

    func testShortViewportNeverPushesControlsBehindKeyboard() {
        let stage = CGSize(width: 1440, height: 810)
        for browser in [false, true] {
            for width: CGFloat in [320, 760] {
                for height: CGFloat in [1, 40, 47, 48, 60, 61, 90, 108, 109, 151, 152, 164] {
                    let r = ExternalPreviewRegions(space: CGSize(width: width, height: height),
                                                   stage: stage,
                                                   deviceBar: browser ? .browser(height: 60, inRail: false) : nil)
                    XCTAssertGreaterThanOrEqual(r.viewport.height, 1)
                    XCTAssertLessThanOrEqual(r.viewport.height, height)
                    XCTAssertEqual(r.controls.maxY + r.addressBarHeight, height, accuracy: 0.001)
                    XCTAssertTrue(r.controls.height == 0 || r.controls.height >= 48)
                    if browser {
                        XCTAssertEqual(r.addressBarHeight, min(60, height - 1))
                        XCTAssertEqual(r.controls.height > 0, height >= 152)
                    }
                }
            }
        }
    }
}
