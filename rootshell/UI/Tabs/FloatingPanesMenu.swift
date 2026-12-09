//
//  FloatingPanesMenu.swift
//  rootshell
//
//  A tab's Floating Panes submenu: open, float or dock, and show or hide
//  the window's floating panes. Rex, tmux and local tabs share it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct FloatingPanesMenu: View {
    let tab: TabModel
    let controller: any FloatingPaneController

    var body: some View {
        let layers = controller.floatingLayers(of: tab)
        let pane = tab.focusedPane
        let minimizes = controller.supportsMinimizingFloatingPanes
        Menu {
            if controller.canOpenFloatingPane(in: tab) {
                Button {
                    controller.requestNewFloatingPane(in: tab)
                } label: {
                    Label("New Floating Pane", systemImage: "macwindow.badge.plus")
                }
            }
            if let pane {
                if controller.canFloat(pane: pane) {
                    Button {
                        controller.requestFloat(pane: pane)
                    } label: {
                        Label("Float Pane", systemImage: "rectangle.on.rectangle")
                    }
                } else if controller.floatingLayer(ofPane: pane) != nil {
                    Button {
                        controller.requestFloat(pane: pane)
                    } label: {
                        Label("Dock Pane", systemImage: "rectangle.split.2x1")
                    }
                }
            }
            if minimizes, !layers.isEmpty {
                Divider()
                ForEach(layers) { layer in
                    Button {
                        controller.requestLayerState(layer.id, in: tab, minimized: !layer.isMinimized)
                    } label: {
                        if layer.isMinimized {
                            Label("Show \(layer.title)", systemImage: "macwindow")
                        } else {
                            Label("Minimize \(layer.title)", systemImage: "minus.rectangle")
                        }
                    }
                }
                if layers.filter(\.isMinimized).count > 1 {
                    Button {
                        controller.requestShowAllFloating(in: tab)
                    } label: {
                        Label("Show All Floating Panes", systemImage: "macwindow.on.rectangle")
                    }
                }
                if layers.contains(where: { !$0.isMinimized }) {
                    Button {
                        controller.requestMinimizeAllFloating(in: tab)
                    } label: {
                        Label("Minimize All Floating Panes", systemImage: "rectangle.stack.badge.minus")
                    }
                }
            }
        } label: {
            Label("Floating Panes", systemImage: "macwindow.on.rectangle")
        }
    }
}

/// The Floating Panes submenu of a tab no multiplexer owns. Renders nothing
/// for other tabs, whose own menus offer it.
struct LocalFloatingPanesMenuItems: View {
    let tab: TabModel

    var body: some View {
        if LocalFloatingPanes.manages(tab), !tab.splitTree.isEmpty {
            FloatingPanesMenu(tab: tab, controller: LocalFloatingPanes.shared)
        }
    }
}
