//
//  TerminalView+TypingPrediction.swift
//  rootshell
//
//  Typing prediction for SSH and tssh sessions: the terminal draws typed text
//  before the server echoes it and checks it as output arrives. SSH sessions
//  report server receipt of typed input (SSHPredictionAckProbe); tssh runs
//  over UDP with no ordered receipt, so the terminal times it from the echo.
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
                Task { @MainActor in
                    guard let self, self.typingPredictionAckGeneration == generation,
                          let surface = self.surface else { return }
                    ghostty_surface_prediction_ack(surface, sentBefore, rtt)
                }
            },
            onFailure: { [weak self, weak ackSession] in
                // The server ignores keepalives: time this session instead.
                Task { @MainActor in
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
        typingPredictionMode = GHOSTTY_PREDICTION_OFF
        if let surface {
            ghostty_surface_set_prediction(surface, GHOSTTY_PREDICTION_OFF)
        }
        typingPredictionSurface = surface
    }

    /// Typed bytes the view sends to the session itself, outside the
    /// terminal's key encoder. Call before sending. Paste never comes here.
    func noteTypingPredictionInput(_ data: Data) {
        refreshTypingPrediction()
        guard typingPredictionMode != GHOSTTY_PREDICTION_OFF, !dictationDelivering,
              !data.isEmpty, let surface else { return }
        if ghostty_surface_prediction_begin_input(surface) {
            typingPredictionAckSession?.requestPredictionReceipt()
        }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            ghostty_surface_prediction_input(surface, base.assumingMemoryBound(to: CChar.self), UInt(data.count))
        }
    }

    /// A key is about to go through the terminal's key encoder, which notes
    /// it for prediction itself; its bytes reach the session afterwards.
    func noteTypingPredictionKey(mayCarryInput: Bool) {
        refreshTypingPrediction()
        guard mayCarryInput, typingPredictionMode != GHOSTTY_PREDICTION_OFF, let surface,
              ghostty_surface_prediction_begin_input(surface) else { return }
        typingPredictionAckSession?.requestPredictionReceipt()
    }

    private var resolvedTypingPredictionMode: ghostty_prediction_mode_e {
        guard SettingsStore.shared.value(Settings.Connections.typingPrediction),
              !isLiveMultiplexerGateway,
              let remote = typingPredictionRemoteSession, remote.isRunning else { return GHOSTTY_PREDICTION_OFF }
        if let ssh = remote as? CitadelSSHSession {
            // Nothing before the connection is up: that's where passwords go.
            guard ssh.canReportPredictionReceipt else { return GHOSTTY_PREDICTION_OFF }
            return ssh === typingPredictionAckFailedSession ? GHOSTTY_PREDICTION_DEADLINE : GHOSTTY_PREDICTION_ACKED
        }
        return GHOSTTY_PREDICTION_DEADLINE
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
