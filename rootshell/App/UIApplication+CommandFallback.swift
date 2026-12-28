//
//  UIApplication+CommandFallback.swift
//  rootshell
//
//  Fallback command routing when TerminalView is not in the responder chain
//  (e.g., when all tabs are closed on iPad or Mac Catalyst)
//

import UIKit
import os

/// App shortcuts whose destination can switch while a VNC pane is focused.
/// A notification marker lets MainView route the chord exclusively to VNC;
/// otherwise rootshell performs its normal action.
enum VNCReservedKeyboardShortcut: String, Sendable {
    case toggleTabSwitcher
    case openSettings
    case previousTab
    case nextTab

    static let notificationUserInfoKey = "vncReservedKeyboardShortcut"

    /// Only the four physical default chords can be routed to VNC. If the user
    /// remaps one of these app actions, the custom shortcut remains app-only.
    var notificationSender: Any? {
        guard KeybindManager.shared.sequence(for: action) == expectedSequence else { return nil }
        return self
    }

    private var action: KeybindAction {
        switch self {
        case .toggleTabSwitcher: .toggle_tab_switcher
        case .openSettings: .open_settings
        case .previousTab: .previous_tab
        case .nextTab: .next_tab
        }
    }

    private var expectedSequence: KeySequence {
        switch self {
        case .toggleTabSwitcher:
            KeySequence(key: .backslash, modifiers: [.command, .shift])
        case .openSettings:
            KeySequence(key: .comma, modifiers: [.command])
        case .previousTab:
            KeySequence(key: .leftBrace, modifiers: [.command])
        case .nextTab:
            KeySequence(key: .rightBrace, modifiers: [.command])
        }
    }
}

extension UIApplication {

    /// Menu tracking on iPadOS 27 can leave the nil-target responder walk
    /// without a handler, even for selectors implemented by UIApplication.
    /// Keep first responders (including HUDs) first, then target the app
    /// explicitly. Never retry an action that the responder chain consumed.
    @discardableResult
    func sendMenuAction(_ action: Selector, from sender: Any? = nil) -> Bool {
        if sendAction(action, to: nil, from: sender, for: nil) { return true }
        guard responds(to: action) else { return false }
        return sendAction(action, to: self, from: sender, for: nil)
    }

    @MainActor
    private func ghostty_postNotification(_ name: Notification.Name, userInfo: [String: Any] = [:]) {
        // App-wide chords arrive here when TerminalView is out of the responder
        // chain, so its `pressesBegan` hook never sees them.
        noteAlwaysOnDisplayInteraction()

        var info = userInfo
        if let sceneID = ghostty_activeWindowSceneSessionID() {
            info[GhosttyCommandRouting.windowSceneSessionIDKey] = sceneID
        }
        NotificationCenter.default.post(name: name, object: nil, userInfo: info.isEmpty ? nil : info)
    }

    @MainActor
    private func ghostty_activeWindowSceneSessionID() -> String? {
        let windowScenes = connectedScenes.compactMap { $0 as? UIWindowScene }
        #if targetEnvironment(macCatalyst)
        // With Settings in front, commands act on the terminal window behind
        // it: the one that was key last.
        let scenes = windowScenes.filter { !SettingsWindowController.shared.owns($0) }
        if scenes.count != windowScenes.count,
           let recent = WindowFocusRegistry.shared.mostRecentKeySceneSessionId(),
           scenes.contains(where: { $0.session.persistentIdentifier == recent }) {
            return recent
        }
        #else
        let scenes = windowScenes
        #endif
        if let activeSceneId = WindowFocusRegistry.shared.activeSceneSessionId() {
            if scenes.contains(where: { $0.session.persistentIdentifier == activeSceneId }) {
                return activeSceneId
            } else {
                WindowFocusRegistry.shared.remove(sceneSessionId: activeSceneId)
            }
        }
        if let keyScene = scenes.first(where: { scene in
            scene.windows.contains { $0.isKeyWindow }
        }) {
            return keyScene.session.persistentIdentifier
        }
        return scenes.first { scene in
            scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
        }?.session.persistentIdentifier
    }

    @objc func menuToggleQuickSettings(_ sender: Any?) {
        ghostty_postNotification(.toggleQuickSettings)
    }

    @objc func menuOpenInFolder(_ sender: Any?) {
        ghostty_postNotification(.openInFolder)
    }

    @objc func menuToggleFileManager(_ sender: Any?) {
        ghostty_postNotification(.toggleFileManager)
    }

    @objc func menuToggleIPLookup(_ sender: Any?) {
        ghostty_postNotification(.toggleIPLookup)
    }

    @objc func menuToggleHTTPCapture(_ sender: Any?) {
        ghostty_postNotification(.toggleHTTPCapture)
    }

    #if targetEnvironment(macCatalyst)
    /// From the Settings window: show the panel in the terminal window behind
    /// it, and bring that window forward.
    @objc func menuOpenHTTPCapture(_ sender: Any?) {
        ghostty_postNotification(.toggleHTTPCapture, userInfo: [GhosttyCommandRouting.opensOnlyKey: true])
        let target = ghostty_activeWindowSceneSessionID()
        let scene = connectedScenes.first { $0.session.persistentIdentifier == target } as? UIWindowScene
        CatalystSceneDelegate.activateMainWindowForExternalEvent(scene: scene)
    }
    #endif

    @objc func menuToggleAgentInbox(_ sender: Any?) {
        ghostty_postNotification(.toggleAgentInbox)
    }

    @objc func menuToggleGitDiff(_ sender: Any?) {
        ghostty_postNotification(.toggleGitDiff)
    }

    @objc func menuToggleImageGallery(_ sender: Any?) {
        ghostty_postNotification(.toggleImageGallery)
    }

    @objc func menuToggleThemePicker(_ sender: Any?) {
        ghostty_postNotification(.toggleThemePicker)
    }

    @objc func menuToggleFullScreen(_ sender: Any?) {
        ghostty_postNotification(.toggleFullScreen)
    }

    // These actions need the selected pane even when it isn't first responder.
    // MainView resolves it inside the scene targeted by ghostty_postNotification.
    private func ghostty_postPaneCommand(_ command: GhosttyCommandRouting.PaneCommand) {
        ghostty_postNotification(GhosttyCommandRouting.paneCommandNotification,
                                 userInfo: [GhosttyCommandRouting.paneCommandKey: command])
    }

    @objc func menuClearScreen(_ sender: Any?) {
        ghostty_postPaneCommand(.clearScreen)
    }

    @objc func menuScrollPageUp(_ sender: Any?) {
        ghostty_postPaneCommand(.scrollPageUp)
    }

    @objc func menuScrollPageDown(_ sender: Any?) {
        ghostty_postPaneCommand(.scrollPageDown)
    }

    @objc func menuScrollToTop(_ sender: Any?) {
        ghostty_postPaneCommand(.scrollToTop)
    }

    @objc func menuScrollToBottom(_ sender: Any?) {
        ghostty_postPaneCommand(.scrollToBottom)
    }

    @objc func menuToggleCompose(_ sender: Any?) {
        ghostty_postPaneCommand(.toggleCompose)
    }

    @objc func menuToggleMouseCapture(_ sender: Any?) {
        ghostty_postPaneCommand(.toggleMouseCapture)
    }

    @objc func menuCycleInputSource(_ sender: Any?) {
        ghostty_postPaneCommand(.cycleInputSource)
    }

    // MARK: - Menu Actions (SwiftUI Commands)

    /// Only MainView observes the new-tab and new-window notifications, so with
    /// every window closed on Mac Catalyst nothing would answer them. Open a
    /// window directly instead. The Standalone visor counts only while it's
    /// shown: a tab added to the hidden visor would be invisible.
    @MainActor
    private func ghostty_openWindowIfNoneVisible(
        reopening: Bool = false,
        initialContent: AppIntentCoordinator.IntentRequest? = nil
    ) -> Bool {
        #if targetEnvironment(macCatalyst)
        let hasWindow = connectedScenes.contains { scene in
            guard scene is UIWindowScene, !SettingsWindowController.shared.owns(scene) else { return false }
            if CatalystSceneDelegate.isVisorScene(scene) {
                #if STANDALONE
                return VisorController.shared.isVisible
                #else
                return false
                #endif
            }
            return scene.activationState != .background && scene.activationState != .unattached
        }
        guard !hasWindow else { return false }
        if let initialContent {
            AppIntentCoordinator.shared.requestNewWindow(for: initialContent)
            return true
        }
        let request = reopening ? ClosedLocalTabs.shared.requestWindow() : nil
        requestSceneSessionActivation(nil, userActivity: nil, options: nil) { error in
            if let request { ClosedLocalTabs.shared.cancelWindowRequest(request) }
            Ghostty.logger.error("Failed to create new window: \(error.localizedDescription)")
        }
        return true
        #else
        return false
        #endif
    }

    #if targetEnvironment(macCatalyst)
    @objc func menuReopenClosedTab(_ sender: Any?) {
        guard ClosedLocalTabs.shared.canReopen else { return }
        if ghostty_openWindowIfNoneVisible(reopening: true) { return }
        ghostty_postNotification(.reopenClosedTab)
    }
    #endif

    @objc func menuCreateLocalShell(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible() { return }
        ghostty_postNotification(.createLocalShell)
    }

    @objc func menuNewTab(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible() { return }
        ghostty_postNotification(.newTab)
    }

    @objc func menuNewBrowserTab(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible() { return }
        ghostty_postNotification(.newBrowserPage, userInfo: [BrowserPageRequest.userInfoKey: BrowserPageRequest(kind: .tab)])
    }

    @objc func menuNewPrivateBrowserTab(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible() { return }
        ghostty_postNotification(.newBrowserPage, userInfo: [BrowserPageRequest.userInfoKey: BrowserPageRequest(kind: .privateTab)])
    }

    @objc func menuNewFloatingBrowser(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible() { return }
        ghostty_postNotification(.newBrowserPage, userInfo: [BrowserPageRequest.userInfoKey: BrowserPageRequest(kind: .floating)])
    }

    @objc func menuNewWindow(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible() { return }
        ghostty_postNotification(.newWindow)
    }

    @objc func menuDuplicateTabWithSSH(_ sender: Any?) {
        ghostty_postNotification(.duplicateTabWithSSH)
    }

    @objc func menuSplitRight(_ sender: Any?) {
        ghostty_postNotification(.createSplit, userInfo: ["direction": "right"])
    }

    @objc func menuSplitDown(_ sender: Any?) {
        ghostty_postNotification(.createSplit, userInfo: ["direction": "down"])
    }

    @objc func menuNavigateSplitLeft(_ sender: Any?) {
        ghostty_postNotification(.navigateSplit, userInfo: ["direction": "left"])
    }

    @objc func menuNavigateSplitRight(_ sender: Any?) {
        ghostty_postNotification(.navigateSplit, userInfo: ["direction": "right"])
    }

    @objc func menuNavigateSplitUp(_ sender: Any?) {
        ghostty_postNotification(.navigateSplit, userInfo: ["direction": "up"])
    }

    @objc func menuNavigateSplitDown(_ sender: Any?) {
        ghostty_postNotification(.navigateSplit, userInfo: ["direction": "down"])
    }

    @objc func menuCloseSplit(_ sender: Any?) {
        ghostty_postNotification(
            .closeSplit,
            userInfo: [GhosttyCommandRouting.userInitiatedCloseSplitKey: true]
        )
    }

    @objc func menuToggleSplitZoom(_ sender: Any?) {
        ghostty_postNotification(.toggleSplitZoom)
    }

    @objc func menuEqualizeSplits(_ sender: Any?) {
        ghostty_postNotification(.equalizeSplits)
    }

    @objc func menuChoosePaneToZoom(_ sender: Any?) {
        ghostty_postNotification(.choosePaneToZoom)
    }

    @objc func menuChoosePaneToSwap(_ sender: Any?) {
        ghostty_postNotification(.choosePaneToSwap)
    }

    @objc func menuOpenSettings(_ sender: Any?) {
        #if targetEnvironment(macCatalyst)
        // Nothing to route through: Settings is already in front, or no
        // terminal window is open to take the notification.
        let target = ghostty_activeWindowSceneSessionID()
        if SettingsWindowController.shared.isKey
            || target.map(WindowFocusRegistry.shared.hasMainView(in:)) != true {
            SettingsWindowController.shared.show()
            return
        }
        #endif
        ghostty_postNotification(
            .openSettings,
            userInfo: reservedVNCShortcutUserInfo(from: sender)
        )
    }

    @objc func menuBrowseHosts(_ sender: Any?) {
        ghostty_postNotification(.browseHosts)
    }

    @objc func menuBrowseProfiles(_ sender: Any?) {
        if ghostty_openWindowIfNoneVisible(initialContent: .browseProfiles) { return }
        ghostty_postNotification(.browseProfiles)
    }

    @objc func menuToggleAIAgent(_ sender: Any?) {
        ghostty_postNotification(.toggleAIAgent)
    }

    @objc func menuToggleVoiceAgent(_ sender: Any?) {
        ghostty_postNotification(.toggleVoiceAgent)
    }

    @objc func menuToggleDictation(_ sender: Any?) {
        ghostty_postNotification(.toggleDictation)
    }

    @objc func menuToggleTabBar(_ sender: Any?) {
        ghostty_postNotification(.toggleTabBar)
    }

    @objc func menuToggleGroupMode(_ sender: Any?) {
        ghostty_postNotification(.toggleGroupMode)
    }

    @objc func menuToggleTabExpose(_ sender: Any?) {
        ghostty_postNotification(.toggleTabExpose)
    }

    @objc func menuPreviousGroup(_ sender: Any?) {
        ghostty_postNotification(.previousGroup)
    }

    @objc func menuNextGroup(_ sender: Any?) {
        ghostty_postNotification(.nextGroup)
    }

    @objc func menuToggleTabSwitcher(_ sender: Any?) {
        // Critical for the tab sidebar's toggle-to-dismiss: presenting the
        // sidebar resigns the terminal's first responder, so the terminal's
        // own UIKeyCommand/menu handler is out of the responder chain for
        // the second press; sendAction(to: nil) lands here instead.
        ghostty_postNotification(
            .showTabSwitcher,
            userInfo: reservedVNCShortcutUserInfo(from: sender)
        )
    }

    @objc func menuToggleTransparency(_ sender: Any?) {
        ghostty_postNotification(.toggleTransparency)
    }

    @objc func menuToggleTitleBar(_ sender: Any?) {
        ghostty_postNotification(.toggleTitleBar)
    }

    @objc func menuToggleAutoRedact(_ sender: Any?) {
        ghostty_postNotification(.toggleAutoRedact)
    }

    @objc func menuToggleClipboardManager(_ sender: Any?) {
        ghostty_postNotification(.toggleClipboardManager)
    }

    @objc func menuToggleBackgroundEffect(_ sender: Any?) {
        ghostty_postNotification(.toggleBackgroundEffect)
    }

    /// Responder-chain fallback for the Brightness Boost command. A focused
    /// terminal consumes the same selector itself; VNC's SwiftUI-hosted input
    /// responder falls through here so MainView can target its focused pane.
    @objc func menuBrightnessBoost(_ sender: Any?) {
        ghostty_postNotification(.toggleBrightnessBoostHUD)
    }

    @objc func menuPreviousTab(_ sender: Any?) {
        ghostty_postNotification(
            .previousTab,
            userInfo: reservedVNCShortcutUserInfo(from: sender)
        )
    }

    @objc func menuNextTab(_ sender: Any?) {
        ghostty_postNotification(
            .nextTab,
            userInfo: reservedVNCShortcutUserInfo(from: sender)
        )
    }

    private func reservedVNCShortcutUserInfo(from sender: Any?) -> [String: Any] {
        guard let shortcut = sender as? VNCReservedKeyboardShortcut else { return [:] }
        return [VNCReservedKeyboardShortcut.notificationUserInfoKey: shortcut.rawValue]
    }

    @objc func menuShowTmuxSessions(_ sender: Any?) {
        ghostty_postNotification(.showTmuxSessions)
    }

    @objc func menuDiscoverSessions(_ sender: Any?) {
        ghostty_postNotification(.discoverSessions)
    }

    @objc func menuDetachSession(_ sender: Any?) {
        ghostty_postNotification(.detachSession)
    }

    @objc func menuDetachOtherClients(_ sender: Any?) {
        ghostty_postNotification(.detachOtherClients)
    }

    @objc func menuSelectTab1(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 1])
    }

    @objc func menuSelectTab2(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 2])
    }

    @objc func menuSelectTab3(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 3])
    }

    @objc func menuSelectTab4(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 4])
    }

    @objc func menuSelectTab5(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 5])
    }

    @objc func menuSelectTab6(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 6])
    }

    @objc func menuSelectTab7(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 7])
    }

    @objc func menuSelectTab8(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 8])
    }

    @objc func menuSelectTab9(_ sender: Any?) {
        ghostty_postNotification(.selectTab, userInfo: ["tabIndex": 9])
    }

    // MARK: - Non-Menu Commands

    @objc func increaseFontSize(_ sender: Any?) {
        ghostty_postNotification(.increaseFontSize)
    }

    @objc func decreaseFontSize(_ sender: Any?) {
        ghostty_postNotification(.decreaseFontSize)
    }

    @objc func resetFontSizeToDefault(_ sender: Any?) {
        ghostty_postNotification(.resetFontSize)
    }

    @objc func findInTerminal(_ sender: Any?) {
        ghostty_postNotification(.startSearch)
    }
}
