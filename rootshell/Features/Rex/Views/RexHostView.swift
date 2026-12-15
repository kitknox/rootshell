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
    let disconnect: () -> Void

    @Setting(Settings.Theme.themedUI) private var themedUIEnabled
    @Setting(Settings.Multiplexer.rexRemoteControl) private var remoteControlEnabled
    @Environment(\.colorScheme) private var systemColorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 40
    @State private var renameText = ""
    @State private var visibleRows: Set<String> = []
    private var showsKeys: Bool { KeyboardTracker.shared.isHardwareKeyboard }

    private var sessionHosts: [RexController] {
        RexController.all.filter { $0.isActive && $0.hostWindowId == controller.hostWindowId }
            .sorted {
                ($0.serverName, $0.kindLabel, $0.gatewayUUID.uuidString) <
                ($1.serverName, $1.kindLabel, $1.gatewayUUID.uuidString)
            }
    }

    var body: some View {
        // The tab's theme, as the other gateway screens take it.
        let theme = themedUIEnabled
            ? HerdrTheme.resolve(tabID: controller.gatewayTabID, windowID: controller.hostWindowId)
            : .none
        content(theme: theme)
            .transaction { $0.animation = nil }
            .onChange(of: controller.isPresentingGatewayDialog) { _, presented in
                if presented {
                    if let pane = controller.tabsModel?.selectedTab?.focusedPane,
                       pane.uuid == controller.gatewayUUID, pane.isFirstResponder {
                        pane.resignFirstResponder()
                    }
                } else {
                    controller.restoreGatewayFocus()
                }
            }
            .background((theme.translucentBackground ?? theme.themeColors?.background ?? Color(uiColor: .systemBackground))
                .opacity(TransparencyManager.shared.terminalSurfaceOpacity))
            .environment(\.sheetThemeColors, theme.themeColors)
            .tint(theme.accentColor)
            .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
            .confirmationDialog("New Session on Host", isPresented: $controller.choosingSessionHost) {
                ForEach(sessionHosts, id: \.gatewayUUID) { host in
                    Button("\(host.serverName) · \(host.kindLabel)") { host.createSession(label: nil) }
                }
            }
            .alert("Rename Session", isPresented: Binding(
                get: { controller.renameRequest != nil },
                set: { if !$0 { controller.renameRequest = nil } }
            )) {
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
            .onChange(of: controller.renameRequest) { _, sessionID in
                renameText = sessionID.flatMap(label(of:)) ?? ""
            }
            .confirmationDialog(
                controller.closeRequest.flatMap(label(of:)).map { String(localized: "Close \($0)?") } ?? "",
                isPresented: Binding(
                    get: { controller.closeRequest != nil },
                    set: { if !$0 { controller.closeRequest = nil } }
                ),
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
                isPresented: $controller.confirmsStop,
                titleVisibility: .visible
            ) {
                Button("Stop Server", role: .destructive) { controller.stopServer() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Every session ends, for every device connected to it.")
            }
            #if targetEnvironment(macCatalyst)
            .catalystCursorRegion()
            #endif
    }

    private func label(of sessionID: String) -> String? {
        controller.sessions.first { $0.sessionId == sessionID }?.label
    }

    private func content(theme: ResolvedSheetTheme) -> some View {
        ScrollViewReader { proxy in
            gatewayLayout(theme: theme)
                .onChange(of: controller.gatewaySelection) { _, id in
                    if showsKeys, let id, !visibleRows.contains(id) { proxy.scrollTo(id) }
                }
        }
    }

    private func gatewayLayout(theme: ResolvedSheetTheme) -> some View {
        GeometryReader { geometry in
            let isCompact = geometry.size.width < 500
            ScrollView {
                VStack(spacing: isCompact ? 16 : 24) {
                    header
                    if showsKeys { keyboardHints }
                    if controller.isActive { sessionList(theme: theme) }
                    if let error = controller.lastActionError {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.center)
                    }
                    actions
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Always join all sessions", isOn: $controller.alwaysJoinAllSessions)
                            .disabled(controller.usesServerJoinPreference && controller.endpoint.joinAllKey == nil)
                        Group {
                            if controller.usesServerJoinPreference {
                                Text("Open all sessions on this server now and whenever you connect. New sessions open as they appear.")
                            } else {
                                Text("The connection settings override the server preference. Changes here apply only to this connection.")
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 420)
                    remoteControl
                    if controller.showsGatewayCard {
                        Text("The shell this connection came in on is underneath. Disconnecting, or Esc, goes back to it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 680)
                .padding(isCompact ? 16 : 32)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: controller.endpoint.symbolName)
                .font(.system(size: iconSize))
                .foregroundStyle(.secondary)
            Text(controller.serverName)
                .font(.title.weight(.semibold))
                .textSelection(.enabled)
            switch controller.phase {
            case .connecting:
                ProgressView("Connecting…")
            case .reconnecting(let reason):
                ProgressView("Reconnecting to \(controller.serverKind.name)…")
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if case .paired = controller.endpoint {
                    // A server gives a removed device no answer at all.
                    Text("If this keeps failing, the server may be off, or this device may have been removed there. Pair it again from New Connection.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .connected:
                Text([controller.kindLabel, controller.serverVersion].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .multilineTextAlignment(.center)
    }

    // MARK: - Sessions

    @ViewBuilder
    private func sessionList(theme: ResolvedSheetTheme) -> some View {
        let sessions = controller.sessions
        if sessions.isEmpty {
            VStack(spacing: 6) {
                Text("No sessions")
                    .font(.title3)
                Text("Start one to get a shell on this server. It keeps running after you disconnect.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        } else {
            VStack(spacing: 0) {
                ForEach(sessions, id: \.sessionId) { session in
                    let selected = showsKeys && session.sessionId == controller.gatewaySelection
                    RexSessionRow(controller: controller, session: session)
                        .background(selected ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(Color.clear))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .onTapGesture { controller.gatewaySelection = session.sessionId }
                        .onScrollVisibilityChange(threshold: 0.99) { visible in
                            if visible { visibleRows.insert(session.sessionId) }
                            else { visibleRows.remove(session.sessionId) }
                        }
                        // Removal during reconnect may not send a visibility change.
                        .onDisappear { visibleRows.remove(session.sessionId) }
                        .id(session.sessionId)
                    if session.sessionId != sessions.last?.sessionId {
                        Divider().padding(.leading, 52)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .background(theme.themeColors?.rowBackground ?? Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
    }

    private var keyboardHints: some View {
        VStack(spacing: 4) {
            if controller.isActive {
                if let id = controller.gatewaySelection {
                    Text("↑ ↓ or K J  Select    ↩  Open    E  Rename    X  Close…")
                    // Reserve the same space as selection moves between open and closed sessions.
                    Text("T  New Tab    D  Detach")
                        .opacity(controller.attachedSessionIDs.contains(id) ? 1 : 0.4)
                        .accessibilityHidden(!controller.attachedSessionIDs.contains(id))
                }
                if controller.canJoinAll {
                    Text("N  New Session    A  Join All    R  Refresh")
                } else {
                    Text("N  New Session    R  Refresh")
                }
            } else if controller.phase != .connecting {
                Text("R  Retry Connection")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }

    // MARK: - Actions

    /// Whether programs on the server may act on this app.
    private var remoteControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Remote Control", isOn: $remoteControlEnabled)
            Text("Programs on this server can open links and files, manage tabs and splits, control browser panes and their routes, and open saved Screen Sharing profiles. Only enable this for servers you trust.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 420)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { actionButtons }
            VStack(spacing: 12) { actionButtons }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if controller.isActive {
            Button { controller.createSession(label: nil) } label: {
                Label("New Session", systemImage: "plus.rectangle.on.rectangle")
            }
            .buttonStyle(.borderedProminent)
            Button("Join All", systemImage: "rectangle.stack.badge.plus") { controller.joinAllSessions() }
                .buttonStyle(.bordered)
                .disabled(!controller.canJoinAll)
            MenuWithIcons {
                Button("New Session on Host…", systemImage: "desktopcomputer") { controller.choosingSessionHost = true }
                Button("Reopen Closed", systemImage: "arrow.uturn.backward") { controller.reopenClosed() }
                Button("Refresh Sessions", systemImage: "arrow.clockwise") { controller.refreshSessions() }
                if controller.canStopServer {
                    Divider()
                    Button("Stop Server…", systemImage: "power", role: .destructive) { controller.confirmsStop = true }
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .buttonStyle(.bordered)
        } else if controller.phase != .connecting {
            Button("Retry Connection") { controller.retryNow() }
                .buttonStyle(.bordered)
        }
        Button("Disconnect from \(controller.serverKind.name)", action: disconnect)
            .buttonStyle(.bordered)
    }
}

/// One of the server's sessions: whether it is open here, and what can be
/// done to it.
private struct RexSessionRow: View {
    let controller: RexController
    let session: RexSessionSummary

    private var sessionID: String { session.sessionId }
    private var isOpen: Bool { controller.attachedSessionIDs.contains(sessionID) }
    private var windowCount: Int { controller.windowCounts[sessionID] ?? 0 }

    private func open() {
        controller.gatewaySelection = sessionID
        controller.attachSession(sessionID)
    }

    private var detail: String {
        guard isOpen else {
            return String(localized: "Not open here", comment: "Rex session row: not attached in this app")
        }
        switch windowCount {
        case 0: return String(localized: "Open here, no tabs", comment: "Rex session row")
        case 1: return String(localized: "Open here, 1 tab", comment: "Rex session row")
        case let count: return String(localized: "Open here, \(count) tabs", comment: "Rex session row")
        }
    }

    private var primaryTitle: LocalizedStringKey {
        if !isOpen { return "Open" }
        return windowCount > 0 ? "Show" : "New Tab"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isOpen ? "rectangle.stack.fill" : "rectangle.stack")
                .font(.title3)
                .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.label)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(primaryTitle, action: open)
                .buttonStyle(.bordered)
            MenuWithIcons {
                if isOpen {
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
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More for \(session.label)"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
