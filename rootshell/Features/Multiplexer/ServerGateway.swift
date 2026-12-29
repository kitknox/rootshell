// Copyright (c) 2026 Kit Knox / Rootshell LLC

import SwiftUI

/// The server shown in the sidebar, tab menus and gateway screen. Keep the
/// shell and dedicated status-pane paths on the same presentation contract.
@MainActor
protocol ServerGateway: AnyObject {
    var serverName: String { get }
    var serverVersion: String? { get }
    var connectedSince: Date? { get }
    var confirmsDisconnect: Bool { get set }
    func retryNow()
    var productName: String { get }
    var kindLabel: String { get }
    var gatewaySymbol: String { get }
    var dashboardTitle: LocalizedStringKey { get }
    func revealGatewayTab()
    func disconnect()
    var gatewayUUID: UUID { get }
    var gatewayTabID: UUID? { get }
    var hostWindowId: String { get }
    var tabsModel: TabsModel? { get }
    var didEnd: Bool { get }
    var isActive: Bool { get }
    var isPresentingGatewayDialog: Bool { get }
    var gatewaySelection: String? { get set }
    var gatewayNavigatedByKey: Bool { get set }
    /// The status page that shows the prompts: the one they came from.
    var promptPageID: UUID? { get }
    var gatewayRowIDs: [String] { get }
    func performGatewayAction(_ key: String) -> Bool
}

extension ServerGateway {
    /// Brings a status tab forward: the server's sessions, and Disconnect. A
    /// Rex connection has one in each window that asks.
    func showStatusTab() {
        guard !didEnd, let tabsModel, let gatewayTabID else { return }
        if (self as? RexController)?.showStatusCopy() == true { return }
        revealGatewayTab()
        tabsModel.selectedTabID = gatewayTabID
        tabsModel.pendingScrollToTabID = gatewayTabID
        TabPlacement.activateWindow(hostWindowId)
        if let tab = tabsModel.tab(withID: gatewayTabID), tab.splitTree.count > 1,
           tab.focusedPane?.uuid != gatewayUUID, tab.splitTree.contains(where: { $0.uuid == gatewayUUID }) {
            NotificationCenter.default.post(name: .navigateToTerminal, object: nil,
                                            userInfo: ["tabID": gatewayTabID, "surfaceID": gatewayUUID])
        }
    }
}

extension RexController {
    var connectedSince: Date? { controlOpenedAt }
    var productName: String { serverKind.name }
    var gatewaySymbol: String { endpoint.symbolName }
    var dashboardTitle: LocalizedStringKey { "\(productName) Sessions…" }
}

extension HerdrCoreController {
    var serverVersion: String? { coreVersion }
    var productName: String { "herdr-core" }
    var serverName: String { coreName ?? gateway?.connectionConfig.sshConfigForHistory?.host ?? productName }
    private var isLocalGateway: Bool { gateway?.connectionConfig.sshConfigForHistory == nil }
    var gatewaySymbol: String { isLocalGateway ? "desktopcomputer" : "terminal" }
    var kindLabel: String {
        if isLocalGateway { return String(localized: "herdr-core on this Mac") }
        return gateway?.connectionConfig.isTrzsz == true
            ? String(localized: "\(productName) over tssh")
            : String(localized: "\(productName) over SSH")
    }
    var dashboardTitle: LocalizedStringKey { "herdr-core Terminals…" }

    func revealGatewayTab() { showsShell = false }
    func disconnect() { detach() }
}

extension TabModel {
    var serverGateway: (any ServerGateway)? {
        if let rex = RexController.controller(forTab: self) { return rex }
        return TabsModel.herdrCoreOwnerID(for: self).flatMap(HerdrCoreController.controller(forGateway:))
    }

    /// Herdr's document is read-only, so its tabs move among other tabs but
    /// never past each other.
    func allowsLocalReorder(past target: TabModel?, inProject: Bool) -> Bool {
        guard !inProject, isHerdrCoreWindow, let controller = HerdrCoreController.controller(forTab: self),
              !controller.outline.spaces.isEmpty else { return true }
        return target.map { !($0.isHerdrCoreWindow && $0.owningGatewayTerminalUUID == owningGatewayTerminalUUID) } ?? true
    }
}

/// Used by both the top tab bar and the sidebar. Server-specific actions
/// appear between the common route back to the dashboard and Disconnect.
struct ServerTabMenuItems: View {
    let tab: TabModel

    var body: some View {
        if let gateway = tab.serverGateway {
            Button(gateway.dashboardTitle, systemImage: "rectangle.stack") { gateway.showStatusTab() }
            if let controller = gateway as? HerdrCoreController {
                HerdrCoreTabMenuItems(tab: tab, controller: controller)
            } else if let controller = gateway as? RexController, tab.isRexWindow {
                RexTabMenuItems(tab: tab, controller: controller)
            }
        }
    }
}

struct ServerTabEndMenuItems: View {
    let tab: TabModel
    let dialogs: HerdrCoreTabDialogCoordinator

    var body: some View {
        if let gateway = tab.serverGateway {
            if let controller = gateway as? HerdrCoreController,
               let address = tab.herdrCoreAddress, let terminal = controller.terminal(address) {
                HerdrCoreKillButton(controller: controller, terminal: terminal, dialogs: dialogs)
            } else if let controller = gateway as? RexController {
                RexDetachMenuItems(tab: tab, controller: controller)
            }
            Button("Disconnect from \(gateway.productName)", systemImage: "xmark.circle", role: .destructive) {
                gateway.disconnect()
            }
        }
    }
}
