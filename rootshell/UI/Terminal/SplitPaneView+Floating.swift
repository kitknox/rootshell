//
//  SplitPaneView+Floating.swift
//  rootshell
//
//  Floating panes from a pane's own menu and the menu bar: open a new one,
//  float or dock this pane, minimize it, and bring minimized ones back. Any
//  pane whose tab can hold floating panes (Rex, tmux 3.8, a local tab)
//  offers them.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

extension SplitPaneView {

    /// The floating section of a pane's context menu.
    func floatingMenuElements() -> [UIMenuElement] {
        guard let (controller, tab) = paneFloatingContext else { return [] }
        let layers = controller.floatingLayers(of: tab)
        let action = controller.floatAction(for: self, in: tab)
        var items: [UIMenuElement] = []
        if controller.canOpenFloatingPane(in: tab) {
            items.append(UIAction(title: String(localized: "New Floating Pane", comment: "Floating panes: open a shell in a new floating pane"),
                     image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                controller.requestNewFloatingPane(in: tab)
            })
        }
        if action == .dock {
            items.append(UIAction(
                title: String(localized: "Dock Pane", comment: "Floating panes: put a floating pane back into the layout"),
                image: UIImage(systemName: "rectangle.split.2x1")) { [weak self] _ in
                    guard let self else { return }
                    controller.requestFloat(pane: self)
                })
        } else if action == .float {
            items.append(UIAction(
                title: String(localized: "Float Pane", comment: "Floating panes: float a pane over the layout"),
                image: UIImage(systemName: "rectangle.on.rectangle")) { [weak self] _ in
                    guard let self else { return }
                    controller.requestFloat(pane: self)
                })
        }
        if controller.supportsMinimizingFloatingPanes, let ownLayer = controller.floatingLayer(ofPane: self) {
            items.append(UIAction(
                title: String(localized: "Minimize Pane", comment: "Floating panes: minimize a floating pane"),
                image: UIImage(systemName: "minus.rectangle")) { _ in
                    controller.requestLayerState(ownLayer, in: tab, minimized: true)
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
                    UIAction(title: String(localized: "Show All", comment: "Floating panes: bring back every minimized floating pane"),
                             image: UIImage(systemName: "macwindow.on.rectangle")) { _ in
                        controller.requestShowAllFloating(in: tab)
                    },
                ]))
            }
            items.append(UIMenu(
                title: String(localized: "Minimized Panes", comment: "Floating panes: submenu of minimized floating panes"),
                image: UIImage(systemName: "macwindow.on.rectangle"), children: shows))
        }
        if controller.supportsMinimizingFloatingPanes, layers.contains(where: { !$0.isMinimized }) {
            items.append(UIAction(
                title: String(localized: "Minimize All Floating Panes", comment: "Floating panes: minimize every floating pane"),
                image: UIImage(systemName: "rectangle.stack.badge.minus")) { _ in
                    controller.requestMinimizeAllFloating(in: tab)
                })
        }
        return items.isEmpty ? [] : [UIMenu(options: .displayInline, children: items)]
    }

    // MARK: - Menu bar

    @objc func menuNewFloatingPane(_ sender: Any?) {
        guard let (controller, tab) = paneFloatingContext else { return }
        controller.requestNewFloatingPane(in: tab)
    }

    @objc func menuFloatPane(_ sender: Any?) {
        guard let (controller, tab) = paneFloatingContext, controller.floatAction(for: self, in: tab) != nil else { return }
        controller.requestFloat(pane: self)
    }

    @objc func menuToggleFloatingPaneMinimized(_ sender: Any?) {
        guard let (controller, tab) = paneFloatingContext else { return }
        controller.requestToggleMinimized(in: tab, from: self)
    }

    @objc func menuShowFloatingPanes(_ sender: Any?) {
        guard let (controller, tab) = paneFloatingContext else { return }
        controller.requestShowAllFloating(in: tab)
    }

    @objc func menuToggleAllFloatingPanesMinimized(_ sender: Any?) {
        guard let (controller, tab) = paneFloatingContext else { return }
        controller.requestToggleAllMinimized(in: tab)
    }

    /// Whether a floating command applies here; nil for any other action.
    func canPerformFloatingAction(_ action: Selector) -> Bool? {
        let actions: [Selector] = [
            #selector(menuNewFloatingPane(_:)), #selector(menuFloatPane(_:)),
            #selector(menuToggleFloatingPaneMinimized(_:)), #selector(menuShowFloatingPanes(_:)),
            #selector(menuToggleAllFloatingPanesMinimized(_:)),
        ]
        guard actions.contains(action) else { return nil }
        guard let (controller, tab) = paneFloatingContext else { return false }
        switch action {
        case #selector(menuNewFloatingPane(_:)):
            return controller.canOpenFloatingPane(in: tab)
        case #selector(menuFloatPane(_:)):
            return controller.floatAction(for: self, in: tab) != nil
        case #selector(menuToggleFloatingPaneMinimized(_:)), #selector(menuToggleAllFloatingPanesMinimized(_:)):
            return controller.supportsMinimizingFloatingPanes && !controller.floatingLayers(of: tab).isEmpty
        case #selector(menuShowFloatingPanes(_:)):
            return controller.floatingLayers(of: tab).contains(where: \.isMinimized)
        default:
            return true
        }
    }
}
