import SwiftUI

/// View for managing known SSH hosts
struct KnownHostsView: View {
    @StateObject private var manager = KnownHostsManager.shared
    @Setting(Settings.HostTrust.verifyHostKeyDNS) private var verifyHostKeyDNS
    @Setting(Settings.HostTrust.verifyHostKeyDNSResolver) private var dnsResolver
    @State private var showingClearAllAlert = false
    @State private var showingRemoveStaleAlert = false
    @State private var searchText = ""
    @State private var headerReplay = 0

    var body: some View {
        List {
            if searchText.isEmpty {
                Section {
                    KnownHostsHeaderView(
                        hosts: manager.allHosts,
                        dnsMode: verifyHostKeyDNS,
                        replayTrigger: headerReplay
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                dnsSection
            }

            if searchText.isEmpty {
                let groups = hostGroups
                groupSection(.week, groups)
                groupSection(.month, groups)
                groupSection(.halfYear, groups)
                groupSection(.stale, groups)
            } else if filteredHosts.isEmpty {
                Section {
                    Text("No matching hosts")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .themedRow()
                }
            } else {
                Section {
                    hostRows(filteredHosts)
                }
            }
        }
        .themedList()
        .refreshable {
            manager.reload()
            headerReplay += 1
        }
        .onChange(of: manager.allHosts.count) { old, new in
            if new > old { headerReplay += 1 }
        }
        .navigationTitle("Known Hosts")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search hosts")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !manager.allHosts.isEmpty {
                    Button(role: .destructive) {
                        showingClearAllAlert = true
                    } label: {
                        Text("Clear All")
                            .foregroundColor(.red)
                    }
                }
            }
        }
        .alert("Clear All Known Hosts?", isPresented: $showingClearAllAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Clear All", role: .destructive) {
                manager.removeAll()
            }
        } message: {
            Text("This will remove all trusted SSH host keys. You will need to verify and trust hosts again on your next connection.")
        }
        .alert(removeStaleTitle, isPresented: $showingRemoveStaleAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) {
                for host in staleHosts {
                    manager.removeHost(hostname: host.hostname, port: host.port)
                }
            }
        } message: {
            Text("You will need to verify and trust them again on your next connection.",
                 comment: "Known hosts: removing stale hosts alert message")
        }
    }

    // MARK: - DNS

    private var dnsSection: some View {
        Section {
            SecurityOptionPicker(
                title: "Verify Host Keys via DNS",
                options: HostKeyDNSVerification.allCases,
                selection: verifyHostKeyDNS,
                symbol: \.tileSymbol,
                name: \.displayName,
                detail: { $0.tileDescription(provider: dnsResolver.displayName) },
                onSelect: { $verifyHostKeyDNS.wrappedValue = $0 },
                pinKey: Settings.HostTrust.verifyHostKeyDNS.erased
            )
            .disabled(SettingFileLock.isReadOnly(Settings.HostTrust.verifyHostKeyDNS.name))
            .themedRow()
            .settingContextMenu(Settings.HostTrust.verifyHostKeyDNS)

            if verifyHostKeyDNS != .off {
                Picker(selection: $dnsResolver) {
                    ForEach(SSHFPDoHProvider.allCases, id: \.rawValue) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                } label: {
                    Text("DNS Resolver")
                        .settingRow(Settings.HostTrust.verifyHostKeyDNSResolver)
                }
                .pickerStyle(.menu)
                .disabled(SettingFileLock.isReadOnly(Settings.HostTrust.verifyHostKeyDNSResolver.name))
                .themedRow()
            }
        } header: {
            SettingGroupHeader("DNS (SSHFP)", group: .hostTrust)
        } footer: {
            if verifyHostKeyDNS != .off {
                Text("\(dnsResolver.displayName) sees the hostnames you connect to.",
                     comment: "SSHFP host key verification footer: privacy note naming the DNS provider")
            }
        }
    }

    // MARK: - Hosts

    private enum HostAge { case week, month, halfYear, stale }

    /// Hosts by when they were last verified, newest first.
    private var hostGroups: [HostAge: [KnownHost]] {
        let now = Date()
        let day: TimeInterval = 86_400
        let sorted = manager.allHosts.sorted { $0.lastSeen > $1.lastSeen }
        return Dictionary(grouping: sorted) { host -> HostAge in
            let age = now.timeIntervalSince(host.lastSeen)
            if age < 7 * day { return .week }
            if age < 30 * day { return .month }
            if age < 182 * day { return .halfYear }
            return .stale
        }
    }

    private var staleHosts: [KnownHost] {
        hostGroups[.stale] ?? []
    }

    @ViewBuilder
    private func groupSection(_ age: HostAge, _ groups: [HostAge: [KnownHost]]) -> some View {
        if let hosts = groups[age], !hosts.isEmpty {
            Section {
                hostRows(hosts)
            } header: {
                groupHeader(age)
            }
        }
    }

    /// Alert titles don't apply inflection markup, so resolve it here.
    private var removeStaleTitle: String {
        String(AttributedString(
            localized: "Remove ^[\(staleHosts.count) host](inflect: true) not seen in 6 months?",
            comment: "Known hosts: confirm removing hosts not connected to in six months"
        ).characters)
    }

    @ViewBuilder
    private func groupHeader(_ age: HostAge) -> some View {
        switch age {
        case .week:
            Text("This Week", comment: "Known hosts section: verified in the last 7 days")
        case .month:
            Text("This Month", comment: "Known hosts section: verified in the last 30 days")
        case .halfYear:
            Text("Earlier", comment: "Known hosts section: verified in the last 6 months")
        case .stale:
            HStack {
                Text("Not Seen in 6 Months", comment: "Known hosts section: not verified in over 6 months")
                Spacer()
                Button {
                    showingRemoveStaleAlert = true
                } label: {
                    Text("Remove", comment: "Known hosts: remove every host not seen in 6 months")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .textCase(nil)
            }
        }
    }

    private func hostRows(_ hosts: [KnownHost]) -> some View {
        ForEach(hosts) { host in
            NavigationLink(destination: KnownHostDetailView(host: host).settingsCloseItem()) {
                KnownHostRow(host: host)
            }
            .hostAddressCopyMenu(hostname: host.hostname)
        }
        .onDelete { offsets in
            for host in offsets.map({ hosts[$0] }) {
                manager.removeHost(hostname: host.hostname, port: host.port)
            }
        }
        .themedRow()
    }

    private var filteredHosts: [KnownHost] {
        manager.allHosts
            .filter { host in
                host.hostname.localizedCaseInsensitiveContains(searchText) ||
                host.displayName.localizedCaseInsensitiveContains(searchText)
            }
            .sorted { $0.lastSeen > $1.lastSeen }
    }
}

/// Laid out like an SSH key row: key type badge, then host, fingerprint, and
/// when it was last verified.
struct KnownHostRow: View {
    let host: KnownHost

    var body: some View {
        HStack(spacing: 12) {
            keyTypeBadge

            VStack(alignment: .leading, spacing: 2) {
                Text(host.displayName)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: shortFingerprint)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(host.lastSeen, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var keyTypeBadge: some View {
        if let type = SSHKey.KeyType(hostKeyType: host.keyType) {
            if type == .rsa, let bits = host.keySizeBits {
                KeyTypeBadge(label: "RSA \(bits)", tint: type.badgeTint)
            } else {
                KeyTypeBadge(parts: type.badgeParts)
            }
        } else {
            KeyTypeBadge(label: SSHKey.KeyType.label(forUnknownHostKeyType: host.keyType), tint: .secondary)
        }
    }

    /// Enough of the fingerprint to tell hosts apart; the detail screen has all of it.
    private var shortFingerprint: String {
        let body = host.fullFingerprint.dropFirst("SHA256:".count)
        guard body.count > 14 else { return "SHA256:\(body)" }
        return "SHA256:\(body.prefix(8))…\(body.suffix(4))"
    }
}

private extension HostKeyDNSVerification {
    var tileSymbol: String {
        switch self {
        case .off: "network.slash"
        case .ask: "text.bubble"
        case .trust: "checkmark.seal"
        }
    }

    func tileDescription(provider: String) -> String {
        switch self {
        case .off:
            String(localized: "Host keys are checked only against the hosts you've trusted.",
                   comment: "SSHFP host key verification description: off")
        case .ask:
            String(localized: "Checks the host's SSHFP records through \(provider) and shows the result in the trust prompt.",
                   comment: "SSHFP host key verification description: show in prompt")
        case .trust:
            String(localized: "Also skips the prompt when a DNSSEC-signed record from \(provider) matches.",
                   comment: "SSHFP host key verification description: trust DNSSEC matches")
        }
    }
}
