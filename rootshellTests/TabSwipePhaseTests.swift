import XCTest

final class TabSwipePhaseTests: XCTestCase {
    func testCommitFromHalfWidthPaneLandsBothTabsAcrossFullContainer() {
        for sign: CGFloat in [-1, 1] {
            for gap: CGFloat in [0, 12] {
                let drag = sign * 600
                let tracking = TabSwipePhase.tracking.offsets(
                    translation: drag, left: sign < 0, containerWidth: 1200, gap: gap)
                XCTAssertEqual(tracking.source, drag)
                XCTAssertEqual(tracking.target, -sign * (600 + gap))

                let committed = TabSwipePhase.committed.offsets(
                    translation: drag, left: sign < 0, containerWidth: 1200, gap: gap)
                XCTAssertEqual(committed.source, sign * (1200 + gap))
                XCTAssertEqual(committed.target, 0)
            }
        }
    }

    func testCancellationRestoresSourceAndMovesTargetOffscreen() {
        let offsets = TabSwipePhase.cancelled.offsets(
            translation: -90, left: true, containerWidth: 1200, gap: 12)
        XCTAssertEqual(offsets.source, 0)
        XCTAssertEqual(offsets.target, 1212)
    }
}
