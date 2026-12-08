//
//  FloatingPaneController.swift
//  rootshell
//
//  A multiplexer whose windows can hold panes floating over the layout: a
//  Rex window's floating layers, or a tmux 3.8 window's floating panes. The
//  cards, pane menus, menu bar and key bindings all go through this, and
//  each backend turns them into its server's own requests.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

/// A floating layer, as the menus list it.
struct FloatingLayerSummary: Identifiable {
    let id: String
    let title: String
    let isMinimized: Bool
}

protocol FloatingPaneController: AnyObject {
    var isActive: Bool { get }
    /// Whether floating panes can be minimized and shown again.
    var supportsMinimizingFloatingPanes: Bool { get }

    /// `tab`'s floating layers, back to front.
    func floatingLayers(of tab: TabModel) -> [FloatingLayerSummary]
    /// The floating layer `view` is in; nil when it is in the layout.
    func floatingLayer(of view: Ghostty.TerminalView) -> String?
    /// Whether `view`, in the layout, may float.
    func canFloat(_ view: Ghostty.TerminalView) -> Bool
    /// What the pane's card is called, as its tab would be.
    func displayTitle(of view: Ghostty.TerminalView) -> String?

    func requestNewFloatingPane(in tab: TabModel)
    /// Floats a pane of the layout, or docks a floating one.
    func requestFloat(_ view: Ghostty.TerminalView)
    func requestRaiseLayer(_ layerID: String, in tab: TabModel)
    func requestCloseLayer(_ layerID: String, in tab: TabModel)

    /// Where `layer`'s card sits in a tab `bounds` big.
    func cardFrame(for layer: SplitTree<SplitPaneView>.Floating, in tab: TabModel, bounds: CGRect) -> CGRect
    /// Moves or resizes a layer from where its card was (`from`) to where it
    /// was dragged (`to`). `completion` hears whether the server took it; on
    /// false the card goes back.
    func requestMoveLayer(_ layerID: String, in tab: TabModel, from start: CGRect, to cardFrame: CGRect,
                          bounds: CGRect, completion: @escaping (Bool) -> Void)

    /// Minimizes layers, or shows them again in front; the last one shown
    /// takes the keyboard.
    func requestLayerStates(_ layerIDs: [String], in tab: TabModel, minimized: Bool)
}

/// A server with no way to hide a floating pane.
extension FloatingPaneController {
    var supportsMinimizingFloatingPanes: Bool { false }
    func requestLayerStates(_ layerIDs: [String], in tab: TabModel, minimized: Bool) {}
}

extension FloatingPaneController {
    func frontFloatingLayer(of tab: TabModel) -> String? {
        floatingLayers(of: tab).last { !$0.isMinimized }?.id
    }

    func requestLayerState(_ layerID: String, in tab: TabModel, minimized: Bool) {
        requestLayerStates([layerID], in: tab, minimized: minimized)
    }

    func requestMinimizeAllFloating(in tab: TabModel) {
        requestLayerStates(floatingLayers(of: tab).filter { !$0.isMinimized }.map(\.id), in: tab, minimized: true)
    }

    func requestShowAllFloating(in tab: TabModel) {
        requestLayerStates(floatingLayers(of: tab).filter(\.isMinimized).map(\.id), in: tab, minimized: false)
    }

    func requestToggleMinimized(in tab: TabModel, from view: Ghostty.TerminalView?) {
        guard let (id, minimized) = minimizeToggle(in: tab, from: view) else { return }
        requestLayerStates([id], in: tab, minimized: minimized)
    }

    func requestToggleAllMinimized(in tab: TabModel) {
        let (ids, minimized) = allMinimizedToggle(in: tab)
        requestLayerStates(ids, in: tab, minimized: minimized)
    }

    /// Minimizes the floating pane `view` is in; from the layout, shows the
    /// top minimized pane again, else minimizes the front one.
    func minimizeToggle(in tab: TabModel, from view: Ghostty.TerminalView?) -> (id: String, minimized: Bool)? {
        if let own = view.flatMap({ floatingLayer(of: $0) }) { return (own, true) }
        if let hidden = floatingLayers(of: tab).last(where: \.isMinimized) { return (hidden.id, false) }
        return frontFloatingLayer(of: tab).map { ($0, true) }
    }

    /// Minimizes every shown floating pane, or shows them all when none is.
    func allMinimizedToggle(in tab: TabModel) -> (ids: [String], minimized: Bool) {
        let layers = floatingLayers(of: tab)
        let shown = layers.filter { !$0.isMinimized }.map(\.id)
        return shown.isEmpty ? (layers.map(\.id), false) : (shown, true)
    }
}

enum FloatingPanes {
    /// `tab`'s live controller, when its window can hold floating panes.
    static func controller(forTab tab: TabModel) -> (any FloatingPaneController)? {
        if tab.isRexWindow, let controller = RexController.controller(forTab: tab), controller.isActive {
            return controller
        }
        if tab.isTmuxWindow, let controller = TmuxController.controller(forWindowTab: tab), controller.isActive,
           controller.supportsFloatingPanes(in: tab) {
            return controller
        }
        return nil
    }

    static var untitled: String {
        String(localized: "Floating Pane", comment: "Title of a floating pane with no title")
    }

    /// A floating pane's logo, as its tab would show it.
    static func mark(of pane: Ghostty.TerminalView) -> BrandMark? {
        let store = SettingsStore.shared
        return AgentBrandMark.logoMark(
            agentID: pane.presentation.detectedAgentRow?.agentID, presentation: pane.presentation,
            agentMarks: store.value(Settings.CodingAgents.attentionBadges),
            programIcons: store.value(Settings.Tabs.programIcons))
    }
}

extension Ghostty.TerminalView {
    /// This pane's controller and tab, when its window can hold floating panes.
    var floatingPaneContext: (controller: any FloatingPaneController, tab: TabModel)? {
        if rexPaneBinding != nil, let controller = RexController.controller(for: self), controller.isActive,
           let tab = controller.tab(of: self) {
            return (controller, tab)
        }
        if let binding = tmuxPaneBinding,
           let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface), controller.isActive,
           let tab = controller.windowTab(windowId: binding.windowId), controller.supportsFloatingPanes(in: tab) {
            return (controller, tab)
        }
        return nil
    }
}
