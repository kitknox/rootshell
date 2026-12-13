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
    func apply(_ view: RexSessionView, selectActive: Bool = true) {
        guard let tabsModel, attachedSessionIDs.contains(view.sessionId) else { return }
        if let current = views[view.sessionId], current.revision >= view.revision { return }
        let panesBefore = Set(paneViews.keys)
        defer { notePaneSetChange(since: panesBefore) }
        let first = views[view.sessionId] == nil
        views[view.sessionId] = view
        windowCounts[view.sessionId] = view.windows.count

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
        } else if selectActive, first, let active = view.activeWindowId, let tab = tabs[active], selectionIsGateways {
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
            existing.rexSessionId = view.sessionId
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
            if existing.containingTabID != tab.id { existing.containingTabID = tab.id }
            if existing.rexPaneBinding != binding {
                existing.rexPaneBinding = binding
                reattachTransferredPane(binding)
            }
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
        guard let tabsModel else { return }
        let root = window.tiledLayer?.layout.flatMap { buildNode($0) }
        let floating = floatingGroups(of: window)
        let minimized = window.floatingLayers.filter(\.isMinimized).map {
            SplitTree<SplitPaneView>.Minimized(id: $0.layerId, title: title(of: $0), mark: mark(of: $0))
        }
        // A window whose layout emptied keeps its floating panes, minimized
        // ones too.
        guard root != nil || !floating.isEmpty || !minimized.isEmpty else { return }
        var zoomed: SplitTree<SplitPaneView>.Node?
        if root != nil, let block = window.tiledZoomedBlockId, let view = paneViews[block] {
            zoomed = .leaf(view: view)
        }
        let tree = tab.multiplexerLayout(root: root, zoomed: zoomed, floating: floating, minimized: minimized)
        let structureChanged = tab.splitTree.structuralIdentity != tree.structuralIdentity
            || tab.splitTree.floating.map(\.id) != tree.floating.map(\.id)
        if tab.splitTree.root != tree.root || tab.splitTree.zoomed != tree.zoomed || tab.splitTree.floating != tree.floating
            || tab.splitTree.minimized != tree.minimized {
            tab.splitTree = tree
        }
        if tabsModel.selectedTabID == tab.id, !Ghostty.isAppBackgroundedAtomic {
            for view in tab.splitTree.terminalLeaves { view.setOcclusion(true) }
        }
        // The tab keeps its own focused pane while that pane is still in it;
        // the server's choice fills in when there is none.
        let requested = takeRequestedFocus(in: window, tree: tree)
        if requested == nil, tab.hasFocusedLocalPane { return }
        let surviving = tab.focusedTerminal.flatMap { tree.contains($0) ? $0 : nil }
        let serverFocus = window.focusedBlockId.flatMap { paneViews[$0] }.flatMap { tree.contains($0) ? $0 : nil }
        // A pane zoomed over the whole window is the only one showing.
        let fullScreen = tree.floating.first(where: \.fillsWindow)?.node.leftmostLeaf().asTerminal
        if let view = requested ?? fullScreen ?? surviving ?? serverFocus
            ?? tree.shownTerminalLeaves.first,
           tab.focusedPane !== view || (structureChanged && tabsModel.selectedTabID == tab.id) {
            focusPane(view, in: tab)
        }
    }

    /// The window's floating layers that are showing, back to front. A
    /// block zoomed inside one fills its layer.
    /// A block zoomed inside a floating layer covers the whole window in
    /// front of every layer; its layer keeps its own bounds for later.
    private func floatingGroups(of window: RexWindow) -> [SplitTree<SplitPaneView>.Floating] {
        var groups: [SplitTree<SplitPaneView>.Floating] = []
        var zoomedGroup: SplitTree<SplitPaneView>.Floating?
        for layer in window.floatingLayers where !layer.isMinimized {
            if let zoomed = window.zoomedBlockId, zoomed != window.tiledZoomedBlockId,
               layer.blocks.contains(where: { $0.blockId == zoomed }), let view = paneViews[zoomed] {
                zoomedGroup = .init(id: layer.layerId, frame: CGRect(x: 0, y: 0, width: 1, height: 1),
                                    node: .leaf(view: view), fillsWindow: true, title: title(of: layer))
                continue
            }
            guard let node = layer.layout.flatMap({ buildNode($0) }) else { continue }
            let bounds = layer.bounds
            groups.append(.init(
                id: layer.layerId,
                frame: CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height),
                node: node,
                title: title(of: layer)
            ))
        }
        if let zoomedGroup { groups.append(zoomedGroup) }
        return groups
    }

    /// The pane a floating-layer request asked to focus, once the view has it.
    private func takeRequestedFocus(in window: RexWindow, tree: SplitTree<SplitPaneView>) -> Ghostty.TerminalView? {
        switch requestedFocus {
        case .block(let blockID):
            guard let view = paneViews[blockID], tree.contains(view) else { return nil }
            requestedFocus = nil
            return view
        case .layer(let layerID):
            guard let layer = window.floatingLayers.first(where: { $0.layerId == layerID && !$0.isMinimized }) else {
                return nil
            }
            requestedFocus = nil
            let blocks = layer.blocks.map(\.blockId)
            let blockID = window.focusedBlockId.flatMap { blocks.contains($0) ? $0 : nil } ?? blocks.first
            return blockID.flatMap { paneViews[$0] }.flatMap { tree.contains($0) ? $0 : nil }
        case nil:
            return nil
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
        for tab in staleTabs.values {
            tab.playCloseEffect()
            tab.closeMultiplexerLocalPanes()
        }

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
        let panesBefore = Set(paneViews.keys)
        defer { notePaneSetChange(since: panesBefore) }
        views.removeValue(forKey: sessionID)
        windowCounts.removeValue(forKey: sessionID)
        prune(sessionID: sessionID, windows: [], blocks: [])
    }

    func pruneAll() {
        let panesBefore = Set(paneViews.keys)
        defer { notePaneSetChange(since: panesBefore) }
        for sessionID in Set(tabs.values.compactMap(\.rexSessionId)) {
            prune(sessionID: sessionID, windows: [], blocks: [])
        }
        views.removeAll()
        windowCounts.removeAll()
    }

    /// Push routes name Rex blocks; a tap or inbox row waiting on one
    /// resolves once its pane is in a tab.
    private func notePaneSetChange(since before: Set<String>) {
        guard Set(paneViews.keys) != before else { return }
        NotificationCenter.default.post(name: .rexPaneBindingsChanged, object: gatewayUUID)
    }

    private func retirePane(_ view: Ghostty.TerminalView, blockID: String) {
        blockStreams.removeValue(forKey: blockID)?.stop(end: true)
        paneSessions.removeValue(forKey: blockID)?.endedRemotely()
        paneViews.removeValue(forKey: blockID)
        blockOwners.removeValue(forKey: blockID)
        blockDirectories.removeValue(forKey: blockID)
        programStatusReads.removeValue(forKey: blockID)
        programStatusOwners.removeValue(forKey: blockID)
        tickets.removeValue(forKey: blockID)
        view.isLogicallyFocused = false
        view.shouldBecomeFirstResponderWhenReady = false
        // Out of its split tree before the surface goes, so the hosting view
        // never keeps a dead leaf.
        for tab in tabs.values {
            let tiled = tab.splitTree.root.flatMap { root in root.node(view: view).map { (root, $0) } }
            guard let leaf = tiled?.1 ?? tab.splitTree.floatingLayer(containing: view)?.node.node(view: view) else { continue }
            let hadFocus = tab.focusedPane === view
            let next = tiled.flatMap { $0.0.findNeighbor(of: $0.1)?.leftmostLeaf() } ?? tab.splitTree.root?.leftmostLeaf()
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
