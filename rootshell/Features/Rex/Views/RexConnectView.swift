//
//  RexConnectView.swift
//  rootshell
//
//  The Rex tab of the New Connection sheet: the server on this Mac, the
//  servers this device is paired with, and pairing with another.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct RexConnectView: View {
    let onConnect: (RexEndpoint) -> Void

    /// Whether this build and device can reach any Rex server at all.
    static var isAvailable: Bool {
        RexEndpoint.localSocket(path: nil).isAvailable || canPair
    }

    /// Scanning or pasting a server's code: its tailnet address always
    /// works; a pairing link needs the tunnel this build may not carry.
    private static var canPair: Bool {
        #if CHINA_BUILD
        return false
        #else
        return true
        #endif
    }

    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var paired: [RexPairedServer] = []
    @State private var tailnet: [URL] = []
    @State private var showPairing = false
    @State private var forgetCandidate: RexPairedServer?
    @State private var storeError: String?

    var body: some View {
        List {
            if RexEndpoint.localSocket(path: nil).isAvailable {
                Section {
                    row(title: "rootplex",
                        detail: String(localized: "The rootplex server running on this Mac"),
                        symbol: "desktopcomputer") {
                        onConnect(.localRootplex)
                    }
                    .themedRow()
                    row(title: String(localized: "This Mac", comment: "Rex server on the same Mac"),
                        detail: String(localized: "The Rex server running on this Mac", comment: "Rex connect row detail"),
                        symbol: "desktopcomputer") {
                        onConnect(.localSocket(path: nil))
                    }
                    .themedRow()
                }
            }
            #if !CHINA_BUILD
            if Self.canPair {
                Section {
                    Group {
                        ForEach(tailnet, id: \.self) { url in
                            row(title: RexEndpoint.tailnet(url: url).displayName,
                                detail: url.host ?? url.absoluteString,
                                symbol: "network") {
                                onConnect(.tailnet(url: url))
                            }
                            .swipeActions {
                                Button("Forget", role: .destructive) { forgetTailnet(url) }
                            }
                            .contextMenuWithIcons {
                                Button("Forget", systemImage: "trash", role: .destructive) { forgetTailnet(url) }
                            }
                        }
                        ForEach(paired) { server in
                            row(title: server.name,
                                detail: String(
                                    localized: "Paired \(server.pairedAt.formatted(date: .abbreviated, time: .omitted))",
                                    comment: "Rex connect row detail: when the server was paired"),
                                symbol: "rectangle.split.2x1") {
                                onConnect(.paired(id: server.id, name: server.name))
                            }
                            .swipeActions {
                                Button("Forget", role: .destructive) { forgetCandidate = server }
                            }
                            .contextMenuWithIcons {
                                Button("Forget", systemImage: "trash", role: .destructive) { forgetCandidate = server }
                            }
                        }
                        Button {
                            showPairing = true
                        } label: {
                            Label("Pair with a Server…", systemImage: "qrcode.viewfinder")
                        }
                    }
                    .themedRow()
                } header: {
                    Text("Servers")
                } footer: {
                    Text(storeError ?? String(
                        localized: "Scan the code a server shows, or paste its address. A server on your tailnet needs this device on the same tailnet.",
                        comment: "Rex connect: servers footer"))
                }
            }
            #endif
            Section {
                Link(destination: URL(string: "https://github.com/kitknox/rootplex")!) {
                    Label("Learn about rootplex on GitHub", systemImage: "arrow.up.right.square")
                }
                .themedRow()
            }
        }
        .themedList()
        #if !CHINA_BUILD
        .sheet(isPresented: $showPairing) {
            RexPairingView { endpoint in
                showPairing = false
                onConnect(endpoint)
            }
            .themedSubSheet(sheetThemeColors)
        }
        .confirmationDialog(
            "Forget \(forgetCandidate?.name ?? "")?",
            isPresented: Binding(get: { forgetCandidate != nil }, set: { if !$0 { forgetCandidate = nil } }),
            titleVisibility: .visible
        ) {
            Button("Forget", role: .destructive) { forget() }
            Button("Cancel", role: .cancel) { forgetCandidate = nil }
        } message: {
            Text("This device will need to pair again to reach the server. The server keeps listing the device until it is removed there.")
        }
        .task {
            reload()
            for await _ in NotificationCenter.default.notifications(named: .rexPairedServersDidChange) {
                reload()
            }
        }
        #endif
    }

    private func row(title: String, detail: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .frame(width: 24)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func reload() {
        paired = RexPairingStore.servers().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        tailnet = RexTailnetServerStore.servers()
    }

    private func forgetTailnet(_ url: URL) {
        RexTailnetServerStore.remove(url)
        RexSessionStore.forget(RexEndpoint.tailnet(url: url).storeKey)
        reload()
    }

    private func forget() {
        guard let server = forgetCandidate else { return }
        forgetCandidate = nil
        do {
            try RexPairingStore.remove(id: server.id)
            RexSessionStore.forget(RexEndpoint.paired(id: server.id, name: server.name).storeKey)
            storeError = nil
        } catch {
            storeError = (error as? LocalizedError)?.errorDescription
        }
        reload()
    }
}
