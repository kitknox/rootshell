//
//  VPNStatusRow.swift
//  rootshell
//
//  Active VPN hero status card and compact disconnected status indicator.
//

import SwiftUI
import NetworkExtension

struct VPNStatusRow: View {
    #if !CHINA_BUILD
    var tailnetStatus: TailnetStatus? = nil
    #endif
    var onRequestDisconnect: (() -> Void)? = nil

    @Environment(\.sheetThemeColors) private var sheetThemeColors
    #if !CHINA_BUILD
    @Environment(\.openHTTPCapture) private var openHTTPCapture
    #endif
    @State private var vpnManager = VPNManager.shared
    #if !CHINA_BUILD
    @State private var engine = TailnetInAppEngine.shared
    #endif
    @State private var profileManager = ConnectionProfileManager.shared

    var body: some View {
        if showsHeroCard {
            heroCard
        } else {
            compactStatusRow
        }
    }

    // MARK: - Hero Card (Active / Disconnecting)

    private var heroCard: some View {
        VPNConnectedHero(
            mark: heroMark,
            title: heroTitle,
            subtitle: heroSubtitle,
            statusText: heroStatusText,
            statusColor: dotColor,
            isBusy: isBusy,
            isDisconnecting: vpnManager.status == .disconnecting,
            connectedSince: activeConnectedSince,
            specs: heroSpecs,
            copyName: copyMenuName,
            copyHostname: copyMenuHostname,
            copyIPAddress: copyMenuIPAddress,
            onDisconnect: onRequestDisconnect,
            onOpenCapture: openCaptureAction
        )
        .listRowInsets(EdgeInsets())
    }

    private var heroMark: VPNConnectedHero.Mark {
        #if !CHINA_BUILD
        if isTailnet || showsInAppTailnet {
            return .asset("TailscaleLogo")
        }
        #endif
        return .symbol(heroSymbolName)
    }

    private var openCaptureAction: (() -> Void)? {
        #if !CHINA_BUILD
        if isLocalCapture, onRequestDisconnect != nil, let openHTTPCapture {
            return { openHTTPCapture() }
        }
        #endif
        return nil
    }

    private var heroStatusText: String {
        #if !CHINA_BUILD
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            if engine.status?.needsLogin == true {
                return String(localized: "Needs Sign-In", comment: "VPN hero status: in-app Tailscale needs login")
            }
            return isBusy
                ? String(localized: "Connecting", comment: "VPN status: establishing connection")
                : String(localized: "Connected", comment: "VPN status: active connection")
        }
        #endif
        return vpnManager.status.displayString
    }

    private var heroSpecs: [VPNConnectedHero.Spec] {
        var specs: [VPNConnectedHero.Spec] = []
        if let since = activeConnectedSince {
            let value = Calendar.current.isDateInToday(since)
                ? since.formatted(date: .omitted, time: .shortened)
                : since.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            specs.append(.init(label: String(localized: "Since", comment: "VPN hero spec: time the connection started"), value: value))
        }
        #if !CHINA_BUILD
        if isTailnet {
            specs.append(.init(
                label: String(localized: "Mode", comment: "VPN Tailscale detail row"),
                value: String(localized: "Whole Device", comment: "Tailscale whole-device mode")
            ))
        } else if showsInAppTailnet {
            if TailnetPlatform.supportsWholeDevice {
                specs.append(.init(
                    label: String(localized: "Mode", comment: "VPN Tailscale detail row"),
                    value: String(localized: "rootshell Only", comment: "Tailscale in-app mode")
                ))
            }
        } else if let transport = transportChipText {
            specs.append(.init(label: String(localized: "Transport", comment: "VPN detail row"), value: transport))
        }
        if let ip = tailnetSelfIP {
            specs.append(.init(label: String(localized: "Address", comment: "VPN hero spec: this device's tunnel address"), value: ip, monospaced: true))
        }
        #else
        if let transport = transportChipText {
            specs.append(.init(label: String(localized: "Transport", comment: "VPN detail row"), value: transport))
        }
        #endif
        return specs
    }

    #if !CHINA_BUILD
    private var compactTailnetTile: some View {
        let strokeColor = sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
        return Image("TailscaleLogo")
            .renderingMode(.original)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 24, height: 24)
            .frame(width: 44, height: 44)
            .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(strokeColor, lineWidth: 2))
                    .offset(x: 3, y: 3)
            }
            .accessibilityHidden(true)
    }
    #endif

    // MARK: - Compact Status Row (Disconnected / Waiting)

    private var compactStatusRow: some View {
        HStack(spacing: 12) {
            #if !CHINA_BUILD
            if showsInAppTailnet {
                compactTailnetTile
            } else {
                statusDot
            }
            #else
            statusDot
            #endif

            VStack(alignment: .leading, spacing: 2) {
                Text(compactTitle)
                    .font(.headline)
                if let subtitle = compactSubtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if isBusy {
                Image(systemName: "arrow.trianglehead.2.clockwise")
                    .symbolEffect(.rotate, isActive: true)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var statusDot: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 12, height: 12)
    }

    // MARK: - State & Metadata Resolution

    private var showsHeroCard: Bool {
        if vpnManager.status.isActive || vpnManager.status == .disconnecting {
            return true
        }
        #if !CHINA_BUILD
        if showsInAppTailnet && engine.isRunning {
            return true
        }
        #endif
        return false
    }

    private var activeProfile: ConnectionProfile? {
        guard let id = vpnManager.activeProfileID else { return nil }
        return profileManager.profile(for: id)
    }

    private var isLocalCapture: Bool {
        vpnManager.activeProfileID == VPNDirectProfile.id
    }

    private var activeConnectedSince: Date? {
        if vpnManager.status.isActive {
            return vpnManager.connectedSince
        }
        #if !CHINA_BUILD
        if showsInAppTailnet && engine.isRunning {
            return engine.connectedSince
        }
        #endif
        return nil
    }

    private var heroTitle: String {
        #if !CHINA_BUILD
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            return String(localized: "Tailscale", comment: "VPN hero title for in-app Tailscale")
        }
        if isTailnet {
            return String(localized: "Tailscale", comment: "VPN hero title for whole-device Tailscale")
        }
        #endif
        if let name = vpnManager.activeProfileName, !name.isEmpty {
            return name
        }
        return vpnManager.status.displayString
    }

    private var heroSubtitle: String? {
        #if !CHINA_BUILD
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            if let subtitle = tailnetPeerSubtitle(for: engine.status) {
                return subtitle
            }
            return String(localized: "Tailscale inside rootshell, no VPN", comment: "VPN status subtitle when Tailscale runs in-app")
        }
        if isTailnet {
            if let subtitle = tailnetPeerSubtitle(for: tailnetStatus) {
                return subtitle
            }
            return VPNTailnetProfile.summary()
        }
        #endif
        if isLocalCapture {
            return String(localized: "Local HTTP capture · No remote server", comment: "VPN hero subtitle for Local Capture")
        }
        if let profile = activeProfile {
            return profile.displayString
        }
        if let id = vpnManager.activeProfileID,
           let snapshot = VPNSharedProfileStore.profile(id: id),
           !snapshot.pickerSubtitle.isEmpty {
            return snapshot.pickerSubtitle
        }
        return nil
    }

    #if !CHINA_BUILD
    private func tailnetPeerSubtitle(for status: TailnetStatus?) -> String? {
        guard let status, let tailnet = status.tailnet, !tailnet.isEmpty else { return nil }
        let peers = status.peers ?? []
        let totalCount = status.peersTotal ?? peers.count
        guard totalCount > 0 else { return tailnet }
        // Only show an exact online count when the returned peer list isn't truncated.
        if let total = status.peersTotal, total > peers.count {
            return String(localized: "\(tailnet) · \(total) devices", comment: "Tailscale subtitle when peer list is truncated")
        }
        let onlineCount = peers.filter(\.online).count
        return String(localized: "\(tailnet) · \(onlineCount)/\(peers.count) online", comment: "Tailscale subtitle with tailnet and exact online peers")
    }
    #endif

    private var transportChipText: String? {
        #if !CHINA_BUILD
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            return nil
        }
        if isTailnet {
            return String(localized: "Whole Device", comment: "VPN transport badge for whole-device Tailscale")
        }
        #endif
        if let label = vpnManager.statistics?.displayTransportLabel {
            return label
        }
        if let profile = activeProfile {
            return profile.vpnTransportName
        }
        return nil
    }

    #if !CHINA_BUILD
    private var effectiveTailnetStatus: TailnetStatus? {
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            return engine.status
        }
        if isTailnet {
            return tailnetStatus
        }
        return nil
    }

    private var tailnetSelfIP: String? {
        effectiveTailnetStatus?.selfNode?.ips?.first
    }
    #endif

    private var copyMenuName: String? {
        #if !CHINA_BUILD
        if let node = effectiveTailnetStatus?.selfNode {
            return node.displayName
        }
        #endif
        return activeProfile?.name
    }

    private var copyMenuHostname: String? {
        #if !CHINA_BUILD
        if let dns = effectiveTailnetStatus?.selfNode?.dnsName, !dns.isEmpty {
            return dns
        }
        #endif
        return activeProfile?.sshConfig.host
    }

    private var copyMenuIPAddress: String? {
        #if !CHINA_BUILD
        if let ip = tailnetSelfIP, !ip.isEmpty {
            return ip
        }
        #endif
        return nil
    }

    private var heroSymbolName: String {
        if isLocalCapture {
            return "waveform.path.ecg"
        }
        if let profile = activeProfile {
            return profile.connectionProtocol.iconName
        }
        return "lock.shield.fill"
    }

    private var compactTitle: String {
        #if !CHINA_BUILD
        if showsInAppTailnet { return inAppTitle }
        #endif
        return vpnManager.status.displayString
    }

    private var compactSubtitle: String? {
        #if !CHINA_BUILD
        if showsInAppTailnet {
            return String(localized: "Tailscale inside rootshell, no VPN", comment: "VPN status subtitle when Tailscale runs in-app")
        }
        #endif
        guard vpnManager.status.isActive else { return nil }
        return vpnManager.activeProfileName
    }

    private var isBusy: Bool {
        #if !CHINA_BUILD
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            return engine.isStarted && engine.status?.isRunning != true && engine.status?.needsLogin != true
        }
        #endif
        return vpnManager.status == .connecting || vpnManager.status == .reasserting
    }

    #if !CHINA_BUILD
    private var isTailnet: Bool {
        (vpnManager.status.isActive || vpnManager.status == .disconnecting)
            && vpnManager.activeProfileID == VPNTailnetProfile.id
    }

    /// No VPN is up, but Tailscale runs inside rootshell; show that instead of
    /// a bare "Disconnected".
    private var showsInAppTailnet: Bool {
        guard !vpnManager.status.isActive && vpnManager.status != .disconnecting else { return false }
        let mode = TailnetModeSettings.load()
        return mode.effectiveMode == .rootshellOnly && (mode.inAppEnabled || engine.isStarted)
    }

    private var inAppTitle: String {
        guard engine.isStarted else {
            return String(localized: "Tailscale on, starts when needed", comment: "VPN status: in-app Tailscale waiting for first use")
        }
        switch engine.status?.state {
        case "Running": return String(localized: "Tailscale connected", comment: "VPN status: in-app Tailscale running")
        case "NeedsLogin": return String(localized: "Tailscale needs sign-in", comment: "VPN status: in-app Tailscale needs login")
        case "NeedsMachineAuth": return String(localized: "Tailscale waiting for approval", comment: "VPN status: in-app Tailscale awaiting admin")
        default: return String(localized: "Tailscale connecting…", comment: "VPN status: in-app Tailscale starting")
        }
    }
    #endif

    private var dotColor: Color {
        #if !CHINA_BUILD
        if !vpnManager.status.isActive && vpnManager.status != .disconnecting && showsInAppTailnet {
            guard engine.isStarted else { return .gray }
            if engine.status?.isRunning == true { return .green }
            return .orange
        }
        #endif
        return statusColor
    }

    private var statusColor: Color {
        switch vpnManager.status {
        case .connected:
            return .green
        case .connecting, .reasserting:
            return .orange
        case .disconnecting:
            return .yellow
        case .disconnected, .invalid:
            return .gray
        @unknown default:
            return .gray
        }
    }
}
