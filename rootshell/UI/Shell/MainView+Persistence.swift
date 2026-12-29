//
//  MainView+Persistence.swift
//  rootshell
//
//  State persistence and session restoration for MainView.
//  Extracted for build parallelization.
//

import SwiftUI
import GhosttyKit
import os

#if targetEnvironment(macCatalyst)
/// Tracks the first window to restore geometry this process launch. The first
/// (primary) window is created by the system, renders fine, and must not be
/// nudged; every *later* window hits the Catalyst "renders blank until resized"
/// bug and needs the layout-forcing geometry change. A deterministic flag (vs.
/// counting connected scenes, which races window respawn) is what makes this
/// reliable — a window that lost the race would otherwise stay blank, re-save
/// its size, and stay blank on every subsequent launch.
@MainActor
private enum WindowGeometryRestoreState {
    private static var claimedFirst = false

    /// True exactly once — for the first window to reach geometry restore.
    static func claimFirstWindow() -> Bool {
        defer { claimedFirst = true }
        return !claimedFirst
    }
}
#endif

// MARK: - State Persistence

extension MainView {

    private func resumableTmuxGatewayUUIDs() -> Set<UUID> {
        Set(
            (terminals + TmuxWindowRegistry.allTabsModels().flatMap(\.tabs))
                .flatMap { $0.splitTree.terminalLeaves }
                .filter(\.hasPersistableTmuxGateway)
                .map(\.uuid)
        ).union(WindowStateManager.shared.pendingTmuxGatewayUUIDs)
    }

    /// Serialize current window state for persistence
    func serializeWindowState() -> SerializableWindow? {
        guard !terminals.isEmpty || tabsModel.awaitsServerTabs else { return nil }

        // Build the ordered list of persisted tabs. Ordinary tabs (including the
        // tmux gateway tab, which is a real tssh session) serialize fully. A
        // projected tmux -CC WINDOW tab serializes as a lightweight PLACEHOLDER
        // (tmux window id + title + owning gateway terminal UUID, empty split
        // tree): its panes are bound to the live viewer, not real sessions, so
        // they are never serialized — instead the tab is restored at its saved
        // position and re-adopted when the gateway resumes control mode. A tmux
        // window tab that is missing its ids (should not happen once
        // `ensureWindow` stamps them) is excluded rather than restored as a bogus
        // local shell.
        //
        // tssh can resume its stream; verified local gateways can attach a new
        // client to the same server/session. Both can re-adopt these placeholders.
        let resumableGatewayUUIDs = resumableTmuxGatewayUUIDs()

        var persisted: [(tab: TabModel, serialized: SerializableTab)] = []
        persisted.reserveCapacity(terminals.count)
        for tab in terminals {
            // herdr control-mode tabs are rebuilt from the server on the next
            // attach; their panes are not sessions of their own.
            if tab.isHerdrWindow || tab.isHerdrCoreWindow
                || tab.splitTree.contains(where: { $0.asTerminal?.isHerdrPane == true || $0.asTerminal?.isHerdrCorePane == true }) {
                continue
            }
            // A Rex connection's tabs live on its server.
            if tab.isRexWindow || tab.isRexGateway { continue }
            let hasLivePane = tab.splitTree.contains { $0.asTerminal?.tmuxPaneBinding != nil }
            if tab.isTmuxWindow || hasLivePane {
                // `tmuxWindowId` is set once adopted; a restored-but-not-yet-
                // adopted placeholder only has `pendingTmuxWindowId`. Fall back to
                // it so an autosave during the reconnect window doesn't silently
                // drop the placeholder (which would lose its tab position). Only
                // persist placeholders owned by a recoverable gateway.
                guard let tmuxWindowId = tab.tmuxWindowId ?? tab.pendingTmuxWindowId,
                      let owner = tab.owningGatewayTerminalUUID,
                      resumableGatewayUUIDs.contains(owner) else { continue }
                persisted.append((tab, SerializableTab(
                    id: tab.id,
                    title: tab.title,
                    splitTree: SerializableSplitTree(),  // live panes are not serialized
                    focusedTerminalId: nil,
                    windowId: windowId,
                    tmuxWindowId: tmuxWindowId,
                    owningGatewayTerminalUUID: owner,
                    tmuxFontSizeOverride: tab.tmuxFontSizeOverride,
                    isHiddenTmuxWindow: tab.isHiddenTmuxWindow ? true : nil,
                    placementKey: tab.placementKey
                )))
            } else {
                let splitTree = tab.splitTree.serialize()
                // Only private pages: nothing of the tab may reach disk.
                if splitTree.isEmpty { continue }
                persisted.append((tab, SerializableTab(
                    id: tab.id,
                    title: Self.persistedTitle(of: tab),
                    splitTree: splitTree,
                    focusedTerminalId: tab.focusedPane?.uuid,
                    windowId: windowId,
                    // A hidden GATEWAY tab persists its flag so the hide
                    // survives an app restart — but only when the gateway can
                    // actually recover (mirroring leaf serialization); otherwise
                    // the restored pending flag could never be consumed. The pending-restore bit
                    // counts too: during the reconnect window (restored, not
                    // yet resumed) the live flags are still false, and an
                    // autosave must not drop the preference — the same
                    // live-OR-restored treatment wasTmuxGateway gets.
                    // (id=tmux-hidden-gateway)
                    isHiddenTmuxWindow: ((((tab.isTmuxGateway || tab.isHerdrGateway) && tab.isHiddenTmuxWindow)
                        || tab.pendingHiddenTmuxGatewayRestore)
                        && tab.splitTree.contains { resumableGatewayUUIDs.contains($0.uuid) || $0.asTerminal?.hasPersistableHerdrGateway == true })
                        ? true : nil
                )))
            }
        }

        let serializedTabs = persisted.map { $0.serialized }

        // Collect theme overrides (only for tabs we actually persist).
        let windowTheme = themeOverrideManager.getWindowTheme(windowId: windowId)
        var tabThemes: [UUID: String] = [:]
        var groupOverrides: [UUID: TabGroupID] = [:]
        let persistedIDs = Set(persisted.map { $0.tab.id })
        let persistedGroupTabOrders = tabsModel.sidebarGroupTabOrders.reduce(into: [String: [UUID]]()) {
            result, entry in
            let ids = entry.value.filter { persistedIDs.contains($0) }
            if !ids.isEmpty { result[entry.key] = ids }
        }
        let persistedProjectTabOrders = tabsModel.projectTabOrders.reduce(
            into: [ProjectGroupID: [UUID]]()
        ) { result, entry in
            let ids = entry.value.filter { persistedIDs.contains($0) }
            if !ids.isEmpty { result[entry.key] = ids }
        }
        for entry in persisted {
            if let theme = themeOverrideManager.getTabTheme(tabId: entry.tab.id) {
                tabThemes[entry.tab.id] = theme
            }
            if let override = tabsModel.tabGroupOverrides[entry.tab.id] {
                groupOverrides[entry.tab.id] = override
            }
        }

        // A projected herdr tab has no serializable session. Keep its server
        // identity and select its owning gateway until the next attach, rather
        // than falling back to the app's first tab. Autosaves during reconnect
        // retain the pending server identity too.
        let herdrSelection = tabsModel.herdrSelectionForPersistence.flatMap { selection in
            persisted.contains { $0.serialized.splitTree.allTerminalIds.contains(selection.gatewayTerminalUUID) }
                ? selection : nil
        }
        let coreSelection: SerializableHerdrCoreSelection? = {
            if case .core(let pending) = tabsModel.pendingProjection {
                return persisted.contains { $0.serialized.splitTree.allTerminalIds.contains(pending.gatewayTerminalUUID) }
                    ? pending : nil
            }
            guard let tab = tabsModel.selectedTab, let address = tab.herdrCoreAddress,
                  let controller = HerdrCoreController.controller(forTab: tab),
                  let coreID = controller.hello?.core.id, !coreID.isEmpty,
                  let terminal = controller.terminal(address), terminal.isLive,
                  persisted.contains(where: { $0.serialized.splitTree.allTerminalIds.contains(controller.gatewayUUID) })
            else { return nil }
            return .init(gatewayTerminalUUID: controller.gatewayUUID, coreID: coreID,
                         address: address, createdMilliseconds: terminal.created_ms)
        }()
        // A Rex window is rebuilt by its server too. When a terminal pane
        // carries the connection, that pane's tab holds the selection until
        // the window is back.
        let rexGatewayTabID = tabsModel.selectedTabID
            .flatMap { tabsModel.tab(withID: $0) }
            .flatMap { $0.isRexWindow ? RexController.controller(forTab: $0)?.gatewayTerminal?.containingTabID : nil }
        let herdrOwner = herdrSelection?.gatewayTerminalUUID ?? coreSelection?.gatewayTerminalUUID
        let selectedId = herdrOwner.flatMap { owner in
            persisted.first { $0.serialized.splitTree.allTerminalIds.contains(owner) }?.tab.id
        } ?? rexGatewayTabID ?? tabsModel.selectedTabID
        let remappedSelectedIndex = selectedId
            .flatMap { id in persisted.firstIndex(where: { $0.tab.id == id }) } ?? 0

        // Capture the live window frame so each window restores to its own
        // size/position. Stored in WindowState (keyed to this window via its
        // tabs) rather than by scene id, which is not stable across the
        // quit→relaunch session teardown.
        #if targetEnvironment(macCatalyst)
        // Prefer a fresh live read, falling back to the frame tracked continuously
        // during the session (`lastKnownWindowFrame`). The live lookup returns nil
        // at terminate on macOS 27 (scenes are torn down before the save runs), so
        // the continuous capture is what makes per-window geometry reliable.
        let liveFrame = Self.windowScene(forWindowId: windowId)?.effectiveGeometry.systemFrame
        let savedFrame = liveFrame ?? lastKnownWindowFrame
        if liveFrame == nil {
            // Info, not debug: this is the path that can save a stale frame,
            // and it must be visible in a plain `log show`. (#567)
            Ghostty.logger.info("Window \(windowId, privacy: .public) frame saved from tracked value: \(String(describing: savedFrame), privacy: .public)")
        } else {
            Ghostty.logger.debug("Window \(windowId, privacy: .public) frame saved from live scene: \(String(describing: savedFrame), privacy: .public)")
        }
        #else
        let savedFrame: CGRect? = nil
        #endif

        // Rex tabs are not saved: each connection is, in the order of its
        // tabs, and its server rebuilds them.
        let selectedTab = tabsModel.selectedTabID.flatMap { tabsModel.tab(withID: $0) }
        // A connection lives on its status pane or on the terminal pane
        // whose connection carries it. One still waiting for its pane to
        // reconnect is kept as it was saved.
        let rexConnections = terminals.flatMap { tab in
            tab.splitTree.compactMap { pane -> SerializableRexConnection? in
                if let controller = RexController.controller(forGateway: pane.uuid),
                   controller.tabsModel === tabsModel {
                    return controller.connectionForPersistence(selected: selectedTab)
                }
                var pending = RexController.pendingRestore(forGateway: pane.uuid)
                pending?.selectedWindowID = tabsModel.pendingRexWindow(for: pane.uuid)
                return pending
            }
        }

        // A window containing only Rex/Rootplex has no serialized terminal tabs.
        // Nor has one that shows only tabs of a gateway in another window.
        guard !persisted.isEmpty || !rexConnections.isEmpty || tabsModel.awaitsServerTabs
            || terminals.contains(where: { $0.placementKey != nil }) else { return nil }
        return SerializableWindow(
            id: windowId,
            tabs: serializedTabs,
            selectedTabIndex: remappedSelectedIndex,
            herdrSelection: herdrSelection,
            herdrCoreSelection: coreSelection,
            themeOverride: windowTheme,
            tabThemeOverrides: tabThemes,
            dockedTabSidebarVisible: tabSidebarPinned ? dockedTabSidebarVisible : nil,
            tabGroupingEnabled: tabsModel.isGroupedModeEnabled ? true : nil,
            activeTabGroupID: tabsModel.activeGroupID,
            tabGroupOverrides: groupOverrides.filter { persistedIDs.contains($0.key) }.isEmpty
                ? nil
                : groupOverrides.filter { persistedIDs.contains($0.key) },
            tabGroupOrder: tabsModel.sidebarGroupOrder.isEmpty ? nil : tabsModel.sidebarGroupOrder,
            tabGroupTabOrders: persistedGroupTabOrders.isEmpty ? nil : persistedGroupTabOrders,
            projectGroupOrder: tabsModel.projectGroupOrder.isEmpty ? nil : tabsModel.projectGroupOrder,
            projectTabOrders: persistedProjectTabOrders.isEmpty ? nil : persistedProjectTabOrders,
            frameOriginX: savedFrame.map { Double($0.origin.x) },
            frameOriginY: savedFrame.map { Double($0.origin.y) },
            frameWidth: savedFrame.map { Double($0.size.width) },
            frameHeight: savedFrame.map { Double($0.size.height) },
            rexConnections: rexConnections.isEmpty ? nil : rexConnections,
            layout: tabsModel.layout.remoteKeys.isEmpty ? nil : tabsModel.layoutForPersistence
        )
    }

    /// Restore window state from saved data
    func restoreWindowState(_ state: SerializableWindow) {
        tabsModel.pendingProjection = nil
        // Restore theme overrides first
        if let windowTheme = state.themeOverride {
            themeOverrideManager.setWindowTheme(windowId: windowId, themeName: windowTheme)
        }
        for (tabId, themeName) in state.tabThemeOverrides {
            themeOverrideManager.setTabTheme(tabId: tabId, themeName: themeName)
        }

        // Restore tabs. The restoration initializer wires up title observation
        // with preserveExistingTitle: true, so no follow-up setupTitleObservation
        // call is needed here.
        var restoredTabIDsBySavedID: [UUID: UUID] = [:]
        let savedLayout = WindowStateManager.shared.takeClaimedLayout(ofWindow: state.id)
        for savedTab in state.tabs {
            // Moved to another window, or reset, before this one came back.
            if let key = savedTab.placementKey, let savedLayout, !savedLayout.contains(key) { continue }
            if let tab = restoreTab(savedTab) {
                terminals.append(tab)
                restoredTabIDsBySavedID[savedTab.id] = tab.id
            }
        }

        if let savedOverrides = state.tabGroupOverrides {
            tabsModel.tabGroupOverrides = Dictionary(uniqueKeysWithValues: savedOverrides.compactMap { savedID, groupID in
                guard let restoredID = restoredTabIDsBySavedID[savedID] else { return nil }
                return (restoredID, groupID)
            })
        } else {
            tabsModel.tabGroupOverrides = [:]
        }
        tabsModel.activeGroupID = state.activeTabGroupID
        tabsModel.sidebarGroupOrder = state.tabGroupOrder ?? []
        tabsModel.sidebarGroupTabOrders = remapOrderBuckets(
            state.tabGroupTabOrders ?? [:],
            restoredIDsBySavedID: restoredTabIDsBySavedID
        )
        tabsModel.projectGroupOrder = state.projectGroupOrder ?? []
        tabsModel.projectTabOrders = remapProjectOrderBuckets(
            state.projectTabOrders ?? [:],
            restoredIDsBySavedID: restoredTabIDsBySavedID
        )
        tabsModel.clearStaleGroupOverrides()

        // Drop orphaned or unverifiable placeholders, but retain those whose
        // verified gateway belongs to a scene that has not restored yet.
        let resumableOwnerUUIDs = resumableTmuxGatewayUUIDs()
        terminals.removeAll { tab in
            tab.awaitingTmuxReconcile &&
            !(tab.owningGatewayTerminalUUID.map { resumableOwnerUUIDs.contains($0) } ?? false)
        }
        tabsModel.clearStaleGroupOverrides()
        if let layout = savedLayout {
            tabsModel.restoreLayout(layout.remapped(locals: restoredTabIDsBySavedID))
        }

        // Resolve the saved selection by identity after filtering skipped
        // tabs. The saved index indexes state.tabs, not the shorter live list.
        // Resolve the destination before enabling grouped navigation. Group
        // normalization otherwise selects the first member of a temporary group.
        let connections = state.rexConnections ?? []
        if let selection = state.herdrSelection,
           let gateway = terminals.first(where: { tab in
               tab.splitTree.terminalLeaves.contains { $0.uuid == selection.gatewayTerminalUUID }
           }) {
            tabsModel.pendingProjection = .herdr(selection)
            tabsModel.selectedTabID = gateway.id
        } else if !connections.contains(where: {
            $0.gatewayTerminalUUID == nil && ($0.selectedWindowID != nil || $0.selectedGateway == true)
        }),
                  state.tabs.indices.contains(state.selectedTabIndex),
                  let id = restoredTabIDsBySavedID[state.tabs[state.selectedTabIndex].id],
                  let tab = tabsModel.tab(withID: id), !tab.isHiddenTmuxWindow {
            if let core = state.herdrCoreSelection,
               let view = tab.splitTree.terminalLeaves.first(where: { $0.uuid == core.gatewayTerminalUUID }),
               !view.herdrCoreAutoAttachSuppressed, view.allowsHerdrControlDiscoveryAttach,
               let config = view.connectionConfig.sshConfigForHistory, config.herdrCoreAutoEnable,
               config.remoteCommand?.isEmpty != false {
                tabsModel.pendingProjection = .core(core)
            } else if let saved = connections.first(where: { saved in
                guard let owner = saved.gatewayTerminalUUID, saved.selectedWindowID != nil else { return false }
                return tab.splitTree.contains { $0.uuid == owner }
            }), let owner = saved.gatewayTerminalUUID, let window = saved.selectedWindowID {
                tabsModel.pendingProjection = .rex(owner, windowID: window)
            }
            tabsModel.selectedTabID = id
        }

        // Rex connections open again and rebuild their tabs from their
        // servers. One whose server this build cannot reach is left out.
        for saved in connections {
            // One carried by a terminal pane opens when that pane's session
            // is ready again; its tab already holds the saved selection.
            if let gateway = saved.gatewayTerminalUUID {
                if terminals.contains(where: { $0.splitTree.contains(where: { $0.uuid == gateway }) }) {
                    RexController.setPendingRestore(saved, forGateway: gateway)
                }
                continue
            }
            guard let endpoint = try? JSONDecoder().decode(RexEndpoint.self, from: saved.endpointJSON),
                  endpoint.isAvailable else { continue }
            connectRex(endpoint: endpoint, restoring: saved)
        }

        // A Rex-only window can lose every endpoint or share its server
        // with another scene. Use the normal first-window experience.
        if terminals.isEmpty, state.tabs.isEmpty, !connections.isEmpty, !tabsModel.awaitsServerTabs {
            #if targetEnvironment(macCatalyst)
            // The visor already awaited the helper and needs a synchronous
            // result from ensureVisorHasTerminal.
            if !isVisorWindow { checkHelperAndCreateInitialTab() }
            #else
            if UIDevice.current.userInterfaceIdiom == .pad, ghosttyApp.app != nil {
                createLocalShellTabInternal()
            } else if !deferConnectionSheetForKeyboardChooser() {
                addNewTab()
            }
            #endif
        }

        // The saved selected tab may no longer be restorable. Repair
        // so the displayed-tab reveal has a valid selection to follow
        // (a nil selection would keep every tab at opacity 0).
        tabsModel.isGroupedModeEnabled = state.tabGroupingEnabled ?? false
        tabsModel.repairSelectionIfNeeded()
        // After every other rule for the selection: a server tab in front
        // takes it back from the stand-in chosen above.
        tabsModel.awaitSelection(savedLayout?.selected)
        TabPlacement.pull(into: windowId, model: tabsModel)

        // Restored pane views default to visible before their Ghostty surfaces
        // exist. Seed the final tab visibility now so hidden tabs create their
        // renderers occluded and immediately release their per-surface GPU
        // resources. The selection observer is not guaranteed to run when the
        // restored selection remains at its initial tab.
        if let selectedID = tabsModel.selectedTabID {
            for tab in terminals {
                tab.splitTree.setOcclusion(visible: tab.id == selectedID)
            }
        }

        // Explicitly mark the focused terminal so didMoveToWindow() will grant focus.
        // Seed this before the restored views join the window: the selection
        // observer may not have run yet, and becomeFirstResponder() cannot
        // succeed until the view is attached.
        if let focusedPane = tabsModel.selectedTab?.focusedPane {
            focusedPane.isLogicallyFocused = true
            Ghostty.logger.info("Set isLogicallyFocused=true on restored terminal \(focusedPane.uuid.uuidString.prefix(8))")
        }

        // NOTE: Don't call TerminalRestorationReconnector.initiateReconnection() here -
        // the views aren't in the window yet. Auto-reconnection for key-based sessions
        // happens in TerminalView.setupPTYAndShell() when the surface is ready.
        // Password-required sessions show the overlay.

        Ghostty.logger.info("Restored \(terminals.count) tabs with \(terminals.flatMap { $0.splitTree }.count) terminals")

        // Tell WindowStateManager that this launch now has live populated
        // state, so a subsequent `unregisterWindow` / BG-gather that sees an
        // empty state knows the user closed it (clear the file) rather than
        // restoration never having run (preserve the file). Gated on
        // `terminals.count > 0` so a 0-tab restoration (every `restoreTab`
        // returned nil) leaves the file alone for next launch's retry.
        if !terminals.isEmpty {
            WindowStateManager.shared.markPopulatedStateMaterialized()
        }

        #if targetEnvironment(macCatalyst)
        if windowId != "visor" {
            Self.schedulePendingRegularWindowRestoration()
        }
        #endif

        // Mark restoration completed synchronously so a force-quit between
        // here and the next runloop tick is not misread as a restoration
        // failure by RestorationHealthTracker on the next launch. Repeated
        // misreads accumulate failure / skip counts and eventually
        // quarantine the saved state — apparent state loss on rapid
        // back-to-back kills. The flag is just three UserDefaults writes
        // and does not depend on views being in the window hierarchy.
        // notifySessionCountChanged stays deferred — it does.
        RestorationHealthTracker.shared.markRestorationCompleted()
        DispatchQueue.main.async {
            self.notifySessionCountChanged()
        }
    }

    private func remapOrderBuckets(
        _ buckets: [String: [UUID]],
        restoredIDsBySavedID: [UUID: UUID]
    ) -> [String: [UUID]] {
        buckets.reduce(into: [:]) { result, entry in
            let ids = entry.value.compactMap { restoredIDsBySavedID[$0] }
            if !ids.isEmpty { result[entry.key] = ids }
        }
    }

    private func remapProjectOrderBuckets(
        _ buckets: [ProjectGroupID: [UUID]],
        restoredIDsBySavedID: [UUID: UUID]
    ) -> [ProjectGroupID: [UUID]] {
        buckets.reduce(into: [:]) { result, entry in
            let ids = entry.value.compactMap { restoredIDsBySavedID[$0] }
            if !ids.isEmpty { result[entry.key] = ids }
        }
    }

    /// Create a tab from serialized state
    private func restoreTab(_ savedTab: SerializableTab) -> TerminalTab? {
        // tmux -CC window placeholder: there are no live panes to rebuild (they
        // are reprojected by the reconcile once the gateway resumes). Restore an
        // empty tab at its saved position, marked awaiting reconcile and showing
        // its last title. The gateway's controller adopts it (matching tmux
        // window id + owning gateway terminal UUID); the resume watchdog removes
        // it if the tmux window is gone / the session expired.
        if let tmuxWindowId = savedTab.tmuxWindowId {
            let tab = TabModel(windowId: windowId)
            tab.title = savedTab.title
            tab.isTmuxWindow = true
            tab.awaitingTmuxReconcile = true
            tab.pendingTmuxWindowId = tmuxWindowId
            tab.placementKey = savedTab.placementKey
            tab.owningGatewayTerminalUUID = savedTab.owningGatewayTerminalUUID
            tab.tmuxFontSizeOverride = savedTab.tmuxFontSizeOverride
            // A window hidden at save time restores hidden, so it never
            // flashes in the strip while the gateway resumes; adoption
            // re-derives the flag from the live set. (id=tmux-hidden-windows)
            tab.isHiddenTmuxWindow = savedTab.isHiddenTmuxWindow ?? false
            // Re-apply any per-tab theme override under the new tab id (the tab
            // keeps this id through adoption, so the theme survives). Mirrors the
            // remap in the normal path below, which this early return skips.
            themeOverrideManager.moveTabOverride(from: savedTab.id, to: tab.id)
            let redactedTitle = TmuxDebugLogger.redact(savedTab.title)
            Ghostty.logger.info("Restored tmux window placeholder @\(tmuxWindowId) title=\(redactedTitle)")
            TmuxDebugLogger.shared.event("RESTORE", "placeholder win=\(tmuxWindowId) owner=\(savedTab.owningGatewayTerminalUUID?.uuidString.prefix(8) ?? "nil") title=\(redactedTitle)")
            return tab
        }

        // Build the split tree with pending-connection panes
        var allPanes: [SplitPaneView] = []
        var liveRoot: SplitTree<SplitPaneView>.Node?
        if let rootNode = savedTab.splitTree.root {
            liveRoot = buildNode(from: rootNode, paneViews: &allPanes)
        }

        let zoomed = savedTab.splitTree.zoomedPath.flatMap { path in
            liveRoot?.node(at: .init(path: path.map { $0 == .left ? .left : .right }))
        }
        var splitTree = SplitTree<SplitPaneView>(root: liveRoot, zoomed: zoomed)
        for saved in savedTab.splitTree.floating ?? [] {
            guard saved.frame.count == 4, let node = buildNode(from: saved.node, paneViews: &allPanes) else { continue }
            let f = saved.frame.map { CGFloat($0) }
            let layer = SplitTree<SplitPaneView>.Floating(
                id: saved.id, frame: CGRect(x: f[0], y: f[1], width: f[2], height: f[3]), node: node,
                title: saved.title ?? "")
            if saved.isMinimized {
                splitTree.minimized.append(.init(id: saved.id, title: saved.title ?? FloatingPanes.untitled,
                                                 mark: node.leaves().first.flatMap { FloatingPanes.mark(of: $0) }, layer: layer))
            } else {
                splitTree.floating.append(layer)
            }
        }

        // A layout whose tiled panes weren't saved (private pages) takes a
        // floating group as its layout rather than losing the tab.
        splitTree = LocalFloatingPanes.settled(splitTree)
        guard splitTree.root != nil else {
            Ghostty.logger.warning("Skipping empty tab during restoration")
            return nil
        }

        // A pane restored minimized waits out of sight; focus one on screen.
        let shown = splitTree.shownLeaves
        let focused = savedTab.focusedTerminalId.flatMap { id in shown.first { $0.uuid == id } } ?? shown.first

        // Use the restoration initializer so the saved title survives:
        // the initializer calls startObserving(preserveExistingTitle: true)
        // which dropFirst()'s the focused view's pre-connect "ghostty"
        // emission.
        let tab = TerminalTab(
            restoringTitle: savedTab.title,
            splitTree: splitTree,
            focusedPane: focused,
            windowId: windowId
        )

        for pane in allPanes {
            pane.containingTabID = tab.id
        }

        // A saved hidden flag reaching the NORMAL path is necessarily a hidden
        // GATEWAY tab (window tabs take the placeholder early-return above).
        // Never apply it directly — a hidden tab whose tmux resume fails would
        // be unreachable; stash it for markGatewayTab to consume after the
        // first successful reconcile. (id=tmux-hidden-gateway)
        if savedTab.isHiddenTmuxWindow == true {
            tab.pendingHiddenTmuxGatewayRestore = true
        }

        // Re-apply tab theme override with new tab ID if there was one for the old ID
        themeOverrideManager.moveTabOverride(from: savedTab.id, to: tab.id)

        return tab
    }

    /// Build a live SplitTree node from serialized data
    private func buildNode(
        from node: SerializableSplitTree.SerializableNode,
        paneViews: inout [SplitPaneView]
    ) -> SplitTree<SplitPaneView>.Node? {
        switch node {
        case .leaf(let leafData):
            // Convert connection config
            // A pane kind a newer build saved: drop it and keep the rest.
            if leafData.connectionConfig.type == .unrecognized, leafData.connectionConfig.browserConfig == nil { return nil }
            var connectionConfig = leafData.connectionConfig.toConnectionConfig()

            // Browser pane: no surface; the page loads when the pane is first shown.
            if case .browser(let browserConfig) = connectionConfig {
                ResumeDebugLogger.shared.log("buildNode leaf: uuid=\(leafData.terminalId.uuidString.prefix(8)), config=browser")
                let pane = makeBrowserPane(config: browserConfig, uuid: leafData.terminalId, logicallyFocused: false)
                pane.userOverrideTitle = leafData.userOverrideTitle
                paneViews.append(pane)
                return .leaf(view: pane)
            }

            // Screen Sharing pane: no Ghostty surface. The shared factory
            // wires host-key prompts; `didMoveToWindow` → `connectIfNeeded()`
            // reconnects (Keychain password, or the in-pane prompt on a miss).
            if case .vnc(let vncConfig) = connectionConfig {
                ResumeDebugLogger.shared.log("buildNode leaf: uuid=\(leafData.terminalId.uuidString.prefix(8)), config=vnc")
                let pane = makeVNCPane(
                    config: vncConfig,
                    sourceProfileID: leafData.sourceProfileID,
                    uuid: leafData.terminalId,
                    logicallyFocused: false
                )
                pane.userOverrideTitle = leafData.userOverrideTitle
                pane.restorationState = .pendingReconnect
                paneViews.append(pane)
                return .leaf(view: pane)
            }

            if case .kvm(let kvmConfig) = connectionConfig {
                ResumeDebugLogger.shared.log("buildNode leaf: uuid=\(leafData.terminalId.uuidString.prefix(8)), config=kvm")
                let pane = makeKVMPane(
                    config: kvmConfig,
                    sourceProfileID: leafData.sourceProfileID,
                    uuid: leafData.terminalId,
                    logicallyFocused: false
                )
                pane.userOverrideTitle = leafData.userOverrideTitle
                pane.restorationState = .pendingReconnect
                paneViews.append(pane)
                return .leaf(view: pane)
            }

            // For local shells, apply the saved working directory
            if case .local = connectionConfig,
               let cwd = leafData.lastKnownWorkingDirectory {
                connectionConfig = .local(workingDirectory: cwd)
            }

            // Create terminal view in "pending reconnection" state
            let configType: String = switch connectionConfig {
            case .trzsz: "trzsz"
            case .mosh: "mosh"
            case .ssh: "ssh"
            case .local: "local"
            case .shellLaunchedTrzsz: "shellLaunchedTrzsz"
            case .shellLaunchedMosh: "shellLaunchedMosh"
            case .shellLaunchedSSH: "shellLaunchedSSH"
            case .kubernetes: "kubernetes"
            case .console: "console"
            case .ec2Console: "ec2Console"
            case .trzszTransfer: "trzszTransfer"
            case .vnc: "vnc"
            case .kvm: "kvm"
            case .browser: "browser"
            }
            ResumeDebugLogger.shared.log("buildNode leaf: uuid=\(leafData.terminalId.uuidString.prefix(8)), config=\(configType)")

            guard let appPtr = ghosttyApp.app else {
                Ghostty.logger.error("Cannot create restored terminal: Ghostty app not initialized")
                return nil
            }
            let terminalView = Ghostty.TerminalView(
                appPtr,
                ghosttyApp: ghosttyApp,
                uuid: leafData.terminalId,
                connectionConfig: connectionConfig,
                windowId: windowId
            )
            terminalView.sourceProfileID = leafData.sourceProfileID
            terminalView.fontSizeOverride = leafData.fontSizeOverride
            terminalView.setWindowActive(isWindowFocused)
            terminalView.userOverrideTitle = leafData.userOverrideTitle
            terminalView.restoredTrzszLastConnectedAt = leafData.trzszLastConnectedAt
            terminalView.muxAutoStartFallback = .init(saved: leafData.muxAutoStartFellBack)
            // Remember if this leaf was a live tmux -CC gateway so the session
            // resume path can re-enter control mode (maybeResumeTmuxControlMode).
            terminalView.restoredWasTmuxGateway = (leafData.wasTmuxGateway ?? false) && connectionConfig.isTrzsz
            #if targetEnvironment(macCatalyst)
            if case .local = connectionConfig {
                terminalView.restoredLocalMultiplexerAttachment = leafData.localMultiplexerAttachment
                terminalView.skipLocalMultiplexerScrollback = leafData.localMultiplexerAttachment != nil
            }
            #endif
            terminalView.tmuxResumeCancelRequested = leafData.tmuxResumeCancelRequested ?? false
            terminalView.restorationState = Ghostty.TerminalView.RestorationState.pendingReconnection
            terminalView.onAgentApprovalRequired = { @MainActor @Sendable request in
                self.handleAgentApprovalRequest(request)
            }
            self.wireGPGApprovalCallbacks(on: terminalView)
            if connectionConfig.requiresSSHCallbacks {
                let restoredTerminal = terminalView
                terminalView.onAuthenticationRequired = { @MainActor @Sendable [weak restoredTerminal] config in
                    if let restoredTerminal {
                        self.handleAuthenticationRequired(for: restoredTerminal, config: config)
                    }
                }
                terminalView.onHostKeyValidationRequired = { @MainActor @Sendable request, validatedTerminal in
                    await self.handleHostKeyValidation(request: request, terminalView: validatedTerminal)
                }
            }

            paneViews.append(terminalView)
            return .leaf(view: terminalView)

        case .split(let splitData):
            let left = buildNode(from: splitData.left, paneViews: &paneViews)
            let right = buildNode(from: splitData.right, paneViews: &paneViews)
            // A side that can't be rebuilt collapses the split to the other.
            guard let leftNode = left, let rightNode = right else { return left ?? right }

            let direction: SplitTree<SplitPaneView>.Direction =
                splitData.direction == .horizontal ? .horizontal : .vertical

            return .split(.init(
                direction: direction,
                ratio: splitData.ratio,
                left: leftNode,
                right: rightNode
            ))
        }
    }

    #if targetEnvironment(macCatalyst)
    /// Materialize any saved regular windows that Catalyst did not recreate
    /// itself. Delayed slightly so OS-restored scenes get a chance to claim
    /// their exact saved IDs before we ask for fresh fallback scenes — kept short
    /// (the actual wrong-window safety is `getPendingState`'s fallback ID-matching,
    /// not this timer) so secondary windows appear quickly.
    static func schedulePendingRegularWindowRestoration(after delay: Duration = .milliseconds(100)) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            let count = WindowStateManager.shared.claimPendingRegularWindowActivationCount()
            guard count > 0 else { return }

            Ghostty.logger.info("Requesting \(count) additional window(s) for state restoration")
            for _ in 0..<count {
                UIApplication.shared.requestSceneSessionActivation(
                    nil,
                    userActivity: nil,
                    options: nil,
                    errorHandler: { error in
                        Task { @MainActor in
                            if WindowStateManager.shared.releasePendingRegularWindowActivationReservationAfterFailure() {
                                Self.schedulePendingRegularWindowRestoration(after: .seconds(1))
                            }
                        }
                        Ghostty.logger.error("Failed to create restoration window: \(error.localizedDescription)")
                    }
                )
            }
        }
    }

    /// This window's live `UIWindowScene`, found via the windowId→sceneSessionId
    /// registry. Returns nil before the scene reporter has linked them, or if the
    /// window is no longer connected.
    static func windowScene(forWindowId windowId: String) -> UIWindowScene? {
        guard let sessionId = TerminalWindowRegistry.sceneSessionId(for: windowId) else { return nil }
        return UIApplication.shared.connectedScenes.first {
            ($0 as? UIWindowScene)?.session.persistentIdentifier == sessionId
        } as? UIWindowScene
    }

    /// The saved Catalyst frame for a window, or nil if geometry wasn't captured.
    static func savedFrame(from state: SerializableWindow) -> CGRect? {
        guard let x = state.frameOriginX, let y = state.frameOriginY,
              let w = state.frameWidth, let h = state.frameHeight,
              w >= 1, h >= 1 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Stash this window's saved size/position so it can be applied exactly once
    /// the window's scene link is live. Claims first-window status *synchronously*
    /// here so call order (the primary window appears before any respawn) decides
    /// it — not the deferred execution order. `savedFrame` is nil for a brand-new
    /// (non-restored) window. Then attempts an immediate apply in case the scene
    /// link is already up (the `WindowSceneReporter` callback may have fired first).
    func stashPendingGeometryRestore(savedFrame: CGRect?) {
        guard windowId != "visor" else { return }
        pendingRestoreFrame = savedFrame
        isFirstRestoredWindow = WindowGeometryRestoreState.claimFirstWindow()
        geometryRestoreApplied = false
        geometryRestorePending = true
        tryApplyPendingGeometry()
    }

    /// Apply the stashed per-window geometry once — to (a) restore its saved size
    /// + position and (b) work around the long-standing Catalyst bug where a
    /// *secondary* window's SwiftUI content renders blank until the user manually
    /// resizes it.
    ///
    /// This is event-driven: it is called both from the `WindowSceneReporter`
    /// callback (the moment the windowId→scene link is published) and from
    /// `stashPendingGeometryRestore` (in case the link was already up). It no-ops
    /// until a restore is pending, not yet applied, and the scene resolves —
    /// finding the scene means the window has laid out, so the geometry change can
    /// act as the layout trigger. A single next-runloop fallback covers the narrow
    /// window where onAppear stashes after the only reporter publish.
    ///
    /// Reliability matters: a blank window saves its (un-restored) size, so a fix
    /// conditional on a size delta can fail for that window on *every* subsequent
    /// launch. So `applyGeometry` is deterministic — first window restores-if-
    /// different (no flash), every later window gets a guaranteed two-step change.
    func tryApplyPendingGeometry(allowRetry: Bool = true) {
        guard geometryRestorePending, !geometryRestoreApplied,
              windowId != "visor" else { return }
        let capturedWindowId = windowId
        guard let scene = Self.windowScene(forWindowId: capturedWindowId) else {
            // Link not yet published. The reporter callback is the primary
            // trigger; this single retry only covers stash-before-publish races.
            if allowRetry {
                DispatchQueue.main.async { self.tryApplyPendingGeometry(allowRetry: false) }
            }
            return
        }
        geometryRestoreApplied = true
        geometryRestorePending = false
        let savedFrame = pendingRestoreFrame
        let isFirst = isFirstRestoredWindow
        // Once the NSWindow is on screen, or as it is ordered in: the stale
        // layout is in place, and the change lands before or as the window
        // first shows instead of after. The fallback is the old settle margin.
        CatalystSceneDelegate.whenWindowOnScreen(scene, fallback: 0.1) {
            Self.applyGeometry(
                to: scene, savedFrame: savedFrame,
                isFirstWindow: isFirst, windowId: capturedWindowId)
        }
    }

    private static func applyGeometry(
        to scene: UIWindowScene, savedFrame: CGRect?, isFirstWindow: Bool, windowId: String
    ) {
        let current = scene.effectiveGeometry.systemFrame

        // Resolve the target frame: the saved frame if it's mostly on a visible
        // screen, else its size at the current origin (a saved position on a
        // now-disconnected display); or the current frame if nothing was saved.
        let target: CGRect
        if let savedFrame {
            let screen = scene.screen.bounds
            let overlap = savedFrame.intersection(screen)
            let savedArea = savedFrame.width * savedFrame.height
            let mostlyVisible = savedArea > 0 &&
                (overlap.width * overlap.height) / savedArea >= 0.5
            target = mostlyVisible
                ? savedFrame
                : CGRect(origin: current.origin, size: savedFrame.size)
        } else if isFirstWindow {
            // Old save (pre per-window frame) on the first restored window: fall
            // back to the last-focused size so it doesn't open at the OS default.
            // First-window-only, so this can't collapse every window to one size;
            // it self-heals once the next autosave writes per-window frames.
            target = CGRect(origin: current.origin, size: WindowSizeManager.shared.frameForNewWindow().size)
        } else {
            target = current
        }

        if isFirstWindow {
            // Primary window renders fine and is already pre-sized at connect;
            // restore size only if it differs (no nudge, no flash).
            guard !target.equalTo(current) else { return }
            Ghostty.logger.info("Restored window geometry: \(Int(target.width))x\(Int(target.height))")
            CatalystSceneDelegate.requestGeometry(target, for: scene)
            return
        }

        // Secondary window: the two-step request restores size AND reliably
        // triggers the skipped layout pass.
        Ghostty.logger.info("Restored window geometry: \(Int(target.width))x\(Int(target.height))")
        CatalystSceneDelegate.requestGeometry(target, for: scene, forcingLayout: true)
    }
    #endif

}

#if targetEnvironment(macCatalyst)
extension MainView {
    /// The whole tab must be local. Reopening a mixed tab could reconnect to
    /// a remote host, and a projected pane belongs to its server.
    func canReopenLocalTab(_ tab: TerminalTab) -> Bool {
        guard !tab.isTmuxGateway, !tab.isTmuxWindow,
              !tab.isHerdrGateway, !tab.isHerdrWindow,
              !tab.isHerdrCoreGateway, !tab.isHerdrCoreWindow,
              !tab.isRexGateway, !tab.isRexWindow, !tab.splitTree.isEmpty else { return false }
        return tab.splitTree.allSatisfy { pane in
            guard let terminal = pane.asTerminal, case .local = terminal.connectionConfig else { return false }
            return !terminal.isMultiplexerPane && !terminal.isHerdrCorePane && !terminal.isRexPane
                && terminal.localMultiplexerAttachmentForPersistence == nil
        }
    }

    func rememberClosedLocalTab(_ tab: TerminalTab) {
        guard canReopenLocalTab(tab) else { return }
        let saved = SerializableTab(id: tab.id, title: tab.title, splitTree: tab.splitTree.serialize(),
                                    focusedTerminalId: tab.focusedPane?.uuid, windowId: windowId)
        guard saved.terminalCount == tab.splitTree.count else { return }
        var scrollback: [UUID: Data] = [:]
        for terminal in tab.splitTree.terminalLeaves {
            scrollback[terminal.uuid] = ScrollbackPersistenceManager.captureForReopening(terminal)
        }
        ClosedLocalTabs.shared.push(.init(tab: saved, scrollback: scrollback,
                                          theme: themeOverrideManager.getTabTheme(tabId: tab.id),
                                          group: tabsModel.tabGroupOverrides[tab.id]))
    }

    @discardableResult
    func reopenClosedTab() -> Bool {
        guard let entry = ClosedLocalTabs.shared.last, let tab = restoreTab(entry.tab) else { return false }
        ClosedLocalTabs.shared.didReopen()
        for terminal in tab.splitTree.terminalLeaves {
            terminal.reopenedScrollback = entry.scrollback[terminal.uuid]
        }
        if let theme = entry.theme {
            themeOverrideManager.setTabTheme(tabId: tab.id, themeName: theme)
        }
        showConnectionSidebar = false
        tab.focusedPane?.isLogicallyFocused = true
        let index = min(selectedTabIndex + 1, terminals.count)
        terminals.insert(tab, at: index)
        tabsModel.tabGroupOverrides[tab.id] = entry.group
        tabsModel.pendingScrollToTabID = tab.id
        selectedTabIndex = index
        if let pane = tab.focusedPane { setFocusedPane(pane, inTab: index) }
        WindowStateManager.shared.markPopulatedStateMaterialized()
        return true
    }
}
#endif

extension MainView {
    /// The tab's title, unless it comes from a page that isn't saved: then a
    /// saved pane's, so a private page's title never reaches disk.
    static func persistedTitle(of tab: TabModel) -> String {
        guard let focused = tab.focusedPane as? any ConnectionPane, focused.persistableConnectionConfig == nil else {
            return tab.title
        }
        for pane in tab.splitTree {
            if let connection = pane as? any ConnectionPane {
                if connection.persistableConnectionConfig != nil { return connection.paneDisplayName }
            } else if let terminal = pane.asTerminal {
                return terminal.userOverrideTitle ?? FloatingPanes.title(of: terminal) ?? terminal.connectionConfig.displayName
            }
        }
        return ""
    }
}
