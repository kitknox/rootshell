//
//  VerticalTabSidebar.swift
//  rootshell
//
//  Vertical tab list in the left sidebar. tmux -CC gateways render as
//  collapsible groups with their window tabs indented beneath them.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Collapse State Persistence

/// Keyed by the gateway's owner terminal UUID, which is stable across restore.
@MainActor
enum TabSidebarCollapseStore {
    static func load() -> Set<UUID> {
        let strings = SettingsStore.shared.get(Settings.Sidebar.collapsedGateways)
        return Set(strings.compactMap(UUID.init(uuidString:)))
    }

    /// Prunes unknown gateways so the list can't grow without bound.
    static func save(_ collapsed: Set<UUID>, knownGateways: Set<UUID>) {
        let pruned = collapsed.intersection(knownGateways)
        SettingsStore.shared.set(Settings.Sidebar.collapsedGateways, pruned.map(\.uuidString).sorted())
    }
}

@MainActor
enum TabSidebarGroupCollapseStore {
    static func load() -> Set<String> {
        Set(SettingsStore.shared.get(Settings.Sidebar.collapsedGroups))
    }

    static func update(_ change: (inout Set<String>) -> Void) {
        let saved = load()
        var collapsed = saved
        change(&collapsed)
        guard collapsed != saved else { return }
        SettingsStore.shared.set(Settings.Sidebar.collapsedGroups, collapsed.sorted())
    }
}

enum TabSidebarGroupOrderStore {
    private static let keyPrefix = "tabSidebarGroupOrder."

    private static func key(for windowId: String) -> String {
        keyPrefix + windowId
    }

    static func load(windowId: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: key(for: windowId)) ?? []
    }

    static func save(_ order: [String], windowId: String) {
        UserDefaults.standard.set(order, forKey: key(for: windowId))
    }
}

private struct TabGroupHeaderIcon: View {
    let groupID: TabGroupID
    let fallbackSystemImage: String
    let size: CGFloat
    let tint: Color

    @State private var favicon: UIImage?

    var body: some View {
        Group {
            if let favicon {
                Image(uiImage: favicon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.15, style: .continuous))
            } else {
                Image(systemName: fallbackSystemImage)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundColor(tint)
            }
        }
        .frame(width: size, height: size)
        .task(id: groupID.rawValue) {
            favicon = nil
            guard let domain = faviconDomain(for: groupID) else { return }
            if let cached = FaviconManager.shared.cachedFavicon(for: domain),
               let image = UIImage(data: cached) {
                favicon = image
                return
            }
            if let data = await FaviconManager.shared.favicon(for: domain),
               let image = UIImage(data: data) {
                favicon = image
            }
        }
    }

    private func faviconDomain(for groupID: TabGroupID) -> String? {
        switch groupID.kind {
        case .remoteDomain, .remoteHost:
            return domainCandidate(groupID.value)
        case .local, .browser, .remoteNetwork, .tmux, .herdr, .herdrCore, .rex, .other:
            return nil
        }
    }

    private func domainCandidate(_ value: String) -> String? {
        let host = TabGroupID.normalizeHost(value)
        guard host.contains("."),
              !host.hasSuffix(".local"),
              !host.contains(":"),
              TabGroupID.ipNetworkGroup(for: host) == nil,
              let domain = FaviconFetcher.extractDomain(from: host),
              domain.contains(".") else { return nil }
        return domain
    }
}

// MARK: - Sidebar Metrics

/// All sidebar sizes. Equatable so a size change defeats the rows' `==`
/// short-circuit and repaints them.
struct SidebarMetrics: Equatable {
    /// Uniform across rows; section headers ignore it.
    var titleLineLimit: Int = 1
    var agentRowStyle: SidebarAgentRowStyle = .card

    let rowHeight: CGFloat
    let rowSpacing: CGFloat
    /// Leading space per nesting level; zero where outlines show nesting instead.
    private(set) var indentStep: CGFloat
    /// Space per nested outline, on each side. Zero draws no outlines.
    private(set) var outlineInset: CGFloat = 0
    /// Between the list's edge and its rows.
    private(set) var listInset: CGFloat = 8
    private(set) var rowLeadingInset: CGFloat = 10
    private(set) var rowTrailingInset: CGFloat = 8
    /// Between a tab row's dots, logo and title.
    let rowItemSpacing: CGFloat
    /// A status dot takes the place of the plain dot instead of following it.
    let mergesRowDots: Bool
    let titleSize: CGFloat
    let subtitleSize: CGFloat
    let hintSize: CGFloat
    let headerButtonTarget: CGFloat
    let headerIconSize: CGFloat
    let rowButtonTarget: CGFloat
    let rowIconSize: CGFloat
    let closeIconSize: CGFloat
    let searchBarHeight: CGFloat
    let searchFieldHeight: CGFloat
    let searchFontSize: CGFloat

    /// Every size runs on the line through the two original presets
    /// (`SidebarTextSize.standard` and `.large`), held to a legible range.
    init(textSize: Double, density: SidebarDensity = .comfortable) {
        let range = SidebarTextSize.range
        let size = CGFloat(textSize.isFinite ? min(max(textSize, range.lowerBound), range.upperBound) : SidebarTextSize.standard)
        let t = (size - CGFloat(SidebarTextSize.standard)) / CGFloat(SidebarTextSize.large - SidebarTextSize.standard)
        func scaled(_ standard: CGFloat, _ large: CGFloat, _ limits: ClosedRange<CGFloat>) -> CGFloat {
            min(max((standard + (large - standard) * t).rounded(), limits.lowerBound), limits.upperBound)
        }

        titleSize = size
        subtitleSize = scaled(11, 13, 9...16)
        hintSize = scaled(12, 14, 9...17)
        headerButtonTarget = scaled(28, 44, 26...44)
        headerIconSize = scaled(14, 17, 12...20)
        rowIconSize = scaled(12, 15, 9...18)
        closeIconSize = scaled(10, 13, 8...16)
        searchBarHeight = scaled(32, 44, 26...48)
        searchFieldHeight = scaled(20, 24, 16...28)
        searchFontSize = size

        // A row never gets tighter than its title line plus a little air.
        let titleLine = ceil(UIFont.systemFont(ofSize: size).lineHeight)
        let height: CGFloat
        switch density {
        case .comfortable:
            height = scaled(44, 56, 0...80)
            rowSpacing = scaled(2, 4, 1...6)
            indentStep = 20
        case .compact:
            height = scaled(36, 46, 0...80)
            rowSpacing = scaled(1, 2, 1...4)
            indentStep = 14
        case .dense:
            height = scaled(28, 36, 0...80)
            rowSpacing = 1
            indentStep = 8
        }
        rowItemSpacing = density == .dense ? 6 : 10
        mergesRowDots = density == .dense
        rowHeight = max(height, titleLine + 6)
        rowButtonTarget = min(scaled(24, 40, 20...40), rowHeight)
    }

    private func lineHeight(_ size: CGFloat) -> CGFloat {
        ceil(UIFont.systemFont(ofSize: size).lineHeight)
    }

    /// Base height plus a line-height per extra title line.
    var tabRowHeight: CGFloat {
        rowHeight + CGFloat(titleLineLimit - 1) * lineHeight(titleSize)
    }

    /// Clamped so a stray UserDefaults value can't blow up the layout.
    func withTitleLines(_ lines: Int) -> SidebarMetrics {
        var copy = self
        copy.titleLineLimit = min(max(lines, 1), 3)
        return copy
    }

    func withAgentRowStyle(_ style: SidebarAgentRowStyle) -> SidebarMetrics {
        var copy = self
        copy.agentRowStyle = style
        return copy
    }

    /// Outlines around groups in place of indentation, with slimmer margins.
    func withGroupOutlines(_ on: Bool) -> SidebarMetrics {
        guard on else { return self }
        var copy = self
        copy.indentStep = 0
        copy.outlineInset = 3
        copy.listInset = 4
        copy.rowLeadingInset = 5
        copy.rowTrailingInset = 4
        return copy
    }

    /// Tab row plus the style's detail lines: a status line above and a
    /// context line below for a card, one merged line for two lines.
    var agentRowHeight: CGFloat {
        let detailLines: CGFloat = switch agentRowStyle {
        case .oneLine: 0
        case .twoLines: 1
        case .card: 2
        }
        return tabRowHeight + detailLines * (lineHeight(subtitleSize) + 2)
    }

    /// A gateway header stacks a detail line under its title.
    var gatewayRowHeight: CGFloat {
        max(tabRowHeight, CGFloat(titleLineLimit) * lineHeight(titleSize) + lineHeight(subtitleSize) + 7)
    }

    /// Section headers sit `inset` shorter than a row, while a row has that to give.
    func sectionHeaderHeight(inset: CGFloat) -> CGFloat {
        max(rowHeight - inset, lineHeight(subtitleSize + 2) + 8)
    }

    /// Shared trailing rail so every accessory centers on one line.
    var trailingAccessoryWidth: CGFloat { headerButtonTarget }
}

// MARK: - Vertical Tab Sidebar

private final class SidebarScrollActivityBox: @unchecked Sendable {
    func setScrolling(_ active: Bool) {
        let id = ObjectIdentifier(self)
        if Thread.isMainThread {
            MainActor.assumeIsolated { TerminalScrollActivity.setScrolling(active, id) }
        } else {
            Task { @MainActor in TerminalScrollActivity.setScrolling(active, id) }
        }
    }

    deinit {
        setScrolling(false)
    }
}

struct VerticalTabSidebar: View {
    #if !os(visionOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Environment(\.duoLayout) private var duoLayout
    @State private var panelHeight: CGFloat = 0
    @State private var scrollActivityBox = SidebarScrollActivityBox()
    let tabsModel: TabsModel
    let windowId: String
    @Binding var collapsedGateways: Set<UUID>
    /// Synchronous so a tap that will dismiss the panel skips re-focusing search.
    let staysOpenOnSelect: Bool
    /// Docked columns never auto-focus search; the terminal keeps the keyboard.
    let isDocked: Bool
    /// Docked only: clearance for the keyboard or toolbar, since the sidebar
    /// ignores the keyboard safe area (see MainView.dockedSidebarBottomClearance).
    var dockedBottomClearance = DockedClearance()
    /// What the window's side rail (iPhone Duo) already offers; the header leaves it out.
    enum RailActions { case none, newTabAndSettings, all }
    var railActions = RailActions.none
    /// iPad/Catalyst only.
    let canPin: Bool
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onSelectTab: (UUID) -> Void
    /// Selects the containing tab and focuses one exact split pane.
    let onSelectPane: (UUID, UUID) -> Void
    enum PaneAction {
        case focus, split(TabModel.PaneTree.NewDirection), zoom(Bool), close
        case move(PaneTabMove.Destination), rearrange(SplitPaneView, PaneDropZone)
    }
    let onPaneAction: (TabModel, SplitPaneView, PaneAction) -> Void
    let paneTabMove: (TabModel) -> PaneTabMove
    let onCloseTab: (UUID) -> Void
    /// Live reorder of tmux/herdr siblings within their slots; local-only until
    /// `onReorderEnded` commits to the server.
    let onReorderClass: ([UUID], UUID) -> Void
    /// Raw array move for regular tabs, which may cross gateway groups.
    let onMoveTab: (Int, Int) -> Void
    let onReorderEnded: (UUID) -> Void
    let onNewTab: () -> Void
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void
    let onNewTmuxWindow: (TabModel) -> Void
    let tmuxController: (TabModel) -> TmuxController?
    let onShowConnectionInfo: (TabModel) -> Void
    let canTransferToNearby: (TabModel) -> Bool
    let onTransferToNearby: (TabModel) -> Void
    let tabHasThemeOverride: (UUID) -> Bool
    let onClearThemeOverride: (UUID) -> Void
    let onMoveTabsToNewWindow: ([UUID]) -> Void

    // Sheets presented from here don't get MainView's themedSheet treatment.
    let sheetThemeColors: SheetThemeColors?
    let sheetAccentColor: Color?
    let sheetColorScheme: ColorScheme?
    var onExposeRequested: () -> Void = {}
    var onOpenAgentInbox: () -> Void = {}
    var onTabHover: ((UUID, TabHoverPreviewSource, Bool) -> Void)? = nil
    /// Nil disables hover previews.
    var previewAnchors: TabHoverPreviewAnchorRegistry? = nil

    @Setting(Settings.Tabs.showShortcutIndicators) private var showTabShortcutIndicators
    @Setting(Settings.Tabs.barHidden) private var tabBarHidden

    /// The terminal resigned first responder, so the toggle shortcut's second
    /// press must be caught locally.
    @ObservedObject private var menuShortcuts = MenuShortcutState.shared

    @State private var searchText = ""
    @State private var dashboardRequest: TmuxDashboardRequest?

    /// Session-scoped; not persisted.
    @State private var expandedHiddenGroups: Set<UUID> = []
    @State private var collapsedGroups: Set<String> = TabSidebarGroupCollapseStore.load()

    @State private var tmuxDialogs = TmuxTabDialogCoordinator()
    @State private var renameTarget: SplitPaneView?
    @State private var paneName = ""
    @State private var herdrDialogs = HerdrTabDialogCoordinator()
    @State private var herdrCoreDialogs = HerdrCoreTabDialogCoordinator()

    // Keys route through the UIKit-backed `SidebarSearchField`, not `.onKeyPress`.
    @State private var highlightedRowID: String?

    /// The keyboard highlight only renders while the sidebar owns the keyboard.
    @State private var searchFieldFocused = false

    /// Bumped by `requestSearchFocus()`; the field claims first responder once it has a window.
    @State private var searchFocusRequestID = 0

    /// The view stays mounted off-screen after dismissal, so gate re-focus on this.
    @State private var isPanelVisible = true

    /// `.repeat` key phases don't arrive from iPad hardware keyboards.
    @State private var arrowKeyRepeatManager = ArrowKeyRepeatManager()


    // System drag and drop; a custom drag gesture blocked scrolling.
    @State private var draggingRowID: UUID? = nil
    @State private var draggingSectionID: TabGroupID? = nil
    /// What the drag carries to another window.
    @State private var draggedTabIDs: [UUID] = []
    private struct RexSessionDrag {
        let owner: UUID
        let source: String
        let original: [String]
        var preview: [String]
    }
    @State private var rexSessionDrag: RexSessionDrag?
    @State private var dragAssignedGroup = false
    @State private var dragStateGeneration = 0
    @State private var dragStateExpirationTask: Task<Void, Never>?
    @State private var dragPreviewWidth = TabSidebarLayout.defaultWidth - 24

    /// A newer selection cancels the pending reveal, so only the latest scrolls.
    @State private var selectionRevealTask: Task<Void, Never>?
    /// Consumed by the next selection change; a pane card's tab row can sit in
    /// another section, so revealing it would scroll the tapped card away.
    @State private var selectionRevealSkipID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Setting(Settings.Tabs.barAnimationsDisabled) private var tabAnimationsDisabled

    @Setting(Settings.Sidebar.textSize) private var textSize
    @Setting(Settings.Sidebar.buttonSize) private var buttonSize
    @Setting(Settings.Sidebar.density) private var density
    @Setting(Settings.Sidebar.agentRowStyle) private var agentRowStyle
    @Setting(Settings.Sidebar.rowLines) private var titleLines
    @Setting(Settings.Sidebar.groupOutlines) private var groupOutlines

    @State private var showingAppearance = false

    /// Duplicates the top bar's actions only when it is hidden or obscured (iPhone),
    /// unless the side rail carries them.
    private var showsHeaderActionButtons: Bool {
        railActions != .all && (tabBarHidden || usesCompactLayout)
    }

    /// Rendering only; detection has its own toggle. (id=agent-attention)
    @Setting(Settings.CodingAgents.attentionBadges) private var attentionBadgesEnabled
    @Setting(Settings.Tabs.programIcons) private var programIconsEnabled

    /// "static", "priority", or "project". Visual-only; the tabs array never moves.
    @Setting(Settings.CodingAgents.inboxSort) private var agentSortRaw

    private var attentionSortActive: Bool { agentSortRaw == "priority" }

    private var agentInboxSortIcon: String {
        if projectGroupingActive { return "folder.fill" }
        return attentionSortActive ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle"
    }

    private var agentInboxSortHelp: String {
        if projectGroupingActive { return "Grouped by project — tap to restore tab order" }
        if attentionSortActive { return "Sorted by attention — tap to group by project" }
        return "Sort tabs by attention"
    }

    /// Replaces the group/gateway hierarchy rather than requiring grouping off.
    /// (id=agent-project)
    private var projectGroupingActive: Bool {
        agentSortRaw == "project" && hasAnyProject
    }

    private var hasAnyProject: Bool {
        tabsModel.hasAnyProject
    }

    @State private var collapsedProjects: Set<String> = []

    private var metrics: SidebarMetrics {
        SidebarMetrics(textSize: textSize, density: density)
            .withTitleLines(titleLines)
            .withAgentRowStyle(agentRowStyle)
            .withGroupOutlines(groupOutlines)
    }

    /// Explicit because `.tint` doesn't reach `Color.accentColor` in this
    /// UIHostingController; it would fall back to system blue.
    private var accentTint: Color {
        sheetAccentColor ?? .accentColor
    }

    // All sessions on a server share one top-level sidebar position.
    private func sectionFamily(_ id: TabGroupID) -> String {
        guard id.kind == .rex else { return id.rawValue }
        return String(id.rawValue.prefix { $0 != "/" })
    }

    private var canReorderSections: Bool {
        guard tabsModel.isGroupedModeEnabled, searchText.isEmpty else { return false }
        let groups = tabsModel.availableGroups
        guard let first = groups.first else { return false }
        let family = sectionFamily(first.id)
        return groups.dropFirst().contains { sectionFamily($0.id) != family }
    }

    // MARK: Row Model

    private enum RowKind: Equatable {
        case groupHeader(groupID: TabGroupID, title: String, count: Int, isActive: Bool, collapsed: Bool)
        case flat
        case gatewayHeader(collapsed: Bool, windowCount: Int, ownerID: UUID)
        case windowRow
        /// A split leaf, including idle shells with no agent or foreground program.
        case pane(paneID: UUID)
        /// `tab` is the gateway tab, so the row id is kind-disambiguated.
        /// (id=tmux-hidden-windows)
        case hiddenHeader(ownerID: UUID, count: Int, expanded: Bool)
        case hiddenWindowRow
        /// A herdr-core terminal that is not open as a tab; `tab` is the gateway.
        case herdrCoreTerminal(ownerID: UUID, address: String)
        /// A herdr workspace, only when the session has several (`tab` is the
        /// first one's), or a Herdr space of a herdr-core gateway (`tab`).
        case herdrWorkspaceHeader(ownerID: UUID, workspaceId: String, title: String, count: Int, collapsed: Bool)
        /// `rollup` is the worst attention state, shown while collapsed.
        /// (id=agent-project)
        case projectHeader(
            key: String,
            title: String,
            count: Int,
            collapsed: Bool,
            rollup: AgentAttentionStatus?)
    }

    /// `.local` tabs move anywhere; `.window` rows only among their gateway's
    /// siblings; `.none` rows aren't draggable but accept `.local` drops.
    private enum DragClass: Equatable {
        case none
        case local
        case window(UUID)
    }

    private struct SidebarRow: Identifiable {
        let tab: TabModel
        let kind: RowKind
        let flatIndex: Int
        let indentLevel: Int

        /// The sidebar can order projects independently of the top bar.
        let inProject: Bool

        init(tab: TabModel, kind: RowKind, flatIndex: Int, indentLevel: Int = 0, inProject: Bool = false) {
            self.inProject = inProject
            self.tab = tab
            self.kind = kind
            self.flatIndex = flatIndex
            self.indentLevel = indentLevel
        }

        func indented(by levels: Int = 1) -> SidebarRow {
            SidebarRow(tab: tab, kind: kind, flatIndex: flatIndex, indentLevel: indentLevel + levels, inProject: inProject)
        }

        /// Kind-prefixed, since several row kinds reuse the same tab.
        var id: String {
            if case .groupHeader(let groupID, _, _, _, _) = kind { return "group-\(groupID.rawValue)" }
            if case .hiddenHeader = kind { return "hidden-\(tab.id.uuidString)" }
            if case .herdrCoreTerminal(let ownerID, let address) = kind {
                return "herdr-core-\(ownerID.uuidString)-\(address)"
            }
            if case .projectHeader(let key, _, _, _, _) = kind { return "project-\(key)" }
            if case .herdrWorkspaceHeader(let ownerID, let workspaceId, _, _, _) = kind {
                return "herdr-ws-\(ownerID.uuidString)-\(workspaceId)"
            }
            if case .pane(let paneID) = kind {
                return "pane-\(tab.id.uuidString)-\(paneID.uuidString)"
            }
            // A Rex server's header can share its tab with that tab's own
            // row (the shell whose connection carries the server).
            if case .gatewayHeader(_, _, let ownerID) = kind, RexController.controller(forGateway: ownerID) != nil {
                return "rex-server-\(ownerID.uuidString)"
            }
            return tab.id.uuidString
        }

        var dragClass: DragClass {
            switch kind {
            case .groupHeader:
                return .none
            case .flat:
                // Herdr arranges the tabs of its spaces.
                // A hidden Rex server has no place among the visible tabs.
                return tab.isHiddenTmuxWindow && tab.rexGatewayUUID != nil ? .none : .local
            case .gatewayHeader, .pane, .hiddenHeader, .hiddenWindowRow, .projectHeader,
                    .herdrWorkspaceHeader, .herdrCoreTerminal:
                return .none
            case .windowRow:
                // Placeholders have no server window to move yet.
                guard let owner = tab.owningGatewayTerminalUUID,
                      tab.tmuxWindowId != nil,
                      !tab.awaitingTmuxReconcile else { return .none }
                return .window(owner)
            }
        }

        var isDraggable: Bool { dragClass != .none }

        // A nested row's raw slot need not be near its visible gateway.
        var isFlatReorderTarget: Bool {
            guard indentLevel == 0 else { return false }
            switch kind {
            case .flat, .gatewayHeader: return true
            default: return false
            }
        }

        var sectionID: TabGroupID? {
            switch kind {
            case .groupHeader(let groupID, _, _, _, _):
                return groupID
            case .gatewayHeader(_, _, let ownerID):
                if RexController.controller(forGateway: ownerID) != nil {
                    return .rex(ownerID: ownerID, sessionID: "")
                }
                if tab.isHerdrCoreGateway { return .herdrCore(ownerID: ownerID) }
                return tab.isHerdrGateway ? .herdr(ownerID: ownerID) : .tmux(ownerID: ownerID)
            case .flat, .windowRow, .pane, .hiddenHeader, .hiddenWindowRow, .projectHeader,
                    .herdrWorkspaceHeader, .herdrCoreTerminal:
                return nil
            }
        }

        var isHiddenKind: Bool {
            switch kind {
            case .groupHeader:
                return false
            case .hiddenHeader, .hiddenWindowRow: return true
            default: return false
            }
        }

        var visualIndentLevel: Int {
            switch kind {
            case .windowRow, .hiddenWindowRow, .hiddenHeader:
                return indentLevel + 1
            default:
                return indentLevel
            }
        }
    }

    var body: some View {
        let rows = buildRows()
        // Shared cached gateway ordering on TabsModel (reused by top TabBar too).
        let gatewayOwnerIDs = tabsModel.activeGatewayOwnerIDs

        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if searchRowHoldsHeader {
                    HStack(spacing: 4) {
                        searchField(rows: rows, proxy: proxy)
                        headerToggleButtons
                    }
                    .padding(.trailing, 16)
                    .padding(.top, 8)
                    .contentShape(Rectangle())
                    .gesture(dismissDragGesture(minimumDistance: 10))
                } else {
                    header
                    searchField(rows: rows, proxy: proxy)
                }
                agentSummaryBar

                Divider()
                    .padding(.top, 6)

                if rows.isEmpty && !searchText.isEmpty {
                    Spacer()
                    Text("No matching tabs")
                        .font(.system(size: metrics.titleSize))
                        .themedDetail()
                    Spacer()
                } else {
                    rowList(rows, gatewayOwnerIDs: gatewayOwnerIDs)
                }

                // Self-hiding when off or empty.
                SidebarAgentUsageFooter(
                    metrics: metrics,
                    accentTint: accentTint,
                    isDocked: isDocked
                )
            }
            .environment(\.sheetThemeColors, sheetThemeColors)
            .environment(\.themeLabels, sheetThemeColors?.labels)
            .modifier(dockedBottomClearance)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
            // Projects resolve asynchronously, so sync on value change, not events.
            .onChange(of: projectGroupingActive, initial: true) { _, active in
                tabsModel.projectScopedInboxEnabled = active
            }
            // Isolated child observer so `tabsModel.selectedTabID` changes never
            // invalidate `VerticalTabSidebar.body` or trigger a full `buildRows()`.
            .background {
                SidebarSelectionRevealObserver(tabsModel: tabsModel) { id in
                    revealSelection(id, proxy: proxy)
                }
            }
            .onAppear {
                loadGroupOrder()
                // @State survives presentations; onAppear fires on each open.
                isPanelVisible = true
                highlightedRowID = selectedRowID(in: rows)
                if let highlightedRowID {
                    proxy.scrollTo(highlightedRowID, anchor: .center)
                }
                if !isDocked {
                    requestSearchFocus()
                }
                // Context-menu pickers read the cache synchronously.
                for tab in tabsModel.tabs where tab.isTmuxGateway {
                    tmuxController(tab)?.refreshSessionsCache()
                }
            }
            .onDisappear {
                arrowKeyRepeatManager.stop()
                clearLocalDragState()
                selectionRevealTask?.cancel()
                selectionRevealTask = nil
            }
            // Docked: tapping empty space focuses search for arrow-key navigation.
            .contentShape(Rectangle())
            .onTapGesture {
                if isDocked { requestSearchFocus() }
            }
        }
        // Docked sidebars already sit inside MainView's `.ignoresSafeArea(.keyboard)`
        // and `terminalAndSidebarContent`'s outer `.ignoresSafeArea` + card padding.
        // Applying a nested `.ignoresSafeArea(.keyboard)` inside the card padding
        // lets transient iPadOS responder-handoff keyboard regions expand the
        // sidebar content past the card's bottom gap, bouncing the usage footer.
        .ignoresSafeArea(.keyboard, edges: isDocked ? [] : .all)
        .background(sidebarShortcutCatchers)
        .tmuxTabDialogs(coordinator: tmuxDialogs, controller: tmuxController)
        .herdrTabDialogs(coordinator: herdrDialogs)
        .herdrCoreTabDialogs(coordinator: herdrCoreDialogs)
        .alert("Rename Pane", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        ), presenting: renameTarget) { pane in
            TextField("Pane title", text: $paneName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { renamePane(pane) }
        } message: { _ in
            Text("Leave blank to restore the automatic title.")
        }
        .sheet(item: $dashboardRequest) { request in
            TmuxSessionDashboardView(controller: request.controller)
                .themedSheet(
                    themeColors: sheetThemeColors,
                    accentColor: sheetAccentColor,
                    colorScheme: sheetColorScheme
                )
        }
        .onChange(of: collapsedGateways) { _, newValue in
            let known = Set(tabsModel.tabs.compactMap { tab -> UUID? in
                if tab.isTmuxGateway || tab.isTmuxWindow {
                    return TmuxTabBadgeResolver.ownerID(for: tab)
                }
                return TmuxTabBadgeResolver.herdrOwnerID(for: tab) ?? TabsModel.herdrCoreOwnerID(for: tab) ?? tab.rexGatewayUUID
            })
            TabSidebarCollapseStore.save(newValue, knownGateways: known)
        }
        .onChange(of: collapsedGroups) { previous, current in
            saveCollapsedGroups(from: previous, to: current)
        }
        .onChange(of: tabsModel.groupingInputsRevision) { _, _ in
            if !canReorderSections && draggingSectionID?.kind != .rex {
                draggingSectionID = nil
            }
        }
        .onChange(of: searchText) { _, _ in
            if !searchText.isEmpty {
                rexSessionDrag = nil
                draggingSectionID = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rexSessionDisclosureChanged)) { note in
            guard let change = note.object as? RexSessionDisclosureChange,
                  RexController.controller(forGateway: change.gateway)?.isHosted(by: tabsModel) == true else { return }
            change.apply(to: &collapsedGroups)
        }
        .onReceive(NotificationCenter.default.publisher(for: .tabSwitcherVisibilityChanged)) { note in
            guard let visible = note.userInfo?["visible"] as? Bool else { return }
            isPanelVisible = visible
        }
        .onReceive(NotificationCenter.default.publisher(for: .tabTransferDragStateChanged)) { _ in
            guard !draggedTabIDs.isEmpty,
                  TabTransferCoordinator.shared.draggedTabIDs(from: windowId) != draggedTabIDs else { return }
            clearLocalDragState()
        }
        // The dashboard sheet took first responder; reclaim it on dismiss.
        .onChange(of: dashboardRequest != nil) { wasPresented, isPresented in
            guard wasPresented, !isPresented, isPanelVisible else { return }
            requestSearchFocus()
        }
    }

    /// Menu items already fire with the sidebar focused where a menu bar exists.
    private var needsShortcutCatchers: Bool {
        !MenuShortcutState.menuRailOwnsShortcuts
    }

    /// Single-chord only: sequences collapse to their first trigger here, so
    /// `ctrl+a > t` would fire on a bare `ctrl+a`.
    @ViewBuilder
    private var sidebarShortcutCatchers: some View {
        ZStack {
            if needsShortcutCatchers,
               isPanelVisible,
               hasSingleChordBinding(for: .toggle_tab_switcher),
               let shortcut = menuShortcuts.shortcuts[.toggle_tab_switcher] {
                Button("") { onDismiss() }
                    .keyboardShortcut(shortcut)
                    .opacity(0)
                    .accessibilityHidden(true)
            }

            if needsShortcutCatchers,
               isPanelVisible,
               hasSingleChordBinding(for: .toggle_group_mode),
               let shortcut = menuShortcuts.shortcuts[.toggle_group_mode] {
                Button("") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        tabsModel.isGroupedModeEnabled.toggle()
                    }
                }
                .keyboardShortcut(shortcut)
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
    }

    private func hasSingleChordBinding(for action: KeybindAction) -> Bool {
        KeybindManager.shared.activeBindings.contains { binding in
            binding.action == action && !binding.sequence.isSequence
        }
    }

    // MARK: Header

    private var usesCompactLayout: Bool {
        #if os(visionOS)
        return false
        #else
        return horizontalSizeClass != .regular
        #endif
    }

    /// `.onDrag` has no reliable end callback; only Catalyst drops always complete.
    private var usesHiddenSourceDragPreview: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }

    /// See `TabSidebarPresentation.swift`.
    private func postDismissDragChanged(_ value: DragGesture.Value) {
        NotificationCenter.default.post(
            name: .tabSidebarDismissDragChanged,
            object: nil,
            userInfo: ["offset": max(0, value.translation.height)]
        )
    }

    /// Commits past a third of the screen or on a flick, like a native sheet.
    private func commitOrCancelDismissDrag(_ value: DragGesture.Value) {
        let dismissDistance = max(120, panelHeight * 0.3)
        if value.translation.height > dismissDistance || value.velocity.height > 1000 {
            onDismiss()
        } else {
            NotificationCenter.default.post(name: .tabSidebarDismissDragCancelled, object: nil)
        }
    }

    /// Global space, since local tracking of a moving view jitters. The overlay
    /// controller moves the hosting view so the chrome moves too.
    private func dismissDragGesture(minimumDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .onChanged { postDismissDragChanged($0) }
            .onEnded { commitOrCancelDismissDrag($0) }
    }

    private var header: some View {
        VStack(spacing: 0) {
            if usesCompactLayout && !isDocked {
                // Button-free, so a 0pt threshold tracks instantly like a sheet grabber.
                Capsule()
                    .fill(Color.primary.opacity(0.25))
                    .frame(width: 36, height: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                    .highPriorityGesture(dismissDragGesture(minimumDistance: 0))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Drag down to dismiss")
            }
            headerRow
        }
        .contentShape(Rectangle())
        // 10pt so the header's buttons still work; `.subviews` disables it when docked.
        .gesture(dismissDragGesture(minimumDistance: 10), including: isDocked ? .subviews : .all)
    }

    private func headerButton(
        _ systemImage: String,
        help: LocalizedStringKey? = nil,
        action: @escaping () -> Void
    ) -> some View {
        // The toolbar scales independently of the list and its accessories.
        let range = SidebarButtonSize.range
        let size = buttonSize.isFinite ? buttonSize : Settings.Sidebar.buttonSize.defaultValue
        let target = CGFloat(min(max(size, range.lowerBound), range.upperBound))
        // Below 28 pt, keep symbols at half the button size. Above it, grow to 18 pt.
        let standard = CGFloat(SidebarButtonSize.standard)
        let iconSize = (target <= standard ? target / 2 : 14 + (target - standard) / 4).rounded()
        let button = Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundColor(accentTint)
                // Narrows before the row can outgrow a slim docked column.
                .frame(minWidth: iconSize + 2, maxWidth: target)
                .frame(height: target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        return Group {
            if let help {
                button.help(help)
            } else {
                button
            }
        }
    }

    /// The phone panel's Close is in the side rail, so the grabber and the
    /// header's own row go; its toggles join the search row.
    private var searchRowHoldsHeader: Bool {
        usesCompactLayout && !isDocked && railActions == .all
    }

    @ViewBuilder
    private var headerToggleButtons: some View {
        headerButton(tabBarHidden ? "eye.slash" : "eye", help: "Show or hide the top tab bar") {
            NotificationCenter.default.post(name: .toggleTabBar, object: nil)
        }

        headerButton("textformat.size", help: "Text size, button size and row layout") {
            showingAppearance = true
        }
        // UIKit-presented for the reason `AnchoredUsagePopover` gives.
        .background(AnchoredUsagePopover(isPresented: $showingAppearance) {
            SidebarAppearancePopover()
        })
    }

    private var headerRow: some View {
        HStack(spacing: 4) {
            headerToggleButtons

            if canPin {
                headerButton(
                    isPinned ? "pin.fill" : "pin",
                    help: isPinned ? "Unpin the sidebar" : "Pin the sidebar to the side"
                ) {
                    onTogglePin()
                }
            }

            // Lower priority, so the buttons keep their full targets while there is room.
            Spacer(minLength: 0)
                .layoutPriority(-1)

            if showsHeaderActionButtons {
                if railActions == .none {
                    headerButton("gearshape", action: onOpenSettings)
                }

                // Vertical-tabs-only users have no tab bar band to pull down.
                headerButton("rectangle.grid.2x2", help: "Tab Exposé", action: onExposeRequested)

                if railActions == .none {
                    headerButton("plus", action: onNewTab)
                        .background {
                            if let previewAnchors {
                                TabHoverPreviewAnchor(tabID: nil, source: .sidebar, registry: previewAnchors)
                            }
                        }
                }
            }

            if railActions != .all {
                headerButton("xmark", action: onDismiss)
            }
        }
        .padding(.leading, 16)
        // List inset + row inset, to share the rows' trailing rail.
        .padding(.trailing, 16)
        // The grabber already separates the buttons from the display edge.
        .padding(.top, usesCompactLayout && !isDocked && duoLayout.extendsTerminalToVerticalEdges ? 0 : 12)
        .padding(.bottom, 4)
    }

    // MARK: Agent Summary

    /// Shown for project shells even with badges off, and while the agent
    /// inbox has unread messages. (id=agent-attention)
    private var agentSummaryBar: some View {
        SidebarAgentSummaryBar(
            metrics: metrics,
            accentTint: accentTint,
            hasProjects: hasAnyProject,
            showsAttention: attentionBadgesEnabled,
            sortIconName: agentInboxSortIcon,
            sortHelp: agentInboxSortHelp,
            sortIsActive: attentionSortActive || projectGroupingActive,
            onCycleSort: {
                // Cycles tab order -> attention -> project.
                switch agentSortRaw {
                case "priority":
                    agentSortRaw = "project"
                case "project":
                    agentSortRaw = "static"
                default:
                    agentSortRaw = attentionBadgesEnabled ? "priority" : "project"
                }
            },
            onOpenInbox: onOpenAgentInbox
        )
    }

    // MARK: Search

    private func searchField(rows: [SidebarRow], proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: metrics.searchFontSize - 1))
                .themedDetail()

            // Escape clears the filter first, then dismisses.
            SidebarSearchField(
                text: $searchText,
                placeholder: String(localized: "Filter tabs"),
                fontSize: metrics.searchFontSize,
                canFocus: isPanelVisible,
                focusRequestID: searchFocusRequestID,
                onMoveUpBegan: {
                    moveHighlight(by: -1, rows: rows, proxy: proxy)
                    arrowKeyRepeatManager.start(direction: .up) {
                        moveHighlight(by: -1, rows: rows, proxy: proxy)
                    }
                },
                onMoveUpEnded: { arrowKeyRepeatManager.stop(direction: .up) },
                onMoveDownBegan: {
                    moveHighlight(by: 1, rows: rows, proxy: proxy)
                    arrowKeyRepeatManager.start(direction: .down) {
                        moveHighlight(by: 1, rows: rows, proxy: proxy)
                    }
                },
                onMoveDownEnded: { arrowKeyRepeatManager.stop(direction: .down) },
                onEscape: {
                    arrowKeyRepeatManager.stop()
                    if !searchText.isEmpty {
                        searchText = ""
                    } else {
                        onDismiss()
                    }
                },
                onSubmit: {
                    arrowKeyRepeatManager.stop()
                    selectHighlighted(rows: rows)
                },
                onFocusChange: { focused in
                    // Async: this can fire inside `updateUIView`. FIFO keeps ordering.
                    DispatchQueue.main.async {
                        searchFieldFocused = focused
                        if focused {
                            highlightedRowID = selectedRowID(in: rows)
                        }
                    }
                }
            )
            // Fixed height so focus can't reflow the rows below.
            .frame(maxWidth: .infinity)
            .frame(height: metrics.searchFieldHeight)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: metrics.searchFontSize - 1))
                        .themedDetail()
                        .frame(
                            width: max(22, metrics.rowButtonTarget - 8),
                            height: max(22, metrics.rowButtonTarget - 8)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    tabsModel.isGroupedModeEnabled.toggle()
                }
            } label: {
                Image(systemName: tabsModel.isGroupedModeEnabled ? "square.grid.2x2.fill" : "square.grid.2x2")
                    .font(.system(size: metrics.searchFontSize - 1, weight: .medium))
                    .themedForeground(tabsModel.isGroupedModeEnabled ? accentTint : .secondary)
                    .frame(
                        width: max(22, metrics.rowButtonTarget - 8),
                        height: max(22, metrics.rowButtonTarget - 8)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
            .help("Group tabs")
        }
        // Small trailing inset keeps the last accessory on the shared rail.
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(height: metrics.searchBarHeight)
        .themedSurface(Color.primary.opacity(0.06))
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.06))
        )
        .padding(.horizontal, 12)
    }

    // MARK: Row List

    private func rowList(_ rows: [SidebarRow], gatewayOwnerIDs: [UUID]) -> some View {
        let list = ScrollView(.vertical, showsIndicators: false) {
            let outlines = metrics.outlineInset > 0 ? Self.outlines(for: rows) : [:]
            LazyVStack(spacing: metrics.rowSpacing) {
                ForEach(rows) { row in
                    rowView(row: row, rows: rows, gatewayOwnerIDs: gatewayOwnerIDs)
                        .modifier(SidebarRowOutlines(outlines: outlines[row.id] ?? [], metrics: metrics))
                        .id(row.id)
                }
            }
            // Drag preview width, since the docked column is resizable. Measured on
            // the stack; a per-row reader re-rendered the sidebar mid-gesture.
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.width
            } action: { width in
                guard width > 0, dragPreviewWidth != width else { return }
                dragPreviewWidth = width
            }
            .padding(.horizontal, metrics.listInset)
            .padding(.vertical, 6)
        }
        .onScrollPhaseChange { _, newPhase in
            let userScrolling = newPhase == .interacting || newPhase == .decelerating
            scrollActivityBox.setScrolling(userScrolling)
            if userScrolling {
                AgentAttentionCenter.shared.noteUserScrolling()
            }
        }
        .onDisappear {
            scrollActivityBox.setScrolling(false)
        }
        // A floating keyboard gives the docked column a bottom safe area, and
        // the scroll view extends into it, drawing rows over the usage footer.
        return Group {
            if isDocked { list.clipped() } else { list }
        }
        // Catches drops between rows.
        .onDrop(of: [TabTransferCoordinator.dragUTType, .text], delegate: SidebarContainerDropDelegate(
            onPerform: {
                if TabTransferCoordinator.shared.isDragFromAnotherWindow(than: windowId) {
                    return receiveCrossWindowDrop()
                }
                return completeDrag()
            }
        ))
    }

    /// The outlines around each row, outermost first. A row whose next row is
    /// nested deeper starts one, which runs to the last row nested under it.
    private static func outlines(for rows: [SidebarRow]) -> [String: [SidebarRowOutline]] {
        var result: [String: [SidebarRowOutline]] = [:]
        var open: [(level: Int, start: Int)] = []
        for (index, row) in rows.enumerated() {
            let level = row.visualIndentLevel
            let nextLevel = index + 1 < rows.count ? rows[index + 1].visualIndentLevel : 0
            if nextLevel > level { open.append((level, index)) }
            result[row.id] = open.map { SidebarRowOutline(starts: $0.start == index, ends: nextLevel <= $0.level) }
            open.removeAll { nextLevel <= $0.level }
        }
        return result
    }

    private func selectedRowID(in rows: [SidebarRow]) -> String? {
        guard let tab = tabsModel.selectedTab else { return nil }
        if let pane = tab.focusedPane,
           let row = rows.first(where: { $0.tab === tab && $0.kind == .pane(paneID: pane.uuid) }) {
            return row.id
        }
        return tab.id.uuidString
    }

    private func moveHighlight(by delta: Int, rows: [SidebarRow], proxy: ScrollViewProxy) {
        guard !rows.isEmpty else { return }
        let currentIndex = highlightedRowID.flatMap { id in rows.firstIndex(where: { $0.id == id }) }
            ?? selectedRowID(in: rows).flatMap { id in
                rows.firstIndex(where: { $0.id == id })
            }
            ?? (delta > 0 ? -1 : rows.count)
        let next = max(0, min(rows.count - 1, currentIndex + delta))
        highlightedRowID = rows[next].id
        proxy.scrollTo(rows[next].id, anchor: nil)
    }

    /// Scrolls just far enough to show a selection made elsewhere (keyboard,
    /// top bar, new tab); an already visible row stays put.
    private func revealSelection(_ id: UUID?, proxy: ScrollViewProxy) {
        let skipID = selectionRevealSkipID
        if skipID != nil { selectionRevealSkipID = nil }
        selectionRevealTask?.cancel()
        selectionRevealTask = nil
        // Docked skips isPanelVisible: any window's floating toggle posts it.
        guard let id, id != skipID,
              isDocked || isPanelVisible,
              searchText.isEmpty,
              draggingRowID == nil, draggingSectionID == nil else { return }
        let isRapid = tabsModel.isRapidTabSwitching
        let animation: Animation? = (tabAnimationsDisabled || reduceMotion || isRapid)
            ? nil
            : .spring(response: 0.3, dampingFraction: 0.85)
        // Next main-actor turn, after a just-inserted row has been laid out.
        // Unknown ids (collapsed sections) are a no-op.
        selectionRevealTask = Task { @MainActor in
            guard !Task.isCancelled, tabsModel.selectedTabID == id else { return }
            if isRapid || animation == nil {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(id.uuidString, anchor: nil)
                }
            } else {
                withAnimation(animation) {
                    proxy.scrollTo(id.uuidString, anchor: nil)
                }
            }
        }
    }

    /// Falls back to the first row, e.g. the top filter match.
    @discardableResult
    private func selectHighlighted(rows: [SidebarRow]) -> Bool {
        let validHighlight = highlightedRowID.flatMap { id in
            rows.contains(where: { $0.id == id }) ? id : nil
        }
        guard let id = validHighlight ?? rows.first?.id,
              let row = rows.first(where: { $0.id == id }) else { return false }
        highlightedRowID = id
        activateHighlightedRow(row)
        // The search field keeps first responder while the sidebar stays open.
        return true
    }

    /// Keyboard Return activation. Section headers toggle their disclosure
    /// state; pointer/touch activation keeps its existing selection behavior.
    private func activateHighlightedRow(_ row: SidebarRow) {
        switch row.kind {
        case .groupHeader(let groupID, _, _, _, _):
            toggleGroupCollapse(groupID)
        case .gatewayHeader(_, _, let ownerID):
            if row.tab.isHiddenTmuxWindow || row.tab.isHerdrCoreGateway || RexController.controller(forGateway: ownerID) != nil {
                activateRow(row)
            } else {
                toggleGatewayCollapse(ownerID)
            }
        case .herdrWorkspaceHeader(let ownerID, let workspaceId, _, _, _):
            toggleHerdrWorkspaceCollapse(ownerID: ownerID, workspaceId: workspaceId)
        default:
            activateRow(row)
        }
    }

    private func activateRow(_ row: SidebarRow) {
        switch row.kind {
        case .groupHeader(let groupID, _, _, _, _):
            activateGroup(groupID)
        case .hiddenHeader(let ownerID, _, _):
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                if expandedHiddenGroups.contains(ownerID) {
                    expandedHiddenGroups.remove(ownerID)
                } else {
                    expandedHiddenGroups.insert(ownerID)
                }
            }
        case .hiddenWindowRow:
            showHiddenWindow(row.tab)
        case .herdrWorkspaceHeader(let ownerID, let workspaceId, _, _, _):
            toggleHerdrWorkspaceCollapse(ownerID: ownerID, workspaceId: workspaceId)
        case .gatewayHeader(_, _, let ownerID):
            // Reveal before selecting. The sidebar's normal callbacks handle
            // auto-hide, keyboard ownership and focus inside a split tab.
            if let gateway = row.tab.serverGateway, row.tab.hostModel !== tabsModel || row.tab.isRexStatusCopy {
                gateway.showStatusTab()
                // The normal path from here, so the switcher closes.
                if let copy = tabsModel.selectedTab, copy.isRexStatusCopy { onSelectTab(copy.id) }
            } else if let gateway = row.tab.serverGateway, gateway.gatewayUUID == ownerID {
                gateway.revealGatewayTab()
                if row.tab.splitTree.count > 1 {
                    onSelectPane(row.tab.id, ownerID)
                } else {
                    onSelectTab(row.tab.id)
                }
            } else if row.tab.isHiddenTmuxWindow {
                showHiddenGateway(row.tab)
            } else {
                onSelectTab(row.tab.id)
            }
        case .projectHeader(let key, _, _, let collapsed, _):
            // Keyboard only; the header handles its own taps.
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                if collapsed {
                    collapsedProjects.remove(key)
                } else {
                    collapsedProjects.insert(key)
                }
            }
        case .pane(let paneID):
            selectionRevealSkipID = row.tab.id
            onSelectPane(row.tab.id, paneID)
        case .herdrCoreTerminal(let ownerID, let address):
            // The normal selection path, so the switcher closes as for any tab.
            if let tabID = HerdrCoreController.controller(forGateway: ownerID)?.open(address) {
                onSelectTab(tabID)
            }
        case .flat, .windowRow:
            onSelectTab(row.tab.id)
        }
    }

    private func saveCollapsedGroups(from previous: Set<String>, to current: Set<String>) {
        // Another window may have saved a change since this sidebar opened.
        // Merge only our edits and prune groups absent from every live window.
        let others = TerminalWindowRegistry.allTabsModels().filter { $0 !== tabsModel }
        var known = Set<String>()
        for model in [tabsModel] + others {
            known.formUnion(model.availableGroups.map { $0.id.rawValue })
            for tab in model.tabs where tab.isHerdrWindow {
                guard let ownerID = tab.owningGatewayTerminalUUID, let workspaceId = tab.herdrWorkspaceId else { continue }
                known.insert(Self.herdrWorkspaceCollapseKey(ownerID: ownerID, workspaceId: workspaceId))
            }
        }
        // A Herdr space can have no terminal open as a tab.
        for controller in HerdrCoreController.all {
            for space in controller.outline.spaces {
                known.insert(Self.herdrWorkspaceCollapseKey(ownerID: controller.gatewayUUID, workspaceId: space.id))
            }
        }
        // An attached Rex session can temporarily have no tab.
        for controller in RexController.all {
            for id in controller.attachedSessionIDs {
                known.insert(TabGroupID.rex(ownerID: controller.gatewayUUID, sessionID: id).rawValue)
            }
        }
        TabSidebarGroupCollapseStore.update { saved in
            saved.subtract(previous.subtracting(current))
            saved.formUnion(current.subtracting(previous))
            saved.formIntersection(known)
        }
    }

    private func toggleGroupCollapse(_ groupID: TabGroupID) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            if collapsedGroups.contains(groupID.rawValue) {
                collapsedGroups.remove(groupID.rawValue)
            } else {
                collapsedGroups.insert(groupID.rawValue)
            }
        }
    }

    private static func herdrWorkspaceCollapseKey(ownerID: UUID, workspaceId: String) -> String {
        "herdr-ws:\(ownerID.uuidString.lowercased())/\(workspaceId)"
    }

    private func toggleHerdrWorkspaceCollapse(ownerID: UUID, workspaceId: String) {
        let key = Self.herdrWorkspaceCollapseKey(ownerID: ownerID, workspaceId: workspaceId)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            if collapsedGroups.contains(key) {
                collapsedGroups.remove(key)
            } else {
                collapsedGroups.insert(key)
            }
        }
    }

    private func toggleGatewayCollapse(_ ownerID: UUID) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            if collapsedGateways.contains(ownerID) {
                collapsedGateways.remove(ownerID)
            } else {
                collapsedGateways.insert(ownerID)
            }
        }
    }

    private func activateGroup(_ groupID: TabGroupID) {
        let targetID = firstVisibleTabID(inGroup: groupID)
        if let targetID {
            onSelectTab(targetID)
        } else {
            tabsModel.activeGroupID = groupID
        }
    }

    private func firstVisibleTabID(inGroup groupID: TabGroupID) -> UUID? {
        guard let group = tabsModel.availableGroups.first(where: { $0.id == groupID }) else { return nil }
        return group.tabIDs.first { id in
            guard let tab = tabsModel.tab(withID: id) else { return false }
            return !tab.isHiddenTmuxWindow
        }
    }

    private func showHiddenWindow(_ tab: TabModel) {
        guard let windowId = tab.tmuxWindowId,
              let controller = tmuxController(tab) else { return }
        controller.showWindow(windowId: windowId, andSelect: true)
    }

    /// Via the controller, since onSelectTab never unhides; without one, clear
    /// the flag so the tab can't become unreachable. (id=tmux-hidden-gateway)
    private func showHiddenGateway(_ tab: TabModel) {
        if let controller = tmuxController(tab) {
            controller.showGatewayTab(andSelect: true)
        } else if tab.isHerdrGateway, let controller = HerdrController.controller(forAnyTab: tab) {
            controller.showGatewayTab()
        } else {
            tab.isHiddenTmuxWindow = false
            onSelectTab(tab.id)
        }
    }

    /// Keeps arrow-key navigation alive. No-op without a hardware keyboard,
    /// where it would pop the software keyboard.
    private func requestSearchFocus() {
        guard KeyboardTracker.shared.isHardwareKeyboard else { return }
        searchFocusRequestID += 1
    }

    /// Parent-supplied inputs only; children read live state. Omits flatIndex
    /// because row actions address tabs by identity.
    private struct SidebarMenuRowIdentity<Presentation: Equatable>: Equatable {
        let tab: ObjectIdentifier
        let kind: RowKind
        let tabsModel: ObjectIdentifier
        let windowId: String
        let isDocked: Bool
        let staysOpenOnSelect: Bool
        let tmuxDialogs: ObjectIdentifier
        let herdrDialogs: ObjectIdentifier
        let presentation: Presentation
    }

    private func menuRowIdentity<Presentation: Equatable>(
        for row: SidebarRow,
        presentation: Presentation
    ) -> SidebarMenuRowIdentity<Presentation> {
        SidebarMenuRowIdentity(
            tab: ObjectIdentifier(row.tab),
            kind: row.kind,
            tabsModel: ObjectIdentifier(tabsModel),
            windowId: windowId,
            isDocked: isDocked,
            staysOpenOnSelect: staysOpenOnSelect,
            tmuxDialogs: ObjectIdentifier(tmuxDialogs),
            herdrDialogs: ObjectIdentifier(herdrDialogs),
            presentation: presentation
        )
    }

    /// Header inputs not already carried by RowKind.
    private struct SidebarHeaderMenuPresentation: Equatable {
        let indentLevel: Int
        let isHighlighted: Bool
        let metrics: SidebarMetrics
        let accentTint: Color
    }

    @ViewBuilder
    private func rowView(row: SidebarRow, rows: [SidebarRow], gatewayOwnerIDs: [UUID]) -> some View {
        let isDraggingTab = draggingRowID == row.tab.id && row.isDraggable
        let isDraggingSection = draggingSectionID != nil && row.sectionID == draggingSectionID
        let isDragging = isDraggingTab || isDraggingSection
        let hidesSourceDuringDrag = usesHiddenSourceDragPreview
        // Only while the sidebar owns the keyboard, or docked shows two highlights.
        let isHighlighted = highlightedRowID == row.id
            && KeyboardTracker.shared.isHardwareKeyboard
            && searchFieldFocused

        Group {
            switch row.kind {
            case .groupHeader(let groupID, let title, let count, let isActive, let collapsed):
                TabContextMenuRow(
                    identity: menuRowIdentity(for: row, presentation: SidebarHeaderMenuPresentation(
                        indentLevel: row.visualIndentLevel,
                        isHighlighted: isHighlighted,
                        metrics: metrics,
                        accentTint: accentTint
                    ))
                ) {
                    groupHeaderRow(
                        row: row,
                        groupID: groupID,
                        title: title,
                        count: count,
                        isActive: isActive,
                        collapsed: collapsed,
                        isHighlighted: isHighlighted
                    )
                } menu: {
                    moveGroupToWindowItems(for: groupID)
                    rexGroupHeaderMenu(for: groupID)
                }
                .equatable()
            case .gatewayHeader(let collapsed, let windowCount, let ownerID):
                let header = gatewayHeaderRow(
                    row: row,
                    isHighlighted: isHighlighted,
                    collapsed: collapsed,
                    windowCount: windowCount,
                    ownerID: ownerID,
                    gatewayOwnerIDs: gatewayOwnerIDs
                )
                TabContextMenuRow(identity: menuRowIdentity(for: row, presentation: header)) {
                    header
                } menu: {
                    if let controller = RexController.controller(forGateway: ownerID) {
                        RexServerMenuItems(controller: controller) { placementItems(for: row.tab) }
                    } else if row.tab.isHerdrCoreGateway {
                        flatRowMenu(for: row.tab)
                    } else if row.tab.isHerdrGateway {
                        herdrGatewayHeaderMenu(for: row.tab)
                    } else {
                        gatewayHeaderMenu(for: row.tab)
                    }
                }
                .equatable()
            case .herdrWorkspaceHeader(let ownerID, let workspaceID, let title, let count, let collapsed):
                TabContextMenuRow(
                    identity: menuRowIdentity(for: row, presentation: SidebarHeaderMenuPresentation(
                        indentLevel: row.visualIndentLevel,
                        isHighlighted: isHighlighted,
                        metrics: metrics,
                        accentTint: accentTint
                    ))
                ) {
                    herdrWorkspaceHeaderRow(
                        row: row,
                        title: title,
                        count: count,
                        collapsed: collapsed,
                        isHighlighted: isHighlighted
                    )
                } menu: {
                    if let controller = HerdrController.controller(forGateway: ownerID) {
                        HerdrWorkspaceMenuItems(controller: controller, workspaceID: workspaceID, onAction: { herdrDialogs.showWorkspaces(controller, action: $0) })
                    } else if let controller = HerdrCoreController.controller(forGateway: ownerID) {
                        HerdrCoreNewTerminalButton(controller: controller, target: controller.launchTarget(in: workspaceID))
                    }
                }
                .equatable()
            case .herdrCoreTerminal(let ownerID, let address):
                herdrCoreTerminalRow(
                    row: row, ownerID: ownerID, address: address, isHighlighted: isHighlighted
                )
            case .hiddenHeader(let ownerID, let count, let expanded):
                hiddenGroupHeaderRow(
                    isHighlighted: isHighlighted,
                    indentLevel: row.visualIndentLevel,
                    ownerID: ownerID,
                    count: count,
                    expanded: expanded
                )
            case .projectHeader(let key, let title, let count, let collapsed, let rollup):
                projectHeaderRow(
                    key: key,
                    title: title,
                    count: count,
                    collapsed: collapsed,
                    rollup: rollup,
                    isHighlighted: isHighlighted
                )
            case .pane(let paneID):
                let item = SidebarPaneRowItem(
                    tab: row.tab,
                    paneID: paneID,
                    onHoverChange: onTabHover.map { hover in { hover(row.tab.id, .sidebarPane(paneID), $0) } },
                    previewAnchors: previewAnchors,
                    attentionBadgesEnabled: attentionBadgesEnabled,
                    programIconsEnabled: programIconsEnabled,
                    isHiddenKind: row.isHiddenKind,
                    isHighlighted: isHighlighted,
                    indentLevel: row.visualIndentLevel,
                    metrics: metrics,
                    accentTint: accentTint
                )
                TabContextMenuRow(identity: menuRowIdentity(for: row, presentation: item)) {
                    item
                } menu: {
                    paneRowMenu(for: row.tab, paneID: paneID)
                }
                .equatable()
                .onTapGesture {
                    highlightedRowID = row.id
                    activateRow(row)
                    if staysOpenOnSelect && !isDocked {
                        requestSearchFocus()
                    }
                }
            case .flat, .windowRow, .hiddenWindowRow:
                let item = SidebarTabRowItem(
                    tab: row.tab,
                    tmuxBadge: TmuxTabBadgeResolver.badge(for: row.tab, gatewayOwnerIDs: gatewayOwnerIDs),
                    attentionBadgesEnabled: attentionBadgesEnabled,
                    programIconsEnabled: programIconsEnabled,
                    isHiddenKind: row.isHiddenKind,
                    isHighlighted: isHighlighted,
                    indentLevel: row.visualIndentLevel,
                    shortcutHint: shortcutHint(for: row),
                    metrics: metrics,
                    accentTint: accentTint,
                    onClose: { onCloseTab(row.tab.id) },
                    onHoverChange: onTabHover.map { hover in { hover(row.tab.id, .sidebar, $0) } },
                    previewAnchors: previewAnchors
                )
                TabContextMenuRow(identity: menuRowIdentity(for: row, presentation: item)) {
                    item
                } menu: {
                    switch row.kind {
                    case .windowRow:
                        windowRowMenu(for: row.tab)
                    case .hiddenWindowRow:
                        hiddenWindowRowMenu(for: row.tab)
                    default:
                        flatRowMenu(for: row.tab)
                    }
                }
                .equatable()
                .opacity(row.isHiddenKind ? 0.55 : 1)
                .onTapGesture {
                    highlightedRowID = row.id
                    activateRow(row)
                    // Not when the tap dismisses the panel, nor docked, where the
                    // terminal should get focus.
                    if staysOpenOnSelect && !isDocked {
                        requestSearchFocus()
                    }
                }
            }
        }
        .opacity(isDragging && hidesSourceDuringDrag ? 0 : 1)
        .overlay {
            if isDragging && hidesSourceDuringDrag {
                draggingSourcePlaceholder
            }
        }
        .accessibilityHidden(isDragging && hidesSourceDuringDrag)
        .modifier(SidebarRowDragModifier(
            isDraggable: rowIsDraggable(row),
            usesCustomPreview: hidesSourceDuringDrag,
            onDragStarted: {
                rexSessionDrag = nil
                if let projectID = draggableProjectSectionID(for: row) {
                    tabsModel.draggingProjectGroupID = projectID
                    draggingSectionID = nil
                    draggingRowID = nil
                    dragAssignedGroup = false
                    scheduleDragStateExpiration(rowID: nil, sectionID: projectID.rawValue)
                    return beginDrag(
                        of: tabsModel.projectSections.first { $0.id == projectID }?.tabIDs ?? [], isSection: true)
                }
                if let sectionID = draggableSectionID(for: row) {
                    if case .groupHeader = row.kind, sectionID.kind == .rex, let session = row.tab.rexSessionId,
                       let controller = RexController.controller(forTab: row.tab) {
                        let ids = rexSessionsWithTabs(controller)
                        rexSessionDrag = RexSessionDrag(owner: controller.gatewayUUID, source: session,
                                                        original: ids, preview: ids)
                    }
                    draggingSectionID = sectionID
                    draggingRowID = nil
                    dragAssignedGroup = false
                    scheduleDragStateExpiration(rowID: nil, sectionID: sectionID.rawValue)
                    return beginDrag(of: sectionTabIDs(sectionID, for: row), isSection: true)
                }
                draggingRowID = row.tab.id
                draggingSectionID = nil
                dragAssignedGroup = false
                scheduleDragStateExpiration(rowID: row.tab.id, sectionID: nil)
                return beginDrag(of: [row.tab.id], isSection: false)
            },
            dropDelegate: SidebarRowDropDelegate(
                targetRowID: row.id,
                onEntered: { targetRowID in
                    handleDragEntered(targetRowID: targetRowID, rows: rows)
                },
                onPerform: {
                    if TabTransferCoordinator.shared.isDragFromAnotherWindow(than: windowId) {
                        let group = tabsModel.isGroupedModeEnabled ? containingSectionID(for: row) : nil
                        return TabTransferCoordinator.shared.receiveActiveDrag(
                            in: windowId,
                            insertionIndex: row.flatIndex,
                            groupOverride: group,
                            isDestinationWindowFocused: true
                        )
                    }
                    return completeDrag(onto: row)
                }
            ),
            dragPreview: {
                dragPreview(for: row, gatewayOwnerIDs: gatewayOwnerIDs)
            }
        ))
    }

    private func beginDrag(of tabIDs: [UUID], isSection: Bool) -> NSItemProvider {
        let tabIDs = isSection ? tabIDs.filter { tabsModel.tab(withID: $0)?.isRexStatusCopy != true } : tabIDs
        draggedTabIDs = tabIDs
        return TabTransferCoordinator.shared.beginDrag(
            sourceWindowId: windowId, tabIDs: tabIDs, isSection: isSection)
    }

    /// An ungrouped server's one header stands for all its tabs.
    private func sectionTabIDs(_ section: TabGroupID, for row: SidebarRow) -> [UUID] {
        if section.kind == .rex, case .gatewayHeader(_, _, let owner) = row.kind {
            return tabsModel.serverFamilyTabIDs(ownerID: owner)
        }
        return movableTabIDs(ofGroup: section)
    }

    /// The gateway's tab shows with the session visited last, but stays while
    /// other sessions of its server do.
    private func movableTabIDs(ofGroup groupID: TabGroupID) -> [UUID] {
        let tabIDs = (tabsModel.availableGroups.first { $0.id == groupID }?.tabIDs ?? [])
            .filter { tabsModel.tab(withID: $0)?.isRexStatusCopy != true }
        guard groupID.kind == .rex,
              let gateway = tabIDs.lazy.compactMap(tabsModel.tab(withID:)).first(where: { !$0.isRexWindow }),
              tabsModel.tabs.contains(where: {
                  $0.isRexWindow && $0.rexGatewayUUID == gateway.rexGatewayUUID && !tabIDs.contains($0.id)
              }) else { return tabIDs }
        return tabIDs.filter { $0 != gateway.id }
    }

    private func cancelDragStateExpiration() {
        // Invalidate an already-resumed task as well as cancelling its sleep.
        dragStateGeneration &+= 1
        dragStateExpirationTask?.cancel()
        dragStateExpirationTask = nil
    }

    private func clearLocalDragState() {
        cancelDragStateExpiration()
        draggedTabIDs = []
        rexSessionDrag = nil
        draggingRowID = nil
        draggingSectionID = nil
        tabsModel.draggingProjectGroupID = nil
        dragAssignedGroup = false
    }

    private func scheduleDragStateExpiration(rowID: UUID?, sectionID: String?) {
        // No reliable cancel callback, so expire with TabTransferCoordinator's
        // lifetime. Not refreshed on movement; a stationary drag is valid.
        cancelDragStateExpiration()
        let generation = dragStateGeneration
        dragStateExpirationTask = Task { @MainActor in
            do {
                try await Task.sleep(for: TabTransferCoordinator.activeDragExpiration)
            } catch {
                return
            }
            guard dragStateGeneration == generation else { return }
            dragStateExpirationTask = nil
            if let rowID, draggingRowID == rowID {
                draggingRowID = nil
                dragAssignedGroup = false
            }
            if let sectionID, draggingSectionID?.rawValue == sectionID {
                rexSessionDrag = nil
                draggingSectionID = nil
                dragAssignedGroup = false
            }
            if let sectionID, tabsModel.draggingProjectGroupID?.rawValue == sectionID {
                tabsModel.draggingProjectGroupID = nil
                dragAssignedGroup = false
            }
        }
    }

    private var draggingSourcePlaceholder: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(draggingSourcePlaceholderFill)
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(draggingSourcePlaceholderStroke, lineWidth: 1)
            }
    }

    private var draggingSourcePlaceholderFill: Color {
        if sheetThemeColors != nil {
            return accentTint.opacity(0.07)
        }
        return Color.primary.opacity(0.035)
    }

    private var draggingSourcePlaceholderStroke: Color {
        if sheetThemeColors != nil {
            return accentTint.opacity(0.18)
        }
        return Color.primary.opacity(0.08)
    }

    private var dragPreviewBackgroundFill: Color {
        sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemBackground)
    }

    @ViewBuilder
    /// Same `SidebarTabRowItem` as the live row; no `.equatable()` for a one-off render.
    private func dragPreview(for row: SidebarRow, gatewayOwnerIDs: [UUID]) -> some View {
        Group {
            switch row.kind {
            case .groupHeader(let groupID, let title, let count, let isActive, let collapsed):
                groupHeaderRow(
                    row: row,
                    groupID: groupID,
                    title: title,
                    count: count,
                    isActive: isActive,
                    collapsed: collapsed,
                    isHighlighted: false
                )
            case .gatewayHeader(let collapsed, let windowCount, let ownerID):
                gatewayHeaderRow(
                    row: row,
                    isHighlighted: false,
                    collapsed: collapsed,
                    windowCount: windowCount,
                    ownerID: ownerID,
                    gatewayOwnerIDs: gatewayOwnerIDs
                )
            case .flat, .windowRow, .hiddenWindowRow:
                SidebarTabRowItem(
                    tab: row.tab,
                    tmuxBadge: TmuxTabBadgeResolver.badge(for: row.tab, gatewayOwnerIDs: gatewayOwnerIDs),
                    attentionBadgesEnabled: attentionBadgesEnabled,
                    programIconsEnabled: programIconsEnabled,
                    isHiddenKind: row.isHiddenKind,
                    isHighlighted: false,
                    indentLevel: row.visualIndentLevel,
                    shortcutHint: shortcutHint(for: row),
                    metrics: metrics,
                    accentTint: accentTint,
                    onClose: {}
                )
            case .pane, .hiddenHeader, .projectHeader, .herdrWorkspaceHeader, .herdrCoreTerminal:
                EmptyView()
            }
        }
        .frame(width: dragPreviewWidth)
        .background(dragPreviewBackgroundFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .optionalColorSchemeEnvironment(sheetColorScheme)
    }

    private func receiveCrossWindowDrop() -> Bool {
        let insertionIndex: Int? = tabsModel.selectedTabID.flatMap { tabsModel.index(of: $0) }.map { $0 + 1 }
        let groupOverride = tabsModel.isGroupedModeEnabled ? tabsModel.activeGroupID : nil
        return TabTransferCoordinator.shared.receiveActiveDrag(
            in: windowId,
            insertionIndex: insertionIndex,
            groupOverride: groupOverride,
            isDestinationWindowFocused: true
        )
    }

    private func draggableSectionID(for row: SidebarRow) -> TabGroupID? {
        guard let section = row.sectionID else { return nil }
        if section.kind == .rex {
            if case .groupHeader = row.kind {
                guard let controller = RexController.controller(forTab: row.tab),
                      controller.isActive, controller.pendingSessionOrder == nil else { return nil }
                return section
            }
            if !tabsModel.isGroupedModeEnabled {
                return attentionSortActive && attentionBadgesEnabled ? nil : section
            }
        }
        return canReorderSections ? section : nil
    }

    private func draggableProjectSectionID(for row: SidebarRow) -> ProjectGroupID? {
        guard projectGroupingActive,
              case .projectHeader(let key, _, _, _, _) = row.kind else { return nil }
        return tabsModel.projectSections.first(where: { $0.id.rawValue == key })?.id
    }

    private func rowIsDraggable(_ row: SidebarRow) -> Bool {
        guard searchText.isEmpty else { return false }
        // Sorted rows are out of model order, so only section headers drag.
        if projectGroupingActive {
            switch row.kind {
            case .projectHeader, .windowRow:
                return true
            case .flat:
                return row.isDraggable
            case .groupHeader, .gatewayHeader, .pane, .hiddenHeader,
                    .hiddenWindowRow, .herdrWorkspaceHeader, .herdrCoreTerminal:
                return false
            }
        }
        if attentionSortActive && attentionBadgesEnabled {
            return draggableSectionID(for: row) != nil
        }
        return row.isDraggable || draggableSectionID(for: row) != nil
    }

    // MARK: Context Menus

    @ViewBuilder
    private func sidebarMoveMenu(tab: TabModel, pane: SplitPaneView) -> some View {
        let _ = tab.paneMove.menuRevision
        if let controller = RexController.controller(forTab: tab),
           let merge = RexTabMerge(tab: tab, controller: controller) {
            merge.tabMenu
        } else {
            let choices = paneTabMove(tab).sidebarDestinations(for: pane)
            if choices.newTab || !choices.tabs.isEmpty {
                Menu("Move Pane to Tab", systemImage: "rectangle.on.rectangle") {
                    if choices.newTab {
                        Button("New Tab", systemImage: "plus.square") {
                            onPaneAction(tab, pane, .move(.newTab))
                        }
                        if !choices.tabs.isEmpty { Divider() }
                    }
                    ForEach(choices.tabs) { choice in
                        Button(choice.title) { onPaneAction(tab, pane, .move(.tab(choice.id))) }
                    }
                }
            }
        }
        if let root = tab.splitTree.root, root.contains(pane) {
            let panes = root.leaves()
            let targets = panes.filter { PaneMoveEligibility.allows(pane, $0) }
            if !targets.isEmpty {
                Menu("Rearrange Pane", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
                    ForEach(targets, id: \.uuid) { target in
                        if targets.count == 1 {
                            rearrangeActions(tab: tab, pane: pane, target: target)
                        } else {
                            let index = (panes.firstIndex(of: target) ?? 0) + 1
                            let name = FloatingPanes.title(of: target) ?? String(localized: "Pane")
                            Menu("\(index)  ·  \(name)") {
                                rearrangeActions(tab: tab, pane: pane, target: target)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rearrangeActions(tab: TabModel, pane: SplitPaneView, target: SplitPaneView) -> some View {
        let swapOnly = PaneMoveEligibility.kind(pane, target) == .swapOnly
        ForEach(PaneDropZone.allCases, id: \.self) { zone in
            if !swapOnly || zone == .swap {
                Button(zone.title, systemImage: zone.symbol) {
                    onPaneAction(tab, pane, .rearrange(target, zone))
                }
            }
        }
    }

    private func renamePane(_ pane: SplitPaneView) {
        guard let id = pane.containingTabID, let tab = tabsModel.tab(withID: id),
              tab.splitTree.contains(pane) else { return }
        let name = paneName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let terminal = pane.asTerminal {
            if terminal.isRexPane {
                RexController.controller(for: terminal)?.requestRenamePane(terminal, to: name)
            } else if terminal.isTmuxPane {
                terminal.requestTmuxRenamePane(title: name)
            } else {
                terminal.userOverrideTitle = name.isEmpty ? nil : name
            }
        } else if let connection = pane as? any ConnectionPane {
            connection.userOverrideTitle = name.isEmpty ? nil : name
        }
    }

    @ViewBuilder
    private func paneRowMenu(for tab: TabModel, paneID: UUID) -> some View {
        if let pane = tab.splitTree.first(where: { $0.uuid == paneID }) {
            Button("Focus Pane", systemImage: "scope") { onPaneAction(tab, pane, .focus) }
            if !tab.isHerdrCoreWindow && !tab.herdrIsControlledElsewhere && !tab.paneMove.isPending {
                Button("Rename Pane…", systemImage: "pencil") {
                    if let binding = pane.asTerminal?.herdrPaneBinding,
                       let controller = HerdrController.controller(forGateway: binding.gatewayUUID) {
                        herdrDialogs.showWorkspaces(controller, action: .init(kind: .renamePane, targetID: binding.paneId))
                    } else {
                        paneName = pane.presentation.title
                        renameTarget = pane
                    }
                }
                Button("Split Right", systemImage: "rectangle.righthalf.inset.filled") {
                    onPaneAction(tab, pane, .split(.right))
                }
                Button("Split Down", systemImage: "rectangle.bottomhalf.inset.filled") {
                    onPaneAction(tab, pane, .split(.down))
                }
                let tree = tab.splitTree
                if tabsModel.fullScreenPaneID == nil, PaneTabMove.available(tab) {
                    sidebarMoveMenu(tab: tab, pane: pane)
                }
                if tree.isSplit, tree.root?.contains(pane) == true,
                   !tab.isMultiplexerWindow || pane.asTerminal != nil {
                    if tree.zoomed == nil {
                        Button("Zoom Pane", systemImage: "arrow.up.left.and.arrow.down.right") {
                            onPaneAction(tab, pane, .zoom(true))
                        }
                    } else if tree.zoomed?.contains(pane) == true {
                        Button("Unzoom Pane", systemImage: "arrow.down.right.and.arrow.up.left") {
                            onPaneAction(tab, pane, .zoom(false))
                        }
                    }
                }
                if let controller = FloatingPanes.controller(forTab: tab) {
                    FloatingPanesMenu(tab: tab, controller: controller, targetPane: pane)
                }
                Divider()
                Button("Close Pane", systemImage: "xmark", role: .destructive) {
                    onPaneAction(tab, pane, .close)
                }
            }
        }
    }

    @ViewBuilder
    private func connectionInfoItem(for tab: TabModel) -> some View {
        Button {
            onShowConnectionInfo(tab)
        } label: {
            Label("Connection Info", systemImage: "info.circle")
        }
        .disabled(tab.connectionInfo == nil)
    }

    @ViewBuilder
    private func connectionAddressCopyItems(for tab: TabModel) -> some View {
        if let info = tab.connectionInfo,
           HostAddressCopyActions.hasActions(
               hostname: info.copyableHostname,
               ipAddress: info.copyableIPAddress
           ) {
            HostAddressCopyActions(
                hostname: info.copyableHostname,
                ipAddress: info.copyableIPAddress
            )
            Divider()
        }
    }

    @ViewBuilder
    private func transferAndThemeItems(for tab: TabModel) -> some View {
        if canTransferToNearby(tab) {
            Button {
                onTransferToNearby(tab)
            } label: {
                Label("Transfer to Nearby Device", systemImage: "ipad.and.arrow.forward")
            }
        }
        if tabHasThemeOverride(tab.id) {
            Divider()
            Button {
                onClearThemeOverride(tab.id)
            } label: {
                Label("Clear Theme Override", systemImage: "paintbrush")
            }
        }
    }

    private func placementItems(for tab: TabModel) -> some View {
        PlacementMenuItems(tab: tab, tabsModel: tabsModel, windowId: windowId, onMoveToNewWindow: onMoveTabsToNewWindow)
    }

    /// Single-tab groups already have the per-tab item.
    @ViewBuilder
    private func moveGroupToWindowItems(for groupID: TabGroupID) -> some View {
        let tabIDs = movableTabIDs(ofGroup: groupID)
        if tabIDs.count > 1 {
            MoveToWindowMenu(title: "Move Group to Window", tabIDs: tabIDs, windowId: windowId) {
                onMoveTabsToNewWindow(tabIDs)
            }
        }
    }

    /// Presents from a sidebar-local sheet, since this is an embedded hosting controller.
    private func showTmuxSessionsLocally(_ tab: TabModel) {
        guard let controller = tmuxController(tab) else { return }
        dashboardRequest = TmuxDashboardRequest(controller: controller)
    }

    private func groupHeaderRow(
        row: SidebarRow,
        groupID: TabGroupID,
        title: String,
        count: Int,
        isActive: Bool,
        collapsed: Bool,
        isHighlighted: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                toggleGroupCollapse(groupID)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: metrics.rowIconSize - 1, weight: .semibold))
                    .themedDetail()
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            TabGroupHeaderIcon(
                groupID: groupID,
                fallbackSystemImage: groupIcon(for: groupID),
                size: metrics.rowIconSize,
                tint: isActive ? accentTint : .secondary
            )

            Text(title)
                .font(.system(size: metrics.subtitleSize + 2, weight: .semibold))
                .themedForeground(isActive ? .primary : .secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text("\(count)")
                .font(.system(size: metrics.hintSize, weight: .medium, design: .monospaced))
                .themedDetail(tertiary: true)
                .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
        }
        // A Rex session's header sits under its server's.
        .padding(.leading, 10 + CGFloat(row.indentLevel) * metrics.indentStep)
        .padding(.trailing, 8)
        .frame(height: metrics.sectionHeaderHeight(inset: 10))
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? accentTint.opacity(0.22) : (isActive ? accentTint.opacity(0.10) : Color.primary.opacity(0.04)))
        )
        .onTapGesture {
            highlightedRowID = row.id
            activateGroup(groupID)
        }
    }

    private func groupIcon(for groupID: TabGroupID) -> String {
        switch groupID.kind {
        case .local: return "terminal"
        case .browser: return "globe"
        case .remoteHost, .remoteDomain, .remoteNetwork: return "network"
        case .tmux: return "rectangle.stack"
        case .herdr: return MultiplexerType.herdr.iconName
        case .herdrCore: return "server.rack"
        case .rex: return "rectangle.split.2x1"
        case .other: return "square.stack.3d.up"
        }
    }

    @ViewBuilder
    private func groupOverrideMenuItem(for tab: TabModel) -> some View {
        if tabsModel.isGroupedModeEnabled,
           tabsModel.tabGroupOverrides[tab.id] != nil {
            Button {
                tabsModel.clearGroupOverride(for: tab.id)
            } label: {
                Label("Move to Automatic Group", systemImage: "arrow.uturn.left")
            }
        }
    }

    /// A server always has the same disclosure, title, transport, count,
    /// dashboard and close controls, in both flat and grouped sidebars.
    private func serverHeaderRow(
        row: SidebarRow, controller: any ServerGateway, familyID: TabGroupID,
        scope: String?, isHighlighted: Bool, collapsed: Bool, windowCount: Int,
        newWindow: @escaping () -> Void
    ) -> SidebarGatewayHeaderItem {
        let tabs = windowCount == 1 ? String(localized: "1 tab") : String(localized: "\(windowCount) tabs")
        let active = tabsModel.selectedTab?.serverGateway?.gatewayUUID == controller.gatewayUUID
        return SidebarGatewayHeaderItem(
            tab: row.tab,
            tabsModel: tabsModel,
            familyID: familyID,
            isHiddenKind: false,
            tmuxBadge: nil,
            naming: GatewayNaming(machine: controller.serverName, isLocal: false),
            collapsed: collapsed,
            windowCount: windowCount,
            shortcutHint: shortcutHint(for: row),
            isHighlighted: isHighlighted,
            indentLevel: row.indentLevel,
            metrics: metrics,
            accentTint: accentTint,
            showsDashboard: true,
            showsWindowButtons: !usesCompactLayout,
            detailOverride: TabOrderRules.scopeTitle(components: [controller.kindLabel, scope, tabs], fallback: ""),
            compactDetail: TabOrderRules.scopeTitle(components: [controller.kindLabel, tabs], fallback: ""),
            isActiveOverride: active,
            leadingSymbol: controller.gatewaySymbol,
            dimsWhenHidden: false,
            newWindowHelp: "New \(controller.productName) tab",
            dashboardHelp: controller.dashboardTitle,
            isDocked: isDocked,
            staysOpenOnSelect: staysOpenOnSelect,
            onToggleCollapse: { toggleGatewayCollapse(controller.gatewayUUID) },
            onNewWindow: newWindow,
            onShowDashboard: { activateRow(row) },
            onClose: {
                let isHome = row.tab.hostModel === tabsModel && !row.tab.isRexStatusCopy
                isHome ? onCloseTab(row.tab.id) : controller.disconnect()
            },
            onTap: {
                highlightedRowID = row.id
                activateRow(row)
            }
        )
    }

    /// A window tab of the Rex session a group shows, to act on the session.
    private func rexGroupTab(_ groupID: TabGroupID) -> TabModel? {
        guard groupID.kind == .rex else { return nil }
        return tabsModel.tabs.first { tab in
            guard tab.isRexWindow, let ownerID = tab.rexGatewayUUID, let sessionID = tab.rexSessionId else { return false }
            return TabGroupID.rex(ownerID: ownerID, sessionID: sessionID) == groupID
        }
    }

    /// A Rex session's group header acts on the session, not on a tab.
    @ViewBuilder
    private func rexGroupHeaderMenu(for groupID: TabGroupID) -> some View {
        if let tab = rexGroupTab(groupID) {
            RexSessionMenuItems(tab: tab)
        }
    }

    @ViewBuilder
    private func flatRowMenu(for tab: TabModel) -> some View {
        connectionAddressCopyItems(for: tab)
        connectionInfoItem(for: tab)
        HerdrTabMenuItems(tab: tab, dialogs: herdrDialogs)
        ServerTabMenuItems(tab: tab)
        LocalFloatingPanesMenuItems(tab: tab)
        transferAndThemeItems(for: tab)
        placementItems(for: tab)
        groupOverrideMenuItem(for: tab)
        Divider()
        HerdrGatewayDetachMenuItem(tab: tab, dialogs: herdrDialogs)
        ServerTabEndMenuItems(tab: tab, dialogs: herdrCoreDialogs)
        MultiplexerDetachMenuItem(tab: tab) { tab in
            _ = MuxSessionDetach.detach(tab: tab, tmuxController: tmuxController)
        }
        Button(role: .destructive) {
            onCloseTab(tab.id)
        } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    @ViewBuilder
    private func windowRowMenu(for tab: TabModel) -> some View {
        connectionAddressCopyItems(for: tab)
        connectionInfoItem(for: tab)
        TmuxTabMenuItems(
            tab: tab,
            controller: tmuxController(tab),
            dialogs: tmuxDialogs,
            onNewTmuxWindow: onNewTmuxWindow,
            onShowTmuxSessions: { showTmuxSessionsLocally($0) }
        )
        transferAndThemeItems(for: tab)
        placementItems(for: tab)
        groupOverrideMenuItem(for: tab)
        Divider()
        TmuxGatewayDetachMenuItem(
            tab: tab,
            controller: tmuxController(tab),
            dialogs: tmuxDialogs
        )
        Button(role: .destructive) {
            onCloseTab(tab.id)
        } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    @ViewBuilder
    private func hiddenWindowRowMenu(for tab: TabModel) -> some View {
        connectionAddressCopyItems(for: tab)
        Button {
            showHiddenWindow(tab)
        } label: {
            Label("Show Tab", systemImage: "eye")
        }
        groupOverrideMenuItem(for: tab)
        Divider()
        Button(role: .destructive) {
            onCloseTab(tab.id)
        } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    @ViewBuilder
    private func gatewayHeaderMenu(for tab: TabModel) -> some View {
        connectionAddressCopyItems(for: tab)
        connectionInfoItem(for: tab)
        TmuxTabMenuItems(
            tab: tab,
            controller: tmuxController(tab),
            dialogs: tmuxDialogs,
            onNewTmuxWindow: onNewTmuxWindow,
            onShowTmuxSessions: { showTmuxSessionsLocally($0) }
        )
        transferAndThemeItems(for: tab)
        placementItems(for: tab)
        groupOverrideMenuItem(for: tab)
        Divider()
        TmuxGatewayDetachMenuItem(
            tab: tab,
            controller: tmuxController(tab),
            dialogs: tmuxDialogs
        )
        Button(role: .destructive) {
            onCloseTab(tab.id)
        } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    @ViewBuilder
    private func herdrGatewayHeaderMenu(for tab: TabModel) -> some View {
        connectionAddressCopyItems(for: tab)
        connectionInfoItem(for: tab)
        HerdrTabMenuItems(tab: tab, dialogs: herdrDialogs)
        transferAndThemeItems(for: tab)
        placementItems(for: tab)
        groupOverrideMenuItem(for: tab)
        Divider()
        HerdrGatewayDetachMenuItem(tab: tab, dialogs: herdrDialogs)
        Button(role: .destructive) {
            onCloseTab(tab.id)
        } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    private func herdrWorkspaceHeaderRow(
        row: SidebarRow,
        title: String,
        count: Int,
        collapsed: Bool,
        isHighlighted: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: metrics.rowIconSize - 2, weight: .semibold))
                .themedDetail()
                .rotationEffect(.degrees(collapsed ? 0 : 90))
                .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)

            Image(systemName: "square.grid.2x2")
                .font(.system(size: metrics.rowIconSize - 1))
                .themedDetail()

            Text(title)
                .font(.system(size: metrics.subtitleSize + 1, weight: .medium))
                .themedDetail()
                .lineLimit(1)

            if collapsed {
                Text("(\(count))")
                    .font(.system(size: metrics.subtitleSize, weight: .regular))
                    .themedDetail()
            }

            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.leading, CGFloat(row.visualIndentLevel) * metrics.indentStep)
        .frame(height: metrics.sectionHeaderHeight(inset: 12))
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? accentTint.opacity(0.22) : .clear)
        )
        .onTapGesture {
            highlightedRowID = row.id
            activateRow(row)
        }
    }

    /// A herdr-core terminal that is not open: status, name and address, and
    /// a click opens it as a tab.
    @ViewBuilder
    private func herdrCoreTerminalRow(
        row: SidebarRow, ownerID: UUID, address: String, isHighlighted: Bool
    ) -> some View {
        let controller = HerdrCoreController.controller(forGateway: ownerID)
        if let controller, let terminal = controller.terminal(address) {
            HStack(spacing: 8) {
                HerdrCoreStatusIcon(terminal: terminal)
                    .font(.system(size: metrics.rowIconSize - 1))
                    .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(controller.title(of: terminal))
                            .font(.system(size: metrics.subtitleSize + 1, weight: .medium))
                            .lineLimit(1)
                        Text(address)
                            .font(.system(size: metrics.subtitleSize - 1, design: .monospaced))
                            .themedDetail()
                    }
                    if let message = terminal.status?.msg, !message.isEmpty {
                        Text(message)
                            .font(.system(size: metrics.subtitleSize - 1))
                            .themedDetail()
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .opacity(0.75)
            .padding(.horizontal, 8)
            .padding(.leading, CGFloat(row.visualIndentLevel) * metrics.indentStep)
            .frame(minHeight: metrics.sectionHeaderHeight(inset: 12))
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? accentTint.opacity(0.22) : .clear)
            )
            .onTapGesture {
                highlightedRowID = row.id
                activateRow(row)
            }
            .contextMenuWithIcons {
                HerdrCoreTerminalMenu(controller: controller, terminal: terminal, dialogs: herdrCoreDialogs) {
                    activateRow(row)
                }
                .disabled(!controller.isActive)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Opens the herdr-core terminal in a tab"))
        }
    }

    private func hiddenGroupHeaderRow(
        isHighlighted: Bool,
        indentLevel: Int,
        ownerID: UUID,
        count: Int,
        expanded: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: metrics.rowIconSize - 2, weight: .semibold))
                .themedDetail()
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)

            Image(systemName: "eye.slash")
                .font(.system(size: metrics.rowIconSize - 1))
                .themedDetail()

            Text("Hidden (\(count))")
                .font(.system(size: metrics.subtitleSize + 1, weight: .medium))
                .themedDetail()

            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.leading, CGFloat(indentLevel) * metrics.indentStep)
        .frame(height: metrics.sectionHeaderHeight(inset: 12))
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? accentTint.opacity(0.22) : .clear)
        )
        .onTapGesture {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                if expanded {
                    expandedHiddenGroups.remove(ownerID)
                } else {
                    expandedHiddenGroups.insert(ownerID)
                }
            }
        }
    }

    /// Collapsed, the chevron becomes the worst attention state. Colour is state
    /// only, never project identity. (id=agent-project)
    private func projectHeaderRow(
        key: String,
        title: String,
        count: Int,
        collapsed: Bool,
        rollup: AgentAttentionStatus?,
        isHighlighted: Bool
    ) -> some View {
        HStack(spacing: 8) {
            ZStack {
                if collapsed, let rollup, rollup != .idle {
                    AttentionStatusDotView(status: rollup, size: 8)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: metrics.rowIconSize - 2, weight: .semibold))
                        .themedDetail()
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                }
            }
            .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)

            Image(systemName: "folder")
                .font(.system(size: metrics.rowIconSize - 1))
                .themedDetail()

            Text(title)
                .font(.system(size: metrics.subtitleSize + 1, weight: .semibold))
                .foregroundColor(.primary.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            Text("\(count)")
                .font(.system(size: metrics.subtitleSize, design: .monospaced))
                .themedDetail(tertiary: true)
                .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
        }
        .padding(.horizontal, 8)
        .frame(height: metrics.sectionHeaderHeight(inset: 12))
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? accentTint.opacity(0.22) : .clear)
        )
        .onTapGesture {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                if collapsed {
                    collapsedProjects.remove(key)
                } else {
                    collapsedProjects.insert(key)
                }
            }
        }
    }

    /// Live, local-only reorder while hovering; the server commit happens at drop.
    private func handleDragEntered(targetRowID: String, rows: [SidebarRow]) {
        if let movingProjectID = tabsModel.draggingProjectGroupID {
            guard let target = rows.first(where: { $0.id == targetRowID }),
                  case .projectHeader(let key, _, _, _, _) = target.kind,
                  let targetID = tabsModel.projectSections.first(where: { $0.id.rawValue == key })?.id
            else { return }
            tabsModel.moveProjectSection(movingProjectID, to: targetID)
            return
        }

        if let drag = rexSessionDrag {
            guard let target = rows.first(where: { $0.id == targetRowID })?.tab,
                  target.isRexWindow, target.rexGatewayUUID == drag.owner,
                  let session = target.rexSessionId,
                  let moved = TabOrderRules.moving(drag.source, to: session, in: drag.preview) else { return }
            withAnimation(.snappy(duration: 0.22, extraBounce: 0.0)) {
                rexSessionDrag?.preview = moved
            }
            return
        }

        if let draggingSectionID {
            handleSectionDragEntered(
                draggingSectionID: draggingSectionID,
                targetRowID: targetRowID,
                rows: rows
            )
            return
        }

        guard let draggingID = draggingRowID,
              let source = rows.first(where: { $0.tab.id == draggingID && $0.dragClass != .none }),
              let target = rows.first(where: { $0.id == targetRowID }),
              target.tab.id != draggingID
        else { return }

        if projectGroupingActive {
            switch target.kind {
            case .flat, .windowRow:
                _ = tabsModel.moveTabInProjectOrder(
                    movingID: draggingID,
                    toTargetID: target.tab.id
                )
            case .groupHeader, .gatewayHeader, .pane, .hiddenHeader,
                    .hiddenWindowRow, .projectHeader, .herdrWorkspaceHeader, .herdrCoreTerminal:
                break
            }
            return
        }

        // Within its session a Rex tab changes the server's order. Another
        // session of the server takes it at the drop, and a group of the
        // user's own takes it here.
        if source.tab.isRexWindow {
            if target.tab.isRexWindow, target.tab.rexGatewayUUID == source.tab.rexGatewayUUID,
               !isRegroupedRexTab(target.tab) {
                if target.tab.rexSessionId != source.tab.rexSessionId { return }
                if isRegroupedRexTab(source.tab) {
                    tabsModel.clearGroupOverride(for: draggingID)
                    dragAssignedGroup = true
                } else if target.dragClass == .local {
                    let siblingIDs = rows.filter {
                        $0.dragClass == .local && Self.isRexSessionSibling(source.tab, $0.tab) && !isRegroupedRexTab($0.tab)
                    }.map(\.tab.id)
                    guard let moved = TabOrderRules.moving(draggingID, to: target.tab.id, in: siblingIDs) else { return }
                    onReorderClass(moved, draggingID)
                }
                return
            }
            guard tabsModel.isGroupedModeEnabled else { return }
        }

        // Rex groups are the server's: another tab cannot join one.
        if tabsModel.isGroupedModeEnabled, tabsModel.effectiveGroupID(for: target.tab)?.kind == .rex {
            return
        }

        if tabsModel.isGroupedModeEnabled,
           case .groupHeader(let groupID, _, _, _, _) = target.kind {
            let targetID = firstMoveTarget(inGroup: groupID, excluding: draggingID)
            tabsModel.setGroupOverride(for: draggingID, to: groupID)
            dragAssignedGroup = true
            if let targetID {
                moveDraggedTab(draggingID, near: targetID)
            }
            return
        }

        if tabsModel.isGroupedModeEnabled,
           let targetGroup = tabsModel.effectiveGroupID(for: target.tab),
           tabsModel.effectiveGroupID(for: source.tab) != targetGroup {
            tabsModel.setGroupOverride(for: draggingID, to: targetGroup)
            dragAssignedGroup = true
            if source.dragClass == .local,
               let from = tabsModel.index(of: draggingID),
               let to = tabsModel.index(of: target.tab.id),
               from != to {
                onMoveTab(from, to)
            }
            return
        }

        switch source.dragClass {
        case .none:
            return

        case .window:
            guard target.dragClass == source.dragClass else { return }
            var orderedIDs = rows.filter { $0.dragClass == source.dragClass }.map(\.tab.id)
            guard let from = orderedIDs.firstIndex(of: draggingID),
                  let to = orderedIDs.firstIndex(of: target.tab.id),
                  from != to else { return }
            let moved = orderedIDs.remove(at: from)
            orderedIDs.insert(moved, at: to)
            onReorderClass(orderedIDs, draggingID)

        case .local:
            // Nested herdr tabs reorder only among workspace siblings; a move
            // across workspaces would show nowhere.
            if isNestedUnderHerdrGateway(source.tab) {
                let sourceGroup = tabsModel.effectiveGroupID(for: source.tab)
                // Only siblings in the source's displayed group.
                let siblingIDs = rows.filter { row in
                    row.dragClass == .local
                        && Self.isHerdrWorkspaceSibling(source.tab, row.tab)
                        && (!tabsModel.isGroupedModeEnabled || tabsModel.effectiveGroupID(for: row.tab) == sourceGroup)
                }.map(\.tab.id)
                guard Self.isHerdrWorkspaceSibling(source.tab, target.tab),
                      let moved = TabOrderRules.moving(
                        draggingID, to: target.tab.id, in: siblingIDs
                      ) else { return }
                onReorderClass(moved, draggingID)
                return
            }
            if tabsModel.isGroupedModeEnabled {
                switch target.kind {
                case .flat, .gatewayHeader, .windowRow:
                    moveDraggedTab(draggingID, near: target.tab.id)
                case .groupHeader, .pane, .hiddenHeader, .hiddenWindowRow, .projectHeader,
                        .herdrWorkspaceHeader, .herdrCoreTerminal:
                    return
                }
                return
            }

            guard target.isFlatReorderTarget else { return }
            if let gateway = rexController(owning: target.tab)?.gatewayTabID {
                moveFlatFamily(draggingID, to: gateway)
            } else {
                moveDraggedTab(draggingID, near: target.tab.id)
            }
        }
    }

    private func moveFlatFamily(_ source: UUID, to destination: UUID) {
        guard let moved = TabOrderRules.movingFamily(source, to: destination, in: tabsModel.tabs, family: {
            $0.rexGatewayUUID.flatMap { RexController.controller(forGateway: $0)?.gatewayTabID } ?? $0.id
        }) else { return }
        onReorderClass(moved.map(\.id), source)
    }

    private func handleSectionDragEntered(
        draggingSectionID: TabGroupID,
        targetRowID: String,
        rows: [SidebarRow]
    ) {
        guard let target = rows.first(where: { $0.id == targetRowID }) else { return }
        if !tabsModel.isGroupedModeEnabled {
            guard target.isFlatReorderTarget, !(attentionSortActive && attentionBadgesEnabled),
                  let source = rows.first(where: { $0.sectionID == draggingSectionID }),
                  case .gatewayHeader(_, _, let owner) = source.kind,
                  let controller = RexController.controller(forGateway: owner),
                  let gateway = controller.gatewayTabID else { return }
            let destination = rexController(owning: target.tab)?.gatewayTabID ?? target.tab.id
            moveFlatFamily(gateway, to: destination)
            return
        }

        guard canReorderSections,
              let destination = containingSectionID(for: target),
              let moved = TabOrderRules.movingFamily(
                sectionFamily(draggingSectionID), to: sectionFamily(destination),
                in: tabsModel.orderedGroups.map(\.id), family: sectionFamily
              )
        else { return }
        let nextOrder = moved.map(\.rawValue)

        withAnimation(.snappy(duration: 0.22, extraBounce: 0.0)) {
            tabsModel.sidebarGroupOrder = nextOrder
        }
        saveGroupOrder(nextOrder)
    }

    private func containingSectionID(for row: SidebarRow) -> TabGroupID? {
        row.sectionID ?? tabsModel.effectiveGroupID(for: row.tab)
    }

    private func firstMoveTarget(inGroup groupID: TabGroupID, excluding draggingID: UUID) -> UUID? {
        guard let group = tabsModel.availableGroups.first(where: { $0.id == groupID }) else { return nil }
        if groupID.kind == .tmux || groupID.kind == .herdr,
           let gatewayID = group.tabIDs.first(where: { id in
               guard id != draggingID, let tab = tabsModel.tab(withID: id) else { return false }
               return tab.isTmuxGateway || tab.isHerdrGateway
           }) {
            return gatewayID
        }
        return group.tabIDs.first { $0 != draggingID }
    }

    /// Mirrors the row builders' nesting rules.
    private func isNestedUnderHerdrGateway(_ tab: TabModel) -> Bool {
        guard tab.isHerdrWindow, let owner = tab.owningGatewayTerminalUUID else { return false }
        if tabsModel.isGroupedModeEnabled {
            return tabsModel.effectiveGroupID(for: tab) == .herdr(ownerID: owner)
        }
        return tabsModel.tabs.contains { $0.isHerdrGateway && TmuxTabBadgeResolver.herdrOwnerID(for: $0) == owner }
    }

    private static func isHerdrWorkspaceSibling(_ source: TabModel, _ target: TabModel) -> Bool {
        target.isHerdrWindow
            && target.owningGatewayTerminalUUID == source.owningGatewayTerminalUUID
            && target.herdrWorkspaceId == source.herdrWorkspaceId
    }

    private static func isRexSessionSibling(_ source: TabModel, _ target: TabModel) -> Bool {
        target.isRexWindow
            && target.rexGatewayUUID == source.rexGatewayUUID
            && target.rexSessionId == source.rexSessionId
    }

    private func moveDraggedTab(_ draggingID: UUID, near targetID: UUID) {
        guard let from = tabsModel.index(of: draggingID),
              let to = tabsModel.index(of: targetID),
              from != to else { return }
        onMoveTab(from, to)
    }

    /// `target` is the row dropped on, or nil past the last one.
    @discardableResult
    private func completeDrag(onto target: SidebarRow? = nil) -> Bool {
        cancelDragStateExpiration()
        if tabsModel.draggingProjectGroupID != nil {
            tabsModel.draggingProjectGroupID = nil
            draggingSectionID = nil
            draggingRowID = nil
            dragAssignedGroup = false
            TabTransferCoordinator.shared.clearDrag()
            return true
        }
        if draggingSectionID != nil {
            if let drag = rexSessionDrag,
               let controller = RexController.controller(forGateway: drag.owner),
               rexSessionsWithTabs(controller) == drag.original,
               let index = drag.preview.firstIndex(of: drag.source),
               let move = controller.sessionList.move(drag.source, to: drag.original[index]) {
                controller.moveSession(move, preview: drag.preview)
            }
            rexSessionDrag = nil
            draggingSectionID = nil
            draggingRowID = nil
            dragAssignedGroup = false
            TabTransferCoordinator.shared.clearDrag()
            return true
        }
        guard let draggingID = draggingRowID else { return false }
        draggingRowID = nil
        if let tab = tabsModel.tab(withID: draggingID), let target = target?.tab,
           tab.isRexWindow, target.isRexWindow, target.rexGatewayUUID == tab.rexGatewayUUID,
           !projectGroupingActive, !isRegroupedRexTab(target),
           let session = target.rexSessionId, session != tab.rexSessionId {
            dragAssignedGroup = false
            RexController.controller(forTab: tab)?.moveWindow(tab, to: session)
            TabTransferCoordinator.shared.clearDrag()
            return true
        }
        let shouldCommitRemoteOrder = !dragAssignedGroup && !projectGroupingActive
        dragAssignedGroup = false
        if shouldCommitRemoteOrder {
            onReorderEnded(draggingID)
        }
        TabTransferCoordinator.shared.clearDrag()
        return true
    }

    /// The same navigation snapshot drives the top bar, shortcuts and sidebar.
    /// Hidden tabs and tabs outside the active group have no navigation index.
    private func shortcutHint(for row: SidebarRow) -> String? {
        guard showTabShortcutIndicators, !row.isHiddenKind,
              let index = tabsModel.navigationIndex(of: row.tab.id) else { return nil }
        return TabOrderRules.shortcutIndicator(at: index)
    }

    // MARK: Gateway Header Row

    /// Concrete type so the live row can apply `.equatable()`.
    private func gatewayHeaderRow(
        row: SidebarRow,
        isHighlighted: Bool,
        collapsed: Bool,
        windowCount: Int,
        ownerID: UUID,
        gatewayOwnerIDs: [UUID]
    ) -> SidebarGatewayHeaderItem {
        if let controller = RexController.controller(forGateway: ownerID) {
            let attached = rexSessionsWithTabs(controller)
            let session: String? = attached.count == 1
                ? controller.sessions.first { $0.sessionId == attached[0] }?.label
                : (attached.isEmpty ? nil : String(localized: "\(attached.count) sessions"))
            return serverHeaderRow(
                row: row, controller: controller,
                familyID: .rex(ownerID: ownerID, sessionID: row.tab.rexGatewayGroupSessionID ?? ""),
                scope: session, isHighlighted: isHighlighted, collapsed: collapsed, windowCount: windowCount
            ) {
                if let selected = tabsModel.selectedTab, selected.isRexWindow, selected.rexGatewayUUID == ownerID {
                    controller.requestNewWindow(near: selected)
                } else if let sessionID = rexSessionsWithTabs(controller).first ?? controller.attachedSessionIDs.first {
                    controller.requestNewWindow(inSession: sessionID, from: windowId)
                } else {
                    controller.createSession(label: nil, from: windowId)
                }
            }
        }
        if let controller = HerdrCoreController.controller(forGateway: ownerID) {
            let spaces = controller.outline.spaces
            let scope = spaces.count > 1 ? String(localized: "\(spaces.count) spaces") : spaces.first?.displayTitle
            return serverHeaderRow(
                row: row, controller: controller, familyID: .herdrCore(ownerID: ownerID),
                scope: scope, isHighlighted: isHighlighted, collapsed: collapsed, windowCount: windowCount
            ) {
                let selected = tabsModel.selectedTab
                let address = selected?.owningGatewayTerminalUUID == ownerID ? selected?.herdrCoreAddress : nil
                controller.newTerminal(target: controller.launchTarget(near: address), from: windowId)
            }
        }
        let isHerdr = row.tab.isHerdrGateway
        let familyID: TabGroupID = isHerdr ? .herdr(ownerID: ownerID) : .tmux(ownerID: ownerID)
        return SidebarGatewayHeaderItem(
            tab: row.tab,
            tabsModel: tabsModel,
            familyID: familyID,
            isHiddenKind: row.isHiddenKind,
            tmuxBadge: TmuxTabBadgeResolver.badge(for: row.tab, gatewayOwnerIDs: gatewayOwnerIDs),
            naming: tabsModel.gatewayNaming(for: row.tab),
            collapsed: collapsed,
            windowCount: windowCount,
            shortcutHint: shortcutHint(for: row),
            isHighlighted: isHighlighted,
            indentLevel: row.indentLevel,
            metrics: metrics,
            accentTint: accentTint,
            showsDashboard: !isHerdr,
            showsWindowButtons: !usesCompactLayout,
            isDocked: isDocked,
            staysOpenOnSelect: staysOpenOnSelect,
            onToggleCollapse: { toggleGatewayCollapse(ownerID) },
            onNewWindow: {
                if isHerdr {
                    HerdrController.controller(forGateway: ownerID)?.requestNewTab(inWorkspaceOf: nil)
                } else {
                    onNewTmuxWindow(row.tab)
                }
            },
            onShowDashboard: {
                showTmuxSessionsLocally(row.tab)
            },
            onClose: { onCloseTab(row.tab.id) },
            onTap: {
                highlightedRowID = row.id
                // (id=tmux-hidden-gateway)
                if row.tab.isHiddenTmuxWindow {
                    showHiddenGateway(row.tab)
                } else {
                    onSelectTab(row.tab.id)
                }
                // Same rule as the tab row's tap.
                if staysOpenOnSelect && !isDocked {
                    requestSearchFocus()
                }
            },
            onHoverChange: onTabHover.map { hover in { hover(row.tab.id, .sidebar, $0) } },
            previewAnchors: previewAnchors
        )
    }

    // MARK: Grouping

    private func buildRows() -> [SidebarRow] {
        // Project mode uses the flat list; grouped mode would hide other groups' agents.
        let baseRows = tabsModel.isGroupedModeEnabled && !projectGroupingActive
            ? buildGroupedRows()
            : buildRows(from: tabsModel.tabs)
        let projectSearchActive = projectGroupingActive && !normalizedSearchFilter.isEmpty
        let rows = projectGroupingActive && !projectSearchActive
            ? baseRows
            : addingPaneChildren(
                to: baseRows,
                omitNonmatchingParents: projectSearchActive)
        // Duplicate ids crash SwiftUI; two gateways sharing an owner re-emit its windows.
        var seen = Set<String>()
        var result = rows.filter { seen.insert($0.id).inserted }
        if projectGroupingActive {
            return applyProjectGrouping(result)
        }
        if attentionSortActive && attentionBadgesEnabled {
            result = Self.applyAttentionSort(result)
        }
        return result
    }

    /// Same projection as the top bar. Each tab has one primary project; extra
    /// panes may appear under other projects without duplicating the tab.
    private func applyProjectGrouping(_ rows: [SidebarRow]) -> [SidebarRow] {
        guard searchText.isEmpty else { return rows }
        let sections = tabsModel.projectSections
        guard sections.contains(where: { !$0.id.isOther }) else { return rows }
        // Sections hold visible tabs only, and a hidden Rex server has no
        // other row in this mode.
        func serverRow(_ tab: TabModel, indent: Int) -> SidebarRow {
            SidebarRow(tab: tab, kind: .flat, flatIndex: tabsModel.index(of: tab.id) ?? 0, indentLevel: indent)
        }
        var hiddenServers = tabsModel.tabs.filter {
            $0.isHiddenTmuxWindow && !$0.isRexWindow && RexController.controller(forTab: $0) != nil
        }
        var result: [SidebarRow] = []
        for project in sections {
            var sectionRows: [SidebarRow] = []
            var seenRows = Set<String>()

            for tabID in project.tabIDs {
                guard let tab = tabsModel.tab(withID: tabID),
                      !tab.isHiddenTmuxWindow else { continue }
                let flatIndex = tabsModel.index(of: tab.id) ?? 0
                let kind: RowKind = tab.isTmuxWindow ? .windowRow : .flat
                // Window rows already add a level, so both kinds end up level.
                let parent = SidebarRow(tab: tab, kind: kind, flatIndex: flatIndex,
                                        indentLevel: tab.isTmuxWindow ? 0 : 1, inProject: true)
                if seenRows.insert(parent.id).inserted {
                    sectionRows.append(parent)
                }
            }

            for tab in tabsModel.visibleTabs where tab.splitTree.count > 1 {
                let flatIndex = tabsModel.index(of: tab.id) ?? 0
                for paneID in paneIDsForRows(in: tab) where
                    tabsModel.projectGroupID(forPane: paneID, in: tab) == project.id {
                    let paneRow = SidebarRow(
                        tab: tab,
                        kind: .pane(paneID: paneID),
                        flatIndex: flatIndex,
                        indentLevel: 2
                    )
                    if seenRows.insert(paneRow.id).inserted {
                        sectionRows.append(paneRow)
                    }
                }
            }

            let servers = hiddenServers.filter { tabsModel.primaryProjectGroupID(for: $0) == project.id }
            hiddenServers.removeAll { server in servers.contains { $0 === server } }
            sectionRows += servers.map { serverRow($0, indent: 1) }

            guard let carrier = sectionRows.first else { continue }
            let key = project.id.rawValue
            let collapsed = collapsedProjects.contains(key)
            let uniqueTabCount = Set(sectionRows.map { $0.tab.id }).count
            result.append(
                SidebarRow(
                    tab: carrier.tab,
                    kind: .projectHeader(
                        key: key,
                        title: project.title,
                        count: uniqueTabCount,
                        collapsed: collapsed,
                        rollup: Self.sectionRollup(sectionRows)),
                    flatIndex: carrier.flatIndex))
            if !collapsed { result.append(contentsOf: sectionRows) }
        }
        return result + hiddenServers.map { serverRow($0, indent: 0) }
    }

    private static func sectionRollup(_ rows: [SidebarRow]) -> AgentAttentionStatus? {
        let statuses = rows.compactMap { row in
            attentionStatus(for: row)
        }
        return statuses.isEmpty ? nil : AgentAttentionStatus.worst(of: statuses)
    }

    private enum AttentionSortSection: Equatable {
        case flat(indent: Int)
        case window(ownerID: UUID?, indent: Int)
        case hiddenWindow(ownerID: UUID?, indent: Int)
    }

    private struct AttentionSortBlock {
        let section: AttentionSortSection
        let originalOffset: Int
        let parent: SidebarRow
        let children: [SidebarRow]
    }

    /// Sorts tab blocks within each section, keeping pane cards with their tab.
    private static func applyAttentionSort(_ rows: [SidebarRow]) -> [SidebarRow] {
        var result: [SidebarRow] = []
        var index = 0

        while index < rows.count {
            guard let firstSection = attentionSortSection(for: rows[index]) else {
                result.append(rows[index])
                index += 1
                continue
            }

            var blocks: [AttentionSortBlock] = []
            while index < rows.count,
                  attentionSortSection(for: rows[index]) == firstSection {
                let parent = rows[index]
                let originalOffset = blocks.count
                index += 1

                var children: [SidebarRow] = []
                while index < rows.count,
                      case .pane = rows[index].kind,
                      rows[index].tab.id == parent.tab.id {
                    children.append(rows[index])
                    index += 1
                }
                children = children.enumerated()
                    .sorted { lhs, rhs in
                        let left = attentionSortKey(for: lhs.element)
                        let right = attentionSortKey(for: rhs.element)
                        return left == right ? lhs.offset < rhs.offset : left > right
                    }
                    .map(\.element)
                blocks.append(AttentionSortBlock(
                    section: firstSection,
                    originalOffset: originalOffset,
                    parent: parent,
                    children: children
                ))
            }

            blocks.sort { lhs, rhs in
                let left = attentionSortKey(for: lhs.parent)
                let right = attentionSortKey(for: rhs.parent)
                return left == right
                    ? lhs.originalOffset < rhs.originalOffset
                    : left > right
            }
            for block in blocks {
                result.append(block.parent)
                result.append(contentsOf: block.children)
            }
        }

        return result
    }

    private static func attentionSortSection(for row: SidebarRow) -> AttentionSortSection? {
        switch row.kind {
        case .flat:
            return .flat(indent: row.indentLevel)
        case .windowRow:
            return .window(ownerID: row.tab.owningGatewayTerminalUUID, indent: row.indentLevel)
        case .hiddenWindowRow:
            return .hiddenWindow(ownerID: row.tab.owningGatewayTerminalUUID, indent: row.indentLevel)
        default:
            return nil
        }
    }

    private static func attentionStatus(for row: SidebarRow) -> AgentAttentionStatus? {
        switch row.kind {
        case .pane(let paneID):
            return row.tab.splitTree.first(where: { $0.uuid == paneID })?.presentation.attentionStatus
        case .flat, .windowRow:
            if row.tab.splitTree.count == 1 {
                return row.tab.splitTree.first?.presentation.attentionStatus
            }
            return row.tab.attentionBadge
        default:
            return nil
        }
    }

    private static func attentionSortKey(for row: SidebarRow) -> (Int, UInt64) {
        let status = attentionStatus(for: row)
        let sequence: UInt64
        if case .pane(let paneID) = row.kind {
            sequence = row.tab.splitTree
                .first(where: { $0.uuid == paneID })?
                .presentation.agentRow?.stateChangeSeq ?? 0
        } else {
            sequence = row.tab.agentRow?.stateChangeSeq ?? 0
        }
        return (status?.attentionPriority ?? 0, sequence)
    }

    /// Filtering and row generation must share this source.
    private func paneIDsForRows(in tab: TabModel) -> [UUID] {
        tab.splitTree.map(\.uuid)
    }

    private func addingPaneChildren(
        to rows: [SidebarRow],
        omitNonmatchingParents: Bool = false
    ) -> [SidebarRow] {
        var result: [SidebarRow] = []
        result.reserveCapacity(rows.count + tabsModel.tabs.reduce(0) { $0 + $1.splitTree.count })

        for row in rows {
            let gatewayPane: UUID?
            switch row.kind {
            case .flat, .windowRow:
                gatewayPane = nil
            case .gatewayHeader(false, _, let owner)
                where row.tab.serverGateway != nil && row.tab.hostModel === tabsModel:
                // The header already represents the gateway pane. Keep its
                // siblings as ordinary pane rows with their own menus.
                gatewayPane = owner
            default:
                result.append(row)
                continue
            }
            guard row.tab.splitTree.count > 1 else {
                result.append(row)
                continue
            }
            let parentMatches = searchFilterMatchesTabTitle(row.tab)
            let paneIDs = paneIDsForRows(in: row.tab).filter { paneID in
                paneID != gatewayPane && (normalizedSearchFilter.isEmpty
                    || parentMatches
                    || searchFilterMatchesPane(row.tab, paneID: paneID))
            }
            if !omitNonmatchingParents || parentMatches || paneIDs.isEmpty {
                result.append(row)
            }
            for paneID in paneIDs {
                result.append(SidebarRow(
                    tab: row.tab,
                    kind: .pane(paneID: paneID),
                    flatIndex: row.flatIndex,
                    indentLevel: row.visualIndentLevel + 1
                ))
            }
        }
        return result
    }

    /// The Rex connection `tab` belongs to: one of its window tabs, its
    /// status tab, or the shell whose connection carries it.
    private func rexController(owning tab: TabModel) -> RexController? {
        if let controller = RexController.controller(forTab: tab) { return controller }
        for pane in tab.splitTree {
            if let controller = RexController.controller(forGateway: pane.uuid) { return controller }
        }
        return nil
    }

    /// A Rex tab the user put in a group of their own.
    private func isRegroupedRexTab(_ tab: TabModel) -> Bool {
        tab.isRexWindow && tabsModel.isGroupedModeEnabled && tabsModel.effectiveGroupID(for: tab)?.kind != .rex
    }

    /// Attached sessions that have a tab here. One with no windows shows no
    /// rows, so it must not make the others nest under session headers.
    private func rexSessionsWithTabs(_ controller: RexController) -> [String] {
        let ownerID = controller.gatewayUUID
        let withTabs = Set(tabsModel.tabs.lazy
            .filter { $0.isRexWindow && $0.rexGatewayUUID == ownerID && !self.isRegroupedRexTab($0) }
            .compactMap(\.rexSessionId))
        return controller.attachedSessionIDs.filter(withTabs.contains)
    }

    /// A Rex server's header, then its tabs. A server with one session open
    /// lists that session's tabs directly, as a tmux gateway does; with
    /// several, each session gets a header of its own, as herdr's
    /// workspaces do.
    private func buildRexFamilyRows(
        _ controller: RexController,
        isFiltering: Bool,
        matches: (TabModel) -> Bool
    ) -> [SidebarRow] {
        let ownerID = controller.gatewayUUID
        let windows = tabsModel.tabs.filter {
            $0.isRexWindow && $0.rexGatewayUUID == ownerID && !isRegroupedRexTab($0)
        }
        // The gateway can be in another window, and this one without a status
        // tab of its own until the header is used.
        guard let gateway = controller.statusTab(in: tabsModel) ?? controller.gatewayTab,
              let gatewayIndex = tabsModel.index(of: gateway.id) ?? windows.first.flatMap({ tabsModel.index(of: $0.id) })
        else { return [] }
        let matching = windows.filter(matches)
        let headerMatches = matches(gateway)
        if isFiltering && !headerMatches && matching.isEmpty { return [] }

        let collapsed = !isFiltering && collapsedGateways.contains(ownerID)
        var rows = [SidebarRow(
            tab: gateway,
            kind: .gatewayHeader(collapsed: collapsed, windowCount: windows.count, ownerID: ownerID),
            flatIndex: gatewayIndex
        )]
        guard !collapsed else { return rows }

        let shown = isFiltering ? (headerMatches ? windows : matching) : windows
        var sessionIDs = rexSessionsWithTabs(controller)
        if let pending = controller.pendingSessionOrder?.sessions, Set(pending) == Set(sessionIDs) {
            sessionIDs = pending
        }
        if let drag = rexSessionDrag, drag.owner == ownerID, drag.original == sessionIDs {
            sessionIDs = drag.preview
        }
        let showsSessions = sessionIDs.count > 1
        for sessionID in sessionIDs {
            let members = shown.filter { $0.rexSessionId == sessionID }
            guard let first = members.first else { continue }
            var indent = 1
            if showsSessions {
                let groupID = TabGroupID.rex(ownerID: ownerID, sessionID: sessionID)
                let sessionCollapsed = !isFiltering && collapsedGroups.contains(groupID.rawValue)
                rows.append(SidebarRow(
                    tab: first,
                    kind: .groupHeader(
                        groupID: groupID,
                        title: first.rexSessionLabel ?? groupID.title,
                        count: members.count,
                        isActive: tabsModel.selectedGroupID == groupID,
                        collapsed: sessionCollapsed
                    ),
                    flatIndex: tabsModel.index(of: first.id) ?? gatewayIndex,
                    indentLevel: 1
                ))
                if sessionCollapsed { continue }
                indent = 2
            }
            for member in members {
                guard let index = tabsModel.index(of: member.id) else { continue }
                rows.append(SidebarRow(tab: member, kind: .flat, flatIndex: index, indentLevel: indent))
            }
        }
        return rows
    }

    private func buildGroupedRows() -> [SidebarRow] {
        let tabs = tabsModel.tabs
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let groups = tabsModel.orderedGroups
        let isFiltering = !searchText.trimmingCharacters(in: .whitespaces).isEmpty
        var rows: [SidebarRow] = []
        var emittedRexServers = Set<UUID>()

        for group in groups {
            let groupTabs = group.tabIDs.compactMap { byID[$0] }
            // A Rex server's sessions are listed together under its header:
            // where its gateway's tab is when that shows in a group, else
            // where its first session's group stands.
            if group.id.kind == .rex,
               let controller = groupTabs.lazy.compactMap({ RexController.controller(forTab: $0) }).first {
                if emittedRexServers.insert(controller.gatewayUUID).inserted {
                    rows.append(contentsOf: buildRexFamilyRows(
                        controller, isFiltering: isFiltering,
                        matches: { !isFiltering || searchFilterMatches($0) }))
                }
                continue
            }
            if group.id.kind == .herdrCore, groupTabs.contains(where: \.isHerdrCoreGateway) {
                // Its server header already represents the group.
                rows.append(contentsOf: buildRows(from: groupTabs, emittedRexServers: &emittedRexServers))
                continue
            }
            if group.id.kind == .tmux,
               let ownerID = UUID(uuidString: group.id.value) {
                rows.append(contentsOf: buildTmuxGatewayGroupRows(from: groupTabs, ownerID: ownerID))
                continue
            }
            if let ownerID = group.id.herdrOwnerID {
                rows.append(contentsOf: buildHerdrGatewayGroupRows(from: groupTabs, ownerID: ownerID))
                continue
            }

            let groupRows = buildRows(from: groupTabs, emittedRexServers: &emittedRexServers).map { $0.indented() }
            let collapsed = !isFiltering && collapsedGroups.contains(group.id.rawValue)
            guard !groupRows.isEmpty,
                  let headerTab = groupTabs.first,
                  let flatIndex = tabsModel.index(of: headerTab.id) else { continue }

            rows.append(SidebarRow(
                tab: headerTab,
                kind: .groupHeader(
                    groupID: group.id,
                    title: group.title,
                    count: groupTabs.filter { !$0.isHiddenTmuxWindow }.count,
                    isActive: tabsModel.activeGroupID == group.id,
                    collapsed: collapsed
                ),
                flatIndex: flatIndex
            ))
            if !collapsed {
                rows.append(contentsOf: groupRows)
            }
        }

        return rows
    }

    private func saveGroupOrder(_ order: [String]? = nil) {
        let nextOrder = order ?? tabsModel.sidebarGroupOrder
        tabsModel.sidebarGroupOrder = nextOrder
        TabSidebarGroupOrderStore.save(nextOrder, windowId: windowId)
    }

    private func loadGroupOrder() {
        guard tabsModel.sidebarGroupOrder.isEmpty else { return }
        tabsModel.sidebarGroupOrder = TabSidebarGroupOrderStore.load(windowId: windowId)
    }

    private var normalizedSearchFilter: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func searchFilterMatchesTabTitle(_ tab: TabModel) -> Bool {
        let filter = normalizedSearchFilter
        return filter.isEmpty || tab.title.lowercased().contains(filter)
    }

    private func searchFilterMatchesPane(_ tab: TabModel, paneID: UUID) -> Bool {
        let filter = normalizedSearchFilter
        guard !filter.isEmpty,
              let pane = tab.splitTree.first(where: { $0.uuid == paneID })
        else { return filter.isEmpty }
        let presentation = pane.presentation
        let row = presentation.agentRow
        let project = presentation.projectForGrouping ?? tab.herdrWorkspaceProject
        let values = [
            presentation.title,
            row?.agentDisplayName,
            row?.agentID,
            project?.label,
            project?.branch,
            project == nil ? tab.herdrWorkspaceLabel : nil,
        ]
        return values.compactMap { $0 }.contains { $0.lowercased().contains(filter) }
    }

    private func searchFilterMatches(_ tab: TabModel) -> Bool {
        searchFilterMatchesTabTitle(tab)
            || paneIDsForRows(in: tab).contains { searchFilterMatchesPane(tab, paneID: $0) }
    }

    private func buildTmuxGatewayGroupRows(from tabs: [TabModel], ownerID: UUID) -> [SidebarRow] {
        let filter = normalizedSearchFilter
        let isFiltering = !filter.isEmpty

        func matches(_ tab: TabModel) -> Bool {
            !isFiltering || searchFilterMatches(tab)
        }

        guard let gateway = tabs.first(where: { $0.isTmuxGateway && TmuxTabBadgeResolver.ownerID(for: $0) == ownerID }),
              let gatewayFlatIndex = tabsModel.index(of: gateway.id) else {
            return buildRows(from: tabs)
        }

        let visibleChildren = tabs.filter { tab in
            guard tab.id != gateway.id, !tab.isHiddenTmuxWindow else { return false }
            if tab.isTmuxWindow {
                return tab.owningGatewayTerminalUUID == ownerID
            }
            return true
        }
        let hiddenWindows = tabs.filter { tab in
            tab.isTmuxWindow && tab.isHiddenTmuxWindow && tab.owningGatewayTerminalUUID == ownerID
        }
        let matchingChildren = visibleChildren.filter(matches)
        let matchingHidden = hiddenWindows.filter(matches)
        let headerMatches = matches(gateway)

        if isFiltering && !headerMatches && matchingChildren.isEmpty && matchingHidden.isEmpty {
            return []
        }

        let collapsed = !isFiltering && collapsedGateways.contains(ownerID)
        var rows = [
            SidebarRow(
                tab: gateway,
                kind: .gatewayHeader(collapsed: collapsed, windowCount: visibleChildren.filter(\.isTmuxWindow).count, ownerID: ownerID),
                flatIndex: gatewayFlatIndex
            )
        ]

        guard !collapsed else { return rows }

        let shownChildren = isFiltering ? (headerMatches ? visibleChildren : matchingChildren) : visibleChildren
        for child in shownChildren {
            guard let flatIndex = tabsModel.index(of: child.id) else { continue }
            rows.append(SidebarRow(
                tab: child,
                kind: child.isTmuxWindow ? .windowRow : .flat,
                flatIndex: flatIndex,
                indentLevel: child.isTmuxWindow ? 0 : 1
            ))
        }

        let shownHidden = isFiltering ? (headerMatches ? hiddenWindows : matchingHidden) : hiddenWindows
        if !shownHidden.isEmpty {
            let expanded = isFiltering || expandedHiddenGroups.contains(ownerID)
            rows.append(SidebarRow(
                tab: gateway,
                kind: .hiddenHeader(ownerID: ownerID, count: shownHidden.count, expanded: expanded),
                flatIndex: gatewayFlatIndex
            ))
            if expanded {
                for hidden in shownHidden {
                    guard let flatIndex = tabsModel.index(of: hidden.id) else { continue }
                    rows.append(SidebarRow(tab: hidden, kind: .hiddenWindowRow, flatIndex: flatIndex))
                }
            }
        }

        return rows
    }

    /// Workspace headers appear only with several workspaces. (id=herdr-gateway-family)
    private func buildHerdrGatewayGroupRows(from tabs: [TabModel], ownerID: UUID) -> [SidebarRow] {
        let isFiltering = !normalizedSearchFilter.isEmpty

        func matches(_ tab: TabModel) -> Bool {
            !isFiltering || searchFilterMatches(tab)
        }

        guard let gateway = tabs.first(where: {
                  $0.isHerdrGateway && TmuxTabBadgeResolver.herdrOwnerID(for: $0) == ownerID
              }),
              let gatewayFlatIndex = tabsModel.index(of: gateway.id) else {
            return buildRows(from: tabs)
        }

        let children = tabs.filter { $0.id != gateway.id && !$0.isHiddenTmuxWindow }
        let matchingChildren = children.filter(matches)
        let headerMatches = matches(gateway)
        if isFiltering && !headerMatches && matchingChildren.isEmpty {
            return []
        }

        let collapsed = !isFiltering && collapsedGateways.contains(ownerID)
        var rows = [
            SidebarRow(
                tab: gateway,
                kind: .gatewayHeader(collapsed: collapsed, windowCount: children.filter(\.isHerdrWindow).count, ownerID: ownerID),
                flatIndex: gatewayFlatIndex
            )
        ]
        guard !collapsed else { return rows }

        let shown = isFiltering ? (headerMatches ? children : matchingChildren) : children
        var workspaceOrder: [String] = []
        var byWorkspace: [String: [TabModel]] = [:]
        var others: [TabModel] = []
        for child in shown {
            if child.isHerdrWindow, let workspaceId = child.herdrWorkspaceId {
                if byWorkspace[workspaceId] == nil { workspaceOrder.append(workspaceId) }
                byWorkspace[workspaceId, default: []].append(child)
            } else {
                others.append(child)
            }
        }

        let controller = HerdrController.controller(forGateway: ownerID)
        let groups = HerdrWorkspaceRules.groups(controller?.management.workspaces ?? [])
        let groupedOrder = groups.flatMap { $0.map(\.workspace_id) }.filter { byWorkspace[$0] != nil }
        workspaceOrder = groupedOrder + workspaceOrder.filter { !groupedOrder.contains($0) }
        let showsWorkspaces = workspaceOrder.count > 1
        for workspaceId in workspaceOrder {
            let members = byWorkspace[workspaceId] ?? []
            let parent = groups.first { $0.contains { $0.workspace_id == workspaceId } }?.first
            let isLinkedChild = parent.map { $0.workspace_id != workspaceId && byWorkspace[$0.workspace_id] != nil } ?? false
            if isLinkedChild, let parent, !isFiltering,
               collapsedGroups.contains(Self.herdrWorkspaceCollapseKey(ownerID: ownerID, workspaceId: parent.workspace_id)) {
                continue
            }
            let workspaceIndent = isLinkedChild ? 2 : 1
            var indent = 1
            if showsWorkspaces, let first = members.first {
                let key = Self.herdrWorkspaceCollapseKey(ownerID: ownerID, workspaceId: workspaceId)
                let workspaceCollapsed = !isFiltering && collapsedGroups.contains(key)
                let title = members.lazy.compactMap(\.herdrWorkspaceLabel).first(where: { !$0.isEmpty }) ?? workspaceId
                rows.append(SidebarRow(
                    tab: first,
                    kind: .herdrWorkspaceHeader(
                        ownerID: ownerID,
                        workspaceId: workspaceId,
                        title: title,
                        count: members.count,
                        collapsed: workspaceCollapsed
                    ),
                    flatIndex: tabsModel.index(of: first.id) ?? gatewayFlatIndex,
                    indentLevel: workspaceIndent
                ))
                if workspaceCollapsed { continue }
                indent = workspaceIndent + 1
            }
            for member in members {
                guard let flatIndex = tabsModel.index(of: member.id) else { continue }
                rows.append(SidebarRow(tab: member, kind: .flat, flatIndex: flatIndex, indentLevel: indent))
            }
        }
        for other in others {
            guard let flatIndex = tabsModel.index(of: other.id) else { continue }
            rows.append(SidebarRow(tab: other, kind: .flat, flatIndex: flatIndex, indentLevel: 1))
        }
        return rows
    }

    /// The gateway, then every live herdr-core terminal under its Herdr space:
    /// open ones as their tab, the rest as rows that open them. Reading the
    /// controller's rows here keeps the sidebar observing them.
    private func buildHerdrCoreGatewayRows(
        gateway: TabModel, ownerID: UUID, flatIndex: Int, tabs: [TabModel]
    ) -> [SidebarRow] {
        let filter = normalizedSearchFilter
        let controller = HerdrCoreController.controller(forGateway: ownerID)
        let gatewayMatches = filter.isEmpty || searchFilterMatches(gateway)
            || controller?.serverName.lowercased().contains(filter) == true
            || controller?.kindLabel.lowercased().contains(filter) == true
        let collapsed = filter.isEmpty && collapsedGateways.contains(ownerID)
        let header = SidebarRow(tab: gateway, kind: .gatewayHeader(
            collapsed: collapsed, windowCount: controller?.openAddresses.count ?? 0, ownerID: ownerID
        ), flatIndex: flatIndex)
        if collapsed { return [header] }
        var children: [SidebarRow] = []
        var listed = Set<UUID>()
        if let controller {
            let openTabs = Dictionary(
                firstWins: tabs.filter { $0.isHerdrCoreWindow && $0.owningGatewayTerminalUUID == ownerID }
                    .compactMap { tab in tab.herdrCoreAddress.map { ($0, tab) } })
            let terminals = Dictionary(firstWins: controller.rows.map { ($0.id, $0.terminal) })
            let outline = controller.outline

            func terminalRows(_ entries: [HerdrCoreOutline.Entry], indent: Int, showsAll: Bool) -> [SidebarRow] {
                entries.compactMap { entry in
                    // Live only: Open and Keep have no meaning for a finished program.
                    guard let terminal = terminals[entry.address], terminal.isLive else { return nil }
                    let depth = indent + min(entry.depth, 4)
                    if let tab = openTabs[entry.address], let index = tabsModel.index(of: tab.id) {
                        listed.insert(tab.id)
                        guard showsAll || searchFilterMatches(tab) || entry.address.lowercased().contains(filter) else { return nil }
                        return SidebarRow(tab: tab, kind: .flat, flatIndex: index, indentLevel: depth)
                    }
                    let title = controller.title(of: terminal).lowercased()
                    guard showsAll || title.contains(filter) || entry.address.lowercased().contains(filter) else { return nil }
                    return SidebarRow(
                        tab: gateway, kind: .herdrCoreTerminal(ownerID: ownerID, address: entry.address),
                        flatIndex: flatIndex, indentLevel: depth)
                }
            }

            for space in outline.spaces {
                let rows = terminalRows(
                    space.tabs.flatMap(\.entries),
                    indent: outline.showsSpaceHeaders ? 2 : 1,
                    showsAll: gatewayMatches || space.displayTitle.lowercased().contains(filter))
                if outline.showsSpaceHeaders {
                    if rows.isEmpty { continue }
                    let collapsed = filter.isEmpty && collapsedGroups.contains(
                        Self.herdrWorkspaceCollapseKey(ownerID: ownerID, workspaceId: space.id))
                    children.append(SidebarRow(
                        tab: gateway,
                        kind: .herdrWorkspaceHeader(
                            ownerID: ownerID, workspaceId: space.id, title: space.displayTitle,
                            count: space.tabs.count, collapsed: collapsed),
                        flatIndex: flatIndex, indentLevel: 1))
                    if collapsed { continue }
                }
                children += rows
            }
            children += terminalRows(outline.loose, indent: 1, showsAll: gatewayMatches)
        }
        // Open tabs the list no longer shows (finished, or not yet listed).
        for tab in tabs where tab.isHerdrCoreWindow && tab.owningGatewayTerminalUUID == ownerID
            && !listed.contains(tab.id) {
            guard gatewayMatches || searchFilterMatches(tab),
                  let index = tabsModel.index(of: tab.id) else { continue }
            children.append(SidebarRow(tab: tab, kind: .flat, flatIndex: index, indentLevel: 1))
        }
        guard gatewayMatches || !children.isEmpty else { return [] }
        return [header] + children
    }

    private func buildRows(from tabs: [TabModel]) -> [SidebarRow] {
        var emittedRexServers = Set<UUID>()
        return buildRows(from: tabs, emittedRexServers: &emittedRexServers)
    }

    /// `emittedRexServers`: Rex servers whose family is already listed, so
    /// each is listed once however many of its tabs are met.
    private func buildRows(from tabs: [TabModel], emittedRexServers: inout Set<UUID>) -> [SidebarRow] {
        let filter = normalizedSearchFilter
        let isFiltering = !filter.isEmpty

        var gatewayByOwner: [UUID: TabModel] = [:]
        for tab in tabs where tab.isTmuxGateway {
            if let ownerID = TmuxTabBadgeResolver.ownerID(for: tab) {
                gatewayByOwner[ownerID] = tab
            }
        }
        var herdrGatewayByOwner: [UUID: TabModel] = [:]
        for tab in tabs where tab.isHerdrGateway {
            if let ownerID = TmuxTabBadgeResolver.herdrOwnerID(for: tab) {
                herdrGatewayByOwner[ownerID] = tab
            }
        }

        // Windows aren't contiguous after their gateway, so bucket by owner.
        // Orphans render flat.
        var windowsByOwner: [UUID: [TabModel]] = [:]
        for tab in tabs where tab.isTmuxWindow {
            if let owner = tab.owningGatewayTerminalUUID, gatewayByOwner[owner] != nil {
                windowsByOwner[owner, default: []].append(tab)
            }
        }

        func matches(_ tab: TabModel) -> Bool {
            !isFiltering || searchFilterMatches(tab)
        }

        var rows: [SidebarRow] = []
        for tab in tabs {
            // A Rex connection's tabs are listed under its server's header,
            // where the first of them (or its gateway) stands.
            if !isRegroupedRexTab(tab), let controller = rexController(owning: tab) {
                if emittedRexServers.insert(controller.gatewayUUID).inserted {
                    rows.append(contentsOf: buildRexFamilyRows(controller, isFiltering: isFiltering, matches: matches))
                }
                continue
            }
            if tab.isTmuxWindow,
               let owner = tab.owningGatewayTerminalUUID,
               gatewayByOwner[owner] != nil {
                // Emitted with its gateway group below.
                continue
            }
            if tab.isHerdrWindow,
               let owner = tab.owningGatewayTerminalUUID,
               herdrGatewayByOwner[owner] != nil {
                continue
            }
            // Emitted in its gateway's terminal list below.
            if tab.isHerdrCoreWindow,
               let owner = tab.owningGatewayTerminalUUID,
               tabs.contains(where: { $0.isHerdrCoreGateway && TabsModel.herdrCoreOwnerID(for: $0) == owner }) {
                continue
            }

            guard let flatIndex = tabsModel.index(of: tab.id) else { continue }

            if tab.isHerdrGateway, let ownerID = TmuxTabBadgeResolver.herdrOwnerID(for: tab) {
                let family = [tab] + tabs.filter { $0.isHerdrWindow && $0.owningGatewayTerminalUUID == ownerID }
                rows.append(contentsOf: buildHerdrGatewayGroupRows(from: family, ownerID: ownerID))
                continue
            }

            if tab.isHerdrCoreGateway, let ownerID = TabsModel.herdrCoreOwnerID(for: tab) {
                rows.append(contentsOf: buildHerdrCoreGatewayRows(gateway: tab, ownerID: ownerID, flatIndex: flatIndex, tabs: tabs))
                continue
            }

            if tab.isTmuxGateway, let ownerID = TmuxTabBadgeResolver.ownerID(for: tab) {
                let allWindows = windowsByOwner[ownerID] ?? []
                // (id=tmux-hidden-windows)
                let windows = allWindows.filter { !$0.isHiddenTmuxWindow }
                let hiddenWindows = allWindows.filter { $0.isHiddenTmuxWindow }
                let matchingWindows = windows.filter(matches)
                let matchingHidden = hiddenWindows.filter(matches)
                let headerMatches = matches(tab)

                if isFiltering && !headerMatches && matchingWindows.isEmpty && matchingHidden.isEmpty { continue }

                // While filtering, groups auto-expand to show matches.
                let collapsed = !isFiltering && collapsedGateways.contains(ownerID)
                rows.append(SidebarRow(
                    tab: tab,
                    kind: .gatewayHeader(collapsed: collapsed, windowCount: windows.count, ownerID: ownerID),
                    flatIndex: flatIndex
                ))

                if !collapsed {
                    // A gateway match reveals the whole group.
                    let shownWindows = isFiltering ? (headerMatches ? windows : matchingWindows) : windows
                    for window in shownWindows {
                        guard let windowFlatIndex = tabsModel.index(of: window.id) else { continue }
                        rows.append(SidebarRow(tab: window, kind: .windowRow, flatIndex: windowFlatIndex))
                    }

                    let shownHidden = isFiltering ? (headerMatches ? hiddenWindows : matchingHidden) : hiddenWindows
                    if !shownHidden.isEmpty {
                        let expanded = isFiltering || expandedHiddenGroups.contains(ownerID)
                        rows.append(SidebarRow(
                            tab: tab,
                            kind: .hiddenHeader(ownerID: ownerID, count: shownHidden.count, expanded: expanded),
                            flatIndex: flatIndex
                        ))
                        if expanded {
                            for window in shownHidden {
                                guard let windowFlatIndex = tabsModel.index(of: window.id) else { continue }
                                rows.append(SidebarRow(tab: window, kind: .hiddenWindowRow, flatIndex: windowFlatIndex))
                            }
                        }
                    }
                }
            } else {
                // Hide orphaned hidden placeholders, but always show a hidden
                // gateway: this is its only recovery path. (id=tmux-hidden-gateway)
                guard matches(tab), !tab.isHiddenTmuxWindow || tab.isTmuxGateway else { continue }
                rows.append(SidebarRow(tab: tab, kind: .flat, flatIndex: flatIndex))
            }
        }
        return rows
    }

}

// MARK: - Drag & Drop Reorder

/// System drag and drop needs a press-and-hold, so pans still scroll.
private struct SidebarRowDragModifier<DragPreview: View>: ViewModifier {
    let isDraggable: Bool
    let usesCustomPreview: Bool
    let onDragStarted: () -> NSItemProvider
    let dropDelegate: SidebarRowDropDelegate
    @ViewBuilder let dragPreview: () -> DragPreview

    func body(content: Content) -> some View {
        if isDraggable {
            if usesCustomPreview {
                content
                    .onDrag {
                        onDragStarted()
                    } preview: {
                        // `preview` runs during body; deferring keeps every
                        // render from building a second copy of the row.
                        SidebarDeferredDragPreview(build: dragPreview)
                    }
                    .onDrop(of: [TabTransferCoordinator.dragUTType, .text], delegate: dropDelegate)
            } else {
                content
                    .onDrag { onDragStarted() }
                    .onDrop(of: [TabTransferCoordinator.dragUTType, .text], delegate: dropDelegate)
            }
        } else {
            // Still accept drops so releasing here commits the arrangement.
            content
                .onDrop(of: [TabTransferCoordinator.dragUTType, .text], delegate: dropDelegate)
        }
    }
}

/// Builds its content only when SwiftUI evaluates this view's body.
private struct SidebarDeferredDragPreview<Content: View>: View {
    let build: () -> Content

    var body: some View { build() }
}

private struct SidebarRowDropDelegate: DropDelegate {
    /// `SidebarRow.id`, not the tab id, which several rows share.
    let targetRowID: String
    let onEntered: @MainActor (String) -> Void
    let onPerform: @MainActor () -> Bool

    @MainActor
    func dropEntered(info: DropInfo) {
        onEntered(targetRowID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    @MainActor
    func performDrop(info: DropInfo) -> Bool {
        onPerform()
    }
}

private struct SidebarContainerDropDelegate: DropDelegate {
    let onPerform: @MainActor () -> Bool

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    @MainActor
    func performDrop(info: DropInfo) -> Bool {
        onPerform()
    }
}

// MARK: - Sidebar Tab Row

/// Observes `tabsModel.selectedTabID` in its own child scope so tab switches
/// scroll the sidebar without invalidating `VerticalTabSidebar.body` or
/// rebuilding `buildRows()`.
private struct SidebarSelectionRevealObserver: View {
    let tabsModel: TabsModel
    let onSelectionChange: (UUID?) -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: tabsModel.selectedTabID) { _, id in
                onSelectionChange(id)
            }
    }
}

/// Per-tab observed reads happen here, scoping invalidation to this row.
/// `.contextMenu` stays outside, or spinner updates would rebuild the menu.
private struct SidebarTabRowItem: View, Equatable {
    let tab: TabModel
    /// Precomputed by the parent so `==` catches recolors and rows don't each
    /// walk every split tree.
    let tmuxBadge: TmuxTabBadge?
    let attentionBadgesEnabled: Bool
    let programIconsEnabled: Bool
    let isHiddenKind: Bool
    let isHighlighted: Bool
    let indentLevel: Int
    let shortcutHint: String?
    let metrics: SidebarMetrics
    let accentTint: Color
    let onClose: () -> Void
    var onHoverChange: ((Bool) -> Void)? = nil
    var previewAnchors: TabHoverPreviewAnchorRegistry? = nil

    // Parent inputs only; observed reads in `body` (including `tab.isSelectedInWindow`)
    // still update live for just the outgoing and incoming rows.
    static func == (lhs: SidebarTabRowItem, rhs: SidebarTabRowItem) -> Bool {
        lhs.tab === rhs.tab
            && lhs.tmuxBadge == rhs.tmuxBadge
            && lhs.attentionBadgesEnabled == rhs.attentionBadgesEnabled
            && lhs.programIconsEnabled == rhs.programIconsEnabled
            && lhs.isHiddenKind == rhs.isHiddenKind
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.indentLevel == rhs.indentLevel
            && lhs.shortcutHint == rhs.shortcutHint
            && lhs.metrics == rhs.metrics
            && lhs.accentTint == rhs.accentTint
            && lhs.previewAnchors === rhs.previewAnchors
            && (lhs.onHoverChange != nil) == (rhs.onHoverChange != nil)
    }

    var body: some View {
        // Split tabs become a slim header with pane cards below.
        let paneCount = tab.splitTree.count
        // Hidden window rows get no pane cards, so they keep the full row.
        let isSplit = paneCount > 1 && !isHiddenKind
        let isSelected = !isHiddenKind && tab.isSelectedInWindow && paneCount <= 1
        let solePane = paneCount == 1 ? tab.splitTree.first : nil
        let agentRow: AgentRowState? = attentionBadgesEnabled ? solePane?.presentation.agentRow : nil
        let focusedPresentation = isSplit ? nil : (tab.focusedPane ?? tab.splitTree.first)?.presentation
        let headerName = isSplit ? Self.splitHeaderName(for: tab) : nil
        SidebarTabRow(
            title: isSplit ? headerName ?? String(localized: "\(paneCount) panes") : tab.title,
            terminalAddress: tab.herdrCoreAddress,
            roamProtocol: tab.activeRoamProtocol,
            tmuxBadge: tmuxBadge,
            tmuxBadgePalette: .currentTheme,
            agentRow: agentRow,
            // Same pane the top tab's logo follows.
            programMark: focusedPresentation?.paneMark
                ?? (programIconsEnabled ? focusedPresentation?.foregroundProgram?.mark : nil),
            // Split headers leave status to their pane cards.
            attentionBadge: attentionBadgesEnabled && !isSplit ? tab.attentionBadge : nil,
            // The agent's own pane's project, not the focused pane's. (id=agent-project)
            contextLine: agentRow?.project,
            splitPaneCount: isSplit ? paneCount : nil,
            isSelected: isSelected,
            isHighlighted: isHighlighted,
            indentLevel: indentLevel,
            shortcutHint: shortcutHint,
            metrics: metrics,
            accentTint: accentTint,
            showsCloseButton: true,
            onClose: onClose,
            onHoverChange: { inside in
                onHoverChange?(inside)
                tab.refreshPaneMenuOnHover(inside)
            },
            previewAnchorTabID: previewAnchors == nil ? nil : tab.id,
            previewAnchors: previewAnchors
        )
        .refreshPaneMenuOnTouch(on: tab)
    }

    /// A name the tab holds apart from its panes' titles, which the cards
    /// already show. Only stable sources, so pane title churn can't flicker it.
    private static func splitHeaderName(for tab: TabModel) -> String? {
        // Read unconditionally: a herdr rename lands here, the controller isn't observable.
        let title = tab.title
        let name: String?
        if let label = tab.rexWindowLabel {
            name = label
        } else if let id = tab.herdrTabId {
            name = HerdrController.controller(forTab: tab)?.tabNames.name(for: id)
        } else if tab.isTmuxWindow {
            // Written only by the controller. (id=tmux-window-title-single-writer)
            name = title
        } else {
            name = nil
        }
        guard let name, !name.isEmpty,
              !tab.splitTree.contains(where: { $0.presentation.title == name }) else { return nil }
        return name
    }
}

/// Observed reads live here so updates invalidate only this card.
private struct SidebarPaneRowItem: View, Equatable {
    let tab: TabModel
    let paneID: UUID
    let onHoverChange: ((Bool) -> Void)?
    let previewAnchors: TabHoverPreviewAnchorRegistry?
    let attentionBadgesEnabled: Bool
    let programIconsEnabled: Bool
    let isHiddenKind: Bool
    let isHighlighted: Bool
    let indentLevel: Int
    let metrics: SidebarMetrics
    let accentTint: Color

    static func == (lhs: SidebarPaneRowItem, rhs: SidebarPaneRowItem) -> Bool {
        lhs.tab === rhs.tab
            && lhs.paneID == rhs.paneID
            && lhs.previewAnchors === rhs.previewAnchors
            && (lhs.onHoverChange != nil) == (rhs.onHoverChange != nil)
            && lhs.attentionBadgesEnabled == rhs.attentionBadgesEnabled
            && lhs.programIconsEnabled == rhs.programIconsEnabled
            && lhs.isHiddenKind == rhs.isHiddenKind
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.indentLevel == rhs.indentLevel
            && lhs.metrics == rhs.metrics
            && lhs.accentTint == rhs.accentTint
    }

    var body: some View {
        let isSelected = !isHiddenKind && tab.isSelectedInWindow && tab.focusedPane?.uuid == paneID
        if let pane = tab.splitTree.first(where: { $0.uuid == paneID }) {
            let presentation = pane.presentation
            let agentRow = attentionBadgesEnabled ? presentation.agentRow : nil
            let paneNumber = tab.splitTree.enumerated()
                .first(where: { $0.element.uuid == paneID })
                .map { $0.offset + 1 }
            let title = presentation.title == "Terminal"
                ? paneNumber.map { String(localized: "Terminal \($0)") } ?? presentation.title
                : presentation.title
            SidebarTabRow(
                title: title,
                agentRow: agentRow,
                programMark: presentation.paneMark
                    ?? (programIconsEnabled ? presentation.foregroundProgram?.mark : nil),
                attentionBadge: attentionBadgesEnabled ? presentation.attentionStatus : nil,
                contextLine: agentRow?.project,
                isSelected: isSelected,
                isHighlighted: isHighlighted,
                indentLevel: indentLevel,
                shortcutHint: nil,
                metrics: metrics,
                accentTint: accentTint,
                showsCloseButton: false,
                onClose: {},
                onHoverChange: { inside in
                    onHoverChange?(inside)
                    tab.refreshPaneMenuOnHover(inside)
                },
                previewAnchorTabID: tab.id,
                previewSource: .sidebarPane(paneID),
                previewAnchors: previewAnchors
            )
            .refreshPaneMenuOnTouch(on: tab)
        }
    }
}

// MARK: - Agent Summary Bar

/// Separate view to scope the `AgentAttentionCenter.revision` read. (id=agent-attention)
private struct SidebarAgentSummaryBar: View {
    let metrics: SidebarMetrics
    let accentTint: Color
    let hasProjects: Bool
    let showsAttention: Bool
    let sortIconName: String
    let sortHelp: String
    let sortIsActive: Bool
    let onCycleSort: () -> Void
    let onOpenInbox: () -> Void

    var body: some View {
        // Registers the Observation dependency; the value itself is meaningless.
        let _ = AgentAttentionCenter.shared.revision
        let hasAgents = showsAttention && !AgentAttentionCenter.shared.globalAgentCounts().isEmpty
        let unread = AgentInboxStore.shared.unreadActions.count
        if hasAgents || hasProjects || unread > 0 {
            HStack(spacing: 6) {
                if hasAgents {
                    Button(action: onOpenInbox) {
                        AttentionRollupSummary(fontSize: metrics.subtitleSize + 1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open Agent Inbox")
                } else if hasProjects {
                    Text("Projects")
                        .font(.system(size: metrics.subtitleSize + 1))
                        .themedDetail()
                }
                Spacer(minLength: 8)
                if unread > 0 {
                    Button(action: onOpenInbox) {
                        HStack(spacing: 3) {
                            Image(systemName: "tray.full")
                            Text("\(unread)").monospacedDigit()
                        }
                        .font(.system(size: metrics.subtitleSize + 1, weight: .medium))
                        .foregroundColor(accentTint)
                        .frame(height: metrics.headerButtonTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open Agent Inbox")
                    .accessibilityLabel(Text("Agent Inbox, \(unread) unread"))
                }
                if hasAgents || hasProjects {
                    Button(action: onCycleSort) {
                        Image(systemName: sortIconName)
                            .font(.system(size: metrics.headerIconSize, weight: .medium))
                            .themedForeground(sortIsActive ? accentTint : .secondary)
                            .frame(width: metrics.headerButtonTarget, height: metrics.headerButtonTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(sortHelp)
                    .accessibilityLabel(sortHelp)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
    }
}

// MARK: - Sidebar Gateway Header Row

/// Same isolation contract as `SidebarTabRowItem`.
private struct SidebarGatewayHeaderItem: View, Equatable {
    let tab: TabModel
    let tabsModel: TabsModel
    let familyID: TabGroupID
    let isHiddenKind: Bool
    let tmuxBadge: TmuxTabBadge?
    let naming: GatewayNaming
    let collapsed: Bool
    let windowCount: Int
    let shortcutHint: String?
    let isHighlighted: Bool
    let indentLevel: Int
    let metrics: SidebarMetrics
    let accentTint: Color
    /// False for herdr, which has no sessions dashboard.
    var showsDashboard: Bool = true
    /// Off in compact layouts so the machine name fits; the long-press menu has both.
    var showsWindowButtons: Bool = true
    /// Server gateways supply their own detail, active state and actions.
    var detailOverride: String? = nil
    var compactDetail: String? = nil
    var isActiveOverride: Bool? = nil
    var leadingSymbol: String? = nil
    /// False where a hidden gateway tab is the normal state, not a choice.
    var dimsWhenHidden = true
    var newWindowHelp: LocalizedStringKey? = nil
    var dashboardHelp: LocalizedStringKey? = nil
    /// Compared because `onTap`'s focus routing captures them.
    let isDocked: Bool
    let staysOpenOnSelect: Bool
    let onToggleCollapse: () -> Void
    let onNewWindow: () -> Void
    let onShowDashboard: () -> Void
    let onClose: () -> Void
    let onTap: () -> Void
    var onHoverChange: ((Bool) -> Void)? = nil
    var previewAnchors: TabHoverPreviewAnchorRegistry? = nil

    @State private var isHovered = false
    @State private var isCloseHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: SidebarGatewayHeaderItem, rhs: SidebarGatewayHeaderItem) -> Bool {
        lhs.tab === rhs.tab
            && lhs.tabsModel === rhs.tabsModel
            && lhs.familyID == rhs.familyID
            && lhs.isHiddenKind == rhs.isHiddenKind
            && lhs.tmuxBadge == rhs.tmuxBadge
            && lhs.naming == rhs.naming
            && lhs.collapsed == rhs.collapsed
            && lhs.windowCount == rhs.windowCount
            && lhs.shortcutHint == rhs.shortcutHint
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.indentLevel == rhs.indentLevel
            && lhs.metrics == rhs.metrics
            && lhs.accentTint == rhs.accentTint
            && lhs.showsDashboard == rhs.showsDashboard
            && lhs.showsWindowButtons == rhs.showsWindowButtons
            && lhs.detailOverride == rhs.detailOverride
            && lhs.compactDetail == rhs.compactDetail
            && lhs.isActiveOverride == rhs.isActiveOverride
            && lhs.leadingSymbol == rhs.leadingSymbol
            && lhs.dimsWhenHidden == rhs.dimsWhenHidden
            && lhs.isDocked == rhs.isDocked
            && lhs.staysOpenOnSelect == rhs.staysOpenOnSelect
            && lhs.previewAnchors === rhs.previewAnchors
            && (lhs.onHoverChange != nil) == (rhs.onHoverChange != nil)
    }

    var body: some View {
        let isSelected = !isHiddenKind && tab.isSelectedInWindow
        let isActive = isActiveOverride ?? (tabsModel.selectedGroupID == familyID)
        // The tab's observable mirror; TmuxController isn't observable.
        let session = tab.tmuxSessionName ?? tab.herdrSessionName
        let title = naming.machine ?? session ?? tab.title
        let detail = detailOverride
            ?? Self.detail(session: naming.machine == nil ? nil : session, windowCount: windowCount)
        let isHidden = dimsWhenHidden && tab.isHiddenTmuxWindow

        HStack(spacing: 8) {
            Button(action: onToggleCollapse) {
                Image(systemName: "chevron.right")
                    .font(.system(size: metrics.rowIconSize - 1, weight: .semibold))
                    .themedDetail()
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let tmuxBadge {
                TmuxTabBadgeView(badge: tmuxBadge, palette: .currentTheme)
            }

            // Machine on its own line so neither it nor the session truncates.
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    // Stands in for a machine name, matching the Local Shell group icon.
                    if let leadingSymbol {
                        // How a Rex server is reached: this machine, SSH, a tailnet, a pairing.
                        Image(systemName: leadingSymbol)
                            .font(.system(size: metrics.rowIconSize - 1))
                            .themedDetail()
                    } else if naming.isLocal {
                        Image(systemName: "terminal")
                            .font(.system(size: metrics.rowIconSize - 1))
                            .themedDetail()
                    }
                    Text(title)
                        .font(.system(size: metrics.titleSize, weight: isSelected ? .semibold : .medium))
                        .themedForeground(isActive ? .primary : .secondary)
                        .lineLimit(metrics.titleLineLimit)
                }
                if !detail.isEmpty {
                    // Keep the transport and count when the shortcut and
                    // window buttons leave little room for a session name.
                    ViewThatFits(in: .horizontal) {
                        Text(detail).fixedSize(horizontal: true, vertical: false)
                        Text(compactDetail ?? detail).truncationMode(.middle)
                    }
                    .font(.system(size: metrics.subtitleSize))
                    .themedDetail()
                    .lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([
                isHidden ? String(localized: "Hidden", comment: "Sidebar: accessibility prefix for a hidden gateway row") : nil,
                naming.isLocal ? String(localized: "Local Shell", comment: "Connection type: local terminal shell") : nil,
                title,
                detail.isEmpty ? nil : detail,
            ].compactMap { $0 }.joined(separator: ", "))

            Spacer(minLength: 4)

            if let shortcutHint {
                SidebarShortcutHint(text: shortcutHint, metrics: metrics)
            }

            HStack(spacing: 4) {
                if showsWindowButtons {
                    Button(action: onNewWindow) {
                        Image(systemName: "plus.square.on.square")
                            .font(.system(size: metrics.rowIconSize, weight: .medium))
                            .foregroundColor(accentTint)
                            .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
                    .help(newWindowHelp ?? (showsDashboard ? "New tmux window" : "New herdr tab"))

                    if showsDashboard {
                        Button(action: onShowDashboard) {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: metrics.rowIconSize, weight: .medium))
                                .foregroundColor(accentTint)
                                .frame(width: metrics.rowButtonTarget, height: metrics.rowButtonTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
                        .help(dashboardHelp ?? "tmux sessions")
                    }
                }

                SidebarRowCloseButton(
                    isCloseHovered: $isCloseHovered,
                    iconSize: metrics.closeIconSize,
                    target: metrics.rowButtonTarget,
                    action: onClose
                )
                .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
            }
        }
        .opacity(isHidden ? 0.55 : 1)
        .padding(.horizontal, 8)
        .padding(.leading, CGFloat(indentLevel) * metrics.indentStep)
        .frame(height: detail.isEmpty ? metrics.tabRowHeight : metrics.gatewayRowHeight)
        .contentShape(Rectangle())
        .background(
            SidebarRowHoverBackground(
                fill: backgroundFill(isActive: isActive),
                isHovered: isHovered && !isActive && !isHighlighted,
                reduceMotion: reduceMotion
            )
        )
        .background(
            Group {
                if let previewAnchors {
                    TabHoverPreviewAnchor(tabID: tab.id, source: .sidebar, registry: previewAnchors)
                }
            }
        )
        .onHover { hovering in
            isHovered = hovering
            if !hovering { isCloseHovered = false }
            onHoverChange?(hovering)
        }
        .onTapGesture(perform: onTap)
    }

    private func backgroundFill(isActive: Bool) -> Color {
        if isHighlighted { return accentTint.opacity(0.22) }
        if isActive { return accentTint.opacity(0.10) }
        return Color.primary.opacity(0.04)
    }

    static func detail(session: String?, windowCount: Int) -> String {
        let windows: String? = switch windowCount {
        case 0: nil
        case 1: String(localized: "1 window")
        default: String(localized: "\(windowCount) windows")
        }
        return TabOrderRules.scopeTitle(components: [session, windows], fallback: "")
    }
}

private struct SidebarShortcutHint: View {
    let text: String
    let metrics: SidebarMetrics

    var body: some View {
        Text(text)
            .font(.system(size: metrics.hintSize, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

/// Also drawn with sample data by `AgentSettingsPreview`.
struct SidebarTabRow: View {
    @Environment(\.sheetThemeColors) private var theme

    private var labels: ThemeContrast.Labels? {
        guard let theme, let labels = theme.labels else { return nil }
        if isSelected || isHighlighted {
            return ThemeContrast.Labels(on: backgroundFill.composited(over: theme.background))
        }
        if isHovered {
            return ThemeContrast.Labels(on: labels.primary.opacity(0.06).composited(over: theme.background))
        }
        return labels
    }

    let title: String
    var terminalAddress: String? = nil
    var roamProtocol: MainView.RoamProtocol = .none
    var tmuxBadge: TmuxTabBadge? = nil
    var tmuxBadgePalette: TmuxTabBadgePalette = .fallback
    /// Non-nil makes an agent row, laid out by `metrics.agentRowStyle`. (id=agent-attention)
    var agentRow: AgentRowState? = nil
    /// Shell or program logo, shown only on one-line rows; the others carry their own.
    var programMark: BrandMark? = nil
    /// Dot shown only on one-line rows; the others show status on a detail line.
    var attentionBadge: AgentAttentionStatus? = nil
    var contextLine: AgentProjectIdentity? = nil
    /// Non-nil makes a split tab's slim header; its pane cards carry the titles.
    var splitPaneCount: Int? = nil
    let isSelected: Bool
    var isHighlighted: Bool = false
    var indentLevel: Int = 0
    let shortcutHint: String?
    let metrics: SidebarMetrics
    /// See `VerticalTabSidebar.accentTint`.
    let accentTint: Color
    var showsCloseButton: Bool = true
    let onClose: () -> Void
    var onHoverChange: ((Bool) -> Void)? = nil
    var previewAnchorTabID: UUID? = nil
    var previewSource: TabHoverPreviewSource = .sidebar
    var previewAnchors: TabHoverPreviewAnchorRegistry? = nil

    @State private var isHovered = false
    @State private var isCloseHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let labels = labels
        return Group {
            if let agentRow, metrics.agentRowStyle == .card {
                VStack(alignment: .leading, spacing: 2) {
                    agentStatusLine(agentRow, labels)
                        .opacity(recedingOpacity)
                    mainLine(labels)
                    agentContextFooter(agentRow, labels)
                        .opacity(recedingOpacity)
                }
            } else if let agentRow, metrics.agentRowStyle == .twoLines {
                VStack(alignment: .leading, spacing: 2) {
                    mainLine(labels)
                    agentDetailLine(agentRow, labels)
                        .opacity(recedingOpacity)
                }
            } else {
                mainLine(labels)
            }
        }
        .padding(.leading, metrics.rowLeadingInset + CGFloat(indentLevel) * metrics.indentStep)
        .padding(.trailing, metrics.rowTrailingInset)
        .environment(\.themeLabels, labels)
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .background(
            SidebarRowHoverBackground(
                fill: backgroundFill,
                isHovered: isHovered && !isSelected && !isHighlighted,
                reduceMotion: reduceMotion
            )
        )
        .background(
            Group {
                if let previewAnchors, let previewAnchorTabID {
                    TabHoverPreviewAnchor(tabID: previewAnchorTabID, source: previewSource, registry: previewAnchors)
                }
            }
        )
        .onHover { hovering in
            isHovered = hovering
            if !hovering { isCloseHovered = false }
            onHoverChange?(hovering)
        }
    }

    // MARK: Card lines

    private func agentStatusLine(_ row: AgentRowState, _ labels: ThemeContrast.Labels?) -> some View {
        HStack(spacing: 5) {
            AttentionStatusDotView(status: row.status, size: 7)
            Text(row.agentDisplayName ?? row.agentID ?? "agent")
                .font(.system(size: metrics.subtitleSize, weight: .medium))
                .foregroundColor(labels?.detail ?? .secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            AgentStatusLabel(row: row, fontSize: metrics.subtitleSize)
        }
    }

    /// The branch truncates before the project; no project leaves a blank line.
    private func agentContextFooter(_ row: AgentRowState, _ labels: ThemeContrast.Labels?) -> some View {
        HStack(spacing: 5) {
            if let contextLine {
                agentContext(contextLine, labels)
            }
            Spacer(minLength: 4)
            // A logo needs a little more room than a glyph to stay legible.
            AgentBrandMark(agentID: row.agentID, size: metrics.subtitleSize + 1)
                .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
        }
    }

    /// The card's two detail lines in one: the project stands in for the
    /// agent's name, which the logo already gives.
    private func agentDetailLine(_ row: AgentRowState, _ labels: ThemeContrast.Labels?) -> some View {
        HStack(spacing: 5) {
            AttentionStatusDotView(status: row.status, size: 7)
            if let contextLine {
                agentContext(contextLine, labels)
            } else {
                Text(row.agentDisplayName ?? row.agentID ?? "agent")
                    .font(.system(size: metrics.subtitleSize, weight: .medium))
                    .foregroundColor(labels?.detail ?? .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            AgentStatusLabel(row: row, fontSize: metrics.subtitleSize)
            AgentBrandMark(agentID: row.agentID, size: metrics.subtitleSize + 1)
                .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
        }
    }

    @ViewBuilder
    private func agentContext(_ context: AgentProjectIdentity, _ labels: ThemeContrast.Labels?) -> some View {
        Text(context.label)
            .font(.system(size: metrics.subtitleSize))
            .foregroundColor(labels?.detail ?? .secondary.opacity(0.8))
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)

        if let branch = context.branch, !branch.isEmpty {
            Text("·")
                .font(.system(size: metrics.subtitleSize))
                .foregroundColor(labels?.secondary ?? .secondary.opacity(0.5))
            Text(branch)
                .font(.system(size: metrics.subtitleSize))
                .foregroundColor(labels?.secondary ?? .secondary.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    /// One-line agent rows carry their status and logo on the title line.
    private var showsInlineAgentMarks: Bool {
        agentRow == nil || metrics.agentRowStyle == .oneLine
    }

    /// The title is either the tab's own name or the pane count.
    private static func splitAccessibilityLabel(title: String, paneCount: Int) -> String {
        let count = String(localized: "\(paneCount) panes")
        let parts = [String(localized: "Split tab", comment: "Sidebar: accessibility prefix for a split tab's header row"),
                     title == count ? nil : title, count]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    private var rowHeight: CGFloat {
        if splitPaneCount != nil { return metrics.sectionHeaderHeight(inset: 10) }
        return agentRow != nil ? metrics.agentRowHeight : metrics.tabRowHeight
    }

    private func mainLine(_ labels: ThemeContrast.Labels?) -> some View {
        let status = showsInlineAgentMarks ? agentRow?.status ?? attentionBadge : nil
        return HStack(spacing: metrics.rowItemSpacing) {
            if splitPaneCount != nil {
                Image(systemName: "square.split.2x1")
                    .font(.system(size: metrics.rowIconSize - 1))
                    .foregroundColor(labels?.detail ?? .secondary)
                    .accessibilityHidden(true)
            } else if status == nil || !metrics.mergesRowDots {
                Circle()
                    .fill(isSelected ? accentTint : Color.primary.opacity(0.25))
                    .frame(width: 6, height: 6)
                    .opacity(recedingOpacity)
            }

            if let status {
                AttentionStatusDotView(status: status, size: 7)
                    .opacity(recedingOpacity)
            }

            RoamTabBadgeView(roamProtocol: roamProtocol)
                .opacity(recedingOpacity)

            if let tmuxBadge {
                TmuxTabBadgeView(badge: tmuxBadge, palette: tmuxBadgePalette)
                    .opacity(recedingOpacity)
            }

            if showsInlineAgentMarks {
                if let programMark {
                    AgentBrandMark(mark: programMark, size: metrics.subtitleSize + 1)
                } else if let agentRow {
                    AgentBrandMark(agentID: agentRow.agentID, size: metrics.subtitleSize + 1)
                }
            }

            // Titles never recede; only agent metadata does.
            if let splitPaneCount {
                Text(title)
                    .font(.system(size: metrics.subtitleSize + 1, weight: .medium))
                    .foregroundColor(labels?.detail ?? .secondary)
                    .lineLimit(1)
                    .accessibilityLabel(Self.splitAccessibilityLabel(title: title, paneCount: splitPaneCount))
            } else {
                Text(title)
                    .font(.system(size: metrics.titleSize, weight: titleWeight))
                    .foregroundColor(labels?.primary ?? .primary)
                    .lineLimit(metrics.titleLineLimit)
                if let terminalAddress {
                    Text(terminalAddress)
                        .font(.system(size: metrics.subtitleSize, design: .monospaced))
                        .foregroundColor(labels?.detail ?? .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            // Without a shortcut or close button, the title runs to the row's edge.
            if shortcutHint != nil || showsCloseButton {
                Spacer(minLength: 0)
            }

            if let hint = shortcutHint {
                SidebarShortcutHint(text: hint, metrics: metrics)
                    .opacity(recedingOpacity)
            }

            if showsCloseButton {
                SidebarRowCloseButton(
                    isCloseHovered: $isCloseHovered,
                    iconSize: metrics.closeIconSize,
                    target: metrics.rowButtonTarget,
                    action: onClose
                )
                .opacity(recedingOpacity)
                .frame(width: metrics.trailingAccessoryWidth, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Unread work reads bolder even when unselected (t3code).
    private var titleWeight: Font.Weight {
        if isSelected { return .semibold }
        if agentRow?.unread == true { return .semibold }
        return .regular
    }

    private var recedingOpacity: Double {
        theme?.labels == nil && recedes ? 0.72 : 1
    }

    private var recedes: Bool {
        guard let agentRow, !isSelected, !isHighlighted else { return false }
        if agentRow.unread { return false }
        switch agentRow.status {
        case .working, .idle, .unknown: return true
        case .paused, .blocked, .failed, .done: return false
        }
    }

    private var backgroundFill: Color {
        if isHighlighted { return accentTint.opacity(0.22) }
        if isSelected { return accentTint.opacity(0.12) }
        return .clear
    }
}

/// One row's part of an outline around a group of rows.
private struct SidebarRowOutline: Equatable {
    let starts: Bool
    let ends: Bool
}

/// Insets a row inside its outlines and draws its stretch of each. Drawn per
/// row, since the list is lazy.
private struct SidebarRowOutlines: ViewModifier {
    let outlines: [SidebarRowOutline]
    let metrics: SidebarMetrics

    func body(content: Content) -> some View {
        let step = metrics.outlineInset
        content
            .padding(.horizontal, CGFloat(outlines.count) * step)
            .padding(.top, CGFloat(outlines.count(where: \.starts)) * step)
            .padding(.bottom, CGFloat(outlines.count(where: \.ends)) * step)
            .background {
                ForEach(outlines.indices, id: \.self) { index in
                    let outer = outlines[..<index]
                    OutlineSlice(outline: outlines[index], radius: max(4, 10 - 2 * CGFloat(index)), overlap: metrics.rowSpacing)
                        .stroke(Color.primary.opacity(0.2), lineWidth: 1)
                        .padding(.horizontal, CGFloat(index) * step + 0.5)
                        .padding(.top, CGFloat(outer.count(where: \.starts)) * step + (outlines[index].starts ? 0.5 : 0))
                        .padding(.bottom, CGFloat(outer.count(where: \.ends)) * step + (outlines[index].ends ? 0.5 : 0))
                }
            }
    }

    private struct OutlineSlice: Shape {
        let outline: SidebarRowOutline
        let radius: CGFloat
        /// Reaches across the gap to the next row.
        let overlap: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let bottom = rect.maxY + (outline.ends ? 0 : overlap)
            let r = min(radius, rect.width / 2, rect.height / 2)
            // Up the left side, across a starting row's top, down the right.
            path.move(to: CGPoint(x: rect.minX, y: outline.ends ? bottom - r : bottom))
            if outline.starts {
                path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: r)
                path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: bottom), radius: r)
            } else {
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: outline.ends ? bottom - r : bottom))
            if outline.ends {
                path.addArc(tangent1End: CGPoint(x: rect.maxX, y: bottom), tangent2End: CGPoint(x: rect.minX, y: bottom), radius: r)
                path.addArc(tangent1End: CGPoint(x: rect.minX, y: bottom), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
            }
            return path
        }
    }
}

/// Only the hover layer animates.
private struct SidebarRowHoverBackground: View {
    let fill: Color
    let isHovered: Bool
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(fill)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .opacity(isHovered ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

/// Close glyph with the integrated tab's hover disc behind it.
private struct SidebarRowCloseButton: View {
    @Binding var isCloseHovered: Bool
    let iconSize: CGFloat
    let target: CGFloat
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .light ? 0.10 : 0.14))
                    .frame(width: min(20, target), height: min(20, target))
                    .opacity(isCloseHovered ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isCloseHovered)

                Image(systemName: "xmark")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundColor(isCloseHovered ? .primary : .secondary.opacity(0.7))
            }
            .frame(width: target, height: target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isCloseHovered = $0 }
    }
}
