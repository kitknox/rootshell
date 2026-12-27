//
//  MainView+TabManagement.swift
//  rootshell
//
//  Tab creation, closing, and reordering for MainView.
//  Extracted for build parallelization.
//

import SwiftUI
import GhosttyKit
import os

// MARK: - Tab Management

extension MainView {

    #if targetEnvironment(macCatalyst)
    #if STANDALONE
    @MainActor
    func ensureVisorHasTerminal() async -> Bool {
        guard windowId == "visor" else { return !terminals.isEmpty }
        guard terminals.isEmpty else { return true }
        guard await waitForGhosttyAppReadyForVisor() else { return false }

        let isAvailable = await HelperConnection.shared.ensureHelperRunning()
        guard terminals.isEmpty else { return true }

        let pendingState = WindowStateManager.shared.getPendingStateExactly(forWindowId: "visor")
        initializeTabSidebar(from: pendingState)
        if let savedState = pendingState {
            RestorationHealthTracker.shared.markRestorationStarted()
            Ghostty.logger.info("Restoring visor window state: \(savedState.tabs.count) tabs")
            restoreWindowState(savedState)
            if !terminals.isEmpty { return true }
            // No usable saved endpoint. Fall through to the same synchronous
            // first-summon path as a visor with no saved state.
        }

        if isAvailable {
            Ghostty.logger.info("Helper is running, creating visor local shell")
            createLocalShellTabInternal()
            return !terminals.isEmpty
        } else {
            Ghostty.logger.info("Helper not available, showing visor connection sheet")
            addNewTab()
            return false
        }
    }

    @MainActor
    private func waitForGhosttyAppReadyForVisor() async -> Bool {
        if ghosttyApp.readiness == .ready, ghosttyApp.app != nil { return true }
        if ghosttyApp.readiness == .error { return false }
        guard ghosttyApp.readiness == .loading else { return false }

        return await withCheckedContinuation { continuation in
            visorReadinessContinuations.append(continuation)
        }
    }

    @MainActor
    func handleVisorGhosttyReadinessChange(_ readiness: Ghostty.App.Readiness) {
        guard windowId == "visor", readiness != .loading else { return }
        resumeVisorReadinessWaiters(returning: readiness == .ready && ghosttyApp.app != nil)
    }

    @MainActor
    func cancelVisorReadinessWaiters() {
        resumeVisorReadinessWaiters(returning: false)
    }

    @MainActor
    private func resumeVisorReadinessWaiters(returning isReady: Bool) {
        let continuations = visorReadinessContinuations
        visorReadinessContinuations.removeAll()
        for continuation in continuations {
            continuation.resume(returning: isReady)
        }
    }
    #endif

    /// Check if the local shell helper is running and create appropriate initial tab
    /// - If helper is active (or can be launched): create local shell tab directly
    /// - If helper is not available: show connection sheet as fallback
    func checkHelperAndCreateInitialTab() {
        Task {
            // Use ensureHelperRunning to auto-launch helper if non-sandboxed
            let isAvailable = await HelperConnection.shared.ensureHelperRunning()

            await MainActor.run {
                guard self.terminals.isEmpty else { return }

                if isAvailable {
                    // Helper is active - create local shell directly
                    Ghostty.logger.info("Helper is running, creating local shell on launch")
                    self.createLocalShellTab()
                    self.markPlaceholderShell()
                } else {
                    // Helper not available - show connection sheet
                    Ghostty.logger.info("Helper not available, showing connection sheet on launch")
                    self.addNewTab()
                }
            }
        }
    }
    #endif

    func addNewTab() {
        // Dismiss settings sidebar if open (mutual exclusion)
        if showSettings { showSettings = false }
        // Show connection sidebar
        connectionSidebarInitialTab = .lastUsed
        showConnectionSidebar = true
    }

    // MARK: - Tab/Split Factory

    /// Shared construction prefix for every terminal-creation site (tabs,
    /// splits, reconnect): build the view, attach profile/window metadata,
    /// and mark it logically focused BEFORE it joins the view hierarchy
    /// (prevents focus races during view lifecycle / first launch).
    /// `app` is passed in rather than guarded here so each caller keeps its
    /// own guard/log ordering (split creators guard app before the
    /// focused-terminal resolution side effect; reconnectTab guards silently).
    private func makeConnectedTerminalView(
        app: ghostty_app_t,
        config: ConnectionConfig,
        sourceProfileID: UUID? = nil
    ) -> Ghostty.TerminalView {
        let terminalView = Ghostty.TerminalView(app, ghosttyApp: ghosttyApp, connectionConfig: config, windowId: windowId)
        terminalView.sourceProfileID = sourceProfileID
        terminalView.setWindowActive(isWindowFocused)
        wireWindowScopedCallbacks(on: terminalView)
        terminalView.isLogicallyFocused = true
        return terminalView
    }

    /// Shared tab-creation tail: wrap the view in a TerminalTab, insert it
    /// after the current tab, and select/focus it.
    ///
    /// `title` is an explicit parameter and must NOT be derived from
    /// `ConnectionConfig.displayName` — for roam protocols (Mosh/Trzsz) that
    /// string is prefixed with "roam "; tab titles use the plain
    /// `sshConfig.displayName`.
    private func openTerminalTab(
        config: ConnectionConfig,
        title: String,
        sourceProfileID: UUID? = nil,
        suppressesTabBarAnimation: Bool = false,
        pendingFileToOpen: String? = nil,
        pendingEditorCommand: String? = nil,
        startupCommand: String? = nil
    ) {
        guard let app = ghosttyApp.app else {
            Ghostty.logger.error("Cannot create tab: Ghostty app not initialized")
            return
        }

        let terminalView = makeConnectedTerminalView(
            app: app,
            config: config,
            sourceProfileID: sourceProfileID
        )
        terminalView.pendingFileToOpen = pendingFileToOpen
        terminalView.pendingEditorCommand = pendingEditorCommand
        terminalView.pendingStartupCommand = startupCommand

        insertPaneAsTab(
            terminalView,
            title: title,
            suppressesTabBarAnimation: suppressesTabBarAnimation,
            profileThemeSourceID: sourceProfileID
        )
    }

    /// Pane-typed tab insertion core shared by every creation path: wrap the
    /// pane in a tab, stamp `containingTabID`, insert after the current tab,
    /// select it, wire title observation, and focus the pane. Callers are
    /// responsible for pre-insertion pane setup (window-active stamping,
    /// `isLogicallyFocused`, callbacks) — see `makeConnectedTerminalView`.
    /// Non-terminal panes (VNC) call this directly with their own factory.
    func insertPaneAsTab(
        _ pane: SplitPaneView,
        title: String,
        suppressesTabBarAnimation: Bool = false,
        profileThemeSourceID: UUID? = nil
    ) {
        let newTab = TerminalTab(paneView: pane, title: title, windowId: windowId)
        pane.containingTabID = newTab.id
        applyProfileTheme(profileID: profileThemeSourceID, tabID: newTab.id)

        // Insert tab after current tab (not at end)
        let insertionIndex = min(selectedTabIndex + 1, terminals.count)

        if suppressesTabBarAnimation {
            // Insert + select the new tab WITHOUT animation. Otherwise the tab
            // bar's structural appearance (the selected tab's Liquid Glass springs
            // in over ~0.4s) re-evaluates the expensive tab-bar body once per
            // animation frame — visible as the "one-time bounce on open" pulse and
            // a burst of MainActor work right when the window is opening. Instant
            // insertion collapses that storm to a single render.
            var tabCreationTxn = Transaction()
            tabCreationTxn.disablesAnimations = true
            withTransaction(tabCreationTxn) {
                terminals.insert(newTab, at: insertionIndex)
                selectedTabIndex = insertionIndex
            }

            // Request the scrolling tab bar scroll to the newly inserted tab
            // (covers the rightmost-add case where neither `terminals.count` nor
            // `selectedTabIndex` change observation reliably scrolls in time).
            tabsModel.pendingScrollToTabID = newTab.id

            // Set up title observation to sync terminal title changes to tab title
            setupTitleObservation(at: insertionIndex)
        } else {
            terminals.insert(newTab, at: insertionIndex)
            // Request the scrolling tab bar scroll to the newly inserted tab
            // (covers the rightmost-add case where neither `terminals.count` nor
            // `selectedTabIndex` change observation reliably scrolls in time).
            tabsModel.pendingScrollToTabID = newTab.id

            // Set up title observation to sync terminal title changes to tab title
            setupTitleObservation(at: insertionIndex)

            // Select the new tab
            selectedTabIndex = insertionIndex
        }

        // Set focus to the new tab
        setFocusedPane(pane, inTab: insertionIndex)
    }

    /// Insert and focus a pane in the selected tab, falling back to a new tab
    /// when no target is available.
    ///
    /// `configFor` receives the resolved split target because local-shell
    /// splits inherit the target's working directory; other protocols ignore
    /// it and return a fixed config.
    private func openTerminalPane(
        placement: ConnectionPanePlacement,
        logLabel: String,
        sourceProfileID: UUID? = nil,
        startupCommand: String? = nil,
        configFor: @MainActor (SplitPaneView) -> ConnectionConfig,
        fallbackToTab: @MainActor () -> Void
    ) {
        guard terminals.indices.contains(selectedTabIndex) else {
            // No tab exists, create a new tab instead
            fallbackToTab()
            return
        }
        guard let app = ghosttyApp.app else {
            Ghostty.logger.error("Cannot create split: Ghostty app not initialized")
            return
        }

        // Get the focused pane or use the first one in the current tab
        var focusedPane = terminals[selectedTabIndex].focusedPane
        if focusedPane == nil, let firstPane = terminals[selectedTabIndex].splitTree.first {
            focusedPane = firstPane
            terminals[selectedTabIndex].focusedPane = firstPane
        }

        guard let targetPane = focusedPane else {
            // No pane to split from, create a new tab instead
            fallbackToTab()
            return
        }

        let newTerminalView = makeConnectedTerminalView(
            app: app,
            config: configFor(targetPane),
            sourceProfileID: sourceProfileID
        )

        newTerminalView.pendingStartupCommand = startupCommand

        insertConnectionPane(
            newTerminalView,
            at: targetPane,
            inTab: selectedTabIndex,
            placement: placement,
            logLabel: logLabel,
            profileThemeSourceID: sourceProfileID
        )
    }

    /// For both tiled and floating panes, stamp `containingTabID`, insert the
    /// pane into the tab's split tree at the target, and focus it. Same
    /// pre-insertion setup contract as `insertPaneAsTab`; non-terminal panes
    /// (VNC) call this directly with their own factory.
    func insertConnectionPane(
        _ pane: SplitPaneView,
        at targetPane: SplitPaneView,
        inTab tabIndex: Int,
        placement: ConnectionPanePlacement,
        logLabel: String,
        profileThemeSourceID: UUID? = nil
    ) {
        let tab = terminals[tabIndex]
        if tab.paneMove.isMerging {
            insertPaneAsTab(pane, title: pane.presentation.title, profileThemeSourceID: profileThemeSourceID)
            return
        }
        pane.containingTabID = tab.id

        do {
            switch placement {
            case .floating:
                LocalFloatingPanes.shared.addLayer(holding: pane, to: tab)
            case .split(let direction) where tab.isMultiplexerWindow && pane is any ConnectionPane:
                tab.splitTree = try tab.splitTree.insertingMultiplexerPane(pane, beside: targetPane, direction: direction)
            case .split(let direction):
                tab.splitTree = try tab.splitTree.insert(view: pane, at: targetPane, direction: direction)
            }

            applyProfileTheme(profileID: profileThemeSourceID, tabID: terminals[tabIndex].id)

            // Set focus immediately - Ghostty focus is independent of UIKit focus
            setFocusedPane(pane, inTab: tabIndex)
        } catch {
            Ghostty.logger.error("Failed to create \(logLabel) split: \(error)")
        }
    }

    /// Only explicit launches pass a profile ID here. Restore and pane moves
    /// retain their saved/user-selected tab override instead of reapplying it.
    private func applyProfileTheme(profileID: UUID?, tabID: UUID) {
        guard let profileID,
              let name = ConnectionProfileManager.shared.profile(for: profileID)?.themeName,
              ThemeManager.shared.themeInfo(for: name) != nil else { return }
        themeOverrideManager.setTabTheme(tabId: tabID, themeName: name)
    }

    // MARK: - Per-Protocol Creators

    func createSSHTab(with config: SSHConfig, sourceProfileID: UUID? = nil) {
        if focusLiveMuxAttachmentIfPresent(for: config) { return }
        openTerminalTab(config: .ssh(config), title: config.displayName, sourceProfileID: sourceProfileID)
    }

    func createMoshTab(with config: MoshConfig, sourceProfileID: UUID? = nil) {
        if focusLiveMuxAttachmentIfPresent(for: config.sshConfig) { return }
        openTerminalTab(config: .mosh(config), title: config.sshConfig.displayName, sourceProfileID: sourceProfileID)
    }

    func createMoshConnectionPane(with config: MoshConfig, placement: ConnectionPanePlacement, sourceProfileID: UUID? = nil) {
        openTerminalPane(
            placement: placement,
            logLabel: "Mosh",
            sourceProfileID: sourceProfileID,
            configFor: { _ in .mosh(config) },
            fallbackToTab: { self.createMoshTab(with: config, sourceProfileID: sourceProfileID) }
        )
    }

    func createTrzszTab(with config: TrzszConfig, sourceProfileID: UUID? = nil) {
        if focusLiveMuxAttachmentIfPresent(for: config.sshConfig) { return }
        openTerminalTab(config: .trzsz(config), title: config.sshConfig.displayName, sourceProfileID: sourceProfileID)
    }

    func createTrzszConnectionPane(with config: TrzszConfig, placement: ConnectionPanePlacement, sourceProfileID: UUID? = nil) {
        openTerminalPane(
            placement: placement,
            logLabel: "Trzsz",
            sourceProfileID: sourceProfileID,
            configFor: { _ in .trzsz(config) },
            fallbackToTab: { self.createTrzszTab(with: config, sourceProfileID: sourceProfileID) }
        )
    }

    /// Ensures ghostty-helper is available before running a local shell action on Catalyst
    /// Will auto-launch helper if running in non-sandboxed mode
    func performLocalShellAction(description: String, action: @escaping @MainActor () -> Void) {
#if targetEnvironment(macCatalyst)
        // Fast path: when the helper has already been confirmed running, run
        // the action synchronously instead of awaiting ensureHelperRunning()
        // on the (often congested) MainActor — the open-latency trace showed
        // that await costing 0.5–2s at window/tab open. Re-verify in the
        // background so a helper that has since died gets relaunched for the
        // session's own connect path.
        if HelperConnection.shared.isKnownRunning {
            action()
            // Re-verify the helper, but OFF the critical open path: this pings
            // the helper on the same MainActor/socket queue that the session's
            // createShell needs, so running it now would compete during shell
            // startup. A few seconds later is plenty to catch a died helper.
            Task(priority: .utility) {
                try? await Task.sleep(for: .seconds(3))
                if !(await HelperConnection.shared.ensureHelperRunning()) {
                    Ghostty.logger.warning("Local shell action (\(description)): helper re-verify failed")
                }
            }
            return
        }

        Task {
            let isAvailable = await HelperConnection.shared.ensureHelperRunning()
            await MainActor.run {
                if isAvailable {
                    action()
                } else {
                    Ghostty.logger.warning("Cannot \(description): ghostty-helper is not available")
                    alerts.showHelperMissingAlert = true
                }
            }
        }
#else
        action()
#endif
    }

    /// Global New Tab command; the legacy shortcut identifier remains stable.
    @MainActor
    func handleNewTabCommand() {
        guard pendingNewTabRequest == nil, unavailableNewTabRequest == nil else { return }
        let request = captureNewTabRequest()
        switch NewTabAction.current {
        case .localShell:
            createLocalShellTab(for: request)
        case .duplicateFocused:
            runNewTabDuplicate(request)
        case .ask:
            pendingNewTabRequest = request
        }
    }

    func captureNewTabRequest() -> NewTabRequest {
        guard terminals.indices.contains(selectedTabIndex),
              let pane = terminals[selectedTabIndex].focusedPane else {
            return NewTabRequest(target: .local, localDirectory: nil)
        }
        if let remote = pane as? any RemoteScreenPane {
            return NewTabRequest(target: .connection(remote.connectionConfig, remote.sourceProfileID), localDirectory: nil)
        }
        guard let terminal = pane.asTerminal else {
            return NewTabRequest(target: .connections, localDirectory: nil)
        }
        if let controller = newTabTmuxController(for: terminal), controller.isActive {
            return NewTabRequest(target: .tmux(terminal.uuid, controller), localDirectory: terminal.inheritableLocalDirectory)
        }
        if let controller = HerdrCoreController.controller(for: terminal), controller.isActive {
            return NewTabRequest(target: .herdrCore(controller), localDirectory: nil)
        }
        if let controller = RexController.controller(for: terminal), controller.isActive {
            return NewTabRequest(target: .rex(controller, tabID: terminals[selectedTabIndex].id), localDirectory: nil)
        }
        if let controller = HerdrController.controller(for: terminal), controller.isActive {
            let target = controller.newTabTarget(inWorkspaceOf: terminals[selectedTabIndex])
            return NewTabRequest(
                target: .herdr(controller, workspaceID: target.workspaceID, afterTabID: target.afterTabID),
                localDirectory: terminal.inheritableLocalDirectory
            )
        }
        switch terminal.connectionConfig {
        case .local:
            // A stale multiplexer surface is not a real local shell.
            guard !terminal.isMultiplexerPane, !terminal.isHerdrCorePane, !terminal.isRexPane else {
                return NewTabRequest(target: .connections, localDirectory: nil)
            }
            let directory = terminal.inheritableLocalDirectory
            if let profileID = terminal.sourceProfileID {
                return NewTabRequest(target: .connection(.local(workingDirectory: directory), profileID), localDirectory: directory)
            }
            return NewTabRequest(target: .local, localDirectory: directory)
        case .trzszTransfer:
            return NewTabRequest(target: .connections, localDirectory: nil)
        default:
            return NewTabRequest(target: .connection(terminal.connectionConfig, terminal.sourceProfileID), localDirectory: nil)
        }
    }

    private func newTabTmuxController(for terminal: Ghostty.TerminalView) -> TmuxController? {
        if let binding = terminal.tmuxPaneBinding {
            return TmuxController.controller(forOwnerSurface: binding.parentSurface)
        }
        return terminal.tmuxController
    }

    func requestNewTmuxWindow(
        on terminal: Ghostty.TerminalView, ownedBy controller: TmuxController, startDirectory: String? = nil
    ) -> Bool {
        guard controller.isActive, newTabTmuxController(for: terminal) === controller else { return false }
        if terminal.isTmuxPane {
            terminal.requestTmuxNewWindow(startDirectory: startDirectory)
            return true
        }
        return terminal.requestTmuxNewWindowFromGateway(startDirectory: startDirectory)
    }

    func createLocalShellTab(for request: NewTabRequest) {
        performLocalShellAction(description: "open a local shell tab") {
            self.openTerminalTab(config: .local(workingDirectory: request.localDirectory),
                                 title: String(localized: "Local Shell"), suppressesTabBarAnimation: true)
            // Close Connections like its Open button does; its dismissal hands the new tab focus.
            if self.showConnectionSidebar, !self.terminals.isEmpty { self.showConnectionSidebar = false }
        }
    }

    func runNewTabDuplicate(_ request: NewTabRequest) {
        switch request.target {
        case .local:
            createLocalShellTab(for: request)
        case .connections:
            addNewTab()
        case .tmux(let terminalID, let controller):
            guard controller.isActive else {
                unavailableNewTabRequest = request
                return
            }
            let panes = terminals.flatMap { $0.splitTree.terminalLeaves }
            // Prefer the captured pane to preserve insertion position. If tmux
            // removed it, the captured session can still create a new window.
            if let original = panes.first(where: { $0.uuid == terminalID }),
               requestNewTmuxWindow(on: original, ownedBy: controller) { return }
            if let gateway = TmuxWindowRegistry.gatewayView(ownerTerminalUUID: controller.ownerTerminalUUIDForNotifications),
               requestNewTmuxWindow(on: gateway, ownedBy: controller) { return }
            for pane in panes where pane.uuid != terminalID {
                if requestNewTmuxWindow(on: pane, ownedBy: controller) { return }
            }
            unavailableNewTabRequest = request
        case .herdr(let controller, let workspaceID, let afterTabID):
            if controller.requestNewTab(workspaceID: workspaceID, afterTabID: afterTabID) { return }
            unavailableNewTabRequest = request
        case .herdrCore(let controller):
            guard controller.isActive else {
                unavailableNewTabRequest = request
                return
            }
            controller.newTerminal()
        case .rex(let controller, let tabID):
            guard controller.isActive else {
                unavailableNewTabRequest = request
                return
            }
            controller.requestNewWindow(near: terminals.first(where: { $0.id == tabID }))
        case .connection(let original, let profileID):
            // Never reuse roam/cloud session IDs. Keep the effective config and
            // profile provenance rather than re-reading an edited saved profile.
            openConnectionTab(original.forNewSplit(), sourceProfileID: profileID)
        }
    }

    /// Opens a tab for an already-prepared config (a `forNewSplit()` copy).
    func openConnectionTab(_ config: ConnectionConfig, sourceProfileID profileID: UUID?) {
        switch config {
        case .local:
            performLocalShellAction(description: "duplicate a local shell") {
                self.openTerminalTab(config: config, title: config.displayName,
                                     sourceProfileID: profileID, suppressesTabBarAnimation: true)
            }
        case .vnc(let vnc):
            createVNCTab(with: vnc, sourceProfileID: profileID)
        case .kvm(let kvm):
            createKVMTab(with: kvm, sourceProfileID: profileID)
        case .mosh(let mosh), .shellLaunchedMosh(let mosh, _):
            createMoshTab(with: mosh, sourceProfileID: profileID)
        case .trzsz(let trzsz), .shellLaunchedTrzsz(let trzsz, _):
            createTrzszTab(with: trzsz, sourceProfileID: profileID)
        case .ssh(let ssh), .shellLaunchedSSH(let ssh, _):
            createSSHTab(with: ssh, sourceProfileID: profileID)
        case .trzszTransfer:
            addNewTab()
        default:
            openTerminalTab(config: config, title: config.displayName, sourceProfileID: profileID)
        }
    }

    func createLocalProfile(_ profile: ConnectionProfile, splitOption: SSHConnectionView.SplitOption) {
        guard profile.isAvailableOnCurrentPlatform, let local = profile.localConfig else { return }
        performLocalShellAction(description: "open a local shell profile") {
            // The helper reports a missing directory (common when a profile syncs to
            // another Mac), so the startup command is skipped rather than run in HOME.
            let configuredDirectory = local.workingDirectory.flatMap { Self.resolveIntentDirectory($0) }
            @MainActor func inheritedDirectory(from pane: SplitPaneView?) -> String? {
                pane?.asTerminal?.inheritableLocalDirectory
            }
            let openTab: @MainActor () -> Void = {
                let focused = self.terminals.indices.contains(self.selectedTabIndex)
                    ? self.terminals[self.selectedTabIndex].focusedPane : nil
                self.openTerminalTab(
                    config: .local(workingDirectory: configuredDirectory ?? inheritedDirectory(from: focused)),
                    title: profile.name, sourceProfileID: profile.id,
                    suppressesTabBarAnimation: true, startupCommand: local.startupCommand
                )
            }
            if let placement = splitOption.panePlacement {
                self.openTerminalPane(
                    placement: placement,
                    logLabel: "local profile", sourceProfileID: profile.id,
                    startupCommand: local.startupCommand,
                    configFor: { pane in
                        .local(workingDirectory: configuredDirectory ?? inheritedDirectory(from: pane))
                    },
                    fallbackToTab: openTab
                )
            } else {
                openTab()
            }
        }
    }

    func createLocalShellTab() {
        performLocalShellAction(description: "open a local shell tab") {
            self.createLocalShellTabInternal()
        }
    }

    func createLocalShellTabInternal() {
        let inheritedCwd = terminals.indices.contains(selectedTabIndex)
            ? terminals[selectedTabIndex].focusedTerminal?.inheritableLocalDirectory : nil

        openTerminalTab(
            config: .local(workingDirectory: inheritedCwd),
            title: "Local Shell",
            suppressesTabBarAnimation: true
        )
    }

    /// Shortcuts entry point (see AppIntentCoordinator): opens a local shell
    /// in the requested directory instead of inheriting the focused tab's
    /// cwd. Accepts `~`-relative, relative, or absolute paths; anything
    /// non-absolute resolves against Documents (the shell's HOME). A path
    /// that doesn't exist falls back to HOME inside the session.
    /// `startupCommand` (AppleScript, Shortcuts) is typed into the shell once it starts.
    func createLocalShellTab(intentDirectory: String?, startupCommand: String? = nil) {
        // Backstop: automation must never materialize a tab in the hidden visor.
        guard !isVisorWindow else { return }
        performLocalShellAction(description: "open a local shell tab") {
            let resolved = intentDirectory
                .flatMap { Self.resolveIntentDirectory($0) }
            self.openTerminalTab(
                config: .local(workingDirectory: resolved),
                title: "Local Shell",
                suppressesTabBarAnimation: true,
                startupCommand: startupCommand
            )
        }
    }

    static func resolveIntentDirectory(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Match the shell's HOME: the user home on macOS, Documents on iOS.
        #if targetEnvironment(macCatalyst)
        let home = NSHomeDirectory()
        #else
        let home = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
        #endif
        if trimmed == "~" { return home }
        if trimmed.hasPrefix("~/") { return home + "/" + String(trimmed.dropFirst(2)) }
        if trimmed.hasPrefix("/") { return trimmed }
        return home + "/" + trimmed
    }

    /// Opens a local-shell tab that launches $EDITOR on a shared file that
    /// was imported into ~/incoming (see FileOpenCoordinator). iOS/iPadOS/
    /// visionOS only — macOS file-open requests become an alert upstream.
    func createFileEditorTab(filePath: String, editor: String? = nil) {
        openTerminalTab(
            config: .local(workingDirectory: (filePath as NSString).deletingLastPathComponent),
            title: (filePath as NSString).lastPathComponent,
            suppressesTabBarAnimation: true,
            pendingFileToOpen: filePath,
            pendingEditorCommand: editor
        )
    }

    func createLocalShellConnectionPane(placement: ConnectionPanePlacement) {
        performLocalShellAction(description: "open a local shell pane") {
            self.createLocalShellConnectionPaneInternal(placement: placement)
        }
    }

    func createLocalShellConnectionPaneInternal(placement: ConnectionPanePlacement) {
        openTerminalPane(
            placement: placement,
            logLabel: "local shell",
            // Local splits inherit the working directory from the resolved
            // split target (not the tab's focused terminal at call time).
            // Non-terminal split targets have no cwd to inherit.
            configFor: { .local(workingDirectory: $0.asTerminal?.inheritableLocalDirectory) },
            fallbackToTab: { self.createLocalShellTabInternal() }
        )
    }
}

// MARK: - Kubernetes Node Shell Tab Management

extension MainView {

    func createKubernetesNodeShellTab(with config: KubernetesNodeShellConfig) {
        openTerminalTab(
            config: .kubernetes(config),
            title: config.displayName
        )
    }

    func createKubernetesNodeShellConnectionPane(with config: KubernetesNodeShellConfig, placement: ConnectionPanePlacement) {
        openTerminalPane(
            placement: placement,
            logLabel: "Kubernetes node shell",
            configFor: { _ in .kubernetes(config) },
            fallbackToTab: { self.createKubernetesNodeShellTab(with: config) }
        )
    }
}

// MARK: - Console Tab Management

extension MainView {

    func createConsoleTab(with config: ConsoleConfig) {
        openTerminalTab(
            config: .console(config),
            title: config.displayName
        )
    }

    func createConsoleConnectionPane(with config: ConsoleConfig, placement: ConnectionPanePlacement) {
        openTerminalPane(
            placement: placement,
            logLabel: "console",
            configFor: { _ in .console(config) },
            fallbackToTab: { self.createConsoleTab(with: config) }
        )
    }
}

// MARK: - EC2 Console Tab Creation

extension MainView {

    func createEC2ConsoleTab(with config: EC2ConsoleConfig) {
        // Adopts the shared insertion clamp and setupTitleObservation call —
        // both verified no-ops relative to this creator's previous bespoke
        // form (selectedTabIndex can't exceed bounds; startObserving is
        // idempotent and already runs in TabModel.init).
        openTerminalTab(
            config: .ec2Console(config),
            title: config.displayName
        )
    }

    func createEC2ConsoleConnectionPane(with config: EC2ConsoleConfig, placement: ConnectionPanePlacement) {
        openTerminalPane(
            placement: placement,
            logLabel: "EC2 console",
            configFor: { _ in .ec2Console(config) },
            fallbackToTab: { self.createEC2ConsoleTab(with: config) }
        )
    }
}

// MARK: - Tab Duplication

extension MainView {

    func duplicateCurrentTabWithSSH() {
        runNewTabDuplicate(captureNewTabRequest())
    }
}

// MARK: - Tab Reordering

extension MainView {

    /// Move a tab from one position to another (user gesture: sidebar drag
    /// or Move Left/Right context menu)
    func moveTab(from sourceIndex: Int, to destinationIndex: Int, commitRemoteOrder: Bool = true) {
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < terminals.count,
              destinationIndex >= 0, destinationIndex < terminals.count else { return }

        // Store the ID of the currently selected tab to preserve selection
        let selectedTabId = terminals[selectedTabIndex].id
        let movingTab = terminals[sourceIndex]
        let targetTab = terminals[destinationIndex]

        guard tabsModel.moveTabInActiveOrder(movingID: movingTab.id, toTargetID: targetTab.id) else {
            return
        }

        // Restore selection based on ID
        if let newIndex = terminals.firstIndex(where: { $0.id == selectedTabId }) {
            selectedTabIndex = newIndex
        }

        if commitRemoteOrder {
            commitTabReorder(draggedID: movingTab.id)
        }
    }

    /// Reorder tabs WITHIN the raw slots occupied by the given class
    /// members, leaving every other tab's raw index untouched (the sidebar's
    /// multiplexer sibling drag path; regular tabs use raw `moveTab`).
    /// The sidebar nests multiplexer tabs under their gateway, so visually
    /// adjacent rows can be far apart in the raw array; a raw remove+insert
    /// move would shift unrelated tabs that sit between them.
    /// `orderedClassIDs` is the class's complete membership in its new
    /// order; `draggedID` is the row the user moved.
    ///
    /// Local-only: live drag steps call this on every hover change; the
    /// multiplexer server commit happens ONCE per gesture via
    /// `commitTabReorder` at drop time.
    func reorderTabsPreservingSlots(orderedClassIDs: [UUID], draggedID: UUID) {
        let selectedTabId = terminals.indices.contains(selectedTabIndex)
            ? terminals[selectedTabIndex].id
            : nil
        tabsModel.setActiveOrderSubsequence(orderedClassIDs)

        if let selectedTabId,
           let newIndex = terminals.firstIndex(where: { $0.id == selectedTabId }) {
            selectedTabIndex = newIndex
        }
    }

    /// Commit a completed user reorder to its owning multiplexer. Project
    /// arrangements are local; server reconciliation never calls this.
    func commitTabReorder(draggedID: UUID) {
        guard !tabsModel.isProjectGroupingActive,
              let draggedTab = terminals.first(where: { $0.id == draggedID }) else { return }
        TmuxController.syncWindowOrderAfterUserMove(of: draggedTab, in: terminals)
        HerdrController.syncTabOrderAfterUserMove(of: draggedTab, in: tabsModel)
        if draggedTab.isRexWindow {
            RexController.controller(forTab: draggedTab)?.syncWindowOrderAfterUserMove(of: draggedTab)
        }
    }
}

// MARK: - Tab Closing

extension MainView {

    /// Route a tmux -CC window-tab close to the server (or the configured
    /// close action). Must NOT require a live pane in the tab's split tree —
    /// after detach → reattach, background windows often have empty or stale
    /// trees; a local close then self-heals the tab back into existence.
    /// Always resolve the gateway via `controller(forWindowTab:)` and kill by
    /// `tmuxWindowId` on that controller. (id=tmux-tab-close-action)
    @MainActor
    func handleTmuxWindowTabClose(_ tab: TerminalTab) -> Bool {
        guard tab.isTmuxWindow, let windowId = tab.tmuxWindowId else { return false }

        guard let controller = TmuxController.controller(forWindowTab: tab),
              !controller.didEnd, !controller.isDetaching else {
            TmuxDebugLogger.shared.event(
                "CLOSE",
                "window-tab close: no live controller win=\(windowId) owner=\(tab.owningGatewayTerminalUUID?.uuidString.prefix(8) ?? "nil")"
            )
            return false
        }

        let action = MultiplexerTabCloseAction.current
        if action == .ask {
            pendingMuxCloseTabID = tab.id
            return true
        }
        return performTmuxClose(action, controller: controller, windowId: windowId)
    }

    /// herdr counterpart of `handleTmuxWindowTabClose`: route a projected
    /// tab's close through the configured close action. Returns false when
    /// control mode isn't live, so the caller closes locally.
    @MainActor
    func handleHerdrWindowTabClose(_ tab: TerminalTab) -> Bool {
        guard tab.isHerdrWindow, let controller = HerdrController.controller(forTab: tab),
              controller.isActive else { return false }
        performHerdrClose(MultiplexerTabCloseAction.current, tab: tab, controller: controller)
        return true
    }

    /// Perform a concrete tmux tab-close action (never resolves `.ask`).
    /// Kill/hide/detach always run via the gateway controller so empty or
    /// stale background window trees still close after detach → reattach.
    /// (id=tmux-tab-close-action)
    @MainActor
    @discardableResult
    func performTmuxClose(_ action: MultiplexerTabCloseAction,
                          controller: TmuxController,
                          windowId: Int) -> Bool {
        switch action {
        case .closeWindow:
            // Always kill through the live gateway controller. Pane-view
            // `requestTmuxKillWindow` can return true while silently dropping
            // on a stale parent surface after detach→reattach, leaving the
            // tab stuck; or return false without this fallback.
            return controller.requestKillWindow(windowId: windowId)
        case .detachSession:
            controller.requestGracefulDetach(source: "tab-close")
            return true
        case .detachSessionAndCloseGateway:
            controller.closeGatewayTabAfterDetach = true
            controller.requestGracefulDetach(source: "tab-close-gateway")
            return true
        case .hideTab:
            // Hiding an already-hidden tab is a no-op — e.g. the destructive
            // "Close Tab" on an already-hidden window row in the sidebar. Don't
            // report that as handled (the close would silently do nothing).
            // Falling through to a local close would desync (the window still
            // lives on the server), so the real fallback is to destroy it.
            // (id=tmux-tab-close-action)
            if controller.hideWindow(windowId: windowId) {
                return true
            }
            return controller.requestKillWindow(windowId: windowId)
        case .ask:
            // Safety net: a re-prompt instead of silently dropping the close.
            if let tab = controller.windowTab(forWindowId: windowId) {
                pendingMuxCloseTabID = tab.id
            }
            return true
        }
    }

    /// herdr tabs share the close action: close on the server, or detach
    /// (hide has no herdr meaning and detaches instead).
    @MainActor
    func performHerdrClose(_ action: MultiplexerTabCloseAction, tab: TerminalTab, controller: HerdrController) {
        switch action {
        case .closeWindow:
            controller.requestCloseTab(tab)
        case .detachSession, .hideTab:
            controller.detach(closeGateway: false)
        case .detachSessionAndCloseGateway:
            controller.detach(closeGateway: true)
        case .ask:
            pendingMuxCloseTabID = tab.id
        }
    }

    /// Rex counterpart of `handleTmuxWindowTabClose`. False when the
    /// connection isn't up, so the caller closes locally.
    @MainActor
    func handleRexWindowTabClose(_ tab: TerminalTab) -> Bool {
        guard tab.isRexWindow, let controller = RexController.controller(forTab: tab),
              controller.isActive else { return false }
        performRexClose(MultiplexerTabCloseAction.current, tab: tab, controller: controller)
        return true
    }

    /// Hide has no Rex meaning and detaches instead; closing the gateway
    /// is disconnecting from the server.
    @MainActor
    func performRexClose(_ action: MultiplexerTabCloseAction, tab: TerminalTab, controller: RexController) {
        switch action {
        case .closeWindow:
            controller.requestCloseWindow(tab)
        case .detachSession, .hideTab:
            controller.detachSession(of: tab)
        case .detachSessionAndCloseGateway:
            controller.disconnect()
        case .ask:
            pendingMuxCloseTabID = tab.id
        }
    }

    /// Resolve the tab captured by the "Ask Each Time" action sheet and run the
    /// chosen action. Re-resolves by id (the tab array may have shifted) and
    /// no-ops if the tab or its live gateway is gone. (id=tmux-tab-close-action)
    @MainActor
    func runPendingMuxClose(_ action: MultiplexerTabCloseAction) {
        defer { pendingMuxCloseTabID = nil }
        guard let id = pendingMuxCloseTabID,
              let tab = terminals.first(where: { $0.id == id }) else { return }
        if tab.isTmuxWindow, let windowId = tab.tmuxWindowId {
            guard let controller = TmuxController.controller(forWindowTab: tab),
                  !controller.didEnd, !controller.isDetaching else { return }
            performTmuxClose(action, controller: controller, windowId: windowId)
        } else if tab.isHerdrWindow,
                  let controller = HerdrController.controller(forTab: tab), controller.isActive {
            performHerdrClose(action, tab: tab, controller: controller)
        } else if tab.isRexWindow,
                  let controller = RexController.controller(forTab: tab), controller.isActive {
            performRexClose(action, tab: tab, controller: controller)
        }
    }

    /// Another tmux client took over: on a restarted server the tab or pane
    /// asked about may now be a different one with the same id.
    func dismissCloseConfirmations(forTmuxGateway gateway: UUID) {
        guard pendingMuxCloseTabID != nil || pendingClosePaneID != nil else { return }
        for tab in terminals where tab.isTmuxWindow && tab.owningGatewayTerminalUUID == gateway {
            if tab.id == pendingMuxCloseTabID { pendingMuxCloseTabID = nil }
            if tab.splitTree.contains(where: { $0.uuid == pendingClosePaneID }) {
                pendingClosePaneID = nil
                pendingClosePaneCompanionIDs = []
            }
        }
    }

    /// Tabs whose close goes to a multiplexer server and follows the
    /// multiplexer close action instead of the tab confirmation.
    func closesViaMultiplexer(_ tab: TerminalTab) -> Bool {
        (tab.isTmuxWindow && tab.tmuxWindowId != nil) || tab.isHerdrWindow || tab.isRexWindow
    }

    /// Close a tab from its ✕ or Close Tab menu, asking first when the user
    /// opted in. Programmatic closes call `closeTab(at:)` directly.
    func requestUserCloseTab(at index: Int) {
        guard terminals.indices.contains(index) else { return }
        let tab = terminals[index]
        guard PaneCloseConfirmationPolicy.closeTabNeedsConfirm(
            isEnabled: SettingsStore.shared.value(Settings.Window.confirmBeforeClosingTab),
            closesViaMultiplexer: closesViaMultiplexer(tab)
        ) else {
            closeTabAfterPreDisconnect(id: tab.id)
            return
        }
        pendingTabClose = PendingTabClose(tabID: tab.id, lastPaneID: nil)
    }

    /// Runs the close captured when the confirmation was requested. A ⌘W on
    /// the last pane closes through `closeSplit` so its window cascade holds.
    func confirmPendingTabClose() {
        guard let pending = pendingTabClose else { return }
        pendingTabClose = nil
        if let paneID = pending.lastPaneID {
            guard let pane = terminals.lazy.compactMap({ tab in
                tab.splitTree.first(where: { $0.uuid == paneID })
            }).first else { return }
            closeSplitAfterPreDisconnect(pane)
        } else {
            closeTabAfterPreDisconnect(id: pending.tabID, dismissSwitcherWhenEmpty: true)
        }
    }

    /// Holds closing the tab at `index` until the tab that replaces it has
    /// drawn (see TabsModel.holdClose). True when the caller must stop.
    func holdCloseForSuccessor(ofTabAt index: Int, close: @escaping @MainActor () -> Void) -> Bool {
        guard terminals.indices.contains(index) else { return false }
        let closingID = terminals[index].id
        let successorID = closingID == tabsModel.selectedTabID
            ? tabsModel.selectionAfterRemovingTabs([closingID])
            : nil
        return tabsModel.holdClose(of: closingID, untilDrawn: successorID, close: close)
    }

    func closeTab(at index: Int) {
        // Validate index before accessing array
        guard terminals.indices.contains(index) else { return }

        // tmux -CC gateway: closing the gateway tab must also tear down the tmux
        // window tabs it projected, otherwise they're left frozen with no live
        // gateway behind them. forceQuit() prunes those tabs/panes (each pane via
        // cleanup) and clears the gateway flag; we then re-resolve this tab's index
        // (the array shifted) and recurse, which takes the normal close path.
        // Gate on `hasProjectedWindows` (window tabs still exist) rather than
        // `isActive`: a gateway closed mid graceful-detach has isActive == false
        // (isDetaching) yet still has window tabs to prune. It also can't re-enter —
        // forceQuit empties windowTabs, so the recursion sees hasProjectedWindows ==
        // false and falls through to a normal close.
        // ROOTSHELL-TMUX (id=tmux-gateway-close-cascade)
        let closingTab = terminals[index]
        if closingTab.isTmuxGateway,
           let controller = closingTab.splitTree.terminalLeaves.first(where: { $0.tmuxController != nil })?.tmuxController,
           controller.hasProjectedWindows {
            controller.forceQuit()
            guard let resolved = terminals.firstIndex(where: { $0.id == closingTab.id }) else { return }
            closeTab(at: resolved)
            return
        }

        // tmux -CC window tab: route the close to the tmux server, mirroring
        // closeSplit's kill-pane routing. Removing the tab locally would
        // desync: the window survives on the server while the controller
        // keeps stale windowTabs/paneViews entries that every later reconcile
        // early-returns on (the tab would never come back while attached).
        // The controller selects a successor when it removes the tab and can
        // restore the tab if tmux rejects the close. When the gateway is gone or detaching
        // (requestTmuxKillWindow returns false), fall through to a normal
        // local close so the user can still clear a frozen tab; ensureWindow
        // suppresses its self-heal while the controller is detaching/ended,
        // so a queued reconcile cannot resurrect that intentional close.
        // Restored placeholders have tmuxWindowId == nil and take the local
        // path too. ROOTSHELL-TMUX (id=tmux-window-tab-close-server)
        if closingTab.isTmuxWindow, closingTab.tmuxWindowId != nil,
           handleTmuxWindowTabClose(closingTab) {
            return
        }

        // A Rex window follows the multiplexer close action; the server's
        // next view removes the tab. With the connection down the tab is
        // only a frozen picture, so it closes here.
        if handleRexWindowTabClose(closingTab) {
            return
        }
        // Closing a Rex connection's status tab ends the connection and the
        // tabs it projected; the sessions keep running on the server.
        let carriedRex = closingTab.splitTree.compactMap { RexController.controller(forGateway: $0.uuid) }
        if !carriedRex.isEmpty {
            for controller in carriedRex { controller.stop() }
            guard let resolved = terminals.firstIndex(where: { $0.id == closingTab.id }) else { return }
            closeTab(at: resolved)
            return
        }

        // herdr control mode: a projected tab closes on the server; the
        // `tab.closed` event prunes it here. A gateway tab ends control mode
        // first so its projected tabs are removed while the stream is live.
        if handleHerdrWindowTabClose(closingTab) {
            return
        }
        // herdr-core: closing the gateway ends the connection and the tabs it
        // opened; the terminals keep running in the core.
        if closingTab.isHerdrCoreGateway,
           let controller = closingTab.splitTree.terminalLeaves.first(where: { $0.herdrCoreController != nil })?.herdrCoreController {
            controller.stop()
            guard let resolved = terminals.firstIndex(where: { $0.id == closingTab.id }) else { return }
            closeTab(at: resolved)
            return
        }
        if closingTab.isHerdrGateway,
           let controller = closingTab.splitTree.terminalLeaves.first(where: { $0.herdrController != nil })?.herdrController {
            controller.stop()
            guard let resolved = terminals.firstIndex(where: { $0.id == closingTab.id }) else { return }
            closeTab(at: resolved)
            return
        }

        // Allow closing the last tab (will show empty state or new connection sheet)
        // guard terminals.count > 1 else { return }

        let closingID = closingTab.id
        if holdCloseForSuccessor(ofTabAt: index, close: {
            guard let resolved = terminals.firstIndex(where: { $0.id == closingID }) else { return }
            closeTab(at: resolved)
        }) {
            return
        }

        #if targetEnvironment(macCatalyst)
        rememberClosedLocalTab(closingTab)
        #endif
        closingTab.playCloseEffect()
        let tabId = terminals[index].id
        #if !CHINA_BUILD
        // Clean up AI Agent state for this tab (disconnects executor, removes from
        // dictionary / sidebar / window state / dismisses sheet if active).
        invalidateAIAgentSession(for: tabId)
        voiceAgentSessions[tabId]?.stop()
        voiceAgentSessions.removeValue(forKey: tabId)
        #endif

        // Cleanup all panes in this tab before removing
        for paneView in closingTab.splitTree {
            // Resign first responder before cleanup if this pane has focus
            if paneView.isFirstResponder {
                paneView.resignFirstResponder()
            }
            paneView.isLogicallyFocused = false
            // Cancel the pane's pending prompts so its auth future doesn't
            // park until the login timeout.
            withdrawPendingPrompts(for: paneView)
            if let terminalView = paneView.asTerminal {
                terminalView.cleanup(reason: .userClose)
            } else {
                paneView.prepareForClose()
            }
        }
        // A second herdr gateway pane stops its controller in cleanup, which
        // prunes its projected tabs and shifts `index`.
        guard let index = terminals.firstIndex(where: { $0.id == closingID }) else { return }

        let successorID = tabsModel.selectionAfterRemovingTabs([closingID])

        // Closing down to a single tab crosses equal-width/scrolling →
        // singleTab mode, which animates the lone remaining tab's Liquid Glass
        // appearance and re-renders the tab bar every frame — visible as a tab
        // bar "pulse" and a dull roam/tmux badge over the transitioning glass
        // (the same single-tab appearance storm fixed in
        // createLocalShellTabInternal). Suppress animation for that crossing;
        // multi-tab closes keep the slide.
        let collapsingToSingleTab = tabsModel.navigationTabs.filter { $0.id != tabId }.count <= 1
        if collapsingToSingleTab {
            var closeTxn = Transaction()
            closeTxn.disablesAnimations = true
            _ = withTransaction(closeTxn) {
                terminals.remove(at: index)
            }
        } else {
            _ = withAnimation(.easeInOut(duration: 0.2)) {
                terminals.remove(at: index)
            }
        }

        // Handle empty state
        guard !terminals.isEmpty else {
            selectedTabIndex = 0
            #if STANDALONE && targetEnvironment(macCatalyst)
            if windowId == "visor" {
                // Keep the visor usable: closing its final tab immediately
                // provisions a fresh local shell instead of leaving an
                // empty hidden MainView that may never receive another
                // first-launch creation signal.
                Task { @MainActor in
                    _ = await ensureVisorHasTerminal()
                }
                return
            }
            #endif

            // Auto-show connection sheet (same as first launch)
            // since there's no UI to recover from empty state
            addNewTab()
            return
        }

        let successorIndex = successorID.flatMap { tabsModel.index(of: $0) }
            ?? min(index, terminals.count - 1)

        // The selectedTabID observer restores focus even when the replacement
        // tab occupies the same index. Closing another tab preserves focus.
        // When collapsing to a single tab, suppress animation here too — animating
        // the selection drives the lone tab's Liquid Glass appearance (the pulse /
        // dull badge). Multi-tab closes keep the slide.
        if collapsingToSingleTab {
            var selectTxn = Transaction()
            selectTxn.disablesAnimations = true
            withTransaction(selectTxn) {
                selectedTabIndex = successorIndex
            }
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedTabIndex = successorIndex
            }
        }
    }
}

// MARK: - SSH Split Creation

extension MainView {

    func createSSHConnectionPane(with config: SSHConfig, placement: ConnectionPanePlacement, sourceProfileID: UUID? = nil) {
        openTerminalPane(
            placement: placement,
            logLabel: "SSH",
            sourceProfileID: sourceProfileID,
            configFor: { _ in .ssh(config) },
            fallbackToTab: { self.createSSHTab(with: config, sourceProfileID: sourceProfileID) }
        )
    }
}

// MARK: - SSH Authentication Handling

extension MainView {

    func handleAuthenticationRequired(for terminal: Ghostty.TerminalView, config: SSHConfig) {
        editSSHConnection(for: terminal, config: config, failure: .authentication)
    }

    func handleSSHRetry(for terminal: Ghostty.TerminalView, action: SSHRetryAction) {
        guard case .ssh(let config) = terminal.connectionConfig,
              let failure = terminal.state.initialSSHFailure else { return }
        switch action {
        case .retry:
            let request = SSHRetryRequest(terminal: terminal, config: config, failure: failure)
            reconnectTerminal(for: request, with: config)
        case .edit:
            editSSHConnection(for: terminal, config: config, failure: failure)
        }
    }

    private func editSSHConnection(for terminal: Ghostty.TerminalView, config: SSHConfig, failure: SSHConnectionFailure) {
        guard terminals.contains(where: { $0.splitTree.contains { $0 === terminal } }),
              sshRetryRequest == nil, !showConnectionSidebar else { return }
        // Snapshot the failed pane before focus, topology, or profile changes.
        sshRetryRequest = SSHRetryRequest(terminal: terminal, config: config, failure: failure)
        showConnectionSidebar = true
    }

    func reconnectTerminal(for request: SSHRetryRequest, with config: SSHConfig) {
        guard let (index, previous) = request.target(in: terminals), let app = ghosttyApp.app else {
            Ghostty.logger.info("SSH retry source is no longer in this window")
            return
        }
        if previous.state.restorationState == .needsAuthentication,
           let restored = request.restorationConfig(for: config) {
            previous.connectionConfig = .ssh(restored)
            TerminalRestorationReconnector.initiateReconnection(previous)
            return
        }
        let replacement = request.replacement(for: config)
        let terminalView = makeConnectedTerminalView(
            app: app, config: .ssh(replacement.config), sourceProfileID: replacement.sourceProfileID
        )
        let tab = terminals[index]
        terminalView.containingTabID = tab.id
        do {
            tab.splitTree = try tab.splitTree.replace(node: .leaf(view: previous), with: .leaf(view: terminalView))
        } catch {
            terminalView.prepareForClose()
            Ghostty.logger.error("Cannot replace SSH retry pane: \(error)")
            return
        }
        if previous.isFirstResponder { previous.resignFirstResponder() }
        previous.isLogicallyFocused = false
        withdrawPendingPrompts(for: previous)
        previous.prepareForClose()
        selectedTabIndex = index
        setFocusedTerminal(terminalView, inTab: index)
        setupTitleObservation(at: index)
        notifySessionCountChanged()
    }
}

/// Stable retry context. Never fall back to the current tab if the pane closed.
struct SSHRetryRequest {
    let terminalID: UUID
    let sourceProfileID: UUID?
    let config: SSHConfig
    let failure: SSHConnectionFailure
    var didEditAutoStart = false
    var didSaveProfile = false

    @MainActor
    init(terminal: Ghostty.TerminalView, config: SSHConfig, failure: SSHConnectionFailure) {
        terminalID = terminal.uuid
        sourceProfileID = terminal.sourceProfileID
        self.config = config
        self.failure = failure
    }

    @MainActor
    func target(in tabs: [TerminalTab]) -> (Int, Ghostty.TerminalView)? {
        for (index, tab) in tabs.enumerated() {
            if let terminal = tab.splitTree.terminalLeaves.first(where: { $0.uuid == terminalID }) {
                return (index, terminal)
            }
        }
        return nil
    }

    /// Keep the same terminal and restore-only settings for credential edits.
    /// A changed route must never inherit another connection's scrollback.
    func restorationConfig(for edited: SSHConfig) -> SSHConfig? {
        guard matchesRoute(edited) else { return nil }
        var restored = sameRouteConfig(for: edited)
        restored.initialDirectory = config.initialDirectory
        return restored
    }

    // The form omits the resume target. A replacement can fail again, so it
    // needs the same record of where its auto-start settings came from.
    private func sameRouteConfig(for edited: SSHConfig) -> SSHConfig {
        var retry = edited
        if !didEditAutoStart, edited.launchCommand == nil, matchesAutoStart(edited),
           edited.multiplexerSessionName == config.multiplexerSessionName {
            retry.muxResumeTarget = config.muxResumeTarget
        } else {
            retry.muxResumeTarget = nil
        }
        return retry
    }

    private func matchesRoute(_ edited: SSHConfig) -> Bool {
        // Account matching checks every jump host in order but accepts cached IP
        // aliases. A retry also requires the exact host the user entered.
        config.host == edited.host && config.reachesSameAccount(as: edited)
    }

    private func matchesAutoStart(_ edited: SSHConfig) -> Bool {
        !edited.rexAutoEnable && !edited.herdrCoreAutoEnable
            && edited.tmuxAutoEnable == config.tmuxAutoEnable && edited.tmuxAutoMode == config.tmuxAutoMode
            && edited.herdrAutoEnable == config.herdrAutoEnable && edited.herdrAutoMode == config.herdrAutoMode
            && edited.zmxAutoEnable == config.zmxAutoEnable
    }

    func replacement(for edited: SSHConfig) -> (config: SSHConfig, sourceProfileID: UUID?) {
        if matchesRoute(edited) { return (sameRouteConfig(for: edited), sourceProfileID) }
        var fresh = edited
        fresh.initialDirectory = nil
        fresh.muxResumeTarget = nil
        // resumingMultiplexer also populates the form's auto-start picker and
        // session name. Clearing only the name lets tmux recall the last session.
        if config.muxResumeTarget != nil,
           edited.multiplexerSessionName == nil || edited.multiplexerSessionName == config.multiplexerSessionName {
            fresh.multiplexerSessionName = nil
            if !didEditAutoStart, matchesAutoStart(edited) {
                fresh.tmuxAutoEnable = false
                fresh.herdrAutoEnable = false
                fresh.zmxAutoEnable = false
            }
        }
        // An explicit save moves the profile to the new route. Keep its ID
        // without carrying over the old route's session or scrollback.
        return (fresh, didSaveProfile ? sourceProfileID : nil)
    }
}

/// Snapshot taken before showing the chooser so a later focus change cannot
/// silently select a different host or tmux session.
struct NewTabRequest {
    enum Target {
        case local
        case connection(ConnectionConfig, UUID?)
        case tmux(UUID, TmuxController)
        /// New herdr tab beside the captured tab, even if the chooser changes focus.
        case herdr(HerdrController, workspaceID: String?, afterTabID: String?)
        case herdrCore(HerdrCoreController)
        /// New window in the session of the captured tab.
        case rex(RexController, tabID: UUID)
        case connections
    }

    let target: Target
    let localDirectory: String?

    var duplicateTitle: String? {
        switch target {
        case .local, .connections: return nil
        case .tmux: return String(localized: "New tmux Window")
        case .herdr: return String(localized: "New herdr Tab")
        case .herdrCore: return String(localized: "New herdr-core Terminal")
        case .rex(let controller, _): return String(localized: "New \(controller.serverKind.name) Tab")
        case .connection(let config, _):
            return String(localized: "Duplicate “\(config.hostDisplayName)”")
        }
    }
}
