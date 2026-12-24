import XCTest

final class TerminalScrollbarAvailabilityTests: XCTestCase {
    private func slide(from depth: CGFloat, velocity: CGFloat) -> TerminalScrollbarAvailabilityPolicy.AppKeyboardSlide {
        .init(start: 0, initialFraction: depth / 300, releaseVelocity: velocity, height: 300, decelerationRate: 0.998)
    }

    func testAppKeyboardProjectsMomentumAcrossHalfwayPoint() {
        XCTAssertFalse(slide(from: 60, velocity: 100).hiding)
        XCTAssertTrue(slide(from: 60, velocity: 250).hiding)
        XCTAssertTrue(slide(from: 160, velocity: 0).hiding)
        XCTAssertFalse(slide(from: 200, velocity: -200).hiding)
    }

    func testAppKeyboardCoastContinuesAtReleaseSpeed() {
        let slow = slide(from: 90, velocity: 200)
        let fast = slide(from: 90, velocity: 800)
        XCTAssertEqual(slow.sample(at: 0, reduceMotion: false).fraction, 0.3)
        let first = slow.sample(at: 0.001, reduceMotion: false)
        XCTAssertEqual((first.fraction - 0.3) * 300 / 0.001, 200, accuracy: 3)
        XCTAssertLessThan(slow.sample(at: 0.12, reduceMotion: false).fraction,
                          fast.sample(at: 0.12, reduceMotion: false).fraction)
        XCTAssertFalse(slow.sample(at: 0.24, reduceMotion: false).finished)
    }

    func testAppKeyboardSettlesWithoutOvershooting() {
        for velocity: CGFloat in [-4000, -300, 0, 300, 4000] {
            let slide = slide(from: 180, velocity: velocity)
            var previous: CGFloat = 0.6
            for frame in 0...60 {
                let sample = slide.sample(at: Double(frame) / 60, reduceMotion: false)
                XCTAssertTrue((0...1).contains(sample.fraction))
                XCTAssertTrue(slide.hiding ? sample.fraction >= previous : sample.fraction <= previous)
                previous = sample.fraction
            }
            let reduced = slide.sample(at: 0, reduceMotion: true)
            XCTAssertTrue(reduced.finished)
            XCTAssertEqual(reduced.fraction, slide.hiding ? 1 : 0)
            XCTAssertEqual(previous, reduced.fraction)
        }
    }

    func testIndicatorTracksKeyboardInBothDirections() {
        let depths: [CGFloat] = [0, 75.5, 300, 300, 120, 0]
        XCTAssertEqual(depths.map {
            TerminalScrollbarAvailabilityPolicy.indicatorBottomInset(underlap: 300, revealed: $0)
        }, [300, 224.5, 0, 0, 180, 300])
    }

    func testRowSnappedOwnerTracksLastRowBeyondSharedKeyboardBand() {
        XCTAssertEqual([300, 305, 310, 305].map { (depth: CGFloat) in
            TerminalScrollbarAvailabilityPolicy.indicatorBottomInset(underlap: 310, revealed: depth)
        }, [10, 5, 0, 5])
    }

    func testSharedKeyboardCannotExtendIndicatorPastPeerPane() {
        for height: CGFloat in [0, 290, 310] {
            XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.indicatorBottomInset(
                underlap: height, revealed: 300), height == 310 ? 10 : 0)
        }
    }

    func testParkedSelectionVerifiesNativePinsWhenOutputReplacesHistory() {
        typealias History = TerminalScrollbarAvailabilityPolicy.SelectionHistory
        let cached = History(total: 100, parsedBytes: 800)
        let replaced = History(total: 100, parsedBytes: 900)
        XCTAssertFalse(cached.accepts(replaced) { false })
        // A same-line redraw can leave both cells at their original addresses.
        XCTAssertTrue(cached.accepts(replaced) { true })
    }

    func testSelectionSurvivesAppendsWhileWaitingForQueuedMoves() {
        typealias History = TerminalScrollbarAvailabilityPolicy.SelectionHistory
        let queued = History(total: 100, parsedBytes: 800)
        let appended = History(total: 104, parsedBytes: 900)
        let more = History(total: 111, parsedBytes: 1200)
        for live in [appended, more] {
            XCTAssertTrue(queued.accepts(live) {
                XCTFail("An append must not require a visible endpoint")
                return false
            })
        }
        // A later output change at the same total must still check the pins.
        let full = History(total: 111, parsedBytes: 1300)
        XCTAssertFalse(more.accepts(full) { false })
        XCTAssertTrue(more.accepts(full) { true })
    }

    func testGatewayActivityRequiresPaneVerificationAtCapacity() {
        typealias History = TerminalScrollbarAvailabilityPolicy.SelectionHistory
        let cached = History(total: 150, parsedBytes: 1000)
        let gatewayOutput = History(total: 150, parsedBytes: 1010)
        // The gateway can receive output for a sibling while this pane stays put.
        XCTAssertTrue(cached.accepts(gatewayOutput) { true })
        XCTAssertFalse(cached.accepts(gatewayOutput) { false })
    }

    func testParkedSelectionHistoryDistinguishesScrollingGrowthAndPruning() {
        typealias History = TerminalScrollbarAvailabilityPolicy.SelectionHistory
        let cached = History(total: 100, parsedBytes: 800)
        XCTAssertTrue(cached.accepts(cached) { XCTFail("Scrolling alone needs no probe"); return false })
        let grown = History(total: 110, parsedBytes: 900)
        XCTAssertTrue(cached.accepts(grown) { false })
        XCTAssertFalse(grown.accepts(History(total: 109, parsedBytes: 920)) { true })
        XCTAssertFalse(grown.accepts(History(total: 110, parsedBytes: 940)) { false })
    }

    func testSelectionAutoscrollKeepsKeyboardInItsStartingPosition() {
        typealias Policy = TerminalScrollbarAvailabilityPolicy
        for selecting in [true, false] {
            // Include the final scrollbar update after the gesture ends.
            XCTAssertFalse(Policy.tracksKeyboardSlide(alreadyDisplaced: false, directScroll: false,
                                                      explicitNavigation: false, selecting: selecting))
            XCTAssertTrue(Policy.tracksKeyboardSlide(alreadyDisplaced: true, directScroll: false,
                                                     explicitNavigation: false, selecting: selecting))
        }
        XCTAssertFalse(Policy.tracksKeyboardSlide(alreadyDisplaced: false, directScroll: true,
                                                  explicitNavigation: false, selecting: true))
        XCTAssertTrue(Policy.tracksKeyboardSlide(alreadyDisplaced: false, directScroll: true,
                                                 explicitNavigation: false, selecting: false))
        XCTAssertTrue(Policy.tracksKeyboardSlide(alreadyDisplaced: false, directScroll: false,
                                                 explicitNavigation: true, selecting: false))
    }

    func testKeyboardSlideReleasesTouchesAtRoundedLiveEdge() {
        typealias Policy = TerminalScrollbarAvailabilityPolicy
        for distance: CGFloat in [-1, 0, 0.000001, 1.0 / 3, 0.5] {
            XCTAssertEqual(Policy.keyboardSlideDepth(distance), 0)
        }
        XCTAssertEqual(Policy.keyboardSlideDepth(0.75), 0.75)
        XCTAssertEqual(Policy.keyboardSlideDepth(120.25), 120.25)
    }

    func testKeyboardRevealStopsAtAvailableHistory() {
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.revealLimit(range: 0...64, underlap: 300), 0)
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.revealLimit(range: -12...64, underlap: 300), -12)
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.revealLimit(range: 0...600, underlap: 300), 300)
    }

    func testKeyboardRevealSettlesAtLiveEdgeWithinKeyboardTravel() {
        typealias Policy = TerminalScrollbarAvailabilityPolicy
        for nonDrag in [true, false] {
            XCTAssertEqual(Policy.revealSettlement(depth: 25, available: 80, nonDrag: nonDrag), .returnHome)
            XCTAssertEqual(Policy.revealSettlement(depth: 40, available: 80, nonDrag: nonDrag), .park(followBottom: true))
            XCTAssertEqual(Policy.revealSettlement(depth: 80, available: 80, nonDrag: nonDrag), .park(followBottom: true))
        }
        XCTAssertEqual(Policy.revealSettlement(depth: 0, available: 0, nonDrag: true), .unchanged)
    }

    func testDeepIndirectScrollingParksAtReadingPosition() {
        typealias Policy = TerminalScrollbarAvailabilityPolicy
        XCTAssertEqual(Policy.revealSettlement(depth: 800, available: 300, nonDrag: true),
                       .park(followBottom: false))
        XCTAssertEqual(Policy.revealSettlement(depth: 0, available: 300, nonDrag: true), .unchanged)
    }

    func testSilentNavigationStillProtectsViewport() {
        for binding in ["search:a", "navigate_search:next", "jump_to_prompt:-1", "scroll_to_selection"] {
            var navigation = TerminalScrollbarAvailabilityPolicy.Navigation()
            XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.Navigation.revealsIndicator(binding), binding)
            navigation.begin(binding: binding, offset: 30, now: 1)
            XCTAssertTrue(navigation.observe(offset: 10, now: 1.1), binding)
        }
        for binding in ["scroll_page_up", "scroll_to_top", "scroll_page_lines:2", "scroll_page_fractional:-0.5"] {
            XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.Navigation.revealsIndicator(binding), binding)
        }
    }

    func testParkedBoundaryFallsBetweenRowsBeforeLiveBottom() {
        let edge = TerminalScrollbarAvailabilityPolicy.parkedBottomPixels(
            total: 120, len: 20, cellHeight: 42, underlap: 300, scale: 3, gridExpanded: false)
        // Page Down from row 65 to 85 passes the parked edge at row 78 + 24px.
        XCTAssertEqual(edge, 78 * 42 + 24)
        XCTAssertLessThan(65 * 42, edge)
        XCTAssertGreaterThan(85 * 42, edge)
    }

    func testParkedBoundaryAccountsForReservationOnlyOnce() {
        func edge(_ height: CGFloat, expanded: Bool = false, total: UInt64 = 120) -> CGFloat {
            TerminalScrollbarAvailabilityPolicy.parkedBottomPixels(
                total: total, len: 20, cellHeight: 40, underlap: height, scale: 2, gridExpanded: expanded)
        }
        XCTAssertEqual(edge(300), 3400)
        XCTAssertEqual(edge(350), 3300)
        XCTAssertEqual(edge(350, expanded: true), 4000)
        XCTAssertEqual(edge(350, total: 25), 0)
        XCTAssertEqual(edge(350, total: 15), 0)
    }

    func testPageUpSurvivesOutputBeforeAndDuringTheRequestedMove() {
        var navigation = TerminalScrollbarAvailabilityPolicy.Navigation()
        navigation.begin(binding: "scroll_page_up", offset: 150, now: 10)
        for (offset, total) in [(UInt64(150), UInt64(185)), (129, 190)] {
            let explicit = navigation.observe(offset: offset, now: 10.1)
            XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
                previousTotal: 180, total: total, viewportChanged: false,
                resizingAtEdge: false, wasAtEdge: true, explicitNavigation: explicit))
        }
        XCTAssertFalse(navigation.observe(offset: 129, now: 10.2))
    }

    func testFindAndRelativeNavigationOverrideFullHistoryFollowing() {
        for (binding, target) in [("search:needle", 20), ("navigate_search:previous", 95),
                                  ("navigate_search:next", 7), ("scroll_page_lines:-3", 77),
                                  ("scroll_page_fractional:0.5", 85)] {
            var navigation = TerminalScrollbarAvailabilityPolicy.Navigation()
            navigation.begin(binding: binding, offset: 80, now: 1)
            XCTAssertTrue(navigation.observe(offset: 80, now: 1.1), binding)
            let explicit = navigation.observe(offset: UInt64(target), now: 1.2)
            XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
                previousTotal: 110, total: 110, viewportChanged: false,
                resizingAtEdge: false, wasAtEdge: true, explicitNavigation: explicit), binding)
            XCTAssertFalse(navigation.observe(offset: UInt64(target), now: 1.3), binding)
        }
    }

    func testScrollNavigationTracksDirectionAndExpiresAtABoundary() {
        var navigation = TerminalScrollbarAvailabilityPolicy.Navigation()
        navigation.begin(binding: "scroll_page_down", offset: 25, now: 1)
        XCTAssertTrue(navigation.observe(offset: 45, now: 1.1))
        XCTAssertFalse(navigation.observe(offset: 45, now: 1.2))
        navigation.begin(binding: "scroll_to_top", offset: 45, now: 2)
        XCTAssertTrue(navigation.observe(offset: 0, now: 2.1))
        XCTAssertFalse(navigation.observe(offset: 0, now: 2.2))
        navigation.begin(binding: "scroll_page_up", offset: 0, now: 3)
        XCTAssertFalse(navigation.observe(offset: 0, now: 5))
    }

    func testExplicitNavigationWinsOverConcurrentOutputAndGridExpansion() {
        for resizing in [false, true] {
            XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
                previousTotal: 100, total: 105, viewportChanged: resizing,
                resizingAtEdge: resizing, wasAtEdge: true, explicitNavigation: true))
        }
    }

    func testParkedOutputFollowsGrowthButAllowsExplicitNavigation() {
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 105, viewportChanged: false, resizingAtEdge: false, wasAtEdge: true))
        // Full history evicts rows while total stays constant.
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 100, viewportChanged: false, resizingAtEdge: false, wasAtEdge: true))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 100, viewportChanged: false, resizingAtEdge: false, wasAtEdge: true,
            explicitNavigation: true))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 100, viewportChanged: false, resizingAtEdge: false, wasAtEdge: false))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 105, viewportChanged: false, resizingAtEdge: false, wasAtEdge: false))
    }

    func testParkedKeyboardGrowthFollowsOnlyPinnedViewportThroughBothSamples() {
        for pinned in [true, false] {
            var resize = TerminalScrollbarAvailabilityPolicy.ParkedResize()
            resize.begin(length: 20, pinned: pinned)
            func edge(_ length: UInt64, height: CGFloat) -> CGFloat {
                TerminalScrollbarAvailabilityPolicy.parkedBottomPixels(
                    total: 120, len: length, cellHeight: 40, underlap: height, scale: 2, gridExpanded: false)
            }
            let original = edge(20, height: 300)
            // Three more rows of keyboard, still using the old viewport.
            let interim = edge(20, height: 360)
            XCTAssertEqual(interim, original - 120)
            XCTAssertFalse(resize.consume(length: 20, explicitNavigation: false))

            // The old offset is now behind the new edge. Only a pinned
            // reader should follow the resized viewport back to live output.
            let follow = TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
                previousTotal: 120, total: 120, viewportChanged: true,
                resizingAtEdge: resize.consume(length: 17, explicitNavigation: false), wasAtEdge: false)
            XCTAssertEqual(follow, pinned)
            XCTAssertEqual(edge(17, height: 360), original)
            XCTAssertFalse(resize.consume(length: 16, explicitNavigation: false))
        }
    }

    private typealias PinchAnchor = TerminalScrollbarAvailabilityPolicy.PinchAnchor
    private typealias PinchReconciliation = TerminalScrollbarAvailabilityPolicy.PinchReconciliation

    func testPinchUsesLiveRowWithHardwareKeyboardAndVisibleEdgeWithParkedKeyboard() {
        // The native scroll offset can still refer to the previous font size.
        XCTAssertEqual(PinchAnchor(keyboardParked: false, atScrollEdge: false, atLiveRow: true), .live)
        XCTAssertEqual(PinchAnchor(keyboardParked: false, atScrollEdge: true, atLiveRow: false), .reading)
        XCTAssertEqual(PinchAnchor(keyboardParked: true, atScrollEdge: true, atLiveRow: false), .parked)
        XCTAssertEqual(PinchAnchor(keyboardParked: true, atScrollEdge: false, atLiveRow: false), .reading)
    }

    func testPinchWaitsForFinalReflowIncludingWidthOnlyChange() {
        var check = PinchReconciliation()
        let requested = (cols: 49, rows: 21)
        for grid: (Int, Int)? in [nil, (99, 42), (49, 22), (50, 21)] {
            XCTAssertEqual(check.next(requested: requested, applied: grid, interacting: false), .retry)
        }
        XCTAssertEqual(check.next(requested: requested, applied: requested, interacting: false), .synchronize)
    }

    func testParkedReaderDoesNotFollowWhenZoomOutClampsOffsetToBottom() {
        for changed in [true, false] {
            // First the smaller document clamps the old offset. Finger-up
            // then delivers the same scrollbar sample at the physical edge.
            XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
                previousTotal: changed ? 9000 : 8000, total: 8000, viewportChanged: changed,
                resizingAtEdge: changed, wasAtEdge: true, pinchAnchor: .reading))
            XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
                previousTotal: 8000, total: 8000, viewportChanged: changed,
                resizingAtEdge: false, wasAtEdge: false, pinchAnchor: .parked))
        }
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 8000, total: 8000, viewportChanged: false,
            resizingAtEdge: false, wasAtEdge: true, explicitNavigation: true, pinchAnchor: .parked))
    }

    func testPinchWaitsForStationaryFingerEvenAfterGridIsApplied() {
        var check = PinchReconciliation()
        let requested = (cols: 49, rows: 21)
        for _ in 0..<100 {
            XCTAssertEqual(check.next(requested: requested, applied: requested, interacting: true), .retry)
        }
        XCTAssertEqual(check.next(requested: requested, applied: requested, interacting: false), .synchronize)
    }

    func testPinchAbandonsPermanentlyUnavailableGrid() {
        for grid: (Int, Int)? in [nil, (99, 42)] {
            var check = PinchReconciliation()
            let requested = (cols: 49, rows: 21)
            for _ in 1..<32 {
                XCTAssertEqual(check.next(requested: requested, applied: grid, interacting: false), .retry)
            }
            XCTAssertEqual(check.next(requested: requested, applied: grid, interacting: false), .abandon)
        }
    }

    func testOnlyNavigationBindingsCancelPendingPinch() {
        var navigation = TerminalScrollbarAvailabilityPolicy.Navigation()
        XCTAssertFalse(navigation.begin(binding: "copy_to_clipboard", offset: 30, now: 1))
        XCTAssertTrue(navigation.begin(binding: "scroll_page_up", offset: 30, now: 1))
        XCTAssertTrue(navigation.begin(binding: "jump_to_prompt:-1", offset: 30, now: 1))
    }

    func testKeyboardGrowthKeepsReaderOneRowAboveParkedEdge() {
        var resize = TerminalScrollbarAvailabilityPolicy.ParkedResize()
        let reader: CGFloat = 3360
        resize.begin(length: 20, pinned: false, readingUnderlap: 300)
        for length: UInt64 in [20, 17] {
            XCTAssertFalse(resize.consume(length: length, explicitNavigation: false))
            let edge = TerminalScrollbarAvailabilityPolicy.parkedBottomPixels(
                total: 120, len: length, cellHeight: 40, underlap: resize.readingUnderlap ?? 360,
                scale: 2, gridExpanded: false)
            XCTAssertEqual(edge - reader, 40)
        }
        XCTAssertNil(resize.readingUnderlap)
    }

    func testNavigationBetweenKeyboardResizeSamplesCancelsPin() {
        var resize = TerminalScrollbarAvailabilityPolicy.ParkedResize()
        resize.begin(length: 20, pinned: true)
        XCTAssertFalse(resize.consume(length: 20, explicitNavigation: true))
        XCTAssertFalse(resize.consume(length: 17, explicitNavigation: false))
    }

    func testGridExpansionFollowsOnlyWhenRequestedAtTheEdge() {
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 100, viewportChanged: true, resizingAtEdge: true, wasAtEdge: false))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: 100, total: 120, viewportChanged: true, resizingAtEdge: false, wasAtEdge: false))
    }

    func testTmuxControlPanePreservesDocumentWhileSurfaceIsUnavailable() {
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.preservesExistingDocument(
            isTmuxPane: true,
            hasSurface: false,
            hasValidSample: true
        ))
        // Layout resizes while the tmux viewer surface is temporarily absent
        // must reuse the cached sample rather than collapsing to the viewport.
        var cached: (total: UInt64, offset: UInt64, len: UInt64)? = (total: 300, offset: 120, len: 40)
        let resolved = TerminalScrollbarAvailabilityPolicy.resolveLayoutScrollbar(
            liveSample: nil,
            cachedSample: &cached,
            isTmuxPane: true,
            hasSurface: false
        )
        XCTAssertEqual(resolved?.total, 300)
        XCTAssertEqual(resolved?.offset, 120)
        XCTAssertEqual(resolved?.len, 40)
        XCTAssertNotNil(cached)

        // Once the surface exists, a nil live sample means empty history:
        // it must clear `cached` so a subsequent surface teardown cannot
        // resurrect obsolete scrollback on the next resize.
        XCTAssertNil(TerminalScrollbarAvailabilityPolicy.resolveLayoutScrollbar(
            liveSample: nil,
            cachedSample: &cached,
            isTmuxPane: true,
            hasSurface: true
        ))
        XCTAssertNil(cached)
        XCTAssertNil(TerminalScrollbarAvailabilityPolicy.resolveLayoutScrollbar(
            liveSample: nil,
            cachedSample: &cached,
            isTmuxPane: true,
            hasSurface: false
        ))

        // Non-tmux panes never substitute or retain a stale sample when live is nil.
        var ordinaryCached: (total: UInt64, offset: UInt64, len: UInt64)? = (total: 300, offset: 120, len: 40)
        XCTAssertNil(TerminalScrollbarAvailabilityPolicy.resolveLayoutScrollbar(
            liveSample: nil,
            cachedSample: &ordinaryCached,
            isTmuxPane: false,
            hasSurface: false
        ))
        XCTAssertNil(ordinaryCached)
    }

    func testScaleChangeRestoresParkedRowAndFractionalCellOffset() {
        // Parked at row 100 + 8px smooth offset (cellHeight = 32px -> 3208px model offset).
        // Under 2x scale, priorOffset.y was 1604pt; moving to 1x must map 3208px -> 3208pt
        // (row 100 + 8px), rather than keeping 1604pt (which would jump to row 50).
        let modelOffsetY = TerminalScrollbarAvailabilityPolicy.scaleAdjustedParkedModelOffsetY(
            scrollbar: (total: 300, offset: 100, len: 40),
            cellHeight: 32,
            preservedSmoothOffset: 8
        )
        XCTAssertEqual(modelOffsetY, 3208, accuracy: 0.001)
        XCTAssertEqual(modelOffsetY / 2, 1604, accuracy: 0.001)
        XCTAssertEqual(modelOffsetY / 1, 3208, accuracy: 0.001)
        XCTAssertEqual(Int((modelOffsetY / 3) * 3 / 32), 100)

        // At or past bottomRow, fractional smooth offset is clamped out.
        let atBottom = TerminalScrollbarAvailabilityPolicy.scaleAdjustedParkedModelOffsetY(
            scrollbar: (total: 300, offset: 280, len: 40),
            cellHeight: 32,
            preservedSmoothOffset: 12
        )
        XCTAssertEqual(atBottom, CGFloat(260 * 32), accuracy: 0.001)
    }

    func testTmuxPaneResetsWhenExistingSurfaceReportsNoScrollback() {
        // The displayed-scrollbar query returns false when total <= len,
        // including after a resize consumes the remaining history.
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.preservesExistingDocument(
            isTmuxPane: true,
            hasSurface: true,
            hasValidSample: true
        ))
    }

    func testFreshTmuxPaneStillUsesResetPath() {
        for hasSurface in [false, true] {
            XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.preservesExistingDocument(
                isTmuxPane: true,
                hasSurface: hasSurface,
                hasValidSample: false
            ))
        }
    }

    func testOrdinaryTerminalStillUsesResetPath() {
        for hasSurface in [false, true] {
            for hasValidSample in [false, true] {
                XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.preservesExistingDocument(
                    isTmuxPane: false,
                    hasSurface: hasSurface,
                    hasValidSample: hasValidSample
                ))
            }
        }
    }

    func testDocumentHeightMatchesViewportWhenScrollbackOrCellMetricsMissing() {
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 0, cellHeight: 32, scale: 2, scrollbar: (total: 200, len: 40)
        ), 0)
        // Missing scrollbar, empty history (total <= len), or missing cellSize
        // must never expose a phantom scrollable range above viewportHeight.
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 720, cellHeight: 32, scale: 3, scrollbar: nil
        ), 720)
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 720, cellHeight: 32, scale: 3, scrollbar: (total: 40, len: 40)
        ), 720)
        XCTAssertEqual(TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 720, cellHeight: 0, scale: 3, scrollbar: (total: 200, len: 40)
        ), 720)
    }

    func testDocumentHeightTracksViewportResizeAndDisplayScale() {
        // 100 scrollback rows * 30px/row = 3000 framebuffer pixels = 1000pt at 3x.
        let beforeKeyboard = TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 800, cellHeight: 30, scale: 3, scrollbar: (total: 140, len: 40)
        )
        let afterKeyboard = TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 450, cellHeight: 30, scale: 3, scrollbar: (total: 140, len: 40)
        )
        XCTAssertEqual(beforeKeyboard - 800, 1000, accuracy: 0.001)
        XCTAssertEqual(afterKeyboard - 450, 1000, accuracy: 0.001)

        // Zero scrollback on a resized or foreign-owned Herdr pane shrinks
        // cleanly with the viewport instead of leaving a 350pt phantom range.
        let shrunkZeroHistory = TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: 450, cellHeight: 30, scale: 3, scrollbar: (total: 40, len: 40)
        )
        XCTAssertEqual(shrunkZeroHistory, 450)
    }

    func testResolvedLiveScrollbarClearsStaleHistoryOnAlternateScreenAndEmptyPrimary() {
        // Alternate screen always reports zero scrollback even if primary has history.
        let alt = TerminalScrollbarAvailabilityPolicy.resolvedLiveScrollbar(
            isAlternateScreen: true,
            displayScrollbar: (total: 540, offset: 500, len: 40),
            surfaceRows: 40
        )
        XCTAssertEqual(alt?.total, 40)
        XCTAssertEqual(alt?.offset, 0)
        XCTAssertEqual(alt?.len, 40)

        // Primary screen after a snapshot/clear that emptied scrollback resets to rows.
        let emptyPrimary = TerminalScrollbarAvailabilityPolicy.resolvedLiveScrollbar(
            isAlternateScreen: false,
            displayScrollbar: nil,
            surfaceRows: 36
        )
        XCTAssertEqual(emptyPrimary?.total, 36)
        XCTAssertEqual(emptyPrimary?.offset, 0)
        XCTAssertEqual(emptyPrimary?.len, 36)

        // Primary screen with active scrollback preserves exact sample.
        let scrolled = TerminalScrollbarAvailabilityPolicy.resolvedLiveScrollbar(
            isAlternateScreen: false,
            displayScrollbar: (total: 540, offset: 210, len: 40),
            surfaceRows: 40
        )
        XCTAssertEqual(scrolled?.total, 540)
        XCTAssertEqual(scrolled?.offset, 210)
        XCTAssertEqual(scrolled?.len, 40)

        XCTAssertNil(TerminalScrollbarAvailabilityPolicy.resolvedLiveScrollbar(
            isAlternateScreen: false,
            displayScrollbar: nil,
            surfaceRows: 0
        ))
    }

    func testMoshAllowsMultiplexerScrollTrackingWithoutAlternateScreenFlag() {
        // Direct Mosh never sets Ghostty's alternate-screen flag even while
        // tmux/zellij renders copy mode, so reveal must not reset tracking.
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.allowsMultiplexerScrollTrackingOnScreen(
            isMosh: true,
            isSurfaceAlternateActive: false
        ))
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.allowsMultiplexerScrollTrackingOnScreen(
            isMosh: false,
            isSurfaceAlternateActive: true
        ))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.allowsMultiplexerScrollTrackingOnScreen(
            isMosh: false,
            isSurfaceAlternateActive: false
        ))
    }

    func testScrollCallbackPolicyIgnoresLayoutClampsButAllowsCatalystWheelAndScrollbarInput() {
        // Programmatic terminal sync is always ignored.
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.shouldIgnoreProgrammaticOrClampedScroll(
            isApplyingTerminalSync: true,
            isAdjustingLayoutGeometry: false,
            isUserInteracting: true,
            hasPendingHerdrReturnToLive: false,
            isNativeScrollPanActive: true,
            hasRecentDirectScrollInput: true
        ))

        // UIKit clamping contentOffset inside bounds.size/contentSize changes
        // is ignored even when no Herdr return-to-live is pending.
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.shouldIgnoreProgrammaticOrClampedScroll(
            isApplyingTerminalSync: false,
            isAdjustingLayoutGeometry: true,
            isUserInteracting: false,
            hasPendingHerdrReturnToLive: false,
            isNativeScrollPanActive: false,
            hasRecentDirectScrollInput: false
        ))

        // Unattributed offset nudges while a Herdr return-to-live is pending stay ignored.
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.shouldIgnoreProgrammaticOrClampedScroll(
            isApplyingTerminalSync: false,
            isAdjustingLayoutGeometry: false,
            isUserInteracting: false,
            hasPendingHerdrReturnToLive: true,
            isNativeScrollPanActive: false,
            hasRecentDirectScrollInput: false
        ))

        // Genuine Catalyst wheel, trackpad, or scrollbar-gutter input must NOT be
        // swallowed by a pending Herdr return-to-live even when pan/dragging are false.
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.shouldIgnoreProgrammaticOrClampedScroll(
            isApplyingTerminalSync: false,
            isAdjustingLayoutGeometry: false,
            isUserInteracting: false,
            hasPendingHerdrReturnToLive: true,
            isNativeScrollPanActive: false,
            hasRecentDirectScrollInput: true
        ))
    }

    func testNonDragScrollPromotesToLiveOnlyForDirectInputOutsideLayoutClamps() {
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.shouldPromoteNonDragScrollToLive(
            isLiveScrolling: false,
            isAdjustingLayoutGeometry: false,
            hasRecentDirectScrollInput: true,
            isTouchScrollbarDrag: false
        ))
        XCTAssertTrue(TerminalScrollbarAvailabilityPolicy.shouldPromoteNonDragScrollToLive(
            isLiveScrolling: false,
            isAdjustingLayoutGeometry: false,
            hasRecentDirectScrollInput: false,
            isTouchScrollbarDrag: true
        ))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.shouldPromoteNonDragScrollToLive(
            isLiveScrolling: false,
            isAdjustingLayoutGeometry: true,
            hasRecentDirectScrollInput: true,
            isTouchScrollbarDrag: true
        ))
        XCTAssertFalse(TerminalScrollbarAvailabilityPolicy.shouldPromoteNonDragScrollToLive(
            isLiveScrolling: true,
            isAdjustingLayoutGeometry: false,
            hasRecentDirectScrollInput: true,
            isTouchScrollbarDrag: false
        ))
    }

    func testScrollbarGeometrySyncDeferralPolicy() {
        // Case 1: Idle sibling pane defers silent updates immediately without querying incoming scrollbar.
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: false,
                isThisPaneDraggingOrDecelerating: false,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: false,
                multiplexerScrollActive: false,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: false,
                distanceToMaxOffsetY: 0,
                viewportHeight: 800,
                revealsIndicator: false
            ),
            .deferImmediately
        )

        // Explicit programmatic/keyboard scroll (`revealsIndicator == true`) on a non-dragged pane must NOT defer.
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: false,
                isThisPaneDraggingOrDecelerating: false,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: false,
                multiplexerScrollActive: false,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: true,
                distanceToMaxOffsetY: 1600,
                viewportHeight: 800,
                revealsIndicator: true
            ),
            .none
        )

        // Case 2: Dragging/decelerating pane well above bottom edge (> 1 viewport) defers even when
        // `revealsIndicator == true` (ordinary drags call `noteUserScrollForScrollIndicator()`).
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: true,
                isThisPaneDraggingOrDecelerating: true,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: true,
                multiplexerScrollActive: false,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: true,
                distanceToMaxOffsetY: 950,
                viewportHeight: 800,
                revealsIndicator: true
            ),
            .deferIfIncomingHasScrollback
        )

        // Stationary touch (`isTracking` without dragging or deceleration) must NOT defer.
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: true,
                isThisPaneDraggingOrDecelerating: false,
                isAnyTerminalScrolling: false,
                isLiveScrollingThisPane: false,
                multiplexerScrollActive: false,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: true,
                distanceToMaxOffsetY: 1600,
                viewportHeight: 800
            ),
            .none
        )

        // Within 1 viewport of the bottom edge, do NOT defer so downward scroll reaches new output.
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: true,
                isThisPaneDraggingOrDecelerating: true,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: true,
                multiplexerScrollActive: false,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: true,
                distanceToMaxOffsetY: 400,
                viewportHeight: 800
            ),
            .none
        )

        // Never defer multiplexer copy-mode, active selection auto-scroll, or initial scrollback creation.
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: true,
                isThisPaneDraggingOrDecelerating: true,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: true,
                multiplexerScrollActive: true,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: true,
                distanceToMaxOffsetY: 1600,
                viewportHeight: 800
            ),
            .none
        )
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: false,
                isThisPaneDraggingOrDecelerating: false,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: false,
                multiplexerScrollActive: false,
                isActivelySelecting: true,
                hasExistingScrollbackDocument: true,
                distanceToMaxOffsetY: 1600,
                viewportHeight: 800
            ),
            .none
        )
        XCTAssertEqual(
            TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
                isThisPaneUserInteracting: true,
                isThisPaneDraggingOrDecelerating: true,
                isAnyTerminalScrolling: true,
                isLiveScrollingThisPane: true,
                multiplexerScrollActive: false,
                isActivelySelecting: false,
                hasExistingScrollbackDocument: false,
                distanceToMaxOffsetY: 1600,
                viewportHeight: 800
            ),
            .none
        )
    }
}
