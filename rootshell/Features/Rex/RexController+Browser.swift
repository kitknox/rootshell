// Browser and Screen Sharing actions use local panes around a Rex window's terminal layout.
// The server gets opaque pane IDs and limited state, never page or screen data.

import Foundation
import UIKit

extension RexController {
    func performLocalPaneAction(_ action: RexLocalPaneAction, request: RexPerformRequest, in tab: TabModel) async throws -> Data {
        let generation = self.generation
        func checkAccess() throws {
            guard Self.acceptsRemoteControl else {
                throw RexActionFailure.refused("Turn on Remote Control in rootshell Settings under Multiplexers")
            }
            #if !targetEnvironment(macCatalyst)
            guard !Ghostty.isAppBackgroundedAtomic else {
                throw RexActionFailure.refused("rootshell is in the background")
            }
            #endif
            guard isActive, self.generation == generation, let windowID = tab.rexWindowId,
                  tabs[windowID] === tab, tabsModel?.tab(withID: tab.id) === tab,
                  request.blockID.map({ paneViews[$0]?.containingTabID == tab.id }) ?? true else {
                throw RexActionFailure.refused("The window is no longer available")
            }
            if tab.paneMove.isMerging, action == .open || action == .openScreen {
                throw RexActionFailure.refused("This window is being merged into another tab.")
            }
        }

        try checkAccess()
        let args = try action.arguments(request.args)
        let panes = tab.splitTree.filter { action.isScreenSharing ? $0 is VNCPaneView : $0 is BrowserPaneView }

        func existingPane() throws -> SplitPaneView {
            let id = try args.target(in: panes.map(\.uuid), focused: tab.focusedPane?.uuid)
            guard let pane = panes.first(where: { $0.uuid == id }) else {
                throw RexActionFailure.refused("The pane is no longer available")
            }
            return pane
        }

        func existingBrowser() throws -> BrowserPaneView {
            guard let browser = try existingPane() as? BrowserPaneView else {
                throw RexActionFailure.refused("Expected a browser pane")
            }
            return browser
        }

        let pane: SplitPaneView
        switch action {
        case .list, .listScreens:
            return try localPaneList(panes, in: tab)
        case .openScreen:
            guard let name = args.profile else { throw RexActionFailure.refused("Missing profile") }
            let profile = try savedProfile(name, protocols: [.vnc])
            guard let config = profile.vncConfig else {
                throw RexActionFailure.refused("Screen Sharing configuration unavailable")
            }
            let screen = VNCPaneView(config: config, windowId: hostWindowId)
            screen.sourceProfileID = profile.id
            let window = tabsModel?.selectedTab?.focusedPane?.window ?? presentationWindow
            screen.setWindowActive(window?.isKeyWindow == true)
            try insertLocalPane(screen, placement: args.placement, in: tab)
            ConnectionProfileManager.shared.recordUsage(id: profile.id)
            pane = screen
        case .open, .navigate:
            // Pin the pane and route before awaiting a possible SSH forward.
            let existing = action == .navigate ? try existingBrowser() : nil
            let previous = existing?.model.route
            let route = try args.route.map(resolveRoute) ?? previous ?? .automatic
            guard let url = args.url else { throw RexActionFailure.refused("Missing url") }
            // A tunnel dials localhost at its own far end. Only a direct
            // browser can reach a local listener forwarded to the Rex host.
            let target: URL
            switch route {
            case .automatic, .network:
                if let sessionID = tab.rexSessionId, let blockID = request.blockID,
                   block(sessionID: sessionID, blockID: blockID)?.host != nil,
                   let host = url.host, Self.isLoopback(host) {
                    throw RexActionFailure.unsupported("The gateway cannot forward localhost on another block host")
                }
                target = try await reachableURL(url)
            default: target = url
            }
            try checkAccess()
            if let existing {
                guard tab.splitTree.contains(existing), existing.model.route == previous else {
                    throw RexActionFailure.refused("The browser pane or route changed")
                }
                existing.changeRoute(route, loading: target)
                pane = existing
            } else {
                let config = BrowserSessionConfig(sessionKey: .ephemeral(UUID()), route: route, url: target)
                let browser = BrowserPaneView(config: config, windowId: hostWindowId)
                try insertLocalPane(browser, placement: args.placement, in: tab)
                // A queued stop or reload can arrive before UIKit attaches the pane.
                browser.load(target)
                pane = browser
            }
        case .route:
            let browser = try existingBrowser()
            guard let route = args.route else { throw RexActionFailure.refused("Missing route") }
            browser.changeRoute(try resolveRoute(route))
            pane = browser
        case .back:
            let browser = try existingBrowser()
            guard browser.model.canGoBack else { throw RexActionFailure.refused("No previous page") }
            browser.goBack()
            pane = browser
        case .forward:
            let browser = try existingBrowser()
            guard browser.model.canGoForward else { throw RexActionFailure.refused("No next page") }
            browser.goForward()
            pane = browser
        case .reload:
            let browser = try existingBrowser()
            browser.reload()
            pane = browser
        case .stop:
            let browser = try existingBrowser()
            browser.stopLoading()
            pane = browser
        case .focus, .focusScreen:
            pane = try existingPane()
            focusLocalPane(pane, in: tab)
        case .close, .closeScreen:
            pane = try existingPane()
            let count = tab.splitTree.paneCount
            guard count > 1 else { throw RexActionFailure.refused("Cannot close the last pane") }
            guard !PaneCloseConfirmationPolicy.shouldConfirm(
                isEnabled: SettingsStore.shared.value(Settings.Window.confirmBeforeClosingPane),
                paneCount: count
            ) else {
                throw RexActionFailure.refused("Pane confirmation is enabled. Close this pane in rootshell.")
            }
            if let screen = pane as? VNCPaneView, screen.config.preDisconnectAction.isEnabled {
                throw RexActionFailure.refused("Close this pane in rootshell to run its pre-disconnect action.")
            }
            // Keep the last-pane check and removal in the same main-actor turn.
            NotificationCenter.default.post(name: .closeSplit, object: pane)
            guard !tab.splitTree.contains(pane) else {
                throw RexActionFailure.failed("Could not close the pane")
            }
        }
        return try JSONSerialization.data(withJSONObject: ["pane": pane.uuid.uuidString])
    }

    private func localPaneList(_ panes: [SplitPaneView], in tab: TabModel) throws -> Data {
        let items = panes.map { pane -> [String: Any] in
            let minimized = tab.splitTree.hiddenLayers.contains { $0.node.contains(pane) }
            var item: [String: Any] = [
                "pane": pane.uuid.uuidString,
                "focused": tab.focusedPane === pane,
                "floating": minimized || tab.splitTree.floatingLayer(containing: pane) != nil,
                "minimized": minimized,
            ]
            if let browser = pane as? BrowserPaneView {
                item["loading"] = browser.model.isLoading
                item["can_go_back"] = browser.model.canGoBack
                item["can_go_forward"] = browser.model.canGoForward
                item["route"] = browser.model.route.rexKind
            }
            return item
        }
        return try JSONSerialization.data(withJSONObject: ["panes": items])
    }

    private func insertLocalPane(_ pane: SplitPaneView, placement: RexLocalPaneAction.Placement, in tab: TabModel) throws {
        pane.containingTabID = tab.id
        do {
            if let direction = placement.direction {
                guard let terminal = tab.splitTree.root?.serverSubtree?.leftmostLeaf() else {
                    throw RexActionFailure.refused("This window has no tiled terminal. Use placement=floating.")
                }
                tab.splitTree = try tab.splitTree.insertingMultiplexerPane(pane, beside: terminal, direction: direction)
            } else {
                LocalFloatingPanes.shared.addLayer(holding: pane, to: tab)
            }
        } catch {
            pane.prepareForClose()
            throw error
        }
        focusLocalPane(pane, in: tab)
    }

    private func focusLocalPane(_ pane: SplitPaneView, in tab: TabModel) {
        tabsModel?.selectedTabID = tab.id
        tabsModel?.pendingScrollToTabID = tab.id
        NotificationCenter.default.post(name: .focusSplit, object: pane)
    }

    private func savedProfile(_ selector: String, protocols: [ConnectionProtocol]) throws -> ConnectionProfile {
        try RexProfileSelector.resolve(selector, in: ConnectionProfileManager.shared.profiles) { profile in
            guard !profile.isDeleted, profile.isAvailableOnCurrentPlatform,
                  protocols.contains(profile.connectionProtocol) else { return nil }
            return (profile.id, profile.name)
        }
    }

    private func resolveRoute(_ selector: RexBrowserRoute) throws -> BrowserRoute {
        let route: BrowserRoute
        switch selector {
        case .network(let path): route = .network(path.networkPath)
        case .tailnet: route = .tailnet
        case .exitNode(let id): route = .exitNode(id)
        case .gateway:
            guard let gatewayTerminal, LiveSessionUpstream.tunnelDial(for: gatewayTerminal.uuid) != nil else {
                throw RexActionFailure.refused("This connection has no available SSH or tssh gateway")
            }
            route = .liveSession(gatewayTerminal.uuid)
        case .ssh(let name, let hop):
            let profile = try savedProfile(name, protocols: [.ssh, .mosh])
            route = .sshProfile(profile.id, firstHop: hop.networkPath)
        case .tssh(let name):
            route = .tsshProfile(try savedProfile(name, protocols: [.trzsz]).id)
        case .profile(let name):
            let profile = try savedProfile(name, protocols: [.browser])
            guard let saved = profile.browserConfig?.route, saved.isPersistable, saved != .unavailable else {
                throw RexActionFailure.refused("Saved browser route unavailable")
            }
            route = saved
        }

        // Synced profiles and explicit routes follow the same build restrictions.
        switch route {
        case .network(.automatic): return .automatic
        #if CHINA_BUILD
        case .tailnet, .exitNode:
            throw RexActionFailure.unsupported("Tailscale is unavailable in this build")
        #endif
        default: return route
        }
    }
}

private extension RexBrowserRoute.Path {
    var networkPath: BrowserNetworkPath {
        switch self {
        case .automatic: .automatic
        case .wifi: .wifi
        case .cellular: .cellular
        case .wired: .wired
        case .neverCellular: .neverCellular
        case .interface(let name): .interface(name)
        }
    }
}

private extension BrowserRoute {
    /// Omit profile, peer, terminal and interface identifiers from replies.
    var rexKind: String {
        switch self {
        case .automatic, .network(.automatic): "automatic"
        case .network(.wifi): "wifi"
        case .network(.cellular): "cellular"
        case .network(.wired): "wired"
        case .network(.neverCellular): "never-cellular"
        case .network(.interface): "interface"
        case .tailnet: "tailnet"
        case .exitNode: "exit-node"
        case .sshProfile: "ssh"
        case .tsshProfile: "tssh"
        case .liveSession: "live-session"
        case .unavailable: "unavailable"
        }
    }
}

private extension RexLocalPaneAction.Placement {
    var direction: TabModel.PaneTree.NewDirection? {
        switch self {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        case .floating: nil
        }
    }
}
