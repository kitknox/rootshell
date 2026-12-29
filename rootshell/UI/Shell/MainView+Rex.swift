//
//  MainView+Rex.swift
//  rootshell
//
//  Opening a connection to a Rex server from MainView.
//

import SwiftUI

extension MainView {

    /// Connects to a Rex server: a status tab for the connection, then one
    /// tab group for each session it attaches.
    /// `saved` is the connection as a relaunch found it: its tab goes after
    /// the restored tabs and takes the selection only if it had it.
    func connectRex(endpoint: RexEndpoint, restoring saved: SerializableRexConnection? = nil) {
        guard let app = ghosttyApp.app else { return }
        // One connection per server: a second one would compete with the
        // first for every block, and a paired device has one identity.
        if let existing = RexController.reusableController(for: endpoint, hostLabel: saved?.hostLabel) {
            if let saved {
                existing.adoptRestoreSelection(in: tabsModel, from: nil, window: saved.selectedWindowID,
                                               status: saved.selectedGateway == true)
            }
            existing.openRequestedSessions(restoring: saved)
            return
        }
        let pane = RexHostPaneView(endpoint: endpoint)
        pane.setWindowActive(isWindowFocused)
        if let saved {
            let restored = TerminalTab(paneView: pane, title: endpoint.displayName, windowId: windowId)
            pane.containingTabID = restored.id
            terminals.append(restored)
            setupTitleObservation(at: terminals.count - 1)
            if tabsModel.selectedTabID == nil, saved.selectedWindowID != nil || saved.selectedGateway == true {
                if let window = saved.selectedWindowID {
                    tabsModel.pendingProjection = .rex(pane.uuid, windowID: window)
                }
                tabsModel.selectedTabID = restored.id
            }
        } else {
            pane.isLogicallyFocused = true
            insertPaneAsTab(pane, title: endpoint.displayName)
        }
        guard let tab = terminals.first(where: { $0.id == pane.containingTabID }) else { return }
        tab.isRexGateway = true
        let controller = RexController.start(
            gatewayUUID: pane.uuid,
            endpoint: endpoint,
            tabsModel: tabsModel,
            app: app,
            ghosttyApp: ghosttyApp,
            hostWindowId: windowId,
            restoring: saved
        )
        controller.gatewayTabID = tab.id
        // Once the controller is registered, so the group's title names the
        // server; the selected tab's active group moves with it.
        tab.rexGatewayUUID = pane.uuid
        tabsModel.markGroupingInputsChanged(for: tab.id)
        pane.bind(controller)
        // Only a relaunch puts the status tab back where it was.
        let key = RemoteTabKey(server: "gateway:" + endpoint.storeKey, window: "gateway")
        if saved != nil, tabsModel.layout.contains(key) {
            TabPlacement.identify(tab, as: key, for: controller)
        } else {
            TabPlacement.forget([key])
            tab.placementKey = key
            tabsModel.layout.identify(tab.id, as: key)
        }
        installGatewayClose(for: tab)
        pane.onDisconnect = { [weak controller] in controller?.disconnect() }
    }

    /// Again when the status tab moves here from another window.
    func installGatewayClose(for tab: TabModel) {
        guard tab.isRexGateway, !tab.isRexStatusCopy, let controller = RexController.controller(forTab: tab) else { return }
        let tabID = tab.id
        controller.closeGatewayTab = {
            guard let index = terminals.firstIndex(where: { $0.id == tabID }) else { return }
            closeTab(at: index)
        }
    }
}
