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

struct RexHostView: View {
    let controller: RexController
    let disconnect: () -> Void

    @Setting(Settings.Theme.themedUI) private var themedUIEnabled
    @Setting(Settings.Multiplexer.rexRemoteControl) private var remoteControlEnabled
    @Environment(\.colorScheme) private var systemColorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 40
    @State private var renameText = ""
    @State private var confirmsStop = false

    var body: some View {
        // The tab's theme, as the other gateway screens take it.
        let theme = themedUIEnabled
            ? HerdrTheme.resolve(tabID: controller.gatewayTabID, windowID: controller.hostWindowId)
            : .none
        content(theme: theme)
            .transaction { $0.animation = nil }
            .background((theme.translucentBackground ?? theme.themeColors?.background ?? Color(uiColor: .systemBackground))
                .opacity(TransparencyManager.shared.terminalSurfaceOpacity))
            .environment(\.sheetThemeColors, theme.themeColors)
            .tint(theme.accentColor)
            .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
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
                "Stop the Rex server on \(controller.serverName)?",
                isPresented: $confirmsStop,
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
        GeometryReader { geometry in
            let isCompact = geometry.size.width < 500
            ScrollView {
                VStack(spacing: isCompact ? 16 : 24) {
                    header
                    if controller.isActive { sessionList(theme: theme) }
                    if let error = controller.lastActionError {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.center)
                    }
                    actions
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
                ProgressView("Connecting to Rex…")
            case .reconnecting(let reason):
                ProgressView("Reconnecting to Rex…")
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
                    let sessionID = session.sessionId
                    RexSessionRow(
                        label: session.label,
                        isOpen: controller.attachedSessionIDs.contains(sessionID),
                        windowCount: controller.windowCounts[sessionID],
                        open: { open(sessionID) },
                        newTab: { controller.requestNewWindow(inSession: sessionID) },
                        rename: { controller.renameRequest = sessionID },
                        detach: { controller.detachSession(sessionID) },
                        close: { controller.closeRequest = sessionID }
                    )
                    if sessionID != sessions.last?.sessionId {
                        Divider().padding(.leading, 52)
                    }
                }
            }
            .background(theme.themeColors?.rowBackground ?? Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
    }

    /// Opens a session that is not showing, shows one that is, and gives an
    /// open one with no tabs its first.
    private func open(_ sessionID: String) {
        guard controller.attachedSessionIDs.contains(sessionID) else {
            controller.attachSession(sessionID)
            return
        }
        if controller.windowCounts[sessionID] ?? 0 == 0 {
            controller.requestNewWindow(inSession: sessionID)
        } else {
            controller.selectFirstTab(of: sessionID)
        }
    }

    // MARK: - Actions

    /// Whether programs on the server may act on this app.
    private var remoteControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Remote Control", isOn: $remoteControlEnabled)
            Text("Programs on a Rex server can open links and files, manage tabs and splits, control browser panes and their routes, and open saved Screen Sharing profiles. Only enable this for servers you trust.")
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
            Menu {
                Button("Reopen Closed", systemImage: "arrow.uturn.backward") { controller.reopenClosed() }
                Button("Refresh Sessions", systemImage: "arrow.clockwise") { controller.refreshSessions() }
                if controller.canStopServer {
                    Divider()
                    Button("Stop Server…", systemImage: "power", role: .destructive) { confirmsStop = true }
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .buttonStyle(.bordered)
        } else if controller.phase != .connecting {
            Button("Retry Connection") { controller.retryNow() }
                .buttonStyle(.bordered)
        }
        Button("Disconnect from Rex", action: disconnect)
            .buttonStyle(.bordered)
    }
}

/// One of the server's sessions: whether it is open here, and what can be
/// done to it.
private struct RexSessionRow: View {
    let label: String
    let isOpen: Bool
    /// Known only for a session open here.
    let windowCount: Int?
    let open: () -> Void
    let newTab: () -> Void
    let rename: () -> Void
    let detach: () -> Void
    let close: () -> Void

    private var hasTabs: Bool { (windowCount ?? 0) > 0 }

    private var detail: String {
        guard isOpen else {
            return String(localized: "Not open here", comment: "Rex session row: not attached in this app")
        }
        switch windowCount ?? 0 {
        case 0: return String(localized: "Open here, no tabs", comment: "Rex session row")
        case 1: return String(localized: "Open here, 1 tab", comment: "Rex session row")
        case let count: return String(localized: "Open here, \(count) tabs", comment: "Rex session row")
        }
    }

    private var primaryTitle: LocalizedStringKey {
        if !isOpen { return "Open" }
        return hasTabs ? "Show" : "New Tab"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isOpen ? "rectangle.stack.fill" : "rectangle.stack")
                .font(.title3)
                .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(primaryTitle, action: open)
                .buttonStyle(.bordered)
            Menu {
                if isOpen {
                    Button("New Tab", systemImage: "plus.rectangle.on.rectangle", action: newTab)
                    Button("Rename Session…", systemImage: "pencil", action: rename)
                    Button("Detach", systemImage: "eject", action: detach)
                } else {
                    Button("Open", systemImage: "rectangle.stack", action: open)
                }
                Divider()
                Button("Close Session…", systemImage: "xmark", role: .destructive, action: close)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More for \(label)"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
