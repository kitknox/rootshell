//
//  TabBar.swift
//  rootshell
//
//  Tab bar view extracted from MainView. Per-tab reads
//  (`tab.title`, `tab.connectionHealth`, `tab.activeRoamProtocol`)
//  happen inside `TabBarItem.body`, a real `View` struct rendered for
//  each tab. SwiftUI establishes a per-instance Observation scope on
//  each `TabBarItem`, so a title or health change on tab N invalidates
//  only that one item's body — not `TabBar.body`, not `MainView.body`,
//  and not its sibling tabs. This is what keeps drag/open/close/select
//  animations smooth: the bar's animation transaction isn't disrupted
//  mid-flight by an OSC 0/2 title burst on a different tab.
//
//  An earlier design rendered each tab through a `@ViewBuilder` method
//  (`tabButton(for:index:...)`) invoked from `ForEach`. SwiftUI does
//  NOT establish per-child Observation scopes for `@ViewBuilder` method
//  call sites, so per-tab reads registered against the parent body. The
//  workaround was an aggregator read at TabBar.body scope, which fixed
//  inactive-tab title staleness by invalidating the entire ForEach on
//  every per-tab change. Real `TabBarItem` View structs scope cleanly
//  and do not need that workaround.
//

import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Content-aware tab sizing

@MainActor
enum TabBarSizingPolicy {
    struct Item: Equatable {
        let hasTmuxBadge: Bool
        let hasAgentLogo: Bool
        let hasAttentionBadge: Bool
        let hasThemeOverride: Bool
        let shortcut: String?
    }

    struct Decision: Equatable {
        let mode: MainView.TabBarDisplayMode
        let equalTabWidth: CGFloat
        let singleTabWidth: CGFloat
        let scrollingTabWidth: CGFloat
    }

    static func decision(
        availableWidth: CGFloat,
        items: [Item],
        style: TopTabStyle = .pills,
        usesCompactSpacing: Bool = false
    ) -> Decision {
        guard let first = items.first else {
            return Decision(mode: .singleTab, equalTabWidth: 0, singleTabWidth: 0, scrollingTabWidth: 0)
        }

        if style.usesEqualWidthTabs || usesCompactSpacing {
            let tabCount = CGFloat(items.count)
            let equalWidth = availableWidth / max(tabCount, 1)
            let resolvedWidth = min(integratedMaximumWidth, equalWidth)
            let requiredWidth = min(
                integratedMaximumWidth,
                max(
                    integratedMinimumFloorWidth,
                    items.map(integratedReadableMinimumWidth(for:)).max()
                        ?? integratedMinimumFloorWidth
                )
            )

            if items.count == 1 {
                return Decision(
                    mode: .singleTab,
                    equalTabWidth: resolvedWidth,
                    singleTabWidth: resolvedWidth,
                    scrollingTabWidth: min(
                        integratedMaximumWidth,
                        max(requiredWidth, resolvedWidth)
                    )
                )
            }

            if equalWidth >= requiredWidth {
                return Decision(
                    mode: .equalWidth,
                    equalTabWidth: resolvedWidth,
                    singleTabWidth: 0,
                    scrollingTabWidth: resolvedWidth
                )
            }

            return Decision(
                mode: .scrolling,
                equalTabWidth: 0,
                singleTabWidth: 0,
                scrollingTabWidth: requiredWidth
            )
        }

        if items.count == 1 {
            let defaultWidth = availableWidth * 0.8
            let minimumWidth = readableMinimumWidth(for: first)
            let width = min(availableWidth, max(defaultWidth, minimumWidth))
            return Decision(
                mode: .singleTab,
                equalTabWidth: width,
                singleTabWidth: width,
                scrollingTabWidth: min(width, scrollingMaximumWidth)
            )
        }

        let equalTabSpacing: CGFloat = 4
        let equalAvailableWidth = max(0, availableWidth - (CGFloat(items.count - 1) * equalTabSpacing))
        let equalWidth = equalAvailableWidth / CGFloat(max(items.count, 1))
        let requiredWidth = max(minimumFloorWidth, items.map(readableMinimumWidth(for:)).max() ?? minimumFloorWidth)
        let mode: MainView.TabBarDisplayMode = equalWidth >= requiredWidth ? .equalWidth : .scrolling
        let scrollWidth = min(scrollingMaximumWidth, max(requiredWidth, minimumFloorWidth))

        return Decision(
            mode: mode,
            equalTabWidth: equalWidth,
            singleTabWidth: 0,
            scrollingTabWidth: scrollWidth
        )
    }

    static func singleTabWidth(
        availableWidth: CGFloat,
        item: Item,
        title: String,
        showHealthIndicator: Bool,
        healthRTTMilliseconds: Double?
    ) -> CGFloat {
        let defaultWidth = availableWidth * 0.8
        let minimumWidth = ceil(
            chromeWidth
                + metadataWidth(for: item)
                + titleWidth(title)
                + singleTabHealthWidth(
                    showHealthIndicator: showHealthIndicator,
                    rttMilliseconds: healthRTTMilliseconds
                )
        )
        return min(availableWidth, max(defaultWidth, minimumWidth))
    }

    private static var minimumFloorWidth: CGFloat {
        #if os(visionOS)
        return 180
        #elseif targetEnvironment(macCatalyst)
        return 120
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? 160 : 120
        #endif
    }

    private static var integratedMinimumFloorWidth: CGFloat {
        #if os(visionOS)
        return 180
        #elseif targetEnvironment(macCatalyst)
        return 120
        #else
        return 160
        #endif
    }

    private static let integratedMaximumWidth: CGFloat = 240

    private static var readableTitleBudget: CGFloat {
        #if os(visionOS)
        return 96
        #elseif targetEnvironment(macCatalyst)
        return 72
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? 84 : 72
        #endif
    }

    private static var scrollingMaximumWidth: CGFloat {
        #if os(visionOS)
        return 280
        #elseif targetEnvironment(macCatalyst)
        return 240
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? 220 : 240
        #endif
    }

    private static func readableMinimumWidth(for item: Item) -> CGFloat {
        ceil(chromeWidth + metadataWidth(for: item) + readableTitleBudget)
    }

    private static func integratedReadableMinimumWidth(for item: Item) -> CGFloat {
        ceil(integratedChromeWidth + metadataWidth(for: item) + readableTitleBudget)
    }

    /// Fixed integrated-tab layout outside the title itself: leading inset,
    /// title/close spacing, the 44pt close target, and trailing inset.
    /// Mirrors the insets applied in `TabButton.body`'s integrated branch.
    private static var integratedChromeWidth: CGFloat {
        (TabMetrics.horizontalPadding + 11) + 4 + 44 + 9
    }

    private static var chromeWidth: CGFloat {
        #if os(visionOS)
        return (TabMetrics.horizontalPadding * 2) + TabMetrics.closeButtonSize + 8
        #else
        return (TabMetrics.titleInnerPadding * 2) + (TabMetrics.horizontalPadding * 2)
        #endif
    }

    private static func metadataWidth(for item: Item) -> CGFloat {
        var widths: [CGFloat] = []

        if item.hasTmuxBadge {
            widths.append(18)
        }
        if item.hasAgentLogo {
            widths.append(14)
        }
        if item.hasAttentionBadge {
            widths.append(8)
        }
        if item.hasThemeOverride {
            widths.append(12)
        }
        if let shortcut = item.shortcut {
            widths.append(shortcutWidth(shortcut))
        }

        let titleElementCount = 1
        let spacing = CGFloat(max(0, widths.count + titleElementCount - 1)) * 6
        return widths.reduce(0, +) + spacing
    }

    private static func titleWidth(_ title: String) -> CGFloat {
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: TabMetrics.titleFontSize, weight: .medium)
        return (title as NSString).size(withAttributes: [.font: font]).width
        #else
        return CGFloat(title.count) * TabMetrics.titleFontSize * 0.6
        #endif
    }

    private static func singleTabHealthWidth(
        showHealthIndicator: Bool,
        rttMilliseconds: Double?
    ) -> CGFloat {
        guard showHealthIndicator else { return 0 }

        var width: CGFloat = 6 // status dot
        if let rttMilliseconds {
            #if canImport(UIKit)
            let font = UIFont.monospacedSystemFont(
                ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
                weight: .regular
            )
            let text = "\(Int(rttMilliseconds))ms"
            width += 4 + (text as NSString).size(withAttributes: [.font: font]).width
            #else
            width += 4 + CGFloat("\(Int(rttMilliseconds))ms".count) * 7
            #endif
        }

        return width + 6 // spacing between title/metadata and indicator
    }

    private static var shortcutWidthCache: [String: CGFloat] = [:]

    private static func shortcutWidth(_ shortcut: String) -> CGFloat {
        if let cached = shortcutWidthCache[shortcut] {
            return cached
        }
        let width: CGFloat
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: 11, weight: .regular)
        width = (shortcut as NSString).size(withAttributes: [.font: font]).width
        #else
        width = CGFloat(shortcut.count) * 7
        #endif
        shortcutWidthCache[shortcut] = width
        return width
    }

}

struct TabBar: View {

    // MARK: - Pre-resolved per-body inputs from MainView

    let theme: ResolvedTabBarTheme
    let availableWidth: CGFloat
    let style: TopTabStyle
    let usesCompactSpacing: Bool
    var position: TabBarPosition = .top
    @Binding var selectedStyleRawValue: String

    // MARK: - Structural / references

    /// `tabsModel.tabs` is read inside this view's body — that is the
    /// whole point of the extraction. With the read happening here,
    /// per-tab Observation registers on `TabBar.body`, not on
    /// `MainView.body`.
    let tabsModel: TabsModel
    @Binding var selectedTabIndex: Int
    let windowId: String
    let usesTitlebarTabs: Bool
    let sshHealthMonitoringEnabled: Bool
    let tabNamespace: Namespace.ID
    let canAcceptWindowTransferDrop: Bool
    let suppressSelectionAnimation: Bool
    /// Rounded Panes: where the tabs start, past the pinned sidebar card. The
    /// scope menu may sit over the sidebar and counts toward it.
    var tabsLeadingInset: CGFloat = 0
    var scopeMenuLeadingInset: CGFloat = 0

    // MARK: - State propagated up

    @Binding var wigglingTabIds: Set<UUID>
    let tabFrames: TabFramesStore

    // MARK: - Actions / lookups

    /// Closures bound to MainView state. Captured at construction and
    /// invoked from button taps, context menus, and drag completions.
    let onCloseTab: (Int) -> Void
    let onMoveTab: (Int, Int) -> Void
    let onSelectTab: (Int) -> Void
    let keyboardShortcut: (Int) -> String?
    let onTabHover: (UUID, Bool) -> Void
    /// Where each tab's hover preview card anchors (nil: previews off).
    let previewAnchors: TabHoverPreviewAnchorRegistry?
    let tabHasThemeOverride: (UUID) -> Bool
    let onClearThemeOverride: (UUID) -> Void
    let onShowConnectionInfo: (TabModel) -> Void
    /// Predicate: should the "Transfer to Nearby Device…" item appear in this
    /// tab's context menu? Evaluated lazily when the menu is presented, so the
    /// per-tab roam/session walk does not run during normal ForEach rendering.
    let canTransferToNearby: (TabModel) -> Bool
    let onTransferToNearby: (TabModel) -> Void
    let onMoveTabToNewWindow: (TabModel) -> Void
    let onMoveTabsToNewWindow: ([UUID]) -> Void
    /// Create a new tmux window in this tab's gateway/session. Only shown on
    /// tmux control-mode window tabs (`tab.isTmuxWindow`), never the gateway.
    let onNewTmuxWindow: (TabModel) -> Void
    /// Open the tmux session dashboard for this tab's gateway. Shown on the
    /// gateway tab and on tmux window tabs.
    let onShowTmuxSessions: (TabModel) -> Void
    /// Resolve the tmux controller backing a tab (MainView's
    /// `tmuxControllerForTab`). Used by the shared tmux menu items
    /// (rename, move-to-session, hide, detach).
    let tmuxController: (TabModel) -> TmuxController?

    // MARK: - User preferences

    /// The selection slide. Scrolls that follow a selection share it so the
    /// active tab and the strip move as one.
    static let selectionAnimation = Animation.spring(response: 0.3, dampingFraction: 0.7)

    @Setting(Settings.Tabs.barAnimationsDisabled) private var tabBarAnimationsDisabled
    @Setting(Settings.Tabs.showScopeMenu) private var showTabScopeMenu
    @Setting(Settings.Tabs.scopeMenuSize) private var scopeMenuSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Dialog state

    /// Rename/detach dialog state for the shared tmux menu items
    /// (TmuxTabMenu.swift). TabBar is a stable child of MainView, so this
    /// @State persists across menu presentations.
    @State private var tmuxDialogs = TmuxTabDialogCoordinator()
    @State private var herdrDialogs = HerdrTabDialogCoordinator()

    /// Gates the attention dot on tabs. (id=agent-attention)
    @Setting(Settings.CodingAgents.attentionBadges) private var attentionBadgesEnabled
    @Setting(Settings.Tabs.programIcons) private var programIconsEnabled

    /// Logo for the focused pane: its agent, under the same gate as the dot,
    /// else its shell or program, under its own toggle.
    private func logoMark(for tab: TabModel) -> BrandMark? {
        tab.logoMark(agentMarks: attentionBadgesEnabled, programIcons: programIconsEnabled)
    }

    // MARK: - Body

    var body: some View {
        let tabs = tabsModel.tabs
        let navigationTabs = tabsModel.navigationTabs
        let gatewayOwnerIDs = tabsModel.activeGatewayOwnerIDs
        let decision = sizingDecision(navigationTabs: navigationTabs, gatewayOwnerIDs: gatewayOwnerIDs)
        Group {
            switch decision.mode {
            case .singleTab:
                singleTabView(
                    width: decision.singleTabWidth,
                    navigationTabs: navigationTabs,
                    gatewayOwnerIDs: gatewayOwnerIDs
                )
            case .equalWidth:
                equalWidthView(
                    tabWidth: decision.equalTabWidth,
                    navigationTabs: navigationTabs,
                    gatewayOwnerIDs: gatewayOwnerIDs
                )
            case .scrolling:
                scrollingView(
                    tabWidth: decision.scrollingTabWidth,
                    tabs: tabs,
                    navigationTabs: navigationTabs,
                    gatewayOwnerIDs: gatewayOwnerIDs
                )
            }
        }
        // GeometryReader places an intrinsic-height child at its top edge.
        // Fill the 44pt track and use `.leading` (vertically centered) so a
        // 32pt pill aligns with the full-height add/settings controls.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tmuxTabDialogs(coordinator: tmuxDialogs, controller: tmuxController)
        .herdrTabDialogs(coordinator: herdrDialogs)
        .overlay {
            if canAcceptWindowTransferDrop {
                Color.clear
                    .contentShape(Rectangle())
                    .onDrop(
                        of: [TabTransferCoordinator.dragUTType],
                        delegate: WindowTabTransferDropDelegate(
                            windowId: windowId,
                            insertionIndex: {
                                tabsModel.selectedTabID
                                    .flatMap { tabsModel.index(of: $0) }
                                    .map { $0 + 1 }
                            },
                            groupOverride: {
                                tabsModel.isGroupedModeEnabled ? tabsModel.activeGroupID : nil
                            },
                            isWindowFocused: {
                                true
                            }
                        )
                    )
            }
        }
        // Warm each gateway's session cache so the "Move to Session"
        // context-menu picker (a synchronous ViewBuilder) has data — the
        // same warm-up the vertical sidebar does on appear.
        .onAppear { warmTmuxSessionCaches() }
        .onChange(of: tabsModel.tabs.count) { _, _ in warmTmuxSessionCaches() }
    }

    private func warmTmuxSessionCaches() {
        for tab in tabsModel.tabs where tab.isTmuxGateway {
            tmuxController(tab)?.refreshSessionsCache()
        }
    }

    private func sizingDecision(
        navigationTabs: [TabModel],
        gatewayOwnerIDs: [UUID]
    ) -> TabBarSizingPolicy.Decision {
        let items = navigationTabs.enumerated().map { navIndex, tab in
            sizingItem(for: tab, navigationIndex: navIndex, gatewayOwnerIDs: gatewayOwnerIDs)
        }
        return TabBarSizingPolicy.decision(
            availableWidth: max(0, availableWidth - scopeMenuLead - activeScopeMenuWidth - cardGutterWidth),
            items: items,
            style: style,
            usesCompactSpacing: usesCompactSpacing
        )
    }

    private var activeScopeMenuWidth: CGFloat {
        guard showTabScopeMenu,
              tabsModel.orderProjection.mode != .flat,
              let title = tabsModel.orderProjection.activeScopeTitle else { return 0 }
        return scopeMenuSize.labelWidth(for: title)
    }

    private func sizingItem(
        for tab: TabModel,
        navigationIndex: Int,
        gatewayOwnerIDs: [UUID]
    ) -> TabBarSizingPolicy.Item {
        let tmuxBadge = TmuxTabBadgeResolver.badge(for: tab, gatewayOwnerIDs: gatewayOwnerIDs)
        let hasAgentLogo = logoMark(for: tab) != nil
        return TabBarSizingPolicy.Item(
            hasTmuxBadge: tmuxBadge != nil && !(hasAgentLogo && tmuxBadge?.yieldsToAgentLogo == true),
            hasAgentLogo: hasAgentLogo,
            hasAttentionBadge: attentionBadgesEnabled && tab.attentionBadge != nil,
            hasThemeOverride: tabHasThemeOverride(tab.id),
            shortcut: keyboardShortcut(navigationIndex)
        )
    }

    // MARK: - Per-tab building blocks (used by all three modes)

    /// Build a `TabBarItem` for the given tab. Per-tab Observation reads
    /// (`title`, `connectionHealth`, `activeRoamProtocol`) live inside
    /// `TabBarItem.body`, not here.
    private func tabItem(
        for tab: TabModel,
        index: Int,
        navigationIndex: Int,
        isOnly: Bool,
        gatewayOwnerIDs: [UUID],
        tabWidth: CGFloat
    ) -> TabBarItem {
        let tmuxBadge = TmuxTabBadgeResolver.badge(for: tab, gatewayOwnerIDs: gatewayOwnerIDs)
        return TabBarItem(
            tab: tab,
            index: index,
            tmuxBadge: tmuxBadge,
            // Precomputed badge tint. The rendered color comes from the theme
            // palette (`themeColors.palette` / accent / `baseColor` / isLight via
            // `TmuxTabBadgePalette`), which the other compared theme fields do
            // NOT cover — a palette-only custom-theme edit reloads the theme and
            // changes this without touching selected/unselected/text colors.
            // Stored so `==` compares the actual color and can't skip a stale
            // badge. (Body still renders from the live palette → identical color.)
            tmuxBadgeColor: tmuxBadge?.color(in: TmuxTabBadgePalette(theme: theme)),
            // Attention dot input. Stored (not derived in the item's body) so
            // `==` compares it — a rollup change must re-render even when
            // every other parent-side input is unchanged. (id=agent-attention)
            attentionBadge: attentionBadgesEnabled ? tab.attentionBadge : nil,
            logoMark: logoMark(for: tab),
            isSelected: index == selectedTabIndex,
            isOnly: isOnly,
            theme: theme,
            tabNamespace: tabNamespace,
            isWiggling: wigglingTabIds.contains(tab.id),
            sshHealthMonitoringEnabled: sshHealthMonitoringEnabled,
            // Shortcut hints use the navigable position: grouped mode scopes
            // Cmd+N to the active group, and hidden tmux windows are skipped.
            keyboardShortcut: keyboardShortcut(navigationIndex),
            usesTitlebarTabs: usesTitlebarTabs,
            style: style,
            position: position,
            tabWidth: tabWidth,
            hasThemeOverride: tabHasThemeOverride(tab.id),
            onTap: {
                if !isOnly { onSelectTab(index) }
            },
            onClose: { onCloseTab(index) },
            onHover: { isHovered in
                onTabHover(tab.id, isHovered)
            },
            previewAnchors: previewAnchors
        )
    }

    /// Context menu for a tab in `equalWidth` or `scrolling` mode. Singletab
    /// mode uses its own minimal menu inline.
    @ViewBuilder
    private func tabContextMenu(
        for tab: TabModel,
        index: Int,
        moveLeftTarget: Int?,
        moveRightTarget: Int?,
        includeThemeOverrideClear: Bool
    ) -> some View {
        connectionAddressCopyItems(for: tab)

        Button {
            onShowConnectionInfo(tab)
        } label: {
            Label("Connection Info", systemImage: "info.circle")
        }
        .disabled(tab.connectionInfo == nil)
        TmuxTabMenuItems(
            tab: tab,
            controller: tmuxController(tab),
            dialogs: tmuxDialogs,
            onNewTmuxWindow: onNewTmuxWindow,
            onShowTmuxSessions: onShowTmuxSessions
        )
        HerdrTabMenuItems(tab: tab, dialogs: herdrDialogs)
        RexTabMenuItems(tab: tab)
        LocalFloatingPanesMenuItems(tab: tab)
        if canTransferToNearby(tab) {
            Button {
                onTransferToNearby(tab)
            } label: {
                Label("Transfer to Nearby Device", systemImage: "ipad.and.arrow.forward")
            }
        }
        // The gateway tab offers the whole-gateway move (gateway + windows);
        // ordinary and individual window tabs keep the single-tab move.
        if !tab.isTmuxGateway {
            moveToWindowItems(for: tab)
        }
        moveGroupToWindowItems(for: tab)
        if tabsModel.isGroupedModeEnabled,
           tabsModel.tabGroupOverrides[tab.id] != nil {
            Button {
                tabsModel.clearGroupOverride(for: tab.id)
            } label: {
                Label("Move to Automatic Group", systemImage: "arrow.uturn.left")
            }
        }
        Divider()
        // Move targets are rendered-tab neighbors translated back to raw
        // indices, so grouped mode reorders within the active navigation set
        // and hidden tmux windows are skipped. (id=tmux-hidden-windows)
        if let moveLeftTarget {
            Button {
                onMoveTab(index, moveLeftTarget)
            } label: {
                Label("Move Left", systemImage: "arrow.left")
            }
        }
        if let moveRightTarget {
            Button {
                onMoveTab(index, moveRightTarget)
            } label: {
                Label("Move Right", systemImage: "arrow.right")
            }
        }
        if includeThemeOverrideClear, tabHasThemeOverride(tab.id) {
            Divider()
            Button {
                onClearThemeOverride(tab.id)
            } label: {
                Label("Clear Theme Override", systemImage: "paintbrush")
            }
        }
        Divider()
        TmuxGatewayDetachMenuItem(
            tab: tab,
            controller: tmuxController(tab),
            dialogs: tmuxDialogs
        )
        HerdrGatewayDetachMenuItem(tab: tab, dialogs: herdrDialogs)
        RexDetachMenuItems(tab: tab)
        MultiplexerDetachMenuItem(tab: tab) { tab in
            _ = MuxSessionDetach.detach(tab: tab, tmuxController: tmuxController)
        }
        Button(role: .destructive) {
            onCloseTab(index)
        } label: {
            Label("Close Tab", systemImage: "xmark")
        }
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
    private func moveToWindowItems(for tab: TabModel) -> some View {
        if TabTransferCoordinator.canOfferWindowTransfers,
           TabTransferCoordinator.shared.canTransfer(tab) {
            let targets = TerminalWindowRegistry.targets(excluding: windowId)
            Menu {
                ForEach(targets) { target in
                    Button {
                        _ = TabTransferCoordinator.shared.move(
                            tabID: tab.id,
                            from: windowId,
                            to: target.id,
                            isDestinationWindowFocused: false
                        )
                    } label: {
                        Label("\(target.title) (\(target.tabCount))", systemImage: "macwindow")
                    }
                }
                if !targets.isEmpty {
                    Divider()
                }
                Button {
                    onMoveTabToNewWindow(tab)
                } label: {
                    Label("New Window", systemImage: "plus.rectangle.on.rectangle")
                }
            } label: {
                Label("Move to Window", systemImage: "arrowshape.turn.up.right")
            }
        }
    }

    /// Whole-gateway "Move to Window" for the gateway tab in the top bar: moves
    /// the gateway tab plus all its window tabs as one unit. Members come from
    /// `availableGroups`, so children overridden into a different group are
    /// excluded automatically.
    @ViewBuilder
    private func moveGroupToWindowItems(for tab: TabModel) -> some View {
        if tab.isTmuxGateway,
           TabTransferCoordinator.canOfferWindowTransfers,
           let ownerID = TmuxTabBadgeResolver.ownerID(for: tab) ?? tab.owningGatewayTerminalUUID {
            // Whole tmux family by owner id (not availableGroups, which drops
            // children overridden into another group) so the gateway + all its
            // windows travel together and adoption stays coherent once the
            // controller's baseWindowId moves.
            let tabIDs = tabsModel.tmuxFamilyTabIDs(ownerID: ownerID)
            if TabTransferCoordinator.shared.canTransferEntireBatch(tabIDs, in: windowId) {
                let targets = TerminalWindowRegistry.targets(excluding: windowId)
                Menu {
                    ForEach(targets) { target in
                        Button {
                            _ = TabTransferCoordinator.shared.moveTabs(
                                tabIDs,
                                from: windowId,
                                to: target.id,
                                isDestinationWindowFocused: false
                            )
                        } label: {
                            Label("\(target.title) (\(target.tabCount))", systemImage: "macwindow")
                        }
                    }
                    if !targets.isEmpty {
                        Divider()
                    }
                    Button {
                        onMoveTabsToNewWindow(tabIDs)
                    } label: {
                        Label("New Window", systemImage: "plus.rectangle.on.rectangle")
                    }
                } label: {
                    Label("Move Gateway to Window", systemImage: "arrowshape.turn.up.right")
                }
            }
        }
    }

    /// Everything a wrapped tab and its menu capture by value.
    private func tabMenuIdentity(
        item: TabBarItem,
        moveLeftTarget: Int?,
        moveRightTarget: Int?,
        includeThemeOverrideClear: Bool
    ) -> TabContextMenuIdentity {
        TabContextMenuIdentity(
            item: item,
            moveLeftTarget: moveLeftTarget,
            moveRightTarget: moveRightTarget,
            includeThemeOverrideClear: includeThemeOverrideClear,
            pinsEqualWidth: usesCompactSpacing || shouldPinEqualWidthTabs
        )
    }

    /// Drag modifier reused by `equalWidth` and `scrolling` cases.
    private func dragModifier(for tab: TabModel, index: Int) -> TabDragModifier {
        TabDragModifier(
            tab: tab,
            index: index,
            windowId: windowId,
            tabsModel: tabsModel,
            tabFrames: tabFrames,
            usesTitlebarTabs: usesTitlebarTabs
        )
    }

    // Inline pickers, not checkmark-icon labels: menus can hide item images,
    // but a picker's selection always renders as the native checked state.
    @ViewBuilder
    private var activeScopeMenu: some View {
        if showTabScopeMenu {
            switch tabsModel.orderProjection.mode {
            case .flat:
                EmptyView()

            case .userGrouped:
                if let title = tabsModel.orderProjection.activeScopeTitle {
                    TabScopeMenu<TabGroupID>(
                        scope: .group,
                        title: title,
                        options: tabsModel.orderedGroups.map { .init(id: $0.id, title: $0.title) },
                        selection: tabsModel.activeGroupID,
                        size: scopeMenuSize,
                        theme: theme,
                        onSelect: { [tabsModel, onSelectTab] id in
                            guard let group = tabsModel.orderedGroups.first(where: { $0.id == id }),
                                  let targetID = tabsModel.preferredTabID(inGroup: group),
                                  let rawIndex = tabsModel.index(of: targetID) else { return }
                            onSelectTab(rawIndex)
                        },
                        onResize: resizeScopeMenu
                    )
                    .equatable()
                }

            case .projectGrouped:
                if let title = tabsModel.orderProjection.activeScopeTitle {
                    TabScopeMenu<ProjectGroupID>(
                        scope: .project,
                        title: title,
                        options: tabsModel.projectSections
                            .filter { !$0.tabIDs.isEmpty }
                            .map { .init(id: $0.id, title: $0.title) },
                        selection: tabsModel.orderProjection.activeProjectID,
                        size: scopeMenuSize,
                        theme: theme,
                        onSelect: { [tabsModel, onSelectTab] id in
                            guard let section = tabsModel.projectSections.first(where: { $0.id == id }),
                                  let targetID = tabsModel.preferredTabID(inProjectSection: section),
                                  let rawIndex = tabsModel.index(of: targetID) else { return }
                            onSelectTab(rawIndex)
                        },
                        onResize: resizeScopeMenu
                    )
                    .equatable()
                }
            }
        }
    }

    private func resizeScopeMenu(_ size: TabScopeMenuSize) {
        // Resizing can move the menu between layout branches;
        // leave the context-menu callback first.
        Task { @MainActor in scopeMenuSize = size }
    }

    // MARK: - Single tab

    @ViewBuilder
    private func singleTabView(
        width fallbackWidth: CGFloat,
        navigationTabs: [TabModel],
        gatewayOwnerIDs: [UUID]
    ) -> some View {
        // First VISIBLE tab: with hidden tmux windows present, tabs.first may
        // be hidden while only one tab is user-visible. Raw index preserved
        // for the close callback. (id=tmux-hidden-windows)
        if let tab = navigationTabs.first {
            let rawIndex = tabsModel.index(of: tab.id) ?? 0
            let itemSizing = sizingItem(for: tab, navigationIndex: 0, gatewayOwnerIDs: gatewayOwnerIDs)
            HStack(spacing: 0) {
                if !usesCompactSpacing {
                    singleTabFlexibleMargin()
                }

                HStack(spacing: usesCompactSpacing ? 0 : 4) {
                    leadingScopeMenu
                    compactScopeMenuSpacer
                    cardLeadingGutter
                    SingleTabWidthReader(
                        tab: tab,
                        fallbackWidth: fallbackWidth,
                        availableWidth: max(0, availableWidth - activeScopeMenuWidth),
                        usesCompactSpacing: usesCompactSpacing,
                        sshHealthMonitoringEnabled: sshHealthMonitoringEnabled,
                        sizingItem: itemSizing
                    ) { resolvedWidth in
                        troughWell(segmentCount: 1, segmentWidth: resolvedWidth) {
                            let item = tabItem(
                                for: tab,
                                index: rawIndex,
                                navigationIndex: 0,
                                isOnly: true,
                                gatewayOwnerIDs: gatewayOwnerIDs,
                                tabWidth: resolvedWidth
                            )
                            TabContextMenuRow(identity: tabMenuIdentity(
                                item: item,
                                moveLeftTarget: nil,
                                moveRightTarget: nil,
                                includeThemeOverrideClear: true
                            )) {
                                item
                                    .frame(width: resolvedWidth)
                            } menu: {
                                // Full shared menu — a lone visible tab can still be a
                                // tmux gateway/window. No move targets with one tab.
                                tabContextMenu(
                                    for: tab,
                                    index: rawIndex,
                                    moveLeftTarget: nil,
                                    moveRightTarget: nil,
                                    includeThemeOverrideClear: true
                                )
                            }
                            .equatable()
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

                if !usesCompactSpacing {
                    singleTabFlexibleMargin()
                }
            }
            .frame(
                maxWidth: .infinity,
                alignment: usesCompactSpacing ? .leading : .center
            )
        } else {
            // No tabs: the whole row is titlebar, so it must still move the window.
            singleTabFlexibleMargin()
        }
    }

    /// A single Pills tab is intentionally narrower than the available row
    /// and centered. On Catalyst those otherwise-empty centering margins are
    /// useful titlebar real estate, so make them native drag targets instead
    /// of inert SwiftUI space.
    @ViewBuilder
    private func singleTabFlexibleMargin() -> some View {
        #if targetEnvironment(macCatalyst)
        if usesTitlebarTabs {
            CatalystWindowDragRegion(tabStyleSelection: $selectedStyleRawValue)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: TabMetrics.tabBarHeight)
                .layoutPriority(-1)
                .catalystCursorRegion(.openHand, priority: .titlebar)
                .accessibilityHidden(true)
        } else {
            emptyTabStyleContextMenuRegion()
        }
        #else
        emptyTabStyleContextMenuRegion()
        #endif
    }

    private func emptyTabStyleContextMenuRegion() -> some View {
        TabStyleContextMenuRegion(selectedStyleRawValue: $selectedStyleRawValue)
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(maxHeight: .infinity)
            .layoutPriority(-1)
    }

    // MARK: - Equal-width tabs

    @ViewBuilder
    private func equalWidthView(
        tabWidth: CGFloat,
        navigationTabs: [TabModel],
        gatewayOwnerIDs: [UUID]
    ) -> some View {
        // `activeRoamProtocol` walks `splitTree` and runtime-casts each
        // session — historically expensive enough per ForEach child to blow
        // the iPhone scene-update watchdog under burst conditions. With the
        // read now scoped inside `TabBarItem.body`, only invalidated items
        // recompute it. No parent-level roamMap is needed.
        HStack(spacing: usesCompactSpacing ? 0 : 4) {
            leadingScopeMenu
            compactScopeMenuSpacer
            cardLeadingGutter
            troughWell(segmentCount: navigationTabs.count, segmentWidth: tabWidth) {
                ForEach(Array(navigationTabs.enumerated()), id: \.element.id) { navIndex, tab in
                    let index = tabsModel.index(of: tab.id) ?? 0
                    let moveLeftTarget = navIndex > 0 ? tabsModel.index(of: navigationTabs[navIndex - 1].id) : nil
                    let moveRightTarget = navIndex + 1 < navigationTabs.count
                        ? tabsModel.index(of: navigationTabs[navIndex + 1].id) : nil
                    let item = tabItem(
                        for: tab,
                        index: index,
                        navigationIndex: navIndex,
                        isOnly: false,
                        gatewayOwnerIDs: gatewayOwnerIDs,
                        tabWidth: tabWidth
                    )
                    TabContextMenuRow(identity: tabMenuIdentity(
                        item: item,
                        moveLeftTarget: moveLeftTarget,
                        moveRightTarget: moveRightTarget,
                        includeThemeOverrideClear: false
                    )) {
                        equalWidthTabFrame(width: tabWidth) {
                            item
                                .equatable()
                        }
                            .contentShape(Rectangle())
                            .modifier(dragModifier(for: tab, index: index))
                    } menu: {
                        tabContextMenu(
                            for: tab,
                            index: index,
                            moveLeftTarget: moveLeftTarget,
                            moveRightTarget: moveRightTarget,
                            includeThemeOverrideClear: false
                        )
                    }
                    .equatable()
                    .id(tab.id)
                }
            }
        }
        .contentShape(Rectangle())
        .modifier(GlassEffectContainerModifier(isEnabled: !style.usesStripLayout))
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: TabMetrics.tabBarHeight)
        // Scoped animation for the selection slide (Liquid Glass / matched
        // geometry). Confined to the tab-bar subtree so the transaction does
        // not leak into the terminal-content `ForEach`'s opacity flip in
        // `MainViewTerminalContent`, which must be instant.
        .animation(
            tabBarAnimationsDisabled || suppressSelectionAnimation || reduceMotion
                ? nil
                : Self.selectionAnimation,
            value: tabsModel.selectedTabID
        )
    }

    // MARK: - Scrolling tabs

    /// Keeps the selection spring's overshoot (~4.6% of a travel capped at the
    /// 240pt tab width) off the ScrollView's clip edge.
    private static let compactOvershootHeadroom: CGFloat = 12

    @ViewBuilder
    private func scrollingView(
        tabWidth: CGFloat,
        tabs: [TabModel],
        navigationTabs: [TabModel],
        gatewayOwnerIDs: [UUID]
    ) -> some View {
        let renderedTabIDs = navigationTabs.map(\.id)
        ScrollViewReader { scrollViewProxy in
            scrollingScrollView(
                navigationTabs: navigationTabs,
                gatewayOwnerIDs: gatewayOwnerIDs,
                tabWidth: tabWidth
            )
                .modifier(ScrollingTabBarHandlersModifier(
                    proxy: scrollViewProxy,
                    tabs: tabs,
                    selectedTabIndex: selectedTabIndex,
                    renderedTabIDs: renderedTabIDs,
                    tabWidth: tabWidth,
                    viewportWidth: availableWidth,
                    tabsModel: tabsModel
                ))
        }
    }

    @ViewBuilder
    private func scrollingScrollView(
        navigationTabs: [TabModel],
        gatewayOwnerIDs: [UUID],
        tabWidth: CGFloat
    ) -> some View {
        let pinsLead = pinsLeadingRun(tabWidth: tabWidth)
        HStack(spacing: 0) {
            // Pinned outside the scroll so scrolled tabs never slide over the
            // sidebar card.
            if pinsLead {
                leadingScopeMenu
                cardLeadingGutter
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: usesCompactSpacing ? 0 : 8) {
                    if !pinsLead {
                        leadingScopeMenu
                        compactScopeMenuSpacer
                        cardLeadingGutter
                    }
                    troughWell(segmentCount: navigationTabs.count, segmentWidth: tabWidth) {
                        ForEach(Array(navigationTabs.enumerated()), id: \.element.id) { navIndex, tab in
                            let index = tabsModel.index(of: tab.id) ?? 0
                            let moveLeftTarget = navIndex > 0 ? tabsModel.index(of: navigationTabs[navIndex - 1].id) : nil
                            let moveRightTarget = navIndex + 1 < navigationTabs.count
                                ? tabsModel.index(of: navigationTabs[navIndex + 1].id) : nil
                            let item = tabItem(
                                for: tab,
                                index: index,
                                navigationIndex: navIndex,
                                isOnly: false,
                                gatewayOwnerIDs: gatewayOwnerIDs,
                                tabWidth: tabWidth
                            )
                            TabContextMenuRow(identity: tabMenuIdentity(
                                item: item,
                                moveLeftTarget: moveLeftTarget,
                                moveRightTarget: moveRightTarget,
                                includeThemeOverrideClear: true
                            )) {
                                item
                                    .equatable()
                                    .frame(width: tabWidth)
                                    .contentShape(Rectangle())
                                    .modifier(dragModifier(for: tab, index: index))
                            } menu: {
                                tabContextMenu(
                                    for: tab,
                                    index: index,
                                    moveLeftTarget: moveLeftTarget,
                                    moveRightTarget: moveRightTarget,
                                    includeThemeOverrideClear: true
                                )
                            }
                            .equatable()
                            .id(tab.id)
                        }
                    }
                }
                .padding(.leading, usesCompactSpacing ? 0 : 8)
                .padding(.trailing, usesCompactSpacing ? Self.compactOvershootHeadroom : 8)
                .contentShape(Rectangle())
                .modifier(GlassEffectContainerModifier(isEnabled: !style.usesStripLayout))
                // Scoped animation for the selection slide. See equalWidthView.
                .animation(
                    tabBarAnimationsDisabled || suppressSelectionAnimation || reduceMotion
                        ? nil
                        : Self.selectionAnimation,
                    value: tabsModel.selectedTabID
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ScrollEdgeEffectHiddenModifier())
            .anchorPreference(key: IntegratedTabTrackBoundsPreferenceKey.self, value: .bounds) { bounds in
                style == .integrated ? bounds : nil
            }
        }
    }

    /// Compact pills and the trough well intentionally abut, but the scope
    /// menu is a separate control and should retain the small visual break
    /// used by the regular pill layout.
    @ViewBuilder
    private var compactScopeMenuSpacer: some View {
        if usesCompactSpacing,
           !style.usesStripLayout,
           activeScopeMenuWidth > 0 {
            Color.clear.frame(width: 4)
        }
    }

    /// Pins the card-aligned scope menu only while a full tab still fits beside
    /// it; narrower bars (iPhone) scroll it with the tabs.
    private func pinsLeadingRun(tabWidth: CGFloat) -> Bool {
        let leadingRun = scopeMenuLead + activeScopeMenuWidth + cardGutterWidth
        return tabsLeadingInset > 0 && availableWidth - leadingRun >= tabWidth
    }

    /// Lines the scope menu up with the pinned sidebar card's leading edge.
    private var scopeMenuLead: CGFloat {
        activeScopeMenuWidth > 0 ? scopeMenuLeadingInset : 0
    }

    private var cardGutterWidth: CGFloat {
        max(0, tabsLeadingInset - scopeMenuLead - activeScopeMenuWidth)
    }

    @ViewBuilder
    private var leadingScopeMenu: some View {
        cardInsetRegion(width: scopeMenuLead)
        activeScopeMenu
    }

    /// Empty run between the scope menu and the first tab.
    private var cardLeadingGutter: some View {
        cardInsetRegion(width: cardGutterWidth)
    }

    /// Card-alignment space; acts like the strip's other empty space.
    @ViewBuilder
    private func cardInsetRegion(width: CGFloat) -> some View {
        if width > 0 {
            #if targetEnvironment(macCatalyst)
            if usesTitlebarTabs {
                CatalystWindowDragRegion(tabStyleSelection: $selectedStyleRawValue)
                    .frame(width: width, height: TabMetrics.tabBarHeight)
                    .catalystCursorRegion(.openHand, priority: .titlebar)
                    .accessibilityHidden(true)
            } else {
                TabStyleContextMenuRegion(selectedStyleRawValue: $selectedStyleRawValue)
                    .frame(width: width, height: TabMetrics.tabBarHeight)
            }
            #else
            TabStyleContextMenuRegion(selectedStyleRawValue: $selectedStyleRawValue)
                .frame(width: width, height: TabMetrics.tabBarHeight)
            #endif
        }
    }

    /// Trough: the shared well behind the tab run. Other styles get the
    /// content unwrapped so their layout is untouched.
    @ViewBuilder
    private func troughWell<Content: View>(
        segmentCount: Int,
        segmentWidth: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if style == .trough {
            HStack(spacing: 0) { content() }
                .background {
                    TroughWellBackground(
                        segmentCount: segmentCount,
                        selectedSegment: tabsModel.selectedTabID.flatMap { tabsModel.navigationIndex(of: $0) },
                        segmentWidth: segmentWidth,
                        theme: theme
                    )
                }
        } else {
            content()
        }
    }

    private var shouldPinEqualWidthTabs: Bool {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        return false
        #else
        return UIDevice.current.userInterfaceIdiom == .phone
        #endif
    }

    @ViewBuilder
    private func equalWidthTabFrame<Content: View>(
        width: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if usesCompactSpacing || shouldPinEqualWidthTabs {
            content()
                .frame(width: width)
                .frame(maxHeight: .infinity)
        } else {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Scopes `tab.title` and `tab.connectionHealth` observation for Pills single-tab
/// width sizing to a child view so live title/RTT ticks do not invalidate `TabBar.body`.
private struct SingleTabWidthReader<Content: View>: View {
    let tab: TabModel
    let fallbackWidth: CGFloat
    let availableWidth: CGFloat
    let usesCompactSpacing: Bool
    let sshHealthMonitoringEnabled: Bool
    let sizingItem: TabBarSizingPolicy.Item
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        let tabWidth = usesCompactSpacing ? fallbackWidth : TabBarSizingPolicy.singleTabWidth(
            availableWidth: availableWidth,
            item: sizingItem,
            title: tab.title,
            showHealthIndicator: sshHealthMonitoringEnabled && tab.connectionHealth?.quality == .poor,
            healthRTTMilliseconds: tab.connectionHealth?.rttMilliseconds
        )
        let resolvedWidth = tabWidth > 0 ? tabWidth : fallbackWidth
        content(resolvedWidth)
    }
}

// MARK: - Scrolling-mode handlers (extracted to keep TabBar.body type-checkable)

/// Bundles the `onAppear` + `onChange` + `task` chain for the scrolling
/// tab bar. Held in a separate `ViewModifier` to keep `TabBar.scrollingView`
/// inside the Swift compiler's expression-typing budget — combining the
/// ScrollView contents with all six handlers inline tripped a
/// "compiler is unable to type-check this expression in reasonable time"
/// error.
private struct ScrollingTabBarHandlersModifier: ViewModifier {
    let proxy: ScrollViewProxy
    let tabs: [TabModel]
    let selectedTabIndex: Int
    let renderedTabIDs: [UUID]
    let tabWidth: CGFloat
    let viewportWidth: CGFloat
    /// Held as a reference (not snapshotted at construction) so the retry
    /// loop in `assertScrollToPendingTabID` reads live `pendingScrollToTabID`
    /// and `selectedTabID` values on each iteration. Snapshotting them broke
    /// the abort path: a user opening a tab and quickly switching elsewhere
    /// would still scroll back to the original pending tab because the
    /// captured `selectedTabID` was stale.
    let tabsModel: TabsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Setting(Settings.Tabs.barAnimationsDisabled) private var tabBarAnimationsDisabled

    private var scrollAnimation: Animation? {
        tabBarAnimationsDisabled || reduceMotion ? nil : TabBar.selectionAnimation
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                DispatchQueue.main.async {
                    DispatchQueue.main.async {
                        recenterIfPossible()
                    }
                }
            }
            .onChange(of: selectedTabIndex) { _, newValue in
                guard tabs.indices.contains(newValue),
                      renderedTabIDs.contains(tabs[newValue].id) else { return }
                let targetID = tabs[newValue].id
                if tabsModel.isRapidTabSwitching {
                    // During rapid key-repeat scrubbing, avoid stacking 33
                    // spring scroll animations per second; snap cleanly.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                } else {
                    withAnimation(scrollAnimation) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
            .onChange(of: tabs.count) { _, _ in
                recenterIfPossible()
            }
            .onChange(of: renderedTabIDs) { _, _ in
                recenterIfPossible(animated: false)
            }
            .onChange(of: tabWidth) { _, _ in
                recenterIfPossible(animated: false)
            }
            // A sidebar opening narrows the viewport without changing tab
            // widths; bring the selected tab back only if it left the view.
            .onChange(of: viewportWidth) { _, _ in
                revealSelectedTab()
            }
            // Explicit scroll-target signal. Tab-creation code sets
            // `tabsModel.pendingScrollToTabID = newTab.id` so newly added
            // tabs are reliably scrolled into view even when they're
            // appended at the rightmost (offscreen) position.
            //
            // `.task(id:)` cancels the prior task and re-runs whenever the
            // id changes, so rapid tab creations don't race or stack.
            .task(id: tabsModel.pendingScrollToTabID) {
                await assertScrollToPendingTabID()
            }
    }

    private func revealSelectedTab() {
        let fallbackID = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].id : nil
        guard let targetID = tabsModel.selectedTabID ?? fallbackID, renderedTabIDs.contains(targetID) else { return }
        DispatchQueue.main.async {
            withAnimation(scrollAnimation) {
                proxy.scrollTo(targetID)
            }
        }
    }

    private func recenterIfPossible(animated: Bool = true) {
        let fallbackID = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].id : nil
        let targetID = tabsModel.selectedTabID ?? fallbackID
        guard let targetID, renderedTabIDs.contains(targetID) else { return }
        DispatchQueue.main.async {
            guard animated else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
                return
            }

            withAnimation(scrollAnimation) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }
    }

    private func assertScrollToPendingTabID() async {
        guard let targetID = tabsModel.pendingScrollToTabID else { return }
        // Re-assert the scroll across several runloop ticks. Holding
        // `pendingScrollToTabID` non-nil through the whole window means
        // any `onChange(of: tabs.count)` re-center fired by the deferred
        // foreground-resume replay (`scheduleDeferredForegroundReplay`) is
        // overwritten by the next iteration here. Six attempts × ~16ms ≈
        // ~100ms — long enough to outlast a typical restored-session replay
        // queue, short enough to feel instant.
        for attempt in 0..<6 {
            await Task.yield()
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(16))
            }
            // Re-read live values each iteration; if the user opened a
            // different tab or selected away from the pending one between
            // schedule and execution, abort cleanly.
            guard tabsModel.pendingScrollToTabID == targetID else { return }
            guard tabsModel.selectedTabID == targetID else {
                if tabsModel.pendingScrollToTabID == targetID {
                    tabsModel.pendingScrollToTabID = nil
                }
                return
            }
            if attempt == 5 {
                withAnimation(scrollAnimation) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            } else {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }
        if tabsModel.pendingScrollToTabID == targetID {
            tabsModel.pendingScrollToTabID = nil
        }
    }
}

// MARK: - Per-tab item view
//
// One `TabBarItem` is rendered per tab inside `TabBar`'s `ForEach`. Per-tab
// reads on the `@Observable TabModel` (`title`, `connectionHealth`,
// `activeRoamProtocol`) happen here, so SwiftUI scopes their Observation to
// this single instance. A title or health update on tab N invalidates only
// `TabBarItem(tab: N).body` — its siblings stay stable, which is what keeps
// drag/open/close/select animations smooth when the network sends an OSC
// 0/2 burst or a keepalive ping result mid-animation.
struct TabBarItem: View, Equatable {
    let tab: TabModel
    /// Raw array index, threaded through so the selection/close callbacks
    /// (which capture `index`) stay correct. Also part of `==`: a reorder /
    /// insert / remove shifts a tab's index, which must force a re-render so
    /// the captured `index` in `onTap`/`onClose` isn't stale on a skipped
    /// (equatable-short-circuited) item.
    let index: Int
    /// Resolved tmux gateway/window badge, precomputed at parent scope from the
    /// live gateway ordering (`TmuxTabBadgeResolver.badge(for:gatewayOwnerIDs:)`).
    /// Stored — rather than derived in `body` from an `allTabs` array — so `==`
    /// can compare it directly: a reorder that changes gateway order recolors the
    /// badge (its `groupIndex`) without changing this tab's own `index`, and that
    /// order-derived color must not go stale behind the equality short-circuit.
    let tmuxBadge: TmuxTabBadge?
    /// Precomputed resolved badge tint (nil for non-tmux tabs). Compared in `==`
    /// so a theme **palette** change recolors the badge even when the selected/
    /// unselected/text colors are unchanged. Equality-only — `body` re-renders
    /// the badge from the live palette, producing the same color.
    let tmuxBadgeColor: Color?
    /// Attention rollup for the tab (nil when badges are disabled or there
    /// is nothing to show). Stored and compared in `==` — a stale value
    /// here means a stale dot. (id=agent-attention)
    let attentionBadge: AgentAttentionStatus?
    /// Agent, PSP or shell/program logo; replaces an H/T badge. Compared in `==` like `attentionBadge`.
    let logoMark: BrandMark?
    let isSelected: Bool
    let isOnly: Bool
    let theme: ResolvedTabBarTheme
    let tabNamespace: Namespace.ID
    let isWiggling: Bool
    let sshHealthMonitoringEnabled: Bool
    let keyboardShortcut: String?
    let usesTitlebarTabs: Bool
    let style: TopTabStyle
    let position: TabBarPosition
    let tabWidth: CGFloat
    let hasThemeOverride: Bool
    let onTap: () -> Void
    let onClose: () -> Void
    let onHover: (Bool) -> Void
    let previewAnchors: TabHoverPreviewAnchorRegistry?

    @Environment(\.avoidsMaterials) private var avoidsMaterials

    // Equality gates *parent-driven* re-evaluation only (a selection change
    // re-runs the whole ForEach and reconstructs every TabBarItem with fresh
    // closures). With `.equatable()`, a switch re-renders only the outgoing +
    // incoming tabs instead of all N. It does NOT suppress @Observable-driven
    // invalidation: the body reads `tab.title` / `tab.connectionHealth` /
    // `tab.activeRoamProtocol` and those still update live per tab. So `==`
    // deliberately ignores both the closures and those observed properties —
    // comparing only the inputs that change a tab's rendered appearance from
    // the parent's side. The precomputed `tmuxBadge` is compared directly so a
    // reorder that recolors a gateway/window badge (its order-derived
    // `groupIndex`) forces a re-render even when this tab's own `index` is
    // unchanged.
    static func == (lhs: TabBarItem, rhs: TabBarItem) -> Bool {
        lhs.tab === rhs.tab
            && lhs.index == rhs.index
            && lhs.tmuxBadge == rhs.tmuxBadge
            && lhs.tmuxBadgeColor == rhs.tmuxBadgeColor
            && lhs.attentionBadge == rhs.attentionBadge
            && lhs.logoMark == rhs.logoMark
            && lhs.isSelected == rhs.isSelected
            && lhs.isOnly == rhs.isOnly
            && lhs.isWiggling == rhs.isWiggling
            && lhs.hasThemeOverride == rhs.hasThemeOverride
            && lhs.keyboardShortcut == rhs.keyboardShortcut
            && lhs.sshHealthMonitoringEnabled == rhs.sshHealthMonitoringEnabled
            && lhs.usesTitlebarTabs == rhs.usesTitlebarTabs
            && lhs.style == rhs.style
            && lhs.position == rhs.position
            && lhs.tabWidth == rhs.tabWidth
            // Compare the stored theme inputs. Deriving colors here makes
            // every unchanged tab parse the ANSI palette and resolve UIColors
            // during SwiftUI diffing, even when Ledger isn't the active style.
            && lhs.theme == rhs.theme
    }

    var body: some View {
        TabButton(
            id: tab.id,
            title: tab.title,
            isSelected: isOnly || isSelected,
            selectedBackgroundColor: theme.selectedFill(for: style),
            unselectedBackgroundColor: theme.inactiveHoverBackground(for: style),
            textColor: theme.titleColor(for: style, selected: isOnly || isSelected),
            secondaryTextColor: theme.tabSecondaryText,
            isLightTheme: theme.isLight,
            integratedEdgePalette: theme.integratedEdgePalette,
            indicatorColor: theme.indicatorColor(for: style),
            namespace: tabNamespace,
            onTap: onTap,
            onClose: onClose,
            isWiggling: isWiggling,
            connectionHealth: tab.connectionHealth,
            showHealthIndicator: sshHealthMonitoringEnabled
                && tab.connectionHealth?.quality == .poor,
            keyboardShortcut: keyboardShortcut,
            onHoverChange: onHover,
            previewAnchors: previewAnchors,
            trackFrame: usesTitlebarTabs,
            hasThemeOverride: hasThemeOverride,
            roamProtocol: tab.activeRoamProtocol,
            tmuxBadge: tmuxBadge,
            tmuxBadgePalette: TmuxTabBadgePalette(theme: theme),
            controlledElsewhere: tab.herdrIsControlledElsewhere,
            attentionBadge: attentionBadge,
            logoMark: logoMark,
            titleBackground: { hovered in
                theme.titleBackground(for: style, selected: isOnly || isSelected, hovered: hovered, flat: avoidsMaterials)
            },
            logoSurfaceScheme: {
                theme.contentScheme(selected: isOnly || isSelected, hovered: $0, style: style,
                                    flat: avoidsMaterials, backdrop: $1)
            },
            style: style,
            tabWidth: tabWidth,
            usesTitlebarTabs: usesTitlebarTabs,
            position: position
        )
    }
}

// MARK: - Scope Menu

/// The tab group / project menu. Equatable so TabBar and MainView renders
/// (keyboard changes, tab title churn) skip this body and never rebuild the
/// menu while it is open. The callbacks are excluded; they act on live state.
private struct TabScopeMenu<ID: Hashable>: View, Equatable {
    enum Scope { case group, project }

    struct Option: Equatable {
        let id: ID
        let title: String
    }

    let scope: Scope
    let title: String
    let options: [Option]
    let selection: ID?
    let size: TabScopeMenuSize
    let theme: ResolvedTabBarTheme
    let onSelect: (ID) -> Void
    let onResize: (TabScopeMenuSize) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
            && lhs.title == rhs.title
            && lhs.options == rhs.options
            && lhs.selection == rhs.selection
            && lhs.size == rhs.size
            && lhs.theme == rhs.theme
    }

    var body: some View {
        Menu {
            Picker(selection: Binding(
                get: { selection },
                set: { id in if let id { onSelect(id) } }
            )) {
                ForEach(options, id: \.id) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            } label: {
                switch scope {
                case .group: Text("Tab Group")
                case .project: Text("Project")
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            label
        }
        .buttonStyle(.plain)
        .frame(maxWidth: size.maxLabelWidth)
        .contextMenu { sizePicker }
        .help(scope == .group ? "Active tab group" : "Active project")
        .accessibilityLabel(scope == .group ? "Active tab group: \(title)" : "Active project: \(title)")
    }

    /// Secondary click / two-finger tap on the group menu.
    private var sizePicker: some View {
        Picker(selection: Binding(get: { size }, set: { onResize($0) })) {
            ForEach(TabScopeMenuSize.allCases, id: \.self) { size in
                Text(size.choiceName).tag(size)
            }
        } label: {
            Text("Group Menu Size")
        }
        .pickerStyle(.inline)
    }

    private var label: some View {
        HStack(spacing: 5 * size.labelFontSize / 11) {
            Image(systemName: scope == .group ? "square.grid.2x2" : "folder")
                .font(.system(size: size.labelFontSize - 1, weight: .semibold))

            Text(title)
                .lineLimit(1)

            Image(systemName: "chevron.down")
                .font(.system(size: size.labelFontSize - 3, weight: .bold))
                .opacity(0.65)
        }
        .font(.system(size: size.labelFontSize, weight: .medium))
        // Keep this adaptive to the terminal theme, but visually secondary to
        // the selected tab. The rounded rectangle also distinguishes this as
        // a scope selector instead of another tab.
        .foregroundStyle(theme.tabSecondaryText)
        .padding(.horizontal, 8 * size.labelFontSize / 11)
        .frame(height: size.labelHeight)
        .background(
            theme.unselectedBackground.opacity(0.45),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(theme.tabText.opacity(0.08), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Tab Context Menu Isolation

private struct TabContextMenuIdentity: Equatable {
    let item: TabBarItem
    let moveLeftTarget: Int?
    let moveRightTarget: Int?
    let includeThemeOverrideClear: Bool
    let pinsEqualWidth: Bool
}

/// Equatable owner for a tab's `.contextMenu`, so keyboard changes and parent
/// renders don't rebuild the menu while it is open. `content` still observes
/// in its own scope.
private struct TabContextMenuRow<RowContent: View, MenuContent: View>: View, Equatable {
    let identity: TabContextMenuIdentity
    let content: RowContent
    let menu: () -> MenuContent

    init(
        identity: TabContextMenuIdentity,
        @ViewBuilder content: () -> RowContent,
        @ViewBuilder menu: @escaping () -> MenuContent
    ) {
        self.identity = identity
        self.content = content()
        self.menu = menu
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity
    }

    var body: some View {
        content.contextMenu {
            TabContextMenuContents(build: menu)
        }
    }
}

/// Non-equatable and lazily built, so each presentation reads current state.
private struct TabContextMenuContents<Content: View>: View {
    @ViewBuilder let build: () -> Content

    var body: some View {
        build()
    }
}
