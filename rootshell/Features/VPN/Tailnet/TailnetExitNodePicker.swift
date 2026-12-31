//
//  TailnetExitNodePicker.swift
//  rootshell
//
//  Chooses the device that carries traffic off the tailnet. Mullvad adds
//  hundreds of servers, so those are grouped by country and searchable.
//

#if !CHINA_BUILD

import SwiftUI

struct TailnetExitNodePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode = TailnetController.mode
    @State private var choice = TailnetController.exitNode
    @State private var status: TailnetStatus?
    @State private var hasLoaded = false
    @State private var nodes = TailnetExitNodes()
    @State private var search = ""
    @State private var expanded: Set<String> = []
    /// The row being applied; "" for None.
    @State private var applying: String?
    @State private var isConnecting = false
    @State private var errorMessage: String?

    private var isRunning: Bool { status?.isRunning == true }

    var body: some View {
        List {
            if search.isEmpty {
                Section {
                    row(id: nil, title: String(localized: "None", comment: "Tailscale exit node: none"), detail: nil, enabled: true)
                    if let missing = missingChoice {
                        row(id: choice.id, title: missing.name, detail: missing.reason, enabled: false)
                    }
                }
            }
            if isRunning {
                nodeSections
            } else {
                Section { notRunning.themedRow() }
            }
        }
        .themedList()
        .searchable(text: $search, prompt: Text("Search Exit Nodes"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle(String(localized: "Exit Node", comment: "Tailscale exit node picker title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await poll() }
        .onChange(of: search) { regroup() }
        .onReceive(NotificationCenter.default.publisher(for: TailnetController.settingsDidChange)) { _ in
            mode = TailnetController.mode
            choice = TailnetController.exitNode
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
    private var nodeSections: some View {
        if nodes.isEmpty {
            Section {
                Text(search.isEmpty
                     ? String(localized: "No exit nodes on this tailnet.", comment: "Browser exit nodes empty")
                     : String(localized: "No exit nodes match.", comment: "Tailscale exit node search: no results"))
                    .foregroundStyle(.secondary)
                    .themedRow()
            }
        }
        if !nodes.devices.isEmpty {
            Section {
                ForEach(nodes.devices, id: \.nodeID) { peerRow($0, title: $0.displayName, detail: $0.ips?.first) }
            } header: {
                Text("Your Devices")
            }
        }
        if !nodes.countries.isEmpty {
            Section {
                ForEach(nodes.countries) { country in
                    DisclosureGroup(isExpanded: isExpanded(country)) {
                        ForEach(country.nodes, id: \.nodeID) { peer in
                            peerRow(peer, title: peer.city ?? peer.displayName, detail: peer.displayName)
                        }
                    } label: {
                        HStack {
                            Text(country.name)
                            Spacer()
                            if country.nodes.contains(where: { $0.nodeID == choice.id }) {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                            }
                            Text(country.nodes.count, format: .number).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .themedRow()
                }
            } header: {
                Text("Locations")
            }
        }
    }

    @ViewBuilder
    private var notRunning: some View {
        if status?.needsLogin == true {
            Text("Sign in to Tailscale to choose an exit node.").foregroundStyle(.secondary)
        } else if isConnecting || TailnetController.isActive || !hasLoaded {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading exit nodes…").foregroundStyle(.secondary)
            }
        } else {
            Button(String(localized: "Connect to Load Exit Nodes", comment: "Browser connect Tailscale button")) { connect() }
        }
    }

    private func peerRow(_ peer: TailnetStatus.Peer, title: String, detail: String?) -> some View {
        row(
            id: peer.nodeID, title: title,
            detail: peer.online ? detail : String(localized: "Offline", comment: "Browser exit node offline"),
            enabled: peer.online, name: peer.displayName
        )
    }

    /// `name` is what's saved, when it differs from the title.
    private func row(id: String?, title: String, detail: String?, enabled: Bool, name: String? = nil) -> some View {
        Button {
            select(id: id, name: name ?? title)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(enabled ? .primary : .secondary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                if applying == id ?? "" {
                    ProgressView()
                } else if choice.id == id {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled || applying != nil)
        .accessibilityAddTraits(choice.id == id ? .isSelected : [])
        .themedRow()
    }

    /// The saved choice when the exit nodes below don't include it.
    private var missingChoice: (name: String, reason: String)? {
        guard isRunning, let id = choice.id, let name = choice.displayName else { return nil }
        let peer = status?.peers?.first { $0.nodeID == id }
        guard peer?.exitNodeOption != true else { return nil }
        return (name, peer == nil
            ? String(localized: "Not on this tailnet", comment: "Tailscale: the chosen exit node no longer exists")
            : String(localized: "No longer an exit node", comment: "Tailscale: the chosen device stopped offering to be an exit node"))
    }

    private func isExpanded(_ country: TailnetExitNodes.Country) -> Binding<Bool> {
        Binding(
            get: { !search.isEmpty || expanded.contains(country.id) },
            set: { if $0 { expanded.insert(country.id) } else { expanded.remove(country.id) } }
        )
    }

    // MARK: - Actions

    private func select(id: String?, name: String) {
        // Tapping the current one retries routes the system refused.
        guard id != choice.id || status?.settingsError != nil else { return dismiss() }
        applying = id ?? ""
        var new = choice
        new.id = id
        new.name = id == nil ? nil : name
        Task {
            defer { applying = nil }
            if let error = await TailnetController.setExitNode(new, for: mode) {
                errorMessage = error
            } else {
                choice = new
                dismiss()
            }
        }
    }

    private func connect() {
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                try await TailnetController.connect()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func regroup() {
        let grouped = TailnetExitNodes(peers: status?.peers ?? [], search: search)
        if grouped != nodes { nodes = grouped }
    }

    private func poll() async {
        while !Task.isCancelled {
            status = TailnetController.isActive ? await TailnetController.status() : nil
            regroup()
            if !hasLoaded, let country = status?.peers?.first(where: { $0.nodeID == choice.id })?.country {
                expanded.insert(country)
            }
            hasLoaded = true
            try? await Task.sleep(for: .seconds(isRunning ? 3 : 1))
        }
    }
}

#endif
