/// One automatic request per connected interval. The Mac advertises support
/// separately from the handshake and may change it while the session is live.
nonisolated enum VNCAutomaticCurtain {
    case idle
    case waitingForSupport
    case requesting
    case finished

    func next(
        enabled: Bool,
        connected: Bool,
        supported: Bool,
        curtained: Bool,
        requestFailed: Bool
    ) -> Self {
        guard enabled, connected else { return .idle }
        // Once satisfied, leave subsequent changes to the session menu.
        guard self != .finished, !curtained else { return .finished }
        if self == .requesting {
            // VNCSession owns the confirmation timeout and failure alert.
            return requestFailed ? .finished : .requesting
        }
        return supported ? .requesting : .waitingForSupport
    }
}
