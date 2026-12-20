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
                    .browserRow()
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
                        .foregroundStyle(.secondary).browserRow()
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
                .browserRow()
                if let error = engine.lastError ?? engine.status?.error {
                    Text(error).font(.caption).foregroundStyle(.secondary).browserRow()
                }
            } else {
                Text(String(localized: "Turn on Tailscale in rootshell Only mode to choose an exit node.", comment: "Browser exit nodes disabled"))
                    .foregroundStyle(.secondary).browserRow()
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
            HStack(spacing: 12) {
                Image(systemName: value.iconName)
                    .font(.system(size: 17))
                    .foregroundStyle(.tint)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected(value) {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .browserRow()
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
                    // The picker below names the route; this row says how it's doing.
                    LabeledContent {
                        HStack(spacing: 6) {
                            Circle().fill(statusColor).frame(width: 7, height: 7)
                            Text(statusText).foregroundStyle(statusColor)
                        }
                        .font(.subheadline)
                    } label: {
                        Label(String(localized: "Status", comment: "Browser route popover: connection status row"),
                              systemImage: "dot.radiowaves.left.and.right")
                    }
                    .browserRow()
                    Button(action: onShowLog) {
                        Label(String(localized: "Connection Log", comment: "Browser button"), systemImage: "list.bullet.rectangle")
                    }
                    .browserRow()
                } footer: {
                    Text(String(localized: "This tab's connections go through this route. If it can't, the page fails instead of going another way. Other tabs keep their own route.",
                                comment: "Browser route popover footer"))
                }
                BrowserRoutePicker(route: Binding(get: { model.route }, set: { pane.changeRoute($0) }))
                if session.profileID != nil {
                    Section {
                        Button { session.saveToProfile() } label: {
                            Label(String(localized: "Save Route to Profile", comment: "Browser button"), systemImage: "square.and.arrow.down")
                        }
                        .browserRow()
                    }
                }
            }
            .browserGlassSheet()
            .labelStyle(BrowserRowLabelStyle())
            .navigationTitle(String(localized: "Route", comment: "Browser route popover title"))
            .navigationBarTitleDisplayMode(.inline)
            .browserPopoverDoneButton()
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
    @Setting(Settings.Browser.allowRules) private var allowRules

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $session.blocksContent) {
                        Label(String(localized: "Block Ads and Trackers", comment: "Browser setting"), systemImage: "shield.lefthalf.filled")
                    }
                    .browserRow()
                    if session.blocksContent {
                        Toggle(isOn: $session.blockingPaused) {
                            Label(String(localized: "Pause for This Session", comment: "Browser setting"), systemImage: "pause.circle")
                        }
                        .browserRow()
                    }
                } footer: {
                    Text("^[\(session.blockedCount) connection](inflect: true) blocked in this session. ^[\(catalog.totalDomains) listed domain](inflect: true).",
                         comment: "Browser blocking summary")
                }
                if let host = pane.model.url?.host() {
                    Section(host) {
                        if allowRules.contains(host) {
                            Label(String(localized: "Always Allowed", comment: "Browser blocking: this site is on the allow list"), systemImage: "checkmark.shield")
                                .browserRow()
                        } else {
                            Button {
                                catalog.addRule(host, allow: true)
                                pane.reload()
                            } label: {
                                Label(String(localized: "Always Allow \(host)", comment: "Browser button"), systemImage: "checkmark.shield")
                            }
                            .browserRow()
                        }
                    }
                }
                let recent = recentlyBlocked
                if !recent.isEmpty {
                    Section(String(localized: "Recently Blocked", comment: "Browser blocking section")) {
                        ForEach(recent, id: \.self) { host in
                            HStack {
                                Text(host).font(.callout).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if allowRules.contains(host) {
                                    Text(String(localized: "Allowed", comment: "Browser blocking: host was added to the allow list"))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    // A styled button keeps its own tap target; a plain one would make the whole row allow.
                                    Button(String(localized: "Allow", comment: "Browser button")) { catalog.addRule(host, allow: true) }
                                        .buttonStyle(.bordered)
                                        .buttonBorderShape(.capsule)
                                        .controlSize(.small)
                                }
                            }
                            .browserRow()
                        }
                    }
                }
                Section {
                    NavigationLink {
                        BrowserBlockingSettingsView()
                    } label: {
                        Label(String(localized: "Blocklists and Rules", comment: "Browser button"), systemImage: "list.bullet.indent")
                    }
                    .browserRow()
                }
            }
            .browserGlassSheet()
            .labelStyle(BrowserRowLabelStyle())
            .navigationTitle(String(localized: "Content Blocking", comment: "Browser shield title"))
            .navigationBarTitleDisplayMode(.inline)
            .browserPopoverDoneButton()
        }
    }

    /// Newest first, one row per host.
    private var recentlyBlocked: [String] {
        var seen = Set<String>()
        var hosts: [String] = []
        for event in session.events.reversed() {
            guard case .blocked = event.outcome, seen.insert(event.host).inserted else { continue }
            hosts.append(event.host)
            if hosts.count == 20 { break }
        }
        return hosts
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
                    .contextMenuWithIcons {
                        Button(String(localized: "Block \(event.host)", comment: "Browser button"), systemImage: "hand.raised") { catalog.addRule(event.host, allow: false) }
                        Button(String(localized: "Always Allow \(event.host)", comment: "Browser button"), systemImage: "checkmark.shield") { catalog.addRule(event.host, allow: true) }
                        Button(String(localized: "Copy Host", comment: "Browser button"), systemImage: "doc.on.doc") { UIPasteboard.general.string = event.host }
                    }
                    .themedRow()
                }
            }
            .themedList()
            .searchable(text: $filter)
            .overlay {
                if session.events.isEmpty {
                    ContentUnavailableView(String(localized: "No Connections Yet", comment: "Browser log empty"), systemImage: "list.bullet.rectangle",
                                           description: Text(String(localized: "Each connection this tab's route opens, blocks or refuses shows here.", comment: "Browser log empty detail")))
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: filter)
                }
            }
            .navigationTitle(String(localized: "Connection Log", comment: "Browser log title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Clear", comment: "Button"), role: .destructive) { session.clearLog() }
                        .disabled(session.events.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm(title: String(localized: "Done", comment: "Button")) { dismiss() }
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
    @State private var filter = ""
    @State private var showsClearConfirm = false

    private typealias Day = (start: Date, entries: [BrowserHistory.Entry])

    var body: some View {
        let bookmarks = matchingBookmarks
        let days = historyDays
        NavigationStack {
            List {
                if filter.isEmpty || !bookmarks.isEmpty {
                    Section(String(localized: "Bookmarks", comment: "Browser library section")) {
                        if history.bookmarks.isEmpty {
                            Text(String(localized: "No bookmarks yet.", comment: "Browser library empty")).foregroundStyle(.secondary)
                                .themedRow()
                        }
                        ForEach(bookmarks) { bookmark in
                            row(title: bookmark.title, url: bookmark.url)
                                .swipeActions {
                                    Button(role: .destructive) { history.removeBookmark(bookmark) } label: { Label("Delete", systemImage: "trash") }
                                }
                                .themedRow()
                        }
                    }
                }
                ForEach(days, id: \.start) { day in
                    Section(dayTitle(day.start)) {
                        ForEach(day.entries) { entry in
                            row(title: entry.title.isEmpty ? entry.url.absoluteString : entry.title, url: entry.url)
                                .swipeActions {
                                    Button(role: .destructive) { history.removeEntry(entry) } label: { Label("Delete", systemImage: "trash") }
                                }
                                .themedRow()
                        }
                    }
                }
                if filter.isEmpty, !history.entries.isEmpty {
                    Section {
                        Button(role: .destructive) { showsClearConfirm = true } label: {
                            Label(String(localized: "Clear History…", comment: "Browser button"), systemImage: "trash")
                        }
                        .labelStyle(BrowserRowLabelStyle(role: .destructive))
                        .themedRow()
                    }
                }
            }
            .themedList()
            .searchable(text: $filter, prompt: String(localized: "Search Bookmarks and History", comment: "Browser library search prompt"))
            .overlay {
                if !filter.isEmpty, bookmarks.isEmpty, days.isEmpty {
                    ContentUnavailableView.search(text: filter)
                }
            }
            .confirmationDialog(String(localized: "Clear browser history?", comment: "Browser confirm"), isPresented: $showsClearConfirm, titleVisibility: .visible) {
                Button(String(localized: "Clear History", comment: "Browser button"), role: .destructive) { history.clearHistory() }
            } message: {
                Text(String(localized: "Bookmarks are kept.", comment: "Browser clear history confirmation detail"))
            }
            .navigationTitle(String(localized: "Bookmarks & History", comment: "Browser library title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm(title: String(localized: "Done", comment: "Button")) { dismiss() }
                }
            }
        }
    }

    private func row(title: String, url: URL) -> some View {
        Button { open(url) } label: {
            VStack(alignment: .leading, spacing: 2) {
                // A list button tints its whole label; keep the title readable.
                Text(title).foregroundStyle(Color.primary).lineLimit(1)
                Text(url.absoluteString).font(.caption).foregroundStyle(Color.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .contextMenuWithIcons {
            Button(String(localized: "Copy Link", comment: "Browser menu"), systemImage: "link") { UIPasteboard.general.url = url }
        }
    }

    private func matches(_ title: String, _ url: URL) -> Bool {
        filter.isEmpty || title.localizedCaseInsensitiveContains(filter) || url.absoluteString.localizedCaseInsensitiveContains(filter)
    }

    private var matchingBookmarks: [BrowserHistory.Bookmark] {
        history.bookmarks.filter { matches($0.title, $0.url) }
    }

    /// The latest 200 matching visits, one section per day.
    private var historyDays: [Day] {
        let calendar = Calendar.current
        let recent = history.entries.filter { matches($0.title, $0.url) }
            .sorted { $0.visitedAt > $1.visitedAt }
            .prefix(200)
        var days: [Day] = []
        for entry in recent {
            let start = calendar.startOfDay(for: entry.visitedAt)
            if days.last?.start == start {
                days[days.count - 1].entries.append(entry)
            } else {
                days.append((start, [entry]))
            }
        }
        return days
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today", comment: "Browser history day") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday", comment: "Browser history day") }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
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
                HStack(spacing: 12) {
                    Image(systemName: symbol(for: item.state))
                        .font(.system(size: 17))
                        .foregroundStyle(item.state.isFailure ? AnyShapeStyle(colors.failure) : AnyShapeStyle(.tint))
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.filename).lineLimit(1).truncationMode(.middle)
                        switch item.state {
                        case .running: ProgressView().controlSize(.small)
                        case .finished: Text(String(localized: "Saved to Downloads in Files", comment: "Browser download status")).font(.caption).foregroundStyle(.secondary)
                        case .failed(let message): Text(message).font(.caption).foregroundStyle(colors.failure)
                        }
                    }
                    Spacer(minLength: 8)
                    if item.state == .finished, let url = item.fileURL {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(localized: "Share…", comment: "Browser menu"))
                    }
                }
                .themedRow()
            }
            .themedList()
            .navigationTitle(String(localized: "Downloads", comment: "Browser downloads title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm(title: String(localized: "Done", comment: "Button")) { dismiss() }
                }
            }
        }
    }

    private func symbol(for state: BrowserDownloadItem.State) -> String {
        switch state {
        case .running: return "arrow.down.circle"
        case .finished: return "doc"
        case .failed: return "exclamationmark.triangle"
        }
    }
}

private extension BrowserDownloadItem.State {
    var isFailure: Bool { if case .failed = self { return true }; return false }
}
