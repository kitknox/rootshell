#if os(iOS) && !targetEnvironment(macCatalyst)
/// AVKit can restore the pane before the stop animation finishes. A tap
/// in that interval belongs to the next presentation.
nonisolated enum VNCPictureLifecycle: Equatable {
    case idle
    case startingManually
    case active
    case stopping(restart: Bool)
    case waitingForForeground

    enum Action { case start, stop, none }

    enum IdleController { case reuse, prepare, discard }

    // Restoration can finish while the scene is still foreground-inactive.
    // Keep a manual source through that transition, never in the background.
    static func idleController(sameSource: Bool, automatic: Bool, background: Bool) -> IdleController {
        if sameSource && (automatic || !background) { return .reuse }
        return automatic ? .prepare : .discard
    }

    mutating func toggle() -> Action {
        switch self {
        case .idle:
            self = .startingManually
            return .start
        case .active:
            self = .stopping(restart: false)
            return .stop
        case .stopping:
            self = .stopping(restart: true)
            return .none
        case .startingManually, .waitingForForeground:
            return .none
        }
    }

    mutating func willStop() {
        // Both restoration and willStop can arrive, in either order.
        if self == .active || self == .startingManually {
            self = .stopping(restart: false)
        }
    }

    mutating func didStop() {
        self = self == .stopping(restart: true) ? .waitingForForeground : .idle
    }

    mutating func resumeIfReady(foreground: Bool) -> Bool {
        guard self == .waitingForForeground, foreground else { return false }
        self = .startingManually
        return true
    }
}
#endif
