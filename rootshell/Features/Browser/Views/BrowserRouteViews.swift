//
//  BrowserRouteViews.swift
//  rootshell
//
//  Choosing where a session's traffic goes, and seeing what it did: the
//  route picker (shared by the route popover, the connect form and the
//  profile editor), blocking controls, and the connection log.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Network
import SwiftUI

/// Route choices: the system, one network, the tailnet, an SSH or tssh
/// profile, or an open terminal.
struct BrowserRoutePicker: View {
    @Binding var route: BrowserRoute
    @Environment(\.sheetThemeColors) private var sheetColors
    /// Offer open terminals (not for saved profiles).
    var allowsLiveSessions = true
    @ObservedObject private var reachability = NetworkReachabilityMonitor.shared
    @State private var profiles = ConnectionProfileManager.shared
    #if !CHINA_BUILD
    @State private var loadingExits = false
    #endif

    var body: some View {
        Section {
            choice(.automatic, title: String(localized: "Automatic", comment: "Browser route"),
                   detail: String(localized: "The system's network, and in-app Tailscale for tailnet hosts.", comment: "Browser route detail"))
        }
        Section {
            ForEach(pathChoices, id: \.self) { path in
                choice(.network(path), title: path.displayName, detail: availability(of: path))
            }
        } header: {
            Text(String(localized: "Network", comment: "Browser route section"))
        } footer: {
            Text(String(localized: "A pinned page never falls back to another network. Pinning also goes around a system VPN unless it captures all traffic.",
                        comment: "Browser route footer"))
        }
        #if !CHINA_BUILD
        Section(String(localized: "Tailscale", comment: "Browser route section")) {
            choice(.tailnet, title: String(localized: "Tailnet Only", comment: "Browser route"),
                   detail: String(localized: "Only hosts on your tailnet, or everything through your exit node.", comment: "Browser route detail"))
        }
        exitNodes
        #endif
        let ssh = profiles.profiles.filter { !$0.isDeleted && ($0.connectionProtocol == .ssh || $0.connectionProtocol == .mosh) }
        if !ssh.isEmpty {
            Section(String(localized: "Through SSH", comment: "Browser route section")) {
                ForEach(ssh) { profile in
                    choice(.sshProfile(profile.id, firstHop: firstHop(for: profile.id)), title: profile.name, detail: profile.displayString)
                }
                if case .sshProfile(let id, let hop) = route {
                    Picker(String(localized: "SSH Connection Network", comment: "Browser route first hop"), selection: Binding(
                        get: { hop },
                        set: { route = .sshProfile(id, firstHop: $0) })) {
                        ForEach([BrowserNetworkPath.automatic] + pathChoices, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .themedRow()
                }
            }
        }
        let tssh = profiles.profiles.filter { !$0.isDeleted && $0.connectionProtocol == .trzsz }
        if !tssh.isEmpty {
            Section(String(localized: "Through tssh", comment: "Browser route section")) {
                ForEach(tssh) { profile in
                    choice(.tsshProfile(profile.id), title: profile.name, detail: profile.displayString)
                }
            }
        }
        if allowsLiveSessions {
            let terminals = Self.liveTerminals()
            if !terminals.isEmpty {
                Section(String(localized: "Through an Open Terminal", comment: "Browser route section")) {
                    ForEach(terminals, id: \.uuid) { terminal in
                        choice(.liveSession(terminal.uuid), title: terminal.connectionConfig.hostDisplayName,
                               detail: String(localized: "Rides this terminal's connection", comment: "Browser route detail"))
                    }
                }
            }
        }
    }

    #if !CHINA_BUILD
    @ViewBuilder private var exitNodes: some View {
        let engine = TailnetInAppEngine.shared
        let enabled = engine.routingEnabled
        Section {
            if enabled && engine.isRunning {
                let peers = (engine.status?.peers ?? []).filter { $0.exitNodeOption == true && $0.nodeID?.isEmpty == false }
                if case .exitNode(let id) = route, !peers.contains(where: { $0.nodeID == id }) {
                    choice(route, title: id, detail: String(localized: "Unavailable", comment: "Browser exit node missing"))
                        .disabled(true)
                }
                ForEach(peers, id: \.nodeID) { peer in
                    if let id = peer.nodeID {
                        choice(.exitNode(id), title: peer.displayName,
                               detail: peer.online ? (peer.ips?.first ?? id) : String(localized: "Offline", comment: "Browser exit node offline"))
                            .disabled(!peer.online)
                    }
                }
                if peers.isEmpty {
                    Text(String(localized: "No exit nodes on this tailnet.", comment: "Browser exit nodes empty"))
                        .foregroundStyle(.secondary).themedRow()
                }
            } else if enabled {
                Button {
                    loadingExits = true
                    Task {
                        defer { loadingExits = false }
                        if await engine.ensureRunning() { await engine.refreshStatus() }
                    }
                } label: {
                    HStack {
                        Text(String(localized: "Connect to Load Exit Nodes", comment: "Browser connect Tailscale button"))
                        if loadingExits { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(loadingExits)
                .themedRow()
                if let error = engine.lastError ?? engine.status?.error {
                    Text(error).font(.caption).foregroundStyle(.secondary).themedRow()
                }
            } else {
                Text(String(localized: "Turn on Tailscale in rootshell Only mode to choose an exit node.", comment: "Browser exit nodes disabled"))
                    .foregroundStyle(.secondary).themedRow()
            }
        } header: {
            Text(String(localized: "Tailscale Exit Nodes", comment: "Browser route section"))
        } footer: {
            if enabled {
                Text(String(localized: "Choosing an exit node here leaves other tabs and apps unchanged.", comment: "Browser exit node routing scope"))
            }
        }
    }
    #endif

    private var pathChoices: [BrowserNetworkPath] {
        var paths: [BrowserNetworkPath] = [.wifi, .cellular, .wired, .neverCellular]
        #if targetEnvironment(macCatalyst)
        let named = reachability.availableInterfaces.filter { $0.type != .loopback && $0.type != .other }.map(\.name)
        paths += named.map { .interface($0) }
        #endif
        if case .network(.interface(let name)) = route, !paths.contains(.interface(name)) { paths.append(.interface(name)) }
        return paths
    }

    private func availability(of path: BrowserNetworkPath) -> String {
        _ = reachability.availableInterfaces
        if let reason = path.unavailableReason() { return reason }
        switch path {
        case .neverCellular: return String(localized: "Any network but cellular", comment: "Browser route detail")
        default: return String(localized: "Available", comment: "Browser route detail")
        }
    }

    private func firstHop(for id: UUID) -> BrowserNetworkPath {
        if case .sshProfile(let current, let hop) = route, current == id { return hop }
        return .automatic
    }

    private func choice(_ value: BrowserRoute, title: String, detail: String) -> some View {
        Button {
            route = value
        } label: {
            HStack {
                Image(systemName: value.iconName).frame(width: 22).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected(value) {
                    Image(systemName: "checkmark").foregroundStyle(sheetColors?.accentColor ?? .accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .themedRow()
    }

    private func isSelected(_ value: BrowserRoute) -> Bool {
        switch (route, value) {
        case (.sshProfile(let a, _), .sshProfile(let b, _)): return a == b
        default: return route == value
        }
    }

    /// Open terminals whose connection a page can ride.
    static func liveTerminals() -> [Ghostty.TerminalView] {
        var result: [Ghostty.TerminalView] = []
        for model in TmuxWindowRegistry.allTabsModels() {
            for tab in model.tabs {
                for terminal in tab.splitTree.terminalLeaves where LiveSessionUpstream.tunnelDial(for: terminal.uuid) != nil {
                    if !result.contains(where: { $0 === terminal }) { result.append(terminal) }
                }
            }
        }
        return result
    }
}

/// The route chip's popover: the live route and what it is doing.
struct BrowserRouteSheet: View {
    let pane: BrowserPaneView
    /// Observed, so the sheet follows the tab to its new route's session.
    let model: BrowserPageModel
    var onShowLog: () -> Void
    @Environment(\.sheetThemeColors) private var themeColors

    private var session: BrowserSession {
        _ = model.route
        return pane.session
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Label(session.routeLabel, systemImage: session.route.iconName)
                        Spacer()
                        Text(statusText).font(.caption).foregroundStyle(statusColor)
                    }
                    .themedRow()
                    Button(String(localized: "Connection Log", comment: "Browser button"), action: onShowLog)
                        .themedRow()
                } footer: {
                    Text(String(localized: "This tab's connections go through this route. If it can't, the page fails instead of going another way. Other tabs keep their own route.",
                                comment: "Browser route popover footer"))
                }
                BrowserRoutePicker(route: Binding(get: { model.route }, set: { pane.changeRoute($0) }))
                if session.profileID != nil {
                    Section {
                        Button(String(localized: "Save Route to Profile", comment: "Browser button")) { session.saveToProfile() }
                            .themedRow()
                    }
                }
            }
            .themedList()
            .navigationTitle(String(localized: "Route", comment: "Browser route popover title"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var statusText: String {
        switch session.status {
        case .idle: return String(localized: "Idle", comment: "Browser route status")
        case .connecting: return String(localized: "Connecting", comment: "Browser route status")
        case .ready: return String(localized: "Connected", comment: "Browser route status")
        case .unavailable(let reason): return reason
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .unavailable: return paletteColor(1) ?? .red
        case .ready: return paletteColor(2) ?? .green
        default: return .secondary
        }
    }

    /// The theme's own ANSI red and green read well on its backgrounds.
    private func paletteColor(_ index: Int) -> Color? {
        guard let palette = themeColors?.terminal?.palette, palette.indices.contains(index) else { return nil }
        return Color(hex: palette[index])
    }
}

/// The shield's popover: what was blocked here and the controls.
struct BrowserShieldView: View {
    let pane: BrowserPaneView
    @Bindable var session: BrowserSession
    @State private var catalog = BlocklistCatalog.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(String(localized: "Block Ads and Trackers", comment: "Browser setting"), isOn: $session.blocksContent)
                        .themedRow()
                    if session.blocksContent {
                        Toggle(String(localized: "Pause for This Session", comment: "Browser setting"), isOn: $session.blockingPaused)
                            .themedRow()
                    }
                } footer: {
                    Text("^[\(session.blockedCount) connection](inflect: true) blocked in this session. ^[\(catalog.totalDomains) listed domain](inflect: true).",
                         comment: "Browser blocking summary")
                }
                if let host = pane.model.url?.host() {
                    Section(host) {
                        Button(String(localized: "Always Allow \(host)", comment: "Browser button")) {
                            catalog.addRule(host, allow: true)
                            pane.reload()
                        }
                        .themedRow()
                    }
                }
                let recent = session.events.reversed().compactMap { event -> (String, String)? in
                    if case .blocked(let rule) = event.outcome { return (event.host, rule) }
                    return nil
                }
                if !recent.isEmpty {
                    Section(String(localized: "Recently Blocked", comment: "Browser blocking section")) {
                        ForEach(Array(recent.prefix(20).enumerated()), id: \.offset) { _, entry in
                            HStack {
                                Text(entry.0).font(.callout).lineLimit(1)
                                Spacer()
                                Button(String(localized: "Allow", comment: "Browser button")) { catalog.addRule(entry.0, allow: true) }
                                    .font(.caption)
                            }
                            .themedRow()
                        }
                    }
                }
                Section {
                    NavigationLink(String(localized: "Blocklists and Rules", comment: "Browser button")) {
                        BrowserBlockingSettingsView()
                    }
                    .themedRow()
                }
            }
            .themedList()
            .navigationTitle(String(localized: "Content Blocking", comment: "Browser shield title"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Every proxied connection, newest first.
struct BrowserConnectionLogView: View {
    let session: BrowserSession
    @Environment(\.browserChromeColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var catalog = BlocklistCatalog.shared

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { event in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: symbol(for: event.outcome))
                            .foregroundStyle(color(for: event.outcome))
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(event.host):\(String(event.port))").font(.callout.monospaced()).lineLimit(1)
                            Text("\(event.route) · \(describe(event.outcome))").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Text(event.date, style: .time).font(.caption2).foregroundStyle(.tertiary)
                    }
                    .contextMenu {
                        Button(String(localized: "Block \(event.host)", comment: "Browser button")) { catalog.addRule(event.host, allow: false) }
                        Button(String(localized: "Always Allow \(event.host)", comment: "Browser button")) { catalog.addRule(event.host, allow: true) }
                        Button(String(localized: "Copy Host", comment: "Browser button")) { UIPasteboard.general.string = event.host }
                    }
                    .themedRow()
                }
            }
            .themedList()
            .searchable(text: $filter)
            .overlay {
                if session.events.isEmpty {
                    ContentUnavailableView(String(localized: "No Connections Yet", comment: "Browser log empty"), systemImage: "list.bullet.rectangle")
                }
            }
            .navigationTitle(String(localized: "Connection Log", comment: "Browser log title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Clear", comment: "Button")) { session.clearLog() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Button")) { dismiss() }
                }
            }
        }
    }

    private var filtered: [BrowserConnectionEvent] {
        let events = session.events.reversed()
        guard !filter.isEmpty else { return Array(events) }
        return events.filter { $0.host.localizedCaseInsensitiveContains(filter) }
    }

    private func symbol(for outcome: BrowserConnectionEvent.Outcome) -> String {
        switch outcome {
        case .opened: return "arrow.up.right.circle"
        case .blocked: return "shield.lefthalf.filled"
        case .refused: return "hand.raised"
        case .failed: return "exclamationmark.triangle"
        case .closed: return "checkmark.circle"
        }
    }

    private func color(for outcome: BrowserConnectionEvent.Outcome) -> Color {
        switch outcome {
        case .opened, .closed: return .secondary
        case .blocked: return colors.accent
        case .refused, .failed: return colors.failure
        }
    }

    private func describe(_ outcome: BrowserConnectionEvent.Outcome) -> String {
        switch outcome {
        case .opened: return String(localized: "opened", comment: "Browser log outcome")
        case .blocked(let rule): return String(localized: "blocked by \(rule)", comment: "Browser log outcome")
        case .refused(let message): return message
        case .failed(let message): return message
        case .closed(let bytesIn, let bytesOut, let duration):
            let formatter = ByteCountFormatter()
            return "↓ \(formatter.string(fromByteCount: Int64(bytesIn))) ↑ \(formatter.string(fromByteCount: Int64(bytesOut))) · \(String(format: "%.1f", duration))s"
        }
    }
}

/// Bookmarks and history.
struct BrowserLibraryView: View {
    let pane: BrowserPaneView
    @Environment(\.dismiss) private var dismiss
    @State private var history = BrowserHistory.shared
    @State private var showsHistory = false

    var body: some View {
        NavigationStack {
            List {
                Section(String(localized: "Bookmarks", comment: "Browser library section")) {
                    if history.bookmarks.isEmpty {
                        Text(String(localized: "No bookmarks yet.", comment: "Browser library empty")).foregroundStyle(.secondary)
                            .themedRow()
                    }
                    ForEach(history.bookmarks) { bookmark in
                        Button { open(bookmark.url) } label: {
                            VStack(alignment: .leading) {
                                Text(bookmark.title).lineLimit(1)
                                Text(bookmark.url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .swipeActions { Button(role: .destructive) { history.removeBookmark(bookmark) } label: { Label("Delete", systemImage: "trash") } }
                        .themedRow()
                    }
                }
                Section(String(localized: "History", comment: "Browser library section")) {
                    ForEach(history.entries.sorted { $0.visitedAt > $1.visitedAt }.prefix(200)) { entry in
                        Button { open(entry.url) } label: {
                            VStack(alignment: .leading) {
                                Text(entry.title.isEmpty ? entry.url.absoluteString : entry.title).lineLimit(1)
                                Text(entry.url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .themedRow()
                    }
                    if !history.entries.isEmpty {
                        Button(String(localized: "Clear History", comment: "Browser button"), role: .destructive) { history.clearHistory() }
                            .themedRow()
                    }
                }
            }
            .themedList()
            .navigationTitle(String(localized: "Bookmarks & History", comment: "Browser library title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Button")) { dismiss() }
                }
            }
        }
    }

    private func open(_ url: URL) {
        dismiss()
        pane.load(url)
    }
}

struct BrowserDownloadsView: View {
    let model: BrowserPageModel
    @Environment(\.browserChromeColors) private var colors
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(model.downloads) { item in
                HStack {
                    Image(systemName: "doc")
                    VStack(alignment: .leading) {
                        Text(item.filename).lineLimit(1)
                        switch item.state {
                        case .running: ProgressView().controlSize(.mini)
                        case .finished: Text(String(localized: "Saved to Downloads in Files", comment: "Browser download status")).font(.caption).foregroundStyle(.secondary)
                        case .failed(let message): Text(message).font(.caption).foregroundStyle(colors.failure)
                        }
                    }
                    Spacer()
                    if item.state == .finished, let url = item.fileURL {
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                    }
                }
                .themedRow()
            }
            .themedList()
            .navigationTitle(String(localized: "Downloads", comment: "Browser downloads title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Button")) { dismiss() }
                }
            }
        }
    }
}
