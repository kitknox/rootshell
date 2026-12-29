//
//  RexHostPaneView.swift
//  rootshell
//
//  The pane a Rex connection hangs off when no terminal carries it: it shows
//  the connection's state and the server's sessions.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Combine
import SwiftUI
import UIKit

final class RexHostPaneView: SplitPaneView {
    let endpoint: RexEndpoint
    private(set) weak var controller: RexController?
    private var host: UIHostingController<RexHostView>?
    private var bindingChanges: AnyCancellable?
    private var cachedCommands: [UIKeyCommand]?
    /// Closes this pane's tab, which ends the connection.
    var onDisconnect: (() -> Void)?

    init(endpoint: RexEndpoint, uuid: UUID = UUID()) {
        self.endpoint = endpoint
        super.init(uuid: uuid, frame: .zero)
        // The hosted view draws the themed background.
        backgroundColor = .clear
        bindingChanges = KeybindManager.shared.keybindsDidChange.sink { [weak self] in
            self?.cachedCommands = nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func bind(_ controller: RexController) {
        self.controller = controller
        installHostIfNeeded()
        if canBecomeFirstResponder { becomeFirstResponder() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        installHostIfNeeded()
        if canBecomeFirstResponder { becomeFirstResponder() }
    }

    private var overlayOwnsKeyboard = false
    private var heldActions: Set<UIKeyboardHIDUsage> = []

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { heldActions.removeAll() }
        return resigned
    }

    override var canBecomeFirstResponder: Bool {
        window != nil && isLogicallyFocused && !overlayOwnsKeyboard
            && controller?.page?.pane === self
            && controller?.isPresentingGatewayDialog == false
            && window?.rootViewController?.presentedViewController == nil
    }

    override func focusDidChange(_ focused: Bool, skipResign: Bool = false) -> Bool {
        if focused { return canBecomeFirstResponder && becomeFirstResponder() }
        if !skipResign && isFirstResponder { _ = resignFirstResponder() }
        return false
    }

    override func setOverlayOwnsKeyboard(_ owns: Bool) {
        guard overlayOwnsKeyboard != owns else { return }
        overlayOwnsKeyboard = owns
        if owns {
            _ = focusDidChange(false)
        } else {
            controller?.restoreGatewayFocus()
        }
    }

    private lazy var gatewayCommands: [UIKeyCommand] = {
        let inputs = [
            UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
            UIKeyCommand.inputHome, UIKeyCommand.inputEnd, "j", "k",
        ]
        return inputs.map { input in
            let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(handleGatewayKey(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }()

    override var keyCommands: [UIKeyCommand]? {
        guard canBecomeFirstResponder else { return nil }
        if let cachedCommands { return cachedCommands }
        let navigation = KeybindManager.shared.activeBindings.compactMap { binding -> UIKeyCommand? in
            guard Self.isTabNavigation(binding.action), !binding.sequence.isSequence,
                  let trigger = binding.sequence.first else { return nil }
            let command = UIKeyCommand(action: #selector(handleTabCommand(_:)), input: trigger.uiKeyInput,
                                       modifierFlags: trigger.uiModifierFlags, propertyList: binding.action.rawValue)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        let commands = navigation + gatewayCommands
        cachedCommands = commands
        return commands
    }

    private static func isTabNavigation(_ action: KeybindAction) -> Bool {
        action == .previous_tab || action == .next_tab || action.tabIndex != nil
    }

    @objc private func handleTabCommand(_ command: UIKeyCommand) {
        guard canBecomeFirstResponder, let raw = command.propertyList as? String,
              let action = KeybindAction(rawValue: raw) else { return }
        PaneKeybindDispatcher.perform(action, from: self)
    }

    // Only navigation uses repeating key commands. One-shot actions (including
    // both Return keys) run on the initial press, as on a covered terminal.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        for press in presses {
            guard canBecomeFirstResponder, let key = press.key else { continue }
            // Catalyst can deliver shifted punctuation as a raw bracket press.
            if let trigger = KeyTrigger(press: press) {
                let manager = KeybindManager.shared
                let resolved = trigger.resolvingShiftedSymbol { manager.action(for: $0) != nil || manager.isSequencePrefix($0) }
                if let action = manager.action(for: resolved), Self.isTabNavigation(action) {
                    PaneKeybindDispatcher.perform(action, from: self)
                    remaining.remove(press)
                    continue
                }
            }
            if heldActions.contains(key.keyCode) {
                remaining.remove(press)
                continue
            }
            let input = OverlayKeyEvent(key)
            if controller?.handleGatewayKey(input) == true {
                if isFirstResponder && !input.isGatewayNavigation { heldActions.insert(key.keyCode) }
                remaining.remove(press)
            }
        }
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { if let key = press.key { heldActions.remove(key.keyCode) } }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { if let key = press.key { heldActions.remove(key.keyCode) } }
        super.pressesCancelled(presses, with: event)
    }

    @objc private func handleGatewayKey(_ command: UIKeyCommand) {
        guard canBecomeFirstResponder, let input = command.input else { return }
        let event = OverlayKeyEvent(keyCommand: command)
            ?? OverlayKeyEvent(keyCode: .keyboardErrorUndefined, modifiers: command.modifierFlags, characters: input)
        controller?.handleGatewayKey(event)
    }

    private func installHostIfNeeded() {
        guard host == nil, window != nil, let controller else { return }
        let content = RexHostView(controller: controller, pageID: uuid, disconnect: { [weak self] in self?.onDisconnect?() })
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        var responder: UIResponder? = next
        while responder != nil, !(responder is UIViewController) { responder = responder?.next }
        let parent = responder as? UIViewController
        parent?.addChild(host)
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        host.didMove(toParent: parent)
        self.host = host
    }

    override func prepareForAttachment(to parentViewController: UIViewController?) -> Bool {
        guard let host else { return true }
        guard let parentViewController else { return false }
        host.rehome(under: parentViewController)
        return true
    }

    override func prepareForClose() {
        if controller?.gatewayUUID == uuid {
            controller?.stop()
        } else if controller?.promptPageID == uuid {
            controller?.cancelPrompts()
        }
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        host = nil
    }
}

extension RexController: ServerGateway {
    var gatewayRowIDs: [String] { sessionList.ids }

    func performGatewayAction(_ key: String) -> Bool {
        if key == "r" {
            if isActive { refreshSessions() }
            else if phase != .connecting { retryNow() }
            return true
        }
        guard isActive else { return false }
        if key == "n" {
            createSession(label: nil)
            return true
        }
        if key == "a" {
            if canJoinAll { joinAllSessions() }
            return true
        }
        guard let id = gatewaySelection else { return false }
        switch key {
        case "return": attachSession(id)
        case "e": renameRequest = id
        case "x": closeRequest = id
        case "t": if attachedSessionIDs.contains(id) { requestNewWindow(inSession: id) }
        case "d": if attachedSessionIDs.contains(id) { detachSession(id) }
        default: return false
        }
        return true
    }
}
