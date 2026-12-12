import CoreGraphics
import XCTest

final class VNCDisplayLayoutTests: XCTestCase {
    // The main display is below and to the right of the other one.
    private func layout(selected: UInt32?) -> VNCDisplayLayout {
        VNCDisplayLayout(displays: [
            .init(id: 42, frame: CGRect(x: 0, y: 0, width: 640, height: 320)),
            .init(id: 7, frame: CGRect(x: -80, y: -160, width: 80, height: 160)),
        ], selectedID: selected)
    }

    func testIndividualSelectionUsesServerIDAndCanReverseAPendingSwitch() {
        let desktop = layout(selected: 42)
        XCTAssertEqual(desktop.change(to: 7, preferredID: nil), .select(7))
        XCTAssertEqual(desktop.change(to: 42, preferredID: nil), .none)
        XCTAssertEqual(desktop.change(to: 42, preferredID: 7), .select(42))
        XCTAssertEqual(desktop.change(to: 8, preferredID: nil), .none)
    }

    func testOnlyCrossingTheCombinedDesktopBoundaryReconnects() {
        XCTAssertEqual(layout(selected: 7).change(to: nil, preferredID: 7), .reconnect(nil))
        let combined = layout(selected: nil)
        XCTAssertEqual(combined.change(to: 7, preferredID: nil), .reconnect(7))
        XCTAssertEqual(combined.change(to: nil, preferredID: nil), .none)
        XCTAssertEqual(combined.change(to: 99, preferredID: nil), .none)
    }

    func testCombinedFrameUsesTopLeftCoordinatesAndScalesEachCropSeparately() async throws {
        let context = try makeContext(width: 720, height: 480)
        // Core Graphics draws from the bottom left. The small monitor is white.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 320, width: 80, height: 160))
        let frame = try XCTUnwrap(context.makeImage())
        let images = await layout(selected: nil).thumbnails(from: frame)
        let main = try XCTUnwrap(images[42])
        let second = try XCTUnwrap(images[7])
        XCTAssertEqual(main.width, 288)
        XCTAssertEqual(main.height, 144)
        XCTAssertTrue(RemoteScreenSnapshotCodec.isBlank(main))
        XCTAssertEqual(second.width, 80)
        XCTAssertEqual(second.height, 160)
        XCTAssertFalse(RemoteScreenSnapshotCodec.isBlank(second))
    }

    func testIndividualFrameRefreshesOnlyTheSelectedMonitorFromOrigin() async throws {
        let frame = try XCTUnwrap(makeContext(width: 80, height: 160).makeImage())
        let images = await layout(selected: 7).thumbnails(from: frame)
        XCTAssertEqual(Array(images.keys), [7])
        XCTAssertEqual(images[7]?.height, 160)
    }

    func testStaleFrameCannotOverwritePreviewsAfterSizeChange() async throws {
        let frame = try XCTUnwrap(makeContext(width: 640, height: 320).makeImage())
        for selection: UInt32? in [nil, 7] {
            let images = await layout(selected: selection).thumbnails(from: frame)
            XCTAssertTrue(images.isEmpty)
        }
    }

    func testNoFrameOnlyPublishesWhenADisplayWasRemoved() throws {
        let image = try XCTUnwrap(makeContext(width: 80, height: 160).makeImage())
        let desktop = layout(selected: 42)
        XCTAssertNil(desktop.updatedThumbnails([7: image], adding: [:]))
        let pruned = try XCTUnwrap(desktop.updatedThumbnails([7: image, 99: image], adding: [:]))
        XCTAssertTrue(pruned[7] === image)
        XCTAssertNil(pruned[99])
    }

    func testRefreshPreservesOtherDisplaysLastKnownThumbnails() throws {
        let previous = try XCTUnwrap(makeContext(width: 80, height: 160).makeImage())
        let fresh = try XCTUnwrap(makeContext(width: 80, height: 160).makeImage())
        let updated = try XCTUnwrap(layout(selected: 7).updatedThumbnails(
            [42: previous, 7: previous], adding: [7: fresh]))
        XCTAssertTrue(updated[42] === previous)
        XCTAssertTrue(updated[7] === fresh)
    }

    private func makeContext(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    }
}
