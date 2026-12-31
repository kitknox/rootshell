//
//  VPNWidgetStatus.swift
//  SessionActivityWidget
//
//  What the VPN widgets and the Control Center toggle say and do, worked out
//  once from the app group files the app, the tunnel and the intents write.
//

import Foundation

nonisolated struct VPNWidgetStatus: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case server
        /// Local HTTP capture, with no server.
        case capture
        case tailscale(TailnetMode)
    }

    enum Phase: Equatable, Sendable {
        case notSetUp
        /// The profile this widget was set to is gone or can't be read.
        case unavailable
        case off
        case connecting
        case reconnecting
        case connected
        case disconnecting
        /// Tailscale wants a login, which only the app can show.
        case signIn(tunnelUp: Bool)
        /// Signed in; the tailnet's admin has to approve this device.
        case approval(tunnelUp: Bool)
        case failed(message: String, dropped: Bool)
        /// Needs a password or a host key accepted in the app first.
        case needsApp
        /// Tailscale inside rootshell, which doesn't use the VPN slot.
        case inAppOn
        case inAppOff
    }

    enum Control: Equatable, Sendable {
        case toggle(isOn: Bool)
        case openApp
    }

    var profileID: UUID?
    var name: String
    var kind: Kind = .server
    var phase: Phase
    var connectedSince: Date?
    var bytesIn: Int64?
    var bytesOut: Int64?
    /// SSH hosts in connection order, ending at the one traffic leaves from.
    var hosts: [String] = []
    /// Tailscale: the SSH profile carrying traffic outside the tailnet.
    var egressName: String?
    /// Tailscale: what it routes, in words.
    var summary: String?
    var usesExitNode = false
    /// A different VPN holds the device's VPN slot.
    var otherActiveName: String?
    /// When a transition stops being believable without news from the tunnel.
    var expires: Date?

    var control: Control {
        switch phase {
        case .connecting, .reconnecting, .connected, .inAppOn: .toggle(isOn: true)
        case .signIn(let up), .approval(let up): up ? .toggle(isOn: true) : .openApp
        case .off, .disconnecting, .failed, .inAppOff: .toggle(isOn: false)
        case .notSetUp, .unavailable, .needsApp: .openApp
        }
    }

    /// Where a tap outside the button lands.
    var url: URL? {
        switch phase {
        case .signIn, .approval: VPNTailnetProfile.connectURL
        default: URL(string: "rootshell://vpn/settings")
        }
    }

    var isUp: Bool { phase == .connected || phase == .inAppOn }

    var needsAttention: Bool {
        switch phase {
        case .signIn, .approval, .failed, .needsApp, .unavailable: true
        default: false
        }
    }
}

// MARK: - Resolving

nonisolated extension VPNWidgetStatus {
    /// Everything the status depends on, read once per refresh.
    struct Inputs {
        var profile: VPNSharedProfileSnapshot
        /// It has a usable credential and trusted host keys.
        var canStart: Bool
        var state: VPNWidgetState?
        var heartbeat: VPNWidgetHeartbeat?
        var failure: VPNWidgetFailure?
        var login = VPNTailnetLoginState()
        var tailnetMode = TailnetModeSettings()
        var tailnetSummary: String?
        var egressName: String?
    }

    /// The tunnel retries its first connection for about five minutes and
    /// reports a failure itself; past this it is gone.
    static let connectingLimit: TimeInterval = 330
    static let disconnectingLimit: TimeInterval = 10
    static let failureLifetime: TimeInterval = 3600

    static func resolve(_ inputs: Inputs, now: Date) -> VPNWidgetStatus {
        let profile = inputs.profile
        var status = VPNWidgetStatus(profileID: profile.id, name: profile.name, phase: .off)

        switch profile.transportType {
        case .ssh, .tssh:
            status.hosts = profile.jumpChain.map(\.host) + [profile.host]
        case .direct:
            status.kind = .capture
        case .tailscale:
            let mode = inputs.tailnetMode.effectiveMode
            status.kind = .tailscale(mode)
            status.usesExitNode = inputs.tailnetMode.exitNode(for: mode).isOn
            guard mode == .wholeDevice else {
                status.phase = inAppPhase(inputs)
                return status
            }
            status.egressName = inputs.egressName
            status.summary = inputs.tailnetSummary
        }

        guard let state = inputs.state, state.profileID == profile.id else {
            if let state = inputs.state, liveStatus(of: state, heartbeat: inputs.heartbeat, now: now) != .off {
                status.otherActiveName = state.profileName ?? ""
            }
            status.phase = idlePhase(inputs, now: now)
            return status
        }

        let live = liveStatus(of: state, heartbeat: inputs.heartbeat, now: now)
        if live != .off, let route = state.route {
            // Saved edits only apply to the next connection.
            if profile.transportType == .tailscale {
                status.egressName = route.last
                status.summary = nil
            } else {
                status.hosts = route
            }
        }

        switch live {
        case .connected:
            status.phase = connectedPhase(inputs)
            if status.phase == .connected {
                status.connectedSince = state.connectedSince
                if let beat = inputs.heartbeat, beat.sessionID == state.sessionID {
                    status.bytesIn = beat.bytesIn
                    status.bytesOut = beat.bytesOut
                }
            }
        case .connecting:
            status.phase = .connecting
            status.expires = state.lastUpdated.addingTimeInterval(connectingLimit)
        case .reconnecting:
            status.phase = .reconnecting
            status.expires = state.lastUpdated.addingTimeInterval(connectingLimit)
        case .disconnecting:
            status.phase = .disconnecting
            status.expires = state.lastUpdated.addingTimeInterval(disconnectingLimit)
        default:
            status.phase = idlePhase(inputs, now: now)
        }
        return status
    }

    /// The tunnel's state, ignoring one its writer never got to finish.
    private static func liveStatus(of state: VPNWidgetState, heartbeat: VPNWidgetHeartbeat?, now: Date) -> Phase {
        var lastSeen = state.lastUpdated
        if state.status == "connected", let heartbeat, heartbeat.sessionID == state.sessionID {
            lastSeen = max(lastSeen, heartbeat.date)
        }
        let age = now.timeIntervalSince(lastSeen)
        switch state.status {
        case "connected": return age < VPNWidgetState.staleAfter ? .connected : .off
        case "connecting": return age < connectingLimit ? .connecting : .off
        case "reconnecting": return age < connectingLimit ? .reconnecting : .off
        case "disconnecting": return age < disconnectingLimit ? .disconnecting : .off
        default: return .off
        }
    }

    /// The VPN in use, if the state still describes one.
    static func liveProfileID(_ state: VPNWidgetState?, heartbeat: VPNWidgetHeartbeat?, now: Date) -> UUID? {
        guard let state, liveStatus(of: state, heartbeat: heartbeat, now: now) != .off else { return nil }
        return state.profileID
    }

    /// The tunnel is up; Tailscale inside it may still be starting or signed out.
    private static func connectedPhase(_ inputs: Inputs) -> Phase {
        guard inputs.profile.transportType == .tailscale else { return .connected }
        switch inputs.login.state {
        case "Running": return .connected
        case "NeedsLogin": return .signIn(tunnelUp: true)
        case "NeedsMachineAuth": return .approval(tunnelUp: true)
        default: return .connecting
        }
    }

    private static func idlePhase(_ inputs: Inputs, now: Date) -> Phase {
        if inputs.profile.transportType == .tailscale, !inputs.login.signedIn {
            return inputs.login.state == "NeedsMachineAuth" ? .approval(tunnelUp: false) : .signIn(tunnelUp: false)
        }
        guard inputs.canStart else { return .needsApp }
        if let failure = inputs.failure, failure.profileID == inputs.profile.id,
           now.timeIntervalSince(failure.date) < failureLifetime {
            return .failed(message: failure.message, dropped: failure.dropped)
        }
        return .off
    }

    private static func inAppPhase(_ inputs: Inputs) -> Phase {
        switch inputs.login.state {
        case "NeedsLogin": return .signIn(tunnelUp: false)
        case "NeedsMachineAuth": return .approval(tunnelUp: false)
        default: break
        }
        if inputs.tailnetMode.inAppEnabled {
            // No expiry: the engine clears it when it starts or is turned off.
            if let failure = inputs.failure, failure.profileID == inputs.profile.id {
                return .failed(message: failure.message, dropped: failure.dropped)
            }
            return .inAppOn
        }
        return inputs.login.signedIn ? .inAppOff : .signIn(tunnelUp: false)
    }
}

// MARK: - Text

nonisolated extension VPNWidgetStatus {
    var title: LocalizedStringResource {
        if let otherActiveName, phase == .off {
            return otherActiveName.isEmpty
                ? LocalizedStringResource("Another VPN Is On", comment: "VPN widget status: a different VPN profile is connected")
                : LocalizedStringResource("\(otherActiveName) Is On", comment: "VPN widget status: the VPN profile named by the variable is connected instead of this one")
        }
        switch phase {
        case .notSetUp: return LocalizedStringResource("Not Set Up", comment: "VPN widget status: there is no VPN profile yet")
        case .unavailable: return LocalizedStringResource("Unavailable", comment: "VPN widget status: the chosen profile no longer exists")
        case .off: return LocalizedStringResource("Disconnected", comment: "VPN widget status")
        case .connecting: return LocalizedStringResource("Connecting…", comment: "VPN widget status")
        case .reconnecting: return LocalizedStringResource("Reconnecting…", comment: "VPN widget status")
        case .connected: return LocalizedStringResource("Connected", comment: "VPN widget status")
        case .disconnecting: return LocalizedStringResource("Disconnecting…", comment: "VPN widget status")
        case .signIn: return LocalizedStringResource("Sign In Needed", comment: "VPN widget status: Tailscale is signed out")
        case .approval: return LocalizedStringResource("Needs Approval", comment: "VPN widget status: a Tailscale admin must approve this device")
        case .failed(_, let dropped):
            return dropped
                ? LocalizedStringResource("Connection Lost", comment: "VPN widget status: the VPN was up and dropped")
                : LocalizedStringResource("Couldn’t Connect", comment: "VPN widget status: the last start failed")
        case .needsApp: return LocalizedStringResource("Finish in rootshell", comment: "VPN widget status: the profile needs a password or trusted host key set up in the app")
        case .inAppOn: return LocalizedStringResource("On in rootshell", comment: "VPN widget status: Tailscale is on inside the rootshell app only")
        case .inAppOff: return LocalizedStringResource("Off in rootshell", comment: "VPN widget status: Tailscale runs inside the rootshell app only, and is off")
        }
    }

    /// One more sentence where there is room for it.
    var explanation: String? {
        switch phase {
        case .notSetUp:
            return String(localized: "Turn on VPN for an SSH profile, or connect Tailscale.", comment: "VPN widget: shown when there is nothing to connect")
        case .unavailable:
            return String(localized: "Its profile is gone. Edit this widget to choose another.", comment: "VPN widget: the chosen profile no longer exists")
        case .signIn:
            return String(localized: "Tap to sign in to Tailscale.", comment: "VPN widget: Tailscale is signed out")
        case .approval:
            return String(localized: "An admin has to approve this device on your tailnet.", comment: "VPN widget: Tailscale waits for machine approval")
        case .failed(let message, _):
            return message
        case .needsApp:
            return String(localized: "Save a password or key, and connect once in a terminal.", comment: "VPN widget: the profile can't start in the background yet")
        case .inAppOn:
            return String(localized: "Only rootshell’s connections use your tailnet.", comment: "VPN widget: Tailscale runs inside the app")
        case .inAppOff:
            return String(localized: "Connects rootshell to your tailnet, not other apps.", comment: "VPN widget: Tailscale runs inside the app and is off")
        case .off where otherActiveName != nil:
            return String(localized: "Turning this on replaces it.", comment: "VPN widget: another VPN profile is connected")
        default:
            return summary
        }
    }
}

// MARK: - Loading

extension VPNWidgetStatus {
    /// `profileID` nil follows the VPN in use, then the last one used.
    static func load(profileID: UUID?, now: Date = Date()) -> VPNWidgetStatus {
        let state = VPNWidgetState.read()
        let heartbeat = VPNWidgetHeartbeat.read()
        // Never swap an explicit choice for another VPN.
        guard let profile = profileID.map(VPNSharedProfileStore.profile(id:)) ?? automaticProfile(
            liveID: liveProfileID(state, heartbeat: heartbeat, now: now)
        ) else {
            if let profileID {
                return VPNWidgetStatus(
                    profileID: profileID,
                    name: String(localized: "VPN", comment: "VPN widget title when there is no profile"),
                    phase: .unavailable
                )
            }
            return VPNWidgetStatus(
                name: String(localized: "VPN", comment: "VPN widget title when there is no profile"),
                phase: .notSetUp
            )
        }
        var inputs = Inputs(
            profile: profile,
            canStart: VPNStartController.canStartInBackground(profile),
            state: state,
            heartbeat: heartbeat,
            failure: VPNWidgetFailure.read(profile.id)
        )
        if profile.transportType == .tailscale {
            inputs.login = VPNTailnetProfile.loginState()
            inputs.tailnetMode = TailnetModeSettings.load()
            inputs.tailnetSummary = VPNTailnetProfile.summary()
            inputs.egressName = VPNTailnetProfile.egressSnapshot()?.name
        }
        return resolve(inputs, now: now)
    }

    private static func automaticProfile(liveID: UUID?) -> VPNSharedProfileSnapshot? {
        if let liveID, let profile = VPNSharedProfileStore.profile(id: liveID) {
            return profile
        }
        if let id = VPNLastConnected.read(), let profile = VPNSharedProfileStore.profile(id: id) {
            return profile
        }
        return VPNSharedProfileStore.widgetProfiles().first
    }
}

extension VPNSharedProfileStore {
    /// Offered by the widget pickers: the startable profiles, plus Tailscale
    /// in rootshell Only mode once it has been used.
    nonisolated static func widgetProfiles() -> [VPNSharedProfileSnapshot] {
        var profiles = startableProfiles(includingSignedOutTailnet: true)
        let mode = TailnetModeSettings.load()
        if mode.effectiveMode == .rootshellOnly, mode.inAppEnabled || VPNTailnetProfile.isSignedIn {
            profiles.insert(VPNTailnetProfile.snapshot(), at: 0)
        }
        return profiles
    }
}
