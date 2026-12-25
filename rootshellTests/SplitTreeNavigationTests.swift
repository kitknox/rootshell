import UIKit
import XCTest

/// The app's own floating panes play no part in moving between splits.
enum LocalFloatingPanes {
    nonisolated static func isLocalLayer(_ id: String) -> Bool { false }
}

private final class PaneStub: UIView, Identifiable {
    let name: String

    init(_ name: String) {
        self.name = name
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

@MainActor
final class SplitTreeNavigationTests: XCTestCase {
    private typealias Tree = SplitTree<PaneStub>
    private typealias Node = Tree.Node

    private let a = Node.leaf(view: PaneStub("A"))
    private let b = Node.leaf(view: PaneStub("B"))
    private let c = Node.leaf(view: PaneStub("C"))
    private let d = Node.leaf(view: PaneStub("D"))

    private func rows(_ ratio: Double, _ top: Node, _ bottom: Node) -> Node {
        .split(.init(direction: .vertical, ratio: ratio, left: top, right: bottom))
    }

    private func columns(_ ratio: Double, _ left: Node, _ right: Node) -> Node {
        .split(.init(direction: .horizontal, ratio: ratio, left: left, right: right))
    }

    private func move(_ direction: Tree.Spatial.Direction, from pane: Node, in root: Node,
                      floating: [Tree.Floating] = []) -> String? {
        var tree = Tree(root: root, zoomed: nil)
        tree.floating = floating
        return tree.focusTarget(for: .spatial(direction), from: pane)?.name
    }

    private func source(focused: Node?, zoomed: Node? = nil, floating: [Tree.Floating] = []) -> String? {
        var tree = Tree(root: columns(0.5, a, b), zoomed: zoomed)
        tree.floating = floating
        return tree.swipeSource(focused: focused?.leftmostLeaf())?.name
    }

    func testSwipeLeavesFromThePaneOnScreen() {
        XCTAssertEqual(source(focused: b), "B")
        XCTAssertEqual(source(focused: b, zoomed: b), "B")
        XCTAssertEqual(source(focused: b, zoomed: a), "A")
        XCTAssertEqual(source(focused: nil, zoomed: a), "A")
        XCTAssertNil(source(focused: nil))
    }

    func testSwipeLeavesFromFloatingPanesAZoomDoesNotHide() {
        let card = Tree.Floating(id: "1", frame: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), node: c)
        var full = Tree.Floating(id: "2", frame: CGRect(x: 0, y: 0, width: 1, height: 1), node: d)
        full.fillsWindow = true
        XCTAssertEqual(source(focused: c, zoomed: a, floating: [card]), "C")
        XCTAssertEqual(source(focused: a, floating: [card, full]), "D")
        XCTAssertEqual(source(focused: c, floating: [card, full]), "D")
        XCTAssertEqual(source(focused: c, floating: [full, card]), "C")
        XCTAssertEqual(source(focused: a, floating: [full, card]), "D")
    }

    func testNestedSplitsReachTheTouchingPane() {
        let stack = rows(0.5, rows(0.2, a, b), c)
        XCTAssertEqual(move(.down, from: b, in: stack), "C")
        XCTAssertEqual(move(.up, from: c, in: stack), "B")
        XCTAssertNil(move(.down, from: c, in: stack))
        XCTAssertNil(move(.up, from: a, in: stack))
        XCTAssertNil(move(.left, from: b, in: stack))
    }

    func testEveryRatioReachesTheTouchingPane() {
        for outer in stride(from: 0.05, through: 0.95, by: 0.013) {
            for inner in stride(from: 0.05, through: 0.95, by: 0.017) {
                for stack in [rows(outer, rows(inner, a, b), c), rows(outer, a, rows(inner, b, c))] {
                    XCTAssertEqual(move(.down, from: a, in: stack), "B")
                    XCTAssertEqual(move(.down, from: b, in: stack), "C")
                    XCTAssertEqual(move(.up, from: c, in: stack), "B")
                    XCTAssertEqual(move(.up, from: b, in: stack), "A")
                }
                let row = columns(outer, columns(inner, a, b), c)
                XCTAssertEqual(move(.right, from: b, in: row), "C")
                XCTAssertEqual(move(.left, from: c, in: row), "B")
            }
        }
    }

    func testLongestSharedEdgeWins() {
        XCTAssertEqual(move(.left, from: d, in: columns(0.5, rows(0.1, b, c), d)), "C")
        XCTAssertEqual(move(.left, from: d, in: columns(0.5, rows(0.7, b, c), d)), "B")
        XCTAssertEqual(move(.down, from: d, in: rows(0.5, d, columns(0.4, b, c))), "C")
        // A tie goes to the top or left pane.
        XCTAssertEqual(move(.left, from: d, in: columns(0.5, rows(0.5, b, c), d)), "B")
        XCTAssertEqual(move(.up, from: d, in: rows(0.5, columns(0.5, b, c), d)), "B")
    }

    func testSharedEdgeIsMeasuredFromThePaneItself() {
        let grid = columns(0.5, rows(0.6, a, b), rows(0.3, c, d))
        XCTAssertEqual(move(.right, from: a, in: grid), "C")
        XCTAssertEqual(move(.right, from: b, in: grid), "D")
        XCTAssertEqual(move(.left, from: d, in: grid), "B")
        XCTAssertEqual(move(.left, from: c, in: grid), "A")
    }

    func testAThinColumnIsNotSkipped() {
        let layout = columns(0.5, columns(0.9, a, rows(0.5, b, c)), d)
        XCTAssertEqual(move(.left, from: d, in: layout), "B")
        XCTAssertEqual(move(.right, from: a, in: layout), "B")
    }

    func testFloatingGroupsKeepDirectionsToThemselves() {
        let card = Tree.Floating(id: "card", frame: .init(x: 0, y: 0, width: 0.5, height: 0.5), node: rows(0.5, c, d))
        XCTAssertEqual(move(.down, from: c, in: columns(0.5, a, b), floating: [card]), "D")
        XCTAssertNil(move(.right, from: c, in: columns(0.5, a, b), floating: [card]))
        XCTAssertEqual(move(.right, from: a, in: columns(0.5, a, b), floating: [card]), "B")
    }
}
