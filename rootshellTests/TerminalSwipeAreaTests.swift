import XCTest

final class TerminalSwipeAreaTests: XCTestCase {
    // The space a tab shows, not at the origin.
    private let bounds = CGRect(x: 10, y: 20, width: 400, height: 800)

    func testAreaIsTheQuarterOfTheWholeTab() {
        XCTAssertEqual(TerminalSwipeArea(at: CGPoint(x: 11, y: 21), in: bounds), .topLeft)
        XCTAssertEqual(TerminalSwipeArea(at: CGPoint(x: 210, y: 419), in: bounds), .topRight)
        XCTAssertEqual(TerminalSwipeArea(at: CGPoint(x: 209, y: 420), in: bounds), .bottomLeft)
        XCTAssertEqual(TerminalSwipeArea(at: CGPoint(x: 409, y: 819), in: bounds), .bottomRight)
    }

    func testFramesHoldTheirOwnSwipesAndCoverTheTab() {
        for area in TerminalSwipeArea.allCases {
            let quarter = area.frame(in: bounds, separateSides: true)
            XCTAssertEqual(quarter.size, CGSize(width: 200, height: 400))
            XCTAssertEqual(TerminalSwipeArea(at: CGPoint(x: quarter.midX, y: quarter.midY), in: bounds), area)

            let half = area.frame(in: bounds, separateSides: false)
            XCTAssertEqual(half, area.half.frame(in: bounds, separateSides: false))
            XCTAssertEqual(half.size, CGSize(width: 400, height: 400))
            XCTAssertTrue(half.contains(quarter))
        }
    }
}
