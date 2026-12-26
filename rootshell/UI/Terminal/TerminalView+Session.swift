//
//  TerminalView+Session.swift
//  rootshell
//
//  Session setup, callbacks, and monitoring for SSH, Kubernetes, Console, EC2, and Local sessions
//  Extracted from TerminalView.swift for build parallelization
//

import UIKit
import os
import GhosttyKit

private extension String {
    /// Escapes characters that remain active inside shell double quotes.
    var shellEscapedForDoubleQuotes: String {
        let quoted = LoginShellCommand.doubleQuoted(self)
        return String(quoted.dropFirst().dropLast())
    }
}

private extension Ghostty.TerminalView {
    func removeReceivedTransferTab() {
        guard let tabId = containingTabID else { return }
        NotificationCenter.default.post(
            name: .trzszTransferLeafShouldRemove,
            object: nil,
            userInfo: ["tabId": tabId, "leafId": uuid]
        )
    }
}

// MARK: - Session Setup

extension Ghostty.TerminalView {

    func setupPTYAndShell() {
        guard !sessionController.startSession() else { return }

        guard surface != nil else {
            Ghostty.logger.error("Cannot setup transfer session: surface is nil")
            return
        }
        switch connectionConfig {
        case .trzszTransfer(let ticketID, _, _):
            // The receive coordinator deposited the payload into the inbox
            // when the user accepted the offer. Pull it out, build a session
            // configured from the payload's SSHConfig, and kick off attach
            // in the trailing async Task. Until attach succeeds the surface
            // shows the spinner like any other resume.
            guard let payload = TrzszTransferInbox.shared.consumePayload(ticketID) else {
                Ghostty.logger.error("Trzsz transfer ticket \(ticketID.uuidString.prefix(8)) missing from inbox")
                writeToGhostty(string: "\r\n❌ Transfer payload missing — the offer may have expired.\r\n")
                removeReceivedTransferTab()
                return
            }

            let pty = TerminalPTY()
            self.pty = pty
            self.activeTransferTicketID = ticketID
            let trzszConfig = TrzszConfig(
                sshConfig: payload.sshConfig,
                transportMode: payload.transportMode,
                connectTimeoutSec: payload.connectTimeoutSec
            )
            let trzszSession = TrzszSession(config: trzszConfig, pty: pty, terminalId: self.uuid)

            wireStandardSessionError(on: trzszSession, prefix: "Roam Error")
            wireAgentForwardingApprovals(on: trzszSession)
            trzszSession.onStateChange = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    if case .running = state {
                        self.connectionProgress.reset()
                    }
                }
            }

            // Replay the originator's scrollback BEFORE session output starts
            // so the user sees recent history as soon as the tab appears. If
            // a TUI was active, switch to the alternate screen first and
            // replay that snapshot to avoid flicker on attach.
            if let alt = payload.alternateScreen, !alt.isEmpty {
                writeToGhostty(string: "\u{1b}[?1049h")
                if let altText = String(data: alt, encoding: .utf8) {
                    writeToGhostty(string: altText)
                }
            } else if !payload.primaryScrollback.isEmpty {
                if let primaryText = String(data: payload.primaryScrollback, encoding: .utf8) {
                    writeToGhostty(string: primaryText)
                }
            }

            self.session = trzszSession
            NotificationCenter.default.post(name: .ghosttySessionDidChange, object: self)
            sessionController.adopt(trzszSession, pty: pty)

            // Switch the connectionConfig to a normal .trzsz(config) once
            // attach succeeds so subsequent splits, history, and tab-menu
            // predicates treat this like any other roam session.
            let resolvedConfig: ConnectionConfig = .trzsz(trzszConfig)

            var attachTask: Task<Void, Never>?
            let didRegisterCancel = TrzszTransferInbox.shared.registerCancelHandler(ticketID) { [weak self, trzszSession] in
                guard !trzszSession.isRunning else { return false }
                attachTask?.cancel()
                trzszSession.cancelTransferAttach()
                self?.activeTransferTicketID = nil
                self?.transferAttachTask = nil
                self?.removeReceivedTransferTab()
                return true
            }
            guard didRegisterCancel else {
                trzszSession.cancelTransferAttach()
                removeReceivedTransferTab()
                return
            }

            attachTask = Task { @MainActor [weak self] in
                guard let self else {
                    TrzszTransferInbox.shared.complete(ticketID, result: .failure(TrzszTransferError.cancelled))
                    return
                }
                defer {
                    self.transferAttachTask = nil
                }
                do {
                    try await trzszSession.attachFromTransferPayload(payload)
                    self.activeTransferTicketID = nil
                    self.connectionConfig = resolvedConfig
                    NotificationCenter.default.post(name: .terminalConnectionConfigChanged, object: self)
                    self.sessionController.startTerminalResponseMonitoring(for: trzszSession)
                    self.sessionController.startConnectionSuccessTimer(connectionConfig: self.connectionConfig)
                    TrzszTransferInbox.shared.complete(ticketID, result: .success(()))
                    Ghostty.logger.info("Trzsz transfer attach succeeded for ticket \(ticketID.uuidString.prefix(8))")
                } catch is CancellationError {
                    Ghostty.logger.info("Trzsz transfer attach cancelled for ticket \(ticketID.uuidString.prefix(8))")
                    self.activeTransferTicketID = nil
                    trzszSession.cancelTransferAttach()
                    TrzszTransferInbox.shared.complete(ticketID, result: .failure(TrzszTransferError.cancelled))
                    self.removeReceivedTransferTab()
                } catch {
                    let msg = error.trzszTransferDisplayDescription
                    Ghostty.logger.error("Trzsz transfer attach failed: \(msg)")
                    self.writeToGhostty(string: "\r\n❌ Transfer attach failed: \(msg)\r\n")
                    self.error = error
                    self.activeTransferTicketID = nil
                    trzszSession.cancelTransferAttach()
                    TrzszTransferInbox.shared.complete(ticketID, result: .failure(error))
                }
            }
            self.transferAttachTask = attachTask
            return
        default:
            assertionFailure("Unhandled session config after TerminalSessionController declined startup")
            return
        }
    }

    /// Start a restored session after the terminal was loaded from persistence
    /// This is called when the user initiates reconnection for a restored terminal
    func startRestoredSession(completion: @escaping (Result<Void, Error>) -> Void) {
        // A quick retry can beat the previous failure animation's final frame.
        // Its completion must not print the old error over the new session.
        if let failureAnimator {
            failureAnimator.stop()
            self.failureAnimator = nil
            writeToGhostty(string: failureAnimator.getCleanupSequence())
        }
        completion(sessionController.startRestoredSession())
    }
}

// MARK: - Deferred Scrollback Restore

extension Ghostty.TerminalView {

    /// Restores deferred scrollback after connection animation completes.
    /// Called from `.running` state handlers. Idempotent — safe to call multiple times.
    ///
    /// - Parameter trailer: Optional bytes to write **immediately after** the saved
    ///   scrollback content and **before** the gate releases buffered live output.
    ///   Used to atomically restore terminal modes (mouse capture, alt screen,
    ///   etc.) that the resumed remote TUI expects to be active. The trailer is
    ///   processed by ghostty in-order with the scrollback, so no live data can
    ///   race ahead of it.
    ///
    /// When no scrollback restore is pending (e.g. same-terminal trzsz reconnect
    /// where `wasResumed` is true but the surface was never persisted, or the
    /// layout-deferred restore already ran), the trailer is still written
    /// directly to the buffered writer so resumed sessions don't silently lose
    /// their mode-restore sequences. The post-drain render+mouse-capture sync
    /// is also scheduled in that fallback path.
    func restoreScrollbackAfterAnimation(trailer: Data? = nil) {
        if releaseLocalMultiplexerScrollbackGate() { return }
        if restoredWasTmuxGateway {
            // The gateway is hidden while its projected panes are rebuilt from
            // authoritative tmux captures. Do not replay its saved ANSI or mode
            // trailer: pipe drain does not acknowledge parser consumption, so
            // those bytes could cross the asynchronous control-mode boundary.
            pendingScrollbackRestore = false
            releaseRestoredTmuxOutputGateWhenViewerIsArmed()
            return
        }
        if pendingScrollbackRestore {
            pendingScrollbackRestore = false
            ScrollbackPersistenceManager.shared.restoreScrollback(
                for: self,
                trailer: trailer
            )
            return
        }
        if let trailer, !trailer.isEmpty {
            outputPipeline.writeRestoreTrailer(trailer)
            didQueueScrollbackRestoreReplay(completeSnapshot: TerminalRestorationSnapshot.isReplay(trailer))
        }
    }

    /// Release the scrollback-restore gate when an embedded trzsz session
    /// fails before reaching `.running`. The trailer we were holding the gate
    /// open for will never arrive, so flush whatever is buffered (so the
    /// session's failure UI / password prompt actually reaches Ghostty) and
    /// mark `.running` as observed so any later layout-deferred restore
    /// doesn't re-open the gate.
    func handleEmbeddedTrzszFailedBeforeRunning() {
        embeddedTrzszReachedRunning = true
        if scrollbackWrittenAwaitingTrailer {
            scrollbackWrittenAwaitingTrailer = false
            outputPipeline.finishScrollbackRestoreGate()
            TerminalBellSuppressor.suppress(uuid, untilDrained: outputPipeline)
            didQueueScrollbackRestoreReplay()
        }
    }

    /// Run the layout-deferred scrollback restore for this terminal, with the
    /// shellLaunchedTrzsz join handling baked in. Called from `sizeDidChange`
    /// and the timeout fallback.
    ///
    /// For shellLaunchedTrzsz restorations the gate may need to stay open past
    /// scrollback write (until `applyResumeTrailer` deposits its trailer and
    /// finishes the gate) so the byte stream remains
    ///     saved-scrollback → trailer → buffered-server-output → live
    /// even when layout fires before the embedded trzsz session reaches
    /// `.running`. Other restoration paths flush the gate as before.
    func runLayoutDeferredScrollbackRestore() {
        if releaseLocalMultiplexerScrollbackGate() { return }
        let isShellLaunchedTrzszRestore: Bool = {
            if case .shellLaunchedTrzsz = connectionConfig { return true }
            return false
        }()
        let trailer = pendingResumeTrailer
        pendingResumeTrailer = nil

        if restoredWasTmuxGateway {
            // Projected panes own the useful persisted content. Keep remote
            // control records gated, skip the hidden gateway's ANSI replay,
            // and arm only once the embedded tssh session is running.
            if embeddedTrzszReachedRunning {
                releaseRestoredTmuxOutputGateWhenViewerIsArmed()
            } else {
                scrollbackWrittenAwaitingTrailer = true
            }
            return
        }

        // Keep the gate open only when we expect a trailer to arrive later
        // (shellLaunchedTrzsz restoration, embedded trzsz hasn't reached
        // `.running` yet). If `.running` already fired, the trailer is in
        // `pendingResumeTrailer` (or nil for fresh embedded sessions) and we
        // can finalize the gate atomically with the scrollback write.
        let keepGateOpen = isShellLaunchedTrzszRestore && !embeddedTrzszReachedRunning
        if keepGateOpen {
            scrollbackWrittenAwaitingTrailer = true
        }

        ScrollbackPersistenceManager.shared.restoreScrollback(
            for: self,
            trailer: trailer,
            keepGateOpen: keepGateOpen
        )
    }

    /// Build the mode-restoration trailer for a resumed trzsz session and inject
    /// it via `restoreScrollbackAfterAnimation(trailer:)`.
    ///
    /// The trailer carries the DECSETs the resumed remote TUI expects to be
    /// active (alt screen, mouse capture, cursor key mode, focus reporting,
    /// bracketed paste, cursor shape reset). Appended atomically to the saved
    /// scrollback inside the restore gate, the byte stream becomes:
    ///
    ///     saved-scrollback → trailer → buffered-live → live
    ///
    /// No live data can race ahead of the mode-set bytes, so by the time the
    /// server's redraw is parsed, ghostty's modes are already correct.
    ///
    /// Focus is never injected directly: DECSET 1004 makes ghostty report the
    /// surface's real focus state to the remote, so a `tail -f` shell (mode
    /// off) receives nothing. A tmux gateway skips the trailer entirely; tmux
    /// owns pane focus and raw bytes would corrupt its control channel.
    ///
    /// Used by both the top-level `.trzsz` `.running` handler and the embedded
    /// `.shellLaunchedTrzsz` path (via `LocalShellSession.onEmbeddedTrzszReady`).
    /// When transport resume falls back to a fresh spawn, abandons any restored
    /// tmux projection and rejoins the ordinary saved-scrollback flow. Layout-
    /// deferred restores remain deferred until the correctly sized callback.
    /// A fresh shell must never be armed as a synthetic tmux control stream.
    func applyResumeTrailer(for trzszSession: TrzszSession) {
        // A restored tmux projection is valid only when tssh actually resumed
        // the old PTY. On fresh-spawn fallback the bytes already waiting in the
        // restore gate are a normal shell banner/prompt, not tmux control
        // records. Clear the gateway identity first so the ordinary restore
        // path replays saved ANSI and then releases those live shell bytes.
        // ROOTSHELL-TMUX (id=tmux-fresh-transport-fallback)
        if restoredWasTmuxGateway && !trzszSession.wasResumed {
            embeddedTrzszReachedRunning = true
            tmuxResumeGateReleaseTask?.cancel()
            tmuxResumeGateReleaseTask = nil
            tmuxResumeGateReleaseScheduled = false
            tmuxResumeWatchdog?.cancel()
            tmuxResumeWatchdog = nil
            removeAwaitingTmuxPlaceholders()
            pendingResumeTrailer = nil
            TmuxDebugLogger.shared.event(
                "RESUME",
                "transport fell back to fresh spawn; restoring as plain shell gw=\(uuid.uuidString.prefix(8))")

            // The layout token remains true until a size callback claims it on
            // the main actor. If `.running` wins that race, leave the gate and
            // scrollback untouched; the sized callback will now take the normal
            // (non-tmux) path exactly once. ROOTSHELL-TMUX
            // (id=tmux-fresh-transport-fallback)
            if pendingScrollbackRestoreForLayout {
                scrollbackWrittenAwaitingTrailer = false
                return
            }

            if scrollbackWrittenAwaitingTrailer {
                // Layout already ran while the terminal still looked like a
                // restored gateway, so it intentionally skipped hidden-gateway
                // ANSI. We now know this is a fresh shell and can restore at
                // the established dimensions before releasing its live bytes.
                scrollbackWrittenAwaitingTrailer = false
                ScrollbackPersistenceManager.shared.restoreScrollback(for: self)
            } else {
                // Top-level `.trzsz` restoration uses the non-layout pending
                // flag; its ordinary helper atomically clears and finishes it.
                restoreScrollbackAfterAnimation()
            }
            return
        }

        var trailer: Data? = nil
        // A surviving surface already owns the current screen and negotiated
        // modes. Only a surface recreated from persistence needs saved bytes.
        let needsSurfaceRestore = pendingScrollbackRestore || pendingScrollbackRestoreForLayout || scrollbackWrittenAwaitingTrailer
        if trzszSession.wasResumed, needsSurfaceRestore,
           let snapshot = ScrollbackPersistenceManager.shared.terminalStateRestorationBytes(for: uuid) {
            // Includes primary/alternate cells, keyboard negotiation stacks,
            // margins, SGR, charsets and cursor state as one ordered replay.
            trailer = snapshot
        } else if trzszSession.wasResumed, needsSurfaceRestore {
            ResumeDebugLogger.shared.log("[Restore] legacy snapshot for \(uuid.uuidString.prefix(8)); full protocol state unavailable")
            var bytes = Data()
            let alternateScreen = ScrollbackPersistenceManager.shared.alternateScreenRestorationBytes(for: self.uuid)
            let wasAltScreen = alternateScreen != nil
            if let alternateScreen { bytes.append(alternateScreen) }
            if ScrollbackPersistenceManager.shared.wasMouseCaptureActive(for: self.uuid) {
                bytes.append(Data("\u{1b}[?1000h\u{1b}[?1002h\u{1b}[?1006h".utf8))
            }
            if ScrollbackPersistenceManager.shared.wasCursorKeyModeActive(for: self.uuid) {
                bytes.append(Data("\u{1b}[?1h".utf8))
            }
            // The live surface covers same-process reconnects whose flag was
            // never persisted. Parsing 1004h makes ghostty emit focus-in/out.
            let focusReporting = ScrollbackPersistenceManager.shared.wasFocusEventModeActive(for: self.uuid)
                || (surface.map { ghostty_surface_focus_event_mode($0) } ?? false)
            if focusReporting {
                bytes.append(Data("\u{1b}[?1004h".utf8))
            }
            // Virtually all TUI apps that use alternate screen also enable bracketed paste.
            if wasAltScreen {
                bytes.append(Data("\u{1b}[?2004h".utf8))
            }
            // Reset local cursor to default (block) since the server's PTY buffer
            // may contain stale DECSCUSR from the remote app's unfocused rendering
            // (e.g., Helix sends underline on focus-out).
            bytes.append(Data("\u{1b}[0 q".utf8))
            trailer = bytes.isEmpty ? nil : bytes
        }

        // Mark that `.running` has been observed so the layout-deferred restore
        // (if it fires after this point) can flush the gate atomically.
        embeddedTrzszReachedRunning = true

        if pendingScrollbackRestoreForLayout {
            // Path A: layout-deferred restore hasn't run yet (zero-sized view
            // race, or embedded trzsz raced ahead of layout). Stow the trailer
            // so the eventual layout-deferred restore appends it atomically
            // after the saved scrollback (inside `gate.finish`'s defer), not
            // directly to bufferedWriter ahead of it.
            pendingResumeTrailer = trailer
        } else if scrollbackWrittenAwaitingTrailer {
            // Path B (the common ordering for shellLaunchedTrzsz cold restart):
            // layout-deferred restore already wrote the saved scrollback but
            // kept the gate open because we hadn't reached `.running` yet.
            // Spinner frames, the embedded session's attach response, and the
            // resize-jiggle redraw have all been buffering in the gate since
            // then. Now we can write the trailer behind the scrollback and
            // finish the gate, producing the desired stream:
            //     saved-scrollback → trailer → buffered-server-output → live
            if !restoredWasTmuxGateway, let trailer, !trailer.isEmpty {
                outputPipeline.writeRestoreTrailer(trailer)
            }
            scrollbackWrittenAwaitingTrailer = false
            if restoredWasTmuxGateway {
                // The buffered server bytes are tmux control records. The core
                // viewer must be armed before these records leave the gate.
                releaseRestoredTmuxOutputGateWhenViewerIsArmed()
            } else {
                outputPipeline.finishScrollbackRestoreGate()
                // Everything the gate buffered while we waited for `.running`
                // lands now — hold the mute until it has actually drained.
                TerminalBellSuppressor.suppress(uuid, untilDrained: outputPipeline)
                didQueueScrollbackRestoreReplay(completeSnapshot: trailer.map(TerminalRestorationSnapshot.isReplay) ?? false)
            }
        } else {
            // Top-level `.trzsz` (pendingScrollbackRestore-driven) or any
            // other path where the gate has already been flushed normally.
            restoreScrollbackAfterAnimation(trailer: trailer)
        }
        // A restored tmux gateway is armed by the scrollback-gate release path
        // above, after its saved ANSI bytes drain and before buffered live
        // control records are allowed into Ghostty.
    }

    /// Ensures the restore replay's final cursor positioning is rendered after
    /// Ghostty has parsed the saved bytes and any gated live output, and
    /// keeps the surface from being saved until then.
    func didQueueScrollbackRestoreReplay(completeSnapshot: Bool = false) {
        let pipe = outputPipeline.bufferedWriter.pipePosition.pipe
        scrollbackRestoreReplayPipe = pipe
        scrollbackRestoreReplayGeneration &+= 1
        let generation = scrollbackRestoreReplayGeneration
        outputPipeline.notifyWhenOutputDrained { [weak self] in
            Task { @MainActor [weak self] in
                self?.flushPostScrollbackRestoreRender()
                // Drained only means written to the pipe.
                guard await self?.restoreReplayWasParsed(pipe: pipe, generation: generation) == true,
                      let self else { return }
                self.flushPostScrollbackRestoreRender()
                if completeSnapshot {
                    ScrollbackPersistenceManager.shared.didParseLateSnapshot(for: self)
                }
                self.scrollbackRestoreReplayPipe = nil
                #if targetEnvironment(macCatalyst)
                self.reopenedScrollback = nil
                #endif
            }
        }
    }

    /// True once Ghostty has parsed everything written to `pipe` so far.
    /// False if that can no longer happen or no longer matters: the surface
    /// and its pipe were replaced, or a newer replay owns the guard. There is
    /// no timeout, since a slow parse must not pass for a finished one.
    private func restoreReplayWasParsed(pipe: UInt64, generation: UInt64) async -> Bool {
        let written = outputPipeline.bufferedWriter.pipePosition.written
        var pause = Duration.milliseconds(2)
        while !Task.isCancelled {
            guard scrollbackRestoreReplayGeneration == generation, let surface,
                  outputPipeline.bufferedWriter.pipePosition.pipe == pipe else { return false }
            if ghostty_surface_parsed_bytes(surface) >= written { return true }
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, .milliseconds(250))
        }
        return false
    }

    private func flushPostScrollbackRestoreRender() {
        guard !Ghostty.isAppBackgroundedAtomic,
              !Ghostty.isSecureDrawProhibitedAtomic else { return }
        ghosttyApp?.appTick()
        if let surface {
            ghostty_surface_draw(surface)
        }
        // Sync the cached `@Published isMouseCaptured` mirror against ghostty's
        // C state once the scrollback replay (and any restore-time trailer
        // bytes such as DECSET 1000h for mouse mode) have been parsed. The
        // trailer is appended atomically to the saved scrollback inside the
        // restore gate, so by the time this fires the byte stream
        // saved-scrollback → trailer → buffered-live-output has all reached
        // ghostty in order, with no live data interleaved.
        updateMouseCaptureState()
    }
}

// MARK: - Session Error Handling

extension Ghostty.TerminalView {

    /// Handles session errors with consistent spinner cleanup and error display.
    /// For connection errors, plays a whimsical ASCII animation before showing the error.
    /// - Parameters:
    ///   - error: The error to store and display
    ///   - prefix: Optional prefix for the error message (e.g., "SSH Error", "Kubernetes Error")
    ///   - animated: Whether to show animated failure (default: true for connection errors)
    func handleSessionError(_ error: Error, prefix: String? = nil, animated: Bool = true) {
        self.error = error
        outputPipeline.cancelScrollbackRestoreGate()

        // If we were connecting from restore, show failure overlay
        if restorationState == .connectingFromRestore {
            restorationState = .failed(error.localizedDescription)
        }

        // Stop any running spinner animation and grab its cleanup sequence
        // (for multi-line spinner support), then clear the spinner first.
        let spinnerCleanup = connectionProgress.takeCleanupSequence()
        writeToGhostty(string: spinnerCleanup)

        if animated {
            // Play failure animation with quip for all errors
            failureAnimator = FailureAnimator()
            failureAnimator?.play(
                for: error,
                terminalWidth: Int(surfaceSize?.columns ?? 80),
                onFrame: { [weak self] output in
                    self?.writeToGhostty(string: output)
                },
                onComplete: { [weak self] in
                    guard let self = self else { return }
                    self.showFinalError(error, prefix: prefix)
                }
            )
        } else {
            showFinalError(error, prefix: prefix)
        }
    }

    /// Shows the final error message after animation completes
    private func showFinalError(_ error: Error, prefix: String?) {
        // Don't clear the animation - keep it visible with the quip
        failureAnimator = nil

        // Build error message (without prefix for cleaner look)
        let errorMessage = error.localizedDescription

        // Center the error message like the animation and quip
        let terminalWidth = Int(surfaceSize?.columns ?? 80)
        let padding = max(0, (terminalWidth - errorMessage.count) / 2)
        let centeredError = String(repeating: " ", count: padding) + errorMessage

        // Show error below the quip in the same dimmed style (no emoji, seamless with animation)
        let dimColor = "\u{1B}[2m"  // ANSI dim
        let reset = "\u{1B}[0m"

        writeToGhostty(string:
            "\r\n" +
            dimColor + centeredError + reset + "\r\n\r\n" +
            TerminalSequence.progressClear
        )
    }

    /// Clears the progress indicator and status line without displaying an error.
    /// Used when handling auth errors that trigger re-authentication flow.
    func clearProgressAndSpinner() {
        connectionProgress.clear()
    }
}

// MARK: - Post-Ready Session Behavior

extension Ghostty.TerminalView {
    /// The PTY is a shell. Drop only the binding installed for this launch.
    func noteMuxAutoStartFallback(_ type: MultiplexerType) {
        let tssh = TmuxController.gatewayTrzszSession(for: session)
        guard tssh?.wasResumed != true, (session as? MoshSession)?.wasResumed != true else { return }
        muxAutoStartFallback = .shell
        if rawMultiplexer?.type == type { rawMultiplexer = nil }
        if passthroughMultiplexer?.type == type { passthroughMultiplexer = nil }
        if type == .tmux, connectionConfig.sshConfigForHistory?.tmuxAutoMode == .control {
            tssh?.disableControlModeKeepPendingInput()
        }
        AgentAttentionCenter.shared.topologyDidChange()
        NotificationCenter.default.post(name: .muxAutoStartDidFallback, object: self, userInfo: ["type": type])
    }

    /// Records a multiplexer this connection is configured to start, so agent
    /// detection can stand down on a surface that will hold many logical
    /// windows. Deliberately separate from `sendLaunchCommandIfConfigured`,
    /// which bails early for resumed and exec sessions — a resumed session's
    /// multiplexer is still running, so the binding must survive those paths.
    /// (id=agent-attention-raw-mux)
    func applyConfiguredMultiplexerBinding() {
        let resumed = TmuxController.gatewayTrzszSession(for: session)?.wasResumed == true
            || (session as? MoshSession)?.wasResumed == true
        muxAutoStartFallback.sessionReady(resumed: resumed)
        guard let sshConfig = connectionConfig.sshConfigForHistory else { return }

        if let target = sshConfig.muxResumeTarget {
            if !target.controlMode {
                if target.type.ownsAlternateScreen {
                    bindRawMultiplexer(target.type, sessionName: target.sessionName, tmuxSocket: target.tmuxSocket,
                                       tmuxSocketSelector: target.configuredTmuxSocket)
                } else {
                    bindPassthroughMultiplexer(target.type, sessionName: target.sessionName)
                }
            }
            return
        }

        guard muxAutoStartFallback != .shell else { return }

        // Keep zmx's transparent identity separate from raw multiplexer
        // bindings, since raw bindings also suppress agent attention.
        if sshConfig.zmxAutoEnable, let name = sshConfig.zmxSessionNameForConnection {
            bindPassthroughMultiplexer(.zmx, sessionName: name)
        }

        guard rawMultiplexer == nil else { return }

        // Auto-connect. Control mode gets its own surface per pane, so only
        // the plain mode collapses a whole session onto this one.
        if sshConfig.tmuxAutoEnable, sshConfig.tmuxAutoMode == .regular {
            bindRawMultiplexer(.tmux, sessionName: sshConfig.tmuxSessionNameForConnection,
                               tmuxSocket: sshConfig.tmuxSocketForResume)
            return
        }

        if sshConfig.herdrAutoEnable {
            bindRawMultiplexer(.herdr, sessionName: sshConfig.herdrSessionNameForConnection)
            return
        }

        // A configured launch/remote command that is itself a multiplexer.
        let configured = [sshConfig.launchCommand, sshConfig.remoteCommand]
            .compactMap { $0 }
        for command in configured {
            if let type = Self.rawMultiplexerType(launching: command) {
                bindRawMultiplexer(type, sessionName: nil, tmuxSocket: TmuxSocketIdentity.fromStartupCommand(command))
                return
            }
        }
    }

    /// Sets the binding and re-runs monitor reconcile, so a pane that already
    /// published an agent card before the multiplexer was known drops it.
    ///
    /// Binds only multiplexers that own the alternate screen; raw bindings
    /// suppress agent attention until ownership is released.
    func bindRawMultiplexer(_ type: MultiplexerType, sessionName: String?, tmuxSocket: TmuxSocketIdentity? = .defaultServer,
                           tmuxSocketSelector: TmuxSocketIdentity? = nil) {
        guard type.ownsAlternateScreen else { return }
        guard rawMultiplexer == nil else { return }
        rawMultiplexer = .init(type: type, sessionName: sessionName, tmuxSocket: tmuxSocket,
                              tmuxSocketSelector: tmuxSocketSelector)
        AgentAttentionCenter.shared.topologyDidChange()
    }

    /// Records a transparent multiplexer identity without affecting agent
    /// attention. The session name is required because it cannot be inferred
    /// safely from a host with multiple sessions.
    func bindPassthroughMultiplexer(_ type: MultiplexerType, sessionName: String) {
        guard !type.ownsAlternateScreen else { return }
        guard passthroughMultiplexer == nil else { return }
        passthroughMultiplexer = .init(type: type, sessionName: sessionName)
    }

    /// Points reconnect and relaunch at the zmx session this pane switched to.
    func recordZmxResumeTarget(sessionName: String) {
        guard let target = MuxSessionTarget(type: .zmx, sessionName: sessionName) else { return }
        switch connectionConfig {
        case .ssh(let config):
            connectionConfig = .ssh(config.resumingMultiplexer(target))
        case .trzsz(var config):
            config.sshConfig = config.sshConfig.resumingMultiplexer(target)
            connectionConfig = .trzsz(config)
        default:
            break
        }
    }

    /// Maps a configured command to the multiplexer it starts, or nil when it
    /// starts none. Matches the command word only — an explicit table, never a
    /// substring search, so an unrelated command mentioning "tmux" is not a
    /// multiplexer. `tmux -CC` is excluded: control mode is app-driven.
    static func rawMultiplexerType(launching command: String) -> MultiplexerType? {
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let executable = words.first(where: { !$0.contains("=") }) else { return nil }
        let name = (executable as NSString).lastPathComponent

        switch name {
        case "tmux":
            return words.contains("-CC") ? nil : .tmux
        case "zellij":
            return .zellij
        case "herdr":
            return .herdr
        case "byobu", "byobu-tmux":
            // byobu is a front-end over tmux (it takes no -CC of its own).
            // `byobu` can also be screen-backed, so the type is a best
            // guess: it is sound for suppression, which is all it drives
            // today, but the out-of-band classification tier must verify the
            // backend rather than assume tmux commands will work.
            return .tmux
        default:
            return nil
        }
    }

    /// Sends tmux auto-connect and/or the configured launch command as terminal input after session ready.
    /// Re-fires on reconnect (flag is reset by TerminalSessionController).
    func sendLaunchCommandIfConfigured() {
        guard !hasSentLaunchCommand else { return }
        hasSentLaunchCommand = true

        let sshConfig = connectionConfig.sshConfigForHistory
        let multiplexerAutoEnabled = (sshConfig?.tmuxAutoEnable ?? false) || (sshConfig?.herdrAutoEnable ?? false)
            || (sshConfig?.zmxAutoEnable ?? false)
        let launchCommand = sshConfig?.launchCommand

        // Skip for resumed sessions - the remote shell already has tmux/commands running
        if let trzszSession = session as? TrzszSession, trzszSession.wasResumed { return }
        if let moshSession = session as? MoshSession, moshSession.wasResumed { return }

        // Skip for exec sessions — remote command runs via exec request, no interactive shell
        if let remoteCommand = sshConfig?.remoteCommand, !remoteCommand.isEmpty { return }
        if sshConfig?.launchCommandMode == .initialCommandWithPTY { return }

        // Launch command (all session types)
        // Note: tmux/herdr auto-connect is handled via SSH exec request for all session types
        // (SSHSession, CitadelSSHSession, TrzszSession) — no terminal input needed.
        if let launchCommand, !launchCommand.isEmpty {
            // Return is CR; Windows consoles don't submit on LF.
            let commandWithReturn = launchCommand
                .replacingOccurrences(of: "\r\n", with: "\r")
                .replacingOccurrences(of: "\n", with: "\r") + "\r"
            if let data = commandWithReturn.data(using: .utf8) {
                let charCount = launchCommand.count
                if multiplexerAutoEnabled {
                    // Delay to let the multiplexer start before sending launch command
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(500))
                        Ghostty.logger.info("Sending launch command (\(charCount) chars) after multiplexer delay")
                        self?.invalidateWritingAssistance()
                        self?.session?.sendInput(data)
                    }
                } else {
                    Ghostty.logger.info("Sending launch command (\(charCount) chars)")
                    invalidateWritingAssistance()
                    session?.sendInput(data)
                }
            }
        }
    }
}

// MARK: - Multiplexer Session Discovery (tmux + zellij + herdr)

extension Ghostty.TerminalView {

    private func startSessionDiscoveryTask(
        allowSessionPickerOverlay: Bool,
        manual: Bool = false,
        operation: @escaping @MainActor () async throws -> SessionDiscoveryResult
    ) {
        sessionDiscoveryTask?.cancel()

        // A manual run shows the card before the scan finishes, so a request the
        // user made deliberately is never silent for the scan's several seconds.
        if manual { presentManualSessionDiscovery(.searching) }

        sessionDiscoveryTask = Task { @MainActor [weak self] in
            if !manual {
                // Brief delay to let shell prompt render
                try? await Task.sleep(for: .milliseconds(300))
            }

            guard let self = self else { return }
            guard !Task.isCancelled else { return }

            do {
                var result = try await operation()
                self.discoveredMultiplexerSwipeBindings = result.swipeBindings
                // herdr-core rides an exec channel this terminal may not have (Mosh).
                // So does Rex, on a stream-local channel.
                if !self.allowsHerdrControlDiscoveryAttach,
                   result.types.contains(.herdrCore) || result.types.contains(.rex) {
                    result = SessionDiscoveryResult(
                        sessions: result.sessions.filter { $0.type != .herdrCore && $0.type != .rex },
                        types: result.types.subtracting([.herdrCore, .rex]),
                        swipeBindings: result.swipeBindings)
                }
                // Manual discovery may focus sessions on either server already
                // open, but a single carrying shell cannot host a second one.
                if let current = RexController.controller(forGateway: self.uuid), result.types.contains(.rex) {
                    let sessions = result.sessions.filter { session in
                        guard session.type == .rex else { return true }
                        guard manual else { return false }
                        let target = RexEndpoint.target(ssh: self.connectionConfig.underlyingSSHConfig,
                                                        kind: session.rexKind, socketPath: session.rexSocketPath)
                        return RexController.reusableController(
                            for: target, on: current, instanceID: session.rexInstanceID,
                            hostLabel: session.rexHostLabel) != nil
                    }
                    result = SessionDiscoveryResult(
                        sessions: sessions,
                        types: sessions.contains { $0.type == .rex } ? result.types : result.types.subtracting([.rex]),
                        swipeBindings: result.swipeBindings)
                }

                guard !Task.isCancelled else { return }
                guard allowSessionPickerOverlay else { return }
                // A manual run owns the card already: it overrides the typing
                // guard the user just tripped by invoking the command, and keeps
                // the card to report an empty result.
                if !manual {
                    guard !self.hasUserTyped else { return }
                    guard !result.sessions.isEmpty else { return }
                }

                self.sessionDiscoveryPlaceholder = result.sessions.isEmpty ? .empty : nil
                self.discoveredSessions = result.sessions
                self.discoveredSessionTypes = result.types
                self.sessionSelectionIndex = 0
                self.tmuxDiscoveryAttachMode = self.preferredTmuxDiscoveryAttachMode
                self.herdrDiscoveryAttachMode = self.preferredHerdrDiscoveryAttachMode
            } catch {
                Ghostty.logger.debug("Session discovery skipped: \(error.localizedDescription)")
                guard manual, !Task.isCancelled else { return }
                // Report the failure rather than passing it off as an empty host:
                // a timeout or auth failure is the user's to act on.
                self.sessionDiscoveryPlaceholder = .failed
            }
        }
    }

    /// Raises the picker on a manual run with no rows: spinning while the scan
    /// runs, or settled on the reason there is nothing to show.
    private func presentManualSessionDiscovery(_ placeholder: SessionDiscoveryPlaceholder) {
        // An early-return state must not be overwritten by a connect-time scan
        // that is still in flight, e.g. when a setting changed mid-scan.
        sessionDiscoveryTask?.cancel()
        sessionDiscoveryTask = nil
        sessionDiscoveryIsManual = true
        sessionDiscoveryPlaceholder = placeholder
        discoveredSessions = []
        discoveredSessionTypes = []
        sessionSelectionIndex = 0
        tmuxDiscoveryAttachMode = preferredTmuxDiscoveryAttachMode
        herdrDiscoveryAttachMode = preferredHerdrDiscoveryAttachMode
    }

    /// Whether the discovery picker has rows to navigate. A manual run presents the
    /// card with an empty list while searching or to report nothing found, and that
    /// card must not swallow Return/arrows from the key-command handlers.
    var hasDiscoveredSessionRows: Bool {
        guard let discoveredSessions else { return false }
        return !discoveredSessions.isEmpty
    }

    /// A shell-launched SSH connection still owns an exec channel.
    private var discoverySSHSession: CitadelSSHSession? {
        #if !targetEnvironment(macCatalyst)
        if let local = session as? LocalShellSession { return local.embeddedSSHSession as? CitadelSSHSession }
        #endif
        return session as? CitadelSSHSession
    }

    /// Whether this surface can run multiplexer discovery at all: the Catalyst
    /// local shell, or an SSH-backed session reachable by an exec channel.
    /// Mirrors the early returns in `discoverSessionsIfConfigured`.
    var supportsSessionDiscovery: Bool {
        #if STANDALONE && targetEnvironment(macCatalyst)
        if session is CatalystLocalShellSession, case .local = connectionConfig { return true }
        #endif
        guard connectionConfig.sshConfigForHistory != nil else { return false }
        return discoverySSHSession != nil || TmuxController.gatewayTrzszSession(for: session) != nil || session is MoshSession
    }

    /// Discovers multiplexer sessions (tmux, zellij, herdr, zmx) on the active host or local shell.
    /// Called after the session reports it is ready for input.
    ///
    /// `manual` marks a run the user asked for from the Tabs menu, a keybind, or
    /// the terminal context menu. It still honours the per-multiplexer discovery
    /// settings, but bypasses automatic local/remote discovery settings and
    /// every condition that suppresses the picker, and
    /// always reports back rather than failing silently.
    func discoverSessionsIfConfigured(manual: Bool = false) {
        // Check which discoveries are enabled (default to true for all)
        let store = SettingsStore.shared
        let tmuxEnabled = store.value(Settings.Multiplexer.tmuxSessionDiscovery)
        let zellijEnabled = store.value(Settings.Multiplexer.zellijSessionDiscovery)
        let herdrEnabled = store.value(Settings.Multiplexer.herdrSessionDiscovery)
        let zmxEnabled = store.value(Settings.Multiplexer.zmxSessionDiscovery)
        let herdrCoreEnabled = store.value(Settings.Multiplexer.herdrCoreSessionDiscovery)
        let rexEnabled = store.value(Settings.Multiplexer.rexSessionDiscovery)

        guard tmuxEnabled || zellijEnabled || herdrEnabled || zmxEnabled || herdrCoreEnabled || rexEnabled else {
            if manual { presentManualSessionDiscovery(.disabled) }
            return
        }

        if manual, !supportsSessionDiscovery {
            presentManualSessionDiscovery(.unsupported)
            return
        }

        #if STANDALONE && targetEnvironment(macCatalyst)
        if session is CatalystLocalShellSession, case .local = connectionConfig {
            let localEnabled = store.value(Settings.Multiplexer.localSessionDiscovery)
            guard localEnabled || manual else { return }

            let allowSessionPickerOverlay = true
            let skipTmuxSessions = !tmuxEnabled
            let skipZellijSessions = !zellijEnabled
            let skipHerdrSessions = !herdrEnabled
            let skipZmxSessions = !zmxEnabled
            let discoverTmuxBindings = tmuxEnabled
            let discoverZellijBindings = zellijEnabled
            let workingDirectory = connectionConfig.workingDirectory

            startSessionDiscoveryTask(allowSessionPickerOverlay: allowSessionPickerOverlay, manual: manual) {
                try await SessionDiscoveryRunner.discoverLocally(
                    workingDirectory: workingDirectory,
                    skipTmuxSessions: skipTmuxSessions,
                    skipZellijSessions: skipZellijSessions,
                    skipHerdrSessions: skipHerdrSessions,
                    skipZmxSessions: skipZmxSessions,
                    discoverTmuxBindings: discoverTmuxBindings,
                    discoverZellijBindings: discoverZellijBindings
                )
            }
            return
        }
        #endif

        guard let sshConfig = connectionConfig.sshConfigForHistory else {
            if manual { presentManualSessionDiscovery(.unsupported) }
            return
        }
        let remoteEnabled = store.value(Settings.Multiplexer.remoteSessionDiscovery)
        guard remoteEnabled || manual else { return }

        let hasLaunchCommand = !(sshConfig.launchCommand?.isEmpty ?? true)
        let hasRemoteCommand = !(sshConfig.remoteCommand?.isEmpty ?? true)
        let wasResumed = (session as? TrzszSession)?.wasResumed == true || (session as? MoshSession)?.wasResumed == true

        // Keep background binding discovery on even when the session picker overlay
        // is suppressed by explicit post-connect behavior, resumed sessions, or
        // multiplexer auto-start. Auto-start suppresses the picker for ALL
        // multiplexer types: the connection is already committed to a
        // multiplexer, so sessions of another type must not pop the picker
        // over its freshly started UI.
        //
        // A manual run overrides all of it: the user asked for the picker, so an
        // already-started multiplexer or launch command must not swallow it.
        let multiplexerAutoStart = sshConfig.muxResumeTarget != nil
            || sshConfig.tmuxAutoEnable || sshConfig.herdrAutoEnable || sshConfig.zmxAutoEnable
            || sshConfig.herdrCoreAutoEnable || sshConfig.rexAutoEnable
        let allowSessionPickerOverlay = manual
            || (!hasLaunchCommand && !hasRemoteCommand && !wasResumed && !multiplexerAutoStart)
        let skipTmuxSessions = !tmuxEnabled || !allowSessionPickerOverlay
        let skipZellijSessions = !zellijEnabled || !allowSessionPickerOverlay
        let skipHerdrSessions = !herdrEnabled || !allowSessionPickerOverlay
        let skipZmxSessions = !zmxEnabled || !allowSessionPickerOverlay
        let discoverTmuxBindings = tmuxEnabled
        let discoverZellijBindings = zellijEnabled

        guard discoverTmuxBindings || discoverZellijBindings || !skipTmuxSessions
            || !skipZellijSessions || !skipHerdrSessions || !skipZmxSessions
            || ((herdrCoreEnabled || rexEnabled) && allowSessionPickerOverlay) else {
            return
        }

        // Determine discovery strategy:
        // - CitadelSSHSession: reuse existing client (fast, no extra connection)
        // - TrzszSession: run over the tssh transport (no second authentication)
        // - MoshSession: create temporary connection using SSHConfig
        let citadelSession = discoverySSHSession
        let trzszSession = TmuxController.gatewayTrzszSession(for: session)

        // Only support SSH-based sessions
        guard citadelSession != nil || trzszSession != nil || session is MoshSession else { return }

        // Route a keyboard-interactive challenge during a temporary discovery
        // connection (Mosh) to the shared prompt sheet, so a PAM/OTP/2FA
        // host can re-authenticate for discovery instead of failing. Captured
        // weakly so the escaping discovery task doesn't retain the terminal view.
        let discoveryKeyboardInteractive: (KeyboardInteractiveChallenge) async -> [String]? = { [weak self] challenge in
            guard let self else { return nil }
            if let callback = self.onKeyboardInteractiveChallengeRequired {
                return await callback(challenge, self)
            }
            return nil
        }

        startSessionDiscoveryTask(allowSessionPickerOverlay: allowSessionPickerOverlay, manual: manual) {
            if let citadelSession {
                return try await SessionDiscoveryRunner.discover(
                    using: citadelSession,
                    skipTmuxSessions: skipTmuxSessions,
                    skipZellijSessions: skipZellijSessions,
                    skipHerdrSessions: skipHerdrSessions,
                    skipZmxSessions: skipZmxSessions,
                    discoverTmuxBindings: discoverTmuxBindings,
                    discoverZellijBindings: discoverZellijBindings
                )
            }

            if let trzszSession {
                return try await SessionDiscoveryRunner.discover(
                    using: trzszSession,
                    skipTmuxSessions: skipTmuxSessions,
                    skipZellijSessions: skipZellijSessions,
                    skipHerdrSessions: skipHerdrSessions,
                    skipZmxSessions: skipZmxSessions,
                    discoverTmuxBindings: discoverTmuxBindings,
                    discoverZellijBindings: discoverZellijBindings
                )
            }

            // Resolve saved passwords/keys before creating temporary connection
            let resolvedConfig = try await sshConfig.resolvedConfig()
            return try await SessionDiscoveryRunner.discover(
                using: resolvedConfig,
                skipTmuxSessions: skipTmuxSessions,
                skipZellijSessions: skipZellijSessions,
                skipHerdrSessions: skipHerdrSessions,
                skipZmxSessions: skipZmxSessions,
                discoverTmuxBindings: discoverTmuxBindings,
                discoverZellijBindings: discoverZellijBindings,
                onKeyboardInteractiveChallenge: discoveryKeyboardInteractive
            )
        }
    }

    /// Dismisses the session discovery overlay.
    func dismissSessionDiscovery() {
        discoveredSessions = nil
        discoveredSessionTypes = []
        sessionDiscoveryIsManual = false
        sessionDiscoveryPlaceholder = nil
        tmuxDiscoveryAttachMode = .regular
        herdrDiscoveryAttachMode = .regular
        sessionDiscoveryTask?.cancel()
        sessionDiscoveryTask = nil
    }

    /// Dismisses the session discovery overlay when it is currently presented.
    /// Returns true when the caller should consume the Escape that triggered it.
    @discardableResult
    func dismissSessionDiscoveryIfPresented() -> Bool {
        guard discoveredSessions != nil else { return false }
        dismissSessionDiscovery()
        return true
    }

    /// Whether this terminal can start a tmux control-mode client from discovery.
    var allowsTmuxControlDiscoveryAttach: Bool {
        switch connectionConfig {
        case .ssh, .shellLaunchedSSH, .trzsz, .shellLaunchedTrzsz:
            return true
        case .local:
            // The macOS local shell runs a real pty, so it can carry a -CC
            // control stream just like SSH. The ios_system shell cannot.
            #if targetEnvironment(macCatalyst)
            return session is CatalystLocalShellSession
            #else
            return false
            #endif
        default:
            return false
        }
    }

    private var preferredTmuxDiscoveryAttachMode: TmuxAutoMode {
        allowsTmuxControlDiscoveryAttach ? TmuxAutoMode.persistedDiscoveryAttachMode : .regular
    }

    private var preferredHerdrDiscoveryAttachMode: HerdrAutoMode {
        allowsHerdrControlDiscoveryAttach ? HerdrAutoMode.persistedDiscoveryAttachMode : .regular
    }

    /// Moves session selection by delta, wrapping around.
    func moveSessionSelection(by delta: Int) {
        guard let sessions = discoveredSessions, !sessions.isEmpty else { return }
        sessionSelectionIndex = (sessionSelectionIndex + delta + sessions.count) % sessions.count
    }

    /// Attaches to the currently highlighted session.
    func selectHighlightedSession() {
        guard let sessions = discoveredSessions,
              sessions.indices.contains(sessionSelectionIndex) else { return }
        attachToSession(sessions[sessionSelectionIndex])
    }

    /// Selects a session by matching the digit to the session name.
    /// Returns true if a matching session was found.
    @discardableResult
    func selectSessionByDigit(_ digit: Int) -> Bool {
        guard let sessions = discoveredSessions else { return false }
        let digitStr = String(digit)
        guard let index = sessions.firstIndex(where: { $0.name == digitStr }) else { return false }
        if hasUserTyped {
            sessionSelectionIndex = index
        } else {
            attachToSession(sessions[index])
        }
        return true
    }

    /// Sends the appropriate attach command and dismisses the overlay.
    func attachToSession(_ session: MultiplexerSession) {
        let escapedName = session.name.shellEscapedForDoubleQuotes
        // Wrap in sh -c for portability across all login shells (bash, zsh, fish, csh).
        // $PATH expands inside sh, not the outer shell.
        let attachCommand: String
        switch session.type {
        case .tmux:
            let controlMode = tmuxDiscoveryAttachMode == .control && allowsTmuxControlDiscoveryAttach
            let cc = controlMode ? "-CC " : ""
            attachCommand = "tmux \(cc)attach -t \"\(escapedName)\""
            // Control mode projects each pane onto its own surface, so only a
            // plain attach turns this one surface into a multi-window view.
            if !controlMode {
                bindRawMultiplexer(.tmux, sessionName: session.name)
            }
        case .zellij:
            attachCommand = "zellij attach \"\(escapedName)\""
            bindRawMultiplexer(.zellij, sessionName: session.name)
        case .herdr:
            // Control mode keeps this shell and drives herdr over its own
            // exec channel; nothing is typed into the pty.
            if herdrDiscoveryAttachMode == .control, allowsHerdrControlDiscoveryAttach {
                startHerdrControlMode(sessionName: session.name)
                dismissSessionDiscovery()
                return
            }
            // Attach-or-create: resurrects a stopped session by spawning its
            // server. "default" is the literal name of the default session.
            attachCommand = "herdr session attach \"\(escapedName)\""
            bindRawMultiplexer(.herdr, sessionName: session.name)
        case .herdrCore:
            // Like herdr control mode: the shell stays, the list rides its
            // own exec channel.
            if allowsHerdrControlDiscoveryAttach {
                startHerdrCore(sessionName: nil)
            }
            dismissSessionDiscovery()
            return
        case .rex:
            // Nothing is typed: this pane's connection carries the server
            // and the chosen session's windows open as tabs.
            if allowsHerdrControlDiscoveryAttach {
                startRex(sessionLabel: nil, sessionID: session.rexSessionID,
                         kind: session.rexKind, socketPath: session.rexSocketPath, instanceID: session.rexInstanceID,
                         hostLabel: session.rexHostLabel)
            }
            dismissSessionDiscovery()
            return
        case .zmx:
            // zmx is transparent, so preserve its identity without suppressing
            // the inner program's agent state. Clear the prefix because the
            // discovered name is already the fully resolved socket name.
            attachCommand = "ZMX_SESSION_PREFIX= zmx attach \"\(escapedName)\""
            bindPassthroughMultiplexer(.zmx, sessionName: session.name)

            // Use the reported directory until OSC 7 provides a fresher value.
            if let cwd = session.workingDirectory, cwd.hasPrefix("/") {
                handlePwdChange(cwd)
            }
        }
        let command = multiplexerAttachInputLine(attachCommand)
        if session.type == .zmx, userOverrideTitle == nil {
            // Preserve the session name until a real OSC 2 title arrives;
            // suppress the shell's one-shot command echo.
            title = session.name
            pendingCommandEcho = (
                command: command.trimmingCharacters(in: .whitespacesAndNewlines),
                until: Date().addingTimeInterval(Self.commandEchoTitleWindow)
            )
        }
        if let data = command.data(using: .utf8) {
            sendUserInput(data)
        }
        dismissSessionDiscovery()
    }

    private func multiplexerAttachInputLine(_ attachCommand: String) -> String {
        let script = "\(SSHConfig.remoteExecPathPrefix)\(attachCommand)"
        return LoginShellCommand.runInPOSIXShell(script) + "\n"
    }
}

// MARK: - Session Monitoring

extension Ghostty.TerminalView {

    func manualReconnect() {
        sessionController.manualReconnect()
    }

    /// Tries again if auto-reconnect gave up. A tmux pane retries its gateway,
    /// a Rex pane its connection.
    func retryIfReconnectGaveUp() -> Bool {
        if isRexPane {
            guard let controller = RexController.controller(for: self), case .failed = controller.phase else { return false }
            controller.retryNow()
            return true
        }
        let owner = tmuxPaneBinding.flatMap {
            TmuxWindowRegistry.gatewayView(ownerTerminalUUID: $0.parentUUID)
        } ?? self
        guard case .manualReconnectRequired = owner.reconnectionManager?.state else { return false }
        owner.manualReconnect()
        return true
    }

    func cancelReconnection() {
        sessionController.cancelReconnection()
    }

    /// Monitors Ghostty's response pipe for terminal responses (e.g., cursor position queries)
    /// and forwards them back to the session for bidirectional terminal communication.
    /// Works with both SSH and Catalyst local shell sessions.
    ///
    /// Uses event-driven DispatchSource instead of polling for better performance.
    /// This helps drain the termio mailbox faster during heavy I/O from apps like zellij,
    /// reducing the chance of queue saturation that can cause main thread deadlocks.
    func startTerminalResponseMonitoring(for session: TerminalSession) {
        sessionController.startTerminalResponseMonitoring(for: session)
    }

    /// Starts a 2-second timer to track sustained SSH/Mosh connections for history
    func startConnectionSuccessTimer() {
        sessionController.startConnectionSuccessTimer(connectionConfig: connectionConfig)
    }
}
