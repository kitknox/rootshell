//
//  MainView+Splits.swift
//  rootshell
//
//  Split management for MainView.
//  Extracted for build parallelization.
//

import SwiftUI
import GhosttyKit
import os

// MARK: - Split Management

extension MainView {

    func handlePaneMove(tabID: UUID, source: SplitPaneView, destination: SplitPaneView, zone: PaneDropZone) {
        guard let index = terminals.firstIndex(where: { $0.id == tabID }),
              index == selectedTabIndex, !isAnySheetPresented, appTabSwipeState == nil,
              !tabExpose.isActive, tabsModel.fullScreenPaneID == nil else { return }
        let tab = terminals[index]
        guard !tab.paneMove.isPending, tab.splitTree.zoomed == nil,
              tab.splitTree.root?.contains(source) == true, tab.splitTree.root?.contains(destination) == true,
              !tab.splitTree.contains(where: { $0.isDetachedForFullScreen }),
              PaneMoveEligibility.allows(source, destination) else { return }

        if let binding = source.asTerminal?.tmuxPaneBinding {
            guard let targetBinding = destination.asTerminal?.tmuxPaneBinding,
                  let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
                  let command = zone.tmuxMoveCommand(
                    source: .init(ownerID: binding.parentUUID, windowID: binding.windowId, paneID: binding.paneId),
                    destination: .init(ownerID: targetBinding.parentUUID, windowID: targetBinding.windowId, paneID: targetBinding.paneId)
                  ),
                  let requestID = tab.paneMove.begin() else { return }
            let focusRevision = tab.paneFocusRevision
            let selectionRevision = tabsModel.selectionRevision
            Task { @MainActor in
                do {
                    _ = try await controller.sendCommandWithReply(command)
                    tab.paneMove.finish(requestID)
                    // tmux owns the tree; %layout-change will move the existing
                    // surfaces. This is only the user's one-shot focus request.
                    guard tabsModel.selectionRevision == selectionRevision,
                          tab.paneFocusRevision == focusRevision,
                          let currentIndex = terminals.firstIndex(where: { $0 === tab }),
                          currentIndex == selectedTabIndex,
                          !isAnySheetPresented, isWindowFocused,
                          tab.splitTree.contains(source),
                          source.asTerminal?.tmuxPaneBinding?.parentUUID == binding.parentUUID,
                          source.asTerminal?.tmuxPaneBinding?.windowId == binding.windowId else { return }
                    setFocusedPane(source, inTab: currentIndex)
                } catch {
                    tab.paneMove.finish(requestID, error: String(localized: "Couldn’t move pane: \(error.localizedDescription)"))
                    Ghostty.logger.error("Pane move failed: \(error.localizedDescription)")
                }
            }
            return
        }

        // A Rex block: the server moves it and its next view rebuilds the tree.
        if let binding = source.asTerminal?.rexPaneBinding {
            guard let target = destination.asTerminal?.rexPaneBinding else { return }
            RexController.controller(forGateway: binding.gatewayUUID)?.requestMove(binding, beside: target, zone: zone)
            return
        }

        // herdr control mode: `pane.move` into the pane's own tab answers
        // `same_tab` and `layout.apply` respawns the tab, so `pane.swap` is the
        // only in-tab primitive. The drop exchanges the panes; the zone is only
        // a hit test, and the following `tab.layout` record repositions them.
        if let binding = source.asTerminal?.herdrPaneBinding {
            guard let targetBinding = destination.asTerminal?.herdrPaneBinding,
                  let controller = HerdrController.controller(forGateway: binding.gatewayUUID),
                  let requestID = tab.paneMove.begin() else { return }
            let focusRevision = tab.paneFocusRevision
            let selectionRevision = tabsModel.selectionRevision
            Task { @MainActor in
                do {
                    // performManagement marks the controller busy and bumps
                    // managementRevision, so a legacy poll in flight since
                    // before the swap cannot restore the old arrangement over
                    // it, and its defer clears legacySnapshotFingerprint.
                    try await controller.performManagement {
                        try await controller.swapPanes(binding.paneId, targetBinding.paneId)
                    }
                    tab.paneMove.finish(requestID)
                    // herdr owns the tree. This is the user's one-shot focus
                    // request, re-asserted after the swap's snapshot readback.
                    guard tabsModel.selectionRevision == selectionRevision,
                          tab.paneFocusRevision == focusRevision,
                          let currentIndex = terminals.firstIndex(where: { $0 === tab }),
                          currentIndex == selectedTabIndex,
                          !isAnySheetPresented, isWindowFocused,
                          tab.splitTree.contains(source),
                          source.asTerminal?.herdrPaneBinding?.gatewayUUID == binding.gatewayUUID,
                          source.asTerminal?.herdrPaneBinding?.tabId == binding.tabId else { return }
                    setFocusedPane(source, inTab: currentIndex)
                } catch is CancellationError {
                    // The controller moved on (detach, reconnect): nothing to report.
                    tab.paneMove.finish(requestID)
                } catch {
                    let reason = controller.managementFailureDescription(error)
                    tab.paneMove.finish(requestID, error: String(localized: "Couldn’t move pane: \(reason)"))
                    Ghostty.logger.error("herdr pane swap failed: \(error.localizedDescription)")
                }
            }
            return
        }

        // Local companions can exchange places around a server's viewport.
        // The server's own subtree stays intact.
        let localCompanions = source is any ConnectionPane && destination is any ConnectionPane
        guard localCompanions || (!tab.isMultiplexerWindow && !tab.splitTree.terminalLeaves.contains(where: {
            $0.isMultiplexerPane || $0.isRexPane || $0.isHerdrCorePane
        })) else { return }
        do {
            if let direction = zone.direction {
                tab.splitTree = try tab.splitTree.moving(view: source, to: destination, direction: direction)
            } else {
                tab.splitTree = try tab.splitTree.swapping(source, with: destination)
            }
            setFocusedPane(source, inTab: index)
        } catch {
            Ghostty.logger.error("Invalid native pane move: \(error.localizedDescription)")
        }
    }

    func handleSplitResize(tabIndex: Int, node: SplitTree<SplitPaneView>.Node, ratio: Double) {
        guard tabIndex < terminals.count else { return }

        // Update the split ratio in the tree
        do {
            if case .split(let split) = node {
                let newSplit = SplitTree<SplitPaneView>.Node.Split(
                    direction: split.direction,
                    ratio: ratio,
                    left: split.left,
                    right: split.right
                )
                terminals[tabIndex].splitTree = try terminals[tabIndex].splitTree.replace(
                    node: node,
                    with: .split(newSplit)
                )

                // Post layout invalidation to ensure terminals receive resize notification
                NotificationCenter.default.post(name: .terminalLayoutInvalidation, object: nil)
            }
        } catch {
            Ghostty.logger.error("Failed to resize split: \(error)")
        }
    }

    /// `startDirectory` (absolute, on the pane's target) makes the new shell
    /// start there instead of inheriting; nil keeps today's behaviour.
    func createSplit(direction: SplitTree<SplitPaneView>.NewDirection, startDirectory: String? = nil) {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        if let vnc = terminals[selectedTabIndex].focusedPane as? VNCPaneView {
            createVNCConnectionPane(with: vnc.config, placement: .split(direction), sourceProfileID: vnc.sourceProfileID)
            return
        }
        if let kvm = terminals[selectedTabIndex].focusedPane as? KVMPaneView {
            createKVMConnectionPane(with: kvm.config, placement: .split(direction), sourceProfileID: kvm.sourceProfileID)
            return
        }
        if let browser = terminals[selectedTabIndex].focusedPane as? BrowserPaneView {
            openBrowserPage(config: browser.splitConfig(), placement: .split(direction))
            return
        }
        guard let focusedTerminal = terminals[selectedTabIndex].focusedTerminal else { return }

        // tmux control mode: the tmux server owns this window's topology. Ask it
        // to split; the resulting %layout-change drives the reconcile that builds
        // the real, bound pane surface and the native split. Splitting locally
        // here would flash a pane that the next reconcile discards (tmux's layout
        // has no such pane). The gateway tab itself has no tmuxPaneBinding, so it
        // still splits locally.
        if focusedTerminal.isTmuxPane {
            focusedTerminal.requestTmuxSplit(direction, startDirectory: startDirectory)
            return
        }
        // herdr control mode: same round trip; the `tab.layout` record that
        // follows `pane.split` builds the pane surface and the native split.
        if focusedTerminal.isHerdrPane {
            focusedTerminal.requestHerdrSplit(direction, cwd: startDirectory)
            return
        }
        // herdr-core terminals are single surfaces; the core has no layout.
        if focusedTerminal.isHerdrCorePane { return }
        // A Rex window: the server splits the block and its next view builds
        // the pane.
        if focusedTerminal.isRexPane {
            RexController.controller(for: focusedTerminal)?.requestSplit(
                of: focusedTerminal,
                horizontal: direction == .left || direction == .right,
                before: direction == .left || direction == .up)
            return
        }

        guard let newTerminalView = makeSplitTerminal(
            from: focusedTerminal, startDirectory: startDirectory, tabID: terminals[selectedTabIndex].id) else { return }

        // Insert the new split
        do {
            terminals[selectedTabIndex].splitTree = try terminals[selectedTabIndex].splitTree.insert(
                view: newTerminalView,
                at: focusedTerminal,
                direction: direction
            )
            setFocusedTerminal(newTerminalView, inTab: selectedTabIndex)

            // Post layout invalidation to ensure all terminals receive resize notification
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NotificationCenter.default.post(name: .terminalLayoutInvalidation, object: nil)
            }
        } catch {
            Ghostty.logger.error("Failed to create split: \(error)")
        }
    }

    /// Opens a shell like the tab's focused one in a new floating pane over
    /// a local tab's layout, and gives it the keyboard.
    func createLocalFloatingPane(inTabWithID tabID: UUID) {
        guard let tabIndex = terminals.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = terminals[tabIndex]
        if LocalFloatingPanes.sourceTerminal(in: tab) == nil, let browser = tab.focusedPane as? BrowserPaneView {
            openBrowserPage(config: browser.splitConfig(), placement: .floating, inTabAt: tabIndex)
            return
        }
        guard LocalFloatingPanes.holds(tab),
              let source = LocalFloatingPanes.sourceTerminal(in: tab),
              let view = makeSplitTerminal(from: source, startDirectory: nil, tabID: tab.id) else { return }
        LocalFloatingPanes.shared.addLayer(holding: view, to: tab)
        if tabIndex == selectedTabIndex {
            setFocusedTerminal(view, inTab: tabIndex)
        } else {
            tab.focusedPane = view
        }
    }

    /// A new terminal for a split of `focusedTerminal`'s tab, connected as it is.
    private func makeSplitTerminal(from focusedTerminal: Ghostty.TerminalView, startDirectory: String?,
                                   tabID: UUID) -> Ghostty.TerminalView? {
        guard let app = ghosttyApp.app else { return nil }

        // Get connection config from FOCUSED terminal (not tab level)
        // Use forNewSplit() to create fresh session IDs for K8s, etc.
        var connectionConfig = focusedTerminal.connectionConfig.forNewSplit()
        if let startDirectory, let redirected = connectionConfig.startingIn(directory: startDirectory) {
            connectionConfig = redirected
        }

        // Create a new terminal view for the split with inherited connection config
        let newTerminalView = Ghostty.TerminalView(
            app,
            ghosttyApp: ghosttyApp,
            connectionConfig: connectionConfig,
            windowId: windowId
        )
        // An independent split belongs to the same originating profile.
        // A not-yet-consumed transfer falls back to local and has no provenance.
        if case .trzszTransfer = focusedTerminal.connectionConfig {
            newTerminalView.sourceProfileID = nil
        } else {
            newTerminalView.sourceProfileID = focusedTerminal.sourceProfileID
        }
        newTerminalView.setWindowActive(isWindowFocused)
        newTerminalView.onAgentApprovalRequired = { @MainActor @Sendable request in
            handleAgentApprovalRequest(request)
        }
        wireGPGApprovalCallbacks(on: newTerminalView)

        // Set up host key validation callback if this is an SSH session
        if connectionConfig.requiresSSHCallbacks {
            let sshSplitTerminal = newTerminalView
            newTerminalView.onAuthenticationRequired = { @MainActor @Sendable [weak sshSplitTerminal] config in
                if let sshSplitTerminal {
                    handleAuthenticationRequired(for: sshSplitTerminal, config: config)
                }
            }
            newTerminalView.onHostKeyValidationRequired = { @MainActor @Sendable request, validatedTerminal in
                await handleHostKeyValidation(request: request, terminalView: validatedTerminal)
            }
        }

        // Set containing tab ID before inserting
        newTerminalView.containingTabID = tabID
        return newTerminalView
    }

    func navigateSplit(direction: SplitTree<SplitPaneView>.FocusDirection) {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        let tree = tab.splitTree
        guard let focusedPane = tab.focusedPane,
              let currentNode = tree.node(view: focusedPane),
              let targetView = tree.focusTarget(for: direction, from: currentNode) else { return }

        // Zoom hides tiled siblings, but floating panes remain visible.
        if !tab.isMultiplexerWindow, let zoomed = tree.zoomed,
           tree.root?.contains(targetView) == true, !zoomed.contains(targetView) {
            tab.splitTree = tree.toggleZoom(for: zoomed)
        }
        setFocusedPane(targetView, inTab: selectedTabIndex)
    }

    /// Navigate to a specific terminal from a notification click
    func navigateToTerminal(tabID: UUID, surfaceID: UUID) {
        // Find the tab index
        guard let tabIndex = terminals.firstIndex(where: { $0.id == tabID }) else {
            Ghostty.logger.warning("Cannot navigate to terminal: tab \(tabID) not found")
            return
        }

        // Switch to the tab
        selectedTabIndex = tabIndex

        // Find the pane view by surface ID
        for paneView in terminals[tabIndex].splitTree {
            if paneView.uuid == surfaceID {
                // The tab-change watchdog never sees a same-tab move.
                let tree = terminals[tabIndex].splitTree
                if let fullScreenPane = paneFullScreen.pane, fullScreenPane !== paneView,
                   tree.contains(where: { $0 === fullScreenPane }) {
                    paneFullScreen.exitForSiblingFocus()
                }
                // Multiplexer selection updates zoom through the server layout.
                if !terminals[tabIndex].isMultiplexerWindow,
                   let zoomed = tree.zoomed, !zoomed.contains(paneView) {
                    terminals[tabIndex].splitTree = tree.toggleZoom(for: zoomed)
                }
                setFocusedPane(paneView, inTab: tabIndex)
                Ghostty.logger.info("Navigated to terminal \(surfaceID.uuidString.prefix(8)) in tab \(tabIndex)")
                return
            }
        }

        // If specific surface not found, just focus the first pane in the tab
        if let firstPane = terminals[tabIndex].splitTree.first {
            setFocusedPane(firstPane, inTab: tabIndex)
            Ghostty.logger.info("Surface not found, focused first terminal in tab \(tabIndex)")
        }
    }

    func equalizeSplits() {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        if tab.isTmuxWindow {
            TmuxController.controller(forWindowTab: tab)?.requestEqualizeSplits(tab)
            return
        }
        // Herdr owns these ratios; a local edit is lost on its next layout.
        if tab.isHerdrWindow {
            HerdrController.controller(forTab: tab)?.requestEqualizeSplits(tab)
            return
        }
        if tab.isRexWindow {
            RexController.controller(forTab: tab)?.requestEqualizeSplits(tab)
            return
        }
        tab.splitTree = tab.splitTree.equalize()
    }

    func toggleSplitZoom() {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        guard tab.canTogglePaneZoom, let focusedPane = tab.focusedPane else { return }

        // tmux control mode: zoom is server state. Send resize-pane -Z and let
        // the %layout-change reconcile project the zoom into SplitTree.zoomed
        // (id=tmux-zoom). Zooming locally instead desyncs: the next reconcile
        // rebuilds the split tree from tmux's layout and wipes the local zoom.
        // The gateway tab has no tmuxPaneBinding, so it keeps the local path.
        if let terminal = focusedPane.asTerminal, terminal.isTmuxPane {
            terminal.requestTmuxToggleZoom()
            return
        }
        if let terminal = focusedPane.asTerminal, terminal.isHerdrPane {
            terminal.requestHerdrToggleZoom()
            return
        }
        // Zoom is the Rex server's state too; its next view sets it here.
        if let terminal = focusedPane.asTerminal, terminal.isRexPane {
            RexController.controller(for: terminal)?.requestZoom(of: terminal)
            return
        }

        guard !tab.isMultiplexerWindow, let currentNode = tab.splitTree.root?.node(view: focusedPane) else { return }
        tab.splitTree = tab.splitTree.toggleZoom(for: currentNode)
    }

    /// Toolbar zoom toggle. tmux and herdr get one server toggle per tap rather
    /// than a choice from `splitTree.zoomed`, so taps that beat the reconcile still alternate.
    /// `pane` is the one to zoom, from its own handle or menu; else the focused one.
    func togglePaneZoom(of pane: SplitPaneView? = nil) {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        let tree = tab.splitTree
        if let pane, tree.zoomed == nil, tab.focusedPane !== pane, tree.root?.contains(pane) == true {
            setFocusedPane(pane, inTab: selectedTabIndex)
        }
        guard tab.canTogglePaneZoom else { return }
        var zoomedView: SplitPaneView?
        if case .leaf(let view) = tree.zoomed { zoomedView = view }
        if let terminal = (zoomedView ?? tab.focusedPane)?.asTerminal {
            if terminal.isTmuxPane {
                terminal.requestTmuxToggleZoom()
                return
            }
            if terminal.isHerdrPane {
                terminal.requestHerdrToggleZoom()
                return
            }
            if terminal.isRexPane {
                RexController.controller(for: terminal)?.requestZoom(of: terminal)
                return
            }
        }
        guard !tab.isMultiplexerWindow else { return }
        if let zoomed = tree.zoomed {
            tab.splitTree = tree.toggleZoom(for: zoomed)
        } else if tree.count > 1, let focused = tab.focusedPane,
                  let node = tree.root?.node(view: focused) {
            tab.splitTree = tree.toggleZoom(for: node)
        }
    }

    /// Pane swipe presets: all panes, each pane zoomed in tree order, then all
    /// panes again. A tab with one pane switches tabs instead.
    func cyclePaneZoom(forward: Bool) {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        guard !tab.paneMove.isPending, tabsModel.fullScreenPaneID == nil else { return }
        let tree = tab.splitTree
        // Zoom is the layout's: local floating panes stay out of the cycle.
        let terminalPanes = tree.terminalLeaves
        let serverZoom = tab.isMultiplexerWindow || terminalPanes.contains { $0.isTmuxPane || $0.isHerdrPane || $0.isRexPane }
        let panes: [SplitPaneView] = serverZoom ? terminalPanes : (tree.root?.leaves() ?? [])
        guard panes.count > 1 else {
            if forward { nextTab() } else { previousTab() }
            return
        }
        var zoomedPane: SplitPaneView?
        if case .leaf(let view) = tree.zoomed { zoomedPane = view }
        let zoomedIndex = zoomedPane.flatMap { zoomed in panes.firstIndex { $0 === zoomed } }
        let target = PaneZoomCycle.target(zoomedIndex: zoomedIndex, count: panes.count, forward: forward)
            .map { panes[$0] }

        // Server-owned zoom; the layout reconcile projects it back into the tree.
        if serverZoom {
            guard tab.canTogglePaneZoom else { return }
            if let target {
                SplitTreeHostingView.paneZoomRequest(for: terminalPanes)?(target.uuid)
            } else if let zoomedTerminal = zoomedPane?.asTerminal {
                if zoomedTerminal.isTmuxPane {
                    zoomedTerminal.requestTmuxToggleZoom()
                } else if zoomedTerminal.isRexPane {
                    RexController.controller(for: zoomedTerminal)?.requestZoom(of: zoomedTerminal, zoom: false)
                } else {
                    zoomedTerminal.requestHerdrToggleZoom()
                }
            }
            return
        }

        tab.splitTree = SplitTree(
            root: tree.root, zoomed: target.flatMap { tree.root?.node(view: $0) },
            floating: tree.floating, minimized: tree.minimized)
        if let target {
            setFocusedPane(target, inTab: selectedTabIndex)
        }
    }

    func closeSplit(targeting targetPane: SplitPaneView? = nil, leaveMuxSession: Bool = false) {
        Ghostty.logger.info("closeSplit() called (target=\(targetPane?.uuid.uuidString.prefix(8).description ?? "nil"), leaveMux=\(leaveMuxSession))")

        // Resolve which tab + pane to close.
        // When a specific pane is provided (e.g. from `.closeSplit` posted by an
        // async session-end), route to that pane's actual tab regardless of which
        // tab the user has since switched to. Otherwise fall back to the focused
        // pane in the selected tab (SwiftUI-Commands menu / no-object posts).
        var tabIndex: Int
        let paneToClose: SplitPaneView
        if let target = targetPane,
           let resolvedIndex = terminals.firstIndex(where: { $0.splitTree.contains(where: { $0 === target }) }) {
            tabIndex = resolvedIndex
            paneToClose = target
        } else {
            guard terminals.indices.contains(selectedTabIndex) else {
                Ghostty.logger.warning("closeSplit: selectedTabIndex (\(selectedTabIndex)) >= terminals.count (\(terminals.count))")
                return
            }
            guard let focused = terminals[selectedTabIndex].focusedPane else {
                Ghostty.logger.warning("closeSplit: no focused pane in tab \(selectedTabIndex)")
                return
            }
            tabIndex = selectedTabIndex
            paneToClose = focused
        }

        // An automatic session-end may win the race while the confirmation is
        // visible. Dismiss the stale dialog before tearing down its target.
        if pendingClosePaneID == paneToClose.uuid {
            pendingClosePaneID = nil
            pendingClosePaneCompanionIDs = []
        }
        if pendingTabClose?.lastPaneID == paneToClose.uuid {
            pendingTabClose = nil
        }

        // A herdr-core window belongs to its single terminal. Its browser
        // companions close with it, even if the terminal exits on its own.
        if paneToClose.asTerminal?.isHerdrCorePane == true, terminals[tabIndex].isHerdrCoreWindow,
           terminals[tabIndex].splitTree.paneCount > 1 {
            closeTab(at: tabIndex)
            return
        }

        // tmux control mode: route a tmux PANE close to the tmux server. tmux
        // tears the pane down and emits a topology change; the reconcile's prune
        // removes the pane view (and the tab/window when it was the last pane).
        // Closing it locally would desync — the next reconcile would re-add it.
        // The gateway view has no tmuxPaneBinding, so it uses the normal path.
        if let terminalToClose = paneToClose.asTerminal, terminalToClose.isTmuxPane {
            // Whole-tab close: when this is the tmux window's ONLY pane, ⌘W is
            // closing the whole tab, so honor the user-configured close action
            // (kill-window / detach / hide / ask). A multi-pane window keeps the
            // per-pane kill-pane below. (id=tmux-tab-close-action)
            if let tab = terminals.first(where: { $0.splitTree.contains(where: { $0 === terminalToClose }) }),
               tab.isTmuxWindow,
               tab.splitTree.terminalLeaves.filter({ $0.isTmuxPane }).count
                   + tab.splitTree.minimized.filter({ $0.layer == nil }).count == 1,
               handleTmuxWindowTabClose(tab) {
                return
            }
            terminalToClose.requestTmuxKillPane()
            return
        }
        // herdr control mode: the server closes the pane and its topology
        // events retire the surface (and the tab when it was the last pane).
        if let terminalToClose = paneToClose.asTerminal, terminalToClose.isHerdrPane {
            // Whole-tab close honors a non-default close action. The default
            // keeps pane.close, which retires the tab with its last pane.
            if MultiplexerTabCloseAction.current != .closeWindow,
               let tab = terminals.first(where: { $0.splitTree.contains(where: { $0 === terminalToClose }) }),
               tab.isHerdrWindow,
               tab.splitTree.terminalLeaves.filter({ $0.isHerdrPane }).count == 1,
               handleHerdrWindowTabClose(tab) {
                return
            }
            terminalToClose.requestHerdrClosePane()
            return
        }
        // A Rex block closes on the server; its next view retires the pane,
        // and the tab with its last pane.
        if let terminalToClose = paneToClose.asTerminal, terminalToClose.isRexPane,
           let controller = RexController.controller(for: terminalToClose), controller.isActive {
            // The window's last pane is the window: it follows the close
            // action, so a detach setting does not end the program.
            if MultiplexerTabCloseAction.current != .closeWindow,
               let tab = terminals.first(where: { $0.splitTree.contains(where: { $0 === terminalToClose }) }),
               tab.isRexWindow,
               tab.splitTree.terminalLeaves.filter({ $0.isRexPane }).count
                   + tab.splitTree.minimized.filter({ $0.layer == nil }).count == 1,
               handleRexWindowTabClose(tab) {
                return
            }
            controller.requestClose(of: terminalToClose)
            return
        }
        // Closing a Rex connection's status pane ends the connection, so the
        // tabs it projected go with it.
        if let controller = RexController.controller(forGateway: paneToClose.uuid) {
            controller.stop()
            guard let reindexed = terminals.firstIndex(where: {
                $0.splitTree.contains(where: { $0 === paneToClose })
            }) else { return }
            tabIndex = reindexed
        }
        // Closing a herdr gateway pane ends control mode first so the
        // projected tabs go with it instead of lingering without a stream.
        if let controller = paneToClose.asTerminal?.herdrController {
            controller.stop()
            guard let reindexed = terminals.firstIndex(where: {
                $0.splitTree.contains(where: { $0 === paneToClose })
            }) else { return }
            tabIndex = reindexed
        }
        // Same for a herdr-core gateway: its opened tabs leave before this tab
        // index is used.
        if let controller = paneToClose.asTerminal?.herdrCoreController {
            controller.stop()
            guard let reindexed = terminals.firstIndex(where: {
                $0.splitTree.contains(where: { $0 === paneToClose })
            }) else { return }
            tabIndex = reindexed
        }

        // tmux -CC gateway: tear down the window tabs/panes it projected BEFORE this
        // gateway split's own teardown. forceQuit() prunes them while the controller +
        // surface are still live; if cleanup() (below) runs first it frees the surface
        // and nils tmuxController, and the surface-freed guard then suppresses the
        // in-band %exit reconcile that used to drive the prune — orphaning the window
        // tabs (the build-112 regression from 18e46b10). prune() mutates the tab array,
        // so re-resolve this gateway's tab index; all the index/count-derived state
        // below is computed after this point. Mirrors closeTab's gateway cascade.
        // Gated on hasProjectedWindows (not isActive) so a gateway closed mid
        // graceful-detach — when isActive is already false but window tabs still
        // exist — is pruned too. ROOTSHELL-TMUX (id=tmux-gateway-close-cascade)
        if let controller = paneToClose.asTerminal?.tmuxController, controller.hasProjectedWindows {
            controller.forceQuit()
            guard let reindexed = terminals.firstIndex(where: {
                $0.splitTree.contains(where: { $0 === paneToClose })
            }) else { return }
            tabIndex = reindexed
        }

        guard let (newTree, nextFocusTarget) = removal(of: paneToClose, inTab: tabIndex) else {
            Ghostty.logger.warning("closeSplit: target pane not found in tree (tab \(tabIndex))")
            return
        }

        // Check if we're about to close the last split in the last tab
        let isLastSplitInTab = terminals[tabIndex].splitTree.paneCount == 1
        let isLastTab = terminals.count == 1

        // Capture window scene BEFORE cleanup (cleanup may nil out references)
        let windowSceneToClose = isLastSplitInTab && isLastTab ? paneToClose.window?.windowScene : nil
        Ghostty.logger.info("closeSplit: tabIndex=\(tabIndex), isLastSplitInTab=\(isLastSplitInTab), isLastTab=\(isLastTab), capturedWindowScene=\(windowSceneToClose != nil)")

        // Closing the tab: hold before cleanup frees the pane still on screen.
        if isLastSplitInTab, !isLastTab,
           holdCloseForSuccessor(ofTabAt: tabIndex, close: { [weak paneToClose] in
               // A nil target would close whatever pane is focused instead.
               guard let paneToClose,
                     terminals.contains(where: { $0.splitTree.contains(where: { $0 === paneToClose }) })
               else { return }
               closeSplit(targeting: paneToClose, leaveMuxSession: leaveMuxSession)
           }) {
            return
        }

        #if targetEnvironment(macCatalyst)
        if isLastSplitInTab, !leaveMuxSession, canReopenLocalTab(terminals[tabIndex]) {
            // Let closeTab capture the live surface and clean it up exactly
            // once. The final regular window bypasses closeTab altogether.
            if !isLastTab || isVisorWindow {
                closeTab(at: tabIndex)
                return
            }
            rememberClosedLocalTab(terminals[tabIndex])
        }
        #endif
        if isLastSplitInTab { terminals[tabIndex].playCloseEffect() }

        // Resign first responder before cleanup (cleanup sets surface to nil,
        // which causes focusDidChange(false) to bail early without resigning)
        if paneToClose.isFirstResponder {
            paneToClose.resignFirstResponder()
        }
        paneToClose.isLogicallyFocused = false

        // Cleanup the pane being closed BEFORE removing from tree, after
        // withdrawing its pending prompts so no auth future parks until the
        // login timeout. Terminals keep their user-close semantics; other
        // panes take the generic close funnel.
        // Mux detach posts leaveMuxSession so cleanup uses `.muxDetach`.
        // Close Tab also leaves a zmx session running (closing the client
        // is zmx’s detach path).
        withdrawPendingPrompts(for: paneToClose)
        if let terminalToClose = paneToClose.asTerminal {
            terminalToClose.cleanup(reason: leaveMuxSession ? .muxDetach : .userClose)
        } else {
            paneToClose.prepareForClose()
        }

        // Cascading close logic: split → tab → window
        if newTree.isEmpty {
            // Tree is empty after removing the split
            if isLastSplitInTab && isLastTab {
                #if targetEnvironment(macCatalyst)
                #if STANDALONE
                if windowId == "visor" {
                    // The visor is a persistent panel. When its last shell
                    // exits, replace it with a fresh local shell instead of
                    // dismissing the scene or leaving an empty transparent
                    // panel.
                    Ghostty.logger.info("Closing last split in visor - creating replacement shell")
                    closeTab(at: tabIndex)
                    Task { @MainActor in
                        _ = await ensureVisorHasTerminal()
                    }
                } else {
                    // Mac Catalyst: closing last window is standard macOS behavior
                    // (app stays in Dock, user reopens from menu bar)
                    Ghostty.logger.info("Closing last split in last tab - closing window (Mac Catalyst)")
                    closeCurrentWindow(windowScene: windowSceneToClose)
                }
                #else
                // Mac Catalyst: closing last window is standard macOS behavior
                // (app stays in Dock, user reopens from menu bar)
                Ghostty.logger.info("Closing last split in last tab - closing window (Mac Catalyst)")
                closeCurrentWindow(windowScene: windowSceneToClose)
                #endif
                #else
                // Presenter mirrors can't take over for the last application window.
                // A background page may have no view attached, so resolve its
                // owning scene by ID instead of closing an arbitrary active scene.
                let ownerID = windowSceneToClose?.session.persistentIdentifier ?? windowSceneSessionID
                let owner = PaneCloseConfirmationPolicy.windowToClose(
                    ownerID: ownerID,
                    windows: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                ) { scene in
                    scene.session.role == .windowApplication ? scene.session.persistentIdentifier : nil
                }
                if let owner {
                    Ghostty.logger.info("Closing last split in last tab - closing window")
                    closeCurrentWindow(windowScene: owner)
                } else {
                    Ghostty.logger.info("Closing last split in last tab - showing connection sheet")
                    closeTab(at: tabIndex)
                }
                #endif
            } else {
                // Multiple tabs exist - just close this tab
                // Note: closeTab() handles focus restoration internally via setFocusedTerminal
                closeTab(at: tabIndex)
            }
        } else {
            commitRemoval(of: paneToClose, leaving: newTree, neighbor: nextFocusTarget, inTab: tabIndex)
        }
    }

    /// `pane`'s tab without it, and the pane beside it to focus in its
    /// place. A local tab's layout never empties: when its last tiled pane
    /// goes, a floating group moves in.
    func removal(of pane: SplitPaneView, inTab tabIndex: Int)
        -> (tree: SplitTree<SplitPaneView>, neighbor: SplitPaneView?)? {
        let tree = terminals[tabIndex].splitTree
        guard let node = tree.node(view: pane) else { return nil }
        // The layout, or the floating group the pane is in.
        let container = tree.root.flatMap { $0.path(to: node) != nil ? $0 : nil }
            ?? (tree.floating + tree.hiddenLayers).first { $0.node.path(to: node) != nil }?.node
        let rest = tree.remove(node)
        let tab = terminals[tabIndex]
        let remaining = tab.isMultiplexerWindow ? rest : LocalFloatingPanes.settled(rest)
        let neighbor = container?.findNeighbor(of: node)?.leftmostLeaf()
        if pane is any ConnectionPane, !(neighbor is any ConnectionPane), let previous = tab.localPaneReturnTarget(in: remaining) {
            return (remaining, previous)
        }
        return (remaining, neighbor)
    }

    /// Puts the tree `removal(of:inTab:)` left in place and moves focus off
    /// the pane that went.
    func commitRemoval(of paneToClose: SplitPaneView, leaving newTree: SplitTree<SplitPaneView>,
                       neighbor nextFocusTarget: SplitPaneView?, inTab tabIndex: Int) {
        let hiddenBefore = Set(terminals[tabIndex].splitTree.hiddenLayers.flatMap { $0.node.leaves() }
            .map(ObjectIdentifier.init))
        terminals[tabIndex].splitTree = newTree
        // A minimized group that moved into an emptied layout draws again.
        LocalFloatingPanes.wake(newTree.shownLeaves.filter { hiddenBefore.contains(ObjectIdentifier($0)) },
                                in: terminals[tabIndex])

        // Determine the new focused split for this tab.
        //
        // If the dying split was NOT the tab's focused split and the
        // currently focused split still exists in the new tree, preserve
        // it. Only fall back to neighbor / first-leaf when the focused
        // split is the one being closed (or was nil to begin with).
        // Otherwise an async close on a non-focused split would yank
        // focus to the dying split's neighbor — wrong in the active tab
        // (steals the user's focus) and wrong in a background tab
        // (overwrites the remembered focus the user will return to).
        let currentFocused = terminals[tabIndex].focusedPane
        let newFocus: SplitPaneView?
        if let currentFocused, currentFocused !== paneToClose, newTree.contains(currentFocused) {
            newFocus = currentFocused
        } else if let target = nextFocusTarget, newTree.contains(target) {
            newFocus = target
        } else if let firstView = newTree.shownLeaves.first ?? newTree.first {
            Ghostty.logger.info("Neighbor target not found in new tree, falling back to first view: \(firstView.uuid.uuidString)")
            newFocus = firstView
        } else {
            Ghostty.logger.warning("New tree is not empty but has no first view? Tree size: \(newTree.count)")
            newFocus = nil
        }

        if tabIndex == selectedTabIndex {
            // Active tab: drive the full focus transfer (UIKit responder,
            // Ghostty focus, focusGeneration bump, async retry).
            // setFocusedPane short-circuits when newFocus === current
            // focused pane, so the no-change case is a true no-op.
            Ghostty.logger.info("Focusing target in active tab: \(newFocus?.uuid.uuidString ?? "nil")")
            setFocusedPane(newFocus, inTab: tabIndex)
        } else if newFocus !== currentFocused {
            // Background tab, and the focused-split pointer actually
            // changed (the dying split was the remembered focus): update
            // the pointer and re-target title observation only. Do NOT
            // touch isLogicallyFocused, first responder, or focusGeneration
            // — inactive tabs must keep isLogicallyFocused = false (the
            // invariant maintained by handleSelectedTabChange), and
            // stealing first responder would disrupt the visible tab.
            // When the user later switches to this tab,
            // handleSelectedTabChange reads the focused pane and performs
            // the full focus transfer.
            Ghostty.logger.info("Updating focused-split pointer in background tab \(tabIndex): \(newFocus?.uuid.uuidString ?? "nil")")
            terminals[tabIndex].focusedPane = newFocus
            setupTitleObservation(at: tabIndex)
        }
    }

    /// Applies the optional confirmations only to an explicit Close Tab/Split
    /// command: the pane one while another pane will remain, the tab one when
    /// this is the tab's last pane. Automatic session-end teardown calls
    /// `closeSplit` directly and never reaches here. `companions` close
    /// with the target under the same confirmation.
    func requestUserCloseSplit(targeting targetPane: SplitPaneView? = nil, companions: [SplitPaneView] = []) {
        let resolved: (tabIndex: Int, pane: SplitPaneView)?
        if let targetPane,
           let tabIndex = terminals.firstIndex(where: {
               $0.splitTree.contains(where: { $0 === targetPane })
           }) {
            resolved = (tabIndex, targetPane)
        } else if terminals.indices.contains(selectedTabIndex),
                  let focusedPane = terminals[selectedTabIndex].focusedPane {
            resolved = (selectedTabIndex, focusedPane)
        } else {
            resolved = nil
        }

        guard let resolved else {
            closeSplit(targeting: targetPane)
            return
        }
        let tab = terminals[resolved.tabIndex]
        let paneCount = tab.splitTree.paneCount
        if PaneCloseConfirmationPolicy.shouldConfirm(
            isEnabled: SettingsStore.shared.value(Settings.Window.confirmBeforeClosingPane),
            paneCount: paneCount
        ) {
            pendingClosePaneID = resolved.pane.uuid
            pendingClosePaneCompanionIDs = companions.map(\.uuid)
            return
        }
        if paneCount == 1, PaneCloseConfirmationPolicy.closeTabNeedsConfirm(
            isEnabled: SettingsStore.shared.value(Settings.Window.confirmBeforeClosingTab),
            closesViaMultiplexer: closesViaMultiplexer(tab)
        ) {
            pendingTabClose = PendingTabClose(tabID: tab.id, lastPaneID: resolved.pane.uuid)
            return
        }
        ([resolved.pane] + companions).forEach(closeSplitAfterPreDisconnect)
    }

    /// Closes the panes captured when the confirmation was requested, rather
    /// than whichever pane happens to be focused when the user responds.
    func confirmPendingPaneClose() {
        guard let paneID = pendingClosePaneID else { return }
        let paneIDs = [paneID] + pendingClosePaneCompanionIDs
        pendingClosePaneID = nil
        pendingClosePaneCompanionIDs = []

        for paneID in paneIDs {
            guard let pane = terminals.lazy.compactMap({ tab in
                tab.splitTree.first(where: { $0.uuid == paneID })
            }).first else { continue }
            closeSplitAfterPreDisconnect(pane)
        }
    }

    /// Closes the current window/scene properly
    /// Pass the windowScene if available (capture before cleanup), otherwise falls back to active scene
    func closeCurrentWindow(windowScene: UIWindowScene? = nil) {
        Ghostty.logger.info("closeCurrentWindow called, passed windowScene: \(windowScene != nil)")

        let sceneToClose: UIWindowScene?

        if let scene = windowScene {
            sceneToClose = scene
            Ghostty.logger.info("Using passed windowScene")
        } else {
            // Fall back to finding the active foreground scene
            let allScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            Ghostty.logger.info("No windowScene passed, found \(allScenes.count) connected scenes")
            sceneToClose = allScenes.first { scene in
                scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
            }
        }

        guard let scene = sceneToClose else {
            Ghostty.logger.warning("Could not find window scene to close")
            return
        }

        Ghostty.logger.info("Requesting destruction of scene: \(scene.session.persistentIdentifier)")
        let options = UIWindowSceneDestructionRequestOptions()
        options.windowDismissalAnimation = .standard
        UIApplication.shared.requestSceneSessionDestruction(
            scene.session,
            options: options
        )
    }
}
