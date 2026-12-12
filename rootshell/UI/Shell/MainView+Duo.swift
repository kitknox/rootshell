import SwiftUI
import GhosttyKit

extension MainView {
    var effectiveDuoLayout: DuoLayoutContext {
        var context = duoLayout
        context.tabletopDisabled = duoTabletopDisabled
        context.browserUnderRail = canWidenBrowser && focusedBrowserPane?.wideViewEnabled == true
        return context
    }

    /// A horizontal tab strip is on screen, above or below the terminal.
    var showsHorizontalTabs: Bool {
        duoLayout.showsHorizontalTabs(globallyHidden: tabBarHidden)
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

    /// The inner display reserves the rail's column even when the rail is
    /// hidden, so only the top tab bar follows the global setting there.
    var showsDuoSideRail: Bool {
        duoLayout.usesSideRail && (!tabBarHidden || duoLayout.showsTabsBesideSideRail) && !showKeyboardChooser
    }

    @ViewBuilder
    func applyDuoChrome<Content: View>(_ content: Content) -> some View {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        if #available(iOS 27.1, *) {
            content
                .modifier(DuoRailOverflowFullScreen(
                    watches: duoLayout.hasHinge && duoLayout.isFrontDisplay && showsDuoSideRail,
                    railFits: duoTabButtonsInRail > 0 || tabsModel.selectedTab == nil
                ))
                .toolbarVisibility(showsDuoSideRail ? .visible : .hidden, for: .navigationBar)
                .toolbar {
                    if showsDuoSideRail {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Open Connections", systemImage: "plus", action: addNewTab)
                                .labelStyle(.iconOnly)
                        }
                        .visibilityPriority(.high)
                        // Identical branches: flipping the generation replaces the item.
                        if duoTabItemGeneration.isMultiple(of: 2) {
                            duoTabToolbarItem
                        } else {
                            duoTabToolbarItem
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Settings", systemImage: "gearshape") { requestSettingsPresentation() }
                                .labelStyle(.iconOnly)
                        }
                        .visibilityPriority(.high)
                    }
                    if duoTabletopAvailable && showsDuoSideRail {
                        ToolbarOverflowMenu {
                            Toggle("Tabletop Mode", isOn: Binding(
                                get: { !duoTabletopDisabled },
                                set: { duoTabletopDisabled = !$0 }
                            ))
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
                    if browserActionsInRail, let browser = focusedBrowserPane {
                        BrowserRailItems(pane: browser, offersWideView: canWidenBrowser)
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
        } else {
            content
        }
        #else
        content
        #endif
    }

    #if !targetEnvironment(macCatalyst) && !os(visionOS)
    private var readingPane: BrowserPaneView? {
        guard effectiveDuoLayout.browserUnderRail, let pane = focusedBrowserPane,
              pane.model.chromeCollapsed else { return nil }
        return pane
    }

    @available(iOS 27.1, *)
    @ToolbarContentBuilder
    private var duoTabToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if let tab = tabsModel.selectedTab {
                DuoTabButton(
                    terminal: tab.focusedTerminal,
                    number: (tabsModel.navigationTabs.firstIndex(where: { $0.id == tab.id }) ?? 0) + 1,
                    onClose: {
                        if let position = tabsModel.index(of: tab.id) { requestUserCloseTab(at: position) }
                    },
                    onManage: { showingTabSwitcher = true },
                    onOpenInbox: { openAgentInbox() },
                    readingPane: readingPane,
                    onMountChange: noteDuoTabButtonMounted,
                    onRailPresenceChange: { inRail in
                        duoTabButtonsInRail = max(0, duoTabButtonsInRail + (inRail ? 1 : -1))
                    }
                )
            } else {
                Button("Tabs", systemImage: "square.on.square") {
                    showingTabSwitcher = true
                }
                .labelStyle(.iconOnly)
                .disabled(true)
            }
        }
        .axisBehavior(.verticalPreferred)
        .visibilityPriority(.high)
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
/// The front rail shares its column with the clock and Live Activities and
/// ends above the keyboard. When the tab button is pushed into "…", hide the
/// status bar until the input view goes away: the regained room brings the
/// button back, so its presence can't end the hold.
private struct DuoRailOverflowFullScreen: ViewModifier {
    let watches: Bool
    let railFits: Bool
    /// In the background the rail is laid out for snapshots and shows the
    /// app's own Live Activity; only its foreground layout counts.
    @Environment(\.scenePhase) private var scenePhase
    @State private var holds = false

    private var overflowed: Bool { !railFits && scenePhase == .active }

    func body(content: Content) -> some View {
        content
            .task(id: watches && overflowed && !holds) {
                guard watches, overflowed, !holds else { return }
                // UIKit moves the button in and out while the rail settles,
                // including the relayout on becoming active.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                setHold(true)
            }
            .onChange(of: watches) { _, watches in
                if !watches { setHold(false) }
            }
            .onChange(of: KeyboardTracker.shared.isAnyInputViewPresented) { _, presented in
                if !presented { setHold(false) }
            }
            .onDisappear { setHold(false) }
    }

    private func setHold(_ value: Bool) {
        guard value != holds else { return }
        holds = value
        if value {
            ImmersiveChromeManager.shared.beginTransientImmersion()
        } else {
            ImmersiveChromeManager.shared.endTransientImmersion()
        }
    }
}
#endif

private struct DuoTabButton: View {
    let terminal: Ghostty.TerminalView?
    let number: Int
    let onClose: () -> Void
    let onManage: () -> Void
    let onOpenInbox: () -> Void
    let readingPane: BrowserPaneView?
    let onMountChange: (Bool) -> Void
    let onRailPresenceChange: (Bool) -> Void

    var body: some View {
        Button(action: onManage) {
            // Never supply a tab title to the native toolbar: it can choose
            // a Label's text even when the requested style is icon-only.
            Text(number.formatted())
                .font(.system(.body, design: .monospaced, weight: .bold))
                .frame(minWidth: 28, minHeight: 28)
                .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    if let terminal {
                        DuoTabProgress(state: terminal.state)
                    }
                }
        }
        .background(DuoRailProbe(readingPane: readingPane, onChange: onRailPresenceChange))
        .onAppear { onMountChange(true) }
        .onDisappear { onMountChange(false) }
        .accessibilityLabel("Tab \(number)")
        .accessibilityHint("Show all tabs")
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

/// An item UIKit moves into the rail's "…" menu stays mounted in SwiftUI, but
/// its UIKit host leaves the window. Reports each change of that.
private struct DuoRailProbe: UIViewRepresentable {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let readingPane: UIView?
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> ProbeView { ProbeView() }
    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
        view.updateRail(over: reduceTransparency ? nil : readingPane, animated: !reduceMotion)
    }
    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.updateRail(over: nil, animated: false)
        view.report(false)
    }

    final class ProbeView: UIView {
        var onChange: ((Bool) -> Void)?
        private var inWindow = false
        private weak var fadedRail: UIView?
        private weak var readingPane: UIView?
        private var originalAlpha: CGFloat = 1

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report(window != nil)
            updateRail(over: readingPane, animated: false)
        }

        func updateRail(over pane: UIView?, animated: Bool) {
            readingPane = pane
            let rail = pane.flatMap(railContainer)
            guard rail !== fadedRail else { return }
            let previous = fadedRail
            let restore = originalAlpha
            fadedRail = rail
            originalAlpha = rail?.alpha ?? 1
            UIView.animate(withDuration: animated ? 0.32 : 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
                previous?.alpha = restore
                rail?.alpha = 0.24
            }
        }

        // The rail's glass and buttons are separate layers. Fade the rail
        // branch where it joins the page, leaving the page and window alone.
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
            if readingPane != nil { updateRail(over: readingPane, animated: false) }
        }

        func report(_ value: Bool) {
            guard value != inWindow else { return }
            inWindow = value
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
