//
//  TailnetSettingsView.swift
//  rootshell
//
//  Tailscale: how it connects (device VPN or inside rootshell only),
//  sign-in, device settings, SSH egress, exit node and routing rules.
//

#if !CHINA_BUILD

import NetworkExtension
import SwiftUI
import UIKit

struct TailnetSettingsView: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var vpnManager = VPNManager.shared
    @State private var engine = TailnetInAppEngine.shared
    @State private var profileManager = ConnectionProfileManager.shared
    @State private var settings = VPNTailnetProfile.settings()
    @State private var authKey = TailnetAuthKey.read() ?? ""
    @State private var modeSettings = TailnetModeSettings.load()
    /// Settings the running tunnel started with (written by the extension).
    @State private var appliedSettings = VPNTailnetProfile.appliedSettings()
    @State private var status: TailnetStatus?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var login = TailnetLoginCoordinator.shared
    @State private var showSignOutConfirmation = false
    @State private var pendingMode: TailnetMode?
    @State private var handoffMessage: String?
    @State private var didForgetDevice = false
    /// Ticks with each poll, so session badges expire on time.
    @State private var now = Date()

    private var mode: TailnetMode { modeSettings.effectiveMode }
    private var isWholeDevice: Bool { mode == .wholeDevice }

    private var isVPNActive: Bool { vpnManager.isVPNActive(for: VPNTailnetProfile.id) }
    /// Observed on the engine, since widgets turn it on and off too.
    private var isActive: Bool { isWholeDevice ? isVPNActive : engine.routingEnabled || engine.isStarted }
    private var exitNode: TailnetExitNodeChoice { modeSettings.exitNode(for: mode) }
    private var isConnected: Bool { isWholeDevice ? isVPNActive && vpnManager.isTunnelUp : engine.isStarted }
    private var needsRestart: Bool {
        guard isWholeDevice, isConnected, let appliedSettings else { return false }
        return settings != appliedSettings
    }

    var body: some View {
        List {
            modeSection
            statusSection
            exitNodeSection
            if !isWholeDevice {
                inAppSection
            }
            deviceSection
            if isWholeDevice {
                egressSection
            }
            if let devices = status?.devices, !devices.isEmpty {
                peersSection(devices)
            }
            serverSection
            accountSection
        }
        .themedList()
        .navigationTitle(String(localized: "Tailscale", comment: "Tailscale VPN settings title"))
        .onAppear {
            if settings.hostname.isEmpty {
                settings.hostname = TailnetInAppEngine.defaultHostname
            }
        }
        .onDisappear {
            if !isWholeDevice { Task { await engine.applyPrefs() } }
        }
        .onChange(of: settings) { old, new in
            VPNTailnetProfile.store(new)
            if old.sshEgressProfileID != new.sshEgressProfileID {
                profileManager.refreshVPNSharedProfiles()
            }
            if old.sendAllViaSSH != new.sendAllViaSSH { VPNStartController.reloadWidgetTimelines() }
            if old.serverID != new.serverID {
                modeSettings = TailnetModeSettings.load() // exit nodes belong to a server
                engine.syncRouting()
                VPNStartController.reloadWidgetTimelines()
            }
            if !isWholeDevice, (old.acceptRoutes, old.acceptDNS, old.shieldsUp) != (new.acceptRoutes, new.acceptDNS, new.shieldsUp) {
                Task { await engine.applyPrefs() }
            }
        }
        .onChange(of: modeSettings) { old, new in
            // Only the fields edited here. The mode and on/off are written by
            // switchMode and the engine; a stale copy must never undo them.
            guard old.connectOnDemand != new.connectOnDemand || old.useInLocalShell != new.useInLocalShell else { return }
            var stored = TailnetModeSettings.load()
            stored.connectOnDemand = new.connectOnDemand
            stored.useInLocalShell = new.useInLocalShell
            TailnetModeSettings.store(stored)
            engine.syncRouting()
            if old.useInLocalShell != new.useInLocalShell {
                Task { await engine.updateShellProxy() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: TailnetController.settingsDidChange)) { _ in
            Task {
                // Together, or the new exit node looks unavailable until the next poll.
                if isConnected, let fresh = await TailnetController.status() { status = fresh }
                modeSettings = TailnetModeSettings.load()
                settings = VPNTailnetProfile.settings()
            }
        }
        .onChange(of: authKey) { _, new in TailnetAuthKey.store(new) }
        .onChange(of: status?.registered == true) { _, registered in
            // The key is spent or unneeded.
            if registered { authKey = "" }
        }
        .task(id: "\(isConnected)-\(mode.rawValue)") { await pollStatus() }
        .confirmationDialog(
            switchTitle,
            isPresented: Binding(get: { pendingMode != nil }, set: { if !$0 { pendingMode = nil } }),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Switch", comment: "Tailscale: confirm switching mode")) {
                if let pendingMode { switchMode(to: pendingMode) }
                pendingMode = nil
            }
        } message: {
            Text(switchMessage)
        }
        .alert(
            String(localized: "Tailscale", comment: "Tailscale error alert title"),
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(String(localized: "OK", comment: "OK button"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var modeSection: some View {
        if TailnetPlatform.supportsWholeDevice {
            Section {
                modeRow(
                    .wholeDevice,
                    title: String(localized: "Whole Device (VPN)", comment: "Tailscale mode: system VPN"),
                    detail: String(localized: "Uses the device's VPN slot. Every app can reach your tailnet, and SSH routing and HTTP capture work. Turns off any other VPN.", comment: "Tailscale mode: system VPN description")
                )
                modeRow(
                    .rootshellOnly,
                    title: String(localized: "rootshell Only", comment: "Tailscale mode: in-app networking"),
                    detail: inAppModeDetail
                )
                if let handoffMessage {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(handoffMessage).foregroundStyle(.secondary)
                    }
                    .themedRow()
                }
            } header: {
                Text("How Tailscale Connects")
            } footer: {
                if mode == .rootshellOnly {
                    Text(modeFooter)
                }
            }
        } else {
            Section {
            } footer: {
                Text("Tailscale runs inside rootshell. Other apps aren't affected, and another VPN can stay on.")
            }
        }
    }

    private var inAppModeDetail: String {
        #if targetEnvironment(macCatalyst)
        String(localized: "No VPN. rootshell's SSH, SFTP, Mosh, TSSH and Screen Sharing connections reach your tailnet. Your other VPN stays on.", comment: "Tailscale mode: in-app description (Mac)")
        #else
        String(localized: "No VPN. rootshell's SSH, SFTP, Mosh, TSSH, Screen Sharing, curl and git reach your tailnet. Your other VPN stays on.", comment: "Tailscale mode: in-app description")
        #endif
    }

    private var modeFooter: String {
        #if targetEnvironment(macCatalyst)
        String(localized: "Other Mac apps don't see the tailnet. In the local shell, only tools that use a proxy setting, like curl, can reach it.", comment: "Tailscale rootshell Only footer (Mac)")
        #else
        String(localized: "In the local shell, ping reaches tailnet devices; mtr, traceroute and nc don't.", comment: "Tailscale rootshell Only footer")
        #endif
    }

    private func modeRow(_ rowMode: TailnetMode, title: String, detail: String) -> some View {
        Button {
            selectMode(rowMode)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if mode == rowMode {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking || handoffMessage != nil)
        .accessibilityAddTraits(mode == rowMode ? .isSelected : [])
        .themedRow()
    }

    private var statusSection: some View {
        Section {
            LabeledContent(String(localized: "Status", comment: "Tailscale status row")) {
                Text(statusText).foregroundStyle(.secondary)
            }
            .themedRow()
            if status?.isRunning == false, let error = status?.error, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .themedRow()
            }

            if let node = status?.selfNode, status?.isRunning == true {
                LabeledContent(node.displayName) {
                    Text(node.ips?.first ?? "").font(.body.monospaced()).foregroundStyle(.secondary)
                }
                .hostAddressCopyMenu(name: node.displayName, hostname: node.dnsName, ipAddress: node.ips?.first)
                .themedRow()
            }
            if let tailnet = status?.tailnet, !tailnet.isEmpty {
                LabeledContent(String(localized: "Tailnet", comment: "Tailscale tailnet name row"), value: tailnet)
                    .themedRow()
            }
            if status?.isRunning == true, let version = status?.version, !version.isEmpty {
                LabeledContent(String(localized: "Tailscale Version", comment: "Tailscale: this device's Tailscale release row"), value: version)
                    .themedRow()
            }
            if let sessions = postQuantumSessions {
                LabeledContent(String(localized: "Post-Quantum Sessions", comment: "Tailscale: how many open sessions use post-quantum handshakes")) {
                    Text(String(localized: "\(sessions.postQuantum) of \(sessions.total)", comment: "Tailscale post-quantum sessions: count of total"))
                        .foregroundStyle(sessions.postQuantum == sessions.total ? .green : .secondary)
                }
                .themedRow()
            }
            if isWholeDevice, let egress = status?.egress {
                LabeledContent(String(localized: "SSH Egress", comment: "Tailscale SSH egress status row")) {
                    Text(egress.localizedStateText).foregroundStyle(egress.state == "failed" ? .orange : .secondary)
                }
                .themedRow()
            }

            if isActive {
                if status?.needsLogin == true {
                    Button(String(localized: "Sign In", comment: "Tailscale sign-in button")) { signIn() }
                        .disabled(isWorking || login.isSigningIn)
                        .themedRow()
                }
                if needsRestart {
                    Button(String(localized: "Apply Changes", comment: "Tailscale: reconnect so changed settings apply")) {
                        connect(restart: true)
                    }
                    .disabled(isWorking)
                    .themedRow()
                }
                Button(String(localized: "Disconnect", comment: "Tailscale disconnect button"), role: .destructive) {
                    disconnect()
                }
                .themedRow()
            } else {
                Button(String(localized: "Connect", comment: "Tailscale connect button")) { connect(restart: false) }
                    .disabled(isWorking || handoffMessage != nil || settings.normalizedControlURL == nil)
                    .themedRow()
            }
        } header: {
            Text("Status")
        } footer: {
            if isWholeDevice {
                Text("Use this instead of the Tailscale app. Only one VPN can be on at a time, so with the Tailscale app connected, HTTP capture can't run. Connected here, capture works on tailnet and internet traffic alike. MagicDNS names and tailnet addresses work in every app.")
            } else {
                Text("MagicDNS names and tailnet addresses work in rootshell's connections. Other apps on this device don't see the tailnet.")
            }
        }
    }

    private var inAppSection: some View {
        Section {
            Toggle(String(localized: "Connect Automatically", comment: "Tailscale in-app: start on demand"), isOn: $modeSettings.connectOnDemand)
                .themedRow()
            Toggle(String(localized: "Use in Local Shell", comment: "Tailscale in-app: local shell proxy"), isOn: $modeSettings.useInLocalShell)
                .themedRow()
        } header: {
            Text("rootshell Only")
        } footer: {
            Text(inAppFooter)
        }
    }

    private var inAppFooter: String {
        var parts = [
            String(localized: "Connect Automatically starts Tailscale the first time you connect to a tailnet device.", comment: "Tailscale in-app footer: on demand"),
        ]
        #if targetEnvironment(macCatalyst)
        parts.append(String(localized: "Use in Local Shell sets ALL_PROXY in new local shells, so tools that honor it, like curl, reach your tailnet.", comment: "Tailscale in-app footer: local shell (Mac)"))
        #else
        parts.append(String(localized: "Use in Local Shell lets curl and git in the local shell reach your tailnet.", comment: "Tailscale in-app footer: local shell"))
        #endif
        return parts.joined(separator: " ")
    }

    // MARK: Exit node

    /// Send Other Traffic Through SSH already takes what an exit node would.
    private var exitNodeBlocked: Bool { isWholeDevice && settings.sendsAllViaSSH && !exitNode.isOn }

    private var exitNodeSection: some View {
        Section {
            NavigationLink {
                TailnetExitNodePicker()
                    .settingsCloseItem()
            } label: {
                LabeledContent(String(localized: "Exit Node", comment: "Tailscale in-app exit node picker")) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(exitNodeName ?? String(localized: "None", comment: "Tailscale exit node: none"))
                            .foregroundStyle(.secondary)
                        if let problem = exitNodeProblem {
                            Text(problem).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            .disabled(exitNodeBlocked)
            .themedRow()
            if exitNode.isOn {
                Toggle(String(localized: "Allow Local Network Access", comment: "Tailscale exit node LAN access toggle"), isOn: allowLAN)
                    .disabled(isWorking)
                    .themedRow()
            }
        } footer: {
            Text(exitNodeFooter)
        }
    }

    private var exitNodeName: String? {
        guard let id = exitNode.id else { return nil }
        return status?.peers?.first { $0.nodeID == id }?.displayName ?? exitNode.displayName
    }

    private var exitNodeProblem: String? {
        switch status?.exitNodeProblem(for: exitNode.id) {
        case nil: nil
        case .notApplied: String(localized: "Not in use, disconnect and connect again", comment: "Tailscale exit node state: the system refused the VPN's routes")
        case .missing: String(localized: "Unavailable, traffic is stopped", comment: "Tailscale exit node state: it left the tailnet")
        case .offline: String(localized: "Offline, traffic is stopped", comment: "Tailscale exit node state")
        case .notOffered: String(localized: "No longer an exit node, traffic is stopped", comment: "Tailscale exit node state: the device stopped offering to be one")
        }
    }

    private var exitNodeFooter: String {
        if exitNodeBlocked {
            return String(localized: "Turn off Send Other Traffic Through SSH to use an exit node.", comment: "Tailscale exit node footer: conflicts with SSH egress")
        }
        return isWholeDevice
            ? String(localized: "An exit node carries all of this device's internet traffic. If it goes offline, traffic stops until you choose another one or None.", comment: "Tailscale exit node footer, Whole Device mode")
            : String(localized: "An exit node sends all of rootshell's connections through that device. Other apps aren't affected.", comment: "Tailscale in-app footer: exit node")
    }

    private var allowLAN: Binding<Bool> {
        Binding(get: { exitNode.allowLAN }, set: { allow in
            var choice = exitNode
            choice.allowLAN = allow
            let mode = mode
            modeSettings.setExitNode(choice, for: mode)
            isWorking = true
            Task {
                defer { isWorking = false }
                if let error = await TailnetController.setExitNode(choice, for: mode) {
                    errorMessage = error
                    modeSettings = TailnetModeSettings.load()
                }
            }
        })
    }

    private var deviceSection: some View {
        Section {
            LabeledContent(String(localized: "Device Name", comment: "Tailscale hostname row")) {
                TextField(String(localized: "Device Name", comment: "Tailscale hostname row"), text: $settings.hostname)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        if !isWholeDevice { Task { await engine.applyPrefs() } }
                    }
            }
            .themedRow()
            Toggle(String(localized: "Use Subnet Routes", comment: "Tailscale accept-routes toggle"), isOn: $settings.acceptRoutes)
                .themedRow()
            Toggle(String(localized: "Use Tailnet DNS", comment: "Tailscale accept-dns toggle"), isOn: $settings.acceptDNS)
                .themedRow()
            Toggle(String(localized: "Block Incoming Connections", comment: "Tailscale shields-up toggle"), isOn: $settings.shieldsUp)
                .themedRow()
        } header: {
            Text("Device")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Subnet routes let this device reach networks that other tailnet machines advertise.")
                Text(isWholeDevice
                     ? String(localized: "Tailnet DNS uses the servers and domains set up for your tailnet. Without it, reach devices by address.", comment: "Tailscale DNS toggle footer, Whole Device mode")
                     : String(localized: "Tailnet DNS uses the servers and domains set up for your tailnet. Device names work either way.", comment: "Tailscale DNS toggle footer, rootshell Only mode"))
                Text("Block Incoming Connections stops other tailnet devices from connecting to this one.")
            }
        }
    }

    private var egressSection: some View {
        Section {
            Picker(String(localized: "SSH Host", comment: "Tailscale SSH egress profile picker"), selection: $settings.sshEgressProfileID) {
                Text(String(localized: "None", comment: "Tailscale SSH egress: none")).tag(UUID?.none)
                ForEach(sshProfiles) { profile in
                    Text(profile.name).tag(UUID?.some(profile.id))
                }
            }
            .themedRow()

            Toggle(String(localized: "Send Other Traffic Through SSH", comment: "Tailscale: full tunnel through the SSH host"),
                   isOn: exitNode.isOn ? .constant(false) : $settings.sendAllViaSSH)
                .disabled(settings.sshEgressProfileID == nil || exitNode.isOn)
                .themedRow()

            NavigationLink {
                VPNRoutingRulesEditor(rules: $settings.rules)
                    .settingsCloseItem()
            } label: {
                LabeledContent(String(localized: "Routing Rules", comment: "Tailscale routing rules row")) {
                    Text("\(settings.rules.count)").foregroundStyle(.secondary)
                }
            }
            .disabled(settings.sshEgressProfileID == nil)
            .themedRow()

            NavigationLink {
                VPNDNSSettingsView(dnsServers: $settings.dnsServers)
                    .settingsCloseItem()
            } label: {
                LabeledContent(String(localized: "DNS Servers", comment: "Tailscale fallback DNS row")) {
                    Text(settings.dnsServers.isEmpty
                         ? String(localized: "Default", comment: "Tailscale fallback DNS: default")
                         : settings.dnsServers.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                }
            }
            .themedRow()
        } header: {
            Text("SSH Egress")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if exitNode.isOn {
                    Text("The exit node carries other traffic. Set Exit Node to None to send it through SSH instead.")
                }
                Text("Routing rules send matching domains or networks out through the SSH host, which can itself be on your tailnet. Names with an SSH rule are resolved on that host. Turn on Send Other Traffic Through SSH to route everything except the tailnet that way. The host's key must already be trusted from a terminal session.")
            }
        }
    }

    private func peersSection(_ peers: [TailnetStatus.Peer]) -> some View {
        Section {
            ForEach(peers) { peer in
                NavigationLink {
                    TailnetPeerDetailView(peer: peer, selfVersion: status?.version)
                        .settingsCloseItem()
                } label: {
                    peerRow(peer)
                }
                .hostAddressCopyMenu(name: peer.displayName, hostname: peer.dnsName, ipAddress: peer.ips?.first)
                .themedRow()
            }
        } header: {
            if let total = status?.devicesTotal, total > peers.count {
                Text("Devices (\(peers.count) of \(total))")
            } else {
                Text("Devices")
            }
        } footer: {
            if postQuantumSessions != nil {
                Text("\(Image(systemName: "lock.shield.fill")) marks a device whose current session is post-quantum encrypted.")
            }
        }
    }

    private func peerRow(_ peer: TailnetStatus.Peer) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "circle.fill")
                .font(.caption2)
                .foregroundStyle(peer.online ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(peer.displayName)
                    if peer.sessionSecurity(at: now) == .postQuantum {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .accessibilityLabel(Text("Post-quantum session"))
                    }
                    Spacer(minLength: 8)
                    if let os = peer.os, !os.isEmpty {
                        Text(os).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Group {
                    if let dnsName = peer.dnsName, !dnsName.isEmpty {
                        Text(dnsName).truncationMode(.middle)
                    }
                    if let ip = peer.ips?.first {
                        Text(ip)
                    }
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }

    /// Locked while on: the engine reads both only at start.
    private var serverSection: some View {
        Section {
            LabeledContent(String(localized: "Server", comment: "Tailscale coordination server row")) {
                TextField(String(localized: "Tailscale", comment: "Coordination server placeholder: Tailscale's own server"), text: $settings.controlURL)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .disabled(isActive)
            .themedRow()
            LabeledContent(String(localized: "Auth Key", comment: "Tailscale auth key row (signs in without the login page)")) {
                SecureField(String(localized: "Optional", comment: "Tailscale auth key placeholder"), text: $authKey)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .disabled(isActive)
            .themedRow()
        } header: {
            Text("Coordination Server")
        } footer: {
            Text(serverFooter)
        }
    }

    private var serverFooter: String {
        guard settings.normalizedControlURL != nil else {
            return String(localized: "Enter the server's HTTPS URL, like https://headscale.example.com.", comment: "Tailscale coordination server footer: invalid URL")
        }
        var parts = [
            String(localized: "Leave the server empty to use Tailscale. For Headscale or another self-hosted server, enter its URL. Switching servers signs in again as a new device.", comment: "Tailscale coordination server footer"),
            String(localized: "An auth key, like a Headscale pre-auth key, signs in a new device without the login page and is deleted once it has. Avoid ephemeral keys: the server removes the device soon after it goes offline.", comment: "Tailscale auth key footer"),
        ]
        if isActive {
            parts.append(String(localized: "Disconnect to change these.", comment: "Tailscale coordination server footer while connected"))
        }
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    private var accountSection: some View {
        Section {
            // Registered too: a node stuck short of Running still needs a way out.
            if status?.isRunning == true || status?.registered == true {
                Button(String(localized: "Sign Out", comment: "Tailscale sign-out button"), role: .destructive) {
                    showSignOutConfirmation = true
                }
                .confirmationDialog(
                    String(localized: "Sign out of Tailscale?", comment: "Tailscale sign-out confirmation"),
                    isPresented: $showSignOutConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(String(localized: "Sign Out", comment: "Tailscale sign-out button"), role: .destructive) { signOut() }
                }
                .themedRow()
            } else if !isActive {
                Button(String(localized: "Forget This Device", comment: "Tailscale: delete stored node keys"), role: .destructive) {
                    TailnetStateHandoff.forgetDevice()
                    didForgetDevice = true
                }
                .disabled(didForgetDevice)
                .themedRow()
            }
        } footer: {
            if !isActive {
                if didForgetDevice {
                    Text("Device forgotten. The next connect signs in as a new device.")
                } else {
                    Text("Forgetting the device deletes its Tailscale keys here; the next connect signs in as a new device.")
                }
            }
        }
    }

    // MARK: - Helpers

    private var sshProfiles: [ConnectionProfile] {
        profileManager.profiles.filter { !$0.isDeleted && ($0.connectionProtocol == .ssh || $0.connectionProtocol == .trzsz) }
    }

    /// Open sessions and how many are post-quantum; nil when none are open
    /// or the engine doesn't report handshake kinds.
    private var postQuantumSessions: (postQuantum: Int, total: Int)? {
        let open = (status?.peers ?? []).compactMap { $0.sessionSecurity(at: now) }
            .filter { $0 == .postQuantum || $0 == .classical }
        guard !open.isEmpty else { return nil }
        return (open.count(where: { $0 == .postQuantum }), open.count)
    }

    private var statusText: String {
        guard isActive else { return String(localized: "Off", comment: "Tailscale state") }
        if !isWholeDevice, !engine.isStarted {
            return String(localized: "On, starts when needed", comment: "Tailscale in-app state before first use")
        }
        guard let status else { return String(localized: "Connecting…", comment: "Tailscale state") }
        switch status.state {
        case "Running":
            return isWholeDevice
                ? String(localized: "Connected", comment: "Tailscale state")
                : String(localized: "Connected (rootshell only)", comment: "Tailscale state when running inside the app")
        case "NeedsLogin": return String(localized: "Needs Sign-In", comment: "Tailscale state")
        case "NeedsMachineAuth": return String(localized: "Waiting for Admin Approval", comment: "Tailscale state")
        case "Starting": return String(localized: "Starting…", comment: "Tailscale state")
        default: return String(localized: "Connecting…", comment: "Tailscale state")
        }
    }

    private var switchTitle: String {
        pendingMode == .rootshellOnly
            ? String(localized: "Switch to rootshell Only?", comment: "Tailscale mode switch confirmation title")
            : String(localized: "Switch to Whole Device?", comment: "Tailscale mode switch confirmation title")
    }

    private var switchMessage: String {
        let signInNote = TailnetStateHandoff.keepsIdentity
            ? String(localized: "You won't need to sign in again.", comment: "Tailscale mode switch: same device")
            : String(localized: "You may need to sign in again.", comment: "Tailscale mode switch: new sign-in")
        if pendingMode == .rootshellOnly {
            return String(localized: "The rootshell VPN will disconnect and Tailscale will reconnect inside rootshell.", comment: "Tailscale switch to in-app message") + " " + signInNote
        }
        return String(localized: "Tailscale will stop inside rootshell and reconnect as this device's VPN, replacing any other VPN.", comment: "Tailscale switch to VPN message") + " " + signInNote
    }

    // MARK: - Actions

    private func selectMode(_ newMode: TailnetMode) {
        guard newMode != mode else { return }
        if isActive {
            pendingMode = newMode
        } else {
            switchMode(to: newMode)
        }
    }

    /// Saves the mode on the latest stored settings (never the view's copy).
    private func storeMode(_ newMode: TailnetMode) {
        var stored = TailnetModeSettings.load()
        stored.mode = newMode
        TailnetModeSettings.store(stored)
        VPNWidgetFailure.clear(VPNTailnetProfile.id) // about the other mode
        VPNStartController.reloadWidgetTimelines()
        engine.syncRouting()
    }

    /// Changes mode, moving a running Tailscale over to the other side.
    private func switchMode(to newMode: TailnetMode) {
        let wasActive = isActive
        isWorking = true
        Task {
            defer {
                isWorking = false
                handoffMessage = nil
            }
            handoffMessage = String(localized: "Moving Tailscale…", comment: "Tailscale mode switch progress")
            do {
                switch newMode {
                case .rootshellOnly:
                    try await TailnetStateHandoff.moveToApp()
                    storeMode(.rootshellOnly)
                    if wasActive { try await engine.turnOn() }
                case .wholeDevice:
                    if TailnetModeSettings.load().inAppEnabled { await engine.turnOff() }
                    storeMode(.wholeDevice)
                    if wasActive {
                        try await vpnManager.startTailnetVPN()
                        login.watch()
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            modeSettings = TailnetModeSettings.load()
            status = nil
        }
    }

    private func connect(restart: Bool) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await TailnetController.connect(restart: restart)
                modeSettings = TailnetModeSettings.load()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        Task {
            if isWholeDevice {
                try? await vpnManager.stopVPN()
            } else {
                await engine.turnOff()
                modeSettings = TailnetModeSettings.load()
            }
        }
    }

    private func signIn() {
        isWorking = true
        Task {
            defer { isWorking = false }
            if let error = await login.signIn() {
                errorMessage = error
            }
        }
    }

    private func signOut() {
        login.cancel()
        Task {
            if let error = await TailnetController.logout() {
                errorMessage = error
            }
        }
    }

    /// Polls for display while connected; the login coordinator owns the
    /// login page.
    private func pollStatus() async {
        guard isConnected else {
            status = nil
            return
        }
        while !Task.isCancelled {
            status = await TailnetController.status()
            appliedSettings = VPNTailnetProfile.appliedSettings()
            now = Date()
            try? await Task.sleep(for: .seconds(login.isSigningIn ? 1 : 3))
        }
    }
}

#endif
