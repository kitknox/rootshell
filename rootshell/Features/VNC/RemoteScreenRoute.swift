/// A route captured in one step: the key a password is saved under and the
/// jump profile the tunnel dials. Panes hold one per password or prompt.
struct RemoteScreenRoute {
    let passwordKey: String
    let jumpProfile: ConnectionProfile?
    /// A jump profile not on this device yet; no password belongs to it.
    let isUnresolved: Bool

    /// Which computer a saved screen shows, jump route included: the same
    /// private address behind two jump hosts is two machines. Nil while
    /// the jump profile is missing, when the route names no computer.
    var snapshotEndpoint: String? {
        isUnresolved ? nil : passwordKey
    }

    /// The two desktops can use the same Keychain item. A profile edit
    /// must not show the console snapshot behind a separate login.
    func snapshotEndpoint(for preference: VNCConnectionConfig.SessionPreference) -> String? {
        guard let snapshotEndpoint else { return nil }
        return preference == .shareConsole ? snapshotEndpoint : "separateSession \(snapshotEndpoint)"
    }
}
