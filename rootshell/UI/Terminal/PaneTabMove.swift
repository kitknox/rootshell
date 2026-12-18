import UIKit

/// A move is scoped to one app window. A card travels as a unit, while a
/// tiled pane travels alone. Resolve again at release or menu selection.
@MainActor
struct PaneTabMove {
    enum Destination: Equatable {
        case tab(UUID)
        case newTab
    }

    enum Route {
        case local(SplitTree<SplitPaneView>.Floating?)
        case rex(RexController, Ghostty.TerminalView.RexPaneBinding?)
        case tmux(TmuxController, Int, TmuxFloatingPane?)
        case herdr(HerdrController, String)
    }

    let tab: TabModel
    let model: TabsModel
    let previews: TabHoverPreviewController
    let perform: (SplitPaneView, Destination) -> Void

    static func available(_ candidate: TabModel) -> Bool {
        let tree = candidate.splitTree
        return !candidate.isHiddenTmuxWindow && !candidate.paneMove.isPending
            && !candidate.herdrIsControlledElsewhere && !candidate.isMultiplexerGateway
            && tree.zoomed == nil && !tree.floating.contains(where: \.fillsWindow)
            && !tree.contains(where: \.isDetachedForFullScreen)
    }

    /// A missing destination must never turn a stale selection into a new tab.
    func route(for pane: SplitPaneView, to destination: Destination) -> Route? {
        guard model.selectedTab === tab else { return nil }
        return eligibleRoute(for: pane, to: destination)
    }

    /// A sidebar row can belong to a background tab. Only select it when
    /// committing the move, which revalidates through route(for:to:).
    func sidebarDestinations(for pane: SplitPaneView) -> (newTab: Bool, tabs: [Choice]) {
        let newTab = eligibleRoute(for: pane, to: .newTab) != nil
        let tabs = Self.choices(in: model) { eligibleRoute(for: pane, to: .tab($0.id)) != nil }
        return (newTab, tabs)
    }

    private func eligibleRoute(for pane: SplitPaneView, to destination: Destination) -> Route? {
        guard model.fullScreenPaneID == nil, Self.available(tab),
              pane.containingTabID == tab.id else { return nil }
        let target: TabModel?
        switch destination {
        case .tab(let id):
            guard let other = model.tab(withID: id), other !== tab, Self.available(other),
                  other.windowId == tab.windowId, other.splitTree.root != nil else { return nil }
            target = other
        case .newTab:
            target = nil
        }
        let tree = tab.splitTree
        let card = tree.floatingLayer(containing: pane)
        // Keep a live layout behind. A minimized group isn't a drag source.
        guard card != nil || (tree.isSplit && tree.root?.contains(pane) == true) else { return nil }

        if let binding = pane.asTerminal?.rexPaneBinding {
            guard tab.isRexWindow, tab.rexGatewayUUID == binding.gatewayUUID, tab.rexSessionId == binding.sessionID,
                  let controller = RexController.controller(forGateway: binding.gatewayUUID), controller.isActive,
                  let from = tab.rexWindowId, let view = controller.views[binding.sessionID] else { return nil }
            guard let target else {
                guard view.movableLayer(for: binding.blockID, in: from) != nil else { return nil }
                return .rex(controller, nil)
            }
            guard target.isRexWindow,
                  tab.multiplexerWindowGroupID == target.multiplexerWindowGroupID,
                  let anchor = target.tiledTerminal?.rexPaneBinding,
                  anchor.gatewayUUID == binding.gatewayUUID, anchor.sessionID == binding.sessionID,
                  let to = target.rexWindowId,
                  view.paneMove(binding.blockID, from: from, beside: anchor.blockID, in: to) != nil
            else { return nil }
            return .rex(controller, anchor)
        }
        if let binding = pane.asTerminal?.tmuxPaneBinding {
            guard tab.isTmuxWindow, tab.tmuxWindowId == binding.windowId,
                  tab.owningGatewayTerminalUUID == binding.parentUUID,
                  let controller = TmuxController.controller(forOwnerSurface: binding.parentSurface),
                  controller.isActive, controller.ownerTerminalUUIDForNotifications == binding.parentUUID,
                  controller.windowTab(windowId: binding.windowId) === tab,
                  controller.paneCount(inWindow: binding.windowId) > 1 else { return nil }
            if let target {
                guard let id = target.tmuxWindowId, id != binding.windowId,
                      controller.windowTab(windowId: id) === target,
                      target.tiledTerminal?.tmuxPaneBinding?.parentUUID == binding.parentUUID else { return nil }
            }
            let floating = controller.windowLayout(windowId: binding.windowId)?.floating.first { $0.paneId == binding.paneId }
            guard (card != nil) == (floating != nil) else { return nil }
            return .tmux(controller, binding.paneId, floating)
        }
        if let binding = pane.asTerminal?.herdrPaneBinding {
            guard tab.isHerdrWindow, tab.herdrTabId == binding.tabId,
                  tab.owningGatewayTerminalUUID == binding.gatewayUUID,
                  let controller = HerdrController.controller(forGateway: binding.gatewayUUID),
                  controller.isActive, !controller.didEnd,
                  controller.canMovePane(binding.paneId, from: tab) else { return nil }
            if let target {
                guard target.isHerdrWindow, target.herdrTabId != nil, target.herdrTabId != tab.herdrTabId,
                      target.owningGatewayTerminalUUID == binding.gatewayUUID else { return nil }
            }
            return .herdr(controller, binding.paneId)
        }

        // Local companion panes on a server stay with the same connection.
        if tab.isMultiplexerWindow {
            guard pane is any ConnectionPane, let target, tab.multiplexerWindowGroupID != nil,
                  target.multiplexerWindowGroupID == tab.multiplexerWindowGroupID else { return nil }
        } else {
            guard LocalFloatingPanes.holds(tab), target.map(LocalFloatingPanes.holds) ?? true else { return nil }
        }
        guard tree.root != nil else { return nil }
        if let card, !LocalFloatingPanes.isLocalLayer(card.id) { return nil }
        return .local(card)
    }

    struct Choice: Identifiable {
        let id: UUID
        let title: String
    }

    /// Number before filtering so the labels agree with the tab shortcuts.
    static func choices(in model: TabsModel, where accepts: (TabModel) -> Bool) -> [Choice] {
        let navigation = model.navigationTabs
        let ids = Set(navigation.map(\.id))
        let tabs = navigation + model.visibleTabs.filter { !ids.contains($0.id) }
        return tabs.enumerated().compactMap { index, candidate in
            guard accepts(candidate) else { return nil }
            let snapshot = candidate.menuTitleSnapshot
            let label = snapshot.isEmpty ? String(localized: "Tab") : snapshot
            return Choice(id: candidate.id, title: "\(index + 1)  ·  \(label)")
        }
    }

    func menu(for pane: SplitPaneView) -> UIMenu? {
        if let controller = RexController.controller(forTab: tab),
           let merge = RexTabMerge(tab: tab, controller: controller) {
            return merge.menu
        }
        var actions: [UIMenuElement] = []
        if route(for: pane, to: .newTab) != nil {
            actions.append(UIAction(title: String(localized: "New Tab"), image: UIImage(systemName: "plus.square")) {
                [weak pane] _ in
                if let pane { perform(pane, .newTab) }
            })
        }
        let choices = Self.choices(in: model) { route(for: pane, to: .tab($0.id)) != nil }.map { choice in
            UIAction(title: choice.title) { [weak pane] _ in
                if let pane { perform(pane, .tab(choice.id)) }
            }
        }
        if !choices.isEmpty { actions.append(UIMenu(options: .displayInline, children: choices)) }
        guard !actions.isEmpty else { return nil }
        return UIMenu(title: String(localized: "Move Pane to Tab"), image: UIImage(systemName: "rectangle.on.rectangle"),
                      children: actions)
    }
}

extension TabModel {
    /// The drop joins a tiled pane even when a card currently has focus.
    var tiledAnchor: SplitPaneView? {
        guard let root = splitTree.root else { return nil }
        return focusedPane.flatMap { root.contains($0) ? $0 : nil } ?? root.rightmostLeaf()
    }

    var tiledTerminal: Ghostty.TerminalView? {
        guard let root = splitTree.root else { return nil }
        if let focusedTerminal, root.contains(focusedTerminal) { return focusedTerminal }
        return root.leaves().compactMap(\.asTerminal).last
    }
}

extension SplitPaneView {
    /// Divide the longer dimension of the receiving pane. A pinned sidebar
    /// or a nested split can make it much narrower than the app window.
    var stackIncomingPane: Bool {
        let slot = enclosingSplitHost?.slotFrame(for: self) ?? bounds
        return slot.height > slot.width
    }

    func moveTabMenuElements() -> [UIMenuElement] {
        guard let host = enclosingSplitHost, host.allowsPaneRearrangement,
              let menu = host.tabMove?.menu(for: self) else { return [] }
        return [menu]
    }
}
