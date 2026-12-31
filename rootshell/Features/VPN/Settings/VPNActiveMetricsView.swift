//
//  VPNActiveMetricsView.swift
//  rootshell
//
//  Visual health metrics (flows, memory budget gauge, capacity alerts) and
//  collapsible technical tunnel details for an active VPN connection.
//

import SwiftUI

// MARK: - Live Connection Health Summary

struct VPNConnectionHealthView: View {
    let stats: VPNStatistics

    private static let tcpColor = VPNTrafficChart.downloadColor
    private static let udpColor = Color(red: 0.30, green: 0.82, blue: 0.78)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                flowsSummary

                if stats.extensionMemoryBudgetBytes > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 0.5)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 2)
                    memoryGauge
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            if stats.tcpCapacityDrops + stats.udpCapacityDrops > 0 {
                dropsWarning
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Active Flows

    private var flowsSummary: some View {
        let tcp = stats.activeTCPConnections
        let udp = stats.activeUDPConnections
        let splitTotal = tcp + udp

        return VStack(alignment: .leading, spacing: 6) {
            ConnectionMetricLabel(text: String(localized: "Active Flows", comment: "VPN active flows label"))

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(stats.activeConnections)")
                    .font(.system(size: 26, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.25), value: stats.activeConnections)
                if stats.activeConnections == 0 {
                    Text(String(localized: "Idle", comment: "VPN active flows when none are open"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                } else if stats.totalConnections > 0 {
                    Text(String(localized: "of \(stats.totalConnections)", comment: "VPN active flows out of total connections this session"))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            GeometryReader { proxy in
                let width = proxy.size.width
                let tcpRatio = splitTotal > 0 ? CGFloat(tcp) / CGFloat(splitTotal) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    if splitTotal > 0 {
                        HStack(spacing: 2) {
                            if tcp > 0 {
                                Capsule()
                                    .fill(Self.tcpColor)
                                    .frame(width: udp > 0 ? max(4, width * tcpRatio - 1) : width)
                            }
                            if udp > 0 {
                                Capsule()
                                    .fill(Self.udpColor)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
                .animation(.snappy(duration: 0.3), value: tcpRatio)
            }
            .frame(height: 4)
            .padding(.top, 2)

            HStack(spacing: 12) {
                legend("TCP", count: tcp, color: Self.tcpColor)
                legend("UDP", count: udp, color: Self.udpColor)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func legend(_ name: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(name)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .monospacedDigit()
        }
        .font(.caption)
    }

    // MARK: - Extension Memory Gauge

    private var memoryGauge: some View {
        let percent = stats.effectiveMemoryUsagePercent
        let clampedFraction = min(max(percent / 100.0, 0), 1)
        let ringColor: Color = percent >= 90 ? .red : (percent >= 75 ? .orange : Color.primary.opacity(0.75))

        return VStack(alignment: .leading, spacing: 6) {
            ConnectionMetricLabel(text: String(localized: "Extension Memory", comment: "VPN extension memory budget label"))

            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.08), lineWidth: 4)
                    Circle()
                        .trim(from: 0, to: max(0.02, clampedFraction))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.snappy(duration: 0.4), value: clampedFraction)
                    Text("\(Int(percent.rounded()))%")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(percent >= 75 ? ringColor : .primary)
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
                    Text(stats.formattedExtensionMemory)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                    Text(String(localized: "of \(stats.formattedMemoryBudget)", comment: "VPN extension memory budget caption"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if percent >= 90 {
                        Text(String(localized: "High pressure", comment: "VPN memory pressure critical warning"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.red)
                    } else if percent >= 75 {
                        Text(String(localized: "Elevated", comment: "VPN memory pressure elevated warning"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Capacity Drops Banner

    private var dropsWarning: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
            Text(String(
                localized: "Flow capacity drops: TCP \(stats.tcpCapacityDrops), UDP \(stats.udpCapacityDrops)",
                comment: "VPN warning when TCP or UDP flows were dropped"
            ))
            .font(.caption.weight(.medium).monospacedDigit())
            Spacer(minLength: 0)
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10), in: Capsule())
    }
}

// MARK: - Collapsible Technical Tunnel Details

struct VPNTunnelDetailsDisclosure: View {
    let stats: VPNStatistics?
    let profile: ConnectionProfile?
    let isLocalCapture: Bool
    #if !CHINA_BUILD
    let isTailnet: Bool
    let isInAppTailnet: Bool
    let tailnetStatus: TailnetStatus?
    #endif

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(
            String(localized: "Tunnel Details", comment: "VPN settings collapsible technical details"),
            isExpanded: $isExpanded
        ) {
            VStack(spacing: 8) {
                transportRows
                #if !CHINA_BUILD
                tailnetRows
                #endif
                runtimeRows
                profileRows
            }
            .padding(.top, 8)
            .padding(.bottom, 2)
        }
        .font(.subheadline)
    }

    // MARK: - Transport Rows

    @ViewBuilder
    private var transportRows: some View {
        if let transport = resolvedTransport {
            detailRow(String(localized: "Transport", comment: "VPN detail row"), transport)
        }
        if let port = stats?.tsshPort {
            detailRow(String(localized: "UDP Port", comment: "VPN detail row"), "\(port)")
        }
        if let tsshMTU = stats?.tsshMTU, tsshMTU > 0 {
            detailRow(String(localized: "TSSH MTU", comment: "VPN detail row"), "\(tsshMTU)")
        }
        if let tunMTU = stats?.tunMTU, tunMTU > 0 {
            detailRow(String(localized: "TUN MTU", comment: "VPN detail row"), "\(tunMTU)")
        }
    }

    // MARK: - Tailscale Live Rows

    #if !CHINA_BUILD
    @ViewBuilder
    private var tailnetRows: some View {
        if isTailnet || isInAppTailnet {
            detailRow(
                String(localized: "Mode", comment: "VPN Tailscale detail row"),
                isInAppTailnet
                    ? String(localized: "rootshell Only", comment: "Tailscale in-app mode")
                    : String(localized: "Whole Device", comment: "Tailscale whole-device mode")
            )
            if let tailnet = tailnetStatus?.tailnet, !tailnet.isEmpty {
                detailRow(String(localized: "Tailnet", comment: "VPN Tailscale detail row"), tailnet)
            }
            if let selfNode = tailnetStatus?.selfNode, let ip = selfNode.ips?.first {
                detailRow(String(localized: "Device IP", comment: "VPN Tailscale detail row"), ip, monospaced: true)
                    .hostAddressCopyMenu(name: selfNode.displayName, hostname: selfNode.dnsName, ipAddress: ip)
            }
            let peers = tailnetStatus?.devices ?? []
            if let total = tailnetStatus?.devicesTotal, total > peers.count {
                detailRow(
                    String(localized: "Devices", comment: "VPN Tailscale detail row when peer list is truncated"),
                    "\(total)"
                )
            } else if !peers.isEmpty {
                let online = peers.filter(\.online).count
                detailRow(
                    String(localized: "Peers Online", comment: "VPN Tailscale detail row"),
                    "\(online) / \(peers.count)"
                )
            }
            if isTailnet, let egress = tailnetStatus?.egress, !egress.isOff {
                let stateText = egress.localizedStateText
                let egressLabel = if let host = egress.host, !host.isEmpty, egress.state != "failed" {
                    "\(stateText) (\(host))"
                } else {
                    stateText
                }
                detailRow(
                    String(localized: "SSH Egress", comment: "VPN Tailscale detail row"),
                    egressLabel,
                    valueColor: egress.state == "failed" ? .orange : .secondary
                )
            }
        }
    }
    #endif

    // MARK: - Saved Profile Rows

    @ViewBuilder
    private var profileRows: some View {
        if let profile {
            Divider()
                .padding(.vertical, 2)

            HStack {
                Text(String(localized: "Saved Profile (applied on connect)", comment: "VPN tunnel details caption for profile settings"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                Spacer()
            }

            let endpoint = profile.sshConfig.port == 22
                ? profile.sshConfig.host
                : "\(profile.sshConfig.host):\(profile.sshConfig.port)"
            detailRow(String(localized: "Server", comment: "VPN detail row"), endpoint, monospaced: true)
                .hostAddressCopyMenu(name: profile.name, hostname: profile.sshConfig.host)

            let jumps = profile.sshConfig.jumpChain
            if !jumps.isEmpty {
                let summary = jumps.map(\.host).joined(separator: " → ")
                detailRow(
                    jumps.count == 1
                        ? String(localized: "Jump Host", comment: "VPN detail row")
                        : String(localized: "Jump Hosts", comment: "VPN detail row"),
                    summary,
                    monospaced: true
                )
            }

            if !profile.vpnDNSServers.isEmpty {
                detailRow(
                    String(localized: "DNS Servers", comment: "VPN detail row"),
                    profile.vpnDNSServers.joined(separator: ", "),
                    monospaced: true
                )
            }

            if !profile.vpnExcludedRoutes.isEmpty {
                detailRow(
                    String(localized: "Excluded Routes", comment: "VPN detail row"),
                    "\(profile.vpnExcludedRoutes.count)"
                )
            }
        }
    }

    // MARK: - Runtime & Diagnostic Rows

    @ViewBuilder
    private var runtimeRows: some View {
        if let stats {
            if stats.totalConnections > 0 {
                detailRow(String(localized: "Total Connections", comment: "VPN detail row"), "\(stats.totalConnections)")
            }
            if stats.extensionPhysFootprintBytes > 0 && stats.extensionMemoryBudgetBytes == 0 {
                detailRow(String(localized: "Ext Memory", comment: "VPN detail row"), stats.formattedExtensionMemory)
            }
            if stats.goHeapAllocBytes > 0 {
                detailRow(String(localized: "Go Heap", comment: "VPN detail row"), stats.formattedGoHeapAlloc)
            }
            if stats.goGoroutines > 0 {
                detailRow(String(localized: "Goroutines", comment: "VPN detail row"), "\(stats.goGoroutines)")
            }
        }
    }

    // MARK: - Helpers

    private var resolvedTransport: String? {
        if let label = stats?.displayTransportLabel {
            return label
        }
        #if !CHINA_BUILD
        if isTailnet || isInAppTailnet {
            return "Tailscale"
        }
        #endif
        if isLocalCapture {
            return String(localized: "Direct (Local Capture)", comment: "VPN transport label for local capture")
        }
        return profile?.vpnTransportName
    }

    private func detailRow(
        _ label: String,
        _ value: String,
        valueColor: Color = .secondary,
        monospaced: Bool = false
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .caption.monospacedDigit())
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }
}
