extension SSHBanner {
    /// Emit the warning after the connecting animation has cleared the screen.
    @MainActor
    static func postConnectionWarning(for session: SSHTerminalSession) -> String? {
        guard !SettingsStore.shared.get(Settings.Connections.hideNonPQKexWarning) else { return nil }
        guard case let .ssh(info)? = session.connectionInfo else { return nil }
        guard !info.isPostQuantumKeyExchange else { return nil }
        let cols = Int(session.pty.windowSize.cols)
        return renderNonPQKexWarning(columns: cols, kexAlgorithm: info.keyExchangeAlgorithm)
    }
}
