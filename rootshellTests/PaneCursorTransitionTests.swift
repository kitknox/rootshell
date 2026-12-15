import UIKit
import XCTest

@MainActor
final class PaneCursorTransitionTests: XCTestCase {
    private let host = UIView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))

    private func cell(_ pane: UIView, inScrollback: Bool = false, scale: CGFloat = 2) -> CGRect? {
        PaneCursorTransition.cell(in: pane, host: host, imePoint: CGPoint(x: 35, y: 80),
                                  height: 20, widthPixels: 20, scale: scale,
                                  scrollOffsetPixels: 3, inScrollback: inScrollback)
    }

    func testSameGridPositionInSeparatePanesHasDistinctEndpoints() {
        let left = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let card = UIView(frame: CGRect(x: 410, y: 190, width: 350, height: 300))
        let right = UIView(frame: CGRect(x: 8, y: 32, width: 334, height: 260))
        host.addSubview(left)
        host.addSubview(card)
        card.addSubview(right)
        XCTAssertEqual(cell(left), CGRect(x: 30, y: 58.5, width: 10, height: 20))
        XCTAssertEqual(cell(right), CGRect(x: 448, y: 280.5, width: 10, height: 20))
    }

    func testOnlyAttachedVisibleLiveCellsAreEligible() {
        let wrapper = UIView(frame: host.bounds)
        let pane = UIView(frame: host.bounds)
        wrapper.addSubview(pane)
        XCTAssertNil(cell(pane))
        host.addSubview(wrapper)
        XCTAssertNotNil(cell(pane))
        XCTAssertNil(cell(pane, inScrollback: true))
        XCTAssertNil(cell(pane, scale: 0))
        wrapper.isHidden = true
        XCTAssertNil(cell(pane))
        wrapper.isHidden = false
        wrapper.clipsToBounds = true
        wrapper.frame.size.height = 30
        XCTAssertNil(cell(pane))
        wrapper.clipsToBounds = false
        wrapper.frame.origin.x = host.bounds.maxX
        XCTAssertNil(cell(pane))
    }

    func testReplacementIgnoresOldDeadlineAndResizeCancels() async throws {
        let transition = PaneCursorTransition()
        let first = UIView(), second = UIView()
        transition.show(first, in: host, duration: 0)
        transition.show(second, in: host, duration: 10)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(first.superview)
        XCTAssertTrue(second.superview === host)
        XCTAssertFalse(second.isUserInteractionEnabled)
        XCTAssertTrue(second.accessibilityElementsHidden)
        host.addSubview(UIView())
        transition.layout(in: host)
        XCTAssertTrue(host.subviews.last === second)
        host.bounds.size.width += 1
        transition.layout(in: host)
        XCTAssertNil(second.superview)
    }

    func testCompletedEffectLeavesNoOverlay() async throws {
        let transition = PaneCursorTransition()
        let overlay = UIView()
        transition.show(overlay, in: host, duration: 0)
        XCTAssertTrue(overlay.superview === host)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(overlay.superview)
    }
}
