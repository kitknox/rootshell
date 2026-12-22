import SwiftUI

extension MainView {
    func paneTabMove(for tab: TabModel) -> PaneTabMove {
        PaneTabMove(tab: tab, model: tabsModel, previews: tabHoverPreview) { pane, destination in
            movePane(pane, from: tab, to: destination)
        }
    }

    private func movePane(_ pane: SplitPaneView, from tab: TabModel, to destination: PaneTabMove.Destination) {
        guard !isAnySheetPresented, appTabSwipeState == nil, !tabExpose.isActive,
              let route = paneTabMove(for: tab).route(for: pane, to: destination) else { return }
        let target: TabModel?
        switch destination {
        case .newTab: target = nil
        case .tab(let id): target = tabsModel.tab(withID: id)
        }

        switch route {
        case .local(let card):
            moveLocalPane(pane, card: card, from: tab, to: target)
        case .rex(let controller, let anchor):
            guard let source = pane.asTerminal?.rexPaneBinding else { return }
            moveServerPane(pane, from: tab) {
                try await controller.movePane(source, from: tab, beside: anchor, in: target)
            }
        case .tmux(let controller, let id, let floating):
            guard let target else {
                guard let source = tab.tmuxWindowId else { return }
                let split = TmuxPaneBreak(paneID: id, sourceWindowID: source, appWindowID: tab.windowId)
                moveServerPane(pane, from: tab) {
                    try await controller.breakPane(pane, request: split)
                }
                return
            }
            guard let window = target.tmuxWindowId, let terminal = target.tiledTerminal,
                  let anchor = terminal.tmuxPaneBinding?.paneId else { return }
            let axis = terminal.stackIncomingPane ? "-v" : "-h"
            moveServerPane(pane, from: tab) {
                _ = try await controller.sendCommandWithReply("move-pane -d \(axis) -s %\(id) -t %\(anchor)")
                if let floating {
                    do { _ = try await controller.sendCommandWithReply(floating.refloatCommand) }
                    catch { throw PaneRefloatError(reason: error.localizedDescription) }
                }
                return try await controller.waitForPlacement(of: pane, inWindow: window, floating: floating != nil)
            }
        case .herdr(let controller, let id):
            guard let request = tab.paneMove.begin() else { return }
            Task { @MainActor in
                do {
                    try await controller.performManagement {
                        guard controller.canMovePane(id, from: tab) else {
                            throw HerdrChannelError.remote(code: "last_pane", message: String(localized: "Keep one terminal in this tab."))
                        }
                        try await controller.movePane(id, destination: .init(
                            type: target == nil ? "new_tab" : "tab", tab_id: target?.herdrTabId,
                            workspace_id: target == nil ? tab.herdrWorkspaceId : nil,
                            split: target.map { $0.tiledTerminal?.stackIncomingPane == true ? "down" : "right" }))
                    }
                    tab.paneMove.finish(request)
                } catch is CancellationError {
                    tab.paneMove.finish(request)
                } catch {
                    tab.paneMove.finish(request, error: controller.managementFailureDescription(error))
                }
            }
        }
    }

    /// Build both layouts first. Never publish the same live pane in two tabs
    /// or run a close/disconnect path to remove it from the old one.
    private func moveLocalPane(_ pane: SplitPaneView, card: TabModel.PaneTree.Floating?,
                               from tab: TabModel, to target: TabModel?) {
        let node = card?.node ?? .leaf(view: pane)
        let remaining = tab.splitTree.remove(node)
        guard let root = remaining.root else { return }
        let next = target ?? TabModel(windowId: tab.windowId)
        var layout = next.splitTree
        if target == nil {
            layout = .init(root: node, zoomed: nil, floating: [])
        } else if let card {
            layout.floating.append(card)
        } else {
            guard let anchor = next.tiledAnchor else { return }
            let direction: TabModel.PaneTree.NewDirection = anchor.stackIncomingPane ? .down : .right
            do {
                layout = try next.isMultiplexerWindow
                    ? layout.insertingMultiplexerPane(pane, beside: anchor, direction: direction)
                    : layout.insert(view: pane, at: anchor, direction: direction)
            } catch { return }
        }

        tab.splitTree = remaining
        if let old = tab.focusedPane, node.contains(old) {
            tab.focusedPane = tab.localPaneReturnTarget(in: remaining)
                ?? remaining.floating.last?.node.leftmostLeaf() ?? root.leftmostLeaf()
        } else {
            // The badge covers every terminal, even an unfocused one.
            tab.recomputeRoamProtocol()
        }
        for leaf in node.leaves() { leaf.containingTabID = next.id }
        next.splitTree = layout
        next.focusedPane = pane
        if target == nil { tabsModel.insertTab(next, at: selectedTabIndex + 1, selectIt: false) }
        tabsModel.pendingScrollToTabID = next.id
        selectTab(id: next.id)
    }

    /// The server publishes the new tree. A late reply must not steal a
    /// selection made while it was in flight.
    private func moveServerPane(_ pane: SplitPaneView, from tab: TabModel,
                                perform: @escaping @MainActor () async throws -> TabModel) {
        guard let request = tab.paneMove.begin() else { return }
        let selection = tabsModel.selectionRevision
        let focus = tabsModel.userPaneFocusRevision
        Task { @MainActor in
            let target: TabModel
            do {
                target = try await perform()
                tab.paneMove.finish(request)
            } catch {
                tab.paneMove.finish(request)
                let message = error is PaneRefloatError
                    ? error.localizedDescription
                    : String(localized: "Couldn’t move pane: \(error.localizedDescription)")
                (tabsModel.selectedTab ?? tab).paneMove.showError(message)
                return
            }
            guard tabsModel.selectionRevision == selection, tabsModel.userPaneFocusRevision == focus,
                  tabsModel.tab(withID: target.id) === target,
                  !target.isHiddenTmuxWindow, !isAnySheetPresented, isWindowFocused else { return }
            guard pane.containingTabID == target.id, target.splitTree.contains(pane) else { return }
            target.focusedPane = pane
            // A Rex server keeps its focus where it was unless the pane had it.
            if let terminal = pane.asTerminal, terminal.isRexPane {
                RexController.controller(for: terminal)?.requestFocus(of: terminal)
            }
            tabsModel.pendingScrollToTabID = target.id
            selectTab(id: target.id)
        }
    }
}
