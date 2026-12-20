import SwiftUI
import GhosttyKit

extension MainView {
    var effectiveDuoLayout: DuoLayoutContext {
        var context = duoLayout
        context.tabletopDisabled = duoTabletopDisabled
        let candidate = wideViewCandidate
        if let browser = candidate as? BrowserPaneView {
            context.wideView = browser.wideViewEnabled ? .browser : nil
        } else if candidate is Ghostty.TerminalView, duoTerminalWideView || context.wantsInnerRailHidden {
            context.wideView = .terminal
        }
        return context
    }

    /// Panel controls take precedence over the focused pane's rail items.
    private var paneActionsInRail: Bool {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        guard showsDuoSideRail, !fileManagerActionsInRail, !gitDiffActionsInRail,
              !agentInboxActionsInRail else { return false }
        #if !CHINA_BUILD
        guard !httpCaptureActionsInRail else { return false }
        #endif
        return true
        #else
        return false
        #endif
    }

    /// The whole workspace resizes. Terminal splits can share the extra
    /// columns, but never put another pane type under the rail. Floating
    /// cards and minimized capsules keep to the safe column (`floatingRailInsets`).
    private var wideViewCandidate: SplitPaneView? {
        guard duoLayout.hasHinge, duoLayout.wantsInnerRailHidden || paneActionsInRail,
              !externalDisplay.isPresenting, !tabSidebarIsDocked,
              aiAgentSidebarCurrentWidth() == 0,
              let tab = tabsModel.selectedTab, let pane = tab.focusedPane else { return nil }
        if duoLayout.wantsInnerRailHidden {
            // The rail holds the only Tabletop Mode toggle.
            guard !duoTabletopAvailable else { return nil }
            guard !fileManagerShowsSidebar, !fileManagerShowsOverlay,
                  !gitDiffShowsSidebar, !gitDiffShowsOverlay,
                  !agentInboxShowsSidebar, !agentInboxShowsOverlay else { return nil }
            #if !CHINA_BUILD
            guard !httpCaptureShowsSidebar, !httpCaptureShowsOverlay else { return nil }
            #endif
        }
        let tree = tab.splitTree
        guard tree.contains(pane) else { return nil }
        if pane is BrowserPaneView {
            let tiled = tree.root?.contains(pane) ?? false
            return duoLayout.supportsWideView(.browser) && tiled && !tree.isSplit ? pane : nil
        }
        // The focus may sit in a floating card; only tiled panes reach the rail.
        guard pane is Ghostty.TerminalView,
              (tree.root?.leaves() ?? []).allSatisfy({ $0 is Ghostty.TerminalView }) else { return nil }
        return pane
    }

    private var duoRailLayout: DuoLayoutContext {
        // A hide request bypasses paneActionsInRail when checking Wide View.
        duoLayout.wantsInnerRailHidden ? effectiveDuoLayout : duoLayout
    }

    /// A horizontal tab strip is on screen, above or below the terminal.
    var showsHorizontalTabs: Bool {
        duoRailLayout.showsHorizontalTabs(globallyHidden: tabBarHidden)
    }

    /// The strip sits above the terminal.
    var showsHorizontalTabHeader: Bool {
        showsHorizontalTabs && tabBarPosition == .top
    }

    /// The strip sits below the terminal, on the keyboard while one is up.
    var showsBottomTabBar: Bool {
        showsHorizontalTabs && tabBarPosition == .bottom
    }

    /// Nothing occupies the top strip or Mac titlebar row.
    var topTabBarHidden: Bool {
        tabBarHidden || tabBarPosition == .bottom
    }

    /// Where the visible strip sits.
    var horizontalTabPosition: TabBarPosition {
        showsBottomTabBar ? .bottom : .top
    }

    /// Dynamic Island iPhones end the top safe area several points below the
    /// status bar; the tab header rises to the status bar instead. Duo keeps
    /// its own camera-aware header placement.
    var tabHeaderTopLimit: CGFloat? {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        guard showsHorizontalTabHeader, !duoLayout.hasHinge,
              UIDevice.current.userInterfaceIdiom == .phone,
              statusBarBottom > 0, statusBarBottom < windowSafeAreaInsets.top
        else { return nil }
        return statusBarBottom
        #else
        return nil
        #endif
    }

    /// Window-space top of the tab header band.
    var chromeTopInset: CGFloat { tabHeaderTopLimit ?? windowSafeAreaInsets.top }

    /// iPhone and iPad without top tabs: the terminal runs under the top safe
    /// area. Its grid stays below it while scrollback fills the band. Duo's
    /// full-width and front side-rail modes already own their top edge.
    var terminalExtendsUnderTopSafeArea: Bool {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        !showsHorizontalTabHeader && !duoLayout.usesFullWidth && !duoLayout.extendsTerminalToVerticalEdges
        #else
        false
        #endif
    }

    var duoSystemRailHostsActions: Bool {
        duoLayout.usesSideRail && !duoRailLayout.replacesSystemRail
    }

    /// The cramped front display swaps the centered tab-switch card for a
    /// slim pill under the camera, held for less time.
    var tabIndicatorUsesPill: Bool { duoLayout.hasHinge && duoLayout.isFrontDisplay }
    var tabIndicatorHold: Duration { tabIndicatorUsesPill ? .milliseconds(800) : .milliseconds(1500) }

    /// The inner display reserves the rail's column even when the rail is
    /// hidden, so only the top tab bar follows the global setting there.
    var showsDuoSideRail: Bool {
        duoSystemRailHostsActions
            && (!tabBarHidden || duoLayout.showsTabsBesideSideRail) && !showKeyboardChooser
    }

    @ViewBuilder
    func applyDuoChrome<Content: View>(_ content: Content) -> some View {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        if #available(iOS 27.1, *) {
            let showsTerminalWidth = wideViewCandidate is Ghostty.TerminalView
            content
                .modifier(DuoRailOverflow(
                    fit: $duoRailFit,
                    front: duoLayout.isFrontDisplay,
                    terminalButtons: showsTerminalWidth,
                    watches: duoLayout.hasHinge && showsDuoSideRail
                        && tabsModel.selectedTab != nil && !isAnySheetPresented,
                    tabVisible: duoTabButtonsInRail > 0
                ))
                .toolbarVisibility(showsDuoSideRail ? .visible : .hidden, for: .navigationBar)
                .toolbar {
                    // The floating tab sidebar covers the workspace, so it owns the rail.
                    if tabSidebarActionsInRail {
                        tabSidebarRailItems
                    } else {
                        duoWorkspaceRailItems(showsTerminalWidth: showsTerminalWidth)
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }

    /// The floating tab sidebar's actions move into the rail, which stays live
    /// beside it (`TabSidebarModifier.leavesSideRailLive`).
    var tabSidebarActionsInRail: Bool {
        showsDuoSideRail && showingTabSwitcher && !tabSidebarIsDocked
    }

    #if !targetEnvironment(macCatalyst) && !os(visionOS)
    @available(iOS 27.1, *)
    @ToolbarContentBuilder
    private func duoWorkspaceRailItems(showsTerminalWidth: Bool) -> some ToolbarContent {
        if showsDuoSideRail {
            // Replace the tab item if UIKit drops it after a fold.
            if duoTabItemGeneration.isMultiple(of: 2) {
                duoMainRailItems(showsTerminalWidth: showsTerminalWidth)
            } else {
                duoMainRailItems(showsTerminalWidth: showsTerminalWidth)
            }
        }
        if duoTabletopAvailable && showsDuoSideRail {
            ToolbarOverflowMenu {
                Toggle("Tabletop Mode", isOn: duoTabletopBinding)
            }
        }
        // The open panel's actions, in place of its own small header buttons.
        if fileManagerActionsInRail, let model = fileManagerModel {
            FileManagerRailItems(
                manager: model,
                presentation: fileManagerPresentation,
                onSwitchPresentation: { switchFileManagerPresentation($0) },
                onClose: { closeFileManager() }
            )
        } else if gitDiffActionsInRail, let store = gitDiffStore {
            GitDiffRailItems(
                store: store,
                presentation: gitDiffPresentation,
                onSwitchPresentation: { switchGitDiffPresentation($0) },
                onCollapse: gitDiffPresentation == .overlay ? { setGitDiffCollapsed(true) } : nil,
                onClose: { closeGitDiff() }
            )
        }
        // A focused web page's controls, so its own bar keeps only the address.
        if paneActionsInRail, let browser = focusedBrowserPane {
            BrowserRailItems(pane: browser, offersWideView: wideViewCandidate === browser)
        }
        #if !CHINA_BUILD
        if httpCaptureActionsInRail, let model = httpCaptureModel {
            HTTPCaptureRailItems(
                model: model,
                presentation: httpCapturePresentation,
                onSwitchPresentation: { switchHTTPCapturePresentation($0) },
                onClose: { closeHTTPCapture() }
            )
        }
        #endif
        if agentInboxActionsInRail {
            AgentInboxRailItems(
                model: agentInboxModel,
                presentation: agentInboxPresentation,
                onSwitchPresentation: { switchAgentInboxPresentation($0) },
                onClose: { closeAgentInbox() }
            )
        }
    }

    /// Close leads in its own group, like a sheet's rail; the rest are the
    /// header buttons the sidebar drops (`VerticalTabSidebar.RailActions.all`).
    @available(iOS 27.1, *)
    @ToolbarContentBuilder
    private var tabSidebarRailItems: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(String(localized: "Close Tab Switcher", comment: "Duo rail button"), systemImage: "xmark") {
                dismissTabSidebar()
            }
            .labelStyle(.iconOnly)
        }
        .visibilityPriority(.high)
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button("Open Connections", systemImage: "plus") {
                dismissTabSidebar()
                addNewTab()
            }
            .labelStyle(.iconOnly)
        }
        .visibilityPriority(.high)
        ToolbarItem(placement: .topBarTrailing) {
            Button("Tab Exposé", systemImage: "rectangle.grid.2x2") {
                dismissTabSidebar()
                toggleTabExpose()
            }
            .labelStyle(.iconOnly)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Settings", systemImage: "gearshape") {
                dismissTabSidebar()
                requestSettingsPresentation()
            }
            .labelStyle(.iconOnly)
        }
        .visibilityPriority(.high)
    }
    private var duoTabletopBinding: Binding<Bool> {
        Binding(get: { !duoTabletopDisabled }, set: { duoTabletopDisabled = !$0 })
    }

    func duoTabRail(geometry: GeometryProxy, workspace: DuoWorkspaceLayout,
                    colorScheme: ColorScheme) -> some View {
        DuoTabRail(
            tabsModel: tabsModel,
            tabletop: duoTabletopAvailable ? duoTabletopBinding : nil,
            onSelect: { selectTab(id: $0) },
            onClose: { id in
                if let position = tabsModel.index(of: id) { requestUserCloseTab(at: position) }
            },
            onNewTab: addNewTab,
            onSettings: { requestSettingsPresentation() },
            onManage: { showingTabSwitcher = true },
            onOpenInbox: { openAgentInbox() }
        )
        .environment(\.colorScheme, colorScheme)
        .padding(.bottom, bottomTabBarKeyboardLift(geometry: geometry, lowerReservation: workspace.lowerReservation))
    }

    private var duoConnectionsButton: some View {
        Button("Open Connections", systemImage: "plus", action: addNewTab)
            .labelStyle(.iconOnly)
    }

    private var duoSettingsButton: some View {
        Button("Settings", systemImage: "gearshape") { requestSettingsPresentation() }
            .labelStyle(.iconOnly)
    }

    private var readingPane: SplitPaneView? {
        // Sheets can restore the system rail without changing the scene phase.
        // Release it while covered and reapply the fade on return, keeping
        // the live terminal at the same width throughout.
        guard !tabExpose.isActive, !isAnySheetPresented else { return nil }
        switch effectiveDuoLayout.wideView {
        case .terminal:
            // Live output and the cursor can use the extra columns even at rest.
            return tabsModel.selectedTab?.focusedTerminal
        case .browser:
            guard let pane = focusedBrowserPane, pane.model.chromeCollapsed else { return nil }
            return pane
        case nil:
            return nil
        }
    }

    private var duoTerminalWidthButton: some View {
        DuoWideViewButton(isWide: duoTerminalWideView) {
            duoTerminalWideView.toggle()
        }
        .labelStyle(.iconOnly)
        .disabled(SettingFileLock.isReadOnly(Settings.Tabs.duoTerminalWideView.name))
    }

    @available(iOS 27.1, *)
    @ToolbarContentBuilder
    private func duoMainRailItems(showsTerminalWidth: Bool) -> some ToolbarContent {
        if showsTerminalWidth && !duoRailFit.separateButtons {
            // Remove the gaps between items. Report the full height to UIKit
            // so each button keeps its own nonoverlapping 44-point target.
            ToolbarItem(placement: .topBarTrailing) {
                VStack(spacing: 0) {
                    duoConnectionsButton
                    duoTabButton
                    duoTerminalWidthButton
                    duoSettingsButton
                }
                .buttonStyle(DuoRailButtonStyle())
                .fixedSize()
                .background(duoRailProbe(checkClearance: true))
            }
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(.high)
        } else {
            ToolbarItem(placement: .topBarTrailing) { duoConnectionsButton }
                .visibilityPriority(.high)
            ToolbarItem(placement: .topBarTrailing) {
                duoTabButton.background(duoRailProbe(checkClearance: false))
            }
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(.high)
            if showsTerminalWidth {
                ToolbarItem(placement: .topBarTrailing) { duoTerminalWidthButton }
                    .axisBehavior(.verticalPreferred)
                    .visibilityPriority(.high)
            }
            ToolbarItem(placement: .topBarTrailing) { duoSettingsButton }
                .visibilityPriority(.high)
        }
    }

    private func duoRailProbe(checkClearance: Bool) -> some View {
        DuoRailProbe(readingPane: readingPane, checkClearance: checkClearance) { visible in
            duoTabButtonsInRail = max(0, duoTabButtonsInRail + (visible ? 1 : -1))
        }
    }

    @ViewBuilder
    private var duoTabButton: some View {
        if let tab = tabsModel.selectedTab {
            DuoTabButton(
                terminal: tab.focusedTerminal,
                number: (tabsModel.navigationTabs.firstIndex(where: { $0.id == tab.id }) ?? 0) + 1,
                onClose: {
                    if let position = tabsModel.index(of: tab.id) { requestUserCloseTab(at: position) }
                },
                onManage: { showingTabSwitcher = true },
                onOpenInbox: { openAgentInbox() },
                onMountChange: noteDuoTabButtonMounted
            )
        } else {
            Button("Tabs", systemImage: "square.on.square") {
                showingTabSwitcher = true
            }
            .labelStyle(.iconOnly)
            .disabled(true)
        }
    }
    #endif

    /// After a display or window change UIKit can take the rail's tab button
    /// down while SwiftUI still declares it, and never remount it. Replace the
    /// item when the button stays unmounted.
    func noteDuoTabButtonMounted(_ mounted: Bool) {
        duoTabButtonMounts = max(0, duoTabButtonMounts + (mounted ? 1 : -1))
        guard !mounted else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard duoTabButtonMounts == 0 else { return }
            duoTabItemGeneration &+= 1
        }
    }
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
/// The tab probe leaves the window when UIKit moves its item into "…".
/// Reclaiming space brings it back, so its return alone must not undo the fit.
private struct DuoRailOverflow: ViewModifier {
    @Setting(Settings.Tabs.duoFullScreenOnRailOverflow) private var fullScreenOnOverflow
    @Binding var fit: DuoRailFit
    let front: Bool
    let terminalButtons: Bool
    let watches: Bool
    let tabVisible: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let watching = watches && scenePhase == .active
        let keyboardHeight = watching ? KeyboardTracker.shared.currentVisibleKeyboardHeight : 0
        let next = watching && !tabVisible
            ? fit.nextIfOverflowing(terminalButtons: terminalButtons, fullScreenOnOverflow: fullScreenOnOverflow)
            : nil
        content
            .task(id: next) {
                guard let next else { return }
                // Wait for the rail to settle after activation or a change of layout.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                apply(next)
            }
            .onChange(of: watching) { _, active in
                if !active { apply(DuoRailFit()) }
            }
            .onChange(of: fullScreenOnOverflow) { _, _ in apply(DuoRailFit()) }
            .onChange(of: front) { _, _ in apply(DuoRailFit()) }
            .onChange(of: terminalButtons) { _, _ in apply(DuoRailFit()) }
            .onChange(of: keyboardHeight) { oldHeight, newHeight in
                if newHeight < oldHeight { apply(DuoRailFit()) }
            }
            .onDisappear { apply(DuoRailFit()) }
    }

    private func apply(_ next: DuoRailFit) {
        guard next != fit else { return }
        let wasHidden = fit.hidesSystemItems
        fit = next
        guard next.hidesSystemItems != wasHidden else { return }
        if next.hidesSystemItems {
            ImmersiveChromeManager.shared.beginTransientImmersion()
        } else {
            ImmersiveChromeManager.shared.endTransientImmersion()
        }
    }
}
#endif

private struct DuoRailButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.5 : 1)
    }
}

struct DuoWideViewButton: View {
    let isWide: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Label(isWide
                  ? String(localized: "Use Standard Width", comment: "Duo rail button")
                  : String(localized: "Use Wide View", comment: "Duo rail button"),
                  systemImage: isWide ? "arrow.down.right.and.arrow.up.left" : "arrow.left.and.right")
        }
    }
}

private struct DuoTabButton: View {
    let terminal: Ghostty.TerminalView?
    let number: Int
    var isSelected = true
    var onSelect: (() -> Void)? = nil
    let onClose: () -> Void
    let onManage: () -> Void
    let onOpenInbox: () -> Void
    var onMountChange: (Bool) -> Void = { _ in }

    var body: some View {
        Button(action: onSelect ?? onManage) {
            // Never supply a tab title to the native toolbar: it can choose
            // a Label's text even when the requested style is icon-only.
            Text(number.formatted())
                .font(.system(.body, design: .monospaced, weight: .bold))
                .frame(minWidth: 28, minHeight: 28)
                .background(Color.accentColor.opacity(isSelected ? 0.22 : 0), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    if let terminal {
                        DuoTabProgress(state: terminal.state)
                    }
                }
        }
        .onAppear { onMountChange(true) }
        .onDisappear { onMountChange(false) }
        .accessibilityLabel("Tab \(number)")
        .accessibilityAddTraits(onSelect != nil && isSelected ? .isSelected : [])
        .accessibilityHint(onSelect == nil ? Text("Show all tabs") : Text(verbatim: ""))
        .contextMenu {
            Button("Close Tab", systemImage: "xmark", action: onClose)
            Button("Manage Tabs", systemImage: "square.on.square", action: onManage)
            Divider()
            // Always reachable here, unlike the rail's own inbox item.
            let unread = AgentInboxStore.shared.unreadActions.count
            Button(unread > 0 ? "Agent Inbox (\(unread))" : "Agent Inbox", systemImage: "tray", action: onOpenInbox)
        }
    }
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
private struct DuoTabRail: View {
    let tabsModel: TabsModel
    let tabletop: Binding<Bool>?
    let onSelect: (UUID) -> Void
    let onClose: (UUID) -> Void
    let onNewTab: () -> Void
    let onSettings: () -> Void
    let onManage: () -> Void
    let onOpenInbox: () -> Void
    @Setting(Settings.Tabs.showScopeMenu) private var showsScopeMenu

    var body: some View {
        let tabs = tabsModel.navigationTabs
        let projection = tabsModel.orderProjection
        // The top strip's group or project menu, which this rail replaces.
        let scopeTitle = showsScopeMenu ? projection.activeScopeTitle : nil
        let buttons = 2 + (scopeTitle == nil ? 0 : 1) + (tabletop == nil ? 0 : 1)
        GeometryReader { geometry in
            let collapsed = DuoTabRailFit.collapsesButtons(
                height: geometry.size.height, tabs: tabs.count, buttons: buttons)
            VStack(spacing: 0) {
                if !collapsed {
                    Button("Open Connections", systemImage: "plus", action: onNewTab)
                    if let scopeTitle {
                        let project = projection.mode == .projectGrouped
                        Menu {
                            scopePicker.labelStyle(.titleAndIcon)
                        } label: {
                            Label(scopeTitle, systemImage: project ? "folder" : "square.grid.2x2")
                        }
                        .frame(width: 44, height: 44)
                        .accessibilityLabel(project ? "Active project: \(scopeTitle)" : "Active tab group: \(scopeTitle)")
                    }
                }
                tabList(tabs, height: geometry.size.height)
                if collapsed {
                    Menu("More", systemImage: "ellipsis") {
                        Group {
                            Button("Open Connections", systemImage: "plus", action: onNewTab)
                            Button("Manage Tabs", systemImage: "square.on.square", action: onManage)
                            if scopeTitle != nil { scopePicker }
                            if let tabletop { Toggle("Tabletop Mode", isOn: tabletop) }
                            Button("Settings", systemImage: "gearshape", action: onSettings)
                        }
                        .labelStyle(.titleAndIcon)
                    }
                    .frame(width: 44, height: 44)
                } else {
                    if let tabletop {
                        Menu("More", systemImage: "ellipsis") {
                            Toggle("Tabletop Mode", isOn: tabletop)
                        }
                        .frame(width: 44, height: 44)
                    }
                    Button("Settings", systemImage: "gearshape", action: onSettings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(DuoRailButtonStyle())
        .accessibilityElement(children: .contain)
    }

    private func tabList(_ tabs: [TabModel], height: CGFloat) -> some View {
        let selectedID = tabsModel.selectedTabID
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        DuoTabButton(
                            terminal: tab.focusedTerminal, number: index + 1,
                            isSelected: tab.id == selectedID,
                            onSelect: { onSelect(tab.id) },
                            onClose: { onClose(tab.id) },
                            onManage: onManage, onOpenInbox: onOpenInbox
                        )
                        .id(tab.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selectedID, initial: true) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
            // A rising keyboard shrinks the list around the selected tab.
            .onChange(of: height) { _, _ in
                if let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
            }
            // A list of another length starts over at the selected tab: the
            // old offset can sit past its end, and scrolling there is ignored.
            .id(tabs.count)
        }
    }

    @ViewBuilder
    private var scopePicker: some View {
        switch tabsModel.orderProjection.mode {
        case .flat:
            EmptyView()
        case .userGrouped:
            let groups = tabsModel.orderedGroups
            Picker("Tab Group", selection: Binding(
                get: { tabsModel.activeGroupID },
                set: { id in
                    if let group = groups.first(where: { $0.id == id }),
                       let tab = tabsModel.preferredTabID(inGroup: group) { onSelect(tab) }
                }
            )) {
                ForEach(groups) { Text($0.title).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        case .projectGrouped:
            let sections = tabsModel.projectSections.filter { !$0.tabIDs.isEmpty }
            Picker("Project", selection: Binding(
                get: { tabsModel.orderProjection.activeProjectID },
                set: { id in
                    if let section = sections.first(where: { $0.id == id }),
                       let tab = tabsModel.preferredTabID(inProjectSection: section) { onSelect(tab) }
                }
            )) {
                ForEach(sections) { Text($0.title).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        }
    }
}
#endif

/// An item UIKit moves into the rail's "…" menu stays mounted in SwiftUI, but
/// its UIKit host leaves the window. UIKit can also slide a compact group
/// into the system platter while leaving all four buttons in the window.
private struct DuoRailProbe: UIViewRepresentable {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let readingPane: UIView?
    let checkClearance: Bool
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        if checkClearance {
            view.checkClearance = true
            // The toolbar can move without resizing this view.
            NotificationCenter.default.addObserver(view, selector: #selector(ProbeView.keyboardMoved(_:)),
                name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        }
        return view
    }
    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
        view.setNeedsLayout()
        // UIKit restores the rail for app-switcher snapshots. Reacquire it
        // when active even if the same terminal is still underneath.
        let canFade = scenePhase == .active && !reduceTransparency && !voiceOverEnabled
        view.updateRail(over: canFade ? readingPane : nil, animated: canFade && !reduceMotion)
    }
    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        NotificationCenter.default.removeObserver(view, name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        view.updateRail(over: nil, animated: false)
        view.report(false)
        view.onChange = nil
    }

    final class ProbeView: UIView {
        var onChange: ((Bool) -> Void)?
        var checkClearance = false
        private var visible = false
        private let fade = DuoRailFade()
        private weak var readingPane: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recheck()
            updateRail(over: readingPane, animated: false)
        }

        func updateRail(over pane: UIView?, animated: Bool) {
            readingPane = pane
            fade.update(pane.flatMap(railContainer), animated: animated)
        }

        // The rail's glass and buttons are separate layers. Fade the rail
        // branch where it joins the pane, leaving the pane and window alone.
        private func railContainer(over pane: UIView) -> UIView? {
            guard let window, pane.window === window else { return nil }
            var view: UIView = self
            while let parent = view.superview, parent !== window {
                if pane.isDescendant(of: parent) { return view }
                view = parent
            }
            return nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            recheck()
            if readingPane != nil { updateRail(over: readingPane, animated: false) }
        }

        @objc func keyboardMoved(_ notification: Notification) {
            setNeedsLayout()
        }

        private func recheck() {
            guard let window else { return report(false) }
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            if #available(iOS 27.1, *), checkClearance {
                let buttons = convert(bounds, to: window)
                let regions = window.reservedRegions(kind: .occlusion).map(\.frame)
                return report(DuoRailFit.clearsSystemItems(buttons, occlusions: regions))
            }
            #endif
            report(true)
        }

        func report(_ value: Bool) {
            guard value != visible else { return }
            visible = value
            let onChange = onChange
            // UIKit moves bar items during layout; never mutate SwiftUI state there.
            Task { @MainActor in onChange?(value) }
        }
    }
}

private struct DuoTabProgress: View {
    let state: TerminalPaneState

    var body: some View {
        if let report = state.progressReport, report.state != .remove {
            if let progress = report.progress {
                ProgressView(value: Double(progress), total: 100)
                    .frame(width: 26)
                    .accessibilityLabel("Task progress")
            } else {
                Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                    .accessibilityLabel("Task running")
            }
        }
    }
}

/// Publishes only the requested input region into the owning window. UIKit
/// lays out this probe with the workspace, so global/screen origins never enter
/// the custom keyboard's lower-region constraints.
struct DuoInputRegionReporter: UIViewRepresentable {
    let region: CGRect?
    /// UIKit places every keyboard below the fold whether or not tabletop mode
    /// reserves a region for it.
    let fold: CGRect?

    func makeUIView(context: Context) -> RegionView { RegionView() }
    func updateUIView(_ view: RegionView, context: Context) {
        view.region = region
        view.fold = fold
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: RegionView, coordinator: ()) { view.clear() }

    final class RegionView: UIView {
        var region: CGRect?
        var fold: CGRect?
        private weak var previousWindow: UIWindow?
        override func layoutSubviews() {
            super.layoutSubviews()
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            if previousWindow !== window { clear() }
            previousWindow = window
            if let window {
                TerminalTouchKeyboardWindowState.forWindow(window).setInputRegion(
                    region.map { convert($0, to: window) }, fold: fold.map { convert($0, to: window) })
            }
            #endif
        }
        func clear() {
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            if let previousWindow {
                TerminalTouchKeyboardWindowState.forWindow(previousWindow).setInputRegion(nil, fold: nil)
            }
            #endif
            previousWindow = nil
        }
    }
}
