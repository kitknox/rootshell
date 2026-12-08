//
//  RexTabMenu.swift
//  rootshell
//
//  Context menu items for the tabs of a Rex connection: its sessions, a
//  new tab, renaming, bringing back what was closed, and the ways to leave.
//  Leaving never ends anything on the server; closing a session does.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// Rex section of a tab context menu. Renders nothing for other tabs.
struct RexTabMenuItems: View {
    let tab: TabModel

    var body: some View {
        if tab.isRexWindow, let controller = RexController.controller(forTab: tab) {
            Button {
                controller.showStatusTab()
            } label: {
                Label("Rex Sessions…", systemImage: "rectangle.stack")
            }
            Group {
                Button {
                    controller.requestNewWindow(near: tab)
                } label: {
                    Label("New Rex Tab", systemImage: "plus.rectangle.on.rectangle")
                }
                if let pane = tab.focusedTerminal ?? tab.splitTree.terminalLeaves.first {
                    Button {
                        pane.promptChangeTitle(nil)
                    } label: {
                        Label("Rename Tab…", systemImage: "pencil")
                    }
                }
                if let sessionID = tab.rexSessionId {
                    Button {
                        // The status screen asks for the name.
                        controller.showStatusTab()
                        controller.renameRequest = sessionID
                    } label: {
                        Label("Rename Session…", systemImage: "pencil.line")
                    }
                }
                Button {
                    controller.reopenClosed()
                } label: {
                    Label("Reopen Closed", systemImage: "arrow.uturn.backward")
                }
                RexFloatingMenu(tab: tab, controller: controller)
                RexActionsMenu(tab: tab, controller: controller)
            }
            .disabled(!controller.isActive)
        }
    }
}

/// New, float, dock, and the window's floating panes to show or hide.
struct RexFloatingMenu: View {
    let tab: TabModel
    let controller: RexController

    var body: some View {
        let layers = controller.floatingLayers(of: tab)
        let pane = tab.focusedTerminal
        Menu {
            Button {
                controller.requestNewFloatingPane(in: tab)
            } label: {
                Label("New Floating Pane", systemImage: "macwindow.badge.plus")
            }
            if let pane {
                if controller.canFloat(pane) {
                    Button {
                        controller.requestFloat(pane)
                    } label: {
                        Label("Float Pane", systemImage: "rectangle.on.rectangle")
                    }
                } else if controller.floatingLayer(of: pane) != nil {
                    Button {
                        controller.requestFloat(pane)
                    } label: {
                        Label("Dock Pane", systemImage: "rectangle.split.2x1")
                    }
                }
            }
            if !layers.isEmpty {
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

/// The actions the server's configuration file defines.
struct RexActionsMenu: View {
    let tab: TabModel
    let controller: RexController

    var body: some View {
        if !controller.serverActions.isEmpty {
            Menu {
                ForEach(controller.serverActions, id: \.name) { action in
                    Button(action.title ?? action.name) {
                        controller.runServerAction(action.name, from: tab)
                    }
                }
            } label: {
                Label("Run Rex Action", systemImage: "bolt")
            }
        }
    }
}

/// The ways out, placed by each host next to Close: leave a session
/// running, end it, or leave the server.
struct RexDetachMenuItems: View {
    let tab: TabModel

    var body: some View {
        if let controller = RexController.controller(forTab: tab) {
            if tab.isRexWindow, controller.isActive {
                Button(role: .destructive) {
                    controller.detachSession(of: tab)
                } label: {
                    Label("Detach Session", systemImage: "eject")
                }
                if let sessionID = tab.rexSessionId {
                    Button(role: .destructive) {
                        // The status screen asks before every program ends.
                        controller.showStatusTab()
                        controller.closeRequest = sessionID
                    } label: {
                        Label("Close Session…", systemImage: "xmark.rectangle")
                    }
                }
            }
            Button(role: .destructive) {
                controller.disconnect()
            } label: {
                Label("Disconnect from Rex", systemImage: "xmark.circle")
            }
        }
    }
}

/// Menu of a Rex session's header row in the sidebar. `tab` is any tab of
/// the session.
struct RexSessionMenuItems: View {
    let tab: TabModel

    var body: some View {
        if let controller = RexController.controller(forTab: tab), let sessionID = tab.rexSessionId {
            Group {
                Button {
                    controller.requestNewWindow(inSession: sessionID)
                } label: {
                    Label("New Tab in Session", systemImage: "plus.rectangle.on.rectangle")
                }
                Button {
                    controller.showStatusTab()
                    controller.renameRequest = sessionID
                } label: {
                    Label("Rename Session…", systemImage: "pencil.line")
                }
            }
            .disabled(!controller.isActive)
            Button {
                controller.showStatusTab()
            } label: {
                Label("Rex Sessions…", systemImage: "rectangle.stack")
            }
            Divider()
            Group {
                Button(role: .destructive) {
                    controller.detachSession(of: tab)
                } label: {
                    Label("Detach Session", systemImage: "eject")
                }
                Button(role: .destructive) {
                    controller.showStatusTab()
                    controller.closeRequest = sessionID
                } label: {
                    Label("Close Session…", systemImage: "xmark.rectangle")
                }
            }
            .disabled(!controller.isActive)
        }
    }
}

/// Menu of a Rex server's header row in the sidebar.
struct RexServerMenuItems: View {
    let controller: RexController

    var body: some View {
        Button {
            controller.showStatusTab()
        } label: {
            Label("Rex Sessions…", systemImage: "rectangle.stack")
        }
        Group {
            Button {
                controller.createSession(label: nil)
            } label: {
                Label("New Session", systemImage: "plus.rectangle.on.rectangle")
            }
            Button {
                controller.reopenClosed()
            } label: {
                Label("Reopen Closed", systemImage: "arrow.uturn.backward")
            }
        }
        .disabled(!controller.isActive)
        Divider()
        Button(role: .destructive) {
            controller.disconnect()
        } label: {
            Label("Disconnect from Rex", systemImage: "xmark.circle")
        }
    }
}
