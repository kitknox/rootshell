//
//  TerminalView+SwipeGestures.swift
//  rootshell
//
//  Single source of truth for resolving and dispatching a horizontal swipe
//  on the terminal. The iOS direct-touch handlers in TerminalViewGestures.swift
//  and the Mac Catalyst trackpad pan handler in TerminalViewScroll.swift both
//  funnel through `performSwipeBinding(_:)`, so any user customization in
//  SwipeGestureManager applies identically across platforms.
//

import Foundation
import UIKit

extension Ghostty.TerminalView {
    /// Resolve the user's binding for the given direction and execute it.
    /// App-action presets post a notification (preserving the legacy tab-switch
    /// behavior); sequence presets and custom sequences write to the terminal
    /// via the shared `sendSequenceSteps` helper.
    func performSwipeBinding(_ direction: SwipeDirection, area: TerminalSwipeArea? = nil) {
        let binding = SwipeGestureManager.shared.binding(for: direction, area: area)
        if !binding.isDisabled { showSwipeArea(area) }
        switch binding {
        case .preset(let preset):
            performSwipePreset(preset)
        case .sequence(let steps):
            guard !steps.isEmpty else { return }
            triggerHapticFeedback()
            sendSequenceSteps(steps)
        case .customKeyRef(let id):
            guard let key = KeyboardToolbarManager.shared.customKey(for: id) else { return }
            triggerHapticFeedback()
            guard key.showsKeyboardOnce else { sendSequenceSteps(key.sequence); return }
            sendSequenceSteps(key.sequence) { [weak self] in
                self?.keyboardAccessoryController?.beginOneShotKeyboard()
            }
        }
    }

    func performSwipePreset(_ preset: SwipeGesturePreset) {
        if preset == .none { return }
        if preset == .toggleTrackpadCursor {
            triggerHapticFeedback()
            toggleTrackpadCursor()
            return
        }
        // Pane presets move in the split host, or switch tabs from a lone pane or with Shift.
        if preset.isPaneCycle, !swipesTabsWithShift, let host = enclosingSplitHost, host.swipeablePanes.count > 1 {
            host.paneSwipe.step(forward: preset == .nextPane)
            return
        }
        let preset = preset.tabFallback ?? preset
        // App-action presets post a notification; sequence presets write to the terminal.
        if let name = preset.notificationName {
            triggerHapticFeedback()
            NotificationCenter.default.post(name: name, object: self)
            return
        }
        if let steps = preset.resolvedSequence(using: discoveredMultiplexerSwipeBindings), !steps.isEmpty {
            triggerHapticFeedback()
            sendSequenceSteps(steps)
        }
    }
}
