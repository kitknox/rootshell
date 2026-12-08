//
//  TerminalView+RexFloating.swift
//  rootshell
//
//  Floating panes from a Rex pane's own menu and the menu bar: open a new
//  one, float or dock this pane, minimize it, and bring minimized ones back.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

extension Ghostty.TerminalView {

    /// This pane's live controller and tab, when it is a Rex pane.
    private var rexFloatingContext: (RexController, TabModel)? {
        guard rexPaneBinding != nil, let controller = RexController.controller(for: self), controller.isActive,
              let tab = controller.tab(of: self) else { return nil }
        return (controller, tab)
    }

    /// What this pane's tab would call it.
    var rexDisplayTitle: String? {
        RexController.controller(for: self)?.displayTitle(of: self)
    }

    func requestRexShowAllFloating() {
        guard case let (controller, tab)? = rexFloatingContext else { return }
        controller.requestShowAllFloating(in: tab)
    }

    /// The floating section of a Rex pane's context menu.
    func rexFloatingMenuElements() -> [UIMenuElement] {
        guard case let (controller, tab)? = rexFloatingContext else { return [] }
        let layers = controller.floatingLayers(of: tab)
        let ownLayer = controller.floatingLayer(of: self)
        var items: [UIMenuElement] = [
            UIAction(title: String(localized: "New Floating Pane", comment: "Rex: open a shell in a new floating pane"),
                     image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                controller.requestNewFloatingPane(in: tab)
            },
        ]
        if let ownLayer {
            items.append(UIAction(
                title: String(localized: "Dock Pane", comment: "Rex: put a floating pane back into the layout"),
                image: UIImage(systemName: "rectangle.split.2x1")) { [weak self] _ in
                    guard let self else { return }
                    controller.requestFloat(self)
                })
            items.append(UIAction(
                title: String(localized: "Minimize Pane", comment: "Rex: minimize a floating pane"),
                image: UIImage(systemName: "minus.rectangle")) { _ in
                    controller.requestLayerState(ownLayer, in: tab, minimized: true)
                })
        } else if controller.canFloat(self) {
            items.append(UIAction(
                title: String(localized: "Float Pane", comment: "Rex: float a pane over the layout"),
                image: UIImage(systemName: "rectangle.on.rectangle")) { [weak self] _ in
                    guard let self else { return }
                    controller.requestFloat(self)
                })
        }
        let minimized = layers.filter(\.isMinimized)
        if !minimized.isEmpty {
            var shows: [UIMenuElement] = minimized.map { layer in
                UIAction(title: layer.title, image: UIImage(systemName: "macwindow")) { _ in
                    controller.requestLayerState(layer.id, in: tab, minimized: false)
                }
            }
            if minimized.count > 1 {
                shows.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: String(localized: "Show All", comment: "Rex: bring back every minimized floating pane"),
                             image: UIImage(systemName: "macwindow.on.rectangle")) { _ in
                        controller.requestShowAllFloating(in: tab)
                    },
                ]))
            }
            items.append(UIMenu(
                title: String(localized: "Minimized Panes", comment: "Rex: submenu of minimized floating panes"),
                image: UIImage(systemName: "macwindow.on.rectangle"), children: shows))
        }
        if layers.contains(where: { !$0.isMinimized }) {
            items.append(UIAction(
                title: String(localized: "Minimize All Floating Panes", comment: "Rex: minimize every floating pane"),
                image: UIImage(systemName: "rectangle.stack.badge.minus")) { _ in
                    controller.requestMinimizeAllFloating(in: tab)
                })
        }
        return [UIMenu(options: .displayInline, children: items)]
    }

    // MARK: - Menu bar

    @objc func menuRexNewFloatingPane(_ sender: Any?) {
        guard case let (controller, tab)? = rexFloatingContext else { return }
        controller.requestNewFloatingPane(in: tab)
    }

    @objc func menuRexFloatPane(_ sender: Any?) {
        guard case let (controller, _)? = rexFloatingContext else { return }
        controller.requestFloat(self)
    }

    @objc func menuRexToggleFloatingPaneMinimized(_ sender: Any?) {
        guard case let (controller, tab)? = rexFloatingContext else { return }
        controller.requestToggleMinimized(in: tab, from: self)
    }

    @objc func menuRexShowFloatingPanes(_ sender: Any?) {
        guard case let (controller, tab)? = rexFloatingContext else { return }
        controller.requestShowAllFloating(in: tab)
    }

    @objc func menuRexToggleAllFloatingPanesMinimized(_ sender: Any?) {
        guard case let (controller, tab)? = rexFloatingContext else { return }
        controller.requestToggleAllMinimized(in: tab)
    }

    /// Whether a floating command applies here; nil for any other action.
    func canPerformRexFloatingAction(_ action: Selector) -> Bool? {
        let actions: [Selector] = [
            #selector(menuRexNewFloatingPane(_:)), #selector(menuRexFloatPane(_:)),
            #selector(menuRexToggleFloatingPaneMinimized(_:)), #selector(menuRexShowFloatingPanes(_:)),
            #selector(menuRexToggleAllFloatingPanesMinimized(_:)),
        ]
        guard actions.contains(action) else { return nil }
        guard case let (controller, tab)? = rexFloatingContext else { return false }
        switch action {
        case #selector(menuRexFloatPane(_:)):
            return controller.floatingLayer(of: self) != nil || controller.canFloat(self)
        case #selector(menuRexToggleFloatingPaneMinimized(_:)), #selector(menuRexToggleAllFloatingPanesMinimized(_:)):
            return !controller.floatingLayers(of: tab).isEmpty
        case #selector(menuRexShowFloatingPanes(_:)):
            return controller.floatingLayers(of: tab).contains(where: \.isMinimized)
        default:
            return true
        }
    }
}
