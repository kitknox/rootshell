import CoreGraphics
import Foundation

/// Decides how to handle missing scrollbar samples, viewport-sized scroll
/// documents, and layout-clamped scroll callbacks across platforms.
nonisolated enum TerminalScrollbarAvailabilityPolicy {
    /// Cached document cells count from the oldest retained row. At capacity
    /// output can change that origin without changing the scrollbar total.
    struct SelectionHistory: Equatable {
        let total: UInt64
        let parsedBytes: UInt64

        func accepts(_ current: Self, verifyPins: () -> Bool) -> Bool {
            guard current.total >= total else { return false }
            if current.total > total || current.parsedBytes == parsedBytes { return true }
            return verifyPins()
        }
    }

    /// Model pixels available above the keyboard. An expanded grid already
    /// accounts for the revealed space in its viewport row count.
    static func parkedBottomPixels(
        total: UInt64, len: UInt64, cellHeight: CGFloat,
        underlap: CGFloat, scale: CGFloat, gridExpanded: Bool
    ) -> CGFloat {
        let live = CGFloat(total > len ? total - len : 0) * cellHeight
        return gridExpanded ? live : max(0, live - underlap * scale)
    }

    /// Native selection autoscroll moves the PTY viewport without drawing
    /// overscan. Its last scrollbar callback can arrive after finger-up, so
    /// require an actual scroll or navigation command to start a slide.
    static func tracksKeyboardSlide(
        alreadyDisplaced: Bool, directScroll: Bool, explicitNavigation: Bool, selecting: Bool
    ) -> Bool {
        alreadyDisplaced || (!selecting && (directScroll || explicitNavigation))
    }

    /// UIKit can round the live offset to a device pixel. A residual gap
    /// within scrollToBottom's tolerance must not leave touch shields mounted.
    static let liveEdgeTolerance: CGFloat = 0.5

    static func indicatorBottomInset(underlap: CGFloat, revealed: CGFloat) -> CGFloat {
        max(0, underlap - max(0, revealed))
    }

    static func keyboardSlideDepth(_ distance: CGFloat) -> CGFloat {
        distance > liveEdgeTolerance ? distance : 0
    }

    /// A tap can reverse the slide before the swipe animation has finished.
    /// Keep the expanded grid until the last frame of the return.
    struct AppKeyboardSlide {
        let start: TimeInterval
        let initialFraction: CGFloat
        let hiding: Bool

        private let duration: TimeInterval
        private let slope: CGFloat

        // Project the pan with the same deceleration and halfway threshold
        // as scrollback. Terminal scroll gain never affects keyboard travel.
        init(start: TimeInterval, initialFraction: CGFloat, releaseVelocity: CGFloat,
             height: CGFloat, decelerationRate: CGFloat) {
            self.start = start
            self.initialFraction = initialFraction
            let depth = initialFraction * height
            let projected = depth + releaseVelocity / 1000 * decelerationRate / (1 - decelerationRate)
            hiding = projected >= height / 2
            let distance = hiding ? height - depth : depth
            let speed = max(0, hiding ? releaseVelocity : -releaseVelocity)
            // Limit the initial tangent to keep the cubic monotone. Shorten
            // the coast for a fast flick that would otherwise overshoot.
            let settle = 0.36 + 0.2 * distance / height
            duration = distance <= liveEdgeTolerance ? 0 : Double(speed > 0 ? min(settle, 3 * distance / speed) : settle)
            slope = distance > 0 ? min(3, speed * CGFloat(duration) / distance) : 0
        }

        func sample(at time: TimeInterval, reduceMotion: Bool) -> (fraction: CGFloat, finished: Bool) {
            let elapsed = max(0, time - start)
            let target: CGFloat = hiding ? 1 : 0
            guard !reduceMotion, elapsed < duration else { return (target, true) }
            let t = CGFloat(elapsed / duration)
            let progress = t * t * (3 - 2 * t) + slope * t * (1 - t) * (1 - t)
            return (initialFraction + (target - initialFraction) * progress, false)
        }
    }

    /// The top of short history can be reached before the keyboard has
    /// travelled its full height. Both pans and bindings settle there.
    static func revealLimit(range: ClosedRange<CGFloat>, underlap: CGFloat) -> CGFloat {
        max(range.lowerBound, range.upperBound - underlap)
    }

    enum RevealSettlement: Equatable {
        case unchanged
        case returnHome
        case park(followBottom: Bool)
    }

    static func revealSettlement(depth: CGFloat, available: CGFloat, nonDrag: Bool) -> RevealSettlement {
        guard depth > 0, available > 0 else { return .unchanged }
        if depth < available / 2 { return .returnHome }
        // A wheel or scrollbar scrub can skip past the entire slide.
        // Park there so the exposed rows accept selection at the chosen offset.
        return .park(followBottom: !nonDrag || depth <= available + 0.5)
    }

    /// Ghostty queues page commands. An output-only scrollbar sample can
    /// precede the requested move, so it must not consume the command.
    struct Navigation {
        // Find and prompt jumps own their viewport changes without asking
        // UIKit to flash the scroll indicator on every query update.
        static func revealsIndicator(_ binding: String) -> Bool {
            switch binding {
            case "scroll_page_up", "scroll_page_down", "scroll_to_top", "scroll_to_bottom":
                return true
            default:
                return binding.hasPrefix("scroll_to_row:") || binding.hasPrefix("scroll_page_lines:")
                    || binding.hasPrefix("scroll_page_fractional:")
            }
        }

        private var origin: UInt64 = 0
        private var towardTop: Bool?
        private var deadline: TimeInterval?

        @discardableResult
        mutating func begin(binding: String, offset: UInt64, now: TimeInterval) -> Bool {
            switch binding {
            case "scroll_page_up", "scroll_to_top": towardTop = true
            case "scroll_page_down", "scroll_to_bottom": towardTop = false
            default:
                if binding.hasPrefix("search:") || binding.hasPrefix("navigate_search:")
                    || binding == "scroll_to_selection" || binding.hasPrefix("jump_to_prompt:") {
                    // A match can wrap in either direction.
                    towardTop = nil
                } else if binding.hasPrefix("scroll_page_lines:") || binding.hasPrefix("scroll_page_fractional:") {
                    guard let delta = Double(binding.drop(while: { $0 != ":" }).dropFirst()),
                          delta.isFinite, delta != 0 else { return false }
                    towardTop = delta < 0
                } else {
                    guard binding.hasPrefix("scroll_to_row:"),
                          let row = UInt64(binding.dropFirst("scroll_to_row:".count)) else { return false }
                    towardTop = row < offset
                }
            }
            origin = offset
            // A no-op at the boundary may never generate a callback.
            deadline = now + 1
            return true
        }

        mutating func observe(offset: UInt64, now: TimeInterval) -> Bool {
            guard let deadline, now <= deadline else { return false }
            if offset != origin, towardTop == nil || towardTop == (offset < origin) { self.deadline = nil }
            return true
        }
    }

    /// Capture the visible edge before reflow changes the document height.
    /// With the keyboard parked, the prompt is above Ghostty's live row.
    enum PinchAnchor {
        case live, parked, reading

        init(keyboardParked: Bool, atScrollEdge: Bool, atLiveRow: Bool) {
            if keyboardParked {
                self = atScrollEdge ? .parked : .reading
            } else {
                self = atLiveRow ? .live : .reading
            }
        }
    }

    struct PinchReconciliation {
        enum Step { case retry, synchronize, abandon }
        private var gridMisses = 0
        private(set) var delay: Duration = .milliseconds(16)

        mutating func next(
            requested: (cols: Int, rows: Int), applied: (cols: Int, rows: Int)?, interacting: Bool
        ) -> Step {
            // A width-only change can rewrap all of history. Bound retries
            // for a busy terminal or a grid that never arrives.
            guard let applied, requested == applied else {
                gridMisses += 1
                delay = .milliseconds(gridMisses < 8 ? 16 : 80)
                return gridMisses < 32 ? .retry : .abandon
            }
            // A stationary finger can outlast any reflow. Once the grid
            // matches, waiting for release costs no grid retries.
            if interacting {
                gridMisses = 0
                delay = .milliseconds(80)
                return .retry
            }
            return .synchronize
        }
    }

    /// An inset change can produce a scroll acknowledgement with the old
    /// viewport before Ghostty sends the resized one. Layout can also update
    /// the scrollbar cache before that callback, so retain the original len.
    struct ParkedResize {
        private var originalLength: UInt64?
        private(set) var readingUnderlap: CGFloat?

        mutating func begin(length: UInt64?, pinned: Bool, readingUnderlap: CGFloat? = nil) {
            guard originalLength == nil, let length, pinned || readingUnderlap != nil else { return }
            originalLength = length
            self.readingUnderlap = pinned ? nil : readingUnderlap
        }

        mutating func consume(length: UInt64, explicitNavigation: Bool) -> Bool {
            guard let originalLength else { return false }
            guard explicitNavigation || length != originalLength else { return false }
            defer { self = .init() }
            return !explicitNavigation && readingUnderlap == nil
        }
    }

    /// The parked edge may be above Ghostty's live row. Follow new output
    /// from that edge, but let a viewport-only jump (such as the status bar)
    /// override the old UIKit offset. Only the resize requested at the edge
    /// gets to follow without a matching physical offset.
    static func followsParkedOutput(
        previousTotal: UInt64?,
        total: UInt64,
        viewportChanged: Bool,
        resizingAtEdge: Bool,
        wasAtEdge: Bool,
        explicitNavigation: Bool = false,
        pinchAnchor: PinchAnchor? = nil
    ) -> Bool {
        guard !explicitNavigation else { return false }
        // A smaller document can clamp the old pixel offset to the bottom.
        // Only the edge captured before the pinch expresses user intent.
        if let pinchAnchor { return pinchAnchor == .parked }
        if viewportChanged { return resizingAtEdge }
        guard let previousTotal else { return false }
        // Once history fills, output evicts rows without growing the total.
        return wasAtEdge && total >= previousTotal
    }

    static func preservesExistingDocument(
        isTmuxPane: Bool,
        hasSurface: Bool,
        hasValidSample: Bool
    ) -> Bool {
        isTmuxPane && !hasSurface && hasValidSample
    }

    /// Chooses the scrollbar sample used to size the scroll document during a
    /// layout pass. When a tmux pane's viewer surface is temporarily absent,
    /// fall back to the last observed sample so resizing does not collapse its
    /// scrollback document or discard its saved offset; once a live surface
    /// authoritatively reports empty history, clear `cachedSample` so a later
    /// surface teardown cannot resurrect obsolete scrollback.
    static func resolveLayoutScrollbar<Sample>(
        liveSample: Sample?,
        cachedSample: inout Sample?,
        isTmuxPane: Bool,
        hasSurface: Bool
    ) -> Sample? {
        if let liveSample {
            return liveSample
        }
        if preservesExistingDocument(
            isTmuxPane: isTmuxPane,
            hasSurface: hasSurface,
            hasValidSample: cachedSample != nil
        ) {
            return cachedSample
        }
        cachedSample = nil
        return nil
    }

    /// Model-space vertical offset (in framebuffer pixels) to restore when
    /// the display scale changes while parked in scrollback. Recomputes from
    /// the scrollbar row and sub-cell smooth offset rather than reusing the old
    /// UIKit point offset, which would map to a different row under the new scale.
    static func scaleAdjustedParkedModelOffsetY(
        scrollbar: (total: UInt64, offset: UInt64, len: UInt64),
        cellHeight: CGFloat,
        preservedSmoothOffset: CGFloat
    ) -> CGFloat {
        guard cellHeight > 0 else { return 0 }
        let bottomRow = scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0
        let clampedRow = min(scrollbar.offset, bottomRow)
        let maxSmooth = max(0, cellHeight - CGFloat.ulpOfOne)
        let clampedSmooth = clampedRow < bottomRow
            ? min(max(preservedSmoothOffset, 0), maxSmooth)
            : 0
        return CGFloat(clampedRow) * cellHeight + clampedSmooth
    }

    /// Computes the UIScrollView document height in points. When there is no
    /// scrollback (`scrollbar == nil`, `total <= len`, or unknown cell metrics),
    /// the document matches the viewport so UIKit never exposes a phantom
    /// scrollable range where the indicator moves while terminal text stays put.
    static func documentHeight(
        viewportHeight: CGFloat,
        cellHeight: CGFloat,
        scale: CGFloat,
        scrollbar: (total: UInt64, len: UInt64)?
    ) -> CGFloat {
        guard viewportHeight > 0 else { return 0 }
        guard cellHeight > 0, let scrollbar, scrollbar.total > scrollbar.len else {
            return viewportHeight
        }
        let effectiveScale = scale > 0 ? scale : 1
        let modelScrollableHeight = CGFloat(scrollbar.total - scrollbar.len) * cellHeight
        return viewportHeight + modelScrollableHeight / effectiveScale
    }

    /// Whether multiplexer scroll-indicator tracking may treat the surface as
    /// on the alternate screen. Direct Mosh reconstructs the framebuffer
    /// without emitting smcup/1049, so Ghostty's alternate-screen flag remains
    /// false even while tmux/zellij renders copy mode.
    static func allowsMultiplexerScrollTrackingOnScreen(
        isMosh: Bool,
        isSurfaceAlternateActive: @autoclosure () -> Bool
    ) -> Bool {
        isMosh || isSurfaceAlternateActive()
    }

    /// Resolves the active screen's scrollbar state from live surface queries.
    /// Alternate screen never has scrollback; empty primary history resets the
    /// range to the current viewport row count so stale history heights clear.
    static func resolvedLiveScrollbar(
        isAlternateScreen: Bool,
        displayScrollbar: (total: UInt64, offset: UInt64, len: UInt64)?,
        surfaceRows: UInt16
    ) -> (total: UInt64, offset: UInt64, len: UInt64)? {
        if !isAlternateScreen, let displayScrollbar, displayScrollbar.total > displayScrollbar.len {
            return displayScrollbar
        }
        guard surfaceRows > 0 else { return nil }
        let rows = UInt64(surfaceRows)
        return (total: rows, offset: 0, len: rows)
    }

    /// Distinguishes programmatic/layout-clamped `scrollViewDidScroll` callbacks
    /// from genuine user scroll activity (finger drag, trackpad, discrete mouse
    /// wheel, or scrollbar gutter interaction).
    static func shouldIgnoreProgrammaticOrClampedScroll(
        isApplyingTerminalSync: Bool,
        isAdjustingLayoutGeometry: Bool,
        isUserInteracting: Bool,
        hasPendingHerdrReturnToLive: Bool,
        isNativeScrollPanActive: Bool,
        hasRecentDirectScrollInput: Bool
    ) -> Bool {
        if isApplyingTerminalSync {
            return true
        }
        if isAdjustingLayoutGeometry && !isUserInteracting {
            return true
        }
        if hasPendingHerdrReturnToLive
            && !isNativeScrollPanActive
            && !isUserInteracting
            && !hasRecentDirectScrollInput {
            return true
        }
        return false
    }

    /// Promotes indirect/non-drag scroll events (such as discrete mouse wheel
    /// ticks on iPadOS or native scrollbar thumb scrubbing) into live scrolling
    /// when UIKit omits `scrollViewWillBeginDragging`.
    static func shouldPromoteNonDragScrollToLive(
        isLiveScrolling: Bool,
        isAdjustingLayoutGeometry: Bool,
        hasRecentDirectScrollInput: Bool,
        isTouchScrollbarDrag: Bool
    ) -> Bool {
        guard !isLiveScrolling, !isAdjustingLayoutGeometry else { return false }
        return hasRecentDirectScrollInput || isTouchScrollbarDrag
    }

    enum ScrollbarDeferralCandidate: Equatable {
        case none
        case deferImmediately
        case deferIfIncomingHasScrollback
    }

    /// Cheap pre-query check deciding whether `TerminalScrollView` should defer
    /// resizing `documentView` and running synchronous Auto Layout while a user
    /// scroll gesture is active (either on an idle sibling pane, or on this pane
    /// well above the bottom edge), before acquiring Ghostty's renderer mutex.
    static func scrollbarDeferralCandidate(
        isThisPaneUserInteracting: Bool,
        isThisPaneDraggingOrDecelerating: Bool,
        isAnyTerminalScrolling: Bool,
        isLiveScrollingThisPane: Bool,
        multiplexerScrollActive: Bool,
        isActivelySelecting: Bool,
        hasExistingScrollbackDocument: Bool,
        distanceToMaxOffsetY: CGFloat,
        viewportHeight: CGFloat,
        revealsIndicator: Bool = false
    ) -> ScrollbarDeferralCandidate {
        guard !multiplexerScrollActive,
              !isActivelySelecting,
              viewportHeight > 0 else {
            return .none
        }
        // Case 1: Another pane (or sidebar) is actively scrolling while this pane
        // is completely idle — defer silent updates immediately without querying
        // the renderer mutex. Explicit programmatic scroll actions (`revealsIndicator`)
        // still apply immediately so keyboard/action jumps flash and scroll live.
        if !revealsIndicator && !isThisPaneUserInteracting && !isLiveScrollingThisPane && isAnyTerminalScrolling {
            return .deferImmediately
        }
        // Case 2: User is actively dragging or coasting THIS pane (excluding
        // stationary `isTracking` touches, which emit no drag/decelerate end
        // callback) well above the bottom edge (> 1 viewport of headroom).
        // Applies even when `revealsIndicator` is true: ordinary drags call
        // `noteUserScrollForScrollIndicator()`, and indicator visibility is
        // handled separately from resizing the scroll document.
        if isThisPaneDraggingOrDecelerating,
           hasExistingScrollbackDocument,
           distanceToMaxOffsetY > viewportHeight {
            return .deferIfIncomingHasScrollback
        }
        return .none
    }
}
