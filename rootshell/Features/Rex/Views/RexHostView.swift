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
            let width = geometry.size.width
            let short = geometry.size.height < 540 && dynamicTypeSize <= .large
            let columns = controller.isActive && width >= 760 && dynamicTypeSize <= .xLarge
            let inset: CGFloat = width < 500 ? 16 : 24
            let minimumHeight = KeyboardTracker.shared.isSoftwareKeyboardVisible ? 0 : geometry.size.height
            ScrollView {
                if columns {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(spacing: 24) {
                            connectionCard(theme: theme, compact: short)
                            options(theme: theme)
                        }
                        .frame(width: min(360, width * 0.41))
                        sessions(theme: theme)
                    }
                    .frame(maxWidth: 1040)
                    .padding(.horizontal, inset)
                    .padding(.vertical, short ? 12 : 32)
                    .frame(maxWidth: .infinity, minHeight: minimumHeight)
                } else {
                    VStack(alignment: .leading, spacing: short ? 14 : 22) {
                        connectionCard(theme: theme, compact: short && width >= 340)
                        if controller.isActive {
                            sessions(theme: theme)
                        } else if let error = controller.lastActionError {
                            actionError(error)
                        }
                        options(theme: theme)
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, inset)
                    .padding(.vertical, short ? 12 : inset)
                    .frame(maxWidth: .infinity, minHeight: minimumHeight)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - Connection

    private var status: (text: String, color: Color, busy: Bool) {
        switch controller.phase {
        case .connecting: (String(localized: "Connecting"), .orange, true)
        case .reconnecting: (String(localized: "Reconnecting"), .orange, true)
        case .connected: (String(localized: "Connected"), .green, false)
        case .failed: (String(localized: "Connection Failed"), .red, false)
        }
    }

    private func connectionCard(theme: ResolvedSheetTheme, compact: Bool) -> some View {
        let state = status
        let detail = [controller.kindLabel, controller.serverVersion].compactMap { $0 }.joined(separator: " · ")
        let reason = connectionIssue
        return group(theme: theme) {
            ConnectionStatusCard(
                mark: .symbol(controller.endpoint.symbolName),
                title: controller.serverName,
                subtitle: detail,
                statusText: state.text,
                statusColor: state.color,
                isBusy: state.busy,
                isDisconnecting: false,
                connectedSince: controller.isActive ? controller.controlOpenedAt : nil,
                specs: connectionMetrics(compact: compact),
                copyName: controller.serverName,
                onDisconnect: { controller.confirmsDisconnect = true },
                message: reason,
                quickAction: reason == nil ? nil : .init(
                    title: showsKeys ? String(localized: "Retry Connection (R)") : String(localized: "Retry Connection"),
                    symbol: "arrow.clockwise",
                    perform: { controller.retryNow() }
                ),
                compact: compact
            )
            .confirmationDialog(
                "Disconnect from \(controller.serverName)?",
                isPresented: $controller.confirmsDisconnect,
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive, action: disconnect)
                Button("Cancel", role: .cancel) {}
            } message: {
                if controller.showsGatewayCard {
                    Text("You’ll return to the shell. Sessions keep running on the server.")
                } else {
                    Text("Sessions keep running on the server.")
                }
            }
        }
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
                HStack(spacing: 8) {
                    sessionHeading
                    Spacer(minLength: 0)
                    sessionActions(accent: theme.accentColor)
                }
                VStack(alignment: .leading, spacing: 8) {
                    sessionHeading
                    FlowLayout(spacing: 8) { sessionActions(accent: theme.accentColor) }
                }
            }
            .font(.subheadline.weight(.semibold))
            if let error = controller.lastActionError {
                actionError(error)
            }
            group(theme: theme) {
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
            if showsKeys { keyboardHints }
        }
    }

    private var sessionHeading: some View {
        Text("Sessions")
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func sessionActions(accent: Color?) -> some View {
        newSessionButton(accent: accent)
        MenuWithIcons {
            Button("New Session on Host…", systemImage: "desktopcomputer") { controller.choosingSessionHost = true }
            Button("Reopen Closed", systemImage: "arrow.uturn.backward") { controller.reopenClosed() }
            Button("Refresh Sessions", systemImage: "arrow.clockwise") { controller.refreshSessions() }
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
        // Follow the local tab bar's order, excluding other connections to the same host.
        let tabs = controller.tabsModel?.tabs.filter {
            $0.isRexWindow && $0.rexGatewayUUID == controller.gatewayUUID
        } ?? []
        let bySession = Dictionary(grouping: tabs, by: \.rexSessionId)
        return VStack(spacing: 0) {
            ForEach(sessions, id: \.sessionId) { session in
                let selected = showsKeys && session.sessionId == controller.gatewaySelection
                RexSessionRow(controller: controller, session: session,
                              tabs: bySession[session.sessionId] ?? [], selected: selected)
                    .onScrollVisibilityChange(threshold: 0.99) { visible in
                        if visible { visibleRows.insert(session.sessionId) }
                        else { visibleRows.remove(session.sessionId) }
                    }
                    // Removal during reconnect may not send a visibility change.
                    .onDisappear { visibleRows.remove(session.sessionId) }
                    .id(session.sessionId)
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

    private func shortcut(_ key: String, _ label: LocalizedStringResource) -> some View {
        KeyHintBadge(key: key, label: String(localized: label), labelStyle: .secondary)
    }

    private var keyboardHints: some View {
        FlowLayout(spacing: 10) {
            if let id = controller.gatewaySelection {
                shortcut("↑ ↓", "Select")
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
            if controller.showsGatewayCard { shortcut("Esc", "Disconnect") }
        }
        .padding(.top, 4)
    }

    // MARK: - Options

    private func options(theme: ResolvedSheetTheme) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Options")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            group(theme: theme) {
                VStack(alignment: .leading, spacing: 14) {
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
                .font(.body.weight(.medium))
                .padding(16)
            }
        }
    }

    private func group<Content: View>(theme: ResolvedSheetTheme, @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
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
    let tabs: [TabModel]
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
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: isOpen ? "rectangle.stack.fill" : "rectangle.stack")
                            .font(.body.weight(.medium))
                            .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(width: 36, height: 36)
                            .background {
                                let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
                                if isOpen {
                                    tile.fill(.tint.opacity(0.15))
                                } else {
                                    tile.fill(.primary.opacity(0.055))
                                }
                            }
                            .accessibilityHidden(true)
                    }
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
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if controller.isJoiningSession(sessionID) {
                        ProgressView().controlSize(.small)
                    } else if !hasTabPicker && !dynamicTypeSize.isAccessibilitySize {
                        actionLabel.layoutPriority(1)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(session.label))
            .accessibilityValue(isOpen ? Text("Open, \(detail)") : Text(detail))
            .accessibilityHint(Text(primaryTitle))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenuWithIcons { sessionMenu }

            if hasTabPicker {
                MenuWithIcons {
                    tabChoices
                } label: {
                    actionLabel
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Show a tab in \(session.label)")
                .padding(.trailing, 6)
            }

            MenuWithIcons {
                sessionMenu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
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

    // Keep the row itself a one-tap return to the active tab.
    private var hasTabPicker: Bool {
        isOpen && tabs.count > 1 && dynamicTypeSize <= .xLarge
    }

    private var actionLabel: some View {
        HStack(spacing: 4) {
            Text(primaryTitle)
            if hasTabPicker {
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.tint)
        .padding(.horizontal, 12)
        .frame(minHeight: 32)
        .background(.tint.opacity(0.12), in: Capsule())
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
