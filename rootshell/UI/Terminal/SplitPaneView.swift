//
//  SplitPaneView.swift
//  rootshell
//
//  Base class for any view that can occupy a leaf of a tab's split tree.
//

import UIKit

/// Base class for any view that can occupy a leaf of a tab's split tree.
/// Concrete panes: `Ghostty.TerminalView` (terminal); future non-terminal
/// panes sit beside terminals in the same tree.
///
/// This is a base class rather than a protocol because `SplitTree` requires
/// `ViewType: UIView & Identifiable`, which an existential cannot satisfy.
@MainActor
class SplitPaneView: UIView, Identifiable {

    /// Unique, stable identity for this pane (survives restore).
    nonisolated let uuid: UUID

    nonisolated var id: UUID { uuid }

    /// Pane-scoped title and coding-agent presentation. This is deliberately
    /// separate from `TabModel`: a split tab can contain several independent
    /// titles and agents.
    let presentation: PanePresentationState

    /// ID of the tab containing this pane (set by MainView when added to a tab).
    var containingTabID: UUID?

    /// Whether this pane is the logically focused leaf in its split tree.
    /// Prevents background tabs/splits from stealing focus when their session
    /// becomes ready.
    var isLogicallyFocused: Bool = false

    /// Set while the pane is checked out of normal split layout for an
    /// in-window full-screen takeover. `SplitTreeHostingView` skips laying it
    /// out (but retains its container) so exit re-attaches via normal layout.
    var isDetachedForFullScreen: Bool = false

    /// Where the finger or pointer that is moving the focus here landed.
    private var focusTouch: (point: CGPoint, time: CFTimeInterval)?

    /// Asks for the focus from a touch or click at `point` in this pane.
    func requestFocus(at point: CGPoint) {
        focusTouch = (point, CACurrentMediaTime())
        NotificationCenter.default.post(name: .focusSplit, object: self)
    }

    /// The touch behind a focus change that is happening now, once.
    func takeFocusTouch() -> CGPoint? {
        defer { focusTouch = nil }
        return focusTouch.flatMap { CACurrentMediaTime() - $0.time < 0.5 ? $0.point : nil }
    }

    /// Set by a swipe that brings this pane on screen: 1 when it comes from the
    /// right, -1 from the left. Kept here because the swipe replaces the split host.
    private var swipeArrival: (direction: CGFloat, time: CFTimeInterval)?

    func noteSwipeArrival(direction: CGFloat?) {
        swipeArrival = direction.map { ($0, CACurrentMediaTime()) }
    }

    /// Which way the focus travelled to get here, once. A server may take a moment to answer.
    func takeSwipeArrival() -> CGFloat? {
        defer { swipeArrival = nil }
        return swipeArrival.flatMap { CACurrentMediaTime() - $0.time < 2 ? $0.direction : nil }
    }

    /// This pane's gesture began as a pane swipe and stays one until it ends,
    /// even if the swipe is dropped or its host replaced: the rest of the
    /// movement must not turn into a tab swipe.
    fileprivate var drivesPaneSwipe = false
    fileprivate weak var drivenPaneSwipe: PaneSwipeController?

    init(uuid: UUID = UUID(), frame: CGRect = .zero) {
        self.uuid = uuid
        self.presentation = PanePresentationState(paneID: uuid)
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    /// Subclass deinit isolation must match the base class; TerminalView's
    /// deinit is nonisolated (frees the surface off the main actor).
    nonisolated deinit {}

    // MARK: - Pane hooks (overridden by concrete panes)

    /// Focus gain/loss for this pane. Returns `true` only when
    /// `focused == true` and first responder was acquired synchronously
    /// (meaning UIKit already auto-resigned the previous responder, so the
    /// caller may pass `skipResign: true` when unfocusing the old pane).
    @discardableResult
    func focusDidChange(_ focused: Bool, skipResign: Bool = false) -> Bool { false }

    /// A terminal given the focus before it is in the window, as when a zoom
    /// moves to it, takes first responder once attached. Until then the old pane
    /// must keep it: resigning would hide and rebuild the keyboard and toolbar,
    /// and resize the terminal twice. Terminals only: a remote screen waits for
    /// its connection, and the old keyboard would show until then.
    var awaitsWindowForFocus: Bool { asTerminal != nil && window == nil }

    /// Visibility (occlusion) state: `false` pauses rendering/session work
    /// for panes in hidden tabs.
    func setOcclusion(_ visible: Bool) {}

    /// Hard renderer stop for the background/secure-snapshot pause sweeps.
    /// Unlike `setOcclusion(false)` this must guarantee no further frame is
    /// presented once it returns; presenting during the locked-screen secure
    /// snapshot gets the process killed (FrontBoard 0x2BAD45EC). Returns
    /// whether the pane's renderer acknowledged the drain in time.
    @discardableResult
    func pauseRendererForBackground(
        timeoutNanoseconds: UInt64 = 200_000_000
    ) -> Bool { true }

    /// Per-window keyboard-ownership gate: while an overlay (sidebar, sheet)
    /// owns the keyboard, the pane must refuse first responder.
    func setOverlayOwnsKeyboard(_ owns: Bool) {}

    /// Window active/inactive state pushed by MainView.
    func setWindowActive(_ active: Bool) {}

    /// Re-home the pane to another window (tab transfer).
    func retargetWindow(to windowId: String) {}

    /// Prepare a live pane for insertion beneath a view controller. Panes that
    /// own child view controllers can re-home them here before UIKit validates
    /// the destination hierarchy during `insertSubview`. Return `false` to
    /// defer attachment until the destination controller is available.
    func prepareForAttachment(to parentViewController: UIViewController?) -> Bool { true }

    /// Teardown funnel for non-terminal panes when the pane is closed.
    /// Terminals keep their richer `cleanup(reason:)` API; close paths call
    /// that directly via `asTerminal` and fall back to this for other panes.
    func prepareForClose() {}

    /// Bottom inset the pane's keyboard toolbar reserves in toolbar-only mode.
    var reservedKeyboardToolbarHeightAtBottom: CGFloat { 0 }

    /// Visible keyboard toolbar in screen coordinates, when this pane owns it.
    /// Used with the reported keyboard frame to reserve the complete input area.
    var keyboardAccessoryFrameInScreen: CGRect? { nil }

    /// Authoritative destination frame for a docked custom keyboard. Its
    /// self-sizing height can change without a system keyboard notification.
    var dockedTouchKeyboardFrameInScreen: CGRect? { nil }

    /// Whether the pane draws scrollback under its toolbar and keyboard.
    var allowsKeyboardUnderlap: Bool { false }

    /// Live interaction state for bottom-edge system-gesture arbitration.
    /// Unlike the reserved height, this must never remain latched after focus
    /// leaves the pane.
    var defersBottomSystemGestureForKeyboardToolbar: Bool { false }
}

/// A hardware key as seen by an in-window overlay (tab exposé), normalized
/// from either a `UIKey` (pressesBegan) or a `UIKeyCommand` (dedicated handlers).
struct OverlayKeyEvent {
    let keyCode: UIKeyboardHIDUsage
    let modifiers: UIKeyModifierFlags
    let characters: String

    init(keyCode: UIKeyboardHIDUsage, modifiers: UIKeyModifierFlags, characters: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.characters = characters
    }

    init(_ key: UIKey) {
        self.init(keyCode: key.keyCode, modifiers: key.modifierFlags, characters: key.characters)
    }

    /// Navigation keys an overlay may own, from a UIKeyCommand (dedicated
    /// handlers, keybind commands, first-responder fallback). nil for anything
    /// else so ordinary shortcuts never reach the overlay.
    init?(keyCommand: UIKeyCommand) {
        guard let input = keyCommand.input else { return nil }
        let keyCode: UIKeyboardHIDUsage
        switch input {
        case UIKeyCommand.inputUpArrow: keyCode = .keyboardUpArrow
        case UIKeyCommand.inputDownArrow: keyCode = .keyboardDownArrow
        case UIKeyCommand.inputLeftArrow: keyCode = .keyboardLeftArrow
        case UIKeyCommand.inputRightArrow: keyCode = .keyboardRightArrow
        case UIKeyCommand.inputEscape: keyCode = .keyboardEscape
        case UIKeyCommand.inputHome: keyCode = .keyboardHome
        case UIKeyCommand.inputEnd: keyCode = .keyboardEnd
        case "\r", "\n": keyCode = .keyboardReturnOrEnter
        case "\t": keyCode = .keyboardTab
        case " ": keyCode = .keyboardSpacebar
        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            // Digits are matched by `characters`.
            keyCode = .keyboardErrorUndefined
        default:
            return nil
        }
        self.init(keyCode: keyCode, modifiers: keyCommand.modifierFlags, characters: input)
    }

    var isModifierOnly: Bool {
        switch keyCode {
        case .keyboardLeftControl, .keyboardLeftShift, .keyboardLeftAlt, .keyboardLeftGUI,
             .keyboardRightControl, .keyboardRightShift, .keyboardRightAlt, .keyboardRightGUI,
             .keyboardCapsLock:
            return true
        default:
            return false
        }
    }
}

// MARK: - Terminal-scan helpers

extension SplitPaneView {
    /// The pane as a terminal, or nil for non-terminal panes. The single
    /// idiom for terminal-only scans (tmux, roam protocol, session counting).
    var asTerminal: Ghostty.TerminalView? { self as? Ghostty.TerminalView }

    /// The split host this pane is attached to (terminals sit one level deeper,
    /// inside their `TerminalScrollView` wrapper). nil while detached.
    var enclosingSplitHost: SplitTreeHostingView? {
        var view = superview
        while let current = view {
            if let host = current as? SplitTreeHostingView { return host }
            view = current.superview
        }
        return nil
    }
}

extension Ghostty.TerminalView {
    /// Window frame of this pane's scroll container; null while the pane
    /// is detached or hidden, as the others are behind a zoomed pane.
    var visibleWindowFrame: CGRect {
        let chain = sequence(first: self as UIView, next: \.superview)
        guard window != nil, chain.allSatisfy({ !$0.isHidden }),
              let container = chain.first(where: { $0 is Ghostty.TerminalScrollView }) else { return .null }
        return container.convert(container.bounds, to: nil)
    }
}

extension SplitTree where ViewType == SplitPaneView {
    /// All terminal leaves in layout order, skipping non-terminal panes.
    var terminalLeaves: [Ghostty.TerminalView] {
        compactMap { $0.asTerminal }
    }

    /// The terminals on screen: not those of minimized local groups.
    var shownTerminalLeaves: [Ghostty.TerminalView] {
        shownLeaves.compactMap { $0.asTerminal }
    }

    /// A zoom only the server that owns the layout can move: one in the
    /// layout, or a floating pane filling the window.
    var holdsServerZoom: Bool {
        (zoomed != nil || floating.contains(where: \.fillsWindow)) && !shownServerTerminals.isEmpty
    }

    var shownServerTerminals: [Ghostty.TerminalView] {
        shownTerminalLeaves.filter { $0.isMultiplexerPane || $0.isRexPane || $0.isHerdrCorePane }
    }

    /// Shows or occludes the tab's panes; minimized panes stay occluded.
    func setOcclusion(visible: Bool) {
        let shown = visible ? Set(shownLeaves.map(ObjectIdentifier.init)) : []
        for pane in self { pane.setOcclusion(shown.contains(ObjectIdentifier(pane))) }
    }
}

// MARK: - App-Tab Swipe Notification Plumbing

/// Shared by every pane type that can drive the interactive app-tab swipe
/// (terminal scroll-mode pan, trackpad swipe, VNC 3-finger pan). MainView
/// filters on `notification.object as? SplitPaneView` belonging to its
/// window, so any pane in the tree may post these. A pane preset takes the
/// same calls, but its split host tracks it instead of MainView.
extension SplitPaneView {

    /// The tab or pane preset `binding` drives with the finger. A pane preset
    /// becomes its tab preset when the tab shows fewer than two panes or Shift
    /// is held. Read at the start of a swipe; the choice then holds to its end.
    func interactivePreset(for binding: SwipeGestureBinding) -> SwipeGesturePreset? {
        guard case .preset(let preset) = binding, binding.drivesAppTabSwipe else { return nil }
        guard let fallback = preset.tabFallback else { return preset }
        let staysInTab = !swipesTabsWithShift && (enclosingSplitHost?.swipeablePanes.count ?? 0) > 1
        return staysInTab ? preset : fallback
    }

    /// Shift on a hardware keyboard turns a pane swipe into a tab swipe.
    var swipesTabsWithShift: Bool {
        KeyboardTracker.previewModifierFlags.contains(.shift)
    }

    /// The part of the tab at `location`, whichever pane is there.
    func swipeArea(at location: (UIView) -> CGPoint) -> TerminalSwipeArea {
        let grid = SwipeGestureManager.shared.grid
        guard let host = enclosingSplitHost else { return TerminalSwipeArea(at: location(self), in: bounds, grid: grid) }
        return TerminalSwipeArea(at: location(host), in: host.decoratedBounds, grid: grid)
    }

    /// The area where `pan` started, matching the terminal's area-specific swipes.
    func swipeStartArea(of pan: UIPanGestureRecognizer) -> TerminalSwipeArea {
        swipeArea { view in
            let point = pan.location(in: view), moved = pan.translation(in: view)
            return CGPoint(x: point.x - moved.x, y: point.y - moved.y)
        }
    }

    /// Shows the swipe areas and the action of a swipe that is already over, if that is
    /// turned on. `triggered` is false when it had nothing to do.
    func flashSwipeArea(_ area: TerminalSwipeArea?, direction: SwipeDirection, triggered: Bool) {
        guard let area, let place = swipeAreaPlace(area, direction: direction) else { return }
        SwipeAreasOverlay.flash(area, direction: direction, action: place.action, triggered: triggered,
                                in: place.frame, of: place.window)
    }

    /// The same while `pan` moves, filling in as it nears the point that commits. The
    /// haptic there plays whether or not the areas show.
    func followSwipeArea(_ area: TerminalSwipeArea?, direction: SwipeDirection, pan: UIPanGestureRecognizer) {
        let slidesTab = !drivesPaneSwipe
            && interactivePreset(for: SwipeGestureManager.shared.binding(for: direction, area: area)) != nil
        let motion: SwipeAreasOverlay.Motion = { [weak self] in
            self?.swipeMotion(translation: $0, velocity: $1, direction: direction, slidesTab: slidesTab) ?? (0, false)
        }
        SwipeCommitHaptic.follow(pan, motion: motion)
        guard let area, let place = swipeAreaPlace(area, direction: direction) else { return }
        SwipeAreasOverlay.follow(pan, motion: motion, from: area, direction: direction, action: place.action,
                                 in: place.frame, of: place.window)
    }

    private func swipeAreaPlace(
        _ area: TerminalSwipeArea, direction: SwipeDirection
    ) -> (action: String, frame: CGRect, window: UIWindow)? {
        guard !area.grid.areas.isEmpty, SwipeGestureManager.shared.showsAreas,
              let host = enclosingSplitHost, let window = host.window else { return nil }
        let binding = SwipeGestureManager.shared.binding(for: direction, area: area)
        // What happens now: a pane swipe can switch tabs instead.
        let action = interactivePreset(for: binding)?.displayName ?? binding.displaySummary
        return (action, host.convert(host.decoratedBounds, to: window), window)
    }

    /// Where a swipe stands by the rule that decides it: the tab slide's, or the pane
    /// swipe's for everything else.
    func swipeMotion(
        translation: CGFloat, velocity: CGFloat, direction: SwipeDirection, slidesTab: Bool
    ) -> (toward: CGFloat, commits: Bool) {
        let sign: CGFloat = direction == .left ? -1 : 1
        if slidesTab {
            let width = max(bounds.width, 1)
            let distance = min(max(translation * sign, 0), width)
            return (distance / AppTabSwipeMotion.threshold(width: width),
                    AppTabSwipeMotion.commits(distance: distance, velocity: velocity * sign, width: width))
        }
        let width = enclosingSplitHost?.bounds.width ?? bounds.width
        let progress = PaneSwipeMotion.progress(translation: translation, sign: sign, width: width)
        return (progress / 0.5, PaneSwipeMotion.commits(progress: progress, velocity: velocity, sign: sign))
    }

    /// Ask the owning MainView to begin an app-tab swipe. Returns whether it
    /// accepted (a target tab exists and no swipe is settling). A nil `preset`
    /// means the shared binding for `direction`. A pane preset starts a pane
    /// swipe in this pane's split host.
    func requestAppTabSwipeBegin(
        direction: SwipeDirection,
        velocityX: CGFloat,
        preset: SwipeGesturePreset? = nil
    ) -> Bool {
        drivesPaneSwipe = false
        drivenPaneSwipe = nil
        if let preset, preset.isPaneCycle {
            guard let swipe = enclosingSplitHost?.paneSwipe,
                  swipe.begin(forward: preset == .nextPane, direction: direction, from: self) else { return false }
            drivesPaneSwipe = true
            drivenPaneSwipe = swipe
            return true
        }
        var accepted = false
        postAppTabSwipeNotification(
            .appTabSwipeBegan,
            direction: direction,
            translationX: 0,
            velocityX: velocityX,
            preset: preset,
            accept: { if $0 { accepted = true } }
        )
        return accepted
    }

    func postAppTabSwipeNotification(
        _ name: Notification.Name,
        direction: SwipeDirection,
        translationX: CGFloat,
        velocityX: CGFloat,
        preset: SwipeGesturePreset? = nil,
        accept: ((Bool) -> Void)? = nil
    ) {
        if drivesPaneSwipe {
            let ended = name == .appTabSwipeEnded
            if let swipe = drivenPaneSwipe, swipe.isTracking(self) {
                if ended {
                    swipe.end(translationX: translationX, velocityX: velocityX)
                } else {
                    swipe.update(translationX: translationX)
                }
            }
            if ended { drivesPaneSwipe = false }
            return
        }
        var userInfo: [String: Any] = [
            "direction": direction,
            "translationX": translationX,
            "velocityX": velocityX,
            "width": max(bounds.width, 1),
        ]
        if let preset {
            userInfo["preset"] = preset
        }
        if let accept {
            userInfo["accept"] = accept
        }
        NotificationCenter.default.post(
            name: name,
            object: self,
            userInfo: userInfo
        )
    }

    /// Clamp a raw pan translation to the committed direction (a swipe can't
    /// overshoot past its origin or beyond one pane width). A pane swipe's
    /// travel doesn't depend on how narrow the pane under the finger is.
    func normalizedAppTabSwipeTranslation(_ translationX: CGFloat, direction: SwipeDirection) -> CGFloat {
        let width = drivesPaneSwipe ? .greatestFiniteMagnitude : max(bounds.width, 1)
        switch direction {
        case .left:
            return min(0, max(-width, translationX))
        case .right:
            return max(0, min(width, translationX))
        }
    }
}

extension UIViewController {
    /// Hands a live child to the controller its view is about to go under.
    func rehome(under parent: UIViewController) {
        guard self.parent !== parent else { return }
        willMove(toParent: nil)
        removeFromParent()
        parent.addChild(self)
        didMove(toParent: parent)
    }
}
