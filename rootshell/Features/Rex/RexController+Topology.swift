//
//  RexController+Topology.swift
//  rootshell
//
//  Projects a session's view into tabs and split panes: one tab for each
//  window, one terminal view for each terminal block, the window's layout
//  as the tab's split tree.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

extension RexController {

    /// Applies a view unless a newer one is already shown.
    func apply(_ view: RexSessionView) {
        guard let tabsModel, attachedSessionIDs.contains(view.sessionId) else { return }
        if let current = views[view.sessionId], current.revision >= view.revision { return }
        let first = views[view.sessionId] == nil
        views[view.sessionId] = view
        windowCounts[view.sessionId] = view.windows.count
        RexLastSessionStore.setSessionID(view.sessionId, for: endpoint.storeKey)

        var liveWindows: Set<String> = []
        var liveBlocks: Set<String> = []
        var previous: TabModel?
        for window in view.windows {
            liveWindows.insert(window.windowId)
            let tab = ensureTab(for: window, in: view, after: previous)
            previous = tab
            for block in window.blocks where block.isTerminal {
                liveBlocks.insert(block.blockId)
                ensurePane(for: block, in: tab, sessionID: view.sessionId)
                if let owner = block.owner { blockOwners[block.blockId] = owner } else { blockOwners[block.blockId] = nil }
            }
            applyLayout(of: window, to: tab)
        }
        prune(sessionID: view.sessionId, windows: liveWindows, blocks: liveBlocks)
        orderTabs(of: view)

        let selectionIsGateways = tabsModel.selectedTabID == nil || tabsModel.selectedTabID == gatewayTabID
        if let restored = restoreSelectedWindowID {
            // A relaunch waits for the window that was selected rather than
            // settling on another session's active one.
            if let tab = tabs[restored] {
                restoreSelectedWindowID = nil
                if selectionIsGateways {
                    tabsModel.selectedTabID = tab.id
                    tabsModel.pendingScrollToTabID = tab.id
                }
            }
        } else if first, let active = view.activeWindowId, let tab = tabs[active], selectionIsGateways {
            // The server's active window is followed only when the session
            // is first shown; after that the selection is this window's own.
            tabsModel.selectedTabID = tab.id
            tabsModel.pendingScrollToTabID = tab.id
        }
        if let pending = pendingSelection, let tab = tabs[pending] {
            pendingSelection = nil
            tabsModel.selectedTabID = tab.id
            tabsModel.pendingScrollToTabID = tab.id
        }
        refreshGatewayVisibility()
    }

    // MARK: - Tabs

    /// A new tab goes after `previous`, the tab of the window before it in
    /// the session, so it joins its session rather than trailing every tab.
    private func ensureTab(for window: RexWindow, in view: RexSessionView, after previous: TabModel?) -> TabModel {
        let label = window.hasDefaultLabel ? nil : window.label
        if let existing = tabs[window.windowId], tabsModel?.tabs.contains(where: { $0 === existing }) == true {
            existing.rexSessionLabel = view.label
            if existing.rexWindowLabel != label {
                existing.rexWindowLabel = label
                if let label { existing.applyResolvedTitle(label) } else { existing.startObserving() }
            }
            return existing
        }
        let tab = TabModel(windowId: hostWindowId)
        tab.isRexWindow = true
        tab.rexGatewayUUID = gatewayUUID
        tab.rexSessionId = view.sessionId
        tab.rexSessionLabel = view.label
        tab.rexWindowId = window.windowId
        tab.rexWindowLabel = label
        if let label { tab.title = label }
        tabs[window.windowId] = tab
        if let tabsModel {
            if let previous, let index = tabsModel.tabs.firstIndex(where: { $0 === previous }) {
                tabsModel.tabs.insert(tab, at: index + 1)
            } else {
                tabsModel.tabs.append(tab)
            }
        }
        return tab
    }

    /// Puts a session's tabs in the server's window order, in the places
    /// those tabs already hold among the window's other tabs.
    private func orderTabs(of view: RexSessionView) {
        guard let tabsModel else { return }
        let wanted = view.windows.compactMap { tabs[$0.windowId] }
        let wantedIDs = Set(wanted.map(\.id))
        let slots = tabsModel.tabs.indices.filter { wantedIDs.contains(tabsModel.tabs[$0].id) }
        guard slots.count == wanted.count,
              zip(slots, wanted).contains(where: { tabsModel.tabs[$0] !== $1 }) else { return }
        var reordered = tabsModel.tabs
        for (slot, tab) in zip(slots, wanted) { reordered[slot] = tab }
        tabsModel.tabs = reordered
    }

    // MARK: - Panes

    private func ensurePane(for block: RexBlock, in tab: TabModel, sessionID: String) {
        let binding = Ghostty.TerminalView.RexPaneBinding(
            gatewayUUID: gatewayUUID, sessionID: sessionID, blockID: block.blockId)
        if let existing = paneViews[block.blockId] {
            if existing.rexPaneBinding != binding { existing.rexPaneBinding = binding }
            if existing.containingTabID != tab.id { existing.containingTabID = tab.id }
            return
        }
        guard let ghosttyApp, let tabsModel else { return }
        let view = Ghostty.TerminalView(app, ghosttyApp: ghosttyApp, connectionConfig: .local(), windowId: hostWindowId)
        view.setOverlayOwnsKeyboard(tabsModel.overlayOwnsKeyboard)
        view.rexPaneBinding = binding
        view.containingTabID = tab.id
        view.setOcclusion(tabsModel.selectedTabID == tab.id)
        paneViews[block.blockId] = view
    }

    private func applyLayout(of window: RexWindow, to tab: TabModel) {
        guard let tabsModel, let layout = window.tiledLayer?.layout, let root = buildNode(layout) else { return }
        var zoomed: SplitTree<SplitPaneView>.Node?
        if let block = window.tiledZoomedBlockId, let view = paneViews[block] {
            zoomed = .leaf(view: view)
        }
        let tree = SplitTree<SplitPaneView>(root: root, zoomed: zoomed)
        let structureChanged = tab.splitTree.structuralIdentity != tree.structuralIdentity
        if tab.splitTree.root != tree.root || tab.splitTree.zoomed != tree.zoomed {
            tab.splitTree = tree
        }
        if tabsModel.selectedTabID == tab.id, !Ghostty.isAppBackgroundedAtomic {
            for view in tab.splitTree.terminalLeaves { view.setOcclusion(true) }
        }
        // The tab keeps its own focused pane while that pane is still in it;
        // the server's choice fills in when there is none.
        let surviving = tab.focusedTerminal.flatMap { root.node(view: $0) != nil ? $0 : nil }
        let serverFocus = window.focusedBlockId.flatMap { paneViews[$0] }.flatMap { root.node(view: $0) != nil ? $0 : nil }
        if let view = surviving ?? serverFocus ?? tree.first?.asTerminal,
           tab.focusedPane !== view || (structureChanged && tabsModel.selectedTabID == tab.id) {
            focusPane(view, in: tab)
        }
    }

    private func buildNode(_ node: RexLayoutNode) -> SplitTree<SplitPaneView>.Node? {
        switch node {
        case .block(let id, _):
            return paneViews[id].map { .leaf(view: $0) }
        case .split(_, let horizontal, let ratio, let before, let after, _):
            // A block with no pane here (not a terminal) gives its space to
            // its neighbor.
            guard let left = buildNode(before) else { return buildNode(after) }
            guard let right = buildNode(after) else { return left }
            return .split(.init(
                direction: horizontal ? .horizontal : .vertical,
                ratio: min(max(ratio, 0.05), 0.95),
                left: left,
                right: right
            ))
        }
    }

    /// Makes `view` the tab's focused pane, and the first responder when the
    /// tab is the one showing.
    func focusPane(_ view: Ghostty.TerminalView, in tab: TabModel) {
        guard let tabsModel else { return }
        let previous = tab.focusedTerminal
        tab.focusedTerminal = view
        guard tabsModel.selectedTabID == tab.id else {
            for pane in [previous, view].compactMap({ $0 }) where pane.containingTabID == tab.id {
                pane.isLogicallyFocused = false
                pane.shouldBecomeFirstResponderWhenReady = false
                pane.clearStaleGhosttyFocus()
            }
            return
        }
        for other in paneViews.values where other !== view {
            other.isLogicallyFocused = false
            other.shouldBecomeFirstResponderWhenReady = false
            other.clearStaleGhosttyFocus()
        }
        view.setOverlayOwnsKeyboard(tabsModel.overlayOwnsKeyboard)
        view.isLogicallyFocused = true
        view.shouldBecomeFirstResponderWhenReady = true
        let acquired = view.reassertFirstResponderIfFocused()
        if acquired { view.shouldBecomeFirstResponderWhenReady = false }
        if let previous, previous !== view {
            _ = previous.focusDidChange(false, skipResign: acquired)
        }
    }

    // MARK: - Removal

    private func prune(sessionID: String, windows: Set<String>, blocks: Set<String>) {
        guard let tabsModel else { return }
        // The close effect draws a tab's last frame, so it starts while the
        // closing tab's panes still have their renderers.
        let staleTabs = tabs.filter { $0.value.rexSessionId == sessionID && !windows.contains($0.key) }
        for tab in staleTabs.values { tab.playCloseEffect() }

        let staleBlocks = paneViews.filter { blockID, view in
            view.rexPaneBinding?.sessionID == sessionID && !blocks.contains(blockID)
        }
        for (blockID, view) in staleBlocks { retirePane(view, blockID: blockID) }

        guard !staleTabs.isEmpty else { return }
        let removed = Set(staleTabs.values.map(\.id))
        let selected = tabsModel.selectedTabID
        let neighbor = selected.flatMap { removed.contains($0) ? tabsModel.groupedCloseNeighbor(for: $0) : nil }
        tabsModel.tabs.removeAll { removed.contains($0.id) }
        for windowID in staleTabs.keys { tabs.removeValue(forKey: windowID) }
        if let selected, removed.contains(selected) {
            let visible = tabsModel.tabs.filter { !$0.isHiddenTmuxWindow }
            tabsModel.selectedTabID = visible.first(where: { $0.id == neighbor })?.id
                ?? visible.first(where: { $0.rexGatewayUUID == gatewayUUID && $0.isRexWindow })?.id
                ?? gatewayTabID
                ?? visible.first?.id
            tabsModel.pendingScrollToTabID = tabsModel.selectedTabID
        }
    }

    func removeSession(_ sessionID: String) {
        views.removeValue(forKey: sessionID)
        windowCounts.removeValue(forKey: sessionID)
        prune(sessionID: sessionID, windows: [], blocks: [])
    }

    func pruneAll() {
        for sessionID in Set(tabs.values.compactMap(\.rexSessionId)) {
            prune(sessionID: sessionID, windows: [], blocks: [])
        }
        views.removeAll()
        windowCounts.removeAll()
    }

    private func retirePane(_ view: Ghostty.TerminalView, blockID: String) {
        blockStreams.removeValue(forKey: blockID)?.stop(end: true)
        paneSessions.removeValue(forKey: blockID)?.endedRemotely()
        paneViews.removeValue(forKey: blockID)
        blockOwners.removeValue(forKey: blockID)
        blockDirectories.removeValue(forKey: blockID)
        tickets.removeValue(forKey: blockID)
        view.isLogicallyFocused = false
        view.shouldBecomeFirstResponderWhenReady = false
        // Out of its split tree before the surface goes, so the hosting view
        // never keeps a dead leaf.
        for tab in tabs.values {
            guard let root = tab.splitTree.root, let leaf = root.node(view: view) else { continue }
            let hadFocus = tab.focusedPane === view
            let next = root.findNeighbor(of: leaf)?.leftmostLeaf()
            tab.splitTree = tab.splitTree.remove(leaf)
            if hadFocus { tab.focusedPane = next }
            if let terminal = tab.focusedTerminal, tabsModel?.selectedTabID == tab.id {
                focusPane(terminal, in: tab)
            }
        }
        if view.isFirstResponder { view.resignFirstResponder() }
        view.cleanup(reason: .userClose)
    }

    // MARK: - Gateway

    /// The status pane's tab shows while it is the only thing to show (no
    /// session attached, or the connection is not up) or the user asked
    /// for it.
    func refreshGatewayVisibility() {
        guard let tabsModel, let gatewayTabID,
              let gateway = tabsModel.tabs.first(where: { $0.id == gatewayTabID }), gateway.isRexGateway else { return }
        let hide = !tabs.isEmpty && !isStatusTabRequested
        guard gateway.isHiddenTmuxWindow != hide else { return }
        gateway.isHiddenTmuxWindow = hide
        if hide, tabsModel.selectedTabID == gatewayTabID {
            let first = attachedSessionIDs.first.flatMap { views[$0]?.activeWindowId }.flatMap { tabs[$0] }
            tabsModel.selectedTabID = (first ?? tabs.values.first)?.id
        } else if !hide, tabsModel.selectedTabID == nil {
            tabsModel.selectedTabID = gatewayTabID
        }
    }

    func selectFirstTab(of sessionID: String) {
        guard let tabsModel, let view = views[sessionID] else { return }
        let window = view.activeWindowId ?? view.windows.first?.windowId
        guard let tab = window.flatMap({ tabs[$0] }) else { return }
        tabsModel.selectedTabID = tab.id
        tabsModel.pendingScrollToTabID = tab.id
    }
}
