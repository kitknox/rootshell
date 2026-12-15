//
//  AgentInboxView.swift
//  rootshell
//
//  The inbox panel content, shared by the sidebar column, the HUD and the
//  iPhone sheet. Rows are grouped by what has to happen, not by which agent
//  spoke. This is the only place besides the terminal that shows message text.
//

import SwiftUI

/// Open requests from outside a window: the island's deep link and a cold
/// launch that arrives before any `MainView` is listening.
@MainActor
@Observable
final class AgentInboxRouter {
    static let shared = AgentInboxRouter()

    /// Set until a window opens the inbox.
    var pendingOpen = false
    /// Flashed once so the row the person came for is findable.
    var highlightedID: String?

    func requestOpen(highlighting id: String? = nil) {
        highlightedID = id
        pendingOpen = true
    }
}

struct AgentInboxView: View {
    enum Style {
        case sidebar
        case overlay
        case full
        case sheet

        var presentation: PanelPresentation? {
            switch self {
            case .sidebar: .sidebar
            case .overlay: .overlay
            case .full: .full
            case .sheet: nil
            }
        }
    }

    let style: Style
    @Bindable var model: AgentInboxPanelModel
    /// The hosting window and its visible tab, for tab numbers and the tab filter.
    var windowId: String?
    var currentTabID: UUID?
    /// A side rail carries close, the bulk actions and the presentation menu.
    var actionsInRail = false
    let onClose: () -> Void
    /// Switches between presentations; nil where only one presentation exists.
    let onSwitchPresentation: ((PanelPresentation) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var store = AgentInboxStore.shared
    @State private var highlight: String?
    @State private var flashTask: Task<Void, Never>?
    /// The row whose pane is no longer open, briefly.
    @State private var unreachableID: String?
    /// The row being resolved while a control-mode client reconnects.
    @State private var resolvingID: String?
    @State private var unreachableTask: Task<Void, Never>?
    /// Drives the relative timestamps.
    @State private var now = Date()

    private var touch: Bool { PanelTouch.isTouchPlatform }

    /// A dark terminal theme can run under a light system scheme; semantic
    /// colours must resolve against the panel's own surface.
    private var surfaceScheme: ColorScheme {
        guard let theme = sheetThemeColors else { return colorScheme }
        if let labels = theme.labels { return labels.scheme }
        return theme.isDarkSurface ? .dark : .light
    }

    // Contrast needs a known base under the translucent cards and controls.
    private var onGlass: Bool { style == .overlay && sheetThemeColors?.labels == nil }

    private var cardFill: Color {
        if onGlass { return surfaceScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.45) }
        return sheetThemeColors?.cardFill ?? Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var cardStroke: Color {
        if onGlass { return surfaceScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08) }
        return sheetThemeColors?.cardStroke ?? Color(uiColor: .separator).opacity(0.5)
    }

    /// The bars at the list's foot sit over scrolling rows.
    private var footFill: AnyShapeStyle {
        onGlass ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(cardFill)
    }

    private var footerTint: Color? {
        guard let theme = sheetThemeColors, let labels = theme.labels else { return sheetThemeColors?.accentColor }
        return labels.adding(cardFill).adjusted(theme.accentColor ?? .accentColor)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            controls
            content
        }
        .environment(\.colorScheme, surfaceScheme)
        .background(style == .overlay ? sheetThemeColors?.labels?.background : nil)
        .background(style == .sheet ? sheetThemeColors?.background.ignoresSafeArea() : nil)
        .animation(.snappy(duration: 0.2), value: model.undo?.id)
        .animation(.snappy(duration: 0.2), value: model.isSelecting)
        .task {
            while !Task.isCancelled {
                now = Date()
                store.sweepExpired(now: now)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .onAppear {
            if let id = AgentInboxRouter.shared.highlightedID, let row = store.row(id: id) {
                // The row the island points at may sit in the other scope.
                model.scope = row.isArchived ? .archive : .inbox
            }
            flash(AgentInboxRouter.shared.highlightedID)
            AgentInboxRouter.shared.highlightedID = nil
        }
        .onDisappear { model.reset() }
    }

    // MARK: - Header

    private struct UnreadBadge: View {
        let count: Int
        @Environment(\.self) private var environment

        var body: some View {
            // Resolve the live panel tint once. A fresh environment would
            // measure the app's default accent instead of the capsule's fill.
            let fill = Color(Color.accentColor.resolve(in: environment))
            let darkInk = PaletteManager.shared.improveTextContrast && ThemeContrast.prefersDarkInk(on: fill)
            Text(count.formatted())
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(darkInk ? Color.black : Color.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(fill))
                .accessibilityLabel(String(localized: "\(count) unread", comment: "Inbox unread count"))
        }
    }

    private var header: some View {
        let unread = store.unreadActions.count
        return HStack(spacing: 10) {
            Image(systemName: "tray").foregroundStyle(Color.accentColor)
            Text(model.isSelecting ? selectionTitle : String(localized: "Agent Inbox", comment: "Inbox title"))
                .font(.headline)
                .lineLimit(1)
                .contentTransition(.opacity)
            if unread > 0, !model.isSelecting {
                UnreadBadge(count: unread)
            }
            Spacer(minLength: 4)
            if !actionsInRail {
                AgentInboxMoreMenu(model: model, touchSized: touch)
                if let onSwitchPresentation, let current = style.presentation {
                    PanelPresentationMenu(current: current, onSwitch: onSwitchPresentation, touchSized: touch)
                        .equatable()
                }
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").font(.title3).themedDetail()
                        .panelTouchTarget(touch)
                }
                .help(String(localized: "Close (esc)", comment: "Agent inbox close button tooltip"))
                .accessibilityLabel(String(localized: "Close Agent Inbox", comment: "Agent inbox close button"))
            }
        }
        .buttonStyle(.borderless)
        // Touch buttons fill the row's height instead of adding to it.
        .padding(.leading, 12)
        .padding(.trailing, touch && !actionsInRail ? 4 : 12)
        .padding(.vertical, touch && !actionsInRail ? 0 : 8)
        .frame(minHeight: actionsInRail ? 40 : nil)
    }

    private var selectionTitle: String {
        model.selection.isEmpty
            ? String(localized: "Select Messages", comment: "Inbox title while selecting")
            : String(localized: "\(model.selection.count) Selected", comment: "Inbox title while selecting")
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 8) {
            AgentInboxScopeBar(
                scope: $model.scope,
                inboxCount: store.rows.count(where: { !$0.isArchived }),
                archiveCount: store.rows.count(where: \.isArchived)
            )
            HStack(spacing: 6) {
                AgentInboxSearchField(text: $model.query)
                AgentInboxFilterMenu(model: model, offersTabFilter: currentTabID != nil, touchSized: touch)
                Button {
                    model.isSelecting.toggle()
                } label: {
                    Text(model.isSelecting
                         ? String(localized: "Done", comment: "Inbox: leave selection")
                         : String(localized: "Select", comment: "Inbox: choose several messages"))
                        .font(.subheadline.weight(model.isSelecting ? .semibold : .regular))
                        .frame(minHeight: touch ? 36 : nil)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(store.isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    // MARK: - List

    @ViewBuilder
    private var content: some View {
        let groups = model.groups(in: store, currentTabID: currentTabID)
        Group {
            if groups.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(groups)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let undo = model.undo {
                    AgentInboxUndoToast(undo: undo, fill: footFill, stroke: cardStroke) {
                        model.performUndo(in: store)
                    } onExpire: {
                        if model.undo?.id == undo.id { model.undo = nil }
                    }
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.isSelecting {
                    AgentInboxSelectionBar(
                        model: model,
                        visibleIDs: groups.flatMap { $0.rows.map(\.id) },
                        fill: footFill,
                        touchSized: touch
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .tint(footerTint)
            .themedSurface(cardFill)
            .padding(.bottom, model.isSelecting ? 0 : 10)
        }
    }

    private func list(_ groups: [AgentInboxPanelModel.Group]) -> some View {
        let tabNumbers = tabNumbers()
        return ScrollViewReader { proxy in
            List(selection: model.isSelecting ? $model.selection : nil) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.rows) { row in
                            rowView(row, tabNumber: row.windowId == windowId ? row.tabID.flatMap { tabNumbers[$0] } : nil)
                        }
                    } header: {
                        AgentInboxGroupHeader(
                            title: group.title,
                            count: group.rows.count,
                            action: groupAction(group)
                        )
                    } footer: {
                        if model.scope == .archive, group.id == groups.last?.id {
                            Text(String(localized: "Archived messages are removed two hours after they are archived.",
                                        comment: "Inbox archive retention note"))
                                .font(.caption)
                                .themedDetail()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(model.isSelecting ? .active : .inactive))
            .onChange(of: highlight) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// "Archive All" for a group with finished messages; "Clear" on the archive.
    private func groupAction(_ group: AgentInboxPanelModel.Group) -> AgentInboxGroupHeader.Action? {
        guard !model.isSelecting else { return nil }
        switch model.scope {
        case .inbox:
            let ids = Set(group.archivable.map(\.id))
            guard !ids.isEmpty else { return nil }
            return .init(title: String(localized: "Archive All", comment: "Inbox section action")) {
                model.archive(ids, in: store)
            }
        case .archive:
            let ids = Set(group.rows.map(\.id))
            return .init(title: String(localized: "Clear", comment: "Inbox archive section action"), destructive: true) {
                model.delete(ids, in: store)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.isEmpty {
            ContentUnavailableView {
                Label(String(localized: "No Agent Messages", comment: "Inbox empty state title"), systemImage: "tray")
            } description: {
                Text(String(localized: "Hook messages from your agents land here.", comment: "Inbox empty state detail"))
                    .themedDetail()
            }
        } else if !model.query.isEmpty || model.filtersActive {
            ContentUnavailableView {
                Label(String(localized: "No Matching Messages", comment: "Inbox empty filter title"), systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(String(localized: "Try a different search or filter.", comment: "Inbox empty filter detail"))
                    .themedDetail()
            } actions: {
                Button(String(localized: "Clear Filters", comment: "Inbox empty filter action")) {
                    model.query = ""
                    model.statusFilter = .all
                    model.unreadOnly = false
                    model.currentTabOnly = false
                }
            }
        } else if model.scope == .archive {
            ContentUnavailableView {
                Label(String(localized: "Archive Is Empty", comment: "Inbox archive empty title"), systemImage: "archivebox")
            } description: {
                Text(String(localized: "Archived messages stay here for two hours.", comment: "Inbox archive empty detail"))
                    .themedDetail()
            }
        } else {
            ContentUnavailableView {
                Label(String(localized: "All Caught Up", comment: "Inbox zero title"), systemImage: "checkmark.circle")
            } description: {
                Text(String(localized: "Messages you archive move to the archive.", comment: "Inbox zero detail"))
                    .themedDetail()
            }
        }
    }

    /// The hosting window's tabs as the rail and strip number them.
    private func tabNumbers() -> [UUID: Int] {
        guard let windowId, let tabsModel = TerminalWindowRegistry.tabsModel(for: windowId) else { return [:] }
        var numbers: [UUID: Int] = [:]
        for (index, tab) in tabsModel.navigationTabs.enumerated() { numbers[tab.id] = index + 1 }
        return numbers
    }

    private func rowView(_ row: AgentInboxRow, tabNumber: Int?) -> some View {
        AgentInboxRowView(
            row: row,
            now: now,
            tabNumber: tabNumber,
            isCurrentTab: row.tabID != nil && row.tabID == currentTabID,
            highlighted: highlight == row.id,
            unreachable: unreachableID == row.id,
            resolving: resolvingID == row.id,
            onOpen: model.isSelecting || row.section == .working ? nil : { open(row) }
        )
        .tag(row.id)
        .id(row.id)
        .themedSurface(cardFill)
        .listRowBackground(cardFill)
        .listRowSeparatorTint(cardStroke)
        .listRowInsets(EdgeInsets())
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if row.status != .other {
                Button { store.setRead(!row.isRead, ids: [row.id]) } label: {
                    row.isRead
                        ? Label(String(localized: "Mark as Unread", comment: "Inbox row action"), systemImage: "envelope.badge")
                        : Label(String(localized: "Mark as Read", comment: "Inbox row action"), systemImage: "envelope.open")
                }
                .tint(.blue)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if row.isArchived {
                Button(role: .destructive) { model.delete([row.id], in: store) } label: {
                    Label(String(localized: "Delete", comment: "Inbox row action"), systemImage: "trash")
                }
                Button { model.unarchive([row.id], in: store) } label: {
                    Label(String(localized: "Move to Inbox", comment: "Inbox row action"), systemImage: "tray.and.arrow.up")
                }
                .tint(.blue)
            } else if row.canArchive {
                Button { model.archive([row.id], in: store) } label: {
                    Label(String(localized: "Archive Message", comment: "Inbox row action"), systemImage: "archivebox")
                }
                .tint(.indigo)
            }
        }
        .contextMenuWithIcons { rowMenu(row) }
    }

    @ViewBuilder
    private func rowMenu(_ row: AgentInboxRow) -> some View {
        if row.section != .working {
            Button { open(row) } label: {
                Label(String(localized: "Open Pane", comment: "Inbox row action"), systemImage: "arrow.up.forward.square")
            }
        }
        if row.status != .other {
            Button { store.setRead(!row.isRead, ids: [row.id]) } label: {
                row.isRead
                    ? Label(String(localized: "Mark as Unread", comment: "Inbox row action"), systemImage: "envelope.badge")
                    : Label(String(localized: "Mark as Read", comment: "Inbox row action"), systemImage: "envelope.open")
            }
        }
        if row.isArchived {
            Button { model.unarchive([row.id], in: store) } label: {
                Label(String(localized: "Move to Inbox", comment: "Inbox row action"), systemImage: "tray.and.arrow.up")
            }
        } else if row.canArchive {
            Button { model.archive([row.id], in: store) } label: {
                Label(String(localized: "Archive Message", comment: "Inbox row action"), systemImage: "archivebox")
            }
        }
        if let summary = row.summary {
            Button { UIPasteboard.general.string = summary } label: {
                Label(String(localized: "Copy Message", comment: "Inbox row action"), systemImage: "doc.on.doc")
            }
        }
        Button {
            model.isSelecting = true
            model.selection = [row.id]
        } label: {
            Label(String(localized: "Select", comment: "Inbox row action"), systemImage: "checkmark.circle")
        }
        Divider()
        Button(role: .destructive) { model.delete([row.id], in: store) } label: {
            Label(String(localized: "Delete", comment: "Inbox row action"), systemImage: "trash")
        }
    }

    // MARK: - Actions

    /// Opening a row is the action: its pane opens and it moves to the
    /// archive. The docked column stays up beside the terminal; anything
    /// covering the terminal closes first. A pane that is gone says so instead
    /// of landing somewhere else.
    private func open(_ row: AgentInboxRow) {
        // An in-progress row is presence, not a message.
        guard row.section != .working, resolvingID == nil else { return }
        resolvingID = row.id
        Task { @MainActor in
            defer { resolvingID = nil }
            guard let target = await PushNotificationRouter.resolveInboxRowWhenReady(row) else {
                showUnreachable(row.id)
                return
            }
            store.archive(row.id)
            guard style != .sidebar else {
                PushNotificationRouter.navigate(to: target)
                return
            }
            onClose()
            // The sheet must finish dismissing, or the tab switch happens behind it.
            if style == .sheet { try? await Task.sleep(for: .milliseconds(350)) }
            PushNotificationRouter.navigate(to: PushNotificationRouter.resolveInboxRow(row) ?? target)
        }
    }

    private func showUnreachable(_ id: String) {
        unreachableID = id
        unreachableTask?.cancel()
        unreachableTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            unreachableID = nil
        }
    }

    private func flash(_ id: String?) {
        guard let id else { return }
        highlight = id
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            highlight = nil
        }
    }
}
