//
//  TerminalView+SessionHost.swift
//  rootshell
//
//  TerminalView's side of the session boundary: the view-mutating halves of
//  the session callbacks that `TerminalSessionController` relays back here.
//  These bodies were lifted verbatim from the old
//  `configureCommonSessionCallbacks(for:)` closures — the controller now owns
//  the session and its callback wiring; the view owns the I/O plumbing and the
//  UI/restoration/reconnection state these methods touch.
//

import UIKit
import os
import GhosttyKit

extension Ghostty.TerminalView: TerminalSessionControllerHost {
    /// Shared device-side policy for live OSC requests and OSC 52 envelopes.
    /// `windowGenuineFocusSignal` rejects inactive windows: `isKeyWindow` on
    /// Catalyst, `activeAppearance` on iPadOS where `isKeyWindow` is unreliable.
    func openProgramURL(_ url: URL) {
        guard !Ghostty.isAppBackgroundedAtomic, isLogicallyFocused, isTabVisible, !isHidden,
              windowGenuineFocusSignal(), !isReplayingForcedOutput,
              SettingsStore.shared.get(Settings.Terminal.openLinksFromPrograms) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProgramURLRequestTime >= 1 else { return }
        lastProgramURLRequestTime = now
        UIApplication.shared.open(url)
    }

    func handleClipboardURLRequest(_ text: String, suppressedAtReceipt: Bool) {
        guard let request = TerminalClipboardURLRequest.decode(text) else { return }
        // Consume even while disabled, hidden or backgrounded, so replaying
        // synchronized clipboard state later cannot turn it into a new click.
        var ledger = TerminalURLRequestLedger(data: SettingsStore.shared.get(Settings.Terminal.programURLRequestReplayCache))
        let isNew = ledger.consume(request, now: Date().timeIntervalSince1970)
        SettingsStore.shared.set(Settings.Terminal.programURLRequestReplayCache, ledger.data)
        guard isNew, !suppressedAtReceipt else { return }
        openProgramURL(request.url)
    }

    func terminalSessionWillChange() {
        state.initialSSHFailure = nil
        muxAutoStartFallback = .init(saved: muxAutoStartFallback.persistedValue)
        resetTypingPrediction()
        invalidateWritingAssistance(resetDocument: true)
        outputPipeline.resetURLRequestObserver()
        foregroundSessionWillChange()
    }

    var terminalContainingTabID: UUID? { containingTabID }
    var terminalWindowID: String { windowId }

    /// Builds the off-main output sink the controller installs on a freshly
    /// adopted session. Captures the view-owned I/O plumbing (coalescer / gate /
    /// buffered writer) and the persistence-notify coalescer, exactly as the old
    /// `outputHandler` did. Runs on the session's background queue — no main
    /// actor hop on the hot output path.
    func makeSessionOutputSink() -> @Sendable (Data) -> Void {
        let base = outputPipeline.makeSessionOutputSink(
            useOutputCoalescer: shouldUseOutputCoalescer,
            keepsReplaysWhole: isRexPane,
            noteGatewayInboundBytes: { [weak self] byteCount in
                guard let self else { return }
                let ownerKey = self.tmuxGatewayOwnerKey
                if ownerKey != 0 {
                    TmuxDebugLogger.shared.noteGatewayInbound(owner: ownerKey, bytes: byteCount)
                }
            }
        )
        let isMosh = connectionConfig.isMosh
        guard let session,
              let expected = connectionConfig.sshConfigForHistory?.muxAutoStart(isMosh: isMosh)?.fallback else {
            return base
        }
        let sessionID = ObjectIdentifier(session)
        let scanner = OSAllocatedUnfairLock(initialState: MuxAutoStartFallbackScanner(expected: expected, isMosh: isMosh))
        return { [weak self] data in
            let fellBack = scanner.withLock { $0.consume(data) }
            base(data)
            guard fellBack else { return }
            Task { @MainActor [weak self] in
                // A reconnect may have adopted another session since this read.
                guard let self, let current = self.session, ObjectIdentifier(current) == sessionID else { return }
                self.noteMuxAutoStartFallback(expected)
            }
        }
    }

    func sessionDidChangeTitle(_ title: String) {
        state.applySessionTitle(title, isBackgrounded: Ghostty.isAppBackgroundedAtomic)
    }

    func sessionDidChangeWorkingDirectory(_ pwd: String) {
        let target = TerminalConnectionOwner.targetKey(for: connectionConfig)
        guard state.applySessionWorkingDirectory(
            pwd,
            targetKey: target,
            isBackgrounded: Ghostty.isAppBackgroundedAtomic
        ) else { return }
        // Keep connectionConfig in sync so CWD persists through serialization
        if case .local = self.connectionConfig {
            self.connectionConfig = .local(workingDirectory: pwd)
        }
    }

    func sessionDidRingBell() {
        self.ringBell()
    }

    func sessionDidEnd() {
        stopRemotePortMonitor()
        invalidateWritingAssistance(resetDocument: true)
        // Cancel connection success timer if session ends prematurely.
        self.sessionController.cancelConnectionSuccessTimer()

        #if targetEnvironment(macCatalyst)
        if restoredLocalMultiplexerAttachment != nil {
            cancelLocalMultiplexerRecovery()
            return
        }
        #endif

        // Reconnection starts outside any picker-attached passthrough session;
        // configured bindings are restored when the new session becomes ready.
        self.passthroughMultiplexer = nil
        self.localMultiplexerAttachment = nil
        self.localMultiplexerRecoveryTask?.cancel()
        self.localMultiplexerRecoveryTask = nil

        // Check if reconnection manager is in a state that should keep tab open
        if let state = self.sessionController.reconnectionState {
            switch state {
            case .waitingToReconnect, .reconnecting, .disconnected:
                // Don't close - reconnection is in progress or about to start
                Ghostty.logger.info("Session ended but reconnection in progress, not closing")
                return
            case .manualReconnectRequired, .failed:
                // Don't close - keep tab open for manual retry
                Ghostty.logger.info("Session ended with manual reconnect required, keeping tab open")
                return
            case .idle, .connected:
                // Proceed to close
                break
            }
        }

        // Auto-close the terminal when session ends normally
        NotificationCenter.default.post(name: .closeSplit, object: self)
    }

    func sessionDidBecomeReady() {
        defer { TmuxWindowRegistry.tabsModel(for: windowId)?.gatewayStartupCompleted(owner: uuid) }
        startRemotePortMonitor()
        invalidateWritingAssistance(resetDocument: true)
        // Clear restoration state if we were reconnecting from restore
        if self.restorationState == .connectingFromRestore, restoredLocalMultiplexerAttachment == nil {
            self.restorationState = .none
        }
        // Mark as connected in reconnection manager
        self.sessionController.handleSessionConnectedForReconnection()

        // Force resize update after session ready (especially important for Mosh resume)
        // This ensures the server knows our terminal size even if UIKit layout didn't change
        self.invalidateCachedSize()
        self.sizeDidChange(self.bounds.size)

        // Refresh tab bar to update roam "R" indicator for Mosh/Trzsz sessions
        NotificationCenter.default.post(name: .ghosttySessionDidChange, object: self)

        // Record a configured multiplexer before anything reads the screen, so
        // agent detection never adopts an identity from a multi-window surface.
        self.applyConfiguredMultiplexerBinding()

        // Settle the replaced session's identity and start tracking this one.
        self.foregroundSessionDidBecomeReady()

        self.refreshTypingPrediction()
        self.refreshImageFileAccess()

        // A multiplexer that lost its connection with the old session can use
        // this one now, rather than when its backoff runs out.
        herdrController?.gatewayDidReconnect()
        herdrCoreController?.gatewayDidReconnect()
        RexController.controller(forGateway: uuid)?.gatewayDidReconnect()

        #if targetEnvironment(macCatalyst)
        if let attachment = restoredLocalMultiplexerAttachment, attachment.isHerdrControl {
            startHerdrControlMode(sessionName: attachment.sessionName)
            return
        }
        #endif
        // The helper is already attaching this restored local PTY. Do not
        // present connect-time discovery over it or inject a startup command.
        guard restoredLocalMultiplexerAttachment == nil else { return }

        // Send tmux auto-connect and/or launch command if configured
        self.sendLaunchCommandIfConfigured()

        // herdr control mode rides its own exec channel beside the shell.
        self.startHerdrControlModeIfConfigured()
        self.startHerdrCoreIfConfigured()
        self.startRexIfConfigured()

        // Discover multiplexer sessions in the background (if configured)
        self.discoverSessionsIfConfigured()
    }
}

extension Ghostty.TerminalView {
    var terminalResponseFd: Int32 { responseFd }
    var terminalResponseReceiptTracker: TerminalResponseReceiptTracker? { responseReceiptTracker }
    var terminalResponseReadQueue: DispatchQueue { readQueue }
    var terminalResponseTmuxGatewayOwnerKey: Int { tmuxGatewayOwnerKey }
    var terminalResponseHasTmuxController: Bool { tmuxController != nil }
    func terminalResponseDidSendTypedInput(sentBefore: UInt64) { typedInputWasSent(sentBefore: sentBefore) }

    /// Only tssh has a surviving remote PTY, so only its terminals save the
    /// full restoration snapshot beside the scrollback.
    var persistsTerminalRestorationSnapshot: Bool {
        if session is TrzszSession { return true }
        #if !targetEnvironment(macCatalyst)
        if let local = session as? LocalShellSession, local.embeddedTrzszSession != nil { return true }
        #endif
        return false
    }

    var terminalUUID: UUID { uuid }
    var terminalConnectionConfig: ConnectionConfig {
        get { connectionConfig }
        set { connectionConfig = newValue }
    }
    var terminalRestorationState: RestorationState {
        get { restorationState }
        set { restorationState = newValue }
    }
    var terminalRestoredTrzszLastConnectedAt: Date? { restoredTrzszLastConnectedAt }
    var terminalRestoredWasTmuxGateway: Bool { restoredWasTmuxGateway }
    var terminalLocalMultiplexerRecovery: LocalMultiplexerAttachment? { restoredLocalMultiplexerAttachment }
    func terminalLocalMultiplexerSessionCreated(supported: Bool, accepted: Bool) {
        #if targetEnvironment(macCatalyst)
        localMultiplexerSessionCreated(supported: supported, accepted: accepted)
        #endif
    }
    var terminalHasTmuxController: Bool { tmuxController != nil }
    var terminalCarriesRex: Bool { RexController.controller(forGateway: uuid) != nil }
    var terminalGatewayWasWorking: Bool {
        if let tmuxController { return tmuxController.answeredSinceReconnect }
        return RexController.controller(forGateway: uuid)?.gatewayWasWorking == true
    }
    func terminalGatewayReconnectionChanged(_ state: ReconnectionManager.State) {
        RexController.controller(forGateway: uuid)?.gatewayReconnectionChanged(state)
        let clientSurvives = switch connectionConfig {
        case .ssh, .kubernetes: false
        default: true
        }
        tmuxController?.gatewayReconnectionChanged(
            state, clientSurvives: clientSurvives,
            mayStartTmux: connectionConfig.sshConfig?.runsCommandOnConnect == true)
    }
    func terminalMakeHerdrPaneSession() -> TerminalSession? {
        if let binding = rexPaneBinding {
            return RexController.controller(forGateway: binding.gatewayUUID)?.makePaneSession(for: binding)
        }
        if let binding = herdrCorePaneBinding {
            return HerdrCoreController.controller(forGateway: binding.gatewayUUID)?.makePaneSession(for: binding)
        }
        guard let binding = herdrPaneBinding else { return nil }
        return HerdrController.controller(forGateway: binding.gatewayUUID)?.makePaneSession(for: binding)
    }
    var terminalSurfaceAvailable: Bool { surface != nil }
    var terminalSurfaceGridSize: (rows: UInt16, cols: UInt16)? {
        guard let surfaceSize else { return nil }
        return (rows: surfaceSize.rows, cols: surfaceSize.columns)
    }
    var terminalIsLiveDisconnectionOverlay: Bool {
        get { isLiveDisconnectionOverlay }
        set { isLiveDisconnectionOverlay = newValue }
    }
    var terminalOutputPipeline: TerminalOutputPipeline { outputPipeline }
    var terminalReconnectionWidth: Int { Int(surfaceSize?.columns ?? 80) }
    var terminalPendingFileToOpen: String? {
        get { pendingFileToOpen }
        set { pendingFileToOpen = newValue }
    }
    var terminalPendingEditorCommand: String? {
        get { pendingEditorCommand }
        set { pendingEditorCommand = newValue }
    }
    var terminalPendingStartupCommand: String? {
        get { pendingStartupCommand }
        set { pendingStartupCommand = newValue }
    }
    var terminalPendingLocalShellCommand: String? {
        get { pendingLocalShellCommand }
        set { pendingLocalShellCommand = newValue }
    }
    var terminalHasPendingScrollbackRestore: Bool {
        pendingScrollbackRestore || pendingScrollbackRestoreForLayout
    }

    func terminalSetError(_ error: Error) {
        self.error = error
    }

    func terminalNotifySessionDidChange() {
        NotificationCenter.default.post(name: .ghosttySessionDidChange, object: self)
    }

    func terminalNotifyConnectionConfigChanged() {
        refreshTypingPrediction()
        refreshImageFileAccess()
        NotificationCenter.default.post(name: .terminalConnectionConfigChanged, object: self)
    }

    func terminalHandleSessionError(_ error: Error, prefix: String?) {
        TmuxWindowRegistry.tabsModel(for: windowId)?.revealRestoringGateway(owner: uuid)
        handleSessionError(error, prefix: prefix)
    }

    func terminalClearProgressAndSpinner() {
        clearProgressAndSpinner()
    }

    func terminalShowSSHFailure(_ failure: SSHConnectionFailure) {
        TmuxWindowRegistry.tabsModel(for: windowId)?.revealRestoringGateway(owner: uuid)
        outputPipeline.cancelScrollbackRestoreGate()
        clearProgressAndSpinner()
        state.initialSSHFailure = failure
    }

    func terminalRequestAuthentication(_ config: SSHConfig) {
        TmuxWindowRegistry.tabsModel(for: windowId)?.revealRestoringGateway(owner: uuid)
        onAuthenticationRequired?(config)
    }

    func terminalValidateHostKey(_ request: HostKeyValidationRequest) async -> HostKeyValidationResult {
        TmuxWindowRegistry.tabsModel(for: windowId)?.revealRestoringGateway(owner: uuid)
        if let callback = onHostKeyValidationRequired {
            return await callback(request, self)
        }
        Ghostty.logger.warning("No host key validation callback set, rejecting connection")
        return .reject
    }

    func terminalHandleKeyboardInteractive(_ challenge: KeyboardInteractiveChallenge) async -> [String]? {
        TmuxWindowRegistry.tabsModel(for: windowId)?.revealRestoringGateway(owner: uuid)
        if let callback = onKeyboardInteractiveChallengeRequired {
            return await callback(challenge, self)
        }
        Ghostty.logger.warning("No keyboard-interactive callback set, cancelling challenge")
        return nil
    }

    func terminalWireAgentForwardingApprovals(on session: any SSHAgentForwardingCallbacks) {
        wireAgentForwardingApprovals(on: session)
    }

    func terminalRequestAgentApproval(_ request: SSHAgentApprovalRequest) {
        onAgentApprovalRequired?(request)
    }

    func terminalApplyConnectionHealth(_ health: ConnectionHealth?) {
        applyConnectionHealth(health)
    }

    func terminalProgressUpdate(
        message: String,
        style: SpinnerAnimator.ColorStyle,
        jokeCategory: ConnectionJokeCategory?
    ) {
        connectionProgress.update(message: message, style: style, jokeCategory: jokeCategory)
    }

    func terminalProgressFinish(_ mode: ConnectionProgressPresenter.FinishMode) {
        connectionProgress.finish(mode)
    }

    func terminalProgressReset() {
        connectionProgress.reset()
    }

    func terminalRestoreScrollbackAfterAnimation() {
        restoreScrollbackAfterAnimation()
    }

    func terminalWriteToGhostty(_ string: String) {
        // Status text; in control mode it would corrupt the protocol stream.
        guard tmuxController == nil, !isTmuxGatewaySurfaceActive else { return }
        writeToGhostty(string: string)
    }

    func terminalApplyResumeTrailer(for session: TrzszSession) {
        applyResumeTrailer(for: session)
    }

    func terminalHandleEmbeddedTrzszFailedBeforeRunning() {
        handleEmbeddedTrzszFailedBeforeRunning()
    }

    func terminalRemoveAwaitingTmuxPlaceholders() {
        removeAwaitingTmuxPlaceholders()
    }

    func terminalUpdatePTYSize() {
        updatePTYSize()
    }

    func terminalPerformResetAction() {
        _ = performAction("reset")
    }

    func terminalRemoteHostingChanged(_ isHosting: Bool) {
        hostsRemoteSession = isHosting
        refreshImageFileAccess()
    }

    func terminalWillShowRemoteOutput() {
        hasShownRemoteOutput = true
        refreshImageFileAccess()
    }

    func terminalSetLocalTaskActive(_ isActive: Bool) {
        hasActiveLocalTask = isActive
        terminalNotifyConnectionConfigChanged()
    }

    func terminalDismissSessionDiscovery() {
        dismissSessionDiscovery()
    }

    func terminalResetLaunchCommandGate() {
        hasSentLaunchCommand = false
    }

    func terminalResetUserTypingForReconnect() {
        hasUserTyped = false
    }
}
