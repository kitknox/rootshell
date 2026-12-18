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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var renameText = ""
    @State private var visibleRows: Set<String> = []
    private var showsKeys: Bool { KeyboardTracker.shared.isHardwareKeyboard || controller.gatewayNavigatedByKey }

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
            .environment(\.themeLabels, theme.themeColors?.labels)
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
                .onChange(of: KeyboardTracker.shared.isHardwareKeyboard) { _, _ in
                    controller.gatewayNavigatedByKey = false
                }
                .onChange(of: controller.gatewaySelection) { _, id in
                    if showsKeys, let id, !visibleRows.contains(id) { proxy.scrollTo(id) }
                }
        }
    }

    private func gatewayLayout(theme: ResolvedSheetTheme) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 500
            let columns = controller.isActive && geometry.size.width >= 960 && dynamicTypeSize <= .xLarge
            let layout = columns
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 32))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))

            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 20 : 28) {
                    header
                    connectionDetails(accent: theme.accentColor)
                    if let error = controller.lastActionError {
                        actionError(error)
                    }
                    layout {
                        if controller.isActive {
                            sessions(theme: theme)
                        }
                        options(theme: theme, columns: columns)
                            .frame(maxWidth: columns ? 320 : .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: columns ? 1040 : 680)
                .padding(compact ? 16 : 32)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - Connection

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    identity
                    Spacer(minLength: 8)
                    disconnectButton
                }
                VStack(alignment: .leading, spacing: 12) {
                    identity
                    disconnectButton
                }
            }
            if controller.showsGatewayCard {
                Text("Disconnect or press Esc to return to the shell. Sessions keep running on the server.")
                    .font(.footnote)
                    .themedDetail()
            }
        }
    }

    private var disconnectButton: some View {
        Button("Disconnect", action: disconnect)
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
            .accessibilityLabel("Disconnect from \(controller.serverKind.name)")
    }

    private var identity: some View {
        HStack(spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: controller.endpoint.symbolName)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.tint)
                    .frame(width: 48, height: 48)
                    .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(controller.serverName)
                    .font(.title2.bold())
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                HStack(alignment: controller.isActive ? .firstTextBaseline : .center, spacing: 6) { status }
                    .font(.caption)
                    .themedDetail()
                    .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch controller.phase {
        case .connecting:
            ProgressView().controlSize(.small)
            Text("Connecting…")
        case .reconnecting:
            ProgressView().controlSize(.small)
            Text("Reconnecting to \(controller.serverKind.name)…")
        case .connected:
            let detail = [controller.kindLabel, controller.serverVersion].compactMap { $0 }.joined(separator: " · ")
            Image(systemName: "circle.fill")
                .font(.system(size: 8))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Connected · \(detail)")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").themedForeground(.orange)
            Text("Connection Failed")
        }
    }

    @ViewBuilder
    private func connectionDetails(accent: Color?) -> some View {
        switch controller.phase {
        case .reconnecting(let reason), .failed(let reason):
            VStack(alignment: .leading, spacing: 12) {
                Text(reason).textSelection(.enabled)
                if case .reconnecting = controller.phase, case .paired = controller.endpoint {
                    Text("If this keeps failing, the server may be off, or this device may have been removed there. Pair it again from New Connection.")
                        .font(.footnote)
                        .themedDetail()
                }
                primaryAction(showsKeys ? "Retry Connection (R)" : "Retry Connection",
                              systemImage: "arrow.clockwise", accent: accent) { controller.retryNow() }
            }
            .font(.callout)
        default:
            EmptyView()
        }
    }

    private func primaryAction(_ title: LocalizedStringKey, systemImage: String, accent: Color?,
                               action: @escaping () -> Void) -> some View {
        let darkInk = accent.map { ThemeContrast.prefersDarkInk(on: $0) } ?? false
        return Button(action: action) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(darkInk ? Color.black : .white)
                .padding(.vertical, 3)
        }
        .buttonStyle(.borderedProminent)
    }

    private func actionError(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").themedForeground(.orange)
            Text(message)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { controller.lastActionError = nil } label: {
                Image(systemName: "xmark.circle.fill")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .padding(.vertical, 6)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Sessions

    private func sessions(theme: ResolvedSheetTheme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    sessionHeading
                    Spacer(minLength: 0)
                    sessionActions(accent: theme.accentColor)
                }
                VStack(alignment: .leading, spacing: 8) {
                    sessionHeading
                    FlowLayout(spacing: 12) { sessionActions(accent: theme.accentColor) }
                }
            }
            .font(.subheadline.weight(.semibold))
            group(theme: theme) {
                if controller.sessions.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.stack")
                            .font(.title)
                            .themedDetail()
                        Text("No sessions").font(.headline)
                        Text("Start one to get a shell on this server. It keeps running after you disconnect.")
                            .font(.subheadline)
                            .themedDetail()
                    }
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                } else {
                    sessionList
                }
            }
            if showsKeys { keyboardHints }
        }
    }

    private var sessionHeading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Sessions").font(.headline).accessibilityAddTraits(.isHeader)
            if !controller.sessions.isEmpty {
                let open = Set(controller.attachedSessionIDs).intersection(controller.sessionList.ids)
                Text("\(open.count) of \(controller.sessions.count) open")
                    .font(.caption.monospacedDigit())
                    .themedDetail()
            }
        }
    }

    @ViewBuilder
    private func sessionActions(accent: Color?) -> some View {
        if controller.canJoinAll {
            Button { controller.joinAllSessions() } label: {
                Text("Join All").frame(minHeight: 44).contentShape(Rectangle())
            }
        }
        primaryAction("New Session", systemImage: "plus", accent: accent) {
            controller.createSession(label: nil)
        }
        MenuWithIcons {
            Button("New Session on Host…", systemImage: "desktopcomputer") { controller.choosingSessionHost = true }
            Button("Reopen Closed", systemImage: "arrow.uturn.backward") { controller.reopenClosed() }
            Button("Refresh Sessions", systemImage: "arrow.clockwise") { controller.refreshSessions() }
            if controller.canStopServer {
                Divider()
                Button("Stop Server…", systemImage: "power", role: .destructive) { controller.confirmsStop = true }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More")
    }

    private var sessionList: some View {
        let sessions = controller.sessions
        return VStack(spacing: 0) {
            ForEach(sessions, id: \.sessionId) { session in
                let selected = showsKeys && session.sessionId == controller.gatewaySelection
                RexSessionRow(controller: controller, session: session, selected: selected)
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
    }

    private func shortcut(_ key: String, _ label: LocalizedStringResource) -> some View {
        KeyHintBadge(key: key, label: String(localized: label), labelStyle: .secondary)
    }

    private var keyboardHints: some View {
        FlowLayout(spacing: 10) {
            if let id = controller.gatewaySelection {
                shortcut("↑ ↓ / K J", "Select")
                shortcut("↩", "Open")
                shortcut("E", "Rename")
                shortcut("X", "Close Session…")
                // Keep the list in place as selection moves between sessions.
                let attached = controller.attachedSessionIDs.contains(id)
                Group {
                    shortcut("T", "New Tab")
                    shortcut("D", "Detach")
                }
                .opacity(attached ? 1 : 0.4)
                .accessibilityHidden(!attached)
            }
            shortcut("N", "New Session")
            if controller.canJoinAll { shortcut("A", "Join All") }
            shortcut("R", "Refresh")
        }
        .padding(.top, 4)
    }

    // MARK: - Options

    private func options(theme: ResolvedSheetTheme, columns: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Options")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(minHeight: columns ? 44 : nil)
            group(theme: theme) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Always join all sessions", isOn: $controller.alwaysJoinAllSessions)
                            .disabled(controller.usesServerJoinPreference && controller.endpoint.joinAllKey == nil)
                        Group {
                            if controller.usesServerJoinPreference {
                                Text("Open all sessions now and on reconnect, including new sessions as they appear.")
                            } else {
                                Text("The connection settings override the server preference. Changes here apply only to this connection.")
                            }
                        }
                        .font(.footnote)
                        .themedDetail()
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Remote Control", isOn: $remoteControlEnabled)
                        Text("Only enable this if you trust all Rex and rootplex servers on this device. Their programs can open links, files and Screen Sharing profiles, manage tabs and splits, and control browser panes and routes.")
                            .font(.footnote)
                            .themedDetail()
                    }
                }
                .padding(16)
            }
        }
    }

    private func group<Content: View>(theme: ResolvedSheetTheme, @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        let colors = theme.themeColors
        return content()
            .environment(\.themeLabels, colors?.rowLabels)
            .environment(\.colorScheme, colors?.rowLabels?.scheme ?? theme.colorScheme ?? systemColorScheme)
            .tint(colors?.rowAccent)
            .background(colors?.rowBackground ?? Color.primary.opacity(0.045))
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
    }
}

/// One of the server's sessions: whether it is open here, and what can be
/// done to it.
private struct RexSessionRow: View {
    let controller: RexController
    let session: RexSessionSummary
    let selected: Bool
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
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: isOpen ? "rectangle.stack.fill" : "rectangle.stack")
                            .font(.title3)
                            .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(width: 24)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.label)
                            .font(.body.weight(.medium))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text(detail)
                            .font(.caption)
                            .themedDetail()
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if controller.isJoiningSession(sessionID) {
                        ProgressView().controlSize(.small)
                    } else if !dynamicTypeSize.isAccessibilitySize {
                        Text(primaryTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                            .layoutPriority(1)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(session.label))
            .accessibilityValue(Text(detail))
            .accessibilityHint(Text(primaryTitle))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenuWithIcons { sessionMenu }

            MenuWithIcons {
                sessionMenu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More for \(session.label)"))
            .padding(.trailing, 6)
        }
        .background {
            if selected { Rectangle().fill(.tint.opacity(0.12)) }
        }
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(.tint).frame(width: 3).padding(.vertical, 12) }
        }
    }

    @ViewBuilder
    private var sessionMenu: some View {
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
    }
}
