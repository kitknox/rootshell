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

#if !os(visionOS)
/// Sample on touch-down, then immediately yield to the system's context
/// menu, tab selection and reorder recognizers.
private struct PaneMenuTouch: UIGestureRecognizerRepresentable {
    let state: PaneMoveState

    final class Probe: UIGestureRecognizer {
        weak var move: PaneMoveState?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            move?.menuRevision &+= 1
            state = .failed
        }
    }

    func makeUIGestureRecognizer(context: Context) -> Probe {
        let probe = Probe()
        probe.move = state
        return probe
    }

    func handleUIGestureRecognizerAction(_ recognizer: Probe, context: Context) {}
}
#endif

extension TabModel {
    /// Refresh the menu from the row's existing hover handler. A second
    /// nested hover region can intercept the preview's enter/exit events.
    func refreshPaneMenuOnHover(_ inside: Bool) {
        if inside && isRexWindow { paneMove.menuRevision &+= 1 }
    }
}

extension View {
    /// Touch has no hover, so refresh on touch-down too.
    /// Live title observation would rebuild it while the user navigates it.
    @ViewBuilder
    func refreshPaneMenuOnTouch(on tab: TabModel) -> some View {
        if tab.isRexWindow {
            self
            #if !os(visionOS)
            .gesture(PaneMenuTouch(state: tab.paneMove))
            #endif
        } else {
            self
        }
    }
}

private extension RexMergePlacement {
    var title: String {
        switch self {
        case .right: String(localized: "Split Right")
        case .down: String(localized: "Split Down")
        case .floating: String(localized: "Float Pane")
        }
    }

    var symbol: String {
        switch self {
        case .right: "rectangle.righthalf.inset.filled"
        case .down: "rectangle.bottomhalf.inset.filled"
        case .floating: "rectangle.on.rectangle"
        }
    }
}

/// A detached pane has no split handle. Offer the same destinations from
/// its tab (even in the background) and from the terminal's context menu.
@MainActor
struct RexTabMerge {
    private let tab: TabModel
    private let controller: RexController
    private let source: Ghostty.TerminalView.RexPaneBinding
    private let choices: [PaneTabMove.Choice]

    init?(tab: TabModel, controller: RexController) {
        guard controller.isActive, let model = controller.tabsModel, model.fullScreenPaneID == nil,
              tab.isRexWindow, tab.splitTree.paneCount == 1, PaneTabMove.available(tab),
              let source = tab.tiledTerminal?.rexPaneBinding,
              let window = tab.rexWindowId, let view = controller.views[source.sessionID],
              view.movableLayer(for: source.blockID, in: window, merging: true) != nil else { return nil }
        _ = tab.paneMove.menuRevision
        let choices = PaneTabMove.choices(in: model) { target in
            guard target !== tab, target.windowId == tab.windowId, target.isRexWindow,
                  target.multiplexerWindowGroupID == tab.multiplexerWindowGroupID,
                  PaneTabMove.available(target), let to = target.rexWindowId,
                  let anchor = target.tiledTerminal?.rexPaneBinding, anchor.gatewayUUID == source.gatewayUUID,
                  anchor.sessionID == source.sessionID else { return false }
            return view.paneMove(source.blockID, from: window, beside: anchor.blockID, in: to,
                                 mergingAs: .right) != nil
        }
        guard !choices.isEmpty else { return nil }
        self.tab = tab
        self.controller = controller
        self.source = source
        self.choices = choices
    }

    private func merge(into id: UUID, as placement: RexMergePlacement) {
        guard let model = controller.tabsModel, model.fullScreenPaneID == nil,
              let target = model.tab(withID: id), PaneTabMove.available(tab), PaneTabMove.available(target),
              let anchor = target.tiledTerminal?.rexPaneBinding else { return }
        controller.requestMerge(source, from: tab, beside: anchor, in: target, as: placement)
    }

    var tabMenu: some View {
        Menu("Merge into Tab", systemImage: "rectangle.split.2x1") {
            ForEach(choices) { choice in
                Menu(choice.title) {
                    ForEach(RexMergePlacement.allCases, id: \.self) { placement in
                        Button(placement.title, systemImage: placement.symbol) {
                            merge(into: choice.id, as: placement)
                        }
                    }
                }
            }
        }
    }

    var menu: UIMenu {
        UIMenu(title: String(localized: "Merge into Tab"), image: UIImage(systemName: "rectangle.split.2x1"),
               children: choices.map { choice in
            UIMenu(title: choice.title, children: RexMergePlacement.allCases.map { placement in
                UIAction(title: placement.title, image: UIImage(systemName: placement.symbol)) { _ in
                    merge(into: choice.id, as: placement)
                }
            })
        })
    }
}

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
                if let merge = RexTabMerge(tab: tab, controller: controller) {
                    merge.tabMenu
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
        HostAddressCopyActions(hostname: controller.connectionInfo().copyableHostname)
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
