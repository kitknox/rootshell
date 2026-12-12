//
//  MainView+Browser.swift
//  rootshell
//
//  Browser pane creation and placement: tabs, splits, floating cards and
//  background tabs; profiles, the connect form, the ports pill, keybinds
//  and pages a browser asks to open.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import os

extension MainView {
    func makeBrowserPane(config: BrowserSessionConfig, uuid: UUID = UUID(), logicallyFocused: Bool = true) -> BrowserPaneView {
        let pane = BrowserPaneView(config: config, windowId: windowId, uuid: uuid)
        pane.setWindowActive(isWindowFocused)
        pane.isLogicallyFocused = logicallyFocused
        return pane
    }

    /// The browser pane holding the keyboard in the selected tab.
    var focusedBrowserPane: BrowserPaneView? {
        guard terminals.indices.contains(selectedTabIndex) else { return nil }
        return terminals[selectedTabIndex].focusedPane as? BrowserPaneView
    }

    /// Opens a page. Splits and floating cards only go into tabs the app
    /// lays out itself; a multiplexer's next layout would drop them.
    /// Whether a page can go into the current tab as a split or floating
    /// pane: a tab a multiplexer lays out would drop it.
    var browserPanePlacementAvailable: Bool {
        guard terminals.indices.contains(selectedTabIndex) else { return false }
        return LocalFloatingPanes.holds(terminals[selectedTabIndex])
    }

    func openBrowserPage(config: BrowserSessionConfig, placement: BrowserPlacement, inTabAt tabIndex: Int? = nil,
                         pane existing: BrowserPaneView? = nil) {
        let pane = existing ?? makeBrowserPane(config: config)
        pane.windowId = windowId
        pane.setWindowActive(isWindowFocused)
        pane.isLogicallyFocused = true
        let index = tabIndex ?? selectedTabIndex
        let tab = terminals.indices.contains(index) ? terminals[index] : nil
        let local = tab.map(LocalFloatingPanes.holds) ?? false
        let profileID = config.profileID

        var effective = placement
        switch placement {
        case .split, .floating:
            if !local || tab == nil || (tab?.focusedPane ?? tab?.splitTree.first) == nil { effective = .tab }
        default:
            break
        }

        switch effective {
        case .split(let direction):
            guard let tab, let target = tab.focusedPane ?? tab.splitTree.first else { return }
            insertPaneAsSplit(pane, at: target, inTab: index, direction: direction, logLabel: "Browser",
                              profileThemeSourceID: profileID)
        case .floating:
            guard let tab else { return }
            pane.containingTabID = tab.id
            LocalFloatingPanes.shared.addLayer(holding: pane, to: tab)
            if index == selectedTabIndex {
                setFocusedPane(pane, inTab: index)
            } else {
                tab.focusedPane = pane
            }
        case .backgroundTab:
            let newTab = TerminalTab(paneView: pane, title: pane.presentation.title, windowId: windowId)
            pane.containingTabID = newTab.id
            pane.isLogicallyFocused = false
            let insertion = min(selectedTabIndex + 1, terminals.count)
            terminals.insert(newTab, at: insertion)
            setupTitleObservation(at: insertion)
        default:
            insertPaneAsTab(pane, title: pane.presentation.title, profileThemeSourceID: profileID)
        }
    }

    /// A new page from a keybind, the File menu or a page's own menu.
    func openNewBrowserPage(_ kind: BrowserPageRequest.Kind, from source: SplitPaneView? = nil) {
        var config = BrowserSessionConfig(route: BrowserSettingsView.savedDefaultRoute())
        if let browser = source as? BrowserPaneView, kind != .privateTab {
            config = browser.splitConfig()
            config.url = nil
        }
        if kind == .privateTab { config.sessionKey = .ephemeral(UUID()) }
        openBrowserPage(config: config, placement: kind == .floating ? .floating : .tab)
    }

    /// From the connect form's Browser chip.
    func handleBrowserConnection(config: BrowserSessionConfig, placement: BrowserPlacement) {
        openBrowserPage(config: config, placement: placement)
    }

    func connectToBrowserProfile(_ profile: ConnectionProfile, splitOption: SSHConnectionView.SplitOption) {
        let settings = profile.browserConfig ?? BrowserProfileConfig()
        let config = BrowserSessionConfig(
            sessionKey: settings.isPrivate ? .ephemeral(UUID()) : .profile(profile.id),
            profileID: profile.id,
            route: settings.route,
            url: settings.homepageURL)
        openBrowserPage(config: config, placement: Self.placement(for: splitOption))
    }

    static func placement(for option: SSHConnectionView.SplitOption) -> BrowserPlacement {
        switch option {
        case .newTab: return .tab
        case .splitRight: return .split(.right)
        case .splitDown: return .split(.down)
        }
    }

    /// The ports pill: a private page on the terminal's loopback forward,
    /// whose self-signed certificate the SSH tunnel already vouches for.
    func openPortPreview(_ preview: PortPreview) {
        var config = BrowserSessionConfig(sessionKey: .ephemeral(UUID()), route: .automatic, url: preview.url,
                                          title: ":\(preview.remotePort)", pageZoom: preview.fontSize / 16.0)
        config.trustedLoopbackPort = preview.url.port
        openBrowserPage(config: config, placement: .tab)
    }

    func setupBrowserObservers() {
        observerBag.observeOnMainActor(.newBrowserPage) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            let request = notification.userInfo?[BrowserPageRequest.userInfoKey] as? BrowserPageRequest
            self.openNewBrowserPage(request?.kind ?? .tab, from: notification.object as? SplitPaneView)
        }

        observerBag.observeOnMainActor(.openBrowserFromConnections) { [self] notification in
            guard self.isWindowFocused || self.windowIsKeyWindow,
                  let request = notification.userInfo?[BrowserPlacementRequest.userInfoKey] as? BrowserPlacementRequest else { return }
            self.showConnectionSidebar = false
            self.openBrowserPage(config: request.config, placement: request.placement)
        }

        observerBag.observeOnMainActor(.openBrowserPage) { [self] notification in
            guard self.shouldHandleNotification(notification),
                  let request = notification.userInfo?[BrowserPlacementRequest.userInfoKey] as? BrowserPlacementRequest else { return }
            self.openBrowserPage(config: request.config, placement: request.placement)
        }

        observerBag.observeOnMainActor(.browserPaneRequestsPlacement) { [self] notification in
            guard let opener = notification.object as? BrowserPaneView, self.belongsToThisWindow(opener),
                  let request = notification.userInfo?[BrowserPlacementRequest.userInfoKey] as? BrowserPlacementRequest else { return }
            let tabIndex = self.terminals.firstIndex { $0.id == opener.containingTabID }
            self.openBrowserPage(config: request.config, placement: request.placement, inTabAt: tabIndex, pane: request.pane)
        }
    }
}

extension BrowserPaneView {
    /// The same page and session for a new split or floating card.
    func splitConfig() -> BrowserSessionConfig {
        guard case .browser(var current) = connectionConfig else { return config }
        current.title = nil
        current.trustedLoopbackPort = nil
        return current
    }
}

extension Notification.Name {
    /// A pane asks its window to open a page. Object: the pane; userInfo:
    /// `BrowserPlacementRequest.userInfoKey`.
    static let openBrowserPage = Notification.Name("com.rootshell.openBrowserPage")
}

/// Terminal links that open in a browser pane riding the terminal's connection.
@MainActor
enum BrowserLinkRouting {
    /// True when the link was handed to a browser pane.
    static func openInBrowser(_ url: URL, from terminal: Ghostty.TerminalView) -> Bool {
        guard SettingsStore.shared.value(Settings.Browser.terminalLinksOpenInBrowser),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let owner = TerminalConnectionOwner.resolve(for: terminal),
              LiveSessionUpstream.tunnelDial(for: owner.uuid) != nil else { return false }
        // One session per terminal, so its links share cookies and the route.
        let config = BrowserSessionConfig(sessionKey: .ephemeral(owner.uuid), route: .liveSession(owner.uuid), url: url)
        NotificationCenter.default.post(name: .openBrowserPage, object: terminal, userInfo: [
            BrowserPlacementRequest.userInfoKey: BrowserPlacementRequest(pane: nil, config: config, placement: .tab),
        ])
        return true
    }
}

extension MainView {
    /// Only a full-tab page may claim the column under the front rail.
    /// Never move an adjacent terminal or a floating card behind the buttons.
    var canWidenBrowser: Bool {
        guard duoLayout.hasHinge, duoLayout.isFrontDisplay, browserActionsInRail,
              let browser = focusedBrowserPane else { return false }
        let tree = terminals[selectedTabIndex].splitTree
        return tree.paneCount == 1 && tree.first === browser
    }

    /// The Duo rail carries a focused page's controls when no panel claims it.
    var browserActionsInRail: Bool {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        guard showsDuoSideRail, !fileManagerActionsInRail, !gitDiffActionsInRail else { return false }
        #if !CHINA_BUILD
        guard !httpCaptureActionsInRail else { return false }
        #endif
        return focusedBrowserPane != nil
        #else
        return false
        #endif
    }
}

/// Hand the measured rail clearance to the page, clearing it when switching
/// tabs or unfolding. The hosting controller itself ignores safe areas.
struct BrowserRailLayout: Equatable {
    let pane: BrowserPaneView?
    let insets: UIEdgeInsets

    @MainActor
    func apply(replacing old: Self) {
        if old.pane !== pane { old.pane?.setRailInsets(.zero) }
        pane?.setRailInsets(insets)
    }
}
