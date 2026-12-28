import Foundation
import os

@MainActor
final class TerminalReconnectionController {
    private weak var host: TerminalSessionControllerHost?

    private(set) var manager: ReconnectionManager?
    /// With auto-reconnect off: makes a manager once the user asks for one.
    private var makeManualManager: (() -> Void)?
    private var reconnectionCountdownTimer: Timer?
    private var reconnectionSpinnerAnimator: InlineSpinnerAnimator?
    private var reconnectionFailureAnimator: InlineFailureAnimator?
    private var disconnectStartTime: Date?

    init(host: TerminalSessionControllerHost) {
        self.host = host
    }

    var state: ReconnectionManager.State? {
        manager?.state
    }

    func setup(
        for session: TerminalSession,
        currentSession: @escaping @MainActor () -> TerminalSession?,
        reconnect: @escaping @MainActor () async throws -> Void
    ) {
        guard session.supportsAutoReconnect else {
            Ghostty.logger.debug("Session type does not support auto-reconnect")
            return
        }

        let config = ReconnectionManager.Config.fromUserDefaults()
        guard config.enabled else {
            Ghostty.logger.info("Auto-reconnect is disabled in settings")
            makeManualManager = { [weak self] in _ = self?.configureManager(config, reconnect: reconnect) }
            return
        }

        let manager = configureManager(config, reconnect: reconnect)
        let configuredSessionID = ObjectIdentifier(session as AnyObject)

        session.onDisconnect = { [weak self] reason in
            guard let self else { return }
            guard let current = currentSession(),
                  ObjectIdentifier(current as AnyObject) == configuredSessionID else {
                Ghostty.logger.info("Ignoring disconnect from stale session: \(reason.description)")
                return
            }
            Ghostty.logger.info("Session disconnected: \(reason.description)")
            self.host?.terminalSessionWillChange()
            let isGateway = self.isGateway
            let wasWorking = isGateway && self.host?.terminalGatewayWasWorking == true
            self.manager?.handleDisconnect(reason: reason, resumingAttempts: isGateway && !wasWorking)
            // The multiplexer kept everything, so there is no reason to wait before
            // dialing, unless the last connection already failed to reach it.
            if wasWorking, reason.shouldAutoReconnect { self.manager?.triggerImmediateRetry() }
        }

        Ghostty.logger.info("Reconnection manager configured for session")
    }

    private func configureManager(
        _ config: ReconnectionManager.Config, reconnect: @escaping @MainActor () async throws -> Void
    ) -> ReconnectionManager {
        let manager: ReconnectionManager
        if let existingManager = self.manager {
            existingManager.config = config
            manager = existingManager
        } else {
            manager = ReconnectionManager(config: config)
            self.manager = manager
        }

        manager.onReconnectAttempt = { [weak self] in
            self?.host?.terminalSessionWillChange()
            try await reconnect()
        }

        manager.onStateChange = { [weak self] state in
            self?.handleStateChange(state)
        }

        manager.onGiveUp = { [weak self] in
            self?.handleGiveUp()
        }

        manager.onReconnected = { [weak self] in
            self?.handleSuccess()
        }
        return manager
    }

    /// Projected panes depend on this one's connection.
    private var isGateway: Bool {
        host?.terminalHasTmuxController == true || host?.terminalCarriesRex == true
    }

    func handleConnected() {
        manager?.handleConnected()
    }

    func handlePermanentFailure(reason: String) {
        manager?.handlePermanentFailure(reason: reason)
    }

    func manualReconnect() {
        if manager == nil { makeManualManager?() }
        manager?.manualReconnect()
    }

    func cancelReconnection() {
        manager?.cancelReconnection()
    }

    func pauseUI() {
        reconnectionCountdownTimer?.invalidate()
        reconnectionCountdownTimer = nil

        if let spinner = reconnectionSpinnerAnimator {
            let cleanup = spinner.getCleanupSequence()
            if !cleanup.isEmpty {
                host?.terminalWriteToGhostty(cleanup)
            }
            spinner.stop()
            reconnectionSpinnerAnimator = nil
        }

        manager?.pause()
    }

    func resumeUI() {
        // Projected panes have no overlay asking to reconnect, so ask for them.
        if isGateway, manager?.config.enabled == true, case .manualReconnectRequired = manager?.state {
            manager?.manualReconnect(immediate: true)
        } else {
            manager?.resume()
        }
    }

    func resetUI() {
        cleanupAnimators()
    }

    private func handleStateChange(_ state: ReconnectionManager.State) {
        guard let host else { return }
        if host.terminalIsLiveDisconnectionOverlay {
            switch state {
            case .disconnected, .waitingToReconnect, .reconnecting, .connected, .idle:
                host.terminalIsLiveDisconnectionOverlay = false
                host.terminalRestorationState = .none
            case .manualReconnectRequired, .failed:
                break
            }
        }

        // The gateway tab is usually hidden, so its panes show a pill instead.
        if isGateway { host.terminalGatewayReconnectionChanged(state) }
        if host.terminalHasTmuxController {
            if case .failed(let reason) = state {
                host.terminalIsLiveDisconnectionOverlay = true
                host.terminalRestorationState = .failed(reason)
            }
            return
        }

        switch state {
        case .disconnected(let reason):
            disconnectStartTime = Date()
            stopCountdown()

            let message = "Connection lost: \(SSHBanner.terminalSafe(reason.description))"
            reconnectionSpinnerAnimator = InlineSpinnerAnimator()
            reconnectionSpinnerAnimator?.start(
                message: message,
                style: .error,
                jokeCategory: .ssh,
                terminalWidth: host.terminalReconnectionWidth
            ) { [weak host] output in
                host?.terminalWriteToGhostty(output)
            }

        case .waitingToReconnect(let attempt, let delay):
            startCountdown(delay: delay, attempt: attempt)

        case .reconnecting(let attempt):
            stopCountdown()

            let cleanup = reconnectionSpinnerAnimator?.getCleanupSequence() ?? ""
            reconnectionSpinnerAnimator?.stop()
            reconnectionSpinnerAnimator = nil
            disconnectStartTime = nil

            let maxAttempts = manager?.config.maxAttempts ?? 5
            let themeColors = SpinnerAnimator.ThemeColors.fromThemeManager()
            let rgb = themeColors.colorFor(style: .reconnecting)
            let color = "\u{1B}[38;2;\(rgb.0);\(rgb.1);\(rgb.2)m"
            let reset = "\u{1B}[0m"

            host.terminalWriteToGhostty(
                cleanup + color + "Reconnecting (attempt \(attempt)/\(maxAttempts))..." + reset + "\r\n\r\n"
            )

        case .connected:
            break

        case .failed(let reason):
            stopCountdown()
            playFailureAnimation(reason: reason)

        case .manualReconnectRequired:
            break

        case .idle:
            cleanupAnimators()
        }
    }

    private func startCountdown(delay: TimeInterval, attempt: Int) {
        guard let host else { return }
        stopCountdown()

        let endTime = Date().addingTimeInterval(delay)
        let maxAttempts = manager?.config.maxAttempts ?? 5

        if reconnectionSpinnerAnimator == nil {
            reconnectionSpinnerAnimator = InlineSpinnerAnimator()
        }

        let secondsLeft = Int(ceil(delay))
        let message = "Reconnecting in \(secondsLeft)s (attempt \(attempt)/\(maxAttempts))..."
        reconnectionSpinnerAnimator?.start(
            message: message,
            style: .reconnecting,
            jokeCategory: .ssh,
            terminalWidth: host.terminalReconnectionWidth
        ) { [weak host] output in
            host?.terminalWriteToGhostty(output)
        }

        reconnectionCountdownTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateCountdown(endTime: endTime, attempt: attempt, maxAttempts: maxAttempts)
            }
        }
    }

    private func updateCountdown(endTime: Date, attempt: Int, maxAttempts: Int) {
        let remaining = endTime.timeIntervalSinceNow
        if remaining <= 0 {
            stopCountdown()
            return
        }

        let secondsRemaining = Int(ceil(remaining))
        let message = "Reconnecting in \(secondsRemaining)s (attempt \(attempt)/\(maxAttempts))..."
        reconnectionSpinnerAnimator?.updateMessage(message)
    }

    private func stopCountdown() {
        reconnectionCountdownTimer?.invalidate()
        reconnectionCountdownTimer = nil
    }

    private func cleanupAnimators() {
        stopCountdown()

        let cleanup = reconnectionSpinnerAnimator?.getCleanupSequence() ?? ""
        reconnectionSpinnerAnimator?.stop()
        reconnectionSpinnerAnimator = nil

        reconnectionFailureAnimator?.stop()
        reconnectionFailureAnimator = nil

        disconnectStartTime = nil

        if !cleanup.isEmpty {
            host?.terminalWriteToGhostty(cleanup)
        }
    }

    private func playFailureAnimation(reason rawReason: String) {
        guard let host else { return }
        // The reason can carry server text (e.g. a jump host's channel-open refusal).
        let reason = SSHBanner.terminalSafe(rawReason)
        let spinnerCleanup = reconnectionSpinnerAnimator?.getCleanupSequence() ?? ""
        reconnectionSpinnerAnimator?.stop()
        reconnectionSpinnerAnimator = nil
        disconnectStartTime = nil

        if !spinnerCleanup.isEmpty {
            host.terminalWriteToGhostty(spinnerCleanup)
        }

        let error = NSError(
            domain: "com.rootshell.reconnection",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: reason]
        )

        reconnectionFailureAnimator = InlineFailureAnimator()
        reconnectionFailureAnimator?.play(
            for: error,
            terminalWidth: host.terminalReconnectionWidth,
            onFrame: { [weak host] output in
                host?.terminalWriteToGhostty(output)
            },
            onComplete: { [weak self] in
                guard let self, let host = self.host else { return }
                self.reconnectionFailureAnimator = nil

                let themeColors = SpinnerAnimator.ThemeColors.fromThemeManager()
                let dimRGB = themeColors.dimmedForeground
                let dimColor = "\u{1B}[38;2;\(dimRGB.0);\(dimRGB.1);\(dimRGB.2)m"
                let reset = "\u{1B}[0m"

                let padding = max(0, (host.terminalReconnectionWidth - reason.count) / 2)
                let centeredError = String(repeating: " ", count: padding) + reason

                host.terminalWriteToGhostty("\r\n" + dimColor + centeredError + reset + "\r\n\r\n")
                host.terminalIsLiveDisconnectionOverlay = true
                host.terminalRestorationState = .failed(reason)
            }
        )
    }

    private func handleSuccess() {
        guard let host else { return }
        if host.terminalIsLiveDisconnectionOverlay {
            host.terminalIsLiveDisconnectionOverlay = false
            host.terminalRestorationState = .none
        }

        stopCountdown()
        reconnectionSpinnerAnimator?.stop()
        reconnectionSpinnerAnimator = nil
        reconnectionFailureAnimator?.stop()
        reconnectionFailureAnimator = nil
        disconnectStartTime = nil

        let themeColors = SpinnerAnimator.ThemeColors.fromThemeManager()
        let successRGB = themeColors.colorFor(style: .success)
        let successColor = "\u{1B}[38;2;\(successRGB.0);\(successRGB.1);\(successRGB.2)m"
        let reset = "\u{1B}[0m"

        host.terminalWriteToGhostty(successColor + "✓ Reconnected!" + reset + "\r\n")
    }

    private func handleGiveUp() {
        stopCountdown()

        let cleanup = reconnectionSpinnerAnimator?.getCleanupSequence() ?? ""
        reconnectionSpinnerAnimator?.stop()
        reconnectionSpinnerAnimator = nil
        disconnectStartTime = nil

        guard let host else { return }
        host.terminalWriteToGhostty(cleanup)
        host.terminalIsLiveDisconnectionOverlay = true
        host.terminalRestorationState = .failed("Auto-reconnect failed after maximum attempts.")
    }
}
