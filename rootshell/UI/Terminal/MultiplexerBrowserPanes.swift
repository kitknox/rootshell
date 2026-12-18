// Preview, browser and remote screen panes belong to this client. The server's tiled layout occupies
// one subtree, so a new snapshot can replace it without disturbing the
// surrounding local splits, their dividers, or local floating cards.

import UIKit

extension TabModel {
    typealias PaneTree = SplitTree<SplitPaneView>

    var isMultiplexerWindow: Bool {
        isTmuxWindow || isHerdrWindow || isHerdrCoreWindow || isRexWindow
    }

    /// Local splits surround the server viewport. Only a terminal can
    /// request a change to that viewport's zoom.
    var canTogglePaneZoom: Bool {
        !isMultiplexerWindow || (focusedTerminal != nil && !isHerdrCoreWindow)
    }

    var holdsLocalPanes: Bool { splitTree.contains { $0 is any ConnectionPane } }

    /// Server snapshots and focus echoes must leave a surviving local pane in focus.
    var hasFocusedLocalPane: Bool {
        guard let focusedPane, focusedPane is any ClientOwnedPane else { return false }
        return splitTree.contains(focusedPane)
    }

    func localPaneReturnTarget(in tree: PaneTree) -> SplitPaneView? {
        guard isMultiplexerWindow else { return nil }
        if let full = tree.floating.first(where: \.fillsWindow) { return full.node.leftmostLeaf() }
        if let terminal = localPaneReturnTerminal,
           (tree.zoomed ?? tree.root)?.contains(terminal) == true || tree.floatingLayer(containing: terminal) != nil {
            return terminal
        }
        return tree.zoomed?.leftmostLeaf()
    }

    /// Controllers retire their own terminals. Release local connection
    /// sessions too, including those in minimized cards.
    func closeMultiplexerLocalPanes() {
        for pane in splitTree where pane is any ClientOwnedPane {
            if let connection = pane as? any ConnectionPane {
                MainAlertController.withdrawPrompts(for: connection)
            }
            pane.isLogicallyFocused = false
            pane.prepareForClose()
        }
    }

    func multiplexerLayout(root: PaneTree.Node?, zoomed: PaneTree.Node?,
                           floating: [PaneTree.Floating] = [],
                           minimized: [PaneTree.Minimized] = []) -> PaneTree {
        let old = splitTree
        var tree = PaneTree(root: root, zoomed: zoomed, floating: floating, minimized: minimized)
        if let tiled = old.root, tiled.leaves().contains(where: { $0 is any ClientOwnedPane }) {
            if let previous = tiled.serverSubtree {
                if let root, let replaced = try? old.replace(node: previous, with: root) {
                    tree = .init(root: replaced.root, zoomed: zoomed, floating: floating, minimized: minimized)
                } else if let local = tiled.remove(previous) {
                    // The server can float its last terminal.
                    tree = LocalFloatingPanes.adding(local, to: tree, size: 0.7)
                }
            } else {
                // The last terminal may already have moved to another window.
                tree = LocalFloatingPanes.adding(tiled, to: tree, size: 0.7)
            }
        }
        tree.floating += old.floating.filter { LocalFloatingPanes.isLocalLayer($0.id) }
        tree.minimized += old.minimized.filter { $0.layer != nil }
        return tree
    }
}

extension SplitTree where ViewType == SplitPaneView {
    /// A split from a server pane divides the client viewport. A split
    /// from a local pane stays beside it, including inside a card.
    func insertingMultiplexerPane(_ local: SplitPaneView, beside pane: SplitPaneView,
                                  direction: NewDirection) throws -> Self {
        let inserted: Self
        if pane is any ClientOwnedPane {
            inserted = try insert(view: local, at: pane, direction: direction)
        } else if let server = root?.serverSubtree {
            inserted = try replace(node: server, with: server.splitting(with: local, direction: direction))
        } else {
            return LocalFloatingPanes.adding(.leaf(view: local), to: self, size: 0.7)
        }
        // Only the server changes which terminal is zoomed.
        return .init(root: inserted.root, zoomed: zoomed, floating: inserted.floating, minimized: inserted.minimized)
    }
}

extension SplitTree.Node where ViewType == SplitPaneView {
    /// The smallest subtree containing all terminals. Only use this on a
    /// multiplexer window, where local branches are always outside it.
    var serverSubtree: Self? {
        switch self {
        case .leaf(let pane): return pane is any ClientOwnedPane ? nil : self
        case .split(let split):
            let left = split.left.serverSubtree
            let right = split.right.serverSubtree
            return left != nil && right != nil ? self : left ?? right
        }
    }
}
