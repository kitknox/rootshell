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
final class RexWheelGestureRecognizer: UIPanGestureRecognizer {
    private weak var terminal: Ghostty.TerminalView?
    private var steps = RexWheelSteps()
    /// Held for the whole scroll, so letting go of a modifier halfway does
    /// not turn the rest of it into scrolling.
    private var heldModifiers: UIKeyModifierFlags = []

    init(terminal: Ghostty.TerminalView) {
        self.terminal = terminal
        super.init(target: nil, action: nil)
        allowedScrollTypesMask = [.continuous, .discrete]
        maximumNumberOfTouches = 0
        addTarget(self, action: #selector(scrolled))
    }

    override func shouldReceive(_ event: UIEvent) -> Bool {
        guard event.type == .scroll else { return false }
        if state == .began || state == .changed { return super.shouldReceive(event) }
        guard terminal?.hasRexWheelBinding(modifiers: event.modifierFlags) == true else { return false }
        heldModifiers = event.modifierFlags
        return super.shouldReceive(event)
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        preventedGestureRecognizer is UIPanGestureRecognizer
    }

    @objc private func scrolled() {
        switch state {
        case .began, .changed:
            if state == .began { steps = RexWheelSteps() }
            let translation = translation(in: view)
            setTranslation(.zero, in: view)
            guard let terminal else { return }
            let modifiers = heldModifiers
            for key in steps.keys(for: translation, isBound: { terminal.hasRexWheelBinding($0, modifiers: modifiers) }) {
                terminal.takeRexWheelStep(key, modifiers: modifiers)
            }
        default:
            break
        }
    }
}

extension RexKeyStroke.Mods {
    init(_ flags: UIKeyModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.ctrl) }
        if flags.contains(.alternate) { insert(.alt) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.cmd) }
    }
}
