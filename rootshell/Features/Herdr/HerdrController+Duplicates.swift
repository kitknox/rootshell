//
//  HerdrController+Duplicates.swift
//  rootshell
//
//  One set of projected tabs per herdr session and window, whichever path
//  (discovery, auto-start, restore, reconnect) attached the second gateway.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

extension HerdrController {
    /// Runs with this stream's snapshot in hand, so the side that stays works.
    /// A boot id names one session's server process, however the host was
    /// addressed. Other windows may share a session. True when self gave way.
    func resolveDuplicateGateways() -> Bool {
        for other in duplicateGateways {
            // An active stream wins over one still connecting. Local panes live
            // only in their controller's tabs, so a holder is never retired;
            // `localPanesDidClose` settles it once they are gone.
            if other.isActive, !holdsLocalPanes {
                giveWay(to: other)
                return true
            }
            if !other.holdsLocalPanes {
                other.giveWay(to: self)
            }
        }
        return false
    }

    private var duplicateGateways: [HerdrController] {
        guard mode == .raw, let bootId, let model = weakTabsModel else { return [] }
        return Self.all.filter {
            $0 !== self && $0.mode == .raw && $0.bootId == bootId && $0.weakTabsModel === model
        }
    }

    /// Deferred: the caller is mid-way through changing its tree, and a pane
    /// moving between tabs leaves one before it joins the other. An active
    /// gateway decides, so an offline one that let go is retired at once.
    func localPanesDidClose() {
        Task { [weak self] in
            guard let self, !self.didEnd else { return }
            let active = self.isActive ? self : self.duplicateGateways.first(where: \.isActive)
            _ = active?.resolveDuplicateGateways()
        }
    }

    private var holdsLocalPanes: Bool {
        tabs.values.contains { tab in tab.holdsLocalPanes }
    }

    /// Ends control mode here and leaves a plain shell in the gateway tab.
    private func giveWay(to survivor: HerdrController) {
        Self.logger.info("herdr gateway \(self.gatewayUUID) gives way to \(survivor.gatewayUUID): same session")
        let gateway = self.gateway
        // Auto-start runs again whenever this shell's connection is replaced.
        gateway?.herdrAutoAttachSuppressed = true
        survivor.adoptSelection(from: self)
        stop()
        gateway?.writeToGhostty(string:
            "\r\n\u{1b}[33mherdr control mode: this session is already attached from another tab in this window.\u{1b}[0m\r\n")
    }

    /// Follow the selection to the same herdr tab, unless the user is elsewhere.
    private func adoptSelection(from retiring: HerdrController) {
        guard let selected = tabsModel.selectedTab else { return }
        var tabID: String?
        if let current = retiring.tabs.first(where: { $0.value === selected })?.key {
            tabID = current
        } else if selected.id == retiring.gatewayTabID, !retiring.hasProcessedInitialFocus,
                  tabsModel.cancelledHerdrRestoreOwner != retiring.gatewayUUID {
            if let pending = tabsModel.pendingHerdrSelection, pending.gatewayTerminalUUID == retiring.gatewayUUID {
                tabID = pending.tabID
            }
        } else {
            return
        }

        guard hasProcessedInitialFocus else {
            // No tabs yet: the first snapshot selects it, as after a restore.
            guard let gatewayTabID else { return }
            if let tabID {
                tabsModel.pendingProjection = .herdr(.init(gatewayTerminalUUID: gatewayUUID, tabID: tabID))
            }
            tabsModel.selectedTabID = gatewayTabID
            return
        }
        let target = tabID ?? focusedPaneId.flatMap { paneInfos[$0]?.tab_id }
        if let tab = target.flatMap({ tabs[$0] }) ?? firstVisibleWindowTab {
            tabsModel.selectedTabID = tab.id
            tabsModel.pendingScrollToTabID = tab.id
            showPanesIfSelected(in: tab)
            if !tab.hasFocusedLocalPane, let view = tab.focusedTerminal ?? tab.splitTree.shownTerminalLeaves.first {
                focusPane(view, in: tab)
            }
        } else if let gatewayTabID {
            tabsModel.selectedTabID = gatewayTabID
        }
    }
}
