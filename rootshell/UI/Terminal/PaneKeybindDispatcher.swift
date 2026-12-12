//
//  PaneKeybindDispatcher.swift
//  rootshell
//
//  App shortcuts for a focused non-terminal pane. Where no menu bar carries
//  them (iPadOS before 26, visionOS) the pane registers these key commands
//  itself; each posts the same notification a terminal's binding would.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

@MainActor
enum PaneKeybindDispatcher {
    /// Key commands for app actions, tagged with the action's raw value.
    /// Terminal actions, control characters, sequences and bare special keys
    /// are left to the pane.
    static func appKeyCommands(selector: Selector) -> [UIKeyCommand] {
        KeybindManager.shared.activeBindings.compactMap { binding in
            let action = binding.action
            guard !action.isTerminalAction, !action.isControlCharacter, !action.isBrowserPaneAction,
                  action.notificationName != nil || floatingActions.contains(action),
                  !binding.sequence.isSequence, let trigger = binding.sequence.first,
                  !trigger.uiModifierFlags.isEmpty else { return nil }
            let command = UIKeyCommand(action: selector, input: trigger.uiKeyInput,
                                       modifierFlags: trigger.uiModifierFlags, propertyList: action.rawValue)
            command.wantsPriorityOverSystemBehavior = action.needsSystemPriority
            return command
        }
    }

    private static let floatingActions: Set<KeybindAction> = [
        .new_floating_pane, .toggle_floating_pane, .toggle_floating_pane_minimized, .toggle_all_floating_panes_minimized,
    ]

    /// Runs an app action for `pane`, as a terminal's binding would.
    static func perform(_ action: KeybindAction, parameter: String? = nil, from pane: SplitPaneView) {
        switch action {
        case .new_floating_pane: pane.menuNewFloatingPane(nil); return
        case .toggle_floating_pane: pane.menuFloatPane(nil); return
        case .toggle_floating_pane_minimized: pane.menuToggleFloatingPaneMinimized(nil); return
        case .toggle_all_floating_panes_minimized: pane.menuToggleAllFloatingPanesMinimized(nil); return
        default: break
        }
        if let browser = pane as? BrowserPaneView {
            switch action {
            case .increase_font_size: browser.stepZoom(1); return
            case .decrease_font_size: browser.stepZoom(-1); return
            case .reset_font_size: browser.setZoom(1); return
            case .start_search: browser.presentFind(); return
            default: break
            }
        }
        guard let name = action.notificationName else { return }
        var userInfo: [String: Any] = [:]
        if let direction = action.splitDirection { userInfo["direction"] = direction }
        if let index = action.tabIndex { userInfo["tabIndex"] = index }
        switch action {
        case .new_tab, .new_window, .close_tab:
            if let connection = pane as? any ConnectionPane { userInfo["windowId"] = connection.windowId }
            if action == .close_tab { userInfo[GhosttyCommandRouting.userInitiatedCloseSplitKey] = true }
        case .open_profile:
            if let parameter { userInfo["profileID"] = parameter }
        case .new_browser, .new_private_browser, .new_floating_browser:
            userInfo[BrowserPageRequest.userInfoKey] = BrowserPageRequest(action: action)
        default:
            break
        }
        NotificationCenter.default.post(name: name, object: pane, userInfo: userInfo.isEmpty ? nil : userInfo)
    }
}
