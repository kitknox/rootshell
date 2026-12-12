// Browser panes belong to this client. The server's tiled layout occupies
// one subtree, so a new snapshot can replace it without disturbing the
// surrounding browser splits, their dividers, or local floating cards.

import UIKit

extension TabModel {
    typealias PaneTree = SplitTree<SplitPaneView>

    var isMultiplexerWindow: Bool {
        isTmuxWindow || isHerdrWindow || isHerdrCoreWindow || isRexWindow
    }

    /// Browser splits surround the server viewport. Only a terminal can
    /// request a change to that viewport's zoom.
    var canTogglePaneZoom: Bool {
        !isMultiplexerWindow || (focusedTerminal != nil && !isHerdrCoreWindow)
    }

    var focusedBrowser: BrowserPaneView? { focusedPane as? BrowserPaneView }

    func browserReturnTarget(in tree: PaneTree) -> SplitPaneView? {
        guard isMultiplexerWindow else { return nil }
        if let full = tree.floating.first(where: \.fillsWindow) { return full.node.leftmostLeaf() }
        if let terminal = browserReturnTerminal,
           (tree.zoomed ?? tree.root)?.contains(terminal) == true || tree.floatingLayer(containing: terminal) != nil {
            return terminal
        }
        return tree.zoomed?.leftmostLeaf()
    }

    /// Controllers retire their own terminals. Release the local WebKit
    /// sessions too, including those in minimized cards.
    func closeMultiplexerBrowsers() {
        for case let browser as BrowserPaneView in splitTree {
            browser.isLogicallyFocused = false
            browser.prepareForClose()
        }
    }

    func multiplexerLayout(root: PaneTree.Node?, zoomed: PaneTree.Node?,
                           floating: [PaneTree.Floating] = [],
                           minimized: [PaneTree.Minimized] = []) -> PaneTree {
        let old = splitTree
        var tree = PaneTree(root: root, zoomed: zoomed, floating: floating, minimized: minimized)
        if let tiled = old.root, tiled.leaves().contains(where: { $0 is BrowserPaneView }) {
            if let previous = tiled.serverSubtree {
                if let root, let replaced = try? old.replace(node: previous, with: root) {
                    tree = .init(root: replaced.root, zoomed: zoomed, floating: floating, minimized: minimized)
                } else if let browsers = tiled.remove(previous) {
                    // The server can float its last terminal.
                    tree = LocalFloatingPanes.adding(browsers, to: tree, size: 0.7)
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
    /// from a browser stays beside that browser, including inside a card.
    func insertingMultiplexerBrowser(_ browser: BrowserPaneView, beside pane: SplitPaneView,
                                     direction: NewDirection) throws -> Self {
        let inserted: Self
        if pane is BrowserPaneView {
            inserted = try insert(view: browser, at: pane, direction: direction)
        } else if let server = root?.serverSubtree {
            inserted = try replace(node: server, with: server.splitting(with: browser, direction: direction))
        } else {
            return LocalFloatingPanes.adding(.leaf(view: browser), to: self, size: 0.7)
        }
        // Only the server changes which terminal is zoomed.
        return .init(root: inserted.root, zoomed: zoomed, floating: inserted.floating, minimized: inserted.minimized)
    }
}

extension SplitTree.Node where ViewType == SplitPaneView {
    /// The smallest subtree containing all terminals. Only use this on a
    /// multiplexer window, where browser branches are always outside it.
    var serverSubtree: Self? {
        switch self {
        case .leaf(let pane): return pane is BrowserPaneView ? nil : self
        case .split(let split):
            let left = split.left.serverSubtree
            let right = split.right.serverSubtree
            return left != nil && right != nil ? self : left ?? right
        }
    }
}
