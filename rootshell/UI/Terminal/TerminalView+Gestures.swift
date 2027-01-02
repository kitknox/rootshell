//
//  TerminalView+Gestures.swift
//  rootshell
//
//  Gesture handlers, copy/paste, mouse support, and terminal I/O
//  Extracted from TerminalView.swift for build parallelization
//

import UIKit
import SwiftUI
import os
import GhosttyKit
import GameController
import UniformTypeIdentifiers
#if targetEnvironment(macCatalyst)
import AppKit
#endif

// MARK: - Touch-Only Gesture Delegate

/// Prevents the tap gestures from tracking mouse/trackpad touches so they
/// flow exclusively through touchesBegan/touchesEnded for proper click counting.
/// Separate from TerminalView's delegate to preserve all other gesture behaviors.
extension UITouch {
    /// A physical contact on the glass — finger or Apple Pencil (excludes trackpad).
    var isScreenContact: Bool { type == .direct || type == .pencil }
}

#if !targetEnvironment(macCatalyst)
class TouchOnlyGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The trackpad cursor owns fingers; a tap waiting on its double tap
        // would hold back the touchesEnded the cursor times clicks by.
        if touch.type == .direct,
           (gestureRecognizer.view as? Ghostty.TerminalView)?.trackpadCursor?.isShowing == true {
            return false
        }
        return touch.type != .indirectPointer
    }
}
#endif

// MARK: - Gesture Handlers

extension Ghostty.TerminalView {

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
        // Dismiss the brightness HUD if it's visible — a tap anywhere on the
        // terminal outside the HUD pill dismisses it (touches inside the HUD are
        // routed to it by TerminalScrollView.hitTest and never reach handleTap).
        if brightnessHUDHost != nil {
            hideBrightnessHUD()
        }

        #if os(iOS) && !targetEnvironment(macCatalyst)
        // Reloading input views during the return can flash the keyboard.
        // Consume the tap before it can also send a terminal click.
        if lastContextMenuTriggerWasFinger, !lastContextMenuTriggerWasPencil,
           enclosingTerminalScrollView?.returnIfKeyboardDisplaced(at: gesture.location(in: self)) == true { return }
        #endif

        // A finger that moves focus here is shown the pane's handle.
        if lastContextMenuTriggerWasFinger, let host = enclosingSplitHost, host.focusedPane !== self {
            host.revealPaneHandle(for: self)
        }
        // Notify MainView to update focused terminal
        // setFocusedTerminal() will handle UIKit focus via focusDidChange()
        requestFocus(at: gesture.location(in: self))
        // Note: Do NOT call becomeFirstResponder() directly - let MainView coordinate
        // Only reload input views to ensure keyboard traits are current.
        // Skip for pencil taps: reloading input views during a pencil
        // interaction summons the system's minimized-keyboard pill, and the
        // pencil never types.
        if !lastContextMenuTriggerWasPencil, enclosingTerminalScrollView?.fullScreenKeyboardHidden != true {
            reloadInputViews()
        }
        if let state = herdrEndpointPane, !isMouseCaptured, lastContextMenuTriggerWasFinger {
            state.clearSelection()
            return
        }

        // Clear any existing text selection by sending a click at the tap location.
        // Only for finger taps — mouse/trackpad clicks already send press/release
        // via touchesBegan/touchesEnded. Adding more here for mouse would double-count
        // clicks. (Pointer clicks only reach handleTap on Mac; on iPad the tap
        // skips them and finishPointerClick does the focus work above.)
        if lastContextMenuTriggerWasFinger { dismissSelectionWithTap(at: gesture.location(in: self)) }
    }

    func dismissSelectionWithTap(at point: CGPoint) {
        guard let surface, !isMouseCaptured else { return }
        selectionWasTouchInitiated = false
        hideSelectionHandles(animated: false)
        let pixelPoint = viewToPixelCoordinates(point)
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
        sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
        sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }

    #if !targetEnvironment(macCatalyst)
    @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        // Mouse/trackpad: don't show context menu — matches macOS Ghostty behavior.
        guard lastContextMenuTriggerWasFinger else { return }
        scheduleDoubleTapContextMenu(at: gesture.location(in: self))
    }

    @objc func handleRightClickPan(_ gesture: UIPanGestureRecognizer) {
        // Only handle if we're tracking a right-click (started via context menu)
        guard Self.rightClickTrackingView != nil else { return }
        guard let surface = surface else { return }

        let point = gesture.location(in: self)
        if let state = herdrEndpointPane {
            if gesture.state == .began || gesture.state == .changed { state.mouseMove(at: point) }
            else if gesture.state == .ended || gesture.state == .cancelled {
                state.mouseUp(at: point)
                stopRightClickMonitoring()
            }
            return
        }

        switch gesture.state {
        case .began, .changed:
            // Send position update
            let pixelPoint = viewToPixelCoordinates(point)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)

        case .ended, .cancelled:
            // Send release
            let pixelPoint = viewToPixelCoordinates(point)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
            sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
            mousePressed = false
            stopRightClickMonitoring()

        default:
            break
        }
    }
    #endif

    @objc func handleHoverGesture(_ gesture: UIHoverGestureRecognizer) {
        // A hosted gateway is a descendant of this view, so hover events
        // still reach us. Let its controls own the pointer instead of sending
        // positions to the covered shell and reapplying its terminal cursor.
        guard !coversGatewayShell else {
            #if targetEnvironment(macCatalyst)
            clearCursorRegistration()
            #else
            isMouseInsideView = false
            #endif
            return
        }
        switch gesture.state {
        case .began, .changed:
            // Track mouse position for discrete scroll wheel events
            let point = gesture.location(in: self)
#if targetEnvironment(macCatalyst)
            let isInsideView: Bool
            if let window {
                let windowPoint = gesture.location(in: window)
                let hitView = window.hitTest(windowPoint, with: nil)
                isInsideView = hitView === self || (hitView?.isDescendant(of: self) ?? false)
            } else {
                isInsideView = bounds.contains(point)
            }
            if !isInsideView {
                if isMouseInsideView {
                    isMouseInsideView = false
                    if let cursorToken {
                        CatalystCursorCoordinator.shared.unregister(cursorToken)
                    }
                    cursorToken = nil
                }
                return
            }
#endif
            lastMousePosition = point
            if herdrEndpointPane?.capturesMouse == true, !mousePressed { herdrEndpointPane?.mouseMove(at: point) }

            #if !targetEnvironment(macCatalyst)
            // Set before reporting Command, so a pointer that reappears in
            // place with Command held underlines without moving.
            isMouseInsideView = true
            #endif

            // Send hover position to Ghostty so apps like tmux can track cursor position
            // This is critical for tmux divider detection - tmux needs to know the cursor
            // is on a divider BEFORE you click, not just when you click
            // BUT: Skip if mouse button is pressed - touch events handle position during drag
            // to avoid conflicting position updates
            // Pass modifier state so Cmd+hover triggers link detection (pointing hand cursor)
            if let surface = surface, !mousePressed {
                let pixelPoint = viewToPixelCoordinates(point)
                let mods = currentMouseMods()
                // Command first: Ghostty re-checks the link for a modifier key
                // only while its own modifiers still differ from the key's.
                syncLinkHoverCommandKey(mods: Ghostty.Input.Mods(cMods: mods))
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)
            }

            #if targetEnvironment(macCatalyst)
            // Mouse entered or is moving within the view - manage cursor
            if !isMouseInsideView {
                isMouseInsideView = true
            }
            if cursorToken == nil {
                cursorToken = UUID()
            }
            if let cursorToken {
                CatalystCursorCoordinator.shared.ensure(
                    cursorToken,
                    cursor: currentCursor,
                    priority: .terminal
                )
            }
            #endif

        case .ended, .cancelled:
            #if targetEnvironment(macCatalyst)
            // Mouse exited the view
            if isMouseInsideView {
                isMouseInsideView = false
                if let cursorToken {
                    CatalystCursorCoordinator.shared.unregister(cursorToken)
                }
                cursorToken = nil
            }
            #else
            isMouseInsideView = false
            #endif
        default:
            break
        }
    }

    /// Handle single-finger pan for text selection on iOS/iPadOS
    /// Uses movement (not long press) to trigger selection, avoiding conflict with context menu
    @objc func handleSelectionPan(_ gesture: UIPanGestureRecognizer) {
        if herdrEndpointPane != nil { handleEndpointSelectionGesture(gesture); return }
        if enclosingTerminalScrollView?.handleParkedSelection(gesture) == true { return }
        // Don't handle selection in capture mode - let finger drag handle mouse events
        guard !isMouseCaptured, let surface = surface else { return }

        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            guard !suppressSelectionUntilTouchEnd else { return }
            selectionStartPoint = location
            isSelectionDelayPending = true

            // 0.15s delay to distinguish tap from selection drag
            selectionDelayTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.startSelectionFromPan() }
            }

        case .changed:
            if suppressSelectionUntilTouchEnd {
                cancelSelectionForMultiTouch(at: location)
                return
            }
            if isSelectionDelayPending {
                let startX = selectionStartPoint?.x ?? 0
                let startY = selectionStartPoint?.y ?? 0
                let moved = hypot(location.x - startX, location.y - startY)
                if moved > 5 {
                    // Moved significantly, start selection immediately
                    selectionDelayTimer?.invalidate()
                    startSelectionFromPan()
                }
            }

            if isSelecting {
                let pixelPoint = viewToPixelCoordinates(touchSelectionDragPoint(for: location))
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                noteSelectionScrollIndicatorActivity()
                updateCaptureMagnifier(at: location)
            }

        case .ended, .cancelled, .failed:
            selectionDelayTimer?.invalidate()
            selectionDelayTimer = nil

            if isSelecting {
                if let releasePoint = touchSelectionReleasePoint(for: location) {
                    let pixelPoint = viewToPixelCoordinates(releasePoint)
                    ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                }
                sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
                hideSelectionMagnifier()
                isSelecting = false
                selectionStartedFromPan = false
                reloadInputViews()

                // Show edit menu and selection handles if selection was created
                if ghostty_surface_has_selection(surface) {
                    selectionWasTouchInitiated = true
                    presentTransientEditMenu(at: location)
                    syncSelectionHandlesForSurfaceActivity()
                }
            }

            selectionStartPoint = nil
            isSelectionDelayPending = false
            selectionStartedFromPan = false

        default:
            break
        }
    }

    /// Start text selection from the pan gesture's start point
    private func startSelectionFromPan() {
        guard let surface = surface, let startPoint = selectionStartPoint else { return }
        guard !suppressSelectionUntilTouchEnd else {
            isSelectionDelayPending = false
            selectionStartPoint = nil
            return
        }
        isSelectionDelayPending = false
        isSelecting = true
        selectionStartedFromPan = true

        let pixelPoint = viewToPixelCoordinates(startPoint)
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
        sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
        noteTouchSelectionPress(at: startPoint)
        showCaptureMagnifier(at: startPoint)
        triggerHapticFeedback()

        requestFocus(at: startPoint)
        reloadInputViews()
    }

    private func updateSelectionSuppressionForDirectTouches(_ touches: Set<UITouch>, event: UIEvent?) {
        guard !isMouseCaptured else { return }

        let allTouches = event?.allTouches ?? touches
        let activeDirectTouches = allTouches.filter { touch in
            // A second finger on the window-hosted loupe belongs to its button,
            // not the terminal's two-finger selection/scroll arbitration.
            if let magnifier = selectionMagnifierView, let view = touch.view,
               view === magnifier || view.isDescendant(of: magnifier) {
                return false
            }
            return touch.type == .direct && touch.phase != .ended && touch.phase != .cancelled
        }

        if activeDirectTouches.count > 1 {
            if !suppressSelectionUntilTouchEnd {
                suppressSelectionUntilTouchEnd = true
                cancelSelectionForMultiTouch(at: activeDirectTouches.first?.location(in: self))
                if selectionHandlesVisible { hideSelectionHandles() }
            }
        } else if activeDirectTouches.isEmpty, suppressSelectionUntilTouchEnd {
            suppressSelectionUntilTouchEnd = false
            scheduleSelectionHandleSync()
        }
    }

    private func cancelSelectionForMultiTouch(at point: CGPoint?) {
        if let state = herdrEndpointPane {
            state.clearSelection()
            isSelecting = false
            hideSelectionMagnifier(animated: false)
            return
        }
        guard isSelectionDelayPending || isSelecting else { return }

        selectionDelayTimer?.invalidate()
        selectionDelayTimer = nil
        isSelectionDelayPending = false

        defer {
            selectionStartPoint = nil
            selectionStartedFromPan = false
        }

        guard let surface = surface, isSelecting else {
            isSelecting = false
            return
        }

        let location = point ?? selectionStartPoint ?? .zero
        let pixelPoint = viewToPixelCoordinates(location)
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
        sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
        hideSelectionMagnifier(animated: false)
        isSelecting = false

        if selectionStartedFromPan {
            sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
            sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
        }
    }

    /// Present a transient edit menu at the given point.
    /// Creates a fresh UIEditMenuInteraction each time to avoid conflicts with UIContextMenuInteraction.
    func presentTransientEditMenu(at point: CGPoint, fullContextMenu: Bool = false) {
        cancelPendingDoubleTapAction()

        #if targetEnvironment(macCatalyst)
        // presentEditMenu(with:) is not supported on Mac Catalyst, and a Mac
        // menu takes the next touch to dismiss, so the Copy/Paste menu does
        // not open on its own after a selection. The full menu has both.
        guard fullContextMenu else { return }
        presentContextMenuFromAnchor(at: point)
        #else
        removeEditMenu()
        // Create and add new interaction
        let interaction = UIEditMenuInteraction(delegate: self)
        addInteraction(interaction)
        editMenuInteraction = interaction

        // Track whether to show full or compact menu
        isFullContextMenuPresentation = fullContextMenu

        if !fullContextMenu {
            selectionMenuTarget = selectionHandleMetrics().map { editMenuTarget(for: $0) } ?? CGRect(origin: point, size: .zero)
        }
        let config = UIEditMenuConfiguration(
            identifier: nil, sourcePoint: selectionMenuTarget.map { CGPoint(x: $0.midX, y: $0.minY) } ?? point)
        interaction.presentEditMenu(with: config)
        #endif
    }

    func removeEditMenu() {
        selectionMenuTarget = nil
        guard let interaction = editMenuInteraction else { return }
        editMenuInteraction = nil
        removeInteraction(interaction)
    }

    /// Close the menu that acts on the selection, which is gone or out of reach.
    func dismissSelectionMenu() {
        guard selectionMenuTarget != nil else { return }
        selectionMenuTarget = nil
        editMenuInteraction?.dismissMenu()
    }

    #if targetEnvironment(macCatalyst)
    /// Pops the context menu from an invisible button at `point`, the
    /// supported way to open a menu from code on Mac.
    private func presentContextMenuFromAnchor(at point: CGPoint) {
        let menu = buildContextMenu(linkURL: probeForLink(at: point))

        let anchor = touchMenuAnchorButton ?? {
            let button = UIButton(type: .custom)
            button.showsMenuAsPrimaryAction = true
            button.isAccessibilityElement = false
            addSubview(button)
            touchMenuAnchorButton = button
            return button
        }()
        anchor.frame = CGRect(x: point.x, y: point.y, width: 1, height: 1)
        anchor.menu = menu
        anchor.performPrimaryAction()
    }
    #endif

    /// Ghostty's link regex matches file paths as well as URLs; a path has no scheme.
    private static func isFilePathLink(_ link: String) -> Bool {
        URL(string: link)?.scheme == nil
    }

    /// Paths can open in the file manager only for a local shell or an SSH-backed
    /// pane; a console reaches a host the file manager has no access to.
    private var canRevealPathsInFileManager: Bool {
        // A multiplexer pane whose gateway is gone carries only a `.local` placeholder.
        guard let config = TerminalConnectionOwner.resolve(for: self)?.connectionConfig else { return false }
        if case .local = config { return true }
        return config.underlyingSSHConfig != nil
    }

    /// URLs go to the system; paths open the file manager on this pane's host.
    func openLink(_ link: String) {
        // A Rex pane's paths are on the terminal's machine: download and open.
        if isRexPane, let path = Self.rexFilePath(fromLink: link) {
            rexOpenFile(path)
            return
        }
        if !Self.isFilePathLink(link), let url = URL(string: link) {
            UIApplication.shared.open(url)
            return
        }
        guard canRevealPathsInFileManager else { return }
        NotificationCenter.default.post(
            name: .revealInFileManager,
            object: self,
            userInfo: [Notification.Name.revealInFileManagerPathKey: link]
        )
    }

    /// Open / Copy for a probed link or path; empty without one.
    private func linkMenuItems(for linkURL: String?) -> [UIMenuElement] {
        guard let linkURL, !linkURL.isEmpty else { return [] }
        if let rexItems = rexLinkMenuItems(for: linkURL) { return rexItems }
        let isPath = Self.isFilePathLink(linkURL)
        var items: [UIMenuElement] = []
        if !isPath || canRevealPathsInFileManager {
            items.append(UIAction(
                title: isPath ? String(localized: "Show in File Manager") : String(localized: "Open Link"),
                image: UIImage(systemName: isPath ? "folder" : "safari")
            ) { [weak self] _ in
                self?.openLink(linkURL)
            })
        }
        items.append(UIAction(
            title: isPath ? String(localized: "Copy Path") : String(localized: "Copy Link"),
            image: UIImage(systemName: isPath ? "doc.on.doc" : "link")
        ) { _ in
            UIPasteboard.general.string = linkURL
            ClipboardHistoryManager.shared.record(linkURL, source: .copyLink)
        })
        return items
    }

    func scheduleDoubleTapContextMenu(at point: CGPoint) {
        cancelPendingDoubleTapAction()
        pendingDoubleTapActionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled else { return }
            self.pendingDoubleTapActionTask = nil
            NotificationCenter.default.post(name: .focusSplit, object: self)
            self.reloadInputViews()
            self.presentTransientEditMenu(at: point, fullContextMenu: true)
        }
    }

    func cancelPendingDoubleTapAction() {
        pendingDoubleTapActionTask?.cancel()
        pendingDoubleTapActionTask = nil
    }

    /// Handle long press for text selection in scroll mode
    @objc func handleSelectionLongPress(_ gesture: UILongPressGestureRecognizer) {
        if handleLoupeSecondaryClick(gesture) { return }
        if gesture.state == .began { loupeLongPressGesture = gesture }
        if herdrEndpointPane != nil { handleEndpointSelectionGesture(gesture); return }
        if enclosingTerminalScrollView?.handleParkedSelection(gesture) == true { return }
        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            guard !isMouseCaptured, let surface = surface else { return }

            isSelecting = true
            selectionStartPoint = location

            let pixelPoint = viewToPixelCoordinates(location)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
            sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
            noteTouchSelectionPress(at: location)
            showCaptureMagnifier(at: location)

            triggerHapticFeedback()

            requestFocus(at: location)
            reloadInputViews()

        case .changed:
            guard let surface = surface else { return }
            if isSelecting {
                let pixelPoint = viewToPixelCoordinates(touchSelectionDragPoint(for: location))
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                noteSelectionScrollIndicatorActivity()
                updateCaptureMagnifier(at: location)
            }

        case .ended, .cancelled, .failed:
            if isSelecting, let surface = surface {
                if let releasePoint = touchSelectionReleasePoint(for: location) {
                    let pixelPoint = viewToPixelCoordinates(releasePoint)
                    ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                }
                sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
                hideSelectionMagnifier()
                isSelecting = false
                reloadInputViews()

                // Show edit menu and selection handles if selection was created
                if ghostty_surface_has_selection(surface) {
                    selectionWasTouchInitiated = true
                    presentTransientEditMenu(at: location)
                    syncSelectionHandlesForSurfaceActivity()
                }
            }

            selectionStartPoint = nil
            isSelecting = false

        default:
            break
        }
    }

    /// Handle long press for mouse click during capture mode when scroll mode is enabled
    /// Quick finger movement → scroll (captureScrollPanGesture); hold still → mouse click (this gesture)
    /// Note: Do NOT set fingerDragActive here - the gesture manages the full lifecycle.
    /// Setting fingerDragActive would cause touchesCancelled (from cancelsTouchesInView) to
    /// send a premature mouseUp immediately after mouseDown.
    @objc func handleCaptureLongPress(_ gesture: UILongPressGestureRecognizer) {
        if handleLoupeSecondaryClick(gesture) { return }
        guard isMouseCaptured, isTouchScrollMode else { return }

        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            loupeLongPressGesture = gesture
            cancelMomentumScrolling()
            handleMouseDown(at: location, isRightClick: false)
            triggerHapticFeedback()
            showCaptureMagnifier(at: location)

        case .changed:
            handleMouseMove(at: location)
            updateCaptureMagnifier(at: location)

        case .ended, .cancelled, .failed:
            handleMouseUp(at: location)
            hideSelectionMagnifier()

        default:
            break
        }
    }

    /// Handle two-finger tap for context menu in scroll mode
    @objc func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        #if !targetEnvironment(macCatalyst)
        if let cursor = trackpadCursor, cursor.isShowing {
            if cursor.covers(gesture) { cursor.rightClick() }
            return
        }
        #endif
        guard !isMouseCaptured || isTouchScrollMode else { return }
        presentTransientEditMenu(at: gesture.location(in: self), fullContextMenu: true)
    }

    /// The trackpad cursor's two-finger swipes, which only report that they happened.
    /// One-finger swipes follow the finger in `handleAppTabSwipePan`.
    @objc func handleTabSwipeLeft(_ gesture: UISwipeGestureRecognizer) {
        runSwipe(.left, gesture: gesture)
    }

    @objc func handleTabSwipeRight(_ gesture: UISwipeGestureRecognizer) {
        runSwipe(.right, gesture: gesture)
    }

    private func runSwipe(_ direction: SwipeDirection, gesture: UIGestureRecognizer) {
        let area = swipeStartAreas[ObjectIdentifier(gesture)]
        flashSwipeArea(area, direction: direction, triggered: true)
        performSwipeBinding(direction, area: area)
    }

    /// An action that can't slide with the finger still waits for it to lift, and
    /// dragging back calls it off.
    private func handleActionSwipe(_ direction: SwipeDirection, gesture: UIPanGestureRecognizer) {
        let area = swipeStartAreas[ObjectIdentifier(gesture)]
        let motion = swipeMotion(translation: gesture.translation(in: self).x, velocity: gesture.velocity(in: self).x,
                                 direction: direction, slidesTab: false)
        switch gesture.state {
        case .began:
            followSwipeArea(area, direction: direction, pan: gesture)
        case .changed:
            let isArmed = motion.toward >= 1
            #if !os(visionOS)
            if isArmed, actionSwipe?.isArmed == false { UISelectionFeedbackGenerator().selectionChanged() }
            #endif
            actionSwipe?.isArmed = isArmed
        case .ended:
            actionSwipe = nil
            if motion.commits { performSwipeBinding(direction, area: area) }
        case .cancelled, .failed:
            actionSwipe = nil
        default:
            break
        }
    }

    @objc func handleAppTabSwipePan(_ gesture: UIPanGestureRecognizer) {
        if let actionSwipe { return handleActionSwipe(actionSwipe.direction, gesture: gesture) }
        let direction: SwipeDirection
        if let active = activeAppTabSwipeDirection {
            direction = active
        } else {
            let velocity = gesture.velocity(in: self)
            let translation = gesture.translation(in: self)
            direction = (abs(velocity.x) >= abs(translation.x) ? velocity.x : translation.x) < 0 ? .left : .right
            activeAppTabSwipeDirection = direction
        }

        let normalizedTranslation = normalizedAppTabSwipeTranslation(
            gesture.translation(in: self).x,
            direction: direction
        )
        let velocityX = gesture.velocity(in: self).x
        let preset = appTabSwipePreset(for: direction, gesture: gesture)

        switch gesture.state {
        case .began:
            if !activeAppTabSwipeAccepted {
                activeAppTabSwipeAccepted = requestAppTabSwipeBegin(direction: direction, velocityX: velocityX, preset: preset)
            }
            guard activeAppTabSwipeAccepted else {
                activeAppTabSwipeDirection = nil
                return
            }
            followSwipeArea(swipeStartAreas[ObjectIdentifier(gesture)], direction: direction, pan: gesture)
        case .changed:
            guard activeAppTabSwipeAccepted else { return }
            postAppTabSwipeNotification(.appTabSwipeChanged, direction: direction, translationX: normalizedTranslation, velocityX: velocityX, preset: preset)
        case .ended:
            guard activeAppTabSwipeAccepted else {
                activeAppTabSwipeDirection = nil
                return
            }
            postAppTabSwipeNotification(.appTabSwipeEnded, direction: direction, translationX: normalizedTranslation, velocityX: velocityX)
            activeAppTabSwipeDirection = nil
            activeAppTabSwipeAccepted = false
        case .cancelled, .failed:
            if activeAppTabSwipeAccepted {
                postAppTabSwipeNotification(.appTabSwipeEnded, direction: direction, translationX: 0, velocityX: 0)
            }
            activeAppTabSwipeDirection = nil
            activeAppTabSwipeAccepted = false
        default:
            break
        }
    }

    /// The tab or pane preset bound to `direction` in the area where the touch began.
    func appTabSwipePreset(for direction: SwipeDirection, gesture: UIGestureRecognizer) -> SwipeGesturePreset? {
        interactivePreset(for: SwipeGestureManager.shared.binding(for: direction, area: swipeStartAreas[ObjectIdentifier(gesture)]))
    }

    // normalizedAppTabSwipeTranslation lives on SplitPaneView (shared with
    // non-terminal panes).

    /// Handle two-finger long press to open new connection sheet
    @objc func handleTwoFingerLongPress(_ gesture: UILongPressGestureRecognizer) {
        // A slow pinch moves little enough to pass for a hold.
        guard gesture.state == .began else { return }
        openTabFromTwoFingerPress()
    }

    fileprivate func openTabFromTwoFingerPress() {
        guard !isPinchingFont else { return }
        triggerHapticFeedback()
        NotificationCenter.default.post(name: .newTab, object: self)
    }

    /// Handle pinch gesture for font size adjustment (scroll mode on iOS, touch displays on Mac)
    @objc func handlePinchZoom(_ gesture: UIPinchGestureRecognizer) {
        handleFontPinch(gesture.state, scale: gesture.scale)
    }

    fileprivate func handleFontPinch(_ state: UIGestureRecognizer.State, scale: CGFloat) {
        guard surface != nil, ghosttyApp != nil else { return }

        switch state {
        case .began:
            fontPinch.startSize = displayedFontSize
            fontPinch.anchorScale = scale
            fontPinch.pendingSize = nil
            isPinchingFont = true
            enclosingTerminalScrollView?.beginFontPinch()
            dimensionOverlayHideTask?.cancel()
            hideSelectionHandles(animated: false)
            showDimensionOverlay()
            updateDimensionOverlay()

        case .changed:
            guard scale > 0 else { return }
            fontPinch.pendingSize = fontPinch.size(atScale: scale)
            applyPendingPinchFontSize()

        case .ended, .cancelled, .failed:
            isPinchingFont = false
            scheduleSelectionHandleSync(afterGhosttyAppTick: true)
            enclosingTerminalScrollView?.finishFontPinchIfNeeded()
            settleDimensionOverlay()

        default:
            break
        }
    }

    /// One change at a time, always the latest: each size builds a new glyph
    /// atlas, and gesture events must not queue up behind that.
    private func applyPendingPinchFontSize() {
        guard !fontPinch.isApplying, let size = fontPinch.pendingSize else { return }
        fontPinch.pendingSize = nil
        guard size != displayedFontSize else { return }
        fontPinch.isApplying = true
        setPaneFontSize(size) { [weak self] _ in
            guard let self else { return }
            self.fontPinch.isApplying = false
            self.updateDimensionOverlay()
            self.applyPendingPinchFontSize()
            self.enclosingTerminalScrollView?.finishFontPinchIfNeeded()
        }
    }

    // MARK: - Dimension Overlay

    /// Show the dimension overlay (cols × rows), creating it if needed
    private func showDimensionOverlay() {
        if let host = dimensionOverlayHost {
            // Already exists — just make sure it's visible
            host.view.layer.removeAllAnimations()
            host.view.alpha = 1.0
            return
        }

        let host = UIHostingController(rootView: DimensionOverlayView(
            text: "", onReset: { [weak self] in self?.resetFontSizeFromOverlay() }))
        host.sizingOptions = [.intrinsicContentSize]
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false

        addSubview(host.view)
        // Center in the visible pane, above the band drawn under a glass toolbar.
        let centerY = host.view.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -bottomUnderlap / 2)
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerY,
        ])
        self.dimensionOverlayHost = host
        self.dimensionOverlayCenterY = centerY

        // Animate in (alpha only — scale transforms cause position artifacts)
        host.view.alpha = 0
        UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseOut) {
            host.view.alpha = 1.0
        }
    }

    /// Update the dimension overlay text with current cols × rows
    private func updateDimensionOverlay() {
        guard let size = surfaceSize else { return }
        let cols = size.columns
        let rows = size.rows
        dimensionOverlayHost?.rootView = DimensionOverlayView(
            text: "\(cols) \u{00D7} \(rows)", onReset: { [weak self] in self?.resetFontSizeFromOverlay() })
        dimensionOverlayHost?.view.invalidateIntrinsicContentSize()
    }

    private func resetFontSizeFromOverlay() {
        fontPinch.pendingSize = nil
        resetPaneFontSize()
        settleDimensionOverlay()
    }

    /// Reports the final grid once the last change lands, then hides the overlay.
    private func settleDimensionOverlay() {
        dimensionOverlayHideTask?.cancel()
        dimensionOverlayHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let self else { return }
            self.updatePTYSize()
            self.updateDimensionOverlay()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self.hideDimensionOverlay()
        }
    }

    /// Animate the overlay out and remove it
    private func hideDimensionOverlay() {
        guard let host = dimensionOverlayHost else { return }
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseIn, animations: {
            host.view.alpha = 0
        }, completion: { [weak self] _ in
            host.view.removeFromSuperview()
            self?.dimensionOverlayHost = nil
            self?.dimensionOverlayCenterY = nil
        })
    }

    #if targetEnvironment(macCatalyst)
    @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        if let state = herdrEndpointPane, !state.capturesMouse {
            let location = gesture.location(in: self)
            switch gesture.state {
            case .began:
                requestFocus(at: location)
                isSelecting = true
                state.beginSelection(at: location)
            case .changed: state.drag(to: location)
            case .ended, .cancelled, .failed:
                state.endDrag()
                isSelecting = false
                if gesture.state == .ended, state.hasSelection,
                   SettingsStore.shared.value(Settings.Selection.copyOnSelect) { state.copy() }
            default: break
            }
            return
        }
        guard let surface = surface else { return }

        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            // Always start selection on long press (clears any existing selection)
            isSelecting = true
            selectionStartPoint = location

            // Send mouse press event to start selection
            let pixelPoint = viewToPixelCoordinates(location)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
            sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)

            // Route focus through notification system like handleTap
            requestFocus(at: location)
            reloadInputViews()

        case .ended, .cancelled:
            // End selection and show edit menu based on what happened
            if isSelecting {
                let pixelPoint = viewToPixelCoordinates(location)
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)

                isSelecting = false
                let startPoint = selectionStartPoint
                selectionStartPoint = nil

                // Note: focus was already established in .began, no need to call becomeFirstResponder() again
                reloadInputViews()

                // Show menu if we created a selection OR if it was a stationary press with clipboard content
                let hasSelection = ghostty_surface_has_selection(surface)
                // Non-prompting detection only: deciding whether to show the menu
                // must not pop the iOS paste-permission dialog. Content is read
                // for real only when the user taps Paste.
                let pasteboard = UIPasteboard.general
                let hasClipboard = pasteboard.hasPasteableContentWithoutPrompt
                    || ((attachmentUploadSSHConfig != nil || isRexPane) && pasteboard.numberOfItems > 0)
                let wasStationary = startPoint.map { abs($0.x - location.x) < 10 && abs($0.y - location.y) < 10 } ?? false

                if hasSelection || (wasStationary && hasClipboard) {
                    showEditMenu(at: location)
                }
            }

        case .changed:
            // Update selection as finger moves during long press
            if isSelecting {
                let pixelPoint = viewToPixelCoordinates(location)
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                noteSelectionScrollIndicatorActivity()
            }

        default:
            break
        }
    }
    #endif

    /// Convert view coordinates to pixel coordinates for Ghostty
    func viewToPixelCoordinates(_ point: CGPoint) -> CGPoint {
        // Since we call ghostty_surface_set_content_scale(), Ghostty knows about
        // the scale factor and will apply it internally. So we pass coordinates
        // in points, not pre-scaled pixels.
        return point
    }

    // MARK: - Modifier-Driven Link Refresh

    /// Tracks a hardware modifier edge from GCKeyboard. Command reaches Ghostty
    /// for link hover through `syncLinkHoverCommandKey`: from the held-modifier
    /// setter on iPad, from AppKit's flags-changed events on Mac.
    func handleModifierKeyChange(keyCode: GCKeyCode, pressed: Bool) {
        lastHardwareTextInputTime = ProcessInfo.processInfo.systemUptime
        invalidateWritingAssistance()
        guard surface != nil else { return }

        // A live modifier transition from GCKeyboard means its snapshot is fresh
        // again after any prior app/window deactivation.
        isGCKeyboardModifierStateTrusted = true

        switch keyCode {
        case .leftControl:
            heldControlSide = pressed ? (heldControlSide == .right ? .both : .left) : (heldControlSide == .both ? .right : .none)
        case .rightControl:
            heldControlSide = pressed ? (heldControlSide == .left ? .both : .right) : (heldControlSide == .both ? .left : .none)
        case .leftAlt:
            heldOptionSide = pressed ? (heldOptionSide == .right ? .both : .left) : (heldOptionSide == .both ? .right : .none)
        case .rightAlt:
            heldOptionSide = pressed ? (heldOptionSide == .left ? .both : .right) : (heldOptionSide == .both ? .left : .none)
        default:
            break
        }

        // Read current modifier state from GCKeyboard (most up-to-date source)
        var mods = Ghostty.Input.Mods.none
        #if !os(visionOS)
        if let input = GCKeyboard.coalesced?.keyboardInput {
            let leftCmd = input.button(forKeyCode: .leftGUI)?.isPressed ?? false
            let rightCmd = input.button(forKeyCode: .rightGUI)?.isPressed ?? false
            if leftCmd || rightCmd { mods.insert(.cmd) }
            let leftCtrl = input.button(forKeyCode: .leftControl)?.isPressed ?? false
            let rightCtrl = input.button(forKeyCode: .rightControl)?.isPressed ?? false
            if leftCtrl || rightCtrl {
                mods.insert(.ctrl)
                if rightCtrl && !leftCtrl {
                    mods.insert(.ctrlRight)
                }
            }
            let leftShift = input.button(forKeyCode: .leftShift)?.isPressed ?? false
            let rightShift = input.button(forKeyCode: .rightShift)?.isPressed ?? false
            if leftShift || rightShift { mods.insert(.shift) }
            let leftAlt = input.button(forKeyCode: .leftAlt)?.isPressed ?? false
            let rightAlt = input.button(forKeyCode: .rightAlt)?.isPressed ?? false
            if leftAlt || rightAlt {
                mods.insert(.alt)
                if rightAlt && !leftAlt {
                    mods.insert(.altRight)
                }
            }
        }
        #endif

        // Update heldHardwareModifiers so subsequent hover events have correct state
        heldHardwareModifiers = logicalMouseModifiers(mods)
    }

    func logicalMouseModifiers(_ physical: Ghostty.Input.Mods) -> Ghostty.Input.Mods {
        guard ModTapManager.shared.swapsCommandOption else { return physical }
        var logical = physical
        if physical.contains(.cmdRight) != physical.contains(.altRight) {
            logical.formSymmetricDifference([.cmdRight, .altRight])
        }
        if physical.contains(.cmd) != physical.contains(.alt) {
            logical.formSymmetricDifference([.cmd, .alt])
        }
        return logical
    }

    // MARK: - Link Probing

    /// Query current keyboard modifier state for pointer events.
    /// On Catalyst, reads from CGEvent; on iPad, uses tracked hardware modifiers.
    func currentMouseMods() -> ghostty_input_mods_e {
        #if targetEnvironment(macCatalyst)
        var mods = Ghostty.Input.Mods.none
        if let flags = CGEvent(source: nil)?.flags {
            if flags.contains(.maskCommand) { mods.insert(.cmd) }
            if flags.contains(.maskControl) { mods.insert(.ctrl) }
            if flags.contains(.maskShift) { mods.insert(.shift) }
            if flags.contains(.maskAlternate) { mods.insert(.alt) }
        }
        return logicalMouseModifiers(mods).cMods
        #else
        return heldHardwareModifiers.cMods
        #endif
    }

    /// Probe Ghostty for a hyperlink at the given view coordinate.
    /// Sends mouse_pos with super modifier to trigger link detection,
    /// reads the synchronously-stored URL, then resets modifier state.
    func probeForLink(at point: CGPoint) -> String? {
        guard let surface = surface else { return nil }
        let pixelPoint = viewToPixelCoordinates(point)
        lastProbedLinkURL = nil
        // Reset Ghostty's link_point dedup state by moving to a different grid
        // position first. Regular mouse hover/movement already sends mouse_pos
        // as the cursor tracks to this cell, setting link_point. Without this
        // nudge, the dedup check in Surface.zig cursorPosCallback sees
        // (over_link=false, link_point==pos_vp) and skips link detection.
        ghostty_surface_mouse_pos(surface, 0, 0, Ghostty.Input.Mods.none.cMods)
        // Probe: super modifier triggers link detection in Surface.zig linkAtPos()
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.cmd.cMods)
        let url = lastProbedLinkURL
        // Reset: clear modifier so link underline/cursor doesn't persist
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
        return url
    }
}

// MARK: - Copy/Paste

extension Ghostty.TerminalView {

    /// Rapid tab navigation defers first responder transfer. Resolve the
    /// destination synchronously before consuming shortcuts or reading data.
    /// A non-terminal destination must never fall back to the old session.
    private func settledEditTarget() -> Ghostty.TerminalView? {
        guard let tabs = TerminalWindowRegistry.tabsModel(for: windowId), tabs.isRapidTabSwitching else { return self }
        tabs.flushRapidTabSwitchIfNeeded()
        guard let target = tabs.selectedTab?.focusedTerminal,
              !target.coversGatewayShell, !target.gatewayDialogOwnsKeyboard else { return nil }
        return target
    }

    override func copy(_ sender: Any?) {
        guard let target = settledEditTarget() else { return }
        if target !== self { target.copy(sender); return }
        if consumeEditShortcut(sender) { return }
        if let state = herdrEndpointPane { state.copy(); return }
        guard let surface = surface else { return }

        // Check if there's a selection
        guard ghostty_surface_has_selection(surface) else {
            Ghostty.logger.info("No selection to copy")
            return
        }

        // Read the selection
        var textStruct = ghostty_text_s()
        ghostty_surface_read_selection(surface, &textStruct)

        // Check if we got valid text
        guard textStruct.text_len > 0, let textPtr = textStruct.text else {
            Ghostty.logger.info("No text in selection")
            return
        }
        defer { ghostty_surface_free_text(surface, &textStruct) }

        // Copy to clipboard
        let data = Data(bytes: textPtr, count: Int(textStruct.text_len))
        if let string = String(data: data, encoding: .utf8) {
            UIPasteboard.general.string = string
            ClipboardHistoryManager.shared.record(string, source: .explicitCopy)
            Ghostty.logger.info("Copied \(string.count) characters to clipboard")
        }
    }

    override func paste(_ sender: Any?) {
        guard let target = settledEditTarget() else {
            pasteIsLate = true
            return
        }
        if target !== self {
            target.paste(sender)
            pasteIsLate = target.pasteIsLate
            return
        }
        pasteIsLate = false
        if consumeEditShortcut(sender) { return }
        // Keep the standard responder-chain paste synchronous. iOS recognizes
        // this direct read as part of the user-invoked paste action; asking the
        // pasteboard for item providers here can lose that association.
        pasteContents(of: .general)
    }

    func pasteContents(of pasteboard: UIPasteboard) {
        func insert(_ text: String) {
            if !insertPastedText(text) { pasteIsLate = true }
        }

        // SSH paste must inspect providers before choosing a textual URL. A
        // copied PDF commonly advertises both public.pdf and public.file-url;
        // the provider path preserves attachment-first upload semantics. A Rex
        // pane sends any file it is pasted the same way. Providers load
        // asynchronously, so text and links take the direct read below: a
        // Return sent right after them must not arrive first.
        if attachmentUploadSSHConfig != nil || isRexPane, !pasteboard.holdsOnlyTextOrLinks {
            let itemProviders = pasteboard.itemProviders
            if !itemProviders.isEmpty {
                paste(itemProviders: itemProviders)
                return
            }
        }

        #if targetEnvironment(macCatalyst)
        // Catalyst's `.string` bridge may synthesize HTML/RTF bytes for rich-
        // only content. Keep the strict UTI reader used before this refactor.
        do {
            if let text = try pasteboard.getOpinionatedStringContents(), !text.isEmpty {
                insert(text)
                return
            }
        } catch {
            rejectShellInsertion()
            return
        }
        paste(itemProviders: pasteboard.itemProviders)
        #else
        // Choose the representation with detection-only properties, then do
        // exactly one content read while the Command-V intent is active. The
        // old opinionated reader queried URLs and then raw items, which could
        // turn the latter access into a separately authorized pasteboard read.
        if pasteboard.hasURLs, let urls = pasteboard.urls, !urls.isEmpty {
            do {
                insert(try Ghostty.Shell.pasteText(for: urls))
            } catch {
                rejectShellInsertion()
            }
            return
        }

        if pasteboard.hasStrings, let text = pasteboard.string, !text.isEmpty {
            insert(text)
            return
        }

        // Covers non-text attachments such as PDFs.
        paste(itemProviders: pasteboard.itemProviders)
        #endif
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        // Let UIKit validate object-backed identifiers such as
        // `com.apple.uikit.image`. Those identifiers are part of UIImage's
        // paste configuration on Catalyst but do not conform to public.image.
        if super.canPaste(itemProviders) { return true }
        if isRexPane, RexIncomingFiles.carriesFiles(itemProviders) { return true }

        let acceptsText = itemProviders.contains { provider in
            provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }
        if acceptsText { return true }

        return itemProviders.contains { provider in
            provider.canLoadObject(ofClass: UIImage.self)
                || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
        }
    }

    override func paste(itemProviders: [NSItemProvider]) {
        // Providers either load asynchronously or cannot be pasted at all.
        // Neither outcome lets a custom key safely send the next step.
        pasteIsLate = true
        guard let target = settledEditTarget() else { return }
        if target !== self { target.paste(itemProviders: itemProviders); return }
        guard !itemProviders.isEmpty, canPaste(itemProviders) else { return }

        let typeSummary = itemProviders
            .map { $0.registeredTypeIdentifiers.joined(separator: "|") }
            .joined(separator: " ; ")
        Ghostty.logger.info("paste(itemProviders:) offered types: \(typeSummary)")

        // A Rex pane sends files to its terminal's machine through the server.
        if isRexPane, RexIncomingFiles.carriesFiles(itemProviders) {
            rexSendFiles(from: itemProviders, origin: .paste)
            return
        }

        let containsAttachments = itemProviders.contains {
            $0.canLoadObject(ofClass: UIImage.self)
                || $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
        }

        // Match the existing terminal-paste preference order: attachments for
        // SSH sessions, URLs/file URLs, then plain text.
        if let sshConfig = attachmentUploadSSHConfig,
           containsAttachments {
            PasteAttachmentDetector.load(from: itemProviders) { [weak self] items in
                guard let self else { return }
                if !items.isEmpty {
                    self.showAttachmentUploadSheet(attachments: items, sshConfig: sshConfig)
                } else {
                    self.loadTextPaste(
                        from: itemProviders,
                        excludingAttachmentProviderURLs: true
                    )
                }
            }
            return
        }

        // Preserve Finder/file paste semantics for local terminals: use an
        // existing URL when the provider offers one. Continuity Camera items
        // normally have no usable URL and fall back to materializing their
        // image/PDF data in our temporary directory.
        if containsAttachments {
            guard canMaterializeAttachmentsLocally else {
                pasteUsableRemoteRepresentationOrShowAttachmentAlert(from: itemProviders)
                return
            }
            let urlProviders = itemProviders.filter {
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    || $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            }
            if !urlProviders.isEmpty {
                loadPastedURLs(from: urlProviders) { [weak self] text in
                    guard let self else { return }
                    if let text, !text.isEmpty {
                        _ = self.insertPastedText(text)
                    } else {
                        self.loadLocalPastedAttachments(from: itemProviders)
                    }
                }
            } else {
                loadLocalPastedAttachments(from: itemProviders)
            }
            return
        }

        loadTextPaste(from: itemProviders)
    }

    /// Remote backends without an upload transport cannot use local attachment
    /// paths, but a mixed provider may still contain independently useful
    /// content. Preserve a web URL or plain text before rejecting the image.
    func pasteUsableRemoteRepresentationOrShowAttachmentAlert(
        from providers: [NSItemProvider],
        escapingURLs: Bool = false
    ) {
        let urlProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }

        func tryPlainText() {
            self.loadPastedPlainText(from: providers) { [weak self] inserted in
                guard let self, !inserted else { return }
                self.showUnsupportedRemoteAttachmentAlert()
            }
        }

        guard !urlProviders.isEmpty else {
            tryPlainText()
            return
        }

        loadPastedNonFileURLs(from: urlProviders, escapingURLs: escapingURLs) { [weak self] text in
            guard let self else { return }
            if let text, !text.isEmpty, self.insertPastedText(text) {
                return
            }
            tryPlainText()
        }
    }

    private func loadLocalPastedAttachments(from providers: [NSItemProvider]) {
        PasteAttachmentDetector.load(from: providers) { [weak self] attachments in
            guard let self else { return }
            guard !attachments.isEmpty else {
                self.loadPastedPlainText(from: providers)
                return
            }
            self.materializeLocalPastedAttachments(attachments)
        }
    }

    func rejectShellInsertion() {
        // Cmd-V may be followed by Return in a custom key. Stop that sequence
        // synchronously, even when there is no presenter for the alert.
        pasteIsLate = true
        guard let presenter = window?.rootViewController?.topmostPresented,
              !(presenter is UIAlertController) else { return }
        let alert = UIAlertController(
            title: String(localized: "Can’t Insert Text"),
            message: Ghostty.Shell.InsertionError().errorDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        presenter.present(alert, animated: true)
    }

    /// Build all arguments before inserting any, including for multi-file drops.
    func escapedShellPaths(_ paths: [String], format: PasteInsertFormat = .pathOnly) -> String? {
        do {
            return try paths.map { format.format(try Ghostty.Shell.escape($0)) }.joined(separator: " ")
        } catch {
            rejectShellInsertion()
            return nil
        }
    }

    private func showUnsupportedRemoteAttachmentAlert() {
        Ghostty.logger.warning(
            "Ignoring attachment for unsupported remote session: \(self.connectionConfig.lifecycleDebugKind)"
        )
        guard let presenter = self.findPresenterViewController(),
              presenter.presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: String(localized: "Attachment Upload Unavailable"),
            message: String(localized: "This remote session does not support uploading attachments."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        presenter.present(alert, animated: true)
    }

    /// `then` runs after dismissal, so a partial drop can continue with the
    /// attachments that fit.
    func showOversizedDropAlert(then continuation: @escaping () -> Void = {}) {
        guard let presenter = self.findPresenterViewController(),
              presenter.presentedViewController == nil else {
            continuation()
            return
        }
        let alert = UIAlertController(
            title: String(localized: "Attachment Too Large"),
            message: String(localized: "Dropped images and PDFs can be up to 250 MB each, and 500 MB in total. Larger files were skipped."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in continuation() })
        presenter.present(alert, animated: true)
    }

    func materializeLocalPastedAttachments(_ attachments: [PasteAttachment]) {
        let temporaryDirectory = FileManager.default.temporaryDirectory

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let urls = attachments.compactMap { attachment -> URL? in
                guard !attachment.data.isEmpty else { return nil }
                let url = temporaryDirectory.appendingPathComponent(attachment.suggestedName)
                do {
                    try attachment.data.write(to: url, options: .atomic)
                    return url
                } catch {
                    Ghostty.logger.warning("Failed to materialize pasted attachment: \(error.localizedDescription)")
                    return nil
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, !urls.isEmpty else { return }
                guard let text = self.escapedShellPaths(urls.map(\.path)) else { return }
                _ = self.insertPastedText(text, recordHistory: false)
            }
        }
    }

    private func loadTextPaste(
        from itemProviders: [NSItemProvider],
        excludingAttachmentProviderURLs: Bool = false
    ) {
        let urlProviders = itemProviders.filter {
            let hasURL = $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            guard hasURL else { return false }
            guard excludingAttachmentProviderURLs else { return true }
            return !$0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                && !$0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
        }
        if !urlProviders.isEmpty {
            loadPastedURLs(from: urlProviders) { [weak self] text in
                guard let self else { return }
                if let text, !text.isEmpty {
                    _ = self.insertPastedText(text)
                } else {
                    self.loadPastedPlainText(from: itemProviders)
                }
            }
            return
        }

        loadPastedPlainText(from: itemProviders)
    }

    private func loadPastedURLs(
        from providers: [NSItemProvider],
        completion: @escaping (String?) -> Void
    ) {
        let group = DispatchGroup()
        let lock = NSLock()
        var values = Array<URL?>(repeating: nil, count: providers.count)

        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                defer { group.leave() }
                guard error == nil, let url else { return }
                lock.lock()
                values[index] = url
                lock.unlock()
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.finishPastedURLs(values.compactMap { $0 }, completion: completion)
        }
    }

    private func loadPastedNonFileURLs(
        from providers: [NSItemProvider],
        escapingURLs: Bool,
        completion: @escaping (String?) -> Void
    ) {
        let group = DispatchGroup()
        let lock = NSLock()
        var values = Array<URL?>(repeating: nil, count: providers.count)

        for (index, provider) in providers.enumerated() {
            group.enter()
            loadPastedNonFileURL(from: provider) { url in
                defer { group.leave() }
                guard let url else { return }
                lock.lock()
                values[index] = url
                lock.unlock()
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.finishPastedURLs(values.compactMap { $0 }, escapingURLs: escapingURLs, completion: completion)
        }
    }

    private func finishPastedURLs(
        _ urls: [URL], escapingURLs: Bool = false, completion: (String?) -> Void
    ) {
        do {
            let text = try Ghostty.Shell.pasteText(for: urls, escapingURLs: escapingURLs)
            completion(text.isEmpty ? nil : text)
        } catch {
            // A nil completion would retry the rejected selection as raw text
            // or materialize its attachments. Stop this paste here instead.
            rejectShellInsertion()
        }
    }

    // NSItemProvider invokes its callbacks off the main actor. This helper and
    // its local URL/fallback functions only process provider data, never UI.
    private nonisolated func loadPastedNonFileURL(
        from provider: NSItemProvider,
        completion: @escaping (URL?) -> Void
    ) {
        func usableURL(from item: Any?) -> URL? {
            let url: URL?
            if let value = item as? URL {
                url = value
            } else if let value = item as? String {
                url = URL(string: value)
            } else if let value = item as? Data {
                url = URL(dataRepresentation: value, relativeTo: nil)
            } else {
                url = nil
            }
            guard let url, !url.isFileURL, url.scheme != nil else { return nil }
            return url
        }

        func loadItemFallback() {
            provider.loadItem(
                forTypeIdentifier: UTType.url.identifier,
                options: nil
            ) { item, _ in
                completion(usableURL(from: item))
            }
        }

        guard provider.canLoadObject(ofClass: URL.self) else {
            loadItemFallback()
            return
        }
        _ = provider.loadObject(ofClass: URL.self) { url, error in
            if error == nil, let url = usableURL(from: url) {
                completion(url)
            } else {
                loadItemFallback()
            }
        }
    }

    private func loadPastedPlainText(
        from providers: [NSItemProvider],
        completion: ((Bool) -> Void)? = nil
    ) {
        let preferredTypes = [
            UTType.utf8PlainText.identifier,
            UTType.utf16PlainText.identifier,
            UTType.utf16ExternalPlainText.identifier,
            UTType.plainText.identifier,
        ]
        var candidates: [(provider: NSItemProvider, typeIdentifier: String)] = []

        for provider in providers {
            let registeredTypes = provider.registeredTypeIdentifiers

            // Preserve the strict reader's representation preference for each
            // pasteboard item before considering other plain-text subtypes.
            for identifier in preferredTypes where registeredTypes.contains(identifier) {
                candidates.append((provider, identifier))
            }
            for identifier in registeredTypes
            where !preferredTypes.contains(identifier)
                && UTType(identifier)?.conforms(to: .plainText) == true {
                candidates.append((provider, identifier))
            }
        }

        loadPastedPlainText(candidates: candidates, at: 0, completion: completion)
    }

    private func loadPastedPlainText(
        candidates: [(provider: NSItemProvider, typeIdentifier: String)],
        at index: Int,
        completion: ((Bool) -> Void)?
    ) {
        guard index < candidates.count else {
            completion?(false)
            return
        }
        let candidate = candidates[index]
        // Item providers call back on a background queue. Holding the view only
        // weakly there means those callbacks can never deallocate it off-main.
        let target = WeakPasteTarget(view: self)

        func tryNextCandidate() {
            DispatchQueue.main.async {
                guard let view = target.view else {
                    completion?(false)
                    return
                }
                view.loadPastedPlainText(
                    candidates: candidates,
                    at: index + 1,
                    completion: completion
                )
            }
        }

        func finish(with text: String?) {
            guard let text, !text.isEmpty else {
                tryNextCandidate()
                return
            }
            DispatchQueue.main.async {
                guard let view = target.view else {
                    completion?(false)
                    return
                }
                let inserted = view.insertPastedText(text)
                completion?(inserted)
            }
        }

        candidate.provider.loadDataRepresentation(
            forTypeIdentifier: candidate.typeIdentifier
        ) { data, _ in
            DispatchQueue.main.async {
                guard target.view != nil else { return }
                if let data,
                   let text = Self.decodePastedText(
                       data,
                       typeIdentifier: candidate.typeIdentifier
                   ),
                   !text.isEmpty {
                    finish(with: text)
                    return
                }

                // Some providers vend an NSString through loadItem but do not
                // supply a data representation. Try that representation before
                // advancing to the next type or provider.
                candidate.provider.loadItem(
                    forTypeIdentifier: candidate.typeIdentifier,
                    options: nil
                ) { item, _ in
                    DispatchQueue.main.async {
                        if let text = item as? String {
                            finish(with: text)
                        } else if let string = item as? NSString {
                            finish(with: String(string))
                        } else if let data = item as? Data {
                            finish(with: Self.decodePastedText(
                                data,
                                typeIdentifier: candidate.typeIdentifier
                            ))
                        } else {
                            tryNextCandidate()
                        }
                    }
                }
            }
        }
    }

    private nonisolated struct WeakPasteTarget: Sendable {
        weak var view: Ghostty.TerminalView?
    }

    private static func decodePastedText(_ data: Data, typeIdentifier: String) -> String? {
        if typeIdentifier == UTType.utf16PlainText.identifier {
            return String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .utf16LittleEndian)
                ?? String(data: data, encoding: .utf16BigEndian)
                ?? String(data: data, encoding: .utf8)
        }
        if typeIdentifier == UTType.utf16ExternalPlainText.identifier {
            return String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .utf16BigEndian)
                ?? String(data: data, encoding: .utf16LittleEndian)
                ?? String(data: data, encoding: .utf8)
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .utf16LittleEndian)
            ?? String(data: data, encoding: .utf16BigEndian)
    }

    /// Insert already-authorized paste content without temporarily replacing
    /// the system pasteboard. Ghostty treats surface text as paste input and
    /// applies bracketed-paste markers when the running program requests them.
    @discardableResult
    func insertPastedText(_ text: String, recordHistory: Bool = true) -> Bool {
        // A gateway card hides the shell; text must not run there unseen.
        guard !coversGatewayShell else { return false }
        noteUserInput()
        invalidateWritingAssistance(resetDocument: true)
        guard let surface, !ghostty_surface_input_suppressed(surface), !text.isEmpty else { return false }

        if recordHistory {
            ClipboardHistoryManager.shared.record(text, source: .paste)
        }
        if let state = herdrEndpointPane {
            emitAfterDictation { _ in state.sendText(text, paste: true) }
            NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
            return true
        }
        emitAfterDictation { view in
            guard let surface = view.surface else { return }
            if let pane = view.session as? RexPaneSession,
               RexController.controller(for: view)?.paste(text, from: pane) == true { return }
            // Ghostty hands a Rex pane's paste back later; typed bytes don't wait for it.
            if view.isRexPane { view.pasteIsLate = true }
            text.withCString { ptr in
                ghostty_surface_text(surface, ptr, UInt(text.utf8.count))
            }
        }
        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
        return true
    }

    override func selectAll(_ sender: Any?) {
        guard let target = settledEditTarget() else { return }
        if target !== self { target.selectAll(sender); return }
        if consumeEditShortcut(sender) { return }
        // Use Ghostty's select_all binding action
        _ = performAction("select_all")
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let enabled = canPerformFloatingAction(action) { return enabled }
        if action == #selector(menuChoosePaneToSwap(_:)) {
            return enclosingSplitHost?.canChoosePaneToSwap == true
        }
        if action == #selector(menuChoosePaneToZoom(_:)) {
            return enclosingSplitHost?.canChoosePaneToZoom == true
        }
        if coversGatewayShell,
           [#selector(copy(_:)), #selector(paste(_:)), #selector(selectAll(_:))].contains(action) {
            return false
        }
        if action == #selector(copy(_:)) {
            return hasTerminalTextSelection
        }
        if action == #selector(paste(_:)) {
            // Use non-prompting detection APIs here. UIKit re-validates this on
            // every app foreground while the terminal is first responder, so
            // reading actual pasteboard content (hasPasteableContent) would pop
            // the iOS paste-permission dialog on every app switch. The real
            // content read happens later in paste(_:), when the user invokes it.
            if UIPasteboard.general.hasPasteableContentWithoutPrompt { return true }
            // There is no prompt-free hasPDF predicate. The metadata-only item
            // count keeps empty pasteboards disabled while allowing image/PDF
            // content without reading provider types during menu validation.
            return UIPasteboard.general.numberOfItems > 0
        }
        if action == #selector(selectAll(_:)) {
            return surface != nil
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Show context menu at the specified location
    /// Note: UIContextMenuInteraction doesn't support programmatic presentation.
    /// The menu shows automatically on long-press (iOS) or right-click (Catalyst).
    /// This method is kept for backward compatibility but is no longer needed.
    func showEditMenu(at point: CGPoint) {
        // UIContextMenuInteraction handles menu presentation automatically
        // on long-press (iOS) or right-click (Mac Catalyst)
    }

    /// Reset the terminal (clear scrollback and reset state)
    @objc func resetTerminal(_ sender: Any?) {
        _ = performAction("reset")
    }

    /// Prompt user to change the terminal title
    @objc func promptChangeTitle(_ sender: Any?) {
        if let binding = herdrPaneBinding, let controller = HerdrController.controller(forGateway: binding.gatewayUUID) {
            controller.showWorkspaceOverview(action: .init(kind: .renamePane, targetID: binding.paneId))
            return
        }
        let alert = UIAlertController(
            title: "Change Terminal Title",
            message: "Leave blank to restore the default.",
            preferredStyle: .alert
        )

        alert.addTextField { [weak self] textField in
            guard let self else {
                textField.placeholder = "Terminal title"
                return
            }
            let currentTitle = self.title
            if currentTitle.isEmpty || currentTitle == "ghostty" {
                switch self.connectionConfig {
                case .local:
                    textField.text = nil
                default:
                    textField.text = self.connectionConfig.displayName
                }
            } else {
                textField.text = currentTitle
            }
            textField.placeholder = "Terminal title"
        }

        let okAction = UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let newTitle = alert.textFields?.first?.text ?? ""
            // A Rex window's name lives on its server; blank restores its default.
            if let controller = RexController.controller(for: self), controller.requestRenameWindow(of: self, to: newTitle) {
                return
            }
            if newTitle.isEmpty {
                // Empty means restore default - use the session-provided title
                // or a default placeholder
                if let sessionTitle = self.sessionProvidedTitle, !sessionTitle.isEmpty {
                    self.title = sessionTitle
                } else {
                    self.title = "Terminal"
                }
                self.userOverrideTitle = nil
            } else {
                // Set user-specified title
                self.title = newTitle
                self.userOverrideTitle = newTitle
            }
        }

        let cancelAction = UIAlertAction(title: "Cancel", style: .cancel)

        alert.addAction(okAction)
        alert.addAction(cancelAction)

        // Find the presenting view controller
        if let windowScene = self.window?.windowScene,
           let rootViewController = windowScene.windows.first?.rootViewController {
            var presenter = rootViewController
            while let presented = presenter.presentedViewController {
                presenter = presented
            }
            presenter.present(alert, animated: true)
        }
    }
}

// MARK: - Terminal I/O

extension Ghostty.TerminalView {

    /// Every input path calls this first; dictation's own delivery doesn't count.
    /// A key release passes `endsOneShotKeyboard: false`: it may belong to a
    /// press made before the one-shot keyboard opened.
    func noteUserInput(endsOneShotKeyboard: Bool = true) {
        if endsOneShotKeyboard, let model = revealedGatewayModel {
            revealedGatewayModel = nil
            model.userDidInteractWithGateway(tabID: containingTabID)
        }
        guard !dictationDelivering else { return }
        userInputGeneration &+= 1
        if endsOneShotKeyboard {
            // The keyboard is another window, so UIKit leaves the menu up.
            selectionMenuTarget = nil
            editMenuInteraction?.dismissMenu()
            noteOneShotKeyboardInput()
            // Suppress mouse-captured output coalescing for EVERY input path,
            // including Ghostty-encoded keys (arrows, Enter, Tab, Backspace,
            // Ctrl-*, Alt-*, Escape, Kitty protocol) that bypass sendUserInput.
            noteUserInputForOutputCoalescing()
        }
    }

    /// The input a one-shot keyboard waits for. Deferred so the input views
    /// don't reload inside UIKit's text delivery.
    func noteOneShotKeyboardInput() {
        guard keyboardAccessoryController?.hideIntent.isOneShot == true else { return }
        Task { @MainActor [weak self] in self?.keyboardAccessoryController?.finishOneShotKeyboard() }
    }

    #if !targetEnvironment(macCatalyst)
    /// Local-shell Ctrl-C bypasses the terminal input path.
    func interruptLocalShell(_ session: LocalShellSession) {
        noteOneShotKeyboardInput()
        // The shell drops the line being typed.
        invalidateWritingAssistance(resetDocument: true)
        clearSelectionForTyping()
        session.interrupt()
    }
    #endif

    /// Sends now, or behind a delayed dictation Return so it keeps both its
    /// order and its gap from the dictated text.
    func emitAfterDictation(_ work: @escaping @MainActor (Ghostty.TerminalView) -> Void) {
        guard dictationDrainTask != nil, !dictationDelivering else { return work(self) }
        dictationPending.append((false, work))
    }

    /// Sends user input to the appropriate destination based on platform
    func sendUserInput(_ data: Data, documentMutation: TerminalCorrectionContext.Mutation? = nil) {
        noteUserInput()
        // herdr gateway: lone ESC detaches; anything else typed at the covered
        // shell is dropped rather than landing in a pane the user cannot see.
        if coversGatewayShell {
            if data.count == 1, data.first == 0x1b { detachHerdrGatewayIfCovered() }
            return
        }
        // Input and UIKit document mutations are serialized on the main actor.
        // Rendering output is not an edit to an application's logical input.
        if let documentMutation {
            if case .invalidate = documentMutation {
                // Unlike a UIKit source transition, this mutation accompanies
                // real terminal bytes (for example an arrow/control sequence).
                endDictationSession()
                if unattributedInputLosesCaret { invalidateWritingAssistance(resetDocument: true) }
            }
            if case .correction(let replacement) = documentMutation {
                guard replacement.generation == correctionContext.generation,
                      replacement.payload == data else {
                    invalidateWritingAssistance()
                    return
                }
            }
            guard mutateInputDocument(documentMutation) else {
                invalidateWritingAssistance()
                return
            }
        } else {
            // Unattributed bytes moved the application's input; no rewrite
            // authority survives them.
            endDictationSession()
            invalidateWritingAssistance(resetDocument: unattributedInputLosesCaret)
        }
        emitAfterDictation { $0.forwardUserInput(data) }
    }

    /// Another input path moved the cursor or changed the line. A caret tracked
    /// mid-line no longer matches the shell's, and a third-party keyboard deletes
    /// by the text it reads back. Forget the text instead of editing it wrong.
    var unattributedInputLosesCaret: Bool {
        (correctionContext.textAfterCaretUTF16Count > 0 || isLikelyThirdPartyKeyboard) && !isSendingKeyboardExtensionCaretMove
    }

    private func forwardUserInput(_ data: Data) {
        // Raw/synthesized Escape sources do not all pass through UIKit's key
        // handlers. Keep this final input boundary as the cross-platform safety
        // net, before typing state, tmux detach, or terminal forwarding.
        if data.count == 1, data.first == 0x1B, dismissSessionDiscoveryIfPresented() {
            return
        }

        // tmux -CC gateway: a lone ESC delivered to the gateway view means the
        // user is on the gateway and wants out of control mode. Detach instead of
        // forwarding the raw ESC to tmux. This is the convergence point for every
        // ESC source — hardware key paths (pressesBegan / handleEscapeKey) and the
        // on-screen toolbar Esc key all funnel through here — so it catches what
        // the per-platform key handlers miss. Only the gateway view has a
        // controller, so panes/normal terminals are unaffected.
        if data.count == 1, data.first == 0x1b, (tmuxController?.isActive == true || isTmuxGatewaySurfaceActive) {
            sendTmuxDetach()
            return
        }
        if let surface, ghostty_surface_input_suppressed(surface) {
            return
        }
        // Normal typing already suppressed output coalescing in `noteUserInput()`;
        // only dictation delivery bypasses `noteUserInput()` and still needs it here.
        if dictationDelivering {
            noteUserInputForOutputCoalescing()
        }
        if isRexPane, takeRexBoundInput(data) {
            // The key never reaches the application's input line.
            invalidateWritingAssistance()
            return
        }
        // Track that user has typed (for tmux discovery overlay)
        if !hasUserTyped { hasUserTyped = true }
        // Sessions (SSH or local shell) handle their own I/O. A tmux control
        // mode pane has no session, so route its input to the surface, whose
        // tmux backend emits `send-keys`.
        noteTypingPredictionInput(data)
        clearSelectionForTyping(isEscape: data.count == 1 && data.first == 0x1b)
        if let session = session {
            session.sendInput(data)
        } else {
            sendInputToPaneSurface(data)
        }
    }

    /// Ghostty clears the selection for the keys it encodes. Bytes sent around
    /// its encoder ask for the same.
    func clearSelectionForTyping(isEscape: Bool = false) {
        guard let surface else { return }
        ghostty_surface_clear_selection_for_typing(surface, isEscape)
    }

    /// Send already-encoded input bytes to a tmux control-mode pane surface
    /// (which has no `session`). Routes through `ghostty_surface_send_input` so
    /// the bytes reach tmux verbatim as `send-keys`, bypassing the clipboard-
    /// paste path (`ghostty_surface_text` → `completeClipboardPaste`) that frames
    /// in bracketed paste and applies paste-protection filtering — which silently
    /// drops or corrupts control keys like backspace (`0x7f`), arrows, and Ctrl-*.
    /// The apprt has already encoded the key event into terminal bytes, so no
    /// re-encoding is needed; they are relayed as-is.
    private func sendInputToPaneSurface(_ data: Data) {
        guard let surface = surface, !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            ghostty_surface_send_input(
                surface,
                base.assumingMemoryBound(to: CChar.self),
                UInt(data.count))
        }
    }

    /// Sends composed text from the compose overlay to the terminal
    func sendComposedText(_ text: String) {
        commitKoreanCompositionIfNeeded(external: true)
        guard let data = text.data(using: .utf8) else { return }
        NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
        sendUserInput(data)
    }

    func handleSessionOutput(data: Data) {
        // Note: For CatalystLocalShellSession, output is now written directly
        // via thread-safe callbacks. This path is used for other session types.
        if shouldUseOutputCoalescer && isMouseCaptured {
            outputPipeline.enqueueCoalescedOutput(data)
        } else {
            writeSessionOutputToGhostty(data: data)
        }
    }

    func handleSessionOutput(string: String) {
        let data = Data(string.utf8)
        if shouldUseOutputCoalescer && isMouseCaptured {
            outputPipeline.enqueueCoalescedOutput(data)
        } else {
            writeSessionOutputToGhostty(data: data)
        }
    }

    func writeToGhostty(data: Data) {
        // Write raw bytes to the buffered writer.
        // The buffered writer handles backpressure by buffering data when the
        // pipe is full, preventing data loss during heavy I/O from apps like zellij.
        outputPipeline.writeDirect(data)
    }

    func writeToGhostty(string: String) {
        // Convert string to UTF-8 and write via buffered writer
        outputPipeline.writeDirect(string)
    }

    func writeSessionOutputToGhostty(data: Data) {
        outputPipeline.writeSessionOutput(data)
    }

    func triggerHapticFeedback() {
#if !os(visionOS)
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
#endif
    }
}

// MARK: - Attachment Upload

extension Ghostty.TerminalView {

    /// The SSHConfig an attachment (image/file) pasted or dropped onto THIS view
    /// should upload to, or nil when the effective host is purely local.
    ///
    /// A normal SSH/Mosh/Trzsz tab returns its own connection. A tmux -CC PANE is
    /// created with `connectionConfig: .local()` and no `session` (it is a
    /// stateless renderer; input is relayed to the gateway as `send-keys`), so its
    /// own config never yields a host. For a pane we resolve the GATEWAY terminal
    /// behind the control-mode session — reachable via `tmuxPaneBinding.parentSurface`
    /// (the gateway's surface) using `ghostty_surface_userdata`, the same
    /// `Unmanaged…takeUnretainedValue` round-trip the reconcile handler uses — and
    /// return its effective remote config. This makes paste/drop upload to the host
    /// the tmux session actually runs on, matching plain `tmux` over SSH. A live
    /// pane implies a live gateway, so the synchronous main-actor lookup is safe.
    ///
    /// nil when the gateway is purely local (a local shell, or a local tmux -CC
    /// server with no embedded remote); callers then fall back to local insertion.
    var attachmentUploadSSHConfig: SSHConfig? {
        if let cfg = connectionConfig.sshConfigForHistory { return cfg }
        // `parentSurface` is a raw, unretained pointer captured at bind time. It
        // can dangle after the gateway is torn down: scene/window teardown frees
        // the gateway surface but leaves this pane binding intact, and the gateway
        // view's `cleanup()` ends neither its `TmuxController` nor `isActive` — so
        // a `ghostty_surface_userdata(parentSurface)` round-trip (use-after-free)
        // OR a `controller.isActive` gate is unsafe (an active controller can
        // outlive its freed owner surface). This getter is especially exposed
        // because UIKit calls it autonomously (canPerformAction / image-paste
        // support checks) DURING teardown — the reported crash: the freed-pointer
        // read faulted, ios_system's signal handler pthread_exit'd the main
        // thread, and a UIKit keyboard fence assertion then aborted.
        //
        // Resolve the gateway through the app's surface->delegate registry, which
        // is keyed by pointer VALUE (never dereferences the surface), holds the
        // view WEAKLY, and is cleared synchronously in `cleanup()` before the
        // free. It yields the live gateway view or nil, never a freed object, and
        // touches no C surface at all. Then confirm identity: the freed gateway's
        // address could have been reused by an UNRELATED surface (ABA), so verify
        // the resolved view is the same gateway by its stable `uuid` captured at
        // bind time — otherwise we could resolve (and upload to) the wrong host.
        // (id=tmux-stale-parent-surface)
        if let binding = tmuxPaneBinding {
            guard let gateway = ghosttyApp?.surfaceView(for: binding.parentSurface),
                  gateway.uuid == binding.parentUUID else { return nil }
            return Self.attachmentUploadSSHConfig(forGateway: gateway)
        }
        // A herdr control-mode pane is likewise a stateless renderer (`connectionConfig: .local()`)
        // fed by its gateway's HerdrController. herdr's binding carries the gateway's stable
        // `uuid` directly, so this can go straight through HerdrController's UUID-keyed registry —
        // no raw-pointer/ABA hazard to guard against here.
        if let binding = herdrPaneBinding {
            guard let gateway = HerdrController.controller(forGateway: binding.gatewayUUID)?.gateway else { return nil }
            return Self.attachmentUploadSSHConfig(forGateway: gateway)
        }
        if let binding = herdrCorePaneBinding {
            guard let controller = HerdrCoreController.controller(forGateway: binding.gatewayUUID),
                  let gateway = controller.gateway else { return nil }
            let gatewayConfig = Self.attachmentUploadSSHConfig(forGateway: gateway)
            // `terminal.put` writes beside the terminal wherever it runs
            // (`box/t7` on an added machine), so a local gateway's path would
            // be wrong. The upload goes to the core; the config only names it.
            guard herdrCoreUploadTarget != nil else { return gatewayConfig }
            return gatewayConfig ?? SSHConfig(host: controller.coreName ?? "herdr-core", username: "", authMethod: .none)
        }
        // A Rex pane sends files through its server on every transport
        // (`rexSendFiles`), never over SFTP.
        if rexPaneBinding != nil { return nil }
        return nil
    }

    /// Shared gateway-config resolution for both tmux -CC and herdr control-mode panes.
    private static func attachmentUploadSSHConfig(forGateway gateway: Ghostty.TerminalView) -> SSHConfig? {
        if let cfg = gateway.connectionConfig.sshConfigForHistory { return cfg }
        // Gateway is a local shell currently hosting an embedded remote
        // (e.g. `tssh host` then `tmux -CC`/herdr control): use that remote's host.
        // LocalShellSession (and its embedded-session tracking) only exists on
        // iOS/visionOS; Mac Catalyst uses CatalystLocalShellSession, which has no
        // embedded-remote concept, so there is nothing further to resolve there.
#if !targetEnvironment(macCatalyst)
        if let local = gateway.session as? LocalShellSession {
            return local.activeEmbeddedConnectionConfig?.sshConfigForHistory
        }
#endif
        return nil
    }

    /// Whether a path inside this app's temporary directory is meaningful to
    /// the shell receiving input. Non-SSH remote backends have no attachment
    /// transport, so inserting a Catalyst sandbox path would be unusable.
    var canMaterializeAttachmentsLocally: Bool {
        let effectiveTerminal: Ghostty.TerminalView
        if let binding = tmuxPaneBinding {
            guard let gateway = ghosttyApp?.surfaceView(for: binding.parentSurface),
                  gateway.uuid == binding.parentUUID else { return false }
            effectiveTerminal = gateway
        } else if let binding = herdrPaneBinding {
            guard let gateway = HerdrController.controller(forGateway: binding.gatewayUUID)?.gateway else { return false }
            effectiveTerminal = gateway
        } else if let binding = herdrCorePaneBinding {
            // A terminal on an added machine cannot read a path on this device.
            guard !binding.address.contains("/"),
                  let gateway = HerdrCoreController.controller(forGateway: binding.gatewayUUID)?.gateway else { return false }
            effectiveTerminal = gateway
        } else if rexPaneBinding != nil {
            // Files reach a Rex pane through its server (`rexSendFiles`).
            return false
        } else {
            effectiveTerminal = self
        }

        if case .local = effectiveTerminal.connectionConfig.unwrappedConfig {
            return true
        }
        return false
    }

    /// Present the attachment upload confirmation sheet
    func showAttachmentUploadSheet(attachments: [PasteAttachment], sshConfig: SSHConfig) {
        let host = sshConfig.host
        let defaultDest = AttachmentUploadPreferences.destination(for: host)

        guard AttachmentUploadPreferences.promptsBeforeUpload else {
            startAttachmentUpload(
                attachments: attachments,
                sshConfig: sshConfig,
                destination: defaultDest,
                format: AttachmentUploadPreferences.defaultFormat
            )
            return
        }

        guard let presenter = findPresenterViewController() else { return }

        // Dismiss the on-screen keyboard so the sheet isn't hidden behind it
        resignFirstResponder()

        let sheet = AttachmentUploadSheet(
            attachments: attachments,
            host: host,
            defaultDestination: defaultDest,
            coreManaged: herdrCoreUploadTarget != nil,
            onUpload: { [weak self] destination, format in
                presenter.dismiss(animated: true)
                self?.becomeFirstResponder()
                self?.startAttachmentUpload(
                    attachments: attachments,
                    sshConfig: sshConfig,
                    destination: destination,
                    format: format
                )
            },
            onCancel: { [weak self] in
                presenter.dismiss(animated: true)
                // Restore keyboard focus after cancel
                self?.becomeFirstResponder()
            }
        )

        let hostingController = UIHostingController(rootView: sheet)
        #if !os(visionOS)
        if let sheetPC = hostingController.sheetPresentationController {
            sheetPC.detents = [.medium(), .large()]
            sheetPC.prefersGrabberVisible = true
        }
        #endif
        presenter.present(hostingController, animated: true)
    }

    /// Start uploading attachments and show progress banner
    func startAttachmentUpload(
        attachments: [PasteAttachment],
        sshConfig: SSHConfig,
        destination: String,
        format: PasteInsertFormat
    ) {
        // herdr-core writes the file beside the terminal itself, which also
        // reaches terminals on the core's added machines. A terminal on an
        // added machine never falls back to SFTP: the gateway is the wrong
        // host, so a lost connection fails the upload instead.
        if let target = herdrCoreUploadTarget {
            activeUploader?.cancel()
            activeUploader = nil
            putHerdrCoreAttachments(attachments, controller: target.controller, address: target.address, format: format)
            return
        }
        // Cancel any existing upload
        activeUploader?.cancel()
        herdrCoreUploadTask?.cancel()
        herdrCoreUploadTask = nil

        let uploader = AttachmentUploader(
            config: sshConfig,
            attachments: attachments,
            destination: destination,
            connectionOwner: TerminalConnectionOwner.resolve(for: self)
        )
        activeUploader = uploader

        // Notify TerminalScrollView to show banner
        uploader.onStateChange = { [weak self] state in
            guard let self else { return }
            NotificationCenter.default.post(
                name: .ghosttyAttachmentUploadStateChanged,
                object: self,
                userInfo: ["state": state]
            )

            // Handle completion: insert paths into terminal
            if case .completed(let paths) = state {
                self.handleUploadCompletion(paths: paths, format: format)
                // Auto-dismiss banner after 2 seconds
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    NotificationCenter.default.post(
                        name: .ghosttyAttachmentUploadStateChanged,
                        object: self,
                        userInfo: nil  // nil = hide banner
                    )
                    self.activeUploader = nil
                }
            } else if case .failed = state {
                // Auto-dismiss error banner after 4 seconds
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    NotificationCenter.default.post(
                        name: .ghosttyAttachmentUploadStateChanged,
                        object: self,
                        userInfo: nil
                    )
                    self.activeUploader = nil
                }
            }
        }

        uploader.startAsync()
    }

    /// Insert uploaded file paths into the terminal using bracketed paste
    func handleUploadCompletion(paths: [String], format: PasteInsertFormat) {
        guard let text = escapedShellPaths(paths, format: format) else { return }
        _ = insertPastedText(text, recordHistory: false)
    }

    /// Paste arbitrary text through Ghostty's bracketed-paste path without
    /// reading or replacing the system pasteboard. Used by the clipboard
    /// manager for content rootshell already owns. Keep the short suppression
    /// window because the pasted command may immediately echo it through OSC
    /// 52, which should not create another history entry.
    func pasteText(_ text: String) {
        ClipboardHistoryManager.shared.suppressCapture = true
        guard insertPastedText(text, recordHistory: false) else {
            ClipboardHistoryManager.shared.suppressCapture = false
            return
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            ClipboardHistoryManager.shared.suppressCapture = false
        }
    }

    /// Find a UIViewController suitable for presenting sheets
    private func findPresenterViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController {
                return vc
            }
            responder = next
        }
        return nil
    }

    /// Cancel the current attachment upload
    func cancelAttachmentUpload() {
        activeUploader?.cancel()
        activeUploader = nil
        herdrCoreUploadTask?.cancel()
        herdrCoreUploadTask = nil
        rexUploadTask?.cancel()
        rexUploadTask = nil
        NotificationCenter.default.post(
            name: .ghosttyAttachmentUploadStateChanged,
            object: self,
            userInfo: nil
        )
    }
}

// MARK: - Mouse/Trackpad Support

extension Ghostty.TerminalView {

    // Scroll handling for mouse capture mode (tmux, vim) is done by TerminalScrollView.
    // It intercepts UIScrollView events, forwards deltas to Ghostty, and resets the
    // scroll position to prevent visual scrolling while maintaining native physics.

    /// Track which mouse button is currently pressed for proper release event
    static var pressedMouseButton: ghostty_input_mouse_button_e = GHOSTTY_MOUSE_LEFT

    // Track if mouse down was cancelled because touch became multi-finger (scroll gesture)
    // If cancelled, don't send mouse up on touch end
    private static var mouseDownCancelledKey: UInt8 = 0

    private var mouseDownCancelled: Bool {
        get { (objc_getAssociatedObject(self, &Self.mouseDownCancelledKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &Self.mouseDownCancelledKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    private static let captureTapMaxMovement: CGFloat = 10
    private static let captureTapMaxDuration: TimeInterval = 0.3

    private func beginCaptureTapCandidate(_ touch: UITouch, suppressForMomentum: Bool) {
        captureTapStartPoint = touch.location(in: self)
        captureTapStartTimestamp = touch.timestamp
        captureTapInvalidated = false
        captureTapSuppressedForMomentum = suppressForMomentum
    }

    private func cancelCaptureTapCandidate() {
        captureTapStartPoint = nil
        captureTapStartTimestamp = 0
        captureTapInvalidated = false
        captureTapSuppressedForMomentum = false
    }

    private func updateCaptureTapCandidate(_ touch: UITouch) {
        guard let startPoint = captureTapStartPoint else { return }

        let point = touch.location(in: self)
        let distance = hypot(point.x - startPoint.x, point.y - startPoint.y)
        if distance > Self.captureTapMaxMovement {
            captureTapInvalidated = true
        }
    }

    private func isCaptureTap(_ touch: UITouch, event: UIEvent?) -> Bool {
        guard let start = captureTapStartPoint, !captureTapInvalidated,
              !captureTapSuppressedForMomentum, touch.type == .direct,
              touch.timestamp - captureTapStartTimestamp <= Self.captureTapMaxDuration,
              event?.allTouches?.contains(where: { $0.phase != .ended && $0.phase != .cancelled }) != true
        else { return false }
        let point = touch.location(in: self)
        return hypot(point.x - start.x, point.y - start.y) <= Self.captureTapMaxMovement
    }

    private var canRestoreKeyboardFromTap: Bool {
        toolbarOnlyMode && !keyboardPinnedHidden && !keyboardToolbarCollapsed && isFirstResponder
    }

    func restoreKeyboardFromTap() {
        if canRestoreKeyboardFromTap { exitToolbarOnlyMode() }
    }

    private func finishCaptureTapCandidate(_ touch: UITouch, event: UIEvent?) -> Bool {
        defer { cancelCaptureTapCandidate() }
        guard isCaptureTap(touch, event: event), isTouchScrollMode,
              !mousePressed,
              let surface = surface,
              ghostty_surface_mouse_captured(surface)
        else {
            return false
        }

        let point = touch.location(in: self)
        cancelMomentumScrolling()
        handleMouseDown(at: point, isRightClick: false)
        guard mousePressed, Self.pressedMouseButton == GHOSTTY_MOUSE_LEFT else {
            return false
        }
        handleMouseUp(at: point)
        return true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Safety net: if we're logically focused but not first responder,
        // restore it. A hidden keyboard stays hidden: becomeFirstResponder()
        // re-applies the window's hide intent.
        if isLogicallyFocused && !isFirstResponder {
            Ghostty.logger.debug("touchesBegan: Restoring focus via tap")
            _ = becomeFirstResponder()
        }

        // Track touch start for keyboard restore tap detection. Finger only:
        // iPadOS answers pencil focus with the minimized-keyboard pill instead
        // of a real keyboard, so a pencil tap must not re-arm keyboard state.
        // A tap that moves focus here leaves a hidden keyboard hidden.
        dismissTapStartPoint = nil
        if toolbarOnlyMode && !keyboardToolbarCollapsed && isFirstResponder,
           let touch = touches.first,
           touch.type == .direct {
            dismissTapStartPoint = touch.location(in: self)
        }

        guard let touch = touches.first else {
            super.touchesBegan(touches, with: event)
            return
        }

        let allTouches = event?.allTouches ?? touches

        // Track touch type for context menu gating in scroll mode
        lastContextMenuTriggerWasFinger = touch.isScreenContact
        lastContextMenuTriggerWasPencil = (touch.type == .pencil)
        if touch.type == .pencil {
            lastPencilLocation = touch.location(in: self)
            lastPencilLocationTimestamp = touch.timestamp
            Self.lastPencilContactView = self
        }

        #if !targetEnvironment(macCatalyst)
        if touch.type == .direct, let cursor = trackpadCursor, cursor.isShowing {
            cursor.touchesBegan(touches, with: event)
            return
        }
        #endif

        if touch.type == .direct {
            updateSelectionSuppressionForDirectTouches(touches, event: event)
        }

        // If second finger arrives while we have a finger or pencil drag active,
        // cancel it. This converts the interaction from a drag to a two-finger scroll
        if allTouches.count > 1 && (fingerDragActive || pencilPointerDragActive) {
            stopCaptureAutoScroll()
            // Cancel the drag by sending mouse up
            if let surface = surface {
                let point = touch.location(in: self)
                let pixelPoint = viewToPixelCoordinates(point)
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
                sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
            }
            fingerDragActive = false
            pencilPointerDragActive = false
            mousePressed = false
            mouseDownCancelled = true
            hideSelectionMagnifier(animated: false)
        }
        if allTouches.count > 1 {
            cancelCaptureTapCandidate()
        }

        // Only cancel momentum for single-finger touches (taps, mouse clicks)
        // Multi-finger touches are scroll gestures - let gesture recognizer handle those
        let cancelledMomentumForTouch = allTouches.count == 1 && cancelMomentumScrolling()
        // Check if this is a mouse/trackpad event
        if touch.type == .indirectPointer {
            let point = touch.location(in: self)
            // Check which button is pressed (iOS 13.4+)
            let isRightClick = event?.buttonMask.contains(.secondary) ?? false
            #if !targetEnvironment(macCatalyst)
            pointerClickStartPoint = isRightClick ? nil : point
            #endif
            handleMouseDown(at: point, isRightClick: isRightClick)
            return
        }

        // Apple Pencil: a precise pointer while the app captures the mouse —
        // pen-down is an immediate left button-down, uniform across scroll
        // modes and without the capture magnifier. Not captured, the pencil
        // behaves like a finger: the tap/selection gestures and scroll view
        // own it, so it must not fall into the finger capture branch below.
        if touch.type == .pencil {
            if allTouches.count == 1, let surface = surface {
                let captured = ghostty_surface_mouse_captured(surface)
                if isMouseCaptured != captured {
                    isMouseCaptured = captured
                }
                if captured {
                    handleMouseDown(at: touch.location(in: self), isRightClick: false)
                    pencilPointerDragActive = true
                    mouseDownCancelled = false
                    return
                }
            }
            super.touchesBegan(touches, with: event)
            return
        }

        // Finger touch in capture mode - send mouse down immediately for responsive drags
        // If a second finger arrives later, we'll cancel the drag
        if allTouches.count == 1, let surface = surface {
            let captured = ghostty_surface_mouse_captured(surface)
            // Update cached state if it changed
            if isMouseCaptured != captured {
                isMouseCaptured = captured
            }
            if captured {
                // In scroll mode, don't send immediate mouse-down for finger touches
                // Let gesture recognizers handle it: pan → scroll, long press → mouse click/drag.
                // Track a short-tap candidate here so a deliberate tap can still position
                // captured apps like vim without racing the scroll pan recognizer.
                if isTouchScrollMode {
                    beginCaptureTapCandidate(
                        touch,
                        suppressForMomentum: cancelledMomentumForTouch && enclosingTerminalScrollView?.fullScreenKeyboardHidden != true
                    )
                    super.touchesBegan(touches, with: event)
                    return
                }
                if enclosingTerminalScrollView?.fullScreenKeyboardHidden == true || (toolbarOnlyMode && isFirstResponder) {
                    beginCaptureTapCandidate(touch, suppressForMomentum: false)
                }
                let point = touch.location(in: self)
                handleMouseDown(at: point, isRightClick: false)
                showCaptureMagnifier(at: point)
                fingerDragActive = true
                mouseDownCancelled = false
                return
            }
        }

        // Finger touches in non-capture mode are handled by:
        // - UIScrollView for scrolling
        // - Long press gesture for text selection
        // - Tap gesture for focusing
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else {
            super.touchesMoved(touches, with: event)
            return
        }

        #if !targetEnvironment(macCatalyst)
        if touch.type == .direct, let cursor = trackpadCursor, cursor.isShowing {
            cursor.touchesMoved(touches, with: event)
            return
        }
        #endif

        if touch.type == .direct {
            updateSelectionSuppressionForDirectTouches(touches, event: event)
            updateCaptureTapCandidate(touch)
        }
        if touch.type == .pencil {
            lastPencilLocation = touch.location(in: self)
            lastPencilLocationTimestamp = touch.timestamp
        }

        #if !targetEnvironment(macCatalyst)
        if touch.type == .indirectPointer {
            dropPointerClickIfMoved(to: touch.location(in: self))
        }
        #endif

        if touch.type == .indirectPointer && mousePressed {
            let point = touch.location(in: self)
            handleMouseMove(at: point)
            return
        }

        if touch.type == .pencil, pencilPointerDragActive {
            handleMouseMove(at: touch.location(in: self))
            return
        }

        if fingerDragActive {
            // Finger drag in capture mode - send position updates
            let point = touch.location(in: self)
            handleMouseMove(at: point)
            updateCaptureMagnifier(at: point)
            return
        }

        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else {
            super.touchesEnded(touches, with: event)
            return
        }

        #if !targetEnvironment(macCatalyst)
        if touch.type == .direct, let cursor = trackpadCursor, cursor.isShowing {
            cursor.touchesEnded(touches, with: event)
            return
        }
        #endif

        if touch.type == .direct {
            updateSelectionSuppressionForDirectTouches(touches, event: event)
        }

        if touch.type == .indirectPointer {
            let point = touch.location(in: self)
            handleMouseUp(at: point)
            selectionMouseDragActive = false
            stopRightClickMonitoring()
            #if !targetEnvironment(macCatalyst)
            finishPointerClick(at: point)
            #endif
            return
        }

        // Handle pencil release for a captured pointer drag
        if touch.type == .pencil, pencilPointerDragActive {
            if !mouseDownCancelled {
                handleMouseUp(at: touch.location(in: self))
            }
            pencilPointerDragActive = false
            mouseDownCancelled = false
            return
        }

        // Handle finger release in capture mode
        if fingerDragActive {
            let point = touch.location(in: self)
            // Only send mouse up if we didn't cancel the drag (converted to scroll)
            if !mouseDownCancelled {
                handleMouseUp(at: point)
                #if os(iOS) && !targetEnvironment(macCatalyst)
                if isCaptureTap(touch, event: event) {
                    enclosingTerminalScrollView?.restoreAppKeyboard()
                    restoreKeyboardFromTap()
                }
                #endif
            }
            cancelCaptureTapCandidate()
            hideSelectionMagnifier()
            fingerDragActive = false
            mouseDownCancelled = false
            return
        }

        if touch.type == .direct {
            if finishCaptureTapCandidate(touch, event: event) {
                #if os(iOS) && !targetEnvironment(macCatalyst)
                enclosingTerminalScrollView?.restoreAppKeyboard()
                #endif
            }
        }

        // Clear cancelled state when all fingers lift
        let allTouches = event?.allTouches ?? touches
        let remainingTouches = allTouches.filter { $0.phase != .ended && $0.phase != .cancelled }
        if remainingTouches.isEmpty {
            mouseDownCancelled = false
        }

        // Restore full keyboard from toolbar-only mode on tap
        // (unless the user pinned it hidden via chevron long-press)
        if canRestoreKeyboardFromTap && touch.type == .direct {
            let allEndTouches = event?.allTouches ?? touches
            let remaining = allEndTouches.filter { $0.phase != .ended && $0.phase != .cancelled }
            if remaining.isEmpty, let startPoint = dismissTapStartPoint {
                let endPoint = touch.location(in: self)
                let distance = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
                dismissTapStartPoint = nil
                if distance < 20 {
                    exitToolbarOnlyMode()
                }
            }
        }

        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        dismissTapStartPoint = nil
        guard let touch = touches.first else {
            super.touchesCancelled(touches, with: event)
            return
        }

        #if !targetEnvironment(macCatalyst)
        if touch.type == .direct, let cursor = trackpadCursor, cursor.isShowing {
            cursor.touchesCancelled(touches, with: event)
            return
        }
        #endif

        if touch.type == .direct {
            updateSelectionSuppressionForDirectTouches(touches, event: event)
            cancelCaptureTapCandidate()
        }

        if touch.type == .indirectPointer {
            let point = touch.location(in: self)
            stopCaptureAutoScroll()

            #if !targetEnvironment(macCatalyst)
            pointerClickStartPoint = nil
            // On iPad, if we're tracking a right-click from context menu, don't let
            // touchesCancelled stop it. The pan gesture or touchesEnded handles release.
            if Self.rightClickTrackingView != nil {
                return
            }
            #endif

            // Send release if we had a press
            if mousePressed {
                handleMouseUp(at: point)
            }
            selectionMouseDragActive = false
            stopRightClickMonitoring()
            return
        }

        if touch.type == .pencil, pencilPointerDragActive {
            // Pencil cancelled during a captured pointer drag
            if !mouseDownCancelled {
                handleMouseUp(at: touch.location(in: self))
            }
            pencilPointerDragActive = false
            mouseDownCancelled = false
            return
        }

        if fingerDragActive {
            // Finger cancelled in capture mode
            let point = touch.location(in: self)
            // Only send mouse up if we didn't cancel the drag
            if !mouseDownCancelled {
                handleMouseUp(at: point)
            }
            hideSelectionMagnifier(animated: false)
            fingerDragActive = false
            mouseDownCancelled = false
            return
        }

        super.touchesCancelled(touches, with: event)
    }

    #if !targetEnvironment(macCatalyst)
    /// A pointer press stops being a click once it strays, even if it returns.
    private func dropPointerClickIfMoved(to point: CGPoint) {
        guard let start = pointerClickStartPoint else { return }
        if hypot(point.x - start.x, point.y - start.y) > Self.captureTapMaxMovement {
            pointerClickStartPoint = nil
        }
    }

    /// The tap recognizer's work for a primary pointer click, which it no
    /// longer tracks. Same gates the tap has in gestureRecognizerShouldBegin.
    private func finishPointerClick(at point: CGPoint) {
        dropPointerClickIfMoved(to: point)
        guard pointerClickStartPoint != nil else { return }
        pointerClickStartPoint = nil
        guard !isMouseCaptured, !coversGatewayShell else { return }
        // The press usually posts this too, but not before a surface or
        // herdr pane is ready.
        requestFocus(at: point)
        if brightnessHUDHost != nil {
            hideBrightnessHUD()
        }
        reloadInputViews()
    }
    #endif

    func captureAutoScrollMouseStateAllowsDrag() -> Bool {
        mousePressed && Self.pressedMouseButton == GHOSTTY_MOUSE_LEFT && !selectionMouseDragActive
    }

    func handleMouseDown(at point: CGPoint, isRightClick: Bool = false) {
        // A click in a mouse-capturing app can move its cursor.
        if isMouseCaptured, unattributedInputLosesCaret { invalidateWritingAssistance(resetDocument: true) }
        if let state = herdrEndpointPane { state.mouseDown(at: point, right: isRightClick); return }
        invalidateWritingAssistance()
        stopCaptureAutoScroll()
        mouseReleaseSuppressedForLink = false
        guard let surface = surface else { return }

        // If we're already tracking a right-click from context menu, don't process again
        if mousePressed && Self.pressedMouseButton == GHOSTTY_MOUSE_RIGHT {
            return
        }

        // Notify MainView to update focused terminal
        requestFocus(at: point)

        // Handle right-clicks early: for non-captured terminals, return immediately
        // so that UIContextMenuInteraction's probeForLink() is the first mouse_pos
        // call at this position. Sending mouse_pos here without Cmd would set
        // Ghostty's link_point dedup state, causing the subsequent probeForLink()
        // call at the same position to skip link detection entirely.
        if isRightClick {
            if ghostty_surface_mouse_captured(surface) {
                let mods = currentMouseMods()
                let pixelPoint = viewToPixelCoordinates(point)
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)
                mousePressed = true
                Self.pressedMouseButton = GHOSTTY_MOUSE_RIGHT
                sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT, mods: mods)
            }
            return
        }

        let mods = currentMouseMods()
        let pixelPoint = viewToPixelCoordinates(point)
        // mouse_pos fires mouse_over_link callback synchronously, setting lastProbedLinkURL
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)

        // Cmd+click on a hyperlink: open it directly.
        // We can't rely on sendMouseButton → ghostty_surface_mouse_button for this because
        // it dispatches to ghosttyAPIQueue (async), and by the time the mailbox processes the
        // button event the synchronous link state from mouse_pos is gone.
        let ghosttyMods = Ghostty.Input.Mods(cMods: mods)
        if ghosttyMods.contains(.cmd), let linkURL = lastProbedLinkURL, !linkURL.isEmpty {
            lastProbedLinkURL = nil
            // Reset modifier state so link underline doesn't persist
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
            // No press went to libghostty, so its release must not either.
            mouseReleaseSuppressedForLink = true
            openLink(linkURL)
            return
        }

        mousePressed = true
        Self.pressedMouseButton = GHOSTTY_MOUSE_LEFT
        selectionMouseDragActive = !ghostty_surface_mouse_captured(surface)
        sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, mods: mods)
    }

    func handleMouseMove(at point: CGPoint) {
        if let state = herdrEndpointPane { state.mouseMove(at: point); return }
        guard let surface = surface else { return }

        let pixelPoint = viewToPixelCoordinates(point)
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, currentMouseMods())
        updateCaptureAutoScroll(at: point)
        if selectionMouseDragActive {
            noteSelectionScrollIndicatorActivity()
        }
    }

    func noteSelectionScrollIndicatorActivity() {
        NotificationCenter.default.post(name: .ghosttySelectionScrollIndicatorActivity, object: self)
    }

    func handleMouseUp(at point: CGPoint) {
        if let state = herdrEndpointPane { state.mouseUp(at: point); return }
        stopCaptureAutoScroll()
        defer {
            mousePressed = false
            selectionMouseDragActive = false
        }
        guard let surface = surface else { return }

        let mods = currentMouseMods()
        let pixelPoint = viewToPixelCoordinates(point)
        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)
        // handleMouseDown already opened a Cmd-clicked link. Ghostty opens
        // links on a left release with Cmd held, so sending this release
        // would open it a second time.
        if mouseReleaseSuppressedForLink {
            mouseReleaseSuppressedForLink = false
            return
        }
        sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: Self.pressedMouseButton, mods: mods)
    }
}

// MARK: - UIPointerInteractionDelegate

extension Ghostty.TerminalView: UIPointerInteractionDelegate {
    public func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard !coversGatewayShell else { return nil }
        #if targetEnvironment(macCatalyst)
        // On Mac Catalyst, return nil to let NSCursor handle cursor management.
        // UIPointerInteraction cursors "leak" beyond view bounds on Catalyst.
        return nil
        #else
        // Don't override pointer style while app-level UI covers the terminal.
        // iPad Settings is a SwiftUI SidePanelOverlay, not a presented view
        // controller, so it must use the same occlusion flag as selection UI.
        if selectionUIExternallyOccluded || self.window?.rootViewController?.presentedViewController != nil {
            return nil
        }
        // Use I-beam cursor for text on iOS/iPadOS
        return UIPointerStyle(shape: .verticalBeam(length: 20))
        #endif
    }
}

// MARK: - UIEditMenuInteractionDelegate

extension Ghostty.TerminalView: UIEditMenuInteractionDelegate {
    public func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        // Don't show edit menu in capture mode (unless scroll mode or the trackpad cursor is active)
        #if targetEnvironment(macCatalyst)
        let trackpadCursorShowing = false
        #else
        let trackpadCursorShowing = trackpadCursor?.isShowing == true
        #endif
        if isMouseCaptured && !isTouchScrollMode && !trackpadCursorShowing {
            return nil
        }

        // Full context menu for two-finger tap in scroll mode
        if isFullContextMenuPresentation {
            let probedLink = probeForLink(at: configuration.sourcePoint)
            return buildContextMenu(linkURL: probedLink, suggestedEditActions: suggestedActions)
        }

        // The selection can end before UIKit asks for its menu. Nil would bring
        // up the system's own.
        guard selectionMenuTarget != nil else { return UIMenu(children: []) }

        // Build a simple Copy/Paste menu for text selection, led by the
        // actions for a link at the menu's source point.
        var items = linkMenuItems(for: probeForLink(at: configuration.sourcePoint))

        // UIKit's suggested commands carry the system's verified edit-menu
        // intent. Recreating visually identical Copy/Paste items loses it.
        items.append(contentsOf: suggestedActions)

        return items.isEmpty ? nil : UIMenu(children: items)
    }

    public func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        selectionMenuTarget ?? .null
    }

    public func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        animator.addCompletion { [weak self, weak interaction] in
            // A drag that ends during this fade has already opened the next menu.
            guard let self, let interaction, self.editMenuInteraction === interaction else { return }
            self.removeEditMenu()
            self.isFullContextMenuPresentation = false
            // The two-finger tap that opens the full menu hides the handles.
            self.scheduleSelectionHandleSync()
        }
    }
}

// MARK: - UIContextMenuInteractionDelegate

extension Ghostty.TerminalView: UIContextMenuInteractionDelegate {
    public func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        #if targetEnvironment(macCatalyst)
        // A right-click need not pass through touchesBegan, so the finger flag
        // can be left over from an earlier touch.
        let fingerTrigger = lastContextMenuTriggerWasFinger && !lastPointerEventWasSecondaryClick
        #else
        let fingerTrigger = lastContextMenuTriggerWasFinger
        #endif

        // When terminal has mouse capture (tmux, vim), don't show context menu
        // Instead, send right-click to terminal and start tracking for drag/release
        if let surface = surface, ghostty_surface_mouse_captured(surface) {
            // A captured pencil hold is already a left-button drag; firing the
            // right-click press here would corrupt it. Barrel tap is the
            // pencil's right-click.
            if lastContextMenuTriggerWasPencil {
                return nil
            }

            // In scroll mode, don't intercept finger long-press for right-click
            // Let capture gestures (scroll pan, long press) handle the touch instead
            if isTouchScrollMode && fingerTrigger {
                return nil
            }

            #if !targetEnvironment(macCatalyst)
            // Ensure view is first responder so touch events are delivered
            if !isFirstResponder {
                _ = becomeFirstResponder()
            }
            // Also notify focus system
            requestFocus(at: location)
            #endif

            // Capture the start position FIRST before any delay
            setRightClickStartPosition(location)
            lastMousePosition = location

            // Send right-click press to terminal
            let pixelPoint = viewToPixelCoordinates(location)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
            sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
            mousePressed = true
            Self.pressedMouseButton = GHOSTTY_MOUSE_RIGHT

            // Start monitoring mouse events for drag and release
            startRightClickMonitoring()

            // Return nil to cancel context menu - DON'T remove the interaction
            // Removing it mid-touch causes touch events to not be delivered
            return nil
        }
        // In scroll mode, suppress context menu from finger long press
        // (long press is used for text selection instead; two-finger tap shows menu via edit menu)
        // Mouse right-click (.indirectPointer) still shows the full context menu
        if isTouchScrollMode && fingerTrigger {
            return nil
        }

        // Suppress context menu for trackpad/mouse primary-button long-press.
        // Only right-click (secondary button) should trigger the context menu from pointer devices.
        // This prevents the "lift" animation and menu from interfering with click-and-drag text selection.
        if !fingerTrigger && !lastPointerEventWasSecondaryClick {
            return nil
        }

        #if targetEnvironment(macCatalyst)
        // The native Services menu is assembled after this callback. Remember
        // the initiating terminal so Continuity Camera's AppKit pasteboard
        // result can be routed back to the correct local or remote session.
        CatalystAppDelegate.armContinuityPasteboardReceiver(for: self)
        #endif

        // Probe for link before building menu
        let probedLink = probeForLink(at: location)

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.buildContextMenu(linkURL: probedLink)
        }
    }

    #if targetEnvironment(macCatalyst)
    public func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let disarm = { [weak self] in
            guard let self else { return }
            CatalystAppDelegate.continuityPasteboardMenuDidEnd(for: self)
        }
        if let animator {
            animator.addCompletion(disarm)
        } else {
            disarm()
        }
    }
    #endif

    /// Build the full context menu with all terminal actions
    private func buildContextMenu(
        linkURL: String? = nil,
        suggestedEditActions: [UIMenuElement] = []
    ) -> UIMenu {
        var menuItems: [UIMenuElement] = []

        let linkItems = linkMenuItems(for: linkURL)
        if !linkItems.isEmpty {
            menuItems.append(UIMenu(title: "", options: .displayInline, children: linkItems))
        }

        if !suggestedEditActions.isEmpty {
            menuItems.append(contentsOf: suggestedEditActions)
        } else {
            // UIContextMenuInteraction (right-click) supplies no suggested edit
            // actions, so use responder-chain commands rather than closures.
            if hasTerminalTextSelection {
                menuItems.append(UICommand(
                    title: String(localized: "Copy"),
                    image: UIImage(systemName: "doc.on.doc"),
                    action: #selector(Ghostty.TerminalView.copy(_:))
                ))
            }
            menuItems.append(UICommand(
                title: String(localized: "Paste"),
                image: UIImage(systemName: "doc.on.clipboard"),
                action: #selector(Ghostty.TerminalView.paste(_:))
            ))
        }

        // Clipboard manager (only when the feature is enabled)
        if ClipboardHistoryManager.shared.isEnabled {
            let clipboardManagerAction = UIAction(
                title: String(localized: "Clipboard Manager"),
                image: UIImage(systemName: "list.clipboard")
            ) { [weak self] _ in
                guard let self else { return }
                NotificationCenter.default.post(name: .toggleClipboardManager, object: self)
            }
            menuItems.append(clipboardManagerAction)
        }

        menuItems.append(contentsOf: rexFileMenuItems())

        // Opens on this pane's host and folder, so it's reachable without a keyboard.
        menuItems.append(UIAction(
            title: String(localized: "File Manager"),
            image: UIImage(systemName: "folder.badge.gearshape")
        ) { [weak self] _ in
            guard let self else { return }
            NotificationCenter.default.post(name: .toggleFileManager, object: self)
        })

        #if !CHINA_BUILD && (!targetEnvironment(macCatalyst) || STANDALONE)
        menuItems.append(UIAction(
            title: String(localized: "HTTP Capture"),
            image: UIImage(systemName: "network.badge.shield.half.filled")
        ) { [weak self] _ in
            guard let self else { return }
            NotificationCenter.default.post(name: .toggleHTTPCapture, object: self)
        })
        #endif

        menuItems.append(UIAction(
            title: String(localized: "Agent Inbox"),
            image: UIImage(systemName: "tray")
        ) { [weak self] _ in
            guard let self else { return }
            NotificationCenter.default.post(name: .toggleAgentInbox, object: self)
        })

        menuItems.append(UIAction(
            title: String(localized: "Git Diff"),
            image: UIImage(systemName: GitDiffView.systemImage)
        ) { [weak self] _ in
            guard let self else { return }
            NotificationCenter.default.post(name: .toggleGitDiff, object: self)
        })

        if PaneImageCenter.isEnabled {
            menuItems.append(UIAction(
                title: String(localized: "Image Gallery"),
                image: UIImage(systemName: "photo.on.rectangle")
            ) { [weak self] _ in
                self?.toggleImageGallery()
            })
        }

        // Split actions menu
        let splitRight = UIAction(
            title: String(localized: "Split Right"),
            image: UIImage(systemName: "rectangle.righthalf.inset.filled")
        ) { [weak self] _ in
            self?.menuSplitRight(nil)
        }

        let splitLeft = UIAction(
            title: String(localized: "Split Left"),
            image: UIImage(systemName: "rectangle.leadinghalf.inset.filled")
        ) { [weak self] _ in
            self?.menuSplitLeft(nil)
        }

        let splitDown = UIAction(
            title: String(localized: "Split Down"),
            image: UIImage(systemName: "rectangle.bottomhalf.inset.filled")
        ) { [weak self] _ in
            self?.menuSplitDown(nil)
        }

        let splitUp = UIAction(
            title: String(localized: "Split Up"),
            image: UIImage(systemName: "rectangle.tophalf.inset.filled")
        ) { [weak self] _ in
            self?.menuSplitUp(nil)
        }

        let splitMenu = UIMenu(title: "", options: .displayInline, children: [
            splitRight, splitLeft, splitDown, splitUp
        ])
        menuItems.append(splitMenu)

        // tmux and herdr panes list zoom in their own sections below.
        if tmuxPaneBinding == nil, herdrPaneBinding == nil {
            let zoom = zoomMenuElements()
            if !zoom.isEmpty { menuItems.append(UIMenu(title: "", options: .displayInline, children: zoom)) }
        }

        // Floating panes (Rex, tmux 3.8, local tabs): float, dock, minimize, and bring them back.
        // tmux and herdr already offer their own destination pickers here.
        if tmuxPaneBinding == nil, herdrPaneBinding == nil {
            menuItems.append(contentsOf: moveTabMenuElements())
        }
        menuItems.append(contentsOf: floatingMenuElements())

        // Re-run multiplexer discovery. High in the menu because this is the only
        // route to it for touch users, and hidden on surfaces that can't scan.
        if supportsSessionDiscovery {
            let discoverSessions = UIAction(
                title: String(localized: "Discover Sessions"),
                image: UIImage(systemName: "sparkle.magnifyingglass")
            ) { [weak self] _ in
                self?.menuDiscoverSessions(nil)
            }
            menuItems.append(UIMenu(title: "", options: .displayInline, children: [discoverSessions]))
        }

        // tmux pane actions: only when this view renders a live pane of an
        // active control-mode gateway. Submenu data (sibling panes, other
        // windows) is read synchronously from the controller on the main
        // actor at menu-build time.
        if let binding = tmuxPaneBinding,
           let tmuxMenuController = TmuxController.controller(forOwnerSurface: binding.parentSurface),
           tmuxMenuController.isActive {
            menuItems.append(buildTmuxPaneMenu(binding: binding, controller: tmuxMenuController))
        }

        if let binding = herdrPaneBinding,
           let controller = HerdrController.controller(forGateway: binding.gatewayUUID), controller.isActive {
            menuItems.append(buildHerdrPaneMenu(controller: controller, paneID: binding.paneId))
        }

        // Terminal actions menu
        let findAction = UIAction(
            title: String(localized: "Find..."),
            image: UIImage(systemName: "magnifyingglass")
        ) { [weak self] _ in
            self?.findInTerminal(UIKeyCommand())
        }

        let settingsAction = UIAction(
            title: String(localized: "Settings..."),
            image: UIImage(systemName: "gearshape")
        ) { [weak self] _ in
            self?.menuOpenSettings(nil)
        }

        let resetTerminal = UIAction(
            title: String(localized: "Reset Terminal"),
            image: UIImage(systemName: "arrow.trianglehead.2.clockwise")
        ) { [weak self] _ in
            self?.resetTerminal(nil)
        }

        let aiAgent = UIAction(
            title: String(localized: "AI Agent"),
            image: UIImage(systemName: "sparkles")
        ) { [weak self] _ in
            self?.menuToggleAIAgent(nil)
        }

        let voiceAgent = UIAction(
            title: String(localized: "Voice Agent"),
            image: UIImage(systemName: "waveform")
        ) { [weak self] _ in
            self?.menuToggleVoiceAgent(nil)
        }

        let changeTheme = UIAction(
            title: String(localized: "Change Theme"),
            image: UIImage(systemName: "paintbrush")
        ) { [weak self] _ in
            self?.menuToggleThemePicker(nil)
        }

        var terminalActions = [findAction, settingsAction, changeTheme, resetTerminal, aiAgent, voiceAgent]
        if DictationSupport.isEnabled {
            terminalActions.append(UIAction(title: String(localized: "Dictation"), image: UIImage(systemName: "mic")) { [weak self] _ in
                self?.menuToggleDictation(nil)
            })
        }
        let terminalMenu = UIMenu(title: "", options: .displayInline, children: terminalActions)
        menuItems.append(terminalMenu)

        // Tab bar visibility toggle
        let isTabBarHidden = SettingsStore.shared.value(Settings.Tabs.barHidden)
        let tabBarTitle: String
        let tabBarImage: String
        if SettingsStore.shared.value(Settings.Tabs.barPosition) == .bottom {
            tabBarTitle = isTabBarHidden ? String(localized: "Show Bottom Tab Bar") : String(localized: "Hide Bottom Tab Bar")
            tabBarImage = "rectangle.bottomthird.inset.filled"
        } else {
            tabBarTitle = isTabBarHidden ? String(localized: "Show Top Tab Bar") : String(localized: "Hide Top Tab Bar")
            tabBarImage = isTabBarHidden ? "rectangle.topthird.inset.filled" : "rectangle.topthird.inset"
        }
        let tabBarAction = UIAction(title: tabBarTitle, image: UIImage(systemName: tabBarImage)) { [weak self] _ in
            self?.menuToggleTabBar(nil)
        }
        let tabBarMenu = UIMenu(title: "", options: .displayInline, children: [tabBarAction])
        menuItems.append(tabBarMenu)

        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *), DuoHingeEvents.hasHinge {
            let mode = SettingsStore.shared.get(Settings.Tabs.duoFrontDisplayMode)
            let modeLocked = SettingFileLock.isReadOnly(Settings.Tabs.duoFrontDisplayMode.name)
            var layoutActions: [UIMenuElement] = DuoFrontDisplayMode.allCases.map { choice in
                UIAction(
                    title: choice.displayName,
                    attributes: modeLocked ? .disabled : [],
                    state: mode == choice ? .on : .off
                ) { _ in
                    SettingsStore.shared.set(Settings.Tabs.duoFrontDisplayMode, choice)
                }
            }
            if mode == .behindCamera {
                let showsTabs = SettingsStore.shared.get(Settings.Tabs.duoBehindCameraShowsTabs)
                let tabsAction = UIAction(
                    title: String(localized: "Show Top Tabs"),
                    attributes: SettingFileLock.isReadOnly(Settings.Tabs.duoBehindCameraShowsTabs.name) ? .disabled : [],
                    state: showsTabs ? .on : .off
                ) { _ in
                    SettingsStore.shared.set(Settings.Tabs.duoBehindCameraShowsTabs, !showsTabs)
                }
                layoutActions.append(UIMenu(title: "", options: .displayInline, children: [tabsAction]))
            }
            menuItems.append(UIMenu(
                title: String(localized: "Duo Front Display"),
                image: UIImage(systemName: "iphone"),
                children: layoutActions
            ))
        }
        #endif

        // Change title action
        let changeTitle = UIAction(
            title: String(localized: "Change Title..."),
            image: UIImage(systemName: "pencil.line")
        ) { [weak self] _ in
            self?.promptChangeTitle(nil)
        }

        let titleMenu = UIMenu(title: "", options: .displayInline, children: [changeTitle])
        menuItems.append(titleMenu)

        return UIMenu.contextMenuWithImages(children: menuItems)
    }

    /// tmux pane manipulation section of the context menu: zoom toggle, swap,
    /// break-out, move-to-window, rename, clear history. The resulting
    /// %layout-change / %window-* reconcile applies the visual change.
    private func buildTmuxPaneMenu(
        binding: TmuxPaneBinding,
        controller: TmuxController
    ) -> UIMenu {
        var items: [UIMenuElement] = []
        let paneCount = controller.paneCount(inWindow: binding.windowId)
        let siblings = controller.paneSummaries(inWindow: binding.windowId)
            .filter { $0.paneId != binding.paneId }

        // Zoom only means something with 2+ panes (zooming a sole pane is a
        // tmux no-op).
        if paneCount >= 2 {
            let isZoomed = controller.isWindowZoomed(windowId: binding.windowId)
            items.append(UIAction(title: String(localized: "Choose Pane to Zoom"),
                                  image: UIImage(systemName: "number.square")) { [weak self] _ in
                self?.enclosingSplitHost?.showPaneZoomPicker()
            })
            items.append(UIAction(title: String(localized: "Choose Pane to Swap"),
                                  image: UIImage(systemName: "arrow.left.arrow.right")) { [weak self] _ in
                self?.enclosingSplitHost?.showPaneSwapPicker()
            })
            let zoom = UIAction(
                title: isZoomed
                    ? String(localized: "Unzoom Pane")
                    : String(localized: "Zoom Pane"),
                image: UIImage(systemName: isZoomed
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right")
            ) { [weak self] _ in
                self?.requestTmuxToggleZoom()
            }
            items.append(zoom)
        }

        if siblings.count == 1 {
            let target = siblings[0]
            let swap = UIAction(
                title: String(localized: "Swap With Other Pane"),
                image: UIImage(systemName: "rectangle.2.swap")
            ) { [weak self] _ in
                self?.requestTmuxSwapPane(withPaneId: target.paneId)
            }
            items.append(swap)
        } else if siblings.count >= 2 {
            // Label siblings by their visual (split-tree leaf) order.
            let actions = siblings.enumerated().map { offset, sibling in
                UIAction(title: "\(offset + 1): \(sibling.title)") { [weak self] _ in
                    self?.requestTmuxSwapPane(withPaneId: sibling.paneId)
                }
            }
            items.append(UIMenu(
                title: String(localized: "Swap Pane"),
                image: UIImage(systemName: "rectangle.2.swap"),
                children: actions))
        }

        if enclosingSplitHost?.tabMove?.route(for: self, to: .newTab) != nil {
            let breakOut = UIAction(
                title: String(localized: "Break Pane to New Window"),
                image: UIImage(systemName: "rectangle.badge.plus")
            ) { [weak self] _ in
                guard let self else { return }
                self.enclosingSplitHost?.tabMove?.perform(self, .newTab)
            }
            items.append(breakOut)
        }

        // Move into another window (targets that window's active pane).
        // Offered even for a sole pane: tmux closes the emptied source window.
        let otherWindows = controller.windowSummaries()
            .filter { $0.windowId != binding.windowId }
        if !otherWindows.isEmpty {
            let actions = otherWindows.map { window in
                UIAction(title: "\(window.index): \(window.title)") { [weak self] _ in
                    self?.requestTmuxMovePane(toWindowId: window.windowId)
                }
            }
            items.append(UIMenu(
                title: String(localized: "Move Pane to Window"),
                image: UIImage(systemName: "arrow.turn.up.right"),
                children: actions))
        }

        let rename = UIAction(
            title: String(localized: "Rename Pane…"),
            image: UIImage(systemName: "pencil.line")
        ) { [weak self] _ in
            self?.promptRenameTmuxPane()
        }
        items.append(rename)

        let clearHistory = UIAction(
            title: String(localized: "Clear Pane History"),
            image: UIImage(systemName: "clear")
        ) { [weak self] _ in
            self?.requestTmuxClearHistory()
        }
        items.append(clearHistory)

        return UIMenu(title: "", options: .displayInline, children: items)
    }

    /// Prompt for a tmux pane title (`select-pane -T`). An empty title
    /// restores tmux's automatic pane title.
    private func promptRenameTmuxPane() {
        let alert = UIAlertController(
            title: String(localized: "Rename Pane"),
            message: String(localized: "Leave blank to restore the automatic title."),
            preferredStyle: .alert
        )

        alert.addTextField { [weak self] textField in
            textField.placeholder = String(localized: "Pane title")
            if let self {
                let current = self.title
                textField.text = (current.isEmpty || current == "ghostty") ? nil : current
            }
        }

        let okAction = UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
            guard let self else { return }
            let newTitle = alert.textFields?.first?.text ?? ""
            self.requestTmuxRenamePane(title: newTitle)
        }
        alert.addAction(okAction)
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))

        if let windowScene = self.window?.windowScene,
           let rootViewController = windowScene.windows.first?.rootViewController {
            var presenter = rootViewController
            while let presented = presenter.presentedViewController {
                presenter = presented
            }
            presenter.present(alert, animated: true)
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// A pinch can straddle the old keyboard edge. UIKit delivers one finger to
/// each window, so neither window's UIPinchGestureRecognizer sees the pair.
final class KeyboardBoundaryGesture: UIGestureRecognizer {
    private static let maximumTapDuration: TimeInterval = 0.5
    weak var terminal: Ghostty.TerminalView?
    private weak var partner: KeyboardBoundaryGesture?
    private var contact: UITouch?
    private var touchDown = CGPoint.zero
    private var initialDistance: CGFloat = 0
    private var holdTask: Task<Void, Never>?
    private var stationary = false
    private var tapDeadline: TimeInterval = 0
    private var firstLift: CGPoint?

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // Tap and hold slop includes motion before the second finger landed.
    private func position(in window: UIWindow?) -> CGPoint {
        let point = contact?.location(in: window) ?? touchDown
        if Self.distance(touchDown, point) > 10 { stationary = false }
        return point
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // Cursor visibility can change independently of the scroll-mode setting.
        guard let terminal, let pane = terminal.enclosingTerminalScrollView,
              pane.keyboardParked || pane.fullScreenKeyboardHidden,
              terminal.navigationGestures.pinch.isEnabled || terminal.trackpadCursor?.isShowing == true,
              contact == nil, touches.count == 1, let touch = touches.first else {
            finish(cancelled: true)
            return
        }
        contact = touch
        touchDown = touch.location(in: terminal.window)
        tapDeadline = touch.timestamp + Self.maximumTapDuration
        stationary = true
        let navigation = terminal.navigationGestures
        guard let other = navigation.waitingContact, other.state == .possible,
              other.contact != nil else {
            navigation.waitingContact = self
            return
        }
        navigation.waitingContact = nil
        // Claim both fingers before either window starts a one-finger pan.
        state = .began
        other.state = .began
        guard state == .began, other.state == .began else {
            if state == .began { state = .cancelled }
            if other.state == .began { other.state = .cancelled }
            return
        }
        partner = other
        other.partner = self
        // Measure the pinch only from the instant both contacts are present.
        initialDistance = max(1, Self.distance(touchDown, other.position(in: terminal.window)))
        other.initialDistance = initialDistance

        // Both lifts must fit in the tap window from first contact. Only the
        // hold timer starts when the second finger lands.
        tapDeadline = min(tapDeadline, other.tapDeadline)
        other.tapDeadline = tapDeadline
        let press = navigation.newTab
        if press.isEnabled && terminal.trackpadCursor?.isShowing != true {
            let delay = press.minimumPressDuration
            holdTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, stationary, partner?.stationary == true else { return }
                let terminal = self.terminal
                finish(cancelled: false)
                terminal?.openTabFromTwoFingerPress()
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let terminal else { return }
        let point = position(in: terminal.window)
        guard let partner else { return }
        let separation = Self.distance(point, partner.position(in: terminal.window))
        let scale = separation / initialDistance
        if !terminal.isPinchingFont {
            guard scale > 0, abs(separation - initialDistance) >= 6 else { return }
            stationary = false
            guard terminal.navigationGestures.pinch.isEnabled else { return }
            terminal.handleFontPinch(.began, scale: scale)
            return
        }
        terminal.handleFontPinch(.changed, scale: scale)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        defer { finish(cancelled: false) }
        guard let terminal, let contact, contact.timestamp < tapDeadline else { return }
        let point = position(in: terminal.window)
        guard stationary else { return }
        if let partner, partner.stationary {
            // Leave the second recognizer tracking movement, timeout or cancellation.
            partner.firstLift = point
            partner.holdTask?.cancel()
            partner.partner = nil
            self.partner = nil
        } else if let firstLift {
            let center = terminal.convert(CGPoint(x: (firstLift.x + point.x) / 2, y: (firstLift.y + point.y) / 2),
                                          from: terminal.window)
            if let cursor = terminal.trackpadCursor, cursor.isShowing {
                if terminal.bounds.contains(center) { cursor.rightClick() }
            } else if terminal.navigationGestures.menu.isEnabled {
                terminal.presentTransientEditMenu(at: center, fullContextMenu: true)
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(cancelled: true)
    }

    private func finish(cancelled: Bool) {
        let end: State = cancelled ? .cancelled : .ended
        releasePair(end)
        state = state == .possible ? .failed : end
    }

    private func releasePair(_ end: State) {
        holdTask?.cancel()
        holdTask = nil
        if let partner {
            partner.holdTask?.cancel()
            partner.holdTask = nil
            self.partner = nil
            partner.partner = nil
            if terminal?.isPinchingFont == true { terminal?.handleFontPinch(end, scale: 1) }
            partner.contact = nil
            partner.state = end
        }
        if terminal?.navigationGestures.waitingContact === self {
            terminal?.navigationGestures.waitingContact = nil
        }
        contact = nil
        firstLift = nil
        tapDeadline = 0
    }

    override func reset() {
        releasePair(.cancelled)
        super.reset()
    }
}
#endif

// A recognizer can belong to only one view. The terminal and both keyboard
// windows install the same set, with the terminal as target and delegate.
@MainActor
final class TerminalNavigationGestures {
    let left = UISwipeGestureRecognizer()
    let right = UISwipeGestureRecognizer()
    let tabPan = UIPanGestureRecognizer()
    let pinch = UIPinchGestureRecognizer()
    let menu = UITapGestureRecognizer()
    let newTab = UILongPressGestureRecognizer()
    #if os(iOS) && !targetEnvironment(macCatalyst)
    private let boundaryGesture = KeyboardBoundaryGesture()
    fileprivate weak var waitingContact: KeyboardBoundaryGesture?
    #endif

    func install(on view: UIView, terminal: Ghostty.TerminalView) {
        left.direction = .left
        right.direction = .right
        tabPan.maximumNumberOfTouches = 1
        menu.numberOfTouchesRequired = 2
        newTab.numberOfTouchesRequired = 2
        left.addTarget(terminal, action: #selector(terminal.handleTabSwipeLeft(_:)))
        right.addTarget(terminal, action: #selector(terminal.handleTabSwipeRight(_:)))
        tabPan.addTarget(terminal, action: #selector(terminal.handleAppTabSwipePan(_:)))
        pinch.addTarget(terminal, action: #selector(terminal.handlePinchZoom(_:)))
        menu.addTarget(terminal, action: #selector(terminal.handleTwoFingerTap(_:)))
        newTab.addTarget(terminal, action: #selector(terminal.handleTwoFingerLongPress(_:)))
        for gesture in [left, right, tabPan, pinch, menu, newTab] as [UIGestureRecognizer] {
            if gesture !== menu { gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)] }
            if gesture !== menu && gesture !== newTab { gesture.delegate = terminal }
            view.addGestureRecognizer(gesture)
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        boundaryGesture.terminal = terminal
        boundaryGesture.delegate = terminal
        boundaryGesture.allowedTouchTypes = pinch.allowedTouchTypes
        view.addGestureRecognizer(boundaryGesture)
        #endif
        menu.require(toFail: pinch)
    }

    /// `trackpadCursor`: one finger belongs to the cursor, so swipes take two
    /// and the two-finger tap is its right click.
    func update(scrollMode: Bool, trackpadCursor: Bool = false) {
        let bindings = SwipeGestureManager.shared.activeTouchBindings
        left.numberOfTouchesRequired = trackpadCursor ? 2 : 1
        right.numberOfTouchesRequired = trackpadCursor ? 2 : 1
        left.isEnabled = trackpadCursor
        right.isEnabled = trackpadCursor
        tabPan.isEnabled = scrollMode && !trackpadCursor && bindings.contains { !$0.isDisabled }
        menu.isEnabled = scrollMode || trackpadCursor
        pinch.isEnabled = scrollMode
        let duration = TwoFingerLongPressSetting.storedDuration()
        newTab.minimumPressDuration = max(duration, 0.1)
        newTab.isEnabled = scrollMode && !trackpadCursor && duration > 0
    }
}

// MARK: - UIGestureRecognizerDelegate

extension Ghostty.TerminalView: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Freeze the starting area in the stationary tab, even if the finger
        // starts in a keyboard window or the viewport moves during the swipe.
        swipeStartAreas[ObjectIdentifier(gestureRecognizer)] = swipeArea { touch.location(in: $0) }
        // The brightness HUD is an interactive `UIHostingController` view (a
        // horizontal `Slider`) added as a subview of this terminal view. Without
        // this exclusion the terminal's tab-swipe pan (`navigation.tabPan`)
        // also tracks the slider's horizontal drag and triggers an app-tab swipe,
        // which churns the tab/occlusion machinery into a render freeze. Let the
        // HUD own any touch that lands inside it so none of the terminal's
        // gestures fire on a slider drag.
        if let hud = brightnessHUDHost?.view,
           let touchView = touch.view,
           touchView === hud || touchView.isDescendant(of: hud) {
            return false
        }
        // Refused here rather than at begin, so none of them hold touches back from the cursor.
        #if !targetEnvironment(macCatalyst)
        if gestureRecognizer.view === self, let cursor = trackpadCursor, cursor.isShowing,
           !cursor.allows(gestureRecognizer) {
            return false
        }
        #endif
        return true
    }

    private func navigationSet(for gesture: UIGestureRecognizer) -> TerminalNavigationGestures {
        (gesture.view as? KeyboardScrollProxy)?.navigationGestures ?? navigationGestures
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if gestureRecognizer is KeyboardBoundaryGesture || otherGestureRecognizer is KeyboardBoundaryGesture { return false }
        #endif
        if isTrackpadTabSwipeGesture(gestureRecognizer) || isTrackpadTabSwipeGesture(otherGestureRecognizer) {
            return false
        }
        if gestureRecognizer is RexWheelGestureRecognizer || otherGestureRecognizer is RexWheelGestureRecognizer {
            return false
        }

        // The native scroll view, keyboard proxies and mouse-capture pans
        // can all move the keyboard. Only one gesture may own these touches.
        #if !targetEnvironment(macCatalyst)
        if gestureRecognizer === navigationSet(for: gestureRecognizer).pinch
            || otherGestureRecognizer === navigationSet(for: otherGestureRecognizer).pinch {
            let pan = gestureRecognizer is UIPinchGestureRecognizer ? otherGestureRecognizer : gestureRecognizer
            if pan is UIPanGestureRecognizer, pan.view === self || pan.view is KeyboardScrollProxy
                || enclosingTerminalScrollView?.isNativeScrollPan(pan) == true { return false }
        }
        #endif

        // App-tab dragging owns the active one-finger horizontal gesture. If the
        // terminal scroll/capture pans also receive it, the tab slides sideways
        // while the terminal contents scroll or drag vertically underneath.
        if gestureRecognizer === navigationSet(for: gestureRecognizer).tabPan || otherGestureRecognizer === navigationSet(for: otherGestureRecognizer).tabPan {
            return false
        }

        // Long press selection and scroll view pan are mutually exclusive
        // Whichever recognizes first wins: quick movement → scroll; hold still 0.5s → selection
        // (On Mac the scroll view's pan is hosted on the wrapper, not the scroll view.)
        if gestureRecognizer === selectionLongPressGesture,
           otherGestureRecognizer.view is UIScrollView
            || enclosingTerminalScrollView?.isNativeScrollPan(otherGestureRecognizer) == true { return false }

        // Capture long press and capture scroll pan are mutually exclusive
        // Quick movement → scroll; hold still 0.3s → mouse click
        if (gestureRecognizer === captureLongPressGesture && otherGestureRecognizer === captureScrollPanGesture) ||
           (gestureRecognizer === captureScrollPanGesture && otherGestureRecognizer === captureLongPressGesture) {
            return false
        }
        // Allow simultaneous gesture recognition by default
        // Scroll handling is managed by TerminalScrollView
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // Covered herdr gateway: the overlay is a subview, so every recognizer
        // here still sees its touches. Keep the tab/app navigation gestures and
        // refuse the ones that would click, select, or scroll the hidden shell.
        if gestureRecognizer.view === self, coversGatewayShell,
           !herdrGatewayAllowsGesture(gestureRecognizer) {
            return false
        }
        // Trackpad cursor: covers recognizers without this view as their delegate.
        // Its own taps would otherwise fall to the capture-mode tap gate below.
        #if !targetEnvironment(macCatalyst)
        if gestureRecognizer.view === self, let cursor = trackpadCursor, cursor.isShowing {
            if cursor.owns(gestureRecognizer) { return true }
            if !cursor.allows(gestureRecognizer) { return false }
        }
        #endif
        if let pan = gestureRecognizer as? UIPanGestureRecognizer, isRexBoundScroll(pan) { return false }
        if let shouldBegin = shouldBeginTrackpadTabSwipeGesture(gestureRecognizer) {
            return shouldBegin
        }

        #if targetEnvironment(macCatalyst)
        // Gate the scroll-wheel forwarding gesture on the live C-side capture
        // state, not on the @Published cache. The cache can lag when tmux's
        // mouse-on sequence is processed after the alt-screen scrollbar update
        // that resyncs Swift, leaving forwarding disabled until app restart.
        if gestureRecognizer === catalystScrollGesture {
            guard let surface = surface else { return false }
            let captured = ghostty_surface_mouse_captured(surface)
            // Self-heal stale Swift state so observers (scrollView.isScrollEnabled,
            // output coalescer, scroll indicator) re-sync.
            if isMouseCaptured != captured {
                isMouseCaptured = captured
            }
            guard captured || usesHerdrFallbackScrolling else { return false }
            // The scroll-wheel forwarding gesture and the dedicated trackpad
            // tab-swipe gesture are mutually exclusive
            // (`shouldRecognizeSimultaneouslyWith` returns false). In capture
            // mode this scroll gesture otherwise always wins, starving the tab
            // swipe — so a horizontal swipe on a mouse-captured tab can no longer
            // switch tabs. Yield this recognizer when the movement is a
            // horizontal swipe bound to app-tab or pane navigation so the
            // tab-swipe gesture drives it; vertical (and other bindings')
            // movement still forwards to the captured app as a mouse scroll.
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: self)
                let translation = pan.translation(in: self)
                let horizontalIntent = abs(velocity.x) > abs(velocity.y)
                    || abs(translation.x) > abs(translation.y)
                let x = abs(velocity.x) >= abs(translation.x) ? velocity.x : translation.x
                if horizontalIntent, x != 0 {
                    let direction: SwipeDirection = x < 0 ? .left : .right
                    let binding = SwipeGestureManager.shared.binding(for: direction)
                    if binding.drivesAppTabSwipe {
                        return false
                    }
                }
            }
            return true
        }
        #endif

        #if os(iOS) && !targetEnvironment(macCatalyst)
        if gestureRecognizer is KeyboardBoundaryGesture { return activeHandleDrag == nil }
        #endif
        // Protect Reset from single-finger gestures. A pinch's midpoint can
        // be over the button while both fingers are outside it.
        if gestureRecognizer.numberOfTouches < 2,
           let overlayView = dimensionOverlayHost?.view, overlayView.alpha > 0 {
            let point = gestureRecognizer.location(in: overlayView)
            if overlayView.bounds.contains(point) {
                return false
            }
        }

        #if !targetEnvironment(macCatalyst)
        // Only allow right-click pan gesture when we're tracking a right-click
        if gestureRecognizer === rightClickPanGesture {
            return Self.rightClickTrackingView != nil
        }
        #endif

        // Block all other gestures while actively dragging a handle
        if activeHandleDrag != nil {
            return false
        }

        let navigation = navigationSet(for: gestureRecognizer)
        // Block tab swipes when handles are visible and touch is near a handle
        if selectionHandlesVisible,
           (gestureRecognizer === navigation.left || gestureRecognizer === navigation.right || gestureRecognizer === navigation.tabPan) {
            let point = gestureRecognizer.location(in: self)
            if hitSelectionHandle(at: point) != nil {
                return false
            }
        }

        if gestureRecognizer === navigation.left || gestureRecognizer === navigation.right {
            let direction: SwipeDirection = gestureRecognizer === navigation.left ? .left : .right
            let binding = SwipeGestureManager.shared.binding(for: direction, area: swipeStartAreas[ObjectIdentifier(gestureRecognizer)])
            #if !targetEnvironment(macCatalyst)
            // The cursor's two-finger swipes run every binding, tab switching included.
            if let cursor = trackpadCursor, cursor.isShowing {
                return !binding.isDisabled && cursor.covers(gestureRecognizer)
            }
            #endif
            return !binding.isDisabled && interactivePreset(for: binding) == nil
        }

        if gestureRecognizer === navigation.tabPan,
           let panGesture = gestureRecognizer as? UIPanGestureRecognizer {
            let velocity = panGesture.velocity(in: self)
            let translation = panGesture.translation(in: self)
            let horizontalIntent = abs(velocity.x) > abs(velocity.y)
                || abs(translation.x) > abs(translation.y)
            guard horizontalIntent else { return false }

            let x = abs(velocity.x) >= abs(translation.x) ? velocity.x : translation.x
            let direction: SwipeDirection = x < 0 ? .left : .right
            actionSwipe = nil

            // Preserve the window-level tab-sidebar edge pan. A left-edge
            // rightward drag should open the drawer, not switch app tabs.
            if direction == .right, panGesture.location(in: nil).x <= 32 {
                return false
            }

            let area = swipeStartAreas[ObjectIdentifier(gestureRecognizer)]
            guard let preset = appTabSwipePreset(for: direction, gesture: gestureRecognizer) else {
                if SwipeGestureManager.shared.binding(for: direction, area: area).isDisabled {
                    flashSwipeArea(area, direction: direction, triggered: false)
                    return false
                }
                actionSwipe = (direction, false)
                return true
            }

            guard requestAppTabSwipeBegin(direction: direction, velocityX: velocity.x, preset: preset) else {
                flashSwipeArea(area, direction: direction, triggered: false)
                activeAppTabSwipeDirection = nil
                activeAppTabSwipeAccepted = false
                return false
            }
            activeAppTabSwipeDirection = direction
            activeAppTabSwipeAccepted = true
            return true
        }

        if gestureRecognizer === selectionPanGesture && suppressSelectionUntilTouchEnd {
            return false
        }

        // Disable selection pan in capture mode (tmux, vim handle mouse themselves)
        if gestureRecognizer === selectionPanGesture && isMouseCaptured {
            return false
        }

        #if !targetEnvironment(macCatalyst)
        // Don't start scroll pan gesture if we're text selecting
        if gestureRecognizer === scrollPanGesture && isSelecting {
            return false
        }

        // Don't start scroll pan gesture if trackpad button is already pressed
        // (trackpad click+drag is handled by touchesBegan/Moved/Ended)
        if gestureRecognizer === scrollPanGesture && mousePressed {
            return false
        }
        #endif

        // Compute whether scroll mode overrides capture behavior
        let scrollModeCaptureActive = isMouseCaptured && isTouchScrollMode

        // Allow capture-specific gestures when scroll mode is active during capture
        if gestureRecognizer === captureLongPressGesture {
            return scrollModeCaptureActive
        }
        if gestureRecognizer === captureScrollPanGesture,
           let panGesture = gestureRecognizer as? UIPanGestureRecognizer {
            let velocity = panGesture.velocity(in: self)
            let translation = panGesture.translation(in: self)
            // Match native axis arbitration: if horizontal movement dominates,
            // leave the gesture available for the swipe bindings instead of scroll.
            let horizontalIntent = abs(velocity.x) > abs(velocity.y)
                || abs(translation.x) > abs(translation.y)
            if horizontalIntent {
                return false
            }
            // Gate on the live C-side capture state, as catalystScrollGesture does:
            // the @Published cache lags when an app asks for the mouse after the
            // alt-screen scrollbar update that resyncs it. Syncing it here also
            // re-syncs its observers.
            updateMouseCaptureState()
            return (isMouseCaptured || usesHerdrFallbackScrolling) && isTouchScrollMode
        }
        // Two-finger long press for new connection works in scroll mode even during capture
        if gestureRecognizer === navigation.newTab && isMouseCaptured {
            return scrollModeCaptureActive
        }

        #if !targetEnvironment(macCatalyst)
        // In mouse capture mode, disable long press and tap gestures
        // (unless scroll mode overrides capture for specific gestures)
        // Not on Mac: its pointer tap and long press stay live under capture.
        if gestureRecognizer is UILongPressGestureRecognizer && isMouseCaptured {
            // captureLongPressGesture is handled above
            return false
        }
        if gestureRecognizer is UITapGestureRecognizer && isMouseCaptured {
            // navigation.menu is allowed in scroll mode during capture
            if gestureRecognizer === navigation.menu && scrollModeCaptureActive {
                return true
            }
            return false
        }
        #endif

        // Disable scroll mode gestures in capture mode (unless scroll mode is active)
        if gestureRecognizer === selectionLongPressGesture && isMouseCaptured {
            return false
        }
        if gestureRecognizer === navigation.menu && isMouseCaptured && !scrollModeCaptureActive {
            return false
        }
        // tab swipe gestures intentionally NOT filtered here — they route through
        // SwipeGestureManager and must work in mouse-capture mode (e.g. tmux with
        // mouse on, where the user wants a swipe to send Ctrl+B+n). The swipe
        // recognizer's delaysTouchesBegan ensures a successful swipe doesn't leak
        // a partial mouse drag to the captured app.
        return true
    }
}

// MARK: - Viewport Geometry

extension Ghostty.TerminalView {
    /// Where the viewport's first cell is drawn, in this view: past the padding
    /// and any top inset, up by the smooth scroll offset. Shared by selection
    /// handles and TextRegionTracker's band rects, so the two can't drift apart.
    func gridOrigin() -> CGPoint? {
        guard let surface, contentScaleFactor > 0 else { return nil }
        var x: Double = 0
        var y: Double = 0
        ghostty_surface_grid_origin(surface, &x, &y)
        // The offset is in pixels, the origin in points.
        return CGPoint(x: x, y: y - Double(smoothScrollOffset) / Double(contentScaleFactor))
    }
}

// MARK: - Selection Handles

extension Ghostty.TerminalView {

    private func selectionHandleStemHeight(for cellHeight: Double) -> CGFloat {
        let height = CGFloat(cellHeight)
        return min(max(height, 18), 34)
    }

    private func selectionHandleFrame(
        for position: Ghostty.SelectionHandlePosition,
        anchor: CGPoint,
        stemHeight: CGFloat
    ) -> CGRect {
        let handleHeight = stemHeight + Ghostty.SelectionHandleView.circleDiameter
        let originY: CGFloat = if position == .start {
            anchor.y - handleHeight
        } else {
            anchor.y
        }

        return CGRect(
            x: anchor.x - Ghostty.SelectionHandleView.totalWidth / 2,
            y: originY,
            width: Ghostty.SelectionHandleView.totalWidth,
            height: handleHeight
        )
    }

    // MARK: - Coordinate Helpers

    private typealias SelectionHandleMetrics = (
        startCell: SelectionCell,
        endCell: SelectionCell,
        startPoint: CGPoint,
        endPoint: CGPoint,
        cellWidth: Double,
        cellHeight: Double,
        padX: Double,
        padY: Double,
        columns: Int,
        rows: Int,
        startVisible: Bool,
        endVisible: Bool
    )

    /// Compute selection bounds plus the geometry needed to map handle drags
    /// back into viewport cell coordinates.
    private func selectionHandleMetrics() -> SelectionHandleMetrics? {
        if let state = herdrEndpointPane {
            guard state.hasSelection, let selection = state.selection, let pane = state.pane,
                  let geometry = state.geometry else { return nil }
            let (start, end) = selection.ordered
            let top = pane.scroll?.top ?? 0
            let startRow = Int(start.row) - Int(top), endRow = Int(end.row) - Int(top)
            let cellW = Double(geometry.cellWidth), cellH = Double(geometry.cellHeight)
            let padX = Double(geometry.padX), padY = Double(geometry.padY)
            let y1 = max(0, min(startRow, pane.inner.height - 1)), y2 = max(0, min(endRow, pane.inner.height - 1))
            return (SelectionCell(col: start.column, row: y1), SelectionCell(col: end.column, row: y2),
                CGPoint(x: Double(start.column) * cellW + padX, y: Double(y1 + 1) * cellH + padY),
                CGPoint(x: Double(end.column + 1) * cellW + padX, y: Double(y2) * cellH + padY),
                cellW, cellH, padX, padY, pane.inner.width, pane.inner.height,
                startRow >= 0 && startRow < pane.inner.height, endRow >= 0 && endRow < pane.inner.height)
        }
        var geometry = ghostty_selection_geometry_s()
        guard let surface, ghostty_surface_selection_geometry(surface, &geometry) else { return nil }
        var startVisible = !geometry.start_above
        var endVisible = !geometry.end_above

        if let pane = enclosingTerminalScrollView, pane.keyboardParked, let size = surfaceSize {
            // Select All and other native selections can extend past the PTY
            // viewport into the exposed rows. Use the drawable's actual height
            // instead of clipping the endpoint to Ghostty's overscan below.
            let cells: (start: Int, end: Int)
            if let parked = pane.parkedSelectionCells {
                cells = parked
                startVisible = true
                endVisible = true
            } else {
                let start = Int(geometry.start_y) * Int(size.columns) + Int(geometry.start_x)
                if endVisible {
                    cells = (start, Int(geometry.end_y) * Int(size.columns) + Int(geometry.end_x))
                } else {
                    guard let end = pane.parkedSelectAllEnd else { return nil }
                    cells = (start, end)
                    endVisible = true
                }
            }
            let columns = Int(size.columns)
            let scale = contentScaleFactor
            let w = CGFloat(size.cell_width_px) / scale, h = CGFloat(size.cell_height_px) / scale
            guard columns > 0, w > 0, h > 0 else { return nil }
            let x = CGFloat(PaddingManager.shared.effectivePaddingX)
            let y = HerdrGeometry.padding(PaddingManager.shared.effectivePaddingY, scale: scale)
                + topInsetPoints - smoothScrollOffset / scale
            let rows = max(1, Int(ceil((bounds.height - y) / h)))
            let count = rows * columns
            guard cells.end >= 0, cells.start < count else { return nil }
            let a = max(0, cells.start), b = min(count - 1, cells.end)
            let start = SelectionCell(col: a % columns, row: a / columns)
            let end = SelectionCell(col: b % columns, row: b / columns)
            return (start, end,
                    CGPoint(x: x + CGFloat(start.col) * w, y: y + CGFloat(start.row + 1) * h),
                    CGPoint(x: x + CGFloat(end.col + 1) * w, y: y + CGFloat(end.row) * h),
                    w, h, x, y, columns, rows, startVisible && cells.start >= 0, endVisible && cells.end < count)
        }

        guard let sizeInfo = surfaceSize else { return nil }
        let rows = Int(sizeInfo.rows)
        let scale = Double(contentScaleFactor)
        let cellW = Double(sizeInfo.cell_width_px) / scale
        let cellH = Double(sizeInfo.cell_height_px) / scale
        guard rows > 0, cellW > 0, cellH > 0,
              let origin = gridOrigin() else { return nil }
        let padX = origin.x
        let padY = origin.y

        let start = SelectionCell(col: Int(geometry.start_x), row: Int(geometry.start_y))
        let end = SelectionCell(col: Int(geometry.end_x), row: Int(geometry.end_y))

        // Scrolled into history, the core draws rows past the grid down to the
        // drawable's edge. The keyboard and a glass toolbar cover the lowest ones.
        let shownBottom = Double(bounds.height - bottomUnderlap)
        func isShown(_ row: Int) -> Bool {
            row < rows || (smoothScrollActive && Double(row) * cellH + padY < shownBottom)
        }

        return (
            startCell: start,
            endCell: end,
            startPoint: CGPoint(x: Double(start.col) * cellW + padX, y: Double(start.row + 1) * cellH + padY),
            endPoint: CGPoint(x: Double(end.col + 1) * cellW + padX, y: Double(end.row) * cellH + padY),
            cellWidth: cellW,
            cellHeight: cellH,
            padX: padX,
            padY: padY,
            columns: Int(sizeInfo.columns),
            rows: rows,
            startVisible: startVisible && isShown(start.row),
            endVisible: endVisible && isShown(end.row)
        )
    }

    private func handlePointInWindow(_ point: CGPoint) -> CGPoint {
        guard let window = self.window else { return point }
        return convert(point, to: window)
    }

    private func magnifierCenter(
        for point: CGPoint,
        horizontalOffset: CGFloat,
        magnifier: Ghostty.SelectionMagnifierView,
        in window: UIWindow
    ) -> CGPoint {
        let windowPoint = convert(point, to: window)
        let windowFrame = window.bounds.insetBy(dx: 8, dy: 8)
        let safeFrame = window.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 8, dy: 8)
        let minimumSize = Ghostty.SelectionMagnifierView.contentSize
        let usableFrame: CGRect
        if safeFrame.width >= minimumSize.width,
           safeFrame.height >= minimumSize.height,
           !safeFrame.isNull,
           !safeFrame.isEmpty {
            usableFrame = safeFrame.intersection(windowFrame)
        } else {
            usableFrame = windowFrame
        }

        return magnifier.resolvedCenter(
            for: windowPoint,
            horizontalOffset: horizontalOffset,
            inside: usableFrame
        )
    }

    /// What the selection's menu keeps clear of: the selected rows on screen and
    /// the handles at their ends.
    private func editMenuTarget(for metrics: SelectionHandleMetrics) -> CGRect {
        // The band drawn under the toolbar and keyboard is no place for the menu.
        let covered = enclosingTerminalScrollView?.keyboardParked == true ? 0 : bottomUnderlap
        let shown = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - covered))
        let stemHeight = selectionHandleStemHeight(for: metrics.cellHeight)
        let start = selectionHandleFrame(for: .start, anchor: metrics.startPoint, stemHeight: stemHeight)
        let end = selectionHandleFrame(for: .end, anchor: metrics.endPoint, stemHeight: stemHeight)
        let target = start.union(end).intersection(shown)
        return target.isNull ? CGRect(x: shown.midX, y: shown.midY, width: 0, height: 0) : target
    }

    /// Lateral offset to apply for an explicit selection-handle drag. The
    /// `.start` handle sits at the top-left of the selection and the `.end`
    /// handle at the bottom-right, so we offset the magnifier away from each
    /// to keep the finger from obscuring the magnified content.
    private static func handleMagnifierOffset(for handle: Ghostty.SelectionHandlePosition) -> CGFloat {
        (handle == .start ? 1 : -1) * Ghostty.SelectionMagnifierView.horizontalOffset
    }

    private func magnifierCellSize() -> CGSize? {
        guard let sizeInfo = surfaceSize else { return nil }
        let scale = Double(contentScaleFactor)
        guard scale > 0 else { return nil }
        let width = Double(sizeInfo.cell_width_px) / scale
        let height = Double(sizeInfo.cell_height_px) / scale
        guard width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private var prefersNativeSelectionLoupe: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        UserPreferences.useNativeSelectionLoupe
        #else
        false
        #endif
    }

    /// Press-and-drag (capture) mode: the native loupe follows the finger when
    /// enabled; otherwise the custom loupe uses its centered, zero-offset path.
    func showCaptureMagnifier(at point: CGPoint) {
        if prefersNativeSelectionLoupe,
           presentNativeSelectionLoupe(at: point, widget: nil) {
            selectionMagnifierPoint = point
            return
        }
        showCustomSelectionMagnifier(at: point, horizontalOffset: 0)
        if !prefersNativeSelectionLoupe,
           let gesture = loupeLongPressGesture,
           gesture.state == .began || gesture.state == .changed {
            selectionMagnifierView?.onSecondaryClick = { [weak self] in
                self?.beginLoupeSecondaryClick()
            }
        }
    }

    /// Balance the primary press before switching buttons. At a shell prompt a
    /// secondary click is the app's context menu, not terminal mouse reporting.
    private func beginLoupeSecondaryClick() {
        guard loupeSecondaryClick == nil,
              let gesture = loupeLongPressGesture,
              gesture.state == .began || gesture.state == .changed,
              selectionMagnifierPoint != nil else { return }
        let point = gesture.location(in: self)
        selectionMagnifierPoint = point
        stopCaptureAutoScroll()
        if gesture === selectionLongPressGesture {
            if let state = herdrEndpointPane {
                state.endDrag()
            } else {
                sendLoupeMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, at: point)
            }
            isSelecting = false
            selectionStartPoint = nil
        } else {
            sendLoupeMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, at: point)
        }
        mousePressed = false
        selectionMouseDragActive = false

        let captured = herdrEndpointPane?.capturesMouse
            ?? surface.map { ghostty_surface_mouse_captured($0) } ?? false
        if captured {
            loupeSecondaryClick = .mouse
            mousePressed = true
            Self.pressedMouseButton = GHOSTTY_MOUSE_RIGHT
            sendLoupeMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT, at: point)
        } else {
            loupeSecondaryClick = .contextMenu
        }
        let feedback = String(localized: "Right Click")
        showMouseInteractionOverlay(text: feedback)
        UIAccessibility.post(notification: .announcement, argument: feedback)
        triggerHapticFeedback()
    }

    /// Keep position and button events together on the API queue so a quick
    /// drag/release cannot move an enqueued press to the release location.
    private func sendLoupeMouseButton(
        _ action: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e,
        at point: CGPoint
    ) {
        lastMousePosition = point
        if let state = herdrEndpointPane {
            state.mouse(kind: action == GHOSTTY_MOUSE_PRESS ? 0 : 1,
                        button: button == GHOSTTY_MOUSE_RIGHT ? 1 : 0, at: point)
            return
        }
        guard let surface else { return }
        let pixelPoint = viewToPixelCoordinates(point)
        let mods = currentMouseMods()
        // Hold the unretained userdata owner across callbacks; release only on main.
        nonisolated(unsafe) let surfacePtr = surface
        let owner = Unmanaged.passRetained(self)
        Self.ghosttyAPIQueue.async {
            ghostty_surface_mouse_pos(surfacePtr, pixelPoint.x, pixelPoint.y, mods)
            ghostty_surface_mouse_button(surfacePtr, action, button, mods)
            DispatchQueue.main.async { owner.release() }
        }
    }

    private func handleLoupeSecondaryClick(_ gesture: UILongPressGestureRecognizer) -> Bool {
        // A recognizer can reset without delivering another callback after its
        // view leaves the window. Never carry a cancelled click into a new hold.
        if gesture.state == .began {
            if loupeSecondaryClick != nil { hideSelectionMagnifier(animated: false) }
            loupeSecondaryClick = nil
            loupeLongPressGesture = nil
            return false
        }
        guard gesture === loupeLongPressGesture, let click = loupeSecondaryClick else { return false }
        let point = gesture.location(in: self)
        switch gesture.state {
        case .changed:
            guard click != .cancelled else { return true }
            if click == .mouse {
                lastMousePosition = point
                if let state = herdrEndpointPane {
                    state.mouse(kind: 2, button: 1, at: point)
                } else if let surface {
                    let pixelPoint = viewToPixelCoordinates(point)
                    let mods = currentMouseMods()
                    Self.ghosttyAPIQueue.async {
                        ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)
                    }
                }
            }
            updateCaptureMagnifier(at: point)
        case .ended, .cancelled, .failed:
            // hideSelectionMagnifier balances the secondary press, including
            // cancellation. Only a completed hold may open the context menu.
            selectionMagnifierPoint = point
            hideSelectionMagnifier()
            loupeSecondaryClick = nil
            loupeLongPressGesture = nil
            reloadInputViews()
            if click == .contextMenu, gesture.state == .ended {
                presentTransientEditMenu(at: point, fullContextMenu: true)
            }
        default: break
        }
        return true
    }

    func updateCaptureMagnifier(at point: CGPoint) {
        if let loupe = selectionLoupe {
            selectionMagnifierPoint = point
            loupe.move(to: point, caretRect: .null, tracksCaret: false)
        } else {
            updateCustomSelectionMagnifier(at: point, horizontalOffset: 0)
        }
    }

    func showSelectionMagnifier(at point: CGPoint, for handle: Ghostty.SelectionHandlePosition) {
        if prefersNativeSelectionLoupe {
            let widget = handle == .start ? selectionStartHandle : selectionEndHandle
            if presentNativeSelectionLoupe(at: point, widget: widget) {
                selectionMagnifierPoint = point
                syncNativeHandleDragLoupe(touchPoint: point)
                return
            }
        }
        showCustomSelectionMagnifier(at: point, horizontalOffset: Self.handleMagnifierOffset(for: handle))
    }

    private func showCustomSelectionMagnifier(at point: CGPoint, horizontalOffset: CGFloat) {
        guard let window = self.window else { return }

        let magnifier = selectionMagnifierView ?? Ghostty.SelectionMagnifierView()
        if selectionMagnifierView == nil {
            window.addSubview(magnifier)
            selectionMagnifierView = magnifier
        }

        window.bringSubviewToFront(magnifier)
        magnifier.resetPlacement()
        magnifier.center = magnifierCenter(
            for: point,
            horizontalOffset: horizontalOffset,
            magnifier: magnifier,
            in: window
        )
        magnifier.requestSnapshot(
            from: self,
            around: point,
            cellSize: magnifierCellSize(),
            immediately: true
        )
        selectionMagnifierPoint = point
        magnifier.present(animated: true)
    }

    func updateSelectionMagnifier(at point: CGPoint, for handle: Ghostty.SelectionHandlePosition) {
        if selectionLoupe != nil {
            selectionMagnifierPoint = point
            syncNativeHandleDragLoupe(touchPoint: point)
        } else {
            updateCustomSelectionMagnifier(at: point, horizontalOffset: Self.handleMagnifierOffset(for: handle))
        }
    }

    private func updateCustomSelectionMagnifier(at point: CGPoint, horizontalOffset: CGFloat) {
        guard let magnifier = selectionMagnifierView, let window = self.window else { return }
        magnifier.center = magnifierCenter(
            for: point,
            horizontalOffset: horizontalOffset,
            magnifier: magnifier,
            in: window
        )
        magnifier.requestSnapshot(from: self, around: point, cellSize: magnifierCellSize())
        selectionMagnifierPoint = point
    }

    func hideSelectionMagnifier(animated: Bool = true) {
        if loupeSecondaryClick == .mouse, let point = selectionMagnifierPoint {
            sendLoupeMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT, at: point)
            mousePressed = false
            selectionMouseDragActive = false
        }
        if loupeSecondaryClick != nil {
            // Consume the rest of the original hold even if an overlay or tab
            // switch dismissed the loupe before that finger lifted.
            loupeSecondaryClick = .cancelled
        } else {
            loupeLongPressGesture = nil
        }
        selectionMagnifierView?.onSecondaryClick = nil
        selectionMagnifierPoint = nil
        selectionLoupe?.invalidate()
        selectionLoupe = nil

        guard let magnifier = selectionMagnifierView else { return }
        magnifier.dismiss(animated: animated) { [weak self, weak magnifier] in
            guard let magnifier else { return }
            if self?.selectionMagnifierView === magnifier {
                self?.selectionMagnifierView = nil
            }
            magnifier.removeFromSuperview()
        }
    }

    @discardableResult
    private func presentNativeSelectionLoupe(at point: CGPoint, widget: UIView?) -> Bool {
        if let loupe = selectionLoupe {
            loupe.move(to: point, caretRect: .null, tracksCaret: false)
            return true
        }

        selectionLoupe = Ghostty.SelectionLoupe.begin(
            at: point,
            in: self,
            fromSelectionWidgetView: widget
        )
        return selectionLoupe != nil
    }

    private func syncNativeHandleDragLoupe(touchPoint: CGPoint) {
        guard selectionLoupe != nil else { return }
        syncNativeHandleDragLoupe(touchPoint: touchPoint, metrics: selectionHandleMetrics())
    }

    /// Re-target the native loupe at the endpoint nearest the finger. The core
    /// can reorder endpoints when the dragged handle crosses its fixed anchor.
    private func syncNativeHandleDragLoupe(
        touchPoint: CGPoint,
        metrics: SelectionHandleMetrics?
    ) {
        guard let loupe = selectionLoupe else { return }
        guard let metrics else {
            loupe.move(to: touchPoint, caretRect: .null, tracksCaret: false)
            return
        }

        let cellHeight = CGFloat(metrics.cellHeight)
        let startRect = CGRect(
            x: metrics.startPoint.x,
            y: metrics.startPoint.y - cellHeight,
            width: 2,
            height: cellHeight
        )
        let endRect = CGRect(
            x: metrics.endPoint.x,
            y: metrics.endPoint.y,
            width: 2,
            height: cellHeight
        )
        let startDistance = hypot(
            touchPoint.x - startRect.midX,
            touchPoint.y - startRect.midY
        )
        let endDistance = hypot(
            touchPoint.x - endRect.midX,
            touchPoint.y - endRect.midY
        )
        let (caretRect, visible) = startDistance <= endDistance
            ? (startRect, metrics.startVisible)
            : (endRect, metrics.endVisible)

        if visible {
            loupe.move(to: touchPoint, caretRect: caretRect, tracksCaret: true)
        } else {
            loupe.move(to: touchPoint, caretRect: .null, tracksCaret: false)
        }
    }

    /// Approximate viewport cell under a finger point, derived only from the
    /// cell size. Used solely to drive haptic feedback on cell-boundary
    /// crossings during a handle drag — it intentionally ignores scroll offset
    /// and padding because the actual selection is computed by the core, not
    /// here.
    private func approxDragCell(at point: CGPoint) -> (col: Int, row: Int)? {
        guard let sizeInfo = surfaceSize else { return nil }
        let scale = Double(contentScaleFactor)
        let cellW = Double(sizeInfo.cell_width_px) / scale
        let cellH = Double(sizeInfo.cell_height_px) / scale
        guard cellW > 0, cellH > 0 else { return nil }
        return (col: Int(floor(point.x / cellW)), row: Int(floor(point.y / cellH)))
    }

    /// Check if a point (in TerminalView coordinates) hits a handle. Returns which one.
    func hitSelectionHandle(at point: CGPoint) -> Ghostty.SelectionHandlePosition? {
        guard selectionHandlesVisible, let window = self.window else { return nil }
        let windowPoint = convert(point, to: window)
        let hitInset: CGFloat = -30 // expand 30pt in each direction for easier handle targeting
        var candidates: [(position: Ghostty.SelectionHandlePosition, distanceSquared: CGFloat)] = []

        if let h = selectionStartHandle, !h.isHidden,
           h.frame.insetBy(dx: hitInset, dy: hitInset).contains(windowPoint) {
            let dx = windowPoint.x - h.frame.midX
            let dy = windowPoint.y - h.frame.midY
            candidates.append((position: .start, distanceSquared: dx * dx + dy * dy))
        }

        if let h = selectionEndHandle, !h.isHidden,
           h.frame.insetBy(dx: hitInset, dy: hitInset).contains(windowPoint) {
            let dx = windowPoint.x - h.frame.midX
            let dy = windowPoint.y - h.frame.midY
            candidates.append((position: .end, distanceSquared: dx * dx + dy * dy))
        }

        return candidates.min { $0.distanceSquared < $1.distanceSquared }?.position
    }

    /// The handle a drag took hold of. The touch areas of a short selection's
    /// handles overlap, so the view that got the touch can be the wrong one: take
    /// the one nearest to where the finger went down.
    func grabbedSelectionHandle(_ gesture: UIGestureRecognizer) -> Ghostty.SelectionHandlePosition? {
        var point = gesture.location(in: self)
        if let moved = (gesture as? UIPanGestureRecognizer)?.translation(in: self) {
            point.x -= moved.x
            point.y -= moved.y
        }
        return hitSelectionHandle(at: point) ?? (gesture.view as? Ghostty.SelectionHandleView)?.position
    }

    private func makeHandleDragGesture() -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleHandleDragPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        return pan
    }

    // MARK: - Handle Drag Pan

    @objc func handleHandleDragPan(_ gesture: UIPanGestureRecognizer) {
        if herdrEndpointPane != nil { handleEndpointHandleGesture(gesture); return }
        if enclosingTerminalScrollView?.handleParkedSelection(gesture, handle: true) == true { return }
        guard let surface = surface else { return }
        let location = gesture.location(in: self)
        let mods = Ghostty.Input.Mods.none.cMods

        // All of the drag's core calls go through ghosttyAPIQueue in FIFO order.
        // ghostty_surface_mouse_button can block on the termio mailbox, so it has
        // to run off the main thread; if begin/mouse_pos ran inline on main while
        // the release ran async, a prior drag's release could land *after* the
        // next handle's begin and leave the core's click state stale (the second
        // handle would freeze and the selection appear lost). Serializing the
        // whole lifecycle keeps release-before-begin ordering across drags.
        // Each block holds one retain on the view (surface userdata is
        // unretained) and drops it only on main.
        nonisolated(unsafe) let surfacePtr = surface

        switch gesture.state {
        case .began:
            guard let which = grabbedSelectionHandle(gesture) else { return }
            activeHandleDrag = which
            lastDragCell = approxDragCell(at: location)

            #if !os(visionOS)
            selectionFeedbackGenerator.prepare()
            #endif

            showSelectionMagnifier(at: location, for: which)

            // Anchor a native selection drag at the opposite (fixed) endpoint of
            // the current selection, then snap the dragged endpoint to the finger.
            // viewToPixelCoordinates is the identity (the surface knows its content
            // scale), matching every other mouse_pos call site.
            let pixelPoint = viewToPixelCoordinates(location)
            noteTouchSelectionPress(at: location)
            let draggingStart = which == .start
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                _ = ghostty_surface_selection_handle_drag_begin(surfacePtr, draggingStart)
                ghostty_surface_mouse_pos(surfacePtr, pixelPoint.x, pixelPoint.y, mods)
                DispatchQueue.main.async {
                    let view = owner.takeRetainedValue()
                    guard view.activeHandleDrag == which else { return }
                    view.updateSelectionHandlePositions()
                }
            }

        case .changed:
            guard let which = activeHandleDrag else { return }

            if let cell = approxDragCell(at: location) {
                if let last = lastDragCell, last.col != cell.col || last.row != cell.row {
                    #if !os(visionOS)
                    selectionFeedbackGenerator.selectionChanged()
                    #endif
                }
                lastDragCell = cell
            }

            // The magnifier mirrors the live terminal rendering, so update it
            // immediately; the render-driven layout hook keeps refreshing it
            // during a held-finger auto-scroll.
            let magnifierPoint = selectionLoupe == nil
                ? CGPoint(
                    x: max(0, min(location.x, bounds.width)),
                    y: max(0, min(location.y, bounds.height))
                )
                : location
            updateSelectionMagnifier(at: magnifierPoint, for: which)

            // Pass the unclamped finger location so the core's edge test can
            // start auto-scrolling when the finger reaches the top/bottom of the
            // viewport and extend the selection into scrollback.
            let pixelPoint = viewToPixelCoordinates(touchSelectionDragPoint(for: location))
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                ghostty_surface_mouse_pos(surfacePtr, pixelPoint.x, pixelPoint.y, mods)
                DispatchQueue.main.async {
                    let view = owner.takeRetainedValue()
                    guard view.activeHandleDrag == which else { return }
                    view.noteSelectionScrollIndicatorActivity()
                    view.updateSelectionHandlePositions()
                }
            }

        case .ended, .cancelled, .failed:
            activeHandleDrag = nil
            lastDragCell = nil

            hideSelectionMagnifier()

            // End the native drag with a normal left-button release (queued after
            // any final position), which stops any active auto-scroll.
            let endLocation = gesture.state == .ended ? location : nil
            let releasePixelPoint = touchSelectionReleasePoint(for: location).map(viewToPixelCoordinates)
            let owner = Unmanaged.passRetained(self)
            Self.ghosttyAPIQueue.async {
                if let releasePixelPoint {
                    ghostty_surface_mouse_pos(surfacePtr, releasePixelPoint.x, releasePixelPoint.y, mods)
                }
                ghostty_surface_mouse_button(surfacePtr, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods)
                let hasSelection = ghostty_surface_has_selection(surfacePtr)
                DispatchQueue.main.async {
                    let view = owner.takeRetainedValue()
                    guard view.window != nil, view.activeHandleDrag == nil else { return }
                    if hasSelection, let endLocation {
                        view.presentTransientEditMenu(at: endLocation)
                    }
                    view.syncSelectionHandles()
                }
            }

        default:
            break
        }
    }

    // MARK: - Show / Hide / Update

    private func showSelectionHandles(_ metrics: SelectionHandleMetrics) {
        guard let window else { return }
        let handles = [Ghostty.SelectionHandlePosition.start, .end].map { position in
            let handle = Ghostty.SelectionHandleView(position: position)
            handle.addGestureRecognizer(makeHandleDragGesture())
            window.addSubview(handle)
            return handle
        }
        selectionStartHandle = handles[0]
        selectionEndHandle = handles[1]
        selectionHandlesVisible = true
        placeSelectionHandles(metrics)

        for handle in handles {
            handle.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
            handle.alpha = 0
        }
        UIView.animate(
            withDuration: 0.25,
            delay: 0,
            usingSpringWithDamping: 0.7,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction]
        ) {
            for handle in handles {
                handle.transform = .identity
                handle.alpha = 1
            }
        }
    }

    /// For a selection taller than the viewport, the handle whose endpoint is
    /// off screen hides but stays in the window, so a drag on it survives.
    private func placeSelectionHandles(_ metrics: SelectionHandleMetrics) {
        let stemHeight = selectionHandleStemHeight(for: metrics.cellHeight)
        func place(_ handle: Ghostty.SelectionHandleView?, at point: CGPoint, visible: Bool) {
            guard let handle else { return }
            handle.stemHeight = stemHeight
            handle.frame = selectionHandleFrame(
                for: handle.position, anchor: handlePointInWindow(point), stemHeight: stemHeight)
            handle.isHidden = !visible
        }
        place(selectionStartHandle, at: metrics.startPoint, visible: metrics.startVisible)
        place(selectionEndHandle, at: metrics.endPoint, visible: metrics.endVisible)
    }

    private func moveSelectionHandles(_ metrics: SelectionHandleMetrics) {
        UIView.animate(withDuration: 0.05, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.placeSelectionHandles(metrics)
        }
    }

    /// The loupe is not torn down here: the gesture that shows it hides it on
    /// its terminal state.
    func hideSelectionHandles(animated: Bool = true) {
        let handles = [selectionStartHandle, selectionEndHandle].compactMap { $0 }
        // The handles leave the state at once. One shown again during the fade is
        // a new view, which the end of the fade must not touch.
        selectionStartHandle = nil
        selectionEndHandle = nil
        if selectionHandlesVisible { selectionHandlesVisible = false }
        // Disabling cancels a drag in progress, whose handler releases the button
        // the core still holds.
        for handle in handles {
            handle.gestureRecognizers?.forEach { $0.isEnabled = false }
        }
        lastDragCell = nil
        activeHandleDrag = nil

        guard animated, !handles.isEmpty else {
            handles.forEach { $0.removeFromSuperview() }
            return
        }
        UIView.animate(withDuration: 0.2, animations: {
            for handle in handles {
                handle.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
                handle.alpha = 0
            }
        }, completion: { _ in
            handles.forEach { $0.removeFromSuperview() }
        })
    }

    /// Follow the selection while a finger drags it, loupe included.
    func updateSelectionHandlePositions() {
        // The initial drag hides both handles. Refresh its loupe when the
        // viewport or parked selection advances under a stationary finger.
        if isSelecting, activeHandleDrag == nil, let point = selectionMagnifierPoint {
            updateCaptureMagnifier(at: point)
        }
        guard let dragged = activeHandleDrag else {
            syncSelectionHandles()
            return
        }

        // Auto-scroll can carry the fixed endpoint, or for a moment the whole
        // selection, out of the viewport. The handles stay up regardless: the
        // drag lives on one of them.
        guard selectionHandlesVisible, selectionHandlesCanBePresented() else { return }
        let metrics = selectionHandleMetrics()
        if let point = selectionMagnifierPoint {
            if selectionLoupe != nil {
                syncNativeHandleDragLoupe(touchPoint: point, metrics: metrics)
            } else {
                updateCustomSelectionMagnifier(
                    at: point,
                    horizontalOffset: Self.handleMagnifierOffset(for: dragged)
                )
            }
        }
        if let metrics { moveSelectionHandles(metrics) }
    }

    /// Check if a point (in TerminalView coordinates) is inside either selection handle.
    func isPointOnSelectionHandle(_ point: CGPoint) -> Bool {
        return hitSelectionHandle(at: point) != nil
    }

    /// Make the handles, and the menu a selection opened, match the core's
    /// selection. Safe to call at any time; whatever may have changed the
    /// selection, the text under it or the pane's place only has to call this.
    func syncSelectionHandles() {
        guard selectionHandlesCanBePresented() else {
            hideSelectionHandles(animated: false)
            // Search and Compose keep the handles away but not the menu.
            if selectionMenuTarget != nil,
               !isTabVisible || selectionUIExternallyOccluded || selectionUISwipeSuppressed || !hasTerminalTextSelection {
                dismissSelectionMenu()
            }
            return
        }
        // A drag keeps its handles through auto-scroll. Its end syncs again.
        guard activeHandleDrag == nil, tracksSelectionUI else { return }
        // A new touch selection shows its handles once the finger lifts.
        guard !isSelecting else {
            hideSelectionHandles(animated: false)
            return
        }
        // A scroll or pinch puts the handles away until it settles, and syncs then.
        let settling = isPinchingFont || enclosingTerminalScrollView?.isLiveScrolling == true
        guard selectionHandlesVisible || selectionMenuTarget != nil || !settling else { return }
        guard let metrics = selectionHandleMetrics(), metrics.startVisible || metrics.endVisible else {
            hideSelectionHandles(animated: false)
            dismissSelectionMenu()
            // One that only scrolled away gets its handles back with it.
            if !hasTerminalTextSelection { selectionWasTouchInitiated = false }
            return
        }

        if selectionHandlesVisible, selectionStartHandle?.superview !== window {
            hideSelectionHandles(animated: false)
        }
        if selectionHandlesVisible {
            moveSelectionHandles(metrics)
        } else if selectionWasTouchInitiated, !settling {
            showSelectionHandles(metrics)
        }
        if selectionMenuTarget != nil {
            let target = editMenuTarget(for: metrics)
            if target != selectionMenuTarget {
                selectionMenuTarget = target
                editMenuInteraction?.updateVisibleMenuPosition(animated: false)
            }
        }
    }
}

// MARK: - Data Extensions

extension Data {
    /// Returns a hex string representation for debugging (e.g., "1b 5b 36 6e")
    var hexDescription: String {
        return self.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}

// MARK: - Right-Click Handling for Mouse Capture Mode

extension Ghostty.TerminalView {
    /// Display link for polling mouse state during right-click-drag
    private static var rightClickDisplayLink: CADisplayLink?
    /// Initial click position in view coordinates
    private static var rightClickStartPosition: CGPoint = .zero
    /// Initial CGEvent screen position (for calculating delta)
    private static var rightClickStartScreenPosition: CGPoint = .zero
    /// The terminal view currently tracking right-click
    private static weak var rightClickTrackingView: Ghostty.TerminalView?

    /// Start monitoring mouse for right-click drag and release
    /// Called when UIContextMenuInteraction intercepts a right-click in mouse capture mode
    func startRightClickMonitoring() {
        // Remove any existing monitor
        stopRightClickMonitoring()

        Self.rightClickTrackingView = self

        // Use CADisplayLink to poll for mouse state
        // On Mac Catalyst: polls CGEvent for position and button state
        // On iPad: polls for position updates, but release is detected via touchesEnded
        let displayLink = CADisplayLink(target: self, selector: #selector(pollRightClickState))
        displayLink.add(to: .main, forMode: .common)
        Self.rightClickDisplayLink = displayLink
    }

    /// Cached Catalyst scale factor (screen pixels per view point)
    private static var catalystScaleFactor: CGFloat = 0.77  // Default, will be detected

    @objc private func pollRightClickState() {
        guard mousePressed else {
            stopRightClickMonitoring()
            return
        }

        // Get current mouse position and button state
        var currentPosition = Self.rightClickStartPosition
        var isButtonPressed = false

        #if targetEnvironment(macCatalyst)
        // Track movement via CGEvent delta
        if let cgEvent = CGEvent(source: nil), let surface = surface {
            let screenLocation = cgEvent.location

            // Calculate position delta from initial screen position
            // Mac Catalyst scales the window content, so screen deltas need to be
            // divided by the scale factor to get view deltas
            let screenDeltaX = screenLocation.x - Self.rightClickStartScreenPosition.x
            let screenDeltaY = screenLocation.y - Self.rightClickStartScreenPosition.y

            // Convert screen delta to view delta using Catalyst scale factor
            let viewDeltaX = screenDeltaX / Self.catalystScaleFactor
            let viewDeltaY = screenDeltaY / Self.catalystScaleFactor

            currentPosition = CGPoint(
                x: Self.rightClickStartPosition.x + viewDeltaX,
                y: Self.rightClickStartPosition.y + viewDeltaY
            )

            // Send position update
            let mods = currentMouseMods()
            let pixelPoint = viewToPixelCoordinates(currentPosition)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)
        }
        isButtonPressed = CGEventSource.buttonState(.combinedSessionState, button: .right)

        // Check if button was released
        if !isButtonPressed {
            if let surface = surface {
                let mods = currentMouseMods()
                let pixelPoint = viewToPixelCoordinates(currentPosition)
                ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, mods)
                sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
            }
            mousePressed = false
            stopRightClickMonitoring()
        }
        #else
        // On iPad, don't poll for button release - touchesEnded will handle it
        // GCMouse.current is often nil for trackpad, and button state is unreliable
        // The display link keeps running but we rely on touch events for release
        #endif
    }

    /// Stop monitoring mouse events
    func stopRightClickMonitoring() {
        Self.rightClickDisplayLink?.invalidate()
        Self.rightClickDisplayLink = nil
        Self.rightClickTrackingView = nil
    }

    /// Set the starting position for right-click tracking
    func setRightClickStartPosition(_ position: CGPoint) {
        Self.rightClickStartPosition = position

        #if targetEnvironment(macCatalyst)
        // Capture the initial CGEvent screen position for delta calculation
        if let cgEvent = CGEvent(source: nil) {
            Self.rightClickStartScreenPosition = cgEvent.location
        }

        // Try to detect Catalyst scale factor from window
        detectCatalystScaleFactor()
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Detect the Mac Catalyst scale factor by comparing window sizes
    private func detectCatalystScaleFactor() {
        guard let window = self.window else { return }

        // Try to get NSWindow via runtime to compare frame sizes
        // The ratio of NSWindow frame to UIWindow bounds gives us the scale
        if let nsAppClass = NSClassFromString("NSApplication") as? NSObject.Type,
           let sharedApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject,
           let windows = sharedApp.value(forKey: "windows") as? [NSObject],
           let nsWindow = windows.first {

            // Get NSWindow frame (in screen points)
            if let frameValue = nsWindow.value(forKey: "frame") as? NSValue {
                let nsFrame = frameValue.cgRectValue

                // Compare to UIWindow bounds
                let uiFrame = window.bounds

                // The scale is the ratio of NSWindow size to UIWindow size
                if uiFrame.width > 0 && nsFrame.width > 0 {
                    let detectedScale = nsFrame.width / uiFrame.width
                    // Sanity check - Catalyst scale is typically 0.7-0.9
                    if detectedScale > 0.5 && detectedScale < 1.5 {
                        Self.catalystScaleFactor = detectedScale
                    }
                }
            }
        }
    }
    #endif
}

// MARK: - Dimension Overlay SwiftUI View

/// Liquid glass overlay showing terminal dimensions (cols × rows) during pinch-to-zoom.
/// Uses `.glassEffect` on iOS 26+, falls back to `.ultraThinMaterial` on earlier versions.
struct DimensionOverlayView: View {
    let text: String
    var onReset: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Text(text)
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .dimensionOverlayBackground()

            if let onReset {
                Button("Reset", action: onReset)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .dimensionOverlayBackground()
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func dimensionOverlayBackground() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        #if os(visionOS)
        self
            .background(.regularMaterial, in: shape)
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            self
                .glassEffect(.regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
        }
        #endif
    }
}

// MARK: - Input Mode Overlay SwiftUI View

/// Liquid glass overlay showing the active input method name when switching via Globe key.
/// Uses the same glass effect pattern as DimensionOverlayView.
struct InputModeOverlayView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .dimensionOverlayBackground()
    }
}

// MARK: - Apple Pencil Interactions

#if !targetEnvironment(macCatalyst) && !os(visionOS)
extension Ghostty.TerminalView {
    /// How recently the pencil must have touched this view for a barrel tap to
    /// act when hover isn't available (Pencil 2 on non-hover-capable iPads).
    private static let pencilBarrelTapRecency: TimeInterval = 5
}

extension Ghostty.TerminalView: UIPencilInteractionDelegate {
    public func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveTap tap: UIPencilInteraction.Tap
    ) {
        guard UIPencilInteraction.preferredTapAction != .ignore, !mousePressed else { return }

        let point: CGPoint
        if let hoverLocation = tap.hoverPose?.location {
            // Hover-capable hardware reports the pencil's position in this
            // view's coordinates; outside our bounds means another pane owns
            // the tap.
            guard bounds.contains(hoverLocation) else { return }
            point = hoverLocation
        } else {
            // No hover data: only the focused, most recently pencil-touched
            // view responds, and only near the touch in time and space.
            let sinceContact = ProcessInfo.processInfo.systemUptime - lastPencilLocationTimestamp
            guard Self.lastPencilContactView === self,
                  isLogicallyFocused,
                  sinceContact <= Self.pencilBarrelTapRecency,
                  let lastPoint = lastPencilLocation,
                  bounds.contains(lastPoint)
            else { return }
            point = lastPoint
        }

        if let surface = surface, ghostty_surface_mouse_captured(surface) {
            // Instantaneous right press/release; handleMouseDown's right-click
            // path would arm the drag-monitoring machinery instead.
            let pixelPoint = viewToPixelCoordinates(point)
            ghostty_surface_mouse_pos(surface, pixelPoint.x, pixelPoint.y, Ghostty.Input.Mods.none.cMods)
            sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
            sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
        } else {
            requestFocus(at: point)
            presentTransientEditMenu(at: point, fullContextMenu: true)
        }
    }
}

extension Ghostty.TerminalView: UIScribbleInteractionDelegate {
    public func scribbleInteraction(
        _ interaction: UIScribbleInteraction,
        shouldBeginAt location: CGPoint
    ) -> Bool {
        // Scribble assumes it can read back and edit what it wrote, which
        // double-emits words into a write-only terminal. Handwriting stays
        // off; the pencil is pointer/selection input here.
        false
    }
}
#endif
// MARK: - Ancestor Context Menus

#if targetEnvironment(macCatalyst)
extension Ghostty.TerminalView {
    /// Touch types taken from ancestor context menu recognizers, to put back.
    private static let withheldContextMenuTouchTypes = NSMapTable<UIGestureRecognizer, NSArray>.weakToStrongObjects()

    /// SwiftUI keeps a context menu interaction on the root hosting view. It
    /// makes every long press beneath it wait until it has ruled out a menu,
    /// which for a finger on Mac is when the finger lifts. Take the finger
    /// away from it for a touch that lands on the terminal.
    func withholdFingerFromAncestorContextMenus() {
        let finger = NSNumber(value: UITouch.TouchType.direct.rawValue)
        var ancestor = superview
        while let view = ancestor {
            for recognizer in view.gestureRecognizers ?? []
            where recognizer.name?.hasPrefix("com.apple.UIKit.clickPresentation") == true
                && recognizer.allowedTouchTypes.contains(finger) {
                Self.withheldContextMenuTouchTypes.setObject(recognizer.allowedTouchTypes as NSArray, forKey: recognizer)
                recognizer.allowedTouchTypes = recognizer.allowedTouchTypes.filter { $0 != finger }
            }
            ancestor = view.superview
        }
    }

    /// Watches for the last touch to lift so the finger can be given back.
    /// A recognizer, because another recognizer can keep a touch from ever
    /// reaching the view's own touch methods.
    func installTouchLiftObserver() {
        let observer = TouchLiftObserver(target: nil, action: nil)
        observer.cancelsTouchesInView = false
        observer.delaysTouchesEnded = false
        observer.onLift = { Ghostty.TerminalView.returnFingerToAncestorContextMenus() }
        addGestureRecognizer(observer)
    }

    /// Once no touch is left on the terminal, so finger context menus
    /// elsewhere in the window (tabs, sidebar) keep working.
    static func returnFingerToAncestorContextMenus() {
        let table = withheldContextMenuTouchTypes
        for recognizer in table.keyEnumerator().allObjects as? [UIGestureRecognizer] ?? [] {
            if let types = table.object(forKey: recognizer) as? [NSNumber] {
                recognizer.allowedTouchTypes = types
            }
        }
        table.removeAllObjects()
    }
}

/// Never recognizes and never blocks or is blocked; it only reports when the
/// last touch on its view has lifted or been cancelled.
private final class TouchLiftObserver: UIGestureRecognizer {
    var onLift: (() -> Void)?
    private var down = Set<UITouch>()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        down.formUnion(touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lifted(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lifted(touches)
    }

    private func lifted(_ touches: Set<UITouch>) {
        down.subtract(touches)
        guard down.isEmpty else { return }
        onLift?()
        state = .failed
    }

    override func reset() {
        super.reset()
        // UIKit can reset a recognizer without a final touch callback.
        if !down.isEmpty {
            down.removeAll()
            onLift?()
        }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif

#if targetEnvironment(macCatalyst)
/// Reports AppKit's flags-changed events. On Mac a modifier key pressed or
/// released on its own reaches neither `pressesBegan` nor `pressesEnded`, so
/// UIKit gives no other way to notice Command going down over a link.
@MainActor
enum ModifierFlagsMonitor {
    nonisolated static let didChange = Notification.Name("rootshell.modifierFlagsDidChange")
    nonisolated static let flagsKey = "modifierFlags"
    private static var monitor: AnyObject?

    static func installIfNeeded() {
        guard monitor == nil,
              let eventClass = NSClassFromString("NSEvent"),
              let metaclass = object_getClass(eventClass) else { return }
        let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
        guard let implementation = class_getMethodImplementation(metaclass, selector) else { return }
        typealias Handler = @convention(block) (NSObject) -> NSObject?
        typealias AddMonitor = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
        let handler: Handler = { event in
            let flags = event.value(forKey: "modifierFlags") as? UInt ?? 0
            MainActor.assumeIsolated {
                NotificationCenter.default.post(name: didChange, object: nil, userInfo: [flagsKey: flags])
            }
            return event
        }
        // NSEventTypeFlagsChanged is 12.
        monitor = unsafeBitCast(implementation, to: AddMonitor.self)(eventClass, selector, 1 << 12, handler)
    }

    /// NSEvent modifier flags to Ghostty's binding modifiers.
    static func ghosttyMods(_ flags: UInt) -> Ghostty.Input.Mods {
        var mods = Ghostty.Input.Mods.none
        if flags & (1 << 17) != 0 { mods.insert(.shift) }
        if flags & (1 << 18) != 0 { mods.insert(.ctrl) }
        if flags & (1 << 19) != 0 { mods.insert(.alt) }
        if flags & (1 << 20) != 0 { mods.insert(.cmd) }
        return mods
    }
}
#endif
