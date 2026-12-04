//
//  TailnetPeerDetailView.swift
//  rootshell
//
//  One tailnet device: how the WireGuard session with it is encrypted, and
//  the Tailscale version on each end.
//

#if !CHINA_BUILD

import SwiftUI

/// How the WireGuard session with a peer is, or next will be, encrypted.
enum TailnetSessionSecurity: Equatable {
    case postQuantum
    case postQuantumReady
    case classical
    case classicalIdle
}

extension TailnetStatus.Peer {
    /// WireGuard drops a session's keys 180 s after its handshake.
    static let sessionLifetime: TimeInterval = 180
    /// First Tailscale release with hybrid post-quantum handshakes.
    static let hybridMinimumVersion = (major: 1, minor: 106)

    func hasSession(at now: Date) -> Bool {
        guard let lastHandshake else { return false }
        return now.timeIntervalSince1970 - lastHandshake < Self.sessionLifetime
    }

    /// Nil when the engine doesn't report handshake kinds (an older Mac
    /// system extension). Hybrid has no fallback, so a live hybrid session is
    /// post-quantum.
    func sessionSecurity(at now: Date) -> TailnetSessionSecurity? {
        guard let hybrid else { return nil }
        switch (hybrid, hasSession(at: now)) {
        case (true, true): return .postQuantum
        case (true, false): return .postQuantumReady
        case (false, true): return .classical
        case (false, false): return .classicalIdle
        }
    }

    /// Capability version of the first hybrid release (1.106).
    static let hybridCapVersion = 152

    /// From the release when known, else the capability version; nil when
    /// neither came.
    var versionSupportsHybrid: Bool? {
        let parts = (version ?? "").split(separator: ".").compactMap { Int($0) }
        if parts.count >= 2 {
            let minimum = Self.hybridMinimumVersion
            return (parts[0], parts[1]) >= (minimum.major, minimum.minor)
        }
        guard let capVersion, capVersion > 0 else { return nil }
        return capVersion >= Self.hybridCapVersion
    }

    /// Tailscale's server doesn't share peers' releases, so this falls back
    /// to a range read from the capability version.
    var versionText: String? {
        if let version, !version.isEmpty { return version }
        switch versionSupportsHybrid {
        case .some(true): return String(localized: "1.106 or Later", comment: "Tailscale peer version estimated from its capability version")
        case .some(false): return String(localized: "Before 1.106", comment: "Tailscale peer version estimated from its capability version")
        case .none: return nil
        }
    }

    var isVersionEstimated: Bool { (version ?? "").isEmpty && capVersion != nil }
}

struct TailnetPeerDetailView: View {
    @State private var peer: TailnetStatus.Peer
    @State private var selfVersion: String?
    @State private var now = Date()

    init(peer: TailnetStatus.Peer, selfVersion: String?) {
        _peer = State(initialValue: peer)
        _selfVersion = State(initialValue: selfVersion)
    }

    var body: some View {
        List {
            if let security = peer.sessionSecurity(at: now) {
                summarySection(security)
            }
            sessionSection
            versionSection
            deviceSection
        }
        .themedList()
        .navigationTitle(peer.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await poll() }
    }

    // MARK: - Sections

    private func summarySection(_ security: TailnetSessionSecurity) -> some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: symbol(for: security))
                    .font(.system(size: 34))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(color(for: security))
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(for: security)).font(.headline)
                    Text(detail(for: security)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .themedRow()
        }
    }

    private var sessionSection: some View {
        Section {
            if let hybrid = peer.hybrid {
                LabeledContent(String(localized: "Key Exchange", comment: "Tailscale peer: WireGuard handshake algorithm row")) {
                    Text(verbatim: hybrid ? "X25519 + ML-KEM-768" : "X25519").foregroundStyle(.secondary)
                }
                .themedRow()
            }
            LabeledContent(String(localized: "Last Handshake", comment: "Tailscale peer: last WireGuard handshake row")) {
                Text(lastHandshakeText).foregroundStyle(.secondary)
            }
            .themedRow()
            if peer.hasSession(at: now), let pathText {
                LabeledContent(String(localized: "Connection", comment: "Tailscale peer: direct or relayed path row")) {
                    Text(pathText).foregroundStyle(.secondary)
                }
                .themedRow()
            }
        } header: {
            Text("Session")
        }
    }

    private var versionSection: some View {
        Section {
            LabeledContent(String(localized: "This Device", comment: "Tailscale version row for this device")) {
                Text(selfVersion ?? unknownText).foregroundStyle(.secondary)
            }
            .themedRow()
            LabeledContent(peer.displayName) {
                Text(peer.versionText ?? unknownText).foregroundStyle(.secondary)
            }
            .themedRow()
        } header: {
            Text("Tailscale Version")
        } footer: {
            if peer.isVersionEstimated, let capVersion = peer.capVersion {
                Text("The coordination server doesn't share other devices' exact Tailscale versions. This range comes from the capability version \(peer.displayName) reports (\(capVersion)).")
            }
        }
    }

    private var deviceSection: some View {
        Section {
            LabeledContent(String(localized: "Status", comment: "Tailscale peer: online state row")) {
                Text(peer.online
                     ? String(localized: "Online", comment: "Tailscale peer state")
                     : String(localized: "Offline", comment: "Tailscale peer state"))
                    .foregroundStyle(.secondary)
            }
            .themedRow()
            if let os = peer.os, !os.isEmpty {
                LabeledContent(String(localized: "OS", comment: "Tailscale peer: operating system row"), value: os)
                    .themedRow()
            }
            if let dnsName = peer.dnsName, !dnsName.isEmpty {
                LabeledContent(String(localized: "Name", comment: "Tailscale peer: MagicDNS name row")) {
                    Text(dnsName).font(.body.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .hostAddressCopyMenu(name: peer.displayName, hostname: dnsName)
                .themedRow()
            }
            ForEach(peer.ips ?? [], id: \.self) { ip in
                LabeledContent(ip.contains(":") ? "IPv6" : "IPv4") {
                    Text(ip).font(.body.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .hostAddressCopyMenu(ipAddress: ip)
                .themedRow()
            }
        } header: {
            Text("Device")
        }
    }

    // MARK: - Text

    private var unknownText: String {
        String(localized: "Unknown", comment: "Tailscale version not reported")
    }

    private var lastHandshakeText: String {
        guard let lastHandshake = peer.lastHandshake else {
            return String(localized: "None", comment: "Tailscale peer: no WireGuard handshake yet")
        }
        return Date(timeIntervalSince1970: lastHandshake).formatted(.relative(presentation: .named))
    }

    private var pathText: String? {
        switch peer.path {
        case "direct": return String(localized: "Direct", comment: "Tailscale peer path")
        case "peerRelay": return String(localized: "Peer Relay", comment: "Tailscale peer path through another tailnet device")
        case "derp":
            guard let relay = peer.relay, !relay.isEmpty else {
                return String(localized: "Relayed", comment: "Tailscale peer path through a DERP server")
            }
            return String(localized: "Relayed (\(relay))", comment: "Tailscale peer path through a DERP server; region code")
        default: return nil
        }
    }

    private func symbol(for security: TailnetSessionSecurity) -> String {
        switch security {
        case .postQuantum: "lock.shield.fill"
        case .postQuantumReady: "lock.shield"
        case .classical, .classicalIdle: "lock.fill"
        }
    }

    private func color(for security: TailnetSessionSecurity) -> Color {
        switch security {
        case .postQuantum, .postQuantumReady: .green
        case .classical, .classicalIdle: .orange
        }
    }

    private func title(for security: TailnetSessionSecurity) -> String {
        switch security {
        case .postQuantum:
            String(localized: "Post-Quantum Encrypted", comment: "Tailscale peer: session uses a hybrid post-quantum handshake")
        case .postQuantumReady:
            String(localized: "Post-Quantum Ready", comment: "Tailscale peer: no session, next one is post-quantum")
        case .classical, .classicalIdle:
            String(localized: "Classical Encryption", comment: "Tailscale peer: session uses X25519 only")
        }
    }

    private func detail(for security: TailnetSessionSecurity) -> String {
        switch security {
        case .postQuantum:
            return String(localized: "This session's keys come from a hybrid X25519 and ML-KEM-768 handshake, so recorded traffic stays private even against a future quantum computer.", comment: "Tailscale peer: post-quantum session explanation")
        case .postQuantumReady:
            return String(localized: "No session is open right now. The next connection starts with a post-quantum handshake.", comment: "Tailscale peer: post-quantum ready explanation")
        case .classical:
            return String(localized: "This session uses X25519 key exchange.", comment: "Tailscale peer: classical session") + " " + classicalReason
        case .classicalIdle:
            return String(localized: "No session is open right now.", comment: "Tailscale peer: no session") + " " + classicalReason
        }
    }

    private var classicalReason: String {
        let name = peer.displayName
        switch peer.versionSupportsHybrid {
        case .some(false):
            return String(localized: "Post-quantum handshakes need Tailscale 1.106 or later on both devices. Update \(name) to turn them on.", comment: "Tailscale peer: classical because the peer's Tailscale is old; device name")
        case .some(true):
            return String(localized: "\(name) runs a new enough Tailscale, but the coordination server hasn't turned on post-quantum handshakes with it.", comment: "Tailscale peer: classical though both sides support post-quantum; device name")
        case .none:
            return String(localized: "Post-quantum handshakes need Tailscale 1.106 or later on both devices.", comment: "Tailscale peer: classical, peer version unknown")
        }
    }

    // MARK: - Polling

    private func poll() async {
        while !Task.isCancelled {
            if let status = await TailnetController.status() {
                selfVersion = status.version
                if let fresh = status.peers?.first(where: { $0.id == peer.id }) {
                    peer = fresh
                }
            }
            now = Date()
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

#endif
