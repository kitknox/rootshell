//
//  LocalFloatingPanes.swift
//  rootshell
//
//  Floating panes of a tab no multiplexer owns: the app itself is the
//  server. Each request edits the tab's split tree at once; a minimized
//  group keeps its panes running in the tree, out of sight, and the tree's
//  floating groups are saved with the tab and restored with it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

extension Notification.Name {
    /// Asks the window holding a tab (`LocalFloatingPanes.tabIDKey`) to open
    /// a shell in a new floating pane over it.
    static let newLocalFloatingPane = Notification.Name("com.rootshell.newLocalFloatingPane")
}

final class LocalFloatingPanes: FloatingPaneController {
    static let shared = LocalFloatingPanes()
    static let tabIDKey = "tabID"

    typealias Tree = SplitTree<SplitPaneView>

    private init() {}

    /// Whether `tab` holds its own panes: no multiplexer or gateway owns
    /// its layout.
    static func holds(_ tab: TabModel) -> Bool {
        guard !tab.isTmuxWindow, !tab.isTmuxGateway, !tab.isHerdrWindow, !tab.isHerdrGateway,
              !tab.isHerdrCoreWindow, !tab.isHerdrCoreGateway, !tab.isRexWindow, !tab.isRexGateway else { return false }
        return !tab.splitTree.terminalLeaves.contains {
            $0.isTmuxPane || $0.isHerdrPane || $0.isHerdrCorePane || $0.isRexPane
        }
    }

    /// Whether the app runs `tab`'s floating panes: a tab it holds, or one
    /// that kept groups of its own from before a gateway started in it.
    static func manages(_ tab: TabModel) -> Bool {
        holds(tab) || !tab.splitTree.hiddenLayers.isEmpty || tab.splitTree.floating.contains { isLocalLayer($0.id) }
    }

    /// The tab `pane` is in, when the app runs its floating panes.
    static func tab(of pane: SplitPaneView) -> TabModel? {
        guard let tabID = pane.containingTabID,
              let tab = TmuxWindowRegistry.allTabsModels().lazy.compactMap({ $0.tab(withID: tabID) }).first,
              manages(tab) else { return nil }
        return tab
    }

    static func isLocalLayer(_ id: String) -> Bool { id.hasPrefix(layerPrefix) }

    private static let layerPrefix = "local-"

    /// A local tab keeps a layout while it has panes: with its last tiled
    /// pane gone, the front floating group, else the last minimized one,
    /// takes its place.
    static func settled(_ tree: Tree) -> Tree {
        guard tree.root == nil else { return tree }
        var tree = tree
        let layer: Tree.Floating
        if let index = tree.floating.lastIndex(where: { isLocalLayer($0.id) }) {
            layer = tree.floating.remove(at: index)
        } else if let index = tree.minimized.lastIndex(where: { $0.layer != nil }),
                  let hidden = tree.minimized.remove(at: index).layer {
            layer = hidden
        } else {
            return tree
        }
        return Tree(root: layer.node, zoomed: nil, floating: tree.floating, minimized: tree.minimized)
    }

    var isActive: Bool { true }
    var supportsMinimizingFloatingPanes: Bool { true }

    // MARK: - Reading

    /// Minimized groups first, oldest at the back, then those on screen.
    func floatingLayers(of tab: TabModel) -> [FloatingLayerSummary] {
        let tree = tab.splitTree
        let hidden = tree.minimized.compactMap { entry in
            entry.layer.map { FloatingLayerSummary(id: entry.id, title: title(of: $0), isMinimized: true) }
        }
        let shown = tree.floating.filter { Self.isLocalLayer($0.id) }.map {
            FloatingLayerSummary(id: $0.id, title: title(of: $0), isMinimized: false)
        }
        return hidden + shown
    }

    func floatingLayer(of view: Ghostty.TerminalView) -> String? { floatingLayer(ofPane: view) }
    func canFloat(_ view: Ghostty.TerminalView) -> Bool { canFloat(pane: view) }
    func displayTitle(of view: Ghostty.TerminalView) -> String? { displayTitle(ofPane: view) }
    func requestFloat(_ view: Ghostty.TerminalView) { requestFloat(pane: view) }

    func floatingLayer(ofPane view: SplitPaneView) -> String? {
        guard let tree = Self.tab(of: view)?.splitTree else { return nil }
        return tree.floatingLayer(containing: view)?.id
    }

    /// The layout keeps another pane, so it never empties.
    func canFloat(pane view: SplitPaneView) -> Bool {
        guard let tab = Self.tab(of: view), Self.holds(tab), let root = tab.splitTree.root,
              root.contains(view) else { return false }
        return root.leaves().count > 1
    }

    func displayTitle(ofPane view: SplitPaneView) -> String? {
        FloatingPanes.title(of: view)
    }

    private func title(of layer: Tree.Floating) -> String {
        layer.node.leaves().lazy.compactMap { FloatingPanes.title(of: $0) }.first
            ?? (layer.title.isEmpty ? FloatingPanes.untitled : layer.title)
    }

    // MARK: - Requests

    /// The terminal a new floating pane connects as: the focused one, else
    /// the first on screen. A tab of remote screens alone has none.
    static func sourceTerminal(in tab: TabModel) -> Ghostty.TerminalView? {
        tab.focusedTerminal ?? tab.splitTree.shownTerminalLeaves.first
    }

    func canOpenFloatingPane(in tab: TabModel) -> Bool {
        Self.sourceTerminal(in: tab) != nil || tab.focusedPane is BrowserPaneView
    }

    /// The window holding `tab` builds the shell, as it does a split's.
    func requestNewFloatingPane(in tab: TabModel) {
        NotificationCenter.default.post(name: .newLocalFloatingPane, object: nil,
                                        userInfo: [Self.tabIDKey: tab.id])
    }

    func addLayer(holding pane: SplitPaneView, to tab: TabModel) {
        tab.splitTree = Self.adding(pane, to: tab.splitTree, size: 0.6)
    }

    /// `tree` with `pane` in a new group of its own, in front.
    private static func adding(_ pane: SplitPaneView, to tree: Tree, size: CGFloat) -> Tree {
        var tree = tree
        tree.floating.append(Tree.Floating(
            // Sorts by creation, which keyboard traversal follows.
            id: "\(layerPrefix)\(UInt64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))",
            frame: FloatingPanes.cascadedFrame(after: tree.floating.count + tree.hiddenLayers.count, size: size),
            node: .leaf(view: pane)))
        return tree
    }

    /// Floats a pane of the layout, or docks a floating one beside the
    /// layout's last pane. The pane keeps the keyboard either way.
    func requestFloat(pane view: SplitPaneView) {
        guard let tab = Self.tab(of: view) else { return }
        if tab.splitTree.floatingLayer(containing: view) != nil {
            requestDock(view)
        } else if canFloat(pane: view) {
            tab.splitTree = Self.adding(view, to: tab.splitTree.remove(.leaf(view: view)), size: 0.7)
        }
    }

    /// Any pane, a remote screen too, docks beside the layout's last pane.
    func requestDock(_ pane: SplitPaneView) {
        guard let tab = Self.tab(of: pane), tab.splitTree.floatingLayer(containing: pane) != nil else { return }
        // `settled` keeps a local tab's layout from emptying.
        let rest = tab.splitTree.remove(.leaf(view: pane))
        guard let anchor = (rest.zoomed ?? rest.root)?.rightmostLeaf(),
              let docked = try? rest.insert(view: pane, at: anchor, direction: .right) else { return }
        tab.splitTree = docked
    }

    func requestRaiseLayer(_ layerID: String, in tab: TabModel) {
        var tree = tab.splitTree
        guard let index = tree.floating.firstIndex(where: { $0.id == layerID }),
              index != tree.floating.count - 1 else { return }
        tree.floating.append(tree.floating.remove(at: index))
        tab.splitTree = tree
    }

    /// A pane about to take focus comes to the front, shown again first if
    /// its group is minimized. Panes of a server's groups are left alone.
    func bringForward(_ pane: SplitPaneView, in tab: TabModel) {
        var tree = tab.splitTree
        if let index = tree.minimized.firstIndex(where: { $0.layer?.node.contains(pane) == true }),
           let layer = tree.minimized.remove(at: index).layer {
            tree.floating.append(layer)
            tab.splitTree = tree
            Self.setOcclusion(of: [layer], minimized: false, in: tab)
        } else if let layer = tree.floatingLayer(containing: pane), Self.isLocalLayer(layer.id) {
            requestRaiseLayer(layer.id, in: tab)
        }
    }

    /// Closes the group's panes as Close Pane would, under one confirmation.
    func requestCloseLayer(_ layerID: String, in tab: TabModel) {
        let tree = tab.splitTree
        guard let layer = (tree.floating + tree.hiddenLayers).first(where: { $0.id == layerID }) else { return }
        let panes = layer.node.leaves()
        NotificationCenter.default.post(name: .closeSplit, object: panes[0], userInfo: [
            GhosttyCommandRouting.userInitiatedCloseSplitKey: true,
            GhosttyCommandRouting.closeSplitCompanionsKey: Array(panes.dropFirst()),
        ])
    }

    // MARK: - Geometry

    func cardFrame(for layer: Tree.Floating, in tab: TabModel, bounds: CGRect) -> CGRect {
        SplitTreeHostingView.floatingFrame(layer.frame, in: bounds)
    }

    /// Kept as fractions of the tab, so the card follows the window's size.
    func requestMoveLayer(_ layerID: String, in tab: TabModel, from start: CGRect, to cardFrame: CGRect,
                          bounds: CGRect, completion: @escaping (Bool) -> Void) {
        var tree = tab.splitTree
        guard bounds.width > 0, bounds.height > 0,
              let index = tree.floating.firstIndex(where: { $0.id == layerID }) else {
            completion(false)
            return
        }
        tree.floating[index].frame = CGRect(
            x: (cardFrame.minX - bounds.minX) / bounds.width, y: (cardFrame.minY - bounds.minY) / bounds.height,
            width: cardFrame.width / bounds.width, height: cardFrame.height / bounds.height)
        tab.splitTree = tree
        completion(true)
    }

    // MARK: - Minimizing

    /// Shown again in order, so the last one ends up in front with the
    /// keyboard. A minimized group that had the keyboard hands it to the
    /// front group still shown, else to the layout.
    func requestLayerStates(_ layerIDs: [String], in tab: TabModel, minimized: Bool) {
        var tree = tab.splitTree
        var moved: [Tree.Floating] = []
        for id in layerIDs {
            if minimized, let index = tree.floating.firstIndex(where: { $0.id == id && Self.isLocalLayer(id) }) {
                let layer = tree.floating.remove(at: index)
                let mark = layer.node.leaves().first.flatMap { FloatingPanes.mark(of: $0) }
                tree.minimized.append(Tree.Minimized(id: id, title: title(of: layer), mark: mark, layer: layer))
                moved.append(layer)
            } else if !minimized, let index = tree.minimized.firstIndex(where: { $0.id == id }),
                      let layer = tree.minimized[index].layer {
                tree.minimized.remove(at: index)
                tree.floating.append(layer)
                moved.append(layer)
            }
        }
        guard !moved.isEmpty else { return }
        tab.splitTree = tree
        Self.setOcclusion(of: moved, minimized: minimized, in: tab)

        let focused = tab.focusedPane
        if minimized {
            guard let focused, moved.contains(where: { $0.node.contains(focused) }) else { return }
            let next = tree.floating.last?.node.leftmostLeaf() ?? (tree.zoomed ?? tree.root)?.leftmostLeaf()
            focus(next, in: tab)
        } else if let last = moved.last {
            focus(focused.flatMap { last.node.contains($0) ? $0 : nil } ?? last.node.leftmostLeaf(), in: tab)
        }
    }

    // MARK: - Helpers

    /// Minimized panes stop drawing and slow their sessions, as a background
    /// tab's do; panes shown again wake.
    private static func setOcclusion(of layers: [Tree.Floating], minimized: Bool, in tab: TabModel) {
        let panes = layers.flatMap { $0.node.leaves() }
        if minimized {
            panes.forEach { $0.setOcclusion(false) }
        } else {
            wake(panes, in: tab)
        }
    }

    /// Panes coming into sight draw at once while their tab is selected or
    /// on screen: a tab mid-switch is selected before it is displayed, and
    /// nothing wakes an occluded pane later.
    static func wake(_ panes: [SplitPaneView], in tab: TabModel) {
        guard tab.isSelectedInWindow || tab.isDisplayedInWindow else { return }
        panes.forEach { $0.setOcclusion(true) }
    }

    /// The window showing `tab` moves the keyboard; a tab in the background
    /// only remembers the pane.
    private func focus(_ pane: SplitPaneView?, in tab: TabModel) {
        guard let pane else { return }
        if tab.isSelectedInWindow {
            NotificationCenter.default.post(name: .focusSplit, object: pane)
        } else {
            tab.focusedPane = pane
        }
    }
}
