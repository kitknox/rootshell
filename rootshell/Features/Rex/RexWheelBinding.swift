//
//  RexWheelBinding.swift
//  rootshell
//
//  Mouse wheel and trackpad scrolling as key bindings: with modifiers held
//  that the server's configuration binds to the wheel (`ctrl+wheelup`), a
//  scroll over a Rex pane runs the binding on that pane, focused or not.
//  Any other scroll is left to the terminal.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

/// A scroll-only pan that sees an event only when its modifiers have a wheel
/// binding, so every other scroll reaches the terminal undelayed.
final class RexWheelGestureRecognizer: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var terminal: Ghostty.TerminalView?
    private var steps = RexWheelSteps()
    /// Held for the whole scroll, so letting go of a modifier halfway does
    /// not turn the rest of it into scrolling.
    private var heldModifiers: RexWheelModifiers?

    init(terminal: Ghostty.TerminalView) {
        self.terminal = terminal
        super.init(target: nil, action: nil)
        allowedScrollTypesMask = [.continuous, .discrete]
        maximumNumberOfTouches = 0
        delegate = self
        addTarget(self, action: #selector(scrolled))
    }

    override func shouldReceive(_ event: UIEvent) -> Bool {
        guard event.type == .scroll else { return false }
        if state == .began || state == .changed { return super.shouldReceive(event) }
        guard let modifiers = terminal?.rexWheelModifiers(for: event.modifierFlags) else { return false }
        heldModifiers = modifiers
        return super.shouldReceive(event)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let heldModifiers else { return false }
        return terminal?.isRexBoundScroll(self, modifiers: heldModifiers) == true
    }

    override func reset() {
        super.reset()
        heldModifiers = nil
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        preventedGestureRecognizer is UIPanGestureRecognizer
    }

    @objc private func scrolled() {
        switch state {
        case .began, .changed:
            guard let terminal, let modifiers = heldModifiers else { return }
            if state == .began { steps = RexWheelSteps(mods: modifiers.mods) }
            let keys = terminal.rexWheelKeys(for: self, modifiers: modifiers, steps: &steps)
            setTranslation(.zero, in: view)
            for key in keys {
                terminal.takeRexWheelStep(key, modifiers: modifiers)
            }
        default:
            break
        }
    }
}
