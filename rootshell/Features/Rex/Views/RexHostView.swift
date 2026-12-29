//
//  RexHostView.swift
//  rootshell
//
//  A Rex connection's own screen: what the server is and how it is reached,
//  its sessions with what can be done to each, and the way out. It fills a
//  status tab, or covers the shell whose connection carries the server.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// Shared by the profile editor and Quick Connect for Rex and rootplex.
struct RexSessionJoinPicker: View {
    @Binding var mode: RexSessionJoinMode
    let preferredName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Sessions", selection: $mode) {
                Text("Use server preference").tag(RexSessionJoinMode.server)
                Text("Join preferred session only").tag(RexSessionJoinMode.preferred)
                Text("Join all sessions").tag(RexSessionJoinMode.all)
            }
            .pickerStyle(.menu)
            Group {
                if preferredName.isEmpty {
                    Text("Show the last session used on this server.")
                } else {
                    Text("Show “\(preferredName)” and create it if needed.")
                }
                switch mode {
                case .server:
                    Text("Use “Always join all sessions” from the server’s Sessions screen on this device.")
                case .preferred:
                    EmptyView()
                case .all:
                    Text("Open other sessions in the background, including new ones as they appear.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

struct RexHostView: View {
    @Bindable var controller: RexController
    let pageID: UUID
    let disconnect: () -> Void

    @Setting(Settings.Multiplexer.rexRemoteControl) private var remoteControlEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var renameText = ""

    /// The servers the window this page is in shows.
    private var sessionHosts: [RexController] {
        guard let model = TabPlacement.window(showingPane: pageID)?.model else { return [controller] }
        return RexController.all.filter { $0.isActive && ($0.isHosted(by: model) || $0.statusTab(in: model) != nil) }
            .sorted {
                ($0.serverName, $0.kindLabel, $0.gatewayUUID.uuidString) <
                ($1.serverName, $1.kindLabel, $1.gatewayUUID.uuidString)
            }
    }

    var body: some View {
        content
            .confirmationDialog("New Session on Host", isPresented: here($controller.choosingSessionHost)) {
                ForEach(sessionHosts, id: \.gatewayUUID) { host in
                    Button("\(host.serverName) · \(host.kindLabel)") {
                        host.createSession(label: nil, from: TabPlacement.window(showingPane: pageID)?.windowId)
                    }
                }
            }
            .alert("Rename Session", isPresented: here(Binding(
                get: { controller.renameRequest != nil },
                set: { if !$0 { controller.renameRequest = nil } }
            ))) {
                TextField("Session name", text: $renameText)
                Button("Rename") {
                    if let sessionID = controller.renameRequest {
                        controller.renameSession(sessionID, to: renameText.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    controller.renameRequest = nil
                }
                Button("Cancel", role: .cancel) { controller.renameRequest = nil }
            } message: {
                Text("Leave it blank for the name the server chose.")
            }
            .onChange(of: controller.renameRequest, initial: true) { _, sessionID in
                renameText = sessionID.flatMap(label(of:)) ?? ""
            }
            .confirmationDialog(
                controller.closeRequest.flatMap(label(of:)).map { String(localized: "Close \($0)?") } ?? "",
                isPresented: here(Binding(
                    get: { controller.closeRequest != nil },
                    set: { if !$0 { controller.closeRequest = nil } }
                )),
                titleVisibility: .visible
            ) {
                Button("Close Session", role: .destructive) {
                    if let sessionID = controller.closeRequest { controller.closeSession(sessionID) }
                    controller.closeRequest = nil
                }
                Button("Cancel", role: .cancel) { controller.closeRequest = nil }
            } message: {
                Text("Every program in the session ends. Detaching keeps it running instead.")
            }
            .confirmationDialog(
                controller.endpoint.isLocal
                    ? String(localized: "Stop the \(controller.serverKind.name) server on this Mac?")
                    : String(localized: "Stop the \(controller.serverKind.name) server on \(controller.serverName)?"),
                isPresented: here($controller.confirmsStop),
                titleVisibility: .visible
            ) {
                Button("Stop Server", role: .destructive) { controller.stopServer() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Every session ends, for every device connected to it.")
            }
            .environment(\.gatewayPageID, pageID)
    }

    private func here(_ isPresented: Binding<Bool>) -> Binding<Bool> {
        isPresented.onPromptPage(pageID, of: controller)
    }

    private func label(of sessionID: String) -> String? {
        controller.sessions.first { $0.sessionId == sessionID }?.label
    }

    private var content: some View {
        GatewayLayout(controller: controller) { compact in
            connectionCard(compact: compact)
        } content: { accent in
            if controller.isActive {
                sessions(accent: accent)
            } else if let error = controller.lastActionError {
                GatewayActionError(message: error) { controller.lastActionError = nil }
            }
        } options: {
            options
        }
    }

    // MARK: - Connection

    private var status: GatewayConnectionCard.Status {
        switch controller.phase {
        case .connecting: .connecting
        case .reconnecting: .reconnecting
        case .connected: .connected
        case .failed: .failed
        }
    }

    private func connectionCard(compact: Bool) -> some View {
        GatewayConnectionCard(
            controller: controller, status: status, metrics: connectionMetrics(compact: compact),
            reason: connectionIssue, compact: compact,
            disconnectMessage: controller.showsGatewayCard
                ? Text("You’ll return to the shell. Sessions keep running on the server.")
                : Text("Sessions keep running on the server."),
            disconnect: disconnect
        )
    }

    private var connectionIssue: String? {
        switch controller.phase {
        case .reconnecting(let reason):
            guard case .paired = controller.endpoint else { return reason }
            let help = String(localized: "If this keeps failing, the server may be off, or this device may have been removed there. Pair it again from New Connection.")
            return reason + "\n\n" + help
        case .failed(let reason): return reason
        case .connecting, .connected: return nil
        }
    }

    private func connectionMetrics(compact: Bool) -> [ConnectionStatusCard.Spec] {
        guard controller.isActive else { return [] }
        let open = Set(controller.attachedSessionIDs).intersection(controller.sessionList.ids)
        let tabs = open.reduce(0) { $0 + (controller.windowCounts[$1] ?? 0) }
        var metrics: [ConnectionStatusCard.Spec] = []
        let total = controller.sessions.count
        if compact {
            metrics.append(.init(label: String(localized: "Open here"), value: String(localized: "\(open.count) of \(total)")))
        } else {
            if let since = controller.controlOpenedAt { metrics.append(.since(since)) }
            metrics.append(.init(label: String(localized: "Sessions"), value: String(localized: "\(open.count) of \(total) open")))
        }
        metrics.append(.init(label: String(localized: "Tabs"), value: tabs.formatted()))
        return metrics
    }

    private func newSessionButton(accent: Color?) -> some View {
        let darkInk = accent.map { ThemeContrast.prefersDarkInk(on: $0) } ?? false
        return Button {
            controller.createSession(label: nil)
        } label: {
            Label("New Session", systemImage: "plus")
                .foregroundStyle(darkInk ? Color.black : .white)
                .padding(.vertical, 3)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }

    // MARK: - Sessions

    private func sessions(accent: Color?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GatewayListHeader(title: "Sessions") { sessionActions(accent: accent) }
            if let error = controller.lastActionError {
                GatewayActionError(message: error) { controller.lastActionError = nil }
            }
            GatewayGroup {
                if controller.sessions.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.stack.badge.plus")
                            .font(.largeTitle)
                            .foregroundStyle(.tint)
                            .padding(.bottom, 4)
                        Text("No sessions").font(.headline)
                        Text("Start a session to open a shell. It keeps running when you disconnect.")
                            .font(.subheadline)
                            .themedDetail()
                    }
                    .multilineTextAlignment(.center)
                    .padding(28)
                    .frame(maxWidth: .infinity)
                } else {
                    sessionList
                }
            }
            if controller.showsGatewayKeys { keyboardHints }
        }
    }

    @ViewBuilder
    private func sessionActions(accent: Color?) -> some View {
        newSessionButton(accent: accent)
        MenuWithIcons {
            Button("New Session on Host…", systemImage: "desktopcomputer") { controller.choosingSessionHost = true }
            Button("Reopen Closed", systemImage: "arrow.uturn.backward") { controller.reopenClosed() }
            Button("Refresh Sessions", systemImage: "arrow.clockwise") { controller.refreshSessions() }
            ResetTabLayoutButton(projection: controller)
            if controller.canStopServer {
                Divider()
                Button("Stop Server…", systemImage: "power", role: .destructive) { controller.confirmsStop = true }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.fill.tertiary, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Session actions")
    }

    private var sessionList: some View {
        let sessions = controller.sessions
        let tabs = controller.projectedTabs
        let bySession = Dictionary(grouping: tabs, by: \.rexSessionId)
        return VStack(spacing: 0) {
            ForEach(sessions, id: \.sessionId) { session in
                let selected = controller.showsGatewayKeys && session.sessionId == controller.gatewaySelection
                RexSessionRow(controller: controller, session: session,
                              tabs: bySession[session.sessionId] ?? [], selected: selected)
                    .gatewayRow(session.sessionId)
                if session.sessionId != sessions.last?.sessionId {
                    Divider().padding(.leading, dynamicTypeSize.isAccessibilitySize ? 16 : 64)
                }
            }
            if controller.canJoinAll {
                Divider()
                Button { controller.joinAllSessions() } label: {
                    Label("Join All", systemImage: "rectangle.stack.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private var keyboardHints: some View {
        FlowLayout(spacing: 10) {
            if let id = controller.gatewaySelection {
                gatewayHint("↑ ↓", "Select")
                gatewayHint("↩", "Open")
                gatewayHint("E", "Rename")
                gatewayHint("X", "Close Session…")
                // Keep the list in place as selection moves between sessions.
                let attached = controller.attachedSessionIDs.contains(id)
                Group {
                    gatewayHint("T", "New Tab")
                    gatewayHint("D", "Detach")
                }
                .opacity(attached ? 1 : 0.4)
                .accessibilityHidden(!attached)
            }
            gatewayHint("N", "New Session")
            if controller.canJoinAll { gatewayHint("A", "Join All") }
            gatewayHint("R", "Refresh")
            if controller.showsGatewayCard { gatewayHint("Esc", "Disconnect") }
        }
        .padding(.top, 4)
    }

    // MARK: - Options

    private var options: some View {
        GatewayOptions {
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Always join all sessions", isOn: $controller.alwaysJoinAllSessions)
                    .disabled(controller.usesServerJoinPreference && controller.endpoint.joinAllKey == nil)
                Group {
                    if controller.usesServerJoinPreference {
                        Text("Open all sessions now and on reconnect, including new ones as they appear.")
                    } else {
                        Text("Your connection settings override the server preference. Changes apply only to this connection.")
                    }
                }
                .font(.footnote)
                .themedDetail()
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Remote Control", isOn: $remoteControlEnabled)
                Text("Only enable this if you trust every Rex and rootplex server on this device. Their programs can open links, files and Screen Sharing profiles, manage tabs and splits, and control browser panes and routes.")
                    .font(.footnote)
                    .themedDetail()
            }
        }
    }
}

/// One of the server's sessions: whether it is open here, and what can be
/// done to it.
private struct RexSessionRow: View {
    let controller: RexController
    let session: RexSessionSummary
    let tabs: [TabModel]
    let selected: Bool
    @Environment(\.narrowGateway) private var narrow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var sessionID: String { session.sessionId }
    private var isOpen: Bool { controller.attachedSessionIDs.contains(sessionID) }
    private var windowCount: Int { controller.windowCounts[sessionID] ?? 0 }

    private func open() {
        controller.gatewayNavigatedByKey = false
        controller.gatewaySelection = sessionID
        controller.attachSession(sessionID)
    }

    private var detail: String {
        if controller.isJoiningSession(sessionID) { return String(localized: "Opening…") }
        guard isOpen else {
            return String(localized: "On server", comment: "Rex session available to open on this device")
        }
        switch windowCount {
        case 0: return String(localized: "No tabs")
        case 1: return String(localized: "1 tab")
        case let count: return String(localized: "\(count) tabs")
        }
    }

    private var primaryTitle: LocalizedStringKey {
        if !isOpen { return "Open" }
        return windowCount > 0 ? "Show" : "New Tab"
    }

    var body: some View {
        GatewayRow(name: session.label, detail: isOpen ? Text("Open, \(detail)") : Text(detail),
                   isOpen: isOpen, primaryTitle: primaryTitle, open: open, selected: selected,
                   busy: controller.isJoiningSession(sessionID), hasPicker: hasTabPicker) {
            Image(systemName: isOpen ? "rectangle.stack.fill" : "rectangle.stack")
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.label)
                    .font(.body.weight(.medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                HStack(spacing: 5) {
                    if isOpen {
                        Circle().fill(.green).frame(width: 6, height: 6)
                        Text("Open")
                        Text("·")
                    }
                    Text(detail)
                }
                .font(.caption)
                .themedDetail()
            }
        } tabChoices: {
            tabChoices
        } actions: {
            sessionMenu
        }
    }

    // Keep the row itself a one-tap return to the active tab.
    private var hasTabPicker: Bool {
        !narrow && isOpen && tabs.count > 1 && dynamicTypeSize <= .xLarge
    }

    @ViewBuilder
    private var tabChoices: some View {
        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
            if let window = tab.rexWindowId {
                Button("\(index + 1). \(tab.title)") {
                    guard controller.tabs[window] === tab, tab.rexSessionId == sessionID else { return }
                    controller.gatewayNavigatedByKey = false
                    controller.gatewaySelection = sessionID
                    controller.perform { try await controller.selectSession(sessionID, windowID: window) }
                }
            }
        }
    }

    @ViewBuilder
    private var sessionMenu: some View {
        if isOpen {
            if tabs.count > 1 && !hasTabPicker {
                Menu("Show Tab", systemImage: "rectangle.stack") { tabChoices }
            }
            Button("New Tab", systemImage: "plus.rectangle.on.rectangle") {
                controller.requestNewWindow(inSession: sessionID)
            }
            Button("Detach", systemImage: "eject") { controller.detachSession(sessionID) }
        } else {
            Button("Open", systemImage: "rectangle.stack", action: open)
        }
        Button("Rename Session…", systemImage: "pencil") { controller.renameRequest = sessionID }
        RexSessionOrderMenu(controller: controller, sessionID: sessionID)
        Divider()
        Button("Close Session…", systemImage: "xmark", role: .destructive) {
            controller.closeRequest = sessionID
        }
    }
}
