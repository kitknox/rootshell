import RootshellEffects
import UIKit
import Combine
import os
import GhosttyKit

/// Terminal scroll views moving under a finger or coasting. Ambient effects
/// pause meanwhile; their frames make the coast stutter.
enum TerminalScrollActivity {
    static let didChange = EffectEnvironment.scrollActivityChanged
    private static var scrolling: Set<ObjectIdentifier> = []
    static var isActive: Bool { !scrolling.isEmpty }

    static func setScrolling(_ active: Bool, _ id: ObjectIdentifier) {
        let wasActive = isActive
        if active { scrolling.insert(id) } else { scrolling.remove(id) }
        if isActive != wasActive { NotificationCenter.default.post(name: didChange, object: nil) }
    }
}

// Only the terminal column belongs to the keyboard touch shields. Leave
// exposed pinned sidebars to their own controls and scroll views.
final class KeyboardScrollProxy: UIScrollView {
    let navigationGestures = TerminalNavigationGestures()
    weak var pane: Ghostty.TerminalScrollView?
    let appPan = UIPanGestureRecognizer()
    let selectionPress = UILongPressGestureRecognizer()
    let selectionPan = UIPanGestureRecognizer()

    func updateGestures(scrollMode: Bool) {
        #if targetEnvironment(macCatalyst)
        let cursor = false
        #else
        let cursor = trackpadCursor != nil
        #endif
        navigationGestures.update(scrollMode: scrollMode, trackpadCursor: cursor)
        let fingers = scrollMode && !cursor ? 1 : 2
        panGestureRecognizer.maximumNumberOfTouches = fingers
        panGestureRecognizer.minimumNumberOfTouches = fingers
        appPan.minimumNumberOfTouches = panGestureRecognizer.minimumNumberOfTouches
        appPan.maximumNumberOfTouches = panGestureRecognizer.maximumNumberOfTouches
        selectionPress.isEnabled = scrollMode
        selectionPan.isEnabled = !scrollMode
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        guard let host = pane?.superview as? SplitTreeHostingView else { return true }
        let location = convert(point, to: host)
        return location.x >= host.bounds.minX && location.x <= host.bounds.maxX
    }

    #if !targetEnvironment(macCatalyst)
    /// The pane's trackpad cursor while it shows. It owns fingers on the
    /// shield just as it does on the terminal above.
    private var trackpadCursor: TrackpadCursorController? {
        guard let cursor = pane?.terminalView.trackpadCursor, cursor.isShowing else { return nil }
        return cursor
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === appPan, let trackpadCursor,
           !trackpadCursor.covers(appPan) || !trackpadCursor.allows(appPan) { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let trackpadCursor else { return super.touchesBegan(touches, with: event) }
        trackpadCursor.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let trackpadCursor else { return super.touchesMoved(touches, with: event) }
        trackpadCursor.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let trackpadCursor else { return super.touchesEnded(touches, with: event) }
        trackpadCursor.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let trackpadCursor else { return super.touchesCancelled(touches, with: event) }
        trackpadCursor.touchesCancelled(touches, with: event)
    }
    #endif
}

extension Ghostty {
    /// A UIScrollView wrapper for TerminalView that provides native iOS scrollback functionality.
    /// Based on the macOS SurfaceScrollView implementation.
    ///
    /// ## Architecture
    /// - In **normal mode**: UIScrollView handles finger scrolling with native physics
    /// - In **capture mode** (tmux, vim): UIScrollView is disabled, touches go to terminal
    /// - **Scroll wheel events** (Mac Catalyst, iPad trackpad) are handled by gesture recognizers
    ///   in TerminalViewScroll.swift and sent directly to Ghostty as mouse_scroll events
    @MainActor
    class TerminalScrollView: UIView, UIScrollViewDelegate {
    // MARK: - Properties

    /// The scroll view that provides native scrollbars and scroll physics
    private let scrollView: UIScrollView

    /// The document view that's sized to match total scrollback height
    private let documentView: UIView

    /// The terminal view (Metal renderer)
    let terminalView: TerminalView

    /// Track whether the user is actively scrolling (prevents fighting user gestures)
    private(set) var isLiveScrolling: Bool = false {
        didSet {
            if !isLiveScrolling {
                staleLiveScrollResetWorkItem?.cancel()
                staleLiveScrollResetWorkItem = nil
                endProxyIndicatorHold()
            }
            if isLiveScrolling != oldValue {
                TerminalScrollActivity.setScrolling(isLiveScrolling, ObjectIdentifier(self))
                #if os(iOS) && !targetEnvironment(macCatalyst)
                holdFullRefreshRate(isLiveScrolling)
                #endif
                // Selection handles stay away until the scroll settles.
                if !isLiveScrolling { terminalView.scheduleSelectionHandleSync(afterGhosttyAppTick: true) }
                // A final row can still be partly under the glass during a
                // drag. Check the actual offset once the gesture settles.
                if !isLiveScrolling, isAtCurrentScrollRangeBottom() {
                    terminalView.keyboardAccessory?.toolbarView.didReturnToLiveBottom()
                }
            }
        }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    private var fullRateLink: UIUpdateLink?

    /// iPhone slows a coast to 80, 60 and then 30 Hz as it settles, which
    /// reads as stutter in text. The range is exactly 120: a running link
    /// that allows less slows the coast further.
    private func holdFullRefreshRate(_ hold: Bool) {
        guard hold, traitCollection.userInterfaceIdiom == .phone, PowerManager.shared.tier == .full else {
            fullRateLink?.isEnabled = false
            return
        }
        if fullRateLink == nil {
            // UIKit traps a link that asks for continuous updates without an action.
            let link = UIUpdateLink(view: self) { _, _ in }
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            link.requiresContinuousUpdates = true
            fullRateLink = link
        }
        fullRateLink?.isEnabled = true
    }
    #endif

    /// Track whether the current drag started from touch (two-finger) vs trackpad
    private var isTouchScrolling: Bool = false

    /// Drag gain applied on top of the points→pixels coordinate scale, for every
    /// scroll mode (normal, line-scrollback, multiplexer). `1.0` = strict 1:1
    /// finger tracking, which is what we want during a slow, deliberate drag.
    /// The "fewer swipes" reach is NOT taken here (a flat gain > 1 also speeds up
    /// slow drags and breaks 1:1); it comes from the momentum coast below, which
    /// is velocity-dependent — only a fast flick releases with enough velocity to
    /// coast. Leave at 1.0 unless you deliberately want faster-than-finger drags.
    private static let scrollSpeedGain: CGFloat = 1.0

    /// Velocity-gated flick reach. The finger-down drag is ALWAYS 1:1 (at any
    /// speed) — acceleration happens only on release. At release we extend the
    /// momentum target by a multiplier that ramps from 1.0 (a slow, deliberate
    /// release settles tight) up to `flickReachMax` for a hard flick, so a single
    /// hard flick travels much farther while the active drag stays glued to the
    /// finger. Velocity is in points/millisecond (UIScrollView release velocity).
    private static let flickReachMax: CGFloat = 2      // momentum distance × at a hard flick
    private static let flickVelocityLo: CGFloat = 1.4  // pt/ms: at/below this, native (tight) settle
    private static let flickVelocityHi: CGFloat = 1.5  // pt/ms: at/above this, full flickReachMax

    /// Last touch-driven scroll offset (seeded on drag begin / rubber-band upkeep)
    private var lastTouchScrollOffsetY: CGFloat = 0

    /// True while an iPadOS native scrollbar thumb/gutter drag is driving offsets.
    private var isTouchScrollbarDrag: Bool = false

    /// True after a live scroll stream has entered top/bottom rubber-band overscroll.
    private var wasRubberBandingDuringScroll: Bool = false

    #if !targetEnvironment(macCatalyst)
    /// Fills the strip a rubber-band pull uncovers, so a translucent terminal
    /// keeps its surface without stacking a fill beneath itself.
    var overscrollFillColor: UIColor? {
        didSet {
            for fill in overscrollFills {
                fill.backgroundColor = overscrollFillColor
                fill.isHidden = overscrollFillColor == nil
            }
        }
    }

    /// Pinned above and below the terminal so they move with it in the same
    /// layout pass; the scroll view clips them to the uncovered strip.
    private let overscrollFills = [UIView(), UIView()]
    #endif

    /// True while TerminalScrollView is applying terminal/core-driven offset changes.
    private var isApplyingTerminalScrollSync: Bool = false

    /// Generation token for terminal/core-driven offset changes.
    private var terminalScrollSyncGeneration: UInt64 = 0

    /// True while applying a complete terminal/core scrollbar update,
    /// including document height/layout changes that can fire UIScrollView
    /// callbacks before the final contentOffset sync.
    private var isApplyingTerminalScrollbarUpdate: Bool = false

    /// Generation token for terminal/core scrollbar update passes.
    private var terminalScrollbarUpdateGeneration: UInt64 = 0

    /// Last time a real UIScrollView scroll was handled as user activity.
    private var lastLiveScrollEventTime: TimeInterval = 0

    /// Grace window for callbacks around live scroll streams before considering state stale.
    private static let staleLiveScrollGraceInterval: TimeInterval = 0.2

    /// Last time a scroll-wheel, trackpad, or scrollbar-gutter input event was
    /// routed to `scrollView`. Distinguishes non-drag user scroll events from
    /// programmatic/layout offset clamps on Mac Catalyst and iPadOS.
    private var lastDirectScrollInputTime: TimeInterval = 0
    private static let directScrollInputWindow: TimeInterval = 0.5

    /// Work item used to restore UIKit's native indicator after silent core sync.
    private var restoreNativeScrollIndicatorWorkItem: DispatchWorkItem?
    /// Silent syncs leave the indicator alone until then, after an action-scroll reveal.
    private var nativeScrollIndicatorRevealHoldUntil: TimeInterval = 0
    private var scrollNavigation = TerminalScrollbarAvailabilityPolicy.Navigation()

    func beginScrollNavigation(_ binding: String) {
        guard !isLiveScrolling, pinchAnchor != nil || (ownsKeyboardScroll && bottomUnderlap > 0) else { return }
        if scrollNavigation.begin(binding: binding, offset: UInt64(max(0, lastSentRow)),
                                  now: ProcessInfo.processInfo.systemUptime) {
            cancelFontPinchAnchor()
        }
    }

    #if !targetEnvironment(macCatalyst)
    /// One-shot: the next scrollbar sync came from the iOS status-bar
    /// "scroll to top" tap, so flash the native indicator instead of
    /// suppressing it like a silent output-driven sync. (Catalyst has no
    /// status-bar tap and a different indicator path, so this stays iOS-only.)
    private var pendingStatusBarScrollIndicatorReveal = false
    #endif

    // A proxy drives contentOffset without starting a native indicator drag.
    private var proxyHoldsIndicator = false

    /// Work item used to release a native indicator hold.
    private var scrollIndicatorHoldWorkItem: DispatchWorkItem?

    /// Idle timer clearing `isLiveScrolling` after non-drag scroll inputs
    /// (mouse wheel, trackpad without drag callbacks, scrollbar scrubbing).
    private var staleLiveScrollResetWorkItem: DispatchWorkItem?

    #if targetEnvironment(macCatalyst)
    /// Original offset for an in-flight Catalyst indicator nudge.
    private var catalystSelectionIndicatorNudgeOriginalOffset: CGPoint?

    /// Pending check that a deceleration has come to rest.
    private var restWatchTask: Task<Void, Never>?
    #endif

    /// Last row position sent to Ghostty core (prevents update loops)
    private var lastSentRow: Int = 0

    /// Last render-only smooth scroll offset sent to Ghostty.
    private var lastSentSmoothScrollOffset: CGFloat = 0

    /// True after a user-driven primary scrollback gesture has put Ghostty in
    /// smooth scrollback mode. Passive output scrollbar updates should preserve
    /// that mode until the viewport actually returns to the live bottom.
    private var userParkedInSmoothScrollback: Bool = false

    /// Last scrollbar sample seen by this wrapper. Used to decide whether the
    /// native scroll view was at the live bottom before output grew the scroll
    /// range, even if Catalyst has `isLiveScrolling` set from scroll callbacks.
    private var lastObservedScrollbar: Ghostty.Action.Scrollbar? {
        didSet {
            guard !isLiveScrolling, let oldValue, oldValue.offset + oldValue.len < oldValue.total,
                  !isScrollViewUserInteracting else { return }
            if let current = lastObservedScrollbar, current.offset + current.len < current.total { return }
            terminalView.keyboardAccessory?.toolbarView.didReturnToLiveBottom()
        }
    }

    /// Cached line-scroll setting used by the hot scroll path.
    private var useLineScrollback: Bool = SettingsStore.shared.value(Settings.Gestures.lineScrollback)

    /// Cached rubber-band setting used by the hot scroll path.
    private var useRubberBandScrollback: Bool = SettingsStore.shared.value(Settings.Gestures.rubberBandScrollback)

    /// Last time multiplexer-owned scroll updates asked UIKit to reveal the native scrollbar.
    private var lastMultiplexerScrollIndicatorRevealTime: TimeInterval = 0

    /// Last time selection auto-scroll asked UIKit to reveal the native scrollbar.
    private var lastSelectionScrollIndicatorRevealTime: TimeInterval = 0

    /// Minimum interval between multiplexer-driven native indicator reveal requests.
    private static let multiplexerScrollIndicatorRevealInterval: TimeInterval = 0.75

    /// Minimum interval between selection-driven native indicator reveal requests.
    private static let selectionScrollIndicatorRevealInterval: TimeInterval = 0.25

    /// Notification observers
    private var observers: [NSObjectProtocol] = []

    /// Whether a scrollbar geometry update was deferred while scrolling was active.
    private var hasDeferredScrollbarUpdate = false

    /// Document view height constraint (stored for efficient updates)
    private var documentHeightConstraint: NSLayoutConstraint?

    /// Offset from the fixed viewport, nonzero only during rubber banding.
    private var terminalTopConstraint: NSLayoutConstraint?

    private var scrollViewBottomConstraint: NSLayoutConstraint?

    // The shared keyboard uncovers every bottom pane, including readers
    // whose scroll offset stays fixed. Only the covered track is inset.
    func updateScrollIndicator(visibleUnderlap: CGFloat) {
        coveredUnderlap = TerminalScrollbarAvailabilityPolicy.indicatorBottomInset(
            underlap: bottomUnderlap, revealed: visibleUnderlap)
    }

    /// The part of `bottomUnderlap` the toolbar and keyboard still cover.
    private(set) var coveredUnderlap: CGFloat = 0 {
        didSet {
            guard coveredUnderlap != oldValue else { return }
            scrollView.verticalScrollIndicatorInsets.bottom = coveredUnderlap
            #if !targetEnvironment(macCatalyst)
            terminalView.trackpadCursor?.boundsDidChange()
            #endif
        }
    }

    /// How far the scroll view, and the terminal in it, reach below this view:
    /// under a glass toolbar and the keyboard. The terminal insets its grid by as
    /// much, so only scrollback is drawn there. Nothing here clips that band.
    var bottomUnderlap: CGFloat = 0 {
        didSet {
            guard bottomUnderlap != oldValue else { return }
            let pinned = keyboardParked && isAtCurrentScrollRangeBottom()
            if keyboardParked, bottomUnderlap > 0, !keyboardGridExpanded, !isLiveScrolling,
               !isScrollViewUserInteracting, !returningFromScrollback, !terminalView.isActivelySelecting {
                // Keep the old viewport and inset paired until the new rows
                // arrive. A temporary clamp must not turn a reader into a follower.
                let gap = scrollableOffsetRangeY().upperBound - scrollView.contentOffset.y
                parkedResize.begin(length: terminalView.scrollbar?.len, pinned: pinned,
                                   readingUnderlap: bottomUnderlap - oldValue >= gap ? oldValue : nil)
            }
            scrollViewBottomConstraint?.constant = bottomUnderlap
            terminalView.setNeedsLayout()
            // The split view finishes a handoff once every pane has its new space.
            if keyboardHandoff != nil { return applyCardClip() }
            if keyboardParked, bottomUnderlap > 0 {
                updateKeyboardScrollRange()
                // The expanded grid can keep identical scroll geometry, so
                // there may be no scroll callback to refresh the translation.
                if !keyboardGridExpanded, !isLiveScrolling, !isScrollViewUserInteracting,
                   !returningFromScrollback, let bar = terminalView.scrollbar,
                   pinned {
                    followParkedBottom(bar)
                } else {
                    updateTerminalPositionForCurrentOffset()
                }
            }
            #if os(iOS) && !targetEnvironment(macCatalyst)
            if fullScreenKeyboardHidden {
                if bottomUnderlap <= 0 { stopKeyboardParking() }
                else if appSlideLink == nil && appKeyboardPan == nil && !returningAppKeyboard { terminalView.keyboardAccessoryController?.setScrollbackDepth(bottomUnderlap) }
            }
            #endif
            if bottomUnderlap <= 0 {
                cancelKeyboardReturn()
                revealingKeyboardSpace = false
                nonDragKeyboardReveal = false
                endSharedKeyboardHide()
                keyboardParked = false
                setKeyboardGridExpanded(false)
                // The parked edge sat a keyboard above the live rows.
                if pinned && ownsKeyboardScroll { scrollToBottom() }
                #if os(iOS) && !targetEnvironment(macCatalyst)
                terminalView.keyboardAccessoryController?.setScrollbackDepth(0)
                #endif
            }
            applyCardClip()
        }
    }

    /// A rounded pane card clips to its shape. With an underlap the shape reaches
    /// on down under the toolbar and keyboard, so scrollback is not cut at the pane.
    var clipsToCard = false {
        didSet { if clipsToCard != oldValue { applyCardClip() } }
    }
    private lazy var cardMask = CAShapeLayer()

    private func applyCardClip() {
        guard clipsToCard, bottomUnderlap > 0 else {
            layer.mask = nil
            clipsToBounds = clipsToCard
            return
        }
        clipsToBounds = false
        var shape = bounds
        shape.size.height += bottomUnderlap
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardMask.frame = bounds
        cardMask.path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: shape.size),
                                     cornerRadius: PaneCardStyle.cornerRadius).cgPath
        CATransaction.commit()
        if layer.mask !== cardMask { layer.mask = cardMask }
    }

    private var lastSyncedScrollBoundsHeight: CGFloat = -1
    private var lastSyncedScrollScale: CGFloat = -1

    override func layoutSubviews() {
        let priorOffset = scrollView.contentOffset
        let hadPriorLayout = lastSyncedScrollBoundsHeight > 0
        let priorScale = lastSyncedScrollScale > 0 ? lastSyncedScrollScale : nil
        let wasAtBottomBeforeLayout = hadPriorLayout
            ? (lastObservedScrollbar.map { isVisuallyAtLiveBottom(scrollbar: $0, scaleOverride: priorScale) }
                ?? isAtCurrentScrollRangeBottom())
            : true
        super.layoutSubviews()
        if layer.mask === cardMask { applyCardClip() }
        placeImageStack()
        // A new view for the pane, such as after a split, takes over what is showing.
        if imageStackHostView == nil, terminalView.imagePreviews?.announced != nil { updateImageStack() }
        syncDocumentGeometryForLayout(
            priorOffset: priorOffset,
            hadPriorLayout: hadPriorLayout,
            wasAtBottomBeforeLayout: wasAtBottomBeforeLayout
        )
        // The handles sit in the window. A pane can move there, as a dragged
        // floating card does, without the terminal itself laying out.
        if terminalView.selectionHandlesVisible { terminalView.scheduleSelectionHandleSync() }
    }

    /// Progress bar view (for OSC 9;4 progress indicators)
    private var progressBarView: ProgressBarView?

    /// The pane edge the progress bar hugs: the side the tab strip is on.
    var progressBarPosition: TabBarPosition = .top {
        didSet {
            guard progressBarPosition != oldValue, progressBarView != nil else { return }
            removeProgressBarView()
            updateProgressBar(report: terminalView.progressReport)
        }
    }

    /// The active focused pane routes its OSC progress into the integrated tab
    /// edge. Observation stays alive while presentation is suppressed so the
    /// current report can be restored immediately when routing ends.
    private var isProgressBarPresentationSuppressed = false

    /// Last observed terminal cell metrics (for Observation deduplication).
    private var lastObservedCellSize: CGSize?

    /// Last observed mouse-capture/fallback-scrolling state.
    private var lastObservedMouseCaptureState: (isCaptured: Bool, fallbackScrolling: Bool)?

    /// Coalesces capture-state refreshes requested during hit testing.
    private var mouseCaptureRefreshPending = false

    /// Last observed multiplexer scroll-active state.
    private var lastObservedMultiplexerScrollActive: Bool?

    /// Mosh roam banner host view (SwiftUI overlay via UIHostingController)
    private var roamBannerHostView: MoshRoamBannerHostView?

    /// Cancellable for observing Mosh session roam banner state
    private var roamBannerCancellable: AnyCancellable?

    /// Attachment upload banner host view
    private var uploadBannerHostView: AttachmentUploadBannerHostView?

    /// The newest image a program showed, in the corner for a few seconds.
    private var imageStackHostView: PaneImageStackHostView?
    private var imageStackTopConstraint: NSLayoutConstraint?

    /// SSH auth-banner card host view (shows SSH_MSG_USERAUTH_BANNER live
    /// during authentication)
    private var authBannerCardHostView: SSHAuthBannerCardHostView?

    /// The auth card's top constraint. Recomputed whenever any banner in the
    /// stacking chain changes — anchoring only at creation goes stale when the
    /// roam/upload banner above it appears or is removed.
    private var authBannerCardTopConstraint: NSLayoutConstraint?

    /// Task consuming the session's auth-banner card state stream
    private var authBannerObserveTask: Task<Void, Never>?

    /// Cancellable for observing terminal session changes
    private var sessionObserverCancellable: AnyCancellable?

    /// Streams that can change the pane background behind the scrollbar and Glass Bar.
    private var paneContrastTasks: [Task<Void, Never>] = []

    /// False for overlays (the Visor) whose surface never shows the backdrop.
    var drawsOverBackdrop = true {
        didSet { if drawsOverBackdrop != oldValue { updatePaneContrast() } }
    }

    /// Whether we're in a post-foreground grace period where the roam banner UI is suppressed
    private var foregroundBannerGraceActive: Bool = false

    /// Task that clears the foreground grace period after a delay
    private var foregroundBannerGraceTask: Task<Void, Never>?

    /// Last banner state received during grace period (for replay after grace expires)
    private var suppressedBannerState: MoshRoamBannerState?

    /// The transport's own banner. It takes precedence over the multiplexer's:
    /// a link that is down explains a control connection that is not answering.
    private var transportBannerState: MoshRoamBannerState?

    /// Offered with the transport's banner only.
    private var rebuildTransportAction: (() -> Void)?

    private var isNetworkOffline = false
    private var offlineCancellable: AnyCancellable?

    // MARK: - Initialization

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
        #if targetEnvironment(macCatalyst)
        self.scrollView = TabSwipeYieldingScrollView()
        #else
        self.scrollView = LayoutAwareScrollView()
        #endif
        self.documentView = UIView()

        super.init(frame: .zero)

        // Configure this view for transparency
        backgroundColor = .clear
        isOpaque = false
        #if targetEnvironment(macCatalyst)
        clipsToBounds = true
        #endif

        setupScrollView()
        setupDocumentView()
        setupTerminalView()
        #if os(iOS) && !targetEnvironment(macCatalyst)
        terminalView.keyboardAccessoryController?.scrollbackGestures = scrollbackGestures
        terminalView.keyboardAccessoryController?.keyGestures = keyGestures
        #endif
        setupPaneContrastObservers()
        setupNotifications()
        setupProgressBar()
        setupCellSizeObserver()
        setupMouseCaptureObserver()
        setupMultiplexerScrollActiveObserver()
        setupDropInteraction()
        setupMoshRoamBannerObserver()
        setupUploadBannerObserver()

        terminalView.synchronizeScrollbarFromSurfaceIfNeeded(notify: false)
        if terminalView.scrollbar != nil {
            synchronizeToTerminalScrollbar()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        foregroundBannerGraceTask?.cancel()
        authBannerObserveTask?.cancel()
        paneContrastTasks.forEach { $0.cancel() }
        restoreNativeScrollIndicatorWorkItem?.cancel()
        scrollIndicatorHoldWorkItem?.cancel()
        staleLiveScrollResetWorkItem?.cancel()
        // Clean up notification observers
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        let id = ObjectIdentifier(self)
        Task { @MainActor in TerminalScrollActivity.setScrolling(false, id) }
    }

    // MARK: - Hit Testing

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hitView = routedHitTest(point, with: event)
        #if targetEnvironment(macCatalyst)
        // Hit testing is the last moment before UIKit decides which
        // recognizers get this touch. A right-click is left alone: it is
        // never a finger, and its menu can take the click before the
        // terminal sees it.
        if let event, event.type == .touches, !event.buttonMask.contains(.secondary),
           hitView === terminalView {
            terminalView.withholdFingerFromAncestorContextMenus()
        }
        #endif
        return hitView
    }

    /// Custom hit testing to bypass UIScrollView in capture mode
    /// This ensures touches reach TerminalView for tmux divider dragging, etc.
    private func routedHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The gateway replaces the terminal's input surface. Route clicks and
        // scrolling to its hosted controls before capture, scrollbar, or
        // Catalyst's transparent-scroll-view routing can claim the event.
        if let gatewayView = terminalView.gatewayHost?.view,
           let hitView = gatewayView.hitTest(convert(point, to: gatewayView), with: event) {
            return hitView
        }

        // Query Ghostty directly for capture state (don't rely on cached isMouseCaptured)
        // This ensures we have the current state at the moment of touch
        let isCaptured: Bool
        if let surface = terminalView.surface {
            isCaptured = ghostty_surface_mouse_captured(surface)

            // Hit testing can run during SwiftUI view updates. Defer publication
            // and re-read the current capture state when the callback executes.
            if terminalView.isMouseCaptured != isCaptured && !mouseCaptureRefreshPending {
                mouseCaptureRefreshPending = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.mouseCaptureRefreshPending = false
                    self.terminalView.updateMouseCaptureState()
                }
            }
        } else {
            isCaptured = false
        }

        // Captured apps and server scrollback use TerminalView's gestures.
        // Bypass UIScrollView's touch interception; pointer capture remains
        // independent so uncaptured fallback panes can select text normally.
        if isCaptured || terminalView.usesHerdrFallbackScrolling {
            // But first check if the touch lands on an interactive floating
            // overlay so it still receives taps during mouse capture — otherwise
            // the in-bounds fall-through below hands the touch to terminalView
            // and it's forwarded to the captured app as a mouse event (the
            // slider/Reset button never see it). The brightness HUD is
            // cross-platform; the dimension overlay is iOS-only.
            if let hitView = brightnessHUDHitTest(point, with: event) {
                return hitView
            }

            if let hitView = authBannerCardHitTest(point, with: event) ?? roamBannerHitTest(point, with: event)
                ?? imageStackHitTest(point, with: event) {
                return hitView
            }

            if let hitView = dimensionOverlayHitTest(point, with: event) {
                return hitView
            }

            let terminalPoint = convert(point, to: terminalView)
            if let overlayHit = terminalView.hitTestCollapsedKeyboardToolbarButton(terminalPoint, with: event) {
                return overlayHit
            }

            if terminalView.bounds.contains(terminalPoint) {
                return terminalView
            }
        }

        #if targetEnvironment(macCatalyst)
        // The transparent scroll view is layered above the fixed terminal on
        // Catalyst so its native scrollbar remains visible and interactive.
        // Route only scroll-wheel/trackpad events back to UIScrollView so its
        // native momentum remains intact; clicks/presses still hit TerminalView.
        if event?.type == .scroll {
            let scrollPoint = convert(point, to: scrollView)
            if scrollView.bounds.contains(scrollPoint) {
                noteDirectScrollInput()
                return scrollView
            }
        }

        let inScrollbarGutter = isPointInCatalystScrollbarGutter(point)
        if event?.type != .scroll {
            // Decided here, before a press at this point reaches the pan.
            setNativePanAcceptsPointer(inScrollbarGutter)
        }
        if inScrollbarGutter {
            if event?.type == .touches {
                noteDirectScrollInput()
                terminalView.cancelHerdrReturnToLive()
            }
            return scrollView
        }

        // The brightness HUD is an interactive overlay added to terminalView,
        // which sits *below* the transparent scroll view on Catalyst. Without
        // this carve-out the in-bounds check below returns terminalView for
        // every click — swallowing the HUD slider and Reset button (they never
        // receive clicks). This branch runs whether or not mouse capture is
        // active, so it's the macOS-non-capture analogue of the capture-mode
        // carve-out above.
        if let hitView = brightnessHUDHitTest(point, with: event) {
            return hitView
        }

        // Same carve-out for the auth-banner card: it must stay tappable on
        // Catalyst where the in-bounds check below would otherwise return
        // terminalView for every click.
        if let hitView = authBannerCardHitTest(point, with: event) ?? roamBannerHitTest(point, with: event)
                ?? imageStackHitTest(point, with: event) {
            return hitView
        }

        if let hitView = dimensionOverlayHitTest(point, with: event) {
            return hitView
        }

        let terminalPoint = convert(point, to: terminalView)
        if terminalView.bounds.contains(terminalPoint) {
            if let event {
                terminalView.lastPointerEventWasSecondaryClick = event.buttonMask.contains(.secondary)
            }
            return terminalView
        }
        #endif

        #if !targetEnvironment(macCatalyst)
        if event?.type == .scroll {
            noteDirectScrollInput()
        } else if event?.type == .touches {
            isTouchScrollbarDrag = isPointInTouchScrollbarGutter(point)
            if isTouchScrollbarDrag {
                noteDirectScrollInput()
                terminalView.cancelHerdrReturnToLive()
            }
        }
        #endif

        // In non-capture mode, use default hit testing (UIScrollView handles scrolling)
        return super.hitTest(point, with: event)
    }

    /// Whether `gesture` is the scroll view's own pan, wherever it is hosted.
    func isNativeScrollPan(_ gesture: UIGestureRecognizer) -> Bool {
        gesture === scrollView.panGestureRecognizer
    }

    /// If the brightness HUD covers `point`, return the hit subview so it
    /// receives the click/touch. The HUD host is sized to its pill via
    /// intrinsic-content constraints, so this returns nil for points outside
    /// it and the caller falls through to normal routing.
    private func brightnessHUDHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hudView = terminalView.brightnessHUDHost?.view, hudView.alpha > 0 else {
            return nil
        }
        let hudPoint = convert(point, to: hudView)
        return hudView.hitTest(hudPoint, with: event)
    }

    /// The pinch-zoom size overlay's Reset button, when showing under `point`.
    private func dimensionOverlayHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let overlayView = terminalView.dimensionOverlayHost?.view, overlayView.alpha > 0 else {
            return nil
        }
        return overlayView.hitTest(convert(point, to: overlayView), with: event)
    }

    /// If the SSH auth-banner card covers `point`, return the hit subview so
    /// its open/copy/collapse controls receive the click/touch even during
    /// mouse capture or under the Catalyst transparent-scroll-view routing.
    private func authBannerCardHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let cardView = authBannerCardHostView, cardView.superview != nil,
              cardView.alpha > 0 else {
            return nil
        }
        let cardPoint = convert(point, to: cardView)
        return cardView.hitTest(cardPoint, with: event)
    }

    /// Same for the image stack. Scrolling over it still scrolls the terminal.
    private func imageStackHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard event?.type != .scroll, let stack = imageStackHostView else { return nil }
        return stack.hitTest(convert(point, to: stack), with: event)
    }

    /// Same for the banner, which takes touches only while it has a button.
    private func roamBannerHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let banner = roamBannerHostView else { return nil }
        return banner.hitTest(convert(point, to: banner), with: event)
    }

    #if !targetEnvironment(macCatalyst)
    private func isPointInTouchScrollbarGutter(_ point: CGPoint) -> Bool {
        guard scrollView.isScrollEnabled,
              scrollView.showsVerticalScrollIndicator,
              scrollView.contentSize.height > scrollView.bounds.height else {
            return false
        }

        let scrollPoint = convert(point, to: scrollView)
        guard scrollView.bounds.contains(scrollPoint) else { return false }

        // Prefer the actual private indicator view frame when UIKit exposes it.
        for subview in scrollView.subviews where subview !== documentView {
            guard !subview.isHidden, subview.alpha > 0.01 else { continue }
            let frame = subview.frame
            guard frame.width <= 32, frame.maxX >= scrollView.bounds.maxX - 32 else { continue }
            if frame.insetBy(dx: -8, dy: -8).contains(scrollPoint) {
                return true
            }
        }

        // Fallback for the moment before UIKit has materialized the indicator view.
        return scrollPoint.x >= scrollView.bounds.maxX - 22
    }
    #endif

    #if targetEnvironment(macCatalyst)
    /// The native pan is exclusive with the wrapper's tab swipe. Route the
    /// horizontal-intent decision to the terminal so the pan stands aside.
    func yieldNativePanToTrackpadTabSwipe(_ shouldYield: @escaping (UIPanGestureRecognizer) -> Bool) {
        (scrollView as? TabSwipeYieldingScrollView)?.yieldsToTabSwipe = shouldYield
    }

    var isNativeScrollPanActive: Bool {
        let state = scrollView.panGestureRecognizer.state
        return state == .began || state == .changed
    }

    /// The pointer may drive the scroll view's pan only on the scrollbar,
    /// where it drags the knob and pages the track. Anywhere else a pointer
    /// drag belongs to the terminal; a finger scrolls everywhere.
    private func setNativePanAcceptsPointer(_ acceptsPointer: Bool) {
        let types: [UITouch.TouchType] = acceptsPointer
            ? [.direct, .indirect, .pencil, .indirectPointer]
            : [.direct]
        let allowed = types.map { NSNumber(value: $0.rawValue) }
        let pan = scrollView.panGestureRecognizer
        if pan.allowedTouchTypes != allowed {
            pan.allowedTouchTypes = allowed
        }
    }

    private func isPointInCatalystScrollbarGutter(_ point: CGPoint) -> Bool {
        guard scrollView.isScrollEnabled,
              scrollView.showsVerticalScrollIndicator,
              scrollView.contentSize.height > scrollView.bounds.height else {
            return false
        }

        let scrollPoint = convert(point, to: scrollView)
        guard scrollView.bounds.contains(scrollPoint) else { return false }

        // Prefer the actual private indicator view frame when UIKit exposes it.
        for subview in scrollView.subviews where subview !== documentView {
            guard !subview.isHidden, subview.alpha > 0.01 else { continue }
            let frame = subview.frame
            guard frame.width <= 32, frame.maxX >= scrollView.bounds.maxX - 32 else { continue }
            if frame.insetBy(dx: -8, dy: -8).contains(scrollPoint) {
                return true
            }
        }

        // Fallback for the moment before UIKit has materialized the indicator view.
        return scrollPoint.x >= scrollView.bounds.maxX - 22
    }
    #endif

    // MARK: - Setup

    private func setupScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self

        // Configure for transparency
        scrollView.backgroundColor = .clear
        scrollView.isOpaque = false

        // Enable scrolling on all platforms for scrollbar dragging
        // On Mac Catalyst, scroll wheel events are handled by AppKit swizzling
        // (see TerminalViewScroll.swift), but UIScrollView still provides scrollbar
        // On iOS, UIScrollView handles finger scrolling with native physics
        // Will be disabled dynamically when mouse capture is active (tmux, vim)
        scrollView.isScrollEnabled = true

        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = false
        updatePaneContrast()
        scrollView.bounces = false
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false

        // iOS 11.1+: Use content inset adjustment behavior for safe area
        scrollView.contentInsetAdjustmentBehavior = .never

        // Allow touches to reach TerminalView for tap gestures
        scrollView.delaysContentTouches = false
        // Let scroll view cancel touches when scrolling starts
        scrollView.canCancelContentTouches = true
        // Prevent automatic scroll-to-top on status bar tap
        scrollView.scrollsToTop = false

        // Enable UIScrollView to handle Magic Keyboard trackpad scroll wheel events
        // This provides native momentum and physics for trackpad scrolling in non-capture mode.
        // On Catalyst the Metal terminal is a fixed sibling above the scroll view, so native
        // scrolling only moves the blank range model underneath it.
        scrollView.panGestureRecognizer.allowedScrollTypesMask = [.continuous, .discrete]
        #if !targetEnvironment(macCatalyst)
        // Set touch requirements based on current touch mode
        updateScrollViewTouchRequirements()
        #endif
        updateRubberBandScrollBehavior()

        addSubview(scrollView)

        let bottom = scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: bottomUnderlap)
        scrollViewBottomConstraint = bottom
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom
        ])
    }

    #if !targetEnvironment(macCatalyst)
    /// Update scroll view pan gesture touch requirements based on touch mode
    private func updateScrollViewTouchRequirements() {
        let scrollMode = SettingsStore.shared.value(Settings.Gestures.scrollMode)
        // A drifting pinch can also start a pan. During reflow that would
        // reinterpret the old pixel offset using the new row height.
        let pan = scrollView.panGestureRecognizer
        pan.maximumNumberOfTouches = scrollMode ? 1 : 2
        pan.minimumNumberOfTouches = scrollMode ? 1 : 2
    }
    #endif

    // MARK: - Pane Contrast

    /// Everything `paneBackgroundColor` and `EffectiveSurface` read: theme and
    /// overrides, OSC 11, Host Tint, and a backdrop through a translucent terminal.
    private func setupPaneContrastObservers() {
        armPaneContrastObservation()
        let paneBackgroundChanges = NotificationCenter.default.notifications(
            named: .terminalPaneBackgroundDidChange, object: terminalView)
        let settingChanges = SettingsStore.shared.changes()
        let fingerprintChanges = HostFingerprintRegistry.shared.changes()
        paneContrastTasks = [
            Task { @MainActor [weak self] in
                for await _ in paneBackgroundChanges {
                    self?.updatePaneContrast()
                }
            },
            Task { @MainActor [weak self] in
                for await change in settingChanges where change.contains(Settings.Theme.hostTint.name) {
                    self?.updatePaneContrast()
                }
            },
            Task { @MainActor [weak self] in
                for await _ in fingerprintChanges {
                    self?.updatePaneContrast()
                }
            },
        ]
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: TerminalScrollView, _: UITraitCollection) in
            self.updatePaneContrast()
        }
    }

    private func armPaneContrastObservation() {
        withObservationTracking {
            _ = ThemeManager.shared.currentTheme
            // Replaced when a custom theme is saved in place under the same name.
            _ = ThemeManager.shared.availableThemes
            _ = ThemeOverrideManager.shared.windowOverrides
            _ = ThemeOverrideManager.shared.tabOverrides
            _ = TransparencyManager.shared.effectiveBackgroundOpacity
            _ = EffectManager.shared.isBackdropEnabled
            _ = EffectManager.shared.backdropLook
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updatePaneContrast()
                self?.armPaneContrastObservation()
            }
        }
    }

    /// Use the same surface for the scroll indicator and the toolbar floating over it.
    private func updatePaneContrast() {
        let isLight = terminalView.paneSurfaceIsLight(overBackdrop: drawsOverBackdrop)
            ?? (traitCollection.userInterfaceStyle != .dark)
        let style: UIScrollView.IndicatorStyle = isLight ? .black : .white
        if scrollView.indicatorStyle != style { scrollView.indicatorStyle = style }
        terminalView.keyboardAccessory?.toolbarView.paneInterfaceStyle = isLight ? .light : .dark
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A moved pane may fall under another tab or window override.
        if window != nil { updatePaneContrast() }
        else if keyboardHandoff == nil, returningFromScrollback || fullScreenKeyboardHidden { stopKeyboardParking() }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    override func willMove(toWindow newWindow: UIWindow?) {
        // A zoom change takes the pane out before focus moves. The hide
        // belongs to the window, so hand it over while there still is one.
        if newWindow == nil, window != nil {
            terminalView.keyboardAccessoryController?.handOffSharedHide()
            // The pane can come back in another wrapper, which knows nothing
            // of the parked offset.
            if keyboardHandoff?.atPrompt == true, let bar = terminalView.scrollbar {
                terminalView.scrollToRowSmooth(row: Int(bar.total > bar.len ? bar.total - bar.len : 0), offset: 0)
            }
        }
        super.willMove(toWindow: newWindow)
    }
    #endif

    private func setupDocumentView() {
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.backgroundColor = .clear
        scrollView.addSubview(documentView)

        // Create explicit height constraint (updated from viewport + scrollback).
        // Start at 0 rather than an arbitrary constant so an un-synced pane
        // never exposes a phantom scrollable range before layout/metrics arrive;
        // layoutSubviews sizes it to the viewport immediately.
        let heightConstraint = documentView.heightAnchor.constraint(equalToConstant: 0)
        heightConstraint.priority = .required
        self.documentHeightConstraint = heightConstraint

        // Document view fills scroll view's content area
        NSLayoutConstraint.activate([
            documentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            documentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),

            // Width matches frame (no horizontal scrolling)
            documentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),

            // Height constraint (updated dynamically based on scrollback)
            heightConstraint
        ])
    }

    private func setupTerminalView() {
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        // Here, above both the scroll view and the terminal, it sees scrolls
        // whether or not the program in the pane has captured the mouse.
        addGestureRecognizer(RexWheelGestureRecognizer(terminal: terminalView))
        (scrollView as? LayoutAwareScrollView)?.yieldsToWheelBinding = { [weak terminalView] pan in
            terminalView?.isRexBoundScroll(pan) ?? false
        }
        // Let SplitTreeHostingView.attach find this wrapper instead of building a
        // second one around the same terminal (both platforms — the Catalyst branch
        // below doesn't set enclosingScrollView).
        terminalView.enclosingTerminalScrollView = self
        terminalView.suppressBottomInsetUpdatesForScrollRubberBand = false
        terminalView.setNeedsLayout()

        #if targetEnvironment(macCatalyst)
        insertSubview(terminalView, belowSubview: scrollView)

        // On Catalyst the Metal terminal must not be part of the UIScrollView's
        // moving document hierarchy. Keep it pinned under a transparent scroll
        // view so the native scrollbar remains visible and interactive.
        NSLayoutConstraint.activate([
            terminalView.topAnchor.constraint(equalTo: topAnchor),
            terminalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        // Trackpad tab-swipe must reach the gesture in both capture mode (events
        // route to terminalView via hitTest) and non-capture mode (events route
        // to scrollView). Attach to the shared parent so UIKit walks up to it
        // from either child.
        terminalView.attachTrackpadTabSwipeGesture(to: self)

        // A finger on a touch display lands on the pinned terminal, not the
        // scroll view. Host the scroll view's own pan here, above both, so the
        // finger scrolls natively like on iPad. Wheel and trackpad scrolling
        // still reach it; pointer drags stay with the terminal for selection.
        setNativePanAcceptsPointer(false)
        addGestureRecognizer(scrollView.panGestureRecognizer)
        #else
        documentView.addSubview(terminalView)
        #if os(iOS)
        // Alternate-screen programs without mouse reporting have no local
        // history. Give their vertical pans to Ghostty's wheel handler.
        let appPan = UIPanGestureRecognizer(target: terminalView, action: #selector(TerminalView.handleCaptureScrollPan(_:)))
        appPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        appPan.delegate = self
        terminalView.addGestureRecognizer(appPan)
        scrollView.panGestureRecognizer.require(toFail: appPan)
        #endif

        // Set weak reference for long-press selection to disable scroll during selection
        terminalView.enclosingScrollView = scrollView

        // Opt into the iOS status-bar "scroll to top" gesture if this pane is
        // already the focused one. focusDidChange may have run before the
        // terminal was attached here (new tab), when enclosingScrollView was
        // still nil, so seed the flag now from the current focus state.
        scrollView.scrollsToTop = terminalView.isLogicallyFocused

        // Ghostty scrolls the rows. Pin its surface to the viewport so a
        // keyboard layout pass cannot move it with the document for a frame.
        let topConstraint = terminalView.topAnchor.constraint(equalTo: scrollView.frameLayoutGuide.topAnchor)
        terminalTopConstraint = topConstraint
        NSLayoutConstraint.activate([
            topConstraint,
            terminalView.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),

            // Height matches scroll view frame (visible area)
            terminalView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        let (topFill, bottomFill) = (overscrollFills[0], overscrollFills[1])
        for fill in overscrollFills {
            fill.translatesAutoresizingMaskIntoConstraints = false
            fill.isUserInteractionEnabled = false
            fill.isHidden = overscrollFillColor == nil
            documentView.addSubview(fill)
            NSLayoutConstraint.activate([
                fill.leadingAnchor.constraint(equalTo: terminalView.leadingAnchor),
                fill.trailingAnchor.constraint(equalTo: terminalView.trailingAnchor),
                fill.heightAnchor.constraint(equalTo: terminalView.heightAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            topFill.bottomAnchor.constraint(equalTo: terminalView.topAnchor),
            bottomFill.topAnchor.constraint(equalTo: terminalView.bottomAnchor)
        ])
        #endif

    }

    private func setupNotifications() {
        // Listen for scrollbar updates from Ghostty core
        let scrollbarObserver = NotificationCenter.default.addObserver(
            forName: .ghosttyDidUpdateScrollbar,
            object: terminalView,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            // Read now: a later update may land before the task runs.
            let revealsIndicator = notification.userInfo?[
                ScrollbarUpdateKey.revealsIndicator] as? Bool ?? false
            Task { @MainActor in
                self.handleScrollbarUpdate(revealsIndicator: revealsIndicator)
            }
        }
        observers.append(scrollbarObserver)

        // Listen for scrolling setting changes to update gesture requirements and
        // clear any render-only smooth scroll offset from the previous mode.
        let scrollingSettingsObserver = NotificationCenter.default.addObserver(
            forName: .touchModeChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let lineScrollback = SettingsStore.shared.value(Settings.Gestures.lineScrollback)
                if lineScrollback && !self.useLineScrollback {
                    self.followSiblingKeyboard(0)
                    self.stopKeyboardParking()
                }
                self.useLineScrollback = lineScrollback
                self.useRubberBandScrollback = SettingsStore.shared.value(Settings.Gestures.rubberBandScrollback)
                #if !targetEnvironment(macCatalyst)
                self.updateScrollViewTouchRequirements()
                #endif
                self.updateRubberBandScrollBehavior()
                self.resetSmoothScrollOffset()
            }
        }
        observers.append(scrollingSettingsObserver)

        // Listen for input events to auto-scroll to bottom and cancel momentum
        let inputObserver = NotificationCenter.default.addObserver(
            forName: .ghosttyDidReceiveInput,
            object: terminalView,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                // Cancel any momentum scrolling on user input
                self.terminalView.cancelMomentumScrolling()
                self.scrollToBottom()
            }
        }
        observers.append(inputObserver)

        let selectionScrollIndicatorObserver = NotificationCenter.default.addObserver(
            forName: .ghosttySelectionScrollIndicatorActivity,
            object: terminalView,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.holdSelectionScrollIndicatorVisible(force: true)
            }
        }
        observers.append(selectionScrollIndicatorObserver)

        let scrollActivityObserver = NotificationCenter.default.addObserver(
            forName: TerminalScrollActivity.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !TerminalScrollActivity.isActive else { return }
                self.flushDeferredScrollbarUpdateIfNeeded()
            }
        }
        observers.append(scrollActivityObserver)
    }

    private func setupProgressBar() {
        updateProgressBar(report: terminalView.state.progressReport)
        armProgressReportObservation()
    }

    private func armProgressReportObservation() {
        let state = terminalView.state
        withObservationTracking {
            _ = state.progressReport
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateProgressBar(report: self.terminalView.state.progressReport)
                self.armProgressReportObservation()
            }
        }
    }

    private func setupCellSizeObserver() {
        applyObservedCellSize()
        armCellSizeObservation()
    }

    private func applyObservedCellSize() {
        let cellSize = terminalView.state.cellSize
        guard cellSize != lastObservedCellSize else { return }
        lastObservedCellSize = cellSize
        guard cellSize.height > 0 else { return }
        synchronizeToTerminalScrollbar()
    }

    private func armCellSizeObservation() {
        let state = terminalView.state
        withObservationTracking {
            _ = state.cellSize
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyObservedCellSize()
                self.armCellSizeObservation()
            }
        }
    }

    private func setupMouseCaptureObserver() {
        applyObservedMouseCaptureState()
        armMouseCaptureObservation()
    }

    private func applyObservedMouseCaptureState() {
        let isCaptured = terminalView.state.isMouseCaptured
        let fallbackScrolling = terminalView.state.usesHerdrFallbackScrolling
        if let last = lastObservedMouseCaptureState,
           last.isCaptured == isCaptured,
           last.fallbackScrolling == fallbackScrolling {
            return
        }
        lastObservedMouseCaptureState = (isCaptured, fallbackScrolling)
        let forwardsScroll = isCaptured || fallbackScrolling

        // In mouse capture mode (tmux, vim):
        // - Disable UIScrollView scrolling AND its pan gesture
        // - Disable canCancelContentTouches so touches reach TerminalView
        // - Remove UIContextMenuInteraction (its gesture cancels touches)
        // - TerminalView's gesture recognizer handles scroll wheel → mouse_scroll
        //
        // Without capture or server scrollback:
        // - iOS/iPadOS: UIScrollView handles scrolling with native momentum
        // - Mac Catalyst: UIScrollView handles native momentum while
        //   TerminalView stays pinned under its blank range model
        // - scrollViewDidScroll → scroll_to_row for Ghostty scrollback
        // Context menus depend only on actual pointer capture.
        // Prevent scroll view from cancelling touches delivered to terminal
        scrollView.canCancelContentTouches = !forwardsScroll

        #if targetEnvironment(macCatalyst)
        scrollView.panGestureRecognizer.isEnabled = !forwardsScroll
        #else
        scrollView.panGestureRecognizer.isEnabled = !forwardsScroll
        // Remove/add context menu interaction on iOS/iPadOS only
        // UIContextMenuInteraction's internal gesture recognizer cancels touches,
        // which breaks tmux divider dragging on iPad
        // On Mac Catalyst, we keep the interaction to intercept right-clicks
        // Note: UIEditMenuInteraction is now transient (created on demand), so no
        // management needed here.
        if isCaptured {
            if let interaction = terminalView.contextMenuInteraction {
                terminalView.removeInteraction(interaction)
            }
            terminalView.removeEditMenu()
        } else {
            // Re-add context menu interaction if not present
            let hasContextMenu = terminalView.interactions.contains(where: { $0 is UIContextMenuInteraction })
            if !hasContextMenu {
                let newInteraction = UIContextMenuInteraction(delegate: terminalView)
                terminalView.addInteraction(newInteraction)
                terminalView.contextMenuInteraction = newInteraction
            }
            updateScrollViewTouchRequirements()
        }
        #endif
        applyVerticalScrollState(isCaptured: isCaptured)
    }

    private func armMouseCaptureObservation() {
        let state = terminalView.state
        withObservationTracking {
            _ = state.isMouseCaptured
            _ = state.usesHerdrFallbackScrolling
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyObservedMouseCaptureState()
                self.armMouseCaptureObservation()
            }
        }
    }

    private func setupMultiplexerScrollActiveObserver() {
        applyObservedMultiplexerScrollActive()
        armMultiplexerScrollActiveObservation()
    }

    private func applyObservedMultiplexerScrollActive() {
        let active = terminalView.state.multiplexerScrollActive
        guard active != lastObservedMultiplexerScrollActive else { return }
        lastObservedMultiplexerScrollActive = active
        applyVerticalScrollState(
            isCaptured: terminalView.state.isMouseCaptured
        )
        if active {
            revealMultiplexerScrollIndicator(force: true)
        } else {
            lastMultiplexerScrollIndicatorRevealTime = 0
        }
    }

    private func armMultiplexerScrollActiveObservation() {
        let state = terminalView.state
        withObservationTracking {
            _ = state.multiplexerScrollActive
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyObservedMultiplexerScrollActive()
                self.armMultiplexerScrollActiveObservation()
            }
        }
    }

    /// Compute and apply the native scroll state from current mode.
    /// Normal mode mirrors Ghostty scrollback. Multiplexer tracking mode
    /// mirrors the multiplexer's scroll position while the multiplexer
    /// still renders the terminal.
    private func applyVerticalScrollState(isCaptured: Bool) {
        if fullScreenKeyboardHidden {
            if !fullScreenApp { endKeyboardSlide() }
        } else if !ownsKeyboardScroll { relinquishKeyboardScroll() }
        let multiplexerActive = terminalView.multiplexerScrollActive
        let forwardsScroll = isCaptured || terminalView.usesHerdrFallbackScrolling
        let nativeScrollActive = !forwardsScroll || multiplexerActive
        scrollView.showsVerticalScrollIndicator = nativeScrollActive
        terminalView.nativeScrollIndicatorActive = nativeScrollActive
        scrollView.isScrollEnabled = nativeScrollActive
        scrollView.panGestureRecognizer.isEnabled = !forwardsScroll
        updateRubberBandScrollBehavior()
        if forwardsScroll || multiplexerActive {
            resetSmoothScrollOffset()
        }
    }

    private var shouldUseRubberBandScrollback: Bool {
        return useRubberBandScrollback &&
            !useLineScrollback &&
            !terminalView.isMouseCaptured &&
            !terminalView.usesHerdrFallbackScrolling &&
            !terminalView.multiplexerScrollActive
    }

    private func updateRubberBandScrollBehavior() {
        let enabled = keyboardParked || shouldUseRubberBandScrollback
        scrollView.bounces = enabled
        scrollView.alwaysBounceVertical = enabled

        if !enabled {
            #if targetEnvironment(macCatalyst)
            terminalView.setRubberBandOffset(0)
            #endif
            #if !targetEnvironment(macCatalyst)
            updateTerminalBottomInsetSuppression(rubberBanding: false)
            #endif
            let clampedOffsetY = clampedScrollModelOffsetY(scrollView.contentOffset.y)
            if abs(clampedOffsetY - scrollView.contentOffset.y) > 0.5 {
                setContentOffsetFromTerminalSync(CGPoint(x: 0, y: clampedOffsetY))
            }
        }

        updateTerminalPositionForCurrentOffset()
    }

    private func setupDropInteraction() {
        // Add drop interaction at the scroll view level to catch drops on Mac Catalyst
        // UIScrollView can intercept drops before they reach nested views
        let dropInteraction = UIDropInteraction(delegate: self)
        addInteraction(dropInteraction)
    }

    private func setupMoshRoamBannerObserver() {
        // Listen for session changes on our terminal view, or on the gateway
        // a tmux -CC / herdr / herdr-core / Rex pane mirrors. The session is set asynchronously
        // after view creation.
        let sessionObserver = NotificationCenter.default.addObserver(
            forName: .ghosttySessionDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let source = notification.object as? Ghostty.TerminalView,
                      source === self.terminalView || source.uuid == self.projectedGatewayUUID else { return }
                self.updateMoshSessionObserver()
            }
        }
        observers.append(sessionObserver)

        offlineCancellable = NetworkReachabilityMonitor.shared.$isOffline
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isOffline in
                guard let self, self.isNetworkOffline != isOffline else { return }
                self.isNetworkOffline = isOffline
                self.presentCurrentBanner()
            }

        observers.append(NotificationCenter.default.addObserver(
            forName: .multiplexerLinkDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let gateway = notification.object as? UUID,
                      gateway == self.projectedGatewayUUID || gateway == self.terminalView.uuid else { return }
                self.presentCurrentBanner()
            }
        })

        #if !targetEnvironment(macCatalyst)
        // Listen for embedded Mosh/tssh session changes (from local shell)
        for name in [Notification.Name.ghosttyEmbeddedMoshSessionDidChange, .ghosttyEmbeddedTrzszSessionDidChange] {
            let embeddedObserver = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                // Delivered on .main, so the terminalView/session reads below are
                // already on the main actor.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let localSession = notification.object as? LocalShellSession,
                          localSession === self.roamBannerSourceView?.session else { return }
                    self.updateMoshSessionObserver()
                }
            }
            observers.append(embeddedObserver)
        }
        #endif

        // Suppress roam banner flash when returning from background
        // Use willEnterForeground (not didBecomeActive) to avoid triggering
        // on Control Center dismissal, alerts, or cold launch.
        let foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.startForegroundBannerGrace()
            }
        }
        observers.append(foregroundObserver)

        // Also check if session is already set (e.g., restored from persistence)
        updateMoshSessionObserver()
    }

    /// Starts a grace period that suppresses the roam banner UI after returning from background.
    /// The connection almost always recovers within a few seconds, so showing the banner
    /// immediately on foreground return is jarring. If the connection is genuinely broken,
    /// the banner will appear after the grace period expires.
    private func startForegroundBannerGrace() {
        // Only activate grace if we have an active roaming session
        guard roamBannerCancellable != nil else { return }

        foregroundBannerGraceTask?.cancel()
        foregroundBannerGraceActive = true

        // Seed buffer with the currently displayed state so it can be replayed
        // if the session doesn't re-emit during grace (e.g. Trzsz .connectionLost).
        suppressedBannerState = transportBannerState

        // We bypass updateRoamBanner(state: nil) here because its grace-period
        // nil branch would clear the suppressedBannerState we just seeded.
        transportBannerState = nil
        presentCurrentBanner()

        foregroundBannerGraceTask = Task { @MainActor [weak self] in
            // Just past TrzszSession's foreground hold, so a stale state is
            // corrected before it would be replayed.
            try? await Task.sleep(for: .seconds(1.75))
            guard let self, !Task.isCancelled else { return }
            self.foregroundBannerGraceActive = false
            let stateToReplay = self.suppressedBannerState
            self.suppressedBannerState = nil
            if let stateToReplay {
                self.updateRoamBanner(state: stateToReplay)
            }
        }
    }

    /// Gateway terminal that owns this tmux -CC, herdr, herdr-core or Rex pane's connection.
    private var projectedGatewayUUID: UUID? {
        terminalView.tmuxPaneBinding?.parentUUID
            ?? terminalView.herdrPaneBinding?.gatewayUUID
            ?? terminalView.herdrCorePaneBinding?.gatewayUUID
            ?? terminalView.rexPaneBinding?.gatewayUUID
    }

    /// The view whose session drives the roam banner. Projected panes have no
    /// connection of their own, so they mirror their gateway's banner.
    private var roamBannerSourceView: Ghostty.TerminalView? {
        if let binding = terminalView.tmuxPaneBinding {
            return TmuxWindowRegistry.gatewayView(ownerTerminalUUID: binding.parentUUID)
        }
        if let binding = terminalView.herdrPaneBinding {
            return HerdrController.controller(forGateway: binding.gatewayUUID)?.gateway
        }
        if let binding = terminalView.herdrCorePaneBinding {
            return HerdrCoreController.controller(forGateway: binding.gatewayUUID)?.gateway
        }
        if let binding = terminalView.rexPaneBinding {
            // Only a Rex server reached over a terminal's SSH or tssh has one.
            return RexController.controller(forGateway: binding.gatewayUUID)?.gatewayTerminal
        }
        return terminalView
    }

    /// Updates the roaming session observer when the terminal's session changes
    private func updateMoshSessionObserver() {
        // The auth-banner card tracks the session through the exact same
        // invalidation sites (initial setup, session adoption, embedded-mosh
        // change, reconnect), so re-resolve it here too.
        updateAuthBannerObserver()

        // Cancel existing observer
        roamBannerCancellable?.cancel()
        roamBannerCancellable = nil
        rebuildTransportAction = nil

        // Reset foreground grace state on session change
        foregroundBannerGraceTask?.cancel()
        foregroundBannerGraceTask = nil
        foregroundBannerGraceActive = false
        suppressedBannerState = nil

        let session = roamBannerSourceView?.session

        // Check for direct MoshSession
        if let moshSession = session as? MoshSession {
            observeMoshSession(moshSession)
            return
        }

        // Check for direct TrzszSession
        if let trzszSession = session as? TrzszSession {
            observeTrzszSession(trzszSession)
            return
        }

        #if !targetEnvironment(macCatalyst)
        // Check for embedded Mosh via LocalShellSession (iOS/visionOS only)
        if let localSession = session as? LocalShellSession,
           let embeddedMosh = localSession.embeddedMoshSession {
            observeMoshSession(embeddedMosh)
            return
        }

        // Check for embedded Trzsz via LocalShellSession (iOS/visionOS only)
        if let localSession = session as? LocalShellSession,
           let embeddedTrzsz = localSession.embeddedTrzszSession {
            observeTrzszSession(embeddedTrzsz)
            return
        }
        #endif

        // Not a roaming session - hide any existing banner
        updateRoamBanner(state: nil)
    }

    /// Re-resolves the auth-banner card subscription for the current session.
    /// Invoked from the same sites as the roam-banner observer so it tracks
    /// session adoption, reconnect replacement, and embedded-session changes.
    /// LocalShellSession conforms to SSHAuthBannerCardProviding directly
    /// (forwarding its embedded session's state), so one subscription per
    /// session object covers all embedded transitions.
    private func updateAuthBannerObserver() {
        authBannerObserveTask?.cancel()
        authBannerObserveTask = nil

        guard let provider = terminalView.session as? SSHAuthBannerCardProviding else {
            updateAuthBannerCard(state: nil)
            return
        }

        // The stream replays the current value first, so banners that arrived
        // before this pane observed the session still show.
        authBannerObserveTask = Task { [weak self] in
            for await state in provider.authBannerCardStates() {
                guard let self, !Task.isCancelled else { return }
                self.updateAuthBannerCard(state: state)
            }
        }
    }

    /// Observes a MoshSession's roamBannerState and updates the banner accordingly
    private func observeMoshSession(_ moshSession: MoshSession) {
        roamBannerCancellable = moshSession.$roamBannerState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.updateRoamBanner(state: state)
            }
    }

    /// Observes a TrzszSession's roamBannerState and updates the banner accordingly
    private func observeTrzszSession(_ trzszSession: TrzszSession) {
        roamBannerCancellable = trzszSession.$roamBannerState
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak trzszSession] trzszState in
                // Convert TrzszRoamBannerState to MoshRoamBannerState for UI reuse
                let moshState = trzszState.map { state in
                    MoshRoamBannerState(
                        message: state.message,
                        secondsSinceContact: state.secondsSinceContact,
                        holePunchInProgress: state.reconnecting,
                        isTimeoutBanner: !state.reconnecting,
                        isReplyTimeout: false
                    )
                }
                if moshState != nil, trzszSession?.canRebuildJumpConnection == true {
                    self?.rebuildTransportAction = { [weak trzszSession] in
                        trzszSession?.rebuildJumpConnection()
                    }
                } else {
                    self?.rebuildTransportAction = nil
                }
                self?.updateRoamBanner(state: moshState)
            }
    }

    /// Called when the terminal view's session is set/changed
    /// This should be called from TerminalView when the session property changes
    func sessionDidChange() {
        updateMoshSessionObserver()
    }

    // MARK: - Mosh Roam Banner Handling

    private func updateRoamBanner(state: MoshRoamBannerState?) {
        // During post-foreground grace period, suppress non-nil states (show-banner)
        // but allow nil states (hide-banner) through so recovery hides the banner.
        if foregroundBannerGraceActive {
            if state != nil {
                suppressedBannerState = state
                return
            } else {
                // Recovery happened during grace — clear buffer so stale state isn't replayed
                suppressedBannerState = nil
            }
        }

        transportBannerState = state
        presentCurrentBanner()
    }

    /// The control connection of the multiplexer this pane is projected from.
    private var multiplexerLink: MultiplexerLinkMonitor? {
        if let binding = terminalView.tmuxPaneBinding {
            return TmuxWindowRegistry.gatewayView(ownerTerminalUUID: binding.parentUUID)?.tmuxController?.link
        }
        if let binding = terminalView.herdrPaneBinding {
            return HerdrController.controller(forGateway: binding.gatewayUUID)?.link
        }
        if let binding = terminalView.herdrCorePaneBinding {
            return HerdrCoreController.controller(forGateway: binding.gatewayUUID)?.link
        }
        if let binding = terminalView.rexPaneBinding {
            return RexController.controller(forGateway: binding.gatewayUUID)?.link
        }
        // Once it gives up, the gateway tab has its own reconnect overlay.
        if let link = terminalView.tmuxController?.link, link.shown != .failed { return link }
        return nil
    }

    private var bannerAction: MoshRoamBannerView.Action? {
        if transportBannerState != nil {
            return rebuildTransportAction.map { .rebuildJumpConnection($0) }
        }
        guard multiplexerLink?.shown == .failed else { return nil }
        if terminalView.isRexPane, let controller = RexController.controller(for: terminalView) {
            return .reconnect { [weak controller] in controller?.retryNow() }
        }
        guard let binding = terminalView.tmuxPaneBinding else { return nil }
        return .reconnect {
            TmuxWindowRegistry.gatewayView(ownerTerminalUUID: binding.parentUUID)?.manualReconnect()
        }
    }

    /// Whether what this pane shows comes from another machine.
    private var dependsOnNetwork: Bool {
        if let binding = terminalView.rexPaneBinding,
           let controller = RexController.controller(forGateway: binding.gatewayUUID),
           controller.gatewayTerminal == nil {
            return !controller.endpoint.isLocal
        }
        guard let source = roamBannerSourceView else { return false }
        // A local shell depends on it only while something remote runs in it.
        if let shell = source.session as? EmbeddedConnectionConfigProviding {
            return shell.activeEmbeddedConnectionConfig != nil
        }
        // The configuration, not the session: a remote tab keeps needing the
        // network after its session is cleared.
        if case .local = source.connectionConfig { return false }
        return true
    }

    private func presentCurrentBanner() {
        let showsOffline = isNetworkOffline && dependsOnNetwork
        let state = showsOffline ? .offline : transportBannerState ?? multiplexerLink?.banner

        if state != nil && roamBannerHostView == nil {
            // Create banner host view
            let hostView = MoshRoamBannerHostView()
            hostView.translatesAutoresizingMaskIntoConstraints = false

            // Find parent view controller for hosting controller lifecycle
            if let parentVC = findViewController() {
                hostView.setParentViewController(parentVC)
            }

            addSubview(hostView)

            // Position at top center with padding, constrained to stay within bounds
            NSLayoutConstraint.activate([
                hostView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                hostView.centerXAnchor.constraint(equalTo: centerXAnchor),
                hostView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
                hostView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
                hostView.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
            ])

            roamBannerHostView = hostView
        }

        roamBannerHostView?.update(state: state)
        let action = showsOffline ? nil : bannerAction
        if action != nil || roamBannerHostView?.action != nil {
            roamBannerHostView?.action = action
        }
        refreshAuthBannerCardTopConstraint()

        // Remove host view when state is nil (after animation completes)
        if state == nil {
            // Give animation time to complete before removing
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard self?.roamBannerHostView?.currentState == nil else { return }
                self?.roamBannerHostView?.removeFromSuperview()
                self?.roamBannerHostView = nil
                self?.refreshAuthBannerCardTopConstraint()
            }
        }
    }

    /// Finds the parent view controller for this view
    private func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let nextResponder = responder?.next {
            if let viewController = nextResponder as? UIViewController {
                return viewController
            }
            responder = nextResponder
        }
        return nil
    }

    // MARK: - Upload Banner Handling

    private func setupUploadBannerObserver() {
        let observer = NotificationCenter.default.addObserver(
            forName: .ghosttyAttachmentUploadStateChanged,
            object: terminalView,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            // Delivered on .main; the hop below just re-enters MainActor.
            nonisolated(unsafe) let notification = notification
            Task { @MainActor in
                let state = notification.userInfo?["state"] as? AttachmentUploadState
                let bannerState = state.flatMap { AttachmentUploadBannerState.from($0) }
                self.updateUploadBanner(state: bannerState)
            }
        }
        observers.append(observer)
    }

    private func updateUploadBanner(state: AttachmentUploadBannerState?) {
        if state != nil && uploadBannerHostView == nil {
            let hostView = AttachmentUploadBannerHostView()
            hostView.translatesAutoresizingMaskIntoConstraints = false

            if let parentVC = findViewController() {
                hostView.setParentViewController(parentVC)
            }

            hostView.onCancel = { [weak self] in
                self?.terminalView.cancelAttachmentUpload()
            }

            addSubview(hostView)

            // Position below roam banner if present, otherwise at top
            let topAnchor: NSLayoutYAxisAnchor
            let topConstant: CGFloat
            if let roamBanner = roamBannerHostView, roamBanner.currentState != nil {
                topAnchor = roamBanner.bottomAnchor
                topConstant = 4
            } else {
                topAnchor = self.topAnchor
                topConstant = 8
            }

            NSLayoutConstraint.activate([
                hostView.topAnchor.constraint(equalTo: topAnchor, constant: topConstant),
                hostView.centerXAnchor.constraint(equalTo: centerXAnchor),
                hostView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
                hostView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
                hostView.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
            ])

            uploadBannerHostView = hostView
        }

        uploadBannerHostView?.update(state: state)
        refreshAuthBannerCardTopConstraint()

        if state == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard self?.uploadBannerHostView?.currentState == nil else { return }
                self?.uploadBannerHostView?.removeFromSuperview()
                self?.uploadBannerHostView = nil
                self?.refreshAuthBannerCardTopConstraint()
            }
        }
    }

    // MARK: - Image Previews

    /// Shows or removes the pane's newest image. A hidden pane keeps it for
    /// when it is next on screen.
    func updateImageStack() {
        guard let previews = terminalView.imagePreviews, let announced = previews.announced,
              let entry = previews.entry(announced.id) else {
            imageStackHostView?.dismiss()
            return
        }
        guard window != nil, terminalView.isTabVisible, bounds.width >= 200, bounds.height >= 160 else { return }
        // A pointer holding it open was over a view that may be gone.
        let longest = Date.now.addingTimeInterval(PaneImageStackHostView.lifetime)
        let end = min(previews.announcementEnd ?? longest, longest)
        guard end > .now else {
            previews.dismissAnnouncement()
            imageStackHostView?.dismiss()
            return
        }
        previews.announcementEnd = end
        let side: CGFloat = bounds.width < 500 ? 56 : 72
        presentInImageStack(
            .image(announced.thumbnail, id: announced.id, name: entry.name, count: previews.entries.count), side: side, until: end)
    }

    func showImageNote(_ text: String) {
        presentInImageStack(.note(text), side: 0, until: .now.addingTimeInterval(PaneImageStackHostView.noteLifetime))
    }

    private func presentInImageStack(_ content: PaneImageStackView.Content, side: CGFloat, until end: Date) {
        let hostView = imageStackHostView ?? makeImageStackHostView()
        placeImageStack()
        hostView.present(content, side: side, until: end)
    }

    private func makeImageStackHostView() -> PaneImageStackHostView {
        let hostView = PaneImageStackHostView()
        hostView.translatesAutoresizingMaskIntoConstraints = false
        hostView.onOpen = { [weak self] in
            guard let self, let previews = self.terminalView.imagePreviews, let id = previews.announced?.id else { return }
            PaneImageGallery.present(previews, at: id, for: self.terminalView)
        }
        hostView.onExpired = { [weak self] in
            self?.terminalView.imagePreviews?.dismissAnnouncement()
            self?.imageStackHostView?.dismiss()
        }
        hostView.onExtended = { [weak self] in self?.terminalView.imagePreviews?.announcementEnd = $0 }
        addSubview(hostView)
        let top = hostView.topAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([
            top,
            // Clear of the scrollbar.
            hostView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            hostView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4),
        ])
        imageStackTopConstraint = top
        imageStackHostView = hostView
        return hostView
    }

    /// Below the search bar, or a banner that reaches the corner.
    func placeImageStack() {
        let hasBanner = roamBannerHostView?.currentState != nil || uploadBannerHostView?.currentState != nil
        let top: CGFloat = terminalView.searchState != nil ? 64 : hasBanner && bounds.width < 600 ? 44 : 2
        guard let constraint = imageStackTopConstraint, constraint.constant != top else { return }
        constraint.constant = top
    }

    // MARK: - SSH Auth Banner Card Handling

    /// Re-homes every banner's hosting controller under a new parent view
    /// controller. Must run before the pane is inserted into another window:
    /// UIKit throws if a child's parent is still in the old one.
    func refreshBannerParentViewControllers(_ viewController: UIViewController?) {
        roamBannerHostView?.setParentViewController(viewController)
        uploadBannerHostView?.setParentViewController(viewController)
        authBannerCardHostView?.setParentViewController(viewController)
    }

    private func updateAuthBannerCard(state: SSHAuthBannerCardState?) {
        if state != nil && authBannerCardHostView == nil {
            let hostView = SSHAuthBannerCardHostView()
            hostView.translatesAutoresizingMaskIntoConstraints = false

            // Resolved lazily: the pane's session is replaced on adoption and
            // on reconnect, so capturing the provider here would go stale.
            hostView.onDismissRequested = { [weak self] in
                (self?.terminalView.session as? SSHAuthBannerCardProviding)?
                    .dismissAuthBannerCard()
            }

            if let parentVC = findViewController() {
                hostView.setParentViewController(parentVC)
            }

            addSubview(hostView)

            NSLayoutConstraint.activate([
                hostView.centerXAnchor.constraint(equalTo: centerXAnchor),
                hostView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
                hostView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
                // A hostile 64 KiB banner scrolls inside the card instead of
                // covering the pane (and the auth prompts under it).
                hostView.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, multiplier: 0.6)
            ])

            authBannerCardHostView = hostView
        }

        refreshAuthBannerCardTopConstraint()
        authBannerCardHostView?.update(state: state)

        if state == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard self?.authBannerCardHostView?.currentState == nil else { return }
                self?.authBannerCardHostView?.removeFromSuperview()
                self?.authBannerCardHostView = nil
            }
        }
    }

    /// Re-anchors the auth card in the banner stacking chain: below the upload
    /// banner, else below the roam banner, else at the top. Called whenever
    /// the card or either banner above it changes, so the card never keeps a
    /// constraint to a banner that has since disappeared (which would leave
    /// its vertical position ambiguous) or overlaps one that appeared later.
    private func refreshAuthBannerCardTopConstraint() {
        placeImageStack()
        guard let hostView = authBannerCardHostView, hostView.superview === self else { return }

        let topAnchor: NSLayoutYAxisAnchor
        let topConstant: CGFloat
        if let uploadBanner = uploadBannerHostView, uploadBanner.superview === self,
           uploadBanner.currentState != nil {
            topAnchor = uploadBanner.bottomAnchor
            topConstant = 4
        } else if let roamBanner = roamBannerHostView, roamBanner.superview === self,
                  roamBanner.currentState != nil {
            topAnchor = roamBanner.bottomAnchor
            topConstant = 4
        } else {
            topAnchor = self.topAnchor
            topConstant = 8
        }

        authBannerCardTopConstraint?.isActive = false
        let constraint = hostView.topAnchor.constraint(equalTo: topAnchor, constant: topConstant)
        constraint.isActive = true
        authBannerCardTopConstraint = constraint
    }

    // MARK: - Progress Bar Handling

    func setProgressBarPresentationSuppressed(_ suppressed: Bool) {
        guard isProgressBarPresentationSuppressed != suppressed else { return }
        isProgressBarPresentationSuppressed = suppressed
        if suppressed {
            removeProgressBarView()
        } else {
            updateProgressBar(report: terminalView.progressReport)
        }
    }

    private func updateProgressBar(report: Ghostty.Action.ProgressReport?) {
        guard !isProgressBarPresentationSuppressed else {
            removeProgressBarView()
            return
        }

        // Remove existing progress bar if report is nil or state is .remove
        if report == nil || report?.state == .remove {
            removeProgressBarView()
            return
        }

        // Create progress bar view if it doesn't exist
        if progressBarView == nil {
            let barView = ProgressBarView()
            barView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(barView)

            NSLayoutConstraint.activate([
                progressBarPosition == .bottom
                    ? barView.bottomAnchor.constraint(equalTo: bottomAnchor)
                    : barView.topAnchor.constraint(equalTo: topAnchor),
                barView.leadingAnchor.constraint(equalTo: leadingAnchor),
                barView.trailingAnchor.constraint(equalTo: trailingAnchor),
                barView.heightAnchor.constraint(equalToConstant: 2)
            ])

            progressBarView = barView
        }

        // Update progress bar with new state
        if let report = report {
            progressBarView?.update(with: report)
        }
    }

    private func removeProgressBarView() {
        progressBarView?.stopAnimation()
        progressBarView?.removeFromSuperview()
        progressBarView = nil
    }

    // MARK: - Scrollbar Update Handling

    private enum SampledScrollbar {
        case unsampled
        case sampled(Ghostty.Action.Scrollbar?)
    }

    /// Handle scrollbar state updates from Ghostty core
    private func handleScrollbarUpdate(revealsIndicator: Bool) {
        clearStaleLiveScrollStateIfNeeded()

        #if !targetEnvironment(macCatalyst)
        if pendingStatusBarScrollIndicatorReveal {
            // Status-bar "scroll to top" tap: apply the sync, then flash the
            // native indicator so the jump is visible (unlike silent output
            // syncs, which suppress it below).
            pendingStatusBarScrollIndicatorReveal = false
            applyScrollbarUpdate()
            forceNativeVerticalScrollIndicatorVisible()
            return
        }
        #endif

        var preSampled: SampledScrollbar = .unsampled
        switch currentScrollbarDeferralCandidate(revealsIndicator: revealsIndicator) {
        case .none:
            break
        case .deferImmediately:
            hasDeferredScrollbarUpdate = true
            return
        case .deferIfIncomingHasScrollback:
            let sample = terminalView.scrollbar
            if let sample, sample.total > sample.len {
                // Keep native indicator visibility independent from deferring
                // document-height Auto Layout passes during an active drag.
                if revealsIndicator, terminalView.nativeScrollIndicatorActive {
                    enableNativeScrollIndicator()
                }
                hasDeferredScrollbarUpdate = true
                return
            }
            preSampled = .sampled(sample)
        }

        let applyUpdate = {
            self.applyScrollbarUpdate(sampledScrollbar: preSampled)
        }

        // Terminal output can change contentSize/contentOffset while the user
        // is not scrolling. UIKit may reveal a previously dragged indicator
        // for those changes, so hide the native indicator just for the sync.
        if isLiveScrolling || terminalView.multiplexerScrollActive || terminalView.isActivelySelecting {
            applyUpdate()
            holdSelectionScrollIndicatorVisible(force: false)
        } else if revealsIndicator, terminalView.nativeScrollIndicatorActive {
            // A keyboard or action scroll: show it, as the terminal's own
            // indicator would without a native one. A silent sync may have
            // it hidden pending restore; restore it now.
            enableNativeScrollIndicator()
            nativeScrollIndicatorRevealHoldUntil = Date().timeIntervalSinceReferenceDate + 1.5
            applyUpdate()
            forceNativeVerticalScrollIndicatorVisible()
        } else {
            performWithoutNativeScrollIndicatorFlash(applyUpdate)
        }
    }

    private func currentScrollbarDeferralCandidate(
        revealsIndicator: Bool = false
    ) -> TerminalScrollbarAvailabilityPolicy.ScrollbarDeferralCandidate {
        let hasExistingScrollbackDocument = (lastObservedScrollbar.map { $0.total > $0.len } ?? false)
            && scrollView.contentSize.height > scrollView.bounds.height + 0.5
        return TerminalScrollbarAvailabilityPolicy.scrollbarDeferralCandidate(
            isThisPaneUserInteracting: isScrollViewUserInteracting,
            isThisPaneDraggingOrDecelerating: scrollView.isDragging || scrollView.isDecelerating,
            isAnyTerminalScrolling: TerminalScrollActivity.isActive,
            isLiveScrollingThisPane: isLiveScrolling,
            multiplexerScrollActive: terminalView.multiplexerScrollActive,
            isActivelySelecting: terminalView.isActivelySelecting,
            hasExistingScrollbackDocument: hasExistingScrollbackDocument,
            distanceToMaxOffsetY: scrollableOffsetRangeY().upperBound - scrollView.contentOffset.y,
            viewportHeight: scrollView.bounds.height,
            revealsIndicator: revealsIndicator
        )
    }

    private func flushDeferredScrollbarUpdateIfNeeded() {
        guard hasDeferredScrollbarUpdate else { return }
        guard currentScrollbarDeferralCandidate() == .none else { return }
        hasDeferredScrollbarUpdate = false
        if isLiveScrolling || isScrollViewUserInteracting {
            applyScrollbarUpdate()
        } else {
            synchronizeToTerminalScrollbar()
        }
    }

    private func applyScrollbarUpdate(sampledScrollbar: SampledScrollbar = .unsampled) {
        hasDeferredScrollbarUpdate = false
        terminalScrollbarUpdateGeneration &+= 1
        let updateGeneration = terminalScrollbarUpdateGeneration
        isApplyingTerminalScrollbarUpdate = true
        defer {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.terminalScrollbarUpdateGeneration == updateGeneration else { return }
                self.isApplyingTerminalScrollbarUpdate = false
            }
        }

        if fullScreenKeyboardHidden && !fullScreenApp { endKeyboardSlide() }
        // A scrollbar callback can arrive before the ownership observer.
        if (keyboardParked || siblingReveal > 0) && !ownsKeyboardScroll {
            relinquishKeyboardScroll()
        }
        let resolvedScrollbar: Ghostty.Action.Scrollbar?
        switch sampledScrollbar {
        case .unsampled:
            resolvedScrollbar = terminalView.scrollbar
        case .sampled(let sample):
            resolvedScrollbar = sample
        }

        guard let scrollbar = resolvedScrollbar else {
            // Preserve geometry only when there is no tmux surface to query.
            // An existing surface's query returns false for empty history;
            // that must clear any previously observed scrollback geometry.
            if TerminalScrollbarAvailabilityPolicy.preservesExistingDocument(
                isTmuxPane: terminalView.isTmuxPane,
                hasSurface: terminalView.surface != nil,
                hasValidSample: lastObservedScrollbar != nil
            ) {
                return
            }
            // Reset case (e.g., tmux tracking just ended with no native
            // scrollback to restore, or fresh terminal). Shrink the
            // document view back to the visible viewport so we don't
            // leave tmux's history-sized geometry stuck in UIScrollView.
            discardParkedSelection()
            parkedResize = .init()
            lastObservedScrollbar = nil
            resetDocumentToViewport()
            return
        }

        if parkedSelection != nil { _ = refreshParkedSelection() }
        let explicitNavigation = scrollNavigation.observe(offset: scrollbar.offset, now: ProcessInfo.processInfo.systemUptime)
        if explicitNavigation { cancelFontPinchAnchor() }
        let wasAtEdge = isAtCurrentScrollRangeBottom()
        let resizingAtEdge = parkedResize.consume(length: scrollbar.len, explicitNavigation: explicitNavigation)
        let gridResized = resizingAtEdge || lastObservedScrollbar?.len != scrollbar.len
        let followingParkedBottom = keyboardParked && TerminalScrollbarAvailabilityPolicy.followsParkedOutput(
            previousTotal: lastObservedScrollbar?.total, total: scrollbar.total,
            viewportChanged: gridResized, resizingAtEdge: resizingAtEdge,
            wasAtEdge: wasAtEdge,
            explicitNavigation: explicitNavigation, pinchAnchor: pinchAnchor
        )
        let wasAtLiveBottom = lastObservedScrollbar.map(isVisuallyAtLiveBottom) ?? isAtCurrentScrollRangeBottom()

        // Update document view height based on total scrollback
        updateDocumentHeight(scrollbar: scrollbar)

        if siblingReveal > 0 {
            lastObservedScrollbar = scrollbar
            followParkedBottom(scrollbar, distance: siblingReveal)
            return
        }
        if keyboardParked, !isLiveScrolling, !isScrollViewUserInteracting, !terminalView.isActivelySelecting,
           followingParkedBottom || scrollbar.offset + scrollbar.len >= scrollbar.total {
            lastObservedScrollbar = scrollbar
            followParkedBottom(scrollbar)
            return
        }
        if terminalView.multiplexerScrollActive {
            revealMultiplexerScrollIndicator(force: false)
        }

        // Never reposition the scroll view while the user's gesture is in ANY
        // phase — repositioning fights the gesture every time:
        //  - dragging: yanks contentOffset back to the bottom edge, cancelling the
        //    pan and its rubber-band overscroll (the bottom "wall").
        //  - decelerating: a sync on the first momentum frame of an upward flick
        //    from the bottom kills the deceleration, leaving the drag with no coast.
        //  - tracking (finger down, not yet moved): a tap to catch the bottom
        //    rubber-band spring is snapped straight out to the edge instead of
        //    freezing (the iOS catch-the-spring gesture).
        // We gate on the scroll view's own touch/momentum state rather than
        // isLiveScrolling, because a tap that interrupts the bounce can leave
        // isLiveScrolling already false — so the `!isLiveScrolling` branch would
        // otherwise fire the sync mid-gesture. Sync (follow live bottom /
        // programmatic output) only once the finger is up and motion has settled.
        if !returningFromScrollback, !isScrollViewUserInteracting, !isLiveScrolling || wasAtLiveBottom {
            synchronizeScrollPosition(scrollbar: scrollbar, explicitNavigation: explicitNavigation)
        }

        lastObservedScrollbar = scrollbar
    }

    private var isScrollViewUserInteracting: Bool {
        isProxyScrolling || scrollView.isDragging || scrollView.isTracking || scrollView.isDecelerating
    }

    var isUserActivelyScrolling: Bool {
        scrollView.isTracking || scrollView.isDragging
    }

    private var hasRecentDirectScrollInput: Bool {
        Date().timeIntervalSinceReferenceDate - lastDirectScrollInputTime <= Self.directScrollInputWindow
    }

    private func noteDirectScrollInput() {
        lastDirectScrollInputTime = Date().timeIntervalSinceReferenceDate
    }

    /// Synchronizes document height and (when not fighting an active gesture)
    /// scroll offset to `terminalView.scrollbar` without flashing the native
    /// indicator.
    func synchronizeToTerminalScrollbar() {
        performWithoutNativeScrollIndicatorFlash {
            applyScrollbarUpdate()
        }
    }

    private func isVisuallyAtLiveBottom(scrollbar: Ghostty.Action.Scrollbar) -> Bool {
        isVisuallyAtLiveBottom(scrollbar: scrollbar, scaleOverride: nil)
    }

    private func isVisuallyAtLiveBottom(
        scrollbar: Ghostty.Action.Scrollbar,
        scaleOverride: CGFloat?
    ) -> Bool {
        let cellHeight = terminalView.cellSize.height
        guard cellHeight > 0 else { return false }

        let bottomOffset = scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0
        let bottomModelOffsetY = CGFloat(bottomOffset) * cellHeight
        let currentModelOffsetY = scrollModelOffsetY(
            forContentOffsetY: scrollView.contentOffset.y,
            scaleOverride: scaleOverride
        )

        // Keep a small tolerance for subpixel rounding and Catalyst's
        // model/physical scale conversion, but don't mask real scrollback.
        return currentModelOffsetY >= bottomModelOffsetY - max(1, cellHeight * 0.25)
    }

    private func isAtCurrentScrollRangeBottom() -> Bool {
        let range = scrollableOffsetRangeY()
        let currentOffsetY = min(max(scrollView.contentOffset.y, range.lowerBound), range.upperBound)
        return currentOffsetY >= range.upperBound - 1
    }

    private func clearStaleLiveScrollStateIfNeeded() {
        guard isLiveScrolling, !isScrollViewUserInteracting else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastLiveScrollEventTime > Self.staleLiveScrollGraceInterval else { return }
        // A layout pass can interrupt setContentOffset without UIKit sending
        // its animation-end callback. Reuse the scroll idle check to finish.
        if returningFromScrollback {
            finishKeyboardReturn()
            return
        }
        isLiveScrolling = false
        isTouchScrolling = false
        wasRubberBandingDuringScroll = false
        #if !targetEnvironment(macCatalyst)
        updateTerminalBottomInsetSuppression(rubberBanding: false)
        isTouchScrollbarDrag = false
        #endif
        settleKeyboardReveal()
        flushDeferredScrollbarUpdateIfNeeded()
    }

    /// Ensures non-drag scroll streams (such as discrete mouse wheel ticks on
    /// iPadOS or Catalyst wheel/trackpad scrolling) clear `isLiveScrolling` once
    /// input goes idle, even when no further scroll or output callbacks arrive.
    private func scheduleIdleLiveScrollReset() {
        staleLiveScrollResetWorkItem?.cancel()
        let delay = Self.staleLiveScrollGraceInterval + 0.02
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.staleLiveScrollResetWorkItem = nil
            guard self.isLiveScrolling else { return }
            if self.isScrollViewUserInteracting {
                self.scheduleIdleLiveScrollReset()
                return
            }
            self.clearStaleLiveScrollStateIfNeeded()
            if self.isLiveScrolling {
                self.scheduleIdleLiveScrollReset()
            }
        }
        staleLiveScrollResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    // A user gesture can start before a silent output sync restores the indicator.
    private func enableNativeScrollIndicator() {
        restoreNativeScrollIndicatorWorkItem?.cancel()
        restoreNativeScrollIndicatorWorkItem = nil
        if !scrollView.showsVerticalScrollIndicator {
            scrollView.showsVerticalScrollIndicator = true
        }
    }

    private func performWithoutNativeScrollIndicatorFlash(_ updates: () -> Void) {
        let wasShowingIndicator = scrollView.showsVerticalScrollIndicator
        guard wasShowingIndicator, !proxyHoldsIndicator,
              Date().timeIntervalSinceReferenceDate >= nativeScrollIndicatorRevealHoldUntil else {
            updates()
            return
        }

        restoreNativeScrollIndicatorWorkItem?.cancel()
        scrollView.showsVerticalScrollIndicator = false
        updates()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let nativeScrollActive = !(self.terminalView.isMouseCaptured || self.terminalView.usesHerdrFallbackScrolling)
                || self.terminalView.multiplexerScrollActive
            self.scrollView.showsVerticalScrollIndicator = nativeScrollActive
            self.restoreNativeScrollIndicatorWorkItem = nil
        }
        restoreNativeScrollIndicatorWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    private func setContentOffsetFromTerminalSync(_ offset: CGPoint) {
        terminalScrollSyncGeneration &+= 1
        let generation = terminalScrollSyncGeneration
        isApplyingTerminalScrollSync = true
        scrollView.setContentOffset(offset, animated: false)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.terminalScrollSyncGeneration == generation else { return }
            self.isApplyingTerminalScrollSync = false
        }
    }

    /// Collapse the scroll document to viewport size and reset offset.
    /// Called when there's no scrollbar state to mirror — e.g. after
    /// tmux tracking ends without a native snapshot to restore.
    private func resetDocumentToViewport() {
        let frameHeight = max(0, scrollView.bounds.height)
        documentHeightConstraint?.constant = frameHeight
        if frameHeight > 0 {
            scrollView.setNeedsLayout()
            scrollView.layoutIfNeeded()
        }
        if scrollView.contentOffset != .zero {
            setContentOffsetFromTerminalSync(.zero)
        }
        updateTerminalPositionForCurrentOffset()
        lastSentRow = 0
        resetSmoothScrollOffset()
    }

    /// Update document view height to match scrollback size
    private func updateDocumentHeight(scrollbar: Ghostty.Action.Scrollbar) {
        let cellHeight = terminalView.cellSize.height
        guard cellHeight > 0 else {
            return
        }

        // Calculate document height from the scrollable terminal range. The
        // model range is in framebuffer pixels (cellHeight is pixels); we use a
        // shorter physical (points) range and map it back to the full terminal
        // scrollback range, so the finger tracks 1:1 on every display scale and
        // native bounce physics stay untouched.
        let documentHeight = TerminalScrollbarAvailabilityPolicy.documentHeight(
            viewportHeight: scrollView.bounds.height,
            cellHeight: cellHeight,
            scale: scrollCoordinateScale,
            scrollbar: (total: scrollbar.total, len: scrollbar.len)
        )

        // Update the stored height constraint
        guard let heightConstraint = documentHeightConstraint else {
            Ghostty.logger.error("TerminalScrollView: Height constraint not found!")
            return
        }

        // Steady-state scrolling reports the same total/len every frame; a
        // forced layout pass for an unchanged height is pure cost.
        guard heightConstraint.constant != documentHeight else { return }
        heightConstraint.constant = documentHeight

        // Force layout update
        scrollView.setNeedsLayout()
        scrollView.layoutIfNeeded()
    }

    /// Keeps `documentHeightConstraint` aligned with `scrollView.bounds.height`
    /// and `scrollCoordinateScale` across initial layout, keyboard transitions,
    /// split resizes, and display-scale changes even when `(total, offset, len)`
    /// does not re-emit (e.g. foreign-owned Herdr tabs or zero-scrollback panes).
    private func syncDocumentGeometryForLayout(
        priorOffset: CGPoint,
        hadPriorLayout: Bool,
        wasAtBottomBeforeLayout: Bool
    ) {
        let boundsHeight = scrollView.bounds.height
        let scale = scrollCoordinateScale
        let previousScale = lastSyncedScrollScale
        guard boundsHeight != lastSyncedScrollBoundsHeight || scale != previousScale else {
            return
        }
        let scaleChanged = hadPriorLayout && previousScale > 0 && scale != previousScale
        lastSyncedScrollBoundsHeight = boundsHeight
        lastSyncedScrollScale = scale

        guard boundsHeight > 0 else {
            documentHeightConstraint?.constant = 0
            return
        }

        terminalScrollbarUpdateGeneration &+= 1
        let updateGeneration = terminalScrollbarUpdateGeneration
        isApplyingTerminalScrollbarUpdate = true
        defer {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.terminalScrollbarUpdateGeneration == updateGeneration else { return }
                self.isApplyingTerminalScrollbarUpdate = false
            }
        }

        let cellHeight = terminalView.cellSize.height
        let effectiveScrollbar = TerminalScrollbarAvailabilityPolicy.resolveLayoutScrollbar(
            liveSample: terminalView.scrollbar,
            cachedSample: &lastObservedScrollbar,
            isTmuxPane: terminalView.isTmuxPane,
            hasSurface: terminalView.surface != nil
        )
        guard let scrollbar = effectiveScrollbar, cellHeight > 0 else {
            if TerminalScrollbarAvailabilityPolicy.preservesExistingDocument(
                isTmuxPane: terminalView.isTmuxPane,
                hasSurface: terminalView.surface != nil,
                hasValidSample: lastObservedScrollbar != nil
            ) {
                updateTerminalPositionForCurrentOffset()
                return
            }
            if documentHeightConstraint?.constant != boundsHeight {
                documentHeightConstraint?.constant = boundsHeight
                scrollView.setNeedsLayout()
                scrollView.layoutIfNeeded()
            }
            if !isScrollViewUserInteracting {
                if scrollView.contentOffset != .zero {
                    setContentOffsetFromTerminalSync(.zero)
                }
                if effectiveScrollbar == nil {
                    lastSentRow = 0
                    resetSmoothScrollOffset()
                }
            }
            updateTerminalPositionForCurrentOffset()
            return
        }

        updateDocumentHeight(scrollbar: scrollbar)
        lastObservedScrollbar = scrollbar

        guard !isScrollViewUserInteracting else {
            updateTerminalPositionForCurrentOffset()
            return
        }

        if !hadPriorLayout || wasAtBottomBeforeLayout {
            synchronizeScrollPosition(scrollbar: scrollbar)
        } else if scaleChanged {
            let isAtLiveBottom = scrollbar.offset + scrollbar.len >= scrollbar.total
            let shouldPreserveSmooth =
                userParkedInSmoothScrollback &&
                !useLineScrollback &&
                !terminalView.multiplexerScrollActive &&
                !isAtLiveBottom
            let activeRow = isLiveScrolling
                ? UInt64(max(0, lastSentRow))
                : scrollbar.offset
            let modelOffsetY = TerminalScrollbarAvailabilityPolicy.scaleAdjustedParkedModelOffsetY(
                scrollbar: (total: scrollbar.total, offset: activeRow, len: scrollbar.len),
                cellHeight: cellHeight,
                preservedSmoothOffset: shouldPreserveSmooth ? lastSentSmoothScrollOffset : 0
            )
            let restoredY = contentOffsetY(forScrollModelOffsetY: modelOffsetY)
            if abs(scrollView.contentOffset.y - restoredY) > 0.5 {
                setContentOffsetFromTerminalSync(CGPoint(x: priorOffset.x, y: restoredY))
            }
            updateTerminalPositionForCurrentOffset()
            let bottomRow = scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0
            lastSentRow = Int(min(activeRow, bottomRow))
            if !shouldPreserveSmooth || lastSentRow >= Int(bottomRow) {
                resetSmoothScrollOffset()
            }
        } else {
            let restoredY = clampedScrollModelOffsetY(priorOffset.y)
            if abs(scrollView.contentOffset.y - restoredY) > 0.5 {
                setContentOffsetFromTerminalSync(CGPoint(x: priorOffset.x, y: restoredY))
            }
            updateTerminalPositionForCurrentOffset()
        }
    }

    /// Synchronize scrollbar position to match Ghostty's scrollback state
    private func synchronizeScrollPosition(scrollbar: Ghostty.Action.Scrollbar, explicitNavigation: Bool = false) {
        let cellHeight = terminalView.cellSize.height
        guard cellHeight > 0 else { return }

        let isAtLiveBottom = scrollbar.offset + scrollbar.len >= scrollbar.total
        let shouldPreserveSmoothScrollback =
            userParkedInSmoothScrollback &&
            !useLineScrollback &&
            !terminalView.multiplexerScrollActive &&
            !isAtLiveBottom

        let preservedSmoothOffset: CGFloat
        if shouldPreserveSmoothScrollback, !(explicitNavigation && scrollbar.offset == 0) {
            let maxOffset = max(0, cellHeight - CGFloat.ulpOfOne)
            preservedSmoothOffset = min(max(lastSentSmoothScrollOffset, 0), maxOffset)
        } else {
            preservedSmoothOffset = 0
        }

        // Calculate scroll offset from scrollbar offset
        // UIKit uses top-left origin, same as terminal coordinate system
        let modelOffsetY = CGFloat(scrollbar.offset) * cellHeight + preservedSmoothOffset
        // Page Down can pass the parked edge without reaching the live row.
        // Clamp Ghostty and UIKit together, including a partial bottom row.
        if keyboardParked, modelOffsetY >= parkedBottomPixels(scrollbar) {
            followParkedBottom(scrollbar)
            return
        }
        let offsetY = contentOffsetY(forScrollModelOffsetY: modelOffsetY)

        // Update scroll view position (for scrollbar indicator display)
        setContentOffsetFromTerminalSync(CGPoint(x: 0, y: offsetY))

        updateTerminalPositionForCurrentOffset(explicitNavigation: explicitNavigation)

        // Update last sent row
        lastSentRow = Int(scrollbar.offset)
        if shouldPreserveSmoothScrollback {
            lastSentSmoothScrollOffset = preservedSmoothOffset
        } else {
            resetSmoothScrollOffset()
        }

        // Page Up and scroll-to-top can uncover the whole keyboard without
        // a pan ending. Keep the requested row instead of following the
        // parked bottom as we do when a drag snaps to the live edge.
        if explicitNavigation, !isAtLiveBottom, !isLiveScrolling, !isScrollViewUserInteracting,
           !revealingKeyboardSpace, !returningFromScrollback, siblingReveal == 0,
           canRevealKeyboardSpace, keyboardSlideMounted,
           scrollView.contentOffset.y <= revealLimit + 0.5 {
            parkKeyboard(followBottom: false)
        }
        if keyboardParked, !keyboardGridExpanded, explicitNavigation || !terminalView.smoothScrollActive {
            // A binding can clear Ghostty's overscan while our cached flag
            // stays true. Restore it even when the keyboard was already parked.
            userParkedInSmoothScrollback = true
            terminalView.scrollToRowSmooth(row: lastSentRow, offset: lastSentSmoothScrollOffset)
        }

        // Keep programmatic autoscroll silent. UIKit will reveal the native
        // indicator for real UIScrollView gestures; multiplexer samples are
        // the one programmatic path that represents user scroll activity.
        if terminalView.multiplexerScrollActive {
            revealMultiplexerScrollIndicator(force: false)
        }
    }

    /// Ask UIKit to show the real vertical scroll indicator for multiplexer-
    /// owned scroll position updates without running a synthetic pulse timer.
    private func revealMultiplexerScrollIndicator(force: Bool) {
        guard terminalView.multiplexerScrollActive,
              scrollView.showsVerticalScrollIndicator,
              scrollView.contentSize.height > scrollView.bounds.height else {
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        guard force || now - lastMultiplexerScrollIndicatorRevealTime >= Self.multiplexerScrollIndicatorRevealInterval else {
            return
        }

        lastMultiplexerScrollIndicatorRevealTime = now
        scrollView.flashScrollIndicators()
    }

    /// Keep UIKit's real vertical scroll indicator visible while Ghostty's
    /// selection auto-scroll moves the viewport. `flashScrollIndicators()` fades
    /// on every call (flickery on iPad, unreliable on Catalyst for programmatic
    /// offsets), so we hold the actual UIScrollView indicator subviews visible
    /// briefly and refresh that hold while selection updates keep arriving.
    private func holdSelectionScrollIndicatorVisible(force: Bool) {
        guard terminalView.isActivelySelecting,
              scrollView.isScrollEnabled,
              scrollView.showsVerticalScrollIndicator,
              scrollView.contentSize.height > scrollView.bounds.height else {
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        guard force || now - lastSelectionScrollIndicatorRevealTime >= Self.selectionScrollIndicatorRevealInterval else {
            return
        }

        lastSelectionScrollIndicatorRevealTime = now
        forceNativeVerticalScrollIndicatorVisible()
    }

    private func forceNativeVerticalScrollIndicatorVisible(allowFlashFallback: Bool = true) {
        #if targetEnvironment(macCatalyst)
        forceCatalystScrollIndicatorVisible()
        #else
        let indicatorViews = nativeVerticalScrollIndicatorViews()

        if indicatorViews.isEmpty {
            guard allowFlashFallback else { return }
            scrollView.flashScrollIndicators()
            DispatchQueue.main.async { [weak self] in
                self?.forceNativeVerticalScrollIndicatorVisible(allowFlashFallback: false)
            }
            return
        }

        scrollIndicatorHoldWorkItem?.cancel()
        scrollIndicatorHoldWorkItem = nil

        UIView.performWithoutAnimation {
            for indicatorView in indicatorViews {
                indicatorView.layer.removeAllAnimations()
                indicatorView.isHidden = false
                indicatorView.alpha = 1
            }
        }

        if !proxyHoldsIndicator { scheduleIndicatorFade() }
        #endif
    }

    private func endProxyIndicatorHold() {
        #if !targetEnvironment(macCatalyst)
        guard proxyHoldsIndicator else { return }
        proxyHoldsIndicator = false
        scheduleIndicatorFade()
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func scheduleIndicatorFade() {
        scrollIndicatorHoldWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollIndicatorHoldWorkItem = nil
            // UIKit handles a native drag's fade. Tracking alone may end
            // without a delegate callback, so retry after the touch lifts.
            guard !self.scrollView.isDragging, !self.scrollView.isDecelerating else { return }
            if self.scrollView.isTracking {
                self.scheduleIndicatorFade()
                return
            }
            UIView.animate(withDuration: 0.2) {
                for indicatorView in self.nativeVerticalScrollIndicatorViews() {
                    indicatorView.alpha = 0
                }
            }
        }
        scrollIndicatorHoldWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: workItem)
    }
    #endif

    private func nativeVerticalScrollIndicatorViews() -> [UIView] {
        scrollView.subviews.filter { subview in
            guard subview !== documentView,
                  subview.frame.width <= 32,
                  subview.frame.maxX >= scrollView.bounds.maxX - 32 else {
                return false
            }
            return subview.frame.height > 0
        }
    }

    #if targetEnvironment(macCatalyst)
    private func forceCatalystScrollIndicatorVisible() {
        guard !isScrollViewUserInteracting else { return }

        scrollView.showsVerticalScrollIndicator = true
        scrollView.layoutIfNeeded()

        if catalystSelectionIndicatorNudgeOriginalOffset != nil {
            scrollView.flashScrollIndicators()
            return
        }

        let range = scrollableOffsetRangeY()
        let currentOffset = scrollView.contentOffset
        let nudgeY: CGFloat
        if currentOffset.y < range.upperBound {
            nudgeY = min(currentOffset.y + 1, range.upperBound)
        } else if currentOffset.y > range.lowerBound {
            nudgeY = max(currentOffset.y - 1, range.lowerBound)
        } else {
            scrollView.flashScrollIndicators()
            return
        }

        catalystSelectionIndicatorNudgeOriginalOffset = currentOffset
        terminalScrollSyncGeneration &+= 1
        let generation = terminalScrollSyncGeneration
        isApplyingTerminalScrollSync = true
        UIView.performWithoutAnimation {
            scrollView.setContentOffset(CGPoint(x: currentOffset.x, y: nudgeY), animated: false)
            scrollView.flashScrollIndicators()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            guard self.terminalScrollSyncGeneration == generation else {
                self.catalystSelectionIndicatorNudgeOriginalOffset = nil
                return
            }
            let originalOffset = self.catalystSelectionIndicatorNudgeOriginalOffset ?? currentOffset
            let currentRange = self.scrollableOffsetRangeY()
            let restoredY = min(max(originalOffset.y, currentRange.lowerBound), currentRange.upperBound)
            UIView.performWithoutAnimation {
                self.scrollView.setContentOffset(CGPoint(x: originalOffset.x, y: restoredY), animated: false)
                self.scrollView.flashScrollIndicators()
            }
            self.catalystSelectionIndicatorNudgeOriginalOffset = nil
            self.isApplyingTerminalScrollSync = false
        }
    }
    #endif

    /// Reset native gesture state before a one-shot herdr viewport jump.
    func prepareHerdrReturnToLive() {
        guard !scrollView.isTracking, !scrollView.isDragging else {
            terminalView.cancelHerdrReturnToLive()
            return
        }
        isLiveScrolling = false
        isTouchScrolling = false
        wasRubberBandingDuringScroll = false
        // Stops UIKit deceleration without manufacturing a scroll gesture.
        setContentOffsetFromTerminalSync(scrollView.contentOffset)
        resetSmoothScrollOffset()
    }

    // UIKit owns touches below the pane. Mirror the terminal's physical
    // scroll range in that window to retain native pan and flick physics.
    private lazy var scrollbackGestures = makeScrollbackGestures()
    private lazy var keyGestures = makeScrollbackGestures()

    func updateKeyboardGestures(scrollMode: Bool) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        scrollbackGestures.updateGestures(scrollMode: scrollMode)
        keyGestures.updateGestures(scrollMode: scrollMode)
        #endif
    }

    private func makeScrollbackGestures() -> KeyboardScrollProxy {
        let proxy = KeyboardScrollProxy()
        proxy.pane = self
        let navigation = proxy.navigationGestures
        navigation.install(on: proxy, terminal: terminalView)
        proxy.updateGestures(scrollMode: terminalView.isTouchScrollMode)
        proxy.contentInsetAdjustmentBehavior = .never
        proxy.showsVerticalScrollIndicator = false
        proxy.scrollsToTop = false
        proxy.bounces = false
        proxy.alwaysBounceVertical = true
        proxy.delaysContentTouches = false
        proxy.delegate = self
        // Selection handles are drawn in the app window, behind the keyboard
        // window's touch shield. Give an existing handle first claim on a pan.
        let handle = UIPanGestureRecognizer(target: terminalView, action: #selector(TerminalView.handleHandleDragPan(_:)))
        handle.maximumNumberOfTouches = 1
        handle.delegate = self
        proxy.addGestureRecognizer(handle)
        proxy.panGestureRecognizer.require(toFail: handle)
        navigation.tabPan.require(toFail: handle)
        navigation.left.require(toFail: handle)
        navigation.right.require(toFail: handle)
        proxy.panGestureRecognizer.require(toFail: navigation.tabPan)
        proxy.selectionPress.addTarget(terminalView, action: #selector(TerminalView.handleSelectionLongPress(_:)))
        proxy.selectionPan.addTarget(terminalView, action: #selector(TerminalView.handleSelectionPan(_:)))
        proxy.selectionPan.maximumNumberOfTouches = 1
        for selection in [proxy.selectionPress, proxy.selectionPan] as [UIGestureRecognizer] {
            selection.delegate = self
            selection.require(toFail: handle)
            proxy.addGestureRecognizer(selection)
            proxy.panGestureRecognizer.require(toFail: selection)
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        proxy.appPan.addTarget(terminalView, action: #selector(TerminalView.handleCaptureScrollPan(_:)))
        proxy.appPan.isEnabled = false
        proxy.addGestureRecognizer(proxy.appPan)
        #endif
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapKeyboardArea(_:)))
        tap.require(toFail: navigation.menu)
        tap.delegate = self
        proxy.addGestureRecognizer(tap)
        return proxy
    }

    @objc private func tapKeyboardArea(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: terminalView)
        if fullScreenKeyboardHidden {
            guard terminalView.bounds.contains(point) else {
                _ = returnIfKeyboardDisplaced(at: point)
                return
            }
            terminalView.cancelMomentumScrolling()
            terminalView.handleMouseDown(at: point)
            terminalView.handleMouseUp(at: point)
        }
        _ = returnIfKeyboardDisplaced(at: point)
    }

    private func syncScrollbackGestures(_ proxy: UIScrollView) {
        let range = scrollableOffsetRangeY()
        let height = proxy.bounds.height + range.upperBound - range.lowerBound
        if proxy.contentSize.height != height { proxy.contentSize.height = height }
        let offset = clampedScrollModelOffsetY(scrollView.contentOffset.y) - range.lowerBound
        if proxy.contentOffset.y != offset { proxy.contentOffset.y = offset }
    }

    private var keyboardSlideMounted: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        scrollbackGestures.window != nil && keyGestures.window != nil
        #else
        false
        #endif
    }

    private var isProxyScrolling: Bool {
        guard keyboardSlideMounted else { return false }
        return scrollbackGestures.isDragging || scrollbackGestures.isDecelerating
            || keyGestures.isDragging || keyGestures.isDecelerating
    }

    private var parkedSelection: ParkedSelection?
    private typealias SelectionHistory = TerminalScrollbarAvailabilityPolicy.SelectionHistory
    // The gateway parses %output for all its viewer panes. A pane's own
    // surface has no PTY, so its counter never observes history eviction.
    private var selectionOutputView: Ghostty.TerminalView? {
        guard let binding = terminalView.tmuxPaneBinding else { return terminalView }
        guard !terminalView.tmuxPaneRetired,
              let gateway = terminalView.ghosttyApp?.surfaceView(for: binding.parentSurface),
              gateway.uuid == binding.parentUUID, gateway.surface == binding.parentSurface else { return nil }
        return gateway
    }

    private var selectionHistory: SelectionHistory? {
        guard let source = selectionOutputView?.surface, let surface = terminalView.surface,
              let bar = terminalView.scrollbar else { return nil }
        let bytes = ghostty_surface_parsed_bytes(source)
        // The parser can append rows before UIKit gets its next sample.
        if let selection = parkedSelection,
           bytes != selection.history.parsedBytes || bar.total != selection.history.total {
            var live = ghostty_action_scrollbar_s()
            guard ghostty_surface_display_scrollbar(surface, &live) else { return nil }
            return SelectionHistory(total: live.total, parsedBytes: bytes)
        }
        return SelectionHistory(total: bar.total, parsedBytes: bytes)
    }
    private var selectAllEnd: (cell: Int, columns: Int, history: SelectionHistory)?

    /// read_selection clamps the endpoint at the PTY viewport, even when
    /// more of the active grid is drawn under it. Select All ends at the
    /// last nonblank cell. Locate it once in cell coordinates so wide and
    /// combining characters don't skew the handle.
    func recordParkedSelectAllEnd() {
        selectAllEnd = nil
        guard keyboardParked, !keyboardGridExpanded, let surface = terminalView.surface,
              let history = selectionHistory, let size = terminalView.surfaceSize, let bar = terminalView.scrollbar,
              bar.len > 0, bar.total >= bar.len, size.columns > 0 else { return }
        let columns = Int(size.columns)
        let count = Int(bar.len) * columns
        var range = ghostty_selection_s()
        range.top_left.tag = GHOSTTY_POINT_ACTIVE
        range.top_left.coord = GHOSTTY_POINT_COORD_EXACT
        range.bottom_right = range.top_left
        var low = 0, high = count
        while low < high {
            let mid = low + (high - low) / 2
            range.top_left.x = UInt32(mid % columns)
            range.top_left.y = UInt32(mid / columns)
            range.bottom_right.x = UInt32((high - 1) % columns)
            range.bottom_right.y = UInt32((high - 1) / columns)
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, range, &text) else { return }
            defer { ghostty_surface_free_text(surface, &text) }
            let bytes = UnsafeRawBufferPointer(start: text.text, count: Int(text.text_len))
            if bytes.contains(where: { $0 != 0 && $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 }) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low > 0 else { return }
        selectAllEnd = (Int(bar.total - bar.len) * columns + low - 1, columns, history)
    }

    var parkedSelectAllEnd: Int? {
        guard let end = selectAllEnd, let size = terminalView.surfaceSize,
              Int(size.columns) == end.columns, selectionHistory == end.history else { return nil }
        return end.cell - lastSentRow * end.columns
    }

    func discardParkedSelection() {
        selectAllEnd = nil
        guard let selection = parkedSelection else { return }
        parkedSelection = nil
        selection.timer?.invalidate()
        if selection.gesture != nil { finishParkedDrag(selection, menuAt: nil) }
        terminalView.activeHandleDrag = nil
        terminalView.isSelecting = false
        terminalView.dismissSelectionMenu()
        terminalView.hideSelectionMagnifier(animated: false)
        terminalView.hideSelectionHandles(animated: false)
    }

    /// Cleanup belongs to input and scrollbar callbacks, never a handle layout read.
    private func refreshParkedSelection() -> ParkedSelection? {
        // The queued samples own the intermediate native endpoints. Do not
        // compare them to the latest finger position until the queue drains.
        if let selection = parkedSelection, selection.pendingMoves > 0,
           let history = selectionHistory, history.total >= selection.history.total,
           terminalView.surfaceSize.map({ Int($0.columns) }) == selection.columns {
            return selection
        }
        guard let history = selectionHistory, let selection = validParkedSelection(history: history) else {
            discardParkedSelection()
            terminalView.scheduleSelectionHandleSync(afterGhosttyAppTick: true)
            return nil
        }
        selection.history = history
        return selection
    }

    private func validParkedSelection(history: SelectionHistory? = nil) -> ParkedSelection? {
        guard let selection = parkedSelection, let current = history ?? selectionHistory,
              let size = terminalView.surfaceSize, Int(size.columns) == selection.columns,
              !selection.applied || selection.pendingMoves > 0 || terminalView.hasTerminalTextSelection else {
            return nil
        }
        guard selection.history.accepts(current, verifyPins: {
            guard selection.pendingMoves == 0, let surface = terminalView.surface else { return false }
            var bar = ghostty_action_scrollbar_s()
            guard ghostty_surface_display_scrollbar(surface, &bar) else { return false }
            return bar.total == selection.history.total && Self.matchesNativeSelection(
                surface, offset: bar.offset, columns: selection.columns,
                anchor: selection.anchor, head: selection.head)
        }) else { return nil }
        return selection
    }

    /// Ghostty tracks pins through pruning. A visible endpoint gives us a
    /// document coordinate to compare even if the other end is in overscan.
    /// When neither can be verified, defer to the native selection.
    private nonisolated static func matchesNativeSelection(
        _ surface: ghostty_surface_t, offset: UInt64, columns: Int, anchor: Int, head: Int
    ) -> Bool {
        var geometry = ghostty_selection_geometry_s()
        guard ghostty_surface_selection_geometry(surface, &geometry),
              !geometry.start_above || !geometry.end_above else { return false }
        let origin = Int(offset) * columns
        let start = origin + Int(geometry.start_y) * columns + Int(geometry.start_x)
        let end = origin + Int(geometry.end_y) * columns + Int(geometry.end_x)
        return (geometry.start_above || start == min(anchor, head))
            && (geometry.end_above || end == max(anchor, head))
    }

    var parkedSelectionCells: (start: Int, end: Int)? {
        guard keyboardParked, let selection = validParkedSelection(), let size = terminalView.surfaceSize else { return nil }
        let origin = lastSentRow * Int(size.columns)
        return (min(selection.anchor, selection.head) - origin, max(selection.anchor, selection.head) - origin)
    }

    // The default parked bottom is a scroll position. In resize mode the
    // enlarged grid already consumes that distance, so use its live edge.
    private(set) var keyboardGridExpanded = false
    private var parkedResize = TerminalScrollbarAvailabilityPolicy.ParkedResize() {
        didSet {
            if oldValue.readingUnderlap != parkedResize.readingUnderlap { updateKeyboardScrollRange() }
        }
    }

    private var parkedUnderlap: CGFloat {
        parkedResize.readingUnderlap ?? bottomUnderlap
    }

    private typealias PinchAnchor = TerminalScrollbarAvailabilityPolicy.PinchAnchor
    private var pinchAnchor: PinchAnchor?
    private var pinchReconciliation: Task<Void, Never>?

    private func cancelFontPinchAnchor() {
        pinchReconciliation?.cancel()
        pinchReconciliation = nil
        pinchAnchor = nil
    }

    func beginFontPinch() {
        // A second pinch may start while the first is still reflowing.
        let previous = pinchAnchor
        cancelFontPinchAnchor()
        guard !returningFromScrollback, !isLiveScrolling, !terminalView.isActivelySelecting,
              !terminalView.multiplexerScrollActive, terminalView.herdrEndpointPane == nil,
              !terminalView.isTmuxPane, !fullScreenApp else { return }
        // A no-op Page Down can still be awaiting its first movement.
        // Only navigation initiated after this pinch can supersede it.
        scrollNavigation = .init()
        let atLiveRow = terminalView.scrollbar.map { $0.offset + $0.len >= $0.total } ?? true
        pinchAnchor = previous ?? PinchAnchor(keyboardParked: keyboardParked,
                                              atScrollEdge: isAtCurrentScrollRangeBottom(), atLiveRow: atLiveRow)
    }

    func finishFontPinchIfNeeded() {
        guard pinchAnchor != nil, pinchReconciliation == nil,
              !terminalView.isPinchingFont, !terminalView.fontPinch.isApplying else { return }
        // The font action updates the requested grid before the IO thread
        // reflows it. UIKit can also keep tracking a stationary finger after
        // pinch-ended without ever sending a drag-end callback.
        pinchReconciliation = Task { @MainActor [weak self] in
            // A cancelled task may already have a successor for a new pinch.
            defer {
                if !Task.isCancelled { self?.cancelFontPinchAnchor() }
            }
            var reconciliation = TerminalScrollbarAvailabilityPolicy.PinchReconciliation()
            while !Task.isCancelled {
                try? await Task.sleep(for: reconciliation.delay)
                guard !Task.isCancelled, let self else { return }
                let view = self.terminalView
                guard self.window != nil, let size = view.surfaceSize, !view.isActivelySelecting,
                      !view.multiplexerScrollActive, !self.returningFromScrollback else { return }
                switch reconciliation.next(
                    requested: (Int(size.columns), Int(size.rows)), applied: view.appliedTerminalGrid,
                    interacting: self.isScrollViewUserInteracting || self.isLiveScrolling
                ) {
                case .retry: continue
                case .abandon: return
                case .synchronize: break
                }
                view.synchronizeScrollbarFromSurfaceIfNeeded(notify: false)
                self.synchronizeToTerminalScrollbar()
                if self.isScrollViewUserInteracting { continue }
                if self.pinchAnchor == .live, !self.keyboardParked,
                   let bar = view.scrollbar, bar.offset + bar.len < bar.total {
                    // Zero underlap pins the actual live row, including when
                    // the hardware keyboard leaves no parked keyboard band.
                    self.followParkedBottom(bar, distance: 0)
                }
                return
            }
        }
    }

    func setKeyboardGridExpanded(_ expanded: Bool) {
        let expand = expanded && bottomUnderlap > 0 && (keyboardParked || fullScreenKeyboardHidden || siblingReveal > 0)
        guard expand != keyboardGridExpanded else { return }
        parkedResize = .init()
        parkedResize.begin(length: terminalView.scrollbar?.len,
                           pinned: expand && keyboardParked && isAtCurrentScrollRangeBottom())
        keyboardGridExpanded = expand
        updateKeyboardScrollRange()
        terminalView.updateBottomInset()
        terminalView.setNeedsLayout()
    }

    private func updateKeyboardScrollRange() {
        // Keep the expanded grid through the return animation. Travel beyond
        // the live row moves the surface with the keys until the final snap.
        let inset: CGFloat = keyboardGridExpanded
            ? (returningFromScrollback ? bottomUnderlap : 0)
            : (keyboardParked ? -parkedUnderlap : 0)
        if scrollView.contentInset.bottom != inset { scrollView.contentInset.bottom = inset }
    }

    private(set) var keyboardParked = false {
        didSet {
            guard keyboardParked != oldValue else { return }
            discardParkedSelection()
            if !keyboardParked {
                parkedResize = .init()
                setKeyboardGridExpanded(false)
            }
            updateKeyboardScrollRange()
            #if os(iOS) && !targetEnvironment(macCatalyst)
            scrollbackGestures.bounces = keyboardParked
            keyGestures.bounces = keyboardParked
            #endif
            updateRubberBandScrollBehavior()
        }
    }
    // A full-screen app owns its scroll position. Only the keyboard moves,
    // independently of the local scroll range and incoming scrollbar samples.
    private(set) var fullScreenKeyboardHidden = false {
        didSet {
            guard oldValue != fullScreenKeyboardHidden else { return }
            for proxy in [scrollbackGestures, keyGestures] {
                proxy.panGestureRecognizer.isEnabled = !fullScreenKeyboardHidden
                proxy.appPan.isEnabled = fullScreenKeyboardHidden
            }
            setKeyboardGridExpanded(fullScreenKeyboardHidden)
        }
    }

    private weak var appKeyboardPan: UIPanGestureRecognizer?
    /// Withheld from the app to its last sample, even if the slide ends first.
    private weak var keyboardOnlyPan: UIPanGestureRecognizer?
    private var appDragDepth: CGFloat = 0
    private var returningAppKeyboard = false
    private var appSlideLink: CADisplayLink?
    private var appSlide: TerminalScrollbarAvailabilityPolicy.AppKeyboardSlide?

    private var fullScreenApp: Bool {
        terminalView.isMouseCaptured || terminalView.usesHerdrFallbackScrolling ||
            terminalView.surface.map { ghostty_surface_is_alternate_active($0) } == true
    }

    /// The app scrolls with or without a keyboard to slide.
    private var canScrollApp: Bool {
        terminalView.isFirstResponder && !terminalView.isActivelySelecting
            && !keyboardParked && fullScreenApp
            && SettingsStore.shared.value(Settings.KeyboardToolbar.hideInScrollback)
            && SettingsStore.shared.value(Settings.KeyboardToolbar.hideInFullScreenApps)
    }

    private var canSlideInApp: Bool { bottomUnderlap > 0 && canScrollApp }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.view === terminalView, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let delta = pan.translation(in: terminalView)
        return pan.numberOfTouches == (terminalView.isTouchScrollMode ? 1 : 2) && abs(delta.y) > abs(delta.x)
    }

    /// True when the pan only moves the keyboard and the app must not see it.
    func trackAppScroll(_ pan: UIPanGestureRecognizer) -> Bool {
        if pan.state == .began { keyboardOnlyPan = nil }
        slideAppKeyboard(with: pan)
        return pan === keyboardOnlyPan
    }

    private func slideAppKeyboard(with pan: UIPanGestureRecognizer) {
        guard !terminalView.isPinchingFont else { return }
        guard let controller = terminalView.keyboardAccessoryController, bottomUnderlap > 0 else { return }
        switch pan.state {
        case .began:
            let translation = pan.translation(in: terminalView)
            let delta = translation == .zero ? pan.velocity(in: terminalView) : translation
            guard delta.y > abs(delta.x), !fullScreenKeyboardHidden, canSlideInApp else { return }
            let depth = max(1, translation.y)
            controller.setScrollbackDepth(depth)
            guard keyboardSlideMounted else {
                controller.setScrollbackDepth(0)
                return
            }
            appKeyboardPan = pan
            if SettingsStore.shared.value(Settings.KeyboardToolbar.fullScreenSwipeOnlyHides) { keyboardOnlyPan = pan }
            // The terminal resets translation after each change, but the
            // first change still includes the translation at recognition.
            appDragDepth = depth - translation.y
            fullScreenKeyboardHidden = true
        case .changed, .ended:
            guard pan === appKeyboardPan else { return }
            appDragDepth = min(bottomUnderlap, max(0, appDragDepth + pan.translation(in: terminalView).y))
            // Keep the touch shields mounted through a direction reversal.
            controller.setScrollbackDepth(max(1, appDragDepth))
            if pan.state == .ended {
                animateAppKeyboard(releaseVelocity: pan.velocity(in: terminalView).y)
            }
        case .cancelled, .failed:
            if pan === appKeyboardPan { restoreAppKeyboard() }
        default:
            break
        }
    }

    func restoreAppKeyboard() {
        guard fullScreenKeyboardHidden, !returningAppKeyboard, appSlide?.hiding != false else { return }
        terminalView.keyboardAccessoryController?.endSharedSwipeHide()
        appKeyboardPan = nil
        appSlideLink?.invalidate()
        appSlideLink = nil
        appSlide = nil
        let depth = terminalView.keyboardAccessoryController?.visibleUnderlap ?? 0
        guard depth > 1, !UIAccessibility.isReduceMotionEnabled, keyboardSlideMounted else {
            stopKeyboardParking()
            return
        }
        // The shield's native pan is idle while the app handles scrolling.
        // Use its offset for the same UIKit return as local scrollback without
        // changing the app's own scroll position.
        let proxy = scrollbackGestures
        proxy.contentSize.height = proxy.bounds.height + depth
        proxy.contentOffset = .zero
        returningAppKeyboard = true
        proxy.setContentOffset(CGPoint(x: 0, y: depth), animated: true)
    }

    private func animateAppKeyboard(releaseVelocity: CGFloat) {
        guard let controller = terminalView.keyboardAccessoryController, bottomUnderlap > 0 else { return }
        appKeyboardPan = nil
        appSlideLink?.invalidate()
        appSlide = .init(start: CACurrentMediaTime(), initialFraction: controller.visibleUnderlap / bottomUnderlap,
                         releaseVelocity: releaseVelocity, height: bottomUnderlap,
                         decelerationRate: UIScrollView.DecelerationRate.normal.rawValue)
        if appSlide?.hiding == true { controller.shareSwipeHide() }
        let link = CADisplayLink(target: self, selector: #selector(stepAppKeyboard(_:)))
        appSlideLink = link
        link.add(to: .main, forMode: .common)
        if UIAccessibility.isReduceMotionEnabled { stepAppKeyboard(link) }
    }

    @objc private func stepAppKeyboard(_ link: CADisplayLink) {
        guard let appSlide else {
            link.invalidate()
            return
        }
        let sample = appSlide.sample(at: CACurrentMediaTime(), reduceMotion: UIAccessibility.isReduceMotionEnabled)
        terminalView.keyboardAccessoryController?.setScrollbackDepth(bottomUnderlap * sample.fraction)
        if sample.finished || !keyboardSlideMounted {
            link.invalidate()
            appSlideLink = nil
            self.appSlide = nil
            if !appSlide.hiding || !keyboardSlideMounted { stopKeyboardParking() } else { removeSharedKeyboard() }
        }
    }
    #endif

    private var revealingKeyboardSpace = false
    private var nonDragKeyboardReveal = false
    private var returningFromScrollback = false

    // Only Ghostty-owned history has a local live edge we can animate back to.
    private var ownsKeyboardScroll: Bool {
        !useLineScrollback && !terminalView.multiplexerScrollActive && terminalView.herdrEndpointPane == nil
            && !terminalView.usesHerdrFallbackScrolling && !terminalView.isMouseCaptured
    }

    private func relinquishKeyboardScroll() {
        siblingReveal = 0
        endKeyboardSlide()
    }

    private var canRevealKeyboardSpace: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        return bottomUnderlap > 0 && !keyboardParked && !fullScreenKeyboardHidden && !terminalView.isActivelySelecting
            && terminalView.isFirstResponder && ownsKeyboardScroll
            && SettingsStore.shared.value(Settings.KeyboardToolbar.hideInScrollback)
        #else
        return false
        #endif
    }

    private var revealLimit: CGFloat {
        TerminalScrollbarAvailabilityPolicy.revealLimit(range: scrollableOffsetRangeY(), underlap: bottomUnderlap)
    }

    private func settleKeyboardReveal() {
        guard revealingKeyboardSpace || nonDragKeyboardReveal else { return }
        let nonDrag = nonDragKeyboardReveal
        nonDragKeyboardReveal = false
        revealingKeyboardSpace = false
        guard canRevealKeyboardSpace, keyboardSlideMounted else { return }
        let bottom = scrollableOffsetRangeY().upperBound
        switch TerminalScrollbarAvailabilityPolicy.revealSettlement(
            depth: bottom - scrollView.contentOffset.y, available: bottom - revealLimit, nonDrag: nonDrag
        ) {
        case .unchanged:
            return
        case .returnHome:
            returnFromScrollback()
        case .park(let followBottom):
            parkKeyboard(followBottom: followBottom)
        }
    }

    private func parkKeyboard(followBottom: Bool) {
        keyboardParked = true
        shareKeyboardHide()
        if followBottom, let bar = terminalView.scrollbar {
            followParkedBottom(bar)
        } else {
            // Refresh the gesture surfaces without moving the reader's viewport.
            updateTerminalPositionForCurrentOffset()
        }
        refreshKeyboardGrid()
    }

    func refreshKeyboardGrid() {
        guard keyboardParked, !returningFromScrollback else { return }
        let expand = SettingsStore.shared.value(Settings.KeyboardToolbar.resizeGridInScrollback)
        setKeyboardGridExpanded(expand)
        (superview as? SplitTreeHostingView)?.resizeKeyboardPeers(of: self, expanded: expand)
    }

    private func cancelKeyboardReturn() {
        guard returningFromScrollback else { return }
        returningFromScrollback = false
        isLiveScrolling = false
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        updateKeyboardScrollRange()
    }

    private func shareKeyboardHide() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        terminalView.keyboardAccessoryController?.shareSwipeHide()
        #endif
    }

    /// The keys are coming back in the terminal that has them.
    private func endSharedKeyboardHide() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard keyboardParked || fullScreenKeyboardHidden, terminalView.isFirstResponder else { return }
        terminalView.keyboardAccessoryController?.endSharedSwipeHide()
        #endif
    }

    /// Takes the slid keys away for real. An app's grid has already grown, so
    /// do it as the slide ends: on a later focus change it would shrink and
    /// grow again. History stays parked, where nothing has to resize.
    @discardableResult
    private func removeSharedKeyboard() -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard keyboardParked || fullScreenKeyboardHidden, terminalView.isFirstResponder,
              let controller = terminalView.keyboardAccessoryController,
              !controller.toolbarOnlyMode, controller.hideIntent.isHidden else { return false }
        beginKeyboardHandoff()
        controller.enterToolbarOnlyMode()
        return true
        #else
        return false
        #endif
    }

    /// An app started or ended under the slide.
    private func endKeyboardSlide() {
        if keyboardHandoff == nil, !removeSharedKeyboard() { stopKeyboardParking() }
    }

    /// The slid keyboard is being removed for good. The pane stays parked, its
    /// grid already grown, until layout takes the keyboard's space. Leaving
    /// sooner would show the rows a keyboard too high.
    private(set) var keyboardHandoff: (underlap: CGFloat, atPrompt: Bool)?

    func beginKeyboardHandoff() {
        guard keyboardHandoff == nil, keyboardParked || fullScreenKeyboardHidden else { return }
        keyboardHandoff = (bottomUnderlap, keyboardParked && isAtCurrentScrollRangeBottom())
        setKeyboardGridExpanded(true)
        (superview as? SplitTreeHostingView)?.resizeKeyboardPeers(of: self, expanded: true)
    }

    func finishKeyboardHandoff() {
        guard let handoff = keyboardHandoff else { return }
        (superview as? SplitTreeHostingView)?.keyboardSlideChanged(in: self, depth: 0)
        stopKeyboardParking(focusMoved: true)
        // The grown grid may not have reported its rows yet.
        if handoff.atPrompt && ownsKeyboardScroll { scrollToBottom() }
    }

    /// `focusMoved` leaves a shared hide to the terminal taking over.
    func stopKeyboardParking(focusMoved: Bool = false) {
        if !focusMoved { endSharedKeyboardHide() }
        keyboardHandoff = nil
        if returningAppKeyboard {
            returningAppKeyboard = false
            scrollbackGestures.setContentOffset(scrollbackGestures.contentOffset, animated: false)
        }
        appKeyboardPan = nil
        appSlideLink?.invalidate()
        appSlideLink = nil
        appSlide = nil
        fullScreenKeyboardHidden = false
        scrollNavigation = .init()
        revealingKeyboardSpace = false
        nonDragKeyboardReveal = false
        let atPrompt = returningFromScrollback || (keyboardParked && isAtCurrentScrollRangeBottom())
        cancelKeyboardReturn()
        keyboardParked = false
        if atPrompt && ownsKeyboardScroll { scrollToBottom() }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        terminalView.keyboardAccessoryController?.setScrollbackDepth(0)
        #endif
    }

    // A live sibling reveals its own history as the shared keyboard moves.
    // Leave a pane that was already reading history at its chosen position.
    private var siblingReveal: CGFloat = 0 {
        didSet {
            if oldValue > 0 && siblingReveal == 0 { setKeyboardGridExpanded(false) }
        }
    }

    func followSiblingKeyboard(_ depth: CGFloat) {
        guard ownsKeyboardScroll else {
            siblingReveal = 0
            return
        }
        let next = min(depth, bottomUnderlap)
        guard next != siblingReveal else { return }
        guard let bar = terminalView.scrollbar, !keyboardParked, !isLiveScrolling,
              !terminalView.isActivelySelecting,
              siblingReveal > 0 || isAtCurrentScrollRangeBottom() else {
            siblingReveal = 0
            return
        }
        siblingReveal = next
        followParkedBottom(bar, distance: next)
    }

    private func parkedBottomPixels(_ bar: Ghostty.Action.Scrollbar, distance: CGFloat? = nil) -> CGFloat {
        TerminalScrollbarAvailabilityPolicy.parkedBottomPixels(
            total: bar.total, len: bar.len, cellHeight: terminalView.cellSize.height,
            underlap: distance ?? parkedUnderlap, scale: scrollCoordinateScale, gridExpanded: keyboardGridExpanded
        )
    }

    private func followParkedBottom(_ bar: Ghostty.Action.Scrollbar, distance: CGFloat? = nil) {
        guard !returningFromScrollback else { return }
        let cell = terminalView.cellSize.height
        guard cell > 0 else { return }
        let bottom = CGFloat(bar.total > bar.len ? bar.total - bar.len : 0) * cell
        let pixels = parkedBottomPixels(bar, distance: distance)
        let row = Int(pixels / cell)
        let fraction = pixels - CGFloat(row) * cell
        let y = contentOffsetY(forScrollModelOffsetY: pixels)
        setContentOffsetFromTerminalSync(CGPoint(x: 0, y: y))
        updateTerminalPositionForCurrentOffset()
        lastSentRow = row
        lastSentSmoothScrollOffset = fraction
        userParkedInSmoothScrollback = pixels < bottom
        if Int(bar.offset) != row || userParkedInSmoothScrollback != terminalView.smoothScrollActive
            || abs(terminalView.smoothScrollOffset - fraction) > 0.25 {
            terminalView.scrollToRowSmooth(row: row, offset: fraction)
        }
    }

    /// Only the focused pane with the hidden-keyboard gesture surface
    /// mounted consumes a terminal tap. Other panes still receive focus.
    func returnIfKeyboardDisplaced(at point: CGPoint) -> Bool {
        guard keyboardSlideMounted, !terminalView.isActivelySelecting else { return false }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if fullScreenKeyboardHidden {
            restoreAppKeyboard()
            return false
        }
        #endif
        if ownsKeyboardScroll, terminalView.hasTerminalTextSelection {
            discardParkedSelection()
            terminalView.dismissSelectionWithTap(at: point)
            return true
        }
        returnFromScrollback()
        return true
    }

    private func returnFromScrollback() {
        guard !returningFromScrollback, !terminalView.isActivelySelecting else { return }
        endSharedKeyboardHide()
        revealingKeyboardSpace = false
        nonDragKeyboardReveal = false
        stopOtherScrolls(except: nil)
        terminalView.cancelMomentumScrolling()
        guard ownsKeyboardScroll else {
            stopKeyboardParking()
            return
        }
        if keyboardGridExpanded {
            returningFromScrollback = true
            updateKeyboardScrollRange()
        } else {
            keyboardParked = false
        }
        let target = scrollableOffsetRangeY().upperBound
        guard target - scrollView.contentOffset.y > TerminalScrollbarAvailabilityPolicy.liveEdgeTolerance else {
            returningFromScrollback = false
            keyboardParked = false
            scrollToBottom()
            updateTerminalPositionForCurrentOffset()
            return
        }
        returningFromScrollback = true
        isLiveScrolling = true
        lastLiveScrollEventTime = Date().timeIntervalSinceReferenceDate
        scheduleIdleLiveScrollReset()
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: !UIAccessibility.isReduceMotionEnabled)
        if UIAccessibility.isReduceMotionEnabled { finishKeyboardReturn() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if returningAppKeyboard, scrollView === scrollbackGestures { stopKeyboardParking() }
        if scrollView === self.scrollView { finishKeyboardReturn() }
    }

    private func finishKeyboardReturn() {
        guard returningFromScrollback else { return }
        returningFromScrollback = false
        keyboardParked = false
        finishDecelerating()
        scrollToBottom()
    }

    /// Scroll to the bottom (live terminal view) in response to user input
    func scrollToBottom() {
        guard !fullScreenKeyboardHidden else { return }
        if returningFromScrollback && keyboardGridExpanded { return }
        returningFromScrollback = false
        guard !terminalView.multiplexerScrollActive else { return }
        guard let scrollbar = terminalView.scrollbar else { return }

        let cellHeight = terminalView.cellSize.height
        guard cellHeight > 0 else { return }

        // Don't scroll if user is actively selecting text
        guard !terminalView.isActivelySelecting else {
            return
        }

        if keyboardParked {
            followParkedBottom(scrollbar)
            return
        }

        // Calculate bottom offset (showing the most recent rows)
        let bottomOffset = scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0
        let modelOffsetY = CGFloat(bottomOffset) * cellHeight
        let offsetY = contentOffsetY(forScrollModelOffsetY: modelOffsetY)
        let visuallyAtBottom = abs(scrollView.contentOffset.y - offsetY)
            <= TerminalScrollbarAvailabilityPolicy.liveEdgeTolerance
        let needsSmoothOffsetReset =
            lastSentSmoothScrollOffset != 0 ||
            terminalView.smoothScrollOffset != 0 ||
            terminalView.smoothScrollActive

        if visuallyAtBottom {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            // No offset change means UIKit may never send a final scroll callback.
            terminalView.keyboardAccessoryController?.setScrollbackDepth(0)
            #endif
            userParkedInSmoothScrollback = false
            lastSentRow = Int(bottomOffset)
            if needsSmoothOffsetReset {
                lastSentSmoothScrollOffset = 0
                terminalView.scrollToRowSmooth(row: Int(bottomOffset), offset: 0)
            }
            return
        }

        // Check if already at bottom after clearing any stale pixel offset.
        if scrollbar.offset + scrollbar.len >= scrollbar.total {
            resetSmoothScrollOffset()
            if abs(scrollView.contentOffset.y - offsetY) > TerminalScrollbarAvailabilityPolicy.liveEdgeTolerance {
                setContentOffsetFromTerminalSync(CGPoint(x: 0, y: offsetY))
                updateTerminalPositionForCurrentOffset()
            }
            lastSentRow = Int(bottomOffset)
            return
        }

        resetSmoothScrollOffset()

        // Send scroll_to_row action to Ghostty to render the bottom rows
        _ = terminalView.performAction("scroll_to_row:\(bottomOffset)")

        // Update scroll position (for scrollbar indicator)
        setContentOffsetFromTerminalSync(CGPoint(x: 0, y: offsetY))

        updateTerminalPositionForCurrentOffset()

        // Update last sent row
        lastSentRow = Int(bottomOffset)
    }

    // MARK: - UIScrollViewDelegate

    private func stopOtherScrolls(except source: UIScrollView?) {
        // Interrupting deceleration can bypass the normal live-scroll end.
        endProxyIndicatorHold()
        #if os(iOS) && !targetEnvironment(macCatalyst)
        for proxy in [scrollbackGestures, keyGestures] where proxy !== source && proxy.isDecelerating {
            proxy.setContentOffset(proxy.contentOffset, animated: false)
        }
        #endif
    }

    private func takeDirectScrollControl() {
        cancelFontPinchAnchor()
        scrollNavigation = .init()
        siblingReveal = 0
        parkedResize = .init()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard !terminalView.isPinchingFont else { return }
        takeDirectScrollControl()
        cancelKeyboardReturn()
        // A finger can catch the return with the keys still parked.
        if keyboardParked { shareKeyboardHide() }
        revealingKeyboardSpace = canRevealKeyboardSpace &&
            scrollableOffsetRangeY().upperBound - self.scrollView.contentOffset.y <= bottomUnderlap + 1
        // From deeper history the keys are gone at once. Park where it ends.
        nonDragKeyboardReveal = canRevealKeyboardSpace && !revealingKeyboardSpace
        stopOtherScrolls(except: scrollView)
        if scrollView !== self.scrollView {
            syncScrollbackGestures(scrollView)
            self.scrollView.setContentOffset(self.scrollView.contentOffset, animated: false)
            if terminalView.nativeScrollIndicatorActive,
               self.scrollView.contentSize.height > self.scrollView.bounds.height {
                enableNativeScrollIndicator()
                proxyHoldsIndicator = true
                forceNativeVerticalScrollIndicatorVisible()
            }
        }
        terminalView.cancelHerdrReturnToLive()
        isLiveScrolling = true
        lastLiveScrollEventTime = Date().timeIntervalSinceReferenceDate
        isTouchScrolling = false
        wasRubberBandingDuringScroll = false
        // Reset to native deceleration so the velocity→coast decision in
        // scrollViewWillEndDragging starts from a clean, native baseline.
        scrollView.decelerationRate = .normal
        #if !targetEnvironment(macCatalyst)
        isTouchScrolling = scrollView.panGestureRecognizer.numberOfTouches > 0
        #endif
        // Handles are window overlays; hide while the scroll view and Ghostty
        // viewport are moving, then restore once scrolling has settled.
        terminalView.hideSelectionHandles(animated: false)
        let currentOffsetY = self.scrollView.contentOffset.y
        lastTouchScrollOffsetY = shouldUseRubberBandScrollback ? clampedScrollModelOffsetY(currentOffsetY) : currentOffsetY
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        if keyboardParked {
            // Measure the resisted distance, not the projected momentum. A
            // fling through history must stop at the parked live edge.
            let pull = self.scrollView.contentOffset.y - scrollableOffsetRangeY().upperBound
            if pull >= min(48, bottomUnderlap * 0.18) {
                targetContentOffset.pointee = scrollView.contentOffset
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.keyboardParked else { return }
                    self.returnFromScrollback()
                }
                return
            }
        }
        let origin = scrollView === self.scrollView ? 0 : scrollableOffsetRangeY().lowerBound
        if revealingKeyboardSpace && keyboardSlideMounted {
            let bottom = scrollableOffsetRangeY().upperBound - origin
            let limit = revealLimit - origin
            targetContentOffset.pointee.y = targetContentOffset.pointee.y < (bottom + limit) / 2 ? limit : bottom
            return
        }
        // Touch only. Trackpad/scroll-wheel velocity already carries the OS's own
        // scroll acceleration, so extending its throw double-amplifies (it
        // overshoots). Direct touch has no such acceleration, so our boost is its
        // only one. isTouchScrolling is true only for a finger drag (false for
        // scroll-wheel gestures and on Catalyst), leaving trackpad fully native.
        guard isTouchScrolling else { return }

        // Acceleration happens only here, on release. Extend the momentum target
        // by a velocity-gated multiplier: a hard flick is sent to a much farther
        // stop (reached at speed under the native deceleration rate), a slow
        // release barely changes so deliberate drags settle tight. The active
        // drag itself is never touched, so finger-down tracking stays 1:1.
        let m = flickReachMultiplier(forVelocity: velocity.y)
        guard m > 1 else { return }
        let currentY = scrollView.contentOffset.y + origin
        // Leave the throw alone if the release happened mid rubber-band.
        guard !isRubberBanding(offsetY: currentY) else { return }
        let naturalTargetY = targetContentOffset.pointee.y + origin
        let extendedY = currentY + (naturalTargetY - currentY) * m
        // Only extend when the throw lands strictly INSIDE the scrollable range.
        // Near an edge, leave UIScrollView's natural target: extending into the
        // top/bottom makes the momentum arrive with excess velocity and slams the
        // rubber-band (bouncing hard and resting past the edge). Native edge
        // deceleration already bounces correctly, so don't touch those flicks.
        let range = scrollableOffsetRangeY()
        let margin: CGFloat = 1
        if extendedY > range.lowerBound + margin, extendedY < range.upperBound - margin {
            targetContentOffset.pointee.y = extendedY - origin
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            settleSmoothScrollAtBounds()
            isLiveScrolling = false
            applyVerticalScrollState(isCaptured: terminalView.isMouseCaptured)
        }
        isTouchScrolling = false
        if !decelerate {
            wasRubberBandingDuringScroll = false
        }
        #if targetEnvironment(macCatalyst)
        if decelerate {
            watchForRestWhileDecelerating()
        }
        #endif
        #if !targetEnvironment(macCatalyst)
        if !decelerate {
            updateTerminalBottomInsetSuppression(rubberBanding: false)
            isTouchScrollbarDrag = false
        }
        #endif
        if !decelerate {
            settleKeyboardReveal()
            flushDeferredScrollbarUpdateIfNeeded()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // A touch can interrupt deceleration — e.g. tapping to catch a rubber-band
        // spring — which fires this delegate while the finger is still down
        // (isTracking). The gesture isn't actually over, so don't settle or
        // un-suppress the rubber-band inset: that collapses the bottom rubber-band
        // gap the user is holding (the top is unaffected because its gap doesn't
        // depend on the bottom inset). The true end — finger up, the spring
        // resumes and ends, or a new drag — runs this settle for real.
        guard !scrollView.isTracking else {
            scheduleIdleLiveScrollReset()
            return
        }
        #if targetEnvironment(macCatalyst)
        restWatchTask?.cancel()
        restWatchTask = nil
        #endif
        finishDecelerating()
    }

    private func finishDecelerating() {
        settleSmoothScrollAtBounds()
        isLiveScrolling = false
        isTouchScrolling = false
        wasRubberBandingDuringScroll = false
        #if !targetEnvironment(macCatalyst)
        updateTerminalBottomInsetSuppression(rubberBanding: false)
        isTouchScrollbarDrag = false
        #endif
        applyVerticalScrollState(isCaptured: terminalView.isMouseCaptured)
        settleKeyboardReveal()
        flushDeferredScrollbarUpdateIfNeeded()
    }

    #if targetEnvironment(macCatalyst)
    /// After a finger fling into an edge on Mac, the scroll view reports
    /// decelerating for seconds after the content has stopped. Until then a
    /// touch only catches the scroll and the selection handles stay hidden.
    /// Once the content has sat still, end the deceleration ourselves.
    private func watchForRestWhileDecelerating() {
        guard restWatchTask == nil else { return }
        var lastOffsetY = scrollView.contentOffset.y
        restWatchTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                let scrollView = self.scrollView
                // isDragging stays true for the whole deceleration; isTracking
                // is what says a finger is down.
                guard scrollView.isDecelerating, !scrollView.isTracking else { break }
                let offsetY = scrollView.contentOffset.y
                let restOffsetY = self.clampedScrollModelOffsetY(offsetY)
                if abs(offsetY - lastOffsetY) < 0.25, abs(restOffsetY - offsetY) <= Self.restSnapDistance {
                    self.restWatchTask = nil
                    // A non-animated offset change is how a deceleration is stopped.
                    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: restOffsetY), animated: false)
                    self.finishDecelerating()
                    return
                }
                lastOffsetY = offsetY
            }
            self?.restWatchTask = nil
        }
    }

    /// How far past the edge a stalled bounce may sit and still count as at rest.
    private static let restSnapDistance: CGFloat = 2
    #endif

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Resizing the document under two fingers can produce offset changes
        // while UIKit is tracking. They aren't a drag or a keyboard slide.
        if terminalView.isPinchingFont { return }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if returningAppKeyboard, scrollView === scrollbackGestures {
            let depth = scrollView.contentSize.height - scrollView.bounds.maxY
            terminalView.keyboardAccessoryController?.setScrollbackDepth(max(1, depth))
            return
        }
        #endif
        if scrollView !== self.scrollView {
            guard isProxyScrolling, isLiveScrolling, !returningFromScrollback else { return }
            let offset = scrollView.contentOffset.y + scrollableOffsetRangeY().lowerBound
            self.scrollView.contentOffset.y = keyboardParked ? offset : clampedScrollModelOffsetY(offset)
            return
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if revealingKeyboardSpace {
            // Try the real slide before limiting even the first large sample.
            // A glass toolbar alone or a missing UIKit host leaves scrolling free.
            let depth = TerminalScrollbarAvailabilityPolicy.keyboardSlideDepth(
                scrollableOffsetRangeY().upperBound - scrollView.contentOffset.y
            )
            if !canRevealKeyboardSpace {
                revealingKeyboardSpace = false
            } else if depth > 0 {
                terminalView.keyboardAccessoryController?.setScrollbackDepth(depth)
                if !keyboardSlideMounted {
                    revealingKeyboardSpace = false
                } else if scrollView.contentOffset.y < revealLimit {
                    scrollView.contentOffset.y = revealLimit
                    return
                }
            }
        }
        #endif
        // Drive Ghostty along with UIKit's animation. Programmatic offsets
        // would otherwise move only the scrollbar until the last frame.
        if returningFromScrollback || (isLiveScrolling && isProxyScrolling) {
            updateTerminalPositionForCurrentOffset()
            handleLiveScroll()
            return
        }
        let isAdjustingLayoutGeometry =
            (scrollView as? LayoutAwareScrollView)?.isAdjustingLayoutGeometry == true
        #if targetEnvironment(macCatalyst)
        let nativePanActive = isNativeScrollPanActive
        #else
        let nativePanActive = false
        #endif
        if TerminalScrollbarAvailabilityPolicy.shouldIgnoreProgrammaticOrClampedScroll(
            isApplyingTerminalSync: isApplyingTerminalScrollSync || isApplyingTerminalScrollbarUpdate,
            isAdjustingLayoutGeometry: isAdjustingLayoutGeometry,
            isUserInteracting: isScrollViewUserInteracting,
            hasPendingHerdrReturnToLive: terminalView.hasPendingHerdrReturnToLive,
            isNativeScrollPanActive: nativePanActive,
            hasRecentDirectScrollInput: hasRecentDirectScrollInput
        ) {
            clearStaleLiveScrollStateIfNeeded()
            updateTerminalPositionForCurrentOffset()
            return
        }

        AgentAttentionCenter.shared.noteUserScrolling()
        clearStaleLiveScrollStateIfNeeded()
        #if !targetEnvironment(macCatalyst)
        // Detach from the focused pane before a deferred sample can move
        // this pane back to its sibling's parked edge.
        if TerminalScrollbarAvailabilityPolicy.shouldPromoteNonDragScrollToLive(
            isLiveScrolling: isLiveScrolling,
            isAdjustingLayoutGeometry: isAdjustingLayoutGeometry,
            hasRecentDirectScrollInput: hasRecentDirectScrollInput,
            isTouchScrollbarDrag: isTouchScrollbarDrag
        ) {
            terminalView.cancelHerdrReturnToLive()
            isLiveScrolling = true
            takeDirectScrollControl()
            nonDragKeyboardReveal = canRevealKeyboardSpace
            lastLiveScrollEventTime = Date().timeIntervalSinceReferenceDate
            wasRubberBandingDuringScroll = false
            scheduleIdleLiveScrollReset()
        }
        #endif
        if hasDeferredScrollbarUpdate,
           scrollableOffsetRangeY().upperBound - scrollView.contentOffset.y <= scrollView.bounds.height {
            flushDeferredScrollbarUpdateIfNeeded()
        }

        #if targetEnvironment(macCatalyst)
        if scrollView.isDecelerating, !scrollView.isTracking {
            watchForRestWhileDecelerating()
        }
        // While the window is being dragged, Catalyst routes pointer scroll
        // deltas into whatever slides under the pointer. Swallow them: keep
        // the terminal pinned and never begin live scrolling; the next
        // scrollbar sync corrects any offset drift.
        if WindowDragObserver.shared.isWindowMoving {
            updateTerminalPositionForCurrentOffset()
            return
        }
        ensureCatalystLiveScrollTracking()
        #else
        if applyTouchScrollBoostIfNeeded(scrollView) {
            updateTerminalPositionForCurrentOffset()
            return
        }
        #endif

        updateTerminalPositionForCurrentOffset()

        // Only process user-initiated scrolling
        guard isLiveScrolling else { return }

        // Send the user-driven scroll to the owner of the current scroll
        // model. Normal scrollback is absolute. Tmux copy-mode is relative:
        // tmux renders the viewport, and this UIScrollView only represents
        // its native scrollbar position.
        handleLiveScroll()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        terminalView.cancelHerdrReturnToLive()
        // iOS status-bar tap. Use Ghostty's canonical scroll-to-top (same as
        // Cmd+Home) instead of letting UIKit animate the raw content offset:
        // the native animation only fires scrollViewDidScroll (not
        // WillBeginDragging), so it would be gated out by isLiveScrolling and
        // also fight our scroll-model sync. The scrollbar-update notification
        // syncs this UIScrollView to the top afterwards. Works in both normal
        // scrollback and capture/copy-mode.
        #if !targetEnvironment(macCatalyst)
        // The resulting scroll arrives as a programmatic (non-live) sync, which
        // handleScrollbarUpdate would normally run silently. Flag it so the
        // native indicator flashes, giving the tap a visible affordance.
        pendingStatusBarScrollIndicatorReveal = true
        #endif
        terminalView.performActionAsync("scroll_to_top")
        return false
    }

    #if targetEnvironment(macCatalyst)
    private func ensureCatalystLiveScrollTracking() {
        terminalView.cancelHerdrReturnToLive()
        guard !isLiveScrolling else { return }

        isLiveScrolling = true
        lastLiveScrollEventTime = Date().timeIntervalSinceReferenceDate
        wasRubberBandingDuringScroll = false
        scheduleIdleLiveScrollReset()
    }
    #endif

    /// Handle user scrolling and send it to the active scroll owner.
    private func handleLiveScroll() {
        terminalView.cancelHerdrReturnToLive()
        lastLiveScrollEventTime = Date().timeIntervalSinceReferenceDate
        if !isScrollViewUserInteracting {
            scheduleIdleLiveScrollReset()
        }

        let cellHeight = terminalView.cellSize.height
        guard cellHeight > 0 else { return }

        // Calculate which row is at the top of the visible area. UIScrollView
        // may temporarily overshoot during rubber-band bounce; Ghostty should
        // stay pinned to the nearest real scrollback row while UIKit animates.
        let rawOffsetY = scrollView.contentOffset.y
        let offsetY = scrollModelOffsetY(forContentOffsetY: rawOffsetY) + keyboardPull * scrollCoordinateScale
        var row = max(0, Int(offsetY / cellHeight))
        var smoothOffset = offsetY - CGFloat(row) * cellHeight

        if !useLineScrollback, !terminalView.multiplexerScrollActive, let scrollbar = terminalView.scrollbar {
            let bottomRow = max(0, Int(scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0))
            let bottomOffsetY = CGFloat(bottomRow) * cellHeight
            if bottomRow > 0, offsetY >= bottomOffsetY {
                // Keep the core/render state pinned to the true bottom row.
                // Representing bottom as previous-row + one full-cell offset
                // is visually equivalent in steady state, but it alternates
                // with bottom-row + zero offset during UIKit spring-back and
                // produces a visible bottom-edge jump.
                row = bottomRow
                smoothOffset = 0
            }
        }

        let deltaRows = row - lastSentRow

        if let state = terminalView.herdrEndpointPane {
            resetSmoothScrollOffset()
            guard row != lastSentRow else { return }
            lastSentRow = row
            state.scrollToRow(row)
            return
        }

        if terminalView.multiplexerScrollActive {
            resetSmoothScrollOffset()
            guard row != lastSentRow else { return }
            terminalView.noteUserScrollForScrollIndicator()
            lastSentRow = row
            terminalView.sendNativeScrollEvent(
                deltaX: 0,
                deltaY: CGFloat(deltaRows) * cellHeight
            )
            return
        }

        if useLineScrollback {
            resetSmoothScrollOffset()
            guard row != lastSentRow else { return }
            terminalView.noteUserScrollForScrollIndicator()
            lastSentRow = row
            _ = terminalView.performAction("scroll_to_row:\(row)")
            return
        }

        applySmoothScroll(row: row, offset: smoothOffset)
    }

    private func applySmoothScroll(row: Int, offset: CGFloat) {
        let cellHeight = terminalView.cellSize.height
        let maxOffset = max(0, cellHeight - CGFloat.ulpOfOne)
        let normalized = max(0, min(offset, maxOffset))
        let rowChanged = row != lastSentRow
        let offsetChanged: Bool
        if normalized == 0 {
            offsetChanged = lastSentSmoothScrollOffset != 0
        } else if lastSentSmoothScrollOffset == 0 {
            offsetChanged = true
        } else {
            offsetChanged = abs(normalized - lastSentSmoothScrollOffset) > 0.25
        }

        guard rowChanged || offsetChanged else { return }

        terminalView.noteUserScrollForScrollIndicator()
        lastSentRow = row
        lastSentSmoothScrollOffset = normalized
        if !useLineScrollback,
           !terminalView.multiplexerScrollActive,
           let scrollbar = terminalView.scrollbar {
            let bottomRow = max(0, Int(scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0))
            userParkedInSmoothScrollback = normalized > 0 || row < bottomRow
        }
        terminalView.scrollToRowSmooth(row: row, offset: normalized,
                                       duringSelection: parkedSelection?.gesture != nil)
    }

    private func resetSmoothScrollOffset() {
        userParkedInSmoothScrollback = false
        guard lastSentSmoothScrollOffset != 0 ||
              terminalView.smoothScrollOffset != 0 ||
              terminalView.smoothScrollActive else { return }
        lastSentSmoothScrollOffset = 0
        terminalView.setSmoothScrollOffset(0)
    }

    private func settleSmoothScrollAtBounds() {
        guard lastSentSmoothScrollOffset != 0 else { return }
        guard let scrollbar = terminalView.scrollbar else {
            resetSmoothScrollOffset()
            return
        }

        let cellHeight = terminalView.cellSize.height
        guard cellHeight > 0 else { return }

        let bottomRow = max(0, Int(scrollbar.total > scrollbar.len ? scrollbar.total - scrollbar.len : 0))
        guard bottomRow > 0 else {
            resetSmoothScrollOffset()
            return
        }

        let bottomOffsetY = CGFloat(bottomRow) * cellHeight
        let modelOffsetY = scrollModelOffsetY(forContentOffsetY: scrollView.contentOffset.y)
        guard modelOffsetY >= bottomOffsetY - 0.5 else { return }

        lastSentRow = bottomRow
        lastSentSmoothScrollOffset = 0
        userParkedInSmoothScrollback = false
        terminalView.scrollToRowSmooth(row: bottomRow, offset: 0)
    }

    // MARK: - Momentum Coast

    /// Map a drag-release velocity (points/ms) to a momentum-distance multiplier:
    /// 1.0 (native, tight settle) at/below `flickVelocityLo`, ramping linearly to
    /// `flickReachMax` at/above `flickVelocityHi`. So only a hard flick extends
    /// the throw; a slow release stays effectively 1:1.
    private func flickReachMultiplier(forVelocity velocity: CGFloat) -> CGFloat {
        let speed = abs(velocity)
        if speed <= Self.flickVelocityLo { return 1 }
        if speed >= Self.flickVelocityHi { return Self.flickReachMax }
        let t = (speed - Self.flickVelocityLo) / (Self.flickVelocityHi - Self.flickVelocityLo)
        return 1 + t * (Self.flickReachMax - 1)
    }

    // MARK: - Touch Scroll Boosting

    private func scrollableOffsetRangeY() -> ClosedRange<CGFloat> {
        let inset = scrollView.adjustedContentInset
        let minOffsetY = -inset.top
        let maxOffsetY = max(minOffsetY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        return minOffsetY...maxOffsetY
    }

    private func clampedScrollModelOffsetY(_ offsetY: CGFloat) -> CGFloat {
        let range = scrollableOffsetRangeY()
        return min(max(offsetY, range.lowerBound), range.upperBound)
    }

    /// Scale between the UIScrollView physical (points) space and the terminal
    /// "model" space, which is in framebuffer PIXELS because `cellSize` is
    /// reported by ghostty core in pixels and stored unconverted. Mapping
    /// points→pixels by the display backing scale gives 1:1 finger tracking on
    /// every display scale (2x iPad, 3x iPhone, Retina Catalyst); `scrollSpeedGain`
    /// then scales that for reach. This applies to ALL scroll modes — normal
    /// smooth scrollback, line-scrollback, and multiplexer copy-mode — because
    /// they all compute `row = offsetY / cellHeight_pixels` and so all need the
    /// points→pixels conversion. (Line/mux previously returned identity here and
    /// relied on a since-removed per-frame touch boost, which left them running
    /// at 1/scale — unusably slow on 3x devices.)
    private var scrollCoordinateScale: CGFloat {
        let scale = terminalView.contentScaleFactor
        let base = scale > 0 ? scale : 1
        return base * Self.scrollSpeedGain
    }

    private func scrollModelOffsetY(
        forContentOffsetY contentOffsetY: CGFloat,
        scaleOverride: CGFloat? = nil
    ) -> CGFloat {
        let physicalOffsetY = clampedScrollModelOffsetY(contentOffsetY)
        let scale = scaleOverride ?? scrollCoordinateScale
        guard scale != 1 else { return physicalOffsetY }
        let range = scrollableOffsetRangeY()
        return range.lowerBound + (physicalOffsetY - range.lowerBound) * scale
    }

    private func contentOffsetY(forScrollModelOffsetY modelOffsetY: CGFloat) -> CGFloat {
        let range = scrollableOffsetRangeY()
        let scale = scrollCoordinateScale
        let physicalOffsetY: CGFloat
        if scale == 1 {
            physicalOffsetY = modelOffsetY
        } else {
            physicalOffsetY = range.lowerBound + (modelOffsetY - range.lowerBound) / scale
        }
        return min(max(physicalOffsetY, range.lowerBound), range.upperBound)
    }

    private func rubberBandOffsetY(forBoostedOffset offsetY: CGFloat) -> CGFloat {
        let range = scrollableOffsetRangeY()
        if offsetY < range.lowerBound {
            return range.lowerBound - rubberBandDistance(forOvershoot: range.lowerBound - offsetY)
        }
        if offsetY > range.upperBound {
            return range.upperBound + rubberBandDistance(forOvershoot: offsetY - range.upperBound)
        }
        return offsetY
    }

    private func rubberBandDistance(forOvershoot overshoot: CGFloat) -> CGFloat {
        guard overshoot > 0 else { return 0 }
        let dimension = max(scrollView.bounds.height, 1)
        let constant: CGFloat = 0.55
        let nativeDistance = (overshoot * constant * dimension) / (dimension + constant * overshoot)
        let maxDistance = max(24, min(dimension * 0.18, 140))
        return min(nativeDistance, maxDistance)
    }

    private func isRubberBanding(offsetY: CGFloat) -> Bool {
        guard shouldUseRubberBandScrollback else { return false }
        let range = scrollableOffsetRangeY()
        return offsetY < range.lowerBound - 0.5 || offsetY > range.upperBound + 0.5
    }

    private var keyboardPull: CGFloat {
        guard keyboardParked, isLiveScrolling || isScrollViewUserInteracting || returningFromScrollback else { return 0 }
        let returning = keyboardGridExpanded && returningFromScrollback
        let edge = scrollableOffsetRangeY().upperBound - (returning ? bottomUnderlap : 0)
        return min(max(0, bottomUnderlap - (returning ? 0 : 1)), max(0, scrollView.contentOffset.y - edge))
    }

    private func updateTerminalPositionForCurrentOffset(explicitNavigation: Bool = false) {
        let clampedOffsetY = clampedScrollModelOffsetY(scrollView.contentOffset.y)
        #if targetEnvironment(macCatalyst)
        if shouldUseRubberBandScrollback {
            let translationY = clampedOffsetY - scrollView.contentOffset.y
            terminalView.transform = .identity
            terminalView.setRubberBandOffset(abs(translationY) > 0.5 ? translationY : 0)
        } else {
            terminalView.transform = .identity
            terminalView.setRubberBandOffset(0)
        }
        #else
        #if os(iOS)
        let range = scrollableOffsetRangeY()
        let depth = TerminalScrollbarAvailabilityPolicy.keyboardSlideDepth(
            keyboardParked ? bottomUnderlap - keyboardPull : (bottomUnderlap > 0 ? range.upperBound - clampedOffsetY : 0)
        )
        let tracksSlide = TerminalScrollbarAvailabilityPolicy.tracksKeyboardSlide(
            alreadyDisplaced: keyboardParked || keyboardSlideMounted,
            directScroll: isLiveScrolling, explicitNavigation: explicitNavigation,
            selecting: terminalView.isActivelySelecting
        )
        let slideDepth = tracksSlide && pinchAnchor != .live && siblingReveal == 0 && ownsKeyboardScroll ? depth : 0
        if !fullScreenKeyboardHidden { terminalView.keyboardAccessoryController?.setScrollbackDepth(slideDepth) }
        if depth > 0, !fullScreenKeyboardHidden, keyboardSlideMounted, !isProxyScrolling {
            syncScrollbackGestures(scrollbackGestures)
            syncScrollbackGestures(keyGestures)
        }
        #endif
        let rubberBanding = isRubberBanding(offsetY: scrollView.contentOffset.y)
        updateTerminalBottomInsetSuppression(rubberBanding: rubberBanding)
        if keyboardGridExpanded && (keyboardPull > 0 || siblingReveal > 0) {
            terminalTopConstraint?.constant = siblingReveal > 0 ? siblingReveal - bottomUnderlap : -keyboardPull
        } else {
            terminalTopConstraint?.constant = shouldUseRubberBandScrollback && keyboardPull == 0
                ? clampedOffsetY - scrollView.contentOffset.y : 0
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func updateTerminalBottomInsetSuppression(rubberBanding: Bool) {
        let suppress = shouldUseRubberBandScrollback && rubberBanding
        guard terminalView.suppressBottomInsetUpdatesForScrollRubberBand != suppress else { return }
        terminalView.suppressBottomInsetUpdatesForScrollRubberBand = suppress
        if !suppress {
            terminalView.updateBottomInset()
        }
    }
    #endif

    /// Touch-driven scroll bookkeeping. The finger-down drag is left strictly
    /// 1:1 — acceleration is applied only on release (see scrollViewWillEndDragging),
    /// so nothing is boosted here. We keep the last-offset / rubber-band state
    /// current and always return `false` so the caller runs `handleLiveScroll()`.
    @discardableResult
    private func applyTouchScrollBoostIfNeeded(_ scrollView: UIScrollView) -> Bool {
        let offsetY = scrollView.contentOffset.y
        if shouldUseRubberBandScrollback, isRubberBanding(offsetY: offsetY) {
            wasRubberBandingDuringScroll = true
            lastTouchScrollOffsetY = clampedScrollModelOffsetY(offsetY)
        } else {
            wasRubberBandingDuringScroll = false
            lastTouchScrollOffsetY = shouldUseRubberBandScrollback
                ? clampedScrollModelOffsetY(offsetY)
                : offsetY
        }
        return false
    }

    }

    // MARK: - Progress Bar View

    /// UIKit-based progress bar view for terminal progress indicators
    private class ProgressBarView: UIView {
        private let backgroundView = UIView()
        private let foregroundView = UIView()
        private var currentState: Ghostty.Action.ProgressReport.State = .remove
        /// Width the running bounce animation was built for.
        private var animatedWidth: CGFloat?
        /// Layer-local start of the bounce cycle; rebuilds reuse it to keep phase.
        private var bounceStartTime: CFTimeInterval?
        private static let bounceAnimationKey = "progressBounce"

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupViews()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func setupViews() {
            backgroundColor = .clear

            // Background view (semi-transparent)
            backgroundView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(backgroundView)

            // Foreground view (solid color, animated for indeterminate states)
            // Use manual layout for animation (not Auto Layout)
            foregroundView.translatesAutoresizingMaskIntoConstraints = true
            addSubview(foregroundView)

            NSLayoutConstraint.activate([
                backgroundView.topAnchor.constraint(equalTo: topAnchor),
                backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
                backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
                backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }

        func update(with report: Ghostty.Action.ProgressReport) {
            currentState = report.state
            currentProgress = report.progress

            let color = colorForState(report.state)
            backgroundView.backgroundColor = color.withAlphaComponent(0.3)
            foregroundView.backgroundColor = color

            switch report.state {
            case .set:
                // Determinate progress - fixed width
                stopAnimation()
                if let progress = report.progress {
                    let widthMultiplier = CGFloat(progress) / 100.0
                    foregroundView.frame = CGRect(
                        x: 0,
                        y: 0,
                        width: bounds.width * widthMultiplier,
                        height: bounds.height
                    )
                }

            case .indeterminate, .error, .pause:
                // Indeterminate progress - bouncing animation
                startAnimation()

            case .remove:
                stopAnimation()
            }
        }

        private func colorForState(_ state: Ghostty.Action.ProgressReport.State) -> UIColor {
            switch state {
            case .error:
                return .systemRed
            case .pause:
                return .systemOrange
            default:
                return .systemBlue
            }
        }

        /// Bounces a quarter-width bar edge to edge, 1.2 s each way. Runs in
        /// the render server, so it costs no main-thread frames and holds no
        /// reference back to this view.
        private func startAnimation() {
            let width = bounds.width
            guard width > 0 else { return }
            let layer = foregroundView.layer
            if animatedWidth == width, layer.animation(forKey: Self.bounceAnimationKey) != nil { return }

            let barWidth = width * 0.25
            foregroundView.frame = CGRect(x: 0, y: 0, width: barWidth, height: bounds.height)

            let bounce = CABasicAnimation(keyPath: "position.x")
            bounce.fromValue = barWidth / 2
            bounce.toValue = width - barWidth / 2
            bounce.duration = 1.2
            bounce.autoreverses = true
            bounce.repeatCount = .infinity
            // Quadratic ease-in-out, matching the old per-frame curve.
            bounce.timingFunction = CAMediaTimingFunction(controlPoints: 0.455, 0.03, 0.515, 0.955)
            bounce.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            // Survive app backgrounding, which strips completable animations.
            bounce.isRemovedOnCompletion = false
            let startTime = bounceStartTime ?? layer.convertTime(CACurrentMediaTime(), from: nil)
            bounceStartTime = startTime
            bounce.beginTime = startTime
            layer.add(bounce, forKey: Self.bounceAnimationKey)
            animatedWidth = width
        }

        fileprivate func stopAnimation() {
            foregroundView.layer.removeAnimation(forKey: Self.bounceAnimationKey)
            animatedWidth = nil
            bounceStartTime = nil
        }

        private var isAnimatedState: Bool {
            switch currentState {
            case .indeterminate, .error, .pause: return true
            default: return false
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, isAnimatedState { startAnimation() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()

            // Ensure foreground view has correct bounds for current state
            switch currentState {
            case .set:
                // Re-calculate determinate progress with new bounds
                if let progress = currentProgress {
                    let widthMultiplier = CGFloat(progress) / 100.0
                    foregroundView.frame = CGRect(
                        x: 0,
                        y: 0,
                        width: bounds.width * widthMultiplier,
                        height: bounds.height
                    )
                }
            case .indeterminate, .error, .pause:
                // Rebuilds only when the width changed.
                startAnimation()
            default:
                break
            }
        }

        private var currentProgress: UInt8?
    }
}

// MARK: - UIDropInteractionDelegate

extension Ghostty.TerminalScrollView: UIDropInteractionDelegate {
    /// Forward drop handling to the terminal view
    /// This catches drops at the scroll view level on Mac Catalyst where
    /// UIScrollView can intercept drops before they reach nested views

    func dropInteraction(
        _ interaction: UIDropInteraction,
        canHandle session: UIDropSession
    ) -> Bool {
        // Delegate to terminal view's drop handling
        return terminalView.dropInteraction(interaction, canHandle: session)
    }

    func dropInteraction(
        _ interaction: UIDropInteraction,
        sessionDidUpdate session: UIDropSession
    ) -> UIDropProposal {
        // Delegate to terminal view's drop handling
        return terminalView.dropInteraction(interaction, sessionDidUpdate: session)
    }

    func dropInteraction(
        _ interaction: UIDropInteraction,
        performDrop session: UIDropSession
    ) {
        // Delegate to terminal view's drop handling
        terminalView.dropInteraction(interaction, performDrop: session)
    }
}

// MARK: - Layout-Aware Scroll View

/// Tracks synchronous `frame`, `bounds.size`, and `contentSize` mutations so
/// `TerminalScrollView` can tell UIKit's geometry-clamp `scrollViewDidScroll`
/// callbacks from user scroll input. Scrolling itself only mutates
/// `bounds.origin`, leaving `isAdjustingLayoutGeometry == false`.
class LayoutAwareScrollView: UIScrollView {
    private(set) var isAdjustingLayoutGeometry = false

    /// Set where a scroll with modifiers held may belong to a key binding.
    /// The built-in pan ignores `require(toFail:)` for scroll-type events, so
    /// it has to stand aside here.
    var yieldsToWheelBinding: ((UIPanGestureRecognizer) -> Bool)?

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, yieldsToWheelBinding?(panGestureRecognizer) == true {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override var frame: CGRect {
        get { super.frame }
        set {
            let sizeChanged = frame.size != newValue.size
            if sizeChanged { isAdjustingLayoutGeometry = true }
            defer { if sizeChanged { isAdjustingLayoutGeometry = false } }
            super.frame = newValue
        }
    }

    override var bounds: CGRect {
        get { super.bounds }
        set {
            let sizeChanged = bounds.size != newValue.size
            if sizeChanged { isAdjustingLayoutGeometry = true }
            defer { if sizeChanged { isAdjustingLayoutGeometry = false } }
            super.bounds = newValue
        }
    }

    override var contentSize: CGSize {
        get { super.contentSize }
        set {
            let changed = contentSize != newValue
            if changed { isAdjustingLayoutGeometry = true }
            defer { if changed { isAdjustingLayoutGeometry = false } }
            super.contentSize = newValue
        }
    }
}

#if targetEnvironment(macCatalyst)
// MARK: - Trackpad Tab-Swipe Yield

/// UIKit asks a recognizer's own view before its delegate, and the built-in
/// pan ignores `require(toFail:)` for scroll-type events. Once there is
/// scrollback it begins on any trackpad delta and, being exclusive with the
/// wrapper's tab swipe, starves it. Yield horizontal intent to the swipe here.
final class TabSwipeYieldingScrollView: LayoutAwareScrollView {
    var yieldsToTabSwipe: ((UIPanGestureRecognizer) -> Bool)?

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer,
           let pan = gestureRecognizer as? UIPanGestureRecognizer,
           yieldsToTabSwipe?(pan) == true {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
#endif

// A keyboard-sized band of scrollback is drawn below the PTY viewport.
// Keep the two endpoints in document cells so they remain addressable
// while dragging through that band and scrolling in either direction.
extension Ghostty.TerminalScrollView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer.view === terminalView {
            return !terminalView.isMouseCaptured && !terminalView.usesHerdrFallbackScrolling && canScrollApp
        }
        let point = touch.location(in: terminalView)
        if gestureRecognizer is UITapGestureRecognizer {
            #if !targetEnvironment(macCatalyst)
            // The trackpad cursor owns fingers: it clicks at its pointer and returns the
            // keyboard itself. Pencil and mouse still click where they point.
            if touch.type == .direct, terminalView.trackpadCursor?.isShowing == true {
                return !terminalView.bounds.contains(point)
            }
            #endif
            return true
        }
        guard keyboardParked, ownsKeyboardScroll, let proxy = gestureRecognizer.view as? KeyboardScrollProxy else { return false }
        // The shield spans the split tree, but a selection must start in
        // the terminal that owns it, never on text in an adjacent session.
        guard terminalView.bounds.contains(point) else { return false }
        if gestureRecognizer === proxy.selectionPress || gestureRecognizer === proxy.selectionPan {
            return !terminalView.suppressSelectionUntilTouchEnd
        }
        return terminalView.hitSelectionHandle(at: point) != nil
    }

    // Each gesture owns one serial-queue state. Only ghosttyAPIQueue reads
    // or mutates active, including the release following its last sample.
    private nonisolated final class ParkedDrag: @unchecked Sendable {
        var active = false
        var invalidated = false
    }

    private final class ParkedSelection {
        var anchor: Int
        var head: Int
        var location: CGPoint
        var timer: Timer?
        var drag = ParkedDrag()
        var pendingMoves = 0
        var alternateSample = false
        var applied = false

        let columns: Int
        var history: SelectionHistory
        weak var gesture: UIGestureRecognizer?

        init(cell: Int, location: CGPoint, columns: Int, history: SelectionHistory) {
            self.columns = columns
            self.history = history
            anchor = cell
            head = cell
            self.location = location
        }
    }

    func handleParkedSelection(_ gesture: UIGestureRecognizer, handle: Bool = false) -> Bool {
        let view = terminalView
        guard keyboardParked, !view.isMouseCaptured, !handle || parkedSelection != nil,
              view.surface != nil else { return false }
        if parkedSelection != nil, refreshParkedSelection() == nil {
            if gesture.state != .began { return true }
            if handle { return false }
        }
        let location = gesture.location(in: view)
        switch gesture.state {
        case .began:
            guard let cell = parkedCell(at: location) else { return false }
            if handle {
                guard let selection = parkedSelection,
                      let which = view.grabbedSelectionHandle(gesture)
                else { return false }
                view.activeHandleDrag = which
                let leading = min(selection.anchor, selection.head)
                let trailing = max(selection.anchor, selection.head)
                selection.anchor = which == .start ? trailing : leading
                selection.head = which == .start ? leading : trailing
                view.showSelectionMagnifier(at: location, for: which)
            } else {
                guard !view.suppressSelectionUntilTouchEnd else { return true }
                guard let size = view.surfaceSize, let history = selectionHistory else { return true }
                view.isSelecting = true
                parkedSelection?.timer?.invalidate()
                view.hideSelectionHandles(animated: false)
                parkedSelection = ParkedSelection(cell: cell, location: location, columns: Int(size.columns), history: history)
                view.showCaptureMagnifier(at: location)
                view.triggerHapticFeedback()
            }
            parkedResize = .init()
            selectAllEnd = nil
            parkedSelection?.drag = ParkedDrag()
            parkedSelection?.gesture = gesture
            moveParkedSelection(to: location)
        case .changed:
            guard parkedSelection?.gesture === gesture else { return true }
            moveParkedSelection(to: location)
            if let which = view.activeHandleDrag {
                view.updateSelectionMagnifier(at: location, for: which)
            } else {
                view.updateCaptureMagnifier(at: location)
            }
        case .ended, .cancelled, .failed:
            guard let selection = parkedSelection, selection.gesture === gesture else { return true }
            selection.gesture = nil
            selection.timer?.invalidate()
            selection.timer = nil
            view.activeHandleDrag = nil
            view.isSelecting = false
            view.hideSelectionMagnifier()
            finishParkedDrag(selection, menuAt: gesture.state == .ended ? location : nil)
        default: break
        }
        return true
    }

    private func finishParkedDrag(_ selection: ParkedSelection, menuAt location: CGPoint?) {
        guard let surface = terminalView.surface else { return }
        let drag = selection.drag
        let mods = Ghostty.Input.Mods.none.cMods
        nonisolated(unsafe) let ptr = surface
        let owner = Unmanaged.passRetained(terminalView)
        Ghostty.TerminalView.ghosttyAPIQueue.async {
            let native = drag.active
            if native {
                ghostty_surface_mouse_button(ptr, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods)
                drag.active = false
            }
            DispatchQueue.main.async {
                let view = owner.takeRetainedValue()
                guard let location, view.enclosingTerminalScrollView?.parkedSelection?.drag === drag,
                      view.hasTerminalTextSelection else { return }
                if !native, SettingsStore.shared.value(Settings.Selection.copyOnSelect) { view.copy(nil) }
                view.selectionWasTouchInitiated = true
                view.presentTransientEditMenu(at: location)
                view.syncSelectionHandlesForSurfaceActivity()
            }
        }
    }

    private func parkedCell(at point: CGPoint) -> Int? {
        let view = terminalView
        guard let bar = view.scrollbar, let size = view.surfaceSize, bar.total > 0,
              lastSentRow >= 0, lastSentRow < Int(bar.total),
              size.columns > 0, size.cell_width_px > 0, size.cell_height_px > 0 else { return nil }
        let scale = view.contentScaleFactor
        let x = (point.x - CGFloat(PaddingManager.shared.effectivePaddingX)) * scale
        let pad = HerdrGeometry.padding(PaddingManager.shared.effectivePaddingY, scale: scale) + view.topInsetPoints
        let y = (point.y - pad) * scale + view.smoothScrollOffset
        let col = min(Int(size.columns) - 1, max(0, Int(x / CGFloat(size.cell_width_px))))
        let row = min(Int(bar.total) - 1, lastSentRow + max(0, Int(y / CGFloat(size.cell_height_px))))
        return row * Int(size.columns) + col
    }

    private func moveParkedSelection(to location: CGPoint) {
        guard let selection = parkedSelection, let head = parkedCell(at: location),
              let outputView = selectionOutputView, let source = outputView.surface,
              let size = terminalView.surfaceSize, let bar = terminalView.scrollbar,
              let surface = terminalView.surface, size.columns > 0, bar.len > 0, bar.total >= bar.len else { return }
        selection.location = location
        updateSelectionTimer(selection)
        // A handle often begins on its own cell. Replacing the existing
        // range with that single cell would lose the opposite endpoint.
        guard !selection.applied || head != selection.head else { return }
        let columns = Int(size.columns)
        let top = lastSentRow
        let rows = Int(bar.len)
        let anchor = selection.anchor
        let previousHead = selection.head

        // Keep range writes, native drag samples and release in FIFO order.
        // A previous release can otherwise terminate this gesture's drag.
        let row = head / columns
        guard row >= top, row < Int(bar.total) else { return }
        let shift = max(0, row - top - rows + 1)
        let fraction = terminalView.smoothScrollOffset
        let scale = terminalView.contentScaleFactor
        let pad = HerdrGeometry.padding(PaddingManager.shared.effectivePaddingY, scale: scale) + terminalView.topInsetPoints
        let y = (CGFloat(row - top - shift) + 0.5) * CGFloat(size.cell_height_px)
        // Ghostty filters identical cursor samples during held-finger autoscroll.
        selection.alternateSample.toggle()
        let pos = pad + (y - (shift == 0 ? fraction : 0)) / scale
        let sample = max(2, pos) + (selection.alternateSample ? 1 : 0)
        let drag = selection.drag
        let applied = selection.applied
        let draggingStart = selection.head < selection.anchor
        let mods = Ghostty.Input.Mods.none.cMods
        selection.head = head
        selection.applied = true
        selection.pendingMoves += 1
        let history = selection.history
        nonisolated(unsafe) let ptr = surface
        nonisolated(unsafe) let outputPtr = source
        let owner = Unmanaged.passRetained(terminalView)
        // Surface teardown is serialized on this queue. Also retain the
        // validated gateway until the counter read has completed.
        let outputOwner = Unmanaged.passRetained(outputView)
        Ghostty.TerminalView.ghosttyAPIQueue.async {
            defer {
                let invalid = drag.invalidated
                DispatchQueue.main.async {
                    outputOwner.release()
                    let view = owner.takeRetainedValue()
                    selection.pendingMoves -= 1
                    guard let pane = view.enclosingTerminalScrollView, pane.parkedSelection?.drag === drag else { return }
                    if invalid {
                        pane.discardParkedSelection()
                        view.scheduleSelectionHandleSync(afterGhosttyAppTick: true)
                    } else {
                        view.updateSelectionHandlePositions()
                    }
                }
            }
            guard !drag.invalidated else { return }
            let bytes = ghostty_surface_parsed_bytes(outputPtr)
            var live = ghostty_action_scrollbar_s()
            guard ghostty_surface_display_scrollbar(ptr, &live), live.len == UInt64(rows),
                  live.total >= live.len,
                  history.accepts(SelectionHistory(total: live.total, parsedBytes: bytes), verifyPins: {
                      !applied || Self.matchesNativeSelection(ptr, offset: live.offset, columns: columns,
                                                           anchor: anchor, head: previousHead)
                  }) else {
                drag.invalidated = true
                return
            }
            let liveTotal = live.total
            // Appends move the active grid's origin even when the selected
            // document rows remain valid. Resolve both points at execution.
            let active = Int(liveTotal) - rows
            func point(_ cell: Int) -> ghostty_point_s? {
                let row = cell / columns
                guard row >= 0, row < Int(liveTotal) else { return nil }
                var p = ghostty_point_s()
                p.coord = GHOSTTY_POINT_COORD_EXACT
                p.x = UInt32(cell % columns)
                if row >= active {
                    p.tag = GHOSTTY_POINT_ACTIVE
                    p.y = UInt32(row - active)
                } else if row >= top && row < top + rows {
                    p.tag = GHOSTTY_POINT_VIEWPORT
                    p.y = UInt32(row - top)
                } else {
                    return nil
                }
                return p
            }
            var range = ghostty_selection_s()
            if !drag.active, let start = point(anchor), let end = point(head) {
                range.top_left = start
                range.bottom_right = end
                _ = ghostty_surface_set_selection(ptr, range)
            } else {
                // Exposed rows can lie beyond both addressable grids. Shift
                // the viewport just for this sample and restore it together.
                if !drag.active, applied {
                    drag.active = ghostty_surface_selection_handle_drag_begin(ptr, draggingStart)
                }
                if shift > 0 { ghostty_surface_scroll_to_row_smooth(ptr, UInt(top + shift), 0) }
                if drag.active {
                    ghostty_surface_mouse_pos(ptr, location.x, sample, mods)
                } else {
                    range.top_left.tag = GHOSTTY_POINT_VIEWPORT
                    range.top_left.coord = GHOSTTY_POINT_COORD_EXACT
                    range.top_left.x = UInt32(head % columns)
                    range.top_left.y = UInt32(row - top - shift)
                    range.bottom_right = range.top_left
                    _ = ghostty_surface_set_selection(ptr, range)
                }
                if shift > 0 { ghostty_surface_scroll_to_row_smooth(ptr, UInt(top), fraction) }
            }
        }
    }

    private func updateSelectionTimer(_ selection: ParkedSelection) {
        if selectionEdge(at: selection.location) == 0 {
            selection.timer?.invalidate()
            selection.timer = nil
        } else if selection.timer == nil {
            // Match Ghostty's selection_scroll_ms cadence of one row every 15 ms.
            let timer = Timer(timeInterval: 0.015, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, self.window != nil, self.keyboardParked,
                          self.terminalView.isActivelySelecting, let selection = self.refreshParkedSelection() else {
                        timer.invalidate()
                        return
                    }
                    let rowHeight = self.terminalView.cellSize.height / self.scrollCoordinateScale
                    let delta = self.selectionEdge(at: selection.location) * rowHeight
                    let y = self.clampedScrollModelOffsetY(self.scrollView.contentOffset.y + delta)
                    guard y != self.scrollView.contentOffset.y else {
                        timer.invalidate()
                        selection.timer = nil
                        return
                    }
                    self.setContentOffsetFromTerminalSync(CGPoint(x: 0, y: y))
                    self.handleLiveScroll()
                    self.moveParkedSelection(to: selection.location)
                }
            }
            selection.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func selectionEdge(at point: CGPoint) -> CGFloat {
        guard let window else { return 0 }
        let frame = terminalView.convert(window.safeAreaLayoutGuide.layoutFrame, from: window).intersection(terminalView.bounds)
        if point.y < frame.minY + 16 { return -1 }
        if point.y > frame.maxY - 16 { return 1 }
        return 0
    }
}
