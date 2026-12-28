// Copyright (c) 2026 Kit Knox / Rootshell LLC

import SwiftUI
import UIKit

extension OverlayKeyEvent {
    var gatewayShortcut: String { PositionalKeyMap.shortcutKey(for: characters) }

    var isGatewayNavigation: Bool {
        switch keyCode {
        case .keyboardUpArrow, .keyboardDownArrow, .keyboardHome, .keyboardEnd: return true
        default: return ["j", "k"].contains(gatewayShortcut)
        }
    }
}

extension ServerGateway {
    var showsGatewayKeys: Bool { KeyboardTracker.shared.isHardwareKeyboard || gatewayNavigatedByKey }

    /// UIKit can keep the alert or sheet in the hierarchy throughout its
    /// dismissal. Recheck ownership on every attempt, including tab switches.
    func restoreGatewayFocus(attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 0.05)) { [weak self] in
            guard let self, !self.didEnd, !self.isPresentingGatewayDialog,
                  let model = self.tabsModel, !model.overlayOwnsKeyboard,
                  let pane = model.selectedTab?.focusedPane, pane.uuid == self.gatewayUUID,
                  pane.asTerminal?.overlayOwnsKeyboard != true,
                  pane.isLogicallyFocused, let window = pane.window, !pane.isFirstResponder else { return }
            if window.isKeyWindow, window.rootViewController?.presentedViewController == nil,
               pane.canBecomeFirstResponder, pane.becomeFirstResponder() { return }
            if attempt < 24 { self.restoreGatewayFocus(attempt: attempt + 1) }
        }
    }

    @discardableResult
    func handleGatewayKey(_ event: OverlayKeyEvent) -> Bool {
        guard event.modifiers.intersection([.command, .control, .alternate, .shift]).isEmpty,
              tabsModel?.selectedTab?.focusedPane?.uuid == gatewayUUID,
              !isPresentingGatewayDialog, !didEnd else { return false }
        if event.isGatewayNavigation {
            guard isActive else { return false }
            let ids = gatewayRowIDs
            guard !ids.isEmpty else { return false }
            gatewayNavigatedByKey = true
            switch event.keyCode {
            case .keyboardHome: gatewaySelection = ids.first
            case .keyboardEnd: gatewaySelection = ids.last
            default:
                let index = gatewaySelection.flatMap { ids.firstIndex(of: $0) } ?? 0
                let forward = event.keyCode == .keyboardDownArrow || event.gatewayShortcut == "j"
                gatewaySelection = ids[(index + (forward ? 1 : -1) + ids.count) % ids.count]
            }
            return true
        }
        switch event.keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: return performGatewayAction("return")
        default: return performGatewayAction(event.gatewayShortcut)
        }
    }
}

extension View {
    func gatewayRow(_ id: String, controller: any ServerGateway) -> some View {
        onScrollVisibilityChange(threshold: 0.99) { visible in
            if visible { controller.visibleGatewayRows.insert(id) }
            else { controller.visibleGatewayRows.remove(id) }
        }
        // Removal during reconnect may not send a visibility change.
        .onDisappear { controller.visibleGatewayRows.remove(id) }
        .id(id)
    }
}

func gatewayHint(_ key: String, _ label: LocalizedStringResource) -> some View {
    KeyHintBadge(key: key, label: String(localized: label), labelStyle: .secondary)
}
