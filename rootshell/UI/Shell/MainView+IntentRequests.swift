//
//  MainView+IntentRequests.swift
//  rootshell
//
//  Consumes requests deposited by AppIntentCoordinator (Shortcuts actions
//  and ssh:///mosh:// URL opens) and routes each to the existing handler.
//

import SwiftUI
import UIKit
import os

extension MainView {

    /// Drains AppIntentCoordinator requests into tabs. Safe to call on every
    /// .appIntentRequestReceived and from the handleOnAppear cold-start
    /// sweep: the buffer is consume-once, so only the first window to claim
    /// acts. With multiple windows, non-key windows defer briefly so the key
    /// window wins; if no window is key (cold-start foregrounding), the
    /// deferred pass still claims — a request is never dropped.
    func consumePendingIntentRequests(retriesRemaining: Int = 20) {
        // A request claimed here would open its tab off-screen; the visor's
        // terminal comes from VisorController alone.
        guard !isVisorWindow else { return }
        guard AppIntentCoordinator.shared.hasPending(forScene: windowSceneSessionID) else { return }
        // Saved tabs come first; the post-restore adopt claims this request.
        guard !restorationInFlight else {
            Ghostty.logger.info("[urlopen] deferred until restore completes window=\(windowId, privacy: .public)")
            return
        }

        // A request targeted at this scene is ours regardless of key state.
        if AppIntentCoordinator.shared.hasTargetedPending(forScene: windowSceneSessionID) {
            dispatchIntentRequests(retriesRemaining: retriesRemaining)
            return
        }

        // The hidden visor scene stays connected once summoned. Counting it
        // would push a lone visible window into the deferred branch below and
        // let the visor race it for the request.
        let connected = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        #if targetEnvironment(macCatalyst)
        let windowScenes = connected.filter { !CatalystSceneDelegate.isAuxiliaryScene($0) }
        #else
        let windowScenes = connected
        #endif
        if windowScenes.count > 1 && !windowIsKeyWindow {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard AppIntentCoordinator.shared.hasPending(forScene: windowSceneSessionID) else { return }
                dispatchIntentRequests(retriesRemaining: retriesRemaining)
            }
            return
        }

        dispatchIntentRequests(retriesRemaining: retriesRemaining)
    }

    private func dispatchIntentRequests(retriesRemaining: Int) {
        // On cold start Ghostty may still be initializing, and
        // openTerminalTab drops tab requests until ghosttyApp.app exists.
        // Hold the requests and retry briefly instead of losing them.
        guard ghosttyApp.app != nil else {
            guard retriesRemaining > 0 else {
                Ghostty.logger.error("Giving up on intent request: Ghostty never initialized")
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                dispatchIntentRequests(retriesRemaining: retriesRemaining - 1)
            }
            return
        }

        let claimed = AppIntentCoordinator.shared.consume(forScene: windowSceneSessionID)
        guard !claimed.isEmpty else { return }
        #if targetEnvironment(macCatalyst)
        let helperRunning = HelperConnection.shared.isKnownRunning
        #else
        let helperRunning = false
        #endif
        Ghostty.logger.info("[urlopen] claim window=\(windowId, privacy: .public) scene=\(windowSceneSessionID ?? "-", privacy: .public) key=\(windowIsKeyWindow) count=\(claimed.count) helper=\(helperRunning) \(AppIntentCoordinator.sceneSnapshot(), privacy: .public)")
        dispatchClaimedIntentRequests(claimed)
    }

    /// Catalyst empty-window bring-up: a request deposited before this window
    /// appeared is this window's content, so it becomes the FIRST tab instead
    /// of a default shell followed by a second one. Claim and dispatch are one
    /// MainActor step; `false` means nothing was pending and the caller must
    /// fall back to its default shell.
    @discardableResult
    func adoptPendingIntentRequestsAsFirstContent() -> Bool {
        guard !isVisorWindow, AppIntentCoordinator.shared.hasPending(forScene: windowSceneSessionID) else { return false }
        let requests = AppIntentCoordinator.shared.consume(forScene: windowSceneSessionID)
        guard !requests.isEmpty else { return false }
        Ghostty.logger.info("[urlopen] adopt-as-first window=\(windowId, privacy: .public) count=\(requests.count)")
        dispatchClaimedIntentRequests(requests)
        return true
    }

    /// Routes already-claimed requests (AppleScript `create window` hands a
    /// fresh window its staged requests this way). Same Ghostty-init retry
    /// as the buffered path.
    func dispatchClaimedIntentRequests(_ requests: [AppIntentCoordinator.IntentRequest], retriesRemaining: Int = 20) {
        guard !requests.isEmpty else { return }
        guard ghosttyApp.app != nil else {
            guard retriesRemaining > 0 else {
                Ghostty.logger.error("Giving up on intent request: Ghostty never initialized")
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                dispatchClaimedIntentRequests(requests, retriesRemaining: retriesRemaining - 1)
            }
            return
        }

        for request in requests {
            switch request {
            case .browseProfiles:
                connectionSidebarInitialTab = .profiles
                showConnectionSidebar = true
            case .openConnection(let config, let profileID, let password):
                switch config {
                case .browser(let browser):
                    openBrowserPage(config: browser, placement: .tab)
                case .vnc(let vnc):
                    createVNCTab(with: vnc, sourceProfileID: profileID, passwordHandoff: password)
                case .kvm(let kvm):
                    createKVMTab(with: kvm, sourceProfileID: profileID, passwordHandoff: password)
                default:
                    openConnectionTab(config, sourceProfileID: profileID)
                }
            case .openProfile(let profileRequest):
                handleProfileIntent(profileRequest)
            case .openLocalShell(let directory, let command):
                Ghostty.logger.info("[urlopen] dispatch window=\(windowId, privacy: .public) dir=\(directory ?? "-", privacy: .private)")
                createLocalShellTab(intentDirectory: directory, startupCommand: command)
            case .openSSH(let components):
                handleSSHURL(components)
            case .openMosh(let components):
                handleMoshURL(components)
            case .openRex(let endpoint):
                connectRex(endpoint: endpoint)
            }
        }
        replacePlaceholderShellIfFresh()
    }

    /// Remembers the default shell a fresh window just opened.
    func markPlaceholderShell() {
        guard terminals.count == 1, let tab = terminals.first else { return }
        placeholderShell = (tab.id, Date())
    }

    /// The window was spawned for an external event and its default shell
    /// is a placeholder: once the requested tab exists, drop the shell.
    private func replacePlaceholderShellIfFresh() {
        defer { placeholderShell = nil }
        guard let placeholderShell,
              Date().timeIntervalSince(placeholderShell.createdAt) < 2,
              terminals.count > 1,
              let index = terminals.firstIndex(where: { $0.id == placeholderShell.tabID }) else { return }
        Ghostty.logger.info("[urlopen] replacing placeholder shell window=\(windowId, privacy: .public)")
        closeTab(at: index)
    }

    private var regularConnectedWindowScenes: [UIWindowScene] {
        let connected = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        #if targetEnvironment(macCatalyst)
        return connected.filter { !CatalystSceneDelegate.isAuxiliaryScene($0) }
        #else
        return connected
        #endif
    }

    private var currentRegularWindowScene: UIWindowScene? {
        guard !isVisorWindow else { return nil }
        let scenes = regularConnectedWindowScenes
        if let id = windowSceneSessionID {
            return scenes.first { $0.session.persistentIdentifier == id }
        }
        return scenes.count == 1 ? scenes.first : nil
    }

    private func sceneHasFocus(_ scene: UIWindowScene) -> Bool {
        #if targetEnvironment(macCatalyst)
        if let keyState = WindowAccessor.keyState(forSceneSessionId: scene.session.persistentIdentifier) {
            return keyState
        }
        return scene.windows.contains {
            $0.windowLevel == .normal && !$0.isHidden && $0.rootViewController != nil && $0.isKeyWindow
        }
        #else
        // Match `MainViewWindowSceneReporter` and `KeyboardTracker`: on iPadOS 26+
        // `isKeyWindow` stays true on unfocused foreground scenes, and system windows
        // (`UITextEffectsWindow`) report `.active` even when the app window is unfocused.
        return scene.windows.contains {
            $0.windowLevel == .normal && !$0.isHidden && $0.rootViewController != nil
                && $0.traitCollection.activeAppearance == .active
        }
        #endif
    }

    private func isEligibleToClaimModalRequest(allowNonKeyFallback: Bool) -> Bool {
        guard let scene = currentRegularWindowScene,
              scene.activationState == .foregroundActive else {
            return false
        }
        let activeScenes = regularConnectedWindowScenes.filter {
            $0.activationState == .foregroundActive
        }
        if activeScenes.count <= 1 { return true }
        if sceneHasFocus(scene) {
            return true
        }
        guard allowNonKeyFallback else { return false }
        let anotherActiveSceneHasFocus = activeScenes.contains {
            $0 !== scene && sceneHasFocus($0)
        }
        return !anotherActiveSceneHasFocus
    }

    func consumePendingModalIntentRequests() {
        #if !CHINA_BUILD
        consumePendingVPNIntent()
        #endif
        consumePendingTransferOffer()
    }

    #if !CHINA_BUILD
    func consumePendingVPNIntent() {
        guard !isVisorWindow, AppIntentCoordinator.shared.hasPendingVPNNavigation else { return }
        if isEligibleToClaimModalRequest(allowNonKeyFallback: false) {
            guard AppIntentCoordinator.shared.consumeVPNNavigation() else { return }
            requestSettingsPresentation(destination: .vpn)
            return
        }
        guard currentRegularWindowScene?.activationState == .foregroundActive else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard AppIntentCoordinator.shared.hasPendingVPNNavigation,
                  isEligibleToClaimModalRequest(allowNonKeyFallback: true),
                  AppIntentCoordinator.shared.consumeVPNNavigation() else { return }
            requestSettingsPresentation(destination: .vpn)
        }
    }
    #endif

    func consumePendingTransferOffer() {
        guard !isVisorWindow, AppIntentCoordinator.shared.hasPendingTransferOffer else { return }
        if isEligibleToClaimModalRequest(allowNonKeyFallback: false) {
            guard let offer = AppIntentCoordinator.shared.consumeTransferOffer() else { return }
            presentIncomingTransferOffer(offer)
            return
        }
        guard currentRegularWindowScene?.activationState == .foregroundActive else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard AppIntentCoordinator.shared.hasPendingTransferOffer,
                  isEligibleToClaimModalRequest(allowNonKeyFallback: true),
                  let offer = AppIntentCoordinator.shared.consumeTransferOffer() else { return }
            presentIncomingTransferOffer(offer)
        }
    }

    /// Matches `SettingsSheetModifier` and `ConnectionSidebarModifier`, which present
    /// as UIKit sheets on phone idiom (including unfolded Duo) and visionOS.
    private var modalPanelsPresentAsSheets: Bool {
        #if os(visionOS)
        return true
        #else
        return UIDevice.current.userInterfaceIdiom == .phone
        #endif
    }

    private var hasPresentedViewControllerInScene: Bool {
        guard let scene = currentRegularWindowScene else { return false }
        return scene.windows.contains { $0.rootViewController?.presentedViewController != nil }
    }

    private func presentIncomingTransferOffer(_ offer: TrzszTransferReceiver.Offer) {
        if modalPanelsPresentAsSheets
            && (showSettings || showConnectionSidebar || pendingTransferOfferAfterDismiss != nil) {
            let awaitingDismiss = pendingTransferOfferAfterDismiss != nil
            pendingTransferOfferAfterDismiss = offer
            showSettings = false
            showConnectionSidebar = false
            guard !awaitingDismiss else { return }
            // If the flag flipped true -> false before UIKit mounted a sheet controller,
            // `onDismiss` won't fire; flush once no sheet controller is up.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard pendingTransferOfferAfterDismiss != nil,
                      !hasPresentedViewControllerInScene else { return }
                flushPendingTransferOffer()
            }
        } else {
            trzszTransferIncomingOffer = offer
        }
    }

    func flushPendingTransferOffer() {
        guard !showSettings, !showConnectionSidebar,
              let offer = pendingTransferOfferAfterDismiss else { return }
        pendingTransferOfferAfterDismiss = nil
        trzszTransferIncomingOffer = offer
    }
}
