//
//  MainView+Notifications.swift
//  rootshell
//
//  Notification observers for MainView.
//  Extracted for build parallelization.
//

import SwiftUI
import GhosttyKit
import os
import UIKit
import rootshellVNC

// MARK: - Observer Token Bag

/// Holds the opaque tokens returned by NotificationCenter's block-based
/// `addObserver(forName:object:queue:using:)` API so they can be removed on
/// view teardown. Previous code dropped those tokens and called
/// `NotificationCenter.default.removeObserver(self)` from `handleOnDisappear`,
/// which only matches the legacy selector-based API path — block-based
/// observers leaked. iPhone backgrounding evicts the scene UI aggressively;
/// each `onAppear`/`onDisappear` cycle stacked another full set of 32
/// observers without removing the previous set, so notifications fired N
/// times against captured-but-disconnected `MainView` state. Symptom: after
/// a few background bounces, taps and other commands appeared to do nothing
/// (they were running on torn-down `@State` storage).
final class MainViewObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    func track(_ token: NSObjectProtocol) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        let toRemove = tokens
        tokens.removeAll()
        lock.unlock()
        let center = NotificationCenter.default
        for token in toRemove {
            center.removeObserver(token)
        }
    }

    deinit {
        // Safety net: NotificationCenter retains the closure (and thus any
        // captured state) until the token is removed. Always remove on dealloc
        // even if `removeAll()` was already called (idempotent).
        lock.lock()
        let toRemove = tokens
        tokens.removeAll()
        lock.unlock()
        let center = NotificationCenter.default
        for token in toRemove {
            center.removeObserver(token)
        }
    }

    /// Convenience wrapper around `NotificationCenter.default.addObserver(forName:...)`
    /// that records the returned token for later removal. The bag always
    /// removes from `.default` on cleanup, so we don't accept an alternate
    /// center — that would silently leak.
    func observe(
        _ name: Notification.Name,
        queue: OperationQueue? = .main,
        using block: @escaping @Sendable (Notification) -> Void
    ) {
        track(NotificationCenter.default.addObserver(forName: name, object: nil, queue: queue, using: block))
    }

    /// Delivers synchronously when posted on the main thread (eliminating an
    /// `OperationQueue.main` turn on latency-critical paths like tab switching)
    /// and hops to main otherwise.
    func observeOnMainActorSync(
        _ name: Notification.Name,
        using block: @escaping @MainActor @Sendable (Notification) -> Void
    ) {
        observe(name, queue: nil) { notification in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    block(notification)
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        block(notification)
                    }
                }
            }
        }
    }

    func observeOnMainActor(
        _ name: Notification.Name,
        using block: @escaping @MainActor @Sendable (Notification) -> Void
    ) {
        observe(name, queue: .main) { notification in
            MainActor.assumeIsolated {
                block(notification)
            }
        }
    }
}

// MARK: - Notification Observers

extension MainView {
    /// Open Settings. The companion close is just `showSettings = false`; both
    /// drive the binding-based `SidePanelOverlay` directly, so there is no gate
    /// and no deferred flip — the toggle is instant, like the tab sidebar.
    func requestSettingsPresentation(destination: SettingsDestination? = nil) {
        #if targetEnvironment(macCatalyst)
        // The Mac has one Settings window of its own; nothing in this window
        // is covered, so nothing here needs to yield.
        SettingsWindowController.shared.show(destination)
        #else
        if showConnectionSidebar {
            showConnectionSidebar = false
        }

        guard !showSettings else { return }
        if let destination {
            settingsDestination = destination
        }

        // The FLOATING tab sidebar is an overlay that can't coexist with the
        // settings overlay; hide it. The DOCKED sidebar is inline layout (a
        // left column) and sits fine beside it — keep it.
        if showingTabSwitcher && !tabSidebarIsDocked {
            showingTabSwitcher = false
        }
        showSettings = true
        #endif
    }

    func setupNotificationObservers() {
        // Idempotent: SwiftUI does not guarantee `onAppear` fires only once
        // per live view identity (e.g., back-to-back transitions can re-fire
        // it without an intervening `onDisappear`). Drain the bag before
        // re-registering so a second call doesn't double up handlers.
        observerBag.removeAll()

        observerBag.observeOnMainActor(GhosttyCommandRouting.paneCommandNotification) { [self] notification in
            guard self.shouldHandleNotification(notification),
                  let command = notification.userInfo?[GhosttyCommandRouting.paneCommandKey] as? GhosttyCommandRouting.PaneCommand,
                  self.terminals.indices.contains(self.selectedTabIndex),
                  let pane = self.terminals[self.selectedTabIndex].focusedPane
            else { return }

            if command == .toggleMouseCapture, let remotePane = pane as? any RemoteScreenPane {
                remotePane.keyboardCapture.toggleCaptureMode()
                return
            }
            guard let terminal = pane as? Ghostty.TerminalView else { return }
            switch command {
            case .clearScreen: terminal.menuClearScreen(nil)
            case .scrollPageUp: terminal.menuScrollPageUp(nil)
            case .scrollPageDown: terminal.menuScrollPageDown(nil)
            case .scrollToTop: terminal.menuScrollToTop(nil)
            case .scrollToBottom: terminal.menuScrollToBottom(nil)
            case .toggleCompose: terminal.menuToggleCompose(nil)
            case .toggleMouseCapture: terminal.menuToggleMouseCapture(nil)
            case .cycleInputSource: terminal.menuCycleInputSource(nil)
            }
        }

        #if !targetEnvironment(macCatalyst)
        observerBag.observeOnMainActor(UIScene.didDisconnectNotification) { [self] notification in
            self.handleSceneDisconnectNotification(notification)
        }
        #endif

        observerBag.observeOnMainActor(.createSplit) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            guard let direction = notification.userInfo?["direction"] as? String else { return }
            let splitDirection: SplitTree<SplitPaneView>.NewDirection
            switch direction {
            case "left": splitDirection = .left
            case "right": splitDirection = .right
            case "up": splitDirection = .up
            case "down": splitDirection = .down
            default: return
            }
            // On the 26+ rails the menu item wins over the palette's own key
            // command, so the split chord lands here while the palette is up.
            if self.redirectToOpenInFolder(direction: splitDirection) { return }
            self.createSplit(direction: splitDirection)
        }

        // Tab ids are unique across windows, so only the owning window acts.
        setupBrowserObservers()

        observerBag.observeOnMainActor(.newLocalFloatingPane) { [self] notification in
            guard let tabID = notification.userInfo?[LocalFloatingPanes.tabIDKey] as? UUID,
                  self.terminals.contains(where: { $0.id == tabID }) else { return }
            self.createLocalFloatingPane(inTabWithID: tabID)
        }

        observerBag.observeOnMainActor(.navigateSplit) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            guard let direction = notification.userInfo?["direction"] as? String else { return }
            let focusDirection: SplitTree<SplitPaneView>.FocusDirection
            switch direction {
            case "left": focusDirection = .spatial(.left)
            case "right": focusDirection = .spatial(.right)
            case "up": focusDirection = .spatial(.up)
            case "down": focusDirection = .spatial(.down)
            default: return
            }
            self.navigateSplit(direction: focusDirection)
        }

        // A Rex browser close must finish before the next queued action runs.
        // Keyboard closes still defer below to get off the key-event stack.
        observerBag.observeOnMainActorSync(.closeSplit) { [self] notification in
            Ghostty.logger.info("closeSplit notification received by window \(self.windowId)")
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else {
                Ghostty.logger.info("closeSplit: notification doesn't belong to this window")
                return
            }

            // Route by the posted pane when present so async session-end
            // events close the dying tab, not whichever tab the user has since
            // switched to. nil object → fall back to the focused split.
            let target = notification.object as? SplitPaneView
            let leaveMux = notification.userInfo?[MuxSessionDetach.leaveMuxSessionUserInfoKey] as? Bool ?? false
            if notification.userInfo?[GhosttyCommandRouting.userInitiatedCloseSplitKey] as? Bool == true {
                // Off the key-event stack: the synchronous SwiftUI flush on tab
                // removal overflows the main-thread stack beneath pressesBegan.
                // Pin the pane now so a focus change or session end in between
                // can't redirect the close to another pane.
                guard let pane = target ?? (self.terminals.indices.contains(self.selectedTabIndex)
                    ? self.terminals[self.selectedTabIndex].focusedPane : nil) else { return }
                let companions = notification.userInfo?[GhosttyCommandRouting.closeSplitCompanionsKey]
                    as? [SplitPaneView] ?? []
                DispatchQueue.main.async {
                    guard self.terminals.contains(where: { $0.splitTree.contains { $0 === pane } }) else { return }
                    self.requestUserCloseSplit(targeting: pane, companions: companions)
                }
            } else {
                self.closeSplit(targeting: target, leaveMuxSession: leaveMux)
            }
        }

        observerBag.observeOnMainActor(.vncToggleFullScreen) { [self] notification in
            guard let pane = notification.object as? any RemoteScreenPane else { return }
            guard self.shouldHandleNotification(notification) else { return }
            self.toggleVNCFullScreen(for: pane)
        }

        observerBag.observeOnMainActor(.vncEnterFullScreen) { [self] notification in
            guard let pane = notification.object as? any RemoteScreenPane else { return }
            guard self.shouldHandleNotification(notification) else { return }
            self.automaticallyEnterVNCFullScreen(for: pane)
        }

        observerBag.observeOnMainActor(.vncShowDisplayPicker) { [self] notification in
            guard let pane = notification.object as? VNCPaneView,
                  self.shouldHandleNotification(notification) else { return }
            self.displayPickerPane = pane
        }

        observerBag.observeOnMainActor(.vncShowConnectionInfo) { [self] notification in
            guard let pane = notification.object as? any RemoteScreenPane else { return }
            guard self.shouldHandleNotification(notification) else { return }
            if let info = pane.connectionInfo {
                self.connectionInfoToShow = info
            }
        }

        observerBag.observeOnMainActor(.vncPreDisconnectFailed) { [self] notification in
            guard let pane = notification.object as? any RemoteScreenPane else { return }
            guard self.shouldHandleNotification(notification) else { return }
            self.revealPaneForPreDisconnectFailure(pane)
        }

        observerBag.observeOnMainActor(.toggleSplitZoom) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            self.toggleSplitZoom()
        }

        observerBag.observeOnMainActor(.nextPaneZoom) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.cyclePaneZoom(forward: true)
        }

        observerBag.observeOnMainActor(.previousPaneZoom) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.cyclePaneZoom(forward: false)
        }

        observerBag.observeOnMainActor(.equalizeSplits) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            self.equalizeSplits()
        }

        observerBag.observeOnMainActor(.choosePaneToZoom) { [self] notification in
            guard self.shouldHandleNotification(notification),
                  !isAnySheetPresented,
                  terminals.indices.contains(selectedTabIndex) else { return }
            let tab = terminals[selectedTabIndex]
            // The remembered focus can be a hidden/detached pane while zoom
            // or menu focus is settling. Any mounted leaf identifies the host.
            let host = tab.focusedPane?.enclosingSplitHost
                ?? tab.splitTree.terminalLeaves.compactMap(\.enclosingSplitHost).first
            host?.showPaneZoomPicker()
        }

        observerBag.observeOnMainActor(.togglePaneZoom) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.togglePaneZoom()
        }

        observerBag.observeOnMainActor(.choosePaneToSwap) { [self] notification in
            guard self.shouldHandleNotification(notification), !isAnySheetPresented,
                  terminals.indices.contains(selectedTabIndex) else { return }
            let tab = terminals[selectedTabIndex]
            let host = tab.focusedPane?.enclosingSplitHost
                ?? tab.splitTree.terminalLeaves.compactMap(\.enclosingSplitHost).first
            host?.showPaneSwapPicker()
        }

        observerBag.observeOnMainActor(.focusSplit) { [self] notification in
            guard let paneView = notification.object as? SplitPaneView else { return }
            guard terminals.indices.contains(selectedTabIndex) else { return }

            // Update focused pane if it belongs to current tab
            if terminals[selectedTabIndex].splitTree.contains(paneView) {
                // Pointer intent: a tap on the terminal while the clipboard HUD
                // is in keyboard mode returns it to passthrough, so the
                // overlay-owns-keyboard gate drops and the terminal can reclaim
                // the keyboard (mirrors the row-tap → detail-view drop in
                // ClipboardManagerOverlay).
                if clipboardManagerKeyboardMode {
                    clipboardManagerKeyboardMode = false
                }
                setFocusedPane(paneView, inTab: selectedTabIndex)
            }
        }

        // Tab management observers
        observerBag.observeOnMainActor(.newTab) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }

            self.addNewTab()
        }

        observerBag.observeOnMainActor(.newWindow) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }

            Ghostty.logger.info("newWindow: opening new window from window \(self.windowId)")
            #if targetEnvironment(macCatalyst)
            // Use requestSceneSessionActivation to ensure our scene delegate is used
            // This allows us to set the initial window size properly
            UIApplication.shared.requestSceneSessionActivation(
                nil,
                userActivity: nil,
                options: nil,
                errorHandler: { error in
                    Ghostty.logger.error("Failed to create new window: \(error.localizedDescription)")
                }
            )
            #else
            self.openWindow(id: "main-terminal")
            #endif
        }

        observerBag.observeOnMainActorSync(.previousTab) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            if self.showConnectionSidebar {
                self.connectionSectionRequest = ConnectionSectionRequest(command: .previous)
                return
            }
            if self.routeReservedVNCKeyboardShortcut(from: notification) { return }
            self.previousTab(fromKeyboard: true)
        }

        observerBag.observeOnMainActorSync(.nextTab) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            if self.showConnectionSidebar {
                self.connectionSectionRequest = ConnectionSectionRequest(command: .next)
                return
            }
            if self.routeReservedVNCKeyboardShortcut(from: notification) { return }
            self.nextTab(fromKeyboard: true)
        }

        observerBag.observe(.appTabSwipeBegan, queue: nil) { [self] notification in
            MainActor.assumeIsolated {
                guard self.shouldHandleNotification(notification) else {
                    if let accept = notification.userInfo?["accept"] as? (Bool) -> Void {
                        accept(false)
                    }
                    return
                }
                self.handleAppTabSwipeBegan(notification)
            }
        }

        observerBag.observe(.appTabSwipeChanged, queue: nil) { [self] notification in
            MainActor.assumeIsolated {
                guard self.shouldHandleNotification(notification) else { return }
                self.handleAppTabSwipeChanged(notification)
            }
        }

        observerBag.observe(.appTabSwipeEnded, queue: nil) { [self] notification in
            MainActor.assumeIsolated {
                guard self.shouldHandleNotification(notification) else { return }
                self.handleAppTabSwipeEnded(notification)
            }
        }

        observerBag.observeOnMainActorSync(.selectTab) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            guard let tabIndex = notification.userInfo?["tabIndex"] as? Int else { return }
            if self.showConnectionSidebar {
                self.connectionSectionRequest = ConnectionSectionRequest(command: .number(tabIndex))
                return
            }
            self.selectTab(at: tabIndex)
        }

        observerBag.observeOnMainActor(.showHerdrWorkspaces) { [self] notification in
            guard let controller = notification.object as? HerdrController, controller.hostWindowId == windowId else { return }
            herdrDashboardRequest = HerdrWorkspaceDashboardRequest(controller: controller, action: notification.userInfo?["action"] as? HerdrManagementAction)
        }

        observerBag.observeOnMainActor(.showTmuxSessions) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.showTmuxSessionsForSelectedTab()
        }

        observerBag.observeOnMainActor(.discoverSessions) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.discoverSessionsForSelectedTab(origin: notification.object as? Ghostty.TerminalView)
        }

        observerBag.observeOnMainActor(.detachSession) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.detachSessionForSelectedTab()
        }

        observerBag.observeOnMainActor(.detachOtherClients) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.detachOtherClientsForSelectedTab()
        }

        observerBag.observeOnMainActor(.muxSessionDidDetach) { [self] notification in
            // Prefer windowId: tmux -CC prune can remove the notifying pane
            // from the tab tree before (or as) this handler runs.
            if let targetWindow = notification.userInfo?["windowId"] as? String {
                guard targetWindow == self.windowId else { return }
            } else if !self.shouldHandleNotification(notification) {
                // No windowId and no pane object: only the focused window
                // accepts the banner (Mac Catalyst often has >1 scene).
                guard self.isWindowFocused || self.windowIsKeyWindow else { return }
            }
            guard SettingsStore.shared.get(Settings.Multiplexer.detachBanner) else { return }
            let offer = notification.userInfo?["offer"] as? MuxSessionResume.ReconnectOffer
            let name = offer?.displayName
                ?? (notification.userInfo?["displayName"] as? String)
                ?? String(localized: "session", comment: "Generic mux session label in detach banner")
            self.muxDetachBanner = MuxDetachBannerState(
                message: String(
                    localized: "Detached from \(name). Session keeps running.",
                    comment: "Post-detach banner message"
                ),
                offer: offer,
                isDetach: true
            )
            self.scheduleMuxDetachBannerDismiss()
        }

        observerBag.observeOnMainActor(.muxAutoStartDidFallback) { [self] notification in
            if let targetWindow = notification.userInfo?["windowId"] as? String {
                guard targetWindow == self.windowId else { return }
            } else if !self.shouldHandleNotification(notification) {
                return
            }
            let wanted = notification.userInfo?["wanted"] as? String
            self.muxDetachBanner = MuxDetachBannerState(
                message: Self.muxMissingBinaryBannerMessage(wanted: wanted),
                offer: nil
            )
            self.scheduleMuxDetachBannerDismiss()
        }

        observerBag.observeOnMainActor(.increaseFontSize) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if let browser = self.focusedBrowserPane { browser.stepZoom(1); return }
            guard terminals.indices.contains(selectedTabIndex),
                  let focusedTerminal = terminals[selectedTabIndex].focusedTerminal,
                  focusedTerminal.surface != nil
            else { return }
            Ghostty.logger.info("Increasing font size for focused terminal")
            if focusedTerminal.applyTmuxWindowFontSize(delta: 1) { return }
            focusedTerminal.changeLocalFontSize(delta: 1)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                focusedTerminal.updatePTYSize()
            }
        }

        observerBag.observeOnMainActor(.decreaseFontSize) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if let browser = self.focusedBrowserPane { browser.stepZoom(-1); return }
            guard terminals.indices.contains(selectedTabIndex),
                  let focusedTerminal = terminals[selectedTabIndex].focusedTerminal,
                  focusedTerminal.surface != nil
            else { return }
            Ghostty.logger.info("Decreasing font size for focused terminal")
            if focusedTerminal.applyTmuxWindowFontSize(delta: -1) { return }
            focusedTerminal.changeLocalFontSize(delta: -1)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                focusedTerminal.updatePTYSize()
            }
        }

        observerBag.observeOnMainActor(.resetFontSize) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if let browser = self.focusedBrowserPane { browser.setZoom(1); return }
            guard terminals.indices.contains(selectedTabIndex),
                  let focusedTerminal = terminals[selectedTabIndex].focusedTerminal,
                  focusedTerminal.surface != nil
            else { return }
            Ghostty.logger.info("Resetting font size for focused terminal")
            if focusedTerminal.resetTmuxWindowFontSize() { return }
            focusedTerminal.resetLocalFontSize()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                focusedTerminal.updatePTYSize()
            }
        }

        observerBag.observeOnMainActor(.startSearch) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if let browser = self.focusedBrowserPane { browser.presentFind(); return }
            guard terminals.indices.contains(selectedTabIndex),
                  let focusedTerminal = terminals[selectedTabIndex].focusedTerminal
            else { return }
            focusedTerminal.performActionAsync("start_search")
        }

        observerBag.observeOnMainActor(.openSettings) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            if self.routeReservedVNCKeyboardShortcut(from: notification) { return }
            // Immediate toggle (open AND close), mirroring the tab sidebar's
            // CMD-shift-\: the binding-driven SidePanelOverlay animates either
            // way, so flip it directly. The Mac's Settings window never sets
            // `showSettings`, so there the chord opens it or brings it forward.
            if self.showSettings {
                self.showSettings = false
            } else {
                self.requestSettingsPresentation()
            }
        }

        #if targetEnvironment(macCatalyst)
        observerBag.observeOnMainActorSync(.reopenClosedTab) { [self] notification in
            guard ClosedLocalTabs.shared.canReopen, self.shouldHandleNotification(notification) else { return }
            self.reopenClosedTab()
        }
        #endif

        observerBag.observeOnMainActor(.duplicateTabWithSSH) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            self.duplicateCurrentTabWithSSH()
        }

        observerBag.observeOnMainActor(.createLocalShell) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            if self.redirectToOpenInFolder(direction: nil) { return }
            // The legacy notification now dispatches the global New Tab action.
            self.handleNewTabCommand()
        }

        observerBag.observeOnMainActor(.browseHosts) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            if self.showSettings { self.showSettings = false }
            // Keep the docked sidebar (left column); only the floating overlay
            // conflicts with the connection sidebar (right overlay).
            if self.showingTabSwitcher && !self.tabSidebarIsDocked { self.showingTabSwitcher = false }
            self.connectionSidebarInitialTab = .browse
            self.showConnectionSidebar = true
        }

        observerBag.observeOnMainActor(.browseProfiles) { [self] notification in
            // Handle both UIKeyCommand (with terminal) and SwiftUI Commands (nil object)
            guard self.shouldHandleNotification(notification) else { return }
            if self.showSettings { self.showSettings = false }
            // Keep the docked sidebar (left column); only the floating overlay
            // conflicts with the connection sidebar (right overlay).
            if self.showingTabSwitcher && !self.tabSidebarIsDocked { self.showingTabSwitcher = false }
            self.connectionSidebarInitialTab = .profiles
            self.showConnectionSidebar = true
        }

        observerBag.observeOnMainActor(.openConnectionProfile) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            guard let rawID = notification.userInfo?["profileID"] as? String,
                  let profileID = UUID(uuidString: rawID) else { return }
            // Same connect path as Shortcuts / AppleScript profile open.
            self.handleProfileIntent(ProfileIntentRequest(
                profileID: profileID,
                launchCommandOverride: nil
            ))
        }

        #if !CHINA_BUILD
        observerBag.observeOnMainActor(.toggleAIAgent) { [self] notification in
            Ghostty.logger.info("toggleAIAgent notification received, object: \(String(describing: notification.object))")
            guard self.shouldHandleNotification(notification) else {
                Ghostty.logger.warning("shouldHandleNotification returned false")
                return
            }
            self.toggleAIAgent()
        }

        observerBag.observeOnMainActor(.toggleVoiceAgent) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.toggleVoiceAgent()
        }
        #endif

        #if canImport(FluidAudio) && !CHINA_BUILD
        observerBag.observeOnMainActor(.toggleDictation) { [self] notification in
            // Keybinds post this directly, bypassing the menu's own check.
            guard DictationSupport.isEnabled, self.shouldHandleNotification(notification) else { return }
            self.toggleDictationHUD(from: notification.object as? Ghostty.TerminalView)
        }
        #endif

        observerBag.observeOnMainActor(.toggleQuickSettings) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if self.showQuickSettingsOverlay {
                self.showQuickSettingsOverlay = false
            } else {
                // Avoid presenting through a modal workflow. Floating tools yield
                // their keyboard ownership before Quick Settings takes focus.
                self.showThemePickerOverlay = false
                self.showClipboardManager = false
                self.showOpenInFolderOverlay = false
                self.showIPLookup = false
                guard !self.isSheetPresentedBesidesFloatingTabSidebar else { return }
                if !self.tabSidebarIsDocked { self.showingTabSwitcher = false }
                if self.terminals.indices.contains(self.selectedTabIndex) {
                    for terminal in self.terminals[self.selectedTabIndex].splitTree.terminalLeaves {
                        terminal.closeSearch()
                        terminal.showComposeOverlay = false
                    }
                }
                self.showQuickSettingsOverlay = true
                self.setOverlayOwnsKeyboardForAllTerminals(true)
            }
        }

        observerBag.observeOnMainActor(.openInFolder) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if self.showOpenInFolderOverlay {
                self.showOpenInFolderOverlay = false
                return
            }
            // Same hygiene as Quick Settings: floating tools yield the keyboard first.
            self.showThemePickerOverlay = false
            self.showClipboardManager = false
            self.showQuickSettingsOverlay = false
            self.showIPLookup = false
            guard !self.isSheetPresentedBesidesFloatingTabSidebar else { return }
            if !self.tabSidebarIsDocked { self.showingTabSwitcher = false }
            if self.terminals.indices.contains(self.selectedTabIndex) {
                for terminal in self.terminals[self.selectedTabIndex].splitTree.terminalLeaves {
                    terminal.closeSearch()
                    terminal.showComposeOverlay = false
                }
            }
            // The HUD opens even for an unsupported pane, with a message, so a
            // chord press always gets a response.
            let target = self.captureOpenInFolderTarget() ?? self.unsupportedOpenInFolderTarget()
            self.openInFolderModel = OpenInFolderModel(target: target)
            self.showOpenInFolderOverlay = true
            self.setOverlayOwnsKeyboardForAllTerminals(true)
        }

        observerBag.observeOnMainActor(.toggleAgentInbox) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if !self.showAgentInbox, self.isSheetPresentedBesidesFloatingTabSidebar { return }
            self.toggleAgentInbox()
        }

        observerBag.observeOnMainActor(.toggleGitDiff) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            // Another sheet owns the screen; closing the panel is always allowed.
            if !self.showGitDiff, self.isSheetPresentedBesidesFloatingTabSidebar { return }
            self.toggleGitDiff()
        }

        observerBag.observeOnMainActor(.toggleFileManager) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            // Another sheet owns the screen; the manager's own sheets are fine.
            if !self.showFileManager, self.isSheetPresentedBesidesFloatingTabSidebar { return }
            self.toggleFileManager()
        }

        observerBag.observeOnMainActor(.revealInFileManager) { [self] notification in
            guard self.shouldHandleNotification(notification),
                  let terminal = notification.object as? Ghostty.TerminalView,
                  let path = notification.userInfo?[Notification.Name.revealInFileManagerPathKey] as? String
            else { return }
            if !self.showFileManager, self.isSheetPresentedBesidesFloatingTabSidebar { return }
            self.revealInFileManager(path, from: terminal)
        }

        // Needs the VPN: not on China builds or the sandboxed Catalyst App Store build.
        #if !CHINA_BUILD && (!targetEnvironment(macCatalyst) || STANDALONE)
        observerBag.observeOnMainActor(.toggleHTTPCapture) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if !self.showHTTPCapture, self.isSheetPresentedBesidesFloatingTabSidebar { return }
            if self.showHTTPCapture, notification.userInfo?[GhosttyCommandRouting.opensOnlyKey] as? Bool == true { return }
            self.toggleHTTPCapture()
        }
        #endif

        observerBag.observeOnMainActor(.toggleIPLookup) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if self.showIPLookup {
                self.showIPLookup = false
                return
            }
            // Floating tools share the HUD's top-right anchor; yield like Open in Folder.
            self.showThemePickerOverlay = false
            self.showClipboardManager = false
            self.showQuickSettingsOverlay = false
            self.showOpenInFolderOverlay = false
            guard !self.isSheetPresentedBesidesFloatingTabSidebar else { return }
            self.ipLookupModel = IPLookupModel(clipboardText: UIPasteboard.general.getOpinionatedStringContents())
            self.showIPLookup = true
        }

        observerBag.observeOnMainActor(.toggleThemePicker) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.showQuickSettingsOverlay = false
            self.showOpenInFolderOverlay = false
            self.showIPLookup = false
            self.showThemePickerOverlay.toggle()
        }

        observerBag.observeOnMainActor(.toggleClipboardManager) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            // On iPhone the manager is a sheet: dismiss the terminal keyboard
            // (and its input-accessory toolbar) first so it doesn't cover the
            // sheet, and keep the plain 2-state toggle.
            if UIDevice.current.userInterfaceIdiom == .phone {
                if !self.showClipboardManager {
                    self.resignFirstResponderForSheetPresentation()
                }
                self.showClipboardManager.toggle()
                return
            }
            self.advanceClipboardManagerCycle()
        }

        observerBag.observeOnMainActor(.bellTriggered) { [self] notification in
            guard let terminalView = notification.object as? Ghostty.TerminalView else { return }

            // Find which tab contains this terminal and trigger wiggle
            for tab in self.terminals {
                if tab.splitTree.contains(terminalView) {
                    self.triggerWiggle(forTabId: tab.id)
                    break
                }
            }
        }

        // Handle notification clicks to navigate to specific terminal
        observerBag.observeOnMainActor(.navigateToTerminal) { [self] notification in
            guard let userInfo = notification.userInfo,
                  let tabID = userInfo["tabID"] as? UUID,
                  let surfaceID = userInfo["surfaceID"] as? UUID else { return }

            self.navigateToTerminal(tabID: tabID, surfaceID: surfaceID)
        }

        observerBag.observeOnMainActor(.tmuxPaneBindingsChanged) { _ in
            PushNotificationRouter.bindingsDidChange()
        }
        observerBag.observeOnMainActor(.herdrPaneBindingsChanged) { _ in
            PushNotificationRouter.bindingsDidChange()
        }
        observerBag.observeOnMainActor(.herdrControlStateDidChange) { _ in
            PushNotificationRouter.bindingsDidChange()
        }
        observerBag.observeOnMainActor(.rexPaneBindingsChanged) { _ in
            PushNotificationRouter.bindingsDidChange()
        }
        observerBag.observeOnMainActor(.rexControllerDidEnd) { _ in
            PushNotificationRouter.bindingsDidChange()
        }
        PushNotificationRouter.bindingsDidChange()

        observerBag.observeOnMainActor(.showTabSwitcher) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if self.routeReservedVNCKeyboardShortcut(from: notification) { return }
            if self.showingTabSwitcher {
                self.dismissTabSidebar()
            } else {
                // The sidebar is a plain overlay (not a cover), so this
                // cannot race the settings teardown; just close settings so
                // the sidebar isn't hidden underneath it.
                if self.showSettings { self.showSettings = false }
                self.showingTabSwitcher = true
            }
        }

        observerBag.observeOnMainActor(.toggleTabExpose) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.toggleTabExpose()
        }

        observerBag.observeOnMainActor(.previousGroup) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.navigateScope(by: -1)
        }

        observerBag.observeOnMainActor(.nextGroup) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            self.navigateScope(by: 1)
        }

        observerBag.observeOnMainActor(.toggleBrightnessBoostHUD) { [self] notification in
            guard self.shouldHandleNotification(notification),
                  self.terminals.indices.contains(self.selectedTabIndex),
                  let pane = self.terminals[self.selectedTabIndex].focusedPane
            else { return }

            if let remotePane = pane as? any RemoteScreenPane {
                remotePane.toggleBrightnessHUD()
            } else if let terminalView = pane as? Ghostty.TerminalView {
                terminalView.toggleBrightnessHUD()
            }
        }

        observerBag.observeOnMainActor(.showToolbarSettings) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            // Open on the toolbar the key was pressed in, as it was showing there.
            let source = (notification.object as? any RemoteScreenPane)?.keyboardToolbarContext
                ?? (notification.object as? KeyboardToolbarView)?.context ?? .terminal
            self.toolbarSettingsContext = source
            self.toolbarSettingsSurface = notification.userInfo?[ToolbarPreviewSurface.userInfoKey] as? ToolbarPreviewSurface
            self.showToolbarSettings = true
        }

        // Handle SSH health monitoring toggle changes
        observerBag.observeOnMainActor(.sshHealthMonitoringToggled) { [self] notification in
            guard let enabled = notification.userInfo?["enabled"] as? Bool else { return }

            // Iterate through all terminals in this window
            for (tabIndex, tab) in self.terminals.enumerated() {
                for terminalView in tab.splitTree.terminalLeaves {
                    // Check if this is a CitadelSSHSession (the only type with health monitoring)
                    if let citadelSession = terminalView.session as? CitadelSSHSession {
                        if enabled {
                            // Start monitoring on this active session
                            citadelSession.startHealthMonitoringIfEnabled()
                        } else {
                            // Stop monitoring
                            citadelSession.stopHealthMonitoring()
                            // Clear health state on the tab (equality-guard:
                            // every write to @State terminals invalidates all
                            // of MainView until the Phase 3 TabsModel refactor).
                            if self.terminals[tabIndex].connectionHealth != nil {
                                self.terminals[tabIndex].connectionHealth = nil
                            }
                        }
                    }
                }
            }
        }

        // Handle SSH health probe interval changes
        observerBag.observeOnMainActor(.sshHealthProbeIntervalChanged) { [self] notification in
            guard let interval = notification.userInfo?["interval"] as? Int else { return }

            // Update interval on all active CitadelSSHSession monitors
            for tab in self.terminals {
                for terminalView in tab.splitTree.terminalLeaves {
                    if let citadelSession = terminalView.session as? CitadelSSHSession {
                        citadelSession.updateHealthProbeInterval(TimeInterval(interval))
                    }
                }
            }
        }

        // Handle embedded session connection config changes (shell-launched SSH/Mosh/Trzsz)
        // This triggers a session count recount so LocationDiaryManager sees the new session
        observerBag.observeOnMainActor(.terminalConnectionConfigChanged) { [self] notification in
            guard self.shouldHandleNotification(notification) else { return }
            if let terminalView = notification.object as? Ghostty.TerminalView,
               let tabID = self.tabID(for: terminalView) {
                self.tabsModel.markGroupingInputsChanged(for: tabID)
            }
            self.notifySessionCountChanged()

            #if !CHINA_BUILD
            // If the terminal's shell context has actually changed (e.g. ssh from
            // local shell, or exiting back to local), tear down any AI Agent session
            // bound to the old context so it doesn't keep executing on the wrong shell.
            // Only act when the event comes from the same split that originally
            // spawned the agent — a sibling split in the same tab should not be
            // able to tear down an agent attached to a different split. The
            // notification also fires for local task active/inactive changes, so
            // compare connection types before invalidating.
            if let terminalView = notification.object as? Ghostty.TerminalView,
               let tabID = self.tabID(for: terminalView),
               let existing = self.aiAgentSessions[tabID],
               let ownerID = self.aiAgentSessionOwnerIDs[tabID],
               ObjectIdentifier(terminalView) == ownerID,
               let newType = self.aiAgentConnectionType(for: terminalView),
               existing.connectionType != newType {
                Ghostty.logger.info("Terminal connection context changed, invalidating AI Agent session")
                self.invalidateAIAgentSession(for: tabID)
            }
            #endif
        }
    }

    #if !targetEnvironment(macCatalyst)
    private func handleSceneDisconnectNotification(_ notification: Notification) {
        let disconnectedID = (notification.object as? UIScene)?.session.persistentIdentifier
        if let windowSceneSessionID {
            guard disconnectedID == windowSceneSessionID else { return }
        } else {
            // UIKit may report the disconnect before or after removing the
            // scene from connectedScenes; <= 1 covers both single-window
            // timings while avoiding cross-window cleanup.
            let connectedSceneCount = UIApplication.shared.connectedScenes.count
            guard connectedSceneCount <= 1 else { return }
        }

        performWindowCleanup(reason: "sceneDisconnect")
    }
    #endif

    private static func muxMissingBinaryBannerMessage(wanted: String?) -> String {
        switch wanted {
        case "herdr":
            return String(localized: "herdr was not found on the remote host. Started a normal shell.", comment: "Banner when herdr auto-start falls back")
        case "zmx":
            return String(localized: "zmx was not found on the remote host. Started a normal shell.", comment: "Banner when zmx auto-start falls back")
        default:
            return String(localized: "tmux was not found on the remote host. Started a normal shell.", comment: "Banner when tmux auto-start falls back")
        }
    }
}

// MARK: - Window Filtering and Title Observation

extension MainView {

    // MARK: - Window Filtering Helper
    
    /// Check if a TerminalView belongs to this window
    func belongsToThisWindow(_ pane: SplitPaneView?) -> Bool {
        guard let pane = pane else { return false }

        // Check if the pane exists in any of this window's tabs
        for terminal in terminals {
            if terminal.splitTree.contains(where: { $0 === pane }) {
                return true
            }
        }
        return false
    }
    
    /// Check if notification should be handled by this window
    /// Notifications may include a terminal object or a window scene identifier
    func shouldHandleNotification(_ notification: Notification) -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let handled = iPadVisorController.routeWindowAction(notification, to: windowId) {
            return handled
        }
        #endif
        guard let pane = notification.object as? SplitPaneView else {
            // No terminal view in notification - check for scene ID targeting
            if let targetSceneID = notification.userInfo?[GhosttyCommandRouting.windowSceneSessionIDKey] as? String,
               let windowSceneSessionID,
               targetSceneID == windowSceneSessionID {
                return true
            }

            // On iPad/iPhone (single-window), accept notifications without explicit targeting
            // This handles the case when all tabs are closed and menu/keyboard shortcuts are used
            let connectedScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if connectedScenes.count <= 1 {
                return true
            }

            return false
        }
        return belongsToThisWindow(pane)
    }
    
    // MARK: - Title Observation
    //
    // Title and connection-health observation moved into `TabModel.startObserving()`
    // (see `Views/TabsModel.swift`). Each tab subscribes to its own focused
    // `Ghostty.TerminalView`'s `$title` and `$connectionHealth` and writes the
    // resolved values into its own `@Observable` properties — invalidation is
    // scoped per-tab instead of triggering a full `MainView` body recompute.
    //
    // The thin wrapper below keeps the existing call sites in
    // `MainViewTabManagement` and `MainViewPersistence` working: it just
    // forwards to the corresponding `TabModel.startObserving(...)` call.

    /// Set up title observation for the focused terminal in a tab.
    /// Forwards to `TabModel.startObserving()` so the per-tab subscription is
    /// owned by the tab model itself.
    func setupTitleObservation(at tabIndex: Int, preserveExistingTitle: Bool = false) {
        guard tabIndex < terminals.count else { return }
        terminals[tabIndex].startObserving(preserveExistingTitle: preserveExistingTitle)
    }
}
