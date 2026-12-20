//
//  RexConnectionInfoSections.swift
//  rootshell
//
//  Mirrors HerdrConnectionInfoSections. The snapshot is read from the
//  controller's live model, so refreshes are synchronous and cheap.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct RexConnectionInfoSections: View {
    let request: RexConnectionInfo
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: RexConnectionSnapshot?
    @State private var errorMessage: String?
    @State private var ended = false
    @State private var resolvedControllerID: UUID?

    private struct RefreshKey: Hashable {
        let active: Bool
        let ended: Bool
    }

    var body: some View {
        Group {
            statusSection
            if let snapshot {
                serverSection(snapshot.server)
                clientSection(snapshot.client)
                if request.sessionID != nil { tabSection(snapshot) }
            }
        }
    }

    // Attach lifecycle work to one stable section, not to the group of sections.
    private var statusSection: some View {
        Section(request.serverKind.name) {
            if snapshot == nil && errorMessage == nil {
                ProgressView("Loading server information…")
                    .themedRow()
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .themedRow()
            }
            if let snapshot {
                row("State", snapshot.client.state)
                HStack {
                    Text(errorMessage == nil ? "Updated" : "Last Updated · Stale")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(snapshot.updatedAt, style: .time)
                }
                .themedRow()
            }
        }
        .task(id: RefreshKey(active: scenePhase == .active, ended: ended)) {
            guard scenePhase == .active, !ended else { return }
            while !Task.isCancelled && !ended {
                refresh()
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexControllerDidEnd)) { note in
            guard note.object as? UUID == request.gatewayID else { return }
            ended = true
            errorMessage = RexConnectionInfoError.ended.localizedDescription
        }
    }

    @MainActor
    private func refresh() {
        guard !ended else { return }
        guard let controller = RexController.controller(forGateway: request.gatewayID) else {
            errorMessage = RexConnectionInfoError.unavailable.localizedDescription
            if resolvedControllerID != nil || request.controllerID != nil { ended = true }
            return
        }
        let expectedID = request.controllerID ?? resolvedControllerID
        guard !controller.didEnd, expectedID == nil || expectedID == controller.connectionInfoID else {
            ended = true
            errorMessage = RexConnectionInfoError.ended.localizedDescription
            return
        }
        resolvedControllerID = controller.connectionInfoID
        do {
            snapshot = try controller.connectionSnapshot(for: request)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            if controller.didEnd { ended = true }
        }
    }

    private func serverSection(_ server: RexConnectionSnapshot.Server) -> some View {
        Section("Server") {
            row("Name", server.name)
            row("Reached Via", server.reachedVia)
            if server.address != nil { row("Address", server.address) }
            row("Socket", server.socketPath)
            row("Version", server.version)
            row("Protocol", server.wireProtocol)
            row("API Revision", server.apiRevision.map { "\($0) (client \(Rex.minimumRevision)–\(Rex.apiRevision))" })
            row("Server API Maximum", server.apiServerRevision.map { String($0) })
            if let policy = server.status?.devicePolicy, policy.managed {
                row("Managed By", policy.managedBy ?? String(localized: "Device policy"))
            }
            if let plugins = server.status?.plugins, !plugins.isEmpty {
                row("Block Plugins", plugins.map { plugin in
                    plugin.name + (plugin.availability.map { " (\($0.message ?? $0.state))" } ?? "")
                }.joined(separator: ", "))
            }
            if let networks = server.status?.networkPlugins, !networks.isEmpty {
                row("Network Plugins", networks.map { "\($0.network) (\($0.state))" }.joined(separator: ", "))
            }
            row("Sessions", String(server.sessions))
            row("Features", server.features.map { $0.isEmpty ? "None" : $0.joined(separator: ", ") })
        }
    }

    private func clientSection(_ client: RexConnectionSnapshot.Client) -> some View {
        Section {
            row("Client ID", client.clientID)
            row("Resumed", client.resumed.map { $0 ? "Yes" : "No" })
            if client.isActive { ageRow("Connected", since: client.connectedAt) }
            row("Attached Sessions", String(client.attachedSessions))
            row("Route", client.isRemote.map { $0 ? "Remote" : "Same machine" })
        } header: {
            Text("Client")
        } footer: {
            Text("Connected measures the current control connection. It restarts when the connection is made again.")
        }
    }

    private func tabSection(_ snapshot: RexConnectionSnapshot) -> some View {
        Section("This Tab") {
            row("Session", snapshot.session.map { session in
                session.label.map { "\($0) (\(session.id))" } ?? session.id
            })
            row("Session Windows", snapshot.session.map { String($0.windows) })
            row("Window ID", snapshot.window?.id ?? request.windowID)
            row("Window", snapshot.window?.label)
            row("Panes", snapshot.window.map(paneCounts))
            row("Zoomed", snapshot.window.map { $0.isZoomed ? "Yes" : "No" })
            if request.blockID != nil {
                row("Block ID", request.blockID)
                row("Label", snapshot.pane?.label)
                row("Flavor", snapshot.pane?.flavor)
                row("Block Host", snapshot.pane?.host)
                row("Layer ID", snapshot.pane?.layerID)
                row("Layer", snapshot.pane.map { $0.isFloating ? "Floating" : "Tiled" })
                row("Working Directory", snapshot.pane?.workingDirectory)
                row("Grid", snapshot.pane.flatMap(gridDescription))
                row("Sized By", snapshot.pane.map { $0.owner ?? "None" })
                row("Stream", snapshot.pane.map { $0.isStreamLive ? "Live" : "Waiting" })
                row("Focused", snapshot.pane.map { $0.isFocused ? "Yes" : "No" })
            }
            if snapshot.window == nil {
                Text("This tab is no longer in the session.")
                    .foregroundStyle(.secondary)
                    .themedRow()
            }
        }
    }

    private func paneCounts(_ window: RexConnectionSnapshot.Window) -> String {
        guard window.floatingPanes > 0 else { return String(window.tiledPanes) }
        return "\(window.tiledPanes) tiled · \(window.floatingPanes) floating"
    }

    private func gridDescription(_ pane: RexConnectionSnapshot.Pane) -> String? {
        guard let columns = pane.columns, let rows = pane.rows else { return nil }
        let size = "\(columns) × \(rows)"
        return pane.isPinned ? "\(size) · Another client's size" : size
    }

    private func ageRow(_ label: String, since date: Date?) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            row(label, date.map { ConnectionInfoSheet.formatDuration(from: $0, to: context.date) })
        }
        .themedRow()
    }

    private func row(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value ?? "—")
                .font(.system(.body, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .themedRow()
    }
}
