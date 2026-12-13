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
                Label("\(controller.serverKind.name) Sessions…", systemImage: "rectangle.stack")
            }
            Group {
                Button {
                    controller.requestNewWindow(near: tab)
                } label: {
                    Label("New \(controller.serverKind.name) Tab", systemImage: "plus.rectangle.on.rectangle")
                }
                if let pane = tab.focusedTerminal ?? tab.splitTree.terminalLeaves.first {
                    Button {
                        pane.promptChangeTitle(nil)
                    } label: {
                        Label("Rename Tab…", systemImage: "pencil")
                    }
                }
                if let sessionID = tab.rexSessionId {
                    if controller.sessions.count > 1 {
                        Menu("Move Tab to Session", systemImage: "rectangle.stack") {
                            ForEach(controller.sessions.filter { $0.sessionId != sessionID }, id: \.sessionId) { session in
                                Button(session.label) { controller.moveWindow(tab, to: session.sessionId) }
                            }
                        }
                    }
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
                FloatingPanesMenu(tab: tab, controller: FloatingPanes.controller(forTab: tab) ?? controller)
                RexActionsMenu(tab: tab, controller: controller)
            }
            .disabled(!controller.isActive)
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
                Label("Run \(controller.serverKind.name) Action", systemImage: "bolt")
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
                Label("Disconnect from \(controller.serverKind.name)", systemImage: "xmark.circle")
            }
        }
    }
}

struct RexSessionOrderMenu: View {
    let controller: RexController
    let sessionID: String

    var body: some View {
        if let move = controller.sessionList.move(sessionID, up: true) {
            Button("Move Session Up", systemImage: "arrow.up") { controller.moveSession(move) }
        }
        if let move = controller.sessionList.move(sessionID, up: false) {
            Button("Move Session Down", systemImage: "arrow.down") { controller.moveSession(move) }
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
                RexSessionOrderMenu(controller: controller, sessionID: sessionID)
                Button("Collapse Other Sessions", systemImage: "rectangle.compress.vertical") {
                    controller.setSessionDisclosure(.collapseOthers, sessionID: sessionID)
                }
            }
            .disabled(!controller.isActive)
            Button {
                controller.showStatusTab()
            } label: {
                Label("\(controller.serverKind.name) Sessions…", systemImage: "rectangle.stack")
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
            Label("\(controller.serverKind.name) Sessions…", systemImage: "rectangle.stack")
        }
        Group {
            Button("Join All", systemImage: "rectangle.stack.badge.plus") { controller.joinAllSessions() }
                .disabled(!controller.canJoinAll)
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
            Label("Disconnect from \(controller.serverKind.name)", systemImage: "xmark.circle")
        }
    }
}
