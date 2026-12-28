//
//  MainView+TabSidebar.swift
//  rootshell
//
//  Vertical tab sidebar content and dismissal logic for MainView.
//  Extracted from MainView.swift for build parallelization.
//

import SwiftUI
import Combine
import GhosttyKit
import os
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

extension MainView {

    // MARK: - Vertical Tab Sidebar

    /// Dismisses the tab sidebar. The binding drives every presentation
    /// directly: the iOS/Catalyst UIKit overlay animates its own slide-out
    /// on the change, and the visionOS sheet animates natively.
    func dismissTabSidebar() {
        guard showingTabSwitcher else { return }
        showingTabSwitcher = false
    }

    /// Selecting a tab keeps the sidebar open on iPad/Catalyst
    /// (browser-style vertical tabs, the terminal switches behind the
    /// panel). On phone/visionOS the sheet covers the terminal entirely,
    /// so staying open would show nothing; dismiss on select there.
    var tabSidebarDismissesOnSelect: Bool {
        #if os(visionOS)
        return true
        #else
        return workspaceSizeClass != .regular
        #endif
    }

    /// Whether a tab tap keeps the floating sidebar open. Phone/visionOS always
    /// dismiss; iPad/Catalyst floating stays open unless the user enabled
    /// auto-hide. (Docked mode is handled separately and never auto-hides.)
    private var tabSidebarStaysOpenOnSelect: Bool {
        !tabSidebarDismissesOnSelect && !tabSidebarAutoHideOnSelect
    }

    // In debug builds each escaping closure capturing self reserves a MainView
    // temporary on the stack. Share one copy across all sidebar callbacks so a
    // synchronous SwiftUI refresh during closeTab fits on the iPad main stack.
    @MainActor
    private final class TabSidebarActions {
        let main: MainView

        init(_ main: MainView) {
            self.main = main
        }

        func select(tabID: UUID, paneID: UUID? = nil) {
            if main.tabBarHidden && tabID != main.tabsModel.selectedTabID {
                main.tabIndicator.suppressNextHiddenIndicator = true
            }
            if let paneID {
                main.navigateToTerminal(tabID: tabID, surfaceID: paneID)
            } else {
                // selectTab(at:) expects a visible index. Hidden tmux windows
                // make it diverge from tabsModel's index. (id=tmux-hidden-windows)
                main.selectTab(id: tabID)
            }
            if !main.tabSidebarStaysOpenOnSelect {
                dismissIfFloating()
            }
        }

        func perform(on tab: TabModel, pane: SplitPaneView, action: VerticalTabSidebar.PaneAction) {
            // A server layout update can remove or move the pane while the menu is open.
            guard main.tabsModel.tab(withID: tab.id) === tab, tab.splitTree.contains(pane) else { return }
            switch action {
            case .focus:
                select(tabID: tab.id, paneID: pane.uuid)
            case .close:
                dismissIfFloating()
                main.requestUserCloseSplit(targeting: pane)
            case .move(let destination):
                dismissIfFloating()
                main.selectTab(id: tab.id)
                main.paneTabMove(for: tab).perform(pane, destination)
            case .rearrange(let target, let zone):
                guard tab.splitTree.contains(target) else { return }
                dismissIfFloating()
                main.selectTab(id: tab.id)
                main.handlePaneMove(tabID: tab.id, source: pane, destination: target, zone: zone)
            case .split(let direction):
                select(tabID: tab.id, paneID: pane.uuid)
                guard main.tabsModel.selectedTab === tab, tab.focusedPane === pane else { return }
                main.createSplit(direction: direction)
            case .zoom(let zoom):
                guard tab.splitTree.root?.contains(pane) == true,
                      zoom ? tab.splitTree.zoomed == nil : tab.splitTree.zoomed?.contains(pane) == true else { return }
                select(tabID: tab.id, paneID: pane.uuid)
                guard main.tabsModel.selectedTab === tab, tab.focusedPane === pane else { return }
                main.togglePaneZoom(of: pane)
            }
        }

        func close(tabID: UUID) {
            guard let index = main.tabsModel.index(of: tabID) else { return }
            main.requestUserCloseTab(at: index)
            if main.terminals.isEmpty {
                // Make way for the connection sidebar after the last tab closes.
                main.showingTabSwitcher = false
            }
        }

        func dismissIfFloating() {
            if !main.tabSidebarIsDocked { main.dismissTabSidebar() }
        }
    }

    func verticalTabSidebarContent(
        sheetTheme: ResolvedSheetTheme,
        isDocked: Bool,
        dockedBottomClearance: DockedClearance = .init()
    ) -> VerticalTabSidebar {
        let actions = TabSidebarActions(self)
        return VerticalTabSidebar(
            tabsModel: tabsModel,
            windowId: windowId,
            collapsedGateways: $tabSidebarCollapsedGateways,
            staysOpenOnSelect: tabSidebarStaysOpenOnSelect,
            isDocked: isDocked,
            dockedBottomClearance: dockedBottomClearance,
            // The floating panel hands the rail all its actions; beside a docked
            // column the rail keeps the window's own.
            railActions: !showsDuoSideRail ? .none : isDocked ? .newTabAndSettings : .all,
            canPin: canPinTabSidebar,
            isPinned: tabSidebarIsDocked,
            onTogglePin: { actions.main.tabSidebarPinned.toggle() },
            onSelectTab: { actions.select(tabID: $0) },
            onSelectPane: { actions.select(tabID: $0, paneID: $1) },
            onPaneAction: actions.perform,
            paneTabMove: actions.main.paneTabMove,
            onCloseTab: { actions.close(tabID: $0) },
            onReorderClass: { orderedIDs, draggedID in
                actions.main.reorderTabsPreservingSlots(orderedClassIDs: orderedIDs, draggedID: draggedID)
            },
            onMoveTab: { from, to in
                actions.main.moveTab(from: from, to: to, commitRemoteOrder: false)
            },
            onReorderEnded: { draggedID in
                actions.main.commitTabReorder(draggedID: draggedID)
            },
            onNewTab: {
                // addNewTab opens the connection sidebar (right overlay).
                // When floating, hide this one as it takes over; when docked
                // it's a left column that coexists with the right overlay.
                actions.dismissIfFloating()
                actions.main.addNewTab()
            },
            onDismiss: {
                actions.main.dismissTabSidebar()
            },
            onOpenSettings: {
                // The floating sidebar is an overlay, so hide it before the
                // settings cover presents; the docked column stays put beside it.
                actions.dismissIfFloating()
                actions.main.requestSettingsPresentation()
            },
            onNewTmuxWindow: { tab in actions.main.requestTmuxNewWindow(for: tab) },
            tmuxController: { tab in
                actions.main.tmuxControllerForTab(tab)
            },
            onShowConnectionInfo: { tab in actions.main.showConnectionInfo(for: tab) },
            canTransferToNearby: { tab in actions.main.canTransferTabToNearby(tab) },
            onTransferToNearby: { tab in actions.main.transferTabToNearby(tab) },
            tabHasThemeOverride: { id in actions.main.tabHasThemeOverride(id) },
            onClearThemeOverride: { id in actions.main.themeOverrideManager.clearTabOverride(tabId: id) },
            onMoveTabToNewWindow: { tab in actions.main.moveTabToNewWindow(tab) },
            onMoveTabsToNewWindow: { ids in actions.main.moveTabsToNewWindow(ids) },
            sheetThemeColors: sheetTheme.themeColors,
            sheetAccentColor: sheetTheme.accentColor,
            sheetColorScheme: sheetTheme.colorScheme,
            onExposeRequested: {
                actions.dismissIfFloating()
                actions.main.toggleTabExpose()
            },
            onOpenAgentInbox: {
                actions.dismissIfFloating()
                actions.main.openAgentInbox()
            },
            onTabHover: { id, source, isHovered in
                actions.main.tabHoverPreview.handleHover(tabID: id, source: source, isHovered: isHovered)
            },
            previewAnchors: tabHoverPreview.anchors
        )
    }

    func showTmuxSessionsForSelectedTab() {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        if let controller = HerdrController.controller(forAnyTab: tab) {
            herdrDashboardRequest = HerdrWorkspaceDashboardRequest(controller: controller)
            return
        }
        // A Rex connection lists its sessions on its status tab.
        if let controller = RexController.controller(forTab: tab) {
            controller.showStatusTab()
            return
        }
        guard tab.isTmuxWindow || tab.isTmuxGateway else { return }
        guard let controller = tmuxControllerForTab(tab) else { return }
        tmuxDashboardRequest = TmuxDashboardRequest(controller: controller)
    }

    /// Re-run multiplexer session discovery. Unlike the connect-time scan this
    /// always presents the picker, so it reports back even when it finds nothing.
    /// Invoking it while the picker is up dismisses it, so the shortcut toggles.
    ///
    /// `origin` is the pane that asked (the context menu's own surface, which is
    /// not always the focused one); the menu bar and keybind rails pass nil and
    /// get the focused pane of the selected tab.
    func discoverSessionsForSelectedTab(origin: Ghostty.TerminalView? = nil) {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        // The picker renders off the tab's focused pane, so a request from an
        // unfocused split has to take focus or the card would never appear. An
        // origin outside this tab is ignored for the same reason.
        var target = tab.focusedTerminal
        if let origin, tab.splitTree.contains(where: { $0 === origin }) {
            if tab.focusedTerminal !== origin { setFocusedTerminal(origin, inTab: selectedTabIndex) }
            target = origin
        }
        guard let target else { return }

        // Second invocation closes the card, matching every other overlay toggle.
        if target.dismissSessionDiscoveryIfPresented() {
            target.becomeFirstResponder()
            return
        }
        target.discoverSessionsIfConfigured(manual: true)
    }

    /// Leave the multiplexer on the selected tab. Works for tmux -CC (including
    /// window tabs when the gateway is auto-hidden), raw tmux / zellij / herdr,
    /// and zmx. Sessions keep running for later reattach.
    func detachSessionForSelectedTab() {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        if tab.isRexWindow, let controller = RexController.controller(forTab: tab) {
            controller.detachSession(of: tab)
            return
        }
        // A sibling shell may have its own raw or passthrough attachment.
        if let focused = tab.focusedTerminal, let controller = HerdrCoreController.controller(for: focused) {
            controller.detach()
            return
        }
        _ = MuxSessionDetach.detach(tab: tab, tmuxController: tmuxControllerForTab)
    }

    func scheduleMuxDetachBannerDismiss() {
        muxDetachBannerDismissTask?.cancel()
        muxDetachBannerDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            dismissMuxDetachBanner()
        }
    }

    func dismissMuxDetachBanner() {
        muxDetachBannerDismissTask?.cancel()
        muxDetachBannerDismissTask = nil
        muxDetachBanner = nil
    }

    func neverShowMuxDetachBanner() {
        SettingsStore.shared.set(Settings.Multiplexer.detachBanner, false)
        dismissMuxDetachBanner()
    }

    /// If a live mux auto-start attachment already matches `config`, focus it
    /// and show a short banner. Returns true when a new connection was skipped.
    @discardableResult
    func focusLiveMuxAttachmentIfPresent(for config: SSHConfig) -> Bool {
        guard let match = MuxSessionResume.findLiveAttachment(for: config) else {
            return false
        }
        _ = MuxSessionResume.focus(match, in: windowId) { id in
            selectTab(id: id)
        }
        muxDetachBanner = MuxDetachBannerState(
            message: String(
                localized: "Already attached to \(match.displayName)",
                comment: "Banner when opening a mux profile that is already live"
            ),
            offer: nil
        )
        scheduleMuxDetachBannerDismiss()
        return true
    }

    func reconnectFromMuxDetachBanner() {
        guard let offer = muxDetachBanner?.offer else { return }
        dismissMuxDetachBanner()
        if let gateway = offer.herdrGateway, reattachHerdrGateway(gateway) { return }
        let config = offer.sshConfig.resumingMultiplexer(offer.target)
        if let profileID = offer.profileID,
           var profile = ConnectionProfileManager.shared.profiles.first(where: { $0.id == profileID }) {
            // A temporary copy keeps the profile's authentication prompts and
            // transport options without reopening its original mux/default.
            profile.sshConfig = config
            profile.connectionProtocol = offer.connectionProtocol
            connectToProfile(profile, splitOption: .newTab)
            return
        }
        connectWithConfig(
            config,
            connectionProtocol: offer.connectionProtocol,
            splitOption: .newTab
        )
    }

    /// Restarts herdr control mode as a new exec channel on the gateway's
    /// still-open connection. False when that connection is gone.
    private func reattachHerdrGateway(_ gateway: MuxSessionResume.ReconnectOffer.HerdrGateway) -> Bool {
        for tab in terminals {
            guard let view = tab.splitTree.terminalLeaves.first(where: { $0.uuid == gateway.terminalUUID }) else { continue }
            guard view.herdrController == nil, view.session?.isRunning == true,
                  HerdrChannelFactory.canOpen(for: view) else { return false }
            view.startHerdrControlMode(sessionName: gateway.sessionName)
            guard view.herdrController != nil else { return false }
            selectTab(id: tab.id)
            return true
        }
        return false
    }

    /// Evict every OTHER tmux client (`detach-client -a`) for the selected
    /// tab's gateway, keeping this client attached. Works from ANY tmux CC tab:
    /// `tmuxControllerForTab` resolves a window tab through its pane binding to
    /// the owning gateway's controller. No `otherAttachedClientCount` gate —
    /// that count reads `cachedSessions`, only warmed when a tab menu opens, so
    /// it's cold on a bare keyboard shortcut. `detach-client -a` is safe
    /// regardless: tmux skips the issuing control client, so it no-ops when no
    /// other clients are attached.
    func detachOtherClientsForSelectedTab() {
        guard terminals.indices.contains(selectedTabIndex) else { return }
        let tab = terminals[selectedTabIndex]
        // herdr has no eviction method, and its viewers are meant to share:
        // the same command takes the whole session instead (see
        // `takeControlOfSession`), rather than doing nothing on a herdr tab.
        if tab.isHerdrWindow || tab.isHerdrGateway,
           let controller = herdrControllerForTab(tab) {
            controller.takeControlOfSession()
            return
        }
        // Rex clients share a session too: the command claims its blocks.
        if tab.isRexWindow, let controller = RexController.controller(forTab: tab) {
            controller.takeControlOfSession(of: tab)
            return
        }
        guard tab.isTmuxWindow || tab.isTmuxGateway,
              let controller = tmuxControllerForTab(tab) else { return }
        Task { @MainActor in
            do {
                try await controller.detachOtherClients()
            } catch {
                let message = error.localizedDescription
                TmuxDebugLogger.shared.event("DETACH", "others failed: \(message)")
            }
        }
    }

    /// The herdr controller behind a tab, from either side: a projected tab
    /// through its owning gateway, a gateway tab through its own terminal.
    func herdrControllerForTab(_ tab: TabModel) -> HerdrController? {
        if let controller = HerdrController.controller(forTab: tab) { return controller }
        return tab.splitTree.terminalLeaves.lazy
            .compactMap { HerdrController.controller(for: $0) }
            .first
    }

    /// Resolve the tmux controller backing a tab: the gateway tab holds the
    /// controller on its gateway view; a tmux window tab reaches it through
    /// any pane's binding (parent surface keys the per-gateway registry —
    /// correct even with multiple gateways open).
    func tmuxControllerForTab(_ tab: TabModel) -> TmuxController? {
        if let controller = tab.splitTree.terminalLeaves.first(where: { $0.tmuxController != nil })?.tmuxController {
            return controller
        }
        for view in tab.splitTree.terminalLeaves {
            if let binding = view.tmuxPaneBinding {
                return TmuxController.controller(forOwnerSurface: binding.parentSurface)
            }
        }
        return nil
    }
}
