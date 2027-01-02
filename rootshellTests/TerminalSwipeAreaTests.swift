import XCTest

final class TerminalSwipeAreaTests: XCTestCase {
    // The space a tab shows, not at the origin.
    private let bounds = CGRect(x: 10, y: 20, width: 400, height: 800)

    func testQuartersMeetInTheMiddleOfTheTab() {
        let grid = TerminalSwipeGrid(rows: 2, columns: 2)
        func cell(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let area = TerminalSwipeArea(at: CGPoint(x: x, y: y), in: bounds, grid: grid)
            return [area.row, area.column]
        }
        XCTAssertEqual(cell(11, 21), [0, 0])
        XCTAssertEqual(cell(210, 419), [0, 1])
        XCTAssertEqual(cell(209, 420), [1, 0])
        XCTAssertEqual(cell(409, 819), [1, 1])
        // Outside the tab, the nearest area.
        XCTAssertEqual(cell(0, 900), [1, 0])
    }

    func testEveryGridIsEvenAndHoldsItsOwnSwipes() {
        for rows in TerminalSwipeGrid.limits {
            for columns in TerminalSwipeGrid.limits {
                let grid = TerminalSwipeGrid(rows: rows, columns: columns)
                XCTAssertEqual(grid.areas.count, rows * columns == 1 ? 0 : rows * columns)
                for area in grid.areas {
                    let frame = area.frame(in: bounds)
                    XCTAssertEqual(frame.width, 400 / CGFloat(columns), accuracy: 0.001)
                    XCTAssertEqual(frame.height, 800 / CGFloat(rows), accuracy: 0.001)
                    let middle = CGPoint(x: frame.midX, y: frame.midY)
                    XCTAssertEqual(TerminalSwipeArea(at: middle, in: bounds, grid: grid), area)
                }
            }
        }
    }

    func testAnEmptyTabHasAnArea() {
        let area = TerminalSwipeArea(at: .zero, in: .zero, grid: TerminalSwipeGrid(rows: 3, columns: 3))
        XCTAssertEqual([area.row, area.column], [0, 0])
    }

    func testATabSlideCommitsByDistanceOrAFlick() {
        XCTAssertEqual(AppTabSwipeMotion.threshold(width: 200), 120)
        XCTAssertEqual(AppTabSwipeMotion.threshold(width: 400), 180)
        XCTAssertEqual(AppTabSwipeMotion.threshold(width: 1000), 260)
        XCTAssertTrue(AppTabSwipeMotion.commits(distance: 180, velocity: 0, width: 400))
        XCTAssertFalse(AppTabSwipeMotion.commits(distance: 179, velocity: 900, width: 400))
        XCTAssertTrue(AppTabSwipeMotion.commits(distance: 10, velocity: 901, width: 400))
        XCTAssertFalse(AppTabSwipeMotion.commits(distance: 10, velocity: -2000, width: 400))
    }

    func testAreasBesideEachOtherHaveDifferentHues() {
        for rows in TerminalSwipeGrid.limits {
            for columns in TerminalSwipeGrid.limits {
                let areas = TerminalSwipeGrid(rows: rows, columns: columns).areas
                for a in areas {
                    for b in areas where abs(a.row - b.row) + abs(a.column - b.column) == 1 {
                        let apart = abs(a.hue - b.hue)
                        XCTAssertGreaterThan(min(apart, 1 - apart), 0.1)
                    }
                }
            }
        }
    }
}
