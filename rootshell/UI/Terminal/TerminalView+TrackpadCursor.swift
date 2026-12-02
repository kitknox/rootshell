//
//  TerminalView+TrackpadCursor.swift
//  rootshell
//
//  Trackpad cursor mode (#803): while an app captures the mouse, one finger
//  nudges a visible pointer instead of pressing wherever it lands.
//

import UIKit
import GhosttyKit

extension Ghostty.TerminalView {
    /// Turns trackpad cursor mode on or off for this terminal. No-op on Mac,
    /// where a real pointer is always present.
    func toggleTrackpadCursor() {
        #if !targetEnvironment(macCatalyst)
        if let cursor = trackpadCursor {
            cursor.remove()
            trackpadCursor = nil
        } else {
            let cursor = TrackpadCursorController(terminal: self)
            trackpadCursor = cursor
            updateMouseCaptureState()
            cursor.refresh()
        }
        let enabled = trackpadCursor != nil
        activeToolbarView?.setTrackpadCursorActive(enabled)
        showMouseInteractionOverlay(text: enabled
            ? String(localized: "Trackpad Cursor On")
            : String(localized: "Trackpad Cursor Off"))
        #endif
    }
}

#if !targetEnvironment(macCatalyst)

/// Owns the pointer overlay and turns finger touches into mouse events at the
/// pointer. Only active while the surface reports mouse capture.
///
/// One finger moves the pointer; a tap clicks; a hold then move drags; a tap
/// followed by touch-and-slide selects terminal text; two fingers tap for a
/// right click, pan to scroll, and swipe for the swipe bindings.
final class TrackpadCursorController: NSObject {
    private enum Phase {
        /// Down, not yet moved: lifts as a click, or holds into a drag.
        case pending
        /// Down soon after a tap: lifts as a click, or slides into a selection.
        case followUp
        case moving
        case dragging
        case selecting
    }

    private struct Stroke {
        let touch: ObjectIdentifier
        let start: CGPoint
        var last: CGPoint
        var phase: Phase
    }

    private static let holdDuration: Duration = .milliseconds(300)
    private static let tapSlop: CGFloat = 8
    private static let followUpWindow: TimeInterval = 0.25
    private static let followUpRadius: CGFloat = 44

    private weak var terminal: Ghostty.TerminalView?
    private let pointerView = TrackpadCursorPointerView()
    private let twoFingerTap = UITapGestureRecognizer()
    private let twoFingerSwipeLeft = UISwipeGestureRecognizer()
    private let twoFingerSwipeRight = UISwipeGestureRecognizer()
    private var motion = TrackpadCursorMotion()
    private var stroke: Stroke?
    private var holdTask: Task<Void, Never>?
    private var lastTap: (time: TimeInterval, point: CGPoint)?
    private var placed = false

    private(set) var isShowing = false
    var pointerPosition: CGPoint { motion.position }

    init(terminal: Ghostty.TerminalView) {
        self.terminal = terminal
        super.init()
        let finger = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        twoFingerTap.addTarget(self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = finger
        twoFingerTap.isEnabled = false
        terminal.addGestureRecognizer(twoFingerTap)

        // One-finger swipes would fight pointer flicks, so the bindings move to two fingers.
        for (swipe, direction) in [(twoFingerSwipeLeft, UISwipeGestureRecognizer.Direction.left),
                                   (twoFingerSwipeRight, .right)] {
            swipe.addTarget(self, action: #selector(handleTwoFingerSwipe(_:)))
            swipe.direction = direction
            swipe.numberOfTouchesRequired = 2
            swipe.allowedTouchTypes = finger
            swipe.isEnabled = false
            swipe.delegate = terminal
            terminal.addGestureRecognizer(swipe)
        }
    }

    func owns(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer === twoFingerTap || recognizer === twoFingerSwipeLeft || recognizer === twoFingerSwipeRight
    }

    /// Recognizers this mode keeps; the terminal refuses the rest while it shows.
    func allows(_ recognizer: UIGestureRecognizer) -> Bool {
        if owns(recognizer) { return true }
        if recognizer is UIHoverGestureRecognizer || recognizer is UIPinchGestureRecognizer { return true }
        if let pan = recognizer as? UIPanGestureRecognizer {
            // Scroll-wheel-only pans.
            if pan.maximumNumberOfTouches == 0 { return true }
            guard pan.minimumNumberOfTouches >= 2 else { return false }
            // Two-finger scroll yields sideways movement to the swipe bindings,
            // as the one-finger capture scroll does.
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            return abs(velocity.x) <= abs(velocity.y) && abs(translation.x) <= abs(translation.y)
        }
        return false
    }

    /// Follows the surface's capture state.
    func refresh() {
        guard let terminal else { return }
        let show = terminal.isMouseCaptured
        guard show != isShowing else { return }
        isShowing = show
        for recognizer in [twoFingerTap, twoFingerSwipeLeft, twoFingerSwipeRight] {
            recognizer.isEnabled = show
        }
        if show {
            if pointerView.superview !== terminal { terminal.addSubview(pointerView) }
            let bounds = visibleBounds(of: terminal)
            if placed {
                motion.place(at: motion.position, within: bounds)
            } else {
                motion.place(at: CGPoint(x: bounds.midX, y: bounds.midY), within: bounds)
                placed = true
            }
            pointerView.center = motion.position
            pointerView.isHidden = false
            terminal.bringSubviewToFront(pointerView)
        } else {
            endStroke()
            pointerView.isHidden = true
        }
    }

    /// The pane minus the band drawn under the toolbar and keyboard.
    private func visibleBounds(of terminal: Ghostty.TerminalView) -> CGRect {
        var bounds = terminal.bounds
        bounds.size.height = max(bounds.height - terminal.bottomUnderlap, 0)
        return bounds
    }

    /// Keeps the pointer inside a pane that shrank (keyboard, rotation, split resize).
    func boundsDidChange() {
        guard isShowing, let terminal else { return }
        motion.place(at: motion.position, within: visibleBounds(of: terminal))
        pointerView.center = motion.position
    }

    func remove() {
        endStroke()
        for recognizer in [twoFingerTap, twoFingerSwipeLeft, twoFingerSwipeRight] {
            recognizer.view?.removeGestureRecognizer(recognizer)
        }
        pointerView.removeFromSuperview()
        isShowing = false
    }

    // MARK: - Touches

    func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let active = (event?.allTouches ?? touches).filter { $0.phase != .ended && $0.phase != .cancelled }
        guard active.count == 1 else {
            // A second finger hands the gesture to the two-finger recognizers.
            endStroke()
            return
        }
        guard stroke == nil, let terminal,
              let touch = touches.first(where: { $0.type == .direct }) else { return }
        _ = terminal.cancelMomentumScrolling()
        let point = touch.location(in: terminal)
        var followUp = false
        if let lastTap {
            followUp = touch.timestamp - lastTap.time <= Self.followUpWindow
                && hypot(point.x - lastTap.point.x, point.y - lastTap.point.y) <= Self.followUpRadius
        }
        lastTap = nil
        stroke = Stroke(touch: ObjectIdentifier(touch), start: point, last: point,
                        phase: followUp ? .followUp : .pending)
        motion.beginStroke()
        if !followUp { scheduleHold() }
    }

    func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard var current = stroke, let terminal,
              let touch = touches.first(where: { ObjectIdentifier($0) == current.touch }) else { return }
        let point = touch.location(in: terminal)
        switch current.phase {
        case .pending, .followUp:
            guard hypot(point.x - current.start.x, point.y - current.start.y) > Self.tapSlop else { return }
            holdTask?.cancel()
            current.phase = current.phase == .followUp ? .selecting : .moving
            if current.phase == .selecting { press(selecting: true) }
        case .moving, .dragging, .selecting:
            break
        }
        let delta = CGPoint(x: point.x - current.last.x, y: point.y - current.last.y)
        current.last = point
        stroke = current
        motion.move(by: delta, at: touch.timestamp, within: visibleBounds(of: terminal))
        pointerView.center = motion.position
        if current.phase == .selecting {
            sendSelectionPosition()
        } else {
            // Hover without a button; a drag with one.
            terminal.handleMouseMove(at: motion.position)
        }
    }

    func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let current = stroke, let terminal,
              let touch = touches.first(where: { ObjectIdentifier($0) == current.touch }) else { return }
        holdTask?.cancel()
        stroke = nil
        let point = motion.position
        switch current.phase {
        case .pending, .followUp:
            terminal.handleMouseDown(at: point)
            terminal.handleMouseUp(at: point)
            lastTap = (touch.timestamp, touch.location(in: terminal))
        case .moving:
            break
        case .dragging:
            terminal.handleMouseUp(at: point)
        case .selecting:
            release(selecting: true)
            if terminal.hasTerminalTextSelection {
                terminal.presentTransientEditMenu(at: point)
            }
        }
    }

    func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let current = stroke,
              touches.contains(where: { ObjectIdentifier($0) == current.touch }) else { return }
        endStroke()
    }

    /// Drops the tracked finger, releasing any button it holds.
    private func endStroke() {
        holdTask?.cancel()
        holdTask = nil
        guard let current = stroke else { return }
        stroke = nil
        switch current.phase {
        case .dragging: terminal?.handleMouseUp(at: motion.position)
        case .selecting: release(selecting: true)
        case .pending, .followUp, .moving: break
        }
    }

    private func scheduleHold() {
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: Self.holdDuration)
            guard !Task.isCancelled, let self, self.stroke?.phase == .pending else { return }
            self.stroke?.phase = .dragging
            self.press(selecting: false)
            self.terminal?.triggerHapticFeedback()
        }
    }

    // MARK: - Mouse Events

    /// Shift makes Ghostty select text instead of reporting to the app
    /// (`mouse-shift-capture`). herdr panes have no such bypass and drag instead.
    private func usesShiftSelection(_ terminal: Ghostty.TerminalView) -> Bool {
        terminal.herdrEndpointPane == nil && terminal.surface != nil
    }

    private func press(selecting: Bool) {
        guard let terminal else { return }
        let point = motion.position
        guard selecting, usesShiftSelection(terminal), let surface = terminal.surface else {
            terminal.handleMouseDown(at: point)
            return
        }
        let mods = Ghostty.Input.Mods.shift.cMods
        ghostty_surface_mouse_pos(surface, point.x, point.y, mods)
        terminal.mousePressed = true
        Ghostty.TerminalView.pressedMouseButton = GHOSTTY_MOUSE_LEFT
        terminal.sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, mods: mods)
    }

    private func sendSelectionPosition() {
        guard let terminal else { return }
        let point = motion.position
        guard usesShiftSelection(terminal), let surface = terminal.surface else {
            terminal.handleMouseMove(at: point)
            return
        }
        ghostty_surface_mouse_pos(surface, point.x, point.y, Ghostty.Input.Mods.shift.cMods)
    }

    private func release(selecting: Bool) {
        guard let terminal else { return }
        let point = motion.position
        guard selecting, usesShiftSelection(terminal), let surface = terminal.surface else {
            terminal.handleMouseUp(at: point)
            return
        }
        let mods = Ghostty.Input.Mods.shift.cMods
        ghostty_surface_mouse_pos(surface, point.x, point.y, mods)
        terminal.sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, mods: mods)
        terminal.mousePressed = false
    }

    // MARK: - Two-Finger Gestures

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, isShowing, let terminal else { return }
        endStroke()
        let point = motion.position
        terminal.handleMouseDown(at: point, isRightClick: true)
        terminal.handleMouseUp(at: point)
    }

    @objc private func handleTwoFingerSwipe(_ gesture: UISwipeGestureRecognizer) {
        guard isShowing, let terminal else { return }
        let direction: SwipeDirection = gesture.direction == .left ? .left : .right
        terminal.performSwipeBinding(direction, area: terminal.swipeStartAreas[ObjectIdentifier(gesture)])
    }
}

/// The pointer: a ring around a dot marking the exact point that clicks.
final class TrackpadCursorPointerView: UIView {
    private static let diameter: CGFloat = 18

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        backgroundColor = .clear

        let bounds = self.bounds
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).cgPath
        ring.fillColor = UIColor.systemBlue.withAlphaComponent(0.25).cgColor
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 2
        layer.addSublayer(ring)

        let dot = CAShapeLayer()
        let dotRadius: CGFloat = 2
        dot.path = UIBezierPath(ovalIn: CGRect(
            x: bounds.midX - dotRadius, y: bounds.midY - dotRadius,
            width: dotRadius * 2, height: dotRadius * 2
        )).cgPath
        dot.fillColor = UIColor.white.cgColor
        layer.addSublayer(dot)

        // A dark halo keeps the white ring readable on light themes.
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.7
        layer.shadowRadius = 1.5
        layer.shadowOffset = .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

#endif
