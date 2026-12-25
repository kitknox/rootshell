import XCTest

final class PaneZoomSelectionTests: XCTestCase {
    func testSwapExcludesSourceAndKeepsDisplayOrder() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [42, 7, 91], excludingPaneID: 7))
        XCTAssertEqual(selection.paneIDs, [42, 91])
        XCTAssertEqual(selection.labels, ["1", "2"])
        XCTAssertEqual(selection.consume("2"), .selected(91))
    }

    func testPaneSwipeStepsToNeighboursAndWraps() {
        XCTAssertEqual((0..<3).map { PaneSwipeMotion.target(from: $0, count: 3, forward: true) }, [1, 2, 0])
        XCTAssertEqual((0..<3).map { PaneSwipeMotion.target(from: $0, count: 3, forward: false) }, [2, 0, 1])
    }

    func testPaneSwipeNeedsAnotherPane() {
        XCTAssertNil(PaneSwipeMotion.target(from: 0, count: 1, forward: true))
        XCTAssertNil(PaneSwipeMotion.target(from: 0, count: 0, forward: false))
        XCTAssertNil(PaneSwipeMotion.target(from: 3, count: 3, forward: true))
    }

    func testPaneSwipeFollowsTheFingerInItsOwnDirection() {
        XCTAssertEqual(PaneSwipeMotion.progress(translation: -100, sign: -1, width: 400), 0.5)
        XCTAssertEqual(PaneSwipeMotion.progress(translation: 100, sign: 1, width: 400), 0.5)
        XCTAssertEqual(PaneSwipeMotion.progress(translation: 50, sign: -1, width: 400), 0)
        XCTAssertEqual(PaneSwipeMotion.progress(translation: -900, sign: -1, width: 400), 1)
    }

    func testMiniaturesStayFiniteAndInsideTheMap() {
        let map = CGRect(x: 10, y: 10, width: 60, height: 130)
        let size = CGSize(width: 400, height: 800)
        let frames = [
            CGRect(x: 0, y: 0, width: 400, height: 800), CGRect(x: 200, y: 0, width: 1, height: 800),
            CGRect(x: 900, y: 900, width: 100, height: 100), CGRect(x: -500, y: -500, width: 100, height: 100),
            CGRect(x: 399, y: 799, width: 0, height: 0), .null, .infinite,
            CGRect(x: CGFloat.nan, y: 0, width: CGFloat.infinity, height: 10),
        ]
        for frame in frames {
            for size in [size, .zero] {
                let mini = PaneSwipeMotion.miniature(of: frame, in: size, map: map)
                XCTAssertTrue([mini.minX, mini.minY, mini.width, mini.height].allSatisfy(\.isFinite), "\(frame)")
                XCTAssertFalse(mini.isEmpty, "\(frame)")
                XCTAssertTrue(map.insetBy(dx: -0.01, dy: -0.01).contains(mini), "\(frame) \(mini)")
            }
        }
        XCTAssertEqual(PaneSwipeMotion.miniature(of: CGRect(x: 200, y: 400, width: 200, height: 400), in: size, map: map),
                       CGRect(x: 41.5, y: 76.5, width: 27, height: 62))
    }

    func testPaneSwipeCommitsPastHalfwayOrOnAFlick() {
        XCTAssertTrue(PaneSwipeMotion.commits(progress: 0.5, velocity: 0, sign: -1))
        XCTAssertFalse(PaneSwipeMotion.commits(progress: 0.4, velocity: -200, sign: -1))
        XCTAssertTrue(PaneSwipeMotion.commits(progress: 0.1, velocity: -900, sign: -1))
        XCTAssertFalse(PaneSwipeMotion.commits(progress: 0.9, velocity: 900, sign: -1))
        XCTAssertFalse(PaneSwipeMotion.commits(progress: 0, velocity: 0, sign: 1))
    }

    func testTwoPaneSwapHasOneSelectableTarget() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [42, 7], excludingPaneID: 42))
        XCTAssertEqual(selection.labels, ["1"])
        XCTAssertEqual(selection.consume("1"), .selected(7))
    }

    func testMissingSwapSourceIsRejected() {
        XCTAssertNil(PaneZoomSelection(paneIDs: [42, 7], excludingPaneID: 91))
    }

    func testSwapUsesSameCancellationRulesIncludingEscape() throws {
        for input in ["\u{1b}", "x", "0", "2", "\r", "\t", "12"] {
            var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [42, 7], excludingPaneID: 42))
            XCTAssertEqual(selection.consume(input), .cancelled)
            XCTAssertEqual(selection.consume("1"), .cancelled)
        }
        var modified = try XCTUnwrap(PaneZoomSelection(paneIDs: [42, 7], excludingPaneID: 42))
        XCTAssertEqual(modified.consume("1", modified: true), .cancelled)
    }

    func testSwapPaddingUsesTargetCountNotTotalPaneCount() throws {
        let nine = try XCTUnwrap(PaneZoomSelection(paneIDs: Array(0..<10), excludingPaneID: 3))
        XCTAssertEqual(nine.labels, (1...9).map(String.init))
        var ten = try XCTUnwrap(PaneZoomSelection(paneIDs: Array(0..<11), excludingPaneID: 3))
        XCTAssertEqual(ten.labels.first, "01")
        XCTAssertEqual(ten.consume("1"), .pending)
        XCTAssertEqual(ten.consume("0"), .selected(10))
    }

    func testSwapCommandPreservesFocusZoomAndScopesBothTargets() throws {
        XCTAssertEqual(try TmuxPaneZoomCommand.swapCommand(windowID: 4, sourcePaneID: 17, targetPaneID: 29),
                       "swap-pane -d -Z -s @4.%17 -t @4.%29")
        for (window, source, target) in [(-1, 1, 2), (0, -1, 2), (0, 1, -1), (0, 1, 1)] {
            XCTAssertThrowsError(try TmuxPaneZoomCommand.swapCommand(windowID: window, sourcePaneID: source, targetPaneID: target))
        }
    }

    func testRejectsSinglePaneAndDuplicateIDs() {
        for ids in [[], [1], [1, 1]] {
            XCTAssertNil(PaneZoomSelection(paneIDs: ids))
        }
    }

    func testLabelsSelectStableIDsInDisplayOrder() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [42, 7, 91]))
        XCTAssertEqual(selection.labels, ["1", "2", "3"])
        XCTAssertEqual(selection.consume("2"), .selected(7))
    }

    func testStringPaneIDsAreOpaqueAndKeepDisplayOrder() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: ["workspace:tab:p9", "workspace:tab:p2"]))
        XCTAssertEqual(selection.labels, ["1", "2"])
        XCTAssertEqual(selection.consume("2"), .selected("workspace:tab:p2"))
        XCTAssertNil(PaneZoomSelection(paneIDs: ["same", "same"]))
    }

    func testViewIDsRemainFrozenWhenSourceOrderChanges() throws {
        var ids = (0..<12).map { _ in UUID() }
        let selected = ids[10]
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: ids))
        ids.reverse()
        XCTAssertEqual(selection.consume("1"), .pending)
        XCTAssertEqual(selection.consume("1"), .selected(selected))
    }

    func testTenPanesUseUnambiguousPaddedLabels() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: Array(20..<30)))
        XCTAssertEqual(selection.labels.first, "01")
        XCTAssertEqual(selection.labels.last, "10")
        XCTAssertEqual(selection.consume("1"), .pending)
        XCTAssertEqual(selection.consume("0"), .selected(29))
    }

    func testLeadingZeroSelectsFirstPane() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: Array(20..<30)))
        XCTAssertEqual(selection.consume("0"), .pending)
        XCTAssertEqual(selection.consume("1"), .selected(20))
    }

    func testHundredPanesRemainUnambiguous() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: Array(0..<100)))
        XCTAssertEqual(selection.labels.first, "001")
        XCTAssertEqual(selection.consume("1"), .pending)
        XCTAssertEqual(selection.consume("0"), .pending)
        XCTAssertEqual(selection.consume("0"), .selected(99))
    }

    func testOtherInputCancelsIncludingPasteAndModifiedDigits() throws {
        for input in ["", "a", "\u{1b}", "\r", "\t", "٣", "１２", "12", "0", "9"] {
            var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [8, 9]))
            XCTAssertEqual(selection.consume(input), .cancelled, input)
        }
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [8, 9]))
        XCTAssertEqual(selection.consume("1", modified: true), .cancelled)
    }

    func testInvalidPrefixCancelsImmediately() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: Array(0..<12)))
        XCTAssertEqual(selection.consume("2"), .cancelled)
    }

    func testFinishedSelectionCannotChange() throws {
        var selection = try XCTUnwrap(PaneZoomSelection(paneIDs: [8, 9]))
        XCTAssertEqual(selection.consume("1"), .selected(8))
        XCTAssertEqual(selection.consume("2"), .selected(8))
        var cancelled = try XCTUnwrap(PaneZoomSelection(paneIDs: [8, 9]))
        XCTAssertEqual(cancelled.consume("x"), .cancelled)
        XCTAssertEqual(cancelled.consume("1"), .cancelled)
    }

    @MainActor
    func testZoomQueriesServerAndScopesEveryTarget() async throws {
        for alreadyZoomed in [false, true] {
            var commands: [String] = []
            try await TmuxPaneZoomCommand.zoom(windowID: 4, paneID: 17) { command in
                commands.append(command)
                return command.hasPrefix("display-message") ? (alreadyZoomed ? "1\n" : "0\n") : ""
            }
            var expected = ["select-pane -Z -t @4.%17", "display-message -p -t @4.%17 '#{window_zoomed_flag}'"]
            if !alreadyZoomed { expected.append("resize-pane -Z -t @4.%17") }
            XCTAssertEqual(commands, expected)
        }
    }

    @MainActor
    func testMalformedReplyDoesNotToggleZoom() async {
        var commands: [String] = []
        do {
            try await TmuxPaneZoomCommand.zoom(windowID: 4, paneID: 17) { command in
                commands.append(command)
                return "bad reply"
            }
            XCTFail("Must reject malformed zoom state")
        } catch { }
        XCTAssertEqual(commands.count, 2)
    }

    @MainActor
    func testInvalidTargetSendsNothing() async {
        for (window, pane) in [(-1, 17), (4, -1)] {
            do {
                try await TmuxPaneZoomCommand.zoom(windowID: window, paneID: pane) { _ in
                    XCTFail("Invalid target must not send a command")
                    return ""
                }
                XCTFail("Must reject invalid target")
            } catch { }
        }
    }
}
