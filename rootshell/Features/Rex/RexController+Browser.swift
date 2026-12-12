// Browser actions use local panes around a Rex window's terminal layout.
// The server gets opaque pane IDs and navigation state, never page data.

import Foundation
import UIKit

extension RexController {
    func performBrowserAction(_ action: RexBrowserAction, request: RexPerformRequest, in tab: TabModel) async throws -> Data {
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
                throw RexActionFailure.refused("The Rex window is no longer available")
            }
        }

        try checkAccess()
        let args = try action.arguments(request.args)
        let browsers = tab.splitTree.compactMap { $0 as? BrowserPaneView }

        func existingPane() throws -> BrowserPaneView {
            let id = try args.target(in: browsers.map(\.uuid), focused: tab.focusedBrowser?.uuid)
            guard let pane = browsers.first(where: { $0.uuid == id }) else {
                throw RexActionFailure.refused("The browser pane is no longer available")
            }
            return pane
        }

        let pane: BrowserPaneView
        switch action {
        case .list:
            return try browserList(browsers, in: tab)
        case .open, .navigate:
            // Pin the target before awaiting a possible SSH forward. Never
            // redirect a delayed navigation to the browser now in focus.
            let existing = action == .navigate ? try existingPane() : nil
            guard let url = args.url else { throw RexActionFailure.refused("Missing url") }
            let target = try await reachableURL(url)
            try checkAccess()
            if let existing {
                guard tab.splitTree.contains(existing) else {
                    throw RexActionFailure.refused("The browser pane is no longer available")
                }
                pane = existing
                pane.load(target)
            } else {
                pane = try openBrowser(target, placement: args.placement, in: tab)
            }
        case .back:
            pane = try existingPane()
            guard pane.model.canGoBack else { throw RexActionFailure.refused("No previous page") }
            pane.goBack()
        case .forward:
            pane = try existingPane()
            guard pane.model.canGoForward else { throw RexActionFailure.refused("No next page") }
            pane.goForward()
        case .reload:
            pane = try existingPane()
            pane.reload()
        case .stop:
            pane = try existingPane()
            pane.stopLoading()
        case .focus:
            pane = try existingPane()
            focusBrowser(pane, in: tab)
        case .close:
            pane = try existingPane()
            let count = tab.splitTree.paneCount
            guard count > 1 else { throw RexActionFailure.refused("Cannot close the last pane") }
            guard !PaneCloseConfirmationPolicy.shouldConfirm(
                isEnabled: SettingsStore.shared.value(Settings.Window.confirmBeforeClosingPane),
                paneCount: count
            ) else {
                throw RexActionFailure.refused("Pane confirmation is enabled. Close this browser in rootshell.")
            }
            // Keep the last-pane check and removal in the same main-actor turn.
            // The keyboard path defers removal until after the key event.
            NotificationCenter.default.post(name: .closeSplit, object: pane)
            guard !tab.splitTree.contains(pane) else {
                throw RexActionFailure.failed("Could not close the browser pane")
            }
        }
        return try JSONSerialization.data(withJSONObject: ["pane": pane.uuid.uuidString])
    }

    private func browserList(_ browsers: [BrowserPaneView], in tab: TabModel) throws -> Data {
        let panes = browsers.map { pane -> [String: Any] in
            let minimized = tab.splitTree.hiddenLayers.contains { $0.node.contains(pane) }
            return [
                "pane": pane.uuid.uuidString,
                "focused": tab.focusedBrowser === pane,
                "floating": minimized || tab.splitTree.floatingLayer(containing: pane) != nil,
                "minimized": minimized,
                "loading": pane.model.isLoading,
                "can_go_back": pane.model.canGoBack,
                "can_go_forward": pane.model.canGoForward,
            ]
        }
        return try JSONSerialization.data(withJSONObject: ["panes": panes])
    }

    private func openBrowser(_ url: URL, placement: RexBrowserAction.Placement, in tab: TabModel) throws -> BrowserPaneView {
        let config = BrowserSessionConfig(sessionKey: .ephemeral(UUID()), route: .automatic, url: url)
        let browser = BrowserPaneView(config: config, windowId: hostWindowId)
        browser.containingTabID = tab.id
        do {
            if let direction = placement.direction {
                guard let terminal = tab.splitTree.root?.serverSubtree?.leftmostLeaf() else {
                    throw RexActionFailure.refused("This Rex window has no tiled terminal. Use placement=floating.")
                }
                tab.splitTree = try tab.splitTree.insertingMultiplexerBrowser(browser, beside: terminal, direction: direction)
            } else {
                LocalFloatingPanes.shared.addLayer(holding: browser, to: tab)
            }
        } catch {
            browser.prepareForClose()
            throw error
        }
        // A queued stop or reload can arrive before UIKit attaches the pane.
        browser.load(url)
        focusBrowser(browser, in: tab)
        return browser
    }

    private func focusBrowser(_ pane: BrowserPaneView, in tab: TabModel) {
        tabsModel?.selectedTabID = tab.id
        tabsModel?.pendingScrollToTabID = tab.id
        NotificationCenter.default.post(name: .focusSplit, object: pane)
    }
}

private extension RexBrowserAction.Placement {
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
