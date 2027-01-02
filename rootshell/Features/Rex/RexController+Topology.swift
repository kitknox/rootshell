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
        if let current = views[view.sessionId], current.revision > view.revision || current == view { return }
        let panesBefore = Set(paneViews.keys)
        defer { notePaneSetChange(since: panesBefore) }
        let first = views[view.sessionId] == nil
        views[view.sessionId] = view
        windowCounts[view.sessionId] = view.windows.count

        var liveWindows: Set<String> = []
        var liveBlocks: Set<String> = []
        var preceding: [TabModel] = []
        for window in view.windows {
            liveWindows.insert(window.windowId)
            let tab = ensureTab(for: window, in: view, after: preceding)
            preceding.append(tab)
            for block in window.blocks where block.isTerminal || (!block.isAvailable && paneViews[block.blockId] != nil) {
                liveBlocks.insert(block.blockId)
                ensurePane(for: block, in: tab, sessionID: view.sessionId)
                applyAvailability(of: block)
                if let owner = block.owner { blockOwners[block.blockId] = owner } else { blockOwners[block.blockId] = nil }
            }
            applyLayout(of: window, to: tab, revision: view.revision)
        }
        sessionWindowIds[view.sessionId] = nil
        prune(sessionID: view.sessionId, windows: liveWindows, blocks: liveBlocks)
        TabPlacement.arrange(view.windows.compactMap { tabs[$0.windowId] })

        let selectionIsGateways = tabsModel.selectedTabID == nil || tabsModel.selectedTabID == gatewayTabID
        if restoreSelectedWindowID != nil {
            selectRestoredWindowIfReady()
        } else if selectActive, first, selectionIsGateways {
            // The server's active window is followed only when the session
            // is first shown; after that the selection is this window's own.
            let here = view.windows.filter { tabs[$0.windowId]?.hostModel === tabsModel }.map(\.windowId)
            let shown = view.activeWindowId.flatMap { here.contains($0) ? $0 : nil } ?? here.first
            shown.flatMap { tabs[$0] }?.selectInWindow()
        }
        showPendingWindows()
        refreshGatewayGroup()
    }

    /// Shows the new windows whose tabs exist, each where it was asked for.
    func showPendingWindows() {
        for (id, pending) in pendingWindows {
            guard let tab = tabs[id], tab.hostModel != nil else { continue }
            pendingWindows[id] = nil
            TabPlacement.bring(tab, to: pending.windowId, for: self)
            tab.show()
        }
    }

    /// The server's host names it, whichever route reached it.
    private var placementServer: String {
        "\(serverKind.rawValue):\(serverStatus?.hostId ?? sessionStoreKey)"
    }

    func selectRestoredWindowIfReady() {
        guard let target = restoreSelectedWindowID, let tab = tabs[target],
              let tabsModel, let gatewayTabID, tabsModel.selectedTabID == gatewayTabID,
              tabsModel.tab(withID: tab.id) === tab else { return }
        tab.selectInWindow()
    }

    // MARK: - Tabs

    /// A new tab goes after `preceding`, the tabs of the windows before it in
    /// the session, so it joins its session rather than trailing every tab.
    private func ensureTab(for window: RexWindow, in view: RexSessionView, after preceding: [TabModel]) -> TabModel {
        let label = window.hasDefaultLabel ? nil : window.label
        if let existing = tabs[window.windowId], existing.hostModel != nil {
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
        TabPlacement.insert(
            tab, as: RemoteTabKey(server: placementServer, window: window.windowId), for: self,
            requestedIn: pendingWindows[window.windowId]?.windowId ?? sessionWindowIds[view.sessionId],
            after: preceding)
        return tab
    }

    // MARK: - Panes

    private func ensurePane(for block: RexBlock, in tab: TabModel, sessionID: String) {
        let binding = Ghostty.TerminalView.RexPaneBinding(
            gatewayUUID: gatewayUUID, sessionID: sessionID, blockID: block.blockId, host: block.host)
        if let existing = paneViews[block.blockId] {
            existing.rexPaneLabel = block.paneLabel
            if existing.containingTabID != tab.id { existing.containingTabID = tab.id }
            if existing.windowId != tab.windowId {
                existing.retargetWindow(to: tab.windowId)
                existing.setOverlayOwnsKeyboard(tab.hostModel?.overlayOwnsKeyboard == true)
            }
            if existing.rexPaneBinding != binding {
                existing.rexPaneBinding = binding
                reattachTransferredPane(binding)
            }
            return
        }
        guard let ghosttyApp, let model = tab.hostModel else { return }
        let view = Ghostty.TerminalView(app, ghosttyApp: ghosttyApp, connectionConfig: .local(), windowId: tab.windowId)
        view.setOverlayOwnsKeyboard(model.overlayOwnsKeyboard)
        view.rexPaneBinding = binding
        view.rexPaneLabel = block.paneLabel
        view.fontSizeOverride = restoredFontSizes.removeValue(forKey: block.blockId)
        view.containingTabID = tab.id
        view.setOcclusion(tab.isSelectedInWindow)
        paneViews[block.blockId] = view
    }

    private func applyLayout(of window: RexWindow, to tab: TabModel, revision: Int) {
        // A window that survived a merge can accept local panes again.
        tab.paneMove.awaitingMergeLayout = false
        let root = window.tiledLayer?.layout.flatMap { buildNode($0) }
        let floating = floatingGroups(of: window)
        let minimized = window.floatingLayers.filter(\.isMinimized).map {
            SplitTree<SplitPaneView>.Minimized(id: $0.layerId, title: title(of: $0), mark: mark(of: $0))
        }
        // Apply an empty server layout too. Another client may have moved
        // the last terminal away, leaving only unsupported blocks. Keeping
        // the old tree would mount that terminal in two tabs.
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
        if tab.isSelectedInWindow, !Ghostty.isAppBackgroundedAtomic {
            for view in tab.splitTree.terminalLeaves { view.setOcclusion(true) }
        }
        applyFocus(of: window, to: tab, revision: revision, structureChanged: structureChanged)
    }

    /// The last view may have been held back by a move that is now answered.
    func followServerFocus(in target: RexFocusGate.Window) {
        guard isActive, let view = views[target.sessionID], let tab = tabs[target.windowID],
              tab.rexSessionId == target.sessionID,
              let window = view.windows.first(where: { $0.windowId == target.windowID }) else { return }
        applyFocus(of: window, to: tab, revision: view.revision, structureChanged: false)
    }

    /// The server's focused pane is the tab's, whoever moved it, unless the
    /// user has moved on since. Which tab is selected stays this device's own.
    private func applyFocus(of window: RexWindow, to tab: TabModel, revision: Int, structureChanged: Bool) {
        let tree = tab.splitTree
        let requested = takeRequestedFocus(in: window, tree: tree)
        let serverFocus = window.focusedBlockId.flatMap { paneViews[$0] }.flatMap { tree.contains($0) ? $0 : nil }
        let gated = RexFocusGate.Window(sessionID: tab.rexSessionId ?? "", windowID: window.windowId)
        let follows = focusGate.follows(gated, revision: revision)
        if requested == nil, tab.hasFocusedLocalPane {
            // Leaving the local pane must not undo a move made meanwhile.
            if follows, let serverFocus { tab.localPaneReturnTerminal = serverFocus }
            return
        }
        let surviving = tab.focusedTerminal.flatMap { tree.contains($0) ? $0 : nil }
        // A pane zoomed over the whole window is the only one showing.
        let fullScreen = tree.floating.first(where: \.fillsWindow)?.node.leftmostLeaf().asTerminal
        let followed = follows ? serverFocus ?? surviving : surviving ?? serverFocus
        guard let view = requested ?? fullScreen ?? followed ?? tree.shownTerminalLeaves.first else {
            // Only minimized layers may remain. The destination might have
            // already received focus earlier in this same server view.
            if let stale = tab.focusedPane, !tree.contains(stale) {
                tab.focusedPane = nil
                if stale.containingTabID == tab.id || tab.isSelectedInWindow {
                    stale.isLogicallyFocused = false
                    stale.asTerminal?.shouldBecomeFirstResponderWhenReady = false
                    stale.focusDidChange(false)
                }
            }
            return
        }
        if tab.focusedPane !== view || (structureChanged && tab.isSelectedInWindow) {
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
                title: title(of: layer),
                simulatorAspect: layer.simulatorAspect
            ))
        }
        if let zoomedGroup { groups.append(zoomedGroup) }
        return groups
    }

    /// The pane a local pane request asked to focus, once the view has it.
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
        guard let model = tab.hostModel else { return }
        let previous = tab.focusedTerminal
        tab.focusedTerminal = view
        guard model.selectedTabID == tab.id else {
            for pane in [previous, view].compactMap({ $0 }) where pane.containingTabID == tab.id {
                pane.isLogicallyFocused = false
                pane.shouldBecomeFirstResponderWhenReady = false
                pane.clearStaleGhosttyFocus()
            }
            return
        }
        // Each window keeps its own focused pane.
        for other in paneViews.values where other !== view && other.windowId == view.windowId {
            other.isLogicallyFocused = false
            other.shouldBecomeFirstResponderWhenReady = false
            other.clearStaleGhosttyFocus()
        }
        view.setOverlayOwnsKeyboard(model.overlayOwnsKeyboard)
        view.isLogicallyFocused = true
        view.shouldBecomeFirstResponderWhenReady = true
        let acquired = view.reassertFirstResponderIfFocused()
        if acquired { view.shouldBecomeFirstResponderWhenReady = false }
        if let previous, previous !== view {
            _ = previous.focusDidChange(false, skipResign: acquired || view.awaitsWindowForFocus)
        }
    }

    // MARK: - Removal

    private func prune(sessionID: String, windows: Set<String>, blocks: Set<String>) {
        // The close effect draws a tab's last frame, so it starts while the
        // closing tab's panes still have their renderers.
        let staleTabs = tabs.filter { $0.value.rexSessionId == sessionID && !windows.contains($0.key) }
        var mergedInto: [UUID: UUID] = [:]
        for tab in staleTabs.values {
            // A last-pane move retires the window, but its terminal is
            // already in the destination. Follow it only if this tab is
            // still selected when the server publishes the change.
            if let pane = tab.tiledTerminal, let id = pane.containingTabID, id != tab.id,
               let destination = tabs.values.first(where: { $0.id == id }), destination.splitTree.contains(pane) {
                if tab.isSelectedInWindow {
                    destination.focusedTerminal = pane
                    mergedInto[tab.id] = id
                }
                tab.closeMultiplexerLocalPanes()
            } else {
                TabPlacement.playDeparture(of: tab)
            }
        }

        let staleBlocks = paneViews.filter { blockID, view in
            view.rexPaneBinding?.sessionID == sessionID && !blocks.contains(blockID)
        }
        for (blockID, view) in staleBlocks { retirePane(view, blockID: blockID) }

        guard !staleTabs.isEmpty else { return }
        let removed = Set(staleTabs.values.map(\.id))
        // Closed on the server, rather than out of sight after a detach.
        if !didEnd, attachedSessionIDs.contains(sessionID) {
            TabPlacement.forget(Set(staleTabs.values.compactMap(\.placementKey)))
        }
        // Before the successor is picked, so the gateway can be it.
        if !hasOpenWindowTab(excluding: removed) { revealGatewayTab() }
        TabPlacement.remove(Array(staleTabs.values), of: self, followed: mergedInto)
        for windowID in staleTabs.keys {
            tabs.removeValue(forKey: windowID)
            focusGate.remove(.init(sessionID: sessionID, windowID: windowID))
        }
    }

    func removeSession(_ sessionID: String) {
        let panesBefore = Set(paneViews.keys)
        defer { notePaneSetChange(since: panesBefore) }
        views.removeValue(forKey: sessionID)
        windowCounts.removeValue(forKey: sessionID)
        prune(sessionID: sessionID, windows: [], blocks: [])
        TabPlacement.parkEmptiedWindows(of: self)
        refreshGatewayGroup()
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
            if let terminal = tab.focusedTerminal, tab.isSelectedInWindow {
                focusPane(terminal, in: tab)
            }
        }
        if view.isFirstResponder { view.resignFirstResponder() }
        view.cleanup(reason: .userClose)
    }

    // MARK: - Gateway

    /// The gateway follows the last session visited, independently of the
    /// highlighted row. Only window tabs have a real rexSessionId.
    func refreshGatewayGroup() {
        guard let tabsModel, let gatewayTabID, let gateway = tabsModel.tab(withID: gatewayTabID),
              gateway.rexGatewayUUID == gatewayUUID else { return }
        let selected = tabsModel.selectedTab
        let current = selected?.rexGatewayUUID == gatewayUUID ? selected?.rexSessionId : nil
        let previous = gateway.rexGatewayGroupSessionID
        let session = RexSessionList.gatewayGroupSession(
            selected: current, previous: previous, attached: attachedSessionIDs, windowCounts: windowCounts)
        if previous != session { gateway.rexGatewayGroupSessionID = session }
    }

    /// This connection's gateway tab, unless the tab is also another
    /// multiplexer's, which hides it by its own rules.
    private var hideableGatewayTab: TabModel? {
        guard let gatewayTabID, let tab = tabsModel?.tab(withID: gatewayTabID),
              tab.rexGatewayUUID == gatewayUUID, !tab.isMultiplexerWindow,
              !tab.isTmuxGateway, !tab.isHerdrGateway, !tab.isHerdrCoreGateway else { return nil }
        return tab
    }

    /// Not `tabs`: a window closed here while disconnected stays in that
    /// until the server's next view.
    private func hasOpenWindowTab(excluding removed: Set<UUID> = []) -> Bool {
        tabs.values.contains { $0.hostModel != nil && !removed.contains($0.id) }
    }

    /// Keeps the gateway tab out of the tab bar while the setting asks for
    /// it. `TabsModel` calls this when its tabs or their panes change.
    func updateGatewayTabVisibility() {
        let enabled = SettingsStore.shared.value(Settings.Multiplexer.rexAutoHideServerTab)
        for copy in statusCopies {
            let hides = enabled && !copy.isSelectedInWindow && openTabs.contains { $0.hostModel === copy.hostModel }
            if copy.isHiddenTmuxWindow != hides { copy.isHiddenTmuxWindow = hides }
        }
        guard let gateway = hideableGatewayTab, enabled || gateway.isHiddenTmuxWindow else { return }
        let tree = gateway.splitTree
        // A shell's other splits have no other way back into view.
        let isOnlyPane = tree.paneCount == 1 && (gatewayTerminal.map { tree.contains($0) } ?? true)
        // A reconnect keeps it hidden; a failure that waits for the user
        // brings it back.
        let isLive = switch phase {
        case .connected, .reconnecting: !didEnd
        case .connecting, .failed: false
        }
        let hides = RexSessionList.hidesGatewayTab(
            enabled: enabled, isLive: isLive,
            hasWindowTabs: enabled && hasOpenWindowTab(), isSelected: tabsModel?.selectedTabID == gateway.id, isOnlyPane: isOnlyPane)
        if gateway.isHiddenTmuxWindow != hides { gateway.isHiddenTmuxWindow = hides }
    }

    static func updateGatewayTabVisibility(in model: TabsModel) {
        for controller in all where controller.statusTab(in: model) != nil {
            controller.updateGatewayTabVisibility()
        }
    }

    /// Before selecting the gateway: a hidden tab has no group or place in
    /// the tab bar for the selection to land on.
    func revealGatewayTab() {
        guard let gateway = hideableGatewayTab, gateway.isHiddenTmuxWindow else { return }
        gateway.isHiddenTmuxWindow = false
    }

    func selectFirstTab(of sessionID: String) {
        guard let view = views[sessionID] else { return }
        let window = view.activeWindowId ?? view.windows.first?.windowId
        window.flatMap { tabs[$0] }?.show()
    }
}

// MARK: - Status tabs in other windows

extension RexController {
    var statusCopies: [TabModel] {
        TerminalWindowRegistry.allTabsModels().flatMap(\.tabs)
            .filter { $0.rexGatewayUUID == gatewayUUID && $0.isRexStatusCopy }
    }

    /// The status tab `model`'s window has, if any.
    func statusTab(in model: TabsModel) -> TabModel? {
        model === tabsModel ? gatewayTab : statusCopies.first { $0.hostModel === model }
    }

    /// Where what is opened from a status tab goes: the window in front while
    /// it shows a copy, else home.
    var askingWindowId: String {
        guard let front = TabPlacement.frontWindow, let tab = front.model.selectedTab,
              tab.isRexStatusCopy, tab.rexGatewayUUID == gatewayUUID else { return hostWindowId }
        return front.windowId
    }

    /// Selects the status tab of the window in front, making one if it has
    /// none. False at home, whose own tab does.
    func showStatusCopy() -> Bool {
        guard let front = TabPlacement.frontWindow, front.model !== tabsModel, front.windowId != "visor" else { return false }
        let model = front.model
        if let copy = statusTab(in: model) {
            copy.isHiddenTmuxWindow = false
            copy.selectInWindow()
            return true
        }
        let pane = RexHostPaneView(endpoint: endpoint)
        pane.setWindowActive(true)
        pane.isLogicallyFocused = true
        let tab = TabModel(paneView: pane, title: gatewayTab?.title ?? serverName, windowId: front.windowId)
        pane.containingTabID = tab.id
        tab.isRexGateway = true
        tab.rexGatewayUUID = gatewayUUID
        let first = model.tabs.firstIndex { $0.isRexWindow && $0.rexGatewayUUID == gatewayUUID }
        let selected = model.selectedTab.flatMap { $0.rexGatewayUUID == gatewayUUID ? $0.rexSessionId : nil }
        tab.rexGatewayGroupSessionID = selected ?? first.flatMap { model.tabs[$0].rexSessionId }
        model.tabs.insert(tab, at: first ?? model.tabs.count)
        TerminalWindowRegistry.rebindCallbacks(for: tab, in: front.windowId)
        pane.onDisconnect = { [weak self] in self?.disconnect() }
        tab.selectInWindow()
        pane.bind(self)
        return true
    }

    func dropCopies(where matches: (TabModel) -> Bool = { _ in true }) {
        let copies = statusCopies.filter(matches)
        guard !copies.isEmpty else { return }
        TabPlacement.remove(copies, of: self)
        for copy in copies { copy.splitTree.forEach { $0.prepareForClose() } }
    }

    /// A copy goes once `moved` took the last of its server's tabs out of the
    /// window, so that the window can close.
    static func dropStrandedCopies(in model: TabsModel, after moved: [TabModel]) {
        for controller in all where moved.contains(where: { $0.rexGatewayUUID == controller.gatewayUUID })
            && !controller.openTabs.contains(where: { $0.hostModel === model }) {
            controller.dropCopies { $0.hostModel === model }
        }
    }
}
