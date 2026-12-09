//
//  TerminalView+TypingPrediction.swift
//  rootshell
//
//  Typing prediction for SSH and tssh sessions, the multiplexer panes they
//  carry (herdr control mode, herdr-core, tmux control mode) and Rex panes on
//  a remote server: the terminal
//  draws typed text before the server echoes it and checks it as output
//  arrives. SSH sessions report server receipt of typed input
//  (SSHPredictionAckProbe). Everything else is timed from the echo: tssh runs
//  over UDP with no ordered receipt, and a pane's keys share its gateway's
//  stream with pastes and other commands, so no receipt can be tied to one key.
//

import Foundation
import Combine
import GhosttyKit

extension Ghostty.TerminalView {
    func setupTypingPrediction() {
        let observer = NotificationCenter.default.addObserver(forName: .settingsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTypingPrediction() }
        }
        cancellables.insert(AnyCancellable { NotificationCenter.default.removeObserver(observer) })
    }

    /// Apply the mode this view's session should use, if it changed. Cheap
    /// enough to call before every input.
    func refreshTypingPrediction() {
        guard let surface else { return }
        let mode = resolvedTypingPredictionMode
        if mode != GHOSTTY_PREDICTION_OFF {
            // The echo round trip above which predictions show. The surface
            // keeps it for a prediction engine it has yet to make.
            let cutoff = SettingsStore.shared.value(Settings.Connections.typingPredictionCutoff)
            if cutoff != typingPredictionCutoff {
                typingPredictionCutoff = cutoff
                ghostty_surface_set_prediction_show_threshold(surface, UInt32(clamping: cutoff))
            }
            let underline = SettingsStore.shared.value(Settings.Connections.typingPredictionUnderline)
            if underline != typingPredictionUnderline {
                typingPredictionUnderline = underline
                ghostty_surface_set_prediction_underline(surface, underline)
            }
        }
        let ackSession = mode == GHOSTTY_PREDICTION_ACKED ? typingPredictionRemoteSession as? CitadelSSHSession : nil
        guard mode != typingPredictionMode || ackSession !== typingPredictionAckSession
            || surface != typingPredictionSurface else { return }

        typingPredictionAckSession?.stopPredictionAck()
        typingPredictionAckSession = ackSession
        typingPredictionMode = mode
        typingPredictionSurface = surface
        ghostty_surface_set_prediction(surface, mode)

        typingPredictionAckGeneration &+= 1
        guard let ackSession else { return }
        let generation = typingPredictionAckGeneration
        ackSession.startPredictionAck(
            onAck: { [weak self] sentBefore, rtt in
                Task { @MainActor [weak self] in
                    guard let self, self.typingPredictionAckGeneration == generation,
                          let surface = self.surface else { return }
                    ghostty_surface_prediction_ack(surface, sentBefore, rtt)
                }
            },
            onFailure: { [weak self, weak ackSession] in
                // The server ignores keepalives: time this session instead.
                Task { @MainActor [weak self, weak ackSession] in
                    guard let self, self.typingPredictionAckGeneration == generation else { return }
                    self.typingPredictionAckFailedSession = ackSession
                    self.refreshTypingPrediction()
                }
            }
        )
    }

    /// The session is being replaced; drop its predictions.
    func resetTypingPrediction() {
        typingPredictionAckSession?.stopPredictionAck()
        typingPredictionAckSession = nil
        typingPredictionAckGeneration &+= 1
        // A surface that never predicted has nothing to drop, and asking
        // would wait on its renderer.
        if let surface, surface == typingPredictionSurface, typingPredictionMode != GHOSTTY_PREDICTION_OFF {
            ghostty_surface_set_prediction(surface, GHOSTTY_PREDICTION_OFF)
        }
        typingPredictionMode = GHOSTTY_PREDICTION_OFF
        typingPredictionSurface = surface
    }

    /// Typed bytes the view sends to the session (or, for a tmux pane, the
    /// pane surface) itself, outside the terminal's key encoder. Call before
    /// sending. Paste never comes here.
    func noteTypingPredictionInput(_ data: Data) {
        refreshTypingPrediction()
        guard typingPredictionMode != GHOSTTY_PREDICTION_OFF, !dictationDelivering,
              !data.isEmpty, let surface else { return }
        let wantsReceipt = ghostty_surface_prediction_begin_input(surface)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            ghostty_surface_prediction_input(surface, base.assumingMemoryBound(to: CChar.self), UInt(data.count))
        }
        if wantsReceipt, let ackSession = typingPredictionAckSession {
            let sentBefore = SSHPredictionAckProbe.now()
            if responseReceiptTracker?.deferIfPipeReceiptsPending(sentBefore: sentBefore) != true {
                ackSession.requestPredictionReceipt(sentBefore: sentBefore)
            }
        }
    }

    /// A key is about to go through the terminal's key encoder, which notes
    /// it for prediction itself and publishes the receipt offset and timestamp
    /// into the surface's receipt ring before writing the encoded key bytes.
    func noteTypingPredictionKey(mayCarryInput: Bool) {
        refreshTypingPrediction()
        guard mayCarryInput, typingPredictionMode != GHOSTTY_PREDICTION_OFF, let surface else { return }
        _ = ghostty_surface_prediction_begin_input(surface)
    }

    private var resolvedTypingPredictionMode: ghostty_prediction_mode_e {
        guard SettingsStore.shared.value(Settings.Connections.typingPrediction),
              !isLiveMultiplexerGateway else { return GHOSTTY_PREDICTION_OFF }
        if isRexPane {
            return typesToRemoteRexServer ? GHOSTTY_PREDICTION_DEADLINE : GHOSTTY_PREDICTION_OFF
        }
        if isMultiplexerPane || isHerdrCorePane {
            return typesThroughRemoteGateway ? GHOSTTY_PREDICTION_DEADLINE : GHOSTTY_PREDICTION_OFF
        }
        guard let remote = typingPredictionRemoteSession, remote.isRunning else { return GHOSTTY_PREDICTION_OFF }
        if let ssh = remote as? CitadelSSHSession {
            // Nothing before the connection is up: that's where passwords go.
            guard ssh.canReportPredictionReceipt else { return GHOSTTY_PREDICTION_OFF }
            return ssh === typingPredictionAckFailedSession ? GHOSTTY_PREDICTION_DEADLINE : GHOSTTY_PREDICTION_ACKED
        }
        return GHOSTTY_PREDICTION_DEADLINE
    }

    /// This pane's keys reach its program, and its gateway is a live SSH or
    /// tssh connection: a local gateway has no latency to hide.
    private var typesThroughRemoteGateway: Bool {
        let gateway: Ghostty.TerminalView?
        if let binding = tmuxPaneBinding {
            // The uuid check rejects a reused surface address
            // (id=tmux-stale-parent-surface).
            guard !tmuxPaneRetired, let view = ghosttyApp?.surfaceView(for: binding.parentSurface),
                  view.uuid == binding.parentUUID, view.tmuxController?.isActive == true else { return false }
            gateway = view
        } else if isHerdrPane {
            // Fallback mode shows the server's own rendering of the pane,
            // which leaves nothing local to predict against.
            guard let pane = session as? HerdrPaneSession, pane.isRunning, pane.attachId != nil,
                  let controller = HerdrController.controller(for: self), controller.mode == .raw else { return false }
            gateway = controller.gateway
        } else {
            guard let pane = session as? HerdrCorePaneSession, pane.isRunning, pane.streamChannel != nil else { return false }
            gateway = HerdrCoreController.controller(for: self)?.gateway
        }
        return gateway?.typingPredictionRemoteSession?.isRunning == true
    }

    /// This pane shows a Rex block whose stream is live, and the server is
    /// across a network. Timed like the other panes: a key's answer comes on
    /// the control connection and its echo on the block's own, so the two
    /// are not ordered against each other and no receipt can be used.
    private var typesToRemoteRexServer: Bool {
        guard let pane = session as? RexPaneSession, pane.isRunning, pane.isStreamLive,
              let controller = RexController.controller(for: self), controller.isActive else { return false }
        return controller.transport?.isRemote == true
    }

    /// The SSH or tssh session typed input reaches, direct or shell-launched.
    private var typingPredictionRemoteSession: TerminalSession? {
        switch session {
        case let ssh as CitadelSSHSession:
            return ssh
        case let tssh as TrzszSession:
            return tssh
        #if !targetEnvironment(macCatalyst)
        case let local as LocalShellSession:
            switch local.sessionMode {
            case .sshSession: return local.embeddedSSHSession as? CitadelSSHSession
            case .trzszSession: return local.embeddedTrzszSession
            default: return nil
            }
        #endif
        default:
            return nil
        }
    }
}
