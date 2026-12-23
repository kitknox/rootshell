//
//  TerminalView+TypingPrediction.swift
//  rootshell
//
//  Typing prediction for local shells, SSH and tssh sessions, multiplexer
//  panes (herdr control mode, herdr-core, tmux control mode) and Rex panes:
//  the terminal draws typed text before the echo arrives and checks it as
//  output arrives. Local echoes faster than the cutoff never show, so a local
//  shell only predicts once something it runs (ssh) adds latency. SSH sessions
//  report server receipt of typed input and the arrival of what followed it
//  (SSHPredictionAckProbe). So do Rex panes, where the server answers each
//  key and a ping on the block's stream then shows its echo is in. A pane
//  behind an SSH gateway asks on the gateway's connection just after its key
//  has left. tssh has its heartbeat, too slow for a fast link: only a slow
//  one uses it (TSSHPredictionReceipts). Everything else is timed from the
//  echo.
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
        let resolved = resolvedTypingPrediction
        let mode = resolved.mode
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
        let source = mode == GHOSTTY_PREDICTION_ACKED ? resolved.source : .none
        guard mode != typingPredictionMode || source != typingPredictionSource
            || surface != typingPredictionSurface else { return }

        stopTypingPredictionReceipts()
        typingPredictionSource = source
        if mode != typingPredictionMode || surface != typingPredictionSurface {
            typingPredictionMode = mode
            typingPredictionSurface = surface
            ghostty_surface_set_prediction(surface, mode)
        }
        startTypingPredictionReceipts(from: source)
    }

    /// Where word of typed input reaching the server comes from. Weak: a
    /// pane must not keep its gateway's session.
    struct TypingPredictionSource: Equatable {
        enum Kind {
            /// Nowhere, or (Rex) the controller, which reports by itself.
            case none
            /// The SSH session's own writes.
            case typed
            /// A gateway's SSH connection, asked just after a pane's key left.
            case gateway
            /// A tssh transport's heartbeat.
            case heartbeat
        }
        static let none = Self(kind: .none, session: nil)
        let kind: Kind
        weak var session: AnyObject?

        static func == (a: Self, b: Self) -> Bool { a.kind == b.kind && a.session === b.session }
    }

    private func startTypingPredictionReceipts(from source: TypingPredictionSource) {
        let generation = typingPredictionAckGeneration
        let onAck: SSHPredictionAckProbe.AckHandler = { [weak self] receipt in
            Task { @MainActor [weak self] in
                guard let self, self.typingPredictionAckGeneration == generation else { return }
                self.noteTypingPredictionReceived(sentBefore: receipt.receivedBefore, rtt: receipt.rtt)
                if let echoedBefore = receipt.echoedBefore {
                    self.noteTypingPredictionEchoed(sentBefore: echoedBefore)
                }
            }
        }
        func onFailure(of ssh: CitadelSSHSession) -> SSHPredictionAckProbe.FailureHandler {
            { [weak self, weak ssh] in
                // The server ignores keepalives: time this session instead.
                Task { @MainActor [weak self, weak ssh] in
                    guard let self, self.typingPredictionAckGeneration == generation else { return }
                    self.typingPredictionAckFailedSession = ssh
                    self.refreshTypingPrediction()
                }
            }
        }
        switch source.kind {
        case .none:
            break
        case .typed:
            guard let ssh = source.session as? CitadelSSHSession else { return }
            ssh.startPredictionAck(onAck: onAck, onFailure: onFailure(of: ssh))
        case .gateway:
            guard let ssh = source.session as? CitadelSSHSession else { return }
            typingPredictionGatewayProbe = ssh.makePredictionProbe(onAck: onAck, onFailure: onFailure(of: ssh))
        case .heartbeat:
            let tssh = source.session as? TrzszSession
            typingPredictionHeartbeat = TSSHPredictionReceipts(
                lastAnswered: { [weak tssh] in await tssh?.lastAnsweredHeartbeat() },
                onReceived: { [weak self] in self?.noteTypingPredictionReceived(sentBefore: $0, rtt: 0) },
                onEchoed: { [weak self] in self?.noteTypingPredictionEchoed(sentBefore: $0) })
        }
    }

    private func stopTypingPredictionReceipts() {
        if typingPredictionSource.kind == .typed {
            (typingPredictionSource.session as? CitadelSSHSession)?.stopPredictionAck()
        }
        typingPredictionGatewayProbe?.stop()
        typingPredictionGatewayProbe = nil
        typingPredictionHeartbeat?.stop()
        typingPredictionHeartbeat = nil
        typingPredictionSource = .none
        typingPredictionReceiptWantedAt = 0
        typingPredictionEchoedBefore = 0
        typingPredictionAckGeneration &+= 1
    }

    /// How long a tmux pane's typed input may take to get through the
    /// terminal to its gateway's writer. How long it then waits there, behind
    /// a paste or a stalled link, is that writer's to say.
    private static let tmuxTypingHandoff: Duration = .milliseconds(50)

    /// Typed input is on its way out on a connection that doesn't report it
    /// by itself. A key comes out of the response pipe, which knows when
    /// (`terminalResponseDidSendTypedInput`); what the view sends itself is
    /// given to the session before this turn is over.
    private func followTypingPredictionInput(isKey: Bool) {
        guard typingPredictionGatewayProbe != nil || typingPredictionHeartbeat != nil else { return }
        // Stamped later than the terminal stamps it for prediction.
        if tmuxPaneBinding != nil {
            // Its keys take a way through the terminal that reports nothing.
            Task { [weak self] in
                let sentAt = SSHPredictionAckProbe.now()
                try? await Task.sleep(for: Self.tmuxTypingHandoff)
                self?.typedInputWasSent(sentBefore: sentAt)
            }
        } else if !isKey {
            let sentAt = SSHPredictionAckProbe.now()
            guard responseReceiptTracker?.deferIfPipeReceiptsPending(sentBefore: sentAt) != true else { return }
            Task { [weak self] in self?.typedInputWasSent(sentBefore: sentAt) }
        }
    }

    /// The session, or the gateway's, has been given the input typed at or
    /// before `sentBefore`: find out when it is written, then ask after it.
    func typedInputWasSent(sentBefore: UInt64) {
        guard typingPredictionGatewayProbe != nil || typingPredictionHeartbeat != nil else { return }
        let generation = typingPredictionAckGeneration
        let probe = typingPredictionGatewayProbe
        whenTypedInputIsWritten { [weak self] in
            if let probe {
                probe.noteSent(sentAt: sentBefore)
                return
            }
            let writtenAt = SSHPredictionAckProbe.now()
            Task { @MainActor [weak self] in
                guard let self, self.typingPredictionAckGeneration == generation else { return }
                self.typingPredictionHeartbeat?.noteInput(sentAt: sentBefore, writtenAt: writtenAt)
            }
        }
    }

    /// Calls back once what this pane has sent so far is written to the
    /// connection that carries it. Never, if that ends first.
    private func whenTypedInputIsWritten(_ done: @escaping @Sendable () -> Void) {
        if isHerdrPane {
            (session as? HerdrPaneSession)?.whenInputIsForwarded { [weak self] in
                guard let self else { return }
                HerdrController.controller(for: self)?.channel?.whenWritten(done)
            }
        } else if isHerdrCorePane {
            (session as? HerdrCorePaneSession)?.whenInputIsForwarded { [weak self] in
                guard let self else { return }
                HerdrCoreController.controller(for: self)?.channel?.whenWritten(done)
            }
        } else if let ssh = typingPredictionSource.session as? CitadelSSHSession {
            ssh.whenInputIsWritten(done)
        } else if let tssh = typingPredictionSource.session as? TrzszSession {
            tssh.whenInputIsWritten(done)
        }
    }

    /// Whether typed input whose judging waits for word from the server has
    /// not had all of it. Without any, nothing needs to be asked.
    var awaitsTypingPredictionReceipt: Bool {
        typingPredictionMode == GHOSTTY_PREDICTION_ACKED
            && typingPredictionReceiptWantedAt > typingPredictionEchoedBefore
    }

    private func beginTypingPredictionInput(on surface: ghostty_surface_t) -> Bool {
        let wantsReceipt = ghostty_surface_prediction_begin_input(surface)
        if wantsReceipt { typingPredictionReceiptWantedAt = SSHPredictionAckProbe.now() }
        return wantsReceipt
    }

    /// The session is being replaced; drop its predictions.
    func resetTypingPrediction() {
        stopTypingPredictionReceipts()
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
        let wantsReceipt = beginTypingPredictionInput(on: surface)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            ghostty_surface_prediction_input(surface, base.assumingMemoryBound(to: CChar.self), UInt(data.count))
        }
        guard wantsReceipt else { return }
        if typingPredictionSource.kind == .typed {
            guard let ackSession = typingPredictionSource.session as? CitadelSSHSession else { return }
            let sentBefore = SSHPredictionAckProbe.now()
            if responseReceiptTracker?.deferIfPipeReceiptsPending(sentBefore: sentBefore) != true {
                ackSession.requestPredictionReceipt(sentBefore: sentBefore)
            }
        } else {
            followTypingPredictionInput(isKey: false)
        }
    }

    /// A key is about to go through the terminal's key encoder, which notes
    /// it for prediction itself and publishes the receipt offset and timestamp
    /// into the surface's receipt ring before writing the encoded key bytes.
    func noteTypingPredictionKey(mayCarryInput: Bool) {
        refreshTypingPrediction()
        guard mayCarryInput, typingPredictionMode != GHOSTTY_PREDICTION_OFF, let surface else { return }
        if beginTypingPredictionInput(on: surface) { followTypingPredictionInput(isKey: true) }
    }

    /// The server has had the input typed at or before `sentBefore`.
    func noteTypingPredictionReceived(sentBefore: UInt64, rtt: UInt64) {
        guard typingPredictionMode == GHOSTTY_PREDICTION_ACKED, let surface else { return }
        ghostty_surface_prediction_ack(surface, sentBefore, rtt)
    }

    /// The output that followed that input has reached this pane.
    func noteTypingPredictionEchoed(sentBefore: UInt64) {
        guard typingPredictionMode == GHOSTTY_PREDICTION_ACKED, let surface else { return }
        typingPredictionEchoedBefore = max(typingPredictionEchoedBefore, sentBefore)
        ghostty_surface_prediction_echoed(surface, sentBefore)
    }

    private var resolvedTypingPrediction: (mode: ghostty_prediction_mode_e, source: TypingPredictionSource) {
        guard SettingsStore.shared.value(Settings.Connections.typingPrediction),
              !isLiveMultiplexerGateway else { return (GHOSTTY_PREDICTION_OFF, .none) }
        if isRexPane {
            return (typesToLiveRexBlock ? GHOSTTY_PREDICTION_ACKED : GHOSTTY_PREDICTION_OFF, .none)
        }
        let remote: TerminalSession?
        let isPane = isMultiplexerPane || isHerdrCorePane
        if isPane {
            guard let gateway = liveTypingGateway else { return (GHOSTTY_PREDICTION_OFF, .none) }
            remote = gateway.typingPredictionRemoteSession
        } else {
            remote = typingPredictionRemoteSession
        }
        guard let remote else {
            // A local shell, or panes a gateway on this device serves.
            return (isPane || typesToLocalShell ? GHOSTTY_PREDICTION_DEADLINE : GHOSTTY_PREDICTION_OFF, .none)
        }
        guard remote.isRunning else { return (GHOSTTY_PREDICTION_OFF, .none) }
        if let ssh = remote as? CitadelSSHSession {
            // Nothing before the connection is up: that's where passwords go.
            guard ssh.canReportPredictionReceipt else { return (GHOSTTY_PREDICTION_OFF, .none) }
            guard ssh !== typingPredictionAckFailedSession else { return (GHOSTTY_PREDICTION_DEADLINE, .none) }
            return (GHOSTTY_PREDICTION_ACKED, TypingPredictionSource(kind: isPane ? .gateway : .typed, session: ssh))
        }
        if let tssh = remote as? TrzszSession {
            tssh.refreshPredictionLink()
            if tssh.predictsByHeartbeat { return (GHOSTTY_PREDICTION_ACKED, TypingPredictionSource(kind: .heartbeat, session: tssh)) }
        }
        return (GHOSTTY_PREDICTION_DEADLINE, .none)
    }

    /// The live gateway this pane's keys reach their program through. A local
    /// gateway counts: it may be running ssh, and the cutoff hides a fast echo.
    private var liveTypingGateway: Ghostty.TerminalView? {
        let gateway: Ghostty.TerminalView?
        if let binding = tmuxPaneBinding {
            // The uuid check rejects a reused surface address
            // (id=tmux-stale-parent-surface).
            guard !tmuxPaneRetired, let view = ghosttyApp?.surfaceView(for: binding.parentSurface),
                  view.uuid == binding.parentUUID, view.tmuxController?.isActive == true else { return nil }
            gateway = view
        } else if isHerdrPane {
            // Fallback mode shows the server's own rendering of the pane,
            // which leaves nothing local to predict against.
            guard let pane = session as? HerdrPaneSession, pane.isRunning, pane.attachId != nil,
                  let controller = HerdrController.controller(for: self), controller.mode == .raw else { return nil }
            gateway = controller.gateway
        } else {
            guard let pane = session as? HerdrCorePaneSession, pane.isRunning, pane.streamChannel != nil else { return nil }
            gateway = HerdrCoreController.controller(for: self)?.gateway
        }
        return gateway?.session?.isRunning == true ? gateway : nil
    }

    /// A shell on this device, with nothing of the app's own in front of it.
    /// What it runs (ssh, nested hops) is invisible here; the echo timing and
    /// the engine's hidden-until-echoed epochs decide what shows.
    private var typesToLocalShell: Bool {
        switch session {
        #if targetEnvironment(macCatalyst)
        case let local as CatalystLocalShellSession:
            return local.isRunning
        #else
        case let local as LocalShellSession:
            // Mosh draws its own predictions, and the app's password prompts
            // and native tools are not the shell.
            guard local.isRunning, case .localShell = local.sessionMode else { return false }
            return true
        #endif
        default:
            return false
        }
    }

    /// This pane shows a Rex block whose stream is live. A server on this Mac
    /// counts too: its echo still makes several hops.
    private var typesToLiveRexBlock: Bool {
        guard let pane = session as? RexPaneSession, pane.isRunning, pane.isStreamLive,
              let controller = RexController.controller(for: self) else { return false }
        return controller.isActive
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
